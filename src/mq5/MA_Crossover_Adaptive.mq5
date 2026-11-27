// ==================================================================
// 【功能说明】按近期波动自适应切换双组 MA 参数的交叉策略 EA
//
// 核心逻辑：
//   1. 金叉/死叉于新 K 线确认，开仓前先平反向仓
//   2. 按近 10 根 K 线振幅投票切换小/大波动态，两态各用独立 MA 周期与 SL/TP
//   3. 15 分钟内 >=3 笔且窄幅 -> 清仓锁区间，突破后恢复
//   4. 连损 4 次切 M5、连盈 2 次回 M1；手数按余额比例
//
// 关键参数：InpUseVolSwitch=true, InpScanBars=10, InpSmall_ShortMA=3/InpSmall_LongMA=8, InpLossLimit=4
// 注意事项：含硬编码授权到期日 2026.04.10；无 ADX/ATR/高周期过滤、无移动止损与时段过滤
// ==================================================================

//+------------------------------------------------------------------+
//|                               MA_Crossover_Visual_Ultimate_V2.10 |
//|                                                           Fitian |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fitian"
#property link      "https://www.mql5.com"
#property version   "2.10"
#property strict

#include <Trade/Trade.mqh>

// --- 硬编码授权设置 ---
const datetime ExpiryDate = D'2026.04.10 00:00'; 

// --- 枚举定义 ---
enum ENUM_LOT_MODE { LOT_FIXED = 0, LOT_BALANCE = 1 };
enum ENUM_MARKET_STATE { STATE_SMALL = 0, STATE_LARGE = 1 };

// --- 输入参数 (已更新为你指定的值) ---
input group "==== 0. 视觉与环境设置 ===="
input bool   InpShowLines           = true;        // 是否在图表上自动显示均线
input int    InpSlippage            = 300;         // 滑点设置 (3位小数平台建议300+)

input group "==== 1. 资金管理 ===="
input ENUM_LOT_MODE InpRiskMode     = LOT_BALANCE; // 0-固定手数, 1-余额比例
input double InpLots                = 0.01;        // 固定手数
input double InpBalanceStep         = 100.0;       // 余额步长 (每100余额开0.01)
input int    InpMagicNum            = 888168;      // 策略魔术编码

input group "==== 2. 波动自适应检测 ===="
input bool   InpUseVolSwitch        = true;        // 是否开启波动自动切换
input int    InpScanBars            = 10;          // 扫描过去N根K线
input int    InpSmallMax            = 5000;        // 小波动上限 (点数)
input int    InpLargeMin            = 7000;        // 大波动下限 (点数)

input group "==== 3. 小波动参数 (STATE_SMALL) ===="
input int    InpSmall_ShortMA       = 3;           // 短线MA
input int    InpSmall_LongMA        = 8;           // 长线MA
input int    InpSmall_SL            = 5000;        // 止损点
input int    InpSmall_TP            = 15000;       // 止盈点
input int    InpSmall_RangePoints   = 3000;        // 震荡保护阈值
input int    InpSmall_BreakPoints   = 3000;        // 震荡恢复阈值

input group "==== 4. 大波动参数 (STATE_LARGE) ===="
input int    InpLarge_ShortMA       = 2;           // 短线MA
input int    InpLarge_LongMA        = 8;           // 长线MA
input int    InpLarge_SL            = 7000;        // 止损点
input int    InpLarge_TP            = 20000;       // 止盈点
input int    InpLarge_RangePoints   = 6000;        // 震荡保护阈值
input int    InpLarge_BreakPoints   = 5000;        // 震荡恢复阈值

input group "==== 5. 策略保护 ===="
input bool   InpUseTFSwitch         = true;        // 连损切换周期开关
input bool   InpIgnoreOldHistory    = false;       // 是否忽略旧历史 (True=只看本次加载后的单子)
input int    InpLossLimit           = 4;           // 连损N次切换M5
input int    InpWinLimit            = 2;           // 连盈N次切回M1
input bool   InpUseHFTGuard         = true;        // 频繁交易保护开关
input int    InpCheckMinutes        = 15;          // 检查时间范围
input int    InpTradeCount          = 3;           // 触发交易次数

// --- 全局变量 ---
CTrade trade;
int    handleShortMA = INVALID_HANDLE, handleLongMA = INVALID_HANDLE;
datetime lastBarTime = 0;
bool   isSuspended = false;       
double upperLine = 0, lowerLine = 0; 
ENUM_MARKET_STATE currentState = STATE_SMALL;
int    g_smallCount = 0, g_largeCount = 0; 
datetime g_startTime = 0; // 记录EA加载时间

