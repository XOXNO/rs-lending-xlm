/-
`liquidation::math::split_seized_shares`: the credit-mode split of seized
supply shares into the protocol fee and the liquidator's part.
-/
import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.Value
import ControllerAeneas.Proofs.Basic
import ControllerAeneas.Proofs.Wrappers

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000

namespace ControllerAeneas.Proofs

/-- `i128::from(u32)` is the same number. -/
theorem i128_from_u32_spec (x : Std.U32) :
    I128.Insts.CoreConvertFromU32.from x ⦃ r => r.val = x.val ⦄ :=
  SorobanLeanAeneas.ResultLemmas.i128_from_u32_spec x

/-- **`split_seized_shares` conserves shares and rounds the fee up.** For
seized shares `S`, bonus shares `0 ≤ b ≤ S` and a fee rate `f < BPS` (bps),
the call returns (does not abort) `(fee, liq)` with
* `fee = ⌈b·f / BPS⌉` (the protocol fee rounds up, in the protocol's favour);
* `fee + liq = S` exactly: no share is created or destroyed;
* `0 ≤ fee ≤ b` and `0 ≤ liq ≤ S`: the fee never exceeds the bonus, so the
  liquidator always keeps at least the non-bonus part `S − b`.

Hypotheses: `0 ≤ b ≤ S` (a `SeizeEntry` with `0 ≤ bonus_scaled ≤
scaled_amount`, checked by `LiquidationPlan::validate`) and `f < BPS` (the
position's stamped `liquidation_fees`, validated below 100%). The two internal
re-checks (`fee ≤ S`, `fee + liq == S`) are therefore dead code: they can
never fire. -/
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
  have hone : (math.fp.Bps.ONE : Std.I128).val = 10^4 := by
    unfold math.fp.Bps.ONE
    exact BPS_val
  simp only [ray_lt, ray_gt, bps_ge, hz, bind_ok]
  have hS0 : 0 ≤ S.val := by omega
  have c1 : ¬ (decide (S.val < 0) = true) := by simp; omega
  have c2 : ¬ (decide (b.val < 0) = true) := by simp; omega
  have c3 : ¬ (decide (S.val < b.val) = true) := by simp; omega
  have c4 : ¬ (decide (math.fp.Bps.ONE.val ≤ fees.val) = true) := by
    simp only [hone, hfees, decide_eq_true_eq]
    omega
  simp only [massert, c1, c2, c3, c4, not_false_eq_true, ↓reduceIte, bind_ok,
    Bool.false_eq_true, decide_eq_true_eq]
  have hf0 : 0 ≤ (f.val : Int) := by omega
  have hfee_le : fees.val ≤ 10^4 := by omega
  have hfee0 : 0 ≤ fees.val := by omega
  have hbb := b.hBounds
  simp only [IScalarTy.numBits] at hbb
  step with apply_to_ray_ceil_le env fees b hb0 hfee0 hfee_le as ⟨fee, hfee, _, _⟩
  rw [hfees] at hfee
  have hfe0 : 0 ≤ fee.val := IsCeil.ge_of (by norm_num) hfee (by simpa using mul_nonneg hb0 hf0)
  have hfeb : fee.val ≤ b.val := by
    by_contra h
    have h1 : (b.val + 1) * 10^4 ≤ fee.val * 10^4 := mul_le_mul_of_nonneg_right (by omega) (by norm_num)
    have h2 : b.val * f.val ≤ b.val * 10^4 := mul_le_mul_of_nonneg_left (by omega) hb0
    nlinarith [((isCeil_pos (by norm_num)).mp hfee).2]
  have c5 : ¬ (S.val < fee.val) := by omega
  simp only [c5, not_false_eq_true, ↓reduceIte, bind_ok, math.fp.Ray.checked_sub]
  step with checked_sub_nonneg_spec env S fee (by omega) (by omega) as ⟨liq, hliq⟩
  unfold math.fp.Ray.checked_add
  have hSb := S.hBounds
  simp only [IScalarTy.numBits] at hSb
  step with checked_add_raw_spec env fee liq (by rw [hliq]; omega) as ⟨t, ht⟩
  simp only [bind_ok, ray_ne]
  have c6 : ¬ (t ≠ S) := by
    intro h; exact h (IScalar.eq_of_val_eq (by rw [ht, hliq]; ring))
  simp only [c6, decide_false, Bool.false_eq_true, not_false_eq_true, ↓reduceIte, bind_ok]
  refine (WP.spec_ok _).mpr ?_
  dsimp only
  refine ⟨hfee, by rw [hliq]; ring, hfe0, hfeb, by omega, by omega⟩

end ControllerAeneas.Proofs
