# Vault audit candidate

Use the source snapshot and its checksums to identify this review. The branch
name alone does not identify the uncommitted changes. The standard deployment
uses the one-day minimum delay. The one-minute build is exclusively for tests.

| Stripped vault WASM | Bytes | SHA-256 |
| --- | ---: | --- |
| Standard | 79,751 | `4aa360afe2aa9a27d9eb11bb243453661a45e1d4ff6a9062c513f799a499c6c9` |
| Short timelock | 79,795 | `9dfd24ad7ac36095fe609c96d8c0e9f7d77fc8ad3952689f41deb084852e6701` |

Both vaults grew by 894 bytes from the [27 December snapshot](tests/FREEZE.md).
They leave 249 and 205 bytes respectively under the 80,000-byte budget.
See [candidate evidence and open decisions](tests/REVIEW.md) for the audit
scope, testnet receipts, closure checks, fee replay and remaining limitations.

**Regenerate clients and indexers.** The 56 methods and constructor remain.
`State` and `FeesAccrued` now encode both marks as signed 256-bit integers.
`Action` adds `SetProtocolFloor(u32)`. An increase now needs a queued
action. Positive share burns settle fees and need a priceable portfolio.
Factory and gate admin replacements need the incoming admin's signature
in the same transaction. Use fresh deployments. No migration of old
state or upgrade of existing vaults is included.

## Review scope

Begin with the [flow diagram and authority matrix](README.md) and the
[invariant map](INVARIANTS.md). Trace the following paths in order.

1. **Holder settlement.** Follow [entry and exit](src/operations/flows.rs)
   through [pricing](src/accounting/pricing.rs), [fees](src/accounting/fees.rs)
   and the [withdrawal queue](src/operations/liquidity.rs). Compare against the
   [accounting equations](ACCOUNTING.md) and [quotes](src/operations/quotes.rs).
