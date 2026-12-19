//+------------------------------------------------------------------+
//|                                          XAUUSD_GrowthTrendEA.mq5 |
//| H1 trend filter + M15 pullback / compression breakout             |
//| Designed for a small XAUUSD account with fixed 0.01 lot.          |
//|                                                                  |
//| IMPORTANT: Research code. Backtest and demo-test before live use. |
//+------------------------------------------------------------------+
#property strict
#property version   "1.00"
#property description "XAUUSD H1 trend + M15 pullback/breakout EA with hard money-risk gates."

#include <Trade/Trade.mqh>

//--- Entry model
enum ENUM_ENTRY_MODE
  {
   ENTRY_PULLBACK_ONLY = 0,
   ENTRY_BREAKOUT_ONLY = 1,
   ENTRY_PULLBACK_OR_BREAKOUT = 2
  };

//--- Trend direction
enum ENUM_TREND_DIRECTION
  {
   TREND_SHORT = -1,
   TREND_NONE  = 0,
   TREND_LONG  = 1
  };

//============================= Inputs ===============================
// Trading
input double          FixedVolume                 = 0.01;
input ulong           MagicNumber                 = 26081201;
input ENUM_ENTRY_MODE EntryMode                   = ENTRY_PULLBACK_OR_BREAKOUT;
input ulong           MaxDeviationPoints          = 200;
input bool            VerboseLog                  = true;

// Risk: 200 USD/USDT style account assumptions from strategy design
input double          PreferredRiskMoney          = 8.0;   // normal risk ceiling
input double          AbsoluteMaxRiskMoney        = 10.0;  // never exceed this
input double          StrongTrendADX              = 25.0;  // >Preferred risk requires this ADX
input double          RiskCostBufferMoney         = 0.50;  // commission/slippage safety buffer
input double          ReducedRiskEquity           = 180.0;
input double          ReducedMaxRiskMoney         = 6.0;
input double          StopTradingEquity           = 160.0;
input double          RewardRiskRatio             = 2.50;
input double          MaxWeeklyLossMoney          = 20.0;
input int             MaxConsecutiveLossesWeek    = 3;
input int             MaxTradesPerDay             = 1;

// H1 trend filter
input int             H1FastEMAPeriod             = 50;
input int             H1SlowEMAPeriod             = 200;
input int             H1SlopeLookbackBars         = 3;
input int             H1ADXPeriod                 = 14;
input double          MinTrendADX                 = 20.0;
input bool            UseH1StructureFilter        = true;
input int             H1StructureBlockBars        = 3;     // recent 3 vs prior 3 closed H1 bars

// M15 pullback
input int             M15PullbackEMAPeriod        = 20;
input int             M15GuardEMAPeriod           = 50;
input int             PullbackLookbackBars        = 5;
input int             ATRPeriod                   = 14;
input double          MaxSignalBodyATR            = 1.50;

// M15 compression breakout
input int             BreakoutLookbackBars        = 8;
input double          BreakoutMaxRangeATR         = 3.00;
input double          MinBreakoutBodyATR          = 0.30;

// Stop construction
input int             StopLookbackBars            = 8;
input double          StopBufferATR               = 0.15;
input double          StopBufferSpreadMultiple    = 2.0;
input double          MinStopSpreadMultiple       = 5.0;

// Costs
input double          MaxSpreadPrice              = 0.40;  // price units, e.g. $0.40 on XAUUSD
input double          MaxSpreadRiskRatio          = 0.15;  // spread <= 15% of stop distance

// Trading session, using BROKER SERVER TIME
input bool            UseSessionFilter            = true;
input int             TradeStartHour              = 8;
input int             TradeEndHour                = 20;
input bool            UseFridayCutoff             = true;
input int             FridayCutoffHour            = 17;

// News filter: USD high-impact events, LIVE only.
// Official MQL5 calendar functions are unavailable in Strategy Tester.
input bool            UseNewsFilter               = true;
input int             NewsBlockBeforeMinutes      = 60;
input int             NewsBlockAfterMinutes       = 30;
input bool            NewsFailClosed              = true;  // live: block trading if calendar query fails

//============================= Globals ==============================
CTrade   trade;

datetime g_lastM15BarTime = 0;
bool     g_calendarFailureLogged = false;

int g_hH1EMA50   = INVALID_HANDLE;
int g_hH1EMA200  = INVALID_HANDLE;
int g_hH1ADX     = INVALID_HANDLE;
int g_hM15EMA20  = INVALID_HANDLE;
int g_hM15EMA50  = INVALID_HANDLE;
int g_hM15ATR    = INVALID_HANDLE;

