//+------------------------------------------------------------------+
//|                                 SetTP_GoldenScalper_To3000.mq5   |
//|                        Set Take Profit for GoldenScalper trades  |
//+------------------------------------------------------------------+
#property script_show_inputs
#property strict

#include <Trade\Trade.mqh>

input int      InpTakeProfitPoints = 3000;   // Take Profit (Points)
input long     InpMagicNum         = 888888; // GoldenScalper magic number
input bool     InpOnlyCurrentSymbol= true;   // Only current chart symbol

CTrade trade;

bool ComputeTP(ENUM_POSITION_TYPE type, double open_price, double &out_tp)
{
   if(InpTakeProfitPoints <= 0) return false;
   if(type == POSITION_TYPE_BUY) {
      out_tp = NormalizeDouble(open_price + InpTakeProfitPoints * _Point, _Digits);
      return true;
   }
   if(type == POSITION_TYPE_SELL) {
      out_tp = NormalizeDouble(open_price - InpTakeProfitPoints * _Point, _Digits);
      return true;
   }
   return false;
}

void OnStart()
{
   int total = 0;
   int updated = 0;
   int skipped = 0;
   int failed = 0;

   for(int i = PositionsTotal() - 1; i >= 0; --i) {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;

      string sym = PositionGetString(POSITION_SYMBOL);
      if(InpOnlyCurrentSymbol && sym != _Symbol) continue;

      long magic = PositionGetInteger(POSITION_MAGIC);
      if(magic != InpMagicNum) continue;

      total++;

      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double open_price = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl = PositionGetDouble(POSITION_SL);
      double tp = PositionGetDouble(POSITION_TP);

      double new_tp = 0.0;
      if(!ComputeTP(type, open_price, new_tp)) {
         skipped++;
         continue;
      }

      if(MathAbs(tp - new_tp) < (_Point / 2.0)) {
         skipped++;
         continue;
      }

      if(trade.PositionModify(sym, sl, new_tp)) {
         updated++;
         Print("TP updated: ", sym, " ticket=", ticket, " tp=", new_tp);
      } else {
         failed++;
         Print("TP update failed: ", sym, " ticket=", ticket, " ret=", trade.ResultRetcode(),
               " desc=", trade.ResultRetcodeDescription());
      }
   }

   Print("SetTP_GoldenScalper_To3000 done. matched=", total,
         " updated=", updated, " skipped=", skipped, " failed=", failed);
}
