# Price Aggregator deployment constructor

This checkpoint covers the decoded Protocol 28 `CreateContractV2` host
operation for an address preimage and the v2.1.0 Price Aggregator executable.
Its ordinary public invocation rejection has separate evidence. [Public entry evidence](README.md)

```sh
verification/soroban/price-aggregator/run-deployment.sh /path/to/soroban-lean /path/to/v2.1.0-wasm
```

The runner uses the four release hashes and a built, clean Soroban Lean
checkout at `681b149eb63acc88f7688628dc5cf112d15c0900`.
It runs the kernel and axiom audits and the enforcing native and linked model
fixtures.

## Checked composition

- An account deployment without an authorization grant returns
  `Auth/InvalidAction` before looking up the requested executable or creating
  an instance. The outer transaction preserves the entire ledger. The
  reviewed statement for `deployment_no_deployer_grant` selects the exact
  Price Aggregator bytes from the pinned release registry.
  [Reviewed statement](PriceDeploymentNoGrantSpec.lean)
- An exact source-account grant binds the deployer, salt, executable and owner
  argument. Given ledger metadata, a fresh derived instance slot, a writable
  footprint for that slot and a present executable, creation consumes the
  grant root and stages the instance with the configured minimum lifetime.
- If that staged creation's linked Wasm constructor returns void, the public
  Host operation returns the derived address and commits the child frame's
  storage, lifetimes and events.
- If the staged creation's linked constructor traps with a recoverable error,
  the public Host operation returns `Context/InvalidAction` and rolls back
  the entire ledger.

The last two results require a premise about execution of the staged
constructor. The source-account path is checked here. Signed and
custom-account deployment authorization require separate evidence.
[Lean bridge and audits](DeploymentCreation.lean)

## Paired release fixture

Both fixtures start at ledger 100 with the same zero network ID, source
account, distinct proposed owner, salt, release code entry, and derived
address. The initial code lifetime ends at ledger 109. The enforcing native
Host accepts exactly one read-only code entry and a read-write footprint slot
for the initially absent instance. The linked model uses the same footprint.

| Call | Exact observed outcome |
| --- | --- |
| Valid owner, no deployer grant | `Auth/InvalidAction`, with no committed ledger changes or events. |
| Source-authorized creation with a U32 owner argument | `Context/InvalidAction`, with no committed instance, owner, lifetime changes, or events. |
| Source-authorized creation with the proposed address | Returns the derived contract address and stores the proposed owner in the instance. The code and instance are both live through ledger 3,110,499. The sole committed event has topic `ownership_transfer_completed` and data `{new_owner: owner}`. |

For the rejected calls, the native fixture checks empty ledger and event
deltas. The linked fixture checks that the instance and owner stay absent and
the code lifetime is restored. The successful native fixture checks the exact
two ledger changes, executable hash and instance storage. The successful
linked fixture checks the corresponding owner slot, executable, lifetimes and
event. [Native fixture](../../../tests/test-harness/tests/price_aggregator_deployment_linked_wasm.rs) · [Linked fixture](DeploymentReplay.lean)

The next proof seam is the staged `runChild` transition for a resolved Wasm
constructor. A symbolic child-frame execution theorem must derive the owner
write, event, TTL extension, and void return, or the exact first trap, from the
released instructions and linked imports. The concrete replay exercises these
effects for one fixture. Metered production correspondence remains separate.
