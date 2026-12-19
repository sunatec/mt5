// ==================================================================
// XAU_DualSMA_Independent_Modules_v2_30.mq5
// 红白双 SMA“盘中金叉死叉＋盘中方向统一”独立交易版 v2.30
// 红线＝当前 M5 图表 SMA 5；白线＝当前 M5 图表 SMA 15。
// 两条均线均使用收盘价、Simple、位移 0，与用户图表指标完全一致。
//
// 两个模块分别开仓、分别持仓、分别管理止损止盈，互不反手、互不平仓。
// 同一模块已有持仓时不再开仓；平仓后只重新检测本模块的入场条件。
// 两个模块可同时持仓，包括一多一空，因此接收账户必须为对冲账户。
//
// 方式一：红 SMA 盘中上穿白 SMA＝金叉开多；盘中下穿＝死叉开空。
// 方式二：红、白 SMA 同升开多、同降开空；任一走平或方向不同不开。
// v2.30：仅为方式二增加趋势确认，BBW分位与ER40分位等权平均，
// 趋势评分达到阈值才允许开仓；方式一金叉死叉完全不使用此过滤。
// 趋势评分使用已收盘M5 K线，每根新K线只计算一次，不影响逐Tick信号。
// 两个模块的已有持仓、止损止盈、保本和移动止损均不受趋势过滤影响。
// 所有信号均在当前 K 线形成过程中逐 Tick 检测，不等待收盘确认。
// 盘中 SMA 会随价格变化，信号可能在收盘前消失或反转。
// ==================================================================
#property copyright "Research"
#property version   "2.30"
#property strict
#include <Trade/Trade.mqh>

#define MODULE_CROSS 0
#define MODULE_ALIGN 1
#define MODULE_COUNT 2

struct ModuleSettings
{
   double lots;
   int    atrPeriod;
   double slATR;
   double tpR;
   double beR;
   int    beOffsetPts;
   double trailATR;
   double trailStepATR;
};

input group "———— 红白双 SMA（同一 M5 图表） ————"
input int    InpEMAPeriodM5           = 5;        // 红线 SMA 周期（Simple、Close、位移0）
input int    InpEMAPeriodM15          = 15;       // 白线 SMA 周期（Simple、Close、位移0）

input group "———— 方式一：盘中金叉／死叉 ————"
input double InpCrossLots             = 0.01;     // 开仓手数（0=禁用本方式）
input int    InpCrossATRPeriod        = 14;       // ATR 周期（固定 M5）
input double InpCrossSL_ATR           = 1.5;      // 初始止损=ATR×倍数（1R）
input double InpCrossTP_R             = 2.0;      // 止盈=R×倍数（0=不设）
input double InpCrossBE_R             = 1.0;      // 盈利达到 R×倍数时触发保本
input int    InpCrossBE_OffsetPts     = 50;       // 保本偏移（点）
input double InpCrossTrail_ATR        = 1.5;      // 保本后跟踪距离=ATR×倍数
input double InpCrossTrailStep_ATR    = 0.2;      // 每次最少移动=ATR×倍数

input group "———— 方式二：盘中方向统一 ————"
input double InpAlignLots             = 0.01;     // 开仓手数（0=禁用本方式）
input double InpAlignMinSlopePts      = 0.0;      // 每根K线最小斜率（点，超过才算有方向）
input int    InpAlignATRPeriod        = 14;       // ATR 周期（固定 M5）
input double InpAlignSL_ATR           = 1.5;      // 初始止损=ATR×倍数（1R）
input double InpAlignTP_R             = 2.0;      // 止盈=R×倍数（0=不设）
input double InpAlignBE_R             = 1.0;      // 盈利达到 R×倍数时触发保本
input int    InpAlignBE_OffsetPts     = 50;       // 保本偏移（点）
input double InpAlignTrail_ATR        = 1.5;      // 保本后跟踪距离=ATR×倍数
input double InpAlignTrailStep_ATR    = 0.2;      // 每次最少移动=ATR×倍数

input group "———— 方式二趋势过滤（不影响方式一） ————"
input bool   InpAlignUseTrendFilter   = true;     // 方向统一信号是否要求趋势评分合格
input double InpAlignTrendScoreMin    = 70.0;     // 趋势评分至少达到此值才允许方式二开仓
input int    InpTrendLookback         = 500;      // BBW与ER分位的回望已收盘M5 K线数
input int    InpTrendBBWPeriod        = 20;       // 布林带周期
input double InpTrendBBWDeviation     = 2.0;      // 布林带标准差倍数
input int    InpTrendERLength         = 40;       // ER效率系数长度

