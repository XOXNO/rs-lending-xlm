# v1.1.0 to v2.1.0 math accounting audit: current verdict

**Release verdict: source-permitted generic configurations are unsafe;
checked-in-mainnet sign-off remains conditional.** F-01 permits large-loss
full seizure with an expensive low-decimal debt unit. The user excludes that
listing class as a governance assumption; the checked-in mainnet five-leg
native-unit allowance is at most **$0.006000332**. F-02 permits a public
liquidation `MathOverflow` with high-priced **18-decimal** assets and a valid
target HF, so the low-decimal exclusion does not cover it. The checked-in
price bands bound both overflow sites below `i128::MAX`, but live settings and
future governance were not verified. The later report's dust, TWAP and Low
leads are reconciled in [ATTACHED_REPORT_TRIAGE.md](ATTACHED_REPORT_TRIAGE.md);
the tiny-share utilization path and deployed-state correspondence remain open.
The immutable release tag was audited at `72879c0935502441d0ce2f9bcce4468c85d8b3b5`
against `v1.1.0` at `a2486b255b974ef8432ce44de014931f51552f4b`.
The separate main checkout at `14eebb77` plus uncommitted changes is a
remediation candidate, not evidence that the tag passes.

## Coverage and audit lanes

| Target | Evidence produced | Disposition |
| --- | --- | --- |
| Core RAW/RAY/WAD/BPS math and rates | [CORE_MATRIX.md](CORE_MATRIX.md): 130 production functions in changed math/rates modules, with units, domain, rounding/failure, caller and Lean status. | No concrete core primitive counterexample found. The tag has only primitive-level `RatioRounding` coverage; the candidate now has an exact signed `Option` theorem over the extracted helper, conditional on host-model fidelity. |
| Pool accounting and public flows | [POOL_FLOWS.md](POOL_FLOWS.md): 13 flow groups, cash/shares/index/token deltas and proof boundaries. | Directed mint/burn rounding is conservative under admitted state. The bad-debt supply-index floor may leave an economic backing deficit (G-02). |
| Controller risk, LTV, health and liquidation | [CONTROLLER_FLOWS.md](CONTROLLER_FLOWS.md): risk valuation and 13 public flow groups. [FINDINGS.md](FINDINGS.md) records the confirmed full-seizure counterexample. | Borrow risk totals round collateral down and debt up at the decisive gates. [OVERFLOW_TRIAGE.md](OVERFLOW_TRIAGE.md) confirms source-permitted target and aggregate overflow, while checked-in price bands stay below both thresholds. [LIQUIDATION_DUST_TRIAGE.md](LIQUIDATION_DUST_TRIAGE.md) bounds three other source mismatches to native-unit dust under checked-in listings. |
| Oracle, swaps and peripheral math | [PERIPHERAL_MATRIX.md](PERIPHERAL_MATRIX.md): feed normalization, LP/stable LP, aggregation, reverse swaps, fees, curator and DeFindex. | The LP dust example fails checked-in minimums and its remaining relative error is quantified in [LP_ROUNDING_BOUND.md](LP_ROUNDING_BOUND.md). [TWAP_TRIAGE.md](TWAP_TRIAGE.md) confirms that two sparse Reflector observations can be accepted by the public borrow path; whether three actual samples are required is a policy question. External venue/pool semantics remain assumptions. |
| Lean/Aeneas correspondence | [PROOF_BOUNDARIES.md](PROOF_BOUNDARIES.md): every release `FunsExternal`/`TypesExternal` group, copied/opaque boundary, host assumptions and theorem limits. | Arithmetic proofs are conditional. Token receipts, storage, oracle provenance, Pool calls and public rollback are not an end-to-end theorem (G-01). |

These are source and proof inventories for the **release tag**. A theorem
proves its stated extracted formula under its premises; it is not counted as a
public accounting proof without the corresponding price, receipt, state and
host links.

## Confirmed finding and exact reproduction

