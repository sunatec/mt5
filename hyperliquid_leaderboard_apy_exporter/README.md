# Hyperliquid Leaderboard APY Exporter

独立脚本，用来抓取 Hyperliquid `leaderboard`，并输出按 `apy` 从高到低排序的 `.csv`。

规则：

- `vault` 地址：直接使用官方 `vaultDetails.apr`
- 其他地址：从 `portfolio.accountValueHistory` 按传入天数做年化

输出列：

- `apr`
- `apy`
- `requested_days`
- `actual_days`
- `role`
- `leaderboard_address`
- `metric_address`

说明：

- 对 `vault`，CSV 里的 `apr` 来自官方接口，`apy` 是基于该 `apr` 做日复利换算后的排序值。
- 对非 `vault` 地址，`apr = roi * 365 / actual_days`
- 对非 `vault` 地址，`apy = (end_value / start_value) ** (365 / actual_days) - 1`
- 如果 leaderboard 地址是 `agent`，脚本会优先改用 `userRole.data.user` 对应的实际账户去查 `portfolio`。

## 用法

```powershell
python .\hyperliquid_leaderboard_apy_exporter\export_leaderboard_apy.py --days 30
```

自定义输出文件：

```powershell
python .\hyperliquid_leaderboard_apy_exporter\export_leaderboard_apy.py --days 14 --output .\hyperliquid_leaderboard_apy_exporter\output\leaderboard_apy_14d.csv
```

只处理前 100 个 leaderboard 地址：

```powershell
python .\hyperliquid_leaderboard_apy_exporter\export_leaderboard_apy.py --days 30 --limit 100
```

过滤掉太小的账户：

```powershell
python .\hyperliquid_leaderboard_apy_exporter\export_leaderboard_apy.py --days 30 --min-account-value 1000
```
