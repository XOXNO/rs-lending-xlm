use common::constants::MIN_BORROWABLE_ASSET_DECIMALS;
use common::errors::{CollateralError, GenericError};
use common::math::fp::{Bps, Ray, Wad};
use common::rates::{
    position_value_floor, resolve_withdrawal, unscale_borrow_ceil, unscale_supply_floor,
};
use common::types::{
    Account, AccountPositionRaw, DebtPosition, HubAssetKey, HubPayment, LiquidationResult,
    PaymentTuple, RepayEntry, SeizeEntry,
};
use soroban_sdk::{assert_with_error, panic_with_error, Env, Map, Vec};

use super::curve::{
    estimate_liquidation_amount, max_bonus_for_threshold, BonusBounds, LiquidationCurve,
    LiquidationSnapshot,
};
use crate::constants::MAX_LIQUIDATION_QUOTE_SHORTFALL_WAD;
use crate::context::Context;
use crate::payments;
use crate::risk;
use crate::storage::iter_typed_positions;
use common::validation::expect_invariant;

pub(crate) struct NormalizedRepaymentPlan {
    pub repaid: Vec<RepayEntry>,
    pub refunds: Vec<PaymentTuple>,
    pub repay_usd: Wad,
    pub bonus: Bps,
    /// The quote covers the account's whole debt.
    pub full_close: bool,
    /// The kept repayment covers the account's whole debt.
    pub repays_all_debt: bool,
    /// The account is insolvent and the kept repayment reaches the collateral-backed
    /// quote within the capped native-unit rounding allowance.
    pub seize_all: bool,
}

impl NormalizedRepaymentPlan {
    /// Requires recorded repayment values to sum to `repay_usd`.
    fn validate(&self, env: &Env) {
        if sum_repaid_usd(env, &self.repaid) != self.repay_usd {
            panic_with_error!(env, GenericError::InternalError);
        }
    }
}

pub(crate) struct LiquidationPlan {
    pub repayment: NormalizedRepaymentPlan,
    pub seized: Vec<SeizeEntry>,
}

impl LiquidationPlan {
    /// Validates repayment totals and both seizure representations: positive
    /// amounts, fees bounded by gross seizure, bonus shares bounded by seized
    /// shares, and fee rates below 100%. Credit splits are checked at each use.
    pub(crate) fn validate(&self, env: &Env) {
        self.repayment.validate(env);

        for entry in self.seized.iter() {
            if entry.amount <= 0 || entry.protocol_fee < 0 || entry.protocol_fee > entry.amount {
                panic_with_error!(env, GenericError::InternalError);
            }
            let scaled_amount = Ray::from(entry.scaled_amount);
            let bonus_scaled = Ray::from(entry.bonus_scaled);
            if scaled_amount <= Ray::ZERO
                || bonus_scaled < Ray::ZERO
                || bonus_scaled > scaled_amount
                || Bps::from(entry.liquidation_fees) >= Bps::ONE
            {
                panic_with_error!(env, GenericError::InternalError);
            }
        }
    }

    pub(crate) fn into_result(self) -> LiquidationResult {
        LiquidationResult {
            seized: self.seized,
            repaid: self.repayment.repaid,
            refunds: self.repayment.refunds,
            max_debt_usd: self.repayment.repay_usd.raw(),
            bonus_bps: self.repayment.bonus.raw(),
        }
    }
}
/// Returns `weighted_collateral / total_collateral` and the account's bonus
/// bounds. The proportion is zero without collateral.
pub(crate) fn calculate_seizure_proportions(
    env: &Env,
    account: &Account,
    total_collateral: Wad,
    weighted_collateral: Wad,
    cache: &mut Context,
) -> (Wad, BonusBounds) {
    let proportion_seized = if total_collateral > Wad::ZERO {
        weighted_collateral.div(env, total_collateral)
    } else {
        Wad::ZERO
    };

    let bounds = get_account_bonus_params(
        env,
        cache,
        &account.supply_positions,
        total_collateral,
        proportion_seized,
    );

    (proportion_seized, bounds)
}

