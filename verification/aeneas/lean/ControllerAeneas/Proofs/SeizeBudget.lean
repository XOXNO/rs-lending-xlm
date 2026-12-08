import ControllerAeneas.Proofs.SeizeLoop

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000

namespace ControllerAeneas.Proofs

def SzLeg.SeizedVal (g : SzLeg) : Int := if g.Emit then g.Seized * g.i * g.p else 0

def SzLeg.Slack (g : SzLeg) : Int :=
  10^27 * g.p * (10^9 + 1 + 2 * (if g.WU ∧ g.rad = true then g.Dd - 1 else 0))

theorem SzLegOK.seizedVal_le {g : SzLeg} (h : SzLegOK g) (hsa : g.sa = false) :
    2 * g.SeizedVal ≤ 2 * 10^54 * g.L + g.Slack := by
  unfold SzLeg.SeizedVal SzLeg.Slack
  have hb := h.seized_value_le_budget hsa
  have := h.L0; have := h.p0; have := h.Dd_pos
  split_ifs at hb ⊢ <;> try linarith
  linarith [mul_nonneg (show 0 ≤ 10^27 * g.p by positivity) (show 0 ≤ 10^9 + 1 + 2 * (g.Dd - 1) by omega)]

theorem SzLegOK.L_share {g : SzLeg} (h : SzLegOK g) :
    4 * 10^18 * g.C * g.L ≤ 4 * g.B * 10^18 * g.V + 2 * g.C * (g.B + 10^18) := by
  have h1 := sz_huD_bounds (g.B * g.Sh) (10^18) (by norm_num)
  have h2 := sz_huD_bounds (g.V * 10^18) g.C h.C0
  change 2 * g.L * 10^18 ≤ _ ∧ _ at h1; change 2 * g.Sh * g.C ≤ _ ∧ _ at h2
  nlinarith [h.C0, h.B0]

theorem sz_lsum_mul_left {α : Type} (f : α → Int) (c : Int) (l : List α) :
    lsum (fun e => c * f e) l = c * lsum f l := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [lsum_cons, ih]; ring

theorem sz_lsum_lin {α : Type} (f h : α → Int) (c : Int) (l : List α) :
    lsum (fun e => c * f e + h e) l = c * lsum f l + lsum h l := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [lsum_cons, ih]; ring

theorem sz_lsum_bound {α : Type} (f g : α → Int) (a c : Int) :
    ∀ l : List α, (∀ e ∈ l, f e ≤ a * g e + c) → lsum f l ≤ a * lsum g l + l.length * c := by
  intro l; induction l with
  | nil => intro _; simp
  | cons x l ih =>
    intro h; simp only [lsum_cons, List.length_cons]; push_cast
    nlinarith [h x (by simp), ih fun e he => h e (by simp [he])]

