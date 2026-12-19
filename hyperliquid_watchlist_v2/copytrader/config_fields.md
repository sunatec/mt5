# Hyperliquid CopyTrader 配置字段说明

这份文档解释 `hyperliquid_watchlist_v2/copytrader/config.example.json` 里每个字段的含义、默认行为和实战建议。

对应文件：

- `hyperliquid_watchlist_v2/copytrader/config.example.json`

## 1. 完整结构

配置顶层分为这几块：

- `network`
- `poll_seconds`
- `debounce_ms`
- `targets_file`
- `state_file`
- `follower`
- `execution`
- `filters`
- `telegram`

## 2. 顶层字段

### `network`

可选值：

- `mainnet`
- `testnet`

作用：

- 决定连接 Hyperliquid 主网还是测试网

默认：

- `mainnet`

建议：

- 实盘用 `mainnet`
- 联调或演练可以先用 `testnet`

### `poll_seconds`

类型：

- `number`

作用：

- 主循环轮询目标账户快照的基础间隔秒数

默认：

- `2.0`

影响：

- 越小，跟单反应越快
- 越小，请求频率也越高

建议：

- 普通 VPS 上先从 `2` 到 `5` 秒开始

### `debounce_ms`

类型：

- `integer`

作用：

- 轮询节流补充参数

代码实际行为：

- 最终 sleep 时间是 `max(poll_seconds, debounce_ms / 1000)`

默认：

- `800`

说明：

- 如果 `poll_seconds=2.0`，`debounce_ms=800`，实际还是按 `2.0` 秒循环
- 只有当 `debounce_ms / 1000` 大于 `poll_seconds` 时，它才会生效

### `targets_file`

类型：

- `string`

作用：

- 目标地址文件路径

内容要求：

- 一行一个 Hyperliquid 地址

用途：

- 脚本每轮都会读取这个文件，然后轮询这些地址当前仓位

建议：

- 指向你的 watchlist 输出文件
- Windows 和 Linux 要用本机真实路径，不要直接沿用示例里的 Mac 路径

### `state_file`

类型：

- `string`

作用：

- 保存上一次目标地址快照的状态文件

用途：

- 当前轮和上一轮做差分，检测 `open / close / increase / decrease / flip`

重要说明：

- 第一次运行时通常只会建立基线
- 如果删除这个文件，下一次运行会重新从头建立基线

建议：

- 放在本地固定路径
- 不要多个实例共用同一个 `state_file`

## 3. `follower`

这个区块定义“谁来跟单”。

### `follower.account_address_env`

类型：

- `string`

作用：

- 指定从哪个环境变量读取跟单账户地址

默认行为：

- 常用值是 `HL_ACCOUNT_ADDRESS`

实际含义：

- 这里应该是主交易账户地址
- 不是 API wallet 地址

### `follower.secret_key_env`

类型：

- `string`

作用：

- 指定从哪个环境变量读取 API wallet 私钥

默认行为：

- 常用值是 `HL_SECRET_KEY`

实际含义：

- 这里必须是 API wallet 私钥
- 不是主钱包私钥

### 隐含支持：`follower.account_address`

虽然示例配置没写，但代码支持直接在配置里写：

```json
"follower": {
  "account_address": "0x..."
}
```

作用：

- 直接在配置里指定跟单主账户地址

注意：

- 即使这样，`secret_key` 仍然不是直接从配置读，还是要从环境变量读取

建议：

- 地址和私钥都尽量不要硬编码进配置文件
- 用环境变量更稳

## 4. `execution`

这个区块定义“怎么跟”。

先看你现在这组常见配置：

```json
"execution": {
  "mode": "fixed_notional",
  "fixed_notional_usd": 300,
  "copy_ratio": 1.0,
  "min_notional_usd": 100,
  "max_notional_usd": 1000,
  "max_total_exposure_usd": 3000,
  "slippage_bps": 15,
  "reduce_only_on_target_reduce": true
}
```

这组参数的直观含义是：

- `mode = fixed_notional`
  按固定名义金额跟，不按目标账户净值比例跟。
