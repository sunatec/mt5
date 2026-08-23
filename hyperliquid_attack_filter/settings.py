from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


BASE_DIR = Path(__file__).resolve().parent
DEFAULT_OUTPUT_DIR = BASE_DIR / "output"


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Build an aggressive Hyperliquid address watchlist for small-account growth."
    )
    parser.add_argument("--config", help="Optional JSON config file.")
    parser.add_argument("--seed-file", help="Optional text file with one manual seed address per line.")
    parser.add_argument("--address", action="append", default=[], help="Extra manual seed address.")
    parser.add_argument("--days", type=int, help="Lookback days for fills scoring.")
    parser.add_argument("--timeout", type=float, help="HTTP timeout in seconds.")
    parser.add_argument("--pause", type=float, help="Pause between API requests in seconds.")
    parser.add_argument("--max-retries", type=int, help="Max retries for transient requests.")
    parser.add_argument("--retry-backoff", type=float, help="Base retry backoff in seconds.")
    parser.add_argument("--min-account-value", type=float, help="Minimum current account value.")
    parser.add_argument("--max-account-value", type=float, help="Maximum current account value.")
    parser.add_argument("--max-drawdown", type=float, help="Maximum 30d drawdown ratio.")
    parser.add_argument("--max-leverage", type=float, help="Maximum leverage ratio.")
    parser.add_argument("--min-leverage", type=float, help="Minimum leverage ratio.")
    parser.add_argument("--max-positions", type=int, help="Maximum open position count.")
    parser.add_argument("--min-score", type=float, help="Minimum total attack score.")
    parser.add_argument("--min-attack-score", type=float, help="Minimum edge score.")
    parser.add_argument("--min-copyability-score", type=float, help="Minimum copyability score.")
    parser.add_argument("--min-fills", type=int, help="Minimum fills in lookback.")
    parser.add_argument("--min-active-days", type=int, help="Minimum active days in lookback.")
    parser.add_argument("--min-win-rate", type=float, help="Minimum close-trade win rate.")
    parser.add_argument(
        "--max-fee-to-volume",
        type=float,
        help="Maximum fee divided by traded volume. 0 disables it.",
    )
    parser.add_argument(
        "--min-median-gap-hours",
        type=float,
        help="Minimum median gap between fills. Lower usually means too fast to mirror.",
    )
    parser.add_argument(
        "--max-median-gap-hours",
        type=float,
        help="Maximum median gap between fills. Higher usually means too inactive.",
    )
    parser.add_argument(
        "--min-avg-hold-minutes",
        type=float,
        help="Minimum average completed holding time in minutes.",
    )
    parser.add_argument(
        "--max-trades-per-day",
        type=float,
        help="Maximum average fills per active day.",
    )
    parser.add_argument(
        "--max-add-on-rate",
        type=float,
        help="Maximum share of add-on actions among non-open actions. 0 disables it.",
    )
    parser.add_argument(
        "--max-rapid-flip-rate",
        type=float,
        help="Maximum share of rapid flip actions. 0 disables it.",
    )
    parser.add_argument(
        "--rapid-flip-minutes",
        type=float,
        help="A flip faster than this many minutes counts as a rapid flip.",
    )
    parser.add_argument(
        "--max-non-major-share",
        type=float,
        help="Maximum share of fills outside major coins. 0 disables it.",
    )
    parser.add_argument(
        "--min-payoff-ratio",
        type=float,
        help="Minimum average winning trade size divided by average losing trade size.",
    )
    parser.add_argument(
        "--min-alt-profit-share",
        type=float,
        help="Minimum share of positive realized pnl that comes from non-major coins.",
    )
    parser.add_argument(
        "--min-analysis-confidence",
        type=float,
        help="Minimum confidence that the fill history is sufficiently rich for screening.",
    )
    parser.add_argument("--discover-limit", type=int, help="Limit number of seed addresses expanded.")
    parser.add_argument("--vault-limit", type=int, help="How many vault summary rows to accept before stopping.")
    parser.add_argument("--min-vault-tvl", type=float, help="Minimum vault TVL for first-pass vault screening.")
    parser.add_argument(
        "--max-vault-drawdown",
        type=float,
        help="Maximum vault drawdown in first-pass vault screening. 0 disables it.",
    )
    parser.add_argument(
        "--max-vault-positions",
        type=int,
        help="Maximum open positions allowed in first-pass vault screening. 0 disables it.",
    )
    parser.add_argument(
        "--min-vault-attack-value",
        type=float,
        help="Minimum vault APY/30d-return style metric in first-pass vault screening.",
    )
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
    parser.add_argument("--csv-file", help="Output CSV file path.")
    parser.add_argument(
        "--account-range-only",
        action="store_true",
        help="Only output discovered addresses that match the configured account value range.",
    )
    parser.add_argument("--account-range-output-file", help="Output file path for account-range-only mode.")
    parser.add_argument("--show-all", action="store_true", help="Print all analyzed rows.")
    parser.add_argument("--no-cache", action="store_true", help="Ignore all caches and run full discovery and analysis.")
    parser.add_argument("--cache-ttl", type=float, help="Cache TTL in hours (default 24).")
    parser.add_argument("--cache-dir", help="Directory for cache files (default <output_dir>/cache).")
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

    DEFAULT_OUTPUT_DIR.mkdir(parents=True, exist_ok=True)

    settings = argparse.Namespace(**vars(args))
    seed_file = pick_value(args.seed_file, config, "seed_file", "")
    settings.seed_file = str(seed_file).strip() if seed_file not in (None, "") else ""
    settings.address = list(args.address or []) + list(config.get("addresses", []))
    settings.days = int(pick_value(args.days, config, "days", 30))
    settings.timeout = float(pick_value(args.timeout, config, "timeout", 20.0))
    settings.pause = float(pick_value(args.pause, config, "pause", 0.35))
    settings.max_retries = int(pick_value(args.max_retries, config, "max_retries", 4))
    settings.retry_backoff = float(pick_value(args.retry_backoff, config, "retry_backoff", 2.0))
    settings.min_account_value = float(pick_value(args.min_account_value, config, "min_account_value", 5_000.0))
    settings.max_account_value = float(pick_value(args.max_account_value, config, "max_account_value", 10_000.0))
    settings.max_drawdown = float(pick_value(args.max_drawdown, config, "max_drawdown", 0.35))
    settings.max_leverage = float(pick_value(args.max_leverage, config, "max_leverage", 8.0))
    settings.min_leverage = float(pick_value(args.min_leverage, config, "min_leverage", 1.2))
    settings.max_positions = int(pick_value(args.max_positions, config, "max_positions", 6))
    settings.min_score = float(pick_value(args.min_score, config, "min_score", 60.0))
    settings.min_attack_score = float(pick_value(args.min_attack_score, config, "min_attack_score", 30.0))
    settings.min_copyability_score = float(
        pick_value(args.min_copyability_score, config, "min_copyability_score", 24.0)
    )
    settings.min_fills = int(pick_value(args.min_fills, config, "min_fills", 25))
    settings.min_active_days = int(pick_value(args.min_active_days, config, "min_active_days", 7))
    settings.min_win_rate = float(pick_value(args.min_win_rate, config, "min_win_rate", 0.42))
    settings.max_fee_to_volume = float(pick_value(args.max_fee_to_volume, config, "max_fee_to_volume", 0.0035))
    settings.min_median_gap_hours = float(
        pick_value(args.min_median_gap_hours, config, "min_median_gap_hours", 0.0)
    )
    settings.max_median_gap_hours = float(
        pick_value(args.max_median_gap_hours, config, "max_median_gap_hours", 72.0)
    )
    settings.min_avg_hold_minutes = float(
        pick_value(args.min_avg_hold_minutes, config, "min_avg_hold_minutes", 3.0)
    )
    settings.max_trades_per_day = float(
        pick_value(args.max_trades_per_day, config, "max_trades_per_day", 3.0)
    )
    settings.max_add_on_rate = float(
        pick_value(args.max_add_on_rate, config, "max_add_on_rate", 0.35)
    )
    settings.max_rapid_flip_rate = float(
        pick_value(args.max_rapid_flip_rate, config, "max_rapid_flip_rate", 0.25)
    )
    settings.rapid_flip_minutes = float(
        pick_value(args.rapid_flip_minutes, config, "rapid_flip_minutes", 5.0)
    )
    settings.max_non_major_share = float(
        pick_value(args.max_non_major_share, config, "max_non_major_share", 0.35)
    )
    settings.min_payoff_ratio = float(
        pick_value(args.min_payoff_ratio, config, "min_payoff_ratio", 1.8)
    )
    settings.min_alt_profit_share = float(
        pick_value(args.min_alt_profit_share, config, "min_alt_profit_share", 0.4)
    )
    settings.min_analysis_confidence = float(
        pick_value(args.min_analysis_confidence, config, "min_analysis_confidence", 0.45)
    )
    settings.require_month_pnl_positive = bool(
        config.get("require_month_pnl_positive", True)
    )
    settings.require_week_pnl_positive = bool(
        config.get("require_week_pnl_positive", False)
    )
    settings.max_loss_to_gain_ratio = float(
        pick_value(None, config, "max_loss_to_gain_ratio", 0.0)
    )
    settings.min_liquidation_safe_proxy = float(
        pick_value(None, config, "min_liquidation_safe_proxy", 0.0)
    )
    settings.discover_limit = int(pick_value(args.discover_limit, config, "discover_limit", 20))
    settings.vault_limit = int(pick_value(args.vault_limit, config, "vault_limit", 40))
    settings.min_vault_tvl = float(pick_value(args.min_vault_tvl, config, "min_vault_tvl", 50_000.0))
    settings.max_vault_drawdown = float(
        pick_value(args.max_vault_drawdown, config, "max_vault_drawdown", 0.50)
    )
    settings.max_vault_positions = int(
        pick_value(args.max_vault_positions, config, "max_vault_positions", 8)
    )
    settings.min_vault_attack_value = float(
        pick_value(args.min_vault_attack_value, config, "min_vault_attack_value", 0.0)
    )
    settings.leaderboard_limit = int(pick_value(args.leaderboard_limit, config, "leaderboard_limit", 120))
    settings.include_related_vaults = bool(
        args.include_related_vaults or config.get("include_related_vaults", True)
    )
    settings.include_vaults = bool(args.include_vaults or config.get("include_vaults", False))
    settings.include_subaccounts = bool(
        args.include_subaccounts or config.get("include_subaccounts", False)
    )
    settings.max_watchlist = int(pick_value(args.max_watchlist, config, "max_watchlist", 20))
    settings.output_file = str(
        pick_value(
            args.output_file,
            config,
            "output_file",
            str(DEFAULT_OUTPUT_DIR / "hyperliquid_addresses.attack_watchlist.txt"),
        )
    )
    settings.csv_file = str(
        pick_value(
            args.csv_file,
            config,
            "csv_file",
            str(DEFAULT_OUTPUT_DIR / "hyperliquid_attack_scores.csv"),
        )
    )
    settings.account_range_only = bool(args.account_range_only or config.get("account_range_only", False))
    settings.account_range_output_file = str(
        pick_value(
            args.account_range_output_file,
            config,
            "account_range_output_file",
            str(DEFAULT_OUTPUT_DIR / "hyperliquid_addresses.account_range.txt"),
        )
    )
    settings.show_all = bool(args.show_all or config.get("show_all", False))
    settings.no_cache = bool(args.no_cache or config.get("no_cache", False))
    settings.cache_ttl = float(pick_value(args.cache_ttl, config, "cache_ttl", 24.0))
    settings.cache_dir = str(
        pick_value(args.cache_dir, config, "cache_dir", str(DEFAULT_OUTPUT_DIR / "cache"))
    )
    settings.progress = lambda message: print(message, file=sys.stderr, flush=True)
    return settings
