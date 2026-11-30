use position_nft::PositionNftClient;
use std::{collections::BTreeMap, iter, path::PathBuf};

use soroban_env_host::{
    budget::Budget,
    e2e_invoke::{invoke_host_function, InvokeHostFunctionResult, TtlLedgerEntryMeta},
    HostError, LedgerInfo,
};
use soroban_sdk::{
    testutils::{Ledger, MockAuthInvoke},
    xdr::{self, ContractCostType, Limits, ReadXdr, WriteXdr},
    Address, Error, IntoVal, String, TryIntoVal,
};
use test_harness::{
    new_env,
    wasm::linked_wasm::{account, address, capture_outcome, deploy_wasm, event_cursor, ledger},
};

struct Query {
    function: Vec<u8>,
    resources: Vec<u8>,
    source: Vec<u8>,
    ledger_info: LedgerInfo,
    entries: Vec<(Option<Vec<u8>>, Option<TtlLedgerEntryMeta>)>,
}

impl Query {
    fn new(
        ledger_info: LedgerInfo,
        contract: xdr::ScAddress,
        source: &xdr::AccountId,
        entries: BTreeMap<xdr::LedgerKey, (xdr::LedgerEntry, Option<u32>)>,
    ) -> Self {
        let mut footprint = Vec::new();
        let mut encoded_entries = Vec::new();
        for (key, (entry, ttl)) in entries {
            let is_executable = matches!(key, xdr::LedgerKey::ContractCode(_));
            let is_instance = matches!(
                &key,
                xdr::LedgerKey::ContractData(data)
                    if data.contract == contract && data.key == xdr::ScVal::LedgerKeyContractInstance
            );
            if !is_executable && !is_instance {
                continue;
            }
            let bytes = entry.to_xdr(Limits::none()).unwrap();
            let metadata = TtlLedgerEntryMeta {
                live_until_ledger: ttl.expect("contract code and instance TTL"),
                entry_size_for_rent: bytes.len().try_into().unwrap(),
            };
            footprint.push(key);
            encoded_entries.push((Some(bytes), Some(metadata)));
        }
        assert_eq!(footprint.len(), 2);
        let call = xdr::InvokeContractArgs {
            contract_address: contract,
            function_name: "total_supply".try_into().unwrap(),
            args: Default::default(),
        };
        let resources = xdr::SorobanResources {
            footprint: xdr::LedgerFootprint {
                read_only: footprint.try_into().unwrap(),
                read_write: Default::default(),
            },
            instructions: 100_000_000,
            disk_read_bytes: 0,
            write_bytes: 0,
        };
        Self {
            function: xdr::HostFunction::InvokeContract(call)
                .to_xdr(Limits::none())
                .unwrap(),
            resources: resources.to_xdr(Limits::none()).unwrap(),
            source: source.to_xdr(Limits::none()).unwrap(),
            ledger_info,
            entries: encoded_entries,
        }
    }

    fn invoke(&self, budget: &Budget) -> Result<InvokeHostFunctionResult, HostError> {
        let mut diagnostics = Vec::new();
        let result = invoke_host_function(
            budget,
            false,
            self.function.as_slice(),
            self.resources.as_slice(),
            &[],
            self.source.as_slice(),
            iter::empty(),
            self.ledger_info.clone(),
            self.entries
                .iter()
                .map(|(entry, ttl)| (entry.as_deref(), *ttl)),
            &[0; 32],
            &mut diagnostics,
            None,
            None,
        );
        assert!(diagnostics.is_empty());
        result
    }

    fn check_success(&self, budget: &Budget, expected: u32) {
        let result = self.invoke(budget).expect("metered Host invocation");
        assert!(result.encoded_contract_events.is_empty());
        let encoded = result.encoded_invoke_result.expect("total_supply success");
        assert_eq!(
            xdr::ScVal::from_xdr(encoded, Limits::none()).unwrap(),
            xdr::ScVal::U32(expected)
        );
        assert_eq!(result.ledger_changes.len(), 2);
        for change in result.ledger_changes {
            assert!(change.read_only);
            assert!(change.encoded_new_value.is_none());
            let ttl = change.ttl_change.expect("contract code or instance TTL");
            assert_eq!(ttl.old_live_until_ledger, ttl.new_live_until_ledger);
        }
    }
}

