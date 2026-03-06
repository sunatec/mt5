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

input group "=== Trading Settings ==="
input double   InpLots               = 0.03;   // 下单手数
input int      InpStopLossPoints     = 3000;   // 亚盘时段使用固定止损（点）
input int      InpTakeProfitPoints   = 10000;   // 固定止盈（点），<=0 表示不设 TP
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
input bool     InpEnableTickReboundReentry = true; // 启用当前K线(shift=0)触轨后反弹进场
input bool     InpEnableTickReboundBuy     = true; // 启用下轨触发反弹做多
input bool     InpEnableTickReboundSell    = true; // 启用上轨触发回落做空
input int      InpTickReboundPoints        = 1000;   // 从当根K线极值反弹/回落点数（50点约0.5美元）

input group "=== Indicator Settings ==="
input int      InpBandsPeriod        = 20;     // 布林线周期
input double   InpBandsDeviation     = 2.0;    // 布林线标准差倍数
input int      InpBandsShift         = 0;      // 布林线位移
input bool     InpUseClosedBarBands  = false;  // true=使用已收盘K线布林轨，false=使用当前K线（Tick级）
input bool     InpRequireCandleColor = true;   // true=要求收回K线方向确认（买阳卖阴）
input ENUM_TIMEFRAMES InpFractalTimeframe = PERIOD_M1; // 突破确认的分型周期
input int      InpFractalLookback    = 5;     // 分型回看根数（用于找最近结构高低点）
input int      InpSignalTimeoutBars  = 10;     // 观察信号超时K线数

input group "=== H1 Trend Filter ==="
input bool              InpUseTrendFilter = false;       // 是否启用H1趋势均线过滤
input int               InpTrendMAPeriod = 50;     // H1趋势均线周期（常用50或200）
input ENUM_MA_METHOD    InpTrendMAMethod = MODE_EMA;    // H1均线类型
input ENUM_APPLIED_PRICE InpTrendMAPrice = PRICE_CLOSE; // H1均线价格源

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
input bool              InpEnableProfitProtect      = true;  // 是否启用利润保护移动止损
input int               InpProtectTriggerPoints     = 6000;  // 浮盈达到该点数后触发首次保本
input int               InpProtectBreakevenOffsetPt = 1000;   // 首次触发时止损移动到开仓价 +/- 该点数
input int               InpProtectStepTriggerPoints = 3000;  // 浮盈每增加该点数，执行下一次抬升
input int               InpProtectStepMovePoints    = 1300;  // 每一步止损推进点数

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
double           targetBreakoutPrice = 0.0;        // 当前等待突破的结构位价格
datetime         signalTime          = 0;          // 进入等待状态时刻（用于超时）
int              failedSubmitCount   = 0;          // 当前等待信号下连续下单失败次数
datetime         nextSubmitAllowedAt = 0;          // 下次允许重试下单的时间
datetime         lastSignalBarTime   = 0;          // 最近一次处理过的已收盘信号K线时间
datetime         lastTickBuyAttemptBarTime = 0;    // 当前K线反弹做多最近一次尝试下单K线时间
datetime         lastTickSellAttemptBarTime = 0;   // 当前K线回落做空最近一次尝试下单K线时间
datetime         lastTickBuyDiagBarTime = 0;       // 当前K线反弹做多最近一次打印诊断K线时间
datetime         lastTickSellDiagBarTime = 0;      // 当前K线回落做空最近一次打印诊断K线时间
int              lastKnownPositionCount = 0;       // 上一个tick记录的本EA持仓数（用于识别刚平仓）
bool             wasEntryBlocked = false;          // 上一tick是否处于开仓阻塞状态
string           lastBlockReasonKey = "";          // 上一tick的阻塞原因（用于去重）
long             trackedPosIds[];                  // 追踪中的持仓ID（用于平仓时计算点数）
double           trackedPosEntryPrices[];          // 追踪持仓的开仓价
int              trackedPosDirections[];           // 方向：1=BUY,-1=SELL
double           trackedPosInitSLs[];              // 开仓初始SL
double           trackedPosInitTPs[];              // 开仓初始TP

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

      Print(StringFormat("Trade IN: deal=%s pos=%s type=%s vol=%.2f price=%s sl=%s tp=%s slPts=%.1f tpPts=%.1f rr=%.2f reason=%s",
                         (string)dealTicket,
                         LongToString(positionId),
                         DealTypeToText(dealType),
                         dealVolume,
                         DoubleToString(dealPrice, _Digits),
                         DoubleToString(sl, _Digits),
                         DoubleToString(tp, _Digits),
                         slPoints,
                         tpPoints,
                         rr,
                         DealReasonToText(reason)));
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

      Print(StringFormat("Trade OUT: deal=%s pos=%s entryType=%s closeType=%s vol=%.2f exit=%s entry=%s pnlPts=%.1f net=%.2f reason=%s initSL=%s initTP=%s",
                         (string)dealTicket,
                         LongToString(positionId),
                         DealEntryToText(entryType),
                         DealTypeToText(dealType),
                         dealVolume,
                         DoubleToString(dealPrice, _Digits),
                         DoubleToString(entryPrice, _Digits),
                         pnlPoints,
                         net,
                         DealReasonToText(reason),
                         DoubleToString(initSL, _Digits),
                         DoubleToString(initTP, _Digits)));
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

