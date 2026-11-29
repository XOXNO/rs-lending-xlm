# Controller and Pool export inventory

The checker compares three interfaces for each pinned `controller.wasm` and
`pool.wasm` artifact. It reads the Wasm exports, the embedded Soroban contract
spec, and the Rust `#[contractimpl]` signatures at the release tag. It also
compares the current Rust signatures to the `v2.1.0` spec.

## Check the inventory

Install Python 3, the Stellar CLI, and WABT. Fetch both Git tags. Put the
`controller.wasm` and `pool.wasm` artifacts for each tag in its own directory.
Run the checker from the lending repository.

```sh
python3 verification/soroban/inventory/check.py \
  --v2.0.0 /path/to/v2.0.0 \
  --v2.1.0 /path/to/v2.1.0
```

Each release has 74 Controller function exports and 25 Pool function exports.
Each Wasm module also exports `memory` and the global `_`. The two releases
have identical function signatures. The Controller spec gains
`UpdatePositionManagerEvent` in `v2.1.0`. The Pool spec has identical entries.

`inventory.json` records the source and artifact pins, function and type
indices, and non-function spec entry hashes. A spec function must map to a
defined Wasm function with one `i64` per argument and one `i64` result. The
Soroban spec and Rust signatures also agree on the higher-level types.

`working_source` records the current Rust entrypoint file hashes and paths
that differ from the `v2.1.0` checkout outside `tests/` and `verification/`.
It tracks source parity. The Wasm checks use the supplied release files.

Pass `--emit` to print a candidate inventory to stdout. Review the output
against `inventory.json` before replacing it.

## Read the evidence

`evidence.json` registers selected lending proof and replay evidence. Each entry names the
property, relevant exports, exact declarations, and proof or replay boundary.
The checker confirms that registered exports and declarations exist. It also
checks the hashes of files that contain referenced declarations.

Run the [linked proof and replay checks](../README.md#run-the-release-checks)
for all four lending operations and the [Aeneas proof
build](../../aeneas/README.md) for the extracted contracts and arithmetic.
Each operation guide lists its remaining export-to-commit obligations.
