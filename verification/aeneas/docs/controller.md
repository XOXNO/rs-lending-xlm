# Controller Risk and Liquidation Proofs (`ControllerAeneas`)

This guide is the entry point for the Lean 4 proofs of the controller's risk valuation and liquidation arithmetic (`contracts/controller/src/risk/` and `contracts/controller/src/positions/liquidation/`), proved directly against the Aeneas-generated `lean/ControllerAeneas/Funs.lean` (and bridged onto `soroban-lean` host semantics in `SorobanBridge.ControllerHost`).

Because liquidation spans quote estimation, multi-leg payment trimming, collateral seizure, and post-liquidation solvency, the controller documentation is split into four focused guides:

| Guide | What it covers |
|---|---|
| **This document (`controller.md`)** | Conservative position valuations, account risk totals, bonus curves, debt capping, share splitting, short-receipt scaling, and bad-debt gating |
| **[controller-estimate.md](controller-estimate.md)** | Target-HF liquidation quotes (`estimate_liquidation_amount`, `liquidation_at_target`, `max_hf_preserving_bonus_bps`) |
| **[controller-repayment.md](controller-repayment.md)** | Multi-leg repayment normalization, excess trimming, token conservation, and whole-unit raises (`normalize_repayment_plan`) |
| **[controller-seizure.md](controller-seizure.md)** | Pro-rata collateral seizure, unconditional `seized ≤ held` plan bound (`build_liquidation_plan`), and post-liquidation health factor |

