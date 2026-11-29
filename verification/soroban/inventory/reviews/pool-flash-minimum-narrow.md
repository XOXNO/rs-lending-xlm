# Pool flash minimum narrow review

Reviewer: `/root/borrow_completion`

Decision: approved for internal branch-batch registration only.

Reviewed source:

- `PoolFlashMinimum.lean` SHA-256
  `8390592afce1eaa9e191119f9a12e03f47348c9da7f34da830dbd5ce3147679f`;
- `PoolFlashMinimumCheck.lean` SHA-256
  `36b1952fbca467c1475dd946102f7bf13881dce7a29d9e527397f51d06fed72d`;
- Pool Wasm SHA-256
  `808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928`;
- Soroban Lean `681b149eb63acc88f7688628dc5cf112d15c0900`.

The exact reviewed theorem types are the source declarations:

- `LendingVerification.PoolFlashMinimum.loaded_public_flash_fee_reaches_wide_arithmetic`;
- `LendingVerification.PoolFlashMinimum.loaded_wide_result_returns_flash_fee_to_public`;
- `LendingVerification.PoolFlashMinimum.loaded_public_flash_fee_rounding_handoff`.

Together they cover the exact `f134 -> f132 -> f180/f177 -> f181` call
handoff, a present `f181` result's limb copy, the one-unit floor when the fee
rate is nonzero and both rounded limbs are zero, and return to the saved public
continuation. The composition theorem retains the `f181` execution as an
explicit premise.

The source compiled with warnings as errors and all six embedded
`#audit_soroban_theorem` commands passed. The exact Wasm checker printed
`Pool flash fee wrapper matches the exact wide-division caller and minimum
suffix.` The same-hash `flash_loan_linked_wasm` replay passed its compiled
minimum-fee and shortfall-rollback test: one passed and zero failed.

Excluded from approval: the `f181` quotient, rounding, representability and
overflow proof; the absent-result error-33 path and its outer rollback; callback
semantics; repayment; accounting and persistence; authorization; and either
the Pool or Controller whole endpoint. This review grants no whole-endpoint or
arithmetic-formula credit.
