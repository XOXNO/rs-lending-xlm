# Protocol 28 Wasmi fuel counter proof

The [checker](check_protocol28_wasmi_fuel.py) extracts the fuel counter methods
from the exact Wasmi crate locked by the lending harness. It verifies the
Soroban Host and Wasmi archives and the pinned Soroban Lean checkout. It also
verifies the four release Wasm hashes when given `--artifacts`. It reuses the
fuel proof and external models from Soroban Lean and adds the lazy preflight
fuel check. The extraction checks 13 methods and audits 17 Lean theorems.

Run the checker with the two crate archives from the Cargo cache and the
Charon and Aeneas tools used by the pinned Soroban Lean extraction workflow.
Use a new or empty output directory.

```sh
python3 verification/soroban/production/check_protocol28_wasmi_fuel.py \
  --foundation /path/to/pinned/soroban-lean \
  --artifacts /path/to/v2.1.0/wasm \
  --host-crate /path/to/soroban-env-host-28.0.2.crate \
  --engine-crate /path/to/soroban-wasmi-0.31.1-soroban.20.0.1.crate \
  --output /path/to/new/fuel-proof \
  --charon /path/to/charon \
  --aeneas /path/to/aeneas \
  --aeneas-library /path/to/aeneas/backends/lean
```

The output report records tool, dependency, source, artifact, and
external-model provenance. The native counter proof assumes the reviewed
Aeneas foreign models and the CPU budget projection passed into refill.
The source-only audit uses the current integration pin and connects the
extracted fuel operations to the metered import dispatcher. Run it with
`AENEAS_HOME` set and the locked Cargo archives already fetched.

```sh
bash verification/aeneas/integration/check-settlement.sh --native-entry-fuel
```

Set `LENDING_CONTROLLER_WASM` to an optimized candidate Controller
artifact to check the compiled entry prefixes and generate the
candidate-specific Lean route instances in the same audit. The
`observe_controller_entries.py` command reads Wasmi's compiled code map
by public export name. It verifies the first fuel charge of Supply and
Repay and the complete malformed caller and account-ID prefixes of the
two cleanup entries, including every low-byte tag and each fuel cutoff.
The generated Lean check uses the translated counter and Host settlement
proofs for arbitrary counters and budgets.

Production correspondence still requires relating the reached Wasmi code
and live Host budget to the linked Lean execution and committed effects.


## Metered native replay

The [Price Aggregator constructor fixture](price-constructor-metering.md)
replays a reserved public call with the locked enforcing Host and exact
release artifact. It checks XDR admission, CPU and memory boundary behavior,
the exact rejection, and the absence of guest execution and committed
effects. General native-to-Lean correspondence remains open.

### Position NFT supply reads

The Position NFT fixture deploys the pinned Wasm on Protocol 28, then
queries `total_supply` with a read-only footprint containing the contract
instance and its Wasm code. The second input is captured after two
authorized mints. The enforcing Host decodes the call from XDR and runs
with the locked default cost models, diagnostics off, and no module cache.

```sh
verification/soroban/production/position-nft-supply-metering.sh \
  /path/to/built/pinned/soroban-lean /path/to/v2.1.0-wasm
```

| Supply counter | XDR return | CPU instructions | Metered memory bytes | Wasm instruction charge iterations |
| --- | --- | ---: | ---: | ---: |
| Absent | `U32(0)` | 2,118,212 | 471,543 | 1,541 |
| Present after two mints | `U32(2)` | 2,125,329 | 472,285 | 1,619 |

Both exact budget boundaries admit the invocation. Reducing either limit by
one reports `Budget/ExceededLimit` with no committed changes or events. The
successful calls preserve both input TTLs and emit no events. Linked Lean
replays the same two projected input ledgers and checks the return values and
observable effects. The native checks use the locked Host budget counters.
A general relation between those counters and the linked Lean model remains
open. [Native fixture](../../../tests/test-harness/tests/position_nft_total_supply_metered.rs)
