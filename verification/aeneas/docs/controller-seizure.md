# Controller Collateral Seizure and Post-Liquidation Health (`controller-seizure`)

This guide covers the Lean 4 proofs under `lean/ControllerAeneas/Proofs/` for the collateral-seizure side of liquidation (`contracts/controller/src/positions/liquidation/{math,plan}.rs`) and the borrower's health factor after executing the plan:

* **Unconditional `seized ≤ held` plan bound (`Plan.lean`):** Every plan returned by `build_liquidation_plan` seizes at most the shares held in each supply position—with **zero domain assumptions**.
* **Pro-rata seizure loop, budget, and bonus weighting (`SeizeBasic.lean`, `SeizeLeg.lean`, `SeizeBody.lean`, `SeizeLoop.lean`, `SeizeBudget.lean`, `SeizeBonus.lean`):** Total correctness, per-entry bounds, and cross-leg budget conservation for `calculate_seized_collateral`, `get_account_bonus_params`, and `calculate_seizure_proportions`.
* **Post-liquidation health factor (`HealthAfterLegs.lean`, `HealthAfterCombine.lean`, `HealthAfter.lean`, `HealthAfterPlan.lean`):** Proves that executing a credit-mode liquidation plan preserves the health factor (and hits the curve target HF on the curve branch) up to an explicit sub-wei rounding allowance—proved tight by concrete counterexample (`ha_counterexample`).

To build this entire proof slice directly:
```sh
lake build ControllerAeneas.Proofs.HealthAfterPlan ControllerAeneas.Proofs.Plan
```

---

## Plan builder: seizure within the held shares

A critical safety question for any lending protocol (**INV-LIQ-02**, **INV-ACCT-01**) is whether a crafted input or extreme price could ever trick `build_liquidation_plan` into seizing more collateral shares than a borrower actually owns.

In `Plan.lean`, we prove **partial correctness over all inputs** (`Rets m P`, meaning *"whenever `m` returns `Ok(r)` without panicking, `P r` holds"*—requiring zero bounds on prices, decimals, debts, or health factors):

| Theorem | Rust function | What it guarantees (for every returning call) |
|---|---|---|
| `calculate_seized_collateral_seized_le_held` | `math.rs::calculate_seized_collateral` | Returned entries (`SeizedFrom` via `pl_body_rets`, `pl_loop_rets`) form an ordered sublist of the account's supply positions with `0 < entry.scaled_amount ≤ position.scaled_amount` |
| `build_liquidation_plan_seized_computed`, `build_liquidation_plan_seized_within` | `plan.rs::build_liquidation_plan` | The plan's `seized` list comes unmodified from one `calculate_seized_collateral` call on the account's supply map, so every entry lies within a real supply position |
| **`build_liquidation_plan_seized_le_held`** | `plan.rs::build_liquidation_plan` | Given distinct Soroban `Map` keys (`mapLookup_of_mem`), every `SeizeEntry` resolves via `Map::get` to an existing supply position with `0 < entry.scaled_amount ≤ position.scaled_amount`, with no duplicate assets |
| `seized_le_held_nonvacuous` | `calculate_seized_collateral` | Concrete execution witness (100 USD debt + 5% bonus against `10^30` shares returns `105 · 10^27` seized shares), confirming the partial-correctness theorem is non-vacuous |

**Why it holds unconditionally:** Inside each iteration of `calculate_seized_collateral`, `actual_ray = Ray::mul(s, i)` only succeeds when `s ≥ 0` and `i ≥ 0` (`mul_div_half_up_returns_iff`). Both branches clamp `capped_ray ≤ actual_ray`: if `capped_ray == actual_ray`, the code takes `s` shares directly; otherwise `0 < capped_ray < actual_ray` implies `i > 0` and `⌊capped_ray · RAY / i⌋ ≤ s`. Entries are emitted only when `seized_scaled > 0`.

---

## Pro-Rata Seizure Loop, Budget, and Bonus Parameters

On production inputs (`SzLegOK`: `0 ≤ shares ≤ 2^126`, positive cached supply index and price, `decimals ≤ 18`, `0 ≤ fee_rate ≤ BPS`, `asset_value ≤ total_collateral`, and leg token request `< 2^126`), the seizure loop is proved **panic-free** with exact closed-form specs (`SeizeLeg.lean`–`SeizeBonus.lean`, all supporting **INV-LIQ-02**):