//========================== Declarations ============================
bool   GetIndicatorValue(const int handle,const int buffer,const int shift,double &value);
bool   GetRate(const ENUM_TIMEFRAMES timeframe,const int shift,MqlRates &bar);
bool   IsNewM15Bar();
bool   IsStrategyTester();
double NormalizePrice(const double price);
datetime StartOfDay(const datetime when);
datetime StartOfWeek(const datetime when);
bool   IsHourInWindow(const int hour,const int startHour,const int endHour);
bool   IsTradingSession();
bool   IsSpreadAllowed(double &spreadPrice);
bool   IsNewsBlocked();
bool   HasAnyPositionOnSymbol();
int    CountEntryDealsToday();
double GetWeeklyRealizedPnL();
int    GetConsecutiveLossesThisWeek();
bool   IsTradeDealType(const ENUM_DEAL_TYPE type);
ENUM_TREND_DIRECTION GetH1Trend(double &adxValue);
bool   CheckH1Structure(const ENUM_TREND_DIRECTION direction);
bool   CheckPullbackSignal(const ENUM_TREND_DIRECTION direction);
bool   CheckBreakoutSignal(const ENUM_TREND_DIRECTION direction);
bool   BuildAndExecuteTrade(const ENUM_TREND_DIRECTION direction,const double adxValue,const string signalName);
bool   GetLowestLow(const ENUM_TIMEFRAMES timeframe,const int startShift,const int count,double &value);
bool   GetHighestHigh(const ENUM_TIMEFRAMES timeframe,const int startShift,const int count,double &value);
bool   CalculateExpectedLoss(const ENUM_ORDER_TYPE orderType,const double entry,const double stop,double &expectedLoss);
double EffectiveRiskCap();
bool   BrokerStopsAllowed(const ENUM_TREND_DIRECTION direction,const MqlTick &tick,const double sl,const double tp);
bool   IsTradeRetcodeSuccess(const uint retcode);
void   Log(const string text);

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
  {
   if(FixedVolume <= 0.0 || PreferredRiskMoney <= 0.0 || AbsoluteMaxRiskMoney <= 0.0 ||
      RewardRiskRatio <= 0.0 || StopTradingEquity <= 0.0)
     {
      Print("Invalid input parameters.");
      return INIT_FAILED;
     }

   if(PreferredRiskMoney > AbsoluteMaxRiskMoney)
     {
      Print("PreferredRiskMoney must be <= AbsoluteMaxRiskMoney.");
      return INIT_FAILED;
     }

   double minVolume = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double maxVolume = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   double volumeStep = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);

   if(minVolume <= 0.0 || volumeStep <= 0.0)
     {
      Print("Unable to read symbol volume specification.");
      return INIT_FAILED;
     }

   double stepUnits = FixedVolume / volumeStep;
   if(FixedVolume < minVolume - 1e-9 || FixedVolume > maxVolume + 1e-9 ||
      MathAbs(stepUnits - MathRound(stepUnits)) > 1e-8)
     {
      PrintFormat("FixedVolume %.4f is incompatible with %s. min=%.4f max=%.4f step=%.4f",
                  FixedVolume,_Symbol,minVolume,maxVolume,volumeStep);
      return INIT_FAILED;
     }

   g_hH1EMA50  = iMA(_Symbol,PERIOD_H1,H1FastEMAPeriod,0,MODE_EMA,PRICE_CLOSE);
   g_hH1EMA200 = iMA(_Symbol,PERIOD_H1,H1SlowEMAPeriod,0,MODE_EMA,PRICE_CLOSE);
   g_hH1ADX    = iADX(_Symbol,PERIOD_H1,H1ADXPeriod);
   g_hM15EMA20 = iMA(_Symbol,PERIOD_M15,M15PullbackEMAPeriod,0,MODE_EMA,PRICE_CLOSE);
   g_hM15EMA50 = iMA(_Symbol,PERIOD_M15,M15GuardEMAPeriod,0,MODE_EMA,PRICE_CLOSE);
   g_hM15ATR   = iATR(_Symbol,PERIOD_M15,ATRPeriod);

   if(g_hH1EMA50==INVALID_HANDLE || g_hH1EMA200==INVALID_HANDLE ||
      g_hH1ADX==INVALID_HANDLE || g_hM15EMA20==INVALID_HANDLE ||
      g_hM15EMA50==INVALID_HANDLE || g_hM15ATR==INVALID_HANDLE)
     {
      PrintFormat("Failed to create indicator handle(s). Error=%d",GetLastError());
      return INIT_FAILED;
     }

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(MaxDeviationPoints);
   trade.SetAsyncMode(false);
   if(!trade.SetTypeFillingBySymbol(_Symbol))
      Print("Warning: SetTypeFillingBySymbol failed; broker defaults will be used where possible.");

   g_lastM15BarTime = iTime(_Symbol,PERIOD_M15,0);

   if(IsStrategyTester() && UseNewsFilter)
      Print("NOTE: Built-in economic calendar is unavailable in Strategy Tester. News filter is disabled during backtests. Use an external calendar cache for news-aware historical testing.");

   PrintFormat("EA initialized on %s. volume=%.2f, preferredRisk=%.2f, hardRisk=%.2f, RR=%.2f",
               _Symbol,FixedVolume,PreferredRiskMoney,AbsoluteMaxRiskMoney,RewardRiskRatio);

   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
