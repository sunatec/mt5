from __future__ import annotations

import time
from typing import Any

from .api import HyperliquidClient, get_float, load_seed_addresses, normalize_address
from .models import CandidateAddress, FailedItem


def add_candidate(
    store: dict[str, CandidateAddress],
    address: str,
    role: str,
    source: str,
    context: str,
) -> None:
    current = store.get(address)
    if current is None:
        store[address] = CandidateAddress(
            address=address,
            role=role,
            source=source,
            context=context,
        )
        return
    source_parts = {item.strip() for item in current.source.split(",") if item.strip()}
    source_parts.add(source)
    current.source = ", ".join(sorted(source_parts))
    context_parts = {item.strip() for item in current.context.split(",") if item.strip()}
    if context:
        context_parts.add(context)
    current.context = ", ".join(sorted(context_parts))
    if current.role in {"unknown", "missing"} and role not in {"unknown", "missing"}:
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


def first_present(raw: dict[str, Any], *keys: str) -> Any:
    for key in keys:
        if key in raw and raw[key] not in (None, ""):
            return raw[key]
    return None


def extract_row_role(row: dict[str, Any]) -> str:
    value = first_present(
        row,
        "userRole",
        "role",
    )
    if isinstance(value, str) and value.strip():
        return value.strip().lower()
    return "unknown"


def extract_vault_address(row: dict[str, Any]) -> str:
    value = first_present(
        row,
        "vaultAddress",
        "address",
        "ethAddress",
    )
    if not isinstance(value, str):
        raise ValueError(f"Missing vault address in row: {row!r}")
    return normalize_address(value)


def extract_vault_tvl(row: dict[str, Any]) -> float:
    return get_float(
        first_present(
            row,
            "tvl",
            "vaultEquity",
            "currentTvl",
            "totalEquity",
            "accountValue",
        )
    )


def extract_vault_drawdown(row: dict[str, Any]) -> float:
    direct = first_present(row, "maxDrawdown", "drawdown", "max_drawdown")
    if direct not in (None, ""):
        return get_float(direct)
    portfolio = row.get("portfolio")
    if isinstance(portfolio, dict):
        month = portfolio.get("month")
        if isinstance(month, dict):
            return get_float(first_present(month, "drawdown", "maxDrawdown"))
    return 0.0


def extract_vault_positions(row: dict[str, Any]) -> int:
    value = first_present(
        row,
        "openPositions",
        "openPositionCount",
        "currentPositions",
        "positions",
    )
    if value in (None, ""):
        return 0
    return int(get_float(value))


def extract_vault_attack_value(row: dict[str, Any]) -> float:
    direct = first_present(row, "apy", "apr", "return30d", "thirtyDayReturn", "monthReturn")
    if direct not in (None, ""):
        return get_float(direct)
    windows = parse_window_map(row.get("windowPerformances"))
    month = windows.get("month", {})
    return get_float(first_present(month, "roi", "pnl"))


