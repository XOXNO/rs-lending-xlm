import OracleAeneas.Proofs.Lp

open Aeneas Aeneas.Std Result
open oracle_aeneas

set_option maxRecDepth 20000

namespace OracleAeneas.Proofs

theorem i128_min_comm (x y : Std.I128) :
    core.cmp.impls.OrdI128.min x y = core.cmp.impls.OrdI128.min y x :=
  IScalar.eq_of_val_eq (by simp only [core.cmp.impls.OrdI128.min_val]; omega)

theorem i128_max_comm (x y : Std.I128) :
    core.cmp.impls.OrdI128.max x y = core.cmp.impls.OrdI128.max y x :=
  IScalar.eq_of_val_eq (by simp only [core.cmp.impls.OrdI128.max_val]; omega)

theorem amp_contains (amp : Std.U128) :
    core.ops.range.RangeInclusive.contains core.cmp.PartialOrdU128 core.cmp.PartialOrdU128
      core.cmp.PartialOrdU128 ⟨oracle.lp_stable.MIN_AMP, oracle.lp_stable.MAX_AMP, false⟩ amp
      = ok (decide (1 ≤ amp.val ∧ amp.val ≤ 1000000)) := by
  rw [show oracle.lp_stable.MIN_AMP = 1#u128 by unfold oracle.lp_stable.MIN_AMP; rfl,
    show oracle.lp_stable.MAX_AMP = 1000000#u128 by unfold oracle.lp_stable.MAX_AMP; rfl]
  unfold core.ops.range.RangeInclusive.contains
  by_cases ha : 1 ≤ amp.val <;> by_cases hb : amp.val ≤ 1000000 <;>
    simp [core.cmp.impls.PartialOrdU128.le, ha, hb]

theorem max_normalized_reserve_eq :
    ∃ M : Std.U128, oracle.lp_stable.MAX_NORMALIZED_RESERVE_WAD = ok M ∧ M.val = 10^34 := by
  unfold oracle.lp_stable.MAX_NORMALIZED_RESERVE_WAD core.num.U128.pow UScalar.tryMk
  rw [show (10#u128 : Std.U128).val = 10 by simp, show (34#u32 : Std.U32).val = 34 by simp]
  have hp := UScalar.tryMkOpt_eq .U128 ((10 : Nat) ^ 34)
  cases ho : UScalar.tryMkOpt .U128 ((10 : Nat) ^ 34) with
  | none => rw [ho] at hp; simp only [UScalar.inBounds, UScalarTy.numBits] at hp; norm_num at hp
  | some M => rw [ho] at hp; exact ⟨M, by simp [Result.ofOption], hp.1⟩

theorem solve_stable_d_symmetric (env : oracle_soroban_sdk_aeneas_shim.Env) (xa xb : Std.I128) (amp : Std.U128) :
    oracle.lp_stable.solve_stable_d env xa xb amp = oracle.lp_stable.solve_stable_d env xb xa amp := by
  unfold oracle.lp_stable.solve_stable_d
  simp only [core.ops.range.RangeInclusive.new, bind_ok, amp_contains, lift]
  by_cases h1 : xa ≤ 0#i128 <;> by_cases h2 : xb ≤ 0#i128 <;> simp only [h1, h2, ↓reduceIte]
  by_cases h3 : 1 ≤ amp.val ∧ amp.val ≤ 1000000 <;> simp only [h3, decide_false, ↓reduceIte, Bool.false_eq_true]
  obtain ⟨M, hM, _⟩ := max_normalized_reserve_eq
  rw [hM]; simp only [bind_ok]
  by_cases h4 : IScalar.hcast .U128 xa > M <;> by_cases h5 : IScalar.hcast .U128 xb > M <;>
    simp only [h4, h5, ↓reduceIte]
  rw [i128_min_comm, i128_max_comm]

theorem solve_stable_d_rejects_amp (env : oracle_soroban_sdk_aeneas_shim.Env) (xa xb : Std.I128)
    (amp : Std.U128) (hamp : amp.val < 1 ∨ 1000000 < amp.val) :
    oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Err .InvalidPrice) := by
  unfold oracle.lp_stable.solve_stable_d
  simp only [core.ops.range.RangeInclusive.new, bind_ok, amp_contains,
    show ¬ (1 ≤ amp.val ∧ amp.val ≤ 1000000) by omega, decide_false, Bool.false_eq_true, ↓reduceIte]
  split <;> [rfl; split <;> rfl]

theorem solve_stable_d_rejects_reserve (env : oracle_soroban_sdk_aeneas_shim.Env) (xa xb : Std.I128)
    (amp : Std.U128) (h : xa.val ≤ 0 ∨ xb.val ≤ 0 ∨ 10^34 < xa.val ∨ 10^34 < xb.val) :
    oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Err .InvalidPrice) := by
  have h0 : (0#i128 : Std.I128).val = 0 := by simp
  by_cases ha : xa ≤ 0#i128
  · unfold oracle.lp_stable.solve_stable_d; simp [ha]
  by_cases hb : xb ≤ 0#i128
  · unfold oracle.lp_stable.solve_stable_d; simp [ha, hb]
  by_cases hamp : amp.val < 1 ∨ 1000000 < amp.val
  · exact solve_stable_d_rejects_amp env xa xb amp hamp
  rw [IScalar.le_equiv, h0] at ha hb
  have hca := hcast_u128_val xa (by omega); have hcb := hcast_u128_val xb (by omega)
  obtain ⟨M, hM, hMv⟩ := max_normalized_reserve_eq
  unfold oracle.lp_stable.solve_stable_d
  simp only [show ¬ (xa ≤ 0#i128) by rw [IScalar.le_equiv, h0]; omega,
    show ¬ (xb ≤ 0#i128) by rw [IScalar.le_equiv, h0]; omega, ↓reduceIte,
    core.ops.range.RangeInclusive.new, bind_ok, amp_contains,
    show 1 ≤ amp.val ∧ amp.val ≤ 1000000 by omega, lift, hM]
  by_cases h4 : IScalar.hcast .U128 xa > M
  · simp [h4]
  · simp [h4, show IScalar.hcast .U128 xb > M by simp only [gt_iff_lt, UScalar.lt_equiv] at h4 ⊢; omega]

theorem fair_stable_lp_price_wad_rejects_degenerate (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128)
    (h : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨ b.price_wad.val ≤ 0 ∨
      s.total_shares.val ≤ 0) :
    oracle.lp_stable.fair_stable_lp_price_wad env a b s amp = ok (.Err .InvalidPrice) := by
  unfold oracle.lp_stable.fair_stable_lp_price_wad
  simp only [IScalar.le_equiv, show (0#i128 : Std.I128).val = 0 by simp]
  rcases h with h | h | h | h | h <;> simp [h]

theorem fair_stable_lp_price_wad_rejects_amp (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128)
    (hamp : amp.val < 1 ∨ 1000000 < amp.val) :
    oracle.lp_stable.fair_stable_lp_price_wad env a b s amp = ok (.Err .InvalidPrice) := by
  by_cases hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0
  · exact fair_stable_lp_price_wad_rejects_degenerate env a b s amp hdeg
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards (a := a) (b := b) (s := s) (by omega)
  unfold oracle.lp_stable.fair_stable_lp_price_wad
  simp only [g1, g2, g3, g4, g5, ↓reduceIte]
  rcases try_amount_to_wad_cases a.reserve a.decimals with ⟨xa, ha⟩ | ha <;>
  rcases try_amount_to_wad_cases b.reserve b.decimals with ⟨xb, hb⟩ | hb <;>
    simp [ha, hb, core.result.Result.Insts.CoreOpsTry.branch,
      core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual,
      core.convert.FromSame.from, solve_stable_d_rejects_amp env _ _ amp hamp]

theorem fair_stable_lp_price_wad_symmetric (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128) :
    oracle.lp_stable.fair_stable_lp_price_wad env a b s amp =
      oracle.lp_stable.fair_stable_lp_price_wad env b a s amp := by
  by_cases hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0
  · rw [fair_stable_lp_price_wad_rejects_degenerate env a b s amp hdeg,
      fair_stable_lp_price_wad_rejects_degenerate env b a s amp (by omega)]
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards (a := a) (b := b) (s := s) (by omega)
  unfold oracle.lp_stable.fair_stable_lp_price_wad
  simp only [g1, g2, g3, g4, g5, ↓reduceIte]
  rcases try_amount_to_wad_cases a.reserve a.decimals with ⟨xa, ha⟩ | ha <;>
  rcases try_amount_to_wad_cases b.reserve b.decimals with ⟨xb, hb⟩ | hb <;>
    simp only [ha, hb, bind_ok, core.result.Result.Insts.CoreOpsTry.branch]
  rw [solve_stable_d_symmetric env xa xb amp, i128_min_comm]

theorem fair_stable_lp_price_wad_tracks_cheaper_leg (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (p₁ p₂ : Std.I128) (s : oracle.lp.LpSupply) (amp : Std.U128)
    (h₁ : a.price_wad.val ≤ p₁.val) (h₂ : a.price_wad.val ≤ p₂.val) :
    oracle.lp_stable.fair_stable_lp_price_wad env a { b with price_wad := p₁ } s amp =
      oracle.lp_stable.fair_stable_lp_price_wad env a { b with price_wad := p₂ } s amp := by
  have hmin (p : Std.I128) (hp : a.price_wad.val ≤ p.val) :
      core.cmp.impls.OrdI128.min a.price_wad p = a.price_wad :=
    IScalar.eq_of_val_eq (by simp only [core.cmp.impls.OrdI128.min_val]; omega)
  unfold oracle.lp_stable.fair_stable_lp_price_wad
  simp only [hmin p₁ h₁, hmin p₂ h₂]
  have h0 : (0#i128 : Std.I128).val = 0 := by simp
  by_cases ha : a.price_wad ≤ 0#i128
  · simp [ha]
  · simp only [ha, show ¬ (p₁ ≤ 0#i128) by rw [IScalar.le_equiv, h0] at ha ⊢; omega,
      show ¬ (p₂ ≤ 0#i128) by rw [IScalar.le_equiv, h0] at ha ⊢; omega, ↓reduceIte]

end OracleAeneas.Proofs
