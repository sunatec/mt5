// ==================================================================
// 【功能说明】亚洲盘区间顺势突破策略 EA，做突破延续
//
// 核心逻辑：
//   1. 取服务器 0-6 点全部 K 线的最高/最低价构成亚盘区间
//   2. 上一根收盘破区间 ±100 点缓冲时，顺势市价开仓
//   3. ATR 波动收缩过滤 + 7-17 点交易时段 + 点差 <=60 点
//   4. 每日 1 次、最多 1 仓；SL=ATR x1.2、TP=2R，每 tick 跑 ATR 移动止损
//
// 关键参数：MagicNumber=202601, AsiaStartHour=0/AsiaEndHour=6, BreakoutBufferPoints=100, SqueezeRatio=0.90, TP_RR=2.00
// 注意事项：市价单无挂单；无新闻过滤/净值风控/时段强平；SL 钳制于 250~2500 点
// ==================================================================

//+------------------------------------------------------------------+
//|                                              EA1_AsiaBreakout.mq5 |
//|                          Research EA - Volatility Breakout Strategy |
//+------------------------------------------------------------------+
#property copyright "Quant Research Only"
#property version   "1.00"

#include <Trade\Trade.mqh>

CTrade trade;
int hATR = INVALID_HANDLE;

//---------------------------------------------------------------
// 输入参数
//---------------------------------------------------------------

input group "基础设置"
input int      MagicNumber                         = 202601;
input int      SlippagePoints                      = 30;
input int      MaxSpreadPoints                     = 60;
input bool     UseRiskPercent                      = true;
input double   RiskPercent                         = 1.0;     // 单笔风险百分比
input double   FixedLot                            = 0.01;    // 不用风险百分比时使用
input bool     AllowMinLotWhenRiskTooSmall         = true;    // 风险算出来小于0.01时是否允许开0.01

input group "点值设置"
input bool     UseManualPointValue                 = true;
input double   ManualPointValueUSD_PerPoint_001Lot = 0.001;   // 0.01手每点美元，1000点=1美元

input group "时间设置(服务器时间)"
input bool     UseTimeFilter                       = true;
input int      AsiaStartHour                       = 0;
input int      AsiaEndHour                         = 6;
input int      TradeStartHour                      = 7;
input int      TradeEndHour                        = 17;

input group "突破设置"
input int      BreakoutBufferPoints                = 100;     // 突破缓冲点数
input bool     OnlyOneTradePerDay                  = true;
input int      MaxOpenTrades                       = 1;

input group "波动率收缩过滤"
input bool     UseATRSqueeze                       = true;
input int      ATRPeriod                           = 14;
input int      ATRAvgPeriod                        = 50;
input double   SqueezeRatio                        = 0.90;    // 当前ATR低于均值*该比例才算收缩

input group "止损止盈"
input double   SL_ATR_Mult                         = 1.20;
input int      MinSLPoints                         = 250;
input int      MaxSLPoints                         = 2500;
input bool     UseTP                               = true;
input double   TP_RR                               = 2.00;

input group "移动止损"
input bool     UseATRTrailing                      = true;
input double   Trail_ATR_Mult                      = 1.80;
input int      TrailStartPoints                    = 300;
input int      TrailStepPoints                     = 50;

//---------------------------------------------------------------
// 初始化
//---------------------------------------------------------------
int OnInit()
{
   trade.SetExpertMagicNumber((ulong)MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);

   hATR = iATR(_Symbol, _Period, ATRPeriod);
   if(hATR == INVALID_HANDLE)
   {
      Print("ATR handle init failed.");
      return INIT_FAILED;
   }

   Print("EA1 Asia Breakout initialized.");
   return INIT_SUCCEEDED;
}

//---------------------------------------------------------------
// 反初始化
//---------------------------------------------------------------
void OnDeinit(const int reason)
{
   if(hATR != INVALID_HANDLE)
      IndicatorRelease(hATR);
}

