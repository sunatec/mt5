# Hyperliquid Watchlist V2 历史导出说明

这份文档说明 `hyperliquid_watchlist_v2/export_history.py` 的作用、输入参数、输出文件和字段含义。

它不是用来筛地址的，而是针对单个地址做一次交易历史导出，方便你人工复盘、做二次分析，或者核对某个地址到底在交易什么。

## 1. 脚本目标

`export_history.py` 的目标是把一个 Hyperliquid 地址在指定回看窗口内的成交记录导出成几份结构化文件：

- 原始成交明细
- 根据成交推断出的动作明细
- 按币种聚合后的盈亏汇总
- 一份带组合区间信息的 JSON 总览

它适合做这些事：

- 看某个地址近 30 天 / 90 天到底交易了哪些币
- 看它是开仓、加仓、减仓、平仓还是反手
- 看各币种的已实现收益、手续费和净收益
- 对照 watchlist 结果做人工复核

## 2. 入口和调用方式

入口文件：

- `hyperliquid_watchlist_v2/export_history.py`

示例：

```bash
python3 /Users/mac/Fan/Dev/mt5/hyperliquid_watchlist_v2/export_history.py \
  --address 0xa1b6d8efbcb2fb750a84dbc05649fa4968034f04 \
  --days 90
```

Windows 下你本地可以直接按这个结构跑：

```powershell
& 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_watchlist_v2\export_history.py `
  --address 0xa1b6d8efbcb2fb750a84dbc05649fa4968034f04 `
  --days 90
```

## 3. 输入参数

脚本参数比较直接。

- `--address`
  必填，目标 Hyperliquid 地址。
- `--days`
  回看天数，默认 `90`。
- `--timeout`
  HTTP 超时秒数，默认 `20`。
- `--pause`
  请求之间暂停秒数，默认 `0.2`。
- `--max-retries`
  短暂失败后的最大重试次数，默认 `4`。
- `--retry-backoff`
  重试退避基数秒数，默认 `2.0`。
- `--out-dir`
  输出目录，默认 `hyperliquid_watchlist_v2/output/history`。

## 4. 脚本主流程

整体流程可以概括成：

1. 校验并标准化地址
2. 计算回看时间窗口
3. 拉取 fills、portfolio、role
4. 把 fills 转成明细行和动作行
5. 按币种汇总 realized pnl / fee / notional
6. 写出 csv 和 json

主流程在 `main()` 里，核心调用如下：

- `client.fills_by_time(...)`
- `client.portfolio(address)`
- `client.user_role(address)`
- `build_rows(fills)`
- `summarize_portfolio_interval(...)`

## 5. 它实际调用了哪些接口

这个脚本会调 3 类数据：

- `userFillsByTime`
- `portfolio`
- `userRole`

含义分别是：

- `userFillsByTime`
  拿回看窗口内的成交记录
- `portfolio`
  拿 week / month / allTime 的账户曲线摘要
- `userRole`
  确认地址角色，通常是 `user`、`vault`、`subaccount`

## 6. fills 是怎么处理的

最核心的逻辑在 `build_rows()`。

脚本会顺序遍历每一笔 fill，然后做几件事：

### 6.1 统一成交方向

通过 `fill_direction()` 识别是：

- `buy`
- `sell`

并进一步映射成方向标签：

- `long`
- `short`

识别顺序大致是：

- 先看 `dir`
- 再看 `side`

### 6.2 计算每笔成交的基础值

每条 fill 会算出：

- `price`
- `size`
- `notional = price * size`
- `fee`
- `closed_pnl`
- `time`

其中 `size` 会取绝对值，买卖方向通过 `direction` 单独记录。

### 6.3 维护每个币种的持仓变化

脚本内部维护一个：

- `running_positions[coin]`

对于每条 fill：

- 买入记为正 size
- 卖出记为负 size

于是可以得到：

- `position_before`
- `position_after`

这里的持仓是脚本基于 fills 顺序推导出来的运行中仓位，不是直接向交易所读取的历史仓位账本。

## 7. action 是怎么推断出来的

Hyperliquid 不会直接给“这是一笔开仓还是平仓”的历史动作标签，所以脚本用 `infer_action()` 自己推断。

