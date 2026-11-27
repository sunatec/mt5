// ==================================================================
// 【功能说明】常驻管理 EA：只改单不开仓，补挂 SL/TP 并推进移动止损
//
// 核心逻辑：
//   1. OnInit/OnTick，每 tick 扫描当前品种 + InpMagicNum 的持仓(0=手动单)
//   2. 自动为无 SL/TP 的持仓补挂初始止损止盈
//   3. 盈利达 TrailingStop 门槛后按 Step 步长推进 SL
//
// 关键参数：InpMagicNum=0, InpTP_Points=9999, InpSL_Points=8000, InpTrailingStop=9000, InpTrailingStep=3900
// 注意事项：magic=0 时会接管该品种全部手动单；常驻 EA 需挂在目标图表上
// ==================================================================

//+------------------------------------------------------------------+
//|                                        Position_Manager_Tool.mq5 |
//|                                                              Fan |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "4.10"
#include <Trade/Trade.mqh>

// --- 1. 输入参数 (Input Parameters) ---
input int    InpMagicNum      = 0;      // 魔术编码 (0代表管理手动交易的订单)

// --- 盈亏设置 ---
input int    InpTP_Points     = 9999;      // 初始止盈 (点数, 0代表不设)
input int    InpSL_Points     = 8000;   // 初始止损 (点数, 0代表不设)

// --- 移动止损设置 ---
input int    InpTrailingStop  = 9000;   // 移动止损触发距离 (点数, 0代表不设)
input int    InpTrailingStep  = 3900;   // 移动步长 (每隔多少点修改一次)

// --- 全局变量 ---
CTrade trade;

//+------------------------------------------------------------------+
//| 初始化函数 (OnInit)                                              |
//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNum);

   Print("✅ 订单管理工具初始化成功！");
   Print("👉 正在监控品种: ", _Symbol, " | 魔术编码: ", InpMagicNum);
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| 核心循环函数 (OnTick)                                              |
//+------------------------------------------------------------------+
void OnTick()
{
   // 1. 自动为新订单设置初始止损和止盈
   ApplyInitial_SL_TP();

   // 2. 执行移动止损逻辑
   ApplyTrailingStop();
}

//+------------------------------------------------------------------+
//| 辅助函数: 自动挂上初始止损和止盈                                  |
//+------------------------------------------------------------------+
void ApplyInitial_SL_TP()
{
   if(InpSL_Points == 0 && InpTP_Points == 0) return;

   double point = _Point;
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket <= 0) continue;

      if(PositionGetString(POSITION_SYMBOL) == _Symbol && 
         PositionGetInteger(POSITION_MAGIC) == InpMagicNum)
      {
         double currentSL = PositionGetDouble(POSITION_SL);
         double currentTP = PositionGetDouble(POSITION_TP);
         double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
         long type = PositionGetInteger(POSITION_TYPE);

         bool modifyNeeded = false;
         double newSL = currentSL;
         double newTP = currentTP;

         if(type == POSITION_TYPE_BUY)
         {
            if(currentSL == 0 && InpSL_Points > 0)
            {
               newSL = NormalizeDouble(openPrice - InpSL_Points * point, digits);
               modifyNeeded = true;
            }
            if(currentTP == 0 && InpTP_Points > 0)
            {
               newTP = NormalizeDouble(openPrice + InpTP_Points * point, digits);
               modifyNeeded = true;
            }
         }
         else if(type == POSITION_TYPE_SELL)
         {
            if(currentSL == 0 && InpSL_Points > 0)
            {
               newSL = NormalizeDouble(openPrice + InpSL_Points * point, digits);
               modifyNeeded = true;
            }
            if(currentTP == 0 && InpTP_Points > 0)
            {
               newTP = NormalizeDouble(openPrice - InpTP_Points * point, digits);
               modifyNeeded = true;
            }
         }

         if(modifyNeeded)
         {
            if(trade.PositionModify(ticket, newSL, newTP))
            {
               Print("🔹 成功为订单 #", ticket, " 挂载初始设置 -> 止损: ", newSL, " 止盈: ", newTP);
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 移动止损逻辑                                            |
//+------------------------------------------------------------------+
void ApplyTrailingStop()
{
   if(InpTrailingStop == 0) return;

   double point = _Point;
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket <= 0) continue;

      if(PositionGetString(POSITION_SYMBOL) == _Symbol && 
         PositionGetInteger(POSITION_MAGIC) == InpMagicNum)
      {
         double currentSL = PositionGetDouble(POSITION_SL);
         double currentTP = PositionGetDouble(POSITION_TP);
         long type = PositionGetInteger(POSITION_TYPE);

         if(type == POSITION_TYPE_BUY)
         {
            double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
            double newSL = NormalizeDouble(bid - InpTrailingStop * point, digits);

            if((newSL > currentSL + InpTrailingStep * point) || (currentSL == 0))
            {
               if(trade.PositionModify(ticket, newSL, currentTP))
                  Print("🟢 多单 #", ticket, " 移动止损更新 -> ", newSL);
            }
         }
         else if(type == POSITION_TYPE_SELL)
         {
            double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            double newSL = NormalizeDouble(ask + InpTrailingStop * point, digits);

            if((newSL < currentSL - InpTrailingStep * point) || (currentSL == 0))
            {
               if(trade.PositionModify(ticket, newSL, currentTP))
                  Print("🔴 空单 #", ticket, " 移动止损更新 -> ", newSL);
            }
         }
      }
   }
}