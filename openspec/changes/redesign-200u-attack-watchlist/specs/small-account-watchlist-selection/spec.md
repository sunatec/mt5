## ADDED Requirements

### Requirement: Small-account watchlist selection SHALL enforce account-style fit
The system SHALL reject candidate addresses whose current account value exceeds the configured upper bound for the small-account explosive watchlist, even if their profitability and aggregate score proxies are otherwise strong.

#### Scenario: Oversized account is rejected
- **WHEN** a candidate address has account value above the configured small-account upper bound
- **THEN** the address is excluded from the final watchlist

#### Scenario: In-range account remains eligible
- **WHEN** a candidate address has account value within the configured small-account range
- **THEN** the address remains eligible for later screening layers

### Requirement: Small-account watchlist selection SHALL use layered filtering
The system SHALL evaluate final watchlist inclusion through layered filters for universe fit, execution fit, explosive edge, and discipline guardrails instead of relying on a single blended total score as the primary decision rule.

#### Scenario: Hard failure is not compensated by other strengths
- **WHEN** a candidate fails a configured hard filter in any screening layer
- **THEN** the candidate is excluded even if other metrics are strong

#### Scenario: Final ranking applies only after hard filters pass
- **WHEN** multiple candidates pass all hard filters
- **THEN** the system ranks only the surviving candidates for final watchlist truncation

### Requirement: Watchlist selection SHALL emit explicit reject reasons
The system SHALL record concrete reject reasons for excluded candidates so the operator can review why an address failed the small-account watchlist.

#### Scenario: Reject reason names failed constraint
- **WHEN** a candidate is excluded by a hard filter
- **THEN** the system records the failed constraint in the candidate's reject reasons

