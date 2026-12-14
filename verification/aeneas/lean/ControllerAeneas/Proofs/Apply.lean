import ControllerAeneas.Proofs.Repayment
import ControllerAeneas.Proofs.Shares
import ControllerAeneas.Proofs.Curve
import ControllerAeneas.Proofs.Seizure
import SorobanLeanAeneas.ResultLemmas

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 2000000

namespace ControllerAeneas.Proofs

theorem credited_shares_spec (env : Env) (e : types.SeizeEntry)
    (hb0 : 0 ≤ e.bonus_scaled.val) (hbS : e.bonus_scaled.val ≤ e.scaled_amount.val)
    (hf : (e.liquidation_fees.val : Int) < 10^4) :
    positions.liquidation.apply.credited_shares env e ⦃ c =>
      ∃ fee, IsCeil (e.bonus_scaled.val * e.liquidation_fees.val) (10^4) fee ∧
        c.val = e.scaled_amount.val - fee ∧ 0 ≤ c.val ∧ c.val ≤ e.scaled_amount.val ⦄ := by
  unfold positions.liquidation.apply.credited_shares; simp only [ray_from_same, bind_ok]
  step with split_seized_shares_spec env e.scaled_amount e.bonus_scaled e.liquidation_fees hb0 hbS hf
    as ⟨r1, r2, h1, _, _, _, h5, h6⟩
  exact ⟨r1.val, h1, by omega, h5, h6⟩

theorem check_bad_debt_after_liquidation_eq (env : Env) (ctx : context.Context) (id : Std.U64)
    (acc : types.Account) (totals : risk.totals.AccountRiskTotals) :
    positions.liquidation.apply.check_bad_debt_after_liquidation env ctx id acc totals =
      if (acc.borrow_positions : List _) = [] then
        (do account_store.cleanup_account_if_empty env acc id; ok ctx)
      else if totals.total_collateral.val < totals.total_debt.val ∧
          totals.total_collateral.val ≤ 5 * 10^18 then
        positions.liquidation.bad_debt.execute_bad_debt_cleanup env ctx id acc totals
      else ok ctx := by
  unfold positions.liquidation.apply.check_bad_debt_after_liquidation
  simp only [controller_soroban_sdk_aeneas_shim.Map.is_empty, SorobanLeanAeneas.SdkModels.Map.is_empty, bind_ok, List.isEmpty_iff]
  by_cases he : (acc.borrow_positions : List _) = []
  · simp [he]
  · obtain ⟨b, hb, hs⟩ := SorobanLeanAeneas.ResultLemmas.spec_imp_eq_ok
      (is_socializable_bad_debt_spec totals.total_debt totals.total_collateral)
    simp only [he, ↓reduceIte, hb, bind_ok]
    by_cases hc : totals.total_collateral.val < totals.total_debt.val ∧
        totals.total_collateral.val ≤ 5 * 10^18
    · rw [ite_eq_left hc, ite_eq_left (hs.mpr hc)]
    · cases b with
      | false => rw [ite_eq_right hc]; rfl
      | true => exact absurd (hs.mp rfl) hc

noncomputable def rcvOf (liq : controller_soroban_sdk_aeneas_shim.Address) (e : types.RepayEntry) : Std.I128 :=
  transferReceived e.hub_asset.asset liq poolAddress e.amount

def recvLeg (usd amount rcv : Int) : Int := if amount ≤ rcv then usd else usd * rcv / amount

noncomputable def legRecv (liq : controller_soroban_sdk_aeneas_shim.Address) (e : types.RepayEntry) : Int :=
  recvLeg e.usd_wad.val e.amount.val (rcvOf liq e).val

def ApplyLegOK (acc : types.Account) (liq : controller_soroban_sdk_aeneas_shim.Address) (e : types.RepayEntry) : Prop :=
  spokeFlagsAllow acc.spoke_id e.hub_asset .AllowOnExit = true ∧ 0 < e.amount.val ∧
  0 ≤ e.usd_wad.val ∧ 0 ≤ (rcvOf liq e).val ∧
  ∃ d, mapLookup acc.borrow_positions e.hub_asset = some d

