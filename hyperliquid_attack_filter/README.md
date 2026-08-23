# Hyperliquid Attack Filter

这套目录只做一件事：筛选适合 `200u -> 500u` 进攻阶段监控的地址。

它不负责下单，不改你现有 `copytrader/` 执行逻辑，只输出一份更偏激进的候选名单。

默认发现来源是：

- `leaderboard vaults`
- `vault -> leader`
- `vault -> related vault`

也就是说，它默认不依赖种子文件。

## 设计目标

- 接受更高风险，但不接受明显不可复制的地址
- 优先找有爆发力的地址，而不是单纯按页面 `APY` 排序
- 过滤掉太高频、太深回撤、太多持仓、手续费占比过高的地址

## 评分思路

脚本会给每个地址打三类分：

- `attack_score`
  - 偏爆发力
  - 更看重近 `7/30` 天收益、收益率、活跃度、适中杠杆

- `copyability_score`
  - 偏可复制性
  - 更看重回撤、胜率、手续费占比、持仓数量、是否太单一币种

- `total_score`
  - `attack_score * 0.62 + copyability_score * 0.38`

这意味着它不是“稳健筛选器”，但也不会把“高 APY + 高死亡率”的地址直接当成优选。

## 地址发现逻辑

默认流程：

1. 从 `leaderboard` 拉取地址
2. 只保留其中角色是 `vault` 的地址
3. 对这些 `vault` 扩展：
   - `leader`
   - `related vault`
4. 合并去重后进入打分

如果你后面想额外塞几个自己观察的地址，也可以通过：

- `--address`
- `--seed-file`

把它们当作“人工补充来源”加入。

## 目录结构

- `build_attack_watchlist.py`
  - 入口脚本
- `settings.py`
  - 参数和配置加载
- `scoring.py`
  - 进攻型打分和筛选逻辑
- `config.example.json`
  - 配置示例
- `output/`
  - 输出目录

## 运行方式

直接运行：

```powershell
python .\hyperliquid_attack_filter\build_attack_watchlist.py
```

带配置运行：

```powershell
python .\hyperliquid_attack_filter\build_attack_watchlist.py --config .\hyperliquid_attack_filter\config.example.json
```

## 输出文件

- `output/hyperliquid_addresses.attack_watchlist.txt`
  - 最终进攻型地址名单
- `output/hyperliquid_attack_scores.csv`
  - 所有已分析地址的明细分数

## 默认过滤标准

默认参数偏“进攻可控”，不是偏稳健：

- `min_account_value = 5000`
- `max_drawdown = 0.35`
- `leverage = 1.2 - 8.0`
- `max_positions = 6`
- `min_fills = 25`
- `min_active_days = 7`
- `min_win_rate = 0.42`
- `min_median_gap_hours = 0.0`
- `max_median_gap_hours = 72`

这套默认值适合第一轮排雷，不一定是最终实盘参数。

## 你后面怎么用

建议流程：

1. 先跑这套筛选器，得到一批进攻候选地址
2. 再从 `csv` 里人工看前几名的特征
3. 挑 `1-2` 个地址接进你的监控跟单
4. 用你自己的实盘结果继续二次淘汰

真正该留下的，不是页面 `APY` 最高的地址，而是：

- 近阶段收益足够强
- 你几秒延迟下还能复制
- 回撤没有大到几笔就把你账户打残
