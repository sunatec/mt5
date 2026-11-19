// ==================================================================
// 【功能说明】亚洲盘布林带 + RSI 超买超卖反手入场的单仓剥头皮 EA
//
// 核心逻辑：
//   1. 服务器时间 01:00-08:00 才允许开单(避开 23:00-01:00 日切/结算点差扩大)，支持跨夜配置
//   2. 时段外自动平掉本 EA 的持仓(InpCloseOutside)
//   3. 每根 K 线最多评估/下单一次，避免同一根已收 K 线信号在 TP/SL 后被反复开仓
//   4. 仅统计本品种 + 本魔术号持仓，一次只持一单
//   5. 点差 > InpMaxSpread 时本根 K 线内持续重试，日志每根 K 线只打印一次
//   6. 取已收 K 线 [1] 的布林上/下轨与 RSI(14)：收盘 > 上轨且 RSI>70 做空；收盘 < 下轨且 RSI<30 做多
//   7. 固定点数 SL/TP，按平仓侧报价(空 Ask / 多 Bid)计算，下单前校验最小止损距离，价格做规范化
//
// 关键参数(按 XAUUSD 3 位小数, 1 point = 0.001)：
//   InpStopLoss/InpTakeProfit=3000 ($3), InpMaxSpread=250 ($0.25), InpStartHour=1/InpEndHour=8
// 注意事项：实际亏损约 SL+点差、实际盈利约 TP-点差；点差上限建议保持在 TP 的 10% 以内
// ==================================================================

//+------------------------------------------------------------------+
//|                                                Asian_Scalper.mq5 |
//|                                   Copyright 2026, Gemini Thought |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Gemini Thought"
#property link      "https://www.mql5.com"
#property version   "1.10"

// 引入交易类库
#include <Trade\Trade.mqh>

// --- 输入参数 (Inputs) ---
input group "--- 风险管理 ---"
input double InpLots          = 0.1;      // 交易手数
input int    InpStopLoss      = 3000;     // 止损 (点数, 3位小数: 3000=$3)
input int    InpTakeProfit    = 3000;     // 止盈 (点数, 3位小数: 3000=$3)
input int    InpMaxSpread     = 250;      // 最大允许点差 (点数, 3位小数: 250=$0.25)
input long   InpMagicNum      = 666888;   // 魔术号

input group "--- 时间设置 (服务器时间) ---"
input int    InpStartHour     = 1;        // 开始小时 (含), 默认避开 23-01 点日切
input int    InpEndHour       = 8;        // 结束小时 (不含)
input bool   InpCloseOutside  = true;     // 时段外是否平掉本 EA 持仓

input group "--- 指标设置 ---"
input int    InpBollingerPeriod = 20;     // 布林带周期
input double InpBollingerDev    = 2.0;    // 布林带偏差
input int    InpRSI_Period      = 14;     // RSI 周期
input int    InpRSI_Upper       = 70;     // RSI 超买阈值
input int    InpRSI_Lower       = 30;     // RSI 超卖阈值

// --- 全局变量 ---
CTrade   trade;
int      handleBB  = INVALID_HANDLE;   // 布林带句柄
int      handleRSI = INVALID_HANDLE;   // RSI句柄
datetime g_lastSignalBar = 0;          // 已完成信号评估的 K 线开盘时间
datetime g_lastSpreadLogBar = 0;       // 上次打印点差日志的 K 线开盘时间

