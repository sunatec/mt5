//+------------------------------------------------------------------+
//|                                     AutoClose_TotalProfit_EA.mq5 |
//|                                  Copyright 2024, MetaQuotes Ltd. |
//+------------------------------------------------------------------+
#property copyright "Gemini AI"
#property version   "2.00"
#property strict

#include <Trade\Trade.mqh> // 引入交易库

//--- 输入参数 ---
input double TargetProfit = 50.0; // 目标盈利金额 (USD)
input bool   UseEquity    = false; // 是否使用净值止盈(false=用浮动盈亏, true=当净值>余额+50时)

CTrade trade; // 创建交易对象

//+------------------------------------------------------------------+
//| 初始化函数 (加载EA时运行一次)                                      |
//+------------------------------------------------------------------+
int OnInit()
{
   Print("自动止盈 EA 已启动。目标盈利: ", TargetProfit, " USD");
   trade.SetExpertMagicNumber(0); // 0 代表可以处理手工单
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| 去初始化函数 (移除EA时运行)                                        |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   Comment(""); // 清除图表上的文字
}

//+------------------------------------------------------------------+
//| 报价函数 (核心：市场价格每变动一次，这里就运行一次)                   |
//+------------------------------------------------------------------+
void OnTick()
{
   // 1. 如果当前没有持仓，什么都不做，直接返回（节省电脑资源）
   if(PositionsTotal() == 0) 
   {
      Comment("当前无持仓，等待开单...");
      return;
   }

   // 2. 获取当前账户的浮动盈亏
   // ACCOUNT_PROFIT = 也就是您MT5下方显示的那个浮动数字
   double currentFloatingProfit = AccountInfoDouble(ACCOUNT_PROFIT);
   
   // 3. 在图表左上角显示实时状态
   Comment("=== 全自动监控中 ===\n",
           "当前总浮动盈亏: ", DoubleToString(currentFloatingProfit, 2), " USD\n",
           "目标止盈金额: ", TargetProfit, " USD\n",
           "------------------");

   // 4. 判断是否达标
   if(currentFloatingProfit >= TargetProfit)
   {
      Print("【触发止盈】当前盈利 (", currentFloatingProfit, ") >= 目标 (", TargetProfit, ")，正在执行全平...");
      CloseAllPositions();
   }
}

//+------------------------------------------------------------------+
//| 平掉所有持仓的函数                                                 |
//+------------------------------------------------------------------+
void CloseAllPositions()
{
   // 从后往前遍历（这是编程惯例，防止平仓时序号错乱）
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i); // 获取订单号
      
      if(ticket > 0)
      {
         string symbol = PositionGetString(POSITION_SYMBOL); // 获取货币对名称
         
         // 尝试平仓
         if(trade.PositionClose(ticket))
         {
            Print("成功平仓订单 #", ticket, " : ", symbol);
         }
         else
         {
            Print("平仓失败 #", ticket, " 错误代码: ", trade.ResultRetcode());
         }
      }
   }
}