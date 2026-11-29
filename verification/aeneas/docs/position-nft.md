# Position NFT refinement model

The Position NFT is implemented mostly by `stellar-tokens` 0.8.0, not by pure
Rust functions in this repository. The current Aeneas extraction therefore has
no useful Position NFT body to prove. The Lean library makes that gap explicit
with `positionAeneasExtractionAvailable = false`; it does not relabel a
hand-written model as extracted code.

## What the pure model covers

`PositionNftModel` gives executable state transitions for the financially
material writers inherited by or implemented in the contract:

- sequential controller-only mint and controller-only burn;
- direct and delegated transfer;
- per-token approval and approval-for-all, including revocation and ledger
  expiry;
- owner and global dense enumeration with the exact swap-with-last removal;
- owner records, balances, total supply, approval clearing and never-reused
  token identifiers;
- exact first-error ordering for modeled OpenZeppelin failures; and
- atomic error interpretation, so no state is committed on a rejected step.

The `Invariant` definition records the intended correspondence between owner
records, both enumerations, balances, total supply, `u32` bounds, issued-id
history and approvals. The initial state theorem proves the constructor state,
and preservation theorems cover mint, burn, direct/delegated transfer,
per-token approval and approval-for-all. Each branch theorem is exact for the
abstract transition on any model state. Correspondence from those abstract
states to production storage is claimed only for states satisfying the
canonical invariant, and still depends on the explicit index-map refinement
obligation. The model therefore does not claim production behavior for malformed
OpenZeppelin index-map storage. Unreachability lemmas distinguish canonical
endpoint behavior from corruption diagnostics. `NegativeControls.lean` exercises depleted identifiers, nonexistent
tokens, incorrect ownership, missing/expired authority, broken enumeration,
balance and supply underflow, and recipient overflow.

The model follows the production order in OpenZeppelin 0.8.0. For example,
delegated transfer checks token existence and spender approval before the base
update checks the supplied owner. Burn removes ownership and emits its logical
event before enumerable removal, but a later error returns no committed pure
state.

## Pure functions to extract or refine later

The useful extraction boundary is smaller than the contract entrypoints:

1. sequential token-counter increment;
2. base ownership and balance update;
3. token/operator approval decision;
4. owner and global swap-with-last enumeration;
5. total-supply increment/decrement; and
6. composition of those helpers for mint, burn and transfer.

If dependency extraction becomes available, each extracted helper should be
proved equivalent to its corresponding executable definition before endpoint
theorems consume it.

## Soroban Lean boundary

The pure model does **not** prove Host behavior. `sorobanBoundary` is the
fail-closed inventory that remains for linked Soroban Lean and native replay:

- exact v2.1.0 Wasm hash, ABI dispatch, argument decoding and result encoding;
- `require_auth` principals and authorization trees, including controller-only
  mint/burn and the intentional absence of holder authorization on burn;
- storage-key encoding, instance/persistent/temporary durability, TTL bumping,
  auto-restore, footprint admission and rent/resource behavior;
- event topics, data, order and actual publication;
- imported Host errors and exact first-error precedence;
- linked Controller calls into the Position NFT;
- refinement from dense owner/global lists to OpenZeppelin's
  `OwnerTokensIndex` and `GlobalTokensIndex` maps, including malformed-map
  failures;
- eager token-approval and operator-approval Host reads performed by production
  `transfer_from`, even when an earlier Boolean term already authorizes;
- same-owner transfer writes and event publication, which remain observable
  Host effects despite the pure accounting frame; and
- permissionless `renew` existence checking plus exact owner, balance and
  instance TTL extension order and failure behavior;
- nested child commit/rollback and outer transaction rollback;
- malformed returns, memory/local/fuel/depth limits; and
- separate production metering correspondence.

No endpoint is complete until those obligations are attached to the exact
pinned Wasm and pass the reviewed theorem/native-replay gate.
