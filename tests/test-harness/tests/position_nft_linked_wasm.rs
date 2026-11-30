use std::path::PathBuf;

use position_nft::PositionNftClient;
use soroban_sdk::{
    testutils::MockAuthInvoke, xdr, Address, Env, Error, IntoVal, TryIntoVal, Val, Vec,
};
use test_harness::{
    env_from_ledger_snapshot,
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, event_cursor, invoke_source_account,
        ledger, replace_executable,
    },
    LendingTest,
};

struct NftReplay {
    argument_env: Env,
    ledger_env: Env,
    nft: Address,
    directory: PathBuf,
}

impl NftReplay {
    fn run(
        &mut self,
        stage: &str,
        source: &xdr::AccountId,
        function: &str,
        args: impl IntoVal<Env, Vec<Val>>,
        expected: Result<xdr::ScVal, Error>,
        event_count: usize,
    ) {
        let env = env_from_ledger_snapshot(self.ledger_env.to_ledger_snapshot());
        env.cost_estimate().disable_resource_limits();
        env.cost_estimate().budget().reset_unlimited();
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let root = (&MockAuthInvoke {
            contract: &self.nft,
            fn_name: function,
            args: args.into_val(&self.argument_env),
            sub_invokes: &[],
        })
            .into();
        let result = invoke_source_account(&env, source, root);
        assert_eq!(result, expected, "{stage}");
        if result.is_err() {
            assert_eq!(ledger(&env), before, "{stage} rollback");
        }
        assert_eq!(
            committed_events(&env, cursor).0.len(),
            event_count,
            "{stage} events"
        );
        capture_outcome(&env, &self.directory, stage, cursor);
        self.ledger_env = env;
    }
}

