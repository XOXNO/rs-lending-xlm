# Protocol 28 native Price Aggregator constructor rejection

The [metered fixture](../../../tests/test-harness/tests/price_constructor_metered.rs)
registers the release Price Aggregator Wasm at a fixed contract address using
its deployment constructor during setup. It then passes an XDR-encoded
ordinary invocation of `__constructor` to the locked Soroban Host's
`invoke_host_function` entry point. The enforced footprint is empty and the
call carries an exact source-account authorization entry. Diagnostics are off
and the Host receives no module cache.

```sh
verification/soroban/production/price-constructor-metering.sh /path/to/v2.1.0-wasm
```

The runner copies the four release artifacts, checks their pinned SHA-256
digests, and runs the named test with the locked dependencies. The harness locks
`soroban-env-host` to `28.0.2`. [Release pins](../supply/v2.1.0.sha256) · [Cargo.lock](../../../Cargo.lock)

## Host entry and result

The enclosing entry point meters decoding of `SorobanResources`, creates
enforcing storage, and meters decoding of the authorization entries, host
function, and source account. The ordinary invocation converts its name and
arguments to Host values before calling `call_n_internal` with external call
parameters. That function rejects a reserved name with
`Context/InvalidAction` before resolving or instantiating the contract.
The entry point returns empty ledger changes and contract events for a failed
invocation. [XDR admission](https://docs.rs/crate/soroban-env-host/28.0.2/source/src/e2e_invoke.rs) · [Host call dispatch](https://docs.rs/crate/soroban-env-host/28.0.2/source/src/host/frame.rs)

The fixture checks these exact outcomes, using the locked Host's default cost
models and modifying only the primary limits in its budget boundary cases.

| Input or limit change | Rejection boundary and status |
| --- | --- |
| Valid XDR with default budget | Host-function result is `Context/InvalidAction`. It charges 35,418 CPU instructions and 2,986 metered memory bytes. |
| CPU limit 35,418 and memory limit 2,986 | Host-function result is `Context/InvalidAction`. |
| Either exact limit reduced by one, with the other held fixed | Host-function result is `Budget/ExceededLimit`. |
| Either limit zero, with the other held at its exact boundary | The enclosing entry point returns `Budget/ExceededLimit` before returning an invocation result. |
| Final byte of the host-function XDR removed, with default budget | The enclosing entry point returns `Context/ExceededLimit` during XDR admission. |

Every case checks zero `WasmInsnExec`, `VmInstantiation`, and
`VmCachedInstantiation` charges. Each returned invocation result also carries
no committed ledger changes or contract events. The enclosing entry point
has no ledger or event result on admission failure. The deserialization
tracker accounts for all four encoded inputs in the admitted case and only
resources, authorization, and the host function in the truncated case.

The [reviewed linked model statement](../price-aggregator/PriceConstructorSpec.lean)
establishes the dispatcher result after typed request admission. This fixture
provides a metered native observation for one fixed Protocol 28 XDR input.
General correspondence still requires a relation for XDR decoding, native
resource checks and network cost configuration, and the typed linked-model
request. The fixture also leaves transaction-envelope validation, fees, and
deployment metering outside its boundary.
