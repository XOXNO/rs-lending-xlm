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

## Soroban Lean correspondence

The [public Repay theorem](../integration/ControllerPublicRepay.lean)
composes modeled payer authorization, the measured payment into the Pool,
the linked Pool call, and Controller debt and usage writeback. It ties each
Pool mutation and snapshot to the full generated `ops.repay.apply`.
The generated call runs with ledger reads and the token callback in one
environment. Installing that callback preserves the exact accounting
result through accrual, debt burn, and cash credit.

The [refund bridge](../integration/PoolSupplyHost.lean) interprets the
token callback on the staged ledger. It ties successful refunds to the
market token, payer, and extracted overpayment. The rejection theorem
transports a refund error after any successful prefix through the
generated Pool abort and restores the entry state. The Controller theorem
propagates that error across the child frame and rolls back funding along
with the Pool effects.

General correspondence with the production Controller and Host, exact
malformed-row ordering, and metered resource failures remain open.
