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
| Rules | [INV-VAULT-01 to INV-VAULT-07](../../docs/reference/invariants.md#vault) |
| Tests | `cargo test -p test-harness --test vault`, against the real controller and pool |

## Roles

Each role also holds the powers of the roles below it, except where noted.

| Role | Immediate powers | Timelocked powers |
| --- | --- | --- |
| Owner | Replace the curator, raise the timelock, propose a new owner | Lower the timelock, replace the guardian |
| Curator | Settings, allocators, whitelist, reward sweep, empty-market removal | Raise caps, change fees, set the withdrawal limit |
| Guardian | Cut caps, pause, veto queued actions | None |
| Allocator | Move assets between idle and listed markets, order the queue | None |
| Protocol admin | Set the protocol fee, hand over the role | None |

The allocator holds none of the guardian powers, and the guardian cannot
allocate. The protocol admin is separate from every other role.

No role can send the vault asset to an address that it chooses.

## Holder protection

- Actions that add risk wait 1 to 30 days. `get_pending_actions` shows them.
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
| Hurdle | 50% a year | Growth of the mark before the performance fee applies |
| Exit | 1% | Gross assets withdrawn |

All fees are paid in shares. The protocol takes its share first, then the
partner, then the curator. The protocol floor applies even when the curator
performance fee is lower.

The protocol admin can change the protocol fee without delay. A change does not
reduce shares already held, and it applies to later fees only.

## Liquidity

An exit takes idle assets first, then each market in queue order. The vault
reads the pool's cash and utilization ceiling to size each withdrawal. It skips
a market that cannot pay. `max_withdraw` reports the total that is available.
An exit that touches many spokes can exceed the transaction limits. Split it.

The rate limits count net flow. A deposit adds to the withdrawal level, and a
withdrawal adds to the deposit level.

## Limits

| Limit | Value |
| --- | --- |
| Listed markets | 8 |
| Positions in one spoke | The controller position limit, at most 5 |
| Allocators | 4 |
| Pending actions | 16 |
| Decimals offset | 3 to 10 |
