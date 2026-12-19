// ==================================================================
// 【功能说明】GoldTrend_MeanRev —— 黄金趋势波段 + 横盘低波均值回归 正式实盘版
//
// 架构（严格单仓互斥，默认 0.01 手适配 $80 小资金）：
//   1. 主引擎 GoldTrend（趋势态 ER >= 0.15）：
//      M5 EMA20 拐头 + 最小斜率 0.03×ATR + ER(12) >= 0.15 + M15 EMA15 趋势锚
//      出场：1.5×ATR 初始止损 + 0.85R 保本(+$1.50) + 1.5×ATR 移动止损 + >=2.0R兜底收紧1.0×ATR + >=2.0R且Z>=2.5收紧0.6×ATR + 反向信号反手
//   2. 补位引擎 MeanRev（横盘空窗期 ER < 0.15 且 M15 ADX < 28）：
//      M5 布林带(20, 1.8) 触轨 + RSI(7) <= 35 / >= 65 + 反转 K 线收阳/收阴确认
//      出场：固定止盈直指布林中轨 + 极值外 0.25×ATR 硬止损($1.20~$6.00) + 12根M5超时平仓
//   3. 协同规则：
//      严格单仓（最多 1 单）；横盘单持有期间若主引擎触发强趋势信号，立即平旧横盘单切入趋势波段
//   4. 重大事件避险（v1.35 新增）：
//      MT5 原生经济日历自动过滤顶级事件（FOMC/CPI/非农等） + 手动预约暂停窗口 + 事件前未保本旧单保护
//
// 回测验证（Exness XAUUSDz M5，100% 真实 Tick，$80 / 0.01 手）：
//   v1.36 终版(09.01–12.16, HighTrail>=2.0R->1.0ATR, Sess=01:00-20:00)   : +$457.34 (+572%) | PF 1.30 | 566笔 | 胜率 59.54% | 净值相对回撤 24.79% ($39.94) | 夏普 11.02
//   v1.36 慢趋势兜底收紧(09.01–12.16, HighTrail>=2.0R->1.0ATR)          : +$435.43 (+544%) | PF 1.26 | 648笔 | 胜率 59.10% | 净值回撤 29.48% ($112.92) | 夏普 9.84
//   v1.35 避险+尾盘过滤(09.01–12.16, Sess=23:00-20:00)                   : +$421.76 (+527%) | PF 1.25 | 648笔 | 胜率 59.10% | 净值回撤 30.17% ($114.16) | 夏普 9.58
//   v1.35 避险+尾盘过滤(09.01–12.08, Sess=23:00-20:00)                   : +$383.40 (+479%) | PF 1.25 | 594笔 | 胜率 58.75% | 净值回撤 30.07% ($114.04) | 夏普 9.68
//   v1.35 全天基准(核心信号与v1.34一致, 09.01–12.08, 00:00-00:00)      : +$347.44 (+434%) | PF 1.21 | 619笔 | 胜率 57.35% | 净值回撤 30.48% ($111.88) | 夏普 8.61
//   v1.34 默认(09.01–12.07, Trail=1.5ATR, TightMinR=2.0R)             : +$369.24 (+462%) | PF 1.24 | 610笔 | 胜率 57.9%  | 回撤 30.3% ($111.7) | 夏普 9.10
//   v1.33 默认(09.01–12.07, BE=0.85R/+$1.50)                           : +$362.99 (+454%) | PF 1.23 | 617笔 | 胜率 58.2%  | 回撤 31.73% ($118.83) | 夏普 12.33
//   v1.32 默认(09.01–11.30, Confirm=3, ADX<35, TightZ>=2.5, MaxATR=8)  : +$311.64 (+390%) | PF 1.25 | 594笔 | 胜率 64.81% | 回撤 23.79% | 绝对回撤 $0.11 | 单笔最大亏 -$12.41 | 夏普 14.22
//   v1.31 不限ATR(09.01–11.30, MaxATR=0)                               : +$340.40 (+425%) | PF 1.24 | 625笔 | 胜率 64.48% | 回撤 28.10% | 绝对回撤 $0.52 | 单笔最大亏 -$21.16 | 夏普 12.66
//   稳健高质档(09.01–11.30, Confirm=1, ADX<35)                         : +$171.52 (+214%) | PF 1.27 | 270笔 | 胜率 62.59% | 回撤 38.24% | 夏普 9.09
// ==================================================================
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "1.36"
#property strict

#include <Trade/Trade.mqh>

enum ENUM_ANCHOR_TF
{
   ANCHOR_OFF = 0,
   ANCHOR_M15 = 1,
   ANCHOR_H1  = 2
};

enum ENUM_POS_MODE
{
   POS_NONE    = 0,
   POS_TREND   = 1,
   POS_MEANREV = 2
};

enum ENUM_NEWS_POS_ACTION
{
   NEWS_POS_KEEP              = 0, // 仅禁新开仓（保留旧单继续移损保护）
   NEWS_POS_CLOSE_UNPROTECTED = 1, // 事件前平掉未保本持仓（已锁盈旧单继续移损）
   NEWS_POS_CLOSE_ALL         = 2  // 事件前全部平仓（彻底空仓过事件）
};

struct NewsEventCache
{
   ulong    valueId;
   datetime eventTime;   // 服务器时间（与 TimeTradeServer/TimeCurrent 同基准）
   datetime blockStart;  // eventTime - InpNewsBeforeMin * 60
   datetime blockEnd;    // eventTime + afterMin * 60
   datetime closeStart;  // eventTime - InpNewsCloseBeforeMin * 60
   string   name;
   string   currency;
   bool     isFOMC;
};

// ==================== 0. 授权配置（硬编码，仅分发编译后的 .ex5） ====================
enum ENUM_AUTH_STATUS
{
   AUTH_OK            = 0,
   AUTH_PENDING_LOGIN = 1,
   AUTH_DENIED        = 2
};

const long     AUTH_ALLOWED_ACCOUNTS[] = { 232917769, 419251617 }; // 允许运行的 MT5 账号白名单（多个用逗号分隔）
const string   AUTH_ALLOWED_BROKER     = "Exness";            // 仅限指定券商（不区分大小写，匹配服务器名或公司名；留空不限）
const datetime AUTH_EXPIRE_TIME        = D'2027.03.18 23:59:59'; // 授权到期时间（2026.12.18 起 3 个月后，0=永久）
const bool     AUTH_ALLOW_TESTER       = false;               // false=禁止策略测试器/优化回测

// ==================== 1. 总控与共享风控 ====================
input group "=== 1. 总控与共享风控 ==="
input bool           InpEnableTrend        = true;     // 启用主引擎 GoldTrend（趋势波段）
input bool           InpEnableMeanRev      = true;     // 启用补位引擎 MeanRev（横盘均值回归）
input double         InpLots               = 0.01;     // 固定下单手数（严格单仓）
input bool           InpTrendOverrideMR    = true;     // Trend 触发时平掉持仓中的横盘单切入趋势波段
input double         InpMaxSpreadUSD       = 0.50;     // 最大点差（美元，0=不限）
input string         InpSessionStart       = "01:00";  // 交易时段开始（服务器时间，屏蔽每日20:00-01:00休市前死水及换日洗盘时段）
input string         InpSessionEnd         = "20:00";  // 交易时段结束（与开始相同=全天）
input bool           InpFridayClose        = true;     // 周五强平开关
input string         InpFridayCloseTime    = "21:30";  // 周五强平时间（服务器时间）
input long           InpMagicNum           = 20261203; // EA 魔术号
input int            InpSlippagePts        = 200;      // 允许滑点（点，3位报价下200点=$0.20）

