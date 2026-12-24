# Vault

The vault takes one asset and mints SEP-41 shares through the SEP-56 interface.
Allocators supply the asset to controller markets that the curator listed. The
[factory](../vault-factory/src/lib.rs) deploys vaults with fixed protocol
values.

| | |
| --- | --- |
| Custody | Idle assets in the vault. Supplied assets in one controller account per spoke |
| Upgrade | None. See [ADR-0024](../../docs/explanation/decisions.md#adr-0024) |
| Errors | `VaultError` 901–921, in the [error reference](../../docs/reference/errors.md#vault) |
| Rules | [INV-VAULT-01 to INV-VAULT-08](../../docs/reference/invariants.md#vault) |
| Tests | `cargo test -p test-harness --test vault`, against the real controller and pool |
| Fuzzing | `make fuzz-one TARGET=vault` |
| Mutation | `make mutants-vault` |
| Testnet | The `vault` lane of [the integration suite](../../tests/integration/README.md) |

## Roles

Each role also holds the powers of the roles below it, except where noted.

| Role | Immediate powers | Timelocked powers |
| --- | --- | --- |
| Owner | Replace the curator (this also removes the allocators and the queued curator actions), raise the timelock, propose a new owner (acceptance cancels the queued owner actions) | Lower the timelock, replace the guardian |
| Curator | Settings, allocators, whitelist, reward sweep, empty-market removal | Raise caps, change fees, set the withdrawal limit, set the gate |
| Guardian | Cut caps, pause, veto queued actions | None |
| Allocator | Move assets between idle and listed markets, order the queue | None |
| Protocol admin | Set the protocol fee, hand over the role | None |

The allocator holds none of the guardian powers, and the guardian cannot
allocate. The protocol admin is separate from every other role.

No role can send the vault asset to an address that it chooses.

A deposit stays idle until an allocator supplies it with `reallocate`. A user
call never puts assets into a market. Otherwise a depositor could move the vault
into a market with a pending loss.

## Holder protection

- Actions that add risk wait 1 to 30 days. `get_pending_actions` shows them.
- Only the end-to-end build, with the `short-timelock` feature, has a floor of
  one minute instead of one day. Its `timelock` meta entry identifies it.
- Execution needs withdrawals to be open for one full delay. A guardian change
  is exempt, so a hostile guardian cannot keep its role.
- An executed action cancels the older queued actions that it replaces.
- `set_settings` cannot limit an exit. A withdrawal limit is a timelocked
  action.

A withdrawal limit is off (`bps = 0`) or allows 5% to 25% of the vault's
current assets each day:

- The allowed amount follows the vault size. No value can stop exits.
- `floor` is an asset amount that is always allowed each day, also when it is
  more than 25% of a small vault. It must be positive. Set it to a useful
  amount, because a percentage alone gets smaller with each exit.
- A holder with most of the shares can need many days to exit. At 5% and a
  small floor, one holder needs about 45 days to withdraw 90%.
- All holders share the allowed amount.
- A new limit keeps the level that the holders already used. A higher limit
  refills over one day.

A guardian, curator, or owner can pause withdrawals. All pauses share one
budget:

- A new vault has 14 days of budget. A pause ends when the budget is empty.
  Withdrawals then reopen at once. No transaction is necessary.
- A pause that starts during a pause does not extend it.
- An early unpause returns the unused time.
- The budget refills from zero to 14 days in 90 days of open withdrawals. A new
  pause needs one day of budget, thus more than six open days after an empty
  budget.
- `get_state` shows the reopening time as `exits_open_since`.

Holders cannot exit during a pause. The vault is therefore not free of custody
risk. The lending protocol can also pause a market, and the vault cannot limit
that pause.

## Access control for users

Two controls decide who may enter. A user must pass each one that is on.

| Control | Set by | Decision |
| --- | --- | --- |
| Whitelist | Curator, at once | The vault stores the listed addresses |
| Gate | Curator, through the timelock | A contract answers `verify_identity(account)` |

The vault checks the payer and the share receiver of a deposit, and the receiver
of a share transfer. It never checks a withdrawal, a share sender, or the
receiver of withdrawn assets. A broken gate therefore stops entries only. A
vault that must freeze assets needs another design.

A gate admits an account when the call returns nothing. Each failure refuses it.
`verify_identity` is the function of the OpenZeppelin `IdentityVerifier`, so
such a verifier can be the gate. The vault reads the answer again for each
entry, so a revoked or expired claim stops the next entry.

For other identity systems, deploy the
[configurable gate](../vault-gate/src/lib.rs). It stores one to four checks, and
an account must pass all of them:

| Field | Meaning |
| --- | --- |
| `contract`, `function` | The call |
| `wasm_hash` | Optional code hash. Other code refuses every account |
| `args`, `account_index` | The fixed arguments, and the position of the account |
| `returns` | The boolean that admits. `None` for a function that returns nothing |

For a list of blocked accounts, set `returns` to `false`. The admin of a gate
can replace the checks without a delay. A gate without an admin cannot change.

The vault does not make a configured call itself. The vault authorizes each call
that it makes, so a configured token transfer could take its assets. The gate
contract holds no assets.

A contract that deposits for a user is the payer. The gate must admit that
contract too.

## Controller accounts

The vault holds one controller account for each spoke. The account ID is the ID
of its position NFT.

- A supply without an account sends ID 0. The controller mints the NFT and
  returns the new ID, which the vault stores.
- The controller burns the NFT in the call that closes the last position. The
  vault checks the account after each withdrawal and then removes the ID.
- An exit that takes the full value of a market closes that position.
- The last holder can leave a few asset units that belong to the virtual
  shares. The account then stays open, and the next supply uses it again.

## Fees

| Fee | Bound | Basis |
| --- | --- | --- |
| Management | 5% a year | Assets, by elapsed time, also below the high-water mark |
| Performance | 30% | Share-price gains above the high-water mark |
| Hurdle | 50% a year | Growth of the mark before the performance fee applies. It compounds at each accrual |
| Exit | 1% | Gross assets withdrawn |

All fees are paid in shares. The partner recipient gets the whole exit fee. For
the other fees, the protocol takes its share first, then the partner, then the
curator.

The protocol gets a minimum performance fee on every gain. A lower curator fee
or a hurdle does not reduce it. The vault keeps a second mark without the hurdle
for this purpose. The minimum is a part of the performance fee, not an addition
to it. Below the hurdle, holders pay only the minimum.

The protocol admin can change the protocol fee without delay. A change does not
reduce shares already held, and it applies to later fees only.

## Rates

`get_apr` returns two annual rates in RAY. A value of `10^27` is 100%.

| Field | Meaning |
| --- | --- |
| `before_fees` | Income of all markets divided by all assets. Idle assets earn nothing, so they lower it. The pool has already taken its reserve cut |
| `after_fees` | Growth of a holder's share value in one year at that income, after every management and performance fee |

The vault runs its own fee code for `after_fees`. The value thus includes the
hurdle, the protocol minimum, and a loss that must recover before a performance
fee applies. It is negative when the fees exceed the income.

Both rates are simple annual rates, not compounded yields. They use the current
pool rates and change with each loan and deposit. They leave out the exit fee,
because a holder pays it one time (`exit_fee_bps` in `get_fees`). They also leave
out swept rewards and possible losses.

## Liquidity

An exit takes idle assets first, then each market in queue order. The vault
reads the pool's cash and utilization ceiling to size each withdrawal. It skips
a market that cannot pay. `max_withdraw` reports the total that is available.
An exit that touches many spokes can exceed the transaction limits. Split it.
`max_withdraw` and `max_redeem` do not include those limits.

**Pending losses.** The lending pool records a bad debt only when someone writes
it off. The share price does not show the loss before that. A holder can exit at
the full price, and the remaining holders then carry the loss. The holder can
also trigger the write-off and deposit again in one transaction. A withdrawal
limit reduces the total amount that can leave. It does not stop a holder who has
less than the limit, or who deposited on the same day. Lenders in the pool have
the same risk. The guardian must pause deposits, and an allocator must leave the
market, as soon as a loss is likely.

The rate limits count net flow. A deposit adds to the withdrawal level, and a
withdrawal adds to the deposit level.

## Limits

| Limit | Value |
| --- | --- |
| Listed markets | 8 |
| Positions in one spoke | The controller position limit, at most 5 |
| Allocators | 4 |
| Pending actions | 16 |
| Decimals offset | 6 to 10 |
| Asset | It must deliver the full amount of each transfer. A deposit of an asset with a transfer fee fails |
| Signed `mint` | The asset cost rises with interest, so a wallet signature for an exact amount can expire. Use `deposit` |
