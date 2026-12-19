// ==================================================================
// XAU_DualSMA_CrossConfirm_ExternalLoss_v3_00.mq5
// 双 SMA“趋势确认交叉＋外部亏损仓交叉”独立策略版 v3.00
// 红线＝当前 M5 图表 SMA 5；白线＝当前 M5 图表 SMA 15。
// 两条均线均使用收盘价、Simple、位移 0，逐 Tick 检测当前形成中的数值。
//
// 策略一：金叉只保留多头方向、死叉只保留空头方向；两线趋势当即统一即开仓，
//         未统一则等待后续按同一交叉方向统一再开仓。新交叉会替换旧等待方向。
// 策略二：仅检测本 EA 两个策略以外的账户亏损仓；任意盘中交叉发生时，
//         按当前 M5 SMA 的趋势方向开仓，自身两个策略的持仓不参与触发。
//
// 两个策略分别开仓、分别持仓、分别管理止损止盈，互不反手、互不平仓。
// 同一策略已有持仓时不再开仓；平仓后只重新判断本策略的入场条件。
// 两个策略可同时持仓，包括一多一空，因此账户必须为对冲账户。
// ==================================================================
#property copyright "Research"
#property version   "3.00"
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
input double InpSlopeMinPts           = 0.0;      // 每根K线最小斜率（点，超过才算有方向）

input group "———— 策略一：交叉后趋势统一确认 ————"
input double InpCrossLots             = 0.01;     // 策略一开仓手数（0=禁用）
input int    InpCrossATRPeriod        = 14;       // ATR 周期（固定 M5）
input double InpCrossSL_ATR           = 1.5;      // 初始止损=ATR×倍数（1R）
input double InpCrossTP_R             = 0;      // 止盈=R×倍数（0=不设）
input double InpCrossBE_R             = 0.6;      // 盈利达到 R×倍数时触发保本
input int    InpCrossBE_OffsetPts     = 50;       // 保本偏移（点）
input double InpCrossTrail_ATR        = 0.4;      // 保本后跟踪距离=ATR×倍数
input double InpCrossTrailStep_ATR    = 0.2;      // 每次最少移动=ATR×倍数

input group "———— 策略二：外部亏损仓交叉 ————"
input double InpAlignLots             = 0.01;     // 策略二开仓手数（0=禁用）
input int    InpAlignATRPeriod        = 14;       // ATR 周期（固定 M5）
input double InpAlignSL_ATR           = 0.4;      // 初始止损=ATR×倍数（1R）
input double InpAlignTP_R             = 0;      // 止盈=R×倍数（0=不设）
input double InpAlignBE_R             = 1.0;      // 盈利达到 R×倍数时触发保本
input int    InpAlignBE_OffsetPts     = 50;       // 保本偏移（点）
input double InpAlignTrail_ATR        = 0.3;      // 保本后跟踪距离=ATR×倍数
input double InpAlignTrailStep_ATR    = 0.2;      // 每次最少移动=ATR×倍数

input group "———— 共同开仓过滤 ————"
input int    InpMaxSpreadPts          = 350;      // 最大点差（点，0=不限）
input string InpSessionStart          = "00:00"; // 开仓时段开始（服务器时间）
input string InpSessionEnd            = "00:00"; // 开仓时段结束（可跨午夜）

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
int      currentCrossEvent = 0;       // 本 Tick：1=金叉，-1=死叉，0=无新交叉
bool     signalReady = false;
int      strategy1PendingDir = 0;     // 策略一尚未成交的最近交叉方向
string   crossStatus = "等待下一 Tick 建立交叉基准";
string   alignStatus = "等待指标数据";

long ModuleMagic(const int module)
{
   return InpMagicNum + module;
}

string ModuleName(const int module)
{
   return module == MODULE_CROSS ? "策略一：趋势确认交叉" : "策略二：外部亏损仓交叉";
}

bool IsOwnMagic(const long magic)
{
   return magic == ModuleMagic(MODULE_CROSS) || magic == ModuleMagic(MODULE_ALIGN);
}

