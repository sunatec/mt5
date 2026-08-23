import argparse
import csv
import os
import sys  # noqa: F401
import time
from typing import Dict, List

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from config import DATA_DIR, WATCHLIST_FILE, BATCH_SIZE, BATCH_PAUSE, SCORE_WEIGHTS
from api_client import HyperliquidClient
from address_sources import (
    discover_from_arbiscan,
    import_addresses_from_file,
    scrape_hyperstats_leaderboard,
)
from scorer import compute_scores, compute_stats
from store import load_addresses, save_addresses, save_scores


def cmd_collect(args):
    print("[*] Collecting addresses...")
    addresses: List[str] = []

    if args.hyperstats:
        print("[*] Trying HyperStats...")
        found = scrape_hyperstats_leaderboard(pages=args.pages)
        if found:
            print(f"[+] Got {len(found)} addresses from HyperStats")
            addresses.extend(found)
        else:
            print("[*] HyperStats returned nothing (JS-rendered page)")

    if args.file:
        print(f"[*] Importing from {args.file}...")
        found = import_addresses_from_file(args.file)
        print(f"[+] Got {len(found)} addresses from file")
        addresses.extend(found)

    if not addresses:
        print("[-] No addresses collected. Use --file or the 'run' command.")
        return

    all_addr = save_addresses(addresses)
    print(f"[+] Pool: {len(all_addr)} unique addresses")


def _score_batch(addresses: List[str], top: int, output: str = None) -> List[Dict]:
    total = len(addresses)
    print(f"[*] Scoring {total} addresses (batch={BATCH_SIZE}, workers={HyperliquidClient().max_workers})...")

    client = HyperliquidClient()
    results: List[Dict] = []

    for i in range(0, total, BATCH_SIZE):
        batch = addresses[i : i + BATCH_SIZE]
        bn = i // BATCH_SIZE + 1
        tb = (total + BATCH_SIZE - 1) // BATCH_SIZE
        t0 = time.time()
        print(f"  [{bn}/{tb}] Querying {len(batch)} addresses...", end=" ", flush=True)

        for data in client.batch_score(batch):
            scores = compute_scores(data["fills"], data["state"])
            stats = compute_stats(data["fills"], data["state"])
            results.append(
                {"address": data["address"], "scores": scores, "stats": stats}
            )

        elapsed = time.time() - t0
        print(f"done ({elapsed:.1f}s, {len(results)} scored so far)")

        if i + BATCH_SIZE < total:
            time.sleep(BATCH_PAUSE)

    if not results:
        print("[-] No results — all addresses returned empty trading data.")
        return []

    save_scores(results)
    print(f"\n[+] Scored {len(results)} addresses -> data/scores.json")

    n = min(top, len(results))
    _print_top(results, n)
    _export_csv(results[:n], output)
    return results


def cmd_score(args):
    addresses = load_addresses()

    if args.addresses:
        extra = [a.strip().lower() for a in args.addresses.split(",") if a.strip()]
        addresses = list(set(addresses + extra))

    if not addresses:
        print("[-] No addresses. Use 'run' or 'collect' first, or pass --addresses.")
        return

    if args.limit:
        addresses = addresses[: args.limit]

    _score_batch(addresses, args.top, args.output)


def cmd_run(args):
    print("=" * 60)
    print("  hl_scanner — Auto Pipeline")
    print("=" * 60)

    addresses: List[str] = []

    print("\n[1/3] Discovering addresses...")

    if args.no_arbiscan:
        print("  [*] Arbiscan disabled (--no-arbiscan)")
    elif args.apikey:
        found = discover_from_arbiscan(api_key=args.apikey, limit=args.discover_limit)
        if found:
            addresses.extend(found)
            save_addresses(found)
        else:
            print("  Arbiscan returned no addresses.")
    else:
        print("  [*] No --apikey. Get a free key: https://arbiscan.io/register")
        print("  [*] Then: python hl_scanner/main.py run --apikey YOUR_KEY")
        print("  [*] Or:   python hl_scanner/main.py run --file addresses.txt")

    if args.file:
        found = import_addresses_from_file(args.file)
        print(f"[+] {len(found)} from file")
        addresses.extend(found)

    if args.hyperstats:
        found = scrape_hyperstats_leaderboard(pages=3)
        if found:
            addresses.extend(found)

    if args.addresses:
        extra = [a.strip().lower() for a in args.addresses.split(",") if a.strip()]
        addresses.extend(extra)

    addresses = list(set(addresses))
    print(f"\n[+] Total unique addresses: {len(addresses)}")

    if not addresses:
        print("[-] No addresses found.")
        return

    if args.limit:
        addresses = addresses[: args.limit]

    print(f"\n[2/3] Scoring {len(addresses)} addresses...")
    _score_batch(addresses, args.top, args.output)

    out = args.output or os.path.join(DATA_DIR, WATCHLIST_FILE)
    print(f"\n[3/3] Done. Watchlist -> {out}")


