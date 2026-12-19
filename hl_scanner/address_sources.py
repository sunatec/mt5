import json
import re
from collections import Counter
from typing import List, Optional, Set

import requests

from config import (
    HYPERSTATS_BASE_URL,
    ARBISCAN_API_URL,
    ARBISCAN_API_KEY,
    USDC_ARBITRUM,
    HL_BRIDGE_ADDRESS,
    ARBISCAN_MAX_ADDRESSES,
)

ETH_ADDRESS_PATTERN = re.compile(r"0x[a-fA-F0-9]{40}")

HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        "AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/120.0.0.0 Safari/537.36"
    )
}

# Known CEX / DEX contract addresses on Arbitrum — filtered out during auto-detection
_KNOWN_NON_BRIDGE = {
    "0x1b02da8cb0d097eb8e3f2e7a01e5b0a4c4c0b8dc".lower(),  # example
}


def _arbiscan_get(params: dict) -> Optional[dict]:
    """Call Arbiscan API, return parsed JSON or None on failure."""
    try:
        resp = requests.get(ARBISCAN_API_URL, params=params, timeout=20)
        data = resp.json()
        if data.get("status") != "1":
            msg = data.get("message", "unknown error")
            if "rate limit" in msg.lower():
                print(f"  [warn] Arbiscan rate-limited: {msg}")
            return None
        return data
    except Exception as e:
        print(f"  [error] Arbiscan request failed: {e}")
        return None


def _detect_bridge_address() -> Optional[str]:
    """Auto-detect Hyperliquid bridge by scanning USDC transfer patterns.

    Heuristic: find a contract address that receives USDC from many
    unique senders AND appears in withdrawal patterns (sends to many
    unique receivers).  The HL bridge is a hub for both directions.
    """
    if not ARBISCAN_API_KEY:
        return None

    print("  [*] Scanning recent USDC transfers to locate HL bridge...")

    data = _arbiscan_get(
        {
            "module": "account",
            "action": "tokentx",
            "contractaddress": USDC_ARBITRUM,
            "page": 1,
            "offset": 2000,
            "sort": "desc",
            "apikey": ARBISCAN_API_KEY,
        }
    )
    if not data:
        return None

    transfers = data.get("result", [])
    if not transfers:
        return None

    # Count unique senders per recipient
    to_senders: dict = {}
    for tx in transfers:
        to_addr = tx["to"].lower()
        from_addr = tx["from"].lower()
        if to_addr not in to_senders:
            to_senders[to_addr] = set()
        to_senders[to_addr].add(from_addr)

    # Sort by unique sender count descending
    ranked = sorted(to_senders.items(), key=lambda x: len(x[1]), reverse=True)

    # Top candidates: high unique-sender count, reasonable transfer count
    for addr, senders in ranked[:15]:
        if addr in _KNOWN_NON_BRIDGE:
            continue
        n_senders = len(senders)
        if n_senders < 20:
            continue
        print(f"  [+] Auto-detected HL bridge: {addr} ({n_senders} unique depositors)")
        return addr

    return None


def _get_bridge_address() -> Optional[str]:
    """Return the HL bridge address, trying config then auto-detection."""
    if HL_BRIDGE_ADDRESS:
        return HL_BRIDGE_ADDRESS.lower()
    return _detect_bridge_address()


def discover_from_arbiscan(api_key: str = "", limit: int = None) -> List[str]:
    """Discover Hyperliquid trader addresses via Arbiscan.

    1. Locate the HL bridge address (configured or auto-detected)
    2. Query all USDC deposits to that bridge
    3. Extract unique sender (= depositor = HL user) addresses
    """
    key = api_key or ARBISCAN_API_KEY
    if not key:
        print("  [warn] No Arbiscan API key. Set ARBISCAN_API_KEY env var or pass --apikey.")
        print("  [tip]  Free key at https://arbiscan.io/register (30 seconds)")
        return []

    if limit is None:
        limit = ARBISCAN_MAX_ADDRESSES

    bridge = _get_bridge_address()
    if not bridge:
        print("  [error] Could not determine HL bridge address.")
        print("  [tip]  Set HL_BRIDGE_ADDRESS in config.py, or set env var HL_BRIDGE_ADDRESS.")
        print("  [tip]  Find it: open https://app.hyperliquid.xyz → Deposit → copy address.")
        return []

    print(f"  [*] Querying depositors for bridge {bridge[:10]}...{bridge[-6:]}")

    senders: Set[str] = set()
    page = 1

    while len(senders) < limit:
        data = _arbiscan_get(
            {
                "module": "account",
                "action": "tokentx",
                "address": bridge,
                "contractaddress": USDC_ARBITRUM,
                "page": page,
                "offset": 1000,
                "sort": "desc",
                "apikey": key,
            }
        )
        if not data:
            break

        txs = data.get("result", [])
        if not txs:
            break

        for tx in txs:
            recipient = tx["to"].lower()
            if recipient == bridge:
                senders.add(tx["from"].lower())

        print(f"  page {page}: +{len(txs)} txs  (unique depositors: {len(senders)})")
        page += 1

        if len(txs) < 1000:
            break

    addresses = list(senders)
    print(f"  [+] Total unique depositors found: {len(addresses)}")
    return addresses


def scrape_hyperstats_leaderboard(url: str = None, pages: int = 5) -> List[str]:
    """Scrape addresses from HyperStats (JS-rendered — rarely works)."""
    if url is None:
        base = HYPERSTATS_BASE_URL.rstrip("/")
    else:
        base = url.rstrip("/")

    addresses: Set[str] = set()

    # Try API endpoints first
    api_candidates = [
        f"{base}/api/leaderboard",
        f"{base}/api/traders",
        f"{base}/api/leaderboard?limit=200&days=30",
        "https://api.hyperstats.xyz/api/leaderboard",
        "https://api.hyperstats.xyz/api/traders",
    ]
    for api_url in api_candidates:
        try:
            resp = requests.get(api_url, headers=HEADERS, timeout=15)
            if resp.status_code == 200 and resp.text.strip().startswith(("[", "{")):
                data = json.loads(resp.text)
                found = set(ETH_ADDRESS_PATTERN.findall(json.dumps(data)))
                if found:
                    addresses.update(a.lower() for a in found)
                    print(f"  [api] {api_url}: +{len(found)} addresses")
        except Exception:
            continue

    if addresses:
        return list(addresses)

    return list(addresses)


def import_addresses_from_file(filepath: str) -> List[str]:
    """Import addresses from a file. One per line, CSV, or free text."""
    addresses: Set[str] = set()
    with open(filepath, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            for addr in ETH_ADDRESS_PATTERN.findall(line):
                addresses.add(addr.lower())
    return list(addresses)
