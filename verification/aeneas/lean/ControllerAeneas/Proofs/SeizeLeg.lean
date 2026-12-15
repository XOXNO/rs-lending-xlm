import ControllerAeneas.Proofs.SeizeBasic

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 4000000

namespace ControllerAeneas.Proofs

structure SzLeg where
  s : Int
  i : Int
  p : Int
  dec : Nat
  f : Int
  C : Int
  B : Int
  opb : Int
  rad : Bool
  sa : Bool

namespace SzLeg

def Dd (g : SzLeg) : Int := 10 ^ (27 - g.dec)
def A (g : SzLeg) : Int := huD (g.s * g.i) (10^27)
def V (g : SzLeg) : Int := huv g.s g.i g.p
def Sh (g : SzLeg) : Int := huD (g.V * 10^18) g.C
def L (g : SzLeg) : Int := huD (g.B * g.Sh) (10^18)
def Q (g : SzLeg) : Int := huD (g.L * 10^18) g.p
def S0 (g : SzLeg) : Int := min (g.Q * 10^9) (2^127 - 1)
def WU (g : SzLeg) : Prop := g.sa = false ∧ g.dec < 3 ∧ g.S0 < g.A
instance (g : SzLeg) : Decidable g.WU := by unfold WU; infer_instance
def S1 (g : SzLeg) : Int :=
  if g.WU then (if g.rad then min (clD g.S0 g.Dd * g.Dd) g.A else g.S0 / g.Dd * g.Dd) else g.S0
def A1 (g : SzLeg) : Int := if g.WU then huD g.S1 (10^9) else g.Q
def WUsd (g : SzLeg) : Int := huD (g.A1 * g.p) (10^18)
def Uns (g : SzLeg) : Int :=
  if g.WU ∧ g.rad = false then (if g.WUsd < g.L then g.L - g.WUsd else 0) else 0
def Capped (g : SzLeg) : Int := if g.sa then g.A else min g.S1 g.A
def Base (g : SzLeg) : Int := min (g.A1 * 10^18 / g.opb * 10^9) (2^127 - 1)
def Bonus (g : SzLeg) : Int := if g.Base < g.Capped then g.Capped - g.Base else 0
def FeeR (g : SzLeg) : Int := huD (g.Bonus * g.f) (10^4)
def Seized (g : SzLeg) : Int := if g.Capped = g.A then g.s else g.Capped * 10^27 / g.i
def Bsc (g : SzLeg) : Int := min (g.Bonus * 10^27 / g.i) g.Seized
def Amt (g : SzLeg) : Int := if g.Capped = g.A then huD g.Capped g.Dd else g.Capped / g.Dd
def PG (g : SzLeg) : Int := if huD g.A g.Dd ≤ g.Amt then g.s * g.i / 10^27 / g.Dd else g.Amt
def FeeA (g : SzLeg) : Int := g.FeeR / g.Dd
def Bumped (g : SzLeg) : Int := if 0 < g.FeeR ∧ g.FeeA = 0 then 1 else g.FeeA
def Real (g : SzLeg) : Int := if g.Base < g.PG * g.Dd then (g.PG * g.Dd - g.Base) / g.Dd else 0
def PFee (g : SzLeg) : Int := min g.Bumped g.Real
def Emit (g : SzLeg) : Prop := 0 < g.S1 ∧ 0 < g.Capped ∧ 0 < g.Seized ∧ 0 < g.Amt

end SzLeg

structure SzLegOK (g : SzLeg) : Prop where
  s0 : 0 ≤ g.s
  sB : g.s ≤ 2^126
  i0 : 0 < g.i
  p0 : 0 < g.p
  dec18 : g.dec ≤ 18
  f0 : 0 ≤ g.f
  fB : g.f ≤ 10^4
  vd : VD g.s g.i g.p
  siB : g.s * g.i ≤ 2^126 * 10^27
  C0 : 0 < g.C
  VC : g.V ≤ g.C
  B0 : 0 ≤ g.B
  BQ : g.B * 10^18 ≤ 2^126 * g.p
  opbW : 10^18 ≤ g.opb

namespace SzLegOK

variable {g : SzLeg} (h : SzLegOK g)
include h

