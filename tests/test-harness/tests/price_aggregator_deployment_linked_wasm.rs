use soroban_env_host::{
    budget::Budget,
    e2e_invoke::{invoke_host_function, InvokeHostFunctionResult, TtlLedgerEntryMeta},
    LedgerInfo,
};
use soroban_sdk::{
    testutils::Ledger,
    xdr::{self, Limits, ReadXdr, WriteXdr},
    Bytes, Error,
};
use test_harness::{
    new_env,
    wasm::linked_wasm::{account, deploy_wasm, ledger},
};

const CREATION_LEDGER: u32 = 100;
const MIN_LIVE_UNTIL: u32 = 109;
const MAX_LIVE_UNTIL: u32 = 3_110_499;

#[derive(Clone, Copy)]
enum Grant {
    Missing,
    Exact,
    WrongSalt,
    WrongArguments,
}

struct Deployment {
    source: xdr::AccountId,
    owner: xdr::ScVal,
    target: xdr::ScAddress,
    code_hash: xdr::Hash,
    code_key: xdr::LedgerKey,
    instance_key: xdr::LedgerKey,
    code_entry: Vec<u8>,
    ledger_info: LedgerInfo,
}

fn xdr_bytes(value: &impl WriteXdr) -> Vec<u8> {
    value.to_xdr(Limits::none()).unwrap()
}

fn symbol(value: &str) -> xdr::ScVal {
    xdr::ScVal::Symbol(value.try_into().unwrap())
}

impl Deployment {
    fn new() -> Self {
        Self::for_artifact("price_aggregator.wasm")
    }

    fn for_artifact(file: &str) -> Self {
        let source = account(72);
        let owner = xdr::ScVal::Address(xdr::ScAddress::Account(account(73)));
        let target = xdr::ScAddress::Contract(xdr::ContractId(xdr::Hash([
            0x88, 0x76, 0x20, 0x1d, 0x57, 0x5e, 0xae, 0x78, 0x2b, 0xab, 0x68, 0xdd, 0x25, 0x7c,
            0x53, 0x08, 0x0d, 0x1f, 0xbf, 0x5c, 0xec, 0x40, 0xbd, 0x3c, 0x59, 0x1f, 0x7d, 0xbb,
            0x35, 0x6f, 0x76, 0x33,
        ])));
        let ledger_info = LedgerInfo {
            protocol_version: 28,
            sequence_number: CREATION_LEDGER,
            timestamp: 1000,
            network_id: [0; 32],
            base_reserve: 10,
            min_temp_entry_ttl: 10,
            min_persistent_entry_ttl: 10,
            max_entry_ttl: 3_110_400,
        };
        let setup = new_env();
        setup.ledger().set(ledger_info.clone());
        let artifact = deploy_wasm(file);
        let hash = setup
            .deployer()
            .upload_contract_wasm(Bytes::from_slice(&setup, &artifact));
        let code_hash = xdr::Hash(hash.to_array());
        let code_key = xdr::LedgerKey::ContractCode(xdr::LedgerKeyContractCode {
            hash: code_hash.clone(),
        });
        let snapshot = ledger(&setup);
        let (entry, live_until) = &snapshot[&code_key];
        assert_eq!(*live_until, Some(MIN_LIVE_UNTIL));
        let code_entry = xdr_bytes(entry);
        let instance_key = xdr::LedgerKey::ContractData(xdr::LedgerKeyContractData {
            contract: target.clone(),
            key: xdr::ScVal::LedgerKeyContractInstance,
            durability: xdr::ContractDataDurability::Persistent,
        });
        assert!(!snapshot.contains_key(&instance_key));
        Self {
            source,
            owner,
            target,
            code_hash,
            code_key,
            instance_key,
            code_entry,
            ledger_info,
        }
    }

    fn create(&self, owner: xdr::ScVal, grant: bool) -> InvokeHostFunctionResult {
        let grant = if grant { Grant::Exact } else { Grant::Missing };
        self.create_with_args(vec![owner], grant)
    }