input group "———— 共同开仓过滤 ————"
input int    InpMaxSpreadPts          = 350;      // 最大点差（点，0=不限）
input string InpSessionStart          = "08:00"; // 开仓时段开始（服务器时间）
input string InpSessionEnd            = "22:00"; // 开仓时段结束（可跨午夜）

input group "———— 周五强平（同时处理两个模块） ————"
input bool   InpFridayClose           = false;    // 周五强平开关
input string InpFridayCloseTime       = "21:30"; // 周五强平时间（服务器时间）

input group "———— 图表面板 ————"
input bool   InpShowPanel             = true;     // 显示双模块实时状态与未开仓原因

input group "———— 其他 ————"
input long   InpMagicNum              = 20251213; // 基础魔术号（方式二自动使用此值+1）
input int    InpSlippagePts           = 30;       // 允许滑点（点）

CTrade   trade;
int      hEMA5 = INVALID_HANDLE;
int      hEMA15 = INVALID_HANDLE;
int      hATR[MODULE_COUNT];
ModuleSettings cfg[MODULE_COUNT];
int      sessStartMin = 0;
int      sessEndMin = 0;
int      friCloseMin = 0;
string   gvPrefix;
double   pendingATR[MODULE_COUNT];
datetime pendingATRTime[MODULE_COUNT];
datetime lastCloseAttempt[MODULE_COUNT];
ulong    lastModifyTicket[MODULE_COUNT];
double   lastModifySL[MODULE_COUNT];
datetime lastModifyTime[MODULE_COUNT];
double   currentCrossDiff = 0.0;
int      currentDir5 = 0;
int      currentDir15 = 0;
string   crossStatus = "等待下一 Tick 建立交叉基准";
string   alignStatus = "等待指标数据";
// 仅供方式二使用的趋势评分缓存，方式一不会读取或调用。
datetime trendBarTime = 0;
bool     trendReady = false;
double   trendScoreValue = 0.0;
double   trendBBWPercentile = 0.0;
double   trendERPercentile = 0.0;
string   trendDataStatus = "尚未计算";

long ModuleMagic(const int module)
{
   return InpMagicNum + module;
}

string ModuleName(const int module)
{
   return module == MODULE_CROSS ? "方式一：金叉死叉" : "方式二：方向统一";
}

string EntryATRName(const int module, const long posId)
{
   return gvPrefix + IntegerToString(module) + "_" + IntegerToString(posId);
}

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

int SlopeDirection(const double value)
{
   double threshold = InpAlignMinSlopePts * _Point;
   if(value > threshold) return 1;
   if(value < -threshold) return -1;
   return 0;
}

double TickSize()
{
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   return tick > 0 ? tick : _Point;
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
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(step <= 0 || lots < minLot || lots > maxLot) return 0;
   double result = MathFloor((lots + 1e-12) / step) * step;
   result = MathMin(result, maxLot);
   return NormalizeDouble(result, 8);
}

bool InSession(const datetime t)
{
   if(sessStartMin == sessEndMin) return true;
   int m = MinuteOfDay(t);
   if(sessStartMin < sessEndMin) return m >= sessStartMin && m < sessEndMin;
   return m >= sessStartMin || m < sessEndMin;
}

bool IsFridayCloseTime()
{
   if(!InpFridayClose) return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return dt.day_of_week == 5 && dt.hour * 60 + dt.min >= friCloseMin;
}

void LoadModuleSettings()
{
   cfg[MODULE_CROSS].lots = InpCrossLots;
   cfg[MODULE_CROSS].atrPeriod = InpCrossATRPeriod;
   cfg[MODULE_CROSS].slATR = InpCrossSL_ATR;
   cfg[MODULE_CROSS].tpR = InpCrossTP_R;
   cfg[MODULE_CROSS].beR = InpCrossBE_R;
   cfg[MODULE_CROSS].beOffsetPts = InpCrossBE_OffsetPts;
   cfg[MODULE_CROSS].trailATR = InpCrossTrail_ATR;
   cfg[MODULE_CROSS].trailStepATR = InpCrossTrailStep_ATR;

   cfg[MODULE_ALIGN].lots = InpAlignLots;
   cfg[MODULE_ALIGN].atrPeriod = InpAlignATRPeriod;
   cfg[MODULE_ALIGN].slATR = InpAlignSL_ATR;
   cfg[MODULE_ALIGN].tpR = InpAlignTP_R;
   cfg[MODULE_ALIGN].beR = InpAlignBE_R;
   cfg[MODULE_ALIGN].beOffsetPts = InpAlignBE_OffsetPts;
   cfg[MODULE_ALIGN].trailATR = InpAlignTrail_ATR;
   cfg[MODULE_ALIGN].trailStepATR = InpAlignTrailStep_ATR;
}

