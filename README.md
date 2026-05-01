# mt5
https://api.exchange.coinbase.com/products/ZEC-USDC/candles?granularity=3600&start=2026-02-05T16:00:00Z&end=2026-02-18T03:59:59Z
https://api.exchange.coinbase.com/products/ZEC-USDC/candles?granularity=3600&start=2026-02-18T04:00:00Z&end=2026-02-20T15:59:59Z

https://api.exchange.coinbase.com/products/BTC-USD/candles?granularity=3600&start=2026-02-25T16:00:00Z&end=2026-02-28T03:59:59Z
https://api.exchange.coinbase.com/products/BTC-USD/candles?granularity=3600&start=2026-02-05T16:00:00Z&end=2026-02-18T03:59:59Z

## Weibo to Obsidian

Files added:

- `weibo_obsidian_sync.py`
- `weibo_obsidian_config.example.json`

Setup:

1. Install Python 3.11+.
2. Install Playwright:

   ```powershell
   pip install playwright
   playwright install chromium
   ```

3. Copy `weibo_obsidian_config.example.json` to `weibo_obsidian_config.json`.
4. Edit the config values:
   - `blogger_url`: the mobile blogger page, for example `https://m.weibo.cn/u/<uid>`
   - `profile_dir`: a local folder used to keep your logged-in browser session
   - `state_file`: stores processed post IDs for deduplication
   - `note.vault_root`: your Obsidian vault path
   - `note.mode`: `fixed` or `daily`

First login:

```powershell
python .\weibo_obsidian_sync.py --login
```

This opens a visible browser window. Log into the Weibo account that already
has permission to view the paid posts. After login succeeds, return to the
terminal and press Enter. The session is saved under `profile_dir`.

Run one sync:

```powershell
python .\weibo_obsidian_sync.py
```

Sync one specific date:

```powershell
python .\weibo_obsidian_sync.py --date 2026-04-20
```

Backfill a specific date without using the dedupe state:

```powershell
python .\weibo_obsidian_sync.py --date 2026-04-20 --ignore-state
```

Troubleshoot captured dates:

```powershell
python .\weibo_obsidian_sync.py --visible --date 2026-04-20 --ignore-state --debug
```

What it does:

- reuses your saved Weibo login session
- opens the target blogger page
- captures visible feed items from the page's JSON responses
- optionally fetches each new post again through the same logged-in session to
  get fuller text
- optionally opens the post detail page and saves rendered images into your
  Obsidian attachments folder
- appends each unseen post to the configured Obsidian markdown note

If a subscribed image only becomes clear after opening it in the viewer, the
script will now try to click the image and capture the opened viewer first,
then fall back to the detail page image if that fails.

Task Scheduler example:

```powershell
powershell -Command "python D:\Workspace\mt5\weibo_obsidian_sync.py"
```

Notes:

- This only works for content your logged-in account can already see in the web
  session.
- `--date` only filters posts that are actually loaded during this run. If that
  day is too old to appear after a few scrolls, increase the scroll settings or
  extend the script with deeper history paging.
- `exclude_keywords` can be used to skip posts whose text contains specific
  keywords before they are written to Obsidian.
- If the web page cannot see the paid content and only the mobile app can, this
  script will not be enough.
- If Weibo changes page APIs or blocks the session, rerun the login flow and
  check the `blogger_url`.

## Hyperliquid Smart Money Screener

Files added:

- `hyperliquid_smart_money.py`
- `hyperliquid_addresses.example.txt`

What it does:

- queries Hyperliquid official `userRole`, `portfolio`, `clearinghouseState`,
  and `userFillsByTime` endpoints
- scores each address on consistency, drawdown, leverage, realized pnl,
  win rate, and fee burden
- filters out addresses that fail your account value, drawdown, leverage,
  or role rules

Quick start:

1. Put candidate addresses into `hyperliquid_addresses.example.txt` or pass
   them with `--address`.
2. Run:

   ```powershell
   & 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_smart_money.py --days 30
   ```

Useful options:

