# Vault invariant map

IDs follow the [protocol reference](../../docs/reference/invariants.md#vault).
Each row identifies where to start reading and a test that exercises the rule.
The [Lean model](tests/lean/Vault.lean) assumes valid arithmetic at a fixed
price. Its theorems cover only the stated calculations. See the [proof
scope](AUDIT.md#lean-coverage) for the limits of that evidence.

| INV-VAULT | What must hold | Implementation | Tests | Lean arithmetic |
| --- | --- | --- | --- | --- |
| 01 | Round outputs down and inputs up. Verify incoming assets before minting. | [Price](src/accounting/pricing.rs), [enter and exit](src/operations/flows.rs) | [Preview and settlement](../../tests/test-harness/tests/vault/flows.rs), [small balances](tests/unit.rs) | [depositRedeem](tests/lean/Vault.lean#L9), [withdrawCovers](tests/lean/Vault.lean#L16), [mintRedeem](tests/lean/Vault.lean#L53) |
| 02 | Price with pending dilution. Settle old fees before changing terms. Settle positive burns at the previous supply. Split shares exactly and restart marks at zero supply. | [accrue and apply](src/accounting/fees.rs), [exit amounts](src/accounting/pricing.rs) | [Fees and marks](../../tests/test-harness/tests/vault/fees.rs), [APR](../../tests/test-harness/tests/vault/apr.rs) | [Mark and gain bounds](tests/lean/Vault.lean#L98), [grossUp](tests/lean/Vault.lean#L28), [splitConserves](tests/lean/Vault.lean#L41), [exitCoverage](tests/lean/Vault.lean#L71), [residualIffGain](tests/lean/Vault.lean#L85) |
| 03 | Use idle first. Count shared hub cash once and skip rejected pulls. Pay the full quote or revert. | [ensure_idle and withdraw_from_queue](src/operations/liquidity.rs), [liquid](src/providers/mod.rs) | [Constrained exits](../../tests/test-harness/tests/vault/markets.rs), [mixed routes](../../tests/test-harness/tests/vault/providers/deployed.rs) | No queue theorem |
| 04 | Revalidate timed actions at execution. Enforce the open exit window except on guardian changes. Cancel stale changes. | [Timed actions](src/governance/actions.rs), [guards](src/guards.rs), [validation](src/governance/validation.rs) | [Delays and vetoes](../../tests/test-harness/tests/vault/timelock.rs), [cap cuts](../../tests/test-harness/tests/vault/providers.rs) | No timing theorem |
| 05 | Respect roles, receipt custody, portfolio backing on supply, both allocation caps and the idle reserve. A recovery pull only returns assets to idle. | [Allocation](src/operations/allocation.rs), [roles](src/governance/auth.rs), [sweep and removal](src/governance/admin.rs) | [Access](../../tests/test-harness/tests/vault/access.rs), [split allocations](../../tests/test-harness/tests/vault/markets.rs), [provider fixtures](../../tests/test-harness/tests/vault/providers/deployed.rs), [KVault share identity](tests/listing.rs) | [exposure](tests/lean/Vault.lean#L62) covers the two caps on supply |
| 06 | Bound withdrawal pauses across role changes. Carry forward used withdrawal capacity. | [set_paused](src/governance/admin.rs), [buckets](src/accounting/limits.rs), [execute_action](src/governance/actions.rs) | [Pause budget](../../tests/test-harness/tests/vault/timelock.rs), [bucket arithmetic](tests/unit.rs) | No pause theorem |
| 07 | Keep the account ID while any spoke position remains. Clear it only after confirming both account closure and NFT burn. | [scaled_supply, nft_owner and try_withdraw](src/providers/xoxno.rs) | [NFT lifecycle and ambiguous results](../../tests/test-harness/tests/vault/markets/nft.rs) | No custody theorem |
| 08 | Check the gate before entry valuation and on transfer recipients. A failed gate must leave exits available. | [may_hold](src/governance/auth.rs), [enter](src/operations/flows.rs), [move_shares](src/lib.rs) | [Gate isolation](../../tests/test-harness/tests/vault/gate.rs) | No gate theorem |

## Where the rules interact

- **03 and 07.** A provider rejection can be skipped. An unreadable valuation
  or ambiguous NFT lookup aborts the transaction. A successful provider call
  with inconsistent settlement cannot be treated as a skipped pull.
- **01 and 05.** An asset value rounded to zero can hide a nonzero receipt.
  Check the [raw balance for each provider](PROVIDERS.md) before delisting.
- **02 and 05.** The [recovery pull](AUDIT.md#recovery) deliberately defers
  fee settlement. Verify both marks and the accrual time remain unchanged.
- **04 and 06.** The guardian replacement exception permits a new guardian
  during a pause. The shared budget remains in [State](src/types.rs).
