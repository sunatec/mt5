from __future__ import annotations

import argparse
import sys
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from .config import AppConfig, WalletConfig, load_config
from .formatter import format_transaction_alert, get_chain_id, transaction_sort_key
from .storage import Storage
from .telegram import TelegramError, TelegramNotifier
from .zerion import ZerionClient, ZerionError


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    config = load_config(args.config)
    client = ZerionClient(config.zerion)

    if args.list_chains:
        return _list_chains(client)

    storage = Storage(config.monitor.database_path)
    storage.init()
    notifier = TelegramNotifier(config.telegram)

    if args.loop:
        while True:
            _run_once(config, client, storage, notifier, dry_run=args.dry_run)
            time.sleep(config.monitor.poll_interval_seconds)

    _run_once(config, client, storage, notifier, dry_run=args.dry_run)
    return 0


def _run_once(
    config: AppConfig,
    client: ZerionClient,
    storage: Storage,
    notifier: TelegramNotifier,
    dry_run: bool,
) -> None:
    for wallet in config.monitor.wallets:
        first_run = storage.is_first_run(wallet.address)
        try:
            transactions = client.wallet_transactions(
                address=wallet.address,
                chain_ids=wallet.chain_ids,
                operation_types=_included_operation_types(config.monitor.excluded_operation_types),
                currency=config.zerion.currency,
                page_size=config.zerion.page_size,
                min_mined_at=_first_run_min_mined_at(config, first_run),
            )
        except ZerionError as exc:
            print(f"[zerion] {wallet.name}: {exc}", file=sys.stderr)
            continue

        skip_alerts = first_run and config.monitor.skip_existing_on_first_run
        for transaction in sorted(transactions, key=transaction_sort_key):
            _handle_transaction(config, storage, notifier, wallet, transaction, dry_run, skip_alerts)


def _handle_transaction(
    config: AppConfig,
    storage: Storage,
    notifier: TelegramNotifier,
    wallet: WalletConfig,
    transaction: dict[str, Any],
    dry_run: bool,
    skip_alerts: bool,
) -> None:
    attrs = transaction.get("attributes", {})
    operation_type = attrs.get("operation_type", "")
    if operation_type in config.monitor.excluded_operation_types:
        return

    chain_id = get_chain_id(transaction)
    if wallet.chain_ids and chain_id not in wallet.chain_ids:
        return

    event_id = transaction.get("id") or f"{chain_id}:{attrs.get('hash')}"
    if not event_id or storage.event_exists(wallet.address, event_id):
        return

    if skip_alerts:
        storage.record_event(wallet.address, event_id, transaction)
        return

    message = format_transaction_alert(wallet.name, transaction)
    if dry_run:
        print(message)
        print("-" * 80)
    else:
        try:
            notifier.send_message(message)
        except TelegramError as exc:
            print(f"[telegram] {wallet.name}: {exc}", file=sys.stderr)
            return

    storage.record_event(wallet.address, event_id, transaction)


def _first_run_min_mined_at(config: AppConfig, first_run: bool) -> int | None:
    if not first_run:
        return None
    lookback = config.monitor.lookback_minutes_on_first_run
    if lookback <= 0:
        return None
    return int((datetime.now(UTC) - timedelta(minutes=lookback)).timestamp() * 1000)


def _included_operation_types(excluded: frozenset[str]) -> tuple[str, ...]:
    all_types = (
        "approve",
        "bid",
        "burn",
        "claim",
        "delegate",
        "deploy",
        "deposit",
        "execute",
        "mint",
        "receive",
        "revoke",
        "revoke_delegation",
        "send",
        "trade",
        "withdraw",
    )
    return tuple(item for item in all_types if item not in excluded)


def _list_chains(client: ZerionClient) -> int:
    try:
        chains = client.list_chains()
    except ZerionError as exc:
        print(f"[zerion] {exc}", file=sys.stderr)
        return 1

    for chain in chains:
        attrs = chain.get("attributes", {})
        print(f"{chain.get('id')}\t{attrs.get('name', '')}")
    return 0


def _parse_args(argv: list[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Monitor wallet activity via Zerion.")
    parser.add_argument("--config", default=str(Path.cwd() / "config.json"), help="Path to config JSON.")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--once", action="store_true", help="Run one polling pass. This is the default.")
    mode.add_argument("--loop", action="store_true", help="Poll forever.")
    parser.add_argument("--dry-run", action="store_true", help="Print alerts instead of sending Telegram.")
    parser.add_argument("--list-chains", action="store_true", help="Print Zerion chain IDs and exit.")
    return parser.parse_args(argv)
