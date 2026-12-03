# SYN-HIGH-02 overflow triage at v2.1.0

Source of truth: immutable `v2.1.0` (`72879c0935502441d0ce2f9bcce4468c85d8b3b5`). Targeted public Controller/Pool regressions below confirm both the target-HF multiplication overflow and the collateral aggregate-total overflow under valid generic configurations. The pasted report's `10^27` WAD price is the **protocol-wide permitted maximum**, not a price admitted by the checked-in mainnet or testnet market bands. Deployed on-chain settings were not read.

## 1. Target-HF multiplication: real source-domain overflow

`contracts/controller/src/positions/liquidation/curve.rs:192-208` computes `target_hf.mul(env, snap.total_debt)` **before** its `target_hf <= denom_term` and `target_debt <= weighted_collateral` branches and before the repayment is clamped to collateral backing and total debt. `Wad::mul` returns `HU(target_hf_RAW × debt_WAD / WAD)` in `i128`, throwing `MathOverflow` when the quotient exceeds `i128::MAX = 170141183460469231731687303715884105727`. With the validated `target_hf = 10 WAD`, debt `D = 2×10^37` raw WAD gives `target_debt = 2×10^38`, so the function traps. The debt value itself fits `i128` and is below a single market's entry ceiling `MAX_MARKET_ENTRY_RAY ≈ 2.1268×10^37` **when** its asset has 18 decimals, its borrow index is `RAY`, and its price is `10^27 WAD` ($1 billion per token). `common/src/validation.rs` permits both `target_hf = 10 WAD` and an oracle sanity maximum of `10^27 WAD`.

The earlier source-level snapshot witness remains valid: `D=2×10^37`, `C=2.2×10^37`, weighted collateral `Wc=1.98×10^37`, seizure proportion `p=0.9 WAD`, and `HF=0.99 WAD` reach the multiplication after the preliminary computations fit. More strongly, a public-path regression now creates a valid **generic configuration** and reaches the same trap without writing account or Pool storage directly:

1. Three 18-decimal markets start at `$950,000,000` per token. A governed single-source oracle band of `$810,000,000–$990,000,000` for each collateral market is within the protocol-wide price maximum and exactly the allowed 1,000 BPS single-source half-width. Governance sets the spoke target HF to its validated maximum, `10 WAD`, and each listing cap to `max_cap_for_decimals(18) = floor(MAX_MARKET_ENTRY_RAY/10^9)` native units. Collateral risk parameters are 87% LTV, 90% liquidation threshold, and 5% base bonus, satisfying validation. The harness mocks signatures while executing the governance and user-facing contract calls.
2. BOB publicly supplies `21.1 billion` debt-market tokens; ALICE publicly supplies `12 billion` tokens in each collateral market and borrows `20 billion` debt-market tokens. Each market's raw RAY supplied/borrowed total stays below the entry ceiling `E ≈ 2.1268×10^37`: the largest is BOB's `2.11×10^37`. The debt Pool's utilization is `20/21.1 ≈ 94.79%`, below the validated 95% maximum, with sufficient reserves. ALICE's initial USD collateral is `2.28×10^37` raw WAD; its LTV-weighted value is `1.9836×10^37`, above its debt `D=1.9×10^37`, so the public borrow succeeds and the account is healthy. All three positions fit the five-position limits.
3. Both collateral prices move to `$840,000,000`, still inside the governed band. Collateral becomes `C=2.016×10^37` raw WAD, above `D`, while weighted collateral is `1.8144×10^37`, below `D`; the account is liquidatable and collateral-backed. A positive public liquidation request reaches `target_hf.mul(D)`: the mathematical result is `1.9×10^38 > i128::MAX`, and the call returns `MathOverflow` before repayment or seizure. The offered amount and expected close size cannot prevent the early multiplication.

The retained regression is `tests/test-harness/tests/controller/target_hf_overflow_public.rs::public_liquidation_reaches_target_hf_multiplication_overflow`. Its single focused `cargo test -p test-harness --test controller public_liquidation_reaches_target_hf_multiplication_overflow -- --nocapture` passed in the candidate checkout and in a disposable detached `v2.1.0` checkout (`/tmp/math-audit-h02-v210`) using release-tag Pool/position-NFT WASMs; the immutable release worktree was untouched. The result establishes a reachable **generic valid-configuration** public denial, not that those price bands or exposure are deployed.

A focused lower-level witness also exists in `contracts/controller/tests/positions/liquidation_curve.rs::target_hf_quote_overflows_before_repayment_cap`. It checks the branch conditions, fitting preliminary values and `target.try_mul(D) == None`, then expects `Error(Contract, #33)` (`MathOverflow`) from `liquidation_at_target`. Its focused candidate and release-tag runs passed before the public replay above.

The Lean `ControllerAeneas/Proofs/Estimate.lean` domain assumes `snap.total_debt ≤ 10^36` (`EstDomain.Dmax`), excluding this case. Its theorem is sound under that explicit premise; no release proof found derives the premise from protocol admission or accrued market state. A fix must handle the *comparison and capped quotient* in a wider domain or use overflow-safe inequalities: widening only `target_hf × D` but narrowing the numerator before the final `min` can still trap.

## 2. Multi-market totals: public accrued collateral overflow

`contracts/controller/src/risk/totals.rs:41-61,170-207` values each supply or debt leg in WAD, then `checked_add`s the results into `i128` totals. The account may hold five supply and five debt positions (`POSITION_LIMIT_MAX=5`), while `MAX_MARKET_VALUE_RAY = i128::MAX−RAY` limits each **market** independently. It is not an account-wide USD cap. A two-market public replay reaches the collateral `checked_add` overflow with every individual market and position value representable:

