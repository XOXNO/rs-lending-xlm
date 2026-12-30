import ControllerAeneas.Proofs.Value
import ControllerAeneas.Proofs.Basic
import ControllerAeneas.Proofs.Wrappers
import SorobanLeanAeneas.ResultLemmas

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000

namespace ControllerAeneas.Proofs

theorem unscale_supply_floor_spec (env : Env) (x idx : math.fp.Ray) (dec : Std.U32)
    (hx : 0 ≤ x.val) (hi : 0 ≤ idx.val) (hd : dec.val < 27)
    (hfit : x.val * idx.val < 2^127 * 10^27) :
    rates.scaling.unscale_supply_floor env x idx dec ⦃ r =>
      ∃ m, IsFloor (x.val * idx.val) (10^27) m ∧ IsFloor m (10^(27 - dec.val)) r.val ⦄ := by
  unfold rates.scaling.unscale_supply_floor math.fp.Ray.mul_floor
  obtain ⟨q, hq⟩ := isFloor_exists (x.val * idx.val) (10^27) (by norm_num)
  have hq0 : 0 ≤ q := IsFloor.nonneg_of (by norm_num) hq (mul_nonneg hx hi)
  have hqM : q < 2^127 := by
    by_contra h
    linarith [((isFloor_pos (by norm_num)).mp hq).1,
      show 2^127 * 10^27 ≤ q * 10^27 from mul_le_mul_of_nonneg_right (by omega) (by norm_num)]
  step with mul_div_floor_spec env x idx constants.production.shared.RAY
    (by rw [RAY_val]; norm_num) ⟨q, by rw [RAY_val]; exact hq, hq0.trans' (by norm_num), hqM⟩ as ⟨m, hm⟩
  rw [RAY_val] at hm
  have hm0 : 0 ≤ m.val := IsFloor.nonneg_of (by norm_num) hm (mul_nonneg hx hi)
  unfold math.fp.Ray.to_asset_floor; rw [RAY_DECIMALS_eq]
  step with rescale_floor_down_spec env m 27#u32 dec (by simpa using hd) as ⟨r, hr, _⟩
  exact ⟨m.val, hm, by simpa using hr hm0⟩

def scaleEntry (env : Env) (num den : math.fp.Wad) (entry : types.SeizeEntry) :
    Result types.SeizeEntry := do
  massert (entry.feed.asset_decimals >= constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS)
  let scaled_amount ← math.fp.Ray.mul_wad_ratio_floor entry.scaled_amount env num den
  let shares_amount ← rates.scaling.unscale_supply_floor env scaled_amount
    entry.market_index.supply_index entry.feed.asset_decimals
  let i ← math.fp.Wad.apply_ratio_to_amount_floor num env den entry.amount
  let amount := core.cmp.impls.OrdI128.min i shares_amount
  let i1 ← math.fp.Wad.apply_ratio_to_amount_floor num env den entry.protocol_fee
  let i2 := core.cmp.impls.OrdI128.min i1 amount
  let i3 ← math.fp.Ray.mul_wad_ratio_floor entry.bonus_scaled env num den
  ok { entry with amount, protocol_fee := i2, scaled_amount, bonus_scaled := i3 }

theorem scale_loop_nil (env : Env) (num den : math.fp.Wad) (acc : List types.SeizeEntry) :
    positions.liquidation.math.scale_seizures_to_received_loop [] env num den acc = ok acc := by
  unfold positions.liquidation.math.scale_seizures_to_received_loop; rw [loop]
  simp [positions.liquidation.math.scale_seizures_to_received_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]