int OnInit()
{
   sessStartMin = ParseHHMM(InpSessionStart);
   sessEndMin = ParseHHMM(InpSessionEnd);
   friCloseMin = ParseHHMM(InpFridayCloseTime);
   if(sessStartMin < 0 || sessEndMin < 0 || friCloseMin < 0)
   {
      Print("时间参数格式错误，应为 HH:MM");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpEMAPeriodM5 < 2 || InpEMAPeriodM15 < 2 ||
      InpAlignMinSlopePts < 0 || InpMaxSpreadPts < 0 || InpSlippagePts < 0 ||
      InpAlignTrendScoreMin < 0 || InpAlignTrendScoreMin > 100 ||
      InpTrendLookback < 20 || InpTrendBBWPeriod < 2 ||
      InpTrendBBWDeviation <= 0 || InpTrendERLength < 2)
   {
      Print("参数错误：请检查 EMA、斜率、点差、滑点和方式二趋势过滤设置");
      return INIT_PARAMETERS_INCORRECT;
   }

   LoadModuleSettings();
   for(int module = 0; module < MODULE_COUNT; module++)
   {
      if(cfg[module].lots < 0 || cfg[module].atrPeriod < 1 ||
         cfg[module].slATR <= 0 || cfg[module].tpR < 0 || cfg[module].beR < 0 ||
         cfg[module].beOffsetPts < 0 || cfg[module].trailATR <= 0 ||
         cfg[module].trailStepATR < 0)
      {
         Print(ModuleName(module), " 的 ATR、手数、止盈、保本或移动止损参数错误");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(cfg[module].lots > 0 && NormalizeVolume(cfg[module].lots) <= 0)
      {
         Print(ModuleName(module), " 的手数不符合品种最小手数、最大手数或手数步进");
         return INIT_PARAMETERS_INCORRECT;
      }
   }

   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Print("两个模块需要独立同时持仓，请使用对冲（Hedging）账户。");
      return INIT_FAILED;
   }

   hEMA5 = iMA(_Symbol, PERIOD_M5, InpEMAPeriodM5, 0, MODE_SMA, PRICE_CLOSE);   // 红线：M5 SMA 5
   hEMA15 = iMA(_Symbol, PERIOD_M5, InpEMAPeriodM15, 0, MODE_SMA, PRICE_CLOSE); // 白线：M5 SMA 15
   for(int module = 0; module < MODULE_COUNT; module++)
      hATR[module] = iATR(_Symbol, PERIOD_M5, cfg[module].atrPeriod);
   if(hEMA5 == INVALID_HANDLE || hEMA15 == INVALID_HANDLE ||
      hATR[MODULE_CROSS] == INVALID_HANDLE || hATR[MODULE_ALIGN] == INVALID_HANDLE)
   {
      Print("指标句柄创建失败");
      return INIT_FAILED;
   }

   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);
   gvPrefix = StringFormat("DMI_%s_%I64d_", _Symbol, InpMagicNum);
   for(int module = 0; module < MODULE_COUNT; module++)
   {
      pendingATR[module] = 0;
      pendingATRTime[module] = 0;
      lastCloseAttempt[module] = 0;
      lastModifyTicket[module] = 0;
      lastModifySL[module] = 0;
      lastModifyTime[module] = 0;
   }
   CleanupGlobals();
   TrendRecalculate(); // 只提前准备评分，不代表方式一使用该过滤。
   if(InpShowPanel)
   {
      CreatePanel();
      UpdatePanel();
   }
   Print("双均线独立模块版初始化成功：方式一魔术号=", ModuleMagic(MODULE_CROSS),
         "，方式二魔术号=", ModuleMagic(MODULE_ALIGN),
         InpAlignUseTrendFilter ? StringFormat("；方式二趋势过滤开启，当前评分=%.1f，要求≥%.1f",
                                               trendScoreValue, InpAlignTrendScoreMin)
                                : "；方式二趋势过滤关闭");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   DeletePanel();
   if(hEMA5 != INVALID_HANDLE) IndicatorRelease(hEMA5);
   if(hEMA15 != INVALID_HANDLE) IndicatorRelease(hEMA15);
   for(int module = 0; module < MODULE_COUNT; module++)
      if(hATR[module] != INVALID_HANDLE) IndicatorRelease(hATR[module]);
}

