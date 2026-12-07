use common::types::{AccountMeta, ControllerKey, SeizeMode};

use test_harness::{
    assert_contract_error, asset_payment_vec, errors, f64_to_i128, map_try_ok_unit,
    map_try_ok_value, usd_cents, usdc_preset, LendingTest, ALICE, BOB, HARNESS_SPOKE, LIQUIDATOR,
};

// --- identity & lifecycle -------------------------------------------------

#[test]
fn supply_mints_nft_with_token_id_equal_account_id() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    let account_id = t.account_id(ALICE);
    assert!(
        account_id >= 1,
        "id 0 is the create sentinel and is never minted"
    );
    assert_eq!(t.nft_owner_of(account_id), t.get_or_create_user(ALICE));
}

#[test]
fn supply_returns_the_last_mintable_nft_id_for_creation_and_top_up() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    let last = u32::MAX - 1;
    t.env.as_contract(&t.position_nft, || {
        // Fast-forward the OpenZeppelin sequential counter under test-only access.
        let counter = soroban_sdk::vec![&t.env, soroban_sdk::Symbol::new(&t.env, "TokenIdCounter")];
        t.env.storage().instance().set(&counter, &last);
    });
    t.supply(ALICE, "USDC", 1_000.0);
    let id = t.account_id(ALICE);
    assert_eq!(id, u64::from(last));
    let alice = t.get_or_create_user(ALICE);
    assert_eq!(t.nft_owner_of(id), alice);
    t.resolve_market("USDC")
        .token_admin
        .mint(&alice, &10_000_000);
    let assets = asset_payment_vec(&t.env, t.resolve_asset("USDC"), 10_000_000);
    assert_eq!(
        t.ctrl_client().supply(&alice, &id, &HARNESS_SPOKE, &assets),
        id
    );
}

#[test]
fn emptying_account_burns_nft_and_resupply_mints_fresh_id() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    let first_id = t.account_id(ALICE);
    t.withdraw_all(ALICE, "USDC");
    assert!(
        !t.try_nft_owner_of(first_id),
        "NFT must burn with the account"
    );
    assert!(
        !t.account_exists(first_id),
        "controller meta must die with the NFT -- meta-without-NFT must be unrepresentable \
         through public flows"
    );

    t.supply(ALICE, "USDC", 500.0);
    let second_id = t.account_id(ALICE);
    assert!(second_id > first_id, "ids are never reused");
}

// --- transfer semantics ---------------------------------------------------

#[test]
fn transfer_hands_full_control_to_new_owner() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    let account_id = t.account_id(ALICE);
    let attrs = t.get_account_attributes(ALICE);

    t.nft_transfer(ALICE, BOB, account_id);
    t.adopt_account(BOB, account_id, attrs.spoke_id, attrs.mode);

    assert_eq!(t.nft_owner_of(account_id), t.get_or_create_user(BOB));

    // New owner withdraws.
    t.withdraw(BOB, "USDC", 100.0);
    let bob_supply = t.supply_balance(BOB, "USDC");
    assert!(
        bob_supply <= 900.01,
        "new owner's withdraw must have reduced the transferred collateral, got {}",
        bob_supply
    );
}

#[test]
fn old_owner_is_rejected_after_transfer() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    let account_id = t.account_id(ALICE);
    t.nft_transfer(ALICE, BOB, account_id);

    // ALICE's registered account id still points at the transferred account.
    // An owner-gated withdraw must now fail NotAuthorized.
    let raw = f64_to_i128(100.0, t.resolve_market("USDC").decimals);
    let result = t.try_withdraw_raw(ALICE, "USDC", raw);
    assert_contract_error(result, errors::NOT_AUTHORIZED);
}

