# Vault

The vault takes one asset and mints SEP-41 shares through the SEP-56 interface.
Allocators supply the asset to controller markets that the curator listed. The
[factory](../vault-factory/src/lib.rs) deploys vaults with fixed protocol
values.

| | |
| --- | --- |
| Custody | Idle assets in the vault. Supplied assets in one controller account per spoke |
| Upgrade | None. See [ADR-0024](../../docs/explanation/decisions.md#adr-0024) |
| Errors | `VaultError` 901–920, in the [error reference](../../docs/reference/errors.md#vault) |
| Rules | [INV-VAULT-01 to INV-VAULT-05](../../docs/reference/invariants.md#vault) |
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
  action. A strict limit can still make a full exit longer than one delay.

A guardian, curator, or owner can pause withdrawals with no time limit. Holders
cannot exit during that pause. The vault is therefore not free of custody risk.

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
