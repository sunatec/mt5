from __future__ import annotations

import json
import sqlite3
from pathlib import Path
from typing import Any


class Storage:
    def __init__(self, path: Path) -> None:
        self.path = path

    def init(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self._connect() as conn:
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS events (
                    wallet_address TEXT NOT NULL,
                    event_id TEXT NOT NULL,
                    tx_hash TEXT,
                    chain_id TEXT,
                    operation_type TEXT,
                    mined_at TEXT,
                    payload_json TEXT NOT NULL,
                    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
                    PRIMARY KEY (wallet_address, event_id)
                )
                """
            )
            conn.execute(
                """
                CREATE INDEX IF NOT EXISTS idx_events_wallet_created
                ON events (wallet_address, created_at)
                """
            )

    def is_first_run(self, wallet_address: str) -> bool:
        with self._connect() as conn:
            row = conn.execute(
                "SELECT 1 FROM events WHERE wallet_address = ? LIMIT 1",
                (wallet_address,),
            ).fetchone()
        return row is None

    def event_exists(self, wallet_address: str, event_id: str) -> bool:
        with self._connect() as conn:
            row = conn.execute(
                "SELECT 1 FROM events WHERE wallet_address = ? AND event_id = ? LIMIT 1",
                (wallet_address, event_id),
            ).fetchone()
        return row is not None

    def record_event(self, wallet_address: str, event_id: str, transaction: dict[str, Any]) -> None:
        attrs = transaction.get("attributes", {})
        relationships = transaction.get("relationships", {})
        chain_id = relationships.get("chain", {}).get("data", {}).get("id")
        with self._connect() as conn:
            conn.execute(
                """
                INSERT OR IGNORE INTO events (
                    wallet_address, event_id, tx_hash, chain_id, operation_type, mined_at, payload_json
                )
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    wallet_address,
                    event_id,
                    attrs.get("hash"),
                    chain_id,
                    attrs.get("operation_type"),
                    attrs.get("mined_at"),
                    json.dumps(transaction, ensure_ascii=True, separators=(",", ":")),
                ),
            )

    def _connect(self) -> sqlite3.Connection:
        return sqlite3.connect(self.path)

