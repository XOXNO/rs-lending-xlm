# Vault

See the [feature comparison](COMPARISON.md) for Stellar and other chains
and the [test guide](tests/TESTING.md) for fuzz and mutation coverage.

See the [audit handoff](AUDIT.md) for the candidate hashes, recovery procedure, test evidence and proof scope.

The XOXNO vault accepts one asset and issues transferable SEP-41 shares through
the [SEP-56 entrypoints](../../docs/reference/endpoints.md#vault). Holders share
the interest, fees and losses of the vault's lending positions. The curator
chooses markets and caps. Allocators decide where and when to supply assets.

```text
Payer  -- deposit or mint -->  Vault  -- issues shares -->  Holder
                                 |
                           idle balance
                                 |
                         reallocate / pull
                                 |
                 XOXNO controller      Blend / Precept / KLend / KVault
                         /              \
              Spoke A, NFT 1         Spoke B, NFT 2
               /          \                |
             Hub 1       Hub 2           Hub 1

Holder -- withdraw or redeem --> Vault burns shares and pays the receiver
```

On the controller side, the example shows two constraints. Both positions on spoke A share
one account. Both positions in hub 1 draw on the same pool liquidity.

1. **Entry.** The vault checks eligibility, market backing, caps and flow
   limits. It measures the assets received before minting shares. Deposits
   stay idle so a depositor cannot force a new allocation.
2. **Allocation.** `reallocate` withdraws before supplying. New supply must
   fit both market caps and leave the minimum idle reserve. The reserve does
   not restrict holder withdrawals.
3. **Exit.** The vault burns shares, collects any exit fee in shares and pays
   the net amount from idle assets and the withdrawal queue. If the vault
   cannot pay in full, the transaction reverts.

The operator signs each entry or exit. A third-party operator spends the
payer's asset allowance on entry or the owner's share allowance on exit.

## Roles

Anyone can deploy through the [factory](../vault-factory/src/lib.rs). It pins
the vault code, controller, protocol admin and initial protocol fee. The
deployer selects the remaining [parameters](../../interfaces/vault/src/lib.rs),
including the operators. Factory admin changes affect future deployments only.
When the factory or gate changes to a different admin, both accounts must
authorize the same transaction. The gate can still be fixed permanently by
its current admin. For fixed eligibility rules, deploy with no gate admin
and pin the executable hash of every check.

The owner also has curator powers. The curator also has guardian and allocator
powers. Guardian and allocator are independent, and neither grants protocol
admin rights. No role grants an arbitrary transfer of the vault asset.

| Role | Immediate powers | Timelocked powers |
| --- | --- | --- |
| Owner | Replace curator, increase delay, propose new owner | Decrease delay, replace guardian |
| Curator | Set TVL cap, idle reserve, deposit limit, whitelist and allocators. Remove empty markets and sweep unrelated tokens | List markets, raise market caps, change vault fees, withdrawal limit or gate |
| Guardian | Cut market caps, pause or reopen entries and exits, veto actions except guardian replacement | None |
| Allocator | Reallocate assets, reorder the withdrawal queue | None |
| Protocol admin | Reduce the performance floor, change the fee split or recipient, or hand over this role | Raise the performance floor through `SetProtocolFloor`. Co-authorize new external listings |

Replacing the curator clears allocators and pending curator actions. A new
owner must accept the role, which cancels pending owner actions. Cutting a cap
cancels pending raises for that market.

Vault and factory code are immutable. A replacement requires holders to redeem
and migrate. Controller and pool upgrades must remain compatible with existing
vaults. See [ADR-0024](../../docs/explanation/decisions.md#adr-0024).

### Protocol fee changes

Use `set_protocol_fee` to replace the split and recipient or to reduce the
floor. For an increase, the protocol admin calls `submit_action` with
`SetProtocolFloor(bps)`. Holders get the normal open exit window and the
guardian can veto. Execution settles previous fees and updates only the
floor, preserving intervening changes to the split and recipient. Reducing
the floor or replacing the protocol admin cancels pending floor increases.

## Listing a lending market

Use the [listing procedure and provider table](PROVIDERS.md) to review both
caps, the approval process, code hashes and the conditions for closing a
[controller account](PROVIDERS.md#controller-accounts). All routes use the
same underlying asset. A provider can affect both valuation and exit availability.

## Share pricing

The [accounting guide](ACCOUNTING.md) traces a deposit through share issuance
and an exit through fee settlement. It covers rounding, dilution, withdrawal
liquidity and the timing of losses. Use a bounded entrypoint when signing
a transaction that must meet a specific price.

## Holder protection

`get_pending_actions` shows queued actions. Anyone can execute one after
the 1–30 day delay. The vault revalidates it and cancels older actions for
the same target. Execution also requires one full delay of open withdrawals.
Replacing the guardian is exempt from the open window and only the owner can
veto it. The `short-timelock` end-to-end build lowers the minimum to one
minute and carries a `timelock` metadata stamp.

**Withdrawal limit.** A timelocked action can disable it (`bps = 0`) or set
5%–25% of current assets per day, with a positive fixed floor. The higher
amount applies, so the floor can exceed 25% in a small vault. At 5% with a
small floor, one holder may need about 45 days to withdraw 90%. All holders
share one allowance. A change preserves prior usage and a higher limit
refills over one day. Deposits replenish withdrawal capacity and net
withdrawals replenish deposit capacity.

**Pauses.** All roles share a 14-day withdrawal pause budget. A pause ends
automatically at `exits_open_since` in `get_state`. Repeating it cannot extend
it. Reopening early returns the unused time. A depleted budget refills over
90 days of open withdrawals. Starting a pause needs at least one day's budget,
which takes over six open days to recover. Holders cannot exit during a pause.
The lending protocol can separately pause a market without this time bound.

## Access control for users

The curator can change the whitelist immediately and the gate address through
the timelock. Every enabled check must admit both payer and receiver on entry
and the receiver of a share transfer. This includes contracts paying on behalf
of users. A gate runs before valuation. Exits never consult either check, so a
broken gate cannot freeze withdrawals.

The vault calls only `verify_identity(account)`, compatible with OpenZeppelin
`IdentityVerifier`. It requires a successful void return on each check, so
expired or revoked claims stop the next entry.

For other systems, the [configurable gate](../vault-gate/src/lib.rs) makes
the external calls separately, without any vault asset or role. Configure
one to four checks. Every check must pass. The gate admin can replace them
without delay. Omitting the admin fixes the configuration.

| Field | Meaning |
| --- | --- |
| `contract`, `function` | Identity check to invoke |
| `wasm_hash` | Optional code hash. A mismatch refuses every account |
| `args`, `account_index` | Fixed arguments and where to insert the account |
| `returns` | Admitting boolean, e.g. `false` for a blocklist, or `None` for a void return |

## Limits

| Limit | Value |
| --- | --- |
| Listed markets | 8 |
| Positions in one spoke | Controller limit, at most 5 |
| Allocators | 4 |
| Pending actions | 16 |
| Decimals offset | 6 to 10 |
| Asset | Each transfer must deliver the full amount. Fee-on-transfer deposits fail |
| Signed `mint` | Interest can increase the asset cost after signing. Use `deposit` to fix the cost |

## Review guide

Start with the [audit handoff](AUDIT.md) and [invariant map](INVARIANTS.md).
The [state and interface types](src/types.rs) are grouped by lifetime.
[Storage](src/storage.rs) identifies the instance and persistent keys.

| Review question | Start here | Follow through |
| --- | --- | --- |
| What does the holder receive? | [Quotes](src/operations/quotes.rs) | [Conversions](src/accounting/pricing.rs), [fees](src/accounting/fees.rs), [settlement](src/operations/flows.rs) |
| What can move cash? | [Allocation](src/operations/allocation.rs) and [exit queue](src/operations/liquidity.rs) | [Provider dispatch](src/providers/mod.rs), then the selected module |
| Who can change the terms? | [Roles](src/governance/auth.rs) and [immediate actions](src/governance/admin.rs) | [Timed actions](src/governance/actions.rs), [validation](src/governance/validation.rs) and [guards](src/guards.rs) |
| How can I reproduce the evidence? | [Build instructions](AUDIT.md#reproduction) | [Tests](tests/TESTING.md) and [historical testnet runs](tests/HISTORY.md) |

From the workspace root, run `make build` to build the Wasm fixtures,
then `cargo test -p test-harness --test vault`. The [factory tests](../../tests/test-harness/tests/vault/factory.rs)
use the standard vault Wasm. Further checks include `make fuzz-one TARGET=vault`,
`make mutants-vault` and the `vault` lane of the
[integration suite](../../tests/integration/README.md).
