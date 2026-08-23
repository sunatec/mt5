//+------------------------------------------------------------------+
//|                                  AI_Auto_Target_Martingale_v8_5.mq5|
//|                               Copyright 2026, AI Trader Lab     |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, AI Trader Lab"
#property link      "https://www.mql5.com"
#property version   "8.50"
#property strict

#include <Trade\Trade.mqh>
CTrade trade;

//--- 输入参数 ---
input group "--- 基础马丁参数 (逆势防御) ---"
input double   InpBaseLot        = 0.01;       // 初始手数
input double   InpLotMultiplier  = 1.4;        // 马丁逆势倍率
input int      InpMaxOrders      = 6;          // 最大总持仓层数

input group "--- 顺势加仓参数 (盈利放大利润) ---"
input bool     InpUsePyramiding  = true;       // 是否开启盈利顺势加仓
input double   InpPyramidSpacing = 2.0;        // 顺势加仓间距 (ATR倍数)
input double   InpPyramidLotMult = 0.8;        // 顺势加仓手数倍率

input group "--- AI 自适应移动止损 (锁利安防) ---"
input bool     InpUseTrailing    = true;       // 是否开启移动盈利止损
input double   InpTrailingStart  = 1.5;        // 移动止损触发门槛 (盈利达 ATR 的倍数时启动)
input double   InpTrailingStep   = 1.0;        // 移动止损追踪距离 (SL 距离当前价的 ATR 倍数)

input group "--- AI 波动率核心参数 ---"
input int      InpATRPeriod      = 14;         // ATR 周期
input double   InpSpacingATRMult = 1.5;        // 逆势防线间距 ATR 倍数
input double   InpBaseExtTPMult  = 3.0;        // 基础盈利 ATR 倍数 
input double   InpMaxStopLossATR = 6.0;        // 动态初始止损 ATR 极限倍数

//--- 全局变量 ---
int      atrHandle;
int      rsiHandle;      
ulong    magicNumber   = 20260629;             // 独立策略魔术手

//+------------------------------------------------------------------+
//| 🛠️ 核心合规函数：满足平台商硬性点差限制                         |
//+------------------------------------------------------------------+
void GetValidStops(ENUM_POSITION_TYPE posType, double price, double sl, double tp, double &validSL, double &validTP)
{
   double minStops = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   
   if(minStops == 0) 
   {
      minStops = (double)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) * _Point * 2.0; 
   }
   
   validSL = (sl == 0) ? 0 : NormalizeDouble(sl, _Digits);
   validTP = (tp == 0) ? 0 : NormalizeDouble(tp, _Digits);
   
   if(posType == POSITION_TYPE_BUY)
   {
      if(validSL > 0 && price - validSL < minStops) validSL = NormalizeDouble(price - minStops, _Digits);
      if(validTP > 0 && validTP - price < minStops) validTP = NormalizeDouble(price + minStops, _Digits);
   }
   else if(posType == POSITION_TYPE_SELL)
   {
      if(validSL > 0 && validSL - price < minStops) validSL = NormalizeDouble(price + minStops, _Digits);
      if(validTP > 0 && price - validTP < minStops) validTP = NormalizeDouble(price - minStops, _Digits);
   }
}

//+------------------------------------------------------------------+
//| 本地统计持仓（精准捕获首单、最新单以及最高/最低价锚点）          |
//+------------------------------------------------------------------+
void GetPositionStats(int &buyCount, int &sellCount, 
                      double &buyFirstPrice, double &sellFirstPrice,
                      double &buyLastPrice, double &sellLastPrice, 
                      double &buyLots, double &sellLots)
{
   buyCount = 0; sellCount = 0; buyLots = 0; sellLots = 0; 
   buyLastPrice = 0; buyFirstPrice = 0;
   sellLastPrice = 999999; sellFirstPrice = 0;
   
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol && PositionGetInteger(POSITION_MAGIC) == magicNumber)
      {
         double price = PositionGetDouble(POSITION_PRICE_OPEN);
         double volume = PositionGetDouble(POSITION_VOLUME);
         
         if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
         {
            buyCount++; 
            buyLots += volume; 
            if(buyFirstPrice == 0 || price < buyFirstPrice) buyFirstPrice = price; 
            if(price > buyLastPrice) buyLastPrice = price;                         
         }
         else if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_SELL)
         {
            sellCount++; 
            sellLots += volume; 
            if(sellFirstPrice == 0 || price > sellFirstPrice) sellFirstPrice = price; 
            if(price < sellLastPrice) sellLastPrice = price;                          
         }
      }
   }
   if(sellLastPrice == 999999) sellLastPrice = 0;
}