/// Merges positive payments and caps each at its ceiling-rounded debt balance. A leg paid at that
/// cap is credited the floor value of the debt it clears, not the rounded-up token amount. Requires
/// an existing debt position. Returns planned WAD USD repayments and records unused inputs in
/// `refunds`. The planning step moves no tokens.
pub(crate) fn calculate_repayment_amounts(
    env: &Env,
    raw_payments: &Vec<HubPayment>,
    account: &Account,
    refunds: &mut Vec<PaymentTuple>,
    cache: &mut Context,
) -> (Wad, Vec<RepayEntry>) {
    let mut total_repaid_usd = Wad::ZERO;
    let mut repaid_tokens: Vec<RepayEntry> = Vec::new(env);

    let merged = payments::aggregate_positive_payments(env, raw_payments);

    for (hub_asset, amount) in merged {
        let feed = cache.cached_price(&hub_asset.asset);
        let market_index = cache.cached_market_index(&hub_asset);

        let position: DebtPosition = (&account
            .borrow_positions
            .get(hub_asset.clone())
            .unwrap_or_else(|| panic_with_error!(env, CollateralError::DebtPositionNotFound)))
            .into();

        let actual_debt = unscale_borrow_ceil(
            env,
            position.scaled_amount,
            market_index.borrow_index,
            feed.asset_decimals,
        );

        let mut payment_amount = amount;
        if payment_amount > actual_debt {
            let excess = payment_amount - actual_debt;
            refunds.push_back(PaymentTuple {
                asset: hub_asset.asset.clone(),
                amount: excess,
            });
            payment_amount = actual_debt;
        }

        let payment_usd = if payment_amount == actual_debt {
            position_value_floor(
                env,
                position.scaled_amount,
                market_index.borrow_index,
                feed.price,
            )
        } else {
            feed.usd_value_wad(env, payment_amount)
        };

        total_repaid_usd = total_repaid_usd.checked_add(env, payment_usd);
        repaid_tokens.push_back(RepayEntry {
            hub_asset,
            amount: payment_amount,
            usd_wad: payment_usd.raw(),
            feed: (&feed).into(),
            market_index: (&market_index).into(),
        });
    }

    (total_repaid_usd, repaid_tokens)
}

/// Trims planned repayments above the ideal WAD USD amount and records unused inputs. A payment
/// below the ideal is accepted as offered. A full-close plan is not trimmed. Each leg stays at its
/// own ceiling-rounded debt cap, and the plan credits that cap at the floor value of the debt it
/// clears. On an insolvent account the trim rounds kept amounts down, so `repay_usd` never exceeds
/// the collateral-backed quote. On a solvent partial plan whose only collateral leg is below
/// `MIN_BORROWABLE_ASSET_DECIMALS`, the ideal rises in one of two cases. It rises to one whole unit
/// when the curve quote seizes less than one unit. It rises to the whole debt when one unit would
/// repay it.
pub(crate) fn normalize_repayment_plan(
    env: &Env,
    account: &Account,
    raw_payments: &Vec<HubPayment>,
    snap: &LiquidationSnapshot,
    bonus_bounds: BonusBounds,
    curve: &LiquidationCurve,
    cache: &mut Context,
) -> NormalizedRepaymentPlan {
    let mut refunds = Vec::new(env);
    let (total_debt_payment_usd, repaid_tokens) =
        calculate_repayment_amounts(env, raw_payments, account, &mut refunds, cache);

    let (curve_repayment_usd, bonus) = estimate_liquidation_amount(env, snap, bonus_bounds, curve);
    let insolvent = snap.total_collateral < snap.total_debt;
    let ideal_repayment_usd = if insolvent || curve_repayment_usd >= snap.total_debt {
        curve_repayment_usd
    } else {
        whole_unit_repayment(env, account, snap, curve_repayment_usd, bonus, cache)
    };
    let full_close = ideal_repayment_usd >= snap.total_debt;

    let mut final_repayment_tokens = repaid_tokens;
    if !full_close && total_debt_payment_usd > ideal_repayment_usd {
        let excess_usd = total_debt_payment_usd.checked_sub(env, ideal_repayment_usd);
        process_excess_payment(
            env,
            &mut final_repayment_tokens,
            &mut refunds,
            excess_usd,
            insolvent,
        );
    }

    // Sum the final entries before moving them. Plan validation checks equality.
    let repay_usd = sum_repaid_usd(env, &final_repayment_tokens);
    // A native unit can have substantial USD value for a low-decimal, high-price debt asset.
    // Bound the quote shortfall independently of the unit's value before awarding all collateral.
    let seize_all = insolvent
        && repay_usd > Wad::ZERO
        && {
            let rounding_allowance = one_unit_per_leg_usd(env, &final_repayment_tokens)
                .min(Wad::from(MAX_LIQUIDATION_QUOTE_SHORTFALL_WAD));
            repay_usd.checked_add(env, rounding_allowance) >= ideal_repayment_usd
        };
    let repays_all_debt =
        full_close && repays_every_debt_leg(env, account, &final_repayment_tokens, cache);
    NormalizedRepaymentPlan {
        repay_usd,
        repaid: final_repayment_tokens,
        refunds,
        bonus,
        full_close,
        repays_all_debt,
        seize_all,
    }
}

