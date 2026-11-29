use soroban_env_host::{
    budget::Budget,
    e2e_invoke::{TtlLedgerEntryMeta, invoke_host_function},
};
use soroban_sdk::{
    Address, Error, TryIntoVal,
    xdr::{self, Limits, WriteXdr},
};
use test_harness::{
    new_env,
    wasm::linked_wasm::{account, address, deploy_wasm, ledger},
};

fn xdr_bytes(value: &impl WriteXdr) -> Vec<u8> {
    value.to_xdr(Limits::none()).unwrap()
}

#[test]
#[ignore = "requires the hash-pinned v2.1.0 Controller Wasm"]
fn repay_rejects_absent_and_nonmatching_source_account_grants() {
    let env = new_env();
    let owner = address(&env, &account(73));
    let source = account(74);
    let caller = xdr::ScAddress::Account(source.clone());
    let instance = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
    let controller: Address = instance.clone().try_into_val(&env).unwrap();
    let wasm = deploy_wasm("controller.wasm");
    env.register_at(&controller, wasm.as_slice(), (&owner,));
    let ledger_info = env.to_ledger_snapshot().ledger_info();
    assert_eq!(ledger_info.protocol_version, 28);

    let mut footprint = Vec::new();
    let mut encoded_entries = Vec::new();
    for (key, (entry, expiry)) in ledger(&env) {
        let is_instance = matches!(&key, xdr::LedgerKey::ContractData(data)
            if data.contract == instance && data.key == xdr::ScVal::LedgerKeyContractInstance);
        if !matches!(&key, xdr::LedgerKey::ContractCode(_)) && !is_instance {
            continue;
        }
        let bytes = xdr_bytes(&entry);
        let meta = TtlLedgerEntryMeta {
            live_until_ledger: expiry.expect("code and instance TTL"),
            entry_size_for_rent: bytes.len().try_into().unwrap(),
        };
        footprint.push(key);
        encoded_entries.push((bytes, meta));
    }
    assert_eq!(footprint.len(), 2);
    let resources = xdr_bytes(&xdr::SorobanResources {
        footprint: xdr::LedgerFootprint {
            read_only: footprint.try_into().unwrap(),
            read_write: Default::default(),
        },
        instructions: 100_000_000,
        disk_read_bytes: 100_000,
        write_bytes: 0,
    });
    let source = xdr_bytes(&source);
    let call = |id| xdr::InvokeContractArgs {
        contract_address: instance.clone(),
        function_name: "repay".try_into().unwrap(),
        args: vec![
            xdr::ScVal::Address(caller.clone()),
            xdr::ScVal::U64(id),
            xdr::ScVal::Vec(Some(Default::default())),
        ]
        .try_into()
        .unwrap(),
    };
    let expected =
        Error::from_type_and_code(xdr::ScErrorType::Auth, xdr::ScErrorCode::InvalidAction);

    for id in [0_u64, (1 << 56) - 1, 1 << 56, u64::MAX] {
        let function = xdr_bytes(&xdr::HostFunction::InvokeContract(call(id)));
        let nonmatching = xdr_bytes(&xdr::SorobanAuthorizationEntry {
            credentials: xdr::SorobanCredentials::SourceAccount,
            root_invocation: xdr::SorobanAuthorizedInvocation {
                function: xdr::SorobanAuthorizedFunction::ContractFn(call(id ^ 1)),
                sub_invocations: Default::default(),
            },
        });
        for grant in [None, Some(nonmatching.as_slice())] {
            let result = invoke_host_function(
                &Budget::default(),
                false,
                function.as_slice(),
                resources.as_slice(),
                &[],
                source.as_slice(),
                grant.into_iter(),
                ledger_info.clone(),
                encoded_entries
                    .iter()
                    .map(|(entry, ttl)| (Some(entry.as_slice()), Some(*ttl))),
                &[0; 32],
                &mut Vec::new(),
                None,
                None,
            )
            .expect("enforcing native Host invocation");

            assert_eq!(result.encoded_invoke_result.unwrap_err().error, expected);
            assert!(result.ledger_changes.is_empty());
            assert!(result.encoded_contract_events.is_empty());
        }
    }
}