theorem scale_loop_cons (env : Env) (num den : math.fp.Wad) (e : types.SeizeEntry)
    (l acc : List types.SeizeEntry) :
    positions.liquidation.math.scale_seizures_to_received_loop (e :: l) env num den acc =
      (do let e' ← scaleEntry env num den e
          positions.liquidation.math.scale_seizures_to_received_loop l env num den (acc ++ [e'])) := by
  conv => lhs; unfold positions.liquidation.math.scale_seizures_to_received_loop; rw [loop]
  simp [positions.liquidation.math.scale_seizures_to_received_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, scaleEntry,
    controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back, lift, math.fp.Ray.raw,
    positions.liquidation.math.scale_seizures_to_received_loop]

structure SeizeEntryOk (e : types.SeizeEntry) : Prop where
  dec_lo : 3 ≤ e.feed.asset_decimals.val
  dec_hi : e.feed.asset_decimals.val ≤ 18
  scaled_nonneg : 0 ≤ e.scaled_amount.val
  index_nonneg : 0 ≤ e.market_index.supply_index.val
  value_fits : e.scaled_amount.val * e.market_index.supply_index.val < 2^127 * 10^27

def ScaledEntry (num den : Int) (e e' : types.SeizeEntry) : Prop :=
  e'.hub_asset = e.hub_asset ∧ e'.feed = e.feed ∧ e'.market_index = e.market_index ∧
  e'.liquidation_fees = e.liquidation_fees ∧
  IsFloor (e.scaled_amount.val * num) den e'.scaled_amount.val ∧
  IsFloor (e.bonus_scaled.val * num) den e'.bonus_scaled.val ∧
  (∃ a sh m, IsFloor (e.amount.val * num) den a ∧
    IsFloor (e'.scaled_amount.val * e.market_index.supply_index.val) (10^27) m ∧
    IsFloor m (10^(27 - e.feed.asset_decimals.val)) sh ∧ e'.amount.val = min a sh) ∧
  (∃ f, IsFloor (e.protocol_fee.val * num) den f ∧ e'.protocol_fee.val = min f e'.amount.val)

theorem scaleEntry_spec (env : Env) (num den : math.fp.Wad) (e : types.SeizeEntry)
    (hn : 0 ≤ num.val) (hnd : num.val < den.val) (he : SeizeEntryOk e) :
    scaleEntry env num den e ⦃ e' => ScaledEntry num.val den.val e e' ⦄ := by
  have hd0 : den.val ≠ 0 := by omega
  have bnd := SorobanLeanAeneas.ResultLemmas.i128_bounds
  unfold scaleEntry
  have hdec : e.feed.asset_decimals >= constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS := by
    simpa [ge_iff_le, UScalar.le_equiv, constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS] using he.dec_lo
  simp only [massert, hdec, ↓reduceIte, bind_ok, mul_wad_ratio_floor_eq, apply_ratio_to_amount_floor_eq]
  step with mul_div_floor_spec env e.scaled_amount num den hd0 (floor_ratio_fits _ _ _ hn hnd (bnd _)) as ⟨sa, hsa⟩
  have hsa0 : 0 ≤ sa.val := IsFloor.nonneg_of (by omega) hsa (mul_nonneg he.scaled_nonneg hn)
  have hsale : sa.val ≤ e.scaled_amount.val :=
    IsFloor.le_of (by omega) hsa (mul_le_mul_of_nonneg_left hnd.le he.scaled_nonneg)
  step with unscale_supply_floor_spec env sa e.market_index.supply_index e.feed.asset_decimals
    hsa0 he.index_nonneg (by have := he.dec_hi; omega)
    (lt_of_le_of_lt (mul_le_mul_of_nonneg_right hsale he.index_nonneg) he.value_fits) as ⟨sh, m, hm, hsh⟩
  step with mul_div_floor_spec env e.amount num den hd0 (floor_ratio_fits _ _ _ hn hnd (bnd _)) as ⟨a, ha⟩
  step with mul_div_floor_spec env e.protocol_fee num den hd0 (floor_ratio_fits _ _ _ hn hnd (bnd _)) as ⟨f, hf⟩
  step with mul_div_floor_spec env e.bonus_scaled num den hd0 (floor_ratio_fits _ _ _ hn hnd (bnd _)) as ⟨bs, hbs⟩
  refine ⟨rfl, rfl, rfl, rfl, hsa, hbs, ⟨a.val, sh.val, m, ha, hm, hsh, ?_⟩, ⟨f.val, hf, ?_⟩⟩ <;>
    simp only [core.cmp.impls.OrdI128.min_val]

theorem scale_loop_spec (env : Env) (num den : math.fp.Wad) (hn : 0 ≤ num.val) (hnd : num.val < den.val) :
    ∀ (l acc : List types.SeizeEntry), (∀ e ∈ l, SeizeEntryOk e) →
      positions.liquidation.math.scale_seizures_to_received_loop l env num den acc ⦃ out =>
        ∃ l', out = acc ++ l' ∧ List.Forall₂ (ScaledEntry num.val den.val) l l' ⦄ := by
  intro l; induction l with
  | nil => intro acc _; rw [scale_loop_nil]; exact (WP.spec_ok _).mpr ⟨[], by simp, .nil⟩
  | cons e l ih =>
    intro acc hok; rw [scale_loop_cons]
    step with scaleEntry_spec env num den e hn hnd (hok e (by simp)) as ⟨e', he'⟩
    refine WP.spec_mono (ih (acc ++ [e']) fun x hx => hok x (by simp [hx])) ?_
    rintro out ⟨l', hout, hl'⟩; exact ⟨e' :: l', by simp [hout], .cons he' hl'⟩

theorem scale_seizures_to_received_spec (env : Env) (seized : List types.SeizeEntry)
    (received planned : math.fp.Wad) (hr : 0 ≤ received.val)
    (hok : received.val < planned.val → ∀ e ∈ seized, SeizeEntryOk e) :
    positions.liquidation.math.scale_seizures_to_received env seized received planned ⦃ out =>
      ((planned.val ≤ 0 ∨ planned.val ≤ received.val) → out = seized) ∧
      ((0 < planned.val ∧ received.val < planned.val) →
        List.Forall₂ (ScaledEntry received.val planned.val) seized out) ⦄ := by
  unfold positions.liquidation.math.scale_seizures_to_received
  have hz : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  rw [wad_le]; simp only [bind_ok, hz]
  by_cases h0 : planned.val ≤ 0
  · simp [h0, controller_soroban_sdk_aeneas_shim.Vec.Insts.CoreCloneClone.clone, SorobanLeanAeneas.SdkModels.Vec.clone]
  · simp only [decide_eq_false h0, Bool.false_eq_true, ↓reduceIte, wad_ge, bind_ok]
    by_cases h1 : planned.val ≤ received.val
    · simp [h1, controller_soroban_sdk_aeneas_shim.Vec.Insts.CoreCloneClone.clone, SorobanLeanAeneas.SdkModels.Vec.clone]
    · simp only [decide_eq_false h1, Bool.false_eq_true, ↓reduceIte, bind_ok,
        controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new, controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter]
      refine WP.spec_mono (scale_loop_spec env received planned hr (by omega) seized [] (hok (by omega))) ?_
      rintro out ⟨l', hout, hl'⟩; exact ⟨fun _ => by omega, fun _ => by simpa [hout] using hl'⟩

theorem ScaledEntry.proportional {num den : Int} {e e' : types.SeizeEntry}
    (h : ScaledEntry num den e e') (hn : 0 ≤ num) (hnd : num < den)
    (hs : 0 ≤ e.scaled_amount.val) (ha : 0 ≤ e.amount.val) :
    e'.scaled_amount.val * den ≤ e.scaled_amount.val * num ∧
    e'.amount.val * den ≤ e.amount.val * num ∧ e'.protocol_fee.val ≤ e'.amount.val ∧
    e'.scaled_amount.val ≤ e.scaled_amount.val ∧ e'.amount.val ≤ e.amount.val ∧
    (e.bonus_scaled.val ≤ e.scaled_amount.val → e'.bonus_scaled.val ≤ e'.scaled_amount.val) := by
  obtain ⟨-, -, -, -, hsc, hbs, ⟨a, _, _, ha', -, -, hamt⟩, ⟨f, -, hfee⟩⟩ := h
  have hd : 0 < den := by omega
  rw [isFloor_pos hd] at hsc ha' hbs
  have h1 : e'.amount.val * den ≤ e.amount.val * num :=
    le_trans (mul_le_mul_of_nonneg_right (by rw [hamt]; exact min_le_left _ _) hd.le) ha'.1
  have hsd := mul_le_mul_of_nonneg_left hnd.le hs
  have had := mul_le_mul_of_nonneg_left hnd.le ha
  refine ⟨hsc.1, h1, by rw [hfee]; exact min_le_right _ _, ?_, ?_, fun hbs_le => ?_⟩
  · by_contra hc; nlinarith [hsc.1, mul_le_mul_of_nonneg_right (by omega : e.scaled_amount.val + 1 ≤ e'.scaled_amount.val) hd.le]
  · by_contra hc; nlinarith [mul_le_mul_of_nonneg_right (by omega : e.amount.val + 1 ≤ e'.amount.val) hd.le]
  · by_contra hc
    nlinarith [hbs.1, hsc.2, mul_le_mul_of_nonneg_right hbs_le hn,
      mul_le_mul_of_nonneg_right (by omega : e'.scaled_amount.val + 1 ≤ e'.bonus_scaled.val) hd.le]

end ControllerAeneas.Proofs
