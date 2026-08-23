from __future__ import annotations

import time
from collections import defaultdict
from datetime import datetime, timezone
from typing import Any

from .models import AccountSnapshot, OrderDecision, Position, SignalEvent
from .utils import format_number, format_signed, get_float, signed_notional


UTC = timezone.utc


def import_sdk(settings: dict[str, Any]) -> tuple[Any, Any, Any]:
    try:
        from eth_account import Account
        from hyperliquid.exchange import Exchange
        from hyperliquid.info import Info
        from hyperliquid.utils import constants
    except ImportError as exc:
        raise RuntimeError(
            "Missing Hyperliquid SDK dependencies. Install requirements.txt inside the VPS virtualenv."
        ) from exc

    base_url = constants.MAINNET_API_URL if settings["network"] == "mainnet" else constants.TESTNET_API_URL
    wallet = Account.from_key(settings["follower_secret_key"])
    info = Info(base_url, skip_ws=True)
    exchange = Exchange(wallet, base_url=base_url, account_address=settings["follower_account_address"])
    return info, exchange, constants


def account_snapshot(info: Any, address: str) -> AccountSnapshot:
    raw_role = info.user_role(address)
    if isinstance(raw_role, dict):
        role = str(raw_role.get("role", "unknown")).lower()
    else:
        role = str(raw_role).lower()
    state = info.user_state(address)
    margin = state.get("marginSummary", {})
    account_value = get_float(margin.get("accountValue"))
    positions: dict[str, Position] = {}
    for item in state.get("assetPositions", []) or []:
        if not isinstance(item, dict):
            continue
        position = item.get("position")
        if not isinstance(position, dict):
            position = item
        coin = str(position.get("coin") or "").upper()
        if not coin:
            continue
        size = get_float(position.get("szi") or position.get("sz") or position.get("size"))
        if abs(size) < 1e-12:
            continue
        raw_leverage = position.get("leverage")
        leverage = 0.0
        margin_mode = ""
        if isinstance(raw_leverage, dict):
            leverage = get_float(raw_leverage.get("value"))
            margin_mode = str(raw_leverage.get("type") or "").lower()
        elif raw_leverage not in (None, ""):
            leverage = get_float(raw_leverage)
        positions[coin] = Position(
            coin=coin,
            size=size,
            entry_px=get_float(position.get("entryPx")),
            position_value=abs(get_float(position.get("positionValue"))),
            unrealized_pnl=get_float(position.get("unrealizedPnl")),
            leverage=leverage,
            margin_mode=margin_mode,
        )
    return AccountSnapshot(address=address, account_value=account_value, positions=positions, role=role)


def snapshot_to_state(snapshot: AccountSnapshot) -> dict[str, Any]:
    return {
        "account_value": snapshot.account_value,
        "role": snapshot.role,
        "positions": {
            coin: {
                "size": item.size,
                "entry_px": item.entry_px,
                "position_value": item.position_value,
                "unrealized_pnl": item.unrealized_pnl,
                "leverage": item.leverage,
                "margin_mode": item.margin_mode,
            }
            for coin, item in snapshot.positions.items()
        },
    }


def state_to_snapshot(address: str, data: dict[str, Any]) -> AccountSnapshot:
    positions: dict[str, Position] = {}
    for coin, item in dict(data.get("positions", {})).items():
        positions[coin] = Position(
            coin=coin,
            size=get_float(item.get("size")),
            entry_px=get_float(item.get("entry_px")),
            position_value=get_float(item.get("position_value")),
            unrealized_pnl=get_float(item.get("unrealized_pnl")),
            leverage=get_float(item.get("leverage")),
            margin_mode=str(item.get("margin_mode", "")),
        )
    return AccountSnapshot(
        address=address,
        account_value=get_float(data.get("account_value")),
        positions=positions,
        role=str(data.get("role", "unknown")),
    )


def target_allowed(snapshot: AccountSnapshot, settings: dict[str, Any]) -> bool:
    if snapshot.role == "vault" and settings["ignore_vaults"]:
        return False
    if snapshot.role == "subaccount" and settings["ignore_subaccounts"]:
        return False
    return True