- `--show-all`: print all analyzed addresses, even failed ones
- `--include-vaults`: keep addresses whose role is `vault`
- `--include-subaccounts`: keep addresses whose role is `subaccount`
- `--min-account-value 20000`
- `--max-drawdown 0.18`
- `--max-leverage 3`
- `--max-positions 10`
- `--pause 1.0`
- `--max-retries 6`
- `--retry-backoff 3`
- `--csv-out smart_money.csv`
- `--json-out smart_money.json`
- `--failed-out failed_addresses.csv`
- `--discover-pool`: auto-build a candidate pool from official vault seeds plus official leaderboard data
- `--discover-seed-file .\hyperliquid_addresses.official20.txt`
- `--discover-include-leaders`: add each vault leader address discovered from `vaultDetails`
- `--discover-include-related-vaults`: add child vault addresses discovered from `vaultDetails`
- `--discover-limit 20`: limit how many vault seeds are expanded
- `--discover-leaderboard-limit 50`: pull top N official leaderboard rows into the pool
- `--discover-out hyperliquid_discovered.txt`
- `--discover-csv-out hyperliquid_discovered.csv`
- `--auto-final`: after discovery or normal analysis, keep the top filtered names and write the final shortlist
- `--auto-final-count 20`
- `--final-out .\hyperliquid_addresses.final20.txt`
- `--final-csv-out .\hyperliquid_final20.csv`

Example:

```powershell
& 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_smart_money.py `
  --addresses-file .\hyperliquid_addresses.example.txt `
  --days 30 `
  --min-account-value 20000 `
  --max-drawdown 0.18 `
  --max-leverage 3 `
  --max-positions 10 `
  --pause 1.0 `
  --max-retries 6 `
  --retry-backoff 3 `
  --include-vaults `
  --csv-out .\smart_money.csv `
  --failed-out .\failed_addresses.csv
```

Discovery example:

```powershell
& 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_smart_money.py `
  --discover-pool `
  --discover-seed-file .\hyperliquid_addresses.official20.txt `
  --discover-include-leaders `
  --discover-include-related-vaults `
  --discover-limit 20 `
  --discover-leaderboard-limit 200 `
  --min-account-value 20000 `
  --pause 1.0 `
  --max-retries 6 `
  --retry-backoff 3 `
  --discover-out .\hyperliquid_discovered.txt `
  --discover-csv-out .\hyperliquid_discovered.csv `
  --failed-out .\hyperliquid_discover_failed.csv
```

One-command final20 example:

```powershell
& 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_smart_money.py `
  --discover-pool `
  --discover-seed-file .\hyperliquid_addresses.official20.txt `
  --discover-include-leaders `
  --discover-include-related-vaults `
  --discover-limit 20 `
  --discover-leaderboard-limit 50 `
  --include-vaults `
  --min-account-value 20000 `
  --max-drawdown 0.18 `
  --max-leverage 3 `
  --max-positions 10 `
  --min-score 60 `
  --days 30 `
  --pause 1.0 `
  --max-retries 6 `
  --retry-backoff 3 `
  --auto-final `
  --auto-final-count 20 `
  --discover-out .\hyperliquid_discovered.txt `
  --discover-csv-out .\hyperliquid_discovered.csv `
  --final-out .\hyperliquid_addresses.final20.txt `
  --final-csv-out .\hyperliquid_final20.csv `
  --failed-out .\hyperliquid_final20_failed.csv
```

## Hyperliquid Watchlist Builder

Files added:

- `hyperliquid_watchlist_builder.py`
- `hyperliquid_watchlist_config.example.json`

What it does:

- discovers candidate addresses from official seed vaults, vault leaders, and
  official leaderboard rows
- re-checks each address with official `userRole`, `portfolio`,
  `clearinghouseState`, and `userFillsByTime`
- keeps a smaller watchlist that is easier to monitor in real time
- writes a plain text address file that can be used directly by
  `hyperliquid_monitor.py`

Quick start:

```powershell
& 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_watchlist_builder.py
```

Or with a JSON config:

```powershell
& 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_watchlist_builder.py --config .\hyperliquid_watchlist_config.example.json
```

Default outputs:

- `hyperliquid_addresses.watchlist.txt`

Optional outputs:

- `--csv-out .\hyperliquid_watchlist.csv`
- `--json-out .\hyperliquid_watchlist.json`
- `--failed-out .\hyperliquid_watchlist_failed.csv`

Useful options:

- `--seed-file .\hyperliquid_addresses.official20.txt`
- `--discover-limit 20`
- `--discover-leaderboard-limit 80`
- `--discover-include-related-vaults`
- `--include-vaults`
- `--include-subaccounts`
- `--min-account-value 20000`
- `--max-drawdown 0.20`
- `--max-leverage 3`
- `--max-positions 10`
- `--min-score 65`
- `--min-fills 20`
- `--min-active-days 5`
- `--min-win-rate 0.50`
- `--max-fee-to-volume 0.0025`
- `--max-watchlist 30`
- `--pause 0.6`

Example:

```powershell
& 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_watchlist_builder.py `
  --seed-file .\hyperliquid_addresses.official20.txt `
  --discover-limit 20 `
  --discover-leaderboard-limit 100 `
  --min-account-value 30000 `
  --max-drawdown 0.18 `
  --max-leverage 2.5 `
  --max-positions 8 `
  --min-score 70 `
  --min-fills 30 `
  --min-active-days 7 `
  --min-win-rate 0.52 `
  --max-watchlist 25 `
  --watchlist-out .\hyperliquid_addresses.watchlist.txt `
  --csv-out .\hyperliquid_watchlist.csv `
  --json-out .\hyperliquid_watchlist.json `
  --failed-out .\hyperliquid_watchlist_failed.csv
```

Feed the result into the monitor:

```powershell
& 'C:\Users\Admin\AppData\Local\Python\pythoncore-3.14-64\python.exe' .\hyperliquid_monitor.py `
  --addresses-file .\hyperliquid_addresses.watchlist.txt `
  --config .\hyperliquid_monitor_config.example.json
```

Parameter cheat sheet for the one-command final20 flow:

- `--discover-pool`: 先进入自动发现候选池模式，而不是只分析你手工给的地址
- `--discover-seed-file .\hyperliquid_addresses.official20.txt`: 把这个文件当成第一批种子地址，通常这里放官方 vault 候选地址
- `--discover-include-leaders`: 从每个 seed vault 的官方 `vaultDetails` 里，把对应的 leader 地址也加入候选池
- `--discover-include-related-vaults`: 从每个 seed vault 的官方 `vaultDetails` 里，把关联出来的其他 vault 地址也加入候选池
- `--discover-limit 20`: 最多只扩展种子文件中的前 20 个地址
- `--discover-leaderboard-limit 50`: 额外从官方 leaderboard 抓前 50 个地址，并入候选池
- `--include-vaults`: 正式筛选阶段允许保留 `vault` 类型地址
- `--min-account-value 20000`: 当前账户净值低于 20000 的地址直接过滤掉
- `--max-drawdown 0.18`: 近 30 天最大回撤不能超过 18%
- `--max-leverage 3`: 当前总持仓名义价值不能超过账户净值的 3 倍
- `--max-positions 10`: 当前同时开的仓位数量不能超过 10 个
- `--min-score 60`: 综合评分低于 60 的地址不要
- `--days 30`: 用最近 30 天的数据做交易、收益和活跃度统计
- `--pause 1.0`: 每次 API 请求之间暂停 1 秒，减少限流
- `--max-retries 6`: 请求失败或被限流时，最多重试 6 次
- `--retry-backoff 3`: 重试等待时间按指数递增，基准是 3 秒
- `--auto-final`: 发现完候选池后，自动继续分析、过滤、打分，并输出最终名单
- `--auto-final-count 20`: 最终名单最多保留前 20 个地址
- `--discover-out .\hyperliquid_discovered.txt`: 输出发现阶段得到的候选池文本文件
- `--discover-csv-out .\hyperliquid_discovered.csv`: 输出发现阶段的详细元数据 CSV，包括来源和 context
- `--final-out .\hyperliquid_addresses.final20.txt`: 输出最终保留下来的地址文本文件
- `--final-csv-out .\hyperliquid_final20.csv`: 输出最终名单的详细评分 CSV
- `--failed-out .\hyperliquid_final20_failed.csv`: 输出失败地址和失败阶段，方便后面补跑