void ApplyProfitProtection(const double ask, const double bid)
{
   if(!InpEnableProfitProtect || InpProtectTriggerPoints <= 0)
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

      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      double currentTP = PositionGetDouble(POSITION_TP);

      double profitPoints = 0.0;
      if(posType == POSITION_TYPE_BUY)
         profitPoints = (bid - openPrice) / _Point;
      else
         profitPoints = (openPrice - ask) / _Point;

      if(profitPoints < InpProtectTriggerPoints)
         continue;

      int steps = 0;
      if(stepTrigger > 0 && stepMove > 0)
         steps = (int)MathFloor((profitPoints - InpProtectTriggerPoints) / stepTrigger);

      double lockPoints = InpProtectBreakevenOffsetPt + (double)steps * stepMove;
      if(lockPoints < InpProtectBreakevenOffsetPt)
         lockPoints = InpProtectBreakevenOffsetPt;

      double targetSL = 0.0;
      if(posType == POSITION_TYPE_BUY)
         targetSL = openPrice + lockPoints * _Point;
      else
         targetSL = openPrice - lockPoints * _Point;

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
         LogInfo(StringFormat("Profit protect moved: ticket=%s type=%s profit=%.1fpt oldSL=%s newSL=%s",
                              (string)ticket,
                              (posType == POSITION_TYPE_BUY ? "BUY" : "SELL"),
                              profitPoints,
                              DoubleToString(currentSL, _Digits),
                              DoubleToString(targetSL, _Digits)));
      }
      else
      {
         LogInfo(StringFormat("Profit protect failed: ticket=%s ret=%u msg=%s targetSL=%s",
                              (string)ticket,
                              retcode,
                              retMsg,
                              DoubleToString(targetSL, _Digits)));
      }
   }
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

