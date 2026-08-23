# Hyperliquid Watchlist V2 找地址逻辑

这份文档只讲 `hyperliquid_watchlist_v2` 里“候选地址是怎么找出来的”。对应代码主要在 `build_watchlist.py`、`discovery.py`、`settings.py` 和 `api.py`。

## 1. 整体目标

v2 的目标不是直接从全网暴力扫地址，而是先从一批相对可信的入口地址出发，逐步扩展出候选池，再交给后续评分模块筛选。

地址发现阶段的核心原则是：

- 先用你已经知道的地址作为种子
- 再利用 Hyperliquid 上公开可拿到的关系数据扩展候选
- 再补充 leaderboard 上的高净值地址
- 全程做去重、角色识别和来源记录

## 2. 主流程入口

入口在 `build_watchlist.py`：

1. `parse_args()` 解析 CLI 参数
2. `build_settings()` 合并 CLI 和配置文件
3. `discover_candidates()` 负责找候选地址
4. `analyze_candidates()` 再对候选做交易质量分析
5. `select_watchlist()` 输出最终名单

这份文档只展开第 3 步。

## 3. 输入来源

`discover_candidates()` 的输入有两类。

### 3.1 种子地址

来源：

- `--seed-file`
- `--address`
- 配置文件里的 `addresses`

默认种子文件是 `hyperliquid_watchlist_v2/seeds.txt`。

加载逻辑在 `api.py` 里的 `load_seed_addresses()`：

- 按行读取
- 忽略空行和 `#` 注释
- 统一转成小写地址
- 要求必须是合法 `0x` 地址
- 自动去重

### 3.2 Leaderboard

除了种子地址，脚本还会去抓 Hyperliquid leaderboard：

- URL: `https://stats-data.hyperliquid.xyz/Mainnet/leaderboard`

这个来源的目标是补一些你种子里没有、但资金规模和收益表现已经比较显眼的地址。

## 4. 种子扩展逻辑

脚本会先遍历种子地址。

### 4.1 识别地址角色

对每个种子先调用：

- `userRole`

角色一般会落在这些值：

- `user`
- `vault`
- `subaccount`
- 其他未知值

无论角色是什么，种子本身都会先以 `source=seed` 写入候选池。

### 4.2 如果种子是 vault，继续向外扩展

当 `userRole(address) == "vault"` 时，脚本还会调用：

- `vaultDetails`

然后从返回结果里提两个方向的信息。

#### A. leader 地址

读取：

- `vaultDetails["leader"]`

如果存在，就把它加入候选池，并标记：

- `source=vault_leader`
- `context=<原 vault 地址>`
- `role=user`

这一步的含义是：很多值得观察的地址，不一定是 vault 本体，而是 vault 背后的 leader。

#### B. related vault / child vault

只有当 `include_related_vaults=true` 时才会启用。

读取：

- `vaultDetails["relationship"]["data"]["childAddresses"]`

把其中每个合法地址加入候选池，并标记：

- `source=related_vault`
- `context=<原 vault 地址>`
- `role=vault`

这一步是为了把同一关系链上的其他 vault 一起纳入候选池。

### 4.3 节流与失败处理

每次扩展后会按 `settings.pause` 休眠，默认 `0.5` 秒，避免请求过快。

如果某个种子在扩展时失败：

- 不会中断整个流程
- 会写入 `failed` 列表
- `stage` 会记成 `seed_expand`

## 5. Leaderboard 补充逻辑

种子扩展完之后，脚本会再处理 leaderboard。

是否启用由 `leaderboard_limit` 控制：

- 默认 `80`
- `<= 0` 时等于关闭

处理步骤如下。

### 5.1 按排名顺序读榜单

脚本会从前往后遍历 leaderboard rows，并记录原始排名 `rank`。

### 5.2 先做最粗筛

每一行先检查：

- `ethAddress` 是否是合法地址
- `accountValue >= min_account_value`

默认 `min_account_value = 20000`。

这意味着榜单地址不是全收，只先保留当前净值达到最低门槛的账户。

### 5.3 提取窗口表现信息

脚本会解析 `windowPerformances`，重点关注：

- `month`
- `allTime`

然后把一些简单标签写进 `context`，例如：

- `rank=12`
- `rank=12|month_pnl>0`
- `rank=12|month_pnl>0|all_time_pnl>0`

这些标签本身不参与最终过滤，但能帮助你回看地址是为什么被发现的。

### 5.4 再查一次角色

对于通过初筛的 leaderboard 地址，脚本还会再调用：

- `userRole`

然后将地址加入候选池，标记：

- `source=leaderboard`
- `context=rank=...`

如果 `userRole` 请求失败，也不会丢掉这个地址，而是先用：

- `role=unknown`

并把错误写入 `failed`，阶段记成 `leaderboard_userRole`。

### 5.5 数量上限

真正加入的 leaderboard 地址数量受 `leaderboard_limit` 控制，而不是单纯看原榜单长度。

也就是说，只有通过初筛并成功走到加入阶段的地址，才会计入这个数量。

## 6. 候选池如何去重和合并来源

候选池底层是一个：

- `dict[address, CandidateAddress]`

新增地址统一走 `add_candidate()`。

如果地址第一次出现：

- 直接写入 `address / role / source / context`

如果地址已经存在：

- `source` 会合并成逗号分隔字符串
- `context` 会合并去重
- 如果旧角色是 `unknown` 或 `missing`，新角色更明确，就会用新角色覆盖

这样一个地址即使同时来自：

- `seed`
- `vault_leader`
- `leaderboard`

最后也只会保留一条记录，但来源信息会被完整合并。

## 7. 输出给评分模块的结果

`discover_candidates()` 最终返回两部分：

### 7.1 `results`

类型是 `list[CandidateAddress]`，每项包含：

- `address`
- `role`
- `source`
- `context`

返回前会按下面顺序排序：

- `(role, address)`

### 7.2 `failed`

类型是 `list[FailedItem]`，用于记录发现阶段失败的地址和原因。

常见失败阶段：

- `seed_expand`
- `leaderboard`
- `leaderboard_userRole`

## 8. 默认配置对找地址的影响

这些参数会直接影响发现阶段：

- `seed_file`
- `address`
- `discover_limit`
- `leaderboard_limit`
- `include_related_vaults`
- `min_account_value`
- `pause`
- `timeout`
- `max_retries`
- `retry_backoff`

默认值里最关键的是：

- `discover_limit = 20`
- `leaderboard_limit = 80`
- `include_related_vaults = false`
- `min_account_value = 20000`

这意味着 v2 默认偏保守：

- 只扩前 20 个种子
- 只补前 80 个满足资金门槛的 leaderboard 地址
- 默认不把 child vault 全开

## 9. 一句话理解 v2 的找地址逻辑

一句话说，v2 的发现逻辑是：

“先从你确认过的种子地址出发，沿着 vault 关系挖 leader 和关联地址，再从 Hyperliquid leaderboard 补充高净值候选，最后把这些候选统一去重并记录来源，交给后续打分模块继续筛。”

## 10. 实战上的含义

这套逻辑的优点是：

- 比纯 leaderboard 抓取更可控
- 比全链暴力扫描更轻
- 候选地址的来历清楚，方便人工复核

它的局限也很明确：

- 强依赖种子质量
- 不会主动发现榜单外、关系链外的新地址
- `include_related_vaults=false` 时扩张范围会更保守
- leaderboard 只做了很粗的资金门槛筛选，真正优不优质要看后面的 scoring
