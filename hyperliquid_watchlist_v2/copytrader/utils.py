from __future__ import annotations

import json
from pathlib import Path
from typing import Any
from urllib.parse import urlencode
from urllib.request import Request, urlopen


def get_float(value: Any) -> float:
    if value in (None, ""):
        return 0.0
    if isinstance(value, (int, float)):
        return float(value)
    return float(str(value))


def normalize_address(value: str) -> str:
    address = value.strip().lower()
    if not address.startswith("0x") or len(address) != 42:
        raise ValueError(f"Invalid address: {value}")
    return address


def load_targets(path: str) -> list[str]:
    items: list[str] = []
    seen: set[str] = set()
    for raw in Path(path).read_text(encoding="utf-8").splitlines():
        value = raw.strip()
        if not value or value.startswith("#"):
            continue
        address = normalize_address(value)
        if address not in seen:
            seen.add(address)
            items.append(address)
    return items


def load_state(path: str) -> dict[str, Any]:
    file_path = Path(path)
    if not file_path.exists():
        return {"targets": {}, "updated_at": ""}
    data = json.loads(file_path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Invalid state file: {path}")
    if not isinstance(data.get("targets"), dict):
        data["targets"] = {}
    return data


def save_state(path: str, state: dict[str, Any]) -> None:
    file_path = Path(path)
    file_path.parent.mkdir(parents=True, exist_ok=True)
    file_path.write_text(json.dumps(state, ensure_ascii=False, indent=2), encoding="utf-8")


def signed_notional(size: float, position_value: float) -> float:
    if abs(size) < 1e-12:
        return 0.0
    return abs(position_value) if size > 0 else -abs(position_value)


def format_number(value: float) -> str:
    if abs(value) >= 1_000_000:
        return f"{value:,.0f}"
    if abs(value) >= 1_000:
        return f"{value:,.2f}"
    if abs(value) >= 1:
        return f"{value:,.4f}"
    return f"{value:.6f}".rstrip("0").rstrip(".")


def format_signed(value: float) -> str:
    if value > 0:
        return f"+{format_number(value)}"
    if value < 0:
        return f"-{format_number(abs(value))}"
    return "0"


def send_telegram(text: str, settings: dict[str, Any]) -> None:
    if not settings["telegram_enabled"]:
        return
    query = urlencode({"chat_id": settings["telegram_chat_id"]})
    url = f"https://api.telegram.org/bot{settings['telegram_bot_token']}/sendMessage?{query}"
    body = json.dumps(
        {"chat_id": settings["telegram_chat_id"], "text": text, "disable_web_page_preview": True}
    ).encode("utf-8")
    request = Request(
        url,
        data=body,
        headers={"Content-Type": "application/json", "User-Agent": "hl-copytrader/1.0"},
    )
    with urlopen(request, timeout=20) as response:
        response.read()
