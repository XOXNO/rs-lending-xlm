# Aquarius LP leg-rounding bound at v2.1.0

This analysis uses the immutable `v2.1.0` tree (`72879c0935502441d0ce2f9bcce4468c85d8b3b5`) and its checked-in `configs/{mainnet,testnet}/markets.json`. It concerns the two-coin **constant-product** formula in `common/src/oracle/lp.rs:57-95`, reached through `contracts/price-aggregator/src/providers/aquarius.rs:91-127`. The StableSwap pricer normalizes reserves exactly and does not have this per-leg price-rounding step. This is a source-price bound; it does not prove a Controller account's final collateral or debt calculation.

## Derivation in raw WAD value units

Let `A = reserve_a_RAW × price_a_WAD / 10^decimals_a` and `B` likewise be the **exact rational** USD values of both reserves, measured in raw WAD units. They are nonnegative. Let `a = HU(A)` and `b = HU(B)` be the `i128` values returned by `Wad::try_value_of_token`. On a successful call, `a,b ≤ i128::MAX` and

```text
a − A ≤ 1/2,              b − B ≤ 1/2.
```

Let `S = shares_RAW × 10^(18−share_decimals) > 0` be exact WAD-scaled LP supply, `r = floor(sqrt(a b))`, and `q = floor(2 r WAD / S)` be the returned raw WAD price of one whole LP token. These are precisely the solver and final quotient in `fair_lp_price_wad`. Let `X = q S / WAD` be the rational value assigned to **all** LP shares by that price. The Aquarius provider checks `M = HU(X)` against its configured `min_pool_value_wad = L`. Since `2r` is an integer and `X ≤ 2r`, `M ≤ 2r`. Arithmetic-geometric mean and the two half-up errors give, separately for both full-supply marks,

```text
X ≤ 2r ≤ 2 sqrt(a b) ≤ a+b ≤ A+B+1,
M ≤ 2r ≤ 2 sqrt(a b) ≤ a+b ≤ A+B+1.
```

Thus a successful source read with `M ≥ L` implies that true reserve NAV `T = A+B` obeys `T ≥ L−1`. Either mark on the **full LP supply** can exceed exact reserve NAV by **at most one raw WAD unit**, or `$10^-18`:

```text
X − T ≤ 1,                 M − T ≤ 1.
(X/T) − 1 ≤ 1/(L−1),       (M/T) − 1 ≤ 1/(L−1),  when L > 1.
```

The second ratio uses the provider's rounded pool-value check; the first uses the price actually returned. The `i128` checks matter: a successful read has representable `a`, `b`, `S`, `q`, and `M`; overflow fails rather than invalidating these inequalities. `r` and `2r` use `U256`, so their intermediate size is not restricted to `i128`. The final oracle also requires a positive price within its configured sanity band, whose maximum cannot exceed `10^9 WAD` (`common/src/validation.rs:165-185` and `contracts/price-aggregator/src/engine.rs:153-174`). Those bounds can reject more cases; they are not needed to prove the one-unit cap.

For `n = S/WAD` whole LP tokens, the same statement is `q − T/n ≤ 1/n` in raw WAD price units. This bound compares the mark with reserve NAV. The intended manipulation-resistant fair-value formula has a different baseline, `G = 2 sqrt(A B)`. A pool can be highly imbalanced, so `T` can greatly exceed `G`: the one-unit NAV bound alone does **not** bound the rounding distortion relative to the exact geometric formula.

For that comparison, set `N = i128::MAX`, `h = ceil(L/2)`, and `k = ceil(h²/N)`. Since `M ≥ L` and `M ≤ 2r`, `r ≥ h` and `a b ≥ h²`. Both leg values are at most `N`, hence each is at least `k`. For checked-in floors `k > 1/2`, so `A ≥ a−1/2 > 0`, `B ≥ b−1/2 > 0`, and

