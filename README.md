# mt5 工作区说明

这个仓库现在分成 5 个主要区域：

- `src/mq5/`：MT5 的 `.mq5` 源码
- `src/hyper/`：旧版 Hyperliquid 工具、地址文件、输出、配置
- `hyperliquid_watchlist_v2/`：新版 watchlist / copytrader 独立方案
- `src/weibo/`：Weibo 同步到 Obsidian 的脚本、配置和调试文件
- `scripts/`：临时工具脚本

入口脚本和真实实现都放在对应子目录里，例如：

- `src/hyper/hyperliquid_smart_money.py`
- `src/hyper/hyperliquid_monitor.py`
- `src/hyper/hyperliquid_watchlist_builder.py`
- `src/weibo/weibo_obsidian_sync.py`

这些脚本可以直接执行，同目录下的 `*_impl.py` 是真实实现。

## 目录结构

### MT5

- `src/mq5/`：EA 和一次性脚本

### Hyperliquid 旧版工具

- `src/hyper/*_impl.py`：真实实现
- `src/hyper/`：地址文件、运行结果、状态文件、示例配置、service 文件、笔记快照

### Hyperliquid v2

- `hyperliquid_watchlist_v2/`：独立的 v2 流程
- `hyperliquid_watchlist_v2/docs/`：v2 说明文档
- `hyperliquid_watchlist_v2/local/`：本机专用配置和状态
- `hyperliquid_watchlist_v2/output/`：v2 输出结果

### Weibo

- `src/weibo/weibo_obsidian_config.example.json`：示例配置
- `src/weibo/weibo_obsidian_config.json`：本地实际配置

## Weibo 同步到 Obsidian

### 作用

`src/weibo/weibo_obsidian_sync.py` 会复用你已经登录的 Weibo 浏览器会话，抓取可见微博内容，并写入 Obsidian 笔记。

主要能力：

- 复用已登录会话
- 抓取微博列表中的可见内容
- 按日期回填
- 把图片保存到 Obsidian 附件目录
- 把新内容追加到指定 Markdown 文件

### 依赖安装

先安装 Python 3.11+，再安装 Playwright：

```powershell
pip install playwright
playwright install chromium
```

### 配置

把示例配置复制成正式配置：

```powershell
Copy-Item .\src\weibo\weibo_obsidian_config.example.json .\src\weibo\weibo_obsidian_config.json
```

需要重点填写这些字段：

- `blogger_url`：微博博主页面，例如 `https://m.weibo.cn/u/<uid>`
- `profile_dir`：浏览器登录态目录
- `state_file`：去重状态文件
- `note.vault_root`：Obsidian 仓库目录
- `note.mode`：`fixed` 或 `daily`

### 常用命令

首次登录：

```powershell
python .\src\weibo\weibo_obsidian_sync.py --login
```

执行一次同步：

```powershell
python .\src\weibo\weibo_obsidian_sync.py
```

同步指定日期：

```powershell
python .\src\weibo\weibo_obsidian_sync.py --date 2026-04-20
```

忽略状态文件，回填某一天：

```powershell
python .\src\weibo\weibo_obsidian_sync.py --date 2026-04-20 --ignore-state
```

可视化调试：

```powershell
python .\src\weibo\weibo_obsidian_sync.py --visible --date 2026-04-20 --ignore-state --debug
```

### 说明

- 这个脚本只能抓到你当前登录账号本来就能看到的内容
- 如果目标日期太老，页面没滚到那一天，就不会被抓到
- 如果 Weibo 改了接口或登录态过期，需要重新执行 `--login`

## Hyperliquid Smart Money 筛选

### 作用

`src/hyper/hyperliquid_smart_money.py` 用 Hyperliquid 官方公开接口筛选地址，输出一批更像“聪明钱”的账户。

主要会读取：

- `userRole`
- `portfolio`
- `clearinghouseState`
- `userFillsByTime`

主要会评估：

- 净值
- 回撤
- 杠杆
- 盈亏
- 胜率
- 手续费占成交额比例

### 输入输出

