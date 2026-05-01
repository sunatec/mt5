#!/usr/bin/env python3

from __future__ import annotations

import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from hyperliquid_watchlist_v2.api import HyperliquidClient
from hyperliquid_watchlist_v2.discovery import discover_candidates
from hyperliquid_watchlist_v2.scoring import analyze_candidates
from hyperliquid_watchlist_v2.settings import build_settings, parse_args
from hyperliquid_watchlist_v2.watchlist import print_table, select_watchlist, write_watchlist


def main() -> int:
    settings = build_settings(parse_args())
    client = HyperliquidClient(
        timeout=settings.timeout,
        max_retries=settings.max_retries,
        retry_backoff=settings.retry_backoff,
    )

    try:
        candidates, discover_failed = discover_candidates(client, settings)
    except Exception as exc:
        print(f"Discovery failed: {exc}", file=sys.stderr)
        return 1

    if not candidates:
        print("No candidates discovered.", file=sys.stderr)
        return 1

    analyzed, analyze_failed = analyze_candidates(client, candidates, settings)
    if not analyzed:
        print("No candidates analyzed successfully.", file=sys.stderr)
        return 1

    watchlist = select_watchlist(analyzed, settings)
    shown = analyzed if settings.show_all else watchlist
    print_table(shown, settings)
    write_watchlist(settings.output_file, watchlist, settings)

    print(
        f"\nDiscovered {len(candidates)} candidates, analyzed {len(analyzed)}, "
        f"watchlist {len(watchlist)}, failed {len(discover_failed) + len(analyze_failed)}.",
        file=sys.stderr,
    )
    print(f"output: {settings.output_file}", file=sys.stderr)
    return 0 if watchlist else 1


if __name__ == "__main__":
    raise SystemExit(main())
