use common::types::ControllerKey;
use soroban_sdk::{Address, IntoVal, Symbol, TryIntoVal, testutils::MockAuthInvoke, xdr};
use test_harness::{
    new_env,
    wasm::linked_wasm::{
        account, address, committed_events, deploy_wasm, event_cursor, invoke_source_account,
        ledger,
    },
};

#[test]
#[ignore = "requires the pinned Controller release Wasm"]
fn get_app_version_returns_default_or_exact_stored_value() {
    let env = new_env();
    assert_eq!(env.to_ledger_snapshot().protocol_version, 28);
    let caller = account(72);
    let owner = address(&env, &account(73));
    let instance = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
    let controller: Address = instance.try_into_val(&env).unwrap();
    let artifact = deploy_wasm("controller.wasm");
    env.register_at(&controller, artifact.as_slice(), (&owner,));

    for stored in [None, Some(0), Some(31), Some(u32::MAX)] {
        env.as_contract(&controller, || {
            let instance = env.storage().instance();
            match stored {
                Some(value) => instance.set(&ControllerKey::AppVersion, &value),
                None => instance.remove(&ControllerKey::AppVersion),
            }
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
        let expected = stored.unwrap_or(1);
        assert_eq!(
            invoke_source_account(&env, &caller, invocation),
            Ok(xdr::ScVal::U32(expected))
        );
        env.set_auths(&[]);
        assert_eq!(
            env.invoke_contract::<u32>(
                &controller,
                &Symbol::new(&env, "get_app_version"),
                ().into_val(&env),
            ),
            expected
        );
        assert_eq!(ledger(&env), before);
        assert!(committed_events(&env, cursor).0.is_empty());
    }
}
