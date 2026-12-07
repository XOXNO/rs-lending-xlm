import SorobanLeanAeneas.HostBridge
import OracleAeneas.FunsExternal
import Audit

/-! # OracleAeneas ↔ SorobanLean Host Arithmetic Correspondence

Connects both the signed `I256` and unsigned `U256` external host operations
assumed by `OracleAeneas` (`oracle_aeneas.aeneas_oracle_shim.*`) directly to
`SorobanLeanAeneas.HostBridge.{I256, U256}.*` and `SorobanLean.Host.Math.{i256_*, u256_*}`,
without modifying the untouched production contracts or `OracleAeneas`.
-/

namespace SorobanBridge.OracleHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open _root_.aeneas_oracle_shim

/-! ## I256 Host Correspondence -/

theorem i256_from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    I256.from_i128 env i = ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  SorobanLeanAeneas.HostBridge.I256.from_i128_eq_sdk i

theorem i256_to_i128_eq_bridge (v : Int) :
    I256.to_i128 v = SorobanLeanAeneas.HostBridge.I256.to_i128 v := rfl

theorem i256_add_eq_host (lhs rhs : Math.Word) :
    I256.add lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.add_eq_host lhs rhs

theorem i256_sub_eq_host (lhs rhs : Math.Word) :
    I256.sub lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.sub_eq_host lhs rhs

theorem i256_mul_eq_host (lhs rhs : Math.Word) :
    I256.mul lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.mul_eq_host lhs rhs

theorem i256_div_eq_host (lhs rhs : Math.Word) :
    I256.div lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_div lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.div_eq_host lhs rhs

theorem i256_rem_eq_host (lhs rhs : Math.Word) :
    I256.rem_euclid lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.rem_eq_host lhs rhs

/-! ## U256 Host Correspondence -/

private theorem u256_checked_eq_bridge (v : Nat) :
    U256.checked v = SorobanLeanAeneas.HostBridge.U256.checked v := by
  unfold U256.checked U256.MAX SorobanLeanAeneas.HostBridge.U256.checked
  simp only [show (v ≤ 2^256 - 1) = (v < 2^256) from propext ⟨by omega, by omega⟩]

theorem u256_from_u128_eq_sdk (env : Unit) (u : Std.U128) :
    U256.from_u128 env u = ok (SorobanLean.SDK.Int256.U256.from_u128 u.bv).toNat :=
  SorobanLeanAeneas.HostBridge.U256.from_u128_eq_sdk u

theorem u256_to_u128_eq_bridge (v : Nat) :
    U256.to_u128 v = SorobanLeanAeneas.HostBridge.U256.to_u128 v := rfl

theorem u256_add_eq_bridge (a b : Nat) :
    U256.add a b = SorobanLeanAeneas.HostBridge.U256.add a b :=
  u256_checked_eq_bridge (a + b)

theorem u256_sub_eq_bridge (a b : Nat) :
    U256.sub a b = SorobanLeanAeneas.HostBridge.U256.sub a b := rfl

theorem u256_mul_eq_bridge (a b : Nat) :
    U256.mul a b = SorobanLeanAeneas.HostBridge.U256.mul a b :=
  u256_checked_eq_bridge (a * b)

theorem u256_div_eq_bridge (a b : Nat) :
    U256.div a b = SorobanLeanAeneas.HostBridge.U256.div a b := rfl

theorem u256_add_eq_host (lhs rhs : Math.Word) :
    U256.add lhs.toNat rhs.toNat =
      SorobanLeanAeneas.HostBridge.U256.hostResult ((Math.u256_add lhs rhs).map BitVec.toNat) := by
  rw [u256_add_eq_bridge]
  exact SorobanLeanAeneas.HostBridge.U256.add_eq_host lhs rhs

theorem u256_sub_eq_host (lhs rhs : Math.Word) :
    U256.sub lhs.toNat rhs.toNat =
      SorobanLeanAeneas.HostBridge.U256.hostResult ((Math.u256_sub lhs rhs).map BitVec.toNat) :=
  SorobanLeanAeneas.HostBridge.U256.sub_eq_host lhs rhs

theorem u256_mul_eq_host (lhs rhs : Math.Word) :
    U256.mul lhs.toNat rhs.toNat =
      SorobanLeanAeneas.HostBridge.U256.hostResult ((Math.u256_mul lhs rhs).map BitVec.toNat) := by
  rw [u256_mul_eq_bridge]
  exact SorobanLeanAeneas.HostBridge.U256.mul_eq_host lhs rhs

theorem u256_div_eq_host (lhs rhs : Math.Word) :
    U256.div lhs.toNat rhs.toNat =
      SorobanLeanAeneas.HostBridge.U256.hostResult ((Math.u256_div lhs rhs).map BitVec.toNat) .divisionByZero :=
  SorobanLeanAeneas.HostBridge.U256.div_eq_host lhs rhs

end SorobanBridge.OracleHost

#assert_module_standard_axioms
