# Vault candidate evidence, 27 December 2026

Historical run. See the [current candidate](../AUDIT.md) for newer builds.
This run used standard `7d767d0476629550634930a1c3b8552223686ae375f48448102551a645a64d25`
and short `658b7a2a881750898844ca596a5efa33565e5fc714bfb4e18105c0d27add5831` on Stellar testnet.
The standard factory deployment enforces the one-day minimum. The other six
vaults use the short test build so that governance changes can execute during
the run. Only the standard build is intended for deployment.

## On-chain checks

The [receipt ledger](freeze-receipts.csv) lists 201 distinct successful
transactions, including setup and provider calls, from ledgers 6477227 to
6477480. We decoded each envelope, recomputed its testnet transaction hash,
and checked the source and result against Horizon. The WASMs were already
installed, so the repeat run required no new code uploads.

Across the seven vaults, 33 public methods were submitted and 23 were read.
All [150 simulations](freeze-simulations.csv) matched the expected outcome,
including 51 expected contract errors. An "ok" records a successful call.
It does not certify every value returned. The first 23 simulations used the
mixed vault, the rest used the staged vault. The simulation table omits
read-only checks made outside the scenario matrix.

| Scenario | Vault | Result |
| --- | --- | --- |
| Standard | `CBHCS4UIALRIKVSW4U623HM5YRXUTRVTDUS5ZGUI2WYS42MX36MOTRQE` | Factory creation, 10 XLM deposit, consecutive harvests, fee update and full withdrawal |
| Mixed | `CDLQWTCZQEE525IUVPQGS5M4NJ22H36J4RZW77FCQ4AMOI6FRXSZWR3Z` | Five routes returned 24.9999999 XLM in one redemption. A second 10 XLM deposit tested a 4 XLM pull with deposits paused and the cap zero. Marks and accrual time stayed fixed during recovery. |
| Extra and roles | `CB25X57MU43JGJVXEOQANAXSJVALILXAEVSK2HGWBYAG4IYXOAOYCWF3` | Bounded flows, transfers, burns, veto, queue, cap cuts, delisting, role and ownership transfers |
| Direct | `CB7SA2OQYJCEN7ZH5D6KNZAIV7MWX2ABZTJJTEMLA2QR6VTVV77WR3TC` | Four providers, 20 XLM deposited, 1 withdrawn, rebalance and 18.9999999 redeemed |
| Nested | `CATWJOWF344AC5TIYQWXAYGLW72HY5ZGSFETMT7V3DBUD6UPPKILAHWX` | KVault only, 10 XLM deposited, 2 withdrawn and 8 redeemed. Also used for the reward sweep. |
| Staged and phases | `CAEOKM4F2J4PH2KXVISM667THZWURM6NOITQL26Q7HE2GQRF2URYLC3L` | Pulled KVault before redeeming 24.9999999 XLM. Reused for fee, limit, gate, pause, role and market changes. |
| Floor | `CCXYZZT4AKFB2CGTR7C5Z5O2ECIGABR2ZIFAX6HUKWLMW42WFIRVD2HC` | Five routes with a protocol performance floor and zero curator performance and management rates |

