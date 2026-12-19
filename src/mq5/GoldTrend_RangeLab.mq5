// ==================================================================
// 【功能说明】GoldTrend_RangeLab —— GoldTrend + 横盘空窗期补位策略实验平台
//
// 结构：
//   - 主引擎：100% 保留 GoldTrend_EMA_ER_ATR（M5 EMA20 拐头 + ER>=0.15 + M15 EMA15 锚 + ATR 移动止损）
//   - 补位引擎（严格单仓互斥，仅在 GoldTrend 空仓且 ER < 0.15 横盘空窗期介入）：
//       1. RANGE_MEAN_REVERSION  : 低波均值回归（布林带 / Keltner 通道 + RSI 超买超卖 + 中轨固定止盈）
//       2. RANGE_LIQUIDITY_SWEEP : 箱体假突破收回 / 流动性猎杀（刺破前高低点后收回箱体内，针尖外窄止损）
// ==================================================================
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>

enum ENUM_RANGE_ENGINE
{
   RANGE_OFF             = 0, // 关闭横盘补位（纯 Trend 基准）
   RANGE_MEAN_REVERSION  = 1, // 方案1：低波通道 + RSI 中轨回归
   RANGE_LIQUIDITY_SWEEP = 2  // 方案2：箱体假突破收回（流动性猎杀）
};

enum ENUM_ANCHOR_TF
{
   ANCHOR_OFF = 0,
   ANCHOR_M15 = 1,
   ANCHOR_H1  = 2
};

enum ENUM_POS_MODE
{
   POS_NONE  = 0,
   POS_TREND = 1,
   POS_RANGE = 2
};

// ==================== 1. 总控与共享参数 ====================
input group "=== 1. 总控与共享风控 ==="
input bool              InpEnableTrend        = true;                 // 启用主引擎 GoldTrend
input ENUM_RANGE_ENGINE InpRangeEngine        = RANGE_MEAN_REVERSION; // 横盘补位模块
input double            InpLots               = 0.01;                 // 固定手数（严格单仓）
input bool              InpTrendOverrideRange = true;                 // Trend 信号触发时是否平掉持仓中的横盘单切入趋势
input double            InpMaxSpreadUSD       = 0.50;                 // 最大点差（美元）
input string            InpSessionStart       = "00:00";              // Trend 交易时段开始
input string            InpSessionEnd         = "00:00";              // Trend 交易时段结束
input bool              InpFridayClose        = true;                 // 周五强平开关
input string            InpFridayCloseTime    = "21:30";              // 周五强平时间
input long              InpMagicNum           = 20261202;             // EA 魔术号
input int               InpSlippagePts        = 200;                  // 允许滑点（点）

// ==================== 2. 主引擎 GoldTrend 参数 ====================
input group "=== 2. GoldTrend 主引擎（与实盘一致） ==="
input int               InpTrendEMAPeriod     = 20;
input double            InpTrendMinSlopeATR   = 0.03;
input bool              InpTrendUseERFilter   = true;
input int               InpERPeriod           = 12;
input double            InpERMin              = 0.15;
input ENUM_ANCHOR_TF    InpAnchor             = ANCHOR_M15;
input int               InpAnchorEMAPeriod    = 15;
input int               InpATRPeriod          = 14;
input double            InpTrendSL_ATR        = 1.5;
input double            InpTrendTP_R          = 0.0;
input double            InpTrendBE_R          = 0.6;
input double            InpTrendBE_OffsetUSD  = 0.80;
input double            InpTrendTrail_ATR     = 1.2;
input double            InpTrendTrailStep_ATR = 0.2;