//+------------------------------------------------------------------+
//| 初始化                                                            |
//+------------------------------------------------------------------+
int OnInit() {
   // 1. 有效期检查
   if(TimeCurrent() >= ExpiryDate) {
      Alert("授权已过期！请联系作者。");
      return(INIT_FAILED);
   }

   // 2. 初始化变量
   g_startTime = TimeCurrent(); // 记录启动时间

   // 3. 交易对象设置
   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippage);      
   trade.SetTypeFilling(ORDER_FILLING_IOC);      

   // 4. 初始化句柄并画线
   UpdateHandles(); 
   
   PrintFormat(">>> [系统启动] EA 初始化完成 (V2.10) | 初始模式: 小波动(%d/%d)", InpSmall_ShortMA, InpSmall_LongMA);
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| 退出清理                                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason) {
   RemoveIndicators(); // 清理图表上的线
   Comment("");
}

//+------------------------------------------------------------------+
//| 主循环                                                            |
//+------------------------------------------------------------------+
void OnTick() {
   // 1. 周期切换逻辑
   if(InpUseTFSwitch) CheckAndSwitchPeriod();

   // 2. 波动环境自动检测
   if(InpUseVolSwitch) {
      ENUM_MARKET_STATE newState = DetectMarketState();
      if(newState != currentState) {
         PrintFormat(">>> [环境切换] 检测到波动变化: %s -> %s (小波动计数:%d vs 大波动计数:%d)", 
                     EnumToString(currentState), EnumToString(newState), g_smallCount, g_largeCount);
         
         currentState = newState;
         UpdateHandles(); // 切换参数并重绘图表均线
         
         int sMA = (currentState == STATE_SMALL) ? InpSmall_ShortMA : InpLarge_ShortMA;
         int lMA = (currentState == STATE_SMALL) ? InpSmall_LongMA : InpLarge_LongMA;
         PrintFormat(">>> [参数更新] 均线已重绘: Short=%d, Long=%d", sMA, lMA);
      }
   }

   UpdateDashboard();

   // 3. 震荡锁定恢复检测
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   int currentBreakPoints = (currentState == STATE_SMALL) ? InpSmall_BreakPoints : InpLarge_BreakPoints;

   if(isSuspended) {
      if(ask > upperLine + currentBreakPoints * _Point || bid < lowerLine - currentBreakPoints * _Point) {
         isSuspended = false;
         PrintFormat(">>> [保护解除] 价格突破锁定区间(上:%.2f/下:%.2f)，策略恢复。", upperLine, lowerLine);
      } else return;
   }

   // 4. 频繁交易保护检测
   if(InpUseHFTGuard && !isSuspended) {
      int currentRangePoints = (currentState == STATE_SMALL) ? InpSmall_RangePoints : InpLarge_RangePoints;
      if(CheckHFTCondition(currentRangePoints)) {
         isSuspended = true;
         int bars = iBarShift(_Symbol, PERIOD_CURRENT, TimeCurrent() - InpCheckMinutes * 60);
         upperLine = iHigh(_Symbol, PERIOD_CURRENT, iHighest(_Symbol, PERIOD_CURRENT, MODE_HIGH, bars, 0));
         lowerLine = iLow(_Symbol, PERIOD_CURRENT, iLowest(_Symbol, PERIOD_CURRENT, MODE_LOW, bars, 0));
         
         PrintFormat(">>> [震荡保护触发] %d分钟内交易%d次且波动<%.0f点. 正在清仓并暂停!", InpCheckMinutes, InpTradeCount, (double)currentRangePoints);
         CloseAllPositions();
         return;
      }
   }

   // 5. 新K线检测
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(lastBarTime == currentBarTime) return; 
   lastBarTime = currentBarTime;

   // 6. 数据准备
   double maS[], maL[];
   ArraySetAsSeries(maS, true); ArraySetAsSeries(maL, true);
   if(CopyBuffer(handleShortMA, 0, 1, 2, maS) < 2 || CopyBuffer(handleLongMA, 0, 1, 2, maL) < 2) return;

   double currentLots = CalculateLots();
   int currentSL = (currentState == STATE_SMALL) ? InpSmall_SL : InpLarge_SL;
   int currentTP = (currentState == STATE_SMALL) ? InpSmall_TP : InpLarge_TP;

   // 7. 交易逻辑 (金叉/死叉)
   
   // --- 金叉逻辑 ---
   if(maS[0] > maL[0] && maS[1] <= maL[1]) {
      PrintFormat(">>> [金叉信号] 触发! Short(%.5f) > Long(%.5f) [前一根: %.5f <= %.5f]", maS[0], maL[0], maS[1], maL[1]);
      
      ClosePositions(POSITION_TYPE_SELL);
      
      double sl = (currentSL == 0) ? 0 : NormalizeDouble(ask - currentSL * _Point, _Digits);
      double tp = (currentTP == 0) ? 0 : NormalizeDouble(ask + currentTP * _Point, _Digits);
      
      if(trade.Buy(currentLots, _Symbol, ask, sl, tp, "SmartBuy"))
         Print(">>> [开仓成功] 买单已执行");
      else
         PrintFormat(">>> [开仓失败] 错误码: %d", GetLastError());
   }
   
   // --- 死叉逻辑 ---
   else if(maS[0] < maL[0] && maS[1] >= maL[1]) {
      PrintFormat(">>> [死叉信号] 触发! Short(%.5f) < Long(%.5f) [前一根: %.5f >= %.5f]", maS[0], maL[0], maS[1], maL[1]);
      
      ClosePositions(POSITION_TYPE_BUY);
      
      double sl = (currentSL == 0) ? 0 : NormalizeDouble(bid + currentSL * _Point, _Digits);
      double tp = (currentTP == 0) ? 0 : NormalizeDouble(bid - currentTP * _Point, _Digits);
      
      if(trade.Sell(currentLots, _Symbol, bid, sl, tp, "SmartSell"))
         Print(">>> [开仓成功] 卖单已执行");
      else
         PrintFormat(">>> [开仓失败] 错误码: %d", GetLastError());
   }
}

