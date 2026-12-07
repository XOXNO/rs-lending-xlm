# Core math and rates matrix: v1.1.0 → v2.1.0

Source of truth for this matrix is the clean, immutable v2.1.0 tree at
72879c0935502441d0ce2f9bcce4468c85d8b3b5, compared with v1.1.0
at a2486b25. The main checkout contains later, uncommitted changes and is
not evidence for the release tag. This inventories every production function
in the changed common/src/math and common/src/rates modules, including
unchanged functions on which the changed paths depend. Test-only exports in
math::reference are aliases of the listed core functions.
Production market assets are admitted with at most 18 decimals; the raw
rescale API accepts arbitrary u32 decimal counts and has the behavior stated
below for them.

**Notation.** RAW means an unscaled i128 quantity, RAY = 10^27, WAD = 10^18,
BPS = 10^4. A token amount has its asset's decimal precision; a price and USD
value use WAD. N means nonnegative inputs, d>0 means a strictly positive
divisor, and fit means the rounded result fits i128. HU is nearest with ties
up for nonnegative inputs; HA is nearest with ties away from zero; F and C
are mathematical floor and ceiling. MO and DZ mean the typed MathOverflow
and DivisionByZero panics. O means None on invalid input/overflow. SAT means
clamp to i128 bounds. An unchecked from constructor does not establish N.

**Change marks.** + was added since v1.1.0; ~ changed executable behavior or
was refactored; = has the same executable behavior. A visibility-only change
is marked ~API.

**Lean key.** D = direct theorem over an extracted function, conditional on
the stated domain and any fit premise; P = only a lower-level primitive or
definitional identity is proved, with wrapper/caller composition still
required; G = no direct source
theorem found. This is arithmetic coverage, not a public endpoint proof.
Proof files: FC = RatesAeneas/Proofs/{MulDiv,FloorCeilCore,FloorCeilRescale,
FloorCeilScaling,FloorCeilResolve,Scaling,Withdrawal}.lean; RR = candidate
RatesAeneas/Proofs/RatioRounding.lean; HU =
RatesAeneas/Proofs/{HalfUp,HalfUpDivInt,HalfUpWrappers}.lean; TW =
RatesAeneas/Proofs/TypedWrappers.lean;
CV = RatesAeneas/Proofs/{Curve,CurveRates,CurveBase}.lean; IX =
RatesAeneas/Proofs/Index.lean; AC = PoolAeneas/Proofs/{Accrual,Compound,
GlobalSync,Basic}.lean; SZ = ControllerAeneas/Proofs/{SeizeBasic,SeizeBonus,
Seizure}.lean; VL = ControllerAeneas/Proofs/{Value,Totals}.lean. A proof labeled D
still needs its hypotheses connected to production state and host behavior.

## math::mod and fp_core