常用输入文件：

- `src/hyper/hyperliquid_addresses.example.txt`
- `src/hyper/hyperliquid_addresses.official20.txt`

常用输出文件：

- `src/hyper/smart_money.csv`
- `src/hyper/failed_addresses.csv`
- `src/hyper/hyperliquid_discovered.txt`
- `src/hyper/hyperliquid_discovered.csv`
- `src/hyper/hyperliquid_addresses.final20.txt`
- `src/hyper/hyperliquid_final20.csv`

### 快速开始

把地址放进：

- `src/hyper/hyperliquid_addresses.example.txt`

然后执行：

```powershell
python .\src\hyper\hyperliquid_smart_money.py --days 30
```

### 常用参数

- `--show-all`：显示所有分析结果，包括失败项
- `--include-vaults`：保留 `vault` 地址
- `--include-subaccounts`：保留 `subaccount` 地址
- `--min-account-value 20000`
- `--max-drawdown 0.18`
- `--max-leverage 3`
- `--ignore-leverage-score`：杠杆不参与评分，但仍保留 `--max-leverage` 硬过滤
- `--max-positions 10`
- `--pause 1.0`
- `--max-retries 6`
- `--retry-backoff 3`

### 示例：普通筛选--hyperliquid_addresses.example.txt地址评分

python .\src\hyper\hyperliquid_smart_money.py `
  --addresses-file .\src\hyper\hyperliquid_addresses.example.txt `
  --days 30 `
  --min-account-value 20000 `
  --max-drawdown 0.18 `
  --max-leverage 3 `
  --ignore-leverage-score `
  --max-positions 10 `
  --pause 1.0 `
  --max-retries 6 `
  --retry-backoff 3 `
  --include-vaults `
  --csv-out .\src\hyper\smart_money.csv `
  --failed-out .\src\hyper\failed_addresses.csv
```

### 示例：先发现候选池

```powershell
python' .\src\hyper\hyperliquid_smart_money.py `
  --discover-pool `
  --discover-seed-file .\src\hyper\hyperliquid_addresses.official20.txt `
  --discover-include-leaders `
  --discover-include-related-vaults `
  --discover-limit 20 `
  --discover-leaderboard-limit 200 `
  --min-account-value 20000 `
  --pause 1.0 `
  --max-retries 6 `
  --retry-backoff 3 `
  --discover-out .\src\hyper\hyperliquid_discovered.txt `
  --discover-csv-out .\src\hyper\hyperliquid_discovered.csv `
  --failed-out .\src\hyper\hyperliquid_discover_failed.csv
```

### 示例：一条命令直接产出 final20

```powershell
python .\src\hyper\hyperliquid_smart_money.py `
  --discover-pool `
  --discover-seed-file .\src\hyper\hyperliquid_addresses.official20.txt `
  --discover-include-leaders `
  --discover-include-related-vaults `
  --discover-limit 20 `
  --discover-leaderboard-limit 50 `
  --include-vaults `
  --min-account-value 20000 `
  --max-drawdown 0.18 `
  --max-leverage 3 `
  --ignore-leverage-score `
  --max-positions 10 `
  --min-score 60 `
  --days 30 `
  --pause 1.0 `
  --max-retries 6 `
  --retry-backoff 3 `
  --auto-final `
  --auto-final-count 20 `
  --discover-out .\src\hyper\hyperliquid_discovered.txt `
  --discover-csv-out .\src\hyper\hyperliquid_discovered.csv `
  --final-out .\src\hyper\hyperliquid_addresses.final20.txt `
  --final-csv-out .\src\hyper\hyperliquid_final20.csv `
  --failed-out .\src\hyper\hyperliquid_final20_failed.csv
