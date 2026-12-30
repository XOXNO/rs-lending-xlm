//! Exercise the constructor and listing endpoint without a lending deployment.
use crate::{
    Action, KlendReserve, KvaultRoute, Market, Provider, VaultError, XoxnoVault, XoxnoVaultClient,
    MIN_TIMELOCK_SECS,
};
use soroban_sdk::{
    contract, contractimpl, testutils::Address as _, Address, BytesN, Env, Error, String, Vec,
};
use vault_interface::{
    MarketId, ProtocolConfig, ProtocolFee, Settings, VaultParams, WithdrawLimit,
};

#[contract]
struct Controller;

#[contractimpl]
impl Controller {
    pub fn get_spoke_asset(
        e: Env,
        spoke_id: u32,
        key: common::types::HubAssetKey,
    ) -> soroban_sdk::Map<soroban_sdk::Symbol, soroban_sdk::Val> {
        assert_eq!(spoke_id, 1);
        assert!(key.hub_id > 0);
        soroban_sdk::Map::new(&e)
    }

    pub fn get_pool_address(e: Env) -> Address {
        e.current_contract_address()
    }
}

pub(crate) fn configuration(e: &Env) -> (VaultParams, ProtocolConfig) {
    let owner = Address::generate(e);
    let params = VaultParams {
        name: String::from_str(e, "Vault"),
        symbol: String::from_str(e, "V"),
        asset: e
            .register_stellar_asset_contract_v2(owner.clone())
            .address(),
        decimals_offset: 6,
        owner: owner.clone(),
        curator: Address::generate(e),
        guardian: Address::generate(e),
        allocators: Vec::new(e),
        settings: Settings {
            tvl_cap: 0,
            min_idle_reserve: 0,
            deposit_limit: super::LIMIT,
            whitelist_enabled: false,
        },
        withdraw_limit: WithdrawLimit { bps: 0, floor: 0 },
        gate: None,
        fees: super::fees(e),
        timelock_delay: MIN_TIMELOCK_SECS,
    };
    let protocol = ProtocolConfig {
        controller: e.register(Controller, ()),
        admin: owner.clone(),
        fee: ProtocolFee {
            share_bps: 0,
            perf_floor_bps: 0,
            recipient: owner,
        },
    };
    (params, protocol)
}

#[test]
#[should_panic(expected = "Error(Contract, #902)")]
fn one_second_below_the_build_minimum_is_rejected() {
    let e = Env::default();
    let (mut params, protocol) = configuration(&e);
    params.timelock_delay -= 1;
    crate::governance::validation::validate_params(&e, &params, &protocol);
}

#[test]
fn kvault_cannot_use_the_deposit_asset_as_its_share_token() {
    let e = Env::default();
    e.mock_all_auths();
    let (params, protocol) = configuration(&e);
    let id = e.register(XoxnoVault, (params.clone(), protocol));
    let vault = XoxnoVaultClient::new(&e, &id);
    assert_eq!(vault.get_state().timelock_delay, MIN_TIMELOCK_SECS);

    // Reject the token identity before calling either external contract.
    let hash = BytesN::from_array(&e, &[0; 32]);
    let route = KvaultRoute {
        address: Address::generate(&e),
        wasm_hash: hash.clone(),
        vault: 1,
        shares: params.asset,
        shares_hash: hash.clone(),
        underlying: KlendReserve {
            pool: Address::generate(&e),
            pool_hash: hash.clone(),
            market: 1,
            reserve: 1,
            ctoken: Address::generate(&e),
            ctoken_hash: hash,
        },
    };
    let action = Action::Configure(Market {
        id: MarketId {
            spoke_id: 0,
            hub_id: 1,
        },
        cap: 1,
        cap_bps: 10_000,
        provider: Provider::Kvault(route),
    });
    let result = vault.try_submit_action(&params.curator, &action);
    let expected = Error::from_contract_error(VaultError::MarketRejected as u32);
    assert!(matches!(result, Err(Ok(error)) if error == expected));
    assert!(vault.get_pending_actions().is_empty());
}

#[test]
fn a_new_native_listing_only_requires_the_curator() {
    let e = Env::default();
    e.mock_all_auths();
    let (params, protocol) = configuration(&e);
    let id = e.register(XoxnoVault, (params.clone(), protocol));
    let vault = XoxnoVaultClient::new(&e, &id);
    let action = Action::Configure(Market {
        id: MarketId {
            spoke_id: 1,
            hub_id: 1,
        },
        cap: 100,
        cap_bps: 10_000,
        provider: Provider::Xoxno,
    });
    vault.submit_action(&params.curator, &action);
    let auths = e.auths();
    assert_eq!(auths.len(), 1);
    assert_eq!(auths[0].0, params.curator);
}

#[test]
fn a_fee_that_rounds_to_zero_emits_no_mint() {
    use soroban_sdk::testutils::Events as _;

    let e = Env::default();
    let (params, protocol) = configuration(&e);
    let id = e.register(XoxnoVault, (params.clone(), protocol));
    e.as_contract(&id, || {
        let before = e.events().all().events().len();
        crate::accounting::fees::mint_fee(&e, &params.fees.partner_recipient, 0);
        assert_eq!(e.events().all().events().len(), before);
    });
}

#[test]
fn delisting_cancels_only_actions_for_the_removed_market() {
    use soroban_sdk::testutils::Ledger as _;

    let e = Env::default();
    e.mock_all_auths();
    let (params, protocol) = configuration(&e);
    let id = e.register(XoxnoVault, (params.clone(), protocol));
    let vault = XoxnoVaultClient::new(&e, &id);
    let curator = params.curator;
    let market = MarketId {
        spoke_id: 1,
        hub_id: 1,
    };
    let other = MarketId {
        spoke_id: 1,
        hub_id: 2,
    };
    let queue = |key| vault.submit_action(&curator, &Action::RaiseCap(key, 100));
    let listing = queue(market.clone());
    e.ledger().set_timestamp(MIN_TIMELOCK_SECS);
    vault.execute_action(&listing);
    vault.decrease_cap(&curator, &market, &0);
    let obsolete = queue(market.clone());
    let retained = queue(other);
    vault.remove_market(&curator, &market);
    let pending = vault.get_pending_actions();
    assert!(!pending.contains_key(obsolete));
    assert!(pending.contains_key(retained));
}