//| Expert deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(g_hH1EMA50  != INVALID_HANDLE) IndicatorRelease(g_hH1EMA50);
   if(g_hH1EMA200 != INVALID_HANDLE) IndicatorRelease(g_hH1EMA200);
   if(g_hH1ADX    != INVALID_HANDLE) IndicatorRelease(g_hH1ADX);
   if(g_hM15EMA20 != INVALID_HANDLE) IndicatorRelease(g_hM15EMA20);
   if(g_hM15EMA50 != INVALID_HANDLE) IndicatorRelease(g_hM15EMA50);
   if(g_hM15ATR   != INVALID_HANDLE) IndicatorRelease(g_hM15ATR);
  }

//+------------------------------------------------------------------+
//| Main tick                                                        |
//+------------------------------------------------------------------+
void OnTick()
  {
   // Signals are evaluated once, immediately after a new M15 bar starts.
   // All signal data therefore comes from CLOSED bars (shift >= 1).
   if(!IsNewM15Bar())
      return;

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(equity <= StopTradingEquity)
     {
      Log(StringFormat("BLOCK: equity %.2f <= stop threshold %.2f",equity,StopTradingEquity));
      return;
     }

   if(HasAnyPositionOnSymbol())
     {
      Log("BLOCK: an open position already exists on this symbol.");
      return;
     }

   if(CountEntryDealsToday() >= MaxTradesPerDay)
     {
      Log("BLOCK: daily trade limit reached.");
      return;
     }

   double weeklyPnL = GetWeeklyRealizedPnL();
   if(weeklyPnL <= -MaxWeeklyLossMoney)
     {
      Log(StringFormat("BLOCK: weekly realized P/L %.2f <= -%.2f",weeklyPnL,MaxWeeklyLossMoney));
      return;
     }

   int consecutiveLosses = GetConsecutiveLossesThisWeek();
   if(MaxConsecutiveLossesWeek > 0 && consecutiveLosses >= MaxConsecutiveLossesWeek)
     {
      Log(StringFormat("BLOCK: %d consecutive losses this week.",consecutiveLosses));
      return;
     }

   if(!IsTradingSession())
      return;

   double spreadPrice = 0.0;
   if(!IsSpreadAllowed(spreadPrice))
     {
      Log(StringFormat("BLOCK: spread %.3f exceeds allowed limit %.3f",spreadPrice,MaxSpreadPrice));
      return;
     }

   if(IsNewsBlocked())
     {
      Log("BLOCK: USD high-impact news window.");
      return;
     }

   double adxValue = 0.0;
   ENUM_TREND_DIRECTION trend = GetH1Trend(adxValue);
   if(trend == TREND_NONE)
      return;

   bool pullback = false;
   bool breakout = false;

   if(EntryMode == ENTRY_PULLBACK_ONLY || EntryMode == ENTRY_PULLBACK_OR_BREAKOUT)
      pullback = CheckPullbackSignal(trend);

   if(EntryMode == ENTRY_BREAKOUT_ONLY || EntryMode == ENTRY_PULLBACK_OR_BREAKOUT)
      breakout = CheckBreakoutSignal(trend);

   if(!pullback && !breakout)
      return;

   // If both happen on the same bar, label it as pullback+breakout but place only one trade.
   string signalName = pullback && breakout ? "PULLBACK+BREAKOUT" : (pullback ? "PULLBACK" : "BREAKOUT");
   BuildAndExecuteTrade(trend,adxValue,signalName);
  }

