//! Unified Aeneas extraction root for outer lending protocol orchestration:
//! - `swap_agg_aeneas`: verbatim `contracts/swap-aggregator/src/`
//! - `pool_ops_aeneas`: verbatim `contracts/pool/src/` (`ops::flash`, `ops::market`, ...)
//! - `ctrl_strat_aeneas`: verbatim `contracts/controller/src/strategies/` + `payments.rs`
//! - `defindex_strategy`: verbatim `contracts/defindex-strategy/src/lib.rs`
//! - `common`: verbatim `common/src/`
#![no_std]
#![allow(dead_code, unused_imports, clippy::too_many_arguments)]

pub use common;
pub use ctrl_strat_aeneas;
pub use defindex_strategy;
pub use pool_ops_aeneas;
pub use swap_agg_aeneas;

/// Local crate entrypoint for `<Strategy as DeFindexStrategyTrait>::asset`
/// (trait-impl method not directly addressable by module path in Charon).
pub mod roots {
    use defindex_strategy::{DeFindexStrategyError, DeFindexStrategyTrait, Strategy};
    use soroban_sdk::{Address, Env};

    pub fn defindex_asset(env: Env) -> Result<Address, DeFindexStrategyError> {
        <Strategy as DeFindexStrategyTrait>::asset(env)
    }
}
