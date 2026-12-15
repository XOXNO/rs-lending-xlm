-- Hand-written: external types left abstract by Aeneas for `EntrypointsAeneas`.
-- Zero custom axioms: every type is a concrete Lean definition.
module
public import Aeneas
public import PoolAeneas.TypesExternal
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


/-- Host 256-bit signed integer as a mathematical integer; operations trap
outside `[-2^255, 2^255)` matching `SorobanLean.Host.Math.i256_*`. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::I256"]
def entrypoints_soroban_sdk_aeneas_shim.I256 : Type := Int

/-- `soroban_sdk::Env`: the host environment carries no Lean-side state. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::Env"]
def entrypoints_soroban_sdk_aeneas_shim.Env : Type := Unit

/-- `soroban_sdk::Address`: opaque host handle modelled as a natural number. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::Address"]
def entrypoints_soroban_sdk_aeneas_shim.Address : Type := Nat

/-- `soroban_sdk::MuxedAddress`: modelled as the underlying address. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::MuxedAddress"]
def entrypoints_soroban_sdk_aeneas_shim.MuxedAddress : Type := entrypoints_soroban_sdk_aeneas_shim.Address

/-- `soroban_sdk::BytesN<N>`: opaque fixed-size byte array handle. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::BytesN"]
def entrypoints_soroban_sdk_aeneas_shim.BytesN (_N : Std.Usize) : Type := List Std.U8

/-- `soroban_sdk::Bytes`: byte sequence. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::Bytes"]
def entrypoints_soroban_sdk_aeneas_shim.Bytes : Type := List Std.U8

/-- `soroban_sdk::Symbol`: symbol identifier. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::Symbol"]
def entrypoints_soroban_sdk_aeneas_shim.Symbol : Type := Str

/-- `soroban_sdk::Val`: opaque host value handle. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::Val"]
def entrypoints_soroban_sdk_aeneas_shim.Val : Type := Nat

/-- `soroban_sdk::Vec<T>`: ordered list of elements, index 0 = front. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::Vec"]
def entrypoints_soroban_sdk_aeneas_shim.Vec (T : Type _) : Type _ := List T

/-- `VecIter<T>`: elements not yet yielded, front first. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::VecIter"]
def entrypoints_soroban_sdk_aeneas_shim.VecIter (T : Type _) : Type _ := List T

/-- `soroban_sdk::Map<K, V>`: association list of `(key, value)` pairs. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::Map"]
def entrypoints_soroban_sdk_aeneas_shim.Map (K : Type _) (V : Type _) : Type _ := List (K × V)

/-- SEP-41 token client handle carrying the token contract address. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::token::Client"]
def entrypoints_soroban_sdk_aeneas_shim.token.Client : Type := entrypoints_soroban_sdk_aeneas_shim.Address

/-- SAC admin client handle carrying the token contract address. -/
@[reducible, rust_type "entrypoints_soroban_sdk_aeneas_shim::token::StellarAssetClient"]
def entrypoints_soroban_sdk_aeneas_shim.token.StellarAssetClient : Type := entrypoints_soroban_sdk_aeneas_shim.Address

/-- Opaque controller `Context` handle. -/
@[reducible, rust_type "ctrl_strat_aeneas::context::Context"]
def ctrl_strat_aeneas.context.Context : Type := Unit

/-- Contract client handles carrying the target contract address. -/
@[reducible, rust_type "controller_interface::ControllerClient"]
def controller_interface.ControllerClient : Type := entrypoints_soroban_sdk_aeneas_shim.Address

@[reducible, rust_type "swap_aggregator_interface::SwapAggregatorClient"]
def swap_aggregator_interface.SwapAggregatorClient : Type := entrypoints_soroban_sdk_aeneas_shim.Address
