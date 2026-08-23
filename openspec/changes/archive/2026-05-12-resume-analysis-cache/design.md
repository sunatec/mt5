## Context

`build_attack_watchlist.py` 分两个阶段执行：Discovery（拉取 leaderboard + 展开 vault，约 30-60s）和 Analysis（每个候选地址 4+ 次 API 调用，150 个地址约 5-15 分钟）。两个阶段均无持久化，中断后全部重跑。

当前代码结构：
- `discover_candidates()` 返回 `list[CandidateAddress]`，纯内存
- `analyze_candidates()` 串行处理每个地址，结果只在最后一次性写入 CSV

## Goals / Non-Goals

**Goals:**
- Discovery 结果缓存到本地 JSON，当天内复用，跳过重复的 leaderboard 拉取
- Analysis 每处理完一个地址立即写入缓存，重启后跳过已缓存地址
- 新增 `--no-cache` / `--cache-ttl` / `--cache-dir` 参数控制缓存行为
- 缓存文件对用户可见、可手动删除

**Non-Goals:**
- 并发请求（独立问题）
- 跨天自动合并历史缓存
- 远程缓存或数据库

## Decisions

### 1. 缓存格式：JSON，不用 SQLite

缓存数据结构简单（列表 + 字典），JSON 可直接读写，无需依赖。SQLite 更健壮但引入额外复杂度，对这个场景过度设计。

### 2. 缓存 key：`address + cache_date`

Analysis 缓存以地址为 key，`cache_date` 为写入时的日期字符串（`YYYY-MM-DD`）。TTL 检查时比较 `cache_date` 与今天的日期差，超过 `cache_ttl_hours / 24` 天则过期。

### 3. 新增独立模块 `cache.py`

缓存读写逻辑集中在 `hyperliquid_attack_filter/cache.py`，不污染 `scoring.py` 和 `discovery.py`。主入口 `build_attack_watchlist.py` 负责协调缓存与业务逻辑。

### 4. Analysis 缓存写入时机：每个地址分析完立即写入

不等全部完成再批量写，这样中断后已完成的地址不会丢失。使用追加更新（读取现有缓存 → 更新对应 key → 写回），而非每次重写整个文件。

### 5. Discovery 缓存粒度：整个 candidates 列表

Discovery 的输出是一个地址列表，整体缓存比逐条缓存更简单。缓存文件记录写入时间戳，TTL 到期后整体失效重新拉取。

```
缓存文件结构：

output/cache/
├── discovery_cache.json       ← candidates 列表 + 时间戳
└── analysis_cache.json        ← { address: { result + cache_date } }
```

```
执行流程（有缓存时）：

┌─────────────────────────────────────────────┐
│  读取 discovery_cache.json                  │
│  ├─ 未过期 → 直接用，跳过 Discovery         │
│  └─ 过期/不存在 → 重新 Discovery，写缓存    │
└──────────────────┬──────────────────────────┘
                   ↓
┌─────────────────────────────────────────────┐
│  读取 analysis_cache.json                   │
│  对每个 candidate:                          │
│  ├─ 缓存命中且未过期 → 跳过                 │
│  └─ 未命中/过期 → 分析 → 立即写入缓存       │
└─────────────────────────────────────────────┘
```

## Risks / Trade-offs

- **缓存文件损坏** → 读取失败时降级为全量重跑，不崩溃
- **地址数据当天内变化** → TTL 默认 24h，用户可用 `--no-cache` 强制刷新
- **analysis_cache.json 并发写入** → 当前是单进程串行，无并发问题；若后续加并发需要加锁

## Open Questions

- 缓存目录默认放 `output/cache/` 还是 `output/`？→ 用子目录 `output/cache/` 更整洁
