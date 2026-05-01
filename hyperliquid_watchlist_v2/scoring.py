from __future__ import annotations

import math
import statistics
import time
from datetime import datetime, timedelta
from typing import Any

from .api import UTC, HyperliquidClient, get_float
from .models import AnalyzeResult, CandidateAddress, FailedItem


def parse_series(raw: Any) -> list[tuple[int, float]]:
    series: list[tuple[int, float]] = []
    if not isinstance(raw, list):
        return series
    for item in raw:
        if not isinstance(item, list) or len(item) != 2:
            continue
        try:
            series.append((int(item[0]), get_float(item[1])))
        except (TypeError, ValueError):
            continue
    return series


def series_last_value(series: list[tuple[int, float]]) -> float:
    return series[-1][1] if series else 0.0


def max_drawdown(series: list[tuple[int, float]]) -> float:
    if not series:
        return 0.0
    peak = series[0][1]
    max_dd = 0.0
    for _, value in series:
        peak = max(peak, value)
        if peak > 0:
            max_dd = max(max_dd, (peak - value) / peak)
    return max_dd


def summarize_portfolio_interval(portfolio: dict[str, Any], key: str) -> dict[str, float]:
    block = portfolio.get(key, {})
    if not isinstance(block, dict):
        return {"account_value": 0.0, "pnl": 0.0, "drawdown": 0.0}
    history = parse_series(block.get("accountValueHistory"))
    pnl_history = parse_series(block.get("pnlHistory"))
    return {
        "account_value": series_last_value(history),
        "pnl": series_last_value(pnl_history),
        "drawdown": max_drawdown(history),
    }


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


def summarize_fills(fills: list[dict[str, Any]]) -> dict[str, Any]:
    traded_volume = 0.0
    fees = 0.0
    realized_pnl = 0.0
    close_trades = 0
    winning = 0
    active_days: set[str] = set()
    fill_times: list[int] = []
    for fill in fills:
        px = get_float(fill.get("px"))
        size = abs(get_float(fill.get("sz")))
        traded_volume += px * size
        fees += abs(get_float(fill.get("fee")))
        pnl = get_float(fill.get("closedPnl"))
        realized_pnl += pnl
        if abs(pnl) > 1e-12:
            close_trades += 1
            if pnl > 0:
                winning += 1
        ts = int(fill.get("time", 0))
        if ts > 0:
            fill_times.append(ts)
            active_days.add(datetime.fromtimestamp(ts / 1000, tz=UTC).strftime("%Y-%m-%d"))

    median_gap_hours = 0.0
    if len(fill_times) >= 2:
        fill_times.sort()
        gaps = [(b - a) / 3_600_000 for a, b in zip(fill_times, fill_times[1:])]
        median_gap_hours = statistics.median(gaps)

    last_fill_time = ""
    if fill_times:
        last_fill_time = datetime.fromtimestamp(max(fill_times) / 1000, tz=UTC).isoformat()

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
    }


def monitorability_score(
    account_value: float,
    leverage: float,
    month_pnl: float,
    week_pnl: float,
    all_time_pnl: float,
    month_drawdown: float,
    all_time_drawdown: float,
    fills_summary: dict[str, Any],
) -> float:
    score = 0.0
    score += 18 * score_band(month_pnl, good=1.0, bad=0.0)
    score += 10 * score_band(week_pnl, good=1.0, bad=0.0)
    score += 12 * score_band(all_time_pnl, good=1.0, bad=0.0)
    score += 16 * score_band(month_drawdown, good=0.08, bad=0.25, invert=True)
    score += 8 * score_band(all_time_drawdown, good=0.15, bad=0.45, invert=True)
    score += 12 * score_band(leverage, good=1.3, bad=4.5, invert=True)
    score += 8 * score_band(account_value, good=50_000.0, bad=10_000.0)
    score += 6 * score_band(fills_summary["active_days"], good=12, bad=3)
    score += 5 * score_band(fills_summary["win_rate"], good=0.60, bad=0.45)
    score += 5 * score_band(fills_summary["fee_to_volume"], good=0.0, bad=0.0030, invert=True)
    return round(clamp(score, 0.0, 100.0), 2)


def build_notes(
    role: str,
    fills_summary: dict[str, Any],
    current_positions: int,
) -> str:
    notes: list[str] = []
    if fills_summary["fills"] == 0:
        notes.append("no_recent_fills")
    if fills_summary["median_gap_hours"] and fills_summary["median_gap_hours"] < 0.1:
        notes.append("very_high_frequency")
    if current_positions >= 10:
        notes.append("crowded_book")
    if role == "vault":
        notes.append("vault")
    if role == "subaccount":
        notes.append("subaccount")
    return ", ".join(notes)


def verdict(score: float) -> str:
    if score >= 80:
        return "strong"
    if score >= 65:
        return "watch"
    return "pass"


def analyze_candidates(
    client: HyperliquidClient,
    candidates: list[CandidateAddress],
    settings,
) -> tuple[list[AnalyzeResult], list[FailedItem]]:
    analyzed: list[AnalyzeResult] = []
    failed: list[FailedItem] = []
    end_time = datetime.now(tz=UTC)
    start_time = end_time - timedelta(days=settings.days)
    start_ms = int(start_time.timestamp() * 1000)
    end_ms = int(end_time.timestamp() * 1000)

    for item in candidates:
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
        margin_summary = clearinghouse.get("marginSummary", {})
        account_value = get_float(margin_summary.get("accountValue"))
        total_ntl_pos = get_float(margin_summary.get("totalNtlPos"))
        leverage = safe_ratio(total_ntl_pos, account_value)
        current_positions = len(clearinghouse.get("assetPositions", []) or [])
        fills_summary = summarize_fills(fills)
        score = monitorability_score(
            account_value=account_value,
            leverage=leverage,
            month_pnl=month["pnl"],
            week_pnl=week["pnl"],
            all_time_pnl=all_time["pnl"],
            month_drawdown=month["drawdown"],
            all_time_drawdown=all_time["drawdown"],
            fills_summary=fills_summary,
        )
        analyzed.append(
            AnalyzeResult(
                address=item.address,
                role=role,
                source=item.source,
                source_context=item.context,
                score=score,
                verdict=verdict(score),
                account_value=account_value,
                leverage=leverage,
                current_positions=current_positions,
                month_pnl=month["pnl"],
                week_pnl=week["pnl"],
                all_time_pnl=all_time["pnl"],
                month_drawdown=month["drawdown"],
                all_time_drawdown=all_time["drawdown"],
                realized_pnl_lookback=fills_summary["realized_pnl"],
                traded_volume_lookback=fills_summary["traded_volume"],
                fee_to_volume=fills_summary["fee_to_volume"],
                fills=fills_summary["fills"],
                close_trades=fills_summary["close_trades"],
                win_rate=fills_summary["win_rate"],
                active_days=fills_summary["active_days"],
                median_gap_hours=fills_summary["median_gap_hours"],
                last_fill_time=fills_summary["last_fill_time"],
                notes=build_notes(role, fills_summary, current_positions),
            )
        )
        if settings.pause > 0:
            time.sleep(settings.pause)

    analyzed.sort(key=lambda item: item.score, reverse=True)
    return analyzed, failed
