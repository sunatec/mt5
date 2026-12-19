# Hyperliquid CopyTrader 部署步骤

这份文档讲的是 `hyperliquid_watchlist_v2/copytrader` 怎么部署到一台 Ubuntu VPS 上长期运行。

默认假设：

- 服务器系统是 Ubuntu 22.04 或相近版本
- 项目目录在 `/home/ubuntu/hl-monitor`
- 你已经有可用的 Hyperliquid 主账户
- 你已经创建了 API wallet

## 1. 先理解两个关键信息

部署前先把这两个概念分清。

### 1.1 `HL_ACCOUNT_ADDRESS`

这个值必须是：

- 你的主交易账户地址

不是：

- API wallet 地址

### 1.2 `HL_SECRET_KEY`

这个值必须是：

- API wallet 的私钥

不是：

- 主钱包私钥

这个脚本会实际下单，所以这里不能混。

## 2. 服务器准备

登录 Ubuntu：

```bash
ssh ubuntu@your-server-ip
```

更新基础环境并安装 Python：

```bash
sudo apt update
sudo apt install -y python3 python3-venv python3-pip
```

创建工作目录：

```bash
mkdir -p /home/ubuntu/hl-monitor
cd /home/ubuntu/hl-monitor
```

## 3. 上传项目文件

把你的仓库内容传到服务器。最简单的方式是从本地同步整个项目目录，或者至少同步 `hyperliquid_watchlist_v2`。

如果你在 Windows PowerShell，本地项目在 `D:\Workspace\mt5`，可以这样传：

```powershell
scp -r D:\Workspace\mt5\hyperliquid_watchlist_v2 ubuntu@your-server-ip:/home/ubuntu/hl-monitor/
```

上传后在服务器确认：

```bash
cd /home/ubuntu/hl-monitor
ls -l
ls -l /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader
```

## 4. 创建 Python 虚拟环境

在服务器执行：

```bash
cd /home/ubuntu/hl-monitor
python3 -m venv .venv
./.venv/bin/pip install --upgrade pip
./.venv/bin/pip install -r /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/requirements.txt
```

如果这里报缺依赖，先不要继续，先把安装问题解决。

## 5. 准备配置文件

复制示例配置：

```bash
cp /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.example.json \
   /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.json
```

编辑配置：

```bash
nano /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.json
```

至少需要改这些值。

### 5.1 `targets_file`

改成服务器上的目标地址文件，例如：

```json
"targets_file": "/home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/output/hyperliquid_addresses.watchlist.txt"
```

如果你还没生成 watchlist，也可以先手工准备一个地址文件，每行一个地址。

### 5.2 `state_file`

建议保持在项目目录内，例如：

```json
"state_file": "/home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/state.json"
```

这个文件用于保存上一次轮询到的目标仓位快照。

### 5.3 `execution`

这是最重要的部分。

常见两种模式：

- `fixed_notional`
  目标每发生一次有效动作，你的账户按固定美元名义金额响应。
- `proportional`
  按目标账户和你账户的净值比例同步仓位。

如果你刚开始跑，建议先用：

```json
"mode": "fixed_notional",
"fixed_notional_usd": 300,
"min_notional_usd": 100,
"max_notional_usd": 1000,
"max_total_exposure_usd": 3000
```

先保守一点，不要一开始就给很大敞口。

### 5.4 `filters`

建议至少先限制交易币种：

```json
"allowed_coins": ["BTC", "ETH", "SOL"]
```

另一个关键项是：

```json
"min_target_position_change_usd": 1000
```

它表示目标地址仓位变化至少达到这个美元值，才认为是有效信号。

### 5.5 `telegram`

如果要接 Telegram 通知：

```json
"enabled": true
```

并准备：

- `HL_TELEGRAM_BOT_TOKEN`
- `HL_TELEGRAM_CHAT_ID`

如果先不需要通知，就保持：

```json
"enabled": false
```

## 6. 准备环境变量

先在当前 SSH 会话里临时导出，方便测试：

```bash
export HL_ACCOUNT_ADDRESS=0xYOUR_MAIN_ACCOUNT
export HL_SECRET_KEY=0xYOUR_API_WALLET_PRIVATE_KEY
```

如果启用 Telegram，再补：

```bash
export HL_TELEGRAM_BOT_TOKEN=your_bot_token
export HL_TELEGRAM_CHAT_ID=your_chat_id
```

先确认变量已经存在：

```bash
echo $HL_ACCOUNT_ADDRESS
```

不要把私钥直接写进命令历史之外的公共文件。

## 7. 先准备目标地址文件

如果你已经跑过 watchlist 构建脚本，确认目标文件存在：

```bash
ls -l /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/output/hyperliquid_addresses.watchlist.txt
```

如果还没有，可以先手工建一个最小版本：

```bash
nano /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/output/hyperliquid_addresses.watchlist.txt
```

内容例如：

```text
0xa1b6d8efbcb2fb750a84dbc05649fa4968034f04
0x469e9a7f624b04c24f0e64edf8d8a277e6bf58a5
```

每行一个地址，允许带 `#` 注释行的最好先不要依赖，直接用纯地址最稳。

## 8. 首次测试只跑 dry-run

先不要直接实盘下单，先 dry-run：

