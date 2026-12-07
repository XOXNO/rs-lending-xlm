# Native debt-unit bound for checked-in v2.1.0 mainnet listings

The protocol's numeric validators admit a 3-decimal debt asset at a very high
price. The user has clarified that such assets are **outside the intended
governance listing domain**. This note quantifies the released mainnet
configuration; it does not claim that the JSON matches every live deployment
or that a future governance operation is constrained by this file.

For a borrowable market with `d` token decimals and configured oracle ceiling
`Pmax` in WAD, the release's `one_unit_per_leg_usd` contributes
`round_half_up(Pmax / 10^d)` WAD raw. Liquidation merges duplicate hub-asset
payments before planning, and the per-account borrow-position limit is at most
five. Thus the five largest distinct borrowable unit values in one spoke give
an upper bound for that spoke, assuming the price aggregator honors its
configured ceiling and the account uses that spoke's listings.

| Mainnet spoke | Maximum five-leg unit sum, USD | Largest contributors |
| --- | ---: | --- |
| Blue Chip | 0.006000332 | xSolvBTC $0.003; SolvBTC $0.003; EURC $0.000000122; USDT0 and USDC $0.000000105 each |
| Etherfuse RWA | 0.000000432 | EURC, USDC, PYUSD, XLM |
| Spiko RWA | 0.000000432 | EURC, USDC, PYUSD, XLM |
| Centrifuge RWA | 0.000000432 | EURC, USDC, PYUSD, XLM |
| Stables & FX | 0.000000437 | EURC, USDT0, USDC, PYUSD |
| AMM Collateral | 0.000000432 | EURC, USDC, PYUSD, XLM |
| Ondo RWA | 0.000000432 | EURC, USDC, PYUSD, XLM |
| Commodities | 0.000000432 | EURC, USDC, PYUSD, XLM |
| Aquarius Ecosystem | 0.000000432 | EURC, USDC, PYUSD, XLM |
| Ethena Looping | 0.000000102 | USDe |
| Ethena Ecosystem | 0.000000522 | USDT0_ETHENA, USDT0, USDC_ETHENA, USDC, USDe |

The maximum is exactly `6,000,332,000,000,000` WAD raw = **$0.006000332**.
It is below the proposed `$0.01` cap, so that cap does not change `seize_all`
for the checked-in listings at their oracle ceilings. The extreme public-path
F-01 reproduction is still a valid counterexample to the unrestricted
formula, but it does not describe the agreed governance domain. For current
listings, the quote gap from the one-unit rule is bounded by the table; any
gross collateral excess also includes the configured liquidation bonus and
fixed-point rounding.

Sources: release [`configs/mainnet/markets.json`](../../configs/mainnet/markets.json)
and [`configs/mainnet/spokes.json`](../../configs/mainnet/spokes.json),
[`one_unit_per_leg_usd`](../../contracts/controller/src/positions/liquidation/math.rs),
[`aggregate_positive_payments`](../../contracts/controller/src/payments.rs),
[`POSITION_LIMIT_MAX`](../../common/src/constants/shared.rs), and oracle
sanity-bound validation in [`common/src/validation.rs`](../../common/src/validation.rs).
The computation used exact integer WAD arithmetic and selected the five
largest unit values for each spoke; it did not use floating-point values to
decide the bound.
