// ==================================================================
// 【功能说明】布林触轨 + 结构突破 + ATR 动态止损的黄金剥头皮大型 EA
//
// 核心逻辑：
//   1. 趋势过滤 + 分型结构突破 + ATR 自适应止损，四类进场模式互斥
//   2. 模式含结构突破、布林收回、Tick 反弹、M1 极速；状态机设伏等突破，10 根 K 线超时
//   3. 下单失败重试 3 次；支持 R 倍数保本 + ATR 吊灯渐进收紧（及旧版固定点数阶梯）移动止损，带改单失败冷却
//   4. 点差/单仓/同品种同 Magic 限制，无加仓分批；M1 极速模式支持结构止损上下限保护
//
// 关键参数：InpLots=0.03, InpATRMultiplier=1.5, InpTrailingMode=ADAPTIVE_R_ATR, InpMagicNumber=888888
// 注意事项：默认开启 M1 极速突破模式；趋势均线周期由 InpTrendMATimeframe 控制（默认 H1）
// ==================================================================

//+------------------------------------------------------------------+
//| Gold Scalper Structure TrendATR (Structure + H1 MA + ATR Dynamic SL) |
//| Copyright 2026                                                        |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, FullStack Engr."
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

enum ENUM_TRADE_STATE
{
   STATE_IDLE = 0,         // 空闲：等待新的布林触发
   STATE_WAIT_BUY_BREAK,   // 已触发做多观察：等待上破结构位
   STATE_WAIT_SELL_BREAK   // 已触发做空观察：等待下破结构位
};

enum ENUM_FAST_REENTRY_STATE
{
   FAST_REENTRY_IDLE = 0,
   FAST_WAIT_BUY_BREAK,
   FAST_WAIT_SELL_BREAK
};

enum ENUM_TRAILING_MODE
{
   TRAILING_MODE_ADAPTIVE_R_ATR = 0, // R倍数保本 + ATR吊灯渐进收紧（推荐）
   TRAILING_MODE_FIXED_STEP          // 固定点数阶梯保本/移动止损（旧版）
};

input group "=== Trading Settings ==="
input double   InpLots               = 0.03;   // 下单手数
input int      InpStopLossPoints     = 5000;   // 亚盘时段使用固定止损（点）
input int      InpTakeProfitPoints   = 0;       // 固定止盈（点），<=0 表示不设 TP（交由ATR吊灯移动止损追踪）
input int      InpMaxSpreadPoints    = 700;    // 允许的最大点差（点）
input int      InpSlippagePoints     = 200;    // 允许滑点（点）
input int      InpMaxOrderRetries    = 3;      // 等待突破状态下连续下单失败的最大重试次数（<=0 表示失败即重置）
input int      InpRetryCooldownSec   = 5;      // 下单失败后的重试冷却秒数
input long     InpMagicNumber        = 888888; // EA 魔术号，用于识别本EA订单
input bool     InpSinglePositionOnly = true;   // true=同品种同Magic仅允许1单；false=允许同时持有多单

input group "=== Time Settings (GMT Control) ==="
input bool     InpUseTimeFilter      = false;   // 是否启用GMT时段过滤
input int      InpBrokerGMTOffset    = 0;      // 经纪商服务器时间相对GMT偏移（小时）
input int      InpStartHourGMT       = 1;      // 允许开仓起始小时（GMT，含）
input int      InpEndHourGMT         = 8;      // 允许开仓结束小时（GMT，不含）

input group "=== Entry Mode Switches ==="
input bool     InpEnableStructureBreakout = false;  // 启用结构突破确认开仓
input bool     InpEnableBandReentry       = false;  // 启用布林带收回进场
input bool     InpEnableTickReboundReentry = false; // 启用当前K线(shift=0)触轨后反弹进场
input bool     InpEnableM1FastBreakReentry = true;  // 启用独立布林触发设伏 + M1上一根高低点实时突破进场
input bool     InpEnableTickReboundBuy     = true; // 启用下轨触发反弹做多
input bool     InpEnableTickReboundSell    = true; // 启用上轨触发回落做空
input int      InpTickReboundPoints        = 1000;   // 从当根K线极值反弹/回落点数（50点约0.5美元）
input bool     InpEnableBandDistanceFilter  = true;  // 启用远离布林线过滤：触轨后需远离N点才激活反弹条件
input int      InpBandDistancePoints        = 4000;    // 远离布林线距离（点）：极值需超出布林轨至少该距离
input int      InpM1FastBreakSLBufferPoints = 500;   // 极速版止损缓冲点数：基于 M1[1] 高/低点上下偏移
input int      InpM1FastMinSLPoints         = 1200;  // 极速版最小止损下限（点），防M1极小K线被扫，<=0不限制
input int      InpM1FastMaxSLPoints         = 4000;  // 极速版最大止损上限（点），M1巨幅K线超限时跳过开仓，<=0不限制
input int      InpM1FastCooldownMinutes    = 60;    // 同方向亏损止损后的冷却分钟数，适用于全部进场模式，<=0关闭

input group "=== Indicator Settings ==="
input int      InpBandsPeriod        = 20;     // 布林线周期
input double   InpBandsDeviation     = 2.0;    // 布林线标准差倍数
input int      InpBandsShift         = 0;      // 布林线位移
input bool     InpUseClosedBarBands  = false;  // true=使用已收盘K线布林轨，false=使用当前K线（Tick级）
input bool     InpRequireCandleColor = true;   // true=要求收回K线方向确认（买阳卖阴）
input ENUM_TIMEFRAMES InpFractalTimeframe = PERIOD_M1; // 突破确认的分型周期
input int      InpFractalLookback    = 5;     // 分型回看根数（用于找最近结构高低点）
input int      InpSignalTimeoutBars  = 6;      // 观察信号超时K线数

input group "=== Trend Filter ==="
input bool              InpUseTrendFilter    = false;       // 是否启用趋势均线过滤
input ENUM_TIMEFRAMES   InpTrendMATimeframe  = PERIOD_H1;   // 趋势均线周期（默认H1）
input int               InpTrendMAPeriod     = 50;          // 趋势均线周期（常用50或200）
input ENUM_MA_METHOD    InpTrendMAMethod     = MODE_EMA;    // 均线类型
input ENUM_APPLIED_PRICE InpTrendMAPrice     = PRICE_CLOSE; // 均线价格源

input group "=== ATR Dynamic StopLoss ==="
input int               InpATRPeriod         = 14;         // ATR周期
input ENUM_TIMEFRAMES   InpATRTimeframe      = PERIOD_M5; // ATR计算周期
input double            InpATRMultiplier     = 1.5;        // ATR止损倍数
input int               InpATRMaxSLPoints    = 6000;       // ATR止损最大上限（点），<=0不限制
input bool              InpStrictATRInEuUs   = true; // 欧美盘若波动幅度指标获取失败则跳过下单
input int               InpLondonStartGMT    = 7;   // 伦敦开盘小时（GMT，含）
input int               InpLondonEndGMT      = 17;  // 伦敦收盘小时（GMT，不含）
input int               InpNewYorkStartGMT   = 13;  // 纽约开盘小时（GMT，含）
input int               InpNewYorkEndGMT     = 22;  // 纽约收盘小时（GMT，不含）

input group "=== Profit Protection (Trailing Stop) ==="
input bool               InpEnableProfitProtect      = true;                         // 是否启用利润保护移动止损
input ENUM_TRAILING_MODE InpTrailingMode             = TRAILING_MODE_ADAPTIVE_R_ATR; // 移动止损模式
input double             InpProtectBETriggerR        = 1.0;                          // [自适应] 浮盈达多少R触发保本（1R=初始止损距离）
input int                InpProtectBEBufferPoints    = 150;                          // [自适应] 保本锁利缓冲点数（覆盖点差/手续费）
input double             InpProtectTrailStartR       = 1.5;                          // [自适应] 浮盈达多少R启动ATR吊灯追踪
input double             InpProtectTrailATRMult      = 1.6;                          // [自适应] 第一阶段ATR吊灯回撤倍数
input double             InpProtectTightR            = 2.5;                          // [自适应] 浮盈达多少R进入收紧锁定阶段
input double             InpProtectTightATRMult      = 0.9;                          // [自适应] 收紧阶段ATR吊灯回撤倍数
input int                InpProtectModifyRetrySec    = 3;                            // 改单失败后的最小重试冷却秒数
input int                InpProtectTriggerPoints     = 6200;                         // [固定点数] 浮盈达到该点数后触发首次保本
input int                InpProtectBreakevenOffsetPt = 1000;                         // [固定点数] 首次触发时止损移动到开仓价 +/- 该点数
input int                InpProtectStepTriggerPoints = 3000;                         // [固定点数] 浮盈每增加该点数，执行下一次抬升
input int                InpProtectStepMovePoints    = 1300;                         // [固定点数] 每一步止损推进点数

input group "=== Debug ==="
input bool     InpDebugLog           = true;   // 是否打印调试日志
input int      InpLogIntervalSec     = 10;     // 调试日志最小间隔秒数，<=0 表示不节流
input bool     InpDiagReentryLog     = true;   // 是否打印布林收回信号摘要诊断
input bool     InpDiagReentryDetailLog = false; // 是否打印布林收回详细诊断（字段较多）
input bool     InpDiagTickReboundLog = true;   // 是否打印Tick反弹进场被拦截原因
input bool     InpLogTradeLifecycle  = true;   // 是否打印每笔交易开/平仓摘要（便于复盘调参）

CTrade trade;                           // 交易执行对象
int    hBands    = INVALID_HANDLE;      // 布林线句柄
int    hFractals = INVALID_HANDLE;      // 分型句柄
int    hTrendMA  = INVALID_HANDLE;      // H1趋势均线句柄
int    hATR      = INVALID_HANDLE;      // ATR句柄

double upperBuff[];                     // 布林线上轨缓存
double lowerBuff[];                     // 布林线下轨缓存
double fractalUpBuff[];                 // 上分型缓存（结构高点）
double fractalDownBuff[];               // 下分型缓存（结构低点）
double trendMABuff[];                   // H1趋势均线缓存
double atrBuff[];                       // ATR缓存

ENUM_TRADE_STATE currentState        = STATE_IDLE; // 当前状态机状态
ENUM_FAST_REENTRY_STATE fastReentryState = FAST_REENTRY_IDLE; // M1极速版等待状态
double           targetBreakoutPrice = 0.0;        // 当前等待突破的结构位价格
datetime         signalTime          = 0;          // 进入等待状态时刻（用于超时）
int              failedSubmitCount   = 0;          // 当前等待信号下连续下单失败次数
datetime         nextSubmitAllowedAt = 0;          // 下次允许重试下单的时间
datetime         lastSignalBarTime   = 0;          // 最近一次处理过的已收盘信号K线时间
datetime         fastSignalTime      = 0;          // M1极速版设伏时间（用于超时）
datetime         fastSignalBarTime   = 0;          // 最近一次设伏所对应的已收盘信号K线时间
datetime         lastTickBuyAttemptBarTime = 0;    // 当前K线反弹做多最近一次尝试下单K线时间
datetime         lastTickSellAttemptBarTime = 0;   // 当前K线回落做空最近一次尝试下单K线时间
datetime         lastTickBuyDiagBarTime = 0;       // 当前K线反弹做多最近一次打印诊断K线时间
datetime         lastTickSellDiagBarTime = 0;      // 当前K线回落做空最近一次打印诊断K线时间
datetime         lastFastBuyAttemptBarTime = 0;    // M1极速突破做多最近一次尝试下单的M1当前K线时间
datetime         lastFastSellAttemptBarTime = 0;   // M1极速突破做空最近一次尝试下单的M1当前K线时间
datetime         lastFastBuyDiagBarTime = 0;       // M1极速突破做多最近一次打印诊断的M1当前K线时间
datetime         lastFastSellDiagBarTime = 0;      // M1极速突破做空最近一次打印诊断的M1当前K线时间
datetime         lastFastIdleDiagBarTime = 0;      // M1极速版空闲状态最近一次打印诊断的M1当前K线时间
datetime         lastFastConfigDiagBarTime = 0;    // M1极速版配置问题最近一次打印诊断的M1当前K线时间
datetime         lastFastBuyCooldownDiagBarTime = 0;  // M1极速版做多冷却最近一次打印诊断的M1当前K线时间
datetime         lastFastSellCooldownDiagBarTime = 0; // M1极速版做空冷却最近一次打印诊断的M1当前K线时间
int              lastKnownPositionCount = 0;       // 上一个tick记录的本EA持仓数（用于识别刚平仓）
bool             wasEntryBlocked = false;          // 上一tick是否处于开仓阻塞状态
string           lastBlockReasonKey = "";          // 上一tick的阻塞原因（用于去重）
long             trackedPosIds[];                  // 追踪中的持仓ID（用于平仓时计算点数）
double           trackedPosEntryPrices[];          // 追踪持仓的开仓价
int              trackedPosDirections[];           // 方向：1=BUY,-1=SELL
double           trackedPosInitSLs[];              // 开仓初始SL
double           trackedPosInitTPs[];              // 开仓初始TP
long             posProtectIds[];                  // 移动止损追踪中的持仓ID（POSITION_IDENTIFIER）
double           posProtectInitRisks[];            // 持仓初始风险1R（价格距离）
double           posProtectBestPrices[];           // 持仓期间最有利价格（多单最高Bid/空单最低Ask）
datetime         posProtectLastFailTimes[];        // 最近一次改单失败时间（用于退避冷却）

