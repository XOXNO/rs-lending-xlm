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
   fresh pool balance, and general address self-transfer) together with third-party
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
   - SAC balance conservation + persistent storage slot isolation + persisted `Account`
     derivation & `HostBridge.storageGet` round-trip (`applyLiquidationToAccount`,
     `deriveRepayTransferAmount`) + `"liquidate"` event integrity (`inSuccessfulCall = true`)
     + unauthorized & failed-plan atomic rollback, and
   - Concrete non-vacuity witnesses for host SAC/storage transitions, constructive account
     mutation, derived transfer amounts, and controller arithmetic.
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

/-- Predicate stating that all `Address` handles stored in an `Account` fit in `u64`
(the width encoded by `accountCodec`). -/
def AccountHandlesFit (acc : types.Account) : Prop :=
  acc.owner < 2^64 ∧
  (∀ p ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
    p.1.asset < 2^64) ∧
  (∀ p ∈ (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)),
    p.1.asset < 2^64)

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

theorem accountCodec_roundtrip_of_handlesFit {acc : types.Account} (hFit : AccountHandlesFit acc) :
    accountCodec.decodeValue (accountCodec.encodeValue acc) = .ok acc :=
  accountCodec_roundtrip acc hFit.1 hFit.2.1 hFit.2.2

/-! ## 2b. Constructive Post-Liquidation Account Mutation & Derived SAC Transfer -/

/-- Decidable equality check on `types.HubAssetKey`. -/
def hubAssetKeyBEq (a b : types.HubAssetKey) : Bool :=
  decide (a.hub_id = b.hub_id ∧ a.asset = b.asset)

theorem hubAssetKeyBEq_eq_true_iff (a b : types.HubAssetKey) :
    hubAssetKeyBEq a b = true ↔ a = b := by
  rcases a with ⟨ha, aa⟩
  rcases b with ⟨hb, ab⟩
  simp [hubAssetKeyBEq]

/-- Planned SAC token transfer amount for `repayAsset` summed across all matching entries of
`plan.repayment.repaid`. -/
def plannedRepayAmountForAsset (repaid : List types.RepayEntry)
    (repayAsset : aeneas_soroban_shim.Address) : Int :=
  ((repaid.filter (fun e => decide (e.hub_asset.asset = repayAsset))).map
    (fun e => e.amount.val)).sum

/-- Derives the exact positive SAC transfer amount for `repayAsset` directly from
`plan.repayment.repaid`: requires `repaid` to be non-empty, EVERY entry `e ∈ repaid` to match
`repayAsset` (`e.hub_asset.asset = repayAsset`) so that a single `HostBridge.sacTransfer` settles
every debt leg burned by `applyLiquidationToAccount` (rejecting multi-asset plans with unsettled
assets), and every entry to carry a strictly positive `amount` (matching
`require_non_empty_payments` in `mod.rs` and `GenericError::AmountMustBePositive` in `apply.rs`).
Returns the sum of all entry amounts `repaid.foldl (fun acc e => acc + e.amount.val) 0` with no
omitted entries. -/
def deriveRepayTransferAmount (repaid : List types.RepayEntry)
    (repayAsset : aeneas_soroban_shim.Address) : Result Int :=
  if repaid.isEmpty then
    fail .assertionFailure
  else if repaid.all (fun e => decide (e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val)) then
    ok (repaid.foldl (fun acc e => acc + e.amount.val) 0)
  else
    fail .assertionFailure

private theorem list_sum_pos_of_nonempty_pos {α : Type} (f : α → Int) :
    ∀ (l : List α), l ≠ [] → (∀ x ∈ l, 0 < f x) → 0 < (l.map f).sum
  | [], hne, _ => absurd rfl hne
  | [x], _, hpos => by simpa using hpos x (by simp)
  | x :: y :: tl, _, hpos => by
    have hx : 0 < f x := hpos x (by simp)
    have hrest : 0 < ((y :: tl).map f).sum :=
      list_sum_pos_of_nonempty_pos f (y :: tl) (by simp) (fun z hz => hpos z (by simp [hz]))
    rw [List.map_cons, List.sum_cons]
    omega

private theorem foldl_add_eq_acc_add_map_sum {α : Type} (f : α → Int) :
    ∀ (l : List α) (acc : Int),
      l.foldl (fun a x => a + f x) acc = acc + (l.map f).sum
  | [], acc => by simp
  | x :: tl, acc => by
    simp only [List.foldl_cons, List.map_cons, List.sum_cons]
    rw [foldl_add_eq_acc_add_map_sum f tl (acc + f x)]
    omega

/-- Exact characterization of `deriveRepayTransferAmount`: whenever it returns `ok amt`,
EVERY entry `e ∈ repaid` has `e.hub_asset.asset = repayAsset` and `0 < e.amount.val`,
`0 < amt`, at least one entry exists (`repaid ≠ []`), and `amt` equals the exact sum of ALL
repaid entry amounts (`repaid.foldl (fun acc e => acc + e.amount.val) 0`,
`ControllerAeneas.Proofs.amtSum repaid`, and `plannedRepayAmountForAsset repaid repayAsset`)
with no omitted or unsettled entries. -/
theorem deriveRepayTransferAmount_spec (repaid : List types.RepayEntry)
    (repayAsset : aeneas_soroban_shim.Address) (amt : Int)
    (h : deriveRepayTransferAmount repaid repayAsset = ok amt) :
    amt = repaid.foldl (fun acc e => acc + e.amount.val) 0 ∧
    amt = ControllerAeneas.Proofs.amtSum repaid ∧
    amt = plannedRepayAmountForAsset repaid repayAsset ∧
    0 < amt ∧
    (∀ e ∈ repaid, e.hub_asset.asset = repayAsset) ∧
    (∀ e ∈ repaid, 0 < e.amount.val) ∧
    (∃ e ∈ repaid, e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val) := by
  unfold deriveRepayTransferAmount at h
  by_cases hEmp : repaid.isEmpty = true
  · simp [hEmp, Result.fail_eq_vis] at h
  · simp only [hEmp, Bool.false_eq_true, ↓reduceIte] at h
    by_cases hAll : repaid.all
        (fun e => decide (e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val)) = true
    · simp only [hAll, ↓reduceIte, ok.injEq] at h
      subst h
      have hNe : repaid ≠ [] := by
        intro hNil
        exact hEmp (by simp [hNil])
      have hAllProp : ∀ e ∈ repaid, e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val := by
        intro e he
        have := List.all_eq_true.mp hAll e he
        simpa using this
      have hAllAsset : ∀ e ∈ repaid, e.hub_asset.asset = repayAsset := fun e he =>
        (hAllProp e he).1
      have hAllPos : ∀ e ∈ repaid, 0 < e.amount.val := fun e he =>
        (hAllProp e he).2
      have hFoldEqSum : repaid.foldl (fun acc e => acc + e.amount.val) 0 =
          (repaid.map (fun e => e.amount.val)).sum := by
        simpa using foldl_add_eq_acc_add_map_sum (fun e : types.RepayEntry => e.amount.val) repaid 0
      have hFiltEq : repaid.filter (fun e => decide (e.hub_asset.asset = repayAsset)) = repaid := by
        rw [List.filter_eq_self]
        intro e he
        simp [hAllAsset e he]
      have hPlannedEq : plannedRepayAmountForAsset repaid repayAsset =
          (repaid.map (fun e => e.amount.val)).sum := by
        unfold plannedRepayAmountForAsset
        rw [hFiltEq]
      have hPosSum : 0 < repaid.foldl (fun acc e => acc + e.amount.val) 0 := by
        rw [hFoldEqSum]
        exact list_sum_pos_of_nonempty_pos (fun e => e.amount.val) repaid hNe hAllPos
      have hWitness : ∃ e ∈ repaid, e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val := by
        obtain ⟨e, he⟩ := List.exists_mem_of_ne_nil repaid hNe
        exact ⟨e, he, hAllProp e he⟩
      refine ⟨rfl, ?_, ?_, hPosSum, hAllAsset, hAllPos, hWitness⟩
      · unfold ControllerAeneas.Proofs.amtSum
        exact hFoldEqSum
      · rw [hPlannedEq]
        exact hFoldEqSum
    · simp only [hAll, Bool.false_eq_true, ↓reduceIte] at h
      simp [Result.fail_eq_vis] at h

theorem deriveRepayTransferAmount_nil_fail (repayAsset : aeneas_soroban_shim.Address) :
    deriveRepayTransferAmount [] repayAsset = fail .assertionFailure := by
  simp [deriveRepayTransferAmount]

/-- Any repayment plan containing an entry whose asset differs from `repayAsset` (an unsettled
multi-asset repayment leg) is rejected cleanly by `deriveRepayTransferAmount`. -/
theorem deriveRepayTransferAmount_unsettled_asset_fail
    (repaid : List types.RepayEntry) (repayAsset : aeneas_soroban_shim.Address)
    (hUnsettled : ∃ e ∈ repaid, e.hub_asset.asset ≠ repayAsset) :
    deriveRepayTransferAmount repaid repayAsset = fail .assertionFailure := by
  obtain ⟨e, he, hNe⟩ := hUnsettled
  have hNotEmp : repaid.isEmpty = false := by
    cases repaid with
    | nil => simp at he
    | cons _ _ => rfl
  have hAllFalse :
      repaid.all (fun x => decide (x.hub_asset.asset = repayAsset ∧ 0 < x.amount.val)) = false := by
    cases hAll : repaid.all
        (fun x => decide (x.hub_asset.asset = repayAsset ∧ 0 < x.amount.val)) with
    | false => rfl
    | true =>
      have hMem : e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val := by
        simpa using List.all_eq_true.mp hAll e he
      exact absurd hMem.1 hNe
  unfold deriveRepayTransferAmount
  rw [hNotEmp, hAllFalse]
  rfl

/-- Total scaled supply shares seized for hub asset `k` across `scaledSeized`. -/
def seizedScaledForKey (scaledSeized : List types.SeizeEntry) (k : types.HubAssetKey) : Int :=
  ((scaledSeized.filter (fun s => hubAssetKeyBEq s.hub_asset k)).map
    (fun s => s.scaled_amount.val)).sum

