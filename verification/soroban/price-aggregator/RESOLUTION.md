# Missing oracle resolution

The [Lean proof](PriceResolutionError.lean) checks two instruction segments
between an absent registry result and the exact linked Host error in
`prices` and `price_spread`. The proof checker decodes the v2.1.0 Price
Aggregator Wasm and checks the shared resolution calls, critical instruction
sequences, and error table entry. Run it with the built, pinned Soroban Lean
checkout and the release artifacts.

```sh
verification/soroban/price-aggregator/run-resolution.sh /path/to/soroban-lean /path/to/v2.1.0-wasm
```

- `loaded_absent_oracle_selects_missing_path` starts immediately after the
  selected configuration lookup. Its premises are a valid scratch pointer
  and a readable first result word containing void. It executes the compiled
  guard and reaches the continuation that pops the resolving key, clears the
  observation flags and writes error 216. Reaching the continuation preserves
  the prior Host state, memory and operand stack.
- `loaded_oracle_not_configured_traps` starts at the hard resolution error
  tail with 216 selected in local 3. With sufficient local capacity and the
  readable error table word, it executes the table-backed encoder and the
  shared failure wrapper. The linked `x/5` Host import traps with exact
  contract error 216. This segment preserves the Host state and Wasm instance
  at its entry. The artifact checker verifies the table word in initial
  instantiated memory.

The existing [read and authorization replay](README.md#paired-replays)
exercises `prices.missing_oracle` with duplicate keys and
`price_spread.missing_oracle` with one key. Both fixtures use an empty
registry and require no provider responses. The remaining symbolic proof
must connect the actual registry miss to the void word, derive the
error-record writes and hard error selection, preserve the static table across
earlier code, and relate the trap to the outer invocation rollback. First
errors after earlier successful keys also need an argument for their
provider effects and batch order.