//+------------------------------------------------------------------+
//| Trade transaction logger                                         |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.deal == 0)
      return;

   if(!HistoryDealSelect(trans.deal))
      return;

   string symbol = HistoryDealGetString(trans.deal,DEAL_SYMBOL);
   long magic = HistoryDealGetInteger(trans.deal,DEAL_MAGIC);
   if(symbol != _Symbol || (ulong)magic != MagicNumber)
      return;

   ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal,DEAL_ENTRY);
   double price = HistoryDealGetDouble(trans.deal,DEAL_PRICE);
   double volume = HistoryDealGetDouble(trans.deal,DEAL_VOLUME);
   double profit = HistoryDealGetDouble(trans.deal,DEAL_PROFIT);
   double commission = HistoryDealGetDouble(trans.deal,DEAL_COMMISSION);
   double swap = HistoryDealGetDouble(trans.deal,DEAL_SWAP);
   double fee = HistoryDealGetDouble(trans.deal,DEAL_FEE);

   PrintFormat("TRADE DEAL: ticket=%I64u entry=%s price=%.*f vol=%.2f net=%.2f",
               trans.deal,EnumToString(entry),(int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS),price,
               volume,profit+commission+swap+fee);
  }

//============================= Helpers ==============================

bool GetIndicatorValue(const int handle,const int buffer,const int shift,double &value)
  {
   double data[1];
   ResetLastError();
   if(CopyBuffer(handle,buffer,shift,1,data) != 1)
      return false;
   value = data[0];
   return MathIsValidNumber(value);
  }

bool GetRate(const ENUM_TIMEFRAMES timeframe,const int shift,MqlRates &bar)
  {
   MqlRates rates[1];
   ResetLastError();
   if(CopyRates(_Symbol,timeframe,shift,1,rates) != 1)
      return false;
   bar = rates[0];
   return true;
  }

bool IsNewM15Bar()
  {
   datetime currentBar = iTime(_Symbol,PERIOD_M15,0);
   if(currentBar <= 0)
      return false;

   if(g_lastM15BarTime == 0)
     {
      g_lastM15BarTime = currentBar;
      return false;
     }

   if(currentBar == g_lastM15BarTime)
      return false;

   g_lastM15BarTime = currentBar;
   return true;
  }

bool IsStrategyTester()
  {
   return (MQLInfoInteger(MQL_TESTER) != 0);
  }

double NormalizePrice(const double price)
  {
   int digits = (int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS);
   double tickSize = SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0.0)
      tickSize = SymbolInfoDouble(_Symbol,SYMBOL_POINT);

   if(tickSize <= 0.0)
      return NormalizeDouble(price,digits);

   double normalized = MathRound(price/tickSize)*tickSize;
   return NormalizeDouble(normalized,digits);
  }

datetime StartOfDay(const datetime when)
  {
   MqlDateTime dt;
   TimeToStruct(when,dt);
   dt.hour = 0;
   dt.min = 0;
   dt.sec = 0;
   return StructToTime(dt);
  }

datetime StartOfWeek(const datetime when)
  {
   datetime dayStart = StartOfDay(when);
   MqlDateTime dt;
   TimeToStruct(dayStart,dt);
   int daysSinceMonday = (dt.day_of_week + 6) % 7; // Sunday=0, Monday=1
   return dayStart - (datetime)(daysSinceMonday * 86400);
  }

bool IsHourInWindow(const int hour,const int startHour,const int endHour)
  {
   if(startHour == endHour)
      return true; // full day
   if(startHour < endHour)
      return (hour >= startHour && hour < endHour);
   return (hour >= startHour || hour < endHour); // overnight window
  }

bool IsTradingSession()
  {
   datetime now = TimeTradeServer();
   MqlDateTime dt;
   TimeToStruct(now,dt);

   // Saturday/Sunday block
   if(dt.day_of_week == 0 || dt.day_of_week == 6)
      return false;

   if(UseFridayCutoff && dt.day_of_week == 5 && dt.hour >= FridayCutoffHour)
     {
      Log("BLOCK: Friday cutoff reached.");
      return false;
     }

   if(!UseSessionFilter)
      return true;

   if(!IsHourInWindow(dt.hour,TradeStartHour,TradeEndHour))
      return false;

   return true;
  }

bool IsSpreadAllowed(double &spreadPrice)
  {
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol,tick))
      return false;

   spreadPrice = tick.ask - tick.bid;
   if(spreadPrice <= 0.0)
      return false;

   return (spreadPrice <= MaxSpreadPrice);
  }

