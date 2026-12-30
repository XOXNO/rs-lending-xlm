import OracleAeneas.Funs

open Aeneas Aeneas.Std Result
open oracle_aeneas

namespace oracle_soroban_sdk_aeneas_shim.U256

def val (x : oracle_soroban_sdk_aeneas_shim.U256) : Nat := x

theorem MAX_eq : MAX = 2^256 - 1 := rfl

@[step] theorem from_u128_spec (env : oracle_soroban_sdk_aeneas_shim.Env) (u : Std.U128) :
    from_u128 env u ⦃ v => v.val = u.val ⦄ := by simp [from_u128, SorobanLeanAeneas.SdkModels.U256.from_u128, val]

@[step] theorem from_u32_spec (env : oracle_soroban_sdk_aeneas_shim.Env) (u : Std.U32) :
    from_u32 env u ⦃ v => v.val = u.val ⦄ := by simp [from_u32, val]

@[step] theorem clone_spec (a : oracle_soroban_sdk_aeneas_shim.U256) :
    Insts.CoreCloneClone.clone a ⦃ c => c = a ⦄ := by simp [Insts.CoreCloneClone.clone, SorobanLeanAeneas.SdkModels.U256.clone]

@[step] theorem mul_spec (a b : oracle_soroban_sdk_aeneas_shim.U256) (h : a.val * b.val ≤ 2^256 - 1) :
    mul a b ⦃ c => c.val = a.val * b.val ⦄ := by
  unfold val at h ⊢; unfold mul checked; rw [ite_eq_left (by rw [MAX_eq]; exact h)]; simp

@[step] theorem add_spec (a b : oracle_soroban_sdk_aeneas_shim.U256) (h : a.val + b.val ≤ 2^256 - 1) :
    add a b ⦃ c => c.val = a.val + b.val ⦄ := by
  unfold val at h ⊢; unfold add checked; rw [ite_eq_left (by rw [MAX_eq]; exact h)]; simp

@[step] theorem sub_spec (a b : oracle_soroban_sdk_aeneas_shim.U256) (h : b.val ≤ a.val) :
    sub a b ⦃ c => c.val = a.val - b.val ⦄ := by
  unfold val at h ⊢; simp [sub, SorobanLeanAeneas.SdkModels.U256.sub, h]

@[step] theorem div_spec (a b : oracle_soroban_sdk_aeneas_shim.U256) (h : b.val ≠ 0) :
    div a b ⦃ c => c.val = a.val / b.val ⦄ := by
  unfold val at h ⊢; simp [div, h]

@[step] theorem checked_mul_spec (a b : oracle_soroban_sdk_aeneas_shim.U256) :
    checked_mul a b ⦃ o => (a.val * b.val ≤ 2^256 - 1 → ∃ c, o = some c ∧ c.val = a.val * b.val) ∧
      (2^256 - 1 < a.val * b.val → o = none) ⦄ := by
  unfold checked_mul val
  by_cases h : (a : Nat) * b ≤ 2^256 - 1
  · rw [ite_eq_left (by rw [MAX_eq]; exact h)]; simp only [WP.spec_ok]
    exact ⟨fun _ => ⟨_, rfl, rfl⟩, fun h2 => absurd h (Nat.not_le_of_gt h2)⟩
  · rw [ite_eq_right (by rw [MAX_eq]; exact h)]; simp only [WP.spec_ok]
    exact ⟨fun h2 => absurd h2 h, fun _ => trivial⟩

@[step] theorem to_u128_spec (v : oracle_soroban_sdk_aeneas_shim.U256) :
    to_u128 v ⦃ o => o = UScalar.tryMkOpt .U128 v.val ⦄ := by simp [to_u128, val]

@[simp] theorem lt_eq (a b : oracle_soroban_sdk_aeneas_shim.U256) :
    core.cmp.PartialOrd.lt.trait_default oracle_aeneas.oracle_soroban_sdk_aeneas_shim.U256.Insts.CoreCmpPartialOrdU256 a b
      = ok (decide (a.val < b.val)) := by
  simp [core.cmp.PartialOrd.lt.trait_default, core.cmp.PartialOrd.lt.default, core.cmp.PartialOrd.lt_body,
    val, Insts.CoreCmpPartialOrdU256.partial_cmp, compare_lt_iff_lt]; rfl

@[simp] theorem le_eq (a b : oracle_soroban_sdk_aeneas_shim.U256) :
    core.cmp.PartialOrd.le.trait_default oracle_aeneas.oracle_soroban_sdk_aeneas_shim.U256.Insts.CoreCmpPartialOrdU256 a b
      = ok (decide (a.val ≤ b.val)) := by
  simp [core.cmp.PartialOrd.le.trait_default, core.cmp.PartialOrd.le.default, core.cmp.PartialOrd.le_body,
    val, Insts.CoreCmpPartialOrdU256.partial_cmp, compare_lt_iff_lt]
  simp only [Nat.le_iff_lt_or_eq (n := a), Bool.decide_or]

