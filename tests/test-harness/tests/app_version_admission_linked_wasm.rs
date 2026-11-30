use soroban_sdk::{testutils::MockAuthInvoke, xdr, Address, Error, IntoVal, TryIntoVal};
use test_harness::{
    env_from_ledger_snapshot, new_env,
    wasm::linked_wasm::{
        account, address, committed_events, deploy_wasm, event_cursor, invoke_source_account,
        ledger,
    },
};

#[test]
#[ignore = "requires the pinned Controller release Wasm"]
fn get_app_version_rejects_missing_instance_or_code() {
    let setup = new_env();
    assert_eq!(setup.to_ledger_snapshot().protocol_version, 28);
    let caller = account(72);
    let owner = address(&setup, &account(73));
    let instance = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
    let controller: Address = instance.try_into_val(&setup).unwrap();
    let artifact = deploy_wasm("controller.wasm");
    setup.register_at(&controller, artifact.as_slice(), (&owner,));
    let original = setup.to_ledger_snapshot();
    let expected =
        Error::from_type_and_code(xdr::ScErrorType::Storage, xdr::ScErrorCode::MissingValue);

    for remove_instance in [true, false] {
        let mut snapshot = original.clone();
        let count = snapshot.ledger_entries.len();
        snapshot
            .ledger_entries
            .retain(|(key, _)| match key.as_ref() {
                xdr::LedgerKey::ContractData(key) if remove_instance => {
                    key.contract != instance || key.key != xdr::ScVal::LedgerKeyContractInstance
                }
                xdr::LedgerKey::ContractCode(_) => remove_instance,
                _ => true,
            });
        assert_eq!(snapshot.ledger_entries.len() + 1, count);
        let env = env_from_ledger_snapshot(snapshot);
        let controller: Address = instance.try_into_val(&env).unwrap();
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