// ==================== 3. 横盘空窗期公共过滤与风控 ====================
input group "=== 3. 横盘补位公共过滤与风控 ==="
input double            InpRangeMaxER         = 0.15;                 // 横盘模块允许的最大 M5 ER（<=0 不限，0.15=仅Trend空窗，0.25~0.35=轻度震荡）
input double            InpRangeMaxADX        = 22.0;                 // M15 ADX 上限（<=0 关闭，高于视为剧烈洗盘观望）
input int               InpRangeADXPeriod     = 14;                   // M15 ADX 周期
input bool              InpRangeUseH1Filter   = false;                // 启用 H1 EMA50 顺势/走平防逆势过滤（单边时禁逆势假突破）
input int               InpRangeH1MAPeriod    = 50;                   // H1 趋势均线周期
input double            InpRangeH1FlatATRMult = 0.25;                 // H1 3根斜率超 ATR×倍数视为明显单边
input double            InpRangeH1BreakATRMult= 0.80;                 // 价格偏离 H1 均线超 ATR×倍数视为加速单边
input double            InpRangeDailyMaxLoss  = 0.0;                  // 横盘模块日内最大亏损熔断（美元，<=0关闭，不影响Trend）
input bool              InpRangeUseSession    = false;                // true=横盘模块仅在指定时段开仓（如亚盘 01:00-08:00）
input string            InpRangeSessStart     = "01:00";              // 横盘模块开始时间（服务器时间）
input string            InpRangeSessEnd       = "08:00";              // 横盘模块结束时间（服务器时间）
input double            InpRangeSLBufATR      = 0.35;                 // 极值外止损缓冲（M5 ATR 倍数）
input double            InpRangeMinSLUSD      = 1.20;                 // 横盘单最小止损（美元）
input double            InpRangeMaxSLUSD      = 3.00;                 // 横盘单最大止损上限（美元，超限放弃开仓）
input double            InpRangeFixedTP_R     = 0.0;                  // 固定 R 止盈（>0 覆盖中轨/箱体目标；0=用结构目标）
input double            InpRangeBE_R          = 0.0;                  // 横盘单保本触发 R（0=不移保本，安心吃固定TP）
input double            InpRangeBE_OffsetUSD  = 0.20;                 // 横盘单保本偏移（美元）
input int               InpRangeMaxHoldBars   = 12;                   // 横盘单最长持仓 M5 K线数（0=不限，12=1小时超时平仓）
input int               InpRangeCooldownBars  = 3;                    // 横盘单止损后冷却 M5 K线数（0=不冷却）

// ==================== 4. 方案1：低波均值回归参数 ====================
input group "=== 4. 方案1：布林/Keltner + RSI 中轨回归 ==="
input bool              InpUseKeltner         = false;                // false=布林带(20,dev)；true=Keltner(EMA20 ± k*ATR)
input int               InpBBPeriod           = 20;
input double            InpBBDeviation        = 2.0;
input double            InpKC_ATRMult         = 1.8;                  // Keltner 通道 ATR 倍数
input int               InpRSIPeriod          = 14;
input double            InpRSILow             = 35.0;                 // 做多 RSI 门槛（过去2根最低RSI <= 该值）
input double            InpRSIHigh            = 65.0;                 // 做空 RSI 门槛（过去2根最高RSI >= 该值）
input double            InpMinMidDistATR      = 0.6;                  // 进场价到中轨最小空间（M5 ATR倍数，保证盈亏比）
input bool              InpMRRequireReversal  = true;                 // 要求收盘 K 线反向收阳/收阴确认

// ==================== 5. 方案2：箱体假突破收回参数 ====================
input group "=== 5. 方案2：箱体流动性假突破收回 ==="
input int               InpBoxLookback        = 20;                   // 箱体回看 M5 K线数（shift 2..N+1）
input double            InpBoxMinATR          = 1.5;                  // 最小箱体高度（M5 ATR倍数，太窄无空间）
input double            InpBoxMaxATR          = 5.5;                  // 最大箱体高度（M5 ATR倍数，太宽非横盘）
input double            InpSweepMinPenATR     = 0.10;                 // 最小刺破箱体边界幅度（M5 ATR倍数）
input double            InpSweepTP_BoxFrac    = 0.60;                 // 止盈目标占箱体高度比例（0.5=中轴, 0.75=近对侧）
input double            InpSweepMinRR         = 0.90;                 // 最小盈亏比门槛（TP/SL < 该值放弃）

// ==================== 全局运行时状态 ====================
CTrade trade;

int hEMA_M5     = INVALID_HANDLE;
int hATR_M5     = INVALID_HANDLE;
int hEMA_Anchor = INVALID_HANDLE;
int hADX_M15    = INVALID_HANDLE;
int hBB_M5      = INVALID_HANDLE;
int hRSI_M5     = INVALID_HANDLE;
int hH1_MA      = INVALID_HANDLE;
int hH1_ATR     = INVALID_HANDLE;

ENUM_TIMEFRAMES anchorTF = PERIOD_M15;
datetime lastM5BarTime   = 0;
int      sessStartMin    = 0, sessEndMin = 0, friCloseMin = 0;
int      rngStartMin     = 0, rngEndMin  = 0;
string   gvPrefix        = "";
datetime lastRangeLossBar   = 0;
datetime dailyRangeDayStart = 0;
double   dailyRangeNet      = 0.0;

// ==================== 工具函数 ====================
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

bool InWindow(const datetime t, const int startMin, const int endMin)
{
   if(startMin == endMin) return true;
   int m = MinuteOfDay(t);
   if(startMin < endMin) return (m >= startMin && m < endMin);
   return (m >= startMin || m < endMin);
}

bool IsFridayCloseTime()
{
   if(!InpFridayClose) return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return (dt.day_of_week == 5 && dt.hour * 60 + dt.min >= friCloseMin);
}

