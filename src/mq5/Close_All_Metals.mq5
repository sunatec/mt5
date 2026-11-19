// ==================================================================
// 【功能说明】一次性脚本(OnStart)：批量平掉全账户所有黄金/白银持仓
//
// 核心逻辑：
//   1. OnStart 一次性执行，无 OnInit/OnTick，弹框确认后运行
//   2. 倒序遍历全账户持仓，按 XAU/XAG/GOLD/SILVER 关键词判贵金属
//   3. 命中即 PositionClose，无 magic / symbol 过滤
//
// 关键参数：ConfirmClose=true
// 注意事项：一次性执行且平仓不可撤销；子串匹配可能误伤名称含 GOLD/SILVER 的非贵金属品种
// ==================================================================


//+------------------------------------------------------------------+
//|                                             Close_All_Metals.mq5 |
//|                                    Copyright 2024, MetaQuotes Ltd|
//+------------------------------------------------------------------+
#property copyright "Gemini AI"
#property version   "1.00"
#property description "一键平仓所有黄金(XAU)和白银(XAG)持仓"
#property script_show_inputs // 显示输入窗口(可选，为了安全确认)

#include <Trade\Trade.mqh>

//--- 输入参数 ---
input bool ConfirmClose = true; // 确认是否执行? (true=弹出确认框, false=直接平仓)

CTrade trade;

//+------------------------------------------------------------------+
//| 脚本程序起始函数
//+------------------------------------------------------------------+
void OnStart()
{
   // 1. 安全确认
   if(ConfirmClose)
   {
      int ret = MessageBox("确定要平掉所有 黄金(XAU) 和 白银(XAG) 的持仓吗？\n\n此操作不可撤销。", 
                           "紧急平仓确认", MB_YESNO|MB_ICONWARNING);
      if(ret == IDNO) 
      {
         Print("用户取消了平仓操作。");
         return;
      }
   }

   Print("=== 开始执行贵金属清仓脚本 ===");
   
   int total = PositionsTotal();
   int count = 0;
   
   // 2. 倒序遍历所有持仓 (防止平仓后索引变化)
   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      
      if(ticket > 0)
      {
         string symbol = PositionGetString(POSITION_SYMBOL);
         
         // 3. 检查是否为贵金属
         if(IsMetal(symbol))
         {
            Print("正在平仓: ", symbol, " 单号: ", ticket, "...");
            
            // 执行平仓
            if(trade.PositionClose(ticket))
            {
               Print("✅ 成功平仓: ", symbol);
               count++;
            }
            else
            {
               Print("❌ 平仓失败: ", symbol, " 错误代码: ", trade.ResultRetcode());
            }
         }
      }
   }
   
   Print("=== 脚本执行完毕。共平仓 ", count, " 单。 ===");
}

//+------------------------------------------------------------------+
//| 辅助函数：判断是否为贵金属
//+------------------------------------------------------------------+
bool IsMetal(string symbol)
{
   string upperSym = symbol;
   if(!StringToUpper(upperSym)) upperSym = symbol; // 转大写
   
   // 只要包含这些关键词就认为是贵金属
   if(StringFind(upperSym, "XAU") != -1) return true;
   if(StringFind(upperSym, "XAG") != -1) return true;
   if(StringFind(upperSym, "GOLD") != -1) return true;
   if(StringFind(upperSym, "SILVER") != -1) return true;
   
   return false;
}