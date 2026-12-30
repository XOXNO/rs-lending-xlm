# Provider integration guide

Read [dispatch](src/providers/mod.rs) from listing to settlement. Each adapter
defines its external types, verifies the route or reads its validated position,
values the holding, supplies, withdraws and reports APR. Precept uses the Blend
adapter. Protocol-specific authorization stays in the corresponding module.

| Route | Authorization during supply | Withdrawal and reconciliation | Proof of an empty listing |
| --- | --- | --- | --- |
| XOXNO | Exact underlying transfer to the pool through the controller | Controller returns one payout entry. Recheck account existence and, at closure, the NFT. | Scaled supply absent for this hub |
| Blend / Precept | Underlying transfer for the supply request | Vault is owner, spender and recipient. Compare cash delta and returned bTokens. | No supply, collateral or liabilities |
| KLend | Underlying transfer to the pool | Authorize the exact cToken burn. Check returned assets and both balance deltas. | Zero cTokens |
| KVault | Underlying transfer to the inner vault | Approve the exact share burn, revoke after the call and reconcile cash and shares. | Zero share tokens |

A zero asset quote alone cannot establish closure. The allocator can request
a full burn even for receipts whose value rounds down to zero. See
[withdrawal pricing](ACCOUNTING.md#liquidity) for the holder path.

## Listing a lending market

Each listing combines a market ID, a provider and two caps. The same asset,
fee rules, share price and withdrawal queue cover all providers. The vault
calls their core contracts directly. There is no strategy contract to deploy.

| Provider | Market ID | Configuration | Position |
| --- | --- | --- | --- |
| [XOXNO](src/providers/xoxno.rs) | Native spoke and hub | Controller and pool fixed at deployment | Scaled supply in the spoke's NFT |
| [Blend](src/providers/blend.rs) | Spoke 0 and a unique local hub number | Pool address and approved WASM hash | Non-collateral bTokens owned by the vault |
| Precept | Same as Blend | Precept address and hash via `Provider::Blend` | Non-collateral bTokens |
| [KLend](src/providers/klend.rs) | Spoke 0 and a unique local hub number | Pool, market number, reserve number, cToken and both executable hashes | cTokens |
| [KVault](src/providers/kvault.rs) | Spoke 0 and a unique local hub number | Vault contract, vault number, share token, executable hashes and underlying KLend route | KVault shares |

For a new native market, both `RaiseCap` and `Configure` query the
controller for the exact spoke, hub and underlying at submission and
execution. An absent listing cannot consume a slot.

A reallocation that supplies assets requires all held markets to be backed
at the opening snapshot. A withdrawal-only call can still reduce exposure.
Blend, KLend and KVault also check backing at supply, including the first
deposit into an empty route. The provider can still reject the call.

For example, the curator can queue this listing for a seven-decimal asset.
The protocol admin must also authorize the initial external listing.

```rust
Action::Configure(Market {
    id: MarketId { spoke_id: 0, hub_id: 1 },
    provider: Provider::Blend(BlendPool { address, wasm_hash }),
    cap: 500_000 * 10_000_000,
    cap_bps: 2_500,
})
```

1. Check the executable, reserve asset, accounting rules and upgrade policy
   before signing. An approved hash identifies code. The signers must also
   verify the pool instance and its governance.
2. Submit the action, wait for the timelock and execute it. The vault
   rechecks the listing and rejects duplicate external pool addresses.
   To replace a provider, cut its absolute cap to zero, withdraw in full,
   remove the empty listing and queue a new one.
3. An allocator can now supply idle funds with `reallocate`. At 1,200,000
   total assets this example permits 300,000 in this pool. At 3,000,000
   assets the absolute ceiling limits the position to 500,000.

Each positive leg uses the smaller of the absolute cap and
`floor(pre-reallocation total assets × cap_bps / 10,000)`. The vault rereads
the position before each leg. Limits apply per listing. Several pools of
the same provider have independent caps. Interest, losses or holder exits
can move a position above its limit. This stops further supply and leaves
withdrawals available. Neither limit triggers automatic trades.

`RaiseCap` lists a native market at 10,000 bps or raises an existing
absolute cap without resetting the percentage. Use `Configure` for a
timelocked percentage change. A guardian can immediately cut either limit
with `decrease_cap` or `decrease_cap_bps`. Zero stops new supply. Both
cuts cancel all queued cap changes for the listing.

### Provider compatibility and availability

The [dispatch module](src/providers/mod.rs) selects the implementation.
For KLend and KVault, [receipt accounting](src/providers/receipts.rs)
rounds assets down and the receipts needed for an exit up. It checks the
reported payout against both the cash received and the receipts burned.
The two providers keep separate deposit checks. KLend must mint the exact
quoted number of receipts. KVault must mint at least its quoted minimum.
The Blend implementation constructs supply and withdraw requests locally,
fixes all three account arguments to the vault, and checks its asset balance
delta and returned position. The withdrawal quote reserves enough bTokens
to keep rounded utilization below 100%. APR excludes token incentives.
The [provider tests](../../tests/test-harness/tests/vault/providers.rs)
exercise the [pinned Blend fixture](../../tests/integration/fixtures/blend/README.md).

The [deployed WASM tests](../../tests/test-harness/tests/vault/providers/deployed.rs)
use [pinned executables](../../tests/test-harness/tests/vault/providers/fixtures/README.md).
The [testnet run](tests/testnet.md) records the live combinations and exits.

### Kamino accounting and trust assumptions

KLend returns stored exchange values. Before pricing a held position the
vault calls `refresh_reserve_no_price`. **Valuation can therefore write to the
external reserve**, including in transactions that call a quote endpoint.
Use simulation for off-chain reads. The conversion rounds down once using
`total_liquidity_sf / (collateral_supply × 2^60)`. The denominator includes
seed liquidity. A partial exit rounds the required cTokens up. Any surplus
stays idle. KLend reports cash separately for each reserve. The token
balance at the pool is a further ceiling, shared across its reserves.

Nested KVault support is limited to one configured KLend allocation with
zero management and performance fees, withdrawal penalties, pending fees,
crank fee, minimum withdrawal and reward rate. An allocator supplies the
inner vault. Its own investment call moves cash into KLend. On redemption,
the outer vault approves the exact share burn for one ledger and clears the
allowance after the call. It rejects a second listing of the same underlying
reserve, including via a different wrapper. Listed receipts cannot be swept.
APR uses the underlying rate weighted by the invested portion. Promotional
rewards are reflected in NAV when credited and excluded from projected APR.

The KVault admin can change terms and allocations without the outer timelock.
A change outside the supported configuration can stop valuation and exits.
The hash pins do not freeze provider state. Treat this integration as
experimental and use only administrators whose policies holders accept.

A rejected withdrawal can be skipped in queue order. A failed valuation,
including an unexpected pool executable, stops pricing and can block exits
even for an empty listed pool. There is no hash override. Use pools with
stable code and remove the listing before a planned upgrade.

If another route cannot be priced, pause deposits and set the absolute cap
of a healthy route to zero. An authorized allocator can then send one
`reallocate` leg with `delta = i128::MIN` to pull the entire healthy position
to idle. Only this combination skips portfolio valuation and fee accrual.
All route checks still run. The operation cannot pay holders, supply another
market or erase the unpriced position. Resume settlement only after the
missing valuation is restored. See [recovery](AUDIT.md#recovery).

A compatible pool needs only a new listing after compatibility testing.
A different ABI or different accounting requires a new `Provider` variant
and module with listing checks, valuation, liquidity, APR, supply,
withdrawal and proof of closure. Test against the provider's executable.
Existing immutable vaults cannot acquire new variants. Listings cannot
choose arbitrary functions, argument templates, spenders or recipients.

## Controller accounts

The vault owns one controller account per active spoke. Its ID equals the
position NFT's ID. A market is a `(spoke_id, hub_id)` pair for the vault asset.
The vault derives the NFT contract address from the controller address and
its [fixed deployment salt](../controller/src/markets.rs) of 32 bytes, each
set to 1. Controller and NFT upgrades must preserve this address, the account
ID mapping and the `owner_of` result and error semantics.

- **Open.** First supply uses ID 0. The controller mints an NFT and returns
  the ID. The vault verifies it owns that NFT before storing the ID. Later
  supplies on that spoke reuse it.
- **Withdraw.** Closing one market leaves the account and NFT alive while
  another position remains. When the last position closes, the controller
  [deletes the account and burns its NFT atomically](../controller/src/account.rs).
  The vault clears the ID only after a successful withdrawal when both
  `account_exists` returns false and `owner_of` reports
  [`NonExistentToken` (contract error 200)](../position-nft/README.md). The first check covers
  [controller metadata](../../docs/reference/invariants.md#inv-stor-03).
  A live NFT or any other lookup error at closure reverts the transaction.
  A rejected withdrawal never clears the ID.
- **Delist.** Cut the cap to zero, close any remaining position, then call
  `remove_market`. A payout rounded down to zero can still represent a live
  scaled balance. Delisting requires the raw controller position to be absent.
  For a stored account ID, empty supply maps or any debt indicate inconsistent
  accounting and stop the operation.
  An allocator can request full closure with `delta = i128::MIN` in
  `reallocate`, which sends `i128::MAX` to the controller.

A holder exit that takes a market's full payable value requests full closure.
The last holder may still leave a small balance attributable to virtual shares.
Any remaining account stays available for reuse.
