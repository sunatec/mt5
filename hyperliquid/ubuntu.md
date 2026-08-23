# Hyperliquid Monitor 多话题版 VPS 部署

这份文档对应当前仓库里的新版 `hyperliquid_monitor.py`。

当前版本支持：

- 同一个 Telegram bot
- 同一个群里的多个话题
- 不同地址文件分别发送到不同话题
- 也支持不同地址文件发送到不同群

## 1. 部署思路

新版 monitor 的真实实现不在根目录脚本里，而在：

- `hyperliquid_monitor.py`
- `hyperliquid/tools/monitor_impl.py`

所以部署到 VPS 时，不能只上传根目录的单个脚本，至少要把：

- `hyperliquid_monitor.py`
- `hyperliquid/` 目录
- 你要监听的地址文件

一起传上去。

推荐部署目录：

```text
/home/ubuntu/hl-monitor
```

## 2. 推荐目录结构

部署完成后，VPS 上建议是这样：

```text
/home/ubuntu/hl-monitor/
  hyperliquid_monitor.py
  hyperliquid_monitor_config.json
  hyperliquid/
    config/
    tools/
    output/
      hyperliquid_addresses.watchlist_a.txt
      hyperliquid_addresses.watchlist_b.txt
      hyperliquid_monitor_state.json
```

## 3. 从 Windows 上传到 Ubuntu

假设：

- 服务器 IP：`54.65.35.84`
- SSH 用户：`ubuntu`
- 密钥文件：`C:\Users\Admin\.ssh\your-key.pem`
- 本地项目目录：`D:\Workspace\mt5`
- VPS 目录：`/home/ubuntu/hl-monitor`

先在 Windows PowerShell 进入项目目录：

```powershell
cd D:\Workspace\mt5
```

测试 SSH：

```powershell
ssh -i "$env:USERPROFILE\.ssh\your-key.pem" ubuntu@54.65.35.84
```

如果能登录，退出：

```powershell
exit
```

在 VPS 上创建目录：

```powershell
ssh -i "$env:USERPROFILE\.ssh\your-key.pem" ubuntu@54.65.35.84 "mkdir -p /home/ubuntu/hl-monitor"
ssh -i "$env:USERPROFILE\.ssh\your-key.pem" ubuntu@54.65.35.84 "mkdir -p /home/ubuntu/hl-monitor/hyperliquid/output"
```

上传入口脚本：

```powershell
scp -i "$env:USERPROFILE\.ssh\your-key.pem" .\hyperliquid_monitor.py ubuntu@54.65.35.84:/home/ubuntu/hl-monitor/
```

上传 `hyperliquid/` 目录：

```powershell
scp -r -i "$env:USERPROFILE\.ssh\your-key.pem" .\hyperliquid ubuntu@54.65.35.84:/home/ubuntu/hl-monitor/
```

如果你有多个地址文件，也确认它们已经在上传后的这些路径里，例如：

- `/home/ubuntu/hl-monitor/hyperliquid/output/hyperliquid_addresses.watchlist_a.txt`
- `/home/ubuntu/hl-monitor/hyperliquid/output/hyperliquid_addresses.watchlist_b.txt`

## 4. 登录 VPS

```bash
ssh -i ~/.ssh/your-key.pem ubuntu@54.65.35.84
cd /home/ubuntu/hl-monitor
ls -l
```

## 5. 确认 Python 3

```bash
python3 --version
```

如果没有：

```bash
sudo apt update
sudo apt install -y python3
```

## 6. 生成正式配置文件

复制示例配置：

```bash
cp /home/ubuntu/hl-monitor/hyperliquid/config/hyperliquid_monitor_config.example.json \
  /home/ubuntu/hl-monitor/hyperliquid_monitor_config.json
```

编辑配置：

```bash
nano /home/ubuntu/hl-monitor/hyperliquid_monitor_config.json
```

## 7. 多话题配置示例

如果你要把不同地址文件发到同一个群里的不同话题，可以这样写：

```json
{
  "state_file": "./hyperliquid/output/hyperliquid_monitor_state.json",
  "poll_seconds": 30,
  "fills_lookback_minutes": 720,
  "fill_overlap_seconds": 60,
  "timezone": "Asia/Shanghai",
  "heartbeat_hours": 12,
  "notify_startup": true,
  "notify_errors": false,
  "telegram_bot_token": "你的_bot_token",
  "feishu_webhook": "",
  "address_routes": [
    {
      "name": "zhuan",
      "addresses_file": "./hyperliquid/output/hyperliquid_addresses.watchlist_a.txt",
      "telegram_chat_id": "-1003935181671",
      "telegram_message_thread_id": 25
    },
    {
      "name": "fu",
      "addresses_file": "./hyperliquid/output/hyperliquid_addresses.watchlist_b.txt",
      "telegram_chat_id": "-1003935181671",
      "telegram_message_thread_id": 30
    }
  ]
}
```

