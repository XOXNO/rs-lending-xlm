import SorobanLeanAeneas.HostBridge
import PoolAeneas.Proofs.Summaries
import PoolAeneas.Proofs.NoFit
import PoolAeneas.Proofs.Flash
import Audit

/-! # PoolAeneas ↔ SorobanLean Host Arithmetic & Stateful Lending Correspondence

1. Connects `pool_aeneas.aeneas_pool_shim.I256.*` bit-for-bit to
   `SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`
   against untouched production `PoolAeneas` code.
2. Composes `SorobanLeanAeneas.HostBridge` (`requireAuth`, `sacTransfer`,
   `storageSet`, `emitEvent`, `invokeContract`, `tryInvokeContract`, `runAtomic`)
   with `PoolAeneas` accounting (`ops.supply.apply`, `ops.withdraw.accounting`,
   `ops.borrow.accounting`, `ops.repay.accounting`, `ops.flash.terms`) to prove
   authorization, SAC token isolation, persistent storage isolation, event
   integrity (`inSuccessfulCall = true`), flash-callback reentrancy/rollback, and
   non-vacuity.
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

end SorobanBridge.PoolHost

#assert_module_standard_axioms
