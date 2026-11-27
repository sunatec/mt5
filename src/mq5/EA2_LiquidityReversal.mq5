// ==================================================================
// 【功能说明】流动性扫单/假突破逆势反转 EA，与 EA1 突破方向相反
//
// 核心逻辑：
//   1. 取滚动 20 根 K 线摆动高/低点，不依赖亚盘时段
//   2. 刺穿前高/前低 50 点、收盘收回 >=20 点时反向市价开仓
//   3. ADX>28 过滤强趋势；时间过滤默认关(全天 0-23 点)
//   4. 最多 1 仓；SL=扫单极值 ±100 点、TP=1.5R，每 tick 保本移 SL
//
// 关键参数：MagicNumber=202602, SwingLookback=20, MinPiercePoints=50, MaxADX=28.0, TP_RR=1.50
// 注意事项：与 EA1 共用每日一次 + 余额 1% 风险算仓 + magic 过滤；无新闻过滤/净值风控/时段强平
// ==================================================================

//+------------------------------------------------------------------+
//|                                            EA2_LiquidityReversal.mq5 |
//|                        Research EA - Liquidity Sweep Reversal Strategy |
//+------------------------------------------------------------------+
#property copyright "Quant Research Only"
#property version   "1.00"

#include <Trade\Trade.mqh>

CTrade trade;
int hADX = INVALID_HANDLE;

//---------------------------------------------------------------
// 输入参数
//---------------------------------------------------------------

input group "基础设置"
input int      MagicNumber                         = 202602;
input int      SlippagePoints                      = 30;
input int      MaxSpreadPoints                     = 60;
input bool     UseRiskPercent                      = true;
input double   RiskPercent                         = 1.0;
input double   FixedLot                            = 0.01;
input bool     AllowMinLotWhenRiskTooSmall         = true;

input group "点值设置"
input bool     UseManualPointValue                 = true;
input double   ManualPointValueUSD_PerPoint_001Lot = 0.001;   // 0.01手每点美元

input group "交易时间"
input bool     UseTimeFilter                       = false;
input int      TradeStartHour                      = 0;
input int      TradeEndHour                        = 23;

input group "假突破识别"
input int      SwingLookback                       = 20;
input int      MinPiercePoints                     = 50;
input int      CloseBackInsidePoints               = 20;
input int      SLBufferPoints                      = 100;

input group "趋势过滤"
input bool     UseADXFilter                        = true;
input int      ADXPeriod                           = 14;
input double   MaxADX                              = 28.0;

input group "止损止盈"
input int      MinSLPoints                         = 200;
input int      MaxSLPoints                         = 2000;
input bool     UseTP                               = true;
input double   TP_RR                               = 1.50;

input group "保本设置"
input bool     UseBreakEven                        = true;
input int      BE_TriggerPoints                    = 200;
input int      BE_OffsetPoints                     = 20;

input group "交易限制"
input bool     OnlyOneTradePerDay                  = true;
input int      MaxOpenTrades                       = 1;

//---------------------------------------------------------------
// 初始化
//---------------------------------------------------------------
int OnInit()
{
   trade.SetExpertMagicNumber((ulong)MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);

   hADX = iADX(_Symbol, _Period, ADXPeriod);
   if(hADX == INVALID_HANDLE)
   {
      Print("ADX handle init failed.");
      return INIT_FAILED;
   }

   Print("EA2 Liquidity Reversal initialized.");
   return INIT_SUCCEEDED;
}

//---------------------------------------------------------------
// 反初始化
//---------------------------------------------------------------
void OnDeinit(const int reason)
{
   if(hADX != INVALID_HANDLE)
      IndicatorRelease(hADX);
}

