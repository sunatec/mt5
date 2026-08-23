## ADDED Requirements

### Requirement: Discovery 结果缓存到本地 JSON
系统 SHALL 在 Discovery 阶段完成后，将 candidates 列表序列化为 JSON 写入 `<cache_dir>/discovery_cache.json`，记录写入时间戳。

#### Scenario: 首次执行写入缓存
- **WHEN** `discovery_cache.json` 不存在或已过期
- **THEN** 系统执行完整 Discovery 流程，并将结果写入缓存文件

#### Scenario: 缓存命中时跳过 Discovery
- **WHEN** `discovery_cache.json` 存在且未超过 `cache_ttl_hours`
- **THEN** 系统直接从缓存加载 candidates，跳过 leaderboard 拉取和 vault 展开

#### Scenario: 缓存读取失败时降级
- **WHEN** `discovery_cache.json` 存在但读取或解析失败
- **THEN** 系统打印警告并执行完整 Discovery 流程，不崩溃

### Requirement: 支持 --no-cache 强制全量重跑
系统 SHALL 在传入 `--no-cache` 参数时忽略所有缓存，执行完整 Discovery 和 Analysis 流程。

#### Scenario: --no-cache 忽略已有缓存
- **WHEN** 用户传入 `--no-cache` 且缓存文件存在
- **THEN** 系统跳过缓存读取，重新执行 Discovery，并覆盖写入新缓存

### Requirement: 支持 --cache-ttl 控制缓存有效期
系统 SHALL 接受 `--cache-ttl` 参数（单位：小时，默认 24），超过该时长的缓存视为过期。

#### Scenario: TTL 内缓存有效
- **WHEN** 缓存写入时间距当前不超过 `cache_ttl_hours` 小时
- **THEN** 缓存视为有效，可复用

#### Scenario: TTL 超期缓存失效
- **WHEN** 缓存写入时间距当前超过 `cache_ttl_hours` 小时
- **THEN** 缓存视为过期，重新执行 Discovery