#[test]
#[ignore = "requires the pinned v2.1.0 Position NFT Wasm"]
fn metered_position_nft_total_supply_reads_absent_and_present_counters() {
    let env = new_env();
    let ledger_info = LedgerInfo {
        protocol_version: 28,
        sequence_number: 100,
        timestamp: 1000,
        network_id: [0; 32],
        base_reserve: 10,
        min_temp_entry_ttl: 10,
        min_persistent_entry_ttl: 10,
        max_entry_ttl: 3_110_400,
    };
    env.ledger().set(ledger_info.clone());
    let (controller_account, owner, source) = (account(72), account(73), account(74));
    let controller = address(&env, &controller_account);
    let owner = address(&env, &owner);
    let contract = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
    let target: Address = contract.clone().try_into_val(&env).unwrap();
    let artifact = deploy_wasm("position_nft.wasm");
    env.register_at(
        &target,
        artifact.as_slice(),
        (
            controller.clone(),
            String::from_str(&env, "example"),
            String::from_str(&env, "Position"),
            String::from_str(&env, "POS"),
        ),
    );
    let snapshots = PathBuf::from(
        std::env::var_os("LENDING_METERED_NFT_SNAPSHOTS").expect("metered NFT snapshot output"),
    );
    let absent = Query::new(ledger_info.clone(), contract.clone(), &source, ledger(&env));
    capture_outcome(&env, &snapshots, "nft-metered-empty", event_cursor(&env));

    env.host().set_source_account(controller_account).unwrap();
    let client = PositionNftClient::new(&env, &target);
    for id in [1, 2] {
        let root = (&MockAuthInvoke {
            contract: &target,
            fn_name: "mint",
            args: (&owner,).into_val(&env),
            sub_invokes: &[],
        })
            .into();
        let auth = xdr::SorobanAuthorizationEntry {
            credentials: xdr::SorobanCredentials::SourceAccount,
            root_invocation: root,
        };
        assert_eq!(client.set_auths(&[auth]).mint(&owner), id);
    }
    let present = Query::new(ledger_info, contract, &source, ledger(&env));
    capture_outcome(
        &env,
        &snapshots,
        "nft-metered-populated",
        event_cursor(&env),
    );

    let exhausted =
        Error::from_type_and_code(xdr::ScErrorType::Budget, xdr::ScErrorCode::ExceededLimit);
    for (query, expected, cpu, memory, wasm) in [
        (&absent, 0, 2_118_212, 471_543, 1_541),
        (&present, 2, 2_125_329, 472_285, 1_619),
    ] {
        let budget = Budget::default();
        query.check_success(&budget, expected);
        assert_eq!(budget.get_cpu_insns_consumed().unwrap(), cpu);
        assert_eq!(budget.get_mem_bytes_consumed().unwrap(), memory);
        assert_eq!(
            budget
                .get_tracker(ContractCostType::WasmInsnExec)
                .unwrap()
                .iterations,
            wasm,
        );

        let exact = Budget::default();
        exact.reset_limits(cpu, memory).unwrap();
        query.check_success(&exact, expected);
        for (cpu_limit, memory_limit) in [(cpu - 1, memory), (cpu, memory - 1)] {
            let tight = Budget::default();
            tight.reset_limits(cpu_limit, memory_limit).unwrap();
            let error = match query.invoke(&tight) {
                Ok(result) => {
                    assert!(result.ledger_changes.is_empty());
                    assert!(result.encoded_contract_events.is_empty());
                    result
                        .encoded_invoke_result
                        .expect_err("limit lowered by one")
                }
                Err(error) => error,
            };
            assert_eq!(error.error, exhausted);
        }
    }
}
