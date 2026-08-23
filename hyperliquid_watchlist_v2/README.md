# Hyperliquid Watchlist V2 说明

这是一个独立于旧版 `hyperliquid/` 工具链的新版地址发现与 watchlist 流程。

它的目标不是做“大而全”的筛选，而是生成一份更适合持续跟踪、监控、复制交易的地址名单。

## 目录结构

当前 `hyperliquid_watchlist_v2/` 主要分成几块：

- `api.py`：官方 Hyperliquid HTTP 客户端
- `discovery.py`：候选地址发现逻辑
- `scoring.py`：候选地址评分逻辑
- `watchlist.py`：最终名单筛选与输出
- `build_watchlist.py`：watchlist 构建入口
- `export_history.py`：导出单地址成交、动作、汇总
- `settings.py`：参数与配置加载
- `models.py`：数据结构
- `seeds.txt`：默认种子地址文件
- `config.example.json`：示例配置
- `docs/`：中文逻辑文档
- `local/`：本机专用配置和状态
- `output/`：watchlist 和历史导出结果
- `copytrader/`：复制交易模块

## 适用场景

这一套更适合下面几类工作：

- 从官方 vault、leaderboard 自动发现候选地址
- 生成一份更小、更可监控的 watchlist
- 导出某个地址的成交历史和动作轨迹
- 把 watchlist 接给 copytrader 或外部监控程序

如果你只是做旧版那种“批量打分筛 final20”，可以继续用根目录的：

- `hyperliquid_smart_money.py`
- `hyperliquid_watchlist_builder.py`
- `hyperliquid_monitor.py`

## Watchlist 构建流程

V2 的大致流程是：

1. 从 `seeds.txt` 或配置文件中的种子地址开始
2. 通过官方接口确认地址角色
3. 从 vault 继续展开 leader 和 related vault
4. 从官方 leaderboard 拉一批额外候选
5. 合并去重
6. 对候选地址按可监控性做评分
7. 输出较小的一份 watchlist

## 运行方式

### 直接运行

```powershell
python .\hyperliquid_watchlist_v2\build_watchlist.py
```

### 使用配置文件运行

```powershell
python .\hyperliquid_watchlist_v2\build_watchlist.py --config .\hyperliquid_watchlist_v2\config.example.json
```

## 配置文件说明

示例配置文件：

- `hyperliquid_watchlist_v2/config.example.json`

当前默认配置大意如下：

- `seed_file`：种子地址文件
- `days`：评分时回看多少天成交
- `timeout`：请求超时
- `pause`：请求间隔
- `max_retries`：最大重试次数
- `retry_backoff`：指数退避基准秒数
- `min_account_value`：最低净值
- `max_drawdown`：最大 30 天回撤
- `max_leverage`：最大杠杆
- `max_positions`：最大同时持仓数
- `min_score`：最低评分
- `min_fills`：最少成交数
- `min_active_days`：最少活跃天数
- `min_win_rate`：最低胜率
- `max_fee_to_volume`：手续费占成交额比例上限
- `discover_limit`：最多扩展多少个种子地址
- `leaderboard_limit`：最多拉多少个 leaderboard 地址
- `include_related_vaults`：是否纳入相关 vault
- `include_vaults`：最终是否允许保留 vault
- `include_subaccounts`：最终是否允许保留 subaccount
- `max_watchlist`：最终名单最大数量
- `output_file`：watchlist 输出文件

## 主要输入输出

### 输入

- `hyperliquid_watchlist_v2/seeds.txt`
- `hyperliquid_watchlist_v2/config.example.json`

### 输出

- `hyperliquid_watchlist_v2/output/hyperliquid_addresses.watchlist.txt`

这个输出文件就是后续监控或复制交易最常用的输入文件。

## 常用命令示例

### 用默认配置构建 watchlist

```powershell
python .\hyperliquid_watchlist_v2\build_watchlist.py
```

### 指定配置文件构建

```powershell
python .\hyperliquid_watchlist_v2\build_watchlist.py --config .\hyperliquid_watchlist_v2\config.example.json
```

### 常见参数方式

```powershell
python .\hyperliquid_watchlist_v2\build_watchlist.py `
  --seed-file .\hyperliquid_watchlist_v2\seeds.txt `
  --days 30 `
  --discover-limit 20 `
  --leaderboard-limit 80 `
  --min-account-value 20000 `
  --max-drawdown 0.20 `
  --max-leverage 3 `
  --max-positions 10 `
  --min-score 65 `
  --max-watchlist 30 `
  --output-file .\hyperliquid_watchlist_v2\output\hyperliquid_addresses.watchlist.txt
```

## 历史导出

`export_history.py` 用来导出单个地址的成交、动作和汇总信息。

### 作用

它会输出：

- 成交明细
- 推断出的开仓 / 加仓 / 减仓 / 平仓 / 翻仓动作
- 按币种汇总的盈亏与手续费
- JSON 汇总文件

### 运行示例

```powershell
python .\hyperliquid_watchlist_v2\export_history.py `
  --address 0xa1b6d8efbcb2fb750a84dbc05649fa4968034f04 `
  --days 90
```

### 输出文件

默认会写到：

- `output/history/<address>.fills.csv`
- `output/history/<address>.actions.csv`
- `output/history/<address>.summary.csv`
- `output/history/<address>.export.json`

## docs 目录

这两个文档是流程级说明：

- `docs/discovery_logic.md`：地址发现逻辑
- `docs/export_history_logic.md`：历史导出逻辑

如果你要改候选扩展规则、leaderboard 逻辑、动作推断口径，先看这里会更快。

## copytrader 目录

`copytrader/` 是独立的复制交易模块，不是 watchlist 构建流程本身。

它大致包含：

- `main.py`：入口
- `settings.py`：配置读取
- `runtime.py`：信号检测、仓位计算、下单执行
- `models.py`：数据结构
- `utils.py`：辅助函数
- `requirements.txt`：依赖
- `config.example.json`：示例配置
- `README.md`：复制交易说明

本地状态和本机专用配置已经整理到：

- `hyperliquid_watchlist_v2/local/copytrader/`

包括：

- `config.windows.local.json`
- `state.json`
- `state.windows.local.json`

## 建议使用方式

如果你的目标是“先找到一批值得观察的地址，再做后续动作”，建议流程是：

1. 用 `build_watchlist.py` 生成 watchlist
2. 用 `export_history.py` 抽查几个重点地址
3. 如果确认这批地址风格稳定，再接到 `copytrader/` 或你自己的 monitor

如果你的目标是“先跑一版实用名单”，优先改这些参数：

- `min_account_value`
- `max_drawdown`
- `max_leverage`
- `min_score`
- `max_watchlist`
- `leaderboard_limit`

## 当前目录里的特殊项

- `output/history_verify/`：看起来是人工比对或校验产物，不属于主流程输出
- `local/`：只放本机专用文件，不建议提交生产配置到这里

如果后面还要继续整理，`history_verify/` 可以再单独归类成更明确的验证目录。 
