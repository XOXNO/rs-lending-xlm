# Pool Accounting Proofs (`PoolAeneas`)

This guide covers the Lean 4 proofs for `contracts/pool/src` (`lean/PoolAeneas/Proofs/`). Everything here is proved directly against the Aeneas-generated `lean/PoolAeneas/Funs.lean`, covering:

* Share mints, burns, cash movements, and protocol revenue claims (`cache/shares.rs`, `cache/cash.rs`).
* Solvency, utilization, reserve-buffer, and market-entry guards (`guards.rs`).
* Multi-year compound interest accrual, value-ceiling clamping, and bad-debt write-downs (`rates/compound.rs`, `rates/simulate.rs`, `interest.rs`).
* Flash-loan fee calculation and booking (`ops/flash.rs`).
* Every market operation leg (`contracts/pool/src/ops/*`) and the Certora pool summaries (`certora/shared/summaries/pool.rs`) that rely on them.

For how the pool crate is extracted and what its external storage/time shims model, see [extraction.md](extraction.md#pool). For proof notation (`f ⦃ r => P r ⦄`, `IsFloor`, `IsCeil`, `IsHalfUp`), see [../WRITING-PROOFS.md](../WRITING-PROOFS.md).

---

## How the Stored-State Invariant Works

Storage reads (`storedParams`, `storedState`) and ledger time (`ledgerNowMs`) are modeled as uninterpreted Lean `opaque` definitions so theorems hold for every market state and timestamp. Across transactions, market health is maintained inductively by two invariants on a market `Cache`:

* **`PoolInv c`:** `0 ≤ revenue ≤ supplied`, `0 ≤ borrowed` (INV-ACCT-01), `cash ≥ 0` (INV-ACCT-02), `10^24 ≤ supply_index ≤ 10^36`, and `10^27 ≤ borrow_index ≤ 10^36`.
* **`ValueCeil c`:** Both half-up total supply value and half-up total debt value stay at or below `MAX_MARKET_VALUE_RAY = 2^127 − 1 − 10^27` (INV-IDX-06).

Every pool operation preserves both invariants in three steps:
1. **`load_ok`** ties a freshly loaded `Cache` to the stored market fields.
2. **`synced_market_spec`** and **`synced_market_keeps_ceiling`** carry `PoolInv` and `ValueCeil` through interest accrual (`global_sync`) for any elapsed time without panicking.
3. **Each leg theorem** (`*_spec` and `*_keeps_ceiling`) proves that the mutated snapshot written by `Cache::commit` (`commit_eq`) still satisfies `PoolInv` and `ValueCeil`.

---

## Share Totals, Cash, and Revenue Claims

### Share and cash primitives (`Shares.lean`, `Cash.lean`)

`SharesInv c` captures INV-ACCT-01 (`0 ≤ revenue ≤ supplied` and `0 ≤ borrowed`). Mints assume non-negative share inputs (guaranteed by upstream share conversions), while burns enforce bounds at runtime via checked subtraction and `require_revenue_backed`.

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `mint_supply_preserves`, `burn_supply_preserves` | `Cache::mint_supply`, `Cache::burn_supply` | Updates `supplied` by `±s` and preserves `SharesInv` (burn enforces `0 ≤ s ≤ supplied`) |
| `mint_debt_preserves`, `burn_debt_preserves` | `Cache::mint_debt`, `Cache::burn_debt` | Updates `borrowed` by `±s` and preserves `SharesInv` (burn enforces `0 ≤ s ≤ borrowed`) |
| `accrue_revenue_preserves`, `absorb_supply_as_revenue_preserves` | `Cache::accrue_revenue`, `Cache::absorb_supply_as_revenue` | Mints new protocol revenue (`revenue += s, supplied += s`) or reclassifies seized supply (`revenue += s`), preserving `SharesInv` |
| `burn_claimable_revenue_spec` | `Cache::burn_claimable_revenue` | Never panics; pays `amt = min(cash, T)` where `T` is floored claimable revenue, burns ceiling shares `≤ revenue` so payout never exceeds burned value (INV-ACCT-06, [ADR-0003](../../../docs/explanation/decisions.md#adr-0003)), and preserves `SharesInv` |
| `require_nonneg_amount_iff`, `require_reserves_iff` | `validation::require_nonneg_amount`, `Cache::require_reserves` | Pass iff `amount ≥ 0` and `amount ≤ cash` |
| `credit_cash_spec`, `debit_cash_spec` | `Cache::credit_cash`, `Cache::debit_cash` | Succeed iff `amount ≥ 0` without overflow (for credit) or `0 ≤ amount ≤ cash` (for debit), preserving `cash ≥ 0` (INV-ACCT-02) |

---

## Market Guards (`Guards.lean`)

With `B = ⌈borrowed · borrow_index / RAY⌉` (ceiling debt) and `S = ⌊supplied · supply_index / RAY⌋` (floored supply), every guard is proved as an exact **if-and-only-if** pass condition:

| Theorem | Rust function | Exact pass condition & invariant |
|---|---|---|
| `require_supply_for_debt_spec` | `guards::require_supply_for_debt` | Passes iff `¬(supplied = 0 ∧ borrowed ≠ 0)` (INV-ACCT-09) |
| `require_utilization_below_max_spec` | `guards::require_utilization_below_max` | Passes iff `supplied = 0 ∨ B = 0 ∨ B · RAY ≤ max_utilization · S`—including at 100% max utilization (`B ≤ S`), without dividing by `S` (INV-ACCT-08, audit S-03) |
| `require_exit_utilization_below_max_spec` | `guards::require_exit_utilization_below_max` | Passes iff `max_utilization ≥ RAY` or the full utilization bound holds (INV-ACCT-08) |
| `fits_entry_ceiling_spec`, `require_within_entry_ceiling_spec` | `guards::fits_entry_ceiling`, `guards::require_within_entry_ceiling` | `fits_entry_ceiling` never panics; guard passes iff both supply and debt share counts and half-up values are `≤ MAX_MARKET_ENTRY_RAY = ⌊MAX_MARKET_VALUE_RAY / 8⌋` (INV-ACCT-11) |
| `require_liquidation_buffer_spec` | `guards::require_liquidation_buffer` | Passes iff remaining cash `cash − draw` covers the 200 bps (`Bps::apply_to_ceil`) reserve buffer on floored supply (INV-ACCT-07) |
| `backing_shortfall_spec`, `require_backed_market_spec` | `guards::backing_shortfall`, `guards::require_backed_market` | `backing_shortfall` never panics and never over-reports unbacked supply; `require_backed_market` passes iff floored claims are covered by ceiled debt plus cash (INV-ACCT-04) |

Supporting fixed-point wrapper specs used by guards and accrual (`ray_div_floor_saturating_spec`, `bps_apply_to_ceil_spec`, `ray_try_mul_spec`, `ray_mul_int_spec`, `i128_from_u64_spec`) live in `Wrappers.lean` and `FloorCeilScaling.lean`.

---

## Compound Interest, Accrual, and Flash Fees

### Why accrual never overflows (`Compound.lean`, `Accrual.lean`, `GlobalSync.lean`)

A key liveness requirement (INV-IDX-06, audit S-04) is that a market must **never** brick inside interest accrual—even if decades pass between transactions or market totals sit near `i128::MAX`.

1. **Bounded Taylor expansion (`compound_interest_spec`):** For any valid rate (`≤ 2 · RAY`) and chunk `delta_ms ≤ MAX_COMPOUND_DELTA_MS` (1 year), `compound_x_le` bounds `rate · delta_ms ≤ 3 · RAY`, and `compound_interest` never panics, returning a factor `f` with `RAY + rate · delta_ms ≤ f ≤ 21 · RAY`.
2. **Ceiling-clamped step (`accrue_step_spec`, `accrue_step_within_ceiling`):** `accrue_step` evaluates current totals with `Ray::try_mul` (`market_value_spec`), computes remaining `value_room` below `MAX_MARKET_VALUE_RAY`, and caps borrow-index growth (`cap_borrow_index_spec`) to that room. It **never panics for any market size**, keeps both indexes monotone in `[old, 10^36]`, caps minted protocol fee shares safely (`protocol_fee_shares_spec`), and ensures `revenue_shares · s' + Δsupply_value ≤ Δdebt_value` (INV-IDX-05).
3. **Arbitrary-horizon chunking (`accrue_chunk_spec`, `global_sync_spec`):** `global_sync` splits any elapsed time into `≤ 1`-year chunks, terminates cleanly, advances `last_timestamp`, and preserves both `PoolInv` and `ValueCeil` (`global_sync_keeps_ceiling`).

### Revenue booking, bad debt, and flash loans (`Interest.lean`, `Flash.lean`)

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `add_protocol_revenue_spec` | `interest::add_protocol_revenue` | Never panics; mints floored saturating fee shares into `revenue` and `supplied` equally, preserving `SharesInv` (INV-ACCT-01, INV-IDX-05) |
| `apply_bad_debt_spec` | `interest::apply_bad_debt_to_supply_index` | Never panics; writes `supply_index` down at least pro-rata for socialized bad debt, clamped at `SUPPLY_INDEX_FLOOR_RAW = RAY / 1000` (INV-IDX-02, INV-IDX-03) |
| `flash_loan_fee_on_spec`, `terms_spec` | `Bps::flash_loan_fee_on`, `flash::terms` | Never panics; fee is half-up `amount · bps / 10000` bumped to `1` when `bps > 0` rounds to zero, with `total_repayment = P + F` (INV-FLASH-01) |
| `book_fee_spec`, `flash_finalize_keeps_ceiling` | `flash::book_fee`, `ops::flash::finalize` | Credits `cash += F`, books protocol fee shares, enforces the entry ceiling, and preserves `PoolInv` and `ValueCeil` |

---

## Market Operation Legs and the Value Ceiling

Each operation leg (`Legs.lean`, `Legs2.lean`) syncs the market (`ops::synced_market`), applies its accounting changes, enforces post-guards, and commits. Alongside each leg theorem, `ValueCeiling.lean` proves `<leg>_keeps_ceiling` (preserving `ValueCeil`), and `NoFit.lean` removes intermediate `i128`-fit assumptions from `withdraw` and `repay` by deriving them directly from a successful return.

| Leg theorems | Rust entry | Accounting & invariant guarantees on every return |
|---|---|---|
| `supply_apply_spec`, `supply_keeps_ceiling` | `ops::supply::apply` | Mints `m = ⌊amount · 10^k · RAY / si⌋` (`m > 0 ↔ amount > 0`), updates `supplied += m` and `cash += amount`, passes entry ceiling, preserves `PoolInv` & `ValueCeil` |
| `borrow_accounting_spec`, `mint_debt_ok`, `borrow_keeps_ceiling` | `ops::borrow::accounting` | Enforces `0 < amount ≤ cash` and reserve buffer, mints `m = ⌈amount · 10^k · RAY / bi⌉ > 0`, updates `borrowed += m` and `cash -= amount`, passes utilization and entry-ceiling guards, preserves `PoolInv` & `ValueCeil` |
| `repay_accounting_spec`, `repay_keeps_ceiling` | `ops::repay::accounting` | Full repay (`D ≤ amount`) clears position and takes `net = D`; partial repay takes `amount` and burns `⌊amount · 10^k · RAY / bi⌋`; updates `borrowed -= burn` and `cash += net`, preserves `PoolInv` & `ValueCeil` |
| `withdraw_accounting_spec`, `withdraw_keeps_ceiling`, `withdraw_poolInv_nofit` | `ops::withdraw::accounting` | Full withdraw (`H ≤ amount`) burns whole position and pays floored value `F`; partial withdraw pays `amount` and burns ceiling shares; optionally withholds liquidation fee shares (`withhold_liquidation_fee_ok`); enforces exit guards (`gate_and_debit_ok`); preserves `PoolInv` & `ValueCeil` |
| `net_settle_apply_spec`, `net_settle_keeps_ceiling` | `ops::net_settle::apply` | Offsets matching supply and debt up to `min(amount, F, D)` without touching `cash`, rounding partial burns in the protocol's favor; preserves `PoolInv` & `ValueCeil` |
| `seize_apply_spec`, `seize_keeps_ceiling` | `ops::seize::apply` | Deposit seizure reclassifies shares into `revenue`; debt seizure burns `borrowed` and writes down `supply_index` via `apply_bad_debt_to_supply_index`; `cash` unchanged, preserves `PoolInv` & `ValueCeil` |
| `recapitalize_accounting_spec`, `recapitalize_keeps_ceiling` | `ops::recapitalize::accounting` | Credits `cash += min(amount, shortfall)` and refunds any excess; preserves `PoolInv` & `ValueCeil` |
| `strategy_accounting_spec`, `strategy_keeps_ceiling` | `ops::strategy::accounting` | Checks reserve buffer on gross amount, mints ceiling debt shares, withholds optional flash-loan fee into `revenue`/`supplied`, debits net payout, passes entry ceiling, preserves `PoolInv` & `ValueCeil` |
| `revenue_accounting_spec`, `revenue_keeps_ceiling` | `ops::revenue::accounting` | Burns claimable revenue (`burn_claimable_revenue_spec`), enforces exit utilization and non-zero supply guards, debits `cash`, preserves `PoolInv` & `ValueCeil` |

Because every leg moves `supplied − revenue` or `borrowed` by the exact delta returned to the controller, the pool half of **INV-ACCT-10** (sum of user positions equals market totals) and **INV-ACCT-03** (cash change matches reported receipt minus refund) holds by construction. Moreover, `ValueCeiling.lean` shows (`withdraw_keeps_ceiling_of_position_le`, `repay_keeps_ceiling_of_position_le`, `net_settle_keeps_ceiling_of_position_le`) that under `ValueCeil`, any position `≤` its market total automatically fits in `i128`.

---

## Certora Pool Summaries (`Summaries.lean`, `NoFit.lean`)

Our Certora controller specs summarize cross-contract calls into the pool (`certora/shared/summaries/pool.rs`). `Summaries.lean` and `NoFit.lean` prove those summary postconditions directly against the production pool accounting code:

| Certora summary | Status | Discharging Lean theorems | Notes |
|---|---|---|---|
| `nondet_market_index_raw` | **Discharged** | `indexOf_inRange`, `synced_market_spec`, `apply_bad_debt_spec` | Index bounds `[10^24, 10^36]` and `[10^27, 10^36]` follow from `PoolInv` |
| `supply_summary`, `borrow_summary` | **Discharged** | `supply_summary_holds`, `borrow_summary_holds` | `decimals ≤ 18` comes from `MarketParamsRaw::verify` (`ParamsOk`) |
| `repay_summary`, `net_settle_summary` | **Discharged** | `repay_summary_holds`, `repay_summary_holds_nofit`, `net_settle_summary_holds` | `NoFit.lean` drops the fit hypothesis on `repay` |
| `recapitalize_summary`, `create_strategy_summary`, `claim_revenue_summary` | **Discharged** | `recapitalize_summary_holds`, `create_strategy_summary_holds`, `claim_revenue_summary_holds` | Accounting clauses fully proved; owner check in `revenue::apply` is outside `accounting` |
| `update_indexes_summary`, `seize_positions_summary` | **Discharged** | `synced_market_spec`, `global_sync_spec`, `seize_apply_spec` | Summaries have empty postconditions; per-market accounting and invariant preservation proved |
| `flash_loan_summary` | **Fee math discharged** | `terms_spec`, `book_fee_spec`, `flash_finalize_keeps_ceiling` | Outer callback/transfer wrapper `flash::apply` is covered in `EntrypointsAeneas` |
| `withdraw_summary` | **Discharged (with dust note)** | `withdraw_summary_partial`, `withdraw_summary_partial_nofit`, `withdraw_zero_amount_closes_dust` | Proving this uncovered the `amount = 0` dust-close edge case below, which was then fixed in `pool.rs` (`closes_dust` branch) |
| `get_sync_data_summary` | **State clauses discharged** | Inductive `PoolInv` + `load_ok` + `synced_market_spec` | Static parameter bounds come from `MarketParamsRaw::verify` at market init (`EntrypointsAeneas`) |

### Finding: zero-amount withdrawal on sub-half-unit dust

While proving `withdraw_summary`, Lean refused to prove the old summary assumption `amount = 0 → new_scaled = position`. In production (`resolve_withdrawal`), a withdrawal takes the full-close branch whenever the half-up token value `H ≤ amount`. If a position holds tiny dust whose half-up value rounds to `H = 0` (for example, `decimals = 0`, `supply_index = RAY`, `position = 1` worth `10⁻²⁷` tokens, formalized in `withdraw_dust_instance` and `withdraw_zero_amount_closes_dust`), calling `withdraw` with `amount = 0` closes the dust position to `0` and pays `0`.

User-facing withdrawals reject `amount = 0` up front (`aggregate_positive_payments`), so this has zero economic impact, and `certora/shared/summaries/pool.rs` was updated with the `closes_dust` branch to match production.

---

## What Isn't Covered in `PoolAeneas`

* **Cross-account sum invariant (`position ≤ market total`, INV-ACCT-10):** The pool contract does not store individual user positions. `NoFit.lean` removes this assumption for `withdraw` and `repay`, while `net_settle` keeps it as an explicit hypothesis and `SorobanBridge` models cross-contract state.
* **Outer token-transfer wrappers and flash-loan callbacks:** `PoolAeneas` extracts the pure accounting cores; entrypoint wrappers, market initialization, and flash-loan balance checks are verified in `EntrypointsAeneas` and `SorobanBridge.PoolHost`.
* **`compound_interest` analytic error vs. `e^x`:** `compound_interest_spec` proves panic-freedom, monotonicity (`≥ RAY + x`), and the `21 · RAY` upper bound needed for safety, rather than a tight floating-point bound against `e^x`.
* **Value-ceiling event flag:** `global_sync` is proved safe whether or not `emit_market_value_ceiling` fires, without characterizing exact flag-emission conditions.
