筛 Hyperliquid 的“聪明钱”，别先看谁赚得最多，先看谁的收益“可持续、可复制、可跟踪”。

实操框架

1. 先建候选池
用官方 Vaults 页面 先找有公开业绩的 leader。官方文档写明这里能看到 APY / TVL / pnl / max drawdown / volume / open positions / trade history。
地址级别再用官方 info API 拉数据，不要只看排行榜截图。

2. 再做 4 个硬过滤
下面这些阈值是经验筛选，不是官方标准：

观察期至少 90-180 天
30天 PnL > 0 且 all-time PnL > 0
最大回撤尽量 < 15%-20%
常态杠杆不要太高，粗看 totalNtlPos / accountValue
收益别集中在一两笔神单上
尽量避开高频冲单、极短线抢流动性的钱包，这类最难复制

最后看“风格是否能跟”
优先选：
低到中等频率
分批建仓/减仓
持仓时间不是几秒几分钟
止损明确，不是一路扛单
多个时间窗口都赚钱，不是单月暴击

最少要看的官方接口
userRole
先确认地址是不是 user / vault / subAccount，避免拿错地址。官方还特别提醒：查主账户或子账户时，要传实际账户地址，别传 agent wallet。
portfolio
看净值和 PnL 历史。官方说明组合图是按存取款和每 15 分钟采样，所以适合筛选，不适合精确记账。
clearinghouseState
看当前仓位、保证金、账户价值、名义仓位。
userFillsByTime
看真实成交记录、closedPnl、手续费、开平仓方向和频率。
你真正要算的指标

收益一致性：周、月、全周期都为正
回撤控制：官方前端 max drawdown 可由 portfolio 里的 accountValueHistory / pnlHistory 自己算
杠杆纪律：totalNtlPos / accountValue
交易质量：平均持仓时长、手续费占比、是否频繁反手
可复制性：仓位大小、币种流动性、是否经常吃深度
一个简单结论
“巨鲸”不等于“聪明钱”。第三方工具里通常会把“按资金规模分层”和“按历史盈利分层”分开看，这个思路是对的。你可以用第三方先找，再回官方 API 复核，不要反过来。

如果你愿意，我可以下一步直接帮你做一个 Hyperliquid 聪明钱筛选脚本，按你想要的条件输出一个 watchlist。

来源：

Hyperliquid Info API: https://hyperliquid.gitbook.io/hyperliquid-docs/for-developers/api/info-endpoint
Hyperliquid Perps account summary: https://hyperliquid.gitbook.io/hyperliquid-docs/for-developers/api/info-endpoint/perpetuals
Hyperliquid Portfolio graphs: https://hyperliquid.gitbook.io/hyperliquid-docs/trading/portfolio-graphs
Hyperliquid Max Drawdown 说明: https://hyperliquid.gitbook.io/hyperliquid-docs/trading/miscellaneous-ui
Hyperliquid Vaults 入口说明: https://hyperliquid.gitbook.io/hyperliquid-docs/hypercore/vaults/for-vault-depositors-legacy
可选第三方筛选参考 HyperTracker: https://hypertracker.io/

下一步最有价值的是先准备一批候选地址。我可以继续帮你做两件事中的一个：1）教你去哪里找第一批 Hyperliquid 候选地址，2）直接把脚本再扩成“自动抓 vault/leaderboard 候选池”。

有，但要分清楚“脚本当前实际会用的来源”和“你以后还可以扩展的来源”。

当前这版脚本，实际只有 4 类来源：
seed
意思是你手工给进去的种子文件地址，比如 hyperliquid_addresses.official20.txt

vault_leader
意思是从种子 vault 的官方 vaultDetails 里，顺藤摸瓜拿到的 leader 地址

related_vault
意思是从种子 vault 的官方 vaultDetails 里，继续扩出来的关联 vault 地址

official_leaderboard
意思是从 Hyperliquid 官方排行榜抓到的地址

这不是我猜的，是脚本里现在就这么写的，见 hyperliquid_smart_money.py (line 777) 、hyperliquid_smart_money.py (line 795) 、hyperliquid_smart_money.py (line 806) 、hyperliquid_smart_money.py (line 845)。

所以你现在文件里某个地址的来源，只会是这几类之一，或者几类合并后写在 sources 字段里。

如果你问的是“除了这些，理论上还能从哪里找第一批地址”，那还可以扩展：

官方 vault 页面更多分页/更多 vault
官方 leaderboard 更深排名
某个强地址的对手盘/同币种高频共现地址
某个 leader 的历史 follower 或资金关联地址
某些固定时间窗内稳定盈利账户池

sudo cp /home/ubuntu/hl-monitor/hyperliquid_monitor.service.example /etc/systemd/system/hyperliquid-monitor.service
sudo systemctl daemon-reload
sudo systemctl enable hyperliquid-monitor
sudo systemctl start hyperliquid-monitor

.ssh\\hypeliqulidkey.pem 