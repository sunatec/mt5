# Wallet Monitor

Zerion-first wallet monitor for Ethereum, BNB Chain, Base, and optional Solana
addresses. It polls Zerion wallet transactions, filters out permission events,
deduplicates with SQLite, and sends readable Telegram alerts.

## Setup

1. Copy the sample config:

```powershell
Copy-Item .\config.example.json .\config.json
```

2. Edit `config.json`, or set secrets via environment variables:

```powershell
$env:ZERION_API_KEY="your_zerion_api_key"
$env:TELEGRAM_BOT_TOKEN="your_telegram_bot_token"
$env:TELEGRAM_CHAT_ID="your_chat_id"
```

3. Run one polling pass:

```powershell
python -m wallet_monitor --config .\config.json --once
```

4. Run continuously:

```powershell
python -m wallet_monitor --config .\config.json --loop
```

Use `--dry-run` to print alerts instead of sending Telegram messages.

## Notes

- The configured EVM address is monitored on Ethereum, BNB Chain, and Base.
- Solana needs a separate base58 address. Add it under `wallets` when ready.
- Permission events are excluded: `approve`, `revoke`, and `revoke_delegation`.
- Defaults assume Zerion chain IDs: `ethereum`, `binance-smart-chain`, `base`, `solana`.
- If a chain ID changes, run `python -m wallet_monitor --config .\config.json --list-chains` after adding a Zerion key.

