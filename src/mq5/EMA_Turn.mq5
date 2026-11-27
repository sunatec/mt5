// ==================================================================
// 【功能说明】EMA 拐头开仓（向下拐开空、向上拐开多），ATR 初始止损 + 保本 + ATR 移动止损 + R 倍止盈
//
// 核心逻辑：
//   1. 信号周期 InpTimeframe（默认=当前图表周期）上 EMA(5)，只在该周期新K线开盘时用已收盘K线判断一次
//      斜率 = EMA[k]-EMA[k+1]。EMA 拐头后（斜率变号），同方向上第一根 |斜率| > 门槛 的K线触发：
//      斜率转负 → 开空；斜率转正 → 开多。拐头后若在达标前又拐回，该次拐头作废
//      门槛=0 时等价于"拐头那根K线立即触发"
//   2. 同时只持一单（仅本 EA magic）；反向信号先平旧单再反手，同向信号不加仓
//   3. 开仓时取同周期 ATR(14)[1] 并固定保存，R = ATR × 1.5
//      初始止损 = 开仓价 ∓ 1R；止盈 = 开仓价 ± 2R（0=不设）
//   4. 盈利 ≥ 1R → 止损移到开仓价 ± 保本偏移；之后止损跟随价格 ATR×1.5，每次至少移动 ATR×0.2
//   5. 点差上限 + 交易时段只过滤开新单；平仓与移损不受限制
//   6. 可选周五指定时间强平（之后当天不再开仓），默认关闭
//
// 关键参数：InpTimeframe=当前图表, InpEMAPeriod=5, InpATRPeriod=14, InpSL_ATR=1.5, InpTP_R=2.0, InpBE_R=1.0, InpBE_OffsetPts=50,
//           InpTrail_ATR=1.5, InpTrailStep_ATR=0.2, InpMaxSpreadPts=350, 时段 08:00-22:00, InpMagicNum=20251118
// 注意事项：切换图表周期会使 EA 按新周期出信号（已有持仓仍按开仓 ATR 管理）；止损/止盈挂在服务器上；时段按服务器时间；点数默认值按 XAUUSD 设定；手动单不处理
//           开仓时的 ATR 存在终端全局变量里（EA 重启后仍可用于移损）
// ==================================================================
//+------------------------------------------------------------------+
//|                                                     EMA_Turn.mq5 |
//|                                                   Copyright Fan  |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "1.20"
#property strict
#include <Trade/Trade.mqh>

// --- 信号 ---
input ENUM_TIMEFRAMES InpTimeframe = PERIOD_CURRENT; // 信号周期 (EMA/ATR 共用, 当前=跟随图表)
input int    InpEMAPeriod        = 5;       // EMA 周期
input double InpMinSlopePts      = 0;       // 最小斜率门槛 (点, 0=拐头即开; 拐头后第一根超过门槛的K线开仓)
// --- 手数 ---
input double InpLots             = 0.01;    // 交易手数
// --- 止损 / 止盈 ---
input int    InpATRPeriod        = 14;      // ATR 周期 (与信号周期相同)
input double InpSL_ATR           = 1.5;     // 初始止损 = ATR × 倍数 (即 1R)
input double InpTP_R             = 2.0;     // 止盈 = R × 倍数 (0=不设)
// --- 保本 / 移动止损 ---
input double InpBE_R             = 1.0;     // 盈利达到 R × 倍数时移到保本
input int    InpBE_OffsetPts     = 50;      // 保本偏移 (点, 覆盖点差手续费)
input double InpTrail_ATR        = 1.5;     // 保本后跟踪距离 = ATR × 倍数
input double InpTrailStep_ATR    = 0.2;     // 每次最少移动 = ATR × 倍数
// --- 开仓过滤 ---
input int    InpMaxSpreadPts     = 350;     // 最大点差 (点, 0=不限)
input string InpSessionStart     = "08:00"; // 交易时段开始 (服务器时间, 与结束相同=全天)
input string InpSessionEnd       = "22:00"; // 交易时段结束 (可跨午夜)
// --- 周五强平 ---
input bool   InpFridayClose      = false;   // 周五强平开关
input string InpFridayCloseTime  = "21:30"; // 周五强平时间 (服务器时间)
// --- 其他 ---
input long   InpMagicNum         = 20251118; // EA 魔术号
input int    InpSlippagePts      = 30;       // 允许滑点 (点)

