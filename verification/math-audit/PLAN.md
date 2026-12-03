# Math accounting audit

**Audit state:** the six target areas have source/proof inventories, ranked
findings and release-tag public reproductions. F-01 is a large-loss case
outside the user-stated low-decimal listing policy; F-02 is a public overflow
under other valid generic high-price settings. Three liquidation dust branches
are publicly reproduced and bounded per call under checked-in listings. G-02
is a documented bad-debt-floor policy exception. The supplied report's other
leads are reconciled in [ATTACHED_REPORT_TRIAGE.md](ATTACHED_REPORT_TRIAGE.md).
See [REPORT.md](REPORT.md) for the conditional release verdict and
[EXIT_CHECKS.md](EXIT_CHECKS.md) for each pass, failed release gate and follow-up.

## Goal

Determine whether tag `v2.1.0` is production-solid across RAW/RAY/WAD/BPS
arithmetic, including `RatioRounding`, downstream accounting, and Lean/Aeneas
proof fidelity. For each critical claim, connect the Rust formula, its input
domain, rounding and overflow behavior, and any Lean proof to the actual
protocol state transition. Resolve every concrete counterexample before a
release verdict.

**Release target:** compare `v1.1.0` (`a2486b25`) with immutable `v2.1.0`
(`72879c09`). Audit the tag in its own checkout. The current working tree at
`14eebb77` plus uncommitted changes is a separate remediation candidate; do
not use its passing tests or Lean proofs as evidence about the tag. Recheck
changed functions and findings against both states before sign-off.

## Targets and independent review lanes

| Lane | Source and question |
| --- | --- |
| Fixed math | `common/src/math/{mod,fp_core,fp}.rs`, `common/src/constants/`, `common/src/rates/` and `common/src/validation.rs`: `RatioRounding`, signs, bounds, overflow, RAW/RAY/WAD/BPS units, conversion order, fast/widened paths and all floor/ceil/half-up/saturating wrappers. |
| Pool accounting | `contracts/pool/src/{cache,interest,ops,guards,views}.rs`: cash, supplied/debt/revenue shares, indexes, caps, supply/withdraw/borrow/repay, net settlement, seizure, recapitalization, flash and strategy legs. |
| Controller risk | `contracts/controller/src/{risk,account,context,positions,strategies}.rs`: prices and decimals, LTV and health factor, liquidation quotes/plans/measured repayments/seizures, bad debt and composed flows. |
| Peripheral math | `common/src/oracle/`, `contracts/{price-aggregator,xoxno-oracle,swap-aggregator,curator,defindex-strategy}/src/`: feed normalization, LP pricing, TWAP, reverse swaps, fees, refunds and strategy arithmetic. |
| Proof correspondence | `verification/aeneas/lean/{FixedPoint,RatesAeneas,PoolAeneas,ControllerAeneas,OracleAeneas}`, extraction shims, host integer models and binding audit: exact theorem statements, hypotheses, copied/opaque functions, generated-code freshness and links to production entrypoints. |

Follow calls into oracle, token, validation, market configuration and storage
whenever they set an input or determine whether a math branch is reachable.

## Phases

1. **Map and hypothesize.** Inventory every in-scope function and its callers;
   assign input/output units, bounds, rounding direction, abort behavior and
   intended invariant. Read the changes since `v1.1.0` and existing proofs.
   Do not run broad tests before identifying a concrete question.
2. **Trace complete flows.** Compose conversions and state updates from
   received token units through Pool shares and Controller USD risk values.
   Check zero/dust, decimal extremes, index caps, multi-leg accumulation,
   stale or changing prices, partial/full close thresholds and repeated cycles.
3. **Challenge the proofs.** Match each safety claim to its generated Rust
   function and theorem, then inspect hypotheses and host models. Classify
   each link as proved, conditional, unproved, or inapplicable to production.
4. **Validate leads.** Derive an exact arbitrary-precision counterexample or
   bound first; inspect existing tests; then run the smallest relevant Rust or
   Lean check. Run `check_standins.py`, `check_fp_boundary.py` and the release
   overflow-checks gate. Reproduce reachable failures through a protocol path
   and determine impact. Check remediations separately from the release tag.
5. **Reconcile and sign off.** Deduplicate findings across lanes and publish
   a `v1.1.0..v2.1.0` function/caller/proof matrix, confirmed findings,
   rejected leads, model assumptions, remaining gaps and a release verdict.

## End checks

- Every fixed math and rate function has a unit/domain/rounding/overflow row
  and at least one traced use or an explicit unreachable classification.
- Every changed function between the two tags is identified; every external
  Lean host model and its production assumption is assessed.
- Every public money flow and Controller risk/liquidation decision has a
  conservation or safety statement that accounts for token receipts, state
  writes, rounding residues and abort/rollback behavior.
- Borrow eligibility never relies on overstated collateral or understated
  debt; liquidation repayment, seized value and fees obey the configured
  bounds in actual token units, including partial and multi-leg executions.
- No reachable repeatable sequence can extract value from rounding, caps or
  conversion order; any residual dust and index-floor loss have explicit
  bounded ownership and treatment.
- Each Lean claim used as evidence names its production binding, exact
  premises and trusted models. Any gap between extracted arithmetic and a
  public endpoint is recorded as a gap, not as proved security.
- Every high-impact candidate is reproduced or ruled out with explicit
  reasoning; fixes, targeted tests and proof gates pass on the final reviewed
  tree. The tag receives its own release verdict. Unresolved risks are stated
  plainly before the goal is closed.