```text
X/G ≤ sqrt(a b / (A B))
    ≤ sqrt((a/(a−1/2)) (b/(b−1/2)))
    ≤ k/(k−1/2).
```

The provider's rounded check value `M` obeys the same bound because `M ≤ 2r ≤ 2 sqrt(a b)`. Final square-root and share-price floors only reduce `X`; no assumption about reserve balance enters this result. This is a conservative relative bound against the **exact geometric fair value**, distinct from the much tighter bound against total reserve NAV. A small LP supply can show a large per-token absolute difference; these ratios concern the value of the full share supply. Separate Controller position/index conversions and separately valued accounts are outside this bound.

## Checked-in LP listings and reachability

The checked-in `configs/mainnet/markets.json` has **eight direct `AquariusLp` sources** covered by this bound, all with `asset_decimals = 7`: five have `L = 10^24` raw WAD ($1,000,000), one has `L = 5×10^23` ($500,000), and two have `L = 2×10^23` ($200,000). Two additional `AquariusStableLp` sources have a $1,000,000 floor but use the different stable formula. The one testnet LP source is direct `AquariusLp`, with `L = 2.5×10^21` ($2,500). Substituting `N = 2^127−1` for the direct sources gives:

| Checked-in floor `L` (raw WAD) | Listings | Minimum `k` for either rounded leg | Maximum relative excess over exact `2 sqrt(A B)` |
| --- | ---: | ---: | ---: |
| `2×10^23` | 2 mainnet | 58,774,718 | `< 8.508×10^-9` |
| `5×10^23` | 1 mainnet | 367,341,985 | `< 1.362×10^-9` |
| `10^24` | 5 mainnet | 1,469,367,939 | `< 3.403×10^-10` |
| `2.5×10^21` | 1 testnet | 9,184 | `< 5.445×10^-5` |

The tightest universal mainnet statement from these floors is therefore `X/T−1 ≤ 1/(2×10^23−1)`, about `5×10^-24` against reserve NAV, and `X/G−1 < 8.508×10^-9` against the exact geometric formula. These bounds apply when the checked-in source configurations are actually used and pool/share/decimal attestations succeed. They do not assert that checked-in JSON equals deployed on-chain configuration or bound total protocol exposure at a given collateral amount.

The G-04 example (`A=B=1/2`, `a=b=1`, one raw 18-decimal LP share) produces `q=2 WAD` and `M=2` raw WAD units. It **cannot** pass any checked-in LP minimum: `M=2` is below the smallest listed `L=2.5×10^21`. It also does not match mainnet's 7-decimal LP share configuration, which Aquarius admission checks against the live share token. Consequently that example is a strict lower-bound theorem counterexample, not a reachable read at the checked-in release floors. The geometric bound above addresses imbalanced pools that do pass a floor.

The contract's generic admission rule only requires `L > 0` (`contracts/price-aggregator/src/validation.rs:132-149`). The deployment config validator likewise checks positivity (`configs/script.sh:1508-1524`), not a universal dollar minimum. A future governance listing could choose `L=1` or `2`; the one-unit theorem allowance remains necessary. The LP value and final oracle sanity checks should be retained when evaluating any such change.

## Proof target and disposition

`OracleAeneas` already proves the exact `isqrt`, half-up leg valuation, full constant-product formula, and fail-closed behavior (`verification/aeneas/lean/OracleAeneas/Proofs/{Isqrt,Fp,Lp}.lean`). Useful strengthenings are `M ≤ A+B+1` and `X/G ≤ k/(k−1/2)` under a successful Aquarius read and floor check. These require linking the extracted LP function to the provider's final `M` check; they are not currently endpoint theorems. **Disposition of G-04:** close the one-raw-unit example as unreachable under checked-in v2.1.0 floors. Retain the formula-level rounding allowance and geometric relative bound, plus a future-configuration check. Their economic impact at a given collateral amount requires separate exposure and Controller-path analysis.
