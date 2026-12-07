//! Stand-in for `soroban-sdk` used by the `entrypoints-aeneas` extraction crate.
//!
//! Combines the `I256`, `U256`, `Env`, `Address`, `Vec`, `Map`, `Bytes`, `Val`,
//! `Storage` (`instance`, `persistent`, `temporary`), `token::Client`,
//! `token::StellarAssetClient`, `auth`, and macro surface needed to compile
//! verbatim production Rust from:
//! - `contracts/swap-aggregator/src/`
//! - `contracts/controller/src/strategies/`
//! - `contracts/pool/src/ops/`
//! - `contracts/defindex-strategy/src/`
//!
//! Charon leaves every item in this crate opaque (signatures only). Their Lean
//! meanings live in `verification/aeneas/lean/EntrypointsAeneas/TypesExternal.lean`
//! and `FunsExternal.lean`, with `I256`/`U256`/host effects bridged onto
//! `SorobanLeanAeneas.HostBridge`.
#![no_std]
#![allow(dead_code, unused_variables)]

pub use aeneas_entrypoints_shim_macros::{
    contract, contractclient, contracterror, contractevent, contractimpl, contracttype,
};

/// Host environment handle.
#[derive(Clone, Copy, Debug, Default)]
pub struct Env;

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

/// Mirrors `soroban_sdk::panic_with_error!`: aborts the invocation.
#[macro_export]
macro_rules! panic_with_error {
    ($env:expr, $error:expr) => {{
        let _ = &$env;
        let _ = $error;
        panic!("contract error")
    }};
}

/// Mirrors `soroban_sdk::assert_with_error!`: aborts unless `$cond` holds.
#[macro_export]
macro_rules! assert_with_error {
    ($env:expr, $cond:expr, $error:expr) => {{
        if !($cond) {
            $crate::panic_with_error!($env, $error);
        }
    }};
}

/// Mirrors `soroban_sdk::vec!`.
#[macro_export]
macro_rules! vec {
    ($env:expr $(,)?) => {{
        $crate::Vec::new($env)
    }};
    ($env:expr, $($x:expr),+ $(,)?) => {{
        let mut v = $crate::Vec::new($env);
        $(v.push_back($x);)+
        v
    }};
}

