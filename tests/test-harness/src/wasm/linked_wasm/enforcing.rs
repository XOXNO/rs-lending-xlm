use std::{collections::BTreeMap, rc::Rc};

use soroban_env_host::{
    budget::Budget,
    e2e_invoke::{
        invoke_host_function, invoke_host_function_in_recording_mode, RecordingInvocationAuthMode,
        TtlLedgerEntryMeta,
    },
    storage::SnapshotSource,
};
use soroban_sdk::{xdr, Env, Error};
use xdr::{Limits, ReadXdr, WriteXdr};

use super::{committed_events, ledger};

type EncodedLedger = BTreeMap<Vec<u8>, (Vec<u8>, Option<u32>)>;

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
        ledger_info,
        entries.into_iter(),
        seed.to_vec(),
        &mut Vec::new(),
        None,
        None,
    )
    .expect("enforcing native integration");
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