2. **Custody.** Follow [reallocation](src/operations/allocation.rs) through
   [dispatch](src/providers/mod.rs). Check each [provider's assumptions](PROVIDERS.md),
   settlement and proof of closure. Include direct and nested reserve overlap.
3. **Changes to terms.** Compare [immediate administration](src/governance/admin.rs)
   with [queued actions](src/governance/actions.rs). Review submission, execution,
   cancellation and the exception for guardian changes.

Review the vault with its [factory](../vault-factory/src/lib.rs),
[gate](../vault-gate/src/lib.rs), [shared interface](../../interfaces/vault/src/lib.rs)
and [pinned provider fixtures](../../tests/test-harness/tests/vault/providers/fixtures/README.md).
Controller, pool, token, NFT and external provider behavior are dependencies.
The earlier Runtime Verification review of lending components does not certify
these vault changes.

## Recovery

1. For a planned provider change, disable new supply by lowering its absolute cap to zero. Pull its balance, verify the receipts and remove the empty listing **before** the upgrade. A new external listing needs protocol approval and a timelock.
2. If a provider cannot be priced, pause deposits. For each independently healthy route that must be evacuated, set its absolute cap to zero and submit a single full pull with the minimum signed 128-bit delta. Verify idle cash, receipt balances and any controller NFT after each call.
3. This exceptional path postpones fee settlement. It does not update the marks or accrual timestamp. It cannot change share balances or send idle funds to an operator. Partial pulls, mixed allocations and holder exits still require a portfolio price.
4. Restore the original supported configuration, reconcile every position, check quotes and harvest fees before reopening. If the provider cannot restore compatible code, settlement may remain blocked indefinitely. There is no price override, forced write-off or replacement of a pinned executable. A healthy-route pull does not recover the incompatible route.
5. Keep mutable KVault deployments experimental. The external admin can change terms or allocation outside vault governance. Do not admit a production route until its upgrade and rollback arrangements are acceptable to holders.

### Empty supply

The virtual asset and virtual shares remain in the conversion formula even for
the last redemption. After a gain, a residual can remain. Paying the last
redeemer all remaining assets would change the quoted payout and treatment
of donations. Preserve residuals in NAV. Use an ordinary allocator full pull
to clear remaining receipts when available. Never sweep the underlying or
erase an NFT to clean up dust. At zero supply the next entry restarts the fee
marks at the actual entry price. One residual stroop halves the initial share
count for the same deposit. This changes denomination, so quote before entry.

## Lean coverage

[PR 300](https://github.com/XOXNO/rs-lending-xlm/pull/300) at
`613133132b7b0edc27c683fe62cbe46af9801a59` connects model statements to
extracted pool operations through
[SrblBridge](https://github.com/XOXNO/rs-lending-xlm/blob/613133132b7b0edc27c683fe62cbe46af9801a59/verification/aeneas/lean/PoolAeneas/Proofs/SrblBridge.lean).
That bridge covers the pool's cash transitions. It does not establish vault
accounting or the behavior of third-party providers.

The [vault proofs](tests/lean/Vault.lean) import the OpenZeppelin
*FungibleVault* model from [soroban-lean](https://github.com/mihaieremia/soroban-lean/tree/70b126910a9fde016242ee9eb4cc89d69218a387)
with Lean 4.36.0-rc2. The model uses unbounded integers, post-accrual supply
and a single fixed price. See the
[invariant map](INVARIANTS.md) for all eleven theorems and their Rust counterparts.

The module's standard axiom check passed. The [vector generator](tests/lean/Vectors.lean)
also compares 18 examples with the actual Rust quotes, including one-stroop
residuals and wide arithmetic. These tests give finite correspondence evidence.
The theorems assume valid inputs and successful arithmetic. They do not prove
Rust overflow behavior, ledger effects, provider correctness or the compiled WASM.

The earlier Aeneas extraction experiment translated no vault entrypoints.
Contract type macros still require a bridge. No proof of the compiled contract
or end-to-end equivalence with Lean is claimed.

## Reproduction

Use the locked Rust dependencies, Stellar CLI 30.0.1 and the provider
fixtures. Run from the repository root after building the normal harness
fixtures with `make build`. Keep the test-only binary separate.

```sh
set -e
out=$(mktemp -d)
mkdir -p "$out/short"
export RUSTFLAGS="-C link-arg=-zstack-size=16384"
stellar contract build --locked --package xoxno-vault --optimize --out-dir "$out"
stellar contract build --locked --package xoxno-vault --features short-timelock \
  --optimize --out-dir "$out/short"
unset RUSTFLAGS
for dir in "$out" "$out/short"; do
  python3 scripts/strip_spec_docs.py "$dir/xoxno_vault.wasm" "$dir/vault.wasm"
  sha256sum "$dir/vault.wasm"
done
(cd tests/test-harness/tests/vault/providers/fixtures && sha256sum -c SHA256SUMS)
export VAULT_WASM_PATH="$out/vault.wasm"
python3 scripts/check_access_control.py
python3 tests/integration/test_preflight.py
python3 tests/integration/test_vault.py
SRBL_HOME="$PWD/../soroban-lean" contracts/vault/tests/lean/check.sh
```

The [test guide](tests/TESTING.md) provides the full Rust test command,
seed replay and mutation filters. The Lean check expects the specified
library already built with Lake.

## Binary comparison

The stripped vault specs each have 101 entries. Compared with 27 December,
only the three types listed above changed. The factory and gate specs match
their previous versions. Their optimized sizes are 11,770 bytes (+176) and
7,199 bytes (+14). For a clean rebuild compare each corresponding file with
`cmp` and verify the checksums in the [run record](tests/REVIEW.md).
The [function comparison script](tests/compare_wasm.py) is for behavior-preserving
refactors. This revision deliberately changes behavior.

## Local resource measurements

The [mixed exits](../../tests/test-harness/tests/vault/providers/deployed.rs)
use the compiled vault and pinned provider fixtures. Eight routes include
three additional Precept pools. The compiled controller cases also deploy
a compiled gate with four pinned checks on entry. The retry case drains the
seven external routes, refreshes the constrained native hub and pays a partial
withdrawal while preserving its account NFT. Ordinary full exits close it.

| Operation | Standard instructions | Short instructions | Memory bytes |
| --- | ---: | ---: | ---: |
| Five routes, native controller | 42,254,032 | 42,257,584 | 9,505,150 |
| Eight routes, native controller | 54,560,871 | 54,558,951 | 13,237,888 |
| Four checks on entry, compiled controller | 14,314,503 | 14,315,943 | 4,392,450 |
| Eight routes, compiled controller | 59,023,702 | 59,021,350 | 14,349,796 |
| Eight routes with retry, compiled controller | 65,610,211 | 65,614,819 | 15,961,288 |

These are local measurements. Archival, host costs and different route
orderings can change the result. See the [test commands](tests/TESTING.md)
and [run record](tests/REVIEW.md) for coverage and exclusions.