- `fixed_notional_usd = 300`
  每次检测到一个有效目标动作，默认按 `300 USD` 这一档去增减仓位。
- `copy_ratio = 1.0`
  这个字段主要给 `proportional` 模式用；在 `fixed_notional` 模式下基本不起作用。
- `min_notional_usd = 100`
  如果最终需要调整的仓位变化不到 `100 USD`，就直接忽略，不下单。
- `max_notional_usd = 1000`
  单个币种最终目标仓位绝对值最多限制在 `1000 USD`。
- `max_total_exposure_usd = 3000`
  所有币种合起来的目标总敞口最多 `3000 USD`；超过会整体按比例缩小。
- `slippage_bps = 15`
  下市价单时允许 `0.15%` 的滑点。
- `reduce_only_on_target_reduce = true`
  当前版本里这是保留字段，代码已读取，但 `runtime.py` 还没有真正用它改变执行逻辑。

如果按保守测试理解，这组配置大致就是：

- 每次跟单动作先按 `300 USD` 级别响应
- 太小的调整不做
- 单币不超过 `1000 USD`
- 总敞口不超过 `3000 USD`
- 先控制风险，再看信号质量

### `execution.mode`

可选值：

- `fixed_notional`
- `proportional`

作用：

- 决定仓位映射方式

#### `fixed_notional`

含义：

- 每次检测到目标地址的有效仓位变化，就按固定美元名义仓位调整一次

适合：

- 先做保守测试
- 目标账户规模差异很大时做统一控制

#### `proportional`

含义：

- 按目标账户仓位占其净值的比例，映射到你的账户净值，再乘以 `copy_ratio`

适合：

- 你想更像“按比例复制”目标组合

### `execution.fixed_notional_usd`

类型：

- `number`

作用：

- 在 `fixed_notional` 模式下，每个有效信号对应的固定美元仓位桶大小

默认：

- `1000`

举例：

- 目标地址某币开多，脚本可能给 follower 增加 `+1000 USD` 对应的该币敞口
- 目标地址某币减仓，脚本可能给 follower 减少 `1000 USD` 对应的该币敞口

### `execution.copy_ratio`

类型：

- `number`

作用：

- 在 `proportional` 模式下，对目标仓位比例再乘一个缩放系数

默认：

- `1.0`

举例：

- `0.5` 表示只复制一半
- `1.5` 表示放大 1.5 倍

### `execution.min_notional_usd`

类型：

- `number`

作用：

- 小于这个名义金额变化的 decision 会被过滤掉

默认：

- `200`

影响：

- 防止太小的仓位抖动触发无意义订单

### `execution.max_notional_usd`

类型：

- `number`

作用：

- 单个币种目标名义仓位的绝对值上限

默认：

- `5000`

代码行为：

- `desired_notional` 会被限制在 `[-max_notional_usd, +max_notional_usd]`

### `execution.max_total_exposure_usd`

类型：

- `number`

作用：

- 所有 decision 的总目标绝对敞口上限

默认：

- `20000`

代码行为：

- 如果总敞口超过上限，会按比例缩小所有 decision

### `execution.slippage_bps`

类型：

- `number`

作用：

- 市价开平仓允许的滑点，单位是 basis points

默认：

- `15`

换算：

- `15 bps = 0.15%`

用途：

- 下 `market_open` / `market_close` 时传给 SDK

### `execution.reduce_only_on_target_reduce`

类型：

- `boolean`

当前状态：

- 配置里有
- `settings.py` 会读取
- 但当前 `runtime.py` 里没有真正用到这个参数去改变下单行为

结论：

- 目前它更像保留字段
- 你改它不会影响当前版本的实际执行逻辑

## 5. `filters`

这个区块定义“跟哪些信号”。

### `filters.allowed_coins`

类型：

- `string[]`

作用：

- 只允许这些币种进入跟单 decision

默认示例：

- `["BTC", "ETH", "SOL"]`

代码行为：

- 如果列表非空，其他币种全部忽略
- 如果列表为空，相当于不过滤币种

