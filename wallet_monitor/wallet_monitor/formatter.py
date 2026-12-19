from __future__ import annotations

import html
from datetime import datetime
from typing import Any


CHAIN_LABELS = {
    "ethereum": "Ethereum",
    "binance-smart-chain": "BNB Chain",
    "base": "Base",
    "solana": "Solana",
}

EXPLORER_TX_URLS = {
    "ethereum": "https://etherscan.io/tx/{hash}",
    "binance-smart-chain": "https://bscscan.com/tx/{hash}",
    "base": "https://basescan.org/tx/{hash}",
    "solana": "https://solscan.io/tx/{hash}",
}


def format_transaction_alert(wallet_name: str, transaction: dict[str, Any]) -> str:
    attrs = transaction.get("attributes", {})
    chain_id = get_chain_id(transaction)
    operation_type = attrs.get("operation_type", "unknown")
    tx_hash = attrs.get("hash") or transaction.get("id", "")
    status = attrs.get("status", "unknown")
    mined_at = _format_time(attrs.get("mined_at"))
    dapp = _dapp_name(transaction)
    method = _method_name(attrs)

    lines = [
        f"<b>[{_h(CHAIN_LABELS.get(chain_id, chain_id or 'Unknown'))}] {_h(operation_type.upper())}</b>",
        "",
        f"<b>Wallet:</b> {_h(wallet_name)}",
        f"<b>Status:</b> {_h(status)}",
        f"<b>Time:</b> {_h(mined_at)}",
    ]

    if dapp:
        lines.append(f"<b>Dapp:</b> {_h(dapp)}")
    if method:
        lines.append(f"<b>Method:</b> {_h(method)}")

    transfer_lines = _transfer_lines(attrs.get("transfers") or [])
    if transfer_lines:
        lines.extend(["", "<b>Transfers:</b>"])
        lines.extend(transfer_lines[:8])
        if len(transfer_lines) > 8:
            lines.append(f"... and {len(transfer_lines) - 8} more")

    fee_line = _fee_line(attrs.get("fee"))
    if fee_line:
        lines.extend(["", f"<b>Fee:</b> {fee_line}"])

    explorer_url = tx_url(chain_id, tx_hash)
    if explorer_url:
        lines.extend(["", f'<a href="{_h(explorer_url)}">Open transaction</a>'])
    elif tx_hash:
        lines.extend(["", f"<b>Tx:</b> <code>{_h(tx_hash)}</code>"])

    return "\n".join(lines)


def get_chain_id(transaction: dict[str, Any]) -> str:
    relationship = transaction.get("relationships", {}).get("chain", {}).get("data", {})
    return relationship.get("id", "")


def transaction_sort_key(transaction: dict[str, Any]) -> tuple[str, str]:
    attrs = transaction.get("attributes", {})
    return (attrs.get("mined_at") or "", attrs.get("hash") or transaction.get("id", ""))


def tx_url(chain_id: str, tx_hash: str) -> str:
    if not chain_id or not tx_hash:
        return ""
    template = EXPLORER_TX_URLS.get(chain_id)
    return template.format(hash=tx_hash) if template else ""


def _transfer_lines(transfers: list[dict[str, Any]]) -> list[str]:
    lines = []
    for transfer in transfers:
        direction = transfer.get("direction", "?")
        symbol = _asset_symbol(transfer)
        amount = _quantity(transfer)
        value = transfer.get("value")
        sender = _short(transfer.get("sender", ""))
        recipient = _short(transfer.get("recipient", ""))
        value_text = f" (${value:,.2f})" if isinstance(value, int | float) and value else ""
        lines.append(
            f"- {_h(direction)} {_h(amount)} {_h(symbol)}{_h(value_text)} "
            f"{_h(sender)} -> {_h(recipient)}"
        )
    return lines


def _fee_line(fee: dict[str, Any] | None) -> str:
    if not fee:
        return ""
    return f"{_h(_quantity(fee))} {_h(_asset_symbol(fee))}"


def _asset_symbol(item: dict[str, Any]) -> str:
    fungible = item.get("fungible_info") or {}
    nft = item.get("nft_info") or {}
    if fungible.get("symbol"):
        return fungible["symbol"]
    if fungible.get("name"):
        return fungible["name"]
    if nft.get("name"):
        return nft["name"]
    if nft.get("token_id"):
        return f"NFT #{nft['token_id']}"
    return "asset"


def _quantity(item: dict[str, Any]) -> str:
    quantity = item.get("quantity") or {}
    numeric = quantity.get("numeric")
    if numeric is not None:
        return str(numeric)
    value = quantity.get("float")
    if value is not None:
        return f"{value:g}"
    return "?"


def _dapp_name(transaction: dict[str, Any]) -> str:
    relationships = transaction.get("relationships", {})
    dapp = relationships.get("dapp", {}).get("data", {})
    attrs = transaction.get("attributes", {})
    metadata = attrs.get("application_metadata") or {}
    return metadata.get("name") or dapp.get("id") or ""


def _method_name(attrs: dict[str, Any]) -> str:
    metadata = attrs.get("application_metadata") or {}
    method = metadata.get("method") or {}
    return method.get("name") or ""


def _format_time(value: str | None) -> str:
    if not value:
        return "unknown"
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return value
    return parsed.strftime("%Y-%m-%d %H:%M:%S %Z").strip()


def _short(value: str) -> str:
    if not value:
        return "?"
    if len(value) <= 14:
        return value
    return f"{value[:6]}...{value[-4:]}"


def _h(value: object) -> str:
    return html.escape(str(value), quote=True)

