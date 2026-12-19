// ==================================================================
// MT5 反向跟单——模拟盘发送端（本机公共文件低延迟版）
// 只读取模拟仓，不发送任何交易订单。接收端需使用相同频道名称。
// 多终端必须运行在同一台电脑，并使用相同品种名称。
// ==================================================================
#property copyright "Research"
#property version   "1.10"
#property strict

input group "一、通信设置"
input string InpChannel          = "XAU_REVERSE_A"; // 频道名称（接收端必须完全相同）
input int    InpTimerMs          = 50;              // 仓位扫描间隔（毫秒，建议50～100）
input int    InpHeartbeatMs      = 1000;            // 无变化时的心跳发布间隔（毫秒）

input group "二、模拟仓监控范围"
input bool   InpOnlyChartSymbol  = true;            // 只监控当前图表品种
input long   InpMasterMagic      = -1;              // 模拟仓魔术号过滤（-1=全部，0=手工单）

string lastBody = "__UNINITIALIZED__";
ulong sequenceNo = 0;
uint lastHeartbeat = 0;
datetime lastErrorLog = 0;

int OnInit()
{
   if(StringLen(InpChannel) < 1 || InpTimerMs < 20 || InpHeartbeatMs < 200)
   {
      Print("参数错误：频道不能为空，扫描间隔至少20毫秒，心跳至少200毫秒。");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(!EventSetMillisecondTimer(InpTimerMs))
   {
      Print("毫秒定时器启动失败。");
      return INIT_FAILED;
   }
   PublishSnapshot();
   Print("模拟盘发送端已启动，只读仓位，不交易。频道=", InpChannel);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
}

void LogFileError(const string action)
{
   if(TimeCurrent() == lastErrorLog) return;
   lastErrorLog = TimeCurrent();
   PrintFormat("发送端%s失败，错误码=%d。将在下个扫描周期重试。", action, GetLastError());
}

void PublishSnapshot()
{
   string body = "";
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      string symbol = PositionGetString(POSITION_SYMBOL);
      if(InpOnlyChartSymbol && symbol != _Symbol) continue;
      long magic = PositionGetInteger(POSITION_MAGIC);
      if(InpMasterMagic >= 0 && magic != InpMasterMagic) continue;
      int direction = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
      datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
      double lots = PositionGetDouble(POSITION_VOLUME);
      body += StringFormat("P;%I64u;%s;%d;%I64d;%.8f\r\n", ticket, symbol, direction, opened, lots);
      count++;
   }

   uint nowMs = GetTickCount();
   bool heartbeat = nowMs - lastHeartbeat >= (uint)InpHeartbeatMs;
   if(body == lastBody && !heartbeat) return;

   string finalName = InpChannel + "_snapshot.csv";
   string tempName = InpChannel + "_snapshot.tmp";
   ResetLastError();
   int handle = FileOpen(tempName, FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ);
   if(handle == INVALID_HANDLE)
   {
      LogFileError("创建临时快照");
      return;
   }
   sequenceNo++;
   FileWriteString(handle, StringFormat("REV1;%I64u;%I64d;%d\r\n", sequenceNo, TimeCurrent(), count));
   FileWriteString(handle, body);
   FileWriteString(handle, "END\r\n");
   FileFlush(handle);
   FileClose(handle);

   ResetLastError();
   if(!FileMove(tempName, FILE_COMMON, finalName, FILE_COMMON | FILE_REWRITE))
   {
      LogFileError("替换公共快照");
      FileDelete(tempName, FILE_COMMON);
      return;
   }
   lastBody = body;
   lastHeartbeat = nowMs;
}

void OnTimer()
{
   PublishSnapshot();
}

void OnTick()
{
   PublishSnapshot();
}