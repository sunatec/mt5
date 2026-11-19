// ==================================================================
// 【功能说明】BTC H4 StochRSI 低位金叉/高位死叉策略，仅靠固定 SL/TP 离场
//
// 核心逻辑：
//   1. 自算 StochRSI，固定 H4 新 K 线用已收盘 K/D 交叉判断
//   2. 金叉且 K<=20 开多，死叉且 K>=80 开空
//   3. 无信号平仓、无移动止损，仅固定 SL/TP 离场
//
// 关键参数：InpStopLoss=170000/InpTakeProfit=690000, InpLowLevel=20/InpHighLevel=80, InpLotSize=0.1, InpMagic=123456
// 注意事项：硬编码 H4 与 BTC 点数值，换品种/周期需改代码；反向信号不平仓，可多空并存
// ==================================================================

//+------------------------------------------------------------------+
//|                                     StochRSI_SLTP_Only_BTC.mq5   |
//|                                  逻辑：收盘下单，只靠 SL/TP 平仓   |
//+------------------------------------------------------------------+
#property description "StochRSI 4H 策略：无交叉平仓，仅使用固定止损止盈"
#property strict

#include <Trade\Trade.mqh>

//--- 输入参数
input int      InpRSILen      = 14;          // RSI 周期
input int      InpStochLen    = 14;          // Stoch 周期
input int      InpSmoothK     = 3;           // %K 平滑 (SMA)
input int      InpSmoothD     = 3;           // %D 周期 (SMA)
input double   InpLotSize     = 0.1;         // 手数
input int      InpStopLoss    = 170000;      // 止损点数 (BTC建议1000美金=100000点)
input int      InpTakeProfit  = 690000;      // 止盈点数 (BTC建议5000美金=500000点)
input double   InpLowLevel    = 20.0;        // 买入阈值 (调至15提高捕获率)
input double   InpHighLevel   = 80.0;        // 卖出阈值 (调至85提高捕获率)
input int      InpMagic       = 123456;      // 魔术号

//--- 全局变量
int            handleRSI;                    
CTrade         trade;                        

//+------------------------------------------------------------------+
int OnInit()
{
   handleRSI = iRSI(_Symbol, PERIOD_H4, InpRSILen, PRICE_CLOSE);
   if(handleRSI == INVALID_HANDLE) return(INIT_FAILED);
   
   trade.SetExpertMagicNumber(InpMagic);
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
void OnTick()
{
   // 仅在新 K 线产生的第一秒进行判断
   static datetime lastBarTime;
   datetime currentBarTime = iTime(_Symbol, PERIOD_H4, 0);
   if(lastBarTime == currentBarTime) return;
   
   double kBuffer[], dBuffer[];
   ArraySetAsSeries(kBuffer, true);
   ArraySetAsSeries(dBuffer, true);

   if(!CalculateStochRSI(kBuffer, dBuffer)) return;

   // Index 1 是刚刚收盘确认的那根 K 线, Index 2 是前一根
   double kClosed = kBuffer[1]; 
   double dClosed = dBuffer[1];
   double kPrev   = kBuffer[2]; 
   double dPrev   = dBuffer[2];

   // 交叉判断
   bool isGoldenCross = (kPrev <= dPrev && kClosed > dClosed); 
   bool isDeathCross  = (kPrev >= dPrev && kClosed < dClosed); 

   // 日志输出
   PrintFormat(">>> [Bar确认] 时间:%s | K=%.2f, D=%.2f", TimeToString(iTime(_Symbol, PERIOD_H4, 1)), kClosed, dClosed);

   //--- 1. 开多逻辑 (无交叉平仓) ---
   // 条件：发生了金叉，且（当前K线在低位 OR 前一根K线在低位）
   if(isGoldenCross && (kClosed <= InpLowLevel || kPrev <= InpLowLevel))
   {
      // 检查当前是否已有同向持仓（避免在同一个金叉区间内重复开仓）
      if(!PositionSelectByMagic(POSITION_TYPE_BUY))
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         double sl  = ask - InpStopLoss * _Point;
         double tp  = ask + InpTakeProfit * _Point;
         
         if(trade.Buy(InpLotSize, _Symbol, ask, sl, tp, "Long SL/TP Only"))
            Print(">>> 确认金叉：多单已开，等待 SL/TP");
      }
   }

   //--- 2. 开空逻辑 (无交叉平仓) ---
   // 条件：发生了死叉，且（当前K线在高位 OR 前一根K线在高位）
   if(isDeathCross && (kClosed >= InpHighLevel || kPrev >= InpHighLevel))
   {
      if(!PositionSelectByMagic(POSITION_TYPE_SELL))
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         double sl  = bid + InpStopLoss * _Point;
         double tp  = bid - InpTakeProfit * _Point;
         
         if(trade.Sell(InpLotSize, _Symbol, bid, sl, tp, "Short SL/TP Only"))
            Print(">>> 确认死叉：空单已开，等待 SL/TP");
      }
   }

   lastBarTime = currentBarTime;
}

//--- 复刻 TradingView 的 StochRSI 算法 ---
bool CalculateStochRSI(double &kArr[], double &dArr[])
{
   int required = InpStochLen + InpSmoothK + InpSmoothD + 10; 
   double rsi[];
   ArraySetAsSeries(rsi, true);
   
   if(CopyBuffer(handleRSI, 0, 0, required, rsi) < required) return false;

   double stochRaw[];
   ArrayResize(stochRaw, required);
   ArraySetAsSeries(stochRaw, true);
   for(int i=0; i < required - InpStochLen; i++)
   {
      double maxR = rsi[ArrayMaximum(rsi, i, InpStochLen)];
      double minR = rsi[ArrayMinimum(rsi, i, InpStochLen)];
      stochRaw[i] = (maxR != minR) ? 100.0 * (rsi[i] - minR) / (maxR - minR) : 50.0;
   }

   ArrayResize(kArr, required);
   for(int i=0; i < InpSmoothD + 5; i++)
   {
      double sum = 0;
      for(int j=0; j < InpSmoothK; j++) sum += stochRaw[i+j];
      kArr[i] = sum / InpSmoothK;
   }

   ArrayResize(dArr, required);
   for(int i=0; i < 5; i++)
   {
      double sum = 0;
      for(int j=0; j < InpSmoothD; j++) sum += kArr[i+j];
      dArr[i] = sum / InpSmoothD;
   }
   return true;
}

//--- 检查是否有指定类型的持仓 ---
bool PositionSelectByMagic(long type)
{
   for(int i=PositionsTotal()-1; i>=0; i--)
   {
      if(PositionSelectByTicket(PositionGetTicket(i)))
         if(PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetInteger(POSITION_TYPE) == type) return true;
   }
   return false;
}