bool CommonEntryAllowed(const bool forRange)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0) return false;
   if(InpMaxSpreadUSD > 0.0 && (ask - bid) > InpMaxSpreadUSD) return false;
   if(InpFridayClose && IsFridayCloseTime()) return false;
   if(!forRange)
      return InWindow(TimeCurrent(), sessStartMin, sessEndMin);
   if(InpRangeUseSession)
      return InWindow(TimeCurrent(), rngStartMin, rngEndMin);
   return InWindow(TimeCurrent(), sessStartMin, sessEndMin);
}

double CalcER(const int period)
{
   double c_new = iClose(_Symbol, PERIOD_M5, 1);
   double c_old = iClose(_Symbol, PERIOD_M5, period + 1);
   if(c_new <= 0.0 || c_old <= 0.0) return 0.0;
   double path = 0.0;
   for(int k = 1; k <= period; k++)
      path += MathAbs(iClose(_Symbol, PERIOD_M5, k) - iClose(_Symbol, PERIOD_M5, k + 1));
   if(path <= 0.0) return 0.0;
   return MathAbs(c_new - c_old) / path;
}

bool ReadM15ADX(double &adxOut)
{
   adxOut = 0.0;
   if(hADX_M15 == INVALID_HANDLE) return false;
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(hADX_M15, 0, 1, 1, buf) != 1) return false;
   if(!MathIsValidNumber(buf[0]) || buf[0] < 0.0) return false;
   adxOut = buf[0];
   return true;
}

// ==================== 全局变量持久化 ====================
string GvKey(const string tag, const long posId) { return gvPrefix + tag + "_" + IntegerToString(posId); }

void SaveTrendMeta(const long posId, const double atrVal)
{
   GlobalVariableSet(GvKey("MODE", posId), (double)POS_TREND);
   GlobalVariableSet(GvKey("ATR", posId), atrVal);
}

void SaveRangeMeta(const long posId, const double initR, const datetime openBarTime)
{
   GlobalVariableSet(GvKey("MODE", posId), (double)POS_RANGE);
   GlobalVariableSet(GvKey("R", posId), initR);
   GlobalVariableSet(GvKey("BAR", posId), (double)openBarTime);
}

void DeletePosMeta(const long posId)
{
   GlobalVariableDel(GvKey("MODE", posId));
   GlobalVariableDel(GvKey("ATR", posId));
   GlobalVariableDel(GvKey("R", posId));
   GlobalVariableDel(GvKey("BAR", posId));
}

ENUM_POS_MODE GetPosMode(const long posId, const string comment)
{
   string k = GvKey("MODE", posId);
   if(GlobalVariableCheck(k))
   {
      int v = (int)MathRound(GlobalVariableGet(k));
      if(v == (int)POS_TREND) return POS_TREND;
      if(v == (int)POS_RANGE) return POS_RANGE;
   }
   if(StringFind(comment, "RNG_") >= 0) return POS_RANGE;
   return POS_TREND;
}

void CleanupGlobals()
{
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringFind(name, gvPrefix) != 0) continue;
      int lastU = -1;
      for(int c = StringLen(name) - 1; c >= 0; c--)
      {
         if(StringGetCharacter(name, c) == '_') { lastU = c; break; }
      }
      if(lastU < 0) continue;
      long posId = StringToInteger(StringSubstr(name, lastU + 1));
      if(posId <= 0) continue;
      bool alive = false;
      for(int j = PositionsTotal() - 1; j >= 0; j--)
      {
         ulong t = PositionGetTicket(j);
         if(t == 0 || !PositionSelectByTicket(t)) continue;
         if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
            PositionGetInteger(POSITION_MAGIC) == InpMagicNum &&
            (long)PositionGetInteger(POSITION_IDENTIFIER) == posId)
         {
            alive = true;
            break;
         }
      }
      if(!alive) GlobalVariableDel(name);
   }
}

int GetOpenPosition(ulong &ticketOut, long &posIdOut, ENUM_POS_MODE &modeOut)
{
   ticketOut = 0; posIdOut = 0; modeOut = POS_NONE;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      ticketOut = t;
      posIdOut  = (long)PositionGetInteger(POSITION_IDENTIFIER);
      modeOut   = GetPosMode(posIdOut, PositionGetString(POSITION_COMMENT));
      return (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   }
   return 0;
}

bool CloseAllPositions()
{
   bool ok = true;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      long pid = (long)PositionGetInteger(POSITION_IDENTIFIER);
      if(trade.PositionClose(t) && trade.ResultRetcode() == TRADE_RETCODE_DONE)
         DeletePosMeta(pid);
      else
         ok = false;
   }
   return ok;
}