The release's insolvent `seize_all` condition adds the USD value of one native
unit of every repaid debt leg to the actual repayment. A 3-decimal debt asset
priced at $990,000,000 per whole token has a **$990,000 native unit**. For
$1,980,000 debt, $1,970,000 collateral, a 5% base bonus and one raw unit
repayment, exact rational arithmetic gives:

| Quantity | Exact value |
| --- | ---: |
| Actual repayment | $990,000 |
| Collateral-backed repayment quote | $39,400,000 / 21 ≈ $1,876,190.476 |
| Repayment plus old tolerance | $1,980,000 |
| Gross full seizure | $1,970,000 |
| Gross bonus-backed seizure | $1,039,500 |
| Gross excess | $930,500 |

The targeted public `liquidate` test on the **tag**, compiled with Pool and
position NFT WASM from that tag, failed its backing assertion: the liquidator
received `1,852,400.000000159998119390` USD WAD after fees for one $990,000
debt unit. The same test passes with **only the cap patch** applied to the
clean tag and also passes on the broader remediation checkout. The tag
worktree was restored clean after both temporary test runs. F-01 predates
`v1.1.0`; its persistence at `v2.1.0` is the release issue.

## Supplied report revision: new leads and domain

The later report's second High candidate is a real arithmetic trap in
`liquidation_at_target`: `target_hf.mul(total_debt)` can overflow before the
repayment clamp. A focused unit witness and a governed, authenticated public
liquidation sequence both reproduce it on the immutable tag under valid generic
settings: 18-decimal markets at $950 million/token, target HF 10, 20 billion
debt tokens borrowed, then an in-band collateral price decline. Liquidation
returns `MathOverflow` while the account is collateral-backed and unhealthy.
Because this witness uses **18-decimal** assets, the user's exclusion of
expensive *low-decimal* listings does not itself rule it out; the checked-in
price bands and exposure caps supply the separate bound below.
The same report correctly identifies checked `i128` portfolio-total sums as
another generic-configuration overflow site. A second focused public release
test supplies and borrows in two 18-decimal markets, accrues for one year, and
then gets `MathOverflow` from the collateral and borrow total views and from
liquidation;
each market and each individual USD leg remains within its own ceiling. The
test's near-billion-dollar price is the
protocol-wide permitted maximum, not a checked-in mainnet listing. A loose
bound from the checked-in $300,000 maximum price and five-position limit puts
even `10×` target debt below 1.5% of `i128::MAX`; the deployed settings were
not read. See [OVERFLOW_TRIAGE.md](OVERFLOW_TRIAGE.md) for exact arithmetic,
entry-state reasoning and Lean premises.

Three other liquidation branches can retain a positive token repayment valued
at zero USD, omit a sub-unit pro-rata refund, or report a half-up full-close
amount one native unit above Pool's floor gross. All three are reproduced by
focused public tests on the immutable release tag, including the mixed-leg
and fractional-full-close states. Under the checked-in mainnet configuration,
their per-call effects are below $0.006000332 across five legs. See
[LIQUIDATION_DUST_TRIAGE.md](LIQUIDATION_DUST_TRIAGE.md). The sparse Reflector
TWAP path is publicly reachable; the tag deliberately tests acceptance of
gapped histories, so the three-actual-sample interpretation needs a policy
decision before calling it a defect. See [TWAP_TRIAGE.md](TWAP_TRIAGE.md).

The supplied Low/Info list is reconciled in
[LOW_POOL_TRIAGE.md](LOW_POOL_TRIAGE.md) and
[LOW_PERIPHERAL_TRIAGE.md](LOW_PERIPHERAL_TRIAGE.md). The zero-denominator
utilization formula can report zero while debt shares remain positive after
the supply value rounds to zero. Public reachability is open; an ordinary
exit path has a conditional $0.1497 capped remaining-loan bound, while
liquidation exits require a separate cash-surplus analysis. DeFindex
can quote a half-up full-close balance one native unit above Pool's floor
payout (at most $0.003 at checked-in mainnet price ceilings). Soroswap's
nested reverse ceiling can overquote the pair's exact minimum by **two** input
base units, correcting the supplied one-unit claim. The other Low/Info leads
are caller-guarded, diagnostic, documented policy, or performance issues under
the reviewed premises.