def detect_signals(
    previous: AccountSnapshot | None,
    current: AccountSnapshot,
    settings: dict[str, Any],
) -> list[SignalEvent]:
    if previous is None:
        return []
    events: list[SignalEvent] = []
    coins = set(previous.positions) | set(current.positions)
    for coin in sorted(coins):
        old = previous.positions.get(coin)
        new = current.positions.get(coin)
        old_size = old.size if old else 0.0
        new_size = new.size if new else 0.0
        old_value = old.position_value if old else 0.0
        new_value = new.position_value if new else 0.0
        old_leverage = old.leverage if old else 0.0
        new_leverage = new.leverage if new else 0.0
        value_change = abs(new_value - old_value)
        if abs(new_size - old_size) < 1e-12:
            continue
        if value_change < settings["min_target_position_change_usd"]:
            continue
        if old is None and new is not None:
            action = "open"
        elif old is not None and new is None:
            action = "close"
        elif old_size * new_size < 0:
            action = "flip"
        elif abs(new_size) > abs(old_size):
            action = "increase"
        else:
            action = "decrease"
        events.append(
            SignalEvent(
                target=current.address,
                coin=coin,
                action=action,
                old_size=old_size,
                new_size=new_size,
                old_value=old_value,
                new_value=new_value,
                old_leverage=old_leverage,
                new_leverage=new_leverage,
            )
        )
    return events


def current_signed_notional(snapshot: AccountSnapshot, coin: str) -> float:
    position = snapshot.positions.get(coin)
    if position is None:
        return 0.0
    return signed_notional(position.size, position.position_value)


def coin_allowed(coin: str, settings: dict[str, Any]) -> bool:
    if settings["allowed_coins"] and coin not in settings["allowed_coins"]:
        return False
    if coin in settings["excluded_coins"]:
        return False
    return True


def normalized_target_leverage(value: float) -> float:
    return value if value > 0 else 1.0


def effective_follow_leverage(target_leverage: float, settings: dict[str, Any]) -> float:
    return max(normalized_target_leverage(target_leverage), float(settings["min_follow_leverage"]))


def signed_fixed_notional(margin_usd: float, leverage: float, size: float) -> float:
    notional = margin_usd * normalized_target_leverage(leverage)
    return notional if size > 0 else -notional


def scale_current_notional(current: float, old_value: float, new_value: float, new_size: float) -> float:
    if abs(current) < 1e-12 or old_value <= 0:
        return 0.0
    scaled = abs(current) * (new_value / old_value)
    return scaled if new_size > 0 else -scaled


def build_fixed_decisions(
    follower: AccountSnapshot,
    signals: list[SignalEvent],
    settings: dict[str, Any],
) -> list[OrderDecision]:
    desired_map: dict[str, float] = {}
    leverage_map: dict[str, float] = {}
    for event in signals:
        if not coin_allowed(event.coin, settings):
            continue
        current = desired_map.get(event.coin, current_signed_notional(follower, event.coin))
        if event.action in {"open", "increase", "flip"}:
            target_leverage = effective_follow_leverage(event.new_leverage, settings)
        else:
            target_leverage = effective_follow_leverage(event.old_leverage, settings)
        leverage_map[event.coin] = target_leverage
        if event.action == "open":
            desired = signed_fixed_notional(
                settings["fixed_notional_usd"],
                target_leverage,
                event.new_size,
            )
        elif event.action == "increase":
            desired = scale_current_notional(
                current,
                event.old_value,
                event.new_value,
                event.new_size,
            )
            if abs(desired) < 1e-12:
                desired = signed_fixed_notional(
                    settings["fixed_notional_usd"],
                    target_leverage,
                    event.new_size,
                )
        elif event.action == "flip":
            desired = signed_fixed_notional(
                settings["fixed_notional_usd"],
                target_leverage,
                event.new_size,
            )
        elif event.action == "decrease":
            desired = scale_current_notional(
                current,
                event.old_value,
                event.new_value,
                event.new_size,
            )
        else:
            desired = 0.0
        desired_map[event.coin] = desired

    decisions: list[OrderDecision] = []
    for coin, desired in sorted(desired_map.items()):
        current = current_signed_notional(follower, coin)
        desired = clamp_notional(desired, settings)
        decisions.append(
            OrderDecision(
                coin=coin,
                action="adjust",
                desired_notional=desired,
                current_notional=current,
                delta_notional=desired - current,
                reason="fixed_margin_x_target_leverage",
                target_leverage=leverage_map.get(coin, 1.0),
            )
        )
    return decisions


def build_proportional_decisions(
    follower: AccountSnapshot,
    targets: list[AccountSnapshot],
    settings: dict[str, Any],
) -> list[OrderDecision]:
    desired: dict[str, float] = defaultdict(float)
    follower_equity = max(follower.account_value, 0.0)
    for target in targets:
        if target.account_value <= 0:
            continue
        for coin, position in target.positions.items():
            if not coin_allowed(coin, settings):
                continue
            ratio = signed_notional(position.size, position.position_value) / target.account_value
            desired[coin] += ratio * follower_equity * settings["copy_ratio"]

    decisions: list[OrderDecision] = []
    for coin, wanted in sorted(desired.items()):
        current = current_signed_notional(follower, coin)
        wanted = clamp_notional(wanted, settings)
        decisions.append(
            OrderDecision(
                coin=coin,
                action="sync",
                desired_notional=wanted,
                current_notional=current,
                delta_notional=wanted - current,
                reason="proportional_target_sync",
                target_leverage=0.0,
            )
        )
    for coin in sorted(set(follower.positions) - set(desired)):
        current = current_signed_notional(follower, coin)
        if abs(current) < 1e-12:
            continue
        if not coin_allowed(coin, settings):
            continue
        decisions.append(
            OrderDecision(
                coin=coin,
                action="flatten",
                desired_notional=0.0,
                current_notional=current,
                delta_notional=-current,
                reason="target_has_no_position",
                target_leverage=0.0,
            )
        )
    return decisions


