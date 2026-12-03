use std::{collections::BTreeMap, rc::Rc};

use soroban_env_host::{
    budget::Budget,
    e2e_invoke::{
        invoke_host_function, invoke_host_function_in_recording_mode, LedgerEntryChange,
        RecordingInvocationAuthMode, TtlLedgerEntryMeta,
    },
    storage::SnapshotSource,
};
use soroban_sdk::{xdr, Bytes, Env, Error};
use xdr::{Limits, ReadXdr, WriteXdr};

use super::{committed_events, ledger};

type EncodedLedger = BTreeMap<Vec<u8>, (Vec<u8>, Option<u32>)>;

fn check_signed_nonce_publication(
    snapshot: &impl SnapshotSource,
    auth: &xdr::SorobanAuthorizationEntry,
    changes: &[LedgerEntryChange],
    current: u32,
    minimum_temporary_ttl: u32,
    succeeded: bool,
) {
    let credentials = match &auth.credentials {
        xdr::SorobanCredentials::Address(credentials)
        | xdr::SorobanCredentials::AddressV2(credentials) => credentials,
        _ => return,
    };
    if !succeeded {
        assert!(
            changes.is_empty(),
            "failed signed invocation publishes ledger changes"
        );
        return;
    }
    let data = xdr::LedgerKeyContractData {
        contract: credentials.address.clone(),
        key: xdr::ScVal::LedgerKeyNonce(xdr::ScNonceKey {
            nonce: credentials.nonce,
        }),
        durability: xdr::ContractDataDurability::Temporary,
    };
    let key = xdr::LedgerKey::ContractData(data.clone());
    if snapshot.get(&Rc::new(key.clone())).unwrap().is_some() {
        return;
    }
    let limits = Limits::none();
    let key = key.to_xdr(limits.clone()).unwrap();
    let mut matching = changes.iter().filter(|change| change.encoded_key == key);
    let row = matching
        .next()
        .expect("signed invocation publishes fresh nonce");
    assert!(matching.next().is_none());
    assert!(!row.read_only);
    assert_eq!(row.old_entry_size_bytes_for_rent, 0);
    let expected = xdr::LedgerEntry {
        last_modified_ledger_seq: 0,
        data: xdr::LedgerEntryData::ContractData(xdr::ContractDataEntry {
            ext: xdr::ExtensionPoint::V0,
            contract: data.contract,
            key: data.key,
            durability: data.durability,
            val: xdr::ScVal::Void,
        }),
        ext: xdr::LedgerEntryExt::V0,
    }
    .to_xdr(limits)
    .unwrap();
    assert_eq!(row.encoded_new_value.as_ref(), Some(&expected));
    assert_eq!(row.new_entry_size_bytes_for_rent, expected.len() as u32);
    let ttl = row.ttl_change.as_ref().expect("nonce TTL change");
    assert_eq!(ttl.entry_type, xdr::LedgerEntryType::ContractData);
    assert_eq!(ttl.durability, data.durability);
    assert_eq!(ttl.old_live_until_ledger, 0);
    assert_eq!(
        ttl.new_live_until_ledger,
        credentials
            .signature_expiration_ledger
            .max(current + minimum_temporary_ttl.saturating_sub(1)),
    );
    let hashing_env = Env::default();
    let hash = hashing_env
        .crypto()
        .sha256(&Bytes::from_slice(&hashing_env, &key));
    assert_eq!(ttl.key_hash, hash.to_array());
}

pub(super) struct Replay {
    result: Result<xdr::ScVal, Error>,
    ledger: EncodedLedger,
    events: Vec<Vec<u8>>,
}

