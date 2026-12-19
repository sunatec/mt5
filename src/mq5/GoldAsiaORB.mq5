// ==================================================================
// 【功能说明】GoldAsiaORB —— 黄金亚盘箱体突破策略 正式实盘版 v1.00
//
// 架构（与 GoldTrend_MeanRev 独立 Magic 并行，默认 0.01 手，推荐 $300+ 本金）：
//   1. 箱体构建：每日服务器时间 00:00–06:00（亚盘蓄势区间）M5 高低点
//   2. 波动无量纲化：基于昨日已收盘 D1 ATR(14)（零未来函数）约束箱体宽度与止损上下限
//   3. 入场逻辑：06:00–12:00（可调 15:00）内 M5 收盘突破箱体 ±缓冲，每日最多 1 单
//   4. 出场风控：半箱/全箱硬止损 + 固定 RR 止盈 + 1.0R 保本 + 可选移损 + 16:00 日内清仓 + 周五强平
//   5. 运维保护：复用硬编码授权、MT5 原生经济日历避险、手动预约暂停、当日历史防重开
// ==================================================================
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>

enum ENUM_ORB_SL_MODE
{
   SL_HALF_BOX = 0, // 半箱高度止损（默认）
   SL_FULL_BOX = 1  // 全箱高度止损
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
input double           InpLots            = 0.01;     // 固定下单手数（推荐 $300+ 本金）
input double           InpMaxSpreadUSD    = 0.50;     // 最大点差（美元，0=不限）
input int              InpSlippagePts     = 200;      // 允许滑点（点，3位报价下200点=$0.20）
input int              InpMaxTradesPerDay = 1;        // 每日最大开仓次数
input bool             InpFridayClose     = true;     // 周五强平开关
input string           InpFridayCloseTime = "21:30";  // 周五强平时间（服务器时间）
input long             InpMagicNum        = 20261219; // EA 魔术号（与 GoldTrend_MeanRev 隔离）

// ==================== 2. 亚盘箱体与交易窗口（服务器时间 UTC+0） ====================
input group "=== 2. 亚盘箱体与交易窗口 ==="
input string           InpAsiaStart       = "00:00";  // 亚盘箱体开始时间
input string           InpAsiaEnd         = "06:00";  // 亚盘箱体结束时间（突破监听开始）
input string           InpTradeEnd        = "12:00";  // 最晚开仓时间（可调至 15:00）
input string           InpExitTime        = "16:00";  // 日内定时平仓时间（留空=关闭）

// ==================== 3. D1-ATR 无量纲过滤与突破缓冲 ====================
input group "=== 3. D1-ATR 无量纲过滤与缓冲 ==="
input bool             InpUseD1ATR        = true;     // true=D1-ATR自适应缩放, false=固定美元
input int              InpD1ATRPeriod     = 14;       // 日线 ATR 周期（严格读取昨日收盘 shift=1）
input double           InpMinBoxATR       = 0.12;     // 最小箱体宽度（D1-ATR 倍数）
input double           InpMaxBoxATR       = 0.60;     // 最大箱体宽度（D1-ATR 倍数）
input double           InpBreakBufATR     = 0.015;    // 突破确认缓冲（D1-ATR 倍数）
input double           InpMinBoxUSD       = 3.0;      // [固定模式] 最小箱体宽度（美元）
input double           InpMaxBoxUSD       = 40.0;     // [固定模式] 最大箱体宽度（美元）
input double           InpBreakBufUSD     = 0.50;     // [固定模式] 突破确认缓冲（美元）

// ==================== 4. 止损、止盈、保本与移损 ====================
input group "=== 4. 止损 / 止盈 / 保本 / 移损 ==="
input ENUM_ORB_SL_MODE InpSLMode          = SL_HALF_BOX; // 初始止损模式
input double           InpMinSLATR        = 0.12;     // 最小止损（D1-ATR 倍数，另设硬底 $2.50）
input double           InpMaxSLATR        = 0.30;     // 最大止损上限（D1-ATR 倍数）
input double           InpMinSLUSD        = 4.0;      // [固定模式] 最小止损（美元）
input double           InpMaxSLUSD        = 12.0;     // [固定模式] 最大止损上限（美元）
input double           InpTP_R            = 2.0;      // 固定止盈（1R倍数，<=0关闭）
input double           InpBE_R            = 1.0;      // 保本触发（1R倍数，<=0关闭）
input double           InpBE_OffsetUSD    = 0.50;     // 保本锁盈偏移（美元）
input double           InpTrail_R         = 0.0;      // 保本后移损距离（1R倍数，<=0关闭）

// ==================== 5. 重大事件避险（日历自动 + 手动预约） ====================
input group "=== 5. 重大事件避险 ==="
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

// ==================== 6. 诊断日志 ====================
input group "=== 6. 诊断日志 ==="
input bool             InpDiagLog         = true;     // 打印箱体与过滤诊断日志

// ==================== 全局运行时状态 ====================
CTrade   trade;
int      hATR_D1            = INVALID_HANDLE;
datetime lastM5BarTime      = 0;
datetime lastBoxLoggedDay   = 0;
int      asiaStartMin       = 0;
int      asiaEndMin         = 0;
int      tradeEndMin        = 0;
int      exitMin            = -1;
int      friCloseMin        = 0;
string   gvPrefix           = "";

NewsEventCache newsEvents[];
datetime       lastNewsFetchTime   = 0;
bool           newsFetchFailedOnce = false;
string         lastNewsDigest      = "";
bool           customPauseEnabled  = false;
datetime       customPauseStart    = 0;
datetime       customPauseEnd      = 0;
bool           wasInNewsPause      = false;
long           loggedProtectedPid  = 0;

bool           g_AuthPassed        = false;
bool           g_AuthRemoved       = false;
bool           g_AuthLogged        = false;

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

datetime DayStartOf(const datetime t)
{
   return (datetime)(t - (t % 86400));
}

int MinuteOfDay(const datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return dt.hour * 60 + dt.min;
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

// ==================== 全局变量持久化（持仓 1R） ====================
string GvRKey(const long posId) { return gvPrefix + "R_" + IntegerToString(posId); }

void SavePosR(const long posId, const double rDist)
{
   if(posId > 0 && rDist > 0.0)
      GlobalVariableSet(GvRKey(posId), rDist);
}

double LoadPosR(const long posId)
{
   string k = GvRKey(posId);
   if(posId > 0 && GlobalVariableCheck(k))
      return GlobalVariableGet(k);
   return 0.0;
}

void DeletePosR(const long posId)
{
   if(posId > 0)
      GlobalVariableDel(GvRKey(posId));
}

void CleanupGlobals()
{
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringFind(name, gvPrefix + "R_") != 0) continue;
      string idStr = StringSubstr(name, StringLen(gvPrefix + "R_"));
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
      DeletePosR(pid);
      PrintFormat("⏹ [ORB] 已平仓 #%I64u (%s)", t, reasonTag);
      return true;
   }
   PrintFormat("❌ [ORB] 平仓失败 #%I64u (%s) retcode=%u %s",
               t, reasonTag, trade.ResultRetcode(), trade.ResultRetcodeDescription());
   return false;
}

