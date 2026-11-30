#![no_std]

//! Deterministic router counterparty for the linked strategy replay.

use soroban_sdk::{contract, contractimpl, token, xdr::FromXdr, Address, Bytes, Env};

#[contract]
pub struct StrategyReplayRouter;

#[contractimpl]
impl StrategyReplayRouter {
    pub fn execute_strategy(env: Env, sender: Address, total_in: i128, swap_xdr: Bytes) -> i128 {
        sender.require_auth();
        let (input, output, returned_input, paid_output, reported_output) =
            <(Address, Address, i128, i128, i128)>::from_xdr(&env, &swap_xdr).unwrap();
        let router = env.current_contract_address();
        let input = token::Client::new(&env, &input);
        input.transfer(&sender, &router, &total_in);
        if returned_input > 0 {
            input.transfer(&router, &sender, &returned_input);
        }
        if paid_output > 0 {
            token::Client::new(&env, &output).transfer(&router, &sender, &paid_output);
        }
        reported_output
    }
}