//---------------------------------------------------------------
// 主逻辑
//---------------------------------------------------------------
void OnTick()
{
   if(UseATRTrailing)
      TrailPositions();

   if(!IsNewBar())
      return;

   if(!IsTradeTime())
      return;

   if(AlreadyTradedToday())
      return;

   if(CountPositions() >= MaxOpenTrades)
      return;

   if(!IsSpreadOK())
      return;

   double asiaHigh = 0.0;
   double asiaLow  = 0.0;

   if(!GetAsianRange(asiaHigh, asiaLow))
      return;

   double close1 = iClose(_Symbol, _Period, 1);
   double buffer = BreakoutBufferPoints * _Point;

   bool buySignal  = (close1 > asiaHigh + buffer);
   bool sellSignal = (close1 < asiaLow  - buffer);

   if(!buySignal && !sellSignal)
      return;

   if(UseATRSqueeze && !IsATRCompressed())
      return;

   double atr = GetATR();
   if(atr <= 0.0)
      return;

   double slDistance = atr * SL_ATR_Mult;
   slDistance = NormalizeSLDistance(slDistance);

   if(slDistance <= 0.0)
      return;

   int slPoints = (int)MathRound(slDistance / _Point);

   double lot = CalculateLot(slPoints);
   if(lot <= 0.0)
      return;

   if(buySignal)
      OpenBuy(lot, slDistance);
   else if(sellSignal)
      OpenSell(lot, slDistance);
}

//---------------------------------------------------------------
// 新K线判断
//---------------------------------------------------------------
bool IsNewBar()
{
   static datetime lastBarTime = 0;
   datetime currentBarTime = iTime(_Symbol, _Period, 0);

   if(currentBarTime != lastBarTime)
   {
      lastBarTime = currentBarTime;
      return true;
   }

   return false;
}

//---------------------------------------------------------------
// 交易时间过滤
//---------------------------------------------------------------
bool IsTradeTime()
{
   if(!UseTimeFilter)
      return true;

   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);

   int hour = dt.hour;

   if(TradeStartHour <= TradeEndHour)
      return (hour >= TradeStartHour && hour < TradeEndHour);
   else
      return (hour >= TradeStartHour || hour < TradeEndHour);
}

//---------------------------------------------------------------
// 点差过滤
//---------------------------------------------------------------
bool IsSpreadOK()
{
   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   return (spread <= MaxSpreadPoints);
}

//---------------------------------------------------------------
// 获取亚盘区间
//---------------------------------------------------------------
bool GetAsianRange(double &asiaHigh, double &asiaLow)
{
   if(AsiaEndHour <= AsiaStartHour)
      return false;

   datetime today = StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   datetime asiaStart = today + AsiaStartHour * 3600;
   datetime asiaEnd   = today + AsiaEndHour   * 3600;

   if(TimeCurrent() < asiaEnd)
      return false;

   int bars = Bars(_Symbol, _Period, asiaStart, asiaEnd);
   if(bars <= 0)
      return false;

   double highArr[];
   double lowArr[];

   if(CopyHigh(_Symbol, _Period, asiaStart, bars, highArr) != bars)
      return false;

   if(CopyLow(_Symbol, _Period, asiaStart, bars, lowArr) != bars)
      return false;

   int highIndex = ArrayMaximum(highArr);
   int lowIndex  = ArrayMinimum(lowArr);

   if(highIndex < 0 || lowIndex < 0)
      return false;

   asiaHigh = highArr[highIndex];
   asiaLow  = lowArr[lowIndex];

   return true;
}

//---------------------------------------------------------------
// ATR 是否收缩
//---------------------------------------------------------------
bool IsATRCompressed()
{
   double curATR[];
   double avgATR[];

   if(CopyBuffer(hATR, 0, 1, 1, curATR) < 1)
      return false;

   if(CopyBuffer(hATR, 0, 2, ATRAvgPeriod, avgATR) < ATRAvgPeriod)
      return false;

   double sum = 0.0;

   for(int i = 0; i < ATRAvgPeriod; i++)
      sum += avgATR[i];

   double averageATR = sum / (double)ATRAvgPeriod;

   return (curATR[0] < averageATR * SqueezeRatio);
}

