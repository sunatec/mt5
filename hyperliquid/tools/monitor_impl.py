#!/usr/bin/env python3
"""
Monitor Hyperliquid addresses and send alerts to Telegram / Feishu.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from hyperliquid.tools.smart_money import (
    DEFAULT_FINAL_OUT_PATH,
    OUTPUT_DIR,
    UTC,
    fetch_clearinghouse_state,
    fetch_user_fills_by_time,
    get_float,
    load_addresses,
)

try:
    from zoneinfo import ZoneInfo
except ImportError:  # pragma: no cover
    ZoneInfo = None  # type: ignore[assignment]


STATE_VERSION = 1
MAX_SEEN_FILL_IDS = 400


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Monitor Hyperliquid addresses and alert on fills / position changes."
    )
    parser.add_argument("--config", help="Optional JSON config file.")
    parser.add_argument("--addresses-file", help="Text file containing one address per line.")
    parser.add_argument("--state-file", help="JSON state file for dedupe and position tracking.")
    parser.add_argument("--poll-seconds", type=float, help="Polling interval in seconds. Default: 30")
    parser.add_argument(
        "--fills-lookback-minutes",
        type=int,
        help="Maximum backfill window for fills polling. Default: 720",
    )
    parser.add_argument(
        "--fill-overlap-seconds",
        type=int,
        help="Overlap window used when polling fills. Default: 60",
    )
    parser.add_argument("--dex", help="Perp dex name. Empty string uses default perp dex.")
    parser.add_argument("--timeout", type=float, help="HTTP timeout in seconds. Default: 20")
    parser.add_argument("--pause", type=float, help="Pause between requests in seconds. Default: 0.3")
    parser.add_argument("--max-retries", type=int, help="Maximum retries for transient requests. Default: 4")
    parser.add_argument("--retry-backoff", type=float, help="Base seconds for exponential retry backoff. Default: 2")
    parser.add_argument("--telegram-bot-token", help="Telegram bot token.")
    parser.add_argument("--telegram-chat-id", help="Telegram chat id.")
    parser.add_argument("--feishu-webhook", help="Feishu custom bot webhook.")
    parser.add_argument("--timezone", help="Display timezone. Default: Asia/Shanghai")
    parser.add_argument("--heartbeat-hours", type=float, help="Send heartbeat every N hours. Default: 12")
    parser.add_argument("--max-fill-lines", type=int, help="Maximum fill lines for fallback fill alerts. Default: 5")
    parser.add_argument("--min-change-ratio", type=float, help="Minimum quantity change ratio to alert. 0 disables it. Default: 0")
    parser.add_argument("--min-change-value", type=float, help="Minimum value change to alert. Default: 100")
    parser.add_argument("--min-current-value", type=float, help="Minimum current position value to alert. Default: 500")
    parser.add_argument("--notify-startup", action="store_true", help="Send startup message.")
    parser.add_argument("--notify-errors", action="store_true", help="Send request failures to channels.")
    parser.add_argument("--no-fill-alerts", action="store_true", help="Disable fill-only alerts.")
    parser.add_argument("--no-position-alerts", action="store_true", help="Disable position alerts.")
    parser.add_argument("--once", action="store_true", help="Run one cycle and exit.")
    return parser.parse_args()


def load_json(path: Path) -> dict[str, Any]:
    if not path.exists():
        raise FileNotFoundError(f"Config file not found: {path}")
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Config file must contain a JSON object: {path}")
    return data


def pick_value(
    cli_value: Any,
    config: dict[str, Any],
    config_key: str,
    env_key: str | None = None,
    default: Any = None,
) -> Any:
    if cli_value not in (None, ""):
        return cli_value
    if config_key in config and config[config_key] not in (None, ""):
        return config[config_key]
    if env_key:
        env_value = os.getenv(env_key)
        if env_value not in (None, ""):
            return env_value
    return default


def build_settings(args: argparse.Namespace) -> dict[str, Any]:
    config: dict[str, Any] = {}
    if args.config:
        config = load_json(Path(args.config))

    settings = {
        "addresses_file": str(
            pick_value(args.addresses_file, config, "addresses_file", default=str(DEFAULT_FINAL_OUT_PATH))
        ),
        "state_file": str(
            pick_value(
                args.state_file,
                config,
                "state_file",
                default=str(OUTPUT_DIR / "hyperliquid_monitor_state.json"),
            )
        ),
        "poll_seconds": float(pick_value(args.poll_seconds, config, "poll_seconds", default=30.0)),
        "fills_lookback_minutes": int(
            pick_value(args.fills_lookback_minutes, config, "fills_lookback_minutes", default=720)
        ),
        "fill_overlap_seconds": int(
            pick_value(args.fill_overlap_seconds, config, "fill_overlap_seconds", default=60)
        ),
        "dex": str(pick_value(args.dex, config, "dex", default="")),
        "timeout": float(pick_value(args.timeout, config, "timeout", default=20.0)),
        "pause": float(pick_value(args.pause, config, "pause", default=0.3)),
        "max_retries": int(pick_value(args.max_retries, config, "max_retries", default=4)),
        "retry_backoff": float(pick_value(args.retry_backoff, config, "retry_backoff", default=2.0)),
        "telegram_bot_token": str(
            pick_value(
                args.telegram_bot_token,
                config,
                "telegram_bot_token",
                env_key="HL_TELEGRAM_BOT_TOKEN",
                default="",
            )
        ),
        "telegram_chat_id": str(
            pick_value(
                args.telegram_chat_id,
                config,
                "telegram_chat_id",
                env_key="HL_TELEGRAM_CHAT_ID",
                default="",
            )
        ),
        "feishu_webhook": str(
            pick_value(
                args.feishu_webhook,
                config,
                "feishu_webhook",
                env_key="HL_FEISHU_WEBHOOK",
                default="",
            )
        ),
        "timezone": str(pick_value(args.timezone, config, "timezone", default="Asia/Shanghai")),
        "heartbeat_hours": float(pick_value(args.heartbeat_hours, config, "heartbeat_hours", default=12.0)),
        "max_fill_lines": int(pick_value(args.max_fill_lines, config, "max_fill_lines", default=5)),
        "min_change_ratio": float(pick_value(args.min_change_ratio, config, "min_change_ratio", default=0.0)),
        "min_change_value": float(pick_value(args.min_change_value, config, "min_change_value", default=100.0)),
        "min_current_value": float(pick_value(args.min_current_value, config, "min_current_value", default=500.0)),
        "notify_startup": bool(args.notify_startup or config.get("notify_startup", False)),
        "notify_errors": bool(args.notify_errors or config.get("notify_errors", False)),
        "fill_alerts": not (args.no_fill_alerts or config.get("no_fill_alerts", False)),
        "position_alerts": not (args.no_position_alerts or config.get("no_position_alerts", False)),
        "once": bool(args.once),
    }
    settings["address_routes"] = build_address_routes(settings, config)
    return settings


def build_address_routes(settings: dict[str, Any], config: dict[str, Any]) -> list[dict[str, Any]]:
    raw_routes = config.get("address_routes")
    if raw_routes is None:
        return [
            {
                "name": "default",
                "addresses_file": settings["addresses_file"],
                "telegram_chat_id": settings["telegram_chat_id"],
                "telegram_message_thread_id": None,
                "feishu_webhook": settings["feishu_webhook"],
            }
        ]
    if not isinstance(raw_routes, list) or not raw_routes:
        raise ValueError("Config key 'address_routes' must be a non-empty array.")

    routes: list[dict[str, Any]] = []
    for index, item in enumerate(raw_routes):
        if not isinstance(item, dict):
            raise ValueError(f"address_routes[{index}] must be an object.")
        addresses_file = str(item.get("addresses_file") or "").strip()
        if not addresses_file:
            raise ValueError(f"address_routes[{index}].addresses_file is required.")
        thread_id = item.get("telegram_message_thread_id")
        if thread_id in ("", None):
            thread_id = None
        else:
            thread_id = int(thread_id)
        routes.append(
            {
                "name": str(item.get("name") or f"route{index + 1}"),
                "addresses_file": addresses_file,
                "telegram_chat_id": str(item.get("telegram_chat_id") or settings["telegram_chat_id"]),
                "telegram_message_thread_id": thread_id,
                "feishu_webhook": str(item.get("feishu_webhook") or settings["feishu_webhook"]),
            }
        )
    return routes


def resolve_timezone(name: str):
    if ZoneInfo is None:
        return UTC
    try:
        return ZoneInfo(name)
    except Exception:
        return UTC


def load_state(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {"version": STATE_VERSION, "addresses": {}, "last_heartbeat_at": ""}
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Invalid state file: {path}")
    if not isinstance(data.get("addresses"), dict):
        data["addresses"] = {}
    data.setdefault("version", STATE_VERSION)
    data.setdefault("last_heartbeat_at", "")
    return data


def save_state(path: Path, state: dict[str, Any]) -> None:
    state["updated_at"] = datetime.now(tz=UTC).isoformat()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(state, ensure_ascii=False, indent=2), encoding="utf-8")


def post_json(url: str, payload: dict[str, Any], timeout: float) -> Any:
    body = json.dumps(payload).encode("utf-8")
    request = Request(
        url,
        data=body,
        headers={"Content-Type": "application/json", "User-Agent": "hyperliquid-monitor/1.0"},
    )
    with urlopen(request, timeout=timeout) as response:
        raw = response.read().decode("utf-8")
    if not raw:
        return {}
    return json.loads(raw)


def send_telegram(text: str, settings: dict[str, Any]) -> None:
    token = settings["telegram_bot_token"]
    chat_id = settings["telegram_chat_id"]
    if not token or not chat_id:
        return
    query = urlencode({"chat_id": chat_id})
    url = f"https://api.telegram.org/bot{token}/sendMessage?{query}"
    payload = {"chat_id": chat_id, "text": text, "disable_web_page_preview": True}
    thread_id = settings.get("telegram_message_thread_id")
    if thread_id is not None:
        payload["message_thread_id"] = int(thread_id)
    post_json(url, payload, settings["timeout"])


def send_feishu(text: str, settings: dict[str, Any]) -> None:
    webhook = settings["feishu_webhook"]
    if not webhook:
        return
    payload = {"msg_type": "text", "content": {"text": text}}
    post_json(webhook, payload, settings["timeout"])


def notify(text: str, settings: dict[str, Any]) -> None:
    if not settings["telegram_bot_token"] and not settings["feishu_webhook"]:
        print(text)
        return
    errors: list[str] = []
    try:
        send_telegram(text, settings)
    except (HTTPError, URLError, RuntimeError, ValueError) as exc:
        errors.append(f"telegram: {exc}")
    try:
        send_feishu(text, settings)
    except (HTTPError, URLError, RuntimeError, ValueError) as exc:
        errors.append(f"feishu: {exc}")
    if errors:
        print(f"Notification failed: {'; '.join(errors)}", file=sys.stderr)


def short_address(address: str) -> str:
    return f"{address[:6]}...{address[-4:]}"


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


def format_time_ms(ts_ms: int, tzinfo: Any) -> str:
    return datetime.fromtimestamp(ts_ms / 1000, tz=UTC).astimezone(tzinfo).strftime("%Y-%m-%d %H:%M:%S")


def load_address_book(path: Path) -> list[str]:
    return load_addresses(path, [])


def build_route_settings(settings: dict[str, Any], route: dict[str, Any]) -> dict[str, Any]:
    route_settings = dict(settings)
    route_settings["addresses_file"] = route["addresses_file"]
    route_settings["telegram_chat_id"] = route["telegram_chat_id"]
    route_settings["telegram_message_thread_id"] = route["telegram_message_thread_id"]
    route_settings["feishu_webhook"] = route["feishu_webhook"]
    route_settings["route_name"] = route["name"]
    return route_settings


def extract_positions(clearinghouse: dict[str, Any]) -> dict[str, dict[str, float | str]]:
    positions: dict[str, dict[str, float | str]] = {}
    margin_summary = clearinghouse.get("marginSummary", {})
    account_value = 0.0
    if isinstance(margin_summary, dict):
        account_value = get_float(margin_summary.get("accountValue"))

    for item in clearinghouse.get("assetPositions", []) or []:
        if not isinstance(item, dict):
            continue
        position = item.get("position")
        if not isinstance(position, dict):
            position = item
        coin = str(position.get("coin") or item.get("coin") or "").upper()
        if not coin:
            continue
        size = get_float(position.get("szi") or position.get("sz") or position.get("size"))
        if abs(size) < 1e-12:
            continue
        entry_px = get_float(position.get("entryPx") or position.get("entry_px"))
        position_value = abs(
            get_float(position.get("positionValue") or position.get("posValue") or position.get("value"))
        )
        unrealized_pnl = get_float(position.get("unrealizedPnl") or position.get("unrealized_pnl"))
        raw_leverage = position.get("leverage")
        leverage = 0.0
        margin_mode = ""
        if isinstance(raw_leverage, dict):
            leverage = get_float(raw_leverage.get("value"))
            margin_mode = str(raw_leverage.get("type") or "").lower()
        elif raw_leverage not in (None, ""):
            leverage = get_float(raw_leverage)
        elif account_value > 0:
            leverage = position_value / account_value
        positions[coin] = {
            "coin": coin,
            "size": size,
            "entry_px": entry_px,
            "position_value": position_value,
            "unrealized_pnl": unrealized_pnl,
            "leverage": leverage,
            "margin_mode": margin_mode,
        }
    return positions


def make_fill_id(fill: dict[str, Any]) -> str:
    return "|".join(
        [
            str(fill.get("time", "")),
            str(fill.get("hash", "")),
            str(fill.get("coin", "")),
            str(fill.get("side", fill.get("dir", ""))),
            str(fill.get("px", "")),
            str(fill.get("sz", "")),
        ]
    )


def compare_sign(a: float, b: float) -> bool:
    return (a > 0 and b > 0) or (a < 0 and b < 0)


def direction_cn(size: float) -> str:
    return "多" if size > 0 else "空"


def action_delta_sign(action_name: str) -> int:
    if action_name in {"开仓", "加仓"}:
        return 1
    if action_name in {"减仓", "平仓"}:
        return -1
    return 1


def action_with_icon(action_name: str) -> str:
    mapping = {
        "开仓": "开仓 🟢",
        "加仓": "加仓 📗",
        "减仓": "减仓 📕",
        "平仓": "平仓 ❌",
        "反手": "反手 🔁",
    }
    return mapping.get(action_name, action_name)


def margin_mode_cn(mode: str) -> str:
    normalized = mode.strip().lower()
    if normalized == "isolated":
        return "逐仓"
    if normalized == "cross":
        return "全仓"
    return normalized or "-"


def format_block(label: str, value: str) -> str:
    return f"{label:<8}[{value}]"


def position_event_block(
    address: str,
    action_name: str,
    coin: str,
    direction: str,
    avg_price: float,
    quantity_delta: float,
    value_delta: float,
    current_size: float,
    current_value: float,
    unrealized_pnl: float,
    leverage: float,
    margin_mode: str,
    now_text: str,
) -> str:
    sign = action_delta_sign(action_name)
    quantity_text = format_signed(quantity_delta * sign)
    value_text = format_signed(value_delta * sign)
    lines = [
        "========================",
        format_block("地址:", address),
        format_block("行为:", action_with_icon(action_name)),
        format_block("币种:", coin),
        format_block("方向:", direction),
        format_block("均价:", format_number(avg_price)),
        format_block("数量:", quantity_text),
        format_block("价值:", value_text),
        format_block("现数量:", format_number(current_size)),
        format_block("现价值:", format_number(current_value)),
        format_block("倍数:", f"{leverage:.2f}x"),
        format_block("模式:", margin_mode_cn(margin_mode)),
        format_block("未实现盈利:", format_signed(unrealized_pnl)),
        format_block("时间:", now_text),
        "========================",
    ]
    return "\n".join(lines)


def should_alert_position_change(
    old_size: float,
    new_size: float,
    quantity_delta: float,
    value_delta: float,
    current_value: float,
    settings: dict[str, Any],
) -> bool:
    if value_delta < settings["min_change_value"]:
        return False
    if current_value < settings["min_current_value"] and value_delta < settings["min_change_value"] * 2:
        return False
    if settings["min_change_ratio"] > 0:
        base = max(abs(old_size), abs(new_size), 1e-12)
        if quantity_delta / base < settings["min_change_ratio"]:
            return False
    return True


def diff_positions(
    address: str,
    previous: dict[str, dict[str, float | str]],
    current: dict[str, dict[str, float | str]],
    now_text: str,
    settings: dict[str, Any],
) -> list[str]:
    events: list[str] = []
    previous_keys = set(previous)
    current_keys = set(current)

    for coin in sorted(current_keys - previous_keys):
        item = current[coin]
        events.append(
            position_event_block(
                address=address,
                action_name="开仓",
                coin=coin,
                direction=direction_cn(float(item["size"])),
                avg_price=float(item["entry_px"]),
                quantity_delta=abs(float(item["size"])),
                value_delta=float(item["position_value"]),
                current_size=abs(float(item["size"])),
                current_value=float(item["position_value"]),
                unrealized_pnl=float(item["unrealized_pnl"]),
                leverage=float(item.get("leverage", 0.0) or 0.0),
                margin_mode=str(item.get("margin_mode", "") or ""),
                now_text=now_text,
            )
        )

    for coin in sorted(previous_keys - current_keys):
        item = previous[coin]
        old_abs = abs(float(item["size"]))
        value_delta = float(item.get("position_value", 0.0) or 0.0)
        if not should_alert_position_change(
            old_size=old_abs,
            new_size=0.0,
            quantity_delta=old_abs,
            value_delta=value_delta,
            current_value=0.0,
            settings=settings,
        ):
            continue
        events.append(
            position_event_block(
                address=address,
                action_name="平仓",
                coin=coin,
                direction=direction_cn(float(item["size"])),
                avg_price=float(item.get("entry_px", 0.0) or 0.0),
                quantity_delta=old_abs,
                value_delta=value_delta,
                current_size=0.0,
                current_value=0.0,
                unrealized_pnl=0.0,
                leverage=0.0,
                margin_mode=str(item.get("margin_mode", "") or ""),
                now_text=now_text,
            )
        )

    for coin in sorted(previous_keys & current_keys):
        old = previous[coin]
        new = current[coin]
        old_size = float(old["size"])
        new_size = float(new["size"])
        old_abs = abs(old_size)
        new_abs = abs(new_size)
        if abs(new_size - old_size) < 1e-12:
            continue

        if not compare_sign(old_size, new_size):
            action_name = "反手"
            direction = f"{direction_cn(old_size)}->{direction_cn(new_size)}"
            quantity_delta = old_abs + new_abs
            value_delta = abs(float(new["position_value"]) - float(old.get("position_value", 0.0) or 0.0))
        elif new_abs > old_abs:
            action_name = "加仓"
            direction = direction_cn(new_size)
            quantity_delta = new_abs - old_abs
            value_delta = abs(float(new["position_value"]) - float(old.get("position_value", 0.0) or 0.0))
        else:
            action_name = "减仓"
            direction = direction_cn(new_size)
            quantity_delta = old_abs - new_abs
            value_delta = abs(float(old.get("position_value", 0.0) or 0.0) - float(new["position_value"]))

        if not should_alert_position_change(
            old_size=old_abs,
            new_size=new_abs,
            quantity_delta=quantity_delta,
            value_delta=value_delta,
            current_value=float(new["position_value"]),
            settings=settings,
        ):
            continue

        events.append(
            position_event_block(
                address=address,
                action_name=action_name,
                coin=coin,
                direction=direction,
                avg_price=float(new["entry_px"]),
                quantity_delta=quantity_delta,
                value_delta=value_delta,
                current_size=new_abs,
                current_value=float(new["position_value"]),
                unrealized_pnl=float(new["unrealized_pnl"]),
                leverage=float(new.get("leverage", 0.0) or 0.0),
                margin_mode=str(new.get("margin_mode", "") or ""),
                now_text=now_text,
            )
        )
    return events


def format_fill_direction(fill: dict[str, Any]) -> str:
    direction = str(fill.get("dir") or "").strip()
    if direction:
        return direction
    side = str(fill.get("side") or "").strip().upper()
    if side == "B":
        return "Buy"
    if side == "A":
        return "Sell"
    return side.lower()


def build_fill_lines(fills: list[dict[str, Any]], tzinfo: Any, max_lines: int) -> list[str]:
    lines: list[str] = []
    for fill in fills[: max(max_lines, 0)]:
        coin = str(fill.get("coin", "")).upper()
        direction = format_fill_direction(fill)
        px = get_float(fill.get("px"))
        size = abs(get_float(fill.get("sz")))
        pnl = get_float(fill.get("closedPnl"))
        fee = abs(get_float(fill.get("fee")))
        ts = int(fill.get("time", 0))
        maker_taker = "maker" if fill.get("crossed") is False else "taker"
        lines.append(
            f"FILL {coin} {direction} {format_number(size)} @ {format_number(px)}, "
            f"pnl {format_signed(pnl)}, fee {format_number(fee)}, {maker_taker}, {format_time_ms(ts, tzinfo)}"
        )
    remaining = len(fills) - len(lines)
    if remaining > 0:
        lines.append(f"... more fills: {remaining}")
    return lines


def monitor_address(
    address: str,
    address_state: dict[str, Any],
    settings: dict[str, Any],
    tzinfo: Any,
) -> tuple[list[str], dict[str, Any]]:
    now = datetime.now(tz=UTC)
    now_text = now.astimezone(tzinfo).strftime("%Y-%m-%d %H:%M:%S")
    lookback_start = now - timedelta(minutes=settings["fills_lookback_minutes"])
    lookback_start_ms = int(lookback_start.timestamp() * 1000)

    previous_last_fill_time = int(address_state.get("last_fill_time", 0) or 0)
    start_time_ms = lookback_start_ms
    if previous_last_fill_time > 0:
        start_time_ms = max(
            lookback_start_ms,
            previous_last_fill_time - settings["fill_overlap_seconds"] * 1000,
        )

    fills = fetch_user_fills_by_time(
        address,
        settings["timeout"],
        start_time_ms,
        int(now.timestamp() * 1000),
        settings["pause"],
        settings["max_retries"],
        settings["retry_backoff"],
    )
    clearinghouse = fetch_clearinghouse_state(
        address,
        settings["timeout"],
        settings["dex"],
        settings["max_retries"],
        settings["retry_backoff"],
    )
    positions = extract_positions(clearinghouse)

    initialized = bool(address_state.get("initialized"))
    seen_fill_ids = list(address_state.get("seen_fill_ids", []))
    seen_fill_set = set(str(item) for item in seen_fill_ids)
    previous_positions = address_state.get("positions", {})
    if not isinstance(previous_positions, dict):
        previous_positions = {}

    new_fills: list[dict[str, Any]] = []
    for fill in fills:
        fill_id = make_fill_id(fill)
        ts = int(fill.get("time", 0) or 0)
        if fill_id in seen_fill_set:
            continue
        if initialized:
            new_fills.append(fill)
        seen_fill_ids.append(fill_id)
        seen_fill_set.add(fill_id)
        if ts > previous_last_fill_time:
            previous_last_fill_time = ts

    seen_fill_ids = seen_fill_ids[-MAX_SEEN_FILL_IDS:]

    next_state = {
        "initialized": True,
        "last_fill_time": previous_last_fill_time,
        "seen_fill_ids": seen_fill_ids,
        "positions": positions,
        "updated_at": now.isoformat(),
    }

    if not initialized:
        return [], next_state

    position_blocks = diff_positions(address, previous_positions, positions, now_text, settings)
    fill_lines = build_fill_lines(new_fills, tzinfo, settings["max_fill_lines"])

    if not settings["position_alerts"]:
        position_blocks = []
    if not settings["fill_alerts"]:
        fill_lines = []

    if position_blocks:
        return position_blocks, next_state
    if fill_lines:
        lines = [
            "[HL Monitor]",
            f"地址: {address}",
            f"时间: {now_text}",
            f"新成交: {len(new_fills)}",
        ]
        lines.extend(f"- {line}" for line in fill_lines)
        return ["\n".join(lines)], next_state
    return [], next_state


def maybe_send_heartbeat(state: dict[str, Any], settings: dict[str, Any], address_count: int) -> None:
    heartbeat_hours = settings["heartbeat_hours"]
    if heartbeat_hours <= 0:
        return
    now = datetime.now(tz=UTC)
    raw = state.get("last_heartbeat_at", "")
    if raw:
        try:
            last = datetime.fromisoformat(str(raw))
        except ValueError:
            last = None
    else:
        last = None
    if last is not None and now - last < timedelta(hours=heartbeat_hours):
        return
    text = (
        "[HL Monitor Heartbeat]\n"
        f"状态: 运行中\n"
        f"地址数: {address_count}\n"
        f"轮询间隔: {settings['poll_seconds']}s\n"
        f"时间: {now.astimezone(resolve_timezone(settings['timezone'])).strftime('%Y-%m-%d %H:%M:%S')}"
    )
    notify(text, settings)
    state["last_heartbeat_at"] = now.isoformat()


def run_route_once(route_settings: dict[str, Any], route_state: dict[str, Any]) -> int:
    addresses_path = Path(route_settings["addresses_file"])
    addresses = load_address_book(addresses_path)
    if not addresses:
        print(f"No addresses found in {addresses_path}", file=sys.stderr)
        return 1

    messages: list[str] = []
    tzinfo = resolve_timezone(route_settings["timezone"])
    address_states = route_state.setdefault("addresses", {})

    for index, address in enumerate(addresses):
        try:
            existing_state = address_states.get(address, {})
            if not isinstance(existing_state, dict):
                existing_state = {}
            address_messages, next_state = monitor_address(address, existing_state, route_settings, tzinfo)
            address_states[address] = next_state
            messages.extend(address_messages)
        except Exception as exc:
            error_message = f"[HL Monitor Error] {short_address(address)} fetch failed: {exc}"
            print(error_message, file=sys.stderr)
            if route_settings["notify_errors"]:
                notify(error_message, route_settings)
        if route_settings["pause"] > 0 and index < len(addresses) - 1:
            time.sleep(route_settings["pause"])

    for message in messages:
        notify(message, route_settings)

    maybe_send_heartbeat(route_state, route_settings, len(addresses))
    return 0


def run_once(settings: dict[str, Any], state: dict[str, Any]) -> int:
    addresses_path = Path(settings["addresses_file"])
    addresses = load_address_book(addresses_path)
    if not addresses:
        print(f"No addresses found in {addresses_path}", file=sys.stderr)
        return 1

    messages: list[str] = []
    tzinfo = resolve_timezone(settings["timezone"])
    address_states = state.setdefault("addresses", {})

    for index, address in enumerate(addresses):
        try:
            existing_state = address_states.get(address, {})
            if not isinstance(existing_state, dict):
                existing_state = {}
            address_messages, next_state = monitor_address(address, existing_state, settings, tzinfo)
            address_states[address] = next_state
            messages.extend(address_messages)
        except Exception as exc:
            error_message = f"[HL Monitor Error] {short_address(address)} 拉取失败: {exc}"
            print(error_message, file=sys.stderr)
            if settings["notify_errors"]:
                notify(error_message, settings)
        if settings["pause"] > 0 and index < len(addresses) - 1:
            time.sleep(settings["pause"])

    for message in messages:
        notify(message, settings)

    maybe_send_heartbeat(state, settings, len(addresses))
    return 0


def main() -> int:
    args = parse_args()
    settings = build_settings(args)
    state_path = Path(settings["state_file"])

    try:
        state = load_state(state_path)
    except Exception as exc:
        print(f"Failed to load state file: {exc}", file=sys.stderr)
        return 1

    if settings["notify_startup"]:
        startup_message = (
            "[HL Monitor]\n"
            "状态: 启动完成\n"
            f"地址文件: {settings['addresses_file']}\n"
            f"轮询间隔: {settings['poll_seconds']}s\n"
            f"时区: {settings['timezone']}"
        )
        notify(startup_message, settings)

    if not settings["telegram_bot_token"] and not settings["feishu_webhook"]:
        print("No Telegram or Feishu configured. Alerts will only print locally.", file=sys.stderr)

    while True:
        started = time.time()
        code = run_once(settings, state)
        try:
            save_state(state_path, state)
        except Exception as exc:
            print(f"Failed to save state file: {exc}", file=sys.stderr)
            code = 1
        if settings["once"]:
            return code
        elapsed = time.time() - started
        time.sleep(max(settings["poll_seconds"] - elapsed, 1.0))


def run_once(settings: dict[str, Any], state: dict[str, Any]) -> int:
    routes = settings["address_routes"]
    states_by_route = state.setdefault("routes", {})
    overall_code = 0

    for route in routes:
        route_name = route["name"]
        route_settings = build_route_settings(settings, route)
        route_state = states_by_route.get(route_name, {})
        if not isinstance(route_state, dict):
            route_state = {}
        states_by_route[route_name] = route_state
        code = run_route_once(route_settings, route_state)
        if code != 0:
            overall_code = code

    return overall_code


def main() -> int:
    args = parse_args()
    try:
        settings = build_settings(args)
    except Exception as exc:
        print(f"Failed to build settings: {exc}", file=sys.stderr)
        return 1
    state_path = Path(settings["state_file"])

    try:
        state = load_state(state_path)
    except Exception as exc:
        print(f"Failed to load state file: {exc}", file=sys.stderr)
        return 1

    if settings["notify_startup"]:
        for route in settings["address_routes"]:
            route_settings = build_route_settings(settings, route)
            startup_message = (
                "[HL Monitor]\n"
                "Status: started\n"
                f"Route: {route['name']}\n"
                f"Addresses file: {route['addresses_file']}\n"
                f"Poll seconds: {settings['poll_seconds']}s\n"
                f"Timezone: {settings['timezone']}"
            )
            notify(startup_message, route_settings)

    has_any_channel = any(
        route["telegram_chat_id"] or route["feishu_webhook"] for route in settings["address_routes"]
    )
    if not settings["telegram_bot_token"] and not has_any_channel:
        print("No Telegram or Feishu configured. Alerts will only print locally.", file=sys.stderr)

    while True:
        started = time.time()
        code = run_once(settings, state)
        try:
            save_state(state_path, state)
        except Exception as exc:
            print(f"Failed to save state file: {exc}", file=sys.stderr)
            code = 1
        if settings["once"]:
            return code
        elapsed = time.time() - started
        time.sleep(max(settings["poll_seconds"] - elapsed, 1.0))


if __name__ == "__main__":
    raise SystemExit(main())
