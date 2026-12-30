# Vault review candidate, 30 December 2026

Start with the [build manifest](../AUDIT.md) and [invariants](../INVARIANTS.md).
Use the standard vault for deployment review. The one-minute variant only
accelerates testnet governance. All four optimized binaries were rebuilt
and compared byte for byte. The factory hash is
`d4e24139aafb7756c4e0c29bd65a2ca6e98c5bd8062422d1d5dd55fec4a39098`
and the gate hash is
`4d19f1d957cd2f6eb98f9f92d24aa7a1e503775f925bacd47fd5b24ac252a0fa`.

## Decisions for reviewers

* **Custody.** Preserve the controller account ID until both closure and NFT
  burn are verified. Preserve external receipts even at a zero quote. There
  is no administrative write-off. A permanently unredeemable receipt may
  prevent delisting. Blend and Precept credit the position owner on the
  [pinned deployments](../../../tests/test-harness/tests/vault/providers/deployed.rs).
* **Valuation and loss.** Check actual backing before increasing exposure,
  including the first allocation to a route. A future loss that a lender
  has yet to recognize can still affect holders unequally. The vault has
  synchronous exits and cannot predict a lender's eventual recovery.
* **Nested custody.** Keep mutable KVault experimental. Incompatible
  configuration or code can prevent valuation and block holder settlement.
  Test the [recovery procedure](../AUDIT.md#recovery) with the operator
  before listing. Pulling healthy markets cannot restore an unknown price.
* **Liquidity.** Reserve refresh can write during a quote. Frozen Blend
  supply and the tested KLend supply restrictions still allowed withdrawals
  on the pinned fixtures. Maxima depend on current provider state. APR is
  a projection. Recheck terms and execution at every provider upgrade.
* **Accounting.** Both marks use I256. Fractional fee amounts below a
  chargeable unit do not carry forward. Frequent accrual can change fee
  rounding. A positive share burn settles first. It can raise the value of
  the remaining shares. A zero burn leaves the fee clock unchanged.
* **Governance.** Queue floor increases, keep reductions immediate and
  preserve the waiting period on an unrelated split change. Check incoming
  and outgoing admin signatures on factory and gate replacement. A gate
  made immutable cannot later be reconfigured.
* **Operations.** Renew active whitelist entries on guarded use. Monitor
  storage lifetimes and restoration of inactive entries and dependencies.
  Read-only calls alone do not maintain the vault. Allow for provider and
  network changes when planning transaction resources.

## Stellar testnet

[Receipts](review-receipts.csv) cover ledgers 6516010 through 6516181.
The numeric IDs 0–200 correspond to the [earlier scenarios](freeze-receipts.csv)
in zero-based order. Fresh addresses, dynamic balances and the extra queued
floor action change transaction inputs. Each recorded transaction hash was
recomputed from its Horizon envelope and checked with ledger, source and
success status. Testnet resets can invalidate remote lookups.

216 transactions succeeded, including four uploads, all 201 replay steps,
four additional steps to repeat nested settlement, two floor actions and
five gate and factory operations. One additional keeper transaction failed
in ledger 6516057. Two scenarios used the same KVault. The first investment
consumed the available funds. The isolated retry invested and redeemed
successfully. The failed hash remains in the receipts as `overlap`.

The [150 simulations](review-simulations.csv) include 99 successful results
and 51 expected contract rejections. All matched the recorded status or
error code. The last column contains space-separated argument values in
base64 SCVal XDR. Simulations have no transaction hash. Across all vaults,
33 public methods were submitted and the other 23 were simulated. This
covers the interface collectively, without claiming every state for every
provider.

[Closure reads](review-state.csv) include the seven vaults, factory and gate.
Fetched executables matched the local artifacts. ID 3 is the factory-created
standard vault. IDs 0, 17, 66, 73, 77 and 99 use the short build. The mixed
and staged routes used XOXNO, Blend, Precept, KLend and KVault. See the
[route addresses and fixture limitations](testnet.md#routes). Precept uses
redeployed code with test state and KVault uses a controlled instance.

Every vault finished with zero supply, empty pending and account maps,
empty Blend and Precept positions, zero direct and nested receipt balances
and zero KVault share allowance. Controller IDs 547–552 each had a burn
event, an absent controller account and NFT owner lookup error 200.
The floor and staged vaults required full allocator pulls, IDs 126 and 200.
IDs 17, 77 and 99 each retained one idle stroop from rounding.

## Fee reconciliation

The [staged event replay](review-fees.csv) matches all 16 fee events for
vault 99. Integer calculations used the [fee equations](../ACCOUNTING.md),
ledger close times, initial supply 270,000,000,000,000, six extra decimals
and initial marks of 10¹⁸. Management and hurdle were each 5%, performance
20%, exit 1%, protocol split 20% and partner splits 25% and 30%. The 5%
floor took effect after settling the old terms in the *execute_floor* transaction.

The calculation assumes NAV of 269,999,999 stroops after allocation, adds
the 10,000,000 donation, then subtracts 10,000,000 and 1,019,332 paid out.
These are compatible values, without independent historical NAV snapshots.
The exit fees minted 98,104,215,499 and 10,000,684,232 partner shares.
The subsequent burns removed 1,000,000,000 and 2,000,000,000 units after
accrual. Replay checks recipient amounts and both marks at each event.

## Local evidence

* The [vault suite](TESTING.md) passed 261 tests with each vault artifact,
  including 176 integration tests, 73 vault units, two harness units, two
  factory tests and eight gate tests. The ignored compiled case ran
  separately with both builds. Set `PROPTEST_CASES=32` and
  `PROPTEST_RNG_SEED=303`. The harness mixes native code with WASM fixtures.
  The short feature also passed all 73 vault units compiled with that feature.
* Clippy with warnings denied passed for all targets in the three contract
  packages. The access-control checker classified 318 entrypoints. Four
  preflight and four integration checks passed. Fixture checksums and WASM
  validation passed.
* Native line coverage reached 2,069/2,100 for the vault, 49/51 for the
  factory and 58/61 for the gate. The uncovered list includes contract macros
  and defensive provider rejection paths. Coverage excludes execution inside
  the external binaries.
* Lean checked 27 declarations including 11 arithmetic theorems with the
  standard axiom check. All 18 generated examples agreed with Rust. The
  [model boundary](../AUDIT.md#lean-coverage) excludes compiled execution,
  external providers and the ledger.

Six seeds reached all 57 exports, including construction. The native
libFuzzer run completed 10,319 executions in 1,801 seconds without a
failure. Seed 607440900, maximum length 256, sanitizers disabled.
The campaign exercises finite sequences. It cannot exhaust every vault state.

## Mutation review

The [complete record](review-mutations.csv) contains each production
mutation once with both outcomes and an example failing test where available.
The recheck caught 877 of 883 compilable changes (99.32%). Six survived,
54 did not compile and none timed out. The focused run below overlaps these
totals.

Use a distinct workspace and target directory per shard. Run from a fresh
copy of the same source with locked dependencies, `VAULT_WASM_PATH` set
to the standard build and `POOL_WASM_PATH` set to the compiled pool.
For each index 0 through 11 use the following command.

```sh
PROPTEST_CASES=1 PROPTEST_RNG_SEED=0 NEXTEST_TEST_THREADS=2 \
  cargo mutants --in-place --shard "$i/12" --no-shuffle --test-tool nextest \
  -p xoxno-vault -p xoxno-vault-factory -p xoxno-vault-gate \
  --test-package test-harness --test-package xoxno-vault \
  --test-package xoxno-vault-factory --test-package xoxno-vault-gate \
  --cargo-arg=--package=test-harness --cargo-arg=--package=xoxno-vault \
  --cargo-arg=--package=xoxno-vault-gate --cargo-arg=--package=xoxno-vault-factory \
  --cargo-arg=--lib --cargo-arg=--test=config --cargo-arg=--test=gate \
  --cargo-arg=--test=vault --minimum-test-timeout 60 --cap-lints false
```

The first pass caught 868 of 937 changes. 54 failed compilation and 15
survived. The recheck used additional cases for zero burns, whitelist TTL,
both admin handovers, preserving a queued floor across split changes, input
validation order, finite mint limits, performing Blend loans and zero KLend
supply. Cached artifacts caused failed baseline starts when the source
copies were refreshed. Those attempts are excluded. All twelve recheck
baselines passed after forcing recompilation. The standalone factory
minimum-delay test and ignored compiled retry scenario were further
expanded during the recheck and ran in the separate full suites.

### Surviving boundary changes

The focused rerun of the 15 initial survivors caught nine and left the
following six. These are arguments about observable results under reachable
state. Execution costs can differ. The reasoning has no machine-checked
equivalence guarantee.

| Location | Change | Reason |
| --- | --- | --- |
| [Hurdle](../src/accounting/fees.rs#L82) | Include zero rate | The increment is zero and the stored mark is already bounded by WAD times the maximum i128. |
| [Performance](../src/accounting/fees.rs#L98) | Include equality | At the protocol mark both gains are zero because the high-water mark is at least the protocol mark. Neither mark moves. |
| [Rate limit](../src/accounting/limits.rs#L51) | Include capacity | Refill clamps to capacity and decay has zero excess to subtract. |
| [Amount sign](../src/accounting/math.rs#L36) | Treat zero as negative | With positive denominator d the adjusted zero product has magnitude below d. Truncation gives zero. |
| [Numerator sign](../src/accounting/math.rs#L36) | Treat zero as negative | The same bound holds for a zero numerator, including d equal to one. |
| [Cancellation](../src/governance/actions.rs#L187) | Include the executed ID | The action is already removed before the scan. No pending action can have the same ID. |