/// Raises a solvent partial quote to one whole unit when the account's only supply leg is below
/// `MIN_BORROWABLE_ASSET_DECIMALS` and the quoted seizure is below one unit. The raised repayment
/// backs one unit plus one millionth at `unit / (1 + bonus)`. The seizure refunds the fraction it
/// cannot take. Returns the whole debt when one unit at `unit / (1 + bonus)` covers the debt with
/// one native unit per debt leg to spare. The plan then closes in full, and the leg rounds up to
/// one unit. Keeps the quote when the leg holds no whole unit, and when only the margin separates
/// one unit from the whole debt.
fn whole_unit_repayment(
    env: &Env,
    account: &Account,
    snap: &LiquidationSnapshot,
    quote_usd: Wad,
    bonus: Bps,
    cache: &mut Context,
) -> Wad {
    if account.supply_positions.len() != 1 {
        return quote_usd;
    }
    let Some((hub_asset, position)) = iter_typed_positions(&account.supply_positions).next() else {
        return quote_usd;
    };
    let feed = cache.cached_price(&hub_asset.asset);
    if feed.asset_decimals >= MIN_BORROWABLE_ASSET_DECIMALS {
        return quote_usd;
    }
    let supply_index = cache.cached_market_index(&hub_asset).supply_index;
    let held_units = position
        .scaled_amount
        .mul(env, supply_index)
        .to_asset_floor(env, feed.asset_decimals);
    if held_units < 1 {
        return quote_usd;
    }

    let one_plus_bonus = Wad::ONE.checked_add(env, bonus.to_wad(env));
    let unit_usd = Wad::from_token(env, 1, feed.asset_decimals).mul(env, feed.price);
    let margin = unit_usd.div_by_int_floor(env, 1_000_000).max(Wad::from(1));
    let unit_with_margin = unit_usd.checked_add(env, margin);
    if quote_usd.mul(env, one_plus_bonus) >= unit_with_margin {
        return quote_usd;
    }
    let unit_at_bonus = unit_usd.div_floor(env, one_plus_bonus);
    let full_close_ceiling = snap
        .total_debt
        .checked_add(env, one_unit_per_debt_leg_usd(env, account, cache));
    if unit_at_bonus >= full_close_ceiling {
        return snap.total_debt;
    }
    let unit_repayment = unit_with_margin.div_ceil(env, one_plus_bonus);
    if unit_repayment >= snap.total_debt {
        return quote_usd;
    }
    unit_repayment
}

/// Returns whether every debt position has a repayment at its ceiling-rounded balance.
fn repays_every_debt_leg(
    env: &Env,
    account: &Account,
    repaid: &Vec<RepayEntry>,
    cache: &mut Context,
) -> bool {
    if repaid.len() != account.borrow_positions.len() {
        return false;
    }
    for entry in repaid.iter() {
        let Some(raw) = account.borrow_positions.get(entry.hub_asset.clone()) else {
            return false;
        };
        let position: DebtPosition = (&raw).into();
        let borrow_index = cache.cached_market_index(&entry.hub_asset).borrow_index;
        let balance = unscale_borrow_ceil(
            env,
            position.scaled_amount,
            borrow_index,
            entry.feed.asset_decimals,
        );
        if entry.amount < balance {
            return false;
        }
    }
    true
}

/// Sums the WAD USD value of one native unit of each debt position.
fn one_unit_per_debt_leg_usd(env: &Env, account: &Account, cache: &mut Context) -> Wad {
    let mut total = Wad::ZERO;
    for hub_asset in account.borrow_positions.keys() {
        let feed = cache.cached_price(&hub_asset.asset);
        let unit = Wad::from_token(env, 1, feed.asset_decimals).mul(env, feed.price);
        total = total.checked_add(env, unit);
    }
    total
}