Output files from the one-command flow:

- `hyperliquid_discovered.txt`: first-layer candidate pool
- `hyperliquid_discovered.csv`: discovered pool with `sources` and `context`
- `hyperliquid_addresses.final20.txt`: final address shortlist. When it is generated from `--discover-pool --auto-final`, each kept address is preceded by a source annotation comment
- `hyperliquid_final20.csv`: scored final rows
- `hyperliquid_final20_failed.csv`: addresses that failed during discovery or scoring

How discovery works:

- Vault side: starts from your seed file, confirms each address with official `userRole`, then expands each vault through official `vaultDetails`
- Leaderboard side: pulls official rows from `https://stats-data.hyperliquid.xyz/Mainnet/leaderboard`
- Merge step: deduplicates addresses and records where each address came from in `sources` and `context`
- Next step: run the normal scoring mode on the discovered pool, instead of manually copying addresses from the website

Discovery source types:

- `seed`: came directly from your seed file
- `vault_leader`: leader address discovered from a vault's official `vaultDetails`
- `related_vault`: related vault address discovered from a vault's official `vaultDetails`
- `official_leaderboard`: address pulled from Hyperliquid's official leaderboard

Metric cheat sheet:

- `current_positions`: 当前一共开着多少个仓。数字越大，说明同时做的币越多，越像分散铺仓或高频组合，不一定适合跟。
- `month_drawdown`: 近 30 天里，从阶段最高净值往下回撤过多少。比如 `0.18` 就是这 30 天里最大回撤 `18%`。
- `all_time_drawdown`: 全历史最大回撤。这个更接近页面上常见的 `Max Drawdown`，适合看这个地址长期是不是稳。
- `all_time_pnl`: 从开始交易到现在，一共赚了多少钱。这个为负，说明长期下来还没真正赚钱。
- `win_rate`: 有实现盈亏的平仓里，赚钱单占多少。高不一定就好，因为有的人靠小赚大亏也能把胜率做高。
- `leverage`: 当前总仓位名义价值除以账户净值。比如账户 `10 万`，总仓位 `20 万`，杠杆就是 `2`。你现在用的 `--max-leverage 3`，意思是过滤掉当前仓位超过净值 3 倍的人。

How to read them together:

- 先看 `all_time_pnl` 和 `all_time_drawdown`。长期没赚钱，或者历史最大回撤特别大，通常先淘汰。
- 再看 `month_drawdown` 和 `month_pnl`。近 30 天还在赚钱、而且回撤不大，说明最近状态还在线。
- 再看 `current_positions` 和 `leverage`。同时开的仓太多，或者当前杠杆太高，说明风格可能太激进，不适合跟。
- 最后看 `win_rate`。它只能当辅助参考，不能单独决定去留。

Simple keep / watch / drop rule:

- `keep`: 长期赚钱，近 30 天也赚钱，`month_drawdown` 低，`all_time_drawdown` 不夸张，持仓数量不多，杠杆不高。
- `watch`: 近 30 天不错，但历史回撤偏大，或者最近空仓、活跃度偏低，需要继续观察。
- `drop`: 近 30 天亏钱，历史长期不赚钱，当前持仓太多，或者杠杆和回撤明显过大。

Notes:

- `portfolio` pnl is sampled and is useful for screening, not precise accounting.
- `userFillsByTime` is limited by Hyperliquid to recent fills only, so older or
  extremely high-frequency accounts may be partially observed.
- When Hyperliquid rate-limits requests with `429`, increase `--pause`, and use
  `--max-retries` plus `--retry-backoff` so the script can retry instead of
  dropping addresses immediately.
- `--failed-out` writes addresses that could not be analyzed, together with the
  failing API stage, so you can rerun only the unresolved names later.
- A practical workflow is: use `--discover-pool` to build the first candidate pool,
  then feed that output back into the normal scoring mode for stricter filtering.

## Hyperliquid Monitor

Files added:

- `hyperliquid_monitor.py`
- `hyperliquid_monitor_config.example.json`
- `hyperliquid_monitor.service.example`

