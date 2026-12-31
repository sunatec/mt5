// ==================================================================
// 【功能说明】GoldSwingDonchian —— 黄金 H1 唐奇安波段突破策略 正式实盘版 v1.00
//
// 架构（与 GoldAsiaORB / GoldSqueeze 独立 Magic 并行，默认 0.01 手，推荐 $1,000+ 本金）：
//   1. 突破入场：H1 收盘价突破过去 20 根已收盘 H1 高/低点（严格 shift >= 1，零未来函数）
//   2. 宏观过滤：默认顺昨日已收盘 D1 EMA(50) 趋势锚（shift=1）
//   3. 出场风控：2.0×ATR14 初始硬止损 + 反向唐奇安(10)收盘离场 +
//      收盘判定 1.2R 保本(+0.10×ATR) 与 2.5×ATR 追踪（大幅消除盘中毛刺假洗盘）+ 可选周五强平
//   4. 运维保护：复用硬编码授权、MT5 原生经济日历避险、手动预约暂停、GlobalVariable 持久化 entryATR
// ==================================================================
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>

enum ENUM_ANCHOR_MODE
{
   ANCHOR_OFF = 0, // 关闭宏观趋势锚
   ANCHOR_H4  = 1, // H4 EMA 趋势锚
   ANCHOR_D1  = 2  // D1 EMA 趋势锚（默认）
};

enum ENUM_NEWS_POS_ACTION
{
   NEWS_POS_KEEP              = 0, // 仅禁新开仓（保留旧单继续保护）
   NEWS_POS_CLOSE_UNPROTECTED = 1, // 事件前平掉未保本持仓（已锁盈旧单保留）
   NEWS_POS_CLOSE_ALL         = 2  // 事件前全部平仓（彻底空仓过事件）
};

enum ENUM_AUTH_STATUS
{
   AUTH_OK            = 0,
   AUTH_PENDING_LOGIN = 1,
   AUTH_DENIED        = 2
};

struct NewsEventCache
{
   ulong    valueId;
   datetime eventTime;
   datetime blockStart;
   datetime blockEnd;
   datetime closeStart;
   string   name;
   string   currency;
   bool     isFOMC;
};

// ==================== 0. 授权配置（硬编码，仅分发编译后的 .ex5） ====================
const long     AUTH_ALLOWED_ACCOUNTS[] = { 232917769, 419251617 };
const string   AUTH_ALLOWED_BROKER     = "Exness";
const datetime AUTH_EXPIRE_TIME        = D'2027.03.18 23:59:59';
const bool     AUTH_ALLOW_TESTER       = false;

// ==================== 1. 总控与风控 ====================
input group "=== 1. 总控与风控 ==="
input double           InpLots            = 0.01;     // 固定下单手数（推荐 $1,000+ 本金）
input double           InpMaxSpreadUSD    = 0.50;     // 最大点差（美元，0=不限）
input int              InpSlippagePts     = 200;      // 允许滑点（点，3位报价下200点=$0.20）
input bool             InpFridayClose     = false;    // 周五强平开关（波段默认关闭）
input string           InpFridayCloseTime = "21:30";  // 周五强平时间（服务器时间）
input long             InpMagicNum        = 20261222; // EA 魔术号（与 ORB/Squeeze 隔离）

// ==================== 2. H1 唐奇安突破核心参数（高原中心 pl_don_bar） ====================
input group "=== 2. H1 唐奇安通道突破 ==="
input int              InpDonEntry        = 20;       // 突破入场通道周期（H1 已收盘K线数）
input int              InpDonExit         = 10;       // 反向离场通道周期（0=关闭）
input ENUM_ANCHOR_MODE InpAnchorMode      = ANCHOR_D1; // 宏观趋势锚模式（默认 D1）
input int              InpAnchorEMAPeriod = 50;       // 宏观锚 EMA 周期

// ==================== 3. 止损、止盈、保本与收盘移损 ====================
input group "=== 3. 止损 / 止盈 / 保本 / 移损 ==="
input int              InpATRPeriod       = 14;       // H1 ATR 周期（止损与移损尺度）
input double           InpSL_ATR          = 2.0;      // 初始止损（ATR 倍数，即 1R）
input double           InpTP_R            = 0.0;      // 固定止盈（1R 倍数，0=不设）
input double           InpBE_R            = 1.2;      // 保本触发（1R 倍数，<=0关闭）
input double           InpBE_OffsetATR    = 0.10;     // 保本锁盈偏移（ATR 倍数）
input double           InpTrailStart_R    = 1.2;      // 追踪移损启动门槛（1R 倍数）
input double           InpTrail_ATR       = 2.5;      // 追踪移损距离（ATR 倍数，<=0关闭）
input double           InpTrailStep_ATR   = 0.20;     // 移损最小步长（ATR 倍数）
input bool             InpTrailOnBarClose = true;     // true=H1收盘判定保本/移损（默认，抗毛刺且M1/Tick误差<9%）

