// ==================================================================
// MT5 反向跟单——接收端（趋势屏蔽 + 跟仓可靠性修复版）
//
// 模拟仓做多，本端做空；模拟仓做空，本端做多。手数跟随发送端，多单并存。
// 每个模拟仓订单独立映射、独立移动止损：模拟仓平仓时，本端仍持仓则跟随平仓。
//
// v1.30：
// 1) 趋势评分=(BBW分位+ER40分位)/2；评分达到阈值即确认趋势，暂停反向跟开。
//    低于阈值允许跟开（不再要求必须达到“明确震荡”）。
// 2) 修复：快照序号不变时也继续处理PENDING重试和仓位映射，不再整体跳过。
// 3) 修复：开仓请求已接受但持仓尚未可见时给予确认宽限期，避免过早标记DONE；
//    宽限期内不重复发开仓请求，超时则报警并停止自动重开，防止重复下单。
// 4) 点差、报价、初始止损等开仓阻断原因增加节流日志，便于排查未跟仓原因。
// 过滤只影响新开仓；已有持仓的跟随平仓、移动止损始终继续。
// 指标全部使用已收盘K线，每根新K线只计算一次。
//
// v1.40：
// 1) 被趋势屏蔽的模拟仓订单默认整单跳过，评分下降后也不再补开，只等下一新订单。
// 2) 启动后的第一份完整快照只建立基准；已有仓默认登记而不追单，避免跨服务器时间误判。
// 3) 同一终端、频道、账号和品种只允许一个接收端实例，避免多版本互相覆盖映射文件。
// ==================================================================
#property copyright "Research"
#property version   "1.40"
#property strict
#include <Trade/Trade.mqh>

#define MAP_OPEN    0
#define MAP_DONE    1
#define MAP_PENDING 2

struct MapInfo
{
   ulong master;
   ulong receiver;
   int state;
   datetime nextAttempt;
   datetime created;
   double extreme;
   datetime lastModify;
   datetime openRequestTime; // 开仓请求已接受、等待持仓可见的起始时间；不写入映射文件。
};

struct MasterInfo
{
   ulong ticket;
   string symbol;
   int direction;
   datetime opened;
   double lots;
};

input group "一、通信设置"
input string InpChannel             = "XAU_REVERSE_A"; // 与模拟盘发送端频道完全一致
input int    InpTimerMs             = 50;              // 快照读取和仓位检查间隔（毫秒）
input bool   InpCopyExistingOnStart = false;           // 启动时是否复制启动前已存在的模拟仓

input group "二、接收端开仓"
input long   InpMagicNum            = 2026120102;      // 接收端EA魔术号
input int    InpSlippagePts         = 30;              // 最大允许滑点（点）
input double InpMaxSpreadUSD        = 0.50;            // 最大开仓点差（美元价格，0=不限制）
input double InpInitialStopUSD      = 5.0;             // 初始止损距离（美元价格）

input group "三、锁定盈利移动止损"
input bool   InpUseTrail            = true;            // 启用移动止损
input double InpTrailTriggerUSD     = 3.0;             // 最高盈利达到此值时启动（美元价格）
input double InpTrailFirstLockUSD   = 2.0;             // 启动时锁定的盈利（美元价格）
input double InpTrailStepUSD        = 1.0;             // 每增加此盈利，锁定盈利增加相同值

input group "四、请求频率与重试保护"
input int    InpMinModifyIntervalSec= 1;               // 每单两次止损修改的最小间隔（秒）
input int    InpOpenRetrySec        = 2;               // 开仓失败后的重试间隔（秒）
input int    InpCloseRetrySec       = 1;               // 跟平失败后的重试间隔（秒）
input int    InpOpenConfirmSec      = 15;              // 开仓已接受后等待持仓可见的宽限期（秒）

input group "五、趋势屏蔽（确认趋势不跟仓）"
input bool   InpUseTrendBlock       = true;            // 启用趋势屏蔽；关闭则与原EA一致
input ENUM_TIMEFRAMES InpTrendTF    = PERIOD_M5;       // 趋势指标周期
input double InpTrendBlockMin       = 70.0;            // 趋势评分达到此值不跟仓，低于此值允许跟仓
input bool   InpSkipTrendBlocked    = true;            // true=被趋势屏蔽的订单整单跳过，不补开；false=等待评分下降后补开
input int    InpTrendLookback       = 500;             // BBW与ER分位的回望K线数
input int    InpBBWPeriod           = 20;              // 布林带周期
input double InpBBWDeviation        = 2.0;             // 布林带标准差倍数
input int    InpERLength            = 40;              // ER效率系数长度

