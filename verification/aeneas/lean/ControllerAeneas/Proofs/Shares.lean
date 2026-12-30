import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.Value
import ControllerAeneas.Proofs.Basic
import ControllerAeneas.Proofs.Wrappers

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas

set_option maxRecDepth 20000

namespace ControllerAeneas.Proofs

theorem i128_from_u32_spec (x : Std.U32) :
    I128.Insts.CoreConvertFromU32.from x ⦃ r => r.val = x.val ⦄ :=
  SorobanLeanAeneas.ResultLemmas.i128_from_u32_spec x

theorem split_seized_shares_spec (env : Env) (S b : math.fp.Ray) (f : Std.U32)
    (hb0 : 0 ≤ b.val) (hbS : b.val ≤ S.val) (hf : (f.val : Int) < 10^4) :
    positions.liquidation.math.split_seized_shares env S b f ⦃ r =>
      IsCeil (b.val * f.val) (10^4) r.1.val ∧
      r.1.val + r.2.val = S.val ∧
      0 ≤ r.1.val ∧ r.1.val ≤ b.val ∧ 0 ≤ r.2.val ∧ r.2.val ≤ S.val ⦄ := by
  unfold positions.liquidation.math.split_seized_shares
  simp only [math.fp.Bps.from, core.convert.IntoFrom.into]
  step with i128_from_u32_spec f as ⟨fees, hfees⟩
  have hz : (math.fp.Ray.ZERO : Std.I128).val = 0 := by unfold math.fp.Ray.ZERO; rfl
  have hone : (math.fp.Bps.ONE : Std.I128).val = 10^4 := by unfold math.fp.Bps.ONE; exact BPS_val
  simp only [ray_lt, ray_gt, bps_ge, hz, hone, hfees, massert, decide_eq_true_eq,
    show ¬ S.val < 0 by omega, show ¬ b.val < 0 by omega, show ¬ S.val < b.val by omega,
    show ¬ (10^4 : Int) ≤ f.val by omega, not_false_eq_true, ↓reduceIte, bind_ok]
  step with apply_to_ray_ceil_le env fees b hb0 (by omega) (by omega) as ⟨fee, hfee, _, _⟩
  rw [hfees] at hfee
  have hfe0 : 0 ≤ fee.val := IsCeil.ge_of (by norm_num) hfee (by simpa using mul_nonneg hb0 (by omega))
  have hfeb : fee.val ≤ b.val := by
    by_contra h
    have h1 : (b.val + 1) * 10^4 ≤ fee.val * 10^4 := mul_le_mul_of_nonneg_right (by omega) (by norm_num)
    have h2 : b.val * f.val ≤ b.val * 10^4 := mul_le_mul_of_nonneg_left (by omega) hb0
    nlinarith [((isCeil_pos (by norm_num)).mp hfee).2]
  simp only [show ¬ S.val < fee.val by omega, not_false_eq_true, ↓reduceIte, bind_ok,
    math.fp.Ray.checked_sub, math.fp.Ray.checked_add]
  step with checked_sub_nonneg_spec env S fee hfe0 (by omega) as ⟨liq, hliq⟩
  have hSb := SorobanLeanAeneas.ResultLemmas.i128_bounds S
  step with checked_add_raw_spec env fee liq (by rw [hliq]; omega) as ⟨t, ht⟩
  have c6 : ¬ (t ≠ S) := fun h => h (IScalar.eq_of_val_eq (by omega))
  simp only [bind_ok, ray_ne, c6, decide_false, Bool.false_eq_true, not_false_eq_true, ↓reduceIte]
  refine (WP.spec_ok _).mpr ?_
  dsimp only
  exact ⟨hfee, by omega, hfe0, hfeb, by omega, by omega⟩

end ControllerAeneas.Proofs
