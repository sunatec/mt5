# hl_scanner

从 Hyperliquid 自动发现进攻型交易地址，输出跟单列表。

基于官方 [hyperliquid-python-sdk](https://github.com/hyperliquid-dex/hyperliquid-python-sdk)。

## 安装

```bash
pip install -r hl_scanner/requirements.txt
```

依赖：`hyperliquid-python-sdk` `requests` `beautifulsoup4` `lxml`

## 一键使用

```bash
python hl_scanner/main.py run --apikey YOUR_ARBISCAN_KEY
```

一条命令完成：**链上发现地址 → 批量评分 → 输出跟单 CSV**。

Arbiscan API Key 免费获取：https://arbiscan.io/register （30 秒，复制即用）

```
============================================================
  hl_scanner — Auto Pipeline
============================================================

[1/3] Discovering addresses...
  [*] Scanning recent USDC transfers to locate HL bridge...
  [+] Auto-detected HL bridge: 0x2df1...b08d (234 unique depositors)
  [+] Total unique depositors found: 487

[2/3] Scoring 487 addresses (batch=50, workers=15)...
  [1/10] Querying 50 addresses... done (3.2s, 43 scored so far)
  [2/10] Querying 50 addresses... done (2.8s, 89 scored so far)
  ...

[3/3] Done. Watchlist -> hl_scanner\data\watchlist.csv
```

## 工作原理

### 地址来源

`run` 命令自动从 **Arbitrum 链上数据** 发现地址：

```
Arbiscan 查询 USDC 转账 → 自动定位 HL 入金桥 → 提取所有入金地址
```

无需手动找地址。也可混合其他来源：

```bash
# 同时从文件导入
python hl_scanner/main.py run --apikey YOUR_KEY --file addresses.txt

# 追加指定地址
python hl_scanner/main.py run --apikey YOUR_KEY --addresses 0xabc...,0xdef...

# 纯手动模式（不用 Arbiscan）
python hl_scanner/main.py run --no-arbiscan --file addresses.txt
```

> **注：** Hyperliquid 的 vault/leaderboard 数据不提供公开 REST API（只对已签名的前端 session 开放），故无法通过 API 直接拉取。链上扫描是目前唯一可靠的自动发现方式。

### 评分引擎

每个地址通过 HL 官方 SDK 拉取 `userFills` + `clearinghouseState`，计算 6 个维度：

| 维度 | 权重 | 含义 | 满分条件 |
|------|------|------|---------|
| `leverage` | 0.25 | 杠杆率（总头寸 / 净值） | ≥ 5x |
| `taker_ratio` | 0.20 | 吃单占比（crossed=true） | 100% 市价单 |
| `frequency` | 0.20 | 日均交易笔数 | ≥ 100 笔/天 |
| `direction` | 0.15 | 方向集中度 | 100% 单边 |
| `position_size` | 0.10 | 单币仓位 / 净值 | ≥ 50% |
| `holding_duration` | 0.10 | 平均持仓时长 | ≤ 1 分钟 |

并发：`ThreadPoolExecutor`，默认 15 个 worker，每 50 个地址一批。

### 输出

- **终端** — Top N 排行表
- **`hl_scanner/data/scores.json`** — 全部评分结果
- **`hl_scanner/data/watchlist.csv`** — Top N CSV

CSV 列：`address, total_score, leverage, taker_ratio, frequency, direction, holding_duration, position_size, win_rate, total_pnl, total_fills, account_value, current_leverage`

## 全部命令

### `run` — 全自动（推荐）

```bash
python hl_scanner/main.py run --apikey YOUR_KEY

选项:
  --apikey KEY        Arbiscan API Key
  --no-arbiscan       跳过链上发现
  --discover-limit N  最多发现 N 个地址（默认 500）
  --file PATH         同时从文件导入
  --addresses ADDRS   逗号分隔追加地址
  --limit N           最多评分 N 个地址
  --top N             输出 Top N（默认 20）
  --output PATH       CSV 输出路径
```

### `collect` — 收集地址

```bash
python hl_scanner/main.py collect --file addresses.txt
```

地址存在 `hl_scanner/data/addresses.json`，可累积。

### `score` — 评分已有地址

```bash
python hl_scanner/main.py score --top 20
python hl_scanner/main.py score --addresses 0xabc...,0xdef...
```

### 手动地址文件格式

根目录 `addresses.txt`（模板已提供）：

```
# 每行一个 0x 地址，去掉行首 # 即可生效
# 支持从任意文本中自动提取地址

0x1234567890abcdef1234567890abcdef12345678
0xabcdef1234567890abcdef1234567890abcdef12
```

手动地址来源：
- [HyperStats](https://hyperstats.info) — 浏览器打开，复制排行榜地址
- [HypurrScan](https://hypurrscan.io) — 聪明钱地址
- [Dedge](https://dedge.io) — 跟单排行榜
- Hyperliquid 前端交易记录
- Telegram Hyperliquid 相关频道

## 配置

`hl_scanner/config.py`：

| 参数 | 默认值 | 说明 |
|------|--------|------|
| `SCORE_WEIGHTS` | 见评分表 | 6 维度权重，按需调整 |
| `BATCH_SIZE` | 50 | 每批地址数，批次间暂停 |
| `BATCH_PAUSE` | 1.0s | 批次间隔 |
| `MAX_WORKERS` | 15 | 并发线程数 |
| `API_TIMEOUT` | 30s | 单次 HL API 超时 |
| `ARBISCAN_API_KEY` | `""` | 也可设环境变量 |
| `HL_BRIDGE_ADDRESS` | `""` | 入金桥地址，留空自动检测 |
| `ARBISCAN_MAX_ADDRESSES` | 500 | 最多发现地址数 |

环境变量方式：
```bash
# Windows PowerShell
$env:ARBISCAN_API_KEY = "your_key"
python hl_scanner/main.py run

# Linux / Mac
export ARBISCAN_API_KEY=your_key
python hl_scanner/main.py run
```

## 跟单工具对接

导出的 `watchlist.csv` 含完整地址，可直接导入：

| 工具 | 用途 |
|------|------|
| Dedge / pvp.trade | Hyperliquid 跟单 |
| Cielo / Breadcrumbs | 钱包监控 |
| HypurrScan | Watchlist 实时成交观察 |
