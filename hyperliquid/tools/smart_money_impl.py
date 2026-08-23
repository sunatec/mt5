#!/usr/bin/env python3
"""
Screen Hyperliquid addresses for "smart money" traits using official info endpoints.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import statistics
import sys
import time
from dataclasses import asdict, dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


API_URL = "https://api.hyperliquid.xyz/info"
LEADERBOARD_URL = "https://stats-data.hyperliquid.xyz/Mainnet/leaderboard"
HYPERLIQUID_DIR = Path(__file__).resolve().parents[1]
INPUTS_DIR = HYPERLIQUID_DIR / "inputs"
OUTPUT_DIR = HYPERLIQUID_DIR / "output"
DEFAULT_ADDRESSES_PATH = INPUTS_DIR / "hyperliquid_addresses.example.txt"
DEFAULT_DISCOVER_SEED_PATH = INPUTS_DIR / "hyperliquid_addresses.official20.txt"
DEFAULT_FINAL_OUT_PATH = OUTPUT_DIR / "hyperliquid_addresses.final20.txt"
DEFAULT_FINAL_CSV_OUT_PATH = OUTPUT_DIR / "hyperliquid_final20.csv"
UTC = timezone.utc


@dataclass
class CandidateResult:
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


@dataclass
class FailedAddress:
    address: str
    stage: str
    error: str


@dataclass
class DiscoveredAddress:
    address: str
    role: str
    sources: str
    context: str


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Score Hyperliquid addresses for smart-money style using official public API endpoints."
    )
    parser.add_argument(
        "--addresses-file",
        default=str(DEFAULT_ADDRESSES_PATH),
        help="Text file containing one address per line. Lines starting with # are ignored.",
    )
    parser.add_argument(
        "--address",
        action="append",
        default=[],
        help="Additional address to analyze. Can be passed multiple times.",
    )
    parser.add_argument(
        "--days",
        type=int,
        default=30,
        help="Lookback window for fills analysis. Default: 30",
    )
    parser.add_argument(
        "--dex",
        default="",
        help="Perp dex name. Empty string uses the default perp dex.",
    )
    parser.add_argument(
        "--min-account-value",
        type=float,
        default=5_000.0,
        help="Filter out addresses below this current account value. Default: 5000",
    )
    parser.add_argument(
        "--max-drawdown",
        type=float,
        default=0.25,
        help="Hard filter on month drawdown ratio. Default: 0.25",
    )
    parser.add_argument(
        "--max-leverage",
        type=float,
        default=5.0,
        help="Hard filter on total notional / account value. Default: 5.0",
    )
    parser.add_argument(
        "--ignore-leverage-score",
        action="store_true",
        help="Exclude leverage from the score calculation while keeping the hard leverage filter.",
    )
    parser.add_argument(
        "--max-positions",
        type=int,
        default=0,
        help="Hard filter on current open position count. 0 disables it. Default: 0",
    )
    parser.add_argument(
        "--min-score",
        type=float,
        default=60.0,
        help="Minimum score required to keep a candidate in the final table. Default: 60",
    )
    parser.add_argument(
        "--include-vaults",
        action="store_true",
        help="Keep addresses whose userRole is vault.",
    )
    parser.add_argument(
        "--include-subaccounts",
        action="store_true",
        help="Keep addresses whose userRole is subaccount.",
    )
    parser.add_argument(
        "--show-all",
        action="store_true",
        help="Print every analyzed address even if it fails filters.",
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
        help="Delay between API requests in seconds. Default: 0.2",
    )
    parser.add_argument(
        "--max-retries",
        type=int,
        default=4,
        help="Maximum retries for rate-limited or transient requests. Default: 4",
    )
    parser.add_argument(
        "--retry-backoff",
        type=float,
        default=2.0,
        help="Base seconds for exponential retry backoff. Default: 2.0",
    )
    parser.add_argument(
        "--json-out",
        help="Optional path to write JSON results.",
    )
    parser.add_argument(
        "--csv-out",
        help="Optional path to write CSV results.",
    )
    parser.add_argument(
        "--failed-out",
        help="Optional path to write failed addresses and the failing stage.",
    )
    parser.add_argument(
        "--discover-pool",
        action="store_true",
        help="Build a candidate pool automatically from official vault seeds and official leaderboard data.",
    )
    parser.add_argument(
        "--discover-seed-file",
        default=str(DEFAULT_DISCOVER_SEED_PATH),
        help="Seed file for candidate discovery. Default: hyperliquid_addresses.official20.txt",
    )
    parser.add_argument(
        "--discover-out",
        help="Optional path to write the discovered candidate addresses as a text file.",
    )
    parser.add_argument(
        "--discover-csv-out",
        help="Optional path to write discovered candidate metadata as CSV.",
    )
    parser.add_argument(
        "--discover-include-leaders",
        action="store_true",
        help="When discovering from vaults, include each vault leader address.",
    )
    parser.add_argument(
        "--discover-include-related-vaults",
        action="store_true",
        help="When discovering from vaults, include related child vault addresses from vaultDetails.",
    )
    parser.add_argument(
        "--discover-limit",
        type=int,
        default=0,
        help="Limit the number of seed addresses used for discovery. 0 disables it.",
    )
    parser.add_argument(
        "--discover-leaderboard-limit",
        type=int,
        default=50,
        help="Number of official leaderboard rows to pull into discovery. 0 disables leaderboard discovery. Default: 50",
    )
    parser.add_argument(
        "--auto-final",
        action="store_true",
        help="After discovery or normal analysis, automatically keep the top filtered names and write a final shortlist.",
    )
    parser.add_argument(
        "--auto-final-count",
        type=int,
        default=20,
        help="How many names to keep in the final shortlist when --auto-final is enabled. Default: 20",
    )
    parser.add_argument(
        "--final-out",
        help="Optional path to write the final shortlisted addresses as a text file. Defaults to hyperliquid_addresses.final20.txt when --auto-final is enabled.",
    )
    parser.add_argument(
        "--final-csv-out",
        help="Optional path to write the final shortlisted rows as CSV. Defaults to hyperliquid_final20.csv when --auto-final is enabled.",
    )
    return parser.parse_args()


def load_addresses(path: Path, inline_addresses: list[str]) -> list[str]:
    addresses: list[str] = []
    seen: set[str] = set()

    if path.exists():
        for raw in path.read_text(encoding="utf-8").splitlines():
            value = raw.strip()
            if not value or value.startswith("#"):
                continue
            normalized = normalize_address(value)
            if normalized not in seen:
                seen.add(normalized)
                addresses.append(normalized)

    for value in inline_addresses:
        normalized = normalize_address(value)
        if normalized not in seen:
            seen.add(normalized)
            addresses.append(normalized)

    return addresses


def normalize_address(value: str) -> str:
    value = value.strip()
    if not value.startswith("0x") or len(value) != 42:
        raise ValueError(f"Invalid address: {value}")
    return value.lower()


def post_info(payload: dict[str, Any], timeout: float, max_retries: int, retry_backoff: float) -> Any:
    body = json.dumps(payload).encode("utf-8")
    request = Request(API_URL, data=body, headers={"Content-Type": "application/json"})
    attempt = 0
    while True:
        try:
            with urlopen(request, timeout=timeout) as response:
                return json.loads(response.read().decode("utf-8"))
        except HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")
            if exc.code == 429 and attempt < max_retries:
                sleep_for = retry_backoff * (2**attempt)
                time.sleep(sleep_for)
                attempt += 1
                continue
            raise RuntimeError(f"HTTP {exc.code} for payload {payload}: {detail}") from exc
        except URLError as exc:
            if attempt < max_retries:
                sleep_for = retry_backoff * (2**attempt)
                time.sleep(sleep_for)
                attempt += 1
                continue
            raise RuntimeError(f"Network error for payload {payload}: {exc}") from exc


def fetch_json_url(url: str, timeout: float, max_retries: int, retry_backoff: float) -> Any:
    request = Request(url, headers={"User-Agent": "hyperliquid-smart-money/1.0"})
    attempt = 0
    while True:
        try:
            with urlopen(request, timeout=timeout) as response:
                return json.loads(response.read().decode("utf-8"))
        except HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")
            if exc.code == 429 and attempt < max_retries:
                sleep_for = retry_backoff * (2**attempt)
                time.sleep(sleep_for)
                attempt += 1
                continue
            raise RuntimeError(f"HTTP {exc.code} for url {url}: {detail}") from exc
        except URLError as exc:
            if attempt < max_retries:
                sleep_for = retry_backoff * (2**attempt)
                time.sleep(sleep_for)
                attempt += 1
                continue
            raise RuntimeError(f"Network error for url {url}: {exc}") from exc


def parse_role_response(response: Any) -> str:
    if isinstance(response, str):
        return response.lower()
    if isinstance(response, dict):
        role = response.get("role")
        if isinstance(role, str):
            return role.lower()
    return str(response).lower()


def fetch_user_role(user: str, timeout: float) -> str:
    response = post_info({"type": "userRole", "user": user}, timeout, 4, 2.0)
    return parse_role_response(response)


def fetch_portfolio(user: str, timeout: float, max_retries: int, retry_backoff: float) -> dict[str, Any]:
    response = post_info({"type": "portfolio", "user": user}, timeout, max_retries, retry_backoff)
    if not isinstance(response, list):
        raise RuntimeError(f"Unexpected portfolio response for {user}: {response!r}")
    result: dict[str, Any] = {}
    for item in response:
        if not isinstance(item, list) or len(item) != 2:
            continue
        key, value = item
        result[str(key)] = value
    return result


def fetch_clearinghouse_state(
    user: str, timeout: float, dex: str, max_retries: int, retry_backoff: float
) -> dict[str, Any]:
    payload: dict[str, Any] = {"type": "clearinghouseState", "user": user}
    if dex:
        payload["dex"] = dex
    response = post_info(payload, timeout, max_retries, retry_backoff)
    if not isinstance(response, dict):
        raise RuntimeError(f"Unexpected clearinghouseState response for {user}: {response!r}")
    return response


def fetch_vault_details(vault_address: str, args: argparse.Namespace) -> dict[str, Any]:
    response = post_info(
        {"type": "vaultDetails", "vaultAddress": vault_address},
        args.timeout,
        args.max_retries,
        args.retry_backoff,
    )
    if not isinstance(response, dict):
        raise RuntimeError(f"Unexpected vaultDetails response for {vault_address}: {response!r}")
    return response


def fetch_official_leaderboard(args: argparse.Namespace) -> list[dict[str, Any]]:
    response = fetch_json_url(
        LEADERBOARD_URL,
        args.timeout,
        args.max_retries,
        args.retry_backoff,
    )
    if not isinstance(response, dict):
        raise RuntimeError(f"Unexpected leaderboard response: {response!r}")
    rows = response.get("leaderboardRows")
    if not isinstance(rows, list):
        raise RuntimeError(f"Unexpected leaderboard rows payload: {response!r}")
    return [row for row in rows if isinstance(row, dict)]


def fetch_user_fills_by_time(
    user: str,
    timeout: float,
    start_time_ms: int,
    end_time_ms: int,
    pause: float,
    max_retries: int,
    retry_backoff: float,
) -> list[dict[str, Any]]:
    fills: list[dict[str, Any]] = []
    cursor = start_time_ms
    pages = 0

    while cursor <= end_time_ms and pages < 10:
        payload = {
            "type": "userFillsByTime",
            "user": user,
            "startTime": cursor,
            "endTime": end_time_ms,
            "aggregateByTime": True,
        }
        response = post_info(payload, timeout, max_retries, retry_backoff)
        if not isinstance(response, list):
            raise RuntimeError(f"Unexpected fills response for {user}: {response!r}")
        page = [item for item in response if isinstance(item, dict)]
        if not page:
            break
        fills.extend(page)
        pages += 1
        last_time = max(int(item.get("time", 0)) for item in page)
        if last_time < cursor:
            break
        cursor = last_time + 1
        if pause > 0:
            time.sleep(pause)

    unique: dict[tuple[Any, ...], dict[str, Any]] = {}
    for item in fills:
        key = (
            item.get("time"),
            item.get("hash"),
            item.get("coin"),
            item.get("side"),
            item.get("px"),
            item.get("sz"),
        )
        unique[key] = item
    return sorted(unique.values(), key=lambda item: int(item.get("time", 0)))


def get_float(value: Any) -> float:
    if value in (None, ""):
        return 0.0
    if isinstance(value, (int, float)):
        return float(value)
    return float(str(value))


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
    if not series:
        return 0.0
    return series[-1][1]


def max_drawdown(series: list[tuple[int, float]]) -> float:
    if not series:
        return 0.0
    peak = series[0][1]
    drawdown = 0.0
    for _, value in series:
        peak = max(peak, value)
        if peak > 0:
            drawdown = max(drawdown, (peak - value) / peak)
    return drawdown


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


def summarize_portfolio_interval(portfolio: dict[str, Any], key: str) -> dict[str, float]:
    block = portfolio.get(key, {})
    if not isinstance(block, dict):
        return {"account_value": 0.0, "pnl": 0.0, "drawdown": 0.0, "volume": 0.0}

    account_history = parse_series(block.get("accountValueHistory"))
    pnl_history = parse_series(block.get("pnlHistory"))
    return {
        "account_value": series_last_value(account_history),
        "pnl": series_last_value(pnl_history),
        "drawdown": max_drawdown(account_history),
        "volume": get_float(block.get("vlm")),
    }


def summarize_fills(fills: list[dict[str, Any]]) -> dict[str, Any]:
    volume = 0.0
    fees = 0.0
    realized = 0.0
    winning = 0
    closing = 0
    maker = 0
    active_days: set[str] = set()
    fill_times: list[int] = []

    for fill in fills:
        px = get_float(fill.get("px"))
        size = abs(get_float(fill.get("sz")))
        volume += px * size
        fees += abs(get_float(fill.get("fee")))
        pnl = get_float(fill.get("closedPnl"))
        realized += pnl
        if abs(pnl) > 1e-12:
            closing += 1
            if pnl > 0:
                winning += 1
        if fill.get("crossed") is False:
            maker += 1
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
        "traded_volume": volume,
        "fees": fees,
        "fee_to_volume": safe_ratio(fees, volume),
        "realized_pnl": realized,
        "close_trades": closing,
        "win_rate": safe_ratio(winning, closing),
        "maker_ratio": safe_ratio(maker, len(fills)),
        "active_days": len(active_days),
        "last_fill_time": last_fill_time,
        "median_gap_hours": median_gap_hours,
    }


def build_notes(role: str, filters: list[str], fills_summary: dict[str, Any]) -> str:
    notes = list(filters)
    if fills_summary["fills"] == 0:
        notes.append("no recent fills")
    elif fills_summary["median_gap_hours"] and fills_summary["median_gap_hours"] < 0.1:
        notes.append("very high frequency")
    if role == "vault":
        notes.append("vault")
    if role == "subaccount":
        notes.append("subaccount")
    return ", ".join(notes)


def verdict_from_score(score: float) -> str:
    if score >= 80:
        return "strong"
    if score >= 65:
        return "watch"
    return "pass"


def score_candidate(
    account_value: float,
    leverage: float,
    month_pnl: float,
    week_pnl: float,
    all_time_pnl: float,
    month_drawdown: float,
    all_time_drawdown: float,
    fills_summary: dict[str, Any],
    ignore_leverage_score: bool = False,
) -> float:
    score = 0.0
    score += 22 * score_band(month_pnl, good=1.0, bad=0.0)
    score += 12 * score_band(week_pnl, good=1.0, bad=0.0)
    score += 12 * score_band(all_time_pnl, good=1.0, bad=0.0)
    score += 14 * score_band(month_drawdown, good=0.10, bad=0.30, invert=True)
    score += 8 * score_band(all_time_drawdown, good=0.20, bad=0.50, invert=True)
    if not ignore_leverage_score:
        score += 12 * score_band(leverage, good=1.5, bad=6.0, invert=True)
    score += 8 * score_band(account_value, good=25_000.0, bad=5_000.0)
    score += 6 * score_band(fills_summary["realized_pnl"], good=1.0, bad=0.0)
    score += 4 * score_band(fills_summary["win_rate"], good=0.58, bad=0.42)
    score += 2 * score_band(fills_summary["fee_to_volume"], good=0.0, bad=0.0025, invert=True)
    return round(clamp(score, 0.0, 100.0), 2)


def analyze_address(address: str, args: argparse.Namespace) -> CandidateResult:
    role = fetch_user_role_with_retry(address, args)
    portfolio = fetch_portfolio(address, args.timeout, args.max_retries, args.retry_backoff)
    clearinghouse = fetch_clearinghouse_state(
        address, args.timeout, args.dex, args.max_retries, args.retry_backoff
    )

    end_time = datetime.now(tz=UTC)
    start_time = end_time - timedelta(days=args.days)
    fills = fetch_user_fills_by_time(
        address,
        args.timeout,
        int(start_time.timestamp() * 1000),
        int(end_time.timestamp() * 1000),
        args.pause,
        args.max_retries,
        args.retry_backoff,
    )
    fills_summary = summarize_fills(fills)

    month = summarize_portfolio_interval(portfolio, "month")
    week = summarize_portfolio_interval(portfolio, "week")
    all_time = summarize_portfolio_interval(portfolio, "allTime")

    margin_summary = clearinghouse.get("marginSummary", {})
    account_value = get_float(margin_summary.get("accountValue"))
    total_ntl_pos = get_float(margin_summary.get("totalNtlPos"))
    leverage = safe_ratio(total_ntl_pos, account_value)
    current_positions = len(clearinghouse.get("assetPositions", []) or [])

    score = score_candidate(
        account_value=account_value,
        leverage=leverage,
        month_pnl=month["pnl"],
        week_pnl=week["pnl"],
        all_time_pnl=all_time["pnl"],
        month_drawdown=month["drawdown"],
        all_time_drawdown=all_time["drawdown"],
        fills_summary=fills_summary,
        ignore_leverage_score=args.ignore_leverage_score,
    )

    filters: list[str] = []
    if account_value < args.min_account_value:
        filters.append("small_account")
    if leverage > args.max_leverage:
        filters.append("high_leverage")
    if args.max_positions > 0 and current_positions > args.max_positions:
        filters.append("too_many_positions")
    if month["drawdown"] > args.max_drawdown:
        filters.append("high_drawdown")
    if month["pnl"] <= 0:
        filters.append("month_pnl<=0")
    if all_time["pnl"] <= 0:
        filters.append("all_time_pnl<=0")
    if role == "vault" and not args.include_vaults:
        filters.append("vault_excluded")
    if role == "subaccount" and not args.include_subaccounts:
        filters.append("subaccount_excluded")
    if role not in {"user", "vault", "subaccount"}:
        filters.append(f"role={role}")

    return CandidateResult(
        address=address,
        role=role,
        score=score,
        verdict=verdict_from_score(score),
        account_value=account_value,
        total_ntl_pos=total_ntl_pos,
        leverage=leverage,
        current_positions=current_positions,
        month_pnl=month["pnl"],
        week_pnl=week["pnl"],
        all_time_pnl=all_time["pnl"],
        month_drawdown=month["drawdown"],
        all_time_drawdown=all_time["drawdown"],
        realized_pnl_lookback=fills_summary["realized_pnl"],
        traded_volume_lookback=fills_summary["traded_volume"],
        fees_lookback=fills_summary["fees"],
        fee_to_volume=fills_summary["fee_to_volume"],
        close_trades=fills_summary["close_trades"],
        win_rate=fills_summary["win_rate"],
        fills=fills_summary["fills"],
        active_days=fills_summary["active_days"],
        maker_ratio=fills_summary["maker_ratio"],
        last_fill_time=fills_summary["last_fill_time"],
        notes=build_notes(role, filters, fills_summary),
    )


def fetch_user_role_with_retry(user: str, args: argparse.Namespace) -> str:
    response = post_info(
        {"type": "userRole", "user": user},
        args.timeout,
        args.max_retries,
        args.retry_backoff,
    )
    return parse_role_response(response)


def add_discovered_entry(
    discovered: dict[str, DiscoveredAddress],
    address: str,
    role: str,
    source: str,
    context: str,
) -> None:
    current = discovered.get(address)
    if current is None:
        discovered[address] = DiscoveredAddress(
            address=address,
            role=role,
            sources=source,
            context=context,
        )
        return
    source_set = {item.strip() for item in current.sources.split(",") if item.strip()}
    source_set.add(source)
    current.sources = ", ".join(sorted(source_set))
    context_set = {item.strip() for item in current.context.split(",") if item.strip()}
    if context:
        context_set.add(context)
    current.context = ", ".join(sorted(context_set))
    if current.role in {"missing", "unknown"} and role not in {"missing", "unknown"}:
        current.role = role


def parse_window_map(raw: Any) -> dict[str, dict[str, float]]:
    windows: dict[str, dict[str, float]] = {}
    if not isinstance(raw, list):
        return windows
    for item in raw:
        if not isinstance(item, list) or len(item) != 2:
            continue
        name, payload = item
        if not isinstance(name, str) or not isinstance(payload, dict):
            continue
        windows[name] = {
            "pnl": get_float(payload.get("pnl")),
            "roi": get_float(payload.get("roi")),
            "vlm": get_float(payload.get("vlm")),
        }
    return windows


def discover_candidate_pool(args: argparse.Namespace) -> tuple[list[DiscoveredAddress], list[FailedAddress]]:
    seed_path = Path(args.discover_seed_file)
    inline_seed = args.address if args.address else []
    seed_addresses = load_addresses(seed_path, inline_seed)
    if args.discover_limit > 0:
        seed_addresses = seed_addresses[: args.discover_limit]

    discovered: dict[str, DiscoveredAddress] = {}
    failed: list[FailedAddress] = []

    for idx, address in enumerate(seed_addresses, start=1):
        print(f"[discover {idx}/{len(seed_addresses)}] {address}...", file=sys.stderr)
        try:
            role = fetch_user_role_with_retry(address, args)
            add_discovered_entry(discovered, address, role, "seed", address)
            if role != "vault":
                continue
            details = fetch_vault_details(address, args)
        except Exception as exc:
            print(f"  failed: {exc}", file=sys.stderr)
            stage = "discover"
            text = str(exc)
            if "userRole" in text:
                stage = "userRole"
            elif "vaultDetails" in text:
                stage = "vaultDetails"
            failed.append(FailedAddress(address=address, stage=stage, error=text))
            continue

        if args.discover_include_leaders:
            leader = details.get("leader")
            if isinstance(leader, str) and leader.startswith("0x") and len(leader) == 42:
                add_discovered_entry(discovered, leader.lower(), "user", "vault_leader", address)

        if args.discover_include_related_vaults:
            relationship = details.get("relationship")
            if isinstance(relationship, dict):
                data = relationship.get("data")
                if isinstance(data, dict):
                    child_addresses = data.get("childAddresses")
                    if isinstance(child_addresses, list):
                        for child in child_addresses:
                            if isinstance(child, str) and child.startswith("0x") and len(child) == 42:
                                add_discovered_entry(discovered, child.lower(), "vault", "related_vault", address)

        if args.pause > 0:
            time.sleep(args.pause)

    if args.discover_leaderboard_limit > 0:
        try:
            rows = fetch_official_leaderboard(args)
        except Exception as exc:
            failed.append(FailedAddress(address="official_leaderboard", stage="leaderboard", error=str(exc)))
            rows = []

        leaderboard_added = 0
        for rank, row in enumerate(rows, start=1):
            if leaderboard_added >= args.discover_leaderboard_limit:
                break
            address_raw = row.get("ethAddress")
            if not isinstance(address_raw, str) or not address_raw.startswith("0x") or len(address_raw) != 42:
                continue
            address = address_raw.lower()
            account_value = get_float(row.get("accountValue"))
            if account_value < args.min_account_value:
                continue
            windows = parse_window_map(row.get("windowPerformances"))
            month = windows.get("month", {})
            all_time = windows.get("allTime", {})
            role = "unknown"
            try:
                role = fetch_user_role_with_retry(address, args)
            except Exception as exc:
                failed.append(FailedAddress(address=address, stage="leaderboard_userRole", error=str(exc)))
            context = f"leaderboard_rank={rank}"
            display_name = row.get("displayName")
            if isinstance(display_name, str) and display_name.strip():
                context += f"|name={display_name.strip()}"
            if month.get("pnl", 0.0) > 0:
                context += "|month_pnl>0"
            if all_time.get("pnl", 0.0) > 0:
                context += "|all_time_pnl>0"
            add_discovered_entry(discovered, address, role, "official_leaderboard", context)
            leaderboard_added += 1
            if args.pause > 0:
                time.sleep(args.pause)

    discovered_items = sorted(discovered.values(), key=lambda item: (item.role, item.address))
    return discovered_items, failed


def print_discovered_table(results: list[DiscoveredAddress]) -> None:
    if not results:
        print("No candidate addresses discovered.")
        return

    headers = ["role", "addr", "sources", "context"]
    rows = [
        [
            item.role,
            f"{item.address[:8]}...{item.address[-6:]}",
            item.sources,
            item.context if len(item.context) <= 40 else item.context[:37] + "...",
        ]
        for item in results
    ]
    widths = [len(header) for header in headers]
    for row in rows:
        for idx, cell in enumerate(row):
            widths[idx] = max(widths[idx], len(cell))

    print("  ".join(header.ljust(widths[idx]) for idx, header in enumerate(headers)))
    print("  ".join("-" * width for width in widths))
    for row in rows:
        print("  ".join(cell.ljust(widths[idx]) for idx, cell in enumerate(row)))


def write_discovered_text(path: Path, results: list[DiscoveredAddress]) -> None:
    lines = [
        "# Auto-discovered Hyperliquid candidate pool",
        "# Each address is annotated by discovered role, source type, and context below.",
    ]
    for item in results:
        lines.append(f"# role={item.role} | sources={item.sources} | context={item.context}")
        lines.append(item.address)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_discovered_csv(path: Path, results: list[DiscoveredAddress]) -> None:
    if not results:
        path.write_text("", encoding="utf-8")
        return
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(asdict(results[0]).keys()))
        writer.writeheader()
        for item in results:
            writer.writerow(asdict(item))


def should_keep(result: CandidateResult, args: argparse.Namespace) -> bool:
    if args.show_all:
        return True
    if result.score < args.min_score:
        return False
    if result.notes:
        blocked = {
            "small_account",
            "high_leverage",
            "too_many_positions",
            "high_drawdown",
            "month_pnl<=0",
            "all_time_pnl<=0",
            "vault_excluded",
            "subaccount_excluded",
        }
        if any(flag in result.notes for flag in blocked):
            return False
    return True


def format_money(value: float) -> str:
    if abs(value) >= 1_000_000:
        return f"{value/1_000_000:.2f}m"
    if abs(value) >= 1_000:
        return f"{value/1_000:.1f}k"
    return f"{value:.0f}"


def format_pct(value: float) -> str:
    return f"{value * 100:.1f}%"


def print_table(results: list[CandidateResult]) -> None:
    if not results:
        print("No candidates matched the current filters.")
        return

    headers = ["score", "role", "addr", "acct", "mon_pnl", "mon_dd", "lev", "win", "fills", "notes"]
    rows: list[list[str]] = []
    for item in results:
        rows.append(
            [
                f"{item.score:.1f}",
                item.role,
                f"{item.address[:8]}...{item.address[-6:]}",
                format_money(item.account_value),
                format_money(item.month_pnl),
                format_pct(item.month_drawdown),
                f"{item.leverage:.2f}",
                format_pct(item.win_rate),
                str(item.fills),
                item.notes or "-",
            ]
        )

    widths = [len(header) for header in headers]
    for row in rows:
        for idx, cell in enumerate(row):
            widths[idx] = max(widths[idx], len(cell))

    print("  ".join(header.ljust(widths[idx]) for idx, header in enumerate(headers)))
    print("  ".join("-" * width for width in widths))
    for row in rows:
        print("  ".join(cell.ljust(widths[idx]) for idx, cell in enumerate(row)))


def write_json(path: Path, results: list[CandidateResult]) -> None:
    payload = [asdict(item) for item in results]
    path.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")


def write_csv(path: Path, results: list[CandidateResult]) -> None:
    if not results:
        path.write_text("", encoding="utf-8")
        return
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(asdict(results[0]).keys()))
        writer.writeheader()
        for item in results:
            writer.writerow(asdict(item))


def write_failed_csv(path: Path, failed: list[FailedAddress]) -> None:
    if not failed:
        path.write_text("", encoding="utf-8")
        return
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(asdict(failed[0]).keys()))
        writer.writeheader()
        for item in failed:
            writer.writerow(asdict(item))


def analyze_addresses(addresses: list[str], args: argparse.Namespace) -> tuple[list[CandidateResult], list[FailedAddress]]:
    analyzed: list[CandidateResult] = []
    failed: list[FailedAddress] = []
    for idx, address in enumerate(addresses, start=1):
        print(f"[{idx}/{len(addresses)}] analyzing {address}...", file=sys.stderr)
        try:
            result = analyze_address(address, args)
        except Exception as exc:
            print(f"  failed: {exc}", file=sys.stderr)
            stage = "unknown"
            text = str(exc)
            if "userRole" in text:
                stage = "userRole"
            elif "portfolio" in text:
                stage = "portfolio"
            elif "clearinghouseState" in text:
                stage = "clearinghouseState"
            elif "userFillsByTime" in text:
                stage = "userFillsByTime"
            failed.append(FailedAddress(address=address, stage=stage, error=text))
            continue
        analyzed.append(result)
        if args.pause > 0:
            time.sleep(args.pause)
    analyzed.sort(key=lambda item: item.score, reverse=True)
    return analyzed, failed


def write_final_text(
    path: Path,
    results: list[CandidateResult],
    args: argparse.Namespace,
    discovered_map: dict[str, DiscoveredAddress] | None = None,
) -> None:
    lines = [
        f"# Hyperliquid final shortlist generated on {datetime.now(tz=UTC).date().isoformat()}.",
        "# Filter basis used for this file:",
        f"# - current_positions <= {args.max_positions}" if args.max_positions > 0 else "# - current_positions filter disabled",
        "# - 30d pnl > 0",
        f"# - 30d drawdown <= {args.max_drawdown * 100:.0f}%",
        f"# - leverage <= {args.max_leverage:g}",
        f"# - account_value >= {args.min_account_value:g}",
        f"# - min score >= {args.min_score:g}",
        f"# - top {len(results)} after filtering and scoring",
    ]
    if args.include_vaults:
        lines.append("# - vaults included")
    if args.include_subaccounts:
        lines.append("# - subaccounts included")
    if args.ignore_leverage_score:
        lines.append("# - leverage excluded from score")
    if discovered_map is not None:
        lines.append("# - source annotations included for addresses that came from discovery")
    for item in results:
        if discovered_map is not None:
            discovered = discovered_map.get(item.address)
            if discovered is not None:
                lines.append(
                    f"# role={discovered.role} | sources={discovered.sources} | context={discovered.context}"
                )
        lines.append(item.address)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    args = parse_args()
    if args.discover_pool:
        try:
            results, failed = discover_candidate_pool(args)
        except Exception as exc:
            print(f"Discovery failed: {exc}", file=sys.stderr)
            return 1
        discovered_map = {item.address: item for item in results}

        print_discovered_table(results)
        if args.discover_out:
            write_discovered_text(Path(args.discover_out), results)
        if args.discover_csv_out:
            write_discovered_csv(Path(args.discover_csv_out), results)
        if args.failed_out:
            write_failed_csv(Path(args.failed_out), failed)
        print(
            f"\nDiscovered {len(results)} addresses, failed {len(failed)}.",
            file=sys.stderr,
        )
        if not args.auto_final:
            return 0 if results else 1

        discovered_addresses = [item.address for item in results]
        if not discovered_addresses:
            print("No discovered addresses available for auto-final.", file=sys.stderr)
            return 1

        analyzed, analyze_failed = analyze_addresses(discovered_addresses, args)
        kept = [item for item in analyzed if should_keep(item, args)]
        final_results = kept[: max(args.auto_final_count, 0)]
        print_table(final_results)

        combined_failed = failed + analyze_failed
        final_out = Path(args.final_out) if args.final_out else DEFAULT_FINAL_OUT_PATH
        final_csv_out = Path(args.final_csv_out) if args.final_csv_out else DEFAULT_FINAL_CSV_OUT_PATH
        write_final_text(final_out, final_results, args, discovered_map=discovered_map)
        write_csv(final_csv_out, final_results)
        if args.failed_out:
            write_failed_csv(Path(args.failed_out), combined_failed)
        print(
            f"\nAuto-final kept {len(final_results)} addresses from {len(analyzed)} analyzed candidates, failed {len(combined_failed)}.",
            file=sys.stderr,
        )
        return 0 if final_results else 1

    try:
        addresses = load_addresses(Path(args.addresses_file), args.address)
    except Exception as exc:
        print(f"Failed to load addresses: {exc}", file=sys.stderr)
        return 1

    if not addresses:
        print(
            "No addresses to analyze. Add addresses to the file or pass --address.",
            file=sys.stderr,
        )
        return 1

    analyzed, failed = analyze_addresses(addresses, args)
    kept = [item for item in analyzed if should_keep(item, args)]
    shown = kept
    if args.auto_final:
        shown = kept[: max(args.auto_final_count, 0)]
    print_table(shown)

    if args.json_out:
        write_json(Path(args.json_out), analyzed)
    if args.csv_out:
        write_csv(Path(args.csv_out), analyzed)
    if args.failed_out:
        write_failed_csv(Path(args.failed_out), failed)
    if args.auto_final:
        final_out = Path(args.final_out) if args.final_out else DEFAULT_FINAL_OUT_PATH
        final_csv_out = Path(args.final_csv_out) if args.final_csv_out else DEFAULT_FINAL_CSV_OUT_PATH
        write_final_text(final_out, shown, args)
        write_csv(final_csv_out, shown)

    print(
        f"\nAnalyzed {len(analyzed)} addresses, kept {len(kept)} after filters, failed {len(failed)}.",
        file=sys.stderr,
    )
    if args.auto_final:
        print(
            f"Auto-final wrote {len(shown)} addresses.",
            file=sys.stderr,
        )
    return 0 if analyzed else 1


if __name__ == "__main__":
    raise SystemExit(main())
