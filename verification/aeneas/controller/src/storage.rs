//! Stand-ins for `iter_typed_positions` and `iter_debt_positions`
//! (`contracts/controller/src/storage/account.rs`). Production returns
//! `map.iter().map(|(key, raw)| (key, AccountPosition::from(&raw)))` as an
//! `impl Iterator`; these build the same items, in the same order, into a
//! vector and return its iterator (Aeneas does not translate `impl Trait`
//! return types or the `map` adapter). The conversion is the production
//! `From` impl (`types.rs`).

use crate::types::{
    Account, AccountMeta, AccountPosition, AccountPositionRaw, DebtPosition, DebtPositionRaw, HubAssetKey,
};
use crate::types::{HubConfig, PositionLimits, SpokeConfig};
use crate::errors::GenericError;
use crate::external::position_nft::nft_try_owner_of_call;
use soroban_sdk::{panic_with_error, Address, Env, Map, Vec, VecIter};

pub(crate) fn increment_spoke_id(_env: &Env) -> u32 {
    unimplemented!("spoke counter storage")
}

pub(crate) fn get_position_limits(_env: &Env) -> PositionLimits {
    unimplemented!("position limits instance storage read")
}

pub(crate) fn get_min_borrow_collateral_usd_wad(_env: &Env) -> i128 {
    unimplemented!("opaque: Controller instance borrow collateral floor")
}

pub(crate) fn get_spoke(_env: &Env, _id: u32) -> SpokeConfig {
    unimplemented!("spoke config storage read")
}

pub(crate) fn set_spoke(_env: &Env, _id: u32, _spoke: &SpokeConfig) {
    unimplemented!("spoke config storage write")
}

pub(crate) fn increment_hub_id(_env: &Env) -> u32 {
    unimplemented!("hub counter storage")
}

pub(crate) fn get_hub(_env: &Env, _id: u32) -> Option<HubConfig> {
    unimplemented!("hub config storage read")
}

pub(crate) fn set_hub(_env: &Env, _id: u32, _hub: &HubConfig) {
    unimplemented!("hub config storage write")
}

pub(crate) fn iter_typed_positions(
    map: &Map<HubAssetKey, AccountPositionRaw>,
) -> VecIter<(HubAssetKey, AccountPosition)> {
    let mut out = Vec::new(&soroban_sdk::empty_env());
    for (key, raw) in map.iter() {
        out.push_back((key, AccountPosition::from(&raw)));
    }
    out.into_iter()
}

pub(crate) fn iter_debt_positions(
    map: &Map<HubAssetKey, DebtPositionRaw>,
) -> VecIter<(HubAssetKey, DebtPosition)> {
    let mut out = Vec::new(&soroban_sdk::empty_env());
    for (key, raw) in map.iter() {
        out.push_back((key, DebtPosition::from(&raw)));
    }
    out.into_iter()
}

// Signature stand-ins for the directly included spoke usage module. The
// extracted cap helper takes a row as input and reaches neither operation.
pub(crate) fn get_spoke_usage(
    _env: &Env,
    _spoke_id: u32,
    _hub_asset: &HubAssetKey,
) -> Option<crate::types::SpokeUsageRaw> {
    unimplemented!("spoke usage storage is outside the extracted cap kernel")
}

pub(crate) fn set_spoke_usage(
    _env: &Env,
    _spoke_id: u32,
    _hub_asset: &HubAssetKey,
    _usage: &crate::types::SpokeUsageRaw,
) {
    unimplemented!("spoke usage storage is outside the extracted cap kernel")
}

pub(crate) fn is_flash_loan_ongoing(_env: &Env) -> bool {
    unimplemented!("opaque: Controller temporary storage")
}

pub(crate) fn renew_controller_instance(_env: &Env) {
    unimplemented!("opaque: Controller instance TTL")
}

pub(crate) fn set_supply_positions(
    _env: &Env,
    _id: u64,
    _positions: &Map<HubAssetKey, AccountPositionRaw>,
) {
    unimplemented!("opaque: Controller supply storage")
}

pub(crate) fn set_debt_positions(
    _env: &Env,
    _id: u64,
    _positions: &Map<HubAssetKey, DebtPositionRaw>,
) {
    unimplemented!("opaque: Controller debt storage")
}

pub(crate) fn renew_user_account(_env: &Env, _id: u64) {
    unimplemented!("opaque: Controller account TTL")
}

pub(crate) fn try_get_accumulator(_env: &Env) -> Option<soroban_sdk::Address> {
    unimplemented!("opaque: Controller accumulator storage")
}

/// Loads both position maps and current NFT ownership. Missing metadata or
/// unresolved ownership fails with `AccountNotFound`.
pub(crate) fn get_account(env: &Env, account_id: u64) -> Account {
    try_get_account(env, account_id)
        .unwrap_or_else(|| panic_with_error!(env, GenericError::AccountNotFound))
}

/// Loads both position maps and current NFT ownership. Returns `None` when metadata is absent or
/// ownership cannot be resolved.
pub(crate) fn try_get_account(env: &Env, account_id: u64) -> Option<Account> {
    let meta = try_get_account_meta(env, account_id)?;
    let owner = try_account_owner(env, account_id)?;
    Some(account_from_parts(
        owner,
        meta,
        get_supply_positions(env, account_id),
        get_debt_positions(env, account_id),
    ))
}

