from __future__ import annotations

import csv
import math
import statistics
import time
from dataclasses import asdict, dataclass
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

from hyperliquid_watchlist_v2.api import UTC, HyperliquidClient, get_float
from hyperliquid_watchlist_v2.discovery import CandidateAddress
from hyperliquid_watchlist_v2.export_history import (
    build_rows,
    current_positions_from_clearinghouse,
    infer_initial_positions,
)
from hyperliquid_watchlist_v2.models import FailedItem
from hyperliquid_watchlist_v2.scoring import max_drawdown, parse_series, summarize_portfolio_interval

MAJOR_COINS = {"BTC", "ETH", "SOL"}
MIN_POSITIVE_PNL_EPSILON = 1e-12


@dataclass
class AttackAnalyzeResult:
    address: str
    role: str
    source: str
    source_context: str
    total_score: float
    attack_score: float
    copyability_score: float
    verdict: str
    account_value: float
    leverage: float
    current_positions: int
    month_pnl: float
    week_pnl: float
    all_time_pnl: float
    month_drawdown: float
    week_drawdown: float
    all_time_drawdown: float
    month_return_pct: float
    week_return_pct: float
    all_time_return_pct: float
    realized_pnl_lookback: float
    traded_volume_lookback: float
    fee_to_volume: float
    fills: int
    close_trades: int
    win_rate: float
    active_days: int
    median_gap_hours: float
    avg_hold_minutes: float
    add_on_rate: float
    rapid_flip_rate: float
    non_major_share: float
    max_concurrent_positions_seen: int
    last_fill_time: str
    trades_per_day: float
    payoff_ratio: float
    alt_profit_share: float
    analysis_confidence: float
    positive_pnl_fills: int
    negative_pnl_fills: int
    avg_win_fill_pnl: float
    avg_loss_fill_pnl: float
    loss_to_gain_ratio: float
    liquidation_like_proxy: float
    notes: str


def safe_ratio(numerator: float, denominator: float) -> float:
    if abs(denominator) < 1e-12:
        return 0.0
    return numerator / denominator


def clamp(value: float, low: float, high: float) -> float:
    return max(low, min(high, value))


def score_band(value: float, good: float, bad: float, invert: bool = False) -> float:
    if math.isclose(good, bad):
        return 1.0
    if invert:
        if value <= good:
            return 1.0
        if value >= bad:
            return 0.0
        return 1.0 - (value - good) / (bad - good)
    if value >= good:
        return 1.0
    if value <= bad:
        return 0.0
    return (value - bad) / (good - bad)


def centered_band(value: float, low_good: float, high_good: float, low_bad: float, high_bad: float) -> float:
    if low_good <= value <= high_good:
        return 1.0
    if value < low_bad or value > high_bad:
        return 0.0
    if value < low_good:
        return (value - low_bad) / (low_good - low_bad)
    return (high_bad - value) / (high_bad - high_good)


def series_first_value(series: list[tuple[int, float]]) -> float:
    return series[0][1] if series else 0.0


def fill_direction(fill: dict[str, Any]) -> str:
    raw_dir = str(fill.get("dir") or "").strip().lower()
    if "buy" in raw_dir or raw_dir == "b":
        return "buy"
    if "sell" in raw_dir or raw_dir == "a":
        return "sell"
    side = str(fill.get("side") or "").strip().upper()
    if side == "B":
        return "buy"
    if side == "A":
        return "sell"
    return side.lower()