//---------------------------------------------------------------
// 获取ATR
//---------------------------------------------------------------
double GetATR()
{
   double atrArr[];

   if(CopyBuffer(hATR, 0, 1, 1, atrArr) < 1)
      return 0.0;

   return atrArr[0];
}

//---------------------------------------------------------------
// 规范化止损距离
//---------------------------------------------------------------
double NormalizeSLDistance(double distance)
{
   double stopLevelPoints = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double stopLevelPrice  = stopLevelPoints * _Point;

   double minPoints = MathMax((double)MinSLPoints, stopLevelPoints + 5.0);
   double minPrice  = minPoints * _Point;

   double maxPrice = MaxSLPoints * _Point;

   if(distance < minPrice)
      distance = minPrice;

   if(distance > maxPrice)
      return 0.0;

   return distance;
}

//---------------------------------------------------------------
// 获取每点价值，按1手计算
//---------------------------------------------------------------
double GetPointValuePerLot()
{
   if(UseManualPointValue)
   {
      if(ManualPointValueUSD_PerPoint_001Lot <= 0.0)
         return 0.10;

      // 0.01手每点价值 / 0.01 = 1手每点价值
      return ManualPointValueUSD_PerPoint_001Lot / 0.01;
   }

   double contractSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   double pointValue = contractSize * _Point;

   if(pointValue <= 0.0)
      pointValue = 0.10;

   return pointValue;
}

//---------------------------------------------------------------
// 仓位计算
//---------------------------------------------------------------
double CalculateLot(int slPoints)
{
   if(slPoints <= 0)
      return 0.0;

   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   double lot = FixedLot;

   if(UseRiskPercent)
   {
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      double riskMoney = balance * RiskPercent / 100.0;

      double pointValuePerLot = GetPointValuePerLot();
      if(pointValuePerLot <= 0.0)
         return 0.0;

      lot = riskMoney / (slPoints * pointValuePerLot);
   }

   if(lot < minLot)
   {
      if(AllowMinLotWhenRiskTooSmall)
         lot = minLot;
      else
         return 0.0;
   }

   if(lot > maxLot)
      lot = maxLot;

   if(lotStep > 0.0)
      lot = MathFloor(lot / lotStep) * lotStep;

   if(lot <= 0.0)
      return 0.0;

   return lot;
}

//---------------------------------------------------------------
// 开多
//---------------------------------------------------------------
void OpenBuy(double lot, double slDistance)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   double sl = ask - slDistance;
   double tp = 0.0;

   double stopLevelPoints = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double stopLevelPrice  = stopLevelPoints * _Point;

   if(UseTP && TP_RR > 0.0)
   {
      double tpDistance = slDistance * TP_RR;

      if(tpDistance > stopLevelPrice + 5.0 * _Point)
         tp = ask + tpDistance;
   }

   sl = NormalizeDouble(sl, _Digits);

   if(tp > 0.0)
      tp = NormalizeDouble(tp, _Digits);

   if(trade.Buy(lot, _Symbol, ask, sl, tp, "EA1 AsiaBreakout"))
   {
      uint retcode = trade.ResultRetcode();

      if(retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_DONE_PARTIAL)
      {
         MarkTradedToday();
         Print("EA1 Buy opened. Lot=", lot, " SL=", sl, " TP=", tp);
      }
      else
      {
         Print("EA1 Buy retcode=", retcode, " desc=", trade.ResultRetcodeDescription());
      }
   }
   else
   {
      Print("EA1 Buy failed. retcode=", trade.ResultRetcode(), " desc=", trade.ResultRetcodeDescription());
   }
}

