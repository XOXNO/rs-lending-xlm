//! Source-checked typed calls through the SDK-generated Position NFT client.

use soroban_sdk::{Address, Env, Error};

pub struct ConversionError;

pub enum InvokeError {
    Abort,
    Contract(u32),
}

pub struct PositionNftClient<'a> {
    env: &'a Env,
    contract: &'a Address,
}

impl<'a> PositionNftClient<'a> {
    fn new(env: &'a Env, contract: &'a Address) -> Self {
        Self { env, contract }
    }

    fn mint(&self, _to: &Address) -> u32 {
        unimplemented!("opaque: SDK NFT mint invocation and u32 return conversion")
    }

    fn try_owner_of(&self, _token_id: &u32) -> Result<Result<Address, ConversionError>, Result<Error, InvokeError>> {
        unimplemented!("opaque: SDK try-invocation and returned address conversion")
    }
}

/// Mints a position NFT and widens its sequential `u32` ID to a `u64` account ID.
pub(crate) fn nft_mint_call(env: &Env, nft: &Address, to: &Address) -> u64 {
    u64::from(PositionNftClient::new(env, nft).mint(to))
}

/// Returns current NFT ownership. Out-of-range IDs, missing tokens, and failed
/// lookups return `None`, so ownership checks fail closed.
pub(crate) fn nft_try_owner_of_call(env: &Env, nft: &Address, account_id: u64) -> Option<Address> {
    let token_id = u32::try_from(account_id).ok()?;
    match PositionNftClient::new(env, nft).try_owner_of(&token_id) {
        Ok(Ok(owner)) => Some(owner),
        _ => None,
    }
}

pub(crate) fn nft_burn_call(_env: &Env, _nft: &Address, _account_id: u64) {
    unimplemented!("opaque: Position NFT burn")
}
