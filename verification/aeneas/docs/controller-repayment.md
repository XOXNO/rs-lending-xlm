# Controller Liquidation Repayment Plan (`controller-repayment`)

This guide covers the Lean 4 proofs (`RepayPlanArith.lean`, `RepayPlanExcess.lean`, `RepayPlanUnit.lean`, `RepayPlan.lean` under `lean/ControllerAeneas/Proofs/`) for multi-leg repayment normalization in `contracts/controller/src/positions/liquidation/math.rs`, culminating in `normalize_repayment_plan_spec` and `repayment_plan_spec`.

It builds on `calculate_repayment_amounts_spec` ([controller.md](controller.md)) and `estimate_liquidation_amount_contract` ([controller-estimate.md](controller-estimate.md)).

---

## How Repayment Plan Normalization Works

A liquidator can submit a basket of payment legs across multiple debt tokens. `normalize_repayment_plan` turns those raw payments into a safe, bounded `NormalizedRepaymentPlan` in four stages (**INV-LIQ-02**):

1. **Cap per debt leg (`calculate_repayment_amounts`):** Each merged payment leg `(key, offered)` is capped at the borrower's ceiled debt `D(key)`, recording any immediate overpayment `offered − D(key)` as a refund.
2. **Compute and adjust the ideal quote (`estimate_liquidation_amount` + `whole_unit_repayment`):** Starting from the target-HF quote, `whole_unit_repayment` checks whether any low-decimal collateral leg (`decimals < 3`, where a single token unit can be large) would have its seizure rounded down to zero; if so, it raises the repayment quote just enough (`⌈m · W / (1 + bonus)⌉` or `D`) to cover one whole collateral unit.
3. **Trim excess offered value (`process_excess_payment`):** If the liquidator offered more USD value than the ideal quote, `process_excess_payment` walks the legs from **back to front**, trimming or removing excess legs and recording exact token refunds:
   * On **insolvent** partial plans (`keep_within_quote = true`), trimmed tokens round **down** (`keep_amount_spec`) so kept USD stays `≤ ideal`.
   * On **solvent** partial plans (`keep_within_quote = false`), trimmed tokens round **up** to whole native units (`ceil_amount_spec`) so kept USD stays `≥ ideal`.
4. **Release unbacked repayment (`release_unbacked_repayment`):** After collateral seizure runs, if low-decimal rounding left part of the repayment unbacked by seized collateral, `release_unbacked_repayment` calls `process_excess_payment` (`keep_within_quote = false`) to refund at most the unbacked USD amount and clears `full_close` / `repays_all_debt`.

Across every stage, **tokens are strictly conserved**: for every leg and across the entire plan, `repaid_tokens + refunded_tokens = offered_tokens`.

---

## Main Theorems

To build this proof slice directly, run `lake build ControllerAeneas.Proofs.RepayPlan`.

### 1. Fixed-point helpers and excess-payment trimming (`RepayPlanArith.lean`, `RepayPlanExcess.lean`)

In `process_excess_payment`, each visited leg receives a formal `LegFate` (*kept* unchanged, *trimmed* to `a ∈ (0, amount]` with refund `amount − a`, or *removed* with refund `amount`), tracked by the reverse-walk invariant `ExcessShape` (`excess_loop_spec`).

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `rp_div_floor_spec`, `rp_div_ceil_spec`, `rp_mul_floor_spec`, `rp_mul_spec`, `rp_to_token_floor_spec` | `Wad::{div_floor, div_ceil, mul_floor, mul, to_token_floor}` | Exact floor, ceiling, half-up, and token-downscale specs used across repayment trimming |
| `keep_amount_spec`, `keep_amount_arith` | `process_excess_payment` (`keep_within_quote = true`) | Kept token count `a = min(⌊⌊kept · W / p⌋ / 10^(18−dec)⌋, amount) ∈ [0, amount]` satisfies `a · 10^(18−dec) · p ≤ kept · W` |
| `ceil_amount_spec`, `ceil_covered_arith`, `ceil_uncovered_arith` | `process_excess_payment` (`keep_within_quote = false`) | Kept token count `a ∈ [1, amount]` satisfies `a = amount` or `kept · W ≤ a · 10^(18−dec) · p` (whole-token ceiling covers kept value) |
| `process_excess_payment_spec` | `math.rs::process_excess_payment` | Never panics under `ExcessLegOK`; produces `ExcessPost` (`usdSum out ≤ usdSum L`, bounded above by `usdSum L − E` when `keep_within_quote`, and below by `usdSum L − E` otherwise) |
| `excess_tokens_conserved`, `excess_sublist`, `excess_nonneg`, `excess_length_le` | `process_excess_payment` | Exact token conservation (`amtSum out + refSum new_refunds = amtSum L`), non-negative outputs, and output legs form a value-lowered sublist (`LegLe`) of input legs |

