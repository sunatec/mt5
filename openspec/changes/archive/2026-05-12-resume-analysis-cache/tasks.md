## 1. 新增缓存模块

- [x] 1.1 创建 `hyperliquid_attack_filter/cache.py`，实现 `read_json_cache(path)` 和 `write_json_cache(path, data)` 工具函数，读取失败时返回 None 并打印警告
- [x] 1.2 实现 `is_cache_valid(cache_data, ttl_hours)` 函数，检查缓存时间戳是否在 TTL 内
- [x] 1.3 实现 `load_discovery_cache(cache_dir, ttl_hours)` 函数，返回 candidates 列表或 None（过期/不存在/读取失败均返回 None）
- [x] 1.4 实现 `save_discovery_cache(cache_dir, candidates)` 函数，序列化 CandidateAddress 列表写入 `discovery_cache.json`
- [x] 1.5 实现 `load_analysis_cache(cache_dir, ttl_hours)` 函数，返回 `dict[address, AttackAnalyzeResult]`
- [x] 1.6 实现 `save_analysis_entry(cache_dir, result)` 函数，读取现有缓存 → 更新单条 → 写回，支持增量追加

## 2. settings.py 新增参数

- [x] 2.1 在 `parse_args()` 中新增 `--no-cache`（store_true）、`--cache-ttl`（float，小时）、`--cache-dir`（str）参数
- [x] 2.2 在 `build_settings()` 中处理三个新参数，`cache_ttl` 默认 24.0，`cache_dir` 默认 `<output_dir>/cache`，`no_cache` 默认 False

## 3. build_attack_watchlist.py 集成 Discovery 缓存

- [x] 3.1 在 Discovery 阶段前，若 `settings.no_cache` 为 False，调用 `load_discovery_cache()` 尝试加载缓存
- [x] 3.2 缓存命中时直接使用缓存的 candidates，打印提示信息跳过 Discovery
- [x] 3.3 缓存未命中时执行完整 `discover_candidates()`，完成后调用 `save_discovery_cache()` 写入缓存

## 4. build_attack_watchlist.py 集成 Analysis 增量缓存

- [x] 4.1 在 Analysis 阶段前，若 `settings.no_cache` 为 False，调用 `load_analysis_cache()` 加载已有结果
- [x] 4.2 修改 `analyze_candidates()` 签名，新增 `cached` 参数（`dict[address, AttackAnalyzeResult]`）和 `on_result` 回调参数
- [x] 4.3 在 `analyze_candidates()` 循环中，命中缓存的地址直接追加到结果列表，跳过 API 调用
- [x] 4.4 每个地址分析完成后，调用 `on_result` 回调（主入口传入 `save_analysis_entry`），立即持久化
- [x] 4.5 打印进度时区分 "cached" 和 "fetched"，让用户看到哪些地址被跳过

## 5. 验证

- [x] 5.1 完整跑一次，确认 `output/cache/discovery_cache.json` 和 `analysis_cache.json` 正确生成
- [x] 5.2 中途 Ctrl+C 中断，重新执行，确认已分析地址被跳过，进度从断点继续
- [x] 5.3 使用 `--no-cache` 执行，确认缓存被忽略，全量重跑
- [x] 5.4 修改 `--cache-ttl 0.001` 使缓存立即过期，确认重新执行时触发全量重跑
