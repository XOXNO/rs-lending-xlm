# Release Wasm export inventory

The checker reconciles the pinned Wasm export tables with their embedded
Soroban contract specs. It also checks explicit entrypoint signatures against
the tagged Rust source and the working tree.

## Check the inventory

Install Python 3, the Stellar CLI, and WABT. Fetch both Git tags. Put the
four pinned artifacts for `v2.1.0` in one directory and the historic
`controller.wasm` and `pool.wasm` artifacts for `v2.0.0` in another.
Run the checker from the lending repository.

```sh
python3 verification/soroban/inventory/check.py \
  --v2.0.0 /path/to/v2.0.0 \
  --v2.1.0 /path/to/v2.1.0
```

`v2.1.0` has 128 function exports including constructors. The Controller
has 74, Pool has 25, Position NFT has 19, and Price Aggregator has 10.
The historical `v2.0.0` comparison covers the Controller and Pool.
Their function signatures match in both releases. The Controller spec gains
`UpdatePositionManagerEvent` in `v2.1.0`. The Pool spec has identical entries.

`inventory.json` records the release source and artifact pins, function and
type indices, and non-function spec entry hashes. Each spec function must map
to a defined Wasm function with one `i64` per argument and one `i64` result.
For the Position NFT's 13 inherited trait methods, the checker reconciles
the names and signatures between the embedded contract spec and the Wasm ABI.
It reads the six explicit methods from the tagged Rust contract.

Check the current release on its own with this command.

```sh
python3 verification/soroban/inventory/check.py --check-candidate /path/to/v2.1.0
```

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