theorem Dd_pos : 0 < g.Dd := by unfold SzLeg.Dd; positivity
theorem Dd_le : g.Dd ≤ 10^27 := by unfold SzLeg.Dd; exact pow_le_pow_right₀ (by norm_num) (by omega)
theorem Dd_ge : 10^9 ≤ g.Dd := by
  unfold SzLeg.Dd; exact pow_le_pow_right₀ (by norm_num) (by have := h.dec18; omega)
theorem si0 : 0 ≤ g.s * g.i := mul_nonneg h.s0 h.i0.le
theorem A0 : 0 ≤ g.A := sz_huD_nonneg _ _ (by norm_num) h.si0
theorem A_two : 2 * g.A * 10^27 ≤ 2 * (g.s * g.i) + 10^27 := (sz_huD_bounds _ _ (by norm_num)).1
theorem A_two' : 2 * (g.s * g.i) + 10^27 < 2 * g.A * 10^27 + 2 * 10^27 := (sz_huD_bounds _ _ (by norm_num)).2
theorem AB : g.A ≤ 2^126 := by
  by_contra hc
  nlinarith [h.A_two, h.siB, mul_le_mul_of_nonneg_right (by omega : 2^126 + 1 ≤ g.A) (by norm_num : (0 : Int) ≤ 10^27)]

theorem V0 : 0 ≤ g.V := by
  obtain ⟨hs, hi, hp, -, -⟩ := h.vd; unfold SzLeg.V huv
  exact sz_huD_nonneg _ _ (by norm_num) (mul_nonneg (sz_huD_nonneg _ _ (by norm_num)
    (sz_huD_nonneg _ _ (by norm_num) (mul_nonneg hs hi))) hp)

theorem Sh0 : 0 ≤ g.Sh := sz_huD_nonneg _ _ h.C0 (mul_nonneg h.V0 (by norm_num))
theorem ShW : g.Sh ≤ 10^18 := sz_huD_le_of _ _ _ h.C0 (by nlinarith [h.VC])
theorem L0 : 0 ≤ g.L := sz_huD_nonneg _ _ (by norm_num) (mul_nonneg h.B0 h.Sh0)
theorem LB : g.L ≤ g.B := sz_huD_le_of _ _ _ (by norm_num) (by nlinarith [h.ShW, h.B0])
theorem Q0 : 0 ≤ g.Q := sz_huD_nonneg _ _ h.p0 (mul_nonneg h.L0 (by norm_num))
theorem QB : g.Q ≤ 2^126 := sz_huD_le_of _ _ _ h.p0 (by nlinarith [h.LB, h.BQ])
theorem S0_le : g.S0 ≤ g.Q * 10^9 := min_le_left _ _
theorem S0_max : g.S0 ≤ 2^127 - 1 := min_le_right _ _
theorem S00 : 0 ≤ g.S0 := le_min (by have := h.Q0; omega) (by norm_num)

theorem S1_0 : 0 ≤ g.S1 := by
  have hD := h.Dd_pos; unfold SzLeg.S1; split_ifs
  · exact le_min (mul_nonneg (sz_clD_nonneg _ _ hD h.S00) hD.le) h.A0
  · exact mul_nonneg (sz_div_nonneg _ _ hD h.S00) hD.le
  · exact h.S00

theorem S1_le : g.S1 ≤ max g.S0 g.A := by
  have hD := h.Dd_pos; unfold SzLeg.S1; split_ifs
  · exact le_trans (min_le_right _ _) (le_max_right _ _)
  · exact le_trans (sz_div_bounds g.S0 g.Dd hD).1 (le_max_left _ _)
  · exact le_max_left _ _

theorem S1B : g.S1 ≤ 2^127 - 1 := le_trans h.S1_le (max_le h.S0_max (by have := h.AB; omega))

theorem A1_0 : 0 ≤ g.A1 := by
  unfold SzLeg.A1; split_ifs
  · exact sz_huD_nonneg _ _ (by norm_num) h.S1_0
  · exact h.Q0

theorem A1B : g.A1 ≤ 2^126 := by
  unfold SzLeg.A1; split_ifs
  · exact sz_huD_le_of _ _ _ (by norm_num) (by have := h.S1B; omega)
  · exact h.QB

theorem Capped0 : 0 ≤ g.Capped := by unfold SzLeg.Capped; split_ifs; exact h.A0; exact le_min h.S1_0 h.A0
theorem CappedA : g.Capped ≤ g.A := by unfold SzLeg.Capped; split_ifs; exact le_refl _; exact min_le_right _ _

