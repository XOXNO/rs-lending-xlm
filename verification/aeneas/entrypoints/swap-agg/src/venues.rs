//! Opaque stand-in for external DEX venue adapters (`contracts/swap-aggregator/src/venues/`).
use soroban_sdk::{Address, Env, Map, Vec};

use crate::types::SwapHop;
use crate::vault::Vault;

pub(crate) fn dispatch_hop(
    _env: &Env,
    _router: &Address,
    _hop: &SwapHop,
    _amount_in: i128,
    _tokens_cache: &mut Map<Address, Vec<Address>>,
) -> i128 {
    unimplemented!("opaque DEX venue adapter")
}

pub(crate) fn reverse_input(
    _env: &Env,
    _router: &Address,
    _hop: &SwapHop,
    _target: i128,
    _cache: &mut Map<Address, Vec<Address>>,
) -> Option<i128> {
    unimplemented!("opaque DEX venue quote")
}

pub(crate) fn receive_output(
    _env: &Env,
    _router: &Address,
    _hop: &SwapHop,
    _limit: i128,
    _target: i128,
    _cache: &mut Map<Address, Vec<Address>>,
) -> (i128, i128) {
    unimplemented!("opaque DEX venue fill")
}

pub(crate) mod aquarius {
    use soroban_sdk::{Address, Env, Map, Vec};

    use crate::vault::Vault;

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn remove_liquidity(
        _env: &Env,
        _router: &Address,
        _vault: &mut Vault,
        _pool: &Address,
        _lp_token: &Address,
        _amounts: &Vec<i128>,
        _idx: u32,
        _tokens_cache: &mut Map<Address, Vec<Address>>,
    ) {
        unimplemented!("opaque aquarius burn")
    }

    pub(crate) fn add_liquidity(
        _env: &Env,
        _router: &Address,
        _vault: &mut Vault,
        _pool: &Address,
        _lp_token: &Address,
        _min_shares: i128,
        _tokens_cache: &mut Map<Address, Vec<Address>>,
    ) -> i128 {
        unimplemented!("opaque aquarius mint")
    }
}
