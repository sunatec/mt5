// ==================================================================
// 【功能说明】GoldHybrid_TrendScalp —— 趋势波段 + 震荡剥头皮 二合一 EA
//
// 融合两大核心引擎（严格单仓互斥，默认 0.01 手适配 $80 小资金）：
//   1. Trend 引擎（原 GoldTrend_EMA_ER_ATR）：
//      M5 EMA20 拐头 + 最小斜率 + ER 效率系数 + M15 EMA15 趋势锚
//      出场：1.5×ATR 初始止损 + 0.6R 保本(+$0.80) + 1.2×ATR 移动止损 + 反向信号反手
//   2. Scalp 引擎（原 GoldScalper M1 极速结构版）：
//      M5 布林触轨远离 4000pt 设伏 + H1 EMA50 趋势/走平过滤 + 同向亏损冷却
//      二阶段：M1[1] 反转 K 线 + Bid 突破缓冲 + 中轨/反向轨撤伏 + M1[1]/M1[0] 联合结构止损(1200~3000pt)
//      出场：中轨/1R 分批止盈(>=0.02手时) + 1.0R 保本 + 1.10R 起 ATR 吊灯追踪(0.60R 回撤封顶)
//
// 行情分流模式（InpRegimeMode）：
//   - REGIME_PRIORITY_ONLY : 原生过滤 + 单仓互斥（同根K线冲突 Trend 优先）
//   - REGIME_ER_SPLIT      : 纯 ER 分流（ER >= 阈值走 Trend，ER < 阈值走 Scalp）
//   - REGIME_ER_ADX        : ER + M15 ADX 三态分流（趋势 / 安全震荡 / 剧烈洗盘空仓观望）
//   - REGIME_CHOP_INDEX    : M5 Choppiness Index 震荡指数三态分流
// ==================================================================
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>

// ==================== 枚举定义 ====================
enum ENUM_REGIME_MODE
{
   REGIME_PRIORITY_ONLY = 0, // 自然优先级（各自原生过滤 + 单仓互斥）
   REGIME_ER_SPLIT      = 1, // 纯 ER 分流（ER>=阈值走Trend，ER<阈值走Scalp）
   REGIME_ER_ADX        = 2, // ER + M15 ADX 三态分流（低ER高ADX洗盘期观望）
   REGIME_CHOP_INDEX    = 3  // Choppiness Index 三态分流（低CI趋势 / 高CI震荡）
};

enum ENUM_ANCHOR_TF
{
   ANCHOR_OFF = 0,
   ANCHOR_M15 = 1,
   ANCHOR_H1  = 2
};

enum ENUM_POS_MODE
{
   POS_MODE_NONE  = 0,
   POS_MODE_TREND = 1,
   POS_MODE_SCALP = 2
};

enum ENUM_SCALP_STATE
{
   SCALP_IDLE = 0,
   SCALP_WAIT_BUY_BREAK,
   SCALP_WAIT_SELL_BREAK
};

// ==================== 输入参数 ====================
input group "=== 1. 总控与行情分流 ==="
input bool             InpEnableTrend              = true;                // 启用 Trend 趋势波段模块
input bool             InpEnableScalp              = true;                // 启用 Scalp 震荡剥头皮模块
input ENUM_REGIME_MODE InpRegimeMode               = REGIME_PRIORITY_ONLY; // 行情分流模式（实测自然优先级最佳）
input double           InpLots                     = 0.01;                // 固定下单手数（严格单仓）
input bool             InpTrendOverrideScalp       = false;               // 持有反向Scalp时，Trend信号是否平旧单切入趋势
input bool             InpPromoteSameDirScalp      = false;               // 持有同向Scalp时，Trend信号是否升级为趋势追踪
input double           InpRegimeADXMaxForScalp     = 22.0;                // [ER+ADX] 允许Scalp的M15 ADX上限（高于=剧烈洗盘观望）
input int              InpRegimeADXPeriod          = 14;                  // [ER+ADX] ADX 周期（固定 M15）
input int              InpRegimeChopPeriod         = 14;                  // [Chop] Choppiness Index 周期（固定 M5）
input double           InpRegimeChopTrendMax       = 50.0;                // [Chop] CI <= 该值视为趋势态（允许Trend）
input double           InpRegimeChopScalpMin       = 55.0;                // [Chop] CI >= 该值视为震荡态（允许Scalp）

input group "=== 2. 共享开仓过滤与账户风控 ==="
input double           InpMaxSpreadUSD             = 0.50;                // 最大点差（美元，0=不限）
input string           InpSessionStart             = "00:00";             // 交易时段开始（服务器时间，与结束相同=全天）
input string           InpSessionEnd               = "00:00";             // 交易时段结束
input bool             InpFridayClose              = true;                // 周五强平开关
input string           InpFridayCloseTime          = "21:30";             // 周五强平时间（服务器时间）
input long             InpMagicNum                 = 20261201;            // EA 魔术号
input int              InpSlippagePts              = 200;                 // 允许滑点（点，3位报价下200点=$0.20）

input group "=== 3. Trend 趋势模块（EMA拐头 + ER + ATR追踪） ==="
input int              InpTrendEMAPeriod           = 20;                  // M5 EMA 周期
input double           InpTrendMinSlopeATR         = 0.03;                // 最小斜率门槛 |ΔEMA|（ATR倍数）
input bool             InpTrendUseERFilter         = true;                // Trend 启用 ER 过滤
input int              InpERPeriod                 = 12;                  // ER 计算窗口（M5 K线数，12=1小时）
input double           InpERMin                    = 0.15;                // ER 趋势门槛（>=趋势，<横盘）
input ENUM_ANCHOR_TF   InpAnchor                   = ANCHOR_M15;          // 趋势锚周期
input int              InpAnchorEMAPeriod          = 15;                  // 趋势锚 EMA 周期
input int              InpATRPeriod                = 14;                  // M5 ATR 周期（两模块共用）
input double           InpTrendSL_ATR              = 1.5;                 // Trend 初始止损 = ATR × 倍数（1R）
input double           InpTrendTP_R                = 0.0;                 // Trend 固定止盈 = R × 倍数（0=不设，交由移动止损）
input double           InpTrendBE_R                = 0.6;                 // Trend 盈利达 R × 倍数移至保本
input double           InpTrendBE_OffsetUSD        = 0.80;                // Trend 保本偏移（美元）
input double           InpTrendTrail_ATR           = 1.2;                 // Trend 保本后跟踪距离（ATR倍数）
input double           InpTrendTrailStep_ATR       = 0.2;                 // Trend 每次最少移动步长（ATR倍数）

