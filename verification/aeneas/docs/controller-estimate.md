# Controller Liquidation Quote (`controller-estimate`)

This guide covers the Lean 4 proofs (`EstimateBasic.lean`, `Estimate.lean`, `EstimateTarget.lean`, `EstimateAbort.lean` under `lean/ControllerAeneas/Proofs/`) for `estimate_liquidation_amount`, `liquidation_at_target`, and `max_hf_preserving_bonus_bps` in `contracts/controller/src/positions/liquidation/curve.rs`.

For shared controller extraction details and bonus-curve theorems, see [controller.md](controller.md).

---

## What `estimate_liquidation_amount` Must Balance

Given an underwater account snapshot—total collateral `C`, weighted collateral `Wc`, total debt `D`, seizure proportion `p`, and health factor `hf` (all in `W = 10^18` WAD)—`estimate_liquidation_amount` computes a recommended `(repay_usd, bonus_bps)` pair `(r, b)` that satisfies four properties at once (**INV-LIQ-02**, **INV-LIQ-04**):

1. **Never panics** on any production snapshot (`EstDomain`, up to `D ≤ 10^36` = `10^18` USD).
2. **Never over-quotes debt:** `0 ≤ r ≤ D` and `0 ≤ b ≤ max`.
3. **Preserves health factor on solvent accounts:** Whenever `0 < p`, `hf < W`, and `C ≥ D`, either the bonus satisfies the HF-preserving cap `(BPS + b) · p ≤ hf · BPS` (so seizing `(1 + b)` per repaid dollar never worsens `Wc / D`, proved by `hf_preserved_of_rate`), or the quote closes the entire debt at `r = D, b = 0`.
4. **Hits the curve target without leaving dust:** Unless the account is already insolvent (`C < D`, where remaining sub-5-USD debt is meant for bad-debt socialization), `r = D` or `D − r ≥ 5 WAD` (`DustAdj.no_dust`), and on the partial curve-solve branch `r` brings the linear model's post-liquidation HF within `5.5 · 10⁻¹⁸` USD of `target_hf` (`HitsTarget`).

---

## Branches and Production Domain (`EstDomain`)

`EstDomain` reflects the invariants guaranteed by `normalize_repayment_plan` and `validate_liquidation_curve`:
* **Validated curve:** `0 ≤ hf_max < T`, `W < T ≤ 10 W`, `0 ≤ factor ≤ BPS`.
* **Derived bonus bounds:** `0 ≤ base ≤ max ≤ BPS(BPS − 1)`, with `(BPS + max) · p ≤ BPS · W` when `hf ≥ W` (from `max_bonus_for_threshold_bound`).
* **Consistent snapshot:** `C, Wc, p, hf ≥ 0`, `0 ≤ D ≤ 10^36`, and `hf · D ≤ Wc · W` (since `hf = ⌊Wc · W / D⌋`).

Across those inputs, `EstimateSpec` characterizes all four branches of `estimate_liquidation_amount` (where `sb` is the raw curve bonus from `calculate_linear_bonus_with_target` and `cap = ⌊hf · BPS / p⌋ − BPS`):

1. **No HF cap needed (`p ≤ 0` or `hf ≥ W`):** Uses `b = sb` and dust-adjusted `liquidation_at_target` quote.
2. **Insolvent (`C < D`):** Uses `b = base` and caps repayment to what collateral can pay: `r = min(⌊C · W / (W + base · 10^14)⌋, D)`.
3. **Solvent, surplus too tight for `base` (`C ≥ D` and `cap < base`):** Full close `r = D` at reduced bonus `b = max(cap, 0)`.
4. **Solvent, curve solve (`C ≥ D` and `cap ≥ base`):** Caps bonus at `b = min(sb, cap)` and takes the dust-adjusted `liquidation_at_target` quote.

**Why division in `liquidation_at_target` cannot overflow:** The target solve divides `(τ − Wc) · W` by `T − δ` (where `δ = hu(p · (W + b · 10^14) / W)`). Even if `T = W + 1` makes `T − δ` as small as `2`, the rate cap (`δ ≤ hf`) combined with snapshot consistency (`hf · D ≤ Wc · W`) bounds the numerator by `D · (T − hf)` plus rounding, keeping the quotient `q ≤ D + W ≪ 2^127`. If consistency `hf · D ≤ Wc · W` is dropped, `estimate_aborts_inconsistent` exhibits a concrete 1,000 USD input where `q ≈ 5 · 10^38 > 2^127` panics—proving the consistency hypothesis is genuinely required.

---

## Main Theorems

