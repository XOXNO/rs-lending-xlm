# Existing-account Credit liquidation boundary map

This note separates the source-level facts proved from extracted Rust by
`ControllerAeneas.Proofs.ExistingCredit` from the linked Wasm and Soroban Host
obligations. It is intentionally not an endpoint-completeness claim.

## Aeneas-proved source facts

The proof composes production functions from
`contracts/controller/src/positions/liquidation/plan.rs`, `math.rs`, and
`apply.rs`.

| Theorem | Production boundary | Proved result |
|---|---|---|
| `existing_credit_split_spec` | `split_seized_shares` | Protocol fee is exactly `ceil(bonus_shares * fee_bps / 10_000)`. Fee plus receiver credit equals the seized shares exactly. Fee is between zero and bonus shares. Receiver credit is between zero and seized shares and is at least the non-bonus shares. |
| `existing_credit_split_nonvacuous` | `split_seized_shares` | A concrete 100-share seizure with 20 bonus shares and a 50% bonus-fee rate returns an allocation whose components sum to 100. |
| `existing_credit_plan_entry_spec` | `build_liquidation_plan` to `split_seized_shares` | Every returned plan entry names a held supply position, is positive, and is no larger than the held scaled shares. Its Credit allocation conserves that entry exactly. |
| `existing_credit_scaled_plan_entry_spec` | short measured receipt to Credit split | Under-delivery scaling never increases seized shares. The scaled entry stays no larger than both the original plan entry and the held position. Fee plus receiver credit equals the scaled seizure exactly. |
| `existing_credit_nonempty_requires_same_spoke` | `apply_liquidation_share_credit` | A successful non-empty application requires the existing receiver and liquidated account to have the same spoke ID. |
| `existing_credit_wrong_spoke_cannot_return` | same | A wrong-spoke call cannot return an updated account pair. |

The plan-to-holding proof assumes distinct keys in the extracted list model.
This is the host-enforced uniqueness property of a Soroban `Map`; it is not a
new protocol assumption. The short-receipt proof assumes the plan entry's
validated non-negative amount and bonus bounds and a fee below 100%.

## Opaque or external effects

Aeneas does not prove these observable endpoint properties:

| Obligation | Required proof layer |
|---|---|
| Public selector, exact first contract error, and exact error code 310 for a wrong spoke | linked Controller release Wasm plus Soroban Host semantics |
| Owner versus delegate authorization and the complete authorization tree | linked Wasm/Host authorization model and native authorization replay |
| Loading the existing receiver account and preserving its NFT owner | linked Controller and Position NFT exports |
| Pool repayment, refund, fee-share seizure, token transfers, and child-call ordering | linked Controller/Pool/token execution |
| Exact storage writes, TTL changes, emitted events, and no extra events | linked Wasm/Host execution and native replay |
| Atomic rollback of Controller, Pool, NFT, token, events, and TTL on any rejection | outer Host transaction theorem and native rejection replay |
| Exact correspondence to the pinned release artifacts | artifact-hash checks and linked module instantiation |
| Production metering and resource-limit correspondence | separate metered production replay |

The source proof may support a linked endpoint theorem, but it must not receive
branch or endpoint credit until every applicable row above is composed and the
fail-closed evidence gate accepts that complete theorem.

## Artifact and proof status

This file contains no claim that the source extraction equals the pinned Wasm.
The release pins remain separate evidence:

- Controller: `53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b`
- Pool: `808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928`
- Position NFT: `74ff76ca61f8e62de42fc3fdf5fd68fe969b6974fa362081ae1f4ffef5e2cffb`
- Price Aggregator: `a250d43bfca2867965910abdb39308a7b16173699edb12e6c9116eddd7c33542`
- Soroban Lean: `681b149eb63acc88f7688628dc5cf112d15c0900`

The focused source-level validation passes:

- `ExistingCredit.lean` elaborates with warnings treated as errors;
- the aggregate `ControllerAeneas.lean` root elaborates with warnings treated
  as errors and audits 4,183 declarations;
- the audit reports only `propext`, `Quot.sound`, and `Classical.choice`;
- `existing_credit_split_nonvacuous` checks a concrete returning split; and
- a disposable mutation that falsely required the receiver to keep the whole
  seizure failed at the strengthened bound.

The linked native/global replay remains deferred. These Aeneas checks are
source-level evidence only, not release-Wasm branch or endpoint credit.