#[test]
fn transfer_revokes_old_owners_delegates() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    let account_id = t.account_id(ALICE);
    t.enable_delegate(ALICE, "MANAGER", account_id);

    t.nft_transfer(ALICE, BOB, account_id);

    // The manager's grant was stamped by ALICE. With BOB as owner, it no longer applies.
    let result = t.try_borrow_as_to("MANAGER", account_id, "USDC", 10.0, "MANAGER");
    assert_contract_error(result, errors::NOT_AUTHORIZED);
}

#[test]
fn new_owner_grant_overwrites_stale_grant() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    let account_id = t.account_id(ALICE);
    let attrs = t.get_account_attributes(ALICE);
    t.enable_delegate(ALICE, "MANAGER", account_id);
    t.nft_transfer(ALICE, BOB, account_id);
    t.adopt_account(BOB, account_id, attrs.spoke_id, attrs.mode);

    // BOB re-grants; the stale ALICE grant is overwritten wholesale.
    t.enable_delegate(BOB, "MANAGER", account_id);
    t.borrow_as_to("MANAGER", account_id, "USDC", 10.0, BOB); // must succeed now

    assert!(
        t.borrow_balance_for(BOB, account_id, "USDC") > 9.0,
        "manager's borrow-as-to-BOB under the fresh grant must have landed"
    );
}

#[test]
fn debt_travels_with_the_token() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    t.borrow(ALICE, "USDC", 200.0);
    let account_id = t.account_id(ALICE);
    let attrs = t.get_account_attributes(ALICE);

    t.nft_transfer(ALICE, BOB, account_id);
    t.adopt_account(BOB, account_id, attrs.spoke_id, attrs.mode);

    // BOB repays the debt he acquired and can then withdraw the collateral.
    t.repay(BOB, "USDC", 250.0);
    t.withdraw_all(BOB, "USDC");
    assert!(!t.try_nft_owner_of(account_id));
}

// --- guards & boundaries --------------------------------------------------

#[test]
fn unknown_and_unmintable_account_ids_are_account_not_found() {
    // Calls the controller directly. The test-harness `supply_to` helpers resolve
    // the spoke through `get_account_attributes`, which fails with
    // `AccountNotInMarket` for an unknown id before `supply` runs.
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);

    let alice_addr = t.get_or_create_user(ALICE);
    let asset_addr = t.resolve_asset("USDC");
    let live_id = t.account_id(ALICE);
    let aliases = [
        (1u64 << 32) + live_id,
        (u64::from(u32::MAX) << 32) + live_id,
    ];
    t.env.as_contract(&t.controller, || {
        let storage = t.env.storage().persistent();
        let meta: AccountMeta = storage
            .get(&ControllerKey::AccountMeta(live_id))
            .expect("live account metadata");
        for alias in aliases {
            storage.set(&ControllerKey::AccountMeta(alias), &meta);
        }
    });

    for bad_id in [9_999u64, u64::from(u32::MAX) + 1, aliases[0], aliases[1]] {
        let assets = asset_payment_vec(&t.env, asset_addr.clone(), 10_000_000i128);
        let result = map_try_ok_value(t.ctrl_client().try_supply(
            &alice_addr,
            &bad_id,
            &HARNESS_SPOKE,
            &assets,
        ));
        assert_contract_error(result, errors::ACCOUNT_NOT_FOUND);
    }
}

#[test]
fn self_liquidation_is_allowed() {
    // NFT variant of liquidation.rs's `test_self_liquidation_allowed`: the
    // account is transferred to BOB, who then liquidates it as its new owner.
    let mut t = LendingTest::new().standard_two_asset().build();

    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "ETH", 3.0);
    let account_id = t.account_id(ALICE);
    let attrs = t.get_account_attributes(ALICE);
    t.set_price("USDC", usd_cents(50));
    t.assert_liquidatable(ALICE);

    t.nft_transfer(ALICE, BOB, account_id);
    t.adopt_account(BOB, account_id, attrs.spoke_id, attrs.mode);

    t.liquidate(BOB, BOB, "ETH", 0.5);

    assert!(
        t.borrow_balance(BOB, "ETH") < 3.0,
        "self-liquidation as the NFT's new owner must reduce the account's own debt"
    );
}