string DirectionText(const int direction)
{
   if(direction > 0) return "向上";
   if(direction < 0) return "向下";
   return "走平";
}

string PositionText(const int module)
{
   ulong ticket;
   int direction = GetPositionDir(module, ticket);
   if(direction == 0) return "无持仓";
   double lots = PositionGetDouble(POSITION_VOLUME);
   return StringFormat("%s #%I64u，%.2f 手", direction > 0 ? "多单" : "空单", ticket, lots);
}

string PanelRowName(const int row)
{
   return "DMI_PANEL_TEXT_" + IntegerToString(row);
}

void CreatePanel()
{
   if(!InpShowPanel) return;
   string background = "DMI_PANEL_BG";
   ObjectDelete(0, "DMI_PANEL_TEXT"); // 清除 v2.10 的单行旧标签。
   if(ObjectFind(0, background) < 0)
      ObjectCreate(0, background, OBJ_RECTANGLE_LABEL, 0, 0, 0);
   ObjectSetInteger(0, background, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, background, OBJPROP_XDISTANCE, 10);
   ObjectSetInteger(0, background, OBJPROP_YDISTANCE, 20);
   ObjectSetInteger(0, background, OBJPROP_XSIZE, 680);
   ObjectSetInteger(0, background, OBJPROP_YSIZE, 180);
   ObjectSetInteger(0, background, OBJPROP_BGCOLOR, C'20,20,20');
   ObjectSetInteger(0, background, OBJPROP_COLOR, clrDimGray);
   ObjectSetInteger(0, background, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, background, OBJPROP_HIDDEN, true);

   for(int row = 0; row < 8; row++)
   {
      string label = PanelRowName(row);
      if(ObjectFind(0, label) < 0)
         ObjectCreate(0, label, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, label, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, label, OBJPROP_XDISTANCE, 18);
      ObjectSetInteger(0, label, OBJPROP_YDISTANCE, 26 + row * 18);
      ObjectSetInteger(0, label, OBJPROP_COLOR, row == 0 ? clrAqua : clrWhite);
      ObjectSetInteger(0, label, OBJPROP_FONTSIZE, 9);
      ObjectSetString(0, label, OBJPROP_FONT, "Microsoft YaHei");
      ObjectSetInteger(0, label, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, label, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, label, OBJPROP_ZORDER, 10);
   }
}

void DeletePanel()
{
   ObjectDelete(0, "DMI_PANEL_TEXT");
   for(int row = 0; row < 8; row++) ObjectDelete(0, PanelRowName(row));
   ObjectDelete(0, "DMI_PANEL_BG");
   ChartRedraw(0);
}

void UpdatePanel()
{
   if(!InpShowPanel)
   {
      DeletePanel();
      return;
   }
   CreatePanel();
   if(InpAlignUseTrendFilter) TrendRecalculate(); // 新M5才实际计算，保证面板评分及时刷新。
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   string relation = currentCrossDiff > 0 ? "红线在白线上方" :
                     currentCrossDiff < 0 ? "红线在白线下方" : "红白线数值重合";
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double spread = ask > 0 && bid > 0 ? (ask - bid) / _Point : 0;
   string rows[8];
   rows[0] = "红白双 SMA 独立模块 v2.30（逐 Tick）";
   rows[1] = "方式一持仓：" + PositionText(MODULE_CROSS);
   rows[2] = "两线差值（红 SMA－白 SMA）：" + DoubleToString(currentCrossDiff, digits) + "，" + relation;
   rows[3] = "方式一状态：" + crossStatus;
   rows[4] = "方式二持仓：" + PositionText(MODULE_ALIGN);
   rows[5] = StringFormat("均线方向：红线 %s｜白线 %s｜趋势评分 %.1f（仅方式二要求≥%.1f）",
                          DirectionText(currentDir5), DirectionText(currentDir15),
                          trendScoreValue, InpAlignTrendScoreMin);
   rows[6] = "方式二状态：" + alignStatus;
   rows[7] = StringFormat("服务器 %s｜开仓时段 %s-%s（%s）｜当前点差 %.0f",
                          TimeToString(TimeCurrent(), TIME_MINUTES), InpSessionStart, InpSessionEnd,
                          InSession(TimeCurrent()) ? "允许" : "禁止", spread);
   for(int row = 0; row < 8; row++)
      ObjectSetString(0, PanelRowName(row), OBJPROP_TEXT, rows[row]);
   ChartRedraw(0);
}

void OnTick()
{
   if(IsFridayCloseTime()) CloseAllModules("周五强平");
   CheckCrossSignal();
   ManageTrailing();
   CheckAlignmentState();
   UpdatePanel();
}