| Function (change) | Units and domain | Rounding and failure | Key caller | Lean |
| --- | --- | --- | --- | --- |
| RatioRounding::checked_scale (+) | RAW × RAW / RAW; any signed i128, d≠0 | F/C once; O on d=0 or quotient overflow; native and I256 products | swap-aggregator::math::scale_amount, reverse/Soroswap quotes | Tag P:FC; candidate D:RR exact signed `Option` source proof; caller/error translation remains G |
| to_i256_operands (~API) | three signed RAW i128 | exact widening | checked_scale and core mul/div | D:FC host model |
| require_nonzero_divisor (=) | RAW d | DZ at zero | panicking core divisions | P:FC/HU |
| quotient_is_negative (=) | signed RAW x,y,d≠0 | exact sign; no arithmetic overflow | quotient_is_nonnegative | D:FC |
| div_floor_i128 (~API) | signed RAW p/d, d≠0 | F; O on d=0 or MIN/−1 | checked_scale, core F | D:FC |
| div_ceil_i128 (~API) | signed RAW p/d, d≠0 | C; O on d=0 or MIN/−1 | checked_scale, core C | D:FC |
| div_floor_i256 (~API) | signed I256 p / widened nonzero d; correct nonneg hint | F; caller converts to i128 | checked_scale, core F | D:FC with sign/bound premises |
| div_ceil_i256 (~API) | signed I256 p / widened nonzero d; correct nonneg hint | C; caller converts to i128 | checked_scale, core C | D:FC with sign/bound premises |
| quotient_is_nonnegative (~API) | signed RAW x,y,d≠0 | exact nonnegative hint | checked_scale, core F/C | D:FC |
| mul_div_half_up (=) | RAW x,y≥0; d>0; fit | HU; DZ/MO | Ray/Wad/Bps arithmetic | D:HU |
| try_mul_div_half_up (=) | signed RAW x,y,d | HU when N,d>0; O otherwise or on overflow | try wrappers, valuation | D:HU |
| mul_div_floor (=) | signed RAW x,y,d≠0; fit | F; DZ/MO | Ray/Wad/Bps floor wrappers | D:FC |
| mul_add_div_rem_nonnegative (+) | RAW x,y,carry≥0; d>0; quotient fits | exact F quotient, remainder [0,d); DZ/MO | Bps::add_weighted_term in liquidation | D:SZ |
| mul_div_ceil (=) | signed RAW x,y,d≠0; fit | C; DZ/MO | Ray/Wad/Bps ceil wrappers | D:FC |
| mul_div_floor_saturating (=) | signed RAW x,y,d≠0 | F then SAT; DZ | indexes, HF, seizure caps | D:FC |
| rescale (=) | RAW a, u32 decimal counts | exact up if fit; delegates down; MO on upscale overflow | three rescale modes | D:FC/HU by branch |
| rescale_half_up (=) | RAW a, decimal counts | exact up, HA down; MO on upscale | Ray/Wad asset and scale conversions | D:HU |
| rescale_floor (=) | RAW a, decimal counts | exact up, truncate toward zero down (F only if a≥0); MO on upscale | conservative supply/value conversion | D:FC |
| rescale_ceil (=) | RAW a, decimal counts | exact up, C down; MO on upscale | debt and repayment conversion | D:FC |
| div_by_int_half_up (=) | RAW a, positive integer b | HA; DZ/MO for b≤0 | annual rate conversion, Bps average | D:HU |
| to_i128 (=) | signed I256 | exact if fit, MO otherwise | core widened panicking paths | D:FC host model |

For checked_scale, the product bound is |x·y| ≤ 2^254 for all i128 operands,
inside signed I256. The native path returns None for i128::MIN/−1; the widened
path returns None when its exact quotient does not fit. The nonnegative hint
is valid even for two negative operands or a negative divisor. The production
swap wrapper rejects negative operands and nonpositive denominators.

## math::fp typed wrappers

Each Ray/Wad/Bps method preserves its named scale unless its row states a
conversion. Unless stated otherwise, panicking operations require a
representable result and fail with MO; division by zero fails with DZ.