// --- 全局变量 ---
CTrade   trade;
int      hEMA = INVALID_HANDLE;
int      hATR = INVALID_HANDLE;
datetime lastBarTime = 0;
ENUM_TIMEFRAMES tf = PERIOD_CURRENT;
int      sessStartMin = 0, sessEndMin = 0, friCloseMin = 0;
string   gvPrefix;

//+------------------------------------------------------------------+
//| "HH:MM" → 当天分钟数，失败返回 -1                                 |
//+------------------------------------------------------------------+
int ParseHHMM(const string s)
{
   string parts[];
   if(StringSplit(s, ':', parts) != 2) return -1;
   int h = (int)StringToInteger(parts[0]);
   int m = (int)StringToInteger(parts[1]);
   if(h < 0 || h > 23 || m < 0 || m > 59) return -1;
   return h * 60 + m;
}

int MinuteOfDay(const datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return dt.hour * 60 + dt.min;
}

//+------------------------------------------------------------------+
int OnInit()
{
   sessStartMin = ParseHHMM(InpSessionStart);
   sessEndMin   = ParseHHMM(InpSessionEnd);
   friCloseMin  = ParseHHMM(InpFridayCloseTime);
   if(sessStartMin < 0 || sessEndMin < 0 || friCloseMin < 0)
   {
      Print("❌ 时间参数格式错误，应为 HH:MM");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(InpEMAPeriod < 2 || InpATRPeriod < 1 || InpSL_ATR <= 0 || InpLots <= 0)
   {
      Print("❌ 参数错误：EMA周期>=2，ATR周期>=1，止损倍数>0，手数>0");
      return(INIT_PARAMETERS_INCORRECT);
   }

   tf = (InpTimeframe == PERIOD_CURRENT) ? (ENUM_TIMEFRAMES)_Period : InpTimeframe;
   hEMA = iMA(_Symbol, tf, InpEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hATR = iATR(_Symbol, tf, InpATRPeriod);
   if(hEMA == INVALID_HANDLE || hATR == INVALID_HANDLE)
   {
      Print("❌ 指标句柄创建失败");
      return(INIT_FAILED);
   }

   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);

   gvPrefix = StringFormat("ETM5_%I64d_", InpMagicNum);
   lastBarTime = iTime(_Symbol, tf, 0); // 挂载时不对当前K线补发信号
   CleanupGlobals();

   PrintFormat("✅ EMA_Turn 初始化成功 周期=%s EMA=%d", EnumToString(tf), InpEMAPeriod);
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(hEMA != INVALID_HANDLE) IndicatorRelease(hEMA);
   if(hATR != INVALID_HANDLE) IndicatorRelease(hATR);
}

//+------------------------------------------------------------------+
void OnTick()
{
   // 周五强平
   if(IsFridayCloseTime())
   {
      ClosePosition();
   }

   // 信号周期新K线：判断信号
   datetime barTime = iTime(_Symbol, tf, 0);
   if(barTime != 0 && barTime != lastBarTime)
   {
      if(CheckSignal()) lastBarTime = barTime; // 数据未就绪时下个 tick 重试
   }

   // 每 tick 移损
   ManageTrailing();
}

//+------------------------------------------------------------------+
//| 信号处理，返回 false 表示数据未就绪                               |
//+------------------------------------------------------------------+
bool CheckSignal()
{
   const int LOOKBACK = 200;
   double ema[];
   ArraySetAsSeries(ema, true);
   int got = CopyBuffer(hEMA, 0, 1, LOOKBACK + 1, ema);
   if(got < 3) return false;
   // ema[k] = 第 k+1 根已收盘K线的 EMA；slope(k) = ema[k] - ema[k+1]

   double th = InpMinSlopePts * _Point;
   double s0 = ema[0] - ema[1];             // 最新收盘K线的斜率
   if(s0 == 0 || MathAbs(s0) <= th) return true;
   int sign = (s0 > 0) ? 1 : -1;

   // 沿当前同号斜率段往回找：段内更早的K线都未达标，且段起点之前斜率反向(或为0)
   // → 本根是拐头后第一根达标K线
   int signal = 0;
   for(int k = 1; k < got - 1; k++)
   {
      double s = ema[k] - ema[k + 1];
      if(s * sign <= 0) { signal = sign; break; } // 找到拐头点
      if(MathAbs(s) > th) break;                 // 段内已有更早的达标K线，信号已用过
   }
   if(signal == 0) return true;

   ulong ticket;
   int   dir = GetPositionDir(ticket);

   if(dir == signal) return true; // 同向不加仓

   if(dir != 0) // 反向：先平
   {
      if(!ClosePosition())
      {
         Print("⚠ 平旧单失败，本次不反手");
         return true;
      }
   }

   string reason;
   if(!EntryAllowed(reason))
   {
      PrintFormat("ℹ %s 信号被过滤：%s", signal > 0 ? "做多" : "做空", reason);
      return true;
   }

   OpenPosition(signal);
   return true;
}

//+------------------------------------------------------------------+
//| 开仓过滤                                                          |
//+------------------------------------------------------------------+
bool EntryAllowed(string &reason)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double spreadPts = (ask - bid) / _Point;
   if(InpMaxSpreadPts > 0 && spreadPts > InpMaxSpreadPts)
   {
      reason = StringFormat("点差 %.0f > %d", spreadPts, InpMaxSpreadPts);
      return false;
   }
   if(!InSession(TimeCurrent()))
   {
      reason = "不在交易时段";
      return false;
   }
   if(InpFridayClose && IsFridayCloseTime())
   {
      reason = "已过周五强平时间";
      return false;
   }
   return true;
}

