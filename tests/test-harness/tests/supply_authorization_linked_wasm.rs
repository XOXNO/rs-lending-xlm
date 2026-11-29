use common::{errors::GenericError, types::HubAssetKey};
use soroban_sdk::{Error, IntoVal, Vec, testutils::MockAuthInvoke, xdr};
use test_harness::{
    HARNESS_SPOKE, LendingTest,
    wasm::linked_wasm::{
        account, address, committed_events, event_cursor, invoke_source_account, ledger,
        replace_executable,
    },
};

#[test]
#[ignore = "requires the pinned Controller release Wasm"]
fn supply_requires_caller_authorization_before_validating_payments() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let env = &fixture.env;
    assert_eq!(env.to_ledger_snapshot().protocol_version, 28);
    let controller = &fixture.controller;
    replace_executable(env, controller, "controller.wasm");
    let source = account(71);
    let caller = account(72);
    let payer = address(env, &caller);
    let payments = Vec::<(HubAssetKey, i128)>::new(env);
    let invocation: xdr::SorobanAuthorizedInvocation = (&MockAuthInvoke {
        contract: controller,
        fn_name: "supply",
        args: (payer, 0u64, HARNESS_SPOKE, payments).into_val(env),
        sub_invokes: &[],
    })
        .into();

    let before = ledger(env);
    let cursor = event_cursor(env);
    assert_eq!(
        invoke_source_account(env, &source, invocation.clone()),
        Err(Error::from_type_and_code(
            xdr::ScErrorType::Auth,
            xdr::ScErrorCode::InvalidAction,
        ))
    );
    assert_eq!(
        invoke_source_account(env, &caller, invocation),
        Err(Error::from_contract_error(
            GenericError::InvalidPayments as u32
        ))
    );
    assert_eq!(ledger(env), before);
    assert!(committed_events(env, cursor).0.is_empty());
}