// ==================== 主引擎：GoldTrend ====================
int AnchorDir()
{
   if(InpAnchor == ANCHOR_OFF || hEMA_Anchor == INVALID_HANDLE) return 0;
   double e[];
   ArraySetAsSeries(e, true);
   if(CopyBuffer(hEMA_Anchor, 0, 1, 1, e) != 1) return 0;
   double c1 = iClose(_Symbol, anchorTF, 1);
   if(c1 <= 0.0 || e[0] <= 0.0) return 0;
   return (c1 > e[0]) ? 1 : -1;
}

bool OpenTrendPosition(const int dir, const double atrVal)
{
   double R = atrVal * InpTrendSL_ATR;
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   if(R < minDist) return false;

   bool ok = false;
   if(dir > 0)
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double sl = NormalizeDouble(price - R, digits);
      double tp = (InpTrendTP_R > 0.0 ? NormalizeDouble(price + R * InpTrendTP_R, digits) : 0.0);
      ok = trade.Buy(InpLots, _Symbol, price, sl, tp, "TREND");
   }
   else
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl = NormalizeDouble(price + R, digits);
      double tp = (InpTrendTP_R > 0.0 ? NormalizeDouble(price - R * InpTrendTP_R, digits) : 0.0);
      ok = trade.Sell(InpLots, _Symbol, price, sl, tp, "TREND");
   }
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
      return false;

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   if(GetOpenPosition(t, pid, pm) != 0 && pid > 0)
      SaveTrendMeta(pid, atrVal);
   return true;
}

bool EvaluateTrendOnNewBar(const double erVal, const double atrVal, bool &openedOrHandledTrend)
{
   openedOrHandledTrend = false;
   if(!InpEnableTrend) return true;

   double ema[];
   ArraySetAsSeries(ema, true);
   if(CopyBuffer(hEMA_M5, 0, 1, 3, ema) != 3) return false;

   double slope    = ema[0] - ema[1];
   double minSlope = InpTrendMinSlopeATR * atrVal;
   bool   slopeOk  = (MathAbs(slope) > minSlope);
   int    signal   = 0;
   if(slope < 0.0 && ema[1] >= ema[2] && slopeOk) signal = -1;
   if(slope > 0.0 && ema[1] <= ema[2] && slopeOk) signal =  1;
   if(signal == 0) return true;

   if(InpTrendUseERFilter && erVal < InpERMin) return true;

   int anchor = AnchorDir();
   if(anchor != 0 && signal != anchor) return true;

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   int dir = GetOpenPosition(t, pid, pm);

   if(dir != 0)
   {
      if(pm == POS_TREND)
      {
         if(dir == signal) return true;
         if(!CloseAllPositions()) return true;
      }
      else // POS_RANGE
      {
         if(!InpTrendOverrideRange) return true;
         if(!CloseAllPositions()) return true;
      }
   }

   if(!CommonEntryAllowed(false)) return true;

   if(OpenTrendPosition(signal, atrVal))
      openedOrHandledTrend = true;
   return true;
}

void ManageTrendTrailing(const ulong ticket, const long posId, const int dir)
{
   if(!PositionSelectByTicket(ticket)) return;

   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double open   = PositionGetDouble(POSITION_PRICE_OPEN);
   double curSL  = PositionGetDouble(POSITION_SL);
   double curTP  = PositionGetDouble(POSITION_TP);

   string kAtr = GvKey("ATR", posId);
   double atrVal = 0.0;
   if(GlobalVariableCheck(kAtr))
      atrVal = GlobalVariableGet(kAtr);
   else
   {
      double a[];
      ArraySetAsSeries(a, true);
      if(CopyBuffer(hATR_M5, 0, 1, 1, a) == 1 && a[0] > 0.0) { atrVal = a[0]; GlobalVariableSet(kAtr, atrVal); }
   }
   if(atrVal <= 0.0) return;

   double R         = atrVal * InpTrendSL_ATR;
   double trailDist = atrVal * InpTrendTrail_ATR;
   double step      = MathMax(atrVal * InpTrendTrailStep_ATR, _Point);
   double minDist   = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;

   if(dir > 0)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(bid - open < R * InpTrendBE_R) return;
      double newSL = MathMax(open + InpTrendBE_OffsetUSD, bid - trailDist);
      newSL = MathMin(newSL, bid - minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0.0 && newSL < curSL + step) return;
      trade.PositionModify(ticket, newSL, curTP);
   }
   else
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(open - ask < R * InpTrendBE_R) return;
      double newSL = MathMin(open - InpTrendBE_OffsetUSD, ask + trailDist);
      newSL = MathMax(newSL, ask + minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0.0 && newSL > curSL - step) return;
      trade.PositionModify(ticket, newSL, curTP);
   }
}