// ==================== 4. 重大事件避险（日历自动 + 手动预约） ====================
input group "=== 4. 重大事件避险 ==="
input bool                 InpEnableNewsFilter     = true;     // 启用MT5原生经济日历自动避险（实盘生效，回测跳过）
input string               InpNewsCurrency         = "USD";    // 监控货币（逗号分隔）
input bool                 InpNewsHighOnly         = true;     // 仅过滤高重要性(3星)事件
input string               InpNewsKeywords         = "FOMC,Fed Interest Rate,CPI,Nonfarm Payrolls,Non-Farm Payrolls,PCE Price";
input int                  InpNewsBeforeMin        = 360;      // 事件前禁开新仓分钟数（360=6小时）
input int                  InpNewsAfterMin         = 90;       // 普通事件后禁开新仓分钟数
input int                  InpNewsFOMCAfterMin     = 180;      // FOMC/利率决议后禁开新仓分钟数
input ENUM_NEWS_POS_ACTION InpNewsPosAction        = NEWS_POS_CLOSE_UNPROTECTED;
input int                  InpNewsCloseBeforeMin   = 15;       // 事件前平仓避险分钟数
input string               InpCustomPauseStart     = "";       // 手动预约暂停开始（YYYY.MM.DD HH:MM）
input string               InpCustomPauseEnd       = "";       // 手动预约暂停结束（YYYY.MM.DD HH:MM）
input int                  InpCustomPauseUTCOffset = 8;        // 手动预约时间时区（8=北京时间）
input ENUM_NEWS_POS_ACTION InpCustomPausePosAction = NEWS_POS_CLOSE_UNPROTECTED;

// ==================== 5. 诊断日志 ====================
input group "=== 5. 诊断日志 ==="
input bool             InpDiagLog         = true;     // 打印突破与移损诊断日志

// ==================== 全局运行时状态 ====================
CTrade          trade;
int             hATR14             = INVALID_HANDLE;
int             hAnchorEMA         = INVALID_HANDLE;
ENUM_TIMEFRAMES anchorTF           = PERIOD_D1;
datetime        lastH1BarTime      = 0;
int             friCloseMin        = 0;
string          gvPrefix           = "";

NewsEventCache  newsEvents[];
datetime        lastNewsFetchTime   = 0;
bool            newsFetchFailedOnce = false;
string          lastNewsDigest      = "";
bool            customPauseEnabled  = false;
datetime        customPauseStart    = 0;
datetime        customPauseEnd      = 0;
bool            wasInNewsPause      = false;
long            loggedProtectedPid  = 0;

bool            g_AuthPassed        = false;
bool            g_AuthRemoved       = false;
bool            g_AuthLogged        = false;

// ==================== 基础时间与工具函数 ====================
int ParseHHMM(const string s)
{
   string parts[];
   if(StringSplit(s, ':', parts) != 2) return -1;
   int h = (int)StringToInteger(parts[0]);
   int m = (int)StringToInteger(parts[1]);
   if(h < 0 || h > 23 || m < 0 || m > 59) return -1;
   return h * 60 + m;
}

bool IsFridayCloseTime()
{
   if(!InpFridayClose) return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return (dt.day_of_week == 5 && dt.hour * 60 + dt.min >= friCloseMin);
}

datetime GetNowUTC()
{
   if(MQLInfoInteger(MQL_TESTER)) return TimeCurrent();
   datetime g = TimeGMT();
   return (g > 0 ? g : TimeCurrent());
}

datetime GetNowServer()
{
   if(MQLInfoInteger(MQL_TESTER)) return TimeCurrent();
   datetime s = TimeTradeServer();
   return (s > 0 ? s : TimeCurrent());
}

string FormatServerTimeAsBJ(const datetime srvTime)
{
   int diffSec = (int)(GetNowUTC() - GetNowServer());
   diffSec = (int)MathRound((double)diffSec / 1800.0) * 1800;
   datetime bj = srvTime + diffSec + 8 * 3600;
   return TimeToString(bj, TIME_DATE | TIME_MINUTES) + " BJ";
}

bool ParseDateTimeFlexible(const string raw, datetime &outTime)
{
   outTime = 0;
   string s = raw;
   StringTrimLeft(s);
   StringTrimRight(s);
   if(s == "") return false;
   StringReplace(s, "-", ".");
   StringReplace(s, "/", ".");
   if(StringLen(s) < 15 || StringFind(s, " ") < 8 || StringFind(s, ":") < 11) return false;
   datetime dt = StringToTime(s);
   if(dt < D'2020.01.01 00:00') return false;
   outTime = dt;
   return true;
}

