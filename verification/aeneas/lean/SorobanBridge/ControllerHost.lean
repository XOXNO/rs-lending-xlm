import SorobanLeanAeneas.HostBridge
import ControllerAeneas.Proofs.Plan
import ControllerAeneas.Proofs.HealthAfterPlan
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.Validate
import Audit

/-! # ControllerAeneas ↔ SorobanLean Host Arithmetic & Full Liquidation Invariant Chain

1. Connects `controller_aeneas.aeneas_soroban_shim.I256.*` bit-for-bit to
   `SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`
   against untouched production `ControllerAeneas` code.
2. Proves SAC token balance conservation (`liquidator_bal' + pool_bal' = liquidator_bal + pool_bal`)
   directly over `SorobanLeanAeneas.HostBridge.sacTransfer` (contract-to-contract with existing or
   fresh pool balance, self-transfer, and classic account-to-contract) together with third-party
   balance isolation and `accountCodec` storage disjointness & round-trip decoding.
3. Composes `SorobanLeanAeneas.HostBridge` (`requireAuth`, `sacTransfer`, `storageSet`,
   `emitEvent`, `runAtomic`) with the Aeneas-extracted controller liquidation pipeline
   (`LiquidationCurve::from_config`, `normalize_repayment_plan`, `build_liquidation_plan`,
   `LiquidationPlan::validate`, `apply_liquidation_repayments`, `scale_seizures_to_received`,
   `calculate_account_risk_totals`, `check_bad_debt_after_liquidation`), establishing the full
   liquidation invariant chain:
   - Repayment conservation (`normalize_repayment_plan`: `kept + refunded = offered`,
     `NormalizedRepaymentPlan::validate`),
   - Per-position seizure cap & validation (`build_liquidation_plan`: `0 < seized ≤ held`,
     `INV-LIQ-02`, distinct seized markets `Nodup`, `LiquidationPlan::validate`, `SeizeEntryValid`),
   - Underdelivery proportional scaling (`underdelivery_scales_seizures`, `INV-LIQ-03`,
     preserving `0 ≤ scaled_seized ≤ held` and `Nodup`),
   - Post-liquidation health-factor preservation (`health_after_executed_plan`),
   - Bad-debt socialization threshold (`check_bad_debt_after_liquidation`, `INV-LIQ-04`),
   - SAC balance conservation + persistent storage slot isolation + `"liquidate"` event integrity
     (`inSuccessfulCall = true`) + unauthorized & failed-plan atomic rollback, and
   - Concrete non-vacuity witnesses for both host SAC/storage transitions and controller arithmetic.
-/

namespace SorobanBridge.ControllerHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open SorobanLean.SDK
open SorobanLeanAeneas
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 4000000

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

/-! ## 2. Host Bridge Helpers, Account Codec & SAC Balance Conservation -/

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

private theorem sacTransfer_elim {env next : EnvState}
    {sender dest : StellarAsset.Address} {amt : Int}
    (h : HostBridge.sacTransfer env sender dest amt = ok next) :
    next.ctx = env.ctx ∧ 0 ≤ amt ∧
    ∃ checked live spent received events,
      StellarAsset.authorize env.state sender (some env.ctx) = .ok checked ∧
      StellarAsset.extend env.ctx checked = .ok live ∧
      StellarAsset.spend env.ctx live sender amt = .ok spent ∧
      StellarAsset.receive env.ctx spent dest amt = .ok received ∧
      StellarAsset.transferEvent env.ctx received sender dest none amt = .ok events ∧
      next.state = { received with events } := by
  unfold HostBridge.sacTransfer HostBridge.liftHost at h
  cases hT : StellarAsset.transfer env.ctx env.state sender dest none amt with
  | error => simp [hT, Except.map, Result.fail_eq_vis] at h
  | ok st =>
    simp [hT, Except.map] at h
    subst next
    unfold StellarAsset.transfer at hT
    split at hT
    · simp [Bind.bind, Except.bind, throw, throwThe, MonadExceptOf.throw] at hT
    · rename_i hNotNeg
      obtain ⟨checked, hAuth, hT⟩ := SacContractBalance.successfulBind hT
      obtain ⟨live, hExt, hT⟩ := SacContractBalance.successfulBind hT
      obtain ⟨spent, hSpend, hT⟩ := SacContractBalance.successfulBind hT
      obtain ⟨received, hRec, hT⟩ := SacContractBalance.successfulBind hT
      obtain ⟨events, hEv, hDone⟩ := SacContractBalance.successfulBind hT
      cases hDone
      exact ⟨rfl, Int.not_lt.mp hNotNeg, checked, live, spent, received, events,
        hAuth, hExt, hSpend, hRec, hEv, rfl⟩

private theorem sac_extend_preserves_store_and_classic {ctx : LedgerState.Context}
    {before after : LedgerState.State}
    (hExt : StellarAsset.extend ctx before = .ok after) :
    after.store = before.store ∧ after.classic = before.classic := by
  unfold StellarAsset.extend at hExt
  obtain ⟨_, _, hDone⟩ := SacContractBalance.successfulBind hExt
  cases hDone
  exact ⟨rfl, rfl⟩

private theorem sac_read_of_same_slot {ctx : LedgerState.StorageContext}
    {store₁ store₂ : LedgerState.Store} {owner : Auth.ContractId}
    {val : Option SacContractBalance.BalanceValue}
    (hSame : store₂ (ctx.slot .persistent (SacContractBalance.key owner)) =
      store₁ (ctx.slot .persistent (SacContractBalance.key owner)))
    (hRead : SacContractBalance.read ctx store₁ owner = .ok val) :
    SacContractBalance.read ctx store₂ owner = .ok val := by
  unfold SacContractBalance.read SacContractBalance.readRaw SacContractBalance.readLedgerSlot at hRead ⊢
  simpa [SorobanLean.Host.Storage.valueAt, hSame] using hRead

private theorem sac_read_of_valueAt_encode {ctx : LedgerState.StorageContext}
    {store₁ store₂ : LedgerState.Store} {owner : Auth.ContractId}
    {oldOpt : Option SacContractBalance.BalanceValue} {newVal : SacContractBalance.BalanceValue}
    (hOld : SacContractBalance.read ctx store₁ owner = .ok oldOpt)
    (hVal : SorobanLean.Host.Storage.valueAt store₂
      (ctx.slot .persistent (SacContractBalance.key owner)) =
      some (SacContractBalance.encode newVal))
    (hFits : SacContractBalance.Fits newVal.amount) :
    SacContractBalance.read ctx store₂ owner = .ok (some newVal) := by
  unfold SacContractBalance.read SacContractBalance.readRaw SacContractBalance.readLedgerSlot at hOld ⊢
  obtain ⟨_, hRaw, _⟩ := SacContractBalance.successfulBind hOld
  obtain ⟨⟨⟩, hEnf, _⟩ := SacContractBalance.successfulBind hRaw
  simp [hEnf, hVal, SacContractBalance.decode_encode newVal hFits,
    Bind.bind, Except.bind, Pure.pure, Except.pure, Option.mapM, Functor.map, Except.map]

private theorem sac_receive_missing_exists {ctx : LedgerState.StorageContext}
    {time : SorobanLean.Host.Storage.LedgerTime} {store next : LedgerState.Store}
    {owner : Auth.ContractId} {amount : Int}
    {authRequired clawbackEnabled : SacContractBalance.IssuerFlag}
    (missing : SacContractBalance.read ctx store owner = .ok none)
    (allowed : authRequired () = .ok false)
    (success : SacContractBalance.receive ctx time store owner amount authRequired clawbackEnabled =
      .ok next) :
    ∃ flag : Bool,
      SacContractBalance.Fits amount ∧
      SorobanLean.Host.Storage.valueAt next (ctx.slot .persistent (SacContractBalance.key owner)) =
        some (SacContractBalance.encode ⟨amount, true, flag⟩) ∧
      ∀ other, other ≠ ctx.slot .persistent (SacContractBalance.key owner) →
        next other = store other := by
  have hOrig := success
  unfold SacContractBalance.receive at success
  obtain ⟨_, _, success⟩ := SacContractBalance.successfulBind success
  obtain ⟨opt, hOpt, success⟩ := SacContractBalance.successfulBind success
  rw [missing, Except.ok.injEq] at hOpt
  subst hOpt
  obtain ⟨val, hVal, _⟩ := SacContractBalance.successfulBind success
  obtain ⟨flag, hClaw, _⟩ := SacContractBalance.map_eq_ok hVal
  exact ⟨flag, SacContractBalance.receive_missing_effect ctx time store next owner amount
    authRequired clawbackEnabled flag missing allowed hClaw hOrig⟩