// ==================== 2. 主引擎 GoldTrend 参数 ====================
input group "=== 2. GoldTrend 主引擎（趋势态 ER >= 0.15） ==="
input int            InpTrendEMAPeriod     = 20;       // M5 EMA 周期
input double         InpTrendMinSlopeATR   = 0.03;     // 最小斜率门槛 |ΔEMA|（ATR倍数）
input int            InpTrendConfirmBars   = 3;        // EMA拐头确认窗口（3=高收益默认+$301，2=月度最均衡，1=最高PF稳健）
input bool           InpTrendUseERFilter   = true;     // 启用 ER 效率系数过滤
input int            InpERPeriod           = 12;       // ER 计算窗口（M5 K线数，12=1小时）
input double         InpERMin              = 0.15;     // ER 趋势门槛（>=趋势，<横盘）
input ENUM_ANCHOR_TF InpAnchor             = ANCHOR_M15; // 趋势锚周期
input int            InpAnchorEMAPeriod    = 15;       // 趋势锚 EMA 周期
input int            InpATRPeriod          = 14;       // M5 ATR 周期（两模块共用）
input double         InpTrendSL_ATR        = 1.5;      // Trend 初始止损 = ATR × 倍数（1R）
input double         InpTrendTP_R          = 0.0;      // Trend 固定止盈（0=不设，交由移动止损）
input double         InpTrendBE_R          = 0.85;     // Trend 保本触发（R倍数）
input double         InpTrendBE_OffsetUSD  = 1.50;     // Trend 保本偏移（美元）
input double         InpTrendTrail_ATR     = 1.5;      // Trend 保本后常规移动止损距离（ATR倍数）
input double         InpTrendTrailStep_ATR = 0.2;      // Trend 移损最小步长（ATR倍数）
input int            InpZPeriod            = 20;       // M5 Z-Score 统计周期（SMA20 + StdDev20）
input double         InpTrendTightZ        = 2.5;      // 浮盈冲刺透支收紧阈值（同向实时 Z >= 该值收紧移损，<=0关闭）
input double         InpTrendTightTrail_ATR= 0.6;      // 透支状态下的收紧移动止损距离（ATR倍数）
input double         InpTrendTightMinR     = 2.0;      // 触发Z收紧的最小浮盈门槛（R倍数，防趋势初启动被误震出）
input double         InpTrendHighTrailMinR = 2.0;      // Trend 高浮盈无Z兜底收紧门槛（R倍数，<=0关闭）
input double         InpTrendHighTrail_ATR = 1.0;      // Trend 高浮盈兜底追踪距离（ATR倍数，防慢趋势大幅回吐）
input int            InpTrendConsecLossTrigger = 2;    // Trend 连续亏损满 N 单触发双向冷静期（0=关闭，1不推荐）
input int            InpTrendConsecCoolBars    = 12;   // Trend 触发连亏冷静后的休息 M5 K线数（12=60分钟）
input double         InpTrendMaxATR            = 8.0;  // Trend 新开仓 M5 ATR 上限（<=0不限，>8.0极端暴走插针避让）

// ==================== 3. 补位引擎 MeanRev 参数（C2 冠军配置） ====================
input group "=== 3. MeanRev 横盘引擎（ER < 0.15 & M15 ADX < 35） ==="
input double         InpMRMaxER            = 0.15;     // 允许横盘开仓的最大 M5 ER（<=0 不限）
input double         InpMRMaxADX           = 35.0;     // ADX 上限（<=0 关闭，35=实测最佳防洗盘阈值）
input ENUM_TIMEFRAMES InpMRADXTimeframe    = PERIOD_M15; // ADX 周期级别（M15 更稳 / M5 更灵敏）
input int            InpMRADXPeriod        = 14;       // ADX 周期
input int            InpBBPeriod           = 20;       // M5 布林带周期
input double         InpBBDeviation        = 1.8;      // M5 布林带标准差倍数
input int            InpRSIPeriod          = 7;        // M5 短周期 RSI
input double         InpRSILow             = 35.0;     // 做多 RSI 门槛（过去2根最低RSI <= 该值）
input double         InpRSIHigh            = 65.0;     // 做空 RSI 门槛（过去2根最高RSI >= 该值）
input double         InpMRMinMidDistATR    = 0.4;      // 进场价到布林中轨最小空间（M5 ATR倍数）
input bool           InpMRRequireReversal  = true;     // 要求收盘 K 线反向收阳/收阴确认
input double         InpMRSLBufATR         = 0.25;     // 极值外止损缓冲（M5 ATR倍数）
input double         InpMRMinSLUSD         = 1.20;     // 横盘单最小止损（美元）
input double         InpMRMaxSLUSD         = 6.00;     // 横盘单最大止损上限（美元，超限放弃）
input int            InpMRMaxHoldBars      = 12;       // 横盘单最长持仓 M5 K线数（12=1小时超时平仓，0=不限）
input int            InpMRCooldownBars     = 3;        // 横盘单止损后冷却 M5 K线数（0=不冷却）
input bool           InpMRUseSession       = false;    // 横盘模块是否单独限制交易时段
input string         InpMRSessStart        = "01:00";  // 横盘独立时段开始
input string         InpMRSessEnd          = "08:00";  // 横盘独立时段结束

// ==================== 4. 重大事件避险（日历自动 + 手动预约） ====================
input group "=== 4. 重大事件避险（日历自动 + 手动预约） ==="
input bool                 InpEnableNewsFilter     = true;     // 启用MT5原生经济日历自动避险（实盘生效，回测自动跳过）
input string               InpNewsCurrency         = "USD";    // 监控货币（逗号分隔，如 USD 或 USD,EUR）
input bool                 InpNewsHighOnly         = true;     // 仅过滤高重要性(3星)事件
input string               InpNewsKeywords         = "FOMC,Fed Interest Rate,CPI,Nonfarm Payrolls,Non-Farm Payrolls,PCE Price"; // 事件名白名单关键字（逗号分隔，留空=全部）
input int                  InpNewsBeforeMin        = 360;      // 事件前禁开新仓分钟数（360=6小时，避开顶级数据前观望洗盘）
input int                  InpNewsAfterMin         = 90;       // 普通事件后禁开新仓分钟数
input int                  InpNewsFOMCAfterMin     = 180;      // FOMC/Fed利率决议后禁开新仓分钟数（覆盖记者会+消化期）
input ENUM_NEWS_POS_ACTION InpNewsPosAction        = NEWS_POS_CLOSE_UNPROTECTED; // 临近事件时已持仓位处理
input int                  InpNewsCloseBeforeMin   = 15;       // 事件前多少分钟执行旧单平仓避险
input string               InpCustomPauseStart     = "";       // 手动预约暂停开始（YYYY.MM.DD HH:MM，留空关闭）
input string               InpCustomPauseEnd       = "";       // 手动预约暂停结束（YYYY.MM.DD HH:MM，留空关闭）
input int                  InpCustomPauseUTCOffset = 8;        // 手动预约时间时区（8=北京时间UTC+8，0=UTC）
input ENUM_NEWS_POS_ACTION InpCustomPausePosAction = NEWS_POS_CLOSE_UNPROTECTED; // 手动预约暂停期间旧单处理

// ==================== 5. 诊断日志开关 ====================
input group "=== 5. 诊断日志 ==="
input bool           InpDiagLog            = true;     // 打印触轨/EMA拐头未开单原因（每根M5收盘最多1条）

// ==================== 全局运行时状态 ====================
CTrade trade;

int hEMA_M5     = INVALID_HANDLE;
int hATR_M5     = INVALID_HANDLE;
int hEMA_Anchor = INVALID_HANDLE;
int hADX_M15    = INVALID_HANDLE;
int hBB_M5      = INVALID_HANDLE;
int hRSI_M5     = INVALID_HANDLE;
int hZ_SMA      = INVALID_HANDLE;
int hZ_SD       = INVALID_HANDLE;

ENUM_TIMEFRAMES anchorTF = PERIOD_M15;
datetime lastM5BarTime   = 0;
int      sessStartMin    = 0, sessEndMin = 0, friCloseMin = 0;
int      mrStartMin      = 0, mrEndMin   = 0;
string   gvPrefix        = "";
datetime lastMRLossBar   = 0;
int      trendConsecLosses         = 0;
datetime lastTrendConsecTriggerBar = 0;
long     lastProcessedTrendPid     = 0;
int      pendingTurnDir  = 0;
int      pendingTurnAge  = 0;
double   cachedZSMA      = 0.0;
double   cachedZSD       = 0.0;

NewsEventCache newsEvents[];
datetime       lastNewsFetchTime    = 0;
bool           newsFetchFailedOnce  = false;
string         lastNewsDigest       = "";
bool           customPauseEnabled   = false;
datetime       customPauseStart     = 0;
datetime       customPauseEnd       = 0;
bool           wasInNewsPause       = false;
string         lastNewsPauseReason  = "";
long           loggedProtectedPid   = 0;
bool           g_AuthPassed         = false;
bool           g_AuthRemoved        = false;
bool           g_AuthLogged         = false;
bool           g_StateRestored      = false;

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

bool InWindow(const datetime t, const int startMin, const int endMin)
{
   if(startMin == endMin) return true;
   int m = MinuteOfDay(t);
   if(startMin < endMin) return (m >= startMin && m < endMin);
   return (m >= startMin || m < endMin);
}

bool IsFridayCloseTime()
{
   if(!InpFridayClose) return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return (dt.day_of_week == 5 && dt.hour * 60 + dt.min >= friCloseMin);
}