theorem recvLeg_bounds (usd amount rcv : Int) (hu : 0 ≤ usd) (ha : 0 < amount) (hr : 0 ≤ rcv) :
    0 ≤ recvLeg usd amount rcv ∧ recvLeg usd amount rcv ≤ usd ∧
    (rcv < amount → recvLeg usd amount rcv * amount ≤ usd * rcv) := by
  unfold recvLeg; split
  · exact ⟨hu, le_refl _, fun _ => by omega⟩
  · refine ⟨Int.ediv_nonneg (mul_nonneg hu hr) ha.le, Int.ediv_le_of_le_mul ha ?_,
      fun _ => Int.ediv_mul_le _ (by omega)⟩
    nlinarith [mul_le_mul_of_nonneg_left (by omega : rcv ≤ amount) hu]

def ActionOf (liq : controller_soroban_sdk_aeneas_shim.Address) (e : types.RepayEntry) (a : types.PoolAction) : Prop :=
  a.hub_asset = e.hub_asset ∧ a.amount = rcvOf liq e

theorem apply_repay_loop_nil (env : Env) (liq : controller_soroban_sdk_aeneas_shim.Address) (acc : types.Account)
    (ctx : context.Context) (pool : controller_soroban_sdk_aeneas_shim.Address) (acts : List types.PoolAction)
    (u : math.fp.Wad) :
    positions.liquidation.apply.apply_liquidation_repayments_loop [] env liq acc none ctx pool acts u =
      ok (acc, ctx, acts, u) := by
  unfold positions.liquidation.apply.apply_liquidation_repayments_loop; rw [loop]
  simp [positions.liquidation.apply.apply_liquidation_repayments_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]