def summarize_fills(fills: list[dict[str, Any]]) -> dict[str, Any]:
    traded_volume = 0.0
    fees = 0.0
    realized_pnl = 0.0
    close_trades = 0
    winning = 0
    active_days: set[str] = set()
    fill_times: list[int] = []
    coin_counts: dict[str, int] = {}
    major_fills = 0
    non_major_fills = 0
    running_positions: dict[str, float] = {}
    open_times: dict[str, int] = {}
    entry_prices: dict[str, float] = {}
    entry_sizes: dict[str, float] = {}
    hold_minutes: list[float] = []
    add_on_count = 0
    managed_action_count = 0
    rapid_flip_count = 0
    flip_count = 0
    max_concurrent_positions_seen = 0
    positive_pnl_fills = 0
    negative_pnl_fills = 0
    positive_pnl_total = 0.0
    negative_pnl_total = 0.0

    for fill in sorted(fills, key=lambda item: int(item.get("time", 0))):
        px = get_float(fill.get("px"))
        size = abs(get_float(fill.get("sz")))
        traded_volume += px * size
        fees += abs(get_float(fill.get("fee")))
        pnl = get_float(fill.get("closedPnl"))
        realized_pnl += pnl
        if pnl > MIN_POSITIVE_PNL_EPSILON:
            close_trades += 1
            winning += 1
            positive_pnl_fills += 1
            positive_pnl_total += pnl
        elif pnl < -MIN_POSITIVE_PNL_EPSILON:
            close_trades += 1
            negative_pnl_fills += 1
            negative_pnl_total += abs(pnl)
        ts = int(fill.get("time", 0))
        if ts > 0:
            fill_times.append(ts)
            active_days.add(datetime.fromtimestamp(ts / 1000, tz=UTC).strftime("%Y-%m-%d"))
        coin = str(fill.get("coin", "")).upper()
        if coin:
            coin_counts[coin] = coin_counts.get(coin, 0) + 1
            if coin in MAJOR_COINS:
                major_fills += 1
            else:
                non_major_fills += 1

            direction = fill_direction(fill)
            signed_size = size if direction == "buy" else -size
            before = running_positions.get(coin, 0.0)
            after = before + signed_size
            before_sign = 1 if before > 1e-12 else -1 if before < -1e-12 else 0
            after_sign = 1 if after > 1e-12 else -1 if after < -1e-12 else 0

            if before_sign == 0 and after_sign != 0:
                open_times[coin] = ts
                entry_prices[coin] = px
                entry_sizes[coin] = size
            elif before_sign != 0 and after_sign == before_sign and abs(after) > abs(before) + 1e-12:
                managed_action_count += 1
                prev_entry = entry_prices.get(coin)
                prev_size = entry_sizes.get(coin, 0.0)
                if prev_entry is not None and prev_size > 1e-12 and abs(prev_entry) > 1e-12:
                    losing = px < prev_entry if before_sign > 0 else px > prev_entry
                    if losing:
                        add_on_count += 1
                    new_size = prev_size + size
                    entry_prices[coin] = (prev_entry * prev_size + px * size) / new_size
                    entry_sizes[coin] = new_size
                else:
                    entry_prices[coin] = px
                    entry_sizes[coin] = size
            elif before_sign != 0 and after_sign == before_sign and abs(after) < abs(before) - 1e-12:
                managed_action_count += 1
                entry_sizes[coin] = abs(after)
            elif before_sign != 0 and after_sign == 0:
                managed_action_count += 1
                opened_at = open_times.pop(coin, None)
                if opened_at and ts > opened_at:
                    hold_minutes.append((ts - opened_at) / 60_000)
                entry_prices.pop(coin, None)
                entry_sizes.pop(coin, None)
            elif before_sign != 0 and after_sign != 0 and before_sign != after_sign:
                flip_count += 1
                managed_action_count += 1
                opened_at = open_times.get(coin)
                if opened_at and ts > opened_at:
                    duration_minutes = (ts - opened_at) / 60_000
                    hold_minutes.append(duration_minutes)
                    if duration_minutes <= 5.0:
                        rapid_flip_count += 1
                open_times[coin] = ts
                entry_prices[coin] = px
                entry_sizes[coin] = size

            running_positions[coin] = after
            concurrent_count = sum(1 for position in running_positions.values() if abs(position) > 1e-12)
            max_concurrent_positions_seen = max(max_concurrent_positions_seen, concurrent_count)

    median_gap_hours = 0.0
    if len(fill_times) >= 2:
        fill_times.sort()
        gaps = [(b - a) / 3_600_000 for a, b in zip(fill_times, fill_times[1:])]
        median_gap_hours = statistics.median(gaps)

    last_fill_time = ""
    if fill_times:
        last_fill_time = datetime.fromtimestamp(max(fill_times) / 1000, tz=UTC).isoformat()

    total_coin_fills = max(sum(coin_counts.values()), 1)
    top_coin_share = max(coin_counts.values()) / total_coin_fills if coin_counts else 0.0
    avg_hold_minutes = statistics.mean(hold_minutes) if hold_minutes else 0.0
    avg_win_fill_pnl = positive_pnl_total / positive_pnl_fills if positive_pnl_fills else 0.0
    avg_loss_fill_pnl = negative_pnl_total / negative_pnl_fills if negative_pnl_fills else 0.0
    payoff_ratio = safe_ratio(avg_win_fill_pnl, avg_loss_fill_pnl) if avg_loss_fill_pnl > 0 else 0.0
    trades_per_day = safe_ratio(len(fills), max(len(active_days), 1))
    alt_profit_total = sum(
        max(get_float(fill.get("closedPnl")), 0.0)
        for fill in fills
        if str(fill.get("coin", "")).upper() not in MAJOR_COINS
    )
    alt_profit_share = safe_ratio(alt_profit_total, positive_pnl_total) if positive_pnl_total > 0 else 0.0
    loss_to_gain_ratio = safe_ratio(negative_pnl_total, positive_pnl_total) if positive_pnl_total > 0 else 0.0
    analysis_confidence = clamp(
        0.35 * score_band(len(fills), good=80, bad=12)
        + 0.25 * score_band(len(active_days), good=12, bad=4)
        + 0.20 * score_band(trades_per_day, good=3.0, bad=0.7)
        + 0.20 * score_band(median_gap_hours, good=1.0, bad=0.02, invert=True),
        0.0,
        1.0,
    )
    liquidation_like_proxy = clamp(
        0.55 * score_band(loss_to_gain_ratio, good=0.35, bad=0.95)
        + 0.25 * score_band(add_on_count, good=0, bad=4)
        + 0.20 * score_band(max_concurrent_positions_seen, good=1, bad=6),
        0.0,
        1.0,
    )

    return {
        "fills": len(fills),
        "traded_volume": traded_volume,
        "fee_to_volume": safe_ratio(fees, traded_volume),
        "realized_pnl": realized_pnl,
        "close_trades": close_trades,
        "win_rate": safe_ratio(winning, close_trades),
        "active_days": len(active_days),
        "median_gap_hours": median_gap_hours,
        "last_fill_time": last_fill_time,
        "top_coin_share": top_coin_share,
        "avg_hold_minutes": avg_hold_minutes,
        "add_on_rate": safe_ratio(add_on_count, managed_action_count),
        "rapid_flip_rate": safe_ratio(rapid_flip_count, flip_count),
        "non_major_share": safe_ratio(non_major_fills, major_fills + non_major_fills),
        "max_concurrent_positions_seen": max_concurrent_positions_seen,
        "trades_per_day": trades_per_day,
        "payoff_ratio": payoff_ratio,
        "alt_profit_share": alt_profit_share,
        "analysis_confidence": analysis_confidence,
        "positive_pnl_fills": positive_pnl_fills,
        "negative_pnl_fills": negative_pnl_fills,
        "avg_win_fill_pnl": avg_win_fill_pnl,
        "avg_loss_fill_pnl": avg_loss_fill_pnl,
        "loss_to_gain_ratio": loss_to_gain_ratio,
        "liquidation_like_proxy": liquidation_like_proxy,
    }