/-- **SAC contract-to-contract balance conservation.** On any successful `HostBridge.sacTransfer`
of `amt` between distinct contract addresses `lId ≠ pId` holding SAC balance entries `lBefore`
and `pBefore`, `0 ≤ amt ≤ lBefore.amount`, `lAfter.amount = lBefore.amount - amt`,
`pAfter.amount = pBefore.amount + amt`, so
`lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount`,
and every third contract `other ∉ {lId, pId}` has its SAC balance slot untouched. -/
theorem sacTransfer_contract_to_contract_conserves_balance
    {env next : EnvState} {lId pId : Auth.ContractId} {amt : Int}
    {lBefore pBefore : SacContractBalance.BalanceValue}
    (hNe : lId ≠ pId)
    (hTransfer : HostBridge.sacTransfer env (.contract lId) (.contract pId) amt = ok next)
    (hReadL : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lBefore))
    (hReadP : SacContractBalance.read env.ctx.storage env.state.store pId = .ok (some pBefore)) :
    0 ≤ amt ∧ amt ≤ lBefore.amount ∧
    (∃ lAfter pAfter : SacContractBalance.BalanceValue,
      SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
      SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
      lAfter.amount = lBefore.amount - amt ∧
      pAfter.amount = pBefore.amount + amt ∧
      lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount) ∧
    (∀ other : Auth.ContractId, other ≠ lId → other ≠ pId →
      next.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other))) := by
  obtain ⟨hCtx, hAmt0, checked, live, spent, received, events,
    hAuth, hExt, hSpend, hRec, -, hNextSt⟩ := sacTransfer_elim hTransfer
  have hNonTemp : ∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → live.store slot = env.state.store slot := by
    intro slot hDur
    rw [(sac_extend_preserves_store_and_classic hExt).1]
    exact StellarAsset.authorize_preserves_non_nonce_slots hAuth slot fun key heq =>
      hDur (heq ▸ LedgerState.nonceSlot_durability key)
  have hReadL_live : SacContractBalance.read env.ctx.storage live.store lId = .ok (some lBefore) :=
    sac_read_of_same_slot (hNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])) hReadL
  have hReadP_live : SacContractBalance.read env.ctx.storage live.store pId = .ok (some pBefore) :=
    sac_read_of_same_slot (hNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])) hReadP
  unfold StellarAsset.spend at hSpend
  obtain ⟨spentStore, hSpendSt, hSpentEq⟩ := SacContractBalance.map_eq_ok hSpend
  subst hSpentEq
  obtain ⟨-, hAmtLe, hFitsL, hValL, hOtherL⟩ :=
    SacContractBalance.spend_existing_effect _ _ _ _ _ _ _ _ hReadL_live hSpendSt
  have hSlotNeLP : env.ctx.storage.slot .persistent (SacContractBalance.key pId) ≠
      env.ctx.storage.slot .persistent (SacContractBalance.key lId) := by
    intro hEq
    have hKeyEq : SacContractBalance.key pId = SacContractBalance.key lId := by
      simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) hEq
    exact hNe (SacContractBalance.key_injective hKeyEq).symm
  have hReadP_spent : SacContractBalance.read env.ctx.storage spentStore pId = .ok (some pBefore) :=
    sac_read_of_same_slot (hOtherL _ hSlotNeLP) hReadP_live
  unfold StellarAsset.receive at hRec
  obtain ⟨recStore, hRecSt, hRecEq⟩ := SacContractBalance.map_eq_ok hRec
  subst hRecEq
  have hStoreNext : next.state.store = recStore := by rw [hNextSt]
  obtain ⟨-, hFitsP, hValP, hOtherP⟩ :=
    SacContractBalance.receive_existing_effect _ _ _ _ _ _ _ _ _ hReadP_spent hRecSt
  have hValL_rec : SorobanLean.Host.Storage.valueAt recStore
      (env.ctx.storage.slot .persistent (SacContractBalance.key lId)) =
      some (SacContractBalance.encode { lBefore with amount := lBefore.amount - amt }) := by
    simpa [SorobanLean.Host.Storage.valueAt, hOtherP _ hSlotNeLP.symm] using hValL
  refine ⟨hAmt0, hAmtLe,
    ⟨{ lBefore with amount := lBefore.amount - amt },
     { pBefore with amount := pBefore.amount + amt }, ?_, ?_, rfl, rfl, by dsimp only; omega⟩, ?_⟩
  · rw [hCtx, hStoreNext]
    exact sac_read_of_valueAt_encode hReadL hValL_rec hFitsL
  · rw [hCtx, hStoreNext]
    exact sac_read_of_valueAt_encode hReadP hValP hFitsP
  · intro other hNeL hNeP
    rw [hStoreNext]
    have hSlotNeP : env.ctx.storage.slot .persistent (SacContractBalance.key other) ≠
        env.ctx.storage.slot .persistent (SacContractBalance.key pId) := by
      intro hEq
      have hKey : SacContractBalance.key other = SacContractBalance.key pId := by
        simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) hEq
      exact hNeP (SacContractBalance.key_injective hKey)
    have hSlotNeL : env.ctx.storage.slot .persistent (SacContractBalance.key other) ≠
        env.ctx.storage.slot .persistent (SacContractBalance.key lId) := by
      intro hEq
      have hKey : SacContractBalance.key other = SacContractBalance.key lId := by
        simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) hEq
      exact hNeL (SacContractBalance.key_injective hKey)
    rw [hOtherP _ hSlotNeP, hOtherL _ hSlotNeL,
      hNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])]

/-- **SAC contract-to-fresh-pool balance conservation.** Companion theorem when the recipient
contract starts with no balance entry (`none`, balance `0`) and the asset does not require
explicit authorization (`authRequired = false`). -/
theorem sacTransfer_contract_to_fresh_pool_conserves_balance
    {env next : EnvState} {lId pId : Auth.ContractId} {amt : Int}
    {lBefore : SacContractBalance.BalanceValue} {asset : ContractId.Asset}
    (hNe : lId ≠ pId)
    (hTransfer : HostBridge.sacTransfer env (.contract lId) (.contract pId) amt = ok next)
    (hReadL : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lBefore))
    (hReadP : SacContractBalance.read env.ctx.storage env.state.store pId = .ok none)
    (hAsset : SacMetadata.asset env.ctx.storage env.state.store = .ok asset)
    (hNotAuthReq : SacClassic.authRequired (StellarAsset.classicContext env.ctx) asset
      env.state.classic = .ok false) :
    0 ≤ amt ∧ amt ≤ lBefore.amount ∧
    ∃ lAfter pAfter : SacContractBalance.BalanceValue,
      SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
      SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
      lAfter.amount = lBefore.amount - amt ∧
      pAfter.amount = amt ∧
      lAfter.amount + pAfter.amount = lBefore.amount := by
  obtain ⟨hCtx, hAmt0, checked, live, spent, received, events,
    hAuth, hExt, hSpend, hRec, -, hNextSt⟩ := sacTransfer_elim hTransfer
  have hNonTemp : ∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → live.store slot = env.state.store slot := by
    intro slot hDur
    rw [(sac_extend_preserves_store_and_classic hExt).1]
    exact StellarAsset.authorize_preserves_non_nonce_slots hAuth slot fun key heq =>
      hDur (heq ▸ LedgerState.nonceSlot_durability key)
  have hClassicLive : live.classic = env.state.classic := by
    rw [(sac_extend_preserves_store_and_classic hExt).2]
    exact (LedgerState.authorizeAddressOpt_default_preserves hAuth).1
  have hReadL_live : SacContractBalance.read env.ctx.storage live.store lId = .ok (some lBefore) :=
    sac_read_of_same_slot (hNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])) hReadL
  have hReadP_live : SacContractBalance.read env.ctx.storage live.store pId = .ok none :=
    sac_read_of_same_slot (hNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])) hReadP
  unfold StellarAsset.spend at hSpend
  obtain ⟨spentStore, hSpendSt, hSpentEq⟩ := SacContractBalance.map_eq_ok hSpend
  subst hSpentEq
  obtain ⟨-, hAmtLe, hFitsL, hValL, hOtherL⟩ :=
    SacContractBalance.spend_existing_effect _ _ _ _ _ _ _ _ hReadL_live hSpendSt
  have hSlotNeLP : env.ctx.storage.slot .persistent (SacContractBalance.key pId) ≠
      env.ctx.storage.slot .persistent (SacContractBalance.key lId) := by
    intro hEq
    have hKeyEq : SacContractBalance.key pId = SacContractBalance.key lId := by
      simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) hEq
    exact hNe (SacContractBalance.key_injective hKeyEq).symm
  have hReadP_spent : SacContractBalance.read env.ctx.storage spentStore pId = .ok none :=
    sac_read_of_same_slot (hOtherL _ hSlotNeLP) hReadP_live
  have hAssetSlot : spentStore (env.ctx.storage.slot .instance SacMetadata.assetKey) =
      env.state.store (env.ctx.storage.slot .instance SacMetadata.assetKey) := by
    rw [hOtherL _ (by simp [SorobanLean.Host.Storage.Context.slot]),
      hNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])]
  have hAssetSpent : SacMetadata.asset env.ctx.storage spentStore = .ok asset := by
    simpa [SacMetadata.asset, SacMetadata.read, SorobanLean.Host.Storage.getContractData,
      SorobanLean.Host.Storage.valueAt, hAssetSlot] using hAsset
  unfold StellarAsset.receive at hRec
  obtain ⟨recStore, hRecSt, hRecEq⟩ := SacContractBalance.map_eq_ok hRec
  subst hRecEq
  have hStoreNext : next.state.store = recStore := by rw [hNextSt]
  have hAllowed : (fun _ : Unit => (SacMetadata.asset env.ctx.storage spentStore).bind fun a =>
      SacClassic.authRequired (StellarAsset.classicContext env.ctx) a live.classic) () = .ok false := by
    simp [hAssetSpent, hClassicLive, hNotAuthReq, Except.bind]
  obtain ⟨flag, hFitsP, hValP, hOtherP⟩ :=
    sac_receive_missing_exists hReadP_spent hAllowed hRecSt
  have hValL_rec : SorobanLean.Host.Storage.valueAt recStore
      (env.ctx.storage.slot .persistent (SacContractBalance.key lId)) =
      some (SacContractBalance.encode { lBefore with amount := lBefore.amount - amt }) := by
    simpa [SorobanLean.Host.Storage.valueAt, hOtherP _ hSlotNeLP.symm] using hValL
  refine ⟨hAmt0, hAmtLe, { lBefore with amount := lBefore.amount - amt }, ⟨amt, true, flag⟩,
    ?_, ?_, rfl, rfl, by dsimp only; omega⟩
  · rw [hCtx, hStoreNext]
    exact sac_read_of_valueAt_encode hReadL hValL_rec hFitsL
  · rw [hCtx, hStoreNext]
    exact sac_read_of_valueAt_encode hReadP hValP hFitsP

