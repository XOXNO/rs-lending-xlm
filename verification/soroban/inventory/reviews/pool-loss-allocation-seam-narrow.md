# Pool loss-allocation seam narrow review

Reviewer: `/root/borrow_completion`

Decision: approved for internal kernel/artifact seam registration only.

Reviewed inputs:

- `LossAllocationDispatch.lean` SHA-256
  `b41186b553abc099ad65b27228f2d8e70fd26941ec183cfd8a62526f9244c6ba`;
- `LossAllocationArithmetic.lean` SHA-256
  `79ae2765e16308abfc239d17295ee5afac63f625ddd6292f170ddd3bfd62a422`;
- `LossAllocationCheck.lean` SHA-256
  `b657bd78e8b3725055b5e532c825a2744750d57bc71d13367e47aadf52316a65`;
- Pool Wasm SHA-256
  `808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928`;
- release manifest SHA-256
  `514a6c2572c8f8b591d2b86c4e47be63575ddbe843d2fe21cedcb2903bb1af06`;
- Soroban Lean `681b149eb63acc88f7688628dc5cf112d15c0900`.

The exact audited declarations are:

- `LendingVerification.LossAllocationDispatch.checked_release_contains_both_loss_modes`;
- `LendingVerification.LossAllocationArithmetic.checked_release_uses_guarded_loss_arithmetic`;
- `LendingVerification.LossAllocationArithmetic.debt_share_conservation`;
- `LendingVerification.LossAllocationArithmetic.deposit_reclassification_conservation`;
- `LendingVerification.LossAllocationArithmetic.socialization_zero_supply_noop`;
- `LendingVerification.LossAllocationArithmetic.socialization_respects_floor`.

The artifact-bound scope is limited to the presence of five critical nested
sequences in Pool `seize_positions` `f162` and exact whole bodies for guarded
two-limb subtraction `f63`, revenue backing `f64`, and guarded two-limb
addition `f66`. The pure theorems additionally establish the definitional
debt-share and deposit-reclassification identities, the modeled zero-supply
no-op, and the modeled lower bound of RAY/1000 on a returned socialized index.

Both sources compiled with warnings as errors and all six embedded
`#audit_soroban_theorem` commands passed. The exact Pool checker printed that
both `f162` dispatch modes and all three guarded arithmetic bodies match. A
wrong artifact failed the pinned hash check. Review-only negative controls
replaced `f162` and `f63`; each corresponding predicate rejected the mutated
module.

Excluded from approval: VM execution from the public `seize_positions`
export; proof that the five sequences execute in order or on every reachable
mode; the semantics, rounding and representability of `f90`, `f60`, `f163`,
or `f89`; connection of `socializedSupplyIndex`, `halfUp`, or `floorMul` to
those Wasm callees; storage mutation, authorization, ownership, emitted
events, exact first errors, and outer rollback. There is no enforcing native
or generated-Lean same-hash replay for this seam. Accordingly,
`replay_credit=false`, `arithmetic_formula_credit=false`, and
`whole_endpoint=false`.
