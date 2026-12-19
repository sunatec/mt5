#!/usr/bin/env python3

from __future__ import annotations

import argparse
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from hyperliquid_watchlist_v2.api import HyperliquidClient
from hyperliquid_watchlist_v2.discovery import discover_candidates
from hyperliquid_watchlist_v2.models import CandidateAddress

from hyperliquid_attack_filter.cache import (
    load_analysis_cache,
    load_discovery_cache,
    save_analysis_entry,
    save_discovery_cache,
)
from hyperliquid_attack_filter.scoring import (
    AttackAnalyzeResult,
    analyze_candidates,
    print_table,
    select_watchlist,
    write_csv,
    write_watchlist,
)
from hyperliquid_attack_filter.settings import build_settings, parse_args


def eprint(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


def summarize_failures(items, limit: int = 8) -> None:
    if not items:
        return
    eprint(f"Failures: {len(items)}")
    for item in items[:limit]:
        eprint(f"  - stage={item.stage} address={item.address} error={item.error}")
    if len(items) > limit:
        eprint(f"  ... {len(items) - limit} more failures omitted")


def write_account_range_candidates(path: str, candidates) -> None:
    output_path = Path(path)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    lines: list[str] = []
    seen: set[str] = set()
    for item in candidates:
        if item.address in seen:
            continue
        seen.add(item.address)
        lines.append(item.address)
    output_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    settings = build_settings(parse_args())
    eprint("Starting aggressive watchlist build...")
    eprint(
        "Config: "
        f"seed_file={settings.seed_file or '-'} days={settings.days} "
        f"discover_limit={settings.discover_limit} vault_limit={settings.vault_limit} "
        f"leaderboard_limit={settings.leaderboard_limit}"
        + (" [no-cache]" if settings.no_cache else f" [cache_ttl={settings.cache_ttl}h]")
    )
    client = HyperliquidClient(
        timeout=settings.timeout,
        max_retries=settings.max_retries,
        retry_backoff=settings.retry_backoff,
    )

    # --- Discovery phase ---
    candidates = None
    discover_failed = []
    if not settings.no_cache:
        cached_rows = load_discovery_cache(settings.cache_dir, settings.cache_ttl)
        if cached_rows is not None:
            candidates = [CandidateAddress(**row) for row in cached_rows]
            eprint(f"Discovery skipped (cache hit): {len(candidates)} candidates loaded.")

    if candidates is None:
        try:
            eprint("Discovery phase: loading manual seeds and leaderboard candidates...")
            candidates, discover_failed = discover_candidates(client, settings)
        except Exception as exc:
            eprint(f"Discovery failed: {exc}")
            return 1
        if not settings.no_cache and candidates:
            save_discovery_cache(settings.cache_dir, candidates)

    if not candidates:
        eprint("No candidates discovered.")
        summarize_failures(discover_failed)
        eprint(
            "Likely causes: leaderboard/API/network failure, invalid manual seeds, or all candidates filtered out during discovery."
        )
        return 1

    if settings.account_range_only:
        write_account_range_candidates(settings.account_range_output_file, candidates)
        eprint(f"account-range candidates: {settings.account_range_output_file}")
        eprint(f"Discovered {len(candidates)} candidates, skipped analysis due to --account-range-only.")
        if discover_failed:
            summarize_failures(discover_failed)
        return 0

    eprint(f"Discovery complete: {len(candidates)} candidates, {len(discover_failed)} failures.")

    # --- Analysis phase ---
    analysis_cache: dict = {}
    if not settings.no_cache:
        analysis_cache = load_analysis_cache(settings.cache_dir, settings.cache_ttl)

    def on_result(result: AttackAnalyzeResult) -> None:
        if not settings.no_cache:
            save_analysis_entry(settings.cache_dir, result)

    eprint("Analysis phase: fetching portfolio, fills, and scoring candidates...")
    analyzed, analyze_failed = analyze_candidates(client, candidates, settings, cached=analysis_cache, on_result=on_result)
    if not analyzed:
        eprint("No candidates analyzed successfully.")
        summarize_failures(analyze_failed)
        return 1

    watchlist = select_watchlist(analyzed, settings)
    shown = analyzed if settings.show_all else watchlist
    print_table(shown)
    write_watchlist(settings.output_file, watchlist, settings)
    write_csv(settings.csv_file, analyzed)

    eprint(
        f"\nDiscovered {len(candidates)} candidates, analyzed {len(analyzed)}, "
        f"watchlist {len(watchlist)}, failed {len(discover_failed) + len(analyze_failed)}.",
    )
    if discover_failed or analyze_failed:
        summarize_failures(discover_failed + analyze_failed)
    eprint(f"watchlist: {settings.output_file}")
    eprint(f"csv: {settings.csv_file}")
    return 0 if watchlist else 1


if __name__ == "__main__":
    raise SystemExit(main())
