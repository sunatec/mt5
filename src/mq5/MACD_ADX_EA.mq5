// ==================================================================
// 【功能说明】MACD 交叉 + ADX 强度过滤的趋势 EA
//
// 核心逻辑：
//   1. MACD(12/26/9) 主线上穿/下穿信号线入场，用已收柱 [1]/[2] 防闪烁
//   2. ADX(14) > 25 才允许开仓，是同组里唯一带趋势过滤的版本
//   3. 固定 SL500/TP1000，仅在无持仓时开仓，持仓中不反手
//
// 关键参数：InpFastEMA=12, InpSlowEMA=26, InpSignalSMA=9, InpADXThreshold=25
// 注意事项：ADX 滞后，常在趋势末端才确认入场；无移动止损，反转信号被忽略
// ==================================================================

//+------------------------------------------------------------------+
//|                                                  MACD_ADX_EA.mq5 |
//|                                     Copyright 2026, Fan XiaoFang |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fan XiaoFang"
#property link      "https://www.mql5.com"
#property version   "1.00"
#property strict

// 引入官方交易库，简化开平仓操作
#include <Trade\Trade.mqh>

//--- 输入参数 (Input Parameters)
input group "=== 资金管理 ==="
input double InpLotSize = 0.01;       // 手数
input int    InpStopLoss = 500;      // 止损 (点数, Points)
input int    InpTakeProfit = 1000;   // 止盈 (点数, Points)
input int    InpMagicNum = 123456;   // 魔术编码 (用于识别EA订单)

input group "=== MACD 设置 ==="
input int    InpFastEMA = 12;        // 快速 EMA
input int    InpSlowEMA = 26;        // 慢速 EMA
input int    InpSignalSMA = 9;       // 信号线 SMA

input group "=== ADX 设置 ==="
input int    InpADXPeriod = 14;      // ADX 周期
input int    InpADXThreshold = 25;   // ADX 强度阈值 (低于此值不交易)

//--- 全局变量
int       handle_MACD;               // MACD 指标句柄
int       handle_ADX;                // ADX 指标句柄
CTrade    trade;                     // 交易对象实例
datetime  lastBarTime = 0;           // 记录最新K线时间

//+------------------------------------------------------------------+
//| Initialization function                                          |
//+------------------------------------------------------------------+
int OnInit()
{
   // 1. 获取 MACD 指标句柄
   handle_MACD = iMACD(_Symbol, _Period, InpFastEMA, InpSlowEMA, InpSignalSMA, PRICE_CLOSE);
   
   // 2. 获取 ADX 指标句柄
   handle_ADX = iADX(_Symbol, _Period, InpADXPeriod);

   // 3. 错误检查
   if(handle_MACD == INVALID_HANDLE || handle_ADX == INVALID_HANDLE)
   {
      Print("错误: 无法创建指标句柄");
      return(INIT_FAILED);
   }

   // 4. 设置交易对象的魔术编码
   trade.SetExpertMagicNumber(InpMagicNum);
   
   Print("MACD + ADX EA 初始化完成。等待信号...");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Deinitialization function                                        |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   // 释放指标句柄，节省内存
   IndicatorRelease(handle_MACD);
   IndicatorRelease(handle_ADX);
}

//+------------------------------------------------------------------+
//| Tick function (主逻辑循环)                                        |
//+------------------------------------------------------------------+
void OnTick()
{
   // --- 步骤 A: 检查是否是新的一根 K 线 ---
   // 我们只在K线收盘时做判断，防止信号闪烁
   datetime currentTime = iTime(_Symbol, _Period, 0);
   if (currentTime == lastBarTime) return; // 如果还是同一根K线，直接返回
   lastBarTime = currentTime; // 更新时间

   // --- 步骤 B: 准备数据缓冲区 ---
   double macdMain[], macdSignal[];  // 存储 MACD 数据
   double adxMain[];                 // 存储 ADX 数据 (Buffer 0 是主线)
   
   // 设置数组为时间序列 (索引 0 为最新)
   ArraySetAsSeries(macdMain, true);
   ArraySetAsSeries(macdSignal, true);
   ArraySetAsSeries(adxMain, true);

   // --- 步骤 C: 从句柄复制数据到数组 ---
   // 复制最近的3个数据 (索引 0, 1, 2)
   // 索引 1 是刚收盘的那根K线，索引 2 是前一根
   if(CopyBuffer(handle_MACD, 0, 0, 3, macdMain) < 0 || 
      CopyBuffer(handle_MACD, 1, 0, 3, macdSignal) < 0 ||
      CopyBuffer(handle_ADX, 0, 0, 3, adxMain) < 0)
   {
      Print("错误: 无法复制指标数据");
      return;
   }

   // --- 步骤 D: 提取具体数值 ---
   // 我们看 index [1] (上一根刚收盘的K线) 和 index [2] (上上根) 来判断交叉
   double macdMain_1 = macdMain[1];
   double macdSig_1  = macdSignal[1];
   double macdMain_2 = macdMain[2];
   double macdSig_2  = macdSignal[2];
   
   double adxValue   = adxMain[1]; // ADX 强度看刚收盘的值

   // --- 步骤 E: 策略逻辑 ---
   
   // 1. 定义交叉信号
   bool isGoldenCross = (macdMain_2 < macdSig_2) && (macdMain_1 > macdSig_1); // 金叉
   bool isDeathCross  = (macdMain_2 > macdSig_2) && (macdMain_1 < macdSig_1); // 死叉
   
   // 2. 定义趋势强度条件
   bool isTrendStrong = (adxValue > InpADXThreshold);

   // --- 步骤 F: 执行交易 ---
   
   // 如果当前没有持仓 (简化逻辑：每次只持有一单)
   if(PositionsTotal() == 0) 
   {
      // 做多条件
      if(isGoldenCross && isTrendStrong)
      {
         double sl = 0, tp = 0;
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         
         if(InpStopLoss > 0) sl = ask - InpStopLoss * _Point;
         if(InpTakeProfit > 0) tp = ask + InpTakeProfit * _Point;
         
         if(trade.Buy(InpLotSize, _Symbol, ask, sl, tp, "MACD Buy"))
            Print("多单开仓成功: ADX=", adxValue);
         else
            Print("多单开仓失败: ", GetLastError());
      }
      
      // 做空条件
      else if(isDeathCross && isTrendStrong)
      {
         double sl = 0, tp = 0;
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         
         if(InpStopLoss > 0) sl = bid + InpStopLoss * _Point;
         if(InpTakeProfit > 0) tp = bid - InpTakeProfit * _Point;
         
         if(trade.Sell(InpLotSize, _Symbol, bid, sl, tp, "MACD Sell"))
            Print("空单开仓成功: ADX=", adxValue);
         else
            Print("空单开仓失败: ", GetLastError());
      }
   }
}
//+------------------------------------------------------------------+