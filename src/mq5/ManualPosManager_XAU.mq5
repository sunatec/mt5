// ==================================================================
// 【功能说明】ManualPosManager_XAU —— 黄金手动单智能止盈止损托管 EA（纯管理，绝不开新仓）
//
// 核心定位：
//   专治手动开单“固定止盈怕卖飞，追踪/不设止盈又怕 V 反吐光利润”的两难问题。
//   仅接管 Magic == InpManageMagic（默认 0，即手动/移动端单），与 GoldTrend_MeanRev 等 EA 完全隔离。
//
// 核心逻辑：
//   1. 1R 基准与裸单兜底：
//      - 下单时自带 SL：以 |Open - SL| 锁定为该单 1R；未到保本前人工拖改 SL 会自动同步更新 1R。
//      - 手机匆忙开裸单(SL=0)：按 clamp(1.5×M5 ATR, $3, $10) 自动补挂兜底 SL，并受单笔最大亏损 $30 硬帽约束。
//   2. 按“开单是否填 TP”自动识别两套止盈策略：
//      - 模式 A【波段/顺势模式】(TP == 0)：
//        * 浮盈达 1.0R：>=0.02 手自动平仓 50% 落袋 + 剩余底仓移保本(+$1.00)；0.01 手直接移保本。
//        * 保本后启动 1.5×M5 ATR 宽追踪（步长 0.2×ATR）。
//        * 浮盈 >= 2.0R 且同向实时 Z-Score(20) >= 2.5（急拉/急跌脉冲）时，自动收紧至 0.6×M5 ATR 防 V 反。
//      - 模式 B【目标/抄底摸顶模式】(TP > 0)：
//        * 保留原 TP 不删改；进度达 60% 自动移保本(+$1.00)，默认不提前减仓（可开关）。
//        * 进度达 85% 自动收紧止损（至少锁定 50% 目标利润，保留最小呼吸空间防差一点摸 TP 被震出）。
//   3. 严格单调与持久化：
//      - 所有移损只朝有利方向推进，绝不把人工收紧的 SL 往回放宽。
//      - 基于 POSITION_IDENTIFIER 用 GlobalVariable 持久化状态，重启/切周期/部分平仓后不丢基准。
//
// 注意事项：
//   - 建议另开一张 XAUUSDz M5 图表挂载，并开启 MT5 工具栏“算法交易”。
//   - 默认价格阈值（$3~$10 兜底、$1 保本偏移、$1.50 收紧呼吸空间）针对 XAUUSDz 黄金设定。
// ==================================================================
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>

// 位标志定义（存储在 GlobalVariable FLAGS 中）
#define MPM_FLAG_PARTIAL_DONE 1
#define MPM_FLAG_BE_DONE      2
#define MPM_FLAG_TIGHT_DONE   4

// ==================== 1. 监控范围与基础设置 ====================
input group "=== 1. 监控范围与基础设置 ==="
input long            InpManageMagic        = 0;         // 接管的魔术号（0=手动单，不碰其他 EA）
input bool            InpCurrentSymbolOnly  = true;      // 仅监控当前图表品种（推荐 true，专注 XAUUSDz）
input ENUM_TIMEFRAMES InpCalcTimeframe      = PERIOD_M5; // ATR 与 Z-Score 计算周期（默认 M5）
input int             InpATRPeriod          = 14;        // ATR 周期
input int             InpSlippagePts        = 200;       // 允许滑点（点，3位报价下 200点=$0.20）
input bool            InpShowPanel          = true;      // 图表左上角显示托管状态面板
input bool            InpDiagLog            = true;      // 打印关键止盈/移损/同步日志

// ==================== 2. 裸单兜底止损（仅 SL==0 时生效） ====================
input group "=== 2. 裸单兜底止损（仅 SL==0 时生效） ==="
input bool            InpEnableFallbackSL   = true;      // 自动为未设 SL 的裸单补挂兜底止损
input double          InpFallbackSL_ATR     = 1.5;       // 兜底止损距离 = ATR × 倍数
input double          InpFallbackMinSLPrice = 3.00;      // 兜底止损最小价格距离（美元，防太窄秒扫）
input double          InpFallbackMaxSLPrice = 10.00;     // 兜底止损最大价格距离（美元，防极端暴走扛大损）
input double          InpMaxFallbackRiskUSD = 30.0;      // 裸单单笔最大亏损硬帽（USD，0=不限）

