// ==================================================================
// 【功能说明】一次性脚本：市价开 0.01 手并挂固定点数 SL/TP
//
// 核心逻辑：
//   1. OnStart 校验终端/账户/品种可交易与手数有效性
//   2. 按方向由 Ask / Bid 加减点数计算 SL/TP 后市价下单
//   3. InpMagic 非 0 时设置魔术号，可指定交易品种
//
// 关键参数：InpSide=SIDE_BUY, InpLots=0.01, InpTPPoints=6000, InpSLPoints=4000
// 注意事项：固定点数未校验平台最小止损距离；重复运行会重复开仓
// ==================================================================

//+------------------------------------------------------------------+
//|                         Open_0.01_TP6000_SL4000.mq5              |
//|                 开 0.01 手并设置止盈止损                         |
//+------------------------------------------------------------------+
#property script_show_inputs
#property strict

#include <Trade\Trade.mqh>

enum ENUM_SIDE
{
   SIDE_BUY  = 0,
   SIDE_SELL = 1
};

input ENUM_SIDE InpSide     = SIDE_BUY; // 交易方向
input double    InpLots     = 0.01;     // 手数（lots）
input int       InpTPPoints = 6000;     // 止盈（点）
input int       InpSLPoints = 4000;     // 止损（点）
input string    InpSymbol   = "";       // 交易品种（空=当前图表）
input long      InpMagic    = 0;        // 魔术号（0=不设置）

CTrade trade;

bool CalcStops(const string symbol, const ENUM_SIDE side, double &out_sl, double &out_tp)
{
   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);

   double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0) return false;

   if(InpTPPoints <= 0 && InpSLPoints <= 0) return false;

   if(side == SIDE_BUY) {
      if(InpSLPoints > 0) out_sl = NormalizeDouble(ask - InpSLPoints * point, digits);
      if(InpTPPoints > 0) out_tp = NormalizeDouble(ask + InpTPPoints * point, digits);
      return true;
   }

   if(side == SIDE_SELL) {
      if(InpSLPoints > 0) out_sl = NormalizeDouble(bid + InpSLPoints * point, digits);
      if(InpTPPoints > 0) out_tp = NormalizeDouble(bid - InpTPPoints * point, digits);
      return true;
   }

   return false;
}

void OnStart()
{
   string symbol = (InpSymbol == "" ? _Symbol : InpSymbol);

   if(!SymbolSelect(symbol, true)) {
      Print("品种选择失败: ", symbol);
      return;
   }

   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)) {
      Print("终端交易被禁用");
      return;
   }

   if(!AccountInfoInteger(ACCOUNT_TRADE_ALLOWED)) {
      Print("账号不允许交易");
      return;
   }

   long trade_mode = SymbolInfoInteger(symbol, SYMBOL_TRADE_MODE);
   if(trade_mode == SYMBOL_TRADE_MODE_DISABLED) {
      Print("该品种不允许交易: ", symbol);
      return;
   }

   if(InpLots <= 0.0) {
      Print("手数无效: ", InpLots);
      return;
   }

   if(InpMagic != 0) trade.SetExpertMagicNumber((ulong)InpMagic);

   double sl = 0.0;
   double tp = 0.0;
   if(!CalcStops(symbol, InpSide, sl, tp)) {
      Print("计算止盈止损失败，请检查报价和输入参数");
      return;
   }

   bool ok = false;
   if(InpSide == SIDE_BUY) {
      ok = trade.Buy(InpLots, symbol, 0.0, sl, tp, "Open_0.01_TP6000_SL4000");
   } else {
      ok = trade.Sell(InpLots, symbol, 0.0, sl, tp, "Open_0.01_TP6000_SL4000");
   }

   if(ok) {
      Print("下单成功: symbol=", symbol, " lots=", InpLots, " sl=", sl, " tp=", tp);
   } else {
      Print("下单失败: ret=", trade.ResultRetcode(),
            " desc=", trade.ResultRetcodeDescription());
   }
}