说明：

- `telegram_bot_token`：全局只需要一份
- `address_routes`：每一项对应一个监听路由
- `addresses_file`：这个路由对应的地址文件
- `telegram_chat_id`：目标群 ID
- `telegram_message_thread_id`：目标话题 ID

如果是不同群，也可以直接给不同 route 填不同的 `telegram_chat_id`。

## 8. 单路由兼容方式

如果你暂时还不需要多话题，仍然可以保留旧配置方式：

```json
{
  "addresses_file": "./hyperliquid/output/hyperliquid_addresses.final20.txt",
  "state_file": "./hyperliquid/output/hyperliquid_monitor_state.json",
  "poll_seconds": 30,
  "telegram_bot_token": "你的_bot_token",
  "telegram_chat_id": "-1003935181671",
  "feishu_webhook": ""
}
```

但新版更推荐直接统一用 `address_routes`。

## 9. 先手工测试一轮

在 VPS 上运行：

```bash
cd /home/ubuntu/hl-monitor
python3 hyperliquid_monitor.py --config ./hyperliquid_monitor_config.json --once --notify-startup
```

正常时应满足：

- 终端没有 Python 语法错误
- 每个 route 都会向对应 Telegram 话题发送一条 startup 消息
- 如果当前没有新成交/仓位变化，程序也可以正常退出

## 10. 安装 systemd 服务

把 service 模板复制到 systemd：

```bash
sudo cp /home/ubuntu/hl-monitor/hyperliquid/config/hyperliquid_monitor.service.example \
  /etc/systemd/system/hyperliquid-monitor.service
```

重载并启动：

```bash
sudo systemctl daemon-reload
sudo systemctl enable hyperliquid-monitor
sudo systemctl restart hyperliquid-monitor
```

查看状态：

```bash
sudo systemctl status hyperliquid-monitor
```

## 11. 查看运行日志

```bash
sudo journalctl -u hyperliquid-monitor -f
```

常用命令：

```bash
sudo systemctl restart hyperliquid-monitor
sudo systemctl stop hyperliquid-monitor
sudo systemctl start hyperliquid-monitor
sudo systemctl status hyperliquid-monitor
sudo journalctl -u hyperliquid-monitor -f
```

## 12. 修改地址文件后是否要重启

通常不用。

当前 monitor 每轮都会重新读取地址文件，所以你只要更新：

- `/home/ubuntu/hl-monitor/hyperliquid/output/hyperliquid_addresses.watchlist_a.txt`
- `/home/ubuntu/hl-monitor/hyperliquid/output/hyperliquid_addresses.watchlist_b.txt`

程序下一轮就会读到。

如果你想稳一点，也可以手动重启：

```bash
sudo systemctl restart hyperliquid-monitor
```

## 13. 最小排错命令

如果服务启动失败，先跑这几条：

```bash
cd /home/ubuntu/hl-monitor
python3 hyperliquid_monitor.py --help
python3 hyperliquid_monitor.py --config ./hyperliquid_monitor_config.json --once
sudo journalctl -u hyperliquid-monitor -n 100 --no-pager
```

## 14. 常见问题

### 1. 只有一个话题收到消息

先检查：

- `address_routes` 是否写了多项
- 每项的 `addresses_file` 是否真实存在
- 每项的 `telegram_message_thread_id` 是否正确

### 2. bot 能发消息，但发不到某个话题

检查：

- `telegram_chat_id` 是否正确
- `telegram_message_thread_id` 是否是该群该话题的真实 ID
- 这个 bot 是否还在群里

### 3. 地址文件更新后没有生效

检查：

- VPS 上改的是不是程序实际读取的文件路径
- 配置里的 `addresses_file` 路径是否写对

### 4. 启动即报配置错误

新版 monitor 会校验：

- `address_routes` 必须是非空数组
- 每个 route 必须有 `addresses_file`

如果配置格式不对，程序会直接退出。

## 15. 推荐做法

生产环境建议：

- 用一个固定的 `hyperliquid_monitor_config.json`
- 所有路由都写在 `address_routes` 里
- 所有地址文件都放在 `hyperliquid/output/`
- 用 systemd 常驻运行

