# Pool endpoint evidence

The branch inventory is pinned to the v2.1.0 Pool Wasm and release source. It
covers all 25 function exports, including the constructor. Each entry names
the outcome and its source location. The order in the file is for inventory
lookup. First-error precedence still has to be proved from the executing path.

The inventory groups transitive checked arithmetic, Host failures and callee
failures into families. Closing those obligations requires a range or
reachability proof for each call site, or an exact propagated outcome when a
site can fail. The owner-missing entries and constructor's already-initialized
owner branch also require reachability arguments. Constructor success uses the
Host deployment entry.

## Market reserves

The enforcing native fixture invokes the released Pool Wasm over seeded market
state and compares the complete native ledger snapshot, including values and
TTLs. It sets both market lifetimes exactly at the shared renewal threshold
before the first call, then checks a successful warm read with no grants.
The missing-market call must return contract error 30, preserve the ledger and
commit no events. The linked Lean replay runs the same released artifacts and
matches the cash return, projected ledger, and committed events.

`MarketTtl.lean` proves the exact lifetime update for both live, admitted
persistent market keys in the storage model. It checks that the Pool reserve
export reaches the compiled renewal dispatcher, that the dispatcher has two
extension helper calls, and that the helper calls the persistent-storage
extension import with the proved threshold and bump operands. It audits both
theorem declarations with the pinned Soroban Lean axiom checker. The remaining
endpoint proof needs to derive the storage premises and compose argument
decoding, the cash read, both Host calls, result encoding and rollback from
the public request.