bool IsNewsBlocked()
  {
   if(!UseNewsFilter)
      return false;

   // MQL5 official calendar API is online-only and not permitted in Strategy Tester.
   if(IsStrategyTester())
      return false;

   datetime now = TimeTradeServer();
   datetime from = now - (datetime)(NewsBlockAfterMinutes * 60);
   datetime to   = now + (datetime)(NewsBlockBeforeMinutes * 60);

   MqlCalendarValue values[];
   ResetLastError();
   int total = CalendarValueHistory(values,from,to,NULL,"USD");
   if(total < 0)
     {
      if(!g_calendarFailureLogged)
        {
         PrintFormat("Economic calendar query failed. error=%d, failClosed=%s",
                     GetLastError(),NewsFailClosed ? "true" : "false");
         g_calendarFailureLogged = true;
        }
      return NewsFailClosed;
     }

   g_calendarFailureLogged = false;

   for(int i=0;i<total;i++)
     {
      MqlCalendarEvent event;
      if(!CalendarEventById(values[i].event_id,event))
         continue;

      if(event.importance == CALENDAR_IMPORTANCE_HIGH)
        {
         if(VerboseLog)
            PrintFormat("NEWS BLOCK: %s at %s server time",
                        event.name,TimeToString(values[i].time,TIME_DATE|TIME_MINUTES));
         return true;
        }
     }

   return false;
  }

bool HasAnyPositionOnSymbol()
  {
   int total = PositionsTotal();
   for(int i=0;i<total;i++)
     {
      string symbol = PositionGetSymbol(i);
      if(symbol == _Symbol)
         return true;
     }
   return false;
  }

bool IsTradeDealType(const ENUM_DEAL_TYPE type)
  {
   return (type == DEAL_TYPE_BUY || type == DEAL_TYPE_SELL);
  }

int CountEntryDealsToday()
  {
   datetime now = TimeTradeServer();
   if(!HistorySelect(StartOfDay(now),now))
      return 0;

   int count = 0;
   int total = HistoryDealsTotal();
   for(int i=0;i<total;i++)
     {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0)
         continue;

      if(HistoryDealGetString(ticket,DEAL_SYMBOL) != _Symbol)
         continue;
      if((ulong)HistoryDealGetInteger(ticket,DEAL_MAGIC) != MagicNumber)
         continue;

      ENUM_DEAL_TYPE type = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket,DEAL_TYPE);
      ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket,DEAL_ENTRY);
      if(IsTradeDealType(type) && entry == DEAL_ENTRY_IN)
         count++;
     }
   return count;
  }

double GetWeeklyRealizedPnL()
  {
   datetime now = TimeTradeServer();
   if(!HistorySelect(StartOfWeek(now),now))
      return 0.0;

   double pnl = 0.0;
   int total = HistoryDealsTotal();
   for(int i=0;i<total;i++)
     {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0)
         continue;

      if(HistoryDealGetString(ticket,DEAL_SYMBOL) != _Symbol)
         continue;
      if((ulong)HistoryDealGetInteger(ticket,DEAL_MAGIC) != MagicNumber)
         continue;

      ENUM_DEAL_TYPE type = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket,DEAL_TYPE);
      if(!IsTradeDealType(type))
         continue;

      pnl += HistoryDealGetDouble(ticket,DEAL_PROFIT);
      pnl += HistoryDealGetDouble(ticket,DEAL_COMMISSION);
      pnl += HistoryDealGetDouble(ticket,DEAL_SWAP);
      pnl += HistoryDealGetDouble(ticket,DEAL_FEE);
     }
   return pnl;
  }

int GetConsecutiveLossesThisWeek()
  {
   datetime now = TimeTradeServer();
   if(!HistorySelect(StartOfWeek(now),now))
      return 0;

   int losses = 0;
   int total = HistoryDealsTotal();

   // With this EA there is one entry and one full exit, no partial close.
   // Therefore consecutive exit deals are an adequate trade-level proxy.
   for(int i=total-1;i>=0;i--)
     {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0)
         continue;

      if(HistoryDealGetString(ticket,DEAL_SYMBOL) != _Symbol)
         continue;
      if((ulong)HistoryDealGetInteger(ticket,DEAL_MAGIC) != MagicNumber)
         continue;

      ENUM_DEAL_TYPE type = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket,DEAL_TYPE);
      ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket,DEAL_ENTRY);
      if(!IsTradeDealType(type) || (entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY))
         continue;

      double net = HistoryDealGetDouble(ticket,DEAL_PROFIT)
                 + HistoryDealGetDouble(ticket,DEAL_COMMISSION)
                 + HistoryDealGetDouble(ticket,DEAL_SWAP)
                 + HistoryDealGetDouble(ticket,DEAL_FEE);

      if(net < 0.0)
         losses++;
      else
         break;
     }

   return losses;
  }

