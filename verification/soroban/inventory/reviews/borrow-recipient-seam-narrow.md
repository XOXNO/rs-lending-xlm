# Borrow recipient decoder seam narrow review

Reviewer: `/root/borrow_completion`

Decision: approved as a kernel-and-artifact seam record only. It has no native
or linked replay credit and grants no endpoint credit.

Reviewed sources and checker:

- `ReceiptSubtraction.lean` SHA-256
  `857640ee3899aa377760478829e295958452fdb7afd9fab24d97249cf61e90e1`;
- `BorrowPublicRecipient.lean` SHA-256
  `4f9008a148d926f3943fafc74319582e608d3b4369edf2a8fb176266b2b18cfe`;
- `BorrowPublicRecipientExecution.lean` SHA-256
  `aacc8e7b376ed9d649f242fb489008f0ac8bb5873e7330ac296d74b28ae4211f`;
- portable `BorrowMatcherCheck.lean` SHA-256
  `2247bb1179d7b60195e63ea84d2f73c82612a56d3f79f9a5a5e4202e9637ef71`;
- Controller Wasm SHA-256
  `53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b`;
- Soroban Lean `681b149eb63acc88f7688628dc5cf112d15c0900`.

The reviewed theorem set covers the exact `f359` Void, Address and invalid-tag
decoder bodies and their local VM executions, plus the checked `f358 -> f359`
call/readback splice, branch selection, return records, and local status-two
rejection. The artifact checker also applies a negative control that replaces
nested returns and requires both shape checkers to reject it.

Excluded: public-entry reachability; authorization and ownership; Pool calls,
payouts or state effects; an outer rollback adapter; an exact public-error
theorem; and any native or linked same-hash replay claim. These omissions are
why this is a seam record rather than a passing replay-backed branch batch.
