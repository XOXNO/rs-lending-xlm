# Flash position collateral minimum narrow review

Reviewer: `/root/borrow_completion`

Decision: approved for internal branch-batch registration only.

Reviewed source:

- `FlashPositionMinimum.lean` SHA-256
  `1d00b74f9363803227bbb3d51d2e751468530675898d4abb25a317ac6243d2c2`;
- repository `FlashPositionMinimumCheck.lean` SHA-256
  `9951e5de5f3d2c0395b4fe4b524cc2b9e3c7a3a5a432a812d515a4a3888292be`;
- Controller Wasm SHA-256
  `53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b`;
- Soroban Lean `681b149eb63acc88f7688628dc5cf112d15c0900`.

The exact reviewed theorem types are:

- `LendingStrategy.FlashPositionMinimum.min_flag_exact`;
- `LendingStrategy.FlashPositionMinimum.loaded_flash_position_accepts_collateral_minimum`;
- `LendingStrategy.FlashPositionMinimum.loaded_flash_position_rejects_collateral_shortfall`.

They cover the signed-i128 inclusive collateral-minimum comparison at `f373`,
equality success, and a one-unit shortfall returning exact contract error 504
with rollback and no committed events in the same-hash native and Lean replay.

Excluded from approval: the callback and measurement prefix; `ReceiptGate`;
all Finalize, Risk, Health, Store, Reject and Rollback modules; `f211`, `f149`,
`f194`, deposit, persistence, floor and LTV composition; public-entry or whole-
endpoint claims; and metered production correspondence.
