//! Stand-in for `common::errors`, limited to the variants the included files
//! raise. Codes match `common/src/errors.rs`. (The production enums are
//! `#[contracterror]` types; error codes are not modelled by the Lean proofs,
//! which treat every `panic_with_error!` as an abort.)

use soroban_sdk::Error;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum GenericError {
    AssetsAreTheSame = 7,
    WrongToken = 8,
    AccountNotInMarket = 13,
    AmountMustBePositive = 14,
    InvalidPayments = 16,
    AccountNotFound = 24,
    AccountModeMismatch = 25,
    PoolNotInitialized = 30,
    MathOverflow = 33,
    InternalError = 34,
    BlendPoolNotApproved = 42,
    HubNotActive = 43,
    NotAuthorized = 44,
    PositionNftNotSet = 53,
    DivisionByZero = 55,
}

impl From<GenericError> for Error {
    fn from(e: GenericError) -> Self {
        Error::from_contract_error(e as u32)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum CollateralError {
    InsufficientCollateral = 100,
    HealthFactorTooHigh = 101,
    HealthFactorTooLow = 102,
    NotCollateral = 104,
    AssetNotBorrowable = 107,
    PositionLimitExceeded = 109,
    InvalidPositionMode = 111,
    DebtPositionNotFound = 120,
    CannotCleanBadDebt = 114,
    CollateralPositionNotFound = 121,
    CannotCloseWithRemainingDebt = 122,
    MinBorrowCollateralNotMet = 126,
    SelfLiquidationNotAllowed = 133,
    InvalidLiquidationCurve = 134,
}

impl From<CollateralError> for Error {
    fn from(e: CollateralError) -> Self {
        Error::from_contract_error(e as u32)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum OracleError {
    NoAccumulator = 211,
    OracleNotConfigured = 216,
}

impl From<OracleError> for Error {
    fn from(e: OracleError) -> Self {
        Error::from_contract_error(e as u32)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum SpokeError {
    SpokeNotFound = 300,
    SpokeDeprecated = 301,
    SpokeMismatch = 310,
    SpokeSupplyCapReached = 311,
    SpokeBorrowCapReached = 312,
    SpokeAssetPaused = 315,
    SpokeAssetFrozen = 316,
    SpokeAssetSeizureHalted = 318,
}

impl From<SpokeError> for Error {
    fn from(e: SpokeError) -> Self {
        Error::from_contract_error(e as u32)
    }
}

#[repr(u32)]
pub enum FlashLoanError {
    FlashLoanOngoing = 400,
    FlashloanNotEnabled = 401,
    InvalidFlashloanReceiver = 412,
}

#[repr(u32)]
pub enum StrategyError {
    ConvertStepsRequired = 500,
    RouterOverspend = 501,
    NoSwapOutput = 502,
    CollateralRequired = 503,
    CollateralMinimumNotMet = 504,
    FlashPositionClosed = 505,
}
