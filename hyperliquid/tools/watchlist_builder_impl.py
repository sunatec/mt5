#!/usr/bin/env python3
"""
Build a Hyperliquid watchlist of high-quality addresses for monitoring.

This script discovers candidate addresses from official sources, analyzes them
with official info endpoints, and writes a shortlist that can be consumed by
hyperliquid_monitor.py.
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from dataclasses import asdict, dataclass
from datetime import datetime
from pathlib import Path

from hyperliquid.tools.smart_money import (
    UTC,
    CandidateResult,
    DEFAULT_DISCOVER_SEED_PATH,
    DiscoveredAddress,
    OUTPUT_DIR,
    FailedAddress,
    analyze_addresses,
    discover_candidate_pool,
    format_money,
    format_pct,
    write_failed_csv,
)


DEFAULT_WATCHLIST_OUT = OUTPUT_DIR / "hyperliquid_addresses.watchlist.txt"


@dataclass
class WatchlistRow:
    address: str
    role: str
    score: float
    verdict: str
    account_value: float
    total_ntl_pos: float
    leverage: float
    current_positions: int
    month_pnl: float
    week_pnl: float
    all_time_pnl: float
    month_drawdown: float
    all_time_drawdown: float
    realized_pnl_lookback: float
    traded_volume_lookback: float
    fees_lookback: float
    fee_to_volume: float
    close_trades: int
    win_rate: float
    fills: int
    active_days: int
    maker_ratio: float
    last_fill_time: str
    notes: str
    sources: str
    source_context: str
    exclude_reasons: str


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Discover and shortlist Hyperliquid addresses for monitoring."
    )
    parser.add_argument(
        "--config",
        help="Optional JSON config file.",
    )
    parser.add_argument(
        "--seed-file",
        default=str(DEFAULT_DISCOVER_SEED_PATH),
        help="Seed file used for vault-based discovery. Default: hyperliquid_addresses.official20.txt",
    )
    parser.add_argument(
        "--address",
        action="append",
        default=[],
        help="Additional seed address. Can be passed multiple times.",
    )
    parser.add_argument(
        "--days",
        type=int,
        default=30,
        help="Lookback window used for fills analysis. Default: 30",
    )
    parser.add_argument(
        "--dex",
        default="",
        help="Perp dex name. Empty string uses the default perp dex.",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=20.0,
        help="HTTP timeout in seconds. Default: 20",
    )
    parser.add_argument(
        "--pause",
        type=float,
        default=0.6,
        help="Delay between requests in seconds. Default: 0.6",
    )
    parser.add_argument(
        "--max-retries",
        type=int,
        default=4,
        help="Maximum retries for transient requests. Default: 4",
    )
    parser.add_argument(
        "--retry-backoff",
        type=float,
        default=2.0,
        help="Base seconds for exponential retry backoff. Default: 2.0",
    )
    parser.add_argument(
        "--discover-limit",
        type=int,
        default=20,
        help="Limit how many seed vaults are expanded. 0 disables it. Default: 20",
    )
    parser.add_argument(
        "--discover-leaderboard-limit",
        type=int,
        default=80,
        help="How many official leaderboard rows to include in discovery. Default: 80",
    )
    parser.add_argument(
        "--discover-include-related-vaults",
        action="store_true",
        help="Also include related child vaults discovered from vaultDetails.",
    )
    parser.add_argument(
        "--no-discover-leaders",
        action="store_true",
        help="Do not include leader addresses discovered from vaultDetails.",
    )
    parser.add_argument(
        "--include-vaults",
        action="store_true",
        help="Keep vault addresses in the final watchlist.",
    )
    parser.add_argument(
        "--include-subaccounts",
        action="store_true",
        help="Keep subaccount addresses in the final watchlist.",
    )
    parser.add_argument(
        "--min-account-value",
        type=float,
        default=20_000.0,
        help="Minimum current account value. Default: 20000",
    )
    parser.add_argument(
        "--max-drawdown",
        type=float,
        default=0.20,
        help="Maximum 30d drawdown ratio. Default: 0.20",
    )
    parser.add_argument(
        "--max-leverage",
        type=float,
        default=3.0,
        help="Maximum total notional / account value. Default: 3.0",
    )
    parser.add_argument(
        "--max-positions",
        type=int,
        default=10,
        help="Maximum open position count. 0 disables it. Default: 10",
    )
    parser.add_argument(
        "--min-score",
        type=float,
        default=65.0,
        help="Minimum quality score. Default: 65",
    )
    parser.add_argument(
        "--min-fills",
        type=int,
        default=20,
        help="Minimum fills in the lookback window. Default: 20",
    )
    parser.add_argument(
        "--min-active-days",
        type=int,
        default=5,
        help="Minimum active trading days in the lookback window. Default: 5",
    )
    parser.add_argument(
        "--min-win-rate",
        type=float,
        default=0.50,
        help="Minimum close-trade win rate in the lookback window. Default: 0.50",
    )
    parser.add_argument(
        "--max-fee-to-volume",
        type=float,
        default=0.0025,
        help="Maximum fee / volume ratio. 0 disables it. Default: 0.0025",
    )
    parser.add_argument(
        "--max-watchlist",
        type=int,
        default=30,
        help="Maximum number of addresses written to the final watchlist. Default: 30",
    )
    parser.add_argument(
        "--watchlist-out",
        default=str(DEFAULT_WATCHLIST_OUT),
        help="Text file for the final watchlist. Default: hyperliquid_addresses.watchlist.txt",
    )
    parser.add_argument(
        "--csv-out",
        help="Optional CSV file for kept watchlist rows.",
    )
    parser.add_argument(
        "--json-out",
        help="Optional JSON file for kept watchlist rows.",
    )
    parser.add_argument(
        "--failed-out",
        help="Optional CSV file for discovery or analysis failures.",
    )
    parser.add_argument(
        "--show-all",
        action="store_true",
        help="Print all analyzed addresses instead of only the kept watchlist.",
    )
    return parser.parse_args()


def load_json(path: Path) -> dict[str, object]:
    if not path.exists():
        raise FileNotFoundError(f"Config file not found: {path}")
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Config file must contain a JSON object: {path}")
    return data


def pick_value(cli_value: object, config: dict[str, object], key: str, default: object) -> object:
    if cli_value not in (None, ""):
        return cli_value
    if key in config and config[key] not in (None, ""):
        return config[key]
    return default


def build_settings(args: argparse.Namespace) -> argparse.Namespace:
    config: dict[str, object] = {}
    if args.config:
        config = load_json(Path(args.config))

    settings = argparse.Namespace(**vars(args))
    settings.seed_file = str(pick_value(args.seed_file, config, "seed_file", str(DEFAULT_DISCOVER_SEED_PATH)))
    settings.days = int(pick_value(args.days, config, "days", 30))
    settings.dex = str(pick_value(args.dex, config, "dex", ""))
    settings.timeout = float(pick_value(args.timeout, config, "timeout", 20.0))
    settings.pause = float(pick_value(args.pause, config, "pause", 0.6))
    settings.max_retries = int(pick_value(args.max_retries, config, "max_retries", 4))
    settings.retry_backoff = float(pick_value(args.retry_backoff, config, "retry_backoff", 2.0))
    settings.discover_limit = int(pick_value(args.discover_limit, config, "discover_limit", 20))
    settings.discover_leaderboard_limit = int(
        pick_value(args.discover_leaderboard_limit, config, "discover_leaderboard_limit", 80)
    )
    settings.discover_include_related_vaults = bool(
        args.discover_include_related_vaults or config.get("discover_include_related_vaults", False)
    )
    settings.no_discover_leaders = bool(
        args.no_discover_leaders or config.get("no_discover_leaders", False)
    )
    settings.include_vaults = bool(args.include_vaults or config.get("include_vaults", False))
    settings.include_subaccounts = bool(
        args.include_subaccounts or config.get("include_subaccounts", False)
    )
    settings.min_account_value = float(
        pick_value(args.min_account_value, config, "min_account_value", 20_000.0)
    )
    settings.max_drawdown = float(pick_value(args.max_drawdown, config, "max_drawdown", 0.20))
    settings.max_leverage = float(pick_value(args.max_leverage, config, "max_leverage", 3.0))
    settings.max_positions = int(pick_value(args.max_positions, config, "max_positions", 10))
    settings.min_score = float(pick_value(args.min_score, config, "min_score", 65.0))
    settings.min_fills = int(pick_value(args.min_fills, config, "min_fills", 20))
    settings.min_active_days = int(
        pick_value(args.min_active_days, config, "min_active_days", 5)
    )
    settings.min_win_rate = float(pick_value(args.min_win_rate, config, "min_win_rate", 0.50))
    settings.max_fee_to_volume = float(
        pick_value(args.max_fee_to_volume, config, "max_fee_to_volume", 0.0025)
    )
    settings.max_watchlist = int(pick_value(args.max_watchlist, config, "max_watchlist", 30))
    settings.watchlist_out = str(
        pick_value(args.watchlist_out, config, "watchlist_out", str(DEFAULT_WATCHLIST_OUT))
    )
    settings.csv_out = pick_value(args.csv_out, config, "csv_out", None)
    settings.json_out = pick_value(args.json_out, config, "json_out", None)
    settings.failed_out = pick_value(args.failed_out, config, "failed_out", None)
    return settings


def build_exclude_reasons(result: CandidateResult, args: argparse.Namespace) -> list[str]:
    reasons: list[str] = []
    if result.score < args.min_score:
        reasons.append(f"score<{args.min_score:g}")
    if result.account_value < args.min_account_value:
        reasons.append(f"account_value<{args.min_account_value:g}")
    if result.month_pnl <= 0:
        reasons.append("month_pnl<=0")
    if result.all_time_pnl <= 0:
        reasons.append("all_time_pnl<=0")
    if result.month_drawdown > args.max_drawdown:
        reasons.append(f"month_drawdown>{args.max_drawdown:.2f}")
    if result.leverage > args.max_leverage:
        reasons.append(f"leverage>{args.max_leverage:g}")
    if args.max_positions > 0 and result.current_positions > args.max_positions:
        reasons.append(f"positions>{args.max_positions}")
    if result.fills < args.min_fills:
        reasons.append(f"fills<{args.min_fills}")
    if result.active_days < args.min_active_days:
        reasons.append(f"active_days<{args.min_active_days}")
    if result.win_rate < args.min_win_rate:
        reasons.append(f"win_rate<{args.min_win_rate:.2f}")
    if args.max_fee_to_volume > 0 and result.fee_to_volume > args.max_fee_to_volume:
        reasons.append(f"fee_to_volume>{args.max_fee_to_volume:.4f}")
    if result.role == "vault" and not args.include_vaults:
        reasons.append("vault_excluded")
    if result.role == "subaccount" and not args.include_subaccounts:
        reasons.append("subaccount_excluded")
    if result.role not in {"user", "vault", "subaccount"}:
        reasons.append(f"role={result.role}")
    return reasons


def to_watchlist_row(
    result: CandidateResult,
    discovered: DiscoveredAddress | None,
    exclude_reasons: list[str],
) -> WatchlistRow:
    return WatchlistRow(
        address=result.address,
        role=result.role,
        score=result.score,
        verdict=result.verdict,
        account_value=result.account_value,
        total_ntl_pos=result.total_ntl_pos,
        leverage=result.leverage,
        current_positions=result.current_positions,
        month_pnl=result.month_pnl,
        week_pnl=result.week_pnl,
        all_time_pnl=result.all_time_pnl,
        month_drawdown=result.month_drawdown,
        all_time_drawdown=result.all_time_drawdown,
        realized_pnl_lookback=result.realized_pnl_lookback,
        traded_volume_lookback=result.traded_volume_lookback,
        fees_lookback=result.fees_lookback,
        fee_to_volume=result.fee_to_volume,
        close_trades=result.close_trades,
        win_rate=result.win_rate,
        fills=result.fills,
        active_days=result.active_days,
        maker_ratio=result.maker_ratio,
        last_fill_time=result.last_fill_time,
        notes=result.notes,
        sources=discovered.sources if discovered else "",
        source_context=discovered.context if discovered else "",
        exclude_reasons=", ".join(exclude_reasons),
    )


def print_watchlist_table(rows: list[WatchlistRow]) -> None:
    if not rows:
        print("No watchlist addresses matched the current filters.")
        return

    headers = ["score", "role", "addr", "acct", "mon_pnl", "mon_dd", "lev", "win", "days", "src"]
    table_rows: list[list[str]] = []
    for item in rows:
        table_rows.append(
            [
                f"{item.score:.1f}",
                item.role,
                f"{item.address[:8]}...{item.address[-6:]}",
                format_money(item.account_value),
                format_money(item.month_pnl),
                format_pct(item.month_drawdown),
                f"{item.leverage:.2f}",
                format_pct(item.win_rate),
                str(item.active_days),
                item.sources if len(item.sources) <= 18 else item.sources[:15] + "...",
            ]
        )

    widths = [len(header) for header in headers]
    for row in table_rows:
        for idx, cell in enumerate(row):
            widths[idx] = max(widths[idx], len(cell))

    print("  ".join(header.ljust(widths[idx]) for idx, header in enumerate(headers)))
    print("  ".join("-" * width for width in widths))
    for row in table_rows:
        print("  ".join(cell.ljust(widths[idx]) for idx, cell in enumerate(row)))


def write_watchlist_text(path: Path, rows: list[WatchlistRow], args: argparse.Namespace) -> None:
    lines = [
        f"# Hyperliquid watchlist generated on {datetime.now(tz=UTC).date().isoformat()}",
        "# Built for monitoring with official discovery + official info endpoints.",
        f"# - lookback_days = {args.days}",
        f"# - min_account_value = {args.min_account_value:g}",
        f"# - max_drawdown = {args.max_drawdown:.2f}",
        f"# - max_leverage = {args.max_leverage:g}",
        f"# - max_positions = {args.max_positions}" if args.max_positions > 0 else "# - max_positions disabled",
        f"# - min_score = {args.min_score:g}",
        f"# - min_fills = {args.min_fills}",
        f"# - min_active_days = {args.min_active_days}",
        f"# - min_win_rate = {args.min_win_rate:.2f}",
        f"# - max_fee_to_volume = {args.max_fee_to_volume:.4f}" if args.max_fee_to_volume > 0 else "# - max_fee_to_volume disabled",
        f"# - max_watchlist = {args.max_watchlist}",
        "#",
        "# Comments below each address capture discovery source and key metrics.",
    ]
    for item in rows:
        lines.append(
            "# "
            f"role={item.role} | score={item.score:.1f} | acct={item.account_value:.2f} | "
            f"30d_pnl={item.month_pnl:.2f} | 30d_dd={item.month_drawdown:.4f} | lev={item.leverage:.2f} | "
            f"fills={item.fills} | active_days={item.active_days} | win_rate={item.win_rate:.4f} | "
            f"sources={item.sources or '-'} | context={item.source_context or '-'}"
        )
        lines.append(item.address)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_csv(path: Path, rows: list[WatchlistRow]) -> None:
    if not rows:
        path.write_text("", encoding="utf-8")
        return
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(asdict(rows[0]).keys()))
        writer.writeheader()
        for item in rows:
            writer.writerow(asdict(item))


def write_json(path: Path, rows: list[WatchlistRow]) -> None:
    payload = [asdict(item) for item in rows]
    path.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")


def main() -> int:
    args = build_settings(parse_args())
    args.discover_seed_file = args.seed_file
    args.discover_include_leaders = not args.no_discover_leaders

    try:
        discovered, discover_failed = discover_candidate_pool(args)
    except Exception as exc:
        print(f"Discovery failed: {exc}", file=sys.stderr)
        return 1

    if not discovered:
        print("No candidate addresses discovered.", file=sys.stderr)
        if args.failed_out:
            write_failed_csv(Path(args.failed_out), discover_failed)
        return 1

    discovered_map = {item.address: item for item in discovered}
    discovered_addresses = [item.address for item in discovered]

    analyzed, analyze_failed = analyze_addresses(discovered_addresses, args)
    all_failed: list[FailedAddress] = discover_failed + analyze_failed

    rows: list[WatchlistRow] = []
    kept: list[WatchlistRow] = []
    for result in analyzed:
        exclude_reasons = build_exclude_reasons(result, args)
        row = to_watchlist_row(result, discovered_map.get(result.address), exclude_reasons)
        rows.append(row)
        if not exclude_reasons:
            kept.append(row)

    kept.sort(
        key=lambda item: (
            item.score,
            item.active_days,
            item.account_value,
            item.traded_volume_lookback,
        ),
        reverse=True,
    )
    final_rows = kept[: max(args.max_watchlist, 0)]
    shown_rows = rows if args.show_all else final_rows

    print_watchlist_table(shown_rows)

    watchlist_out = Path(args.watchlist_out)
    write_watchlist_text(watchlist_out, final_rows, args)
    if args.csv_out:
        write_csv(Path(args.csv_out), final_rows)
    if args.json_out:
        write_json(Path(args.json_out), final_rows)
    if args.failed_out:
        write_failed_csv(Path(args.failed_out), all_failed)

    print(
        f"\nDiscovered {len(discovered)} candidates, analyzed {len(analyzed)}, kept {len(kept)}, "
        f"wrote {len(final_rows)} watchlist addresses.",
        file=sys.stderr,
    )
    print(f"watchlist: {watchlist_out}", file=sys.stderr)
    if args.csv_out:
        print(f"csv: {args.csv_out}", file=sys.stderr)
    if args.json_out:
        print(f"json: {args.json_out}", file=sys.stderr)
    if args.failed_out:
        print(f"failed: {args.failed_out}", file=sys.stderr)
    return 0 if final_rows else 1


if __name__ == "__main__":
    raise SystemExit(main())
