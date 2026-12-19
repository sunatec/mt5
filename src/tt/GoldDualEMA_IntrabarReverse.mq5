// ==================================================================
// XAU_DualMA_Cross_Align_State_Intrabar_Research.mq5
// 双均线“盘中交叉 OR 盘中方向统一持续状态”研究版 v1.20
//
// 重要：盘中 EMA 会随价格反复变化，信号可能在收盘前消失或反转；
//       本版本不再等待 K 线收盘，仅用于逐 tick 回测和模拟观察。
//
// 入场：
//   1. 当前形成中的 M5 EMA 与 M15 EMA 盘中交叉，立即按 M5 EMA 方向开仓。
//      每根 M5、每个方向的交叉只处理一次，避免同一交叉重复发单。
//   2. 当前形成中的两 EMA 斜率同升或同降时，统一方向模块处于可开仓状态。
//   3. 当前无持仓且统一状态仍存在时立即重开；同向持仓不加仓，反向先平再反手。
//   4. 两类手数均可设为 0，0 表示完全禁用该模块（也不触发平仓/反手）。
//   5. 初始 ATR 仍取最近已收盘 M5，避免盘中 ATR 持续变化；
//      开仓失败后同方向最多每 5 秒重试一次，避免向服务器连续发送请求。
//
// 出场沿用 EMA_Turn_M5 v1：1.5 ATR 初始止损、2R 止盈、1R 保本、
// 1.5 ATR 移动止损、0.2 ATR 步长；加入保本不被最小距离压低、完整返回码、
// 冻结距离、最小止盈距离及实际成交价检查。
// ==================================================================
#property copyright "Research"
#property version   "1.20"
#property strict
#include <Trade/Trade.mqh>

input group "———— 双均线信号 ————"
input int    InpEMAPeriodM5       = 20;       // M5 EMA 周期
input int    InpEMAPeriodM15      = 20;       // M15 EMA 周期
input group "———— 两类信号分别手数（0=禁用） ————"
input double InpCrossLots         = 0.01;     // 盘中均线交叉开仓手数
input double InpAlignLots         = 0.01;     // 盘中方向统一持续状态开仓手数
input group "———— 止损／止盈 ————"
input int    InpATRPeriod         = 14;       // ATR 周期（固定 M5）
input double InpSL_ATR            = 1.5;      // 初始止损=ATR×倍数（1R）
input double InpTP_R              = 2.0;      // 止盈=R×倍数（0=不设）
input group "———— 保本／移动止损 ————"
input double InpBE_R              = 1.0;      // 盈利达到 R×倍数时触发保本
input int    InpBE_OffsetPts      = 50;       // 保本偏移（点）
input double InpTrail_ATR         = 1.5;      // 保本后跟踪距离=ATR×倍数
input double InpTrailStep_ATR     = 0.2;      // 每次最少移动=ATR×倍数
input group "———— 开仓过滤 ————"
input int    InpMaxSpreadPts      = 350;      // 最大点差（点，0=不限）
input string InpSessionStart      = "00:00"; // 开仓时段开始（服务器时间）
input string InpSessionEnd        = "00:00"; // 开仓时段结束（可跨午夜）
input group "———— 周五强平 ————"
input bool   InpFridayClose       = false;    // 周五强平开关
input string InpFridayCloseTime   = "21:30"; // 周五强平时间（服务器时间）
input group "———— 其他 ————"
input long   InpMagicNum          = 20251213; // EA 魔术号（与旧版不同）
input int    InpSlippagePts       = 30;       // 允许滑点（点）

CTrade   trade;
int      hEMA5  = INVALID_HANDLE;
int      hEMA15 = INVALID_HANDLE;
int      hATR   = INVALID_HANDLE;
int      sessStartMin = 0, sessEndMin = 0, friCloseMin = 0;
string   gvPrefix;
double   pendingATR = 0;
datetime pendingATRTime = 0;
ulong    lastModifyTicket = 0;
double   lastModifySL = 0;
datetime lastModifyTime = 0;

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

int Sign(const double value)
{
   if(value > 0) return 1;
   if(value < 0) return -1;
   return 0;
}

double TickSize()
{
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   return (tick > 0) ? tick : _Point;
}