input group "=== 4. Scalp 剥头皮模块（布林设伏 + M1极速结构） ==="
input int              InpBandsPeriod              = 20;                  // M5 布林带周期
input double           InpBandsDeviation           = 2.0;                 // M5 布林带标准差
input bool             InpScalpBandDistFilter      = true;                // 启用远离布林轨过滤
input int              InpScalpBandDistPts         = 4000;                // 远离布林轨最小距离（点，3位报价4000pt=$4.0）
input int              InpScalpBreakBufPts         = 300;                 // M1[1] 突破确认缓冲（点）
input bool             InpScalpRequireRevBar       = true;                // 要求 M1[1] 为同向反转 K 线
input double           InpScalpClosePosRatio       = 0.5;                 // M1[1] 收盘位置门槛（0~1）
input int              InpScalpSLBufPts            = 500;                 // M1[1]/M1[0] 联合结构止损缓冲（点）
input int              InpScalpMinSLPts            = 1200;                // Scalp 最小止损下限（点）
input int              InpScalpMaxSLPts            = 3000;                // Scalp 最大止损上限（点，0.01手<=3美元）
input int              InpScalpTimeoutM1Bars       = 8;                   // 设伏超时 M1 K线根数
input bool             InpScalpCancelAtMidBand     = true;                // 价格回归中轨自动撤伏
input bool             InpScalpResetOnWideSL       = true;                // 突破但 SL 超限时立即撤伏
input int              InpScalpCooldownMin         = 60;                  // Scalp 同向止损后冷却分钟数（<=0关闭）
input bool             InpScalpUseH1Filter         = true;                // Scalp 启用 H1 EMA50 顺势/走平过滤
input bool             InpScalpH1AllowFlatBoth     = true;                // H1 走平且近均线允许双向，明显单边禁逆势
input int              InpScalpH1MAPeriod          = 50;                  // H1 趋势均线周期
input int              InpScalpH1SlopeBars         = 3;                   // H1 斜率回看根数
input double           InpScalpH1FlatATRMult       = 0.25;                // H1 均线变化超 ATR×倍数视为明显单边
input double           InpScalpH1BreakATRMult      = 0.80;                // 价格偏离 H1 均线超 ATR×倍数视为加速单边

input group "=== 5. Scalp 出场与追踪止损 ==="
input bool             InpScalpEnablePartialTP     = true;                // 启用分批止盈（手数可拆分时生效）
input double           InpScalpPartialPercent      = 50.0;                // 分批平仓比例（%）
input double           InpScalpPartialTriggerR     = 1.0;                 // 分批止盈 R 触发门槛
input bool             InpScalpPartialAtMidBand    = true;                // 浮盈回到布林中轨也触发分批止盈
input bool             InpScalpPartialMoveToBE     = true;                // 分批止盈后立即保本
input double           InpScalpBETriggerR          = 1.0;                 // Scalp 浮盈达 R 触发保本
input int              InpScalpBEBufPts            = 150;                 // Scalp 保本缓冲（点）
input double           InpScalpTrailStartR         = 1.10;                // Scalp 启动吊灯追踪 R 门槛
input double           InpScalpTrailATRMult        = 1.6;                 // Scalp 吊灯 ATR 倍数
input double           InpScalpTrailMaxDistR       = 0.60;                // Scalp 吊灯最大回撤上限（R倍数）
input double           InpScalpTightR              = 2.5;                 // Scalp 收紧阶段 R 门槛
input double           InpScalpTightATRMult        = 0.9;                 // Scalp 收紧阶段 ATR 倍数
input double           InpScalpTightMaxDistR       = 0.60;                // Scalp 收紧阶段最大回撤上限（R倍数）
input int              InpScalpMaxRetries          = 3;                   // Scalp 突破下单失败重试上限
input int              InpScalpRetryCooldownSec    = 5;                   // Scalp 下单重试冷却秒数

input group "=== 6. 日志开关 ==="
input bool             InpVerboseLog               = false;               // 打印详细过滤诊断日志

// ==================== 运行时全局变量 ====================
CTrade trade;

// 指标句柄
int hEMA_M5       = INVALID_HANDLE;
int hATR_M5       = INVALID_HANDLE;
int hEMA_Anchor   = INVALID_HANDLE;
int hADX_M15      = INVALID_HANDLE;
int hBands_M5     = INVALID_HANDLE;
int hH1_MA        = INVALID_HANDLE;
int hH1_ATR       = INVALID_HANDLE;

ENUM_TIMEFRAMES anchorTF = PERIOD_M15;
datetime lastM5BarTime   = 0;
int      sessStartMin    = 0;
int      sessEndMin      = 0;
int      friCloseMin     = 0;
string   gvPrefix        = "";

// Scalp 设伏状态机
ENUM_SCALP_STATE scalpState             = SCALP_IDLE;
datetime         scalpArmedTime         = 0;
datetime         scalpArmedBarTime      = 0;
int              scalpFailRetries       = 0;
datetime         scalpNextRetryAt       = 0;
datetime         scalpLastBuyTryM1      = 0;
datetime         scalpLastSellTryM1     = 0;

// Scalp 亏损冷却 O(1) 缓存（仅统计 Scalp 单亏损，不受 Trend 止损干扰）
bool     scalpCooldownReady     = false;
bool     scalpLastBuyWasLossSL  = false;
datetime scalpLastBuyCloseTime  = 0;
ulong    scalpLastBuyCloseDeal  = 0;
bool     scalpLastSellWasLossSL = false;
datetime scalpLastSellCloseTime = 0;
ulong    scalpLastSellCloseDeal = 0;

// Scalp 持仓追踪改单冷却
datetime scalpLastModifyFailAt  = 0;
datetime scalpLastPartialFailAt = 0;

void ResetScalpState(const string reason = "");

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

bool IsSpreadAllowed(double &spreadUSDOut)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   spreadUSDOut = ask - bid;
   if(InpMaxSpreadUSD > 0.0 && spreadUSDOut > InpMaxSpreadUSD)
      return false;
   return true;
}

