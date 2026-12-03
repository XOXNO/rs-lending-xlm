//! Stand-in for the part of `soroban-sdk` that the controller liquidation math
//! and `common/src/{math,rates}` use: `Env`, `I256`, `Address`, `Vec`, `Map`,
//! `panic_with_error!` and `assert_with_error!`. Copied from
//! `verification/aeneas/shim` (the rates crate) and extended with the
//! collection types.
//!
//! Charon translates only the *signatures* of items from this crate, so to
//! Aeneas every operation here is an opaque function. Their meaning is given
//! once, in `lean/ControllerAeneas/FunsExternal.lean`: `I256` as exact integer
//! arithmetic with the host's 256-bit overflow traps (as in the rates crate).
//! The Rust bodies below exist only so the crate compiles and are never
//! executed.
#![no_std]

/// Stateless environment. Nothing in the verified files reads host state.
#[derive(Clone, Copy, Debug, Default)]
pub struct Env;

pub struct Storage;
pub struct Instance;

impl Env {
    pub fn storage(&self) -> Storage {
        unimplemented!("opaque: Soroban storage handle")
    }
}

impl Storage {
    pub fn instance(&self) -> Instance {
        unimplemented!("opaque: Soroban instance storage")
    }
}

impl Instance {
    pub fn get<K, V>(&self, _key: &K) -> Option<V> {
        unimplemented!("opaque: Soroban instance storage read and decode")
    }
}


/// Opaque byte payload passed from a typed entry to its operation.
#[derive(Clone)]
pub struct Bytes;

impl Bytes {
    pub fn is_empty(&self) -> bool {
        todo!()
    }
}

/// A contract error, as `#[contracterror]` enums convert into.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Error {
    pub code: u32,
}

impl Error {
    pub const fn from_contract_error(code: u32) -> Self {
        Error { code }
    }
}

/// Mirrors `soroban_sdk::panic_with_error!`: aborts the invocation. Aeneas
/// translates the `panic!` to failure, so a proof that a function returns
/// `ok` is a proof that it does not abort. (The error code itself is checked
/// by the Kani harnesses, not here.)
#[macro_export]
macro_rules! panic_with_error {
    ($env:expr, $error:expr) => {{
        let _ = &$env;
        let _ = $error;
        panic!("contract error")
    }};
}

/// 256-bit signed integer backed by host functions. Opaque to Aeneas.
#[derive(Clone, Debug)]
pub struct I256 {
    _opaque: [u64; 4],
}

impl I256 {
    pub fn from_i128(_env: &Env, _i: i128) -> Self {
        unimplemented!("host function")
    }
    pub fn to_i128(&self) -> Option<i128> {
        unimplemented!("host function")
    }
    pub fn add(&self, _other: &I256) -> I256 {
        unimplemented!("host function")
    }
    pub fn sub(&self, _other: &I256) -> I256 {
        unimplemented!("host function")
    }
    pub fn mul(&self, _other: &I256) -> I256 {
        unimplemented!("host function")
    }
    pub fn div(&self, _other: &I256) -> I256 {
        unimplemented!("host function")
    }
    pub fn rem_euclid(&self, _other: &I256) -> I256 {
        unimplemented!("host function")
    }
}

impl PartialEq for I256 {
    fn eq(&self, _other: &Self) -> bool {
        unimplemented!("host function")
    }
}

impl PartialOrd for I256 {
    fn partial_cmp(&self, _other: &Self) -> Option<core::cmp::Ordering> {
        unimplemented!("host function")
    }
}

/// Mirrors `soroban_sdk::assert_with_error!`: aborts unless the condition holds.
#[macro_export]
macro_rules! assert_with_error {
    ($env:expr, $cond:expr, $error:expr) => {{
        if !($cond) {
            $crate::panic_with_error!($env, $error);
        }
    }};
}

// ---------------------------------------------------------------------------
// Collections. Only the methods the included controller files call. Each is a
// host object in Soroban; here every method is opaque and
// `lean/ControllerAeneas/FunsExternal.lean` models `Vec<T>` as a Lean list
// (index 0 = front) and `Map<K, V>` as an association list in key order.
// ---------------------------------------------------------------------------

/// A contract address. Opaque: the verified code only copies and compares it.
#[derive(Clone, Debug)]
pub struct Address {
    _opaque: u64,
}

pub enum Executable {
    Wasm(BytesN<32>),
    StellarAsset,
    Account,
}

/// Fixed length opaque SDK byte value used by executable classification.
pub struct BytesN<const N: usize>;

impl Address {
    pub fn executable(&self) -> Option<Executable> {
        unimplemented!("opaque: SDK executable lookup")
    }

    pub fn require_auth(&self) {
        unimplemented!("opaque: Soroban authorization")
    }
}

impl PartialEq for Address {
    fn eq(&self, _other: &Self) -> bool {
        unimplemented!("host function")
    }
}

impl Eq for Address {}

/// `soroban_sdk::Vec<T>`: a host-managed growable array.
#[derive(Clone, Debug)]
pub struct Vec<T> {
    _opaque: core::marker::PhantomData<T>,
}

