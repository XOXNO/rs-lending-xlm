use common::{errors::GenericError, types::HubAssetKey};
use soroban_sdk::{testutils::MockAuthInvoke, xdr, Error, IntoVal, Val, Vec};
use test_harness::{
    wasm::linked_wasm::{
        account, address, committed_events, event_cursor, invoke_source_account, ledger,
        replace_executable,
    },
    LendingTest, HARNESS_SPOKE,
};

#[test]
fn supply_enforcing_host_function_decodes_before_source_account() {
    use soroban_env_host::{budget::Budget, e2e_invoke::invoke_host_function, LedgerInfo};
    use xdr::{ContractCostType, Limits, ScErrorCode, ScErrorType, WriteXdr};

    let payment = xdr::ScVal::Vec(Some(xdr::ScVec(
        vec![
            xdr::ScVal::U32(7),
            xdr::ScVal::I128(xdr::Int128Parts { hi: 0, lo: 11 }),
        ]
        .try_into()
        .unwrap(),
    )));
    let invocation = xdr::HostFunction::InvokeContract(xdr::InvokeContractArgs {
        contract_address: xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([71; 32]))),
        function_name: xdr::ScSymbol("supply".try_into().unwrap()),
        args: vec![
            xdr::ScVal::Address(xdr::ScAddress::Account(account(7))),
            xdr::ScVal::U64(1 << 60),
            xdr::ScVal::U32(3),
            xdr::ScVal::Vec(Some(xdr::ScVec(vec![payment].try_into().unwrap()))),
        ]
        .try_into()
        .unwrap(),
    })
    .to_xdr(Limits::none())
    .unwrap();
    // Discriminants, contract id, and XDR string framing.
    assert_eq!(&invocation[..8], &[0, 0, 0, 0, 0, 0, 0, 1]);
    assert_eq!(&invocation[8..40], &[71; 32]);
    assert_eq!(&invocation[40..52], b"\0\0\0\x06supply\0\0");
    assert_eq!(&invocation[52..56], &4_u32.to_be_bytes());

    let resources = [0; 20]; // Empty footprint and three resource limits.
    let invalid_source = [0, 0, 0, 1]; // Unknown public-key discriminant.
    let invoke_with_budget = |budget: &Budget, encoded: &[u8], source_reached| {
        let failure = invoke_host_function(
            budget,
            false,
            encoded,
            &resources[..],
            &[],
            &invalid_source[..],
            std::iter::empty(),
            LedgerInfo {
                protocol_version: 28,
                sequence_number: 1,
                min_persistent_entry_ttl: 1,
                ..Default::default()
            },
            std::iter::empty(),
            &[0; 32],
            &mut std::vec::Vec::new(),
            None,
            None,
        )
        .err()
        .expect("reject before dispatch");
        let tracker = budget.get_tracker(ContractCostType::ValDeser).unwrap();
        assert_eq!(tracker.iterations, if source_reached { 3 } else { 2 });
        assert_eq!(
            tracker.inputs,
            Some((resources.len() + encoded.len() + if source_reached { 4 } else { 0 }) as u64)
        );
        failure.error
    };
    let invoke = |encoded: &[u8], source_reached| {
        invoke_with_budget(&Budget::default(), encoded, source_reached)
    };
    let invalid_input = Error::from_type_and_code(ScErrorType::Value, ScErrorCode::InvalidInput);
    let exceeded = Error::from_type_and_code(ScErrorType::Context, ScErrorCode::ExceededLimit);
    assert_eq!(invoke(&invocation, true), invalid_input);
    assert_eq!(invoke(&invocation[..invocation.len() - 1], false), exceeded);
    let mut invalid_padding = invocation.clone();
    invalid_padding[51] = 1;
    assert_eq!(invoke(&invalid_padding, false), invalid_input);
    // The empty invocation pays the fixed deserialize cost and fails on
    // its first read. A larger invocation reaches the same charge but
    // exhausts this CPU budget before the reader can report bad padding.
    let baseline = Budget::default();
    assert_eq!(invoke_with_budget(&baseline, &[], false), exceeded);
    let limited = Budget::default();
    limited
        .reset_limits(baseline.get_cpu_insns_consumed().unwrap(), u64::MAX)
        .unwrap();
    assert_eq!(
        invoke_with_budget(&limited, &invalid_padding, false),
        Error::from_type_and_code(ScErrorType::Budget, ScErrorCode::ExceededLimit)
    );
    let mut trailing = invocation;
    trailing.push(0);
    assert_eq!(invoke(&trailing, false), invalid_input);
}