bool HasSeenPid(const long &seen[], const long pid)
{
   int n = ArraySize(seen);
   for(int i = 0; i < n; i++)
      if(seen[i] == pid) return true;
   return false;
}

int CountTradesToday(const datetime todayStart)
{
   long seen[];
   datetime nowSrv = GetNowServer();
   if(nowSrv < todayStart) nowSrv = todayStart;

   // 1. 当前持仓中今日开仓
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
      if(openTime >= todayStart)
      {
         long pid = (long)PositionGetInteger(POSITION_IDENTIFIER);
         if(!HasSeenPid(seen, pid))
         {
            int sz = ArraySize(seen);
            ArrayResize(seen, sz + 1);
            seen[sz] = pid;
         }
      }
   }

   // 2. 今日历史成交中本策略开仓
   if(HistorySelect(todayStart, nowSrv + 86400))
   {
      int total = HistoryDealsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong dt = HistoryDealGetTicket(i);
         if(dt == 0) continue;
         if(HistoryDealGetString(dt, DEAL_SYMBOL) != _Symbol) continue;
         if((long)HistoryDealGetInteger(dt, DEAL_MAGIC) != InpMagicNum) continue;
         ENUM_DEAL_ENTRY ent = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY);
         if(ent != DEAL_ENTRY_IN) continue;
         datetime dealTime = (datetime)HistoryDealGetInteger(dt, DEAL_TIME);
         if(dealTime < todayStart) continue;
         long pid = (long)HistoryDealGetInteger(dt, DEAL_POSITION_ID);
         if(!HasSeenPid(seen, pid))
         {
            int sz = ArraySize(seen);
            ArrayResize(seen, sz + 1);
            seen[sz] = pid;
         }
      }
   }
   return ArraySize(seen);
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

