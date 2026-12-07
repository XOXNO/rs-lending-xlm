import SorobanLeanAeneas.HostBridge
import PoolAeneas.Proofs.Summaries
import PoolAeneas.Proofs.NoFit
import PoolAeneas.Proofs.ValueCeiling
import PoolAeneas.Proofs.FloorCeilRoundTrip
import PoolAeneas.Proofs.Flash
import Audit

/-! # PoolAeneas ↔ SorobanLean Host Arithmetic & Stateful Lending Correspondence

1. Connects `pool_aeneas.aeneas_pool_shim.I256.*` bit-for-bit to
   `SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`
   against untouched production `PoolAeneas` code.
2. Composes `SorobanLeanAeneas.HostBridge` (`requireAuth`, `sacTransfer`,
   `storageSet`, `emitEvent`, `invokeContract`, `tryInvokeContract`, `runAtomic`)
   with ALL 10 extracted `PoolAeneas` operations (`supply`, `withdraw`, `borrow`,
   `repay`, `flash`, `net_settle`, `seize`, `recapitalize`, `strategy`, `revenue`)
   to prove authorization rollback, accounting invariants (`PoolInv`, `SharesInv`,
   `ValueCeil`), persistent storage isolation, event integrity
   (`inSuccessfulCall = true`), flash-callback reentrancy/rollback, SAC token
   balance conservation, two-step round-trip no-drain / no-underpayment, and
   concrete non-vacuity.
-/

namespace SorobanBridge.PoolHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open SorobanLean.SDK
open SorobanLeanAeneas
open pool_aeneas

/-! ## 1. Host I256 Arithmetic Correspondence -/

section I256Equiv

theorem from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    aeneas_pool_shim.I256.from_i128 env i =
      ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  HostBridge.I256.from_i128_eq_sdk i

theorem to_i128_eq_bridge (v : Int) :
    aeneas_pool_shim.I256.to_i128 v = HostBridge.I256.to_i128 v := rfl

