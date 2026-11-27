// ==================================================================
// 【功能说明】EMA 金叉/死叉 市价开仓 + 回调限价加仓，带保本与阶梯移动止损，避开三大盘开盘
//
// 核心逻辑：
//   1. 信号周期(默认M15)上 EMA(5)/EMA(15) 交叉，只用已收盘K线确认
//   2. 金叉：平空、删挂单，市价开多 + Buy Limit(成交价-3美元)
//      死叉：平多、删挂单，市价开空 + Sell Limit(成交价+3美元)
//   3. 移动止损：盈利达 x 美元 → 止损移到开仓价(+偏移)；之后每多盈利 X1 美元，止损跟进 Y 美元
//      每张单按自己的开仓价独立计算，只往有利方向移动
//   4. 避开东京/伦敦/纽约开盘前后时段：
//      - 新信号忽略不开仓；反向信号照常平仓、删挂单
//      - 进入时段时删除未成交挂单，之后不补挂
//      - 移动止损照常运行
//   5. 内置美国/欧洲夏令时规则，开盘时间按当地时间填写，自动换算成服务器时间
//
// 关键参数：所有价格距离单位都是"美元价格差"(3.0 = 3美元)，与报价小数位无关
// 注意事项：
//   - 需对冲(Hedging)账户；净额账户下挂单成交会与市价单合并为一个持仓
//   - 回测时 TimeGMT() 不可靠，所以必须正确设置服务器时区参数
//   - 加载后在"专家"日志里会打印当天三个禁止时段的服务器时间，请核对
// ==================================================================
//+------------------------------------------------------------------+
//|                                        EMA_Cross_LimitAdd.mq5    |
//|                                                           Fitian |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fitian"
#property link      "https://www.mql5.com"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>

// 夏令时规则
enum ENUM_DST_RULE
{
   DST_NONE = 0,   // 无夏令时(固定时区)
   DST_US   = 1,   // 跟随美国夏令时
   DST_EU   = 2    // 跟随欧洲夏令时
};

// --- 信号 ---
input group "=== 信号 ==="
input ENUM_TIMEFRAMES InpTimeframe  = PERIOD_M15; // 信号周期
input int    InpFastEMA             = 5;          // 快线 EMA 周期
input int    InpSlowEMA             = 15;         // 慢线 EMA 周期

// --- 下单 ---
input group "=== 下单 ==="
input double InpLots                = 0.01;       // 市价单手数
input double InpPendingLots         = 0.01;       // 限价挂单手数 (0=不挂)
input double InpPendingDistUSD      = 3.0;        // 挂单距成交价(美元)
input double InpPendingExpiryHours  = 0;          // 挂单有效期(小时, 0=不过期)
input double InpStopLossUSD         = 0;          // 初始止损(美元, 0=不设)
input double InpTakeProfitUSD       = 0;          // 止盈(美元, 0=不设)
input int    InpSlippagePoints      = 30;         // 最大滑点(point)
input ulong  InpMagic               = 20251110;   // 魔术编码

// --- 移动止损 ---
input group "=== 移动止损 ==="
input bool   InpUseTrailing         = true;       // 启用保本+移动止损
input double InpBETriggerUSD        = 2.0;        // x: 盈利多少美元后移到保本
input double InpBEOffsetUSD         = 0.0;        // 保本位偏移(美元, 正数=锁定小利润)
input double InpTrailStepUSD        = 1.0;        // X1: 保本后每多盈利多少美元
input double InpTrailMoveUSD        = 1.0;        // Y: 止损跟进多少美元

// --- 服务器时区 ---
input group "=== 服务器时区 ==="
input int           InpServerGMTOffset = 0;        // 服务器标准时(冬令时)偏移 GMT+? (Exness=0)
input ENUM_DST_RULE InpServerDST       = DST_NONE; // 服务器夏令时规则 (Exness=无夏令时)

// --- 避开开盘时段 ---
input group "=== 避开开盘时段 (当地时间) ==="
input int    InpAvoidMinutesBefore  = 15;         // 开盘前多少分钟开始禁止
input int    InpAvoidMinutesAfter   = 30;         // 开盘后多少分钟结束禁止
input bool   InpAvoidTokyo          = true;       // 避开东京开盘
input int    InpTokyoHour           = 9;          // 东京开盘 时 (JST)
input int    InpTokyoMinute         = 0;          // 东京开盘 分
input bool   InpAvoidLondon         = true;       // 避开伦敦开盘
input int    InpLondonHour          = 8;          // 伦敦开盘 时 (英国当地)
input int    InpLondonMinute        = 0;          // 伦敦开盘 分
input bool   InpAvoidNewYork        = true;       // 避开纽约开盘
input int    InpNewYorkHour         = 8;          // 纽约开盘 时 (纽约当地)
input int    InpNewYorkMinute       = 30;         // 纽约开盘 分

