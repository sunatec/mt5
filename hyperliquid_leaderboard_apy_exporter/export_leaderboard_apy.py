#!/usr/bin/env python3

from __future__ import annotations

import argparse
import csv
import json
import math
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


API_URL = "https://api.hyperliquid.xyz/info"
LEADERBOARD_URL = "https://stats-data.hyperliquid.xyz/Mainnet/leaderboard"
MS_PER_DAY = 86_400_000


def eprint(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


def normalize_address(value: str) -> str:
    address = value.strip().lower()
    if not address.startswith("0x") or len(address) != 42:
        raise ValueError(f"Invalid address: {value}")
    return address


def get_float(value: Any) -> float:
    if value in (None, ""):
        return 0.0
    if isinstance(value, (int, float)):
        return float(value)
    return float(str(value))


class HyperliquidClient:
    def __init__(self, timeout: float, max_retries: int, retry_backoff: float):
        self.timeout = timeout
        self.max_retries = max_retries
        self.retry_backoff = retry_backoff

    def post_info(self, payload: dict[str, Any]) -> Any:
        body = json.dumps(payload).encode("utf-8")
        request = Request(
            API_URL,
            data=body,
            headers={"Content-Type": "application/json", "User-Agent": "hl-leaderboard-apy-exporter/1.0"},
        )
        return self._request_json(request, f"payload {payload}")

    def fetch_json_url(self, url: str) -> Any:
        request = Request(url, headers={"User-Agent": "hl-leaderboard-apy-exporter/1.0"})
        return self._request_json(request, f"url {url}")

    def _request_json(self, request: Request, target: str) -> Any:
        attempt = 0
        while True:
            try:
                with urlopen(request, timeout=self.timeout) as response:
                    return json.loads(response.read().decode("utf-8"))
            except HTTPError as exc:
                detail = exc.read().decode("utf-8", errors="replace")
                if exc.code == 429 and attempt < self.max_retries:
                    time.sleep(self.retry_backoff * (2**attempt))
                    attempt += 1
                    continue
                raise RuntimeError(f"HTTP {exc.code} for {target}: {detail}") from exc
            except URLError as exc:
                if attempt < self.max_retries:
                    time.sleep(self.retry_backoff * (2**attempt))
                    attempt += 1
                    continue
                raise RuntimeError(f"Network error for {target}: {exc}") from exc

    def leaderboard(self) -> list[dict[str, Any]]:
        response = self.fetch_json_url(LEADERBOARD_URL)
        rows = response.get("leaderboardRows")
        if not isinstance(response, dict) or not isinstance(rows, list):
            raise RuntimeError(f"Unexpected leaderboard response: {response!r}")
        return [row for row in rows if isinstance(row, dict)]

    def user_role(self, address: str) -> dict[str, Any]:
        response = self.post_info({"type": "userRole", "user": address})
        if isinstance(response, str):
            return {"role": response.lower()}
        if isinstance(response, dict):
            role = response.get("role")
            if isinstance(role, str):
                return {"role": role.lower(), "data": response.get("data")}
        raise RuntimeError(f"Unexpected userRole response for {address}: {response!r}")

    def portfolio(self, address: str) -> dict[str, Any]:
        response = self.post_info({"type": "portfolio", "user": address})
        if not isinstance(response, list):
            raise RuntimeError(f"Unexpected portfolio response for {address}: {response!r}")
        result: dict[str, Any] = {}
        for item in response:
            if isinstance(item, list) and len(item) == 2 and isinstance(item[0], str):
                result[item[0]] = item[1]
        return result

    def vault_details(self, address: str) -> dict[str, Any]:
        response = self.post_info({"type": "vaultDetails", "vaultAddress": address})
        if not isinstance(response, dict):
            raise RuntimeError(f"Unexpected vaultDetails response for {address}: {response!r}")
        return response


@dataclass
class ExportRow:
    rank: int
    leaderboard_address: str
    metric_address: str
    role: str
    display_name: str
    account_value: float
    source: str
    requested_days: float
    actual_days: float | None
    roi: float | None
    apr: float | None
    apy: float | None
    notes: str


def choose_portfolio_bucket(portfolio: dict[str, Any], requested_days: float) -> tuple[str, dict[str, Any]]:
    preferred = ["day", "week", "month", "allTime"]
    if requested_days <= 1:
        order = ["day", "week", "month", "allTime"]
    elif requested_days <= 7:
        order = ["week", "month", "allTime", "day"]
    elif requested_days <= 30:
        order = ["month", "allTime", "week", "day"]
    else:
        order = ["allTime", "month", "week", "day"]
    for name in order:
        payload = portfolio.get(name)
        if isinstance(payload, dict):
            history = payload.get("accountValueHistory")
            if isinstance(history, list) and len(history) >= 2:
                return name, payload
    for name in preferred:
        payload = portfolio.get(name)
        if isinstance(payload, dict):
            history = payload.get("accountValueHistory")
            if isinstance(history, list) and len(history) >= 2:
                return name, payload
    raise RuntimeError("No usable accountValueHistory found in portfolio response")


def parse_account_value_history(payload: dict[str, Any]) -> list[tuple[int, float]]:
    raw_history = payload.get("accountValueHistory")
    if not isinstance(raw_history, list):
        raise RuntimeError("Missing accountValueHistory")
    history: list[tuple[int, float]] = []
    for item in raw_history:
        if not isinstance(item, list) or len(item) != 2:
            continue
        timestamp, value = item
        try:
            ts_int = int(timestamp)
            value_float = get_float(value)
        except (TypeError, ValueError):
            continue
        history.append((ts_int, value_float))
    if len(history) < 2:
        raise RuntimeError("Not enough accountValueHistory points")
    history.sort(key=lambda item: item[0])
    return history


def nearest_history_index(history: list[tuple[int, float]], target_ms: int) -> int:
    best_index = 0
    best_distance = abs(history[0][0] - target_ms)
    for index, item in enumerate(history[1:], start=1):
        distance = abs(item[0] - target_ms)
        if distance < best_distance:
            best_index = index
            best_distance = distance
    return best_index


def annualize_history(history: list[tuple[int, float]], requested_days: float) -> tuple[float, float, float]:
    end_ts, end_value = history[-1]
    if end_value <= 0:
        raise RuntimeError("Latest account value is not positive")
    target_ts = end_ts - int(requested_days * MS_PER_DAY)
    start_index = nearest_history_index(history, target_ts)
    if start_index >= len(history) - 1:
        start_index = len(history) - 2
    start_ts, start_value = history[start_index]
    if start_value <= 0:
        raise RuntimeError("Start account value is not positive")
    actual_days = (end_ts - start_ts) / MS_PER_DAY
    if actual_days <= 0:
        raise RuntimeError("Computed period is not positive")
    roi = (end_value / start_value) - 1.0
    apr = roi * (365.0 / actual_days)
    apy = math.pow(end_value / start_value, 365.0 / actual_days) - 1.0
    return actual_days, roi, apr, apy


def apr_to_apy(apr: float) -> float:
    return math.pow(1.0 + (apr / 365.0), 365.0) - 1.0


def process_non_vault(
    client: HyperliquidClient,
    rank: int,
    leaderboard_address: str,
    metric_address: str,
    role: str,
    display_name: str,
    account_value: float,
    requested_days: float,
) -> ExportRow:
    portfolio = client.portfolio(metric_address)
    bucket_name, payload = choose_portfolio_bucket(portfolio, requested_days)
    history = parse_account_value_history(payload)
    actual_days, roi, apr, apy = annualize_history(history, requested_days)
    notes = f"portfolio_bucket={bucket_name}"
    if metric_address != leaderboard_address:
        notes += f"|metric_address_from_{role}"
    return ExportRow(
        rank=rank,
        leaderboard_address=leaderboard_address,
        metric_address=metric_address,
        role=role,
        display_name=display_name,
        account_value=account_value,
        source="portfolio_account_value_history",
        requested_days=requested_days,
        actual_days=actual_days,
        roi=roi,
        apr=apr,
        apy=apy,
        notes=notes,
    )


def process_vault(
    client: HyperliquidClient,
    rank: int,
    address: str,
    display_name: str,
    account_value: float,
    requested_days: float,
) -> ExportRow:
    details = client.vault_details(address)
    apr = get_float(details.get("apr"))
    if apr == 0.0 and "apr" not in details:
        raise RuntimeError(f"Vault APR missing in vaultDetails for {address}")
    name = display_name or str(details.get("name") or "")
    return ExportRow(
        rank=rank,
        leaderboard_address=address,
        metric_address=address,
        role="vault",
        display_name=name,
        account_value=account_value,
        source="vault_details_apr",
        requested_days=requested_days,
        actual_days=None,
        roi=None,
        apr=apr,
        apy=apr_to_apy(apr),
        notes="apr_from_vaultDetails",
    )


def row_sort_key(item: ExportRow) -> tuple[float, float]:
    apy = item.apy if item.apy is not None and math.isfinite(item.apy) else float("-inf")
    apr = item.apr if item.apr is not None and math.isfinite(item.apr) else float("-inf")
    return (apy, apr)


def format_optional_float(value: float | None) -> str:
    if value is None or not math.isfinite(value):
        return ""
    return f"{value:.12f}"


def resolve_metric_address(role_response: dict[str, Any], leaderboard_address: str) -> tuple[str, str]:
    role = str(role_response.get("role") or "unknown").lower()
    if role == "agent":
        data = role_response.get("data")
        if isinstance(data, dict) and isinstance(data.get("user"), str):
            return role, normalize_address(data["user"])
    return role, leaderboard_address


def write_csv(path: Path, rows: list[ExportRow]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "rank",
                "leaderboard_address",
                "metric_address",
                "role",
                "display_name",
                "account_value",
                "source",
                "requested_days",
                "actual_days",
                "roi",
                "apr",
                "apy",
                "notes",
            ]
        )
        for item in rows:
            writer.writerow(
                [
                    item.rank,
                    item.leaderboard_address,
                    item.metric_address,
                    item.role,
                    item.display_name,
                    f"{item.account_value:.8f}",
                    item.source,
                    f"{item.requested_days:.4f}",
                    format_optional_float(item.actual_days),
                    format_optional_float(item.roi),
                    format_optional_float(item.apr),
                    format_optional_float(item.apy),
                    item.notes,
                ]
            )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Export Hyperliquid leaderboard addresses to CSV. "
            "Vault rows use official vaultDetails.apr. "
            "Other rows annualize returns from portfolio accountValueHistory."
        )
    )
    parser.add_argument("--days", type=float, required=True, help="Requested lookback window in days, e.g. 7 or 30.")
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("hyperliquid_leaderboard_apy_exporter") / "output" / "leaderboard_apy.csv",
        help="Output CSV path.",
    )
    parser.add_argument("--limit", type=int, default=0, help="Maximum leaderboard rows to process. 0 means all.")
    parser.add_argument(
        "--min-account-value",
        type=float,
        default=0.0,
        help="Skip leaderboard rows below this account value.",
    )
    parser.add_argument("--timeout", type=float, default=15.0, help="HTTP timeout in seconds.")
    parser.add_argument("--max-retries", type=int, default=3, help="Max retries for HTTP 429 or network errors.")
    parser.add_argument("--retry-backoff", type=float, default=1.0, help="Base retry backoff in seconds.")
    parser.add_argument("--pause", type=float, default=0.0, help="Pause between address requests in seconds.")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.days <= 0:
        eprint("--days must be greater than 0")
        return 2

    client = HyperliquidClient(
        timeout=args.timeout,
        max_retries=args.max_retries,
        retry_backoff=args.retry_backoff,
    )

    eprint("Loading leaderboard rows...")
    rows = client.leaderboard()
    exported: list[ExportRow] = []
    failed: list[str] = []
    accepted = 0

    for rank, row in enumerate(rows, start=1):
        if args.limit > 0 and accepted >= args.limit:
            break
        address_raw = row.get("ethAddress")
        if not isinstance(address_raw, str):
            continue
        try:
            leaderboard_address = normalize_address(address_raw)
        except ValueError:
            continue
        account_value = get_float(row.get("accountValue"))
        if account_value < args.min_account_value:
            continue

        display_name = str(row.get("displayName") or "")
        accepted += 1
        eprint(f"[{accepted}] rank={rank} address={leaderboard_address}")
        try:
            role_response = client.user_role(leaderboard_address)
            role, metric_address = resolve_metric_address(role_response, leaderboard_address)
            if role == "vault":
                exported.append(
                    process_vault(
                        client=client,
                        rank=rank,
                        address=leaderboard_address,
                        display_name=display_name,
                        account_value=account_value,
                        requested_days=args.days,
                    )
                )
            else:
                exported.append(
                    process_non_vault(
                        client=client,
                        rank=rank,
                        leaderboard_address=leaderboard_address,
                        metric_address=metric_address,
                        role=role,
                        display_name=display_name,
                        account_value=account_value,
                        requested_days=args.days,
                    )
                )
        except Exception as exc:
            failed.append(f"rank={rank} address={leaderboard_address} error={exc}")
        if args.pause > 0:
            time.sleep(args.pause)

    exported.sort(key=row_sort_key, reverse=True)
    write_csv(args.output, exported)

    eprint(f"Exported {len(exported)} rows to {args.output}")
    if failed:
        eprint(f"Failed rows: {len(failed)}")
        for item in failed[:10]:
            eprint(f"  - {item}")
        if len(failed) > 10:
            eprint(f"  ... {len(failed) - 10} more failures omitted")

    return 0 if exported else 1


if __name__ == "__main__":
    raise SystemExit(main())