/// Sums the WAD USD value of one native unit of each repayment leg.
fn one_unit_per_leg_usd(env: &Env, repaid_tokens: &Vec<RepayEntry>) -> Wad {
    let mut total = Wad::ZERO;
    for entry in repaid_tokens.iter() {
        let unit = Wad::from_token(env, 1, entry.feed.asset_decimals)
            .mul(env, Wad::from(entry.feed.price_wad));
        total = total.checked_add(env, unit);
    }
    total
}

/// Sums recorded repayment values in WAD USD.
pub(crate) fn sum_repaid_usd(env: &Env, repaid_tokens: &Vec<RepayEntry>) -> Wad {
    let mut total = Wad::ZERO;
    for entry in repaid_tokens.iter() {
        total = total.checked_add(env, Wad::from(entry.usd_wad));
    }
    total
}

/// Allocates repayment plus bonus pro-rata by collateral USD value, capped at each held balance.
/// Principal comes from the uncapped seizure. Fees apply only to bonus remaining after the cap.
///
/// Transfer amounts round down for partial closes and half-up for full closes.
/// Positive fees floor to asset units with a one-unit minimum, capped by the
/// whole units the pool pays above the repayment share. Credit mode retains a
/// separate exact share representation.
///
/// A partial leg below `MIN_BORROWABLE_ASSET_DECIMALS` seizes whole units only. The seizure rounds
/// up to the next whole unit, capped at the held balance, when the plan repays all debt. Otherwise
/// it rounds down. Returns the seizures and the repayment USD that the dropped fractions no longer
/// back, floored so the kept repayment rounds toward the protocol.
pub(crate) fn calculate_seized_collateral(
    env: &Env,
    account: &Account,
    total_collateral: Wad,
    repayment: &NormalizedRepaymentPlan,
    cache: &mut Context,
) -> (Vec<SeizeEntry>, Wad) {
    let mut seized: Vec<SeizeEntry> = Vec::new(env);
    if total_collateral <= Wad::ZERO {
        return (seized, Wad::ZERO);
    }

    let one_plus_bonus = Wad::ONE.checked_add(env, repayment.bonus.to_wad(env));

    let total_seizure_usd = repayment.repay_usd.mul(env, one_plus_bonus);
    let mut unseized_usd = Wad::ZERO;

    // Units. `*_ray` is RAY asset value (shares * index). `*_scaled` is RAY shares. `*_amount`,
    // `pool_gross`, `realised_excess`, `fee_asset`, and `protocol_fee` are token units at the
    // feed's decimals.
    for (hub_asset, position) in iter_typed_positions(&account.supply_positions) {
        let feed = cache.cached_price(&hub_asset.asset);
        let market_index = cache.cached_market_index(&hub_asset);

        let actual_ray = position.scaled_amount.mul(env, market_index.supply_index);
        let asset_value = risk::position_value(
            env,
            position.scaled_amount,
            market_index.supply_index,
            feed.price,
        );

        let share = asset_value.div(env, total_collateral);
        let seizure_for_asset_usd = total_seizure_usd.mul(env, share);

        let mut seizure_amount_wad = seizure_for_asset_usd.div(env, feed.price);
        // Exact WAD-to-RAY upscale. A dust price can push it past i128. The saturated request then
        // caps at the held balance.
        let mut seizure_ray = seizure_amount_wad.to_ray_saturating(env);

        if !repayment.seize_all
            && feed.asset_decimals < MIN_BORROWABLE_ASSET_DECIMALS
            && seizure_ray < actual_ray
        {
            if repayment.repays_all_debt {
                let whole = seizure_ray.to_asset_ceil(env, feed.asset_decimals);
                seizure_ray = Ray::from_asset(env, whole, feed.asset_decimals).min(actual_ray);
                seizure_amount_wad = seizure_ray.to_wad(env);
            } else {
                let whole = seizure_ray.to_asset_floor(env, feed.asset_decimals);
                seizure_ray = Ray::from_asset(env, whole, feed.asset_decimals);
                seizure_amount_wad = seizure_ray.to_wad(env);
                let whole_usd = seizure_amount_wad.mul(env, feed.price);
                if seizure_for_asset_usd > whole_usd {
                    unseized_usd = unseized_usd
                        .checked_add(env, seizure_for_asset_usd.checked_sub(env, whole_usd));
                }
            }
        }

        if seizure_ray <= Ray::ZERO {
            continue;
        }

        let capped_ray = if repayment.seize_all {
            actual_ray
        } else {
            seizure_ray.min(actual_ray)
        };
        if capped_ray <= Ray::ZERO {
            continue;
        }
        // Share and token conversions must agree on whether the close is full.
        let is_full_close = capped_ray == actual_ray;

        // Derive principal before the cap. Dividing the capped seizure would invent a fee-bearing
        // bonus where collateral no longer covers repayment.
        let base_ray = seizure_amount_wad
            .div_floor(env, one_plus_bonus)
            .to_ray_saturating(env);
        // A cap below principal leaves no bonus. Avoid negative subtraction.
        let bonus_ray = if capped_ray > base_ray {
            capped_ray.checked_sub(env, base_ray)
        } else {
            Ray::ZERO
        };
        let protocol_fee_ray = position.liquidation_fees.apply_to_ray(env, bonus_ray);

        // Full credit closes take exact held shares. An asset-unit round trip could strand or
        // invent shares. Partial share conversions round down.
        let seized_scaled = if is_full_close {
            position.scaled_amount
        } else {
            capped_ray.div_floor(env, market_index.supply_index)
        };
        // Independent conversions must still preserve `bonus <= seized`.
        let bonus_scaled = bonus_ray
            .div_floor(env, market_index.supply_index)
            .min(seized_scaled);
        if seized_scaled <= Ray::ZERO {
            continue;
        }

        let capped_amount = if is_full_close {
            capped_ray.to_asset(env, feed.asset_decimals)
        } else {
            capped_ray.to_asset_floor(env, feed.asset_decimals)
        };
        if capped_amount <= 0 {
            continue;
        }

        let (_, pool_gross) = resolve_withdrawal(
            env,
            capped_amount,
            position.scaled_amount,
            market_index.supply_index,
            feed.asset_decimals,
        );
        let fee_asset = protocol_fee_ray.to_asset_floor(env, feed.asset_decimals);
        let bumped_fee = if protocol_fee_ray > Ray::ZERO && fee_asset == 0 {
            1
        } else {
            fee_asset
        };
        let paid_ray = Ray::from_asset(env, pool_gross, feed.asset_decimals);
        let realised_excess = if paid_ray > base_ray {
            paid_ray
                .checked_sub(env, base_ray)
                .to_asset_floor(env, feed.asset_decimals)
        } else {
            0
        };
        let protocol_fee = bumped_fee.min(realised_excess);

        seized.push_back(SeizeEntry {
            hub_asset,
            amount: capped_amount,
            protocol_fee,
            scaled_amount: seized_scaled.raw(),
            bonus_scaled: bonus_scaled.raw(),
            liquidation_fees: position.liquidation_fees.raw() as u32,
            feed: (&feed).into(),
            market_index: (&market_index).into(),
        });
    }

    (seized, unseized_usd.div_floor(env, one_plus_bonus))
}

