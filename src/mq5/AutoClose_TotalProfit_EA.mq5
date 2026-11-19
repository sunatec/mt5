// ==================================================================
// 【功能说明】账户总浮盈达标(默认 50)就一键全平的守护 EA，v2.00
//
// 核心逻辑：
//   1. OnTick 检查持仓，空仓则 Comment 提示后返回
//   2. AccountInfoDouble(ACCOUNT_PROFIT) 取全账户浮动盈亏
//   3. 浮盈 >= TargetProfit 时倒序遍历全账户持仓，按 ticket 逐个平仓
//   4. 成功/失败均打印日志，失败仅打印 retcode
//
// 关键参数：TargetProfit=50.0, UseEquity=false
// 注意事项：UseEquity 为声明后从未使用的死参数；无 symbol/magic 过滤会误伤其它 EA；平仓失败留残仓，未设滑点偏差
// ==================================================================

//+------------------------------------------------------------------+
//|                                     AutoMonitor_LockProfit.mq5   |
//|                                  Copyright 2026, Gemini Assistant|
//|                                             For MT5 Development  |
//+------------------------------------------------------------------+
#property copyright "Gemini"
#property link      ""
#property version   "1.00"
#property strict

// 声明这是一个 EA
#include <Trade\Trade.mqh>

//--- 输入参数
input int InpTriggerPoints = 10000; // 触发监控的盈利点数 (例如: 10000)
input int InpLockPoints    = 1000;  // 触发后，锁定的利润点数 (例如: 1000)
input bool InpOnlyCurrentSymbol = false; // 是否只监控当前图表品种

CTrade trade;

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   // 初始化成功
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   // 移除时执行清理（如果需要）
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//| 核心：OnTick 会随着价格每一次跳动自动执行                              |
//+------------------------------------------------------------------+
void OnTick()
{
   int total = PositionsTotal();
   
   // 遍历所有持仓
   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket <= 0) continue;

      string symbol = PositionGetString(POSITION_SYMBOL);

      // 如果开启了"只监控当前品种"
      if(InpOnlyCurrentSymbol && symbol != _Symbol) continue;

      // 获取最新持仓数据
      if(!PositionSelectByTicket(ticket)) continue;

      long type = PositionGetInteger(POSITION_TYPE);
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
      int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      
      // 获取当前报价
      double currentBid = SymbolInfoDouble(symbol, SYMBOL_BID);
      double currentAsk = SymbolInfoDouble(symbol, SYMBOL_ASK);
      
      // 计算距离
      double triggerDist = InpTriggerPoints * point; 
      double lockDist    = InpLockPoints * point;   
      
      double targetSL = 0.0;
      bool needModify = false;

      //--- 处理多单 (BUY) ---
      if(type == POSITION_TYPE_BUY)
      {
         // 1. 监控条件：盈利是否 > 10000点
         if(currentBid > (openPrice + triggerDist))
         {
             targetSL = openPrice + lockDist; 
             targetSL = NormalizeDouble(targetSL, digits);
             
             // 2. 过滤条件：防止重复修改
             // 只有当 当前没有止损 或者 当前止损 < 目标止损 时才修改
             if(currentSL == 0 || currentSL < targetSL - point/10)
             {
                 needModify = true;
             }
         }
      }
      //--- 处理空单 (SELL) ---
      else if(type == POSITION_TYPE_SELL)
      {
         // 1. 监控条件：盈利是否 > 10000点
         if(currentAsk < (openPrice - triggerDist))
         {
             targetSL = openPrice - lockDist; 
             targetSL = NormalizeDouble(targetSL, digits);
             
             // 2. 过滤条件
             // 只有当 当前没有止损 或者 当前止损 > 目标止损 时才修改
             if(currentSL == 0 || currentSL > targetSL + point/10)
             {
                 needModify = true;
             }
         }
      }

      //--- 执行修改 ---
      if(needModify)
      {
         double currentTP = PositionGetDouble(POSITION_TP);
         
         if(trade.PositionModify(ticket, targetSL, currentTP))
         {
            Print("【自动监控】成功修改持仓 #", ticket, " ", symbol, 
                  " | 盈利已超过 ", InpTriggerPoints, "点",
                  " | 已自动锁定利润 ", InpLockPoints, "点");
         }
         else
         {
            // 如果出错，打印日志，但不要频繁重试，OnTick会自动在下一次价格跳动时重试
            Print("修改失败 #", ticket, " 错误码: ", trade.ResultRetcode());
         }
      }
   }
}