ENUM_TREND_DIRECTION GetH1Trend(double &adxValue)
  {
   adxValue = 0.0;

   MqlRates bar1;
   if(!GetRate(PERIOD_H1,1,bar1))
      return TREND_NONE;

   double fast1=0.0,slow1=0.0,fastOld=0.0;
   if(!GetIndicatorValue(g_hH1EMA50,0,1,fast1) ||
      !GetIndicatorValue(g_hH1EMA200,0,1,slow1) ||
      !GetIndicatorValue(g_hH1EMA50,0,1+H1SlopeLookbackBars,fastOld) ||
      !GetIndicatorValue(g_hH1ADX,0,1,adxValue))
      return TREND_NONE;

   if(adxValue < MinTrendADX)
      return TREND_NONE;

   bool longTrend = (bar1.close > slow1 && fast1 > slow1 && fast1 > fastOld);
   bool shortTrend = (bar1.close < slow1 && fast1 < slow1 && fast1 < fastOld);

   if(longTrend)
     {
      if(UseH1StructureFilter && !CheckH1Structure(TREND_LONG))
         return TREND_NONE;
      return TREND_LONG;
     }

   if(shortTrend)
     {
      if(UseH1StructureFilter && !CheckH1Structure(TREND_SHORT))
         return TREND_NONE;
      return TREND_SHORT;
     }

   return TREND_NONE;
  }

bool CheckH1Structure(const ENUM_TREND_DIRECTION direction)
  {
   int n = (int)MathMax(2,H1StructureBlockBars);
   double recentHigh=0.0,recentLow=0.0,priorHigh=0.0,priorLow=0.0;

   if(!GetHighestHigh(PERIOD_H1,1,n,recentHigh) ||
      !GetLowestLow(PERIOD_H1,1,n,recentLow) ||
      !GetHighestHigh(PERIOD_H1,1+n,n,priorHigh) ||
      !GetLowestLow(PERIOD_H1,1+n,n,priorLow))
      return false;

   if(direction == TREND_LONG)
      return (recentHigh > priorHigh && recentLow > priorLow);
   if(direction == TREND_SHORT)
      return (recentHigh < priorHigh && recentLow < priorLow);

   return false;
  }

bool CheckPullbackSignal(const ENUM_TREND_DIRECTION direction)
  {
   bool touched = false;

   for(int shift=2;shift<2+PullbackLookbackBars;shift++)
     {
      MqlRates bar;
      double ema20=0.0,ema50=0.0;
      if(!GetRate(PERIOD_M15,shift,bar) ||
         !GetIndicatorValue(g_hM15EMA20,0,shift,ema20) ||
         !GetIndicatorValue(g_hM15EMA50,0,shift,ema50))
         return false;

      if(direction == TREND_LONG)
        {
         if(bar.close < ema50)
            return false; // pullback broke the M15 guard trend
         if(bar.low <= ema20)
            touched = true;
        }
      else if(direction == TREND_SHORT)
        {
         if(bar.close > ema50)
            return false;
         if(bar.high >= ema20)
            touched = true;
        }
     }

   if(!touched)
      return false;

   MqlRates bar1,bar2;
   double ema20_1=0.0,atr1=0.0;
   if(!GetRate(PERIOD_M15,1,bar1) || !GetRate(PERIOD_M15,2,bar2) ||
      !GetIndicatorValue(g_hM15EMA20,0,1,ema20_1) ||
      !GetIndicatorValue(g_hM15ATR,0,1,atr1))
      return false;

   if(atr1 <= 0.0)
      return false;

   double body = MathAbs(bar1.close-bar1.open);
   if(body > MaxSignalBodyATR*atr1)
      return false;

   if(direction == TREND_LONG)
      return (bar1.close > bar1.open && bar1.close > bar2.high && bar1.close > ema20_1);

   if(direction == TREND_SHORT)
      return (bar1.close < bar1.open && bar1.close < bar2.low && bar1.close < ema20_1);

   return false;
  }