bool EntryAllowed(string &reason)
{
   double spreadUSD = 0.0;
   if(!IsSpreadAllowed(spreadUSD))
   {
      reason = StringFormat("点差 %.2f > %.2f", spreadUSD, InpMaxSpreadUSD);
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

bool IsFatalRetcode(const uint retcode)
{
   switch(retcode)
   {
      case TRADE_RETCODE_INVALID:
      case TRADE_RETCODE_INVALID_VOLUME:
      case TRADE_RETCODE_INVALID_PRICE:
      case TRADE_RETCODE_INVALID_STOPS:
      case TRADE_RETCODE_INVALID_FILL:
      case TRADE_RETCODE_INVALID_EXPIRATION:
      case TRADE_RETCODE_TRADE_DISABLED:
      case TRADE_RETCODE_MARKET_CLOSED:
      case TRADE_RETCODE_NO_MONEY:
      case TRADE_RETCODE_ONLY_REAL:
      case TRADE_RETCODE_LIMIT_ORDERS:
      case TRADE_RETCODE_LIMIT_VOLUME:
      case TRADE_RETCODE_CLIENT_DISABLES_AT:
      case TRADE_RETCODE_SERVER_DISABLES_AT:
         return true;
   }
   return false;
}

// ==================== 行情状态指标（ER / ADX / Choppiness） ====================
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

double CalcChoppinessM5(const int period)
{
   if(period < 2) return 50.0;
   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   int needed = period + 2; // shift 1..period 需要 prevClose(shift period+1)
   if(CopyRates(_Symbol, PERIOD_M5, 1, needed, rates) < needed)
      return 50.0;

   double sumTR = 0.0;
   double maxH  = rates[0].high;
   double minL  = rates[0].low;
   for(int i = 0; i < period; i++)
   {
      double hi = rates[i].high;
      double lo = rates[i].low;
      double pc = rates[i + 1].close;
      if(hi > maxH) maxH = hi;
      if(lo < minL) minL = lo;
      double tr1 = hi - lo;
      double tr2 = MathAbs(hi - pc);
      double tr3 = MathAbs(lo - pc);
      sumTR += MathMax(tr1, MathMax(tr2, tr3));
   }
   double span = maxH - minL;
   if(span <= 0.0 || sumTR <= 0.0) return 100.0;
   double ratio = sumTR / span;
   if(ratio <= 1.0) return 0.0;
   return 100.0 * MathLog10(ratio) / MathLog10((double)period);
}

bool ReadM15ADX(double &adxOut)
{
   adxOut = 0.0;
   if(hADX_M15 == INVALID_HANDLE) return false;
   double buf[1];
   if(CopyBuffer(hADX_M15, 0, 1, 1, buf) != 1) return false;
   if(!MathIsValidNumber(buf[0]) || buf[0] < 0.0) return false;
   adxOut = buf[0];
   return true;
}

// 缓存：每根 M5 新 K 线更新一次行情状态（全部使用 shift=1 已收盘数据，Tick 级完全等价且回测提速 10 倍）
datetime cachedRegimeM5Bar = 0;
bool     cachedAllowTrend  = false;
bool     cachedAllowScalp  = false;
double   cachedER          = 0.0;
double   cachedAux         = 0.0;

void EvaluateRegime(bool &allowTrend, bool &allowScalp, double &erOut, double &auxOut)
{
   datetime curM5 = iTime(_Symbol, PERIOD_M5, 0);
   if(curM5 != 0 && curM5 == cachedRegimeM5Bar)
   {
      allowTrend = cachedAllowTrend;
      allowScalp = cachedAllowScalp;
      erOut      = cachedER;
      auxOut     = cachedAux;
      return;
   }

   allowTrend = InpEnableTrend;
   allowScalp = InpEnableScalp;
   erOut      = CalcER(InpERPeriod);
   auxOut     = 0.0;

   if(InpRegimeMode == REGIME_ER_SPLIT)
   {
      bool isTrend = (erOut >= InpERMin);
      allowTrend = (InpEnableTrend && isTrend);
      allowScalp = (InpEnableScalp && !isTrend);
   }
   else if(InpRegimeMode == REGIME_ER_ADX)
   {
      double adx = 0.0;
      bool hasADX = ReadM15ADX(adx);
      auxOut = adx;
      if(erOut >= InpERMin)
      {
         allowTrend = InpEnableTrend;
         allowScalp = false;
      }
      else
      {
         allowTrend = false;
         // 仅在低 ER 且 M15 ADX 低于阈值（温和震荡，非暴走洗盘）时允许 Scalp
         allowScalp = (InpEnableScalp && hasADX && adx < InpRegimeADXMaxForScalp);
      }
   }
   else if(InpRegimeMode == REGIME_CHOP_INDEX)
   {
      double ci = CalcChoppinessM5(InpRegimeChopPeriod);
      auxOut = ci;
      allowTrend = (InpEnableTrend && ci <= InpRegimeChopTrendMax);
      allowScalp = (InpEnableScalp && ci >= InpRegimeChopScalpMin);
   }

   if(curM5 != 0)
   {
      cachedRegimeM5Bar = curM5;
      cachedAllowTrend  = allowTrend;
      cachedAllowScalp  = allowScalp;
      cachedER          = erOut;
      cachedAux         = auxOut;
   }
}

// ==================== 全局变量持久化（持仓模式/ATR/风险状态） ====================
string GvKey(const string tag, const long posId)
{
   return gvPrefix + tag + "_" + IntegerToString(posId);
}

void SavePosMetaTrend(const long posId, const double atrVal)
{
   GlobalVariableSet(GvKey("MODE", posId), (double)POS_MODE_TREND);
   GlobalVariableSet(GvKey("ATR", posId), atrVal);
}

void SavePosMetaScalp(const long posId, const double initRisk, const double bestPrice, const int partialState)
{
   GlobalVariableSet(GvKey("MODE", posId), (double)POS_MODE_SCALP);
   GlobalVariableSet(GvKey("RISK", posId), initRisk);
   GlobalVariableSet(GvKey("BEST", posId), bestPrice);
   GlobalVariableSet(GvKey("PART", posId), (double)partialState);
}

void DeletePosMeta(const long posId)
{
   GlobalVariableDel(GvKey("MODE", posId));
   GlobalVariableDel(GvKey("ATR", posId));
   GlobalVariableDel(GvKey("RISK", posId));
   GlobalVariableDel(GvKey("BEST", posId));
   GlobalVariableDel(GvKey("PART", posId));
}

ENUM_POS_MODE GetPositionMode(const long posId, const string posComment)
{
   string k = GvKey("MODE", posId);
   if(GlobalVariableCheck(k))
   {
      int v = (int)MathRound(GlobalVariableGet(k));
      if(v == (int)POS_MODE_TREND) return POS_MODE_TREND;
      if(v == (int)POS_MODE_SCALP) return POS_MODE_SCALP;
   }
   if(StringFind(posComment, "SCALP") >= 0) return POS_MODE_SCALP;
   return POS_MODE_TREND;
}

void CleanupGlobals()
{
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringFind(name, gvPrefix) != 0) continue;
      int lastUnderscore = -1;
      for(int c = StringLen(name) - 1; c >= 0; c--)
      {
         if(StringGetCharacter(name, c) == '_') { lastUnderscore = c; break; }
      }
      if(lastUnderscore < 0) continue;
      long posId = StringToInteger(StringSubstr(name, lastUnderscore + 1));
      if(posId <= 0) continue;

      bool alive = false;
      for(int j = PositionsTotal() - 1; j >= 0; j--)
      {
         ulong t = PositionGetTicket(j);
         if(t == 0 || !PositionSelectByTicket(t)) continue;
         if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
         if((long)PositionGetInteger(POSITION_IDENTIFIER) == posId) { alive = true; break; }
      }
      if(!alive) GlobalVariableDel(name);
   }
}

// ==================== 持仓查询与平仓 ====================
int GetOpenPositionInfo(ulong &ticketOut, long &posIdOut, ENUM_POS_MODE &modeOut)
{
   ticketOut = 0;
   posIdOut  = 0;
   modeOut   = POS_MODE_NONE;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;

      ticketOut = t;
      posIdOut  = (long)PositionGetInteger(POSITION_IDENTIFIER);
      modeOut   = GetPositionMode(posIdOut, PositionGetString(POSITION_COMMENT));
      return (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   }
   return 0;
}

bool CloseAllPositions()
{
   bool allOk = true;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      long posId = (long)PositionGetInteger(POSITION_IDENTIFIER);
      if(trade.PositionClose(t) && trade.ResultRetcode() == TRADE_RETCODE_DONE)
      {
         DeletePosMeta(posId);
      }
      else
      {
         PrintFormat("❌ 平仓失败 #%I64u retcode=%u %s", t, trade.ResultRetcode(), trade.ResultRetcodeDescription());
         allOk = false;
      }
   }
   return allOk;
}

// ==================== Trend 趋势引擎 ====================
int AnchorDir()
{
   if(InpAnchor == ANCHOR_OFF || hEMA_Anchor == INVALID_HANDLE) return 0;
   double e[1];
   if(CopyBuffer(hEMA_Anchor, 0, 1, 1, e) != 1) return 0;
   double c1 = iClose(_Symbol, anchorTF, 1);
   if(c1 <= 0.0 || e[0] <= 0.0) return 0;
   return (c1 > e[0]) ? 1 : -1;
}