| Theorem | File | Rust function | What it guarantees |
|---|---|---|---|
| `calculate_seized_collateral_spec`, `calculate_seized_collateral_no_collateral` | `SeizeLoop.lean` | `math.rs::calculate_seized_collateral` | Never panics and leaves `Context` unchanged (`([], 0)` when `C ≤ 0`); for `C > 0`, emits exact per-leg entries (`sz_body_spec`, `sz_loop_spec`) under budget `B = huD(repay · (W + bonus·10^14), W)` and returns unbacked USD `⌊(Σ Uns) · W / opb⌋` |
| `calculate_seized_collateral_entries` | `SeizeBudget.lean` | `calculate_seized_collateral` | Under `_spec` hypotheses, every emitted entry satisfies `0 < scaled_amount ≤ held_shares`, `0 ≤ bonus_scaled ≤ scaled_amount`, `0 < amount ≤ huD(huD(s·i, R), 10^(27−dec))`, and `0 ≤ protocol_fee ≤ amount` (`SzLegOK.seized_le`, `.bsc_le`, `.fee_le`, `.amt_le`) |
| `seized_total_le_budget` | `SeizeBudget.lean` | `calculate_seized_collateral` | Cross-leg value conservation: outside `seize_all`, total rational seized USD value `Σ (Seized · i · p / 10^54)` never exceeds the `(1 + bonus)` budget `B` plus explicit sub-wei rounding slack (`SzLegOK.seized_value_le_budget`, `SzLegOK.L_share`) |
| `get_account_bonus_params_spec`, `weighted_bonus_between` | `SeizeBonus.lean` | `math.rs::get_account_bonus_params` | Computes `max = max_bonus_for_threshold(p)` and `base = min(huD(Σ huv · bonus, C), max)` (`0` when `C = 0`), keeping the collateral-weighted average within the stamped `[lo, hi]` bonus range (`bonus_loop_spec`) |
| `calculate_seizure_proportions_spec` | `SeizeBonus.lean` | `math.rs::calculate_seizure_proportions` | Returns `p = huD(Wc · W, C) ∈ [0, W]` (or `0` when `C = 0`) and `0 ≤ base ≤ max ≤ BPS(BPS − 1)` with `(BPS + max) · p ≤ BPS · W`—discharging the bonus preconditions of `EstDomain` ([controller-estimate.md](controller-estimate.md)) |
| `sz_resolve_withdrawal_val` | `SeizeBasic.lean` | `scaling.rs::resolve_withdrawal` | Value-form withdrawal proof (`0 ≤ paid ≤ amount`, `paid · 10^(27−dec) ≤ ⌊pos · i / R⌋`) used to bound realized protocol fees |

---

## Post-Liquidation Health Factor

<a id="post-liquidation-health-factor"></a><a id="the-post-liquidation-health-factor-in-plain-words"></a><a id="notation"></a>

Let `(C, Wc, D)` be the borrower's pre-liquidation totals from `calculate_account_risk_totals` (`hf = ⌊Wc · W / D⌋`, `p = huD(Wc · W, C)`) and `(Wc', D')` be the totals after applying a credit-mode liquidation plan (subtracting `entry.scaled_amount` from supply positions and burning `resolve_repay` shares from debt positions).

In exact real arithmetic (`hf_preserved_of_rate`), liquidating at any bonus satisfying `(BPS + b) · p ≤ hf · BPS` never lowers `Wc / D`. In fixed-point integer math, ~15 intermediate roundings across valuation, pro-rata shares, and debt burns introduce two tiny bounded allowances in raw WAD (`10⁻¹⁸` USD) units (`K = 10^54`):
* **Debt rounding `Ed / (2K)`:** At most `1.5` raw WAD units plus `3` token-wei per debt leg (`ha_debt_leg`, covering floor debt-share burn and ceiling debt valuation).
* **Collateral rounding `ErrC`:** Covers the half-up seizure budget and proportion, half-up vs. floor collateral valuation, per-leg share/price division slack, and `1` raw WAD unit per supply leg for threshold flooring (`ha_coll_leg`, `ha_huv_weighted`). For normal 6-to-18 decimal assets, `ErrC` is well below `10⁻¹⁵` USD per leg (on `< 3`-decimal assets with `repays_all_debt = true`, whole-unit round-up intentionally seizes up to 1 whole token while clearing all debt so post-HF becomes `i128::MAX`).

