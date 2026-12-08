# Half-Up Rounding, Interest Rate Curve, and Index Updates (`RatesAeneas`)

This guide covers the second half of `RatesAeneas` (`lean/RatesAeneas/Proofs/`): half-up fixed-point math (`common/src/math`), the three-kink borrow and deposit rate curves (`common/src/rates/curve.rs`), and borrow/supply index updates (`common/src/rates/index.rs`).

For floor/ceiling math, share conversions, and the shared [trusted base](rates-floor-ceil.md#trusted-base), see [rates-floor-ceil.md](rates-floor-ceil.md).

---

## Key Guarantees

* **Exact half-up and half-away rounding:** `try_mul_div_half_up` and `mul_div_half_up` compute exact nearest-integer rounding with ties upward (`IsHalfUp`: `2·q·d ≤ 2·n + d < 2·q·d + 2·d`), and `mul_div_half_up_returns_iff` characterizes the exact conditions under which `mul_div_half_up` succeeds vs. panics. `div_by_int_half_up` and `rescale_half_up` round ties away from zero (`IsHalfAway`) across all `i128` numerators.
* **Monotone borrow rates across the entire curve (INV-IDX-01):** For every rate model accepted by `InterestRateModel::verify`, both the annual borrow rate (`calculate_annual_borrow_rate_monotone`) and the per-millisecond accrual rate (`calculate_borrow_rate_monotone`) are provably non-decreasing across all three curve segments and kinks, and bounded within `[base_borrow_rate, max_borrow_rate]`.
* **Clamped utilization and bounded deposit rate (INV-ACCT-08, audit S-03):** `utilization` never panics and always stays in `[0, RAY]`—returning `RAY` whenever `borrowed ≥ supplied > 0` without dividing—which guarantees `0 ≤ deposit_rate ≤ borrow_rate` even after bad debt.
* **Index bounds and interest conservation (INV-IDX-01, INV-IDX-02, INV-IDX-05):** `update_borrow_index` and `update_supply_index` never decrease stored indexes and clamp them at `MAX_BORROW_INDEX_RAY = MAX_SUPPLY_INDEX_RAY = 10^36`, while `calculate_supplier_rewards` splits accrued interest cleanly so `rewards + protocol_fee = accrued_interest`.

---

## Half-Up Math and Typed Wrappers (`HalfUp.lean`, `HalfUpDivInt.lean`, `HalfUpWrappers.lean`, `TypedWrappers.lean`)

Here `RAY = 10^27`, `BPS = 10_000`, `MPY = 31_556_926_000` (`MILLISECONDS_PER_YEAR`), and `hu(n, d)` denotes the unique `q` satisfying `IsHalfUp n d q` (`lean/FixedPoint/HalfUpSpec.lean`).

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `try_mul_div_half_up_spec` | `fp_core::try_mul_div_half_up` | Never panics; returns `Some(hu(x·y, d))` iff `x, y ≥ 0`, `d > 0`, and quotient fits `i128`, else `None` |
| `mul_div_half_up_spec`, `mul_div_half_up_returns_iff` | `fp_core::mul_div_half_up` | Returns `hu(x·y, d)` **iff** `x, y ≥ 0`, `d > 0`, and quotient fits; panics otherwise (negative operand, zero divisor, or overflow) |
| `div_by_int_half_up_spec`, `div_by_int_half_up_aborts` | `fp_core::div_by_int_half_up` | Never panics for `b > 0` and returns `IsHalfAway a b q` for every `a : i128`; panics iff `b ≤ 0` |
| `rescale_half_up_down_spec`, `ray_to_asset_spec` | `fp_core::rescale_half_up`, `Ray::to_asset` | Downscaling (`to < from`, `dec < 27`) never panics and computes `IsHalfAway` (returning `0` if gap `≥ 39`) |
| `ray_mul_spec`, `ray_div_spec`, `ray_try_mul_spec`, `ray_try_div_spec` | `Ray::{mul, div, try_mul, try_div}` | Exact `hu(a·b, RAY)` and `hu(a·RAY, b)`; `try_*` variants never panic and return `None` on negative inputs, `b ≤ 0`, or overflow (INV-IDX-06, audit S-04) |
| `ray_mul_ray_ratio_spec`, `ray_mul_ray_ratio_returns_iff`, `ray_mul_ray_ratio_frac_spec` | `Ray::mul_ray_ratio` | Single-step `hu(x·n, d)` without pre-rounding `n / d`; panic-free in `[0, x]` whenever `0 ≤ n ≤ d` and `x ≥ 0` |
| `bps_div_spec`, `bps_try_from_fraction_spec`, `bps_from_weighted_sum_spec` | `Bps::{div, try_from_fraction, from_weighted_sum}` | Exact half-up / half-away BPS ratios and weighted averages |
| `bps_apply_to_spec`, `bps_apply_to_ray_spec`, `flash_loan_fee_on_spec` | `Bps::{apply_to, apply_to_ray, flash_loan_fee_on}` | Panic-free `hu(v · bps, BPS) ∈ [0, v]`; `flash_loan_fee_on` bumps a `0` half-up fee to `1` whenever `bps > 0` and `amount ≥ 1` (INV-IDX-05, INV-FLASH-01) |
| `wad_try_value_of_token_spec` | `Wad::try_value_of_token` | Panic-free `Some(hu(amount · price, 10^decimals))` iff `decimals ≤ 38`, inputs `≥ 0`, and result fits |

---

## Rate Curve and Index Updates (`CurveBase.lean`, `Curve.lean`, `CurveRates.lean`, `Index.lean`)

`ValidRateModel p` captures the parameter invariants enforced at market creation and governance updates by `InterestRateModel::verify` (`0 ≤ base < max ≤ 2·RAY`, non-negative slopes with `base + slope1 + slope2 + slope3 ≤ max`, `0 < mid < optimal < RAY`, `optimal ≤ max_utilization ≤ RAY`, and `0 ≤ reserve_factor < BPS`).

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `utilization_spec` | `curve::utilization` | Never panics for `borrowed, supplied ≥ 0`; returns `0` when `supplied = 0`, `RAY` when `borrowed ≥ supplied > 0`, and `hu(borrowed·RAY, supplied) ∈ [0, RAY]` otherwise (INV-ACCT-08, audit S-03) |
| `slope_contribution_spec` | `curve::slope_contribution` | Never panics for `0 ≤ excess ≤ range`, `range > 0`, `slope ≥ 0`; returns `hu(slope · excess, range) ∈ [0, slope]` |
| `calculate_annual_borrow_rate_spec`, `calculate_annual_borrow_rate_bounds`, `calculate_annual_borrow_rate_at_kinks` | `curve::calculate_annual_borrow_rate` | Never panics under `ValidRateModel`; stays in `[base_borrow_rate, max_borrow_rate]`; hits `base + slope1`, `base + slope1 + slope2`, and `base + slope1 + slope2 + slope3` at `mid`, `optimal`, and `u ≥ RAY` |
| `calculate_annual_borrow_rate_monotone`, `calculate_annual_borrow_rate_mono` | `curve::calculate_annual_borrow_rate` | `0 ≤ u ≤ u' ⇒ r(u) ≤ r(u')` across all segments and above `RAY` (INV-IDX-01) |
| `calculate_borrow_rate_spec`, `calculate_borrow_rate_monotone` | `curve::calculate_borrow_rate` | Per-millisecond rate `hu(annual_rate, MPY)` never panics and stays monotone in utilization (`0 ≤ u ≤ u' ⇒ r(u) ≤ r(u')`) (INV-IDX-01) |
| `calculate_deposit_rate_spec` | `curve::calculate_deposit_rate` | Never panics for `0 ≤ u ≤ RAY`, `br ≥ 0`; returns `0 ≤ deposit_rate ≤ br` |
| `update_borrow_index_spec` | `index::update_borrow_index` | Never panics for `0 ≤ old ≤ 10^36` and factor `0 ≤ f ≤ 100·RAY`; returns `min(hu(old·f, RAY), 10^36) ≥ old` when `f ≥ RAY` (INV-IDX-01) |
| `update_supply_index_spec`, `update_supply_index_monotone` | `index::update_supply_index` | Never panics when `hu(s·old, RAY) + rewards < 2^127`; preserves `old ≤ n ≤ 10^36` whenever `old ≤ 10^36` (INV-IDX-02) |
| `calculate_supplier_rewards_spec`, `supply_index_reward_shortfall_spec` | `index::{calculate_supplier_rewards, supply_index_reward_shortfall}` | `rewards + fee = accrued_interest` with `rewards, fee ≥ 0` and `fee = hu(accrued · rf, BPS)`; any returned shortfall lies in `[0, rewards]` (INV-IDX-05) |

---

## Design Takeaways from Proving the Curve

1. **Why single-step segment rounding matters:** `slope_contribution` computes `hu(slope · excess, range)` in one rounding (`≤ slope`), so segment `k` never exceeds the starting point of segment `k + 1`. An earlier double-rounded formulation (`hu(hu(excess · slope, RAY) · RAY, range)`) magnified the first rounding by `RAY / range` and could dip by `1` wei (`10⁻²⁷` APR) across `mid`.
2. **Bad-debt safety in deposit-rate views:** Even when bad debt temporarily leaves `borrowed > supplied`, `utilization_spec` guarantees `u ≤ RAY`, which is the exact condition `calculate_deposit_rate_spec` needs to keep `deposit_rate ≤ borrow_rate`.
3. **End-to-end accrual coupling:** Here in `RatesAeneas`, `compound_interest` is not extracted and product-fit bounds on `update_supply_index` / `calculate_supplier_rewards` appear as hypotheses. Both are discharged without overflow assumptions in [pool.md](pool.md#compound-interest-accrual-and-flash-fees) (`compound_interest_spec` and `accrue_step_spec`).

### What isn't covered here
* **Bad-debt supply-index floor (`SUPPLY_INDEX_FLOOR_RAW = 10^24`):** Applied in `contracts/pool/src/interest.rs` and proved in `apply_bad_debt_spec` ([pool.md](pool.md)).
* **Minor `Wad` / `Bps` half-up helpers:** `Bps::{to_wad, apply_to_wad}` are covered where called in `ControllerAeneas`.
