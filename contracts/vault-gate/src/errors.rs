//! Gate errors.

use soroban_sdk::contracterror;

#[contracterror]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum GateError {
    /// No checks, too many checks, or an account position past the arguments.
    InvalidConfig = 961,
    /// The gate has no admin.
    Fixed = 962,
    /// The code of a checked contract is not the pinned code.
    CodeChanged = 963,
    /// A check did not return the admitting result.
    Refused = 964,
}