/// Trims `excess_usd` of repayment that no seizure backs. Refunds the trimmed amount and rounds the
/// kept amounts up. The trimmed plan no longer closes the debt.
pub(crate) fn release_unbacked_repayment(
    env: &Env,
    repayment: &mut NormalizedRepaymentPlan,
    excess_usd: Wad,
) {
    if excess_usd <= Wad::ZERO {
        return;
    }
    process_excess_payment(
        env,
        &mut repayment.repaid,
        &mut repayment.refunds,
        excess_usd,
        false,
    );
    repayment.repay_usd = sum_repaid_usd(env, &repayment.repaid);
    repayment.full_close = false;
    repayment.repays_all_debt = false;
}

/// Releases every planned token when there is no seizure, including legs
/// whose recorded USD value rounded to zero.
pub(crate) fn release_all_repayment(env: &Env, repayment: &mut NormalizedRepaymentPlan) {
    for entry in repayment.repaid.iter() {
        repayment.refunds.push_back(PaymentTuple {
            asset: entry.hub_asset.asset,
            amount: entry.amount,
        });
    }
    repayment.repaid = Vec::new(env);
    repayment.repay_usd = Wad::ZERO;
    repayment.full_close = false;
    repayment.repays_all_debt = false;
    repayment.seize_all = false;
}

