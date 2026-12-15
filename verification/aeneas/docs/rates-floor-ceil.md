# Directed Rounding and Share Conversions (`RatesAeneas`)

This guide covers the Lean 4 proofs in `RatesAeneas` (`lean/RatesAeneas/Proofs/`) for floor/ceiling fixed-point math (`common/src/math`) and protocol-favoring share conversions and resolvers (`common/src/rates/scaling.rs`, `index.rs`).

For half-up arithmetic, the borrow-rate curve, and index updates, see the companion guide [rates-half-up-curve-index.md](rates-half-up-curve-index.md). For general conventions and setup, see [../README.md](../README.md) and [../WRITING-PROOFS.md](../WRITING-PROOFS.md).

---

## Why Directed Rounding Matters ([ADR-0003](../../../docs/explanation/decisions.md#adr-0003))

In any share-based lending pool, integer division leaves fractional dust. If rounding ever leans the wrong way, an attacker can split deposits, withdrawals, borrows, or repayments into tiny chunks to extract free value. Our proofs verify that every conversion in `scaling.rs` rounds strictly in the protocol's favor:

* **Supplying assets (`calculate_scaled_supply`):** Minted shares round **down** (`IsFloor`), and redeeming shares (`unscale_supply_floor`) rounds **down**. Depositing and immediately withdrawing at the same index never returns more tokens than were deposited (`supply_round_trip`).
* **Partial withdrawals (`resolve_withdrawal`):** Burning shares for a requested token payout rounds **up** (`calculate_scaled_supply_ceil`), while full withdrawals burn the entire position and pay the floored claim.
* **Borrowing (`calculate_scaled_borrow`):** Minted debt shares round **up** (`IsCeil`), and valuing owed debt (`unscale_borrow_ceil`) rounds **up**. Borrowing and immediately valuing the debt never leaves less owed than was borrowed (`borrow_round_trip`).
* **Partial repayments (`resolve_repay`):** Debt shares burned for a partial payment round **down** (`calculate_scaled_borrow_floor`), while paying the ceiled debt `D` closes the position completely and refunds `amount − D`.

---

## Trusted Base

