from __future__ import annotations

import json
import time
from datetime import datetime, timezone
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


API_URL = "https://api.hyperliquid.xyz/info"
LEADERBOARD_URL = "https://stats-data.hyperliquid.xyz/Mainnet/leaderboard"
UTC = timezone.utc


def normalize_address(value: str) -> str:
    address = value.strip().lower()
    if not address.startswith("0x") or len(address) != 42:
        raise ValueError(f"Invalid address: {value}")
    return address


def load_seed_addresses(path: str, extra_addresses: list[str]) -> list[str]:
    result: list[str] = []
    seen: set[str] = set()

    for raw in open(path, "r", encoding="utf-8").read().splitlines():
        value = raw.strip()
        if not value or value.startswith("#"):
            continue
        address = normalize_address(value)
        if address not in seen:
            seen.add(address)
            result.append(address)

    for value in extra_addresses:
        address = normalize_address(value)
        if address not in seen:
            seen.add(address)
            result.append(address)
    return result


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
            headers={"Content-Type": "application/json", "User-Agent": "hl-watchlist-v2/1.0"},
        )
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
                raise RuntimeError(f"HTTP {exc.code} for payload {payload}: {detail}") from exc
            except URLError as exc:
                if attempt < self.max_retries:
                    time.sleep(self.retry_backoff * (2**attempt))
                    attempt += 1
                    continue
                raise RuntimeError(f"Network error for payload {payload}: {exc}") from exc

    def fetch_json_url(self, url: str) -> Any:
        request = Request(url, headers={"User-Agent": "hl-watchlist-v2/1.0"})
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
                raise RuntimeError(f"HTTP {exc.code} for url {url}: {detail}") from exc
            except URLError as exc:
                if attempt < self.max_retries:
                    time.sleep(self.retry_backoff * (2**attempt))
                    attempt += 1
                    continue
                raise RuntimeError(f"Network error for url {url}: {exc}") from exc

    def user_role(self, address: str) -> str:
        response = self.post_info({"type": "userRole", "user": address})
        if isinstance(response, str):
            return response.lower()
        if isinstance(response, dict) and isinstance(response.get("role"), str):
            return str(response["role"]).lower()
        return str(response).lower()

    def portfolio(self, address: str) -> dict[str, Any]:
        response = self.post_info({"type": "portfolio", "user": address})
        if not isinstance(response, list):
            raise RuntimeError(f"Unexpected portfolio response for {address}: {response!r}")
        result: dict[str, Any] = {}
        for item in response:
            if isinstance(item, list) and len(item) == 2:
                result[str(item[0])] = item[1]
        return result

    def clearinghouse_state(self, address: str) -> dict[str, Any]:
        response = self.post_info({"type": "clearinghouseState", "user": address})
        if not isinstance(response, dict):
            raise RuntimeError(f"Unexpected clearinghouseState response for {address}: {response!r}")
        return response

    def fills_by_time(self, address: str, start_time_ms: int, end_time_ms: int, pause: float) -> list[dict[str, Any]]:
        fills: list[dict[str, Any]] = []
        cursor = start_time_ms
        pages = 0
        while cursor <= end_time_ms and pages < 10:
            response = self.post_info(
                {
                    "type": "userFillsByTime",
                    "user": address,
                    "startTime": cursor,
                    "endTime": end_time_ms,
                    "aggregateByTime": True,
                }
            )
            if not isinstance(response, list):
                raise RuntimeError(f"Unexpected fills response for {address}: {response!r}")
            page = [item for item in response if isinstance(item, dict)]
            if not page:
                break
            fills.extend(page)
            pages += 1
            cursor = max(int(item.get("time", 0)) for item in page) + 1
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

    def vault_details(self, address: str) -> dict[str, Any]:
        response = self.post_info({"type": "vaultDetails", "vaultAddress": address})
        if not isinstance(response, dict):
            raise RuntimeError(f"Unexpected vaultDetails response for {address}: {response!r}")
        return response

    def vault_summaries(self) -> list[dict[str, Any]]:
        response = self.post_info({"type": "vaultSummaries"})
        if isinstance(response, list):
            return [item for item in response if isinstance(item, dict)]
        if isinstance(response, dict):
            for key in ("vaultSummaries", "vaults", "data", "rows"):
                value = response.get(key)
                if isinstance(value, list):
                    return [item for item in value if isinstance(item, dict)]
            nested = response.get("value")
            if isinstance(nested, list):
                return [item for item in nested if isinstance(item, dict)]
            nested = response.get("leadingVaults")
            if isinstance(nested, list):
                return [item for item in nested if isinstance(item, dict)]
            if isinstance(nested, dict):
                rows = nested.get("vaultSummaries")
                if isinstance(rows, list):
                    return [item for item in rows if isinstance(item, dict)]
        raise RuntimeError(f"Unexpected vaultSummaries response: {response!r}")

    def leaderboard(self) -> list[dict[str, Any]]:
        response = self.fetch_json_url(LEADERBOARD_URL)
        if not isinstance(response, dict) or not isinstance(response.get("leaderboardRows"), list):
            raise RuntimeError(f"Unexpected leaderboard response: {response!r}")
        return [row for row in response["leaderboardRows"] if isinstance(row, dict)]


def get_float(value: Any) -> float:
    if value in (None, ""):
        return 0.0
    if isinstance(value, (int, float)):
        return float(value)
    return float(str(value))


def now_ms() -> int:
    return int(datetime.now(tz=UTC).timestamp() * 1000)
