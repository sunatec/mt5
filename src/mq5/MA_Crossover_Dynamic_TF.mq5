// ==================================================================
// 【功能说明】连亏/连盈驱动 M1<->M5 图表周期切换的极简 MA 交叉 EA
//
// 核心逻辑：
//   1. SMA(5/10) 金叉/死叉，新 K 线确认并平反向仓
//   2. 固定 0.02 手、SL500 / TP1000 点
//   3. 连损 3 次切 M5、连盈 2 次切回 M1；仅改图表周期，MA 与 SL/TP 不变
//
// 关键参数：InpLots=0.02, InpShortMA=5/InpLongMA=10, InpLossLimit=3, InpWinLimit=2
// 注意事项：周期切换在回测中无效；注释称"有新结单才查"但实现为每 tick 全量扫历史
// ==================================================================

//+------------------------------------------------------------------+
//|                                     MA_Crossover_Dynamic_TF.mq5  |
//|                                                           Fitian |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fitian"
#property link      "https://www.mql5.com"
#property version   "1.20"
#property strict

#include <Trade/Trade.mqh>
#include <Trade/HistoryOrderInfo.mqh>

// --- 输入参数 ---
input double InpLots           = 0.02;   // 交易手数
input int    InpShortMA        = 5;      // 短线均线周期
input int    InpLongMA         = 10;     // 长线均线周期
input int    InpTP_Points      = 1000;   // 止盈点数
input int    InpSL_Points      = 500;    // 止损点数
input int    InpMagicNum       = 888168; // 魔术编码

// --- 新增切换逻辑参数 ---
input bool   InpUseTFSwitch    = true;   // 是否开启周期切换开关
input int    InpLossLimit      = 3;      // 连续亏损N次 -> 切换到M5
input int    InpWinLimit       = 2;      // 连续盈利N次 -> 切回M1

// --- 全局变量 ---
CTrade trade;
int    handleShortMA;
int    handleLongMA;
datetime lastBarTime = 0;

//+------------------------------------------------------------------+
//| 初始化函数                                                        |
//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNum);
   InitHandles();
   return(INIT_SUCCEEDED);
}

// 提取句柄初始化逻辑，方便切换周期后重新加载
void InitHandles()
{
   handleShortMA = iMA(_Symbol, PERIOD_CURRENT, InpShortMA, 0, MODE_SMA, PRICE_CLOSE);
   handleLongMA  = iMA(_Symbol, PERIOD_CURRENT, InpLongMA, 0, MODE_SMA, PRICE_CLOSE);
}

//+------------------------------------------------------------------+
//| 帧循环函数                                                        |
//+------------------------------------------------------------------+
void OnTick()
{
   // 1. 周期切换检测 (仅在有新结单时检查)
   if(InpUseTFSwitch) 
   {
      CheckAndSwitchPeriod();
   }

   // 2. 新K线检测
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(lastBarTime == currentBarTime) return; 

   // 3. 数据准备
   double maShort[], maLong[];
   ArraySetAsSeries(maShort, true);
   ArraySetAsSeries(maLong, true);

   if(CopyBuffer(handleShortMA, 0, 1, 2, maShort) < 2 || 
      CopyBuffer(handleLongMA, 0, 1, 2, maLong) < 2) return; 

   lastBarTime = currentBarTime;

   double short_now = maShort[0], short_prev = maShort[1];
   double long_now  = maLong[0],  long_prev  = maLong[1];
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   // 4. 交易逻辑
   if(short_now > long_now && short_prev <= long_prev) // 金叉
   {
      ClosePositions(POSITION_TYPE_SELL);
      double sl = (InpSL_Points == 0) ? 0 : NormalizeDouble(ask - InpSL_Points * _Point, _Digits);
      double tp = (InpTP_Points == 0) ? 0 : NormalizeDouble(ask + InpTP_Points * _Point, _Digits);
      trade.Buy(InpLots, _Symbol, ask, sl, tp, "MA Gold Cross");
   }
   else if(short_now < long_now && short_prev >= long_prev) // 死叉
   {
      ClosePositions(POSITION_TYPE_BUY);
      double sl = (InpSL_Points == 0) ? 0 : NormalizeDouble(bid + InpSL_Points * _Point, _Digits);
      double tp = (InpTP_Points == 0) ? 0 : NormalizeDouble(bid - InpTP_Points * _Point, _Digits);
      trade.Sell(InpLots, _Symbol, bid, sl, tp, "MA Death Cross");
   }
}

//+------------------------------------------------------------------+
//| 检查并切换图表周期                                                 |
//+------------------------------------------------------------------+
void CheckAndSwitchPeriod()
{
   int consecutiveWins = 0;
   int consecutiveLosses = 0;
   
   // 获取历史记录
   HistorySelect(0, TimeCurrent());
   int total = HistoryDealsTotal();
   int count = 0;

   // 从最近的成交往回数
   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(ticket, DEAL_MAGIC) != InpMagicNum) continue;
      if(HistoryDealGetInteger(ticket, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue; // 只看平仓单

      double profit = HistoryDealGetDouble(ticket, DEAL_PROFIT);
      
      if(profit > 0) {
         if(consecutiveLosses > 0) break; // 连损中断
         consecutiveWins++;
      } else if(profit < 0) {
         if(consecutiveWins > 0) break; // 连盈中断
         consecutiveLosses++;
      }
      
      count++;
      if(count > 20) break; // 最多回溯20单
   }

   ENUM_TIMEFRAMES currentTF = (ENUM_TIMEFRAMES)ChartGetInteger(0, CHART_PERIOD);

   // 逻辑：连损 N 次 -> 切换到 M5
   if(consecutiveLosses >= InpLossLimit && currentTF != PERIOD_M5)
   {
      PrintFormat("检测到连损%d次，切换到M5周期", consecutiveLosses);
      ChartSetSymbolPeriod(0, _Symbol, PERIOD_M5);
      InitHandles(); // 重新加载指标句柄
   }
   // 逻辑：连盈 N 次 -> 切回 M1
   else if(consecutiveWins >= InpWinLimit && currentTF != PERIOD_M1)
   {
      PrintFormat("检测到连盈%d次，切换回M1周期", consecutiveWins);
      ChartSetSymbolPeriod(0, _Symbol, PERIOD_M1);
      InitHandles();
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 平仓                                                    |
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