//! Vault mutation operations and shared fixed-point and controller auth helpers.

pub(crate) mod admin;
pub(crate) mod allocate;
pub(crate) mod deposit;
pub(crate) mod timelock;
pub(crate) mod withdraw;

use common::constants::BPS;
use common::math::RatioRounding;
use soroban_sdk::{
    auth::{ContractContext, InvokerContractAuthEntry, SubContractInvocation},
    panic_with_error, vec, Address, Env, IntoVal, Symbol,
};

use crate::errors::VaultError;

#[inline]
pub(crate) fn scale_floor(env: &Env, amount: i128, num: i128, den: i128) -> i128 {
    RatioRounding::Floor
        .checked_scale(env, amount, num, den)
        .unwrap_or_else(|| panic_with_error!(env, VaultError::MathOverflow))
}

#[inline]
pub(crate) fn scale_ceil(env: &Env, amount: i128, num: i128, den: i128) -> i128 {
    RatioRounding::Ceil
        .checked_scale(env, amount, num, den)
        .unwrap_or_else(|| panic_with_error!(env, VaultError::MathOverflow))
}

#[inline]
pub(crate) fn bps_floor(env: &Env, amount: i128, bps: u32) -> i128 {
    scale_floor(env, amount, bps as i128, BPS)
}

pub(crate) fn authorize_supply_transfer(env: &Env, asset: &Address, pool: &Address, amount: i128) {
    let self_addr = env.current_contract_address();
    env.authorize_as_current_contract(vec![
        env,
        InvokerContractAuthEntry::Contract(SubContractInvocation {
            context: ContractContext {
                contract: asset.clone(),
                fn_name: Symbol::new(env, "transfer"),
                args: vec![
                    env,
                    self_addr.into_val(env),
                    pool.into_val(env),
                    amount.into_val(env),
                ],
            },
            sub_invocations: vec![env],
        }),
    ]);
}
