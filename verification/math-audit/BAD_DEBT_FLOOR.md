# G-02: supply-index floor after repeated bad debt

**Target:** immutable `v2.1.0` (`72879c0935502441d0ce2f9bcce4468c85d8b3b5`). This is a **documented accounting exception**, not a newly discovered free-drain exploit. [ADR-0012](../../docs/explanation/decisions.md#adr-0012) says the nonzero floor can leave unpaid backing and that a displayed claim is not guaranteed withdrawal. The [threat model](../../docs/explanation/threat-model.md) explicitly disclaims guaranteed pro-rata cash payout. The floor and backing guard also existed at `v1.1.0`.

## Exact state algebra

Let `Q = 10^27`, `F = Q/1000`, `S` be supplied RAY shares, `D` borrowed RAY shares, `I_s` and `I_b` their indexes, and `C` native-asset cash. For a debt position `P` seized from a market with `S I_s > 0`, the v2.1.0 code computes:

```text
V = half_up(S × I_s / Q)
B = ceil(P × I_b / Q)
L = min(B, V)
f = floor((V − L) × Q / V)
I_s' = max(floor(I_s × f / Q), F)
D' = D − P                    C' = C
```

The debt leg uses ceiled RAY debt value, floors the reduction factor and index multiplication, then clamps the index ([interest.rs](../../contracts/pool/src/interest.rs), [seize.rs](../../contracts/pool/src/ops/seize.rs)). With no debt left, native-asset displayed claims are `N = floor(floor(S × I_s'/Q) / 10^(27−decimals))`; the measured shortfall is `H = max(0, N − C)`. More generally, [backing_shortfall](../../contracts/pool/src/guards.rs) subtracts ceiled debt from floored claims at RAY precision, floors once to asset units, then subtracts cash. `recapitalize(amount)` credits `min(amount,H)` to cash and refunds the rest ([recapitalize.rs](../../contracts/pool/src/ops/recapitalize.rs)).

## Public Controller reproduction at configured limits

The focused [Controller regression](../../tests/test-harness/tests/controller/bad_debt_floor_repro.rs) passed against exact-tag WASMs in a disposable worktree; the tag checkout was not modified. It used the harness USDC market's **95% maximum utilization**, default **$5 minimum borrow collateral**, and Blue Chip XLM **75% LTV**. It set a fixed XLM oracle sanity band of **$0.05–$1.00**, matching checked-in mainnet configuration, then used `set_price_keeping_sanity_band` for each price move. The harness oracle is mocked; this establishes code reachability within the configured price domain, not that live feeds would follow this sequence. The harness market caps (10 million tokens each) are looser than checked-in Blue Chip caps, but every amount below also fits those checked-in caps.

Two accounts supply 50,000 USDC each, leaving `S = 100,000 Q` and `I_s = Q`. Three separate accounts deposit XLM at $0.10, borrow USDC, then see XLM at $0.05. Each is insolvent and the owner calls the public, owner-gated `force_socialize_bad_debt` endpoint. There is no time advancement or interest accrual.

| Cleanup | XLM deposited | USDC debt removed | USDC cash after | USDC index after | USDC claims after |
|---|---:|---:|---:|---:|---:|
| Alice | 1,300,000 | 95,000 | 5,000 | 0.05 | 5,000 |
| Dave | 65,000 | 4,750 | 250 | 0.0025 | 250 |
| Eve | 3,300 | 237.5 | 12.5 | **0.001 floor** | **100** |

Each draw is 95% of the then-current USDC claim and leaves more than the debt-mint 2% liquidity buffer. At the third cleanup, proportional write-down would give `I_s = 0.000125` and claims of 12.5 USDC. The clamp instead gives 100 USDC in claims and `H = 87.5` USDC. The two suppliers each display 50 USDC. Without the clamp, each would have a 6.25 USDC claim.

The test then executes Bob's ordinary Controller withdrawal of **12.5 USDC**, which succeeds and exhausts cash; Carol cannot withdraw even one native USDC unit. The [Pool withdrawal](../../contracts/pool/src/ops/withdraw.rs) burns Bob's shares before checking reserves and exit utilization. With all debt burned, the [utilization guard](../../contracts/pool/src/guards.rs) returns immediately; there is no backing-shortfall exit guard. Bob may withdraw after the write-off if he owns the account; an authorized delegate can also act. In this example Bob receives 6.25 USDC more than his proportional share of residual cash, while Carol receives 6.25 less. The floor does not create tokens: total cash paid remains 12.5, and the 87.5 USDC shortfall remains as outstanding nominal claims after Bob's exit.

This path needs **three severe defaults**, three owner decisions to socialize accounts with collateral above the $5 permissionless dust cap, and repeated XLM moves between $0.10 and $0.05. The XLM collateral is reclassified as protocol revenue in its own market on cleanup; its value is not credited to the USDC pool. The sequence therefore describes *per-market* USDC accounting, not total protocol economic loss. None of these cleanups can be invoked by an arbitrary caller in this state; `clean_bad_debt` requires collateral at or below $5. A single 95%-utilization wipeout leaves a 5% index and does not reach the 0.1% floor. Interest growth alone, without share or cash-changing operations, does not turn a 5% residual cash fraction into a sub-floor fraction.

## Interpretation and proof boundary

The nonzero floor is an intentional share-conversion policy. Its **positive-cash ordering effect** is a consequence of that policy: once underbacked, withdrawal order allocates the remaining cash. Whether to change that allocation is a protocol policy decision. A guard requiring `H = 0` on ordinary exits would freeze all supplier cash until recapitalization; a pro-rata residual-cash rule would need an explicit claim model and rounding policy. The present `require_backed_market` gate protects **new supply**, and recapitalization can repair `H` without minting shares.

The Aeneas/Lean `apply_bad_debt_spec` proves the clamped index formula and `seize_apply_spec` proves preserved stored-state bounds and unchanged cash. `PoolInv` covers share, cash and index ranges, **not** `claims ≤ cash + debt` or pro-rata redemption. `backing_shortfall_spec` specifies the measured deficit; the extracted Pool model excludes token transfers, public entrypoints and `Cache::transfer_out` ([pool proof notes](../../verification/aeneas/docs/pool.md)). Thus the existing proofs are consistent with this state but do not establish an equal residual-cash allocation across suppliers. The targeted Controller test supplies the endpoint reachability check; it is not a proof of live oracle behavior.

**Targeted verification:** `cargo test -p test-harness --test controller three_mainnet_cap_defaults_leave_cash_first_come_at_index_floor -- --nocapture` passed both against v2.1.0 WASMs in `/tmp/math-audit-floor-v210` and against the current candidate after `make build` regenerated its WASMs. The retained test is [bad_debt_floor_repro.rs](../../tests/test-harness/tests/controller/bad_debt_floor_repro.rs).
