# Triage of the supplied v2.1.0 report revision

The user-supplied report is a set of audit leads, not proof that each stated
impact is reachable. These observations refer to the immutable `v2.1.0` tag.
They are kept separate from the modified remediation checkout.

## Origin across the two tags

The target-HF multiplication, checked portfolio sums, partial pro-rata
shortfall, full-close half-up/floor mismatch, and sparse TWAP acceptance are
already present at `v1.1.0`. The zero-denominator utilization formula in
LOW-01 also predates the release. **The supplied coarse-unit zero-credit example
is introduced by a v2.1.0 change:** the release changed
`calculate_repayment_amounts` from pricing
the capped native-unit amount with `feed.usd_value_wad` to pricing the
underlying scaled debt with `position_value_floor`. The later no-seizure refund
branch still returns early when that floor is zero. A zero-credit native-unit
case with a very low-priced, fine-decimal token may have existed before this
change; no claim of global novelty is made. The changed coarse-unit path
matters for release regression ownership even though the checked-in
listing-domain loss remains dust-sized per call.

| Lead | Source check | Remaining reachability / impact check |
| --- | --- | --- |
| SYN-HIGH-01, full seizure | Confirmed as F-01 by an exact public-path reproduction. | Large loss requires a high-value native debt unit. The user excludes such listings as a governance assumption; checked-in mainnet five-leg unit sum is at most $0.006000332. |
| SYN-HIGH-02, target multiplication and portfolio totals | Confirmed generic-configuration `i128` overflow sites. A focused unit witness and governed public tag liquidation reproduce the target-HF trap. A second public tag sequence overflows both two-market collateral and borrow total views after one-year accrual while each Pool market stays under its value ceiling. See [OVERFLOW_TRIAGE.md](OVERFLOW_TRIAGE.md) for exact arithmetic and excluding Lean premises. | The checked-in mainnet price bands and five-position limit give a loose `10×` target product below 1.5% of `i128::MAX`, even at maximum target HF. Deployed severity needs actual oracle/spoke settings. |
| SYN-MED-01, positive token repayment valued at zero | The tag's full-cap debt valuation can store `usd_wad = 0` for a positive native-unit payment; the refund path skips that leg. A focused public test on the tag accrues and partially repays XLM dust, then shows liquidation pulling another XLM unit for zero USD credit. | Confirmed public path; the checked-in mainnet one-leg unit ceiling is $0.003, with $0.006000332 across five legs per call. Repeated-call and deployed-state impact remain unbounded here. See [LIQUIDATION_DUST_TRIAGE.md](LIQUIDATION_DUST_TRIAGE.md). |
| SYN-MED-02, omitted pro-rata shortfall | `unseized_usd` is increased only for a partial leg with `asset_decimals < 3`. A focused tag public test pays ETH, seizes USDC, omits a positive sub-unit WBTC request and refunds nothing. | Confirmed public path; the omitted partial request is less than one native unit's USD value per leg under the exact bound in [LIQUIDATION_DUST_TRIAGE.md](LIQUIDATION_DUST_TRIAGE.md). |
| SYN-MED-03, planned vs paid collateral | Full close records a half-up `SeizeEntry.amount`, while Pool pays floor gross. A focused tag public test creates a fractional WBTC balance through accrual and partial withdrawal; estimate quotes one unit, liquidation transfers zero and burns the shares. | Confirmed public Transfer path; shared-index mismatch is at most one native unit per leg under the bound in [LIQUIDATION_DUST_TRIAGE.md](LIQUIDATION_DUST_TRIAGE.md). |
| SYN-MED-04, sparse TWAP | Confirmed source and public-path behavior: an official Reflector implementation can return fewer samples after skipped rounds, the tag's provider test explicitly accepts a gapped history, and a focused public borrow harness test passed. See [TWAP_TRIAGE.md](TWAP_TRIAGE.md). | The tag's tests treat `Twap(3)` as a three-period window that may contain gaps. Whether it must mean three actual observations is a governance smoothing-policy question. The configured deployed Reflector revision and a live sparse occurrence were not established. |

The supplied report's Low/Info leads are reconciled in
[LOW_POOL_TRIAGE.md](LOW_POOL_TRIAGE.md) and
[LOW_PERIPHERAL_TRIAGE.md](LOW_PERIPHERAL_TRIAGE.md). LOW-01 remains an open
rate-model reachability question; LOW-04 is a bounded DeFindex API mismatch;
LOW-05's nested Soroswap ceiling can overquote by **two** input units under
the repository pair invariant, correcting the supplied one-unit claim. The
other rows are caller-guarded, documented policy, diagnostic, or performance
issues under their stated premises. A source branch or an exact integer
example is evidence of a formula mismatch; severity requires the public
state, configuration and adversary path.