double RoundPrice(const double price)
{
   double tick = TickSize();
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   return NormalizeDouble(MathRound(price / tick) * tick, digits);
}

double CeilPrice(const double price)
{
   double tick = TickSize();
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   return NormalizeDouble(MathCeil((price - tick * 1e-9) / tick) * tick, digits);
}

double FloorPrice(const double price)
{
   double tick = TickSize();
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   return NormalizeDouble(MathFloor((price + tick * 1e-9) / tick) * tick, digits);
}

double StopDistance()
{
   return MathMax((SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point, TickSize());
}

double FreezeDistance()
{
   return (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL) + 1) * _Point;
}

double NormalizeVolume(const double lots)
{
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(step <= 0 || lots < minLot || lots > maxLot) return 0;
   double result = MathFloor((lots + 1e-12) / step) * step;
   result = MathMin(result, maxLot);
   return NormalizeDouble(result, 8);
}

bool InSession(const datetime t)
{
   if(sessStartMin == sessEndMin) return true;
   int m = MinuteOfDay(t);
   if(sessStartMin < sessEndMin) return (m >= sessStartMin && m < sessEndMin);
   return (m >= sessStartMin || m < sessEndMin);
}

bool IsFridayCloseTime()
{
   if(!InpFridayClose) return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return (dt.day_of_week == 5 && dt.hour * 60 + dt.min >= friCloseMin);
}

int OnInit()
{
   sessStartMin = ParseHHMM(InpSessionStart);
   sessEndMin   = ParseHHMM(InpSessionEnd);
   friCloseMin  = ParseHHMM(InpFridayCloseTime);
   if(sessStartMin < 0 || sessEndMin < 0 || friCloseMin < 0)
   {
      Print("时间参数格式错误，应为 HH:MM");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpEMAPeriodM5 < 2 || InpEMAPeriodM15 < 2 || InpATRPeriod < 1 ||
      InpSL_ATR <= 0 || InpTP_R < 0 || InpBE_R < 0 ||
      InpTrail_ATR <= 0 || InpTrailStep_ATR < 0 ||
      InpCrossLots < 0 || InpAlignLots < 0 || InpBE_OffsetPts < 0 || InpSlippagePts < 0)
   {
      Print("参数错误：请检查 EMA/ATR、手数、止盈、保本和移动止损参数");
      return INIT_PARAMETERS_INCORRECT;
   }
   if((InpCrossLots > 0 && NormalizeVolume(InpCrossLots) <= 0) ||
      (InpAlignLots > 0 && NormalizeVolume(InpAlignLots) <= 0))
   {
      Print("手数不符合品种最小手数、最大手数或手数步进");
      return INIT_PARAMETERS_INCORRECT;
   }

   hEMA5  = iMA(_Symbol, PERIOD_M5,  InpEMAPeriodM5,  0, MODE_EMA, PRICE_CLOSE);
   hEMA15 = iMA(_Symbol, PERIOD_M15, InpEMAPeriodM15, 0, MODE_EMA, PRICE_CLOSE);
   hATR   = iATR(_Symbol, PERIOD_M5, InpATRPeriod);
   if(hEMA5 == INVALID_HANDLE || hEMA15 == INVALID_HANDLE || hATR == INVALID_HANDLE)
   {
      Print("指标句柄创建失败");
      return INIT_FAILED;
   }

   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);
   gvPrefix = StringFormat("DMA_%s_%I64d_", _Symbol, InpMagicNum);
   CleanupGlobals();
   Print("双均线盘中交叉/方向统一研究版初始化成功；两个手数均为 0 时仅观察");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(hEMA5  != INVALID_HANDLE) IndicatorRelease(hEMA5);
   if(hEMA15 != INVALID_HANDLE) IndicatorRelease(hEMA15);
   if(hATR   != INVALID_HANDLE) IndicatorRelease(hATR);
}

void OnTick()
{
   if(IsFridayCloseTime()) ClosePosition("周五强平");
   CheckCrossSignal();      // 当前 M5、M15 EMA 盘中交叉时立即处理。
   ManageTrailing();
   CheckAlignmentState();   // 空仓时若盘中方向仍统一，立即重新开仓。
}