| Theorem | File | Rust function | What it guarantees |
|---|---|---|---|
| `bps_to_wad_spec`, `one_plus_bonus_spec` | `EstimateBasic.lean` | `Bps::to_wad`, `1 + bonus` | Exact `b · 10^14` and `W + b · 10^14` for `0 ≤ b ≤ 10^8` |
| `max_hf_preserving_bonus_bps_spec`, `max_hf_cap_bounds` | `EstimateBasic.lean` | `curve.rs::max_hf_preserving_bonus_bps` | Never panics for `hf ≥ 0`; returns `None` if `p ≤ 0 ∨ hf ≥ W`, else `Some(cap)` where `cap` is the exact largest BPS bonus with `(BPS + cap) · p ≤ hf · BPS` (INV-LIQ-02) |
| `liquidation_at_target_spec`, `liquidation_at_target_spec_gen`, `liquidation_at_target_abort` | `EstimateBasic.lean`, `EstimateAbort.lean` | `curve.rs::liquidation_at_target` | Under the rate cap, never panics and returns `0 ≤ r ≤ min(dmax, D)` matching `LiqAtTarget`; on the basic domain without the rate cap, panics **iff** the target-solve quotient `q ≥ 2^127` (`mul_div_half_up_overflow`) |
| `estimate_liquidation_amount_spec` | `Estimate.lean` | `curve.rs::estimate_liquidation_amount` | Never panics on `EstDomain`; returns exact `(r, b)` matching `EstimateSpec` (INV-LIQ-02) |
| `estimate_liquidation_amount_contract`, `hf_preserved_of_rate` | `Estimate.lean` | `estimate_liquidation_amount` | Proves `0 ≤ r ≤ D`, `0 ≤ b ≤ max`, no sub-5-WAD dust on solvent branches, and HF-preserving rate cap (or full close at `b = 0`) (INV-LIQ-02, INV-LIQ-04) |
| `estimate_hits_curve_target`, `LiqAtTarget.target` | `EstimateTarget.lean` | `estimate_liquidation_amount` | Every quote either closes all debt (`r = D`), exhausts collateral (`Exhausts`), or hits the curve target HF within `5.5` raw WAD units (`HitsTarget`) (INV-LIQ-02) |
| `estimate_full_close_of_low_cap` | `EstimateTarget.lean` | `estimate_liquidation_amount` | Characterizes full-close fallback `(D, max(cap, 0))` whenever `hf · BPS < (BPS + base) · p` on `C ≥ D` |
| `rate_branch_dead` | `EstimateTarget.lean` | `liquidation_at_target` | Proves the defensive `target_hf <= denom_term` early-exit branch is unreachable under `estimate_liquidation_amount`'s rate cap |
| `certora_estimate_rules` | `EstimateTarget.lean` | `estimate_liquidation_amount` | Proves that pinning `C = D` with `0 < base` always forces full close `(D, 0)` (see Finding 1 below) |
| `estimate_aborts_inconsistent` | `EstimateAbort.lean` | `estimate_liquidation_amount` | Concrete counterexample showing overflow if `hf · D ≤ Wc · W` is violated |

---

## Findings

Proving `estimate_liquidation_amount` confirmed there are **no production bugs** in the estimator, while surfacing two useful audit insights:

1. **Two Certora rules never reach the curve-target branch (`certora_estimate_rules`):** In `certora/controller/spec/liquidation_rules.rs`, `ideal_repayment_targets_curve_hf` and `estimate_leaves_no_sub_threshold_dust` pin `total_collateral = total_debt`. Because `p = hu(Wc · W / D) ≥ ⌊Wc · W / D⌋ = hf`, that constraint forces `cap ≤ 0 < base`, so `estimate_liquidation_amount` always exits early with full-close `(D, 0)` without ever calling `liquidation_at_target` or the dust check. Our Lean theorems `estimate_hits_curve_target` and `estimate_liquidation_amount_contract` prove both properties unconditionally across all solvent `C ≥ D` snapshots.
2. **Unreachable defensive guard (`rate_branch_dead`):** Inside `liquidation_at_target`, the `target_hf <= denom_term` check never triggers when called from `estimate_liquidation_amount` because the HF-preserving rate cap guarantees `denom_term < target_hf`. Keeping it is harmless defense in depth.
3. **Intentional edge behaviors:** On insolvent accounts (`C < D`), partial quotes can leave `< 5 WAD` of residual bad debt by design so `check_bad_debt_after_liquidation` can socialize it (INV-LIQ-04). When `C` barely exceeds `D` so `cap < 0` due to rounding (`p` half-up vs. `hf` floor), full close uses `b = 0` and clears the debt completely (`estimate_full_close_of_low_cap`).

---

## What Isn't Covered Here

* **Connecting `HitsTarget` to actual multi-asset execution:** `HitsTarget` measures the estimator's scalar linear model. Per-asset collateral seizure and post-execution risk totals are chained in [controller-seizure.md](controller-seizure.md#post-liquidation-health-factor) (`health_after_target` and `health_after_executed_plan`), and unbacked full-close shortfalls are trimmed by `release_unbacked_repayment` ([controller-repayment.md](controller-repayment.md)).
* **Inputs outside `EstDomain`:** Negative snapshot fields or debts above `10^18` USD (`10^36` WAD) are outside production reach and not characterized beyond `liquidation_at_target_abort` and `estimate_aborts_inconsistent`.