theorem add_eq_host (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.add lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.add_eq_host lhs rhs

theorem sub_eq_host (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.sub lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.sub_eq_host lhs rhs

theorem mul_eq_host (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.mul lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.mul_eq_host lhs rhs

theorem div_eq_host (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.div lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_div lhs rhs).map BitVec.toInt)
        (HostBridge.I256.divisionError rhs.toInt) :=
  HostBridge.I256.div_eq_host lhs rhs

theorem rem_eq_host (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.rem_euclid lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (HostBridge.I256.divisionError rhs.toInt) :=
  HostBridge.I256.rem_eq_host lhs rhs

end I256Equiv

/-! ## 2. Stateful Soroban Lending Envelopes over PoolAeneas Accounting -/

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

private def decodeMarketSnapshot : RuntimeVal → Except HostError types.pool.MarketStateSnapshot
  | .vector
      [ .u32 hubId, .u64 asset, .u64 ts,
        .int128 .signed si, .int128 .signed bi, .int128 .signed cash,
        .int128 .signed sup, .int128 .signed bor, .int128 .signed rev ] =>
    .ok {
      hub_asset := { hub_id := ⟨hubId⟩, asset := asset.toNat }
      timestamp := ⟨ts⟩
      supply_index := ⟨si⟩
      borrow_index := ⟨bi⟩
      cash := ⟨cash⟩
      supplied := ⟨sup⟩
      borrowed := ⟨bor⟩
      revenue := ⟨rev⟩
    }
  | _ => .error HostError.unexpectedType

/-- Persistent storage codec for `MarketStateSnapshot` keyed by `(hub_id, asset)`. -/
def marketCodec :
    Storage.Codec types.pool.HubAssetKey RuntimeVal types.pool.MarketStateSnapshot RuntimeVal HostError where
  encodeKey k := .vector [.symbol "MarketState".toUTF8, .u32 k.hub_id.bv, .u64 (BitVec.ofNat 64 k.asset)]
  encodeValue s := .vector
    [ .u32 s.hub_asset.hub_id.bv, .u64 (BitVec.ofNat 64 s.hub_asset.asset), .u64 s.timestamp.bv,
      .int128 .signed s.supply_index.bv, .int128 .signed s.borrow_index.bv,
      .int128 .signed s.cash.bv, .int128 .signed s.supplied.bv,
      .int128 .signed s.borrowed.bv, .int128 .signed s.revenue.bv ]
  decodeValue := decodeMarketSnapshot

def supplyFlow (caller poolAddr : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolSupplyEntry) :
    Result (types.pool.PoolPositionMutation × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let (mutation, snap) ← ops.supply.apply () entry
  let e2 ← HostBridge.sacTransfer e1 caller poolAddr mutation.actual_amount.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec entry.action.hub_asset snap
  let e4 ← HostBridge.emitEvent e3 [.symbol "supply".toUTF8] (.int128 .signed mutation.actual_amount.bv)
  ok (mutation, e4)

def withdrawFlow (caller poolAddr recipient : StellarAsset.Address) (isl : Bool) (env : EnvState)
    (entry : types.pool.PoolWithdrawEntry) :
    Result (ops.withdraw.WithdrawOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let out ← ops.withdraw.accounting () isl entry
  let e2 ← HostBridge.sacTransfer e1 poolAddr recipient out.net_transfer.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec entry.action.hub_asset out.snapshot
  let e4 ← HostBridge.emitEvent e3 [.symbol "withdraw".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

def borrowFlow (caller poolAddr : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolBorrowEntry) :
    Result (ops.borrow.BorrowOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let out ← ops.borrow.accounting () entry
  let e2 ← HostBridge.sacTransfer e1 poolAddr caller out.mutation.actual_amount.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec entry.action.hub_asset out.snapshot
  let e4 ← HostBridge.emitEvent e3 [.symbol "borrow".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

def repayFlow (caller poolAddr : StellarAsset.Address) (env : EnvState)
    (action : types.pool.PoolAction) :
    Result (ops.repay.RepayOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let out ← ops.repay.accounting () action
  let e2 ← HostBridge.sacTransfer e1 caller poolAddr out.mutation.actual_amount.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec action.hub_asset out.snapshot
  let e4 ← HostBridge.emitEvent e3 [.symbol "repay".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

theorem supplyFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (entry : types.pool.PoolSupplyEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (supplyFlow (.account caller) poolAddr) env entry = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [supplyFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem withdrawFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (poolAddr recipient : StellarAsset.Address) (isl : Bool)
    (env : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (withdrawFlow (.account caller) poolAddr recipient isl) env entry =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [withdrawFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem borrowFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (entry : types.pool.PoolBorrowEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (borrowFlow (.account caller) poolAddr) env entry = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [borrowFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem repayFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (action : types.pool.PoolAction)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (repayFlow (.account caller) poolAddr) env action = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [repayFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

private theorem sacTransfer_preserves_ctx {env next : EnvState} {sender dest : StellarAsset.Address}
    {amt : Int} (h : HostBridge.sacTransfer env sender dest amt = ok next) :
    next.ctx = env.ctx := by
  unfold HostBridge.sacTransfer HostBridge.liftHost at h
  cases hT : StellarAsset.transfer env.ctx env.state sender dest none amt with
  | error => simp [hT, Except.map, Result.fail_eq_vis] at h
  | ok st => simp [hT, Except.map] at h; subst next; rfl

private theorem requireAuth_preserves_ctx {env next : EnvState} {who : StellarAsset.Address}
    (h : HostBridge.requireAuth env who = ok next) : next.ctx = env.ctx := by
  unfold HostBridge.requireAuth HostBridge.liftHost at h
  cases hA : LedgerState.authorizeAddress env.ctx env.state who.toStrKey .current with
  | error => simp [hA, Except.map, Result.fail_eq_vis] at h
  | ok st => simp [hA, Except.map] at h; subst next; rfl

private theorem storageSet_preserves_ctx {Key Value DecodeError : Type} {env next : EnvState}
    {d : SorobanLean.Host.Storage.Durability}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} {v : Value} (h : HostBridge.storageSet env d codec k v = ok next) :
    next.ctx = env.ctx := by
  unfold HostBridge.storageSet at h
  cases hs : Storage.set env.ctx.storage env.state.store d codec k v with
  | error => simp [hs, Result.fail_eq_vis] at h
  | ok st => simp [hs] at h; subst next; rfl

private theorem step4_effects_isolated {env e1 e2 e3 next : EnvState}
    {authAddr sacFrom sacTo : StellarAsset.Address} {amt : Int}
    {hubKey : types.pool.HubAssetKey} {snap : types.pool.MarketStateSnapshot}
    {topic : String} {evVal : RuntimeVal}
    (h1 : HostBridge.requireAuth env authAddr = ok e1)
    (h2 : HostBridge.sacTransfer e1 sacFrom sacTo amt = ok e2)
    (h3 : HostBridge.storageSet e2 .persistent marketCodec hubKey snap = ok e3)
    (h4 : HostBridge.emitEvent e3 [.symbol topic.toUTF8] evVal = ok next) :
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol topic.toUTF8], evVal, false, true⟩] := by
  have hCtx1 := requireAuth_preserves_ctx h1
  have hCtx2 := sacTransfer_preserves_ctx h2
  have hCtx3 := storageSet_preserves_ctx h3
  obtain ⟨next', hEv, hList⟩ := HostBridge.emitEvent_appends e3 [.symbol topic.toUTF8] evVal
  rw [hEv] at h4
  simp only [ok.injEq] at h4
  subst h4
  refine ⟨fun slot hNonTemp hNonSac hNonMkt => ?_, ⟨e3.state.events.toList, by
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
    storageSet_preserves_other_slots h3 slot (by rw [hCtx2, hCtx1]; exact hNonMkt)
  have s2 : e2.state.store slot = e1.state.store slot :=
    HostBridge.sacTransfer_preserves_persistent_other_slots h2 slot hNonTemp
      (by intro owner; rw [hCtx1]; exact hNonSac owner)
  have s1 : e1.state.store slot = env.state.store slot :=
    (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot hNonNonce
  rw [s4, s3, s2, s1]

private theorem step3_no_transfer_effects_isolated {env e1 e2 next : EnvState}
    {authAddr : StellarAsset.Address}
    {hubKey : types.pool.HubAssetKey} {snap : types.pool.MarketStateSnapshot}
    {topic : String} {evVal : RuntimeVal}
    (h1 : HostBridge.requireAuth env authAddr = ok e1)
    (h2 : HostBridge.storageSet e1 .persistent marketCodec hubKey snap = ok e2)
    (h3 : HostBridge.emitEvent e2 [.symbol topic.toUTF8] evVal = ok next) :
    (∀ slot, slot.durability ≠ .temporary →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol topic.toUTF8], evVal, false, true⟩] := by
  have hCtx1 := requireAuth_preserves_ctx h1
  have hCtx2 := storageSet_preserves_ctx h2
  obtain ⟨next', hEv, hList⟩ := HostBridge.emitEvent_appends e2 [.symbol topic.toUTF8] evVal
  rw [hEv] at h3
  simp only [ok.injEq] at h3
  subst h3
  refine ⟨fun slot hNonTemp hNonMkt => ?_, ⟨e2.state.events.toList, by
    rw [hList, hCtx2, hCtx1]⟩⟩
  have hNonNonce : ∀ key, slot ≠ LedgerState.nonceSlot key := by
    intro key heq
    apply hNonTemp
    rw [heq, LedgerState.nonceSlot_durability]
  have s3 : next'.state.store slot = e2.state.store slot := by
    unfold HostBridge.emitEvent at hEv
    simp only [ok.injEq] at hEv
    subst hEv
    rfl
  have s2 : e2.state.store slot = e1.state.store slot :=
    storageSet_preserves_other_slots h2 slot (by rw [hCtx1]; exact hNonMkt)
  have s1 : e1.state.store slot = env.state.store slot :=
    (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot hNonNonce
  rw [s3, s2, s1]

private theorem step4_opt_transfer_effects_isolated {env e1 e2 e3 next : EnvState}
    {authAddr sacFrom sacTo : StellarAsset.Address} {amt : Int}
    {hubKey : types.pool.HubAssetKey} {snap : types.pool.MarketStateSnapshot}
    {topic : String} {evVal : RuntimeVal}
    (h1 : HostBridge.requireAuth env authAddr = ok e1)
    (h2 : (if amt = 0 then ok e1 else HostBridge.sacTransfer e1 sacFrom sacTo amt) = ok e2)
    (h3 : HostBridge.storageSet e2 .persistent marketCodec hubKey snap = ok e3)
    (h4 : HostBridge.emitEvent e3 [.symbol topic.toUTF8] evVal = ok next) :
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol topic.toUTF8], evVal, false, true⟩] := by
  by_cases hz : amt = 0
  · simp only [hz, ↓reduceIte, ok.injEq] at h2
    subst h2
    have hIso := step3_no_transfer_effects_isolated h1 h3 h4
    exact ⟨fun slot hNonTemp _ hNonMkt => hIso.1 slot hNonTemp hNonMkt, hIso.2⟩
  · simp only [hz, ↓reduceIte] at h2
    exact step4_effects_isolated h1 h2 h3 h4

theorem supplyFlow_accounting_and_isolation (caller poolAddr : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market () entry.action.hub_asset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hfit : ∃ q : Int, FixedPoint.Spec.IsFloor
      (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
      c.supply_index.val q ∧ q < 2^127)
    (mutation : types.pool.PoolPositionMutation)
    (hFlow : supplyFlow caller poolAddr env entry = ok (mutation, next)) :
    (0 < entry.action.amount.val →
      entry.action.position.scaled_amount.val < mutation.position.scaled_amount.val) ∧
    (¬ 0 < entry.action.amount.val →
      mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val) ∧
    mutation.actual_amount = entry.action.amount ∧
    PoolAeneas.Proofs.IndexInRange mutation.market_index ∧
    mutation.asset_decimals.val ≤ 18 ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey entry.action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "supply".toUTF8], .int128 .signed mutation.actual_amount.bv,
        false, true⟩] := by
  unfold supplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨mutation', snap⟩, hSup, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hSum := PoolAeneas.Proofs.supply_summary_holds () entry c hsync hinv hdec hA hfit (mutation', snap) hSup
  have hIso := step4_effects_isolated h1 h2 h3 h4
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2, hIso.1, hIso.2⟩

theorem withdrawFlow_accounting_and_isolation (caller poolAddr recipient : StellarAsset.Address)
    (isl : Bool) (env next : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market () entry.action.hub_asset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (out : ops.withdraw.WithdrawOutcome)
    (hFlow : withdrawFlow caller poolAddr recipient isl env entry = ok (out, next)) :
    0 ≤ out.mutation.position.scaled_amount.val ∧
    (0 < entry.action.amount.val → 0 < entry.action.position.scaled_amount.val →
      out.mutation.position.scaled_amount.val < entry.action.position.scaled_amount.val) ∧
    (entry.action.position.scaled_amount.val ≤ 0 →
      out.mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val) ∧
    0 ≤ out.mutation.actual_amount.val ∧ out.mutation.actual_amount.val ≤ entry.action.amount.val ∧
    PoolAeneas.Proofs.IndexInRange out.mutation.market_index ∧
    out.mutation.asset_decimals.val ≤ 18 ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey entry.action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "withdraw".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold withdrawFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', hWd, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hSum := PoolAeneas.Proofs.withdraw_summary_partial_nofit () isl entry c hsync hinv hdec out' hWd
  have hPoolInv := PoolAeneas.Proofs.withdraw_poolInv_nofit () isl entry c hsync hinv hdec out' hWd
  have hIso := step4_effects_isolated h1 h2 h3 h4
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2.1, hSum.2.2.2.2.2.1,
    hSum.2.2.2.2.2.2, hPoolInv, hIso.1, hIso.2⟩

theorem borrowFlow_accounting_and_isolation (caller poolAddr : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market () entry.action.hub_asset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (out : ops.borrow.BorrowOutcome)
    (hFlow : borrowFlow caller poolAddr env entry = ok (out, next)) :
    0 < entry.action.amount.val ∧
    entry.action.position.scaled_amount.val < out.mutation.position.scaled_amount.val ∧
    out.mutation.actual_amount = entry.action.amount ∧
    PoolAeneas.Proofs.IndexInRange out.mutation.market_index ∧
    out.mutation.asset_decimals.val ≤ 18 ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey entry.action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "borrow".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold borrowFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', hBor, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hSum := PoolAeneas.Proofs.borrow_summary_holds () entry c hsync hinv hdec hA out' hBor
  have hIso := step4_effects_isolated h1 h2 h3 h4
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2, hIso.1, hIso.2⟩

theorem repayFlow_accounting_and_isolation (caller poolAddr : StellarAsset.Address)
    (env next : EnvState) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hsync : ops.synced_market () action.hub_asset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (out : ops.repay.RepayOutcome)
    (hFlow : repayFlow caller poolAddr env action = ok (out, next)) :
    0 ≤ out.mutation.actual_amount.val ∧
    out.mutation.actual_amount.val ≤ action.amount.val ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "repay".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold repayFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', hRep, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hSum := PoolAeneas.Proofs.repay_summary_holds_nofit () action c hsync hinv hdec out' hRep
  have hIso := step4_effects_isolated h1 h2 h3 h4
  exact ⟨hSum.1, hSum.2, hIso.1, hIso.2⟩

/-! ### Remaining 5 Pool Operations (`net_settle`, `seize`, `recapitalize`, `strategy`, `revenue`) -/

def netSettleFlow (caller : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolNetSettleEntry) :
    Result (types.pool.PoolNetSettleResult × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let (res, snap) ← ops.net_settle.apply () entry
  let e2 ← HostBridge.storageSet e1 .persistent marketCodec entry.hub_asset snap
  let e3 ← HostBridge.emitEvent e2 [.symbol "net_settle".toUTF8]
    (.int128 .signed res.settled_amount.bv)
  ok (res, e3)

def seizeFlow (caller : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolSeizeEntry) :
    Result (types.pool.MarketStateSnapshot × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let snap ← ops.seize.apply () entry
  let e2 ← HostBridge.storageSet e1 .persistent marketCodec entry.hub_asset snap
  let e3 ← HostBridge.emitEvent e2 [.symbol "seize".toUTF8]
    (.int128 .signed entry.position.scaled_amount.bv)
  ok (snap, e3)

def recapitalizeFlow (caller poolAddr payer : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env : EnvState) (amount : Std.I128) :
    Result (ops.recapitalize.RecapitalizationOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let out ← ops.recapitalize.accounting () hubAsset amount
  let snap ← market_cache.report.Cache.snapshot out.cache
  let e2 ← if out.refund.val = 0 then ok e1
    else HostBridge.sacTransfer e1 poolAddr payer out.refund.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec hubAsset snap
  let e4 ← HostBridge.emitEvent e3 [.symbol "recapitalize".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

def strategyFlow (caller poolAddr receiver : StellarAsset.Address) (chargeFee : Bool)
    (env : EnvState) (action : types.pool.PoolAction) :
    Result (ops.strategy.StrategyOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let out ← ops.strategy.accounting () action chargeFee
  let snap ← market_cache.report.Cache.snapshot out.cache
  let e2 ← HostBridge.sacTransfer e1 poolAddr receiver out.mutation.amount_received.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec action.hub_asset snap
  let e4 ← HostBridge.emitEvent e3 [.symbol "strategy".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

def revenueFlow (caller poolAddr owner : StellarAsset.Address) (env : EnvState)
    (hubAsset : types.pool.HubAssetKey) :
    Result (ops.revenue.RevenueOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let out ← ops.revenue.accounting () hubAsset
  let snap ← market_cache.report.Cache.snapshot out.cache
  let e2 ← if out.mutation.actual_amount.val = 0 then ok e1
    else HostBridge.sacTransfer e1 poolAddr owner out.mutation.actual_amount.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec hubAsset snap
  let e4 ← HostBridge.emitEvent e3 [.symbol "claim_revenue".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

theorem netSettleFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (env : EnvState) (entry : types.pool.PoolNetSettleEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (netSettleFlow (.account caller)) env entry = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [netSettleFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem seizeFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (env : EnvState) (entry : types.pool.PoolSeizeEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (seizeFlow (.account caller)) env entry = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [seizeFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem recapitalizeFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (poolAddr payer : StellarAsset.Address) (hubAsset : types.pool.HubAssetKey)
    (env : EnvState) (amount : Std.I128)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (recapitalizeFlow (.account caller) poolAddr payer hubAsset) env amount =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [recapitalizeFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem strategyFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (poolAddr receiver : StellarAsset.Address) (chargeFee : Bool)
    (env : EnvState) (action : types.pool.PoolAction)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (strategyFlow (.account caller) poolAddr receiver chargeFee) env action =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [strategyFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem revenueFlow_unauthorized_rollback (caller : SourceAccountAuth.Account)
    (poolAddr owner : StellarAsset.Address) (env : EnvState)
    (hubAsset : types.pool.HubAssetKey)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (revenueFlow (.account caller) poolAddr owner) env hubAsset =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [revenueFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem netSettleFlow_accounting_and_isolation (caller : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolNetSettleEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market () entry.hub_asset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hposS : entry.supply_position.scaled_amount.val ≤ c.supplied.val)
    (hposD : entry.debt_position.scaled_amount.val ≤ c.borrowed.val)
    (hV : PoolAeneas.Proofs.ValueCeil c)
    (res : types.pool.PoolNetSettleResult)
    (hFlow : netSettleFlow caller env entry = ok (res, next)) :
    0 ≤ res.settled_amount.val ∧ res.settled_amount.val ≤ entry.amount.val ∧
    0 ≤ res.supply_position.scaled_amount.val ∧
    res.supply_position.scaled_amount.val ≤ entry.supply_position.scaled_amount.val ∧
    0 ≤ res.debt_position.scaled_amount.val ∧
    res.debt_position.scaled_amount.val ≤ entry.debt_position.scaled_amount.val ∧
    (0 < res.settled_amount.val →
      res.supply_position.scaled_amount.val < entry.supply_position.scaled_amount.val ∧
      res.debt_position.scaled_amount.val < entry.debt_position.scaled_amount.val) ∧
    (res.settled_amount.val = 0 →
      res.supply_position.scaled_amount.val = entry.supply_position.scaled_amount.val ∧
      res.debt_position.scaled_amount.val = entry.debt_position.scaled_amount.val) ∧
    PoolAeneas.Proofs.IndexInRange res.market_index ∧
    (∃ c' : market_cache.Cache,
      PoolAeneas.Proofs.PoolInv c' ∧ PoolAeneas.Proofs.SharesInv c' ∧
      PoolAeneas.Proofs.ValueCeil c' ∧ 0 ≤ c'.cash.val ∧ c'.cash = c.cash ∧
      ¬ (c'.supplied.val = 0 ∧ c'.borrowed.val ≠ 0) ∧
      c'.supplied.val = c.supplied.val -
        (entry.supply_position.scaled_amount.val - res.supply_position.scaled_amount.val) ∧
      c'.borrowed.val = c.borrowed.val -
        (entry.debt_position.scaled_amount.val - res.debt_position.scaled_amount.val)) ∧
    (∀ slot, slot.durability ≠ .temporary →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey entry.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "net_settle".toUTF8],
        .int128 .signed res.settled_amount.bv, false, true⟩] := by
  unfold netSettleFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨res', snap⟩, hNS, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hfitS := hV.1.fits_floor (by have := hinv.si_lo; omega) hposS
  have hfitD := hV.2.fits_ceil (by have := hinv.bi_lo; omega) hposD
  obtain ⟨_, _, _, hg0, hgle, hns0, hnsle, hnd0, hndle, hpos, hzero, _, hidx,
    c', _, hinv', h09, hsup', hbor', hc'eq⟩ :=
    PoolAeneas.Proofs.net_settle_apply_spec () entry c hsync hinv hdec hfitS hfitD (res', snap) hNS
  have hCeil' : PoolAeneas.Proofs.ValueCeil c' := by
    have hsi := hinv.si_lo
    have hbi := hinv.bi_lo
    refine hV.of_le ?_ ?_
    · rw [show c'.supply_index = c.supply_index by rw [hc'eq]]
      exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)
    · rw [show c'.borrow_index = c.borrow_index by rw [hc'eq]]
      exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)
  have hIso := step3_no_transfer_effects_isolated h1 h2 h3
  exact ⟨hg0, hgle, hns0, hnsle, hnd0, hndle, hpos, hzero,
    by rw [hidx]; exact PoolAeneas.Proofs.indexOf_inRange hinv,
    ⟨c', hinv', hinv'.shares, hCeil', hinv'.cash, by rw [hc'eq], h09, hsup', hbor'⟩,
    hIso.1, hIso.2⟩

theorem seizeFlow_accounting_and_isolation (caller : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolSeizeEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market () entry.hub_asset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hV : PoolAeneas.Proofs.ValueCeil c)
    (snap : types.pool.MarketStateSnapshot)
    (hFlow : seizeFlow caller env entry = ok (snap, next)) :
    0 ≤ entry.position.scaled_amount.val ∧
    (∃ c' : market_cache.Cache,
      snap = PoolAeneas.Proofs.snapOf c' ∧
      PoolAeneas.Proofs.PoolInv c' ∧ PoolAeneas.Proofs.SharesInv c' ∧
      PoolAeneas.Proofs.ValueCeil c' ∧ 0 ≤ c'.cash.val ∧ c'.cash = c.cash ∧
      (entry.side = .Deposit →
        c'.revenue.val = c.revenue.val + entry.position.scaled_amount.val ∧
        c'.supplied = c.supplied) ∧
      (entry.side = .Borrow →
        c'.borrowed.val = c.borrowed.val - entry.position.scaled_amount.val ∧
        c'.supply_index.val ≤ c.supply_index.val)) ∧
    (∀ slot, slot.durability ≠ .temporary →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey entry.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "seize".toUTF8],
        .int128 .signed entry.position.scaled_amount.bv, false, true⟩] := by
  unfold seizeFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap', hSz, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hp0, c', hsnap, hinv', hcash, hdep, hbor⟩ :=
    PoolAeneas.Proofs.seize_apply_spec () entry c hsync hinv hV.supply_value_fits snap' hSz
  have hCeil' : PoolAeneas.Proofs.ValueCeil c' := by
    have hsh := hinv.shares
    unfold PoolAeneas.Proofs.SharesInv at hsh
    have hbi := hinv.bi_lo
    cases hside : entry.side with
    | Deposit =>
      obtain ⟨_, hce⟩ := hdep hside
      refine hV.of_le ?_ ?_
      · rw [show c'.supplied = c.supplied by rw [hce],
            show c'.supply_index = c.supply_index by rw [hce]]
      · rw [show c'.borrowed = c.borrowed by rw [hce],
            show c'.borrow_index = c.borrow_index by rw [hce]]
    | Borrow =>
      obtain ⟨hb, hsile, hce⟩ := hbor hside
      refine hV.of_le ?_ ?_
      · rw [show c'.supplied = c.supplied by rw [hce]]
        exact Int.mul_le_mul_of_nonneg_left hsile (by omega)
      · rw [show c'.borrow_index = c.borrow_index by rw [hce]]
        exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)
  have hIso := step3_no_transfer_effects_isolated h1 h2 h3
  exact ⟨hp0, ⟨c', hsnap, hinv', hinv'.shares, hCeil', hinv'.cash, hcash,
    fun hs => ⟨(hdep hs).1, by rw [(hdep hs).2]⟩,
    fun hs => ⟨(hbor hs).1, (hbor hs).2.1⟩⟩,
    hIso.1, hIso.2⟩

theorem recapitalizeFlow_accounting_and_isolation (caller poolAddr payer : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env next : EnvState) (amount : Std.I128)
    (c : market_cache.Cache) (hsync : ops.synced_market () hubAsset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hV : PoolAeneas.Proofs.ValueCeil c)
    (out : ops.recapitalize.RecapitalizationOutcome)
    (hFlow : recapitalizeFlow caller poolAddr payer hubAsset env amount = ok (out, next)) :
    0 ≤ amount.val ∧
    (∃ sf : Std.I128, guards.backing_shortfall c = ok sf ∧ 0 ≤ sf.val ∧
      out.mutation.actual_amount.val = min amount.val sf.val) ∧
    0 ≤ out.mutation.actual_amount.val ∧ out.mutation.actual_amount.val ≤ amount.val ∧
    0 ≤ out.refund.val ∧ out.refund.val = amount.val - out.mutation.actual_amount.val ∧
    out.cache.cash.val = c.cash.val + out.mutation.actual_amount.val ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧ PoolAeneas.Proofs.SharesInv out.cache ∧
    PoolAeneas.Proofs.ValueCeil out.cache ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubAsset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "recapitalize".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold recapitalizeFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', hRec, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, hSnap, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hamt, hsf, hact0, hactle, href, hcash, _, hinv'⟩ :=
    PoolAeneas.Proofs.recapitalize_accounting_spec () hubAsset amount c hsync hinv out' hRec
  have hCeil' := PoolAeneas.Proofs.recapitalize_keeps_ceiling () hubAsset amount c hsync hinv hV out' hRec
  have hIso := step4_opt_transfer_effects_isolated h1 h2 h3 h4
  exact ⟨hamt, hsf, hact0, hactle, by omega, href, hcash, hinv', hinv'.shares, hCeil',
    hIso.1, hIso.2⟩

theorem strategyFlow_accounting_and_isolation (caller poolAddr receiver : StellarAsset.Address)
    (chargeFee : Bool) (env next : EnvState) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hsync : ops.synced_market () action.hub_asset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hpar : PoolAeneas.Proofs.ParamsOk c)
    (hA : action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (out : ops.strategy.StrategyOutcome)
    (hFlow : strategyFlow caller poolAddr receiver chargeFee env action = ok (out, next)) :
    0 < action.amount.val ∧ 0 ≤ action.position.scaled_amount.val ∧
    0 ≤ out.fee.val ∧ out.fee.val ≤ action.amount.val ∧
    (chargeFee = false → out.fee.val = 0) ∧
    action.position.scaled_amount.val < out.mutation.position.scaled_amount.val ∧
    out.mutation.actual_amount = action.amount ∧
    out.mutation.amount_received.val = action.amount.val - out.fee.val ∧
    PoolAeneas.Proofs.IndexInRange out.mutation.market_index ∧
    out.mutation.asset_decimals.val ≤ 18 ∧
    out.cache.cash.val = c.cash.val - (action.amount.val - out.fee.val) ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧ PoolAeneas.Proofs.SharesInv out.cache ∧
    PoolAeneas.Proofs.ValueCeil out.cache ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "strategy".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold strategyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', hStrat, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hamt, hpos, _, hf0, hfle, hfz, minted, _, hm0, hpos', hact, hrec, hidx, hdec',
    hinv', _, _, hcash, _, _⟩ :=
    PoolAeneas.Proofs.strategy_accounting_spec () action chargeFee c hsync hinv hpar hA out' hStrat
  have hCeil' := PoolAeneas.Proofs.strategy_keeps_ceiling () action chargeFee c hsync hinv hpar hA out' hStrat
  have hIso := step4_effects_isolated h1 h2 h3 h4
  exact ⟨hamt, hpos, hf0, hfle, hfz, by omega, hact, hrec,
    by rw [hidx]; exact PoolAeneas.Proofs.indexOf_inRange hinv,
    by rw [hdec']; exact hpar.1,
    hcash, hinv', hinv'.shares, hCeil', hIso.1, hIso.2⟩

theorem revenueFlow_accounting_and_isolation (caller poolAddr owner : StellarAsset.Address)
    (env next : EnvState) (hubAsset : types.pool.HubAssetKey)
    (c : market_cache.Cache) (hsync : ops.synced_market () hubAsset = ok c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 27)
    (hV : PoolAeneas.Proofs.ValueCeil c)
    (out : ops.revenue.RevenueOutcome)
    (hFlow : revenueFlow caller poolAddr owner env hubAsset = ok (out, next)) :
    0 ≤ out.mutation.actual_amount.val ∧ out.mutation.actual_amount.val ≤ c.cash.val ∧
    out.cache.cash.val = c.cash.val - out.mutation.actual_amount.val ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧ PoolAeneas.Proofs.SharesInv out.cache ∧
    PoolAeneas.Proofs.ValueCeil out.cache ∧
    ¬ (out.cache.supplied.val = 0 ∧ out.cache.borrowed.val ≠ 0) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ addr, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key addr)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubAsset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "claim_revenue".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold revenueFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', hRev, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hfit := hV.revenue_fits hinv.shares (by have := hinv.si_lo; omega)
  obtain ⟨T, c1, _, hcr, hact0, hactle, _, hcash, _, hinv', h09⟩ :=
    PoolAeneas.Proofs.revenue_accounting_spec () hubAsset c hsync hinv hdec hfit out' hRev
  have hc1cash : c1.cash = c.cash := by
    obtain ⟨_, _, _, _, _, hz, hp⟩ := hcr
    rcases lt_or_eq_of_le hact0 with hpos | he
    · obtain ⟨_, _, _, _, _, hce, _⟩ := hp hpos; rw [hce]
    · rw [hz he.symm]
  have hCeil' := PoolAeneas.Proofs.revenue_keeps_ceiling () hubAsset c hsync hinv hdec hV out' hRev
  have hIso := step4_opt_transfer_effects_isolated h1 h2 h3 h4
  exact ⟨hact0, hactle, by rw [hcash, hc1cash], hinv', hinv'.shares, hCeil', h09,
    hIso.1, hIso.2⟩

/-! ## 3. Flash-Loan Cross-Contract Reentrancy, Rollback & Non-Vacuity -/

theorem flashCallback_reentry_prohibited (env : EnvState) (poolId : Auth.ContractId)
    (func : String) (args : List RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (reentrant : (LedgerState.reentryDistance env.state.activeFrames poolId).isSome) :
    HostBridge.invokeContract env poolId func args body = .fail .panic :=
  HostBridge.invokeContract_reentry_prohibited_fails env poolId func args body reentrant

theorem flashCallback_try_recovers_contractError (env : EnvState) (receiverId : Auth.ContractId)
    (func : String) (args : List RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (code : UInt32) (rolledBack : LedgerState.State)
    (hCall : LedgerState.call .prohibited receiverId func args body env.state =
      (.error (.contractError code), rolledBack)) :
    HostBridge.tryInvokeContract env receiverId func args body =
      ok (.error (.contract code), { env with state := rolledBack }) :=
  HostBridge.tryInvokeContract_recovers_contractError env receiverId func args body code rolledBack hCall

theorem flashCallback_nonRecoverable_panics (env : EnvState) (receiverId : Auth.ContractId)
    (func : String) (args : List RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (err : HostError) (rolledBack : LedgerState.State)
    (hNon : HostError.recoveryCode err = none)
    (hCall : LedgerState.call .prohibited receiverId func args body env.state =
      (.error err, rolledBack)) :
    HostBridge.tryInvokeContract env receiverId func args body = .fail .panic :=
  HostBridge.tryInvokeContract_nonRecoverable_panics env receiverId func args body err rolledBack hNon hCall

/-- Non-vacuity witness: concrete flash-loan terms (`amount = 10000, fee = 50 bps`)
combined with `HostBridge.emitEvent` succeed concretely with exact balance
reconciliation and appended event (`inSuccessfulCall = true`). -/
theorem flashTerms_and_host_nonvacuous (env : EnvState) :
    ∃ terms next,
      ops.flash.terms () 10000#i128 50#u32 50000#i128 = ok terms ∧
      terms.fee.val = 50 ∧
      terms.balance_after_payout.val + terms.total_repayment.val =
        terms.balance_after_repayment.val ∧
      HostBridge.emitEvent env [.symbol "flash_loan".toUTF8]
        (.int128 .signed terms.fee.bv) = ok next ∧
      next.state.events.toList = env.state.events.toList ++
        [⟨env.ctx.contractId, [.symbol "flash_loan".toUTF8],
          .int128 .signed terms.fee.bv, false, true⟩] := by
  have hSpec := PoolAeneas.Proofs.terms_spec () 10000#i128 50#u32 50000#i128
    (by decide) (by decide) (by decide) (by decide)
  obtain ⟨terms, hOk, h, hh, hEq, _, _, _, _, _, _, hBal⟩ := PoolAeneas.Proofs.spec_imp_eq_ok hSpec
  have h50 : h = 50 := by
    unfold FixedPoint.HalfUpSpec.IsHalfUp at hh
    have h1 : (10000#i128).val = 10000 := by decide
    have h2 : (50#u32).val = 50 := by decide
    rw [h1, h2] at hh
    omega
  have hFee : terms.fee.val = 50 := by
    have h2 : (50#u32).val = 50 := by decide
    rw [hEq, h50, h2]
    decide
  obtain ⟨next, hEv, hEvList⟩ :=
    HostBridge.emitEvent_appends env [.symbol "flash_loan".toUTF8] (.int128 .signed terms.fee.bv)
  exact ⟨terms, next, hOk, hFee, hBal, hEv, hEvList⟩

/-! ## 4. SAC Token Balance Conservation & Self-Transfer Preservation -/

/-- Mathematical token balance stored in a contract's persistent SAC balance slot
(`0` when the entry is absent). -/
def sacBalanceVal : Option SacContractBalance.BalanceValue → Int
  | some v => v.amount
  | none => 0

private theorem marketKey_ne_sacBalanceKey (hubKey : types.pool.HubAssetKey)
    (owner : Auth.ContractId) :
    marketCodec.encodeKey hubKey ≠ SacContractBalance.key owner := by
  intro h
  simp only [marketCodec, SacContractBalance.key, RuntimeVal.vector.injEq, List.cons.injEq,
    RuntimeVal.symbol.injEq] at h
  exact absurd h.1 (by decide)

private theorem sacRead_congr_slot {ctx : LedgerState.StorageContext}
    {s1 s2 : LedgerState.Store} {owner : Auth.ContractId}
    (hEq : s2 (ctx.slot .persistent (SacContractBalance.key owner)) =
           s1 (ctx.slot .persistent (SacContractBalance.key owner))) :
    SacContractBalance.read ctx s2 owner = SacContractBalance.read ctx s1 owner := by
  simp only [SacContractBalance.read, SacContractBalance.readRaw,
    SacContractBalance.readLedgerSlot, SorobanLean.Host.Storage.valueAt, hEq]

private theorem sacTransfer_ok_elim {env next : EnvState}
    {sender dest : StellarAsset.Address} {amt : Int}
    (h : HostBridge.sacTransfer env sender dest amt = ok next) :
    ∃ st, StellarAsset.transfer env.ctx env.state sender dest none amt = .ok st ∧
      next = { env with state := st } := by
  unfold HostBridge.sacTransfer HostBridge.liftHost at h
  cases hTr : StellarAsset.transfer env.ctx env.state sender dest none amt with
  | error => simp [hTr, Except.map, Result.fail_eq_vis] at h
  | ok st => simp [hTr, Except.map] at h; exact ⟨st, rfl, h.symm⟩

private theorem stellarTransfer_decomp {ctx : LedgerState.Context}
    {before after : LedgerState.State} {sender dest : StellarAsset.Address}
    {mux : Option (BitVec 64)} {amt : Int}
    (h : StellarAsset.transfer ctx before sender dest mux amt = .ok after) :
    0 ≤ amt ∧ ∃ checked live spent received events,
      StellarAsset.authorize before sender (some ctx) = .ok checked ∧
      StellarAsset.extend ctx checked = .ok live ∧
      StellarAsset.spend ctx live sender amt = .ok spent ∧
      StellarAsset.receive ctx spent dest amt = .ok received ∧
      StellarAsset.transferEvent ctx received sender dest mux amt = .ok events ∧
      after = { received with events } := by
  unfold StellarAsset.transfer at h
  split at h
  · contradiction
  · rename_i hNeg
    obtain ⟨checked, hAuth, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨live, hExt, h⟩ := SacContractBalance.successfulBind h
    change (do
      let spent ← StellarAsset.spend ctx live sender amt
      let received ← StellarAsset.receive ctx spent dest amt
      let events ← StellarAsset.transferEvent ctx received sender dest mux amt
      pure { received with events }) = .ok after at h
    obtain ⟨spent, hSpend, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨received, hRec, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨events, hEv, hDone⟩ := SacContractBalance.successfulBind h
    cases hDone
    exact ⟨Int.not_lt.mp hNeg, checked, live, spent, received, events,
      hAuth, hExt, hSpend, hRec, hEv, rfl⟩

private theorem stellarExtend_store {ctx : LedgerState.Context}
    {before after : LedgerState.State}
    (h : StellarAsset.extend ctx before = .ok after) :
    after.store = before.store := by
  unfold StellarAsset.extend at h
  obtain ⟨_, _, hDone⟩ := SacContractBalance.successfulBind h
  cases hDone; rfl

/-- Core SAC contract-to-contract balance conservation for `HostBridge.sacTransfer`:
for any two contract addresses (distinct or equal, existing or absent balance slots),
a successful `sacTransfer` preserves the sum of balances, moves exact `amt` when
distinct, and leaves the balance unchanged on self-transfer. -/
theorem sacTransfer_contract_conserves_sum {env next : EnvState}
    {fromId toId : Auth.ContractId} {amt : Int}
    {fromOpt toOpt : Option SacContractBalance.BalanceValue}
    (hT : HostBridge.sacTransfer env (.contract fromId) (.contract toId) amt = ok next)
    (hFrom : SacContractBalance.read env.ctx.storage env.state.store fromId = .ok fromOpt)
    (hTo : SacContractBalance.read env.ctx.storage env.state.store toId = .ok toOpt) :
    0 ≤ amt ∧
    ∃ fromOpt' toOpt',
      SacContractBalance.read next.ctx.storage next.state.store fromId = .ok fromOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store toId = .ok toOpt' ∧
      (fromId ≠ toId →
        sacBalanceVal fromOpt' = sacBalanceVal fromOpt - amt ∧
        sacBalanceVal toOpt' = sacBalanceVal toOpt + amt) ∧
      (fromId = toId →
        sacBalanceVal fromOpt' = sacBalanceVal fromOpt ∧
        sacBalanceVal toOpt' = sacBalanceVal toOpt) ∧
      sacBalanceVal fromOpt' + sacBalanceVal toOpt' =
        sacBalanceVal fromOpt + sacBalanceVal toOpt := by
  obtain ⟨st, hTr, rfl⟩ := sacTransfer_ok_elim hT
  obtain ⟨hNonneg, checked, live, spent, received, events, hAuth, hExt, hSpend, hRec, _, rfl⟩ :=
    stellarTransfer_decomp hTr
  have hNonNonce := (LedgerState.authorizeAddressOpt_default_preserves hAuth).2
  have hLiveSlot : ∀ owner,
      live.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) := by
    intro owner
    rw [stellarExtend_store hExt]
    exact hNonNonce _ fun key hEq => by
      have hDur := congrArg SorobanLean.Host.Storage.Slot.durability hEq
      simp [SorobanLean.Host.Storage.Context.slot, LedgerState.nonceSlot_durability] at hDur
  have hFromLive : SacContractBalance.read env.ctx.storage live.store fromId = .ok fromOpt := by
    rw [sacRead_congr_slot (hLiveSlot fromId)]; exact hFrom
  have hToLive : SacContractBalance.read env.ctx.storage live.store toId = .ok toOpt := by
    rw [sacRead_congr_slot (hLiveSlot toId)]; exact hTo
  obtain ⟨spentStore, hSpendSt, hSpEq⟩ := SacContractBalance.map_eq_ok hSpend
  obtain ⟨recStore, hRecSt, hRcEq⟩ := SacContractBalance.map_eq_ok hRec
  have hSpStore : spent.store = spentStore := by rw [← hSpEq]
  have hRecStore : received.store = recStore := by rw [← hRcEq]
  rw [hSpStore] at hRecSt
  -- Analyze `spend` on `fromId`
  have hSpendAnalysis :
      ∃ midFromOpt,
        SacContractBalance.read env.ctx.storage spentStore fromId = .ok midFromOpt ∧
        sacBalanceVal midFromOpt = sacBalanceVal fromOpt - amt ∧
        (fromOpt = none → amt = 0 ∧ midFromOpt = none) := by
    have hSp := hSpendSt
    unfold SacContractBalance.spend SacContractBalance.spendWithoutAuthorization at hSp
    obtain ⟨_, _, hSp⟩ := SacContractBalance.successfulBind hSp
    rw [hFromLive] at hSp
    simp only [Bind.bind, Except.bind] at hSp
    cases fromOpt with
    | none =>
      by_cases hPos : amt > 0
      · simp [hPos, throw, throwThe, MonadExceptOf.throw] at hSp
      · simp only [hPos, ↓reduceIte, Pure.pure, Except.pure, Except.ok.injEq] at hSp
        subst hSp
        have hZero : amt = 0 := by omega
        exact ⟨none, hFromLive, by simp [sacBalanceVal, hZero], fun _ => ⟨hZero, rfl⟩⟩
    | some v =>
      by_cases hLt : v.amount < amt
      · simp [hLt, throw, throwThe, MonadExceptOf.throw] at hSp
      · by_cases hFits : SacContractBalance.Fits (v.amount - amt)
        · simp only [hLt, hFits, ↓reduceIte] at hSp
          have hRead := (SacContractBalance.write_read_and_balance env.ctx.storage env.ctx.time
            live.store spentStore fromId { v with amount := v.amount - amt } hFits hSp).1
          exact ⟨some { v with amount := v.amount - amt }, hRead, by simp [sacBalanceVal],
            fun h => by cases h⟩
        · simp [hLt, hFits, throw, throwThe, MonadExceptOf.throw] at hSp
  obtain ⟨midFromOpt, hMidFrom, hMidFromVal, hNoneZero⟩ := hSpendAnalysis
  -- Helper: analyze `receive` on `toId` given pre-receive read `midToOpt`
  have hRecAnalysis : ∀ midToOpt,
      SacContractBalance.read env.ctx.storage spentStore toId = .ok midToOpt →
      ∃ postToOpt,
        SacContractBalance.read env.ctx.storage recStore toId = .ok postToOpt ∧
        sacBalanceVal postToOpt = sacBalanceVal midToOpt + amt := by
    intro midToOpt hMidTo
    have hRc := hRecSt
    unfold SacContractBalance.receive at hRc
    obtain ⟨_, _, hRc⟩ := SacContractBalance.successfulBind hRc
    rw [hMidTo] at hRc
    simp only [Bind.bind, Except.bind] at hRc
    cases midToOpt with
    | none =>
      obtain ⟨v0, hMap, hRc⟩ := SacContractBalance.successfulBind hRc
      obtain ⟨flag, _, rfl⟩ := SacContractBalance.map_eq_ok hMap
      simp only [Int.zero_add] at hRc
      by_cases hFits : SacContractBalance.Fits amt
      · simp only [hFits, ↓reduceIte] at hRc
        have hRead := (SacContractBalance.write_read_and_balance env.ctx.storage env.ctx.time
          spentStore recStore toId ⟨amt, true, flag⟩ hFits hRc).1
        exact ⟨some ⟨amt, true, flag⟩, hRead, by simp [sacBalanceVal]⟩
      · simp [hFits, throw, throwThe, MonadExceptOf.throw] at hRc
    | some w =>
      simp only [Pure.pure, Except.pure] at hRc
      by_cases hFits : SacContractBalance.Fits (w.amount + amt)
      · simp only [hFits, ↓reduceIte] at hRc
        have hRead := (SacContractBalance.write_read_and_balance env.ctx.storage env.ctx.time
          spentStore recStore toId { w with amount := w.amount + amt } hFits hRc).1
        exact ⟨some { w with amount := w.amount + amt }, hRead, by simp [sacBalanceVal]⟩
      · simp [hFits, throw, throwThe, MonadExceptOf.throw] at hRc
  refine ⟨hNonneg, ?_⟩
  by_cases hSame : fromId = toId
  · subst hSame
    have hEqOpt : toOpt = fromOpt := Except.ok.inj (hTo.symm.trans hFrom)
    rw [hEqOpt]
    obtain ⟨postOpt, hPost, hPostVal⟩ := hRecAnalysis midFromOpt hMidFrom
    have hPostEq : sacBalanceVal postOpt = sacBalanceVal fromOpt := by omega
    exact ⟨postOpt, postOpt, by simpa [hRecStore] using hPost, by simpa [hRecStore] using hPost,
      fun hNe => absurd rfl hNe, fun _ => ⟨hPostEq, hPostEq⟩, by omega⟩
  · have hSlotNe1 : env.ctx.storage.slot .persistent (SacContractBalance.key toId) ≠
        env.ctx.storage.slot .persistent (SacContractBalance.key fromId) := by
      intro hEq
      have hKey := congrArg SorobanLean.Host.Storage.Slot.key hEq
      exact hSame (SacContractBalance.key_injective hKey).symm
    have hSlotNe2 : env.ctx.storage.slot .persistent (SacContractBalance.key fromId) ≠
        env.ctx.storage.slot .persistent (SacContractBalance.key toId) := fun h => hSlotNe1 h.symm
    have hMidTo : SacContractBalance.read env.ctx.storage spentStore toId = .ok toOpt := by
      rw [sacRead_congr_slot (SacContractBalance.spend_preserves_other_slot _ _ _ _ _ _ _
        hSpendSt _ hSlotNe1)]
      exact hToLive
    obtain ⟨postToOpt, hPostTo, hPostToVal⟩ := hRecAnalysis toOpt hMidTo
    have hPostFrom : SacContractBalance.read env.ctx.storage recStore fromId = .ok midFromOpt := by
      rw [sacRead_congr_slot (SacContractBalance.receive_preserves_other_slot _ _ _ _ _ _ _ _
        hRecSt _ hSlotNe2)]
      exact hMidFrom
    exact ⟨midFromOpt, postToOpt,
      by simpa [hRecStore] using hPostFrom,
      by simpa [hRecStore] using hPostTo,
      fun _ => ⟨hMidFromVal, hPostToVal⟩,
      fun hEq => absurd hEq hSame,
      by omega⟩

private theorem step4_sac_conservation {env e1 e2 e3 next : EnvState}
    {authAddr : StellarAsset.Address} {fromId toId : Auth.ContractId} {amt : Int}
    {hubKey : types.pool.HubAssetKey} {snap : types.pool.MarketStateSnapshot}
    {topic : String} {evVal : RuntimeVal}
    {fromOpt toOpt : Option SacContractBalance.BalanceValue}
    (h1 : HostBridge.requireAuth env authAddr = ok e1)
    (h2 : HostBridge.sacTransfer e1 (.contract fromId) (.contract toId) amt = ok e2)
    (h3 : HostBridge.storageSet e2 .persistent marketCodec hubKey snap = ok e3)
    (h4 : HostBridge.emitEvent e3 [.symbol topic.toUTF8] evVal = ok next)
    (hFrom : SacContractBalance.read env.ctx.storage env.state.store fromId = .ok fromOpt)
    (hTo : SacContractBalance.read env.ctx.storage env.state.store toId = .ok toOpt) :
    0 ≤ amt ∧
    ∃ fromOpt' toOpt',
      SacContractBalance.read next.ctx.storage next.state.store fromId = .ok fromOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store toId = .ok toOpt' ∧
      (fromId ≠ toId →
        sacBalanceVal fromOpt' = sacBalanceVal fromOpt - amt ∧
        sacBalanceVal toOpt' = sacBalanceVal toOpt + amt) ∧
      (fromId = toId →
        sacBalanceVal fromOpt' = sacBalanceVal fromOpt ∧
        sacBalanceVal toOpt' = sacBalanceVal toOpt) ∧
      sacBalanceVal fromOpt' + sacBalanceVal toOpt' =
        sacBalanceVal fromOpt + sacBalanceVal toOpt := by
  have hCtx1 := requireAuth_preserves_ctx h1
  have hCtx2 := sacTransfer_preserves_ctx h2
  have hCtx3 := storageSet_preserves_ctx h3
  have hPersAuth : ∀ owner,
      e1.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) := by
    intro owner
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 _ fun key hEq => by
      have hDur := congrArg SorobanLean.Host.Storage.Slot.durability hEq
      simp [SorobanLean.Host.Storage.Context.slot, LedgerState.nonceSlot_durability] at hDur
  have hFrom1 : SacContractBalance.read e1.ctx.storage e1.state.store fromId = .ok fromOpt := by
    rw [hCtx1, sacRead_congr_slot (hPersAuth fromId)]; exact hFrom
  have hTo1 : SacContractBalance.read e1.ctx.storage e1.state.store toId = .ok toOpt := by
    rw [hCtx1, sacRead_congr_slot (hPersAuth toId)]; exact hTo
  obtain ⟨hNonneg, fromOpt', toOpt', hFrom2, hTo2, hNe, hEq, hSum⟩ :=
    sacTransfer_contract_conserves_sum h2 hFrom1 hTo1
  have hPersSet : ∀ owner,
      e3.state.store (e2.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        e2.state.store (e2.ctx.storage.slot .persistent (SacContractBalance.key owner)) := by
    intro owner
    exact storageSet_preserves_other_slots h3 _ fun hSlot =>
      marketKey_ne_sacBalanceKey hubKey owner (congrArg SorobanLean.Host.Storage.Slot.key hSlot).symm
  have hEvEq : next = { e3 with state := { e3.state with
      events := Events.publish e3.state.events e3.ctx.contractId [.symbol topic.toUTF8] evVal } } := by
    unfold HostBridge.emitEvent at h4
    simp only [ok.injEq] at h4
    exact h4.symm
  subst hEvEq
  refine ⟨hNonneg, fromOpt', toOpt', ?_, ?_, hNe, hEq, hSum⟩
  · rw [show ({ e3 with state := { e3.state with events := _ } } : EnvState).ctx = e2.ctx from hCtx3]
    change SacContractBalance.read e2.ctx.storage e3.state.store fromId = .ok fromOpt'
    rw [sacRead_congr_slot (hPersSet fromId)]; exact hFrom2
  · rw [show ({ e3 with state := { e3.state with events := _ } } : EnvState).ctx = e2.ctx from hCtx3]
    change SacContractBalance.read e2.ctx.storage e3.state.store toId = .ok toOpt'
    rw [sacRead_congr_slot (hPersSet toId)]; exact hTo2

private theorem step4_opt_sac_conservation {env e1 e2 e3 next : EnvState}
    {authAddr : StellarAsset.Address} {fromId toId : Auth.ContractId} {amt : Int}
    {hubKey : types.pool.HubAssetKey} {snap : types.pool.MarketStateSnapshot}
    {topic : String} {evVal : RuntimeVal}
    {fromOpt toOpt : Option SacContractBalance.BalanceValue}
    (h1 : HostBridge.requireAuth env authAddr = ok e1)
    (h2 : (if amt = 0 then ok e1
      else HostBridge.sacTransfer e1 (.contract fromId) (.contract toId) amt) = ok e2)
    (h3 : HostBridge.storageSet e2 .persistent marketCodec hubKey snap = ok e3)
    (h4 : HostBridge.emitEvent e3 [.symbol topic.toUTF8] evVal = ok next)
    (hFrom : SacContractBalance.read env.ctx.storage env.state.store fromId = .ok fromOpt)
    (hTo : SacContractBalance.read env.ctx.storage env.state.store toId = .ok toOpt) :
    0 ≤ amt ∧
    ∃ fromOpt' toOpt',
      SacContractBalance.read next.ctx.storage next.state.store fromId = .ok fromOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store toId = .ok toOpt' ∧
      (fromId ≠ toId →
        sacBalanceVal fromOpt' = sacBalanceVal fromOpt - amt ∧
        sacBalanceVal toOpt' = sacBalanceVal toOpt + amt) ∧
      (fromId = toId →
        sacBalanceVal fromOpt' = sacBalanceVal fromOpt ∧
        sacBalanceVal toOpt' = sacBalanceVal toOpt) ∧
      sacBalanceVal fromOpt' + sacBalanceVal toOpt' =
        sacBalanceVal fromOpt + sacBalanceVal toOpt := by
  by_cases hz : amt = 0
  · simp only [hz, ↓reduceIte, ok.injEq] at h2
    subst h2; subst hz
    have hCtx1 := requireAuth_preserves_ctx h1
    have hCtx3 := storageSet_preserves_ctx h3
    have hIso := step3_no_transfer_effects_isolated h1 h3 h4
    have hEvCtx : next.ctx = env.ctx := by
      unfold HostBridge.emitEvent at h4
      simp only [ok.injEq] at h4
      rw [← h4, hCtx3, hCtx1]
    have hSlotPres : ∀ owner,
        next.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
          env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) := by
      intro owner
      exact hIso.1 _ (by simp [SorobanLean.Host.Storage.Context.slot]) fun hSlot =>
        marketKey_ne_sacBalanceKey hubKey owner (congrArg SorobanLean.Host.Storage.Slot.key hSlot).symm
    refine ⟨le_refl 0, fromOpt, toOpt, ?_, ?_, fun _ => ⟨by omega, by omega⟩,
      fun _ => ⟨rfl, rfl⟩, rfl⟩
    · rw [hEvCtx, sacRead_congr_slot (hSlotPres fromId)]; exact hFrom
    · rw [hEvCtx, sacRead_congr_slot (hSlotPres toId)]; exact hTo
  · simp only [hz, ↓reduceIte] at h2
    exact step4_sac_conservation h1 h2 h3 h4 hFrom hTo

/-- Self-transfer balance conservation for `HostBridge.sacTransfer` over any
`StellarAsset.Address` (classic account or contract), directly via
`StellarAsset.transfer_self_preserves_balance`. -/
theorem sacTransfer_self_preserves_balance {env next : EnvState}
    {who : StellarAsset.Address} {amt before : Int}
    (hT : HostBridge.sacTransfer env who who amt = ok next)
    (hBefore : StellarAsset.rawBalance env.ctx env.state who = .ok (before, env.state)) :
    0 ≤ amt ∧ 0 ≤ before ∧
    ∃ afterState, StellarAsset.rawBalance next.ctx next.state who = .ok (before, afterState) := by
  obtain ⟨st, hTr, rfl⟩ := sacTransfer_ok_elim hT
  exact StellarAsset.transfer_self_preserves_balance hTr hBefore

/-- SAC balance conservation for `supplyFlow`: exact balance-sum preservation
(`caller_bal' + pool_bal' = caller_bal + pool_bal`), exact `-actual_amount` /
`+actual_amount` deltas when distinct, and self-transfer preservation when equal. -/
theorem supplyFlow_conserves_sac_balances (callerId poolId : Auth.ContractId)
    (env next : EnvState) (entry : types.pool.PoolSupplyEntry)
    (mutation : types.pool.PoolPositionMutation)
    (callerOpt poolOpt : Option SacContractBalance.BalanceValue)
    (hFlow : supplyFlow (.contract callerId) (.contract poolId) env entry = ok (mutation, next))
    (hCaller : SacContractBalance.read env.ctx.storage env.state.store callerId = .ok callerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    0 ≤ mutation.actual_amount.val ∧
    ∃ callerOpt' poolOpt',
      SacContractBalance.read next.ctx.storage next.state.store callerId = .ok callerOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      (callerId ≠ poolId →
        sacBalanceVal callerOpt' = sacBalanceVal callerOpt - mutation.actual_amount.val ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt + mutation.actual_amount.val) ∧
      (callerId = poolId →
        sacBalanceVal callerOpt' = sacBalanceVal callerOpt ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt) ∧
      sacBalanceVal callerOpt' + sacBalanceVal poolOpt' =
        sacBalanceVal callerOpt + sacBalanceVal poolOpt := by
  unfold supplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨mut', snap⟩, _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_sac_conservation h1 h2 h3 h4 hCaller hPool

/-- SAC balance conservation for `withdrawFlow`. -/
theorem withdrawFlow_conserves_sac_balances (caller : StellarAsset.Address)
    (poolId recipientId : Auth.ContractId) (isl : Bool)
    (env next : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (out : ops.withdraw.WithdrawOutcome)
    (poolOpt recipOpt : Option SacContractBalance.BalanceValue)
    (hFlow : withdrawFlow caller (.contract poolId) (.contract recipientId) isl env entry =
      ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hRecip : SacContractBalance.read env.ctx.storage env.state.store recipientId = .ok recipOpt) :
    0 ≤ out.net_transfer.val ∧
    ∃ poolOpt' recipOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store recipientId = .ok recipOpt' ∧
      (poolId ≠ recipientId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt - out.net_transfer.val ∧
        sacBalanceVal recipOpt' = sacBalanceVal recipOpt + out.net_transfer.val) ∧
      (poolId = recipientId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt ∧
        sacBalanceVal recipOpt' = sacBalanceVal recipOpt) ∧
      sacBalanceVal poolOpt' + sacBalanceVal recipOpt' =
        sacBalanceVal poolOpt + sacBalanceVal recipOpt := by
  unfold withdrawFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_sac_conservation h1 h2 h3 h4 hPool hRecip

/-- SAC balance conservation for `borrowFlow`. -/
theorem borrowFlow_conserves_sac_balances (callerId poolId : Auth.ContractId)
    (env next : EnvState) (entry : types.pool.PoolBorrowEntry)
    (out : ops.borrow.BorrowOutcome)
    (poolOpt callerOpt : Option SacContractBalance.BalanceValue)
    (hFlow : borrowFlow (.contract callerId) (.contract poolId) env entry = ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hCaller : SacContractBalance.read env.ctx.storage env.state.store callerId = .ok callerOpt) :
    0 ≤ out.mutation.actual_amount.val ∧
    ∃ poolOpt' callerOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store callerId = .ok callerOpt' ∧
      (poolId ≠ callerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt - out.mutation.actual_amount.val ∧
        sacBalanceVal callerOpt' = sacBalanceVal callerOpt + out.mutation.actual_amount.val) ∧
      (poolId = callerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt ∧
        sacBalanceVal callerOpt' = sacBalanceVal callerOpt) ∧
      sacBalanceVal poolOpt' + sacBalanceVal callerOpt' =
        sacBalanceVal poolOpt + sacBalanceVal callerOpt := by
  unfold borrowFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_sac_conservation h1 h2 h3 h4 hPool hCaller

/-- SAC balance conservation for `repayFlow`. -/
theorem repayFlow_conserves_sac_balances (callerId poolId : Auth.ContractId)
    (env next : EnvState) (action : types.pool.PoolAction)
    (out : ops.repay.RepayOutcome)
    (callerOpt poolOpt : Option SacContractBalance.BalanceValue)
    (hFlow : repayFlow (.contract callerId) (.contract poolId) env action = ok (out, next))
    (hCaller : SacContractBalance.read env.ctx.storage env.state.store callerId = .ok callerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    0 ≤ out.mutation.actual_amount.val ∧
    ∃ callerOpt' poolOpt',
      SacContractBalance.read next.ctx.storage next.state.store callerId = .ok callerOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      (callerId ≠ poolId →
        sacBalanceVal callerOpt' = sacBalanceVal callerOpt - out.mutation.actual_amount.val ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt + out.mutation.actual_amount.val) ∧
      (callerId = poolId →
        sacBalanceVal callerOpt' = sacBalanceVal callerOpt ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt) ∧
      sacBalanceVal callerOpt' + sacBalanceVal poolOpt' =
        sacBalanceVal callerOpt + sacBalanceVal poolOpt := by
  unfold repayFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_sac_conservation h1 h2 h3 h4 hCaller hPool

/-- SAC balance conservation for `recapitalizeFlow` (refund transfer). -/
theorem recapitalizeFlow_conserves_sac_balances (caller : StellarAsset.Address)
    (poolId payerId : Auth.ContractId) (hubAsset : types.pool.HubAssetKey)
    (env next : EnvState) (amount : Std.I128)
    (out : ops.recapitalize.RecapitalizationOutcome)
    (poolOpt payerOpt : Option SacContractBalance.BalanceValue)
    (hFlow : recapitalizeFlow caller (.contract poolId) (.contract payerId) hubAsset env amount =
      ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt) :
    0 ≤ out.refund.val ∧
    ∃ poolOpt' payerOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store payerId = .ok payerOpt' ∧
      (poolId ≠ payerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt - out.refund.val ∧
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt + out.refund.val) ∧
      (poolId = payerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt ∧
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt) ∧
      sacBalanceVal poolOpt' + sacBalanceVal payerOpt' =
        sacBalanceVal poolOpt + sacBalanceVal payerOpt := by
  unfold recapitalizeFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_opt_sac_conservation h1 h2 h3 h4 hPool hPayer

/-- SAC balance conservation for `strategyFlow`. -/
theorem strategyFlow_conserves_sac_balances (caller : StellarAsset.Address)
    (poolId receiverId : Auth.ContractId) (chargeFee : Bool)
    (env next : EnvState) (action : types.pool.PoolAction)
    (out : ops.strategy.StrategyOutcome)
    (poolOpt recvOpt : Option SacContractBalance.BalanceValue)
    (hFlow : strategyFlow caller (.contract poolId) (.contract receiverId) chargeFee env action =
      ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hRecv : SacContractBalance.read env.ctx.storage env.state.store receiverId = .ok recvOpt) :
    0 ≤ out.mutation.amount_received.val ∧
    ∃ poolOpt' recvOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store receiverId = .ok recvOpt' ∧
      (poolId ≠ receiverId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt - out.mutation.amount_received.val ∧
        sacBalanceVal recvOpt' = sacBalanceVal recvOpt + out.mutation.amount_received.val) ∧
      (poolId = receiverId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt ∧
        sacBalanceVal recvOpt' = sacBalanceVal recvOpt) ∧
      sacBalanceVal poolOpt' + sacBalanceVal recvOpt' =
        sacBalanceVal poolOpt + sacBalanceVal recvOpt := by
  unfold strategyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_sac_conservation h1 h2 h3 h4 hPool hRecv

/-- SAC balance conservation for `revenueFlow`. -/
theorem revenueFlow_conserves_sac_balances (caller : StellarAsset.Address)
    (poolId ownerId : Auth.ContractId)
    (env next : EnvState) (hubAsset : types.pool.HubAssetKey)
    (out : ops.revenue.RevenueOutcome)
    (poolOpt ownerOpt : Option SacContractBalance.BalanceValue)
    (hFlow : revenueFlow caller (.contract poolId) (.contract ownerId) env hubAsset =
      ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hOwner : SacContractBalance.read env.ctx.storage env.state.store ownerId = .ok ownerOpt) :
    0 ≤ out.mutation.actual_amount.val ∧
    ∃ poolOpt' ownerOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store ownerId = .ok ownerOpt' ∧
      (poolId ≠ ownerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt - out.mutation.actual_amount.val ∧
        sacBalanceVal ownerOpt' = sacBalanceVal ownerOpt + out.mutation.actual_amount.val) ∧
      (poolId = ownerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt ∧
        sacBalanceVal ownerOpt' = sacBalanceVal ownerOpt) ∧
      sacBalanceVal poolOpt' + sacBalanceVal ownerOpt' =
        sacBalanceVal poolOpt + sacBalanceVal ownerOpt := by
  unfold revenueFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_opt_sac_conservation h1 h2 h3 h4 hPool hOwner

/-! ## 5. Two-Step Host Round-Trip No-Drain / No-Underpayment & Concrete Non-Vacuity -/

/-- `marketCodec` decodes every encoded `MarketStateSnapshot` whose asset id fits in `u64`. -/
theorem marketCodec_roundtrip (s : types.pool.MarketStateSnapshot)
    (hAsset : s.hub_asset.asset < 2^64) :
    marketCodec.decodeValue (marketCodec.encodeValue s) = .ok s := by
  cases s with
  | mk hub ts si bi cash sup bor rev =>
    cases hub with
    | mk hubId asset =>
      have hMod : asset % 2^64 = asset := Nat.mod_eq_of_lt hAsset
      simp only [marketCodec, decodeMarketSnapshot, BitVec.toNat_ofNat]
      have hMod' : asset % 18446744073709551616 = asset := hMod
      rw [hMod']

/-- **Two-step Soroban host `supply → withdraw` no-drain theorem (ADR-0003 + SAC ledger).**
Composes `supplyFlow` followed by `withdrawFlow` over the Aeneas-extracted
`ops.supply.apply` and `ops.withdraw.accounting` on the Soroban host ledger.
When a caller starts from an empty position, supplies `deposit`, and withdraws
from the minted position at the same (or lower) supply index:
1. Both gross withdrawn and net transferred amounts are at most `deposit`.
2. At the Soroban SAC ledger level, the caller's token balance cannot increase
   (`caller_bal₂ ≤ caller_bal₀`), the pool's token balance cannot decrease
   (`pool_bal₀ ≤ pool_bal₂`), and the two-party balance sum is exactly conserved. -/
theorem supply_then_withdraw_no_drain (callerId poolId : Auth.ContractId)
    (hNe : callerId ≠ poolId) (isl : Bool)
    (env0 env1 env2 : EnvState)
    (supplyEntry : types.pool.PoolSupplyEntry) (wdEntry : types.pool.PoolWithdrawEntry)
    (supMut : types.pool.PoolPositionMutation) (wdOut : ops.withdraw.WithdrawOutcome)
    (c1 c2 : market_cache.Cache)
    (hsync1 : ops.synced_market () supplyEntry.action.hub_asset = ok c1)
    (hinv1 : PoolAeneas.Proofs.PoolInv c1) (hdec1 : c1.params.asset_decimals.val ≤ 18)
    (hA1 : supplyEntry.action.amount.val * 10^(27 - c1.params.asset_decimals.val) < 2^127)
    (hfit1 : ∃ q : Int, FixedPoint.Spec.IsFloor
      (supplyEntry.action.amount.val * 10^(27 - c1.params.asset_decimals.val) * 10^27)
      c1.supply_index.val q ∧ q < 2^127)
    (hsync2 : ops.synced_market () wdEntry.action.hub_asset = ok c2)
    (hinv2 : PoolAeneas.Proofs.PoolInv c2)
    (hIdxLe : c2.supply_index.val ≤ c1.supply_index.val)
    (hSameDec : c2.params.asset_decimals = c1.params.asset_decimals)
    (hEmpty : supplyEntry.action.position.scaled_amount.val = 0)
    (hChain : wdEntry.action.position = supMut.position)
    (hSup : supplyFlow (.contract callerId) (.contract poolId) env0 supplyEntry = ok (supMut, env1))
    (hWd : withdrawFlow (.contract callerId) (.contract poolId) (.contract callerId) isl env1 wdEntry =
      ok (wdOut, env2))
    (callerOpt0 poolOpt0 : Option SacContractBalance.BalanceValue)
    (hCaller0 : SacContractBalance.read env0.ctx.storage env0.state.store callerId = .ok callerOpt0)
    (hPool0 : SacContractBalance.read env0.ctx.storage env0.state.store poolId = .ok poolOpt0) :
    wdOut.mutation.actual_amount.val ≤ supplyEntry.action.amount.val ∧
    wdOut.net_transfer.val ≤ supplyEntry.action.amount.val ∧
    ∃ callerOpt2 poolOpt2,
      SacContractBalance.read env2.ctx.storage env2.state.store callerId = .ok callerOpt2 ∧
      SacContractBalance.read env2.ctx.storage env2.state.store poolId = .ok poolOpt2 ∧
      sacBalanceVal callerOpt2 ≤ sacBalanceVal callerOpt0 ∧
      sacBalanceVal poolOpt0 ≤ sacBalanceVal poolOpt2 ∧
      sacBalanceVal callerOpt2 + sacBalanceVal poolOpt2 =
        sacBalanceVal callerOpt0 + sacBalanceVal poolOpt0 := by
  -- Extract supply accounting & SAC deltas
  have hSac1 := supplyFlow_conserves_sac_balances callerId poolId env0 env1 supplyEntry supMut
    callerOpt0 poolOpt0 hSup hCaller0 hPool0
  obtain ⟨_, callerOpt1, poolOpt1, hCaller1, hPool1, hDelta1, _, _⟩ := hSac1
  obtain ⟨hCaller1Val, hPool1Val⟩ := hDelta1 hNe
  unfold supplyFlow at hSup
  obtain ⟨_, _, hSup⟩ := PoolAeneas.Proofs.bind_eq_ok hSup
  obtain ⟨⟨supMut', snap1⟩, hSupApp, hSup⟩ := PoolAeneas.Proofs.bind_eq_ok hSup
  obtain ⟨_, _, hSup⟩ := PoolAeneas.Proofs.bind_eq_ok hSup
  obtain ⟨_, _, hSup⟩ := PoolAeneas.Proofs.bind_eq_ok hSup
  obtain ⟨_, _, hSupRet⟩ := PoolAeneas.Proofs.bind_eq_ok hSup
  simp only [ok.injEq, Prod.mk.injEq] at hSupRet
  obtain ⟨rfl, _⟩ := hSupRet
  obtain ⟨_, _, minted, _, hFloorMint, hMint0, _, _, hPosMint, hActEq, _⟩ :=
    PoolAeneas.Proofs.supply_apply_spec () supplyEntry c1 hsync1 hinv1 hdec1 hA1 hfit1
      (supMut', snap1) hSupApp
  -- Extract withdraw accounting & SAC deltas
  have hSac2 := withdrawFlow_conserves_sac_balances (.contract callerId) poolId callerId isl
    env1 env2 wdEntry wdOut poolOpt1 callerOpt1 hWd hPool1 hCaller1
  obtain ⟨_, poolOpt2, callerOpt2, hPool2, hCaller2, hDelta2, _, _⟩ := hSac2
  obtain ⟨hPool2Val, hCaller2Val⟩ := hDelta2 hNe.symm
  unfold withdrawFlow at hWd
  obtain ⟨_, _, hWd⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  obtain ⟨wdOut', hWdAcc, hWd⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  obtain ⟨_, _, hWd⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  obtain ⟨_, _, hWd⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  obtain ⟨_, _, hWdRet⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  simp only [ok.injEq, Prod.mk.injEq] at hWdRet
  obtain ⟨rfl, _⟩ := hWdRet
  have hfitWd := PoolAeneas.Proofs.withdraw_fit_of_ok () isl wdEntry c2 hsync2 wdOut' hWdAcc
  have hdec2 : c2.params.asset_decimals.val ≤ 18 := by rw [hSameDec]; exact hdec1
  have hWdSpec := PoolAeneas.Proofs.withdraw_accounting_spec () isl wdEntry c2 hsync2 hinv2
    hdec2 hfitWd wdOut' hWdAcc
  obtain ⟨_, _, _, _, _, _, _, hAll, _, _, _, _, _, _, hNetLe, _⟩ := hWdSpec
  -- Combine floor-on-mint with floor-on-withdraw
  have hPosEq : wdEntry.action.position.scaled_amount.val = minted := by
    rw [hChain, hPosMint, hEmpty, zero_add]
  have hkPos : (0 : Int) < 10^(27 - c2.params.asset_decimals.val) := by positivity
  have hDenPos : (0 : Int) < 10^27 * 10^(27 - c2.params.asset_decimals.val) := by positivity
  obtain ⟨r0, hr0⟩ := FixedPoint.HalfUpSpec.IsHalfUp.exists
    (wdEntry.action.position.scaled_amount.val * c2.supply_index.val) (10^27) (by norm_num)
  obtain ⟨H0, hH0⟩ := FixedPoint.HalfUpSpec.IsHalfUp.exists
    r0 (10^(27 - c2.params.asset_decimals.val)) hkPos
  obtain ⟨F0, hF0⟩ := PoolAeneas.Proofs.exists_isFloor
    (wdEntry.action.position.scaled_amount.val * c2.supply_index.val)
    (10^27 * 10^(27 - c2.params.asset_decimals.val)) (by omega)
  have hGrossLeF0 : wdOut'.mutation.actual_amount.val ≤ F0 := (hAll r0 H0 F0 hr0 hH0 hF0).1
  unfold FixedPoint.Spec.IsFloor at hFloorMint hF0
  rw [ite_eq_left hinv1.si_pos] at hFloorMint
  rw [ite_eq_left hDenPos] at hF0
  have hIdxMul : minted * c2.supply_index.val ≤ minted * c1.supply_index.val :=
    Int.mul_le_mul_of_nonneg_left hIdxLe hMint0
  have hScaledLe : F0 * (10^27 * 10^(27 - c2.params.asset_decimals.val)) ≤
      supplyEntry.action.amount.val * (10^27 * 10^(27 - c2.params.asset_decimals.val)) := by
    rw [hPosEq] at hF0
    rw [hSameDec]
    have h1 := hF0.1
    rw [hSameDec] at h1
    nlinarith [hFloorMint.1]
  have hF0Le : F0 ≤ supplyEntry.action.amount.val := le_of_mul_le_mul_right hScaledLe hDenPos
  have hGrossLe : wdOut'.mutation.actual_amount.val ≤ supplyEntry.action.amount.val := by omega
  have hNetLeDep : wdOut'.net_transfer.val ≤ supplyEntry.action.amount.val := by omega
  rw [hActEq] at hCaller1Val hPool1Val
  exact ⟨hGrossLe, hNetLeDep, callerOpt2, poolOpt2, hCaller2, hPool2,
    by omega, by omega, by omega⟩

/-- **Two-step Soroban host `borrow → repay` no-underpayment theorem (ADR-0003 + SAC ledger).**
Composes `borrowFlow` followed by `repayFlow` over the Aeneas-extracted
`ops.borrow.accounting` and `ops.repay.accounting` on the Soroban host ledger.
When a caller starts from zero debt, borrows `principal`, and repays enough to
close the debt (`repOut.mutation.position.scaled_amount = 0`) at the same or
higher borrow index:
1. The booked repayment is at least `principal` (`principal ≤ repOut.mutation.actual_amount`).
2. At the Soroban SAC ledger level, the caller's token balance cannot increase
   (`caller_bal₂ ≤ caller_bal₀`), the pool's token balance cannot decrease
   (`pool_bal₀ ≤ pool_bal₂`), and the two-party balance sum is exactly conserved. -/
theorem borrow_then_repay_no_underpayment (callerId poolId : Auth.ContractId)
    (hNe : callerId ≠ poolId)
    (env0 env1 env2 : EnvState)
    (borEntry : types.pool.PoolBorrowEntry) (repAction : types.pool.PoolAction)
    (borOut : ops.borrow.BorrowOutcome) (repOut : ops.repay.RepayOutcome)
    (c1 c2 : market_cache.Cache)
    (hsync1 : ops.synced_market () borEntry.action.hub_asset = ok c1)
    (hinv1 : PoolAeneas.Proofs.PoolInv c1) (hdec1 : c1.params.asset_decimals.val ≤ 18)
    (hA1 : borEntry.action.amount.val * 10^(27 - c1.params.asset_decimals.val) < 2^127)
    (hsync2 : ops.synced_market () repAction.hub_asset = ok c2)
    (hinv2 : PoolAeneas.Proofs.PoolInv c2)
    (hIdxGe : c1.borrow_index.val ≤ c2.borrow_index.val)
    (hSameDec : c2.params.asset_decimals = c1.params.asset_decimals)
    (hEmpty : borEntry.action.position.scaled_amount.val = 0)
    (hChain : repAction.position = borOut.mutation.position)
    (hClosed : repOut.mutation.position.scaled_amount.val = 0)
    (hBor : borrowFlow (.contract callerId) (.contract poolId) env0 borEntry = ok (borOut, env1))
    (hRep : repayFlow (.contract callerId) (.contract poolId) env1 repAction = ok (repOut, env2))
    (callerOpt0 poolOpt0 : Option SacContractBalance.BalanceValue)
    (hCaller0 : SacContractBalance.read env0.ctx.storage env0.state.store callerId = .ok callerOpt0)
    (hPool0 : SacContractBalance.read env0.ctx.storage env0.state.store poolId = .ok poolOpt0) :
    borEntry.action.amount.val ≤ repOut.mutation.actual_amount.val ∧
    ∃ callerOpt2 poolOpt2,
      SacContractBalance.read env2.ctx.storage env2.state.store callerId = .ok callerOpt2 ∧
      SacContractBalance.read env2.ctx.storage env2.state.store poolId = .ok poolOpt2 ∧
      sacBalanceVal callerOpt2 ≤ sacBalanceVal callerOpt0 ∧
      sacBalanceVal poolOpt0 ≤ sacBalanceVal poolOpt2 ∧
      sacBalanceVal callerOpt2 + sacBalanceVal poolOpt2 =
        sacBalanceVal callerOpt0 + sacBalanceVal poolOpt0 := by
  -- Extract borrow accounting & SAC deltas
  have hSac1 := borrowFlow_conserves_sac_balances callerId poolId env0 env1 borEntry borOut
    poolOpt0 callerOpt0 hBor hPool0 hCaller0
  obtain ⟨_, poolOpt1, callerOpt1, hPool1, hCaller1, hDelta1, _, _⟩ := hSac1
  obtain ⟨hPool1Val, hCaller1Val⟩ := hDelta1 hNe.symm
  unfold borrowFlow at hBor
  obtain ⟨_, _, hBor⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  obtain ⟨borOut', hBorAcc, hBor⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  obtain ⟨_, _, hBor⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  obtain ⟨_, _, hBor⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  obtain ⟨_, _, hBorRet⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  simp only [ok.injEq, Prod.mk.injEq] at hBorRet
  obtain ⟨rfl, _⟩ := hBorRet
  obtain ⟨_, _, _, _, minted, hCeilMint, hMintPos, hPosMint, hBorAct, _⟩ :=
    PoolAeneas.Proofs.borrow_accounting_spec () borEntry c1 hsync1 hinv1 hdec1 hA1 borOut' hBorAcc
  -- Extract repay accounting & SAC deltas
  have hSac2 := repayFlow_conserves_sac_balances callerId poolId env1 env2 repAction repOut
    callerOpt1 poolOpt1 hRep hCaller1 hPool1
  obtain ⟨_, callerOpt2, poolOpt2, hCaller2, hPool2, hDelta2, _, _⟩ := hSac2
  obtain ⟨hCaller2Val, hPool2Val⟩ := hDelta2 hNe
  unfold repayFlow at hRep
  obtain ⟨_, _, hRep⟩ := PoolAeneas.Proofs.bind_eq_ok hRep
  obtain ⟨repOut', hRepAcc, hRep⟩ := PoolAeneas.Proofs.bind_eq_ok hRep
  obtain ⟨_, _, hRep⟩ := PoolAeneas.Proofs.bind_eq_ok hRep
  obtain ⟨_, _, hRep⟩ := PoolAeneas.Proofs.bind_eq_ok hRep
  obtain ⟨_, _, hRepRet⟩ := PoolAeneas.Proofs.bind_eq_ok hRep
  simp only [ok.injEq, Prod.mk.injEq] at hRepRet
  obtain ⟨rfl, _⟩ := hRepRet
  have hfitRep := PoolAeneas.Proofs.repay_fit_of_ok () repAction c2 hsync2 repOut' hRepAcc
  have hdec2 : c2.params.asset_decimals.val ≤ 18 := by rw [hSameDec]; exact hdec1
  obtain ⟨_, _, _, _, _, _, _, hRepCases, _⟩ :=
    PoolAeneas.Proofs.repay_accounting_spec () repAction c2 hsync2 hinv2 hdec2 hfitRep repOut' hRepAcc
  -- Combine ceil-on-borrow with repay-to-zero
  have hPosEq : repAction.position.scaled_amount.val = minted := by
    rw [hChain, hPosMint, hEmpty, zero_add]
  have hDenPos : (0 : Int) < 10^27 * 10^(27 - c2.params.asset_decimals.val) := by positivity
  obtain ⟨D, hD⟩ := PoolAeneas.Proofs.exists_isCeil
    (repAction.position.scaled_amount.val * c2.borrow_index.val)
    (10^27 * 10^(27 - c2.params.asset_decimals.val)) (by omega)
  obtain ⟨hFull, hPart⟩ := hRepCases D hD
  unfold FixedPoint.Spec.IsCeil at hCeilMint hD
  rw [ite_eq_left hinv1.bi_pos] at hCeilMint
  rw [ite_eq_left hDenPos] at hD
  have hIdxMul : minted * c1.borrow_index.val ≤ minted * c2.borrow_index.val :=
    Int.mul_le_mul_of_nonneg_left hIdxGe (by omega)
  have hRepGe : borEntry.action.amount.val ≤ repOut'.mutation.actual_amount.val := by
    by_cases hGeD : D ≤ repAction.amount.val
    · have hActD := (hFull hGeD).2
      have hScaled : borEntry.action.amount.val * (10^27 * 10^(27 - c2.params.asset_decimals.val)) ≤
          D * (10^27 * 10^(27 - c2.params.asset_decimals.val)) := by
        rw [hPosEq] at hD
        rw [hSameDec]
        have h1 := hD.1
        rw [hSameDec] at h1
        nlinarith [hCeilMint.1]
      have hLeD := le_of_mul_le_mul_right hScaled hDenPos
      omega
    · obtain ⟨hActEq, hFl⟩ := hPart (by omega)
      unfold FixedPoint.Spec.IsFloor at hFl
      rw [ite_eq_left hinv2.bi_pos] at hFl
      rw [hPosEq, hClosed, sub_zero] at hFl
      have hScaled : borEntry.action.amount.val * (10^27 * 10^(27 - c2.params.asset_decimals.val)) ≤
          repAction.amount.val * (10^27 * 10^(27 - c2.params.asset_decimals.val)) := by
        rw [hSameDec]
        have h1 := hFl.1
        rw [hSameDec] at h1
        nlinarith [hCeilMint.1]
      have hLeA := le_of_mul_le_mul_right hScaled hDenPos
      rw [hActEq]; exact hLeA
  rw [hBorAct] at hCaller1Val hPool1Val
  exact ⟨hRepGe, callerOpt2, poolOpt2, hCaller2, hPool2,
    by omega, by omega, by omega⟩

/-- Concrete non-vacuity witness for `supply → withdraw` and `borrow → repay`
directed rounding at a non-unit index (`10^27 + 3`, 7 decimals, amount `1000`):
deposit-then-claim returns at most `1000`, and borrow-then-repay owes at least `1000`. -/
theorem roundTrip_scaling_concrete_nonvacuous :
    (∃ rSup : Std.I128,
      (do
        let s ← rates.scaling.calculate_scaled_supply () 1000#i128 7#u32
          1000000000000000000000000003#i128
        rates.scaling.unscale_supply_floor () s 1000000000000000000000000003#i128 7#u32) =
        ok rSup ∧ rSup.val ≤ 1000) ∧
    (∃ rBor : Std.I128,
      (do
        let s ← rates.scaling.calculate_scaled_borrow () 1000#i128 7#u32
          1000000000000000000000000003#i128
        rates.scaling.unscale_borrow_ceil () s 1000000000000000000000000003#i128 7#u32) =
        ok rBor ∧ 1000 ≤ rBor.val) := by
  have hSupSpec := PoolAeneas.Proofs.supply_round_trip () 1000#i128 7#u32
    1000000000000000000000000003#i128
    (by decide) (by decide) (by decide) (by decide)
    ⟨99999999999999999999999, by unfold FixedPoint.Spec.IsFloor; decide, by decide, by decide⟩
  have hBorSpec := PoolAeneas.Proofs.borrow_round_trip () 1000#i128 7#u32
    1000000000000000000000000003#i128
    (by decide) (by decide) (by decide) (by decide)
    ⟨100000000000000000000000, by unfold FixedPoint.Spec.IsCeil; decide, by decide, by decide⟩
  obtain ⟨rSup, hSupOk, hSupLe⟩ := PoolAeneas.Proofs.spec_imp_eq_ok hSupSpec
  obtain ⟨rBor, hBorOk, hBorGe⟩ := PoolAeneas.Proofs.spec_imp_eq_ok hBorSpec
  exact ⟨⟨rSup, hSupOk, by simpa using hSupLe⟩, ⟨rBor, hBorOk, by simpa using hBorGe⟩⟩

/-- Concrete non-vacuity witness for Soroban host `storageSet`, `storageGet`,
and `emitEvent` over `marketCodec` on a concrete `MarketStateSnapshot`. -/
theorem marketCodec_host_concrete_nonvacuous :
    let contractId : Auth.ContractId := 42#256
    let hubKey : types.pool.HubAssetKey := { hub_id := 1#u32, asset := 7 }
    let snap : types.pool.MarketStateSnapshot :=
      { hub_asset := hubKey, timestamp := 1700000000#u64,
        supply_index := 1000000000000000000000000000#i128,
        borrow_index := 1000000000000000000000000000#i128,
        cash := 1000#i128, supplied := 1000#i128, borrowed := 0#i128, revenue := 0#i128 }
    let ctx : LedgerState.Context :=
      { storage := ⟨contractId, fun _ => some .readWrite, 100, 100⟩,
        time := { sequence := 100, maxLiveUntil := 1000000 },
        source := 9#256 }
    let state : LedgerState.State :=
      { store := fun _ => none,
        auth := SourceAccountAuth.State.start 9#256 ⟨contractId, "supply", []⟩ [],
        contractTtl := fun _ => none,
        events := #[] }
    let env : EnvState := { ctx, state }
    ∃ e1 e2,
      HostBridge.storageSet env .persistent marketCodec hubKey snap = ok e1 ∧
      HostBridge.storageGet e1 .persistent marketCodec hubKey = ok (some snap) ∧
      HostBridge.emitEvent e1 [.symbol "supply".toUTF8] (.int128 .signed snap.cash.bv) = ok e2 ∧
      e2.state.events.toList =
        [⟨contractId, [.symbol "supply".toUTF8], .int128 .signed snap.cash.bv, false, true⟩] := by
  intro contractId hubKey snap ctx state env
  have hPut : Storage.set env.ctx.storage env.state.store .persistent marketCodec hubKey snap =
      .ok (SorobanLean.Host.Storage.updateSlot env.state.store
        (env.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey))
        (some ⟨marketCodec.encodeValue snap, some env.ctx.storage.persistentMinLiveUntil⟩)) := by
    simp [Storage.set, SorobanLean.Host.Storage.putContractData,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.Context.ttlForNewEntry, env, ctx, state,
      Bind.bind, Except.bind, Pure.pure, Except.pure]
  let store1 := SorobanLean.Host.Storage.updateSlot env.state.store
    (env.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey))
    (some ⟨marketCodec.encodeValue snap, some env.ctx.storage.persistentMinLiveUntil⟩)
  have hSet : HostBridge.storageSet env .persistent marketCodec hubKey snap =
      ok { env with state := { env.state with store := store1 } } := by
    simp [HostBridge.storageSet, hPut, store1]
  have hGet := HostBridge.storageGet_after_set hSet (marketCodec_roundtrip snap (by decide))
  obtain ⟨e2, hEv, hEvList⟩ := HostBridge.emitEvent_appends _
    [.symbol "supply".toUTF8] (.int128 .signed snap.cash.bv)
  exact ⟨_, e2, hSet, hGet, hEv, by simpa [env, state, ctx, LedgerState.Context.contractId] using hEvList⟩

end SorobanBridge.PoolHost

#assert_module_standard_axioms
