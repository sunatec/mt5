// ==================================================================
// 【功能说明】带窄幅震荡锁定保护的固定手数 MA 交叉 EA
//
// 核心逻辑：
//   1. SMA(5/10) 金叉/死叉，固定 0.02 手、SL500/TP1000 点
//   2. 30 分钟 >=3 笔且首尾价差 <=200 点判为窄幅震荡
//   3. 触发即清仓并锁高低轨，突破 +100 点后恢复交易
//   4. 连损 3 次切 M5、连盈 2 次回 M1
//
// 关键参数：InpLots=0.02, InpCheckMinutes=30, InpRangePoints=200, InpBreakOutPoints=100
// 注意事项：锁定期完全停止交易，恢复依赖突破；无移动止损/时段过滤/单仓限制
// ==================================================================

//+------------------------------------------------------------------+
//|                                     MA_Crossover_Smart_Guard.mq5 |
//|                                                           Fitian |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fitian"
#property link      "https://www.mql5.com"
#property version   "1.30"
#property strict

#include <Trade/Trade.mqh>

// --- 输入参数 ---
input double InpLots           = 0.02;   
input int    InpShortMA        = 5;      
input int    InpLongMA         = 10;     
input int    InpTP_Points      = 1000;   
input int    InpSL_Points      = 500;    
input int    InpMagicNum       = 888168; 

// --- 周期切换参数 ---
input bool   InpUseTFSwitch    = true;   
input int    InpLossLimit      = 3;      // 连损N次切换周期
input int    InpWinLimit       = 2;      // 连盈N次切回

// --- 窄幅震荡保护参数 (新增) ---
input bool   InpUseHFTGuard    = true;   // 是否开启频繁交易保护
input int    InpCheckMinutes   = 30;     // 检查过去N分钟内
input int    InpTradeCount     = 3;      // 交易次数达到N次
input int    InpRangePoints    = 200;    // 且波动在N点以内
input int    InpBreakOutPoints = 100;    // 突破区间N点后恢复

// --- 全局变量 ---
CTrade trade;
int    handleShortMA, handleLongMA;
datetime lastBarTime = 0;
bool   isSuspended = false;       // 是否处于暂停交易状态
double upperLine = 0, lowerLine = 0; // 震荡区间高低线

//+------------------------------------------------------------------+
//| 初始化                                                            |
//+------------------------------------------------------------------+
int OnInit() {
   trade.SetExpertMagicNumber(InpMagicNum);
   InitHandles();
   return(INIT_SUCCEEDED);
}

void InitHandles() {
   handleShortMA = iMA(_Symbol, PERIOD_CURRENT, InpShortMA, 0, MODE_SMA, PRICE_CLOSE);
   handleLongMA  = iMA(_Symbol, PERIOD_CURRENT, InpLongMA, 0, MODE_SMA, PRICE_CLOSE);
}

