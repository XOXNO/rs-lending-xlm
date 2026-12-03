use soroban_sdk::{Address, Env, Vec};

pub(crate) fn blend_repay_all(
    env: &Env,
    blend_pool: &Address,
    from: &Address,
    debt_caps: &Vec<(Address, i128)>,
) {
    unimplemented!("opaque: guarded Blend repayment")
}

pub(crate) fn blend_sweep_all(
    env: &Env,
    blend_pool: &Address,
    from: &Address,
    collateral_assets: &Vec<Address>,
    supply_assets: &Vec<Address>,
) {
    unimplemented!("opaque: guarded Blend withdrawal")
}