impl Replay {
    pub(super) fn check(self, env: &Env, cursor: usize, observed: &Result<xdr::ScVal, Error>) {
        assert_eq!(&self.result, observed, "enforcing host return");
        let limits = Limits::none();
        let actual_ledger = ledger(env);
        let actual = actual_ledger.iter().map(|(key, (entry, expiry))| {
            (
                key.to_xdr(limits.clone()).unwrap(),
                (entry.to_xdr(limits.clone()).unwrap(), *expiry),
            )
        });
        for (key, value) in actual {
            let expected = self.ledger.get(&key);
            assert!(
                expected == Some(&value),
                "enforcing host ledger differs at {:?}",
                xdr::LedgerKey::from_xdr(&key, limits.clone()).unwrap()
            );
        }
        assert_eq!(
            self.ledger.len(),
            actual_ledger.len(),
            "enforcing host ledger size"
        );
        let events = committed_events(env, cursor)
            .0
            .into_iter()
            .map(|event| event.event.to_xdr(limits.clone()).expect("encode event"))
            .collect::<Vec<_>>();
        assert_eq!(self.events, events, "enforcing host events");
    }
}

pub(super) fn replay(
    env: &Env,
    source: &xdr::AccountId,
    function: &xdr::HostFunction,
    auth: &xdr::SorobanAuthorizationEntry,
) -> Replay {
    replay_with_fuel_cuts(env, source, function, auth, false)
}

