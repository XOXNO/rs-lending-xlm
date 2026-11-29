# Protocol 28 Wasmi fuel counter proof

The [checker](check_protocol28_wasmi_fuel.py) extracts the fuel counter methods
from the exact Wasmi crate locked by the lending harness. It verifies the
Soroban Host and Wasmi archives, the four release Wasm hashes, and the pinned
Soroban Lean checkout. It reuses the fuel proof and external models from that
checkout. The extraction checks 12 methods and audits 15 Lean theorems.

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
