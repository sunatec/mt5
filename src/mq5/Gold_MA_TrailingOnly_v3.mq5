// ==================================================================
// 【功能说明】MA 交叉开单 + 混合移动止损的管理型 EA，仍会自动开平仓
//
// 核心逻辑：
//   1. 新 K 线交叉：仅平/开 magic=888 的 EA 单，手动单不动
//   2. 每 tick 移损，盈利超 9400 点后按 1800 点步长推 SL
//   3. 可接管 magic=0 手动单仅做移损；SL 7000 点，不设 TP
//
// 关键参数：InpShortMA=15/InpLongMA=25, InpTrailingStop=9400/InpTrailingStep=1800, InpManageManual=true, InpMagicNum=888
// 注意事项：名为 TrailingOnly 但仍自动开平仓；无时段/点差过滤，点数值按 XAUUSD 设定
// ==================================================================

//+------------------------------------------------------------------+
//|                                        Gold_MA_TrailingOnly_v3.3 |
//|                                                   Copyright Fan  |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fan"
#property link      "https://www.mql5.com"
#property version   "3.30"
#property strict
#include <Trade/Trade.mqh>

// --- 1. 输入参数 (Input Parameters) ---
input double InpLots          = 0.02;   // 交易手数 (EA开单使用)
input int    InpShortMA       = 15;     // 短均线周期
input int    InpLongMA        = 25;     // 长均线周期
input int    InpMagicNum      = 888;    // EA魔术编码

// --- 接管设置 (关键修改) ---
input bool   InpManageManual  = true;   // 【开启】是否给手动单加移动止损 (不平仓，只移损)

// --- 盈亏设置 (针对 XAUUSD 3位小数) ---
input int    InpTP_Points     = 0;      // 固定止盈 (0=不设)
input int    InpSL_Points     = 7000;   // 初始止损 (7000点 = $7.0)

// --- 移动止损设置 ---
input int    InpTrailingStop  = 9400;   // 移损触发距离 (9400点 = $9.4)
input int    InpTrailingStep  = 1800;   // 移损步长 (1800点 = $1.8)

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

   // 创建均线句柄
   handleShortMA = iMA(_Symbol, PERIOD_CURRENT, InpShortMA, 0, MODE_SMA, PRICE_CLOSE);
   handleLongMA  = iMA(_Symbol, PERIOD_CURRENT, InpLongMA,  0, MODE_SMA, PRICE_CLOSE);

   if(handleShortMA == INVALID_HANDLE || handleLongMA == INVALID_HANDLE)
   {
      Print("❌ 均线句柄创建失败");
      return(INIT_FAILED);
   }

   Print("✅ EA 初始化成功 (只接管移损模式)");
   if(InpManageManual) Print("ℹ️ 提示: 手动单(Magic=0) 将被执行移动止损，但不会被EA信号平仓。");
   
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| 核心循环函数 (OnTick)                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   // ==========================================
   // 模块 1: 移动止损逻辑 (混合管理)
   // ==========================================
   // 这里会同时处理 EA单 和 手动单(如果开启)
   ApplyTrailingStop();

   // ==========================================
   // 模块 2: 信号逻辑 (仅在新K线开盘时执行)
   // ==========================================
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(lastBarTime == currentBarTime) return; 
   lastBarTime = currentBarTime;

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

   // --- 交易信号判断 (只针对 EA 自己的单子) ---

   // A. 金叉 (做多信号)
   if(short_now > long_now && short_prev <= long_prev)
   {
      // 1. 只平掉 EA 自己的空单 (手动单不受影响)
      CloseEAPositions(POSITION_TYPE_SELL); 

      // 2. 检查 EA 自己的空单是否平干净
      if(IsEAPositionExist(POSITION_TYPE_SELL)) return;
      
      // 3. EA 开多单
      double sl = (InpSL_Points == 0) ? 0 : ask - InpSL_Points * point;
      double tp = (InpTP_Points == 0) ? 0 : ask + InpTP_Points * point;
      trade.Buy(InpLots, _Symbol, ask, sl, tp, "MA Buy");
   }

   // B. 死叉 (做空信号)
   else if(short_now < long_now && short_prev >= long_prev)
   {
      // 1. 只平掉 EA 自己的多单 (手动单不受影响)
      CloseEAPositions(POSITION_TYPE_BUY); 

      // 2. 检查 EA 自己的多单是否平干净
      if(IsEAPositionExist(POSITION_TYPE_BUY)) return;
      
      // 3. EA 开空单
      double sl = (InpSL_Points == 0) ? 0 : bid + InpSL_Points * point;
      double tp = (InpTP_Points == 0) ? 0 : bid - InpTP_Points * point;
      trade.Sell(InpLots, _Symbol, bid, sl, tp, "MA Sell");
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 移动止损 (混合管理：手动单 + EA单)                        |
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

      string posSymbol = PositionGetString(POSITION_SYMBOL);
      long posMagic    = PositionGetInteger(POSITION_MAGIC);

      // --- 权限判断 ---
      // 1. 必须是当前品种
      // 2. 要么是 EA单(888)，要么是 手动单(0)且开关开启
      bool isTarget = (posSymbol == _Symbol) && 
                      (posMagic == InpMagicNum || (posMagic == 0 && InpManageManual));

      if(isTarget)
      {
         double currentSL = PositionGetDouble(POSITION_SL);
         double currentTP = PositionGetDouble(POSITION_TP);
         long type        = PositionGetInteger(POSITION_TYPE);
         double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);

         // --- 多单移损 ---
         if(type == POSITION_TYPE_BUY)
         {
            double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
            if(bid - openPrice > InpTrailingStop * point) // 盈利 > $9.4
            {
               double newSL = NormalizeDouble(bid - InpTrailingStop * point, digits);
               if(newSL > currentSL + InpTrailingStep * point)
               {
                  if(trade.PositionModify(ticket, newSL, currentTP))
                     Print("🟢 移损更新(Ticket:", ticket, " Magic:", posMagic, ") -> ", newSL);
               }
            }
         }
         // --- 空单移损 ---
         else if(type == POSITION_TYPE_SELL)
         {
            double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            if(openPrice - ask > InpTrailingStop * point) // 盈利 > $9.4
            {
               double newSL = NormalizeDouble(ask + InpTrailingStop * point, digits);
               if((newSL < currentSL - InpTrailingStep * point) || (currentSL == 0))
               {
                  if(trade.PositionModify(ticket, newSL, currentTP))
                     Print("🔴 移损更新(Ticket:", ticket, " Magic:", posMagic, ") -> ", newSL);
               }
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 仅平掉 EA 自己的单子 (严格过滤 Magic=888)                  |
//+------------------------------------------------------------------+
void CloseEAPositions(ENUM_POSITION_TYPE type)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      
      // 严格检查 Magic Number 必须等于 InpMagicNum (888)
      if(PositionGetString(POSITION_SYMBOL) == _Symbol && 
         PositionGetInteger(POSITION_MAGIC) == InpMagicNum &&
         PositionGetInteger(POSITION_TYPE) == type)
      {
         trade.PositionClose(ticket);
      }
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 仅检查 EA 自己的单子                                     |
//+------------------------------------------------------------------+
bool IsEAPositionExist(ENUM_POSITION_TYPE type)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      
      // 严格检查 Magic Number 必须等于 InpMagicNum (888)
      if(PositionGetString(POSITION_SYMBOL) == _Symbol && 
         PositionGetInteger(POSITION_MAGIC) == InpMagicNum &&
         PositionGetInteger(POSITION_TYPE) == type)
      {
         return true;
      }
   }
   return false;
}