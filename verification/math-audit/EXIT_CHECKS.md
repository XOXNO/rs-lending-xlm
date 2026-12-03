# Math audit exit checks (live)

This checklist applies to the immutable `v2.1.0` release tag and the separate
remediation candidate. **Done** means the stated audit evidence exists;
**conditional** means its scope is narrower than a production invariant;
**open** means a requested verification step still lacks evidence. The
user-stated exclusion of expensive low-decimal debt listings is treated as a
governance assumption, not a source-enforced rule.

| Requirement from the audit goal | State | Evidence / next action |
| --- | --- | --- |
| Zero unresolved Critical/High mathematical flaws before production-solid sign-off | **Fail for unrestricted source-valid configurations; conditional for checked-in listings** | F-01 produces excess full seizure when a high-value low-decimal unit is listed; the user excludes that listing class as a governance assumption. F-02 produces public liquidation and risk-total denials with source-valid high-price 18-decimal markets; checked-in price bands quantitatively exclude those examples, but live deployment and future governance were not verified. The tag is not production-solid for unrestricted configurations. |
| Six independent target areas, including all changed core math/rates functions and downstream money flows | **Done for inventory** | [CORE_MATRIX.md](CORE_MATRIX.md) maps 130 functions; [POOL_FLOWS.md](POOL_FLOWS.md), [CONTROLLER_FLOWS.md](CONTROLLER_FLOWS.md), and [PERIPHERAL_MATRIX.md](PERIPHERAL_MATRIX.md) trace public callers and units. |
| Native/WAD/RAY/BPS rounding, signs, overflow and saturation are challenged with concrete leads | **Conditional** | [FINDINGS.md](FINDINGS.md) and [CAP_SATURATION.md](CAP_SATURATION.md) reconcile the original leads; later overflow and liquidation/TWAP leads are tracked in [ATTACHED_REPORT_TRIAGE.md](ATTACHED_REPORT_TRIAGE.md). Candidate source-linked [RatioRounding](RATIO_ROUNDING.md) Lean proves exact signed floor/ceil `Option` on native and widened paths, conditional on host-model fidelity. |
| Every external Lean host model and material proof premise has a production correspondence assessment | **Done for audit; conditional for proof** | [PROOF_BOUNDARIES.md](PROOF_BOUNDARIES.md) lists all release external models and opaque calls. [LIQUIDATION_BOUND.md](LIQUIDATION_BOUND.md) states the remaining public seizure correspondence obligations. |
| Release static gates: stand-ins, fixed-point boundary, release overflow checks | **Done** | Tag: 70 stand-ins/0 mismatches, boundary pass, `overflow-checks = true`. Candidate: 71 stand-ins/0 mismatches and boundary pass. |
| Release full Lean/Aeneas roots | **Done for arithmetic extraction; conditional for public correspondence** | Immutable tag `run.sh rates pool controller oracle` passed: FixedPoint 66, Rates 1,688, Pool 3,253, Controller 3,949 and Oracle 1,209 declarations; all reported only standard axioms. |
| Concrete high-impact leads checked by exact arithmetic and the smallest executable path | **Conditional** | F-01 exact rational example and public test fail on tag/pass with cap only. G-02 exact floor recurrence and public Controller test pass on tag and candidate. F-02 target-HF, two-market collateral-sum and borrow-total-view traps have authenticated public replays on the tag under valid generic configuration. Three focused public liquidation dust tests pass on the tag (MED-01..03); see [OVERFLOW_TRIAGE.md](OVERFLOW_TRIAGE.md) and [LIQUIDATION_DUST_TRIAGE.md](LIQUIDATION_DUST_TRIAGE.md). |
| Listing-domain materiality and residual dust ownership | **Conditional** | [LISTING_DOMAIN.md](LISTING_DOMAIN.md) bounds checked-in five-leg native-unit value to $0.006000332. This is a governance and configuration assumption, not a live-deployment check. ADR-0012 explicitly accepts floor-clamped unpaid claims and recapitalization. |
| Lean arithmetic checks on the final candidate after source regeneration | **Done for Controller, Pool and Rates roots** | `run.sh controller` passes with 4,330 audited declarations; `run.sh pool` passes with 4,400 including the composed entry-admitted debt valuation theorem; `run.sh rates` passes with 1,805 including the exact RatioRounding Option theorem. No end-to-end token/storage theorem is claimed. |
| Stable LP and oracle economic hypotheses, external venue semantics | **Conditional** | [PERIPHERAL_MATRIX.md](PERIPHERAL_MATRIX.md) records trust assumptions. [LP_ROUNDING_BOUND.md](LP_ROUNDING_BOUND.md) closes the original dust example under checked-in LP minimums and quantifies the remaining geometric formula error; external pool/venue semantics remain deployment assumptions. |
| Supplied report Low/Info reconciliation | **Conditional** | [LOW_POOL_TRIAGE.md](LOW_POOL_TRIAGE.md) and [LOW_PERIPHERAL_TRIAGE.md](LOW_PERIPHERAL_TRIAGE.md) classify each supplied lead. LOW-01 public reachability remains open; ordinary exits give a conditional $0.1497 capped remaining-loan bound, while liquidation exits need separate cash-surplus accounting. LOW-04 is a bounded DeFindex payout mismatch; LOW-05 can overquote by two native input units. |
| Final ranked findings, proof-gap disposition and release verdict | **Conditional** | [REPORT.md](REPORT.md) and [FINDINGS.md](FINDINGS.md) distinguish governance-conditional F-01/F-02, publicly reproduced native-unit dust, accepted G-02, and the sparse-TWAP policy question. LOW-01 rate-state reachability, live settings and full public Lean correspondence remain open. |

**Audit exit:** the coverage map, ranked findings, targeted release replays,
formal gates and conditional verdict are recorded. The production-solid
release gate above **fails for unrestricted source-valid configurations** and
has not been verified against deployed settings. Closing this audit deliverable
does not sign off `v2.1.0`; LOW-01 reachability, the TWAP sample policy,
deployed configuration, and end-to-end host/token/storage correspondence are
explicit follow-ups.
