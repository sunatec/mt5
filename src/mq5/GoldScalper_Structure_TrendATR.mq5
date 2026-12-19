// ==================================================================
// 【功能说明】布林触轨 + 结构突破 + ATR 动态止损的黄金剥头皮大型 EA
//
// 核心逻辑：
//   1. 趋势过滤 + 分型结构突破 + ATR 自适应止损，四类进场模式互斥
//   2. 模式含结构突破、布林收回、Tick 反弹、M1 极速；M1 极速二阶段采用 Bid 统一突破口径、中轨/反向轨空间撤伏与独立 M1 超时
//   3. 下单失败重试 3 次（结构突破与 M1 极速独立重试状态）；支持中轨/1R 分批止盈 + R 倍数保本 + 带 R 上限保护的 ATR 吊灯渐进收紧移动止损
//   4. 点差/单仓/同品种同 Magic 限制，点差瞬时放大仅暂停不销毁设伏；M1 极速模式支持 M1[0]/M1[1] 联合结构止损与上下限保护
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
input double   InpLots               = 0.01;   // 固定下单手数（$80小资金稳健默认0.01；若资金>=1000u可切回以损定仓或0.04偶数分批）
input bool     InpUseRiskPercentLots = false;  // true=按账户净值风险比例以损定仓；false=使用固定手数 InpLots
input double   InpRiskPercentPerTrade = 0.5;   // [以损定仓] 单笔最大止损风险占比（%），如 0.5 表示 0.5%
input double   InpMaxLotSize         = 1.00;   // [以损定仓] 单笔手数上限保护，<=0 不额外封顶
input double   InpDailyMaxLossPercent = 8.0;   // 日内最大亏损熔断（%）：$80按8%=6.4u(约2单止损)当日停机，<=0关闭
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
input int      InpM1FastBreakSLBufferPoints = 500;   // 极速版止损缓冲点数：基于 M1[1]/M1[0] 联合高/低点上下偏移
input int      InpM1FastBreakBufferPoints   = 300;   // 极速版M1结构突破确认缓冲（点）：3位黄金300点=0.3美元，防开盘毛刺假突破
input bool     InpM1FastRequireReversalBar  = true;  // 极速版二阶段要求M1[1]为同向止跌/止涨K线（买阳卖阴+收在半区，防阴十字星接飞刀）
input double   InpM1FastClosePosRatio       = 0.5;   // M1[1]收盘位置门槛(0~1)：做多要求收在K线上半区(>=0.5)，做空要求收在下半区
input int      InpM1FastMinSLPoints         = 1200;  // 极速版最小止损下限（点），防M1极小K线被扫，<=0不限制
input int      InpM1FastMaxSLPoints         = 3000;  // 极速版最大止损上限（点）：0.01手单笔最大亏<=3u，过滤巨幅透支M1K线，<=0不限制
input int      InpM1FastTimeoutM1Bars       = 8;     // 极速版设伏超时M1 K线数（独立于图表周期），<=0回退使用 InpSignalTimeoutBars
input bool     InpM1FastCancelAtMidBand     = true;  // 极速版二阶段价格回归布林中轨时自动撤伏（防滞后追单）
input bool     InpM1FastResetOnWideSL       = true;  // 极速版突破触发但SL超限时立即撤伏（防错过起爆后高位接盘）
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
input bool              InpUseTrendFilter     = true;        // 是否启用趋势均线过滤（防单边瀑布逆势接飞刀）
input bool              InpTrendAllowFlatBoth = true;        // true=H1均线走平且价格在均线附近时允许双向，明显单边时严格顺大势；false=严格按MA上下单向
input ENUM_TIMEFRAMES   InpTrendMATimeframe   = PERIOD_H1;   // 趋势均线周期（默认H1）
input int               InpTrendMAPeriod      = 50;          // 趋势均线周期（常用50或200）
input ENUM_MA_METHOD    InpTrendMAMethod      = MODE_EMA;    // 均线类型
input ENUM_APPLIED_PRICE InpTrendMAPrice      = PRICE_CLOSE; // 均线价格源
input int               InpTrendSlopeLookback = 3;           // 判断均线走平/倾斜的回看根数（如3根H1=3小时斜率）
input double            InpTrendFlatATRMult   = 0.25;        // 均线变化量超过 H1_ATR*该倍数 视为明显单边趋势，禁逆势
input double            InpTrendBreakATRMult  = 0.80;        // 价格偏离均线超过 H1_ATR*该倍数 视为加速单边，立即禁逆势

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
input bool               InpEnablePartialTP          = true;                         // 是否启用分批止盈（中轨或R倍数先平一部分锁利）
input double             InpPartialTPClosePercent    = 50.0;                         // [分批止盈] 平仓比例（%），如 50 表示平掉一半
input double             InpPartialTPTriggerR        = 1.0;                          // [分批止盈] 浮盈达多少R触发（<=0关闭R倍数触发）
input bool               InpPartialTPAtMidBand       = true;                         // [分批止盈] 价格回归布林中轨时也触发（要求处于浮盈状态）
input bool               InpPartialTPMoveToBE        = true;                         // [分批止盈] 成功后立即将剩余仓位止损推至保本位
input ENUM_TRAILING_MODE InpTrailingMode             = TRAILING_MODE_ADAPTIVE_R_ATR; // 移动止损模式
input double             InpProtectBETriggerR        = 1.0;                          // [自适应] 浮盈达多少R触发保本（1R=初始止损距离）
input int                InpProtectBEBufferPoints    = 150;                          // [自适应] 保本锁利缓冲点数（覆盖点差/手续费）
input double             InpProtectTrailStartR       = 1.10;                         // [自适应] 浮盈达多少R启动ATR吊灯追踪（0.01手无分批时提前锁利防回吐）
input double             InpProtectTrailATRMult      = 1.6;                          // [自适应] 第一阶段ATR吊灯回撤倍数
input double             InpProtectTrailMaxDistR     = 0.60;                         // [自适应] 吊灯追踪最大回撤上限（R倍数），1.10R启动即保底锁+0.50R，<=0不限制
input double             InpProtectTightR            = 2.5;                          // [自适应] 浮盈达多少R进入收紧锁定阶段
input double             InpProtectTightATRMult      = 0.9;                          // [自适应] 收紧阶段ATR吊灯回撤倍数
input double             InpProtectTightMaxDistR     = 0.6;                          // [自适应] 收紧阶段最大回撤上限（R倍数），确保高浮盈时有效锁利，<=0不限制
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
int    hTrendATR = INVALID_HANDLE;      // 趋势周期ATR句柄（用于识别均线走平/单边加速）
int    hATR      = INVALID_HANDLE;      // ATR句柄

double upperBuff[];                     // 布林线上轨缓存
double middleBuff[];                    // 布林线中轨缓存
double lowerBuff[];                     // 布林线下轨缓存
double fractalUpBuff[];                 // 上分型缓存（结构高点）
double fractalDownBuff[];               // 下分型缓存（结构低点）
double trendMABuff[];                   // H1趋势均线缓存
double trendATRBuff[];                  // 趋势周期ATR缓存
double atrBuff[];                       // ATR缓存