// ==================== 3. 模式 A：波段/顺势模式（TP == 0） ====================
input group "=== 3. 模式 A：波段/顺势模式（开单不设 TP） ==="
input double          InpSwingBE_R          = 1.0;       // 触发减半与保本的盈亏比门槛（R）
input bool            InpSwingPartialClose  = true;      // 达到门槛且手数可拆时自动部分平仓
input double          InpPartialClosePct    = 50.0;      // 部分平仓比例（%，默认平一半留一半）
input double          InpBE_OffsetPrice     = 1.00;      // 保本锁利偏移（价格美元，覆盖手续费）
input double          InpSwingTrail_ATR     = 1.5;       // 保本后常规移动止损距离（ATR 倍数）
input double          InpTrailStep_ATR      = 0.2;       // 常规移损最小步长（ATR 倍数）
input int             InpZPeriod            = 20;        // Z-Score 统计周期（SMA + StdDev）
input double          InpTightMinR          = 2.0;       // 触发 Z 收紧的最小浮盈门槛（R）
input double          InpTightZ             = 2.5;       // 同向实时 Z >= 该值收紧移损（<=0 关闭）
input double          InpTightTrail_ATR     = 0.6;       // 脉冲透支状态下的收紧追踪距离（ATR 倍数）

// ==================== 4. 模式 B：目标/抄底摸顶模式（TP > 0） ====================
input group "=== 4. 模式 B：目标/抄底摸顶模式（开单已设 TP） ==="
input double          InpTargetBE_Pct       = 60.0;      // 到达目标距离多少 % 时自动移保本
input bool            InpTargetPartialClose = false;     // 目标单到达保本位时是否也平掉一半（默认 false）
input double          InpTargetTight_Pct    = 85.0;      // 到达目标距离多少 % 时收紧防 V 反
input double          InpTargetLockMin_Pct  = 50.0;      // 85% 收紧阶段至少锁定目标利润的 %
input double          InpTargetMinTightDist = 1.50;      // 85% 收紧阶段保留的最小呼吸空间（美元）

// ==================== 运行时数据结构 ====================
struct SymbolIndCache
{
   string   symbol;
   int      hATR;
   int      hZSMA;
   int      hZSD;
   datetime lastBarTime;
   double   atrVal;
   double   zSma;
   double   zSd;
};

struct FailCooldownItem
{
   long     posId;
   datetime lastFailTime;
};

CTrade            trade;
string            gvPrefix = "";
SymbolIndCache    indCaches[];
FailCooldownItem  failCooldowns[];
datetime          lastCleanupBarTime = 0;

// ==================== 工具与缓存函数 ====================
string SanitizeSymForGV(const string sym)
{
   string s = sym;
   StringReplace(s, ".", "_");
   StringReplace(s, "#", "_");
   StringReplace(s, " ", "_");
   if(StringLen(s) > 12)
      s = StringSubstr(s, 0, 12);
   return s;
}

string GvKey(const string field, const long posId)
{
   return gvPrefix + field + "_" + IntegerToString(posId);
}

int VolumeDigitsFromStep(const double step)
{
   int d = 0;
   double v = step;
   while(d < 8 && MathAbs(v - MathRound(v)) > 1e-7)
   {
      v *= 10.0;
      d++;
   }
   return d;
}

bool IsPosInCooldown(const long posId)
{
   datetime now = TimeLocal();
   for(int i = 0; i < ArraySize(failCooldowns); i++)
   {
      if(failCooldowns[i].posId == posId)
         return (now - failCooldowns[i].lastFailTime < 3);
   }
   return false;
}

void MarkPosFailCooldown(const long posId)
{
   datetime now = TimeLocal();
   for(int i = 0; i < ArraySize(failCooldowns); i++)
   {
      if(failCooldowns[i].posId == posId)
      {
         failCooldowns[i].lastFailTime = now;
         return;
      }
   }
   int n = ArraySize(failCooldowns);
   ArrayResize(failCooldowns, n + 1);
   failCooldowns[n].posId = posId;
   failCooldowns[n].lastFailTime = now;
}

void ClearPosFailCooldown(const long posId)
{
   int n = ArraySize(failCooldowns);
   for(int i = 0; i < n; i++)
   {
      if(failCooldowns[i].posId == posId)
      {
         if(i < n - 1) failCooldowns[i] = failCooldowns[n - 1];
         ArrayResize(failCooldowns, n - 1);
         return;
      }
   }
}

int FindOrCreateIndCache(const string sym)
{
   int n = ArraySize(indCaches);
   for(int i = 0; i < n; i++)
   {
      if(indCaches[i].symbol == sym) return i;
   }

   SymbolIndCache item;
   item.symbol      = sym;
   item.hATR        = iATR(sym, InpCalcTimeframe, InpATRPeriod);
   item.hZSMA       = INVALID_HANDLE;
   item.hZSD        = INVALID_HANDLE;
   item.lastBarTime = 0;
   item.atrVal      = 0.0;
   item.zSma        = 0.0;
   item.zSd         = 0.0;

   if(item.hATR == INVALID_HANDLE)
   {
      PrintFormat("❌ [MPM] 创建 ATR 句柄失败 symbol=%s err=%d", sym, GetLastError());
      return -1;
   }

   if(InpTightZ > 0.0)
   {
      item.hZSMA = iMA(sym, InpCalcTimeframe, InpZPeriod, 0, MODE_SMA, PRICE_CLOSE);
      item.hZSD  = iStdDev(sym, InpCalcTimeframe, InpZPeriod, 0, MODE_SMA, PRICE_CLOSE);
      if(item.hZSMA == INVALID_HANDLE || item.hZSD == INVALID_HANDLE)
      {
         PrintFormat("❌ [MPM] 创建 Z-Score 句柄失败 symbol=%s err=%d", sym, GetLastError());
         if(item.hATR  != INVALID_HANDLE) IndicatorRelease(item.hATR);
         if(item.hZSMA != INVALID_HANDLE) IndicatorRelease(item.hZSMA);
         if(item.hZSD  != INVALID_HANDLE) IndicatorRelease(item.hZSD);
         return -1;
      }
   }

   ArrayResize(indCaches, n + 1);
   indCaches[n] = item;
   return n;
}

