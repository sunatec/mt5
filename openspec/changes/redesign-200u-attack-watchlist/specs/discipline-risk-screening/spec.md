## ADDED Requirements

### Requirement: Discipline screening SHALL reject repeated add-to-loser behavior
The system SHALL detect repeated behavior where a trader increases exposure after price moves against the current position and SHALL make that signal available as a hard rejection criterion.

#### Scenario: Repeated loss-adding behavior triggers rejection
- **WHEN** a candidate repeatedly adds to losing positions above the configured threshold
- **THEN** the candidate is excluded from the final watchlist

### Requirement: Discipline screening SHALL model liquidation-like downside behavior
The system SHALL detect severe downside patterns consistent with uncontrolled loss behavior, using direct liquidation data when available and fallback proxies when it is not.

#### Scenario: Direct liquidation data is available
- **WHEN** the upstream data source exposes liquidation events for a candidate
- **THEN** the screening logic uses those events as rejection input

#### Scenario: Direct liquidation data is unavailable
- **WHEN** direct liquidation events are not available
- **THEN** the screening logic uses configured fallback proxies derived from fills and account-loss behavior

### Requirement: Discipline screening SHALL enforce loss containment
The system SHALL measure whether realized losses are contained within configured limits relative to realized gains and SHALL reject candidates whose loss profile indicates poor downside discipline.

#### Scenario: Poor loss containment is rejected
- **WHEN** a candidate's realized loss structure exceeds the configured containment threshold
- **THEN** the candidate is excluded from the final watchlist