// 读取某个 M5 收盘时点之前最后一根已收盘 M15 EMA，以及其前一根 EMA。
bool ReadM15AtClose(const datetime closeTime, double &values[])
{
   int shift = iBarShift(_Symbol, PERIOD_M15, closeTime, false);
   if(shift < 0) return false;
   shift += 1;
   ArraySetAsSeries(values, true);
   return (CopyBuffer(hEMA15, 0, shift, 2, values) == 2);
}

// 盘中交叉：当前形成中的两根 EMA 与上一根 M5 收盘时的位置比较。
void CheckCrossSignal()
{
   if(InpCrossLots <= 0) return;
   datetime barTime = iTime(_Symbol, PERIOD_M5, 0);
   if(barTime == 0) return;

   double e5[], m15Live[], m15AtPreviousClose[];
   ArraySetAsSeries(e5, true);
   ArraySetAsSeries(m15Live, true);
   if(CopyBuffer(hEMA5, 0, 0, 2, e5) != 2) return;
   if(CopyBuffer(hEMA15, 0, 0, 2, m15Live) != 2) return;
   if(!ReadM15AtClose(barTime, m15AtPreviousClose)) return;

   int dir5 = Sign(e5[0] - e5[1]);
   double diffNow  = e5[0] - m15Live[0];
   double diffPrev = e5[1] - m15AtPreviousClose[0];
   bool crossed = (diffNow > 0 && diffPrev <= 0) || (diffNow < 0 && diffPrev >= 0);
   if(!crossed || dir5 == 0) return;

   static datetime lockedBar = 0;
   static int lockedDirection = 0;
   if(lockedBar == barTime && lockedDirection == dir5) return;
   lockedBar = barTime;
   lockedDirection = dir5;

   ulong ticket;
   int currentDir = GetPositionDir(ticket);
   if(currentDir == dir5) return;
   if(currentDir != 0 && !ClosePosition("盘中反向交叉"))
   {
      Print("旧仓平仓失败，本次不反手");
      return;
   }

   string reason;
   if(!EntryAllowed(reason))
   {
      PrintFormat("盘中均线交叉信号被过滤：%s", reason);
      return;
   }
   OpenPosition(dir5, InpCrossLots, "盘中均线交叉");
}

// 盘中方向统一：当前 M5、M15 EMA 相对各自上一根已收盘 EMA 的斜率同向。
void CheckAlignmentState()
{
   if(InpAlignLots <= 0) return;
   double e5[], m15Live[];
   ArraySetAsSeries(e5, true);
   ArraySetAsSeries(m15Live, true);
   if(CopyBuffer(hEMA5, 0, 0, 2, e5) != 2) return;
   if(CopyBuffer(hEMA15, 0, 0, 2, m15Live) != 2) return;

   int dir5  = Sign(e5[0] - e5[1]);
   int dir15 = Sign(m15Live[0] - m15Live[1]);
   if(dir5 == 0 || dir5 != dir15) return;

   ulong ticket;
   int currentDir = GetPositionDir(ticket);
   if(currentDir == dir5) return;

   static datetime lastAttempt = 0;
   static int lastDirection = 0;
   if(lastDirection == dir5 && TimeCurrent() - lastAttempt < 5) return;
   lastAttempt = TimeCurrent();
   lastDirection = dir5;

   if(currentDir != 0 && !ClosePosition("盘中方向统一反转"))
   {
      Print("统一方向反转时旧仓平仓失败，本次不反手");
      return;
   }
   string reason;
   if(!EntryAllowed(reason))
   {
      PrintFormat("盘中方向统一状态开仓被过滤：%s", reason);
      return;
   }
   OpenPosition(dir5, InpAlignLots, "盘中方向统一持续");
}

bool EntryAllowed(string &reason)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0)
   {
      reason = "报价无效";
      return false;
   }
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

bool InitialStopsValid(const int dir, const double sl, const double tp)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double minDist = StopDistance();
   if(dir > 0)
   {
      if(sl <= 0 || bid - sl < minDist) return false;
      if(tp > 0 && tp - bid < minDist) return false;
   }
   else
   {
      if(sl <= 0 || sl - ask < minDist) return false;
      if(tp > 0 && ask - tp < minDist) return false;
   }
   return true;
}

