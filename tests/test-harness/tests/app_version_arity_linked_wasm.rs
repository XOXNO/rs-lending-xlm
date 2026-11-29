use soroban_sdk::{Address, Error, IntoVal, TryIntoVal, Val, Vec, testutils::MockAuthInvoke, xdr};
use test_harness::{
    new_env,
    wasm::linked_wasm::{
        account, address, committed_events, deploy_wasm, event_cursor, invoke_source_account,
        ledger,
    },
};

#[test]
#[ignore = "requires the pinned Controller release Wasm"]
fn get_app_version_rejects_wrong_arity_before_guest_entry() {
    let env = new_env();
    assert_eq!(env.to_ledger_snapshot().protocol_version, 28);
    let caller = account(72);
    let owner = address(&env, &account(73));
    let instance = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
    let controller: Address = instance.try_into_val(&env).unwrap();
    let artifact = deploy_wasm("controller.wasm");
    env.register_at(&controller, artifact.as_slice(), (&owner,));

    let before = ledger(&env);
    let cursor = event_cursor(&env);
    for (arity, code) in [
        (1, xdr::ScErrorCode::UnexpectedSize),
        (32, xdr::ScErrorCode::UnexpectedSize),
        (33, xdr::ScErrorCode::InvalidInput),
    ] {
        let mut args = Vec::<Val>::new(&env);
        for _ in 0..arity {
            args.push_back(0u32.into_val(&env));
        }
        let invocation = (&MockAuthInvoke {
            contract: &controller,
            fn_name: "get_app_version",
            args,
            sub_invokes: &[],
        })
            .into();
        assert_eq!(
            invoke_source_account(&env, &caller, invocation),
            Err(Error::from_type_and_code(xdr::ScErrorType::WasmVm, code)),
            "arity {arity}"
        );
        assert_eq!(ledger(&env), before);
        assert!(committed_events(&env, cursor).0.is_empty());
    }
}
