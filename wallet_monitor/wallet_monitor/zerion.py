from __future__ import annotations

import base64
import json
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

from .config import ZerionConfig


class ZerionError(RuntimeError):
    pass


class ZerionClient:
    def __init__(self, config: ZerionConfig) -> None:
        self.config = config
        credentials = f"{config.api_key}:{config.api_password}".encode("utf-8")
        self.auth_header = "Basic " + base64.b64encode(credentials).decode("ascii")

    def wallet_transactions(
        self,
        address: str,
        chain_ids: tuple[str, ...],
        operation_types: tuple[str, ...],
        currency: str,
        page_size: int,
        min_mined_at: int | None = None,
    ) -> list[dict[str, Any]]:
        params: dict[str, str] = {
            "currency": currency,
            "page[size]": str(page_size),
            "filter[operation_types]": ",".join(operation_types),
            "filter[trash]": "only_non_trash",
        }
        if chain_ids:
            params["filter[chain_ids]"] = ",".join(chain_ids)
        if min_mined_at is not None:
            params["filter[min_mined_at]"] = str(min_mined_at)

        path = f"/wallets/{urllib.parse.quote(address)}/transactions/"
        payload = self._get(path, params)
        data = payload.get("data", [])
        if not isinstance(data, list):
            raise ZerionError("Unexpected Zerion response: data is not a list")
        return data

    def list_chains(self) -> list[dict[str, Any]]:
        payload = self._get("/chains/", {})
        data = payload.get("data", [])
        if not isinstance(data, list):
            raise ZerionError("Unexpected Zerion response: data is not a list")
        return data

    def _get(self, path: str, params: dict[str, str]) -> dict[str, Any]:
        query = urllib.parse.urlencode(params, doseq=False)
        url = f"{self.config.base_url}{path}"
        if query:
            url = f"{url}?{query}"
        request = urllib.request.Request(
            url,
            headers={
                "Authorization": self.auth_header,
                "Accept": "application/json",
            },
            method="GET",
        )

        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return json.loads(response.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")
            raise ZerionError(f"HTTP {exc.code}: {detail}") from exc
        except urllib.error.URLError as exc:
            raise ZerionError(f"request failed: {exc}") from exc
        except json.JSONDecodeError as exc:
            raise ZerionError(f"invalid JSON response: {exc}") from exc

