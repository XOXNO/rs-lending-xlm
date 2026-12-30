//! A vault holds only non-collateral supply in its configured reserve.
use super::{shares, Positions};
use soroban_sdk::{map, Env};

fn supplied(e: &Env) -> Positions {
    Positions {
        supply: map![e, (2, 10)],
        collateral: map![e],
        liabilities: map![e],
    }
}

#[test]
#[should_panic(expected = "Error(Contract, #920)")]
fn collateral_is_not_plain_supply() {
    let e = Env::default();
    let mut p = supplied(&e);
    p.collateral.set(2, 1);
    shares(&e, p, 2);
}

#[test]
#[should_panic(expected = "Error(Contract, #920)")]
fn a_supply_position_cannot_include_debt() {
    let e = Env::default();
    let mut p = supplied(&e);
    p.liabilities.set(3, 1);
    shares(&e, p, 2);
}

#[test]
#[should_panic(expected = "Error(Contract, #920)")]
fn an_unrelated_reserve_cannot_be_ignored() {
    let e = Env::default();
    let mut p = supplied(&e);
    p.supply.set(3, 1);
    shares(&e, p, 2);
}
