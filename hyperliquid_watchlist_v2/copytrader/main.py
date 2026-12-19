#!/usr/bin/env python3

from __future__ import annotations

import sys
import time
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent.parent))

from hyperliquid_watchlist_v2.copytrader.runtime import (
    account_snapshot,
    build_fixed_decisions,
    build_proportional_decisions,
    detect_signals,
    execute_decision,
    import_sdk,
    maybe_filter_decisions,
    now_iso,
    render_actions,
    render_decisions,
    sleep_seconds,
    snapshot_to_state,
    state_to_snapshot,
    target_allowed,
)
from hyperliquid_watchlist_v2.copytrader.settings import build_settings, parse_args
from hyperliquid_watchlist_v2.copytrader.utils import load_state, load_targets, save_state, send_telegram


def run_once(settings: dict[str, object]) -> int:
    print(
        f"[HL CopyTrader] run_once start network={settings['network']} "
        f"mode={settings['execution_mode']} dry_run={settings['dry_run']}",
        flush=True,
    )
    info, exchange, _ = import_sdk(settings)
    state = load_state(str(settings["state_file"]))
    targets = load_targets(str(settings["targets_file"]))
    if not targets:
        print("No target addresses found.", file=sys.stderr)
        return 1
    print(f"[HL CopyTrader] loaded {len(targets)} target(s)", flush=True)

    previous_targets = dict(state.get("targets", {}))
    current_snapshots = []
    all_signals = []

    for index, address in enumerate(targets, start=1):
        print(f"[HL CopyTrader] fetching target {index}/{len(targets)} {address}", flush=True)
        snapshot = account_snapshot(info, address)
        current_snapshots.append(snapshot)
        previous_raw = previous_targets.get(address)
        previous = state_to_snapshot(address, previous_raw) if isinstance(previous_raw, dict) else None
        if target_allowed(snapshot, settings):
            all_signals.extend(detect_signals(previous, snapshot, settings))
        previous_targets[address] = snapshot_to_state(snapshot)

    print(
        f"[HL CopyTrader] fetching follower {settings['follower_account_address']}",
        flush=True,
    )
    follower = account_snapshot(info, str(settings["follower_account_address"]))
    allowed_targets = [item for item in current_snapshots if target_allowed(item, settings)]

    if str(settings["execution_mode"]) == "fixed_notional":
        decisions = build_fixed_decisions(follower, all_signals, settings)
    else:
        decisions = build_proportional_decisions(follower, allowed_targets, settings)
    decisions = maybe_filter_decisions(decisions, settings)

    if decisions:
        text = render_decisions(decisions)
        print(text)
        try:
            send_telegram(text, settings)
        except Exception as exc:
            print(f"Telegram notify failed: {exc}", file=sys.stderr)
    else:
        print("[HL CopyTrader]\nNo copy-trade decisions.", flush=True)

    actions: list[str] = []
    if not bool(settings["dry_run"]):
        refreshed_follower = follower
        for decision in decisions:
            step_actions = execute_decision(exchange, refreshed_follower, decision, settings)
            actions.extend(step_actions)
            if step_actions:
                refreshed_follower = account_snapshot(info, str(settings["follower_account_address"]))
    else:
        for decision in decisions:
            actions.append(
                f"{decision.coin}: {decision.reason} {decision.current_notional:.2f} -> {decision.desired_notional:.2f}"
            )

    if decisions:
        action_text = render_actions(actions, bool(settings["dry_run"]))
        print(action_text)
        try:
            send_telegram(action_text, settings)
        except Exception as exc:
            print(f"Telegram notify failed: {exc}", file=sys.stderr)

    state["targets"] = previous_targets
    state["updated_at"] = now_iso()
    save_state(str(settings["state_file"]), state)
    print("[HL CopyTrader] run_once complete", flush=True)
    return 0


def main() -> int:
    settings = build_settings(parse_args())
    while True:
        code = run_once(settings)
        if settings["once"]:
            return code
        time.sleep(sleep_seconds(settings))


if __name__ == "__main__":
    raise SystemExit(main())