theorem seized_total_le_budget (gs : List SzLeg) (C B : Int)
    (hok : ∀ g ∈ gs, SzLegOK g ∧ g.C = C ∧ g.B = B ∧ g.sa = false)
    (hV : lsum SzLeg.V gs ≤ C) (hB0 : 0 ≤ B) :
    2 * 10^18 * lsum SzLeg.SeizedVal gs ≤
      10^54 * (2 * 10^18 * B + gs.length * (B + 10^18)) + 10^18 * lsum SzLeg.Slack gs := by
  have h1 : 2 * lsum SzLeg.SeizedVal gs ≤ 2 * 10^54 * lsum SzLeg.L gs + lsum SzLeg.Slack gs := by
    rw [← sz_lsum_mul_left, ← sz_lsum_lin]
    exact lsum_le fun g hg => (hok g hg).1.seizedVal_le (hok g hg).2.2.2
  have h2 : 2 * 10^18 * lsum SzLeg.L gs ≤ 2 * B * lsum SzLeg.Sh gs + gs.length * 10^18 := by
    rw [← sz_lsum_mul_left]; refine sz_lsum_bound _ _ _ _ _ fun g hg => ?_
    have hb := (sz_huD_bounds (g.B * g.Sh) (10^18) (by norm_num)).1
    change 2 * g.L * 10^18 ≤ _ at hb; rw [(hok g hg).2.2.1] at hb; linarith
  have h3 : 2 * C * lsum SzLeg.Sh gs ≤ 2 * 10^18 * lsum SzLeg.V gs + gs.length * C := by
    rw [← sz_lsum_mul_left]; refine sz_lsum_bound _ _ _ _ _ fun g hg => ?_
    have hb := (sz_huD_bounds (g.V * 10^18) g.C (hok g hg).1.C0).1
    change 2 * g.Sh * g.C ≤ _ at hb; rw [(hok g hg).2.1] at hb; linarith
  rcases gs.eq_nil_or_concat with rfl | ⟨l, x, hx⟩
  · simp [lsum] at h1 ⊢; linarith
  have hC : 0 < C := by obtain ⟨h, hC, -⟩ := hok x (by simp [hx]); rw [← hC]; exact h.C0
  have hSh : 2 * lsum SzLeg.Sh gs ≤ 2 * 10^18 + gs.length := by
    by_contra c
    nlinarith [mul_lt_mul_of_pos_right (by omega : 2 * 10^18 + ↑gs.length < 2 * lsum SzLeg.Sh gs) hC]
  nlinarith

/-- Entry bounds for `calculate_seized_collateral` (under `_spec` hypotheses). -/
theorem calculate_seized_collateral_entries (env : Env) (acc : types.Account) (tc : math.fp.Wad)
    (rep : positions.liquidation.math.NormalizedRepaymentPlan) (ctx : context.Context)
    (htc : 0 < tc.val) (hr0 : 0 ≤ rep.repay_usd.val) (hb0 : 0 ≤ rep.bonus.val)
    (hb : rep.bonus.val ≤ 10^8) (hfit : szBudget rep.repay_usd.val rep.bonus.val < 2^127)
    (hlegs : ∀ e ∈ acc.supply_positions, Serves ctx e.1 ∧ SzLegOK (planLeg ctx tc.val rep e))
    (huns : lsum (fun e => (planLeg ctx tc.val rep e).Uns) acc.supply_positions < 2^127) :
    positions.liquidation.math.calculate_seized_collateral env acc tc rep ctx ⦃ r =>
      ∀ x ∈ r.1.1, ∃ e ∈ (acc.supply_positions : List _), x.hub_asset = e.1 ∧
        0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ e.2.scaled_amount.val ∧
        0 ≤ x.bonus_scaled.val ∧ x.bonus_scaled.val ≤ x.scaled_amount.val ∧
        0 < x.amount.val ∧
        x.amount.val ≤ huD (huD (e.2.scaled_amount.val * supplyIndexOf ctx e.1) (10^27))
          (10^(27 - decOf ctx e.1.asset)) ∧
        0 ≤ x.protocol_fee.val ∧ x.protocol_fee.val ≤ x.amount.val ⦄ := by
  refine WP.spec_mono (calculate_seized_collateral_spec env acc tc rep ctx htc hr0 hb0 hb hfit hlegs huns) ?_
  rintro r ⟨-, hout, -⟩ x hx
  obtain ⟨e, he, hem, hk, ha, hf, hs, hbs, -⟩ := SzOut.mem hout x hx
  have h := (hlegs e he).2
  obtain ⟨s0, s1⟩ := h.seized_le hem
  obtain ⟨b0, b1⟩ := h.bsc_le hem
  obtain ⟨a0, f0, f1⟩ := h.fee_le hem
  exact ⟨e, he, hk, by rwa [hs], by rwa [hs], by rwa [hbs], by rwa [hbs, hs],
    by rwa [ha], by rw [ha]; exact h.amt_le, by rwa [hf], by rwa [hf, ha]⟩

end ControllerAeneas.Proofs
