use std::iter;

use soroban_env_host::{budget::Budget, e2e_invoke::invoke_host_function, LedgerInfo};
use soroban_sdk::{
    testutils::Ledger,
    xdr::{self, ContractCostType, Limits, WriteXdr},
    Address, Error, TryIntoVal,
};
use test_harness::{
    new_env,
    wasm::linked_wasm::{account, address, deploy_wasm},
};

struct Invocation {
    function: Vec<u8>,
    resources: Vec<u8>,
    source: Vec<u8>,
    auth: Vec<u8>,
    ledger_info: LedgerInfo,
}

#[derive(Debug, PartialEq, Eq)]
enum Rejection {
    Admission(Error),
    HostFunction(Error),
}

impl Invocation {
    fn new() -> Self {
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
        let (owner, proposed_owner) = (account(72), account(73));
        let contract_address = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([42; 32])));
        let target: Address = contract_address.clone().try_into_val(&env).unwrap();
        let artifact = deploy_wasm("price_aggregator.wasm");
        env.register_at(&target, artifact.as_slice(), (address(&env, &owner),));

        let call = xdr::InvokeContractArgs {
            contract_address,
            function_name: "__constructor".try_into().unwrap(),
            args: vec![xdr::ScVal::Address(xdr::ScAddress::Account(proposed_owner))]
                .try_into()
                .unwrap(),
        };
        let auth = xdr::SorobanAuthorizationEntry {
            credentials: xdr::SorobanCredentials::SourceAccount,
            root_invocation: xdr::SorobanAuthorizedInvocation {
                function: xdr::SorobanAuthorizedFunction::ContractFn(call.clone()),
                sub_invocations: Default::default(),
            },
        };
        let resources = xdr::SorobanResources {
            footprint: xdr::LedgerFootprint::default(),
            instructions: 1_000_000,
            disk_read_bytes: 0,
            write_bytes: 0,
        };
        Self {
            function: xdr::HostFunction::InvokeContract(call)
                .to_xdr(Limits::none())
                .unwrap(),
            resources: resources.to_xdr(Limits::none()).unwrap(),
            source: owner.to_xdr(Limits::none()).unwrap(),
            auth: auth.to_xdr(Limits::none()).unwrap(),
            ledger_info,
        }
    }

    fn invoke(&self, budget: &Budget) -> Rejection {
        let mut diagnostics = Vec::new();
        let result = invoke_host_function(
            budget,
            false,
            self.function.as_slice(),
            self.resources.as_slice(),
            &[],
            self.source.as_slice(),
            iter::once(self.auth.as_slice()),
            self.ledger_info.clone(),
            iter::empty(),
            &[0; 32],
            &mut diagnostics,
            None,
            None,
        );
        assert!(diagnostics.is_empty());
        for cost in [
            ContractCostType::WasmInsnExec,
            ContractCostType::VmInstantiation,
            ContractCostType::VmCachedInstantiation,
        ] {
            assert_eq!(budget.get_tracker(cost).unwrap().iterations, 0, "{cost:?}");
        }
        let result = match result {
            Ok(result) => result,
            Err(error) => return Rejection::Admission(error.error),
        };
        assert!(result.ledger_changes.is_empty());
        assert!(result.encoded_contract_events.is_empty());
        Rejection::HostFunction(
            result
                .encoded_invoke_result
                .expect_err("constructor is reserved")
                .error,
        )
    }
}

#[test]
#[ignore = "requires the pinned Price Aggregator artifact"]
fn direct_price_constructor_admission_is_metered_before_guest_dispatch() {
    // Baseline uses the locked Host's default cost models, with diagnostics off.
    const CPU: u64 = 35_418;
    const MEMORY: u64 = 2_986;

    let mut invocation = Invocation::new();
    let budget = Budget::default();
    let invalid_action =
        Error::from_type_and_code(xdr::ScErrorType::Context, xdr::ScErrorCode::InvalidAction);
    let budget_exhausted =
        Error::from_type_and_code(xdr::ScErrorType::Budget, xdr::ScErrorCode::ExceededLimit);
    assert_eq!(
        invocation.invoke(&budget),
        Rejection::HostFunction(invalid_action)
    );
    assert_eq!(budget.get_cpu_insns_consumed().unwrap(), CPU);
    assert_eq!(budget.get_mem_bytes_consumed().unwrap(), MEMORY);
    let decoded = budget.get_tracker(ContractCostType::ValDeser).unwrap();
    let bytes = invocation.resources.len()
        + invocation.auth.len()
        + invocation.function.len()
        + invocation.source.len();
    assert_eq!(decoded.iterations, 4);
    assert_eq!(decoded.inputs, Some(bytes as u64));

    for (cpu_limit, memory_limit, expected) in [
        (CPU, MEMORY, Rejection::HostFunction(invalid_action)),
        (CPU - 1, MEMORY, Rejection::HostFunction(budget_exhausted)),
        (CPU, MEMORY - 1, Rejection::HostFunction(budget_exhausted)),
        (0, MEMORY, Rejection::Admission(budget_exhausted)),
        (CPU, 0, Rejection::Admission(budget_exhausted)),
    ] {
        let budget = Budget::default();
        budget.reset_limits(cpu_limit, memory_limit).unwrap();
        assert_eq!(
            invocation.invoke(&budget),
            expected,
            "budget limits ({cpu_limit}, {memory_limit})"
        );
    }

    // The last byte is part of the proposed owner's fixed-size account key.
    invocation.function.pop().unwrap();
    let truncated_xdr =
        Error::from_type_and_code(xdr::ScErrorType::Context, xdr::ScErrorCode::ExceededLimit);
    let budget = Budget::default();
    assert_eq!(
        invocation.invoke(&budget),
        Rejection::Admission(truncated_xdr)
    );
    let decoded = budget.get_tracker(ContractCostType::ValDeser).unwrap();
    let bytes = invocation.resources.len() + invocation.auth.len() + invocation.function.len();
    assert_eq!(decoded.iterations, 3);
    assert_eq!(decoded.inputs, Some(bytes as u64));
}
