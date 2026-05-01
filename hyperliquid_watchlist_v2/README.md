# Hyperliquid Watchlist V2

This is a standalone, from-scratch watchlist pipeline.

Layout:

- `api.py`: official Hyperliquid HTTP client
- `discovery.py`: candidate discovery from seeds, vault leaders, related vaults, leaderboard
- `scoring.py`: monitorability scoring
- `watchlist.py`: final selection and text output
- `build_watchlist.py`: CLI entrypoint

Run:

```bash
python3 /Users/mac/Fan/Dev/mt5/hyperliquid_watchlist_v2/build_watchlist.py
```

With config:

```bash
python3 /Users/mac/Fan/Dev/mt5/hyperliquid_watchlist_v2/build_watchlist.py --config /Users/mac/Fan/Dev/mt5/hyperliquid_watchlist_v2/config.example.json
```

Default output:

- `hyperliquid_watchlist_v2/output/hyperliquid_addresses.watchlist.txt`

History export:

```bash
python3 /Users/mac/Fan/Dev/mt5/hyperliquid_watchlist_v2/export_history.py \
  --address 0xa1b6d8efbcb2fb750a84dbc05649fa4968034f04 \
  --days 90
```

This writes:

- `output/history/<address>.fills.csv`
- `output/history/<address>.actions.csv`
- `output/history/<address>.summary.csv`
- `output/history/<address>.export.json`
