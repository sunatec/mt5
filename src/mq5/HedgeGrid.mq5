// ==================================================================
// 【功能说明】双向对冲网格策略 EA，按固定间距加仓并给每单挂止盈
//
// 核心逻辑：
//   1. OnTick 每 tick 运行，点差超 InpMaxSpread 则跳过本 tick
//   2. 仅统计当前品种 + InpMagic 的持仓
//   3. 空仓时同时开多空，逆势按网格间距加仓，最多 InpMaxLevels 层
//   4. 每单带 TP，不设 SL
//
// 关键参数：InpBaseLot=0.01, InpGridStepPoints=300, InpMaxLevels=5, InpMagic=20260225
// 注意事项：每单无硬止损，单边行情下网格加仓回撤风险大；只作用于当前品种 + 指定 magic
// ==================================================================

//+------------------------------------------------------------------+
//|                                                  HedgeGrid.mq5    |
//|                                     简单双向对冲网格               |
//+------------------------------------------------------------------+
#property strict
#include <Trade\Trade.mqh>

input group "=== Grid Settings ==="
input double   InpBaseLot        = 0.01;
input double   InpLotMultiplier  = 1.0;   // 1.0 = 不加倍
input int      InpGridStepPoints = 300;   // 网格间距(点)
input int      InpTakeProfitPts  = 300;   // 每单止盈(点)
input int      InpMaxLevels      = 5;     // 每边最大层数
input int      InpMaxSpread      = 300;   // 最大点差(点)
input int      InpSlippage       = 50;
input int      InpMagic          = 20260225;
input bool     InpStartHedge     = true;  // 空仓时同时开多空

CTrade trade;

int OnInit()
{
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpSlippage);
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(spread > InpMaxSpread) return;

   int buyCount = 0, sellCount = 0;
   double lowestBuy = 0.0, highestSell = 0.0;

   for(int i=PositionsTotal()-1; i>=0; --i)
   {
      if(!PositionSelectByIndex(i)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((int)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      int type = (int)PositionGetInteger(POSITION_TYPE);
      double price = PositionGetDouble(POSITION_PRICE_OPEN);

      if(type == POSITION_TYPE_BUY)
      {
         buyCount++;
         if(lowestBuy == 0.0 || price < lowestBuy) lowestBuy = price;
      }
      else if(type == POSITION_TYPE_SELL)
      {
         sellCount++;
         if(highestSell == 0.0 || price > highestSell) highestSell = price;
      }
   }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   if(buyCount == 0 && sellCount == 0 && InpStartHedge)
   {
      OpenBuy(0, ask);
      OpenSell(0, bid);
      return;
   }

   if(buyCount < InpMaxLevels && lowestBuy > 0.0)
   {
      double triggerBuy = lowestBuy - InpGridStepPoints * _Point;
      if(bid <= triggerBuy)
         OpenBuy(buyCount, ask);
   }

   if(sellCount < InpMaxLevels && highestSell > 0.0)
   {
      double triggerSell = highestSell + InpGridStepPoints * _Point;
      if(ask >= triggerSell)
         OpenSell(sellCount, bid);
   }
}

void OpenBuy(int level, double price)
{
   double lot = InpBaseLot * MathPow(InpLotMultiplier, level);
   double tp  = NormalizeDouble(price + InpTakeProfitPts * _Point, _Digits);
   trade.Buy(lot, _Symbol, price, 0, tp, "Grid Buy");
}

void OpenSell(int level, double price)
{
   double lot = InpBaseLot * MathPow(InpLotMultiplier, level);
   double tp  = NormalizeDouble(price - InpTakeProfitPts * _Point, _Digits);
   trade.Sell(lot, _Symbol, price, 0, tp, "Grid Sell");
}
