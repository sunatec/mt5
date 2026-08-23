# Hyperliquid Copy Trader

This package is the VPS-oriented implementation area for automatic copy trading
on Hyperliquid.

Files:

- `main.py`: entrypoint
- `settings.py`: config and env loading
- `runtime.py`: target snapshot diffing, sizing, and order execution
- `models.py`: dataclasses
- `requirements.txt`: Python dependencies
- `config.example.json`: example config
- `config_fields.md`: config field reference
- `hyperliquid_copytrader.service.example`: systemd template
- `deploy.md`: step-by-step VPS deployment guide

Sizing modes:

- `fixed_notional`
  Every detected target action uses one fixed notional bucket.
- `proportional`
  Target exposure is mapped to follower exposure by equity ratio and
  `copy_ratio`.

Run on VPS:

```bash
python3 -m venv .venv
./.venv/bin/pip install -r /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/requirements.txt
cp /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.example.json /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.json
export HL_ACCOUNT_ADDRESS=0xYOUR_MAIN_ACCOUNT
export HL_SECRET_KEY=0xYOUR_API_WALLET_PRIVATE_KEY
./.venv/bin/python3 /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/main.py --config /home/ubuntu/hl-monitor/hyperliquid_watchlist_v2/copytrader/config.json --dry-run --once
```

Notes:

- Use an API wallet private key, not your main wallet private key.
- `HL_ACCOUNT_ADDRESS` must be your main trading account address, not the API wallet address.
- `targets_file` can point to the watchlist built by `build_watchlist.py`.
- The first run builds baseline target snapshots and may not produce trades if
  there is no detected change yet.