impl<T> Vec<T> {
    pub fn from_array<const N: usize>(_env: &Env, _items: [T; N]) -> Self {
        unimplemented!("opaque: Soroban vector allocation and element encoding")
    }

    pub fn new(_env: &Env) -> Self {
        unimplemented!("host function")
    }
    pub fn len(&self) -> u32 {
        unimplemented!("host function")
    }
    pub fn is_empty(&self) -> bool {
        unimplemented!("host function")
    }
    pub fn get(&self, _i: u32) -> Option<T> {
        unimplemented!("host function")
    }
    pub fn get_unchecked(&self, _i: u32) -> T {
        unimplemented!("host function")
    }
    pub fn set(&mut self, _i: u32, _v: T) {
        unimplemented!("host function")
    }
    pub fn remove(&mut self, _i: u32) -> Option<()> {
        unimplemented!("host function")
    }
    pub fn push_back(&mut self, _x: T) {
        unimplemented!("host function")
    }
    pub fn append(&mut self, _other: &Vec<T>) {
        unimplemented!("host function")
    }
    pub fn iter(&self) -> VecIter<T> {
        unimplemented!("host function")
    }
    pub fn contains(&self, _x: &T) -> bool {
        unimplemented!("host function")
    }
}

/// Front-to-back iterator over a `Vec<T>`.
pub struct VecIter<T> {
    _opaque: core::marker::PhantomData<T>,
}

impl<T> Iterator for VecIter<T> {
    type Item = T;
    fn next(&mut self) -> Option<T> {
        unimplemented!("host function")
    }
}

impl<T> IntoIterator for Vec<T> {
    type Item = T;
    type IntoIter = VecIter<T>;
    fn into_iter(self) -> VecIter<T> {
        unimplemented!("host function")
    }
}

impl<T> IntoIterator for &Vec<T> {
    type Item = T;
    type IntoIter = VecIter<T>;
    fn into_iter(self) -> VecIter<T> {
        unimplemented!("host function")
    }
}

// Marker stand-ins for SDK value conversion bounds on generic map helpers.
// This shim never converts SDK values. Lean models the map operations.
pub struct Val;
pub trait IntoVal<E, V> {
    fn into_val(&self, _env: &E) -> V {
        unimplemented!("typed SDK encoding")
    }
}
impl IntoVal<Env, Vec<Val>> for (Address, u64, Address, i128, i128, i128, Address, Bytes) {}
pub trait TryFromVal<E, V> {}
impl<T> IntoVal<Env, Val> for T {}
impl<T> TryFromVal<Env, Val> for T {}

/// `soroban_sdk::Map<K, V>`: a host-managed ordered map.
#[derive(Clone, Debug)]
pub struct Map<K, V> {
    _opaque: core::marker::PhantomData<(K, V)>,
}

impl<K, V> Map<K, V> {
    pub fn new(_env: &Env) -> Self {
        unimplemented!("host function")
    }
    pub fn get(&self, _k: K) -> Option<V> {
        unimplemented!("host function")
    }
    pub fn set(&mut self, _k: K, _v: V) {
        unimplemented!("host function")
    }
    pub fn len(&self) -> u32 {
        unimplemented!("host function")
    }
    pub fn is_empty(&self) -> bool {
        unimplemented!("host function")
    }
    pub fn contains_key(&self, _k: K) -> bool {
        unimplemented!("host function")
    }
    pub fn remove(&mut self, _k: K) -> Option<()> {
        unimplemented!("host function")
    }
    pub fn keys(&self) -> Vec<K> {
        unimplemented!("host function")
    }
    pub fn iter(&self) -> VecIter<(K, V)> {
        unimplemented!("host function")
    }
}

/// Only the extracted iterator stand-ins need a dummy allocation environment.
pub fn empty_env() -> Env {
    Env
}

impl Env {
    pub fn current_contract_address(&self) -> Address {
        unimplemented!("opaque: current Soroban contract address")
    }
}

pub mod token {
    use crate::{Address, Env};

    pub struct Client<'a>(core::marker::PhantomData<&'a Env>);

    impl<'a> Client<'a> {
        pub fn new(_env: &'a Env, _asset: &Address) -> Self {
            unimplemented!("opaque: token client construction")
        }

        pub fn balance(&self, _holder: &Address) -> i128 {
            unimplemented!("opaque: token balance observation")
        }

        pub fn transfer(&self, _from: &Address, _to: &Address, _amount: &i128) {
            unimplemented!("opaque: token transfer")
        }
    }
}

pub struct Symbol;

impl Symbol {
    pub fn new(_env: &Env, _name: &str) -> Self {
        unimplemented!("typed SDK Symbol")
    }
}

impl Env {
    pub fn invoke_contract<T>(&self, _callee: &Address, _symbol: &Symbol, _arguments: Vec<Val>) -> T {
        unimplemented!("typed SDK child call")
    }
}

#[macro_export]
macro_rules! vec {
    ($env:expr $(,)?) => { $crate::Vec::new($env) };
    ($env:expr, $($x:expr),+ $(,)?) => { $crate::Vec::from_array($env, [$($x),+]) };
}
