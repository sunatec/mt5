// ==================================================================
// 【功能说明】状态机 + 分形结构突破二次确认的黄金剥头皮 EA
//
// 核心逻辑：
//   1. 布林触轨后不立即入场，先记录分形高/低点设伏
//   2. 下轨后上破分形高点做多，上轨后下破分形低点做空
//   3. GMT 1-8 点、点差 <=700、单仓(magic=888888) 三重过滤
//   4. 固定 SL3000/TP5000 点，10 根 K 线超时重置状态
//
// 关键参数：InpLots=0.01, InpStopLossPoints=3000/InpTakeProfitPoints=5000, InpUseTimeFilter=true, InpSignalTimeoutBars=10
// 注意事项：分形位滞后易错过行情；点数按黄金设定、_Symbol 未硬编码，GMT 需手工校准
// ==================================================================

//+------------------------------------------------------------------+
//|                  黄金剥头皮结构版（状态机 + 结构突破）             |
//|                              版权所有 2026                          |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, FullStack Engr."
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

enum ENUM_TRADE_STATE
{
   STATE_IDLE = 0,
   STATE_WAIT_BUY_BREAK,
   STATE_WAIT_SELL_BREAK
};

input group "=== Trading Settings ==="
input double   InpLots               = 0.01;
input int      InpStopLossPoints     = 3000;
input int      InpTakeProfitPoints   = 5000;
input int      InpMaxSpreadPoints    = 700;
input int      InpSlippagePoints     = 200;
input long     InpMagicNumber        = 888888;
input bool     InpSinglePositionOnly = true;

input group "=== Time Settings (GMT Control) ==="
input bool     InpUseTimeFilter      = true;
input int      InpBrokerGMTOffset    = 0;
input int      InpStartHourGMT       = 1;
input int      InpEndHourGMT         = 8;

input group "=== Indicator Settings ==="
input int      InpBandsPeriod        = 20;
input double   InpBandsDeviation     = 2.0;
input int      InpBandsShift         = 0;
input int      InpFractalLookback    = 20;
input int      InpSignalTimeoutBars  = 10;

input group "=== Debug ==="
input bool     InpDebugLog           = true;
input int      InpLogIntervalSec     = 10;

CTrade trade;
int    hBands    = INVALID_HANDLE;
int    hFractals = INVALID_HANDLE;

double upperBuff[];
double lowerBuff[];
double fractalUpBuff[];
double fractalDownBuff[];

ENUM_TRADE_STATE currentState       = STATE_IDLE;
double           targetBreakoutPrice = 0.0;
datetime         signalTime          = 0;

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

void ResetState(const string reason = "")
{
   currentState = STATE_IDLE;
   targetBreakoutPrice = 0.0;
   signalTime = 0;

   if(reason != "")
      LogInfo("State reset: " + reason);
}