@[simp] theorem ge_eq (a b : oracle_soroban_sdk_aeneas_shim.U256) :
    core.cmp.PartialOrd.ge.trait_default oracle_aeneas.oracle_soroban_sdk_aeneas_shim.U256.Insts.CoreCmpPartialOrdU256 a b
      = ok (decide (b.val ≤ a.val)) := by
  simp [core.cmp.PartialOrd.ge.trait_default, core.cmp.PartialOrd.ge.default, core.cmp.PartialOrd.ge_body,
    val, Insts.CoreCmpPartialOrdU256.partial_cmp, compare_gt_iff_gt]
  simp only [Nat.le_iff_lt_or_eq (n := b), Bool.decide_or, eq_comm (a := b)]

end oracle_soroban_sdk_aeneas_shim.U256

@[step] theorem core.num.U128.isqrt_spec (a : Std.U128) :
    core.num.U128.isqrt a ⦃ s => s.val = Nat.sqrt a.val ⦄ := by
  unfold core.num.U128.isqrt UScalar.tryMk
  have h := UScalar.tryMkOpt_eq .U128 (Nat.sqrt a.val)
  cases ho : UScalar.tryMkOpt .U128 (Nat.sqrt a.val) with
  | none => rw [ho] at h; have := a.hBounds; have := Nat.sqrt_le_self a.val; simp only [UScalar.inBounds] at h; omega
  | some s => rw [ho] at h; simp [Result.ofOption, h.1]

theorem core.num.U128.saturating_add_val (x y : Std.U128) (h : x.val + y.val ≤ U128.max) :
    (core.num.U128.saturating_add x y).val = x.val + y.val := by
  have hmax : UScalar.max UScalarTy.U128 = U128.max := by simp [U128.max, UScalarTy.numBits, U128.numBits]
  simp only [core.num.U128.saturating_add, UScalar.saturating_add]
  show (BitVec.ofNat _ (Min.min (UScalar.max UScalarTy.U128) (x.val + y.val))).toNat = _
  rw [BitVec.toNat_ofNat, hmax, Nat.min_eq_right h, Nat.mod_eq_of_lt]
  have : U128.max = 2^128 - 1 := by simp [U128.max, U128.numBits]
  simp only [UScalarTy.numBits]; omega

namespace oracle_soroban_sdk_aeneas_shim.I256

abbrev InRange (v : Int) : Prop := MIN ≤ v ∧ v ≤ MAX
theorem MIN_eq : MIN = -2^255 := rfl
theorem MAX_eq : MAX = 2^255 - 1 := rfl

@[step] theorem from_i128_spec (env : oracle_soroban_sdk_aeneas_shim.Env) (i : Std.I128) :
    from_i128 env i ⦃ v => (v : Int) = i.val ⦄ := by simp [from_i128, SorobanLeanAeneas.SdkModels.I256.from_i128]

@[step] theorem mul_spec (a b : oracle_soroban_sdk_aeneas_shim.I256) (h : InRange ((a : Int) * b)) :
    mul a b ⦃ c => (c : Int) = (a : Int) * b ⦄ := by
  unfold mul SorobanLeanAeneas.SdkModels.I256.mul SorobanLeanAeneas.SdkModels.I256.checked
  rw [ite_eq_left (by simp only [InRange, MIN, MAX, SorobanLeanAeneas.SdkModels.I256.MIN, SorobanLeanAeneas.SdkModels.I256.MAX] at h ⊢; omega)]
  simp

@[step] theorem add_spec (a b : oracle_soroban_sdk_aeneas_shim.I256) (h : InRange ((a : Int) + b)) :
    add a b ⦃ c => (c : Int) = (a : Int) + b ⦄ := by
  unfold add SorobanLeanAeneas.SdkModels.I256.add SorobanLeanAeneas.SdkModels.I256.checked
  rw [ite_eq_left (by simp only [InRange, MIN, MAX, SorobanLeanAeneas.SdkModels.I256.MIN, SorobanLeanAeneas.SdkModels.I256.MAX] at h ⊢; omega)]
  simp

@[step] theorem div_spec (a b : oracle_soroban_sdk_aeneas_shim.I256) (hb : (b : Int) ≠ 0) (h : InRange (Int.tdiv a b)) :
    div a b ⦃ q => (q : Int) = Int.tdiv a b ⦄ := by
    simp [div, SorobanLeanAeneas.SdkModels.I256.div, checked, SorobanLeanAeneas.SdkModels.I256.checked, hb,
      show MIN = SorobanLeanAeneas.SdkModels.I256.MIN from rfl, show MAX = SorobanLeanAeneas.SdkModels.I256.MAX from rfl, h.1, h.2]

@[step] theorem to_i128_spec (v : oracle_soroban_sdk_aeneas_shim.I256) :
    to_i128 v ⦃ o => o = IScalar.tryMkOpt .I128 v ⦄ := by simp [to_i128, SorobanLeanAeneas.SdkModels.I256.to_i128]

end oracle_soroban_sdk_aeneas_shim.I256
