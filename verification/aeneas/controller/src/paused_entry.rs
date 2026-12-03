//! The typed public pause guards. The dispatched operation is opaque here.
use common::types::{HubAssetKey, PositionMode};
use soroban_sdk::{Address, Bytes, Env, Vec};
use stellar_macros::when_not_paused;

use strategies::flash_position::FlashPositionParams;
use strategies::migrate_blend::MigrateBlendParams;
use strategies::multiply::MultiplyParams;
use strategies::repay_debt_with_collateral::RepayWithCollateralParams;
use strategies::swap_collateral::SwapCollateralParams;
use strategies::swap_debt::SwapDebtParams;

#[when_not_paused]
fn borrow(
    env: Env,
    caller: Address,
    account_id: u64,
    borrows: Vec<(HubAssetKey, i128)>,
    to: Option<Address>,
) {
    positions::process_borrow(&env, &caller, account_id, &borrows, to);
}

#[when_not_paused]
fn flash_loan(
    env: Env,
    caller: Address,
    asset: HubAssetKey,
    amount: i128,
    receiver: Address,
    data: Bytes,
) {
    strategies::flash_loan::process_flash_loan(&env, &caller, &asset, amount, &receiver, &data);
}

#[when_not_paused]
fn flash_position(
    env: Env,
    caller: Address,
    account_id: u64,
    spoke_id: u32,
    mode: PositionMode,
    debt: HubAssetKey,
    amount: i128,
    receiver: Address,
    data: Bytes,
    collaterals: Vec<(HubAssetKey, i128)>,
    refund_assets: Vec<Address>,
) -> u64 {
    strategies::flash_position::process_flash_position(
        &env,
        &caller,
        FlashPositionParams {
            account_id,
            spoke_id,
            mode,
            debt: &debt,
            amount,
            receiver: &receiver,
            data: &data,
            collaterals: &collaterals,
            refund_assets: &refund_assets,
        },
    )
}

#[when_not_paused]
fn multiply(
    env: Env,
    caller: Address,
    account_id: u64,
    spoke_id: u32,
    collateral: HubAssetKey,
    debt_to_flash_loan: i128,
    debt: HubAssetKey,
    mode: PositionMode,
    swap: Bytes,
    initial_payment: Option<(HubAssetKey, i128)>,
    convert_swap: Option<Bytes>,
) -> u64 {
    strategies::multiply::process_multiply(
        &env,
        &caller,
        MultiplyParams {
            account_id,
            spoke_id,
            collateral: &collateral,
            debt_to_flash_loan,
            debt: &debt,
            mode,
            swap: &swap,
            initial_payment,
            convert_swap,
        },
    )
}

#[when_not_paused]
fn swap_debt(
    env: Env,
    caller: Address,
    account_id: u64,
    existing_debt: HubAssetKey,
    amount: i128,
    new_debt: HubAssetKey,
    swap: Bytes,
) {
    strategies::swap_debt::process_swap_debt(
        &env,
        &caller,
        SwapDebtParams {
            account_id,
            existing_debt: &existing_debt,
            new_debt_amount: amount,
            new_debt: &new_debt,
            swap: &swap,
        },
    );
}

#[when_not_paused]
fn swap_collateral(
    env: Env,
    caller: Address,
    account_id: u64,
    current: HubAssetKey,
    amount: i128,
    new: HubAssetKey,
    swap: Bytes,
) {
    strategies::swap_collateral::process_swap_collateral(
        &env,
        &caller,
        SwapCollateralParams {
            account_id,
            current: &current,
            from_amount: amount,
            new: &new,
            swap: &swap,
        },
    );
}

#[when_not_paused]
fn repay_debt_with_collateral(
    env: Env,
    caller: Address,
    account_id: u64,
    collateral: HubAssetKey,
    collateral_amount: i128,
    debt: HubAssetKey,
    swap: Bytes,
    close_position: bool,
) {
    strategies::repay_debt_with_collateral::process_repay_debt_with_collateral(
        &env,
        &caller,
        RepayWithCollateralParams {
            account_id,
            collateral: &collateral,
            collateral_amount,
            debt: &debt,
            swap: &swap,
            close_position,
        },
    );
}

