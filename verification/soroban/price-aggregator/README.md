# Price Aggregator endpoint evidence

[branches.json](branches.json) lists source obligations for the ten function
exports in the v2.1.0 Price Aggregator Wasm. The inventory records source sites
from release commit `72879c0935502441d0ce2f9bcce4468c85d8b3b5`. Some listed guards
need an impossibility proof from reachable registry states, including an
existing owner at construction and an indexed dependent with no stored
configuration. SDK decoding, Host resource failures, and external callback and
authorization families need additional case refinement.

## Public entry proof

`__constructor.direct_constructor_call` has a kernel- and axiom-audited Lean
theorem at the Protocol 28 public invocation boundary. It proves the exact
`Context/InvalidAction` outcome before artifact resolution or authorization for
any model ledger, argument list, grants, and fuel. The outer transaction
preserves the entire ledger and has no committed invocation result. The runner
checks that the pinned Price Aggregator Wasm actually exports
`__constructor` and replays this failure in the enforcing native Host. The
successful deployment constructor has its own obligation.

`get_owner` has a kernel- and axiom-audited proof of the return-instruction
suffix. It starts after prior instructions have placed an owner word at the
top of the stack and an i32 presence flag in local 1. A zero flag selects the
void word `2`. A nonzero flag selects the original owner word. The proof
preserves the rest of the operand stack. A complete endpoint proof still needs
to establish how the storage lookup supplies these operands, how the owner
word decodes, and how the invocation finishes and commits its TTL effects.

## Paired replays

Run with a built Soroban Lean checkout at
`681b149eb63acc88f7688628dc5cf112d15c0900` and a directory containing the four
release artifacts.

```sh
verification/soroban/price-aggregator/run.sh /path/to/soroban-lean /path/to/wasm
```

The native test instantiates the exact Price Aggregator Wasm with an empty
registry and a known owner. The enforcing Host and linked model run these
requests with the same initial ledger and source-account invocation trees.
They compare exact return values or errors, projected ledger entries and
lifetimes, and committed events on success. The native harness additionally
checks its entire ledger and the absence of committed events on rejection.

| Export and branch | Fixture outcome |
| --- | --- |
| `__constructor.direct_constructor_call` | Public call from the stored owner returns `Context/InvalidAction` even when the call carries a matching source grant. |
| `get_owner.owner_present` | Another source account reads the stored owner. |
| `oracle.unregistered_oracle` | Unregistered reference returns `None`. |
| `prices.empty_prices` | Empty input returns an empty map. |
| `quotes.empty_quotes` | Empty input returns an empty map. |
| `quotes.missing_oracle`, `quotes.cached_duplicate` | Duplicate missing reference returns one unusable status with code 216 and zeroed price fields. |
| `prices.missing_oracle` | Duplicate missing reference rejects with code 216. |
| `price_spread.missing_oracle` | Missing reference rejects with code 216. |
| `set_sanity_band.owner_authorization_failed` | Non-owner call returns `Auth/InvalidAction` before registry or bounds validation. |
| `set_sanity_band.missing_oracle` | Owner-authorized call returns code 216 before checking reversed bounds. |

The fixture exercises no live provider. Further proofs must state the
admitted provider inputs and exact nested call effects, then establish the
contract's normalization, staleness, tolerance, rounding, and fail-closed
consumption of those inputs. Signed and contract-account authorization,
symbolic storage and TTL effects, nonempty valid prices, configuration writes,
and metered production correspondence remain open.


[Deployment checks](DEPLOYMENT.md) cover the separate Host creation entry.
The [audited renewal step](OwnerRenewal.lean) ties the getter's deployed
lifetime helper to its exact import and operands. It proves the linked
return or trap and the associated lifetime projection. The public getter
still needs the owner storage read and entry-to-commit composition.