<a id="trusted-base"></a>
Both `RatesAeneas` guides share the minimal [global trusted base](../README.md#trusted-base): the Aeneas-generated `Funs.lean` / `Types.lean`, the pure-integer rounding predicates `IsFloor` (`q · d ≤ n < q · d + d` for `d > 0`, mirrored for `d < 0`) and `IsCeil` (`n ≤ q · d < n + d`) in `lean/FixedPoint/`, and external host `I256` / Rust `core` definitions in `FunsExternal.lean` (verified against `SorobanLean.Host` in `SorobanBridge.RatesHost`).

In the tables below, `RAY = 10^27`, `WAD = 10^18`, `BPS = 10_000`, `k = 27 − decimals`, `A = amount · 10^k`, `P = RAY · 10^k`, and "fits" means the integer result fits in signed `i128`.

---

## Core Arithmetic and Decimal Rescaling (`MulDiv.lean`, `FloorCeilCore.lean`, `FloorCeilRescale.lean`)

Every 128-bit multiply-divide helper runs both a fast `i128` path (when `x · y` fits in `i128`) and a widened `I256` fallback path. Our theorems prove exactness across **both** paths over all `i128` inputs:

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `mul_div_floor_spec` | `fp_core::mul_div_floor` | Exact `⌊x · y / d⌋` on both fast and `I256` paths (`div_floor_i128_spec`, `div_floor_i256_spec`) whenever `d ≠ 0` and quotient fits (ADR-0003, INV-RISK-02) |
| `mul_div_ceil_spec` | `fp_core::mul_div_ceil` | Exact `⌈x · y / d⌉` on both fast and `I256` paths (`div_ceil_i128_spec`, `div_ceil_i256_spec`) whenever `d ≠ 0` and quotient fits (ADR-0003, INV-RISK-02) |
| `mul_div_floor_saturating_spec`, `mul_div_floor_saturating_exact` | `fp_core::mul_div_floor_saturating` | Never panics for `d ≠ 0`; clamps `⌊x · y / d⌋` to `[i128::MIN, i128::MAX]` by true quotient sign (`quotient_is_negative_spec`) (INV-HALT-03) |
| `rescale_floor_down_spec`, `rescale_floor_up_spec`, `rescale_floor_eq` | `fp_core::rescale_floor` | Equal decimals: identity; upscale (`from < to`, gap `≤ 38`): exact `a · 10^(to − from)` (`rescale_up_spec`); downscale (`to < from`): never panics, truncates toward zero (returns `0` if gap `≥ 39`) |
| `rescale_ceil_down_spec`, `rescale_ceil_up_spec`, `rescale_ceil_eq` | `fp_core::rescale_ceil` | Same identity/upscale behavior; downscale never panics and returns exact `⌈a / 10^(from − to)⌉` for all `i128` (returns `1` for `a > 0` and `0` for `a ≤ 0` if gap `≥ 39`) |

---

## Typed Fixed-Point Wrappers (`FloorCeilScaling.lean`, `Scaling.lean`, `TypedWrappers.lean`)

Production code calls `fp_core` exclusively through typed `Ray`, `Wad`, and `Bps` methods:

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `from_asset_spec`, `ray_to_asset_floor_spec`, `ray_to_asset_ceil_spec` | `Ray::{from_asset, to_asset_floor, to_asset_ceil}` | Exact upscale `amount · 10^k` (`decimals < 27`, fits); panic-free downscales `a / 10^k` truncated toward zero or ceiled (`decimals ≤ 27`) |
| `ray_mul_floor_spec`, `ray_mul_ceil_spec`, `ray_div_floor_spec`, `ray_div_ceil_spec` | `Ray::{mul_floor, mul_ceil, div_floor, div_ceil}` | Exact `⌊a·b/RAY⌋`, `⌈a·b/RAY⌉`, `⌊a·RAY/b⌋`, and `⌈a·RAY/b⌉` whenever `b ≠ 0` and result fits |
| `ray_div_floor_saturating_spec`, `wad_mul_floor_saturating_spec` | `Ray::div_floor_saturating`, `Wad::mul_floor_saturating` | Panic-free clamped floor `⌊a·RAY/b⌋` (`b ≠ 0`) and `⌊a·b/WAD⌋` (INV-HALT-03) |
| `ray_mul_wad_ratio_floor_spec`, `wad_mul_ratio_floor_spec`, `wad_apply_ratio_to_amount_floor_spec` | `Ray::mul_wad_ratio_floor`, `Wad::{mul_ratio_floor, apply_ratio_to_amount_floor}` | Single-step floor `⌊x · num / den⌋` without pre-quantizing `num / den` (`den ≠ 0`, fits) |
| `wad_div_ceil_spec`, `bps_from_fraction_floor_spec`, `bps_from_fraction_ceil_spec` | `Wad::div_ceil`, `Bps::{from_fraction_floor, from_fraction_ceil}` | Exact `⌈a·WAD/b⌉`, `⌊num·BPS/den⌋`, and `⌈num·BPS/den⌉` |
| `bps_apply_to_ceil_spec`, `bps_apply_to_ray_ceil_spec` | `Bps::{apply_to_ceil, apply_to_ray_ceil}` | Panic-free ceiling `⌈v · bps / BPS⌉ ∈ [0, v]` for `v ≥ 0` and `0 ≤ bps ≤ BPS` |
| `ray_mul_int_spec`, `ray_mul_int_aborts`, `wad_try_from_token_upscale_spec` | `Ray::mul_int`, `Wad::try_from_token_upscale` | Exact `a · m` (or panic on overflow); panic-free `Some(amount · 10^(18 − dec))` iff `amount ≥ 0`, `dec ≤ 18`, and result fits |

---

## Share Conversions, Round Trips, and Resolvers

### Share conversions and round trips (`Scaling.lean`, `FloorCeilScaling.lean`, `FloorCeilRoundTrip.lean`)

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `calculate_scaled_supply_spec`, `calculate_scaled_supply_favours_protocol` | `scaling::calculate_scaled_supply` | Returns `shares = ⌊A · RAY / index⌋` with `shares · index ≤ A · RAY` (ADR-0003) |
| `calculate_scaled_supply_ceil_spec`, `calculate_scaled_borrow_spec` | `scaling::{calculate_scaled_supply_ceil, calculate_scaled_borrow}` | Returns `⌈A · RAY / index⌉` (partial-withdraw burn and minted debt round up) |
| `calculate_scaled_borrow_floor_spec` | `scaling::calculate_scaled_borrow_floor` | Returns `⌊A · RAY / index⌋` (partial-repay debt burn rounds down) |
| `unscale_supply_floor_spec`, `unscale_borrow_ceil_spec` | `scaling::{unscale_supply_floor, unscale_borrow_ceil}` | Nested two-step downscales compose (`IsFloor.nest`, `IsCeil.nest`) into a single exact floor `⌊scaled · index / P⌋` or ceiling `⌈scaled · index / P⌉` |
| `calculate_scaled_cap_spec` | `scaling::calculate_scaled_cap` | Clamps `⌊cap · 10^k · RAY / index⌋` without panicking after `from_asset` (INV-HALT-03) |
| `supply_round_trip`, `borrow_round_trip` | mint → unscale | At a fixed positive index, `unscale_supply_floor(calculate_scaled_supply(amount)) ≤ amount` and `unscale_borrow_ceil(calculate_scaled_borrow(amount)) ≥ amount` |

### Repayment, net-settlement, withdrawal, and fee resolvers (`FloorCeilResolve.lean`, `Withdrawal.lean`)

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `resolve_repay_spec` | `scaling::resolve_repay` | With ceiled debt `D = ⌈pos · index / P⌉`: full repay (`D ≤ amount`) burns `pos` and refunds `amount − D ≥ 0`; partial repay refunds `0` and burns `⌊A · RAY / index⌋ < pos` |
| `resolve_net_settle_spec` | `scaling::resolve_net_settle` | Settles `0 ≤ settled ≤ min(amount, F, D)` when positive (`0` burns nothing); full side exhaustion closes that side; partial burns favor the protocol on both supply and debt |
| `protocol_fee_shares_spec` | `index::protocol_fee_shares` | Never panics; returns `min(⌊fee · RAY / index⌋, i128::MAX − supplied) ≥ 0` so `supplied + shares` cannot overflow `i128` (INV-IDX-05, INV-ACCT-01) |
| `resolve_withdrawal_spec`, `resolve_withdrawal_returns_iff`, `resolve_withdrawal_aborts` | `scaling::resolve_withdrawal` | On production inputs (`decimals < 27`, `index > 0`, `pos, amount ≥ 0`), succeeds **iff** half-up `hu(pos · index, RAY)` fits `i128`; returns `(burn, paid)` with `0 ≤ burn ≤ pos` and `0 ≤ paid ≤ min(F, amount)` |

**Why partial withdrawals never over-burn (`withdrawal_partial_le`, `withdrawal_floor_le_halfup`):** `resolve_withdrawal` compares `amount` against the double half-up display valuation `H`, then burns ceiling shares `⌈amount · 10^k · RAY / index⌉` if `amount < H`. Because double half-up can exceed the true value by less than `1` token unit, `amount ≤ H − 1` implies `amount · 10^k · RAY ≤ pos · index`, guaranteeing `burn ≤ pos` and `paid ≤ F`.

---

## Production Assumptions and Edge Notes

* **Why hypotheses hold at call sites:** `MAX_ASSET_DECIMALS = 18 < 27`; indexes stay positive (`supply_index ≥ RAY / 1000`, `borrow_index ≥ RAY`); stored positions are non-negative (INV-ACCT-01); and user entry amounts are validated positive (INV-ACCT-05).
* **Harmless edge behaviors outside production ranges:**
  * `rescale` upscaling by `≥ 39` decimal places panics even on `a = 0` because `10^(to − from)` overflows `i128` first (`rescale_up_overflow`); production upscales by at most `27`.
  * `rescale_floor` truncates negative inputs toward zero (`rescale_floor_down_spec`); callers pass non-negative token amounts.
* **Not stated separately:** A handful of one-line `Wad`/`Ray` pass-through wrappers (`Wad::{mul_floor, mul_ceil, div_floor, div_floor_saturating, to_token_floor}`, `Ray::{to_wad_floor, to_wad_ceil, mul_ratio_ceil}`) delegate directly to the proved `mul_div_*` and `rescale_*` cores above (and several are proved directly inside `ControllerAeneas/Proofs/RepayPlanArith.lean`).

To check everything in `RatesAeneas`:

```sh
./run.sh rates
```