bool ReadBandsByShift(const int shift, double &upper, double &lower)
{
   // iBands: 0=中轨,1=上轨,2=下轨
   if(CopyBuffer(hBands, 1, shift, 1, upperBuff) < 1)
      return false;

   if(CopyBuffer(hBands, 2, shift, 1, lowerBuff) < 1)
      return false;

   upper = upperBuff[0];
   lower = lowerBuff[0];
   return true;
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

bool ReadBarByShift(const int shift, MqlRates &bar)
{
   MqlRates rates[1];
   if(CopyRates(_Symbol, _Period, shift, 1, rates) < 1)
      return false;

   bar = rates[0];
   return true;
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

bool TryOpenReentryOrder(const ENUM_ORDER_TYPE type, const double price, const int currentGMT)
{
   string side = (type == ORDER_TYPE_BUY ? "BUY" : "SELL");

   if(nextSubmitAllowedAt > 0 && TimeCurrent() < nextSubmitAllowedAt)
   {
      LogInfo(StringFormat("%s cooldown: wait %d sec before retry.", side, (int)(nextSubmitAllowedAt - TimeCurrent())));
      return false;
   }

   double sl = 0.0;
   bool usedATR = false;
   if(!BuildStopLossPrice(type, price, currentGMT, sl, usedATR))
   {
      LogInfo(side + " blocked: ATR unavailable in EU/US session.");
      return false;
   }

   double tp = BuildTakeProfitPrice(type, price);
   LogInfo(StringFormat("%s submit(reentry): price=%s sl=%s tp=%s mode=%s",
                        side,
                        DoubleToString(price, _Digits),
                        DoubleToString(sl, _Digits),
                        DoubleToString(tp, _Digits),
                        (usedATR ? "ATR" : "Fixed")));

   bool isOpened = false;
   if(type == ORDER_TYPE_BUY)
      isOpened = trade.Buy(InpLots, _Symbol, price, sl, tp, "BB Reentry Buy");
   else
      isOpened = trade.Sell(InpLots, _Symbol, price, sl, tp, "BB Reentry Sell");

   if(isOpened)
   {
      Print(side, " opened (reentry): ", DoubleToString(price, _Digits),
            " SL=", DoubleToString(sl, _Digits),
            " TP=", DoubleToString(tp, _Digits),
            " mode=", (usedATR ? "ATR" : "Fixed"));
      ResetState();
      return true;
   }

   HandleOrderFailure(side);
   return false;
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

   bool buyPierce = (liveBar.low < lowerLive);
   double buyBouncePoints = (ask - liveBar.low) / _Point;
   bool buyBounce = ((ask - liveBar.low) >= reboundDistance);
   bool buyAlreadyTried = (liveBar.time == lastTickBuyAttemptBarTime);
   bool buyReady = (InpEnableTickReboundBuy &&
                    buyPierce &&
                    buyBounce &&
                    allowBuyTrend &&
                    !buyAlreadyTried);

   bool sellPierce = (liveBar.high > upperLive);
   double sellPullbackPoints = (liveBar.high - bid) / _Point;
   bool sellPullback = ((liveBar.high - bid) >= reboundDistance);
   bool sellAlreadyTried = (liveBar.time == lastTickSellAttemptBarTime);
   bool sellReady = (InpEnableTickReboundSell &&
                     sellPierce &&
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
      LogInfo(StringFormat("Tick BUY trigger: low=%s ask=%s rebound=%dpt lower=%s",
                           DoubleToString(liveBar.low, _Digits),
                           DoubleToString(ask, _Digits),
                           InpTickReboundPoints,
                           DoubleToString(lowerLive, _Digits)));
      return TryOpenReentryOrder(ORDER_TYPE_BUY, ask, currentGMT);
   }

   if(sellReady)
   {
      lastTickSellAttemptBarTime = liveBar.time;
      LogInfo(StringFormat("Tick SELL trigger: high=%s bid=%s rebound=%dpt upper=%s",
                           DoubleToString(liveBar.high, _Digits),
                           DoubleToString(bid, _Digits),
                           InpTickReboundPoints,
                           DoubleToString(upperLive, _Digits)));
      return TryOpenReentryOrder(ORDER_TYPE_SELL, bid, currentGMT);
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
      hTrendMA = iMA(_Symbol, PERIOD_M15, InpTrendMAPeriod, 0, InpTrendMAMethod, InpTrendMAPrice);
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
   if(!InpEnableStructureBreakout && !InpEnableBandReentry && !InpEnableTickReboundReentry)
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
   if(!InpLogTradeLifecycle)
      return;

   if(trans.type != TRADE_TRANSACTION_DEAL_ADD)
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
      datetime closedBarTime = iTime(_Symbol, _Period, 1);
      if(liveBarTime > 0)
      {
         lastTickBuyAttemptBarTime = liveBarTime;
         lastTickSellAttemptBarTime = liveBarTime;
      }
      if(closedBarTime > 0)
         lastSignalBarTime = closedBarTime;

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

   if(!InpEnableStructureBreakout && !InpEnableBandReentry && !InpEnableTickReboundReentry)
   {
      LogInfo("Entry blocked: all entry modes are disabled.");
      if(currentState != STATE_IDLE)
         ResetState("all entry modes disabled.");
      return;
   }

   // 若结构突破模式正在等待/处理，则优先执行该状态机
   if(ProcessStructureBreakout(currentGMT, ask, bid, trendMA, allowBuyTrend, allowSellTrend))
      return;

   if(ProcessTickReboundReentry(currentGMT, ask, bid, trendMA, allowBuyTrend, allowSellTrend))
      return;

   ProcessReentrySignals(currentGMT, ask, bid, allowBuyTrend, allowSellTrend);
}
//+------------------------------------------------------------------+
