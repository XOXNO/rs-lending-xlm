//! Opaque stand-in for `contracts/controller/src/config/`.
use soroban_sdk::Env;

pub(crate) fn require_hub_active(_env: &Env, _hub_id: u32) {
    unimplemented!("hub config")
}