// 只检查外部持仓，不限品种；自身两个策略的亏损不会触发策略二。
bool FindExternalLosingPosition(ulong &ticket, double &profit)
{
   ticket = 0;
   profit = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong current = PositionGetTicket(i);
      if(current == 0 || IsOwnMagic(PositionGetInteger(POSITION_MAGIC))) continue;
      double currentProfit = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(currentProfit >= 0) continue;
      if(ticket == 0 || currentProfit < profit)
      {
         ticket = current;
         profit = currentProfit;
      }
   }
   return ticket != 0;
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
   double threshold = InpSlopeMinPts * _Point;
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
      InpSlopeMinPts < 0 || InpMaxSpreadPts < 0 || InpSlippagePts < 0)
   {
      Print("参数错误：请检查 SMA、斜率、点差和滑点设置");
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
   if(InpShowPanel)
   {
      CreatePanel();
      UpdatePanel();
   }
   Print("双均线独立模块版初始化成功：方式一魔术号=", ModuleMagic(MODULE_CROSS),
         "，方式二魔术号=", ModuleMagic(MODULE_ALIGN));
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
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   string relation = currentCrossDiff > 0 ? "红线在白线上方" :
                     currentCrossDiff < 0 ? "红线在白线下方" : "红白线数值重合";
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double spread = ask > 0 && bid > 0 ? (ask - bid) / _Point : 0;
   ulong externalTicket;
   double externalProfit;
   string externalText = FindExternalLosingPosition(externalTicket, externalProfit)
                         ? StringFormat("外部亏损仓 #%I64u：%.2f", externalTicket, externalProfit)
                         : "外部亏损仓：无";
   string rows[8];
   rows[0] = "趋势确认＋外部亏损仓双策略 v3.00（逐 Tick）";
   rows[1] = "策略一持仓：" + PositionText(MODULE_CROSS);
   rows[2] = "两线差值（红 SMA－白 SMA）：" + DoubleToString(currentCrossDiff, digits) + "，" + relation;
   rows[3] = "策略一状态：" + crossStatus;
   rows[4] = "策略二持仓：" + PositionText(MODULE_ALIGN) + "｜" + externalText;
   rows[5] = "均线方向：红线 " + DirectionText(currentDir5) + "｜白线 " + DirectionText(currentDir15);
   rows[6] = "策略二状态：" + alignStatus;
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
   ReadSignalState();
   CheckCrossSignal();
   ManageTrailing();
   CheckAlignmentState();
   UpdatePanel();
}

// 两个策略共用同一次逐 Tick 交叉事件，避免各自维护不同的差值基准。
void ReadSignalState()
{
   signalReady = false;
   currentCrossEvent = 0;
   double e5[], m15Live[];
   ArraySetAsSeries(e5, true);
   ArraySetAsSeries(m15Live, true);
   if(CopyBuffer(hEMA5, 0, 0, 2, e5) != 2 || CopyBuffer(hEMA15, 0, 0, 2, m15Live) != 2)
   {
      crossStatus = "指标数据尚未准备好";
      alignStatus = "指标数据尚未准备好";
      return;
   }

   currentCrossDiff = e5[0] - m15Live[0];
   currentDir5 = SlopeDirection(e5[0] - e5[1]);
   currentDir15 = SlopeDirection(m15Live[0] - m15Live[1]);
   signalReady = true;

   static bool diffReady = false;
   static double previousDiff = 0.0;
   if(!diffReady)
   {
      previousDiff = currentCrossDiff;
      diffReady = true;
      return;
   }

   double diffPrev = previousDiff;
   previousDiff = currentCrossDiff;
   bool goldenCross = currentCrossDiff > 0 && diffPrev <= 0;
   bool deathCross = currentCrossDiff < 0 && diffPrev >= 0;
   if(!goldenCross && !deathCross) return;

   int eventDirection = goldenCross ? 1 : -1;
   datetime barTime = iTime(_Symbol, PERIOD_M5, 0);
   if(barTime == 0) return;
   static datetime lockedBar = 0;
   static int lockedDirection = 0;
   if(lockedBar == barTime && lockedDirection == eventDirection) return;
   lockedBar = barTime;
   lockedDirection = eventDirection;
   currentCrossEvent = eventDirection;
}

