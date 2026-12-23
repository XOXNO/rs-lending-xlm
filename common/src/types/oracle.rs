//! Oracle types shared by the price aggregator and its callers: asset references, tolerance
//! bands, read modes, the raw and typed forms of a resolved price, and the price status.

use soroban_sdk::{contracttype, Address, Env, String, Symbol};

use crate::math::fp::Wad;

/// Identifies the underlying asset a price feed reports on, in whichever form the source
/// provider expects: a Stellar contract address, a symbol, or a string identifier.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum OracleAssetRef {
    Stellar(Address),

    Symbol(Symbol),

    String(String),
}

/// Basis-point band around a reference price within which a second source's reading is
/// considered non-deviant. Only `upper_ratio_bps` is read at price time. The deviation check
/// divides the larger leg by the smaller and compares that ratio, so the band is already
/// direction-symmetric. `lower_ratio_bps` is the stored reciprocal half, validated at
/// configuration time to equal `BPS * BPS / upper_ratio_bps` (half up) and never consulted on
/// a read.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct OracleTolerance {
    pub upper_ratio_bps: u32,

    pub lower_ratio_bps: u32,
}

/// How a feed is sampled: a spot read, or `Twap(records)`, the equal-weight mean of
/// returned history covering the requested window. The observation count may vary.
/// `Twap` is not time-weighted.
#[contracttype]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum OracleReadMode {
    Spot,

    Twap(u32),
}

/// Wire form of a resolved price: WAD-scaled price, the asset's token decimals, and the
/// timestamp the price was observed at.
#[contracttype]
#[derive(Clone, Debug)]
pub struct PriceFeedRaw {
    pub price_wad: i128,

    pub asset_decimals: u32,

    pub timestamp: u64,
}

/// Detailed result of resolving an asset's price: the blended final price, the individual
/// primary and secondary leg prices, the timestamp of the older leg, flags for
/// staleness, cross-source deviation, and overall validity, and the `OracleError`
/// discriminant that made the price unusable, if any.
///
/// `error_code` is the only field that distinguishes *why* an invalid price failed.
/// A resolution error (for example a nested reference leg going stale) zeroes every
/// other field, including `stale` and `deviation`, so those flags cannot be read as
/// evidence that staleness and deviation were ruled out.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PriceStatus {
    pub final_wad: i128,

    pub primary_wad: i128,

    pub secondary_wad: i128,

    pub price_timestamp: u64,

    pub stale: bool,

    pub deviation: bool,

    pub valid: bool,

    pub error_code: Option<u32>,
}

impl PriceStatus {
    /// Returns a zeroed, `valid: false` status used when a price could not be resolved.
    pub fn unusable() -> Self {
        Self {
            final_wad: 0,
            primary_wad: 0,
            secondary_wad: 0,
            price_timestamp: 0,
            stale: false,
            deviation: false,
            valid: false,
            error_code: None,
        }
    }
}

/// Typed, in-memory form of a resolved price: a `Wad` price alongside the asset's token
/// decimals and observation timestamp.
#[derive(Clone, Copy, Debug)]
pub struct PriceFeed {
    pub price: Wad,
    pub asset_decimals: u32,
    pub timestamp: u64,
}

impl PriceFeed {
    /// Converts a raw token amount (scaled by `asset_decimals`) to its WAD-scaled USD value
    /// at this feed's price, rounding half up.
    pub fn usd_value_wad(self, env: &Env, token_amount: i128) -> Wad {
        Wad::from_token(env, token_amount, self.asset_decimals).mul(env, self.price)
    }
}

impl From<&PriceFeedRaw> for PriceFeed {
    fn from(r: &PriceFeedRaw) -> Self {
        Self {
            price: Wad::from(r.price_wad),
            asset_decimals: r.asset_decimals,
            timestamp: r.timestamp,
        }
    }
}

impl From<&PriceFeed> for PriceFeedRaw {
    fn from(t: &PriceFeed) -> Self {
        Self {
            price_wad: t.price.raw(),
            asset_decimals: t.asset_decimals,
            timestamp: t.timestamp,
        }
    }
}

#[cfg(test)]
#[path = "../../tests/types/oracle.rs"]
mod tests;
