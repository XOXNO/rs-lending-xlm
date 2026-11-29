# Borrow proof and replay

The checked Controller prefix enters the pause helper and saves the real
Borrow continuation. After the inner pause reader returns zero, the
compiled path resumes and reaches linked caller authorization. A one
result traps with Controller error 1000 before authorization. Deriving
the inner return from instance storage remains open.

The release check reads Controller v2.1.0 at Protocol 28. It locates the
`borrow` export, its caller authorization call site, and the Soroban
`a/0` import. Lean follows the checked call site from the original caller
parameter local into the helper and linked source-account authorization.
On success it reaches the subsequent flash-loan check with the updated
authorization tracker. A wrong source account traps before that check,
preserving the host state and Wasm instance. This segment assumes unsigned
source-account authorization and starts after the preceding guard returns,
with the caller account already represented by an object handle.

The Pool release check locates the `borrow` export, its owner check, and
the exact continuation after that call. Given a decoded `Owner` key and
an existing instance entry, Lean follows the linked `l/0` presence check
into the getter's read branch. It then follows the linked `l/1` read, the
scratch record's flag and address loads, and the `a/0` authorization import.
A matching direct invoker resumes `borrow` after the helper restores the
scratch stack pointer. A different invoker without a matching grant traps
before `borrow` resumes. The trace starts after the key constructor returns.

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

The [extracted accounting theorem](../../aeneas/lean/PoolAeneas/Proofs/ValueCeiling.lean)
proves that successful borrow satisfies
`ceiledDebt × RAY ≤ maxUtilization × flooredSupply`, including a configured
100% ceiling. It uses conservative debt and supply rounding and the final
supply guard. Its premises include a synchronized Pool cache, valid market
accounting, asset decimals at most 18, and representable RAY scaling.

The replay covers these fixture inputs. Full symbolic coverage still needs
to connect export entry and argument decoding to this call site and establish
the contract's ownership, spoke, Pool, token, risk, and rollback steps for
all admitted states. Production correspondence for enforcing, metered host
execution is a separate open obligation.
