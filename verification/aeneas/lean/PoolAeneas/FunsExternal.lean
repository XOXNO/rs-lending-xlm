-- External models for `PoolAeneas` (`SorobanLeanAeneas.{CoreModels,SdkModels}`).
module
public import Aeneas
public import PoolAeneas.Types
public import SorobanLeanAeneas.CoreModels
public import SorobanLeanAeneas.SdkModels
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error pool_aeneas
set_option linter.dupNamespace false
set_option linter.unusedVariables false
set_option linter.style.longLine false

def Array.Insts.CoreIterTraitsCollectIntoIteratorTIntoIter.into_iter {T : Type} {N : Std.Usize} (a : Array T N) : Result (core.array.iter.IntoIter T N) := ok a.val
def core.array.iter.IntoIter.Insts.CoreIterTraitsIteratorIterator.next {T : Type} {N : Std.Usize} (it : core.array.iter.IntoIter T N) : Result (Option T × core.array.iter.IntoIter T N) :=
  match it with | [] => ok (none, []) | x :: xs => ok (some x, xs)

namespace pool_soroban_sdk_aeneas_shim.I256
abbrev MIN : Int := SorobanLeanAeneas.SdkModels.I256.MIN
abbrev MAX : Int := SorobanLeanAeneas.SdkModels.I256.MAX
abbrev checked : Int → Result pool_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.checked
abbrev from_i128 : pool_soroban_sdk_aeneas_shim.Env → Std.I128 → Result pool_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.from_i128
abbrev to_i128 : pool_soroban_sdk_aeneas_shim.I256 → Result (Option Std.I128) := SorobanLeanAeneas.SdkModels.I256.to_i128
abbrev add : pool_soroban_sdk_aeneas_shim.I256 → pool_soroban_sdk_aeneas_shim.I256 → Result pool_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.add
abbrev sub : pool_soroban_sdk_aeneas_shim.I256 → pool_soroban_sdk_aeneas_shim.I256 → Result pool_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.sub
abbrev mul : pool_soroban_sdk_aeneas_shim.I256 → pool_soroban_sdk_aeneas_shim.I256 → Result pool_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.mul
abbrev div : pool_soroban_sdk_aeneas_shim.I256 → pool_soroban_sdk_aeneas_shim.I256 → Result pool_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.div
abbrev rem_euclid : pool_soroban_sdk_aeneas_shim.I256 → pool_soroban_sdk_aeneas_shim.I256 → Result pool_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.rem_euclid
abbrev Insts.CoreCmpPartialEqI256.eq : pool_soroban_sdk_aeneas_shim.I256 → pool_soroban_sdk_aeneas_shim.I256 → Result Bool := SorobanLeanAeneas.SdkModels.I256.eq
abbrev Insts.CoreCmpPartialOrdI256.partial_cmp : pool_soroban_sdk_aeneas_shim.I256 → pool_soroban_sdk_aeneas_shim.I256 → Result (Option Ordering) := SorobanLeanAeneas.SdkModels.I256.partial_cmp
end pool_soroban_sdk_aeneas_shim.I256

def core.num.niche_types.NonZeroU64Inner.Insts.CoreCloneClone.clone (x : core.num.niche_types.NonZeroU64Inner) : Result core.num.niche_types.NonZeroU64Inner := ok x
def core.num.nonzero.NonZero.new (_ : core.num.nonzero.ZeroablePrimitive Std.U64 core.num.niche_types.NonZeroU64Inner) (x : Std.U64) :
    Result (Option (core.num.nonzero.NonZero Std.U64 core.num.niche_types.NonZeroU64Inner)) := ok (if x.val = 0 then none else some x)
def core.num.nonzero.NonZero.get (_ : core.num.nonzero.ZeroablePrimitive Std.U64 core.num.niche_types.NonZeroU64Inner)
    (x : core.num.nonzero.NonZero Std.U64 core.num.niche_types.NonZeroU64Inner) : Result Std.U64 := ok x

def pool_soroban_sdk_aeneas_shim.Env.Insts.CoreCloneClone.clone (e : pool_soroban_sdk_aeneas_shim.Env) : Result pool_soroban_sdk_aeneas_shim.Env := ok e
def pool_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone (a : pool_soroban_sdk_aeneas_shim.Address) : Result pool_soroban_sdk_aeneas_shim.Address := ok a
def pool_soroban_sdk_aeneas_shim.Env.storage (_ : pool_soroban_sdk_aeneas_shim.Env) : Result pool_soroban_sdk_aeneas_shim.storage.Storage := ok ⟨0#u64⟩
def pool_soroban_sdk_aeneas_shim.storage.Storage.instance (_ : pool_soroban_sdk_aeneas_shim.storage.Storage) : Result pool_soroban_sdk_aeneas_shim.storage.Instance := ok ⟨0#u64⟩
def pool_soroban_sdk_aeneas_shim.storage.Instance.extend_ttl (_ : pool_soroban_sdk_aeneas_shim.storage.Instance) (_ _ : Std.U32) : Result Unit := ok ()

opaque ledgerNowMs : Result Std.U64 := fail .panic
def time.now_ms (_ : pool_soroban_sdk_aeneas_shim.Env) : Result Std.U64 := ledgerNowMs
opaque storedParams : types.pool.HubAssetKey → Result types.pool.MarketParamsRaw := fun _ => fail .panic
opaque storedState : types.pool.HubAssetKey → Result types.pool.PoolStateRaw := fun _ => fail .panic
def storage.read_params (_ : pool_soroban_sdk_aeneas_shim.Env) (k : types.pool.HubAssetKey) : Result types.pool.MarketParamsRaw := storedParams k
def storage.read_state (_ : pool_soroban_sdk_aeneas_shim.Env) (k : types.pool.HubAssetKey) : Result types.pool.PoolStateRaw := storedState k
def storage.renew_market (_ : pool_soroban_sdk_aeneas_shim.Env) (_ : types.pool.HubAssetKey) : Result Unit := ok ()
def storage.write_state (_ : pool_soroban_sdk_aeneas_shim.Env) (_ : types.pool.HubAssetKey) (_ : types.pool.PoolStateRaw) : Result Unit := ok ()
def events.emit_market_value_ceiling (_ : pool_soroban_sdk_aeneas_shim.Env) (_ : types.pool.HubAssetKey) : Result Unit := ok ()
def events.emit_market_state (_ : pool_soroban_sdk_aeneas_shim.Env) (_ : types.pool.MarketStateSnapshot) : Result Unit := ok ()