bool MatchesCsvToken(const string text, const string csvList, const bool exactMatch)
{
   string uText = text;
   StringTrimLeft(uText);
   StringTrimRight(uText);
   StringToUpper(uText);

   string parts[];
   int n = StringSplit(csvList, ',', parts);
   int validCnt = 0;
   for(int i = 0; i < n; i++)
   {
      string tok = parts[i];
      StringTrimLeft(tok);
      StringTrimRight(tok);
      if(tok == "") continue;
      validCnt++;
      StringToUpper(tok);
      if(exactMatch)
      {
         if(uText == tok) return true;
      }
      else
      {
         if(StringFind(uText, tok) >= 0) return true;
      }
   }
   return (validCnt == 0);
}

bool IsFOMCEventName(const string evName)
{
   string u = evName;
   StringToUpper(u);
   return (StringFind(u, "FOMC") >= 0 || StringFind(u, "FED INTEREST RATE") >= 0);
}

string AnchorName()
{
   if(InpAnchorMode == ANCHOR_H4) return StringFormat("H4_EMA%d", InpAnchorEMAPeriod);
   if(InpAnchorMode == ANCHOR_D1) return StringFormat("D1_EMA%d", InpAnchorEMAPeriod);
   return "OFF";
}

double HighestHighH1(const int startShift, const int count)
{
   double hh = -DBL_MAX;
   for(int i = startShift; i < startShift + count; i++)
   {
      double v = iHigh(_Symbol, PERIOD_H1, i);
      if(v > hh) hh = v;
   }
   return hh;
}

double LowestLowH1(const int startShift, const int count)
{
   double ll = DBL_MAX;
   for(int i = startShift; i < startShift + count; i++)
   {
      double v = iLow(_Symbol, PERIOD_H1, i);
      if(v < ll) ll = v;
   }
   return ll;
}

// ==================== 全局变量持久化（持仓 entryATR） ====================
string GvATRKey(const long posId) { return gvPrefix + "ATR_" + IntegerToString(posId); }

void SavePosATR(const long posId, const double atrVal)
{
   if(posId > 0 && atrVal > 0.0)
      GlobalVariableSet(GvATRKey(posId), atrVal);
}

double LoadPosATR(const long posId)
{
   string k = GvATRKey(posId);
   if(posId > 0 && GlobalVariableCheck(k))
      return GlobalVariableGet(k);
   return 0.0;
}

void DeletePosATR(const long posId)
{
   if(posId > 0)
      GlobalVariableDel(GvATRKey(posId));
}

