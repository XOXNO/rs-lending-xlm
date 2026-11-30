# Position NFT release evidence

[branches.json](branches.json) inventories the 19 function exports in the
v2.1.0 Position NFT Wasm. The top-level keys pin the release source and Wasm
SHA-256. Local branch references come from the pinned release tree. The
`crate` field identifies a dependency pinned by that release's
[Cargo.lock](../../../Cargo.lock). Each branch marked with `reachability`
needs a proof that establishes the named invariant or accounts for its
failure. The inventory records contract branches. Host ABI validation,
footprints, authorization trees, storage availability, and budget errors
need linked proofs at the relevant call boundary.

Run the checks against the pinned Git dependency and release artifacts.

```sh
verification/soroban/position-nft/run.sh /path/to/soroban-lean-git /path/to/v2.1.0-wasm
```

[TotalSupplyReturn.lean](TotalSupplyReturn.lean) proves the
`total_supply` wrapper encodes every U32 lookup result as a canonical
Soroban value. The checker ties the instruction sequence to the loaded export
and audits the theorem. The lookup proofs execute the
instance-storage presence call and, when the counter is present, the storage
get call through the linked Host. Both follow the exact VM return frames.
They assume the compiled key helper has returned a wire value decoding to
`[TotalSupply]` and that two locals fit the VM limits. The present proof
also assumes a U32 stored value. The checked lookup proofs start at the
handoff from the key builder.

The checked entry reaches the compiler's key-building frame. The proof
connects the initialized enum descriptor and symbol bytes to the linked
symbol import and checks the exact reference read back from its return
buffer. It separately checks the one-element vector import when the expected
handle is already written to its argument buffer. The intermediate guest
copies, complete key return, and outer commit still need composition.

The existing [owner-of segments](../supply/OwnerOfEntry.lean) cover decoding,
the persistent owner lookup, and the TTL handoff.

The [native test](../../../tests/test-harness/tests/position_nft_linked_wasm.rs)
checks an initialized collection with no supply counter and mints two tokens
under Controller contract authorization. It invokes the Position NFT directly with exact source-account
invocation trees. Every replay uses the enforcing native Host, compares the
committed events and full native ledger with the SDK snapshot, and verifies
ledger rollback on rejection. The [Lean replay](Replay.lean.in) checks the
same 34 requests, results, effects on projected ledger rows and TTLs, and
committed events in the linked Host model. It grants a write to an absent
temporary token approval key in transfer cases because transfer deletes it
even when the key is absent both before and after the invocation. The replay
checks the resulting absence of that key.

The replay covers metadata, ownership, balances, supply, enumeration, token
URI, renewal, approval expiry and authorization, self-transfer clearing token
approval, operator movement with owner-list swap-removal, and operator
revocation. The constructor and mint are fixture setup, with further linked
evidence required for their endpoint branches. All 19 exports still require
complete reviewed endpoint proofs. Metered production correspondence remains
a separate obligation.
