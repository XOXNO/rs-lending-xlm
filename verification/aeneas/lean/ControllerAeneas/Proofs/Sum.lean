import ControllerAeneas.Proofs.Basic
open Aeneas Aeneas.Std Result controller_aeneas
set_option maxRecDepth 20000
namespace ControllerAeneas.Proofs
def usdSum (l : List types.RepayEntry) : Int := (l.map (fun e => e.usd_wad.val)).sum
abbrev FitsI128 (v : Int) : Prop := -2^127 ≤ v ∧ v < 2^127
theorem usdSum_cons (e : types.RepayEntry) (l : List types.RepayEntry) :
    usdSum (e :: l) = e.usd_wad.val + usdSum l := by simp [usdSum]
theorem sum_repaid_usd_loop_cons (env : Env) (e : types.RepayEntry) (l : List types.RepayEntry) (acc : math.fp.Wad) :
    positions.liquidation.math.sum_repaid_usd_loop (e :: l) env acc = (do
      let t ← math.fp.checked_add_raw env acc e.usd_wad
      positions.liquidation.math.sum_repaid_usd_loop l env t) := by
  conv => lhs; unfold positions.liquidation.math.sum_repaid_usd_loop; rw [loop]
  simp [positions.liquidation.math.sum_repaid_usd_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    math.fp.Wad.checked_add, positions.liquidation.math.sum_repaid_usd_loop]
theorem sum_repaid_usd_loop_nil (env : Env) (acc : math.fp.Wad) :
    positions.liquidation.math.sum_repaid_usd_loop [] env acc = ok acc := by
  unfold positions.liquidation.math.sum_repaid_usd_loop; rw [loop]
  simp [positions.liquidation.math.sum_repaid_usd_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]
theorem sum_repaid_usd_loop_spec (env : Env) : ∀ (l : List types.RepayEntry) (acc : math.fp.Wad),
      (∀ k, k ≤ l.length → FitsI128 (acc.val + usdSum (l.take k))) →
      positions.liquidation.math.sum_repaid_usd_loop l env acc ⦃ r => r.val = acc.val + usdSum l ⦄
  | [], acc, _ => by simp [sum_repaid_usd_loop_nil, usdSum]
  | e :: l, acc, hfit => by
    rw [sum_repaid_usd_loop_cons]
    step with checked_add_raw_spec env acc e.usd_wad (by simpa [usdSum, FitsI128] using hfit 1 (by simp)) as ⟨t, ht⟩
    refine WP.spec_mono (sum_repaid_usd_loop_spec env l t fun k hk => ?_) fun r hr => by
      rw [hr, ht, usdSum_cons]; ring
    have h2 := hfit (k + 1) (by simp; omega)
    simp only [List.take_succ_cons, usdSum_cons, FitsI128] at h2 ⊢; omega
theorem sum_repaid_usd_spec (env : Env) (l : List types.RepayEntry)
    (hfit : ∀ k, k ≤ l.length → FitsI128 (usdSum (l.take k))) :
    positions.liquidation.math.sum_repaid_usd env l ⦃ r => r.val = usdSum l ⦄ := by
  unfold positions.liquidation.math.sum_repaid_usd
  simp only [controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, bind_ok]
  have hz : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  refine WP.spec_mono (sum_repaid_usd_loop_spec env l math.fp.Wad.ZERO fun k hk => ?_) fun r hr => ?_
  · simpa [hz] using hfit k hk
  · simpa [hz] using hr
theorem usdSum_take_bounds (l : List types.RepayEntry) (hnn : ∀ e ∈ l, 0 ≤ e.usd_wad.val) :
    ∀ k, 0 ≤ usdSum (l.take k) ∧ usdSum (l.take k) ≤ usdSum l := by
  induction l with
  | nil => intro k; simp [usdSum]
  | cons e l ih =>
    intro k; have he := hnn e (by simp); have ih' := ih fun x hx => hnn x (by simp [hx])
    cases k with
    | zero => have := ih' 0; simp [usdSum] at this ⊢; linarith
    | succ k => have := ih' k; simp only [List.take_succ_cons, usdSum_cons]; omega
theorem sum_repaid_usd_nonneg (env : Env) (l : List types.RepayEntry)
    (hnn : ∀ e ∈ l, 0 ≤ e.usd_wad.val) (htot : usdSum l < 2^127) :
    positions.liquidation.math.sum_repaid_usd env l ⦃ r => r.val = usdSum l ∧ 0 ≤ r.val ⦄ := by
  have hb := usdSum_take_bounds l hnn
  exact WP.spec_mono
    (sum_repaid_usd_spec env l fun k _ => ⟨by linarith [(hb k).1], by linarith [(hb k).2]⟩)
    fun r hr => ⟨hr, by rw [hr]; simpa using (hb l.length).1⟩
end ControllerAeneas.Proofs