def compute_return_pct(portfolio: dict[str, Any], key: str) -> float:
    block = portfolio.get(key, {})
    if not isinstance(block, dict):
        return 0.0
    history = parse_series(block.get("accountValueHistory"))
    if len(history) < 2:
        return 0.0
    start = series_first_value(history)
    end = history[-1][1]
    return safe_ratio(end - start, start)


def compute_drawdown(portfolio: dict[str, Any], key: str) -> float:
    block = portfolio.get(key, {})
    if not isinstance(block, dict):
        return 0.0
    return max_drawdown(parse_series(block.get("accountValueHistory")))


def attack_edge_score(
    month_pnl: float,
    week_pnl: float,
    month_return_pct: float,
    week_return_pct: float,
    fills_summary: dict[str, Any],
    analysis_confidence: float,
) -> float:
    score = 0.0
    score += 24 * score_band(month_pnl, good=0.50, bad=0.05)
    score += 16 * score_band(week_pnl, good=0.18, bad=0.00)
    score += 16 * score_band(month_return_pct, good=0.35, bad=0.05)
    score += 10 * score_band(week_return_pct, good=0.12, bad=0.00)
    score += 16 * score_band(fills_summary["payoff_ratio"], good=2.5, bad=0.9)
    score += 10 * score_band(fills_summary["trades_per_day"], good=3.0, bad=0.6, invert=False)
    score += 8 * score_band(analysis_confidence, good=0.7, bad=0.3)
    return round(clamp(score, 0.0, 100.0), 2)


