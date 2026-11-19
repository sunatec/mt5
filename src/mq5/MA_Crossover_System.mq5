// ==================================================================
// 【功能说明】无任何过滤与保护的基础 MA 交叉系统，其余 MA 变体的基线
//
// 核心逻辑：
//   1. SMA(5/10) 金叉/死叉，新 K 线收盘确认
//   2. 平反向仓后开新仓，固定 0.02 手
//   3. 固定 SL500 / TP1000 点，无移动止损
//
// 关键参数：InpLots=0.02, InpShortMA=5/InpLongMA=10, InpTP_Points=1000, InpSL_Points=500
// 注意事项：震荡市易反复打损；无趋势过滤/周期切换/震荡保护/时段过滤
// ==================================================================

//+------------------------------------------------------------------+
//|                                     MA_Crossover_System.mq5   |
//|                                                           Fitian |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Fitian"
#property link      "https://www.mql5.com"
#property version   "1.10"
#property strict

// 引入交易类库
#include <Trade/Trade.mqh>

// --- 输入参数 ---
input double InpLots         = 0.02;   // 交易手数
input int    InpShortMA      = 5;      // 短线均线周期 (5日)
input int    InpLongMA       = 10;     // 长线均线周期 (10日)
input int    InpTP_Points    = 1000;   // 止盈点数 (如黄金1000点=10美金)
input int    InpSL_Points    = 500;    // 止损点数 (如黄金500点=5美金)
input int    InpMagicNum     = 888168; // 魔术编码 (区分不同策略)

// --- 全局变量 ---
CTrade trade;                  // 交易操作实例
int    handleShortMA;          // 短均线句柄
int    handleLongMA;           // 长均线句柄
datetime lastBarTime = 0;      // 记录最后一根K线的时间戳

//+------------------------------------------------------------------+
//| 初始化函数 (加载EA时运行一次)                                         |
//+------------------------------------------------------------------+
int OnInit()
{
   // 设置EA的标识符
   trade.SetExpertMagicNumber(InpMagicNum);

   // 创建均线指标句柄 (SMA, 应用于收盘价)
   handleShortMA = iMA(_Symbol, PERIOD_CURRENT, InpShortMA, 0, MODE_SMA, PRICE_CLOSE);
   handleLongMA  = iMA(_Symbol, PERIOD_CURRENT, InpLongMA, 0, MODE_SMA, PRICE_CLOSE);

   // 检查句柄是否创建成功
   if(handleShortMA == INVALID_HANDLE || handleLongMA == INVALID_HANDLE)
   {
      Print("致命错误: 无法创建指标句柄。");
      return(INIT_FAILED);
   }

   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| 帧循环函数 (每一个Tick变动运行一次)                                    |
//+------------------------------------------------------------------+
void OnTick()
{
   // --- 1. 新K线检测 ---
   // 只有在新的一根柱子出现时，才执行一次交叉判断逻辑
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(lastBarTime == currentBarTime) return; 

   // --- 2. 获取并准备均线数据 ---
   double maShort[], maLong[];
   ArraySetAsSeries(maShort, true); // 设置为倒序数组 (0是最新收盘的K线)
   ArraySetAsSeries(maLong, true);

   // 拷贝最近2根已走完的K线数据 (索引1和索引2)
   if(CopyBuffer(handleShortMA, 0, 1, 2, maShort) < 2 || 
      CopyBuffer(handleLongMA, 0, 1, 2, maLong) < 2) 
   {
      // 如果历史数据还没加载完，直接跳过本次循环
      return; 
   }

   // 只有数据获取成功，才更新时间戳
   lastBarTime = currentBarTime;

   // 变量定义 (now = 索引0 = 刚刚收盘的那根K线)
   // (prev = 索引1 = 刚刚收盘的前一根K线)
   double short_now  = maShort[0];
   double short_prev = maShort[1];
   double long_now   = maLong[0];
   double long_prev  = maLong[1];

   // 获取当前交易价格
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double point = _Point;
   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);

   // --- 3. 核心交易逻辑 ---

   // 条件 1: 金叉 (5日上穿10日) -> 平空仓，开0.02多单
   if(short_now > long_now && short_prev <= long_prev)
   {
      Print(">>> 触发金叉逻辑：平空，买入0.02手");
      
      // 1. 平掉当前品种所有空单
      ClosePositions(POSITION_TYPE_SELL);
      
      // 2. 计算止损止盈并标准化价格 (防止位数不对导致报错)
      double sl = (InpSL_Points == 0) ? 0 : NormalizeDouble(ask - InpSL_Points * point, digits);
      double tp = (InpTP_Points == 0) ? 0 : NormalizeDouble(ask + InpTP_Points * point, digits);
      
      // 3. 执行买入
      trade.Buy(InpLots, _Symbol, ask, sl, tp, "MA Gold Cross");
   }

   // 条件 2: 死叉 (5日下穿10日) -> 平多仓，开0.02空单
   else if(short_now < long_now && short_prev >= long_prev)
   {
      Print(">>> 触发死叉逻辑：平多，卖出0.02手");
      
      // 1. 平掉当前品种所有多单
      ClosePositions(POSITION_TYPE_BUY);
      
      // 2. 计算止损止盈并标准化价格
      double sl = (InpSL_Points == 0) ? 0 : NormalizeDouble(bid + InpSL_Points * point, digits);
      double tp = (InpTP_Points == 0) ? 0 : NormalizeDouble(bid - InpTP_Points * point, digits);
      
      // 3. 执行卖出
      trade.Sell(InpLots, _Symbol, bid, sl, tp, "MA Death Cross");
   }
}

//+------------------------------------------------------------------+
//| 辅助函数: 智能平仓逻辑                                              |
//+------------------------------------------------------------------+
void ClosePositions(ENUM_POSITION_TYPE type)
{
   // 必须倒序遍历，因为平仓会导致索引重排
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket > 0)
      {
         // 检查：品种匹配 + 魔术号匹配 + 交易方向匹配
         if(PositionGetString(POSITION_SYMBOL) == _Symbol && 
            PositionGetInteger(POSITION_MAGIC) == InpMagicNum &&
            PositionGetInteger(POSITION_TYPE) == type)
         {
            trade.PositionClose(ticket);
         }
      }
   }
}