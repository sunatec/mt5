# Fixed Notional 杠杆说明

当前 `copytrader` 已经调整为：

- `execution.mode = "fixed_notional"` 时
- `fixed_notional_usd` 表示保证金，不再直接表示名义仓位

## 规则

实际目标名义仓位变化按下面方式计算：

```text
desired_notional_change = fixed_notional_usd * target_leverage
```

其中：

- `fixed_notional_usd` 是你配置的固定保证金桶
- `target_leverage` 是目标地址该仓位当前的杠杆倍数

## 例子

如果配置：

```json
"execution": {
  "mode": "fixed_notional",
  "fixed_notional_usd": 100
}
```

那么：

- 对方 `5x` 开仓，你这边按大约 `100 * 5 = 500 USD` 名义仓位响应
- 对方 `20x` 开仓，你这边按大约 `100 * 20 = 2000 USD` 名义仓位响应

## 动作对应的杠杆取值

当前版本里：

- `open / increase / flip` 使用目标新仓位的杠杆
- `decrease / close` 使用目标旧仓位的杠杆

如果目标杠杆读不到或为 0：

- 回退按 `1x` 处理

## 风险含义

这意味着 `fixed_notional_usd` 看起来虽然小，但在高杠杆目标上，实际跟单名义敞口会放大很多。

例如：

- `fixed_notional_usd = 100`
- 目标杠杆 = `40x`

那么这次跟单目标名义变化就是：

- `4000 USD`

所以你需要同时结合这些限制一起看：

- `max_notional_usd`
- `max_total_exposure_usd`
- `min_notional_usd`

## 当前本地配置的实际含义

你现在本地 `config.windows.local.json` 里是：

- `fixed_notional_usd = 100`
- `max_notional_usd = 10000`
- `max_total_exposure_usd = 30000`

这表示：

- 每次信号先按 `100 USD` 保证金桶起算
- 如果目标杠杆高，实际名义仓位会按杠杆放大
- 但单币目标仓位仍然会被 `max_notional_usd` 限制

## 验证结果

我已经做过本地最小验证：

- 输入 `fixed_notional_usd = 100`
- 输入目标杠杆 `20x`

输出结果是：

- `desired_notional = 2000`

也就是符合你要求的：

```text
100 * 20 = 2000
```