// ==================== 横盘空窗期补位引擎 ====================
bool OpenRangeOrder(const int dir, const double rawSL, const double structTP, const string tag, const datetime curBar)
{
   int    digits  = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double price   = (dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID));
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;

   double slDist = (dir > 0 ? (price - rawSL) : (rawSL - price));
   if(slDist <= 0.0) return false;
   if(InpRangeMaxSLUSD > 0.0 && slDist > InpRangeMaxSLUSD) return false;
   if(InpRangeMinSLUSD > 0.0 && slDist < InpRangeMinSLUSD) slDist = InpRangeMinSLUSD;
   if(slDist < minDist) slDist = minDist;

   double sl = NormalizeDouble(dir > 0 ? (price - slDist) : (price + slDist), digits);

   double tp = 0.0;
   if(InpRangeFixedTP_R > 0.0)
   {
      double tpDist = MathMax(slDist * InpRangeFixedTP_R, minDist);
      tp = NormalizeDouble(dir > 0 ? (price + tpDist) : (price - tpDist), digits);
   }
   else if(structTP > 0.0)
   {
      double tpDist = (dir > 0 ? (structTP - price) : (price - structTP));
      if(tpDist < minDist) return false;
      tp = NormalizeDouble(structTP, digits);
   }

   bool ok = (dir > 0)
             ? trade.Buy(InpLots, _Symbol, price, sl, tp, tag)
             : trade.Sell(InpLots, _Symbol, price, sl, tp, tag);
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
      return false;

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   if(GetOpenPosition(t, pid, pm) != 0 && pid > 0)
      SaveRangeMeta(pid, slDist, curBar);
   return true;
}

bool EvaluateRangeH1Filter(const double ask, const double bid, bool &allowBuy, bool &allowSell)
{
   allowBuy = true;
   allowSell = true;
   if(!InpRangeUseH1Filter) return true;
   if(hH1_MA == INVALID_HANDLE) return false;

   double ma[];
   ArraySetAsSeries(ma, true);
   if(CopyBuffer(hH1_MA, 0, 1, 4, ma) < 4) return false;
   double curMA = ma[0], prevMA = ma[3];
   if(!MathIsValidNumber(curMA) || curMA <= 0.0 || !MathIsValidNumber(prevMA) || prevMA <= 0.0)
      return false;

   double atrVal = 0.0;
   double ha[];
   ArraySetAsSeries(ha, true);
   if(hH1_ATR != INVALID_HANDLE && CopyBuffer(hH1_ATR, 0, 1, 1, ha) == 1 && ha[0] > 0.0)
      atrVal = ha[0];

   if(atrVal <= 0.0)
   {
      allowBuy  = (bid > curMA);
      allowSell = (ask < curMA);
      return true;
   }

   double slope = curMA - prevMA;
   double flatT = atrVal * MathMax(0.0, InpRangeH1FlatATRMult);
   double brkD  = atrVal * MathMax(0.0, InpRangeH1BreakATRMult);

   bool strongBear = ((flatT > 0.0 && slope < -flatT) || (brkD > 0.0 && (curMA - bid) >= brkD));
   bool strongBull = ((flatT > 0.0 && slope >  flatT) || (brkD > 0.0 && (ask - curMA) >= brkD));
   allowBuy  = !strongBear;
   allowSell = !strongBull;
   return true;
}

datetime GetServerDayStart(const datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   dt.hour = 0; dt.min = 0; dt.sec = 0;
   return StructToTime(dt);
}

