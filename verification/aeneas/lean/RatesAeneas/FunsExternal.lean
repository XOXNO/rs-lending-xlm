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

def rates_soroban_sdk_aeneas_shim.Error.from_contract_error (code : Std.U32) : Result rates_soroban_sdk_aeneas_shim.Error := ok { code }

namespace rates_soroban_sdk_aeneas_shim.I256
abbrev MIN : Int := SorobanLeanAeneas.SdkModels.I256.MIN
abbrev MAX : Int := SorobanLeanAeneas.SdkModels.I256.MAX
abbrev checked : Int → Result rates_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.checked
abbrev from_i128 : rates_soroban_sdk_aeneas_shim.Env → Std.I128 → Result rates_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.from_i128
abbrev to_i128 : rates_soroban_sdk_aeneas_shim.I256 → Result (Option Std.I128) := SorobanLeanAeneas.SdkModels.I256.to_i128
abbrev add : rates_soroban_sdk_aeneas_shim.I256 → rates_soroban_sdk_aeneas_shim.I256 → Result rates_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.add
abbrev sub : rates_soroban_sdk_aeneas_shim.I256 → rates_soroban_sdk_aeneas_shim.I256 → Result rates_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.sub
abbrev mul : rates_soroban_sdk_aeneas_shim.I256 → rates_soroban_sdk_aeneas_shim.I256 → Result rates_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.mul
abbrev div : rates_soroban_sdk_aeneas_shim.I256 → rates_soroban_sdk_aeneas_shim.I256 → Result rates_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.div
abbrev rem_euclid : rates_soroban_sdk_aeneas_shim.I256 → rates_soroban_sdk_aeneas_shim.I256 → Result rates_soroban_sdk_aeneas_shim.I256 := SorobanLeanAeneas.SdkModels.I256.rem_euclid
abbrev Insts.CoreCmpPartialEqI256.eq : rates_soroban_sdk_aeneas_shim.I256 → rates_soroban_sdk_aeneas_shim.I256 → Result Bool := SorobanLeanAeneas.SdkModels.I256.eq
abbrev Insts.CoreCmpPartialOrdI256.partial_cmp : rates_soroban_sdk_aeneas_shim.I256 → rates_soroban_sdk_aeneas_shim.I256 → Result (Option Ordering) := SorobanLeanAeneas.SdkModels.I256.partial_cmp
end rates_soroban_sdk_aeneas_shim.I256