// 方式一：逐 Tick 比较上一 Tick 与当前 Tick 的两线差值，不等收盘。
void CheckCrossSignal()
{
   if(cfg[MODULE_CROSS].lots <= 0)
   {
      crossStatus = "本方式已禁用";
      return;
   }
   datetime barTime = iTime(_Symbol, PERIOD_M5, 0);
   if(barTime == 0) return;

   double e5[], m15Live[];
   ArraySetAsSeries(e5, true);
   ArraySetAsSeries(m15Live, true);
   if(CopyBuffer(hEMA5, 0, 0, 1, e5) != 1 || CopyBuffer(hEMA15, 0, 0, 1, m15Live) != 1)
   {
      crossStatus = "指标数据尚未准备好";
      return;
   }

   currentCrossDiff = e5[0] - m15Live[0];
   static bool diffReady = false;
   static double previousDiff = 0.0;
   ulong ticket;
   int currentDir = GetPositionDir(MODULE_CROSS, ticket);
   if(!diffReady)
   {
      previousDiff = currentCrossDiff;
      diffReady = true;
      crossStatus = currentDir != 0 ? "本模块持仓中，不加仓、不反手" : "交叉基准已建立，等待下一 Tick";
      return;
   }

   double diffPrev = previousDiff;
   previousDiff = currentCrossDiff; // 每个 Tick 都更新，避免使用不对应的已收盘 M15 数值。
   bool goldenCross = currentCrossDiff > 0 && diffPrev <= 0;
   bool deathCross = currentCrossDiff < 0 && diffPrev >= 0;
   crossStatus = currentDir != 0 ? "本模块持仓中，不加仓、不反手" : "空仓，等待新的盘中金叉或死叉";
   if(!goldenCross && !deathCross) return;
   int dir = goldenCross ? 1 : -1;
   string signalName = dir > 0 ? "金叉" : "死叉";

   static datetime lockedBar = 0;
   static int lockedDirection = 0;
   if(lockedBar == barTime && lockedDirection == dir)
   {
      crossStatus = "本根 M5 已处理过同方向交叉：" + signalName;
      return;
   }
   lockedBar = barTime;
   lockedDirection = dir;

   if(currentDir != 0)
   {
      crossStatus = "本模块持仓中，忽略本次" + signalName;
      return;
   }

   string reason;
   if(!EntryAllowed(reason))
   {
      crossStatus = signalName + "被过滤：" + reason;
      PrintFormat("方式一盘中%s信号被过滤：%s", signalName, reason);
      return;
   }
   OpenPosition(MODULE_CROSS, dir);
   crossStatus = GetPositionDir(MODULE_CROSS, ticket) != 0
                 ? signalName + "开仓成功"
                 : signalName + "已触发，但开仓未成功，请查看专家日志";
}

// 方式二：两 EMA 同升开多、同降开空；任一走平或方向不同均不开仓。
void CheckAlignmentState()
{
   if(cfg[MODULE_ALIGN].lots <= 0)
   {
      alignStatus = "本方式已禁用";
      return;
   }
   double e5[], m15Live[];
   ArraySetAsSeries(e5, true);
   ArraySetAsSeries(m15Live, true);
   if(CopyBuffer(hEMA5, 0, 0, 2, e5) != 2 || CopyBuffer(hEMA15, 0, 0, 2, m15Live) != 2)
   {
      alignStatus = "指标数据尚未准备好";
      return;
   }

   currentDir5 = SlopeDirection(e5[0] - e5[1]);
   currentDir15 = SlopeDirection(m15Live[0] - m15Live[1]);
   ulong ticket;
   if(GetPositionDir(MODULE_ALIGN, ticket) != 0)
   {
      alignStatus = "本模块持仓中，反向信号也不平仓";
      return;
   }
   if(currentDir5 == 0 || currentDir15 == 0 || currentDir5 != currentDir15)
   {
      alignStatus = "不开仓：两线走横或方向不统一";
      return;
   }

   // 仅方式二：方向统一后再确认趋势，方式一金叉死叉不经过这里。
   if(InpAlignUseTrendFilter)
   {
      TrendRecalculate();
      if(!trendReady)
      {
         alignStatus = "方向统一，但趋势评分数据未就绪：" + trendDataStatus;
         return;
      }
      if(trendScoreValue < InpAlignTrendScoreMin)
      {
         alignStatus = StringFormat("方向统一，但趋势评分 %.1f < %.1f，暂停开仓（BBW %.0f%%｜ER %.0f%%）",
                                    trendScoreValue, InpAlignTrendScoreMin,
                                    trendBBWPercentile, trendERPercentile);
         return;
      }
   }

   static datetime lastAttempt = 0;
   static int lastDirection = 0;
   if(lastDirection == currentDir5 && TimeCurrent() - lastAttempt < 5)
   {
      alignStatus = "方向统一，等待 5 秒重试间隔";
      return;
   }
   lastAttempt = TimeCurrent();
   lastDirection = currentDir5;

   string reason;
   if(!EntryAllowed(reason))
   {
      alignStatus = "方向统一但被过滤：" + reason;
      PrintFormat("方式二盘中方向统一状态开仓被过滤：%s", reason);
      return;
   }
   OpenPosition(MODULE_ALIGN, currentDir5);
   alignStatus = GetPositionDir(MODULE_ALIGN, ticket) != 0
                 ? "方向统一，开仓成功"
                 : "方向统一已触发，但开仓未成功，请查看专家日志";
}