// 策略一：保存最近交叉方向，当即或后续按该方向趋势统一才开仓。
void CheckCrossSignal()
{
   if(cfg[MODULE_CROSS].lots <= 0)
   {
      crossStatus = "本策略已禁用";
      return;
   }
   if(!signalReady) return;
   ulong ticket;
   if(GetPositionDir(MODULE_CROSS, ticket) != 0)
   {
      crossStatus = "本策略持仓中，不加仓、不反手";
      return;
   }

   if(currentCrossEvent != 0)
   {
      strategy1PendingDir = currentCrossEvent;
      Print("策略一记录", currentCrossEvent > 0 ? "金叉" : "死叉", "，等待对应方向趋势统一。");
   }
   if(strategy1PendingDir == 0)
   {
      crossStatus = "空仓，等待新的盘中金叉或死叉";
      return;
   }

   string waitDirection = strategy1PendingDir > 0 ? "同升" : "同降";
   if(currentDir5 == 0 || currentDir15 == 0 || currentDir5 != currentDir15)
   {
      crossStatus = "已记录交叉方向，等待两线" + waitDirection;
      return;
   }
   if(currentDir5 != strategy1PendingDir)
   {
      crossStatus = "两线已统一但方向与最近交叉相反，继续等待" + waitDirection;
      return;
   }

   static datetime lastAttempt = 0;
   static int lastDirection = 0;
   if(lastDirection == strategy1PendingDir && TimeCurrent() - lastAttempt < 5)
   {
      crossStatus = "趋势已按交叉方向统一，等待 5 秒重试间隔";
      return;
   }
   lastAttempt = TimeCurrent();
   lastDirection = strategy1PendingDir;

   string reason;
   if(!EntryAllowed(reason))
   {
      crossStatus = "趋势确认后被过滤：" + reason;
      PrintFormat("策略一趋势确认开仓被过滤：%s", reason);
      return;
   }
   int openDirection = strategy1PendingDir;
   OpenPosition(MODULE_CROSS, openDirection);
   if(GetPositionDir(MODULE_CROSS, ticket) != 0)
   {
      strategy1PendingDir = 0;
      crossStatus = "交叉方向与趋势统一，开仓成功";
   }
   else
   {
      crossStatus = "条件已满足但开仓未成功，将保留信号并重试";
   }
}

// 策略二：外部账户存在亏损仓时，盘中交叉按 M5 当前趋势方向开仓。
void CheckAlignmentState()
{
   if(cfg[MODULE_ALIGN].lots <= 0)
   {
      alignStatus = "本策略已禁用";
      return;
   }
   if(!signalReady) return;
   ulong ticket;
   if(GetPositionDir(MODULE_ALIGN, ticket) != 0)
   {
      alignStatus = "本策略持仓中，等待平仓后再判断新交叉";
      return;
   }
   if(currentCrossEvent == 0)
   {
      alignStatus = "空仓，等待新的盘中交叉";
      return;
   }
   if(currentDir5 == 0)
   {
      alignStatus = "检测到交叉，但 M5 均线走平，不开仓";
      return;
   }

   ulong externalTicket;
   double externalProfit;
   if(!FindExternalLosingPosition(externalTicket, externalProfit))
   {
      alignStatus = "检测到交叉，但账户没有 EA 外部亏损仓";
      return;
   }

   string reason;
   if(!EntryAllowed(reason))
   {
      alignStatus = "外部亏损仓交叉信号被过滤：" + reason;
      PrintFormat("策略二外部亏损仓交叉开仓被过滤：%s", reason);
      return;
   }
   PrintFormat("策略二触发：外部仓 #%I64u 浮盈（含库存费）=%.2f，M5 趋势=%s",
               externalTicket, externalProfit, currentDir5 > 0 ? "向上" : "向下");
   OpenPosition(MODULE_ALIGN, currentDir5);
   alignStatus = GetPositionDir(MODULE_ALIGN, ticket) != 0
                 ? "外部亏损仓交叉信号，开仓成功"
                 : "条件已满足但开仓未成功，请查看专家日志";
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
   string comment = module == MODULE_CROSS ? "DMI_S1_CONFIRM" : "DMI_S2_EXTLOSS";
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