    fn create_with_args(
        &self,
        constructor_args: Vec<xdr::ScVal>,
        grant: Grant,
    ) -> InvokeHostFunctionResult {
        let args = xdr::CreateContractArgsV2 {
            contract_id_preimage: xdr::ContractIdPreimage::Address(
                xdr::ContractIdPreimageFromAddress {
                    address: xdr::ScAddress::Account(self.source.clone()),
                    salt: xdr::Uint256([51; 32]),
                },
            ),
            executable: xdr::ContractExecutable::Wasm(self.code_hash.clone()),
            constructor_args: constructor_args.try_into().unwrap(),
        };
        let mut authorized_args = args.clone();
        match grant {
            Grant::Missing | Grant::Exact => {}
            Grant::WrongSalt => {
                let xdr::ContractIdPreimage::Address(preimage) =
                    &mut authorized_args.contract_id_preimage
                else {
                    panic!("expected address-derived deployment");
                };
                preimage.salt = xdr::Uint256([52; 32]);
            }
            Grant::WrongArguments => {
                let mut args = authorized_args.constructor_args.as_slice().to_vec();
                args.push(xdr::ScVal::Void);
                authorized_args.constructor_args = args.try_into().unwrap();
            }
        }
        let entries = (!matches!(grant, Grant::Missing))
            .then(|| {
                xdr_bytes(&xdr::SorobanAuthorizationEntry {
                    credentials: xdr::SorobanCredentials::SourceAccount,
                    root_invocation: xdr::SorobanAuthorizedInvocation {
                        function: xdr::SorobanAuthorizedFunction::CreateContractV2HostFn(
                            authorized_args,
                        ),
                        sub_invocations: Default::default(),
                    },
                })
            })
            .into_iter();
        let resources = xdr::SorobanResources {
            footprint: xdr::LedgerFootprint {
                read_only: vec![self.code_key.clone()].try_into().unwrap(),
                read_write: vec![self.instance_key.clone()].try_into().unwrap(),
            },
            instructions: 100_000_000,
            disk_read_bytes: 100_000,
            write_bytes: 1_000,
        };
        let code_ttl = TtlLedgerEntryMeta {
            live_until_ledger: MIN_LIVE_UNTIL,
            entry_size_for_rent: self.code_entry.len().try_into().unwrap(),
        };
        invoke_host_function(
            &Budget::default(),
            false,
            xdr_bytes(&xdr::HostFunction::CreateContractV2(args)),
            xdr_bytes(&resources),
            &[],
            xdr_bytes(&self.source),
            entries,
            self.ledger_info.clone(),
            [
                (Some(self.code_entry.clone()), Some(code_ttl)),
                (None, None),
            ]
            .into_iter(),
            vec![0; 32],
            &mut Vec::new(),
            None,
            None,
        )
        .expect("enforcing native deployment admission")
    }
}

