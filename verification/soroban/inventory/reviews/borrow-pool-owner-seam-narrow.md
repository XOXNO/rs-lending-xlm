# Borrow Pool owner seam narrow review

Reviewer: `/root/borrow_completion`

Decision: approved for internal kernel/artifact seam registration only.

Reviewed inputs:

- `PoolBorrowOwner.lean` SHA-256
  `477088cb05d29bcc6fe082c1c7a6fc44478ba9b5ba26c9da1486d86a06642e46`;
- Pool Wasm SHA-256
  `808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928`;
- release manifest SHA-256
  `514a6c2572c8f8b591d2b86c4e47be63575ddbe843d2fe21cedcb2903bb1af06`;
- Soroban Lean `681b149eb63acc88f7688628dc5cf112d15c0900`.

The reviewed source is also the executable artifact checker. Its `main`
requires one Pool Wasm path and fails unless the Borrow owner resume, owner
getter, and instance-presence shapes all accept the loaded protocol-28 module.

The exact audited declarations are:

- `LendingBorrow.PoolOwner.poolOwnerPresenceSelectsGetter`;
- `LendingBorrow.PoolOwner.poolOwnerReadWritesRecord`;
- `LendingBorrow.PoolOwner.poolBorrowOwnerResumesAuthorized`;
- `LendingBorrow.PoolOwner.poolBorrowOwnerTrapsBeforeResume`;
- `LendingBorrow.PoolOwner.poolOwnerSelectsPresentBranch`;
- `LendingBorrow.PoolOwner.poolOwnerAllowsDirectInvoker`;
- `LendingBorrow.PoolOwner.poolOwnerRejectsUngrantedInvoker`.

They cover the reached instance-owner presence/read path, Address-tagged owner
record, direct Controller-owner authorization success, and ungranted-invoker
authorization trap before the Borrow continuation resumes. The theorems retain
their local storage, TTL, object-table, call-frame and authorization premises;
they do not prove that the public Controller request reaches this Pool state.

The source compiled with warnings as errors and all seven embedded
`#audit_soroban_theorem` commands passed. Its exact-artifact executable printed
`Pool borrow uses the checked owner lookup and authorization gate.` A
review-only negative control replaced Pool `f124` with `unreachable`; the
Borrow-owner checker rejected the corrupted module.

Excluded from approval: Controller-to-Pool request construction and routing;
the absent or malformed owner outcomes outside the reviewed present-owner
path; positive amount, reserve and liquidation-buffer checks; wide debt
conversion and rounding; position and market debt accounting; entry-ceiling
and utilization gates; cash debit; token payout; mutation-vector encoding;
events; exact outer rollback; and the success return. There is no same-hash
native or generated-Lean Borrow endpoint replay for this seam.
`replay_credit=false`, `whole_endpoint=false`, and the Borrow inventory remains
`0/50` fully evidenced branches.