theorem apply_repay_loop_spec (env : Env) (liq : controller_soroban_sdk_aeneas_shim.Address) (acc : types.Account)
    (ctx : context.Context) :
    ∀ (L : List types.RepayEntry) (acts : List types.PoolAction) (u : math.fp.Wad),
      (∀ e ∈ L, ApplyLegOK acc liq e) → 0 ≤ u.val →
      u.val + lsum (fun e : types.RepayEntry => e.usd_wad.val) L < 2^127 →
      positions.liquidation.apply.apply_liquidation_repayments_loop L env liq acc none ctx poolAddress acts u
        ⦃ r => r.1 = acc ∧ r.2.1 = ctx ∧ r.2.2.2.val = u.val + lsum (legRecv liq) L ∧
          ∃ xs, r.2.2.1 = acts ++ xs ∧ List.Forall₂ (ActionOf liq) L xs ⦄ := by
  intro L; induction L with
  | nil => intro acts u _ _ _; rw [apply_repay_loop_nil]; simp
  | cons e L ih =>
    intro acts u hok hu hfit
    obtain ⟨hflag, ha, hus, hrcv, ⟨d, hd⟩⟩ := hok e (by simp)
    have hrest : ∀ x ∈ L, ApplyLegOK acc liq x := fun x hx => hok x (by simp [hx])
    have hsum0 : 0 ≤ lsum (fun e : types.RepayEntry => e.usd_wad.val) L :=
      List.sum_nonneg (by intro x hx; obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact (hrest y hy).2.2.1)
    rw [lsum_cons] at hfit
    obtain ⟨lb0, lbu, _⟩ := recvLeg_bounds e.usd_wad.val e.amount.val (rcvOf liq e).val hus ha hrcv
    have lb0' : 0 ≤ legRecv liq e := lb0
    have lbu' : legRecv liq e ≤ e.usd_wad.val := lbu
    unfold positions.liquidation.apply.apply_liquidation_repayments_loop; rw [loop]; dsimp only
    rw [positions.liquidation.apply.apply_liquidation_repayments_loop.body]
    simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok]
    simp [positions.enforce_spoke_asset_flags, hflag, core.option.Option.map_or,
      payment_legs.transfer_amount_measured, ha, wad_from_same]
    rw [show transferReceived e.hub_asset.asset liq poolAddress e.amount = rcvOf liq e from rfl]
    have hpush : ∀ (u1 : math.fp.Wad), u1.val = u.val + legRecv liq e →
        (do let x_1 ← types.HubAssetKey.Insts.CoreCloneClone.clone e.hub_asset
            let x_2 ← controller_soroban_sdk_aeneas_shim.Map.get acc.borrow_positions x_1
            let x_3 ← validation.expect_invariant env x_2
            let x_4 ← types.DebtPosition.Insts.CoreConvertFromShared0DebtPositionRaw.from x_3
            let x_5 ← positions.make_pool_action
              (core.convert.IntoFrom types.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition) x_4
              (rcvOf liq e) e.hub_asset
            let x_6 ← controller_soroban_sdk_aeneas_shim.Vec.push_back acts x_5
            loop (fun x => positions.liquidation.apply.apply_liquidation_repayments_loop.body env liq acc none
              poolAddress x.1 x.2.1 x.2.2.1 x.2.2.2) (L, ctx, x_6, u1)) ⦃ r =>
          r.1 = acc ∧ r.2.1 = ctx ∧ r.2.2.2.val = u.val + (legRecv liq e + lsum (legRecv liq) L) ∧
          ∃ xs, r.2.2.1 = acts ++ xs ∧ List.Forall₂ (ActionOf liq) (e :: L) xs ⦄ := by
      intro u1 hu1
      simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneU32.clone,
        controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, map_get_eq, hd,
        validation.expect_invariant, core.option.Option.unwrap_or_else,
        types.DebtPosition.Insts.CoreConvertFromShared0DebtPositionRaw.from, positions.make_pool_action,
        core.convert.IntoFrom.into, types.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition.from,
        math.fp.Ray.raw, controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back]
      let pa : types.PoolAction :=
        { position := { scaled_amount := d.scaled_amount }, amount := rcvOf liq e, hub_asset := e.hub_asset }
      have hih := ih (acts ++ [pa]) u1 hrest (by omega) (by omega)
      unfold positions.liquidation.apply.apply_liquidation_repayments_loop at hih
      refine WP.spec_mono hih ?_
      rintro ⟨a1, c1, xs1, r1⟩ ⟨h1, h2, h3, xs, hxs, hf⟩
      exact ⟨h1, h2, by rw [h3, hu1]; ring, pa :: xs, by simpa using hxs, .cons ⟨rfl, rfl⟩ hf⟩
    by_cases hge : e.amount.val ≤ (rcvOf liq e).val
    · simp only [hge, ↓reduceIte, bind_ok, math.fp.Wad.checked_add]
      step with checked_add_raw_spec env u e.usd_wad (by constructor <;> omega) as ⟨u1, hu1⟩
      exact hpush u1 (by simp [hu1, legRecv, recvLeg, hge])
    · simp only [hge, ↓reduceIte, math.fp.Wad.checked_add, math.fp.Wad.mul_ratio_floor]
      have hL : legRecv liq e = e.usd_wad.val * (rcvOf liq e).val / e.amount.val := by simp [legRecv, recvLeg, hge]
      have hfl : IsFloor (e.usd_wad.val * (rcvOf liq e).val) e.amount.val (legRecv liq e) := by
        rw [hL, isFloor_pos ha]; exact ⟨Int.ediv_mul_le _ (by omega), by
          have := Int.lt_ediv_add_one_mul_self (e.usd_wad.val * (rcvOf liq e).val) ha; linarith⟩
      step with mul_div_floor_spec env e.usd_wad (rcvOf liq e) e.amount (by omega)
        ⟨legRecv liq e, hfl, by omega, by omega⟩ as ⟨w, hw⟩
      have hwv := IsFloor.unique (by omega) hw hfl
      step with checked_add_raw_spec env u w (by rw [hwv]; constructor <;> omega) as ⟨u1, hu1⟩
      exact hpush u1 (by rw [hu1, hwv])

