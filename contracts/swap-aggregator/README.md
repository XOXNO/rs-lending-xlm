# Swap Aggregator

The swap aggregator is a Soroban DEX router. It runs multi-hop, multi-venue
routes that are built off-chain and passed as bytes. Controller strategies
(`multiply`, `swap_collateral`, `swap_debt`, `repay_debt_with_collateral`) use
it, and anyone can call it for a plain swap.

| | |
| --- | --- |
| Owner | OZ `Ownable`, two-step |
| Trust | Untrusted by the controller, which checks balance deltas |
| Venues | Aquarius, Comet, Curve, Phoenix, Soroswap, Sushi |
| Client | [`interfaces/swap-aggregator`](../../interfaces/swap-aggregator). It drops `Env` |

## Swap

```text
execute_strategy(sender, total_in, swap_xdr) -> amount_out
```

`swap_xdr` decodes to a `StrategyPayload`:

- `amounts`: amount registry (`total_min_out`, fixed inputs, burn floors,
  mint min-shares).
- `assets`: address registry (tokens, pools, LP share tokens).
- `ops`: packed instructions. They hold a 10-byte header (version, `token_in`,
  `token_out`, `min_out`, `referral_id`, instruction and weight counts), one
  5-byte record per instruction, then u24 split weights. Instructions index the
  registries by `u8`. The layout is in `src/program.rs`.

Settlement overview:

1. Authorize `sender` and pull `total_in`.
2. Take the fee on the input token before the hops, or on the output token after the hops.
3. Run the hops. Adapters return nothing. The dispatcher credits only the
   router's **measured** balance change per hop, never a venue report or
   payload amount.
4. Revert if output is below `total_min_out`.
5. For a SAC `token_out`, call the SAC `trust` (CAP-73) for `sender`. For a
   `G...` sender, the call opens a missing trustline. The trustline needs the
   sender's signature and a 0.5 XLM reserve. For a `C...` sender or an existing
   trustline, the call does nothing. A failed call is ignored. Step 6 then
   reverts.
6. Send `token_out` to `sender`.
7. Move remaining dust to the admin bucket. Revert with `ExcessiveResidual` if
   a residual exceeds its allowance.
8. Publish `SwapEvent`.

Version 1 sends all net output. Version 2 is reverse-only:

- The sender authorizes `total_in` as a maximum input cap.
- The router sizes each hop backwards from the requested payout plus its output
  fees, executes the hops forwards, and refunds unspent source tokens to the
  sender before settling fees. The event reports actual input spent.
- Phoenix and Curve may yield extra atomic units: final output dust joins the
  protocol fee, and intermediate dust is subject to the residual limit.
- Comet can supply a source hop. A missing venue quote or insufficient input cap
  reverts the entire swap.

## Fees

The [formulas](../../docs/reference/formulas.md#swap-router-fees-and-splits)
list the fee, split, and residual formulas.
`referral_id == 0`, or an unknown or inactive referral, pays no static or
referral fee. The off-chain quote model matches. Version 1 charges on input
unless only the output token is fee-whitelisted. Version 2 calculates both fees
on the fixed payout and deducts them from gross output. Leftovers go to the
admin bucket on every swap.

`sweep_balance` sends only the balance above fee backing, read from the
per-token `ReservedTotal` (sum of that token's fee buckets). **Do not upgrade
in place from a build without this counter.** The counter then reads zero,
`sweep_balance` treats fee backing as free, and fee claims fail
`InternalInvariant`.

### Operations

For a 0.50% router fee, run `make mainnet setAggregatorFee 5` and
`make mainnet addAggregatorReferral OWNER 45` with the admin signer
(`SIGNER=ledger` for the mainnet owner). Pass the returned ID as `referral_id`
in quote requests. To create a referral with 25 bps each for the partner
and protocol in one call, use `make testnet addAggregatorReferral OWNER 25 25`.
Edit both rates with `make testnet setAggregatorReferralFee ID 25 25`.
Omitting the protocol rate or passing `null` selects the global rate.
Passing `0` waives the protocol fee. Creation, edits, and swaps require the
referral rate plus the effective protocol rate to be at most 1,000 bps.
Direct contract callers pass the third
argument to both `add_referral` and `set_referral_fee` after upgrade.
DEX pool and network fees are extra.
`make mainnet addAggregatorWhitelist TOKEN` picks the preferred fee token. It
does not restrict tradable tokens.

Use `make <network> claimAggregatorReferralFees ID TOKEN... SIGNER=KEY` for
both first and monthly claims. Payment goes to the stored referral owner. If a
trustline is missing, use the owner's key so they can authorize opening it in
the same transaction. Once the trustlines are open, any funded signer can run
the same command. For both admin and referral claims, a `G...` recipient must
exist on-chain and have enough XLM reserve for each new trustline.
Issuer restrictions and trustline limits still apply.
If any payout fails, the entire claim reverts. Query a balance:

```sh
make view-id NETWORK=mainnet CONTRACT_ID=ROUTER \
  FN=referral_fee_balance ARGS='--id ID --token TOKEN'
```

## Entrypoints

Signatures and authority are in the
[endpoint reference](../../docs/reference/endpoints.md#swap-aggregator).
`set_static_fee` takes at most `FEE_CAP`. `admin()` panics `NotAdmin` if the
owner is unset. `get_owner()` returns `None`.

## Storage and TTL

All keys are variants of `DataKey` in [`src/types.rs`](src/types.rs).

| Key | Tier | Holds |
| --- | --- | --- |
| `StaticFeeBps` | instance | Static fee, in BPS |
| `WhitelistedTokens` | instance | Preferred fee tokens |
| `ReferralCounter` | instance | Highest referral id issued |
| OpenZeppelin `Ownable` owner | instance | The admin |
| `Referral(id)` | persistent | `ReferralConfig` |
| `AdminFee(token)`, `ReferralFee(id, token)` | persistent | Fee buckets, in token amount |
| `ReservedTotal(token)` | persistent | Sum of that token's fee buckets |

The constructor and contract state-changing entrypoints renew the instance TTL
(`renew_instance`); OpenZeppelin `Ownable` `transfer_ownership` and
`accept_ownership` do not. Persistent entries extend with
`TTL_THRESHOLD_SHARED` / `TTL_BUMP_SHARED` on read and on fee-bucket change. An
emptied bucket is removed.

## Events

Each swap publishes `SwapEvent` for volume and fee indexing
([fields](../../docs/reference/events.md#swap-aggregator-events)). For version 2,
`static_fee` includes the fixed-output surplus in `fee_token`. Ownership
changes publish the stock OpenZeppelin `Ownable` events
([inherited events](../../docs/reference/events.md#inherited-events)).

## Layout

```text
src/
  lib.rs          public API (Router + Ownable)
  execute/        strategy orchestration + residual accrual
  program.rs      packed instruction stream: layout, decode, validation
  fees.rs         static + referral fee apply/claim
  storage.rs      keys, TTL, fee buckets, whitelist, referrals
  constants.rs    fee cap, PPM, residual policy
  math.rs         checked arithmetic
  types.rs        StrategyPayload, venues, storage keys
  vault.rs        invocation-local balance ledger
  venues/         per-DEX hop adapters (aquarius/ and curve.rs have LP mint/burn)
  errors.rs       error codes
  events.rs       SwapEvent
tests/unit/       unit tests, mounted by #[path] from lib.rs
```

## References

- Errors: [`docs/reference/errors.md`](../../docs/reference/errors.md#swap-aggregator)
- Curve fixtures: [`tests/fixtures/curve/README.md`](tests/fixtures/curve/README.md)