#[when_not_paused]
fn migrate_from_blend(
    env: Env,
    caller: Address,
    account_id: u64,
    spoke_id: u32,
    hub_id: u32,
    blend_pool: Address,
    collateral_assets: Vec<Address>,
    supply_assets: Vec<Address>,
    debt_caps: Vec<(Address, i128)>,
) -> u64 {
    strategies::migrate_blend::process_migrate_blend(
        &env,
        &caller,
        MigrateBlendParams {
            account_id,
            spoke_id,
            hub_id,
            blend_pool,
            collateral_assets,
            supply_assets,
            debt_caps,
        },
    )
}

#[when_not_paused]
fn update_account_threshold(env: Env, caller: Address, has_risks: bool, account_ids: Vec<u64>) {
    risk::params::update_account_threshold(&env, caller, has_risks, account_ids);
}

#[allow(unused_variables)]
mod operations {
    use super::*;
    pub(crate) mod positions {
        use super::*;
        use crate::account_store::require_owner_or_delegate;
        use crate::context::Context;
        use crate::payments;
        use crate::positions::{
            enforce_post_pool_solvency, finalize_position_flow, make_pool_action,
            merge_debt_leg, require_external_recipient, validate_position_entry_gates,
            LegDirection, LegOutcome, PositionSides,
        };
        use crate::risk::validation;
        use crate::storage;
        use crate::types::{Account, AccountPositionType, AggregatedPayments, PoolBorrowEntry};
        use crate::errors::GenericError;
        use crate::events;
        use crate::external::pool::pool_borrow_call;
        use soroban_sdk::assert_with_error;

        /// Borrows to `to` or the authorized owner or delegate, then checks solvency. Persists supply
        /// alongside debt when the check restamps supply LTVs.
        pub(crate) fn process_borrow(
            env: &Env,
            caller: &Address,
            account_id: u64,
            borrows: &Vec<HubPayment>,
            to: Option<Address>,
        ) {
            validation::require_authorized_caller(env, caller);

            let mut account = storage::get_account(env, account_id);
            require_owner_or_delegate(env, account_id, caller, &account.owner);

            let recipient = to.unwrap_or_else(|| caller.clone());
            let mut cache = Context::new(env);
            require_external_recipient(env, &mut cache, &recipient);
            let aggregated = payments::aggregate_positive_payments(env, borrows);

            validate_position_entry_gates(
                env,
                &account,
                &aggregated,
                &mut cache,
                AccountPositionType::Borrow,
            );
            settle_borrow(env, &mut account, &recipient, &aggregated, &mut cache);

            let restamped = enforce_post_pool_solvency(env, &mut cache, &mut account);
            let sides = if restamped {
                PositionSides::Both
            } else {
                PositionSides::Debt
            };
            finalize_position_flow(env, account_id, &account, &mut cache, sides, false);
        }

        /// Borrows the aggregated amounts to `recipient` and merges the debt results.
        fn settle_borrow(
            env: &Env,
            account: &mut Account,
            recipient: &Address,
            aggregated: &AggregatedPayments,
            cache: &mut Context,
        ) {
            let pool_addr = cache.cached_pool_address();
            let mut entries: Vec<PoolBorrowEntry> = Vec::new(env);
            for (hub_asset, amount) in aggregated.iter() {
                let position = account.get_or_create_debt_position(&hub_asset);
                entries.push_back(PoolBorrowEntry {
                    action: make_pool_action(&position, amount, hub_asset.clone()),
                });
            }
            let results = pool_borrow_call(env, &pool_addr, recipient, &entries);
            assert_with_error!(
                env,
                results.len() == entries.len(),
                GenericError::InternalError
            );
            for (entry, result) in entries.iter().zip(results.iter()) {
                merge_debt_leg(
                    env,
                    account,
                    events::PositionAction::Borrow,
                    &entry.action.hub_asset,
                    LegDirection::Entry {
                        asset_decimals: result.asset_decimals,
                    },
                    &LegOutcome::from(&result),
                    cache,
                );
            }
        }
    }
    pub(crate) mod strategies {
        pub(crate) mod flash_loan {
            use crate::spoke_config as config;
            use crate::events::FlashLoanEvent;
            use common::types::HubAssetKey;
            use common::validation::{require_positive_amount, require_wasm_receiver};
            use soroban_sdk::{Address, Bytes, Env};

            use crate::context::Context;
            use crate::external::pool::pool_flash_loan_call;
            use crate::risk::validation::require_authorized_caller;
            use crate::storage;