// BBW与ER各自取过去N根已收盘M5的分位，等权平均得到0~100趋势评分。
// 只使用已收盘K线，每根新M5最多计算一次。
void TrendRecalculate()
{
   datetime barTime = iTime(_Symbol, PERIOD_M5, 0);
   if(barTime <= 0)
   {
      trendReady = false;
      trendDataStatus = "M5 K线尚未就绪";
      return;
   }
   if(barTime == trendBarTime) return;
   trendBarTime = barTime;
   trendReady = false;

   int bbwPeriod = MathMax(InpTrendBBWPeriod, 2);
   int erLength = MathMax(InpTrendERLength, 2);
   int lookback = MathMax(InpTrendLookback, 20);
   int requested = lookback + MathMax(bbwPeriod, erLength) + 10;
   double closes[];
   int copied = CopyClose(_Symbol, PERIOD_M5, 1, requested, closes);
   int minimum = lookback + MathMax(bbwPeriod, erLength) + 1;
   if(copied < minimum)
   {
      trendDataStatus = StringFormat("历史K线不足：%d/%d根", copied, minimum);
      return;
   }

   int first = copied - 1 - lookback; // closes按时间正序，末元素为最新已收盘。
   double widths[];
   ArrayResize(widths, lookback + 1);
   double sum = 0.0, sumSq = 0.0;
   for(int k = first - bbwPeriod + 1; k <= first; k++)
   {
      sum += closes[k];
      sumSq += closes[k] * closes[k];
   }
   for(int j = 0; j <= lookback; j++)
   {
      int i = first + j;
      if(j > 0)
      {
         double added = closes[i];
         double removed = closes[i - bbwPeriod];
         sum += added - removed;
         sumSq += added * added - removed * removed;
      }
      double mean = sum / bbwPeriod;
      double variance = sumSq / bbwPeriod - mean * mean;
      if(variance < 0.0) variance = 0.0;
      widths[j] = mean > 0.0 ? 2.0 * InpTrendBBWDeviation * MathSqrt(variance) / mean : 0.0;
   }
   double currentBBW = widths[lookback];
   int notAbove = 0;
   for(int j = 0; j < lookback; j++)
      if(widths[j] <= currentBBW) notAbove++;
   trendBBWPercentile = 100.0 * notAbove / lookback;

   double ers[];
   ArrayResize(ers, lookback + 1);
   for(int j = 0; j <= lookback; j++)
   {
      int i = first + j;
      double net = MathAbs(closes[i] - closes[i - erLength]);
      double path = 0.0;
      for(int k = i - erLength + 1; k <= i; k++)
         path += MathAbs(closes[k] - closes[k - 1]);
      ers[j] = path > 0.0 ? net / path : 0.0;
   }
   double currentER = ers[lookback];
   notAbove = 0;
   for(int j = 0; j < lookback; j++)
      if(ers[j] <= currentER) notAbove++;
   trendERPercentile = 100.0 * notAbove / lookback;

   trendScoreValue = (trendBBWPercentile + trendERPercentile) / 2.0;
   trendReady = true;
   trendDataStatus = "正常";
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

void OpenPosition(const int module, const int dir)
{
   double atr[];
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hATR[module], 0, 1, 1, atr) != 1 || atr[0] <= 0)
   {
      Print(ModuleName(module), " ATR 读取失败，放弃开仓");
      return;
   }
   double lots = NormalizeVolume(cfg[module].lots);
   if(lots <= 0)
   {
      Print(ModuleName(module), " 规范化手数无效，放弃开仓");
      return;
   }

   double atrVal = atr[0];
   double R = atrVal * cfg[module].slATR;
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double price = dir > 0 ? ask : bid;
   double sl = RoundPrice(price - dir * R);
   double tp = cfg[module].tpR > 0 ? RoundPrice(price + dir * R * cfg[module].tpR) : 0;
   if(!InitialStopsValid(dir, sl, tp))
   {
      PrintFormat("%s 开仓取消：止损或止盈距离不足，R=%.*f", ModuleName(module),
                  (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS), R);
      return;
   }

   pendingATR[module] = atrVal;
   pendingATRTime[module] = TimeCurrent();
   trade.SetExpertMagicNumber(ModuleMagic(module));
   string comment = module == MODULE_CROSS ? "DMI_CROSS" : "DMI_ALIGN";
   bool ok = dir > 0
             ? trade.Buy(lots, _Symbol, 0.0, sl, tp, comment)
             : trade.Sell(lots, _Symbol, 0.0, sl, tp, comment);
   uint rc = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED && rc != TRADE_RETCODE_DONE_PARTIAL))
   {
      PrintFormat("%s 开仓失败 retcode=%u %s", ModuleName(module), rc, trade.ResultRetcodeDescription());
      return;
   }

   ulong ticket;
   if(GetPositionDir(module, ticket) != 0 && PositionSelectByTicket(ticket))
   {
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      GlobalVariableSet(EntryATRName(module, posId), atrVal);
      double actualOpen = PositionGetDouble(POSITION_PRICE_OPEN);
      double actualSL = RoundPrice(actualOpen - dir * R);
      double actualTP = cfg[module].tpR > 0 ? RoundPrice(actualOpen + dir * R * cfg[module].tpR) : 0;
      double oldSL = PositionGetDouble(POSITION_SL);
      double oldTP = PositionGetDouble(POSITION_TP);
      PrintFormat("%s 开仓确认 #%I64u 手数=%.2f 实际价=%.*f R=%.*f retcode=%u",
                  ModuleName(module), ticket, lots,
                  (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS), actualOpen,
                  (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS), R, rc);
      if(InitialStopsValid(dir, actualSL, actualTP) &&
         (MathAbs(actualSL - oldSL) >= TickSize() || MathAbs(actualTP - oldTP) >= TickSize()))
      {
         trade.SetExpertMagicNumber(ModuleMagic(module));
         bool modified = trade.PositionModify(ticket, actualSL, actualTP);
         uint mrc = trade.ResultRetcode();
         if(!modified || (mrc != TRADE_RETCODE_DONE && mrc != TRADE_RETCODE_NO_CHANGES))
            PrintFormat("%s 按实际成交价校正止损/止盈失败 #%I64u retcode=%u %s；保留原服务器止损/止盈",
                        ModuleName(module), ticket, mrc, trade.ResultRetcodeDescription());
      }
      else if(MathAbs(actualSL - oldSL) >= TickSize() || MathAbs(actualTP - oldTP) >= TickSize())
      {
         PrintFormat("%s 实际成交价校正后的止损/止盈距离不足，保留原止损/止盈 #%I64u",
                     ModuleName(module), ticket);
      }
   }
   else
   {
      PrintFormat("%s 请求已接受 retcode=%u %s；等待本模块持仓出现后补存 ATR",
                  ModuleName(module), rc, trade.ResultRetcodeDescription());
   }
}

