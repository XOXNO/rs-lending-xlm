# Math audit findings and evidence (in progress)

Release target: immutable `v2.1.0` (`72879c0935502441d0ce2f9bcce4468c85d8b3b5`).
Remediation candidate: the separate working tree at `14eebb77` plus uncommitted changes.
The two states must not be conflated.

| Rank under admitted source-valid settings | Finding | Release evidence | Checked-in mainnet disposition |
| --- | --- | --- | --- |
| Conditional High | F-01 full seizure | Public tag loss reproduction | User excludes expensive low-decimal debt units as governance policy; five-leg unit tolerance ≤ $0.006000332. |
| Conditional High | F-02 target and aggregate overflow | Public tag target-HF and collateral-sum traps | Checked-in oracle bands and five-position limit bound even `10×` target debt below 1.5% of `i128::MAX`; live state unknown. |
| Low per call | F-03 repayment/refund/full-close dust | Three public tag reproductions | ≤ $0.003 per affected native unit and ≤ $0.006000332 for five legs per call; cumulative effects unbounded here. |
| Policy decision | G-05 sparse TWAP | Tag provider test and focused public borrow harness | Intentional gapped-window behavior; actual-sample quorum unspecified. |
| Open rate edge | LOW-01 utilization zero on rounded supply | Source algebra only | Ordinary-exit conditional capped loan ≤ $0.1497; liquidation exit and public reachability open. |

## F-01 — Insolvent full-seizure tolerance can be large in USD outside listing policy

**Status:** confirmed through the public liquidation path on immutable
`v2.1.0`; bounded remediation passes the same path and its Controller proof
gate. **Severity is conditional on governance listing an expensive native
debt unit: High in that admitted generic configuration, bounded dust under
the agreed listing policy.** The user has ruled that listing class out of the intended
governance domain. The checked-in mainnet five-leg allowance is at most
**$0.006000332**; see [LISTING_DOMAIN.md](LISTING_DOMAIN.md).

At `v2.1.0`, `normalize_repayment_plan` permits `seize_all` when credited
repayment plus one native unit per repaid debt leg reaches the collateral-backed
quote (`contracts/controller/src/positions/liquidation/math.rs:221-224`).
`calculate_seized_collateral` then takes all held collateral shares
(`math.rs:426-430`), even if the native debt unit is expensive. The accepted
oracle price and market-decimal limits allow a 3-decimal debt asset at
$1,000,000,000 per whole token, making one native unit worth $1,000,000.

A source-level valid snapshot with $2,000,000 debt, $1,990,000 collateral,
5% base bonus and $1,000,000 repayment has a collateral-backed quote of
`floor(1,990,000 / 1.05) = $1,895,238.095…`. The tag's one-unit allowance
marks the plan `seize_all`, awarding $1,990,000 of collateral for that
$1,000,000 repayment. The targeted controller test failed on the tag-equivalent
source before the patch; after the patch it awards $1,050,000.

The checked-in mainnet configuration's borrowable assets have at most $0.003
per native unit and at most five debt positions, so its aggregate unit
allowance stays below $0.006001. This is repository configuration evidence,
not evidence of the live deployment or future governance settings. The
unrestricted formula permits much larger values, while the agreed governance
assumption excludes them; source validation does not encode that assumption.

**Public-path reproduction.** A legal 3-decimal debt market priced at
$990,000,000 per token, with $1,970,000 collateral and $1,980,000 debt,
accepts repayment of one raw debt unit ($990,000). Exact rational arithmetic
gives collateral-backed quote `39,400,000 / 21` USD, while the tag's
`$990,000` one-unit allowance makes `seize_all = true`. Full collateral
seizure is $1,970,000, $930,500 above repayment plus the 5% base bonus.
The focused `test-harness` public `liquidate` run on the tag transferred
`1,852,400.000000159998119390` USD WAD to the liquidator after protocol fees,
far above the $1,039,500 gross bonus-backed value. The same test passes on
the remediation tree and on the clean tag with only the cap patch applied.
The test is retained in
`tests/test-harness/tests/controller/liquidation_mixed_decimal.rs`; the
temporary copy was removed from the release checkout, which is clean.

**Remediation candidate:** cap the aggregate full-seizure quote shortfall at
`$0.01` while retaining the one-native-unit bound when smaller. A focused
source-level invariant test, 104 Controller liquidation math tests, and the
whole-unit liquidation property test pass. The latter preserves a regression
seed for the strict-zero-tolerance liveness edge. The current Lean controller
extraction was regenerated. `RepayPlan.lean` now proves that a `seize_all`
quote gap is at most `min(one-unit value, $0.01)` under its arithmetic
premises, and the ControllerAeneas and MathBindings gates pass. This does not
prove the complete public token/storage transition. The cap's economic
tolerance and exact deployed configuration still need release sign-off. The
cap is inactive at all checked-in mainnet listing ceilings, so it is defense
in depth under the governance assumption.