bool InSession(const datetime t)
{
   if(sessStartMin == sessEndMin) return true; // 全天
   int m = MinuteOfDay(t);
   if(sessStartMin < sessEndMin) return (m >= sessStartMin && m < sessEndMin);
   return (m >= sessStartMin || m < sessEndMin); // 跨午夜
}

bool IsFridayCloseTime()
{
   if(!InpFridayClose) return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return (dt.day_of_week == 5 && dt.hour * 60 + dt.min >= friCloseMin);
}

//+------------------------------------------------------------------+
//| 开仓                                                              |
//+------------------------------------------------------------------+
void OpenPosition(const int dir)
{
   double atr[];
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hATR, 0, 1, 1, atr) != 1 || atr[0] <= 0)
   {
      Print("❌ ATR 读取失败，放弃开仓");
      return;
   }
   double atrVal = atr[0];
   double R      = atrVal * InpSL_ATR;
   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   if(R < minDist)
   {
      PrintFormat("⚠ 止损距离 %.*f 小于经纪商最小距离 %.*f，放弃开仓", digits, R, digits, minDist);
      return;
   }

   bool ok;
   if(dir > 0)
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double sl = NormalizeDouble(price - R, digits);
      double tp = InpTP_R > 0 ? NormalizeDouble(price + R * InpTP_R, digits) : 0;
      ok = trade.Buy(InpLots, _Symbol, price, sl, tp, "EMA_Turn");
   }
   else
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl = NormalizeDouble(price + R, digits);
      double tp = InpTP_R > 0 ? NormalizeDouble(price - R * InpTP_R, digits) : 0;
      ok = trade.Sell(InpLots, _Symbol, price, sl, tp, "EMA_Turn");
   }

   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      PrintFormat("❌ 开仓失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return;
   }

   // 保存开仓时 ATR（按持仓 ID）
   ulong ticket;
   if(GetPositionDir(ticket) != 0 && PositionSelectByTicket(ticket))
   {
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      GlobalVariableSet(gvPrefix + IntegerToString(posId), atrVal);
   }
   PrintFormat("✅ 开%s ATR=%.*f R=%.*f", dir > 0 ? "多" : "空", digits, atrVal, digits, R);
}