void EvaluateRangeOnNewBar(const double erVal, const double atrVal, const datetime curBar)
{
   if(InpRangeEngine == RANGE_OFF) return;

   // 日切重置横盘日内盈亏计数
   datetime todayStart = GetServerDayStart(TimeCurrent());
   if(todayStart != dailyRangeDayStart)
   {
      dailyRangeDayStart = todayStart;
      dailyRangeNet      = 0.0;
   }

   if(InpRangeDailyMaxLoss > 0.0 && dailyRangeNet <= -InpRangeDailyMaxLoss) return;

   // 严格单仓：已有持仓直接跳过
   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   if(GetOpenPosition(t, pid, pm) != 0) return;

   // ER 上限过滤
   if(InpRangeMaxER > 0.0 && erVal >= InpRangeMaxER) return;

   if(InpRangeMaxADX > 0.0)
   {
      double adx = 0.0;
      if(!ReadM15ADX(adx) || adx >= InpRangeMaxADX) return;
   }

   if(InpRangeCooldownBars > 0 && lastRangeLossBar > 0)
   {
      int barsPassed = (int)((curBar - lastRangeLossBar) / PeriodSeconds(PERIOD_M5));
      if(barsPassed < InpRangeCooldownBars) return;
   }

   if(!CommonEntryAllowed(true)) return;

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   bool allowBuyH1 = true, allowSellH1 = true;
   if(!EvaluateRangeH1Filter(ask, bid, allowBuyH1, allowSellH1)) return;

   // ---------- 方案 1：低波均值回归（布林 / Keltner + RSI + 中轨固定止盈） ----------
   if(InpRangeEngine == RANGE_MEAN_REVERSION)
   {
      MqlRates bars[];
      ArraySetAsSeries(bars, true);
      if(CopyRates(_Symbol, PERIOD_M5, 1, 2, bars) < 2) return;
      MqlRates b1 = bars[0];

      double rsi[];
      ArraySetAsSeries(rsi, true);
      if(CopyBuffer(hRSI_M5, 0, 1, 2, rsi) < 2) return;
      double rsiMin2 = MathMin(rsi[0], rsi[1]);
      double rsiMax2 = MathMax(rsi[0], rsi[1]);

      double upper = 0.0, middle = 0.0, lower = 0.0;
      if(!InpUseKeltner)
      {
         double u[], m[], l[];
         ArraySetAsSeries(u, true); ArraySetAsSeries(m, true); ArraySetAsSeries(l, true);
         if(CopyBuffer(hBB_M5, 1, 1, 1, u) != 1) return;
         if(CopyBuffer(hBB_M5, 0, 1, 1, m) != 1) return;
         if(CopyBuffer(hBB_M5, 2, 1, 1, l) != 1) return;
         upper = u[0]; middle = m[0]; lower = l[0];
      }
      else
      {
         double e[];
         ArraySetAsSeries(e, true);
         if(CopyBuffer(hEMA_M5, 0, 1, 1, e) != 1) return;
         middle = e[0];
         upper  = middle + InpKC_ATRMult * atrVal;
         lower  = middle - InpKC_ATRMult * atrVal;
      }

      double minMidRoom = InpMinMidDistATR * atrVal;

      bool buyRev  = (!InpMRRequireReversal || b1.close > b1.open);
      bool sellRev = (!InpMRRequireReversal || b1.close < b1.open);

      if(allowBuyH1 && b1.low <= lower && buyRev && rsiMin2 <= InpRSILow && (middle - ask) >= minMidRoom)
      {
         double rawSL = b1.low - InpRangeSLBufATR * atrVal;
         OpenRangeOrder(1, rawSL, middle, "RNG_MR", curBar);
         return;
      }
      if(allowSellH1 && b1.high >= upper && sellRev && rsiMax2 >= InpRSIHigh && (bid - middle) >= minMidRoom)
      {
         double rawSL = b1.high + InpRangeSLBufATR * atrVal;
         OpenRangeOrder(-1, rawSL, middle, "RNG_MR", curBar);
         return;
      }
      return;
   }

   // ---------- 方案 2：箱体假突破收回（Liquidity Sweep / Turtle Soup） ----------
   if(InpRangeEngine == RANGE_LIQUIDITY_SWEEP)
   {
      int lookback = MathMax(5, InpBoxLookback);
      int needed   = lookback + 1; // index 0 = shift 1 (当前已收K线), index 1..lookback = 箱体历史
      MqlRates bars[];
      ArraySetAsSeries(bars, true);
      if(CopyRates(_Symbol, PERIOD_M5, 1, needed, bars) < needed) return;

      MqlRates b1 = bars[0];
      double boxHigh = bars[1].high;
      double boxLow  = bars[1].low;
      for(int i = 2; i <= lookback; i++)
      {
         if(bars[i].high > boxHigh) boxHigh = bars[i].high;
         if(bars[i].low  < boxLow)  boxLow  = bars[i].low;
      }
      double boxH = boxHigh - boxLow;
      if(boxH < InpBoxMinATR * atrVal || boxH > InpBoxMaxATR * atrVal) return;

      double minPen = InpSweepMinPenATR * atrVal;

      // 下破箱体下沿后收阳收回箱体内 -> 做多
      if(allowBuyH1 && b1.low < boxLow - minPen && b1.close > boxLow && b1.close > b1.open)
      {
         double rawSL   = b1.low - InpRangeSLBufATR * atrVal;
         double slEst   = MathMax(InpRangeMinSLUSD, ask - rawSL);
         double target  = boxLow + boxH * InpSweepTP_BoxFrac;
         double reward  = target - ask;
         if(slEst > 0.0 && reward > 0.0 && (InpRangeFixedTP_R > 0.0 || reward / slEst >= InpSweepMinRR))
            OpenRangeOrder(1, rawSL, target, "RNG_SWEEP", curBar);
         return;
      }

      // 上破箱体上沿后收阴收回箱体内 -> 做空
      if(allowSellH1 && b1.high > boxHigh + minPen && b1.close < boxHigh && b1.close < b1.open)
      {
         double rawSL   = b1.high + InpRangeSLBufATR * atrVal;
         double slEst   = MathMax(InpRangeMinSLUSD, rawSL - bid);
         double target  = boxHigh - boxH * InpSweepTP_BoxFrac;
         double reward  = bid - target;
         if(slEst > 0.0 && reward > 0.0 && (InpRangeFixedTP_R > 0.0 || reward / slEst >= InpSweepMinRR))
            OpenRangeOrder(-1, rawSL, target, "RNG_SWEEP", curBar);
         return;
      }
   }
}