```

### 参数理解

- `--discover-pool`：先从官方 vault 和 leaderboard 自动发现候选地址
- `--discover-seed-file`：第一批种子地址文件
- `--discover-include-leaders`：把 vault leader 地址也加入候选池
- `--discover-include-related-vaults`：把相关 vault 地址也加入候选池
- `--discover-limit`：最多扩展多少个种子地址
- `--discover-leaderboard-limit`：额外抓多少个 leaderboard 地址
- `--auto-final`：发现候选池后继续自动分析、过滤、输出最终名单
- `--auto-final-count`：最终名单最多保留多少个地址

### 常见输出文件说明

- `hyperliquid_discovered.txt`：第一层候选池
- `hyperliquid_discovered.csv`：候选池详细信息
- `hyperliquid_addresses.final20.txt`：最终地址名单
- `hyperliquid_final20.csv`：最终评分明细
- `hyperliquid_final20_failed.csv`：失败地址和失败阶段

## Hyperliquid Watchlist Builder

### 作用

`src/hyper/hyperliquid_watchlist_builder.py` 用来生成更适合实时跟踪的 watchlist。

它会：

- 从 seed vault、vault leader、related vault、leaderboard 发现候选地址
- 再次调用官方接口做质量筛选
- 输出更小、更适合监控的地址列表

### 相关文件

- 入口：`src/hyper/hyperliquid_watchlist_builder.py`
- 配置：`src/hyper/hyperliquid_watchlist_config.example.json`
- 默认输出：`src/hyper/hyperliquid_addresses.watchlist.txt`

### 快速开始

```powershell
python .\src\hyper\hyperliquid_watchlist_builder.py
```

使用 JSON 配置：

```powershell
python .\src\hyper\hyperliquid_watchlist_builder.py --config .\src\hyper\hyperliquid_watchlist_config.example.json
```

### 示例

```powershell
python' .\src\hyper\hyperliquid_watchlist_builder.py `
  --seed-file .\src\hyper\hyperliquid_addresses.official20.txt `
  --discover-limit 20 `
  --discover-leaderboard-limit 100 `
  --min-account-value 30000 `
  --max-drawdown 0.18 `
  --max-leverage 2.5 `
  --max-positions 8 `
  --min-score 70 `
  --min-fills 30 `
  --min-active-days 7 `
  --min-win-rate 0.52 `
  --max-watchlist 25 `
  --watchlist-out .\src\hyper\hyperliquid_addresses.watchlist.txt `
  --csv-out .\src\hyper\hyperliquid_watchlist.csv `
  --json-out .\src\hyper\hyperliquid_watchlist.json `
  --failed-out .\src\hyper\hyperliquid_watchlist_failed.csv
```

把 watchlist 交给 monitor：

```powershell
python .\src\hyper\hyperliquid_monitor.py `
  --addresses-file .\src\hyper\hyperliquid_addresses.watchlist.txt `
  --config .\src\hyper\hyperliquid_monitor_config.example.json
```

## Hyperliquid Monitor

### 作用

`src/hyper/hyperliquid_monitor.py` 会轮询 Hyperliquid 地址列表，把新成交和仓位变化推送到 Telegram / 飞书。

主要行为：

- 首次运行只建立基线，不回推历史成交
- 后续只推送新增成交和仓位变化
- 每轮都会重新读取地址文件，所以更新 watchlist 后不需要重启服务

### 相关文件

- 入口：`src/hyper/hyperliquid_monitor.py`
- 配置：`src/hyper/hyperliquid_monitor_config.example.json`
- service 模板：`src/hyper/hyperliquid_monitor.service.example`
- 常用地址文件：`src/hyper/hyperliquid_addresses.final20.txt`
- 常用状态文件：`src/hyper/hyperliquid_monitor_state.json`

### 配置示例

```json
{
  "addresses_file": "./src/hyper/hyperliquid_addresses.final20.txt",
  "state_file": "./src/hyper/hyperliquid_monitor_state.json",
  "poll_seconds": 30,
  "fills_lookback_minutes": 720,
  "fill_overlap_seconds": 60,
  "timezone": "Asia/Shanghai",
  "heartbeat_hours": 12,
  "telegram_bot_token": "",
  "telegram_chat_id": "",
  "feishu_webhook": ""
}
```

### 关键配置解释