/// Splits credit-mode shares with `fee = ceil(fee_rate * bonus_scaled)`.
/// The liquidator gets the exact remainder. Enforces bounds and
/// `seized_scaled == fee + liquidator` to prevent unbacked share creation.
pub(crate) fn split_seized_shares(
    env: &Env,
    seized_scaled: Ray,
    bonus_scaled: Ray,
    liquidation_fees_bps: u32,
) -> (Ray, Ray) {
    let fees = Bps::from(i128::from(liquidation_fees_bps));
    if seized_scaled < Ray::ZERO
        || bonus_scaled < Ray::ZERO
        || bonus_scaled > seized_scaled
        || fees >= Bps::ONE
    {
        panic_with_error!(env, GenericError::InternalError);
    }

    let fee_scaled = fees.apply_to_ray_ceil(env, bonus_scaled);
    // Recheck the computed fee against the seizure. Rates come from position stamps.
    if fee_scaled > seized_scaled {
        panic_with_error!(env, GenericError::InternalError);
    }

    let liquidator_scaled = seized_scaled.checked_sub(env, fee_scaled);
    if fee_scaled.checked_add(env, liquidator_scaled) != seized_scaled {
        panic_with_error!(env, GenericError::InternalError);
    }
    (fee_scaled, liquidator_scaled)
}

/// Returns the threshold-derived maximum and USD-weighted stamped base bonus,
/// capped at that maximum. Without collateral, the base is zero.
pub(crate) fn get_account_bonus_params(
    env: &Env,
    cache: &mut Context,
    supply_positions: &Map<HubAssetKey, AccountPositionRaw>,
    total_collateral: Wad,
    proportion_seized: Wad,
) -> BonusBounds {
    let max = max_bonus_for_threshold(env, proportion_seized);

    if total_collateral == Wad::ZERO {
        return BonusBounds {
            base: Bps::from(0),
            max,
        };
    }

    // Divide every weighted term by the final collateral total while carrying
    // its exact remainder. This preserves one final half-up rounding without
    // materializing `value * bonus`, which may exceed i128 for valid inputs.
    let mut weighted_bonus = Bps::ZERO;
    let mut weighted_remainder = Wad::ZERO;
    for (hub_asset, position) in iter_typed_positions(supply_positions) {
        let feed = cache.cached_price(&hub_asset.asset);
        let market_index = cache.cached_market_index(&hub_asset);

        let value = risk::position_value(
            env,
            position.scaled_amount,
            market_index.supply_index,
            feed.price,
        );

        (weighted_bonus, weighted_remainder) = weighted_bonus.add_weighted_term(
            env,
            position.liquidation_bonus,
            value,
            total_collateral,
            weighted_remainder,
        );
    }

    let base = weighted_bonus.round_weighted_remainder(env, weighted_remainder, total_collateral);
    BonusBounds {
        base: base.min(max),
        max,
    }
}

#[cfg(test)]
#[path = "../../../tests/positions/liquidation_math.rs"]
mod tests;

