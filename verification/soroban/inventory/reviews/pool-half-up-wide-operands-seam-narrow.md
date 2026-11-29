# Pool signed widening and operand stores

Reviewer `/root/funds_liq_review` approves
`LendingVerification.PoolHalfUp.loaded_pool_boxes_rounding_operands`
for an internal kernel and artifact seam record.

## Checked behavior

The theorem starts at a call to Pool f169. It executes all three calls to f170 and the linked `i/g` Host import. It returns to the saved caller stack and continuation. The three handles at byte offsets 0, 8, and 16 each decode to the exact signed integer represented by their original 128-bit limbs. The final object table adds those three objects in operand order. The proof preserves the memory size and every byte outside the 24-byte destination range.

The theorem requires seven local slots, room for three guest object indices, an exported memory, and an in-bounds destination. Its operand quantifiers include the entire signed 128-bit range and a zero denominator. The theorem establishes operand boxing for those inputs.

## Verification

- Clean Lean 4.36.0-rc2 compilation with warnings as errors, one axiom audit, and explicit kernel replay passed.
- `PoolHalfUpValuationCheck.lean` accepted the Protocol 28 v2.1.0 Pool. The independent check compared the Pool bytes against the release SHA-256.
- The execution checker rejected changes to the f169 store offset, the f170 signed shift, and the `i/g` import. The independent hash check rejected the Controller Wasm.
- Two linked VM executions used the signed i128 minimum and maximum with denominators three and zero. Both satisfied the proof premises and produced the exact handles and signed values. Both preserved the caller stack and all memory outside the destination range.

## Open obligations

The public call path, the operation order and quotient executed by f181, half-up rounding and result representability, and committed endpoint effects remain open in this review. The evidence receives no formula, endpoint, native replay, or production correspondence credit. The two executable checks start from an internal VM frame.