| Theorem | File | What it guarantees |
|---|---|---|
| **`health_after_hf_preserving`** | `HealthAfter.lean` | Under the HF-preserving bonus cap `(BPS + b) · p ≤ hf · BPS`, post-liquidation totals satisfy `Wc' · D ≥ Wc · D' − Wc · Ed / (2K) − D · ErrC` (INV-LIQ-02, INV-RISK-02) |
| **`health_after_target`** | `HealthAfter.lean` | On the curve-target branch (`HitsTarget`) when repaying `rep ≥ quote`, post-liquidation totals reach target `T`: `W · Wc' ≥ T · D' − (T · Ed / (2K) + (T − δ + W)/2 + rep/2 + W · ErrC)` |
| **`health_after_executed_plan`** | `HealthAfterPlan.lean` | Connects `normalize_repayment_plan` (`plan_credits_sum`, `sum_regroup`) directly to `calculate_account_risk_totals` before and after execution, proving the `health_after_hf_preserving` bound on the real multi-leg plan |
| **`ha_counterexample`** | `HealthAfter.lean` | Proves the rounding allowance cannot be `0`: on a tight-cap account (1,100 USD collateral at 50% LT, 1,000 USD debt, `hf = 0.55`, `p = 0.50`, exact cap `1000` BPS), repaying `1001` wei budgets `huD(1001 · 1.1) = 1101` wei and nudges `hf` from `0.550000000000000000` to `0.549999999999999999` (`10⁻¹⁸` drop, zero economic profit) |

---

## Findings

1. **Tight `10⁻¹⁸` HF rounding at the exact bonus cap (`ha_counterexample`):** Confirmed non-exploitable (the liquidator pays full value up to 1 wei) and completely captured by `health_after_hf_preserving`.
2. **Bounded half-up steps in collateral seizure (`seized_total_le_budget`):** Four half-up operations per leg (`total_seizure_usd`, `share`, `seizure_for_asset_usd`, and division by `price`) mean seized value can exceed exact `repay × (1 + bonus)` by at most sub-wei dust (`n · (B + W) / (2W)` plus half a token-wei per leg, or 1 whole token on the `< 3`-decimal full-debt close branch documented by INV-LIQ-02).
3. **Every emitted `SeizeEntry` satisfies `LiquidationPlan::validate` (`calculate_seized_collateral_entries`):** Aside from `liquidation_fees < BPS` (which checks the governance-configured input fee rate), every entry check in `LiquidationPlan::validate` holds by construction, as does `scaled_amount ≤ held_shares` (`build_liquidation_plan_seized_le_held`).
4. **Price division overflow bound (`B · W ≤ 2^126 · p`):** `Wad::div(seizure_for_asset_usd, price)` would panic only on a single-leg seizure above `~1.7 · 10^20` tokens, which is unreachable when `B ≲ C` from `estimate_liquidation_amount`.
5. **Seven-decimal residual liquidation at an extreme price:** The [Wasm regression](../../../tests/test-harness/tests/mc1_seven_decimal_residual.rs) executes production controller and pool Wasm with a mock feed pricing one token at $10 million. A 26-base-unit credit liquidation against a 27-unit debt ceiling succeeds, then leaves collateral of `2.466975558660000000` USD, debt of `2.438113594080000000` USD, and HF `0.809470260827905616`. The controller reports the account liquidatable. All 84 tested single-asset offers (1–27 base units and one token, each in transfer and both credit modes) return `InvalidPayments`; bad-debt cleanup rejects the solvent account. This is a reachable liquidation-liveness gap for those calls in the harness, not evidence that shares or tokens are created. The test does not establish that a deployed price aggregator would admit this feed under its configured sanity bounds. At the tested BTC-like price a later transfer liquidation succeeds; at the tested XLM-like price this unhealthy residual does not arise.

---

## Not covered

* **Total correctness of `build_liquidation_plan` end-to-end:** `Plan.lean` proves `seized ≤ held` for every returning plan; spoke-flag loops, HF entry gating, and `LiquidationPlan::validate` pass-through across uninterpreted spoke configs are not proved as a single total-correctness theorem in `ControllerAeneas` (stateful protocol flows are modeled in `SorobanBridge.ControllerHost`).
* **Transfer-mode seizure extra 1-share ceiling:** `HealthAfter` models credit-mode seizure (exact `scaled_amount` subtraction); transfer-mode pool withdrawals burn `⌈amount · 10^(27−dec) · R / i⌉ ≤ Seized + 1` shares.
* **Upper bound against target overshoot and `cap < 0` / `seize_all` health bounds:** `health_after_target` proves the lower bound (`post-HF ≥ target − rounding`); insolvent `seize_all` and `cap < 0` full-debt closes clear debt or collateral rather than targeting an intermediate HF.
* **Universal liquidation liveness:** The Wasm residual regression checks bounded single-debt-asset payment offers, callers, and two credit destinations. No theorem rules out every other payment vector, caller, later price, or later ledger time for that residual.
