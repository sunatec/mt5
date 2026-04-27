下面这套命令按顺序直接执行。假设：

云主机公网 IP：54.65.35.84
SSH 用户：ubuntu
你的密钥在 Windows：C:\Users\Admin\.ssh\your-key.pem
本地项目目录：D:\Workspace\mt5
服务器目录：/home/ubuntu/hl-monitor
先把下面 3 个值替换成你自己的：

your-key.pem
54.65.35.84
Telegram 参数 / 飞书 webhook
1. Windows 本地 PowerShell：进入项目目录

cd D:\Workspace\mt5
2. Windows 本地 PowerShell：先测试 SSH 能不能登录

ssh -i "$env:USERPROFILE\.ssh\your-key.pem" ubuntu@54.65.35.84
如果能进去，先退出：

exit
3. Windows 本地 PowerShell：在 Ubuntu 上创建目录

ssh -i "$env:USERPROFILE\.ssh\your-key.pem" ubuntu@54.65.35.84 "mkdir -p /home/ubuntu/hl-monitor"
4. Windows 本地 PowerShell：上传脚本和地址文件

scp -i "$env:USERPROFILE\.ssh\your-key.pem" .\hyperliquid_monitor.py ubuntu@54.65.35.84:/home/ubuntu/hl-monitor/
scp -i "$env:USERPROFILE\.ssh\your-key.pem" .\hyperliquid_smart_money.py ubuntu@54.65.35.84:/home/ubuntu/hl-monitor/
scp -i "$env:USERPROFILE\.ssh\your-key.pem" .\hyperliquid_addresses.final20.txt ubuntu@54.65.35.84:/home/ubuntu/hl-monitor/
scp -i "$env:USERPROFILE\.ssh\your-key.pem" .\hyperliquid_monitor_config.example.json ubuntu@54.65.35.84:/home/ubuntu/hl-monitor/
scp -i "$env:USERPROFILE\.ssh\your-key.pem" .\hyperliquid_monitor.service.example ubuntu@54.65.35.84:/home/ubuntu/hl-monitor/
5. Windows 本地 PowerShell：登录 Ubuntu

ssh -i "$env:USERPROFILE\.ssh\your-key.pem" ubuntu@54.65.35.84
6. Ubuntu：进入目录

cd /home/ubuntu/hl-monitor
ls -l
7. Ubuntu：确认 Python 3 可用

python3 --version
如果没有，再装：

sudo apt update
sudo apt install -y python3
8. Ubuntu：复制配置文件

cp hyperliquid_monitor_config.example.json hyperliquid_monitor_config.json
9. Ubuntu：编辑配置文件

nano hyperliquid_monitor_config.json
把里面至少改成这样：

{
  "addresses_file": "./hyperliquid_addresses.final20.txt",
  "state_file": "./hyperliquid_monitor_state.json",
  "poll_seconds": 30,
  "fills_lookback_minutes": 720,
  "fill_overlap_seconds": 60,
  "timezone": "Asia/Shanghai",
  "heartbeat_hours": 12,
  "notify_startup": true,
  "notify_errors": false,
  "telegram_bot_token": "你的telegram_bot_token",
  "telegram_chat_id": "你的telegram_chat_id",
  "feishu_webhook": "你的feishu_webhook"
}
保存退出：

Ctrl+O
回车
Ctrl+X
如果你暂时没有飞书 webhook，可以先留空：

"feishu_webhook": ""
10. Ubuntu：先跑一轮测试

python3 hyperliquid_monitor.py --config ./hyperliquid_monitor_config.json --once --notify-startup
正常的话：

终端不应该报 Python 语法错误
Telegram 应该能收到一条启动消息
如果地址有新变化，后续正式运行时才会继续推送
11. Ubuntu：安装 systemd 服务

sudo cp /home/ubuntu/hl-monitor/hyperliquid_monitor.service.example /etc/systemd/system/hyperliquid-monitor.service
sudo systemctl daemon-reload
sudo systemctl enable hyperliquid-monitor
sudo systemctl start hyperliquid-monitor
12. Ubuntu：检查服务状态

sudo systemctl status hyperliquid-monitor
13. Ubuntu：实时看日志

sudo journalctl -u hyperliquid-monitor -f
14. 后续常用命令

sudo systemctl restart hyperliquid-monitor
sudo systemctl stop hyperliquid-monitor
sudo systemctl start hyperliquid-monitor
sudo systemctl status hyperliquid-monitor
sudo journalctl -u hyperliquid-monitor -f
15. 如果你更新了地址文件
直接改这个文件就行：

nano /home/ubuntu/hl-monitor/hyperliquid_addresses.final20.txt
这个脚本每轮都会重新读取地址文件，所以通常不用重启服务。稳妥一点也可以重启：

sudo systemctl restart hyperliquid-monitor
最小排错命令
如果启动失败，先跑这 3 个：

cd /home/ubuntu/hl-monitor
python3 hyperliquid_monitor.py --help
python3 hyperliquid_monitor.py --config ./hyperliquid_monitor_config.json --once
sudo journalctl -u hyperliquid-monitor -n 100 --no-pager
如果你愿意，我下一步可以直接给你一份“可直接粘贴”的版本：

我把 IP、密钥文件名、Telegram 参数占位符都整理好
你只改 4 个值就能整套执行