//+------------------------------------------------------------------+
//| 获取本 EA 当前持仓方向：1=多, -1=空, 0=无                         |
//+------------------------------------------------------------------+
int GetPositionDir(ulong &ticket)
{
   ticket = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      ticket = t;
      return (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   }
   return 0;
}

//+------------------------------------------------------------------+
//| 平掉本 EA 所有持仓，全部成功返回 true                             |
//+------------------------------------------------------------------+
bool ClosePosition()
{
   bool allOk = true;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      if(trade.PositionClose(t) && trade.ResultRetcode() == TRADE_RETCODE_DONE)
      {
         GlobalVariableDel(gvPrefix + IntegerToString(posId));
      }
      else
      {
         PrintFormat("❌ 平仓失败 #%I64u retcode=%u %s", t, trade.ResultRetcode(), trade.ResultRetcodeDescription());
         allOk = false;
      }
   }
   return allOk;
}

//+------------------------------------------------------------------+
//| 保本 + 移动止损                                                   |
//+------------------------------------------------------------------+
void ManageTrailing()
{
   ulong ticket;
   int dir = GetPositionDir(ticket);
   if(dir == 0 || !PositionSelectByTicket(ticket)) return;

   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double open   = PositionGetDouble(POSITION_PRICE_OPEN);
   double curSL  = PositionGetDouble(POSITION_SL);
   double curTP  = PositionGetDouble(POSITION_TP);
   long   posId  = PositionGetInteger(POSITION_IDENTIFIER);

   double atrVal = GetEntryATR(posId);
   if(atrVal <= 0) return;

   double R         = atrVal * InpSL_ATR;
   double trailDist = atrVal * InpTrail_ATR;
   double step      = MathMax(atrVal * InpTrailStep_ATR, _Point);
   double minDist   = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   double beOffset  = InpBE_OffsetPts * _Point;

   if(dir > 0)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(bid - open < R * InpBE_R) return; // 未到保本触发

      double newSL = MathMax(open + beOffset, bid - trailDist);
      newSL = MathMin(newSL, bid - minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0 && newSL < curSL + step) return; // 只向有利方向、且满足最小步长
      if(!trade.PositionModify(ticket, newSL, curTP))
         PrintFormat("⚠ 移损失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
   else
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(open - ask < R * InpBE_R) return;

      double newSL = MathMin(open - beOffset, ask + trailDist);
      newSL = MathMax(newSL, ask + minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0 && newSL > curSL - step) return;
      if(!trade.PositionModify(ticket, newSL, curTP))
         PrintFormat("⚠ 移损失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
//| 读取开仓时保存的 ATR；丢失时用当前 ATR 补存                       |
//+------------------------------------------------------------------+
double GetEntryATR(const long posId)
{
   string name = gvPrefix + IntegerToString(posId);
   if(GlobalVariableCheck(name)) return GlobalVariableGet(name);

   double atr[];
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hATR, 0, 1, 1, atr) != 1 || atr[0] <= 0) return 0;
   GlobalVariableSet(name, atr[0]);
   PrintFormat("⚠ 持仓 %I64d 未找到开仓 ATR，改用当前 ATR=%.5f", posId, atr[0]);
   return atr[0];
}

//+------------------------------------------------------------------+
//| 清理已不存在持仓的全局变量（止损/止盈出场后留下的）               |
//+------------------------------------------------------------------+
void CleanupGlobals()
{
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringFind(name, gvPrefix) != 0) continue;
      long posId = StringToInteger(StringSubstr(name, StringLen(gvPrefix)));
      bool alive = false;
      for(int j = PositionsTotal() - 1; j >= 0; j--)
      {
         if(PositionGetTicket(j) == 0) continue;
         if(PositionGetInteger(POSITION_IDENTIFIER) == posId) { alive = true; break; }
      }
      if(!alive) GlobalVariableDel(name);
   }
}

//+------------------------------------------------------------------+
//| 持仓被服务器止损/止盈平掉时清理                                   |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD) CleanupGlobals();
}
//+------------------------------------------------------------------+