void AppendReason(string &reasons, const string item)
{
   if(reasons != "") reasons += " | ";
   reasons += item;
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
            PrintFormat("⚠ [NEWS] 读取MT5经济日历失败 err=%d（请确认MT5底部“经济日历”已连通，将在2分钟后重试）", err);
         newsFetchFailedOnce = true;
      }
      else if(forceLog)
      {
         Print("📅 [NEWS] 经济日历已连通，当前前后48h内无原始事件记录（将在2分钟后复查）");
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
      {
         PrintFormat("📅 [NEWS] 经济日历已连通（扫描%d条），未来48h无匹配避险事件", cnt);
      }
      else
      {
         PrintFormat("📅 [NEWS] 已加载未来48h避险事件(%d条，扫描%d条):", tmpCnt, cnt);
         int showN = MathMin(tmpCnt, 8);
         for(int i = 0; i < showN; i++)
         {
            PrintFormat("   • [%s] %s | 公布=%s | 避险窗=%s ~ %s%s",
                        newsEvents[i].currency,
                        newsEvents[i].name,
                        FormatServerTimeAsBJ(newsEvents[i].eventTime),
                        FormatServerTimeAsBJ(newsEvents[i].blockStart),
                        FormatServerTimeAsBJ(newsEvents[i].blockEnd),
                        newsEvents[i].isFOMC ? " [FOMC长窗口]" : "");
         }
      }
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

bool IsPositionProtected(const ulong ticket)
{
   if(!PositionSelectByTicket(ticket)) return false;
   double open = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl   = PositionGetDouble(POSITION_SL);
   long   pt   = PositionGetInteger(POSITION_TYPE);
   if(sl <= 0.0) return false;
   return (pt == POSITION_TYPE_BUY) ? (sl >= open) : (sl <= open);
}

bool CommonEntryAllowed(const bool forMeanRev, string &reasonOut)
{
   reasonOut = "";
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0) { reasonOut = "报价无效"; return false; }
   double spreadUSD = ask - bid;
   if(InpMaxSpreadUSD > 0.0 && spreadUSD > InpMaxSpreadUSD)
   {
      reasonOut = StringFormat("点差$%.2f>$%.2f", spreadUSD, InpMaxSpreadUSD);
      return false;
   }
   if(InpFridayClose && IsFridayCloseTime())
   {
      reasonOut = "已过周五强平时间";
      return false;
   }
   string newsReason = "";
   if(IsEntryBlockedByNews(newsReason))
   {
      reasonOut = newsReason;
      return false;
   }
   if(forMeanRev && InpMRUseSession)
   {
      if(!InWindow(TimeCurrent(), mrStartMin, mrEndMin))
      {
         reasonOut = StringFormat("不在横盘时段(%s-%s)", InpMRSessStart, InpMRSessEnd);
         return false;
      }
      return true;
   }
   if(!InWindow(TimeCurrent(), sessStartMin, sessEndMin))
   {
      reasonOut = StringFormat("不在交易时段(%s-%s)", InpSessionStart, InpSessionEnd);
      return false;
   }
   return true;
}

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

bool ReadM15ADX(double &adxOut)
{
   adxOut = 0.0;
   if(hADX_M15 == INVALID_HANDLE) return false;
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(hADX_M15, 0, 1, 1, buf) != 1) return false;
   if(!MathIsValidNumber(buf[0]) || buf[0] < 0.0) return false;
   adxOut = buf[0];
   return true;
}

// ==================== 全局变量持久化 ====================
string GvKey(const string tag, const long posId) { return gvPrefix + tag + "_" + IntegerToString(posId); }

void SaveTrendMeta(const long posId, const double atrVal)
{
   GlobalVariableSet(GvKey("MODE", posId), (double)POS_TREND);
   GlobalVariableSet(GvKey("ATR", posId), atrVal);
}

void SaveMeanRevMeta(const long posId, const datetime openBarTime)
{
   GlobalVariableSet(GvKey("MODE", posId), (double)POS_MEANREV);
   GlobalVariableSet(GvKey("BAR", posId), (double)openBarTime);
}

void DeletePosMeta(const long posId)
{
   GlobalVariableDel(GvKey("MODE", posId));
   GlobalVariableDel(GvKey("ATR", posId));
   GlobalVariableDel(GvKey("BAR", posId));
}

ENUM_POS_MODE GetPosMode(const long posId, const string comment)
{
   string k = GvKey("MODE", posId);
   if(GlobalVariableCheck(k))
   {
      int v = (int)MathRound(GlobalVariableGet(k));
      if(v == (int)POS_TREND)   return POS_TREND;
      if(v == (int)POS_MEANREV) return POS_MEANREV;
   }
   if(StringFind(comment, "GT_MEANREV") >= 0) return POS_MEANREV;
   return POS_TREND;
}

void CleanupGlobals()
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

int GetOpenPosition(ulong &ticketOut, long &posIdOut, ENUM_POS_MODE &modeOut)
{
   ticketOut = 0; posIdOut = 0; modeOut = POS_NONE;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      ticketOut = t;
      posIdOut  = (long)PositionGetInteger(POSITION_IDENTIFIER);
      modeOut   = GetPosMode(posIdOut, PositionGetString(POSITION_COMMENT));
      return (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   }
   return 0;
}

void RecordTrendPositionClose(const long pid, const double totalNet, const datetime barTime)
{
   if(pid <= 0 || pid == lastProcessedTrendPid) return;
   lastProcessedTrendPid = pid;
   if(totalNet < 0.0)
   {
      trendConsecLosses++;
      if(InpTrendConsecLossTrigger > 0 && InpTrendConsecCoolBars > 0 &&
         trendConsecLosses >= InpTrendConsecLossTrigger)
      {
         lastTrendConsecTriggerBar = barTime;
         if(InpDiagLog)
            PrintFormat("⏸ [TREND] 连续亏损满 %d 单，启动双向冷静期 %d 根M5（%d分钟）",
                        trendConsecLosses, InpTrendConsecCoolBars, InpTrendConsecCoolBars * 5);
      }
   }
   else
   {
      trendConsecLosses = 0;
   }
}

struct HistPosSummary
{
   long     pid;
   bool     isTrend;
   bool     isMR;
   bool     hasOut;
   datetime closeTime;
   double   totalNet;
};

int FindHistPosSummary(const HistPosSummary &list[], const long pid)
{
   int n = ArraySize(list);
   for(int i = 0; i < n; i++)
   {
      if(list[i].pid == pid)
         return i;
   }
   return -1;
}