CTrade trade;
MapInfo maps[];
MasterInfo masters[];
ulong lastSequence = 0;
datetime lastMasterServerTime = 0;
datetime receiverStart = 0;
string mapFileName = "";
bool mapDirty = false;
bool snapshotReady = false; // 只有成功读过完整快照，才允许根据空仓快照执行跟平。
bool snapshotBaselineDone = false; // 第一份完整快照只登记已有仓，不当作新开仓。
string instanceLockName = "";
bool instanceLockHeld = false;
datetime lastErrorLog = 0;
datetime lastOpenBlockLog = 0;

// 趋势评分缓存：每根新K线最多重算一次。
datetime trendBarTime = 0;
bool     trendReady = false;
double   trendScoreValue = 0.0;
double   trendBBWPercentile = 0.0;
double   trendERPercentile = 0.0;
string   trendDetail = "尚未计算";
datetime lastTrendBlockLog = 0;

int FindMap(const ulong master)
{
   for(int i = 0; i < ArraySize(maps); i++)
      if(maps[i].master == master) return i;
   return -1;
}

int AddMap(const ulong master, const int state)
{
   int index = FindMap(master);
   if(index >= 0) return index;
   index = ArraySize(maps);
   ArrayResize(maps, index + 1);
   maps[index].master = master;
   maps[index].receiver = 0;
   maps[index].state = state;
   maps[index].nextAttempt = 0;
   maps[index].created = TimeCurrent();
   maps[index].extreme = 0.0;
   maps[index].lastModify = 0;
   maps[index].openRequestTime = 0;
   mapDirty = true;
   return index;
}

bool MasterPresent(const ulong master)
{
   for(int i = 0; i < ArraySize(masters); i++)
      if(masters[i].ticket == master) return true;
   return false;
}

void LogFileError(const string action)
{
   if(TimeCurrent() == lastErrorLog) return;
   lastErrorLog = TimeCurrent();
   PrintFormat("接收端%s失败，错误码=%d。将在后续周期重试。", action, GetLastError());
}

void SaveMaps()
{
   if(!mapDirty) return;
   string tempName = mapFileName + ".tmp";
   ResetLastError();
   int handle = FileOpen(tempName, FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ);
   if(handle == INVALID_HANDLE)
   {
      LogFileError("保存订单映射");
      return;
   }
   FileWriteString(handle, "MAP1\r\n");
   for(int i = 0; i < ArraySize(maps); i++)
      FileWriteString(handle, StringFormat("M;%I64u;%I64u;%d;%I64d\r\n",
                      maps[i].master, maps[i].receiver, maps[i].state, maps[i].created));
   FileFlush(handle);
   FileClose(handle);
   ResetLastError();
   if(!FileMove(tempName, FILE_COMMON, mapFileName, FILE_COMMON | FILE_REWRITE))
   {
      LogFileError("替换订单映射");
      FileDelete(tempName, FILE_COMMON);
      return;
   }
   mapDirty = false;
}

void LoadMaps()
{
   ArrayResize(maps, 0);
   if(!FileIsExist(mapFileName, FILE_COMMON)) return;
   int handle = FileOpen(mapFileName, FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(handle == INVALID_HANDLE) return;
   while(!FileIsEnding(handle))
   {
      string line = FileReadString(handle);
      string parts[];
      if(StringSplit(line, ';', parts) != 5 || parts[0] != "M") continue;
      ulong master = (ulong)StringToInteger(parts[1]);
      int index = AddMap(master, (int)StringToInteger(parts[3]));
      maps[index].receiver = (ulong)StringToInteger(parts[2]);
      maps[index].created = (datetime)StringToInteger(parts[4]);
   }
   FileClose(handle);
   mapDirty = false;
}

bool ReceiverSelect(const ulong ticket)
{
   if(ticket == 0 || !PositionSelectByTicket(ticket)) return false;
   return PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagicNum;
}

ulong FindReceiverByComment(const ulong master)
{
   string wanted = StringFormat("RV_%I64u", master);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      if(PositionGetString(POSITION_COMMENT) == wanted) return ticket;
   }
   return 0;
}

