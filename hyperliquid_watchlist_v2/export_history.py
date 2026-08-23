#!/usr/bin/env python3

from __future__ import annotations

import argparse
import csv
import json
import sys
from collections import defaultdict
from dataclasses import asdict, dataclass
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from hyperliquid_watchlist_v2.api import UTC, HyperliquidClient, get_float, normalize_address
from hyperliquid_watchlist_v2.scoring import summarize_portfolio_interval

POSITION_EPSILON = 1e-9


@dataclass
class TradeRow:
    time: str
    coin: str
    direction: str
    price: float
    size: float
    start_size: float
    end_size: float
    trade_value: float
    fee: float
    closed_pnl: float
    hash: str


@dataclass
class CoinSummary:
    coin: str
    fills: int
    actions: int
    realized_pnl: float
    fees: float
    net_realized_pnl: float
    buy_notional: float
    sell_notional: float
    last_position: float


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Export Hyperliquid fills, inferred actions, and pnl summary for one address."
    )
    parser.add_argument("--address", required=True, help="Hyperliquid address to export.")
    parser.add_argument(
        "--days",
        type=int,
        default=90,
        help="Lookback window in days for userFillsByTime. Default: 90",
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
        default=0.2,
        help="Pause between requests in seconds. Default: 0.2",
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
        "--out-dir",
        default=str(Path(__file__).with_name("output") / "history"),
        help="Output directory. Default: hyperliquid_watchlist_v2/output/history",
    )
    return parser.parse_args()


def format_time_ms(ts_ms: int) -> str:
    return datetime.fromtimestamp(ts_ms / 1000, tz=UTC).strftime("%Y-%m-%d %H:%M:%S")


def fill_direction(fill: dict[str, Any]) -> str:
    raw_dir = str(fill.get("dir") or "").strip()
    if raw_dir:
        lowered = raw_dir.lower()
        if "buy" in lowered or lowered == "b":
            return "buy"
        if "sell" in lowered or lowered == "a":
            return "sell"
    side = str(fill.get("side") or "").strip().upper()
    if side == "B":
        return "buy"
    if side == "A":
        return "sell"
    return side.lower()


def infer_action(position_before: float, signed_fill_size: float, position_after: float) -> tuple[str, str]:
    if abs(position_before) < POSITION_EPSILON and abs(position_after) < POSITION_EPSILON:
        return "flat", "flat"
    if position_before * position_after < 0:
        return "flip", ("long" if position_after > 0 else "short")
    if abs(position_after) > abs(position_before):
        return "open", ("long" if position_after > 0 else "short")
    if abs(position_after) < abs(position_before):
        return "close", ("long" if position_before > 0 else "short")
    return "open", ("long" if position_after > 0 else "short")


def trade_history_label(action: str, position_side: str) -> str:
    if position_side == "flat":
        return "Flat"
    return f"{action.title()} {position_side.title()}"


def normalize_position_size(value: float) -> float:
    if abs(value) < POSITION_EPSILON:
        return 0.0
    return value


def current_positions_from_clearinghouse(state: dict[str, Any]) -> dict[str, float]:
    positions: dict[str, float] = {}
    for item in state.get("assetPositions", []) or []:
        if not isinstance(item, dict):
            continue
        position = item.get("position")
        if not isinstance(position, dict):
            position = item
        coin = str(position.get("coin") or "").upper()
        if not coin:
            continue
        size = get_float(position.get("szi") or position.get("sz") or position.get("size"))
        size = normalize_position_size(size)
        if size == 0.0:
            continue
        positions[coin] = size
    return positions


def infer_initial_positions(
    fills: list[dict[str, Any]],
    current_positions: dict[str, float],
) -> dict[str, float]:
    net_window_change: dict[str, float] = defaultdict(float)
    for fill in fills:
        coin = str(fill.get("coin") or "").upper()
        if not coin:
            continue
        direction = fill_direction(fill)
        size = abs(get_float(fill.get("sz")))
        signed_fill_size = size if direction == "buy" else -size
        net_window_change[coin] += signed_fill_size

    all_coins = set(current_positions) | set(net_window_change)
    return {
        coin: normalize_position_size(current_positions.get(coin, 0.0) - net_window_change.get(coin, 0.0))
        for coin in all_coins
    }