| Function (change) | Units and domain | Rounding and failure | Key caller | Lean |
| --- | --- | --- | --- | --- |
| checked_add_raw (=) | same-scale RAW a+b; fit | exact; MO | typed checked_add | D:AC/basic |
| checked_sub_nonneg (=) | same-scale RAW a≥b≥0 | exact; MO otherwise | typed checked_sub | D:AC/basic |
| Ray::from (=) | RAW→RAY; unchecked sign/domain | exact; no check | all rates, Pool state | P: constructor identity |
| Ray::raw (=) | RAY→RAW representation | exact; no check | Pool serialization/guards | P: projection identity |
| Ray::mul (=) | RAY×RAY/RAY; N,fit | HU | indexes, position value | D:HU |
| Ray::try_mul (+) | RAY×RAY/RAY; signed inputs | HU or O | accrue_step::market_value, entry guard | D:HU |
| Ray::div (=) | RAY×RAY/RAY; N,d>0,fit | HU | utilization, scaling | D:HU |
| Ray::try_div (+) | RAY×RAY/RAY; signed inputs | HU or O | no production call found; test/API only | D:HU |
| Ray::div_floor (=) | RAY×RAY/RAY; d≠0,fit | F | supply share mint, repay burn | D:FC |
| Ray::div_floor_saturating (+) | RAY×RAY/RAY; d≠0 | F,SAT | supply index, fee shares, value cap | D:FC/IX |
| Ray::mul_int (+) | RAY×RAW integer; fit | exact; MO | compound_interest | D:TW/AC |
| Ray::mul_ray_ratio (+) | RAY×RAY/RAY; N,d>0,fit | one HU | rate-curve slope | D:TW/CV |
| Ray::mul_ray_ratio_floor_saturating (+) | RAY×RAY/RAY; d≠0 | one F,SAT | rate-model steepness validation | P:FC |
| Ray::mul_wad_ratio_floor (+) | RAY×WAD/WAD; d≠0,fit | one F | Controller seizure scaling | D:TW/SZ |
| Ray::div_ceil (=) | RAY×RAY/RAY; d≠0,fit | C | debt mint, supply burn | D:FC |
| Ray::div_by_int (=) | RAY/integer; b>0 | HA | per-ms borrow rate, compound terms | D:HU |
| Ray::mul_floor (=) | RAY×RAY/RAY; d=RAY,fit | F | supply/debt conservative value | D:FC |
| Ray::mul_ceil (=) | RAY×RAY/RAY; d=RAY,fit | C | ceiling debt value | D:FC |
| Ray::mul_ratio_ceil (=) | RAY×RAW/RAW; d≠0,fit | one C | Pool allocation/buffer | P:FC |
| Ray::to_wad (=) | RAY→WAD; N | HA down 9 decimals | position_value | P:HU; used by D:VL |
| Ray::to_wad_floor (=) | RAY→WAD; N | F down 9 decimals | position_value_floor | P:FC; used by D:VL |
| Ray::to_wad_ceil (=) | RAY→WAD; N | C down 9 decimals | position_value_ceil | P:FC; used by D:VL |
| Ray::to_asset (=) | RAY→token decimals ≤27; N | HA down / exact up; MO on up | display/current supply | D:HU |
| Ray::to_asset_floor (=) | RAY→token decimals ≤27; N | F down / exact up | withdraw/net-settle | D:FC |
| Ray::to_asset_ceil (=) | RAY→token decimals ≤27; N | C down / exact up | repay/debt claim | D:FC |
| Ray::from_fraction (=) | RAW/RAW→RAY; N,d>0,fit | HU | no production call found; test/API only | P:HU |
| Ray::from_asset (=) | token decimals ≤27→RAY; N,fit | exact up / HA down | all share scaling | D:FC/AC by domain |
| Ray::checked_sub (=) | RAY same-scale; a≥b≥0 | exact; MO otherwise | Pool totals/positions | D:AC/Basic |
| Ray::checked_add (=) | RAY same-scale; fit | exact; MO on overflow | Pool totals/indexes | D:AC/Basic |
| Wad::from (=) | RAW→WAD; unchecked sign/domain | exact; no check | risk/oracle/liquidation | P: constructor identity |
| Wad::raw (=) | WAD→RAW representation | exact; no check | risk serialization/guards | P: projection identity |
| Wad::mul (=) | WAD×WAD/WAD; N,fit | HU | prices, collateral value | D:SZ |
| Wad::try_mul (=) | WAD×WAD/WAD; signed inputs | HU or O | oracle/price guards | P:HU |
| Wad::div (=) | WAD×WAD/WAD; N,d>0,fit | HU | HF/quote calculation | D:SZ |
| Wad::div_floor (=) | WAD×WAD/WAD; d≠0,fit | F | HF/quote calculation | D:SZ |
| Wad::div_ceil (+) | WAD×WAD/WAD; d≠0,fit | C | liquidation quote | D:TW |
| Wad::div_floor_saturating (=) | WAD×WAD/WAD; d≠0 | F,SAT | health factor, post-liquidation HF | D:Controller totals/curve |
| Wad::mul_floor (=) | WAD×WAD/WAD; d=WAD,fit | F | collateral risk weighting | D:VL/totals |
| Wad::mul_floor_saturating (+) | WAD×WAD/WAD; d=WAD | F,SAT | Curve LP price guard | D:TW |
| Wad::mul_ratio_floor (+) | WAD×RAW/RAW; d≠0,fit | one F | liquidation plan amounts | D:TW |
| Wad::div_by_int_floor (+) | WAD/integer; d≠0,fit | F | liquidation unit adjustment | P:FC |
| Wad::apply_ratio_to_amount_floor (+) | token RAW×WAD/WAD; d≠0,fit | one F | Controller seizure amount/fee | D:TW/SZ |
| Wad::try_value_of_token (+) | token RAW×price WAD / 10^dec; N, dec≤38 | HU or O | oracle LP and Aquarius shares | D:TW |
| Wad::try_from_token_upscale (+) | token RAW→WAD; N, dec≤18,fit | exact or O | oracle observation normalization | D:TW |
| Wad::mul_ceil (=) | WAD×WAD/WAD; d=WAD,fit | C | debt valuation/liquidation quote | P:FC; used by D:VL |
| Wad::from_token (=) | token decimals→WAD; N,fit | exact up / HA down | price conversion | P:HU |
| Wad::to_token (=) | WAD→token decimals; N,fit | HA down / exact up | no production call found; test/API only | P:HU |
| Wad::to_token_floor (=) | WAD→token decimals; N,fit | F down / exact up | conservative payout | P:FC |
| Wad::to_ray (=) | WAD→RAY; N,fit | exact up 9 decimals | liquidation budget | P:FC |
| Wad::to_ray_saturating (+) | WAD→RAY; N | exact up then SAT | liquidation seizure cap | D:SZ |
| Wad::checked_add (=) | WAD same-scale; fit | exact; MO on overflow | risk totals/liquidation | D:SZ |
| Wad::checked_sub (=) | WAD same-scale; a≥b≥0 | exact; MO otherwise | liquidation budget | D:SZ |
| Bps::from (=) | RAW→BPS; unchecked sign/domain | exact; no check | risk params/fees | P: constructor identity |
| Bps::raw (=) | BPS→RAW representation | exact; no check | validation/serialization | P: projection identity |
| Bps::div (+) | BPS×BPS/BPS; N,d>0,fit | HU | oracle tolerance validation | D:TW |
| Bps::div_floor (+) | BPS×BPS/BPS; d≠0,fit | F | no production call found; test/API only | P:FC |
| Bps::mul (+) | BPS×BPS/BPS; N,fit | HU | liquidation bonus curve | P:HU |
| Bps::mul_wad (+) | BPS×WAD/WAD; N,fit | HU | liquidation bonus increment | P:HU |
| Bps::from_fraction_floor (+) | WAD/WAD→BPS; d≠0,fit | F | price sanity/validation | D:TW |
| Bps::from_fraction_ceil (+) | WAD/WAD→BPS; d≠0,fit | C | price sanity/validation | D:TW |
| Bps::try_from_fraction (+) | WAD/WAD→BPS; N,d>0 | HU or O | oracle tolerance calculation | D:TW |
| Bps::from_weighted_sum (+) | BPS·WAD / WAD; weight>0 | HA; DZ/MO | no production call found; test/API only | D:TW |
| Bps::add_weighted_term (+) | BPS, WAD term and carry; N,d>0,fit | F with carried remainder | liquidation weighted bonus | D:SZ |
| Bps::round_weighted_remainder (+) | BPS plus WAD remainder; 0≤rem<div | HU final unit; MO outside domain | liquidation weighted bonus | D:SZ |
| Bps::to_wad (=) | BPS→WAD | exact ×10^14 for N | risk weighting | P:HU |
| Bps::apply_to (=) | token RAW×BPS/BPS; N,0≤rate≤BPS | HU; MO otherwise | fees and reward split | D:HU |
| Bps::apply_to_ceil (+) | token RAW×BPS/BPS; d=BPS,fit | C | pool liquidation buffer/fee | D:TW |
| Bps::apply_to_ray_ceil (+) | RAY×BPS/BPS; d=BPS,fit | C | liquidation fee share | D:TW |
| Bps::flash_loan_fee_on (=) | token RAW; amount>0, 0≤fee≤BPS | HU, minimum 1 if positive rate | Pool flash fee | D:HU |
| Bps::apply_to_wad (=) | WAD×BPS/BPS; N,fit | HU (BPS→WAD exact) | collateral/risk views | P:HU |
| Bps::apply_to_wad_floor (=) | WAD×BPS/BPS; N,fit | F | LTV and liquidation threshold | D:Controller totals |
| Bps::apply_to_ray (=) | RAY×BPS/BPS; N,fit | HU | supplier reserve fee | D:HU |
| Bps::checked_add (=) | BPS same-scale; fit | exact; MO on overflow | liquidation weighted bonus | P:checked arithmetic; used by D:SZ |
| Bps::checked_sub (=) | BPS same-scale; a≥b≥0 | exact; MO otherwise | liquidation bonus curve | P:checked arithmetic |