void ManageOpenPosition()
{
   ulong t = 0; long pid = 0;
   int dir = GetOpenPosition(t, pid);
   if(dir == 0) return;

   datetime now = TimeCurrent();
   if(InpFridayClose && IsFridayCloseTime())
   {
      CloseOurPosition("周五强平");
      return;
   }
   if(exitMin >= 0)
   {
      datetime openTime = PositionSelectByTicket(t) ? (datetime)PositionGetInteger(POSITION_TIME) : 0;
      bool crossedDay = (openTime > 0 && DayStartOf(now) > DayStartOf(openTime));
      if(crossedDay || MinuteOfDay(now) >= exitMin)
      {
         CloseOurPosition(crossedDay ? ("跨日过期补平(原定时 " + InpExitTime + ")") : ("日内定时平仓 " + InpExitTime));
         return;
      }
   }

   if(InpBE_R <= 0.0 && InpTrail_R <= 0.0) return;
   if(!PositionSelectByTicket(t)) return;

   double open = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl   = PositionGetDouble(POSITION_SL);
   double tp   = PositionGetDouble(POSITION_TP);
   int digits  = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double pt   = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minStopDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt;

   double rDist = LoadPosR(pid);
   if(rDist <= 0.0 && sl > 0.0)
   {
      if((dir > 0 && sl < open) || (dir < 0 && sl > open))
      {
         rDist = MathAbs(open - sl);
         SavePosR(pid, rDist);
      }
   }
   if(rDist <= 0.0) return;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0) return;

   double profitDist = (dir > 0) ? (bid - open) : (open - ask);
   bool protectedNow = (sl > 0.0) && ((dir > 0 && sl >= open) || (dir < 0 && sl <= open));

   // 1. 浮盈达 InpBE_R * 1R 时移保本
   if(InpBE_R > 0.0 && !protectedNow && profitDist >= InpBE_R * rDist)
   {
      double beSL = NormalizeDouble(dir > 0 ? (open + InpBE_OffsetUSD) : (open - InpBE_OffsetUSD), digits);
      bool stopOk = (dir > 0) ? (bid - beSL >= minStopDist) : (beSL - ask >= minStopDist);
      if(stopOk && trade.PositionModify(t, beSL, tp))
      {
         PrintFormat("🔒 [ORB] %s单移保本 #%I64u SL: %.3f -> %.3f (1R=$%.2f)",
                     dir > 0 ? "多" : "空", t, sl, beSL, rDist);
         sl = beSL;
         protectedNow = true;
      }
   }

   // 2. 保本后可选移动止损
   if(InpTrail_R > 0.0 && protectedNow)
   {
      double trailDist = InpTrail_R * rDist;
      double step      = 0.15 * rDist;
      if(dir > 0)
      {
         double cand = NormalizeDouble(bid - trailDist, digits);
         if(cand > sl + step && (bid - cand >= minStopDist))
         {
            if(trade.PositionModify(t, cand, tp))
               PrintFormat("🔒 [ORB] 多单移损 #%I64u SL: %.3f -> %.3f", t, sl, cand);
         }
      }
      else
      {
         double cand = NormalizeDouble(ask + trailDist, digits);
         if((sl <= 0.0 || cand < sl - step) && (cand - ask >= minStopDist))
         {
            if(trade.PositionModify(t, cand, tp))
               PrintFormat("🔒 [ORB] 空单移损 #%I64u SL: %.3f -> %.3f", t, sl, cand);
         }
      }
   }
}

// ==================== 亚盘箱体计算与入场评估 ====================
bool GetAsiaBox(const datetime todayStart, double &boxHighOut, double &boxLowOut, int &barCountOut)
{
   boxHighOut = 0.0; boxLowOut = 0.0; barCountOut = 0;
   datetime tFrom = todayStart + asiaStartMin * 60;
   datetime tTo   = todayStart + asiaEndMin * 60 - 1;
   MqlRates rates[];
   int cnt = CopyRates(_Symbol, PERIOD_M5, tFrom, tTo, rates);
   if(cnt < 12) return false;

   double hi = rates[0].high;
   double lo = rates[0].low;
   for(int i = 1; i < cnt; i++)
   {
      if(rates[i].high > hi) hi = rates[i].high;
      if(rates[i].low  < lo) lo = rates[i].low;
   }
   boxHighOut  = hi;
   boxLowOut   = lo;
   barCountOut = cnt;
   return (hi > lo);
}