- `addresses_file`：监听地址文件
- `state_file`：本地状态文件，用于去重和仓位跟踪
- `poll_seconds`：轮询间隔
- `fills_lookback_minutes`：单次补抓成交的最大回看窗口
- `fill_overlap_seconds`：每次抓成交时向前重叠一点时间，减少边界漏单
- `heartbeat_hours`：多久发一次心跳消息
- `telegram_bot_token` / `telegram_chat_id`：Telegram 参数
- `feishu_webhook`：飞书机器人 webhook

### 本地测试一轮

```powershell
pytho .\src\hyper\hyperliquid_monitor.py `
  --config .\src\hyper\hyperliquid_monitor_config.example.json `
  --once `
  --notify-startup
```

### Ubuntu 部署

1. 上传这些文件（入口脚本依赖同目录的 `*_impl.py`，直接整个目录上传最省事）：

- `src/hyper/hyperliquid_monitor.py`
- `src/hyper/hyperliquid_smart_money.py`
- `src/hyper/monitor_impl.py`
- `src/hyper/smart_money_impl.py`
- `src/hyper/hyperliquid_addresses.final20.txt`
- `src/hyper/hyperliquid_monitor_config.example.json`

2. 复制配置：

```bash
cp src/hyper/hyperliquid_monitor_config.example.json hyperliquid_monitor_config.json
```

3. 编辑 `hyperliquid_monitor_config.json`，填入：

- `telegram_bot_token`
- `telegram_chat_id`
- `feishu_webhook`

如果要把不同地址文件发到同一个 Telegram 群组里的不同话题，可以改用 `address_routes`：

```json
{
  "telegram_bot_token": "<token>",
  "state_file": "./src/hyper/hyperliquid_monitor_state.json",
  "address_routes": [
    {
      "name": "topic-a",
      "addresses_file": "./src/hyper/hyperliquid_addresses.watchlist_a.txt",
      "telegram_chat_id": "-1001234567890",
      "telegram_message_thread_id": 101
    },
    {
      "name": "topic-b",
      "addresses_file": "./src/hyper/hyperliquid_addresses.watchlist_b.txt",
      "telegram_chat_id": "-1001234567890",
      "telegram_message_thread_id": 102
    }
  ]
}
```

`telegram_message_thread_id` 就是 Telegram 群组话题的 topic id。每个 `addresses_file` 会独立轮询，并把通知发到对应的话题。

4. 测试一轮：

```bash
python3 hyperliquid_monitor.py --config ./hyperliquid_monitor_config.json --once --notify-startup
```

5. 安装 systemd 服务：

```bash
sudo cp src/hyper/hyperliquid_monitor.service.example /etc/systemd/system/hyperliquid-monitor.service
sudo systemctl daemon-reload
sudo systemctl enable hyperliquid-monitor
sudo systemctl start hyperliquid-monitor
sudo systemctl status hyperliquid-monitor
```

常用服务命令：

```bash
sudo journalctl -u hyperliquid-monitor -f
sudo systemctl restart hyperliquid-monitor
sudo systemctl stop hyperliquid-monitor
```

### 直接命令方式

```bash
python3 hyperliquid_monitor.py \
  --addresses-file ./src/hyper/hyperliquid_addresses.final20.txt \
  --state-file ./src/hyper/hyperliquid_monitor_state.json \
  --poll-seconds 30 \
  --telegram-bot-token "<token>" \
  --telegram-chat-id "<chat_id>" \
  --feishu-webhook "<webhook>"
```

### 可选参数

- `--notify-errors`：请求报错时也推送通知
- `--no-fill-alerts`：不看成交，只看仓位变化
- `--no-position-alerts`：不看仓位变化，只看成交
- `--once`：只跑一轮，适合测试

## 其他说明

### `find_hyperliquid_address.py`

根目录这个脚本只是兼容入口，真实脚本在：

- `scripts/find_hyperliquid_address.py`

### Python 解释器

当前这个工作区里，直接 `python` 命令不一定可用。已经验证可用的解释器路径是：

```powershell
C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe
```

如果你发现 `python .\xxx.py` 跑不起来，优先改用上面的完整路径。
