# Controller malformed bad debt arguments

Reviewer `/root/funds_liq_review` approves the three checked local rejection branches and their matching native cases for a narrow replay-backed record.

## Checked rejection branches

| Entry | Input or local premise | Lean VM outcome |
| --- | --- | --- |
| `clean_bad_debt` | The caller word has a tag other than 77 in the checked f362 inner frame. | `Trap.unreachable` before account decoding. |
| `clean_bad_debt` | The checked f362 post-decoder frame reads error flag 1 at scratch offset 8. | `Trap.unreachable` before caller authorization. |
| `force_socialize_bad_debt` | The checked f374 post-decoder frame reads error flag 1 at scratch offset 8. | `Trap.unreachable` before the owner gate. |

All three VM traces preserve the Host and Wasm instance they receive. The structural review matched each modeled frame's instruction sequence directly to the pinned Controller. The two post-decoder traces assume the f249 error flag. Each trace assumes the corresponding internal frame.

The rollback lemma applies when the supplied runner already returns `Trap.unreachable`. The composition from public invocation through argument marshalling and f249 to the checked frames remains open.

## Verification

- Lean compiled the reviewed modules with warnings as errors. Seven axiom audits and two explicit kernel replays passed.
- The exact checker accepted the Protocol 28 Controller and rejected the Pool at the SHA-256 pin. The aggregate predicate matched the export indices, function types, and complete f362, f374, and f267 bodies.
- Four controls changed the f362 caller branch depth, the f362 decoder branch depth, the f374 decoder trap, and the f267 post-block continuation. The corresponding predicates rejected all four.
- The enforcing native test invoked the actual exports using all four v2.1.0 Wasm hashes. A U32 caller for `clean_bad_debt` and a boolean account ID for each export returned `WasmVm.InvalidAction`. All three cases preserved the ledger entries and expirations and committed zero events.

## Registration boundary

The two `clean_bad_debt` cases and the one `force_socialize_bad_debt` case need explicit malformed-input branch IDs in the inventory. This record covers the local Lean rejection behavior and the named native cases. Symbolic public dispatch, decoder error generation, public trap adaptation, generic rollback composition, and debt settlement remain open. Formula, whole-endpoint, and production correspondence credit are false.
