from typing import Dict, List
from collections import defaultdict

from config import SCORE_WEIGHTS


def compute_scores(fills: List[Dict], state: Dict) -> Dict[str, float]:
    scores = {}
    scores["leverage"] = _compute_leverage_score(state)
    scores["taker_ratio"] = _compute_taker_score(fills)
    scores["frequency"] = _compute_frequency_score(fills)
    scores["direction"] = _compute_direction_score(fills)
    scores["holding_duration"] = _compute_holding_duration_score(fills)
    scores["position_size"] = _compute_position_size_score(state)

    total = sum(scores[k] * SCORE_WEIGHTS.get(k, 0) for k in scores)
    scores["total"] = round(total, 4)
    return scores


def _compute_leverage_score(state: Dict) -> float:
    if not state:
        return 0.0
    cms = state.get("crossMarginSummary", {})
    account_value = float(cms.get("accountValue", "0"))
    total_ntl = float(cms.get("totalNtlPos", "0"))
    if account_value <= 0 or total_ntl <= 0:
        return 0.0
    leverage = total_ntl / account_value
    return round(min(leverage / 5.0, 1.0), 4)


def _compute_taker_score(fills: List[Dict]) -> float:
    if not fills:
        return 0.0
    crossed = sum(1 for f in fills if f.get("crossed"))
    return round(crossed / len(fills), 4)


def _compute_frequency_score(fills: List[Dict]) -> float:
    if len(fills) < 2:
        return 0.0
    timestamps = [f["time"] for f in fills]
    time_range_ms = max(timestamps) - min(timestamps)
    time_range_days = max(time_range_ms / (1000 * 86400), 1 / 1440)
    fills_per_day = len(fills) / time_range_days
    return round(min(fills_per_day / 100.0, 1.0), 4)


def _compute_direction_score(fills: List[Dict]) -> float:
    if not fills:
        return 0.0
    buy_vol = sum(float(f["sz"]) for f in fills if f.get("side") == "B")
    sell_vol = sum(float(f["sz"]) for f in fills if f.get("side") == "A")
    total_vol = buy_vol + sell_vol
    if total_vol <= 0:
        return 0.0
    max_dir = max(buy_vol, sell_vol)
    return round(max(0, (max_dir / total_vol - 0.5) * 2), 4)


def _compute_holding_duration_score(fills: List[Dict]) -> float:
    if len(fills) < 2:
        return 0.0

    coin_opens: Dict[str, list] = defaultdict(list)
    durations_min: List[float] = []

    for f in sorted(fills, key=lambda x: x["time"]):
        coin = f.get("coin", "")
        d = f.get("dir", "")
        sz = float(f.get("sz", 0))

        if "Open" in d:
            coin_opens[coin].append((f["time"], sz))
        elif "Close" in d:
            if coin in coin_opens and coin_opens[coin]:
                open_time, _ = coin_opens[coin].pop(0)
                duration_ms = f["time"] - open_time
                if duration_ms > 0:
                    durations_min.append(duration_ms / 1000 / 60)

    if not durations_min:
        return 0.0

    avg_min = sum(durations_min) / len(durations_min)
    return round(max(0, 1.0 - avg_min / 60.0), 4)


def _compute_position_size_score(state: Dict) -> float:
    if not state:
        return 0.0
    positions = state.get("assetPositions", [])
    if not positions:
        return 0.0
    pos_values = [
        float(p.get("position", {}).get("positionValue", "0")) for p in positions
    ]
    max_pos = max(pos_values) if pos_values else 0
    cms = state.get("crossMarginSummary", {})
    account_value = float(cms.get("accountValue", "0"))
    if account_value <= 0:
        return 0.0
    return round(min(max_pos / account_value / 0.5, 1.0), 4)


def compute_stats(fills: List[Dict], state: Dict) -> Dict:
    stats: Dict = {}

    closing_fills = [f for f in fills if "Close" in f.get("dir", "")]
    if closing_fills:
        winning = sum(
            1 for f in closing_fills if float(f.get("closedPnl", 0)) > 0
        )
        stats["win_rate"] = round(winning / len(closing_fills), 4)
        total_pnl = sum(float(f.get("closedPnl", 0)) for f in closing_fills)
        stats["total_pnl"] = round(total_pnl, 2)
        stats["avg_pnl_per_trade"] = (
            round(total_pnl / len(closing_fills), 2) if closing_fills else 0
        )
    else:
        stats["win_rate"] = 0
        stats["total_pnl"] = 0
        stats["avg_pnl_per_trade"] = 0

    stats["total_fills"] = len(fills)
    stats["taker_fills"] = sum(1 for f in fills if f.get("crossed"))

    positions = state.get("assetPositions", []) if state else []
    stats["active_positions"] = len(positions)

    cms = state.get("crossMarginSummary", {}) if state else {}
    stats["account_value"] = float(cms.get("accountValue", "0"))
    stats["total_ntl"] = float(cms.get("totalNtlPos", "0"))

    if stats["account_value"] > 0:
        stats["leverage"] = round(stats["total_ntl"] / stats["account_value"], 2)
    else:
        stats["leverage"] = 0

    return stats
