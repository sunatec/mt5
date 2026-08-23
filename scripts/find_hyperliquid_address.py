import requests
import json
from datetime import datetime

# 交易信息
target_time = "2026-04-27 12:47:16"
target_timestamp = int(datetime.strptime(target_time, "%Y-%m-%d %H:%M:%S").timestamp() * 1000)

# 筛选条件
target_coin = "BTC"
target_quantity = 10.0
target_price = 79046.0
target_direction = "SHORT"  # 空头

# Hyperliquid API 端点
api_url = "https://api.hyperliquid.xyz/info"


def search_trades():
    """查询符合条件的交易"""

    payload = {
        "type": "trades",
        "coin": target_coin,
    }

    try:
        response = requests.post(api_url, json=payload, timeout=10)
        print(f"HTTP 状态码: {response.status_code}")
        print(f"响应内容: {response.text[:500]}")

        if response.status_code == 200:
            data = response.json()
            print(f"API 响应: {json.dumps(data, indent=2, ensure_ascii=False)}")
            return data
        print(f"API 返回错误状态码: {response.status_code}")
        return None
    except Exception as exc:
        print(f"API 查询失败: {exc}")
        return None


def filter_trades(trades):
    """筛选符合条件的交易"""
    if not trades:
        return []

    matched = []
    for trade in trades:
        if target_coin not in trade.get("coin", ""):
            continue

        qty = float(trade.get("sz", 0))
        if abs(qty - target_quantity) > 0.5:
            continue

        price = float(trade.get("px", 0))
        if abs(price - target_price) > 100:
            continue

        if trade.get("side") != target_direction:
            continue

        matched.append(trade)

    return matched


if __name__ == "__main__":
    print(f"开始查询 {target_time} 附近的交易...")
    print(
        f"目标条件: {target_coin}, 数量: {target_quantity}, 价格: {target_price}, 方向: {target_direction}\n"
    )

    trades = search_trades()

    if trades:
        matched = filter_trades(trades)

        if matched:
            print(f"\n找到 {len(matched)} 个匹配的交易:\n")
            for trade in matched:
                print(f"地址: {trade.get('user', 'N/A')}")
                print(f"币种: {trade.get('coin')}")
                print(f"数量: {trade.get('sz')}")
                print(f"价格: {trade.get('px')}")
                print(f"方向: {trade.get('side')}")
                print(f"时间: {trade.get('time')}")
                print("-" * 50)
        else:
            print("未找到匹配的交易")
    else:
        print("API 查询失败或无数据")
