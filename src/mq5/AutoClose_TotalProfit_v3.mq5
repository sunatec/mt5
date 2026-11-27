// ==================================================================
// 【功能说明】账户总浮盈达标止盈 EA，v3.00，支持按品种/贵金属限定范围
//
// 核心逻辑：
//   1. 三种模式优先级：OnlyMetals > FilterBySymbol > 全账户
//   2. 全账户模式取 ACCOUNT_PROFIT；过滤模式逐单累加 POSITION_PROFIT + POSITION_SWAP
//   3. IsMetal() 转大写后子串匹配 XAU/XAG/GOLD/SILVER 判定贵金属
//   4. 统计与平仓共用同一套过滤条件，达标后倒序平掉范围内持仓
//
// 关键参数：TargetProfit=50.0, OnlyMetals=false, FilterBySymbol=false
// 注意事项：两种盈亏口径不一致(账户级含佣金 / 逐单不含佣金)；无 magic 过滤；平仓失败后浮盈回落会留残仓；仍靠 OnTick 驱动
// ==================================================================

//+------------------------------------------------------------------+
//|                                     AutoClose_TotalProfit_v3.mq5 |
//|                                Copyright 2024, MetaQuotes Ltd.   |
//+------------------------------------------------------------------+
#property copyright "Gemini AI"
#property version   "3.00"
#property strict

#include <Trade\Trade.mqh>

//--- 输入参数 ---
input double TargetProfit   = 50.0;  // 目标盈利金额 (USD)
input bool   OnlyMetals     = false; // 【新功能】仅监控黄金(XAU)和白银(XAG)
input bool   FilterBySymbol = false; // 止盈范围: false=全账户, true=仅当前图表 (若开启贵金属模式，此项无效)

CTrade trade; 

//+------------------------------------------------------------------+
//| 辅助函数：判断是否为贵金属
//+------------------------------------------------------------------+
bool IsMetal(string symbol)
{
   // 将品种名转为大写，防止大小写差异 (例如 Gold vs GOLD)
   string upperSym = symbol;
   if(!StringToUpper(upperSym)) upperSym = symbol;
   
   // 检查是否包含 XAU, XAG, GOLD, SILVER 关键字
   if(StringFind(upperSym, "XAU") != -1) return true;
   if(StringFind(upperSym, "XAG") != -1) return true;
   if(StringFind(upperSym, "GOLD") != -1) return true; 
   if(StringFind(upperSym, "SILVER") != -1) return true;
   
   return false;
}

//+------------------------------------------------------------------+
//| 初始化函数
//+------------------------------------------------------------------+
int OnInit()
{
   string modeStr = "全账户所有品种";
   if(OnlyMetals)     modeStr = "仅贵金属 (XAU/XAG)";
   else if(FilterBySymbol) modeStr = "仅当前品种 [" + _Symbol + "]";
   
   Print("自动止盈 EA 已启动 (v3.0)。");
   Print("目标: ", TargetProfit, " USD | 模式: ", modeStr);
   
   trade.SetExpertMagicNumber(0); 
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| 去初始化函数
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   Comment(""); 
}

//+------------------------------------------------------------------+
//| 核心逻辑
//+------------------------------------------------------------------+
void OnTick()
{
   // 1. 获取盈利
   double currentProfit = CalculateCurrentProfit();
   
   // 2. 构建显示信息
   string modeText = "全账户总盈亏";
   string statusText = "平所有品种";
   
   if(OnlyMetals)
   {
      modeText = "贵金属(XAU/XAG)总盈亏";
      statusText = "只平 XAU/XAG";
   }
   else if(FilterBySymbol)
   {
      modeText = "当前品种 [" + _Symbol + "] 盈亏";
      statusText = "只平当前品种";
   }

   // 如果没持仓，简单显示
   if(PositionsTotal() == 0)
   {
      Comment("等待持仓中...\n模式: ", statusText);
      return;
   }

   // 3. 面板显示
   Comment("=== 自动止盈监控中 (v3.0) ===\n",
           "模式: ", statusText, "\n",
           modeText, ": ", DoubleToString(currentProfit, 2), " USD\n",
           "目标止盈金额: ", TargetProfit, " USD\n",
           "------------------");

   // 4. 判断并执行
   if(currentProfit >= TargetProfit)
   {
      Print("【触发止盈】当前盈利 (", currentProfit, ") >= 目标 (", TargetProfit, ")，执行平仓...");
      CloseTargetPositions();
   }
}

//+------------------------------------------------------------------+
//| 计算盈亏
//+------------------------------------------------------------------+
double CalculateCurrentProfit()
{
   // 模式A: 纯全账户监控 (且未开启贵金属过滤)
   if(!OnlyMetals && !FilterBySymbol) 
   {
      return AccountInfoDouble(ACCOUNT_PROFIT);
   }
   
   // 模式B & C: 需要遍历过滤 (贵金属模式 OR 单品种模式)
   double sumProfit = 0.0;
   
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket > 0)
      {
         string symbol = PositionGetString(POSITION_SYMBOL);
         bool shouldCount = false;
         
         if(OnlyMetals)
         {
            // 贵金属模式：只算 XAU/XAG
            if(IsMetal(symbol)) shouldCount = true;
         }
         else if(FilterBySymbol)
         {
            // 单品种模式：只算当前图表品种
            if(symbol == _Symbol) shouldCount = true;
         }
         
         if(shouldCount)
         {
            sumProfit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP); 
         }
      }
   }
   return sumProfit;
}

//+------------------------------------------------------------------+
//| 执行平仓
//+------------------------------------------------------------------+
void CloseTargetPositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i); 
      
      if(ticket > 0)
      {
         string symbol = PositionGetString(POSITION_SYMBOL); 
         bool shouldClose = false;
         
         // --- 判断逻辑 ---
         if(OnlyMetals)
         {
            // 开启贵金属模式：非金属跳过，是金属则平仓
            if(IsMetal(symbol)) shouldClose = true;
         }
         else if(FilterBySymbol)
         {
            // 开启单品种模式：非当前品种跳过
            if(symbol == _Symbol) shouldClose = true;
         }
         else
         {
            // 全账户模式：全部平仓
            shouldClose = true;
         }
         
         // --- 执行 ---
         if(shouldClose)
         {
            if(trade.PositionClose(ticket))
               Print("成功平仓: ", symbol, " 单号: ", ticket);
            else
               Print("平仓失败: ", symbol, " 错误: ", trade.ResultRetcode());
         }
      }
   }
}