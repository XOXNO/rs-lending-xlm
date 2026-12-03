import ControllerAeneas.Proofs.SpokeFlags
/-
`contracts/controller/src/positions/liquidation/apply.rs` and the seizure
budget of `math.rs::calculate_seized_collateral`:

* `apply_liquidation_repayments` credits only measured receipts: each leg's
  credited USD is its planned value when the pool received at least the
  planned amount. A short receipt credits `⌊usd · received / amount⌋`.
  The Pool action forwards the measured amount. The shared path then applies
  `scale_seizures_to_received` (INV-LIQ-03).
* `credited_shares` is the liquidator part of `split_seized_shares`.
* `check_bad_debt_after_liquidation` invokes bad-debt socialization exactly
  when debt remains and `coll < debt ∧ coll ≤ 5 WAD` (INV-LIQ-04).
* The seizure budget `repay_usd · (1 + bonus)` of
  `calculate_seized_collateral` is rounded half up (INV-LIQ-02), with a
  concrete case where it exceeds the exact product.
-/
import ControllerAeneas.Proofs.Repayment
import ControllerAeneas.Proofs.Shares
import ControllerAeneas.Proofs.Curve
import ControllerAeneas.Proofs.Seizure
import ControllerAeneas.Proofs.Sum

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 2000000

namespace ControllerAeneas.Proofs

/-! ## Existing receiver share credit -/
/-- A successful nonempty share-credit application keeps both accounts in the
    same spoke. Its first seizure leg checks the two supplied account records
    before changing either share balance. -/
theorem applied_share_credit_requires_same_spoke (env : Env)
    (account receiver : types.Account) (entry : types.SeizeEntry) (remaining : List types.SeizeEntry)
    (cache : context.Context) (result : types.Account × types.Account × context.Context)
    (completed : positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver (entry :: remaining) cache = .ok result) :
    receiver.spoke_id = account.spoke_id := by
  by_contra mismatch
  unfold positions.liquidation.apply.apply_liquidation_share_credit at completed
  simp only [aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Vec.iter, bind_ok] at completed
  unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at completed
  rw [loop] at completed
  simp [positions.liquidation.apply.apply_liquidation_share_credit_loop.body,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, massert, mismatch] at completed
  cases flags : positions.enforce_spoke_asset_flags env cache account.spoke_id
      entry.hub_asset positions.FreezePolicy.SeizureLeg <;> simp [flags] at completed
  cases shares : positions.liquidation.math.split_seized_shares env entry.scaled_amount
      entry.bonus_scaled entry.liquidation_fees <;> simp [shares] at completed
  rename_i split
  cases split
  simp at completed

/-! ## `credited_shares` -/

/-- **`credited_shares` is the liquidator's exact remainder.** For an entry
with `0 ≤ bonus_scaled ≤ scaled_amount` and fee rate below 100% (what
`LiquidationPlan::validate` enforces), the credited shares are
`S − ⌈bonus·fee/BPS⌉`, between 0 and `S`; never aborts. -/
theorem credited_shares_spec (env : Env) (e : types.SeizeEntry)
    (hb0 : 0 ≤ e.bonus_scaled.val) (hbS : e.bonus_scaled.val ≤ e.scaled_amount.val)
    (hf : (e.liquidation_fees.val : Int) < 10^4) :
    positions.liquidation.apply.credited_shares env e ⦃ c =>
      ∃ fee, IsCeil (e.bonus_scaled.val * e.liquidation_fees.val) (10^4) fee ∧
        c.val = e.scaled_amount.val - fee ∧ 0 ≤ c.val ∧ c.val ≤ e.scaled_amount.val ⦄ := by
  unfold positions.liquidation.apply.credited_shares
  simp only [ray_from_same, bind_ok]
  step with split_seized_shares_spec env e.scaled_amount e.bonus_scaled e.liquidation_fees hb0 hbS hf
    as ⟨r1, r2, h1, h2, h3, h4, h5, h6⟩
  exact ⟨r1.val, h1, by omega, h5, h6⟩

/-! ## `check_bad_debt_after_liquidation` (INV-LIQ-04) -/

/-- **Bad-debt socialization is explicit and exactly conditioned.**
`check_bad_debt_after_liquidation` behaves as follows (an equation, so it
holds whatever the external effects do):

* no debt position left: it only runs the empty-account cleanup;
* otherwise, when `total_collateral < total_debt` and
  `total_collateral ≤ 5 WAD` (`BAD_DEBT_USD_THRESHOLD`), it runs
  `execute_bad_debt_cleanup` on the whole account with the given totals
  (which seizes all remaining collateral and socializes all remaining debt);
* otherwise it changes nothing.

No other path reaches the socialization. -/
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
  simp only [aeneas_soroban_shim.Map.is_empty, bind_ok, List.isEmpty_iff]
  by_cases he : (acc.borrow_positions : List _) = []
  · simp only [he, ↓reduceIte]
  · simp only [he, ↓reduceIte]
    have hs := is_socializable_bad_debt_spec totals.total_debt totals.total_collateral
    cases hb : positions.liquidation.curve.is_socializable_bad_debt totals.total_debt
        totals.total_collateral with
    | ret b =>
      rw [hb] at hs
      change (ok b) ⦃ b => (b = true ↔ _) ⦄ at hs
      rw [WP.spec_ok] at hs
      simp only [bind_ok]
      by_cases hc : totals.total_collateral.val < totals.total_debt.val ∧
          totals.total_collateral.val ≤ 5 * 10^18
      · rw [ite_eq_left hc, ite_eq_left (hs.mpr hc)]
      · have : b = false := by
          cases b
          · rfl
          · exact absurd (hs.mp rfl) hc
        rw [ite_eq_right hc, this]; rfl
    | vis e k => rw [hb] at hs; simp at hs
    | div => rw [hb] at hs; simp at hs

