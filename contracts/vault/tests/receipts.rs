//! Small exact reference cases for both direct and nested receipt settlement.
use super::{Rate, Q60};
use common::math::RatioRounding::Floor;
use soroban_sdk::Env;

#[test]
fn receipt_quotes_match_enumerating_every_possible_burn() {
    // Include fractional rates on both sides of par and nonintegral Q60 assets.
    for assets_sf in [Q60 / 2, 3 * Q60, 7 * Q60 + Q60 / 4, 17 * Q60] {
        let e = Env::default();
        let rate = Rate {
            assets_sf,
            issued: 7,
        };
        let payout = |burn: i128| burn * assets_sf / (7 * Q60);
        for held in 1..=7 {
            let assets = payout(held);
            assert_eq!(rate.assets(&e, held), assets);
            assert_eq!(rate.burn(&e, held, i128::MAX), held);
            for limit in 0..=assets + 1 {
                let payable = (0..=held)
                    .map(payout)
                    .filter(|&n| n <= limit)
                    .max()
                    .unwrap();
                assert_eq!(rate.withdrawable_assets(&e, assets, limit), payable);
                let burn = if limit >= assets {
                    held
                } else {
                    (0..=held).find(|&n| payout(n) >= limit).unwrap()
                };
                assert_eq!(rate.burn(&e, held, limit), burn);
                assert_eq!(rate.shares(&e, Floor, limit), limit * 7 * Q60 / assets_sf);
            }
        }
    }
}

// Ten receipts at par, four redeemed. Change one settlement value per test.
fn settle(reported: Option<u64>, received: i128, remaining: i128) {
    use crate::{unit::listing::configuration, State, XoxnoVault};
    use soroban_sdk::token::StellarAssetClient;

    let e = Env::default();
    e.mock_all_auths();
    let (params, protocol) = configuration(&e);
    let asset = StellarAssetClient::new(&e, &params.asset);
    let id = e.register(XoxnoVault, (params, protocol));
    // Existing idle funds must be excluded from the provider payout.
    asset.mint(&id, &5);
    let withdrawal = e.as_contract(&id, || {
        let state = State::load(&e);
        let rate = Rate {
            assets_sf: 10 * Q60,
            issued: 10,
        };
        rate.withdrawal(&e, &state, 10, 4)
    });
    asset.mint(&id, &received);
    e.as_contract(&id, || {
        withdrawal.verify(&e, &State::load(&e), reported, || remaining);
    });
}

#[test]
fn settlement_matches_the_quote_and_both_balances() {
    settle(Some(4), 4, 6);
}

#[test]
#[should_panic(expected = "Error(Contract, #920)")]
fn settlement_requires_a_decoded_payout() {
    settle(None, 4, 6);
}

#[test]
#[should_panic(expected = "Error(Contract, #920)")]
fn settlement_rejects_a_different_reported_payout() {
    settle(Some(3), 4, 6);
}

#[test]
#[should_panic(expected = "Error(Contract, #920)")]
fn settlement_requires_the_quoted_cash() {
    settle(Some(4), 3, 6);
}

#[test]
#[should_panic(expected = "Error(Contract, #920)")]
fn settlement_requires_the_quoted_receipt_burn() {
    settle(Some(4), 4, 7);
}
