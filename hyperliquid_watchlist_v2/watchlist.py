from __future__ import annotations

from datetime import datetime
from pathlib import Path

from .api import UTC
from .models import AnalyzeResult


def keep_reasons(item: AnalyzeResult, settings) -> list[str]:
    reasons: list[str] = []
    if item.score < settings.min_score:
        reasons.append(f"score<{settings.min_score:g}")
    if item.account_value < settings.min_account_value:
        reasons.append(f"account_value<{settings.min_account_value:g}")
    if item.month_pnl <= 0:
        reasons.append("month_pnl<=0")
    if item.all_time_pnl <= 0:
        reasons.append("all_time_pnl<=0")
    if item.month_drawdown > settings.max_drawdown:
        reasons.append(f"month_drawdown>{settings.max_drawdown:.2f}")
    if item.leverage > settings.max_leverage:
        reasons.append(f"leverage>{settings.max_leverage:g}")
    if settings.max_positions > 0 and item.current_positions > settings.max_positions:
        reasons.append(f"positions>{settings.max_positions}")
    if item.fills < settings.min_fills:
        reasons.append(f"fills<{settings.min_fills}")
    if item.active_days < settings.min_active_days:
        reasons.append(f"active_days<{settings.min_active_days}")
    if item.win_rate < settings.min_win_rate:
        reasons.append(f"win_rate<{settings.min_win_rate:.2f}")
    if settings.max_fee_to_volume > 0 and item.fee_to_volume > settings.max_fee_to_volume:
        reasons.append(f"fee_to_volume>{settings.max_fee_to_volume:.4f}")
    if item.role == "vault" and not settings.include_vaults:
        reasons.append("vault_excluded")
    if item.role == "subaccount" and not settings.include_subaccounts:
        reasons.append("subaccount_excluded")
    if item.role not in {"user", "vault", "subaccount"}:
        reasons.append(f"role={item.role}")
    return reasons


def select_watchlist(results: list[AnalyzeResult], settings) -> list[AnalyzeResult]:
    kept = [item for item in results if not keep_reasons(item, settings)]
    kept.sort(
        key=lambda item: (
            item.score,
            item.active_days,
            item.account_value,
            item.traded_volume_lookback,
        ),
        reverse=True,
    )
    return kept[: max(settings.max_watchlist, 0)]


def write_watchlist(path: str, rows: list[AnalyzeResult], settings) -> None:
    file_path = Path(path)
    file_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        f"# Hyperliquid watchlist generated on {datetime.now(tz=UTC).date().isoformat()}",
        "# Discovery sources: seed vaults, vault leaders, related vaults, leaderboard.",
        f"# days={settings.days} min_account_value={settings.min_account_value:g} max_drawdown={settings.max_drawdown:.2f} max_leverage={settings.max_leverage:g}",
        f"# max_positions={settings.max_positions} min_score={settings.min_score:g} min_fills={settings.min_fills} min_active_days={settings.min_active_days}",
        f"# min_win_rate={settings.min_win_rate:.2f} max_fee_to_volume={settings.max_fee_to_volume:.4f} max_watchlist={settings.max_watchlist}",
    ]
    for item in rows:
        lines.append(
            "# "
            f"role={item.role} score={item.score:.1f} acct={item.account_value:.2f} "
            f"30d_pnl={item.month_pnl:.2f} 30d_dd={item.month_drawdown:.4f} lev={item.leverage:.2f} "
            f"fills={item.fills} active_days={item.active_days} win_rate={item.win_rate:.4f} "
            f"source={item.source} context={item.source_context or '-'}"
        )
        lines.append(item.address)
    file_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def print_table(rows: list[AnalyzeResult], settings) -> None:
    if not rows:
        print("No addresses matched the current watchlist filters.")
        return
    headers = ["score", "role", "addr", "acct", "30d_pnl", "30d_dd", "lev", "win", "days", "source"]
    body: list[list[str]] = []
    for item in rows:
        body.append(
            [
                f"{item.score:.1f}",
                item.role,
                f"{item.address[:8]}...{item.address[-6:]}",
                f"{item.account_value:.0f}",
                f"{item.month_pnl:.0f}",
                f"{item.month_drawdown * 100:.1f}%",
                f"{item.leverage:.2f}",
                f"{item.win_rate * 100:.1f}%",
                str(item.active_days),
                item.source if len(item.source) <= 18 else item.source[:15] + "...",
            ]
        )
    widths = [len(header) for header in headers]
    for row in body:
        for idx, cell in enumerate(row):
            widths[idx] = max(widths[idx], len(cell))
    print("  ".join(header.ljust(widths[idx]) for idx, header in enumerate(headers)))
    print("  ".join("-" * width for width in widths))
    for row in body:
        print("  ".join(cell.ljust(widths[idx]) for idx, cell in enumerate(row)))
