//! Replay the checked-in corpus and compare successful dispatches with the
//! built interface. Only the test binary wraps the native contract.
use super::{run, XoxnoVault};
use soroban_sdk::{testutils::ContractFunctionSet, Env, Val};
use std::cell::RefCell;
use std::collections::BTreeSet;

thread_local! {
    static CALLED: RefCell<BTreeSet<String>> = const { RefCell::new(BTreeSet::new()) };
}

pub(super) struct RecordingVault;

impl ContractFunctionSet for RecordingVault {
    fn call(&self, func: &str, env: Env, args: &[Val]) -> Option<Val> {
        let result = XoxnoVault.call(func, env, args);
        if result.is_some() {
            CALLED.with_borrow_mut(|calls| calls.insert(func.to_owned()));
        }
        result
    }
}

#[test]
fn vault_seed_coverage() {
    for entry in std::fs::read_dir("seeds/vault").unwrap() {
        let path = entry.unwrap().path();
        if path.is_file() {
            run(&std::fs::read(path).unwrap());
        }
    }
    let called = CALLED.take();
    println!(
        "Called {} vault functions including construction",
        called.len()
    );
    assert!(called.contains("__constructor"));
    #[cfg(feature = "seed-corpus")]
    if let Ok(path) = std::env::var("VAULT_SPEC_JSON") {
        let spec: Vec<serde_json::Value> =
            serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
        let exported = spec
            .iter()
            .filter_map(|item| item["function_v0"]["name"].as_str())
            .map(str::to_owned)
            .collect::<BTreeSet<_>>();
        assert_eq!(exported, called);
        return;
    }
    assert_eq!(called.len(), 57, "{called:?}");
}