// --- 全局变量 ---
CTrade   trade;
int      g_hFast    = INVALID_HANDLE;
int      g_hSlow    = INVALID_HANDLE;
datetime g_lastBar  = 0;

//+------------------------------------------------------------------+
//| 时间工具                                                          |
//+------------------------------------------------------------------+
datetime MakeDate(int y, int mon, int d)
{
   MqlDateTime s;
   ZeroMemory(s);
   s.year = y; s.mon = mon; s.day = d;
   return StructToTime(s);
}

// 某月第 n 个星期日 00:00
datetime NthSunday(int y, int mon, int n)
{
   datetime first = MakeDate(y, mon, 1);
   MqlDateTime s;
   TimeToStruct(first, s);
   int add = (7 - s.day_of_week) % 7;
   return first + (datetime)((add + (n - 1) * 7) * 86400);
}

// 某月最后一个星期日 00:00
datetime LastSunday(int y, int mon)
{
   int ny = y, nm = mon + 1;
   if(nm > 12) { nm = 1; ny++; }
   datetime last = MakeDate(ny, nm, 1) - 86400;
   MqlDateTime s;
   TimeToStruct(last, s);
   return last - (datetime)(s.day_of_week * 86400);
}

// 给定 UTC 时间，判断该规则下是否处于夏令时
bool IsDST(datetime utc, ENUM_DST_RULE rule)
{
   if(rule == DST_NONE) return false;
   MqlDateTime s;
   TimeToStruct(utc, s);
   datetime start, end;
   if(rule == DST_US)
   {
      // 3月第2个周日 02:00 EST(=07:00 UTC) 至 11月第1个周日 02:00 EDT(=06:00 UTC)
      start = NthSunday(s.year, 3, 2) + 7 * 3600;
      end   = NthSunday(s.year, 11, 1) + 6 * 3600;
   }
   else
   {
      // 3月最后一个周日 01:00 UTC 至 10月最后一个周日 01:00 UTC
      start = LastSunday(s.year, 3) + 3600;
      end   = LastSunday(s.year, 10) + 3600;
   }
   return (utc >= start && utc < end);
}

int ServerOffsetHours(datetime utc)
{
   return InpServerGMTOffset + (IsDST(utc, InpServerDST) ? 1 : 0);
}

datetime ServerToUTC(datetime server)
{
   datetime approx = server - (datetime)(InpServerGMTOffset * 3600);
   return server - (datetime)(ServerOffsetHours(approx) * 3600);
}

datetime UTCToServer(datetime utc)
{
   return utc + (datetime)(ServerOffsetHours(utc) * 3600);
}

// 某个日历日(day=当天00:00)的当地开盘时间，换算成 UTC
datetime SessionOpenUTC(datetime day, int h, int m, int stdOffset, ENUM_DST_RULE rule)
{
   datetime localOpen = day + (datetime)(h * 3600 + m * 60);
   datetime approx    = localOpen - (datetime)(stdOffset * 3600);
   int off = stdOffset + (IsDST(approx, rule) ? 1 : 0);
   return localOpen - (datetime)(off * 3600);
}

bool InSessionWindow(datetime utc, int h, int m, int stdOffset, ENUM_DST_RULE rule)
{
   datetime dayStart = utc - (utc % 86400);
   for(int k = -1; k <= 1; k++)
   {
      datetime o = SessionOpenUTC(dayStart + (datetime)(k * 86400), h, m, stdOffset, rule);
      if(utc >= o - InpAvoidMinutesBefore * 60 && utc < o + InpAvoidMinutesAfter * 60)
         return true;
   }
   return false;
}

bool IsInAvoidWindow(datetime serverTime)
{
   datetime utc = ServerToUTC(serverTime);
   if(InpAvoidTokyo   && InSessionWindow(utc, InpTokyoHour,   InpTokyoMinute,   9,  DST_NONE)) return true;
   if(InpAvoidLondon  && InSessionWindow(utc, InpLondonHour,  InpLondonMinute,  0,  DST_EU))   return true;
   if(InpAvoidNewYork && InSessionWindow(utc, InpNewYorkHour, InpNewYorkMinute, -5, DST_US))   return true;
   return false;
}

