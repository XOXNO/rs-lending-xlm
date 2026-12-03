use soroban_sdk::{testutils::MockAuthInvoke, xdr, Address, Error, IntoVal, TryIntoVal, Val, Vec};
use test_harness::{
    new_env,
    wasm::linked_wasm::{
        account, address, committed_events, deploy_wasm, event_cursor, invoke_source_account,
        ledger,
    },
};

#[test]
#[ignore = "requires the hash-pinned v2.1.0 Controller Wasm"]
fn malformed_bad_debt_public_calls_trap_first_and_roll_back() {
    let env = new_env();
    assert_eq!(env.to_ledger_snapshot().protocol_version, 28);
    let source = account(72);
    let caller = address(&env, &source);
    let owner = address(&env, &account(73));
    let instance = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
    let controller: Address = instance.try_into_val(&env).unwrap();
    let artifact = deploy_wasm("controller.wasm");
    env.register_at(&controller, artifact.as_slice(), (&owner,));

    let malformed_clean_caller =
        Vec::<Val>::from_array(&env, [0_u32.into_val(&env), 1_u64.into_val(&env)]);
    let malformed_clean_account =
        Vec::<Val>::from_array(&env, [caller.into_val(&env), false.into_val(&env)]);
    let malformed_force_account = Vec::<Val>::from_array(&env, [false.into_val(&env)]);
    let expected =
        Error::from_type_and_code(xdr::ScErrorType::WasmVm, xdr::ScErrorCode::InvalidAction);

    for (label, function, args) in [
        (
            "clean_bad_debt malformed caller",
            "clean_bad_debt",
            malformed_clean_caller,
        ),
        (
            "clean_bad_debt malformed account",
            "clean_bad_debt",
            malformed_clean_account,
        ),
        (
            "force_socialize_bad_debt malformed account",
            "force_socialize_bad_debt",
            malformed_force_account,
        ),
    ] {
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let invocation = (&MockAuthInvoke {
            contract: &controller,
            fn_name: function,
            args,
            sub_invokes: &[],
        })
            .into();

        assert_eq!(
            invoke_source_account(&env, &source, invocation),
            Err(expected),
            "{label}: unexpected first error"
        );
        assert_eq!(
            ledger(&env),
            before,
            "{label}: outer ledger did not roll back"
        );
        assert!(
            committed_events(&env, cursor).0.is_empty(),
            "{label}: committed an event"
        );
    }
}

#[test]
fn candidate_cleanup_sdk_rejects_malformed_arguments_and_host_rolls_back() {
    let env = new_env();
    assert_eq!(env.to_ledger_snapshot().protocol_version, 28);
    let source = account(72);
    let caller = address(&env, &account(74));
    let owner = address(&env, &account(73));
    let controller = env.register(controller::Controller, (&owner,));
    env.host().set_source_account(source).unwrap();
    env.set_auths(&[]);

    let invalid_action =
        Error::from_type_and_code(xdr::ScErrorType::WasmVm, xdr::ScErrorCode::InvalidAction);
    let missing_auth =
        Error::from_type_and_code(xdr::ScErrorType::Auth, xdr::ScErrorCode::InvalidAction);
    let object_id = u64::MAX.into_val(&env);
    let wrong_object = soroban_sdk::Bytes::from_slice(&env, b"wrong type").into_val(&env);

    for (function, values, expected) in [
        (
            "clean_bad_debt",
            Vec::from_array(&env, [0_u32.into_val(&env), object_id]),
            invalid_action,
        ),
        (
            "clean_bad_debt",
            Vec::from_array(&env, [caller.into_val(&env), false.into_val(&env)]),
            invalid_action,
        ),
        (
            "clean_bad_debt",
            Vec::from_array(&env, [caller.into_val(&env), wrong_object]),
            invalid_action,
        ),
        (
            "force_socialize_bad_debt",
            Vec::from_array(&env, [false.into_val(&env)]),
            invalid_action,
        ),
        (
            "force_socialize_bad_debt",
            Vec::from_array(&env, [wrong_object]),
            invalid_action,
        ),
        // Valid inline and object-backed IDs reach the body. The caller and
        // owner have no authentication grants in this invocation.
        (
            "clean_bad_debt",
            Vec::from_array(&env, [caller.into_val(&env), 1_u64.into_val(&env)]),
            missing_auth,
        ),
        (
            "clean_bad_debt",
            Vec::from_array(&env, [caller.into_val(&env), object_id]),
            missing_auth,
        ),
        (
            "force_socialize_bad_debt",
            Vec::from_array(&env, [object_id]),
            missing_auth,
        ),
    ] {
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let invocation: xdr::SorobanAuthorizedInvocation = (&MockAuthInvoke {
            contract: &controller,
            fn_name: function,
            args: values,
            sub_invokes: &[],
        })
            .into();
        let xdr::SorobanAuthorizedFunction::ContractFn(call) = invocation.function else {
            unreachable!("expected a contract invocation");
        };
        let observed = env
            .host()
            .invoke_function(xdr::HostFunction::InvokeContract(call))
            .map_err(|error| error.error);
        assert_eq!(observed, Err(expected), "{function}");
        assert_eq!(ledger(&env), before, "{function} ledger entries and TTLs");
        assert!(committed_events(&env, cursor).0.is_empty(), "{function}");
    }
}