For crate extraction, the `Vec`/`Map`/`Context` models, and Aeneas workarounds, see [extraction.md](extraction.md#controller). For proof conventions, see [../WRITING-PROOFS.md](../WRITING-PROOFS.md).

---

## 1. Position Valuations and Conservative Risk Totals (`Value.lean`, `Totals.lean`)

To prevent rounding from making an unhealthy account look healthy (**INV-RISK-02**), the controller values collateral conservatively downward and debt conservatively upward.

In the theorems below, `R = 10^27` (`RAY`), `W = 10^18` (`WAD`), `BPS = 10^4`, and `B = 10^9` (`RAY / WAD`). The value-domain hypothesis expects non-negative `scaled`, `index`, and `price` whose USD product (plus sub-wei rounding slack) fits in `i128` (~`1.7 · 10^20` USD), with prices and market indexes loaded into `Context` (`load_markets`).

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `position_value_floor_spec`, `position_value_spec`, `position_value_ceil_spec` | `rates/value.rs::position_value{_floor,,_ceil}` | Exact three-step floored, half-up, and ceiled USD valuations (`s · i / R / 10^9 · p / W`) |
| `position_value_bracket`, `position_value_floor_ceil_exact` | `position_value*` | `floor ≤ half_up ≤ ceil`, where `floor` never overstates and `ceil` never understates the true rational USD value `s · i · p / 10^54` (INV-RISK-02) |
| `apply_to_wad_floor_spec` | `Bps::apply_to_wad_floor` | Exact downward weighting `⌊v · rate / BPS⌋` for `0 ≤ rate ≤ BPS` and `v ≥ 0` |
| `apply_to_wad_floor_monotone` | `Bps::apply_to_wad_floor` | For all nonnegative `i128` WAD inputs `v1 ≤ v2`, the extracted function returns `floor(v1 · rate / BPS) ≤ floor(v2 · rate / BPS)`, including both native and widened arithmetic paths |
| `calculate_account_risk_totals_spec` | `risk/totals.rs::calculate_account_risk_totals` | Leaves `Context` unchanged; computes exact sums for `total_collateral` (half-up), `ltv_collateral` (`⌊fv · min(LTV, LT) / BPS⌋`), `weighted_collateral` (`⌊fv · LT / BPS⌋`), `total_debt` (ceiled), and `health_factor` (`i128::MAX` at zero debt, else `min(i128::MAX, ⌊weighted · W / debt⌋)`) |
| `calculate_account_risk_totals_conservative` | `calculate_account_risk_totals` | Proves `ltv_collateral ≤ weighted_collateral ≤ total_collateral`, neither weighted total ever exceeds true rational weighted collateral, and `total_debt` is never below true rational debt (INV-RISK-02) |
| `calculate_ltv_collateral_wad_spec`, `sum_debt_usd_spec` | `totals.rs::{calculate_ltv_collateral_wad, sum_debt_usd}` | Standalone LTV-collateral and half-up debt sums match `calculate_account_risk_totals` and leave `Context` unchanged |

---

## 2. Liquidation Bonus Curve and Bad-Debt Gate (`Curve.lean`)

As an underwater account's health factor drops from the curve's target `target_hf` toward `hf_for_max_bonus`, the liquidation bonus ramps linearly from `base` up to `max`, capped so a liquidation bonus cannot outstrip the collateral's liquidation threshold (**INV-LIQ-02**, **INV-LIQ-04**):

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `is_socializable_bad_debt_spec` | `curve.rs::is_socializable_bad_debt` | Never panics on any `i128` inputs; returns `true` iff `coll < debt ∧ coll ≤ 5 WAD` (`BAD_DEBT_USD_THRESHOLD`) (INV-LIQ-04) |
| `max_bonus_for_threshold_spec`, `max_bonus_for_threshold_bound`, `max_bonus_for_threshold_antitone` | `curve.rs::max_bonus_for_threshold` | Never panics for any `i128` proportion `p`; for `0 < p ≤ W`, returns `0 ≤ m ≤ BPS(BPS − 1)` satisfying `(1 + m/BPS) · (p/W) ≤ 1`, decreasing as `p` increases (INV-LIQ-02) |
| `bonus_scale_spec` | `curve.rs::LiquidationCurve::bonus_scale` | Returns `min(hu((target − hf) · W / (target − hf_max)), W)` |
| `calculate_linear_bonus_spec`, `calculate_linear_bonus_antitone`, `calculate_linear_bonus_max_below_floor` | `curve.rs::calculate_linear_bonus_with_target` | Returns `b ∈ [base, max]` (`b = base` at `hf ≥ target`; `b = max` when `hf ≤ hf_max` and `factor = BPS`), monotonically non-increasing as `hf` rises (INV-LIQ-02) |

---

## 3. Repayment Caps, Share Splits, and Execution Helpers (`Shares.lean`, `Seizure.lean`, `Sum.lean`, `Repayment.lean`, `Apply.lean`)

When a liquidation executes, offered repayments are capped per debt leg, protocol fees are split out of bonus shares, and any fee-on-transfer short receipt scales collateral seizures down proportionally (**INV-LIQ-02**, **INV-LIQ-03**, **INV-LIQ-04**):

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `calculate_repayment_amounts_spec`, `repay_entry_le_debt`, `repay_kept_plus_refund` | `math.rs::calculate_repayment_amounts` | Caps each merged leg at ceiled debt `D` (`amount = min(offered, D)`), refunds `offered − D` on overpaid legs so `kept + refund = offered`, and records exact `Σ legUsd` (INV-LIQ-02) |
| `sum_repaid_usd_spec`, `sum_repaid_usd_nonneg` | `math.rs::sum_repaid_usd` | Exact sum `Σ usd_wad` (`≥ 0` when leg values are non-negative) |
| `split_seized_shares_spec`, `credited_shares_spec` | `math.rs::split_seized_shares`, `apply.rs::credited_shares` | Protocol fee is `⌈bonus · fee_rate / BPS⌉ ≤ bonus`, and `fee_shares + liquidator_shares = seized_shares` with zero share leakage (INV-LIQ-02) |
| `split_seized_shares_zero_fee`, `credit_loop_zero_fee_no_fee_entries`, `apply_liquidation_share_credit_zero_fee_observation` | `math.rs::split_seized_shares`, `apply.rs::apply_liquidation_share_credit` | For any finite successful zero-fee credit batch, every seized share goes to the receiver, the fee-entry vector stays empty, and the extracted controller returns directly without calling the pool fee-seizure hook |
| `credit_loop_positive_fee_entries_accounted`, `apply_liquidation_share_credit_positive_fee_observation` | `apply.rs::apply_liquidation_share_credit` | For any finite successful batch with positive bonus shares and fee rates on every leg, the actual pool seizure hook receives one deposit-side fee entry per leg in source order. Each entry's scaled shares plus that leg's calculated receiver credit equals the seized shares |
| `credit_loop_mixed_fee_entries_accounted`, `apply_liquidation_share_credit_mixed_fee_observation` | `apply.rs::apply_liquidation_share_credit` | For any successful credit batch, including mixed zero- and positive-fee legs, the pool fee vector is the ordered concatenation of zero- or one-entry per-leg chunks. Total seized scaled shares equal pool fee-entry shares plus nonnegative calculated receiver credit; an empty vector returns directly, and a nonempty vector reaches the pool hook |
| `scale_seizures_to_received_spec`, `ScaledEntry.proportional` | `math.rs::scale_seizures_to_received` | Leaves seizures untouched when `received ≥ planned`; on short receipts (`0 ≤ received < planned`), scales every leg's shares, bonus, amount, and fee down by `⌊x · received / planned⌋` (INV-LIQ-03) |
| `apply_liquidation_repayments_eq`, `underdelivery_scales_seizures` | `apply.rs::apply_liquidation_repayments` | Repays actual measured token receipts (`offered = None`), sums credited USD `u ≤ planned`, and scales every seizure entry down by `⌊· × u / planned⌋` whenever `u < planned` (INV-LIQ-03) |
| `check_bad_debt_after_liquidation_eq` | `apply.rs::check_bad_debt_after_liquidation` | Cleans up empty debt-free accounts, or triggers `execute_bad_debt_cleanup` iff remaining `coll < debt ∧ coll ≤ 5 WAD` (INV-LIQ-04) |
| `seizure_budget_spec`, `seizure_budget_exceeds_exact` | `math.rs::calculate_seized_collateral` (budget) | Computes `total_seizure_usd = hu(repay · (BPS + bonus) / BPS)` (half-up rounding; see note below) |

Typed ratio helpers called by these functions (`Ray::mul_wad_ratio_floor`, `Wad::apply_ratio_to_amount_floor`, `Bps::from_fraction_ceil`, `Bps::apply_to_ray_ceil`) are proved in `Proofs/Wrappers.lean`, and `Map`/`Context` lookup lemmas live in `Proofs/Model.lean`.

---

## Review Observations

* **Half-up rounding in the seizure budget (`seizure_budget_exceeds_exact`):** `total_seizure_usd` uses `Wad::mul` (half-up) rather than floor rounding—for example, `10` raw WAD units at a 5% bonus budgets `11` rather than `10.5`. Across `n` collateral legs, `1 + 3n` half-up steps add at most ~`5 · 10⁻¹³` USD on a 1M USD BTC liquidation ([details in controller-seizure.md](controller-seizure.md#findings)), and seized shares remain strictly capped by held balances.
* **Defensive checks in `split_seized_shares`:** The post-checks `fee_scaled > seized_scaled` and `fee_scaled + liquidator_scaled != seized_scaled` are proved unreachable once entry preconditions pass—harmless defense in depth.

---

## Not covered

* **`repays_every_debt_leg`:** Kept opaque because Aeneas does not translate `Iterator::all` closures capturing `&mut Context` ([extraction.md](extraction.md#controller-aeneas-issues)); plan theorems hold for both `true` and `false` outcomes.
* **External execution wrappers (`apply_liquidation_seizures`, `apply_liquidation_share_credit`):** Zero-fee dispatch, positive-fee entry formation, and mixed-fee vector accounting are proved from the extracted controller loop. `credit_supply_shares_selected_balance` proves that a successful extracted receiver-credit helper increases the selected in-memory raw supply-map balance by exactly the calculated nonnegative credit, for either a fresh or existing position; `credit_supply_shares_frames_other_positions` preserves other market entries. `credit_loop_receiver_map_balance` and `apply_liquidation_share_credit_receiver_map_balance` lift that fact through arbitrary repeated market keys and both pool-hook branches. `apply_liquidation_share_credit_same_market_receiver_reconciles` proves the exact same-market equation: seized scaled shares equal pool fee-entry shares plus the returned receiver map's share increase. `SorobanBridge.ControllerMap.credit_receiver_projected_batch_delta` proves that the same delta appears in the production-shaped raw supply-map projection under an injective address encoding. `credit_receiver_setter_host_dispatch_matches` checks that the extracted setter and modeled host writer select corresponding remove/set branches and map payloads. `credit_receiver_source_to_fresh_call_reconciles` composes the extracted credit batch and finalizer with a modeled host write and fresh-call readback, proving the next call sees the receiver map with the exact credit delta. The host write is an explicit premise because the extracted SDK `Persistent.set/remove` functions have no mutable host state. These results use a hand-written interpretation of the production `update_or_remove_supply_position` helper, pinned by `check_standins.py`, and assume nonnegative old receiver shares and a unique-key host map. The full liquidation call graph and the setter's actual persistent effect remain outside this source proof.
* **Full-close `offered = Some(..)` branch of `apply_liquidation_repayments`:** `apply_liquidation_repayments_eq` proves the `offered = None` path (same receipt valuation formula without the `Iterator::find` lookup).
* **Full total-correctness of `build_liquidation_plan`:** Its unconditional `seized ≤ held` guarantee is proved in [controller-seizure.md](controller-seizure.md#plan-builder-seizure-within-the-held-shares); end-to-end return conditions across opaque spoke-flag hooks are listed under [controller-seizure.md#not-covered](controller-seizure.md#not-covered).