bool CheckBreakoutSignal(const ENUM_TREND_DIRECTION direction)
  {
   if(BreakoutLookbackBars < 4)
      return false;

   double rangeHigh=0.0,rangeLow=0.0,atrPreBreakout=0.0;
   if(!GetHighestHigh(PERIOD_M15,2,BreakoutLookbackBars,rangeHigh) ||
      !GetLowestLow(PERIOD_M15,2,BreakoutLookbackBars,rangeLow) ||
      !GetIndicatorValue(g_hM15ATR,0,2,atrPreBreakout))
      return false;

   if(atrPreBreakout <= 0.0)
      return false;

   double rangeWidth = rangeHigh-rangeLow;
   if(rangeWidth <= 0.0 || rangeWidth > BreakoutMaxRangeATR*atrPreBreakout)
      return false;

   MqlRates bar1;
   if(!GetRate(PERIOD_M15,1,bar1))
      return false;

   double body = MathAbs(bar1.close-bar1.open);
   if(body < MinBreakoutBodyATR*atrPreBreakout || body > MaxSignalBodyATR*atrPreBreakout)
      return false;

   if(direction == TREND_LONG)
      return (bar1.close > bar1.open && bar1.close > rangeHigh);

   if(direction == TREND_SHORT)
      return (bar1.close < bar1.open && bar1.close < rangeLow);

   return false;
  }

bool BuildAndExecuteTrade(const ENUM_TREND_DIRECTION direction,const double adxValue,const string signalName)
  {
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol,tick))
      return false;

   double spread = tick.ask-tick.bid;
   if(spread <= 0.0 || spread > MaxSpreadPrice)
      return false;

   double atr1=0.0;
   if(!GetIndicatorValue(g_hM15ATR,0,1,atr1) || atr1 <= 0.0)
      return false;

   double structure=0.0;
   if(direction == TREND_LONG)
     {
      if(!GetLowestLow(PERIOD_M15,1,StopLookbackBars,structure))
         return false;
     }
   else
     {
      if(!GetHighestHigh(PERIOD_M15,1,StopLookbackBars,structure))
         return false;
     }

   double buffer = MathMax(spread*StopBufferSpreadMultiple,atr1*StopBufferATR);
   double entry = (direction==TREND_LONG ? tick.ask : tick.bid);
   double sl = (direction==TREND_LONG ? structure-buffer : structure+buffer);

   sl = NormalizePrice(sl);

   double stopDistance = MathAbs(entry-sl);
   if(stopDistance <= 0.0)
      return false;

   if(stopDistance < spread*MinStopSpreadMultiple)
     {
      Log(StringFormat("REJECT %s: stop %.3f is too tight vs spread %.3f",signalName,stopDistance,spread));
      return false;
     }

   if(spread/stopDistance > MaxSpreadRiskRatio)
     {
      Log(StringFormat("REJECT %s: spread/stop %.1f%% > %.1f%%",
                       signalName,100.0*spread/stopDistance,100.0*MaxSpreadRiskRatio));
      return false;
     }

   ENUM_ORDER_TYPE orderType = (direction==TREND_LONG ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
   double expectedLoss=0.0;
   if(!CalculateExpectedLoss(orderType,entry,sl,expectedLoss))
      return false;

   expectedLoss += MathMax(0.0,RiskCostBufferMoney);
   double riskCap = EffectiveRiskCap();

   if(expectedLoss > riskCap)
     {
      Log(StringFormat("REJECT %s: expected loss %.2f > effective cap %.2f",signalName,expectedLoss,riskCap));
      return false;
     }

   // The 8-10 money-risk band is reserved for stronger H1 trends.
   if(expectedLoss > PreferredRiskMoney && adxValue < StrongTrendADX)
     {
      Log(StringFormat("REJECT %s: loss %.2f > preferred %.2f but ADX %.1f < strong %.1f",
                       signalName,expectedLoss,PreferredRiskMoney,adxValue,StrongTrendADX));
      return false;
     }

   double tp = (direction==TREND_LONG ? entry+stopDistance*RewardRiskRatio
                                      : entry-stopDistance*RewardRiskRatio);
   tp = NormalizePrice(tp);

   if(!BrokerStopsAllowed(direction,tick,sl,tp))
     {
      Log(StringFormat("REJECT %s: SL/TP violates broker minimum stop distance.",signalName));
      return false;
     }

   string side = (direction==TREND_LONG ? "BUY" : "SELL");
   string comment = StringFormat("XAU_GROWTH_%s",signalName);

   PrintFormat("SIGNAL %s %s | entry=%.*f sl=%.*f tp=%.*f stop=%.3f risk~=%.2f ADX=%.1f spread=%.3f",
               signalName,side,(int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS),entry,
               (int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS),sl,
               (int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS),tp,
               stopDistance,expectedLoss,adxValue,spread);

   ResetLastError();
   bool sent = false;
   if(direction == TREND_LONG)
      sent = trade.Buy(FixedVolume,_Symbol,0.0,sl,tp,comment);
   else
      sent = trade.Sell(FixedVolume,_Symbol,0.0,sl,tp,comment);

   uint retcode = trade.ResultRetcode();
   if(!sent || !IsTradeRetcodeSuccess(retcode))
     {
      PrintFormat("ORDER FAILED: sent=%s retcode=%u (%s) lastError=%d",
                  sent ? "true" : "false",retcode,trade.ResultRetcodeDescription(),GetLastError());
      return false;
     }

   PrintFormat("ORDER ACCEPTED: retcode=%u (%s), deal=%I64u order=%I64u price=%.*f",
               retcode,trade.ResultRetcodeDescription(),trade.ResultDeal(),trade.ResultOrder(),
               (int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS),trade.ResultPrice());
   return true;
  }