bool RefreshSymbolIndicators(const string sym, double &atrOut, double &zSmaOut, double &zSdOut)
{
   atrOut = 0.0; zSmaOut = 0.0; zSdOut = 0.0;
   int idx = FindOrCreateIndCache(sym);
   if(idx < 0) return false;

   datetime curBar = iTime(sym, InpCalcTimeframe, 0);
   bool needRefresh = (indCaches[idx].atrVal <= 0.0) || (curBar != 0 && curBar != indCaches[idx].lastBarTime);

   if(needRefresh)
   {
      double atrBuf[];
      ArraySetAsSeries(atrBuf, true);
      if(CopyBuffer(indCaches[idx].hATR, 0, 1, 1, atrBuf) == 1 &&
         MathIsValidNumber(atrBuf[0]) && atrBuf[0] > 0.0)
      {
         indCaches[idx].atrVal = atrBuf[0];
         if(curBar != 0) indCaches[idx].lastBarTime = curBar;
      }

      if(InpTightZ > 0.0 && indCaches[idx].hZSMA != INVALID_HANDLE && indCaches[idx].hZSD != INVALID_HANDLE)
      {
         double smaBuf[], sdBuf[];
         ArraySetAsSeries(smaBuf, true);
         ArraySetAsSeries(sdBuf, true);
         if(CopyBuffer(indCaches[idx].hZSMA, 0, 1, 1, smaBuf) == 1 &&
            CopyBuffer(indCaches[idx].hZSD, 0, 1, 1, sdBuf) == 1)
         {
            if(MathIsValidNumber(smaBuf[0]) && smaBuf[0] > 0.0 &&
               MathIsValidNumber(sdBuf[0]) && sdBuf[0] > 0.0)
            {
               indCaches[idx].zSma = smaBuf[0];
               indCaches[idx].zSd  = sdBuf[0];
            }
         }
      }
   }

   atrOut  = indCaches[idx].atrVal;
   zSmaOut = indCaches[idx].zSma;
   zSdOut  = indCaches[idx].zSd;
   return (atrOut > 0.0);
}

void ReleaseAllIndCaches()
{
   for(int i = 0; i < ArraySize(indCaches); i++)
   {
      if(indCaches[i].hATR  != INVALID_HANDLE) IndicatorRelease(indCaches[i].hATR);
      if(indCaches[i].hZSMA != INVALID_HANDLE) IndicatorRelease(indCaches[i].hZSMA);
      if(indCaches[i].hZSD  != INVALID_HANDLE) IndicatorRelease(indCaches[i].hZSD);
   }
   ArrayResize(indCaches, 0);
}

// ==================== 持久化状态管理 ====================
bool HasPosMeta(const long posId)
{
   return GlobalVariableCheck(GvKey("R", posId));
}

void SavePosMeta(const long posId, const double rPrice, const double initVol, const double eaSL, const int flags)
{
   GlobalVariableSet(GvKey("R",     posId), rPrice);
   GlobalVariableSet(GvKey("IVOL",  posId), initVol);
   GlobalVariableSet(GvKey("EASL",  posId), eaSL);
   GlobalVariableSet(GvKey("FLAGS", posId), (double)flags);
}

void LoadPosMeta(const long posId, double &rPrice, double &initVol, double &eaSL, int &flags)
{
   rPrice  = (GlobalVariableCheck(GvKey("R",     posId)) ? GlobalVariableGet(GvKey("R",     posId)) : 0.0);
   initVol = (GlobalVariableCheck(GvKey("IVOL",  posId)) ? GlobalVariableGet(GvKey("IVOL",  posId)) : 0.0);
   eaSL    = (GlobalVariableCheck(GvKey("EASL",  posId)) ? GlobalVariableGet(GvKey("EASL",  posId)) : 0.0);
   flags   = (GlobalVariableCheck(GvKey("FLAGS", posId)) ? (int)MathRound(GlobalVariableGet(GvKey("FLAGS", posId))) : 0);
}

void DeletePosMeta(const long posId)
{
   GlobalVariableDel(GvKey("R",     posId));
   GlobalVariableDel(GvKey("IVOL",  posId));
   GlobalVariableDel(GvKey("EASL",  posId));
   GlobalVariableDel(GvKey("FLAGS", posId));
   ClearPosFailCooldown(posId);
}