            /// Runs a pool flash loan under the reentrancy guard. The pool funds the receiver, calls it, and
            /// collects principal plus fee before the call returns.
            pub(crate) fn process_flash_loan(
                env: &Env,
                caller: &Address,
                hub_asset: &HubAssetKey,
                amount: i128,
                receiver: &Address,
                data: &Bytes,
            ) {
                require_authorized_caller(env, caller);
                require_positive_amount(env, amount);
                config::require_hub_active(env, hub_asset.hub_id);

                require_wasm_receiver(env, receiver);

                let mut cache = Context::new(env);
                let pool_addr = cache.cached_pool_address();

                let fee = storage::with_flash_guard(env, || {
                    pool_flash_loan_call(env, &pool_addr, hub_asset, caller, receiver, amount, data)
                });

                FlashLoanEvent {
                    hub_id: hub_asset.hub_id,
                    asset: hub_asset.asset.clone(),
                    receiver: receiver.clone(),
                    caller: caller.clone(),
                    amount,
                    fee,
                }
                .publish(env);
            }
        }

        pub(crate) mod flash_position {
            pub(crate) use crate::flash_position::{process_flash_position, FlashPositionParams};
        }

        pub(crate) mod multiply {
            pub(crate) use crate::multiply::{process_multiply, MultiplyParams};
        }

        pub(crate) mod swap_debt {
            use super::super::{HubAssetKey, StrategySwap};

            use common::errors::GenericError;
            use common::validation::require_positive_amount;
            use soroban_sdk::{assert_with_error, vec, Address, Env};

            use crate::account;
            use crate::spoke_config as config;
            use crate::context::Context;
            use crate::events::PositionAction;
            use crate::positions::get_debt_position_or_panic;
            use crate::risk::validation::require_authorized_caller;
            use crate::storage;
            use crate::routed_swap_effects::{repay_debt_from_controller, StrategyRepay};
            use crate::strategies::{borrow_into_controller, prefetch_strategy_prices, strategy_finalize};
            use crate::routed_strategy::swap_tokens_or_passthrough;

            pub(crate) struct SwapDebtParams<'a> {
                pub account_id: u64,
                pub existing_debt: &'a HubAssetKey,
                pub new_debt_amount: i128,
                pub new_debt: &'a HubAssetKey,
                pub swap: &'a StrategySwap,
            }

            /// Refinances existing debt by borrowing the new asset and swapping into the
            /// old asset for repayment. Matching assets across hubs pass through.
            pub(crate) fn process_swap_debt(env: &Env, caller: &Address, params: SwapDebtParams<'_>) {
                let SwapDebtParams {
                    account_id,
                    existing_debt,
                    new_debt_amount,
                    new_debt,
                    swap,
                } = params;

                require_authorized_caller(env, caller);

                assert_with_error!(
                    env,
                    existing_debt != new_debt,
                    GenericError::AssetsAreTheSame
                );
                config::require_hub_active(env, existing_debt.hub_id);
                require_positive_amount(env, new_debt_amount);

                let mut account = storage::get_account(env, account_id);
                account::require_owner_or_delegate(env, account_id, caller, &account.owner);
                let mut cache = Context::new(env);
                let existing_pos = get_debt_position_or_panic(env, &account, existing_debt);

                let extra_assets = vec![env, existing_debt.asset.clone(), new_debt.asset.clone()];
                prefetch_strategy_prices(&mut cache, &account, &extra_assets);

                let amount_received = borrow_into_controller(
                    env,
                    &mut account,
                    new_debt,
                    new_debt_amount,
                    true,
                    PositionAction::SwDebtR,
                    &mut cache,
                );

                let repay_amount = swap_tokens_or_passthrough(
                    env,
                    caller,
                    &new_debt.asset,
                    amount_received,
                    &existing_debt.asset,
                    swap,
                );

                repay_debt_from_controller(
                    env,
                    &mut account,
                    &mut cache,
                    caller,
                    StrategyRepay {
                        debt: existing_debt,
                        debt_available: repay_amount,
                        debt_pos: &existing_pos,
                        action: PositionAction::SwDebtR,
                    },
                );

                strategy_finalize(env, account_id, &mut account, &mut cache);
            }
        }

        pub(crate) mod swap_collateral {
            use super::super::{HubAssetKey, StrategySwap};

            use common::errors::GenericError;
            use common::validation::require_positive_amount;
            use soroban_sdk::{assert_with_error, vec, Address, Env};

