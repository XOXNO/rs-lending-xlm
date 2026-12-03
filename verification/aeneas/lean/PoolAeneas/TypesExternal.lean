-- Hand-written: the external types Aeneas leaves abstract. Trusted base.
-- Copied from RatesAeneas/TypesExternal.lean (I256) and extended for the pool
-- extraction (Address, array iterator).
module
public import Aeneas
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error
set_option linter.dupNamespace false
set_option linter.hashCommand false
set_option linter.unusedVariables false
set_option linter.style.whitespace false
set_option linter.style.setOption false
set_option linter.style.longLine false
set_option linter.internalConstructors false

/-- The host's 256-bit signed integer, as a mathematical integer. Every value
the verified code builds comes from `from_i128` or from an operation in
`FunsExternal.lean` that traps (fails) unless its exact result lies in
`[-2^255, 2^255)`, so plain `Int` with those range checks is the host
type's arithmetic. -/
@[reducible, rust_type "aeneas_pool_shim::I256"]
def aeneas_pool_shim.I256 : Type := Int

/-- `soroban_sdk::Address`, an opaque host handle, here a number (the model
of `ControllerAeneas/TypesExternal.lean`). The extracted code only stores and
clones it inside `Cache` (market key and asset id); distinct addresses stay
distinct, so two markets of one hub are different storage keys. -/
@[reducible, rust_type "aeneas_pool_shim::Address"]
def aeneas_pool_shim.Address : Type := Nat

/-- `core::array::IntoIter<T, N>`: the by-value iterator over an array.
Modelled as the list of elements not yet yielded, in order. -/
@[reducible, rust_type "core::array::iter::IntoIter"]
def core.array.iter.IntoIter (T : Type) (N : Std.Usize) : Type := List T

/-- `core::num::niche_types::NonZeroU64Inner`, the niche-carrying `u64`
wrapper inside `NonZeroU64`. Modelled as the `u64` it wraps. Reached only
through the `ZeroablePrimitive` impl for `u64` (`NonZeroU64::new`/`get` in
`interest::global_sync`); no generated code inspects it. -/
@[reducible, rust_type "core::num::niche_types::NonZeroU64Inner"]
def core.num.niche_types.NonZeroU64Inner : Type := Std.U64

/-- `core::num::NonZero<T>`: a `T` that is not zero. Modelled as the bare
`T`; the non-zero invariant is not carried by the type, but the only
constructor in the model, `NonZero::new` (FunsExternal.lean), returns `Some`
only for a non-zero value, as in Rust. -/
@[reducible, rust_type "core::num::nonzero::NonZero"]
def core.num.nonzero.NonZero (T : Type) (Clause0_NonZeroInner : Type) : Type := T

/-- The modeled storage handle carries the result of reading the typed Owner slot. -/
@[reducible, rust_type "aeneas_pool_shim::Storage"]
def aeneas_pool_shim.Storage : Type := Result (Option aeneas_pool_shim.Address)

/-- The modeled instance handle retains the same typed Owner slot observation. -/
@[reducible, rust_type "aeneas_pool_shim::Instance"]
def aeneas_pool_shim.Instance : Type := aeneas_pool_shim.Storage

/-- Typed SDK vectors in the source model, with the original element order. -/
@[reducible, rust_type "aeneas_pool_shim::Vec"]
def aeneas_pool_shim.Vec (T : Type) : Type := List T

@[reducible, rust_type "aeneas_pool_shim::VecIter"]
def aeneas_pool_shim.VecIter (T : Type) : Type := List T

/-- Raw SDK conversions are outside the typed vector model. -/
@[reducible, rust_type "aeneas_pool_shim::Val"]
def aeneas_pool_shim.Val : Type := Unit

/-- SDK-independent values returned by the Pool's market storage adapter. -/
structure aeneas_pool_shim.MarketParams where
  max_borrow_rate : Std.I128
  base_borrow_rate : Std.I128
  slope1 : Std.I128
  slope2 : Std.I128
  slope3 : Std.I128
  mid_utilization : Std.I128
  optimal_utilization : Std.I128
  max_utilization : Std.I128
  reserve_factor : Std.U32
  is_flashloanable : Bool
  flashloan_fee : Std.U32
  asset_id : aeneas_pool_shim.Address
  asset_decimals : Std.U32

structure aeneas_pool_shim.MarketState where
  supplied : Std.I128
  borrowed : Std.I128
  revenue : Std.I128
  borrow_index : Std.I128
  supply_index : Std.I128
  last_timestamp : Std.U64
  cash : Std.I128

/-- Read-only invocation input to the value-level extraction. Keys carry
both the hub ID and the modeled asset address. -/
@[rust_type "aeneas_pool_shim::Env"]
structure aeneas_pool_shim.Env where
  timestampSeconds : Std.U64
  marketExists : Std.U32 → aeneas_pool_shim.Address → Aeneas.Std.Result Bool := fun _ _ => .ok false
  params : Std.U32 → aeneas_pool_shim.Address → Aeneas.Std.Result aeneas_pool_shim.MarketParams
  state : Std.U32 → aeneas_pool_shim.Address → Aeneas.Std.Result aeneas_pool_shim.MarketState
  owner : Aeneas.Std.Result (Option aeneas_pool_shim.Address) := .ok none
  currentContract : Result aeneas_pool_shim.Address := .fail .undef
  transferToken : aeneas_pool_shim.Address → aeneas_pool_shim.Address →
    aeneas_pool_shim.Address → Std.I128 → Result Unit := fun _ _ _ _ => .fail .undef

/-- The SDK client pairs its invocation environment with the chosen token. -/
@[rust_type "aeneas_pool_shim::token::Client"]
structure aeneas_pool_shim.token.Client where
  env : aeneas_pool_shim.Env
  asset : aeneas_pool_shim.Address

/-- The SDK fixed-size executable hash. Receiver admission inspects only its tag. -/
@[reducible, rust_type "aeneas_pool_shim::BytesN"]
def aeneas_pool_shim.BytesN (n : Std.Usize) : Type := Vector UInt8 n.val

/-- The SDK payload passed through to the receiver as uninterpreted bytes by
the accounting extraction. -/
@[reducible, rust_type "aeneas_pool_shim::Bytes"]
def aeneas_pool_shim.Bytes : Type := List UInt8