/-! ## `apply_liquidation_repayments`: credit only measured receipts -/

/-- An offered payment matches both the hub and the asset handle. -/
private def sameOfferKey (left right : types.HubAssetKey) : Bool :=
  decide (left.hub_id = right.hub_id) && decide (left.asset = right.asset)

private theorem offerIteratorFind (key : types.HubAssetKey)
    (offers : List (types.HubAssetKey × Std.I128)) :
    ∃ rest, core.iter.traits.iterator.Iterator.find.default
      (aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator
        (types.HubAssetKey × Std.I128))
      positions.liquidation.apply.offered_amount.closure.Insts.CoreOpsFunctionFnMutTupleShared2PairHubAssetKeyI128Bool
      offers key = ok (offers.find? (fun entry => sameOfferKey entry.1 key), rest) := by
  induction offers with
  | nil =>
    refine ⟨[], ?_⟩
    unfold core.iter.traits.iterator.Iterator.find.default
    rw [loop]
    simp [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  | cons first rest ih =>
    obtain ⟨firstKey, firstAmount⟩ := first
    obtain ⟨remaining, found⟩ := ih
    unfold core.iter.traits.iterator.Iterator.find.default at found ⊢
    rw [loop]
    have compare :
        positions.liquidation.apply.offered_amount.closure.Insts.CoreOpsFunctionFnMutTupleShared2PairHubAssetKeyI128Bool.call_mut
          key (firstKey, firstAmount) = ok (sameOfferKey firstKey key, key) := by
      by_cases hub : firstKey.hub_id = key.hub_id <;>
        simp [positions.liquidation.apply.offered_amount.closure.Insts.CoreOpsFunctionFnMutTupleShared2PairHubAssetKeyI128Bool.call_mut,
          types.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq,
          aeneas_soroban_shim.Address.Insts.CoreCmpPartialEqAddress.eq, sameOfferKey, hub]
    cases decision : sameOfferKey firstKey key
    · refine ⟨remaining, ?_⟩
      simpa [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, compare,
        List.find?, decision] using found
    · refine ⟨rest, ?_⟩
      simp [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, compare, List.find?, decision]

/-- The full-close path selects the first offered amount with the exact hub and
    asset. A missing planned key takes the invariant failure. -/
theorem offered_amount_exact (env : Env) (offers : List (types.HubAssetKey × Std.I128))
    (key : types.HubAssetKey) :
    positions.liquidation.apply.offered_amount env offers key =
      match offers.find? (fun entry => sameOfferKey entry.1 key) with
      | some entry => ok entry.2
      | none => fail .panic := by
  obtain ⟨remaining, found⟩ := offerIteratorFind key offers
  unfold positions.liquidation.apply.offered_amount
  simp only [aeneas_soroban_shim.Vec.iter, bind_ok, found]
  cases offers.find? (fun entry => sameOfferKey entry.1 key) with
  | none =>
    simp [validation.expect_invariant, core.option.Option.unwrap_or_else,
      validation.expect_invariant.closure.Insts.CoreOpsFunctionFnOnceTupleT.call_once]
  | some entry =>
    cases entry
    simp [validation.expect_invariant, core.option.Option.unwrap_or_else]

/-- The requested transfer amount for a planned action. Full-close plans use
    the amount offered for the exact hub and asset, including any excess. -/
def selectedRepayPull (offered : Option (List (types.HubAssetKey × Std.I128)))
    (entry : types.RepayEntry) : Option Std.I128 :=
  match offered with
  | none => some entry.amount
  | some offers => (offers.find? fun payment => sameOfferKey payment.1 entry.hub_asset).map Prod.snd

private theorem selectedRepayPull_exact (env : Env)
    (offered : Option (List (types.HubAssetKey × Std.I128)))
    (entry : types.RepayEntry) (pull : Std.I128)
    (chosen : selectedRepayPull offered entry = some pull) :
    core.option.Option.map_or
      positions.liquidation.apply.apply_liquidation_repayments.closure.Insts.CoreOpsFunctionFnOnceTupleShared0VecPairHubAssetKeyI128I128
      offered entry.amount (env, entry.hub_asset) = ok pull := by
  cases offered with
  | none =>
    simp [selectedRepayPull] at chosen
    simp [core.option.Option.map_or, chosen]
  | some offers =>
    simp only [selectedRepayPull] at chosen
    simp only [core.option.Option.map_or]
    change positions.liquidation.apply.offered_amount env offers entry.hub_asset = _
    rw [offered_amount_exact]
    cases found : offers.find? (fun payment => sameOfferKey payment.1 entry.hub_asset) with
    | none => simp [found] at chosen
    | some payment =>
      have exactAmount : payment.2 = pull := Option.some.inj (by simpa [found] using chosen)
      exact congrArg ok exactAmount

/-- The measurement mock stands for observed balance change for this pull. -/
noncomputable def receiptForPull (liq : aeneas_soroban_shim.Address)
    (entry : types.RepayEntry) (pull : Std.I128) : Std.I128 :=
  transferReceived entry.hub_asset.asset liq poolAddress pull

/-- Receipt measured for a repayment leg when the liquidator transfers the
planned amount to the pool (partial-close plans, `offered = None`). -/
noncomputable def rcvOf (liq : aeneas_soroban_shim.Address) (e : types.RepayEntry) : Std.I128 :=
  receiptForPull liq e e.amount

/-- Credited USD of a leg: the planned value if at least the planned amount
arrived, else `⌊usd · received / amount⌋`. -/
def recvLeg (usd amount rcv : Int) : Int := if amount ≤ rcv then usd else usd * rcv / amount

/-- Credited USD of a leg for a given liquidator. -/
noncomputable def legRecv (liq : aeneas_soroban_shim.Address) (e : types.RepayEntry) : Int :=
  recvLeg e.usd_wad.val e.amount.val (rcvOf liq e).val

/-- Conditions on a planned repayment leg: the spoke flags allow the exit,
the planned amount is positive, the recorded USD value is non-negative, the
measured receipt is non-negative, and the account has the debt position. -/
def ApplyLegOK (acc : types.Account) (liq : aeneas_soroban_shim.Address) (e : types.RepayEntry) : Prop :=
  spokeFlagsAllow acc.spoke_id e.hub_asset .AllowOnExit = true ∧ 0 < e.amount.val ∧
  0 ≤ e.usd_wad.val ∧ 0 ≤ (rcvOf liq e).val ∧
  ∃ d, mapLookup acc.borrow_positions e.hub_asset = some d

/-- The measured credit uses the planned denominator even when the requested
    pull is the larger full-close offer. -/
noncomputable def creditForPull (liq : aeneas_soroban_shim.Address)
    (entry : types.RepayEntry) (pull : Std.I128) : Int :=
  recvLeg entry.usd_wad.val entry.amount.val (receiptForPull liq entry pull).val

/-- Conditions on the shared repayment loop, including exact offer lookup.
    The receipt is constrained separately from the amount requested. -/
structure ApplyLegWithPullOK (acc : types.Account) (liq : aeneas_soroban_shim.Address)
    (offered : Option (List (types.HubAssetKey × Std.I128)))
    (pull : types.RepayEntry → Std.I128) (entry : types.RepayEntry) : Prop where
  selection : selectedRepayPull offered entry = some (pull entry)
  pullPositive : 0 < (pull entry).val
  flagsPermit : spokeFlagsAllow acc.spoke_id entry.hub_asset .AllowOnExit = true
  plannedPositive : 0 < entry.amount.val
  usdNonnegative : 0 ≤ entry.usd_wad.val
  receiptNonnegative : 0 ≤ (receiptForPull liq entry (pull entry)).val
  position : ∃ debt, mapLookup acc.borrow_positions entry.hub_asset = some debt

private theorem applyLegacyLeg (acc : types.Account) (liq : aeneas_soroban_shim.Address)
    (entry : types.RepayEntry) (leg : ApplyLegOK acc liq entry) :
    ApplyLegWithPullOK acc liq none types.RepayEntry.amount entry := by
  obtain ⟨flags, positive, usdNonnegative, receiptNonnegative, position⟩ := leg
  exact ⟨rfl, positive, flags, positive, usdNonnegative, receiptNonnegative, position⟩

/-- The credited value is between 0 and the planned value, and proportional
with the floor in the protocol's favour: `credited · amount ≤ usd · received`
on a short receipt. -/
theorem recvLeg_bounds (usd amount rcv : Int) (hu : 0 ≤ usd) (ha : 0 < amount) (hr : 0 ≤ rcv) :
    0 ≤ recvLeg usd amount rcv ∧ recvLeg usd amount rcv ≤ usd ∧
    (rcv < amount → recvLeg usd amount rcv * amount ≤ usd * rcv) := by
  unfold recvLeg
  split
  · exact ⟨hu, le_refl _, fun h => by omega⟩
  · rename_i h
    refine ⟨Int.ediv_nonneg (mul_nonneg hu hr) ha.le, ?_, fun _ => Int.ediv_mul_le _ (by omega)⟩
    apply Int.ediv_le_of_le_mul ha
    have : usd * rcv ≤ usd * amount := mul_le_mul_of_nonneg_left (by omega) hu
    linarith

/-- The extracted receipt valuation uses the actual measured amount. Full
credit is capped at the planned USD value and short credit rounds down. -/
theorem credit_repayment_receipt_spec (env : Env) (entry : types.RepayEntry) (received : Std.I128)
    (planned : 0 < entry.amount.val) (usd : 0 ≤ entry.usd_wad.val) (nonneg : 0 ≤ received.val) :
    positions.liquidation.apply.credit_repayment_receipt env entry received ⦃ credited =>
      credited.val = recvLeg entry.usd_wad.val entry.amount.val received.val ⦄ := by
  obtain ⟨lower, upper, _⟩ := recvLeg_bounds entry.usd_wad.val entry.amount.val received.val
    usd planned nonneg
  unfold positions.liquidation.apply.credit_repayment_receipt
  by_cases full : entry.amount.val ≤ received.val
  · have cmp : received ≥ entry.amount := by simpa [IScalar.le_equiv] using full
    simp [wad_from_same, cmp, full, recvLeg]
  · have cmp : ¬ received ≥ entry.amount := by simpa [IScalar.le_equiv] using full
    simp only [cmp, ↓reduceIte, wad_from_same, bind_ok, math.fp.Wad.mul_ratio_floor]
    let value := recvLeg entry.usd_wad.val entry.amount.val received.val
    have floor : IsFloor (entry.usd_wad.val * received.val) entry.amount.val value := by
      dsimp only [value]
      rw [recvLeg, ite_eq_right full, isFloor_pos planned]
      exact ⟨Int.ediv_mul_le _ (by omega), by
        have h := Int.lt_ediv_add_one_mul_self (entry.usd_wad.val * received.val) planned
        linarith⟩
    have fit := entry.usd_wad.hBounds
    simp only [IScalarTy.numBits] at fit
    step with mul_div_floor_spec env entry.usd_wad received entry.amount (by omega)
      ⟨value, floor, by omega, by omega⟩ as ⟨result, recorded⟩
    exact IsFloor.unique (by omega) recorded floor

/-- A pool action recorded for a leg repays the debt position of the leg's
hub asset with the received amount. -/
def ActionOf (liq : aeneas_soroban_shim.Address) (e : types.RepayEntry) (a : types.PoolAction) : Prop :=
  a.hub_asset = e.hub_asset ∧ a.amount = rcvOf liq e

/-- The pool action records the selected leg and credits its exact receipt. -/
def ActionFromPull (liq : aeneas_soroban_shim.Address) (pull : types.RepayEntry → Std.I128)
    (entry : types.RepayEntry) (action : types.PoolAction) : Prop :=
  action.hub_asset = entry.hub_asset ∧ action.amount = receiptForPull liq entry (pull entry)

private theorem apply_repay_loop_nil_with_offers (env : Env) (liq : aeneas_soroban_shim.Address) (acc : types.Account)
    (ctx : context.Context) (pool : aeneas_soroban_shim.Address) (acts : List types.PoolAction)
    (offered : Option (List (types.HubAssetKey × Std.I128))) (u : math.fp.Wad) :
    positions.liquidation.apply.apply_liquidation_repayments_loop [] env liq acc offered ctx pool acts u =
      ok (acc, ctx, acts, u) := by
  unfold positions.liquidation.apply.apply_liquidation_repayments_loop; rw [loop]
  simp [positions.liquidation.apply.apply_liquidation_repayments_loop.body,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

/-- The shared partial- and full-close repayment loop: returns the account and context
unchanged in the extraction model. The receipt stand-in supplies the
measured amount for each pull. The model invokes one Pool
action per leg carrying the received amount, and the credited USD
`u + Σ legRecv`. -/
theorem apply_repay_loop_with_offers_spec (env : Env)
    (liq : aeneas_soroban_shim.Address) (acc : types.Account) (ctx : context.Context) (offered : Option (List (types.HubAssetKey × Std.I128)))
    (pull : types.RepayEntry → Std.I128) :
    ∀ (L : List types.RepayEntry) (acts : List types.PoolAction) (u : math.fp.Wad),
      (∀ e ∈ L, ApplyLegWithPullOK acc liq offered pull e) → 0 ≤ u.val →
      u.val + lsum (fun e : types.RepayEntry => e.usd_wad.val) L < 2^127 →
      positions.liquidation.apply.apply_liquidation_repayments_loop L env liq acc offered ctx poolAddress acts u
        ⦃ r => r.1 = acc ∧ r.2.1 = ctx ∧
          r.2.2.2.val = u.val + lsum (fun entry => creditForPull liq entry (pull entry)) L ∧
          ∃ xs, r.2.2.1 = acts ++ xs ∧ List.Forall₂ (ActionFromPull liq pull) L xs ⦄ := by
  intro L
  induction L with
  | nil => intro acts u _ _ _; rw [apply_repay_loop_nil_with_offers]; simp
  | cons e L ih =>
    intro acts u hok hu hfit
    obtain ⟨selection, hpull, hflag, ha, hus, hrcv, ⟨d, hd⟩⟩ := hok e (by simp)
    have hrest : ∀ x ∈ L, ApplyLegWithPullOK acc liq offered pull x := fun x hx => hok x (by simp [hx])
    have hsum0 : 0 ≤ lsum (fun e : types.RepayEntry => e.usd_wad.val) L := by
      unfold lsum; apply List.sum_nonneg
      intro x hx
      obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx
      exact (hrest y hy).usdNonnegative
    rw [lsum_cons] at hfit
    obtain ⟨lb0, lbu, lbp⟩ := recvLeg_bounds e.usd_wad.val e.amount.val (receiptForPull liq e (pull e)).val hus ha hrcv
    have lb0' : 0 ≤ creditForPull liq e (pull e) := lb0
    have lbu' : creditForPull liq e (pull e) ≤ e.usd_wad.val := lbu
    unfold positions.liquidation.apply.apply_liquidation_repayments_loop
    rw [loop]
    dsimp only
    rw [positions.liquidation.apply.apply_liquidation_repayments_loop.body]
    simp only [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, bind_ok]
    have selected := selectedRepayPull_exact env offered e (pull e) selection
    simp [ControllerAeneas.Proofs.SpokeFlags.enforce_spoke_flags_exact, hflag, selected,
      payment_legs.transfer_amount_measured, hpull]
    have receipt : transferReceived e.hub_asset.asset liq poolAddress (pull e) =
        receiptForPull liq e (pull e) := rfl
    rw [receipt]
    have hpush : ∀ (u1 : math.fp.Wad), u1.val = u.val + creditForPull liq e (pull e) →
        (do
          let x_1 ← types.HubAssetKey.Insts.CoreCloneClone.clone e.hub_asset
          let x_2 ← aeneas_soroban_shim.Map.get acc.borrow_positions x_1
          let x_3 ← validation.expect_invariant env x_2
          let x_4 ← types.DebtPosition.Insts.CoreConvertFromShared0DebtPositionRaw.from x_3
          let x_5 ← positions.make_pool_action
            (core.convert.IntoFrom types.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition) x_4
            (receiptForPull liq e (pull e)) e.hub_asset
          let x_6 ← aeneas_soroban_shim.Vec.push_back acts x_5
          loop
            (fun x => positions.liquidation.apply.apply_liquidation_repayments_loop.body env liq acc offered
              poolAddress x.1 x.2.1 x.2.2.1 x.2.2.2)
            (L, ctx, x_6, u1)) ⦃ r =>
          r.1 = acc ∧ r.2.1 = ctx ∧ r.2.2.2.val = u.val + (creditForPull liq e (pull e) + lsum (fun entry => creditForPull liq entry (pull entry)) L) ∧
          ∃ xs, r.2.2.1 = acts ++ xs ∧ List.Forall₂ (ActionFromPull liq pull) (e :: L) xs ⦄ := by
      intro u1 hu1
      simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneU32.clone,
        aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, map_get_eq, hd,
        validation.expect_invariant, core.option.Option.unwrap_or_else,
        types.DebtPosition.Insts.CoreConvertFromShared0DebtPositionRaw.from, positions.make_pool_action,
        core.convert.IntoFrom.into, types.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition.from,
        math.fp.Ray.raw, aeneas_soroban_shim.Vec.push_back]
      let pa : types.PoolAction :=
        { position := { scaled_amount := d.scaled_amount }, amount := receiptForPull liq e (pull e), hub_asset := e.hub_asset }
      have := ih (acts ++ [pa]) u1 hrest (by rw [hu1]; omega) (by rw [hu1]; omega)
      unfold positions.liquidation.apply.apply_liquidation_repayments_loop at this
      dsimp only at this
      apply WP.spec_mono this
      rintro ⟨a1, c1, xs1, r1⟩ ⟨h1, h2, h3, ⟨xs, hxs, hf⟩⟩
      refine ⟨h1, h2, by rw [h3, hu1]; ring, ⟨pa :: xs, by rw [hxs]; simp, ?_⟩⟩
      exact List.Forall₂.cons ⟨rfl, rfl⟩ hf
    step with credit_repayment_receipt_spec env e (receiptForPull liq e (pull e)) ha hus hrcv
      as ⟨w, hw⟩
    have exactCredit : w.val = creditForPull liq e (pull e) := hw
    simp only [math.fp.Wad.checked_add]
    step with checked_add_raw_spec env u w (by rw [exactCredit]; constructor <;> omega)
      as ⟨u1, hu1⟩
    exact hpush u1 (by rw [hu1, exactCredit])

/-- For legs satisfying the exact pull, eligibility, and measurement premises
whose recorded values sum below `2^127`, the function is exactly: build one
pool action per leg repaying that leg's debt position with the *received*
amount, then run the (external) batch repay; it returns the credited USD
`u = Σ legRecv`, where each leg contributes its planned `usd_wad` if the pool
received at least the planned amount and `⌊usd_wad · received / amount⌋`
otherwise. Consequently `0 ≤ u ≤ Σ usd_wad` (`legRecv_le_planned`). -/
theorem apply_liquidation_repayments_with_offers_eq (env : Env) (liq : aeneas_soroban_shim.Address)
    (acc : types.Account) (repaid : List types.RepayEntry) (ctx : context.Context)
    (offered : Option (List (types.HubAssetKey × Std.I128))) (pull : types.RepayEntry → Std.I128)
    (hok : ∀ e ∈ repaid, ApplyLegWithPullOK acc liq offered pull e)
    (hfit : usdSum repaid < 2^127) :
    ∃ (u : math.fp.Wad) (acts : List types.PoolAction),
      u.val = lsum (fun entry => creditForPull liq entry (pull entry)) repaid ∧
      List.Forall₂ (ActionFromPull liq pull) repaid acts ∧
      positions.liquidation.apply.apply_liquidation_repayments env liq acc repaid offered ctx =
        (do
          let (_, acc2, ctx2) ← positions.debt_settlement.apply_repay_batch env acc liq events.PositionAction.LiqRepay acts ctx
          ok (u, acc2, ctx2)) := by
  have h0 : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  have hs := apply_repay_loop_with_offers_spec env liq acc ctx offered pull repaid [] math.fp.Wad.ZERO hok (by omega)
    (by rw [h0, zero_add]; exact hfit)
  obtain ⟨r, hr, hP⟩ : ∃ r, positions.liquidation.apply.apply_liquidation_repayments_loop repaid env liq
      acc offered ctx poolAddress [] math.fp.Wad.ZERO = ok r ∧ _ := by
    cases hm : positions.liquidation.apply.apply_liquidation_repayments_loop repaid env liq acc offered ctx
        poolAddress [] math.fp.Wad.ZERO with
    | ret x => rw [hm] at hs; exact ⟨x, rfl, (WP.spec_ok x).mp hs⟩
    | vis e k => rw [hm] at hs; simp at hs
    | div => rw [hm] at hs; simp at hs
  obtain ⟨ha, hc, hu, ⟨xs, hxs, hf⟩⟩ := hP
  obtain ⟨a1, c1, acts1, u1⟩ := r
  simp only at ha hc hu hxs
  refine ⟨u1, xs, by rw [hu, h0, zero_add], hf, ?_⟩
  unfold positions.liquidation.apply.apply_liquidation_repayments
  simp [context.Context.cached_pool_address, aeneas_soroban_shim.Vec.new,
    aeneas_soroban_shim.Vec.iter, hr, ha, hc, hxs]

theorem apply_repay_loop_nil (env : Env) (liq : aeneas_soroban_shim.Address) (acc : types.Account)
    (ctx : context.Context) (pool : aeneas_soroban_shim.Address) (acts : List types.PoolAction)
    (u : math.fp.Wad) :
    positions.liquidation.apply.apply_liquidation_repayments_loop [] env liq acc none ctx pool acts u =
      ok (acc, ctx, acts, u) :=
  apply_repay_loop_nil_with_offers env liq acc ctx pool acts none u

/-- The repayment loop (partial-close plan): returns the account and context
unchanged in the extraction model. The receipt stand-in supplies the
measured amount for each pull. The model invokes one Pool
action per leg carrying the received amount, and the credited USD
`u + Σ legRecv`. -/
theorem apply_repay_loop_spec (env : Env) (liq : aeneas_soroban_shim.Address) (acc : types.Account)
    (ctx : context.Context) :
    ∀ (L : List types.RepayEntry) (acts : List types.PoolAction) (u : math.fp.Wad),
      (∀ e ∈ L, ApplyLegOK acc liq e) → 0 ≤ u.val →
      u.val + lsum (fun e : types.RepayEntry => e.usd_wad.val) L < 2^127 →
      positions.liquidation.apply.apply_liquidation_repayments_loop L env liq acc none ctx poolAddress acts u
        ⦃ r => r.1 = acc ∧ r.2.1 = ctx ∧ r.2.2.2.val = u.val + lsum (legRecv liq) L ∧
          ∃ xs, r.2.2.1 = acts ++ xs ∧ List.Forall₂ (ActionOf liq) L xs ⦄ := by
  intro entries actions credited admissible nonnegative fits
  exact apply_repay_loop_with_offers_spec env liq acc ctx none types.RepayEntry.amount
    entries actions credited (fun entry mem => applyLegacyLeg acc liq entry (admissible entry mem))
    nonnegative fits

/-- **`apply_liquidation_repayments` credits only measured receipts
(partial-close plan, `offered = None`).** For legs satisfying `ApplyLegOK`
whose recorded values sum below `2^127`, the function is exactly: build one
pool action per leg repaying that leg's debt position with the *received*
amount, then run the (external) batch repay; it returns the credited USD
`u = Σ legRecv`, where each leg contributes its planned `usd_wad` if the pool
received at least the planned amount and `⌊usd_wad · received / amount⌋`
otherwise. Consequently `0 ≤ u ≤ Σ usd_wad` (`legRecv_le_planned`). -/
theorem apply_liquidation_repayments_eq (env : Env) (liq : aeneas_soroban_shim.Address)
    (acc : types.Account) (repaid : List types.RepayEntry) (ctx : context.Context)
    (hok : ∀ e ∈ repaid, ApplyLegOK acc liq e)
    (hfit : lsum (fun e : types.RepayEntry => e.usd_wad.val) repaid < 2^127) :
    ∃ (u : math.fp.Wad) (acts : List types.PoolAction),
      u.val = lsum (legRecv liq) repaid ∧ List.Forall₂ (ActionOf liq) repaid acts ∧
      positions.liquidation.apply.apply_liquidation_repayments env liq acc repaid none ctx =
        (do
          let (_, acc2, ctx2) ← positions.debt_settlement.apply_repay_batch env acc liq events.PositionAction.LiqRepay acts ctx
          ok (u, acc2, ctx2)) :=
  apply_liquidation_repayments_with_offers_eq env liq acc repaid ctx none types.RepayEntry.amount
    (fun entry mem => applyLegacyLeg acc liq entry (hok entry mem)) hfit

private theorem measuredCreditsBounded (liq : aeneas_soroban_shim.Address)
    (acc : types.Account) (offered : Option (List (types.HubAssetKey × Std.I128)))
    (pull : types.RepayEntry → Std.I128) (repaid : List types.RepayEntry)
    (admitted : ∀ entry ∈ repaid, ApplyLegWithPullOK acc liq offered pull entry) :
    0 ≤ lsum (fun entry => creditForPull liq entry (pull entry)) repaid ∧
    lsum (fun entry => creditForPull liq entry (pull entry)) repaid ≤ usdSum repaid := by
  induction repaid with
  | nil => simp [usdSum]
  | cons entry remaining ih =>
    obtain ⟨_, _, _, positive, usdNonnegative, receiptNonnegative, _⟩ := admitted entry (by simp)
    have head := recvLeg_bounds entry.usd_wad.val entry.amount.val (receiptForPull liq entry (pull entry)).val
      usdNonnegative positive receiptNonnegative
    have tail := ih (fun leg member => admitted leg (by simp [member]))
    change 0 ≤ creditForPull liq entry (pull entry) ∧ creditForPull liq entry (pull entry) ≤ entry.usd_wad.val ∧ _ at head
    simp only [lsum_cons, usdSum_cons]
    omega

/-- The credited USD is at most the planned USD, leg by leg and in total. -/
theorem legRecv_le_planned (liq : aeneas_soroban_shim.Address) (acc : types.Account)
    (repaid : List types.RepayEntry) (hok : ∀ e ∈ repaid, ApplyLegOK acc liq e) :
    0 ≤ lsum (legRecv liq) repaid ∧
    lsum (legRecv liq) repaid ≤ lsum (fun e : types.RepayEntry => e.usd_wad.val) repaid :=
  measuredCreditsBounded liq acc none types.RepayEntry.amount repaid
    (fun entry mem => applyLegacyLeg acc liq entry (hok entry mem))

private theorem returnedFromSpec {α : Type} (computation : Result α) (predicate : α → Prop)
    (verified : computation ⦃ result => predicate result ⦄) :
    ∃ result, computation = ok result ∧ predicate result := by
  cases returned : computation with
  | ret value => exact ⟨value, rfl, (WP.spec_ok value).mp (returned ▸ verified)⟩
  | vis effect continuation => rw [returned] at verified; simp at verified
  | div => rw [returned] at verified; simp at verified

/-- The common Controller path before either liquidation mode consumes the
    seizure list. The batch must succeed before the scaled collateral is
    returned. Its actions use actual measured receipts even for a full-close
    offer, while the credited USD is capped at the planned amount per leg. -/
theorem liquidation_measured_seizures_with_offers_eq (env : Env)
    (liq : aeneas_soroban_shim.Address) (acc : types.Account) (ctx : context.Context)
    (repaid : List types.RepayEntry) (seized : List types.SeizeEntry)
    (offered : Option (List (types.HubAssetKey × Std.I128))) (pull : types.RepayEntry → Std.I128)
    (admitted : ∀ entry ∈ repaid, ApplyLegWithPullOK acc liq offered pull entry)
    (fits : usdSum repaid < 2^127)
    (validSeizures : lsum (fun entry => creditForPull liq entry (pull entry)) repaid < usdSum repaid →
      ∀ entry ∈ seized, SeizeEntryOk entry) :
    ∃ (received : math.fp.Wad) (actions : List types.PoolAction) (permitted : List types.SeizeEntry),
      received.val = lsum (fun entry => creditForPull liq entry (pull entry)) repaid ∧
      0 ≤ received.val ∧ received.val ≤ usdSum repaid ∧
      List.Forall₂ (ActionFromPull liq pull) repaid actions ∧
      (received.val = usdSum repaid → permitted = seized) ∧
      (received.val < usdSum repaid →
        List.Forall₂ (ScaledEntry received.val (usdSum repaid)) seized permitted) ∧
      (do
        let (received', afterAccount, afterContext) ←
          positions.liquidation.apply.apply_liquidation_repayments env liq acc repaid offered ctx
        let planned ← positions.liquidation.math.sum_repaid_usd env repaid
        let permitted' ← positions.liquidation.math.scale_seizures_to_received env seized received' planned
        ok (received', afterAccount, afterContext, permitted')) =
      (do
        let (_, afterAccount, afterContext) ←
          positions.debt_settlement.apply_repay_batch env acc liq events.PositionAction.LiqRepay actions ctx
        ok (received, afterAccount, afterContext, permitted)) := by
  obtain ⟨received, actions, exactReceived, actionList, repayments⟩ :=
    apply_liquidation_repayments_with_offers_eq env liq acc repaid ctx offered pull admitted fits
  obtain ⟨nonnegative, capped⟩ := measuredCreditsBounded liq acc offered pull repaid admitted
  rw [← exactReceived] at nonnegative capped
  obtain ⟨planned, plannedReturns, plannedExact, _⟩ := returnedFromSpec _ _
    (sum_repaid_usd_nonneg env repaid (fun entry mem => (admitted entry mem).usdNonnegative) fits)
  have recognized : received.val < planned.val → ∀ entry ∈ seized, SeizeEntryOk entry := by
    rw [plannedExact, exactReceived]
    exact validSeizures
  obtain ⟨permitted, scaledReturns, full, short⟩ := returnedFromSpec _ _
    (scale_seizures_to_received_spec env seized received planned nonnegative recognized)
  refine ⟨received, actions, permitted, exactReceived, nonnegative, capped, actionList, ?_, ?_, ?_⟩
  · intro exactDelivery
    exact full (.inr (by omega))
  · rw [← plannedExact]
    exact fun under => short ⟨by omega, under⟩
  · rw [repayments, plannedReturns]
    let batch := positions.debt_settlement.apply_repay_batch env acc liq events.PositionAction.LiqRepay actions ctx
    change Std.bind (Std.bind batch (fun result => ok (received, result.2.1, result.2.2))) _ =
      Std.bind batch (fun result => ok (received, result.2.1, result.2.2, permitted))
    rw [Std.bind_assoc]
    simp only [bind_ok, scaledReturns, Std.bind_tc_ok]

/-- After short-delivery scaling, the Credit path applies its ceiling to the
    floored bonus shares. The fee stays within those shares and the receiver
    receives the exact remainder of the scaled seizure. -/
theorem scaled_entry_credit_fee_exact (env : Env) {received planned : Int}
    {entry permitted : types.SeizeEntry} (scaled : ScaledEntry received planned entry permitted)
    (receivedNonnegative : 0 ≤ received) (under : received < planned)
    (amountNonnegative : 0 ≤ entry.amount.val)
    (bonusNonnegative : 0 ≤ entry.bonus_scaled.val)
    (bonusBounded : entry.bonus_scaled.val ≤ entry.scaled_amount.val)
    (feeAdmitted : (entry.liquidation_fees.val : Int) < 10^4) :
    ∃ fee credit : math.fp.Ray,
      positions.liquidation.math.split_seized_shares env
        permitted.scaled_amount permitted.bonus_scaled permitted.liquidation_fees = ok (fee, credit) ∧
      IsCeil (permitted.bonus_scaled.val * entry.liquidation_fees.val) (10^4) fee.val ∧
      fee.val + credit.val = permitted.scaled_amount.val ∧
      0 ≤ fee.val ∧ fee.val ≤ permitted.bonus_scaled.val ∧
      0 ≤ credit.val ∧ credit.val ≤ permitted.scaled_amount.val := by
  have plannedPositive : 0 < planned := by omega
  have ⟨_, _, _, _, _, keepsBonusBound⟩ :=
    scaled.proportional receivedNonnegative under (by omega) amountNonnegative
  have scaledBound := keepsBonusBound bonusBounded
  obtain ⟨_, _, _, unchangedFeeRate, _, bonusFloor, _, _⟩ := scaled
  have scaledNonnegative := IsFloor.nonneg_of plannedPositive bonusFloor
    (mul_nonneg bonusNonnegative receivedNonnegative)
  obtain ⟨result, returns, exactFee, conservation, feeLow, feeHigh, creditLow, creditHigh⟩ :=
    returnedFromSpec _ _ (split_seized_shares_spec env permitted.scaled_amount permitted.bonus_scaled
      permitted.liquidation_fees scaledNonnegative scaledBound (by rw [unchangedFeeRate]; exact feeAdmitted))
  rw [unchangedFeeRate] at exactFee
  exact ⟨result.1, result.2, returns, exactFee, conservation, feeLow, feeHigh, creditLow, creditHigh⟩

/-- **INV-LIQ-03 end to end (under-delivery reduces seizure).** Let `u` be the
USD that `apply_liquidation_repayments` credits (`apply_liquidation_repayments_eq`)
and `planned = Σ usd_wad` the plan's repayment (what `sum_repaid_usd`
returns and `NormalizedRepaymentPlan::validate` requires to equal
`repay_usd`). Then `u ≤ planned`, and `scale_seizures_to_received(seized, u,
planned)` returns the planned seizures unchanged when everything arrived and
otherwise floors every entry by `u / planned` (`ScaledEntry`: shares, bonus
shares, amount and fee each at most their planned value and proportional to
`u / planned`). -/
theorem underdelivery_scales_seizures (env : Env) (liq : aeneas_soroban_shim.Address)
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
  refine ⟨by rw [hu, hp]; exact hle, ?_⟩
  apply WP.spec_mono (scale_seizures_to_received_spec env seized u planned (by rw [hu]; exact h0) hent)
  rintro out ⟨h1, h2⟩
  refine ⟨fun h => h1 (Or.inr h), fun h => h2 ⟨by omega, h⟩⟩

/-! ## The seizure budget of `calculate_seized_collateral` (INV-LIQ-02) -/

/-- `Bps::to_wad` is exact for a non-negative rate: `b · 10^14`. -/
theorem liq_bps_to_wad_val (env : Env) (b : math.fp.Bps) (hb : 0 ≤ b.val) (hbB : b.val ≤ 10^4) :
    math.fp.Bps.to_wad b env ⦃ w => w.val = b.val * 10^14 ⦄ := by
  unfold math.fp.Bps.to_wad
  have hW : (constants.production.shared.WAD : Std.I128).val = 10^18 := WAD_val
  have hB : (constants.production.shared.BPS : Std.I128).val = 10^4 := BPS_val
  have hex : IsHalfUp (b.val * 10^18) (10^4) (b.val * 10^14) := by
    have := IsHalfUp.mul_self (b.val * 10^14) (10^4) (by norm_num)
    rw [show b.val * 10^14 * 10^4 = b.val * 10^18 by ring] at this; exact this
  step with mul_div_half_up_spec env b constants.production.shared.WAD constants.production.shared.BPS
    hb (by rw [hW]; norm_num) (by rw [hB]; norm_num) ⟨b.val * 10^14, by rw [hW, hB]; exact hex,
      by nlinarith⟩ as ⟨w, hw⟩
  rw [hW, hB] at hw
  exact IsHalfUp.unique (by norm_num) hw hex

/-- **The seizure budget is the repayment times `1 + bonus`, rounded half
up.** The first three steps of `calculate_seized_collateral`
(`one_plus_bonus = WAD + bonus.to_wad()`,
`total_seizure_usd = repay_usd.mul(one_plus_bonus)`) compute
`hu(repay · (BPS + bonus) / BPS)` for every non-negative repayment and bonus
`≤ 100%` whose result fits `i128`. Half-up means the budget can exceed the
exact `repay · (1 + bonus)` by up to half a WAD unit (`10^-18` USD), see
`seizure_budget_exceeds_exact`. -/
theorem seizure_budget_spec (env : Env) (repay : math.fp.Wad) (bonus : math.fp.Bps)
    (hr : 0 ≤ repay.val) (hb : 0 ≤ bonus.val) (hbB : bonus.val ≤ 10^4)
    (hfit : huD (repay.val * (10^4 + bonus.val)) (10^4) < 2^127) :
    (do
      let w ← math.fp.Bps.to_wad bonus env
      let opb ← math.fp.Wad.checked_add math.fp.Wad.ONE env w
      math.fp.Wad.mul repay env opb) ⦃ t =>
        IsHalfUp (repay.val * (10^4 + bonus.val)) (10^4) t.val ∧
        t.val = huD (repay.val * (10^4 + bonus.val)) (10^4) ⦄ := by
  have hW : (constants.production.shared.WAD : Std.I128).val = 10^18 := WAD_val
  step with liq_bps_to_wad_val env bonus hb hbB as ⟨w, hw⟩
  unfold math.fp.Wad.checked_add
  have hone : (math.fp.Wad.ONE : Std.I128).val = 10^18 := by unfold math.fp.Wad.ONE; exact hW
  step with checked_add_raw_spec env math.fp.Wad.ONE w (by rw [hone, hw]; constructor <;> nlinarith)
    as ⟨o, ho⟩
  unfold math.fp.Wad.mul
  have ho' : o.val = (10^4 + bonus.val) * 10^14 := by rw [ho, hone, hw]; ring
  obtain ⟨q, hq⟩ := IsHalfUp.exists (repay.val * o.val) (10^18) (by norm_num)
  have hconv : ∀ x, IsHalfUp (repay.val * o.val) (10^18) x ↔
      IsHalfUp (repay.val * (10^4 + bonus.val)) (10^4) x := by
    intro x; rw [ho']; unfold IsHalfUp; constructor <;> rintro ⟨h1, h2⟩ <;> constructor <;> nlinarith
  have hqe : q = huD (repay.val * (10^4 + bonus.val)) (10^4) :=
    isHalfUp_eq (by norm_num) ((hconv q).mp hq)
  step with mul_div_half_up_spec env repay o constants.production.shared.WAD hr
    (by rw [ho']; nlinarith) (by rw [hW]; norm_num) ⟨q, by rw [hW]; exact hq, by rw [hqe]; exact hfit⟩
    as ⟨t, ht⟩
  rw [hW] at ht
  have := (hconv t.val).mp ht
  exact ⟨this, isHalfUp_eq (by norm_num) this⟩

/-- **Concrete case: the budget exceeds the exact product.** With
`repay_usd = 10` (WAD units, `10^-17` USD) and a 5% bonus, the exact budget is
`10.5` units; the code budgets `hu(10.5) = 11`. The excess is below one
`10^-18` USD unit per liquidation and is then distributed pro rata, so it is
economically irrelevant, but the budget is not rounded in the protocol's
favour. -/
theorem seizure_budget_exceeds_exact :
    huD (10 * (10^4 + 500)) (10^4) = 11 ∧ 11 * 10^4 > 10 * (10^4 + 500) := by
  unfold huD; norm_num

end ControllerAeneas.Proofs
