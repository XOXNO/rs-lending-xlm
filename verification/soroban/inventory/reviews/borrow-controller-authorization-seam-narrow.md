# Borrow Controller authorization seam narrow review

Reviewer: `/root/borrow_completion`

Decision: approved for internal kernel/artifact seam registration only.

Reviewed inputs:

- `BorrowAuthorization.lean` SHA-256
  `99280dbc0b37fe20ea28f29ddbe283b62859408f8e8ae80bd56aface9d9da824`;
- Controller Wasm SHA-256
  `53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b`;
- release manifest SHA-256
  `514a6c2572c8f8b591d2b86c4e47be63575ddbe843d2fe21cedcb2903bb1af06`;
- Soroban Lean `681b149eb63acc88f7688628dc5cf112d15c0900`.

The reviewed source is also the executable artifact checker. Its `main`
requires one Controller Wasm path and fails unless both
`controllerBorrowAuthorizationChecked` and
`controllerBorrowPauseGuardChecked` accept the loaded protocol-28 module.

The exact audited declarations are:

- `LendingBorrow.controllerBorrowAcceptedReceiverEntersPauseGuard`;
- `LendingBorrow.controllerBorrowEntersPauseGuard`;
- `LendingBorrow.controllerBorrowUnpausedReachesAuthorization`;
- `LendingBorrow.controllerBorrowPausedRejectsBeforeAuthorization`;
- `LendingBorrow.controllerBorrowLinkedCallerAuthorization`;
- `LendingBorrow.controllerBorrowLinkedRejectsWrongSource`;
- `LendingBorrow.controllerBorrowCallerAuthorization`;
- `LendingBorrow.controllerBorrowRejectsWrongSource`.

They cover the checked continuation from an already accepted optional-receiver
record into the pause helper, the reached unpaused and paused decisions, exact
Controller error 1000 before authorization, and the reached linked
source-account authorization success or wrong-source trap. The theorems retain
their local code, stack, object-decoding, memory, unsigned-authorization and
resource premises; they do not manufacture public-entry reachability.

The source compiled with warnings as errors and all eight embedded
`#audit_soroban_theorem` commands passed. Its exact-artifact executable printed
`Controller borrow receiver continuation, pause guard and caller authorization
match.` A review-only negative control replaced Controller `f226` with
`unreachable`; the structural checker rejected the corrupted module.

Excluded from approval: public Borrow argument decoding and allocation;
account-id decoding; execution of the optional-recipient decoder; the
flash-loan-ongoing check after authorization; account existence and
owner/delegate authorization; external-recipient guards; payment aggregation;
the linked Pool call; every financial effect and event; exact outer rollback;
and the success return. There is no same-hash native or generated-Lean Borrow
endpoint replay for this seam. `replay_credit=false`, `whole_endpoint=false`,
and the Borrow inventory remains `0/50` fully evidenced branches.