/-- Total repaid token amount for hub asset `k` across `repaid`. -/
def repaidAmountForKey (repaid : List types.RepayEntry) (k : types.HubAssetKey) : Int :=
  ((repaid.filter (fun r => hubAssetKeyBEq r.hub_asset k)).map
    (fun r => r.amount.val)).sum

theorem seizedScaledForKey_eq_zero_of_not_mem (scaledSeized : List types.SeizeEntry)
    (k : types.HubAssetKey) (hNotMem : k ∉ scaledSeized.map (fun s => s.hub_asset)) :
    seizedScaledForKey scaledSeized k = 0 := by
  unfold seizedScaledForKey
  have hNil : scaledSeized.filter (fun s => hubAssetKeyBEq s.hub_asset k) = [] := by
    rw [List.filter_eq_nil_iff]
    intro s hs hEq
    exact hNotMem (List.mem_map.mpr ⟨s, hs, (hubAssetKeyBEq_eq_true_iff s.hub_asset k).mp hEq⟩)
  rw [hNil]
  rfl

theorem seizedScaledForKey_eq_of_mem_nodup (scaledSeized : List types.SeizeEntry)
    (hNodup : (scaledSeized.map (fun s => s.hub_asset)).Nodup)
    (s : types.SeizeEntry) (hs : s ∈ scaledSeized) :
    seizedScaledForKey scaledSeized s.hub_asset = s.scaled_amount.val := by
  unfold seizedScaledForKey
  induction scaledSeized with
  | nil => simp at hs
  | cons x tl ih =>
    rw [List.map_cons, List.nodup_cons] at hNodup
    rcases List.mem_cons.mp hs with rfl | htl
    · have hNil : tl.filter (fun y => hubAssetKeyBEq y.hub_asset s.hub_asset) = [] := by
        rw [List.filter_eq_nil_iff]
        intro y hy hEq
        exact hNodup.1 (List.mem_map.mpr ⟨y, hy, (hubAssetKeyBEq_eq_true_iff _ _).mp hEq⟩)
      have hSelf : hubAssetKeyBEq s.hub_asset s.hub_asset = true :=
        (hubAssetKeyBEq_eq_true_iff _ _).mpr rfl
      simp [hSelf, hNil]
    · have hNe : hubAssetKeyBEq x.hub_asset s.hub_asset = false := by
        cases hB : hubAssetKeyBEq x.hub_asset s.hub_asset with
        | false => rfl
        | true =>
          have hEq := (hubAssetKeyBEq_eq_true_iff _ _).mp hB
          exact absurd (hEq ▸ List.mem_map_of_mem htl) hNodup.1
      simp [hNe]
      exact ih hNodup.2 htl

/-- Debt scaled-share burn for a debt position with scaled balance `t`, borrow index `ib`,
asset decimals `dec`, and repaid token amount `repayAmt`, matching `resolve_repay` and
`ControllerAeneas.Proofs.DebtStep`:
* `0` when `repayAmt ≤ 0`,
* full burn `t` when `clD (t * ib) (10^27 * 10^(27 - dec)) ≤ repayAmt`,
* floor burn `⌊repayAmt * 10^(27 - dec) * 10^27 / ib⌋` otherwise. -/
def computeDebtBurn (t ib : Int) (dec : Nat) (repayAmt : Int) : Int :=
  if repayAmt ≤ 0 then 0
  else if ControllerAeneas.Proofs.clD (t * ib) (10^27 * 10^(27 - dec)) ≤ repayAmt then t
  else repayAmt * 10^(27 - dec) * 10^27 / ib

theorem computeDebtBurn_bounds (t ib : Int) (dec : Nat) (repayAmt : Int)
    (ht : 0 ≤ t) (hib : 0 < ib) :
    0 ≤ computeDebtBurn t ib dec repayAmt ∧ computeDebtBurn t ib dec repayAmt ≤ t := by
  unfold computeDebtBurn
  split
  · exact ⟨le_refl _, ht⟩
  · rename_i hPos
    split
    · exact ⟨ht, le_refl _⟩
    · rename_i hLt
      have hDPos : (0 : Int) < 10^27 * 10^(27 - dec) := by positivity
      have hNumNonneg : 0 ≤ repayAmt * 10^(27 - dec) * 10^27 := by
        have : (0 : Int) ≤ 10^(27 - dec) := by positivity
        have : (0 : Int) ≤ 10^27 := by positivity
        nlinarith
      have hBurn0 : 0 ≤ repayAmt * 10^(27 - dec) * 10^27 / ib :=
        Int.ediv_nonneg hNumNonneg hib.le
      have hClBounds := ControllerAeneas.Proofs.sz_clD_bounds (t * ib) (10^27 * 10^(27 - dec)) hDPos
      have hMulLt : repayAmt * (10^27 * 10^(27 - dec)) < t * ib := by
        have h1 : repayAmt * (10^27 * 10^(27 - dec)) ≤
            (ControllerAeneas.Proofs.clD (t * ib) (10^27 * 10^(27 - dec)) - 1) *
              (10^27 * 10^(27 - dec)) :=
          mul_le_mul_of_nonneg_right (by omega) hDPos.le
        linarith
      have hBurnLe : repayAmt * 10^(27 - dec) * 10^27 / ib ≤ t :=
        ControllerAeneas.Proofs.sz_div_le_of _ _ _ hib (by nlinarith)
      exact ⟨hBurn0, hBurnLe⟩

/-- Applies `scaledSeized` to a single supply position with checked non-negative subtraction,
preserving all risk stamps (`liquidation_threshold`, `liquidation_bonus`, `loan_to_value`,
`liquidation_fees`) and returning the entry identically when untouched (`delta = 0`). -/
def applySupplyPos (scaledSeized : List types.SeizeEntry)
    (entry : types.HubAssetKey × types.AccountPositionRaw) :
    Result (types.HubAssetKey × types.AccountPositionRaw) :=
  let k := entry.1
  let pos := entry.2
  let delta := seizedScaledForKey scaledSeized k
  if decide (0 ≤ delta ∧ delta ≤ pos.scaled_amount.val) then
    if delta = 0 then
      ok (k, pos)
    else
      match IScalar.tryMkOpt .I128 (pos.scaled_amount.val - delta) with
      | some nextScaled => ok (k, { pos with scaled_amount := nextScaled })
      | none => fail .integerOverflow
  else
    fail .assertionFailure

def applySupplyList (scaledSeized : List types.SeizeEntry) :
    List (types.HubAssetKey × types.AccountPositionRaw) →
    Result (List (types.HubAssetKey × types.AccountPositionRaw))
  | [] => ok []
  | e :: rest => do
    let e' ← applySupplyPos scaledSeized e
    let rest' ← applySupplyList scaledSeized rest
    ok (e' :: rest')

/-- Applies `scaledSeized` across the account's supply map, rejecting negative seizure entries
or seizure entries targeting a market absent from `sups`. -/
def applySupplySeizures
    (sups : List (types.HubAssetKey × types.AccountPositionRaw))
    (scaledSeized : List types.SeizeEntry) :
    Result (List (types.HubAssetKey × types.AccountPositionRaw)) :=
  if scaledSeized.all (fun s => decide (0 ≤ s.scaled_amount.val) &&
      sups.any (fun e => hubAssetKeyBEq e.1 s.hub_asset)) then
    applySupplyList scaledSeized sups
  else
    fail .assertionFailure

/-- Applies `repaid` to a single debt position using `computeDebtBurn`, rejecting negative debt
or invalid index/decimals and returning the entry identically when untouched. -/
def applyDebtPos (repaid : List types.RepayEntry)
    (entry : types.HubAssetKey × types.DebtPositionRaw) :
    Result (types.HubAssetKey × types.DebtPositionRaw) :=
  let k := entry.1
  let debt := entry.2
  match repaid.filter (fun r => hubAssetKeyBEq r.hub_asset k) with
  | [] =>
    if decide (0 ≤ debt.scaled_amount.val) then
      ok (k, debt)
    else
      fail .assertionFailure
  | r :: rest =>
    let repayAmt := ((r :: rest).map (fun e => e.amount.val)).sum
    let ib := r.market_index.borrow_index.val
    let dec := r.feed.asset_decimals.val
    if decide (0 ≤ debt.scaled_amount.val ∧ 0 ≤ repayAmt ∧ 0 < ib ∧ dec ≤ 18) then
      let burn := computeDebtBurn debt.scaled_amount.val ib dec repayAmt
      if decide (0 ≤ burn ∧ burn ≤ debt.scaled_amount.val) then
        match IScalar.tryMkOpt .I128 (debt.scaled_amount.val - burn) with
        | some nextScaled => ok (k, { scaled_amount := nextScaled })
        | none => fail .integerOverflow
      else
        fail .assertionFailure
    else
      fail .assertionFailure

def applyDebtList (repaid : List types.RepayEntry) :
    List (types.HubAssetKey × types.DebtPositionRaw) →
    Result (List (types.HubAssetKey × types.DebtPositionRaw))
  | [] => ok []
  | e :: rest => do
    let e' ← applyDebtPos repaid e
    let rest' ← applyDebtList repaid rest
    ok (e' :: rest')

/-- Applies `repaid` across the account's borrow map, rejecting negative repayment entries
or repayment entries targeting a debt market absent from `debts`. -/
def applyDebtRepayments
    (debts : List (types.HubAssetKey × types.DebtPositionRaw))
    (repaid : List types.RepayEntry) :
    Result (List (types.HubAssetKey × types.DebtPositionRaw)) :=
  if repaid.all (fun r => decide (0 ≤ r.amount.val) &&
      debts.any (fun e => hubAssetKeyBEq e.1 r.hub_asset)) then
    applyDebtList repaid debts
  else
    fail .assertionFailure

/-- **Constructive, deterministic post-liquidation account mutation** mirroring
`contracts/controller/src/positions/liquidation/mod.rs` and `apply.rs`:
* Preserves `owner` and `spoke_id` strictly.
* Reduces every supply position's `scaled_amount` by the exact `scaledSeized` share amount
  (checked `0 ≤ s - seized ≤ s`, preserving all risk stamps and leaving un-seized supply
  markets unchanged).
* Reduces every debt position's `scaled_amount` by the exact `computeDebtBurn` share delta
  from `repaid` (leaving un-repaid debt markets unchanged), OR clears residual debt
  (`borrow_positions := []`) when `socializeBadDebt = true` (which liquidation flows invoke
  if and only if `positions.liquidation.curve.is_socializable_bad_debt postDebt postCol = ok true`). -/