void ManageRangePosition(const ulong ticket, const long posId, const int dir, const datetime curBar)
{
   if(!PositionSelectByTicket(ticket)) return;

   // 1. 时间止损：横盘单超时未达目标则平仓，避免占坑挡住 Trend 大行情
   if(InpRangeMaxHoldBars > 0)
   {
      string kBar = GvKey("BAR", posId);
      datetime openBar = (GlobalVariableCheck(kBar) ? (datetime)GlobalVariableGet(kBar) : (datetime)PositionGetInteger(POSITION_TIME));
      int heldBars = (int)((curBar - openBar) / PeriodSeconds(PERIOD_M5));
      if(heldBars >= InpRangeMaxHoldBars)
      {
         if(trade.PositionClose(ticket) && trade.ResultRetcode() == TRADE_RETCODE_DONE)
            DeletePosMeta(posId);
         return;
      }
   }

   // 2. 可选保本
   if(InpRangeBE_R > 0.0)
   {
      string kR = GvKey("R", posId);
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL = PositionGetDouble(POSITION_SL);
      double curTP = PositionGetDouble(POSITION_TP);
      double initR = (GlobalVariableCheck(kR) ? GlobalVariableGet(kR) : MathAbs(open - curSL));
      if(initR <= 0.0) return;

      int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
      double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;

      if(dir > 0)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(bid - open >= initR * InpRangeBE_R)
         {
            double beSL = NormalizeDouble(MathMin(open + InpRangeBE_OffsetUSD, bid - minDist), digits);
            if(curSL < beSL - _Point * 0.5)
               trade.PositionModify(ticket, beSL, curTP);
         }
      }
      else
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         if(open - ask >= initR * InpRangeBE_R)
         {
            double beSL = NormalizeDouble(MathMax(open - InpRangeBE_OffsetUSD, ask + minDist), digits);
            if(curSL <= 0.0 || curSL > beSL + _Point * 0.5)
               trade.PositionModify(ticket, beSL, curTP);
         }
      }
   }
}

