# Controller verification

The controller rules specify entrypoint gates, account isolation, position
direction, solvency, liquidation, and strategies. A rule is proved only when
its own assertion verdict and reachability check pass for a recorded build.

## Assumptions

A controller verdict is conditional on these models.

- **Pool.** Calls resolve through `../harness/external/pool.rs` to the assumed
  summaries in `../../shared/summaries/pool.rs`.
- **Prices and indexes.** The model uses one price per asset and one index pair
  per market per rule (`../harness/ghost_prices.rs`), so a rule's health checks
  share one valuation. Note that `INV-ORACLE-03` guarantees retained prices only
  within a single `Context`, and `get_sync_data` returns stored unaccrued state
  whereas `get_bulk_indexes` returns projected accrued indexes.
  `price_feed_summary` prices are positive and never fail;
  `../../price-aggregator/spec/` proves fail-closed oracle behavior.
- **Position NFT.** Ownership is a ghost map
  (`../harness/external/position_nft.rs`).
- **Other calls and storage.** A cross-contract call without a summary returns
  an unconstrained value, and position maps the fixture does not seed hold
  arbitrary values, not empty ones (see
  [Storage, context and external calls](../../README.md#storage-context-and-external-calls)).

## Rule modules

| Module | Proves |
|---|---|
| `account_isolation_rules.rs` | Supply, borrow, repay, and liquidation change only the target account |
| `boundary_rules.rs` | Bad-debt socialization threshold and the dust and force gates at the boundary |
| `consistency_rules.rs` | Supply and borrow store the position the pool returns |
| `flash_loan_rules.rs` | Flash-loan guard blocks re-entry into supply and liquidation and clears after the pool returns |
| `health_rules.rs` | Borrow and withdraw are safe or health-gated. The gate sees final totals. Repay improves an unhealthy account. The formula rules exercise the real risk-totals body |
| `hf_lemma_rules.rs` | Position value is monotone in shares. Ceil value ≥ floor value |
| `index_rules.rs` | Health-factor invariance across accrual (`iso_health_factor_invariant_across_accrual`), `update_indexes` writes no controller state (`iso_update_indexes_writes_no_controller_state`), liquidation-estimate valuation monotonicity in time (`time_mono_liquidation_estimate_valuation_non_decreasing`), and `index_sanity` |
| `liquidation_rules.rs` | Liquidation grows neither debt nor seized collateral, bonus bounds, and split partials never out-seize one close (`ideal_repayment_targets_curve_hf` and `estimate_leaves_no_sub_threshold_dust` pin `total_collateral = total_debt` and never exercise the curve branch; see [Aeneas findings](../../../verification/aeneas/docs/controller-estimate.md#findings)) |
| `market_guard_rules.rs` | Disabled markets, collateral-less borrow, and delegate and recipient checks |
| `position_rules.rs` | Each verb moves the position in its own direction only |
| `solvency_rules.rs` | LTV borrow bound, zero-amount rejects, position limits, and one index snapshot per call |
| `spoke_rules.rs` | Spoke asset registration, deprecated spokes, and parameter bounds |
| `strategy_rules.rs` | Multiply, swap collateral, swap debt, repay with collateral, flash position, bad debt, and revenue |

These files hold no rules. `compat.rs` has single-asset shims for multi-asset
entrypoints. `health_ghost.rs` has the post-pool solvency gate record.
`fixture.rs` seeds the protocol, markets, and accounts. `../harness/` holds the
external contract harnesses and ghost caches.

Revert-shaped rules live in `-reverts` confs with witnesses in
`-reverts-sanity` confs ([Sanity checking on WASM](../../README.md#sanity-checking-on-wasm)).

## Health-factor proof status (local run, 2026-12-09)

The [source-extracted Lean theorem](../../../verification/aeneas/lean/ControllerAeneas/Proofs/Totals.lean#L476) proves
the zero-debt maximum and the floored, saturated quotient under its stated
valuation assumptions. The Certora rules in `hf-formula.conf` exercise the
real risk-totals body with one market, but both local formula runs and their
concrete witness stopped during initial transformations before a verdict.
They do not yet establish the health-factor formula in Certora.

## Proof order

Prove dependencies bottom-up before stateful controller rules and leave the
`heavy` 1800 s rules for last:

1. `common/confs/math.conf` and `rates.conf`
2. `price-aggregator/confs/tolerance-math.conf`
3. `controller/confs/solvency-*.conf` and `liquidation.conf`
4. The `heavy` profile
