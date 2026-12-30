//! Stand-in for `contracts/controller/src/risk/`.
//! `validation::{require_authorized_caller, require_not_flash_loaning}` are
//! verbatim copies of `contracts/controller/src/risk/validation.rs`.
use common::types::Account;
use soroban_sdk::{Address, Env, Vec};

pub(crate) fn account_price_assets(
    _env: &Env,
    _account: &Account,
    _extra_assets: &Vec<Address>,
) -> Vec<Address> {
    unimplemented!("account price assets")
}

pub(crate) mod validation {
    use common::errors::FlashLoanError;
    use soroban_sdk::{assert_with_error, Address, Env};

    use crate::storage;

    pub(crate) fn require_authorized_caller(env: &Env, caller: &Address) {
        caller.require_auth();
        require_not_flash_loaning(env);
    }

    pub(crate) fn require_not_flash_loaning(env: &Env) {
        assert_with_error!(
            env,
            !storage::is_flash_loan_ongoing(env),
            FlashLoanError::FlashLoanOngoing
        );
    }
}