## Remediation candidate and checks

The candidate caps the aggregate quote shortfall for full seizure at the
smaller of its existing one-native-unit-per-leg amount and **$0.01**. The
chosen cap retains the checked-in mainnet configuration's existing tolerance;
its economic policy and deployed-state assumptions still need sign-off.
The candidate adds a source-level controller regression, the public-path
regression, and a whole-unit property regression seed. Regenerated controller
Lean code has a strengthened repayment-plan theorem: a `seize_all` quote gap
is at most `min(unitSum, 10^16 WAD raw)` under its stated premises.

| Check | Result |
| --- | --- |
| Release `check_standins.py` | 70 items, 0 mismatches |
| Release `sync_copies.py --check` | 13 proof copies, 0 out of date |
| Release `check_fp_boundary.py` | Pass |
| Release `[profile.release] overflow-checks = true` | Present |
| Release `run.sh rates pool controller oracle` extraction and Lean gate | Pass on immutable tag: FixedPoint 66, Rates 1,688, Pool 3,253, Controller 3,949 and Oracle 1,209 declarations; all audits report only standard axioms |
| Release target-HF overflow unit witness | Pass: expected `MathOverflow` on `target_hf = 10 WAD`, `D = 2×10^37 WAD`; test applied temporarily to tag and removed, leaving tag checkout clean |
| Release target-HF overflow public witness | Pass: governed generic-configuration supply, borrow, price move and liquidation in disposable tag checkout using tag-built Pool/position-NFT WASMs; persistent tag checkout clean |
| Release aggregate-total overflow public witness | Pass: two-market governed supply/borrow, one-year accrual and both Controller total views plus liquidation return `MathOverflow` in disposable tag checkout; each Pool market remains under its value ceiling |
| Release sparse TWAP provider witness | Pass: immutable tag's gapped-history acceptance test, 1/1; tag checkout clean |
| Release liquidation dust public witnesses | Pass: three focused MED-01..03 public tests in disposable tag checkout using tag-built Pool WASM; 3/3, persistent tag checkout clean |
| Release G-02 public floor/withdraw reproduction | Pass on tag WASMs in a disposable checkout; documented-policy behavior |
| Candidate `check_standins.py` / fixed-point boundary | 71 items, 0 mismatches / pass |
| Candidate Controller liquidation math tests | 104 pass |
| Candidate public F-01 regression | Pass |
| Clean tag plus only cap patch, same public regression | Pass; clean tag restored afterward |
| Candidate whole-unit liquidation property | Pass, including added regression seed |
| Candidate G-02 public floor/withdraw regression | Pass with rebuilt candidate WASMs; retained under `tests/test-harness/tests/controller/` |
| Candidate `run.sh controller` extraction and Lean gate | Pass, no generated-source drift; 4,330 Controller declarations audited using only standard axioms |
| Candidate `run.sh pool` extraction and Lean gate | Pass after composed headroom theorem, no generated-source drift; 4,400 Pool declarations audited using only standard axioms |
| Candidate `run.sh rates` source-linked `RatioRounding` gate | Pass after exact signed `Option` theorem; 1,805 Rates declarations audited using only standard axioms; host-model fidelity remains an assumption |
| Candidate `MathBindings.lean` source-call gate | Pass, including the new cap call |

Each focused test followed a source-level lead and exact arithmetic check.
These checks do not certify every unrelated, pre-existing change
in the main checkout.

## Dispositions and remaining end checks

- **F-01: confirmed, governance-conditional.** Do not sign off the immutable
  tag for unrestricted listings. Under the agreed listing policy and checked-in
  configuration, the one-unit quote gap is at most $0.006000332. The cap
  candidate is inactive for those listings and remains defense in depth.
- **F-02: confirmed public denial under generic settings.** Target-HF
  multiplication overflows on the tag after a source-valid high-price
  18-decimal market is configured and an account becomes liquidatable. A
  separate two-market aggregate-total overflow is also reproduced through
  public tag calls after one-year accrual. The checked-in mainnet price
  ceilings provide a quantitative safety bound, but
  live deployment and future governance need their own check.