//+------------------------------------------------------------------+
//| 批量修改订单                                                     |
//+------------------------------------------------------------------+
void UpdatePositionOrders(long posType, double sl, double tp)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol && PositionGetInteger(POSITION_MAGIC) == magicNumber && PositionGetInteger(POSITION_TYPE) == posType)
      {
         double currentSL = PositionGetDouble(POSITION_SL);
         double currentTP = PositionGetDouble(POSITION_TP);
         
         // 只有当计算出的新SL/TP与当前有实质变化时才修改，避免重复请求
         if(NormalizeDouble(currentSL, _Digits) != NormalizeDouble(sl, _Digits) || 
            NormalizeDouble(currentTP, _Digits) != NormalizeDouble(tp, _Digits))
         {
            trade.PositionModify(PositionGetInteger(POSITION_TICKET), sl, tp);
         }
      }
   }
}

//+------------------------------------------------------------------+
//| 自动识别持仓状态并实时重算全局目标（智能融合逆势逃跑与顺势追踪） |
//+------------------------------------------------------------------+
void AutoRecognizeGlobalTargets(double atr, int buyCount, int sellCount, double buyFirstPrice, double sellFirstPrice)
{
   double totalBuyLots = 0, totalSellLots = 0;
   double buyPriceSum = 0, sellPriceSum = 0;
   
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) == _Symbol && PositionGetInteger(POSITION_MAGIC) == magicNumber)
      {
         double price = PositionGetDouble(POSITION_PRICE_OPEN);
         double volume = PositionGetDouble(POSITION_VOLUME);
         
         if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
         {
            buyPriceSum += price * volume;
            totalBuyLots += volume;
         }
         else if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_SELL)
         {
            sellPriceSum += price * volume;
            totalSellLots += volume;
         }
      }
   }

   // ====== 多单风控、动态止盈与移动止损链 ======
   if(totalBuyLots > 0 && buyCount > 0)
   {
      double buyAvgPrice = buyPriceSum / totalBuyLots;
      double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      
      double proposedTP = 0;
      double proposedSL = buyFirstPrice - (atr * InpMaxStopLossATR); // 默认初始硬止损
      
      // 读取当前仓位现有的止损值，用于追踪比对
      double existingSL = 0;
      for(int i=0; i<PositionsTotal(); i++) {
         if(PositionGetSymbol(i)==_Symbol && PositionGetInteger(POSITION_MAGIC)==magicNumber && PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY) {
            existingSL = PositionGetDouble(POSITION_SL); break;
         }
      }

      if(currentBid < buyAvgPrice) 
      {
         // 【逆势状态】：收缩止盈，快速出局，不启动移动止损
         double dynamicTPPoints = atr * (InpBaseExtTPMult / (double)buyCount);
         proposedTP = buyAvgPrice + dynamicTPPoints;
      }
      else 
      {
         // 【顺势状态】：放大整体利润空间
         proposedTP = buyAvgPrice + (atr * InpBaseExtTPMult * 1.5);
         
         // 🛠️ 核心逻辑：移动止损激活检测
         if(InpUseTrailing)
         {
            double trailStartPrice = buyAvgPrice + (atr * InpTrailingStart);
            if(currentBid >= trailStartPrice)
            {
               // 移动止损的目标线 = 当前买价(Bid) - 追踪距离
               double trailSLPrice = currentBid - (atr * InpTrailingStep);
               
               // 移动止损只能往盈利方向上移，不能下调
               if(trailSLPrice > existingSL) {
                  proposedSL = trailSLPrice;
               } else {
                  proposedSL = existingSL;
               }
            }
            else if(existingSL > 0)
            {
               proposedSL = existingSL; // 若已经启动过移损，保持原移损位不变
            }
         }
      }
      
      double finalSL, finalTP;
      GetValidStops(POSITION_TYPE_BUY, currentAsk, proposedSL, proposedTP, finalSL, finalTP);
      UpdatePositionOrders(POSITION_TYPE_BUY, finalSL, finalTP);
   }

   // ====== 空单风控、动态止盈与移动止损链 ======
   if(totalSellLots > 0 && sellCount > 0)
   {
      double sellAvgPrice = sellPriceSum / totalSellLots;
      double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      
      double proposedTP = 0;
      double proposedSL = sellFirstPrice + (atr * InpMaxStopLossATR); // 默认初始硬止损
      
      double existingSL = 0;
      for(int i=0; i<PositionsTotal(); i++) {
         if(PositionGetSymbol(i)==_Symbol && PositionGetInteger(POSITION_MAGIC)==magicNumber && PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_SELL) {
            existingSL = PositionGetDouble(POSITION_SL); break;
         }
      }

      if(currentAsk > sellAvgPrice) 
      {
         // 【逆势状态】：收缩止盈，保本快跑
         double dynamicTPPoints = atr * (InpBaseExtTPMult / (double)sellCount);
         proposedTP = sellAvgPrice - dynamicTPPoints;
      }
      else 
      {
         // 【顺势状态】：放大下方空间
         proposedTP = sellAvgPrice - (atr * InpBaseExtTPMult * 1.5);
         
         // 🛠️ 核心逻辑：移动止损激活检测
         if(InpUseTrailing)
         {
            double trailStartPrice = sellAvgPrice - (atr * InpTrailingStart);
            if(currentAsk <= trailStartPrice)
            {
               // 移动止损的目标线 = 当前卖价(Ask) + 追踪距离
               double trailSLPrice = currentAsk + (atr * InpTrailingStep);
               
               // 空单移动止损只能往下移，不能上调
               if(existingSL == 0 || trailSLPrice < existingSL) {
                  proposedSL = trailSLPrice;
               } else {
                  proposedSL = existingSL;
               }
            }
            else if(existingSL > 0)
            {
               proposedSL = existingSL;
            }
         }
      }
      
      double finalSL, finalTP;
      GetValidStops(POSITION_TYPE_SELL, currentBid, proposedSL, proposedTP, finalSL, finalTP);
      UpdatePositionOrders(POSITION_TYPE_SELL, finalSL, finalTP);
   }
}

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(magicNumber);
   atrHandle = iATR(_Symbol, _Period, InpATRPeriod);
   rsiHandle = iRSI(_Symbol, _Period, 14, PRICE_CLOSE);
   
   if(atrHandle == INVALID_HANDLE || rsiHandle == INVALID_HANDLE)
   {
      Print("🔴 [安防警告] 指标句柄初始化失败！");
      return(INIT_FAILED);
   }

   Print("🚀 [AI战术移动追踪马丁 v8.50] 移动止损利润锁死机制激活。顺利通关。");
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   IndicatorRelease(atrHandle);
   IndicatorRelease(rsiHandle);
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   int totalBuy = 0, totalSell = 0;
   double buyFirstPrice = 0, sellFirstPrice = 0;
   double buyLastPrice = 0, sellLastPrice = 0;
   double buyTotalLots = 0, sellTotalLots = 0;
   GetPositionStats(totalBuy, totalSell, buyFirstPrice, sellFirstPrice, buyLastPrice, sellLastPrice, buyTotalLots, sellTotalLots);

   double atrValues[];
   ArraySetAsSeries(atrValues, true);
   if(CopyBuffer(atrHandle, 0, 0, 1, atrValues) < 1) return; 
   double currentATR = atrValues[0];
   
   double dynamicDefSpacing = currentATR * InpSpacingATRMult;       
   double dynamicPyrSpacing = currentATR * InpPyramidSpacing;       

   // 开仓逻辑区
   if(totalBuy == 0 && totalSell == 0)
   {
      double rsiValues[];
      ArraySetAsSeries(rsiValues, true);
      if(CopyBuffer(rsiHandle, 0, 0, 1, rsiValues) < 1) return; 
      double rsi = rsiValues[0];

      MqlRates rates[];
      ArraySetAsSeries(rates, true);
      if(CopyRates(_Symbol, _Period, 1, 2, rates) < 2) return; 
      double close1 = rates[0].close; 
      double close2 = rates[1].close; 

      int aiSignal = 0;
      if(rsi > 50.0 && close1 > close2)      aiSignal = 1;  
      else if(rsi <= 50.0 && close1 < close2) aiSignal = -1; 

      double initialTPRange = currentATR * InpBaseExtTPMult;
      double initialSLRange = currentATR * InpMaxStopLossATR;

      if(aiSignal == 1) 
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         double proposedSL = ask - initialSLRange;
         double proposedTP = ask + initialTPRange;
         double finalSL = 0, finalTP = 0;
         GetValidStops(POSITION_TYPE_BUY, ask, proposedSL, proposedTP, finalSL, finalTP);
         trade.Buy(InpBaseLot, _Symbol, ask, finalSL, finalTP, "AI底仓_多");
      }
      else if(aiSignal == -1) 
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         double proposedSL = bid + initialSLRange;
         double proposedTP = bid - initialTPRange;
         double finalSL = 0, finalTP = 0;
         GetValidStops(POSITION_TYPE_SELL, bid, proposedSL, proposedTP, finalSL, finalTP);
         trade.Sell(InpBaseLot, _Symbol, bid, finalSL, finalTP, "AI底仓_空");
      }
   }
   // 双向补仓与加仓控制区
   else
   {
      if(totalBuy > 0 && totalBuy < InpMaxOrders)
      {
         double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         if(buyLastPrice - currentAsk >= dynamicDefSpacing)
         {
            double nextLot = NormalizeDouble(InpBaseLot * MathPow(InpLotMultiplier, totalBuy), 2);
            trade.Buy(nextLot, _Symbol, currentAsk, 0, 0, "AI防线_多补");
         }
         else if(InpUsePyramiding && (currentAsk - buyLastPrice >= dynamicPyrSpacing))
         {
            double nextLot = NormalizeDouble(InpBaseLot * InpPyramidLotMult, 2);
            if(nextLot < 0.01) nextLot = 0.01;
            trade.Buy(nextLot, _Symbol, currentAsk, 0, 0, "AI乘风_多加");
         }
      }
      
      if(totalSell > 0 && totalSell < InpMaxOrders)
      {
         double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(currentBid - sellLastPrice >= dynamicDefSpacing)
         {
            double nextLot = NormalizeDouble(InpBaseLot * MathPow(InpLotMultiplier, totalSell), 2);
            trade.Sell(nextLot, _Symbol, currentBid, 0, 0, "AI防线_空补");
         }
         else if(InpUsePyramiding && (sellLastPrice - currentBid >= dynamicPyrSpacing))
         {
            double nextLot = NormalizeDouble(InpBaseLot * InpPyramidLotMult, 2);
            if(nextLot < 0.01) nextLot = 0.01;
            trade.Sell(nextLot, _Symbol, currentBid, 0, 0, "AI乘风_空加");
         }
      }

      // 核心更新：实时计算移动止损
      AutoRecognizeGlobalTargets(currentATR, totalBuy, totalSell, buyFirstPrice, sellFirstPrice);
   }
}