def copyability_score(
    leverage: float,
    current_positions: int,
    month_drawdown: float,
    week_drawdown: float,
    fills_summary: dict[str, Any],
) -> float:
    score = 0.0
    score += 20 * score_band(month_drawdown, good=0.10, bad=0.38, invert=True)
    score += 14 * score_band(week_drawdown, good=0.06, bad=0.22, invert=True)
    score += 14 * centered_band(leverage, low_good=1.5, high_good=5.5, low_bad=0.6, high_bad=9.0)
    score += 10 * score_band(fills_summary["fee_to_volume"], good=0.0, bad=0.0038, invert=True)
    score += 10 * score_band(1.0 - fills_summary["top_coin_share"], good=0.45, bad=0.05)
    score += 10 * score_band(1.0 - safe_ratio(current_positions, 8.0), good=0.8, bad=0.1)
    score += 12 * score_band(1.0 - fills_summary["rapid_flip_rate"], good=0.7, bad=0.25)
    score += 10 * score_band(1.0 - fills_summary["add_on_rate"], good=0.8, bad=0.35)
    return round(clamp(score, 0.0, 100.0), 2)


def build_notes(
    role: str,
    leverage: float,
    current_positions: int,
    month_drawdown: float,
    fills_summary: dict[str, Any],
) -> str:
    notes: list[str] = []
    if fills_summary["median_gap_hours"] and fills_summary["median_gap_hours"] < 0.03:
        notes.append("too_fast")
    if fills_summary["avg_hold_minutes"] and fills_summary["avg_hold_minutes"] < 3:
        notes.append("short_hold")
    if fills_summary["median_gap_hours"] > 72:
        notes.append("too_sparse")
    if month_drawdown > 0.30:
        notes.append("deep_30d_drawdown")
    if leverage > 7:
        notes.append("very_high_leverage")
    if current_positions >= 6:
        notes.append("multi_position")
    if fills_summary["top_coin_share"] > 0.75:
        notes.append("single_coin_heavy")
    if fills_summary["add_on_rate"] > 0.35:
        notes.append("heavy_add_on")
    if fills_summary["rapid_flip_rate"] > 0.25:
        notes.append("rapid_flip")
    if fills_summary["non_major_share"] > 0.35:
        notes.append("alt_heavy")
    if fills_summary["payoff_ratio"] >= 1.8:
        notes.append("high_payoff")
    if fills_summary["trades_per_day"] > 3:
        notes.append("high_cadence")
    if role == "vault":
        notes.append("vault")
    if role == "subaccount":
        notes.append("subaccount")
    return ", ".join(notes)


def verdict(total_score: float) -> str:
    if total_score >= 78:
        return "attack"
    if total_score >= 60:
        return "watch"
    return "pass"


