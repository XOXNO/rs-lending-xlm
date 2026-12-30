use super::*;
use crate::operations::liquidity::{ensure_idle, holdings};
use crate::{providers::blend, BlendPool, Market, Provider};
use vault_interface::MarketId;

const RATE: i128 = 1_000_000_000_000;

#[derive(Default)]
struct Reserve {
    debt: i128,
    claims: i128,
    rate: i128,
    // A compatible pool may expose just the curve segments used by its quote.
    trim_unused: bool,
    unchanged: bool,
    residual: bool,
    reads: Cell<u32>,
    requested: Cell<i128>,
}

impl Reserve {
    fn funded() -> Self {
        Self {
            debt: 20,
            claims: 100,
            rate: RATE,
            ..Self::default()
        }
    }

    fn positions(e: &Env, shares: i128) -> Val {
        let empty = Map::<u32, i128>::new(e);
        let mut supply = empty.clone();
        if shares > 0 {
            supply.set(1, shares);
        }
        fields!(e, "supply" => supply, "collateral" => &empty, "liabilities" => &empty).into_val(e)
    }

    fn respond(&self, method: &str, e: &Env, args: &[Val]) -> Val {
        match method {
            "get_positions" => Self::positions(e, 10),
            "get_reserve" => {
                self.reads.set(self.reads.get() + 1);
                let data = fields!(e, "b_rate" => self.rate, "d_rate" => RATE,
                    "b_supply" => self.claims, "d_supply" => self.debt, "ir_mod" => 10_000_000i128);
                let mut config = fields!(e, "index" => 1u32, "util" => 8_000_000u32,
                    "r_base" => 100_000u32, "r_one" => 400_000u32, "r_two" => 500_000u32,
                    "r_three" => 1_000_000u32);
                if self.trim_unused {
                    config.remove(Symbol::new(e, "r_three"));
                    if self.debt == 80 {
                        config.remove(Symbol::new(e, "r_two"));
                    }
                }
                fields!(e,"asset" => args[0], "config" => config, "data" => data).into_val(e)
            }
            "get_config" => fields!(e, "bstop_rate" => 0u32).into_val(e),
            "submit" => {
                let vault = Address::from_val(e, &args[0]);
                let request = Vec::<Fields>::from_val(e, &args[3]).get_unchecked(0);
                let amount: i128 = field(&request, "amount");
                self.requested.set(amount);
                let token = TokenClient::new(e, &field(&request, "address"));
                let pool = e.current_contract_address();
                let remaining = if field::<u32>(&request, "request_type") == 0 {
                    token.transfer(&vault, &pool, &amount);
                    10 + amount
                } else {
                    let paid = amount.min(10);
                    token.transfer(&pool, &vault, &paid);
                    (10 - paid).max(i128::from(self.residual))
                };
                Self::positions(e, if self.unchanged { 10 } else { remaining })
            }
            _ => panic!("unexpected pool method"),
        }
    }
}

fn check(reserve: Reserve, run: impl FnOnce(&Env, &mut State, &BlendPool, &Reserve)) {
    let (e, id, mut s) = fixture();
    let data = Rc::new(reserve);
    let response = data.clone();
    let address = register(&e, move |m, e, a| response.respond(m, e, a));
    let pool = BlendPool {
        wasm_hash: pin(&address),
        address,
    };
    fund(&e, &s, &pool.address, 80);
    if data.unchanged {
        fund(&e, &s, &id, 10);
    }
    e.as_contract(&id, || run(&e, &mut s, &pool, &data));
}

#[test]
fn cash_covers_claims_net_of_debt_at_equality() {
    check(Reserve::funded(), |e, s, p, _| {
        assert!(blend::position(e, s, p).unwrap().backed)
    });
}

#[test]
fn zero_claims_with_nonzero_debt_has_zero_apr() {
    check(
        Reserve {
            claims: 0,
            ..Reserve::funded()
        },
        |e, s, p, _| assert_eq!(blend::apr(e, s, p), 0),
    );
}

#[test]
fn full_exit_reuses_the_quote_and_requests_one_above_the_floor() {
    check(Reserve::funded(), |e, s, p, data| {
        s.markets.push_back(Market {
            id: MarketId {
                spoke_id: 0,
                hub_id: 1,
            },
            cap: 100,
            cap_bps: 10_000,
            provider: Provider::Blend(p.clone()),
        });
        let book = holdings(e, s);
        ensure_idle(e, s, 10, book);
        assert_eq!(data.reads.get(), 1);
        assert_eq!(data.requested.get(), 11);
        assert_eq!(crate::providers::idle(e, s), 10);
    });
}

fn withdraw(reserve: Reserve, amount: i128) {
    check(reserve, |e, s, p, _| {
        let before = blend::read(e, s, p).holding;
        blend::try_withdraw(e, s, p, amount, before);
    });
}

rejected!(
    a_zero_exchange_rate_is_invalid,
    check(
        Reserve {
            rate: 0,
            ..Reserve::funded()
        },
        |e, s, p, _| {
            blend::read(e, s, p);
        }
    )
);
rejected!(
    full_exit_requires_no_residual,
    withdraw(
        Reserve {
            residual: true,
            ..Reserve::funded()
        },
        10
    )
);
rejected!(
    partial_exit_must_burn_shares,
    withdraw(
        Reserve {
            unchanged: true,
            ..Reserve::funded()
        },
        4
    )
);
rejected!(
    a_deposit_must_issue_shares,
    check(
        Reserve {
            unchanged: true,
            ..Reserve::funded()
        },
        |e, s, p, _| {
            blend::supply(e, s, p, 4);
        }
    )
);

#[test]
fn at_each_kink_only_completed_segments_contribute_to_yield() {
    use common::constants::RAY;
    // At 80% utilization the borrow rate is 5%, at 95% it is 10%.
    for (debt, expected) in [(80, RAY * 4 / 100), (95, RAY * 95 / 1000)] {
        for trim_unused in [false, true] {
            check(
                Reserve {
                    debt,
                    trim_unused,
                    ..Reserve::funded()
                },
                |e, s, p, _| {
                    assert_eq!(blend::apr(e, s, p), expected);
                },
            );
        }
    }
}