def discover_candidates(
    client: HyperliquidClient,
    settings,
) -> tuple[list[CandidateAddress], list[FailedItem]]:
    discovered: dict[str, CandidateAddress] = {}
    failed: list[FailedItem] = []
    progress = getattr(settings, "progress", None)
    seed_addresses: list[str] = []
    if getattr(settings, "seed_file", None):
        seed_addresses = load_seed_addresses(settings.seed_file, settings.address)
        if settings.discover_limit > 0:
            seed_addresses = seed_addresses[: settings.discover_limit]
    elif getattr(settings, "address", None):
        seen: set[str] = set()
        for value in settings.address:
            address = normalize_address(value)
            if address not in seen:
                seed_addresses.append(address)
                seen.add(address)

    if callable(progress):
        progress(f"Loaded {len(seed_addresses)} manual seed addresses.")

    for index, address in enumerate(seed_addresses, start=1):
        if callable(progress):
            progress(f"[discovery] manual seed {index}/{len(seed_addresses)} {address}")
        try:
            role = client.user_role(address)
            add_candidate(discovered, address, role, "manual_seed", address)
        except Exception as exc:
            failed.append(FailedItem(address=address, stage="manual_seed_userRole", error=str(exc)))
            continue
        if settings.pause > 0:
            time.sleep(settings.pause)

    try:
        if callable(progress):
            progress("[discovery] loading leaderboard rows")
        rows = client.leaderboard()
    except Exception as exc:
        failed.append(FailedItem(address="leaderboard", stage="leaderboard", error=str(exc)))
        rows = []

    accepted = 0
    for rank, row in enumerate(rows, start=1):
        if settings.leaderboard_limit > 0 and accepted >= settings.leaderboard_limit:
            break
        if callable(progress) and rank == 1:
            progress(
                f"[discovery] scanning leaderboard rows (accepted {accepted}/{settings.leaderboard_limit})"
            )
        elif callable(progress) and rank % 20 == 0:
            progress(
                f"[discovery] scanned {rank} leaderboard rows, accepted {accepted} candidates"
            )
        address_raw = row.get("ethAddress")
        if not isinstance(address_raw, str):
            continue
        try:
            address = normalize_address(address_raw)
        except ValueError:
            continue
        account_value = get_float(row.get("accountValue"))
        if account_value < settings.min_account_value:
            continue
        if getattr(settings, "max_account_value", 0) > 0 and account_value > settings.max_account_value:
            continue
        windows = parse_window_map(row.get("windowPerformances"))
        month = windows.get("month", {})
        week = windows.get("week", {})
        all_time = windows.get("allTime", {})
        role = extract_row_role(row)
        if role == "unknown":
            try:
                role = client.user_role(address)
            except Exception as exc:
                failed.append(FailedItem(address=address, stage="leaderboard_userRole", error=str(exc)))
        context = f"rank={rank}|acct={account_value:.2f}"
        if month:
            context += f"|month_pnl={month.get('pnl', 0.0):.4f}|month_roi={month.get('roi', 0.0):.4f}"
        if week:
            context += f"|week_pnl={week.get('pnl', 0.0):.4f}|week_roi={week.get('roi', 0.0):.4f}"
        if all_time:
            context += f"|all_time_pnl={all_time.get('pnl', 0.0):.4f}"
        add_candidate(discovered, address, role, "leaderboard", context)
        accepted += 1
        if callable(progress):
            progress(
                f"[discovery] accepted candidate {accepted}/{settings.leaderboard_limit}: {address} role={role}"
            )
        if settings.pause > 0:
            time.sleep(settings.pause)

    vault_candidates = [item for item in discovered.values() if item.role == "vault"]
    if callable(progress):
        progress(f"[discovery] expanding {len(vault_candidates)} vault candidates")
    for index, item in enumerate(vault_candidates, start=1):
        if callable(progress):
            progress(f"[discovery] vault expand {index}/{len(vault_candidates)} {item.address}")
        try:
            details = client.vault_details(item.address)
        except Exception as exc:
            failed.append(FailedItem(address=item.address, stage="vault_expand", error=str(exc)))
            continue

        leader = details.get("leader")
        if isinstance(leader, str):
            try:
                add_candidate(discovered, normalize_address(leader), "user", "vault_leader", item.address)
            except ValueError:
                pass

        if settings.include_related_vaults:
            relationship = details.get("relationship")
            if isinstance(relationship, dict):
                data = relationship.get("data")
                if isinstance(data, dict) and isinstance(data.get("childAddresses"), list):
                    for child in data["childAddresses"]:
                        if not isinstance(child, str):
                            continue
                        try:
                            add_candidate(discovered, normalize_address(child), "vault", "related_vault", item.address)
                        except ValueError:
                            continue

        if settings.pause > 0:
            time.sleep(settings.pause)

    results = sorted(discovered.values(), key=lambda item: (item.role, item.address))
    if callable(progress):
        progress(f"Discovery finished with {len(results)} unique candidates.")
    return results, failed
