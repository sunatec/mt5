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


@dataclass
class FillRow:
    time: str
    coin: str
    direction: str
    side: str
    price: float
    size: float
    notional: float
    fee: float
    closed_pnl: float
    start_position: float
    end_position: float
    hash: str
    aggregate: bool


@dataclass
class ActionRow:
    time: str
    coin: str
    action: str
    direction: str
    price: float
    fill_size: float
    fill_notional: float
    position_before: float
    position_after: float
    closed_pnl: float
    fee: float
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


def fill_direction(fill: dict[str, Any]) -> tuple[str, str]:
    raw_dir = str(fill.get("dir") or "").strip()
    if raw_dir:
        lowered = raw_dir.lower()
        if "buy" in lowered or lowered == "b":
            return "buy", "long"
        if "sell" in lowered or lowered == "a":
            return "sell", "short"
    side = str(fill.get("side") or "").strip().upper()
    if side == "B":
        return "buy", "long"
    if side == "A":
        return "sell", "short"
    return side.lower(), side.lower()


def infer_action(position_before: float, signed_fill_size: float, position_after: float) -> tuple[str, str]:
    if abs(position_before) < 1e-12 and abs(position_after) > 1e-12:
        return "open", "long" if position_after > 0 else "short"
    if abs(position_after) < 1e-12 and abs(position_before) > 1e-12:
        return "close", "long" if position_before > 0 else "short"
    if position_before * position_after < 0:
        return "flip", ("long" if position_after > 0 else "short")
    if abs(position_after) > abs(position_before):
        return "increase", ("long" if position_after > 0 else "short")
    if abs(position_after) < abs(position_before):
        return "decrease", ("long" if position_after > 0 else "short")
    if abs(position_after) > 0:
        return "adjust", ("long" if position_after > 0 else "short")
    return "flat", "flat"


def build_rows(fills: list[dict[str, Any]]) -> tuple[list[FillRow], list[ActionRow], list[CoinSummary]]:
    fill_rows: list[FillRow] = []
    action_rows: list[ActionRow] = []
    running_positions: dict[str, float] = defaultdict(float)
    summary_map: dict[str, CoinSummary] = {}

    for fill in fills:
        coin = str(fill.get("coin", "")).upper()
        if not coin:
            continue
        direction, side_label = fill_direction(fill)
        price = get_float(fill.get("px"))
        size = abs(get_float(fill.get("sz")))
        signed_fill_size = size if direction == "buy" else -size
        notional = price * size
        fee = abs(get_float(fill.get("fee")))
        closed_pnl = get_float(fill.get("closedPnl"))
        ts_ms = int(fill.get("time", 0) or 0)
        before = running_positions[coin]
        after = before + signed_fill_size
        running_positions[coin] = after
        action, direction_after = infer_action(before, signed_fill_size, after)

        fill_rows.append(
            FillRow(
                time=format_time_ms(ts_ms),
                coin=coin,
                direction=direction,
                side=side_label,
                price=price,
                size=size,
                notional=notional,
                fee=fee,
                closed_pnl=closed_pnl,
                start_position=before,
                end_position=after,
                hash=str(fill.get("hash", "")),
                aggregate=True,
            )
        )
        action_rows.append(
            ActionRow(
                time=format_time_ms(ts_ms),
                coin=coin,
                action=action,
                direction=direction_after,
                price=price,
                fill_size=size,
                fill_notional=notional,
                position_before=before,
                position_after=after,
                closed_pnl=closed_pnl,
                fee=fee,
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
            summary.buy_notional += notional
        elif direction == "sell":
            summary.sell_notional += notional
        summary.last_position = after

    summaries = sorted(summary_map.values(), key=lambda item: item.net_realized_pnl, reverse=True)
    return fill_rows, action_rows, summaries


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
    role = client.user_role(address)

    fill_rows, action_rows, summaries = build_rows(fills)

    month = summarize_portfolio_interval(portfolio, "month")
    week = summarize_portfolio_interval(portfolio, "week")
    all_time = summarize_portfolio_interval(portfolio, "allTime")

    prefix = address
    fills_csv = out_dir / f"{prefix}.fills.csv"
    actions_csv = out_dir / f"{prefix}.actions.csv"
    summary_csv = out_dir / f"{prefix}.summary.csv"
    export_json = out_dir / f"{prefix}.export.json"

    write_csv(fills_csv, fill_rows)
    write_csv(actions_csv, action_rows)
    write_csv(summary_csv, append_total_summary(summaries))
    write_json(
        export_json,
        {
            "address": address,
            "role": role,
            "lookback_days": args.days,
            "fills_count": len(fill_rows),
            "actions_count": len(action_rows),
            "portfolio": {
                "week": week,
                "month": month,
                "all_time": all_time,
            },
            "realized_pnl_sum": sum(item.realized_pnl for item in summaries),
            "fees_sum": sum(item.fees for item in summaries),
            "net_realized_pnl_sum": sum(item.net_realized_pnl for item in summaries),
            "notes": [
                "actions are inferred from sequential fills, not directly provided by Hyperliquid",
                "userFillsByTime only covers recent fills and may be truncated for high-frequency accounts",
                "portfolio pnl is a sampled curve and should not be treated as exact ledger accounting",
            ],
        },
    )

    print(f"address: {address}")
    print(f"role: {role}")
    print(f"fills: {len(fill_rows)}")
    print(f"actions: {len(action_rows)}")
    print(f"fills_csv: {fills_csv}")
    print(f"actions_csv: {actions_csv}")
    print(f"summary_csv: {summary_csv}")
    print(f"json: {export_json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