theorem apply_liquidation_repayments_eq (env : Env) (liq : controller_soroban_sdk_aeneas_shim.Address)
    (acc : types.Account) (repaid : List types.RepayEntry) (ctx : context.Context)
    (hok : ∀ e ∈ repaid, ApplyLegOK acc liq e)
    (hfit : lsum (fun e : types.RepayEntry => e.usd_wad.val) repaid < 2^127) :
    ∃ (u : math.fp.Wad) (acts : List types.PoolAction),
      u.val = lsum (legRecv liq) repaid ∧ List.Forall₂ (ActionOf liq) repaid acts ∧
      positions.liquidation.apply.apply_liquidation_repayments env liq acc repaid none ctx =
        (do let (_, acc2, ctx2) ← positions.apply_repay_batch env acc liq events.ControllerPositionAction.LiqRepay acts ctx
            ok (u, acc2, ctx2)) := by
  have h0 : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  obtain ⟨⟨a1, c1, acts1, u1⟩, hr, ha, hc, hu, xs, hxs, hf⟩ :=
    SorobanLeanAeneas.ResultLemmas.spec_imp_eq_ok
      (apply_repay_loop_spec env liq acc ctx repaid [] math.fp.Wad.ZERO hok (by omega) (by rw [h0]; omega))
  simp only at ha hc hu hxs
  refine ⟨u1, xs, by rw [hu, h0, zero_add], hf, ?_⟩
  unfold positions.liquidation.apply.apply_liquidation_repayments
  simp [context.Context.cached_pool_address, controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new,
    controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, hr, ha, hc, hxs]

theorem legRecv_le_planned (liq : controller_soroban_sdk_aeneas_shim.Address) (acc : types.Account)
    (repaid : List types.RepayEntry) (hok : ∀ e ∈ repaid, ApplyLegOK acc liq e) :
    0 ≤ lsum (legRecv liq) repaid ∧
    lsum (legRecv liq) repaid ≤ lsum (fun e : types.RepayEntry => e.usd_wad.val) repaid := by
  induction repaid with
  | nil => simp
  | cons e L ih =>
    obtain ⟨-, ha, hus, hrcv, -⟩ := hok e (by simp)
    have hb := recvLeg_bounds e.usd_wad.val e.amount.val (rcvOf liq e).val hus ha hrcv
    have hih := ih fun x hx => hok x (by simp [hx])
    simp only [lsum_cons]; change 0 ≤ legRecv liq e ∧ legRecv liq e ≤ _ ∧ _ at hb; omega

theorem underdelivery_scales_seizures (env : Env) (liq : controller_soroban_sdk_aeneas_shim.Address)
    (acc : types.Account) (repaid : List types.RepayEntry) (seized : List types.SeizeEntry)
    (hok : ∀ e ∈ repaid, ApplyLegOK acc liq e) (u planned : math.fp.Wad)
    (hu : u.val = lsum (legRecv liq) repaid)
    (hp : planned.val = lsum (fun e : types.RepayEntry => e.usd_wad.val) repaid)
    (hent : u.val < planned.val → ∀ e ∈ seized, SeizeEntryOk e) :
    u.val ≤ planned.val ∧
    positions.liquidation.math.scale_seizures_to_received env seized u planned ⦃ out =>
      (planned.val ≤ u.val → out = seized) ∧
      (u.val < planned.val → List.Forall₂ (ScaledEntry u.val planned.val) seized out) ⦄ := by
  obtain ⟨h0, hle⟩ := legRecv_le_planned liq acc repaid hok
  refine ⟨by omega, WP.spec_mono (scale_seizures_to_received_spec env seized u planned (by omega) hent) ?_⟩
  rintro out ⟨h1, h2⟩; exact ⟨fun h => h1 (Or.inr h), fun h => h2 ⟨by omega, h⟩⟩

