#![no_std]

mod contract;

pub use contract::{PositionNft, PositionNftClient};

#[cfg(test)]
#[path = "../tests/unit.rs"]
mod test;