def applyLiquidationToAccount
    (acc : types.Account)
    (repaid : List types.RepayEntry)
    (scaledSeized : List types.SeizeEntry)
    (socializeBadDebt : Bool) : Result types.Account := do
  let nextSupply ← applySupplySeizures acc.supply_positions scaledSeized
  let nextBorrow ←
    if socializeBadDebt then ok []
    else applyDebtRepayments acc.borrow_positions repaid
  ok { owner := acc.owner,
       spoke_id := acc.spoke_id,
       supply_positions := nextSupply,
       borrow_positions := nextBorrow }

/-- Per-entry supply postcondition guaranteed by `applySupplyList` / `applyLiquidationToAccount`. -/
def SupplyPostRel (scaledSeized : List types.SeizeEntry)
    (e e' : types.HubAssetKey × types.AccountPositionRaw) : Prop :=
  e'.1 = e.1 ∧
  e'.2.scaled_amount.val = e.2.scaled_amount.val - seizedScaledForKey scaledSeized e.1 ∧
  0 ≤ e'.2.scaled_amount.val ∧
  e'.2.scaled_amount.val ≤ e.2.scaled_amount.val ∧
  e'.2.liquidation_threshold = e.2.liquidation_threshold ∧
  e'.2.liquidation_bonus = e.2.liquidation_bonus ∧
  e'.2.loan_to_value = e.2.loan_to_value ∧
  e'.2.liquidation_fees = e.2.liquidation_fees ∧
  (e.1 ∉ scaledSeized.map (fun s => s.hub_asset) → e'.2 = e.2)

/-- Per-entry debt postcondition guaranteed by `applyDebtList` / `applyLiquidationToAccount`
when `socializeBadDebt = false`. -/
def DebtPostRel (repaid : List types.RepayEntry)
    (e e' : types.HubAssetKey × types.DebtPositionRaw) : Prop :=
  e'.1 = e.1 ∧
  0 ≤ e'.2.scaled_amount.val ∧
  e'.2.scaled_amount.val ≤ e.2.scaled_amount.val ∧
  (e.1 ∉ repaid.map (fun r => r.hub_asset) → e'.2 = e.2) ∧
  (∀ r rest, repaid.filter (fun x => hubAssetKeyBEq x.hub_asset e.1) = r :: rest →
    e'.2.scaled_amount.val = e.2.scaled_amount.val -
      computeDebtBurn e.2.scaled_amount.val r.market_index.borrow_index.val
        r.feed.asset_decimals.val (repaidAmountForKey repaid e.1))

private theorem applySupplyPos_spec (scaledSeized : List types.SeizeEntry)
    (e e' : types.HubAssetKey × types.AccountPositionRaw)
    (h : applySupplyPos scaledSeized e = ok e') :
    SupplyPostRel scaledSeized e e' := by
  unfold applySupplyPos at h
  dsimp only at h
  generalize hDelta : seizedScaledForKey scaledSeized e.1 = delta at h
  split at h
  · rename_i hBoundsDec
    have hBounds : 0 ≤ delta ∧ delta ≤ e.2.scaled_amount.val := by simpa using hBoundsDec
    split at h
    · rename_i hZero
      simp only [ok.injEq] at h
      subst h
      have hB1 := hBounds.1
      have hB2 := hBounds.2
      exact ⟨rfl, by dsimp only; rw [hDelta, hZero]; omega, by dsimp only; omega, le_refl _,
        rfl, rfl, rfl, rfl, fun _ => rfl⟩
    · rename_i hZero
      have hMk := IScalar.tryMkOpt_eq IScalarTy.I128 (e.2.scaled_amount.val - delta)
      cases hOpt : IScalar.tryMkOpt IScalarTy.I128 (e.2.scaled_amount.val - delta) with
      | none => simp [hOpt, Result.fail_eq_vis] at h
      | some nextScaled =>
        simp only [hOpt, ok.injEq] at h
        rw [hOpt] at hMk
        subst h
        refine ⟨rfl, by rw [hDelta]; exact hMk.1, by rw [hMk.1]; omega, by rw [hMk.1]; omega,
          rfl, rfl, rfl, rfl, fun hNotMem => ?_⟩
        exact absurd (hDelta ▸ seizedScaledForKey_eq_zero_of_not_mem scaledSeized e.1 hNotMem) hZero
  · simp [Result.fail_eq_vis] at h

private theorem applySupplyList_spec (scaledSeized : List types.SeizeEntry) :
    ∀ (sups sups' : List (types.HubAssetKey × types.AccountPositionRaw)),
      applySupplyList scaledSeized sups = ok sups' →
      List.Forall₂ (SupplyPostRel scaledSeized) sups sups'
  | [], sups', h => by
    simp only [applySupplyList, ok.injEq] at h
    subst h
    exact List.Forall₂.nil
  | e :: rest, sups', h => by
    unfold applySupplyList at h
    obtain ⟨e', he', h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨rest', hrest', hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    simp only [ok.injEq] at hRet
    subst hRet
    exact List.Forall₂.cons (applySupplyPos_spec scaledSeized e e' he')
      (applySupplyList_spec scaledSeized rest rest' hrest')

private theorem applyDebtPos_spec (repaid : List types.RepayEntry)
    (e e' : types.HubAssetKey × types.DebtPositionRaw)
    (h : applyDebtPos repaid e = ok e') :
    DebtPostRel repaid e e' := by
  unfold applyDebtPos at h
  cases hFilt : repaid.filter (fun r => hubAssetKeyBEq r.hub_asset e.1) with
  | nil =>
    simp only [hFilt] at h
    by_cases hNonneg : 0 ≤ e.2.scaled_amount.val
    · simp only [hNonneg, decide_true, ↓reduceIte, ok.injEq] at h
      subst h
      refine ⟨rfl, hNonneg, le_refl _, fun _ => rfl, fun r rest hEq => ?_⟩
      rw [hFilt] at hEq
      cases hEq
    · simp [hNonneg, Result.fail_eq_vis] at h
  | cons r rest =>
    simp only [hFilt] at h
    set repayAmt := ((r :: rest).map (fun x => x.amount.val)).sum with hAmtDef
    set ib := r.market_index.borrow_index.val
    set dec := r.feed.asset_decimals.val
    by_cases hDom : 0 ≤ e.2.scaled_amount.val ∧ 0 ≤ repayAmt ∧ 0 < ib ∧ dec ≤ 18
    · simp only [hDom, and_self, decide_true, ↓reduceIte] at h
      set burn := computeDebtBurn e.2.scaled_amount.val ib dec repayAmt
      by_cases hBurn : 0 ≤ burn ∧ burn ≤ e.2.scaled_amount.val
      · simp only [hBurn, and_self, decide_true, ↓reduceIte] at h
        have hMk := IScalar.tryMkOpt_eq IScalarTy.I128 (e.2.scaled_amount.val - burn)
        cases hOpt : IScalar.tryMkOpt IScalarTy.I128 (e.2.scaled_amount.val - burn) with
        | none => simp [hOpt, Result.fail_eq_vis] at h
        | some nextScaled =>
          simp only [hOpt, ok.injEq] at h
          rw [hOpt] at hMk
          subst h
          have hNotMemAbsurd : e.1 ∉ repaid.map (fun x => x.hub_asset) → False := by
            intro hNotMem
            have hMemF : r ∈ repaid.filter (fun x => hubAssetKeyBEq x.hub_asset e.1) := by
              rw [hFilt]; simp
            have ⟨hrMem, hrKey⟩ := List.mem_filter.mp hMemF
            exact hNotMem (List.mem_map.mpr
              ⟨r, hrMem, (hubAssetKeyBEq_eq_true_iff r.hub_asset e.1).mp hrKey⟩)
          refine ⟨rfl, by rw [hMk.1]; omega, by rw [hMk.1]; omega,
            fun hNotMem => False.elim (hNotMemAbsurd hNotMem), fun r' rest' hEq => ?_⟩
          rw [hFilt, List.cons.injEq] at hEq
          obtain ⟨rfl, rfl⟩ := hEq
          have hRepEq : repaidAmountForKey repaid e.1 = repayAmt := by
            unfold repaidAmountForKey
            rw [hFilt]
          rw [hRepEq, hMk.1]
      · simp [hBurn, Result.fail_eq_vis] at h
    · simp [hDom, Result.fail_eq_vis] at h

private theorem applyDebtList_spec (repaid : List types.RepayEntry) :
    ∀ (debts debts' : List (types.HubAssetKey × types.DebtPositionRaw)),
      applyDebtList repaid debts = ok debts' →
      List.Forall₂ (DebtPostRel repaid) debts debts'
  | [], debts', h => by
    simp only [applyDebtList, ok.injEq] at h
    subst h
    exact List.Forall₂.nil
  | e :: rest, debts', h => by
    unfold applyDebtList at h
    obtain ⟨e', he', h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨rest', hrest', hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    simp only [ok.injEq] at hRet
    subst hRet
    exact List.Forall₂.cons (applyDebtPos_spec repaid e e' he')
      (applyDebtList_spec repaid rest rest' hrest')

/-- **Structural invariants of `applyLiquidationToAccount`:**
1. `owner` and `spoke_id` are strictly preserved (`nextAcc.owner = acc.owner`,
   `nextAcc.spoke_id = acc.spoke_id`).
2. Every supply position keeps its key/order/risk stamps, decreases in `scaled_amount` by the
   exact `seizedScaledForKey scaledSeized k`, stays in `[0, old_scaled]`, and every un-seized
   supply market is literally unchanged.
3. Residual debt is cleared (`borrow_positions = []`) when `socializeBadDebt = true`; when
   `socializeBadDebt = false`, every debt position keeps its key/order, decreases in
   `scaled_amount` by `computeDebtBurn`, stays in `[0, old_scaled]`, every un-repaid debt market
   is literally unchanged, and non-empty debt is never cleared wholesale. -/
theorem applyLiquidationToAccount_invariants
    (acc nextAcc : types.Account)
    (repaid : List types.RepayEntry) (scaledSeized : List types.SeizeEntry)
    (socializeBadDebt : Bool)
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc) :
    nextAcc.owner = acc.owner ∧
    nextAcc.spoke_id = acc.spoke_id ∧
    List.Forall₂ (SupplyPostRel scaledSeized) acc.supply_positions nextAcc.supply_positions ∧
    (socializeBadDebt = true → nextAcc.borrow_positions = []) ∧
    (socializeBadDebt = false →
      List.Forall₂ (DebtPostRel repaid) acc.borrow_positions nextAcc.borrow_positions ∧
      ((acc.borrow_positions : List _) ≠ [] → (nextAcc.borrow_positions : List _) ≠ [])) := by
  unfold applyLiquidationToAccount at hApply
  obtain ⟨nextSupply, hSup, hApply⟩ := ControllerAeneas.Proofs.pl_bind_ok hApply
  obtain ⟨nextBorrow, hDebt, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hApply
  simp only [ok.injEq] at hRet
  subst hRet
  have hSupRel : List.Forall₂ (SupplyPostRel scaledSeized) acc.supply_positions nextSupply := by
    unfold applySupplySeizures at hSup
    split at hSup
    · exact applySupplyList_spec scaledSeized acc.supply_positions nextSupply hSup
    · simp [Result.fail_eq_vis] at hSup
  refine ⟨rfl, rfl, hSupRel, ?_, ?_⟩
  · intro hSoc
    simp only [hSoc, ↓reduceIte, ok.injEq] at hDebt
    exact hDebt.symm
  · intro hNoSoc
    simp only [hNoSoc, Bool.false_eq_true, ↓reduceIte] at hDebt
    have hDebtRel : List.Forall₂ (DebtPostRel repaid) acc.borrow_positions nextBorrow := by
      unfold applyDebtRepayments at hDebt
      split at hDebt
      · exact applyDebtList_spec repaid acc.borrow_positions nextBorrow hDebt
      · simp [Result.fail_eq_vis] at hDebt
    refine ⟨hDebtRel, fun hNe hNil => ?_⟩
    dsimp only at hNil
    have hLen := hDebtRel.length_eq
    rw [hNil, List.length_nil] at hLen
    exact hNe (List.eq_nil_of_length_eq_zero hLen)

/-- `applyLiquidationToAccount` preserves `AccountHandlesFit` (so `accountCodec_roundtrip`
holds automatically on the persisted post-liquidation account). -/
theorem applyLiquidationToAccount_preserves_handlesFit
    {acc nextAcc : types.Account}
    {repaid : List types.RepayEntry} {scaledSeized : List types.SeizeEntry}
    {socializeBadDebt : Bool}
    (hFit : AccountHandlesFit acc)
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc) :
    AccountHandlesFit nextAcc := by
  obtain ⟨hOwn, -, hSupRel, hSocT, hSocF⟩ :=
    applyLiquidationToAccount_invariants acc nextAcc repaid scaledSeized socializeBadDebt hApply
  refine ⟨hOwn ▸ hFit.1, ?_, ?_⟩
  · intro p hp
    obtain ⟨e, he, hRel⟩ := ControllerAeneas.Proofs.rp_forall2_mem_right hSupRel p hp
    rw [hRel.1]
    exact hFit.2.1 e he
  · cases hSoc : socializeBadDebt with
    | true =>
      rw [hSocT hSoc]
      intro p hp
      simp at hp
    | false =>
      have hDebtRel := (hSocF hSoc).1
      intro p hp
      obtain ⟨e, he, hRel⟩ := ControllerAeneas.Proofs.rp_forall2_mem_right hDebtRel p hp
      rw [hRel.1]
      exact hFit.2.2 e he

/-- `applyLiquidationToAccount` preserves distinct supply and borrow map keys (`Nodup`). -/
theorem applyLiquidationToAccount_preserves_nodup
    {acc nextAcc : types.Account}
    {repaid : List types.RepayEntry} {scaledSeized : List types.SeizeEntry}
    {socializeBadDebt : Bool}
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc) :
    (nextAcc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst =
      (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst ∧
    (socializeBadDebt = false →
      (nextAcc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst =
        (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst) := by
  obtain ⟨-, -, hSupRel, -, hSocF⟩ :=
    applyLiquidationToAccount_invariants acc nextAcc repaid scaledSeized socializeBadDebt hApply
  have hMapEq : ∀ {V : Type} {R : (types.HubAssetKey × V) → (types.HubAssetKey × V) → Prop}
      {l₁ l₂ : List (types.HubAssetKey × V)},
      List.Forall₂ R l₁ l₂ → (∀ a b, R a b → b.1 = a.1) →
      l₂.map Prod.fst = l₁.map Prod.fst := by
    intro V R l₁ l₂ hf hK
    induction hf with
    | nil => rfl
    | cons hab _ ih => simp [hK _ _ hab, ih]
  exact ⟨hMapEq hSupRel (fun _ _ h => h.1),
    fun hNoSoc => hMapEq (hSocF hNoSoc).1 (fun _ _ h => h.1)⟩

private theorem forall2_supplyPostRel_to_supplyAfter
    {scaledSeized : List types.SeizeEntry}
    {G : types.HubAssetKey × types.AccountPositionRaw → ControllerAeneas.Proofs.SzLeg}
    {l₁ l₂ : List (types.HubAssetKey × types.AccountPositionRaw)}
    (hRel : List.Forall₂ (SupplyPostRel scaledSeized) l₁ l₂)
    (hMatch : ∀ e ∈ l₁, seizedScaledForKey scaledSeized e.1 = ControllerAeneas.Proofs.haSigma G e) :
    List.Forall₂ (ControllerAeneas.Proofs.SupplyAfter G) l₁ l₂ := by
  induction hRel with
  | nil => exact List.Forall₂.nil
  | @cons a b l₁ l₂ hab _ ih =>
    refine List.Forall₂.cons ?_ (ih (fun e he => hMatch e (by simp [he])))
    exact ⟨hab.1, by rw [hab.2.1, hMatch a (by simp)], hab.2.2.2.2.1⟩

/-- Whenever `scaledSeized` agrees per-market with `haSigma G`, `applyLiquidationToAccount`
constructively satisfies `List.Forall₂ (SupplyAfter G)` for `health_after_executed_plan`. -/
theorem applyLiquidationToAccount_supplyAfter_of_eq
    {acc nextAcc : types.Account}
    {repaid : List types.RepayEntry} {scaledSeized : List types.SeizeEntry}
    {socializeBadDebt : Bool}
    {G : types.HubAssetKey × types.AccountPositionRaw → ControllerAeneas.Proofs.SzLeg}
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc)
    (hMatch : ∀ e ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
      seizedScaledForKey scaledSeized e.1 = ControllerAeneas.Proofs.haSigma G e) :
    List.Forall₂ (ControllerAeneas.Proofs.SupplyAfter G)
      acc.supply_positions nextAcc.supply_positions := by
  obtain ⟨-, -, hSupRel, -, -⟩ :=
    applyLiquidationToAccount_invariants acc nextAcc repaid scaledSeized socializeBadDebt hApply
  exact forall2_supplyPostRel_to_supplyAfter hSupRel hMatch

/-- Helper lemma: `HostBridge.storageGet` is invariant under `HostBridge.emitEvent`. -/
private theorem storageGet_after_emitEvent {Key Value DecodeError : Type}
    {env next : EnvState} {durability : SorobanLean.Host.Storage.Durability}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {topics : List RuntimeVal} {data : RuntimeVal}
    (hEmit : HostBridge.emitEvent env topics data = ok next) :
    HostBridge.storageGet next durability codec key =
      HostBridge.storageGet env durability codec key := by
  unfold HostBridge.emitEvent at hEmit
  simp only [ok.injEq] at hEmit
  subst hEmit
  rfl

/-- Helper lemma: `is_socializable_bad_debt` returning `ok b` satisfies the exact bad-debt
threshold iff `b = true ↔ postCol < postDebt ∧ postCol ≤ 5 * 10^18`. -/
private theorem is_socializable_bad_debt_ok_iff (debt coll : math.fp.Wad) (b : Bool)
    (h : positions.liquidation.curve.is_socializable_bad_debt debt coll = ok b) :
    b = true ↔ (coll.val < debt.val ∧ coll.val ≤ 5 * 10^18) :=
  ControllerAeneas.Proofs.pl_spec_ok (ControllerAeneas.Proofs.is_socializable_bad_debt_spec debt coll) h

/-! ## 3. Stateful Liquidation Envelopes & Full Liquidation Invariant Chain -/

/-- Request for the plan-based liquidation envelope: contains ONLY pre-state inputs
(`accountId`, `account`, `payments`, `ctx`, `repayAsset`); both the SAC transfer amount and the
persisted post-liquidation `Account` are derived constructively inside `liquidatePlanFlow`. -/
structure LiquidationPlanRequest where
  accountId : Nat
  account : types.Account
  payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)
  ctx : context.Context
  repayAsset : aeneas_soroban_shim.Address

structure LiquidationPlanOutput where
  plan : positions.liquidation.math.LiquidationPlan
  transferAmount : Int
  midAccount : types.Account
  postTotals : risk.totals.AccountRiskTotals
  socializeBadDebt : Bool
  nextAccount : types.Account
  ctxAfterPlan : context.Context
  ctxAfterTotals : context.Context

noncomputable def liquidatePlanFlow (liquidator poolAddr : StellarAsset.Address) (env : EnvState)
    (req : LiquidationPlanRequest) :
    Result (LiquidationPlanOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  let (plan, ctx1) ← positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx
  let transferAmount ← deriveRepayTransferAmount plan.repayment.repaid req.repayAsset
  let midAccount ← applyLiquidationToAccount req.account plan.repayment.repaid plan.seized false
  let (postTotals, ctx2) ← risk.totals.calculate_account_risk_totals () ctx1
    midAccount.supply_positions midAccount.borrow_positions
  let socializeBadDebt ← positions.liquidation.curve.is_socializable_bad_debt
    postTotals.total_debt postTotals.total_collateral
  let nextAccount ← applyLiquidationToAccount req.account plan.repayment.repaid plan.seized
    socializeBadDebt
  let e2 ← HostBridge.sacTransfer e1 liquidator poolAddr transferAmount
  let e3 ← HostBridge.storageSet e2 .persistent accountCodec req.accountId nextAccount
  let e4 ← HostBridge.emitEvent e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed plan.repayment.repay_usd.bv)
  ok ({ plan, transferAmount, midAccount, postTotals, socializeBadDebt, nextAccount,
        ctxAfterPlan := ctx1, ctxAfterTotals := ctx2 }, e4)

theorem liquidatePlanFlow_unauthorized_rollback (liquidator : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (req : LiquidationPlanRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : liquidator ≠ env.state.auth.source) :
    HostBridge.runAtomic (liquidatePlanFlow (.account liquidator) poolAddr) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidatePlanFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

/-- If `plan.repayment.repaid` contains ANY entry whose asset differs from `req.repayAsset`
(an unsettled multi-asset repayment leg), `liquidatePlanFlow` fails before applying any account
mutation or SAC transfer, and `HostBridge.runAtomic` restores `env` completely. -/
theorem liquidatePlanFlow_unsettled_asset_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationPlanRequest) (plan : positions.liquidation.math.LiquidationPlan)
    (ctx1 : context.Context)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hPlan : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      ok (plan, ctx1))
    (hUnsettled : ∃ e ∈ (plan.repayment.repaid : List types.RepayEntry),
      e.hub_asset.asset ≠ req.repayAsset) :
    HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  have hFail := deriveRepayTransferAmount_unsettled_asset_fail
    plan.repayment.repaid req.repayAsset hUnsettled
  simp [liquidatePlanFlow, hAuth, hPlan, hFail, Result.fail_eq_vis]
  congr 1; funext x; exact PEmpty.elim x

theorem liquidatePlanFlow_seized_le_held_and_isolated
    (liquidator poolAddr : StellarAsset.Address) (env next : EnvState)
    (req : LiquidationPlanRequest) (out : LiquidationPlanOutput)
    (hkeys : ((req.account.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map
      Prod.fst).Nodup)
    (hHandles : AccountHandlesFit req.account)
    (hFlow : liquidatePlanFlow liquidator poolAddr env req = ok (out, next)) :
    (∀ x ∈ (out.plan.seized : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions x.hub_asset = some pos ∧
        0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ pos.scaled_amount.val) ∧
    ((out.plan.seized : List types.SeizeEntry).map (fun x => x.hub_asset)).Nodup ∧
    -- Derived transfer amount covers EVERY entry in `out.plan.repayment.repaid` (no unsettled assets)
    (out.transferAmount =
        (out.plan.repayment.repaid : List types.RepayEntry).foldl
          (fun acc e => acc + e.amount.val) 0 ∧
      out.transferAmount = ControllerAeneas.Proofs.amtSum out.plan.repayment.repaid ∧
      out.transferAmount = plannedRepayAmountForAsset out.plan.repayment.repaid req.repayAsset ∧
      0 < out.transferAmount ∧
      (∀ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
        e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
      ∃ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
        e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
    -- Persisted account read back from storage equals the constructively derived post-liquidation account
    (HostBridge.storageGet next .persistent accountCodec req.accountId = ok (some out.nextAccount) ∧
      out.nextAccount.owner = req.account.owner ∧
      out.nextAccount.spoke_id = req.account.spoke_id ∧
      List.Forall₂ (SupplyPostRel out.plan.seized)
        req.account.supply_positions out.nextAccount.supply_positions ∧
      (out.socializeBadDebt = true ↔
        out.postTotals.total_collateral.val < out.postTotals.total_debt.val ∧
        out.postTotals.total_collateral.val ≤ 5 * 10^18) ∧
      (out.socializeBadDebt = true → out.nextAccount.borrow_positions = []) ∧
      (out.socializeBadDebt = false →
        List.Forall₂ (DebtPostRel out.plan.repayment.repaid)
          req.account.borrow_positions out.nextAccount.borrow_positions)) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "liquidate".toUTF8],
        .int128 .signed out.plan.repayment.repay_usd.bv, false, true⟩] := by
  unfold liquidatePlanFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨tAmt, hAmt, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨midAcc, hMid, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨postT, ctx2⟩, hTot, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨soc, hSoc, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨nextAcc, hNext, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hSeized, hNodup⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held () req.account req.payments
      req.ctx ctx1 plan' hkeys hPlan
  obtain ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, hAllAsset, hAllPos, hAmtWit⟩ :=
    deriveRepayTransferAmount_spec plan'.repayment.repaid req.repayAsset tAmt hAmt
  obtain ⟨hOwn, hSpoke, hSupRel, hDebtSocT, hDebtSocF⟩ :=
    applyLiquidationToAccount_invariants req.account nextAcc plan'.repayment.repaid plan'.seized soc hNext
  have hSocIff := is_socializable_bad_debt_ok_iff postT.total_debt postT.total_collateral soc hSoc
  have hFitNext := applyLiquidationToAccount_preserves_handlesFit hHandles hNext
  have hGet3 := HostBridge.storageGet_after_set h3 (accountCodec_roundtrip_of_handlesFit hFitNext)
  have hGet4 : HostBridge.storageGet e4 .persistent accountCodec req.accountId = ok (some nextAcc) := by
    rw [storageGet_after_emitEvent h4, hGet3]
  have hCtx1 := requireAuth_preserves_ctx h1
  have hCtx2 := sacTransfer_preserves_ctx h2
  have hCtx3 := storageSet_preserves_ctx h3
  obtain ⟨next', hEv, hList⟩ := HostBridge.emitEvent_appends e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed plan'.repayment.repay_usd.bv)
  rw [hEv] at h4
  simp only [ok.injEq] at h4
  subst h4
  refine ⟨hSeized, hNodup,
    ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, fun e he => ⟨hAllAsset e he, hAllPos e he⟩, hAmtWit⟩,
    ⟨hGet4, hOwn, hSpoke, hSupRel, hSocIff, hDebtSocT, fun hF => (hDebtSocF hF).1⟩,
    fun slot hNonTemp hNonSac hNonAcc => ?_,
    ⟨e3.state.events.toList, by rw [hList, hCtx3, hCtx2, hCtx1]⟩⟩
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
`deriveRepayTransferAmount` (exact positive SAC transfer derived from `plan.repayment.repaid`) →
`scale_seizures_to_received` (INV-LIQ-03 underdelivery scaling) →
`applyLiquidationToAccount` (constructive supply/debt mutation) →
`calculate_account_risk_totals` + `is_socializable_bad_debt` (INV-LIQ-04) →
SAC repayment transfer (`HostBridge.sacTransfer`) →
persistent `Account` storage update (`HostBridge.storageSet`) →
`"liquidate"` event (`HostBridge.emitEvent`).
Contains ZERO unconstrained `nextAccount` or `repayTransferAmount` fields. -/
structure LiquidationExecutionRequest where
  accountId : Nat
  account : types.Account
  payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)
  ctx : context.Context
  repayAsset : aeneas_soroban_shim.Address
  receivedUsd : math.fp.Wad

structure LiquidationExecutionOutput where
  plan : positions.liquidation.math.LiquidationPlan
  scaledSeized : aeneas_soroban_shim.Vec types.SeizeEntry
  transferAmount : Int
  midAccount : types.Account
  postTotals : risk.totals.AccountRiskTotals
  socializeBadDebt : Bool
  nextAccount : types.Account
  ctxAfterPlan : context.Context
  ctxAfterTotals : context.Context

noncomputable def liquidateExecutionFlow (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest) :
    Result (LiquidationExecutionOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  let (plan, ctx1) ← positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx
  let transferAmount ← deriveRepayTransferAmount plan.repayment.repaid req.repayAsset
  let scaledSeized ← positions.liquidation.math.scale_seizures_to_received ()
    plan.seized req.receivedUsd plan.repayment.repay_usd
  let midAccount ← applyLiquidationToAccount req.account plan.repayment.repaid scaledSeized false
  let (postTotals, ctx2) ← risk.totals.calculate_account_risk_totals () ctx1
    midAccount.supply_positions midAccount.borrow_positions
  let socializeBadDebt ← positions.liquidation.curve.is_socializable_bad_debt
    postTotals.total_debt postTotals.total_collateral
  let nextAccount ← applyLiquidationToAccount req.account plan.repayment.repaid scaledSeized
    socializeBadDebt
  let e2 ← HostBridge.sacTransfer e1 liquidator poolAddr transferAmount
  let e3 ← HostBridge.storageSet e2 .persistent accountCodec req.accountId nextAccount
  let e4 ← HostBridge.emitEvent e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed req.receivedUsd.bv)
  ok ({ plan, scaledSeized, transferAmount, midAccount, postTotals, socializeBadDebt,
        nextAccount, ctxAfterPlan := ctx1, ctxAfterTotals := ctx2 }, e4)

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

/-- Any failure inside `deriveRepayTransferAmount` (e.g., empty repayment, non-positive entry, or
unsettled multi-asset entry not matching `req.repayAsset`) rolls back the entire `EnvState`
under `HostBridge.runAtomic`. -/
theorem liquidateExecutionFlow_repay_asset_fail_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationExecutionRequest) (plan : positions.liquidation.math.LiquidationPlan)
    (ctx1 : context.Context) (err : Error)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hPlan : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      ok (plan, ctx1))
    (hFail : deriveRepayTransferAmount plan.repayment.repaid req.repayAsset = .fail err) :
    HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req = (.fail err, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidateExecutionFlow, hAuth, hPlan, hFail, Result.fail_eq_vis]
  congr 1; funext x; exact PEmpty.elim x

/-- If `plan.repayment.repaid` contains ANY entry whose asset differs from `req.repayAsset`
(an unsettled multi-asset repayment leg), `liquidateExecutionFlow` fails before scaling seizures,
mutating the account, or executing the SAC transfer, and `HostBridge.runAtomic` restores `env`
completely. -/
theorem liquidateExecutionFlow_unsettled_asset_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationExecutionRequest) (plan : positions.liquidation.math.LiquidationPlan)
    (ctx1 : context.Context)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hPlan : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      ok (plan, ctx1))
    (hUnsettled : ∃ e ∈ (plan.repayment.repaid : List types.RepayEntry),
      e.hub_asset.asset ≠ req.repayAsset) :
    HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req =
      (.fail .assertionFailure, env) :=
  liquidateExecutionFlow_repay_asset_fail_rolls_back liquidator poolAddr env e1 req plan ctx1
    .assertionFailure hAuth hPlan
    (deriveRepayTransferAmount_unsettled_asset_fail plan.repayment.repaid req.repayAsset hUnsettled)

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

/-- **Host SAC balance conservation, derived transfer & persisted account read-back across
`liquidateExecutionFlow`.**
For distinct contract addresses `lId ≠ pId`, every returning `liquidateExecutionFlow`:
* enforces that EVERY entry in `out.plan.repayment.repaid` matches `req.repayAsset` with strictly
  positive amount, and derives `out.transferAmount` as the exact sum of ALL repaid entries
  (`foldl`, `amtSum`, `plannedRepayAmountForAsset`, with `0 < out.transferAmount ≤ lBefore.amount`
  and no unsettled asset debt burned),
* conserves SAC token balances (`lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount`,
  with `lAfter.amount = lBefore.amount - out.transferAmount` and
  `pAfter.amount = pBefore.amount + out.transferAmount`),
* persists the constructively derived `out.nextAccount` so reading back via
  `HostBridge.storageGet next .persistent accountCodec req.accountId` yields `ok (some out.nextAccount)`
  with `owner`/`spoke_id` preserved, supply positions reduced by exact `out.scaledSeized`
  (`0 ≤ next_scaled ≤ old_scaled`), and debt positions reduced by `out.plan.repayment.repaid`
  or cleared iff `is_socializable_bad_debt`,
* preserves every third-party contract's SAC balance slot and every unrelated non-temporary
  storage slot, and
* appends the `"liquidate"` event (`inSuccessfulCall = true`). -/
theorem liquidateExecutionFlow_sac_conserves_balance_and_isolated
    (lId pId : Auth.ContractId) (env next : EnvState)
    (req : LiquidationExecutionRequest) (out : LiquidationExecutionOutput)
    (lBefore pBefore : SacContractBalance.BalanceValue)
    (hNe : lId ≠ pId)
    (hHandles : AccountHandlesFit req.account)
    (hReadL : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lBefore))
    (hReadP : SacContractBalance.read env.ctx.storage env.state.store pId = .ok (some pBefore))
    (hFlow : liquidateExecutionFlow (.contract lId) (.contract pId) env req = ok (out, next)) :
    -- Derived transfer amount bound, completeness & provenance (every repaid leg settles via `req.repayAsset`)
    (out.transferAmount =
        (out.plan.repayment.repaid : List types.RepayEntry).foldl
          (fun acc e => acc + e.amount.val) 0 ∧
      out.transferAmount = ControllerAeneas.Proofs.amtSum out.plan.repayment.repaid ∧
      out.transferAmount = plannedRepayAmountForAsset out.plan.repayment.repaid req.repayAsset ∧
      0 < out.transferAmount ∧ out.transferAmount ≤ lBefore.amount ∧
      (∀ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
        e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
      ∃ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
        e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
    -- SAC balance conservation
    (∃ lAfter pAfter : SacContractBalance.BalanceValue,
      SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
      SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
      lAfter.amount = lBefore.amount - out.transferAmount ∧
      pAfter.amount = pBefore.amount + out.transferAmount ∧
      lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount) ∧
    -- Persisted account read-back & constructive derivation invariants
    (HostBridge.storageGet next .persistent accountCodec req.accountId = ok (some out.nextAccount) ∧
      out.nextAccount.owner = req.account.owner ∧
      out.nextAccount.spoke_id = req.account.spoke_id ∧
      List.Forall₂ (SupplyPostRel out.scaledSeized)
        req.account.supply_positions out.nextAccount.supply_positions ∧
      (out.socializeBadDebt = true ↔
        out.postTotals.total_collateral.val < out.postTotals.total_debt.val ∧
        out.postTotals.total_collateral.val ≤ 5 * 10^18) ∧
      (out.socializeBadDebt = true → out.nextAccount.borrow_positions = []) ∧
      (out.socializeBadDebt = false →
        List.Forall₂ (DebtPostRel out.plan.repayment.repaid)
          req.account.borrow_positions out.nextAccount.borrow_positions)) ∧
    -- Third-party SAC & unrelated storage isolation
    (∀ other : Auth.ContractId, other ≠ lId → other ≠ pId →
      next.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other))) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
      next.state.store slot = env.state.store slot) ∧
    -- `"liquidate"` event integrity
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "liquidate".toUTF8],
        .int128 .signed req.receivedUsd.bv, false, true⟩] := by
  unfold liquidateExecutionFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨tAmt, hAmt, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨scaled', hScale, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨midAcc, hMid, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨postT, ctx2⟩, hTot, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨soc, hSoc, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨nextAcc, hNext, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, hAllAsset, hAllPos, hAmtWit⟩ :=
    deriveRepayTransferAmount_spec plan'.repayment.repaid req.repayAsset tAmt hAmt
  obtain ⟨hOwn, hSpoke, hSupRel, hDebtSocT, hDebtSocF⟩ :=
    applyLiquidationToAccount_invariants req.account nextAcc plan'.repayment.repaid scaled' soc hNext
  have hSocIff := is_socializable_bad_debt_ok_iff postT.total_debt postT.total_collateral soc hSoc
  have hFitNext := applyLiquidationToAccount_preserves_handlesFit hHandles hNext
  have hGet3 := HostBridge.storageGet_after_set h3 (accountCodec_roundtrip_of_handlesFit hFitNext)
  have hGet4 : HostBridge.storageGet e4 .persistent accountCodec req.accountId = ok (some nextAcc) := by
    rw [storageGet_after_emitEvent h4, hGet3]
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
  obtain ⟨-, hAmtLe, ⟨lAfter, pAfter, hReadL2, hReadP2, hLAmt, hPAmt, hCons⟩, hThird2⟩ :=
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
  refine ⟨⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, hAmtLe,
      fun e he => ⟨hAllAsset e he, hAllPos e he⟩, hAmtWit⟩,
    ⟨lAfter, pAfter, ?_, ?_, hLAmt, hPAmt, hCons⟩,
    ⟨hGet4, hOwn, hSpoke, hSupRel, hSocIff, hDebtSocT, fun hF => (hDebtSocF hF).1⟩,
    ?_, ?_,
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
   pre- and post-liquidation `calculate_account_risk_totals` on `req.account` and the
   constructively derived `out.midAccount` return `pre` and `post` satisfying the HF-preservation
   inequality, with `SupplyAfter` derived directly from `applyLiquidationToAccount`.
