// ==================================================================
// 【功能说明】策略 EA：SMA 金叉/死叉自主开平仓 + 移动止损，并非纯工具
//
// 核心逻辑：
//   1. 新 K 线检测 SMA15/25 金叉做多、死叉做空，仅管 magic=888
//   2. 每 tick 按 9000 点门槛推进移动止损
//   3. TP=0，仅靠移动止损离场
//
// 关键参数：InpLots=0.02, InpShortMA=15, InpLongMA=25, InpMagicNum=888
// 注意事项：名字像移动止损工具，实际会自主开平仓，勿当工具挂；信号依赖新 K 线
// ==================================================================

//+------------------------------------------------------------------+
//|                                       MA_Crossover_System_V2.mq5 |
//|                                                              Fan |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "3.00"
#include <Trade/Trade.mqh>

// --- 1. 输入参数 (Input Parameters) ---
input double InpLots          = 0.02;   // 交易手数
input int    InpShortMA       = 15;     // 短均线周期 (如5)
input int    InpLongMA        = 25;    // 长均线周期 (如10)
input int    InpMagicNum      = 888;   // 魔术编码 (Magic Number)

// --- 盈亏设置 ---
// 建议：如果开启了移动止损，可以将固定止盈(TP)设得非常大(如5000)或者0，让利润奔跑
input int    InpTP_Points     = 0;     // 固定止盈 (点数, 0代表不设)
input int    InpSL_Points     = 8000;   // 初始止损 (点数, 500点=$5)

// --- 移动止损设置 (新增) ---
input int    InpTrailingStop  = 9000;   // 移动止损触发距离 (点数, 500点=$5)
input int    InpTrailingStep  = 3900;    // 移动步长 (每隔多少点修改一次, 节省资源)

// --- 全局变量 ---
CTrade trade;
int    handleShortMA;
int    handleLongMA;
datetime lastBarTime = 0;

//+------------------------------------------------------------------+
//| 初始化函数 (OnInit)                                               |
//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNum);

   // 创建均线句柄 (跟随当前图表周期)
   handleShortMA = iMA(_Symbol, PERIOD_CURRENT, InpShortMA, 0, MODE_SMA, PRICE_CLOSE);
   handleLongMA  = iMA(_Symbol, PERIOD_CURRENT, InpLongMA,  0, MODE_SMA, PRICE_CLOSE);

   if(handleShortMA == INVALID_HANDLE || handleLongMA == INVALID_HANDLE)
   {
      Print("❌ 均线句柄创建失败");
      return(INIT_FAILED);
   }

   Print("✅ EA 初始化成功. 移动止损已开启: ", InpTrailingStop, " 点");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| 核心循环函数 (OnTick)                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   // ==========================================
   // 模块 1: 移动止损逻辑 (每一帧都要检查！)
   // ==========================================
   ApplyTrailingStop();

   // ==========================================
   // 模块 2: 开单逻辑 (只在新K线出现时检查 1 次)
   // ==========================================
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(lastBarTime == currentBarTime) return; // 如果还是当前K线，不执行开单逻辑
   lastBarTime = currentBarTime;             // 更新时间

   // --- 获取均线数据 ---
   double maShort[], maLong[];
   ArraySetAsSeries(maShort, true);
   ArraySetAsSeries(maLong, true);

   if(CopyBuffer(handleShortMA, 0, 1, 2, maShort) <= 0) return;
   if(CopyBuffer(handleLongMA,  0, 1, 2, maLong)  <= 0) return;

   double short_now  = maShort[0];
   double short_prev = maShort[1];
   double long_now   = maLong[0];
   double long_prev  = maLong[1];

   // --- 准备价格 ---
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double point = _Point;

   // --- 交易信号判断 ---
   
   // A. 金叉 (做多)
   if(short_now > long_now && short_prev <= long_prev)
   {
      Print("📈 金叉信号! 平空做多...");
      ClosePositions(POSITION_TYPE_SELL); // 平空
      
      // 计算止盈止损价格
      double sl = (InpSL_Points == 0) ? 0 : ask - InpSL_Points * point;
      double tp = (InpTP_Points == 0) ? 0 : ask + InpTP_Points * point;
      
      trade.Buy(InpLots, _Symbol, ask, sl, tp, "MA Buy");
   }
   // B. 死叉 (做空)
   else if(short_now < long_now && short_prev >= long_prev)
   {
      Print("📉 死叉信号! 平多做空...");
      ClosePositions(POSITION_TYPE_BUY); // 平多
      
      double sl = (InpSL_Points == 0) ? 0 : bid + InpSL_Points * point;
      double tp = (InpTP_Points == 0) ? 0 : bid - InpTP_Points * point;
      
      trade.Sell(InpLots, _Symbol, bid, sl, tp, "MA Sell");
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 移动止损逻辑                                            |
//+------------------------------------------------------------------+
void ApplyTrailingStop()
{
   if(InpTrailingStop == 0) return; // 如果设为0则不执行

   double point = _Point;
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);

   // 倒序遍历所有持仓
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket <= 0) continue;

      // 必须是当前品种 + 当前EA下的单子
      if(PositionGetString(POSITION_SYMBOL) == _Symbol && 
         PositionGetInteger(POSITION_MAGIC) == InpMagicNum)
      {
         double currentSL = PositionGetDouble(POSITION_SL);
         double currentTP = PositionGetDouble(POSITION_TP);
         long type = PositionGetInteger(POSITION_TYPE);

         // --- 处理多单 (Buy) ---
         if(type == POSITION_TYPE_BUY)
         {
            double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
            // 目标止损位 = 当前价格 - 移动距离
            double newSL = NormalizeDouble(bid - InpTrailingStop * point, digits);

            // 只有当 新止损 > (旧止损 + 步长) 时才修改，防止频繁修改报错
            if(newSL > currentSL + InpTrailingStep * point)
            {
               if(trade.PositionModify(ticket, newSL, currentTP))
                  Print("🟢 多单移动止损更新 -> ", newSL);
            }
         }
         // --- 处理空单 (Sell) ---
         else if(type == POSITION_TYPE_SELL)
         {
            double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            // 目标止损位 = 当前价格 + 移动距离
            double newSL = NormalizeDouble(ask + InpTrailingStop * point, digits);

            // 只有当 新止损 < (旧止损 - 步长) 或者 旧止损还是0时 才修改
            if((newSL < currentSL - InpTrailingStep * point) || (currentSL == 0))
            {
               if(trade.PositionModify(ticket, newSL, currentTP))
                  Print("🔴 空单移动止损更新 -> ", newSL);
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 平掉指定方向仓位                                         |
//+------------------------------------------------------------------+
void ClosePositions(ENUM_POSITION_TYPE type)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionGetString(POSITION_SYMBOL) == _Symbol && 
         PositionGetInteger(POSITION_MAGIC) == InpMagicNum &&
         PositionGetInteger(POSITION_TYPE) == type)
      {
         trade.PositionClose(ticket);
      }
   }
}
//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