def layered_reject_reasons(item: AttackAnalyzeResult, settings) -> list[str]:
    reasons: list[str] = []
    if item.account_value < settings.min_account_value:
        reasons.append(f"universe:account_value<{settings.min_account_value:g}")
    if item.account_value > settings.max_account_value:
        reasons.append(f"universe:account_value>{settings.max_account_value:g}")
    if item.role == "vault" and not settings.include_vaults:
        reasons.append("universe:vault_excluded")
    if item.role == "subaccount" and not settings.include_subaccounts:
        reasons.append("universe:subaccount_excluded")
    if item.role not in {"user", "vault", "subaccount"}:
        reasons.append(f"universe:role={item.role}")
    if item.leverage > settings.max_leverage:
        reasons.append(f"execution:leverage>{settings.max_leverage:g}")
    if item.leverage < settings.min_leverage:
        reasons.append(f"execution:leverage<{settings.min_leverage:g}")
    if settings.max_positions > 0 and item.current_positions > settings.max_positions:
        reasons.append(f"execution:positions>{settings.max_positions}")
    if item.fills < settings.min_fills:
        reasons.append(f"execution:fills<{settings.min_fills}")
    if item.active_days < settings.min_active_days:
        reasons.append(f"execution:active_days<{settings.min_active_days}")
    if settings.max_trades_per_day > 0 and item.trades_per_day > settings.max_trades_per_day:
        reasons.append(f"execution:trades_per_day>{settings.max_trades_per_day:g}")
    if item.median_gap_hours > settings.max_median_gap_hours:
        reasons.append(f"execution:median_gap>{settings.max_median_gap_hours:.2f}h")
    if settings.min_median_gap_hours > 0 and item.median_gap_hours and item.median_gap_hours < settings.min_median_gap_hours:
        reasons.append(f"execution:median_gap<{settings.min_median_gap_hours:.2f}h")
    if settings.min_avg_hold_minutes > 0 and item.avg_hold_minutes < settings.min_avg_hold_minutes:
        reasons.append(f"execution:avg_hold_minutes<{settings.min_avg_hold_minutes:.1f}")
    if settings.max_fee_to_volume > 0 and item.fee_to_volume > settings.max_fee_to_volume:
        reasons.append(f"execution:fee_to_volume>{settings.max_fee_to_volume:.4f}")
    if settings.max_rapid_flip_rate > 0 and item.rapid_flip_rate > settings.max_rapid_flip_rate:
        reasons.append(f"execution:rapid_flip_rate>{settings.max_rapid_flip_rate:.2f}")
    if settings.max_add_on_rate > 0 and item.add_on_rate > settings.max_add_on_rate:
        reasons.append(f"discipline:add_on_rate>{settings.max_add_on_rate:.2f}")
    if settings.max_non_major_share > 0 and item.non_major_share > settings.max_non_major_share:
        reasons.append(f"edge:non_major_share>{settings.max_non_major_share:.2f}")
    if item.payoff_ratio < settings.min_payoff_ratio:
        reasons.append(f"edge:payoff_ratio<{settings.min_payoff_ratio:g}")
    if item.alt_profit_share < settings.min_alt_profit_share:
        reasons.append(f"edge:alt_profit_share<{settings.min_alt_profit_share:g}")
    if item.analysis_confidence < settings.min_analysis_confidence:
        reasons.append(f"edge:analysis_confidence<{settings.min_analysis_confidence:g}")
    if settings.require_month_pnl_positive and item.month_pnl <= 0:
        reasons.append("edge:month_pnl<=0")
    if settings.require_week_pnl_positive and item.week_pnl <= 0:
        reasons.append("edge:week_pnl<=0")
    if item.month_drawdown > settings.max_drawdown:
        reasons.append(f"discipline:month_drawdown>{settings.max_drawdown:.2f}")
    if settings.max_loss_to_gain_ratio > 0 and item.loss_to_gain_ratio > settings.max_loss_to_gain_ratio:
        reasons.append(f"discipline:loss_to_gain_ratio>{settings.max_loss_to_gain_ratio:g}")
    # liquidation_like_proxy: higher value = lower risk (safe proxy), so reject when TOO LOW
    if settings.min_liquidation_safe_proxy > 0 and item.liquidation_like_proxy < settings.min_liquidation_safe_proxy:
        reasons.append(f"discipline:liquidation_safe_proxy<{settings.min_liquidation_safe_proxy:g}")
    if item.win_rate < settings.min_win_rate:
        reasons.append(f"discipline:win_rate<{settings.min_win_rate:.2f}")
    if item.total_score < settings.min_score:
        reasons.append(f"ranking:total_score<{settings.min_score:g}")
    if item.attack_score < settings.min_attack_score:
        reasons.append(f"ranking:attack_score<{settings.min_attack_score:g}")
    if item.copyability_score < settings.min_copyability_score:
        reasons.append(f"ranking:copyability_score<{settings.min_copyability_score:g}")
    return reasons


def select_watchlist(results: list[AttackAnalyzeResult], settings) -> list[AttackAnalyzeResult]:
    kept = [item for item in results if not layered_reject_reasons(item, settings)]
    kept.sort(
        key=lambda item: (
            item.payoff_ratio,
            item.alt_profit_share,
            item.total_score,
            item.attack_score,
            item.copyability_score,
            item.month_return_pct,
        ),
        reverse=True,
    )
    return kept[: max(settings.max_watchlist, 0)]


def print_table(rows: list[AttackAnalyzeResult]) -> None:
    if not rows:
        print("No addresses matched the current aggressive filters.")
        return
    headers = [
        "score",
        "edge",
        "copy",
        "role",
        "addr",
        "acct",
        "payoff",
        "alt%",
        "tr/day",
        "30d",
        "dd",
        "lev",
    ]
    body: list[list[str]] = []
    for item in rows:
        body.append(
            [
                f"{item.total_score:.1f}",
                f"{item.attack_score:.1f}",
                f"{item.copyability_score:.1f}",
                item.role,
                f"{item.address[:8]}...{item.address[-6:]}",
                f"{item.account_value:.0f}",
                f"{item.payoff_ratio:.2f}",
                f"{item.alt_profit_share * 100:.0f}%",
                f"{item.trades_per_day:.1f}",
                f"{item.month_return_pct * 100:.1f}%",
                f"{item.month_drawdown * 100:.1f}%",
                f"{item.leverage:.2f}",
            ]
        )
    widths = [len(header) for header in headers]
    for row in body:
        for idx, cell in enumerate(row):
            widths[idx] = max(widths[idx], len(cell))
    print("  ".join(header.ljust(widths[idx]) for idx, header in enumerate(headers)))
    print("  ".join("-" * width for width in widths))
    for row in body:
        print("  ".join(cell.ljust(widths[idx]) for idx, cell in enumerate(row)))


