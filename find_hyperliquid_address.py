#!/usr/bin/env python3

from pathlib import Path
import runpy


if __name__ == "__main__":
    target = Path(__file__).resolve().parent / "scripts" / "find_hyperliquid_address.py"
    runpy.run_path(str(target), run_name="__main__")
