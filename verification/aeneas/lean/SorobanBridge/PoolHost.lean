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
2. Connects `PoolAeneas`'s persistent market-state key (`PoolKey::State(HubAssetKey)`,
   `common/src/types/pool.rs:537-540`, `contracts/pool/src/storage.rs:36`) and
   uninterpreted `storedState` / `ops.synced_market` reads explicitly to the Soroban
   host store (`HostMarketSynced`, `marketCodec_roundtrip`, post-commit `storageGet`).
3. Models production `#[only_owner]` authorization (`contracts/pool/src/lib.rs:33`)
   and the exact Controller vs. Pool token-transfer split (`contracts/pool/src/lib.rs:9-11`,
   `contracts/pool/src/ops/*.rs`) across all 10 extracted `PoolAeneas` operations:
   - Outgoing pool flows (`withdrawFlow`, `borrowFlow`, `strategyFlow`, `revenueFlow`):
     `#[only_owner]` auth of `poolOwner`, Aeneas accounting, `cache.transfer_out`
     (`poolAddr → recipient`), `storageSet`, `emitEvent`.
   - Zero-transfer pool flows (`netSettleFlow`, `seizeFlow`):
     `#[only_owner]` auth of `poolOwner`, Aeneas accounting, `storageSet`, `emitEvent`.
   - Inbound pool mutators (`poolSupplyFlow`, `poolRepayFlow`, `poolRecapitalizeFlow`)
     and their combined two-party Controller→Pool settlement envelopes
     (`controllerSupplyPoolFlow` / `supplyFlow`, `controllerRepayPoolFlow` / `repayFlow`,
     `controllerRecapitalizePoolFlow` / `recapitalizeFlow`): Controller pre-funds the
     pool via inbound `sacTransfer payer poolAddr`, then invokes the `#[only_owner]`
     pool mutator (which refunds any overpayment / excess back to `payer` on `repay` /
     `recapitalize`).
4. Composes a full `flashLoanHostFlow` directly over Aeneas `ops.synced_market`,
   `validation.require_positive_amount`, `market_cache.cash.Cache.require_reserves`,
   `ops.flash.terms`, and `ops.flash.finalize` (`contracts/pool/src/ops/flash.rs:40-87, 169-192`),
   with host-level `requireWasmReceiver` (`AddressExecutable.lookup`, `common/src/validation.rs:75-81`)
   and synced-market `c.params.flashloan_fee`, proving prepare-guard rollbacks
   (non-WASM/self receiver, non-positive amount, `is_flashloanable = false`, insufficient reserves),
   reentrancy rollback, direct-push post-callback balance-check rollback, low-allowance
   repayment rollback, exact fee/balance reconciliation, SAC conservation, persistent
   storage isolation, and a concrete end-to-end non-vacuity witness.
5. Proves SAC token balance conservation (`sacTransfer` and `tokenTransferFrom`),
   two-step round-trip no-drain (`supply → withdraw`) and no-underpayment
   (`borrow → repay`) with sequential host-storage threading, and concrete non-vacuity.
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

/-! ## 2. Persistent `PoolKey::State` Codec, `HostMarketSynced` & Stateful Envelopes -/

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

/-- Persistent storage codec for `MarketStateSnapshot` keyed by production
`PoolKey::State(HubAssetKey)` (`common/src/types/pool.rs:537-540`,
`contracts/pool/src/storage.rs:36`). -/
def marketCodec :
    Storage.Codec types.pool.HubAssetKey RuntimeVal types.pool.MarketStateSnapshot RuntimeVal HostError where
  encodeKey k := .vector [.symbol "State".toUTF8, .u32 k.hub_id.bv, .u64 (BitVec.ofNat 64 k.asset)]
  encodeValue s := .vector
    [ .u32 s.hub_asset.hub_id.bv, .u64 (BitVec.ofNat 64 s.hub_asset.asset), .u64 s.timestamp.bv,
      .int128 .signed s.supply_index.bv, .int128 .signed s.borrow_index.bv,
      .int128 .signed s.cash.bv, .int128 .signed s.supplied.bv,
      .int128 .signed s.borrowed.bv, .int128 .signed s.revenue.bv ]
  decodeValue := decodeMarketSnapshot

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

private theorem marketKey_ne_sacBalanceKey (hubKey : types.pool.HubAssetKey)
    (owner : Auth.ContractId) :
    marketCodec.encodeKey hubKey ≠ SacContractBalance.key owner := by
  intro h
  simp only [marketCodec, SacContractBalance.key, RuntimeVal.vector.injEq, List.cons.injEq,
    RuntimeVal.symbol.injEq] at h
  exact absurd h.1 (by decide)

/-- Converts an Aeneas `PoolStateRaw` stored under `PoolKey::State(key)` into its
`MarketStateSnapshot` representation encoded by `marketCodec`. -/
def snapshotOfRaw (key : types.pool.HubAssetKey) (raw : types.pool.PoolStateRaw) :
    types.pool.MarketStateSnapshot :=
  { hub_asset := key
    timestamp := raw.last_timestamp
    supply_index := raw.supply_index
    borrow_index := raw.borrow_index
    cash := raw.cash
    supplied := raw.supplied
    borrowed := raw.borrowed
    revenue := raw.revenue }

/-- Explicit correspondence predicate tying `PoolAeneas`'s uninterpreted persistent-storage
reads (`storedState` / `ops.synced_market` in `PoolAeneas/FunsExternal.lean`) directly to
the Soroban host ledger `env.state.store` at `.persistent` `PoolKey::State(key)`:
1. `env.state.store` at `.persistent` `marketCodec.encodeKey key` decodes to
   `snapshotOfRaw key raw` for the exact `raw : PoolStateRaw` returned by `storedState key`.
2. `ops.synced_market () key = ok c` is the post-accrual cache loaded from that stored state,
   preserving `c.hub_asset = key` with `key.asset < 2^64` for `marketCodec_roundtrip`. -/
structure HostMarketSynced (env : EnvState) (key : types.pool.HubAssetKey)
    (c : market_cache.Cache) : Prop where
  host_synced : ∃ raw : types.pool.PoolStateRaw,
    storedState key = ok raw ∧
    HostBridge.storageGet env .persistent marketCodec key = ok (some (snapshotOfRaw key raw))
  synced : ops.synced_market () key = ok c
  hub_asset_eq : c.hub_asset = key
  asset_fits : key.asset < 2^64

private theorem sacTransfer_preserves_ctx {env next : EnvState} {sender dest : StellarAsset.Address}
    {amt : Int} (h : HostBridge.sacTransfer env sender dest amt = ok next) :
    next.ctx = env.ctx := by
  unfold HostBridge.sacTransfer HostBridge.liftHost at h
  cases hT : StellarAsset.transfer env.ctx env.state sender dest none amt with
  | error => simp [hT, Except.map, Result.fail_eq_vis] at h
  | ok st => simp [hT, Except.map] at h; subst next; rfl

private theorem tokenTransferFrom_preserves_ctx {env next : EnvState}
    {spender owner dest : StellarAsset.Address} {amt : Int}
    (h : HostBridge.tokenTransferFrom env spender owner dest amt = ok next) :
    next.ctx = env.ctx := by
  unfold HostBridge.tokenTransferFrom HostBridge.liftHost at h
  cases hT : StellarAsset.transferFrom env.ctx env.state spender owner dest amt with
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

private theorem tokenBalance_preserves_ctx {env next : EnvState}
    {account : StellarAsset.Address} {bal : Int}
    (h : HostBridge.tokenBalance env account = ok (bal, next)) :
    next.ctx = env.ctx := by
  unfold HostBridge.tokenBalance HostBridge.liftHost at h
  cases hb : StellarAsset.balance env.ctx env.state account with
  | error => simp [hb, Except.map, Result.fail_eq_vis] at h
  | ok p =>
    simp [hb, Except.map] at h
    rcases h with ⟨_, rfl⟩
    rfl

private theorem tokenAllowance_preserves_ctx {env next : EnvState}
    {owner spender : StellarAsset.Address} {val : Int}
    (h : HostBridge.tokenAllowance env owner spender = ok (val, next)) :
    next.ctx = env.ctx := by
  unfold HostBridge.tokenAllowance HostBridge.liftHost at h
  cases ha : StellarAsset.allowance env.ctx env.state owner spender with
  | error => simp [ha, Except.map, Result.fail_eq_vis] at h
  | ok p =>
    simp [ha, Except.map] at h
    rcases h with ⟨_, rfl⟩
    rfl

private theorem invokeContract_preserves_ctx {env next : EnvState}
    {calleeId : Auth.ContractId} {func : String} {args : List RuntimeVal}
    {body : ExceptT HostError (StateM LedgerState.State) RuntimeVal} {ret : RuntimeVal}
    (h : HostBridge.invokeContract env calleeId func args body = ok (ret, next)) :
    next.ctx = env.ctx := by
  unfold HostBridge.invokeContract HostBridge.liftHost at h
  cases hc : LedgerState.call .prohibited calleeId func args body env.state with
  | mk res st =>
    cases res with
    | error => simp [hc, Except.map, Result.fail_eq_vis] at h
    | ok v =>
      simp [hc, Except.map] at h
      rcases h with ⟨_, rfl⟩
      rfl

private theorem storageGet_after_set_and_emit {env eSet next : EnvState}
    {key : types.pool.HubAssetKey} {snap : types.pool.MarketStateSnapshot}
    {topics : List RuntimeVal} {evVal : RuntimeVal}
    (hSet : HostBridge.storageSet env .persistent marketCodec key snap = ok eSet)
    (hEv : HostBridge.emitEvent eSet topics evVal = ok next)
    (hFits : snap.hub_asset.asset < 2^64) :
    HostBridge.storageGet next .persistent marketCodec key = ok (some snap) := by
  have hGet := HostBridge.storageGet_after_set hSet (marketCodec_roundtrip snap hFits)
  unfold HostBridge.emitEvent at hEv
  simp only [ok.injEq] at hEv
  subst hEv
  simpa [HostBridge.storageGet] using hGet

private theorem storageGet_congr_slot {env1 env2 : EnvState} {key : types.pool.HubAssetKey}
    (hCtx : env2.ctx = env1.ctx)
    (hSlot : env2.state.store (env1.ctx.storage.slot .persistent (marketCodec.encodeKey key)) =
             env1.state.store (env1.ctx.storage.slot .persistent (marketCodec.encodeKey key))) :
    HostBridge.storageGet env2 .persistent marketCodec key =
      HostBridge.storageGet env1 .persistent marketCodec key := by
  simp only [HostBridge.storageGet, Storage.get, Storage.has,
    SorobanLean.Host.Storage.hasContractData, SorobanLean.Host.Storage.getContractData,
    SorobanLean.Host.Storage.valueAt, hCtx, hSlot]

/-- An inbound SAC transfer preserves `HostMarketSynced` because SAC balances live in
`SacContractBalance.key` slots disjoint from `PoolKey::State`. -/
theorem HostMarketSynced.after_sacTransfer {env e1 : EnvState}
    {sender dest : StellarAsset.Address} {amt : Int}
    {key : types.pool.HubAssetKey} {c : market_cache.Cache}
    (hSync : HostMarketSynced env key c)
    (hTr : HostBridge.sacTransfer env sender dest amt = ok e1) :
    HostMarketSynced e1 key c := by
  have hCtx := sacTransfer_preserves_ctx hTr
  have hSlot := HostBridge.sacTransfer_preserves_persistent_other_slots hTr
    (env.ctx.storage.slot .persistent (marketCodec.encodeKey key))
    (by simp [SorobanLean.Host.Storage.Context.slot])
    (fun owner hEq =>
      marketKey_ne_sacBalanceKey key owner (congrArg SorobanLean.Host.Storage.Slot.key hEq))
  obtain ⟨raw, hRaw, hGet⟩ := hSync.host_synced
  exact {
    host_synced := ⟨raw, hRaw, by rw [storageGet_congr_slot hCtx hSlot]; exact hGet⟩
    synced := hSync.synced
    hub_asset_eq := hSync.hub_asset_eq
    asset_fits := hSync.asset_fits
  }

private theorem snapshot_eq (c : market_cache.Cache) :
    market_cache.report.Cache.snapshot c = ok (PoolAeneas.Proofs.snapOf c) := by
  simp [market_cache.report.Cache.snapshot, math.fp.Ray.raw,
    types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    aeneas_pool_shim.Address.Insts.CoreCloneClone.clone,
    core.clone.impls.CloneU32.clone, lift, PoolAeneas.Proofs.snapOf]

private theorem sacTransfer_contract_preserves_source_auth {env next : EnvState}
    {fromId toId : Auth.ContractId} {amt : Int}
    (noSigned : env.state.signedAuthorization = none)
    (h : HostBridge.sacTransfer env (.contract fromId) (.contract toId) amt = ok next) :
    next.state.signedAuthorization = none ∧
    next.state.auth.frames = env.state.auth.frames ∧
    next.state.auth.source = env.state.auth.source := by
  unfold HostBridge.sacTransfer HostBridge.liftHost at h
  cases hTr : StellarAsset.transfer env.ctx env.state (.contract fromId) (.contract toId) none amt with
  | error => simp [hTr, Except.map, Result.fail_eq_vis] at h
  | ok st =>
    simp only [hTr, Except.map, ok.injEq] at h
    subst next
    unfold StellarAsset.transfer at hTr
    split at hTr
    · contradiction
    · obtain ⟨checked, hAuth, hTr⟩ := SacContractBalance.successfulBind hTr
      obtain ⟨live, hExt, hTr⟩ := SacContractBalance.successfulBind hTr
      change (do
        let spent ← StellarAsset.spend env.ctx live (.contract fromId) amt
        let received ← StellarAsset.receive env.ctx spent (.contract toId) amt
        let events ← StellarAsset.transferEvent env.ctx received
          (.contract fromId) (.contract toId) none amt
        pure { received with events }) = .ok st at hTr
      obtain ⟨spent, hSpend, hTr⟩ := SacContractBalance.successfulBind hTr
      obtain ⟨received, hRec, hTr⟩ := SacContractBalance.successfulBind hTr
      obtain ⟨events, _, hDone⟩ := SacContractBalance.successfulBind hTr
      cases hDone
      have hAuthFields : checked.signedAuthorization = none ∧
          checked.auth.frames = env.state.auth.frames ∧
          checked.auth.source = env.state.auth.source := by
        unfold StellarAsset.authorize LedgerState.authorizeAddressOpt at hAuth
        simp only [noSigned, StellarAsset.Address.toStrKey, Except.mapError, Except.map] at hAuth
        cases hA : SourceAccountAuth.authorizeContract env.state.auth fromId .current with
        | error => simp [hA] at hAuth
        | ok auth' =>
          simp only [hA, Except.ok.injEq] at hAuth
          subst checked
          unfold SourceAccountAuth.authorizeContract at hA
          cases hFr : env.state.auth.frames with
          | nil => simp [hFr] at hA
          | cons f fs =>
            simp only [hFr] at hA
            cases hTry : InvokerAuth.tryAuthorize (f :: fs) env.state.auth.invokerTrackers
                fromId .current with
            | none => simp [hTry] at hA
            | some tr =>
              simp only [hTry, Except.ok.injEq] at hA
              subst auth'
              exact ⟨rfl, rfl, rfl⟩
      have hExtFields : live.signedAuthorization = checked.signedAuthorization ∧
          live.auth = checked.auth := by
        unfold StellarAsset.extend at hExt
        obtain ⟨_, _, hDone⟩ := SacContractBalance.successfulBind hExt
        cases hDone; exact ⟨rfl, rfl⟩
      obtain ⟨_, _, hSpEq⟩ := SacContractBalance.map_eq_ok hSpend
      obtain ⟨_, _, hRcEq⟩ := SacContractBalance.map_eq_ok hRec
      have hSpendFields : spent.signedAuthorization = live.signedAuthorization ∧
          spent.auth = live.auth := by cases hSpEq; exact ⟨rfl, rfl⟩
      have hRecFields : received.signedAuthorization = spent.signedAuthorization ∧
          received.auth = spent.auth := by cases hRcEq; exact ⟨rfl, rfl⟩
      exact ⟨by rw [hRecFields.1, hSpendFields.1, hExtFields.1, hAuthFields.1],
        by rw [hRecFields.2, hSpendFields.2, hExtFields.2, hAuthFields.2.1],
        by rw [hRecFields.2, hSpendFields.2, hExtFields.2, hAuthFields.2.2]⟩

/-! ### Pool-Side & Controller→Pool Settlement Flows

Per `contracts/pool/src/lib.rs:9-11, 33`:
- Every pool mutator enforces `#[only_owner]` (authenticating `poolOwner` = Controller).
- Outgoing pool mutators (`withdraw`, `borrow`, `strategy`, `revenue`) call
  `cache.transfer_out` (`poolAddr → recipient`) inside the pool.
- Zero-transfer pool mutators (`net_settle`, `seize`) move no tokens.
- Inbound pool mutators (`supply`, `repay`, `recapitalize`) receive tokens transferred by
  the Controller **before** calling the pool (`poolSupplyFlow` moves zero tokens;
  `poolRepayFlow` and `poolRecapitalizeFlow` only transfer out any `overpayment` / `refund`).
  Their combined two-party Controller→Pool settlement flows (`controllerSupplyPoolFlow`,
  `controllerRepayPoolFlow`, `controllerRecapitalizePoolFlow`) compose the Controller's
  pre-call inbound `sacTransfer payer poolAddr` with the `#[only_owner]` pool mutator. -/