void PrintWindow(string name, datetime dayUTC, int h, int m, int stdOffset, ENUM_DST_RULE rule)
{
   datetime o  = SessionOpenUTC(dayUTC, h, m, stdOffset, rule);
   datetime s1 = UTCToServer(o - InpAvoidMinutesBefore * 60);
   datetime s2 = UTCToServer(o + InpAvoidMinutesAfter * 60);
   PrintFormat("%s 禁止时段(服务器时间): %s - %s", name,
               TimeToString(s1, TIME_DATE | TIME_MINUTES), TimeToString(s2, TIME_MINUTES));
}

//+------------------------------------------------------------------+
//| 价格/手数工具                                                     |
//+------------------------------------------------------------------+
double NormalizePrice(double p)
{
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick <= 0) tick = _Point;
   return NormalizeDouble(MathRound(p / tick) * tick, _Digits);
}

double NormalizeVolume(double v)
{
   double vmin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double vstep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(vstep <= 0) vstep = 0.01;
   v = MathFloor(v / vstep + 1e-9) * vstep;
   if(v < vmin) return 0;
   if(v > vmax) v = vmax;
   return NormalizeDouble(v, 8);
}

double StopsLevelPrice()
{
   return (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
}

//+------------------------------------------------------------------+
//| 持仓/挂单工具 (只处理本EA、本品种)                                 |
//+------------------------------------------------------------------+
bool IsMyPosition(ulong ticket)
{
   return PositionSelectByTicket(ticket)
          && PositionGetString(POSITION_SYMBOL) == _Symbol
          && (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagic;
}

bool IsMyLimitOrder(ulong ticket)
{
   if(!OrderSelect(ticket)) return false;
   if(OrderGetString(ORDER_SYMBOL) != _Symbol) return false;
   if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagic) return false;
   ENUM_ORDER_TYPE t = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
   return (t == ORDER_TYPE_BUY_LIMIT || t == ORDER_TYPE_SELL_LIMIT);
}

bool HasPosition(ENUM_POSITION_TYPE type)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(IsMyPosition(ticket) && (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == type)
         return true;
   }
   return false;
}

bool HasAnyPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(IsMyPosition(ticket))
         return true;
   }
   return false;
}

