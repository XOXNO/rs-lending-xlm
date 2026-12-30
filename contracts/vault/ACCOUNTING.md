# Vault accounting

Use [pricing](src/accounting/pricing.rs) for conversions and [fees](src/accounting/fees.rs)
for accrual. [Integer arithmetic](src/accounting/math.rs) uses a checked narrow
product when possible and signed 256-bit arithmetic for larger products.
Asset and share amounts below are integers in their respective smallest units.
One basis point is 1/10,000. Marks use WAD (10¹⁸), APR uses RAY (10²⁷) and
[Kamino receipts](src/providers/receipts.rs) use a denominator of 2⁶⁰.

## Order of settlement

1. [Entry](src/operations/flows.rs) authenticates the operator, checks the
   deposit pause and runs eligibility checks before reading the portfolio.
   It settles pending fees, requires backing, computes the exchange and
   applies bounds, TVL and bucket limits. Minting follows the cash delta check.
2. Exit authenticates the operator, accrues, checks the withdrawal pause and
   prices the burn. Bounds, idle-only requests and limits apply before the
   share allowance and burn. The vault mints any exit fee shares before
   obtaining liquidity and transferring the net payment. Failure rolls back
   the whole transaction.
3. [Reallocation](src/operations/allocation.rs) normally settles fees at the
   initial NAV. It processes negative legs before positive legs. The sole
   exception to accrual is the [recovery pull](AUDIT.md#recovery).

## Bounded entry and exit

`deposit_min` and `redeem_min` require minimum shares and minimum net assets
respectively. `mint_max` and `withdraw_max` cap the assets paid and the shares
burned. These endpoints use the same pricing, gates, allowances, pause rules,
fees and flow limits as the standard calls. An unmet bound reverts with
`Slippage` (922). Both bounded exits accept `idle_only`. When set, the vault
still values every holding but never unwinds a position to pay the exit.

## Share pricing

Use the smallest asset and share units throughout. `total_assets` adds idle
assets to each position's payout rounded down at current lending indexes.
The price includes pending fee shares and uses the same ratio for both
high-water marks.

```text
price = (total assets + 1) / (share supply + 10^decimals_offset)
```

| Call | Caller fixes | Vault calculates |
| --- | --- | --- |
| `deposit` | Assets paid | Shares minted, rounded down |
| `mint` | Shares minted | Assets owed, rounded up |
| `withdraw` | Net assets received | Gross assets including the fee, then shares burned, both rounded up |
| `redeem` | Shares burned | Gross assets rounded down, less the fee rounded up |

For gross assets G and exit fee f in basis points, the fee is
`ceil(G × f / 10,000)`. For a requested net payment N, use
`ceil(N × 10,000 / (10,000 − f))` before converting to shares.
Exit fee shares round down at the same price as the burn. Sub-share
remainders stay in the vault. The conversion views round down without
charging an exit fee. Mint previews round up.

**Example.** In an empty vault with offset 6, depositing 100 asset units
mints 100,000,000 share units. At the same price and a 1% exit fee, redeeming
2,000,000 share units gives 2 gross asset units. The fee rounds up to 1 unit,
so the receiver gets 1. Redeeming 1,000,000 share units would pay zero and
the vault rejects it.

The `preview_*` views include fees. The `max_*` views also consider applicable
limits. A preview alone does not establish that the call can execute.

## Fees

| Fee or parameter | Bound | Basis |
| --- | --- | --- |
| Management | 5% a year | Time elapsed, including periods below the high-water mark |
| Performance | 30% | Share-price gains above the high-water mark |
| Hurdle | 50% a year | Growth of the curator's mark, compounded at each accrual |
| Exit | 1% | Gross assets withdrawn |

The vault accrues fees before entries, exits, positive SEP-41 burns and fee changes.
A burn destroys the holder’s equity without sending assets out. It can raise
the price for remaining holders. A later accrual evaluates that increase
under the same performance rules as other gains. A zero burn leaves the
fee clock unchanged. Positive burns require a priceable portfolio. Anyone can call
`harvest_fees`. One accrual charges at most one year. When supply is zero, both
marks restart at the current price so the next depositor pays no performance
fee on pre-existing assets.

The protocol's second mark has no hurdle. The vault charges the larger of the
curator's performance fee and the protocol minimum on gains above this second
mark. Increases to the floor require a [timed action](README.md#protocol-fee-changes).

All fees are paid in shares. The protocol takes its portion of management and
performance fees first, subject to its performance minimum. The partner takes
its configured part of the remainder and the curator receives the rest. For
example, of 100 management fee shares, a 20% protocol share and a 25% partner
share yield 20 to the protocol, 20 to the partner and 60 to the curator.
The partner receives the entire exit fee.

### Dilution and marks

Let S be real supply before accrual, V virtual shares and A total assets.
For management rate m in bps and elapsed seconds t capped at one year,
let D be seconds per year times 10,000. Management shares are
`floor(S × m × t / (D − m × t))`. Add them to S before measuring gains.

The current mark is `floor(WAD × V × (A + 1) / (S + V))` after that dilution,
stored as a signed 256-bit integer in state and fee events. The hurdle
increases the curator mark by its time-proportional amount rounded down.
Compounding stops at `WAD × i128::MAX`, an upper bound on any realizable
price because effective shares are at least V. See the [integer bounds](tests/lean/Vault.lean). Each positive
mark difference converts to gain as `floor(difference × S / (WAD × V))`.
Apply each fee rate with floor rounding and take the larger asset fee F.
Issue `floor(F × (S + V) / (A + 1 − F))` performance shares. Update the marks
against the diluted price when the current mark exceeds the protocol mark.
This includes gains too small to mint a fee share. The uncollected fraction
is discarded so a later deposit cannot inherit fees on an earlier gain.
Accrual frequency affects this rounding and hurdle compounding. The APR
projection uses one annual step and gives an estimate only.

Protocol and partner fractions round down. The protocol share of performance
fees also covers its proportional minimum rounded down. The curator gets the
exact remainder. See [zero supply](AUDIT.md#empty-supply) for restart behavior.

## Rates

`get_apr` returns simple annual rates in RAY (`10^27` means 100%). Both use
current pool rates and exclude exit fees, swept rewards and future losses.

- `before_fees` divides projected annual income after the pool's reserve cut
  by assets including the virtual unit. Idle assets earn nothing.
- `after_fees` projects one year of share-price growth using the same fee
  calculation, including the hurdle, protocol minimum and recovery of past
  losses. It can be negative when fees exceed income.

## Flow limits

The [buckets](src/accounting/limits.rs) use the pre-flow NAV. Deposited assets
consume deposit capacity and restore withdrawal capacity. Net withdrawals do
the reverse. The active withdrawal cap is the greater of the configured floor
and the percentage of NAV rounded down. Zero withdrawal bps disables this
bucket. A zero absolute market cap instead stops new allocation to that route.

## Liquidity

An exit uses idle assets first, then each market in queue order. The vault
skips rejected withdrawals and limits each request by cash and utilization.
It counts each hub's liquidity once across spokes. A listing without a
position contributes no liquidity and needs no rate or index update.

`max_withdraw` quotes net assets. `max_redeem` returns the full balance if its
positive payout fits. Otherwise it targets the highest payable net amount
within the limit, avoiding extra shares for the same payout. It returns zero
if no redemption pays a positive amount.

Both quotes may be conservative. Execution can retry after accruing pending
protocol revenue, which can free liquidity. Neither quote accounts for
transaction resource limits. A large exit across many spokes may need splitting.

**Pending losses.** A bad debt affects the share price only after write-off.
Holders exiting earlier can leave the loss to those who remain. A holder can
also trigger the write-off and deposit again in one transaction. Withdrawal
limits restrict aggregate net flow but cannot prevent this timing effect.
When a loss is likely, the guardian should pause deposits and an allocator
should withdraw from the affected market as liquidity permits.