#[test]
fn underwater_position_transfers_freely_and_stays_liquidatable() {
    // The setup is the same unhealthy position as in liquidation.rs. The account is
    // transferred but never adopted into a test-harness user's bookkeeping. Then
    // a third party liquidates it, keyed directly by account_id. Owner
    // identity is irrelevant to solvency checks.
    let mut t = LendingTest::new().standard_two_asset().build();

    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "ETH", 3.0);
    let account_id = t.account_id(ALICE);
    t.set_price("USDC", usd_cents(50));
    t.assert_liquidatable(ALICE);

    t.nft_transfer(ALICE, BOB, account_id);
    assert_eq!(t.nft_owner_of(account_id), t.get_or_create_user(BOB));

    let debt_before = t.borrow_balance_for(BOB, account_id, "ETH");

    let liquidator_addr = t.get_or_create_user(LIQUIDATOR);
    let eth_decimals = t.resolve_market("ETH").decimals;
    let eth_asset = t.resolve_asset("ETH");
    let raw_amount = f64_to_i128(0.5, eth_decimals);
    t.resolve_market("ETH")
        .token_admin
        .mint(&liquidator_addr, &raw_amount);

    let ctrl = t.ctrl_client();
    let payments = asset_payment_vec(&t.env, eth_asset, raw_amount);
    ctrl.liquidate(
        &liquidator_addr,
        &account_id,
        &payments,
        &SeizeMode::Transfer,
    );

    assert!(
        t.borrow_balance_for(BOB, account_id, "ETH") < debt_before,
        "third-party liquidation keyed by account_id must reduce debt regardless of NFT owner"
    );
}

#[test]
fn deploy_position_nft_is_set_once() {
    let t = LendingTest::new().with_market(usdc_preset()).build();
    // The builder already deployed it. A second deploy must reject.
    let ctrl = t.ctrl_client();
    let result = ctrl.try_deploy_position_nft(
        &t.position_nft_wasm_hash,
        &soroban_sdk::String::from_str(&t.env, "u"),
        &soroban_sdk::String::from_str(&t.env, "n"),
        &soroban_sdk::String::from_str(&t.env, "s"),
    );
    let mapped: Result<soroban_sdk::Address, soroban_sdk::Error> = match result {
        Ok(res) => res.map_err(|e| e.into()),
        Err(e) => Err(e.expect("expected contract error, got InvokeError")),
    };
    assert_contract_error(mapped, errors::POSITION_NFT_ALREADY_DEPLOYED);
}

#[test]
fn renew_account_follows_current_owner() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    let account_id = t.account_id(ALICE);
    t.nft_transfer(ALICE, BOB, account_id);

    let alice = t.get_or_create_user(ALICE);
    let bob = t.get_or_create_user(BOB);

    let result = t.ctrl_client().try_renew_account(&alice, &account_id);
    let mapped: Result<(), soroban_sdk::Error> = map_try_ok_unit(result);
    assert_contract_error(mapped, errors::ACCOUNT_NOT_IN_MARKET);

    t.ctrl_client().renew_account(&bob, &account_id); // succeeds
}

// --- bad-debt socialization burns the NFT ---------------------------------
//
// Every account-deletion path must burn the position NFT, or a live,
// transferable token survives its account forever (ids are never reused and
// burn is controller-only). The emptied-account path is pinned above. These
// three pin the bad-debt socialization paths.

#[test]
fn liquidation_dust_socialization_burns_nft() {
    let mut t = LendingTest::new().standard_two_asset().build();

    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 100.0);
    t.borrow(ALICE, "ETH", 0.03);
    let account_id = t.account_id(ALICE);

    t.set_price("USDC", usd_cents(1));
    t.liquidate(LIQUIDATOR, ALICE, "ETH", 0.001);

    t.assert_no_positions(ALICE);
    assert!(
        !t.try_nft_owner_of(account_id),
        "in-liquidation dust socialization must burn the position NFT"
    );
    assert!(!t.account_exists(account_id));
}