ENUM_TRADE_STATE currentState        = STATE_IDLE; // 当前状态机状态
ENUM_FAST_REENTRY_STATE fastReentryState = FAST_REENTRY_IDLE; // M1极速版等待状态
double           targetBreakoutPrice = 0.0;        // 当前等待突破的结构位价格
datetime         signalTime          = 0;          // 进入等待状态时刻（用于超时）
int              failedSubmitCount   = 0;          // 当前等待信号下连续下单失败次数
datetime         nextSubmitAllowedAt = 0;          // 下次允许重试下单的时间
datetime         lastSignalBarTime   = 0;          // 最近一次处理过的已收盘信号K线时间
datetime         fastSignalTime      = 0;          // M1极速版设伏时间（用于超时）
datetime         fastSignalBarTime   = 0;          // 最近一次设伏所对应的信号K线时间
int              fastFailedSubmitCount = 0;        // M1极速版当前设伏下连续下单失败次数
datetime         fastNextSubmitAllowedAt = 0;      // M1极速版下次允许重试下单的时间
bool             cooldownCacheInitialized = false; // 亏损冷却缓存是否已初始化
bool             lastBuyCloseWasLossSL = false;    // 最近一笔多单平仓是否为亏损止损
datetime         lastBuyCloseTime = 0;             // 最近一笔多单平仓时间
ulong            lastBuyCloseDealTicket = 0;       // 最近一笔多单平仓成交号
double           lastBuyCloseNetProfit = 0.0;      // 最近一笔多单平仓净盈亏
bool             lastSellCloseWasLossSL = false;   // 最近一笔空单平仓是否为亏损止损
datetime         lastSellCloseTime = 0;            // 最近一笔空单平仓时间
ulong            lastSellCloseDealTicket = 0;      // 最近一笔空单平仓成交号
double           lastSellCloseNetProfit = 0.0;     // 最近一笔空单平仓净盈亏
datetime         dailyLossDayStart = 0;            // 日内熔断统计所属的服务器0点日期
double           dailyRealizedNet = 0.0;           // 当日已实现净盈亏（本品种+本Magic）
double           dailyStartBalance = 0.0;          // 当日基准余额
bool             dailyLossCacheReady = false;      // 日内熔断缓存是否已初始化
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
int              posProtectPartialStates[];        // 分批止盈状态：0=未触发, 1=已分批平仓, 2=手数不可拆跳过
datetime         posProtectPartialFailTimes[];     // 最近一次分批止盈失败时间（用于退避冷却）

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

bool PeekTrackedPosition(const long positionId,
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
   return true;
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

bool IsEAOpenPositionById(const long positionId)
{
   if(positionId <= 0)
      return false;

   for(int i = PositionsTotal() - 1; i >= 0; --i)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == InpMagicNumber &&
         (long)PositionGetInteger(POSITION_IDENTIFIER) == positionId)
      {
         return true;
      }
   }
   return false;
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
      bool stillOpen = IsEAOpenPositionById(positionId);
      bool hasTracked = (stillOpen
                         ? PeekTrackedPosition(positionId, entryPrice, direction, initSL, initTP)
                         : PopTrackedPosition(positionId, entryPrice, direction, initSL, initTP));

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
   fastFailedSubmitCount = 0;
   fastNextSubmitAllowedAt = 0;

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
   fastFailedSubmitCount = 0;
   fastNextSubmitAllowedAt = 0;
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