bool OpenTrendPosition(const int dir)
{
   double atr[1];
   if(CopyBuffer(hATR_M5, 0, 1, 1, atr) != 1 || atr[0] <= 0.0)
   {
      Print("❌ [TREND] ATR 读取失败，放弃开仓");
      return false;
   }
   double atrVal = atr[0];
   double R      = atrVal * InpTrendSL_ATR;
   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   if(R < minDist)
   {
      PrintFormat("⚠ [TREND] 止损距离 %.*f 小于经纪商最小距离 %.*f", digits, R, digits, minDist);
      return false;
   }

   bool ok = false;
   if(dir > 0)
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double sl = NormalizeDouble(price - R, digits);
      double tp = (InpTrendTP_R > 0.0 ? NormalizeDouble(price + R * InpTrendTP_R, digits) : 0.0);
      ok = trade.Buy(InpLots, _Symbol, price, sl, tp, "GH_TREND");
   }
   else
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl = NormalizeDouble(price + R, digits);
      double tp = (InpTrendTP_R > 0.0 ? NormalizeDouble(price - R * InpTrendTP_R, digits) : 0.0);
      ok = trade.Sell(InpLots, _Symbol, price, sl, tp, "GH_TREND");
   }

   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      PrintFormat("❌ [TREND] 开仓失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return false;
   }

   ulong t = 0;
   long  pid = 0;
   ENUM_POS_MODE pm = POS_MODE_NONE;
   if(GetOpenPositionInfo(t, pid, pm) != 0 && pid > 0)
      SavePosMetaTrend(pid, atrVal);

   ResetScalpState("opened trend position");
   PrintFormat("✅ [TREND] 开%s %.2f手 ATR=%.*f R=%.*f", dir > 0 ? "多" : "空", InpLots, digits, atrVal, digits, R);
   return true;
}

bool CheckTrendSignal(const bool trendAllowedByRegime, const double erVal)
{
   if(!InpEnableTrend) return true;

   double ema[], atr[];
   ArraySetAsSeries(ema, true);
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hEMA_M5, 0, 1, 3, ema) != 3) return false;
   if(CopyBuffer(hATR_M5, 0, 1, 1, atr) != 1 || atr[0] <= 0.0) return false;

   double slope    = ema[0] - ema[1];
   double minSlope = InpTrendMinSlopeATR * atr[0];
   bool   slopeOk  = (MathAbs(slope) > minSlope);
   int    signal   = 0;
   if(slope < 0.0 && ema[1] >= ema[2] && slopeOk) signal = -1;
   if(slope > 0.0 && ema[1] <= ema[2] && slopeOk) signal =  1;
   if(signal == 0) return true;

   if(!trendAllowedByRegime)
   {
      if(InpVerboseLog) PrintFormat("ℹ [TREND] %s 被行情分流过滤 ER=%.2f", signal > 0 ? "做多" : "做空", erVal);
      return true;
   }

   if(InpTrendUseERFilter && erVal < InpERMin)
   {
      if(InpVerboseLog) PrintFormat("ℹ [TREND] %s 被 ER 过滤 ER=%.2f < %.2f", signal > 0 ? "做多" : "做空", erVal, InpERMin);
      return true;
   }

   int anchor = AnchorDir();
   if(anchor != 0 && signal != anchor)
   {
      if(InpVerboseLog) PrintFormat("ℹ [TREND] %s 逆趋势锚方向", signal > 0 ? "做多" : "做空");
      return true;
   }

   ulong ticket = 0;
   long  posId  = 0;
   ENUM_POS_MODE posMode = POS_MODE_NONE;
   int dir = GetOpenPositionInfo(ticket, posId, posMode);

   if(dir != 0)
   {
      if(posMode == POS_MODE_TREND)
      {
         if(dir == signal) return true;
         if(!CloseAllPositions())
         {
            Print("⚠ [TREND] 平旧趋势单失败，放弃反手");
            return true;
         }
      }
      else // 当前持有 SCALP 单
      {
         if(dir == signal && InpPromoteSameDirScalp)
         {
            SavePosMetaTrend(posId, atr[0]);
            PrintFormat("🚀 [HYBRID] 同向 Scalp 单 #%I64d 升级为 Trend 波段追踪 (ATR=%.3f)", posId, atr[0]);
            return true;
         }
         if(dir != signal && InpTrendOverrideScalp)
         {
            if(!CloseAllPositions())
            {
               Print("⚠ [HYBRID] 平旧 Scalp 单失败，放弃切换 Trend");
               return true;
            }
         }
         else
         {
            if(InpVerboseLog) Print("ℹ [TREND] 当前已有 Scalp 持仓，严格单仓跳过");
            return true;
         }
      }
   }

   string reason = "";
   if(!EntryAllowed(reason))
   {
      if(InpVerboseLog) PrintFormat("ℹ [TREND] %s 开仓被过滤：%s", signal > 0 ? "做多" : "做空", reason);
      return true;
   }

   OpenTrendPosition(signal);
   return true;
}

double GetTrendEntryATR(const long posId)
{
   string k = GvKey("ATR", posId);
   if(GlobalVariableCheck(k)) return GlobalVariableGet(k);

   double atr[1];
   if(CopyBuffer(hATR_M5, 0, 1, 1, atr) != 1 || atr[0] <= 0.0) return 0.0;
   GlobalVariableSet(k, atr[0]);
   return atr[0];
}

