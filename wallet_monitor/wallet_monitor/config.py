from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any


DEFAULT_EXCLUDED_OPERATION_TYPES = {"approve", "revoke", "revoke_delegation"}


@dataclass(frozen=True)
class ZerionConfig:
    api_key: str
    api_password: str
    base_url: str
    currency: str
    page_size: int


@dataclass(frozen=True)
class TelegramConfig:
    bot_token: str
    chat_id: str
    parse_mode: str
    disable_web_page_preview: bool


@dataclass(frozen=True)
class WalletConfig:
    name: str
    address: str
    chain_ids: tuple[str, ...]


@dataclass(frozen=True)
class MonitorConfig:
    poll_interval_seconds: int
    lookback_minutes_on_first_run: int
    database_path: Path
    skip_existing_on_first_run: bool
    excluded_operation_types: frozenset[str]
    chain_ids: tuple[str, ...]
    wallets: tuple[WalletConfig, ...]


@dataclass(frozen=True)
class AppConfig:
    zerion: ZerionConfig
    telegram: TelegramConfig
    monitor: MonitorConfig
    root_dir: Path


def load_config(path: str | Path) -> AppConfig:
    config_path = Path(path).expanduser().resolve()
    raw = json.loads(config_path.read_text(encoding="utf-8"))
    root_dir = config_path.parent

    zerion_raw = raw.get("zerion", {})
    telegram_raw = raw.get("telegram", {})
    monitor_raw = raw.get("monitor", {})

    zerion = ZerionConfig(
        api_key=_secret(zerion_raw, "api_key", "api_key_env"),
        api_password=_secret(zerion_raw, "api_password", "api_password_env", default=""),
        base_url=zerion_raw.get("base_url", "https://api.zerion.io/v1").rstrip("/"),
        currency=zerion_raw.get("currency", "usd"),
        page_size=int(zerion_raw.get("page_size", 20)),
    )

    telegram = TelegramConfig(
        bot_token=_secret(telegram_raw, "bot_token", "bot_token_env"),
        chat_id=_secret(telegram_raw, "chat_id", "chat_id_env"),
        parse_mode=telegram_raw.get("parse_mode", "HTML"),
        disable_web_page_preview=bool(telegram_raw.get("disable_web_page_preview", True)),
    )

    default_chain_ids = tuple(monitor_raw.get("chain_ids", ()))
    wallets = tuple(
        WalletConfig(
            name=item.get("name") or item["address"],
            address=item["address"],
            chain_ids=tuple(item.get("chain_ids") or default_chain_ids),
        )
        for item in monitor_raw.get("wallets", [])
        if item.get("enabled", True)
    )
    if not wallets:
        raise ValueError("monitor.wallets must contain at least one wallet")

    database_path = Path(monitor_raw.get("database_path", "wallet_monitor.sqlite3"))
    if not database_path.is_absolute():
        database_path = root_dir / database_path

    monitor = MonitorConfig(
        poll_interval_seconds=int(monitor_raw.get("poll_interval_seconds", 60)),
        lookback_minutes_on_first_run=int(monitor_raw.get("lookback_minutes_on_first_run", 1440)),
        database_path=database_path,
        skip_existing_on_first_run=bool(monitor_raw.get("skip_existing_on_first_run", True)),
        excluded_operation_types=frozenset(
            monitor_raw.get("excluded_operation_types", DEFAULT_EXCLUDED_OPERATION_TYPES)
        ),
        chain_ids=default_chain_ids,
        wallets=wallets,
    )

    if zerion.page_size < 1 or zerion.page_size > 100:
        raise ValueError("zerion.page_size must be between 1 and 100")
    if monitor.poll_interval_seconds < 10:
        raise ValueError("monitor.poll_interval_seconds must be at least 10")

    return AppConfig(zerion=zerion, telegram=telegram, monitor=monitor, root_dir=root_dir)


def _secret(raw: dict[str, Any], value_key: str, env_key: str, default: str | None = None) -> str:
    value = raw.get(value_key)
    if value:
        return str(value)

    env_name = raw.get(env_key)
    if env_name:
        env_value = os.getenv(str(env_name))
        if env_value:
            return env_value

    if default is not None:
        return default

    raise ValueError(f"Missing secret: set {value_key} or {env_key}")
