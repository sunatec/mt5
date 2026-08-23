import os

# ---- HyperStats ----
HYPERSTATS_BASE_URL = "https://hyperstats.info"

# ---- Scoring ----
SCORE_WEIGHTS = {
    "leverage": 0.25,
    "taker_ratio": 0.20,
    "frequency": 0.20,
    "direction": 0.15,
    "position_size": 0.10,
    "holding_duration": 0.10,
}

# ---- Batch processing ----
BATCH_SIZE = 50
BATCH_PAUSE = 1.0
MAX_WORKERS = 15       # concurrent threads for HL API queries
API_TIMEOUT = 30       # seconds per HL API call

# ---- Storage ----
_BASE_DIR = os.path.dirname(os.path.abspath(__file__))
DATA_DIR = os.path.join(_BASE_DIR, "data")
ADDRESSES_FILE = "addresses.json"
SCORES_FILE = "scores.json"
WATCHLIST_FILE = "watchlist.csv"

# ---- Arbiscan ----
ARBISCAN_API_KEY = os.environ.get("ARBISCAN_API_KEY", "")
ARBISCAN_API_URL = "https://api.arbiscan.io/api"
USDC_ARBITRUM = "0xaf88d065e77c8cc2239327c5edb3a432268e5831"
HL_BRIDGE_ADDRESS = os.environ.get("HL_BRIDGE_ADDRESS", "")
ARBISCAN_MAX_ADDRESSES = 500