## F-02 — Valid generic settings can overflow Controller risk and liquidation

**Status:** both overflow sites confirmed through focused authenticated public
replays on the immutable tag; the target-HF site also has a direct unit
witness. The aggregate replay demonstrates collateral-sum and separate
borrow-total-view debt-sum traps. The combined risk-total path aborts in its
collateral loop before reaching its debt loop.
Both overflow formulas are present at `v1.1.0` and persist at `v2.1.0`.
`liquidation_at_target` multiplies target HF by USD debt before applying its
repayment cap. At `target_hf = 10 WAD`, `D = 2×10^37 WAD`, and an unhealthy
collateral-backed snapshot, the product exceeds `i128::MAX`. Separately,
portfolio risk totals use checked `i128` sums across up to five market legs;
per-market Ray ceilings do not imply an account-wide USD sum fits. The Lean
estimation and totals theorems assume smaller debt or aggregate-fit premises
that exclude the examples. See [OVERFLOW_TRIAGE.md](OVERFLOW_TRIAGE.md).

**Severity:** High denial under the reproduced generic governance settings;
unsubstantiated for checked-in mainnet. The checked-in mainnet price ceilings
and five-position limit yield a loose worst-case `10×` product below 1.5% of
`i128::MAX`, so the supplied report does not establish a currently admitted
mainnet exploit. The public witness uses 18-decimal assets, so the user's
low-decimal high-price listing exclusion is not its safety premise. A
different future oracle price band could admit the trap
without changing the numeric validators. A robust fix needs wide arithmetic
through the capped quotient and explicit aggregate USD headroom, or equivalent
overflow-safe inequalities. [OVERFLOW_TRIAGE.md](OVERFLOW_TRIAGE.md) derives a
conservative uniform `$20 million` oracle-price ceiling as one possible
configuration invariant under the per-market value and position-total links;
the release does not enforce it. The generic-configuration public sequence is
recorded in [OVERFLOW_TRIAGE.md](OVERFLOW_TRIAGE.md); deployed settings and
exposure were not verified.

## F-03 — Liquidation dust and transfer estimate mismatches

**Status:** three real tag source paths, reproduced by three focused public
liquidation tests on the release tag. Their checked-in listing-domain effect
is Low per call; larger economic severity requires future expensive native
units or a cumulative-loss construction.
The coarse-unit zero-credit path follows a `v2.1.0` full-cap valuation change;
the other two rounding branches predate `v1.1.0`.
A full debt-cap payment can retain a positive token leg with zero stored USD
value and no refund; a pro-rata collateral leg of at least three decimals can
floor to zero without returning its omitted backing; and a full-close seizure
can estimate one native unit more than Pool transfers. These affect liquidator
cost or estimate accuracy and can leave fractional collateral claims burned
for zero token payout. See [LIQUIDATION_DUST_TRIAGE.md](LIQUIDATION_DUST_TRIAGE.md)
for the exact branches, public tests and remaining deployed-state assumptions.
At checked-in mainnet price ceilings, each affected unit is at most $0.003
and the conservative five-leg **per-call** total is $0.006000332. This bound
does not cover repeated calls or future expensive-unit listings.

## G-01 — Lean arithmetic is conditional on production links

The `v2.1.0` repayment-plan theorem proves only `seize_all → insolvent`;
its health-after theorem assumes `seize_all = false`. Full-close receipt
application and several storage, price, transfer and Pool calls are modeled or
opaque. The release tag's Lean results are valid conditional arithmetic
evidence, not a proof of all public liquidation state transitions. See
`verification/aeneas/lean/ControllerAeneas/Proofs/{RepayPlan,HealthAfterPlan,Apply}.lean`
and `ControllerAeneas/FunsExternal.lean`.

## G-02 — Known bad-debt index-floor loss-allocation exception

`contracts/pool/src/interest.rs:87-103` clamps the supply index to `RAY/1000`.
A larger required write-down can leave supplier claims above cash plus
remaining debt. Fresh supply is blocked by the backing gate; existing cash can
still be withdrawn in transaction order. This behavior predates `v1.1.0` and
the Pool Lean structural invariant does not assert economic backing. It is an
**explicit accepted trade-off** in release [ADR-0012](../../docs/explanation/decisions.md)
and the [threat model](../../docs/explanation/threat-model.md): displayed
claims are not guaranteed pro-rata cash payout, and recapitalization fills the
measured shortfall without restoring the index.