ulong FindReceiverTicket(const int index)
{
   if(ReceiverSelect(maps[index].receiver)) return maps[index].receiver;
   ulong ticket = FindReceiverByComment(maps[index].master);
   if(ticket > 0 && ticket != maps[index].receiver)
   {
      maps[index].receiver = ticket;
      maps[index].extreme = 0.0;
      mapDirty = true;
   }
   return ticket;
}

void RecoverMappings()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNum) continue;
      string comment = PositionGetString(POSITION_COMMENT);
      if(StringFind(comment, "RV_") != 0) continue;
      ulong master = (ulong)StringToInteger(StringSubstr(comment, 3));
      if(master == 0) continue;
      int index = AddMap(master, MAP_OPEN);
      maps[index].receiver = ticket;
      maps[index].state = MAP_OPEN;
      maps[index].created = (datetime)PositionGetInteger(POSITION_TIME);
      maps[index].openRequestTime = 0;
      mapDirty = true;
   }
}

double MinStopDistance()
{
   long stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   return (MathMax(stopsLevel, freezeLevel) + 1) * _Point;
}

bool VolumeMatchesSymbol(const double lots)
{
   double minimum = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maximum = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(!MathIsValidNumber(lots) || lots <= 0 || minimum <= 0 || maximum < minimum || step <= 0)
      return false;
   if(lots < minimum - 1e-8 || lots > maximum - 1e-8) return false;
   double steps = (lots - minimum) / step;
   return MathAbs(steps - MathRound(steps)) < 1e-7;
}

void LogOpenBlock(const ulong master, const string reason)
{
   if(TimeCurrent() - lastOpenBlockLog < 60) return;
   lastOpenBlockLog = TimeCurrent();
   PrintFormat("跟仓暂缓：模拟仓订单=%I64u，%s", master, reason);
}

// BBW与ER40各自计算历史分位，等权平均得到0~100趋势评分。
void TrendRecalculate()
{
   datetime barTime = iTime(_Symbol, InpTrendTF, 0);
   if(barTime <= 0)
   {
      trendReady = false;
      trendDetail = "过滤周期K线尚未就绪";
      return;
   }
   if(barTime == trendBarTime) return;
   trendBarTime = barTime;
   trendReady = false;

   int bbwPeriod = MathMax(InpBBWPeriod, 2);
   int erLength = MathMax(InpERLength, 2);
   int lookback = MathMax(InpTrendLookback, 20);
   int requested = lookback + MathMax(bbwPeriod, erLength) + 10;
   double closes[];
   int copied = CopyClose(_Symbol, InpTrendTF, 1, requested, closes);
   int minimum = lookback + MathMax(bbwPeriod, erLength) + 1;
   if(copied < minimum)
   {
      trendDetail = StringFormat("历史K线不足：已复制%d根，至少需要%d根", copied, minimum);
      return;
   }

   int first = copied - 1 - lookback;
   double widths[];
   ArrayResize(widths, lookback + 1);
   double sum = 0.0, sumSq = 0.0;
   for(int k = first - bbwPeriod + 1; k <= first; k++)
   {
      sum += closes[k];
      sumSq += closes[k] * closes[k];
   }
   for(int j = 0; j <= lookback; j++)
   {
      int i = first + j;
      if(j > 0)
      {
         double added = closes[i];
         double removed = closes[i - bbwPeriod];
         sum += added - removed;
         sumSq += added * added - removed * removed;
      }
      double mean = sum / bbwPeriod;
      double variance = sumSq / bbwPeriod - mean * mean;
      if(variance < 0.0) variance = 0.0;
      widths[j] = mean > 0.0 ? 2.0 * InpBBWDeviation * MathSqrt(variance) / mean : 0.0;
   }
   double currentBBW = widths[lookback];
   int notAbove = 0;
   for(int j = 0; j < lookback; j++)
      if(widths[j] <= currentBBW) notAbove++;
   trendBBWPercentile = 100.0 * notAbove / lookback;

   double ers[];
   ArrayResize(ers, lookback + 1);
   for(int j = 0; j <= lookback; j++)
   {
      int i = first + j;
      double net = MathAbs(closes[i] - closes[i - erLength]);
      double path = 0.0;
      for(int k = i - erLength + 1; k <= i; k++)
         path += MathAbs(closes[k] - closes[k - 1]);
      ers[j] = path > 0.0 ? net / path : 0.0;
   }
   double currentER = ers[lookback];
   notAbove = 0;
   for(int j = 0; j < lookback; j++)
      if(ers[j] <= currentER) notAbove++;
   trendERPercentile = 100.0 * notAbove / lookback;

   trendScoreValue = (trendBBWPercentile + trendERPercentile) / 2.0;
   trendReady = true;
   trendDetail = StringFormat("趋势评分=%.1f（达到%.1f不跟仓），BBW分位=%.0f%%，ER分位=%.0f%%",
                              trendScoreValue, InpTrendBlockMin,
                              trendBBWPercentile, trendERPercentile);
}