## rates

The rate and index rows use RAY share values and indexes; USD-valuing rows
cross to WAD. Success of a conditional proof does not establish the
production admission or persistence premise.

| Function (change) | Units and domain | Rounding and failure | Key caller | Lean |
| --- | --- | --- | --- | --- |
| compound_interest (~) | per-ms RAY rate × u64 ms→RAY factor; production N, chunk≤one year | eight-term Taylor, HU powers and HA integer terms; MO on exponent/sum overflow | accrue_step | D:AC for bounded non-abort; no tight exp-error lemma |
| calculate_annual_borrow_rate (~) | utilization RAY, validated RAY curve→annual RAY | one HU per segment, clamp util to RAY and rate to max; MO outside domain | calculate_borrow_rate, Pool rate view | D:CV value/monotonicity |
| slope_contribution (+) | slope RAY×excess RAY/range RAY; 0≤excess≤range, range>0 | one HU; MO outside domain | annual rate curve | D:CV |
| calculate_borrow_rate (=) | annual RAY / 31,556,926,000→per-ms RAY | HA; validated max≤2 RAY | accrue_step | D:CV |
| calculate_deposit_rate (=) | borrow rate RAY×util RAY×(1−reserve BPS)→same-time-unit RAY | two HU; zero for util=0/invalid reserve | Pool deposit-rate view | D:CV with util≤RAY |
| utilization (~) | debt/supply RAY→ratio RAY; N | HU if debt<supply; 0 if supply=0, cap at RAY; MO for negative nonzero-supply state | accrue_step, Pool views | D:CV with N |
| update_borrow_index (=) | index RAY×factor RAY→RAY | HU, cap 10^36; MO if multiplication overflows before cap | accrue_step | D:IX under factor bound |
| update_supply_index (~) | supplied shares RAY, old index RAY, rewards RAY→index RAY | HU value, floor new index, cap 10^36; MO on intermediate total overflow | accrue_step | D:IX/AC with fit premises |
| supply_index_reward_shortfall (=) | supplied shares/indexes/reward RAY→RAY | HU value difference; MO if distributed>reward or index decreases | accrue_step | D:IX partial; D:AC under step premises |
| calculate_supplier_rewards (=) | borrowed shares/indexes RAY, reserve BPS→(supplier,fee) RAY | HU total debts and fee; MO if new<old/overflow | accrue_step | D:IX with nonnegative/cap premises |
| protocol_fee_shares (~) | fee RAY / supply index RAY→shares RAY | F,SAT and headroom cap; DZ on zero index | accrue_step, Pool interest | D:FC/AC |
| scaled_to_original (=) | shares RAY×index RAY→value RAY | HU; MO | all unscale, Controller valuation | P:HU via Ray::mul |
| calculate_scaled_cap (~) | token cap→RAY / index RAY→shares RAY | exact upscale, F,SAT; DZ/MO for invalid scale/index | Controller spoke cap | D:FC with domain |
| calculate_scaled_supply (=) | token amount→RAY / supply index→shares RAY | exact upscale, F; DZ/MO | Pool supply | D:FC/Pool Scaling |
| calculate_scaled_supply_ceil (=) | token amount→RAY / supply index→shares RAY | exact upscale, C; DZ/MO | Pool withdrawal/net settlement | D:FC |
| calculate_scaled_borrow (=) | token amount→RAY / borrow index→debt shares RAY | exact upscale, C; DZ/MO | Pool borrow/strategy | D:FC |
| calculate_scaled_borrow_floor (=) | token amount→RAY / borrow index→debt shares RAY | exact upscale, F; DZ/MO | Pool repay/net settlement | D:FC |
| unscale_supply (=) | shares RAY×index→token amount | HU twice; MO | withdrawal full-close comparator | P:HU; used by D:FC/Withdrawal |
| unscale_supply_floor (=) | shares RAY×index→token amount | F twice; MO | withdrawal payout, utilization guard | D:FC/Withdrawal |
| unscale_borrow (=) | debt shares RAY×index→token amount | HU twice; MO | debt views | P:HU composition |
| unscale_borrow_ceil (=) | debt shares RAY×index→token amount | C twice; MO | repay full-close, Pool backing | D:FC |
| resolve_withdrawal (=) | request token, shares/index RAY→(burn shares, paid token) | full: floor payout at HU comparator; partial: C burn | Pool withdrawal/liquidation | D:FC/Withdrawal under admission |
| resolve_net_settle (=) | request token, supply/debt shares/indexes→two burns, token overlap | min of floor supply/ceil debt; C supply burn, F debt burn | Pool same-market net settlement | D:FC/Pool Legs |
| resolve_repay (=) | paid token, debt shares/index→(burn shares, refund token) | full at ceil debt; partial F burn | Pool repay/liquidation | D:FC/Pool Repay |
| accrue_step (~) | market shares/indexes RAY, u64 time→indexes/revenue shares | caps debt growth by value room; directed reward split; MO on invalid negatives | Pool global_sync, simulation | D:AC under valid market/indices/chunk |
| market_value (+) | shares×index RAY→value RAY | HU or O on overflow; MO on negative | accrue_step | D:AC |
| value_room (+) | debt/supply value RAY→remaining headroom RAY | max then checked subtraction; zero at cap | accrue_step | D:AC |
| cap_borrow_index (+) | shares/index/room RAY→index RAY | F allowed growth, SAT quotient; never lower than old in admitted domain | accrue_step | D:AC |
| simulate_update_indexes (=) | timestamp and PoolSyncData→MarketIndex RAY | chunked accrued steps; saturating elapsed time | Pool/controller index view | G: not extracted; shared step is D:AC |
| simulate_update_indexes_dispatch (=) | same as above; feature-dependent | direct body or Certora summary | simulate_update_indexes | G: not extracted; summary correspondence needs check |
| simulate_update_indexes_body (=) | same as above; supplied includes revenue shares each chunk | chunk≤one year, exact repeated step and checked share addition | simulator; compare Pool global_sync | G: not extracted; shared step is D:AC |
| position_value (=) | shares/index RAY and price WAD→USD WAD | HU at multiply, rescale, price | Controller display/risk totals | D:VL with fit/price premises |
| position_value_floor (=) | shares/index RAY and price WAD→USD WAD | F at each step | Controller LTV/weighted collateral | D:VL with fit/price premises |
| position_value_ceil (=) | shares/index RAY and price WAD→USD WAD | C at each step | Controller debt risk total | D:VL with fit/price premises |