void OpenPosition(const int dir, const double requestedLots, const string module)
{
   double atr[];
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hATR, 0, 1, 1, atr) != 1 || atr[0] <= 0)
   {
      Print("ATR 读取失败，放弃开仓");
      return;
   }
   double lots = NormalizeVolume(requestedLots);
   if(lots <= 0)
   {
      Print("规范化手数无效，放弃开仓");
      return;
   }
   double atrVal = atr[0];
   double R = atrVal * InpSL_ATR;
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double price = (dir > 0) ? ask : bid;
   double sl = RoundPrice(price - dir * R);
   double tp = (InpTP_R > 0) ? RoundPrice(price + dir * R * InpTP_R) : 0;
   if(!InitialStopsValid(dir, sl, tp))
   {
      PrintFormat("%s 开仓取消：止损或止盈距离不足，R=%.*f", module,
                  (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS), R);
      return;
   }

   pendingATR = atrVal;
   pendingATRTime = TimeCurrent();
   bool ok = (dir > 0)
             ? trade.Buy(lots, _Symbol, 0.0, sl, tp, "DMA_" + module)
             : trade.Sell(lots, _Symbol, 0.0, sl, tp, "DMA_" + module);
   uint rc = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED && rc != TRADE_RETCODE_DONE_PARTIAL))
   {
      PrintFormat("%s 开仓失败 retcode=%u %s", module, rc, trade.ResultRetcodeDescription());
      return;
   }

   ulong ticket;
   if(GetPositionDir(ticket) != 0 && PositionSelectByTicket(ticket))
   {
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      GlobalVariableSet(gvPrefix + IntegerToString(posId), atrVal);
      double actualOpen = PositionGetDouble(POSITION_PRICE_OPEN);
      double actualSL = RoundPrice(actualOpen - dir * R);
      double actualTP = (InpTP_R > 0) ? RoundPrice(actualOpen + dir * R * InpTP_R) : 0;
      double oldSL = PositionGetDouble(POSITION_SL);
      double oldTP = PositionGetDouble(POSITION_TP);
      PrintFormat("%s 开仓确认 #%I64u 手数=%.2f 实际价=%.*f R=%.*f retcode=%u",
                  module, ticket, lots,
                  (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS), actualOpen,
                  (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS), R, rc);
      if(InitialStopsValid(dir, actualSL, actualTP) &&
         (MathAbs(actualSL - oldSL) >= TickSize() || MathAbs(actualTP - oldTP) >= TickSize()))
      {
         bool modified = trade.PositionModify(ticket, actualSL, actualTP);
         uint mrc = trade.ResultRetcode();
         if(!modified || (mrc != TRADE_RETCODE_DONE && mrc != TRADE_RETCODE_NO_CHANGES))
            PrintFormat("按实际成交价校正止损/止盈失败 #%I64u retcode=%u %s；保留原服务器止损/止盈",
                        ticket, mrc, trade.ResultRetcodeDescription());
      }
      else if(MathAbs(actualSL - oldSL) >= TickSize() || MathAbs(actualTP - oldTP) >= TickSize())
      {
         PrintFormat("实际成交价校正后的止损/止盈距离不足，保留原止损/止盈 #%I64u", ticket);
      }
   }
   else
   {
      PrintFormat("%s 请求已接受 retcode=%u %s；等待持仓出现后补存 ATR", module, rc, trade.ResultRetcodeDescription());
   }
}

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

bool ClosePosition(const string reason)
{
   bool allOk = true;
   bool found = false;
   static datetime lastAttempt = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      found = true;
      if(TimeCurrent() == lastAttempt) return false;
      lastAttempt = TimeCurrent();
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      bool ok = trade.PositionClose(t);
      uint rc = trade.ResultRetcode();
      if(ok && rc == TRADE_RETCODE_DONE)
      {
         GlobalVariableDel(gvPrefix + IntegerToString(posId));
         PrintFormat("平仓成功 #%I64u 原因=%s", t, reason);
      }
      else
      {
         PrintFormat("平仓失败/未完全结束 #%I64u retcode=%u %s", t, rc, trade.ResultRetcodeDescription());
         allOk = false;
      }
   }
   if(!found) return true;
   return allOk;
}