bool IsTradingTime(int &currentGMT)
{
   if(!InpUseTimeFilter)
   {
      currentGMT = -1;
      return true;
   }

   MqlDateTime dt;
   TimeCurrent(dt);

   currentGMT = dt.hour - InpBrokerGMTOffset;
   if(currentGMT < 0)
      currentGMT += 24;
   if(currentGMT >= 24)
      currentGMT -= 24;

   if(InpStartHourGMT < InpEndHourGMT)
      return (currentGMT >= InpStartHourGMT && currentGMT < InpEndHourGMT);

   return (currentGMT >= InpStartHourGMT || currentGMT < InpEndHourGMT);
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

bool ReadBands(double &upper, double &lower)
{
   if(CopyBuffer(hBands, 1, 0, 2, upperBuff) < 2)
      return false;

   if(CopyBuffer(hBands, 2, 0, 2, lowerBuff) < 2)
      return false;

   upper = upperBuff[0];
   lower = lowerBuff[0];
   return true;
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

double BuildStopLossPrice(const ENUM_ORDER_TYPE type, const double price)
{
   if(InpStopLossPoints <= 0)
      return 0.0;

   if(type == ORDER_TYPE_BUY)
      return NormalizeDouble(price - InpStopLossPoints * _Point, _Digits);

   return NormalizeDouble(price + InpStopLossPoints * _Point, _Digits);
}

double BuildTakeProfitPrice(const ENUM_ORDER_TYPE type, const double price)
{
   if(InpTakeProfitPoints <= 0)
      return 0.0;

   if(type == ORDER_TYPE_BUY)
      return NormalizeDouble(price + InpTakeProfitPoints * _Point, _Digits);

   return NormalizeDouble(price - InpTakeProfitPoints * _Point, _Digits);
}

int OnInit()
{
   hBands = iBands(_Symbol, _Period, InpBandsPeriod, InpBandsShift, InpBandsDeviation, PRICE_CLOSE);
   hFractals = iFractals(_Symbol, _Period);

   if(hBands == INVALID_HANDLE || hFractals == INVALID_HANDLE)
   {
      Print("Failed to initialize indicators.");
      return INIT_FAILED;
   }

   ArraySetAsSeries(upperBuff, true);
   ArraySetAsSeries(lowerBuff, true);
   ArraySetAsSeries(fractalUpBuff, true);
   ArraySetAsSeries(fractalDownBuff, true);

   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpSlippagePoints);
   trade.SetTypeFilling(ORDER_FILLING_IOC);

   Print("GoldScalper_Structure initialized.");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(hBands != INVALID_HANDLE)
      IndicatorRelease(hBands);
   if(hFractals != INVALID_HANDLE)
      IndicatorRelease(hFractals);

   Print("GoldScalper_Structure deinitialized. reason=", reason);
}

void OnTick()
{
   int currentGMT = 0;
   bool allowTime = IsTradingTime(currentGMT);
   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   bool allowSpread = (spread <= InpMaxSpreadPoints);
   int positionCount = CountEAOpenPositions();
   bool allowPosition = (!InpSinglePositionOnly || positionCount == 0);

   if(!allowTime || !allowSpread || !allowPosition)
   {
      if(currentState != STATE_IDLE)
         ResetState("filters blocked during pending signal.");
      return;
   }

   double upper = 0.0;
   double lower = 0.0;
   if(!ReadBands(upper, lower))
   {
      LogInfo("CopyBuffer failed for Bollinger Bands.");
      return;
   }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   switch(currentState)
   {
      case STATE_IDLE:
      {
         if(bid <= lower)
         {
            double swingHigh = GetRecentSwingHigh();
            if(IsValidPrice(swingHigh))
            {
               currentState = STATE_WAIT_BUY_BREAK;
               targetBreakoutPrice = swingHigh;
               signalTime = TimeCurrent();
               Print("Observe BUY: touched lower band, wait break above ", DoubleToString(targetBreakoutPrice, _Digits));
            }
         }
         else if(ask >= upper)
         {
            double swingLow = GetRecentSwingLow();
            if(IsValidPrice(swingLow))
            {
               currentState = STATE_WAIT_SELL_BREAK;
               targetBreakoutPrice = swingLow;
               signalTime = TimeCurrent();
               Print("Observe SELL: touched upper band, wait break below ", DoubleToString(targetBreakoutPrice, _Digits));
            }
         }
         break;
      }

      case STATE_WAIT_BUY_BREAK:
      {
         if(IsSignalTimedOut())
         {
            ResetState("buy confirmation timeout.");
            break;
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
            double sl = BuildStopLossPrice(ORDER_TYPE_BUY, ask);
            double tp = BuildTakeProfitPrice(ORDER_TYPE_BUY, ask);

            if(trade.Buy(InpLots, _Symbol, ask, sl, tp, "Structure Break Buy"))
            {
               Print("BUY opened: ", DoubleToString(ask, _Digits));
               ResetState();
            }
            else
            {
               Print("BUY failed. retcode=", trade.ResultRetcode(), " msg=", trade.ResultRetcodeDescription());
            }
         }
         break;
      }

      case STATE_WAIT_SELL_BREAK:
      {
         if(IsSignalTimedOut())
         {
            ResetState("sell confirmation timeout.");
            break;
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
            double sl = BuildStopLossPrice(ORDER_TYPE_SELL, bid);
            double tp = BuildTakeProfitPrice(ORDER_TYPE_SELL, bid);

            if(trade.Sell(InpLots, _Symbol, bid, sl, tp, "Structure Break Sell"))
            {
               Print("SELL opened: ", DoubleToString(bid, _Digits));
               ResetState();
            }
            else
            {
               Print("SELL failed. retcode=", trade.ResultRetcode(), " msg=", trade.ResultRetcodeDescription());
            }
         }
         break;
      }
   }
}
