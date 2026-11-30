use std::path::PathBuf;

use common::types::HubAssetKey;
use controller::ControllerClient;
use position_nft::PositionNftClient;
use soroban_sdk::{
    testutils::{EnvTestConfig, MockAuthInvoke},
    token, xdr, Address, Bytes, Env, IntoVal, TryIntoVal, Vec,
};
use test_harness::{
    assert_contract_error, errors,
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, pool_state,
    },
};

const FIXTURE_OWNER: u8 = 72;
const POSITION_ID: u64 = 1;
const PROTOCOL: u32 = 28;

fn bound_contract(env: &Env, artifact: &str) -> Address {
    let wasm = deploy_wasm(artifact);
    let hash = xdr::Hash(
        env.crypto()
            .sha256(&Bytes::from_slice(env, &wasm))
            .to_array(),
    );
    let snapshot = env.to_ledger_snapshot();
    let mut matches = snapshot
        .ledger_entries
        .iter()
        .filter_map(|(_, (entry, _))| {
            let xdr::LedgerEntryData::ContractData(data) = &entry.data else {
                return None;
            };
            let xdr::ScVal::ContractInstance(instance) = &data.val else {
                return None;
            };
            if instance.executable == xdr::ContractExecutable::Wasm(hash.clone()) {
                Some(&data.contract)
            } else {
                None
            }
        });
    let id = matches
        .next()
        .unwrap_or_else(|| panic!("missing {artifact} instance"));
    assert!(matches.next().is_none(), "ambiguous {artifact} instance");
    id.try_into_val(env).unwrap()
}

fn fixture(name: &str) -> (PathBuf, Env) {
    let directory = PathBuf::from(std::env::var_os("LENDING_WITHDRAW_SNAPSHOT_DIR").unwrap());
    let mut env = Env::from_ledger_snapshot_file(directory.join(name));
    env.set_config(EnvTestConfig {
        capture_snapshot_at_drop: false,
    });
    assert_eq!(env.to_ledger_snapshot().protocol_version, PROTOCOL);
    env.cost_estimate().disable_resource_limits();
    env.cost_estimate().budget().reset_unlimited();
    (directory, env)
}

fn withdraw(
    env: &Env,
    controller: &Address,
    source: &xdr::AccountId,
    market: &HubAssetKey,
) -> Result<Vec<(HubAssetKey, i128)>, soroban_sdk::Error> {
    let root = (&MockAuthInvoke {
        contract: controller,
        fn_name: "withdraw",
        args: (
            address(env, source),
            POSITION_ID,
            Vec::from_array(env, [(market.clone(), i128::MAX)]),
            Option::<Address>::None,
        )
            .into_val(env),
        sub_invokes: &[],
    })
        .into();
    invoke_source_account(env, source, root).map(|result| result.try_into_val(env).unwrap())
}

fn check_reverted_transfer(
    env: &Env,
    cursor: usize,
    asset: &Address,
    pool: &Address,
    user: &Address,
) {
    let xdr::ScAddress::Contract(asset_id) = xdr::ScAddress::from(asset) else {
        panic!("expected a contract token");
    };
    let from = xdr::ScVal::Address(xdr::ScAddress::from(pool));
    let to = xdr::ScVal::Address(xdr::ScAddress::from(user));
    let ran_transfer = env
        .host()
        .get_events()
        .unwrap()
        .0
        .iter()
        .skip(cursor)
        .any(|event| {
            if !event.failed_call
                || event.event.type_ != xdr::ContractEventType::Contract
                || event.event.contract_id.as_ref() != Some(&asset_id)
            {
                return false;
            }
            let xdr::ContractEventBody::V0(body) = &event.event.body;
            matches!(body.topics.as_slice(),
            [xdr::ScVal::Symbol(name), sender, recipient, ..]
            if name.0.to_string() == "transfer" && sender == &from && recipient == &to)
                && matches!(&body.data, xdr::ScVal::I128(parts)
                if parts.hi > 0 || (parts.hi == 0 && parts.lo > 0))
        });
    assert!(
        ran_transfer,
        "expected a positive SAC payment before the outer failure"
    );
}

#[test]
#[ignore = "requires pinned release Wasm and the withdraw replay runner"]
fn withdraw_compiled_full_close_pays_owner() {
    let (directory, env) = fixture("basic-created.json");
    let controller = bound_contract(&env, "controller.wasm");
    let pool = bound_contract(&env, "pool.wasm");
    let nft = bound_contract(&env, "position_nft.wasm");
    let owner = account(FIXTURE_OWNER);
    let user = address(&env, &owner);
    let ctrl = ControllerClient::new(&env, &controller);
    let (supply, debt) = ctrl.get_account_positions(&POSITION_ID);
    assert_eq!(supply.len(), 1);
    assert!(debt.is_empty());
    let (market, position) = supply.iter().next().unwrap();
    assert_eq!(PositionNftClient::new(&env, &nft).owner_of(&1), user);
    let state_before = pool_state(&env, &pool, &market);
    let token = token::Client::new(&env, &market.asset);
    let payer_before = token.balance(&user);
    let pool_before = token.balance(&pool);

    let cursor = event_cursor(&env);
    let paid = withdraw(&env, &controller, &owner, &market).unwrap();
    capture_outcome(&env, &directory, "withdraw-full-close", cursor);
    assert!(!committed_events(&env, cursor).0.is_empty());
    assert_eq!(paid, Vec::from_array(&env, [(market.clone(), 50)]));
    assert_eq!(token.balance(&user), payer_before + 50);
    assert_eq!(token.balance(&pool), pool_before - 50);
    let state_after = pool_state(&env, &pool, &market);
    assert_eq!(state_before.cash - state_after.cash, 50);
    assert_eq!(
        state_before.supplied - state_after.supplied,
        position.scaled_amount
    );
    assert_eq!(state_after.revenue, state_before.revenue);
    assert_eq!(state_after.borrowed, state_before.borrowed);
    assert!(!ctrl.account_exists(&POSITION_ID));
    assert!(PositionNftClient::new(&env, &nft).try_owner_of(&1).is_err());
}

#[test]
#[ignore = "requires pinned release Wasm and the withdraw replay runner"]
fn withdraw_compiled_late_price_rejection_restores_ledger() {
    let (directory, env) = fixture("price-refreshed.json");
    let controller = bound_contract(&env, "controller.wasm");
    let pool = bound_contract(&env, "pool.wasm");
    let owner = account(FIXTURE_OWNER);
    let user = address(&env, &owner);
    let (supply, debt) =
        ControllerClient::new(&env, &controller).get_account_positions(&POSITION_ID);
    assert_eq!(supply.len(), 1);
    assert_eq!(debt.len(), 1);
    let (market, _) = supply.iter().next().unwrap();
    let before = ledger(&env);
    let cursor = event_cursor(&env);

    assert_contract_error(
        withdraw(&env, &controller, &owner, &market),
        errors::NO_LAST_PRICE,
    );
    capture_outcome(&env, &directory, "withdraw-late-risk-rejected", cursor);
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());
    check_reverted_transfer(&env, cursor, &market.asset, &pool, &user);
}