void ManageTrendTrailing(const ulong ticket, const long posId, const int dir)
{
   if(!PositionSelectByTicket(ticket)) return;

   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double open   = PositionGetDouble(POSITION_PRICE_OPEN);
   double curSL  = PositionGetDouble(POSITION_SL);
   double curTP  = PositionGetDouble(POSITION_TP);

   double atrVal = GetTrendEntryATR(posId);
   if(atrVal <= 0.0) return;

   double R         = atrVal * InpTrendSL_ATR;
   double trailDist = atrVal * InpTrendTrail_ATR;
   double step      = MathMax(atrVal * InpTrendTrailStep_ATR, _Point);
   double minDist   = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   double beOffset  = InpTrendBE_OffsetUSD;

   if(dir > 0)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(bid - open < R * InpTrendBE_R) return;

      double newSL = MathMax(open + beOffset, bid - trailDist);
      newSL = MathMin(newSL, bid - minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0.0 && newSL < curSL + step) return;
      if(!trade.PositionModify(ticket, newSL, curTP))
         PrintFormat("⚠ [TREND] 移损失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
   else
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(open - ask < R * InpTrendBE_R) return;

      double newSL = MathMin(open - beOffset, ask + trailDist);
      newSL = MathMax(newSL, ask + minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0.0 && newSL > curSL - step) return;
      if(!trade.PositionModify(ticket, newSL, curTP))
         PrintFormat("⚠ [TREND] 移损失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

// ==================== Scalp 剥头皮引擎（M1 极速结构版） ====================
void ResetScalpState(const string reason = "")
{
   if(scalpState == SCALP_IDLE) return;
   scalpState        = SCALP_IDLE;
   scalpArmedTime    = 0;
   scalpArmedBarTime = 0;
   scalpFailRetries  = 0;
   scalpNextRetryAt  = 0;
   if(InpVerboseLog && reason != "")
      Print("ℹ [SCALP] 撤伏：", reason);
}

void ArmScalpState(const ENUM_SCALP_STATE st, const datetime srcBar, const string msg)
{
   scalpState        = st;
   scalpArmedTime    = TimeCurrent();
   scalpArmedBarTime = srcBar;
   scalpFailRetries  = 0;
   scalpNextRetryAt  = 0;
   if(InpVerboseLog) Print(msg);
}

bool ReadM5Bands(double &upper, double &middle, double &lower)
{
   double u[1], m[1], l[1];
   if(CopyBuffer(hBands_M5, 1, 0, 1, u) != 1) return false;
   if(CopyBuffer(hBands_M5, 0, 0, 1, m) != 1) return false;
   if(CopyBuffer(hBands_M5, 2, 0, 1, l) != 1) return false;
   if(!MathIsValidNumber(u[0]) || !MathIsValidNumber(m[0]) || !MathIsValidNumber(l[0])) return false;
   upper = u[0]; middle = m[0]; lower = l[0];
   return (upper > 0.0 && middle > 0.0 && lower > 0.0);
}

bool EvaluateScalpH1Filter(const double ask, const double bid, bool &allowBuy, bool &allowSell)
{
   allowBuy  = true;
   allowSell = true;
   if(!InpScalpUseH1Filter) return true;

   int lookback = MathMax(1, InpScalpH1SlopeBars);
   int needed   = lookback + 1;
   double ma[];
   ArraySetAsSeries(ma, true);
   if(CopyBuffer(hH1_MA, 0, 1, needed, ma) < needed) return false;

   double curMA  = ma[0];
   double prevMA = ma[lookback];
   if(!MathIsValidNumber(curMA) || curMA <= 0.0 || !MathIsValidNumber(prevMA) || prevMA <= 0.0)
      return false;

   if(!InpScalpH1AllowFlatBoth)
   {
      allowBuy  = (bid > curMA);
      allowSell = (ask < curMA);
      return true;
   }

   double h1Atr[1];
   double atrVal = 0.0;
   if(hH1_ATR != INVALID_HANDLE && CopyBuffer(hH1_ATR, 0, 1, 1, h1Atr) == 1 && h1Atr[0] > 0.0)
      atrVal = h1Atr[0];

   if(atrVal <= 0.0)
   {
      allowBuy  = (bid > curMA);
      allowSell = (ask < curMA);
      return true;
   }

   double maSlope       = curMA - prevMA;
   double flatThreshold = atrVal * MathMax(0.0, InpScalpH1FlatATRMult);
   double breakDist     = atrVal * MathMax(0.0, InpScalpH1BreakATRMult);

   bool strongBear = ((flatThreshold > 0.0 && maSlope < -flatThreshold) ||
                      (breakDist > 0.0 && (curMA - bid) >= breakDist));
   bool strongBull = ((flatThreshold > 0.0 && maSlope > flatThreshold) ||
                      (breakDist > 0.0 && (ask - curMA) >= breakDist));

   allowBuy  = !strongBear;
   allowSell = !strongBull;
   return true;
}

// 仅追踪 Scalp 单的止损冷却
void UpdateScalpCooldownByDeal(const ulong dealTicket)
{
   if(dealTicket == 0 || !HistoryDealSelect(dealTicket)) return;
   if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != _Symbol) return;
   if((long)HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != InpMagicNum) return;

   ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   if(entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_OUT_BY && entryType != DEAL_ENTRY_INOUT)
      return;

   // 检查该持仓开仓注释是否为 GH_SCALP
   long posId = (long)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   bool isScalpDeal = false;
   if(HistorySelectByPosition(posId))
   {
      int cnt = HistoryDealsTotal();
      for(int k = 0; k < cnt; k++)
      {
         ulong dt = HistoryDealGetTicket(k);
         if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY) == DEAL_ENTRY_IN)
         {
            if(StringFind(HistoryDealGetString(dt, DEAL_COMMENT), "SCALP") >= 0)
               isScalpDeal = true;
            break;
         }
      }
   }
   if(!isScalpDeal) return;

   // 重新选择当前平仓成交
   if(!HistoryDealSelect(dealTicket)) return;
   ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
   datetime closeTime = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
   ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
   double net = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   bool isLossSL = (reason == DEAL_REASON_SL && net < 0.0);

   if(dealType == DEAL_TYPE_SELL) // 平多单
   {
      if(closeTime > scalpLastBuyCloseTime || (closeTime == scalpLastBuyCloseTime && dealTicket > scalpLastBuyCloseDeal))
      {
         scalpLastBuyCloseTime = closeTime;
         scalpLastBuyCloseDeal = dealTicket;
         scalpLastBuyWasLossSL = isLossSL;
      }
   }
   else if(dealType == DEAL_TYPE_BUY) // 平空单
   {
      if(closeTime > scalpLastSellCloseTime || (closeTime == scalpLastSellCloseTime && dealTicket > scalpLastSellCloseDeal))
      {
         scalpLastSellCloseTime = closeTime;
         scalpLastSellCloseDeal = dealTicket;
         scalpLastSellWasLossSL = isLossSL;
      }
   }
}

void RefreshScalpCooldownCache()
{
   scalpCooldownReady     = true;
   scalpLastBuyWasLossSL  = false;
   scalpLastBuyCloseTime  = 0;
   scalpLastBuyCloseDeal  = 0;
   scalpLastSellWasLossSL = false;
   scalpLastSellCloseTime = 0;
   scalpLastSellCloseDeal = 0;

   if(InpScalpCooldownMin <= 0) return;

   datetime now = TimeCurrent();
   datetime fromTime = now - MathMax(86400, InpScalpCooldownMin * 60 + 3600);
   if(fromTime < 0) fromTime = 0;
   if(!HistorySelect(fromTime, now)) return;

   ulong deals[];
   int total = HistoryDealsTotal();
   ArrayResize(deals, total);
   for(int i = 0; i < total; i++) deals[i] = HistoryDealGetTicket(i);
   for(int i = 0; i < total; i++) UpdateScalpCooldownByDeal(deals[i]);
}

bool IsScalpCooldownActive(const ENUM_ORDER_TYPE dirType)
{
   if(InpScalpCooldownMin <= 0) return false;
   if(!scalpCooldownReady) RefreshScalpCooldownCache();

   datetime now = TimeCurrent();
   int coolSec  = InpScalpCooldownMin * 60;
   if(dirType == ORDER_TYPE_BUY)
      return (scalpLastBuyWasLossSL && scalpLastBuyCloseTime > 0 && (now - scalpLastBuyCloseTime) < coolSec);
   return (scalpLastSellWasLossSL && scalpLastSellCloseTime > 0 && (now - scalpLastSellCloseTime) < coolSec);
}

