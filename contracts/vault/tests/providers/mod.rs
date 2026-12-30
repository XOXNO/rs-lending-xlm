//! Native ABI fixtures for states that the deployed provider snapshots cannot select.
//! Keep the real vault, asset token, executable checks and provider clients in the loop.
extern crate std;

use super::field;
type Fields = super::Fields;
use crate::{unit::listing::configuration, State, XoxnoVault};
use soroban_sdk::{
    testutils::ContractFunctionSet,
    token::{StellarAssetClient, TokenClient},
    vec, Address, BytesN, Env, Executable, FromVal, IntoVal, Map, Symbol, Val, Vec,
};
use std::{cell::Cell, rc::Rc};

struct Endpoint<F>(F);

impl<F: Fn(&str, &Env, &[Val]) -> Val> ContractFunctionSet for Endpoint<F> {
    fn call(&self, method: &str, e: Env, args: &[Val]) -> Option<Val> {
        (method != "__constructor").then(|| (self.0)(method, &e, args))
    }
}

pub(crate) fn register(e: &Env, respond: impl Fn(&str, &Env, &[Val]) -> Val + 'static) -> Address {
    e.register(Endpoint(respond), ())
}

fn pin(address: &Address) -> BytesN<32> {
    let Some(Executable::Wasm(hash)) = address.executable() else {
        panic!("expected a registered contract")
    };
    hash
}

pub(crate) fn fixture() -> (Env, Address, State) {
    let e = Env::default();
    e.mock_all_auths();
    let (params, protocol) = configuration(&e);
    let id = e.register(XoxnoVault, (params, protocol));
    let state = e.as_contract(&id, || State::load(&e));
    (e, id, state)
}

pub(crate) fn fund(e: &Env, s: &State, recipient: &Address, amount: i128) {
    StellarAssetClient::new(e, &s.asset).mint(recipient, &amount);
}

macro_rules! fields {
    ($e:expr, $($key:literal => $value:expr),+ $(,)?) => {{
        let mut fields = Fields::new($e);
        $(fields.set(Symbol::new($e, $key), ($value).into_val($e));)+
        fields
    }};
}

macro_rules! rejected {
    ($name:ident, $body:expr) => {
        #[test]
        #[should_panic(expected = "Error(Contract, #920)")]
        fn $name() {
            $body;
        }
    };
}

mod blend;
mod kamino;
pub(crate) use fields;