//---------------------------------------------------------------
// 主逻辑
//---------------------------------------------------------------
void OnTick()
{
   if(UseBreakEven)
      ManageBreakEven();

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

   int signal = 0;
   double slDistance = 0.0;

   if(!GetReversalSignal(signal, slDistance))
      return;

   int slPoints = (int)MathRound(slDistance / _Point);

   double lot = CalculateLot(slPoints);
   if(lot <= 0.0)
      return;

   if(signal == 1)
      OpenBuy(lot, slDistance);
   else if(signal == -1)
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
// 获取ADX
//---------------------------------------------------------------
double GetADX()
{
   double adxArr[];

   if(CopyBuffer(hADX, 0, 1, 1, adxArr) < 1)
      return 0.0;

   return adxArr[0];
}

//---------------------------------------------------------------
// 假突破信号
//---------------------------------------------------------------
bool GetReversalSignal(int &signal, double &slDistance)
{
   signal = 0;
   slDistance = 0.0;

   if(SwingLookback < 3)
      return false;

   double highs[];
   double lows[];

   if(CopyHigh(_Symbol, _Period, 2, SwingLookback, highs) != SwingLookback)
      return false;

   if(CopyLow(_Symbol, _Period, 2, SwingLookback, lows) != SwingLookback)
      return false;

   int highIndex = ArrayMaximum(highs);
   int lowIndex  = ArrayMinimum(lows);

   if(highIndex < 0 || lowIndex < 0)
      return false;

   double swingHigh = highs[highIndex];
   double swingLow  = lows[lowIndex];

   double high1  = iHigh(_Symbol, _Period, 1);
   double low1   = iLow(_Symbol, _Period, 1);
   double close1 = iClose(_Symbol, _Period, 1);
   double open1  = iOpen(_Symbol, _Period, 1);

   double pierce = MinPiercePoints * _Point;
   double backInside = CloseBackInsidePoints * _Point;

   if(UseADXFilter)
   {
      double adx = GetADX();

      if(adx > MaxADX)
         return false;
   }

   bool buySignal = false;
   bool sellSignal = false;

   // 假跌破：刺穿前低后收回
   if(low1 < swingLow - pierce && close1 > swingLow + backInside && close1 > open1)
      buySignal = true;

   // 假突破：刺穿前高后收回
   if(high1 > swingHigh + pierce && close1 < swingHigh - backInside && close1 < open1)
      sellSignal = true;

   if(buySignal)
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double rawSL = low1 - SLBufferPoints * _Point;
      double distance = ask - rawSL;

      distance = NormalizeSLDistance(distance);

      if(distance <= 0.0)
         return false;

      signal = 1;
      slDistance = distance;
      return true;
   }

   if(sellSignal)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double rawSL = high1 + SLBufferPoints * _Point;
      double distance = rawSL - bid;

      distance = NormalizeSLDistance(distance);

      if(distance <= 0.0)
         return false;

      signal = -1;
      slDistance = distance;
      return true;
   }

   return false;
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

   if(trade.Buy(lot, _Symbol, ask, sl, tp, "EA2 LiquidityReversal"))
   {
      uint retcode = trade.ResultRetcode();

      if(retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_DONE_PARTIAL)
      {
         MarkTradedToday();
         Print("EA2 Buy opened. Lot=", lot, " SL=", sl, " TP=", tp);
      }
      else
      {
         Print("EA2 Buy retcode=", retcode, " desc=", trade.ResultRetcodeDescription());
      }
   }
   else
   {
      Print("EA2 Buy failed. retcode=", trade.ResultRetcode(), " desc=", trade.ResultRetcodeDescription());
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

   if(trade.Sell(lot, _Symbol, bid, sl, tp, "EA2 LiquidityReversal"))
   {
      uint retcode = trade.ResultRetcode();

      if(retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_DONE_PARTIAL)
      {
         MarkTradedToday();
         Print("EA2 Sell opened. Lot=", lot, " SL=", sl, " TP=", tp);
      }
      else
      {
         Print("EA2 Sell retcode=", retcode, " desc=", trade.ResultRetcodeDescription());
      }
   }
   else
   {
      Print("EA2 Sell failed. retcode=", trade.ResultRetcode(), " desc=", trade.ResultRetcodeDescription());
   }
}

//---------------------------------------------------------------
// 保本管理
//---------------------------------------------------------------
void ManageBreakEven()
{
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

         if(bid - openPrice < BE_TriggerPoints * _Point)
            continue;

         double newSL = openPrice + BE_OffsetPoints * _Point;

         bool valid = (newSL < bid - stopLevelPrice);
         bool better = (curSL == 0.0 || curSL < newSL);

         if(valid && better)
         {
            newSL = NormalizeDouble(newSL, _Digits);
            trade.PositionModify(ticket, newSL, curTP);
         }
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

         if(openPrice - ask < BE_TriggerPoints * _Point)
            continue;

         double newSL = openPrice - BE_OffsetPoints * _Point;

         bool valid = (newSL > ask + stopLevelPrice);
         bool better = (curSL == 0.0 || newSL < curSL);

         if(valid && better)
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
   return "EA_" + _Symbol + "_" + IntegerToString(MagicNumber) + "_EA2_LastTradeDate";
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