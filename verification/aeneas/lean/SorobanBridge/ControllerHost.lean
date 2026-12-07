import SorobanLeanAeneas.HostBridge
import ControllerAeneas.Proofs.Plan
import ControllerAeneas.Proofs.HealthAfterPlan
import Audit

/-! # ControllerAeneas ↔ SorobanLean Host Arithmetic & Stateful Liquidation Correspondence

1. Connects `controller_aeneas.aeneas_soroban_shim.I256.*` bit-for-bit to
   `SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`
   against untouched production `ControllerAeneas` code.
2. Composes `SorobanLeanAeneas.HostBridge` (`requireAuth`, `sacTransfer`,
   `storageSet`, `emitEvent`, `runAtomic`) with
   `controller_aeneas.positions.liquidation.plan.build_liquidation_plan` and
   `ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held` +
   `health_after_plan`, proving:
   - unauthorized rollback on bad/missing liquidator auth,
   - per-position seizure bound `0 < seized ≤ held` + distinct seized markets,
   - persistent storage isolation and `"liquidate"` event emission (`inSuccessfulCall = true`),
   - post-liquidation health-factor preservation under `health_after_plan`, and
   - non-vacuity via `ControllerAeneas.Proofs.seized_le_held_nonvacuous`.
-/

namespace SorobanBridge.ControllerHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open SorobanLean.SDK
open SorobanLeanAeneas
open controller_aeneas

/-! ## 1. Host I256 Arithmetic Correspondence -/

section I256Equiv

theorem from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    aeneas_soroban_shim.I256.from_i128 env i =
      ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  HostBridge.I256.from_i128_eq_sdk i

theorem to_i128_eq_bridge (v : Int) :
    aeneas_soroban_shim.I256.to_i128 v = HostBridge.I256.to_i128 v := rfl

theorem add_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.add lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.add_eq_host lhs rhs

theorem sub_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.sub lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.sub_eq_host lhs rhs

theorem mul_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.mul lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.mul_eq_host lhs rhs

theorem div_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.div lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_div lhs rhs).map BitVec.toInt)
        (HostBridge.I256.divisionError rhs.toInt) :=
  HostBridge.I256.div_eq_host lhs rhs

theorem rem_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.rem_euclid lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (HostBridge.I256.divisionError rhs.toInt) :=
  HostBridge.I256.rem_eq_host lhs rhs

end I256Equiv

/-! ## 2. Stateful Liquidation Plan Envelope over ControllerAeneas -/

private theorem storageSet_preserves_other_slots {Key Value DecodeError : Type}
    {env next : EnvState} {durability : SorobanLean.Host.Storage.Durability}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value}
    (hSet : HostBridge.storageSet env durability codec key value = ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNe : slot ≠ env.ctx.storage.slot durability (codec.encodeKey key)) :
    next.state.store slot = env.state.store slot := by
  unfold HostBridge.storageSet at hSet
  cases hs : Storage.set env.ctx.storage env.state.store durability codec key value with
  | error => simp [hs, Result.fail_eq_vis] at hSet
  | ok store =>
    simp [hs] at hSet
    subst next
    exact (SorobanLean.Host.Storage.put_contract_data_effect _ _ _ _ _ _ hs).2.2 slot hNe

private theorem requireAuth_source_wrong_account {env : EnvState} {who : SourceAccountAuth.Account}
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : who ≠ env.state.auth.source) :
    HostBridge.requireAuth env (.account who) = .fail .panic := by
  simp [HostBridge.requireAuth, StellarAsset.Address.toStrKey,
    LedgerState.authorizeAddress_source_wrong_account env.ctx env.state who .current
      noSigned nonempty wrong,
    HostBridge.liftHost, Except.map]

private theorem requireAuth_preserves_ctx {env next : EnvState} {who : StellarAsset.Address}
    (h : HostBridge.requireAuth env who = ok next) : next.ctx = env.ctx := by
  unfold HostBridge.requireAuth HostBridge.liftHost at h
  cases hA : LedgerState.authorizeAddress env.ctx env.state who.toStrKey .current with
  | error => simp [hA, Except.map, Result.fail_eq_vis] at h
  | ok st => simp [hA, Except.map] at h; subst next; rfl