bool ShouldLog()
{
   if(!InpDebugLog)
      return false;

   if(InpLogIntervalSec <= 0)
      return true;

   static datetime lastLog = 0;
   datetime now = TimeCurrent();
   if(now - lastLog >= InpLogIntervalSec)
   {
      lastLog = now;
      return true;
   }

   return false;
}

void LogInfo(const string message)
{
   if(ShouldLog())
      Print(message);
}

string BoolToText(const bool value)
{
   return (value ? "true" : "false");
}

string TradeStateToText(const ENUM_TRADE_STATE state)
{
   switch(state)
   {
      case STATE_IDLE:
         return "IDLE";
      case STATE_WAIT_BUY_BREAK:
         return "WAIT_BUY_BREAK";
      case STATE_WAIT_SELL_BREAK:
         return "WAIT_SELL_BREAK";
   }
   return "UNKNOWN";
}

string TimeframeToText(const ENUM_TIMEFRAMES timeframe)
{
   switch(timeframe)
   {
      case PERIOD_M1:   return "M1";
      case PERIOD_M2:   return "M2";
      case PERIOD_M3:   return "M3";
      case PERIOD_M4:   return "M4";
      case PERIOD_M5:   return "M5";
      case PERIOD_M6:   return "M6";
      case PERIOD_M10:  return "M10";
      case PERIOD_M12:  return "M12";
      case PERIOD_M15:  return "M15";
      case PERIOD_M20:  return "M20";
      case PERIOD_M30:  return "M30";
      case PERIOD_H1:   return "H1";
      case PERIOD_H2:   return "H2";
      case PERIOD_H3:   return "H3";
      case PERIOD_H4:   return "H4";
      case PERIOD_H6:   return "H6";
      case PERIOD_H8:   return "H8";
      case PERIOD_H12:  return "H12";
      case PERIOD_D1:   return "D1";
      case PERIOD_W1:   return "W1";
      case PERIOD_MN1:  return "MN1";
   }
   return EnumToString(timeframe);
}

string FastReentryStateToText(const ENUM_FAST_REENTRY_STATE state)
{
   switch(state)
   {
      case FAST_REENTRY_IDLE:
         return "FAST_IDLE";
      case FAST_WAIT_BUY_BREAK:
         return "FAST_WAIT_BUY_BREAK";
      case FAST_WAIT_SELL_BREAK:
         return "FAST_WAIT_SELL_BREAK";
   }
   return "FAST_UNKNOWN";
}

void AppendFailReason(string &reasons, const string reason)
{
   if(reasons != "")
      reasons += "|";
   reasons += reason;
}

int FindTrackedPositionIndex(const long positionId)
{
   int total = ArraySize(trackedPosIds);
   for(int i = 0; i < total; ++i)
   {
      if(trackedPosIds[i] == positionId)
         return i;
   }
   return -1;
}

void RemoveTrackedPositionByIndex(const int idx)
{
   int total = ArraySize(trackedPosIds);
   if(idx < 0 || idx >= total)
      return;

   int last = total - 1;
   if(idx != last)
   {
      trackedPosIds[idx] = trackedPosIds[last];
      trackedPosEntryPrices[idx] = trackedPosEntryPrices[last];
      trackedPosDirections[idx] = trackedPosDirections[last];
      trackedPosInitSLs[idx] = trackedPosInitSLs[last];
      trackedPosInitTPs[idx] = trackedPosInitTPs[last];
   }

   ArrayResize(trackedPosIds, last);
   ArrayResize(trackedPosEntryPrices, last);
   ArrayResize(trackedPosDirections, last);
   ArrayResize(trackedPosInitSLs, last);
   ArrayResize(trackedPosInitTPs, last);
}

void UpsertTrackedPosition(const long positionId,
                           const double entryPrice,
                           const int direction,
                           const double initSL,
                           const double initTP)
{
   if(positionId <= 0 || direction == 0)
      return;

   int idx = FindTrackedPositionIndex(positionId);
   if(idx < 0)
   {
      int newSize = ArraySize(trackedPosIds) + 1;
      ArrayResize(trackedPosIds, newSize);
      ArrayResize(trackedPosEntryPrices, newSize);
      ArrayResize(trackedPosDirections, newSize);
      ArrayResize(trackedPosInitSLs, newSize);
      ArrayResize(trackedPosInitTPs, newSize);
      idx = newSize - 1;
   }

   trackedPosIds[idx] = positionId;
   trackedPosEntryPrices[idx] = entryPrice;
   trackedPosDirections[idx] = direction;
   trackedPosInitSLs[idx] = initSL;
   trackedPosInitTPs[idx] = initTP;
}

bool PopTrackedPosition(const long positionId,
                        double &entryPrice,
                        int &direction,
                        double &initSL,
                        double &initTP)
{
   int idx = FindTrackedPositionIndex(positionId);
   if(idx < 0)
      return false;

   entryPrice = trackedPosEntryPrices[idx];
   direction = trackedPosDirections[idx];
   initSL = trackedPosInitSLs[idx];
   initTP = trackedPosInitTPs[idx];
   RemoveTrackedPositionByIndex(idx);
   return true;
}

string DealTypeToText(const ENUM_DEAL_TYPE dealType)
{
   switch(dealType)
   {
      case DEAL_TYPE_BUY:  return "BUY";
      case DEAL_TYPE_SELL: return "SELL";
   }
   return "OTHER";
}

string DealEntryToText(const ENUM_DEAL_ENTRY entryType)
{
   switch(entryType)
   {
      case DEAL_ENTRY_IN:     return "IN";
      case DEAL_ENTRY_OUT:    return "OUT";
      case DEAL_ENTRY_INOUT:  return "INOUT";
      case DEAL_ENTRY_OUT_BY: return "OUT_BY";
   }
   return "UNKNOWN";
}

string DealReasonToText(const ENUM_DEAL_REASON reason)
{
   switch(reason)
   {
      case DEAL_REASON_CLIENT:    return "CLIENT";
      case DEAL_REASON_MOBILE:    return "MOBILE";
      case DEAL_REASON_WEB:       return "WEB";
      case DEAL_REASON_EXPERT:    return "EXPERT";
      case DEAL_REASON_SL:        return "SL";
      case DEAL_REASON_TP:        return "TP";
      case DEAL_REASON_SO:        return "SO";
      case DEAL_REASON_ROLLOVER:  return "ROLLOVER";
      case DEAL_REASON_VMARGIN:   return "VMARGIN";
   }
   return "OTHER";
}

void LogTradeLifecycleByDeal(const ulong dealTicket)
{
   if(!InpLogTradeLifecycle)
      return;

   if(dealTicket == 0 || !HistoryDealSelect(dealTicket))
      return;

   string symbol = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
   long magic = (long)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
   if(symbol != _Symbol || magic != InpMagicNumber)
      return;

   ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
   ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
   long positionId = (long)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   double dealPrice = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   double dealVolume = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   string dealComment = HistoryDealGetString(dealTicket, DEAL_COMMENT);
   string chartTf = TimeframeToText((ENUM_TIMEFRAMES)_Period);

   if(entryType == DEAL_ENTRY_IN)
   {
      double sl = HistoryDealGetDouble(dealTicket, DEAL_SL);
      double tp = HistoryDealGetDouble(dealTicket, DEAL_TP);
      if(!MathIsValidNumber(sl) || sl <= 0.0)
         sl = 0.0;
      if(!MathIsValidNumber(tp) || tp <= 0.0)
         tp = 0.0;

      int direction = 0;
      if(dealType == DEAL_TYPE_BUY)
         direction = 1;
      else if(dealType == DEAL_TYPE_SELL)
         direction = -1;

      if(direction != 0 && positionId > 0)
         UpsertTrackedPosition(positionId, dealPrice, direction, sl, tp);

      double slPoints = 0.0;
      double tpPoints = 0.0;
      if(direction == 1)
      {
         if(sl > 0.0)
            slPoints = (dealPrice - sl) / _Point;
         if(tp > 0.0)
            tpPoints = (tp - dealPrice) / _Point;
      }
      else if(direction == -1)
      {
         if(sl > 0.0)
            slPoints = (sl - dealPrice) / _Point;
         if(tp > 0.0)
            tpPoints = (dealPrice - tp) / _Point;
      }

      double rr = 0.0;
      if(slPoints > 0.0 && tpPoints > 0.0)
         rr = tpPoints / slPoints;

      Print(StringFormat("Trade IN: deal=%s pos=%s type=%s vol=%.2f price=%s sl=%s tp=%s slPts=%.1f tpPts=%.1f rr=%.2f reason=%s magic=%I64d chartTF=%s comment=%s",
                         (string)dealTicket,
                         (string)positionId,
                         DealTypeToText(dealType),
                         dealVolume,
                         DoubleToString(dealPrice, _Digits),
                         DoubleToString(sl, _Digits),
                         DoubleToString(tp, _Digits),
                         slPoints,
                         tpPoints,
                         rr,
                         DealReasonToText(reason),
                         magic,
                         chartTf,
                         dealComment));
      return;
   }

   if(entryType == DEAL_ENTRY_OUT || entryType == DEAL_ENTRY_OUT_BY || entryType == DEAL_ENTRY_INOUT)
   {
      double profit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
      double swap = HistoryDealGetDouble(dealTicket, DEAL_SWAP);
      double commission = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
      double net = profit + swap + commission;

      double entryPrice = 0.0;
      int direction = 0;
      double initSL = 0.0;
      double initTP = 0.0;
      bool hasTracked = PopTrackedPosition(positionId, entryPrice, direction, initSL, initTP);

      double pnlPoints = 0.0;
      if(hasTracked && direction != 0)
      {
         if(direction == 1)
            pnlPoints = (dealPrice - entryPrice) / _Point;
         else
            pnlPoints = (entryPrice - dealPrice) / _Point;
      }

      Print(StringFormat("Trade OUT: deal=%s pos=%s entryType=%s closeType=%s vol=%.2f exit=%s entry=%s pnlPts=%.1f net=%.2f reason=%s initSL=%s initTP=%s magic=%I64d chartTF=%s comment=%s",
                         (string)dealTicket,
                         (string)positionId,
                         DealEntryToText(entryType),
                         DealTypeToText(dealType),
                         dealVolume,
                         DoubleToString(dealPrice, _Digits),
                         DoubleToString(entryPrice, _Digits),
                         pnlPoints,
                         net,
                         DealReasonToText(reason),
                         DoubleToString(initSL, _Digits),
                         DoubleToString(initTP, _Digits),
                         magic,
                         chartTf,
                         dealComment));
   }
}

void ResetState(const string reason = "")
{
   currentState = STATE_IDLE;
   targetBreakoutPrice = 0.0;
   signalTime = 0;
   failedSubmitCount = 0;
   nextSubmitAllowedAt = 0;

   if(reason != "")
      LogInfo("State reset: " + reason);
}

