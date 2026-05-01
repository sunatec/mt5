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
