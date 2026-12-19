from __future__ import annotations

from dataclasses import dataclass, field


@dataclass
class Position:
    coin: str
    size: float
    entry_px: float
    position_value: float
    unrealized_pnl: float
    leverage: float
    margin_mode: str


@dataclass
class AccountSnapshot:
    address: str
    account_value: float
    positions: dict[str, Position] = field(default_factory=dict)
    role: str = "unknown"


@dataclass
class SignalEvent:
    target: str
    coin: str
    action: str
    old_size: float
    new_size: float
    old_value: float
    new_value: float
    old_leverage: float
    new_leverage: float


@dataclass
class OrderDecision:
    coin: str
    action: str
    desired_notional: float
    current_notional: float
    delta_notional: float
    reason: str
    target_leverage: float = 0.0
