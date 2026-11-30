# Lending refinement overlay

This package provides the project-owned, Verity-like proof boundary for the
lending contracts. It imports Soroban Lean at the unchanged commit
`681b149eb63acc88f7688628dc5cf112d15c0900`.

The layer separates four obligations:

1. `FnSpec.Satisfies` proves the readable source or Aeneas model.
2. `WasmFunction.RefinesWithoutResource` binds that exact model and spec to one
   exact function body in a pinned Wasm artifact.
3. `EndpointSpec` inventories reachable public branches, exact results, dynamic
   writes, framing, and rollback.
4. `LinkedEndpoint.Satisfies` executes the request through
   `LinkedLedger.runExport` and `Transaction.step`.

Resource-conditional refinement is diagnostic only. It earns no source or
endpoint credit. Site-level memory and offset proofs remain private lemmas under
the strict function refinement theorem.

Run the focused gate with a local Git checkout that contains the pinned Soroban
Lean revision:

```sh
verification/soroban/refinement/run.sh /path/to/soroban-lean
```

The audit commands require transparent named models, specs, bindings, requests,
and endpoint specs. They reject unsupported axioms, stale artifact names,
model/spec mismatches, indirect refinement propositions, and linked properties
that do not execute the exact loaded registry. Refinement bindings are
representation-only: the audit follows their transitive dependency graph and
rejects any binding that depends on the reviewed source model or specification.

This package does not itself verify a lending endpoint. Each flow must still
provide its source theorem, exact-artifact refinement, linked endpoint theorem,
reviewed branch inventory, native replay, and production correspondence.