#[test]
fn supply_enforcing_storage_prefix_preserves_first_error() {
    use soroban_env_host::{budget::Budget, e2e_invoke::invoke_host_function, LedgerInfo};
    use xdr::{ContractCostType, Limits, ReadXdr, ScErrorCode, ScErrorType, WriteXdr};

    let resources = xdr::SorobanResources {
        footprint: xdr::LedgerFootprint {
            read_only: vec![
                xdr::LedgerKey::Account(xdr::LedgerKeyAccount {
                    account_id: account(71),
                }),
                xdr::LedgerKey::ContractCode(xdr::LedgerKeyContractCode {
                    hash: xdr::Hash([71; 32]),
                }),
            ]
            .try_into()
            .unwrap(),
            read_write: vec![
                xdr::LedgerKey::Trustline(xdr::LedgerKeyTrustLine {
                    account_id: account(71),
                    asset: xdr::TrustLineAsset::Native,
                }),
                xdr::LedgerKey::ContractData(xdr::LedgerKeyContractData {
                    contract: xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([71; 32]))),
                    key: xdr::ScVal::LedgerKeyContractInstance,
                    durability: xdr::ContractDataDurability::Persistent,
                }),
            ]
            .try_into()
            .unwrap(),
        },
        instructions: 8,
        disk_read_bytes: 9,
        write_bytes: 10,
    }
    .to_xdr(Limits::none())
    .unwrap();

    // Same mixed footprint encoded by the Soroban Lean resource decoder check.
    let words = |words: &[u32]| {
        words
            .iter()
            .flat_map(|word| word.to_be_bytes())
            .collect::<std::vec::Vec<_>>()
    };
    let hash = &[71; 32];
    let expected = [
        words(&[2, 0, 0]).as_slice(),
        hash,
        words(&[7]).as_slice(),
        hash,
        words(&[2, 1, 0]).as_slice(),
        hash,
        words(&[0, 6, 1]).as_slice(),
        hash,
        words(&[20, 1, 8, 9, 10]).as_slice(),
    ]
    .concat();
    assert_eq!(resources, expected);

    let invoke_with_budget =
        |budget: &Budget, minimum_ttl, encoded_resources: &[u8], restored_indices: &[u32]| {
            let mut diagnostics = std::vec::Vec::new();
            // The declared account has no submitted row. A valid deadline
            // reaches that count error before decoding the invocation.
            let error = invoke_host_function(
                budget,
                false,
                &[][..],
                encoded_resources,
                restored_indices,
                &[][..],
                std::iter::empty(),
                LedgerInfo {
                    protocol_version: 28,
                    sequence_number: u32::MAX - 1,
                    min_persistent_entry_ttl: minimum_ttl,
                    ..Default::default()
                },
                std::iter::empty(),
                &[0; 32],
                &mut diagnostics,
                None,
                None,
            )
            .err()
            .expect("reject before SDK execution")
            .error;
            let decode = budget.get_tracker(ContractCostType::ValDeser).unwrap();
            assert_eq!(decode.iterations, 1);
            assert_eq!(decode.inputs, Some(encoded_resources.len() as u64));
            (
                error,
                budget.get_cpu_insns_consumed().unwrap(),
                budget.get_mem_bytes_consumed().unwrap(),
                budget.get_tracker(ContractCostType::MemCpy).unwrap(),
            )
        };
    let invoke = |minimum_ttl, encoded_resources: &[u8], restored_indices: &[u32]| {
        invoke_with_budget(
            &Budget::default(),
            minimum_ttl,
            encoded_resources,
            restored_indices,
        )
    };

    let (fits, fit_cpu, fit_mem, _) = invoke(2, &resources, &[]);
    let (overflows, overflow_cpu, overflow_mem, _) = invoke(3, &resources, &[]);
    assert_eq!(
        fits,
        Error::from_type_and_code(ScErrorType::Storage, ScErrorCode::InternalError)
    );
    assert_eq!(
        overflows,
        Error::from_type_and_code(ScErrorType::Context, ScErrorCode::InternalError)
    );
    assert_eq!((fit_cpu, fit_mem), (overflow_cpu, overflow_mem));

    // Index two is outside the two-key read-write footprint.
    let (restored, restored_cpu, restored_mem, rejected_copy) = invoke(3, &resources, &[2]);
    assert_eq!(
        restored,
        Error::from_type_and_code(ScErrorType::Storage, ScErrorCode::InternalError)
    );
    assert!(restored_cpu < overflow_cpu);
    assert!(restored_mem < overflow_mem);

    let (late, late_cpu, late_mem, fixed_copy) = invoke(3, &resources, &[0, 2]);
    assert_eq!(late, restored);
    assert!(late_cpu > restored_cpu && late_mem > restored_mem);
    // The full LedgerKey header, followed by five 24-byte map copies.
    assert_eq!(fixed_copy.iterations - rejected_copy.iterations, 6);
    assert_eq!(
        fixed_copy.inputs.unwrap() - rejected_copy.inputs.unwrap(),
        152 + 5 * 24
    );

    let limited = Budget::default();
    limited.reset_limits(restored_cpu, u64::MAX).unwrap();
    let (exhausted, _, _, exhausted_copy) = invoke_with_budget(&limited, 3, &resources, &[0, 2]);
    assert_eq!(
        exhausted,
        Error::from_type_and_code(ScErrorType::Budget, ScErrorCode::ExceededLimit)
    );
    assert_eq!(exhausted_copy.iterations - rejected_copy.iterations, 1);
    assert_eq!(
        exhausted_copy.inputs.unwrap() - rejected_copy.inputs.unwrap(),
        152
    );

    let (marker_error, _, _, marker_copy) = invoke(3, &resources, &[1, 2]);
    assert_eq!(marker_error, restored);
    assert_eq!(marker_copy, fixed_copy);

    let mut symbol_resources = xdr::SorobanResources::from_xdr(&resources, Limits::none()).unwrap();
    let mut keys = symbol_resources.footprint.read_write.to_vec();
    let xdr::LedgerKey::ContractData(data) = &mut keys[1] else {
        unreachable!("second read-write key is ContractData")
    };
    data.key = xdr::ScVal::Symbol(xdr::ScSymbol("abc".try_into().unwrap()));
    symbol_resources.footprint.read_write = keys.try_into().unwrap();
    let encoded = symbol_resources.to_xdr(Limits::none()).unwrap();
    let (symbol_error, _, _, symbol_copy) = invoke(3, &encoded, &[1, 2]);
    assert_eq!(symbol_error, restored);
    assert_eq!(symbol_copy.iterations - marker_copy.iterations, 1);
    assert_eq!(symbol_copy.inputs.unwrap() - marker_copy.inputs.unwrap(), 3);

    let (malformed, malformed_cpu, _, _) = invoke(3, &resources[..resources.len() - 1], &[2]);
    assert_eq!(
        malformed,
        Error::from_type_and_code(ScErrorType::Context, ScErrorCode::ExceededLimit)
    );
    assert!(malformed_cpu <= restored_cpu);

    let trailing = [resources.as_slice(), &[0; 4]].concat();
    let (malformed, _, _, _) = invoke(3, &trailing, &[2]);
    assert_eq!(
        malformed,
        Error::from_type_and_code(ScErrorType::Value, ScErrorCode::InvalidInput)
    );
}