theorem liq_bps_to_wad_val (env : Env) (b : math.fp.Bps) (hb : 0 ≤ b.val) (hbB : b.val ≤ 10^4) :
    math.fp.Bps.to_wad b env ⦃ w => w.val = b.val * 10^14 ⦄ := by
  unfold math.fp.Bps.to_wad
  have hex : IsHalfUp (b.val * 10^18) (10^4) (b.val * 10^14) := by
    have h := IsHalfUp.mul_self (b.val * 10^14) (10^4) (by norm_num)
    rwa [show b.val * 10^14 * 10^4 = b.val * 10^18 by ring] at h
  step with mul_div_half_up_spec env b constants.production.shared.WAD constants.production.shared.BPS
    hb (by rw [WAD_val]; norm_num) (by rw [BPS_val]; norm_num)
    ⟨b.val * 10^14, by rw [WAD_val, BPS_val]; exact hex, by nlinarith⟩ as ⟨w, hw⟩
  rw [WAD_val, BPS_val] at hw; exact IsHalfUp.unique (by norm_num) hw hex

theorem seizure_budget_spec (env : Env) (repay : math.fp.Wad) (bonus : math.fp.Bps)
    (hr : 0 ≤ repay.val) (hb : 0 ≤ bonus.val) (hbB : bonus.val ≤ 10^4)
    (hfit : huD (repay.val * (10^4 + bonus.val)) (10^4) < 2^127) :
    (do let w ← math.fp.Bps.to_wad bonus env
        let opb ← math.fp.Wad.checked_add math.fp.Wad.ONE env w
        math.fp.Wad.mul repay env opb) ⦃ t =>
      IsHalfUp (repay.val * (10^4 + bonus.val)) (10^4) t.val ∧
      t.val = huD (repay.val * (10^4 + bonus.val)) (10^4) ⦄ := by
  step with liq_bps_to_wad_val env bonus hb hbB as ⟨w, hw⟩
  unfold math.fp.Wad.checked_add
  have hone : (math.fp.Wad.ONE : Std.I128).val = 10^18 := by unfold math.fp.Wad.ONE; exact WAD_val
  step with checked_add_raw_spec env math.fp.Wad.ONE w (by rw [hone, hw]; constructor <;> nlinarith) as ⟨o, ho⟩
  unfold math.fp.Wad.mul
  have ho' : o.val = (10^4 + bonus.val) * 10^14 := by rw [ho, hone, hw]; ring
  obtain ⟨q, hq⟩ := IsHalfUp.exists (repay.val * o.val) (10^18) (by norm_num)
  have hconv : ∀ x, IsHalfUp (repay.val * o.val) (10^18) x ↔
      IsHalfUp (repay.val * (10^4 + bonus.val)) (10^4) x := fun x => by
    rw [ho']; unfold IsHalfUp; constructor <;> rintro ⟨h1, h2⟩ <;> constructor <;> nlinarith
  step with mul_div_half_up_spec env repay o constants.production.shared.WAD hr
    (by rw [ho']; nlinarith) (by rw [WAD_val]; norm_num)
    ⟨q, by rw [WAD_val]; exact hq, by rwa [isHalfUp_eq (by norm_num) ((hconv q).mp hq)]⟩ as ⟨t, ht⟩
  rw [WAD_val] at ht
  exact ⟨(hconv t.val).mp ht, isHalfUp_eq (by norm_num) ((hconv t.val).mp ht)⟩

theorem seizure_budget_exceeds_exact :
    huD (10 * (10^4 + 500)) (10^4) = 11 ∧ 11 * 10^4 > 10 * (10^4 + 500) := by
  unfold huD; norm_num

end ControllerAeneas.Proofs
