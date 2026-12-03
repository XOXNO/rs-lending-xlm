//! Native replay helpers for release Wasm and explicit source-account authorization.

use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    rc::Rc,
};

use common::types::{HubAssetKey, PoolKey, PoolStateRaw};
use soroban_sdk::{
    testutils::EventsSnapshot, token, xdr, Address, Bytes, ContractExecutable, Env, TryIntoVal,
};

mod enforcing;

pub fn deploy_wasm(name: &str) -> std::vec::Vec<u8> {
    let directory = std::env::var_os("LENDING_PROOF_WASM_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../artifacts/wasm/deploy")
        });
    let path = directory.join(name);
    std::fs::read(&path).unwrap_or_else(|error| panic!("{}: {error}", path.display()))
}

pub fn replace_executable(env: &Env, address: &Address, name: &str) {
    let bytes = deploy_wasm(name);
    let hash = env
        .deployer()
        .upload_contract_wasm(Bytes::from_slice(env, &bytes));
    env.as_contract(address, || {
        env.deployer()
            .update_current_contract(ContractExecutable::Wasm(hash));
    });
}

pub fn account(id: u8) -> xdr::AccountId {
    xdr::AccountId(xdr::PublicKey::PublicKeyTypeEd25519(xdr::Uint256([id; 32])))
}

pub fn address(env: &Env, id: &xdr::AccountId) -> Address {
    xdr::ScAddress::Account(id.clone())
        .try_into_val(env)
        .unwrap()
}

pub fn seed_trustline(env: &Env, token: &Address, account: &xdr::AccountId, balance: i64) {
    let name = token::Client::new(env, token).name().to_string();
    let (code, issuer) = name.split_once(':').unwrap();
    let xdr::ScAddress::Account(issuer) = xdr::ScAddress::from(&Address::from_str(env, issuer))
    else {
        panic!("expected a classic asset issuer");
    };
    let mut asset_code = [0; 4];
    asset_code[..code.len()].copy_from_slice(code.as_bytes());
    let asset = xdr::TrustLineAsset::CreditAlphanum4(xdr::AlphaNum4 {
        asset_code: xdr::AssetCode4(asset_code),
        issuer,
    });
    let key = xdr::LedgerKey::Trustline(xdr::LedgerKeyTrustLine {
        account_id: account.clone(),
        asset: asset.clone(),
    });
    let entry = xdr::LedgerEntry {
        last_modified_ledger_seq: 0,
        data: xdr::LedgerEntryData::Trustline(xdr::TrustLineEntry {
            account_id: account.clone(),
            asset,
            balance,
            limit: i64::MAX,
            flags: 1,
            ext: xdr::TrustLineEntryExt::V0,
        }),
        ext: xdr::LedgerEntryExt::V0,
    };
    env.host()
        .add_ledger_entry(&Rc::new(key), &Rc::new(entry), None)
        .unwrap();
}

pub fn pool_state(env: &Env, pool: &Address, market: &HubAssetKey) -> PoolStateRaw {
    env.as_contract(pool, || {
        env.storage()
            .persistent()
            .get(&PoolKey::State(market.clone()))
            .unwrap()
    })
}

pub fn ledger(env: &Env) -> BTreeMap<xdr::LedgerKey, (xdr::LedgerEntry, Option<u32>)> {
    env.to_ledger_snapshot()
        .ledger_entries
        .into_iter()
        .map(|(key, (value, expiry))| (*key, (*value, expiry)))
        .collect()
}

pub fn event_cursor(env: &Env) -> usize {
    env.host().get_events().unwrap().0.len()
}

pub fn committed_events(env: &Env, cursor: usize) -> EventsSnapshot {
    EventsSnapshot(
        env.host()
            .get_events()
            .unwrap()
            .0
            .into_iter()
            .skip(cursor)
            .filter(|event| {
                !event.failed_call && event.event.type_ != xdr::ContractEventType::Diagnostic
            })
            .map(Into::into)
            .collect(),
    )
}

pub fn capture_outcome(env: &Env, directory: &Path, stage: &str, cursor: usize) {
    env.to_ledger_snapshot()
        .write_file(directory.join(format!("{stage}.json")))
        .unwrap();
    committed_events(env, cursor)
        .write_file(directory.join(format!("{stage}.events.json")))
        .unwrap();
}

/// Invoke the native host directly to preserve its original error code.
pub fn invoke_source_account(
    env: &Env,
    source: &xdr::AccountId,
    root: xdr::SorobanAuthorizedInvocation,
) -> Result<xdr::ScVal, soroban_sdk::Error> {
    invoke_enforcing(
        env,
        source,
        xdr::SorobanAuthorizationEntry {
            credentials: xdr::SorobanCredentials::SourceAccount,
            root_invocation: root,
        },
        event_cursor(env),
    )
}

/// Check native zero-fuel cuts before the first guest import and before authorization.
pub fn assert_source_account_fuel_rollback(
    env: &Env,
    source: &xdr::AccountId,
    root: &xdr::SorobanAuthorizedInvocation,
) {
    let xdr::SorobanAuthorizedFunction::ContractFn(call) = &root.function else {
        panic!("expected a contract invocation");
    };
    let auth = xdr::SorobanAuthorizationEntry {
        credentials: xdr::SorobanCredentials::SourceAccount,
        root_invocation: root.clone(),
    };
    let function = xdr::HostFunction::InvokeContract(call.clone());
    let _ = enforcing::replay_with_fuel_cuts(env, source, &function, &auth, true);
}

/// Compare native invocation with the enforcing Host's published transaction output.
pub fn invoke_enforcing(
    env: &Env,
    source: &xdr::AccountId,
    auth: xdr::SorobanAuthorizationEntry,
    cursor: usize,
) -> Result<xdr::ScVal, soroban_sdk::Error> {
    let xdr::SorobanAuthorizedFunction::ContractFn(invoke) = &auth.root_invocation.function else {
        panic!("expected a contract invocation");
    };
    let function = xdr::HostFunction::InvokeContract(invoke.clone());
    env.host().set_source_account(source.clone()).unwrap();
    let enforcing = enforcing::replay(env, source, &function, &auth);
    env.set_auths(std::slice::from_ref(&auth));
    let observed = env
        .host()
        .invoke_function(function)
        .map_err(|error| error.error);
    enforcing.check(env, cursor, &observed);
    observed
}