void RestoreCooldownStateFromHistory()
{
   if(g_StateRestored) return;
   if(MQLInfoInteger(MQL_TESTER) != 0)
   {
      g_StateRestored = true;
      return;
   }

   datetime tCur = TimeCurrent();
   datetime tSrv = TimeTradeServer();
   datetime nowSrv = (tSrv > tCur ? tSrv : tCur);
   if(nowSrv <= 0) return;

   if(!HistorySelect(nowSrv - 14 * 86400, nowSrv + 86400)) return;

   lastMRLossBar             = 0;
   trendConsecLosses         = 0;
   lastTrendConsecTriggerBar = 0;
   lastProcessedTrendPid     = 0;

   HistPosSummary list[];
   int totalDeals = HistoryDealsTotal();

   // 第一遍：收集本策略开仓的仓位及其入场盈亏/手续费
   for(int i = 0; i < totalDeals; i++)
   {
      ulong dt = HistoryDealGetTicket(i);
      if(dt == 0) continue;
      if(HistoryDealGetString(dt, DEAL_SYMBOL) != _Symbol) continue;

      ENUM_DEAL_ENTRY ent = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY);
      if(ent != DEAL_ENTRY_IN) continue;
      if((long)HistoryDealGetInteger(dt, DEAL_MAGIC) != InpMagicNum) continue;

      string cmt = HistoryDealGetString(dt, DEAL_COMMENT);
      bool isTrend = (StringFind(cmt, "GT_TREND") >= 0);
      bool isMR    = (StringFind(cmt, "GT_MEANREV") >= 0);
      if(!isTrend && !isMR) continue;

      long pid = (long)HistoryDealGetInteger(dt, DEAL_POSITION_ID);
      if(pid <= 0) continue;

      int idx = FindHistPosSummary(list, pid);
      if(idx < 0)
      {
         idx = ArraySize(list);
         ArrayResize(list, idx + 1);
         list[idx].pid       = pid;
         list[idx].isTrend   = false;
         list[idx].isMR      = false;
         list[idx].hasOut    = false;
         list[idx].closeTime = 0;
         list[idx].totalNet  = 0.0;
      }
      if(isTrend) list[idx].isTrend = true;
      if(isMR)    list[idx].isMR    = true;
      list[idx].totalNet += HistoryDealGetDouble(dt, DEAL_PROFIT) +
                            HistoryDealGetDouble(dt, DEAL_SWAP) +
                            HistoryDealGetDouble(dt, DEAL_COMMISSION);
   }

   // 第二遍：汇总对应仓位的平仓成交（不强卡 magic，兼容手动平掉 EA 仓位）
   for(int i = 0; i < totalDeals; i++)
   {
      ulong dt = HistoryDealGetTicket(i);
      if(dt == 0) continue;
      if(HistoryDealGetString(dt, DEAL_SYMBOL) != _Symbol) continue;

      ENUM_DEAL_ENTRY ent = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY);
      if(ent != DEAL_ENTRY_OUT && ent != DEAL_ENTRY_OUT_BY && ent != DEAL_ENTRY_INOUT) continue;

      long pid = (long)HistoryDealGetInteger(dt, DEAL_POSITION_ID);
      int idx = FindHistPosSummary(list, pid);
      if(idx < 0) continue;

      list[idx].hasOut = true;
      datetime dealTime = (datetime)HistoryDealGetInteger(dt, DEAL_TIME);
      if(dealTime > list[idx].closeTime)
         list[idx].closeTime = dealTime;
      list[idx].totalNet += HistoryDealGetDouble(dt, DEAL_PROFIT) +
                            HistoryDealGetDouble(dt, DEAL_SWAP) +
                            HistoryDealGetDouble(dt, DEAL_COMMISSION);
   }

   // 提取已平仓记录并按平仓时间升序插入排序
   HistPosSummary closedList[];
   int nAll = ArraySize(list);
   for(int i = 0; i < nAll; i++)
   {
      if(!list[i].hasOut) continue;
      int sz = ArraySize(closedList);
      ArrayResize(closedList, sz + 1);
      int pos = sz;
      while(pos > 0 && closedList[pos - 1].closeTime > list[i].closeTime)
      {
         closedList[pos] = closedList[pos - 1];
         pos--;
      }
      closedList[pos] = list[i];
   }

   int m5Sec = PeriodSeconds(PERIOD_M5);
   int nClosed = ArraySize(closedList);
   for(int i = 0; i < nClosed; i++)
   {
      datetime closeBar = (datetime)(closedList[i].closeTime - (closedList[i].closeTime % m5Sec));
      if(closedList[i].isTrend)
      {
         if(InpTrendConsecLossTrigger > 0 && InpTrendConsecCoolBars > 0 && lastTrendConsecTriggerBar > 0)
         {
            int passedBefore = (int)((closeBar - lastTrendConsecTriggerBar) / m5Sec);
            if(passedBefore >= InpTrendConsecCoolBars)
            {
               trendConsecLosses = 0;
               lastTrendConsecTriggerBar = 0;
            }
         }
         lastProcessedTrendPid = closedList[i].pid;
         if(closedList[i].totalNet < 0.0)
         {
            trendConsecLosses++;
            if(InpTrendConsecLossTrigger > 0 && InpTrendConsecCoolBars > 0 &&
               trendConsecLosses >= InpTrendConsecLossTrigger)
               lastTrendConsecTriggerBar = closeBar;
         }
         else
         {
            trendConsecLosses = 0;
            lastTrendConsecTriggerBar = 0;
         }
      }
      if(closedList[i].isMR)
      {
         if(closedList[i].totalNet < 0.0 && closeBar > lastMRLossBar)
            lastMRLossBar = closeBar;
      }
   }

   datetime curBar = iTime(_Symbol, PERIOD_M5, 0);
   int trendCoolRem = 0;
   if(curBar > 0 && InpTrendConsecLossTrigger > 0 && InpTrendConsecCoolBars > 0 && lastTrendConsecTriggerBar > 0)
   {
      int passed = (int)((curBar - lastTrendConsecTriggerBar) / m5Sec);
      if(passed >= InpTrendConsecCoolBars)
      {
         trendConsecLosses = 0;
         lastTrendConsecTriggerBar = 0;
      }
      else
      {
         trendCoolRem = InpTrendConsecCoolBars - passed;
      }
   }

   int mrCoolRem = 0;
   if(curBar > 0 && InpMRCooldownBars > 0 && lastMRLossBar > 0)
   {
      int mrPassed = (int)((curBar - lastMRLossBar) / m5Sec);
      if(mrPassed >= InpMRCooldownBars)
         lastMRLossBar = 0;
      else
         mrCoolRem = InpMRCooldownBars - mrPassed;
   }

   g_StateRestored = true;
   if(trendConsecLosses > 0 || trendCoolRem > 0 || mrCoolRem > 0)
      PrintFormat("🔄 [INIT] 已从历史成交恢复风控状态 | Trend连亏=%d | Trend冷静剩余=%d根M5 | MeanRev冷却剩余=%d根M5",
                  trendConsecLosses, trendCoolRem, mrCoolRem);
   else
      Print("🔄 [INIT] 历史风控状态校验完成：当前无连亏/冷却记录");
}

bool CloseAllPositions(const bool skipTrendConsecLoss = false)
{
   bool ok = true;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      long pid = (long)PositionGetInteger(POSITION_IDENTIFIER);
      ENUM_POS_MODE pm = GetPosMode(pid, PositionGetString(POSITION_COMMENT));
      double estNet = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(skipTrendConsecLoss && pm == POS_TREND && pid > 0)
         lastProcessedTrendPid = pid;
      if(trade.PositionClose(t) && trade.ResultRetcode() == TRADE_RETCODE_DONE)
      {
         DeletePosMeta(pid);
         if(skipTrendConsecLoss) continue;
         // 同步统计平仓盈亏，防止 OnTradeTransaction 异步延迟导致连亏冷静期漏放反手单
         double exactNet = estNet;
         if(HistorySelectByPosition(pid) && HistoryDealsTotal() > 0)
         {
            double sumNet = 0.0;
            bool hasOut = false;
            for(int k = 0; k < HistoryDealsTotal(); k++)
            {
               ulong dt = HistoryDealGetTicket(k);
               ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY);
               if(de == DEAL_ENTRY_OUT || de == DEAL_ENTRY_OUT_BY) hasOut = true;
               sumNet += HistoryDealGetDouble(dt, DEAL_PROFIT) +
                         HistoryDealGetDouble(dt, DEAL_SWAP) +
                         HistoryDealGetDouble(dt, DEAL_COMMISSION);
            }
            if(hasOut) exactNet = sumNet;
         }
         datetime barTime = iTime(_Symbol, PERIOD_M5, 0);
         if(pm == POS_TREND)
            RecordTrendPositionClose(pid, exactNet, barTime);
         else if(pm == POS_MEANREV && exactNet < 0.0)
            lastMRLossBar = barTime;
      }
      else
      {
         PrintFormat("❌ 平仓失败 #%I64u retcode=%u %s", t, trade.ResultRetcode(), trade.ResultRetcodeDescription());
         ok = false;
      }
   }
   return ok;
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
      lastNewsPauseReason = pauseReason;
   }
   else if(!inPause && wasInNewsPause)
   {
      Print("▶ [NEWS] 避险暂停结束，恢复正常开仓监听");
      wasInNewsPause = false;
      lastNewsPauseReason = "";
      loggedProtectedPid = 0;
   }

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   int dir = GetOpenPosition(t, pid, pm);
   if(dir == 0) return;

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
      PrintFormat("🛡 [NEWS] 触发事件避险全平(%s)，平仓 #%I64u", triggerDesc, t);
      CloseAllPositions(true);
      return;
   }

   if(activeAction == NEWS_POS_CLOSE_UNPROTECTED)
   {
      if(!IsPositionProtected(t))
      {
         PrintFormat("🛡 [NEWS] 触发事件避险(%s)，持仓 #%I64u 尚未保本，提前平仓", triggerDesc, t);
         CloseAllPositions(true);
      }
      else if(loggedProtectedPid != pid)
      {
         loggedProtectedPid = pid;
         PrintFormat("🛡 [NEWS] 临近事件(%s)，持仓 #%I64u 已保本锁盈，保留并继续移动止损保护", triggerDesc, t);
      }
   }
}

// ==================== 主引擎：GoldTrend ====================
int AnchorDir()
{
   if(InpAnchor == ANCHOR_OFF || hEMA_Anchor == INVALID_HANDLE) return 0;
   double e[];
   ArraySetAsSeries(e, true);
   if(CopyBuffer(hEMA_Anchor, 0, 1, 1, e) != 1) return 0;
   double c1 = iClose(_Symbol, anchorTF, 1);
   if(c1 <= 0.0 || e[0] <= 0.0) return 0;
   return (c1 > e[0]) ? 1 : -1;
}