theorem Base0 : 0 ≤ g.Base :=
  le_min (mul_nonneg (sz_div_nonneg _ _ (lt_of_lt_of_le (by norm_num) h.opbW)
    (mul_nonneg h.A1_0 (by norm_num))) (by norm_num)) (by norm_num)

theorem Bonus0 : 0 ≤ g.Bonus := by unfold SzLeg.Bonus; split_ifs <;> omega
theorem BonusC : g.Bonus ≤ g.Capped := by have := h.Base0; have := h.Capped0; unfold SzLeg.Bonus; split_ifs <;> omega

theorem wusd_fit (x : Int) (hx0 : 0 ≤ x) (hxA : x ≤ g.A) :
    huD (huD x (10^9) * g.p) (10^18) ≤ 2^127 - 1 := by
  obtain ⟨-, -, hp, -, hB⟩ := h.vd
  have h1 := sz_huD_bounds x (10^9) (by norm_num)
  have h3 : huD x (10^9) * (10^27 * 10^9) ≤ g.s * g.i + 2 * 10^27 * 10^9 := by nlinarith [h.A_two]
  exact sz_huD_le_of _ _ _ (by norm_num) (by nlinarith [mul_le_mul_of_nonneg_right h3 hp])

theorem part_le (x : Int) (hxA : x < g.A) : x * 10^27 / g.i ≤ g.s :=
  sz_div_le_of _ _ _ h.i0 (by nlinarith [h.A_two])

theorem div_fit (x : Int) (hxA : x ≤ g.A) : x * 10^27 / g.i ≤ g.s + 10^27 :=
  sz_div_le_of _ _ _ h.i0 (by nlinarith [h.A_two, h.i0, h.s0])

theorem WU_A1 (hw : g.WU) : g.A1 = huD g.S1 (10^9) := by unfold SzLeg.A1; rw [ite_eq_left hw]
theorem nWU_A1 (hw : ¬ g.WU) : g.A1 = g.Q := by unfold SzLeg.A1; rw [ite_eq_right hw]
theorem nWU_S1 (hw : ¬ g.WU) : g.S1 = g.S0 := by unfold SzLeg.S1; rw [ite_eq_right hw]
theorem nWU_Uns (hw : ¬ g.WU) : g.Uns = 0 := by unfold SzLeg.Uns; rw [ite_eq_right fun c => hw c.1]
theorem Uns0 : 0 ≤ g.Uns := by unfold SzLeg.Uns; split_ifs <;> omega
theorem UnsL : g.Uns ≤ g.L := by
  have := h.L0; have := sz_huD_nonneg (g.A1 * g.p) (10^18) (by norm_num) (mul_nonneg h.A1_0 h.p0.le)
  unfold SzLeg.Uns SzLeg.WUsd; split_ifs <;> omega

theorem seized_le (he : g.Emit) : 0 < g.Seized ∧ g.Seized ≤ g.s := by
  refine ⟨he.2.2.1, ?_⟩; unfold SzLeg.Seized; split_ifs with c
  · exact le_refl _
  · exact h.part_le _ (lt_of_le_of_ne h.CappedA c)

theorem bsc_le (he : g.Emit) : 0 ≤ g.Bsc ∧ g.Bsc ≤ g.Seized :=
  ⟨le_min (sz_div_nonneg _ _ h.i0 (by have := h.Bonus0; positivity)) he.2.2.1.le, min_le_right _ _⟩

theorem F_le_H : g.s * g.i / 10^27 / g.Dd ≤ huD g.A g.Dd := by
  have hD := h.Dd_pos
  have hfa : g.s * g.i / 10^27 ≤ g.A := by
    by_contra c
    nlinarith [sz_div_bounds (g.s * g.i) (10^27) (by norm_num), h.A_two',
      mul_le_mul_of_nonneg_right (by omega : g.A + 1 ≤ g.s * g.i / 10^27) (by norm_num : (0 : Int) ≤ 10^27)]
  by_contra c
  nlinarith [sz_div_bounds (g.s * g.i / 10^27) g.Dd hD, sz_huD_bounds g.A g.Dd hD,
    mul_le_mul_of_nonneg_right (by omega : huD g.A g.Dd + 1 ≤ g.s * g.i / 10^27 / g.Dd) hD.le]