推断规则基于：

- `position_before`
- `signed_fill_size`
- `position_after`

会得到这些动作之一：

- `open`
- `close`
- `flip`
- `increase`
- `decrease`
- `adjust`
- `flat`

规则可以简化理解为：

- 0 到非 0：`open`
- 非 0 到 0：`close`
- 多空符号反转：`flip`
- 仓位绝对值变大：`increase`
- 仓位绝对值变小：`decrease`
- 仓位没清零但变化不明显：`adjust`

这里要注意，`action` 是“根据顺序成交推断的动作”，不是交易所原生字段。

## 8. 会导出哪些文件

每个地址会输出 4 个文件，前缀都是地址本身。

### 8.1 `<address>.fills.csv`

这是最原始的成交明细表，一行一笔 fill。

字段包括：

- `time`
- `coin`
- `direction`
- `side`
- `price`
- `size`
- `notional`
- `fee`
- `closed_pnl`
- `start_position`
- `end_position`
- `hash`
- `aggregate`

理解方式：

- 它最接近“原始成交流水”
- 但 `start_position` / `end_position` 已经是脚本推导值

### 8.2 `<address>.actions.csv`

这是在 fill 基础上推导出的动作表，也是一行对应一笔 fill。

字段包括：

- `time`
- `coin`
- `action`
- `direction`
- `price`
- `fill_size`
- `fill_notional`
- `position_before`
- `position_after`
- `closed_pnl`
- `fee`
- `hash`

理解方式：

- 它更适合看交易行为
- 比如某个地址是在连续加仓，还是在减仓、反手

### 8.3 `<address>.summary.csv`

这是按币种聚合后的汇总表。

字段包括：

- `coin`
- `fills`
- `actions`
- `realized_pnl`
- `fees`
- `net_realized_pnl`
- `buy_notional`
- `sell_notional`
- `last_position`

另外脚本还会追加一行：

- `coin=TOTAL`

用于汇总所有币种。

理解方式：

- `realized_pnl` 是已实现收益
- `fees` 是手续费
- `net_realized_pnl = realized_pnl - fees`
- `last_position` 是脚本在当前导出窗口内顺推后的最后仓位，不代表全生命周期真实持仓

### 8.4 `<address>.export.json`

这是一个总览文件，方便程序或人工快速读取。

主要字段包括：

- `address`
- `role`
- `lookback_days`
- `fills_count`
- `actions_count`
- `portfolio.week`
- `portfolio.month`
- `portfolio.all_time`
- `realized_pnl_sum`
- `fees_sum`
- `net_realized_pnl_sum`
- `notes`

其中 `portfolio` 里的每个区间会包含：

- `account_value`
- `pnl`
- `drawdown`

## 9. summary 和 portfolio 的关系

这个脚本里有两类“收益”数据，来源不同，不能混为一谈。

### 9.1 summary 里的 realized pnl

来自 fills 里的：

- `closedPnl`

这是按成交累计出来的已实现收益，更像交易流水视角。

### 9.2 export.json 里的 portfolio pnl

来自 `portfolio` 接口里的曲线摘要：

- `week`
- `month`
- `allTime`

这是账户净值曲线视角，不是精确账本。

所以脚本在 `notes` 里专门提醒了三件事：

- `actions` 是推断值，不是官方直接提供
- `userFillsByTime` 只覆盖最近 fills，高频账户可能截断
- `portfolio pnl` 是采样曲线，不应视作精确记账结果

## 10. 这个导出最适合怎么用

如果你的目标是监控优质地址，这份导出最适合做这些辅助工作：

- 先用 watchlist 脚本筛地址
- 再挑某个候选地址跑 `export_history.py`
- 看它主要交易哪些币
- 看它交易是否过于高频
- 看 realized pnl 是否集中在极少数币种
- 看最近窗口内是否还有持续交易

## 11. 一句话总结

一句话说，这个脚本是：

“把单个 Hyperliquid 地址在指定窗口内的成交流水抓下来，再推导出仓位动作和按币种盈亏汇总，最后导出成 csv/json，方便你做人工审查和二次分析。”