/// Floors both transfer and credit representations by `received_usd / planned_usd` when receipts
/// fall short. Otherwise returns them unchanged. The transfer amount is also capped at the floor
/// asset value of the scaled shares. A short receipt fails with `InvalidPayments` on a leg below
/// `MIN_BORROWABLE_ASSET_DECIMALS`, because the seizure of that leg must stay in whole units.
///
/// Credit fees are re-derived from the scaled bonus base to conserve shares.
/// Flooring both share fields by the same ratio preserves `bonus_scaled <= scaled_amount`.
pub(crate) fn scale_seizures_to_received(
    env: &Env,
    seized: &Vec<SeizeEntry>,
    received_usd: Wad,
    planned_usd: Wad,
) -> Vec<SeizeEntry> {
    if planned_usd <= Wad::ZERO || received_usd >= planned_usd {
        return seized.clone();
    }

    let mut scaled: Vec<SeizeEntry> = Vec::new(env);
    for entry in seized.iter() {
        assert_with_error!(
            env,
            entry.feed.asset_decimals >= MIN_BORROWABLE_ASSET_DECIMALS,
            GenericError::InvalidPayments
        );
        let scaled_amount =
            Ray::from(entry.scaled_amount).mul_wad_ratio_floor(env, received_usd, planned_usd);
        let shares_amount = unscale_supply_floor(
            env,
            scaled_amount,
            Ray::from(entry.market_index.supply_index),
            entry.feed.asset_decimals,
        );
        let amount = received_usd
            .apply_ratio_to_amount_floor(env, planned_usd, entry.amount)
            .min(shares_amount);
        scaled.push_back(SeizeEntry {
            amount,
            protocol_fee: received_usd
                .apply_ratio_to_amount_floor(env, planned_usd, entry.protocol_fee)
                .min(amount),
            scaled_amount: scaled_amount.raw(),
            bonus_scaled: Ray::from(entry.bonus_scaled)
                .mul_wad_ratio_floor(env, received_usd, planned_usd)
                .raw(),
            liquidation_fees: entry.liquidation_fees,
            hub_asset: entry.hub_asset,
            feed: entry.feed,
            market_index: entry.market_index,
        });
    }
    scaled
}

/// Removes planned excess from the last repayment backward and records unused inputs in `refunds`.
/// A partial removal keeps the ceiling of the backed value in token units. With
/// `keep_within_quote`, the function floors the kept amount instead, so the kept value never
/// exceeds the quote. In that mode it also drops a leg whose kept amount reaches zero. No tokens
/// move.
fn process_excess_payment(
    env: &Env,
    repaid_tokens: &mut Vec<RepayEntry>,
    refunds: &mut Vec<PaymentTuple>,
    excess_usd: Wad,
    keep_within_quote: bool,
) {
    let mut remaining_excess_usd = excess_usd;
    let mut current_index = repaid_tokens.len();
    while remaining_excess_usd > Wad::ZERO && current_index > 0 {
        current_index -= 1;
        let entry = expect_invariant(env, repaid_tokens.get(current_index));
        if entry.amount <= 0 {
            continue;
        }
        let usd = Wad::from(entry.usd_wad);
        if usd == Wad::ZERO {
            continue;
        }
        if usd > remaining_excess_usd {
            let decimals = entry.feed.asset_decimals;
            let price = Wad::from(entry.feed.price_wad);
            let new_amount = if keep_within_quote {
                usd.checked_sub(env, remaining_excess_usd)
                    .div_floor(env, price)
                    .to_token_floor(env, decimals)
                    .min(entry.amount)
            } else {
                let kept_usd = usd.checked_sub(env, remaining_excess_usd);
                let floor = kept_usd.div_floor(env, price).to_token_floor(env, decimals);
                let covered =
                    Wad::from_token(env, floor, decimals).mul_floor(env, price) >= kept_usd;
                (if covered { floor } else { floor + 1 }).min(entry.amount)
            };
            // Never above the stored credit, which is floor-valued for a ceiling-capped leg.
            let new_usd = Wad::from_token(env, new_amount, decimals)
                .mul(env, price)
                .min(usd);
            let refund_amount = entry.amount - new_amount;
            if refund_amount > 0 {
                refunds.push_back(PaymentTuple {
                    asset: entry.hub_asset.asset.clone(),
                    amount: refund_amount,
                });
            }
            if new_amount == 0 {
                repaid_tokens.remove(current_index);
            } else {
                repaid_tokens.set(
                    current_index,
                    RepayEntry {
                        hub_asset: entry.hub_asset,
                        amount: new_amount,
                        usd_wad: new_usd.raw(),
                        feed: entry.feed,
                        market_index: entry.market_index,
                    },
                );
            }
            remaining_excess_usd = if keep_within_quote {
                let removed_usd = usd.checked_sub(env, new_usd);
                if removed_usd >= remaining_excess_usd {
                    Wad::ZERO
                } else {
                    remaining_excess_usd.checked_sub(env, removed_usd)
                }
            } else {
                Wad::ZERO
            };
        } else {
            refunds.push_back(PaymentTuple {
                asset: entry.hub_asset.asset.clone(),
                amount: entry.amount,
            });
            repaid_tokens.remove(current_index);
            remaining_excess_usd = remaining_excess_usd.checked_sub(env, usd);
        }
    }
}