theorem PG_le : 0 ≤ g.PG ∧ g.PG ≤ g.Amt := by
  have hD := h.Dd_pos; have hF := h.F_le_H
  have hF0 : 0 ≤ g.s * g.i / 10^27 / g.Dd := sz_div_nonneg _ _ hD (sz_div_nonneg _ _ (by norm_num) h.si0)
  have hA0 : 0 ≤ g.Amt := by
    unfold SzLeg.Amt; split_ifs; exact sz_huD_nonneg _ _ hD h.Capped0; exact sz_div_nonneg _ _ hD h.Capped0
  unfold SzLeg.PG; split_ifs <;> omega

theorem fee_le (he : g.Emit) : 0 < g.Amt ∧ 0 ≤ g.PFee ∧ g.PFee ≤ g.Amt := by
  have hD := h.Dd_pos; have hpg := h.PG_le; have hb := h.Base0
  have hfa : 0 ≤ g.FeeA := sz_div_nonneg _ _ hD (sz_huD_nonneg _ _ (by norm_num) (mul_nonneg h.Bonus0 h.f0))
  have hbu : 0 ≤ g.Bumped := by unfold SzLeg.Bumped; split_ifs <;> omega
  have hre : 0 ≤ g.Real ∧ g.Real ≤ g.PG := by
    unfold SzLeg.Real; split_ifs
    · exact ⟨sz_div_nonneg _ _ hD (by omega), sz_div_le_of _ _ _ hD (by nlinarith)⟩
    · exact ⟨le_refl _, hpg.1⟩
  exact ⟨he.2.2.2, le_min hbu hre.1, le_trans (min_le_right _ _) (le_trans hre.2 hpg.2)⟩

theorem amt_le : g.Amt ≤ huD g.A g.Dd := by
  have hD := h.Dd_pos; unfold SzLeg.Amt; split_ifs with c
  · rw [c]
  · by_contra c'
    nlinarith [sz_div_bounds g.Capped g.Dd hD, sz_huD_bounds g.A g.Dd hD, h.CappedA,
      mul_le_mul_of_nonneg_right (by omega : huD g.A g.Dd + 1 ≤ g.Capped / g.Dd) hD.le]

theorem seized_val : 2 * (g.Seized * g.i) ≤ 10^27 * (2 * g.Capped + 1) := by
  unfold SzLeg.Seized; split_ifs with c
  · rw [c]; nlinarith [h.A_two']
  · nlinarith [sz_div_bounds (g.Capped * 10^27) g.i h.i0]

theorem capped_le (hsa : g.sa = false) : g.Capped ≤ g.S1 := by
  unfold SzLeg.Capped; rw [hsa]; exact min_le_left _ _

theorem S1_le_S0 : g.S1 ≤ g.S0 + (if g.WU ∧ g.rad = true then g.Dd - 1 else 0) := by
  have hD := h.Dd_pos; unfold SzLeg.S1
  by_cases hw : g.WU
  · by_cases hr : g.rad = true
    · rw [ite_eq_left hw, ite_eq_left hr, ite_eq_left ⟨hw, hr⟩]
      exact le_trans (min_le_left _ _) (by linarith [(sz_clD_bounds g.S0 g.Dd hD).2])
    · rw [ite_eq_left hw, ite_eq_right hr, ite_eq_right fun c => hr c.2]
      linarith [(sz_div_bounds g.S0 g.Dd hD).1]
  · rw [ite_eq_right hw, ite_eq_right fun c => hw c.1]; omega

theorem seized_value_le_budget (hsa : g.sa = false) :
    2 * (g.Seized * g.i * g.p) ≤ 2 * 10^54 * g.L +
      10^27 * g.p * (10^9 + 1 + 2 * (if g.WU ∧ g.rad = true then g.Dd - 1 else 0)) := by
  have hp := h.p0; have h1 := h.seized_val; have h2 := h.capped_le hsa
  have h3 := h.S1_le_S0; have h4 := h.S0_le
  have h5 := sz_huD_bounds (g.L * 10^18) g.p hp
  change 2 * g.Q * g.p ≤ _ ∧ _ at h5
  generalize (if g.WU ∧ g.rad = true then g.Dd - 1 else 0) = X at h3 ⊢
  nlinarith [mul_le_mul_of_nonneg_right h1 hp.le,
    mul_le_mul_of_nonneg_right (by omega : g.Capped ≤ g.Q * 10^9 + X) hp.le]

end SzLegOK

end ControllerAeneas.Proofs