#[test]
fn supply_host_setup_meters_xdr_before_seed_and_dispatch() {
    use soroban_env_host::{budget::Budget, e2e_invoke::invoke_host_function, LedgerInfo};
    use xdr::{ContractCostType, Limits, ScErrorCode, ScErrorType, WriteXdr};

    let resources = xdr::SorobanResources {
        footprint: Default::default(),
        instructions: 0,
        disk_read_bytes: 0,
        write_bytes: 0,
    }
    .to_xdr(Limits::none())
    .unwrap();
    let function = xdr::HostFunction::InvokeContract(xdr::InvokeContractArgs {
        contract_address: xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([71; 32]))),
        function_name: "supply".try_into().unwrap(),
        args: Default::default(),
    })
    .to_xdr(Limits::none())
    .unwrap();
    let source = account(72).to_xdr(Limits::none()).unwrap();

    let invoke_with_budget =
        |budget: &Budget, auth: &[&[u8]], function: &[u8], source: &[u8], seed: &[u8]| {
            let error = invoke_host_function(
                budget,
                false,
                function,
                resources.as_slice(),
                &[],
                source,
                auth.iter().copied(),
                LedgerInfo {
                    protocol_version: 28,
                    sequence_number: 1,
                    min_persistent_entry_ttl: 1,
                    ..Default::default()
                },
                std::iter::empty(),
                seed,
                &mut std::vec::Vec::new(),
                None,
                None,
            )
            .and_then(|result| result.encoded_invoke_result)
            .expect_err("the fixture has no declared contract instance")
            .error;
            (
                error,
                budget.get_tracker(ContractCostType::ValDeser).unwrap(),
                budget.get_tracker(ContractCostType::MemCpy).unwrap(),
                budget
                    .get_tracker(ContractCostType::ComputeSha256Hash)
                    .unwrap(),
                budget.get_cpu_insns_consumed().unwrap(),
            )
        };

    let invoke = |auth: &[&[u8]], function: &[u8], source: &[u8], seed: &[u8]| {
        invoke_with_budget(&Budget::default(), auth, function, source, seed)
    };

    let xdr_limit = Error::from_type_and_code(ScErrorType::Context, ScErrorCode::ExceededLimit);
    let (auth_error, auth_decode, auth_copy, _, _) = invoke(&[&[0]], &[], &[], &[]);
    let (function_error, function_decode, function_copy, _, _) = invoke(&[], &[], &[], &[]);
    assert_eq!(auth_error, xdr_limit);
    assert_eq!(function_error, xdr_limit);
    assert_eq!(auth_decode.iterations, 2);
    assert_eq!(auth_decode.inputs, Some((resources.len() + 1) as u64));
    assert_eq!(function_decode.iterations, 2);
    assert_eq!(function_decode.inputs, Some(resources.len() as u64));
    assert_eq!(function_copy.inputs, Some(24 + 40));
    assert_eq!(auth_copy.iterations, function_copy.iterations);
    assert_eq!(
        auth_copy.inputs.unwrap() - function_copy.inputs.unwrap(),
        400
    );

    let authorized_call = |id, name: &str, args: std::vec::Vec<xdr::ScVal>| {
        xdr::SorobanAuthorizedFunction::ContractFn(xdr::InvokeContractArgs {
            contract_address: xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([id; 32]))),
            function_name: name.try_into().unwrap(),
            args: args.try_into().unwrap(),
        })
    };
    let root = xdr::SorobanAuthorizedInvocation {
        function: authorized_call(71, "supply", vec![]),
        sub_invocations: vec![xdr::SorobanAuthorizedInvocation {
            function: authorized_call(72, "transfer", vec![xdr::ScVal::U32(11)]),
            sub_invocations: Default::default(),
        }]
        .try_into()
        .unwrap(),
    };
    let signed = xdr::SorobanAddressCredentials {
        address: xdr::ScAddress::Account(account(7)),
        nonce: -17,
        signature_expiration_ledger: 52,
        signature: xdr::ScVal::Bytes(xdr::ScBytes(b"fixture".to_vec().try_into().unwrap())),
    };
    for credentials in [
        xdr::SorobanCredentials::SourceAccount,
        xdr::SorobanCredentials::Address(signed.clone()),
        xdr::SorobanCredentials::AddressV2(signed),
    ] {
        let mut encoded = xdr::SorobanAuthorizationEntry {
            credentials,
            root_invocation: root.clone(),
        }
        .to_xdr(Limits::none())
        .unwrap();
        let (failure, decoded, _, _, _) = invoke(&[&encoded], &[], &[], &[]);
        // The authorized tree parses, then the empty HostFunction hits the XDR limit.
        assert_eq!(failure, xdr_limit);
        assert_eq!(decoded.iterations, 3);
        assert_eq!(
            decoded.inputs,
            Some((resources.len() + encoded.len()) as u64)
        );

        let mut malformed_source = source.clone();
        malformed_source[3] = 1;
        let (failure, _, source_copy, _, source_cpu) =
            invoke(&[&encoded], &function, &malformed_source, &[]);
        assert_eq!(
            failure,
            Error::from_type_and_code(ScErrorType::Value, ScErrorCode::InvalidInput)
        );
        let manager_limited = Budget::default();
        manager_limited.reset_limits(source_cpu, u64::MAX).unwrap();
        let (failure, _, manager_copy, hash, _) =
            invoke_with_budget(&manager_limited, &[&encoded], &function, &source, &[]);
        assert_eq!(
            failure,
            Error::from_type_and_code(ScErrorType::Budget, ScErrorCode::ExceededLimit)
        );
        assert_eq!(manager_copy.iterations, source_copy.iterations + 1);
        assert_eq!(
            manager_copy.inputs.unwrap() - source_copy.inputs.unwrap(),
            24
        );
        assert_eq!(hash.iterations, 0);

        encoded.push(0);
        let (failure, decoded, _, _, _) = invoke(&[&encoded], &[], &[], &[]);
        assert_eq!(
            failure,
            Error::from_type_and_code(ScErrorType::Value, ScErrorCode::InvalidInput)
        );
        assert_eq!(decoded.iterations, 2);
    }

    let (source_error, source_decode, _, _, _) = invoke(&[], &function, &[], &[]);
    assert_eq!(source_error, xdr_limit);
    assert_eq!(source_decode.iterations, 3);
    assert_eq!(
        source_decode.inputs,
        Some((resources.len() + function.len()) as u64)
    );

    let (seed_error, seed_decode, _, no_hash, before_hash_cpu) =
        invoke(&[], &function, &source, &[0; 31]);
    assert_eq!(
        seed_error,
        Error::from_type_and_code(ScErrorType::Context, ScErrorCode::InternalError)
    );
    assert_eq!(seed_decode.iterations, 3);
    assert_eq!(
        seed_decode.inputs,
        Some((resources.len() + function.len() + source.len()) as u64)
    );
    assert_eq!(no_hash.iterations, 0);

    let limited = Budget::default();
    limited.reset_limits(before_hash_cpu, u64::MAX).unwrap();
    let (hash_error, charged_decode, _, attempted, _) =
        invoke_with_budget(&limited, &[], &function, &source, &[0; 32]);
    assert_eq!(
        hash_error,
        Error::from_type_and_code(ScErrorType::Budget, ScErrorCode::ExceededLimit)
    );
    assert_eq!(charged_decode, seed_decode);
    assert_eq!(attempted.iterations, 2);
    assert_eq!(attempted.inputs, Some(128));

    let (dispatch_error, dispatch_decode, _, hash, _) = invoke(&[], &function, &source, &[0; 32]);
    assert_eq!(
        dispatch_error,
        Error::from_type_and_code(ScErrorType::Storage, ScErrorCode::ExceededLimit)
    );
    assert_eq!(dispatch_decode, seed_decode);
    assert_eq!(hash.iterations, 2);
    assert_eq!(hash.inputs, Some(128));
}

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

    test_harness::wasm::linked_wasm::assert_source_account_fuel_rollback(
        env, &source, &invocation,
    );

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
        invoke_source_account(env, &caller, invocation.clone()),
        Err(Error::from_contract_error(
            GenericError::InvalidPayments as u32
        ))
    );
    assert_eq!(ledger(env), before);
    assert!(committed_events(env, cursor).0.is_empty());

    let asset = test_harness::hub_asset(fixture.resolve_asset("USDC"));
    let zero: Val = (asset, 0i128).into_val(env);
    let malformed: Val = 7u32.into_val(env);
    for (payments, error) in [
        (
            [zero, malformed],
            Error::from_contract_error(GenericError::AmountMustBePositive as u32),
        ),
        (
            [malformed, zero],
            Error::from_type_and_code(xdr::ScErrorType::WasmVm, xdr::ScErrorCode::InvalidAction),
        ),
    ] {
        let invocation: xdr::SorobanAuthorizedInvocation = (&MockAuthInvoke {
            contract: controller,
            fn_name: "supply",
            args: (
                address(env, &caller),
                0u64,
                HARNESS_SPOKE,
                Vec::from_array(env, payments),
            )
                .into_val(env),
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
            )),
        );
        assert_eq!(invoke_source_account(env, &caller, invocation), Err(error));
        assert_eq!(ledger(env), before);
        assert!(committed_events(env, cursor).0.is_empty());
    }

    #[soroban_sdk::contracttype]
    enum SessionKey {
        FlashLoanOngoing,
    }
    env.as_contract(controller, || {
        env.storage()
            .temporary()
            .set(&SessionKey::FlashLoanOngoing, &true);
    });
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
            common::errors::FlashLoanError::FlashLoanOngoing as u32
        ))
    );
    assert_eq!(ledger(env), before);
    assert!(committed_events(env, cursor).0.is_empty());
}

