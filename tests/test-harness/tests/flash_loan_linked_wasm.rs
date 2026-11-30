use std::path::PathBuf;

use flash_loan_receiver::{FlashLoanMode, FlashLoanRequest};
use soroban_sdk::{
    testutils::MockAuthInvoke, token, xdr, xdr::ToXdr, Address, IntoVal, TryIntoVal,
};
use test_harness::{
    env_from_ledger_snapshot, errors, hub_asset,
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, pool_state, replace_executable,
    },
    LendingTest, ALICE,
};

const PRINCIPAL: i128 = 1;
const FEE: i128 = 1;
const RAY: i128 = 10i128.pow(27);
const FEE_SHARES: i128 = 10i128.pow(20);

#[test]
#[ignore = "requires the pinned lending Wasm and compiled flash loan receiver"]
fn flash_loan_compiled_minimum_fee_and_shortfall_rollback() {
    let mut fixture = LendingTest::new().standard_two_asset().build();
    fixture.supply(ALICE, "USDC", 100.0);
    let setup = &fixture.env;
    let asset = fixture.resolve_asset("USDC");
    let pool = fixture.ctrl_client().get_pool_address();
    let receiver = setup.register(deploy_wasm("flash_loan_receiver.wasm").as_slice(), ());
    fixture
        .resolve_market("USDC")
        .token_admin
        .mint(&receiver, &FEE);
    let market_before = pool_state(setup, &pool, &hub_asset(asset.clone()));
    assert_eq!(market_before.supply_index, RAY);
    let pool_balance_before = token::Client::new(setup, &asset).balance(&pool);
    assert_eq!(token::Client::new(setup, &asset).balance(&receiver), FEE);

    for (contract, file) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, file);
    }
    let initial = setup.to_ledger_snapshot();
    assert_eq!(initial.protocol_version, 28);
    let output = PathBuf::from(
        std::env::var_os("LENDING_FLASH_LOAN_SNAPSHOT_DIR").expect("flash loan replay output"),
    );
    initial
        .write_file(output.join("flash-loan-initial.json"))
        .unwrap();

    let source = account(72);
    for (stage, mode) in [
        ("flash-loan-minimum-fee", FlashLoanMode::Success),
        ("flash-loan-shortfall", FlashLoanMode::UnderRepay),
    ] {
        let env = env_from_ledger_snapshot(initial.clone());
        env.cost_estimate().disable_resource_limits();
        env.cost_estimate().budget().reset_unlimited();
        let controller = xdr::ScAddress::from(&fixture.controller)
            .try_into_val(&env)
            .unwrap();
        let asset = xdr::ScAddress::from(&asset).try_into_val(&env).unwrap();
        let pool = xdr::ScAddress::from(&pool).try_into_val(&env).unwrap();
        let receiver: Address = xdr::ScAddress::from(&receiver).try_into_val(&env).unwrap();
        let caller = address(&env, &source);
        let data = FlashLoanRequest { mode }.to_xdr(&env);
        let market = hub_asset(asset);
        let root = MockAuthInvoke {
            contract: &controller,
            fn_name: "flash_loan",
            args: (caller, market.clone(), PRINCIPAL, receiver.clone(), data).into_val(&env),
            sub_invokes: &[],
        }
        .into();

        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let outcome = invoke_source_account(&env, &source, root);
        capture_outcome(&env, &output, stage, cursor);
        if mode == FlashLoanMode::UnderRepay {
            assert_eq!(
                outcome,
                Err(soroban_sdk::Error::from_contract_error(
                    errors::INVALID_FLASHLOAN_REPAY
                ))
            );
            assert_eq!(ledger(&env), before);
            assert!(committed_events(&env, cursor).0.is_empty());
            continue;
        }

        assert_eq!(outcome, Ok(xdr::ScVal::Void));
        let after = pool_state(&env, &pool, &market);
        assert_eq!(after.cash, market_before.cash + FEE);
        assert_eq!(after.borrowed, market_before.borrowed);
        assert_eq!(after.revenue, market_before.revenue + FEE_SHARES);
        assert_eq!(after.supplied, market_before.supplied + FEE_SHARES);
        let token = token::Client::new(&env, &market.asset);
        assert_eq!(token.balance(&pool), pool_balance_before + FEE);
        assert_eq!(token.balance(&receiver), 0);
        assert_eq!(token.allowance(&receiver, &pool), 0);
    }
}
