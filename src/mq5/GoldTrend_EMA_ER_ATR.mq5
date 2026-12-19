// ==================================================================
// 【功能说明】GoldTrend_EMA_ER_ATR（原 EMA_Turn_M5 v3 波段版）—— 只做"横盘结束、波段启动"的行情
//
// 与 v2 的区别：
//   1. 趋势锚从 H1 换成 M15 EMA20（能吃到日内反 H1 的波段，持仓从 52h 降到 1h 内）
//   2. 新增横盘过滤 ER（效率系数）：过去 12 根 M5 的 |净位移|/路径总长 < 阈值 = 横盘，不开仓
//   3. 斜率门槛降到 0.05×ATR（配合 ER 过滤，不再单靠斜率）
//   4. 默认窄出场（胜率优先）：+0.6R 保本、1.0×ATR 移动止损、1.5R 止盈
//      备选宽出场（总利润优先）：InpBE_R=1.0, InpTrail_ATR=1.5, InpTP_R=2.5
//
// 回测依据：Exness XAUUSDm 真实 M5 数据 2026-09-25 ~ 2026-11-25（含 4300→3484 暴跌段）
//   v3.1 全天时段(默认): 143笔 (3.5笔/天), 胜率 69.2%, 期望 +0.125R/笔, PF 1.45, 总 +17.9R, 回撤 6.3R
//   v3.1 仅12-22时     :  54笔 (1.3笔/天), 胜率 74.1%, 期望 +0.217R/笔, PF 1.82, 总 +11.7R, 回撤 3.2R
//   宽出场备选(BE1.0/跟踪1.5/TP2.5): 胜率约61%, 总 +16.2R, 回撤 9.7R
//   已验证无需添加: 亏损冷却、ATR上限、星期过滤(实测均无改善)
//   注：样本仅 2 个月，实盘前请先用模拟盘验证
//
// 其余机制同前：同时一单、反向先平再反手、ATR 存全局变量、点差/时段只过滤开仓、
// 止损止盈挂服务器、固定手数。
// ==================================================================
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "3.00"
#property strict
#include <Trade/Trade.mqh>

// --- 信号 ---
input int    InpEMAPeriod        = 20;      // EMA 周期 (固定 M5)
input double InpMinSlopeATR      = 0.03;    // 最小斜率门槛 |ΔEMA| (ATR倍数, 0=不过滤)
// --- 横盘过滤 (ER 效率系数) ---
input bool   InpUseERFilter      = true;    // 启用横盘过滤
input int    InpERPeriod         = 12;      // ER 计算窗口 (M5 K线根数, 12=1小时)
input double InpERMin            = 0.15;    // ER 最小值 (低于=横盘不开仓, 0.15~0.25)
// --- 趋势锚 ---
enum ANCHOR_TF { ANCHOR_OFF=0, ANCHOR_M15=1, ANCHOR_H1=2 };
input ANCHOR_TF InpAnchor        = ANCHOR_M15; // 趋势锚周期
input int    InpAnchorEMAPeriod  = 15;      // 趋势锚 EMA 周期 (H1 时建议 50)
// --- 手数 ---
input double InpLots             = 0.01;    // 固定手数
// --- 止损 / 止盈 ---
input int    InpATRPeriod        = 14;      // ATR 周期 (固定 M5)
input double InpSL_ATR           = 1.5;     // 初始止损 = ATR × 倍数 (即 1R)
input double InpTP_R             = 0;     // 止盈 = R × 倍数 (0=不设) [窄出场1.5 / 宽出场2.5]
// --- 保本 / 移动止损 ---
input double InpBE_R             = 0.6;     // 盈利达到 R × 倍数时移到保本 [窄0.6 / 宽1.0]
input double InpBE_OffsetUSD     = 0.80;    // 保本偏移 (美元! 不是点, Exness 3位报价下50点=0.05美元)
input double InpTrail_ATR        = 1.2;     // 保本后跟踪距离 = ATR × 倍数 [窄1.0 / 宽1.5]
input double InpTrailStep_ATR    = 0.2;     // 每次最少移动 = ATR × 倍数
// --- 开仓过滤 ---
input double InpMaxSpreadUSD     = 0.50;    // 最大点差 (美元, 0=不限)
input string InpSessionStart     = "00:00"; // 交易时段开始 (服务器时间, 与结束相同=全天; 保守可改12:00)
input string InpSessionEnd       = "00:00"; // 交易时段结束 (保守可改22:00, 回撤减半利润不变)
// --- 周五强平 ---
input bool   InpFridayClose      = true;    // 周五强平开关
input string InpFridayCloseTime  = "21:30"; // 周五强平时间 (服务器时间)
// --- 其他 ---
input long   InpMagicNum         = 20251125; // EA 魔术号
input int    InpSlippagePts      = 200;      // 允许滑点 (点, 3位报价下200点=$0.20)