bool ReadYesterdayD1ATR(double &atrOut)
{
   atrOut = 0.0;
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(hATR_D1, 0, 1, 1, buf) != 1 || buf[0] <= 0.0)
      return false;
   atrOut = buf[0];
   return true;
}

void EvaluateOnNewM5Bar(const datetime curBar)
{
   datetime todayStart   = DayStartOf(curBar);
   datetime todayAsiaEnd = todayStart + asiaEndMin * 60;
   datetime todayTrdEnd  = todayStart + tradeEndMin * 60;

   datetime bar1Time = iTime(_Symbol, PERIOD_M5, 1);
   if(bar1Time <= 0) return;
   if(bar1Time < todayAsiaEnd || bar1Time >= todayTrdEnd) return;

   // 已有持仓或今日已达开仓上限
   ulong t = 0; long pid = 0;
   if(GetOpenPosition(t, pid) != 0) return;
   if(CountTradesToday(todayStart) >= InpMaxTradesPerDay) return;

   // 公共风控过滤
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0) return;
   double spreadUSD = ask - bid;
   if(InpMaxSpreadUSD > 0.0 && spreadUSD > InpMaxSpreadUSD)
   {
      if(InpDiagLog) PrintFormat("ℹ [ORB] 跳过：点差 $%.2f > 上限 $%.2f", spreadUSD, InpMaxSpreadUSD);
      return;
   }
   if(InpFridayClose && IsFridayCloseTime()) return;
   string newsReason = "";
   if(IsEntryBlockedByNews(newsReason))
   {
      if(InpDiagLog) PrintFormat("ℹ [ORB] 跳过：%s", newsReason);
      return;
   }

   double boxHi = 0.0, boxLo = 0.0;
   int boxBars = 0;
   if(!GetAsiaBox(todayStart, boxHi, boxLo, boxBars)) return;
   double rng = boxHi - boxLo;

   double minBox = InpMinBoxUSD;
   double maxBox = InpMaxBoxUSD;
   double buf    = InpBreakBufUSD;
   double minSL  = InpMinSLUSD;
   double maxSL  = InpMaxSLUSD;
   double d1atr  = 0.0;

   if(InpUseD1ATR)
   {
      if(!ReadYesterdayD1ATR(d1atr)) return;
      minBox = d1atr * InpMinBoxATR;
      maxBox = d1atr * InpMaxBoxATR;
      buf    = d1atr * InpBreakBufATR;
      minSL  = MathMax(2.50, d1atr * InpMinSLATR);
      maxSL  = MathMax(minSL, d1atr * InpMaxSLATR);
   }

   if(lastBoxLoggedDay != todayStart)
   {
      lastBoxLoggedDay = todayStart;
      if(InpDiagLog)
         PrintFormat("📦 [ORB] 亚盘箱体 %s | 高=%.3f 低=%.3f 宽=$%.2f (允许 $%.2f~$%.2f, D1_ATR=$%.2f, K线=%d根)",
                     TimeToString(todayStart, TIME_DATE), boxHi, boxLo, rng, minBox, maxBox, d1atr, boxBars);
   }

   if(rng < minBox || rng > maxBox) return;

   double close1 = iClose(_Symbol, PERIOD_M5, 1);
   if(close1 <= 0.0) return;

   int dir = 0;
   if(close1 > boxHi + buf)      dir = 1;
   else if(close1 < boxLo - buf) dir = -1;
   if(dir == 0) return;

   double rawSL  = (InpSLMode == SL_HALF_BOX) ? (rng * 0.5) : rng;
   double slDist = MathMin(MathMax(rawSL, minSL), maxSL);

   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double pt  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minStopDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt;
   if(slDist < minStopDist) slDist = minStopDist;

   double price = (dir > 0) ? ask : bid;
   double sl    = NormalizeDouble(dir > 0 ? (price - slDist) : (price + slDist), digits);
   double tp    = 0.0;
   if(InpTP_R > 0.0)
   {
      double tpDist = MathMax(slDist * InpTP_R, minStopDist);
      tp = NormalizeDouble(dir > 0 ? (price + tpDist) : (price - tpDist), digits);
   }

   bool ok = (dir > 0)
             ? trade.Buy(InpLots, _Symbol, price, sl, tp, "GA_ORB")
             : trade.Sell(InpLots, _Symbol, price, sl, tp, "GA_ORB");
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      PrintFormat("❌ [ORB] 开%s失败 retcode=%u %s",
                  dir > 0 ? "多" : "空", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return;
   }

   ulong ot = 0; long opid = 0;
   if(GetOpenPosition(ot, opid) != 0 && opid > 0)
      SavePosR(opid, slDist);

   PrintFormat("✅ [ORB] 开%s %.2f手 @%.3f | 箱体=[%.3f, %.3f] 宽=$%.2f | D1_ATR=$%.2f | SL=$%.2f TP=$%.2f",
               dir > 0 ? "多" : "空", InpLots, trade.ResultPrice(),
               boxLo, boxHi, rng, d1atr, slDist,
               (InpTP_R > 0.0 ? slDist * InpTP_R : 0.0));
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
   string msg = "GoldAsiaORB 授权校验失败：" + reason;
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

   asiaStartMin = ParseHHMM(InpAsiaStart);
   asiaEndMin   = ParseHHMM(InpAsiaEnd);
   tradeEndMin  = ParseHHMM(InpTradeEnd);
   friCloseMin  = ParseHHMM(InpFridayCloseTime);
   if(asiaStartMin < 0 || asiaEndMin < 0 || tradeEndMin < 0 || friCloseMin < 0 ||
      asiaEndMin <= asiaStartMin || tradeEndMin <= asiaEndMin)
   {
      Print("❌ 亚盘/交易时段参数非法（须满足 AsiaStart < AsiaEnd < TradeEnd）");
      return(INIT_PARAMETERS_INCORRECT);
   }

   string exitTrim = InpExitTime;
   StringTrimLeft(exitTrim); StringTrimRight(exitTrim);
   if(exitTrim == "")
      exitMin = -1;
   else
   {
      exitMin = ParseHHMM(exitTrim);
      if(exitMin < 0 || exitMin < asiaEndMin)
      {
         Print("❌ 日内平仓时间格式错误或早于箱体结束时间");
         return(INIT_PARAMETERS_INCORRECT);
      }
   }

   if(InpLots <= 0.0 || InpD1ATRPeriod < 2 || InpMaxTradesPerDay < 1)
   {
      Print("❌ 核心参数非法");
      return(INIT_PARAMETERS_INCORRECT);
   }

   hATR_D1 = iATR(_Symbol, PERIOD_D1, InpD1ATRPeriod);
   if(hATR_D1 == INVALID_HANDLE)
   {
      Print("❌ D1 ATR 指标句柄创建失败");
      return(INIT_FAILED);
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

   gvPrefix         = StringFormat("GAORB_%I64d_", InpMagicNum);
   lastM5BarTime    = iTime(_Symbol, PERIOD_M5, 0);
   lastBoxLoggedDay = 0;
   CleanupGlobals();
   RefreshNewsCalendar(true);

   PrintFormat("✅ GoldAsiaORB v1.00 初始化成功 | Box=%s-%s TradeEnd=%s Exit=%s | Mode=%s(Box<=%.2fA SL=%s<=%.2fA) TP=%.1fR BE=%.1fR/+$%.2f Trail=%.1fR Lots=%.2f Magic=%I64d",
               InpAsiaStart, InpAsiaEnd, InpTradeEnd, (exitMin >= 0 ? InpExitTime : "OFF"),
               (InpUseD1ATR ? "D1_ATR" : "FIXED_USD"),
               InpMaxBoxATR, (InpSLMode == SL_HALF_BOX ? "HALF" : "FULL"), InpMaxSLATR,
               InpTP_R, InpBE_R, InpBE_OffsetUSD, InpTrail_R, InpLots, InpMagicNum);
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(hATR_D1 != INVALID_HANDLE) IndicatorRelease(hATR_D1);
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
   ManageOpenPosition();

   datetime curBar = iTime(_Symbol, PERIOD_M5, 0);
   if(curBar != 0 && curBar != lastM5BarTime)
   {
      lastM5BarTime = curBar;
      EvaluateOnNewM5Bar(curBar);
   }
}
//+------------------------------------------------------------------+
