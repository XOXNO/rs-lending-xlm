# XOXNO vault features and peer comparison

This comparison covers the [Stellar audit candidate](AUDIT.md) and selected
public implementations. It compares contract capabilities. It does not rank
safety, returns, liquidity or production adoption. Deployments can enable a
subset of a framework's features.

## What a depositor gets

A USDC holder can enter once, hold transferable shares in a portfolio across
several lenders and request USDC back in one transaction. A curator chooses
the markets. An allocator moves cash. The holder bears portfolio gains and
losses, and needs enough available liquidity and withdrawal allowance to exit.

| Capability | XOXNO today | Boundary |
| --- | --- | --- |
| [Assets and shares](README.md#vault) | One underlying per vault, SEP-56 deposit, mint, withdraw and redeem, transferable SEP-41 shares, allowances and burns | No basket deposits, swaps or cross-chain settlement. Multiple markets in a controller NFT do not change the vault's accounting asset. |
| [Quotes](ACCOUNTING.md#bounded-entry-and-exit) | Four previews, four maxima, conversions, minimum received or maximum spent on all four flows, optional idle-only exits | A preview prices the trade. A maximum also considers limits. Both can change before settlement. |
| [Allocation](src/operations/allocation.rs) | Up to eight listings. Direct calls into XOXNO, Blend, Precept via Blend, KLend and a restricted nested KVault. Withdraw before supplying. | Deposits stay idle until allocated. No automatic target weights, general swap router, leveraged trading or arbitrary strategy calls. |
| [Exposure](PROVIDERS.md#listing-a-lending-market) | Lower of absolute and percentage caps on each listing, TVL ceiling and minimum idle reserve | Caps constrain new supply. No aggregate cap per provider, collateral or oracle. Exits can raise the remaining exposure percentage. |
| [Liquidity](src/operations/liquidity.rs) | Pay from idle, then an ordered withdrawal queue. Account for shared liquidity. A rejected pull can be skipped. | Full payment or revert. No persistent redemption requests, guaranteed fill, or exit into provider receipts. A failed valuation can block pricing even for idle-only exits. |
| [Returns and fees](ACCOUNTING.md#fees) | Before/after fee APR, management, performance, hurdle and exit fees, two high-water marks, protocol minimum, partner and curator splits, permissionless harvest | APR excludes incentives and exit charges. Unrelated rewards can be swept. No general reward conversion or compounding engine. |
| [Access](../vault-gate/src/lib.rs) | Optional whitelist and identity gate, up to four configurable checks, optional executable pins | Checks can restrict entries and share recipients. Holders can still exit after eligibility changes, subject to normal limits. |
| [Operations](README.md#roles) | Factory, separate owner, curator, guardian, allocator and protocol admin, two-step ownership transfer, delayed actions, veto, immediate cap reductions | Increasing the protocol performance floor requires a timelock. The split and recipient can change immediately. Vault and factory code are immutable. A new provider ABI requires new code and migration. |
| [Continuity](AUDIT.md#recovery) | Deposit and withdrawal limits, time-budgeted withdrawal pause, healthy-market recovery, confirmation of NFT burn and controller closure | Recovery returns healthy positions to idle. It cannot replace a changed executable or write off a position. |
| [Provider evidence](tests/HISTORY.md) | Mixed Stellar testnet runs and [binary fixtures](../../tests/test-harness/tests/vault/providers/fixtures/README.md) | Precept used a redeployed binary with isolated state. KVault is experimental and limited to one qualifying KLend reserve. Testnet evidence does not establish mainnet availability. |

## Stellar

| System and evidence | How it works | Practical difference |
| --- | --- | --- |
| [Upshift Stellar](https://docs.upshift.finance/vault-architecture/stellar) | One underlying. Strategy subaccounts report balances. Wallet subaccounts use an operator-maintained deployed amount. Withdrawals use local cash. | Flexible off-vault mandates. Users may wait for capital to return. XOXNO can pull priced lending positions in the user's transaction and has no operator-entered wallet NAV. |
| [Gami earnUSDC](https://gamilabs.io/vaults/100148/CCL3WITWFFXIHV2I52ECV5DPIEOFSTU3PBPR53ILPLF2IP5KHECXRUTY) | A Stellar USDC product on Upshift. Users receive proportional earnUSDC shares. | Compare it as a curated product. The listing alone does not establish its internal allocations, additional controls or support for other deposit tokens. |
| [DeFindex vault source](https://github.com/paltalabs/defindex/blob/main/apps/contracts/vault/src/lib.rs) | Desired and minimum amounts per asset, optional investment on deposit, proportional withdrawals with strategy unwinds and rebalance instructions. | Supports baskets and reusable strategy contracts. XOXNO prices supported lenders directly and separates deposits from allocation. |
| [KLend and KVault on Stellar](PROVIDERS.md#kamino-accounting-and-trust-assumptions) | XOXNO can hold direct cTokens or shares of a compatible inner vault. It disallows counting the same reserve through both paths. | A nested route adds the inner administrator's decisions. Changed terms can prevent valuation. Solana feature parity is unverified. |

## Other L1s and EVM implementations

| Reference | Capability worth comparing | Where XOXNO differs |
| --- | --- | --- |
| [Morpho Vault V2](https://docs.morpho.org/learn/concepts/vault-v2/) on EVM | Adapters, shared risk identifiers and caps, gates and [permissionless deallocation](https://docs.morpho.org/developers/earn/tutorials/force-deallocate/) beyond the liquidity adapter | XOXNO's ordinary exit can traverse multiple markets. Its caps are per listing and users cannot force a separate deallocation. |
| [Kamino KVault](https://github.com/Kamino-Finance/kvault) on Solana | [Single-token lending](https://docs.kamino.com/products/lending-vaults) with target allocations across KLend reserves | XOXNO spans several lenders. Caps bound allocations but do not select a target mix. |
| [Yearn V3](https://docs.yearn.fi/developers/smart-contracts/V3/VaultV3/) on EVM | Single-asset strategy debt, reported gains and losses, withdrawal queue and profit unlocking | XOXNO reads lending receipts and indexes for current NAV. It has no general strategy reporting or profit-unlock schedule. |
| [Veda BoringVault](https://docs.veda.tech/architecture-and-flow-of-funds/core-components) on EVM | Separates custody, exchange-rate accounting, permissioned strategy execution and user flows. Supports queued settlement and optional instant liquidity. | XOXNO uses a smaller set of direct lending operations and synchronous settlement. |
| [Hyperliquid vaults](https://hyperliquid.gitbook.io/hyperliquid-docs/hypercore/vaults) on HyperCore | Native participation in trading and market-making strategies | XOXNO is supply-only. Trading P&L, margin and liquidation management are outside the mandate. |

## What to prioritize

1. **Aggregate exposure reporting and caps.** At 1,000 USDC in assets, two
   independently capped 30% pools can hold 600 USDC with one provider. A
   provider-wide 40% budget would allow only 400 USDC combined. Include
   nested reserves in the group and report breaches after withdrawals.
2. **Withdrawal visibility.** Show idle cash, each route's available amount,
   shared liquidity and the remaining withdrawal limit. A queue of markets
   is different from a queue of user requests. A future request mechanism
   needs explicit rules for losses and fees while requests wait.
3. **Allocation tooling.** Let an allocator compare current weights with
   targets and simulate a capped rebalance. Keep deposits independent.
4. **Broader mandates only with separate accounting.** Basket issuance,
   swapping another token into USDC and lending USDC across five venues
   are three distinct products. Only the last is implemented here.

These are product recommendations. None changes the audit candidate.
