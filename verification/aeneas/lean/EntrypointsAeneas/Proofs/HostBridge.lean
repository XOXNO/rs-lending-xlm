/-
Soroban host arithmetic correspondence for `EntrypointsAeneas`:
connects `aeneas_entrypoints_shim.I256.*` bit-for-bit to
`SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`.
-/
import SorobanLeanAeneas.HostBridge
import EntrypointsAeneas.Funs

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open SorobanLean.SDK
open SorobanLeanAeneas
open entrypoints_aeneas

namespace EntrypointsAeneas.Proofs.HostBridge

/-! ## 1. Bit-for-Bit Host I256 Correspondence -/

theorem i256_from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    aeneas_entrypoints_shim.I256.from_i128 env i =
      ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  SorobanLeanAeneas.HostBridge.I256.from_i128_eq_sdk i

theorem i256_to_i128_eq_bridge (v : Int) :
    aeneas_entrypoints_shim.I256.to_i128 v =
      SorobanLeanAeneas.HostBridge.I256.to_i128 v := rfl

theorem i256_add_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.add lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.add_eq_host lhs rhs

theorem i256_sub_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.sub lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.sub_eq_host lhs rhs

theorem i256_mul_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.mul lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.mul_eq_host lhs rhs

theorem i256_div_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.div lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_div lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.div_eq_host lhs rhs

theorem i256_rem_euclid_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.rem_euclid lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.rem_eq_host lhs rhs

/-! ## 2. General Monadic Helper Lemmas for Aeneas `Result` -/

theorem bind_eq_ok {α β : Type} {m : Result α} {k : α → Result β} {y : β}
    (h : (do let x ← m; k x) = ok y) : ∃ x, m = ok x ∧ k x = ok y := by
  cases m <;> simp_all

theorem spec_imp_eq_ok {α : Type} {m : Result α} {P : α → Prop}
    (h : m ⦃ x => P x ⦄) : ∃ x, m = ok x ∧ P x := by
  cases m <;> simp_all

theorem u32_mul_ok (a b c : Std.U32) (h : a.val * b.val = c.val) :
    a * b = ok c := by
  have hlt : a.val * b.val ≤ UScalar.max .U32 := by
    have := c.hBounds; simp only [UScalar.max, UScalarTy.numBits] at this ⊢; omega
  obtain ⟨z, hz, hv⟩ := spec_imp_eq_ok (UScalar.mul_bv_spec (x := a) (y := b) hlt)
  have hzc : z = c := by apply UScalar.eq_of_val_eq; omega
  rw [hz, hzc]

theorem i128_bounds (x : Std.I128) : -2^127 ≤ x.val ∧ x.val < 2^127 := by
  have h1 := x.hBounds
  simp only [IScalarTy.numBits] at h1
  omega

theorem u32_bounds (x : Std.U32) : 0 ≤ x.val ∧ x.val < 2^32 := by
  have h1 := x.hBounds
  simp only [UScalarTy.numBits] at h1
  omega

/-! ## 3. Stateful Host Atomic Rollback Composition -/

/-- Unauthorized invocation of any `EntrypointsAeneas` entrypoint composed with
`SorobanLeanAeneas.HostBridge.requireAuth` rolls back the ledger state cleanly. -/
theorem host_unauthorized_entrypoint_rolls_back {α β : Type _}
    (caller : SourceAccountAuth.Account) (env : EnvState) (arg : α)
    (body : α → EnvState → Result (β × EnvState))
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ [])
    (wrong : caller ≠ env.state.auth.source) :
    SorobanLeanAeneas.HostBridge.runAtomic
      (fun e a => do
        let e1 ← SorobanLeanAeneas.HostBridge.requireAuth e (.account caller)
        body a e1)
      env arg = (.fail .panic, env) := by
  apply SorobanLeanAeneas.HostBridge.runAtomic_fail_rolls_back
  have hAuth : SorobanLeanAeneas.HostBridge.requireAuth env (.account caller) = .fail .panic := by
    simp [SorobanLeanAeneas.HostBridge.requireAuth, StellarAsset.Address.toStrKey,
      LedgerState.authorizeAddress_source_wrong_account env.ctx env.state caller .current
        noSigned nonempty wrong,
      SorobanLeanAeneas.HostBridge.liftHost, Except.map]
  simp [hAuth]

/-! ## 4. Reusable Aeneas Monadic & Scalar Extraction Lemmas -/

theorem massert_eq_ok {P : Prop} [Decidable P] (h : massert P = ok ()) : P := by
  by_contra hnp
  simp [massert, hnp] at h

theorem massert_eq_fail {P : Prop} [Decidable P] (hnp : ¬ P) :
    massert P = fail .assertionFailure := by
  simp [massert, hnp]

theorem i128_add_eq_ok {a b r : Std.I128} (h : (a + b) = ok r) :
    r.val = a.val + b.val := by
  have h1 : IScalar.add a b = ok r := h
  unfold IScalar.add IScalar.tryMk at h1
  have hspec := IScalar.tryMkOpt_eq .I128 (a.val + b.val)
  cases hopt : IScalar.tryMkOpt .I128 (a.val + b.val) with
  | none =>
    rw [hopt] at h1
    simp [Result.ofOption] at h1
  | some z =>
    rw [hopt] at h1 hspec
    simp only [Result.ofOption, ok.injEq] at h1
    subst h1
    exact hspec.1

