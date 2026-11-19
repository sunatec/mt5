// ==================================================================
// 【功能说明】余额比例手数 + 震荡锁定 + 周期切换的 MA 交叉综合版
//
// 核心逻辑：
//   1. SMA(5/10) 金叉/死叉，开仓前平反向仓
//   2. 手数按余额比例(每 100 余额 0.01 手)并规整 min/max
//   3. 30 分钟 >=3 笔且波动 <=200 点 -> 清仓锁区间
//   4. 连损 3 次切 M5、连盈 2 次回 M1
//
// 关键参数：InpRiskMode=LOT_BALANCE, InpBalanceStep=100.0, InpCheckMinutes=30, InpRangePoints=200
// 注意事项：与 Smart_Guard 近乎同源，仅多余额比例手数；无趋势过滤与移动止损
// ==================================================================

//+------------------------------------------------------------------+
//|                                     MA_Crossover_Final_Pro_V1.41 |
//|                                                           Fitian |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fitian"
#property link      "https://www.mql5.com"
#property version   "1.41"
#property strict

#include <Trade/Trade.mqh>

// --- 手数模式枚举 ---
enum ENUM_LOT_MODE {
   LOT_FIXED = 0,    // 固定手数
   LOT_BALANCE = 1   // 按余额比例
};

// --- 输入参数 ---
input group "==== 资金管理与风险控制 ===="
input ENUM_LOT_MODE InpRiskMode     = LOT_BALANCE; // 开仓模式: 0-固定手数, 1-余额比例
input double InpLots                = 0.01;        // 固定手数大小 (模式0生效)
input double InpBalanceStep         = 100.0;       // 余额步长: 每多少余额开0.01手 (模式1生效)
input int    InpTP_Points           = 1000;        // 止盈点数 (0为不设)
input int    InpSL_Points           = 500;         // 止损点数 (0为不设)
input int    InpMagicNum            = 888168;      // 策略魔术编码 (区分不同EA)

input group "==== 均线策略逻辑 ===="
input int    InpShortMA             = 5;           // 短线MA周期 (5日)
input int    InpLongMA              = 10;          // 长线MA周期 (10日)

input group "==== 动态周期切换 (策略1) ===="
input bool   InpUseTFSwitch         = true;        // 是否开启周期自动切换
input int    InpLossLimit           = 3;           // 连续亏损N次: 切换至5分钟图
input int    InpWinLimit            = 2;           // 连续盈利N次: 切回1分钟图

input group "==== 频繁交易震荡保护 ===="
input bool   InpUseHFTGuard         = true;        // 是否开启震荡保护开关
input int    InpCheckMinutes        = 30;          // 检查最近N分钟内的交易
input int    InpTradeCount          = 3;           // 期间交易次数达到N次
input int    InpRangePoints         = 200;         // 且波动在N个点以内则锁定
input int    InpBreakOutPoints      = 100;         // 突破区间再加N个点后恢复执行

// --- 全局变量 ---
CTrade trade;
int    handleShortMA, handleLongMA;
datetime lastBarTime = 0;
bool   isSuspended = false;       
double upperLine = 0, lowerLine = 0; 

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

// --- 动态手数计算逻辑 ---
double CalculateLots() {
   double lots = InpLots;
   if(InpRiskMode == LOT_BALANCE) {
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      lots = (balance / InpBalanceStep) * 0.01;
   }
   
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double stepLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   
   lots = MathFloor(lots / stepLot) * stepLot; 
   if(lots < minLot) lots = minLot;
   if(lots > maxLot) lots = maxLot;
   
   return lots;
}

