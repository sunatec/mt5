from __future__ import annotations

import json
import sys
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

UTC = timezone.utc


def _eprint(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


def read_json_cache(path: Path) -> Any | None:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        _eprint(f"[cache] warning: failed to read {path}: {exc}")
        return None


def write_json_cache(path: Path, data: Any) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    except Exception as exc:
        _eprint(f"[cache] warning: failed to write {path}: {exc}")


def is_cache_valid(cache_data: dict[str, Any], ttl_hours: float) -> bool:
    ts = cache_data.get("timestamp")
    if not ts:
        return False
    try:
        written = datetime.fromisoformat(ts)
        age_hours = (datetime.now(tz=UTC) - written).total_seconds() / 3600
        return age_hours <= ttl_hours
    except Exception:
        return False


# ---------------------------------------------------------------------------
# Discovery cache
# ---------------------------------------------------------------------------

def load_discovery_cache(cache_dir: str, ttl_hours: float) -> list[dict[str, Any]] | None:
    path = Path(cache_dir) / "discovery_cache.json"
    if not path.exists():
        return None
    data = read_json_cache(path)
    if data is None:
        return None
    if not is_cache_valid(data, ttl_hours):
        _eprint("[cache] discovery cache expired, will re-run discovery")
        return None
    candidates = data.get("candidates")
    if not isinstance(candidates, list):
        return None
    _eprint(f"[cache] discovery cache hit: {len(candidates)} candidates loaded")
    return candidates


def save_discovery_cache(cache_dir: str, candidates: list[Any]) -> None:
    path = Path(cache_dir) / "discovery_cache.json"
    rows = []
    for c in candidates:
        rows.append(asdict(c) if hasattr(c, "__dataclass_fields__") else dict(c))
    write_json_cache(path, {
        "timestamp": datetime.now(tz=UTC).isoformat(),
        "candidates": rows,
    })
    _eprint(f"[cache] discovery cache saved: {len(rows)} candidates → {path}")


# ---------------------------------------------------------------------------
# Analysis cache
# ---------------------------------------------------------------------------

def load_analysis_cache(cache_dir: str, ttl_hours: float) -> dict[str, dict[str, Any]]:
    path = Path(cache_dir) / "analysis_cache.json"
    if not path.exists():
        return {}
    data = read_json_cache(path)
    if not isinstance(data, dict):
        return {}
    now = datetime.now(tz=UTC)
    valid: dict[str, dict[str, Any]] = {}
    expired = 0
    for address, entry in data.items():
        if not isinstance(entry, dict):
            continue
        ts = entry.get("cache_timestamp")
        if not ts:
            continue
        try:
            written = datetime.fromisoformat(ts)
            age_hours = (now - written).total_seconds() / 3600
            if age_hours <= ttl_hours:
                valid[address] = entry
            else:
                expired += 1
        except Exception:
            continue
    if valid:
        _eprint(f"[cache] analysis cache hit: {len(valid)} addresses loaded ({expired} expired)")
    return valid


def save_analysis_entry(cache_dir: str, result: Any) -> None:
    path = Path(cache_dir) / "analysis_cache.json"
    data = {}
    if path.exists():
        existing = read_json_cache(path)
        if isinstance(existing, dict):
            data = existing
    entry = asdict(result) if hasattr(result, "__dataclass_fields__") else dict(result)
    entry["cache_timestamp"] = datetime.now(tz=UTC).isoformat()
    data[result.address] = entry
    write_json_cache(path, data)
