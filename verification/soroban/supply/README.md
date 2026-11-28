# Controller supply replay

This checkpoint exercises the exact compiled Controller, Pool, Position NFT, and
Price Aggregator artifacts, plus native Stellar Asset Contracts and a Wasm
Reflector fixture. The Rust test initializes the ledger and runs with explicit
source-account invocation trees. The Lean runner projects the seeded ledger into
the linked Soroban model and replays the same cases.

Build deployment artifacts with the repository's normal build. Also build
`mock-oracle` with the same Stellar CLI and put `mock_oracle.wasm` in the
artifact directory. Then run from the lending root.

```sh
verification/soroban/supply/run.sh /path/to/soroban-lean /path/to/deploy-wasm
```

The runner prints artifact hashes and the foundation commit. The Rust fixture uses
Protocol 28. The Lean replay uses the Protocol 30 linked model with the fixture's
ledger metadata and open footprints. The snapshot projection is specific to these
fixtures. It selects the named artifacts and SACs, and omits the native setup
contracts and unrelated authorization records.

The kernel-checked Aeneas lemmas for checked payment sums and the complete
aggregation function are in `verification/aeneas/lean/ControllerAeneas/Proofs/SupplyPayments.lean`.
Build the Controller Aeneas library to check those lemmas and its axiom audit.
The linked Wasm checks are executable replays over two initialized ledgers.
Symbolic correctness of the entire linked supply transaction and production
host correspondence remain open.
