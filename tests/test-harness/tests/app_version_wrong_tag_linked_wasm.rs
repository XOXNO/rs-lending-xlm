use common::types::ControllerKey;
use soroban_sdk::{
    testutils::MockAuthInvoke, xdr, Address, Bytes, Error, IntoVal, TryIntoVal, Val,
};
use test_harness::{
    new_env,
    wasm::linked_wasm::{
        account, address, committed_events, deploy_wasm, event_cursor, invoke_source_account,
        ledger,
    },
};

#[test]
#[ignore = "requires the pinned Controller release Wasm"]
fn get_app_version_rejects_non_u32_storage_and_rolls_back() {
    let env = new_env();
    assert_eq!(env.to_ledger_snapshot().protocol_version, 28);
    let caller = account(72);
    let owner = address(&env, &account(73));
    let instance = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
    let controller: Address = instance.try_into_val(&env).unwrap();
    let artifact = deploy_wasm("controller.wasm");
    env.register_at(&controller, artifact.as_slice(), (&owner,));
    let expected =
        Error::from_type_and_code(xdr::ScErrorType::WasmVm, xdr::ScErrorCode::InvalidAction);

    let cases: [Val; 3] = [
        false.into_val(&env),
        i32::MIN.into_val(&env),
        Bytes::from_slice(&env, b"invalid version").into_val(&env),
    ];
    for stored in cases {
        env.as_contract(&controller, || {
            env.storage()
                .instance()
                .set(&ControllerKey::AppVersion, &stored);
        });
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let invocation = (&MockAuthInvoke {
            contract: &controller,
            fn_name: "get_app_version",
            args: ().into_val(&env),
            sub_invokes: &[],
        })
            .into();
        assert_eq!(
            invoke_source_account(&env, &caller, invocation),
            Err(expected)
        );
        assert_eq!(ledger(&env), before);
        assert!(committed_events(&env, cursor).0.is_empty());
    }
}