#[test]
#[ignore = "requires the pinned deploy Wasm and Position NFT replay runner"]
fn position_nft_compiled_queries_and_approvals() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    let (owner, operator, stranger) = (account(72), account(73), account(74));
    for (contract, file) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, file);
    }

    let directory = std::env::var_os("LENDING_POSITION_NFT_SNAPSHOTS")
        .map(PathBuf::from)
        .expect("Position NFT replay output directory");
    let collection_id = xdr::ScAddress::from(&fixture.position_nft);
    let empty_env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    capture_outcome(
        &empty_env,
        &directory,
        "nft_empty_collection",
        event_cursor(&empty_env),
    );
    let mut empty = NftReplay {
        nft: collection_id.try_into_val(&empty_env).unwrap(),
        argument_env: empty_env.clone(),
        ledger_env: empty_env,
        directory: directory.clone(),
    };
    empty.run(
        "nft_supply_absent",
        &stranger,
        "total_supply",
        (),
        Ok(xdr::ScVal::U32(0)),
        0,
    );

    let client = PositionNftClient::new(setup, &fixture.position_nft);
    setup.set_auths(&[]);
    setup.as_contract(&fixture.controller, || {
        assert_eq!(client.mint(&address(setup, &owner)), 1);
        assert_eq!(client.mint(&address(setup, &owner)), 2);
    });
    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    let nft = collection_id.try_into_val(&env).unwrap();
    env.to_ledger_snapshot()
        .write_file(directory.join("position-nft-initial.json"))
        .unwrap();
    let holder = address(&env, &owner);
    let delegate = address(&env, &operator);
    let outsider = address(&env, &stranger);
    let text =
        |value: &str| xdr::ScVal::String(xdr::ScString(value.as_bytes().try_into().unwrap()));
    let mut runner = NftReplay {
        argument_env: env.clone(),
        ledger_env: env,
        nft,
        directory,
    };
    let contract_error = |code| Err(Error::from_contract_error(code));
    let auth_error = Err(Error::from_type_and_code(
        xdr::ScErrorType::Auth,
        xdr::ScErrorCode::InvalidAction,
    ));

    runner.run(
        "nft_name",
        &stranger,
        "name",
        (),
        Ok(text("Test Position")),
        0,
    );
    runner.run("nft_symbol", &stranger, "symbol", (), Ok(text("TPOS")), 0);
    runner.run(
        "nft_supply",
        &stranger,
        "total_supply",
        (),
        Ok(xdr::ScVal::U32(2)),
        0,
    );
    runner.run(
        "nft_balance_present",
        &stranger,
        "balance",
        (&holder,),
        Ok(xdr::ScVal::U32(2)),
        0,
    );
    runner.run(
        "nft_balance_absent",
        &stranger,
        "balance",
        (&outsider,),
        Ok(xdr::ScVal::U32(0)),
        0,
    );
    runner.run(
        "nft_owner_present",
        &stranger,
        "owner_of",
        (1_u32,),
        Ok(xdr::ScVal::Address(xdr::ScAddress::Account(owner.clone()))),
        0,
    );
    runner.run(
        "nft_owner_missing",
        &stranger,
        "owner_of",
        (0_u32,),
        contract_error(200),
        0,
    );
    runner.run(
        "nft_owner_index_present",
        &stranger,
        "get_owner_token_id",
        (&holder, 0_u32),
        Ok(xdr::ScVal::U32(1)),
        0,
    );
    runner.run(
        "nft_owner_index_missing",
        &stranger,
        "get_owner_token_id",
        (&holder, 2_u32),
        contract_error(208),
        0,
    );
    runner.run(
        "nft_global_index_present",
        &stranger,
        "get_token_id",
        (1_u32,),
        Ok(xdr::ScVal::U32(2)),
        0,
    );
    runner.run(
        "nft_global_index_missing",
        &stranger,
        "get_token_id",
        (2_u32,),
        contract_error(209),
        0,
    );
    runner.run(
        "nft_uri_present",
        &stranger,
        "token_uri",
        (1_u32,),
        Ok(text("https://test/nft/1?isStatic=true&chain=STELLAR")),
        0,
    );
    runner.run(
        "nft_uri_missing",
        &stranger,
        "token_uri",
        (3_u32,),
        contract_error(200),
        0,
    );
    runner.run(
        "nft_renew",
        &stranger,
        "renew",
        (1_u32,),
        Ok(xdr::ScVal::Void),
        0,
    );
    runner.run(
        "nft_renew_missing",
        &stranger,
        "renew",
        (3_u32,),
        contract_error(200),
        0,
    );
    runner.run(
        "nft_approval_absent",
        &stranger,
        "get_approved",
        (1_u32,),
        Ok(xdr::ScVal::Void),
        0,
    );
    runner.run(
        "nft_approval_missing_token",
        &stranger,
        "get_approved",
        (3_u32,),
        contract_error(200),
        0,
    );
    runner.run(
        "nft_approval_unauthorized",
        &stranger,
        "approve",
        (&holder, &delegate, 1_u32, 150_u32),
        auth_error,
        0,
    );
    runner.run(
        "nft_approval_invalid_approver",
        &stranger,
        "approve",
        (&outsider, &delegate, 1_u32, 99_u32),
        contract_error(203),
        0,
    );
    runner.run(
        "nft_approval_expiry_past",
        &owner,
        "approve",
        (&holder, &delegate, 1_u32, 99_u32),
        contract_error(204),
        0,
    );
    runner.run(
        "nft_approval_grant",
        &owner,
        "approve",
        (&holder, &delegate, 1_u32, 100_u32),
        Ok(xdr::ScVal::Void),
        1,
    );
    runner.run(
        "nft_approval_active",
        &stranger,
        "get_approved",
        (1_u32,),
        Ok(xdr::ScVal::Address(xdr::ScAddress::Account(
            operator.clone(),
        ))),
        0,
    );
    runner.run(
        "nft_transfer_delegate_self",
        &operator,
        "transfer_from",
        (&delegate, &holder, &holder, 1_u32),
        Ok(xdr::ScVal::Void),
        1,
    );
    runner.run(
        "nft_transfer_approval_cleared",
        &stranger,
        "get_approved",
        (1_u32,),
        Ok(xdr::ScVal::Void),
        0,
    );
    runner.run(
        "nft_transfer_unapproved",
        &operator,
        "transfer_from",
        (&delegate, &holder, &outsider, 1_u32),
        contract_error(202),
        0,
    );
    runner.run(
        "nft_operator_absent",
        &stranger,
        "is_approved_for_all",
        (&holder, &delegate),
        Ok(xdr::ScVal::Bool(false)),
        0,
    );
    runner.run(
        "nft_operator_grant",
        &owner,
        "approve_for_all",
        (&holder, &delegate, 120_u32),
        Ok(xdr::ScVal::Void),
        1,
    );
    runner.run(
        "nft_operator_active",
        &stranger,
        "is_approved_for_all",
        (&holder, &delegate),
        Ok(xdr::ScVal::Bool(true)),
        0,
    );
    runner.run(
        "nft_transfer_operator",
        &operator,
        "transfer_from",
        (&delegate, &holder, &outsider, 1_u32),
        Ok(xdr::ScVal::Void),
        1,
    );
    runner.run(
        "nft_transfer_new_owner",
        &stranger,
        "owner_of",
        (1_u32,),
        Ok(xdr::ScVal::Address(xdr::ScAddress::Account(
            stranger.clone(),
        ))),
        0,
    );
    runner.run(
        "nft_transfer_swapped_source_tail",
        &stranger,
        "get_owner_token_id",
        (&holder, 0_u32),
        Ok(xdr::ScVal::U32(2)),
        0,
    );
    runner.run(
        "nft_operator_revoke",
        &owner,
        "approve_for_all",
        (&holder, &delegate, 0_u32),
        Ok(xdr::ScVal::Void),
        1,
    );
    runner.run(
        "nft_operator_revoked",
        &stranger,
        "is_approved_for_all",
        (&holder, &delegate),
        Ok(xdr::ScVal::Bool(false)),
        0,
    );
}