void ResetFastReentryState(const string reason = "")
{
   ENUM_FAST_REENTRY_STATE prevState = fastReentryState;
   datetime prevSignalBarTime = fastSignalBarTime;
   datetime prevSignalTime = fastSignalTime;

   fastReentryState = FAST_REENTRY_IDLE;
   fastSignalTime = 0;
   fastSignalBarTime = 0;

   if(reason != "")
      LogInfo(StringFormat("Fast state reset: %s prev=%s sourceBar=%s armedFor=%dsec",
                           reason,
                           FastReentryStateToText(prevState),
                           (prevSignalBarTime > 0 ? TimeToString(prevSignalBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0"),
                           (prevSignalTime > 0 ? (int)(TimeCurrent() - prevSignalTime) : 0)));
}

void ArmFastReentryState(const ENUM_FAST_REENTRY_STATE newState,
                         const datetime sourceBarTime,
                         const string message)
{
   fastReentryState = newState;
   fastSignalTime = TimeCurrent();
   fastSignalBarTime = sourceBarTime;
   lastFastBuyDiagBarTime = 0;
   lastFastSellDiagBarTime = 0;
   lastFastIdleDiagBarTime = 0;
   lastFastBuyCooldownDiagBarTime = 0;
   lastFastSellCooldownDiagBarTime = 0;
   Print(message);
   LogInfo(StringFormat("Fast state armed: state=%s sourceBar=%s",
                        FastReentryStateToText(newState),
                        (sourceBarTime > 0 ? TimeToString(sourceBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0")));
}

void BeginWatchState(const ENUM_TRADE_STATE newState,
                     const double breakoutPrice,
                     const string messagePrefix)
{
   currentState = newState;
   targetBreakoutPrice = breakoutPrice;
   signalTime = TimeCurrent();
   failedSubmitCount = 0;
   nextSubmitAllowedAt = 0;
   Print(messagePrefix, DoubleToString(targetBreakoutPrice, _Digits));
}

bool IsFatalTradeRetcode(const uint retcode)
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

void HandleOrderFailure(const string side)
{
   uint retcode = trade.ResultRetcode();
   string retMsg = trade.ResultRetcodeDescription();
   Print(side, " failed. retcode=", retcode, " msg=", retMsg);

   if(IsFatalTradeRetcode(retcode))
   {
      ResetState(side + " fatal error retcode=" + IntegerToString((int)retcode));
      return;
   }

   failedSubmitCount++;
   if(InpMaxOrderRetries <= 0 || failedSubmitCount >= InpMaxOrderRetries)
   {
      ResetState(side + " retries exhausted.");
      return;
   }

   if(InpRetryCooldownSec > 0)
      nextSubmitAllowedAt = TimeCurrent() + InpRetryCooldownSec;
   else
      nextSubmitAllowedAt = 0;

   LogInfo(StringFormat("%s retry scheduled: count=%d/%d cooldown=%d sec retcode=%u",
                        side, failedSubmitCount, InpMaxOrderRetries, InpRetryCooldownSec, retcode));
}

int GetCurrentGMTHour()
{
   MqlDateTime dt;
   TimeCurrent(dt);

   int currentGMT = dt.hour - InpBrokerGMTOffset;
   if(currentGMT < 0)
      currentGMT += 24;
   if(currentGMT >= 24)
      currentGMT -= 24;
   return currentGMT;
}

bool IsTradingTime(int &currentGMT)
{
   currentGMT = GetCurrentGMTHour();

   if(!InpUseTimeFilter)
      return true;

   if(InpStartHourGMT < InpEndHourGMT)
      return (currentGMT >= InpStartHourGMT && currentGMT < InpEndHourGMT);

   return (currentGMT >= InpStartHourGMT || currentGMT < InpEndHourGMT);
}

bool IsHourInRange(const int hour, const int startHour, const int endHour)
{
   if(startHour == endHour)
      return true;

   if(startHour < endHour)
      return (hour >= startHour && hour < endHour);

   return (hour >= startHour || hour < endHour);
}

bool IsEuUsSession(const int currentGMT)
{
   bool londonOpen = IsHourInRange(currentGMT, InpLondonStartGMT, InpLondonEndGMT);
   bool nyOpen = IsHourInRange(currentGMT, InpNewYorkStartGMT, InpNewYorkEndGMT);
   return (londonOpen || nyOpen);
}

bool ModifyPositionStops(const ulong ticket,
                         const double stopLoss,
                         const double takeProfit,
                         uint &retcode,
                         string &retMsg)
{
   MqlTradeRequest request;
   MqlTradeResult result;
   ZeroMemory(request);
   ZeroMemory(result);

   request.action = TRADE_ACTION_SLTP;
   request.position = ticket;
   request.symbol = _Symbol;
   request.sl = stopLoss;
   request.tp = takeProfit;

   bool sent = OrderSend(request, result);
   retcode = result.retcode;
   retMsg = result.comment;

   if(!sent && retcode == 0)
      retcode = (uint)GetLastError();

   return ((sent && retcode == TRADE_RETCODE_DONE) ||
           retcode == TRADE_RETCODE_NO_CHANGES);
}

bool ReadATR(double &atrValue);

int FindPosProtectIndex(const long posId)
{
   int total = ArraySize(posProtectIds);
   for(int i = 0; i < total; ++i)
   {
      if(posProtectIds[i] == posId)
         return i;
   }
   return -1;
}

void RemovePosProtectByIndex(const int idx)
{
   int total = ArraySize(posProtectIds);
   if(idx < 0 || idx >= total)
      return;

   int last = total - 1;
   if(idx != last)
   {
      posProtectIds[idx] = posProtectIds[last];
      posProtectInitRisks[idx] = posProtectInitRisks[last];
      posProtectBestPrices[idx] = posProtectBestPrices[last];
      posProtectLastFailTimes[idx] = posProtectLastFailTimes[last];
   }

   ArrayResize(posProtectIds, last);
   ArrayResize(posProtectInitRisks, last);
   ArrayResize(posProtectBestPrices, last);
   ArrayResize(posProtectLastFailTimes, last);
}

void RegisterPosProtectOnEntry(const long posId,
                               const double entryPrice,
                               const double initSL,
                               const int direction)
{
   if(posId <= 0 || entryPrice <= 0.0 || direction == 0)
      return;

   double risk = 0.0;
   if(direction == 1 && initSL > 0.0 && initSL < entryPrice)
      risk = entryPrice - initSL;
   else if(direction == -1 && initSL > 0.0 && initSL > entryPrice)
      risk = initSL - entryPrice;

   int idx = FindPosProtectIndex(posId);
   if(idx < 0)
   {
      int newSize = ArraySize(posProtectIds) + 1;
      ArrayResize(posProtectIds, newSize);
      ArrayResize(posProtectInitRisks, newSize);
      ArrayResize(posProtectBestPrices, newSize);
      ArrayResize(posProtectLastFailTimes, newSize);
      idx = newSize - 1;

      posProtectIds[idx] = posId;
      posProtectInitRisks[idx] = risk;
      posProtectBestPrices[idx] = entryPrice;
      posProtectLastFailTimes[idx] = 0;
   }
   else if(risk > 0.0 && posProtectInitRisks[idx] <= 0.0)
   {
      posProtectInitRisks[idx] = risk;
   }
}

void CleanupClosedPosProtect()
{
   int total = ArraySize(posProtectIds);
   for(int i = total - 1; i >= 0; --i)
   {
      long trackedId = posProtectIds[i];
      bool stillOpen = false;
      for(int j = PositionsTotal() - 1; j >= 0; --j)
      {
         ulong ticket = PositionGetTicket(j);
         if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;
         if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
            PositionGetInteger(POSITION_MAGIC) == InpMagicNumber &&
            (long)PositionGetInteger(POSITION_IDENTIFIER) == trackedId)
         {
            stillOpen = true;
            break;
         }
      }
      if(!stillOpen)
         RemovePosProtectByIndex(i);
   }
}

int EnsurePosProtectEntry(const long posId,
                          const ENUM_POSITION_TYPE posType,
                          const double openPrice,
                          const double currentSL,
                          const double marketPrice)
{
   int idx = FindPosProtectIndex(posId);
   if(idx < 0)
   {
      int newSize = ArraySize(posProtectIds) + 1;
      ArrayResize(posProtectIds, newSize);
      ArrayResize(posProtectInitRisks, newSize);
      ArrayResize(posProtectBestPrices, newSize);
      ArrayResize(posProtectLastFailTimes, newSize);
      idx = newSize - 1;

      posProtectIds[idx] = posId;
      posProtectInitRisks[idx] = 0.0;
      posProtectBestPrices[idx] = openPrice;
      posProtectLastFailTimes[idx] = 0;
   }

   if(posProtectInitRisks[idx] <= 0.0)
   {
      double inferredRisk = 0.0;
      if(posType == POSITION_TYPE_BUY && currentSL > 0.0 && currentSL < openPrice)
         inferredRisk = openPrice - currentSL;
      else if(posType == POSITION_TYPE_SELL && currentSL > 0.0 && currentSL > openPrice)
         inferredRisk = currentSL - openPrice;

      if(inferredRisk <= 0.0)
      {
         double atrVal = 0.0;
         if(ReadATR(atrVal) && InpATRMultiplier > 0.0)
            inferredRisk = atrVal * InpATRMultiplier;
         else if(InpStopLossPoints > 0)
            inferredRisk = InpStopLossPoints * _Point;
         else
            inferredRisk = 1000 * _Point;
      }
      posProtectInitRisks[idx] = inferredRisk;
   }

   if(posType == POSITION_TYPE_BUY)
   {
      if(marketPrice > posProtectBestPrices[idx])
         posProtectBestPrices[idx] = marketPrice;
   }
   else
   {
      if(posProtectBestPrices[idx] <= 0.0 || marketPrice < posProtectBestPrices[idx])
         posProtectBestPrices[idx] = marketPrice;
   }

   return idx;
}

void ApplyProfitProtection(const double ask, const double bid)
{
   if(!InpEnableProfitProtect)
      return;

   if(InpTrailingMode == TRAILING_MODE_FIXED_STEP && InpProtectTriggerPoints <= 0)
      return;

   int stepTrigger = InpProtectStepTriggerPoints;
   if(stepTrigger <= 0)
      stepTrigger = InpProtectTriggerPoints;

   int stepMove = InpProtectStepMovePoints;
   if(stepMove < 0)
      stepMove = 0;

   long stopLevelPoints = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevelPoints = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   long minLimitPoints = (stopLevelPoints > freezeLevelPoints ? stopLevelPoints : freezeLevelPoints);
   double minDistance = 0.0;
   if(minLimitPoints > 0)
      minDistance = (minLimitPoints + 1) * _Point; // 严格避开最小止损/冻结距离边界

   double atrValue = 0.0;
   bool hasATR = false;
   if(InpTrailingMode == TRAILING_MODE_ADAPTIVE_R_ATR)
      hasATR = ReadATR(atrValue);

   datetime now = TimeCurrent();

   for(int i = PositionsTotal() - 1; i >= 0; --i)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol ||
         PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
      {
         continue;
      }

      ENUM_POSITION_TYPE posType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      if(posType != POSITION_TYPE_BUY && posType != POSITION_TYPE_SELL)
         continue;

      long posId = (long)PositionGetInteger(POSITION_IDENTIFIER);
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      double currentTP = PositionGetDouble(POSITION_TP);
      double marketPrice = (posType == POSITION_TYPE_BUY ? bid : ask);

      int pIdx = EnsurePosProtectEntry(posId, posType, openPrice, currentSL, marketPrice);
      if(InpProtectModifyRetrySec > 0 &&
         posProtectLastFailTimes[pIdx] > 0 &&
         (now - posProtectLastFailTimes[pIdx]) < InpProtectModifyRetrySec)
      {
         continue;
      }

      double profitPrice = (posType == POSITION_TYPE_BUY ? (bid - openPrice) : (openPrice - ask));
      double profitPoints = profitPrice / _Point;
      double targetSL = 0.0;
      double logProfitR = 0.0;
      double logBestR = 0.0;

      if(InpTrailingMode == TRAILING_MODE_ADAPTIVE_R_ATR)
      {
         double initRisk = posProtectInitRisks[pIdx];
         if(initRisk <= 0.0)
            continue;

         double bestPrice = posProtectBestPrices[pIdx];
         double bestProfitPrice = (posType == POSITION_TYPE_BUY ? (bestPrice - openPrice) : (openPrice - bestPrice));
         logProfitR = profitPrice / initRisk;
         logBestR = bestProfitPrice / initRisk;

         bool hasTarget = false;

         // 第一阶段：达到指定R倍数后立即保本（带小额锁利缓冲）
         if(InpProtectBETriggerR > 0.0 && logBestR >= InpProtectBETriggerR)
         {
            double beOffset = MathMax(0, InpProtectBEBufferPoints) * _Point;
            double beSL = (posType == POSITION_TYPE_BUY ? (openPrice + beOffset) : (openPrice - beOffset));
            targetSL = beSL;
            hasTarget = true;
         }

         // 第二/三阶段：达到追踪R倍数后启动ATR吊灯追踪，并在高R时收紧回撤倍数
         if(InpProtectTrailStartR > 0.0 && logBestR >= InpProtectTrailStartR)
         {
            double atrBasis = (hasATR ? atrValue : initRisk);
            double atrMult = InpProtectTrailATRMult;
            if(InpProtectTightR > 0.0 && logBestR >= InpProtectTightR && InpProtectTightATRMult > 0.0)
               atrMult = InpProtectTightATRMult;

            if(atrMult > 0.0)
            {
               double trailDist = atrBasis * atrMult;
               double chandelierSL = (posType == POSITION_TYPE_BUY ? (bestPrice - trailDist) : (bestPrice + trailDist));
               if(!hasTarget)
               {
                  targetSL = chandelierSL;
                  hasTarget = true;
               }
               else if(posType == POSITION_TYPE_BUY)
               {
                  if(chandelierSL > targetSL)
                     targetSL = chandelierSL;
               }
               else
               {
                  if(chandelierSL < targetSL)
                     targetSL = chandelierSL;
               }
            }
         }

         if(!hasTarget)
            continue;
      }
      else
      {
         if(profitPoints < InpProtectTriggerPoints)
            continue;

         int steps = 0;
         if(stepTrigger > 0 && stepMove > 0)
            steps = (int)MathFloor((profitPoints - InpProtectTriggerPoints) / stepTrigger);

         double lockPoints = InpProtectBreakevenOffsetPt + (double)steps * stepMove;
         if(lockPoints < InpProtectBreakevenOffsetPt)
            lockPoints = InpProtectBreakevenOffsetPt;

         if(posType == POSITION_TYPE_BUY)
            targetSL = openPrice + lockPoints * _Point;
         else
            targetSL = openPrice - lockPoints * _Point;
      }

      if(posType == POSITION_TYPE_BUY)
      {
         double maxAllowedSL = bid - minDistance;
         if(minDistance > 0.0 && targetSL > maxAllowedSL)
            targetSL = maxAllowedSL;

         if(currentTP > 0.0 && targetSL >= currentTP)
            targetSL = currentTP - _Point;

         targetSL = NormalizeDouble(targetSL, _Digits);
         if(targetSL <= 0.0 || targetSL >= bid)
            continue;
         if(currentSL > 0.0 && targetSL <= currentSL + _Point * 0.5)
            continue;
      }
      else
      {
         double minAllowedSL = ask + minDistance;
         if(minDistance > 0.0 && targetSL < minAllowedSL)
            targetSL = minAllowedSL;

         if(currentTP > 0.0 && targetSL <= currentTP)
            targetSL = currentTP + _Point;

         targetSL = NormalizeDouble(targetSL, _Digits);
         if(targetSL <= ask)
            continue;
         if(currentSL > 0.0 && targetSL >= currentSL - _Point * 0.5)
            continue;
      }

      uint retcode = 0;
      string retMsg = "";
      if(ModifyPositionStops(ticket, targetSL, currentTP, retcode, retMsg))
      {
         posProtectLastFailTimes[pIdx] = 0;
         if(InpTrailingMode == TRAILING_MODE_ADAPTIVE_R_ATR)
         {
            LogInfo(StringFormat("Profit protect moved(R-ATR): ticket=%s type=%s profit=%.1fpt(%.2fR/max%.2fR) oldSL=%s newSL=%s",
                                 (string)ticket,
                                 (posType == POSITION_TYPE_BUY ? "BUY" : "SELL"),
                                 profitPoints,
                                 logProfitR,
                                 logBestR,
                                 DoubleToString(currentSL, _Digits),
                                 DoubleToString(targetSL, _Digits)));
         }
         else
         {
            LogInfo(StringFormat("Profit protect moved: ticket=%s type=%s profit=%.1fpt oldSL=%s newSL=%s",
                                 (string)ticket,
                                 (posType == POSITION_TYPE_BUY ? "BUY" : "SELL"),
                                 profitPoints,
                                 DoubleToString(currentSL, _Digits),
                                 DoubleToString(targetSL, _Digits)));
         }
      }
      else
      {
         posProtectLastFailTimes[pIdx] = now;
         LogInfo(StringFormat("Profit protect failed: ticket=%s ret=%u msg=%s targetSL=%s cooldown=%ds",
                              (string)ticket,
                              retcode,
                              retMsg,
                              DoubleToString(targetSL, _Digits),
                              InpProtectModifyRetrySec));
      }
   }

   if(ArraySize(posProtectIds) > 0)
      CleanupClosedPosProtect();
}

int CountEAOpenPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; --i)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;

      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
      {
         count++;
      }
   }
   return count;
}

bool ReadBandsByHandle(const int bandsHandle, const int shift, double &upper, double &lower)
{
   // iBands: 0=中轨,1=上轨,2=下轨
   if(CopyBuffer(bandsHandle, 1, shift, 1, upperBuff) < 1)
      return false;

   if(CopyBuffer(bandsHandle, 2, shift, 1, lowerBuff) < 1)
      return false;

   upper = upperBuff[0];
   lower = lowerBuff[0];
   return true;
}

bool ReadBandsByShift(const int shift, double &upper, double &lower)
{
   return ReadBandsByHandle(hBands, shift, upper, lower);
}

bool ReadBands(double &upper, double &lower)
{
   int shift = (InpUseClosedBarBands ? 1 : 0);
   return ReadBandsByShift(shift, upper, lower);
}

bool ReadTrendMA(double &trendMA)
{
   if(CopyBuffer(hTrendMA, 0, 1, 1, trendMABuff) < 1)
      return false;

   trendMA = trendMABuff[0];
   return (MathIsValidNumber(trendMA) && trendMA > 0.0);
}

bool ReadATR(double &atrValue)
{
   if(CopyBuffer(hATR, 0, 1, 1, atrBuff) < 1)
      return false;

   atrValue = atrBuff[0];
   return (MathIsValidNumber(atrValue) && atrValue > 0.0);
}

bool ReadBarByShiftOnTf(const ENUM_TIMEFRAMES timeframe, const int shift, MqlRates &bar)
{
   MqlRates rates[1];
   if(CopyRates(_Symbol, timeframe, shift, 1, rates) < 1)
      return false;

   bar = rates[0];
   return true;
}

bool ReadBarByShift(const int shift, MqlRates &bar)
{
   return ReadBarByShiftOnTf(_Period, shift, bar);
}

bool IsValidPrice(const double value)
{
   if(!MathIsValidNumber(value))
      return false;
   if(value <= 0.0)
      return false;
   if(value == EMPTY_VALUE || value == DBL_MAX)
      return false;
   return true;
}

double GetRecentSwingHigh()
{
   int copied = CopyBuffer(hFractals, 0, 2, InpFractalLookback, fractalUpBuff);
   if(copied <= 0)
      return 0.0;

   for(int i = 0; i < copied; i++)
   {
      if(IsValidPrice(fractalUpBuff[i]))
         return fractalUpBuff[i];
   }
   return 0.0;
}

double GetRecentSwingLow()
{
   int copied = CopyBuffer(hFractals, 1, 2, InpFractalLookback, fractalDownBuff);
   if(copied <= 0)
      return 0.0;

   for(int i = 0; i < copied; i++)
   {
      if(IsValidPrice(fractalDownBuff[i]))
         return fractalDownBuff[i];
   }
   return 0.0;
}

bool IsSignalTimedOut()
{
   int periodSec = PeriodSeconds(_Period);
   if(periodSec <= 0)
      periodSec = 60;

   return (TimeCurrent() - signalTime) > (periodSec * InpSignalTimeoutBars);
}

bool IsFastSignalTimedOut()
{
   int periodSec = PeriodSeconds(_Period);
   if(periodSec <= 0)
      periodSec = 60;

   return (fastSignalTime > 0 && (TimeCurrent() - fastSignalTime) > (periodSec * InpSignalTimeoutBars));
}

bool IsM1FastCooldownActive(const ENUM_ORDER_TYPE orderType,
                            datetime &lastCloseTime,
                            int &remainingSec,
                            ulong &lastDealTicket,
                            double &lastNetProfit)
{
   lastCloseTime = 0;
   remainingSec = 0;
   lastDealTicket = 0;
   lastNetProfit = 0.0;

   if(InpM1FastCooldownMinutes <= 0)
      return false;

   int lookbackSec = MathMax(InpM1FastCooldownMinutes * 60, 7200);
   if(!HistorySelect(TimeCurrent() - lookbackSec, TimeCurrent()))
      return false;

   int dealsTotal = HistoryDealsTotal();
   for(int i = dealsTotal - 1; i >= 0; --i)
   {
      ulong dealTicket = HistoryDealGetTicket(i);
      if(dealTicket == 0)
         continue;

      if((long)HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != InpMagicNumber)
         continue;
      if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != _Symbol)
         continue;

      ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
      if(entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_OUT_BY && entryType != DEAL_ENTRY_INOUT)
         continue;

      ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
      bool wasBuyPosition = (dealType == DEAL_TYPE_SELL);
      bool wasSellPosition = (dealType == DEAL_TYPE_BUY);

      if((orderType == ORDER_TYPE_BUY && !wasBuyPosition) ||
         (orderType == ORDER_TYPE_SELL && !wasSellPosition))
      {
         continue;
      }

      ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
      double profit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
      double swap = HistoryDealGetDouble(dealTicket, DEAL_SWAP);
      double commission = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
      double netProfit = profit + swap + commission;
      datetime closeTime = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);

      lastCloseTime = closeTime;
      lastDealTicket = dealTicket;
      lastNetProfit = netProfit;

      if(reason == DEAL_REASON_SL && netProfit < 0.0)
      {
         remainingSec = InpM1FastCooldownMinutes * 60 - (int)(TimeCurrent() - closeTime);
         if(remainingSec > 0)
            return true;
      }
      break;
   }

   return false;
}

