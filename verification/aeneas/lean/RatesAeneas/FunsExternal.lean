-- External models for `RatesAeneas` (`SorobanLeanAeneas.{CoreModels,SdkModels}`).
module
public import Aeneas
public import RatesAeneas.Types
public import SorobanLeanAeneas.CoreModels
public import SorobanLeanAeneas.SdkModels
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error rates_aeneas
set_option linter.dupNamespace false
set_option linter.style.longLine false

def aeneas_soroban_shim.Error.from_contract_error (code : Std.U32) : Result aeneas_soroban_shim.Error := ok { code }

namespace aeneas_soroban_shim.I256
abbrev MIN : Int := SorobanLeanAeneas.SdkModels.I256.MIN
abbrev MAX : Int := SorobanLeanAeneas.SdkModels.I256.MAX
abbrev checked : Int → Result aeneas_soroban_shim.I256 := SorobanLeanAeneas.SdkModels.I256.checked
abbrev from_i128 : aeneas_soroban_shim.Env → Std.I128 → Result aeneas_soroban_shim.I256 := SorobanLeanAeneas.SdkModels.I256.from_i128
abbrev to_i128 : aeneas_soroban_shim.I256 → Result (Option Std.I128) := SorobanLeanAeneas.SdkModels.I256.to_i128
abbrev add : aeneas_soroban_shim.I256 → aeneas_soroban_shim.I256 → Result aeneas_soroban_shim.I256 := SorobanLeanAeneas.SdkModels.I256.add
abbrev sub : aeneas_soroban_shim.I256 → aeneas_soroban_shim.I256 → Result aeneas_soroban_shim.I256 := SorobanLeanAeneas.SdkModels.I256.sub
abbrev mul : aeneas_soroban_shim.I256 → aeneas_soroban_shim.I256 → Result aeneas_soroban_shim.I256 := SorobanLeanAeneas.SdkModels.I256.mul
abbrev div : aeneas_soroban_shim.I256 → aeneas_soroban_shim.I256 → Result aeneas_soroban_shim.I256 := SorobanLeanAeneas.SdkModels.I256.div
abbrev rem_euclid : aeneas_soroban_shim.I256 → aeneas_soroban_shim.I256 → Result aeneas_soroban_shim.I256 := SorobanLeanAeneas.SdkModels.I256.rem_euclid
abbrev Insts.CoreCmpPartialEqI256.eq : aeneas_soroban_shim.I256 → aeneas_soroban_shim.I256 → Result Bool := SorobanLeanAeneas.SdkModels.I256.eq
abbrev Insts.CoreCmpPartialOrdI256.partial_cmp : aeneas_soroban_shim.I256 → aeneas_soroban_shim.I256 → Result (Option Ordering) := SorobanLeanAeneas.SdkModels.I256.partial_cmp
end aeneas_soroban_shim.I256
