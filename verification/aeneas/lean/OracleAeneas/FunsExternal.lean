-- Hand-written external models for OracleAeneas, backed by SorobanLeanAeneas.SdkModels.
module
public import Aeneas
public import OracleAeneas.Types
public import SorobanLeanAeneas.CoreModels
public import SorobanLeanAeneas.SdkModels
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error
open oracle_aeneas
open SorobanLeanAeneas
set_option linter.dupNamespace false
set_option linter.hashCommand false
set_option linter.unusedVariables false
set_option linter.style.whitespace false
set_option linter.style.setOption false
set_option linter.style.longLine false
set_option linter.internalConstructors false

def oracle_soroban_sdk_aeneas_shim.Error.from_contract_error (code : Std.U32) : Result oracle_soroban_sdk_aeneas_shim.Error := ok { code }

namespace oracle_soroban_sdk_aeneas_shim.I256
abbrev MIN : Int := SdkModels.I256.MIN
abbrev MAX : Int := SdkModels.I256.MAX
abbrev checked : Int → Result oracle_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.checked
abbrev from_i128 : oracle_soroban_sdk_aeneas_shim.Env → Std.I128 → Result oracle_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.from_i128
abbrev to_i128 : oracle_soroban_sdk_aeneas_shim.I256 → Result (Option Std.I128) := SdkModels.I256.to_i128
abbrev add : oracle_soroban_sdk_aeneas_shim.I256 → oracle_soroban_sdk_aeneas_shim.I256 → Result oracle_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.add
abbrev sub : oracle_soroban_sdk_aeneas_shim.I256 → oracle_soroban_sdk_aeneas_shim.I256 → Result oracle_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.sub
abbrev mul : oracle_soroban_sdk_aeneas_shim.I256 → oracle_soroban_sdk_aeneas_shim.I256 → Result oracle_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.mul
abbrev div : oracle_soroban_sdk_aeneas_shim.I256 → oracle_soroban_sdk_aeneas_shim.I256 → Result oracle_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.div
abbrev rem_euclid : oracle_soroban_sdk_aeneas_shim.I256 → oracle_soroban_sdk_aeneas_shim.I256 → Result oracle_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.rem_euclid
abbrev Insts.CoreCmpPartialEqI256.eq : oracle_soroban_sdk_aeneas_shim.I256 → oracle_soroban_sdk_aeneas_shim.I256 → Result Bool := SdkModels.I256.eq
abbrev Insts.CoreCmpPartialOrdI256.partial_cmp : oracle_soroban_sdk_aeneas_shim.I256 → oracle_soroban_sdk_aeneas_shim.I256 → Result (Option Ordering) := SdkModels.I256.partial_cmp
end oracle_soroban_sdk_aeneas_shim.I256

namespace oracle_soroban_sdk_aeneas_shim.U256
def MAX : Nat := 2^256 - 1
def checked (v : Nat) : Result oracle_soroban_sdk_aeneas_shim.U256 := if v ≤ MAX then ok v else fail .integerOverflow
abbrev Insts.CoreCloneClone.clone : oracle_soroban_sdk_aeneas_shim.U256 → Result oracle_soroban_sdk_aeneas_shim.U256 := SdkModels.U256.clone
def from_u32 (_ : oracle_soroban_sdk_aeneas_shim.Env) (u : Std.U32) : Result oracle_soroban_sdk_aeneas_shim.U256 := ok (u.val : Nat)
abbrev from_u128 : oracle_soroban_sdk_aeneas_shim.Env → Std.U128 → Result oracle_soroban_sdk_aeneas_shim.U256 := SdkModels.U256.from_u128
def to_u128 (v : oracle_soroban_sdk_aeneas_shim.U256) : Result (Option Std.U128) := ok (UScalar.tryMkOpt .U128 v)
def add (a b : oracle_soroban_sdk_aeneas_shim.U256) : Result oracle_soroban_sdk_aeneas_shim.U256 := checked ((a : Nat) + b)
abbrev sub : oracle_soroban_sdk_aeneas_shim.U256 → oracle_soroban_sdk_aeneas_shim.U256 → Result oracle_soroban_sdk_aeneas_shim.U256 := SdkModels.U256.sub
def mul (a b : oracle_soroban_sdk_aeneas_shim.U256) : Result oracle_soroban_sdk_aeneas_shim.U256 := checked ((a : Nat) * b)
def div (a b : oracle_soroban_sdk_aeneas_shim.U256) : Result oracle_soroban_sdk_aeneas_shim.U256 := if (b : Nat) = 0 then fail .divisionByZero else ok ((a : Nat) / b)
def checked_mul (a b : oracle_soroban_sdk_aeneas_shim.U256) : Result (Option oracle_soroban_sdk_aeneas_shim.U256) := ok (if (a : Nat) * b ≤ MAX then some ((a : Nat) * b) else none)
def Insts.CoreCmpPartialEqU256.eq (a b : oracle_soroban_sdk_aeneas_shim.U256) : Result Bool := ok (decide ((a : Nat) = b))
def Insts.CoreCmpPartialOrdU256.partial_cmp (a b : oracle_soroban_sdk_aeneas_shim.U256) : Result (Option Ordering) := ok (some (compare (a : Nat) b))
end oracle_soroban_sdk_aeneas_shim.U256