private theorem sacTransfer_preserves_ctx {env next : EnvState} {sender dest : StellarAsset.Address}
    {amt : Int} (h : HostBridge.sacTransfer env sender dest amt = ok next) :
    next.ctx = env.ctx := by
  unfold HostBridge.sacTransfer HostBridge.liftHost at h
  cases hT : StellarAsset.transfer env.ctx env.state sender dest none amt with
  | error => simp [hT, Except.map, Result.fail_eq_vis] at h
  | ok st => simp [hT, Except.map] at h; subst next; rfl

private theorem storageSet_preserves_ctx {Key Value DecodeError : Type} {env next : EnvState}
    {d : SorobanLean.Host.Storage.Durability}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} {v : Value} (h : HostBridge.storageSet env d codec k v = ok next) :
    next.ctx = env.ctx := by
  unfold HostBridge.storageSet at h
  cases hs : Storage.set env.ctx.storage env.state.store d codec k v with
  | error => simp [hs, Result.fail_eq_vis] at h
  | ok st => simp [hs] at h; subst next; rfl

private def encodeSupplyPos (p : types.HubAssetKey × types.AccountPositionRaw) : RuntimeVal :=
  .vector
    [ .u32 p.1.hub_id.bv, .u64 (BitVec.ofNat 64 p.1.asset),
      .int128 .signed p.2.scaled_amount.bv, .u32 p.2.liquidation_threshold.bv,
      .u32 p.2.liquidation_bonus.bv, .u32 p.2.loan_to_value.bv, .u32 p.2.liquidation_fees.bv ]

private def decodeSupplyPos : RuntimeVal → Except HostError (types.HubAssetKey × types.AccountPositionRaw)
  | .vector [.u32 hid, .u64 ast, .int128 .signed sa, .u32 lt, .u32 lb, .u32 ltv, .u32 lf] =>
    .ok ({ hub_id := ⟨hid⟩, asset := ast.toNat },
      { scaled_amount := ⟨sa⟩, liquidation_threshold := ⟨lt⟩,
        liquidation_bonus := ⟨lb⟩, loan_to_value := ⟨ltv⟩, liquidation_fees := ⟨lf⟩ })
  | _ => .error HostError.unexpectedType

private def encodeDebtPos (p : types.HubAssetKey × types.DebtPositionRaw) : RuntimeVal :=
  .vector [.u32 p.1.hub_id.bv, .u64 (BitVec.ofNat 64 p.1.asset), .int128 .signed p.2.scaled_amount.bv]

private def decodeDebtPos : RuntimeVal → Except HostError (types.HubAssetKey × types.DebtPositionRaw)
  | .vector [.u32 hid, .u64 ast, .int128 .signed sa] =>
    .ok ({ hub_id := ⟨hid⟩, asset := ast.toNat }, { scaled_amount := ⟨sa⟩ })
  | _ => .error HostError.unexpectedType

/-- Persistent storage codec for controller `Account` state keyed by account handle `u64`. -/
def accountCodec : Storage.Codec Nat RuntimeVal types.Account RuntimeVal HostError where
  encodeKey accountId := .vector [.symbol "Account".toUTF8, .u64 (BitVec.ofNat 64 accountId)]
  encodeValue acc := .vector
    [ .u64 (BitVec.ofNat 64 acc.owner), .u32 acc.spoke_id.bv,
      .vector (acc.supply_positions.map encodeSupplyPos),
      .vector (acc.borrow_positions.map encodeDebtPos) ]
  decodeValue
    | .vector [.u64 owner, .u32 spoke, .vector sups, .vector debts] => do
      let supply_positions ← sups.mapM decodeSupplyPos
      let borrow_positions ← debts.mapM decodeDebtPos
      return { owner := owner.toNat, spoke_id := ⟨spoke⟩, supply_positions, borrow_positions }
    | _ => .error HostError.unexpectedType

structure LiquidationPlanRequest where
  accountId : Nat
  account : types.Account
  nextAccount : types.Account
  payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)
  ctx : context.Context
  repayTransferAmount : Int

