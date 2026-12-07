import SorobanLeanAeneas.HostBridge
import RatesAeneas.FunsExternal
import Audit

/-! # RatesAeneas ↔ SorobanLean Host Arithmetic Correspondence

Connects the external `I256` operations assumed by `RatesAeneas`
(`rates_aeneas.aeneas_soroban_shim.I256.*`) directly to
`SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`
/ `SorobanLean.SDK.Int256.I256.from_i128`, without modifying the untouched
production contracts or `RatesAeneas`.
-/

namespace SorobanBridge.RatesHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open _root_.aeneas_soroban_shim

private theorem checked_eq (v : Int) : I256.checked v = SorobanLeanAeneas.HostBridge.I256.checked v := rfl

theorem from_i128_eq_bridge (env : Unit) (i : Std.I128) :
    I256.from_i128 env i = SorobanLeanAeneas.HostBridge.I256.from_i128 () i := rfl

theorem from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    I256.from_i128 env i = ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  SorobanLeanAeneas.HostBridge.I256.from_i128_eq_sdk i

theorem to_i128_eq_bridge (v : Int) :
    I256.to_i128 v = SorobanLeanAeneas.HostBridge.I256.to_i128 v := rfl

theorem add_eq_bridge (a b : Int) :
    I256.add a b = SorobanLeanAeneas.HostBridge.I256.add a b := rfl

theorem sub_eq_bridge (a b : Int) :
    I256.sub a b = SorobanLeanAeneas.HostBridge.I256.sub a b := rfl

theorem mul_eq_bridge (a b : Int) :
    I256.mul a b = SorobanLeanAeneas.HostBridge.I256.mul a b := rfl

theorem div_eq_bridge (a b : Int) :
    I256.div a b = SorobanLeanAeneas.HostBridge.I256.div a b := rfl

theorem rem_euclid_eq_bridge (a b : Int) :
    I256.rem_euclid a b = SorobanLeanAeneas.HostBridge.I256.rem_euclid a b := rfl

theorem add_eq_host (lhs rhs : Math.Word) :
    I256.add lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.add_eq_host lhs rhs

theorem sub_eq_host (lhs rhs : Math.Word) :
    I256.sub lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.sub_eq_host lhs rhs

theorem mul_eq_host (lhs rhs : Math.Word) :
    I256.mul lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.mul_eq_host lhs rhs

theorem div_eq_host (lhs rhs : Math.Word) :
    I256.div lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_div lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.div_eq_host lhs rhs

theorem rem_eq_host (lhs rhs : Math.Word) :
    I256.rem_euclid lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.rem_eq_host lhs rhs

end SorobanBridge.RatesHost

#assert_module_standard_axioms