All seven fetched contracts matched their respective local WASMs byte for
byte. The [route addresses](testnet.md#routes) are unchanged. The fetched
Blend, Precept, KLend, KVault and both direct cToken binaries matched their
configured hashes. Precept used its mainnet binary redeployed on testnet.
KVault was a controlled deployment invested in KLend 5/0. The direct vault
used KLend 5/0 alone alongside XOXNO, Blend and Precept. Five-route vaults
used direct KLend 3/0 alongside nested 5/0.

## Fees and closure

The staged vault allocated 5 XLM to each route out of 27 XLM. Terms were
5% management, 20% performance, 5% hurdle, 1% exit, 20% protocol share,
5% protocol floor and 25% / 30% partner shares of management / performance
after protocol fees. An integer replay of eight fee events matched each
recipient and both marks using ledger times. The initial NAV was 269,999,999
stroops. The replay uses 280,000,000 at the post-donation harvest, including
one stroop inferred from the event values beyond the 1 XLM donation.
This checks consistency, with no independent measurement of that stroop.
The 1 XLM withdrawal burned 9,810,335,528,278 units. Redeeming another
1,000,000,000,000 paid 1,019,332 stroops.

The floor vault harvested 481,694,605,080 share units for the protocol
alone after a 1 XLM donation. The holder received 25.6904999 XLM after
the exit fee. After both fee resets the recipient received 0.3094999 XLM.

A zero share supply did not always close the final position. In the staged
vault one stroop remained in XOXNO account 454. In the floor vault one
KLend receipt remained. Full allocator pulls in ledgers 6477480 and 6477342
respectively moved the residuals to idle XLM. The position NFT contract
emitted a burn event during the pull for account 454.
The extra, staged and floor vaults each ended
with one idle stroop. The other four ended with zero assets.

Final reads found zero supply, no pending actions, empty account maps,
empty Blend and Precept positions, zero direct and nested receipt balances
and zero KVault share allowance. Controller accounts 449, 450, 451, 452,
453 and 454 were absent and each NFT lookup returned contract error 200.

These flows cover the previous testnet scenarios. They do not exhaust
withdrawal orderings or establish production behavior over long accrual
periods, defaults, upgrades, or changes in third-party deployments.

## Mutation results

The [per-mutation record](freeze-mutations.csv) covers all 915 names across
the six round-robin shards. We ran `make mutants-vault` in isolated copies
with one property case and seed zero for each integration mutation. The
shell interrupted the first pass after 453 outcomes. We retained 401 catches
and 29 compile failures, then ran the remaining 485 names, including the 23
pending misses, against fresh baselines. All resumed shards had the added
tests. The initial harness is separate from the vault unit tests. The
production sources and candidate list were identical throughout.

| Stage | Caught at stage | Remaining viable cases |
| --- | ---: | ---: |
| Integration harness | 747 | 115 |
| Standalone tests | 110 | 5 |

Of the 915 changes, 53 failed to compile and none timed out. The raw
detection rate is 857/862 (99.42%). The five misses remain in the denominator
and produce exit status 2 on affected shards. The separate replay of 60
changes is a cross-check and adds nothing to these totals.

## Original survivors

Every one of the previous 60 cases was replayed against the new native
tests. The [mutation table](freeze-mutations.csv) records the focused
outcome and the failing test names for each case. The [test guide](TESTING.md#mutation-runs)
shows how to reproduce that selection. No mutation was filtered out of the
full score.

| Area | Previous survivors | Detected on replay | Main observation |
| --- | ---: | ---: | --- |
| [KVault](providers/kamino.rs) | 20 | 20 | Route identity, allocation, backing, deposit deltas and invested yield |
| [KLend](providers/kamino.rs) | 14 | 14 | Receipt identity, reserve issuance, liquidity and settlement |
| [Blend](providers/blend.rs) | 13 | 13 | Cash, share changes, full burn request and curve boundaries |
| [XOXNO](providers/queue.rs) | 2 | 2 | Supply record and utilization headroom |
| [Withdrawal queue](../src/operations/liquidity.rs#L75) | 6 | 6 | Live hub cash, cached external quotes and first-pass refresh keys |
| Accounting and governance | 5 | 0 | Same outputs at the boundary, as detailed below |

At the Blend kinks the two comparisons produce identical arithmetic with
a full curve. The test also supplies a projected response that omits unused
upper segments. The mutations then require fields the original code never
reads. This is a distinction in data dependencies, not a difference in APR
for a fully populated reserve.

### Five remaining substitutions

These arguments concern return values, state and events under reachable
vault invariants. Execution cost may differ. They are review notes and do
not constitute a formal equivalence proof.

| Source | Substitution | Why the outputs agree |
| --- | --- | --- |
| [Fee accrual](../src/accounting/fees.rs#L78) | `>` to `>=` | At equality the price equals the protocol mark. Both marks start equal. The hurdle only lifts the high-water mark, and both marks take the maximum with the same post-fee price. Neither gain is positive. The extra calculation mints zero performance shares and leaves both marks fixed. |
| [Bucket level](../src/accounting/limits.rs#L51) | `<` to `<=` | At capacity the refill branch saturates and clamps to capacity. The decay branch subtracts a fraction of zero. |
| [Signed scaling, amount](../src/accounting/math.rs#L36) | First `<` to `<=` | Only a zero amount changes sign classification. With positive denominator `d`, the adjusted zero product has magnitude at most `d - 1`. Division truncates to zero. |
| [Signed scaling, numerator](../src/accounting/math.rs#L36) | Second `<` to `<=` | Only a zero numerator differs. The same bound applies, including `d = 1`. |
| [Action cancellation](../src/governance/actions.rs#L73) | `<` to `<=` | The executed ID has already been removed by `close_action`. Every ID left in the pending map differs from it. |