/// Mirrors `soroban_sdk::symbol_short!`.
#[macro_export]
macro_rules! symbol_short {
    ($s:expr) => {{
        $crate::Symbol::short($s)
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

/// 256-bit unsigned integer backed by host functions. Opaque to Aeneas.
#[derive(Clone, Debug)]
pub struct U256 {
    _opaque: [u64; 4],
}

impl U256 {
    pub fn from_u32(_env: &Env, _u: u32) -> Self {
        unimplemented!("host function")
    }
    pub fn from_u128(_env: &Env, _u: u128) -> Self {
        unimplemented!("host function")
    }
    pub fn to_u128(&self) -> Option<u128> {
        unimplemented!("host function")
    }
    pub fn add(&self, _other: &U256) -> U256 {
        unimplemented!("host function")
    }
    pub fn sub(&self, _other: &U256) -> U256 {
        unimplemented!("host function")
    }
    pub fn mul(&self, _other: &U256) -> U256 {
        unimplemented!("host function")
    }
    pub fn checked_mul(&self, _other: &U256) -> Option<U256> {
        unimplemented!("host function")
    }
    pub fn div(&self, _other: &U256) -> U256 {
        unimplemented!("host function")
    }
    pub fn rem_euclid(&self, _other: &U256) -> U256 {
        unimplemented!("host function")
    }
}

impl PartialEq for U256 {
    fn eq(&self, _other: &Self) -> bool {
        unimplemented!("host function")
    }
}

impl Eq for U256 {}

impl PartialOrd for U256 {
    fn partial_cmp(&self, _other: &Self) -> Option<core::cmp::Ordering> {
        unimplemented!("host function")
    }
}

/// A contract or account address. Opaque to Aeneas.
#[derive(Debug)]
pub struct Address {
    _opaque: u64,
}

impl Clone for Address {
    fn clone(&self) -> Self {
        unimplemented!("host object")
    }
}

impl PartialEq for Address {
    fn eq(&self, _other: &Self) -> bool {
        unimplemented!("host function")
    }
}
impl Eq for Address {}

impl Address {
    pub fn require_auth(&self) {
        unimplemented!("host function")
    }
    pub fn executable(&self) -> Option<Executable> {
        unimplemented!("host function")
    }
}

/// Executable kind of an address.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Executable {
    Wasm(BytesN<32>),
    StellarAsset,
    Account,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Bytes {
    _opaque: u64,
}

impl Bytes {
    pub fn new(_env: &Env) -> Self {
        unimplemented!("host object")
    }
    pub fn len(&self) -> u32 {
        unimplemented!("host function")
    }
    pub fn is_empty(&self) -> bool {
        unimplemented!("host function")
    }
    pub fn copy_into_slice(&self, _slice: &mut [u8]) {
        unimplemented!("host function")
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BytesN<const N: usize> {
    _opaque: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Symbol {
    _opaque: u64,
}

impl Symbol {
    pub fn new(_env: &Env, _s: &str) -> Self {
        unimplemented!("host function")
    }
    pub const fn short(_s: &str) -> Self {
        Symbol { _opaque: 0 }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct String {
    _opaque: u64,
}

/// A host value.
#[derive(Clone, Copy, Debug)]
pub struct Val {
    _opaque: u64,
}

pub trait IntoVal<E, T> {
    fn into_val(&self, env: &E) -> T;
}

pub trait TryFromVal<E, V>: Sized {
    type Error;
    fn try_from_val(env: &E, v: &V) -> Result<Self, Self::Error>;
}

impl TryFromVal<Env, Val> for Address {
    type Error = Error;
    fn try_from_val(_env: &Env, _v: &Val) -> Result<Self, Self::Error> {
        unimplemented!("host function")
    }
}

impl TryFromVal<Env, Val> for u32 {
    type Error = Error;
    fn try_from_val(_env: &Env, _v: &Val) -> Result<Self, Self::Error> {
        unimplemented!("host function")
    }
}

impl<A, B, C> IntoVal<Env, Vec<Val>> for (A, B, C) {
    fn into_val(&self, _env: &Env) -> Vec<Val> {
        unimplemented!("host function")
    }
}

impl<A, B, C, D, E2, F> IntoVal<Env, Vec<Val>> for (A, B, C, D, E2, F) {
    fn into_val(&self, _env: &Env) -> Vec<Val> {
        unimplemented!("host function")
    }
}

impl<A, B, C, D, E2, F, G, H> IntoVal<Env, Vec<Val>> for (A, B, C, D, E2, F, G, H) {
    fn into_val(&self, _env: &Env) -> Vec<Val> {
        unimplemented!("host function")
    }
}

/// `soroban_sdk::Vec<T>`: a host-managed growable array.
#[derive(Clone, Debug)]
pub struct Vec<T> {
    _marker: core::marker::PhantomData<T>,
}

impl<T: PartialEq> PartialEq for Vec<T> {
    fn eq(&self, _other: &Self) -> bool {
        unimplemented!("host function")
    }
}

impl<T: Eq> Eq for Vec<T> {}

impl<T> Vec<T> {
    pub fn new(_env: &Env) -> Self {
        unimplemented!("host object")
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
    pub fn pop_back_unchecked(&mut self) -> T {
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
    pub fn get_unchecked(&self, _k: K) -> V {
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

/// Host authorization types (`common::token::authorize_transfer_as_current`).
pub mod auth {
    use super::{Address, Symbol, Val, Vec};

    #[derive(Clone, Debug)]
    pub struct ContractContext {
        pub contract: Address,
        pub fn_name: Symbol,
        pub args: Vec<Val>,
    }

    #[derive(Clone, Debug)]
    pub struct SubContractInvocation {
        pub context: ContractContext,
        pub sub_invocations: Vec<InvokerContractAuthEntry>,
    }

    #[derive(Clone, Debug)]
    pub enum InvokerContractAuthEntry {
        Contract(SubContractInvocation),
    }
}

/// Host storage handles (`Env::storage`).
pub struct Storage {
    _opaque: u64,
}

pub struct Instance {
    _opaque: u64,
}

pub struct Persistent {
    _opaque: u64,
}

pub struct Temporary {
    _opaque: u64,
}

impl Env {
    pub fn current_contract_address(&self) -> Address {
        unimplemented!("host function")
    }
    pub fn invoke_contract<T>(&self, _contract: &Address, _func: &Symbol, _args: Vec<Val>) -> T {
        unimplemented!("host function")
    }
    pub fn authorize_as_current_contract(&self, _auths: Vec<auth::InvokerContractAuthEntry>) {
        unimplemented!("host function")
    }
    pub fn storage(&self) -> Storage {
        unimplemented!("host function")
    }
}

impl Storage {
    pub fn instance(&self) -> Instance {
        unimplemented!("host function")
    }
    pub fn persistent(&self) -> Persistent {
        unimplemented!("host function")
    }
    pub fn temporary(&self) -> Temporary {
        unimplemented!("host function")
    }
}

impl Instance {
    pub fn has<K>(&self, _key: &K) -> bool {
        unimplemented!("host function")
    }
    pub fn get<K, V>(&self, _key: &K) -> Option<V> {
        unimplemented!("host function")
    }
    pub fn set<K, V>(&self, _key: &K, _val: &V) {
        unimplemented!("host function")
    }
    pub fn remove<K>(&self, _key: &K) {
        unimplemented!("host function")
    }
    pub fn extend_ttl(&self, _threshold: u32, _extend_to: u32) {
        unimplemented!("host function")
    }
}

impl Persistent {
    pub fn has<K>(&self, _key: &K) -> bool {
        unimplemented!("host function")
    }
    pub fn get<K, V>(&self, _key: &K) -> Option<V> {
        unimplemented!("host function")
    }
    pub fn set<K, V>(&self, _key: &K, _val: &V) {
        unimplemented!("host function")
    }
    pub fn remove<K>(&self, _key: &K) {
        unimplemented!("host function")
    }
    pub fn extend_ttl<K>(&self, _key: &K, _threshold: u32, _extend_to: u32) {
        unimplemented!("host function")
    }
}

impl Temporary {
    pub fn has<K>(&self, _key: &K) -> bool {
        unimplemented!("host function")
    }
    pub fn get<K, V>(&self, _key: &K) -> Option<V> {
        unimplemented!("host function")
    }
    pub fn set<K, V>(&self, _key: &K, _val: &V) {
        unimplemented!("host function")
    }
    pub fn remove<K>(&self, _key: &K) {
        unimplemented!("host function")
    }
}

pub mod token {
    use super::{Address, Env, Error};

    pub struct Client<'a> {
        _env: &'a Env,
    }

    impl<'a> Client<'a> {
        pub fn new(env: &'a Env, _address: &Address) -> Self {
            Client { _env: env }
        }
        pub fn balance(&self, _id: &Address) -> i128 {
            unimplemented!("host function")
        }
        pub fn allowance(&self, _from: &Address, _spender: &Address) -> i128 {
            unimplemented!("host function")
        }
        pub fn transfer(&self, _from: &Address, _to: &Address, _amount: &i128) {
            unimplemented!("host function")
        }
        pub fn transfer_from(
            &self,
            _spender: &Address,
            _from: &Address,
            _to: &Address,
            _amount: &i128,
        ) {
            unimplemented!("host function")
        }
        pub fn try_transfer(
            &self,
            _from: &Address,
            _to: &Address,
            _amount: &i128,
        ) -> Result<Result<(), Error>, Result<Error, Error>> {
            unimplemented!("host function")
        }
    }

    pub struct StellarAssetClient<'a> {
        _env: &'a Env,
    }

    impl<'a> StellarAssetClient<'a> {
        pub fn new(env: &'a Env, _address: &Address) -> Self {
            StellarAssetClient { _env: env }
        }
        pub fn try_trust(
            &self,
            _id: &Address,
        ) -> Result<Result<(), Error>, Result<Error, Error>> {
            unimplemented!("host function")
        }
    }
}
