extern crate std;

use crate::test_support::{hub, init_ledger};
use crate::{LiquidityPool, LiquidityPoolClient};
use common::constants::RAY;
use common::types::{MarketParamsRaw, PoolAction, PoolSupplyEntry, ScaledPositionRaw};
use soroban_sdk::testutils::{Address as _, Events as _};
use soroban_sdk::xdr::{ContractEventBody, Int128Parts, ScVal};
use soroban_sdk::{token, vec, Address, Env};

struct TestSetup {
    env: Env,
    contract: Address,
    asset: Address,
}

impl TestSetup {
    fn new() -> Self {
        let env = Env::default();
        env.mock_all_auths();
        init_ledger(&env);

        let admin = Address::generate(&env);
        let asset = env
            .register_stellar_asset_contract_v2(admin.clone())
            .address();
        let params = MarketParamsRaw {
            max_borrow_rate: 2 * RAY,
            base_borrow_rate: RAY / 100,
            slope1: RAY / 10,
            slope2: RAY / 5,
            slope3: RAY / 2,
            mid_utilization: RAY / 2,
            optimal_utilization: RAY * 8 / 10,
            max_utilization: RAY * 95 / 100,
            reserve_factor: 1_000,
            is_flashloanable: false,
            flashloan_fee: 0,
            asset_id: asset.clone(),
            asset_decimals: 7,
        };
        let contract = env.register(LiquidityPool, (admin.clone(),));
        LiquidityPoolClient::new(&env, &contract).create_market(&0u32, &params);

        let tok_admin = token::StellarAssetClient::new(&env, &asset);
        tok_admin.mint(&contract, &1_000_000_000);

        Self {
            env,
            contract,
            asset,
        }
    }

    fn client(&self) -> LiquidityPoolClient<'_> {
        LiquidityPoolClient::new(&self.env, &self.contract)
    }
}

fn make_action(position_scaled: i128, amount: i128, asset: &Address) -> PoolAction {
    PoolAction {
        position: ScaledPositionRaw {
            scaled_amount: position_scaled,
        },
        amount,
        hub_asset: hub(asset),
    }
}

#[test]
fn test_bulk_supply_returns_input_ordered_mutations() {
    let t = TestSetup::new();
    let client = t.client();

    let entry1 = PoolSupplyEntry {
        action: make_action(0, 100_000_000, &t.asset),
    };
    // The same token on a second hub is a distinct market.
    let params = t.client().get_sync_data(&hub(&t.asset)).params;
    t.client().create_market(&1u32, &params);
    let mut action2 = make_action(0, 50_000_000, &t.asset);
    action2.hub_asset.hub_id = 1;
    let second_key = action2.hub_asset.clone();
    let entry2 = PoolSupplyEntry { action: action2 };
    let results = client.supply(&vec![&t.env, entry1, entry2]);
    assert_eq!(results.len(), 2);
    assert_eq!(results.get(0).unwrap().actual_amount, 100_000_000);
    assert_eq!(results.get(1).unwrap().actual_amount, 50_000_000);
    let events = t.env.events().all();
    assert_eq!(events.events().len(), 1);
    let ContractEventBody::V0(body) = &events.events()[0].body;
    let ScVal::Vec(Some(updates)) = &body.data else {
        panic!("expected market snapshot batch");
    };
    assert_eq!(updates.len(), 2);
    for (update, hub_id, receipt) in [(&updates[0], 0, 100_000_000), (&updates[1], 1, 50_000_000)] {
        let ScVal::Vec(Some(fields)) = update else {
            panic!("expected market snapshot");
        };
        assert_eq!(fields[0], ScVal::U32(hub_id));
        assert_eq!(fields[5], ScVal::I128(Int128Parts { hi: 0, lo: receipt }));
    }
    assert_eq!(client.get_sync_data(&hub(&t.asset)).state.cash, 100_000_000);
    assert_eq!(client.get_sync_data(&second_key).state.cash, 50_000_000);
}
