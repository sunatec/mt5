## Context

The existing attack watchlist pipeline already fetches candidate addresses, account snapshots, and recent fills, then computes a blended score from profitability, copyability, cadence, and risk proxies. That approach is workable for a generic aggressive watchlist, but it still over-values larger accounts, recent aggregate performance, and generic copyability. For a `200u` deployment goal, the screening flow must instead prioritize style fit: small-to-mid account size, low-frequency executable entries, high payoff asymmetry, alt-driven upside, and visible loss discipline.

The current codebase already contains useful primitives:

- `discover_candidates()` for candidate sourcing.
- `summarize_fills()` for cadence, fee, hold-time, and add-on proxies.
- `export_history.py` fill reconstruction logic for position-aware action inference.

The redesign should preserve those primitives where they help, but recompose them into a layered decision pipeline rather than a single blended score.

## Goals / Non-Goals

**Goals:**

- Reframe watchlist selection around small-account explosive-copy objectives instead of generic aggressive profitability.
- Introduce explicit account-size eligibility and eliminate oversized trader style mismatch.
- Derive richer fill-based trade-structure metrics, including payoff profile, trade cadence, hold profile, and profit concentration by coin category.
- Add hard discipline guardrails that reject addresses with uncontrolled downside behavior.
- Preserve enough of the current pipeline shape that implementation can evolve the existing scripts instead of replacing the project.

**Non-Goals:**

- Replacing candidate discovery with a full-chain scanner in this change.
- Building execution-side copy trading logic or order management changes.
- Perfect liquidation classification if the upstream API does not expose direct liquidation history.
- Rebuilding every watchlist pipeline in `hyperliquid_watchlist_v2`; this change is scoped to the attack filter and shared analysis helpers it depends on.

## Decisions

### 1. Replace blended primary scoring with layered screening

The final selection flow will move to four layers:

1. universe fit
2. execution fit
3. explosive edge
4. discipline guardrails

Rationale:

- Some failure modes must be one-way exclusions, not weak penalties.
- A whale-style address, HFT-style address, or obvious add-to-loser address should not survive because other metrics are strong.

Alternative considered:

- Retune `attack_score` and `copyability_score` weights.
- Rejected because weighting cannot enforce non-compensable failures.

### 2. Keep candidate discovery intact in the first implementation pass

The project will continue to use manual seeds, leaderboard rows, vault leaders, and related vaults as the initial candidate pool.

Rationale:

- Discovery is not the primary blocker today; selection logic is.
- Reusing current discovery keeps implementation bounded and lets the new screening layer prove value before expanding scope.

Alternative considered:

- Redesign discovery at the same time to focus on small accounts only.
- Rejected for the first pass because it broadens scope and delays the main screening redesign.

### 3. Promote fill reconstruction into a first-class analysis step

Trade-structure metrics will be derived from reconstructed fill sequences rather than only from aggregate portfolio windows.

Rationale:

- The target behavior depends on payoff asymmetry, holding asymmetry, cadence, and coin-specific profit concentration.
- Those properties cannot be inferred reliably from account-level pnl and drawdown alone.

Alternative considered:

- Add a few more summary ratios to `summarize_fills()`.
- Rejected because simple aggregates lose the trade-level structure needed for this strategy.

### 4. Treat account size as a fit gate, not a score bonus

Account value will be evaluated against a target range with a hard upper bound for the explosive watchlist.

Rationale:

- For small-account copy trading, larger accounts often imply different execution tolerance, heat tolerance, and trade construction.
- The prior positive score contribution for larger account value conflicts with the intended user profile.

Alternative considered:

- Convert account size to a soft penalty curve.
- Rejected because it still allows style-mismatched addresses into the candidate set.

### 5. Preserve current cadence and fee metrics as execution-fit inputs

Existing metrics such as `median_gap_hours`, `avg_hold_minutes`, `fee_to_volume`, `rapid_flip_rate`, and `add_on_rate` will remain useful, but only as inputs to execution fit or discipline checks.

Rationale:

- These metrics already encode real copyability constraints.
- They should remain guardrails, not dominant ranking drivers.

Alternative considered:

- Remove them entirely and rely only on new trade-structure signals.
- Rejected because they capture valuable operational constraints already present in the code.

## Risks / Trade-offs

- [Risk] Fill history may be truncated for very active addresses, distorting trade-structure metrics. → Mitigation: mark derived metrics as low-confidence when fill pagination limits are reached and fail conservatively for suspect high-frequency accounts.
- [Risk] Upstream API may not expose direct liquidation history. → Mitigation: model liquidation-like behavior with severe loss, extended adverse holding, and repeated add-to-loser proxies; keep direct liquidation support optional.
- [Risk] Hard filters may reduce watchlist size too aggressively. → Mitigation: keep thresholds configurable and emit explicit reject reasons for review.
- [Risk] New metrics may increase implementation complexity across shared utilities. → Mitigation: isolate trade reconstruction helpers and keep watchlist selection orchestration in `hyperliquid_attack_filter`.

## Migration Plan

1. Add new settings for account-size upper bounds and small-account screening thresholds.
2. Introduce shared trade-structure analysis helpers built from recent fills.
3. Update attack filter analysis output to include the new derived metrics and reject reasons.
4. Replace final selection logic with layered hard filters plus secondary ranking.
5. Regenerate the attack watchlist output and verify that resulting addresses better match the small-account target profile.

## Open Questions

- What exact default upper bound should define whale-style mismatch: `10,000`, `15,000`, or `20,000` account value?
- Should alt preference be measured by fill share, realized pnl share, or both?
- Should low-confidence trade-structure reconstructions be rejected outright or only down-ranked?
