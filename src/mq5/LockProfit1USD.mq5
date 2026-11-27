// ==================================================================
// 【功能说明】一次性脚本：把持仓止损移到锁定约 1 美元盈利的位置
//
// 核心逻辑：
//   1. OnStart 一次性执行，倒序遍历持仓
//   2. 按 tickValue / tickSize 反推锁定 1 美元所需的价格偏移
//   3. 多单 SL=开仓价+偏移，空单反之；仅在新 SL 更有利且满足最小止损距离时修改
//
// 关键参数：InpLockProfitUSD=1.0, InpOnlyCurrentSymbol=true
// 注意事项：默认无 magic 过滤；依赖 tickValue，取不到则跳过该单；需手动运行生效
// ==================================================================

//+------------------------------------------------------------------+
//|                                               LockProfit1USD.mq5 |
//|                                  Copyright 2026, Gemini Assistant|
//|                                          For MT5 Development     |
//+------------------------------------------------------------------+
#property copyright "Gemini"
#property version   "1.10"
#property script_show_inputs

#include <Trade\Trade.mqh>

//--- 输入参数
input double InpLockProfitUSD = 1.0;     // 锁定盈利的金额 (美元)
input bool   InpOnlyCurrentSymbol = true; // 是否只处理当前图表货币对

CTrade trade;

//+------------------------------------------------------------------+
//| Script program start function                                    |
//+------------------------------------------------------------------+
void OnStart()
{
   int total = PositionsTotal();
   
   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket <= 0) continue;

      string symbol = PositionGetString(POSITION_SYMBOL);
      if(InpOnlyCurrentSymbol && symbol != _Symbol) continue;

      if(!PositionSelectByTicket(ticket)) continue;

      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double openPrice  = PositionGetDouble(POSITION_PRICE_OPEN);
      double volume     = PositionGetDouble(POSITION_VOLUME);
      double currentSL  = PositionGetDouble(POSITION_SL);
      double point      = SymbolInfoDouble(symbol, SYMBOL_POINT);
      int    digits     = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      
      // 1. 计算要锁定 1 美元，价格需要偏离开仓价多少 (Price Offset)
      // 计算公式推导: Profit = (PriceDiff / Point) * TickValue * Volume
      // 所以: PriceDiff = (TargetProfit * Point) / (TickValue * Volume)
      
      double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
      double tickSize  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      
      if(tickValue <= 0) {
         Print("无法获取品种 ", symbol, " 的跳动价值");
         continue;
      }

      // 计算 1 美元对应的价格波动距离
      double priceOffset = (InpLockProfitUSD * tickSize) / (volume * tickValue);
      
      double targetSL = 0.0;
      bool needModify = false;

      // 获取当前市场价格和最小止损距离
      double currentBid = SymbolInfoDouble(symbol, SYMBOL_BID);
      double currentAsk = SymbolInfoDouble(symbol, SYMBOL_ASK);
      double stopLevel  = SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;

      //--- 处理多单 (BUY) ---
      if(type == POSITION_TYPE_BUY)
      {
         targetSL = openPrice + priceOffset;
         targetSL = NormalizeDouble(targetSL, digits);

         // 只有当当前价格高于 (目标止损 + 平台最小限制) 时才能设置
         if(currentBid > (targetSL + stopLevel))
         {
            // 只在当前没有止损，或者新止损更高时修改
            if(currentSL == 0 || (targetSL > currentSL + point/10))
               needModify = true;
         }
      }
      //--- 处理空单 (SELL) ---
      else if(type == POSITION_TYPE_SELL)
      {
         targetSL = openPrice - priceOffset;
         targetSL = NormalizeDouble(targetSL, digits);

         // 只有当当前价格低于 (目标止损 - 平台最小限制) 时才能设置
         if(currentAsk < (targetSL - stopLevel))
         {
            // 只在当前没有止损，或者新止损更低时修改
            if(currentSL == 0 || (targetSL < currentSL - point/10))
               needModify = true;
         }
      }

      //--- 执行修改 ---
      if(needModify)
      {
         double currentTP = PositionGetDouble(POSITION_TP);
         if(trade.PositionModify(ticket, targetSL, currentTP))
            Print("持仓 #", ticket, " 已锁定盈利约 $", InpLockProfitUSD, " (SL: ", targetSL, ")");
         else
            Print("修改 #", ticket, " 失败: ", trade.ResultRetcodeDescription());
      }
   }
}