void ClosePositions(ENUM_POSITION_TYPE type)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!IsMyPosition(ticket)) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) != type) continue;
      if(!trade.PositionClose(ticket))
         PrintFormat("平仓失败 #%I64u: %d %s", ticket, trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

void DeletePendings(string reason)
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(!IsMyLimitOrder(ticket)) continue;
      if(trade.OrderDelete(ticket))
         PrintFormat("删除挂单 #%I64u (%s)", ticket, reason);
      else
         PrintFormat("删除挂单失败 #%I64u: %d %s", ticket, trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

void ExpirePendings()
{
   if(InpPendingExpiryHours <= 0) return;
   datetime now = TimeCurrent();
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(!IsMyLimitOrder(ticket)) continue;
      datetime setup = (datetime)OrderGetInteger(ORDER_TIME_SETUP);
      if(now - setup >= (datetime)(InpPendingExpiryHours * 3600))
      {
         if(trade.OrderDelete(ticket))
            PrintFormat("挂单过期删除 #%I64u", ticket);
      }
   }
}

//+------------------------------------------------------------------+
//| 开仓：市价单 + 限价挂单                                           |
//+------------------------------------------------------------------+
void OpenGroup(bool isBuy)
{
   double vol = NormalizeVolume(InpLots);
   if(vol <= 0) { Print("市价单手数低于平台最小手数，跳过"); return; }

   MqlTick t;
   if(!SymbolInfoTick(_Symbol, t)) return;
   double price = isBuy ? t.ask : t.bid;
   double sl = 0, tp = 0;
   if(InpStopLossUSD > 0)   sl = NormalizePrice(isBuy ? price - InpStopLossUSD   : price + InpStopLossUSD);
   if(InpTakeProfitUSD > 0) tp = NormalizePrice(isBuy ? price + InpTakeProfitUSD : price - InpTakeProfitUSD);

   bool ok = isBuy ? trade.Buy(vol, _Symbol, 0, sl, tp, "EMA cross")
                   : trade.Sell(vol, _Symbol, 0, sl, tp, "EMA cross");
   uint rc = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_DONE_PARTIAL))
   {
      PrintFormat("市价开仓失败: %d %s", rc, trade.ResultRetcodeDescription());
      return;
   }

   double fill = trade.ResultPrice();
   if(fill <= 0) fill = price;
   PrintFormat("%s 市价开仓 %.2f 手 @ %s", isBuy ? "金叉" : "死叉", vol, DoubleToString(fill, _Digits));

   // 止损/止盈改为从实际成交价起算
   if((sl > 0 || tp > 0) && MathAbs(fill - price) > _Point / 2)
   {
      ulong deal = trade.ResultDeal();
      if(deal > 0 && HistoryDealSelect(deal))
      {
         ulong posId = (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID);
         double nsl = 0, ntp = 0;
         if(InpStopLossUSD > 0)   nsl = NormalizePrice(isBuy ? fill - InpStopLossUSD   : fill + InpStopLossUSD);
         if(InpTakeProfitUSD > 0) ntp = NormalizePrice(isBuy ? fill + InpTakeProfitUSD : fill - InpTakeProfitUSD);
         if(PositionSelectByTicket(posId))
            trade.PositionModify(posId, nsl, ntp);
      }
   }

   // 限价挂单
   double pvol = NormalizeVolume(InpPendingLots);
   if(InpPendingLots <= 0 || pvol <= 0 || InpPendingDistUSD <= 0) return;

   double lp = NormalizePrice(isBuy ? fill - InpPendingDistUSD : fill + InpPendingDistUSD);
   SymbolInfoTick(_Symbol, t);
   double stops = StopsLevelPrice();
   if((isBuy && lp > t.ask - stops) || (!isBuy && lp < t.bid + stops))
   {
      PrintFormat("挂单价 %s 离现价太近(平台最小距离 %s)，跳过挂单",
                  DoubleToString(lp, _Digits), DoubleToString(stops, _Digits));
      return;
   }
   double psl = 0, ptp = 0;
   if(InpStopLossUSD > 0)   psl = NormalizePrice(isBuy ? lp - InpStopLossUSD   : lp + InpStopLossUSD);
   if(InpTakeProfitUSD > 0) ptp = NormalizePrice(isBuy ? lp + InpTakeProfitUSD : lp - InpTakeProfitUSD);

   bool pok = isBuy ? trade.BuyLimit(pvol, lp, _Symbol, psl, ptp, ORDER_TIME_GTC, 0, "EMA cross add")
                    : trade.SellLimit(pvol, lp, _Symbol, psl, ptp, ORDER_TIME_GTC, 0, "EMA cross add");
   if(pok && trade.ResultRetcode() == TRADE_RETCODE_DONE)
      PrintFormat("%s 挂单 %.2f 手 @ %s", isBuy ? "Buy Limit" : "Sell Limit", pvol, DoubleToString(lp, _Digits));
   else
      PrintFormat("挂单失败: %d %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
}

