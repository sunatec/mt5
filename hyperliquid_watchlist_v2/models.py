from __future__ import annotations

from dataclasses import dataclass


@dataclass
class CandidateAddress:
    address: str
    role: str
    source: str
    context: str


@dataclass
class AnalyzeResult:
    address: str
    role: str
    source: str
    source_context: str
    score: float
    verdict: str
    account_value: float
    leverage: float
    current_positions: int
    month_pnl: float
    week_pnl: float
    all_time_pnl: float
    month_drawdown: float
    all_time_drawdown: float
    realized_pnl_lookback: float
    traded_volume_lookback: float
    fee_to_volume: float
    fills: int
    close_trades: int
    win_rate: float
    active_days: int
    median_gap_hours: float
    last_fill_time: str
    notes: str


@dataclass
class FailedItem:
    address: str
    stage: str
    error: str