pub(super) fn replay_with_fuel_cuts(
    env: &Env,
    source: &xdr::AccountId,
    function: &xdr::HostFunction,
    auth: &xdr::SorobanAuthorizationEntry,
    check_fuel_cuts: bool,
) -> Replay {
    let snapshot = Rc::new(env.to_ledger_snapshot());
    let ledger_info = snapshot.ledger_info();
    let limits = Limits::none();
    let seed = [0; 32];
    let recorded = invoke_host_function_in_recording_mode(
        &Budget::default(),
        false,
        function,
        source,
        RecordingInvocationAuthMode::Enforcing(vec![auth.clone()]),
        ledger_info.clone(),
        snapshot.clone(),
        seed,
        &mut Vec::new(),
    )
    .expect("record native footprint");
    let recorded_rent: BTreeMap<_, _> = recorded
        .ledger_changes
        .iter()
        .map(|change| (&change.encoded_key, change.old_entry_size_bytes_for_rent))
        .collect();
    let footprint = &recorded.resources.footprint;
    let entries = footprint
        .read_only
        .iter()
        .chain(footprint.read_write.iter())
        .map(|key| {
            let Some((entry, expiry)) = SnapshotSource::get(&*snapshot, &Rc::new(key.clone()))
                .expect("read fixture snapshot")
            else {
                return (None, None);
            };
            let bytes = entry.to_xdr(limits.clone()).expect("encode fixture entry");
            let meta = expiry.map(|live_until_ledger| {
                let encoded_key = key.to_xdr(limits.clone()).expect("encode fixture key");
                let entry_size_for_rent = recorded_rent
                    .get(&encoded_key)
                    .copied()
                    .unwrap_or_else(|| bytes.len().try_into().expect("entry size fits u32"));
                TtlLedgerEntryMeta {
                    live_until_ledger,
                    entry_size_for_rent,
                }
            });
            (Some(bytes), meta)
        })
        .collect::<Vec<_>>();
    if check_fuel_cuts {
        let run = |budget: &Budget, diagnostics: &mut Vec<xdr::DiagnosticEvent>, trace| {
            invoke_host_function(
                budget,
                check_fuel_cuts,
                function.to_xdr(limits.clone()).expect("encode invocation"),
                recorded
                    .resources
                    .to_xdr(limits.clone())
                    .expect("encode footprint"),
                &recorded.restored_rw_entry_indices,
                source
                    .to_xdr(limits.clone())
                    .expect("encode source account"),
                [auth.to_xdr(limits.clone()).expect("encode authorization")].into_iter(),
                ledger_info.clone(),
                entries.clone().into_iter(),
                seed.to_vec(),
                diagnostics,
                trace,
                None,
            )
            .expect("enforcing entry fuel regression")
        };

        use soroban_env_host::{TraceEvent, TraceHook};
        use xdr::ContractCostType::WasmInsnExec;
        let observe_imports = || {
            let imports = Rc::new(std::cell::RefCell::new(Vec::new()));
            let observed = imports.clone();
            let trace: TraceHook = Rc::new(move |host, event| {
                if let TraceEvent::EnvCall(name, _) = event {
                    let budget = host.budget_cloned();
                    observed.borrow_mut().push((
                        name,
                        budget.get_cpu_insns_consumed()?,
                        budget.get_tracker(WasmInsnExec)?.iterations,
                    ));
                }
                Ok(())
            });
            (imports, trace)
        };
        let (baseline, trace) = observe_imports();
        let _ = run(&Budget::default(), &mut Vec::new(), Some(trace));
        let baseline = baseline.borrow();
        let auth_import = baseline
            .iter()
            .position(|(name, _, _)| *name == "require_auth")
            .expect("baseline reached require_auth");
        assert!(auth_import > 0, "baseline reached no pause checks");

        // The import-entry trace runs before settlement. Its CPU count is
        // the meter used to refill the preceding guest segment.
        for blocked in [0, auth_import] {
            let (_, cpu_limit, settled_fuel) = baseline[blocked];
            let budget = Budget::default();
            budget.reset_limits(cpu_limit, u64::MAX).unwrap();
            let mut diagnostics = Vec::new();
            let (imports, trace) = observe_imports();
            let result = run(&budget, &mut diagnostics, Some(trace));
            assert_eq!(
                result.encoded_invoke_result.unwrap_err().error,
                Error::from_type_and_code(xdr::ScErrorType::Budget, xdr::ScErrorCode::ExceededLimit)
            );
            assert!(format!("{diagnostics:?}").contains("OutOfFuel"));
            assert_eq!(imports.borrow().as_slice(), &baseline[..blocked]);
            assert_eq!(budget.get_tracker(WasmInsnExec).unwrap().iterations, settled_fuel);
            assert!(result.ledger_changes.is_empty());
            assert!(result.encoded_contract_events.is_empty());
        }
    }
    let enforced = invoke_host_function(
        &Budget::default(),
        false,
        function.to_xdr(limits.clone()).expect("encode invocation"),
        recorded
            .resources
            .to_xdr(limits.clone())
            .expect("encode footprint"),
        &recorded.restored_rw_entry_indices,
        source
            .to_xdr(limits.clone())
            .expect("encode source account"),
        [auth.to_xdr(limits.clone()).expect("encode authorization")].into_iter(),
        ledger_info.clone(),
        entries.into_iter(),
        seed.to_vec(),
        &mut Vec::new(),
        None,
        None,
    )
    .expect("enforcing native integration");
    check_signed_nonce_publication(
        &*snapshot,
        auth,
        &enforced.ledger_changes,
        ledger_info.sequence_number,
        ledger_info.min_temp_entry_ttl,
        enforced.encoded_invoke_result.is_ok(),
    );
    let result = enforced
        .encoded_invoke_result
        .map(|value| xdr::ScVal::from_xdr(value, limits.clone()).expect("decode return"))
        .map_err(|error| error.error);
    let mut expected: EncodedLedger = snapshot
        .ledger_entries
        .iter()
        .map(|(key, (entry, expiry))| {
            (
                key.to_xdr(limits.clone()).unwrap(),
                (entry.to_xdr(limits.clone()).unwrap(), *expiry),
            )
        })
        .collect();
    for change in enforced.ledger_changes {
        let expiry = change.ttl_change.map(|ttl| ttl.new_live_until_ledger);
        if change.read_only {
            if let (Some((_, current)), Some(expiry)) =
                (expected.get_mut(&change.encoded_key), expiry)
            {
                *current = Some(expiry);
            }
        } else if let Some(encoded_value) = change.encoded_new_value {
            expected.insert(change.encoded_key, (encoded_value, expiry));
        } else {
            expected.remove(&change.encoded_key);
        }
    }
    Replay {
        result,
        ledger: expected,
        events: enforced.encoded_contract_events,
    }
}
