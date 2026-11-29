use soroban_sdk::{
    Address, Error, IntoVal, String, TryIntoVal, Val, Vec, testutils::MockAuthInvoke, xdr,
};
use test_harness::{
    new_env,
    wasm::linked_wasm::{
        account, address, committed_events, deploy_wasm, event_cursor, invoke_source_account,
        ledger,
    },
};

#[test]
#[ignore = "requires pinned v2.1.0 release artifacts"]
fn direct_constructor_calls_fail_before_guest_entry() {
    let env = new_env();
    assert_eq!(env.to_ledger_snapshot().protocol_version, 28);
    let caller = account(72);
    let admin = address(&env, &caller);
    let name = String::from_str(&env, "Position");
    let uri = String::from_str(&env, "https://example.test/position");
    let symbol = String::from_str(&env, "POS");
    let expected =
        Error::from_type_and_code(xdr::ScErrorType::Context, xdr::ScErrorCode::InvalidAction);

    let cases: [(u8, &str, Vec<Val>); 3] = [
        (42, "controller.wasm", (&admin,).into_val(&env)),
        (43, "pool.wasm", (&admin,).into_val(&env)),
        (
            44,
            "position_nft.wasm",
            (&admin, &uri, &name, &symbol).into_val(&env),
        ),
    ];
    for (id, file, constructor_args) in cases {
        let instance = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([id; 32])));
        let target: Address = instance.try_into_val(&env).unwrap();
        let artifact = deploy_wasm(file);
        env.register_at(&target, artifact.as_slice(), constructor_args.clone());
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        for args in [constructor_args, ().into_val(&env)] {
            let invocation = (&MockAuthInvoke {
                contract: &target,
                fn_name: "__constructor",
                args,
                sub_invokes: &[],
            })
                .into();
            assert_eq!(
                invoke_source_account(&env, &caller, invocation),
                Err(expected),
                "{file} reserved public invocation"
            );
            assert_eq!(ledger(&env), before, "{file} ledger");
            assert!(committed_events(&env, cursor).0.is_empty(), "{file} events");
        }
    }
}
