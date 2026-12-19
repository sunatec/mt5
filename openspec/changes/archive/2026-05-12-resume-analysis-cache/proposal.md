## Why

`build_attack_watchlist.py` 的 Analysis 阶段需要对每个候选地址发起 4+ 次 API 调用，150 个候选地址串行处理需要 5-15 分钟。中断后所有进度丢失，必须从头重跑。Discovery 阶段同样每次重新拉取 leaderboard，浪费时间。

## What Changes

- **新增 Discovery 缓存**：leaderboard + vault 展开结果缓存到本地 JSON，按日期 TTL（默认当天有效），重新执行时直接复用
- **新增 Analysis 增量缓存**：每分析完一个地址立即将结果写入缓存文件，重新执行时自动跳过已缓存地址
- **新增 `--no-cache` 参数**：强制忽略缓存，从头全量重跑
- **新增 `--cache-ttl` 参数**：控制缓存有效期（小时），默认 24 小时

## Capabilities

### New Capabilities

- `discovery-cache`: 缓存 Discovery 阶段的 candidates 列表到本地 JSON，支持 TTL 过期控制
- `analysis-cache`: 增量缓存每个地址的 Analysis 结果，支持断点续跑

### Modified Capabilities

（无现有 spec 需要修改）

## Impact

- `hyperliquid_attack_filter/build_attack_watchlist.py`：主入口，加入缓存读写逻辑
- `hyperliquid_attack_filter/settings.py`：新增 `--no-cache`、`--cache-ttl`、`--cache-dir` 参数
- `hyperliquid_attack_filter/scoring.py`：`analyze_candidates` 需支持跳过已缓存地址
- `hyperliquid_watchlist_v2/discovery.py`：`discover_candidates` 需支持从缓存加载
- 新增 `hyperliquid_attack_filter/cache.py`：缓存读写工具模块
- 缓存文件默认写入 `hyperliquid_attack_filter/output/cache/`
