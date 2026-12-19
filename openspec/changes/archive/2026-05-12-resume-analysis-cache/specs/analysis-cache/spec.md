## ADDED Requirements

### Requirement: 每个地址分析完立即写入增量缓存
系统 SHALL 在每个地址 Analysis 完成后，立即将该地址的结果写入 `<cache_dir>/analysis_cache.json`，以地址为 key，记录写入日期。

#### Scenario: 分析完成后立即持久化
- **WHEN** 单个地址的 portfolio、fills、scoring 全部完成
- **THEN** 系统将该地址结果追加写入 analysis_cache.json，不等待其他地址完成

#### Scenario: 中断后重启跳过已缓存地址
- **WHEN** 重新执行脚本，analysis_cache.json 中已有部分地址的结果且未过期
- **THEN** 系统跳过这些地址的 API 调用，直接从缓存加载结果

#### Scenario: 缓存读取失败时降级
- **WHEN** analysis_cache.json 存在但读取或解析失败
- **THEN** 系统打印警告，对所有地址重新执行分析，不崩溃

### Requirement: Analysis 缓存按地址 + TTL 管理
系统 SHALL 以地址为 key 存储缓存条目，每条记录写入日期，TTL 到期的条目视为过期需重新分析。

#### Scenario: 未过期条目直接复用
- **WHEN** 某地址在 analysis_cache.json 中存在且写入时间未超过 `cache_ttl_hours`
- **THEN** 直接使用缓存中的 AttackAnalyzeResult，不发起任何 API 调用

#### Scenario: 过期条目重新分析
- **WHEN** 某地址缓存条目的写入时间超过 `cache_ttl_hours`
- **THEN** 重新执行该地址的完整分析流程，并用新结果覆盖缓存

### Requirement: 支持 --cache-dir 自定义缓存目录
系统 SHALL 接受 `--cache-dir` 参数指定缓存文件存放目录，默认为 `<output_dir>/cache/`。

#### Scenario: 使用默认缓存目录
- **WHEN** 用户未传入 `--cache-dir`
- **THEN** 缓存文件写入 `output/cache/` 目录，目录不存在时自动创建

#### Scenario: 使用自定义缓存目录
- **WHEN** 用户传入 `--cache-dir /some/path`
- **THEN** 缓存文件写入指定目录，目录不存在时自动创建
