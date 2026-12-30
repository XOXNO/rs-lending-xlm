# Vault test coverage

## Replay the interface

Build the [standard vault and test fixtures](../AUDIT.md) before running these
commands from the repository root. Set `VAULT_WASM_PATH` to the standard
vault. The short-timelock variant has different constructor bounds.
The factory test `the_factory_cannot_deploy_an_invalid_vault` requires
rejection of a delay of 86,399 seconds, which is valid on the short build.
Keep that test on the standard artifact. Run the [constructor and listing
tests](listing.rs) under both feature settings. For compiled short-build
coverage run the five- and eight-route exits with the matching WASM path.

```sh
VAULT_WASM_PATH="$out/short/vault.wasm" cargo test --locked -p test-harness --test vault route_exit -- --nocapture
```

```sh
make test-vault-seeds MUTANTS_VAULT_WASM="$VAULT_WASM_PATH"
make fuzz-one TARGET=vault FUZZ_TIME=1800
```

[Replay](../../../tests/fuzz/fuzz_targets/vault/replay.rs) records the function
names returned by native contract dispatch across all committed vault seeds.
The Make target requires an exact match to the names exported by the supplied
WASM, including the constructor. This checks reachability. It does not show
that every method ran against each lender or every transaction committed.

The [fuzzer](../../../tests/fuzz/fuzz_targets/vault.rs) uses a native vault,
two XOXNO hubs, a borrower and three holders. The first four bytes configure
fees, exit charge, limits and a [starting scenario](../../../tests/fuzz/fuzz_targets/vault/scenarios.rs).
The high two bits of the last byte select the original empty vault, transfers
and burns, governance changes, or a full pull followed by delisting and
relisting. The low six bits vary the scenario. Each subsequent four bytes
select an operation, user and amount. Bit 7 of the user byte selects exact
preview bounds for entry and exit. At most twelve operations follow setup.

After each operation the fuzzer reconciles holder and fee balances, account
IDs, NFTs and pool accounting. It checks quotes against settlement, then
repays the borrower, lets pauses expire and exercises remaining payable exits.
Authentication is mocked in this target. The integration suite separately
exercises signatures and operator allowances.

The tight-limit variant uses the high bit of the limits byte with bit 3 set.
It exercises bounded exits after a refill, then disables the limit through
governance before checking whole exits. The shares scenario independently
prices the first burn’s gain before delegated burning. Random positive burns
also check that the holder receives no cash.

## Compiled execution costs

Set `POOL_WASM_PATH`, `POSITION_NFT_WASM_PATH`, `CONTROLLER_WASM_PATH`,
`VAULT_GATE_WASM_PATH` and `VAULT_WASM_PATH` to the corresponding builds.
Run this for both vault variants. For the full harness, set
`VAULT_TEST_TIMELOCK=short` only with the short vault WASM. The default
expects a one-day minimum. The factory test requires rejection one second
below the chosen minimum and successful deployment at that minimum.

```sh
cargo test --locked -p test-harness --test vault route_exit -- --include-ignored --nocapture --test-threads=1
```

The compiled case upgrades the initialized fixture controller, verifies the
new executable hash and uses four pinned whitelist checks at entry. The
full exit goes through eight routes and closes the position NFT. A second
case needs the hub refresh and leaves the NFT with the remaining balance. These local
measurements do not model archival costs or bound every retry ordering.

## Randomized integration tests

```sh
PROPTEST_RNG_SEED=303 PROPTEST_CASES=32 cargo test --locked \
  -p test-harness -p xoxno-vault -p xoxno-vault-factory -p xoxno-vault-gate \
  --lib --test vault --test config --test gate
cargo test --locked -p xoxno-vault --lib --features short-timelock
```

| Scope | Property |
| --- | --- |
| [Provider portfolio](../../../tests/test-harness/tests/vault/providers/deployed.rs) | Five to eight listings, two holders, permuted queue, idle or invested inner vault, partial then full exits. Reconcile principal, NFTs, receipt balances and allowances. |
| [Fees](../../../tests/test-harness/tests/vault/fees.rs) | Independently calculate fee shares, protocol minimum, partner split, curator remainder and net redemption before and after harvest. |
| [Market caps](../../../tests/test-harness/tests/vault/markets.rs) | Supply exactly the tighter of the absolute, relative and idle constraints in two legs. Check rollback one unit above the boundary. |
| [Factory](../../../tests/test-harness/tests/vault/factory.rs) | Deploy before and after changing protocol terms and compare each instance to its own configuration. |
| [Gate](../../../tests/test-harness/tests/vault/gate.rs) | Vary one to four checks and their expected answers. Toggle each independently and verify the combined result. |

The mixed portfolio runs the mutable Rust source against pinned provider
binaries. A test loading a precompiled vault cannot observe a Rust mutation.
Separate WASM tests retain compiled end-to-end coverage. The KLend curve
tests use a deterministic fixture with debt. Actual KLend binary tests cover
supply, withdrawal limits, emergency mode and settlement.

[Receipt unit tests](receipts.rs) also enumerate the possible burns for
small positions. They compare the largest payable amount, the burn for a
specific withdrawal and the shares minted for a deposit with direct integer
calculations. The cases include fractional exchange rates on either side of
one asset per receipt and a full pull using the maximum signed amount.

## Targeted provider cases

Run `cargo test --locked -p xoxno-vault --lib` to include the native
[provider fixtures](providers/mod.rs). Their registered contracts expose
the Soroban host's native executable hash, which the ordinary provider
clients check. The tests use mocked authorization and a real SDK asset
contract. Receipt counts and provider replies are controlled test inputs.
Use the separate binary runs to verify real provider behavior.

* [Blend](providers/blend.rs) measures reserve reads, submitted amounts,
  both sides of settlement, and yield at the curve boundaries. At each
  kink, compare a complete response with one omitting unused upper
  segments. An extra field read can fail even when the arithmetic adds zero.
* [KLend and KVault](providers/kamino.rs) start with existing receipts and
  vary reserve, route, quote, and settlement data. A half-invested wrapper
  over a 5% reserve earns 2.5% before vault fees.
* [Controller and queue](providers/queue.rs) vary the cash left on a shared
  hub after valuation. Check the first pass, before a retry could mask a
  stale quote, zero withdrawal or redundant refresh.

## Mutation runs

```sh
make mutants-vault MUTANTS_SHARD=0/6 MUTANTS_TEST_TOOL=nextest
cargo mutants -p xoxno-vault --cargo-arg=--lib \
  --re 'klend.rs:.*(withdrawal_room|apr)|accounting/math.rs:|receipts.rs:.*Rate::(assets|shares|withdrawable_assets|burn)|pricing.rs:.*(exit_fee|gross_up|Price::to_(assets|shares))|validation.rs:.*valid_listing_caps'
```

The first command runs one shard. Run indices 0 through 5 for the full scope.
The workflow uses one fixed property case per mutation, then retests survivors
with the vault units and standalone gate and factory tests. Keep the higher
case count for the independent property run. Report caught, missed, unviable
and timed-out mutations separately. Retain equivalent mutations in the report.

The [current replay](REVIEW.md) uses twelve isolated shards with unit,
factory, gate and integration tests in the same run. The older 60-case filter
in the [December results](FREEZE.md) refers to an earlier source layout.
Regenerate names after any source edit that moves lines.

## Line coverage

Replace `cargo test` in the randomized test command with
`cargo llvm-cov --no-report`, then run `cargo llvm-cov report --show-missing-lines`.
Count instrumented lines under the three contracts' source directories.
Macros and type declarations can appear in the uncovered list. Native line
coverage does not measure execution inside external WASM binaries.