def write_watchlist(path: str, rows: list[AttackAnalyzeResult], settings) -> None:
    file_path = Path(path)
    file_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        f"# Hyperliquid aggressive watchlist generated on {datetime.now(tz=UTC).date().isoformat()}",
        "# Goal: attack-mode candidate list for small-account growth.",
        (
            "# Rules:"
            f" days={settings.days}"
            f" acct=[{settings.min_account_value:g},{settings.max_account_value:g}]"
            f" max_drawdown={settings.max_drawdown:.2f}"
            f" leverage=[{settings.min_leverage:g},{settings.max_leverage:g}]"
            f" min_payoff_ratio={settings.min_payoff_ratio:g}"
            f" min_alt_profit_share={settings.min_alt_profit_share:g}"
        ),
    ]
    for item in rows:
        lines.append(
            "# "
            f"score={item.total_score:.1f} edge={item.attack_score:.1f} copy={item.copyability_score:.1f} "
            f"role={item.role} acct={item.account_value:.2f} 30d_ret={item.month_return_pct * 100:.1f}% "
            f"30d_dd={item.month_drawdown * 100:.1f}% lev={item.leverage:.2f} "
            f"payoff={item.payoff_ratio:.2f} alt_profit={item.alt_profit_share * 100:.0f}% "
            f"tr/day={item.trades_per_day:.1f} conf={item.analysis_confidence:.2f} "
            f"fills={item.fills} active_days={item.active_days} win_rate={item.win_rate * 100:.1f}% "
            f"hold_m={item.avg_hold_minutes:.1f} add_on={item.add_on_rate * 100:.0f}% "
            f"rapid_flip={item.rapid_flip_rate * 100:.0f}% non_major={item.non_major_share * 100:.0f}% "
            f"gap_h={item.median_gap_hours:.2f} source={item.source} notes={item.notes or '-'}"
        )
        lines.append(item.address)
    file_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_csv(path: str, rows: list[AttackAnalyzeResult]) -> None:
    file_path = Path(path)
    file_path.parent.mkdir(parents=True, exist_ok=True)
    if not rows:
        file_path.write_text("", encoding="utf-8")
        return
    with file_path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(asdict(rows[0]).keys()))
        writer.writeheader()
        for row in rows:
            writer.writerow(asdict(row))