void CleanupGlobals()
{
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringFind(name, gvPrefix + "ATR_") != 0) continue;
      string idStr = StringSubstr(name, StringLen(gvPrefix + "ATR_"));
      long posId = StringToInteger(idStr);
      bool alive = false;
      for(int p = PositionsTotal() - 1; p >= 0; p--)
      {
         ulong tk = PositionGetTicket(p);
         if(tk == 0 || !PositionSelectByTicket(tk)) continue;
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

// ==================== 经济日历避险 ====================
void RefreshNewsCalendar(const bool forceLog = false)
{
   if(!InpEnableNewsFilter || MQLInfoInteger(MQL_TESTER))
   {
      ArrayResize(newsEvents, 0);
      return;
   }

   datetime nowUtc = GetNowUTC();
   if(!forceLog && lastNewsFetchTime > 0)
   {
      int interval = (newsFetchFailedOnce || ArraySize(newsEvents) == 0) ? 120 : 1800;
      if(nowUtc - lastNewsFetchTime < interval) return;
   }
   lastNewsFetchTime = nowUtc;

   datetime nowSrv   = GetNowServer();
   datetime fromTime = nowSrv - 6 * 3600;
   datetime toTime   = nowSrv + 48 * 3600;

   MqlCalendarValue vals[];
   ResetLastError();
   int cnt = CalendarValueHistory(vals, fromTime, toTime);
   if(cnt <= 0)
   {
      int err = GetLastError();
      ArrayResize(newsEvents, 0);
      if(err != 0)
      {
         if(!newsFetchFailedOnce || forceLog)
            PrintFormat("⚠ [NEWS] 读取MT5经济日历失败 err=%d（将在2分钟后重试）", err);
         newsFetchFailedOnce = true;
      }
      else if(forceLog)
      {
         Print("📅 [NEWS] 经济日历已连通，当前前后48h内无原始事件记录");
      }
      return;
   }

   newsFetchFailedOnce = false;
   NewsEventCache tmp[];
   int tmpCnt = 0;

   int beforeMin = MathMax(0, InpNewsBeforeMin);
   int baseAfter = MathMax(0, InpNewsAfterMin);
   int fomcAfter = MathMax(baseAfter, MathMax(0, InpNewsFOMCAfterMin));
   int closeMin  = MathMax(0, InpNewsCloseBeforeMin);

   for(int i = 0; i < cnt; i++)
   {
      MqlCalendarEvent ev;
      MqlCalendarCountry country;
      if(!CalendarEventById(vals[i].event_id, ev)) continue;
      if(!CalendarCountryById(ev.country_id, country)) continue;
      if(!MatchesCsvToken(country.currency, InpNewsCurrency, true)) continue;
      if(InpNewsHighOnly && ev.importance != CALENDAR_IMPORTANCE_HIGH) continue;
      if(!MatchesCsvToken(ev.name, InpNewsKeywords, false)) continue;

      bool fomc     = IsFOMCEventName(ev.name);
      int  afterMin = (fomc ? fomcAfter : baseAfter);

      NewsEventCache item;
      item.valueId    = vals[i].id;
      item.eventTime  = vals[i].time;
      item.blockStart = vals[i].time - beforeMin * 60;
      item.blockEnd   = vals[i].time + afterMin * 60;
      item.closeStart = vals[i].time - closeMin * 60;
      item.name       = ev.name;
      item.currency   = country.currency;
      item.isFOMC     = fomc;

      ArrayResize(tmp, tmpCnt + 1);
      tmp[tmpCnt] = item;
      tmpCnt++;
   }

   for(int i = 0; i < tmpCnt - 1; i++)
   {
      for(int j = i + 1; j < tmpCnt; j++)
      {
         if(tmp[j].eventTime < tmp[i].eventTime)
         {
            NewsEventCache swapItem = tmp[i];
            tmp[i] = tmp[j];
            tmp[j] = swapItem;
         }
      }
   }

   ArrayResize(newsEvents, tmpCnt);
   string digest = "";
   for(int i = 0; i < tmpCnt; i++)
   {
      newsEvents[i] = tmp[i];
      digest += StringFormat("%I64u@%I64d;", tmp[i].valueId, (long)tmp[i].eventTime);
   }

   if(forceLog || digest != lastNewsDigest)
   {
      lastNewsDigest = digest;
      if(tmpCnt == 0)
         PrintFormat("📅 [NEWS] 经济日历已连通（扫描%d条），未来48h无匹配避险事件", cnt);
      else
         PrintFormat("📅 [NEWS] 已加载未来48h避险事件(%d条，扫描%d条)", tmpCnt, cnt);
   }
}

bool IsEntryBlockedByNews(string &reasonOut)
{
   reasonOut = "";
   datetime nowSrv = GetNowServer();
   int n = ArraySize(newsEvents);
   for(int i = 0; i < n; i++)
   {
      if(nowSrv >= newsEvents[i].blockStart && nowSrv <= newsEvents[i].blockEnd)
      {
         if(nowSrv < newsEvents[i].eventTime)
         {
            int rem = (int)MathCeil((double)(newsEvents[i].eventTime - nowSrv) / 60.0);
            reasonOut = StringFormat("事件避险[%s, %dm后公布, 禁开至%s]",
                                     newsEvents[i].name, rem, FormatServerTimeAsBJ(newsEvents[i].blockEnd));
         }
         else
         {
            int rem = (int)MathCeil((double)(newsEvents[i].blockEnd - nowSrv) / 60.0);
            reasonOut = StringFormat("事件后冷静[%s, 剩%dm恢复]", newsEvents[i].name, rem);
         }
         return true;
      }
   }

   if(customPauseEnabled)
   {
      datetime nowCustom = GetNowUTC() + InpCustomPauseUTCOffset * 3600;
      if(nowCustom >= customPauseStart && nowCustom < customPauseEnd)
      {
         int rem = (int)MathCeil((double)(customPauseEnd - nowCustom) / 60.0);
         reasonOut = StringFormat("手动预约暂停(剩%dm, 至%s UTC%+d)",
                                  rem, TimeToString(customPauseEnd, TIME_DATE | TIME_MINUTES), InpCustomPauseUTCOffset);
         return true;
      }
   }
   return false;
}

// ==================== 持仓查询与管理 ====================
int GetOpenPosition(ulong &ticketOut, long &posIdOut)
{
   ticketOut = 0; posIdOut = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      ticketOut = t;
      posIdOut  = (long)PositionGetInteger(POSITION_IDENTIFIER);
      return (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   }
   return 0;
}

bool IsPositionProtected(const ulong ticket)
{
   if(!PositionSelectByTicket(ticket)) return false;
   double open = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl   = PositionGetDouble(POSITION_SL);
   long   pt   = PositionGetInteger(POSITION_TYPE);
   if(sl <= 0.0) return false;
   return (pt == POSITION_TYPE_BUY) ? (sl >= open) : (sl <= open);
}

bool CloseOurPosition(const string reasonTag)
{
   ulong t = 0; long pid = 0;
   if(GetOpenPosition(t, pid) == 0) return true;
   if(trade.PositionClose(t) && trade.ResultRetcode() == TRADE_RETCODE_DONE)
   {
      DeletePosATR(pid);
      PrintFormat("⏹ [DON] 已平仓 #%I64u (%s)", t, reasonTag);
      return true;
   }
   PrintFormat("❌ [DON] 平仓失败 #%I64u (%s) retcode=%u %s",
               t, reasonTag, trade.ResultRetcode(), trade.ResultRetcodeDescription());
   return false;
}

void ManageNewsProtectionAndStatus()
{
   RefreshNewsCalendar(false);

   string pauseReason = "";
   bool inPause = IsEntryBlockedByNews(pauseReason);
   if(inPause && !wasInNewsPause)
   {
      PrintFormat("⏸ [NEWS] 进入避险暂停：%s", pauseReason);
      wasInNewsPause = true;
   }
   else if(!inPause && wasInNewsPause)
   {
      Print("▶ [NEWS] 避险暂停结束，恢复正常开仓监听");
      wasInNewsPause = false;
      loggedProtectedPid = 0;
   }

   ulong t = 0; long pid = 0;
   if(GetOpenPosition(t, pid) == 0) return;

   ENUM_NEWS_POS_ACTION activeAction = NEWS_POS_KEEP;
   string triggerDesc = "";
   datetime nowSrv = GetNowServer();

   if(InpNewsPosAction != NEWS_POS_KEEP)
   {
      int n = ArraySize(newsEvents);
      for(int i = 0; i < n; i++)
      {
         if(nowSrv >= newsEvents[i].closeStart && nowSrv <= newsEvents[i].blockEnd)
         {
            if((int)InpNewsPosAction > (int)activeAction)
            {
               activeAction = InpNewsPosAction;
               triggerDesc  = newsEvents[i].name;
            }
         }
      }
   }

   if(customPauseEnabled && InpCustomPausePosAction != NEWS_POS_KEEP)
   {
      datetime nowCustom = GetNowUTC() + InpCustomPauseUTCOffset * 3600;
      if(nowCustom >= customPauseStart && nowCustom < customPauseEnd)
      {
         if((int)InpCustomPausePosAction > (int)activeAction)
         {
            activeAction = InpCustomPausePosAction;
            triggerDesc  = "手动预约暂停";
         }
      }
   }

   if(activeAction == NEWS_POS_KEEP) return;
   if(activeAction == NEWS_POS_CLOSE_ALL)
   {
      CloseOurPosition("事件避险全平:" + triggerDesc);
      return;
   }
   if(activeAction == NEWS_POS_CLOSE_UNPROTECTED)
   {
      if(!IsPositionProtected(t))
         CloseOurPosition("事件前未保本避险:" + triggerDesc);
      else if(loggedProtectedPid != pid)
      {
         loggedProtectedPid = pid;
         PrintFormat("🛡 [NEWS] 临近事件(%s)，持仓 #%I64u 已保本锁盈，保留继续运行", triggerDesc, t);
      }
   }
}

void ManageOpenPosition(const ulong ticket, const long posId, const int dir)
{
   if(!PositionSelectByTicket(ticket)) return;

   double entryATR = LoadPosATR(posId);
   if(entryATR <= 0.0)
   {
      double a[];
      ArraySetAsSeries(a, true);
      if(CopyBuffer(hATR14, 0, 1, 1, a) == 1 && a[0] > 0.0)
      {
         entryATR = a[0];
         SavePosATR(posId, entryATR);
      }
      else return;
   }

   int    digits  = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double open    = PositionGetDouble(POSITION_PRICE_OPEN);
   double curSL   = PositionGetDouble(POSITION_SL);
   double curTP   = PositionGetDouble(POSITION_TP);
   double R       = entryATR * InpSL_ATR;
   double step    = MathMax(entryATR * InpTrailStep_ATR, _Point);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;

   if(dir > 0)
   {
      double bid   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double refPx = (InpTrailOnBarClose ? iClose(_Symbol, PERIOD_H1, 1) : bid);
      if(refPx <= 0.0) return;
      double profit    = refPx - open;
      double candidate = 0.0;
      if(InpBE_R > 0.0 && profit >= R * InpBE_R)
         candidate = open + entryATR * InpBE_OffsetATR;
      if(InpTrail_ATR > 0.0 && profit >= R * InpTrailStart_R)
      {
         double tr = refPx - entryATR * InpTrail_ATR;
         if(tr > candidate) candidate = tr;
      }
      if(candidate <= 0.0) return;
      candidate = MathMin(candidate, bid - minDist);
      candidate = NormalizeDouble(candidate, digits);
      if(curSL > 0.0 && candidate < curSL + step) return;
      if(trade.PositionModify(ticket, candidate, curTP) && InpDiagLog)
         PrintFormat("🔒 [DON] 多单移损 #%I64u SL: %.*f -> %.*f (%s)",
                     ticket, digits, curSL, digits, candidate, (InpTrailOnBarClose ? "收盘" : "Tick"));
   }
   else
   {
      double ask   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double refPx = (InpTrailOnBarClose ? iClose(_Symbol, PERIOD_H1, 1) : ask);
      if(refPx <= 0.0) return;
      double profit    = open - refPx;
      double candidate = 0.0;
      if(InpBE_R > 0.0 && profit >= R * InpBE_R)
         candidate = open - entryATR * InpBE_OffsetATR;
      if(InpTrail_ATR > 0.0 && profit >= R * InpTrailStart_R)
      {
         double tr = refPx + entryATR * InpTrail_ATR;
         if(candidate == 0.0 || tr < candidate) candidate = tr;
      }
      if(candidate <= 0.0) return;
      candidate = MathMax(candidate, ask + minDist);
      candidate = NormalizeDouble(candidate, digits);
      if(curSL > 0.0 && candidate > curSL - step) return;
      if(trade.PositionModify(ticket, candidate, curTP) && InpDiagLog)
         PrintFormat("🔒 [DON] 空单移损 #%I64u SL: %.*f -> %.*f (%s)",
                     ticket, digits, curSL, digits, candidate, (InpTrailOnBarClose ? "收盘" : "Tick"));
   }
}

bool AnchorAllows(const int dir)
{
   if(InpAnchorMode == ANCHOR_OFF) return true;
   double aema[];
   ArraySetAsSeries(aema, true);
   if(CopyBuffer(hAnchorEMA, 0, 1, 1, aema) != 1 || aema[0] <= 0.0) return false;
   double ac = iClose(_Symbol, anchorTF, 1);
   if(ac <= 0.0) return false;
   return (dir > 0) ? (ac > aema[0]) : (ac < aema[0]);
}

void EvaluateEntryOnNewH1Bar()
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0) return;
   double spreadUSD = ask - bid;
   if(InpMaxSpreadUSD > 0.0 && spreadUSD > InpMaxSpreadUSD)
   {
      if(InpDiagLog) PrintFormat("ℹ [DON] 跳过：点差 $%.2f > 上限 $%.2f", spreadUSD, InpMaxSpreadUSD);
      return;
   }
   if(InpFridayClose && IsFridayCloseTime()) return;
   string newsReason = "";
   if(IsEntryBlockedByNews(newsReason))
   {
      if(InpDiagLog) PrintFormat("ℹ [DON] 跳过：%s", newsReason);
      return;
   }

   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(hATR14, 0, 1, 1, atrBuf) != 1 || atrBuf[0] <= 0.0) return;
   double atr1 = atrBuf[0];

   double c1 = iClose(_Symbol, PERIOD_H1, 1);
   double hh = HighestHighH1(2, InpDonEntry);
   double ll = LowestLowH1(2, InpDonEntry);
   int sig = 0;
   if(c1 > hh)      sig = 1;
   else if(c1 < ll) sig = -1;
   if(sig == 0 || !AnchorAllows(sig)) return;

   int    digits  = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double R       = atr1 * InpSL_ATR;
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   if(R < minDist) return;

   bool ok = false;
   if(sig > 0)
   {
      double sl = NormalizeDouble(ask - R, digits);
      double tp = (InpTP_R > 0.0 ? NormalizeDouble(ask + R * InpTP_R, digits) : 0.0);
      ok = trade.Buy(InpLots, _Symbol, ask, sl, tp, "SWING_BUY");
   }
   else
   {
      double sl = NormalizeDouble(bid + R, digits);
      double tp = (InpTP_R > 0.0 ? NormalizeDouble(bid - R * InpTP_R, digits) : 0.0);
      ok = trade.Sell(InpLots, _Symbol, bid, sl, tp, "SWING_SELL");
   }

   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      PrintFormat("❌ [DON] 开%s失败 retcode=%u %s",
                  sig > 0 ? "多" : "空", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return;
   }

   ulong ot = 0; long opid = 0;
   if(GetOpenPosition(ot, opid) != 0 && opid > 0)
      SavePosATR(opid, atr1);

   PrintFormat("✅ [DON] 开%s %.2f手 @%.3f | Don=%d H1_ATR=%.2f | SL=$%.2f TP=$%.2f",
               sig > 0 ? "多" : "空", InpLots, trade.ResultPrice(),
               InpDonEntry, atr1, R, (InpTP_R > 0.0 ? R * InpTP_R : 0.0));
}

