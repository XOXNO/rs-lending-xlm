//! Run with `make test-soroswap-replay`. Only the pair and tokens come from mainnet.
//! The router is a fresh local build with default fees. Authorization is mocked.

use kanatoko::mainnet;
use kanatoko::soroban_sdk::{self, contracttype, token, vec, xdr::ToXdr, Address, Bytes, Env, Vec};

mod router {
    use kanatoko::soroban_sdk;

    soroban_sdk::contractimport!(file = "../../artifacts/wasm/deploy/aggregator.wasm");
}

const USDC: &str = "CCW67TSZV3SSS2HXMBQ5JFGCKJNXKZM7UQUWUZPUTHXSTZLEO7SJMI75";
const XLM: &str = "CAS3J7GYLGXMF6TDJBBYYSE3HQ6BBSMLNUQ34T6TZMYMW2EVH34XOWMA";
const PAIR: &str = "CAM7DY53G63XA4AJRS24Z6VFYAFSSF76C3RZ45BE5YU3FQS5255OOABP";

const SOROSWAP: u8 = 0;
const WEIGHT_1: u8 = 3; // Mode::Fixed(1), the weight at amounts[1].

// execute_strategy takes Bytes. The payload type is internal to the SDK 28 router.
#[contracttype]
struct StrategyPayload {
    amounts: Vec<i128>,
    assets: Vec<Address>,
    ops: Bytes,
}

fn payload(env: &Env, usdc: Address, xlm: Address, pair: Address, payout: i128) -> Bytes {
    // Same encoding as tests/unit/reverse_execution.rs. One hop, no referral.
    let header = [2, 0, 1, 0, 0, 0, 0, 0, 1, 0];
    let mut ops = Bytes::from_slice(env, &header);
    ops.extend_from_slice(&[SOROSWAP, WEIGHT_1, 2, 0, 1]);
    StrategyPayload {
        amounts: vec![env, payout, 1_i128],
        assets: vec![env, usdc, xlm, pair],
        ops,
    }
    .to_xdr(env)
}

#[test]
fn soroswap_exact_output_reprices_the_second_fill_and_refunds_unused_input() {
    mainnet()
        .cache("fixtures/xlm-usdc-66027696.json")
        .offline()
        .run(|fork| {
            fork.mock_all_auths();
            let env = fork.env();
            let sender = fork.local_account("xoxno-swap");
            fork.fund_local_account(&sender, 100_000_000);
            let admin = fork.local_account("xoxno-admin");
            let address = fork.deploy(router::WASM, (admin,));
            let client = router::Client::new(env, &address);
            let usdc = fork.contract(USDC);
            let xlm = fork.contract(XLM);
            let pair = fork.contract(PAIR);
            let cap = 100_000_000_i128;
            let payout = 500_000_000_i128;
            fork.invoke::<()>(&usdc, "trust", (sender.clone(),));
            fork.invoke::<()>(&usdc, "set_authorized", (sender.clone(), true));
            fork.invoke::<()>(&usdc, "mint", (sender.clone(), 2 * cap));

            let input = token::Client::new(env, &usdc);
            let output = token::Client::new(env, &xlm);
            let reserves = || fork.invoke::<(i128, i128)>(&pair, "get_reserves", ());
            let route = payload(env, usdc, xlm, pair.clone(), payout);
            let before = reserves();
            let initial_xlm = output.balance(&sender);
            assert_eq!(client.execute_strategy(&sender, &cap, &route), payout);

            // The pair lists XLM first. The sender retains the second cap plus the refund.
            let first = reserves();
            let spent = first.1 - before.1;
            assert_eq!(spent, 57_915_454);
            assert_eq!(before.0 - first.0, payout);
            assert_eq!(output.balance(&sender) - initial_xlm, payout);
            assert_eq!(input.balance(&sender), 2 * cap - spent);

            // The first fill moved the pair. Its exact cost no longer buys 50 XLM.
            let err = client
                .try_execute_strategy(&sender, &spent, &route)
                .unwrap_err()
                .unwrap();
            assert_eq!(err, router::Error::SlippageExceeded.into());
            assert_eq!(reserves(), first);
            assert_eq!(input.balance(&sender), 2 * cap - spent);
            assert_eq!(output.balance(&sender), initial_xlm + payout);

            assert_eq!(client.execute_strategy(&sender, &cap, &route), payout);
            let second_spend = reserves().1 - first.1;
            assert_eq!(second_spend, 58_518_555);
            assert_eq!(input.balance(&sender), 2 * cap - spent - second_spend);
            assert_eq!(output.balance(&sender), initial_xlm + 2 * payout);
        })
        .unwrap();
}
