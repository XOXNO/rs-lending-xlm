# Repay: Aeneas proof and Soroban boundary

`PoolAeneas.Proofs.RepayVertical` is the reviewed source-level summary of the
Pool repay accounting leg.  It derives the intermediate representability fact
from a successful translated Rust execution instead of accepting it as a
caller hypothesis.

For every successful leg starting from `PoolInv`, it proves:

* booked amount plus overpayment equals the offered receipt exactly;
* both components are non-negative and the booked amount is at most offered;
* full close compares the offered amount with the ceiling debt value and burns
  every debt share;
* partial repay books the complete offered amount and burns the floor number of
  debt shares;
* the account debt reduction equals the Pool `borrowed` reduction;
* Pool cash increases by exactly the booked amount;
* all cache fields other than `borrowed` and `cash` are preserved;
* `PoolInv`, the returned index, decimals and committed snapshot are preserved
  exactly.

The theorem is generic over every input and synced cache satisfying its stated
hypotheses.  It is not an endpoint theorem.

The Controller-side planning layer is already source-proved and is deliberately
reused rather than duplicated here:

* `ControllerAeneas.Proofs.SupplyPayments.aggregate_batch_matches` gives the
  structural model of positive-payment aggregation, with checked `i128` sums;
* `ControllerAeneas.Proofs.RepayPlanExcess.excess_tokens_conserved` proves that
  kept repayment legs plus newly appended refunds equal the visited offers;
* `ControllerAeneas.Proofs.RepayPlan.repayment_plan_spec` lifts that result to
  the complete normalized plan: total kept amounts plus all refunds equal the
  merged offers, each repayment is bounded by both offered tokens and the
  ceiling-rounded debt, and the recorded USD total equals the sum of its legs.

Those theorems still quantify over explicit oracle/index snapshots and assume
the documented opaque planning calls return.  The linked endpoint proof must
discharge those assumptions or retain them as reviewed external-callee
assumptions.

## Soroban Lean obligations

A complete public repay proof still needs the exact pinned Controller and Pool
Wasm artifacts to establish:

1. Controller authorization and account/spoke ownership checks, in their exact
   order.
2. The measured token transfer into the Controller and the amount passed to the
   Pool.
3. The linked Controller-to-Pool invocation and the refinement of the compiled
   Pool function to `repay_accounting_summary_nofit`.
4. The overpayment refund transfer and token conservation across both
   contracts.
5. Persistent account and market writes, TTL changes and equality outside the
   reviewed write footprint.
6. Exact emitted events and their order.
7. Exact first errors for every rejected branch, including malformed values,
   authorization, transfer, decoding, Host resource and child-call failures.
8. Atomic outer rollback after any late failure.
9. Native Protocol 28 replay and production correspondence for the same Wasm
   hashes.

Until those obligations are composed through `LinkedArtifact.Satisfies` and
`LinkedLedger.runExport`, this source theorem receives no whole-endpoint or
release-verification credit.
