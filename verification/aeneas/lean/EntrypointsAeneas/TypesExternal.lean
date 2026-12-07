-- Hand-written: external types left abstract by Aeneas for `EntrypointsAeneas`.
-- Zero custom axioms: every type is a concrete Lean definition.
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

set_option maxHeartbeats 1000000
set_option maxRecDepth 2048

/-- `core::array::IntoIter<T, N>`: elements not yet yielded, in order. -/
@[reducible, rust_type "core::array::iter::IntoIter"]
def core.array.iter.IntoIter (T : Type _) (_N : Std.Usize) : Type _ := List T

/-- `core::num::niche_types::NonZeroU64Inner`: the wrapped `u64`. -/
@[reducible, rust_type "core::num::niche_types::NonZeroU64Inner"]
def core.num.niche_types.NonZeroU64Inner : Type := Std.U64

/-- `core::num::NonZero<T>`: the wrapped `T` (`NonZero::new` enforces `≠ 0`). -/
@[reducible, rust_type "core::num::nonzero::NonZero"]
def core.num.nonzero.NonZero (T : Type _) (_Clause0_NonZeroInner : Type _) : Type _ := T

/-- Host 256-bit signed integer as a mathematical integer; operations trap
outside `[-2^255, 2^255)` matching `SorobanLean.Host.Math.i256_*`. -/
@[reducible, rust_type "aeneas_entrypoints_shim::I256"]
def aeneas_entrypoints_shim.I256 : Type := Int

/-- `soroban_sdk::Address`: opaque host handle modelled as a natural number. -/
@[reducible, rust_type "aeneas_entrypoints_shim::Address"]
def aeneas_entrypoints_shim.Address : Type := Nat

/-- `soroban_sdk::BytesN<N>`: opaque fixed-size byte array handle. -/
@[reducible, rust_type "aeneas_entrypoints_shim::BytesN"]
def aeneas_entrypoints_shim.BytesN (_N : Std.Usize) : Type := List Std.U8

/-- `soroban_sdk::Bytes`: byte sequence. -/
@[reducible, rust_type "aeneas_entrypoints_shim::Bytes"]
def aeneas_entrypoints_shim.Bytes : Type := List Std.U8

/-- `soroban_sdk::Symbol`: symbol identifier. -/
@[reducible, rust_type "aeneas_entrypoints_shim::Symbol"]
def aeneas_entrypoints_shim.Symbol : Type := Str

/-- `soroban_sdk::Val`: opaque host value handle. -/
@[reducible, rust_type "aeneas_entrypoints_shim::Val"]
def aeneas_entrypoints_shim.Val : Type := Nat

/-- `soroban_sdk::Vec<T>`: ordered list of elements, index 0 = front. -/
@[reducible, rust_type "aeneas_entrypoints_shim::Vec"]
def aeneas_entrypoints_shim.Vec (T : Type _) : Type _ := List T

/-- `VecIter<T>`: elements not yet yielded, front first. -/
@[reducible, rust_type "aeneas_entrypoints_shim::VecIter"]
def aeneas_entrypoints_shim.VecIter (T : Type _) : Type _ := List T

/-- `soroban_sdk::Map<K, V>`: association list of `(key, value)` pairs. -/
@[reducible, rust_type "aeneas_entrypoints_shim::Map"]
def aeneas_entrypoints_shim.Map (K : Type _) (V : Type _) : Type _ := List (K × V)

/-- Host storage handles. -/
@[reducible, rust_type "aeneas_entrypoints_shim::Storage"]
def aeneas_entrypoints_shim.Storage : Type := Unit

@[reducible, rust_type "aeneas_entrypoints_shim::Instance"]
def aeneas_entrypoints_shim.Instance : Type := Unit

@[reducible, rust_type "aeneas_entrypoints_shim::Persistent"]
def aeneas_entrypoints_shim.Persistent : Type := Unit

/-- SEP-41 token client handle carrying the token contract address. -/
@[reducible, rust_type "aeneas_entrypoints_shim::token::Client"]
def aeneas_entrypoints_shim.token.Client : Type := aeneas_entrypoints_shim.Address

/-- SAC admin client handle carrying the token contract address. -/
@[reducible, rust_type "aeneas_entrypoints_shim::token::StellarAssetClient"]
def aeneas_entrypoints_shim.token.StellarAssetClient : Type := aeneas_entrypoints_shim.Address

/-- Opaque controller `Context` handle. -/
@[reducible, rust_type "ctrl_strat_aeneas::context::Context"]
def ctrl_strat_aeneas.context.Context : Type := Unit

/-- Contract client handles carrying the target contract address. -/
@[reducible, rust_type "controller_interface::ControllerClient"]
def controller_interface.ControllerClient : Type := aeneas_entrypoints_shim.Address

@[reducible, rust_type "swap_aggregator_interface::SwapAggregatorClient"]
def swap_aggregator_interface.SwapAggregatorClient : Type := aeneas_entrypoints_shim.Address