// ==================== 授权校验函数 ====================
datetime GetAuthCheckTime()
{
   datetime t   = TimeCurrent();
   datetime srv = TimeTradeServer();
   datetime gmt = TimeGMT();
   if(srv > t) t = srv;
   if(gmt > t) t = gmt;
   return t;
}

ENUM_AUTH_STATUS CheckAccountAuth(string &reason)
{
   reason = "";
   if(!AUTH_ALLOW_TESTER &&
      (MQLInfoInteger(MQL_TESTER) != 0 || MQLInfoInteger(MQL_OPTIMIZATION) != 0))
   {
      reason = "禁止在策略测试器或优化模式中运行";
      return AUTH_DENIED;
   }

   if(AUTH_EXPIRE_TIME > 0)
   {
      datetime nowTime = GetAuthCheckTime();
      if(nowTime > AUTH_EXPIRE_TIME)
      {
         reason = StringFormat("授权已过期（有效期至 %s）",
                               TimeToString(AUTH_EXPIRE_TIME, TIME_DATE | TIME_MINUTES));
         return AUTH_DENIED;
      }
   }

   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   if(login <= 0)
   {
      reason = "尚未检测到登录账号，等待连接交易服务器";
      return AUTH_PENDING_LOGIN;
   }

   bool accountMatched = false;
   for(int i = 0; i < ArraySize(AUTH_ALLOWED_ACCOUNTS); i++)
   {
      if(login == AUTH_ALLOWED_ACCOUNTS[i])
      {
         accountMatched = true;
         break;
      }
   }
   if(!accountMatched)
   {
      reason = StringFormat("未授权账号: %I64d", login);
      return AUTH_DENIED;
   }

   if(AUTH_ALLOWED_BROKER != "")
   {
      string kw      = AUTH_ALLOWED_BROKER;
      string server  = AccountInfoString(ACCOUNT_SERVER);
      string company = AccountInfoString(ACCOUNT_COMPANY);
      StringToLower(kw);
      StringToLower(server);
      StringToLower(company);
      if(StringFind(server, kw) < 0 && StringFind(company, kw) < 0)
      {
         reason = StringFormat("未授权券商/服务器: %s (%s)，仅限 %s",
                               AccountInfoString(ACCOUNT_SERVER),
                               AccountInfoString(ACCOUNT_COMPANY),
                               AUTH_ALLOWED_BROKER);
         return AUTH_DENIED;
      }
   }
   return AUTH_OK;
}