int GetPositionDir(const int module, ulong &ticket)
{
   ticket = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != ModuleMagic(module)) continue;
      ticket = t;
      return PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
   }
   return 0;
}

bool CloseModulePosition(const int module, const string reason)
{
   bool allOk = true;
   bool found = false;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != ModuleMagic(module)) continue;
      found = true;
      if(TimeCurrent() == lastCloseAttempt[module]) return false;
      lastCloseAttempt[module] = TimeCurrent();
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      trade.SetExpertMagicNumber(ModuleMagic(module));
      bool ok = trade.PositionClose(t);
      uint rc = trade.ResultRetcode();
      if(ok && rc == TRADE_RETCODE_DONE)
      {
         GlobalVariableDel(EntryATRName(module, posId));
         PrintFormat("%s 平仓成功 #%I64u 原因=%s", ModuleName(module), t, reason);
      }
      else
      {
         PrintFormat("%s 平仓失败/未完全结束 #%I64u retcode=%u %s",
                     ModuleName(module), t, rc, trade.ResultRetcodeDescription());
         allOk = false;
      }
   }
   return !found || allOk;
}

void CloseAllModules(const string reason)
{
   for(int module = 0; module < MODULE_COUNT; module++)
      CloseModulePosition(module, reason);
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

void AttemptTrailingModify(const int module, const ulong ticket, const double newSL, const double currentTP)
{
   if(ticket == lastModifyTicket[module] && MathAbs(newSL - lastModifySL[module]) < TickSize() * 0.1 &&
      TimeCurrent() - lastModifyTime[module] < 5) return;
   lastModifyTicket[module] = ticket;
   lastModifySL[module] = newSL;
   lastModifyTime[module] = TimeCurrent();
   trade.SetExpertMagicNumber(ModuleMagic(module));
   bool ok = trade.PositionModify(ticket, newSL, currentTP);
   uint rc = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_NO_CHANGES))
      PrintFormat("%s 移损失败 #%I64u retcode=%u %s",
                  ModuleName(module), ticket, rc, trade.ResultRetcodeDescription());
}