void CleanupClosedPosMeta()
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
         if(InpCurrentSymbolOnly && PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC) != InpManageMagic) continue;
         if((long)PositionGetInteger(POSITION_IDENTIFIER) == posId)
         {
            alive = true;
            break;
         }
      }
      if(!alive) GlobalVariableDel(name);
   }
}

bool SelectPositionByIdentifier(const long posId, ulong &ticketOut)
{
   ticketOut = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpManageMagic) continue;
      if(InpCurrentSymbolOnly && PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_IDENTIFIER) == posId)
      {
         ticketOut = t;
         return true;
      }
   }
   return false;
}

// ==================== 止损/平仓计算与交易辅助 ====================
double CalcFallbackSLDist(const string sym, const double volume, const double atrVal)
{
   double point     = SymbolInfoDouble(sym, SYMBOL_POINT);
   long   stopsLvl  = SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL);
   long   freezeLvl = SymbolInfoInteger(sym, SYMBOL_TRADE_FREEZE_LEVEL);
   double minDist   = (MathMax(MathMax(stopsLvl, freezeLvl), 0) + 2) * point;

   double dist = atrVal * InpFallbackSL_ATR;
   if(InpFallbackMinSLPrice > 0.0) dist = MathMax(dist, InpFallbackMinSLPrice);
   if(InpFallbackMaxSLPrice > 0.0) dist = MathMin(dist, InpFallbackMaxSLPrice);

   if(InpMaxFallbackRiskUSD > 0.0 && volume > 0.0)
   {
      double tickVal  = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE_LOSS);
      if(tickVal <= 0.0) tickVal = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
      double tickSize = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
      if(tickVal > 0.0 && tickSize > 0.0)
      {
         double usdPerPrice = (tickVal / tickSize) * volume;
         if(usdPerPrice > 0.0)
         {
            double maxRiskDist = InpMaxFallbackRiskUSD / usdPerPrice;
            dist = MathMin(dist, maxRiskDist);
         }
      }
   }

   dist = MathMax(dist, minDist);
   return dist;
}

bool IsFrozenNearMarket(const string sym, const int dir, const double curSL, const double curTP, const double bid, const double ask)
{
   double point     = SymbolInfoDouble(sym, SYMBOL_POINT);
   long   freezeLvl = SymbolInfoInteger(sym, SYMBOL_TRADE_FREEZE_LEVEL);
   if(freezeLvl <= 0) return false;
   double freezeDist = freezeLvl * point;

   if(dir > 0)
   {
      if(curSL > 0.0 && MathAbs(bid - curSL) <= freezeDist) return true;
      if(curTP > 0.0 && MathAbs(curTP - bid) <= freezeDist) return true;
   }
   else
   {
      if(curSL > 0.0 && MathAbs(curSL - ask) <= freezeDist) return true;
      if(curTP > 0.0 && MathAbs(ask - curTP) <= freezeDist) return true;
   }
   return false;
}

bool TryImproveSL(const ulong ticket, const long posId, const string sym, const int dir,
                  const double curSL, const double curTP, const double candSL,
                  const double minImprove, double &appliedSLOut)
{
   appliedSLOut = curSL;
   if(IsPosInCooldown(posId)) return false;

   double point    = SymbolInfoDouble(sym, SYMBOL_POINT);
   int    digits   = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   long   stopsLvl = SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL);
   double minDist  = (MathMax(stopsLvl, 0) + 2) * point;

   double bid = SymbolInfoDouble(sym, SYMBOL_BID);
   double ask = SymbolInfoDouble(sym, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0) return false;
   if(IsFrozenNearMarket(sym, dir, curSL, curTP, bid, ask)) return false;

   double newSL = (dir > 0) ? MathMin(candSL, bid - minDist) : MathMax(candSL, ask + minDist);
   newSL = NormalizeDouble(newSL, digits);

   if(dir > 0)
   {
      if(newSL >= bid - point) return false;
      if(curSL > 0.0 && newSL < curSL + minImprove) return false;
   }
   else
   {
      if(newSL <= ask + point) return false;
      if(curSL > 0.0 && newSL > curSL - minImprove) return false;
   }

   if(curSL > 0.0 && MathAbs(newSL - curSL) < point * 0.5) return false;

   trade.SetExpertMagicNumber((ulong)InpManageMagic);
   trade.SetTypeFillingBySymbol(sym);
   if(trade.PositionModify(ticket, newSL, curTP) &&
      (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_DONE_PARTIAL))
   {
      appliedSLOut = newSL;
      ClearPosFailCooldown(posId);
      return true;
   }

   MarkPosFailCooldown(posId);
   PrintFormat("⚠ [MPM] 修改SL失败 #%I64u (%s) ret=%u %s",
               ticket, sym, trade.ResultRetcode(), trade.ResultRetcodeDescription());
   return false;
}

