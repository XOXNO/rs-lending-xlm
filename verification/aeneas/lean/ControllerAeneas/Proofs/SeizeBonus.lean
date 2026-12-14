import ControllerAeneas.Proofs.SeizeBudget
import ControllerAeneas.Proofs.Curve
import SorobanLeanAeneas.ResultLemmas

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 2000000

namespace ControllerAeneas.Proofs

noncomputable def bonW (ctx : context.Context) (e : types.HubAssetKey × types.AccountPosition) : Int :=
  collHU ctx e * e.2.liquidation_bonus.val

noncomputable def rBonW (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  rHU ctx e * e.2.liquidation_bonus.val

private theorem huv_nonneg_of_vd {s i p : Int} (h : VD s i p) : 0 ≤ huv s i p := by
  obtain ⟨hs, hi, hp, -, -⟩ := h; unfold huv
  exact sz_huD_nonneg _ _ (by norm_num) (mul_nonneg (sz_huD_nonneg _ _ (by norm_num)
    (sz_huD_nonneg _ _ (by norm_num) (mul_nonneg hs hi))) hp)

theorem bonus_to_i128_spec (env : Env) (v : controller_soroban_sdk_aeneas_shim.I256)
    (hlo : -2^127 ≤ (v : Int)) (hhi : (v : Int) < 2^127) :
    math.fp_core.to_i128 env v ⦃ r => r.val = (v : Int) ⦄ := by
  unfold math.fp_core.to_i128; step as ⟨o, ho⟩
  obtain ⟨z, hz, hzv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds hlo hhi
  rw [hz] at ho; subst ho; simpa [core.option.Option.unwrap_or_else] using hzv

theorem mul_add_div_rem_nonnegative_spec (env : Env) (x y carry d : Std.I128)
    (hx : 0 ≤ x.val) (hy : 0 ≤ y.val) (hc : 0 ≤ carry.val) (hd : 0 < d.val)
    (hqfit : (x.val * y.val + carry.val) / d.val < 2^127) :
    math.fp_core.mul_add_div_rem_nonnegative env x y carry d ⦃ qr =>
      qr.1.val = (x.val * y.val + carry.val) / d.val ∧
      qr.2.val = (x.val * y.val + carry.val) % d.val ⦄ := by
  let n := x.val * y.val + carry.val
  have hn : 0 ≤ n := by dsimp [n]; positivity
  have hq0 : 0 ≤ n / d.val := Int.ediv_nonneg hn hd.le
  have hr0 : 0 ≤ n % d.val := Int.emod_nonneg _ (by omega)
  have hrd : n % d.val < d.val := Int.emod_lt_of_pos _ hd
  have hxb := SorobanLeanAeneas.ResultLemmas.i128_bounds x
  have hyb := SorobanLeanAeneas.ResultLemmas.i128_bounds y
  have hcb := SorobanLeanAeneas.ResultLemmas.i128_bounds carry
  have hdb := SorobanLeanAeneas.ResultLemmas.i128_bounds d
  have hprod_le : x.val * y.val ≤ 2^254 := by
    nlinarith [mul_nonneg (show 0 ≤ 2^127 - x.val by omega) hy,
      mul_nonneg (show 0 ≤ 2^127 - y.val by omega) (show (0 : Int) ≤ 2^127 by norm_num)]
  have inR256 : ∀ z : Int, 0 ≤ z → z ≤ 2^254 + 2^127 → controller_soroban_sdk_aeneas_shim.I256.InRange z := fun z h1 h2 => by
    simp only [controller_soroban_sdk_aeneas_shim.I256.InRange, show controller_soroban_sdk_aeneas_shim.I256.MIN = -2^255 from rfl,
      show controller_soroban_sdk_aeneas_shim.I256.MAX = 2^255 - 1 from rfl]; omega
  have wide : (do
      let i ← controller_soroban_sdk_aeneas_shim.I256.from_i128 env x
      let i1 ← controller_soroban_sdk_aeneas_shim.I256.from_i128 env y
      let i2 ← controller_soroban_sdk_aeneas_shim.I256.mul i i1
      let i3 ← controller_soroban_sdk_aeneas_shim.I256.from_i128 env carry
      let numerator ← controller_soroban_sdk_aeneas_shim.I256.add i2 i3
      let divisor ← controller_soroban_sdk_aeneas_shim.I256.from_i128 env d
      let i4 ← controller_soroban_sdk_aeneas_shim.I256.div numerator divisor
      let i5 ← math.fp_core.to_i128 env i4
      let i6 ← controller_soroban_sdk_aeneas_shim.I256.rem_euclid numerator divisor
      let i7 ← math.fp_core.to_i128 env i6
      ok (i5, i7)) ⦃ qr => qr.1.val = n / d.val ∧ qr.2.val = n % d.val ⦄ := by
    step as ⟨ix, hix⟩; step as ⟨iy, hiy⟩
    step as ⟨ip, hip⟩
    · rw [hix, hiy]; exact inR256 _ (mul_nonneg hx hy) (by omega)
    step as ⟨ic, hic⟩; step as ⟨inum, hinum⟩
    · rw [hip, hix, hiy, hic]; exact inR256 n hn (by dsimp [n]; omega)
    step as ⟨id, hid⟩
    have hnum : (inum : Int) = n := by rw [hinum, hip, hic, hix, hiy]
    have htdiv : Int.tdiv n d.val = n / d.val := Int.tdiv_eq_ediv_of_nonneg hn
    have hqfit' : n / d.val < 2^127 := hqfit
    step with controller_soroban_sdk_aeneas_shim.I256.div_spec inum id (by rw [hid]; exact ne_of_gt hd)
      (by simp only [controller_soroban_sdk_aeneas_shim.I256.InRange, hnum, hid, htdiv,
            show controller_soroban_sdk_aeneas_shim.I256.MIN = -2^255 from rfl,
            show controller_soroban_sdk_aeneas_shim.I256.MAX = 2^255 - 1 from rfl]; omega) as ⟨iq, hiq⟩
    rw [hnum, hid, htdiv] at hiq
    step with bonus_to_i128_spec env iq (by rw [hiq]; exact le_trans (by norm_num) hq0)
      (by rw [hiq]; exact hqfit') as ⟨q, hq⟩
    step as ⟨ir, hir⟩; rw [hnum, hid] at hir
    step with bonus_to_i128_spec env ir (by rw [hir]; exact le_trans (by norm_num) hr0)
      (by rw [hir]; exact lt_trans hrd hdb.2) as ⟨r, hr⟩
    exact ⟨by rw [hq, hiq], by rw [hr, hir]; rfl⟩
  unfold math.fp_core.mul_add_div_rem_nonnegative math.fp_core.require_nonzero_divisor
  simp only [massert, show ¬ (d = 0#i128) from fun h => by have := congrArg IScalar.val h; simp at this; omega,
    show ¬ (x < 0#i128) by simp [IScalar.lt_equiv]; omega,
    show ¬ (y < 0#i128) by simp [IScalar.lt_equiv]; omega,
    show ¬ (carry < 0#i128) by simp [IScalar.lt_equiv]; omega,
    show ¬ (d < 0#i128) by simp [IScalar.lt_equiv]; omega, not_false_eq_true, ↓reduceIte, bind_ok, lift]
  have hm := I128.checked_mul_bv_spec x y
  rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl]
  cases hmo : core.num.checked_mul_IScalar x y with
  | none => simpa [core.option.Option.and_then] using wide
  | some p =>
    rw [hmo] at hm
    simp only [core.option.Option.and_then,
      math.fp_core.mul_add_div_rem_nonnegative.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once,
      bind_ok]
    have ha := I128.checked_add_bv_spec p carry
    rw [show I128.checked_add p carry = core.num.checked_add_IScalar p carry from rfl]
    cases hao : core.num.checked_add_IScalar p carry with
    | none => exact wide
    | some numerator =>
      rw [hao] at ha; dsimp only
      step as ⟨q, hq⟩; step as ⟨r, hr⟩
      rw [ha.2.2.1, hm.2.2.1] at hq hr
      exact ⟨by rwa [Int.tdiv_eq_ediv_of_nonneg hn] at hq, by rwa [Int.tmod_eq_emod_of_nonneg hn] at hr⟩

theorem bonus_loop_nil (env : Env) (ctx : context.Context) (c : math.fp.Wad)
    (a : math.fp.Bps) (r : math.fp.Wad) :
    positions.liquidation.math.get_account_bonus_params_loop [] env ctx c a r = ok (ctx, a, r) := by
  unfold positions.liquidation.math.get_account_bonus_params_loop; rw [loop]
  simp [positions.liquidation.math.get_account_bonus_params_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]

theorem bonus_loop_spec (env : Env) (ctx : context.Context) (c : math.fp.Wad) (hcpos : 0 < c.val) :
    ∀ (L : List (types.HubAssetKey × types.AccountPosition)) (a : math.fp.Bps) (r : math.fp.Wad),
      (∀ e ∈ L, Serves ctx e.1 ∧ VD e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset)
        ∧ 0 ≤ e.2.liquidation_bonus.val) →
      0 ≤ a.val → 0 ≤ r.val → r.val < c.val →
      a.val * c.val + r.val + lsum (bonW ctx) L < 2^127 * c.val →
      positions.liquidation.math.get_account_bonus_params_loop L env ctx c a r ⦃ out =>
        out.1 = ctx ∧ 0 ≤ out.2.1.val ∧ 0 ≤ out.2.2.val ∧ out.2.2.val < c.val ∧
        out.2.1.val * c.val + out.2.2.val = a.val * c.val + r.val + lsum (bonW ctx) L ⦄ := by
  intro L; induction L with
  | nil => intro a r _ ha hr hrc _; rw [bonus_loop_nil]; simp [ha, hr, hrc]
  | cons e L ih =>
    intro a r hok ha hr hrc hfit; obtain ⟨k, pos⟩ := e
    obtain ⟨hserve, hvd, hlb⟩ := hok (k, pos) (by simp)
    have hrest := fun x (hx : x ∈ L) => hok x (by simp [hx])
    obtain ⟨feed, hfeed, hfp⟩ := cached_price_served ctx k.asset hserve.1
    obtain ⟨mi, hmi, hms, -⟩ := cached_index_served ctx k hserve.2
    have hvd' : VD pos.scaled_amount.val mi.supply_index.val feed.price.val := by rwa [hms, hfp]
    have hch : collHU ctx (k, pos) = huv pos.scaled_amount.val mi.supply_index.val feed.price.val := by
      simp [collHU, hms, hfp]
    have hv0 : 0 ≤ collHU ctx (k, pos) := huv_nonneg_of_vd hvd
    have hsum0 : 0 ≤ lsum (bonW ctx) L := List.sum_nonneg fun x hx => by
      obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx
      exact mul_nonneg (huv_nonneg_of_vd (hrest y hy).2.1) (hrest y hy).2.2
    rw [lsum_cons] at hfit
    unfold positions.liquidation.math.get_account_bonus_params_loop; rw [loop]; dsimp only
    rw [positions.liquidation.math.get_account_bonus_params_loop.body]
    simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok]
    simp [hfeed, hmi]
    step with pv_val env pos.scaled_amount mi.supply_index feed.price hvd' as ⟨v, hv⟩
    have hprod' : pos.liquidation_bonus.val * v.val = bonW ctx (k, pos) := by rw [mul_comm, hv, ← hch]; rfl
    have hb0 : 0 ≤ bonW ctx (k, pos) := mul_nonneg hv0 hlb
    have hn : 0 ≤ pos.liquidation_bonus.val * v.val + r.val := by rw [hprod']; omega
    have hnlt : pos.liquidation_bonus.val * v.val + r.val < 2^127 * c.val := by
      rw [hprod']; nlinarith [mul_nonneg ha hcpos.le]
    have hqfit : (pos.liquidation_bonus.val * v.val + r.val) / c.val < 2^127 := by
      by_contra h
      nlinarith [Int.ediv_mul_le (pos.liquidation_bonus.val * v.val + r.val) (b := c.val) (by omega),
        mul_le_mul_of_nonneg_right (not_lt.mp h) hcpos.le]
    unfold math.fp.Bps.add_weighted_term
    step with mul_add_div_rem_nonnegative_spec env pos.liquidation_bonus v r c
      hlb (by rwa [hv, ← hch]) hr hcpos hqfit as ⟨qr, hq, hr1⟩
    obtain ⟨q, r1⟩ := qr
    have hq0 : 0 ≤ q.val := by rw [hq]; exact Int.ediv_nonneg hn hcpos.le
    have hr10 : 0 ≤ r1.val := by rw [hr1]; exact Int.emod_nonneg _ (by omega)
    have hr1c : r1.val < c.val := by rw [hr1]; exact Int.emod_lt_of_pos _ hcpos
    have hdecomp : q.val * c.val + r1.val = pos.liquidation_bonus.val * v.val + r.val := by
      rw [hq, hr1]; nlinarith [Int.mul_ediv_add_emod (pos.liquidation_bonus.val * v.val + r.val) c.val]
    have haddfit : a.val + q.val < 2^127 := (Int.mul_lt_mul_right hcpos).mp (by nlinarith)
    unfold math.fp.Bps.checked_add
    step with checked_add_raw_spec env a q (by constructor <;> nlinarith) as ⟨a1, ha1⟩
    have hrec := ih a1 r1 hrest (by omega) hr10 hr1c (by rw [ha1]; nlinarith)
    unfold positions.liquidation.math.get_account_bonus_params_loop at hrec
    refine WP.spec_mono hrec ?_
    rintro ⟨ctx', a', r'⟩ ⟨hctx, ha'0, hr'0, hr'c, hexact⟩
    exact ⟨hctx, ha'0, hr'0, hr'c, by rw [hexact, ha1]; nlinarith⟩

theorem bonW_typed (ctx : context.Context) :
    ∀ {m : List (types.HubAssetKey × types.AccountPositionRaw)}
      {l : List (types.HubAssetKey × types.AccountPosition)},
      List.Forall₂ TypedOf m l → lsum (bonW ctx) l = lsum (rBonW ctx) m :=
  forall2_lsum (by
    rintro ⟨k, r⟩ ⟨k', p⟩ ⟨h1, h2, -, h4, -, -⟩; simp only at h1 h2 h4; subst h1
    simp [bonW, rBonW, collHU, rHU, h2, h4])

theorem round_weighted_remainder_spec (env : Env) (a : math.fp.Bps)
    (r d : math.fp.Wad) (ha : 0 ≤ a.val) (hr : 0 ≤ r.val)
    (hrd : r.val < d.val) (hd : 0 < d.val) (hfit : a.val + 1 < 2^127) :
    math.fp.Bps.round_weighted_remainder a env r d ⦃ out =>
      IsHalfUp (a.val * d.val + r.val) d.val out.val ⦄ := by
  unfold math.fp.Bps.round_weighted_remainder
  simp only [massert, show ¬ (r < 0#i128) by simp [IScalar.lt_equiv]; omega,
    show ¬ (d <= 0#i128) by simp [IScalar.le_equiv]; omega,
    show ¬ (r >= d) by simp [IScalar.le_equiv]; omega, not_false_eq_true, ↓reduceIte, bind_ok]
  step as ⟨half, hhalf⟩; step as ⟨odd, hodd⟩; step as ⟨ceiling, hceiling⟩
  have hsum := Int.mul_tdiv_add_tmod d.val 2
  have hodd0 : 0 ≤ Int.tmod d.val 2 := by
    rw [Int.tmod_eq_emod_of_nonneg hd.le]; exact Int.emod_nonneg _ (by norm_num)
  have hodd2 : Int.tmod d.val 2 < 2 := by
    rw [Int.tmod_eq_emod_of_nonneg hd.le]; exact Int.emod_lt_of_pos _ (by norm_num)
  rw [hhalf, hodd] at hceiling
  by_cases hround : ceiling.val ≤ r.val
  · rw [ite_eq_left (by simpa using hround)]; unfold math.fp.Bps.checked_add
    step with checked_add_raw_spec env a 1#i128
      (by simp only [show (1#i128 : Std.I128).val = 1 by norm_num]; omega) as ⟨out, hout⟩
    rw [hout]; unfold IsHalfUp; constructor <;> nlinarith
  · rw [ite_eq_right (by simpa using hround)]; refine (WP.spec_ok _).mpr ?_
    unfold IsHalfUp; constructor <;> nlinarith

theorem get_account_bonus_params_spec (env : Env) (ctx : context.Context)
    (supply : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.AccountPositionRaw)
    (tc p : math.fp.Wad) (htc : 0 ≤ tc.val)
    (hs : ∀ e ∈ supply, Serves ctx e.1 ∧ VD e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset))
    (hfit : 0 < tc.val → lsum (rBonW ctx) supply < (2^127 - 1) * tc.val) :
    positions.liquidation.math.get_account_bonus_params env ctx supply tc p ⦃ r =>
      r.2 = ctx ∧
      positions.liquidation.curve.max_bonus_for_threshold env p = ok r.1.max ∧
      (tc.val = 0 → r.1.base.val = 0) ∧
      (0 < tc.val → r.1.base.val = min (huD (lsum (rBonW ctx) supply) tc.val) r.1.max.val) ⦄ := by
  unfold positions.liquidation.math.get_account_bonus_params
  obtain ⟨mx, hmx, -⟩ := spec_imp_eq_ok (max_bonus_for_threshold_spec env p)
  rw [hmx, bind_ok]; simp only [math.fp.Wad.Insts.CoreCmpPartialEqWad.eq, bind_ok]
  by_cases h0 : tc = math.fp.Wad.ZERO
  · simp [h0, sz_wad_zero_val, math.fp.Bps.from, core.convert.IntoFrom.into,
      core.convert.num.FromI128I32.from]; rfl
  · have hpos : 0 < tc.val := lt_of_le_of_ne htc fun h =>
      h0 (IScalar.eq_of_val_eq (by rw [← h, sz_wad_zero_val]))
    simp only [h0, decide_false, Bool.false_eq_true, ↓reduceIte]
    step with iter_typed_positions_spec supply as ⟨L, hL⟩
    have he := bonW_typed ctx hL
    have hLok : ∀ x ∈ L, Serves ctx x.1 ∧ VD x.2.scaled_amount.val (supplyIndexOf ctx x.1)
        (priceOf ctx x.1.asset) ∧ 0 ≤ x.2.liquidation_bonus.val := fun x hx => by
      obtain ⟨b, hb, h1, h2, -, h4, -, -⟩ := sz_forall2_mem_right hL hx
      exact ⟨by rw [h1]; exact (hs b hb).1, by rw [h1, h2]; exact (hs b hb).2, by rw [h4]; positivity⟩
    have hf := hfit hpos; rw [← he] at hf
    step with bonus_loop_spec env ctx tc hpos L math.fp.Bps.ZERO math.fp.Wad.ZERO hLok
      (by unfold math.fp.Bps.ZERO; norm_num) (by unfold math.fp.Wad.ZERO; norm_num)
      (by unfold math.fp.Wad.ZERO; simpa using hpos)
      (by unfold math.fp.Bps.ZERO math.fp.Wad.ZERO; simp; nlinarith)
      as ⟨c, w, rem, hc, hw0, hr0, hrc, hexact⟩
    have hexact' : w.val * tc.val + rem.val = lsum (bonW ctx) L := by
      simpa [math.fp.Bps.ZERO, math.fp.Wad.ZERO] using hexact
    have hwfit : w.val + 1 < 2^127 := (Int.mul_lt_mul_right hpos).mp (by nlinarith)
    step with round_weighted_remainder_spec env w rem tc hw0 hr0 hrc hpos hwfit as ⟨rounded, hrounded⟩
    have hroundedval : rounded.val = huD (lsum (rBonW ctx) supply) tc.val :=
      IsHalfUp.unique hpos (by rwa [hexact', he] at hrounded) (sz_isHalfUp_huD _ _ hpos)
    simp only [bps_min, bind_ok, WP.spec_ok]
    refine ⟨hc, trivial, fun _ => by omega, fun _ => ?_⟩
    rw [← hroundedval]; by_cases h : mx.val < rounded.val <;> simp [h, min_def]

theorem weighted_bonus_between (ctx : context.Context)
    (supply : List (types.HubAssetKey × types.AccountPositionRaw)) (lo hi : Int)
    (hb : ∀ e ∈ supply, lo ≤ e.2.liquidation_bonus.val ∧ (e.2.liquidation_bonus.val : Int) ≤ hi)
    (hv : ∀ e ∈ supply, 0 ≤ rHU ctx e) (hC : 0 < lsum (rHU ctx) supply) :
    lo ≤ huD (lsum (rBonW ctx) supply) (lsum (rHU ctx) supply) ∧
    huD (lsum (rBonW ctx) supply) (lsum (rHU ctx) supply) ≤ hi := by
  have h1 : lo * lsum (rHU ctx) supply ≤ lsum (rBonW ctx) supply := by
    rw [← sz_lsum_mul_left]; exact lsum_le fun e he => by unfold rBonW; nlinarith [hb e he, hv e he]
  have h2 : lsum (rBonW ctx) supply ≤ hi * lsum (rHU ctx) supply := by
    rw [← sz_lsum_mul_left]; exact lsum_le fun e he => by unfold rBonW; nlinarith [hb e he, hv e he]
  refine ⟨?_, sz_huD_le_of _ _ _ hC (by linarith)⟩
  by_contra c
  nlinarith [sz_huD_bounds (lsum (rBonW ctx) supply) (lsum (rHU ctx) supply) hC,
    mul_le_mul_of_nonneg_right (by omega : huD (lsum (rBonW ctx) supply) (lsum (rHU ctx) supply) + 1 ≤ lo) hC.le]

theorem calculate_seizure_proportions_spec (env : Env) (acc : types.Account)
    (tc wc : math.fp.Wad) (ctx : context.Context) (htc : 0 ≤ tc.val) (hwc : 0 ≤ wc.val)
    (hwcC : wc.val ≤ tc.val)
    (hs : ∀ e ∈ acc.supply_positions, Serves ctx e.1 ∧
      VD e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset))
    (hfit : 0 < tc.val → lsum (rBonW ctx) acc.supply_positions < (2^127 - 1) * tc.val) :
    positions.liquidation.math.calculate_seizure_proportions env acc tc wc ctx ⦃ r =>
      r.2 = ctx ∧
      r.1.1.val = (if 0 < tc.val then huD (wc.val * 10^18) tc.val else 0) ∧
      0 ≤ r.1.1.val ∧ r.1.1.val ≤ 10^18 ∧
      positions.liquidation.curve.max_bonus_for_threshold env r.1.1 = ok r.1.2.max ∧
      (tc.val = 0 → r.1.2.base.val = 0) ∧
      (0 < tc.val → r.1.2.base.val =
        min (huD (lsum (rBonW ctx) acc.supply_positions) tc.val) r.1.2.max.val) ∧
      0 ≤ r.1.2.base.val ∧ r.1.2.base.val ≤ r.1.2.max.val ∧
      r.1.2.max.val ≤ 10^4 * (10^4 - 1) ∧
      (10^4 + r.1.2.max.val) * r.1.1.val ≤ 10^4 * 10^18 ⦄ := by
  unfold positions.liquidation.math.calculate_seizure_proportions
  simp only [wad_gt, sz_wad_zero_val, bind_ok]
  obtain ⟨p, hpe, hpv, hp0, hp1⟩ : ∃ p : math.fp.Wad,
      (if decide (0 < tc.val) = true then math.fp.Wad.div wc env tc else ok math.fp.Wad.ZERO) = ok p ∧
      p.val = (if 0 < tc.val then huD (wc.val * 10^18) tc.val else 0) ∧ 0 ≤ p.val ∧ p.val ≤ 10^18 := by
    by_cases hc : 0 < tc.val
    · have hle : huD (wc.val * 10^18) tc.val ≤ 10^18 := sz_huD_le_of _ _ _ hc (by nlinarith)
      have hge : 0 ≤ huD (wc.val * 10^18) tc.val := sz_huD_nonneg _ _ hc (by positivity)
      obtain ⟨p, hp, hpv⟩ := spec_imp_eq_ok (sz_wad_div_val env wc tc hwc hc (by omega))
      exact ⟨p, by simp [hc, hp], by simp [hc, hpv], by omega, by omega⟩
    · exact ⟨math.fp.Wad.ZERO, by simp [hc], by simp [hc, sz_wad_zero_val],
        by rw [sz_wad_zero_val], by rw [sz_wad_zero_val]; norm_num⟩
  rw [hpe, bind_ok]
  step with get_account_bonus_params_spec env ctx acc.supply_positions tc p htc hs hfit as
    ⟨bb, c, hc, hmax, hz, hb⟩
  have hmb : 0 ≤ bb.max.val ∧ bb.max.val ≤ 10^4 * (10^4 - 1) ∧
      (10^4 + bb.max.val) * p.val ≤ 10^4 * 10^18 := by
    by_cases hp : 0 < p.val
    · have := max_bonus_for_threshold_bound env p hp hp1; rwa [hmax, WP.spec_ok] at this
    · have := max_bonus_for_threshold_spec env p; rw [hmax, WP.spec_ok] at this
      rw [this.1 (by omega), show p.val = 0 by omega]; norm_num
  have hbase : 0 ≤ bb.base.val ∧ bb.base.val ≤ bb.max.val := by
    by_cases h : tc.val = 0
    · rw [hz h]; exact ⟨le_refl _, hmb.1⟩
    · rw [hb (by omega)]; refine ⟨le_min (sz_huD_nonneg _ _ (by omega) ?_) hmb.1, min_le_right _ _⟩
      exact List.sum_nonneg fun x hx => by
        obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx
        exact mul_nonneg (huv_nonneg_of_vd (hs y hy).2) (by positivity)
  exact ⟨hc, hpv, hp0, hp1, hmax, hz, hb, hbase.1, hbase.2, hmb.2.1, hmb.2.2⟩

end ControllerAeneas.Proofs