bool IsLossCooldownBlocked(const ENUM_ORDER_TYPE orderType,
                          const string contextLabel)
{
   datetime cooldownCloseTime = 0;
   int cooldownRemainingSec = 0;
   ulong cooldownDealTicket = 0;
   double cooldownNetProfit = 0.0;

   if(!IsM1FastCooldownActive(orderType,
                              cooldownCloseTime,
                              cooldownRemainingSec,
                              cooldownDealTicket,
                              cooldownNetProfit))
   {
      return false;
   }

   string side = (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL");
   LogInfo(StringFormat("%s blocked: %s loss cooldown active. remain=%dsec lastSLDeal=%s close=%s net=%.2f",
                        side,
                        contextLabel,
                        cooldownRemainingSec,
                        (string)cooldownDealTicket,
                        TimeToString(cooldownCloseTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS),
                        cooldownNetProfit));
   return true;
}

bool BuildM1FastBreakStopLossPrice(const ENUM_ORDER_TYPE type,
                                   const double entryPrice,
                                   const MqlRates &m1SignalBar,
                                   double &stopLossPrice)
{
   double bufferDistance = MathMax(0, InpM1FastBreakSLBufferPoints) * _Point;
   double rawStop = 0.0;

   if(type == ORDER_TYPE_BUY)
   {
      if(!IsValidPrice(m1SignalBar.low))
         return false;
      rawStop = m1SignalBar.low - bufferDistance;
   }
   else
   {
      if(!IsValidPrice(m1SignalBar.high))
         return false;
      rawStop = m1SignalBar.high + bufferDistance;
   }

   double rawDistance = (type == ORDER_TYPE_BUY ? (entryPrice - rawStop) : (rawStop - entryPrice));
   if(rawDistance <= 0.0)
      return false;

   if(InpM1FastMaxSLPoints > 0)
   {
      double maxFastDist = InpM1FastMaxSLPoints * _Point;
      if(rawDistance > maxFastDist)
      {
         LogInfo(StringFormat("M1 fast %s SL too wide: raw=%.1fpt > max=%dpt, skip entry.",
                              (type == ORDER_TYPE_BUY ? "BUY" : "SELL"),
                              rawDistance / _Point,
                              InpM1FastMaxSLPoints));
         return false;
      }
   }

   if(InpM1FastMinSLPoints > 0)
   {
      double minFastDist = InpM1FastMinSLPoints * _Point;
      if(rawDistance < minFastDist)
      {
         rawStop = (type == ORDER_TYPE_BUY ? (entryPrice - minFastDist) : (entryPrice + minFastDist));
         LogInfo(StringFormat("M1 fast %s SL widened to floor: raw=%.1fpt -> min=%dpt",
                              (type == ORDER_TYPE_BUY ? "BUY" : "SELL"),
                              rawDistance / _Point,
                              InpM1FastMinSLPoints));
      }
   }

   long stopsLevelPoints = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double minStopDistance = stopsLevelPoints * _Point;

   if(type == ORDER_TYPE_BUY)
   {
      double maxAllowedStop = entryPrice - (minStopDistance + _Point);
      if(stopsLevelPoints > 0 && rawStop > maxAllowedStop)
      {
         rawStop = maxAllowedStop;
         LogInfo(StringFormat("M1 fast BUY SL adjusted by StopLevel: required>%d pt", (int)stopsLevelPoints));
      }
   }
   else
   {
      double minAllowedStop = entryPrice + (minStopDistance + _Point);
      if(stopsLevelPoints > 0 && rawStop < minAllowedStop)
      {
         rawStop = minAllowedStop;
         LogInfo(StringFormat("M1 fast SELL SL adjusted by StopLevel: required>%d pt", (int)stopsLevelPoints));
      }
   }

   stopLossPrice = NormalizeDouble(rawStop, _Digits);
   if((type == ORDER_TYPE_BUY && stopLossPrice >= entryPrice) ||
      (type == ORDER_TYPE_SELL && stopLossPrice <= entryPrice))
      return false;

   return true;
}

bool BuildStopLossPrice(const ENUM_ORDER_TYPE type,
                        const double entryPrice,
                        const int currentGMT,
                        double &stopLossPrice,
                        bool &usedATR)
{
   stopLossPrice = 0.0;
   usedATR = false;

   bool euUsSession = IsEuUsSession(currentGMT);
   double slDistance = 0.0;

   // 欧美盘优先使用ATR动态止损；其余时段回退固定止损
   if(euUsSession)
   {
      double atrValue = 0.0;
      if(ReadATR(atrValue))
      {
         slDistance = atrValue * InpATRMultiplier;
         usedATR = true;

         if(InpATRMaxSLPoints > 0)
         {
            double maxAtrDistance = InpATRMaxSLPoints * _Point;
            if(slDistance > maxAtrDistance)
            {
               LogInfo(StringFormat("ATR SL capped: raw=%.1fpt cap=%dpt",
                                    slDistance / _Point,
                                    InpATRMaxSLPoints));
               slDistance = maxAtrDistance;
            }
         }
      }
      else if(InpStrictATRInEuUs)
      {
         return false;
      }
   }

   if(slDistance <= 0.0)
   {
      if(InpStopLossPoints <= 0)
         return true;

      slDistance = InpStopLossPoints * _Point;
      usedATR = false;
   }

   long stopsLevelPoints = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double minStopDistance = stopsLevelPoints * _Point;
   if(stopsLevelPoints > 0 && slDistance <= minStopDistance)
   {
      slDistance = minStopDistance + _Point; // 严格大于经纪商最小止损距离
      LogInfo(StringFormat("SL distance adjusted by StopLevel: required>%d pt", (int)stopsLevelPoints));
   }

   if(type == ORDER_TYPE_BUY)
      stopLossPrice = NormalizeDouble(entryPrice - slDistance, _Digits);
   else
      stopLossPrice = NormalizeDouble(entryPrice + slDistance, _Digits);

   return true;
}

double BuildTakeProfitPrice(const ENUM_ORDER_TYPE type, const double price)
{
   if(InpTakeProfitPoints <= 0)
      return 0.0;

   if(type == ORDER_TYPE_BUY)
      return NormalizeDouble(price + InpTakeProfitPoints * _Point, _Digits);

   return NormalizeDouble(price - InpTakeProfitPoints * _Point, _Digits);
}

bool TryOpenReentryOrderEx(const ENUM_ORDER_TYPE type,
                          const double price,
                          const int currentGMT,
                          const bool useCustomSL,
                          const double customSL,
                          const string orderComment,
                          const string slModeLabel)
{
   string side = (type == ORDER_TYPE_BUY ? "BUY" : "SELL");

   if(nextSubmitAllowedAt > 0 && TimeCurrent() < nextSubmitAllowedAt)
   {
      LogInfo(StringFormat("%s cooldown: wait %d sec before retry.", side, (int)(nextSubmitAllowedAt - TimeCurrent())));
      return false;
   }

   if(IsLossCooldownBlocked(type, orderComment))
      return false;

   double sl = customSL;
   bool usedATR = false;
   if(!useCustomSL)
   {
      if(!BuildStopLossPrice(type, price, currentGMT, sl, usedATR))
      {
         LogInfo(side + " blocked: ATR unavailable in EU/US session.");
         return false;
      }
   }

   double tp = BuildTakeProfitPrice(type, price);
   string modeLabel = slModeLabel;
   if(modeLabel == "")
      modeLabel = (usedATR ? "ATR" : "Fixed");

   LogInfo(StringFormat("%s submit(reentry): price=%s sl=%s tp=%s mode=%s",
                        side,
                        DoubleToString(price, _Digits),
                        DoubleToString(sl, _Digits),
                        DoubleToString(tp, _Digits),
                        modeLabel));

   bool isOpened = false;
   if(type == ORDER_TYPE_BUY)
      isOpened = trade.Buy(InpLots, _Symbol, price, sl, tp, orderComment);
   else
      isOpened = trade.Sell(InpLots, _Symbol, price, sl, tp, orderComment);

   if(isOpened)
   {
      Print(side, " opened (reentry): ", DoubleToString(price, _Digits),
            " SL=", DoubleToString(sl, _Digits),
            " TP=", DoubleToString(tp, _Digits),
            " mode=", modeLabel);
      ResetState();
      return true;
   }

   HandleOrderFailure(side);
   return false;
}

bool TryOpenReentryOrder(const ENUM_ORDER_TYPE type, const double price, const int currentGMT)
{
   return TryOpenReentryOrderEx(type,
                                price,
                                currentGMT,
                                false,
                                0.0,
                                (type == ORDER_TYPE_BUY ? "BB Reentry Buy" : "BB Reentry Sell"),
                                "");
}

bool ProcessStructureBreakout(const int currentGMT,
                              const double ask,
                              const double bid,
                              const double trendMA,
                              const bool allowBuyTrend,
                              const bool allowSellTrend)
{
   if(!InpEnableStructureBreakout)
   {
      if(currentState != STATE_IDLE)
         ResetState("structure breakout mode disabled.");
      return false;
   }

   double upper = 0.0;
   double lower = 0.0;
   if(!ReadBands(upper, lower))
   {
      LogInfo("CopyBuffer failed for Bollinger Bands.");
      return false;
   }

   switch(currentState)
   {
      case STATE_IDLE:
      {
         bool touchedLowerBand = (bid <= lower);
         bool touchedUpperBand = (ask >= upper);

         if(allowBuyTrend && touchedLowerBand)
         {
            double swingHigh = GetRecentSwingHigh();
            if(IsValidPrice(swingHigh))
            {
               BeginWatchState(STATE_WAIT_BUY_BREAK, swingHigh, "Observe BUY: touched lower band, wait break above ");
               return true;
            }

            LogInfo(StringFormat("Observe BUY canceled: lower band touched but no valid swing high. bid=%s lower=%s",
                                 DoubleToString(bid, _Digits), DoubleToString(lower, _Digits)));
         }
         else if(allowSellTrend && touchedUpperBand)
         {
            double swingLow = GetRecentSwingLow();
            if(IsValidPrice(swingLow))
            {
               BeginWatchState(STATE_WAIT_SELL_BREAK, swingLow, "Observe SELL: touched upper band, wait break below ");
               return true;
            }

            LogInfo(StringFormat("Observe SELL canceled: upper band touched but no valid swing low. ask=%s upper=%s",
                                 DoubleToString(ask, _Digits), DoubleToString(upper, _Digits)));
         }
         else
         {
            if(touchedLowerBand && !allowBuyTrend)
            {
               LogInfo(StringFormat("Lower band touched but BUY trend blocked: bid=%s lower=%s trendMA=%s",
                                    DoubleToString(bid, _Digits), DoubleToString(lower, _Digits),
                                    DoubleToString(trendMA, _Digits)));
            }

            if(touchedUpperBand && !allowSellTrend)
            {
               LogInfo(StringFormat("Upper band touched but SELL trend blocked: ask=%s upper=%s trendMA=%s",
                                    DoubleToString(ask, _Digits), DoubleToString(upper, _Digits),
                                    DoubleToString(trendMA, _Digits)));
            }
         }
         return false;
      }

      case STATE_WAIT_BUY_BREAK:
      {
         if(!allowBuyTrend)
         {
            ResetState("trend filter no longer bullish.");
            return true;
         }

         if(IsSignalTimedOut())
         {
            ResetState("buy confirmation timeout.");
            return true;
         }

         if(bid <= lower)
         {
            double newSwingHigh = GetRecentSwingHigh();
            if(IsValidPrice(newSwingHigh) && newSwingHigh < targetBreakoutPrice)
            {
               targetBreakoutPrice = newSwingHigh;
               LogInfo("BUY level updated: " + DoubleToString(targetBreakoutPrice, _Digits));
            }
         }

         if(ask > targetBreakoutPrice)
         {
            if(nextSubmitAllowedAt > 0 && TimeCurrent() < nextSubmitAllowedAt)
            {
               LogInfo(StringFormat("BUY cooldown: wait %d sec before retry.", (int)(nextSubmitAllowedAt - TimeCurrent())));
               return true;
            }

            if(IsLossCooldownBlocked(ORDER_TYPE_BUY, "Structure Break Buy"))
               return true;

            double sl = 0.0;
            bool usedATR = false;
            if(!BuildStopLossPrice(ORDER_TYPE_BUY, ask, currentGMT, sl, usedATR))
            {
               LogInfo("BUY blocked: ATR unavailable in EU/US session.");
               return true;
            }

            double tp = BuildTakeProfitPrice(ORDER_TYPE_BUY, ask);
            LogInfo(StringFormat("BUY submit: ask=%s target=%s sl=%s tp=%s mode=%s",
                                 DoubleToString(ask, _Digits),
                                 DoubleToString(targetBreakoutPrice, _Digits),
                                 DoubleToString(sl, _Digits),
                                 DoubleToString(tp, _Digits),
                                 (usedATR ? "ATR" : "Fixed")));

            if(trade.Buy(InpLots, _Symbol, ask, sl, tp, "Structure Break Buy"))
            {
               Print("BUY opened: ", DoubleToString(ask, _Digits), " SL=", DoubleToString(sl, _Digits),
                     " TP=", DoubleToString(tp, _Digits), " mode=", (usedATR ? "ATR" : "Fixed"));
               ResetState();
            }
            else
            {
               HandleOrderFailure("BUY");
            }
         }
         else
         {
            LogInfo(StringFormat("BUY waiting breakout: ask=%s <= target=%s",
                                 DoubleToString(ask, _Digits),
                                 DoubleToString(targetBreakoutPrice, _Digits)));
         }
         return true;
      }

      case STATE_WAIT_SELL_BREAK:
      {
         if(!allowSellTrend)
         {
            ResetState("trend filter no longer bearish.");
            return true;
         }

         if(IsSignalTimedOut())
         {
            ResetState("sell confirmation timeout.");
            return true;
         }

         if(ask >= upper)
         {
            double newSwingLow = GetRecentSwingLow();
            if(IsValidPrice(newSwingLow) && newSwingLow > targetBreakoutPrice)
            {
               targetBreakoutPrice = newSwingLow;
               LogInfo("SELL level updated: " + DoubleToString(targetBreakoutPrice, _Digits));
            }
         }

         if(bid < targetBreakoutPrice)
         {
            if(nextSubmitAllowedAt > 0 && TimeCurrent() < nextSubmitAllowedAt)
            {
               LogInfo(StringFormat("SELL cooldown: wait %d sec before retry.", (int)(nextSubmitAllowedAt - TimeCurrent())));
               return true;
            }

            if(IsLossCooldownBlocked(ORDER_TYPE_SELL, "Structure Break Sell"))
               return true;

            double sl = 0.0;
            bool usedATR = false;
            if(!BuildStopLossPrice(ORDER_TYPE_SELL, bid, currentGMT, sl, usedATR))
            {
               LogInfo("SELL blocked: ATR unavailable in EU/US session.");
               return true;
            }

            double tp = BuildTakeProfitPrice(ORDER_TYPE_SELL, bid);
            LogInfo(StringFormat("SELL submit: bid=%s target=%s sl=%s tp=%s mode=%s",
                                 DoubleToString(bid, _Digits),
                                 DoubleToString(targetBreakoutPrice, _Digits),
                                 DoubleToString(sl, _Digits),
                                 DoubleToString(tp, _Digits),
                                 (usedATR ? "ATR" : "Fixed")));

            if(trade.Sell(InpLots, _Symbol, bid, sl, tp, "Structure Break Sell"))
            {
               Print("SELL opened: ", DoubleToString(bid, _Digits), " SL=", DoubleToString(sl, _Digits),
                     " TP=", DoubleToString(tp, _Digits), " mode=", (usedATR ? "ATR" : "Fixed"));
               ResetState();
            }
            else
            {
               HandleOrderFailure("SELL");
            }
         }
         else
         {
            LogInfo(StringFormat("SELL waiting breakout: bid=%s >= target=%s",
                                 DoubleToString(bid, _Digits),
                                 DoubleToString(targetBreakoutPrice, _Digits)));
         }
         return true;
      }
   }

   return false;
}

bool ProcessTickReboundReentry(const int currentGMT,
                               const double ask,
                               const double bid,
                               const double trendMA,
                               const bool allowBuyTrend,
                               const bool allowSellTrend)
{
   if(!InpEnableTickReboundReentry)
      return false;

   if(InpTickReboundPoints <= 0)
      return false;

   MqlRates liveBar;
   if(!ReadBarByShift(0, liveBar))
   {
      LogInfo("Tick reentry skipped: CopyRates failed for live bar.");
      return false;
   }

   double upperLive = 0.0;
   double lowerLive = 0.0;
   if(!ReadBandsByShift(0, upperLive, lowerLive))
   {
      LogInfo("Tick reentry skipped: CopyBuffer failed for live Bollinger Bands.");
      return false;
   }

   double reboundDistance = InpTickReboundPoints * _Point;

   double bandDistanceRequired = InpBandDistancePoints * _Point;

   bool buyPierce = (liveBar.low < lowerLive);
   double buyAwayDistance = (lowerLive - liveBar.low) / _Point;
   bool buyAwayOK = (!InpEnableBandDistanceFilter || (lowerLive - liveBar.low) >= bandDistanceRequired);
   double buyBouncePoints = (ask - liveBar.low) / _Point;
   bool buyBounce = ((ask - liveBar.low) >= reboundDistance);
   bool buyAlreadyTried = (liveBar.time == lastTickBuyAttemptBarTime);
   bool buyReady = (InpEnableTickReboundBuy &&
                    buyPierce &&
                    buyAwayOK &&
                    buyBounce &&
                    allowBuyTrend &&
                    !buyAlreadyTried);

   bool sellPierce = (liveBar.high > upperLive);
   double sellAwayDistance = (liveBar.high - upperLive) / _Point;
   bool sellAwayOK = (!InpEnableBandDistanceFilter || (liveBar.high - upperLive) >= bandDistanceRequired);
   double sellPullbackPoints = (liveBar.high - bid) / _Point;
   bool sellPullback = ((liveBar.high - bid) >= reboundDistance);
   bool sellAlreadyTried = (liveBar.time == lastTickSellAttemptBarTime);
   bool sellReady = (InpEnableTickReboundSell &&
                     sellPierce &&
                     sellAwayOK &&
                     sellPullback &&
                     allowSellTrend &&
                     !sellAlreadyTried);

   if(buyReady && sellReady)
   {
      LogInfo(StringFormat("Tick reentry skipped: BUY/SELL both matched (low=%s high=%s ask=%s bid=%s lower=%s upper=%s).",
                           DoubleToString(liveBar.low, _Digits),
                           DoubleToString(liveBar.high, _Digits),
                           DoubleToString(ask, _Digits),
                           DoubleToString(bid, _Digits),
                           DoubleToString(lowerLive, _Digits),
                           DoubleToString(upperLive, _Digits)));
      return false;
   }

   if(InpDiagTickReboundLog)
   {
      if(buyPierce && !buyReady && liveBar.time != lastTickBuyDiagBarTime)
      {
         string buyReasons = "";
         if(!InpEnableTickReboundBuy)
            AppendFailReason(buyReasons, "buy_switch_off");
         if(!buyAwayOK)
            AppendFailReason(buyReasons, StringFormat("band_dist_short(%.1f<%dpt)", buyAwayDistance, InpBandDistancePoints));
         if(!buyBounce)
            AppendFailReason(buyReasons, StringFormat("bounce_short(%.1f<%dpt)", buyBouncePoints, InpTickReboundPoints));
         if(!allowBuyTrend)
            AppendFailReason(buyReasons, StringFormat("trend_block(bid=%s<=ma=%s)",
                             DoubleToString(bid, _Digits),
                             DoubleToString(trendMA, _Digits)));
         if(buyAlreadyTried)
            AppendFailReason(buyReasons, "already_tried_this_bar");
         if(buyReasons == "")
            buyReasons = "unknown";

         Print(StringFormat("Tick BUY skipped after lower touch: low=%s lower=%s ask=%s bounce=%.1f/%dpt allowBuyTrend=%s reason=%s",
                            DoubleToString(liveBar.low, _Digits),
                            DoubleToString(lowerLive, _Digits),
                            DoubleToString(ask, _Digits),
                            buyBouncePoints,
                            InpTickReboundPoints,
                            BoolToText(allowBuyTrend),
                            buyReasons));
         lastTickBuyDiagBarTime = liveBar.time;
      }

      if(sellPierce && !sellReady && liveBar.time != lastTickSellDiagBarTime)
      {
         string sellReasons = "";
         if(!InpEnableTickReboundSell)
            AppendFailReason(sellReasons, "sell_switch_off");
         if(!sellAwayOK)
            AppendFailReason(sellReasons, StringFormat("band_dist_short(%.1f<%dpt)", sellAwayDistance, InpBandDistancePoints));
         if(!sellPullback)
            AppendFailReason(sellReasons, StringFormat("pullback_short(%.1f<%dpt)", sellPullbackPoints, InpTickReboundPoints));
         if(!allowSellTrend)
            AppendFailReason(sellReasons, StringFormat("trend_block(ask=%s>=ma=%s)",
                             DoubleToString(ask, _Digits),
                             DoubleToString(trendMA, _Digits)));
         if(sellAlreadyTried)
            AppendFailReason(sellReasons, "already_tried_this_bar");
         if(sellReasons == "")
            sellReasons = "unknown";

         Print(StringFormat("Tick SELL skipped after upper touch: high=%s upper=%s bid=%s pullback=%.1f/%dpt allowSellTrend=%s reason=%s",
                            DoubleToString(liveBar.high, _Digits),
                            DoubleToString(upperLive, _Digits),
                            DoubleToString(bid, _Digits),
                            sellPullbackPoints,
                            InpTickReboundPoints,
                            BoolToText(allowSellTrend),
                            sellReasons));
         lastTickSellDiagBarTime = liveBar.time;
      }
   }

   if(buyReady)
   {
      lastTickBuyAttemptBarTime = liveBar.time;
      LogInfo(StringFormat("Tick BUY trigger: low=%s ask=%s rebound=%dpt lower=%s awayDist=%.1fpt",
                           DoubleToString(liveBar.low, _Digits),
                           DoubleToString(ask, _Digits),
                           InpTickReboundPoints,
                           DoubleToString(lowerLive, _Digits),
                           buyAwayDistance));
      return TryOpenReentryOrder(ORDER_TYPE_BUY, ask, currentGMT);
   }

   if(sellReady)
   {
      lastTickSellAttemptBarTime = liveBar.time;
      LogInfo(StringFormat("Tick SELL trigger: high=%s bid=%s rebound=%dpt upper=%s awayDist=%.1fpt",
                           DoubleToString(liveBar.high, _Digits),
                           DoubleToString(bid, _Digits),
                           InpTickReboundPoints,
                           DoubleToString(upperLive, _Digits),
                           sellAwayDistance));
      return TryOpenReentryOrder(ORDER_TYPE_SELL, bid, currentGMT);
   }

   return false;
}

bool ProcessM1FastBreakReentry(const int currentGMT,
                               const double ask,
                               const double bid,
                               const double trendMA,
                               const bool allowBuyTrend,
                               const bool allowSellTrend)
{
   datetime liveBarTimeM1 = iTime(_Symbol, PERIOD_M1, 0);

   if(!InpEnableM1FastBreakReentry)
   {
      if(fastReentryState != FAST_REENTRY_IDLE)
         ResetFastReentryState("M1 fast mode disabled.");
      return false;
   }

   if(fastReentryState == FAST_REENTRY_IDLE)
   {
      double upper = 0.0;
      double lower = 0.0;
      if(!ReadBands(upper, lower))
      {
         LogInfo("M1 fast idle skipped: CopyBuffer failed for Bollinger Bands.");
         return false;
      }

      bool touchedLowerBand = (bid <= lower);
      bool touchedUpperBand = (ask >= upper);
      double buyBandDist = (lower - bid) / _Point;
      double sellBandDist = (ask - upper) / _Point;
      double bandDistReq = InpBandDistancePoints * _Point;
      bool buyDistOK = (!InpEnableBandDistanceFilter || (lower - bid) >= bandDistReq);
      bool sellDistOK = (!InpEnableBandDistanceFilter || (ask - upper) >= bandDistReq);
      datetime sourceBarTime = iTime(_Symbol, _Period, 0);

      if(touchedLowerBand && touchedUpperBand)
      {
         if(InpDiagTickReboundLog && liveBarTimeM1 > 0 && liveBarTimeM1 != lastFastIdleDiagBarTime)
         {
            LogInfo(StringFormat("M1 fast arm skipped: both bands touched (bid=%s ask=%s lower=%s upper=%s).",
                                 DoubleToString(bid, _Digits),
                                 DoubleToString(ask, _Digits),
                                 DoubleToString(lower, _Digits),
                                 DoubleToString(upper, _Digits)));
            lastFastIdleDiagBarTime = liveBarTimeM1;
         }
         return false;
      }

      if(touchedLowerBand)
      {
         datetime buyCooldownCloseTime = 0;
         int buyCooldownRemainingSec = 0;
         ulong buyCooldownDealTicket = 0;
         double buyCooldownNetProfit = 0.0;
         if(IsM1FastCooldownActive(ORDER_TYPE_BUY,
                                   buyCooldownCloseTime,
                                   buyCooldownRemainingSec,
                                   buyCooldownDealTicket,
                                   buyCooldownNetProfit))
         {
            if(InpDiagTickReboundLog && liveBarTimeM1 > 0 && liveBarTimeM1 != lastFastBuyCooldownDiagBarTime)
            {
               LogInfo(StringFormat("M1 fast BUY cooldown active: lower touch ignored. remain=%dsec lastSLDeal=%s close=%s net=%.2f",
                                    buyCooldownRemainingSec,
                                    (string)buyCooldownDealTicket,
                                    TimeToString(buyCooldownCloseTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS),
                                    buyCooldownNetProfit));
               lastFastBuyCooldownDiagBarTime = liveBarTimeM1;
            }
            return false;
         }

         if(!InpEnableTickReboundBuy || !allowBuyTrend || !buyDistOK)
         {
            if(InpDiagTickReboundLog && liveBarTimeM1 > 0 && liveBarTimeM1 != lastFastConfigDiagBarTime)
            {
               string buyArmReasons = "";
               if(!InpEnableTickReboundBuy)
                  AppendFailReason(buyArmReasons, "buy_switch_off");
               if(!buyDistOK)
                  AppendFailReason(buyArmReasons, StringFormat("band_dist_short(%.1f<%dpt)", buyBandDist, InpBandDistancePoints));
               if(!allowBuyTrend)
                  AppendFailReason(buyArmReasons, StringFormat("trend_block(bid=%s<=ma=%s)",
                                   DoubleToString(bid, _Digits),
                                   DoubleToString(trendMA, _Digits)));
               if(buyArmReasons == "")
                  buyArmReasons = "unknown";

               LogInfo(StringFormat("M1 fast BUY not armed after lower touch: bid=%s lower=%s bandDist=%.1fpt reason=%s",
                                    DoubleToString(bid, _Digits),
                                    DoubleToString(lower, _Digits),
                                    buyBandDist,
                                    buyArmReasons));
               lastFastConfigDiagBarTime = liveBarTimeM1;
            }
            return false;
         }

         ArmFastReentryState(FAST_WAIT_BUY_BREAK,
                             sourceBarTime,
                             StringFormat("M1 fast BUY armed: lower band touched bid=%s lower=%s bandDist=%.1fpt, waiting Ask > previous M1 high.",
                                          DoubleToString(bid, _Digits),
                                          DoubleToString(lower, _Digits),
                                          buyBandDist));
      }
      else if(touchedUpperBand)
      {
         datetime sellCooldownCloseTime = 0;
         int sellCooldownRemainingSec = 0;
         ulong sellCooldownDealTicket = 0;
         double sellCooldownNetProfit = 0.0;
         if(IsM1FastCooldownActive(ORDER_TYPE_SELL,
                                   sellCooldownCloseTime,
                                   sellCooldownRemainingSec,
                                   sellCooldownDealTicket,
                                   sellCooldownNetProfit))
         {
            if(InpDiagTickReboundLog && liveBarTimeM1 > 0 && liveBarTimeM1 != lastFastSellCooldownDiagBarTime)
            {
               LogInfo(StringFormat("M1 fast SELL cooldown active: upper touch ignored. remain=%dsec lastSLDeal=%s close=%s net=%.2f",
                                    sellCooldownRemainingSec,
                                    (string)sellCooldownDealTicket,
                                    TimeToString(sellCooldownCloseTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS),
                                    sellCooldownNetProfit));
               lastFastSellCooldownDiagBarTime = liveBarTimeM1;
            }
            return false;
         }

         if(!InpEnableTickReboundSell || !allowSellTrend || !sellDistOK)
         {
            if(InpDiagTickReboundLog && liveBarTimeM1 > 0 && liveBarTimeM1 != lastFastConfigDiagBarTime)
            {
               string sellArmReasons = "";
               if(!InpEnableTickReboundSell)
                  AppendFailReason(sellArmReasons, "sell_switch_off");
               if(!sellDistOK)
                  AppendFailReason(sellArmReasons, StringFormat("band_dist_short(%.1f<%dpt)", sellBandDist, InpBandDistancePoints));
               if(!allowSellTrend)
                  AppendFailReason(sellArmReasons, StringFormat("trend_block(ask=%s>=ma=%s)",
                                   DoubleToString(ask, _Digits),
                                   DoubleToString(trendMA, _Digits)));
               if(sellArmReasons == "")
                  sellArmReasons = "unknown";

               LogInfo(StringFormat("M1 fast SELL not armed after upper touch: ask=%s upper=%s bandDist=%.1fpt reason=%s",
                                    DoubleToString(ask, _Digits),
                                    DoubleToString(upper, _Digits),
                                    sellBandDist,
                                    sellArmReasons));
               lastFastConfigDiagBarTime = liveBarTimeM1;
            }
            return false;
         }

         ArmFastReentryState(FAST_WAIT_SELL_BREAK,
                             sourceBarTime,
                             StringFormat("M1 fast SELL armed: upper band touched ask=%s upper=%s bandDist=%.1fpt, waiting Bid < previous M1 low.",
                                          DoubleToString(ask, _Digits),
                                          DoubleToString(upper, _Digits),
                                          sellBandDist));
      }
      else
      {
         if(InpDiagTickReboundLog && liveBarTimeM1 > 0 && liveBarTimeM1 != lastFastIdleDiagBarTime)
         {
            LogInfo("M1 fast idle: waiting Bollinger touch to arm.");
            lastFastIdleDiagBarTime = liveBarTimeM1;
         }
         return false;
      }

      if(liveBarTimeM1 > 0)
         lastFastIdleDiagBarTime = liveBarTimeM1;
   }

   if(IsFastSignalTimedOut())
   {
      ResetFastReentryState("fast signal timeout.");
      return false;
   }

   MqlRates liveBarM1;
   MqlRates signalBarM1;
   if(!ReadBarByShiftOnTf(PERIOD_M1, 0, liveBarM1) || !ReadBarByShiftOnTf(PERIOD_M1, 1, signalBarM1))
   {
      LogInfo("M1 fast reentry skipped: CopyRates failed for M1 bars.");
      return false;
   }

   bool waitBuy = (fastReentryState == FAST_WAIT_BUY_BREAK);
   bool waitSell = (fastReentryState == FAST_WAIT_SELL_BREAK);

   datetime buyCooldownCloseTime = 0;
   int buyCooldownRemainingSec = 0;
   ulong buyCooldownDealTicket = 0;
   double buyCooldownNetProfit = 0.0;
   bool buyCooldownActive = IsM1FastCooldownActive(ORDER_TYPE_BUY,
                                                   buyCooldownCloseTime,
                                                   buyCooldownRemainingSec,
                                                   buyCooldownDealTicket,
                                                   buyCooldownNetProfit);

   datetime sellCooldownCloseTime = 0;
   int sellCooldownRemainingSec = 0;
   ulong sellCooldownDealTicket = 0;
   double sellCooldownNetProfit = 0.0;
   bool sellCooldownActive = IsM1FastCooldownActive(ORDER_TYPE_SELL,
                                                    sellCooldownCloseTime,
                                                    sellCooldownRemainingSec,
                                                    sellCooldownDealTicket,
                                                    sellCooldownNetProfit);

   if(waitBuy && buyCooldownActive)
   {
      ResetFastReentryState(StringFormat("BUY cooldown active remain=%dsec lastSLDeal=%s",
                                         buyCooldownRemainingSec,
                                         (string)buyCooldownDealTicket));
      return false;
   }

   if(waitSell && sellCooldownActive)
   {
      ResetFastReentryState(StringFormat("SELL cooldown active remain=%dsec lastSLDeal=%s",
                                         sellCooldownRemainingSec,
                                         (string)sellCooldownDealTicket));
      return false;
   }

   bool buyTrigger = (ask > signalBarM1.high);
   bool sellTrigger = (bid < signalBarM1.low);
   bool buyAlreadyTried = (liveBarM1.time == lastFastBuyAttemptBarTime);
   bool sellAlreadyTried = (liveBarM1.time == lastFastSellAttemptBarTime);

   bool buyReady = (waitBuy &&
                    InpEnableTickReboundBuy &&
                    buyTrigger &&
                    allowBuyTrend &&
                    !buyAlreadyTried);

   bool sellReady = (waitSell &&
                     InpEnableTickReboundSell &&
                     sellTrigger &&
                     allowSellTrend &&
                     !sellAlreadyTried);

   if(InpDiagTickReboundLog)
   {
      if(waitBuy && !buyReady && liveBarM1.time != lastFastBuyDiagBarTime)
      {
         string buyReasons = "";
         if(!InpEnableTickReboundBuy)
            AppendFailReason(buyReasons, "buy_switch_off");
         if(!buyTrigger)
            AppendFailReason(buyReasons, StringFormat("no_break(ask=%s<=m1High=%s)",
                             DoubleToString(ask, _Digits),
                             DoubleToString(signalBarM1.high, _Digits)));
         if(!allowBuyTrend)
            AppendFailReason(buyReasons, StringFormat("trend_block(bid=%s<=ma=%s)",
                             DoubleToString(bid, _Digits),
                             DoubleToString(trendMA, _Digits)));
         if(buyAlreadyTried)
            AppendFailReason(buyReasons, "already_tried_this_m1_bar");
         if(buyReasons == "")
            buyReasons = "unknown";

         Print(StringFormat("M1 fast BUY waiting: state=%s sourceBar=%s m1(O=%s H=%s L=%s C=%s) ask=%s need>%s allowBuyTrend=%s reason=%s",
                            FastReentryStateToText(fastReentryState),
                            (fastSignalBarTime > 0 ? TimeToString(fastSignalBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0"),
                            DoubleToString(signalBarM1.open, _Digits),
                            DoubleToString(signalBarM1.high, _Digits),
                            DoubleToString(signalBarM1.low, _Digits),
                            DoubleToString(signalBarM1.close, _Digits),
                            DoubleToString(ask, _Digits),
                            DoubleToString(signalBarM1.high, _Digits),
                            BoolToText(allowBuyTrend),
                            buyReasons));
         lastFastBuyDiagBarTime = liveBarM1.time;
      }

      if(waitSell && !sellReady && liveBarM1.time != lastFastSellDiagBarTime)
      {
         string sellReasons = "";
         if(!InpEnableTickReboundSell)
            AppendFailReason(sellReasons, "sell_switch_off");
         if(!sellTrigger)
            AppendFailReason(sellReasons, StringFormat("no_break(bid=%s>=m1Low=%s)",
                             DoubleToString(bid, _Digits),
                             DoubleToString(signalBarM1.low, _Digits)));
         if(!allowSellTrend)
            AppendFailReason(sellReasons, StringFormat("trend_block(ask=%s>=ma=%s)",
                             DoubleToString(ask, _Digits),
                             DoubleToString(trendMA, _Digits)));
         if(sellAlreadyTried)
            AppendFailReason(sellReasons, "already_tried_this_m1_bar");
         if(sellReasons == "")
            sellReasons = "unknown";

         Print(StringFormat("M1 fast SELL waiting: state=%s sourceBar=%s m1(O=%s H=%s L=%s C=%s) bid=%s need<%s allowSellTrend=%s reason=%s",
                            FastReentryStateToText(fastReentryState),
                            (fastSignalBarTime > 0 ? TimeToString(fastSignalBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0"),
                            DoubleToString(signalBarM1.open, _Digits),
                            DoubleToString(signalBarM1.high, _Digits),
                            DoubleToString(signalBarM1.low, _Digits),
                            DoubleToString(signalBarM1.close, _Digits),
                            DoubleToString(bid, _Digits),
                            DoubleToString(signalBarM1.low, _Digits),
                            BoolToText(allowSellTrend),
                            sellReasons));
         lastFastSellDiagBarTime = liveBarM1.time;
      }
   }

   if(buyReady)
   {
      double sl = 0.0;
      if(!BuildM1FastBreakStopLossPrice(ORDER_TYPE_BUY, ask, signalBarM1, sl))
      {
         LogInfo(StringFormat("M1 fast BUY blocked: failed to build structure SL. ask=%s m1Low=%s buffer=%d",
                              DoubleToString(ask, _Digits),
                              DoubleToString(signalBarM1.low, _Digits),
                              InpM1FastBreakSLBufferPoints));
         return false;
      }

      lastFastBuyAttemptBarTime = liveBarM1.time;
      LogInfo(StringFormat("M1 fast BUY trigger: state=%s sourceBar=%s m1High=%s m1Low=%s ask=%s sl=%s",
                           FastReentryStateToText(fastReentryState),
                           (fastSignalBarTime > 0 ? TimeToString(fastSignalBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0"),
                           DoubleToString(signalBarM1.high, _Digits),
                           DoubleToString(signalBarM1.low, _Digits),
                           DoubleToString(ask, _Digits),
                           DoubleToString(sl, _Digits)));
      if(TryOpenReentryOrderEx(ORDER_TYPE_BUY, ask, currentGMT, true, sl, "BB Fast M1 Buy", "M1Struct"))
      {
         ResetFastReentryState();
         return true;
      }
      LogInfo(StringFormat("M1 fast BUY order not opened: retcode=%u msg=%s state=%s",
                           trade.ResultRetcode(),
                           trade.ResultRetcodeDescription(),
                           FastReentryStateToText(fastReentryState)));
      return false;
   }

   if(sellReady)
   {
      double sl = 0.0;
      if(!BuildM1FastBreakStopLossPrice(ORDER_TYPE_SELL, bid, signalBarM1, sl))
      {
         LogInfo(StringFormat("M1 fast SELL blocked: failed to build structure SL. bid=%s m1High=%s buffer=%d",
                              DoubleToString(bid, _Digits),
                              DoubleToString(signalBarM1.high, _Digits),
                              InpM1FastBreakSLBufferPoints));
         return false;
      }

      lastFastSellAttemptBarTime = liveBarM1.time;
      LogInfo(StringFormat("M1 fast SELL trigger: state=%s sourceBar=%s m1High=%s m1Low=%s bid=%s sl=%s",
                           FastReentryStateToText(fastReentryState),
                           (fastSignalBarTime > 0 ? TimeToString(fastSignalBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0"),
                           DoubleToString(signalBarM1.high, _Digits),
                           DoubleToString(signalBarM1.low, _Digits),
                           DoubleToString(bid, _Digits),
                           DoubleToString(sl, _Digits)));
      if(TryOpenReentryOrderEx(ORDER_TYPE_SELL, bid, currentGMT, true, sl, "BB Fast M1 Sell", "M1Struct"))
      {
         ResetFastReentryState();
         return true;
      }
      LogInfo(StringFormat("M1 fast SELL order not opened: retcode=%u msg=%s state=%s",
                           trade.ResultRetcode(),
                           trade.ResultRetcodeDescription(),
                           FastReentryStateToText(fastReentryState)));
      return false;
   }

   return false;
}

void ProcessReentrySignals(const int currentGMT,
                           const double ask,
                           const double bid,
                           const bool allowBuyTrend,
                           const bool allowSellTrend)
{
   if(!InpEnableBandReentry)
      return;

   datetime closedBarTime = iTime(_Symbol, _Period, 1);
   if(closedBarTime <= 0)
   {
      LogInfo("Signal skipped: failed to read closed bar time.");
      return;
   }

   // 只在新收盘K线时判定一次，避免同一根K线重复触发
   if(closedBarTime == lastSignalBarTime)
      return;

   MqlRates signalBar1;
   if(!ReadBarByShift(1, signalBar1))
   {
      LogInfo("Signal skipped: CopyRates failed for closed bar.");
      return;
   }

   MqlRates signalBar2;
   bool hasPrevBar = ReadBarByShift(2, signalBar2);

   double upperClosed1 = 0.0;
   double lowerClosed1 = 0.0;
   if(!ReadBandsByShift(1, upperClosed1, lowerClosed1))
   {
      LogInfo("Signal skipped: CopyBuffer failed for closed Bollinger Bands.");
      return;
   }

   double upperClosed2 = 0.0;
   double lowerClosed2 = 0.0;
   bool hasPrevBands = ReadBandsByShift(2, upperClosed2, lowerClosed2);

   bool buyPierceBar1 = (signalBar1.low < lowerClosed1);
   bool buyPierceBar2 = (hasPrevBar && hasPrevBands && signalBar2.low < lowerClosed2);
   bool buyPierce = (buyPierceBar1 || buyPierceBar2);
   bool buyReentry = (signalBar1.close > lowerClosed1);
   bool buyColorOK = (!InpRequireCandleColor || signalBar1.close > signalBar1.open);
   bool buySignal = (buyPierce && buyReentry && buyColorOK);

   bool sellPierceBar1 = (signalBar1.high > upperClosed1);
   bool sellPierceBar2 = (hasPrevBar && hasPrevBands && signalBar2.high > upperClosed2);
   bool sellPierce = (sellPierceBar1 || sellPierceBar2);
   bool sellReentry = (signalBar1.close < upperClosed1);
   bool sellColorOK = (!InpRequireCandleColor || signalBar1.close < signalBar1.open);
   bool sellSignal = (sellPierce && sellReentry && sellColorOK);

   if(InpDiagReentryLog)
   {
      string buyFail = "";
      if(!buyPierce)
         AppendFailReason(buyFail, "no_pierce");
      if(!buyReentry)
         AppendFailReason(buyFail, "no_reentry");
      if(!buyColorOK)
         AppendFailReason(buyFail, "color_fail");
      if(!allowBuyTrend)
         AppendFailReason(buyFail, "trend_block");
      if(buyFail == "")
         buyFail = "none";

      string sellFail = "";
      if(!sellPierce)
         AppendFailReason(sellFail, "no_pierce");
      if(!sellReentry)
         AppendFailReason(sellFail, "no_reentry");
      if(!sellColorOK)
         AppendFailReason(sellFail, "color_fail");
      if(!allowSellTrend)
         AppendFailReason(sellFail, "trend_block");
      if(sellFail == "")
         sellFail = "none";

      LogInfo(StringFormat(
         "Reentry summary: C1=%.3f BUY(sig=%s p1=%s p2=%s fail=%s) SELL(sig=%s p1=%s p2=%s fail=%s)",
         signalBar1.close,
         BoolToText(buySignal), BoolToText(buyPierceBar1), BoolToText(buyPierceBar2), buyFail,
         BoolToText(sellSignal), BoolToText(sellPierceBar1), BoolToText(sellPierceBar2), sellFail
      ));

      if(InpDiagReentryDetailLog)
      {
         LogInfo(StringFormat(
            "Reentry detail: bar1(O=%.3f H=%.3f L=%.3f C=%.3f) bar2(H=%.3f L=%.3f has=%s/%s) "
            "bands1(U=%.3f L=%.3f) bands2(U=%.3f L=%.3f) "
            "BUY[p1=%s p2=%s re=%s color=%s sig=%s trend=%s] "
            "SELL[p1=%s p2=%s re=%s color=%s sig=%s trend=%s]",
            signalBar1.open, signalBar1.high, signalBar1.low, signalBar1.close,
            signalBar2.high, signalBar2.low, BoolToText(hasPrevBar), BoolToText(hasPrevBands),
            upperClosed1, lowerClosed1, upperClosed2, lowerClosed2,
            BoolToText(buyPierceBar1), BoolToText(buyPierceBar2), BoolToText(buyReentry), BoolToText(buyColorOK), BoolToText(buySignal), BoolToText(allowBuyTrend),
            BoolToText(sellPierceBar1), BoolToText(sellPierceBar2), BoolToText(sellReentry), BoolToText(sellColorOK), BoolToText(sellSignal), BoolToText(allowSellTrend)
         ));
      }
   }

   lastSignalBarTime = closedBarTime;

   if(buySignal && sellSignal)
   {
      LogInfo("Signal skipped: both BUY/SELL reentry conditions matched on same bar.");
      return;
   }

   if(buySignal)
   {
      if(!allowBuyTrend)
      {
         LogInfo("BUY signal ignored: trend filter blocked.");
         return;
      }

      TryOpenReentryOrder(ORDER_TYPE_BUY, ask, currentGMT);
      return;
   }

   if(sellSignal)
   {
      if(!allowSellTrend)
      {
         LogInfo("SELL signal ignored: trend filter blocked.");
         return;
      }

      TryOpenReentryOrder(ORDER_TYPE_SELL, bid, currentGMT);
      return;
   }

   LogInfo(StringFormat("No reentry signal: barClose=%s upper=%s lower=%s",
                        DoubleToString(signalBar1.close, _Digits),
                        DoubleToString(upperClosed1, _Digits),
                        DoubleToString(lowerClosed1, _Digits)));
}

int OnInit()
{
   // 初始化指标句柄
   hBands = iBands(_Symbol, _Period, InpBandsPeriod, InpBandsShift, InpBandsDeviation, PRICE_CLOSE);
   hFractals = iFractals(_Symbol, InpFractalTimeframe);
   if(InpUseTrendFilter)
      hTrendMA = iMA(_Symbol, InpTrendMATimeframe, InpTrendMAPeriod, 0, InpTrendMAMethod, InpTrendMAPrice);
   else
      hTrendMA = INVALID_HANDLE;
   hATR = iATR(_Symbol, InpATRTimeframe, InpATRPeriod);

   if(hBands == INVALID_HANDLE || hFractals == INVALID_HANDLE || hATR == INVALID_HANDLE)
   {
      Print("Failed to initialize indicators.");
      return INIT_FAILED;
   }
   if(InpUseTrendFilter && hTrendMA == INVALID_HANDLE)
   {
      Print("Failed to initialize H1 trend MA indicator.");
      return INIT_FAILED;
   }

   // 设置为时间序列：索引0代表最新K线
   ArraySetAsSeries(upperBuff, true);
   ArraySetAsSeries(lowerBuff, true);
   ArraySetAsSeries(fractalUpBuff, true);
   ArraySetAsSeries(fractalDownBuff, true);
   ArraySetAsSeries(trendMABuff, true);
   ArraySetAsSeries(atrBuff, true);

   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpSlippagePoints);
   trade.SetTypeFilling(ORDER_FILLING_IOC);
   lastKnownPositionCount = CountEAOpenPositions();

   if(InpEnableStructureBreakout && !InpUseClosedBarBands)
      Print("Note: Bands use current bar ticks. Backtest with 'Every tick based on real ticks'.");
   if(!InpEnableStructureBreakout && !InpEnableBandReentry && !InpEnableTickReboundReentry && !InpEnableM1FastBreakReentry)
      Print("Warning: all entry modes are disabled, EA will not open any order.");

   Print("GoldScalper_Structure_TrendATR initialized.");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(hBands != INVALID_HANDLE)
      IndicatorRelease(hBands);
   if(hFractals != INVALID_HANDLE)
      IndicatorRelease(hFractals);
   if(hTrendMA != INVALID_HANDLE)
      IndicatorRelease(hTrendMA);
   if(hATR != INVALID_HANDLE)
      IndicatorRelease(hATR);

   Print("GoldScalper_Structure_TrendATR deinitialized. reason=", reason);
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD)
      return;

   if(trans.deal > 0 && HistoryDealSelect(trans.deal))
   {
      if(HistoryDealGetString(trans.deal, DEAL_SYMBOL) == _Symbol &&
         (long)HistoryDealGetInteger(trans.deal, DEAL_MAGIC) == InpMagicNumber)
      {
         ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
         if(entryType == DEAL_ENTRY_IN)
         {
            long posId = (long)HistoryDealGetInteger(trans.deal, DEAL_POSITION_ID);
            double dealPrice = HistoryDealGetDouble(trans.deal, DEAL_PRICE);
            double dealSL = HistoryDealGetDouble(trans.deal, DEAL_SL);
            ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(trans.deal, DEAL_TYPE);
            int dir = (dealType == DEAL_TYPE_BUY ? 1 : (dealType == DEAL_TYPE_SELL ? -1 : 0));
            RegisterPosProtectOnEntry(posId, dealPrice, dealSL, dir);
         }
      }
   }

   if(!InpLogTradeLifecycle)
      return;

   LogTradeLifecycleByDeal(trans.deal);
}

void OnTick()
{
   int currentGMT = 0;
   bool allowTime = IsTradingTime(currentGMT);
   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   bool allowSpread = (spread <= InpMaxSpreadPoints);
   int positionCount = CountEAOpenPositions();
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   // 刚平仓时跳过“旧信号”复用：只允许后续重新触发后的新信号再次开仓
   bool justBecameFlat = (lastKnownPositionCount > 0 && positionCount == 0);
   if(justBecameFlat)
   {
      datetime liveBarTime = iTime(_Symbol, _Period, 0);
      datetime liveBarTimeM1 = iTime(_Symbol, PERIOD_M1, 0);
      datetime closedBarTime = iTime(_Symbol, _Period, 1);
      if(liveBarTime > 0)
      {
         lastTickBuyAttemptBarTime = liveBarTime;
         lastTickSellAttemptBarTime = liveBarTime;
      }
      if(liveBarTimeM1 > 0)
      {
         lastFastBuyAttemptBarTime = liveBarTimeM1;
         lastFastSellAttemptBarTime = liveBarTimeM1;
      }
      if(closedBarTime > 0)
         lastSignalBarTime = closedBarTime;

      if(fastReentryState != FAST_REENTRY_IDLE)
         ResetFastReentryState("position just closed.");

      LogInfo("Position just closed: stale reentry signals skipped.");
   }
   lastKnownPositionCount = positionCount;

   // 持仓管理独立于开仓过滤，避免浮盈回吐后再被打止损
   ApplyProfitProtection(ask, bid);

   // 单仓模式：已有本EA持仓时，禁止再次开仓
   bool allowPosition = (!InpSinglePositionOnly || positionCount == 0);

   if(!allowTime || !allowSpread || !allowPosition)
   {
      // 仅在阻塞首次出现或阻塞类型变化时打印，避免同一原因在每个tick重复刷屏
      string blockReasonKey = StringFormat("time=%s|spread=%s|position=%s|state=%s",
                                           BoolToText(allowTime),
                                           BoolToText(allowSpread),
                                           BoolToText(allowPosition),
                                           TradeStateToText(currentState));
      if(!wasEntryBlocked || blockReasonKey != lastBlockReasonKey)
      {
         LogInfo(StringFormat("Entry blocked: allowTime=%s gmt=%d spread=%d/%d allowPosition=%s pos=%d state=%s",
                              BoolToText(allowTime), currentGMT, spread, InpMaxSpreadPoints,
                              BoolToText(allowPosition), positionCount, TradeStateToText(currentState)));
         lastBlockReasonKey = blockReasonKey;
      }
      wasEntryBlocked = true;

      if(currentState != STATE_IDLE)
         ResetState("filters blocked during pending signal.");
      if(fastReentryState != FAST_REENTRY_IDLE)
         ResetFastReentryState("filters blocked during fast signal.");
      return;
   }
   else if(wasEntryBlocked)
   {
      wasEntryBlocked = false;
      lastBlockReasonKey = "";
   }

   double trendMA = 0.0;
   bool allowBuyTrend = true;
   bool allowSellTrend = true;
   if(InpUseTrendFilter)
   {
      if(!ReadTrendMA(trendMA))
      {
         LogInfo("CopyBuffer failed for H1 trend MA.");
         return;
      }
      allowBuyTrend = (bid > trendMA);
      allowSellTrend = (ask < trendMA);
   }

   if(!InpEnableStructureBreakout && !InpEnableBandReentry && !InpEnableTickReboundReentry && !InpEnableM1FastBreakReentry)
   {
      LogInfo("Entry blocked: all entry modes are disabled.");
      if(currentState != STATE_IDLE)
         ResetState("all entry modes disabled.");
      if(fastReentryState != FAST_REENTRY_IDLE)
         ResetFastReentryState("all entry modes disabled.");
      return;
   }

   // 若结构突破模式正在等待/处理，则优先执行该状态机
   if(ProcessStructureBreakout(currentGMT, ask, bid, trendMA, allowBuyTrend, allowSellTrend))
      return;

   if(ProcessTickReboundReentry(currentGMT, ask, bid, trendMA, allowBuyTrend, allowSellTrend))
      return;

   if(ProcessM1FastBreakReentry(currentGMT, ask, bid, trendMA, allowBuyTrend, allowSellTrend))
      return;

   ProcessReentrySignals(currentGMT, ask, bid, allowBuyTrend, allowSellTrend);
}
//+------------------------------------------------------------------+