//+------------------------------------------------------------------+
//| 主循环逻辑                                                         |
//+------------------------------------------------------------------+
void OnTick() {
   // 1. 周期切换检查
   if(InpUseTFSwitch) CheckAndSwitchPeriod();

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   // 2. 震荡锁定检测
   if(isSuspended) {
      if(ask > upperLine + InpBreakOutPoints * _Point || bid < lowerLine - InpBreakOutPoints * _Point) {
         isSuspended = false;
         Print(">>> 信号确认：已突破震荡区间，恢复策略执行。");
      } else return;
   }

   // 3. 频繁交易保护检测
   if(InpUseHFTGuard && !isSuspended) {
      if(CheckHFTCondition()) {
         isSuspended = true;
         int bars = iBarShift(_Symbol, PERIOD_CURRENT, TimeCurrent() - InpCheckMinutes * 60);
         upperLine = iHigh(_Symbol, PERIOD_CURRENT, iHighest(_Symbol, PERIOD_CURRENT, MODE_HIGH, bars, 0));
         lowerLine = iLow(_Symbol, PERIOD_CURRENT, iLowest(_Symbol, PERIOD_CURRENT, MODE_LOW, bars, 0));
         CloseAllPositions();
         PrintFormat(">>> 震荡锁定：触发保护，当前价格锁定在 %.2f - %.2f", lowerLine, upperLine);
         return;
      }
   }

   // 4. 新K线检测
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(lastBarTime == currentBarTime) return; 

   // 5. 均线数据拷贝
   double maS[], maL[];
   ArraySetAsSeries(maS, true); ArraySetAsSeries(maL, true);
   if(CopyBuffer(handleShortMA, 0, 1, 2, maS) < 2 || CopyBuffer(handleLongMA, 0, 1, 2, maL) < 2) return;
   lastBarTime = currentBarTime;

   double currentLots = CalculateLots();

   // 6. 执行金叉/死叉逻辑
   if(maS[0] > maL[0] && maS[1] <= maL[1]) {
      ClosePositions(POSITION_TYPE_SELL);
      double sl = (InpSL_Points == 0) ? 0 : NormalizeDouble(ask - InpSL_Points * _Point, _Digits);
      double tp = (InpTP_Points == 0) ? 0 : NormalizeDouble(ask + InpTP_Points * _Point, _Digits);
      trade.Buy(currentLots, _Symbol, ask, sl, tp, "MA Buy Scaled");
   }
   else if(maS[0] < maL[0] && maS[1] >= maL[1]) {
      ClosePositions(POSITION_TYPE_BUY);
      double sl = (InpSL_Points == 0) ? 0 : NormalizeDouble(bid + InpSL_Points * _Point, _Digits);
      double tp = (InpTP_Points == 0) ? 0 : NormalizeDouble(bid - InpTP_Points * _Point, _Digits);
      trade.Sell(currentLots, _Symbol, bid, sl, tp, "MA Sell Scaled");
   }
}

// --- 频繁交易检查函数 ---
bool CheckHFTCondition() {
   HistorySelect(TimeCurrent() - InpCheckMinutes * 60, TimeCurrent());
   int tradeCount = 0; double firstPrice = 0, lastPrice = 0;
   for(int i = 0; i < HistoryDealsTotal(); i++) {
      ulong t = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(t, DEAL_MAGIC) == InpMagicNum && HistoryDealGetInteger(t, DEAL_ENTRY) == DEAL_ENTRY_IN) {
         tradeCount++; lastPrice = HistoryDealGetDouble(t, DEAL_PRICE);
         if(firstPrice == 0) firstPrice = lastPrice;
      }
   }
   return (tradeCount >= InpTradeCount && MathAbs(lastPrice - firstPrice) <= InpRangePoints * _Point);
}

// --- 周期动态切换函数 ---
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
   if(losses >= InpLossLimit && tf != PERIOD_M5) { 
      Print(">>> 连损触发：切换至M5周期以过滤噪音");
      ChartSetSymbolPeriod(0, _Symbol, PERIOD_M5); 
      InitHandles(); 
   }
   else if(wins >= InpWinLimit && tf != PERIOD_M1) { 
      Print(">>> 连盈触发：恢复至M1周期提高灵敏度");
      ChartSetSymbolPeriod(0, _Symbol, PERIOD_M1); 
      InitHandles(); 
   }
}

// --- 平仓辅助函数 ---
void ClosePositions(ENUM_POSITION_TYPE type) {
   for(int i = PositionsTotal()-1; i >= 0; i--) {
      if(PositionSelectByTicket(PositionGetTicket(i))) {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagicNum && PositionGetInteger(POSITION_TYPE) == type)
            trade.PositionClose(PositionGetTicket(i));
      }
   }
}

void CloseAllPositions() { ClosePositions(POSITION_TYPE_BUY); ClosePositions(POSITION_TYPE_SELL); }