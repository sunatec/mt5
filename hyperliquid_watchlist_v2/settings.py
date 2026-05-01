from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any


DEFAULT_OUTPUT_DIR = Path(__file__).with_name("output")
DEFAULT_SEED_FILE = Path(__file__).with_name("seeds.txt")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Discover and build a Hyperliquid watchlist for monitoring."
    )
    parser.add_argument("--config", help="Optional JSON config file.")
    parser.add_argument("--seed-file", help="Text file with one seed address per line.")
    parser.add_argument("--address", action="append", default=[], help="Extra seed address.")
    parser.add_argument("--days", type=int, help="Lookback days for fills scoring.")
    parser.add_argument("--timeout", type=float, help="HTTP timeout in seconds.")
    parser.add_argument("--pause", type=float, help="Pause between API requests in seconds.")
    parser.add_argument("--max-retries", type=int, help="Max retries for transient requests.")
    parser.add_argument("--retry-backoff", type=float, help="Base retry backoff in seconds.")
    parser.add_argument("--min-account-value", type=float, help="Minimum current account value.")
    parser.add_argument("--max-drawdown", type=float, help="Maximum 30d drawdown ratio.")
    parser.add_argument("--max-leverage", type=float, help="Maximum leverage ratio.")
    parser.add_argument("--max-positions", type=int, help="Maximum open position count.")
    parser.add_argument("--min-score", type=float, help="Minimum monitorability score.")
    parser.add_argument("--min-fills", type=int, help="Minimum fills in lookback.")
    parser.add_argument("--min-active-days", type=int, help="Minimum active days in lookback.")
    parser.add_argument("--min-win-rate", type=float, help="Minimum close-trade win rate.")
    parser.add_argument(
        "--max-fee-to-volume",
        type=float,
        help="Maximum fee divided by traded volume. 0 disables it.",
    )
    parser.add_argument("--discover-limit", type=int, help="Limit number of seed addresses expanded.")
    parser.add_argument(
        "--leaderboard-limit",
        type=int,
        help="How many leaderboard rows to ingest during discovery.",
    )
    parser.add_argument(
        "--include-related-vaults",
        action="store_true",
        help="Include child vaults discovered from vaultDetails.",
    )
    parser.add_argument(
        "--include-vaults",
        action="store_true",
        help="Allow vault addresses in the final watchlist.",
    )
    parser.add_argument(
        "--include-subaccounts",
        action="store_true",
        help="Allow subaccount addresses in the final watchlist.",
    )
    parser.add_argument("--max-watchlist", type=int, help="Maximum watchlist size.")
    parser.add_argument("--output-file", help="Output watchlist text file path.")
    parser.add_argument("--show-all", action="store_true", help="Print all analyzed rows.")
    return parser.parse_args()


def load_json(path: Path) -> dict[str, Any]:
    if not path.exists():
        raise FileNotFoundError(f"Config file not found: {path}")
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Config file must contain a JSON object: {path}")
    return data


def pick_value(cli_value: Any, config: dict[str, Any], key: str, default: Any) -> Any:
    if cli_value not in (None, ""):
        return cli_value
    if key in config and config[key] not in (None, ""):
        return config[key]
    return default


def build_settings(args: argparse.Namespace) -> argparse.Namespace:
    config: dict[str, Any] = {}
    if args.config:
        config = load_json(Path(args.config))

    output_dir = DEFAULT_OUTPUT_DIR
    output_dir.mkdir(parents=True, exist_ok=True)

    settings = argparse.Namespace(**vars(args))
    settings.seed_file = str(pick_value(args.seed_file, config, "seed_file", str(DEFAULT_SEED_FILE)))
    settings.address = list(args.address or []) + list(config.get("addresses", []))
    settings.days = int(pick_value(args.days, config, "days", 30))
    settings.timeout = float(pick_value(args.timeout, config, "timeout", 20.0))
    settings.pause = float(pick_value(args.pause, config, "pause", 0.5))
    settings.max_retries = int(pick_value(args.max_retries, config, "max_retries", 4))
    settings.retry_backoff = float(pick_value(args.retry_backoff, config, "retry_backoff", 2.0))
    settings.min_account_value = float(pick_value(args.min_account_value, config, "min_account_value", 20_000.0))
    settings.max_drawdown = float(pick_value(args.max_drawdown, config, "max_drawdown", 0.20))
    settings.max_leverage = float(pick_value(args.max_leverage, config, "max_leverage", 3.0))
    settings.max_positions = int(pick_value(args.max_positions, config, "max_positions", 10))
    settings.min_score = float(pick_value(args.min_score, config, "min_score", 65.0))
    settings.min_fills = int(pick_value(args.min_fills, config, "min_fills", 20))
    settings.min_active_days = int(pick_value(args.min_active_days, config, "min_active_days", 5))
    settings.min_win_rate = float(pick_value(args.min_win_rate, config, "min_win_rate", 0.50))
    settings.max_fee_to_volume = float(pick_value(args.max_fee_to_volume, config, "max_fee_to_volume", 0.0025))
    settings.discover_limit = int(pick_value(args.discover_limit, config, "discover_limit", 20))
    settings.leaderboard_limit = int(pick_value(args.leaderboard_limit, config, "leaderboard_limit", 80))
    settings.include_related_vaults = bool(
        args.include_related_vaults or config.get("include_related_vaults", False)
    )
    settings.include_vaults = bool(args.include_vaults or config.get("include_vaults", False))
    settings.include_subaccounts = bool(
        args.include_subaccounts or config.get("include_subaccounts", False)
    )
    settings.max_watchlist = int(pick_value(args.max_watchlist, config, "max_watchlist", 30))
    settings.output_file = str(
        pick_value(
            args.output_file,
            config,
            "output_file",
            str(output_dir / "hyperliquid_addresses.watchlist.txt"),
        )
    )
    settings.show_all = bool(args.show_all or config.get("show_all", False))
    return settings
