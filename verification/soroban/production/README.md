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