bool BuildScalpStopLoss(const ENUM_ORDER_TYPE type,
                        const double entryPrice,
                        const MqlRates &m1Prev,
                        const MqlRates &m1Live,
                        double &slOut,
                        bool &rejectedByMaxSL)
{
   slOut = 0.0;
   rejectedByMaxSL = false;

   double buf = MathMax(0, InpScalpSLBufPts) * _Point;
   double rawStop = 0.0;

   if(type == ORDER_TYPE_BUY)
   {
      if(m1Prev.low <= 0.0) return false;
      double sLow = m1Prev.low;
      if(m1Live.low > 0.0 && m1Live.low < sLow) sLow = m1Live.low;
      rawStop = sLow - buf;
   }
   else
   {
      if(m1Prev.high <= 0.0) return false;
      double sHigh = m1Prev.high;
      if(m1Live.high > 0.0 && m1Live.high > sHigh) sHigh = m1Live.high;
      rawStop = sHigh + buf;
   }

   double rawDist = (type == ORDER_TYPE_BUY ? (entryPrice - rawStop) : (rawStop - entryPrice));
   if(rawDist <= 0.0) return false;

   if(InpScalpMaxSLPts > 0 && rawDist > InpScalpMaxSLPts * _Point)
   {
      rejectedByMaxSL = true;
      return false;
   }

   if(InpScalpMinSLPts > 0 && rawDist < InpScalpMinSLPts * _Point)
   {
      double minDistSL = InpScalpMinSLPts * _Point;
      rawStop = (type == ORDER_TYPE_BUY ? (entryPrice - minDistSL) : (entryPrice + minDistSL));
   }

   long stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double minStop  = (stopsLevel + 1) * _Point;
   if(type == ORDER_TYPE_BUY && stopsLevel > 0 && rawStop > entryPrice - minStop)
      rawStop = entryPrice - minStop;
   if(type == ORDER_TYPE_SELL && stopsLevel > 0 && rawStop < entryPrice + minStop)
      rawStop = entryPrice + minStop;

   slOut = NormalizeDouble(rawStop, _Digits);
   if(type == ORDER_TYPE_BUY && slOut >= entryPrice) return false;
   if(type == ORDER_TYPE_SELL && slOut <= entryPrice) return false;
   return true;
}

bool OpenScalpPosition(const ENUM_ORDER_TYPE type, const double price, const double sl)
{
   bool ok = false;
   if(type == ORDER_TYPE_BUY)
      ok = trade.Buy(InpLots, _Symbol, price, sl, 0.0, "GH_SCALP");
   else
      ok = trade.Sell(InpLots, _Symbol, price, sl, 0.0, "GH_SCALP");

   uint ret = trade.ResultRetcode();
   if(!ok || (ret != TRADE_RETCODE_DONE && ret != TRADE_RETCODE_PLACED))
   {
      PrintFormat("❌ [SCALP] 下单失败 retcode=%u %s", ret, trade.ResultRetcodeDescription());
      if(IsFatalRetcode(ret))
      {
         ResetScalpState("fatal retcode");
      }
      else
      {
         scalpFailRetries++;
         if(InpScalpMaxRetries <= 0 || scalpFailRetries >= InpScalpMaxRetries)
            ResetScalpState("retries exhausted");
         else if(InpScalpRetryCooldownSec > 0)
            scalpNextRetryAt = TimeCurrent() + InpScalpRetryCooldownSec;
      }
      return false;
   }

   double fillPrice = (trade.ResultPrice() > 0.0 ? trade.ResultPrice() : price);
   double initRisk  = MathAbs(fillPrice - sl);
   ulong t = 0;
   long  pid = 0;
   ENUM_POS_MODE pm = POS_MODE_NONE;
   if(GetOpenPositionInfo(t, pid, pm) != 0 && pid > 0)
      SavePosMetaScalp(pid, initRisk, fillPrice, 0);

   ResetScalpState("scalp order filled");
   PrintFormat("✅ [SCALP] 开%s %.2f手 price=%.*f sl=%.*f risk=%.1fpt",
               type == ORDER_TYPE_BUY ? "多" : "空", InpLots, _Digits, fillPrice, _Digits, sl, initRisk / _Point);
   return true;
}

void ProcessScalp(const bool scalpAllowedByRegime, const double ask, const double bid)
{
   if(!InpEnableScalp)
   {
      ResetScalpState("scalp disabled");
      return;
   }

   if(!scalpAllowedByRegime)
   {
      ResetScalpState("regime left scalp zone");
      return;
   }

   // 时段与周五强平过滤（点差瞬时扩大时只暂停不销毁设伏）
   if(!InSession(TimeCurrent()) || (InpFridayClose && IsFridayCloseTime()))
   {
      ResetScalpState("outside session or friday close");
      return;
   }

   double spreadUSD = 0.0;
   if(!IsSpreadAllowed(spreadUSD))
      return;

   if(scalpNextRetryAt > 0 && TimeCurrent() < scalpNextRetryAt)
      return;

   bool allowBuyH1 = true, allowSellH1 = true;
   if(!EvaluateScalpH1Filter(ask, bid, allowBuyH1, allowSellH1))
      return;

   double upper = 0.0, middle = 0.0, lower = 0.0;
   if(!ReadM5Bands(upper, middle, lower))
      return;

   // ===== 阶段 1：空闲态，检测布林触轨设伏 =====
   if(scalpState == SCALP_IDLE)
   {
      bool touchLower = (bid <= lower);
      bool touchUpper = (ask >= upper);
      if(touchLower && touchUpper) return;

      double reqDist = InpScalpBandDistPts * _Point;
      datetime srcBar = iTime(_Symbol, PERIOD_M5, 0);

      if(touchLower)
      {
         if(IsScalpCooldownActive(ORDER_TYPE_BUY)) return;
         if(!allowBuyH1) return;
         if(InpScalpBandDistFilter && (lower - bid) < reqDist) return;
         ArmScalpState(SCALP_WAIT_BUY_BREAK, srcBar,
                       StringFormat("ℹ [SCALP] 下轨设伏 bid=%.*f lower=%.*f dist=%.1fpt",
                                    _Digits, bid, _Digits, lower, (lower - bid) / _Point));
         return; // 同 Tick 不穿透到二阶段
      }
      if(touchUpper)
      {
         if(IsScalpCooldownActive(ORDER_TYPE_SELL)) return;
         if(!allowSellH1) return;
         if(InpScalpBandDistFilter && (ask - upper) < reqDist) return;
         ArmScalpState(SCALP_WAIT_SELL_BREAK, srcBar,
                       StringFormat("ℹ [SCALP] 上轨设伏 ask=%.*f upper=%.*f dist=%.1fpt",
                                    _Digits, ask, _Digits, upper, (ask - upper) / _Point));
         return;
      }
      return;
   }

   // ===== 阶段 2：等待 M1 反转 K 线结构突破 =====
   if(InpScalpTimeoutM1Bars > 0 && scalpArmedTime > 0)
   {
      int maxSec = InpScalpTimeoutM1Bars * PeriodSeconds(PERIOD_M1);
      if((int)(TimeCurrent() - scalpArmedTime) >= maxSec)
      {
         ResetScalpState("timeout");
         return;
      }
   }

   bool waitBuy  = (scalpState == SCALP_WAIT_BUY_BREAK);
   bool waitSell = (scalpState == SCALP_WAIT_SELL_BREAK);

   if(waitBuy && !allowBuyH1)  { ResetScalpState("H1 filter blocked buy");  return; }
   if(waitSell && !allowSellH1){ ResetScalpState("H1 filter blocked sell"); return; }

   // 中轨/反向轨空间失效撤伏
   if(waitBuy)
   {
      if(ask >= upper) { ResetScalpState("reached upper band"); return; }
      if(InpScalpCancelAtMidBand && bid >= middle) { ResetScalpState("reverted to mid band"); return; }
      if(IsScalpCooldownActive(ORDER_TYPE_BUY)) { ResetScalpState("buy cooldown"); return; }
   }
   else if(waitSell)
   {
      if(bid <= lower) { ResetScalpState("reached lower band"); return; }
      if(InpScalpCancelAtMidBand && ask <= middle) { ResetScalpState("reverted to mid band"); return; }
      if(IsScalpCooldownActive(ORDER_TYPE_SELL)) { ResetScalpState("sell cooldown"); return; }
   }

   MqlRates m1[];
   ArraySetAsSeries(m1, true);
   if(CopyRates(_Symbol, PERIOD_M1, 0, 2, m1) < 2) return;
   MqlRates m1Live = m1[0];
   MqlRates m1Prev = m1[1];

   double brkBuf    = MathMax(0, InpScalpBreakBufPts) * _Point;
   double buyLevel  = m1Prev.high + brkBuf;
   double sellLevel = m1Prev.low  - brkBuf;

   double rng      = m1Prev.high - m1Prev.low;
   double posReq   = MathMax(0.0, MathMin(1.0, InpScalpClosePosRatio));
   double buyPos   = (rng > 0.0 ? (m1Prev.close - m1Prev.low) / rng : 0.0);
   double sellPos  = (rng > 0.0 ? (m1Prev.high - m1Prev.close) / rng : 0.0);
   bool   buyRevOK = (!InpScalpRequireRevBar || (m1Prev.close > m1Prev.open && buyPos >= posReq));
   bool   sellRevOK= (!InpScalpRequireRevBar || (m1Prev.close < m1Prev.open && sellPos >= posReq));

   if(waitBuy && buyRevOK && bid > buyLevel && m1Live.time != scalpLastBuyTryM1)
   {
      double sl = 0.0;
      bool wideSL = false;
      if(!BuildScalpStopLoss(ORDER_TYPE_BUY, ask, m1Prev, m1Live, sl, wideSL))
      {
         if(wideSL)
         {
            if(InpScalpResetOnWideSL) ResetScalpState("buy SL > max");
            else scalpLastBuyTryM1 = m1Live.time;
         }
         return;
      }
      if(OpenScalpPosition(ORDER_TYPE_BUY, ask, sl))
         scalpLastBuyTryM1 = m1Live.time;
      return;
   }

   if(waitSell && sellRevOK && bid < sellLevel && m1Live.time != scalpLastSellTryM1)
   {
      double sl = 0.0;
      bool wideSL = false;
      if(!BuildScalpStopLoss(ORDER_TYPE_SELL, bid, m1Prev, m1Live, sl, wideSL))
      {
         if(wideSL)
         {
            if(InpScalpResetOnWideSL) ResetScalpState("sell SL > max");
            else scalpLastSellTryM1 = m1Live.time;
         }
         return;
      }
      if(OpenScalpPosition(ORDER_TYPE_SELL, bid, sl))
         scalpLastSellTryM1 = m1Live.time;
      return;
   }
}