//+------------------------------------------------------------------+
//| 保本 + 阶梯移动止损                                               |
//+------------------------------------------------------------------+
void ManageTrailing()
{
   MqlTick t;
   if(!SymbolInfoTick(_Symbol, t)) return;
   double stops = StopsLevelPrice();

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!IsMyPosition(ticket)) continue;

      bool   isBuy = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL = PositionGetDouble(POSITION_SL);
      double curTP = PositionGetDouble(POSITION_TP);
      double profit = isBuy ? t.bid - open : open - t.ask;
      if(profit < InpBETriggerUSD) continue;

      int steps = (int)MathFloor((profit - InpBETriggerUSD) / InpTrailStepUSD + 1e-9);
      double newSL = isBuy ? open + InpBEOffsetUSD + steps * InpTrailMoveUSD
                           : open - InpBEOffsetUSD - steps * InpTrailMoveUSD;
      newSL = NormalizePrice(newSL);

      bool better = isBuy ? (curSL == 0 || newSL > curSL + _Point / 2)
                          : (curSL == 0 || newSL < curSL - _Point / 2);
      if(!better) continue;

      // 遵守平台最小止损距离
      if(isBuy  && newSL > t.bid - stops) continue;
      if(!isBuy && newSL < t.ask + stops) continue;

      if(trade.PositionModify(ticket, newSL, curTP))
         PrintFormat("移动止损 #%I64u -> %s", ticket, DoubleToString(newSL, _Digits));
      else
         PrintFormat("移动止损失败 #%I64u: %d %s", ticket, trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
//| 初始化                                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   if(InpFastEMA <= 0 || InpSlowEMA <= 0 || InpFastEMA >= InpSlowEMA)
   {
      Print("参数错误: 快线周期必须小于慢线周期且大于0");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpUseTrailing)
   {
      if(InpBETriggerUSD <= 0 || InpTrailStepUSD <= 0 || InpTrailMoveUSD <= 0)
      {
         Print("参数错误: x、X1、Y 必须大于0");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(InpTrailMoveUSD > InpTrailStepUSD)
      {
         Print("参数错误: Y(止损跟进) 不能大于 X1(盈利步长)");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(InpBEOffsetUSD >= InpBETriggerUSD)
      {
         Print("参数错误: 保本偏移必须小于触发值 x");
         return INIT_PARAMETERS_INCORRECT;
      }
   }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpSlippagePoints);
   trade.SetTypeFillingBySymbol(_Symbol);

   g_hFast = iMA(_Symbol, InpTimeframe, InpFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_hSlow = iMA(_Symbol, InpTimeframe, InpSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   if(g_hFast == INVALID_HANDLE || g_hSlow == INVALID_HANDLE)
   {
      Print("致命错误: 无法创建 EMA 指标句柄");
      return INIT_FAILED;
   }

   // 只对加载之后的新K线做判断，避免一加载就按旧信号开仓
   g_lastBar = iTime(_Symbol, InpTimeframe, 0);

   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("警告: 当前不是对冲账户，挂单成交后会与市价单合并为一个持仓");

   // 打印当天禁止时段，便于核对时区设置
   datetime now = TimeCurrent();
   datetime utc = ServerToUTC(now);
   datetime dayUTC = utc - (utc % 86400);
   PrintFormat("服务器时间 %s，推算 UTC %s，服务器偏移 GMT%+d",
               TimeToString(now, TIME_DATE | TIME_MINUTES),
               TimeToString(utc, TIME_DATE | TIME_MINUTES), ServerOffsetHours(utc));
   if(InpAvoidTokyo)   PrintWindow("东京", dayUTC, InpTokyoHour,   InpTokyoMinute,   9,  DST_NONE);
   if(InpAvoidLondon)  PrintWindow("伦敦", dayUTC, InpLondonHour,  InpLondonMinute,  0,  DST_EU);
   if(InpAvoidNewYork) PrintWindow("纽约", dayUTC, InpNewYorkHour, InpNewYorkMinute, -5, DST_US);

   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(g_hFast != INVALID_HANDLE) IndicatorRelease(g_hFast);
   if(g_hSlow != INVALID_HANDLE) IndicatorRelease(g_hSlow);
   Comment("");
}

//+------------------------------------------------------------------+
//| 主循环                                                            |
//+------------------------------------------------------------------+
void OnTick()
{
   // 1. 移动止损每个 tick 都运行（禁止时段也照常）
   if(InpUseTrailing) ManageTrailing();

   // 2. 主单已平仓(如被止损)则自动撤掉孤立的加仓挂单
   if(!HasAnyPosition()) DeletePendings("主单已平仓");

   // 3. 禁止时段：删除未成交挂单
   bool avoid = IsInAvoidWindow(TimeCurrent());
   if(avoid) DeletePendings("进入开盘禁止时段");
   ExpirePendings();

   Comment(StringFormat("EMA%d/%d %s | 服务器 GMT%+d | %s",
           InpFastEMA, InpSlowEMA, EnumToString(InpTimeframe),
           ServerOffsetHours(ServerToUTC(TimeCurrent())),
           avoid ? "开盘禁止时段: 不开新仓" : "可交易"));

   // 4. 新K线才判断交叉
   datetime bar = iTime(_Symbol, InpTimeframe, 0);
   if(bar == 0 || bar == g_lastBar) return;

   double f[], s[];
   ArraySetAsSeries(f, true);
   ArraySetAsSeries(s, true);
   if(CopyBuffer(g_hFast, 0, 1, 2, f) < 2 || CopyBuffer(g_hSlow, 0, 1, 2, s) < 2)
      return; // 数据未就绪，下个 tick 重试
   g_lastBar = bar;

   // f[0]/s[0] = 上一根已收盘K线，f[1]/s[1] = 再上一根
   bool golden = (f[1] <= s[1] && f[0] > s[0]);
   bool death  = (f[1] >= s[1] && f[0] < s[0]);
   if(!golden && !death) return;

   // 5. 反向信号：平反向仓、删挂单（禁止时段也照常执行）
   ClosePositions(golden ? POSITION_TYPE_SELL : POSITION_TYPE_BUY);
   DeletePendings(golden ? "金叉反手" : "死叉反手");

   if(avoid)
   {
      PrintFormat("%s 出现在开盘禁止时段，忽略开仓", golden ? "金叉" : "死叉");
      return;
   }

   // 6. 每个方向最多一组单
   if(HasPosition(golden ? POSITION_TYPE_BUY : POSITION_TYPE_SELL)) return;

   OpenGroup(golden);
}
//+------------------------------------------------------------------+