5. **Bad-debt socialization threshold** (`check_bad_debt_after_liquidation`, `INV-LIQ-04`):
   exact 3-way dispatch on empty debt (account cleanup only) vs
   `post.total_collateral < post.total_debt ∧ post.total_collateral ≤ 5 WAD` (bad-debt cleanup)
   vs no-op, aligned with `out.socializeBadDebt`.
6. **Host SAC token balance conservation, complete single-asset repayment settlement, persisted
   account read-back, storage isolation & event integrity**:
   every entry in `out.plan.repayment.repaid` matches `req.repayAsset` with strictly positive
   amount and `out.transferAmount` equals the exact sum of ALL repaid entries (`foldl` / `amtSum`,
   with no unsettled asset debt burned),
   `lAfter.amount + pAfter.amount = lBefore.amount + pBefore`,
   `HostBridge.storageGet next .persistent accountCodec req.accountId = ok (some out.nextAccount)`
   where `out.nextAccount` is the exact derived post-liquidation account, third-party SAC balances
   and unrelated non-temporary storage slots are untouched, and `"liquidate"` event is emitted with
   `inSuccessfulCall = true`. -/
theorem full_liquidation_invariant_chain
    -- Host & flow parameters
    (lId pId : Auth.ContractId) (env next : EnvState)
    (req : LiquidationExecutionRequest) (out : LiquidationExecutionOutput)
    (lBefore pBefore : SacContractBalance.BalanceValue)
    (hNe : lId ≠ pId)
    (hHandles : AccountHandlesFit req.account)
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
    -- Pre/post totals domain & HF-preserving cap for `health_after_executed_plan` on `out.midAccount`
    (hs : ∀ e ∈ req.account.supply_positions, ControllerAeneas.Proofs.RawSupplyOK req.ctx e)
    (hb : ∀ e ∈ req.account.borrow_positions, ControllerAeneas.Proofs.RawDebtOK req.ctx e)
    (hsfit : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rCeil req.ctx)
      req.account.supply_positions < 2^127)
    (hbfit : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
      req.account.borrow_positions < 2^127)
    (hs' : ∀ e ∈ out.midAccount.supply_positions, ControllerAeneas.Proofs.RawSupplyOK req.ctx e)
    (hb' : ∀ e ∈ out.midAccount.borrow_positions, ControllerAeneas.Proofs.RawDebtOK req.ctx e)
    (hsfit' : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rCeil req.ctx)
      out.midAccount.supply_positions < 2^127)
    (hbfit' : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
      out.midAccount.borrow_positions < 2^127)
    (hb0 : 0 ≤ normRes.1.bonus.val) (hbB : normRes.1.bonus.val ≤ 10^8)
    (hsa : normRes.1.seize_all = false)
    (hlegs : ∀ e ∈ req.account.supply_positions,
      ControllerAeneas.Proofs.SzLegOK
        (ControllerAeneas.Proofs.planLeg req.ctx
          (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
            req.account.supply_positions) normRes.1 e))
    (hSzMatch : ∀ e ∈ (req.account.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
      seizedScaledForKey out.scaledSeized e.1 =
        ControllerAeneas.Proofs.haSigma
          (ControllerAeneas.Proofs.planLeg req.ctx
            (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
              req.account.supply_positions) normRes.1) e)
    (hdebt : List.Forall₂
      (ControllerAeneas.Proofs.DebtAfter req.ctx
        (ControllerAeneas.Proofs.planA normRes.1) (ControllerAeneas.Proofs.planU normRes.1))
      req.account.borrow_positions out.midAccount.borrow_positions)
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
        out.midAccount.supply_positions out.midAccount.borrow_positions = ok (post, req.ctx) ∧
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
        out.midAccount post =
        if (out.midAccount.borrow_positions : List _) = [] then
          (do account_store.cleanup_account_if_empty () out.midAccount accIdU64; ok req.ctx)
        else if post.total_collateral.val < post.total_debt.val ∧
            post.total_collateral.val ≤ 5 * 10^18 then
          positions.liquidation.bad_debt.execute_bad_debt_cleanup () req.ctx accIdU64
            out.midAccount post
        else ok req.ctx) ∧
    -- (6) Host SAC balance conservation, complete single-asset repayment settlement,
    --     persisted account read-back, third-party & persistent storage isolation, and
    --     `"liquidate"` event integrity
    ((out.transferAmount =
          (out.plan.repayment.repaid : List types.RepayEntry).foldl
            (fun acc e => acc + e.amount.val) 0 ∧
        out.transferAmount = ControllerAeneas.Proofs.amtSum out.plan.repayment.repaid ∧
        out.transferAmount = plannedRepayAmountForAsset out.plan.repayment.repaid req.repayAsset ∧
        0 < out.transferAmount ∧ out.transferAmount ≤ lBefore.amount ∧
        (∀ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
          e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
        ∃ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
          e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
      (∃ lAfter pAfter : SacContractBalance.BalanceValue,
        SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
        SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
        lAfter.amount = lBefore.amount - out.transferAmount ∧
        pAfter.amount = pBefore.amount + out.transferAmount ∧
        lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount) ∧
      (HostBridge.storageGet next .persistent accountCodec req.accountId = ok (some out.nextAccount) ∧
        out.nextAccount.owner = req.account.owner ∧
        out.nextAccount.spoke_id = req.account.spoke_id ∧
        List.Forall₂ (SupplyPostRel out.scaledSeized)
          req.account.supply_positions out.nextAccount.supply_positions ∧
        (out.socializeBadDebt = true ↔
          out.postTotals.total_collateral.val < out.postTotals.total_debt.val ∧
          out.postTotals.total_collateral.val ≤ 5 * 10^18) ∧
        (out.socializeBadDebt = true → out.nextAccount.borrow_positions = []) ∧
        (out.socializeBadDebt = false →
          List.Forall₂ (DebtPostRel out.plan.repayment.repaid)
            req.account.borrow_positions out.nextAccount.borrow_positions)) ∧
      (∀ other : Auth.ContractId, other ≠ lId → other ≠ pId →
        next.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
          env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other))) ∧
      (∀ slot, slot.durability ≠ .temporary →
        (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
        slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
        next.state.store slot = env.state.store slot) ∧
      ∃ prior, next.state.events.toList = prior ++
        [⟨env.ctx.contractId, [.symbol "liquidate".toUTF8],
          .int128 .signed req.receivedUsd.bv, false, true⟩]) := by
  -- Extract intermediate steps of `liquidateExecutionFlow`
  have hHost := liquidateExecutionFlow_sac_conserves_balance_and_isolated lId pId env next req out
    lBefore pBefore hNe hHandles hReadL hReadP hFlow
  unfold liquidateExecutionFlow at hFlow
  obtain ⟨e1, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨tAmt, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨scaled', hScale, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨midAcc, hMid, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨postT, ctx2⟩, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨soc, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨nextAcc, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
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
  -- (4) Derive `SupplyAfter` constructively from `applyLiquidationToAccount`, then prove
  --     post-liquidation health factor + (5) Bad-debt threshold (INV-LIQ-04)
  have hsup := applyLiquidationToAccount_supplyAfter_of_eq hMid hSzMatch
  obtain ⟨pre, post, hPre, hPost, hHf⟩ :=
    ControllerAeneas.Proofs.health_after_executed_plan () req.account req.payments snap bb curve
      req.ctx P hagg hok htrim hlen hfit hd hwu hrep normRes hnorm
      midAcc.supply_positions midAcc.borrow_positions
      hDebtKeys hs hb hsfit hbfit hs' hb' hsfit' hbfit' hb0 hbB hsa hlegs hsup hdebt hdl hD hC hcap
  have hBadDebt := ControllerAeneas.Proofs.check_bad_debt_after_liquidation_eq () req.ctx accIdU64
    midAcc post
  exact ⟨⟨hRepSpec.2.1, hNormVal, hNorm0, hNormSum⟩,
    ⟨hSeized, hNodup, hPlanVal, hSeizeValid⟩,
    ⟨hRcvLe, hFullScale, hShortScale, hScaledBounded.1, hScaledBounded.2⟩,
    ⟨pre, post, hPre, hPost, hHf, hBadDebt⟩,
    hHost⟩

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
        payments := [],
        ctx := ControllerAeneas.Proofs.exCtx,
        repayAsset := ControllerAeneas.Proofs.exKey.asset,
        receivedUsd := 250#i128 }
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
      payments := [],
      ctx := ControllerAeneas.Proofs.exCtx,
      repayAsset := ControllerAeneas.Proofs.exKey.asset,
      receivedUsd := 250#i128 }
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

/-- Concrete non-vacuity witness for `deriveRepayTransferAmount` and `applyLiquidationToAccount`:
on a two-market account (`exKey` + untouched market `exKey2`):
1. `deriveRepayTransferAmount [exRepayEntry] exKey.asset` returns `ok (10^9)` (matching
   `exRepayEntry.amount.val`, strictly positive), while both an unmatched asset `999` and a mixed
   multi-asset plan `[exRepayEntry, exRepayEntry2]` (containing unsettled asset `exKey2.asset`)
   fail cleanly with `fail .assertionFailure`.
2. `applyLiquidationToAccount acc [exRepayEntry] [exValidSeizeEntry] false` succeeds and:
   - preserves `owner` and `spoke_id`,
   - reduces `exKey` supply shares from `10^30` to `895 * 10^27` (`10^30 - 105 * 10^27`),
   - leaves the un-seized supply market `exKey2` literally unchanged (`5 * 10^29`),
   - reduces `exKey` debt shares from `2 * 10^29` to `10^29` (exact `computeDebtBurn`), and
   - leaves the un-repaid debt market `exKey2` literally unchanged (`3 * 10^29`).
3. `applyLiquidationToAccount acc [exRepayEntry] [exValidSeizeEntry] true` clears residual
   `borrow_positions = []` while keeping `owner`, `spoke_id`, and `supply_positions` identical.
4. `AccountHandlesFit` and `accountCodec_roundtrip` hold on both derived accounts. -/
theorem constructive_account_mutation_and_transfer_nonvacuous :
    let exKey2 : types.HubAssetKey := { hub_id := 0#u32, asset := (8 : Nat) }
    let exRepayEntry2 : types.RepayEntry :=
      { ControllerAeneas.Proofs.exRepayEntry with hub_asset := exKey2 }
    let exPos2 : types.AccountPositionRaw :=
      { scaled_amount := 500000000000000000000000000000#i128,
        liquidation_threshold := 8000#u32,
        liquidation_bonus := 500#u32,
        loan_to_value := 7500#u32,
        liquidation_fees := 1000#u32 }
    let exDebt1 : types.DebtPositionRaw :=
      { scaled_amount := 200000000000000000000000000000#i128 }
    let exDebt2 : types.DebtPositionRaw :=
      { scaled_amount := 300000000000000000000000000000#i128 }
    let acc : types.Account :=
      { owner := (1 : Nat),
        spoke_id := 1#u32,
        supply_positions := [(ControllerAeneas.Proofs.exKey, ControllerAeneas.Proofs.exPos),
          (exKey2, exPos2)],
        borrow_positions := [(ControllerAeneas.Proofs.exKey, exDebt1), (exKey2, exDebt2)] }
    deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry]
        ControllerAeneas.Proofs.exKey.asset = ok (10^9) ∧
    deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry] 999 =
        fail .assertionFailure ∧
    deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry, exRepayEntry2]
        ControllerAeneas.Proofs.exKey.asset = fail .assertionFailure ∧
    ∃ midAcc socAcc,
      applyLiquidationToAccount acc
        [ControllerAeneas.Proofs.exRepayEntry] [ControllerAeneas.Proofs.exValidSeizeEntry] false =
          ok midAcc ∧
      applyLiquidationToAccount acc
        [ControllerAeneas.Proofs.exRepayEntry] [ControllerAeneas.Proofs.exValidSeizeEntry] true =
          ok socAcc ∧
      midAcc.owner = acc.owner ∧ midAcc.spoke_id = acc.spoke_id ∧
      midAcc.supply_positions =
        [(ControllerAeneas.Proofs.exKey,
            { ControllerAeneas.Proofs.exPos with
              scaled_amount := 895000000000000000000000000000#i128 }),
         (exKey2, exPos2)] ∧
      midAcc.borrow_positions =
        [(ControllerAeneas.Proofs.exKey,
            { scaled_amount := 100000000000000000000000000000#i128 }),
         (exKey2, exDebt2)] ∧
      socAcc.owner = acc.owner ∧ socAcc.spoke_id = acc.spoke_id ∧
      socAcc.supply_positions = midAcc.supply_positions ∧
      socAcc.borrow_positions = [] ∧
      accountCodec.decodeValue (accountCodec.encodeValue midAcc) = .ok midAcc ∧
      accountCodec.decodeValue (accountCodec.encodeValue socAcc) = .ok socAcc := by
  dsimp only
  let exKey2 : types.HubAssetKey := { hub_id := 0#u32, asset := (8 : Nat) }
  let exRepayEntry2 : types.RepayEntry :=
    { ControllerAeneas.Proofs.exRepayEntry with hub_asset := exKey2 }
  let exPos2 : types.AccountPositionRaw :=
    { scaled_amount := 500000000000000000000000000000#i128,
      liquidation_threshold := 8000#u32,
      liquidation_bonus := 500#u32,
      loan_to_value := 7500#u32,
      liquidation_fees := 1000#u32 }
  let exDebt1 : types.DebtPositionRaw :=
    { scaled_amount := 200000000000000000000000000000#i128 }
  let exDebt2 : types.DebtPositionRaw :=
    { scaled_amount := 300000000000000000000000000000#i128 }
  let acc : types.Account :=
    { owner := (1 : Nat),
      spoke_id := 1#u32,
      supply_positions := [(ControllerAeneas.Proofs.exKey, ControllerAeneas.Proofs.exPos),
        (exKey2, exPos2)],
      borrow_positions := [(ControllerAeneas.Proofs.exKey, exDebt1), (exKey2, exDebt2)] }
  have hTransferOk : deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry]
      ControllerAeneas.Proofs.exKey.asset = ok (10^9) := by
    simp [deriveRepayTransferAmount, ControllerAeneas.Proofs.exRepayEntry,
      ControllerAeneas.Proofs.exKey]
  have hTransferBad : deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry] 999 =
      fail .assertionFailure := by
    simp [deriveRepayTransferAmount, ControllerAeneas.Proofs.exRepayEntry,
      ControllerAeneas.Proofs.exKey]
  have hTransferMultiBad :
      deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry, exRepayEntry2]
        ControllerAeneas.Proofs.exKey.asset = fail .assertionFailure := by
    apply deriveRepayTransferAmount_unsettled_asset_fail
    refine ⟨exRepayEntry2, by simp, ?_⟩
    simp [exRepayEntry2, exKey2, ControllerAeneas.Proofs.exKey]
  have hKeyEq : hubAssetKeyBEq ControllerAeneas.Proofs.exKey ControllerAeneas.Proofs.exKey = true := by
    decide
  have hKeyNe : hubAssetKeyBEq ControllerAeneas.Proofs.exKey exKey2 = false := by
    decide
  have hKeyNe' : hubAssetKeyBEq exKey2 ControllerAeneas.Proofs.exKey = false := by
    decide
  have hTrySup : IScalar.tryMkOpt .I128 (895000000000000000000000000000 : Int) =
      some 895000000000000000000000000000#i128 := by
    have hMk := IScalar.tryMkOpt_eq .I128 (895000000000000000000000000000 : Int)
    cases hOpt : IScalar.tryMkOpt .I128 (895000000000000000000000000000 : Int) with
    | none =>
      rw [hOpt] at hMk
      exfalso; apply hMk
      norm_num [IScalar.inBounds, IScalarTy.numBits]
    | some v =>
      rw [hOpt] at hMk
      congr 1
      apply IScalar.eq_of_val_eq
      exact hMk.1
  have hTryDebt : IScalar.tryMkOpt .I128 (100000000000000000000000000000 : Int) =
      some 100000000000000000000000000000#i128 := by
    have hMk := IScalar.tryMkOpt_eq .I128 (100000000000000000000000000000 : Int)
    cases hOpt : IScalar.tryMkOpt .I128 (100000000000000000000000000000 : Int) with
    | none =>
      rw [hOpt] at hMk
      exfalso; apply hMk
      norm_num [IScalar.inBounds, IScalarTy.numBits]
    | some v =>
      rw [hOpt] at hMk
      congr 1
      apply IScalar.eq_of_val_eq
      exact hMk.1
  have hSupPos1 : applySupplyPos [ControllerAeneas.Proofs.exValidSeizeEntry]
      (ControllerAeneas.Proofs.exKey, ControllerAeneas.Proofs.exPos) =
      ok (ControllerAeneas.Proofs.exKey,
        { ControllerAeneas.Proofs.exPos with
          scaled_amount := 895000000000000000000000000000#i128 }) := by
    unfold applySupplyPos
    have hSeiz : seizedScaledForKey [ControllerAeneas.Proofs.exValidSeizeEntry]
        ControllerAeneas.Proofs.exKey = 105000000000000000000000000000 := by
      simp [seizedScaledForKey, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyEq]
    have hHeld : (ControllerAeneas.Proofs.exPos.scaled_amount.val : Int) =
        1000000000000000000000000000000 := by
      simp [ControllerAeneas.Proofs.exPos]
    dsimp only
    rw [hSeiz, hHeld]
    norm_num
    rw [hTrySup]
  have hSupPos2 : applySupplyPos [ControllerAeneas.Proofs.exValidSeizeEntry] (exKey2, exPos2) =
      ok (exKey2, exPos2) := by
    unfold applySupplyPos
    have hSeiz : seizedScaledForKey [ControllerAeneas.Proofs.exValidSeizeEntry] exKey2 = 0 := by
      simp [seizedScaledForKey, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyNe]
    have hHeld : (exPos2.scaled_amount.val : Int) = 500000000000000000000000000000 := by
      simp [exPos2]
    dsimp only
    rw [hSeiz, hHeld]
    norm_num
  have hSupApply : applySupplySeizures acc.supply_positions
      [ControllerAeneas.Proofs.exValidSeizeEntry] =
      ok [(ControllerAeneas.Proofs.exKey,
            { ControllerAeneas.Proofs.exPos with
              scaled_amount := 895000000000000000000000000000#i128 }),
          (exKey2, exPos2)] := by
    have hAll : ([ControllerAeneas.Proofs.exValidSeizeEntry].all (fun s =>
        decide (0 ≤ s.scaled_amount.val) &&
        acc.supply_positions.any (fun e => hubAssetKeyBEq e.1 s.hub_asset))) = true := by
      simp [acc, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyEq]
    unfold applySupplySeizures
    rw [hAll]
    simp only [↓reduceIte, acc, applySupplyList, hSupPos1, hSupPos2, bind_ok]
  have hDebtPos1 : applyDebtPos [ControllerAeneas.Proofs.exRepayEntry]
      (ControllerAeneas.Proofs.exKey, exDebt1) =
      ok (ControllerAeneas.Proofs.exKey,
        { scaled_amount := 100000000000000000000000000000#i128 }) := by
    unfold applyDebtPos
    have hFilt : [ControllerAeneas.Proofs.exRepayEntry].filter
        (fun r => hubAssetKeyBEq r.hub_asset ControllerAeneas.Proofs.exKey) =
        [ControllerAeneas.Proofs.exRepayEntry] := by
      simp [ControllerAeneas.Proofs.exRepayEntry, hKeyEq]
    have hBurn : computeDebtBurn (200000000000000000000000000000 : Int)
        (1000000000000000000000000000 : Int) 7 (1000000000 : Int) =
        100000000000000000000000000000 := by
      unfold computeDebtBurn ControllerAeneas.Proofs.clD
      norm_num
    dsimp only
    rw [hFilt]
    have hD1 : (exDebt1.scaled_amount.val : Int) = 200000000000000000000000000000 := by
      simp [exDebt1]
    have hIb : (ControllerAeneas.Proofs.exRepayEntry.market_index.borrow_index.val : Int) =
        1000000000000000000000000000 := by
      simp [ControllerAeneas.Proofs.exRepayEntry, ControllerAeneas.Proofs.exIndex]
    have hDec : ControllerAeneas.Proofs.exRepayEntry.feed.asset_decimals.val = 7 := by
      simp [ControllerAeneas.Proofs.exRepayEntry, ControllerAeneas.Proofs.exFeed]
    have hAmt : ([ControllerAeneas.Proofs.exRepayEntry].map (fun e => e.amount.val)).sum =
        1000000000 := by
      simp [ControllerAeneas.Proofs.exRepayEntry]
    simp only [hD1, hIb, hDec, hAmt, hBurn]
    norm_num
    rw [hTryDebt]
  have hDebtPos2 : applyDebtPos [ControllerAeneas.Proofs.exRepayEntry] (exKey2, exDebt2) =
      ok (exKey2, exDebt2) := by
    unfold applyDebtPos
    have hFilt : [ControllerAeneas.Proofs.exRepayEntry].filter
        (fun r => hubAssetKeyBEq r.hub_asset exKey2) = [] := by
      simp [ControllerAeneas.Proofs.exRepayEntry, hKeyNe]
    have hD2 : (exDebt2.scaled_amount.val : Int) = 300000000000000000000000000000 := by
      simp [exDebt2]
    dsimp only
    rw [hFilt, hD2]
    norm_num
  have hDebtApply : applyDebtRepayments acc.borrow_positions
      [ControllerAeneas.Proofs.exRepayEntry] =
      ok [(ControllerAeneas.Proofs.exKey,
            { scaled_amount := 100000000000000000000000000000#i128 }),
          (exKey2, exDebt2)] := by
    have hAll : ([ControllerAeneas.Proofs.exRepayEntry].all (fun r =>
        decide (0 ≤ r.amount.val) &&
        acc.borrow_positions.any (fun e => hubAssetKeyBEq e.1 r.hub_asset))) = true := by
      simp [acc, ControllerAeneas.Proofs.exRepayEntry, hKeyEq]
    unfold applyDebtRepayments
    rw [hAll]
    simp only [↓reduceIte, acc, applyDebtList, hDebtPos1, hDebtPos2, bind_ok]
  let midAcc : types.Account :=
    { owner := acc.owner,
      spoke_id := acc.spoke_id,
      supply_positions :=
        [(ControllerAeneas.Proofs.exKey,
            { ControllerAeneas.Proofs.exPos with
              scaled_amount := 895000000000000000000000000000#i128 }),
         (exKey2, exPos2)],
      borrow_positions :=
        [(ControllerAeneas.Proofs.exKey,
            { scaled_amount := 100000000000000000000000000000#i128 }),
         (exKey2, exDebt2)] }
  let socAcc : types.Account := { midAcc with borrow_positions := [] }
  have hMid : applyLiquidationToAccount acc
      [ControllerAeneas.Proofs.exRepayEntry] [ControllerAeneas.Proofs.exValidSeizeEntry] false =
      ok midAcc := by
    simp [applyLiquidationToAccount, hSupApply, hDebtApply, midAcc]
  have hSoc : applyLiquidationToAccount acc
      [ControllerAeneas.Proofs.exRepayEntry] [ControllerAeneas.Proofs.exValidSeizeEntry] true =
      ok socAcc := by
    simp [applyLiquidationToAccount, hSupApply, socAcc, midAcc]
  have hFitAcc : AccountHandlesFit acc := by
    refine ⟨by simp [acc], ?_, ?_⟩
    · intro p hp
      simp [acc, ControllerAeneas.Proofs.exKey, exKey2] at hp
      rcases hp with rfl | rfl <;> norm_num
    · intro p hp
      simp [acc, ControllerAeneas.Proofs.exKey, exKey2] at hp
      rcases hp with rfl | rfl <;> norm_num
  have hRtMid := accountCodec_roundtrip_of_handlesFit
    (applyLiquidationToAccount_preserves_handlesFit hFitAcc hMid)
  have hRtSoc := accountCodec_roundtrip_of_handlesFit
    (applyLiquidationToAccount_preserves_handlesFit hFitAcc hSoc)
  exact ⟨hTransferOk, hTransferBad, hTransferMultiBad, midAcc, socAcc, hMid, hSoc, rfl, rfl, rfl,
    rfl, rfl, rfl, rfl, rfl, hRtMid, hRtSoc⟩

end SorobanBridge.ControllerHost

#assert_module_standard_axioms
