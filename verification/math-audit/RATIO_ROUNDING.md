# RatioRounding::checked_scale: exact signed Option proof

Target: immutable `v2.1.0`, [`common/src/math/mod.rs`](../../common/src/math/mod.rs), `RatioRounding::checked_scale`. The verification crate mounts that production file verbatim and reaches the helper through the floor and ceiling wrappers in [`verification/aeneas/src/ratio.rs`](../aeneas/src/ratio.rs). Pinned Charon/Aeneas generated the body in [`RatesAeneas/Funs.lean`](../aeneas/lean/RatesAeneas/Funs.lean).

## Proved result

For every signed `i128` amount `a`, numerator `n`, and denominator `d`:

| Condition | `checked_scale` result |
| --- | --- |
| `d = 0` | `ok None`, before multiplication or division |
| `d ≠ 0`, mathematical `floor(a·n/d)` or `ceil(a·n/d)` fits `i128` | `ok Some(q)` for that exact quotient |
| `d ≠ 0`, quotient outside `i128` | `ok None` |

[`RatioRounding.lean`](../aeneas/lean/RatesAeneas/Proofs/RatioRounding.lean) proves `ratio_checked_scale_zero`, the closed `ratio_checked_scale_floor_total` and `ratio_checked_scale_ceil_total` theorems, and the supporting exact native and widened branch lemmas. The latter use `IScalar.tryMkOpt .I128 q`, whose model is `Some(q)` exactly for `−2^127 ≤ q < 2^127`. The specifications use Aeneas's total `WP.spec`, so they also establish that the generated call returns without a modeled trap or divergence. Signed floor and ceiling are specified by `IsFloor` and `IsCeil`; the closed theorems construct the unique quotient from truncating division plus the sign and remainder correction.

The native proof handles `checked_div(i128::MIN, −1) = None` by showing its mathematical quotient is out of range. Its checked minus-one floor and plus-one ceiling corrections are proved to succeed whenever the exact quotient fits. The widened proof covers `checked_mul = None`, proves the product and all intermediate `I256` operations stay in the host range, then uses the modeled `I256::to_i128` conversion to distinguish `Some` from `None`. Both modes admit negative denominators and zero operands.

Boundary inputs covered by the universal theorems include `a = i128::MIN, n = 1, d = −1` (native `None`); `a = i128::MIN, n = −1, d = −1` (widened `Some(i128::MIN)`); `a = i128::MIN, n = i128::MIN, d = i128::MIN` (widened `Some(i128::MIN)`); and `a = i128::MIN, n = i128::MIN, d = −1` (widened `None`).

## Trust boundary and checks

The proof is source linked to Aeneas extraction of the production helper. Its host `I256` and scalar conversion semantics are modeled in [`RatesAeneas/FunsExternal.lean`](../aeneas/lean/RatesAeneas/FunsExternal.lean), so agreement of that model with the Soroban host remains a trusted assumption. The focused `lake build RatesAeneas.Proofs.RatioRounding` passes with standard axioms only. The repository's `verification/aeneas/run.sh rates` source drift and library gate is the broader extraction check.