bool TrendAllowOpen()
{
   if(!InpUseTrendBlock) return true;
   TrendRecalculate();
   return trendReady && trendScoreValue < InpTrendBlockMin;
}

void TryOpen(const int index, const int masterDirection, const double masterLots)
{
   maps[index].state = MAP_PENDING;
   maps[index].nextAttempt = TimeCurrent() + InpOpenRetrySec;
   maps[index].openRequestTime = 0;
   mapDirty = true;

   if(InpUseTrendBlock && !TrendAllowOpen())
   {
      // 只有真正确认趋势才跳过整单；历史数据未就绪仍保留PENDING等待。
      if(trendReady && trendScoreValue >= InpTrendBlockMin && InpSkipTrendBlocked)
      {
         maps[index].state = MAP_DONE;
         maps[index].receiver = 0;
         mapDirty = true;
         PrintFormat("确认趋势，跳过该模拟仓整单且不补开：模拟仓订单=%I64u，%s；等待发送端下一笔真正的新开仓。",
                     maps[index].master, trendDetail);
         return;
      }
      if(TimeCurrent() - lastTrendBlockLog >= 60)
      {
         lastTrendBlockLog = TimeCurrent();
         PrintFormat("趋势数据未就绪或趋势屏蔽等待中：模拟仓订单=%I64u，%s",
                     maps[index].master, trendDetail);
      }
      return;
   }

   if(!VolumeMatchesSymbol(masterLots))
   {
      LogOpenBlock(maps[index].master,
                   StringFormat("发送端手数=%.8f，不符合接收端品种最小手数、最大手数或步进", masterLots));
      return;
   }
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0)
   {
      LogOpenBlock(maps[index].master, "当前报价无效");
      return;
   }
   if(InpMaxSpreadUSD > 0 && ask - bid > InpMaxSpreadUSD)
   {
      LogOpenBlock(maps[index].master,
                   StringFormat("当前点差=%.2f美元，超过限制=%.2f美元", ask - bid, InpMaxSpreadUSD));
      return;
   }
   if(InpInitialStopUSD < MinStopDistance())
   {
      LogOpenBlock(maps[index].master,
                   StringFormat("初始止损=%.2f美元，小于品种最小止损距离=%.2f美元",
                                InpInitialStopUSD, MinStopDistance()));
      return;
   }

   int direction = -masterDirection;
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   string comment = StringFormat("RV_%I64u", maps[index].master);
   bool ok = false;
   if(direction > 0)
   {
      double stop = NormalizeDouble(ask - InpInitialStopUSD, digits);
      ok = trade.Buy(masterLots, _Symbol, ask, stop, 0.0, comment);
   }
   else
   {
      double stop = NormalizeDouble(bid + InpInitialStopUSD, digits);
      ok = trade.Sell(masterLots, _Symbol, bid, stop, 0.0, comment);
   }
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      PrintFormat("反向开仓失败，模拟仓订单=%I64u，retcode=%u，%s",
                  maps[index].master, trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return;
   }

   maps[index].receiver = FindReceiverByComment(maps[index].master);
   maps[index].extreme = 0.0;
   if(maps[index].receiver > 0)
   {
      maps[index].state = MAP_OPEN;
      maps[index].openRequestTime = 0;
      PrintFormat("反向开仓成功：模拟仓%s，接收端%s，模拟仓订单=%I64u，接收端订单=%I64u%s",
                  masterDirection > 0 ? "多单" : "空单", direction > 0 ? "多单" : "空单",
                  maps[index].master, maps[index].receiver,
                  InpUseTrendBlock ? "；" + trendDetail : "");
   }
   else
   {
      // 不立即标OPEN，也不立即重发：先等待终端持仓可见，避免误标DONE或重复开仓。
      maps[index].state = MAP_PENDING;
      maps[index].openRequestTime = TimeCurrent();
      maps[index].nextAttempt = TimeCurrent() + 1;
      PrintFormat("反向开仓请求已接受，等待持仓确认：模拟仓订单=%I64u，retcode=%u，%s；%s",
                  maps[index].master, trade.ResultRetcode(), trade.ResultRetcodeDescription(), trendDetail);
   }
   mapDirty = true;
}