## Cross-cutting proof and release checks

1. The immutable v2.1.0 ratio helper has no direct extracted theorem. The
   remediation candidate now extracts the verbatim helper and proves exact
   signed floor/ceil `Option` results for every i128 input in
   `RatesAeneas.Proofs.RatioRounding` (RR), including native and I256 paths.
   This remains conditional on the Soroban host model; swap-aggregator caller
   validation and error translation are outside that direct proof.
2. The 8× market-entry headroom comment is true for the validated maximum
   annual rate and one-year chunk: the maximal rounded exponent is
   1,999,999,999,999,999,999,422,488,000 raw RAY and the exact code
   recurrence yields 7.387301587301587297324713016 RAY. Release AC proves
   a broader factor bound of 21 RAY under x≤3 RAY. Candidate AC proves the
   tighter bound and composes an entry-admitted one-year rounded debt value;
   the dynamic value cap has a separate theorem.
3. The Taylor approximation at that maximum is about 0.0237447% below the
   exponential factor. This is documented economic behavior, not an
   arithmetic counterexample. A protocol tolerance should be explicit.
4. No table entry by itself proves an external token receipt, authorization,
   rollback, storage write, oracle price admission or public endpoint
   invariant. Those must be matched to the separate flow and correspondence
   lanes before declaring the release solid.
