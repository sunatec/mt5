from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
from typing import Any


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Hyperliquid VPS copy trader.")
    parser.add_argument("--config", required=True, help="Path to JSON config file.")
    parser.add_argument("--once", action="store_true", help="Run one loop and exit.")
    parser.add_argument("--dry-run", action="store_true", help="Do not place orders.")
    return parser.parse_args()


def load_json(path: Path) -> dict[str, Any]:
    if not path.exists():
        raise FileNotFoundError(f"Config file not found: {path}")
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Config file must contain a JSON object: {path}")
    return data


def env_required(name: str) -> str:
    value = os.getenv(name, "").strip()
    if not value:
        raise ValueError(f"Missing required environment variable: {name}")
    return value


def build_settings(args: argparse.Namespace) -> dict[str, Any]:
    config = load_json(Path(args.config))

    network = str(config.get("network", "mainnet")).lower()
    if network not in {"mainnet", "testnet"}:
        raise ValueError("network must be mainnet or testnet")

    follower = dict(config.get("follower", {}))
    execution = dict(config.get("execution", {}))
    filters = dict(config.get("filters", {}))
    telegram = dict(config.get("telegram", {}))

    mode = str(execution.get("mode", "fixed_notional")).lower()
    if mode not in {"fixed_notional", "proportional"}:
        raise ValueError("execution.mode must be fixed_notional or proportional")

    settings: dict[str, Any] = {
        "config_path": args.config,
        "network": network,
        "poll_seconds": float(config.get("poll_seconds", 2.0)),
        "debounce_ms": int(config.get("debounce_ms", 800)),
        "targets_file": str(config["targets_file"]),
        "state_file": str(config["state_file"]),
        "dry_run": bool(args.dry_run or config.get("dry_run", False)),
        "once": bool(args.once),
        "follower_account_address": str(
            follower.get("account_address")
            or env_required(str(follower.get("account_address_env", "HL_ACCOUNT_ADDRESS")))
        ).lower(),
        "follower_secret_key": env_required(str(follower.get("secret_key_env", "HL_SECRET_KEY"))),
        "execution_mode": mode,
        "fixed_notional_usd": float(execution.get("fixed_notional_usd", 1000)),
        "min_follow_leverage": float(execution.get("min_follow_leverage", 1.0)),
        "copy_ratio": float(execution.get("copy_ratio", 1.0)),
        "min_notional_usd": float(execution.get("min_notional_usd", 200)),
        "max_notional_usd": float(execution.get("max_notional_usd", 5000)),
        "max_total_exposure_usd": float(execution.get("max_total_exposure_usd", 20000)),
        "slippage_bps": float(execution.get("slippage_bps", 15)),
        "reduce_only_on_target_reduce": bool(execution.get("reduce_only_on_target_reduce", True)),
        "allowed_coins": [str(x).upper() for x in filters.get("allowed_coins", [])],
        "excluded_coins": [str(x).upper() for x in filters.get("excluded_coins", [])],
        "min_target_position_change_usd": float(filters.get("min_target_position_change_usd", 1000)),
        "ignore_vaults": bool(filters.get("ignore_vaults", True)),
        "ignore_subaccounts": bool(filters.get("ignore_subaccounts", False)),
        "telegram_enabled": bool(telegram.get("enabled", False)),
        "telegram_bot_token": "",
        "telegram_chat_id": "",
    }

    if settings["telegram_enabled"]:
        settings["telegram_bot_token"] = env_required(str(telegram.get("bot_token_env", "HL_TELEGRAM_BOT_TOKEN")))
        settings["telegram_chat_id"] = env_required(str(telegram.get("chat_id_env", "HL_TELEGRAM_CHAT_ID")))

    return settings