//+------------------------------------------------------------------+
//| 核心辅助函数：更新句柄与图表指标                                    |
//+------------------------------------------------------------------+
void UpdateHandles() {
   // 1. 清理旧指标
   if(InpShowLines) RemoveIndicators();
   if(handleShortMA != INVALID_HANDLE) IndicatorRelease(handleShortMA);
   if(handleLongMA != INVALID_HANDLE)  IndicatorRelease(handleLongMA);
   
   // 2. 确定参数
   int sMA = (currentState == STATE_SMALL) ? InpSmall_ShortMA : InpLarge_ShortMA;
   int lMA = (currentState == STATE_SMALL) ? InpSmall_LongMA : InpLarge_LongMA;
   
   // 3. 创建新句柄
   handleShortMA = iMA(_Symbol, PERIOD_CURRENT, sMA, 0, MODE_SMA, PRICE_CLOSE);
   handleLongMA  = iMA(_Symbol, PERIOD_CURRENT, lMA, 0, MODE_SMA, PRICE_CLOSE);

   // 4. 添加到图表
   if(InpShowLines) {
      ChartIndicatorAdd(0, 0, handleShortMA); 
      ChartIndicatorAdd(0, 0, handleLongMA);
      ChartRedraw();
   }
}

void RemoveIndicators() {
   // 删除当前状态下的指标名称
   // 尝试删除可能存在的两种模式的线，确保清理干净
   string nameS_Small = StringFormat("MA(%d,0,SMA,Close)", InpSmall_ShortMA);
   string nameL_Small = StringFormat("MA(%d,0,SMA,Close)", InpSmall_LongMA);
   string nameS_Large = StringFormat("MA(%d,0,SMA,Close)", InpLarge_ShortMA);
   string nameL_Large = StringFormat("MA(%d,0,SMA,Close)", InpLarge_LongMA);

   ChartIndicatorDelete(0, 0, nameS_Small);
   ChartIndicatorDelete(0, 0, nameL_Small);
   ChartIndicatorDelete(0, 0, nameS_Large);
   ChartIndicatorDelete(0, 0, nameL_Large);
   
   ChartRedraw();
}

//+------------------------------------------------------------------+
//| 核心辅助函数：平仓逻辑 (Ticket遍历)                                 |
//+------------------------------------------------------------------+
void ClosePositions(ENUM_POSITION_TYPE type) {
   for(int i = PositionsTotal() - 1; i >= 0; i--) {
      ulong ticket = PositionGetTicket(i);
      if(ticket > 0) {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol && 
            PositionGetInteger(POSITION_MAGIC) == InpMagicNum && 
            PositionGetInteger(POSITION_TYPE) == type) 
         {
            if(!trade.PositionClose(ticket)) {
               PrintFormat(">>> [平仓警告] Ticket:%d 失败，重试中...", ticket);
               Sleep(100);
               trade.PositionClose(ticket);
            } else {
               PrintFormat(">>> [平仓成功] Ticket:%d 已关闭", ticket);
            }
         }
      }
   }
}