void TryClose(const int index)
{
   ulong ticket = FindReceiverTicket(index);
   if(ticket == 0)
   {
      maps[index].state = MAP_DONE;
      maps[index].receiver = 0;
      mapDirty = true;
      return;
   }
   maps[index].state = MAP_OPEN;
   maps[index].openRequestTime = 0;
   maps[index].nextAttempt = TimeCurrent() + InpCloseRetrySec;
   mapDirty = true;
   if(!trade.PositionClose(ticket) || trade.ResultRetcode() != TRADE_RETCODE_DONE)
   {
      PrintFormat("跟随平仓失败，接收端订单=%I64u，retcode=%u，%s",
                  ticket, trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return;
   }
   maps[index].state = MAP_DONE;
   maps[index].receiver = 0;
   maps[index].extreme = 0.0;
   mapDirty = true;
   PrintFormat("模拟仓已平仓，接收端跟随平仓完成：接收端订单=%I64u", ticket);
}

bool ReadSnapshot()
{
   string fileName = InpChannel + "_snapshot.csv";
   ResetLastError();
   int handle = FileOpen(fileName, FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(handle == INVALID_HANDLE) return false;

   string header = FileReadString(handle);
   string head[];
   if(StringSplit(header, ';', head) != 4 || head[0] != "REV1")
   {
      FileClose(handle);
      return false;
   }
   ulong sequence = (ulong)StringToInteger(head[1]);
   if(sequence == 0)
   {
      FileClose(handle);
      return false;
   }
   if(sequence == lastSequence)
   {
      FileClose(handle);
      return snapshotReady; // 无新快照不影响后续PENDING重试和已有映射管理。
   }

   MasterInfo incoming[];
   int totalRecords = 0;
   bool complete = false;
   while(!FileIsEnding(handle))
   {
      string line = FileReadString(handle);
      if(line == "END")
      {
         complete = true;
         break;
      }
      string parts[];
      if(StringSplit(line, ';', parts) != 6 || parts[0] != "P") continue;
      totalRecords++;
      if(parts[2] != _Symbol) continue;
      int size = ArraySize(incoming);
      ArrayResize(incoming, size + 1);
      incoming[size].ticket = (ulong)StringToInteger(parts[1]);
      incoming[size].symbol = parts[2];
      incoming[size].direction = (int)StringToInteger(parts[3]);
      incoming[size].opened = (datetime)StringToInteger(parts[4]);
      incoming[size].lots = StringToDouble(parts[5]);
   }
   FileClose(handle);
   if(!complete || totalRecords != (int)StringToInteger(head[3])) return false;

   ArrayResize(masters, ArraySize(incoming));
   for(int i = 0; i < ArraySize(incoming); i++) masters[i] = incoming[i];
   lastSequence = sequence;
   lastMasterServerTime = (datetime)StringToInteger(head[2]);
   snapshotReady = true;
   return true;
}

void ProcessSnapshot()
{
   ReadSnapshot(); // 无论序号是否变化，都继续执行下面的重试和映射管理。
   if(!snapshotReady) return; // 从未读到完整快照时，不把masters空数组误当模拟仓全平。

   bool firstSnapshot = !snapshotBaselineDone;
   for(int i = 0; i < ArraySize(masters); i++)
   {
      ulong master = masters[i].ticket;
      int index = FindMap(master);
      if(index < 0)
      {
         // 启动后的首份完整快照只建立基准，不把已有仓误判成刚刚新开。
         if(firstSnapshot && !InpCopyExistingOnStart)
         {
            AddMap(master, MAP_DONE);
            continue;
         }
         index = AddMap(master, MAP_PENDING);
         TryOpen(index, masters[i].direction, masters[i].lots);
         continue;
      }
      // 旧版留下的待补开任务，在升级后首份快照中结束，不追旧单。
      if(firstSnapshot && !InpCopyExistingOnStart &&
         maps[index].state == MAP_PENDING && maps[index].openRequestTime == 0 &&
         FindReceiverTicket(index) == 0)
      {
         maps[index].state = MAP_DONE;
         mapDirty = true;
         continue;
      }
      if(maps[index].state == MAP_DONE) continue;

      ulong receiverTicket = FindReceiverTicket(index);
      if(receiverTicket > 0)
      {
         maps[index].state = MAP_OPEN;
         maps[index].receiver = receiverTicket;
         maps[index].openRequestTime = 0;
      }
      else if(maps[index].state == MAP_PENDING)
      {
         if(maps[index].openRequestTime > 0)
         {
            if(TimeCurrent() - maps[index].openRequestTime <= InpOpenConfirmSec)
               continue; // 已发开仓请求，等待持仓出现，不重复下单。
            maps[index].state = MAP_DONE;
            mapDirty = true;
            PrintFormat("开仓确认超时：模拟仓订单=%I64u，请求已接受但%d秒未找到接收端持仓。为防止重复开仓已停止自动重试，请人工核对。",
                        maps[index].master, InpOpenConfirmSec);
            continue;
         }
         if(TimeCurrent() >= maps[index].nextAttempt)
            TryOpen(index, masters[i].direction, masters[i].lots);
      }
      else if(maps[index].state == MAP_OPEN)
      {
         // 已确认过的持仓消失：止损、移动止损或手动平仓，只登记，不重开。
         maps[index].state = MAP_DONE;
         maps[index].receiver = 0;
         maps[index].extreme = 0.0;
         mapDirty = true;
      }
   }
   if(firstSnapshot)
   {
      snapshotBaselineDone = true;
      if(!InpCopyExistingOnStart)
         Print("启动基准快照已建立：已有模拟仓只登记，不追单；之后仅响应新出现的模拟仓订单。");
   }

   // 模拟仓已经消失：本端仍在才跟平；开仓确认宽限期内不误判为无仓。
   for(int i = 0; i < ArraySize(maps); i++)
   {
      if(maps[i].state == MAP_DONE || MasterPresent(maps[i].master)) continue;
      ulong receiverTicket = FindReceiverTicket(i);
      if(receiverTicket == 0)
      {
         if(maps[i].openRequestTime > 0 &&
            TimeCurrent() - maps[i].openRequestTime <= InpOpenConfirmSec)
            continue;
         if(maps[i].openRequestTime > 0)
            PrintFormat("模拟仓已消失，且开仓确认超时：模拟仓订单=%I64u，请人工核对是否仍有接收端持仓。", maps[i].master);
         maps[i].state = MAP_DONE;
         maps[i].receiver = 0;
         mapDirty = true;
         continue;
      }
      maps[i].state = MAP_OPEN;
      maps[i].openRequestTime = 0;
      if(TimeCurrent() >= maps[i].nextAttempt) TryClose(i);
   }
}

void ManageAllStops()
{
   for(int i = 0; i < ArraySize(maps); i++)
   {
      if(maps[i].state == MAP_DONE) continue;
      ulong ticket = FindReceiverTicket(i);
      if(ticket > 0 && maps[i].state == MAP_PENDING)
      {
         maps[i].state = MAP_OPEN;
         maps[i].openRequestTime = 0;
         mapDirty = true;
      }
      if(maps[i].state != MAP_OPEN || ticket == 0 || !ReceiverSelect(ticket)) continue;

      int direction = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double currentSide = direction > 0 ? bid : ask;
      if(maps[i].extreme <= 0)
         maps[i].extreme = currentSide;
      else if(direction > 0)
         maps[i].extreme = MathMax(maps[i].extreme, bid);
      else
         maps[i].extreme = MathMin(maps[i].extreme, ask);

      if(!InpUseTrail) continue;
      double opened = PositionGetDouble(POSITION_PRICE_OPEN);
      double highestProfit = direction > 0 ? maps[i].extreme - opened : opened - maps[i].extreme;
      if(highestProfit < InpTrailTriggerUSD) continue;

      double steps = MathFloor((highestProfit - InpTrailTriggerUSD) / InpTrailStepUSD + 1e-9);
      double lockedProfit = InpTrailFirstLockUSD + steps * InpTrailStepUSD;
      if(lockedProfit <= 0) continue;
      double currentStop = PositionGetDouble(POSITION_SL);
      double desired = direction > 0 ? opened + lockedProfit : opened - lockedProfit;
      int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
      desired = NormalizeDouble(desired, digits);
      if(direction > 0 && currentStop > 0 && desired <= currentStop + _Point * 0.5) continue;
      if(direction < 0 && currentStop > 0 && desired >= currentStop - _Point * 0.5) continue;

      double minDistance = MinStopDistance();
      if(direction > 0 && desired > bid - minDistance) continue;
      if(direction < 0 && desired < ask + minDistance) continue;
      if(TimeCurrent() - maps[i].lastModify < InpMinModifyIntervalSec) continue;

      maps[i].lastModify = TimeCurrent();
      double currentTP = PositionGetDouble(POSITION_TP);
      if(!trade.PositionModify(ticket, desired, currentTP) ||
         (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_NO_CHANGES))
      {
         PrintFormat("移动止损失败，接收端订单=%I64u，retcode=%u，%s",
                     ticket, trade.ResultRetcode(), trade.ResultRetcodeDescription());
         continue;
      }
      PrintFormat("移动止损：接收端订单=%I64u，最高盈利=%.2f，锁定盈利=%.2f",
                  ticket, highestProfit, lockedProfit);
   }
}

int OnInit()
{
   if(StringLen(InpChannel) < 1 || InpTimerMs < 20 ||
      InpSlippagePts < 0 || InpMaxSpreadUSD < 0 || InpInitialStopUSD <= 0 ||
      InpTrailTriggerUSD < 0 || InpTrailFirstLockUSD < 0 || InpTrailStepUSD <= 0 ||
      InpMinModifyIntervalSec < 0 || InpOpenRetrySec < 1 || InpCloseRetrySec < 1 ||
      InpOpenConfirmSec < 3 || InpTrendBlockMin < 0 || InpTrendBlockMin > 100 ||
      InpTrendLookback < 20 || InpBBWPeriod < 2 || InpBBWDeviation <= 0 || InpERLength < 2)
   {
      Print("参数错误，请检查通信、止损、重试间隔和趋势屏蔽参数。");
      return INIT_PARAMETERS_INCORRECT;
   }
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Print("接收端必须使用对冲（Hedging）账户，净额账户不支持多单独立映射。");
      return INIT_FAILED;
   }

   // 同一终端内禁止同频道、同账号、同品种的第二个接收端实例，防止映射文件互相覆盖。
   instanceLockName = StringFormat("RECV_LOCK_%s_%I64d_%s", InpChannel,
                                   AccountInfoInteger(ACCOUNT_LOGIN), _Symbol);
   if(GlobalVariableCheck(instanceLockName))
   {
      Print("启动拒绝：本终端已存在相同频道、账号和品种的接收端实例。请先移除旧版或其他图表上的重复EA。");
      return INIT_FAILED;
   }
   GlobalVariableSet(instanceLockName, (double)TimeCurrent());
   instanceLockHeld = true;

   trade.SetExpertMagicNumber(InpMagicNum);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);
   receiverStart = TimeCurrent();
   mapFileName = StringFormat("%s_map_%I64d_%s.csv", InpChannel, AccountInfoInteger(ACCOUNT_LOGIN), _Symbol);
   LoadMaps();
   RecoverMappings();
   SaveMaps();
   if(!EventSetMillisecondTimer(InpTimerMs))
   {
      Print("毫秒定时器启动失败。");
      if(instanceLockHeld) GlobalVariableDel(instanceLockName);
      instanceLockHeld = false;
      return INIT_FAILED;
   }
   TrendRecalculate();
   ProcessSnapshot();
   ManageAllStops();
   SaveMaps();
   Print("反向接收端已启动。频道=", InpChannel, "，品种=", _Symbol, "，手数=跟随发送端。",
         InpUseTrendBlock ? "趋势屏蔽：开启；" + trendDetail : "趋势屏蔽：关闭。");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   SaveMaps();
   if(instanceLockHeld) GlobalVariableDel(instanceLockName);
   instanceLockHeld = false;
}

void OnTimer()
{
   ProcessSnapshot();
   ManageAllStops();
   SaveMaps();
}

void OnTick()
{
   ProcessSnapshot();
   ManageAllStops();
   SaveMaps();
}