//---------------------------------------------------------------
// 开空
//---------------------------------------------------------------
void OpenSell(double lot, double slDistance)
{
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   double sl = bid + slDistance;
   double tp = 0.0;

   double stopLevelPoints = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double stopLevelPrice  = stopLevelPoints * _Point;

   if(UseTP && TP_RR > 0.0)
   {
      double tpDistance = slDistance * TP_RR;

      if(tpDistance > stopLevelPrice + 5.0 * _Point)
         tp = bid - tpDistance;
   }

   sl = NormalizeDouble(sl, _Digits);

   if(tp > 0.0)
      tp = NormalizeDouble(tp, _Digits);

   if(trade.Sell(lot, _Symbol, bid, sl, tp, "EA1 AsiaBreakout"))
   {
      uint retcode = trade.ResultRetcode();

      if(retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_DONE_PARTIAL)
      {
         MarkTradedToday();
         Print("EA1 Sell opened. Lot=", lot, " SL=", sl, " TP=", tp);
      }
      else
      {
         Print("EA1 Sell retcode=", retcode, " desc=", trade.ResultRetcodeDescription());
      }
   }
   else
   {
      Print("EA1 Sell failed. retcode=", trade.ResultRetcode(), " desc=", trade.ResultRetcodeDescription());
   }
}

//---------------------------------------------------------------
// ATR移动止损
//---------------------------------------------------------------
void TrailPositions()
{
   double atr = GetATR();
   if(atr <= 0.0)
      return;

   double trailDistance = atr * Trail_ATR_Mult;

   double stopLevelPoints = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double stopLevelPrice  = stopLevelPoints * _Point;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;

      if(!PositionSelectByTicket(ticket))
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;

      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber)
         continue;

      ENUM_POSITION_TYPE posType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);

      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL     = PositionGetDouble(POSITION_SL);
      double curTP     = PositionGetDouble(POSITION_TP);

      if(posType == POSITION_TYPE_BUY)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

         if(bid - openPrice < TrailStartPoints * _Point)
            continue;

         double newSL = bid - trailDistance;

         if(newSL <= 0.0)
            continue;

         bool better = (newSL > curSL + TrailStepPoints * _Point);
         bool valid  = (newSL < bid - stopLevelPrice);

         if(better && valid)
         {
            newSL = NormalizeDouble(newSL, _Digits);
            trade.PositionModify(ticket, newSL, curTP);
         }
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

         if(openPrice - ask < TrailStartPoints * _Point)
            continue;

         double newSL = ask + trailDistance;

         if(newSL <= 0.0)
            continue;

         bool better = (curSL == 0.0 || newSL < curSL - TrailStepPoints * _Point);
         bool valid  = (newSL > ask + stopLevelPrice);

         if(better && valid)
         {
            newSL = NormalizeDouble(newSL, _Digits);
            trade.PositionModify(ticket, newSL, curTP);
         }
      }
   }
}

//---------------------------------------------------------------
// 统计当前EA持仓数量
//---------------------------------------------------------------
int CountPositions()
{
   int count = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;

      if(!PositionSelectByTicket(ticket))
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;

      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber)
         continue;

      count++;
   }

   return count;
}

//---------------------------------------------------------------
// 全局变量名
//---------------------------------------------------------------
string GlobalVarName()
{
   return "EA_" + _Symbol + "_" + IntegerToString(MagicNumber) + "_EA1_LastTradeDate";
}

//---------------------------------------------------------------
// 日期转整数
//---------------------------------------------------------------
int DateToInt(datetime timeValue)
{
   MqlDateTime dt;
   TimeToStruct(timeValue, dt);

   return dt.year * 10000 + dt.mon * 100 + dt.day;
}

//---------------------------------------------------------------
// 今天是否已经交易过
//---------------------------------------------------------------
bool AlreadyTradedToday()
{
   if(!OnlyOneTradePerDay)
      return false;

   string name = GlobalVarName();

   if(!GlobalVariableCheck(name))
      return false;

   double value = GlobalVariableGet(name);
   int lastDate = (int)value;
   int today = DateToInt(TimeCurrent());

   return (lastDate == today);
}

//---------------------------------------------------------------
// 标记今天已经交易
//---------------------------------------------------------------
void MarkTradedToday()
{
   if(!OnlyOneTradePerDay)
      return;

   string name = GlobalVarName();
   int today = DateToInt(TimeCurrent());

   GlobalVariableSet(name, (double)today);
}