What it does:

- polls Hyperliquid official `userFillsByTime` and `clearinghouseState`
- tracks new fills and position changes for your address list
- sends alerts to Telegram and Feishu
- keeps a local JSON state file so restart will not resend old history

Key behavior:

- first run only builds a baseline, it does not push historical fills
- later runs only push new fills and position changes
- the script reloads the addresses file every cycle, so you can update `final20.txt` without restarting the service

Config file example:

```json
{
  "addresses_file": "./hyperliquid_addresses.final20.txt",
  "state_file": "./hyperliquid_monitor_state.json",
  "poll_seconds": 30,
  "fills_lookback_minutes": 720,
  "fill_overlap_seconds": 60,
  "timezone": "Asia/Shanghai",
  "heartbeat_hours": 12,
  "telegram_bot_token": "",
  "telegram_chat_id": "",
  "feishu_webhook": ""
}
```

Important config meanings:

- `addresses_file`: 监听地址文件，通常直接用 `hyperliquid_addresses.final20.txt`
- `state_file`: 本地状态文件，记录上次看到的成交和仓位
- `poll_seconds`: 每隔多少秒轮询一次
- `fills_lookback_minutes`: 单次补抓成交的最大回看窗口，防止服务短暂中断后完全漏单
- `fill_overlap_seconds`: 每次抓成交时向前重叠一点时间，避免边界时间漏单
- `heartbeat_hours`: 每隔多少小时发一次“服务还活着”的心跳消息
- `telegram_bot_token` / `telegram_chat_id`: Telegram 机器人参数
- `feishu_webhook`: 飞书群机器人的 webhook

Run once locally:

```powershell
python .\hyperliquid_monitor.py `
  --config .\hyperliquid_monitor_config.example.json `
  --once `
  --notify-startup
```

Ubuntu deployment:

1. Upload these files to the server:
   - `hyperliquid_monitor.py`
   - `hyperliquid_smart_money.py`
   - `hyperliquid_addresses.final20.txt`
   - `hyperliquid_monitor_config.example.json`
2. Rename the config:

   ```bash
   cp hyperliquid_monitor_config.example.json hyperliquid_monitor_config.json
   ```

3. Edit `hyperliquid_monitor_config.json` and fill:
   - `telegram_bot_token`
   - `telegram_chat_id`
   - `feishu_webhook`

4. Test one cycle:

   ```bash
   python3 hyperliquid_monitor.py --config ./hyperliquid_monitor_config.json --once --notify-startup
   ```

5. Install as systemd service:

   ```bash
   sudo cp hyperliquid_monitor.service.example /etc/systemd/system/hyperliquid-monitor.service
   sudo systemctl daemon-reload
   sudo systemctl enable hyperliquid-monitor
   sudo systemctl start hyperliquid-monitor
   sudo systemctl status hyperliquid-monitor
   ```

Useful service commands:

```bash
sudo journalctl -u hyperliquid-monitor -f
sudo systemctl restart hyperliquid-monitor
sudo systemctl stop hyperliquid-monitor
```

Direct command on Ubuntu:

```bash
python3 hyperliquid_monitor.py \
  --addresses-file ./hyperliquid_addresses.final20.txt \
  --state-file ./hyperliquid_monitor_state.json \
  --poll-seconds 30 \
  --telegram-bot-token "<token>" \
  --telegram-chat-id "<chat_id>" \
  --feishu-webhook "<webhook>"
```

Optional switches:

- `--notify-errors`: 请求报错时也推送消息
- `--no-fill-alerts`: 只看仓位变化，不看成交
- `--no-position-alerts`: 只看成交，不看仓位变化
- `--once`: 只跑一轮，适合测试

Telegram message flow:

- bot token 用于调用 Telegram Bot API
- chat id 表示消息发到哪个私聊 / 群
- 如果只配 Telegram，不配飞书，也可以正常工作

Feishu message flow:

- 在飞书群里添加自定义机器人
- 把机器人 webhook 填到 `feishu_webhook`
- 如果只配飞书，不配 Telegram，也可以正常工作
