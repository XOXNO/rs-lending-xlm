# Supply-cap saturation: effective bound at v2.1.0

`calculate_scaled_cap` converts an asset-unit cap `U` to RAY `A`, then divides
by the supply index `I` with saturation at `i128::MAX`. The release invariants
correctly note that this can make the **spoke cap comparison** tautological
after a severe supply-index write-down. This note checks whether an accepted
new supply can nevertheless exceed the asset-unit cap.

Let `R = 10^27`, `M = i128::MAX`, `E = (M−R)/8` (the Pool entry ceiling), and
`F = R/1000` (the supply-index floor). Let `A = U·10^(27−d)` be the exact RAY
value of an admitted cap with token decimals `d ≤ 18`. On a successful new
supply, Pool's entry guard requires the resulting total supplied shares
`S ≤ E` and uses the same returned index `I ≥ F` as the Controller cap check.
If the converted cap saturates, its exact quotient exceeds `M`:

```
A·R/I > M,  hence  A − S·I/R > (M−S)·I/R
                            ≥ (M−E)/1000 > 1.
```

The Pool's half-up supplied value `V` is at most `S·I/R + 1/2`, so `V < A`.
Converting `V` down to asset units cannot exceed `U`. Thus **the saturated
spoke comparison itself fails open, but the Pool's share-count entry ceiling
is already stricter than that cap** on any accepted same-index entry. Borrow
caps cannot saturate because the borrow index is at least `R` and admitted
caps have `A ≤ E < M`. The literal cap's enforcement is therefore redundant
in the saturation domain, under the stated Pool/Controller index and market
state correspondence.

This is a source-level algebraic disposition, not a composed Lean theorem of
the public entrypoint. A stale or inconsistent index handed from Pool to
Controller would invalidate the same-index premise; that link remains in
[PROOF_BOUNDARIES.md](PROOF_BOUNDARIES.md). Sources:
[`calculate_scaled_cap`](../../common/src/rates/scaling.rs),
[`enforce_spoke_cap`](../../contracts/controller/src/spoke_usage.rs),
[`fits_entry_ceiling`](../../contracts/pool/src/guards.rs),
[`max_cap_for_decimals`](../../common/src/validation.rs), and
[`INV-HALT-03`](../../docs/reference/invariants.md).
