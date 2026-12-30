# LP-Token Oracle Pricing Proofs (`OracleAeneas`)

This guide covers the Lean 4 proofs for LP-share valuation in `common/src/oracle/lp.rs`, `common/src/oracle/lp_stable.rs`, and `common/src/oracle/observation.rs` (`lean/OracleAeneas/Proofs/`), verified directly against the Aeneas-generated `lean/OracleAeneas/Funs.lean` (and bridged to `soroban-lean` host arithmetic in `SorobanBridge.OracleHost`).

For general proof notation and build steps, see [../README.md](../README.md) and [../WRITING-PROOFS.md](../WRITING-PROOFS.md).

---

## Why These Proofs Matter

* **Exact 256-bit square root for all `u128` pairs:** `oracle::lp::isqrt_of_product` computes `⌊√(a · b)⌋` via a widened 256-bit Newton loop. SMT bitvector provers like Certora time out on nonlinear 256-bit division even when restricted to `u64` inputs ([certora/README.md](../../../certora/README.md)), whereas Lean proves termination and exactness across the entire `u128 × u128` space.
* **Fail-closed, manipulation-resistant LP pricing:** Both `fair_lp_price_wad` (constant-product AMMs) and `fair_stable_lp_price_wad` (2-coin StableSwap pools) reject degenerate reserves, prices, share supplies, decimals, and amplification factors, are symmetric under token-leg reordering, follow the documented pricing formulas, and never panic—returning `Err(InvalidPrice)` on any out-of-range or overflowing input.
* **Verified StableSwap Newton solver:** `solve_stable_d` runs a 256-bit Newton iteration for the Curve-style StableSwap invariant `D`. We prove the loop **never panics or divides by zero** on admitted inputs, keeps every iterate within `1 ≤ d ≤ 2(x + y)`, and returns a root `D` within **`D* − 1 < D ≤ D* + 5`** of the exact real solution `D*`.

---

## Extraction Crate and Host Models

`verification/aeneas/oracle/` is a standalone Cargo workspace (`oracle-aeneas`) that compiles `common/src/oracle/{lp,lp_stable,observation}.rs`, `common/src/math/{fp,fp_core}.rs`, and `common/src/constants/` **verbatim** via `#[path]`.

Its minimal `shim/` and `lean/OracleAeneas/{TypesExternal,FunsExternal}.lean` model:
* **Soroban `U256` and `I256`:** Exact 256-bit unsigned (`[0, 2^256)`) and signed (`[-2^255, 2^255)`) integers matching `soroban-sdk` 28.0.0: arithmetic traps on overflow/underflow or zero divisor, `U256::checked_mul` returns `None` on overflow, and `to_u128` succeeds iff `< 2^128` (proven equivalent to `SorobanLean.Host` in `SorobanBridge.OracleHost`).
* **Rust `core` helpers:** `u128::isqrt` as `Nat.sqrt`, `u128::pow` (checked against `u128` overflow), `bool::then_some`, `RangeInclusive::contains`, and standard integer/option helpers shared with `RatesAeneas`.

---

## Main Theorems

Unless noted, every theorem below guarantees that the Rust function **never panics**, and any `Err` return is `Err(OracleError::InvalidPrice)` (supporting **INV-ORACLE-01** and **INV-RISK-02**).

### 1. Square root, scaling helpers, and constant-product LP (`Isqrt.lean`, `HalfUp.lean`, `Fp.lean`, `Lp.lean`)

Here `WAD = 10^18`, `va` and `vb` are WAD reserve values from `reserve_value_wad`, and `S` is the normalized WAD share supply from `try_amount_to_wad`.

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `isqrt_of_product_spec`, `isqrt_of_product_eq`, `isqrt_of_product_comm` | `lp.rs::isqrt_of_product` | Loop always terminates (`isqrt_loop_spec`), returns `r = Nat.sqrt (a * b)` satisfying `r² ≤ a·b < (r + 1)²` for all `a, b : u128`, and is symmetric in `(a, b)` |
| `try_mul_div_half_up_spec`, `try_mul_div_half_up_rejects` | `fp_core.rs::try_mul_div_half_up` | Returns `Some(q)` with exact half-up rounding `IsHalfUp (x·y) d q` iff `x, y ≥ 0`, `d > 0`, and `q < 2^127`; otherwise returns `None` |
| `Wad_try_value_of_token_spec`, `reserve_value_wad_spec` | `Wad::try_value_of_token`, `lp.rs::reserve_value_wad` | Single half-up rounding `IsHalfUp (amount · price) (10^dec) w`; fails cleanly (`None` / `Err`) only on negative inputs, `10^dec` overflow, or `w ≥ 2^127` |
| `Wad_try_from_token_upscale_spec`, `try_amount_to_wad_spec`, `try_u256_to_i128_spec` | `Wad::try_from_token_upscale`, `observation.rs::{try_amount_to_wad, try_u256_to_i128}` | Exact upscale `amount · 10^(18 − dec)` iff `amount ≥ 0`, `dec ≤ 18`, and result `< 2^127` (`try_u256_to_i128` succeeds iff `< 2^127`) |
| `Wad_try_mul_spec` | `Wad::try_mul` | Exact half-up `IsHalfUp (x · y) WAD w` when `x, y ≥ 0` and `< 2^127`, else `None` |
| `fair_lp_price_wad_fails_closed` | `lp.rs::fair_lp_price_wad` | Never panics on **any** input—always returns `Ok(p)` or `Err(InvalidPrice)` |
| `fair_lp_price_wad_rejects_degenerate`, `fair_lp_price_wad_rejects_share_decimals` | `lp.rs::fair_lp_price_wad` | Rejects any reserve, price, or share supply `≤ 0`, or share `decimals > 18` |
| `fair_lp_price_wad_symmetric` | `lp.rs::fair_lp_price_wad` | Unconditionally symmetric under swapping leg A and leg B |
| `fair_lp_price_wad_value`, `fair_lp_ok_formula`, `fair_lp_price_wad_balanced` | `lp.rs::fair_lp_price_wad` | Returns `Ok(p)` iff `p = ⌊2 · ⌊√(va · vb)⌋ · WAD / S⌋` fits `i128` (reducing to `⌊2 · v · WAD / S⌋` on a balanced `va = vb = v` pool) |

