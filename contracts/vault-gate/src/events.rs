//! Gate events.

use soroban_sdk::contractevent;

use crate::types::GateConfig;

#[contractevent(topics = ["gate", "config"])]
pub struct GateUpdated {
    pub config: GateConfig,
}
