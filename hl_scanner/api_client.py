from concurrent.futures import ThreadPoolExecutor, as_completed
from typing import Dict, List, Optional

from hyperliquid.info import Info
from hyperliquid.utils import constants

from config import MAX_WORKERS, API_TIMEOUT


class HyperliquidClient:
    """Hyperliquid REST client backed by the official SDK."""

    def __init__(self, max_workers: int = MAX_WORKERS, timeout: int = API_TIMEOUT):
        self.info = Info(
            base_url=constants.MAINNET_API_URL,
            skip_ws=True,
            timeout=timeout,
        )
        self.max_workers = max_workers

    def get_user_fills(self, address: str) -> List[Dict]:
        try:
            return self.info.user_fills(address)
        except Exception:
            return []

    def get_clearinghouse_state(self, address: str) -> Optional[Dict]:
        try:
            return self.info.user_state(address)
        except Exception:
            return None

    def get_open_orders(self, address: str) -> List[Dict]:
        try:
            return self.info.open_orders(address)
        except Exception:
            return []

    def get_portfolio(self, address: str) -> Optional[Dict]:
        try:
            return self.info.portfolio(address)
        except Exception:
            return None

    def get_historical_orders(self, address: str) -> List[Dict]:
        try:
            return self.info.historical_orders(address)
        except Exception:
            return []

    def score_address(self, address: str) -> Optional[Dict]:
        """Fetch fills + clearinghouse state for one address."""
        try:
            fills = self.get_user_fills(address)
            state = self.get_clearinghouse_state(address)
            return {"address": address, "fills": fills or [], "state": state or {}}
        except Exception:
            return None

    def batch_score(self, addresses: List[str]) -> List[Dict]:
        """Fetch data for many addresses concurrently."""
        results: List[Dict] = []
        with ThreadPoolExecutor(max_workers=self.max_workers) as executor:
            futures = {executor.submit(self.score_address, a): a for a in addresses}
            for future in as_completed(futures):
                result = future.result()
                if result is not None and result.get("fills"):
                    results.append(result)
        return results
