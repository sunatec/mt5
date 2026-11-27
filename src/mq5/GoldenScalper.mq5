// ==================================================================
// 【功能说明】布林带触轨即时反手入场的黄金均值回归剥头皮 EA
//
// 核心逻辑：
//   1. Bid 触下轨即做多，Ask 触上轨即做空，实时价触及即市价单
//   2. 无二次确认；GMT 1-8 点时段、点差 <=700、EA 零持仓才开
//   3. 固定 SL3000/TP5000 点，无移动止损
//
// 关键参数：InpLots=0.01, InpStopLoss=3000/InpTakeProfit=5000, InpStartHourGMT=1/InpEndHourGMT=8, InpMagicNum=888888
// 注意事项：触轨即反手，趋势行情易连亏；GMT 需校准，点数值面向黄金
// ==================================================================

//+------------------------------------------------------------------+
//|                                                GoldenScalper.mq5 |
//|                                  Copyright 2026, FullStack Engr. |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, FullStack Engr."
#property link      "https://www.mql5.com"
#property version   "1.01"
#property strict

// 引入官方交易库，处理复杂的订单发送逻辑
#include <Trade\Trade.mqh>

//--- 输入参数: 交易设置
input group "=== Trading Settings ==="
input double   InpLots        = 0.01;        // 交易手数 (Lots)
input int      InpStopLoss    = 3000;         // 止损 (Points, 200 = 20 pips)
input int      InpTakeProfit  = 5000;         // 止盈 (Points, 100 = 10 pips)
input int      InpMaxSpread   = 700;          // 最大允许点差 (Points), 超过则不交易
input int      InpSlippage    = 200;          // 允许滑点/偏差 (Points), 解决Requote问题的关键
input int      InpMagicNum    = 888888;      // 魔术数字 (用于识别EA订单)

//--- 输入参数: 时间设置 (核心逻辑)
input group "=== Time Settings (GMT Control) ==="
input int      InpBrokerGMTOffset = 0;       // 券商服务器时区偏移 (Exness填0, IC填2或3)
input int      InpStartHourGMT    = 1;       // 交易开始时间 (GMT), 推荐 01:00
input int      InpEndHourGMT      = 8;       // 交易结束时间 (GMT), 推荐 08:00 (伦敦开盘前)

//--- 输入参数: 指标设置
input group "=== Indicator Settings ==="
input int      InpBandsPeriod = 20;          // 布林带周期
input double   InpBandsDev    = 2.0;         // 布林带偏差 (2.0是标准, 2.5更保守)
input int      InpBandsShift  = 0;           // 布林带位移

//--- Debug logging
input group "=== Debug Logging ==="
input bool     InpDebugLog        = true;   // Enable debug logs
input int      InpLogIntervalSec  = 30;     // Log throttle in seconds (0 = no throttle)

//--- 全局变量
CTrade         trade;                        // 交易对象实例
int            hBands;                       // 指标句柄
double         upperBuff[], lowerBuff[];     // 指标数据缓存

//--- Debug helpers
bool ShouldLog()
{
   if(!InpDebugLog) return false;
   if(InpLogIntervalSec <= 0) return true;
   static datetime lastLog = 0;
   datetime now = TimeCurrent();
   if((now - lastLog) >= InpLogIntervalSec) {
      lastLog = now;
      return true;
   }
   return false;
}

void LogDebug(const string msg)
{
   if(!InpDebugLog) return;
   if(ShouldLog()) Print(msg);
}

string BuildBlockReason(const bool allow_time, const bool allow_spread, const bool allow_position)
{
   string reason = "";
   if(!allow_time) reason += "time;";
   if(!allow_spread) reason += "spread;";
   if(!allow_position) reason += "position;";
   return reason;
}

int CountEAOpenPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; --i) {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      string sym = PositionGetString(POSITION_SYMBOL);
      long magic = PositionGetInteger(POSITION_MAGIC);
      if(sym == _Symbol && magic == InpMagicNum) count++;
   }
   return count;
}

//+------------------------------------------------------------------+
//| 初始化函数 (EA加载时运行一次)                                      |
//+------------------------------------------------------------------+
int OnInit()
{
   // 1. 初始化交易对象
   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippage); // 关键：设置最大偏差，防止 Requote
   trade.SetTypeFilling(ORDER_FILLING_IOC); // 或者是 FOK，取决于券商，IOC通常更通用

   // 2. 初始化布林带指标
   hBands = iBands(_Symbol, _Period, InpBandsPeriod, InpBandsShift, InpBandsDev, PRICE_CLOSE);
   
   if(hBands == INVALID_HANDLE) {
      Print("Error: Failed to create Bollinger Bands indicator. Handle is INVALID.");
      return(INIT_FAILED);
   }

   // 3. 预先设置数组索引方向 (索引0为最新K线)
   ArraySetAsSeries(upperBuff, true);
   ArraySetAsSeries(lowerBuff, true);
   
   // 4. 附加布林线指标到当前图表
   ResetLastError();
   if(!ChartIndicatorAdd(0, 0, hBands)) {
      Print("Warning: Failed to add Bollinger Bands to chart. Error: ", GetLastError());
   }
   
   Print("GoldenScalper Initialized. GMTOffset: ", InpBrokerGMTOffset);
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| 卸载函数 (EA移除时运行)                                           |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   // 释放指标句柄
   IndicatorRelease(hBands);
   Print("GoldenScalper Deinitialized. Reason code: ", reason);
}

