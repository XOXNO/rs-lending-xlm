# Borrow proof and replay

The release check reads Controller v2.1.0 at Protocol 28. It locates the
`borrow` export, its caller authorization helper, and the Soroban
`a/0` import. The Lean theorem connects the helper's Wasm steps to the
source-account authorization model. It covers both the authorization update
on success and a trap with the original host state when the caller lacks
source authorization. The theorem starts at the helper frame, where the
caller account is already represented by an object handle.

The Pool release check locates its `borrow` export and the exact call to
the common owner helper. Three Lean theorems follow the Wasm steps after
the owner getter returns. They check the presence flag and load the owner
address word from linear memory. The linked frame accepts the Controller
as a direct invoker when that address matches the owner, and traps if a
different invoker has no matching owner grant. The theorems assume that
the getter has written the owner record. Connecting the getter to the
Pool's instance storage and proving the remaining return steps are still
open.

The native test runs the released Controller, Pool, Position NFT, and Price
Aggregator in a fresh host using Stellar Asset Contracts and a Wasm oracle
fixture. It supplies USDC collateral in setup, then borrows two ETH legs that
merge into one at the spoke cap. It checks the recipient's token credit, Pool
token and cash debit, and the shared debt-share delta across the account,
Pool market, and spoke. The Lean replay runs the same borrow, comparing
return value, projected storage and TTL, token balances, and committed
events with the native observation.

From the same post-borrow state, both replays check five rejection paths.

- The hub market exists but belongs to no listing on the account's spoke.
- A one-unit top-up exceeds the spoke borrow cap.
- The request exceeds LTV-weighted collateral.
- The stated caller lacks source-account authorization.
- The authenticated caller is neither owner nor an active delegate.

The native test compares the full fixture ledger and checks that no events
commit after each rejection. For the late cap and collateral failures,
it also checks the host's discarded diagnostic return from the token
transfer. The Lean replay checks the exact trap and the projected ledger
after transaction rollback.

The replay covers these fixture inputs. Full symbolic coverage still needs
to connect the exported wrapper to the helper and establish the contract's
ownership, spoke, Pool, token, risk, and rollback steps for all admitted
states. Production correspondence for enforcing, metered host execution
is a separate open obligation.
