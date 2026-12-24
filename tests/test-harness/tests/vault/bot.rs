//! Attacker contract. It holds only its own authority: every test that uses it
//! first drops the harness's mocked auths.
use soroban_sdk::auth::{ContractContext, InvokerContractAuthEntry, SubContractInvocation};
use soroban_sdk::{
    contract, contractimpl, token::TokenClient, vec, Address, Env, IntoVal, Symbol, Val, Vec,
};
use xoxno_vault::XoxnoVaultClient;

use crate::helpers::Fixture;

#[contract]
pub struct Bot;

fn approve_pull(e: &Env, asset: &Address, vault: &Address, amount: i128) {
    let me = e.current_contract_address();
    e.authorize_as_current_contract(vec![
        e,
        InvokerContractAuthEntry::Contract(SubContractInvocation {
            context: ContractContext {
                contract: asset.clone(),
                fn_name: Symbol::new(e, "transfer"),
                args: (me, vault.clone(), amount).into_val(e),
            },
            sub_invocations: Vec::new(e),
        }),
    ]);
}

#[contractimpl]
impl Bot {
    /// Any call, with the bot as the direct invoker.
    pub fn call(e: Env, to: Address, f: Symbol, args: Vec<Val>) -> Val {
        e.invoke_contract(&to, &f, args)
    }

    /// Runs `ops` in one transaction. Codes: 0 deposit, 1 mint, 2 withdraw,
    /// 3 redeem, 4 burn, 5 donate, 6 harvest, 7 transfer to self.
    /// Refused operations are skipped. Returns how many succeeded.
    pub fn chain(e: Env, vault: Address, ops: Vec<(u32, i128)>) -> u32 {
        let me = e.current_contract_address();
        let v = XoxnoVaultClient::new(&e, &vault);
        let asset = v.query_asset();
        let mut done = 0;
        for (op, x) in ops.iter() {
            let ok = match op {
                0 => {
                    approve_pull(&e, &asset, &vault, x);
                    matches!(v.try_deposit(&x, &me, &me, &me), Ok(Ok(_)))
                }
                1 => {
                    let quoted = v.try_preview_mint(&x);
                    if let Ok(Ok(cost)) = quoted {
                        approve_pull(&e, &asset, &vault, cost);
                        matches!(v.try_mint(&x, &me, &me, &me), Ok(Ok(_)))
                    } else {
                        false
                    }
                }
                2 => matches!(v.try_withdraw(&x, &me, &me, &me), Ok(Ok(_))),
                3 => matches!(v.try_redeem(&x, &me, &me, &me), Ok(Ok(_))),
                4 => matches!(v.try_burn(&me, &x), Ok(Ok(_))),
                5 => matches!(
                    TokenClient::new(&e, &asset).try_transfer(&me, &vault, &x),
                    Ok(Ok(_))
                ),
                6 => matches!(v.try_harvest_fees(), Ok(Ok(_))),
                _ => matches!(v.try_transfer(&me, &me, &x), Ok(Ok(_))),
            };
            done += ok as u32;
        }
        done
    }
}

impl Fixture {
    pub fn bot(&self, amount: i128) -> Address {
        let id = self.t.env.register(Bot, ());
        soroban_sdk::token::StellarAssetClient::new(&self.t.env, &self.usdc).mint(&id, &amount);
        id
    }

    /// One attacker transaction with no signature from anybody.
    pub fn chain(&self, bot: &Address, ops: &[(u32, i128)]) -> u32 {
        let e = &self.t.env;
        e.set_auths(&[]);
        let done = BotClient::new(e, bot).chain(&self.id, &Vec::from_slice(e, ops));
        e.mock_all_auths_allowing_non_root_auth();
        done
    }

    /// One call as the bot. `true` when it succeeded.
    pub fn as_bot(&self, bot: &Address, to: &Address, f: &str, args: Vec<Val>) -> bool {
        let e = &self.t.env;
        e.set_auths(&[]);
        let r = BotClient::new(e, bot).try_call(to, &Symbol::new(e, f), &args);
        e.mock_all_auths_allowing_non_root_auth();
        matches!(r, Ok(Ok(_)))
    }
}