bool OpenTrendPosition(const int dir, const double atrVal)
{
   double R = atrVal * InpTrendSL_ATR;
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   if(R < minDist)
   {
      if(InpDiagLog)
         PrintFormat("⚠ [TREND] %s未开单：止损距%.*f小于经纪商最小距离%.*f",
                     dir > 0 ? "做多" : "做空", digits, R, digits, minDist);
      return false;
   }

   bool ok = false;
   if(dir > 0)
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double sl = NormalizeDouble(price - R, digits);
      double tp = (InpTrendTP_R > 0.0 ? NormalizeDouble(price + R * InpTrendTP_R, digits) : 0.0);
      ok = trade.Buy(InpLots, _Symbol, price, sl, tp, "GT_TREND");
   }
   else
   {
      double price = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl = NormalizeDouble(price + R, digits);
      double tp = (InpTrendTP_R > 0.0 ? NormalizeDouble(price - R * InpTrendTP_R, digits) : 0.0);
      ok = trade.Sell(InpLots, _Symbol, price, sl, tp, "GT_TREND");
   }
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      PrintFormat("❌ [TREND] 开仓失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return false;
   }

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   if(GetOpenPosition(t, pid, pm) != 0 && pid > 0)
      SaveTrendMeta(pid, atrVal);
   PrintFormat("✅ [TREND] 开%s %.2f手 ATR=%.*f R=%.*f", dir > 0 ? "多" : "空", InpLots, digits, atrVal, digits, R);
   return true;
}

bool EvaluateTrendOnNewBar(const double erVal, const double atrVal, const datetime curBar, bool &openedOrHandledTrend)
{
   openedOrHandledTrend = false;
   if(!InpEnableTrend) return true;

   // 若连亏冷静期已满，自动清零计数并解除冷静
   if(InpTrendConsecLossTrigger > 0 && InpTrendConsecCoolBars > 0 && lastTrendConsecTriggerBar > 0)
   {
      int consecPassed = (int)((curBar - lastTrendConsecTriggerBar) / PeriodSeconds(PERIOD_M5));
      if(consecPassed >= InpTrendConsecCoolBars)
      {
         trendConsecLosses = 0;
         lastTrendConsecTriggerBar = 0;
         if(InpDiagLog) Print("▶ [TREND] 连亏冷静期结束，恢复趋势信号监听");
      }
   }

   double ema[];
   ArraySetAsSeries(ema, true);
   if(CopyBuffer(hEMA_M5, 0, 1, 3, ema) != 3) return false;

   double slope    = ema[0] - ema[1];
   double minSlope = InpTrendMinSlopeATR * atrVal;
   bool   slopeOk  = (MathAbs(slope) > minSlope);
   int    rawTurn  = 0;
   if(slope < 0.0 && ema[1] >= ema[2]) rawTurn = -1;
   if(slope > 0.0 && ema[1] <= ema[2]) rawTurn =  1;

   int confirmBars = MathMax(1, InpTrendConfirmBars);
   if(rawTurn != 0)
   {
      pendingTurnDir = rawTurn;
      pendingTurnAge = 0;
   }
   else if(pendingTurnDir != 0)
   {
      pendingTurnAge++;
      if(pendingTurnAge >= confirmBars ||
         (pendingTurnDir > 0 && slope <= 0.0) ||
         (pendingTurnDir < 0 && slope >= 0.0))
      {
         pendingTurnDir = 0;
         pendingTurnAge = 0;
      }
   }
   if(pendingTurnDir == 0) return true;

   int    signal  = pendingTurnDir;
   string sideTxt = (signal > 0 ? "做多" : "做空");
   string ageTag  = (pendingTurnAge > 0 ? StringFormat("[确认+%d]", pendingTurnAge) : "");

   string newsBlockReason = "";
   if(IsEntryBlockedByNews(newsBlockReason))
   {
      if(InpDiagLog)
         PrintFormat("ℹ [TREND] EMA拐头%s%s未开单：%s", sideTxt, ageTag, newsBlockReason);
      pendingTurnDir = 0;
      pendingTurnAge = 0;
      return true;
   }

   if(!slopeOk)
   {
      if(InpDiagLog)
         PrintFormat("ℹ [TREND] EMA拐头%s%s未开单：斜率不足(|ΔEMA|=%.3f<=门槛%.3f)",
                     sideTxt, ageTag, MathAbs(slope), minSlope);
      return true;
   }

   if(InpTrendUseERFilter && erVal < InpERMin)
   {
      if(InpDiagLog)
         PrintFormat("ℹ [TREND] EMA拐头%s%s未开单：横盘ER=%.2f<%.2f（交由横盘模块）",
                     sideTxt, ageTag, erVal, InpERMin);
      return true;
   }

   int anchor = AnchorDir();
   if(anchor != 0 && signal != anchor)
   {
      if(InpDiagLog)
         PrintFormat("ℹ [TREND] EMA拐头%s%s未开单：逆趋势锚方向(锚=%s, ER=%.2f)",
                     sideTxt, ageTag, anchor > 0 ? "多" : "空", erVal);
      return true;
   }

   // Trend 连亏双向冷静期检查（不挡第1次亏损后的反手，仅防连亏拉锯）
   if(InpTrendConsecLossTrigger > 0 && InpTrendConsecCoolBars > 0 && lastTrendConsecTriggerBar > 0)
   {
      int consecPassed = (int)((curBar - lastTrendConsecTriggerBar) / PeriodSeconds(PERIOD_M5));
      if(consecPassed < InpTrendConsecCoolBars)
      {
         if(InpDiagLog)
            PrintFormat("ℹ [TREND] EMA拐头%s%s未开单：连亏(%d单)冷静期中(剩%d根M5)",
                        sideTxt, ageTag, trendConsecLosses, InpTrendConsecCoolBars - consecPassed);
         pendingTurnDir = 0;
         pendingTurnAge = 0;
         return true;
      }
   }

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   int dir = GetOpenPosition(t, pid, pm);

   if(dir != 0)
   {
      if(pm == POS_TREND)
      {
         if(dir == signal)
         {
            if(InpDiagLog) PrintFormat("ℹ [TREND] EMA拐头%s%s跳过：已持有同向Trend单", sideTxt, ageTag);
            pendingTurnDir = 0; pendingTurnAge = 0;
            return true;
         }
         if(!CloseAllPositions())
         {
            Print("⚠ [TREND] 平旧趋势单失败，放弃反手");
            return true;
         }
         // 平旧单若正好触发连亏冷静期，立刻中止反手开新单
         if(InpTrendConsecLossTrigger > 0 && InpTrendConsecCoolBars > 0 && lastTrendConsecTriggerBar > 0)
         {
            int consecPassed2 = (int)((curBar - lastTrendConsecTriggerBar) / PeriodSeconds(PERIOD_M5));
            if(consecPassed2 < InpTrendConsecCoolBars)
            {
               if(InpDiagLog)
                  PrintFormat("ℹ [TREND] 平旧单后触发连亏(%d单)冷静期，放弃反手%s(剩%d根M5)",
                              trendConsecLosses, sideTxt, InpTrendConsecCoolBars - consecPassed2);
               pendingTurnDir = 0;
               pendingTurnAge = 0;
               return true;
            }
         }
      }
      else // POS_MEANREV
      {
         if(!InpTrendOverrideMR)
         {
            if(InpDiagLog) PrintFormat("ℹ [TREND] EMA拐头%s%s跳过：当前持有MeanRev单且已关闭覆盖", sideTxt, ageTag);
            return true;
         }
         PrintFormat("🔄 [TREND] 强趋势%s%s触发，平掉持仓中的MeanRev单切入趋势", sideTxt, ageTag);
         if(!CloseAllPositions()) return true;
      }
   }

   string entryReason = "";
   if(!CommonEntryAllowed(false, entryReason))
   {
      if(InpDiagLog)
         PrintFormat("ℹ [TREND] EMA拐头%s%s未开单：%s", sideTxt, ageTag, entryReason);
      return true;
   }

   if(InpTrendMaxATR > 0.0 && atrVal > InpTrendMaxATR)
   {
      if(InpDiagLog)
         PrintFormat("ℹ [TREND] EMA拐头%s%s未开单：极端暴走ATR=%.2f>上限%.2f（避让插针）",
                     sideTxt, ageTag, atrVal, InpTrendMaxATR);
      pendingTurnDir = 0;
      pendingTurnAge = 0;
      return true;
   }

   if(OpenTrendPosition(signal, atrVal))
   {
      openedOrHandledTrend = true;
      pendingTurnDir = 0;
      pendingTurnAge = 0;
   }
   return true;
}