def clamp_notional(value: float, settings: dict[str, Any]) -> float:
    capped = max(-settings["max_notional_usd"], min(settings["max_notional_usd"], value))
    return capped


def maybe_filter_decisions(decisions: list[OrderDecision], settings: dict[str, Any]) -> list[OrderDecision]:
    total = sum(abs(item.desired_notional) for item in decisions)
    if total > settings["max_total_exposure_usd"] and total > 0:
        scale = settings["max_total_exposure_usd"] / total
        for item in decisions:
            item.desired_notional *= scale
            item.delta_notional = item.desired_notional - item.current_notional
            item.reason += "|scaled_total_exposure"
    return [
        item
        for item in decisions
        if abs(item.delta_notional) >= settings["min_notional_usd"]
    ]


def round_size(exchange: Any, coin: str, size: float) -> float:
    asset = exchange.info.name_to_asset(coin)
    decimals = exchange.info.asset_to_sz_decimals[asset]
    return round(size, decimals)


def execute_decision(
    exchange: Any,
    follower: AccountSnapshot,
    decision: OrderDecision,
    settings: dict[str, Any],
) -> list[str]:
    mids = exchange.info.all_mids()
    mid = get_float(mids[decision.coin])
    if mid <= 0:
        raise RuntimeError(f"No valid mid price for {decision.coin}")

    current_position = follower.positions.get(decision.coin)
    current_size = current_position.size if current_position else 0.0
    desired = decision.desired_notional
    current = decision.current_notional
    slippage = settings["slippage_bps"] / 10_000
    actions: list[str] = []

    if abs(desired) < 1e-12 and abs(current) > 1e-12:
        close_sz = round_size(exchange, decision.coin, abs(current) / mid)
        if close_sz > 0:
            exchange.market_close(decision.coin, sz=close_sz, slippage=slippage)
            actions.append(f"close {decision.coin} {format_number(close_sz)}")
        return actions

    if abs(current) > 1e-12 and current * desired < 0:
        close_sz = round_size(exchange, decision.coin, abs(current) / mid)
        if close_sz > 0:
            exchange.market_close(decision.coin, sz=close_sz, slippage=slippage)
            actions.append(f"close {decision.coin} {format_number(close_sz)} before flip")
        current = 0.0
        current_size = 0.0

    if abs(desired) < abs(current) and current * desired >= 0:
        reduce_notional = abs(current) - abs(desired)
        close_sz = round_size(exchange, decision.coin, reduce_notional / mid)
        if close_sz > 0:
            exchange.market_close(decision.coin, sz=close_sz, slippage=slippage)
            actions.append(f"reduce {decision.coin} {format_number(close_sz)}")
        return actions

    delta = desired - current
    open_sz = round_size(exchange, decision.coin, abs(delta) / mid)
    if open_sz > 0:
        exchange.market_open(decision.coin, is_buy=delta > 0, sz=open_sz, slippage=slippage)
        side = "buy" if delta > 0 else "sell"
        actions.append(f"{side} {decision.coin} {format_number(open_sz)}")
    return actions


def render_decisions(decisions: list[OrderDecision]) -> str:
    if not decisions:
        return "No copy-trade decisions."
    lines = ["[HL CopyTrader]"]
    for item in decisions:
        leverage_text = f" lev x{format_number(item.target_leverage)}" if item.target_leverage > 0 else ""
        lines.append(
            f"{item.coin} {item.reason}{leverage_text}: current {format_signed(item.current_notional)} -> "
            f"target {format_signed(item.desired_notional)} delta {format_signed(item.delta_notional)}"
        )
    return "\n".join(lines)


def render_actions(actions: list[str], dry_run: bool) -> str:
    prefix = "[HL CopyTrader DryRun]" if dry_run else "[HL CopyTrader Orders]"
    if not actions:
        return f"{prefix}\nNo orders placed."
    return prefix + "\n" + "\n".join(f"- {item}" for item in actions)


def now_iso() -> str:
    return datetime.now(tz=UTC).isoformat()


def sleep_seconds(settings: dict[str, Any]) -> float:
    debounce = max(settings["debounce_ms"], 0) / 1000
    return max(settings["poll_seconds"], debounce)