/-- **SAC self-transfer balance conservation.** Transferring from an address to itself preserves
its balance and non-negativity. -/
theorem sacTransfer_self_preserves_balance {env next : EnvState}
    {who : StellarAsset.Address} {amt before : Int}
    (hTransfer : HostBridge.sacTransfer env who who amt = ok next)
    (hBefore : StellarAsset.rawBalance env.ctx env.state who = .ok (before, env.state)) :
    0 ≤ amt ∧ 0 ≤ before ∧
      ∃ afterState, StellarAsset.rawBalance next.ctx next.state who = .ok (before, afterState) := by
  unfold HostBridge.sacTransfer HostBridge.liftHost at hTransfer
  cases hT : StellarAsset.transfer env.ctx env.state who who none amt with
  | error => simp [hT, Except.map, Result.fail_eq_vis] at hTransfer
  | ok st =>
    simp [hT, Except.map] at hTransfer
    subst next
    exact StellarAsset.transfer_self_preserves_balance hT hBefore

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

/-- Controller `Account` storage keys are unconditionally disjoint from every SAC balance key. -/
theorem accountCodec_key_ne_sac_key (accountId : Nat) (owner : Auth.ContractId) :
    accountCodec.encodeKey accountId ≠ SacContractBalance.key owner := by
  intro h
  simp [accountCodec, SacContractBalance.key] at h

theorem accountCodec_slot_ne_sac_slot (ctx : LedgerState.StorageContext)
    (accountId : Nat) (owner : Auth.ContractId) :
    ctx.slot .persistent (accountCodec.encodeKey accountId) ≠
      ctx.slot .persistent (SacContractBalance.key owner) := by
  intro h
  exact accountCodec_key_ne_sac_key accountId owner (by
    simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) h)

/-- `accountCodec` decodes back any `Account` whose owner and asset handles fit in `u64`. -/
theorem accountCodec_roundtrip (acc : types.Account)
    (hOwner : acc.owner < 2^64)
    (hSup : ∀ p ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
      p.1.asset < 2^64)
    (hDebt : ∀ p ∈ (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)),
      p.1.asset < 2^64) :
    accountCodec.decodeValue (accountCodec.encodeValue acc) = .ok acc := by
  have hSupMap : ∀ (l : List (types.HubAssetKey × types.AccountPositionRaw)),
      (∀ p ∈ l, p.1.asset < 2^64) → (l.map encodeSupplyPos).mapM decodeSupplyPos = .ok l := by
    intro l
    induction l with
    | nil => intro _; rfl
    | cons p tl ih =>
      intro hl
      have hp : p.1.asset < 2^64 := hl p (by simp)
      have htl := ih (fun q hq => hl q (by simp [hq]))
      have h1 : decodeSupplyPos (encodeSupplyPos p) = .ok p := by
        rcases p with ⟨⟨hid, ast⟩, ⟨sa, lt, lb, ltv, lf⟩⟩
        simp only [encodeSupplyPos, decodeSupplyPos, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hp]
      simp [List.mapM_cons, h1, htl, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have hDebtMap : ∀ (l : List (types.HubAssetKey × types.DebtPositionRaw)),
      (∀ p ∈ l, p.1.asset < 2^64) → (l.map encodeDebtPos).mapM decodeDebtPos = .ok l := by
    intro l
    induction l with
    | nil => intro _; rfl
    | cons p tl ih =>
      intro hl
      have hp : p.1.asset < 2^64 := hl p (by simp)
      have htl := ih (fun q hq => hl q (by simp [hq]))
      have h1 : decodeDebtPos (encodeDebtPos p) = .ok p := by
        rcases p with ⟨⟨hid, ast⟩, ⟨sa⟩⟩
        simp only [encodeDebtPos, decodeDebtPos, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hp]
      simp [List.mapM_cons, h1, htl, Bind.bind, Except.bind, Pure.pure, Except.pure]
  rcases acc with ⟨owner, spoke, sups, debts⟩
  simp only [accountCodec, hSupMap sups hSup, hDebtMap debts hDebt,
    BitVec.toNat_ofNat, Nat.mod_eq_of_lt hOwner, Bind.bind, Except.bind, Pure.pure, Except.pure]

/-! ## 3. Stateful Liquidation Envelopes & Full Liquidation Invariant Chain -/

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

/-- Request for the full stateful liquidation execution envelope mirroring
`contracts/controller/src/positions/liquidation/mod.rs::process_liquidation`:
auth → `build_liquidation_plan` (including `LiquidationCurve::from_config`,
`normalize_repayment_plan`, `calculate_seized_collateral`, `LiquidationPlan::validate`) →
`scale_seizures_to_received` (INV-LIQ-03 underdelivery scaling) →
SAC repayment transfer (`HostBridge.sacTransfer`) →
persistent `Account` storage update (`HostBridge.storageSet`) →
`"liquidate"` event (`HostBridge.emitEvent`). -/
structure LiquidationExecutionRequest where
  accountId : Nat
  account : types.Account
  nextAccount : types.Account
  payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)
  ctx : context.Context
  receivedUsd : math.fp.Wad
  repayTransferAmount : Int

structure LiquidationExecutionOutput where
  plan : positions.liquidation.math.LiquidationPlan
  scaledSeized : aeneas_soroban_shim.Vec types.SeizeEntry
  ctxAfterPlan : context.Context

noncomputable def liquidateExecutionFlow (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest) :
    Result (LiquidationExecutionOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  let (plan, ctx1) ← positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx
  let scaledSeized ← positions.liquidation.math.scale_seizures_to_received ()
    plan.seized req.receivedUsd plan.repayment.repay_usd
  let e2 ← HostBridge.sacTransfer e1 liquidator poolAddr req.repayTransferAmount
  let e3 ← HostBridge.storageSet e2 .persistent accountCodec req.accountId req.nextAccount
  let e4 ← HostBridge.emitEvent e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed req.receivedUsd.bv)
  ok ({ plan, scaledSeized, ctxAfterPlan := ctx1 }, e4)