- **F-03: publicly reproduced native-unit discrepancies.** All three
  repayment/refund/full-close branches execute on the tag. Under checked-in
  listings their per-call gross discrepancy is at most $0.006000332 across
  five legs, excluding protocol fees and repeated-call accumulation.
- **G-01: proof correspondence.** The tag's `RepayPlan` proves only
  `seize_all → insolvent`, and its health-after theorem excludes that branch.
  The candidate bounds the quote gap, while full token/storage/rollback
  correspondence remains unproved.
- **G-02: accepted index-floor exception.** Release ADR-0012 and the threat
  model explicitly allow unpaid displayed claims and first-come cash exits
  after a floor-clamped writeoff; recapitalization fills the measured deficit.
  A [focused public-path check](BAD_DEBT_FLOOR.md) on the tag reaches the
  floor after three owner-authorized defaults at 95% utilization. It leaves
  100 USDC nominal claims and 12.5 cash; the first supplier can draw all
  cash. This matches the documented policy under mocked in-band prices.
- **G-03: headroom lemma.** The validated one-year maximum growth is below
  8× by the exact source-level integer argument in
  [HEADROOM_BOUND.md](HEADROOM_BOUND.md). A new focused Lean theorem in the
  remediation checkout proves the extracted factor `< 8R` under validated
  annual-rate and one-year chunk premises. A later compiled theorem composes
  index and debt-value rounding with the entry guard into a per-market raw
  token-value bound. Public parameter binding remains open; this theorem does
  not bound aggregate USD debt.
- **G-04: LP dust.** The original two-raw-WAD example is unreachable under
  every checked-in LP liquidity floor. [LP_ROUNDING_BOUND.md](LP_ROUNDING_BOUND.md)
  bounds mainnet full-supply valuation at one WAD raw unit above reserve NAV
  and less than `8.508×10^-9` relative excess over the exact geometric
  formula. Future lower minimums need the same check.
- **G-05: sparse TWAP policy.** Two real observations can satisfy a
  `Twap(3)` time window when Reflector skipped rounds. The tag deliberately
  tests that behavior, so the actual-sample quorum question remains a policy
  decision; dual-source tolerance and sanity gates still apply.
- **LOW-01: utilization rounding.** The zero-denominator formula can report
  zero utilization with positive debt shares when supplier value rounds to
  zero. Normal exits that leave 1–499 shares have a conditional $0.1497
  remaining-loan bound under checked-in prices; liquidation exits need
  substantial prior unclaimed cash to leave sizable debt. Public reachability
  of the full sequence is not yet demonstrated. See
  [LOW_POOL_TRIAGE.md](LOW_POOL_TRIAGE.md).
- **Rejected leads.** Signed `RatioRounding` floor/ceil native and widened paths
  have an exact candidate Lean `Option` theorem; Pool net-settle's conservative
  supply burn/debt burn relation survived algebraic and model review. The
  [cap saturation bound](CAP_SATURATION.md) shows that the Pool entry ceiling
  is stricter whenever the scaled spoke cap saturates, under the same-index
  premise. A strict zero-drop health-factor claim at the nominal preserving
  bonus is false by one WAD raw unit, so any HF invariant must permit that
  rounding residue.

**Exit state.** The six target inventories, tag comparison, exact bounds,
five release Lean roots, two generic-configuration overflow replays, three
liquidation-dust public replays, and the accepted bad-debt-floor replay are
recorded. The candidate adds the F-01 cap and direct RatioRounding/headroom
proofs; it does **not** fix F-02 or F-03. No unconditional production-solid
sign-off follows from this audit. Verify deployed oracle/spoke settings,
decide the sparse-TWAP quorum policy and the F-02/F-03 remediations, and keep
LOW-01's public reachability and end-to-end host/token/storage correspondence
explicitly open. Future agents should start with [PLAN.md](PLAN.md), this
report, [EXIT_CHECKS.md](EXIT_CHECKS.md), and the lane matrices before checking
a clean final candidate tree.