```bash
cd /home/ubuntu/hl-monitor
./.venv/bin/python3 /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/main.py \
  --config /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.json \
  --dry-run \
  --once
```

你要关注三件事：

- 能不能正常启动
- 能不能读到目标地址文件
- 有没有报 SDK / 配置 / 环境变量错误

### 首次 dry-run 没有信号是正常的

这个脚本是基于“上一次快照”和“这一次快照”做差分。

第一次运行时通常只会建立基线状态：

- 读取目标账户当前仓位
- 写入 `state.json`
- 不一定有交易动作

这不是故障。

## 9. 第二次 dry-run 再看是否能检测变化

等目标地址有仓位变化后，再执行一次：

```bash
./.venv/bin/python3 /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/main.py \
  --config /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.json \
  --dry-run \
  --once
```

如果出现类似 decision 输出，说明信号检测和仓位计算已经通了。

## 10. 小规模实盘测试

只有在 dry-run 结果符合预期时，才做实盘测试。

先把配置里的名义金额压小，然后运行一次真实下单：

```bash
./.venv/bin/python3 /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/main.py \
  --config /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.json \
  --once
```

重点检查：

- 是否真的下单
- 下单方向是否符合目标变化
- 下单规模是否符合 `fixed_notional_usd` 或 `copy_ratio`

如果这一步不对，不要立刻挂后台常驻。

## 11. 配置 systemd 常驻运行

复制 service 模板：

```bash
sudo cp /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/hyperliquid_copytrader.service.example \
  /etc/systemd/system/hyperliquid-copytrader.service
```

编辑 service：

```bash
sudo nano /etc/systemd/system/hyperliquid-copytrader.service
```

至少确认这些项：

- `WorkingDirectory=/home/ubuntu/hl-monitor`
- `ExecStart=/home/ubuntu/hl-monitor/.venv/bin/python3 /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/main.py --config /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.json`
- `Environment=HL_ACCOUNT_ADDRESS=...`
- `Environment=HL_SECRET_KEY=...`

如果启用 Telegram，再补：

- `Environment=HL_TELEGRAM_BOT_TOKEN=...`
- `Environment=HL_TELEGRAM_CHAT_ID=...`

更稳妥的做法是把敏感变量放到单独环境文件，例如 `/home/ubuntu/hl-monitor/.copytrader.env`，然后在 service 里写：

```ini
EnvironmentFile=/home/ubuntu/hl-monitor/.copytrader.env
```

这样比把私钥直接写在 service 里更可控。

## 12. 启动服务

```bash
sudo systemctl daemon-reload
sudo systemctl enable hyperliquid-copytrader
sudo systemctl start hyperliquid-copytrader
```

检查状态：

```bash
sudo systemctl status hyperliquid-copytrader
```

实时看日志：

```bash
sudo journalctl -u hyperliquid-copytrader -f
```

## 13. 日常运维命令

```bash
sudo systemctl restart hyperliquid-copytrader
sudo systemctl stop hyperliquid-copytrader
sudo systemctl start hyperliquid-copytrader
sudo systemctl status hyperliquid-copytrader
sudo journalctl -u hyperliquid-copytrader -n 100 --no-pager
```

## 14. 这个跟单脚本实际怎么工作

理解部署之前，最好知道它不是“直接跟单别人的订单流”，而是：

1. 周期性读取目标地址列表
2. 抓每个目标账户当前仓位快照
3. 和上一次状态做对比
4. 检测 `open / close / increase / decrease / flip`
5. 再按你的配置决定 follower 应该调整到什么仓位
6. 最后下 `market_open` 或 `market_close`

这意味着：

- 不是 tick 级复制
- 有轮询延迟
- 首轮不会补历史动作
- 高频账户可能不适合这个实现

## 15. 常见问题

### 15.1 启动就报 `Missing required environment variable`

说明这些变量没配好：

- `HL_ACCOUNT_ADDRESS`
- `HL_SECRET_KEY`

如果 Telegram 开启了，还要检查：

- `HL_TELEGRAM_BOT_TOKEN`
- `HL_TELEGRAM_CHAT_ID`

### 15.2 提示 `No target addresses found`

说明 `targets_file` 路径不对，或者目标文件是空的。

### 15.3 没有任何交易动作

先确认是不是以下原因：

- 第一次运行，只建立基线
- 目标仓位变化没超过 `min_target_position_change_usd`
- 目标角色被 `ignore_vaults` / `ignore_subaccounts` 过滤了
- 币种不在 `allowed_coins` 里
- 调整后的仓位变化没超过 `min_notional_usd`

### 15.4 下单方向不符合预期

先不要继续放大资金，回头检查：

- `fixed_notional` 还是 `proportional`
- `copy_ratio`
- `min_target_position_change_usd`
- `allowed_coins`
- `state.json` 是否是旧状态残留

如果状态明显不可信，可以在停服务后备份并删除旧的 `state.json`，再重新建立基线。

## 16. 推荐的上线顺序

建议按这个顺序走：

1. 本地看懂配置
2. VPS 装依赖
3. 上传代码
4. 准备 targets 文件
5. `--dry-run --once`
6. 第二次 `--dry-run --once`
7. 小资金 `--once`
8. 挂到 systemd

一句话说，先把“信号检测对不对”跑通，再让它“持续自动下单”。
