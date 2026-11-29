# Liquidation: Aeneas source vertical and linked boundary

`ControllerAeneas.Proofs.LiquidationVertical` packages the extracted
Controller liquidation proofs into a review-facing source surface. It grants
no whole-endpoint or production-verification credit by itself.

## Proved from extracted Rust

The vertical ties successful source executions to the following properties:

* the repayment estimate is nonnegative and no greater than total debt;
* the bonus is nonnegative and no greater than the computed maximum;
* the estimate leaves no sub-five-WAD debt tail outside the explicit
  insolvent/HF-preserving-cap case;
* a liquidatable solvent estimate uses an HF-preserving seizure rate or closes
  the debt completely with zero bonus;
* a built plan seizes each supplied asset at most once, by a strictly positive
  amount no greater than the account's held shares;
* both `offered = none` and `offered = some ...` repayment paths build Pool
  actions from the actual receipt chosen by the extracted model, credit no
  more USD than planned, and either preserve seizures or floor every seizure
  by the received/planned ratio;
* Credit-mode success on a nonempty seizure list requires the receiver and
  liquidated account to share a spoke;
* after the earlier freeze and share-split checks succeed, a wrong-spoke
  receiver produces the exact next Aeneas assertion failure;
* the Credit fee is the exact ceiling of the scaled bonus-share fee and fee
  plus receiver credit equals the permitted scaled seizure exactly;
* bad-debt handling has exactly the empty-debt, socializable-debt and no-op
  branches exposed by the extracted function;
* the division-free HF-preserving-rate inequality is exposed directly; the
  imported `health_after_hf_preserving`, `health_after_target` and
  `health_after_executed_plan` theorem types supply the full post-state and
  normalized-production-plan branches.

The common repayment/scaling theorem precedes the final liquidation-mode
dispatch. It therefore covers the arithmetic common to both asset transfer
and existing-account Credit modes. The external transfer itself and the
external Pool calls remain outside the Aeneas model. The Credit theorem covers
the source-level share split and spoke requirement, not Host persistence.

## Explicit source assumptions

The extracted model represents external calls and Host-backed helpers as
opaque functions. The measured receipt is an explicit `pull` function subject
to `ApplyLegWithPullOK`; this theorem does not establish a real SAC balance
delta. Plan and health theorems require their documented map-distinctness,
value-domain, representability and post-state relation premises. Oracle prices
and indexes are consumed as context inputs; this module does not establish
their provenance or freshness.

## Required linked Wasm/Host obligations

A complete public liquidation proof must still establish on the exact pinned
release artifacts:

1. public decoding, liquidator authorization, owner/receiver rules and the
   exact authorization tree;
2. oracle and market-index calls, price acceptance, risk totals, plan
   construction and exact first-error order;
3. real token balance deltas for every repayment and Pool action;
4. both final modes: asset transfer and authorized existing same-spoke Credit,
   including exact wrong-spoke contract error translation;
5. Controller, Pool and Position NFT writes, spoke usage, ownership and frames;
6. events and their order;
7. bad-debt cleanup, full account removal and NFT burn when reachable;
8. exact contract errors, traps and Host resource failures;
9. atomic outer rollback after every late child-call, storage, token or event
   failure;
10. same-hash native and generated-Lean replay and separately metered
    production correspondence.

Until those obligations are composed through linked Soroban Lean execution,
this module has zero endpoint and zero production-verification credit.