void LogAuthApproved()
{
   if(g_AuthLogged) return;
   g_AuthLogged = true;
   PrintFormat("🔐 [AUTH] 授权验证通过 | 账号=%I64d | 服务器=%s | 有效期至=%s",
               AccountInfoInteger(ACCOUNT_LOGIN),
               AccountInfoString(ACCOUNT_SERVER),
               (AUTH_EXPIRE_TIME > 0 ? TimeToString(AUTH_EXPIRE_TIME, TIME_DATE | TIME_MINUTES) : "永久"));
}

void HandleAuthDenied(const string reason)
{
   g_AuthPassed = false;
   if(g_AuthRemoved) return;
   g_AuthRemoved = true;
   string msg = "GoldSwingDonchian 授权校验失败：" + reason;
   Print("❌ [AUTH] ", msg);
   if(MQLInfoInteger(MQL_TESTER) == 0)
      Alert(msg);
   ExpertRemove();
}

// ==================== 生命周期函数 ====================
int OnInit()
{
   g_AuthPassed  = false;
   g_AuthRemoved = false;
   g_AuthLogged  = false;

   string authReason = "";
   ENUM_AUTH_STATUS authStatus = CheckAccountAuth(authReason);
   if(authStatus == AUTH_DENIED)
   {
      HandleAuthDenied(authReason);
      return(INIT_FAILED);
   }
   if(authStatus == AUTH_OK)
   {
      g_AuthPassed = true;
      LogAuthApproved();
   }
   else
   {
      PrintFormat("⏳ [AUTH] %s（连接完成后自动校验）", authReason);
   }

   friCloseMin = ParseHHMM(InpFridayCloseTime);
   if(friCloseMin < 0 || InpLots <= 0.0 || InpDonEntry < 2 || InpDonExit < 0 ||
      InpATRPeriod < 2 || InpSL_ATR <= 0.0)
   {
      Print("❌ 核心参数非法");
      return(INIT_PARAMETERS_INCORRECT);
   }

   hATR14 = iATR(_Symbol, PERIOD_H1, InpATRPeriod);
   if(hATR14 == INVALID_HANDLE)
   {
      Print("❌ H1 ATR 指标句柄创建失败");
      return(INIT_FAILED);
   }

   if(InpAnchorMode == ANCHOR_H4)      anchorTF = PERIOD_H4;
   else if(InpAnchorMode == ANCHOR_D1) anchorTF = PERIOD_D1;
   if(InpAnchorMode != ANCHOR_OFF)
   {
      hAnchorEMA = iMA(_Symbol, anchorTF, InpAnchorEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
      if(hAnchorEMA == INVALID_HANDLE)
      {
         Print("❌ 宏观锚指标句柄创建失败");
         return(INIT_FAILED);
      }
   }

   ArrayResize(newsEvents, 0);
   lastNewsFetchTime   = 0;
   newsFetchFailedOnce = false;
   lastNewsDigest      = "";
   customPauseEnabled  = false;
   customPauseStart    = 0;
   customPauseEnd      = 0;
   wasInNewsPause      = false;
   loggedProtectedPid  = 0;

   string cpStartStr = InpCustomPauseStart;
   string cpEndStr   = InpCustomPauseEnd;
   StringTrimLeft(cpStartStr); StringTrimRight(cpStartStr);
   StringTrimLeft(cpEndStr);   StringTrimRight(cpEndStr);
   if((cpStartStr != "" && cpEndStr == "") || (cpStartStr == "" && cpEndStr != ""))
   {
      Print("❌ 手动预约暂停起止时间必须同时填写或同时留空");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(cpStartStr != "" && cpEndStr != "")
   {
      if(!ParseDateTimeFlexible(cpStartStr, customPauseStart) ||
         !ParseDateTimeFlexible(cpEndStr, customPauseEnd) ||
         customPauseEnd <= customPauseStart)
      {
         Print("❌ 手动预约暂停时间格式错误");
         return(INIT_PARAMETERS_INCORRECT);
      }
      datetime nowCustom = GetNowUTC() + InpCustomPauseUTCOffset * 3600;
      if(customPauseEnd > nowCustom)
         customPauseEnabled = true;
   }

   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);

   gvPrefix      = StringFormat("GSDON_%I64d_", InpMagicNum);
   lastH1BarTime = iTime(_Symbol, PERIOD_H1, 0);
   CleanupGlobals();
   RefreshNewsCalendar(true);

   if(_Period != PERIOD_H1)
      PrintFormat("⚠ [DON] 当前图表周期不是 H1，策略内部仍按 PERIOD_H1 运行（建议切至 H1 图表便于观察）");

   PrintFormat("✅ GoldSwingDonchian v1.00 初始化成功 | H1 Don=%d/%d Anchor=%s | SL=%.1fA BE=%.1fR(+%.2fA) Trail=%.1fA(%s) Lots=%.2f Magic=%I64d",
               InpDonEntry, InpDonExit, AnchorName(), InpSL_ATR, InpBE_R, InpBE_OffsetATR,
               InpTrail_ATR, (InpTrailOnBarClose ? "BarClose" : "Tick"), InpLots, InpMagicNum);
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(hATR14 != INVALID_HANDLE)     IndicatorRelease(hATR14);
   if(hAnchorEMA != INVALID_HANDLE) IndicatorRelease(hAnchorEMA);
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(!g_AuthPassed || g_AuthRemoved) return;
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
      CleanupGlobals();
}

void OnTick()
{
   if(g_AuthRemoved) return;
   string authReason = "";
   ENUM_AUTH_STATUS authStatus = CheckAccountAuth(authReason);
   if(authStatus == AUTH_DENIED)
   {
      HandleAuthDenied(authReason);
      return;
   }
   if(authStatus == AUTH_PENDING_LOGIN)
   {
      g_AuthPassed = false;
      return;
   }
   g_AuthPassed = true;
   LogAuthApproved();

   ManageNewsProtectionAndStatus();

   ulong tk = 0; long pid = 0;
   int dir = GetOpenPosition(tk, pid);
   bool hasPos = (dir != 0);

   if(hasPos && InpFridayClose && IsFridayCloseTime())
   {
      CloseOurPosition("周五强平");
      return;
   }

   if(hasPos && !InpTrailOnBarClose)
      ManageOpenPosition(tk, pid, dir);

   datetime curBar = iTime(_Symbol, PERIOD_H1, 0);
   if(curBar == 0 || curBar == lastH1BarTime) return;
   lastH1BarTime = curBar;

   // 新 H1 收盘先检查反向唐奇安离场
   if(hasPos && InpDonExit > 0)
   {
      double c1 = iClose(_Symbol, PERIOD_H1, 1);
      if(dir > 0 && c1 < LowestLowH1(2, InpDonExit))
      {
         if(CloseOurPosition(StringFormat("唐奇安%d下轨离场", InpDonExit)))
            hasPos = false;
      }
      else if(dir < 0 && c1 > HighestHighH1(2, InpDonExit))
      {
         if(CloseOurPosition(StringFormat("唐奇安%d上轨离场", InpDonExit)))
            hasPos = false;
      }
   }

   // 收盘判定保本/追踪
   if(hasPos && InpTrailOnBarClose)
      ManageOpenPosition(tk, pid, dir);

   if(!hasPos)
      EvaluateEntryOnNewH1Bar();
}
//+------------------------------------------------------------------+