#[test]
fn clean_bad_debt_burns_nft() {
    let mut t = LendingTest::new().standard_two_asset().build();

    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 8.0);
    t.borrow(ALICE, "ETH", 0.002);
    let account_id = t.account_id(ALICE);

    t.set_price("USDC", usd_cents(5));
    t.clean_bad_debt_by_id(account_id);

    t.assert_no_positions(ALICE);
    assert!(
        !t.try_nft_owner_of(account_id),
        "permissionless clean_bad_debt must burn the position NFT"
    );
    assert!(!t.account_exists(account_id));
}

#[test]
fn force_socialize_bad_debt_burns_nft() {
    let mut t = LendingTest::new().standard_two_asset().build();

    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 100.0);
    t.borrow(ALICE, "ETH", 0.02);
    let account_id = t.account_id(ALICE);

    // Above the $5 dust gate, clean refuses and only the owner path socializes.
    t.set_price("USDC", usd_cents(30));
    assert_contract_error(
        t.try_clean_bad_debt_by_id(account_id),
        errors::CANNOT_CLEAN_BAD_DEBT,
    );
    t.force_socialize_bad_debt_by_id(account_id);

    t.assert_no_positions(ALICE);
    assert!(
        !t.try_nft_owner_of(account_id),
        "force_socialize_bad_debt must burn the position NFT"
    );
    assert!(!t.account_exists(account_id));
}

// --- upgrade --------------------------------------------------------------

/// The owner-gated upgrade path, end to end:
/// `Controller::upgrade_position_nft`, then `markets::upgrade_position_nft`, then
/// `nft_upgrade_call`, then the NFT's own `upgrade`. Live ownership survives the
/// upgrade. The controller resolves every account owner through `owner_of`.
#[test]
fn upgrading_the_position_nft_preserves_live_ownership() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    t.supply(BOB, "USDC", 500.0);

    let alice_id = t.account_id(ALICE);
    let bob_id = t.account_id(BOB);
    let alice_owner = t.nft_owner_of(alice_id);
    let bob_owner = t.nft_owner_of(bob_id);
    assert_ne!(alice_id, bob_id);

    // The same bytecode the test harness deployed. A no-op upgrade still exercises
    // the full call chain and the NFT's own upgrade guard, and it needs no
    // second built contract.
    let hash = t.position_nft_wasm_hash.clone();
    t.ctrl_client().upgrade_position_nft(&hash);

    assert_eq!(
        t.nft_owner_of(alice_id),
        alice_owner,
        "an upgrade must not move ownership"
    );
    assert_eq!(t.nft_owner_of(bob_id), bob_owner);

    // And the account keeps working through the controller afterwards.
    t.supply(ALICE, "USDC", 250.0);
    assert_eq!(t.account_id(ALICE), alice_id, "no fresh account was minted");
    assert_eq!(t.nft_owner_of(alice_id), alice_owner);
}

/// An upgrade to a hash that was never uploaded reverts. Only the NFT can reject
/// that hash, so the revert proves the controller reaches `nft_upgrade_call`. A
/// same-hash upgrade cannot prove that.
#[test]
fn upgrading_the_position_nft_to_an_unknown_hash_reverts() {
    let mut t = LendingTest::new().with_market(usdc_preset()).build();
    t.supply(ALICE, "USDC", 1_000.0);
    let account_id = t.account_id(ALICE);
    let owner = t.nft_owner_of(account_id);

    let bogus = soroban_sdk::BytesN::from_array(&t.env, &[0x5a; 32]);
    assert!(
        t.ctrl_client().try_upgrade_position_nft(&bogus).is_err(),
        "an unuploaded wasm hash must not be accepted"
    );

    // The failed upgrade left the NFT intact rather than half-applied.
    assert_eq!(t.nft_owner_of(account_id), owner);
}