void ManageTrailing()
{
   for(int module = 0; module < MODULE_COUNT; module++)
   {
      ulong ticket;
      int dir = GetPositionDir(module, ticket);
      if(dir == 0 || !PositionSelectByTicket(ticket)) continue;

      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL = PositionGetDouble(POSITION_SL);
      double curTP = PositionGetDouble(POSITION_TP);
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      double atrVal = GetEntryATR(module, posId);
      if(atrVal <= 0) continue;

      double R = atrVal * cfg[module].slATR;
      double trailDist = atrVal * cfg[module].trailATR;
      double step = MathMax(atrVal * cfg[module].trailStepATR, TickSize());
      double beOffset = cfg[module].beOffsetPts * _Point;

      if(dir > 0)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(bid - open < R * cfg[module].beR) continue;
         double desired = MathMax(open + beOffset, bid - trailDist);
         double newSL = CeilPrice(desired); // 向上取整，不把保本价压到目标以下。
         if(curSL > 0 && newSL < curSL + step) continue;
         if(!CanModifyPositionStops(dir, curSL, curTP, newSL)) continue;
         AttemptTrailingModify(module, ticket, newSL, curTP);
      }
      else
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         if(open - ask < R * cfg[module].beR) continue;
         double desired = MathMin(open - beOffset, ask + trailDist);
         double newSL = FloorPrice(desired); // 向下取整，不把保本价压到目标以上。
         if(curSL > 0 && newSL > curSL - step) continue;
         if(!CanModifyPositionStops(dir, curSL, curTP, newSL)) continue;
         AttemptTrailingModify(module, ticket, newSL, curTP);
      }
   }
}

double GetEntryATR(const int module, const long posId)
{
   string name = EntryATRName(module, posId);
   if(GlobalVariableCheck(name)) return GlobalVariableGet(name);
   if(pendingATR[module] > 0 && TimeCurrent() - pendingATRTime[module] <= 120)
   {
      GlobalVariableSet(name, pendingATR[module]);
      PrintFormat("%s 持仓 %I64d 使用待确认开仓 ATR=%.5f", ModuleName(module), posId, pendingATR[module]);
      return pendingATR[module];
   }
   double atr[];
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hATR[module], 0, 1, 1, atr) != 1 || atr[0] <= 0) return 0;
   GlobalVariableSet(name, atr[0]);
   PrintFormat("%s 持仓 %I64d 未找到开仓 ATR，改用当前 ATR=%.5f", ModuleName(module), posId, atr[0]);
   return atr[0];
}

void CleanupGlobals()
{
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringFind(name, gvPrefix) != 0) continue;
      int separator = StringFind(name, "_", StringLen(gvPrefix));
      if(separator < 0) continue;
      int module = (int)StringToInteger(StringSubstr(name, StringLen(gvPrefix), separator - StringLen(gvPrefix)));
      if(module < 0 || module >= MODULE_COUNT) continue;
      long posId = StringToInteger(StringSubstr(name, separator + 1));
      bool alive = false;
      for(int j = PositionsTotal() - 1; j >= 0; j--)
      {
         ulong ticket = PositionGetTicket(j);
         if(ticket == 0) continue;
         if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC) != ModuleMagic(module)) continue;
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
   for(int module = 0; module < MODULE_COUNT; module++)
   {
      ulong ticket;
      if(pendingATR[module] > 0 && GetPositionDir(module, ticket) != 0 && PositionSelectByTicket(ticket))
      {
         long posId = PositionGetInteger(POSITION_IDENTIFIER);
         string name = EntryATRName(module, posId);
         if(!GlobalVariableCheck(name)) GlobalVariableSet(name, pendingATR[module]);
      }
   }
}