1. Governance lists two 18-decimal assets with a `$990,000,000` per-token oracle price, 90% LTV, 95% liquidation threshold, 5% liquidation bonus, and supply/borrow caps of `max_cap_for_decimals(18)`. Their single-source oracle bands remain below the protocol-wide `$1 billion` maximum. Both markets have a valid flat `1.99 RAY` annual base rate, `2 RAY` max rate, and zero slopes.
2. ALICE publicly supplies `20 billion` tokens and borrows `15 billion` tokens in **each** market. Initial supplied/borrowed values are `2×10^37` and `1.5×10^37` raw RAY per market, below the entry ceiling `E≈2.1268×10^37`. Utilization is 75%, below the 95% maximum. Initial collateral is `3.96×10^37` raw USD WAD, debt is `2.97×10^37`, and 90%-weighted collateral is `3.564×10^37`, so both borrows succeed and the account is healthy. Two positions fit the five-position limits.
3. After one year, public index updates accrue both markets. Each Pool's total supplied RAY value remains at or below `MAX_MARKET_VALUE_RAY`. Each ALICE collateral **and debt** position's half-up USD WAD value remains below `i128::MAX` but exceeds `i128::MAX/2`. Each pair therefore exceeds `i128::MAX`. Public `get_total_collateral_usd` and `liquidate` return `MathOverflow` at collateral aggregation, before health-factor or liquidation planning. The separate public `get_total_borrow_usd` view returns `MathOverflow` at the debt sum's `checked_add` (`sum_debt_usd_loaded`). The risk-total function's ceiling-rounded debt sum is not executed in this test because its collateral loop aborts first.

The retained regression is `tests/test-harness/tests/controller/multi_market_totals_overflow_public.rs::public_two_market_accrual_overflows_account_collateral_total`. Its single focused `cargo test -p test-harness --test controller public_two_market_accrual_overflows_account_collateral_total -- --nocapture` passed in the candidate checkout and in a disposable detached `v2.1.0` checkout using release-tag Pool/position-NFT WASMs, including both public total views. The harness mocks signatures while executing governance and user-facing contract calls; it does not write account or Pool storage directly. The immutable release worktree was untouched.

The Lean `ControllerAeneas/Proofs/Totals.lean` theorem explicitly assumes that the ceiling-valued supply legs and debt legs **each sum below `2^127`** (`hsfit`, `hbfit`). Those fit hypotheses are not established by the five-position limit or per-market cap at the protocol-wide maximum price. The public replay falsifies the missing aggregate-fit premise for collateral under generic valid configuration; it does not falsify the conditional Lean theorem.

## 3. Checked-in configuration bound

The largest `max_sanity_price_wad` among checked-in market assets is `3×10^23 WAD` ($300,000) on mainnet and `9.3×10^22 WAD` ($93,000) on testnet. Checked-in spoke `target_hf` values are at most `1.15 WAD` on either network. For a deliberately loose mainnet bound, let `V = MAX_MARKET_VALUE_RAY+1`, allowing a one-RAY ceil difference between a position and a half-up market total, and let

```text
U = ceil(ceil(V / 10^9) × (3×10^23) / WAD)
  = 51042355037840769519506191114800000 raw WAD per market.
```

If each account position is bounded by its Pool market total, **five** legs at this maximum give `5U = 255211775189203847597530955574000000`, only `0.15%` of `i128::MAX`. Even changing the target to the protocol-wide maximum `10 WAD` while retaining these checked-in price bands gives `10×5U ≈ 1.5%` of `i128::MAX`. Hence neither cited overflow follows from any account built under those price bands and the intended per-market value ceiling, including accrued markets; checked-in borrow/supply caps only tighten the bound. The checked-in files do not prove the live registry is identical, and a governance price-band change could invalidate this conclusion.

## Verdict and end check

A simple conservative **configuration-domain** alternative is available if
governance wants to rule out both overflow sites without widening account
totals. Let `V = MAX_MARKET_VALUE_RAY + 1`, let
`T = ceil(V / 10^9)` raw WAD token value, and let `P` be a uniform maximum
oracle price in raw WAD. Each position then has USD value at most
`U(P) = ceil(T × P / WAD)` under the per-market value ceiling and the
Pool/Controller position-total link. At five positions per side and target HF
at most `10 WAD`, the sufficient condition is `50 × U(P) ≤ i128::MAX`.
Choosing `P = 20,000,000 WAD` satisfies it:

```text
50 × U(P) = 170141183459469231731687303716000000000
i128::MAX   = 170141183460469231731687303715884105727
```

This is a proposed governance/configuration invariant, **not** a check in
`v2.1.0`; its proof still needs the position-total and price-band bindings.
A lower policy ceiling leaves more margin. Widening the target computation
and explicitly bounding or widening aggregate USD totals is the code-level
alternative.

**Both public denials are confirmed under valid generic configurations; neither is established as reachable under checked-in mainnet/testnet settings.** The target-HF site is reproduced through governed configuration, public supply and borrow, a valid in-band price decline, and a public liquidation request. The aggregate-total collateral site is reproduced through two public market positions and one year of public accrual. The Lean fit premises do not cover either large-value case. Whether either is deployed requires live oracle, spoke and market exposure data; the checked-in bands make both arithmetic overflows unreachable under the stated Pool/account reconciliation assumptions. A robust fix must handle target-HF comparison and capped quotient in a wider domain, and give account-wide USD totals explicit headroom or safe wide accumulation.