void RefreshZScoreCache()
{
   if(hZ_SMA == INVALID_HANDLE || hZ_SD == INVALID_HANDLE) return;
   double sma[], sd[];
   ArraySetAsSeries(sma, true);
   ArraySetAsSeries(sd, true);
   if(CopyBuffer(hZ_SMA, 0, 1, 1, sma) == 1 && CopyBuffer(hZ_SD, 0, 1, 1, sd) == 1)
   {
      if(MathIsValidNumber(sma[0]) && sma[0] > 0.0 && MathIsValidNumber(sd[0]) && sd[0] > 0.0)
      {
         cachedZSMA = sma[0];
         cachedZSD  = sd[0];
      }
   }
}

void ManageTrendTrailing(const ulong ticket, const long posId, const int dir)
{
   if(!PositionSelectByTicket(ticket)) return;

   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double open   = PositionGetDouble(POSITION_PRICE_OPEN);
   double curSL  = PositionGetDouble(POSITION_SL);
   double curTP  = PositionGetDouble(POSITION_TP);

   string kAtr = GvKey("ATR", posId);
   double atrVal = 0.0;
   if(GlobalVariableCheck(kAtr))
      atrVal = GlobalVariableGet(kAtr);
   else
   {
      double a[];
      ArraySetAsSeries(a, true);
      if(CopyBuffer(hATR_M5, 0, 1, 1, a) == 1 && a[0] > 0.0) { atrVal = a[0]; GlobalVariableSet(kAtr, atrVal); }
   }
   if(atrVal <= 0.0) return;

   double R         = atrVal * InpTrendSL_ATR;
   double trailDist = atrVal * InpTrendTrail_ATR;
   double step      = MathMax(atrVal * InpTrendTrailStep_ATR, _Point);
   double minDist   = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;

   if(dir > 0)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double profit = bid - open;
      if(profit < R * InpTrendBE_R) return;

      bool highTightened = false;
      if(InpTrendHighTrailMinR > 0.0 && InpTrendHighTrail_ATR > 0.0 && profit >= R * InpTrendHighTrailMinR)
      {
         double highDist = atrVal * InpTrendHighTrail_ATR;
         if(highDist < trailDist)
         {
            trailDist = highDist;
            highTightened = true;
         }
      }

      double zLive = 0.0;
      bool tightened = false;
      if(InpTrendTightZ > 0.0 && cachedZSD > 0.0 && profit >= R * InpTrendTightMinR)
      {
         zLive = (bid - cachedZSMA) / cachedZSD;
         if(zLive >= InpTrendTightZ)
         {
            trailDist = MathMin(trailDist, atrVal * InpTrendTightTrail_ATR);
            tightened = true;
         }
      }

      double newSL = MathMax(open + InpTrendBE_OffsetUSD, bid - trailDist);
      newSL = MathMin(newSL, bid - minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0.0 && newSL < curSL + step) return;
      if(trade.PositionModify(ticket, newSL, curTP))
      {
         if(InpDiagLog)
         {
            string tag = tightened ? StringFormat("[Z=%.2f收紧]", zLive) : (highTightened ? "[高盈收紧]" : "");
            PrintFormat("🔒 [TREND] 多单移损%s #%I64u SL: %.*f -> %.*f",
                        tag, ticket, digits, curSL, digits, newSL);
         }
      }
      else
         PrintFormat("⚠ [TREND] 移损失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
   else
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double profit = open - ask;
      if(profit < R * InpTrendBE_R) return;

      bool highTightened = false;
      if(InpTrendHighTrailMinR > 0.0 && InpTrendHighTrail_ATR > 0.0 && profit >= R * InpTrendHighTrailMinR)
      {
         double highDist = atrVal * InpTrendHighTrail_ATR;
         if(highDist < trailDist)
         {
            trailDist = highDist;
            highTightened = true;
         }
      }

      double zLive = 0.0;
      bool tightened = false;
      if(InpTrendTightZ > 0.0 && cachedZSD > 0.0 && profit >= R * InpTrendTightMinR)
      {
         zLive = (cachedZSMA - ask) / cachedZSD;
         if(zLive >= InpTrendTightZ)
         {
            trailDist = MathMin(trailDist, atrVal * InpTrendTightTrail_ATR);
            tightened = true;
         }
      }

      double newSL = MathMin(open - InpTrendBE_OffsetUSD, ask + trailDist);
      newSL = MathMax(newSL, ask + minDist);
      newSL = NormalizeDouble(newSL, digits);
      if(curSL > 0.0 && newSL > curSL - step) return;
      if(trade.PositionModify(ticket, newSL, curTP))
      {
         if(InpDiagLog)
         {
            string tag = tightened ? StringFormat("[Z=%.2f收紧]", zLive) : (highTightened ? "[高盈收紧]" : "");
            PrintFormat("🔒 [TREND] 空单移损%s #%I64u SL: %.*f -> %.*f",
                        tag, ticket, digits, curSL, digits, newSL);
         }
      }
      else
         PrintFormat("⚠ [TREND] 移损失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

// ==================== 补位引擎：MeanRev（C2 低波 BB1.8 + RSI7 中轨回归） ====================
bool OpenMeanRevOrder(const int dir, const double rawSL, const double midTP, const datetime curBar)
{
   int    digits  = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double price   = (dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID));
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   string sideTxt = (dir > 0 ? "做多" : "做空");

   double slDist = (dir > 0 ? (price - rawSL) : (rawSL - price));
   if(slDist <= 0.0)
   {
      if(InpDiagLog) PrintFormat("ℹ [MEANREV] 触轨%s未开单：原始止损无效(slDist=%.3f)", sideTxt, slDist);
      return false;
   }
   if(InpMRMaxSLUSD > 0.0 && slDist > InpMRMaxSLUSD)
   {
      if(InpDiagLog) PrintFormat("ℹ [MEANREV] 触轨%s未开单：止损过大($%.2f>上限$%.2f)", sideTxt, slDist, InpMRMaxSLUSD);
      return false;
   }
   if(InpMRMinSLUSD > 0.0 && slDist < InpMRMinSLUSD) slDist = InpMRMinSLUSD;
   if(slDist < minDist) slDist = minDist;

   double tpDist = (dir > 0 ? (midTP - price) : (price - midTP));
   if(tpDist < minDist)
   {
      if(InpDiagLog) PrintFormat("ℹ [MEANREV] 触轨%s未开单：距中轨TP过近($%.2f<最小距离$%.2f)", sideTxt, tpDist, minDist);
      return false;
   }

   double sl = NormalizeDouble(dir > 0 ? (price - slDist) : (price + slDist), digits);
   double tp = NormalizeDouble(midTP, digits);

   bool ok = (dir > 0)
             ? trade.Buy(InpLots, _Symbol, price, sl, tp, "GT_MEANREV")
             : trade.Sell(InpLots, _Symbol, price, sl, tp, "GT_MEANREV");
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      PrintFormat("❌ [MEANREV] 开仓失败 retcode=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return false;
   }

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   if(GetOpenPosition(t, pid, pm) != 0 && pid > 0)
      SaveMeanRevMeta(pid, curBar);
   PrintFormat("✅ [MEANREV] 开%s %.2f手 SL=$%.2f TP=$%.2f(中轨)", dir > 0 ? "多" : "空", InpLots, slDist, tpDist);
   return true;
}

void EvaluateMeanRevOnNewBar(const double erVal, const double atrVal, const datetime curBar)
{
   if(!InpEnableMeanRev) return;

   // 先读取刚收盘 M5 K 线与布林轨，确保只要触轨就能打印完整未开单原因
   MqlRates bars[];
   ArraySetAsSeries(bars, true);
   if(CopyRates(_Symbol, PERIOD_M5, 1, 2, bars) < 2) return;
   MqlRates b1 = bars[0];

   double u[], m[], l[];
   ArraySetAsSeries(u, true); ArraySetAsSeries(m, true); ArraySetAsSeries(l, true);
   if(CopyBuffer(hBB_M5, 1, 1, 1, u) != 1) return;
   if(CopyBuffer(hBB_M5, 0, 1, 1, m) != 1) return;
   if(CopyBuffer(hBB_M5, 2, 1, 1, l) != 1) return;
   double upper = u[0], middle = m[0], lower = l[0];

   bool touchLower = (b1.low  <= lower);
   bool touchUpper = (b1.high >= upper);
   if(!touchLower && !touchUpper) return;

   double rsi[];
   ArraySetAsSeries(rsi, true);
   if(CopyBuffer(hRSI_M5, 0, 1, 2, rsi) < 2) return;
   double rsiMin2 = MathMin(rsi[0], rsi[1]);
   double rsiMax2 = MathMax(rsi[0], rsi[1]);

   // 公共门槛评估
   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   int openDir = GetOpenPosition(t, pid, pm);
   bool posOK  = (openDir == 0);

   bool erOK = (InpMRMaxER <= 0.0 || erVal < InpMRMaxER);

   double adxVal = 0.0;
   bool adxReadOK = true;
   bool adxOK = true;
   if(InpMRMaxADX > 0.0)
   {
      adxReadOK = ReadM15ADX(adxVal);
      adxOK     = (adxReadOK && adxVal < InpMRMaxADX);
   }

   int coolRemain = 0;
   if(InpMRCooldownBars > 0 && lastMRLossBar > 0)
   {
      int barsPassed = (int)((curBar - lastMRLossBar) / PeriodSeconds(PERIOD_M5));
      if(barsPassed < InpMRCooldownBars)
         coolRemain = InpMRCooldownBars - barsPassed;
   }
   bool coolOK = (coolRemain == 0);

   string entryReason = "";
   bool entryOK = CommonEntryAllowed(true, entryReason);

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double minMidRoom = InpMRMinMidDistATR * atrVal;

   bool buyRev  = (!InpMRRequireReversal || b1.close > b1.open);
   bool sellRev = (!InpMRRequireReversal || b1.close < b1.open);

   // 构造公共失败原因片段
   string commonFail = "";
   if(!posOK)      AppendReason(commonFail, StringFormat("已有持仓(%s)", pm == POS_TREND ? "TREND" : "MEANREV"));
   if(!erOK)       AppendReason(commonFail, StringFormat("ER=%.2f>=%.2f(趋势态)", erVal, InpMRMaxER));
   if(!adxOK)      AppendReason(commonFail, adxReadOK ? StringFormat("M15_ADX=%.1f>=%.1f(洗盘)", adxVal, InpMRMaxADX) : "M15_ADX读取失败");
   if(!coolOK)     AppendReason(commonFail, StringFormat("亏损冷却中(剩%d根M5)", coolRemain));
   if(!entryOK)    AppendReason(commonFail, entryReason);

   if(touchLower)
   {
      double midRoom = middle - ask;
      bool rsiOK  = (rsiMin2 <= InpRSILow);
      bool roomOK = (midRoom >= minMidRoom);
      if(posOK && erOK && adxOK && coolOK && entryOK && buyRev && rsiOK && roomOK)
      {
         double rawSL = b1.low - InpMRSLBufATR * atrVal;
         OpenMeanRevOrder(1, rawSL, middle, curBar);
         return;
      }
      if(InpDiagLog)
      {
         string reasons = commonFail;
         if(!buyRev)  AppendReason(reasons, StringFormat("未收阳(O=%.*f C=%.*f)", _Digits, b1.open, _Digits, b1.close));
         if(!rsiOK)   AppendReason(reasons, StringFormat("RSI7=%.1f>%.1f", rsiMin2, InpRSILow));
         if(!roomOK)  AppendReason(reasons, StringFormat("距中轨$%.2f<$%.2f", midRoom, minMidRoom));
         PrintFormat("ℹ [MEANREV] 触下轨未开多 | low=%.*f<=下轨=%.*f | 原因: %s",
                     _Digits, b1.low, _Digits, lower, reasons);
      }
   }

   if(touchUpper)
   {
      double midRoom = bid - middle;
      bool rsiOK  = (rsiMax2 >= InpRSIHigh);
      bool roomOK = (midRoom >= minMidRoom);
      if(posOK && erOK && adxOK && coolOK && entryOK && sellRev && rsiOK && roomOK)
      {
         double rawSL = b1.high + InpMRSLBufATR * atrVal;
         OpenMeanRevOrder(-1, rawSL, middle, curBar);
         return;
      }
      if(InpDiagLog)
      {
         string reasons = commonFail;
         if(!sellRev) AppendReason(reasons, StringFormat("未收阴(O=%.*f C=%.*f)", _Digits, b1.open, _Digits, b1.close));
         if(!rsiOK)   AppendReason(reasons, StringFormat("RSI7=%.1f<%.1f", rsiMax2, InpRSIHigh));
         if(!roomOK)  AppendReason(reasons, StringFormat("距中轨$%.2f<$%.2f", midRoom, minMidRoom));
         PrintFormat("ℹ [MEANREV] 触上轨未开空 | high=%.*f>=上轨=%.*f | 原因: %s",
                     _Digits, b1.high, _Digits, upper, reasons);
      }
   }
}

void ManageMeanRevPosition(const ulong ticket, const long posId, const datetime curBar)
{
   if(InpMRMaxHoldBars <= 0) return;
   if(!PositionSelectByTicket(ticket)) return;

   string kBar = GvKey("BAR", posId);
   datetime openBar = (GlobalVariableCheck(kBar) ? (datetime)GlobalVariableGet(kBar) : (datetime)PositionGetInteger(POSITION_TIME));
   int heldBars = (int)((curBar - openBar) / PeriodSeconds(PERIOD_M5));
   if(heldBars >= InpMRMaxHoldBars)
   {
      if(trade.PositionClose(ticket) && trade.ResultRetcode() == TRADE_RETCODE_DONE)
      {
         DeletePosMeta(posId);
         PrintFormat("⏱ [MEANREV] 持仓满 %d 根M5超时平仓 #%I64u", InpMRMaxHoldBars, ticket);
      }
   }
}

// ==================== 授权校验函数 ====================
datetime GetAuthCheckTime()
{
   datetime t = TimeCurrent();
   datetime srv = TimeTradeServer();
   datetime gmt = TimeGMT();
   if(srv > t) t = srv;
   if(gmt > t) t = gmt;
   return t;
}

ENUM_AUTH_STATUS CheckAccountAuth(string &reason)
{
   reason = "";

   // 1. 禁止回测/参数优化
   if(!AUTH_ALLOW_TESTER &&
      (MQLInfoInteger(MQL_TESTER) != 0 || MQLInfoInteger(MQL_OPTIMIZATION) != 0))
   {
      reason = "禁止在策略测试器或优化模式中运行";
      return AUTH_DENIED;
   }

   // 2. 到期时间校验（综合服务器时间/行情时间/GMT，防止回拨本地时间绕过）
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

   // 3. 登录账号校验（终端刚启动尚未连上服务器时 login 可能短暂为 0，暂缓放行但不卸载）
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

   // 4. 券商/服务器校验（注意 MQL5 的 StringToLower 为原地修改）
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
   string msg = "GoldTrend_MeanRev 授权校验失败：" + reason;
   Print("❌ [AUTH] ", msg);
   if(MQLInfoInteger(MQL_TESTER) == 0)
      Alert(msg);
   ExpertRemove();
}

// ==================== 生命周期函数 ====================
int OnInit()
{
   g_AuthPassed    = false;
   g_AuthRemoved   = false;
   g_AuthLogged    = false;
   g_StateRestored = false;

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
      PrintFormat("⏳ [AUTH] %s（连接完成后将在 OnTick 自动完成校验，校验通过前不会执行交易）", authReason);
   }

   sessStartMin = ParseHHMM(InpSessionStart);
   sessEndMin   = ParseHHMM(InpSessionEnd);
   friCloseMin  = ParseHHMM(InpFridayCloseTime);
   mrStartMin   = ParseHHMM(InpMRSessStart);
   mrEndMin     = ParseHHMM(InpMRSessEnd);
   if(sessStartMin < 0 || sessEndMin < 0 || friCloseMin < 0 || mrStartMin < 0 || mrEndMin < 0)
   {
      Print("❌ 时间参数格式错误，应为 HH:MM");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(InpLots <= 0.0 || InpTrendEMAPeriod < 2 || InpATRPeriod < 1 || InpERPeriod < 2 || InpBBPeriod < 2)
   {
      Print("❌ 核心参数非法");
      return(INIT_PARAMETERS_INCORRECT);
   }

   hEMA_M5 = iMA(_Symbol, PERIOD_M5, InpTrendEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hATR_M5 = iATR(_Symbol, PERIOD_M5, InpATRPeriod);
   if(hEMA_M5 == INVALID_HANDLE || hATR_M5 == INVALID_HANDLE)
   {
      Print("❌ 基础指标句柄创建失败");
      return(INIT_FAILED);
   }

   if(InpAnchor != ANCHOR_OFF)
   {
      anchorTF = (InpAnchor == ANCHOR_H1 ? PERIOD_H1 : PERIOD_M15);
      hEMA_Anchor = iMA(_Symbol, anchorTF, InpAnchorEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
      if(hEMA_Anchor == INVALID_HANDLE) return(INIT_FAILED);
   }

   if(InpEnableMeanRev)
   {
      hBB_M5  = iBands(_Symbol, PERIOD_M5, InpBBPeriod, 0, InpBBDeviation, PRICE_CLOSE);
      hRSI_M5 = iRSI(_Symbol, PERIOD_M5, InpRSIPeriod, PRICE_CLOSE);
      if(hBB_M5 == INVALID_HANDLE || hRSI_M5 == INVALID_HANDLE) return(INIT_FAILED);
      if(InpMRMaxADX > 0.0)
      {
         hADX_M15 = iADX(_Symbol, InpMRADXTimeframe, InpMRADXPeriod);
         if(hADX_M15 == INVALID_HANDLE) return(INIT_FAILED);
      }
   }

   if(InpTrendTightZ > 0.0)
   {
      hZ_SMA = iMA(_Symbol, PERIOD_M5, InpZPeriod, 0, MODE_SMA, PRICE_CLOSE);
      hZ_SD  = iStdDev(_Symbol, PERIOD_M5, InpZPeriod, 0, MODE_SMA, PRICE_CLOSE);
      if(hZ_SMA == INVALID_HANDLE || hZ_SD == INVALID_HANDLE) return(INIT_FAILED);
   }

   ArrayResize(newsEvents, 0);
   lastNewsFetchTime   = 0;
   newsFetchFailedOnce = false;
   lastNewsDigest      = "";
   customPauseEnabled  = false;
   customPauseStart    = 0;
   customPauseEnd      = 0;
   wasInNewsPause      = false;
   lastNewsPauseReason = "";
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
         Print("❌ 手动预约暂停时间格式错误或结束<=开始（示例: 2026.12.10 01:00）");
         return(INIT_PARAMETERS_INCORRECT);
      }
      datetime nowCustom = GetNowUTC() + InpCustomPauseUTCOffset * 3600;
      if(customPauseEnd <= nowCustom)
      {
         PrintFormat("ℹ [NEWS] 手动预约暂停窗口已过期(%s ~ %s UTC%+d)，已自动忽略",
                     TimeToString(customPauseStart, TIME_DATE | TIME_MINUTES),
                     TimeToString(customPauseEnd, TIME_DATE | TIME_MINUTES),
                     InpCustomPauseUTCOffset);
         customPauseEnabled = false;
      }
      else
      {
         customPauseEnabled = true;
         PrintFormat("📅 [NEWS] 已启用手动预约暂停: %s ~ %s (UTC%+d)",
                     TimeToString(customPauseStart, TIME_DATE | TIME_MINUTES),
                     TimeToString(customPauseEnd, TIME_DATE | TIME_MINUTES),
                     InpCustomPauseUTCOffset);
      }
   }

   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);

   gvPrefix      = StringFormat("GTMR_%I64d_", InpMagicNum);
   lastM5BarTime = iTime(_Symbol, PERIOD_M5, 0);
   CleanupGlobals();
   if(g_AuthPassed)
      RestoreCooldownStateFromHistory();
   RefreshZScoreCache();
   RefreshNewsCalendar(true);

   PrintFormat("✅ GoldTrend_MeanRev v1.36 初始化成功 | Trend=%s(Confirm=%d, BE=%.2fR/+$%.2f, Trail=%.2fATR, HighTrail>=%.1fR->%.1fATR, TightZ>=%.1f(>=%.1fR)->%.1fATR, Cool=%d单/%d根, MaxATR=%.1f) MeanRev=%s(ADX<%.0f) Sess=%s-%s NewsFilter=%s(Pre=%dm) Lots=%.2f Magic=%I64d",
               InpEnableTrend ? "ON" : "OFF",
               InpTrendConfirmBars,
               InpTrendBE_R,
               InpTrendBE_OffsetUSD,
               InpTrendTrail_ATR,
               InpTrendHighTrailMinR,
               InpTrendHighTrail_ATR,
               InpTrendTightZ,
               InpTrendTightMinR,
               InpTrendTightTrail_ATR,
               InpTrendConsecLossTrigger,
               InpTrendConsecCoolBars,
               InpTrendMaxATR,
               InpEnableMeanRev ? "ON" : "OFF",
               InpMRMaxADX,
               InpSessionStart,
               InpSessionEnd,
               InpEnableNewsFilter ? "ON" : "OFF",
               InpNewsBeforeMin,
               InpLots, InpMagicNum);
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(hEMA_M5     != INVALID_HANDLE) IndicatorRelease(hEMA_M5);
   if(hATR_M5     != INVALID_HANDLE) IndicatorRelease(hATR_M5);
   if(hEMA_Anchor != INVALID_HANDLE) IndicatorRelease(hEMA_Anchor);
   if(hADX_M15    != INVALID_HANDLE) IndicatorRelease(hADX_M15);
   if(hBB_M5      != INVALID_HANDLE) IndicatorRelease(hBB_M5);
   if(hRSI_M5     != INVALID_HANDLE) IndicatorRelease(hRSI_M5);
   if(hZ_SMA      != INVALID_HANDLE) IndicatorRelease(hZ_SMA);
   if(hZ_SD       != INVALID_HANDLE) IndicatorRelease(hZ_SD);
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(!g_AuthPassed || g_AuthRemoved) return;
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(HistoryDealSelect(trans.deal))
   {
      if(HistoryDealGetString(trans.deal, DEAL_SYMBOL) == _Symbol &&
         (long)HistoryDealGetInteger(trans.deal, DEAL_MAGIC) == InpMagicNum)
      {
         ENUM_DEAL_ENTRY ent = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
         if(ent == DEAL_ENTRY_OUT || ent == DEAL_ENTRY_OUT_BY)
         {
            long pid = (long)HistoryDealGetInteger(trans.deal, DEAL_POSITION_ID);
            if(HistorySelectByPosition(pid))
            {
               bool isMR = false;
               bool isTrend = false;
               double totalNet = 0.0;
               for(int k = 0; k < HistoryDealsTotal(); k++)
               {
                  ulong dt = HistoryDealGetTicket(k);
                  if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY) == DEAL_ENTRY_IN)
                  {
                     string cmt = HistoryDealGetString(dt, DEAL_COMMENT);
                     if(StringFind(cmt, "GT_MEANREV") >= 0)
                        isMR = true;
                     else if(StringFind(cmt, "GT_TREND") >= 0)
                        isTrend = true;
                  }
                  totalNet += HistoryDealGetDouble(dt, DEAL_PROFIT) +
                              HistoryDealGetDouble(dt, DEAL_SWAP) +
                              HistoryDealGetDouble(dt, DEAL_COMMISSION);
               }
               datetime barTime = iTime(_Symbol, PERIOD_M5, 0);
               if(isMR && totalNet < 0.0)
                  lastMRLossBar = barTime;
               if(isTrend)
                  RecordTrendPositionClose(pid, totalNet, barTime);
            }
         }
      }
   }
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
   if(!g_StateRestored)
      RestoreCooldownStateFromHistory();

   if(IsFridayCloseTime())
      CloseAllPositions();

   ManageNewsProtectionAndStatus();

   datetime curBar = iTime(_Symbol, PERIOD_M5, 0);
   if(curBar != 0 && curBar != lastM5BarTime)
   {
      RefreshZScoreCache();
      double atr[];
      ArraySetAsSeries(atr, true);
      if(CopyBuffer(hATR_M5, 0, 1, 1, atr) == 1 && atr[0] > 0.0)
      {
         double erVal = CalcER(InpERPeriod);
         bool trendHandled = false;
         if(EvaluateTrendOnNewBar(erVal, atr[0], curBar, trendHandled))
         {
            if(!trendHandled)
               EvaluateMeanRevOnNewBar(erVal, atr[0], curBar);
            lastM5BarTime = curBar;
         }
      }
   }

   ulong t = 0; long pid = 0; ENUM_POS_MODE pm = POS_NONE;
   int dir = GetOpenPosition(t, pid, pm);
   if(dir != 0)
   {
      if(pm == POS_TREND)
         ManageTrendTrailing(t, pid, dir);
      else if(pm == POS_MEANREV)
         ManageMeanRevPosition(t, pid, curBar);
   }
}
//+------------------------------------------------------------------+