A public Controller reproduction on the tag confirms the floor is reachable
at 95% maximum utilization after three severe, owner-authorized defaults. With
100,000 initial USDC claims and 95%, 95%, then 95% of the remaining claims
borrowed and socialized, the index moves through `0.05`, `0.0025`, then a
desired `0.000125` RAY that clamps to `0.001` RAY. The final state displays
100 USDC claims against 12.5 cash; one supplier can withdraw that cash before
the other. The test used mocked prices moving within a fixed mainnet-like XLM
sanity band; it does not establish that live feeds would follow the sequence.
See [BAD_DEBT_FLOOR.md](BAD_DEBT_FLOOR.md) for the exact state table and
authorization conditions. This is a market-loss allocation exception, not a
full-backing guarantee after cleanup.

## G-03 — Growth headroom proof is weaker than its rationale on the tag

`common/src/constants/pool.rs:35-38` says one year at the maximum rate grows
debt by less than 8×. Exact evaluation of the current recurrence at the
validated maximum gives `7.387301587301587297324713016 RAY`. The existing
`PoolAeneas/Proofs/Compound.lean` theorem gives only a 21 RAY upper bound on
a broader domain. [HEADROOM_BOUND.md](HEADROOM_BOUND.md) now gives an exact
source-level integer proof of `< 8 RAY`, including the subsequent index and
debt-value rounding. A new focused Lean theorem in the remediation checkout
proves the extracted compound factor `< 8 RAY` from the validated annual-rate
and one-year chunk bounds. A further compiled theorem composes an
entry-admitted position with compound growth, index rounding/capping and debt
valuation and proves the resulting raw RAY token value stays below
`MAX_MARKET_VALUE_RAY`. Public parameter binding remains a proof gap. This
per-market token-value result does not bound aggregate USD debt; it does not
rule out the separately triaged target-health-factor overflow.

## G-04 — Peripheral rounding edge is dust-sized on its stated input

`common/src/oracle/lp.rs:93` rounds each reserve value half up before taking
the geometric mean. One raw unit in each 18-decimal reserve at a `0.5 WAD`
price, with one raw 18-decimal LP share, gives a reported 2 WAD raw-unit price
against 1 WAD raw-unit exact redemption value. The absolute difference is
`$10^-18`. [LP_ROUNDING_BOUND.md](LP_ROUNDING_BOUND.md) proves the example
cannot pass any checked-in LP liquidity minimum. Across admitted mainnet LP
sources, the full-supply mark exceeds exact reserve NAV by at most one raw WAD
unit and exceeds the exact geometric fair-value formula by less than
`8.508×10^-9` relative. A strict never-overvalue theorem still needs a
rounding allowance, and future listings with a lower minimum need review.

## G-05 — Sparse Reflector TWAP is a policy interpretation

The tag accepts two observations whose timestamps span a configured
`Twap(3)` window; its provider test explicitly expects a gapped history to
succeed, and a focused public borrow harness test passes. The upstream
Reflector interface can return sparse records. The sparse acceptance predates
`v1.1.0`. This is a confirmed behavior, but it is not a proven violation
until governance defines `Twap(3)` as a quorum of three *actual* samples
instead of a time window that permits gaps. Two-source tolerance and price
sanity still apply. The configured deployed Reflector revision and a live
sparse occurrence were not verified; see [TWAP_TRIAGE.md](TWAP_TRIAGE.md).

## Remaining release checks

- Retain the targeted G-02 public regression and record the owner, oracle-band
  and timing assumptions beside ADR-0012.
- Decide whether to retain the $0.01 cap as defense in depth under the
  governance listing assumption; the checked-in listing domain is below it.
- The candidate now has an exact signed `RatioRounding` Lean `Option` theorem
  over both native and widened branches. Retain the Soroban host-model fidelity
  assumption and bind the new market-value headroom theorem to public
  parameter validation if used as release proof.
- Reconcile the supplied report's overflow, liquidation dust and sparse TWAP
  leads in [ATTACHED_REPORT_TRIAGE.md](ATTACHED_REPORT_TRIAGE.md) before the
  final severity ranking and release verdict.
- Reconcile the checked-in configurations with live deployment and retain the
  recorded token, Pool, storage and rollback proof boundaries as explicit
  assumptions for release sign-off.