bool CanModifyPositionStops(const int dir, const double currentSL, const double currentTP, const double newSL)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double required = MathMax(StopDistance(), FreezeDistance());
   double freeze = FreezeDistance();
   if(dir > 0)
   {
      if(newSL <= 0 || bid - newSL < required) return false;
      if(currentSL > 0 && MathAbs(bid - currentSL) <= freeze) return false;
      if(currentTP > 0 && MathAbs(currentTP - bid) <= freeze) return false;
   }
   else
   {
      if(newSL <= 0 || newSL - ask < required) return false;
      if(currentSL > 0 && MathAbs(currentSL - ask) <= freeze) return false;
      if(currentTP > 0 && MathAbs(currentTP - ask) <= freeze) return false;
   }
   return true;
}

void AttemptTrailingModify(const ulong ticket, const double newSL, const double currentTP)
{
   if(ticket == lastModifyTicket && MathAbs(newSL - lastModifySL) < TickSize() * 0.1 &&
      TimeCurrent() - lastModifyTime < 5) return;
   lastModifyTicket = ticket;
   lastModifySL = newSL;
   lastModifyTime = TimeCurrent();
   bool ok = trade.PositionModify(ticket, newSL, currentTP);
   uint rc = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_NO_CHANGES))
      PrintFormat("移损失败 #%I64u retcode=%u %s", ticket, rc, trade.ResultRetcodeDescription());
}

void ManageTrailing()
{
   ulong ticket;
   int dir = GetPositionDir(ticket);
   if(dir == 0 || !PositionSelectByTicket(ticket)) return;

   double open = PositionGetDouble(POSITION_PRICE_OPEN);
   double curSL = PositionGetDouble(POSITION_SL);
   double curTP = PositionGetDouble(POSITION_TP);
   long posId = PositionGetInteger(POSITION_IDENTIFIER);
   double atrVal = GetEntryATR(posId);
   if(atrVal <= 0) return;

   double R = atrVal * InpSL_ATR;
   double trailDist = atrVal * InpTrail_ATR;
   double step = MathMax(atrVal * InpTrailStep_ATR, TickSize());
   double beOffset = InpBE_OffsetPts * _Point;

   if(dir > 0)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(bid - open < R * InpBE_R) return;
      double desired = MathMax(open + beOffset, bid - trailDist);
      double newSL = CeilPrice(desired); // 向上取整，绝不把保本价压到目标以下。
      if(curSL > 0 && newSL < curSL + step) return;
      if(!CanModifyPositionStops(dir, curSL, curTP, newSL)) return;
      AttemptTrailingModify(ticket, newSL, curTP);
   }
   else
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(open - ask < R * InpBE_R) return;
      double desired = MathMin(open - beOffset, ask + trailDist);
      double newSL = FloorPrice(desired); // 向下取整，绝不把保本价压到目标以上。
      if(curSL > 0 && newSL > curSL - step) return;
      if(!CanModifyPositionStops(dir, curSL, curTP, newSL)) return;
      AttemptTrailingModify(ticket, newSL, curTP);
   }
}

double GetEntryATR(const long posId)
{
   string name = gvPrefix + IntegerToString(posId);
   if(GlobalVariableCheck(name)) return GlobalVariableGet(name);
   if(pendingATR > 0 && TimeCurrent() - pendingATRTime <= 120)
   {
      GlobalVariableSet(name, pendingATR);
      PrintFormat("持仓 %I64d 使用待确认开仓 ATR=%.5f", posId, pendingATR);
      return pendingATR;
   }
   double atr[];
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hATR, 0, 1, 1, atr) != 1 || atr[0] <= 0) return 0;
   GlobalVariableSet(name, atr[0]);
   PrintFormat("持仓 %I64d 未找到开仓 ATR，改用当前 ATR=%.5f", posId, atr[0]);
   return atr[0];
}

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
         if(PositionGetInteger(POSITION_IDENTIFIER) == posId)
         {
            alive = true;
            break;
         }
      }
      if(!alive) GlobalVariableDel(name);
   }
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   CleanupGlobals();
   ulong ticket;
   if(pendingATR > 0 && GetPositionDir(ticket) != 0 && PositionSelectByTicket(ticket))
   {
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      string name = gvPrefix + IntegerToString(posId);
      if(!GlobalVariableCheck(name)) GlobalVariableSet(name, pendingATR);
   }
}