def _print_top(results: List[Dict], n: int):
    SEP = "=" * 95
    print(f"\n{SEP}")
    weights_str = " | ".join(f"{k}={v}" for k, v in SCORE_WEIGHTS.items())
    print(f"  TOP {n} AGGRESSIVE ADDRESSES  (weights: {weights_str})")
    print(f"{SEP}")
    header = (
        f"{'#':<4} {'Address':<44} {'Total':<8} "
        f"{'Lev':<6} {'Taker':<6} {'Freq':<6} {'Dir':<6} {'Hold':<6} {'Size':<6} "
        f"{'Win%':<7} {'PnL':<10} {'Fills':<7} {'AccVal':<10}"
    )
    print(header)
    print("-" * 95)

    for rank, r in enumerate(results[:n], 1):
        s = r["scores"]
        st = r["stats"]
        addr_display = r["address"][:10] + "..." + r["address"][-6:]
        print(
            f"{rank:<4} {addr_display:<44} "
            f"{s['total']:<8.4f} "
            f"{s['leverage']:<6.3f} {s['taker_ratio']:<6.3f} "
            f"{s['frequency']:<6.3f} {s['direction']:<6.3f} "
            f"{s['holding_duration']:<6.3f} {s['position_size']:<6.3f} "
            f"{st['win_rate']:<7.3f} {st['total_pnl']:<10.1f} "
            f"{st['total_fills']:<7} {st['account_value']:<10.1f}"
        )


def _export_csv(results: List[Dict], output_path: str = None):
    if output_path is None:
        output_path = os.path.join(DATA_DIR, WATCHLIST_FILE)
    os.makedirs(os.path.dirname(output_path) or ".", exist_ok=True)

    with open(output_path, "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(
            [
                "address", "total_score", "leverage", "taker_ratio",
                "frequency", "direction", "holding_duration", "position_size",
                "win_rate", "total_pnl", "total_fills", "account_value", "current_leverage",
            ]
        )
        for r in results:
            s = r["scores"]
            st = r["stats"]
            writer.writerow(
                [
                    r["address"], s["total"], s["leverage"], s["taker_ratio"],
                    s["frequency"], s["direction"], s["holding_duration"], s["position_size"],
                    st["win_rate"], st["total_pnl"], st["total_fills"],
                    st["account_value"], st["leverage"],
                ]
            )
    print(f"[+] Watchlist exported to {output_path}")


def cmd_monitor(args):
    print("[*] Monitor not yet implemented. Re-run 'run' or 'score' to refresh.")


def main():
    parser = argparse.ArgumentParser(
        description="hl_scanner — Find aggressive trading addresses on Hyperliquid"
    )
    subs = parser.add_subparsers(dest="command", help="Commands")

    # ---- run ----
    p_run = subs.add_parser("run", help="Auto pipeline: discover -> score -> output")
    p_run.add_argument("--apikey", type=str, help="Arbiscan API key (free: arbiscan.io)")
    p_run.add_argument("--no-arbiscan", action="store_true", help="Skip Arbiscan")
    p_run.add_argument("--discover-limit", type=int, default=500, help="Max addresses to discover")
    p_run.add_argument("--file", type=str, help="Also import from file")
    p_run.add_argument("--hyperstats", action="store_true", help="Also try HyperStats")
    p_run.add_argument("--addresses", type=str, help="Additional addresses (comma-separated)")
    p_run.add_argument("--limit", type=int, help="Max addresses to score")
    p_run.add_argument("--top", type=int, default=20, help="Top N to display")
    p_run.add_argument("--output", type=str, help="CSV output path")

    # ---- collect ----
    p_coll = subs.add_parser("collect", help="Collect addresses from sources")
    p_coll.add_argument("--hyperstats", action="store_true", default=True)
    p_coll.add_argument("--no-hyperstats", action="store_false", dest="hyperstats")
    p_coll.add_argument("--file", type=str)
    p_coll.add_argument("--pages", type=int, default=5)

    # ---- score ----
    p_score = subs.add_parser("score", help="Score collected addresses")
    p_score.add_argument("--addresses", type=str, help="Comma-separated addresses")
    p_score.add_argument("--limit", type=int)
    p_score.add_argument("--top", type=int, default=20)
    p_score.add_argument("--output", type=str)

    # ---- monitor ----
    subs.add_parser("monitor", help="Monitor addresses (placeholder)")

    args = parser.parse_args()

    if args.command == "run":
        cmd_run(args)
    elif args.command == "collect":
        cmd_collect(args)
    elif args.command == "score":
        cmd_score(args)
    elif args.command == "monitor":
        cmd_monitor(args)
    else:
        parser.print_help()


if __name__ == "__main__":
    main()
