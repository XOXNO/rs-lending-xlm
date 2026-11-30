# Pool borrow debt writeback before the entry ceiling

Reviewer `/root/funds_liq_review` approves
`LendingBorrow.PoolBorrowDebt.loaded_borrow_writes_exact_debt_before_entry_ceiling`
for an internal kernel and artifact record.

## Checked behavior

The theorem starts at the checked f109 instruction sequence after the positive-mint guard. It executes two f66 additions with the same minted debt-share limbs. It writes the exact signed sums to the position and cached market debt and reaches the f95 call with its market pointer above the saved stack. The trace preserves the linked Host state and memory size. The only permitted memory changes are the 16-byte f66 scratch region, the 16-byte position record, and the market debt limbs at cache offsets 32 and 40.

The theorem assumes the actual suffix of the checked mint arm and typed locals for both pointers, the scratch pointer, the minted limbs, and the temporary slot. It requires five local slots for f66. The three regions must be ordered, disjoint, and in bounds. Each addition must fit signed i128. The signed equalities concern the sums of the already computed minted share count and the entry-state debt values.

## Verification

- Clean Lean 4.36.0-rc2 compilation with warnings as errors, one axiom audit, and explicit kernel replay passed.
- `PoolBorrowCashCheck.lean` accepted the SHA-256-pinned Protocol 28 Pool and rejected the Controller bytes.
- The artifact predicates rejected changes to the first f66 call, the f95 call, and the high-limb result store in f66.
- A call to the pinned f109 from initialized VM memory reached the exact suffix after the positive-mint guard. It minted 10,000 shares and reached f95 with position debt 10,017 and market debt 10,023. The run confirmed the expected stack and every byte outside the three write regions.

## Open obligations

The connection from the public Pool invocation to the checked frame, derived mint arithmetic, overflow rejection, f95 execution, cash and token effects, authorization, storage commit, and outer rollback remain open in this review. The record receives no arithmetic formula, native replay, endpoint, or production correspondence credit.