/-- Pool-side `supply` mutator (`contracts/pool/src/lib.rs:131-134`, `ops/supply.rs:21-41`):
authenticates `poolOwner` (`#[only_owner]`), executes Aeneas `ops.supply.apply`, persists
`PoolKey::State`, and emits `"supply"`. Moves zero SAC tokens inside the pool (the Controller
transfers underlying into the pool beforehand). -/
def poolSupplyFlow (poolOwner : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolSupplyEntry) :
    Result (types.pool.PoolPositionMutation × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let (mutation, snap) ← ops.supply.apply () entry
  let e2 ← HostBridge.storageSet e1 .persistent marketCodec entry.action.hub_asset snap
  let e3 ← HostBridge.emitEvent e2 [.symbol "supply".toUTF8] (.int128 .signed mutation.actual_amount.bv)
  ok (mutation, e3)

/-- Combined two-party Controller→Pool `supply` settlement (`contracts/pool/src/lib.rs:9-11`,
`ops/supply.rs:3`): Controller transfers `entry.action.amount` from `payer` to `poolAddr`,
then invokes `#[only_owner]` `poolSupplyFlow poolOwner`. -/
def controllerSupplyPoolFlow (poolOwner payer poolAddr : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolSupplyEntry) :
    Result (types.pool.PoolPositionMutation × EnvState) := do
  let e1 ← HostBridge.sacTransfer env payer poolAddr entry.action.amount.val
  poolSupplyFlow poolOwner e1 entry

/-- Alias for the combined Controller→Pool `supply` settlement flow. -/
abbrev supplyFlow := controllerSupplyPoolFlow

/-- Pool-side `withdraw` mutator (`contracts/pool/src/lib.rs:155-165`, `ops/withdraw.rs:30-51`):
`#[only_owner]` auth of `poolOwner`, Aeneas `ops.withdraw.accounting`, outgoing `cache.transfer_out`
(`poolAddr → recipient` for `out.net_transfer`), `storageSet` under `PoolKey::State`, and
`"withdraw"` event. -/
def withdrawFlow (poolOwner poolAddr recipient : StellarAsset.Address) (isl : Bool) (env : EnvState)
    (entry : types.pool.PoolWithdrawEntry) :
    Result (ops.withdraw.WithdrawOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let out ← ops.withdraw.accounting () isl entry
  let e2 ← HostBridge.sacTransfer e1 poolAddr recipient out.net_transfer.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec entry.action.hub_asset out.snapshot
  let e4 ← HostBridge.emitEvent e3 [.symbol "withdraw".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

/-- Pool-side `borrow` mutator (`contracts/pool/src/lib.rs:141-150`, `ops/borrow.rs:27-35`):
`#[only_owner]` auth of `poolOwner`, Aeneas `ops.borrow.accounting`, outgoing `cache.transfer_out`
(`poolAddr → recipient` for `out.mutation.actual_amount`), `storageSet` under `PoolKey::State`,
and `"borrow"` event. -/
def borrowFlow (poolOwner poolAddr recipient : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolBorrowEntry) :
    Result (ops.borrow.BorrowOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let out ← ops.borrow.accounting () entry
  let e2 ← HostBridge.sacTransfer e1 poolAddr recipient out.mutation.actual_amount.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec entry.action.hub_asset out.snapshot
  let e4 ← HostBridge.emitEvent e3 [.symbol "borrow".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

/-- Pool-side `repay` mutator (`contracts/pool/src/lib.rs:169-174`, `ops/repay.rs:25-34`):
`#[only_owner]` auth of `poolOwner`, Aeneas `ops.repay.accounting`, optional outgoing
overpayment refund (`poolAddr → payer` for `out.overpayment` via `cache.transfer_out`),
`storageSet` under `PoolKey::State`, and `"repay"` event. The Controller transfers gross
`action.amount` into the pool before calling this mutator. -/
def poolRepayFlow (poolOwner poolAddr payer : StellarAsset.Address) (env : EnvState)
    (action : types.pool.PoolAction) :
    Result (ops.repay.RepayOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let out ← ops.repay.accounting () action
  let e2 ← if out.overpayment.val = 0 then ok e1
    else HostBridge.sacTransfer e1 poolAddr payer out.overpayment.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec action.hub_asset out.snapshot
  let e4 ← HostBridge.emitEvent e3 [.symbol "repay".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

/-- Combined two-party Controller→Pool `repay` settlement (`contracts/pool/src/lib.rs:9-11`,
`ops/repay.rs:3, 25-34`): Controller transfers gross `action.amount` (`payer → poolAddr`),
then invokes `#[only_owner]` `poolRepayFlow` which refunds any `out.overpayment` back to `payer`. -/
def controllerRepayPoolFlow (poolOwner payer poolAddr : StellarAsset.Address) (env : EnvState)
    (action : types.pool.PoolAction) :
    Result (ops.repay.RepayOutcome × EnvState) := do
  let e1 ← HostBridge.sacTransfer env payer poolAddr action.amount.val
  poolRepayFlow poolOwner poolAddr payer e1 action

/-- Alias for the combined Controller→Pool `repay` settlement flow. -/
abbrev repayFlow := controllerRepayPoolFlow

/-! ### Remaining 5 Pool Operations (`net_settle`, `seize`, `recapitalize`, `strategy`, `revenue`) -/

/-- Pool-side `net_settle` mutator (`contracts/pool/src/lib.rs:239-245`, `ops/net_settle.rs`):
`#[only_owner]` auth of `poolOwner`, Aeneas `ops.net_settle.apply`, `storageSet`, `"net_settle"`
event; moves zero SAC tokens. -/
def netSettleFlow (poolOwner : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolNetSettleEntry) :
    Result (types.pool.PoolNetSettleResult × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let (res, snap) ← ops.net_settle.apply () entry
  let e2 ← HostBridge.storageSet e1 .persistent marketCodec entry.hub_asset snap
  let e3 ← HostBridge.emitEvent e2 [.symbol "net_settle".toUTF8]
    (.int128 .signed res.settled_amount.bv)
  ok (res, e3)

/-- Pool-side `seize_positions` mutator (`contracts/pool/src/lib.rs:230-235`, `ops/seize.rs`):
`#[only_owner]` auth of `poolOwner`, Aeneas `ops.seize.apply`, `storageSet`, `"seize"` event;
moves zero SAC tokens. -/
def seizeFlow (poolOwner : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolSeizeEntry) :
    Result (types.pool.MarketStateSnapshot × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let snap ← ops.seize.apply () entry
  let e2 ← HostBridge.storageSet e1 .persistent marketCodec entry.hub_asset snap
  let e3 ← HostBridge.emitEvent e2 [.symbol "seize".toUTF8]
    (.int128 .signed entry.position.scaled_amount.bv)
  ok (snap, e3)

/-- Pool-side `recapitalize` mutator (`contracts/pool/src/lib.rs:188-196`,
`ops/recapitalize.rs:26-38`): `#[only_owner]` auth of `poolOwner`, Aeneas
`ops.recapitalize.accounting`, optional excess refund `cache.transfer_out(&payer, refund)`,
`storageSet`, and `"recapitalize"` event. -/
def poolRecapitalizeFlow (poolOwner poolAddr payer : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env : EnvState) (amount : Std.I128) :
    Result (ops.recapitalize.RecapitalizationOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let out ← ops.recapitalize.accounting () hubAsset amount
  let snap ← market_cache.report.Cache.snapshot out.cache
  let e2 ← if out.refund.val = 0 then ok e1
    else HostBridge.sacTransfer e1 poolAddr payer out.refund.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec hubAsset snap
  let e4 ← HostBridge.emitEvent e3 [.symbol "recapitalize".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

/-- Combined two-party Controller→Pool `recapitalize` settlement (`contracts/pool/src/lib.rs:186-187`,
`ops/recapitalize.rs:4, 26-38`): Controller transfers `amount` (`payer → poolAddr`), then invokes
`#[only_owner]` `poolRecapitalizeFlow` which refunds any excess `out.refund` back to `payer`. -/
def controllerRecapitalizePoolFlow (poolOwner payer poolAddr : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env : EnvState) (amount : Std.I128) :
    Result (ops.recapitalize.RecapitalizationOutcome × EnvState) := do
  let e1 ← HostBridge.sacTransfer env payer poolAddr amount.val
  poolRecapitalizeFlow poolOwner poolAddr payer hubAsset e1 amount

/-- Alias for the combined Controller→Pool `recapitalize` settlement flow. -/
abbrev recapitalizeFlow := controllerRecapitalizePoolFlow

/-- Pool-side `create_strategy` mutator (`contracts/pool/src/lib.rs:216-224`,
`ops/strategy.rs:29-48`): `#[only_owner]` auth of `poolOwner`, Aeneas `ops.strategy.accounting`,
outgoing `cache.transfer_out(receiver, amount_received)`, `storageSet`, `"strategy"` event. -/
def strategyFlow (poolOwner poolAddr receiver : StellarAsset.Address) (chargeFee : Bool)
    (env : EnvState) (action : types.pool.PoolAction) :
    Result (ops.strategy.StrategyOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let out ← ops.strategy.accounting () action chargeFee
  let snap ← market_cache.report.Cache.snapshot out.cache
  let e2 ← HostBridge.sacTransfer e1 poolAddr receiver out.mutation.amount_received.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec action.hub_asset snap
  let e4 ← HostBridge.emitEvent e3 [.symbol "strategy".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

/-- Pool-side `claim_revenue` mutator (`contracts/pool/src/lib.rs:253-256`,
`ops/revenue.rs:21-33`): `#[only_owner]` auth of `poolOwner`, Aeneas `ops.revenue.accounting`,
optional outgoing `cache.transfer_out(&owner, actual_amount)` directly to `poolOwner`,
`storageSet`, `"claim_revenue"` event. -/
def revenueFlow (poolOwner poolAddr : StellarAsset.Address) (env : EnvState)
    (hubAsset : types.pool.HubAssetKey) :
    Result (ops.revenue.RevenueOutcome × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let out ← ops.revenue.accounting () hubAsset
  let snap ← market_cache.report.Cache.snapshot out.cache
  let e2 ← if out.mutation.actual_amount.val = 0 then ok e1
    else HostBridge.sacTransfer e1 poolAddr poolOwner out.mutation.actual_amount.val
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec hubAsset snap
  let e4 ← HostBridge.emitEvent e3 [.symbol "claim_revenue".toUTF8]
    (.int128 .signed out.mutation.actual_amount.bv)
  ok (out, e4)

/-! ### `#[only_owner]` Unauthorized Atomic Rollback Theorems -/

private theorem sacTransfer_contract_then_unauth_fail {α : Type} {env : EnvState}
    {payerId poolId : Auth.ContractId} {amt : Int}
    {poolOwner : SourceAccountAuth.Account} {k : EnvState → Result α}
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source)
    (hk : ∀ e1, e1.state.signedAuthorization = none → e1.state.auth.frames ≠ [] →
      poolOwner ≠ e1.state.auth.source → k e1 = .fail .panic) :
    (do let e1 ← HostBridge.sacTransfer env (.contract payerId) (.contract poolId) amt; k e1) =
      .fail .panic := by
  unfold HostBridge.sacTransfer HostBridge.liftHost
  cases hTr : StellarAsset.transfer env.ctx env.state (.contract payerId) (.contract poolId) none amt with
  | error => simp [Except.map]
  | ok st =>
    have hOk : HostBridge.sacTransfer env (.contract payerId) (.contract poolId) amt =
        ok { env with state := st } := by
      simp [HostBridge.sacTransfer, HostBridge.liftHost, hTr, Except.map]
    obtain ⟨hNoS, hFr, hSrc⟩ := sacTransfer_contract_preserves_source_auth noSigned hOk
    simp only [Except.map, Bind.bind, bind_ok]
    exact hk { env with state := st } hNoS (by rw [hFr]; exact nonempty) (by rw [hSrc]; exact wrong)

theorem poolSupplyFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (env : EnvState) (entry : types.pool.PoolSupplyEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (poolSupplyFlow (.account poolOwner)) env entry = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [poolSupplyFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem controllerSupplyPoolFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (payerId poolId : Auth.ContractId) (env : EnvState) (entry : types.pool.PoolSupplyEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic
      (controllerSupplyPoolFlow (.account poolOwner) (.contract payerId) (.contract poolId))
      env entry = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  exact sacTransfer_contract_then_unauth_fail noSigned nonempty wrong fun e1 h1 h2 h3 => by
    simp [poolSupplyFlow, requireAuth_source_wrong_account h1 h2 h3]

theorem withdrawFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr recipient : StellarAsset.Address) (isl : Bool)
    (env : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (withdrawFlow (.account poolOwner) poolAddr recipient isl) env entry =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [withdrawFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem borrowFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr recipient : StellarAsset.Address) (env : EnvState) (entry : types.pool.PoolBorrowEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (borrowFlow (.account poolOwner) poolAddr recipient) env entry =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [borrowFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem poolRepayFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr payer : StellarAsset.Address) (env : EnvState) (action : types.pool.PoolAction)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (poolRepayFlow (.account poolOwner) poolAddr payer) env action =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [poolRepayFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem controllerRepayPoolFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (payerId poolId : Auth.ContractId) (env : EnvState) (action : types.pool.PoolAction)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic
      (controllerRepayPoolFlow (.account poolOwner) (.contract payerId) (.contract poolId))
      env action = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  exact sacTransfer_contract_then_unauth_fail noSigned nonempty wrong fun e1 h1 h2 h3 => by
    simp [poolRepayFlow, requireAuth_source_wrong_account h1 h2 h3]

theorem netSettleFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (env : EnvState) (entry : types.pool.PoolNetSettleEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (netSettleFlow (.account poolOwner)) env entry = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [netSettleFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem seizeFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (env : EnvState) (entry : types.pool.PoolSeizeEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (seizeFlow (.account poolOwner)) env entry = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [seizeFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem poolRecapitalizeFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr payer : StellarAsset.Address) (hubAsset : types.pool.HubAssetKey)
    (env : EnvState) (amount : Std.I128)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (poolRecapitalizeFlow (.account poolOwner) poolAddr payer hubAsset) env amount =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [poolRecapitalizeFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem controllerRecapitalizePoolFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (payerId poolId : Auth.ContractId) (hubAsset : types.pool.HubAssetKey)
    (env : EnvState) (amount : Std.I128)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic
      (controllerRecapitalizePoolFlow (.account poolOwner) (.contract payerId) (.contract poolId) hubAsset)
      env amount = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  exact sacTransfer_contract_then_unauth_fail noSigned nonempty wrong fun e1 h1 h2 h3 => by
    simp [poolRecapitalizeFlow, requireAuth_source_wrong_account h1 h2 h3]

theorem strategyFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr receiver : StellarAsset.Address) (chargeFee : Bool)
    (env : EnvState) (action : types.pool.PoolAction)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (strategyFlow (.account poolOwner) poolAddr receiver chargeFee) env action =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [strategyFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem revenueFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState)
    (hubAsset : types.pool.HubAssetKey)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (revenueFlow (.account poolOwner) poolAddr) env hubAsset =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [revenueFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

/-! ### Isolation, Storage Commit & Accounting Correspondence Theorems -/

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

private theorem inbound_then_pool_effects_isolated {env e0 next : EnvState}
    {inFrom inTo : StellarAsset.Address} {inAmt : Int}
    {hubKey : types.pool.HubAssetKey} {topic : String} {evVal : RuntimeVal}
    (hIn : HostBridge.sacTransfer env inFrom inTo inAmt = ok e0)
    (hPoolIso :
      (∀ slot, slot.durability ≠ .temporary →
        (∀ owner, slot ≠ e0.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
        slot ≠ e0.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey) →
        next.state.store slot = e0.state.store slot) ∧
      ∃ prior, next.state.events.toList = prior ++
        [⟨e0.ctx.contractId, [.symbol topic.toUTF8], evVal, false, true⟩]) :
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol topic.toUTF8], evVal, false, true⟩] := by
  have hCtx := sacTransfer_preserves_ctx hIn
  refine ⟨fun slot hNonTemp hNonSac hNonMkt => ?_, by
    obtain ⟨prior, hEv⟩ := hPoolIso.2
    exact ⟨prior, by rw [hCtx] at hEv; exact hEv⟩⟩
  have s2 := hPoolIso.1 slot hNonTemp (by intro owner; rw [hCtx]; exact hNonSac owner)
    (by rw [hCtx]; exact hNonMkt)
  have s1 := HostBridge.sacTransfer_preserves_persistent_other_slots hIn slot hNonTemp hNonSac
  rw [s2, s1]

theorem poolSupplyFlow_accounting_and_isolation (poolOwner : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hfit : ∃ q : Int, FixedPoint.Spec.IsFloor
      (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
      c.supply_index.val q ∧ q < 2^127)
    (mutation : types.pool.PoolPositionMutation)
    (hFlow : poolSupplyFlow poolOwner env entry = ok (mutation, next)) :
    (0 < entry.action.amount.val →
      entry.action.position.scaled_amount.val < mutation.position.scaled_amount.val) ∧
    (¬ 0 < entry.action.amount.val →
      mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val) ∧
    mutation.actual_amount = entry.action.amount ∧
    PoolAeneas.Proofs.IndexInRange mutation.market_index ∧
    mutation.asset_decimals.val ≤ 18 ∧
    (∃ c' : market_cache.Cache,
      PoolAeneas.Proofs.PoolInv c' ∧
      HostBridge.storageGet next .persistent marketCodec entry.action.hub_asset =
        ok (some (PoolAeneas.Proofs.snapOf c'))) ∧
    (∀ slot, slot.durability ≠ .temporary →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey entry.action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "supply".toUTF8], .int128 .signed mutation.actual_amount.bv,
        false, true⟩] := by
  unfold poolSupplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨mutation', snap⟩, hSup, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hSum := PoolAeneas.Proofs.supply_summary_holds () entry c hHost.synced hinv hdec hA hfit
    (mutation', snap) hSup
  obtain ⟨_, _, _, c', _, _, _, _, _, _, _, _, hSnap, hInv', _, _, hCeq, _⟩ :=
    PoolAeneas.Proofs.supply_apply_spec () entry c hHost.synced hinv hdec hA hfit
      (mutation', snap) hSup
  dsimp only at hSnap
  have hFits : snap.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf]
    rw [show c'.hub_asset = c.hub_asset by rw [hCeq], hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h2 h3 hFits
  rw [hSnap] at hGet
  have hIso := step3_no_transfer_effects_isolated h1 h2 h3
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2, ⟨c', hInv', hGet⟩, hIso.1, hIso.2⟩

theorem supplyFlow_accounting_and_isolation (poolOwner payer poolAddr : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hfit : ∃ q : Int, FixedPoint.Spec.IsFloor
      (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
      c.supply_index.val q ∧ q < 2^127)
    (mutation : types.pool.PoolPositionMutation)
    (hFlow : controllerSupplyPoolFlow poolOwner payer poolAddr env entry = ok (mutation, next)) :
    (0 < entry.action.amount.val →
      entry.action.position.scaled_amount.val < mutation.position.scaled_amount.val) ∧
    (¬ 0 < entry.action.amount.val →
      mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val) ∧
    mutation.actual_amount = entry.action.amount ∧
    PoolAeneas.Proofs.IndexInRange mutation.market_index ∧
    mutation.asset_decimals.val ≤ 18 ∧
    (∃ c' : market_cache.Cache,
      PoolAeneas.Proofs.PoolInv c' ∧
      HostBridge.storageGet next .persistent marketCodec entry.action.hub_asset =
        ok (some (PoolAeneas.Proofs.snapOf c'))) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey entry.action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "supply".toUTF8], .int128 .signed mutation.actual_amount.bv,
        false, true⟩] := by
  unfold controllerSupplyPoolFlow at hFlow
  obtain ⟨e1, hIn, hPool⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  have hHost1 := hHost.after_sacTransfer hIn
  obtain ⟨h1, h2, h3, h4, h5, hGet, hSlot, hEv⟩ :=
    poolSupplyFlow_accounting_and_isolation poolOwner e1 next entry c hHost1 hinv hdec hA hfit
      mutation hPool
  have hIso := inbound_then_pool_effects_isolated hIn
    ⟨fun slot hNonTemp _ hNonMkt => hSlot slot hNonTemp hNonMkt, hEv⟩
  exact ⟨h1, h2, h3, h4, h5, hGet, hIso.1, hIso.2⟩

theorem withdrawFlow_accounting_and_isolation (poolOwner poolAddr recipient : StellarAsset.Address)
    (isl : Bool) (env next : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (out : ops.withdraw.WithdrawOutcome)
    (hFlow : withdrawFlow poolOwner poolAddr recipient isl env entry = ok (out, next)) :
    0 ≤ out.mutation.position.scaled_amount.val ∧
    (0 < entry.action.amount.val → 0 < entry.action.position.scaled_amount.val →
      out.mutation.position.scaled_amount.val < entry.action.position.scaled_amount.val) ∧
    (entry.action.position.scaled_amount.val ≤ 0 →
      out.mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val) ∧
    0 ≤ out.mutation.actual_amount.val ∧ out.mutation.actual_amount.val ≤ entry.action.amount.val ∧
    PoolAeneas.Proofs.IndexInRange out.mutation.market_index ∧
    out.mutation.asset_decimals.val ≤ 18 ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧
    HostBridge.storageGet next .persistent marketCodec entry.action.hub_asset = ok (some out.snapshot) ∧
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
  have hSum := PoolAeneas.Proofs.withdraw_summary_partial_nofit () isl entry c hHost.synced hinv hdec
    out' hWd
  have hPoolInv := PoolAeneas.Proofs.withdraw_poolInv_nofit () isl entry c hHost.synced hinv hdec
    out' hWd
  have hfit := PoolAeneas.Proofs.withdraw_fit_of_ok () isl entry c hHost.synced out' hWd
  have hWdSpec := PoolAeneas.Proofs.withdraw_accounting_spec () isl entry c hHost.synced hinv hdec
    hfit out' hWd
  have hSnap : out'.snapshot = PoolAeneas.Proofs.snapOf out'.cache :=
    hWdSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1
  have hHubEq : out'.cache.hub_asset = c.hub_asset := by
    have hCeq := hWdSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2
    rw [hCeq]
  have hFits : out'.snapshot.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, hHubEq, hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h3 h4 hFits
  have hIso := step4_effects_isolated h1 h2 h3 h4
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2.1, hSum.2.2.2.2.2.1,
    hSum.2.2.2.2.2.2, hPoolInv, hGet, hIso.1, hIso.2⟩

theorem borrowFlow_accounting_and_isolation (poolOwner poolAddr recipient : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (out : ops.borrow.BorrowOutcome)
    (hFlow : borrowFlow poolOwner poolAddr recipient env entry = ok (out, next)) :
    0 < entry.action.amount.val ∧
    entry.action.position.scaled_amount.val < out.mutation.position.scaled_amount.val ∧
    out.mutation.actual_amount = entry.action.amount ∧
    PoolAeneas.Proofs.IndexInRange out.mutation.market_index ∧
    out.mutation.asset_decimals.val ≤ 18 ∧
    HostBridge.storageGet next .persistent marketCodec entry.action.hub_asset = ok (some out.snapshot) ∧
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
  have hSum := PoolAeneas.Proofs.borrow_summary_holds () entry c hHost.synced hinv hdec hA out' hBor
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, hSnap, _, _, _, hCeq, _⟩ :=
    PoolAeneas.Proofs.borrow_accounting_spec () entry c hHost.synced hinv hdec hA out' hBor
  have hFits : out'.snapshot.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf]
    rw [show out'.cache.hub_asset = c.hub_asset by rw [hCeq], hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h3 h4 hFits
  have hIso := step4_effects_isolated h1 h2 h3 h4
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2, hGet, hIso.1, hIso.2⟩

theorem poolRepayFlow_accounting_and_isolation (poolOwner poolAddr payer : StellarAsset.Address)
    (env next : EnvState) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hHost : HostMarketSynced env action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (out : ops.repay.RepayOutcome)
    (hFlow : poolRepayFlow poolOwner poolAddr payer env action = ok (out, next)) :
    0 ≤ out.mutation.actual_amount.val ∧
    out.mutation.actual_amount.val ≤ action.amount.val ∧
    HostBridge.storageGet next .persistent marketCodec action.hub_asset = ok (some out.snapshot) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "repay".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold poolRepayFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', hRep, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hSum := PoolAeneas.Proofs.repay_summary_holds_nofit () action c hHost.synced hinv hdec
    out' hRep
  have hfit := PoolAeneas.Proofs.repay_fit_of_ok () action c hHost.synced out' hRep
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, hSnap, _, _, _, hCeq⟩ :=
    PoolAeneas.Proofs.repay_accounting_spec () action c hHost.synced hinv hdec hfit out' hRep
  have hFits : out'.snapshot.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf]
    rw [show out'.cache.hub_asset = c.hub_asset by rw [hCeq], hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h3 h4 hFits
  have hIso := step4_opt_transfer_effects_isolated h1 h2 h3 h4
  exact ⟨hSum.1, hSum.2, hGet, hIso.1, hIso.2⟩

theorem repayFlow_accounting_and_isolation (poolOwner payer poolAddr : StellarAsset.Address)
    (env next : EnvState) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hHost : HostMarketSynced env action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (out : ops.repay.RepayOutcome)
    (hFlow : controllerRepayPoolFlow poolOwner payer poolAddr env action = ok (out, next)) :
    0 ≤ out.mutation.actual_amount.val ∧
    out.mutation.actual_amount.val ≤ action.amount.val ∧
    HostBridge.storageGet next .persistent marketCodec action.hub_asset = ok (some out.snapshot) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey action.hub_asset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "repay".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold controllerRepayPoolFlow at hFlow
  obtain ⟨e1, hIn, hPool⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  have hHost1 := hHost.after_sacTransfer hIn
  obtain ⟨h1, h2, hGet, hSlot, hEv⟩ :=
    poolRepayFlow_accounting_and_isolation poolOwner poolAddr payer e1 next action c hHost1
      hinv hdec out hPool
  have hIso := inbound_then_pool_effects_isolated hIn ⟨hSlot, hEv⟩
  exact ⟨h1, h2, hGet, hIso.1, hIso.2⟩

theorem netSettleFlow_accounting_and_isolation (poolOwner : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolNetSettleEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hposS : entry.supply_position.scaled_amount.val ≤ c.supplied.val)
    (hposD : entry.debt_position.scaled_amount.val ≤ c.borrowed.val)
    (hV : PoolAeneas.Proofs.ValueCeil c)
    (res : types.pool.PoolNetSettleResult)
    (hFlow : netSettleFlow poolOwner env entry = ok (res, next)) :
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
        (entry.debt_position.scaled_amount.val - res.debt_position.scaled_amount.val) ∧
      HostBridge.storageGet next .persistent marketCodec entry.hub_asset =
        ok (some (PoolAeneas.Proofs.snapOf c'))) ∧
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
    c', hSnap, hinv', h09, hsup', hbor', hc'eq⟩ :=
    PoolAeneas.Proofs.net_settle_apply_spec () entry c hHost.synced hinv hdec hfitS hfitD
      (res', snap) hNS
  dsimp only at hSnap
  have hCeil' : PoolAeneas.Proofs.ValueCeil c' := by
    have hsi := hinv.si_lo
    have hbi := hinv.bi_lo
    refine hV.of_le ?_ ?_
    · rw [show c'.supply_index = c.supply_index by rw [hc'eq]]
      exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)
    · rw [show c'.borrow_index = c.borrow_index by rw [hc'eq]]
      exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)
  have hFits : snap.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf]
    rw [show c'.hub_asset = c.hub_asset by rw [hc'eq], hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h2 h3 hFits
  rw [hSnap] at hGet
  have hIso := step3_no_transfer_effects_isolated h1 h2 h3
  exact ⟨hg0, hgle, hns0, hnsle, hnd0, hndle, hpos, hzero,
    by rw [hidx]; exact PoolAeneas.Proofs.indexOf_inRange hinv,
    ⟨c', hinv', hinv'.shares, hCeil', hinv'.cash, by rw [hc'eq], h09, hsup', hbor', hGet⟩,
    hIso.1, hIso.2⟩

theorem seizeFlow_accounting_and_isolation (poolOwner : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolSeizeEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hV : PoolAeneas.Proofs.ValueCeil c)
    (snap : types.pool.MarketStateSnapshot)
    (hFlow : seizeFlow poolOwner env entry = ok (snap, next)) :
    0 ≤ entry.position.scaled_amount.val ∧
    HostBridge.storageGet next .persistent marketCodec entry.hub_asset = ok (some snap) ∧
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
    PoolAeneas.Proofs.seize_apply_spec () entry c hHost.synced hinv hV.supply_value_fits snap' hSz
  have hHubEq : c'.hub_asset = c.hub_asset := by
    cases hside : entry.side with
    | Deposit => rw [(hdep hside).2]
    | Borrow => rw [(hbor hside).2.2]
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
  have hFits : snap'.hub_asset.asset < 2^64 := by
    rw [hsnap]; simp only [PoolAeneas.Proofs.snapOf, hHubEq, hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h2 h3 hFits
  have hIso := step3_no_transfer_effects_isolated h1 h2 h3
  exact ⟨hp0, hGet, ⟨c', hsnap, hinv', hinv'.shares, hCeil', hinv'.cash, hcash,
    fun hs => ⟨(hdep hs).1, by rw [(hdep hs).2]⟩,
    fun hs => ⟨(hbor hs).1, (hbor hs).2.1⟩⟩,
    hIso.1, hIso.2⟩

theorem poolRecapitalizeFlow_accounting_and_isolation (poolOwner poolAddr payer : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env next : EnvState) (amount : Std.I128)
    (c : market_cache.Cache) (hHost : HostMarketSynced env hubAsset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hV : PoolAeneas.Proofs.ValueCeil c)
    (out : ops.recapitalize.RecapitalizationOutcome)
    (hFlow : poolRecapitalizeFlow poolOwner poolAddr payer hubAsset env amount = ok (out, next)) :
    0 ≤ amount.val ∧
    (∃ sf : Std.I128, guards.backing_shortfall c = ok sf ∧ 0 ≤ sf.val ∧
      out.mutation.actual_amount.val = min amount.val sf.val) ∧
    0 ≤ out.mutation.actual_amount.val ∧ out.mutation.actual_amount.val ≤ amount.val ∧
    0 ≤ out.refund.val ∧ out.refund.val = amount.val - out.mutation.actual_amount.val ∧
    out.cache.cash.val = c.cash.val + out.mutation.actual_amount.val ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧ PoolAeneas.Proofs.SharesInv out.cache ∧
    PoolAeneas.Proofs.ValueCeil out.cache ∧
    HostBridge.storageGet next .persistent marketCodec hubAsset =
      ok (some (PoolAeneas.Proofs.snapOf out.cache)) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubAsset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "recapitalize".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold poolRecapitalizeFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', hRec, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, hSnap, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  rw [snapshot_eq, ok.injEq] at hSnap; subst hSnap
  obtain ⟨hamt, hsf, hact0, hactle, href, hcash, hCeq, hinv'⟩ :=
    PoolAeneas.Proofs.recapitalize_accounting_spec () hubAsset amount c hHost.synced hinv out' hRec
  have hCeil' := PoolAeneas.Proofs.recapitalize_keeps_ceiling () hubAsset amount c hHost.synced
    hinv hV out' hRec
  have hFits : (PoolAeneas.Proofs.snapOf out'.cache).hub_asset.asset < 2^64 := by
    simp only [PoolAeneas.Proofs.snapOf]
    rw [show out'.cache.hub_asset = c.hub_asset by rw [hCeq], hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h3 h4 hFits
  have hIso := step4_opt_transfer_effects_isolated h1 h2 h3 h4
  exact ⟨hamt, hsf, hact0, hactle, by omega, href, hcash, hinv', hinv'.shares, hCeil', hGet,
    hIso.1, hIso.2⟩

theorem recapitalizeFlow_accounting_and_isolation (poolOwner payer poolAddr : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env next : EnvState) (amount : Std.I128)
    (c : market_cache.Cache) (hHost : HostMarketSynced env hubAsset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hV : PoolAeneas.Proofs.ValueCeil c)
    (out : ops.recapitalize.RecapitalizationOutcome)
    (hFlow : controllerRecapitalizePoolFlow poolOwner payer poolAddr hubAsset env amount = ok (out, next)) :
    0 ≤ amount.val ∧
    (∃ sf : Std.I128, guards.backing_shortfall c = ok sf ∧ 0 ≤ sf.val ∧
      out.mutation.actual_amount.val = min amount.val sf.val) ∧
    0 ≤ out.mutation.actual_amount.val ∧ out.mutation.actual_amount.val ≤ amount.val ∧
    0 ≤ out.refund.val ∧ out.refund.val = amount.val - out.mutation.actual_amount.val ∧
    out.cache.cash.val = c.cash.val + out.mutation.actual_amount.val ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧ PoolAeneas.Proofs.SharesInv out.cache ∧
    PoolAeneas.Proofs.ValueCeil out.cache ∧
    HostBridge.storageGet next .persistent marketCodec hubAsset =
      ok (some (PoolAeneas.Proofs.snapOf out.cache)) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubAsset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "recapitalize".toUTF8],
        .int128 .signed out.mutation.actual_amount.bv, false, true⟩] := by
  unfold controllerRecapitalizePoolFlow at hFlow
  obtain ⟨e1, hIn, hPool⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  have hHost1 := hHost.after_sacTransfer hIn
  obtain ⟨h1, h2, h3, h4, h5, h6, h7, h8, h9, h10, hGet, hSlot, hEv⟩ :=
    poolRecapitalizeFlow_accounting_and_isolation poolOwner poolAddr payer hubAsset e1 next amount
      c hHost1 hinv hV out hPool
  have hIso := inbound_then_pool_effects_isolated hIn ⟨hSlot, hEv⟩
  exact ⟨h1, h2, h3, h4, h5, h6, h7, h8, h9, h10, hGet, hIso.1, hIso.2⟩

theorem strategyFlow_accounting_and_isolation (poolOwner poolAddr receiver : StellarAsset.Address)
    (chargeFee : Bool) (env next : EnvState) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hHost : HostMarketSynced env action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hpar : PoolAeneas.Proofs.ParamsOk c)
    (hA : action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (out : ops.strategy.StrategyOutcome)
    (hFlow : strategyFlow poolOwner poolAddr receiver chargeFee env action = ok (out, next)) :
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
    HostBridge.storageGet next .persistent marketCodec action.hub_asset =
      ok (some (PoolAeneas.Proofs.snapOf out.cache)) ∧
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
  obtain ⟨snap, hSnap, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  rw [snapshot_eq, ok.injEq] at hSnap; subst hSnap
  obtain ⟨hamt, hpos, _, hf0, hfle, hfz, minted, _, hm0, hpos', hact, hrec, hidx, hdec',
    hinv', _, _, hcash, hCeq, _⟩ :=
    PoolAeneas.Proofs.strategy_accounting_spec () action chargeFee c hHost.synced hinv hpar hA
      out' hStrat
  have hCeil' := PoolAeneas.Proofs.strategy_keeps_ceiling () action chargeFee c hHost.synced
    hinv hpar hA out' hStrat
  have hFits : (PoolAeneas.Proofs.snapOf out'.cache).hub_asset.asset < 2^64 := by
    simp only [PoolAeneas.Proofs.snapOf]
    rw [show out'.cache.hub_asset = c.hub_asset by rw [hCeq], hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h3 h4 hFits
  have hIso := step4_effects_isolated h1 h2 h3 h4
  exact ⟨hamt, hpos, hf0, hfle, hfz, by omega, hact, hrec,
    by rw [hidx]; exact PoolAeneas.Proofs.indexOf_inRange hinv,
    by rw [hdec']; exact hpar.1,
    hcash, hinv', hinv'.shares, hCeil', hGet, hIso.1, hIso.2⟩

theorem revenueFlow_accounting_and_isolation (poolOwner poolAddr : StellarAsset.Address)
    (env next : EnvState) (hubAsset : types.pool.HubAssetKey)
    (c : market_cache.Cache) (hHost : HostMarketSynced env hubAsset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 27)
    (hV : PoolAeneas.Proofs.ValueCeil c)
    (out : ops.revenue.RevenueOutcome)
    (hFlow : revenueFlow poolOwner poolAddr env hubAsset = ok (out, next)) :
    0 ≤ out.mutation.actual_amount.val ∧ out.mutation.actual_amount.val ≤ c.cash.val ∧
    out.cache.cash.val = c.cash.val - out.mutation.actual_amount.val ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧ PoolAeneas.Proofs.SharesInv out.cache ∧
    PoolAeneas.Proofs.ValueCeil out.cache ∧
    ¬ (out.cache.supplied.val = 0 ∧ out.cache.borrowed.val ≠ 0) ∧
    HostBridge.storageGet next .persistent marketCodec hubAsset =
      ok (some (PoolAeneas.Proofs.snapOf out.cache)) ∧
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
  obtain ⟨snap, hSnap, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  rw [snapshot_eq, ok.injEq] at hSnap; subst hSnap
  have hfit := hV.revenue_fits hinv.shares (by have := hinv.si_lo; omega)
  obtain ⟨T, c1, _, hcr, hact0, hactle, _, hcash, hCeq, hinv', h09⟩ :=
    PoolAeneas.Proofs.revenue_accounting_spec () hubAsset c hHost.synced hinv hdec hfit out' hRev
  have hc1Fields : c1.cash = c.cash ∧ c1.hub_asset = c.hub_asset := by
    obtain ⟨_, _, _, _, _, hz, hp⟩ := hcr
    rcases lt_or_eq_of_le hact0 with hpos | he
    · obtain ⟨_, _, _, _, _, hce, _⟩ := hp hpos; exact ⟨by rw [hce], by rw [hce]⟩
    · rw [hz he.symm]; exact ⟨rfl, rfl⟩
  have hCeil' := PoolAeneas.Proofs.revenue_keeps_ceiling () hubAsset c hHost.synced hinv hdec hV
    out' hRev
  have hFits : (PoolAeneas.Proofs.snapOf out'.cache).hub_asset.asset < 2^64 := by
    simp only [PoolAeneas.Proofs.snapOf]
    rw [show out'.cache.hub_asset = c1.hub_asset by rw [hCeq], hc1Fields.2, hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit h3 h4 hFits
  have hIso := step4_opt_transfer_effects_isolated h1 h2 h3 h4
  exact ⟨hact0, hactle, by rw [hcash, hc1Fields.1], hinv', hinv'.shares, hCeil', h09, hGet,
    hIso.1, hIso.2⟩

/-! ## 3. SAC Token Balance Conservation (`sacTransfer` & `tokenTransferFrom`) -/

/-- Mathematical token balance stored in a contract's persistent SAC balance slot
(`0` when the entry is absent). -/
def sacBalanceVal : Option SacContractBalance.BalanceValue → Int
  | some v => v.amount
  | none => 0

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

private theorem tokenTransferFrom_ok_elim {env next : EnvState}
    {spender owner dest : StellarAsset.Address} {amt : Int}
    (h : HostBridge.tokenTransferFrom env spender owner dest amt = ok next) :
    ∃ st, StellarAsset.transferFrom env.ctx env.state spender owner dest amt = .ok st ∧
      next = { env with state := st } := by
  unfold HostBridge.tokenTransferFrom HostBridge.liftHost at h
  cases hTr : StellarAsset.transferFrom env.ctx env.state spender owner dest amt with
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

private theorem stellarTransferFrom_decomp {ctx : LedgerState.Context}
    {before after : LedgerState.State} {spender owner dest : StellarAsset.Address} {amt : Int}
    (h : StellarAsset.transferFrom ctx before spender owner dest amt = .ok after) :
    0 ≤ amt ∧ ∃ checked live allowStore spent received events,
      StellarAsset.authorize before spender (some ctx) = .ok checked ∧
      StellarAsset.extend ctx checked = .ok live ∧
      SacAllowance.spend ctx.storage ctx.time live.store owner.value spender.value amt = .ok allowStore ∧
      StellarAsset.spend ctx { live with store := allowStore } owner amt = .ok spent ∧
      StellarAsset.receive ctx spent dest amt = .ok received ∧
      StellarAsset.transferEvent ctx received owner dest none amt = .ok events ∧
      after = { received with events } := by
  unfold StellarAsset.transferFrom at h
  split at h
  · contradiction
  · rename_i hNeg
    obtain ⟨checked, hAuth, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨live, hExt, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨delegated, hDed, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨allowStore, hAllow, hDelEq⟩ := SacContractBalance.successfulBind hDed
    cases hDelEq
    change (do
      let spent ← StellarAsset.spend ctx { live with store := allowStore } owner amt
      let received ← StellarAsset.receive ctx spent dest amt
      let events ← StellarAsset.transferEvent ctx received owner dest none amt
      pure { received with events }) = .ok after at h
    obtain ⟨spent, hSpend, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨received, hRec, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨events, hEv, hDone⟩ := SacContractBalance.successfulBind h
    cases hDone
    exact ⟨Int.not_lt.mp hNeg, checked, live, allowStore, spent, received, events,
      hAuth, hExt, hAllow, hSpend, hRec, hEv, rfl⟩

private theorem sacAllowanceSpend_preserves_non_temp_slot {ctx : LedgerState.StorageContext}
    {time : SorobanLean.Host.Storage.LedgerTime} {store next : LedgerState.Store}
    {owner spender : RuntimeVal} {amt : Int}
    (hSp : SacAllowance.spend ctx time store owner spender amt = .ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNonTemp : slot.durability ≠ .temporary) :
    next slot = store slot := by
  unfold SacAllowance.spend at hSp
  obtain ⟨existing, hRead, hSp⟩ := SacContractBalance.successfulBind hSp
  by_cases hLt : SacAllowance.available time existing < amt
  · simp [hLt, Bind.bind, Except.bind, throw, throwThe, MonadExceptOf.throw] at hSp
  · by_cases hPos : 0 < amt
    · simp only [hLt, hPos, ↓reduceIte] at hSp
      cases existing with
      | none => simp [throw, throwThe, MonadExceptOf.throw] at hSp
      | some v =>
        by_cases hFits : SacContractBalance.Fits (SacAllowance.available time (some v) - amt)
        · simp only [hFits, ↓reduceIte] at hSp
          have hEff := SacAllowance.write_effect ctx time store next owner spender
            (SacAllowance.available time (some v) - amt) v.liveUntil (some v) hRead (by simp) hSp
          apply hEff.2.2.2
          intro hEq
          apply hNonTemp
          rw [hEq]; rfl
        · simp [hFits, throw, throwThe, MonadExceptOf.throw] at hSp
    · simp only [hLt, hPos, ↓reduceIte, Pure.pure, Except.pure, Except.ok.injEq] at hSp
      subst hSp; rfl

private theorem stellarExtend_store {ctx : LedgerState.Context}
    {before after : LedgerState.State}
    (h : StellarAsset.extend ctx before = .ok after) :
    after.store = before.store := by
  unfold StellarAsset.extend at h
  obtain ⟨_, _, hDone⟩ := SacContractBalance.successfulBind h
  cases hDone; rfl

private theorem moveBalances_contract_conserves_sum {ctx : LedgerState.Context}
    {start spent received : LedgerState.State} {fromId toId : Auth.ContractId} {amt : Int}
    {fromOpt toOpt : Option SacContractBalance.BalanceValue}
    (hNonneg : 0 ≤ amt)
    (hSpend : StellarAsset.spend ctx start (.contract fromId) amt = .ok spent)
    (hRec : StellarAsset.receive ctx spent (.contract toId) amt = .ok received)
    (hFrom : SacContractBalance.read ctx.storage start.store fromId = .ok fromOpt)
    (hTo : SacContractBalance.read ctx.storage start.store toId = .ok toOpt) :
    ∃ fromOpt' toOpt',
      SacContractBalance.read ctx.storage received.store fromId = .ok fromOpt' ∧
      SacContractBalance.read ctx.storage received.store toId = .ok toOpt' ∧
      (fromId ≠ toId →
        sacBalanceVal fromOpt' = sacBalanceVal fromOpt - amt ∧
        sacBalanceVal toOpt' = sacBalanceVal toOpt + amt) ∧
      (fromId = toId →
        sacBalanceVal fromOpt' = sacBalanceVal fromOpt ∧
        sacBalanceVal toOpt' = sacBalanceVal toOpt) ∧
      sacBalanceVal fromOpt' + sacBalanceVal toOpt' =
        sacBalanceVal fromOpt + sacBalanceVal toOpt := by
  obtain ⟨spentStore, hSpendSt, hSpEq⟩ := SacContractBalance.map_eq_ok hSpend
  obtain ⟨recStore, hRecSt, hRcEq⟩ := SacContractBalance.map_eq_ok hRec
  have hSpStore : spent.store = spentStore := by rw [← hSpEq]
  have hRecStore : received.store = recStore := by rw [← hRcEq]
  rw [hSpStore] at hRecSt
  have hSpendAnalysis :
      ∃ midFromOpt,
        SacContractBalance.read ctx.storage spentStore fromId = .ok midFromOpt ∧
        sacBalanceVal midFromOpt = sacBalanceVal fromOpt - amt := by
    have hSp := hSpendSt
    unfold SacContractBalance.spend SacContractBalance.spendWithoutAuthorization at hSp
    obtain ⟨_, _, hSp⟩ := SacContractBalance.successfulBind hSp
    rw [hFrom] at hSp
    simp only [Bind.bind, Except.bind] at hSp
    cases fromOpt with
    | none =>
      by_cases hPos : amt > 0
      · simp [hPos, throw, throwThe, MonadExceptOf.throw] at hSp
      · simp only [hPos, ↓reduceIte, Pure.pure, Except.pure, Except.ok.injEq] at hSp
        subst hSp
        have hZero : amt = 0 := by omega
        exact ⟨none, hFrom, by simp [sacBalanceVal, hZero]⟩
    | some v =>
      by_cases hLt : v.amount < amt
      · simp [hLt, throw, throwThe, MonadExceptOf.throw] at hSp
      · by_cases hFits : SacContractBalance.Fits (v.amount - amt)
        · simp only [hLt, hFits, ↓reduceIte] at hSp
          have hRead := (SacContractBalance.write_read_and_balance ctx.storage ctx.time
            start.store spentStore fromId { v with amount := v.amount - amt } hFits hSp).1
          exact ⟨some { v with amount := v.amount - amt }, hRead, by simp [sacBalanceVal]⟩
        · simp [hLt, hFits, throw, throwThe, MonadExceptOf.throw] at hSp
  obtain ⟨midFromOpt, hMidFrom, hMidFromVal⟩ := hSpendAnalysis
  have hRecAnalysis : ∀ midToOpt,
      SacContractBalance.read ctx.storage spentStore toId = .ok midToOpt →
      ∃ postToOpt,
        SacContractBalance.read ctx.storage recStore toId = .ok postToOpt ∧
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
        have hRead := (SacContractBalance.write_read_and_balance ctx.storage ctx.time
          spentStore recStore toId ⟨amt, true, flag⟩ hFits hRc).1
        exact ⟨some ⟨amt, true, flag⟩, hRead, by simp [sacBalanceVal]⟩
      · simp [hFits, throw, throwThe, MonadExceptOf.throw] at hRc
    | some w =>
      simp only [Pure.pure, Except.pure] at hRc
      by_cases hFits : SacContractBalance.Fits (w.amount + amt)
      · simp only [hFits, ↓reduceIte] at hRc
        have hRead := (SacContractBalance.write_read_and_balance ctx.storage ctx.time
          spentStore recStore toId { w with amount := w.amount + amt } hFits hRc).1
        exact ⟨some { w with amount := w.amount + amt }, hRead, by simp [sacBalanceVal]⟩
      · simp [hFits, throw, throwThe, MonadExceptOf.throw] at hRc
  by_cases hSame : fromId = toId
  · subst hSame
    have hEqOpt : toOpt = fromOpt := Except.ok.inj (hTo.symm.trans hFrom)
    rw [hEqOpt]
    obtain ⟨postOpt, hPost, hPostVal⟩ := hRecAnalysis midFromOpt hMidFrom
    have hPostEq : sacBalanceVal postOpt = sacBalanceVal fromOpt := by omega
    exact ⟨postOpt, postOpt, by simpa [hRecStore] using hPost, by simpa [hRecStore] using hPost,
      fun hNe => absurd rfl hNe, fun _ => ⟨hPostEq, hPostEq⟩, by omega⟩
  · have hSlotNe1 : ctx.storage.slot .persistent (SacContractBalance.key toId) ≠
        ctx.storage.slot .persistent (SacContractBalance.key fromId) := by
      intro hEq
      have hKey := congrArg SorobanLean.Host.Storage.Slot.key hEq
      exact hSame (SacContractBalance.key_injective hKey).symm
    have hSlotNe2 : ctx.storage.slot .persistent (SacContractBalance.key fromId) ≠
        ctx.storage.slot .persistent (SacContractBalance.key toId) := fun h => hSlotNe1 h.symm
    have hMidTo : SacContractBalance.read ctx.storage spentStore toId = .ok toOpt := by
      rw [sacRead_congr_slot (SacContractBalance.spend_preserves_other_slot _ _ _ _ _ _ _
        hSpendSt _ hSlotNe1)]
      exact hTo
    obtain ⟨postToOpt, hPostTo, hPostToVal⟩ := hRecAnalysis toOpt hMidTo
    have hPostFrom : SacContractBalance.read ctx.storage recStore fromId = .ok midFromOpt := by
      rw [sacRead_congr_slot (SacContractBalance.receive_preserves_other_slot _ _ _ _ _ _ _ _
        hRecSt _ hSlotNe2)]
      exact hMidFrom
    exact ⟨midFromOpt, postToOpt,
      by simpa [hRecStore] using hPostFrom,
      by simpa [hRecStore] using hPostTo,
      fun _ => ⟨hMidFromVal, hPostToVal⟩,
      fun hEq => absurd hEq hSame,
      by omega⟩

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
  have hMoved := moveBalances_contract_conserves_sum hNonneg hSpend hRec hFromLive hToLive
  exact ⟨hNonneg, hMoved⟩

/-- Core SAC contract-to-contract balance conservation for `HostBridge.tokenTransferFrom`
(used by `flashLoanHostFlow`'s pull-based `collect_repayment`). -/
theorem tokenTransferFrom_contract_conserves_sum {env next : EnvState}
    {spender : StellarAsset.Address} {ownerId destId : Auth.ContractId} {amt : Int}
    {ownerOpt destOpt : Option SacContractBalance.BalanceValue}
    (hT : HostBridge.tokenTransferFrom env spender (.contract ownerId) (.contract destId) amt = ok next)
    (hOwner : SacContractBalance.read env.ctx.storage env.state.store ownerId = .ok ownerOpt)
    (hDest : SacContractBalance.read env.ctx.storage env.state.store destId = .ok destOpt) :
    0 ≤ amt ∧
    ∃ ownerOpt' destOpt',
      SacContractBalance.read next.ctx.storage next.state.store ownerId = .ok ownerOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store destId = .ok destOpt' ∧
      (ownerId ≠ destId →
        sacBalanceVal ownerOpt' = sacBalanceVal ownerOpt - amt ∧
        sacBalanceVal destOpt' = sacBalanceVal destOpt + amt) ∧
      (ownerId = destId →
        sacBalanceVal ownerOpt' = sacBalanceVal ownerOpt ∧
        sacBalanceVal destOpt' = sacBalanceVal destOpt) ∧
      sacBalanceVal ownerOpt' + sacBalanceVal destOpt' =
        sacBalanceVal ownerOpt + sacBalanceVal destOpt := by
  obtain ⟨st, hTr, rfl⟩ := tokenTransferFrom_ok_elim hT
  obtain ⟨hNonneg, checked, live, allowStore, spent, received, events,
    hAuth, hExt, hAllow, hSpend, hRec, _, rfl⟩ := stellarTransferFrom_decomp hTr
  have hNonNonce := (LedgerState.authorizeAddressOpt_default_preserves hAuth).2
  have hDelSlot : ∀ addr,
      allowStore (env.ctx.storage.slot .persistent (SacContractBalance.key addr)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key addr)) := by
    intro addr
    rw [sacAllowanceSpend_preserves_non_temp_slot hAllow _ (by simp [SorobanLean.Host.Storage.Context.slot]),
      stellarExtend_store hExt]
    exact hNonNonce _ fun key hEq => by
      have hDur := congrArg SorobanLean.Host.Storage.Slot.durability hEq
      simp [SorobanLean.Host.Storage.Context.slot, LedgerState.nonceSlot_durability] at hDur
  have hOwnerDel : SacContractBalance.read env.ctx.storage allowStore ownerId = .ok ownerOpt := by
    rw [sacRead_congr_slot (hDelSlot ownerId)]; exact hOwner
  have hDestDel : SacContractBalance.read env.ctx.storage allowStore destId = .ok destOpt := by
    rw [sacRead_congr_slot (hDelSlot destId)]; exact hDest
  have hMoved := moveBalances_contract_conserves_sum hNonneg hSpend hRec hOwnerDel hDestDel
  exact ⟨hNonneg, hMoved⟩

/-- `HostBridge.tokenTransferFrom` between contract addresses preserves every non-temporary
storage slot outside `SacContractBalance.key` (allowance deduction touches only `.temporary`). -/
theorem tokenTransferFrom_contract_preserves_persistent_other_slots {env next : EnvState}
    {spender : StellarAsset.Address} {ownerId destId : Auth.ContractId} {amt : Int}
    (hT : HostBridge.tokenTransferFrom env spender (.contract ownerId) (.contract destId) amt = ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNonTemp : slot.durability ≠ .temporary)
    (hOutside : ∀ addr, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key addr)) :
    next.state.store slot = env.state.store slot := by
  obtain ⟨st, hTr, rfl⟩ := tokenTransferFrom_ok_elim hT
  obtain ⟨_, checked, live, allowStore, spent, received, events,
    hAuth, hExt, hAllow, hSpend, hRec, _, rfl⟩ := stellarTransferFrom_decomp hTr
  obtain ⟨_, hRc, hRcEq⟩ := SacContractBalance.map_eq_ok hRec
  obtain ⟨_, hSp, hSpEq⟩ := SacContractBalance.map_eq_ok hSpend
  have hRecSlot : received.store slot = spent.store slot := by
    rw [← hRcEq]
    exact SacContractBalance.receive_preserves_other_slot _ _ _ _ _ _ _ _ hRc slot (hOutside destId)
  have hSpSlot : spent.store slot = allowStore slot := by
    rw [← hSpEq]
    exact SacContractBalance.spend_preserves_other_slot _ _ _ _ _ _ _ hSp slot (hOutside ownerId)
  have hAllowSlot := sacAllowanceSpend_preserves_non_temp_slot hAllow slot hNonTemp
  have hExtSlot := congrFun (stellarExtend_store hExt) slot
  have hAuthSlot := (LedgerState.authorizeAddressOpt_default_preserves hAuth).2 slot fun key hEq =>
    hNonTemp (hEq ▸ LedgerState.nonceSlot_durability key)
  change received.store slot = env.state.store slot
  rw [hRecSlot, hSpSlot, hAllowSlot, hExtSlot, hAuthSlot]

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

/-! ## 4. Real `flashLoanHostFlow` over Aeneas `ops.synced_market`, `ops.flash.terms` & `ops.flash.finalize` -/

/-- Host-level `require_wasm_receiver` check (`common/src/validation.rs:75-81`,
`contracts/pool/src/ops/flash.rs:49`): rejects self-receiver (`receiverId = poolId`) and
queries `SorobanLean.Host.AddressExecutable.lookup` against `env.ctx.ttlContext` and
`env.state.contractTtl`, requiring `receiverId` to resolve to a deployed `.wasm` contract. -/
def requireWasmReceiver (env : EnvState) (poolId receiverId : Auth.ContractId) : Result Unit := do
  massert (receiverId ≠ poolId)
  match AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
      (.contract receiverId) with
  | .ok (some (.wasm _)) => ok ()
  | _ => fail .assertionFailure

private theorem requireWasmReceiver_ok {env : EnvState} {poolId receiverId : Auth.ContractId}
    (hNe : receiverId ≠ poolId)
    (hWasm : ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm h))) :
    requireWasmReceiver env poolId receiverId = ok () := by
  obtain ⟨h, hLk⟩ := hWasm
  simp [requireWasmReceiver, massert, hNe, hLk]

private theorem requireWasmReceiver_fail {env : EnvState} {poolId receiverId : Auth.ContractId}
    (hBad : receiverId = poolId ∨
      ¬ ∃ h : ContractTtl.Hash,
        AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
          (.contract receiverId) = .ok (some (.wasm h))) :
    requireWasmReceiver env poolId receiverId = .fail .assertionFailure := by
  unfold requireWasmReceiver
  rcases hBad with rfl | hNotWasm
  · simp [massert]
  · by_cases hEq : receiverId = poolId
    · subst hEq; simp [massert]
    · simp only [massert, ne_eq, hEq, not_false_eq_true, ↓reduceIte, bind_ok]
      cases hLk : AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext
          env.state.contractTtl (.contract receiverId) with
      | error _ => rfl
      | ok opt =>
        cases opt with
        | none => rfl
        | some ex =>
          cases ex with
          | wasm h => exact absurd ⟨h, hLk⟩ hNotWasm
          | stellarAsset => rfl
          | account => rfl

private theorem requireWasmReceiver_cases (env : EnvState) (poolId receiverId : Auth.ContractId) :
    requireWasmReceiver env poolId receiverId = ok () ∨
    requireWasmReceiver env poolId receiverId = .fail .assertionFailure := by
  by_cases h : receiverId ≠ poolId ∧
      ∃ hHash : ContractTtl.Hash,
        AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
          (.contract receiverId) = .ok (some (.wasm hHash))
  · exact .inl (requireWasmReceiver_ok h.1 h.2)
  · refine .inr (requireWasmReceiver_fail ?_)
    by_cases hEq : receiverId = poolId
    · exact .inl hEq
    · exact .inr fun hWasm => h ⟨hEq, hWasm⟩

private theorem requireWasmReceiver_of_ok {env : EnvState} {poolId receiverId : Auth.ContractId}
    {u : Unit} (hOk : requireWasmReceiver env poolId receiverId = ok u) :
    receiverId ≠ poolId ∧
      ∃ hHash : ContractTtl.Hash,
        AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
          (.contract receiverId) = .ok (some (.wasm hHash)) := by
  unfold requireWasmReceiver at hOk
  obtain ⟨_, hNeOk, hOk⟩ := PoolAeneas.Proofs.bind_eq_ok hOk
  have hNe : receiverId ≠ poolId := PoolAeneas.Proofs.massert_ok hNeOk
  cases hLk : AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext
      env.state.contractTtl (.contract receiverId) with
  | error _ => simp [hLk] at hOk
  | ok opt =>
    cases opt with
    | none => simp [hLk] at hOk
    | some ex =>
      cases ex with
      | wasm hHash => exact ⟨hNe, hHash, rfl⟩
      | stellarAsset => simp [hLk] at hOk
      | account => simp [hLk] at hOk

private theorem require_positive_amount_ok {a : Std.I128} (hPos : 0 < a.val) :
    validation.require_positive_amount () a = ok () := by
  unfold validation.require_positive_amount
  have hGt : a > 0#i128 := by simp [IScalar.lt_equiv]; omega
  simp [massert, hGt]

private theorem require_positive_amount_fail {a : Std.I128} (hNonPos : a.val ≤ 0) :
    validation.require_positive_amount () a = .fail .assertionFailure := by
  unfold validation.require_positive_amount
  have hNotGt : ¬ (a > 0#i128) := by simp [IScalar.lt_equiv]; omega
  simp [massert, hNotGt]

private theorem require_reserves_ok {c : market_cache.Cache} {a : Std.I128}
    (hGe : a.val ≤ c.cash.val) :
    market_cache.cash.Cache.require_reserves c a = ok () := by
  unfold market_cache.cash.Cache.require_reserves
  have hCmp : c.cash >= a := by simp [IScalar.le_equiv]; omega
  simp [massert, hCmp]

private theorem require_reserves_fail {c : market_cache.Cache} {a : Std.I128}
    (hLt : c.cash.val < a.val) :
    market_cache.cash.Cache.require_reserves c a = .fail .assertionFailure := by
  unfold market_cache.cash.Cache.require_reserves
  have hNotGe : ¬ (c.cash >= a) := by simp [IScalar.le_equiv]; omega
  simp [massert, hNotGe]

/-- Request payload for `flashLoanHostFlow` matching `LiquidityPool::flash_loan`
(`contracts/pool/src/lib.rs:203-212`, `contracts/pool/src/ops/flash.rs:40-71`).
Market parameters (`is_flashloanable`, `flashloan_fee`) and cash reserves are loaded from
the synced market via `ops.synced_market () req.hubAsset` rather than caller-supplied. -/
structure FlashLoanRequest where
  hubAsset : types.pool.HubAssetKey
  amount : Std.I128
  callbackArgs : List RuntimeVal := []

/-- Outcome returned by `flashLoanHostFlow`: Aeneas-computed `FlashTerms`,
post-fee-booking `market_cache.Cache`, and committed `MarketStateSnapshot`. -/
structure FlashLoanHostOutcome where
  terms : ops.flash.FlashTerms
  cache : market_cache.Cache
  snapshot : types.pool.MarketStateSnapshot

/-- Full Soroban host flash-loan flow (`contracts/pool/src/ops/flash.rs:40-87, 169-192`)
composed directly over Aeneas-extracted `validation.require_positive_amount`,
`ops.synced_market`, `market_cache.cash.Cache.require_reserves`, `ops.flash.terms`,
and `ops.flash.finalize`:
1. `#[only_owner]` authentication of `poolOwner` (`contracts/pool/src/lib.rs:202`).
2. `requireWasmReceiver`: reject self-receiver (`receiverId = poolId`) and require
   `receiverId` to resolve to a deployed `.wasm` contract via `AddressExecutable.lookup`
   (`contracts/pool/src/ops/flash.rs:49`, `common/src/validation.rs:75-81`).
3. `prepare` checks (`contracts/pool/src/ops/flash.rs:76-87`):
   - `validation.require_positive_amount () req.amount` (`0 < req.amount`),
   - `let c ← ops.synced_market () req.hubAsset` (tied to `env.state.store` via `HostMarketSynced`),
   - `massert c.params.is_flashloanable`,
   - `market_cache.cash.Cache.require_reserves c req.amount` (`req.amount ≤ c.cash`).
4. Read pool pre-balance `preBal` via `HostBridge.tokenBalance` and compute
   `terms ← ops.flash.terms () req.amount c.params.flashloan_fee preBalI128` using the
   synced market's `c.params.flashloan_fee`.
5. Payout principal `req.amount` (`poolAddr → receiverAddr`) via `HostBridge.sacTransfer`;
   verify `poolBal == terms.balance_after_payout` (`flash.rs:60-61`).
6. Invoke receiver callback `execute_flash_loan` via `HostBridge.invokeContract`
   under `.prohibited` reentrancy mode (`flash.rs:62-64`).
7. **Post-callback balance check** (`flash.rs:66`): re-read `poolBal` and require
   `poolBal == terms.balance_after_payout` (rejecting direct push during callback).
8. **`collect_repayment`** (`flash.rs:175-182`): verify `HostBridge.tokenAllowance`
   `≥ terms.total_repayment`, pull `terms.total_repayment` via `HostBridge.tokenTransferFrom`
   (`spender = poolAddr`, `owner = receiverAddr`, `dest = poolAddr`), and verify
   `poolBal == terms.balance_after_repayment`.
9. Book fee & enforce entry ceiling via Aeneas `ops.flash.finalize () c terms.fee`,
   commit updated `MarketStateSnapshot` under `.persistent` `PoolKey::State(req.hubAsset)`
   (`marketCodec`), and emit `"flash_loan"` event with `terms.fee`. -/
def flashLoanHostFlow
    (poolOwner : StellarAsset.Address)
    (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env : EnvState)
    (req : FlashLoanRequest) :
    Result (FlashLoanHostOutcome × EnvState) := do
  let poolAddr : StellarAsset.Address := .contract poolId
  let receiverAddr : StellarAsset.Address := .contract receiverId
  let e0 ← HostBridge.requireAuth env poolOwner
  requireWasmReceiver e0 poolId receiverId
  validation.require_positive_amount () req.amount
  let c ← ops.synced_market () req.hubAsset
  massert c.params.is_flashloanable
  market_cache.cash.Cache.require_reserves c req.amount
  let (preBal, e1) ← HostBridge.tokenBalance e0 poolAddr
  let preBalI128 ← Result.ofOption (IScalar.tryMkOpt .I128 preBal) .integerOverflow
  let terms ← ops.flash.terms () req.amount c.params.flashloan_fee preBalI128
  let e2 ← HostBridge.sacTransfer e1 poolAddr receiverAddr req.amount.val
  let (postPayoutBal, e3) ← HostBridge.tokenBalance e2 poolAddr
  massert (postPayoutBal = terms.balance_after_payout.val)
  let (_, e4) ← HostBridge.invokeContract e3 receiverId "execute_flash_loan"
    req.callbackArgs callbackBody
  let (postCbBal, e5) ← HostBridge.tokenBalance e4 poolAddr
  massert (postCbBal = terms.balance_after_payout.val)
  let (allow, e6) ← HostBridge.tokenAllowance e5 receiverAddr poolAddr
  massert (allow ≥ terms.total_repayment.val)
  let e7 ← HostBridge.tokenTransferFrom e6 poolAddr receiverAddr poolAddr terms.total_repayment.val
  let (postRepayBal, e8) ← HostBridge.tokenBalance e7 poolAddr
  massert (postRepayBal = terms.balance_after_repayment.val)
  let postCache ← ops.flash.finalize () c terms.fee
  let snap ← market_cache.report.Cache.snapshot postCache
  let e9 ← HostBridge.storageSet e8 .persistent marketCodec req.hubAsset snap
  let e10 ← HostBridge.emitEvent e9 [.symbol "flash_loan".toUTF8] (.int128 .signed terms.fee.bv)
  ok ({ terms, cache := postCache, snapshot := snap }, e10)

/-- `#[only_owner]` rollback on `flashLoanHostFlow`: an unauthorized caller fails
and `HostBridge.runAtomic` restores `env`. -/
theorem flashLoanHostFlow_unauthorized_rollback
    (poolOwner : SourceAccountAuth.Account) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env : EnvState) (req : FlashLoanRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic
      (flashLoanHostFlow (.account poolOwner) poolId receiverId callbackBody) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [flashLoanHostFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

/-- **Non-WASM or self-receiver rejection & rollback (`contracts/pool/src/ops/flash.rs:49`,
`common/src/validation.rs:75-81`):** If `receiverId = poolId` or `AddressExecutable.lookup`
does not resolve `receiverId` to a `.wasm` executable (e.g., missing contract, `.stellarAsset`,
or access error), `flashLoanHostFlow` fails before any transfer and `HostBridge.runAtomic`
restores `env`. -/
theorem flashLoanHostFlow_non_wasm_or_self_receiver_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 : EnvState) (req : FlashLoanRequest)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hBadRecv : receiverId = poolId ∨
      ¬ ∃ h : ContractTtl.Hash,
        AddressExecutable.lookup (fun _ => .ok false) e0.ctx.ttlContext e0.state.contractTtl
          (.contract receiverId) = .ok (some (.wasm h))) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [flashLoanHostFlow, hAuth, requireWasmReceiver_fail hBadRecv]

/-- **Non-positive amount rejection & rollback (`contracts/pool/src/ops/flash.rs:77`):**
If `req.amount ≤ 0`, `validation.require_positive_amount` rejects the request before any
token movement and `HostBridge.runAtomic` restores `env`. -/
theorem flashLoanHostFlow_nonpositive_amount_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 : EnvState) (req : FlashLoanRequest)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hNonPos : req.amount.val ≤ 0) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  rcases requireWasmReceiver_cases e0 poolId receiverId with hOk | hFail
  · simp [flashLoanHostFlow, hAuth, hOk, require_positive_amount_fail hNonPos]
  · simp [flashLoanHostFlow, hAuth, hFail]

/-- **Flash-loan disabled market rejection & rollback (`contracts/pool/src/ops/flash.rs:80-84`):**
If the synced market `c` has `c.params.is_flashloanable = false`, `flashLoanHostFlow` fails
before any transfer and `HostBridge.runAtomic` restores `env`. -/
theorem flashLoanHostFlow_not_flashloanable_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hHost : HostMarketSynced env req.hubAsset c)
    (hDisabled : c.params.is_flashloanable = false) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  rcases requireWasmReceiver_cases e0 poolId receiverId with hWasm | hWasmFail
  · by_cases hPos : 0 < req.amount.val
    · simp [flashLoanHostFlow, hAuth, hWasm, require_positive_amount_ok hPos,
        hHost.synced, hDisabled, massert]
    · simp [flashLoanHostFlow, hAuth, hWasm, require_positive_amount_fail (a := req.amount) (by omega)]
  · simp [flashLoanHostFlow, hAuth, hWasmFail]

/-- **Insufficient market reserves rejection & rollback (`contracts/pool/src/ops/flash.rs:85`):**
If the synced market `c` has `c.cash < req.amount`, `market_cache.cash.Cache.require_reserves`
rejects the request before any transfer and `HostBridge.runAtomic` restores `env`. -/
theorem flashLoanHostFlow_insufficient_reserves_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hHost : HostMarketSynced env req.hubAsset c)
    (hLowCash : c.cash.val < req.amount.val) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  rcases requireWasmReceiver_cases e0 poolId receiverId with hWasm | hWasmFail
  · by_cases hPos : 0 < req.amount.val
    · cases hEn : c.params.is_flashloanable with
      | false =>
        simp [flashLoanHostFlow, hAuth, hWasm, require_positive_amount_ok hPos,
          hHost.synced, hEn, massert]
      | true =>
        simp [flashLoanHostFlow, hAuth, hWasm, require_positive_amount_ok hPos,
          hHost.synced, hEn, massert, require_reserves_fail hLowCash]
    · simp [flashLoanHostFlow, hAuth, hWasm, require_positive_amount_fail (a := req.amount) (by omega)]
  · simp [flashLoanHostFlow, hAuth, hWasmFail]

private theorem tokenBalance_reads_contract_val {env next : EnvState}
    {id : Auth.ContractId} {bal : Int} {opt : Option SacContractBalance.BalanceValue}
    (hBal : HostBridge.tokenBalance env (.contract id) = ok (bal, next))
    (hRead : SacContractBalance.read env.ctx.storage env.state.store id = .ok opt) :
    bal = sacBalanceVal opt ∧
    ∀ owner opt',
      SacContractBalance.read env.ctx.storage env.state.store owner = .ok opt' →
      SacContractBalance.read next.ctx.storage next.state.store owner = .ok opt' := by
  unfold HostBridge.tokenBalance HostBridge.liftHost at hBal
  cases hb : StellarAsset.balance env.ctx env.state (.contract id) with
  | error => simp [hb, Except.map, Result.fail_eq_vis] at hBal
  | ok p =>
    rcases p with ⟨pVal, pSt⟩
    simp only [hb, Except.map, ok.injEq, Prod.mk.injEq] at hBal
    rcases hBal with ⟨rfl, rfl⟩
    obtain ⟨live, hExt, hRaw, _⟩ := StellarAsset.balance_extends_ttl hb
    have hLiveStore := stellarExtend_store hExt
    obtain ⟨⟨val, st1⟩, hCb, hEq⟩ := SacContractBalance.map_eq_ok hRaw
    obtain ⟨hValEq, hStEq'⟩ := Prod.mk.inj hEq
    subst hValEq
    have hStEq : pSt.store = st1 := by rw [← hStEq']
    have hValPres : ∀ owner,
        SorobanLean.Host.Storage.valueAt st1
            (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
          SorobanLean.Host.Storage.valueAt env.state.store
            (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) := by
      unfold SacContractBalance.balance at hCb
      obtain ⟨rawOpt, hRawRead, hCb⟩ := SacContractBalance.successfulBind hCb
      cases rawOpt with
      | none =>
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at hCb
        obtain ⟨_, hSt1⟩ := hCb
        subst hSt1
        intro owner; rw [hLiveStore]
      | some raw =>
        obtain ⟨extStore, hExtBal, hCb⟩ := SacContractBalance.successfulBind hCb
        obtain ⟨v, _, hDone⟩ := SacContractBalance.successfulBind hCb
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at hDone
        obtain ⟨_, hSt1⟩ := hDone
        subst hSt1
        intro owner
        by_cases hOwn : owner = id
        · subst hOwn
          rw [(SacContractBalance.extend_effect env.ctx.storage env.ctx.time live.store extStore
            owner hExtBal).1, hLiveStore]
        · have hSlotNe : env.ctx.storage.slot .persistent (SacContractBalance.key owner) ≠
              env.ctx.storage.slot .persistent (SacContractBalance.key id) := fun hS =>
            hOwn (SacContractBalance.key_injective (congrArg SorobanLean.Host.Storage.Slot.key hS))
          have hEqOther := SorobanLean.Host.Storage.extend_contract_data_ttl_other_slot
            _ _ _ _ _ _ _ _ (SacContractBalance.mapError_eq_ok hExtBal) _ hSlotNe
          simp only [SorobanLean.Host.Storage.valueAt, hEqOther, hLiveStore]
    have hBalEq : val = sacBalanceVal opt := by
      unfold SacContractBalance.balance at hCb
      obtain ⟨rawOpt, hRawRead, hCb⟩ := SacContractBalance.successfulBind hCb
      rw [hLiveStore] at hRawRead
      unfold SacContractBalance.read at hRead
      rw [hRawRead] at hRead
      simp only [Bind.bind, Except.bind] at hRead
      cases rawOpt with
      | none =>
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at hCb
        obtain ⟨hV0, _⟩ := hCb
        simp only [Option.mapM, Pure.pure, Except.pure, Except.ok.injEq] at hRead
        subst hRead; exact hV0.symm
      | some raw =>
        obtain ⟨_, _, hCb⟩ := SacContractBalance.successfulBind hCb
        obtain ⟨v, hDec, hDone⟩ := SacContractBalance.successfulBind hCb
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at hDone
        obtain ⟨hVv, _⟩ := hDone
        simp only [Option.mapM, Functor.map, Except.map, hDec, Except.ok.injEq] at hRead
        subst hRead; exact hVv.symm
    refine ⟨hBalEq, fun owner opt' hReadOwn => ?_⟩
    simp only [SacContractBalance.read, SacContractBalance.readRaw,
      SacContractBalance.readLedgerSlot, hStEq, hValPres owner]
    exact hReadOwn

private theorem tokenBalance_preserves_activeFrames {env next : EnvState}
    {account : StellarAsset.Address} {bal : Int}
    (hBal : HostBridge.tokenBalance env account = ok (bal, next)) :
    next.state.activeFrames = env.state.activeFrames := by
  unfold HostBridge.tokenBalance HostBridge.liftHost at hBal
  cases hb : StellarAsset.balance env.ctx env.state account with
  | error => simp [hb, Except.map, Result.fail_eq_vis] at hBal
  | ok p =>
    rcases p with ⟨pVal, pSt⟩
    simp only [hb, Except.map, ok.injEq, Prod.mk.injEq] at hBal
    rcases hBal with ⟨_, rfl⟩
    obtain ⟨live, hExt, hRaw, _⟩ := StellarAsset.balance_extends_ttl hb
    have hExtFr : live.auth = env.state.auth ∧
        live.signedAuthorization = env.state.signedAuthorization := by
      unfold StellarAsset.extend at hExt
      obtain ⟨_, _, hDone⟩ := SacContractBalance.successfulBind hExt
      cases hDone; exact ⟨rfl, rfl⟩
    have hRawFr : pSt.auth = live.auth ∧
        pSt.signedAuthorization = live.signedAuthorization := by
      cases account with
      | account _ =>
        unfold StellarAsset.rawBalance at hRaw
        obtain ⟨_, _, hRaw⟩ := SacContractBalance.successfulBind hRaw
        obtain ⟨_, _, hEq⟩ := SacContractBalance.map_eq_ok hRaw
        have h2 := (Prod.mk.inj hEq).2
        rw [← h2]; exact ⟨rfl, rfl⟩
      | contract _ =>
        unfold StellarAsset.rawBalance at hRaw
        obtain ⟨⟨_, _⟩, _, hEq⟩ := SacContractBalance.map_eq_ok hRaw
        have h2 := (Prod.mk.inj hEq).2
        rw [← h2]; exact ⟨rfl, rfl⟩
    change pSt.activeFrames = env.state.activeFrames
    simp only [LedgerState.State.activeFrames, hRawFr.1, hRawFr.2, hExtFr.1, hExtFr.2]

/-- **Flash-loan callback A → B → A reentrancy rollback (`flashLoanHostFlow`):**
When `poolId` is the top active contract frame (`env.state.activeFrames = framePool :: rest`,
`framePool.contract = poolId`) and `receiverId ≠ poolId`, a receiver callback `execute_flash_loan`
that attempts a `.prohibited` reentrant call back into `poolId` fails under
`LedgerState.reentry_A_B_A_prohibited_rollback`, and `HostBridge.runAtomic` rolls back
the entire flash loan (including the principal payout) to `env`. -/
theorem flashLoanHostFlow_reentry_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (framePool : Auth.Invocation RuntimeVal) (rest : List (Auth.Invocation RuntimeVal))
    (reenterFn : String) (reenterArgs : List RuntimeVal)
    (mutateCb : LedgerState.State → LedgerState.State)
    (env e0 e1 e2 e3 : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (preBal postPayoutBal : Int) (preBalI128 : Std.I128) (terms : ops.flash.FlashTerms)
    (noSigned : env.state.signedAuthorization = none)
    (activePool : env.state.activeFrames = framePool :: rest)
    (isCallPool : framePool.isContractCall = true)
    (idPool : framePool.contract = poolId)
    (distinct : receiverId ≠ poolId)
    (noRecv : LedgerState.reentryDistance (framePool :: rest) receiverId = none)
    (preservesFrames : ∀ s, (mutateCb s).activeFrames = s.activeFrames)
    (eventsCb : ∀ s, ∃ childEvs, (mutateCb s).events = ⟨s.events.toList ++ childEvs⟩)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hRecvWasm : ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) e0.ctx.ttlContext e0.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm h)))
    (hAmtPos : 0 < req.amount.val)
    (hHost : HostMarketSynced env req.hubAsset c)
    (hFlash : c.params.is_flashloanable = true)
    (hReserves : req.amount.val ≤ c.cash.val)
    (hPre : HostBridge.tokenBalance e0 (.contract poolId) = ok (preBal, e1))
    (hI128 : IScalar.tryMkOpt .I128 preBal = some preBalI128)
    (hTerms : ops.flash.terms () req.amount c.params.flashloan_fee preBalI128 = ok terms)
    (hPay : HostBridge.sacTransfer e1 (.contract poolId) (.contract receiverId) req.amount.val = ok e2)
    (hBal : HostBridge.tokenBalance e2 (.contract poolId) = ok (postPayoutBal, e3))
    (hBalOk : postPayoutBal = terms.balance_after_payout.val) :
    let reentrantCallback : ExceptT HostError (StateM LedgerState.State) RuntimeVal := fun st =>
      LedgerState.call .prohibited poolId reenterFn reenterArgs (pure .void) (mutateCb st)
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId reentrantCallback) env req =
      (.fail .panic, env) := by
  intro reentrantCallback
  apply HostBridge.runAtomic_fail_rolls_back
  have hE0Auth : e0.state.signedAuthorization = none ∧
      e0.state.auth.frames = env.state.auth.frames := by
    unfold HostBridge.requireAuth HostBridge.liftHost at hAuth
    cases hA : LedgerState.authorizeAddress env.ctx env.state poolOwner.toStrKey .current with
    | error => simp [hA, Except.map, Result.fail_eq_vis] at hAuth
    | ok st =>
      simp only [hA, Except.map, ok.injEq] at hAuth
      subst e0
      unfold LedgerState.authorizeAddress at hA
      simp only [noSigned] at hA
      cases hS : poolOwner.toStrKey with
      | account id =>
        simp only [hS, Except.mapError, Except.map] at hA
        cases hAuth' : SourceAccountAuth.authorize env.state.auth id .current with
        | error => simp [hAuth'] at hA
        | ok a' =>
          simp only [hAuth', Except.ok.injEq] at hA
          subst st
          obtain ⟨_, _, _, _, _, _, _, hEq, _, _⟩ := SourceAccountAuth.authorize_consumes_first hAuth'
          rw [hEq]; exact ⟨rfl, rfl⟩
      | contract id =>
        simp only [hS, Except.mapError, Except.map] at hA
        cases hAuth' : SourceAccountAuth.authorizeContract env.state.auth id .current with
        | error => simp [hAuth'] at hA
        | ok a' =>
          simp only [hAuth', Except.ok.injEq] at hA
          subst st
          unfold SourceAccountAuth.authorizeContract at hAuth'
          cases hFr : env.state.auth.frames with
          | nil => simp [hFr] at hAuth'
          | cons f fs =>
            simp only [hFr] at hAuth'
            cases hTry : InvokerAuth.tryAuthorize (f :: fs) env.state.auth.invokerTrackers id .current with
            | none => simp [hTry] at hAuth'
            | some tr =>
              simp only [hTry, Except.ok.injEq] at hAuth'
              subst a'; exact ⟨rfl, rfl⟩
  have hE1Signed : e1.state.signedAuthorization = none := by
    unfold HostBridge.tokenBalance HostBridge.liftHost at hPre
    cases hb : StellarAsset.balance e0.ctx e0.state (.contract poolId) with
    | error => simp [hb, Except.map, Result.fail_eq_vis] at hPre
    | ok p =>
      rcases p with ⟨_, pSt⟩
      simp only [hb, Except.map, ok.injEq, Prod.mk.injEq] at hPre
      rcases hPre with ⟨_, rfl⟩
      obtain ⟨live, hExt, hRaw, _⟩ := StellarAsset.balance_extends_ttl hb
      have h1 : live.signedAuthorization = e0.state.signedAuthorization := by
        unfold StellarAsset.extend at hExt
        obtain ⟨_, _, hDone⟩ := SacContractBalance.successfulBind hExt
        cases hDone; rfl
      have h2 : pSt.signedAuthorization = live.signedAuthorization := by
        unfold StellarAsset.rawBalance at hRaw
        obtain ⟨⟨_, _⟩, _, hEq⟩ := SacContractBalance.map_eq_ok hRaw
        have hS := (Prod.mk.inj hEq).2
        rw [← hS]
      change pSt.signedAuthorization = none
      rw [h2, h1, hE0Auth.1]
  have hFr0 : e0.state.activeFrames = env.state.activeFrames := by
    simp [LedgerState.State.activeFrames, noSigned, hE0Auth.1, hE0Auth.2]
  have hFr1 : e1.state.activeFrames = env.state.activeFrames :=
    (tokenBalance_preserves_activeFrames hPre).trans hFr0
  have hE2Auth := sacTransfer_contract_preserves_source_auth hE1Signed hPay
  have hFr2 : e2.state.activeFrames = env.state.activeFrames := by
    have hE1Fr : e1.state.activeFrames = e1.state.auth.frames := by
      simp [LedgerState.State.activeFrames, hE1Signed]
    have hE2Fr : e2.state.activeFrames = e2.state.auth.frames := by
      simp [LedgerState.State.activeFrames, hE2Auth.1]
    rw [hE2Fr, hE2Auth.2.1, ← hE1Fr, hFr1]
  have hFr3 : e3.state.activeFrames = framePool :: rest :=
    ((tokenBalance_preserves_activeFrames hBal).trans hFr2).trans activePool
  have hReentry := LedgerState.reentry_A_B_A_prohibited_rollback e3.state poolId receiverId
    framePool rest reenterFn "execute_flash_loan" reenterArgs req.callbackArgs mutateCb
    hFr3 isCallPool (by simp [Auth.creationFrameMarker]) idPool distinct noRecv
    preservesFrames eventsCb
  have hInvokeFail :
      HostBridge.invokeContract e3 receiverId "execute_flash_loan" req.callbackArgs
        reentrantCallback = .fail .panic := by
    unfold HostBridge.invokeContract
    rcases hCall : LedgerState.call .prohibited receiverId "execute_flash_loan"
        req.callbackArgs reentrantCallback e3.state with ⟨res, nextSt⟩
    dsimp only at hReentry
    rw [hCall] at hReentry
    have hErr : res = .error (.hostError 2 6) := hReentry.1
    subst hErr
    rfl
  simp [flashLoanHostFlow, hAuth, requireWasmReceiver_ok distinct hRecvWasm,
    require_positive_amount_ok hAmtPos, hHost.synced, hFlash, require_reserves_ok hReserves,
    hPre, hI128, Result.ofOption, hTerms, hPay, hBal, massert, hBalOk, hInvokeFail]

/-- **Direct flash-loan receiver reentry rollback (`flashLoanHostFlow`):**
When a distinct deployed WASM receiver `receiverId ≠ poolId` is already active on
`env.state.activeFrames`, `HostBridge.invokeContract` rejects reentry directly under
`.prohibited` mode and `HostBridge.runAtomic` rolls back the entire flash loan to `env`.
(Self-receiver `receiverId = poolId` is rejected even earlier before payout by
`flashLoanHostFlow_non_wasm_or_self_receiver_rolls_back`.) -/
theorem flashLoanHostFlow_direct_reentry_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 e1 e2 e3 : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (preBal postPayoutBal : Int) (preBalI128 : Std.I128) (terms : ops.flash.FlashTerms)
    (noSigned : env.state.signedAuthorization = none)
    (distinct : receiverId ≠ poolId)
    (hRecvActive : (LedgerState.reentryDistance env.state.activeFrames receiverId).isSome)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hRecvWasm : ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) e0.ctx.ttlContext e0.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm h)))
    (hAmtPos : 0 < req.amount.val)
    (hHost : HostMarketSynced env req.hubAsset c)
    (hFlash : c.params.is_flashloanable = true)
    (hReserves : req.amount.val ≤ c.cash.val)
    (hPre : HostBridge.tokenBalance e0 (.contract poolId) = ok (preBal, e1))
    (hI128 : IScalar.tryMkOpt .I128 preBal = some preBalI128)
    (hTerms : ops.flash.terms () req.amount c.params.flashloan_fee preBalI128 = ok terms)
    (hPay : HostBridge.sacTransfer e1 (.contract poolId) (.contract receiverId) req.amount.val = ok e2)
    (hBal : HostBridge.tokenBalance e2 (.contract poolId) = ok (postPayoutBal, e3))
    (hBalOk : postPayoutBal = terms.balance_after_payout.val) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  have hE0Auth : e0.state.signedAuthorization = none ∧
      e0.state.auth.frames = env.state.auth.frames := by
    unfold HostBridge.requireAuth HostBridge.liftHost at hAuth
    cases hA : LedgerState.authorizeAddress env.ctx env.state poolOwner.toStrKey .current with
    | error => simp [hA, Except.map, Result.fail_eq_vis] at hAuth
    | ok st =>
      simp only [hA, Except.map, ok.injEq] at hAuth
      subst e0
      unfold LedgerState.authorizeAddress at hA
      simp only [noSigned] at hA
      cases hS : poolOwner.toStrKey with
      | account id =>
        simp only [hS, Except.mapError, Except.map] at hA
        cases hAuth' : SourceAccountAuth.authorize env.state.auth id .current with
        | error => simp [hAuth'] at hA
        | ok a' =>
          simp only [hAuth', Except.ok.injEq] at hA
          subst st
          obtain ⟨_, _, _, _, _, _, _, hEq, _, _⟩ := SourceAccountAuth.authorize_consumes_first hAuth'
          rw [hEq]; exact ⟨rfl, rfl⟩
      | contract id =>
        simp only [hS, Except.mapError, Except.map] at hA
        cases hAuth' : SourceAccountAuth.authorizeContract env.state.auth id .current with
        | error => simp [hAuth'] at hA
        | ok a' =>
          simp only [hAuth', Except.ok.injEq] at hA
          subst st
          unfold SourceAccountAuth.authorizeContract at hAuth'
          cases hFr : env.state.auth.frames with
          | nil => simp [hFr] at hAuth'
          | cons f fs =>
            simp only [hFr] at hAuth'
            cases hTry : InvokerAuth.tryAuthorize (f :: fs) env.state.auth.invokerTrackers id .current with
            | none => simp [hTry] at hAuth'
            | some tr =>
              simp only [hTry, Except.ok.injEq] at hAuth'
              subst a'; exact ⟨rfl, rfl⟩
  have hE1Signed : e1.state.signedAuthorization = none := by
    unfold HostBridge.tokenBalance HostBridge.liftHost at hPre
    cases hb : StellarAsset.balance e0.ctx e0.state (.contract poolId) with
    | error => simp [hb, Except.map, Result.fail_eq_vis] at hPre
    | ok p =>
      rcases p with ⟨_, pSt⟩
      simp only [hb, Except.map, ok.injEq, Prod.mk.injEq] at hPre
      rcases hPre with ⟨_, rfl⟩
      obtain ⟨live, hExt, hRaw, _⟩ := StellarAsset.balance_extends_ttl hb
      have h1 : live.signedAuthorization = e0.state.signedAuthorization := by
        unfold StellarAsset.extend at hExt
        obtain ⟨_, _, hDone⟩ := SacContractBalance.successfulBind hExt
        cases hDone; rfl
      have h2 : pSt.signedAuthorization = live.signedAuthorization := by
        unfold StellarAsset.rawBalance at hRaw
        obtain ⟨⟨_, _⟩, _, hEq⟩ := SacContractBalance.map_eq_ok hRaw
        have hS := (Prod.mk.inj hEq).2
        rw [← hS]
      change pSt.signedAuthorization = none
      rw [h2, h1, hE0Auth.1]
  have hFr0 : e0.state.activeFrames = env.state.activeFrames := by
    simp [LedgerState.State.activeFrames, noSigned, hE0Auth.1, hE0Auth.2]
  have hFr1 : e1.state.activeFrames = env.state.activeFrames :=
    (tokenBalance_preserves_activeFrames hPre).trans hFr0
  have hE2Auth := sacTransfer_contract_preserves_source_auth hE1Signed hPay
  have hFr2 : e2.state.activeFrames = env.state.activeFrames := by
    have hE1Fr : e1.state.activeFrames = e1.state.auth.frames := by
      simp [LedgerState.State.activeFrames, hE1Signed]
    have hE2Fr : e2.state.activeFrames = e2.state.auth.frames := by
      simp [LedgerState.State.activeFrames, hE2Auth.1]
    rw [hE2Fr, hE2Auth.2.1, ← hE1Fr, hFr1]
  have hFr3 : e3.state.activeFrames = env.state.activeFrames :=
    (tokenBalance_preserves_activeFrames hBal).trans hFr2
  have hInvokeFail := HostBridge.invokeContract_reentry_prohibited_fails e3 receiverId
    "execute_flash_loan" req.callbackArgs callbackBody (by rw [hFr3]; exact hRecvActive)
  simp [flashLoanHostFlow, hAuth, requireWasmReceiver_ok distinct hRecvWasm,
    require_positive_amount_ok hAmtPos, hHost.synced, hFlash, require_reserves_ok hReserves,
    hPre, hI128, Result.ofOption, hTerms, hPay, hBal, massert, hBalOk, hInvokeFail]

/-- **Post-callback direct-push rejection & rollback (`contracts/pool/src/ops/flash.rs:66`):**
If the receiver callback alters the pool's token balance (e.g., via a direct push transfer
into the pool rather than pull-based `approve` + `transfer_from`), `flashLoanHostFlow`'s
post-callback `require_balance` check fails with `.assertionFailure` and `HostBridge.runAtomic`
rolls back the entire flash loan to `env`. -/
theorem flashLoanHostFlow_direct_push_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 e1 e2 e3 e4 e5 : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (preBal postPayoutBal postCbBal : Int) (preBalI128 : Std.I128)
    (terms : ops.flash.FlashTerms) (cbRet : RuntimeVal)
    (distinct : receiverId ≠ poolId)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hRecvWasm : ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) e0.ctx.ttlContext e0.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm h)))
    (hAmtPos : 0 < req.amount.val)
    (hHost : HostMarketSynced env req.hubAsset c)
    (hFlash : c.params.is_flashloanable = true)
    (hReserves : req.amount.val ≤ c.cash.val)
    (hPre : HostBridge.tokenBalance e0 (.contract poolId) = ok (preBal, e1))
    (hI128 : IScalar.tryMkOpt .I128 preBal = some preBalI128)
    (hTerms : ops.flash.terms () req.amount c.params.flashloan_fee preBalI128 = ok terms)
    (hPay : HostBridge.sacTransfer e1 (.contract poolId) (.contract receiverId) req.amount.val = ok e2)
    (hBal : HostBridge.tokenBalance e2 (.contract poolId) = ok (postPayoutBal, e3))
    (hBalOk : postPayoutBal = terms.balance_after_payout.val)
    (hCb : HostBridge.invokeContract e3 receiverId "execute_flash_loan"
      req.callbackArgs callbackBody = ok (cbRet, e4))
    (hPostCb : HostBridge.tokenBalance e4 (.contract poolId) = ok (postCbBal, e5))
    (hAltered : postCbBal ≠ terms.balance_after_payout.val) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [flashLoanHostFlow, hAuth, requireWasmReceiver_ok distinct hRecvWasm,
    require_positive_amount_ok hAmtPos, hHost.synced, hFlash, require_reserves_ok hReserves,
    hPre, hI128, Result.ofOption, hTerms, hPay, hBal, massert, hBalOk, hCb, hPostCb, hAltered]

/-- **Insufficient allowance rejection & rollback (`contracts/pool/src/ops/flash.rs:176-180`):**
If the receiver grants an allowance strictly below `terms.total_repayment`, `collect_repayment`
fails with `.assertionFailure` and `HostBridge.runAtomic` rolls back the entire flash loan
(including principal payout and callback effects) to `env`. -/
theorem flashLoanHostFlow_low_allowance_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 e1 e2 e3 e4 e5 e6 : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (preBal postPayoutBal postCbBal allow : Int) (preBalI128 : Std.I128)
    (terms : ops.flash.FlashTerms) (cbRet : RuntimeVal)
    (distinct : receiverId ≠ poolId)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hRecvWasm : ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) e0.ctx.ttlContext e0.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm h)))
    (hAmtPos : 0 < req.amount.val)
    (hHost : HostMarketSynced env req.hubAsset c)
    (hFlash : c.params.is_flashloanable = true)
    (hReserves : req.amount.val ≤ c.cash.val)
    (hPre : HostBridge.tokenBalance e0 (.contract poolId) = ok (preBal, e1))
    (hI128 : IScalar.tryMkOpt .I128 preBal = some preBalI128)
    (hTerms : ops.flash.terms () req.amount c.params.flashloan_fee preBalI128 = ok terms)
    (hPay : HostBridge.sacTransfer e1 (.contract poolId) (.contract receiverId) req.amount.val = ok e2)
    (hBal : HostBridge.tokenBalance e2 (.contract poolId) = ok (postPayoutBal, e3))
    (hBalOk : postPayoutBal = terms.balance_after_payout.val)
    (hCb : HostBridge.invokeContract e3 receiverId "execute_flash_loan"
      req.callbackArgs callbackBody = ok (cbRet, e4))
    (hPostCb : HostBridge.tokenBalance e4 (.contract poolId) = ok (postCbBal, e5))
    (hPostCbOk : postCbBal = terms.balance_after_payout.val)
    (hAllow : HostBridge.tokenAllowance e5 (.contract receiverId) (.contract poolId) = ok (allow, e6))
    (hLow : allow < terms.total_repayment.val) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  have hNotGe : ¬ (allow ≥ terms.total_repayment.val) := by omega
  simp [flashLoanHostFlow, hAuth, requireWasmReceiver_ok distinct hRecvWasm,
    require_positive_amount_ok hAmtPos, hHost.synced, hFlash, require_reserves_ok hReserves,
    hPre, hI128, Result.ofOption, hTerms, hPay, hBal, massert, hBalOk, hCb, hPostCb, hPostCbOk,
    hAllow, hNotGe]

/-- **Full flash-loan reconciliation, fee booking, SAC conservation, storage commit & isolation
(`INV-FLASH-01`):** For any successful `flashLoanHostFlow` against a host-synced market `c`
(`HostMarketSynced env req.hubAsset c`) where the receiver callback touches only temporary
storage (e.g., SAC `approve` for pull repayment):
0. Verified `prepare` & receiver preconditions: `receiverId ≠ poolId`, `0 < req.amount`,
   `c.params.is_flashloanable = true`, and `req.amount ≤ c.cash`.
1. Exact Aeneas `ops.flash.terms` reconciliation using the synced market's `c.params.flashloan_fee`:
   `balance_after_payout + total_repayment = balance_after_repayment`,
   `total_repayment = amount + fee`, `balance_after_payout = preBal - amount`,
   `balance_after_repayment = preBal + fee`, and `0 < c.params.flashloan_fee → 0 < fee`.
2. Exact Aeneas `ops.flash.book_fee` / `finalize` accounting against `c`: `SharesInv out.cache`,
   `out.cache.cash = c.cash + terms.fee`, equal non-negative share mint to
   `revenue` and `supplied`, and `out.snapshot = snapOf out.cache`.
3. Exact SAC two-party ledger state & conservation:
   `poolBal' = preBal + terms.fee`, `recvBal' = recvBal - terms.fee`, and
   `poolBal' + recvBal' = preBal + recvBal`.
4. Committed `PoolKey::State(req.hubAsset)` readable back via `HostBridge.storageGet`.
5. Persistent storage isolation outside SAC balance slots and `PoolKey::State(req.hubAsset)`.
6. Appended `"flash_loan"` event carrying `terms.fee` with `inSuccessfulCall = true`. -/
theorem flashLoanHostFlow_reconciliation_conservation_and_isolation
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (hCbNonTemp : ∀ s s' ret, callbackBody.run s = (.ok ret, s') →
      ∀ slot, slot.durability ≠ .temporary → s'.store slot = s.store slot)
    (env next : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (out : FlashLoanHostOutcome)
    (hHost : HostMarketSynced env req.hubAsset c)
    (poolOpt recvOpt : Option SacContractBalance.BalanceValue)
    (hPool0 : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hRecv0 : SacContractBalance.read env.ctx.storage env.state.store receiverId = .ok recvOpt)
    (hBps : c.params.flashloan_fee.val ≤ 10000)
    (hPreGe : req.amount.val ≤ sacBalanceVal poolOpt)
    (hPreFit : sacBalanceVal poolOpt + req.amount.val < 2^127)
    (hInv : PoolAeneas.Proofs.PoolInv c)
    (hDec : c.params.asset_decimals.val ≤ 18)
    (hFeeRay : req.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hCashFit : c.cash.val + req.amount.val < 2^127)
    (hFlow : flashLoanHostFlow poolOwner poolId receiverId callbackBody env req = ok (out, next)) :
    let preBal := sacBalanceVal poolOpt
    -- 0. Verified `prepare` & receiver guards
    receiverId ≠ poolId ∧ 0 < req.amount.val ∧
    c.params.is_flashloanable = true ∧ req.amount.val ≤ c.cash.val ∧
    -- 1. Exact `ops.flash.terms` reconciliation with synced `c.params.flashloan_fee` (INV-FLASH-01)
    0 ≤ out.terms.fee.val ∧ out.terms.fee.val ≤ req.amount.val ∧
    (0 < c.params.flashloan_fee.val → 0 < out.terms.fee.val) ∧
    out.terms.total_repayment.val = req.amount.val + out.terms.fee.val ∧
    out.terms.balance_after_payout.val = preBal - req.amount.val ∧
    out.terms.balance_after_repayment.val = preBal + out.terms.fee.val ∧
    out.terms.balance_after_payout.val + out.terms.total_repayment.val =
      out.terms.balance_after_repayment.val ∧
    -- 2. Exact `ops.flash.book_fee` / `finalize` accounting
    PoolAeneas.Proofs.SharesInv out.cache ∧
    out.cache.cash.val = c.cash.val + out.terms.fee.val ∧
    (∃ s : Int, 0 ≤ s ∧
      out.cache.revenue.val = c.revenue.val + s ∧
      out.cache.supplied.val = c.supplied.val + s) ∧
    out.snapshot = PoolAeneas.Proofs.snapOf out.cache ∧
    -- 3. Exact SAC two-party balance updates & conservation
    (∃ poolOpt' recvOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store receiverId = .ok recvOpt' ∧
      sacBalanceVal poolOpt' = preBal + out.terms.fee.val ∧
      sacBalanceVal recvOpt' = sacBalanceVal recvOpt - out.terms.fee.val ∧
      sacBalanceVal poolOpt' + sacBalanceVal recvOpt' = preBal + sacBalanceVal recvOpt) ∧
    -- 4. Persistent `PoolKey::State` commit read-back
    HostBridge.storageGet next .persistent marketCodec req.hubAsset = ok (some out.snapshot) ∧
    -- 5. Persistent storage isolation
    (∀ slot, slot.durability ≠ .temporary →
      (∀ addr, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key addr)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey req.hubAsset) →
      next.state.store slot = env.state.store slot) ∧
    -- 6. Event integrity (`inSuccessfulCall = true`)
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "flash_loan".toUTF8],
        .int128 .signed out.terms.fee.bv, false, true⟩] := by
  intro preBal
  unfold flashLoanHostFlow at hFlow
  obtain ⟨e0, hAuth, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨uWasm, hWasm, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨uPos, hPos, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨cLoaded, hSyncLoaded, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  rw [hHost.synced, ok.injEq] at hSyncLoaded
  subst cLoaded
  obtain ⟨_, hFlashOk, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨uRes, hResOk, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨bal0, e1⟩, hBal0, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨preBalI128, hOpt, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨terms, hTerms, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, hPay, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨postPayoutBal, e3⟩, hBal1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨_, hAssert1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨cbRet, e4⟩, hCb, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨postCbBal, e5⟩, hBal2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨_, hAssert2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨allow, e6⟩, hAllow, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨_, hAssert3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e7, hPull, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨⟨postRepayBal, e8⟩, hBal3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨_, hAssert4, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨postCache, hFin, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, hSnap, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e9, hSet, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e10, hEv, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hRecvNePool : receiverId ≠ poolId := (requireWasmReceiver_of_ok hWasm).1
  have hNe : poolId ≠ receiverId := hRecvNePool.symm
  have hAmtPos : 0 < req.amount.val := PoolAeneas.Proofs.positive_of_ok () req.amount uPos hPos
  have hFlashEn : c.params.is_flashloanable = true := PoolAeneas.Proofs.massert_ok hFlashOk
  have hResGe : req.amount.val ≤ c.cash.val :=
    (PoolAeneas.Proofs.require_reserves_iff c req.amount).1 ⟨uRes, hResOk⟩
  have hCtx0 := requireAuth_preserves_ctx hAuth
  have hCtx1 := tokenBalance_preserves_ctx hBal0
  have hCtx2 := sacTransfer_preserves_ctx hPay
  have hCtx3 := tokenBalance_preserves_ctx hBal1
  have hCtx4 := invokeContract_preserves_ctx hCb
  have hCtx5 := tokenBalance_preserves_ctx hBal2
  have hCtx6 := tokenAllowance_preserves_ctx hAllow
  have hCtx7 := tokenTransferFrom_preserves_ctx hPull
  have hCtx8 := tokenBalance_preserves_ctx hBal3
  have hCtx9 := storageSet_preserves_ctx hSet
  have hCbSlot : ∀ slot, slot.durability ≠ .temporary → e4.state.store slot = e3.state.store slot := by
    intro slot hNonTemp
    unfold HostBridge.invokeContract HostBridge.liftHost at hCb
    unfold LedgerState.call at hCb
    cases hChk : LedgerState.checkReentry .prohibited e3.state.activeFrames receiverId with
    | error => simp [hChk, Except.map, Result.fail_eq_vis] at hCb
    | ok _ =>
      simp only [hChk] at hCb
      cases hRun : callbackBody.run (LedgerState.pushAuthFrame
          ⟨receiverId, "execute_flash_loan", req.callbackArgs⟩ e3.state) with
      | mk res childState =>
        cases res with
        | error => simp [hRun, Except.map, Result.fail_eq_vis] at hCb
        | ok v =>
          simp only [hRun, Except.map, ok.injEq, Prod.mk.injEq] at hCb
          obtain ⟨_, rfl⟩ := hCb
          have hSt := hCbNonTemp _ childState v hRun slot hNonTemp
          simpa [LedgerState.popAuthFrame, LedgerState.pushAuthFrame] using hSt
  have hAuthSlot : ∀ slot, slot.durability ≠ .temporary →
      e0.state.store slot = env.state.store slot := fun slot hNonTemp =>
    (HostBridge.requireAuth_preserves_non_nonce_slots_and_events hAuth).2 slot fun key hEq =>
      hNonTemp (hEq ▸ LedgerState.nonceSlot_durability key)
  have hPoolE0 : SacContractBalance.read e0.ctx.storage e0.state.store poolId = .ok poolOpt := by
    rw [hCtx0, sacRead_congr_slot (hAuthSlot _ (by simp [SorobanLean.Host.Storage.Context.slot]))]
    exact hPool0
  have hRecvE0 : SacContractBalance.read e0.ctx.storage e0.state.store receiverId = .ok recvOpt := by
    rw [hCtx0, sacRead_congr_slot (hAuthSlot _ (by simp [SorobanLean.Host.Storage.Context.slot]))]
    exact hRecv0
  obtain ⟨hBal0Eq, hPresE1⟩ := tokenBalance_reads_contract_val hBal0 hPoolE0
  have hPoolE1 := hPresE1 poolId poolOpt hPoolE0
  have hRecvE1 := hPresE1 receiverId recvOpt hRecvE0
  have hPreI128Val : preBalI128.val = preBal := by
    cases hTry : IScalar.tryMkOpt .I128 bal0 with
    | none => simp [hTry, Result.ofOption, Result.fail_eq_vis] at hOpt
    | some v =>
      simp only [hTry, Result.ofOption, ok.injEq] at hOpt
      subst hOpt
      have hEq := (IScalar.tryMkOpt_eq .I128 bal0)
      rw [hTry] at hEq
      rw [hEq.1, hBal0Eq]
  have hTermsSpec := PoolAeneas.Proofs.terms_spec () req.amount c.params.flashloan_fee preBalI128
    hAmtPos hBps (by rw [hPreI128Val]; exact hPreGe) (by rw [hPreI128Val]; exact hPreFit)
  obtain ⟨_, _, _, hFee0, hFeeLe, hFeePos, hTotRep, hBalOut, hBalRep, hReconcile⟩ :=
    PoolAeneas.Proofs.spec_ok_eq hTermsSpec hTerms
  rw [hPreI128Val] at hBalOut hBalRep
  unfold ops.flash.finalize at hFin
  obtain ⟨cBooked, hBook, hFin⟩ := PoolAeneas.Proofs.bind_eq_ok hFin
  obtain ⟨_, _, hFin⟩ := PoolAeneas.Proofs.bind_eq_ok hFin
  obtain ⟨_, _, hFin⟩ := PoolAeneas.Proofs.bind_eq_ok hFin
  obtain ⟨_, _, hFin⟩ := PoolAeneas.Proofs.bind_eq_ok hFin
  simp only [ok.injEq] at hFin; subst hFin
  have hFeeRay' : terms.fee.val * 10^(27 - c.params.asset_decimals.val) < 2^127 := by
    have hp : (0 : Int) ≤ 10^(27 - c.params.asset_decimals.val) := by positivity
    nlinarith
  have hBookSpec := PoolAeneas.Proofs.book_fee_spec c terms.fee
    hInv.shares hInv.si_pos hFee0 (by omega) hFeeRay' (by omega)
  obtain ⟨hShares', hCash', s, hs0, hRev', hSup', hCacheEq⟩ :=
    PoolAeneas.Proofs.spec_ok_eq hBookSpec hBook
  rw [snapshot_eq, ok.injEq] at hSnap; subst hSnap
  obtain ⟨_, poolOpt2, recvOpt2, hPoolE2, hRecvE2, hDeltaPay, _, _⟩ :=
    sacTransfer_contract_conserves_sum hPay hPoolE1 hRecvE1
  obtain ⟨hPool2Val, hRecv2Val⟩ := hDeltaPay hNe
  obtain ⟨_, hPresE3⟩ := tokenBalance_reads_contract_val hBal1 hPoolE2
  have hPoolE3 := hPresE3 poolId poolOpt2 hPoolE2
  have hRecvE3 := hPresE3 receiverId recvOpt2 hRecvE2
  have hPoolE4 : SacContractBalance.read e4.ctx.storage e4.state.store poolId = .ok poolOpt2 := by
    rw [hCtx4, sacRead_congr_slot (hCbSlot _ (by simp [SorobanLean.Host.Storage.Context.slot]))]
    exact hPoolE3
  have hRecvE4 : SacContractBalance.read e4.ctx.storage e4.state.store receiverId = .ok recvOpt2 := by
    rw [hCtx4, sacRead_congr_slot (hCbSlot _ (by simp [SorobanLean.Host.Storage.Context.slot]))]
    exact hRecvE3
  obtain ⟨_, hPresE5⟩ := tokenBalance_reads_contract_val hBal2 hPoolE4
  have hPoolE5 := hPresE5 poolId poolOpt2 hPoolE4
  have hRecvE5 := hPresE5 receiverId recvOpt2 hRecvE4
  have hAllowStore := HostBridge.tokenAllowance_preserves_store hAllow
  have hPoolE6 : SacContractBalance.read e6.ctx.storage e6.state.store poolId = .ok poolOpt2 := by
    rw [hCtx6, hAllowStore]; exact hPoolE5
  have hRecvE6 : SacContractBalance.read e6.ctx.storage e6.state.store receiverId = .ok recvOpt2 := by
    rw [hCtx6, hAllowStore]; exact hRecvE5
  obtain ⟨_, recvOpt7, poolOpt7, hRecvE7, hPoolE7, hDeltaPull, _, _⟩ :=
    tokenTransferFrom_contract_conserves_sum hPull hRecvE6 hPoolE6
  obtain ⟨hRecv7Val, hPool7Val⟩ := hDeltaPull hNe.symm
  obtain ⟨_, hPresE8⟩ := tokenBalance_reads_contract_val hBal3 hPoolE7
  have hPoolE8 := hPresE8 poolId poolOpt7 hPoolE7
  have hRecvE8 := hPresE8 receiverId recvOpt7 hRecvE7
  have hSetPresSac : ∀ addr,
      e9.state.store (e8.ctx.storage.slot .persistent (SacContractBalance.key addr)) =
        e8.state.store (e8.ctx.storage.slot .persistent (SacContractBalance.key addr)) := fun addr =>
    storageSet_preserves_other_slots hSet _ fun hS =>
      marketKey_ne_sacBalanceKey req.hubAsset addr (congrArg SorobanLean.Host.Storage.Slot.key hS).symm
  have hEvEq : e10 = { e9 with state := { e9.state with
      events := Events.publish e9.state.events e9.ctx.contractId
        [.symbol "flash_loan".toUTF8] (.int128 .signed terms.fee.bv) } } := by
    unfold HostBridge.emitEvent at hEv
    simp only [ok.injEq] at hEv; exact hEv.symm
  have hPoolE10 : SacContractBalance.read e10.ctx.storage e10.state.store poolId = .ok poolOpt7 := by
    rw [hEvEq]; change SacContractBalance.read e9.ctx.storage e9.state.store poolId = .ok poolOpt7
    rw [hCtx9, sacRead_congr_slot (hSetPresSac poolId)]; exact hPoolE8
  have hRecvE10 : SacContractBalance.read e10.ctx.storage e10.state.store receiverId = .ok recvOpt7 := by
    rw [hEvEq]; change SacContractBalance.read e9.ctx.storage e9.state.store receiverId = .ok recvOpt7
    rw [hCtx9, sacRead_congr_slot (hSetPresSac receiverId)]; exact hRecvE8
  have hFits : (PoolAeneas.Proofs.snapOf cBooked).hub_asset.asset < 2^64 := by
    simp only [PoolAeneas.Proofs.snapOf]
    rw [show cBooked.hub_asset = c.hub_asset by rw [hCacheEq], hHost.hub_asset_eq]
    exact hHost.asset_fits
  have hGet := storageGet_after_set_and_emit hSet hEv hFits
  have hIso : ∀ slot, slot.durability ≠ .temporary →
      (∀ addr, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key addr)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey req.hubAsset) →
      e10.state.store slot = env.state.store slot := by
    intro slot hNonTemp hNonSac hNonMkt
    have s10 : e10.state.store slot = e9.state.store slot := by rw [hEvEq]
    have s9 : e9.state.store slot = e8.state.store slot :=
      storageSet_preserves_other_slots hSet slot (by
        rw [hCtx8, hCtx7, hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]; exact hNonMkt)
    have s8 : e8.state.store slot = e7.state.store slot :=
      HostBridge.tokenBalance_preserves_other_slots hBal3 slot (by
        intro addr; rw [hCtx7, hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]; exact hNonSac addr)
    have s7 : e7.state.store slot = e6.state.store slot :=
      tokenTransferFrom_contract_preserves_persistent_other_slots hPull slot hNonTemp (by
        intro addr; rw [hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]; exact hNonSac addr)
    have s6 : e6.state.store slot = e5.state.store slot := congrFun hAllowStore slot
    have s5 : e5.state.store slot = e4.state.store slot :=
      HostBridge.tokenBalance_preserves_other_slots hBal2 slot (by
        intro addr; rw [hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]; exact hNonSac addr)
    have s4 : e4.state.store slot = e3.state.store slot := hCbSlot slot hNonTemp
    have s3 : e3.state.store slot = e2.state.store slot :=
      HostBridge.tokenBalance_preserves_other_slots hBal1 slot (by
        intro addr; rw [hCtx2, hCtx1, hCtx0]; exact hNonSac addr)
    have s2 : e2.state.store slot = e1.state.store slot :=
      HostBridge.sacTransfer_preserves_persistent_other_slots hPay slot hNonTemp (by
        intro addr; rw [hCtx1, hCtx0]; exact hNonSac addr)
    have s1 : e1.state.store slot = e0.state.store slot :=
      HostBridge.tokenBalance_preserves_other_slots hBal0 slot (by
        intro addr; rw [hCtx0]; exact hNonSac addr)
    have s0 : e0.state.store slot = env.state.store slot := hAuthSlot slot hNonTemp
    rw [s10, s9, s8, s7, s6, s5, s4, s3, s2, s1, s0]
  obtain ⟨e10', hEv', hEvList⟩ :=
    HostBridge.emitEvent_appends e9 [.symbol "flash_loan".toUTF8] (.int128 .signed terms.fee.bv)
  rw [hEv'] at hEv; simp only [ok.injEq] at hEv; subst hEv
  have hCtxAll : e9.ctx = env.ctx := by
    rw [hCtx9, hCtx8, hCtx7, hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]
  have hPreDef : preBal = sacBalanceVal poolOpt := rfl
  refine ⟨hRecvNePool, hAmtPos, hFlashEn, hResGe,
    hFee0, hFeeLe, hFeePos, hTotRep, hBalOut, hBalRep, hReconcile,
    hShares', hCash', ⟨s, hs0, hRev', hSup'⟩, rfl,
    ⟨poolOpt7, recvOpt7, hPoolE10, hRecvE10,
      by rw [hPool7Val, hPool2Val, hTotRep, hPreDef]; ring,
      by rw [hRecv7Val, hRecv2Val, hTotRep]; ring,
      by rw [hPool7Val, hPool2Val, hRecv7Val, hRecv2Val, hPreDef]; ring⟩,
    hGet, hIso, ⟨e9.state.events.toList, by rw [hEvList, hCtxAll]⟩⟩

/-- Flash callback recoverable error handling via `HostBridge.tryInvokeContract`:
a `ContractError` raised by `execute_flash_loan` is recovered with its exact error code
while child state rolls back. -/
theorem flashCallback_try_recovers_contractError (env : EnvState) (receiverId : Auth.ContractId)
    (args : List RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (code : UInt32) (rolledBack : LedgerState.State)
    (hCall : LedgerState.call .prohibited receiverId "execute_flash_loan" args body env.state =
      (.error (.contractError code), rolledBack)) :
    HostBridge.tryInvokeContract env receiverId "execute_flash_loan" args body =
      ok (.error (.contract code), { env with state := rolledBack }) :=
  HostBridge.tryInvokeContract_recovers_contractError env receiverId "execute_flash_loan"
    args body code rolledBack hCall

/-- Flash callback non-recoverable host error handling: a non-recoverable host trap during
`execute_flash_loan` panics through `HostBridge.tryInvokeContract`. -/
theorem flashCallback_nonRecoverable_panics (env : EnvState) (receiverId : Auth.ContractId)
    (args : List RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (err : HostError) (rolledBack : LedgerState.State)
    (hNon : HostError.recoveryCode err = none)
    (hCall : LedgerState.call .prohibited receiverId "execute_flash_loan" args body env.state =
      (.error err, rolledBack)) :
    HostBridge.tryInvokeContract env receiverId "execute_flash_loan" args body = .fail .panic :=
  HostBridge.tryInvokeContract_nonRecoverable_panics env receiverId "execute_flash_loan"
    args body err rolledBack hNon hCall

/-- Concrete end-to-end non-vacuity witness for the FULL tightened `flashLoanHostFlow`:
constructs a concrete `EnvState` (pool balance `50000`, receiver balance `100`, live
`.stellarAsset` TTL for the SAC, live `.wasm` executable entry for `recvId` in `contractTtl`,
pre-populated persistent `PoolKey::State(hubKey)` matching `cache`, concrete `SacMetadata`,
authorized `poolOwner` and invoker `poolId`), a concrete receiver callback writing the SAC
pull allowance `10050` for `poolId` into `.temporary` storage, and a minimal
`FlashLoanRequest` (`hubAsset := hubKey`, `amount := 10000` — with NO caller-supplied
`feeBps` or `cache`). Given `ops.synced_market () hubKey = ok cache` (where
`cache.params.is_flashloanable = true`, `cache.params.flashloan_fee = 50#u32`, and
`cache.cash = 50000#i128`), proves `flashLoanHostFlow` succeeds end-to-end with
`fee = 50` (from `cache.params.flashloan_fee`), `total_repayment = 10050`,
`balance_after_payout = 40000`, `balance_after_repayment = 50050`, `out.cache.cash = 50050`,
committed `PoolKey::State` readable via `storageGet`, updated balances `pool = 50050` /
`receiver = 50`, and appended `"flash_loan"` event (`inSuccessfulCall = true`). -/
theorem flashLoanHostFlow_concrete_nonvacuous :
    let sacId : Auth.ContractId := 99#256
    let poolId : Auth.ContractId := 1#256
    let recvId : Auth.ContractId := 2#256
    let recvWasmHash : ContractTtl.Hash := 3#256
    let ownerAcct : SourceAccountAuth.Account := 7#256
    let hubKey : types.pool.HubAssetKey := { hub_id := 1#u32, asset := 7 }
    let storageCtx : LedgerState.StorageContext :=
      { currentContract := sacId,
        footprint := fun _ => some .readWrite,
        temporaryMinLiveUntil := 100,
        persistentMinLiveUntil := 100 }
    let ttlCtx : ContractTtl.Context :=
      { currentContract := (),
        footprint := fun _ => some .readWrite,
        temporaryMinLiveUntil := 100,
        persistentMinLiveUntil := 100 }
    let ctx : LedgerState.Context :=
      { storage := storageCtx,
        time := { sequence := 10, maxLiveUntil := 6311999 },
        source := ownerAcct,
        ttlContext := ttlCtx }
    let params : types.pool.MarketParams :=
      { max_borrow_rate := 1000000000000000000000000000#i128,
        base_borrow_rate := 0#i128,
        slope1 := 0#i128, slope2 := 0#i128, slope3 := 0#i128,
        mid_utilization := 500000000000000000000000000#i128,
        optimal_utilization := 800000000000000000000000000#i128,
        max_utilization := 950000000000000000000000000#i128,
        reserve_factor := 1000#i128,
        is_flashloanable := true,
        flashloan_fee := 50#u32,
        asset_id := 7,
        asset_decimals := 7#u32 }
    let cache : market_cache.Cache :=
      { env := (), hub_asset := hubKey, params := params,
        last_timestamp := 1000#u64, current_timestamp := 1000#u64,
        supplied := 50000#i128, borrowed := 0#i128, revenue := 0#i128,
        borrow_index := 1000000000000000000000000000#i128,
        supply_index := 1000000000000000000000000000#i128,
        cash := 50000#i128 }
    let poolInit : SacContractBalance.BalanceValue := ⟨50000, true, false⟩
    let recvInit : SacContractBalance.BalanceValue := ⟨100, true, false⟩
    let initStore : LedgerState.Store := fun slot =>
      if slot = storageCtx.slot .instance SacMetadata.assetKey then
        some ⟨SacMetadata.encodeAsset .native, none⟩
      else if slot = storageCtx.slot .instance SacMetadata.metadataKey then
        some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
      else if slot = storageCtx.slot .persistent (SacContractBalance.key poolId) then
        some ⟨SacContractBalance.encode poolInit, some 1000000⟩
      else if slot = storageCtx.slot .persistent (SacContractBalance.key recvId) then
        some ⟨SacContractBalance.encode recvInit, some 1000000⟩
      else if slot = storageCtx.slot .temporary
          (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId)) then
        some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩
      else if slot = storageCtx.slot .persistent (marketCodec.encodeKey hubKey) then
        some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩
      else none
    let initTtl : ContractTtl.State := fun slot =>
      if slot = ttlCtx.slot .persistent (.instance sacId) then
        some ⟨.instance .stellarAsset, some 1000000⟩
      else if slot = ttlCtx.slot .persistent (.instance recvId) then
        some ⟨.instance (.wasm recvWasmHash), some 1000000⟩
      else none
    let grant : Auth.Tree RuntimeVal := .node ⟨sacId, "flash_loan", []⟩ []
    let baseAuth : SourceAccountAuth.State :=
      { source := ownerAcct,
        frames := [⟨poolId, "flash_loan", []⟩],
        trackers := [{ root := grant }],
        invokerTrackers := [] }
    let env : EnvState :=
      { ctx := ctx,
        state :=
          { store := initStore,
            auth := baseAuth.pushFrame ⟨sacId, "flash_loan", []⟩,
            contractTtl := initTtl,
            events := #[],
            signedAuthorization := none } }
    let req : FlashLoanRequest :=
      { hubAsset := hubKey, amount := 10000#i128 }
    let approveCallback : ExceptT HostError (StateM LedgerState.State) RuntimeVal := fun st =>
      match SacAllowance.write ctx.storage ctx.time st.store
          (.contractAddress recvId) (.contractAddress poolId) 10050 1000 with
      | .ok store' => (.ok .void, { st with store := store' })
      | .error e => (.error e, st)
    ops.synced_market () hubKey = ok cache →
    HostBridge.storageGet env .persistent marketCodec hubKey =
      ok (some (PoolAeneas.Proofs.snapOf cache)) ∧
    ∃ out next,
      flashLoanHostFlow (.account ownerAcct) poolId recvId approveCallback env req = ok (out, next) ∧
      out.terms.fee.val = 50 ∧
      out.terms.total_repayment.val = 10050 ∧
      out.terms.balance_after_payout.val = 40000 ∧
      out.terms.balance_after_repayment.val = 50050 ∧
      out.cache.cash.val = 50050 ∧
      HostBridge.storageGet next .persistent marketCodec hubKey = ok (some out.snapshot) ∧
      (∃ poolOpt' recvOpt',
        SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
        SacContractBalance.read next.ctx.storage next.state.store recvId = .ok recvOpt' ∧
        sacBalanceVal poolOpt' = 50050 ∧
        sacBalanceVal recvOpt' = 50) ∧
      ∃ prior, next.state.events.toList = prior ++
        [⟨sacId, [.symbol "flash_loan".toUTF8],
          .int128 .signed out.terms.fee.bv, false, true⟩] := by
  dsimp only
  intro hSync
  let sacId : Auth.ContractId := 99#256
  let poolId : Auth.ContractId := 1#256
  let recvId : Auth.ContractId := 2#256
  let recvWasmHash : ContractTtl.Hash := 3#256
  let ownerAcct : SourceAccountAuth.Account := 7#256
  let hubKey : types.pool.HubAssetKey := { hub_id := 1#u32, asset := 7 }
  let storageCtx : LedgerState.StorageContext :=
    { currentContract := sacId,
      footprint := fun _ => some .readWrite,
      temporaryMinLiveUntil := 100,
      persistentMinLiveUntil := 100 }
  let ttlCtx : ContractTtl.Context :=
    { currentContract := (),
      footprint := fun _ => some .readWrite,
      temporaryMinLiveUntil := 100,
      persistentMinLiveUntil := 100 }
  let ctx : LedgerState.Context :=
    { storage := storageCtx,
      time := { sequence := 10, maxLiveUntil := 6311999 },
      source := ownerAcct,
      ttlContext := ttlCtx }
  let params : types.pool.MarketParams :=
    { max_borrow_rate := 1000000000000000000000000000#i128,
      base_borrow_rate := 0#i128,
      slope1 := 0#i128, slope2 := 0#i128, slope3 := 0#i128,
      mid_utilization := 500000000000000000000000000#i128,
      optimal_utilization := 800000000000000000000000000#i128,
      max_utilization := 950000000000000000000000000#i128,
      reserve_factor := 1000#i128,
      is_flashloanable := true,
      flashloan_fee := 50#u32,
      asset_id := 7,
      asset_decimals := 7#u32 }
  let cache : market_cache.Cache :=
    { env := (), hub_asset := hubKey, params := params,
      last_timestamp := 1000#u64, current_timestamp := 1000#u64,
      supplied := 50000#i128, borrowed := 0#i128, revenue := 0#i128,
      borrow_index := 1000000000000000000000000000#i128,
      supply_index := 1000000000000000000000000000#i128,
      cash := 50000#i128 }
  let poolInit : SacContractBalance.BalanceValue := ⟨50000, true, false⟩
  let recvInit : SacContractBalance.BalanceValue := ⟨100, true, false⟩
  let initStore : LedgerState.Store := fun slot =>
    if slot = storageCtx.slot .instance SacMetadata.assetKey then
      some ⟨SacMetadata.encodeAsset .native, none⟩
    else if slot = storageCtx.slot .instance SacMetadata.metadataKey then
      some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
    else if slot = storageCtx.slot .persistent (SacContractBalance.key poolId) then
      some ⟨SacContractBalance.encode poolInit, some 1000000⟩
    else if slot = storageCtx.slot .persistent (SacContractBalance.key recvId) then
      some ⟨SacContractBalance.encode recvInit, some 1000000⟩
    else if slot = storageCtx.slot .temporary
        (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId)) then
      some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩
    else if slot = storageCtx.slot .persistent (marketCodec.encodeKey hubKey) then
      some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩
    else none
  let initTtl : ContractTtl.State := fun slot =>
    if slot = ttlCtx.slot .persistent (.instance sacId) then
      some ⟨.instance .stellarAsset, some 1000000⟩
    else if slot = ttlCtx.slot .persistent (.instance recvId) then
      some ⟨.instance (.wasm recvWasmHash), some 1000000⟩
    else none
  let grant : Auth.Tree RuntimeVal := .node ⟨sacId, "flash_loan", []⟩ []
  let baseAuth : SourceAccountAuth.State :=
    { source := ownerAcct,
      frames := [⟨poolId, "flash_loan", []⟩],
      trackers := [{ root := grant }],
      invokerTrackers := [] }
  let env : EnvState :=
    { ctx := ctx,
      state :=
        { store := initStore,
          auth := baseAuth.pushFrame ⟨sacId, "flash_loan", []⟩,
          contractTtl := initTtl,
          events := #[],
          signedAuthorization := none } }
  let req : FlashLoanRequest :=
    { hubAsset := hubKey, amount := 10000#i128 }
  let approveCallback : ExceptT HostError (StateM LedgerState.State) RuntimeVal := fun st =>
    match SacAllowance.write ctx.storage ctx.time st.store
        (.contractAddress recvId) (.contractAddress poolId) 10050 1000 with
    | .ok store' => (.ok .void, { st with store := store' })
    | .error e => (.error e, st)
  -- Concrete slot / metadata helpers
  have hDecAssetNative : SacMetadata.decodeAsset (SacMetadata.encodeAsset .native) = .ok .native := by
    simp [SacMetadata.encodeAsset, SacMetadata.decodeAsset, SacMetadata.symbolValue,
      Pure.pure, Except.pure]
  have hDecTextNative : SacMetadata.decodeText (SacMetadata.encodeText (SacMetadata.text .native)) =
      .ok (SacMetadata.text .native) := by
    simp [SacMetadata.encodeText, SacMetadata.decodeText, SacContractBalance.checkField,
      SacMetadata.symbolValue, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have hPoolNeRecv : poolId ≠ recvId := by decide
  have hSlotNePR : storageCtx.slot .persistent (SacContractBalance.key poolId) ≠
      storageCtx.slot .persistent (SacContractBalance.key recvId) := fun h =>
    hPoolNeRecv (SacContractBalance.key_injective (congrArg SorobanLean.Host.Storage.Slot.key h))
  -- Reusable TTL extension lemma whenever instance slot holds `.stellarAsset` with TTL 1000000
  have hExtendLive : ∀ st : LedgerState.State,
      st.contractTtl (ttlCtx.slot .persistent (.instance sacId)) =
        some ⟨.instance .stellarAsset, some 1000000⟩ →
      ∃ st', StellarAsset.extend ctx st = .ok st' ∧
        st'.store = st.store ∧ st'.auth = st.auth ∧
        st'.signedAuthorization = st.signedAuthorization ∧
        st'.contractTtl (ttlCtx.slot .persistent (.instance sacId)) =
          some ⟨.instance .stellarAsset, some 1000000⟩ := by
    intro st hTtl
    let refs := LedgerState.effectiveReferences st.store st.contractTtl
    have hInst : refs (ttlCtx.slot .persistent (.instance sacId)) =
        some ⟨.instance .stellarAsset, some 1000000⟩ := by
      simp only [refs, LedgerState.effectiveReferences, LedgerState.projectReferences,
        ttlCtx, SorobanLean.Host.Storage.Context.slot]
      simpa [ttlCtx, SorobanLean.Host.Storage.Context.slot] using hTtl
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
      rw [ContractTtl.extend_both_spec, hExtInst]; exact hExtCode
    refine ⟨{ st with contractTtl := refs }, ?_, rfl, rfl, rfl, hInst⟩
    have hBoth' : ContractTtl.extendBoth ttlCtx (LedgerState.effectiveReferences st.store st.contractTtl)
        { sequence := 10, maxLiveUntil := 6311999 } sacId 103680 120960 = .ok refs := hBoth
    simp [StellarAsset.extend, LedgerState.Context.contractId, ctx, storageCtx,
      hBoth', Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure]
  -- Reusable balance-read helper for contract `id` when its balance slot holds `val` with TTL 1000000
  have hTokenBalOk : ∀ (e : EnvState) (id : Auth.ContractId) (v : SacContractBalance.BalanceValue),
      e.ctx = ctx →
      SacContractBalance.Fits v.amount →
      e.state.contractTtl (ttlCtx.slot .persistent (.instance sacId)) =
        some ⟨.instance .stellarAsset, some 1000000⟩ →
      e.state.store (storageCtx.slot .persistent (SacContractBalance.key id)) =
        some ⟨SacContractBalance.encode v, some 1000000⟩ →
      ∃ e', HostBridge.tokenBalance e (.contract id) = ok (v.amount, e') ∧
        e'.ctx = ctx ∧ e'.state.store = e.state.store ∧ e'.state.auth = e.state.auth ∧
        e'.state.signedAuthorization = e.state.signedAuthorization ∧
        e'.state.contractTtl (ttlCtx.slot .persistent (.instance sacId)) =
          some ⟨.instance .stellarAsset, some 1000000⟩ := by
    intro e id v hCtx hFits hTtl hSlot
    obtain ⟨live, hExt, hLStore, hLAuth, hLSigned, hLTtl⟩ := hExtendLive e.state hTtl
    have hReadRaw : SacContractBalance.readRaw storageCtx live.store id =
        .ok (some (SacContractBalance.encode v)) := by
      simp [SacContractBalance.readRaw, SacContractBalance.readLedgerSlot,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.valueAt, storageCtx, hLStore, hSlot,
        Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError]
    have hExtBal : SacContractBalance.extend storageCtx ctx.time live.store id = .ok live.store := by
      simp [SacContractBalance.extend, SorobanLean.Host.Storage.extendContractDataTtl,
        SorobanLean.Host.Storage.prepareTtl, SorobanLean.Host.Storage.enforce,
        SorobanLean.Host.Storage.Access.permits, SorobanLean.Host.Storage.TtlEntry.remaining,
        SacContractBalance.balanceThreshold, SacContractBalance.balanceExtension,
        storageCtx, ctx, hLStore, hSlot,
        Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError]
    have hBalRaw : StellarAsset.rawBalance ctx live (.contract id) = .ok (v.amount, live) := by
      have hCb := SacContractBalance.balance_present storageCtx ctx.time live.store live.store id
        (SacContractBalance.encode v) v hReadRaw (SacContractBalance.decode_encode v hFits) hExtBal
      simp [StellarAsset.rawBalance, ctx, hCb, Except.map]
    refine ⟨{ e with state := live }, ?_, hCtx, hLStore, hLAuth, hLSigned, hLTtl⟩
    simp [HostBridge.tokenBalance, HostBridge.liftHost, hCtx, StellarAsset.balance,
      hExt, hBalRaw, Bind.bind, Except.bind, Except.map]
  -- Reusable direct-invoker contract auth helper for `poolId`
  have hPoolInvokerAuth : ∀ st : LedgerState.State,
      st.signedAuthorization = none →
      st.auth.frames = [⟨sacId, "flash_loan", []⟩, ⟨poolId, "flash_loan", []⟩] →
      StellarAsset.authorize st (.contract poolId) (some ctx) = .ok st := by
    intro st hNoS hFr
    have hAuthC : SourceAccountAuth.authorizeContract st.auth poolId .current = .ok st.auth := by
      cases hA : st.auth with
      | mk src fr tr itr =>
        simp only [hA] at hFr
        subst hFr
        simp [SourceAccountAuth.authorizeContract, InvokerAuth.tryAuthorize,
          Auth.Invocation.isContractCall, Auth.creationFrameMarker]
    cases st with
    | mk store auth ttl evs cl del sa =>
      simp only at hNoS hAuthC
      subst hNoS
      simp [StellarAsset.authorize, LedgerState.authorizeAddressOpt,
        StellarAsset.Address.toStrKey, hAuthC, Except.mapError, Except.map]
  -- Reusable SAC metadata helper for stores holding native asset + text
  have hMetaOk : ∀ st : LedgerState.Store,
      st (storageCtx.slot .instance SacMetadata.assetKey) = some ⟨SacMetadata.encodeAsset .native, none⟩ →
      st (storageCtx.slot .instance SacMetadata.metadataKey) = some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩ →
      SacMetadata.asset storageCtx st = .ok .native ∧
      SacMetadata.metadata storageCtx st = .ok (SacMetadata.text .native) := by
    intro st hA hM
    refine ⟨?_, ?_⟩
    · simp [SacMetadata.asset, SacMetadata.read, SorobanLean.Host.Storage.getContractData,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.valueAt, storageCtx, hA, hDecAssetNative,
        Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError]
    · simp [SacMetadata.metadata, SacMetadata.read, SorobanLean.Host.Storage.getContractData,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.valueAt, storageCtx, hM, hDecTextNative,
        Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError]
  -- Reusable `SacContractBalance.read` helper from concrete slot
  have hReadBal : ∀ (st : LedgerState.Store) (id : Auth.ContractId) (v : SacContractBalance.BalanceValue),
      SacContractBalance.Fits v.amount →
      st (storageCtx.slot .persistent (SacContractBalance.key id)) =
        some ⟨SacContractBalance.encode v, some 1000000⟩ →
      SacContractBalance.read storageCtx st id = .ok (some v) := by
    intro st id v hFits hSl
    simp [SacContractBalance.read, SacContractBalance.readRaw, SacContractBalance.readLedgerSlot,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.valueAt, storageCtx, hSl,
      SacContractBalance.decode_encode v hFits,
      Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError, Option.mapM,
      Functor.map, Except.map]
  -- Reusable `SacContractBalance.write` helper preserving TTL 1000000
  have hWriteBal : ∀ (st : LedgerState.Store) (id : Auth.ContractId) (v : SacContractBalance.BalanceValue),
      (∃ old, st (storageCtx.slot .persistent (SacContractBalance.key id)) = some ⟨old, some 1000000⟩) →
      let st' := SorobanLean.Host.Storage.updateSlot st
        (storageCtx.slot .persistent (SacContractBalance.key id))
        (some ⟨SacContractBalance.encode v, some 1000000⟩)
      (Storage.putContractData storageCtx st .persistent (SacContractBalance.key id)
        (SacContractBalance.encode v)).mapError HostError.ofStorageError = .ok st' ∧
      SacContractBalance.extend storageCtx ctx.time st' id = .ok st' := by
    intro st id v ⟨old, hOld⟩ st'
    have hPut : SorobanLean.Host.Storage.putContractData storageCtx st .persistent
        (SacContractBalance.key id) (SacContractBalance.encode v) = .ok st' := by
      simp [SorobanLean.Host.Storage.putContractData, SorobanLean.Host.Storage.enforce,
        SorobanLean.Host.Storage.Access.permits, hOld, storageCtx, st',
        Bind.bind, Except.bind, Pure.pure, Except.pure]
    have hSlot' : st' (storageCtx.slot .persistent (SacContractBalance.key id)) =
        some ⟨SacContractBalance.encode v, some 1000000⟩ := by
      simp [st']
    refine ⟨by simp [hPut, Except.mapError], ?_⟩
    simp [SacContractBalance.extend, SorobanLean.Host.Storage.extendContractDataTtl,
      SorobanLean.Host.Storage.prepareTtl, SorobanLean.Host.Storage.enforce,
      SorobanLean.Host.Storage.Access.permits, SorobanLean.Host.Storage.TtlEntry.remaining,
      SacContractBalance.balanceThreshold, SacContractBalance.balanceExtension,
      storageCtx, ctx, hSlot', Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError]
  have hSacSpendOk : ∀ (st st' : LedgerState.Store) (id : Auth.ContractId)
      (v : SacContractBalance.BalanceValue) (amt : Int) (f : SacContractBalance.IssuerFlag),
      SacContractBalance.read storageCtx st id = .ok (some v) →
      v.authorized = true →
      ¬ (v.amount < amt) →
      SacContractBalance.Fits (v.amount - amt) →
      (Storage.putContractData storageCtx st .persistent (SacContractBalance.key id)
        (SacContractBalance.encode { v with amount := v.amount - amt })).mapError HostError.ofStorageError = .ok st' →
      SacContractBalance.extend storageCtx ctx.time st' id = .ok st' →
      SacContractBalance.spend ctx.storage ctx.time st id amt f = .ok st' := by
    intro st st' id v amt f hRead hAuthTrue hGe hFits hPut hExt
    have hAuth := SacContractBalance.authorized_present storageCtx st id f v hRead
    have hDef : SacContractBalance.spend ctx.storage ctx.time st id amt f =
        ((do unless ← SacContractBalance.authorized storageCtx st id f do throw (.hostError 0 11)) >>= fun _ =>
         do
           match ← SacContractBalance.read storageCtx st id with
           | none => if amt > 0 then throw (.hostError 0 10) else return st
           | some value =>
             if value.amount < amt then throw (.hostError 0 10)
             let updated := value.amount - amt
             if SacContractBalance.Fits updated then
               (do
                 let upd ← (Storage.putContractData storageCtx st .persistent (SacContractBalance.key id)
                   (SacContractBalance.encode { value with amount := updated })).mapError HostError.ofStorageError
                 SacContractBalance.extend storageCtx ctx.time upd id)
             else throw (.hostError 0 12)) := rfl
    rw [hDef]
    rw [hAuthTrue] at hPut
    simp only [hAuth, hAuthTrue, hRead, hGe, hFits, hPut, hExt, ↓reduceIte,
      Bind.bind, Except.bind, Pure.pure, Except.pure]
  have hSacReceiveOk : ∀ (st st' : LedgerState.Store) (id : Auth.ContractId)
      (v : SacContractBalance.BalanceValue) (amt : Int) (f g : SacContractBalance.IssuerFlag),
      SacContractBalance.read storageCtx st id = .ok (some v) →
      v.authorized = true →
      SacContractBalance.Fits (v.amount + amt) →
      (Storage.putContractData storageCtx st .persistent (SacContractBalance.key id)
        (SacContractBalance.encode { v with amount := v.amount + amt })).mapError HostError.ofStorageError = .ok st' →
      SacContractBalance.extend storageCtx ctx.time st' id = .ok st' →
      SacContractBalance.receive ctx.storage ctx.time st id amt f g = .ok st' := by
    intro st st' id v amt f g hRead hAuthTrue hFits hPut hExt
    have hAuth := SacContractBalance.authorized_present storageCtx st id f v hRead
    have hDef : SacContractBalance.receive ctx.storage ctx.time st id amt f g =
        ((do unless ← SacContractBalance.authorized storageCtx st id f do throw (.hostError 0 11)) >>= fun _ =>
         do
           let value ← match ← SacContractBalance.read storageCtx st id with
             | none => (g ()).map fun flag => (⟨0, true, flag⟩ : SacContractBalance.BalanceValue)
             | some value => pure value
           let updated := value.amount + amt
           if SacContractBalance.Fits updated then
             (do
               let upd ← (Storage.putContractData storageCtx st .persistent (SacContractBalance.key id)
                 (SacContractBalance.encode { value with amount := updated })).mapError HostError.ofStorageError
               SacContractBalance.extend storageCtx ctx.time upd id)
           else throw (.hostError 0 12)) := rfl
    rw [hDef]
    rw [hAuthTrue] at hPut
    simp only [hAuth, hAuthTrue, hRead, hFits, hPut, hExt, ↓reduceIte,
      Bind.bind, Except.bind, Pure.pure, Except.pure]
  -- Reusable `StellarAsset.transferEvent` helper between distinct contracts
  have hTransferEvOk : ∀ (st : LedgerState.State) (src dst : Auth.ContractId) (amt : Int),
      src ≠ dst →
      st.store (storageCtx.slot .instance SacMetadata.assetKey) = some ⟨SacMetadata.encodeAsset .native, none⟩ →
      st.store (storageCtx.slot .instance SacMetadata.metadataKey) = some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩ →
      ∃ evs, StellarAsset.transferEvent ctx st (.contract src) (.contract dst) none amt = .ok evs := by
    intro st src dst amt hNe hA hM
    obtain ⟨hAsset, hMeta⟩ := hMetaOk st.store hA hM
    have hAsset' : SacMetadata.asset ctx.storage st.store = .ok .native := hAsset
    have hMeta' : SacMetadata.metadata ctx.storage st.store = .ok (SacMetadata.text .native) := hMeta
    have hNeAddr : (StellarAsset.Address.contract src) ≠ .contract dst := fun h => hNe (by cases h; rfl)
    let topics := [SacMetadata.symbolValue "transfer", (StellarAsset.Address.contract src).value,
      (StellarAsset.Address.contract dst).value]
    let payload := StellarAsset.amountData amt none
    refine ⟨Events.record st.events ctx.contractId (topics ++ [.string (SacMetadata.text .native).name]) payload, ?_⟩
    have hDef : StellarAsset.transferEvent ctx st (.contract src) (.contract dst) none amt =
        (do
          let data := StellarAsset.amountData amt none
          let transfer := ([SacMetadata.symbolValue "transfer", (StellarAsset.Address.contract src).value,
            (StellarAsset.Address.contract dst).value], data)
          let (ts, pl) ←
            if (StellarAsset.Address.contract src) = .contract dst then pure transfer
            else if ← (SacMetadata.asset ctx.storage st.store).bind (fun _ => pure false) then
              pure ([SacMetadata.symbolValue "mint", (StellarAsset.Address.contract dst).value], data)
            else if ← (SacMetadata.asset ctx.storage st.store).bind (fun _ => pure false) then
              pure ([SacMetadata.symbolValue "burn", (StellarAsset.Address.contract src).value], StellarAsset.intValue amt)
            else pure transfer
          let metadata ← SacMetadata.metadata ctx.storage st.store
          return Events.record st.events ctx.contractId (ts ++ [.string metadata.name]) pl) := rfl
    rw [hDef]
    simp only [hNeAddr, ↓reduceIte, Bool.false_eq_true, hAsset', hMeta', Bind.bind, Except.bind,
      Pure.pure, Except.pure, topics, payload]
  -- Step 0: requireAuth ownerAcct
  let auth0 : SourceAccountAuth.State :=
    { (baseAuth.pushFrame ⟨sacId, "flash_loan", []⟩) with
      trackers :=
        [{ root := grant,
           consumed := [[]],
           frames := [{ invocation := ⟨sacId, "flash_loan", []⟩, matched := some [] }] }] }
  have hAuthRun : SourceAccountAuth.authorize (baseAuth.pushFrame ⟨sacId, "flash_loan", []⟩)
      ownerAcct .current = .ok auth0 := by
    simp [auth0, baseAuth, grant, SourceAccountAuth.authorize, SourceAccountAuth.State.pushFrame,
      SourceAccountAuth.consumeFirst, SourceAccountAuth.allowNewRoot,
      SourceAccountAuth.blocksNewRoot, Auth.consumeFirst, Auth.Tracker.push,
      Auth.Tracker.extendMatch, Auth.select, Auth.nearestMatched, Auth.Invocation.withArgs,
      Auth.Tree.invocation]
  let e0 : EnvState := { env with state := { env.state with auth := auth0 } }
  have hAuthOk : HostBridge.requireAuth env (.account ownerAcct) = ok e0 := by
    simp [HostBridge.requireAuth, HostBridge.liftHost, LedgerState.authorizeAddress,
      StellarAsset.Address.toStrKey, env, e0, hAuthRun, Except.mapError, Except.map]
  have hMetaNeAsset : storageCtx.slot .instance SacMetadata.metadataKey ≠
      storageCtx.slot .instance SacMetadata.assetKey := by
    intro h; have hk := congrArg SorobanLean.Host.Storage.Slot.key h
    simp [SorobanLean.Host.Storage.Context.slot, SacMetadata.assetKey, SacMetadata.metadataKey,
      SacMetadata.symbolValue] at hk
  have hPoolNeAsset : storageCtx.slot .persistent (SacContractBalance.key poolId) ≠
      storageCtx.slot .instance SacMetadata.assetKey := by
    intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
  have hPoolNeMeta : storageCtx.slot .persistent (SacContractBalance.key poolId) ≠
      storageCtx.slot .instance SacMetadata.metadataKey := by
    intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
  have hRecvNeAsset : storageCtx.slot .persistent (SacContractBalance.key recvId) ≠
      storageCtx.slot .instance SacMetadata.assetKey := by
    intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
  have hRecvNeMeta : storageCtx.slot .persistent (SacContractBalance.key recvId) ≠
      storageCtx.slot .instance SacMetadata.metadataKey := by
    intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
  have hAllowNeAsset : storageCtx.slot .temporary
      (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId)) ≠
      storageCtx.slot .instance SacMetadata.assetKey := by
    intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
  have hAllowNeMeta : storageCtx.slot .temporary
      (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId)) ≠
      storageCtx.slot .instance SacMetadata.metadataKey := by
    intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
  have hAllowNePool : storageCtx.slot .temporary
      (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId)) ≠
      storageCtx.slot .persistent (SacContractBalance.key poolId) := by
    intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
  have hAllowNeRecv : storageCtx.slot .temporary
      (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId)) ≠
      storageCtx.slot .persistent (SacContractBalance.key recvId) := by
    intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
  have hInitAsset : initStore (storageCtx.slot .instance SacMetadata.assetKey) =
      some ⟨SacMetadata.encodeAsset .native, none⟩ := by simp [initStore]
  have hInitMeta : initStore (storageCtx.slot .instance SacMetadata.metadataKey) =
      some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩ := by
    simp [initStore, hMetaNeAsset]
  have hInitPool : initStore (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
      some ⟨SacContractBalance.encode poolInit, some 1000000⟩ := by
    simp [initStore, hPoolNeAsset, hPoolNeMeta]
  have hInitRecv : initStore (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
      some ⟨SacContractBalance.encode recvInit, some 1000000⟩ := by
    simp [initStore, hRecvNeAsset, hRecvNeMeta, hSlotNePR.symm]
  have hInitAllow : initStore (storageCtx.slot .temporary
      (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))) =
      some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
    simp [initStore, hAllowNeAsset, hAllowNeMeta, hAllowNePool, hAllowNeRecv]
  have hInitTtl : initTtl (ttlCtx.slot .persistent (.instance sacId)) =
      some ⟨.instance .stellarAsset, some 1000000⟩ := by simp [initTtl]
  have hTtlRecvNeSac : ttlCtx.slot .persistent (.instance recvId) ≠
      ttlCtx.slot .persistent (.instance sacId) := by
    intro h
    have hk := congrArg SorobanLean.Host.Storage.Slot.key h
    simp [ttlCtx, SorobanLean.Host.Storage.Context.slot] at hk
    exact absurd hk (by decide)
  have hInitTtlRecv : initTtl (ttlCtx.slot .persistent (.instance recvId)) =
      some ⟨.instance (.wasm recvWasmHash), some 1000000⟩ := by
    simp only [initTtl, hTtlRecvNeSac, ↓reduceIte]
  have hRecvWasmOk : requireWasmReceiver e0 poolId recvId = ok () := by
    refine requireWasmReceiver_ok hPoolNeRecv.symm ⟨recvWasmHash, ?_⟩
    have hLookup := AddressExecutable.lookup_contract_executable
      (fun _ => .ok false) ttlCtx initTtl recvId (.wasm recvWasmHash)
      (by simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, ttlCtx])
      (by simp [SorobanLean.Host.Storage.valueAt, ContractTtl.slot, ttlCtx,
        SorobanLean.Host.Storage.Context.slot] at hInitTtlRecv ⊢; exact ⟨_, hInitTtlRecv, rfl⟩)
    exact hLookup
  have hInitMkt : initStore (storageCtx.slot .persistent (marketCodec.encodeKey hubKey)) =
      some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩ := by
    have hNeP : storageCtx.slot .persistent (marketCodec.encodeKey hubKey) ≠
        storageCtx.slot .persistent (SacContractBalance.key poolId) := fun h =>
      marketKey_ne_sacBalanceKey hubKey poolId (congrArg SorobanLean.Host.Storage.Slot.key h)
    have hNeR : storageCtx.slot .persistent (marketCodec.encodeKey hubKey) ≠
        storageCtx.slot .persistent (SacContractBalance.key recvId) := fun h =>
      marketKey_ne_sacBalanceKey hubKey recvId (congrArg SorobanLean.Host.Storage.Slot.key h)
    have hNeA : storageCtx.slot .persistent (marketCodec.encodeKey hubKey) ≠
        storageCtx.slot .instance SacMetadata.assetKey := by
      intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
    have hNeM : storageCtx.slot .persistent (marketCodec.encodeKey hubKey) ≠
        storageCtx.slot .instance SacMetadata.metadataKey := by
      intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
    have hNeAl : storageCtx.slot .persistent (marketCodec.encodeKey hubKey) ≠
        storageCtx.slot .temporary
          (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId)) := by
      intro h; have hd := congrArg SorobanLean.Host.Storage.Slot.durability h; cases hd
    simp [initStore, hNeA, hNeM, hNeP, hNeR, hNeAl]
  have hPreGet : HostBridge.storageGet env .persistent marketCodec hubKey =
      ok (some (PoolAeneas.Proofs.snapOf cache)) := by
    have hRt := marketCodec_roundtrip (PoolAeneas.Proofs.snapOf cache) (by
      simp [PoolAeneas.Proofs.snapOf, cache, hubKey])
    simp [HostBridge.storageGet, Storage.get, Storage.has,
      SorobanLean.Host.Storage.hasContractData, SorobanLean.Host.Storage.getContractData,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.valueAt, env, ctx, storageCtx, hInitMkt, hRt,
      Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError, Except.map]
  -- Step 1: pre-balance read (`50000`)
  obtain ⟨e1, hBal0Ok, hE1Ctx, hE1Store, hE1Auth, hE1Signed, hE1Ttl⟩ :=
    hTokenBalOk e0 poolId poolInit rfl (by decide) hInitTtl hInitPool
  -- Step 2: `IScalar.tryMkOpt .I128 50000` & `ops.flash.terms () 10000 50 50000`
  have hTry50000 : IScalar.tryMkOpt .I128 50000 = some 50000#i128 := by decide
  have hTermsSpec := PoolAeneas.Proofs.terms_spec () 10000#i128 50#u32 50000#i128
    (by decide) (by decide) (by decide) (by decide)
  obtain ⟨terms, hTermsOk, hHalf, hHalfSpec, hFeeEq, _, _, _, hTotEq, hOutEq, hRepEq, _⟩ :=
    PoolAeneas.Proofs.spec_imp_eq_ok hTermsSpec
  have h50 : hHalf = 50 := by
    unfold FixedPoint.HalfUpSpec.IsHalfUp at hHalfSpec
    have h1 : (10000#i128).val = 10000 := by decide
    have h2 : (50#u32).val = 50 := by decide
    rw [h1, h2] at hHalfSpec; omega
  have hFee50 : terms.fee.val = 50 := by
    have h2 : (50#u32).val = 50 := by decide
    rw [hFeeEq, h50, h2]; decide
  have hTot10050 : terms.total_repayment.val = 10050 := by
    have h1 : (10000#i128).val = 10000 := by decide
    rw [hTotEq, h1, hFee50]; norm_num
  have hOut40000 : terms.balance_after_payout.val = 40000 := by
    have h1 : (10000#i128).val = 10000 := by decide
    have h2 : (50000#i128).val = 50000 := by decide
    rw [hOutEq, h1, h2]; norm_num
  have hRep50050 : terms.balance_after_repayment.val = 50050 := by
    have h2 : (50000#i128).val = 50000 := by decide
    rw [hRepEq, h2, hFee50]; norm_num
  -- Step 3: Payout `sacTransfer e1 poolId recvId 10000`
  have hPayStep : ∃ e2,
      HostBridge.sacTransfer e1 (.contract poolId) (.contract recvId) 10000 = ok e2 ∧
      e2.ctx = ctx ∧ e2.state.auth = e1.state.auth ∧
      e2.state.signedAuthorization = none ∧
      e2.state.contractTtl (ttlCtx.slot .persistent (.instance sacId)) =
        some ⟨.instance .stellarAsset, some 1000000⟩ ∧
      e2.state.store (storageCtx.slot .instance SacMetadata.assetKey) =
        some ⟨SacMetadata.encodeAsset .native, none⟩ ∧
      e2.state.store (storageCtx.slot .instance SacMetadata.metadataKey) =
        some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩ ∧
      e2.state.store (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        some ⟨SacContractBalance.encode ⟨40000, true, false⟩, some 1000000⟩ ∧
      e2.state.store (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
        some ⟨SacContractBalance.encode ⟨10100, true, false⟩, some 1000000⟩ ∧
      e2.state.store (storageCtx.slot .temporary
        (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))) =
        some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
    have hAuthPool := hPoolInvokerAuth e1.state hE1Signed (by rw [hE1Auth]; rfl)
    obtain ⟨live, hExt, hLStore, hLAuth, hLSigned, hLTtl⟩ := hExtendLive e1.state hE1Ttl
    have hLStoreInit : live.store = initStore := hLStore.trans hE1Store
    have hReadP := hReadBal live.store poolId poolInit (by decide) (by rw [hLStoreInit]; exact hInitPool)
    obtain ⟨hPut1, hExt1⟩ := hWriteBal live.store poolId ⟨40000, true, false⟩
      ⟨SacContractBalance.encode poolInit, by rw [hLStoreInit]; exact hInitPool⟩
    let st1 := SorobanLean.Host.Storage.updateSlot live.store
      (storageCtx.slot .persistent (SacContractBalance.key poolId))
      (some ⟨SacContractBalance.encode ⟨40000, true, false⟩, some 1000000⟩)
    have hSpendOk : StellarAsset.spend ctx live (.contract poolId) 10000 =
        .ok { live with store := st1 } := by
      have hSp : ∀ f, SacContractBalance.spend ctx.storage ctx.time live.store poolId 10000 f = .ok st1 :=
        fun f => hSacSpendOk live.store st1 poolId poolInit 10000 f hReadP rfl (by decide) (by decide) hPut1 hExt1
      simp [StellarAsset.spend, hSp, Except.map]
    have hSt1Recv : st1 (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
        some ⟨SacContractBalance.encode recvInit, some 1000000⟩ := by
      simp [st1, SorobanLean.Host.Storage.updateSlot, hSlotNePR.symm, hLStoreInit, hInitRecv]
    have hReadR1 := hReadBal st1 recvId recvInit (by decide) hSt1Recv
    obtain ⟨hPut2, hExt2⟩ := hWriteBal st1 recvId ⟨10100, true, false⟩
      ⟨SacContractBalance.encode recvInit, hSt1Recv⟩
    let st2 := SorobanLean.Host.Storage.updateSlot st1
      (storageCtx.slot .persistent (SacContractBalance.key recvId))
      (some ⟨SacContractBalance.encode ⟨10100, true, false⟩, some 1000000⟩)
    have hRecOk : StellarAsset.receive ctx { live with store := st1 } (.contract recvId) 10000 =
        .ok { live with store := st2 } := by
      have hRc : ∀ f g, SacContractBalance.receive ctx.storage ctx.time st1 recvId 10000 f g = .ok st2 :=
        fun f g => hSacReceiveOk st1 st2 recvId recvInit 10000 f g hReadR1 rfl (by decide) hPut2 hExt2
      simp [StellarAsset.receive, hRc, Except.map]
    have hSt2Asset : st2 (storageCtx.slot .instance SacMetadata.assetKey) =
        some ⟨SacMetadata.encodeAsset .native, none⟩ := by
      simp [st2, st1, SorobanLean.Host.Storage.updateSlot, hRecvNeAsset.symm, hPoolNeAsset.symm,
        hLStoreInit, hInitAsset]
    have hSt2Meta : st2 (storageCtx.slot .instance SacMetadata.metadataKey) =
        some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩ := by
      simp [st2, st1, SorobanLean.Host.Storage.updateSlot, hRecvNeMeta.symm, hPoolNeMeta.symm,
        hLStoreInit, hInitMeta]
    have hSt2Pool : st2 (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        some ⟨SacContractBalance.encode ⟨40000, true, false⟩, some 1000000⟩ := by
      simp [st2, st1, SorobanLean.Host.Storage.updateSlot, hSlotNePR]
    have hSt2Recv : st2 (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
        some ⟨SacContractBalance.encode ⟨10100, true, false⟩, some 1000000⟩ := by
      simp [st2]
    have hSt2Allow : st2 (storageCtx.slot .temporary
        (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))) =
        some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
      simp [st2, st1, SorobanLean.Host.Storage.updateSlot, hAllowNeRecv, hAllowNePool,
        hLStoreInit, hInitAllow]
    obtain ⟨evs, hEv⟩ := hTransferEvOk { live with store := st2 } poolId recvId 10000
      hPoolNeRecv hSt2Asset hSt2Meta
    have hTr := StellarAsset.transfer_effect ctx e1.state e1.state live
      { live with store := st1 } { live with store := st2 }
      (.contract poolId) (.contract recvId) none 10000 evs
      (by decide) hAuthPool hExt hSpendOk hRecOk hEv
    refine ⟨{ e1 with state := { live with store := st2, events := evs } }, ?_,
      hE1Ctx, hLAuth, by rw [hLSigned, hE1Signed], hLTtl,
      hSt2Asset, hSt2Meta, hSt2Pool, hSt2Recv, hSt2Allow⟩
    unfold HostBridge.sacTransfer HostBridge.liftHost
    rw [hE1Ctx, hTr]
    rfl
  obtain ⟨e2, hPayOk, hE2Ctx, hE2Auth, hE2Signed, hE2Ttl, hE2Asset, hE2Meta,
    hE2Pool, hE2Recv, hE2Allow⟩ := hPayStep
  -- Step 4: Post-payout balance read (`40000`)
  obtain ⟨e3, hBal1Ok, hE3Ctx, hE3Store, hE3Auth, hE3Signed, hE3Ttl⟩ :=
    hTokenBalOk e2 poolId ⟨40000, true, false⟩ hE2Ctx (by decide) hE2Ttl hE2Pool
  -- Step 5: Invoke receiver callback (`approveCallback` writes allowance `10050`, liveUntil `1000`)
  have hCbStep : ∃ e4,
      HostBridge.invokeContract e3 recvId "execute_flash_loan" [] approveCallback = ok (.void, e4) ∧
      e4.ctx = ctx ∧
      e4.state.auth.frames = [⟨sacId, "flash_loan", []⟩, ⟨poolId, "flash_loan", []⟩] ∧
      e4.state.signedAuthorization = none ∧
      e4.state.contractTtl (ttlCtx.slot .persistent (.instance sacId)) =
        some ⟨.instance .stellarAsset, some 1000000⟩ ∧
      e4.state.store (storageCtx.slot .instance SacMetadata.assetKey) =
        some ⟨SacMetadata.encodeAsset .native, none⟩ ∧
      e4.state.store (storageCtx.slot .instance SacMetadata.metadataKey) =
        some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩ ∧
      e4.state.store (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        some ⟨SacContractBalance.encode ⟨40000, true, false⟩, some 1000000⟩ ∧
      e4.state.store (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
        some ⟨SacContractBalance.encode ⟨10100, true, false⟩, some 1000000⟩ ∧
      e4.state.store (storageCtx.slot .persistent (marketCodec.encodeKey hubKey)) =
        some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩ ∧
      SacAllowance.readEntry storageCtx e4.state.store
        (.contractAddress recvId) (.contractAddress poolId) = .ok (some ⟨10050, 1000⟩) ∧
      e4.state.store (storageCtx.slot .temporary
        (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))) =
        some ⟨SacAllowance.encode ⟨10050, 1000⟩, some 1000⟩ := by
    have hE3Frames : e3.state.auth.frames = [⟨sacId, "flash_loan", []⟩, ⟨poolId, "flash_loan", []⟩] := by
      rw [hE3Auth, hE2Auth, hE1Auth]; rfl
    have hNoReentry : LedgerState.checkReentry .prohibited e3.state.activeFrames recvId = .ok () := by
      have hAct : e3.state.activeFrames = [⟨sacId, "flash_loan", []⟩, ⟨poolId, "flash_loan", []⟩] := by
        simp [LedgerState.State.activeFrames, hE3Signed, hE2Signed, hE3Frames]
      rw [hAct]
      decide
    have hReadZero : SacAllowance.readEntry storageCtx e3.state.store
        (.contractAddress recvId) (.contractAddress poolId) = .ok (some ⟨0, 1000⟩) := by
      have hFits0 : SacContractBalance.Fits 0 := by decide
      simp [SacAllowance.readEntry, SacContractBalance.readLedgerSlot,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.valueAt, storageCtx, hE3Store, hE2Allow,
        SacAllowance.decode_encode ⟨0, 1000⟩ hFits0,
        Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError, Option.mapM,
        Functor.map, Except.map]
    let allowVal : SacAllowance.AllowanceValue := ⟨10050, 1000⟩
    let allowSlot := storageCtx.slot .temporary
      (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))
    let stAllow := SorobanLean.Host.Storage.updateSlot e3.state.store allowSlot
      (some ⟨SacAllowance.encode allowVal, some 1000⟩)
    have hPutAllow : SorobanLean.Host.Storage.putContractData storageCtx e3.state.store .temporary
        (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))
        (SacAllowance.encode allowVal) = .ok stAllow := by
      simp [SorobanLean.Host.Storage.putContractData, SorobanLean.Host.Storage.enforce,
        SorobanLean.Host.Storage.Access.permits, hE3Store, hE2Allow, storageCtx, stAllow, allowSlot,
        Bind.bind, Except.bind, Pure.pure, Except.pure]
    have hWriteOk : SacAllowance.write storageCtx ctx.time e3.state.store
        (.contractAddress recvId) (.contractAddress poolId) 10050 1000 = .ok stAllow := by
      have hFits : SacContractBalance.Fits 10050 := by decide
      simp [SacAllowance.write, hReadZero, hFits, hPutAllow,
        ctx, allowVal, Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure]
    have hAtAllow : stAllow allowSlot = some ⟨SacAllowance.encode allowVal, some 1000⟩ := by
      simp [stAllow]
    have hAllowRead' : SacAllowance.readEntry storageCtx stAllow
        (.contractAddress recvId) (.contractAddress poolId) = .ok (some allowVal) := by
      have hFits : SacContractBalance.Fits allowVal.amount := by decide
      simp [SacAllowance.readEntry, SacContractBalance.readLedgerSlot,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.valueAt, storageCtx, allowSlot, hAtAllow,
        SacAllowance.decode_encode allowVal hFits,
        Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError, Option.mapM,
        Functor.map, Except.map]
    have hPresNonTemp : ∀ slot, slot.durability ≠ .temporary → stAllow slot = e3.state.store slot := by
      intro slot hNT
      have hNe : slot ≠ allowSlot := fun h => hNT (by rw [h]; rfl)
      simp [stAllow, SorobanLean.Host.Storage.updateSlot, hNe]
    have hMktE3 : e3.state.store (storageCtx.slot .persistent (marketCodec.encodeKey hubKey)) =
        some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩ := by
      have hS2 := HostBridge.sacTransfer_preserves_persistent_other_slots hPayOk
        (storageCtx.slot .persistent (marketCodec.encodeKey hubKey))
        (by simp [SorobanLean.Host.Storage.Context.slot]) (by
          intro addr; rw [hE1Ctx]; exact fun h =>
            marketKey_ne_sacBalanceKey hubKey addr (congrArg SorobanLean.Host.Storage.Slot.key h))
      rw [hE3Store, hS2, hE1Store]
      exact hInitMkt
    let pushed := LedgerState.pushAuthFrame ⟨recvId, "execute_flash_loan", []⟩ e3.state
    let e4 : EnvState := { e3 with state := LedgerState.popAuthFrame { pushed with store := stAllow } }
    have hInvokeOk : HostBridge.invokeContract e3 recvId "execute_flash_loan" [] approveCallback =
        ok (.void, e4) := by
      simp [HostBridge.invokeContract, HostBridge.liftHost, LedgerState.call, hNoReentry,
        approveCallback, ExceptT.run, pushed, LedgerState.pushAuthFrame, ctx, hWriteOk, e4, Except.map]
    have hE4Frames : e4.state.auth.frames = [⟨sacId, "flash_loan", []⟩, ⟨poolId, "flash_loan", []⟩] := by
      simp [e4, pushed, LedgerState.popAuthFrame, LedgerState.pushAuthFrame,
        SourceAccountAuth.State.popFrame, SourceAccountAuth.State.pushFrame, hE3Frames]
    have hE4Signed : e4.state.signedAuthorization = none := by
      simp [e4, pushed, LedgerState.popAuthFrame, LedgerState.pushAuthFrame, hE3Signed, hE2Signed]
    refine ⟨e4, hInvokeOk, hE3Ctx, hE4Frames, hE4Signed, hE3Ttl,
      by rw [show e4.state.store = stAllow from rfl,
          hPresNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot]), hE3Store]; exact hE2Asset,
      by rw [show e4.state.store = stAllow from rfl,
          hPresNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot]), hE3Store]; exact hE2Meta,
      by rw [show e4.state.store = stAllow from rfl,
          hPresNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot]), hE3Store]; exact hE2Pool,
      by rw [show e4.state.store = stAllow from rfl,
          hPresNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot]), hE3Store]; exact hE2Recv,
      by rw [show e4.state.store = stAllow from rfl,
          hPresNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])]; exact hMktE3,
      hAllowRead', hAtAllow⟩
  obtain ⟨e4, hCbOk, hE4Ctx, hE4Frames, hE4Signed, hE4Ttl, hE4Asset, hE4Meta,
    hE4Pool, hE4Recv, hE4Mkt, hE4Allow, hE4AllowSlot⟩ := hCbStep
  -- Step 6: Post-callback balance read (`40000`, unchanged)
  obtain ⟨e5, hBal2Ok, hE5Ctx, hE5Store, hE5Auth, hE5Signed, hE5Ttl⟩ :=
    hTokenBalOk e4 poolId ⟨40000, true, false⟩ hE4Ctx (by decide) hE4Ttl hE4Pool
  -- Step 7: Allowance check (`10050 ≥ 10050`)
  have hAllowStep : ∃ e6,
      HostBridge.tokenAllowance e5 (.contract recvId) (.contract poolId) = ok (10050, e6) ∧
      e6.ctx = ctx ∧ e6.state.store = e5.state.store ∧ e6.state.auth = e5.state.auth ∧
      e6.state.signedAuthorization = none ∧
      e6.state.contractTtl (ttlCtx.slot .persistent (.instance sacId)) =
        some ⟨.instance .stellarAsset, some 1000000⟩ := by
    obtain ⟨live, hExt, hLStore, hLAuth, hLSigned, hLTtl⟩ := hExtendLive e5.state hE5Ttl
    have hAllowRead := SacAllowance.read_live storageCtx ctx.time live.store
      (.contractAddress recvId) (.contractAddress poolId) ⟨10050, 1000⟩
      (by rw [hLStore, hE5Store]; exact hE4Allow) (by decide)
    have hAl := StellarAsset.allowance_effect ctx e5.state live (.contract recvId) (.contract poolId)
      10050 hExt hAllowRead
    refine ⟨{ e5 with state := live }, ?_, hE5Ctx, hLStore, hLAuth,
      by rw [hLSigned, hE5Signed, hE4Signed], hLTtl⟩
    simp [HostBridge.tokenAllowance, HostBridge.liftHost, hE5Ctx, hAl, Except.map]
  obtain ⟨e6, hAllowOk, hE6Ctx, hE6Store, hE6Auth, hE6Signed, hE6Ttl⟩ := hAllowStep
  -- Step 8: Pull repayment `tokenTransferFrom e6 poolId recvId poolId 10050`
  have hPullStep : ∃ e7,
      HostBridge.tokenTransferFrom e6 (.contract poolId) (.contract recvId) (.contract poolId) 10050 = ok e7 ∧
      e7.ctx = ctx ∧
      e7.state.contractTtl (ttlCtx.slot .persistent (.instance sacId)) =
        some ⟨.instance .stellarAsset, some 1000000⟩ ∧
      e7.state.store (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        some ⟨SacContractBalance.encode ⟨50050, true, false⟩, some 1000000⟩ ∧
      e7.state.store (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
        some ⟨SacContractBalance.encode ⟨50, true, false⟩, some 1000000⟩ := by
    have hAuthPool := hPoolInvokerAuth e6.state hE6Signed (by rw [hE6Auth, hE5Auth]; exact hE4Frames)
    obtain ⟨live, hExt, hLStore, _, _, hLTtl⟩ := hExtendLive e6.state hE6Ttl
    have hLStoreE4 : live.store = e4.state.store := hLStore.trans (hE6Store.trans hE5Store)
    let allowSlot := storageCtx.slot .temporary
      (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))
    let stDed := SorobanLean.Host.Storage.updateSlot live.store allowSlot
      (some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩)
    have hReadLiveAllow : SacAllowance.readEntry storageCtx live.store
        (.contractAddress recvId) (.contractAddress poolId) = .ok (some ⟨10050, 1000⟩) := by
      rw [hLStoreE4]; exact hE4Allow
    have hLiveAllowSlot : live.store allowSlot =
        some ⟨SacAllowance.encode ⟨10050, 1000⟩, some 1000⟩ := by
      rw [hLStoreE4]; exact hE4AllowSlot
    have hPutZero : SorobanLean.Host.Storage.putContractData storageCtx live.store .temporary
        (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))
        (SacAllowance.encode ⟨0, 1000⟩) = .ok stDed := by
      simp [SorobanLean.Host.Storage.putContractData, SorobanLean.Host.Storage.enforce,
        SorobanLean.Host.Storage.Access.permits, hLiveAllowSlot, storageCtx, stDed, allowSlot,
        Bind.bind, Except.bind, Pure.pure, Except.pure]
    have hSpendAllow : SacAllowance.spend storageCtx ctx.time live.store
        (.contractAddress recvId) (.contractAddress poolId) 10050 = .ok stDed := by
      have hFits0 : SacContractBalance.Fits 0 := by decide
      simp [SacAllowance.spend, SacAllowance.available, SacAllowance.write, hReadLiveAllow,
        hFits0, hPutZero, ctx, Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure]
    have hStDedNonTemp : ∀ slot, slot.durability ≠ .temporary → stDed slot = e4.state.store slot := by
      intro slot hNT
      have hNe : slot ≠ allowSlot := fun h => hNT (by rw [h]; rfl)
      simp [stDed, SorobanLean.Host.Storage.updateSlot, hNe, hLStoreE4]
    have hStDedRecv : stDed (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
        some ⟨SacContractBalance.encode ⟨10100, true, false⟩, some 1000000⟩ := by
      rw [hStDedNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])]; exact hE4Recv
    have hStDedPool : stDed (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        some ⟨SacContractBalance.encode ⟨40000, true, false⟩, some 1000000⟩ := by
      rw [hStDedNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])]; exact hE4Pool
    have hReadR := hReadBal stDed recvId ⟨10100, true, false⟩ (by decide) hStDedRecv
    obtain ⟨hPut1, hExt1⟩ := hWriteBal stDed recvId ⟨50, true, false⟩
      ⟨SacContractBalance.encode ⟨10100, true, false⟩, hStDedRecv⟩
    let st1 := SorobanLean.Host.Storage.updateSlot stDed
      (storageCtx.slot .persistent (SacContractBalance.key recvId))
      (some ⟨SacContractBalance.encode ⟨50, true, false⟩, some 1000000⟩)
    have hSpendOk : StellarAsset.spend ctx { live with store := stDed } (.contract recvId) 10050 =
        .ok { live with store := st1 } := by
      have hSp : ∀ f, SacContractBalance.spend ctx.storage ctx.time stDed recvId 10050 f = .ok st1 :=
        fun f => hSacSpendOk stDed st1 recvId ⟨10100, true, false⟩ 10050 f hReadR rfl (by decide) (by decide) hPut1 hExt1
      simp [StellarAsset.spend, hSp, Except.map]
    have hSt1Pool : st1 (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        some ⟨SacContractBalance.encode ⟨40000, true, false⟩, some 1000000⟩ := by
      simp [st1, SorobanLean.Host.Storage.updateSlot, hSlotNePR, hStDedPool]
    have hReadP1 := hReadBal st1 poolId ⟨40000, true, false⟩ (by decide) hSt1Pool
    obtain ⟨hPut2, hExt2⟩ := hWriteBal st1 poolId ⟨50050, true, false⟩
      ⟨SacContractBalance.encode ⟨40000, true, false⟩, hSt1Pool⟩
    let st2 := SorobanLean.Host.Storage.updateSlot st1
      (storageCtx.slot .persistent (SacContractBalance.key poolId))
      (some ⟨SacContractBalance.encode ⟨50050, true, false⟩, some 1000000⟩)
    have hRecOk : StellarAsset.receive ctx { live with store := st1 } (.contract poolId) 10050 =
        .ok { live with store := st2 } := by
      have hRc : ∀ f g, SacContractBalance.receive ctx.storage ctx.time st1 poolId 10050 f g = .ok st2 :=
        fun f g => hSacReceiveOk st1 st2 poolId ⟨40000, true, false⟩ 10050 f g hReadP1 rfl (by decide) hPut2 hExt2
      simp [StellarAsset.receive, hRc, Except.map]
    have hSt2Asset : st2 (storageCtx.slot .instance SacMetadata.assetKey) =
        some ⟨SacMetadata.encodeAsset .native, none⟩ := by
      simp only [st2, st1, SorobanLean.Host.Storage.updateSlot, hPoolNeAsset.symm, hRecvNeAsset.symm,
        ↓reduceIte]
      rw [hStDedNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])]
      exact hE4Asset
    have hSt2Meta : st2 (storageCtx.slot .instance SacMetadata.metadataKey) =
        some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩ := by
      simp only [st2, st1, SorobanLean.Host.Storage.updateSlot, hPoolNeMeta.symm, hRecvNeMeta.symm,
        ↓reduceIte]
      rw [hStDedNonTemp _ (by simp [SorobanLean.Host.Storage.Context.slot])]
      exact hE4Meta
    have hSt2Pool : st2 (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        some ⟨SacContractBalance.encode ⟨50050, true, false⟩, some 1000000⟩ := by
      simp [st2]
    have hSt2Recv : st2 (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
        some ⟨SacContractBalance.encode ⟨50, true, false⟩, some 1000000⟩ := by
      simp [st2, st1, SorobanLean.Host.Storage.updateSlot, hSlotNePR.symm]
    obtain ⟨evs, hEv⟩ := hTransferEvOk { live with store := st2 } recvId poolId 10050
      hPoolNeRecv.symm hSt2Asset hSt2Meta
    have hTrF := StellarAsset.transfer_from_effect ctx e6.state e6.state live
      { live with store := st1 } { live with store := st2 }
      (.contract poolId) (.contract recvId) (.contract poolId) 10050 stDed evs
      (by decide) hAuthPool hExt hSpendAllow hSpendOk hRecOk hEv
    refine ⟨{ e6 with state := { live with store := st2, events := evs } }, ?_,
      hE6Ctx, hLTtl, hSt2Pool, hSt2Recv⟩
    unfold HostBridge.tokenTransferFrom HostBridge.liftHost
    rw [hE6Ctx, hTrF]
    rfl
  obtain ⟨e7, hPullOk, hE7Ctx, hE7Ttl, hE7Pool, hE7Recv⟩ := hPullStep
  -- Step 9: Post-repayment balance read (`50050`)
  obtain ⟨e8, hBal3Ok, hE8Ctx, hE8Store, _, _, _⟩ :=
    hTokenBalOk e7 poolId ⟨50050, true, false⟩ hE7Ctx (by decide) hE7Ttl hE7Pool
  -- Step 10: `ops.flash.finalize () cache terms.fee`
  have hFeeEq50 : terms.fee = 50#i128 := IScalar.eq_of_val_eq (by rw [hFee50]; decide)
  have hCacheShares : PoolAeneas.Proofs.SharesInv cache := by
    unfold PoolAeneas.Proofs.SharesInv
    have h1 : (0#i128).val = 0 := by decide
    have h2 : (50000#i128).val = 50000 := by decide
    simp only [cache, h1, h2]; omega
  have hCacheSi : cache.supply_index.val = 10^27 := by decide
  have hCacheBi : cache.borrow_index.val = 10^27 := by decide
  have hCacheDec : cache.params.asset_decimals.val = 7 := by decide
  have hCacheCash : cache.cash.val = 50000 := by decide
  have hCacheSup : cache.supplied.val = 50000 := by decide
  have hCacheBor : cache.borrowed.val = 0 := by decide
  have hBookSpec : ∃ cBooked, ops.flash.book_fee cache terms.fee = ok cBooked ∧
      cBooked.cash.val = 50050 ∧
      cBooked.supplied.val = 50000 + 50 * 10^20 ∧
      cBooked.borrowed = cache.borrowed ∧
      cBooked.supply_index = cache.supply_index ∧
      cBooked.borrow_index = cache.borrow_index ∧
      cBooked.hub_asset = hubKey := by
    rw [hFeeEq50]
    unfold ops.flash.book_fee
    simp only [market_cache.Cache.impl.env, market_cache.Cache.impl.params, bind_ok]
    have hPfSpec := PoolAeneas.Proofs.from_asset_spec () 50#i128 cache.params.asset_decimals
      (by omega) ⟨by rw [hCacheDec]; decide, by rw [hCacheDec]; decide⟩
    obtain ⟨pf, hPfOk, hPfVal⟩ := PoolAeneas.Proofs.spec_imp_eq_ok hPfSpec
    have hPfEq : pf.val = 50 * 10^20 := by
      have h50v : (50#i128).val = 50 := by decide
      rw [hPfVal, h50v, hCacheDec]
    have hAddSpec := PoolAeneas.Proofs.add_protocol_revenue_spec cache pf hCacheShares
      (by omega) (by omega)
    obtain ⟨c1, hC1Ok, _, _, hNz⟩ := PoolAeneas.Proofs.spec_imp_eq_ok hAddSpec
    obtain ⟨s, _, hSq, _, hSup1, hC1Eq⟩ := hNz (by omega)
    have hFloor : FixedPoint.Spec.IsFloor (pf.val * 10^27) cache.supply_index.val (50 * 10^20) := by
      unfold FixedPoint.Spec.IsFloor
      rw [hPfEq, hCacheSi]; decide
    have hsVal : s = 50 * 10^20 := by
      have := hSq (50 * 10^20) hFloor
      rw [hCacheSup] at this; omega
    have hCredOk : ∃ c2, market_cache.cash.Cache.credit_cash c1 50#i128 = ok c2 :=
      (PoolAeneas.Proofs.credit_cash_spec c1 50#i128).1.mpr
        ⟨by decide, by rw [show c1.cash = cache.cash by rw [hC1Eq], hCacheCash]; decide⟩
    obtain ⟨c2, hC2Ok⟩ := hCredOk
    obtain ⟨hC2Cash, hC2Eq⟩ := (PoolAeneas.Proofs.credit_cash_spec c1 50#i128).2 c2 hC2Ok
    refine ⟨c2, by rw [hPfOk, bind_ok, hC1Ok, bind_ok, hC2Ok], ?_, ?_, ?_, ?_, ?_, ?_⟩
    · rw [hC2Cash, show c1.cash = cache.cash by rw [hC1Eq], hCacheCash]; norm_num
    · rw [show c2.supplied = c1.supplied by rw [hC2Eq], hSup1, hCacheSup, hsVal]
    · rw [hC2Eq, hC1Eq]
    · rw [hC2Eq, hC1Eq]
    · rw [hC2Eq, hC1Eq]
    · rw [hC2Eq, hC1Eq]
  obtain ⟨cBooked, hBookOk, hBookedCash, hBookedSup, hBookedBor, hBookedSi, hBookedBi, hBookedHub⟩ :=
    hBookSpec
  have hCeilOk : ∃ u, guards.require_within_entry_ceiling () cBooked = ok u := by
    rw [PoolAeneas.Proofs.require_within_entry_ceiling_spec () cBooked (by omega)
      (by rw [hBookedSi]; omega) (by rw [hBookedBor]; omega) (by rw [hBookedBi]; omega)]
    refine ⟨?_, ?_⟩
    · unfold PoolAeneas.Proofs.EntryFits PoolAeneas.Proofs.MaxMarketEntry
      rw [hBookedSup, hBookedSi, hCacheSi]
      refine ⟨by norm_num, 50000 + 50 * 10^20, ?_, by norm_num⟩
      unfold FixedPoint.HalfUpSpec.IsHalfUp; norm_num
    · unfold PoolAeneas.Proofs.EntryFits PoolAeneas.Proofs.MaxMarketEntry
      rw [hBookedBor, hCacheBor, hBookedBi, hCacheBi]
      refine ⟨by norm_num, 0, ?_, by norm_num⟩
      unfold FixedPoint.HalfUpSpec.IsHalfUp; norm_num
  obtain ⟨_, hCeil⟩ := hCeilOk
  have hFinalizeOk : ops.flash.finalize () cache terms.fee = ok cBooked := by
    simp [ops.flash.finalize, hBookOk, hCeil, PoolAeneas.Proofs.commit_eq,
      events.emit_market_state, bind_ok]
  -- Step 11: `storageSet` + `emitEvent`
  let snap := PoolAeneas.Proofs.snapOf cBooked
  have hSnapOk : market_cache.report.Cache.snapshot cBooked = ok snap := snapshot_eq cBooked
  let stFinal := SorobanLean.Host.Storage.updateSlot e8.state.store
    (storageCtx.slot .persistent (marketCodec.encodeKey hubKey))
    (some ⟨marketCodec.encodeValue snap, some 1000000⟩)
  have hPutSnap : Storage.set storageCtx e8.state.store .persistent marketCodec hubKey snap =
      .ok stFinal := by
    have hMktE8 : e8.state.store (storageCtx.slot .persistent (marketCodec.encodeKey hubKey)) =
        some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩ := by
      have hS8 := HostBridge.tokenBalance_preserves_other_slots hBal3Ok
        (storageCtx.slot .persistent (marketCodec.encodeKey hubKey)) (by
          intro addr; rw [hE7Ctx]; exact fun h =>
            marketKey_ne_sacBalanceKey hubKey addr (congrArg SorobanLean.Host.Storage.Slot.key h))
      have hS7 := tokenTransferFrom_contract_preserves_persistent_other_slots hPullOk
        (storageCtx.slot .persistent (marketCodec.encodeKey hubKey))
        (by simp [SorobanLean.Host.Storage.Context.slot]) (by
          intro addr; rw [hE6Ctx]; exact fun h =>
            marketKey_ne_sacBalanceKey hubKey addr (congrArg SorobanLean.Host.Storage.Slot.key h))
      have hS6 := congrFun (HostBridge.tokenAllowance_preserves_store hAllowOk)
        (storageCtx.slot .persistent (marketCodec.encodeKey hubKey))
      have hS5 := HostBridge.tokenBalance_preserves_other_slots hBal2Ok
        (storageCtx.slot .persistent (marketCodec.encodeKey hubKey)) (by
          intro addr; rw [hE4Ctx]; exact fun h =>
            marketKey_ne_sacBalanceKey hubKey addr (congrArg SorobanLean.Host.Storage.Slot.key h))
      rw [hS8, hS7, hS6, hS5, hE4Mkt]
    simp [Storage.set, SorobanLean.Host.Storage.putContractData, SorobanLean.Host.Storage.enforce,
      SorobanLean.Host.Storage.Access.permits,
      storageCtx, stFinal, hMktE8, Bind.bind, Except.bind, Pure.pure, Except.pure]
  let e9 : EnvState := { e8 with state := { e8.state with store := stFinal } }
  have hSetOk : HostBridge.storageSet e8 .persistent marketCodec hubKey snap = ok e9 := by
    unfold HostBridge.storageSet
    have hPutSnap' : Storage.set e8.ctx.storage e8.state.store .persistent marketCodec hubKey snap =
        .ok stFinal := by rw [hE8Ctx]; exact hPutSnap
    rw [hPutSnap']
  obtain ⟨e10, hEvOk, hEvList⟩ :=
    HostBridge.emitEvent_appends e9 [.symbol "flash_loan".toUTF8] (.int128 .signed terms.fee.bv)
  -- Assemble the full `flashLoanHostFlow` execution!
  have h10000 : (10000#i128).val = 10000 := by decide
  have hPosOk : validation.require_positive_amount () 10000#i128 = ok () :=
    require_positive_amount_ok (by decide)
  have hResOk : market_cache.cash.Cache.require_reserves cache 10000#i128 = ok () :=
    require_reserves_ok (by decide)
  have hFlowOk : flashLoanHostFlow (.account ownerAcct) poolId recvId approveCallback env req =
      ok ({ terms, cache := cBooked, snapshot := snap }, e10) := by
    unfold flashLoanHostFlow
    dsimp only [req]
    rw [hAuthOk, bind_ok, hRecvWasmOk, bind_ok, hPosOk, bind_ok, hSync, bind_ok]
    change (Std.bind (massert (true = true)) _) = _
    rw [show massert (true = true) = ok () from rfl, bind_ok, hResOk, bind_ok, hBal0Ok, bind_ok]
    change (Std.bind (Result.ofOption (IScalar.tryMkOpt .I128 50000) .integerOverflow) _) = _
    rw [hTry50000, show Result.ofOption (some 50000#i128) .integerOverflow = ok 50000#i128 from rfl,
      bind_ok, hTermsOk, bind_ok, h10000, hPayOk, bind_ok, hBal1Ok, bind_ok]
    change (Std.bind (massert (40000 = terms.balance_after_payout.val)) _) = _
    rw [hOut40000, show massert ((40000 : Int) = 40000) = ok () from rfl, bind_ok, hCbOk, bind_ok]
    change (Std.bind (HostBridge.tokenBalance e4 (.contract poolId)) _) = _
    rw [hBal2Ok, bind_ok]
    change (Std.bind (massert ((40000 : Int) = 40000)) _) = _
    rw [show massert ((40000 : Int) = 40000) = ok () from rfl, bind_ok, hAllowOk, bind_ok]
    change (Std.bind (massert (10050 ≥ terms.total_repayment.val)) _) = _
    rw [hTot10050, show massert ((10050 : Int) ≥ 10050) = ok () from rfl, bind_ok,
      hPullOk, bind_ok, hBal3Ok, bind_ok]
    change (Std.bind (massert (50050 = terms.balance_after_repayment.val)) _) = _
    rw [hRep50050, show massert ((50050 : Int) = 50050) = ok () from rfl, bind_ok,
      hFinalizeOk, bind_ok, hSnapOk, bind_ok, hSetOk, bind_ok, hEvOk, bind_ok]
  have hSnapFits : snap.hub_asset.asset < 2^64 := by
    simp [snap, PoolAeneas.Proofs.snapOf, hBookedHub, hubKey]
  have hGetOk := storageGet_after_set_and_emit hSetOk hEvOk hSnapFits
  have hE10Store : e10.state.store = stFinal := by
    unfold HostBridge.emitEvent at hEvOk
    simp only [ok.injEq] at hEvOk; rw [← hEvOk]
  have hE10Ctx : e10.ctx = ctx := by
    unfold HostBridge.emitEvent at hEvOk
    simp only [ok.injEq] at hEvOk; rw [← hEvOk]; exact hE8Ctx
  have hFinalPool : e10.state.store (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
      some ⟨SacContractBalance.encode ⟨50050, true, false⟩, some 1000000⟩ := by
    have hNe : storageCtx.slot .persistent (SacContractBalance.key poolId) ≠
        storageCtx.slot .persistent (marketCodec.encodeKey hubKey) := fun h =>
      marketKey_ne_sacBalanceKey hubKey poolId (congrArg SorobanLean.Host.Storage.Slot.key h).symm
    rw [hE10Store]; simp [stFinal, SorobanLean.Host.Storage.updateSlot, hNe, hE8Store, hE7Pool]
  have hFinalRecv : e10.state.store (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
      some ⟨SacContractBalance.encode ⟨50, true, false⟩, some 1000000⟩ := by
    have hNe : storageCtx.slot .persistent (SacContractBalance.key recvId) ≠
        storageCtx.slot .persistent (marketCodec.encodeKey hubKey) := fun h =>
      marketKey_ne_sacBalanceKey hubKey recvId (congrArg SorobanLean.Host.Storage.Slot.key h).symm
    rw [hE10Store]; simp [stFinal, SorobanLean.Host.Storage.updateSlot, hNe, hE8Store, hE7Recv]
  exact ⟨hPreGet, { terms, cache := cBooked, snapshot := snap }, e10, hFlowOk,
    hFee50, hTot10050, hOut40000, hRep50050, hBookedCash, hGetOk,
    ⟨some ⟨50050, true, false⟩, some ⟨50, true, false⟩,
      by rw [hE10Ctx]; exact hReadBal e10.state.store poolId ⟨50050, true, false⟩ (by decide) hFinalPool,
      by rw [hE10Ctx]; exact hReadBal e10.state.store recvId ⟨50, true, false⟩ (by decide) hFinalRecv,
      rfl, rfl⟩,
    ⟨e9.state.events.toList, by simpa [e9, hE8Ctx, ctx, LedgerState.Context.contractId] using hEvList⟩⟩

/-! ## 5. SAC Balance Conservation for All Pool & Controller→Pool Flows -/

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

private theorem repay_accounting_net_eq {action : types.pool.PoolAction}
    {out : ops.repay.RepayOutcome} (h : ops.repay.accounting () action = ok out) :
    0 ≤ out.mutation.actual_amount.val ∧
    out.mutation.actual_amount.val = action.amount.val - out.overpayment.val := by
  unfold ops.repay.accounting at h
  obtain ⟨⟨c0, p0⟩, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨⟨bu, ov⟩, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨o, ho, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨nr, hnr, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨_, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨pos1, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨c1, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨c2, hc2, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨snap, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨mut', hmut, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok h
  simp only [ok.injEq] at hRet; subst hRet
  rw [PoolAeneas.Proofs.position_mutation_eq, ok.injEq] at hmut; subst hmut
  have hSub := PoolAeneas.Proofs.sub_unwrap_eq_ok _ _
    (by intro v; simp [ops.repay.accounting.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once])
    _ _ _ _ ho hnr
  have hNonneg : 0 ≤ nr.val := ((PoolAeneas.Proofs.credit_cash_spec c1 nr).1.mp ⟨c2, hc2⟩).1
  exact ⟨hNonneg, hSub⟩

private theorem recapitalize_accounting_net_eq {hubAsset : types.pool.HubAssetKey}
    {amount : Std.I128} {out : ops.recapitalize.RecapitalizationOutcome}
    (h : ops.recapitalize.accounting () hubAsset amount = ok out) :
    0 ≤ out.mutation.actual_amount.val ∧
    out.mutation.actual_amount.val = amount.val - out.refund.val := by
  unfold ops.recapitalize.accounting at h
  obtain ⟨_, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨c0, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨sf, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨ap, _, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨o, ho, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨rf, hrf, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨c1, hc1, h⟩ := PoolAeneas.Proofs.bind_eq_ok h
  obtain ⟨_, _, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok h
  simp only [ok.injEq] at hRet; subst hRet
  have hSub := PoolAeneas.Proofs.sub_unwrap_eq_ok _ _
    (by intro v; simp [ops.recapitalize.accounting.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once])
    _ _ _ _ ho hrf
  have hNonneg : 0 ≤ ap.val := ((PoolAeneas.Proofs.credit_cash_spec c0 ap).1.mp ⟨c1, hc1⟩).1
  exact ⟨hNonneg, by dsimp only; omega⟩

/-- SAC balance conservation for `controllerSupplyPoolFlow` (`supplyFlow`):
Controller transfers `entry.action.amount` (`payerId → poolId`) before `poolSupplyFlow`
(which moves zero tokens), conserving the two-party balance sum. -/
theorem supplyFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (payerId poolId : Auth.ContractId)
    (env next : EnvState) (entry : types.pool.PoolSupplyEntry)
    (mutation : types.pool.PoolPositionMutation)
    (payerOpt poolOpt : Option SacContractBalance.BalanceValue)
    (hFlow : controllerSupplyPoolFlow poolOwner (.contract payerId) (.contract poolId) env entry =
      ok (mutation, next))
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    0 ≤ entry.action.amount.val ∧
    ∃ payerOpt' poolOpt',
      SacContractBalance.read next.ctx.storage next.state.store payerId = .ok payerOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      (payerId ≠ poolId →
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt - entry.action.amount.val ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt + entry.action.amount.val) ∧
      (payerId = poolId →
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt) ∧
      sacBalanceVal payerOpt' + sacBalanceVal poolOpt' =
        sacBalanceVal payerOpt + sacBalanceVal poolOpt := by
  unfold controllerSupplyPoolFlow at hFlow
  obtain ⟨e1, hIn, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨hNonneg, payerOpt', poolOpt', hPayer1, hPool1, hNe, hEq, hSum⟩ :=
    sacTransfer_contract_conserves_sum hIn hPayer hPool
  unfold poolSupplyFlow at hPoolFlow
  obtain ⟨e2, h1, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
  obtain ⟨⟨mut', snap⟩, _, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
  obtain ⟨e3, h2, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
  obtain ⟨e4, h3, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  have hIso := step3_no_transfer_effects_isolated h1 h2 h3
  have hCtx : e4.ctx = e1.ctx := by
    unfold HostBridge.emitEvent at h3
    simp only [ok.injEq] at h3
    rw [← h3, storageSet_preserves_ctx h2, requireAuth_preserves_ctx h1]
  have hSlotPres : ∀ owner,
      e4.state.store (e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        e1.state.store (e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) := fun owner =>
    hIso.1 _ (by simp [SorobanLean.Host.Storage.Context.slot]) fun hS =>
      marketKey_ne_sacBalanceKey entry.action.hub_asset owner
        (congrArg SorobanLean.Host.Storage.Slot.key hS).symm
  refine ⟨hNonneg, payerOpt', poolOpt', ?_, ?_, hNe, hEq, hSum⟩
  · rw [hCtx, sacRead_congr_slot (hSlotPres payerId)]; exact hPayer1
  · rw [hCtx, sacRead_congr_slot (hSlotPres poolId)]; exact hPool1

/-- SAC balance conservation for `withdrawFlow`. -/
theorem withdrawFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (poolId recipientId : Auth.ContractId) (isl : Bool)
    (env next : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (out : ops.withdraw.WithdrawOutcome)
    (poolOpt recipOpt : Option SacContractBalance.BalanceValue)
    (hFlow : withdrawFlow poolOwner (.contract poolId) (.contract recipientId) isl env entry =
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
theorem borrowFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (poolId recipientId : Auth.ContractId)
    (env next : EnvState) (entry : types.pool.PoolBorrowEntry)
    (out : ops.borrow.BorrowOutcome)
    (poolOpt recipOpt : Option SacContractBalance.BalanceValue)
    (hFlow : borrowFlow poolOwner (.contract poolId) (.contract recipientId) env entry = ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hRecip : SacContractBalance.read env.ctx.storage env.state.store recipientId = .ok recipOpt) :
    0 ≤ out.mutation.actual_amount.val ∧
    ∃ poolOpt' recipOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store recipientId = .ok recipOpt' ∧
      (poolId ≠ recipientId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt - out.mutation.actual_amount.val ∧
        sacBalanceVal recipOpt' = sacBalanceVal recipOpt + out.mutation.actual_amount.val) ∧
      (poolId = recipientId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt ∧
        sacBalanceVal recipOpt' = sacBalanceVal recipOpt) ∧
      sacBalanceVal poolOpt' + sacBalanceVal recipOpt' =
        sacBalanceVal poolOpt + sacBalanceVal recipOpt := by
  unfold borrowFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_sac_conservation h1 h2 h3 h4 hPool hRecip

/-- SAC balance conservation for pool-side `poolRepayFlow` (outgoing overpayment refund). -/
theorem poolRepayFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (poolId payerId : Auth.ContractId)
    (env next : EnvState) (action : types.pool.PoolAction)
    (out : ops.repay.RepayOutcome)
    (poolOpt payerOpt : Option SacContractBalance.BalanceValue)
    (hFlow : poolRepayFlow poolOwner (.contract poolId) (.contract payerId) env action = ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt) :
    0 ≤ out.overpayment.val ∧
    ∃ poolOpt' payerOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store payerId = .ok payerOpt' ∧
      (poolId ≠ payerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt - out.overpayment.val ∧
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt + out.overpayment.val) ∧
      (poolId = payerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt ∧
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt) ∧
      sacBalanceVal poolOpt' + sacBalanceVal payerOpt' =
        sacBalanceVal poolOpt + sacBalanceVal payerOpt := by
  unfold poolRepayFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_opt_sac_conservation h1 h2 h3 h4 hPool hPayer

/-- SAC balance conservation for combined `controllerRepayPoolFlow` (`repayFlow`):
Controller transfers gross `action.amount` (`payerId → poolId`), and `poolRepayFlow`
refunds `out.overpayment` (`poolId → payerId`), yielding exact net delta
`out.mutation.actual_amount = action.amount - out.overpayment` and exact sum conservation! -/
theorem repayFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (payerId poolId : Auth.ContractId)
    (env next : EnvState) (action : types.pool.PoolAction)
    (out : ops.repay.RepayOutcome)
    (payerOpt poolOpt : Option SacContractBalance.BalanceValue)
    (hFlow : controllerRepayPoolFlow poolOwner (.contract payerId) (.contract poolId) env action =
      ok (out, next))
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    0 ≤ out.mutation.actual_amount.val ∧
    ∃ payerOpt' poolOpt',
      SacContractBalance.read next.ctx.storage next.state.store payerId = .ok payerOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      (payerId ≠ poolId →
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt - out.mutation.actual_amount.val ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt + out.mutation.actual_amount.val) ∧
      (payerId = poolId →
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt) ∧
      sacBalanceVal payerOpt' + sacBalanceVal poolOpt' =
        sacBalanceVal payerOpt + sacBalanceVal poolOpt := by
  unfold controllerRepayPoolFlow at hFlow
  obtain ⟨e1, hIn, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨_, payerOpt1, poolOpt1, hPayer1, hPool1, hInNe, hInEq, hInSum⟩ :=
    sacTransfer_contract_conserves_sum hIn hPayer hPool
  have hNet : 0 ≤ out.mutation.actual_amount.val ∧
      out.mutation.actual_amount.val = action.amount.val - out.overpayment.val := by
    unfold poolRepayFlow at hPoolFlow
    obtain ⟨_, _, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨out', hAcc, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨_, _, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨_, _, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨_, _, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    simp only [ok.injEq, Prod.mk.injEq] at hRet
    obtain ⟨rfl, _⟩ := hRet
    exact repay_accounting_net_eq hAcc
  obtain ⟨_, poolOpt2, payerOpt2, hPool2, hPayer2, hRefNe, hRefEq, hRefSum⟩ :=
    poolRepayFlow_conserves_sac_balances poolOwner poolId payerId e1 next action out
      poolOpt1 payerOpt1 hPoolFlow hPool1 hPayer1
  refine ⟨hNet.1, payerOpt2, poolOpt2, hPayer2, hPool2, ?_, ?_, by omega⟩
  · intro hNe
    obtain ⟨hP1, hPl1⟩ := hInNe hNe
    obtain ⟨hPl2, hP2⟩ := hRefNe hNe.symm
    omega
  · intro hEq
    obtain ⟨hP1, hPl1⟩ := hInEq hEq
    obtain ⟨hPl2, hP2⟩ := hRefEq hEq.symm
    omega

/-- SAC balance conservation for pool-side `poolRecapitalizeFlow` (outgoing excess refund). -/
theorem poolRecapitalizeFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (poolId payerId : Auth.ContractId) (hubAsset : types.pool.HubAssetKey)
    (env next : EnvState) (amount : Std.I128)
    (out : ops.recapitalize.RecapitalizationOutcome)
    (poolOpt payerOpt : Option SacContractBalance.BalanceValue)
    (hFlow : poolRecapitalizeFlow poolOwner (.contract poolId) (.contract payerId) hubAsset env amount =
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
  unfold poolRecapitalizeFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨out', _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨snap, _, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact step4_opt_sac_conservation h1 h2 h3 h4 hPool hPayer

/-- SAC balance conservation for combined `controllerRecapitalizePoolFlow` (`recapitalizeFlow`):
Controller transfers `amount` (`payerId → poolId`), and `poolRecapitalizeFlow` refunds excess
`out.refund` (`poolId → payerId`), yielding exact net delta `out.mutation.actual_amount` and
exact two-party sum conservation. -/
theorem recapitalizeFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (payerId poolId : Auth.ContractId) (hubAsset : types.pool.HubAssetKey)
    (env next : EnvState) (amount : Std.I128)
    (out : ops.recapitalize.RecapitalizationOutcome)
    (payerOpt poolOpt : Option SacContractBalance.BalanceValue)
    (hFlow : controllerRecapitalizePoolFlow poolOwner (.contract payerId) (.contract poolId)
      hubAsset env amount = ok (out, next))
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    0 ≤ out.mutation.actual_amount.val ∧
    ∃ payerOpt' poolOpt',
      SacContractBalance.read next.ctx.storage next.state.store payerId = .ok payerOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      (payerId ≠ poolId →
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt - out.mutation.actual_amount.val ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt + out.mutation.actual_amount.val) ∧
      (payerId = poolId →
        sacBalanceVal payerOpt' = sacBalanceVal payerOpt ∧
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt) ∧
      sacBalanceVal payerOpt' + sacBalanceVal poolOpt' =
        sacBalanceVal payerOpt + sacBalanceVal poolOpt := by
  unfold controllerRecapitalizePoolFlow at hFlow
  obtain ⟨e1, hIn, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hFlow
  obtain ⟨_, payerOpt1, poolOpt1, hPayer1, hPool1, hInNe, hInEq, hInSum⟩ :=
    sacTransfer_contract_conserves_sum hIn hPayer hPool
  have hNet : 0 ≤ out.mutation.actual_amount.val ∧
      out.mutation.actual_amount.val = amount.val - out.refund.val := by
    unfold poolRecapitalizeFlow at hPoolFlow
    obtain ⟨_, _, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨out', hAcc, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨_, _, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨_, _, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨_, _, hPoolFlow⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    obtain ⟨_, _, hRet⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolFlow
    simp only [ok.injEq, Prod.mk.injEq] at hRet
    obtain ⟨rfl, _⟩ := hRet
    exact recapitalize_accounting_net_eq hAcc
  obtain ⟨_, poolOpt2, payerOpt2, hPool2, hPayer2, hRefNe, hRefEq, hRefSum⟩ :=
    poolRecapitalizeFlow_conserves_sac_balances poolOwner poolId payerId hubAsset e1 next amount
      out poolOpt1 payerOpt1 hPoolFlow hPool1 hPayer1
  refine ⟨hNet.1, payerOpt2, poolOpt2, hPayer2, hPool2, ?_, ?_, by omega⟩
  · intro hNe
    obtain ⟨hP1, hPl1⟩ := hInNe hNe
    obtain ⟨hPl2, hP2⟩ := hRefNe hNe.symm
    omega
  · intro hEq
    obtain ⟨hP1, hPl1⟩ := hInEq hEq
    obtain ⟨hPl2, hP2⟩ := hRefEq hEq.symm
    omega

/-- SAC balance conservation for `strategyFlow`. -/
theorem strategyFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (poolId receiverId : Auth.ContractId) (chargeFee : Bool)
    (env next : EnvState) (action : types.pool.PoolAction)
    (out : ops.strategy.StrategyOutcome)
    (poolOpt recvOpt : Option SacContractBalance.BalanceValue)
    (hFlow : strategyFlow poolOwner (.contract poolId) (.contract receiverId) chargeFee env action =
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

/-- SAC balance conservation for `revenueFlow` (pays protocol revenue directly to `poolOwner`). -/
theorem revenueFlow_conserves_sac_balances (poolOwnerId poolId : Auth.ContractId)
    (env next : EnvState) (hubAsset : types.pool.HubAssetKey)
    (out : ops.revenue.RevenueOutcome)
    (poolOpt ownerOpt : Option SacContractBalance.BalanceValue)
    (hFlow : revenueFlow (.contract poolOwnerId) (.contract poolId) env hubAsset = ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hOwner : SacContractBalance.read env.ctx.storage env.state.store poolOwnerId = .ok ownerOpt) :
    0 ≤ out.mutation.actual_amount.val ∧
    ∃ poolOpt' ownerOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store poolOwnerId = .ok ownerOpt' ∧
      (poolId ≠ poolOwnerId →
        sacBalanceVal poolOpt' = sacBalanceVal poolOpt - out.mutation.actual_amount.val ∧
        sacBalanceVal ownerOpt' = sacBalanceVal ownerOpt + out.mutation.actual_amount.val) ∧
      (poolId = poolOwnerId →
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

/-! ## 6. Two-Step Host Round-Trip No-Drain / No-Underpayment & Concrete Non-Vacuity -/

/-- **Two-step Soroban host `supply → withdraw` no-drain theorem (ADR-0003 + SAC ledger +
sequential `PoolKey::State` storage threading).**
Composes `controllerSupplyPoolFlow` followed by `withdrawFlow` over the Aeneas-extracted
`ops.supply.apply` and `ops.withdraw.accounting` on the Soroban host ledger, explicitly
threading `HostMarketSynced` across `env0 → env1 → env2`:
1. Both gross withdrawn and net transferred amounts are at most `deposit`.
2. Sequential persistent host state matches accounting state: step 1 commits `snap1` to
   `env1`'s `PoolKey::State` slot, step 2's pre-operation host snapshot `snapshotOfRaw _ raw2`
   equals `snap1`, and step 2 commits `wdOut.snapshot` to `env2`'s `PoolKey::State` slot.
3. At the Soroban SAC ledger level, the payer's token balance cannot increase
   (`payer_bal₂ ≤ payer_bal₀`), the pool's token balance cannot decrease
   (`pool_bal₀ ≤ pool_bal₂`), and the two-party balance sum is exactly conserved. -/
theorem supply_then_withdraw_no_drain (poolOwner : StellarAsset.Address)
    (payerId poolId : Auth.ContractId)
    (hNe : payerId ≠ poolId) (isl : Bool)
    (env0 env1 env2 : EnvState)
    (supplyEntry : types.pool.PoolSupplyEntry) (wdEntry : types.pool.PoolWithdrawEntry)
    (supMut : types.pool.PoolPositionMutation) (wdOut : ops.withdraw.WithdrawOutcome)
    (c1 c2 : market_cache.Cache)
    (hHost1 : HostMarketSynced env0 supplyEntry.action.hub_asset c1)
    (hinv1 : PoolAeneas.Proofs.PoolInv c1) (hdec1 : c1.params.asset_decimals.val ≤ 18)
    (hA1 : supplyEntry.action.amount.val * 10^(27 - c1.params.asset_decimals.val) < 2^127)
    (hfit1 : ∃ q : Int, FixedPoint.Spec.IsFloor
      (supplyEntry.action.amount.val * 10^(27 - c1.params.asset_decimals.val) * 10^27)
      c1.supply_index.val q ∧ q < 2^127)
    (hSameKey : wdEntry.action.hub_asset = supplyEntry.action.hub_asset)
    (hHost2 : HostMarketSynced env1 wdEntry.action.hub_asset c2)
    (hinv2 : PoolAeneas.Proofs.PoolInv c2)
    (hIdxLe : c2.supply_index.val ≤ c1.supply_index.val)
    (hSameDec : c2.params.asset_decimals = c1.params.asset_decimals)
    (hEmpty : supplyEntry.action.position.scaled_amount.val = 0)
    (hChain : wdEntry.action.position = supMut.position)
    (hSup : controllerSupplyPoolFlow poolOwner (.contract payerId) (.contract poolId)
      env0 supplyEntry = ok (supMut, env1))
    (hWd : withdrawFlow poolOwner (.contract poolId) (.contract payerId) isl
      env1 wdEntry = ok (wdOut, env2))
    (payerOpt0 poolOpt0 : Option SacContractBalance.BalanceValue)
    (hPayer0 : SacContractBalance.read env0.ctx.storage env0.state.store payerId = .ok payerOpt0)
    (hPool0 : SacContractBalance.read env0.ctx.storage env0.state.store poolId = .ok poolOpt0) :
    wdOut.mutation.actual_amount.val ≤ supplyEntry.action.amount.val ∧
    wdOut.net_transfer.val ≤ supplyEntry.action.amount.val ∧
    (∃ (c1' : market_cache.Cache) (raw2 : types.pool.PoolStateRaw),
      storedState wdEntry.action.hub_asset = ok raw2 ∧
      HostBridge.storageGet env1 .persistent marketCodec supplyEntry.action.hub_asset =
        ok (some (PoolAeneas.Proofs.snapOf c1')) ∧
      snapshotOfRaw wdEntry.action.hub_asset raw2 = PoolAeneas.Proofs.snapOf c1' ∧
      HostBridge.storageGet env2 .persistent marketCodec wdEntry.action.hub_asset =
        ok (some wdOut.snapshot)) ∧
    ∃ payerOpt2 poolOpt2,
      SacContractBalance.read env2.ctx.storage env2.state.store payerId = .ok payerOpt2 ∧
      SacContractBalance.read env2.ctx.storage env2.state.store poolId = .ok poolOpt2 ∧
      sacBalanceVal payerOpt2 ≤ sacBalanceVal payerOpt0 ∧
      sacBalanceVal poolOpt0 ≤ sacBalanceVal poolOpt2 ∧
      sacBalanceVal payerOpt2 + sacBalanceVal poolOpt2 =
        sacBalanceVal payerOpt0 + sacBalanceVal poolOpt0 := by
  -- Extract supply SAC deltas & post-step-1 committed host snapshot
  have hSac1 := supplyFlow_conserves_sac_balances poolOwner payerId poolId env0 env1 supplyEntry
    supMut payerOpt0 poolOpt0 hSup hPayer0 hPool0
  obtain ⟨_, payerOpt1, poolOpt1, hPayer1, hPool1, hDelta1, _, _⟩ := hSac1
  obtain ⟨hPayer1Val, hPool1Val⟩ := hDelta1 hNe
  have hSupPost := supplyFlow_accounting_and_isolation poolOwner (.contract payerId) (.contract poolId)
    env0 env1 supplyEntry c1 hHost1 hinv1 hdec1 hA1 hfit1 supMut hSup
  obtain ⟨c1', _, hGet1⟩ := hSupPost.2.2.2.2.2.1
  unfold controllerSupplyPoolFlow at hSup
  obtain ⟨eIn, _, hPoolSup⟩ := PoolAeneas.Proofs.bind_eq_ok hSup
  unfold poolSupplyFlow at hPoolSup
  obtain ⟨_, _, hPoolSup⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolSup
  obtain ⟨⟨supMut', snap1⟩, hSupApp, hPoolSup⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolSup
  obtain ⟨_, _, hPoolSup⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolSup
  obtain ⟨_, _, hSupRet⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolSup
  simp only [ok.injEq, Prod.mk.injEq] at hSupRet
  obtain ⟨rfl, _⟩ := hSupRet
  obtain ⟨_, _, minted, _, hFloorMint, hMint0, _, _, hPosMint, _, _⟩ :=
    PoolAeneas.Proofs.supply_apply_spec () supplyEntry c1 hHost1.synced hinv1 hdec1 hA1 hfit1
      (supMut', snap1) hSupApp
  -- Extract withdraw SAC deltas & post-step-2 committed host snapshot
  have hSac2 := withdrawFlow_conserves_sac_balances poolOwner poolId payerId isl
    env1 env2 wdEntry wdOut poolOpt1 payerOpt1 hWd hPool1 hPayer1
  obtain ⟨_, poolOpt2, payerOpt2, hPool2, hPayer2, hDelta2, _, _⟩ := hSac2
  obtain ⟨hPool2Val, hPayer2Val⟩ := hDelta2 hNe.symm
  have hdec2 : c2.params.asset_decimals.val ≤ 18 := by rw [hSameDec]; exact hdec1
  have hWdPost := withdrawFlow_accounting_and_isolation poolOwner (.contract poolId) (.contract payerId)
    isl env1 env2 wdEntry c2 hHost2 hinv2 hdec2 wdOut hWd
  have hGet2 := hWdPost.2.2.2.2.2.2.2.2.1
  -- Thread host storage snapshot across step 1 → step 2
  obtain ⟨raw2, hRaw2, hHost2Get⟩ := hHost2.host_synced
  have hMatchSnap : snapshotOfRaw wdEntry.action.hub_asset raw2 = PoolAeneas.Proofs.snapOf c1' := by
    rw [hSameKey] at hHost2Get
    have hEq := hHost2Get.symm.trans hGet1
    simp only [ok.injEq, Option.some.injEq] at hEq
    simpa [hSameKey] using hEq
  unfold withdrawFlow at hWd
  obtain ⟨_, _, hWd⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  obtain ⟨wdOut', hWdAcc, hWd⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  obtain ⟨_, _, hWd⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  obtain ⟨_, _, hWd⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  obtain ⟨_, _, hWdRet⟩ := PoolAeneas.Proofs.bind_eq_ok hWd
  simp only [ok.injEq, Prod.mk.injEq] at hWdRet
  obtain ⟨rfl, _⟩ := hWdRet
  have hfitWd := PoolAeneas.Proofs.withdraw_fit_of_ok () isl wdEntry c2 hHost2.synced wdOut' hWdAcc
  have hWdSpec := PoolAeneas.Proofs.withdraw_accounting_spec () isl wdEntry c2 hHost2.synced hinv2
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
  exact ⟨hGrossLe, hNetLeDep,
    ⟨c1', raw2, hRaw2, hGet1, hMatchSnap, hGet2⟩,
    payerOpt2, poolOpt2, hPayer2, hPool2,
    by omega, by omega, by omega⟩

/-- **Two-step Soroban host `borrow → repay` no-underpayment theorem (ADR-0003 + SAC ledger +
sequential `PoolKey::State` storage threading).**
Composes `borrowFlow` followed by `controllerRepayPoolFlow` (including Controller pre-funding
and Pool overpayment refund) over Aeneas `ops.borrow.accounting` and `ops.repay.accounting`,
explicitly threading `HostMarketSynced` across `env0 → env1 → env2`:
1. The booked repayment is at least `principal` (`principal ≤ repOut.mutation.actual_amount`).
2. Sequential persistent host state matches accounting state: step 1 commits `borOut.snapshot`
   to `env1`'s `PoolKey::State` slot, step 2's pre-operation host snapshot `snapshotOfRaw _ raw2`
   equals `borOut.snapshot`, and step 2 commits `repOut.snapshot` to `env2`'s `PoolKey::State` slot.
3. At the Soroban SAC ledger level (even accounting for any overpayment refund), the borrower's
   token balance cannot increase (`borrower_bal₂ ≤ borrower_bal₀`), the pool's token balance
   cannot decrease (`pool_bal₀ ≤ pool_bal₂`), and the two-party balance sum is conserved. -/
theorem borrow_then_repay_no_underpayment (poolOwner : StellarAsset.Address)
    (borrowerId poolId : Auth.ContractId)
    (hNe : borrowerId ≠ poolId)
    (env0 env1 env2 : EnvState)
    (borEntry : types.pool.PoolBorrowEntry) (repAction : types.pool.PoolAction)
    (borOut : ops.borrow.BorrowOutcome) (repOut : ops.repay.RepayOutcome)
    (c1 c2 : market_cache.Cache)
    (hHost1 : HostMarketSynced env0 borEntry.action.hub_asset c1)
    (hinv1 : PoolAeneas.Proofs.PoolInv c1) (hdec1 : c1.params.asset_decimals.val ≤ 18)
    (hA1 : borEntry.action.amount.val * 10^(27 - c1.params.asset_decimals.val) < 2^127)
    (hSameKey : repAction.hub_asset = borEntry.action.hub_asset)
    (hHost2 : HostMarketSynced env1 repAction.hub_asset c2)
    (hinv2 : PoolAeneas.Proofs.PoolInv c2)
    (hIdxGe : c1.borrow_index.val ≤ c2.borrow_index.val)
    (hSameDec : c2.params.asset_decimals = c1.params.asset_decimals)
    (hEmpty : borEntry.action.position.scaled_amount.val = 0)
    (hChain : repAction.position = borOut.mutation.position)
    (hClosed : repOut.mutation.position.scaled_amount.val = 0)
    (hBor : borrowFlow poolOwner (.contract poolId) (.contract borrowerId) env0 borEntry =
      ok (borOut, env1))
    (hRep : controllerRepayPoolFlow poolOwner (.contract borrowerId) (.contract poolId)
      env1 repAction = ok (repOut, env2))
    (borrowerOpt0 poolOpt0 : Option SacContractBalance.BalanceValue)
    (hBor0 : SacContractBalance.read env0.ctx.storage env0.state.store borrowerId = .ok borrowerOpt0)
    (hPool0 : SacContractBalance.read env0.ctx.storage env0.state.store poolId = .ok poolOpt0) :
    borEntry.action.amount.val ≤ repOut.mutation.actual_amount.val ∧
    (∃ raw2 : types.pool.PoolStateRaw,
      storedState repAction.hub_asset = ok raw2 ∧
      HostBridge.storageGet env1 .persistent marketCodec borEntry.action.hub_asset =
        ok (some borOut.snapshot) ∧
      snapshotOfRaw repAction.hub_asset raw2 = borOut.snapshot ∧
      HostBridge.storageGet env2 .persistent marketCodec repAction.hub_asset =
        ok (some repOut.snapshot)) ∧
    ∃ borrowerOpt2 poolOpt2,
      SacContractBalance.read env2.ctx.storage env2.state.store borrowerId = .ok borrowerOpt2 ∧
      SacContractBalance.read env2.ctx.storage env2.state.store poolId = .ok poolOpt2 ∧
      sacBalanceVal borrowerOpt2 ≤ sacBalanceVal borrowerOpt0 ∧
      sacBalanceVal poolOpt0 ≤ sacBalanceVal poolOpt2 ∧
      sacBalanceVal borrowerOpt2 + sacBalanceVal poolOpt2 =
        sacBalanceVal borrowerOpt0 + sacBalanceVal poolOpt0 := by
  -- Extract borrow SAC deltas & post-step-1 committed host snapshot
  have hSac1 := borrowFlow_conserves_sac_balances poolOwner poolId borrowerId env0 env1 borEntry
    borOut poolOpt0 borrowerOpt0 hBor hPool0 hBor0
  obtain ⟨_, poolOpt1, borrowerOpt1, hPool1, hBor1, hDelta1, _, _⟩ := hSac1
  obtain ⟨hPool1Val, hBor1Val⟩ := hDelta1 hNe.symm
  have hBorPost := borrowFlow_accounting_and_isolation poolOwner (.contract poolId)
    (.contract borrowerId) env0 env1 borEntry c1 hHost1 hinv1 hdec1 hA1 borOut hBor
  have hGet1 := hBorPost.2.2.2.2.2.1
  clear hBorPost
  unfold borrowFlow at hBor
  obtain ⟨_, _, hBor⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  obtain ⟨borOut', hBorAcc, hBor⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  obtain ⟨_, _, hBor⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  obtain ⟨_, _, hBor⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  obtain ⟨_, _, hBorRet⟩ := PoolAeneas.Proofs.bind_eq_ok hBor
  simp only [ok.injEq, Prod.mk.injEq] at hBorRet
  obtain ⟨rfl, _⟩ := hBorRet
  obtain ⟨_, _, _, _, minted, hCeilMint, hMintPos, hPosMint, hBorAct, _⟩ :=
    PoolAeneas.Proofs.borrow_accounting_spec () borEntry c1 hHost1.synced hinv1 hdec1 hA1
      borOut' hBorAcc
  -- Extract repay SAC deltas & post-step-2 committed host snapshot
  have hSac2 := repayFlow_conserves_sac_balances poolOwner borrowerId poolId env1 env2 repAction
    repOut borrowerOpt1 poolOpt1 hRep hBor1 hPool1
  obtain ⟨_, borrowerOpt2, poolOpt2, hBor2, hPool2, hDelta2, _, _⟩ := hSac2
  obtain ⟨hBor2Val, hPool2Val⟩ := hDelta2 hNe
  have hdec2 : c2.params.asset_decimals.val ≤ 18 := by rw [hSameDec]; exact hdec1
  have hRepPost := repayFlow_accounting_and_isolation poolOwner (.contract borrowerId)
    (.contract poolId) env1 env2 repAction c2 hHost2 hinv2 hdec2 repOut hRep
  have hGet2 := hRepPost.2.2.1
  clear hRepPost
  -- Thread host storage snapshot across step 1 → step 2
  obtain ⟨raw2, hRaw2, hHost2Get⟩ := hHost2.host_synced
  have hMatchSnap : snapshotOfRaw repAction.hub_asset raw2 = borOut'.snapshot := by
    rw [hSameKey] at hHost2Get
    have hEq := hHost2Get.symm.trans hGet1
    simp only [ok.injEq, Option.some.injEq] at hEq
    simpa [hSameKey] using hEq
  unfold controllerRepayPoolFlow at hRep
  obtain ⟨_, _, hPoolRep⟩ := PoolAeneas.Proofs.bind_eq_ok hRep
  unfold poolRepayFlow at hPoolRep
  obtain ⟨_, _, hPoolRep⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolRep
  obtain ⟨repOut', hRepAcc, hPoolRep⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolRep
  obtain ⟨_, _, hPoolRep⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolRep
  obtain ⟨_, _, hPoolRep⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolRep
  obtain ⟨_, _, hRepRet⟩ := PoolAeneas.Proofs.bind_eq_ok hPoolRep
  simp only [ok.injEq, Prod.mk.injEq] at hRepRet
  obtain ⟨rfl, _⟩ := hRepRet
  have hfitRep := PoolAeneas.Proofs.repay_fit_of_ok () repAction c2 hHost2.synced repOut' hRepAcc
  obtain ⟨_, _, _, _, _, _, _, hRepCases, _⟩ :=
    PoolAeneas.Proofs.repay_accounting_spec () repAction c2 hHost2.synced hinv2 hdec2 hfitRep
      repOut' hRepAcc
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
  rw [hBorAct] at hBor1Val hPool1Val
  exact ⟨hRepGe,
    ⟨raw2, hRaw2, hGet1, hMatchSnap, hGet2⟩,
    borrowerOpt2, poolOpt2, hBor2, hPool2,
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
and `emitEvent` over `marketCodec` (`PoolKey::State`) on a concrete `MarketStateSnapshot`. -/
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