bool CanSplitVolume(const string sym, const double volume, double &closeVolOut)
{
   closeVolOut = 0.0;
   double volMin  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double volStep = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(volMin <= 0.0 || volStep <= 0.0) return false;
   if(volume < 2.0 * volMin - 1e-9) return false;

   double pct = MathMax(1.0, MathMin(99.0, InpPartialClosePct));
   double rawClose = volume * (pct / 100.0);
   double closeVol = MathFloor((rawClose + 1e-9) / volStep) * volStep;

   if(closeVol < volMin - 1e-9)
      closeVol = volMin;
   if(volume - closeVol < volMin - 1e-9)
      closeVol = MathFloor((volume - volMin + 1e-9) / volStep) * volStep;

   int vDigits = VolumeDigitsFromStep(volStep);
   closeVol = NormalizeDouble(closeVol, vDigits);
   if(closeVol < volMin - 1e-9 || (volume - closeVol) < volMin - 1e-9)
      return false;

   closeVolOut = closeVol;
   return true;
}

bool TryPartialClose(ulong &ticket, const long posId, const string sym, const double closeVol)
{
   if(IsPosInCooldown(posId)) return false;

   trade.SetExpertMagicNumber((ulong)InpManageMagic);
   trade.SetTypeFillingBySymbol(sym);
   if(trade.PositionClosePartial(ticket, closeVol) &&
      (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_DONE_PARTIAL))
   {
      ClearPosFailCooldown(posId);
      // 部分平仓后重新定位持仓 ticket，确保紧接着立刻移保本
      if(!PositionSelectByTicket(ticket))
      {
         ulong newTicket = 0;
         if(SelectPositionByIdentifier(posId, newTicket))
            ticket = newTicket;
      }
      return true;
   }

   MarkPosFailCooldown(posId);
   PrintFormat("⚠ [MPM] 部分平仓失败 #%I64u (%s %.2f手) ret=%u %s",
               ticket, sym, closeVol, trade.ResultRetcode(), trade.ResultRetcodeDescription());
   return false;
}

// ==================== 生命周期函数 ====================
int OnInit()
{
   if(InpATRPeriod < 1 || InpZPeriod < 2 ||
      InpFallbackSL_ATR <= 0.0 || InpSwingTrail_ATR <= 0.0 || InpTightTrail_ATR <= 0.0)
   {
      Print("❌ [MPM] 参数非法：周期或 ATR 倍数必须大于 0");
      return(INIT_PARAMETERS_INCORRECT);
   }

   long acct = AccountInfoInteger(ACCOUNT_LOGIN);
   string symTag = (InpCurrentSymbolOnly ? SanitizeSymForGV(_Symbol) : "ALL");
   gvPrefix = StringFormat("MPM_%I64d_%s_", acct, symTag);

   trade.SetExpertMagicNumber((ulong)InpManageMagic);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);

   if(FindOrCreateIndCache(_Symbol) < 0)
      return(INIT_FAILED);

   double atrInit = 0.0, smaInit = 0.0, sdInit = 0.0;
   RefreshSymbolIndicators(_Symbol, atrInit, smaInit, sdInit);
   CleanupClosedPosMeta();

   PrintFormat("✅ ManualPosManager_XAU v1.00 启动 | Magic=%I64d | 品种=%s | 兜底SL=%.1f×ATR($%.2f~$%.2f, 风控帽$%.0f) | 波段(%.1fR减半+保本+$%.2f, 追踪%.1fATR, Z>=%.1f@%.1fR->%.1fATR) | 目标(%.0f%%保本, %.0f%%收紧)",
               InpManageMagic,
               InpCurrentSymbolOnly ? _Symbol : "全品种",
               InpFallbackSL_ATR, InpFallbackMinSLPrice, InpFallbackMaxSLPrice, InpMaxFallbackRiskUSD,
               InpSwingBE_R, InpBE_OffsetPrice, InpSwingTrail_ATR, InpTightZ, InpTightMinR, InpTightTrail_ATR,
               InpTargetBE_Pct, InpTargetTight_Pct);
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   ReleaseAllIndCaches();
   if(InpShowPanel) Comment("");
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(HistoryDealSelect(trans.deal))
   {
      ENUM_DEAL_ENTRY ent = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
      if(ent == DEAL_ENTRY_OUT || ent == DEAL_ENTRY_OUT_BY)
         CleanupClosedPosMeta();
   }
}