//+------------------------------------------------------------------+
//| Initialization function                                          |
//+------------------------------------------------------------------+
int OnInit()
{
   // 0. 参数校验
   if(InpStartHour < 0 || InpStartHour > 23 || InpEndHour < 0 || InpEndHour > 23 || InpStartHour == InpEndHour)
   {
      Print("时间参数无效: StartHour=", InpStartHour, " EndHour=", InpEndHour);
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(InpStopLoss <= 0 || InpTakeProfit <= 0 || InpLots <= 0)
   {
      Print("手数/止损/止盈必须大于 0");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(InpMaxSpread >= InpTakeProfit)
   {
      Print("点差上限(", InpMaxSpread, ") 不小于止盈(", InpTakeProfit, ")，扣除点差后无利润空间");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(InpMaxSpread * 10 > InpTakeProfit)
      Print("提示: 点差上限超过止盈的 10%，点差成本偏高");
   if(_Digits != 3)
      Print("提示: 当前品种为 ", _Digits, " 位小数，点数参数按 3 位小数设计，请确认 SL/TP/点差设置");

   // 1. 初始化交易对象
   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetTypeFillingBySymbol(_Symbol);

   // 2. 获取布林带句柄
   handleBB = iBands(_Symbol, PERIOD_CURRENT, InpBollingerPeriod, 0, InpBollingerDev, PRICE_CLOSE);
   if(handleBB == INVALID_HANDLE)
   {
      Print("无法创建布林带句柄");
      return(INIT_FAILED);
   }

   // 3. 获取 RSI 句柄
   handleRSI = iRSI(_Symbol, PERIOD_CURRENT, InpRSI_Period, PRICE_CLOSE);
   if(handleRSI == INVALID_HANDLE)
   {
      Print("无法创建 RSI 句柄");
      return(INIT_FAILED);
   }

   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Deinitialization function                                        |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   // 释放指标句柄
   if(handleBB != INVALID_HANDLE)  IndicatorRelease(handleBB);
   if(handleRSI != INVALID_HANDLE) IndicatorRelease(handleRSI);
}

//+------------------------------------------------------------------+
//| OnTick function                                                  |
//+------------------------------------------------------------------+
void OnTick()
{
   // --- 1. 时间过滤 (时段外按需平仓) ---
   if(!CheckTimeFilter())
   {
      if(InpCloseOutside) CloseMyPositions();
      return;
   }

   // --- 2. 每根 K 线只评估一次 ---
   datetime barTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(barTime == 0 || barTime == g_lastSignalBar) return;

   // --- 3. 持仓检查 (仅本品种 + 本魔术号, 一次只持有一单) ---
   // 本根 K 线开始时已有持仓：标记为已处理，平仓后也不再用这根 K 线的旧信号入场
   if(HasMyPosition())
   {
      g_lastSignalBar = barTime;
      return;
   }

   // --- 4. 点差检查 (不标记 K 线，本根内下个 tick 继续重试) ---
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0) return;

   long spread = (long)MathRound((ask - bid) / _Point);
   if(spread > InpMaxSpread)
   {
      if(g_lastSpreadLogBar != barTime)
      {
         Print("点差过大: ", spread, " > ", InpMaxSpread, "，本根 K 线内继续等待");
         g_lastSpreadLogBar = barTime;
      }
      return;
   }

   // --- 5. 获取指标数据 ---
   double upper[], lower[], rsi[];
   ArraySetAsSeries(upper, true);
   ArraySetAsSeries(lower, true);
   ArraySetAsSeries(rsi, true);

   // 拷贝最近的 2 根K线 (索引 0是当前, 1是上一根)
   // 用索引 1 (已收盘的K线) 来做判断，防止信号闪烁
   if(CopyBuffer(handleBB, 1, 0, 2, upper) < 2 ||
      CopyBuffer(handleBB, 2, 0, 2, lower) < 2 ||
      CopyBuffer(handleRSI, 0, 0, 2, rsi) < 2)
   {
      return; // 数据未就绪，下个 tick 重试
   }

   double closePrice = iClose(_Symbol, PERIOD_CURRENT, 1);
   if(closePrice <= 0) return;

   // 数据就绪，本根 K 线的信号评估到此为止只做一次
   g_lastSignalBar = barTime;

   bool sellSignal = (closePrice > upper[1] && rsi[1] > InpRSI_Upper);
   bool buySignal  = (closePrice < lower[1] && rsi[1] < InpRSI_Lower);
   if(!sellSignal && !buySignal) return;

   // --- 6. 最小止损距离校验 ---
   long stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   if(InpStopLoss <= stopsLevel || InpTakeProfit <= stopsLevel)
   {
      Print("SL/TP 小于券商最小止损距离: StopsLevel=", stopsLevel, " SL=", InpStopLoss, " TP=", InpTakeProfit);
      return;
   }

   // --- 7. 交易逻辑 ---
   // 信号 A: 做空 (价格突破上轨 且 RSI超买)，空单按 Ask 平仓
   if(sellSignal)
   {
      double sl = NormalizeDouble(ask + InpStopLoss * _Point, _Digits);
      double tp = NormalizeDouble(ask - InpTakeProfit * _Point, _Digits);
      SendOrder(ORDER_TYPE_SELL, bid, sl, tp);
   }
   // 信号 B: 做多 (价格跌破下轨 且 RSI超卖)，多单按 Bid 平仓
   else if(buySignal)
   {
      double sl = NormalizeDouble(bid - InpStopLoss * _Point, _Digits);
      double tp = NormalizeDouble(bid + InpTakeProfit * _Point, _Digits);
      SendOrder(ORDER_TYPE_BUY, ask, sl, tp);
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 下单并检查结果                                          |
//+------------------------------------------------------------------+
void SendOrder(ENUM_ORDER_TYPE type, double price, double sl, double tp)
{
   bool   isBuy = (type == ORDER_TYPE_BUY);
   string side  = isBuy ? "Buy" : "Sell";
   bool   ok    = isBuy ? trade.Buy(InpLots, _Symbol, price, sl, tp, "Asian Scalper Buy")
                        : trade.Sell(InpLots, _Symbol, price, sl, tp, "Asian Scalper Sell");

   uint retcode = trade.ResultRetcode();
   if(ok && (retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_DONE_PARTIAL))
      Print("Asian Scalper ", side, " 成交: price=", trade.ResultPrice(), " sl=", sl, " tp=", tp);
   else
      Print("Asian Scalper ", side, " 失败: retcode=", retcode, " desc=", trade.ResultRetcodeDescription());
}

//+------------------------------------------------------------------+
//| 辅助函数: 是否持有本品种 + 本魔术号的仓位                          |
//+------------------------------------------------------------------+
bool HasMyPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == InpMagicNum)
         return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| 辅助函数: 平掉本品种 + 本魔术号的所有仓位                          |
//+------------------------------------------------------------------+
void CloseMyPositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;

      ulong ticket = (ulong)PositionGetInteger(POSITION_TICKET);
      if(trade.PositionClose(ticket))
         Print("时段外平仓: #", ticket);
      else
         Print("时段外平仓失败: #", ticket, " retcode=", trade.ResultRetcode(), " desc=", trade.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 检查是否在允许的交易时间内                             |
//+------------------------------------------------------------------+
bool CheckTimeFilter()
{
   MqlDateTime dt;
   TimeCurrent(dt); // 获取服务器时间

   // 跨夜逻辑 (例如 23点 到 8点)
   if(InpStartHour > InpEndHour)
      return (dt.hour >= InpStartHour || dt.hour < InpEndHour);

   // 当天逻辑 (例如 1点 到 8点)
   return (dt.hour >= InpStartHour && dt.hour < InpEndHour);
}
//+------------------------------------------------------------------+