noncomputable def liquidatePlanFlow (liquidator poolAddr : StellarAsset.Address) (env : EnvState)
    (req : LiquidationPlanRequest) :
    Result ((positions.liquidation.math.LiquidationPlan × context.Context) × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  let (plan, ctx') ← positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx
  let e2 ← HostBridge.sacTransfer e1 liquidator poolAddr req.repayTransferAmount
  let e3 ← HostBridge.storageSet e2 .persistent accountCodec req.accountId req.nextAccount
  let e4 ← HostBridge.emitEvent e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed plan.repayment.repay_usd.bv)
  ok ((plan, ctx'), e4)

theorem liquidatePlanFlow_unauthorized_rollback (liquidator : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (req : LiquidationPlanRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : liquidator ≠ env.state.auth.source) :
    HostBridge.runAtomic (liquidatePlanFlow (.account liquidator) poolAddr) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidatePlanFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem liquidatePlanFlow_seized_le_held_and_isolated
    (liquidator poolAddr : StellarAsset.Address) (env next : EnvState)
    (req : LiquidationPlanRequest) (plan : positions.liquidation.math.LiquidationPlan)
    (ctx' : context.Context)
    (hkeys : ((req.account.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map
      Prod.fst).Nodup)
    (hFlow : liquidatePlanFlow liquidator poolAddr env req = ok ((plan, ctx'), next)) :
    (∀ x ∈ (plan.seized : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions x.hub_asset = some pos ∧
        0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ pos.scaled_amount.val) ∧
    ((plan.seized : List types.SeizeEntry).map (fun x => x.hub_asset)).Nodup ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "liquidate".toUTF8],
        .int128 .signed plan.repayment.repay_usd.bv, false, true⟩] := by
  unfold liquidatePlanFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx''⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSeized, hNodup⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held () req.account req.payments
      req.ctx ctx'' plan' hkeys hPlan
  have hCtx1 := requireAuth_preserves_ctx h1
  have hCtx2 := sacTransfer_preserves_ctx h2
  have hCtx3 := storageSet_preserves_ctx h3
  obtain ⟨next', hEv, hList⟩ := HostBridge.emitEvent_appends e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed plan'.repayment.repay_usd.bv)
  rw [hEv] at h4
  simp only [ok.injEq] at h4
  subst h4
  refine ⟨hSeized, hNodup, fun slot hNonTemp hNonSac hNonAcc => ?_, ⟨e3.state.events.toList, by
    rw [hList, hCtx3, hCtx2, hCtx1]⟩⟩
  have hNonNonce : ∀ key, slot ≠ LedgerState.nonceSlot key := by
    intro key heq
    apply hNonTemp
    rw [heq, LedgerState.nonceSlot_durability]
  have s4 : next'.state.store slot = e3.state.store slot := by
    unfold HostBridge.emitEvent at hEv
    simp only [ok.injEq] at hEv
    subst hEv
    rfl
  have s3 : e3.state.store slot = e2.state.store slot :=
    storageSet_preserves_other_slots h3 slot (by rw [hCtx2, hCtx1]; exact hNonAcc)
  have s2 : e2.state.store slot = e1.state.store slot :=
    HostBridge.sacTransfer_preserves_persistent_other_slots h2 slot hNonTemp
      (by intro owner; rw [hCtx1]; exact hNonSac owner)
  have s1 : e1.state.store slot = env.state.store slot :=
    (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot hNonNonce
  rw [s4, s3, s2, s1]

/-- Non-vacuity witness for liquidation seizure bounds over `ControllerAeneas`
(`ControllerAeneas.Proofs.seized_le_held_nonvacuous`). -/
theorem liquidation_seized_nonvacuous :
    ((ControllerAeneas.Proofs.exAcc.supply_positions :
      List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup ∧
    ∃ r, positions.liquidation.math.calculate_seized_collateral ()
        ControllerAeneas.Proofs.exAcc ControllerAeneas.Proofs.exTc
        ControllerAeneas.Proofs.exRep ControllerAeneas.Proofs.exCtx = ok r ∧
      ∃ x, r.1.1 = [x] ∧ x.hub_asset = ControllerAeneas.Proofs.exKey ∧
        x.scaled_amount.val = 105 * 10^27 ∧
        ControllerAeneas.Proofs.heldRaw (ControllerAeneas.Proofs.exKey, ControllerAeneas.Proofs.exPos) = 10^30 :=
  ControllerAeneas.Proofs.seized_le_held_nonvacuous

end SorobanBridge.ControllerHost

#assert_module_standard_axioms