// ==================== 生命周期函数 ====================
int OnInit()
{
   sessStartMin = ParseHHMM(InpSessionStart);
   sessEndMin   = ParseHHMM(InpSessionEnd);
   friCloseMin  = ParseHHMM(InpFridayCloseTime);
   rngStartMin  = ParseHHMM(InpRangeSessStart);
   rngEndMin    = ParseHHMM(InpRangeSessEnd);
   if(sessStartMin < 0 || sessEndMin < 0 || friCloseMin < 0 || rngStartMin < 0 || rngEndMin < 0)
      return(INIT_PARAMETERS_INCORRECT);

   hEMA_M5 = iMA(_Symbol, PERIOD_M5, InpTrendEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hATR_M5 = iATR(_Symbol, PERIOD_M5, InpATRPeriod);
   if(hEMA_M5 == INVALID_HANDLE || hATR_M5 == INVALID_HANDLE) return(INIT_FAILED);

   if(InpAnchor != ANCHOR_OFF)
   {
      anchorTF = (InpAnchor == ANCHOR_H1 ? PERIOD_H1 : PERIOD_M15);
      hEMA_Anchor = iMA(_Symbol, anchorTF, InpAnchorEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
      if(hEMA_Anchor == INVALID_HANDLE) return(INIT_FAILED);
   }

   if(InpRangeEngine != RANGE_OFF && InpRangeMaxADX > 0.0)
   {
      hADX_M15 = iADX(_Symbol, PERIOD_M15, InpRangeADXPeriod);
      if(hADX_M15 == INVALID_HANDLE) return(INIT_FAILED);
   }

   if(InpRangeEngine == RANGE_MEAN_REVERSION)
   {
      hBB_M5  = iBands(_Symbol, PERIOD_M5, InpBBPeriod, 0, InpBBDeviation, PRICE_CLOSE);
      hRSI_M5 = iRSI(_Symbol, PERIOD_M5, InpRSIPeriod, PRICE_CLOSE);
      if(hBB_M5 == INVALID_HANDLE || hRSI_M5 == INVALID_HANDLE) return(INIT_FAILED);
   }

   if(InpRangeEngine != RANGE_OFF && InpRangeUseH1Filter)
   {
      hH1_MA  = iMA(_Symbol, PERIOD_H1, InpRangeH1MAPeriod, 0, MODE_EMA, PRICE_CLOSE);
      hH1_ATR = iATR(_Symbol, PERIOD_H1, 14);
      if(hH1_MA == INVALID_HANDLE) return(INIT_FAILED);
   }

   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);

   gvPrefix           = StringFormat("GTRL_%I64d_", InpMagicNum);
   lastM5BarTime      = iTime(_Symbol, PERIOD_M5, 0);
   dailyRangeDayStart = GetServerDayStart(TimeCurrent());
   dailyRangeNet      = 0.0;
   CleanupGlobals();
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(hEMA_M5     != INVALID_HANDLE) IndicatorRelease(hEMA_M5);
   if(hATR_M5     != INVALID_HANDLE) IndicatorRelease(hATR_M5);
   if(hEMA_Anchor != INVALID_HANDLE) IndicatorRelease(hEMA_Anchor);
   if(hADX_M15    != INVALID_HANDLE) IndicatorRelease(hADX_M15);
   if(hBB_M5      != INVALID_HANDLE) IndicatorRelease(hBB_M5);
   if(hRSI_M5     != INVALID_HANDLE) IndicatorRelease(hRSI_M5);
   if(hH1_MA      != INVALID_HANDLE) IndicatorRelease(hH1_MA);
   if(hH1_ATR     != INVALID_HANDLE) IndicatorRelease(hH1_ATR);
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(HistoryDealSelect(trans.deal))
   {
      if(HistoryDealGetString(trans.deal, DEAL_SYMBOL) == _Symbol &&
         (long)HistoryDealGetInteger(trans.deal, DEAL_MAGIC) == InpMagicNum)
      {
         ENUM_DEAL_ENTRY ent = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
         if(ent == DEAL_ENTRY_OUT || ent == DEAL_ENTRY_OUT_BY)
         {
            long pid = (long)HistoryDealGetInteger(trans.deal, DEAL_POSITION_ID);
            if(HistorySelectByPosition(pid))
            {
               bool isRange = false;
               double totalPosNet = 0.0;
               for(int k = 0; k < HistoryDealsTotal(); k++)
               {
                  ulong dt = HistoryDealGetTicket(k);
                  if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY) == DEAL_ENTRY_IN)
                  {
                     if(StringFind(HistoryDealGetString(dt, DEAL_COMMENT), "RNG_") >= 0)
                        isRange = true;
                  }
                  totalPosNet += HistoryDealGetDouble(dt, DEAL_PROFIT) +
                                 HistoryDealGetDouble(dt, DEAL_SWAP) +
                                 HistoryDealGetDouble(dt, DEAL_COMMISSION);
               }
               if(isRange)
               {
                  datetime todayStart = GetServerDayStart(TimeCurrent());
                  if(todayStart != dailyRangeDayStart)
                  {
                     dailyRangeDayStart = todayStart;
                     dailyRangeNet      = 0.0;
                  }
                  dailyRangeNet += totalPosNet;
                  if(totalPosNet < 0.0)
                     lastRangeLossBar = iTime(_Symbol, PERIOD_M5, 0);
               }
            }
         }
      }
   }
   CleanupGlobals();
}

void OnTick()
{
   if(IsFridayCloseTime())
      CloseAllPositions();

   datetime curBar = iTime(_Symbol, PERIOD_M5, 0);
   if(curBar != 0 && curBar != lastM5BarTime)
   {
      double atr[];
      ArraySetAsSeries(atr, true);
      if(CopyBuffer(hATR_M5, 0, 1, 1, atr) == 1 && atr[0] > 0.0)
      {
         double erVal = CalcER(InpERPeriod);
         bool trendHandled = false;
         if(EvaluateTrendOnNewBar(erVal, atr[0], trendHandled))
         {
            if(!trendHandled)
               EvaluateRangeOnNewBar(erVal, atr[0], curBar);
            lastM5BarTime = curBar;
         }
      }
   }

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   int dir = GetOpenPosition(t, pid, pm);
   if(dir != 0)
   {
      if(pm == POS_TREND)
         ManageTrendTrailing(t, pid, dir);
      else if(pm == POS_RANGE)
         ManageRangePosition(t, pid, dir, curBar);
   }
}
//+------------------------------------------------------------------+