#[test]
#[ignore = "requires pinned release Wasm and deployment replay runner"]
fn price_aggregator_deployment_commits_owner_event_and_ttl() {
    let fixture = Deployment::new();
    for (owner, grant, expected) in [
        (fixture.owner.clone(), false, xdr::ScErrorType::Auth),
        (xdr::ScVal::U32(7), true, xdr::ScErrorType::Context),
    ] {
        let output = fixture.create(owner, grant);
        assert_eq!(
            output.encoded_invoke_result.unwrap_err().error,
            Error::from_type_and_code(expected, xdr::ScErrorCode::InvalidAction)
        );
        assert!(output.ledger_changes.is_empty());
        assert!(output.encoded_contract_events.is_empty());
    }

    let output = fixture.create(fixture.owner.clone(), true);
    assert_eq!(
        xdr::ScVal::from_xdr(output.encoded_invoke_result.unwrap(), Limits::none()).unwrap(),
        xdr::ScVal::Address(fixture.target.clone())
    );
    let [code, instance] = output.ledger_changes.as_slice() else {
        panic!("expected exactly the code and the new instance");
    };
    assert_eq!(code.encoded_key, xdr_bytes(&fixture.code_key));
    assert!(code.read_only);
    assert!(code.encoded_new_value.is_none());
    let code_ttl = code.ttl_change.as_ref().unwrap();
    assert_eq!(code_ttl.old_live_until_ledger, MIN_LIVE_UNTIL);
    assert_eq!(code_ttl.new_live_until_ledger, MAX_LIVE_UNTIL);
    assert_eq!(instance.encoded_key, xdr_bytes(&fixture.instance_key));
    assert!(!instance.read_only);
    let instance_ttl = instance.ttl_change.as_ref().unwrap();
    assert_eq!(instance_ttl.old_live_until_ledger, 0);
    assert_eq!(instance_ttl.new_live_until_ledger, MAX_LIVE_UNTIL);

    let stored =
        xdr::LedgerEntry::from_xdr(instance.encoded_new_value.as_ref().unwrap(), Limits::none())
            .unwrap();
    let xdr::LedgerEntryData::ContractData(stored) = stored.data else {
        panic!("expected contract data");
    };
    assert_eq!(stored.contract, fixture.target);
    assert_eq!(stored.key, xdr::ScVal::LedgerKeyContractInstance);
    let xdr::ScVal::ContractInstance(stored) = stored.val else {
        panic!("expected contract instance");
    };
    assert_eq!(
        stored.executable,
        xdr::ContractExecutable::Wasm(fixture.code_hash)
    );
    assert_eq!(
        stored.storage.unwrap().as_slice(),
        &[xdr::ScMapEntry {
            key: xdr::ScVal::Vec(Some(xdr::ScVec(vec![symbol("Owner")].try_into().unwrap()))),
            val: fixture.owner.clone(),
        }]
    );
    let [event] = output.encoded_contract_events.as_slice() else {
        panic!("expected exactly one committed ownership event");
    };
    let event = xdr::ContractEvent::from_xdr(event, Limits::none()).unwrap();
    let xdr::ScAddress::Contract(target_id) = fixture.target else {
        panic!("expected contract address");
    };
    assert_eq!(event.contract_id, Some(target_id));
    assert_eq!(event.type_, xdr::ContractEventType::Contract);
    let xdr::ContractEventBody::V0(body) = event.body;
    assert_eq!(
        body.topics.as_slice(),
        &[symbol("ownership_transfer_completed")]
    );
    assert_eq!(
        body.data,
        xdr::ScVal::Map(Some(xdr::ScMap(
            vec![xdr::ScMapEntry {
                key: symbol("new_owner"),
                val: fixture.owner,
            }]
            .try_into()
            .unwrap()
        )))
    );
}

#[test]
#[ignore = "requires pinned release Wasm and deployment replay runner"]
fn lending_deployment_requires_exact_source_account_grant() {
    let text =
        |value: &str| xdr::ScVal::String(xdr::ScString(value.as_bytes().try_into().unwrap()));
    for file in [
        "controller.wasm",
        "pool.wasm",
        "position_nft.wasm",
        "price_aggregator.wasm",
    ] {
        let fixture = Deployment::for_artifact(file);
        let mut args = vec![fixture.owner.clone()];
        if file == "position_nft.wasm" {
            args.extend([
                text("https://example.test/position"),
                text("Position"),
                text("POS"),
            ]);
        }

        for grant in [Grant::Missing, Grant::WrongSalt, Grant::WrongArguments] {
            let rejected = fixture.create_with_args(args.clone(), grant);
            assert_eq!(
                rejected.encoded_invoke_result.expect_err(file).error,
                Error::from_type_and_code(xdr::ScErrorType::Auth, xdr::ScErrorCode::InvalidAction),
            );
            assert!(
                rejected.ledger_changes.is_empty(),
                "{file} changes after rejection"
            );
            assert!(
                rejected.encoded_contract_events.is_empty(),
                "{file} events after rejection"
            );
        }

        let admitted = fixture.create_with_args(args, Grant::Exact);
        let result = admitted.encoded_invoke_result.expect(file);
        assert_eq!(
            xdr::ScVal::from_xdr(result, Limits::none()).unwrap(),
            xdr::ScVal::Address(fixture.target)
        );
    }
}
