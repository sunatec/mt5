import json
import os
from typing import List, Dict

from config import DATA_DIR, ADDRESSES_FILE, SCORES_FILE


def ensure_data_dir():
    os.makedirs(DATA_DIR, exist_ok=True)


def load_addresses() -> List[str]:
    ensure_data_dir()
    filepath = os.path.join(DATA_DIR, ADDRESSES_FILE)
    if not os.path.exists(filepath):
        return []
    with open(filepath, "r") as f:
        data = json.load(f)
    return data.get("addresses", [])


def save_addresses(addresses: List[str]) -> List[str]:
    ensure_data_dir()
    filepath = os.path.join(DATA_DIR, ADDRESSES_FILE)
    existing = set(load_addresses())
    merged = list(existing | set(addresses))
    with open(filepath, "w") as f:
        json.dump({"addresses": merged, "count": len(merged)}, f, indent=2)
    return merged


def save_scores(results: List[Dict]) -> List[Dict]:
    ensure_data_dir()
    filepath = os.path.join(DATA_DIR, SCORES_FILE)
    results.sort(
        key=lambda x: x.get("scores", {}).get("total", 0), reverse=True
    )
    with open(filepath, "w") as f:
        json.dump(results, f, indent=2)
    return results