建议：

- 刚开始只开主流币

### `filters.excluded_coins`

类型：

- `string[]`

作用：

- 强制排除这些币种，不参与跟单 decision

默认示例：

- `[]`

代码行为：

- 如果某个币种在 `excluded_coins` 里，即使它也出现在 `allowed_coins` 里，仍然会被排除
- 如果 `allowed_coins` 为空，表示默认允许全部币种，但 `excluded_coins` 里的币还是不会交易

适合场景：

- 你基本想跟全市场，但明确不想碰某几个币
- 你想保留白名单，同时再去掉其中一两个不想交易的币

示例：

```json
"filters": {
  "allowed_coins": [],
  "excluded_coins": ["DOGE", "PEPE"],
  "min_target_position_change_usd": 1000,
  "ignore_vaults": true,
  "ignore_subaccounts": false
}
```

这表示：

- 默认允许所有币种
- 但 `DOGE` 和 `PEPE` 永远不交易

### `filters.min_target_position_change_usd`

类型：

- `number`

作用：

- 目标地址单币种仓位变化至少达到这个美元值，才认定为有效信号

默认：

- `1000`

代码行为：

- 如果 `abs(new_value - old_value) < min_target_position_change_usd`，直接忽略

作用本质：

- 过滤掉小抖动、小修正和噪声仓位变化

### `filters.ignore_vaults`

类型：

- `boolean`

作用：

- 是否忽略目标角色为 `vault` 的地址

默认：

- `true`

代码行为：

- 如果目标快照角色是 `vault` 且这个值为 `true`，该目标不会参与跟单信号检测

### `filters.ignore_subaccounts`

类型：

- `boolean`

作用：

- 是否忽略目标角色为 `subaccount` 的地址

默认：

- `false`

代码行为：

- 如果目标角色是 `subaccount` 且这个值为 `true`，该目标不会参与跟单信号检测

## 6. `telegram`

这个区块定义“是否发通知”。

### `telegram.enabled`

类型：

- `boolean`

作用：

- 是否开启 Telegram 通知

默认：

- `false`

如果开启：

- 启动后需要能读到 bot token 和 chat id

### `telegram.bot_token_env`

类型：

- `string`

作用：

- 指定 Telegram bot token 从哪个环境变量读取

常用值：

- `HL_TELEGRAM_BOT_TOKEN`

### `telegram.chat_id_env`

类型：

- `string`

作用：

- 指定 Telegram chat id 从哪个环境变量读取

常用值：

- `HL_TELEGRAM_CHAT_ID`

说明：

- 只有当 `telegram.enabled=true` 时，这两个环境变量才是必填

## 7. 配置外但会影响运行的 CLI 参数

虽然不在 JSON 里，但这两个命令行参数会直接影响行为。

### `--dry-run`

作用：

- 只输出 decision 和拟执行动作，不实际下单

建议：

- 所有新配置先用它验证

### `--once`

作用：

- 只跑一轮就退出

建议：

- 调试时必须配合使用

## 8. 推荐的最小保守配置思路

如果你刚开始测试，建议配置思路是：

- `mode = fixed_notional`
- `fixed_notional_usd = 200 ~ 500`
- `min_notional_usd = 100`
- `max_notional_usd = 500 ~ 1000`
- `max_total_exposure_usd = 2000 ~ 5000`
- `allowed_coins = ["BTC", "ETH", "SOL"]`
- `min_target_position_change_usd = 1000`
- 先 `--dry-run --once`

## 9. 当前版本里最容易误解的点

### 第一，首次运行没动作不一定是错

因为它依赖 `state_file` 做前后差分。

第一次通常只是建基线。

### 第二，`reduce_only_on_target_reduce` 目前没有实际生效

配置里有这个字段，但当前代码没有真正用它控制 order 行为。

### 第三，它不是逐笔订单镜像

它是：

- 轮询目标当前仓位
- 对比前后变化
- 再推导 follower 应该怎么调仓

所以它是“仓位差分跟单”，不是“订单流逐笔复制”。