//+------------------------------------------------------------------+
//| 主循环函数 (每个Tick触发)                                          |
//+------------------------------------------------------------------+
void OnTick()
{
   // --- 1. 基础环境检查 ---
   // 检查是否在允许的交易时段 (GMT逻辑)
   int currentGMT = 0;
   bool allow_time = IsTradingTime(currentGMT);

   // 检查点差 (风控核心)
   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   bool allow_spread = (spread <= InpMaxSpread);
   
   // 简单风控：如果有持仓，则暂时不开新仓 (单子策略)
   // 如果您想做加仓策略，这里需要修改逻辑
   int positions_total = PositionsTotal();
   int positions_ea = CountEAOpenPositions();
   bool allow_position = (positions_ea == 0);

   if(!InpDebugLog) {
      if(!allow_time) return;
      if(!allow_spread) {
         // 可选：如果点差过大，可以打印日志，但在高频Tick下建议注释掉以免刷屏
         Print("Spread too high: ", spread);
         return;
      }
      if(!allow_position) return;
   }

   // --- 2. 数据准备 ---
   // 复制指标数据 (只取最新的2根K线: [0]是当前未收盘, [1]是刚收盘)
   ResetLastError();
   int copiedUpper = CopyBuffer(hBands, 1, 0, 2, upperBuff); // Buffer 1 是上轨
   if(copiedUpper < 2) {
      int err = GetLastError();
      LogDebug(StringFormat("CopyBuffer upper failed. copied=%d err=%d", copiedUpper, err));
      return;
   }
   ResetLastError();
   int copiedLower = CopyBuffer(hBands, 2, 0, 2, lowerBuff); // Buffer 2 是下轨
   if(copiedLower < 2) {
      int err = GetLastError();
      LogDebug(StringFormat("CopyBuffer lower failed. copied=%d err=%d", copiedLower, err));
      return;
   }
   
   // 获取当前实时价格
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double upper = upperBuff[0];
   double lower = lowerBuff[0];

   bool touchLower = (bid <= lower);
   bool touchUpper = (ask >= upper);

   if((touchLower || touchUpper) && !(allow_time && allow_spread && allow_position)) {
      string reason = BuildBlockReason(allow_time, allow_spread, allow_position);
      if(reason == "") reason = "unknown;";
      string side = (touchLower && touchUpper) ? "both" : (touchLower ? "lower" : "upper");
      LogDebug(StringFormat("Band touch blocked (%s). reason=%s bid=%.5f ask=%.5f lower=%.5f upper=%.5f spread=%d gmt=%d positions_total=%d positions_ea=%d",
         side, reason, bid, ask, lower, upper, spread, currentGMT, positions_total, positions_ea));
      return;
   }

   if(!allow_time) return;
   if(!allow_spread) {
      if(!InpDebugLog) Print("Spread too high: ", spread);
      return;
   }
   if(!allow_position) return;

   // --- 3. 交易逻辑 (反转策略) ---
   
   // 逻辑 A: 价格触及下轨 -> 做多 (Buy)
   // 使用 [1] (收盘价) 比较还是 [0] (实时价)? 
   // 剥头皮通常用实时价 [0] 触及即做，或者等待 [1] 收盘确认。这里用实时触及逻辑。
   if(touchLower) 
   {
      // 计算止损止盈价格
      double sl = (InpStopLoss > 0)
         ? NormalizeDouble(bid - InpStopLoss * _Point, _Digits)
         : 0.0;
      double tp = (InpTakeProfit > 0)
         ? NormalizeDouble(bid + InpTakeProfit * _Point, _Digits)
         : 0.0;
      
      // 发送订单
      if(trade.Buy(InpLots, _Symbol, ask, sl, tp, "GoldenScalper Buy")) {
         Print("Buy Order Sent at: ", ask);
      } else {
         Print("Buy Error: ", trade.ResultRetcode(), " Desc: ", trade.ResultRetcodeDescription());
      }
   }
   
   // 逻辑 B: 价格触及上轨 -> 做空 (Sell)
   else if(touchUpper) 
   {
      double sl = (InpStopLoss > 0)
         ? NormalizeDouble(ask + InpStopLoss * _Point, _Digits)
         : 0.0;
      double tp = (InpTakeProfit > 0)
         ? NormalizeDouble(ask - InpTakeProfit * _Point, _Digits)
         : 0.0;
      
      if(trade.Sell(InpLots, _Symbol, bid, sl, tp, "GoldenScalper Sell")) {
         Print("Sell Order Sent at: ", bid);
      } else {
         Print("Sell Error: ", trade.ResultRetcode(), " Desc: ", trade.ResultRetcodeDescription());
      }
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 智能时间判断 (支持跨天)                                   |
//+------------------------------------------------------------------+
bool IsTradingTime()
{
   int currentGMT = 0;
   return IsTradingTime(currentGMT);
}

bool IsTradingTime(int &currentGMT)
{
   MqlDateTime dt;
   TimeCurrent(dt); // 获取服务器当前时间
   
   // 1. 计算当前的 GMT 小时数
   currentGMT = dt.hour - InpBrokerGMTOffset;
   
   // 2. 修正负数或溢出 (比如服务器是0点，Offset是2，结果-2 -> GMT 22点)
   if (currentGMT < 0) currentGMT += 24;
   if (currentGMT >= 24) currentGMT -= 24;
   
   // 3. 判断范围
   // 情况 A: 不跨午夜 (例如 Start=8, End=20)
   if (InpStartHourGMT < InpEndHourGMT) {
      if (currentGMT >= InpStartHourGMT && currentGMT < InpEndHourGMT) return true;
   }
   // 情况 B: 跨午夜 (例如 Start=22, End=6) -> 这是亚盘策略最常用的
   else {
      if (currentGMT >= InpStartHourGMT || currentGMT < InpEndHourGMT) return true;
   }
   
   return false;
}