void OnTick()
{
   datetime curChartBar = iTime(_Symbol, InpCalcTimeframe, 0);
   if(curChartBar != 0 && curChartBar != lastCleanupBarTime)
   {
      lastCleanupBarTime = curChartBar;
      CleanupClosedPosMeta();
   }

   string panelRows = "";
   int managedCount = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpManageMagic) continue;

      string sym = PositionGetString(POSITION_SYMBOL);
      if(InpCurrentSymbolOnly && sym != _Symbol) continue;

      long   posId   = (long)PositionGetInteger(POSITION_IDENTIFIER);
      int    dir     = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
      double open    = PositionGetDouble(POSITION_PRICE_OPEN);
      double volume  = PositionGetDouble(POSITION_VOLUME);
      double curSL   = PositionGetDouble(POSITION_SL);
      double curTP   = PositionGetDouble(POSITION_TP);
      double curSwap = PositionGetDouble(POSITION_SWAP);
      double curProf = PositionGetDouble(POSITION_PROFIT);

      double point   = SymbolInfoDouble(sym, SYMBOL_POINT);
      int    digits  = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
      double bid     = SymbolInfoDouble(sym, SYMBOL_BID);
      double ask     = SymbolInfoDouble(sym, SYMBOL_ASK);
      if(point <= 0.0 || bid <= 0.0 || ask <= 0.0) continue;

      double atrVal = 0.0, zSma = 0.0, zSd = 0.0;
      if(!RefreshSymbolIndicators(sym, atrVal, zSma, zSd)) continue;

      double fallbackDist = CalcFallbackSLDist(sym, volume, atrVal);

      // ---------- 1. 初始化建档 / 裸单兜底 / 人工拖改 1R 同步 ----------
      double rPrice = 0.0, initVol = volume, savedEaSL = 0.0;
      int    flags  = 0;

      if(!HasPosMeta(posId))
      {
         if(curSL <= 0.0)
         {
            if(InpEnableFallbackSL)
            {
               if(!IsPosInCooldown(posId) && !IsFrozenNearMarket(sym, dir, curSL, curTP, bid, ask))
               {
                  double minDist = (MathMax(SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL), 0) + 2) * point;
                  double rawFB   = (dir > 0) ? (open - fallbackDist) : (open + fallbackDist);
                  double fbSL    = (dir > 0) ? MathMin(rawFB, bid - minDist) : MathMax(rawFB, ask + minDist);
                  fbSL = NormalizeDouble(fbSL, digits);

                  trade.SetExpertMagicNumber((ulong)InpManageMagic);
                  trade.SetTypeFillingBySymbol(sym);
                  if(trade.PositionModify(ticket, fbSL, curTP) &&
                     (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_DONE_PARTIAL))
                  {
                     ClearPosFailCooldown(posId);
                     curSL = fbSL;
                     rPrice = MathMax(MathAbs(open - fbSL), point);
                     SavePosMeta(posId, rPrice, volume, fbSL, 0);
                     if(InpDiagLog)
                        PrintFormat("🛡 [MPM] 裸单自动补挂兜底SL #%I64u (%s %s %.2f手) SL=%.*f (1R=$%.2f)",
                                    ticket, sym, dir > 0 ? "多" : "空", volume, digits, fbSL, rPrice);
                  }
                  else
                  {
                     MarkPosFailCooldown(posId);
                     PrintFormat("⚠ [MPM] 裸单补挂SL失败 #%I64u ret=%u %s",
                                 ticket, trade.ResultRetcode(), trade.ResultRetcodeDescription());
                     rPrice = fallbackDist; // 暂用参考 1R 供面板显示
                  }
               }
               else
               {
                  rPrice = fallbackDist;
               }
            }
            else
            {
               rPrice = fallbackDist; // 未开启兜底 SL 时，以 ATR 距离作为参考 1R
            }
         }
         else
         {
            bool slOnLossSide = (dir > 0) ? (curSL < open - point) : (curSL > open + point);
            if(slOnLossSide)
            {
               rPrice = MathAbs(open - curSL);
               flags  = 0;
            }
            else
            {
               // 挂载 EA 前用户已手动移至保本/盈利侧
               rPrice = fallbackDist;
               flags  = MPM_FLAG_BE_DONE;
            }
            SavePosMeta(posId, rPrice, volume, curSL, flags);
            if(InpDiagLog)
               PrintFormat("📌 [MPM] 接管手动单 #%I64u (%s %s %.2f手) | 模式=%s | 1R=$%.2f",
                           ticket, sym, dir > 0 ? "多" : "空", volume,
                           (curTP > 0.0 ? "目标单" : "波段单"), rPrice);
         }
      }
      else
      {
         LoadPosMeta(posId, rPrice, initVol, savedEaSL, flags);
         if(rPrice <= 0.0) rPrice = fallbackDist;

         // 尚未进入保本/减半阶段前，若用户手动拖改亏损侧 SL，同步更新 1R
         bool beforeProtection = ((flags & (MPM_FLAG_BE_DONE | MPM_FLAG_PARTIAL_DONE)) == 0);
         bool slOnLossSide     = (dir > 0) ? (curSL > 0.0 && curSL < open - point)
                                           : (curSL > 0.0 && curSL > open + point);
         if(beforeProtection && slOnLossSide && MathAbs(curSL - savedEaSL) > 2.0 * point)
         {
            rPrice = MathAbs(open - curSL);
            SavePosMeta(posId, rPrice, initVol, curSL, flags);
            if(InpDiagLog)
               PrintFormat("🔄 [MPM] 检测到人工调整SL #%I64u -> 同步更新 1R=$%.2f (SL=%.*f)",
                           ticket, rPrice, digits, curSL);
         }
      }

      // ---------- 2. 计算当前浮盈与状态 ----------
      double profitDist = (dir > 0) ? (bid - open) : (open - ask);
      double curR       = (rPrice > 0.0) ? (profitDist / rPrice) : 0.0;
      double step       = MathMax(atrVal * InpTrailStep_ATR, point);
      string modeLabel  = "";
      string stageLabel = "";

      // ---------- 3. 分模式止盈/移损管理 ----------
      if(curTP <= 0.0)
      {
         // === 模式 A：波段/顺势模式 ===
         modeLabel = "波段";
         if(curR >= InpSwingBE_R)
         {
            // 3.1 达到 1.0R 尝试平半仓（仅当未平半且可拆分）
            double closeVol = 0.0;
            if(InpSwingPartialClose && (flags & MPM_FLAG_PARTIAL_DONE) == 0 && CanSplitVolume(sym, volume, closeVol))
            {
               if(TryPartialClose(ticket, posId, sym, closeVol))
               {
                  flags |= MPM_FLAG_PARTIAL_DONE;
                  SavePosMeta(posId, rPrice, initVol, curSL, flags);
                  if(InpDiagLog)
                     PrintFormat("💰 [MPM-波段] #%I64u 达 %.2fR，已自动平半 %.2f 手落袋",
                                 ticket, curR, closeVol);

                  if(PositionSelectByTicket(ticket))
                  {
                     volume  = PositionGetDouble(POSITION_VOLUME);
                     curSL   = PositionGetDouble(POSITION_SL);
                     curTP   = PositionGetDouble(POSITION_TP);
                     curSwap = PositionGetDouble(POSITION_SWAP);
                     curProf = PositionGetDouble(POSITION_PROFIT);
                  }
               }
            }

            // 3.2 计算保本位 + ATR 追踪位 + Z-Score 急拉收紧
            double beSL = (dir > 0) ? (open + InpBE_OffsetPrice) : (open - InpBE_OffsetPrice);
            double trailDist = atrVal * InpSwingTrail_ATR;
            double zLive = 0.0;
            bool   tightened = false;

            if(InpTightZ > 0.0 && zSd > 0.0 && curR >= InpTightMinR)
            {
               zLive = (dir > 0) ? ((bid - zSma) / zSd) : ((zSma - ask) / zSd);
               if(zLive >= InpTightZ)
               {
                  trailDist = atrVal * InpTightTrail_ATR;
                  tightened = true;
               }
            }

            double trailSL = (dir > 0) ? (bid - trailDist) : (ask + trailDist);
            double candSL  = (dir > 0) ? MathMax(beSL, trailSL) : MathMin(beSL, trailSL);

            bool firstBE    = ((flags & MPM_FLAG_BE_DONE) == 0);
            bool firstTight = (tightened && (flags & MPM_FLAG_TIGHT_DONE) == 0);
            double minImprove = (firstBE || firstTight) ? point : step;

            double appliedSL = curSL;
            if(TryImproveSL(ticket, posId, sym, dir, curSL, curTP, candSL, minImprove, appliedSL))
            {
               curSL = appliedSL;
               bool slPastOpen = (dir > 0) ? (curSL >= open - point) : (curSL <= open + point);
               if(slPastOpen) flags |= MPM_FLAG_BE_DONE;
               if(tightened)  flags |= MPM_FLAG_TIGHT_DONE;
               SavePosMeta(posId, rPrice, initVol, curSL, flags);

               if(InpDiagLog)
                  PrintFormat("🔒 [MPM-波段] #%I64u %s%s SL -> %.*f (浮盈 %.2fR)",
                              ticket,
                              firstBE ? "[移保本]" : "[移损]",
                              tightened ? StringFormat("[Z=%.2f收紧]", zLive) : "",
                              digits, curSL, curR);
            }
         }

         if((flags & MPM_FLAG_TIGHT_DONE) != 0)
            stageLabel = ((flags & MPM_FLAG_PARTIAL_DONE) != 0) ? "已减半+Z收紧" : "Z收紧追踪";
         else if((flags & MPM_FLAG_BE_DONE) != 0)
            stageLabel = ((flags & MPM_FLAG_PARTIAL_DONE) != 0) ? "已减半+宽追踪" : "保本宽追踪";
         else
            stageLabel = StringFormat("待%.1fR触发", InpSwingBE_R);
      }
      else
      {
         // === 模式 B：目标/抄底摸顶模式（已填 TP） ===
         double tpDist = (dir > 0) ? (curTP - open) : (open - curTP);
         double progressPct = (tpDist > point) ? (profitDist / tpDist * 100.0) : 0.0;
         modeLabel = StringFormat("目标(%.0f%%)", MathMax(0.0, progressPct));

         if(tpDist > point && progressPct >= InpTargetBE_Pct)
         {
            // 可选目标单提前平半
            double closeVol = 0.0;
            if(InpTargetPartialClose && (flags & MPM_FLAG_PARTIAL_DONE) == 0 && CanSplitVolume(sym, volume, closeVol))
            {
               if(TryPartialClose(ticket, posId, sym, closeVol))
               {
                  flags |= MPM_FLAG_PARTIAL_DONE;
                  SavePosMeta(posId, rPrice, initVol, curSL, flags);
                  if(InpDiagLog)
                     PrintFormat("💰 [MPM-目标] #%I64u 进度 %.0f%%，已自动平半 %.2f 手",
                                 ticket, progressPct, closeVol);

                  if(PositionSelectByTicket(ticket))
                  {
                     volume  = PositionGetDouble(POSITION_VOLUME);
                     curSL   = PositionGetDouble(POSITION_SL);
                     curTP   = PositionGetDouble(POSITION_TP);
                     curSwap = PositionGetDouble(POSITION_SWAP);
                     curProf = PositionGetDouble(POSITION_PROFIT);
                     tpDist  = (dir > 0) ? (curTP - open) : (open - curTP);
                  }
               }
            }

            double safeBeOff = MathMin(InpBE_OffsetPrice, MathMax(0.0, tpDist * 0.3));
            double beSL      = (dir > 0) ? (open + safeBeOff) : (open - safeBeOff);
            double candSL    = beSL;
            bool   isTight   = (progressPct >= InpTargetTight_Pct);

            if(isTight)
            {
               double remToTP   = MathMax(0.0, tpDist - profitDist);
               double tightDist = MathMin(atrVal * InpTightTrail_ATR, MathMax(remToTP * 1.5, InpTargetMinTightDist));
               double trailSL   = (dir > 0) ? (bid - tightDist) : (ask + tightDist);
               double floorSL   = (dir > 0)
                                  ? (open + tpDist * (InpTargetLockMin_Pct / 100.0))
                                  : (open - tpDist * (InpTargetLockMin_Pct / 100.0));
               candSL = (dir > 0) ? MathMax(MathMax(beSL, floorSL), trailSL)
                                  : MathMin(MathMin(beSL, floorSL), trailSL);
            }

            bool firstBE    = ((flags & MPM_FLAG_BE_DONE) == 0);
            bool firstTight = (isTight && (flags & MPM_FLAG_TIGHT_DONE) == 0);
            double minImprove = (firstBE || firstTight) ? point : step;

            double appliedSL = curSL;
            if(TryImproveSL(ticket, posId, sym, dir, curSL, curTP, candSL, minImprove, appliedSL))
            {
               curSL = appliedSL;
               bool slPastOpen = (dir > 0) ? (curSL >= open - point) : (curSL <= open + point);
               if(slPastOpen) flags |= MPM_FLAG_BE_DONE;
               if(isTight)    flags |= MPM_FLAG_TIGHT_DONE;
               SavePosMeta(posId, rPrice, initVol, curSL, flags);

               if(InpDiagLog)
                  PrintFormat("🎯 [MPM-目标] #%I64u 进度 %.0f%% -> %s SL=%.*f",
                              ticket, progressPct,
                              isTight ? "[防V反收紧]" : "[移保本]",
                              digits, curSL);
            }
         }

         if((flags & MPM_FLAG_TIGHT_DONE) != 0)
            stageLabel = "近TP防V反收紧";
         else if((flags & MPM_FLAG_BE_DONE) != 0)
            stageLabel = "已保本冲TP";
         else
            stageLabel = StringFormat("待%.0f%%保本", InpTargetBE_Pct);
      }

      // ---------- 4. 拼装面板行 ----------
      managedCount++;
      if(InpShowPanel)
      {
         double netEst = curProf + curSwap;
         panelRows += StringFormat("#%I64u %s %.2f手 | %s | 1R=$%.2f | 浮盈:%+.2fR (%+.2f$) | %s\n",
                                   ticket,
                                   dir > 0 ? "多" : "空",
                                   volume,
                                   modeLabel,
                                   rPrice,
                                   curR,
                                   netEst,
                                   stageLabel);
      }
   }

   if(InpShowPanel)
   {
      double chartAtr = 0.0, chartSma = 0.0, chartSd = 0.0;
      RefreshSymbolIndicators(_Symbol, chartAtr, chartSma, chartSd);

      string header = StringFormat("=== 手动单智能托管 (ManualPosManager_XAU v1.00) ===\n"
                                   "监控: Magic=%I64d (%s) | %s ATR(%d)=$%.2f | Z基准=%.2f(±%.2f)\n"
                                   "------------------------------------------------------------\n",
                                   InpManageMagic,
                                   InpCurrentSymbolOnly ? _Symbol : "全品种",
                                   EnumToString(InpCalcTimeframe),
                                   InpATRPeriod, chartAtr, chartSma, chartSd);
      if(managedCount == 0)
         Comment(header + StringFormat("当前无 Magic=%I64d 手动持仓（待命监控中，不干扰其他 EA）", InpManageMagic));
      else
         Comment(header + panelRows);
   }
}
//+------------------------------------------------------------------+
