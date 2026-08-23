## Why

The current `hyperliquid_attack_filter` pipeline favors generally strong and copyable addresses, but it does not reliably identify traders whose style matches a `200u` small-account, high-upside, high-risk copy trading objective. It needs to shift from broad aggressive scoring toward explicit small-account fit, payoff structure, trend capture, and discipline filtering.

## What Changes

- Replace the current "single blended attack score" selection philosophy with a layered screening flow for small-account explosive watchlists.
- Add hard account-size fit rules so oversized whale-style addresses are excluded instead of merely down-weighted.
- Add trade-structure metrics derived from fills to detect high-payoff, low-frequency, trend-following traders.
- Add discipline and blow-up guardrails to reject addresses that rely on loss-adding, liquidation-like behavior, or uncontrolled loss containment.
- Keep existing candidate discovery and basic execution-fit metrics where still useful, but demote them to supporting filters instead of primary ranking logic.

## Capabilities

### New Capabilities
- `small-account-watchlist-selection`: Select watchlist addresses using layered hard filters and ranking rules aligned to small-account explosive copy trading.
- `trade-structure-analysis`: Reconstruct fill behavior into trade-structure metrics such as payoff profile, cadence, holding profile, and alt-profit concentration.
- `discipline-risk-screening`: Detect and reject undisciplined address behavior such as oversized account mismatch, persistent add-to-loser patterns, and liquidation-like loss behavior.

### Modified Capabilities

None.

## Impact

- Affected code: `hyperliquid_attack_filter/scoring.py`, `hyperliquid_attack_filter/settings.py`, `hyperliquid_attack_filter/build_attack_watchlist.py`, and shared fill-analysis utilities in `hyperliquid_watchlist_v2/`.
- Affected outputs: attack watchlist selection criteria, CSV score fields, and watchlist comments.
- Affected behavior: existing score thresholds and ranking semantics will change materially for attack watchlist generation.
