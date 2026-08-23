## ADDED Requirements

### Requirement: Trade-structure analysis SHALL derive payoff metrics from fills
The system SHALL derive trade-structure metrics from recent fills that describe payoff asymmetry rather than relying only on aggregate pnl, return, and win-rate statistics.

#### Scenario: Positive and negative trade outcomes are summarized separately
- **WHEN** fills for a candidate can be reconstructed into realized trade outcomes
- **THEN** the system computes separate summary metrics for winning and losing outcomes

#### Scenario: Payoff profile is available to selection logic
- **WHEN** candidate analysis completes
- **THEN** the system exposes payoff metrics needed by watchlist filtering and ranking

### Requirement: Trade-structure analysis SHALL measure executable cadence
The system SHALL compute cadence metrics that identify addresses whose trade frequency is too high or too fragmented for delayed copy execution.

#### Scenario: High-frequency cadence is detectable
- **WHEN** a candidate opens trades too frequently within the lookback window
- **THEN** the system exposes cadence metrics that allow the selection layer to reject the candidate

#### Scenario: Low-frequency trend trader remains distinguishable
- **WHEN** a candidate trades infrequently enough to be operationally copyable
- **THEN** the cadence metrics preserve that candidate as distinguishable from HFT-like addresses

### Requirement: Trade-structure analysis SHALL measure alt-driven profit concentration
The system SHALL compute whether realized opportunity is concentrated in non-major coins so that the attack watchlist can prefer addresses whose upside comes from high-volatility instruments.

#### Scenario: Alt-driven profit is distinguished from major-coin profit
- **WHEN** a candidate realizes profits across both major and non-major coins
- **THEN** the system computes metrics that distinguish the share attributable to non-major coins