def analyze_candidates(
    client: HyperliquidClient,
    candidates: list[CandidateAddress],
    settings,
    cached: dict | None = None,
    on_result=None,
) -> tuple[list[AttackAnalyzeResult], list[FailedItem]]:
    analyzed: list[AttackAnalyzeResult] = []
    failed: list[FailedItem] = []
    end_time = datetime.now(tz=UTC)
    start_time = end_time - timedelta(days=settings.days)
    start_ms = int(start_time.timestamp() * 1000)
    end_ms = int(end_time.timestamp() * 1000)
    progress = getattr(settings, "progress", None)
    cached = cached or {}

    for index, item in enumerate(candidates, start=1):
        if item.address in cached:
            if callable(progress):
                progress(f"[analysis] {index}/{len(candidates)} {item.address} (cached)")
            entry = cached[item.address]
            entry.pop("cache_timestamp", None)
            try:
                analyzed.append(AttackAnalyzeResult(**entry))
            except Exception:
                pass
            continue

        if callable(progress):
            progress(f"[analysis] {index}/{len(candidates)} {item.address} (fetching)")
        try:
            role = client.user_role(item.address)
            portfolio = client.portfolio(item.address)
            clearinghouse = client.clearinghouse_state(item.address)
            fills = client.fills_by_time(item.address, start_ms, end_ms, settings.pause)
        except Exception as exc:
            failed.append(FailedItem(address=item.address, stage="analyze", error=str(exc)))
            continue

        month = summarize_portfolio_interval(portfolio, "month")
        week = summarize_portfolio_interval(portfolio, "week")
        all_time = summarize_portfolio_interval(portfolio, "allTime")
        month_return_pct = compute_return_pct(portfolio, "month")
        week_return_pct = compute_return_pct(portfolio, "week")
        all_time_return_pct = compute_return_pct(portfolio, "allTime")
        week_drawdown = compute_drawdown(portfolio, "week")
        margin_summary = clearinghouse.get("marginSummary", {})
        account_value = get_float(margin_summary.get("accountValue"))
        total_ntl_pos = get_float(margin_summary.get("totalNtlPos"))
        leverage = safe_ratio(total_ntl_pos, account_value)
        current_positions = len(clearinghouse.get("assetPositions", []) or [])
        fills_summary = summarize_fills(fills)
        edge_score = attack_edge_score(
            month_pnl=month["pnl"],
            week_pnl=week["pnl"],
            month_return_pct=month_return_pct,
            week_return_pct=week_return_pct,
            fills_summary=fills_summary,
            analysis_confidence=fills_summary["analysis_confidence"],
        )
        copy_score = copyability_score(
            leverage=leverage,
            current_positions=current_positions,
            month_drawdown=month["drawdown"],
            week_drawdown=week_drawdown,
            fills_summary=fills_summary,
        )
        total_score = round(edge_score * 0.62 + copy_score * 0.38, 2)
        analyzed.append(
            AttackAnalyzeResult(
                address=item.address,
                role=role,
                source=item.source,
                source_context=item.context,
                total_score=total_score,
                attack_score=edge_score,
                copyability_score=copy_score,
                verdict=verdict(total_score),
                account_value=account_value,
                leverage=leverage,
                current_positions=current_positions,
                month_pnl=month["pnl"],
                week_pnl=week["pnl"],
                all_time_pnl=all_time["pnl"],
                month_drawdown=month["drawdown"],
                week_drawdown=week_drawdown,
                all_time_drawdown=all_time["drawdown"],
                month_return_pct=month_return_pct,
                week_return_pct=week_return_pct,
                all_time_return_pct=all_time_return_pct,
                realized_pnl_lookback=fills_summary["realized_pnl"],
                traded_volume_lookback=fills_summary["traded_volume"],
                fee_to_volume=fills_summary["fee_to_volume"],
                fills=fills_summary["fills"],
                close_trades=fills_summary["close_trades"],
                win_rate=fills_summary["win_rate"],
                active_days=fills_summary["active_days"],
                median_gap_hours=fills_summary["median_gap_hours"],
                avg_hold_minutes=fills_summary["avg_hold_minutes"],
                add_on_rate=fills_summary["add_on_rate"],
                rapid_flip_rate=fills_summary["rapid_flip_rate"],
                non_major_share=fills_summary["non_major_share"],
                max_concurrent_positions_seen=fills_summary["max_concurrent_positions_seen"],
                last_fill_time=fills_summary["last_fill_time"],
                trades_per_day=fills_summary["trades_per_day"],
                payoff_ratio=fills_summary["payoff_ratio"],
                alt_profit_share=fills_summary["alt_profit_share"],
                analysis_confidence=fills_summary["analysis_confidence"],
                positive_pnl_fills=fills_summary["positive_pnl_fills"],
                negative_pnl_fills=fills_summary["negative_pnl_fills"],
                avg_win_fill_pnl=fills_summary["avg_win_fill_pnl"],
                avg_loss_fill_pnl=fills_summary["avg_loss_fill_pnl"],
                loss_to_gain_ratio=fills_summary["loss_to_gain_ratio"],
                liquidation_like_proxy=fills_summary["liquidation_like_proxy"],
                notes=build_notes(
                    role=role,
                    leverage=leverage,
                    current_positions=current_positions,
                    month_drawdown=month["drawdown"],
                    fills_summary=fills_summary,
                ),
            )
        )
        if callable(on_result):
            on_result(analyzed[-1])
        if settings.pause > 0:
            time.sleep(settings.pause)

    analyzed.sort(
        key=lambda item: (
            item.payoff_ratio,
            item.alt_profit_share,
            item.total_score,
            item.attack_score,
            item.copyability_score,
            item.analysis_confidence,
            item.account_value,
        ),
        reverse=True,
    )
    return analyzed, failed