bool GetLowestLow(const ENUM_TIMEFRAMES timeframe,const int startShift,const int count,double &value)
  {
   if(count <= 0)
      return false;

   MqlRates bar;
   if(!GetRate(timeframe,startShift,bar))
      return false;

   value = bar.low;
   for(int i=1;i<count;i++)
     {
      if(!GetRate(timeframe,startShift+i,bar))
         return false;
      if(bar.low < value)
         value = bar.low;
     }
   return true;
  }

bool GetHighestHigh(const ENUM_TIMEFRAMES timeframe,const int startShift,const int count,double &value)
  {
   if(count <= 0)
      return false;

   MqlRates bar;
   if(!GetRate(timeframe,startShift,bar))
      return false;

   value = bar.high;
   for(int i=1;i<count;i++)
     {
      if(!GetRate(timeframe,startShift+i,bar))
         return false;
      if(bar.high > value)
         value = bar.high;
     }
   return true;
  }

bool CalculateExpectedLoss(const ENUM_ORDER_TYPE orderType,const double entry,const double stop,double &expectedLoss)
  {
   expectedLoss = 0.0;
   double profit = 0.0;
   ResetLastError();

   if(!OrderCalcProfit(orderType,_Symbol,FixedVolume,entry,stop,profit))
     {
      PrintFormat("OrderCalcProfit failed. error=%d",GetLastError());
      return false;
     }

   // For a valid stop, projected P/L must be negative.
   if(!MathIsValidNumber(profit) || profit >= 0.0)
     {
      PrintFormat("Unexpected OrderCalcProfit result: %.4f",profit);
      return false;
     }

   expectedLoss = MathAbs(profit);
   return true;
  }

double EffectiveRiskCap()
  {
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(equity <= ReducedRiskEquity)
      return MathMin(AbsoluteMaxRiskMoney,ReducedMaxRiskMoney);
   return AbsoluteMaxRiskMoney;
  }

bool BrokerStopsAllowed(const ENUM_TREND_DIRECTION direction,const MqlTick &tick,const double sl,const double tp)
  {
   long stopLevelPoints = SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL);
   double point = SymbolInfoDouble(_Symbol,SYMBOL_POINT);
   double minDistance = MathMax(0.0,(double)stopLevelPoints*point);

   if(direction == TREND_LONG)
     {
      if(sl >= tick.bid || tp <= tick.ask)
         return false;
      if(minDistance > 0.0 && ((tick.bid-sl) < minDistance || (tp-tick.ask) < minDistance))
         return false;
     }
   else if(direction == TREND_SHORT)
     {
      if(sl <= tick.ask || tp >= tick.bid)
         return false;
      if(minDistance > 0.0 && ((sl-tick.ask) < minDistance || (tick.bid-tp) < minDistance))
         return false;
     }
   else
      return false;

   return true;
  }

bool IsTradeRetcodeSuccess(const uint retcode)
  {
   return (retcode == TRADE_RETCODE_DONE ||
           retcode == TRADE_RETCODE_DONE_PARTIAL ||
           retcode == TRADE_RETCODE_PLACED);
  }

void Log(const string text)
  {
   if(VerboseLog)
      Print(text);
  }
//+------------------------------------------------------------------+