def build_rows(
    fills: list[dict[str, Any]],
    initial_positions: dict[str, float] | None = None,
) -> tuple[list[TradeRow], list[CoinSummary]]:
    rows: list[TradeRow] = []
    running_positions: dict[str, float] = defaultdict(float)
    for coin, size in (initial_positions or {}).items():
        size = normalize_position_size(size)
        if size != 0.0:
            running_positions[coin] = size
    summary_map: dict[str, CoinSummary] = {}

    for fill in fills:
        coin = str(fill.get("coin", "")).upper()
        if not coin:
            continue
        direction = fill_direction(fill)
        price = get_float(fill.get("px"))
        size = abs(get_float(fill.get("sz")))
        signed_fill_size = size if direction == "buy" else -size
        trade_value = price * size
        fee = abs(get_float(fill.get("fee")))
        closed_pnl = get_float(fill.get("closedPnl"))
        ts_ms = int(fill.get("time", 0) or 0)
        before = normalize_position_size(running_positions[coin])
        after = normalize_position_size(before + signed_fill_size)
        running_positions[coin] = after
        action, direction_after = infer_action(before, signed_fill_size, after)

        rows.append(
            TradeRow(
                time=format_time_ms(ts_ms),
                coin=coin,
                direction=trade_history_label(action, direction_after),
                price=price,
                size=size,
                start_size=before,
                end_size=after,
                trade_value=trade_value,
                fee=fee,
                closed_pnl=closed_pnl,
                hash=str(fill.get("hash", "")),
            )
        )

        summary = summary_map.get(coin)
        if summary is None:
            summary = CoinSummary(
                coin=coin,
                fills=0,
                actions=0,
                realized_pnl=0.0,
                fees=0.0,
                net_realized_pnl=0.0,
                buy_notional=0.0,
                sell_notional=0.0,
                last_position=0.0,
            )
            summary_map[coin] = summary
        summary.fills += 1
        summary.actions += 1
        summary.realized_pnl += closed_pnl
        summary.fees += fee
        summary.net_realized_pnl = summary.realized_pnl - summary.fees
        if direction == "buy":
            summary.buy_notional += trade_value
        elif direction == "sell":
            summary.sell_notional += trade_value
        summary.last_position = after

    summaries = sorted(summary_map.values(), key=lambda item: item.net_realized_pnl, reverse=True)
    return rows, summaries


def append_total_summary(rows: list[CoinSummary]) -> list[CoinSummary]:
    total = CoinSummary(
        coin="TOTAL",
        fills=sum(item.fills for item in rows),
        actions=sum(item.actions for item in rows),
        realized_pnl=sum(item.realized_pnl for item in rows),
        fees=sum(item.fees for item in rows),
        net_realized_pnl=sum(item.net_realized_pnl for item in rows),
        buy_notional=sum(item.buy_notional for item in rows),
        sell_notional=sum(item.sell_notional for item in rows),
        last_position=sum(item.last_position for item in rows),
    )
    return rows + [total]


def write_csv(path: Path, rows: list[Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if not rows:
        path.write_text("", encoding="utf-8")
        return
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(asdict(rows[0]).keys()))
        writer.writeheader()
        for row in rows:
            writer.writerow(asdict(row))


def write_json(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")


def main() -> int:
    args = parse_args()
    address = normalize_address(args.address)
    out_dir = Path(args.out_dir)
    client = HyperliquidClient(
        timeout=args.timeout,
        max_retries=args.max_retries,
        retry_backoff=args.retry_backoff,
    )

    end_time = datetime.now(tz=UTC)
    start_time = end_time - timedelta(days=args.days)
    fills = client.fills_by_time(
        address=address,
        start_time_ms=int(start_time.timestamp() * 1000),
        end_time_ms=int(end_time.timestamp() * 1000),
        pause=args.pause,
    )
    portfolio = client.portfolio(address)
    clearinghouse = client.clearinghouse_state(address)
    role = client.user_role(address)

    current_positions = current_positions_from_clearinghouse(clearinghouse)
    initial_positions = infer_initial_positions(fills, current_positions)
    trade_rows, summaries = build_rows(fills, initial_positions=initial_positions)

    month = summarize_portfolio_interval(portfolio, "month")
    week = summarize_portfolio_interval(portfolio, "week")
    all_time = summarize_portfolio_interval(portfolio, "allTime")

    prefix = address
    trades_csv = out_dir / f"{prefix}.trades.csv"
    summary_csv = out_dir / f"{prefix}.summary.csv"
    export_json = out_dir / f"{prefix}.export.json"

    write_csv(trades_csv, trade_rows)
    write_csv(summary_csv, append_total_summary(summaries))
    write_json(
        export_json,
        {
            "address": address,
            "role": role,
            "lookback_days": args.days,
            "trades_count": len(trade_rows),
            "portfolio": {
                "week": week,
                "month": month,
                "all_time": all_time,
            },
            "window_start_positions": dict(sorted(initial_positions.items())),
            "current_positions": dict(sorted(current_positions.items())),
            "realized_pnl_sum": sum(item.realized_pnl for item in summaries),
            "fees_sum": sum(item.fees for item in summaries),
            "net_realized_pnl_sum": sum(item.net_realized_pnl for item in summaries),
            "notes": [
                "actions are inferred from sequential fills plus the current clearinghouse position snapshot, not directly provided by Hyperliquid",
                "userFillsByTime only covers recent fills and may be truncated for high-frequency accounts",
                "portfolio pnl is a sampled curve and should not be treated as exact ledger accounting",
            ],
        },
    )

    print(f"address: {address}")
    print(f"role: {role}")
    print(f"trades: {len(trade_rows)}")
    print(f"trades_csv: {trades_csv}")
    print(f"summary_csv: {summary_csv}")
    print(f"json: {export_json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