/// Loads metadata, current owner, and debt. Leaves supply unloaded. Missing metadata raises
/// `AccountNotInMarket`. Unresolved ownership raises `AccountNotFound`. The empty supply map does
/// not prove supply is absent.
pub(crate) fn get_account_borrow_only(env: &Env, account_id: u64) -> Account {
    let meta = get_account_meta(env, account_id);
    let owner = account_owner(env, account_id);
    let borrow_positions = get_debt_positions(env, account_id);
    account_from_parts(owner, meta, Map::new(env), borrow_positions)
}

/// Resolves current NFT ownership or fails with `AccountNotFound`.
pub(crate) fn account_owner(env: &Env, account_id: u64) -> Address {
    try_account_owner(env, account_id)
        .unwrap_or_else(|| panic_with_error!(env, GenericError::AccountNotFound))
}

/// Returns account metadata or fails with `AccountNotInMarket`.
pub(crate) fn get_account_meta(env: &Env, account_id: u64) -> AccountMeta {
    try_get_account_meta(env, account_id)
        .unwrap_or_else(|| panic_with_error!(env, GenericError::AccountNotInMarket))
}

// Pure projection onto the fields present in the extracted account.
// The stored mode is observed separately by strategy admission.
pub(crate) fn account_from_parts(
    owner: Address,
    meta: AccountMeta,
    supply_positions: Map<HubAssetKey, AccountPositionRaw>,
    borrow_positions: Map<HubAssetKey, DebtPositionRaw>,
) -> Account {
    Account { owner, spoke_id: meta.spoke_id, supply_positions, borrow_positions }
}

pub(crate) fn try_get_account_meta(_env: &Env, _account_id: u64) -> Option<AccountMeta> {
    unimplemented!("opaque: typed account metadata and TTL read")
}

/// Resolves current NFT ownership. Returns `None` for an unconfigured NFT, an unmintable ID, a
/// missing token, or a failed lookup. Ownership fails closed.
pub(crate) fn try_account_owner(env: &Env, account_id: u64) -> Option<Address> {
    let nft = super::protocol::try_get_position_nft(env)?;
    nft_try_owner_of_call(env, &nft, account_id)
}

pub(crate) mod protocol {
    use crate::errors::GenericError;
    use soroban_sdk::{panic_with_error, Address, Env};

    pub(crate) fn get_position_nft(env: &Env) -> Address {
        try_get_position_nft(env)
            .unwrap_or_else(|| panic_with_error!(env, GenericError::PositionNftNotSet))
    }

    pub(crate) fn try_get_position_nft(_env: &Env) -> Option<Address> {
        unimplemented!("opaque: Controller instance NFT address read")
    }
}

pub(crate) use protocol::get_position_nft;

pub(crate) fn set_account_meta(_env: &Env, _account_id: u64, _meta: &AccountMeta) {
    unimplemented!("opaque: persistent typed account metadata write and TTL")
}

pub(crate) fn get_supply_positions(_env: &Env, _account_id: u64) -> Map<HubAssetKey, AccountPositionRaw> {
    unimplemented!("opaque: typed supply positions and TTL read")
}

pub(crate) fn get_debt_positions(_env: &Env, _account_id: u64) -> Map<HubAssetKey, DebtPositionRaw> {
    unimplemented!("opaque: typed debt positions and TTL read")
}

// SDK reads: entitlement depends on the active manager record and the
// delegate list of the current NFT owner.
pub(crate) fn get_position_manager(
    _env: &Env,
    _caller: &Address,
) -> Option<crate::types::PositionManagerConfig> {
    unimplemented!("opaque: manager configuration read")
}

pub(crate) fn get_delegates(_env: &Env, _account_id: u64, _owner: &Address) -> soroban_sdk::Vec<Address> {
    unimplemented!("opaque: delegate list read")
}

pub(crate) fn get_pool(env: &Env) -> Address {
    try_get_pool(env).unwrap_or_else(|| panic_with_error!(env, GenericError::PoolNotInitialized))
}

pub(crate) fn try_get_pool(_env: &Env) -> Option<Address> {
    unimplemented!("opaque: decoded instance Pool key")
}
pub(crate) fn set_flash_loan_ongoing(_env: &Env, _value: bool) {
    unimplemented!("opaque: Controller temporary flash flag write")
}

pub(crate) fn with_flash_guard<T>(env: &Env, f: impl FnOnce() -> T) -> T {
    let prev = is_flash_loan_ongoing(env);
    set_flash_loan_ongoing(env, true);
    let out = f();
    if !prev {
        set_flash_loan_ongoing(env, false);
    }
    out
}

pub(crate) fn remove_account_entry(_env: &Env, _account_id: u64) {
    unimplemented!("opaque: remove Controller account ledger entries")
}

pub(crate) fn is_blend_pool_approved(_env: &Env, _pool: &Address) -> bool {
    unimplemented!("opaque: Blend approval read")
}