void CloseAllPositions() { ClosePositions(POSITION_TYPE_BUY); ClosePositions(POSITION_TYPE_SELL); }

//+------------------------------------------------------------------+
//| 其他计算逻辑                                                      |
//+------------------------------------------------------------------+
ENUM_MARKET_STATE DetectMarketState() {
   g_smallCount = 0; g_largeCount = 0;
   for(int i = 1; i <= InpScanBars; i++) {
      double diff = (iHigh(_Symbol, PERIOD_CURRENT, i) - iLow(_Symbol, PERIOD_CURRENT, i)) / _Point;
      if(diff <= InpSmallMax) g_smallCount++;
      if(diff >= InpLargeMin) g_largeCount++;
   }
   return (g_largeCount > g_smallCount) ? STATE_LARGE : STATE_SMALL;
}

bool CheckHFTCondition(int rangePoints) {
   HistorySelect(TimeCurrent() - InpCheckMinutes * 60, TimeCurrent());
   int tradeCount = 0; double firstPrice = 0, lastPrice = 0;
   for(int i = 0; i < HistoryDealsTotal(); i++) {
      ulong t = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(t, DEAL_MAGIC) == InpMagicNum && HistoryDealGetInteger(t, DEAL_ENTRY) == DEAL_ENTRY_IN) {
         tradeCount++; lastPrice = HistoryDealGetDouble(t, DEAL_PRICE);
         if(firstPrice == 0) firstPrice = lastPrice;
      }
   }
   return (tradeCount >= InpTradeCount && MathAbs(lastPrice - firstPrice) <= rangePoints * _Point);
}

double CalculateLots() {
   double lots = InpLots;
   if(InpRiskMode == LOT_BALANCE) lots = (AccountInfoDouble(ACCOUNT_BALANCE) / InpBalanceStep) * 0.01;
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   lots = MathFloor(lots / step) * step;
   return MathMax(lots, SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN));
}

void CheckAndSwitchPeriod() {
   if(!InpUseTFSwitch) return;

   ENUM_TIMEFRAMES tf = _Period;
   HistorySelect(0, TimeCurrent());
   int wins = 0, losses = 0, count = 0;
   
   for(int i = HistoryDealsTotal()-1; i >= 0 && count < 10; i--) {
      ulong t = HistoryDealGetTicket(i);
      
      // 1. 基础过滤
      if(HistoryDealGetInteger(t, DEAL_MAGIC) != InpMagicNum) continue;
      if(HistoryDealGetInteger(t, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      
      // 2. 历史时间过滤 (开关控制)
      if(InpIgnoreOldHistory) {
         long dealTime = HistoryDealGetInteger(t, DEAL_TIME);
         if(dealTime < g_startTime) continue;
      }
      
      // 3. 统计
      if(HistoryDealGetDouble(t, DEAL_PROFIT) > 0) { if(losses>0) break; wins++; }
      else { if(wins>0) break; losses++; }
      count++;
   }
   
   if(losses >= InpLossLimit && tf != PERIOD_M5) { 
      PrintFormat(">>> [周期切换] 连损%d次，切换至 M5", losses);
      ChartSetSymbolPeriod(0, _Symbol, PERIOD_M5); 
      UpdateHandles(); 
   }
   else if(wins >= InpWinLimit && tf != PERIOD_M1) { 
      PrintFormat(">>> [周期切换] 连盈%d次，切换至 M1", wins);
      ChartSetSymbolPeriod(0, _Symbol, PERIOD_M1); 
      UpdateHandles(); 
   }
}

void UpdateDashboard() {
   string text = "=== Fitian 可视化增强版 V2.10 ===\n";
   text += "授权有效期: " + TimeToString(ExpiryDate, TIME_DATE) + "\n";
   text += "当前状态: " + (currentState == STATE_SMALL ? "【小波动】" : "【大波动】") + "\n";
   text += "当前均线: " + (string)((currentState == STATE_SMALL)?InpSmall_ShortMA:InpLarge_ShortMA) + 
           " / " + (string)((currentState == STATE_SMALL)?InpSmall_LongMA:InpLarge_LongMA) + "\n";
   if(InpShowLines) text += "图表指标: 已加载\n";
   if(isSuspended) text += "!!! 警告: 震荡保护锁定中 !!!\n";
   Comment(text);
}