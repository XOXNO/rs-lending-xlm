# G-01: full-seizure value bound and correspondence obligations

This derives the strongest bound supported by the current arithmetic evidence for the **remediation candidate**. It is conditional on successful execution, the same positive prices and supply indexes at planning and application, and the extracted functions' stated domains. It does not claim that public token, Pool, storage, or rollback effects are formally verified.

## Units and the quote gate

Let `W = 10^18`, `R = 10^27`, and `K = 10^9`. All USD quantities below are **WAD raw integers** unless called exact rational values. Let `P` be the final plan's `repay_usd`, `M` the USD credited from measured receipts, `C` the risk snapshot's `total_collateral`, `b` the bonus in BPS, `F = W + b·10^14`, and `U` the sum of one native debt unit's USD value over retained repayment legs. The candidate's allowance is `δ = min(U, 10^16)` ($0.01); the immutable tag uses `δ = U`.

For `seize_all`, the strengthened `NormSpec` proves insolvency, `P > 0`, and `q ≤ P + δ`, where `q` is the curve repayment quote ([RepayPlan.lean](../aeneas/lean/ControllerAeneas/Proofs/RepayPlan.lean), `NormSpec` and `NormSpec.seize_all_measured_quote_coverage`). In the positive seizure-proportion insolvent branch, source computes `q = floor(C·W/F)` and `b = base` ([curve.rs](../../contracts/controller/src/positions/liquidation/curve.rs), `estimate_liquidation_amount`). Hence

```
C·W < (q + 1)·F ≤ (P + δ + 1)·F.                 (1)
```

The `+1` is one **WAD raw unit** from flooring the quote. In [LiquidationVertical.lean](../aeneas/lean/ControllerAeneas/Proofs/LiquidationVertical.lean), `liquidation_insolvent_quote_floor` derives the exact floor from the Aeneas estimate, and `liquidation_seize_all_collateral_bound` composes it with the quote coverage proof. The latter establishes the outer inequality of (1) with `P = M` under `NormSpec`, `EstDomain`, positive seizure proportion and health below one. The zero-proportion case and deriving all of these premises from the public endpoint remain open.

## Gross seized shares, including value rounding

For each supplied collateral leg `j`, let `s_j` be held scaled RAY shares, `i_j` its supply index, `p_j > 0` its WAD price, and `d_j` its token decimals. The risk total adds `V_j = huD(huD(huD(s_j·i_j,R),K)·p_j,W)`, so `C = Σ V_j` ([totals.rs](../../contracts/controller/src/risk/totals.rs), `calculate_account_risk_totals_body`; [Totals.lean](../aeneas/lean/ControllerAeneas/Proofs/Totals.lean), `huv`). In the `seize_all` branch, every emitted leg uses exactly its held shares; a leg whose request rounds to zero is skipped ([math.rs](../../contracts/controller/src/positions/liquidation/math.rs), `calculate_seized_collateral`). Thus the exact rational gross seized-share USD value

```
S = Σ(emitted j) s_j·i_j·p_j / (R·K·W)
```

is at most the exact value of all held shares `E`. Applying the three half-up inequalities per leg gives the conservative, decimal-independent bound

```
E ≤ C + ε,
ε = n/2 + Σ(all j) p_j·(K+1)/(2·K·W),          (2)
```

where `n` counts supply legs, and `ε` is in WAD raw units. Equivalently, without fractions: `2·R·K·W·E ≤ 2·R·K·W·C + n·R·K·W + R·(K+1)·Σp_j`. The terms are at most half a WAD raw USD unit, half a WAD raw asset unit at price, and half a RAY raw asset unit at price **per leg**. [Totals.lean](../aeneas/lean/ControllerAeneas/Proofs/Totals.lean) proves the per-leg bound as `exact_le_half_up_with_rounding`. [SeizeLeg.lean](../aeneas/lean/ControllerAeneas/Proofs/SeizeLeg.lean) proves the bounds on the emitted shares. [SeizeBudget.lean](../aeneas/lean/ControllerAeneas/Proofs/SeizeBudget.lean) covers the partial-seizure budget.

If the measured credit is complete (`M = P`), combining (1) and (2) yields

```
S < (M + δ + 1)·F/W + ε.                         (3)
```

The theorem `liquidation_seize_all_share_value_bound` proves (3) for the emitted legs of the extracted seizure model under the premises of (1) and the shared valuation context. This gross **share-value** bound permits an excess over `M·F/W` of less than `(δ+1)·F/W + ε`. The bonus scales the quote gap, and the collateral valuation adds its own rounding. On the checked-in [mainnet market](../../configs/mainnet/markets.json) and [spoke](../../configs/mainnet/spokes.json) configurations, using [the five-position limit](../../common/src/constants/shared.rs), the five-leg maximum `U` is $0.006000332, so `δ=U` and the candidate cent cap is inactive for those listed assets. That conclusion depends on the listed prices, decimals, and maximum debt-leg count remaining within those bounds. The user-provided policy that high-price, low-decimal debt assets will never be listed is a governance assumption outside the source validation rules.

## Measured underdelivery and actual Pool/credit effects

The Controller credits each debt leg at most its planned USD and floors a short receipt proportionally ([apply.rs](../../contracts/controller/src/positions/liquidation/apply.rs), `apply_liquidation_repayments`). With `0 ≤ M < P`, `scale_seizures_to_received` floors both seizure shares and requested token units by `M/P`; a short receipt on a seized collateral leg below three decimals aborts ([math.rs](../../contracts/controller/src/positions/liquidation/math.rs), `scale_seizures_to_received`). `ScaledEntry.proportional` in [Seizure.lean](../aeneas/lean/ControllerAeneas/Proofs/Seizure.lean) proves the per-entry integer bounds. For a successful scaled branch, the exact seized-share value satisfies the stronger conditional bound

```
S_M ≤ (M/P)·S ≤ (M/P)·(C+ε)
    ≤ (M/P)·((P+δ+1)·F/W + ε).                   (4)
```

The last inequality is strict when `M > 0`; at `M = 0`, both sides can be zero.

In transfer mode, a full close requests the half-up held token amount, but Pool `resolve_withdrawal` pays the **floor** held token amount, and the protocol fee lowers the net transfer ([scaling.rs](../../common/src/rates/scaling.rs), `resolve_withdrawal`; [withdraw.rs](../../contracts/pool/src/ops/withdraw.rs), `accounting`). For a scaled partial close, the Controller additionally caps its requested amount by the floor token value of the scaled shares. At a *shared* index and price, gross tokens actually paid by Pool have exact USD value no greater than the corresponding seized shares, so (3) or (4) also bounds gross transferred USD. In credit mode, the liquidated account loses the recorded seized shares; receiver shares are net of a fee reclassified as Pool revenue ([apply.rs](../../contracts/controller/src/positions/liquidation/apply.rs), `apply_liquidation_share_credit`). Gross debited-share value obeys (3) or (4).

The extracted proofs represent token receipt and Pool repayment or withdrawal using stand-ins or external calls. The remaining composition must link the full- and short-receipt share bounds to concrete Pool token and share transitions. This requires proving the planning and settlement indexes agree, Pool's gross withdrawal follows the floor formula, measured receipts back the debt burned, and failed multi-leg calls roll back atomically.
