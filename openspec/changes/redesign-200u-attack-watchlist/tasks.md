## 1. Settings And Data Shape

- [x] 1.1 Add small-account screening settings for account-value upper bound, target cadence, payoff thresholds, and discipline thresholds.
- [x] 1.2 Extend attack analysis result models and CSV/watchlist output fields to carry new trade-structure and discipline metrics.

## 2. Trade-Structure Analysis

- [x] 2.1 Extract or add reusable fill-reconstruction helpers that preserve position-aware trade events for attack filtering.
- [x] 2.2 Implement trade-structure metrics for payoff profile, trades-per-day, hold asymmetry, and alt-profit concentration.
- [x] 2.3 Add confidence handling for truncated or weak fill histories so downstream filters can fail conservatively.

## 3. Discipline And Selection Logic

- [x] 3.1 Implement discipline-risk metrics for add-to-loser behavior, loss containment, and liquidation-like proxies.
- [x] 3.2 Replace blended attack/copyability-led selection with layered hard filters for universe fit, execution fit, explosive edge, and discipline guardrails.
- [x] 3.3 Update reject reason reporting so each excluded address shows the exact layer and metric that failed.

## 4. Verification

- [x] 4.1 Run the attack watchlist builder against the example config and inspect the resulting CSV/watchlist fields for the new metrics.
- [ ] 4.2 Compare selected addresses against the previous behavior to verify that oversized, HFT-like, and low-discipline addresses are excluded more reliably.
