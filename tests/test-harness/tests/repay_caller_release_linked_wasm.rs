use common::types::HubAssetKey;
use soroban_sdk::{Address, Error, IntoVal, TryIntoVal, Vec, testutils::MockAuthInvoke, xdr};
use test_harness::{
    hub_asset, new_env,
    wasm::linked_wasm::{
        account, address, committed_events, deploy_wasm, event_cursor, invoke_source_account,
        ledger,
    },
};

#[test]
#[ignore = "requires the hash-pinned v2.1.0 Controller Wasm"]
fn repay_rejects_source_account_mismatch_before_payment_checks() {
    let env = new_env();
    assert_eq!(env.to_ledger_snapshot().protocol_version, 28);
    let owner = address(&env, &account(73));
    let source = account(74);
    let caller = address(&env, &account(75));
    let instance = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
    let controller: Address = instance.try_into_val(&env).unwrap();
    let wasm = deploy_wasm("controller.wasm");
    env.register_at(&controller, wasm.as_slice(), (&owner,));

    let empty = Vec::<(HubAssetKey, i128)>::new(&env);
    let nonempty = Vec::from_array(&env, [(hub_asset(controller.clone()), 1_i128)]);
    let expected =
        Error::from_type_and_code(xdr::ScErrorType::Auth, xdr::ScErrorCode::InvalidAction);

    for id in [0_u64, (1 << 56) - 1, 1 << 56, u64::MAX] {
        for payments in [&empty, &nonempty] {
            let before = ledger(&env);
            let cursor = event_cursor(&env);
            let invoke = (&MockAuthInvoke {
                contract: &controller,
                fn_name: "repay",
                args: (caller.clone(), id, payments.clone()).into_val(&env),
                sub_invokes: &[],
            })
                .into();
            assert_eq!(invoke_source_account(&env, &source, invoke), Err(expected));
            assert_eq!(ledger(&env), before);
            assert!(committed_events(&env, cursor).0.is_empty());
        }
    }
}
