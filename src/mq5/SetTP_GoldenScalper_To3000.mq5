// ==================================================================
// 【功能说明】一次性脚本：把 GoldenScalper(magic=888888) 持仓的 TP 统一改为 3000 点
//
// 核心逻辑：
//   1. OnStart 倒序遍历持仓，仅处理 magic=888888 且(默认)当前品种
//   2. 按开仓价 ±3000 点计算新 TP，已接近则跳过
//   3. PositionModify 按品种名改单，保留原 SL
//
// 关键参数：InpTakeProfitPoints=3000, InpMagicNum=888888, InpOnlyCurrentSymbol=true
// 注意事项：仅对指定 magic 生效，其余持仓全部跳过；按品种名改单，对冲账户同品种多单需留意
// ==================================================================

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
   int skipped_magic = 0;
   int skipped_symbol = 0;
   int skipped_tp_equal = 0;
   int skipped_tp_disabled = 0;
   int skipped_select_fail = 0;
   int skipped_ticket_zero = 0;

   for(int i = PositionsTotal() - 1; i >= 0; --i) {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) {
         skipped_ticket_zero++;
         continue;
      }
      if(!PositionSelectByTicket(ticket)) {
         skipped_select_fail++;
         Print("Skip: select failed. ticket=", ticket);
         continue;
      }

      string sym = PositionGetString(POSITION_SYMBOL);
      if(InpOnlyCurrentSymbol && sym != _Symbol) {
         skipped_symbol++;
         Print("Skip: symbol mismatch. ticket=", ticket, " sym=", sym, " chart=", _Symbol);
         continue;
      }

      long magic = PositionGetInteger(POSITION_MAGIC);
      if(magic != InpMagicNum) {
         skipped_magic++;
         Print("Skip: magic mismatch. ticket=", ticket, " magic=", magic);
         continue;
      }

      total++;

      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double open_price = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl = PositionGetDouble(POSITION_SL);
      double tp = PositionGetDouble(POSITION_TP);

      double new_tp = 0.0;
      if(!ComputeTP(type, open_price, new_tp)) {
         skipped_tp_disabled++;
         Print("Skip: TP disabled or invalid. ticket=", ticket, " tp_points=", InpTakeProfitPoints);
         skipped++;
         continue;
      }

      if(MathAbs(tp - new_tp) < (_Point / 2.0)) {
         skipped_tp_equal++;
         Print("Skip: TP already near target. ticket=", ticket, " current_tp=", tp, " target_tp=", new_tp);
         skipped++;
         continue;
      }

      if(trade.PositionModify(sym, sl, new_tp)) {
         updated++;
         Print("TP updated: ", sym, " ticket=", ticket, " tp=", new_tp, " sl=", sl, " open=", open_price);
      } else {
         failed++;
         Print("TP update failed: ", sym, " ticket=", ticket, " ret=", trade.ResultRetcode(),
               " desc=", trade.ResultRetcodeDescription());
      }
   }

   Print("SetTP_GoldenScalper_To3000 done. matched=", total,
         " updated=", updated, " skipped=", skipped, " failed=", failed,
         " skip_magic=", skipped_magic, " skip_symbol=", skipped_symbol,
         " skip_tp_equal=", skipped_tp_equal, " skip_tp_disabled=", skipped_tp_disabled,
         " skip_select_fail=", skipped_select_fail, " skip_ticket_zero=", skipped_ticket_zero);
}