#[test]
#[ignore = "requires pinned Controller, Pool and Position NFT release Wasm"]
fn signed_supply_restores_nonce_on_late_rejection_then_commits() {
    use ed25519_dalek::{Signer, SigningKey};
    use soroban_sdk::{Bytes, Map, Symbol, TryIntoVal};
    use std::rc::Rc;
    use test_harness::{
        env_from_ledger_snapshot, errors, hub_asset, wasm::linked_wasm::seed_trustline,
    };
    use xdr::WriteXdr;

    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    let cash = fixture.resolve_asset("USDC");
    let listing = fixture
        .ctrl_client()
        .get_spoke_asset(&HARNESS_SPOKE, &hub_asset(cash.clone()));
    fixture.edit_asset_in_spoke_caps(
        "USDC",
        HARNESS_SPOKE,
        listing.is_collateralizable,
        listing.is_borrowable,
        listing.loan_to_value,
        listing.liquidation_threshold,
        listing.liquidation_bonus,
        3,
        listing.borrow_cap,
    );
    for (contract, filename) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
    ] {
        replace_executable(setup, contract, filename);
    }

    let signer = SigningKey::from_bytes(&[74; 32]);
    let public_key = signer.verifying_key().to_bytes();
    let account = xdr::AccountId(xdr::PublicKey::PublicKeyTypeEd25519(xdr::Uint256(
        public_key,
    )));
    setup
        .host()
        .add_ledger_entry(
            &Rc::new(xdr::LedgerKey::Account(xdr::LedgerKeyAccount {
                account_id: account.clone(),
            })),
            &Rc::new(xdr::LedgerEntry {
                last_modified_ledger_seq: 0,
                data: xdr::LedgerEntryData::Account(xdr::AccountEntry {
                    account_id: account.clone(),
                    balance: 0,
                    seq_num: xdr::SequenceNumber(0),
                    num_sub_entries: 0,
                    inflation_dest: None,
                    flags: 0,
                    home_domain: Default::default(),
                    thresholds: xdr::Thresholds([1; 4]),
                    signers: Default::default(),
                    ext: xdr::AccountEntryExt::V0,
                }),
                ext: xdr::LedgerEntryExt::V0,
            }),
            None,
        )
        .unwrap();
    seed_trustline(setup, &cash, &account, 10);

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    env.cost_estimate().disable_resource_limits();
    env.cost_estimate().budget().reset_unlimited();
    let rebind =
        |addr: &soroban_sdk::Address| xdr::ScAddress::from(addr).try_into_val(&env).unwrap();
    let controller = rebind(&fixture.controller);
    let pool = rebind(&pool);
    let cash: soroban_sdk::Address = rebind(&cash);
    let payer = address(&env, &account);
    let nonce = 407;
    let expiration = env.ledger().sequence() + 100;
    let payer_xdr = xdr::ScAddress::Account(account);
    let nonce_key = xdr::LedgerKey::ContractData(xdr::LedgerKeyContractData {
        contract: payer_xdr.clone(),
        key: xdr::ScVal::LedgerKeyNonce(xdr::ScNonceKey { nonce }),
        durability: xdr::ContractDataDurability::Temporary,
    });
    let invoke = |amount: i128| {
        let transfer = MockAuthInvoke {
            contract: &cash,
            fn_name: "transfer",
            args: (payer.clone(), pool.clone(), amount).into_val(&env),
            sub_invokes: &[],
        };
        let root: xdr::SorobanAuthorizedInvocation = (&MockAuthInvoke {
            contract: &controller,
            fn_name: "supply",
            args: (
                payer.clone(),
                0u64,
                HARNESS_SPOKE,
                Vec::from_array(&env, [(hub_asset(cash.clone()), amount)]),
            )
                .into_val(&env),
            sub_invokes: &[transfer],
        })
            .into();
        let payload =
            xdr::HashIdPreimage::SorobanAuthorization(xdr::HashIdPreimageSorobanAuthorization {
                network_id: xdr::Hash(env.ledger().network_id().to_array()),
                nonce,
                signature_expiration_ledger: expiration,
                invocation: root.clone(),
            })
            .to_xdr(xdr::Limits::none())
            .unwrap();
        let digest = env.crypto().sha256(&Bytes::from_slice(&env, &payload));
        let signature = signer.sign(&digest.to_array()).to_bytes();
        let fields = Map::from_array(
            &env,
            [
                (
                    Symbol::new(&env, "public_key"),
                    Bytes::from_slice(&env, &public_key),
                ),
                (
                    Symbol::new(&env, "signature"),
                    Bytes::from_slice(&env, &signature),
                ),
            ],
        );
        let signatures: Val = Vec::from_array(&env, [fields]).into_val(&env);
        let source = test_harness::wasm::linked_wasm::account(71);
        let auth = xdr::SorobanAuthorizationEntry {
            credentials: xdr::SorobanCredentials::Address(xdr::SorobanAddressCredentials {
                address: payer_xdr.clone(),
                nonce,
                signature_expiration_ledger: expiration,
                signature: signatures.try_into_val(&env).unwrap(),
            }),
            root_invocation: root,
        };
        // Invocation metering clears the SDK Host's event buffer on entry.
        test_harness::wasm::linked_wasm::invoke_enforcing(&env, &source, auth, 0)
    };

    let before = ledger(&env);
    assert!(!before.contains_key(&nonce_key));
    let cursor = event_cursor(&env);
    assert_eq!(
        invoke(4),
        Err(Error::from_contract_error(errors::SPOKE_SUPPLY_CAP_REACHED))
    );
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());

    let xdr::ScAddress::Contract(pool_id) = xdr::ScAddress::from(&pool) else {
        panic!("expected a Pool contract");
    };
    let xdr::ScAddress::Contract(nft_id) = xdr::ScAddress::from(&fixture.position_nft) else {
        panic!("expected a Position NFT contract");
    };
    let failed_events = env.host().get_events().unwrap();
    let rolled_back_topics = |contract_id, expected: &[&str]| {
        failed_events.0.iter().skip(cursor).any(|event| {
            let xdr::ContractEventBody::V0(body) = &event.event.body;
            event.failed_call
                && event.event.type_ == xdr::ContractEventType::Contract
                && event.event.contract_id.as_ref() == Some(contract_id)
                && body.topics.len() >= expected.len()
                && body.topics.iter().zip(expected).all(|(value, expected)| {
                    matches!(value, xdr::ScVal::Symbol(symbol) if symbol.0.to_string() == *expected)
                })
        })
    };
    assert!(rolled_back_topics(&nft_id, &["mint"]));
    assert!(rolled_back_topics(
        &pool_id,
        &["market", "batch_state_update"]
    ));

    assert_eq!(invoke(3), Ok(xdr::ScVal::U64(1)));
    assert!(ledger(&env).contains_key(&nonce_key));
    let token = soroban_sdk::token::Client::new(&env, &cash);
    assert_eq!(token.balance(&payer), 7);
}