theorem i128_sub_eq_ok {a b r : Std.I128} (h : (a - b) = ok r) :
    r.val = a.val - b.val := by
  have h1 : IScalar.sub a b = ok r := h
  unfold IScalar.sub IScalar.tryMk at h1
  have hspec := IScalar.tryMkOpt_eq .I128 (a.val - b.val)
  cases hopt : IScalar.tryMkOpt .I128 (a.val - b.val) with
  | none =>
    rw [hopt] at h1
    simp [Result.ofOption] at h1
  | some z =>
    rw [hopt] at h1 hspec
    simp only [Result.ofOption, ok.injEq] at h1
    subst h1
    exact hspec.1

theorem i128_mul_eq_ok {a b r : Std.I128} (h : (a * b) = ok r) :
    r.val = a.val * b.val := by
  have h1 : IScalar.mul a b = ok r := h
  unfold IScalar.mul IScalar.tryMk at h1
  have hspec := IScalar.tryMkOpt_eq .I128 (a.val * b.val)
  cases hopt : IScalar.tryMkOpt .I128 (a.val * b.val) with
  | none =>
    rw [hopt] at h1
    simp [Result.ofOption] at h1
  | some z =>
    rw [hopt] at h1 hspec
    simp only [Result.ofOption, ok.injEq] at h1
    subst h1
    exact hspec.1

theorem i128_div_eq_ok_of_nonneg_pos {a b r : Std.I128}
    (ha : 0 ≤ a.val) (hb : 0 < b.val) (h : (a / b) = ok r) :
    r.val = a.val / b.val := by
  obtain ⟨q, hq, hqv, _⟩ := IScalar.div_bv_spec (x := a) (y := b)
    (by omega) (by intro _; omega)
  rw [hq] at h
  simp only [ok.injEq] at h
  subst h
  have ht : q.val = Int.tdiv a.val b.val := by simpa using hqv
  rw [ht, Int.tdiv_eq_ediv_of_nonneg ha]

theorem i128_max_val (a b : Std.I128) :
    (core.cmp.impls.OrdI128.max a b).val = max a.val b.val := by
  simp

theorem u32_hcast_i128_val (x : Std.U32) :
    (UScalar.hcast .I128 x).val = (x.val : Int) := by
  have hx := u32_bounds x
  have hspec := UScalar.hcast_inBounds_spec (src_ty := .U32) (tgt_ty := .I128) x (by
    simp only [IScalar.max_IScalarTy_I128_eq, I128.max, I128.numBits, IScalarTy.numBits]
    omega)
  obtain ⟨y, hy, hyv⟩ := spec_imp_eq_ok hspec
  simp only [lift, ok.injEq] at hy
  subst hy
  exact hyv

theorem i128_sub_ok (a b c : Std.I128) (h : a.val - b.val = c.val) :
    a - b = ok c := by
  have hc := c.hBounds
  obtain ⟨z, hz, hzv⟩ := spec_imp_eq_ok (IScalar.sub_bv_spec (x := a) (y := b)
    (by simp only [IScalar.min_IScalarTy_I128_eq, I128.min, I128.numBits, IScalarTy.numBits] at hc ⊢; omega)
    (by simp only [IScalar.max_IScalarTy_I128_eq, I128.max, I128.numBits, IScalarTy.numBits] at hc ⊢; omega))
  have hzc : z = c := IScalar.eq_of_val_eq (by have := hzv.1; omega)
  rw [hz, hzc]

theorem i128_div_ok (a b c : Std.I128) (ha : 0 ≤ a.val) (hb : 0 < b.val)
    (h : a.val / b.val = c.val) : a / b = ok c := by
  obtain ⟨z, hz, hzv, _⟩ := IScalar.div_bv_spec (x := a) (y := b)
    (by omega) (by intro _; omega)
  have ht : z.val = a.val / b.val := by
    have : z.val = Int.tdiv a.val b.val := by simpa using hzv
    rw [this, Int.tdiv_eq_ediv_of_nonneg ha]
  have hzc : z = c := IScalar.eq_of_val_eq (by omega)
  rw [hz, hzc]

theorem i128_checked_add_some (a b c : Std.I128) (h : a.val + b.val = c.val) :
    I128.checked_add a b = some c := by
  have hs := I128.checked_add_bv_spec a b
  have hc := c.hBounds
  rw [show I128.checked_add a b = core.num.checked_add_IScalar a b from rfl]
  cases ho : core.num.checked_add_IScalar a b with
  | none =>
    rw [ho] at hs
    simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs hc
    omega
  | some z =>
    rw [ho] at hs
    congr 1
    exact IScalar.eq_of_val_eq (by omega)

theorem i128_checked_sub_some (a b c : Std.I128) (h : a.val - b.val = c.val) :
    I128.checked_sub a b = some c := by
  have hs := I128.checked_sub_bv_spec a b
  have hc := c.hBounds
  rw [show I128.checked_sub a b = core.num.checked_sub_IScalar a b from rfl]
  cases ho : core.num.checked_sub_IScalar a b with
  | none =>
    rw [ho] at hs
    simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs hc
    omega
  | some z =>
    rw [ho] at hs
    congr 1
    exact IScalar.eq_of_val_eq (by omega)

theorem i128_checked_mul_some (a b c : Std.I128) (h : a.val * b.val = c.val) :
    I128.checked_mul a b = some c := by
  have hs := I128.checked_mul_bv_spec a b
  have hc := c.hBounds
  rw [show I128.checked_mul a b = core.num.checked_mul_IScalar a b from rfl]
  cases ho : core.num.checked_mul_IScalar a b with
  | none =>
    rw [ho] at hs
    simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs hc
    omega
  | some z =>
    rw [ho] at hs
    congr 1
    exact IScalar.eq_of_val_eq (by omega)

end EntrypointsAeneas.Proofs.HostBridge