/-- Unauthorized liquidator rolls back the entire `EnvState` under `HostBridge.runAtomic`. -/
theorem liquidateExecutionFlow_unauthorized_rollback (liquidator : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (req : LiquidationExecutionRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : liquidator ≠ env.state.auth.source) :
    HostBridge.runAtomic (liquidateExecutionFlow (.account liquidator) poolAddr) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidateExecutionFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

/-- Any failure inside `build_liquidation_plan` (e.g., healthy account, empty debt, or
failed `LiquidationPlan::validate`) after `requireAuth` rolls back the entire `EnvState`
under `HostBridge.runAtomic`. -/
theorem liquidateExecutionFlow_plan_fail_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationExecutionRequest) (err : Error)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hFail : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      .fail err) :
    HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req = (.fail err, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold liquidateExecutionFlow
  rw [hAuth, bind_ok, hFail]
  simp only [Result.fail_eq_vis, Std.bind_vis]
  congr 1; funext x; exact PEmpty.elim x

/-- Helper: proportional underdelivery scaling preserves the per-position seizure cap
(`0 ≤ scaled_seized ≤ held`) and distinctness of seized markets (`Nodup`). -/
theorem scaled_seizures_le_held
    (acc : types.Account) (seized scaled : List types.SeizeEntry) (num den : Int)
    (hNum : 0 ≤ num) (hLt : num < den)
    (hSeized : ∀ x ∈ seized, ∃ pos : types.AccountPositionRaw,
      ControllerAeneas.Proofs.mapLookup acc.supply_positions x.hub_asset = some pos ∧
      0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ pos.scaled_amount.val)
    (hNodup : (seized.map (fun x => x.hub_asset)).Nodup)
    (hScaled : List.Forall₂ (ControllerAeneas.Proofs.ScaledEntry num den) seized scaled) :
    (∀ y ∈ scaled, ∃ pos : types.AccountPositionRaw,
      ControllerAeneas.Proofs.mapLookup acc.supply_positions y.hub_asset = some pos ∧
      0 ≤ y.scaled_amount.val ∧ y.scaled_amount.val ≤ pos.scaled_amount.val) ∧
    (scaled.map (fun y => y.hub_asset)).Nodup := by
  have hKeysEq : scaled.map (fun y => y.hub_asset) = seized.map (fun x => x.hub_asset) := by
    clear hSeized hNodup
    induction hScaled with
    | nil => rfl
    | cons hab _ ih => simp [hab.1, ih]
  refine ⟨?_, by rw [hKeysEq]; exact hNodup⟩
  intro y hy
  obtain ⟨x, hx, hxy⟩ := ControllerAeneas.Proofs.rp_forall2_mem_right hScaled y hy
  obtain ⟨pos, hMap, hPos0, hPosLe⟩ := hSeized x hx
  have hBounds := ControllerAeneas.Proofs.floor_ratio_le x.scaled_amount.val num den
    hPos0.le hNum hLt.le (by omega) hxy.2.2.2.2.1
  exact ⟨pos, by rw [hxy.1]; exact hMap, hBounds.1, le_trans hBounds.2 hPosLe⟩

/-- **Host SAC balance conservation + persistent storage isolation across `liquidateExecutionFlow`.**
For distinct contract addresses `lId ≠ pId`, every returning `liquidateExecutionFlow`:
* conserves SAC token balances (`lAfter.amount + pAfter.amount = lBefore.amount + pBefore`,
  with `lAfter.amount = lBefore.amount - amt`, `pAfter.amount = pBefore + amt`, and
  `0 ≤ amt ≤ lBefore.amount`),
* preserves every third-party contract's SAC balance slot,
* preserves every non-temporary storage slot outside SAC balances and `req.accountId`, and
* appends the `"liquidate"` event (`inSuccessfulCall = true`). -/
theorem liquidateExecutionFlow_sac_conserves_balance_and_isolated
    (lId pId : Auth.ContractId) (env next : EnvState)
    (req : LiquidationExecutionRequest) (out : LiquidationExecutionOutput)
    (lBefore pBefore : SacContractBalance.BalanceValue)
    (hNe : lId ≠ pId)
    (hReadL : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lBefore))
    (hReadP : SacContractBalance.read env.ctx.storage env.state.store pId = .ok (some pBefore))
    (hFlow : liquidateExecutionFlow (.contract lId) (.contract pId) env req = ok (out, next)) :
    0 ≤ req.repayTransferAmount ∧ req.repayTransferAmount ≤ lBefore.amount ∧
    (∃ lAfter pAfter : SacContractBalance.BalanceValue,
      SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
      SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
      lAfter.amount = lBefore.amount - req.repayTransferAmount ∧
      pAfter.amount = pBefore.amount + req.repayTransferAmount ∧
      lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount) ∧
    (∀ other : Auth.ContractId, other ≠ lId → other ≠ pId →
      next.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other))) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "liquidate".toUTF8],
        .int128 .signed req.receivedUsd.bv, false, true⟩] := by
  unfold liquidateExecutionFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨scaled', hScale, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hCtx1 := requireAuth_preserves_ctx h1
  have hCtx2 := sacTransfer_preserves_ctx h2
  have hCtx3 := storageSet_preserves_ctx h3
  have hAuthNonTemp : ∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → e1.state.store slot = env.state.store slot := fun slot hDur =>
    (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key heq =>
      hDur (heq ▸ LedgerState.nonceSlot_durability key)
  have hReadL1 : SacContractBalance.read e1.ctx.storage e1.state.store lId = .ok (some lBefore) := by
    rw [hCtx1]
    exact sac_read_of_same_slot (hAuthNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])) hReadL
  have hReadP1 : SacContractBalance.read e1.ctx.storage e1.state.store pId = .ok (some pBefore) := by
    rw [hCtx1]
    exact sac_read_of_same_slot (hAuthNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])) hReadP
  obtain ⟨hAmt0, hAmtLe, ⟨lAfter, pAfter, hReadL2, hReadP2, hLAmt, hPAmt, hCons⟩, hThird2⟩ :=
    sacTransfer_contract_to_contract_conserves_balance hNe h2 hReadL1 hReadP1
  obtain ⟨next', hEv, hList⟩ := HostBridge.emitEvent_appends e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed req.receivedUsd.bv)
  rw [hEv] at h4
  simp only [ok.injEq] at h4
  subst h4
  have hEvStore : next'.state.store = e3.state.store := by
    unfold HostBridge.emitEvent at hEv; simp only [ok.injEq] at hEv; subst hEv; rfl
  have hEvCtx : next'.ctx = e3.ctx := by
    unfold HostBridge.emitEvent at hEv; simp only [ok.injEq] at hEv; subst hEv; rfl
  have hSacPres3 : ∀ owner : Auth.ContractId,
      e3.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        e2.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) := fun owner =>
    storageSet_preserves_other_slots h3 _ (by
      rw [hCtx2, hCtx1]
      exact (accountCodec_slot_ne_sac_slot env.ctx.storage req.accountId owner).symm)
  refine ⟨hAmt0, hAmtLe, ⟨lAfter, pAfter, ?_, ?_, hLAmt, hPAmt, hCons⟩, ?_, ?_,
    ⟨e3.state.events.toList, by rw [hList, hCtx3, hCtx2, hCtx1]⟩⟩
  · rw [hEvCtx, hCtx3, hEvStore]
    exact sac_read_of_same_slot (by rw [hCtx2, hCtx1]; exact hSacPres3 lId) hReadL2
  · rw [hEvCtx, hCtx3, hEvStore]
    exact sac_read_of_same_slot (by rw [hCtx2, hCtx1]; exact hSacPres3 pId) hReadP2
  · intro other hNeL hNeP
    rw [hEvStore, hSacPres3 other]
    have h2' := hThird2 other hNeL hNeP
    rw [hCtx1] at h2'
    rw [h2', hAuthNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])]
  · intro slot hNonTemp hNonSac hNonAcc
    rw [hEvStore]
    have s3 : e3.state.store slot = e2.state.store slot :=
      storageSet_preserves_other_slots h3 slot (by rw [hCtx2, hCtx1]; exact hNonAcc)
    have s2 : e2.state.store slot = e1.state.store slot :=
      HostBridge.sacTransfer_preserves_persistent_other_slots h2 slot hNonTemp
        (by intro owner; rw [hCtx1]; exact hNonSac owner)
    rw [s3, s2, hAuthNonTemp slot hNonTemp]

/-- **Full Liquidation Invariant Chain (Master Composition Theorem).**
Composes all six protocol and host-level liquidation invariants end-to-end over the
Aeneas-extracted `ControllerAeneas` code and `SorobanLeanAeneas.HostBridge`:
1. **Repayment conservation** (`normalize_repayment_plan`): `kept + refunded = offered`,
   `repay_usd = usdSum repaid`, `0 ≤ repay_usd ≤ Σ legUsd`, and `NormalizedRepaymentPlan::validate`
   passes.
2. **Per-position seizure cap & validation** (`build_liquidation_plan`, `INV-LIQ-02`):
   `0 < seized ≤ held` per seized supply leg, distinct seized markets (`Nodup`), and
   `LiquidationPlan::validate` passes (`SeizeEntryValid` + `credited_shares` succeeds).
3. **Underdelivery proportional scaling** (`underdelivery_scales_seizures`, `INV-LIQ-03`):
   `received_usd ≤ planned_usd`, full receipt preserves seizures, short receipt scales every entry
   by `⌊· * received / planned⌋` (`ScaledEntry`), and scaled seizures stay within held collateral
   (`0 ≤ scaled_seized ≤ held`, `Nodup`).
4. **Post-liquidation health-factor preservation** (`health_after_executed_plan`):
   pre- and post-liquidation `calculate_account_risk_totals` return `pre` and `post` satisfying
   the HF-preservation inequality.
5. **Bad-debt socialization threshold** (`check_bad_debt_after_liquidation`, `INV-LIQ-04`):
   exact 3-way dispatch on empty debt (account cleanup only) vs
   `post.total_collateral < post.total_debt ∧ post.total_collateral ≤ 5 WAD` (bad-debt cleanup)
   vs no-op.
6. **Host SAC token balance conservation, storage isolation & event integrity**:
   `lAfter.amount + pAfter.amount = lBefore.amount + pBefore`, third-party SAC balances and
   unrelated non-temporary storage slots are untouched, and `"liquidate"` event is emitted with
   `inSuccessfulCall = true`. -/
theorem full_liquidation_invariant_chain
    -- Host & flow parameters
    (lId pId : Auth.ContractId) (env next : EnvState)
    (req : LiquidationExecutionRequest) (out : LiquidationExecutionOutput)
    (lBefore pBefore : SacContractBalance.BalanceValue)
    (hNe : lId ≠ pId)
    (hReadL : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lBefore))
    (hReadP : SacContractBalance.read env.ctx.storage env.state.store pId = .ok (some pBefore))
    (hFlow : liquidateExecutionFlow (.contract lId) (.contract pId) env req = ok (out, next))
    -- Distinct map keys on the liquidated account (Soroban `Map` invariant)
    (hSupKeys : ((req.account.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map
      Prod.fst).Nodup)
    (hDebtKeys : ((req.account.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map
      Prod.fst).Nodup)
    -- Repayment normalization & HF-preservation parameters
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve)
    (P : List (types.HubAssetKey × Std.I128))
    (hagg : payment_legs.aggregate_positive_payments () req.payments = ok P)
    (hok : ∀ l ∈ P, ControllerAeneas.Proofs.RepayLegOK req.ctx req.account l)
    (htrim : ∀ l ∈ P, ControllerAeneas.Proofs.RepayLegTrimOK req.ctx req.account l)
    (hlen : P.length < 2^32)
    (hfit : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.legUsd req.ctx req.account) P +
      ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.legUnitP req.ctx) P < 2^127)
    (hd : ControllerAeneas.Proofs.EstDomain snap bb curve)
    (hwu : ∀ (q : math.fp.Wad) (b : math.fp.Bps), 0 ≤ q.val → q.val < snap.total_debt.val →
      snap.total_debt.val ≤ snap.total_collateral.val → 0 ≤ b.val → b.val ≤ bb.max.val →
      ∃ r : math.fp.Wad × context.Context,
        positions.liquidation.math.whole_unit_repayment () req.account snap q b req.ctx = ok r ∧
        0 ≤ r.1.val)
    (hrep : ∀ l c, ∃ r, positions.liquidation.math.repays_every_debt_leg () req.account l c = ok r)
    (normRes : positions.liquidation.math.NormalizedRepaymentPlan × context.Context)
    (hnorm : positions.liquidation.math.normalize_repayment_plan () req.account req.payments
      snap bb curve req.ctx = ok normRes)
    -- Underdelivery receipt matching `apply_liquidation_repayments`
    (liqAddr : aeneas_soroban_shim.Address)
    (hApplyOk : ∀ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
      ControllerAeneas.Proofs.ApplyLegOK req.account liqAddr e)
    (hRcv : req.receivedUsd.val =
      ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.legRecv liqAddr)
        out.plan.repayment.repaid)
    (hSzOk : req.receivedUsd.val < out.plan.repayment.repay_usd.val →
      ∀ e ∈ (out.plan.seized : List types.SeizeEntry), ControllerAeneas.Proofs.SeizeEntryOk e)
    -- Pre/post totals domain & HF-preserving cap for `health_after_executed_plan`
    (hs : ∀ e ∈ req.account.supply_positions, ControllerAeneas.Proofs.RawSupplyOK req.ctx e)
    (hb : ∀ e ∈ req.account.borrow_positions, ControllerAeneas.Proofs.RawDebtOK req.ctx e)
    (hsfit : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rCeil req.ctx)
      req.account.supply_positions < 2^127)
    (hbfit : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
      req.account.borrow_positions < 2^127)
    (hs' : ∀ e ∈ req.nextAccount.supply_positions, ControllerAeneas.Proofs.RawSupplyOK req.ctx e)
    (hb' : ∀ e ∈ req.nextAccount.borrow_positions, ControllerAeneas.Proofs.RawDebtOK req.ctx e)
    (hsfit' : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rCeil req.ctx)
      req.nextAccount.supply_positions < 2^127)
    (hbfit' : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
      req.nextAccount.borrow_positions < 2^127)
    (hb0 : 0 ≤ normRes.1.bonus.val) (hbB : normRes.1.bonus.val ≤ 10^8)
    (hsa : normRes.1.seize_all = false)
    (hlegs : ∀ e ∈ req.account.supply_positions,
      ControllerAeneas.Proofs.SzLegOK
        (ControllerAeneas.Proofs.planLeg req.ctx
          (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
            req.account.supply_positions) normRes.1 e))
    (hsup : List.Forall₂
      (ControllerAeneas.Proofs.SupplyAfter
        (ControllerAeneas.Proofs.planLeg req.ctx
          (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
            req.account.supply_positions) normRes.1))
      req.account.supply_positions req.nextAccount.supply_positions)
    (hdebt : List.Forall₂
      (ControllerAeneas.Proofs.DebtAfter req.ctx
        (ControllerAeneas.Proofs.planA normRes.1) (ControllerAeneas.Proofs.planU normRes.1))
      req.account.borrow_positions req.nextAccount.borrow_positions)
    (hdl : ∀ e ∈ req.account.borrow_positions,
      0 < ControllerAeneas.Proofs.borrowIndexOf req.ctx e.1 ∧
      ControllerAeneas.Proofs.borrowIndexOf req.ctx e.1 ≤ 10^36 ∧
      ControllerAeneas.Proofs.decOf req.ctx e.1.asset ≤ 18)
    (hD : 0 < ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
      req.account.borrow_positions)
    (hC : 0 < ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
      req.account.supply_positions)
    (hcap : (10^4 + normRes.1.bonus.val) *
        ControllerAeneas.Proofs.huD
          (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rLt req.ctx)
            req.account.supply_positions * 10^18)
          (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
            req.account.supply_positions) ≤
      ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rLt req.ctx)
        req.account.supply_positions * 10^18 /
        ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
          req.account.borrow_positions * 10^4)
    -- Account handle for post-liquidation bad-debt check
    (accIdU64 : Std.U64) :
    -- (1) Repayment conservation & validation
    (ControllerAeneas.Proofs.amtSum normRes.1.repaid +
        ControllerAeneas.Proofs.refSum normRes.1.refunds =
        ControllerAeneas.Proofs.lsum (fun l => l.2.val) P ∧
      positions.liquidation.math.NormalizedRepaymentPlan.validate normRes.1 () = ok () ∧
      0 ≤ normRes.1.repay_usd.val ∧
      normRes.1.repay_usd.val = ControllerAeneas.Proofs.usdSum normRes.1.repaid) ∧
    -- (2) Per-position seizure cap (INV-LIQ-02), Nodup & LiquidationPlan::validate
    ((∀ x ∈ (out.plan.seized : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions x.hub_asset = some pos ∧
        0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ pos.scaled_amount.val) ∧
      ((out.plan.seized : List types.SeizeEntry).map (fun x => x.hub_asset)).Nodup ∧
      positions.liquidation.math.LiquidationPlan.validate out.plan () = ok () ∧
      ∀ e ∈ (out.plan.seized : List types.SeizeEntry),
        ControllerAeneas.Proofs.SeizeEntryValid e) ∧
    -- (3) Underdelivery proportional scaling (INV-LIQ-03) & scaled seizure cap
    (req.receivedUsd.val ≤ out.plan.repayment.repay_usd.val ∧
      (out.plan.repayment.repay_usd.val ≤ req.receivedUsd.val →
        out.scaledSeized = out.plan.seized) ∧
      (req.receivedUsd.val < out.plan.repayment.repay_usd.val →
        List.Forall₂
          (ControllerAeneas.Proofs.ScaledEntry req.receivedUsd.val
            out.plan.repayment.repay_usd.val)
          out.plan.seized out.scaledSeized) ∧
      (∀ y ∈ (out.scaledSeized : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions y.hub_asset = some pos ∧
        0 ≤ y.scaled_amount.val ∧ y.scaled_amount.val ≤ pos.scaled_amount.val) ∧
      ((out.scaledSeized : List types.SeizeEntry).map (fun y => y.hub_asset)).Nodup) ∧
    -- (4) Post-liquidation health-factor preservation + (5) Bad-debt threshold (INV-LIQ-04)
    (∃ pre post : risk.totals.AccountRiskTotals,
      risk.totals.calculate_account_risk_totals () req.ctx
        req.account.supply_positions req.account.borrow_positions = ok (pre, req.ctx) ∧
      risk.totals.calculate_account_risk_totals () req.ctx
        req.nextAccount.supply_positions req.nextAccount.borrow_positions = ok (post, req.ctx) ∧
      (pre.weighted_collateral.val : ℚ) * post.total_debt.val -
          pre.weighted_collateral.val *
            (ControllerAeneas.Proofs.lsum
              (fun e => 3 * 10^54 + 6 * 10^36 * ControllerAeneas.Proofs.priceOf req.ctx e.1.asset)
              req.account.borrow_positions : ℚ) / (2 * 10^54) -
          pre.total_debt.val * ControllerAeneas.Proofs.haErrC normRes.1.repay_usd.val
            (ControllerAeneas.Proofs.szOpb normRes.1.bonus.val)
            (ControllerAeneas.Proofs.szBudget normRes.1.repay_usd.val normRes.1.bonus.val)
            pre.total_collateral.val
            req.account.supply_positions.length
            (ControllerAeneas.Proofs.lsum ControllerAeneas.Proofs.haLT req.account.supply_positions)
            (ControllerAeneas.Proofs.lsum
              (fun e => ControllerAeneas.Proofs.haLT e *
                (10^54 + 2 * 10^36 * ControllerAeneas.Proofs.priceOf req.ctx e.1.asset))
              req.account.supply_positions)
            (ControllerAeneas.Proofs.lsum
              (fun e => ControllerAeneas.Proofs.haLT e *
                (ControllerAeneas.Proofs.planLeg req.ctx
                  (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
                    req.account.supply_positions) normRes.1 e).Slack)
              req.account.supply_positions)
            (ControllerAeneas.Proofs.lsum
              (fun e => ControllerAeneas.Proofs.haLT e *
                (2 * 10^54 + 4 * 10^36 * ControllerAeneas.Proofs.priceOf req.ctx e.1.asset))
              req.account.supply_positions)
        ≤ (post.weighted_collateral.val : ℚ) * pre.total_debt.val ∧
      positions.liquidation.apply.check_bad_debt_after_liquidation () req.ctx accIdU64
        req.nextAccount post =
        if (req.nextAccount.borrow_positions : List _) = [] then
          (do account_store.cleanup_account_if_empty () req.nextAccount accIdU64; ok req.ctx)
        else if post.total_collateral.val < post.total_debt.val ∧
            post.total_collateral.val ≤ 5 * 10^18 then
          positions.liquidation.bad_debt.execute_bad_debt_cleanup () req.ctx accIdU64
            req.nextAccount post
        else ok req.ctx) ∧
    -- (6) Host SAC balance conservation, storage isolation & `"liquidate"` event integrity
    (0 ≤ req.repayTransferAmount ∧ req.repayTransferAmount ≤ lBefore.amount ∧
      (∃ lAfter pAfter : SacContractBalance.BalanceValue,
        SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
        SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
        lAfter.amount = lBefore.amount - req.repayTransferAmount ∧
        pAfter.amount = pBefore.amount + req.repayTransferAmount ∧
        lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount) ∧
      (∀ slot, slot.durability ≠ .temporary →
        (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
        slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
        next.state.store slot = env.state.store slot) ∧
      ∃ prior, next.state.events.toList = prior ++
        [⟨env.ctx.contractId, [.symbol "liquidate".toUTF8],
          .int128 .signed req.receivedUsd.bv, false, true⟩]) := by
  -- Extract intermediate steps of `liquidateExecutionFlow`
  have hHost := liquidateExecutionFlow_sac_conserves_balance_and_isolated lId pId env next req out
    lBefore pBefore hNe hReadL hReadP hFlow
  unfold liquidateExecutionFlow at hFlow
  obtain ⟨e1, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨scaled', hScale, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e2, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e3, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e4, -, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  -- (1) Repayment conservation + NormalizedRepaymentPlan::validate
  have hRepSpec := ControllerAeneas.Proofs.pl_spec_ok
    (ControllerAeneas.Proofs.repayment_plan_spec () req.account req.payments snap bb curve req.ctx
      P hagg hok htrim hlen hfit hd hwu hrep) hnorm
  obtain ⟨hNormVal, hNorm0, hNormSum⟩ :=
    ControllerAeneas.Proofs.normalized_repayment_plan_validate_of_normalize () req.account
      req.payments snap bb curve req.ctx P hagg hok htrim hlen hfit hd hwu hrep normRes hnorm
  -- (2) Per-position seizure cap (INV-LIQ-02) + LiquidationPlan::validate
  obtain ⟨hSeized, hNodup⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held () req.account req.payments
      req.ctx ctx1 plan' hSupKeys hPlan
  obtain ⟨hPlanVal, hPlanSum, hSeizeValid⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_valid () req.account req.payments
      req.ctx ctx1 plan' hPlan
  -- (3) Underdelivery scaling (INV-LIQ-03)
  have hPlanSumL : plan'.repayment.repay_usd.val =
      ControllerAeneas.Proofs.lsum (fun e : types.RepayEntry => e.usd_wad.val)
        plan'.repayment.repaid := hPlanSum
  obtain ⟨hRcvLe, hUnderSpec⟩ :=
    ControllerAeneas.Proofs.underdelivery_scales_seizures () liqAddr req.account
      plan'.repayment.repaid plan'.seized hApplyOk req.receivedUsd plan'.repayment.repay_usd
      hRcv hPlanSumL hSzOk
  obtain ⟨hFullScale, hShortScale⟩ := ControllerAeneas.Proofs.pl_spec_ok hUnderSpec hScale
  have hScaledBounded :
      (∀ y ∈ (scaled' : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions y.hub_asset = some pos ∧
        0 ≤ y.scaled_amount.val ∧ y.scaled_amount.val ≤ pos.scaled_amount.val) ∧
      ((scaled' : List types.SeizeEntry).map (fun y => y.hub_asset)).Nodup := by
    by_cases hlt : req.receivedUsd.val < plan'.repayment.repay_usd.val
    · have hRcv0 : 0 ≤ req.receivedUsd.val := by
        rw [hRcv]
        exact (ControllerAeneas.Proofs.legRecv_le_planned liqAddr req.account
          plan'.repayment.repaid hApplyOk).1
      exact scaled_seizures_le_held req.account plan'.seized scaled'
        req.receivedUsd.val plan'.repayment.repay_usd.val hRcv0 hlt hSeized hNodup
        (hShortScale hlt)
    · have hEq : scaled' = plan'.seized := hFullScale (by omega)
      rw [hEq]
      exact ⟨fun y hy => by
        obtain ⟨pos, hm, h0, hle⟩ := hSeized y hy
        exact ⟨pos, hm, h0.le, hle⟩, hNodup⟩
  -- (4) Post-liquidation health factor + (5) Bad-debt threshold (INV-LIQ-04)
  obtain ⟨pre, post, hPre, hPost, hHf⟩ :=
    ControllerAeneas.Proofs.health_after_executed_plan () req.account req.payments snap bb curve
      req.ctx P hagg hok htrim hlen hfit hd hwu hrep normRes hnorm
      req.nextAccount.supply_positions req.nextAccount.borrow_positions
      hDebtKeys hs hb hsfit hbfit hs' hb' hsfit' hbfit' hb0 hbB hsa hlegs hsup hdebt hdl hD hC hcap
  have hBadDebt := ControllerAeneas.Proofs.check_bad_debt_after_liquidation_eq () req.ctx accIdU64
    req.nextAccount post
  refine ⟨⟨hRepSpec.2.1, hNormVal, hNorm0, hNormSum⟩,
    ⟨hSeized, hNodup, hPlanVal, hSeizeValid⟩,
    ⟨hRcvLe, hFullScale, hShortScale, hScaledBounded.1, hScaledBounded.2⟩,
    ⟨pre, post, hPre, hPost, hHf, hBadDebt⟩,
    ⟨hHost.1, hHost.2.1, hHost.2.2.1, hHost.2.2.2.2.1, hHost.2.2.2.2.2⟩⟩

/-! ## 4. Non-Vacuity Witnesses (Host + Controller Arithmetic) -/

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

/-- Non-vacuity witness for underdelivery proportional scaling (`INV-LIQ-03`) and the
bad-debt socialization threshold (`INV-LIQ-04`):
1. Receiving 50 USD against 100 USD planned halves `exValidSeizeEntry`'s seized shares
   from `105 * 10^27` to `525 * 10^26` (`< 105 * 10^27`).
2. With remaining debt (`10 WAD`), collateral `4 WAD ≤ 5 WAD` triggers
   `execute_bad_debt_cleanup`, while collateral `6 WAD > 5 WAD` is a no-op (`ok exCtx`). -/
theorem underdelivery_and_bad_debt_nonvacuous :
    (∃ scaled e',
      positions.liquidation.math.scale_seizures_to_received ()
        [ControllerAeneas.Proofs.exValidSeizeEntry]
        50000000000000000000#i128 100000000000000000000#i128 = ok scaled ∧
      scaled = [e'] ∧
      e'.hub_asset = ControllerAeneas.Proofs.exKey ∧
      e'.scaled_amount.val = 525 * 10^26 ∧
      e'.scaled_amount.val < ControllerAeneas.Proofs.exValidSeizeEntry.scaled_amount.val) ∧
    (let accWithDebt : types.Account :=
        { ControllerAeneas.Proofs.exAcc with
          borrow_positions := [(ControllerAeneas.Proofs.exKey,
            { scaled_amount := 1000000000000000000000000000#i128 })] }
      let totalsSocialize : risk.totals.AccountRiskTotals :=
        { total_collateral := 4000000000000000000#i128,
          ltv_collateral := 3000000000000000000#i128,
          weighted_collateral := 3200000000000000000#i128,
          total_debt := 10000000000000000000#i128,
          health_factor := 320000000000000000#i128 }
      let totalsNoSocialize : risk.totals.AccountRiskTotals :=
        { total_collateral := 6000000000000000000#i128,
          ltv_collateral := 4500000000000000000#i128,
          weighted_collateral := 4800000000000000000#i128,
          total_debt := 10000000000000000000#i128,
          health_factor := 480000000000000000#i128 }
      positions.liquidation.apply.check_bad_debt_after_liquidation ()
        ControllerAeneas.Proofs.exCtx 1#u64 accWithDebt totalsSocialize =
        positions.liquidation.bad_debt.execute_bad_debt_cleanup ()
          ControllerAeneas.Proofs.exCtx 1#u64 accWithDebt totalsSocialize ∧
      positions.liquidation.apply.check_bad_debt_after_liquidation ()
        ControllerAeneas.Proofs.exCtx 1#u64 accWithDebt totalsNoSocialize =
        ok ControllerAeneas.Proofs.exCtx) := by
  constructor
  · have hOk : ControllerAeneas.Proofs.SeizeEntryOk ControllerAeneas.Proofs.exValidSeizeEntry := by
      refine ⟨by simp [ControllerAeneas.Proofs.exValidSeizeEntry, ControllerAeneas.Proofs.exFeed],
        by simp [ControllerAeneas.Proofs.exValidSeizeEntry, ControllerAeneas.Proofs.exFeed],
        by simp [ControllerAeneas.Proofs.exValidSeizeEntry],
        by simp [ControllerAeneas.Proofs.exValidSeizeEntry, ControllerAeneas.Proofs.exIndex],
        by simp [ControllerAeneas.Proofs.exValidSeizeEntry, ControllerAeneas.Proofs.exIndex]⟩
    have hSpec := ControllerAeneas.Proofs.scale_seizures_to_received_spec ()
      [ControllerAeneas.Proofs.exValidSeizeEntry]
      50000000000000000000#i128 100000000000000000000#i128
      (by decide)
      (fun _ e he => by
        simp only [List.mem_singleton] at he
        subst he
        exact hOk)
    obtain ⟨scaled, hScale, -, hForall⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok hSpec
    have hF := hForall ⟨by decide, by decide⟩
    cases hF with
    | cons hHead hTail =>
      cases hTail with
      | nil =>
        rename_i e'
        have hFl := hHead.2.2.2.2.1
        have hExact : FixedPoint.Spec.IsFloor
            (ControllerAeneas.Proofs.exValidSeizeEntry.scaled_amount.val *
              (50000000000000000000#i128 : Std.I128).val)
            (100000000000000000000#i128 : Std.I128).val (525 * 10^26) := by
          unfold FixedPoint.Spec.IsFloor
          simp [ControllerAeneas.Proofs.exValidSeizeEntry]
        have hEq : e'.scaled_amount.val = 525 * 10^26 :=
          FixedPoint.Spec.IsFloor.unique (by decide) hFl hExact
        refine ⟨[e'], e', hScale, rfl, hHead.1, hEq, ?_⟩
        rw [hEq]
        simp [ControllerAeneas.Proofs.exValidSeizeEntry]
  · dsimp only
    constructor
    · rw [ControllerAeneas.Proofs.check_bad_debt_after_liquidation_eq]
      simp
    · rw [ControllerAeneas.Proofs.check_bad_debt_after_liquidation_eq]
      simp

/-- Concrete host non-vacuity witness over `HostBridge`:
constructs a concrete `EnvState` with distinct contracts `lId = 1#256`, `pId = 2#256`
holding SAC balances `1000` and `500` and a live `.stellarAsset` TTL entry, and concretely
executes:
1. authorized `HostBridge.requireAuth` on `lId` and `StellarAsset.extend` on the SAC contract,
2. unauthorized rollback via `HostBridge.runAtomic` on wrong liquidator `5#256 ≠ 0#256`,
3. `HostBridge.storageSet` + `HostBridge.storageGet` round-trip of `exAcc` via `accountCodec`,
4. `HostBridge.emitEvent` appending `"liquidate"` (`inSuccessfulCall = true`), and
5. `SacContractBalance.read` showing both contract balances (`1000` and `500`) are valid,
   readable, and preserved across account storage updates and event emission. -/
theorem host_sac_and_storage_nonvacuous :
    let sacId : Auth.ContractId := 99#256
    let lId : Auth.ContractId := 1#256
    let pId : Auth.ContractId := 2#256
    let storageCtx : LedgerState.StorageContext :=
      { currentContract := sacId,
        footprint := fun _ => some .readWrite,
        temporaryMinLiveUntil := 0,
        persistentMinLiveUntil := 0 }
    let ttlCtx : ContractTtl.Context :=
      { currentContract := (),
        footprint := fun _ => some .readWrite,
        temporaryMinLiveUntil := 0,
        persistentMinLiveUntil := 0 }
    let ctx : LedgerState.Context :=
      { storage := storageCtx,
        time := { sequence := 10, maxLiveUntil := 6311999 },
        source := 0#256,
        ttlContext := ttlCtx }
    let lInit : SacContractBalance.BalanceValue := ⟨1000, true, false⟩
    let pInit : SacContractBalance.BalanceValue := ⟨500, true, false⟩
    let initStore : LedgerState.Store := fun slot =>
      if slot = storageCtx.slot .instance SacMetadata.assetKey then
        some ⟨SacMetadata.encodeAsset .native, none⟩
      else if slot = storageCtx.slot .instance SacMetadata.metadataKey then
        some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
      else if slot = storageCtx.slot .persistent (SacContractBalance.key lId) then
        some ⟨SacContractBalance.encode lInit, some 1000000⟩
      else if slot = storageCtx.slot .persistent (SacContractBalance.key pId) then
        some ⟨SacContractBalance.encode pInit, some 1000000⟩
      else none
    let initTtl : ContractTtl.State := fun slot =>
      if slot = ttlCtx.slot .persistent (.instance sacId) then
        some ⟨.instance .stellarAsset, some 1000000⟩
      else none
    let initAuth : SourceAccountAuth.State :=
      { source := 0#256,
        frames := [⟨sacId, "transfer", []⟩, ⟨lId, "liquidate", []⟩],
        trackers := [] }
    let env : EnvState :=
      { ctx := ctx,
        state := { store := initStore, auth := initAuth, contractTtl := initTtl, events := #[] } }
    let dummyReq : LiquidationExecutionRequest :=
      { accountId := 7,
        account := ControllerAeneas.Proofs.exAcc,
        nextAccount := ControllerAeneas.Proofs.exAcc,
        payments := [],
        ctx := ControllerAeneas.Proofs.exCtx,
        receivedUsd := 250#i128,
        repayTransferAmount := 250 }
    ∃ live e2 e3,
      lId ≠ pId ∧
      HostBridge.requireAuth env (.contract lId) = ok env ∧
      StellarAsset.extend env.ctx env.state = .ok live ∧
      HostBridge.runAtomic (liquidateExecutionFlow (.account 5#256) (.contract pId)) env dummyReq =
        (.fail .panic, env) ∧
      HostBridge.storageSet env .persistent accountCodec 7 ControllerAeneas.Proofs.exAcc = ok e2 ∧
      HostBridge.storageGet e2 .persistent accountCodec 7 = ok (some ControllerAeneas.Proofs.exAcc) ∧
      HostBridge.emitEvent e2 [.symbol "liquidate".toUTF8] (.int128 .signed (250#i128).bv) = ok e3 ∧
      e3.state.events.toList =
        [⟨sacId, [.symbol "liquidate".toUTF8], .int128 .signed (250#i128).bv, false, true⟩] ∧
      SacContractBalance.read e3.ctx.storage e3.state.store lId = .ok (some lInit) ∧
      SacContractBalance.read e3.ctx.storage e3.state.store pId = .ok (some pInit) := by
  dsimp only
  let sacId : Auth.ContractId := 99#256
  let lId : Auth.ContractId := 1#256
  let pId : Auth.ContractId := 2#256
  let storageCtx : LedgerState.StorageContext :=
    { currentContract := sacId,
      footprint := fun _ => some .readWrite,
      temporaryMinLiveUntil := 0,
      persistentMinLiveUntil := 0 }
  let ttlCtx : ContractTtl.Context :=
    { currentContract := (),
      footprint := fun _ => some .readWrite,
      temporaryMinLiveUntil := 0,
      persistentMinLiveUntil := 0 }
  let ctx : LedgerState.Context :=
    { storage := storageCtx,
      time := { sequence := 10, maxLiveUntil := 6311999 },
      source := 0#256,
      ttlContext := ttlCtx }
  let lInit : SacContractBalance.BalanceValue := ⟨1000, true, false⟩
  let pInit : SacContractBalance.BalanceValue := ⟨500, true, false⟩
  let initStore : LedgerState.Store := fun slot =>
    if slot = storageCtx.slot .instance SacMetadata.assetKey then
      some ⟨SacMetadata.encodeAsset .native, none⟩
    else if slot = storageCtx.slot .instance SacMetadata.metadataKey then
      some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
    else if slot = storageCtx.slot .persistent (SacContractBalance.key lId) then
      some ⟨SacContractBalance.encode lInit, some 1000000⟩
    else if slot = storageCtx.slot .persistent (SacContractBalance.key pId) then
      some ⟨SacContractBalance.encode pInit, some 1000000⟩
    else none
  let initTtl : ContractTtl.State := fun slot =>
    if slot = ttlCtx.slot .persistent (.instance sacId) then
      some ⟨.instance .stellarAsset, some 1000000⟩
    else none
  let initAuth : SourceAccountAuth.State :=
    { source := 0#256,
      frames := [⟨sacId, "transfer", []⟩, ⟨lId, "liquidate", []⟩],
      trackers := [] }
  let env : EnvState :=
    { ctx := ctx,
      state := { store := initStore, auth := initAuth, contractTtl := initTtl, events := #[] } }
  let dummyReq : LiquidationExecutionRequest :=
    { accountId := 7,
      account := ControllerAeneas.Proofs.exAcc,
      nextAccount := ControllerAeneas.Proofs.exAcc,
      payments := [],
      ctx := ControllerAeneas.Proofs.exCtx,
      receivedUsd := 250#i128,
      repayTransferAmount := 250 }
  have hNeLP : lId ≠ pId := by decide
  have hSlotNeLP : storageCtx.slot .persistent (SacContractBalance.key pId) ≠
      storageCtx.slot .persistent (SacContractBalance.key lId) := by
    intro h
    have hKey : SacContractBalance.key pId = SacContractBalance.key lId := by
      simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) h
    exact hNeLP (SacContractBalance.key_injective hKey).symm
  have hInitL : initStore (storageCtx.slot .persistent (SacContractBalance.key lId)) =
      some ⟨SacContractBalance.encode lInit, some 1000000⟩ := by
    simp [initStore, SorobanLean.Host.Storage.Context.slot]
  have hInitP : initStore (storageCtx.slot .persistent (SacContractBalance.key pId)) =
      some ⟨SacContractBalance.encode pInit, some 1000000⟩ := by
    have h1 : storageCtx.slot .persistent (SacContractBalance.key pId) ≠
        storageCtx.slot .instance SacMetadata.assetKey := by
      simp [SorobanLean.Host.Storage.Context.slot]
    have h2 : storageCtx.slot .persistent (SacContractBalance.key pId) ≠
        storageCtx.slot .instance SacMetadata.metadataKey := by
      simp [SorobanLean.Host.Storage.Context.slot]
    simp [initStore, h1, h2, hSlotNeLP]
  have hReadL0 : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lInit) := by
    have hFits : SacContractBalance.Fits lInit.amount := by simp [SacContractBalance.Fits, lInit]
    simp [SacContractBalance.read, SacContractBalance.readRaw, SacContractBalance.readLedgerSlot,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.valueAt,
      env, ctx, storageCtx, hInitL, SacContractBalance.decode_encode lInit hFits,
      Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError, Option.mapM,
      Functor.map, Except.map]
  have hReadP0 : SacContractBalance.read env.ctx.storage env.state.store pId = .ok (some pInit) := by
    have hFits : SacContractBalance.Fits pInit.amount := by simp [SacContractBalance.Fits, pInit]
    simp [SacContractBalance.read, SacContractBalance.readRaw, SacContractBalance.readLedgerSlot,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.valueAt,
      env, ctx, storageCtx, hInitP, SacContractBalance.decode_encode pInit hFits,
      Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError, Option.mapM,
      Functor.map, Except.map]
  have hAuthOk : HostBridge.requireAuth env (.contract lId) = ok env := by
    simp [HostBridge.requireAuth, HostBridge.liftHost, LedgerState.authorizeAddress, env, initAuth,
      StellarAsset.Address.toStrKey, SourceAccountAuth.authorizeContract,
      InvokerAuth.tryAuthorize, Auth.Invocation.isContractCall, Auth.creationFrameMarker, lId,
      Except.mapError, Except.map]
  have hExt : ∃ live, StellarAsset.extend env.ctx env.state = .ok live := by
    let refs := LedgerState.effectiveReferences env.state.store env.state.contractTtl
    have hInst : refs (ttlCtx.slot .persistent (.instance sacId)) =
        some ⟨.instance .stellarAsset, some 1000000⟩ := by
      simp [refs, LedgerState.effectiveReferences, LedgerState.projectReferences, env, initTtl,
        ttlCtx, SorobanLean.Host.Storage.Context.slot]
    have hExtInst : ContractTtl.extendInstance ttlCtx refs ctx.time sacId
        (6 * 17280) (7 * 17280) = .ok refs := by
      rw [ContractTtl.extend_instance_spec]
      have hInst' : refs (ContractTtl.slot (.instance sacId)) =
          some ⟨.instance .stellarAsset, some 1000000⟩ := hInst
      simp [SorobanLean.Host.Storage.extendContractDataTtl, SorobanLean.Host.Storage.prepareTtl,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.TtlEntry.remaining,
        hInst', ctx, ttlCtx, Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError]
    have hLoad : ContractTtl.loadInstance ttlCtx refs sacId = .ok .stellarAsset :=
      ContractTtl.load_instance_present ttlCtx refs sacId .stellarAsset (some 1000000)
        (by simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, ttlCtx])
        hInst
    have hExtCode : ContractTtl.extendCode ttlCtx refs ctx.time sacId
        (6 * 17280) (7 * 17280) = .ok refs := by
      unfold ContractTtl.extendCode
      exact ContractTtl.extend_executable_asset ttlCtx refs ctx.time sacId _ hLoad
    have hBoth : ContractTtl.extendBoth ttlCtx refs ctx.time sacId
        (6 * 17280) (7 * 17280) = .ok refs := by
      rw [ContractTtl.extend_both_spec, hExtInst]
      exact hExtCode
    refine ⟨{ env.state with contractTtl := refs }, ?_⟩
    unfold StellarAsset.extend
    have hCid : env.ctx.contractId = sacId := rfl
    have hTtlC : env.ctx.ttlContext = ttlCtx := rfl
    have hTime : env.ctx.time = ctx.time := rfl
    change (ContractTtl.extendBoth env.ctx.ttlContext refs env.ctx.time env.ctx.contractId
        (6 * 17280) (7 * 17280)).mapError HostError.ofContractTtlError >>=
      (fun lifecycle => pure { env.state with contractTtl := lifecycle }) =
      .ok { env.state with contractTtl := refs }
    rw [hCid, hTtlC, hTime, hBoth]
    rfl
  obtain ⟨live, hExtEq⟩ := hExt
  have hRollback :
      HostBridge.runAtomic (liquidateExecutionFlow (.account 5#256) (.contract pId)) env dummyReq =
        (.fail .panic, env) :=
    liquidateExecutionFlow_unauthorized_rollback 5#256 (.contract pId) env dummyReq
      rfl (by simp [env, initAuth]) (by decide)
  have hInitAcc : initStore (storageCtx.slot .persistent (accountCodec.encodeKey 7)) = none := by
    have h1 : storageCtx.slot .persistent (accountCodec.encodeKey 7) ≠
        storageCtx.slot .instance SacMetadata.assetKey := by
      simp [SorobanLean.Host.Storage.Context.slot]
    have h2 : storageCtx.slot .persistent (accountCodec.encodeKey 7) ≠
        storageCtx.slot .instance SacMetadata.metadataKey := by
      simp [SorobanLean.Host.Storage.Context.slot]
    simp [initStore, h1, h2, accountCodec_slot_ne_sac_slot storageCtx 7 lId,
      accountCodec_slot_ne_sac_slot storageCtx 7 pId]
  have hSetOk : ∃ e2, HostBridge.storageSet env .persistent accountCodec 7
      ControllerAeneas.Proofs.exAcc = ok e2 := by
    let store2 : LedgerState.Store :=
      SorobanLean.Host.Storage.updateSlot initStore
        (storageCtx.slot .persistent (accountCodec.encodeKey 7))
        (some ⟨accountCodec.encodeValue ControllerAeneas.Proofs.exAcc, some 0⟩)
    refine ⟨{ env with state := { env.state with store := store2 } }, ?_⟩
    simp [HostBridge.storageSet, Storage.set, SorobanLean.Host.Storage.putContractData,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.Context.ttlForNewEntry,
      hInitAcc, store2, env, ctx, storageCtx, Bind.bind, Except.bind, Pure.pure, Except.pure]
  obtain ⟨e2, hSet⟩ := hSetOk
  have hCodecRt : accountCodec.decodeValue (accountCodec.encodeValue ControllerAeneas.Proofs.exAcc) =
      .ok ControllerAeneas.Proofs.exAcc :=
    accountCodec_roundtrip ControllerAeneas.Proofs.exAcc (by simp [ControllerAeneas.Proofs.exAcc])
      (fun p hp => by
        simp [ControllerAeneas.Proofs.exAcc, ControllerAeneas.Proofs.exKey] at hp
        rcases hp with rfl
        norm_num)
      (fun p hp => by simp [ControllerAeneas.Proofs.exAcc] at hp)
  have hGet := HostBridge.storageGet_after_set hSet hCodecRt
  obtain ⟨e3, hEmit, hEvList⟩ := HostBridge.emitEvent_appends e2 [.symbol "liquidate".toUTF8]
    (.int128 .signed (250#i128).bv)
  have hCtx2 := storageSet_preserves_ctx hSet
  have hEvStore : e3.state.store = e2.state.store := by
    unfold HostBridge.emitEvent at hEmit; simp only [ok.injEq] at hEmit; subst hEmit; rfl
  have hEvCtx : e3.ctx = e2.ctx := by
    unfold HostBridge.emitEvent at hEmit; simp only [ok.injEq] at hEmit; subst hEmit; rfl
  have hEvBefore : e2.state.events = #[] := by
    unfold HostBridge.storageSet at hSet
    cases hs : Storage.set env.ctx.storage env.state.store .persistent accountCodec 7
        ControllerAeneas.Proofs.exAcc with
    | error => simp [hs, Result.fail_eq_vis] at hSet
    | ok st => simp [hs] at hSet; subst hSet; rfl
  have hEvEq : e3.state.events.toList =
      [⟨sacId, [.symbol "liquidate".toUTF8], .int128 .signed (250#i128).bv, false, true⟩] := by
    rw [hEvList, hEvBefore, hCtx2]
    rfl
  have hReadL3 : SacContractBalance.read e3.ctx.storage e3.state.store lId = .ok (some lInit) := by
    rw [hEvCtx, hCtx2, hEvStore]
    exact sac_read_of_same_slot (storageSet_preserves_other_slots hSet _
      (accountCodec_slot_ne_sac_slot env.ctx.storage 7 lId).symm) hReadL0
  have hReadP3 : SacContractBalance.read e3.ctx.storage e3.state.store pId = .ok (some pInit) := by
    rw [hEvCtx, hCtx2, hEvStore]
    exact sac_read_of_same_slot (storageSet_preserves_other_slots hSet _
      (accountCodec_slot_ne_sac_slot env.ctx.storage 7 pId).symm) hReadP0
  exact ⟨live, e2, e3, hNeLP, hAuthOk, hExtEq, hRollback, hSet, hGet, hEmit, hEvEq, hReadL3, hReadP3⟩

end SorobanBridge.ControllerHost

#assert_module_standard_axioms