void HandleFastOrderFailure(const string side)
{
   uint retcode = trade.ResultRetcode();
   string retMsg = trade.ResultRetcodeDescription();
   Print("M1 fast ", side, " failed. retcode=", retcode, " msg=", retMsg);

   if(IsFatalTradeRetcode(retcode))
   {
      ResetFastReentryState(side + " fatal error retcode=" + IntegerToString((int)retcode));
      return;
   }

   fastFailedSubmitCount++;
   if(InpMaxOrderRetries <= 0 || fastFailedSubmitCount >= InpMaxOrderRetries)
   {
      ResetFastReentryState(side + " retries exhausted.");
      return;
   }

   if(InpRetryCooldownSec > 0)
      fastNextSubmitAllowedAt = TimeCurrent() + InpRetryCooldownSec;
   else
      fastNextSubmitAllowedAt = 0;

   LogInfo(StringFormat("M1 fast %s retry scheduled: count=%d/%d cooldown=%d sec retcode=%u",
                        side, fastFailedSubmitCount, InpMaxOrderRetries, InpRetryCooldownSec, retcode));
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
bool ReadBandsFull(double &upper, double &middle, double &lower);

int CalcVolumeDigits(const double step)
{
   int digits = 0;
   double s = step;
   while(digits < 8 && MathAbs(s - MathRound(s)) > 1e-8)
   {
      s *= 10.0;
      digits++;
   }
   return digits;
}

bool ComputePartialCloseVolume(const double currentVolume,
                               const double closePercent,
                               double &closeVolume,
                               double &remainVolume)
{
   closeVolume = 0.0;
   remainVolume = currentVolume;

   if(currentVolume <= 0.0 || closePercent <= 0.0 || closePercent >= 100.0)
      return false;

   double volMin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(volMin <= 0.0)
      volMin = 0.01;
   if(volStep <= 0.0)
      volStep = volMin;

   // 至少需要 2 * volMin 才能合法拆分为“平仓部分 + 留存部分”
   if(currentVolume + 1e-8 < volMin * 2.0)
      return false;

   int volDigits = CalcVolumeDigits(volStep);
   double targetClose = currentVolume * (closePercent / 100.0);
   double steps = MathRound(targetClose / volStep);
   double candidate = NormalizeDouble(steps * volStep, volDigits);

   if(candidate + 1e-8 < volMin)
      candidate = NormalizeDouble(volMin, volDigits);

   double maxClose = NormalizeDouble(MathFloor(((currentVolume - volMin) + 1e-8) / volStep) * volStep, volDigits);
   if(candidate > maxClose + 1e-8)
      candidate = maxClose;

   if(candidate + 1e-8 < volMin)
      return false;

   double left = NormalizeDouble(currentVolume - candidate, volDigits);
   if(left + 1e-8 < volMin)
      return false;

   closeVolume = candidate;
   remainVolume = left;
   return true;
}

bool HasPartialCloseDealForPosition(const long posId)
{
   if(posId <= 0)
      return false;

   if(!HistorySelectByPosition(posId))
      return false;

   int dealsTotal = HistoryDealsTotal();
   for(int i = 0; i < dealsTotal; ++i)
   {
      ulong dealTicket = HistoryDealGetTicket(i);
      if(dealTicket == 0)
         continue;
      ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
      if(entryType == DEAL_ENTRY_OUT || entryType == DEAL_ENTRY_OUT_BY || entryType == DEAL_ENTRY_INOUT)
         return true;
   }
   return false;
}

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
      posProtectPartialStates[idx] = posProtectPartialStates[last];
      posProtectPartialFailTimes[idx] = posProtectPartialFailTimes[last];
   }

   ArrayResize(posProtectIds, last);
   ArrayResize(posProtectInitRisks, last);
   ArrayResize(posProtectBestPrices, last);
   ArrayResize(posProtectLastFailTimes, last);
   ArrayResize(posProtectPartialStates, last);
   ArrayResize(posProtectPartialFailTimes, last);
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
      ArrayResize(posProtectPartialStates, newSize);
      ArrayResize(posProtectPartialFailTimes, newSize);
      idx = newSize - 1;

      posProtectIds[idx] = posId;
      posProtectInitRisks[idx] = risk;
      posProtectBestPrices[idx] = entryPrice;
      posProtectLastFailTimes[idx] = 0;
      posProtectPartialStates[idx] = 0;
      posProtectPartialFailTimes[idx] = 0;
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
      ArrayResize(posProtectPartialStates, newSize);
      ArrayResize(posProtectPartialFailTimes, newSize);
      idx = newSize - 1;

      posProtectIds[idx] = posId;
      posProtectInitRisks[idx] = 0.0;
      posProtectBestPrices[idx] = openPrice;
      posProtectLastFailTimes[idx] = 0;
      // EA重启恢复已有持仓时，检查历史是否已分批平仓过，防止重复拆分
      posProtectPartialStates[idx] = (HasPartialCloseDealForPosition(posId) ? 1 : 0);
      posProtectPartialFailTimes[idx] = 0;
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
   if(!InpEnableProfitProtect && !InpEnablePartialTP)
      return;

   bool runTrailing = InpEnableProfitProtect;
   if(runTrailing && InpTrailingMode == TRAILING_MODE_FIXED_STEP &&
      InpProtectTriggerPoints <= 0 && !(InpEnablePartialTP && InpPartialTPMoveToBE))
   {
      runTrailing = false;
   }

   if(!runTrailing && !InpEnablePartialTP)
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
   if(runTrailing && InpTrailingMode == TRAILING_MODE_ADAPTIVE_R_ATR)
      hasATR = ReadATR(atrValue);

   double bbUpper = 0.0;
   double bbMiddle = 0.0;
   double bbLower = 0.0;
   bool hasMidBand = false;
   if(InpEnablePartialTP && InpPartialTPAtMidBand)
      hasMidBand = ReadBandsFull(bbUpper, bbMiddle, bbLower);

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
      double currentVolume = PositionGetDouble(POSITION_VOLUME);
      double marketPrice = (posType == POSITION_TYPE_BUY ? bid : ask);

      int pIdx = EnsurePosProtectEntry(posId, posType, openPrice, currentSL, marketPrice);

      double initRisk = posProtectInitRisks[pIdx];
      double profitPrice = (posType == POSITION_TYPE_BUY ? (bid - openPrice) : (openPrice - ask));
      double profitPoints = profitPrice / _Point;
      double logProfitR = (initRisk > 0.0 ? (profitPrice / initRisk) : 0.0);
      double bestPrice = posProtectBestPrices[pIdx];
      double bestProfitPrice = (posType == POSITION_TYPE_BUY ? (bestPrice - openPrice) : (openPrice - bestPrice));
      double logBestR = (initRisk > 0.0 ? (bestProfitPrice / initRisk) : 0.0);

      // 分批止盈：达到布林中轨（需浮盈）或达到指定R倍数时，先平掉一部分仓位锁利
      if(InpEnablePartialTP &&
         posProtectPartialStates[pIdx] == 0 &&
         (InpProtectModifyRetrySec <= 0 ||
          posProtectPartialFailTimes[pIdx] == 0 ||
          (now - posProtectPartialFailTimes[pIdx]) >= InpProtectModifyRetrySec))
      {
         bool hitPartialR = (InpPartialTPTriggerR > 0.0 && initRisk > 0.0 && logProfitR >= InpPartialTPTriggerR);
         bool hitPartialMid = false;
         if(InpPartialTPAtMidBand && hasMidBand && profitPrice > 0.0)
         {
            if(posType == POSITION_TYPE_BUY)
               hitPartialMid = (bid >= bbMiddle);
            else
               hitPartialMid = (ask <= bbMiddle);
         }

         if(hitPartialR || hitPartialMid)
         {
            double closeVol = 0.0;
            double remainVol = currentVolume;
            if(!ComputePartialCloseVolume(currentVolume, InpPartialTPClosePercent, closeVol, remainVol))
            {
               posProtectPartialStates[pIdx] = 2; // 手数过小无法合法拆分，标记跳过不再重试
               LogInfo(StringFormat("Partial TP skipped: ticket=%s pos=%s vol=%.2f cannot split by %.1f%% (minLot=%.2f)",
                                    (string)ticket,
                                    (string)posId,
                                    currentVolume,
                                    InpPartialTPClosePercent,
                                    SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN)));
            }
            else
            {
               string triggerTag = (hitPartialR && hitPartialMid ? "R+MID" : (hitPartialR ? "R" : "MID"));
               bool closedOk = trade.PositionClosePartial(ticket, closeVol, InpSlippagePoints);
               uint partialRet = trade.ResultRetcode();
               if(closedOk && (partialRet == TRADE_RETCODE_DONE || partialRet == TRADE_RETCODE_DONE_PARTIAL))
               {
                  posProtectPartialStates[pIdx] = 1;
                  posProtectPartialFailTimes[pIdx] = 0;
                  Print(StringFormat("Partial TP closed: ticket=%s pos=%s type=%s trigger=%s closeVol=%.2f remainVol=%.2f price=%s profit=%.1fpt(%.2fR) mid=%s",
                                     (string)ticket,
                                     (string)posId,
                                     (posType == POSITION_TYPE_BUY ? "BUY" : "SELL"),
                                     triggerTag,
                                     closeVol,
                                     remainVol,
                                     DoubleToString(marketPrice, _Digits),
                                     profitPoints,
                                     logProfitR,
                                     (hasMidBand ? DoubleToString(bbMiddle, _Digits) : "NA")));

                  // 部分平仓后重新选择持仓，以便本Tick顺带执行保本/移动止损
                  if(!PositionSelectByTicket(ticket))
                     continue;
                  currentSL = PositionGetDouble(POSITION_SL);
                  currentTP = PositionGetDouble(POSITION_TP);
               }
               else
               {
                  posProtectPartialFailTimes[pIdx] = now;
                  LogInfo(StringFormat("Partial TP failed: ticket=%s pos=%s trigger=%s closeVol=%.2f ret=%u msg=%s cooldown=%ds",
                                       (string)ticket,
                                       (string)posId,
                                       triggerTag,
                                       closeVol,
                                       partialRet,
                                       trade.ResultRetcodeDescription(),
                                       InpProtectModifyRetrySec));
               }
            }
         }
      }

      if(!runTrailing)
         continue;

      if(InpProtectModifyRetrySec > 0 &&
         posProtectLastFailTimes[pIdx] > 0 &&
         (now - posProtectLastFailTimes[pIdx]) < InpProtectModifyRetrySec)
      {
         continue;
      }

      double targetSL = 0.0;
      double logTrailDistPts = 0.0;
      bool logTrailCapped = false;
      bool partialTriggeredBE = (posProtectPartialStates[pIdx] == 1 && InpPartialTPMoveToBE);

      if(InpTrailingMode == TRAILING_MODE_ADAPTIVE_R_ATR)
      {
         if(initRisk <= 0.0)
            continue;

         bool hasTarget = false;

         // 第一阶段：达到指定R倍数或分批止盈完成后立即保本（带小额锁利缓冲）
         if((InpProtectBETriggerR > 0.0 && logBestR >= InpProtectBETriggerR) || partialTriggeredBE)
         {
            double beOffset = MathMax(0, InpProtectBEBufferPoints) * _Point;
            double beSL = (posType == POSITION_TYPE_BUY ? (openPrice + beOffset) : (openPrice - beOffset));
            targetSL = beSL;
            hasTarget = true;
         }

         // 第二/三阶段：达到追踪R倍数后启动ATR吊灯追踪，并用R倍数上限修补M5 ATR暴涨导致的错配空窗
         if(InpProtectTrailStartR > 0.0 && logBestR >= InpProtectTrailStartR)
         {
            double atrBasis = (hasATR ? atrValue : initRisk);
            bool inTightStage = (InpProtectTightR > 0.0 && logBestR >= InpProtectTightR && InpProtectTightATRMult > 0.0);
            double atrMult = (inTightStage ? InpProtectTightATRMult : InpProtectTrailATRMult);
            double maxDistR = (inTightStage ? InpProtectTightMaxDistR : InpProtectTrailMaxDistR);

            if(atrMult > 0.0)
            {
               double trailDist = atrBasis * atrMult;
               if(maxDistR > 0.0)
               {
                  double capDist = initRisk * maxDistR;
                  if(trailDist > capDist)
                  {
                     trailDist = capDist;
                     logTrailCapped = true;
                  }
               }
               logTrailDistPts = trailDist / _Point;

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
         bool hasFixedTarget = false;
         if(partialTriggeredBE)
         {
            double beOffset = MathMax(0, InpProtectBEBufferPoints) * _Point;
            targetSL = (posType == POSITION_TYPE_BUY ? (openPrice + beOffset) : (openPrice - beOffset));
            hasFixedTarget = true;
         }

         if(InpProtectTriggerPoints > 0 && profitPoints >= InpProtectTriggerPoints)
         {
            int steps = 0;
            if(stepTrigger > 0 && stepMove > 0)
               steps = (int)MathFloor((profitPoints - InpProtectTriggerPoints) / stepTrigger);

            double lockPoints = InpProtectBreakevenOffsetPt + (double)steps * stepMove;
            if(lockPoints < InpProtectBreakevenOffsetPt)
               lockPoints = InpProtectBreakevenOffsetPt;

            double stepSL = (posType == POSITION_TYPE_BUY
                             ? (openPrice + lockPoints * _Point)
                             : (openPrice - lockPoints * _Point));
            if(!hasFixedTarget ||
               (posType == POSITION_TYPE_BUY && stepSL > targetSL) ||
               (posType == POSITION_TYPE_SELL && stepSL < targetSL))
            {
               targetSL = stepSL;
               hasFixedTarget = true;
            }
         }

         if(!hasFixedTarget)
            continue;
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
            LogInfo(StringFormat("Profit protect moved(R-ATR): ticket=%s type=%s profit=%.1fpt(%.2fR/max%.2fR) trailDist=%.1fpt(cap=%s) oldSL=%s newSL=%s",
                                 (string)ticket,
                                 (posType == POSITION_TYPE_BUY ? "BUY" : "SELL"),
                                 profitPoints,
                                 logProfitR,
                                 logBestR,
                                 logTrailDistPts,
                                 BoolToText(logTrailCapped),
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

bool ReadBandsFullByHandle(const int bandsHandle,
                           const int shift,
                           double &upper,
                           double &middle,
                           double &lower)
{
   // iBands: 0=中轨,1=上轨,2=下轨
   if(CopyBuffer(bandsHandle, 0, shift, 1, middleBuff) < 1)
      return false;

   if(CopyBuffer(bandsHandle, 1, shift, 1, upperBuff) < 1)
      return false;

   if(CopyBuffer(bandsHandle, 2, shift, 1, lowerBuff) < 1)
      return false;

   middle = middleBuff[0];
   upper = upperBuff[0];
   lower = lowerBuff[0];
   return true;
}

bool ReadBandsByHandle(const int bandsHandle, const int shift, double &upper, double &lower)
{
   double middle = 0.0;
   return ReadBandsFullByHandle(bandsHandle, shift, upper, middle, lower);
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

bool ReadBandsFull(double &upper, double &middle, double &lower)
{
   int shift = (InpUseClosedBarBands ? 1 : 0);
   return ReadBandsFullByHandle(hBands, shift, upper, middle, lower);
}

bool ReadTrendMA(double &trendMA)
{
   if(CopyBuffer(hTrendMA, 0, 1, 1, trendMABuff) < 1)
      return false;

   trendMA = trendMABuff[0];
   return (MathIsValidNumber(trendMA) && trendMA > 0.0);
}

bool ReadTrendContext(double &trendMA, double &trendMASlope, double &trendATR)
{
   trendMA = 0.0;
   trendMASlope = 0.0;
   trendATR = 0.0;

   int lookback = MathMax(1, InpTrendSlopeLookback);
   int needed = lookback + 1;
   if(CopyBuffer(hTrendMA, 0, 1, needed, trendMABuff) < needed)
      return false;

   trendMA = trendMABuff[0];
   double prevMA = trendMABuff[lookback];
   if(!MathIsValidNumber(trendMA) || trendMA <= 0.0 ||
      !MathIsValidNumber(prevMA) || prevMA <= 0.0)
   {
      return false;
   }

   trendMASlope = trendMA - prevMA;

   if(hTrendATR != INVALID_HANDLE && CopyBuffer(hTrendATR, 0, 1, 1, trendATRBuff) >= 1)
   {
      double v = trendATRBuff[0];
      if(MathIsValidNumber(v) && v > 0.0)
         trendATR = v;
   }
   return true;
}

bool EvaluateTrendPermissions(const double ask,
                              const double bid,
                              double &trendMA,
                              bool &allowBuyTrend,
                              bool &allowSellTrend)
{
   trendMA = 0.0;
   allowBuyTrend = true;
   allowSellTrend = true;

   if(!InpUseTrendFilter)
      return true;

   if(!InpTrendAllowFlatBoth)
   {
      if(!ReadTrendMA(trendMA))
         return false;
      allowBuyTrend = (bid > trendMA);
      allowSellTrend = (ask < trendMA);
      return true;
   }

   double maSlope = 0.0;
   double trendATR = 0.0;
   if(!ReadTrendContext(trendMA, maSlope, trendATR))
      return false;

   if(trendATR <= 0.0)
   {
      allowBuyTrend = (bid > trendMA);
      allowSellTrend = (ask < trendMA);
      return true;
   }

   double flatThreshold = trendATR * MathMax(0.0, InpTrendFlatATRMult);
   double breakDist = trendATR * MathMax(0.0, InpTrendBreakATRMult);

   // 明显空头趋势（H1均线明显下倾，或价格已深跌至均线下方）-> 禁逆势抄底做多
   bool strongBear = ((flatThreshold > 0.0 && maSlope < -flatThreshold) ||
                      (breakDist > 0.0 && (trendMA - bid) >= breakDist));
   // 明显多头趋势（H1均线明显上倾，或价格已深涨至均线上方）-> 禁逆势摸顶做空
   bool strongBull = ((flatThreshold > 0.0 && maSlope > flatThreshold) ||
                      (breakDist > 0.0 && (ask - trendMA) >= breakDist));

   allowBuyTrend = !strongBear;
   allowSellTrend = !strongBull;
   return true;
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
   if(fastSignalTime <= 0)
      return false;

   int timeoutSec = 0;
   if(InpM1FastTimeoutM1Bars > 0)
   {
      timeoutSec = 60 * InpM1FastTimeoutM1Bars;
   }
   else
   {
      int periodSec = PeriodSeconds(_Period);
      if(periodSec <= 0)
         periodSec = 60;
      timeoutSec = periodSec * InpSignalTimeoutBars;
   }

   return ((TimeCurrent() - fastSignalTime) > timeoutSec);
}

void UpdateLossCooldownCacheByDeal(const ulong dealTicket)
{
   if(dealTicket == 0 || !HistoryDealSelect(dealTicket))
      return;

   if((long)HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != InpMagicNumber)
      return;
   if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != _Symbol)
      return;

   ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   if(entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_OUT_BY && entryType != DEAL_ENTRY_INOUT)
      return;

   ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
   ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
   double profit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   double swap = HistoryDealGetDouble(dealTicket, DEAL_SWAP);
   double commission = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double netProfit = profit + swap + commission;
   datetime closeTime = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
   bool isLossSL = (reason == DEAL_REASON_SL && netProfit < 0.0);

   if(dealType == DEAL_TYPE_SELL)
   {
      // SELL平仓成交对应此前持有的BUY仓位
      if(closeTime > lastBuyCloseTime || (closeTime == lastBuyCloseTime && dealTicket >= lastBuyCloseDealTicket))
      {
         lastBuyCloseWasLossSL = isLossSL;
         lastBuyCloseTime = closeTime;
         lastBuyCloseDealTicket = dealTicket;
         lastBuyCloseNetProfit = netProfit;
      }
   }
   else if(dealType == DEAL_TYPE_BUY)
   {
      // BUY平仓成交对应此前持有的SELL仓位
      if(closeTime > lastSellCloseTime || (closeTime == lastSellCloseTime && dealTicket >= lastSellCloseDealTicket))
      {
         lastSellCloseWasLossSL = isLossSL;
         lastSellCloseTime = closeTime;
         lastSellCloseDealTicket = dealTicket;
         lastSellCloseNetProfit = netProfit;
      }
   }
}

void RefreshLossCooldownCache()
{
   lastBuyCloseWasLossSL = false;
   lastBuyCloseTime = 0;
   lastBuyCloseDealTicket = 0;
   lastBuyCloseNetProfit = 0.0;
   lastSellCloseWasLossSL = false;
   lastSellCloseTime = 0;
   lastSellCloseDealTicket = 0;
   lastSellCloseNetProfit = 0.0;

   if(InpM1FastCooldownMinutes <= 0)
   {
      cooldownCacheInitialized = true;
      return;
   }

   datetime now = TimeCurrent();
   if(now <= 0)
   {
      cooldownCacheInitialized = false;
      return;
   }

   int lookbackSec = MathMax(InpM1FastCooldownMinutes * 60, 7200);
   if(!HistorySelect(now - lookbackSec, now))
   {
      cooldownCacheInitialized = false;
      return;
   }

   cooldownCacheInitialized = true;

   bool foundBuy = false;
   bool foundSell = false;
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
      if(dealType == DEAL_TYPE_SELL && !foundBuy)
      {
         ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
         double netProfit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                            HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                            HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
         lastBuyCloseWasLossSL = (reason == DEAL_REASON_SL && netProfit < 0.0);
         lastBuyCloseTime = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
         lastBuyCloseDealTicket = dealTicket;
         lastBuyCloseNetProfit = netProfit;
         foundBuy = true;
      }
      else if(dealType == DEAL_TYPE_BUY && !foundSell)
      {
         ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
         double netProfit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                            HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                            HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
         lastSellCloseWasLossSL = (reason == DEAL_REASON_SL && netProfit < 0.0);
         lastSellCloseTime = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
         lastSellCloseDealTicket = dealTicket;
         lastSellCloseNetProfit = netProfit;
         foundSell = true;
      }

      if(foundBuy && foundSell)
         break;
   }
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

   if(!cooldownCacheInitialized)
      RefreshLossCooldownCache();

   bool wasLossSL = false;
   if(orderType == ORDER_TYPE_BUY)
   {
      wasLossSL = lastBuyCloseWasLossSL;
      lastCloseTime = lastBuyCloseTime;
      lastDealTicket = lastBuyCloseDealTicket;
      lastNetProfit = lastBuyCloseNetProfit;
   }
   else if(orderType == ORDER_TYPE_SELL)
   {
      wasLossSL = lastSellCloseWasLossSL;
      lastCloseTime = lastSellCloseTime;
      lastDealTicket = lastSellCloseDealTicket;
      lastNetProfit = lastSellCloseNetProfit;
   }
   else
   {
      return false;
   }

   if(!wasLossSL || lastCloseTime <= 0)
      return false;

   remainingSec = InpM1FastCooldownMinutes * 60 - (int)(TimeCurrent() - lastCloseTime);
   return (remainingSec > 0);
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
                                   const MqlRates &m1LiveBar,
                                   double &stopLossPrice,
                                   bool &rejectedByMaxSL)
{
   stopLossPrice = 0.0;
   rejectedByMaxSL = false;

   double bufferDistance = MathMax(0, InpM1FastBreakSLBufferPoints) * _Point;
   double rawStop = 0.0;

   if(type == ORDER_TYPE_BUY)
   {
      if(!IsValidPrice(m1SignalBar.low))
         return false;
      double structLow = m1SignalBar.low;
      if(IsValidPrice(m1LiveBar.low) && m1LiveBar.low < structLow)
         structLow = m1LiveBar.low;
      rawStop = structLow - bufferDistance;
   }
   else
   {
      if(!IsValidPrice(m1SignalBar.high))
         return false;
      double structHigh = m1SignalBar.high;
      if(IsValidPrice(m1LiveBar.high) && m1LiveBar.high > structHigh)
         structHigh = m1LiveBar.high;
      rawStop = structHigh + bufferDistance;
   }

   double rawDistance = (type == ORDER_TYPE_BUY ? (entryPrice - rawStop) : (rawStop - entryPrice));
   if(rawDistance <= 0.0)
      return false;

   if(InpM1FastMaxSLPoints > 0)
   {
      double maxFastDist = InpM1FastMaxSLPoints * _Point;
      if(rawDistance > maxFastDist)
      {
         rejectedByMaxSL = true;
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

double CalculateOrderLots(const double entryPrice, const double stopLossPrice)
{
   double volMin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double volMax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(volMin <= 0.0)
      volMin = 0.01;
   if(volStep <= 0.0)
      volStep = volMin;
   if(volMax <= 0.0)
      volMax = 100.0;
   int volDigits = CalcVolumeDigits(volStep);

   double fallbackLots = InpLots;
   if(fallbackLots < volMin)
      fallbackLots = volMin;
   if(fallbackLots > volMax)
      fallbackLots = volMax;
   fallbackLots = NormalizeDouble(MathFloor((fallbackLots + 1e-8) / volStep) * volStep, volDigits);

   if(!InpUseRiskPercentLots || InpRiskPercentPerTrade <= 0.0 ||
      entryPrice <= 0.0 || stopLossPrice <= 0.0)
   {
      return fallbackLots;
   }

   double slDistance = MathAbs(entryPrice - stopLossPrice);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickValue <= 0.0)
      tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);

   if(slDistance <= 0.0 || tickSize <= 0.0 || tickValue <= 0.0)
      return fallbackLots;

   double riskPerLot = (slDistance / tickSize) * tickValue;
   if(!MathIsValidNumber(riskPerLot) || riskPerLot <= 0.0)
      return fallbackLots;

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double accountBase = (equity > 0.0 && balance > 0.0 ? MathMin(balance, equity) : MathMax(balance, equity));
   if(accountBase <= 0.0)
      return fallbackLots;

   double maxRiskMoney = accountBase * (InpRiskPercentPerTrade / 100.0);
   double rawLots = maxRiskMoney / riskPerLot;

   double cappedMax = volMax;
   if(InpMaxLotSize > 0.0 && InpMaxLotSize < cappedMax)
      cappedMax = InpMaxLotSize;

   if(rawLots > cappedMax)
      rawLots = cappedMax;

   double lots = NormalizeDouble(MathFloor((rawLots + 1e-8) / volStep) * volStep, volDigits);
   if(lots < volMin)
      lots = volMin;
   if(lots > cappedMax)
      lots = NormalizeDouble(MathFloor((cappedMax + 1e-8) / volStep) * volStep, volDigits);

   return lots;
}

datetime GetServerDayStart(const datetime serverTime)
{
   if(serverTime <= 0)
      return 0;
   return (serverTime - (serverTime % 86400));
}

double GetEAOpenFloatingProfit()
{
   double floating = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; --i)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
      {
         floating += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      }
   }
   return floating;
}

void RefreshDailyLossCache()
{
   datetime now = TimeCurrent();
   if(now <= 0)
   {
      dailyLossCacheReady = false;
      return;
   }

   datetime dayStart = GetServerDayStart(now);
   double realized = 0.0;

   if(HistorySelect(dayStart, now))
   {
      int dealsTotal = HistoryDealsTotal();
      for(int i = 0; i < dealsTotal; ++i)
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

         realized += HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                     HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                     HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
      }
      dailyLossCacheReady = true;
   }
   else
   {
      dailyLossCacheReady = false;
   }

   dailyLossDayStart = dayStart;
   dailyRealizedNet = realized;
   double currentBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   double inferredStart = currentBalance - realized;
   dailyStartBalance = (inferredStart > 0.0 ? inferredStart : currentBalance);
}

bool IsDailyLossLimitReached(double &dailyNetOut, double &limitMoneyOut)
{
   dailyNetOut = 0.0;
   limitMoneyOut = 0.0;

   if(InpDailyMaxLossPercent <= 0.0)
      return false;

   datetime now = TimeCurrent();
   if(now <= 0)
      return false;

   datetime todayStart = GetServerDayStart(now);
   if(!dailyLossCacheReady || dailyLossDayStart != todayStart)
      RefreshDailyLossCache();

   if(dailyStartBalance <= 0.0)
      return false;

   dailyNetOut = dailyRealizedNet + GetEAOpenFloatingProfit();
   limitMoneyOut = dailyStartBalance * (InpDailyMaxLossPercent / 100.0);
   return (dailyNetOut <= -limitMoneyOut);
}

bool TryOpenReentryOrderEx(const ENUM_ORDER_TYPE type,
                          const double price,
                          const int currentGMT,
                          const bool useCustomSL,
                          const double customSL,
                          const string orderComment,
                          const string slModeLabel,
                          const bool isFastMode = false)
{
   string side = (type == ORDER_TYPE_BUY ? "BUY" : "SELL");
   datetime retryAllowedAt = (isFastMode ? fastNextSubmitAllowedAt : nextSubmitAllowedAt);

   if(retryAllowedAt > 0 && TimeCurrent() < retryAllowedAt)
   {
      LogInfo(StringFormat("%s cooldown: wait %d sec before retry.", side, (int)(retryAllowedAt - TimeCurrent())));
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
   double orderLots = CalculateOrderLots(price, sl);
   string modeLabel = slModeLabel;
   if(modeLabel == "")
      modeLabel = (usedATR ? "ATR" : "Fixed");

   LogInfo(StringFormat("%s submit(reentry): lots=%.2f price=%s sl=%s tp=%s mode=%s",
                        side,
                        orderLots,
                        DoubleToString(price, _Digits),
                        DoubleToString(sl, _Digits),
                        DoubleToString(tp, _Digits),
                        modeLabel));

   bool isOpened = false;
   if(type == ORDER_TYPE_BUY)
      isOpened = trade.Buy(orderLots, _Symbol, price, sl, tp, orderComment);
   else
      isOpened = trade.Sell(orderLots, _Symbol, price, sl, tp, orderComment);

   if(isOpened)
   {
      Print(side, " opened (reentry): lots=", DoubleToString(orderLots, 2),
            " price=", DoubleToString(price, _Digits),
            " SL=", DoubleToString(sl, _Digits),
            " TP=", DoubleToString(tp, _Digits),
            " mode=", modeLabel);
      if(isFastMode)
         ResetFastReentryState();
      else
         ResetState();
      return true;
   }

   if(isFastMode)
      HandleFastOrderFailure(side);
   else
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
            double buyLots = CalculateOrderLots(ask, sl);
            LogInfo(StringFormat("BUY submit: lots=%.2f ask=%s target=%s sl=%s tp=%s mode=%s",
                                 buyLots,
                                 DoubleToString(ask, _Digits),
                                 DoubleToString(targetBreakoutPrice, _Digits),
                                 DoubleToString(sl, _Digits),
                                 DoubleToString(tp, _Digits),
                                 (usedATR ? "ATR" : "Fixed")));

            if(trade.Buy(buyLots, _Symbol, ask, sl, tp, "Structure Break Buy"))
            {
               Print("BUY opened: lots=", DoubleToString(buyLots, 2), " price=", DoubleToString(ask, _Digits),
                     " SL=", DoubleToString(sl, _Digits), " TP=", DoubleToString(tp, _Digits),
                     " mode=", (usedATR ? "ATR" : "Fixed"));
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
            double sellLots = CalculateOrderLots(bid, sl);
            LogInfo(StringFormat("SELL submit: lots=%.2f bid=%s target=%s sl=%s tp=%s mode=%s",
                                 sellLots,
                                 DoubleToString(bid, _Digits),
                                 DoubleToString(targetBreakoutPrice, _Digits),
                                 DoubleToString(sl, _Digits),
                                 DoubleToString(tp, _Digits),
                                 (usedATR ? "ATR" : "Fixed")));

            if(trade.Sell(sellLots, _Symbol, bid, sl, tp, "Structure Break Sell"))
            {
               Print("SELL opened: lots=", DoubleToString(sellLots, 2), " price=", DoubleToString(bid, _Digits),
                     " SL=", DoubleToString(sl, _Digits), " TP=", DoubleToString(tp, _Digits),
                     " mode=", (usedATR ? "ATR" : "Fixed"));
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
                             StringFormat("M1 fast BUY armed: lower band touched bid=%s lower=%s bandDist=%.1fpt, waiting Bid > previous M1 high + %dpt.",
                                          DoubleToString(bid, _Digits),
                                          DoubleToString(lower, _Digits),
                                          buyBandDist,
                                          MathMax(0, InpM1FastBreakBufferPoints)));
         if(liveBarTimeM1 > 0)
            lastFastIdleDiagBarTime = liveBarTimeM1;
         return true;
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
                             StringFormat("M1 fast SELL armed: upper band touched ask=%s upper=%s bandDist=%.1fpt, waiting Bid < previous M1 low - %dpt.",
                                          DoubleToString(ask, _Digits),
                                          DoubleToString(upper, _Digits),
                                          sellBandDist,
                                          MathMax(0, InpM1FastBreakBufferPoints)));
         if(liveBarTimeM1 > 0)
            lastFastIdleDiagBarTime = liveBarTimeM1;
         return true;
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
   }

   if(IsFastSignalTimedOut())
   {
      ResetFastReentryState("fast signal timeout.");
      return false;
   }

   bool waitBuy = (fastReentryState == FAST_WAIT_BUY_BREAK);
   bool waitSell = (fastReentryState == FAST_WAIT_SELL_BREAK);

   if(waitBuy && !InpEnableTickReboundBuy)
   {
      ResetFastReentryState("BUY switch disabled during wait.");
      return false;
   }
   if(waitSell && !InpEnableTickReboundSell)
   {
      ResetFastReentryState("SELL switch disabled during wait.");
      return false;
   }

   if(waitBuy && !allowBuyTrend)
   {
      ResetFastReentryState("trend filter no longer bullish.");
      return false;
   }
   if(waitSell && !allowSellTrend)
   {
      ResetFastReentryState("trend filter no longer bearish.");
      return false;
   }

   // 二阶段空间失效检查：价格回归中轨或打到反向轨道时撤伏，防滞后追单与锁死反向机会
   double waitUpper = 0.0;
   double waitMiddle = 0.0;
   double waitLower = 0.0;
   if(ReadBandsFull(waitUpper, waitMiddle, waitLower))
   {
      if(waitBuy)
      {
         if(ask >= waitUpper)
         {
            ResetFastReentryState(StringFormat("BUY ambush canceled: reached opposite upper band (ask=%s >= upper=%s).",
                                               DoubleToString(ask, _Digits),
                                               DoubleToString(waitUpper, _Digits)));
            return false;
         }
         if(InpM1FastCancelAtMidBand && bid >= waitMiddle)
         {
            ResetFastReentryState(StringFormat("BUY ambush canceled: reverted to middle band (bid=%s >= mid=%s).",
                                               DoubleToString(bid, _Digits),
                                               DoubleToString(waitMiddle, _Digits)));
            return false;
         }
      }
      else if(waitSell)
      {
         if(bid <= waitLower)
         {
            ResetFastReentryState(StringFormat("SELL ambush canceled: reached opposite lower band (bid=%s <= lower=%s).",
                                               DoubleToString(bid, _Digits),
                                               DoubleToString(waitLower, _Digits)));
            return false;
         }
         if(InpM1FastCancelAtMidBand && ask <= waitMiddle)
         {
            ResetFastReentryState(StringFormat("SELL ambush canceled: reverted to middle band (ask=%s <= mid=%s).",
                                               DoubleToString(ask, _Digits),
                                               DoubleToString(waitMiddle, _Digits)));
            return false;
         }
      }
   }

   // 仅检查当前设伏方向的亏损冷却（O(1)缓存查询）
   if(waitBuy)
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
         ResetFastReentryState(StringFormat("BUY cooldown active remain=%dsec lastSLDeal=%s",
                                            buyCooldownRemainingSec,
                                            (string)buyCooldownDealTicket));
         return false;
      }
   }
   else if(waitSell)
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
         ResetFastReentryState(StringFormat("SELL cooldown active remain=%dsec lastSLDeal=%s",
                                            sellCooldownRemainingSec,
                                            (string)sellCooldownDealTicket));
         return false;
      }
   }

   MqlRates liveBarM1;
   MqlRates signalBarM1;
   if(!ReadBarByShiftOnTf(PERIOD_M1, 0, liveBarM1) || !ReadBarByShiftOnTf(PERIOD_M1, 1, signalBarM1))
   {
      LogInfo("M1 fast reentry skipped: CopyRates failed for M1 bars.");
      return false;
   }

   // 统一使用 Bid 判定结构位突破（MT5 K线高低点基于 Bid），避免点差扩大导致多单假触发
   double breakBuffer = MathMax(0, InpM1FastBreakBufferPoints) * _Point;
   double buyBreakLevel = signalBarM1.high + breakBuffer;
   double sellBreakLevel = signalBarM1.low - breakBuffer;
   bool buyTrigger = (bid > buyBreakLevel);
   bool sellTrigger = (bid < sellBreakLevel);

   // M1[1] 止跌/止涨 K 线形态确认：防下跌中继的阴十字星或极弱停顿线被瞬间毛刺诱多
   double m1Range = signalBarM1.high - signalBarM1.low;
   double closePosRatio = MathMax(0.0, MathMin(1.0, InpM1FastClosePosRatio));
   double buyClosePos = (m1Range > 0.0 ? ((signalBarM1.close - signalBarM1.low) / m1Range) : 0.0);
   double sellClosePos = (m1Range > 0.0 ? ((signalBarM1.high - signalBarM1.close) / m1Range) : 0.0);
   bool buyBarReversalOK = (!InpM1FastRequireReversalBar ||
                            (signalBarM1.close > signalBarM1.open && buyClosePos >= closePosRatio));
   bool sellBarReversalOK = (!InpM1FastRequireReversalBar ||
                             (signalBarM1.close < signalBarM1.open && sellClosePos >= closePosRatio));

   bool buyAlreadyTried = (liveBarM1.time == lastFastBuyAttemptBarTime);
   bool sellAlreadyTried = (liveBarM1.time == lastFastSellAttemptBarTime);

   bool buyReady = (waitBuy &&
                    buyBarReversalOK &&
                    buyTrigger &&
                    !buyAlreadyTried);

   bool sellReady = (waitSell &&
                     sellBarReversalOK &&
                     sellTrigger &&
                     !sellAlreadyTried);

   if(InpDiagTickReboundLog)
   {
      if(waitBuy && !buyReady && liveBarM1.time != lastFastBuyDiagBarTime)
      {
         string buyReasons = "";
         if(!buyBarReversalOK)
            AppendFailReason(buyReasons, StringFormat("m1_not_bull_reversal(O=%s C=%s pos=%.2f/min=%.2f)",
                             DoubleToString(signalBarM1.open, _Digits),
                             DoubleToString(signalBarM1.close, _Digits),
                             buyClosePos,
                             closePosRatio));
         if(!buyTrigger)
            AppendFailReason(buyReasons, StringFormat("no_break(bid=%s<=level=%s)",
                             DoubleToString(bid, _Digits),
                             DoubleToString(buyBreakLevel, _Digits)));
         if(buyAlreadyTried)
            AppendFailReason(buyReasons, "already_tried_this_m1_bar");
         if(buyReasons == "")
            buyReasons = "unknown";

         Print(StringFormat("M1 fast BUY waiting: state=%s sourceBar=%s m1(O=%s H=%s L=%s C=%s) bid=%s need>%s allowBuyTrend=%s reason=%s",
                            FastReentryStateToText(fastReentryState),
                            (fastSignalBarTime > 0 ? TimeToString(fastSignalBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0"),
                            DoubleToString(signalBarM1.open, _Digits),
                            DoubleToString(signalBarM1.high, _Digits),
                            DoubleToString(signalBarM1.low, _Digits),
                            DoubleToString(signalBarM1.close, _Digits),
                            DoubleToString(bid, _Digits),
                            DoubleToString(buyBreakLevel, _Digits),
                            BoolToText(allowBuyTrend),
                            buyReasons));
         lastFastBuyDiagBarTime = liveBarM1.time;
      }

      if(waitSell && !sellReady && liveBarM1.time != lastFastSellDiagBarTime)
      {
         string sellReasons = "";
         if(!sellBarReversalOK)
            AppendFailReason(sellReasons, StringFormat("m1_not_bear_reversal(O=%s C=%s pos=%.2f/min=%.2f)",
                             DoubleToString(signalBarM1.open, _Digits),
                             DoubleToString(signalBarM1.close, _Digits),
                             sellClosePos,
                             closePosRatio));
         if(!sellTrigger)
            AppendFailReason(sellReasons, StringFormat("no_break(bid=%s>=level=%s)",
                             DoubleToString(bid, _Digits),
                             DoubleToString(sellBreakLevel, _Digits)));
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
                            DoubleToString(sellBreakLevel, _Digits),
                            BoolToText(allowSellTrend),
                            sellReasons));
         lastFastSellDiagBarTime = liveBarM1.time;
      }
   }

   if(buyReady)
   {
      double sl = 0.0;
      bool rejectedByMaxSL = false;
      if(!BuildM1FastBreakStopLossPrice(ORDER_TYPE_BUY, ask, signalBarM1, liveBarM1, sl, rejectedByMaxSL))
      {
         LogInfo(StringFormat("M1 fast BUY blocked: failed to build structure SL. ask=%s m1Low=%s liveLow=%s buffer=%d wideSL=%s",
                              DoubleToString(ask, _Digits),
                              DoubleToString(signalBarM1.low, _Digits),
                              DoubleToString(liveBarM1.low, _Digits),
                              InpM1FastBreakSLBufferPoints,
                              BoolToText(rejectedByMaxSL)));
         if(rejectedByMaxSL)
         {
            if(InpM1FastResetOnWideSL)
               ResetFastReentryState("BUY breakout SL exceeded max limit.");
            else
               lastFastBuyAttemptBarTime = liveBarM1.time;
         }
         return false;
      }

      LogInfo(StringFormat("M1 fast BUY trigger: state=%s sourceBar=%s m1High=%s breakLvl=%s m1Low=%s liveLow=%s bid=%s ask=%s sl=%s",
                           FastReentryStateToText(fastReentryState),
                           (fastSignalBarTime > 0 ? TimeToString(fastSignalBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0"),
                           DoubleToString(signalBarM1.high, _Digits),
                           DoubleToString(buyBreakLevel, _Digits),
                           DoubleToString(signalBarM1.low, _Digits),
                           DoubleToString(liveBarM1.low, _Digits),
                           DoubleToString(bid, _Digits),
                           DoubleToString(ask, _Digits),
                           DoubleToString(sl, _Digits)));
      if(TryOpenReentryOrderEx(ORDER_TYPE_BUY, ask, currentGMT, true, sl, "BB Fast M1 Buy", "M1Struct", true))
      {
         lastFastBuyAttemptBarTime = liveBarM1.time;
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
      bool rejectedByMaxSL = false;
      if(!BuildM1FastBreakStopLossPrice(ORDER_TYPE_SELL, bid, signalBarM1, liveBarM1, sl, rejectedByMaxSL))
      {
         LogInfo(StringFormat("M1 fast SELL blocked: failed to build structure SL. bid=%s m1High=%s liveHigh=%s buffer=%d wideSL=%s",
                              DoubleToString(bid, _Digits),
                              DoubleToString(signalBarM1.high, _Digits),
                              DoubleToString(liveBarM1.high, _Digits),
                              InpM1FastBreakSLBufferPoints,
                              BoolToText(rejectedByMaxSL)));
         if(rejectedByMaxSL)
         {
            if(InpM1FastResetOnWideSL)
               ResetFastReentryState("SELL breakout SL exceeded max limit.");
            else
               lastFastSellAttemptBarTime = liveBarM1.time;
         }
         return false;
      }

      LogInfo(StringFormat("M1 fast SELL trigger: state=%s sourceBar=%s m1Low=%s breakLvl=%s m1High=%s liveHigh=%s bid=%s sl=%s",
                           FastReentryStateToText(fastReentryState),
                           (fastSignalBarTime > 0 ? TimeToString(fastSignalBarTime, TIME_DATE|TIME_MINUTES|TIME_SECONDS) : "0"),
                           DoubleToString(signalBarM1.low, _Digits),
                           DoubleToString(sellBreakLevel, _Digits),
                           DoubleToString(signalBarM1.high, _Digits),
                           DoubleToString(liveBarM1.high, _Digits),
                           DoubleToString(bid, _Digits),
                           DoubleToString(sl, _Digits)));
      if(TryOpenReentryOrderEx(ORDER_TYPE_SELL, bid, currentGMT, true, sl, "BB Fast M1 Sell", "M1Struct", true))
      {
         lastFastSellAttemptBarTime = liveBarM1.time;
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
   {
      hTrendMA = iMA(_Symbol, InpTrendMATimeframe, InpTrendMAPeriod, 0, InpTrendMAMethod, InpTrendMAPrice);
      if(InpTrendAllowFlatBoth)
         hTrendATR = iATR(_Symbol, InpTrendMATimeframe, InpATRPeriod);
      else
         hTrendATR = INVALID_HANDLE;
   }
   else
   {
      hTrendMA = INVALID_HANDLE;
      hTrendATR = INVALID_HANDLE;
   }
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
   if(InpUseTrendFilter && InpTrendAllowFlatBoth && hTrendATR == INVALID_HANDLE)
   {
      Print("Failed to initialize H1 trend ATR indicator.");
      return INIT_FAILED;
   }

   // 设置为时间序列：索引0代表最新K线
   ArraySetAsSeries(upperBuff, true);
   ArraySetAsSeries(middleBuff, true);
   ArraySetAsSeries(lowerBuff, true);
   ArraySetAsSeries(fractalUpBuff, true);
   ArraySetAsSeries(fractalDownBuff, true);
   ArraySetAsSeries(trendMABuff, true);
   ArraySetAsSeries(trendATRBuff, true);
   ArraySetAsSeries(atrBuff, true);

   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpSlippagePoints);
   trade.SetTypeFilling(ORDER_FILLING_IOC);
   lastKnownPositionCount = CountEAOpenPositions();
   RefreshLossCooldownCache();
   RefreshDailyLossCache();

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
   if(hTrendATR != INVALID_HANDLE)
      IndicatorRelease(hTrendATR);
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
         else if(entryType == DEAL_ENTRY_OUT || entryType == DEAL_ENTRY_OUT_BY || entryType == DEAL_ENTRY_INOUT)
         {
            UpdateLossCooldownCacheByDeal(trans.deal);
            RefreshDailyLossCache();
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

      RefreshLossCooldownCache();
      RefreshDailyLossCache();
      LogInfo("Position just closed: stale reentry signals skipped.");
   }
   lastKnownPositionCount = positionCount;

   // 持仓管理独立于开仓过滤，避免浮盈回吐后再被打止损
   ApplyProfitProtection(ask, bid);

   // 单仓模式：已有本EA持仓时，禁止再次开仓
   bool allowPosition = (!InpSinglePositionOnly || positionCount == 0);
   double dailyNet = 0.0;
   double dailyLossLimit = 0.0;
   bool allowDailyLoss = !IsDailyLossLimitReached(dailyNet, dailyLossLimit);

   if(!allowTime || !allowSpread || !allowPosition || !allowDailyLoss)
   {
      // 仅在阻塞首次出现或阻塞类型变化时打印，避免同一原因在每个tick重复刷屏
      string blockReasonKey = StringFormat("time=%s|spread=%s|position=%s|daily=%s|state=%s|fast=%s",
                                           BoolToText(allowTime),
                                           BoolToText(allowSpread),
                                           BoolToText(allowPosition),
                                           BoolToText(allowDailyLoss),
                                           TradeStateToText(currentState),
                                           FastReentryStateToText(fastReentryState));
      if(!wasEntryBlocked || blockReasonKey != lastBlockReasonKey)
      {
         LogInfo(StringFormat("Entry blocked: allowTime=%s gmt=%d spread=%d/%d allowPosition=%s pos=%d allowDaily=%s(net=%.2f/lim=-%.2f) state=%s fast=%s",
                              BoolToText(allowTime), currentGMT, spread, InpMaxSpreadPoints,
                              BoolToText(allowPosition), positionCount,
                              BoolToText(allowDailyLoss), dailyNet, dailyLossLimit,
                              TradeStateToText(currentState),
                              FastReentryStateToText(fastReentryState)));
         lastBlockReasonKey = blockReasonKey;
      }
      wasEntryBlocked = true;

      if(!allowTime || !allowPosition || !allowDailyLoss)
      {
         if(currentState != STATE_IDLE)
            ResetState("filters blocked during pending signal.");
         if(fastReentryState != FAST_REENTRY_IDLE)
            ResetFastReentryState("filters blocked during fast signal.");
      }
      else
      {
         // 仅因点差瞬时放大受阻时，保留设伏状态，只清理已超时的信号
         if(currentState != STATE_IDLE && IsSignalTimedOut())
            ResetState("signal timeout during high spread.");
         if(fastReentryState != FAST_REENTRY_IDLE && IsFastSignalTimedOut())
            ResetFastReentryState("fast signal timeout during high spread.");
      }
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
      if(!EvaluateTrendPermissions(ask, bid, trendMA, allowBuyTrend, allowSellTrend))
      {
         LogInfo("CopyBuffer failed for H1 trend MA/ATR.");
         return;
      }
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