### 2. StableSwap solver and LP pricing (`LpStable.lean`, `StableD.lean`)

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `solve_stable_d_fails_closed`, `fair_stable_lp_price_wad_fails_closed` | `lp_stable.rs::{solve_stable_d, fair_stable_lp_price_wad}` | Never panics on **any** input—always returns `Ok(_)` or `Err(InvalidPrice)` |
| `solve_stable_d_rejects_amp`, `solve_stable_d_rejects_reserve` | `lp_stable.rs::solve_stable_d` | Rejects `amp ∉ [1, 10^6]` or normalized reserves outside `(0, 10^34]` (`MAX_NORMALIZED_RESERVE_WAD`) before entering the loop |
| `solve_stable_d_symmetric`, `fair_stable_lp_price_wad_symmetric` | `solve_stable_d`, `fair_stable_lp_price_wad` | Unconditionally identical computation when swapping token legs |
| `solve_stable_d_spec`, `solve_stable_d_ok_post`, `post_brackets` | `lp_stable.rs::solve_stable_d` | On admitted inputs (`solve_stable_d_loop_spec`), never traps; any `Ok(D)` satisfies `1 ≤ D ≤ 2(x + y)` and `G(D − 5) ≤ 0 < G(D + 1)`, bracketing the unique real root `D*` within `D* − 1 < D ≤ D* + 5` (`stableG_strict`) |
| `fair_stable_lp_price_wad_rejects_degenerate`, `fair_stable_lp_price_wad_rejects_amp` | `lp_stable.rs::fair_stable_lp_price_wad` | Rejects non-positive reserves/prices/shares or `amp ∉ [1, 10^6]` |
| `fair_stable_lp_price_wad_tracks_cheaper_leg` | `lp_stable.rs::fair_stable_lp_price_wad` | Depeg protection: whenever `price_b ≥ price_a`, varying `price_b` leaves the LP price completely unchanged |
| `fair_stable_lp_price_wad_value` | `lp_stable.rs::fair_stable_lp_price_wad` | Given normalized reserves, `S > 0`, and `solve_stable_d = Ok(D)`, returns `Ok(p)` with `p = ⌊D · min(price_a, price_b) / S⌋` iff `p < 2^127` |

---

## How the StableSwap Newton Proof Works (`StableD.lean`)

For sorted WAD reserves `1 ≤ x ≤ y ≤ 10^34` with `S = x + y`, `a = 2 · amp ∈ [2, 2 · 10^6]`, and `K = 4xy`, clearing denominators in the 2-coin StableSwap equation gives the strictly increasing cubic (`stableG_strict`):

$$G(D) = D^3 + K(a - 1)D - K a S$$

Since `G(0) < 0` and `G(S) = S(S^2 - 4xy) ≥ 0`, there is a unique real root `D* ∈ (0, S]`. Each iteration computes `p = ⌊⌊d² / (2x)⌋ · d / (2y)⌋` and the integer Newton step `d' = ⌊(aS + 2p)d / ((a − 1)d + 3p)⌋`, stopping when `|d' − d| ≤ 1`:

1. **In-range iterates (`1 ≤ d ≤ 2S`):** The Newton fraction is a weighted mediant bounded above by `2S`, while convexity of `D³` keeps `d' ≥ ⌊D*⌋ ≥ 1`.
2. **Zero 256-bit traps:** Because `S ≤ 2 · 10^34` and `d ≤ 2S` (and dividing by the smaller reserve `2x` first keeps `d_p ≤ 2d²`), every intermediate `U256` value stays around `10^69`, eight orders of magnitude below `2^256 ≈ 1.16 · 10^77`. Only the two guarded `checked_mul` calls can overflow on extreme reserve ratios, cleanly returning `Err(InvalidPrice)`.
3. **Root accuracy (`D* − 1 < D ≤ D* + 5`):** Combining the stopping condition `d' ≥ d − 1` with the floor rounding error in `p` yields `G(d − 4) ≤ 0`, so `d ≤ D* + 4` and the returned `D ≤ d + 1 ≤ D* + 5`, while `G(D + 1) > 0` gives `D > D* − 1`.

---

## Rebuilding and Scope Boundaries

To re-extract and verify `OracleAeneas` (plus `SorobanBridge.OracleHost`):

```sh
export AENEAS_HOME=/path/to/aeneas-nightly-2026.11.12-0d21a9e
./run.sh oracle
```

### What isn't covered here
* **Convergence strictly under 255 iterations:** The `0..255` loop is proved to terminate and fail closed with `Err(InvalidPrice)` if it ever hit 255 steps (empirical sampling across 400,000 extreme inputs peaked at 53 rounds), without formalizing the analytic round-count bound.
* **Tighter `D*` window:** Empirical results land in `{⌊D*⌋, ⌊D*⌋ + 1}`; our division-free proof establishes `(D* − 1, D* + 5]`, which is already within 5 wei (`5 · 10⁻¹⁸`).
* **Test-only `solve_stable_y`:** Compiled only under `#[cfg(test)]` and covered by unit tests.
