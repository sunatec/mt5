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


def discover_candidates(
    client: HyperliquidClient,
    settings,
) -> tuple[list[CandidateAddress], list[FailedItem]]:
    seed_addresses = load_seed_addresses(settings.seed_file, settings.address)
    if settings.discover_limit > 0:
        seed_addresses = seed_addresses[: settings.discover_limit]

    discovered: dict[str, CandidateAddress] = {}
    failed: list[FailedItem] = []

    for address in seed_addresses:
        try:
            role = client.user_role(address)
            add_candidate(discovered, address, role, "seed", address)
            if role != "vault":
                continue
            details = client.vault_details(address)
        except Exception as exc:
            failed.append(FailedItem(address=address, stage="seed_expand", error=str(exc)))
            continue

        leader = details.get("leader")
        if isinstance(leader, str):
            try:
                add_candidate(discovered, normalize_address(leader), "user", "vault_leader", address)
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
                            add_candidate(discovered, normalize_address(child), "vault", "related_vault", address)
                        except ValueError:
                            continue

        if settings.pause > 0:
            time.sleep(settings.pause)

    if settings.leaderboard_limit > 0:
        try:
            rows = client.leaderboard()
        except Exception as exc:
            failed.append(FailedItem(address="leaderboard", stage="leaderboard", error=str(exc)))
            rows = []

        leaderboard_added = 0
        for rank, row in enumerate(rows, start=1):
            if leaderboard_added >= settings.leaderboard_limit:
                break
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
            windows = parse_window_map(row.get("windowPerformances"))
            month = windows.get("month", {})
            all_time = windows.get("allTime", {})
            context = f"rank={rank}"
            if month.get("pnl", 0.0) > 0:
                context += "|month_pnl>0"
            if all_time.get("pnl", 0.0) > 0:
                context += "|all_time_pnl>0"
            role = "unknown"
            try:
                role = client.user_role(address)
            except Exception as exc:
                failed.append(FailedItem(address=address, stage="leaderboard_userRole", error=str(exc)))
            add_candidate(discovered, address, role, "leaderboard", context)
            leaderboard_added += 1
            if settings.pause > 0:
                time.sleep(settings.pause)

    results = sorted(discovered.values(), key=lambda item: (item.role, item.address))
    return results, failed