// --- 全局变量 ---
CTrade   trade;
int      hEMA = INVALID_HANDLE;
int      hATR = INVALID_HANDLE;
int      hEMA_ANCHOR = INVALID_HANDLE;
ENUM_TIMEFRAMES anchorTF = PERIOD_M15;
datetime lastBarTime = 0;
int      sessStartMin = 0, sessEndMin = 0, friCloseMin = 0;
string   gvPrefix;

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
//| ER 效率系数: |净位移| / 路径总长, 用已收盘的 M5 K线               |
//+------------------------------------------------------------------+
double CalcER(const int period)
{
   double c_new = iClose(_Symbol, PERIOD_M5, 1);
   double c_old = iClose(_Symbol, PERIOD_M5, period + 1);
   if(c_new <= 0 || c_old <= 0) return 0;
   double path = 0;
   for(int k = 1; k <= period; k++)
      path += MathAbs(iClose(_Symbol, PERIOD_M5, k) - iClose(_Symbol, PERIOD_M5, k + 1));
   if(path <= 0) return 0;
   return MathAbs(c_new - c_old) / path;
}

//+------------------------------------------------------------------+
//| 趋势锚方向: 1=收盘价在锚 EMA 上方, -1=下方, 0=不可用              |
//+------------------------------------------------------------------+
int AnchorDir()
{
   if(InpAnchor == ANCHOR_OFF) return 0;
   double e[];
   ArraySetAsSeries(e, true);
   if(CopyBuffer(hEMA_ANCHOR, 0, 1, 1, e) != 1) return 0;
   double c1 = iClose(_Symbol, anchorTF, 1);
   if(c1 <= 0 || e[0] <= 0) return 0;
   return (c1 > e[0]) ? 1 : -1;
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
   if(InpEMAPeriod < 2 || InpATRPeriod < 1 || InpSL_ATR <= 0 || InpLots <= 0 || InpERPeriod < 2)
   {
      Print("❌ 参数错误：EMA周期>=2，ATR周期>=1，止损倍数>0，手数>0，ER窗口>=2");
      return(INIT_PARAMETERS_INCORRECT);
   }

   hEMA = iMA(_Symbol, PERIOD_M5, InpEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hATR = iATR(_Symbol, PERIOD_M5, InpATRPeriod);
   if(hEMA == INVALID_HANDLE || hATR == INVALID_HANDLE)
   {
      Print("❌ 指标句柄创建失败");
      return(INIT_FAILED);
   }
   if(InpAnchor != ANCHOR_OFF)
   {
      anchorTF = (InpAnchor == ANCHOR_H1) ? PERIOD_H1 : PERIOD_M15;
      hEMA_ANCHOR = iMA(_Symbol, anchorTF, InpAnchorEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
      if(hEMA_ANCHOR == INVALID_HANDLE)
      {
         Print("❌ 趋势锚 EMA 句柄创建失败");
         return(INIT_FAILED);
      }
   }

   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);

   gvPrefix = StringFormat("ETM5_%I64d_", InpMagicNum);
   lastBarTime = iTime(_Symbol, PERIOD_M5, 0);
   CleanupGlobals();

   Print("✅ GoldTrend_EMA_ER_ATR 初始化成功");
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(hEMA != INVALID_HANDLE) IndicatorRelease(hEMA);
   if(hATR != INVALID_HANDLE) IndicatorRelease(hATR);
   if(hEMA_ANCHOR != INVALID_HANDLE) IndicatorRelease(hEMA_ANCHOR);
}

//+------------------------------------------------------------------+
void OnTick()
{
   if(IsFridayCloseTime())
      ClosePosition();

   datetime barTime = iTime(_Symbol, PERIOD_M5, 0);
   if(barTime != 0 && barTime != lastBarTime)
   {
      if(CheckSignal()) lastBarTime = barTime;
   }

   ManageTrailing();
}

//+------------------------------------------------------------------+
bool CheckSignal()
{
   double ema[], atr[];
   ArraySetAsSeries(ema, true);
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hEMA, 0, 1, 3, ema) != 3) return false;
   if(CopyBuffer(hATR, 0, 1, 1, atr) != 1 || atr[0] <= 0) return false;

   double slope = ema[0] - ema[1];
   double minSlope = InpMinSlopeATR * atr[0];
   bool slopeOk = MathAbs(slope) > minSlope;
   int  signal  = 0;
   if(slope < 0 && ema[1] >= ema[2] && slopeOk) signal = -1;
   if(slope > 0 && ema[1] <= ema[2] && slopeOk) signal =  1;
   if(signal == 0) return true;

   // 横盘过滤: ER 不足 = 还在震荡, 不开仓
   if(InpUseERFilter)
   {
      double er = CalcER(InpERPeriod);
      if(er < InpERMin)
      {
         PrintFormat("ℹ %s 信号被过滤：横盘 ER=%.2f < %.2f", signal > 0 ? "做多" : "做空", er, InpERMin);
         return true;
      }
   }

   // 趋势锚过滤
   int anchor = AnchorDir();
   if(anchor != 0 && signal != anchor)
   {
      PrintFormat("ℹ %s 信号被过滤：逆趋势锚方向", signal > 0 ? "做多" : "做空");
      return true;
   }

   ulong ticket;
   int   dir = GetPositionDir(ticket);

   if(dir == signal) return true;

   if(dir != 0)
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
bool EntryAllowed(string &reason)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double spreadUSD = ask - bid;
   if(InpMaxSpreadUSD > 0 && spreadUSD > InpMaxSpreadUSD)
   {
      reason = StringFormat("点差 %.2f 美元 > %.2f", spreadUSD, InpMaxSpreadUSD);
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
      ok = trade.Buy(InpLots, _Symbol, price, sl, tp, "GoldTrend_EMA_ER_ATR");
   }
   else
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl = NormalizeDouble(price + R, digits);
      double tp = InpTP_R > 0 ? NormalizeDouble(price - R * InpTP_R, digits) : 0;
      ok = trade.Sell(InpLots, _Symbol, price, sl, tp, "GoldTrend_EMA_ER_ATR");
   }

   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      PrintFormat("❌ 开仓失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return;
   }

   ulong ticket;
   if(GetPositionDir(ticket) != 0 && PositionSelectByTicket(ticket))
   {
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      GlobalVariableSet(gvPrefix + IntegerToString(posId), atrVal);
   }
   PrintFormat("✅ 开%s %.2f手 ATR=%.*f R=%.*f", dir > 0 ? "多" : "空", InpLots, digits, atrVal, digits, R);
}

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
   double beOffset  = InpBE_OffsetUSD;

   if(dir > 0)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(bid - open < R * InpBE_R) return;

      double newSL = MathMax(open + beOffset, bid - trailDist);
      newSL = MathMin(newSL, bid - minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0 && newSL < curSL + step) return;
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

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD) CleanupGlobals();
}
//+------------------------------------------------------------------+