            use crate::account;
            use crate::spoke_config as config;
            use crate::context::Context;
            use crate::events;
            use crate::positions::require_can_supply;
            use crate::risk::validation::require_authorized_caller;
            use crate::routed_swap_effects::withdraw_and_swap_from_supply;
            use crate::strategies::{prefetch_strategy_prices, strategy_finalize};
            use crate::{positions::supply, storage};

            pub(crate) struct SwapCollateralParams<'a> {
                pub account_id: u64,
                pub current: &'a HubAssetKey,
                pub from_amount: i128,
                pub new: &'a HubAssetKey,
                pub swap: &'a StrategySwap,
            }

            /// Withdraws current collateral, swaps into the new asset, then deposits and
            /// checks the account's final risk. Matching assets across hubs pass through.
            pub(crate) fn process_swap_collateral(
                env: &Env,
                caller: &Address,
                params: SwapCollateralParams<'_>,
            ) {
                let SwapCollateralParams {
                    account_id,
                    current,
                    from_amount,
                    new,
                    swap,
                } = params;

                require_authorized_caller(env, caller);

                assert_with_error!(env, current != new, GenericError::AssetsAreTheSame);
                config::require_hub_active(env, current.hub_id);
                require_positive_amount(env, from_amount);

                let mut account = storage::get_account(env, account_id);
                account::require_owner_or_delegate(env, account_id, caller, &account.owner);
                let mut cache = Context::new(env);
                // Check the destination before withdrawing existing collateral.
                require_can_supply(env, &mut cache, account.spoke_id, new);

                let extra_assets = vec![env, current.asset.clone(), new.asset.clone()];
                prefetch_strategy_prices(&mut cache, &account, &extra_assets);

                let swapped_amount = withdraw_and_swap_from_supply(
                    env,
                    &mut account,
                    &mut cache,
                    caller,
                    current,
                    from_amount,
                    &new.asset,
                    swap,
                    events::PositionAction::SwColWd,
                );

                let deposit_assets = vec![env, (new.clone(), swapped_amount)];
                supply::process_deposit(
                    env,
                    &env.current_contract_address(),
                    &mut account,
                    &deposit_assets,
                    &mut cache,
                );

                strategy_finalize(env, account_id, &mut account, &mut cache);
            }
        }

        pub(crate) mod repay_debt_with_collateral {
            use crate::config;
            use crate::account;
            use crate::context::Context;
            use crate::repay_collateral_routes::{close_repaid_position, settle_collateral_debt};
            use crate::risk::validation::require_authorized_caller;
            use crate::storage;
            use crate::strategies::{prefetch_strategy_prices, strategy_finalize};
            use common::validation::require_positive_amount;
            use soroban_sdk::{vec, Address, Env};
            use super::super::{HubAssetKey, StrategySwap};

            pub(crate) struct RepayWithCollateralParams<'a> {
                pub account_id: u64,
                pub collateral: &'a HubAssetKey,
                pub collateral_amount: i128,
                pub debt: &'a HubAssetKey,
                pub swap: &'a StrategySwap,
                pub close_position: bool,
            }

            /// Repays from collateral. The function nets same-market balances, or it withdraws and swaps.
            /// Closing requires all debt cleared before the function returns collateral to `caller`. Every path
            /// ends with the standard risk checks and finalization.
            pub(crate) fn process_repay_debt_with_collateral(
                env: &Env,
                caller: &Address,
                params: RepayWithCollateralParams<'_>,
            ) {
                let RepayWithCollateralParams {
                    account_id,
                    collateral,
                    collateral_amount,
                    debt,
                    swap,
                    close_position,
                } = params;

                require_authorized_caller(env, caller);

                require_positive_amount(env, collateral_amount);
                config::require_hub_active(env, collateral.hub_id);
                config::require_hub_active(env, debt.hub_id);

                let mut account = storage::get_account(env, account_id);
                account::require_owner_or_delegate(env, account_id, caller, &account.owner);
                let mut cache = Context::new(env);

                let extra_assets = vec![env, collateral.asset.clone(), debt.asset.clone()];
                prefetch_strategy_prices(&mut cache, &account, &extra_assets);

                settle_collateral_debt(
                    env,
                    caller,
                    &mut account,
                    &mut cache,
                    collateral,
                    collateral_amount,
                    debt,
                    swap,
                );

                if close_position {
                    close_repaid_position(env, caller, &mut account, &mut cache, collateral);
                }

                strategy_finalize(env, account_id, &mut account, &mut cache);
            }
        }

        pub(crate) use crate::migrate_blend;
    }
    pub(crate) mod risk {
        pub(crate) mod params {
            use crate::account::update_or_remove_supply_position;
            use crate::context::Context;
            use crate::risk::{health_factor, refresh_supply_risk_params, validation, RiskRefreshScope};
            use crate::risk::position_params::clears_refresh_health_gate;
            use crate::{events, storage};
            use common::errors::CollateralError;
            use common::types::{AccountPosition, AssetConfig};
            use common::validation::expect_invariant;
            use soroban_sdk::{assert_with_error, Address, Env, Map, Vec};

            /// Allows any authenticated caller to refresh listed supply LTV snapshots.
            /// `has_risks` also refreshes gated liquidation tuples. Final health must be at least 1.05 or
            /// at least its prior value. Rejects execution during a flash loan.
            pub(crate) fn update_account_threshold(
                env: &Env,
                caller: Address,
                has_risks: bool,
                account_ids: Vec<u64>,
            ) {
                validation::require_authorized_caller(env, &caller);

                let scope = if has_risks {
                    RiskRefreshScope::FullTuple
                } else {
                    RiskRefreshScope::LtvOnly
                };

                let mut cache = Context::new(env);

                for account_id in account_ids {
                    cache.reset_spoke_context();
                    sync_account_thresholds(env, account_id, scope, &mut cache);
                }
            }

            /// Refreshes listed supply parameters to `scope`. Skips missing metadata, empty supply, or
            /// unresolved NFT ownership. Only `FullTuple` loads debt and rejects a refresh that leaves health
            /// factor below both 1.05 and its prior value. It writes only supply positions.
            fn sync_account_thresholds(
                env: &Env,
                account_id: u64,
                scope: RiskRefreshScope,
                cache: &mut Context,
            ) {
                let Some(meta) = storage::try_get_account_meta(env, account_id) else {
                    return;
                };

                let supply_positions = storage::get_supply_positions(env, account_id);
                if supply_positions.is_empty() {
                    return;
                }

                // Fail closed. Never update an account whose NFT owner cannot be resolved.
                let Some(owner) = storage::try_account_owner(env, account_id) else {
                    return;
                };

                let full_tuple = scope == RiskRefreshScope::FullTuple;
                let borrow_positions = if full_tuple {
                    storage::get_debt_positions(env, account_id)
                } else {
                    Map::new(env)
                };

                storage::renew_user_account(env, account_id);

                let prior_supply = supply_positions.clone();
                let mut account = storage::account_from_parts(owner, meta, supply_positions, borrow_positions);
                let assets = account.supply_positions.keys();

                let mut any_changed = false;
                for hub_asset in assets.iter() {
                    let Some(spoke_config) = cache.cached_spoke_asset(account.spoke_id, &hub_asset) else {
                        continue;
                    };
                    let asset_config = AssetConfig::from(&spoke_config);

                    let raw = expect_invariant(env, account.supply_positions.get(hub_asset.clone()));
                    let mut updated = AccountPosition::from(&raw);

                    let changed = refresh_supply_risk_params(
                        env,
                        cache,
                        &account,
                        &hub_asset,
                        &mut updated,
                        &asset_config,
                        scope,
                    );
                    if !changed {
                        continue;
                    }

                    any_changed = true;
                    update_or_remove_supply_position(&mut account, &hub_asset, &updated);

                    let market_index = cache.cached_market_index(&hub_asset);
                    cache.record_supply_position_update(
                        events::PositionAction::ParamUpd,
                        &hub_asset,
                        market_index.supply_index.raw(),
                        0,
                        &updated,
                    );
                }

                if any_changed {
                    storage::set_supply_positions(env, account_id, &account.supply_positions);
                }

                if full_tuple {
                    let hf = health_factor(
                        env,
                        cache,
                        &account.supply_positions,
                        &account.borrow_positions,
                    );
                    assert_with_error!(
                        env,
                        clears_refresh_health_gate(hf)
                            || hf >= health_factor(env, cache, &prior_supply, &account.borrow_positions),
                        CollateralError::HealthFactorTooLow
                    );
                }

                cache.emit_position_batch(account_id, &account);
            }
        }
    }
}

use common::types::HubPayment;
use operations::{positions, risk, strategies};
type StrategySwap = Bytes;