### 2. Whole-unit repayment and full plan pipeline (`RepayPlanUnit.lean`, `RepayPlan.lean`)

| Theorem | Rust function | What it guarantees |
|---|---|---|
| `one_unit_per_leg_usd_spec`, `one_unit_per_debt_leg_usd_spec` | `math.rs::{one_unit_per_leg_usd, one_unit_per_debt_leg_usd}` | Never panics; sums half-up single-token USD values across legs without mutating `Context` |
| `whole_unit_repayment_spec`, `whole_unit_returns`, `raised_ge_quote` | `math.rs::whole_unit_repayment` | Never panics on `WholeUnitDom` / `WholeUnitAcctDom`, preserves `Context`, bounds `quote ≤ r ≤ D`, and characterizes both low-decimal raise outcomes (`r = D` or `r = ⌈m · W / (1 + bonus)⌉ < D`) |
| `release_unbacked_repayment_spec` | `math.rs::release_unbacked_repayment` | No-op when `E ≤ 0`; for `E > 0`, trims at most `E` USD via `process_excess_payment`, updates `repay_usd = Σ usd_wad`, and clears `full_close` and `repays_all_debt` |
| `normalize_repayment_plan_spec`, `normalize_tail_spec` | `math.rs::normalize_repayment_plan` | Never panics (assuming opaque `repays_every_debt_leg` returns); output plan satisfies `NormSpec` (exact `repay_usd`, `seize_all → C < D`, insolvent partial `repay_usd ≤ quote`, solvent partial `repay_usd ≥ min(Σ legUsd, ideal)`) |
| `repayment_plan_spec`, `calc_tokens_conserved`, `legUsd_le_tokUsd` | Full repayment pipeline | End-to-end guarantee: every planned leg `x` satisfies `0 ≤ x.amount ≤ min(debtTokens, offered)`, `Σ repaid + Σ refunds = Σ offered`, and `repay_usd = Σ usd_wad` (discharging Certora's `liquidation_does_not_increase_repaid_debt` for any number of legs) |

---

## Why Production Inputs Satisfy the Hypotheses

* **Per-leg trimming domain (`ExcessLegOK` / `RepayLegTrimOK`):** `entry_excess_ok` automatically derives `ExcessLegOK` for every entry created by `calculate_repayment_amounts` (`legUsd_le_tokUsd` proves the floor-valued full-debt cap never exceeds token valuation), requiring only positive oracle prices, `decimals ≤ 18`, and standard `i128` headroom (`usd · W / p` is just the 18-decimal token quantity).
* **Whole-unit domain (`WholeUnitAcctDom`):** Holds whenever account debt is `≤ 10^15` USD (`10^33` WAD, so `quote · (1 + bonus)` cannot overflow `i128` even at the theoretical `10^8` BPS ceiling), `load_markets` has cached each supply/debt asset's price and index, and `decimals ≤ 18`.
* **Opaque `repays_every_debt_leg` (`hrep`):** Kept opaque due to an Aeneas mutable-closure limitation ([extraction.md](extraction.md#controller-aeneas-issues)); `NormSpec` holds regardless of which boolean flag it returns.

---

## Findings

1. **Cosmetic `0`-token refund entries on sub-unit excess:** When `keep_within_quote = false` and remaining excess `rem` is smaller than a single native token unit of the trimmed leg (e.g., `1` wei of USD excess on a 6-decimal USDC leg), whole-unit ceiling rounding keeps the entire leg amount (`new_amount = amount`) and appends a `0`-token refund entry. Partial-plan refund entries are informational only (never transferred), so this is completely harmless and explicitly permitted by `LegFate`.
2. **Unreachable `else` branch when `keep_within_quote = true`:** Because floor trimming (`keep_amount_arith`) always removes at least `remaining_excess_usd`, the `else` branch that subtracts `removed_usd` from `remaining_excess_usd` is dead code under `keep_within_quote = true`—harmless defense in depth.
3. **Solvent partial plans round up by `< 1` native token unit:** As documented in Rust, keeping the whole-token ceiling on solvent trims means `repay_usd` can exceed the ideal USD quote by less than one native unit of the trimmed asset (clarifying the exact scope of Certora's `split_liq_*` assumptions).

---

## What Isn't Covered Here

* **Exact panic boundary outside `ExcessLegOK`:** `ExcessLegOK` gives sufficient production conditions for panic-freedom rather than characterizing artificial inputs like zero prices with positive USD values.
* **Tight lower bound on `release_unbacked_repayment`:** We prove at most `E` USD is released (`repay_usd ≥ before − E`) with exact token conservation, without stating a separate `≥ E − 1 unit` lower bound.
* **`aggregate_positive_payments` and `repays_every_debt_leg`:** See [controller.md](controller.md#not-covered) (`aggregate_positive_payments` is verified on entrypoints in `EntrypointsAeneas`).