// Scalp 分批止盈 + 自适应 R/ATR 吊灯移动止损
bool ComputePartialVol(const double curVol, const double pct, double &closeVol)
{
   closeVol = 0.0;
   double minVol  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double stepVol = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(minVol <= 0.0 || stepVol <= 0.0 || curVol < minVol * 2.0 - 1e-9) return false;
   double raw = curVol * (pct / 100.0);
   double steps = MathFloor((raw + 1e-9) / stepVol);
   double v = steps * stepVol;
   if(v < minVol) v = minVol;
   if(curVol - v < minVol - 1e-9) return false;
   closeVol = NormalizeDouble(v, 2);
   return (closeVol >= minVol);
}

void ManageScalpTrailing(const ulong ticket, const long posId, const int dir, const double ask, const double bid)
{
   if(!PositionSelectByTicket(ticket)) return;

   double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
   double curSL     = PositionGetDouble(POSITION_SL);
   double curTP     = PositionGetDouble(POSITION_TP);
   double curVol    = PositionGetDouble(POSITION_VOLUME);
   double mktPrice  = (dir > 0 ? bid : ask);

   string kRisk = GvKey("RISK", posId);
   string kBest = GvKey("BEST", posId);
   string kPart = GvKey("PART", posId);

   double initRisk = (GlobalVariableCheck(kRisk) ? GlobalVariableGet(kRisk) : MathAbs(openPrice - curSL));
   if(initRisk <= 0.0) return;
   if(!GlobalVariableCheck(kRisk)) GlobalVariableSet(kRisk, initRisk);

   double bestPrice = (GlobalVariableCheck(kBest) ? GlobalVariableGet(kBest) : openPrice);
   if(dir > 0 && mktPrice > bestPrice) { bestPrice = mktPrice; GlobalVariableSet(kBest, bestPrice); }
   if(dir < 0 && mktPrice < bestPrice) { bestPrice = mktPrice; GlobalVariableSet(kBest, bestPrice); }

   int partState = (GlobalVariableCheck(kPart) ? (int)MathRound(GlobalVariableGet(kPart)) : 0);

   double profitPrice = (dir > 0 ? (bid - openPrice) : (openPrice - ask));
   double profitR     = profitPrice / initRisk;
   double bestR       = (dir > 0 ? (bestPrice - openPrice) : (openPrice - bestPrice)) / initRisk;
   datetime now       = TimeCurrent();

   // 1. 分批止盈（手数 >= 2 * minVol 时生效）
   if(InpScalpEnablePartialTP && partState == 0 && (now - scalpLastPartialFailAt) >= 3)
   {
      bool hitR   = (InpScalpPartialTriggerR > 0.0 && profitR >= InpScalpPartialTriggerR);
      bool hitMid = false;
      if(InpScalpPartialAtMidBand && profitPrice > 0.0)
      {
         double u = 0.0, m = 0.0, l = 0.0;
         if(ReadM5Bands(u, m, l))
            hitMid = (dir > 0 ? (bid >= m) : (ask <= m));
      }
      if(hitR || hitMid)
      {
         double closeVol = 0.0;
         if(!ComputePartialVol(curVol, InpScalpPartialPercent, closeVol))
         {
            partState = 2;
            GlobalVariableSet(kPart, 2.0);
         }
         else if(trade.PositionClosePartial(ticket, closeVol, InpSlippagePts) &&
                 (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_DONE_PARTIAL))
         {
            partState = 1;
            GlobalVariableSet(kPart, 1.0);
            if(!PositionSelectByTicket(ticket)) return;
            curSL = PositionGetDouble(POSITION_SL);
            curTP = PositionGetDouble(POSITION_TP);
         }
         else
         {
            scalpLastPartialFailAt = now;
         }
      }
   }

   if((now - scalpLastModifyFailAt) < 3) return;

   double targetSL = 0.0;
   bool   hasTarget = false;
   bool   partBE = (partState == 1 && InpScalpPartialMoveToBE);

   if((InpScalpBETriggerR > 0.0 && bestR >= InpScalpBETriggerR) || partBE)
   {
      double beOff = MathMax(0, InpScalpBEBufPts) * _Point;
      targetSL  = (dir > 0 ? (openPrice + beOff) : (openPrice - beOff));
      hasTarget = true;
   }

   if(InpScalpTrailStartR > 0.0 && bestR >= InpScalpTrailStartR)
   {
      double atrBuf[1];
      double atrBasis = initRisk;
      if(CopyBuffer(hATR_M5, 0, 1, 1, atrBuf) == 1 && atrBuf[0] > 0.0)
         atrBasis = atrBuf[0];

      bool   inTight  = (InpScalpTightR > 0.0 && bestR >= InpScalpTightR && InpScalpTightATRMult > 0.0);
      double atrMult  = (inTight ? InpScalpTightATRMult  : InpScalpTrailATRMult);
      double maxDistR = (inTight ? InpScalpTightMaxDistR : InpScalpTrailMaxDistR);

      if(atrMult > 0.0)
      {
         double dist = atrBasis * atrMult;
         if(maxDistR > 0.0 && dist > initRisk * maxDistR)
            dist = initRisk * maxDistR;

         double chSL = (dir > 0 ? (bestPrice - dist) : (bestPrice + dist));
         if(!hasTarget)
         {
            targetSL  = chSL;
            hasTarget = true;
         }
         else if((dir > 0 && chSL > targetSL) || (dir < 0 && chSL < targetSL))
         {
            targetSL = chSL;
         }
      }
   }

   if(!hasTarget) return;

   long stopsLvl  = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLvl = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   long minLim    = (stopsLvl > freezeLvl ? stopsLvl : freezeLvl);
   double minDist = (minLim > 0 ? (minLim + 1) * _Point : 0.0);

   if(dir > 0)
   {
      if(minDist > 0.0 && targetSL > bid - minDist) targetSL = bid - minDist;
      if(curTP > 0.0 && targetSL >= curTP) targetSL = curTP - _Point;
      targetSL = NormalizeDouble(targetSL, _Digits);
      if(targetSL <= 0.0 || targetSL >= bid) return;
      if(curSL > 0.0 && targetSL <= curSL + _Point * 0.5) return;
   }
   else
   {
      if(minDist > 0.0 && targetSL < ask + minDist) targetSL = ask + minDist;
      if(curTP > 0.0 && targetSL <= curTP) targetSL = curTP + _Point;
      targetSL = NormalizeDouble(targetSL, _Digits);
      if(targetSL <= ask) return;
      if(curSL > 0.0 && targetSL >= curSL - _Point * 0.5) return;
   }

   if(!trade.PositionModify(ticket, targetSL, curTP))
   {
      scalpLastModifyFailAt = now;
      if(InpVerboseLog)
         PrintFormat("⚠ [SCALP] 移损失败 ret=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

// ==================== 生命周期函数 ====================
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
   if(InpLots <= 0.0 || InpTrendEMAPeriod < 2 || InpATRPeriod < 1 || InpERPeriod < 2 || InpBandsPeriod < 2)
   {
      Print("❌ 核心参数非法");
      return(INIT_PARAMETERS_INCORRECT);
   }

   hEMA_M5   = iMA(_Symbol, PERIOD_M5, InpTrendEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hATR_M5   = iATR(_Symbol, PERIOD_M5, InpATRPeriod);
   hBands_M5 = iBands(_Symbol, PERIOD_M5, InpBandsPeriod, 0, InpBandsDeviation, PRICE_CLOSE);
   if(hEMA_M5 == INVALID_HANDLE || hATR_M5 == INVALID_HANDLE || hBands_M5 == INVALID_HANDLE)
   {
      Print("❌ 基础指标句柄创建失败");
      return(INIT_FAILED);
   }

   if(InpAnchor != ANCHOR_OFF)
   {
      anchorTF    = (InpAnchor == ANCHOR_H1 ? PERIOD_H1 : PERIOD_M15);
      hEMA_Anchor = iMA(_Symbol, anchorTF, InpAnchorEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
      if(hEMA_Anchor == INVALID_HANDLE) { Print("❌ 趋势锚句柄失败"); return(INIT_FAILED); }
   }

   if(InpRegimeMode == REGIME_ER_ADX)
   {
      hADX_M15 = iADX(_Symbol, PERIOD_M15, InpRegimeADXPeriod);
      if(hADX_M15 == INVALID_HANDLE) { Print("❌ M15 ADX 句柄失败"); return(INIT_FAILED); }
   }

   if(InpScalpUseH1Filter)
   {
      hH1_MA  = iMA(_Symbol, PERIOD_H1, InpScalpH1MAPeriod, 0, MODE_EMA, PRICE_CLOSE);
      hH1_ATR = iATR(_Symbol, PERIOD_H1, 14);
      if(hH1_MA == INVALID_HANDLE) { Print("❌ H1 趋势均线句柄失败"); return(INIT_FAILED); }
   }

   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);

   gvPrefix      = StringFormat("GH_%I64d_", InpMagicNum);
   lastM5BarTime = iTime(_Symbol, PERIOD_M5, 0);
   CleanupGlobals();
   RefreshScalpCooldownCache();

   PrintFormat("✅ GoldHybrid_TrendScalp 初始化成功 | Trend=%s Scalp=%s Regime=%s Lots=%.2f",
               InpEnableTrend ? "ON" : "OFF",
               InpEnableScalp ? "ON" : "OFF",
               EnumToString(InpRegimeMode),
               InpLots);
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(hEMA_M5     != INVALID_HANDLE) IndicatorRelease(hEMA_M5);
   if(hATR_M5     != INVALID_HANDLE) IndicatorRelease(hATR_M5);
   if(hEMA_Anchor != INVALID_HANDLE) IndicatorRelease(hEMA_Anchor);
   if(hADX_M15    != INVALID_HANDLE) IndicatorRelease(hADX_M15);
   if(hBands_M5   != INVALID_HANDLE) IndicatorRelease(hBands_M5);
   if(hH1_MA      != INVALID_HANDLE) IndicatorRelease(hH1_MA);
   if(hH1_ATR     != INVALID_HANDLE) IndicatorRelease(hH1_ATR);
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      UpdateScalpCooldownByDeal(trans.deal);
      CleanupGlobals();
   }
}

void OnTick()
{
   // 1. 周五强平
   if(IsFridayCloseTime())
   {
      CloseAllPositions();
      ResetScalpState("friday close");
   }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0) return;

   // 2. 评估当前行情分流状态
   bool   allowTrend = false;
   bool   allowScalp = false;
   double erVal      = 0.0;
   double auxVal     = 0.0;
   EvaluateRegime(allowTrend, allowScalp, erVal, auxVal);

   // 3. M5 新 K 线优先检测 Trend 信号（趋势优先级最高）
   datetime curM5Bar = iTime(_Symbol, PERIOD_M5, 0);
   if(curM5Bar != 0 && curM5Bar != lastM5BarTime)
   {
      if(CheckTrendSignal(allowTrend, erVal))
         lastM5BarTime = curM5Bar;
   }

   // 4. 查询当前持仓，按所属模式分别管理出场；仅在空仓时运行 Scalp 信号
   ulong ticket = 0;
   long  posId  = 0;
   ENUM_POS_MODE posMode = POS_MODE_NONE;
   int dir = GetOpenPositionInfo(ticket, posId, posMode);

   if(dir != 0)
   {
      ResetScalpState("position open");
      if(posMode == POS_MODE_TREND)
         ManageTrendTrailing(ticket, posId, dir);
      else if(posMode == POS_MODE_SCALP)
         ManageScalpTrailing(ticket, posId, dir, ask, bid);
   }
   else
   {
      ProcessScalp(allowScalp, ask, bid);
   }
}
//+------------------------------------------------------------------+