//+------------------------------------------------------------------+
//| 主循环                                                            |
//+------------------------------------------------------------------+
void OnTick() {
   // 1. 周期切换逻辑
   if(InpUseTFSwitch) CheckAndSwitchPeriod();

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   // 2. 震荡锁定检测：如果是暂停状态，检查是否突破
   if(isSuspended) {
      if(ask > upperLine + InpBreakOutPoints * _Point || bid < lowerLine - InpBreakOutPoints * _Point) {
         isSuspended = false;
         Print(">>> 价格已突破震荡区间，恢复策略执行。");
      } else {
         return; // 继续锁定，不执行下方逻辑
      }
   }

   // 3. 频繁交易保护检测
   if(InpUseHFTGuard && !isSuspended) {
      if(CheckHFTCondition()) {
         isSuspended = true;
         // 记录当前震荡区间 (取过去N分钟的高低点)
         int bars = iBarShift(_Symbol, PERIOD_CURRENT, TimeCurrent() - InpCheckMinutes * 60);
         upperLine = iHigh(_Symbol, PERIOD_CURRENT, iHighest(_Symbol, PERIOD_CURRENT, MODE_HIGH, bars, 0));
         lowerLine = iLow(_Symbol, PERIOD_CURRENT, iLowest(_Symbol, PERIOD_CURRENT, MODE_LOW, bars, 0));
         
         CloseAllPositions(); // 自动平仓
         PrintFormat(">>> 触发保护：过去%d分钟交易过密且波动小。锁定区间: %.2f - %.2f", InpCheckMinutes, lowerLine, upperLine);
         return;
      }
   }

   // 4. 新K线检测 & 均线逻辑
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(lastBarTime == currentBarTime) return; 

   double maS[], maL[];
   ArraySetAsSeries(maS, true); ArraySetAsSeries(maL, true);
   if(CopyBuffer(handleShortMA, 0, 1, 2, maS) < 2 || CopyBuffer(handleLongMA, 0, 1, 2, maL) < 2) return;
   lastBarTime = currentBarTime;

   // 满足原策略1的条件才下单
   if(maS[0] > maL[0] && maS[1] <= maL[1]) {
      ClosePositions(POSITION_TYPE_SELL);
      double sl = (InpSL_Points == 0) ? 0 : NormalizeDouble(ask - InpSL_Points * _Point, _Digits);
      double tp = (InpTP_Points == 0) ? 0 : NormalizeDouble(ask + InpTP_Points * _Point, _Digits);
      trade.Buy(InpLots, _Symbol, ask, sl, tp, "MA Buy");
   }
   else if(maS[0] < maL[0] && maS[1] >= maL[1]) {
      ClosePositions(POSITION_TYPE_BUY);
      double sl = (InpSL_Points == 0) ? 0 : NormalizeDouble(bid + InpSL_Points * _Point, _Digits);
      double tp = (InpTP_Points == 0) ? 0 : NormalizeDouble(bid - InpTP_Points * _Point, _Digits);
      trade.Sell(InpLots, _Symbol, bid, sl, tp, "MA Sell");
   }
}

// --- 核心保护逻辑：检查是否频繁交易 ---
bool CheckHFTCondition() {
   HistorySelect(TimeCurrent() - InpCheckMinutes * 60, TimeCurrent());
   int total = HistoryDealsTotal();
   int tradeCount = 0;
   double firstPrice = 0, lastPrice = 0;

   for(int i = 0; i < total; i++) {
      ulong ticket = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(ticket, DEAL_MAGIC) == InpMagicNum && HistoryDealGetInteger(ticket, DEAL_ENTRY) == DEAL_ENTRY_IN) {
         tradeCount++;
         lastPrice = HistoryDealGetDouble(ticket, DEAL_PRICE);
         if(firstPrice == 0) firstPrice = lastPrice;
      }
   }
   
   if(tradeCount >= InpTradeCount) {
      if(MathAbs(lastPrice - firstPrice) <= InpRangePoints * _Point) return true;
   }
   return false;
}

// --- 其余辅助函数 (切换周期、平仓等) ---
void CheckAndSwitchPeriod() {
   HistorySelect(0, TimeCurrent());
   int wins = 0, losses = 0, count = 0;
   for(int i = HistoryDealsTotal()-1; i >= 0 && count < 10; i--) {
      ulong t = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(t, DEAL_MAGIC) != InpMagicNum || HistoryDealGetInteger(t, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      if(HistoryDealGetDouble(t, DEAL_PROFIT) > 0) { if(losses>0) break; wins++; }
      else { if(wins>0) break; losses++; }
      count++;
   }
   ENUM_TIMEFRAMES tf = (ENUM_TIMEFRAMES)ChartGetInteger(0, CHART_PERIOD);
   if(losses >= InpLossLimit && tf != PERIOD_M5) { ChartSetSymbolPeriod(0, _Symbol, PERIOD_M5); InitHandles(); }
   else if(wins >= InpWinLimit && tf != PERIOD_M1) { ChartSetSymbolPeriod(0, _Symbol, PERIOD_M1); InitHandles(); }
}

void ClosePositions(ENUM_POSITION_TYPE type) {
   for(int i = PositionsTotal()-1; i >= 0; i--) {
      if(PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagicNum && PositionGetInteger(POSITION_TYPE) == type)
         trade.PositionClose(PositionGetTicket(i));
   }
}

void CloseAllPositions() {
   ClosePositions(POSITION_TYPE_BUY);
   ClosePositions(POSITION_TYPE_SELL);
}