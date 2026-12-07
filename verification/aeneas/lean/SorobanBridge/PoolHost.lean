import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.SacConservation
import SorobanLeanAeneas.ConcreteWitness
import SorobanLeanAeneas.ResultLemmas
import PoolAeneas.Proofs.Summaries
import PoolAeneas.Proofs.NoFit
import PoolAeneas.Proofs.ValueCeiling
import PoolAeneas.Proofs.FloorCeilRoundTrip
import PoolAeneas.Proofs.Flash
import PoolAeneas.Proofs.NegativeInputs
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

private theorem storageGet_after_set_and_emit {env eSet next : EnvState}
    {key : types.pool.HubAssetKey} {snap : types.pool.MarketStateSnapshot}
    {topics : List RuntimeVal} {evVal : RuntimeVal}
    (hSet : HostBridge.storageSet env .persistent marketCodec key snap = ok eSet)
    (hEv : HostBridge.emitEvent eSet topics evVal = ok next)
    (hFits : snap.hub_asset.asset < 2^64) :
    HostBridge.storageGet next .persistent marketCodec key = ok (some snap) := by
  rw [HostBridge.storageGet_after_emitEvent hEv]
  exact HostBridge.storageGet_after_set hSet (marketCodec_roundtrip snap hFits)

/-- An inbound SAC transfer preserves `HostMarketSynced` because SAC balances live in
`SacContractBalance.key` slots disjoint from `PoolKey::State`. -/
theorem HostMarketSynced.after_sacTransfer {env e1 : EnvState}
    {sender dest : StellarAsset.Address} {amt : Int}
    {key : types.pool.HubAssetKey} {c : market_cache.Cache}
    (hSync : HostMarketSynced env key c)
    (hTr : HostBridge.sacTransfer env sender dest amt = ok e1) :
    HostMarketSynced e1 key c := by
  have hCtx := HostBridge.sacTransfer_preserves_ctx hTr
  have hSlot := HostBridge.sacTransfer_preserves_persistent_other_slots hTr
    (env.ctx.storage.slot .persistent (marketCodec.encodeKey key))
    (by simp [SorobanLean.Host.Storage.Context.slot])
    (fun owner hEq =>
      marketKey_ne_sacBalanceKey key owner (congrArg SorobanLean.Host.Storage.Slot.key hEq))
  obtain ⟨raw, hRaw, hGet⟩ := hSync.host_synced
  exact {
    host_synced := ⟨raw, hRaw, by
      rw [HostBridge.storageGet_congr_slot (congrArg LedgerState.Context.storage hCtx) hSlot]
      exact hGet⟩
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

/-- Outgoing SAC transfer kind executed inside a pool mutator after accounting succeeds. -/
inductive PoolTransfer where
  | none
  | direct (sender dest : StellarAsset.Address) (amt : Int)
  | nonzero (sender dest : StellarAsset.Address) (amt : Int)

/-- Execute a `PoolTransfer` against `EnvState`. -/
def PoolTransfer.run (e : EnvState) : PoolTransfer → Result EnvState
  | .none => ok e
  | .direct sender dest amt => HostBridge.sacTransfer e sender dest amt
  | .nonzero sender dest amt => if amt = 0 then ok e else HostBridge.sacTransfer e sender dest amt

/-- Shared 4-stage pool-mutator combinator (`#[only_owner]` auth → Aeneas accounting →
optional `cache.transfer_out` → `storageSet` under `PoolKey::State` → `emitEvent`). -/
def poolMutatorFlow {α β : Type}
    (poolOwner : StellarAsset.Address) (hubAsset : types.pool.HubAssetKey) (topic : String)
    (account : Result α)
    (extract : α → β × types.pool.MarketStateSnapshot × PoolTransfer × Std.I128)
    (env : EnvState) : Result (β × EnvState) := do
  let e1 ← HostBridge.requireAuth env poolOwner
  let a ← account
  let (out, snap, xfer, evAmt) := extract a
  let e2 ← xfer.run e1
  let e3 ← HostBridge.storageSet e2 .persistent marketCodec hubAsset snap
  let e4 ← HostBridge.emitEvent e3 [.symbol topic.toUTF8] (.int128 .signed evAmt.bv)
  ok (out, e4)

/-- Two-party Controller→Pool envelope: Controller transfers `amt` (`payer → poolAddr`)
before invoking the `#[only_owner]` pool mutator `inner`. -/
def withInboundSacTransfer {β : Type} (payer poolAddr : StellarAsset.Address) (amt : Int)
    (inner : EnvState → Result (β × EnvState)) (env : EnvState) : Result (β × EnvState) := do
  let e1 ← HostBridge.sacTransfer env payer poolAddr amt
  inner e1

/-- Pool-side `supply` mutator (`contracts/pool/src/lib.rs:131-134`, `ops/supply.rs:21-41`). -/
def poolSupplyFlow (poolOwner : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolSupplyEntry) :
    Result (types.pool.PoolPositionMutation × EnvState) :=
  poolMutatorFlow poolOwner entry.action.hub_asset "supply" (ops.supply.apply () entry)
    (fun (m, s) => (m, s, .none, m.actual_amount)) env

/-- Combined two-party Controller→Pool `supply` settlement (`contracts/pool/src/lib.rs:9-11`). -/
def controllerSupplyPoolFlow (poolOwner payer poolAddr : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolSupplyEntry) :
    Result (types.pool.PoolPositionMutation × EnvState) :=
  withInboundSacTransfer payer poolAddr entry.action.amount.val (poolSupplyFlow poolOwner · entry) env

/-- Alias for the combined Controller→Pool `supply` settlement flow. -/
abbrev supplyFlow := controllerSupplyPoolFlow

/-- Pool-side `withdraw` mutator (`contracts/pool/src/lib.rs:155-165`, `ops/withdraw.rs:30-51`). -/
def withdrawFlow (poolOwner poolAddr recipient : StellarAsset.Address) (isl : Bool) (env : EnvState)
    (entry : types.pool.PoolWithdrawEntry) :
    Result (ops.withdraw.WithdrawOutcome × EnvState) :=
  poolMutatorFlow poolOwner entry.action.hub_asset "withdraw" (ops.withdraw.accounting () isl entry)
    (fun o => (o, o.snapshot, .direct poolAddr recipient o.net_transfer.val, o.mutation.actual_amount)) env

/-- Pool-side `borrow` mutator (`contracts/pool/src/lib.rs:141-150`, `ops/borrow.rs:27-35`). -/
def borrowFlow (poolOwner poolAddr recipient : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolBorrowEntry) :
    Result (ops.borrow.BorrowOutcome × EnvState) :=
  poolMutatorFlow poolOwner entry.action.hub_asset "borrow" (ops.borrow.accounting () entry)
    (fun o => (o, o.snapshot, .direct poolAddr recipient o.mutation.actual_amount.val, o.mutation.actual_amount)) env

/-- Pool-side `repay` mutator (`contracts/pool/src/lib.rs:169-174`, `ops/repay.rs:25-34`). -/
def poolRepayFlow (poolOwner poolAddr payer : StellarAsset.Address) (env : EnvState)
    (action : types.pool.PoolAction) :
    Result (ops.repay.RepayOutcome × EnvState) :=
  poolMutatorFlow poolOwner action.hub_asset "repay" (ops.repay.accounting () action)
    (fun o => (o, o.snapshot, .nonzero poolAddr payer o.overpayment.val, o.mutation.actual_amount)) env

/-- Combined two-party Controller→Pool `repay` settlement (`contracts/pool/src/lib.rs:9-11`). -/
def controllerRepayPoolFlow (poolOwner payer poolAddr : StellarAsset.Address) (env : EnvState)
    (action : types.pool.PoolAction) :
    Result (ops.repay.RepayOutcome × EnvState) :=
  withInboundSacTransfer payer poolAddr action.amount.val (poolRepayFlow poolOwner poolAddr payer · action) env

/-- Alias for the combined Controller→Pool `repay` settlement flow. -/
abbrev repayFlow := controllerRepayPoolFlow

/-- Pool-side `net_settle` mutator (`contracts/pool/src/lib.rs:239-245`, `ops/net_settle.rs`). -/
def netSettleFlow (poolOwner : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolNetSettleEntry) :
    Result (types.pool.PoolNetSettleResult × EnvState) :=
  poolMutatorFlow poolOwner entry.hub_asset "net_settle" (ops.net_settle.apply () entry)
    (fun (r, s) => (r, s, .none, r.settled_amount)) env

/-- Pool-side `seize_positions` mutator (`contracts/pool/src/lib.rs:230-235`, `ops/seize.rs`). -/
def seizeFlow (poolOwner : StellarAsset.Address) (env : EnvState)
    (entry : types.pool.PoolSeizeEntry) :
    Result (types.pool.MarketStateSnapshot × EnvState) :=
  poolMutatorFlow poolOwner entry.hub_asset "seize" (ops.seize.apply () entry)
    (fun s => (s, s, .none, entry.position.scaled_amount)) env

/-- Pool-side `recapitalize` mutator (`contracts/pool/src/lib.rs:188-196`, `ops/recapitalize.rs:26-38`). -/
def poolRecapitalizeFlow (poolOwner poolAddr payer : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env : EnvState) (amount : Std.I128) :
    Result (ops.recapitalize.RecapitalizationOutcome × EnvState) :=
  poolMutatorFlow poolOwner hubAsset "recapitalize"
    (do let o ← ops.recapitalize.accounting () hubAsset amount
        let s ← market_cache.report.Cache.snapshot o.cache
        ok (o, s))
    (fun (o, s) => (o, s, .nonzero poolAddr payer o.refund.val, o.mutation.actual_amount)) env

/-- Combined two-party Controller→Pool `recapitalize` settlement (`contracts/pool/src/lib.rs:186-187`). -/
def controllerRecapitalizePoolFlow (poolOwner payer poolAddr : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env : EnvState) (amount : Std.I128) :
    Result (ops.recapitalize.RecapitalizationOutcome × EnvState) :=
  withInboundSacTransfer payer poolAddr amount.val
    (poolRecapitalizeFlow poolOwner poolAddr payer hubAsset · amount) env

/-- Alias for the combined Controller→Pool `recapitalize` settlement flow. -/
abbrev recapitalizeFlow := controllerRecapitalizePoolFlow

/-- Pool-side `create_strategy` mutator (`contracts/pool/src/lib.rs:216-224`, `ops/strategy.rs:29-48`). -/
def strategyFlow (poolOwner poolAddr receiver : StellarAsset.Address) (chargeFee : Bool)
    (env : EnvState) (action : types.pool.PoolAction) :
    Result (ops.strategy.StrategyOutcome × EnvState) :=
  poolMutatorFlow poolOwner action.hub_asset "strategy"
    (do let o ← ops.strategy.accounting () action chargeFee
        let s ← market_cache.report.Cache.snapshot o.cache
        ok (o, s))
    (fun (o, s) => (o, s, .direct poolAddr receiver o.mutation.amount_received.val, o.mutation.actual_amount)) env

/-- Pool-side `claim_revenue` mutator (`contracts/pool/src/lib.rs:253-256`, `ops/revenue.rs:21-33`). -/
def revenueFlow (poolOwner poolAddr : StellarAsset.Address) (env : EnvState)
    (hubAsset : types.pool.HubAssetKey) :
    Result (ops.revenue.RevenueOutcome × EnvState) :=
  poolMutatorFlow poolOwner hubAsset "claim_revenue"
    (do let o ← ops.revenue.accounting () hubAsset
        let s ← market_cache.report.Cache.snapshot o.cache
        ok (o, s))
    (fun (o, s) => (o, s, .nonzero poolAddr poolOwner o.mutation.actual_amount.val, o.mutation.actual_amount)) env

/-! ### `#[only_owner]` Unauthorized Atomic Rollback Theorems -/

private theorem withInboundSacTransfer_unauth_fail {β : Type}
    {payerId poolId : Auth.ContractId} {amt : Int}
    {poolOwner : SourceAccountAuth.Account} {inner : EnvState → Result (β × EnvState)}
    {env : EnvState}
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source)
    (hInner : ∀ e1, e1.state.signedAuthorization = none → e1.state.auth.frames ≠ [] →
      poolOwner ≠ e1.state.auth.source → inner e1 = .fail .panic) :
    withInboundSacTransfer (.contract payerId) (.contract poolId) amt inner env = .fail .panic := by
  unfold withInboundSacTransfer HostBridge.sacTransfer HostBridge.liftHost
  cases hS : StellarAsset.transfer env.ctx env.state (.contract payerId) (.contract poolId) none amt with
  | error _ => simp [Except.map]
  | ok st =>
    have hTr : HostBridge.sacTransfer env (.contract payerId) (.contract poolId) amt =
        ok { env with state := st } := by
      simp [HostBridge.sacTransfer, HostBridge.liftHost, hS, Except.map]
    obtain ⟨hNoS, hFr, hSrc⟩ := SacConservation.sacTransfer_contract_preserves_source_auth noSigned hTr
    simp only [Except.map, bind_ok]
    exact hInner { env with state := st } hNoS (by rw [hFr]; exact nonempty) (by rw [hSrc]; exact wrong)

private theorem poolMutator_unauth_fail {α β : Type}
    {poolOwner : SourceAccountAuth.Account} {hubAsset : types.pool.HubAssetKey}
    {topic : String} {account : Result α}
    {extract : α → β × types.pool.MarketStateSnapshot × PoolTransfer × Std.I128}
    {env : EnvState}
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    poolMutatorFlow (.account poolOwner) hubAsset topic account extract env = .fail .panic := by
  simp [poolMutatorFlow, HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem poolSupplyFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (env : EnvState) (entry : types.pool.PoolSupplyEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (poolSupplyFlow (.account poolOwner)) env entry = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

theorem controllerSupplyPoolFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (payerId poolId : Auth.ContractId) (env : EnvState) (entry : types.pool.PoolSupplyEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic
      (controllerSupplyPoolFlow (.account poolOwner) (.contract payerId) (.contract poolId))
      env entry = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back
    (withInboundSacTransfer_unauth_fail noSigned nonempty wrong (fun _ h1 h2 h3 => poolMutator_unauth_fail h1 h2 h3))

theorem withdrawFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr recipient : StellarAsset.Address) (isl : Bool)
    (env : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (withdrawFlow (.account poolOwner) poolAddr recipient isl) env entry =
      (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

theorem borrowFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr recipient : StellarAsset.Address) (env : EnvState) (entry : types.pool.PoolBorrowEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (borrowFlow (.account poolOwner) poolAddr recipient) env entry =
      (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

theorem poolRepayFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr payer : StellarAsset.Address) (env : EnvState) (action : types.pool.PoolAction)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (poolRepayFlow (.account poolOwner) poolAddr payer) env action =
      (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

theorem controllerRepayPoolFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (payerId poolId : Auth.ContractId) (env : EnvState) (action : types.pool.PoolAction)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic
      (controllerRepayPoolFlow (.account poolOwner) (.contract payerId) (.contract poolId))
      env action = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back
    (withInboundSacTransfer_unauth_fail noSigned nonempty wrong (fun _ h1 h2 h3 => poolMutator_unauth_fail h1 h2 h3))

theorem netSettleFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (env : EnvState) (entry : types.pool.PoolNetSettleEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (netSettleFlow (.account poolOwner)) env entry = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

theorem seizeFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (env : EnvState) (entry : types.pool.PoolSeizeEntry)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (seizeFlow (.account poolOwner)) env entry = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

theorem poolRecapitalizeFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr payer : StellarAsset.Address) (hubAsset : types.pool.HubAssetKey)
    (env : EnvState) (amount : Std.I128)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (poolRecapitalizeFlow (.account poolOwner) poolAddr payer hubAsset) env amount =
      (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

theorem controllerRecapitalizePoolFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (payerId poolId : Auth.ContractId) (hubAsset : types.pool.HubAssetKey)
    (env : EnvState) (amount : Std.I128)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic
      (controllerRecapitalizePoolFlow (.account poolOwner) (.contract payerId) (.contract poolId) hubAsset)
      env amount = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back
    (withInboundSacTransfer_unauth_fail noSigned nonempty wrong (fun _ h1 h2 h3 => poolMutator_unauth_fail h1 h2 h3))

theorem strategyFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr receiver : StellarAsset.Address) (chargeFee : Bool)
    (env : EnvState) (action : types.pool.PoolAction)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (strategyFlow (.account poolOwner) poolAddr receiver chargeFee) env action =
      (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

theorem revenueFlow_unauthorized_rollback (poolOwner : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState)
    (hubAsset : types.pool.HubAssetKey)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : poolOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (revenueFlow (.account poolOwner) poolAddr) env hubAsset =
      (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (poolMutator_unauth_fail noSigned nonempty wrong)

/-! ### Universal Negative / Zero / `i128::MIN` / `protocol_fee < 0` Atomic Rollback Theorems -/

private theorem poolMutator_account_fail_rolls_back {α β : Type}
    {poolOwner : StellarAsset.Address} {hubAsset : types.pool.HubAssetKey}
    {topic : String} {account : Result α}
    {extract : α → β × types.pool.MarketStateSnapshot × PoolTransfer × Std.I128}
    {env e1 : EnvState} {err : Error}
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hAcc : account = .fail err) :
    HostBridge.runAtomic (fun e _ => poolMutatorFlow poolOwner hubAsset topic account extract e) env () =
      (.fail err, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [poolMutatorFlow, hAuth, hAcc]

private theorem sacTransfer_neg_amount_fails {env : EnvState}
    {payer poolAddr : StellarAsset.Address} {amt : Int} (hNeg : amt < 0) :
    ∃ err, HostBridge.sacTransfer env payer poolAddr amt = .fail err := by
  unfold HostBridge.sacTransfer HostBridge.liftHost
  cases h : StellarAsset.transfer env.ctx env.state payer poolAddr none amt with
  | ok st =>
    have h0 := (StellarAsset.transfer_ok_elim h).1
    omega
  | error e =>
    exact ⟨_, rfl⟩

private theorem withInboundSacTransfer_neg_rolls_back {β : Type}
    {payer poolAddr : StellarAsset.Address} {amt : Int}
    (hNeg : amt < 0) (inner : EnvState → Result (β × EnvState)) (env : EnvState) :
    ∃ err, HostBridge.runAtomic (fun e _ => withInboundSacTransfer payer poolAddr amt inner e) env () =
      (.fail err, env) := by
  obtain ⟨err, hFail⟩ := sacTransfer_neg_amount_fails (env := env) (payer := payer)
    (poolAddr := poolAddr) hNeg
  refine ⟨err, HostBridge.runAtomic_fail_rolls_back ?_⟩
  simp [withInboundSacTransfer, hFail]

theorem poolSupplyFlow_neg_input_rolls_back (poolOwner : StellarAsset.Address)
    (env e1 : EnvState) (entry : types.pool.PoolSupplyEntry)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hBad : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) :
    HostBridge.runAtomic (poolSupplyFlow poolOwner) env entry =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold poolSupplyFlow poolMutatorFlow
  rw [hAuth, bind_ok, PoolAeneas.Proofs.supply_fail_neg () entry hBad, bind_fail]

theorem poolSupplyFlow_min_amount_rolls_back (poolOwner : StellarAsset.Address)
    (env e1 : EnvState) (entry : types.pool.PoolSupplyEntry)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hMin : entry.action.amount = core.num.I128.MIN) :
    HostBridge.runAtomic (poolSupplyFlow poolOwner) env entry =
      (.fail .assertionFailure, env) :=
  poolSupplyFlow_neg_input_rolls_back poolOwner env e1 entry hAuth
    (Or.inl (by rw [hMin]; decide))

theorem supplyFlow_neg_amount_rolls_back (poolOwner payer poolAddr : StellarAsset.Address)
    (env : EnvState) (entry : types.pool.PoolSupplyEntry)
    (hNeg : entry.action.amount.val < 0) :
    ∃ err, HostBridge.runAtomic (supplyFlow poolOwner payer poolAddr) env entry =
      (.fail err, env) := by
  obtain ⟨err, hFail⟩ := sacTransfer_neg_amount_fails (env := env) (payer := payer)
    (poolAddr := poolAddr) hNeg
  refine ⟨err, HostBridge.runAtomic_fail_rolls_back ?_⟩
  simp [supplyFlow, controllerSupplyPoolFlow, withInboundSacTransfer, hFail]

theorem withdrawFlow_neg_input_rolls_back (poolOwner poolAddr recipient : StellarAsset.Address)
    (isl : Bool) (env e1 : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hBad : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0 ∨
      entry.protocol_fee.val < 0) :
    HostBridge.runAtomic (withdrawFlow poolOwner poolAddr recipient isl) env entry =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold withdrawFlow poolMutatorFlow
  have hBad' : entry.protocol_fee.val < 0 ∨ entry.action.amount.val < 0 ∨
      entry.action.position.scaled_amount.val < 0 := by
    rcases hBad with h | h | h
    · exact .inr (.inl h)
    · exact .inr (.inr h)
    · exact .inl h
  rw [hAuth, bind_ok, PoolAeneas.Proofs.withdraw_fail_neg () isl entry hBad', bind_fail]

theorem withdrawFlow_min_amount_rolls_back (poolOwner poolAddr recipient : StellarAsset.Address)
    (isl : Bool) (env e1 : EnvState) (entry : types.pool.PoolWithdrawEntry)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hMin : entry.action.amount = core.num.I128.MIN) :
    HostBridge.runAtomic (withdrawFlow poolOwner poolAddr recipient isl) env entry =
      (.fail .assertionFailure, env) :=
  withdrawFlow_neg_input_rolls_back poolOwner poolAddr recipient isl env e1 entry hAuth
    (Or.inl (by rw [hMin]; decide))

theorem borrowFlow_neg_input_rolls_back (poolOwner poolAddr recipient : StellarAsset.Address)
    (env e1 : EnvState) (entry : types.pool.PoolBorrowEntry)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hBad : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) :
    HostBridge.runAtomic (borrowFlow poolOwner poolAddr recipient) env entry =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold borrowFlow poolMutatorFlow
  rw [hAuth, bind_ok, PoolAeneas.Proofs.borrow_fail_neg () entry hBad, bind_fail]

theorem borrowFlow_zero_amount_rolls_back (poolOwner poolAddr recipient : StellarAsset.Address)
    (env e1 : EnvState) (entry : types.pool.PoolBorrowEntry) (c : market_cache.Cache)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hHost : HostMarketSynced env entry.action.hub_asset c)
    (hPos : 0 ≤ entry.action.position.scaled_amount.val)
    (hz : entry.action.amount.val = 0) :
    HostBridge.runAtomic (borrowFlow poolOwner poolAddr recipient) env entry =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold borrowFlow poolMutatorFlow
  rw [hAuth, bind_ok,
    PoolAeneas.Proofs.borrow_fail_zero_synced () entry c hHost.synced hPos hz, bind_fail]

theorem borrowFlow_nonpos_amount_ne_ok (poolOwner poolAddr recipient : StellarAsset.Address)
    (env : EnvState) (entry : types.pool.PoolBorrowEntry)
    (hLe : entry.action.amount.val ≤ 0) :
    ∀ out next, borrowFlow poolOwner poolAddr recipient env entry ≠ ok (out, next) := by
  intro out next hFlow
  unfold borrowFlow poolMutatorFlow at hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨r, hBor, _⟩ := ResultLemmas.bind_eq_ok hFlow
  exact PoolAeneas.Proofs.borrow_fail_nonpos_no_ok () entry hLe r hBor

theorem poolRepayFlow_neg_input_rolls_back (poolOwner poolAddr payer : StellarAsset.Address)
    (env e1 : EnvState) (action : types.pool.PoolAction)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hBad : action.amount.val < 0 ∨ action.position.scaled_amount.val < 0) :
    HostBridge.runAtomic (poolRepayFlow poolOwner poolAddr payer) env action =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold poolRepayFlow poolMutatorFlow
  rw [hAuth, bind_ok, PoolAeneas.Proofs.repay_fail_neg () action hBad, bind_fail]

theorem repayFlow_neg_amount_rolls_back (poolOwner payer poolAddr : StellarAsset.Address)
    (env : EnvState) (action : types.pool.PoolAction)
    (hNeg : action.amount.val < 0) :
    ∃ err, HostBridge.runAtomic (repayFlow poolOwner payer poolAddr) env action =
      (.fail err, env) := by
  obtain ⟨err, hFail⟩ := sacTransfer_neg_amount_fails (env := env) (payer := payer)
    (poolAddr := poolAddr) hNeg
  refine ⟨err, HostBridge.runAtomic_fail_rolls_back ?_⟩
  simp [repayFlow, controllerRepayPoolFlow, withInboundSacTransfer, hFail]

theorem netSettleFlow_neg_input_rolls_back (poolOwner : StellarAsset.Address)
    (env e1 : EnvState) (entry : types.pool.PoolNetSettleEntry)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hBad : entry.amount.val < 0 ∨ entry.supply_position.scaled_amount.val < 0 ∨
      entry.debt_position.scaled_amount.val < 0) :
    HostBridge.runAtomic (netSettleFlow poolOwner) env entry =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold netSettleFlow poolMutatorFlow
  rw [hAuth, bind_ok, PoolAeneas.Proofs.net_settle_fail_neg () entry hBad, bind_fail]

theorem seizeFlow_neg_input_rolls_back (poolOwner : StellarAsset.Address)
    (env e1 : EnvState) (entry : types.pool.PoolSeizeEntry)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hNeg : entry.position.scaled_amount.val < 0) :
    HostBridge.runAtomic (seizeFlow poolOwner) env entry =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold seizeFlow poolMutatorFlow
  rw [hAuth, bind_ok, PoolAeneas.Proofs.seize_fail_neg () entry hNeg, bind_fail]

theorem poolRecapitalizeFlow_neg_amount_rolls_back (poolOwner poolAddr payer : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env e1 : EnvState) (amount : Std.I128)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hNeg : amount.val < 0) :
    HostBridge.runAtomic (poolRecapitalizeFlow poolOwner poolAddr payer hubAsset) env amount =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold poolRecapitalizeFlow poolMutatorFlow
  rw [hAuth, bind_ok, PoolAeneas.Proofs.recapitalize_fail_neg () hubAsset amount hNeg,
    bind_fail, bind_fail]

theorem recapitalizeFlow_neg_amount_rolls_back (poolOwner payer poolAddr : StellarAsset.Address)
    (hubAsset : types.pool.HubAssetKey) (env : EnvState) (amount : Std.I128)
    (hNeg : amount.val < 0) :
    ∃ err, HostBridge.runAtomic (recapitalizeFlow poolOwner payer poolAddr hubAsset) env amount =
      (.fail err, env) := by
  obtain ⟨err, hFail⟩ := sacTransfer_neg_amount_fails (env := env) (payer := payer)
    (poolAddr := poolAddr) hNeg
  refine ⟨err, HostBridge.runAtomic_fail_rolls_back ?_⟩
  simp [recapitalizeFlow, controllerRecapitalizePoolFlow, withInboundSacTransfer, hFail]

theorem strategyFlow_neg_input_rolls_back (poolOwner poolAddr receiver : StellarAsset.Address)
    (chargeFee : Bool) (env e1 : EnvState) (action : types.pool.PoolAction)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hBad : action.amount.val < 0 ∨ action.position.scaled_amount.val < 0) :
    HostBridge.runAtomic (strategyFlow poolOwner poolAddr receiver chargeFee) env action =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold strategyFlow poolMutatorFlow
  rw [hAuth, bind_ok, PoolAeneas.Proofs.strategy_fail_neg () action chargeFee hBad,
    bind_fail, bind_fail]

theorem strategyFlow_zero_amount_rolls_back (poolOwner poolAddr receiver : StellarAsset.Address)
    (chargeFee : Bool) (env e1 : EnvState) (action : types.pool.PoolAction)
    (c : market_cache.Cache)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e1)
    (hRenew : ops.renewed_market () action.hub_asset = ok c)
    (hPos : 0 ≤ action.position.scaled_amount.val)
    (hBps : c.params.flashloan_fee.val ≤ 10000)
    (hz : action.amount.val = 0) :
    HostBridge.runAtomic (strategyFlow poolOwner poolAddr receiver chargeFee) env action =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold strategyFlow poolMutatorFlow
  rw [hAuth, bind_ok,
    PoolAeneas.Proofs.strategy_fail_zero_synced () action chargeFee c hRenew hPos hBps hz,
    bind_fail, bind_fail]

theorem strategyFlow_nonpos_amount_ne_ok (poolOwner poolAddr receiver : StellarAsset.Address)
    (chargeFee : Bool) (env : EnvState) (action : types.pool.PoolAction)
    (hLe : action.amount.val ≤ 0) :
    ∀ out next, strategyFlow poolOwner poolAddr receiver chargeFee env action ≠ ok (out, next) := by
  intro out next hFlow
  unfold strategyFlow poolMutatorFlow at hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨a, hAcc, _⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨o, hStrat, _⟩ := ResultLemmas.bind_eq_ok hAcc
  exact PoolAeneas.Proofs.strategy_fail_nonpos_no_ok () action chargeFee hLe o hStrat

/-! ### Isolation, Storage Commit & Accounting Correspondence Theorems -/

private theorem PoolTransfer.preserves_ctx {e1 e2 : EnvState} {xfer : PoolTransfer}
    (h : xfer.run e1 = ok e2) : e2.ctx = e1.ctx := by
  cases xfer with
  | none => simp only [PoolTransfer.run, ok.injEq] at h; subst h; rfl
  | direct _ _ _ => exact HostBridge.sacTransfer_preserves_ctx h
  | nonzero _ _ amt =>
    by_cases hz : amt = 0
    · simp only [PoolTransfer.run, hz, ↓reduceIte, ok.injEq] at h; subst h; rfl
    · simp only [PoolTransfer.run, hz, ↓reduceIte] at h; exact HostBridge.sacTransfer_preserves_ctx h

private theorem PoolTransfer.preserves_persistent_other_slots {e1 e2 : EnvState} {xfer : PoolTransfer}
    (h : xfer.run e1 = ok e2) (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNonTemp : slot.durability ≠ .temporary)
    (hOutside : xfer = .none ∨ ∀ owner, slot ≠ e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) :
    e2.state.store slot = e1.state.store slot := by
  cases xfer with
  | none => simp only [PoolTransfer.run, ok.injEq] at h; subst h; rfl
  | direct _ _ _ =>
    rcases hOutside with hAbs | hOut
    · cases hAbs
    · exact HostBridge.sacTransfer_preserves_persistent_other_slots h slot hNonTemp hOut
  | nonzero _ _ amt =>
    rcases hOutside with hAbs | hOut
    · cases hAbs
    · by_cases hz : amt = 0
      · simp only [PoolTransfer.run, hz, ↓reduceIte, ok.injEq] at h; subst h; rfl
      · simp only [PoolTransfer.run, hz, ↓reduceIte] at h
        exact HostBridge.sacTransfer_preserves_persistent_other_slots h slot hNonTemp hOut

private theorem poolMutatorFlow_ok_elim {α β : Type}
    {poolOwner : StellarAsset.Address} {hubAsset : types.pool.HubAssetKey}
    {topic : String} {account : Result α}
    {extract : α → β × types.pool.MarketStateSnapshot × PoolTransfer × Std.I128}
    {env next : EnvState} {out : β}
    (hFlow : poolMutatorFlow poolOwner hubAsset topic account extract env = ok (out, next)) :
    ∃ e1 a snap xfer evAmt e2 e3,
      HostBridge.requireAuth env poolOwner = ok e1 ∧
      account = ok a ∧
      extract a = (out, snap, xfer, evAmt) ∧
      xfer.run e1 = ok e2 ∧
      HostBridge.storageSet e2 .persistent marketCodec hubAsset snap = ok e3 ∧
      HostBridge.emitEvent e3 [.symbol topic.toUTF8] (.int128 .signed evAmt.bv) = ok next := by
  unfold poolMutatorFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨a, hAcc, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := ResultLemmas.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact ⟨e1, a, (extract a).2.1, (extract a).2.2.1, (extract a).2.2.2, e2, e3,
    h1, hAcc, rfl, h2, h3, h4⟩

private theorem poolMutatorFlow_preserves_other_slots {hubAsset : types.pool.HubAssetKey}
    {topic : String} {poolOwner : StellarAsset.Address}
    {snap : types.pool.MarketStateSnapshot} {xfer : PoolTransfer} {evAmt : Std.I128}
    {env e1 e2 e3 next : EnvState}
    (h1 : HostBridge.requireAuth env poolOwner = ok e1)
    (h2 : xfer.run e1 = ok e2)
    (h3 : HostBridge.storageSet e2 .persistent marketCodec hubAsset snap = ok e3)
    (h4 : HostBridge.emitEvent e3 [.symbol topic.toUTF8] (.int128 .signed evAmt.bv) = ok next) :
    next.ctx = env.ctx ∧
    (∀ slot, slot.durability ≠ .temporary →
      (xfer = .none ∨ ∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubAsset) →
      next.state.store slot = env.state.store slot) := by
  have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
  have hCtx2 := PoolTransfer.preserves_ctx h2
  have hCtx3 := HostBridge.storageSet_preserves_ctx h3
  have hEv := HostBridge.emitEvent_preserves_ctx_and_store h4
  refine ⟨hEv.1.trans (hCtx3.trans (hCtx2.trans hCtx1)), fun slot hNonTemp hOut hNonMkt => ?_⟩
  have s4 : next.state.store slot = e3.state.store slot := congrFun hEv.2 slot
  have s3 : e3.state.store slot = e2.state.store slot :=
    HostBridge.storageSet_preserves_other_slots h3 slot (by rw [hCtx2, hCtx1]; exact hNonMkt)
  have s2 : e2.state.store slot = e1.state.store slot :=
    PoolTransfer.preserves_persistent_other_slots h2 slot hNonTemp
      (hOut.imp id fun hO owner => by rw [hCtx1]; exact hO owner)
  have s1 : e1.state.store slot = env.state.store slot :=
    HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNonTemp
  rw [s4, s3, s2, s1]

private theorem poolMutatorFlow_isolation
    {poolOwner : StellarAsset.Address} {hubAsset : types.pool.HubAssetKey}
    {topic : String}
    {env next : EnvState}
    {snap : types.pool.MarketStateSnapshot} {xfer : PoolTransfer} {evAmt : Std.I128}
    {e1 e2 e3 : EnvState}
    (h1 : HostBridge.requireAuth env poolOwner = ok e1)
    (h2 : xfer.run e1 = ok e2)
    (h3 : HostBridge.storageSet e2 .persistent marketCodec hubAsset snap = ok e3)
    (h4 : HostBridge.emitEvent e3 [.symbol topic.toUTF8] (.int128 .signed evAmt.bv) = ok next)
    (hFits : snap.hub_asset.asset < 2^64) :
    HostBridge.storageGet next .persistent marketCodec hubAsset = ok (some snap) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (xfer = .none ∨ ∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey hubAsset) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol topic.toUTF8], .int128 .signed evAmt.bv, false, true⟩] := by
  have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
  have hCtx2 := PoolTransfer.preserves_ctx h2
  have hCtx3 := HostBridge.storageSet_preserves_ctx h3
  have hGet := storageGet_after_set_and_emit h3 h4 hFits
  have hPres := (poolMutatorFlow_preserves_other_slots h1 h2 h3 h4).2
  obtain ⟨next', hEv, hList⟩ := HostBridge.emitEvent_appends e3 [.symbol topic.toUTF8] (.int128 .signed evAmt.bv)
  rw [hEv] at h4; simp only [ok.injEq] at h4; subst h4
  exact ⟨hGet, hPres, ⟨e3.state.events.toList, by rw [hList, hCtx3, hCtx2, hCtx1]⟩⟩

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
  have hCtx := HostBridge.sacTransfer_preserves_ctx hIn
  refine ⟨fun slot hNonTemp hNonSac hNonMkt => ?_, by
    obtain ⟨prior, hEv⟩ := hPoolIso.2
    exact ⟨prior, by rw [hCtx] at hEv; exact hEv⟩⟩
  rw [hPoolIso.1 slot hNonTemp (by intro owner; rw [hCtx]; exact hNonSac owner) (by rw [hCtx]; exact hNonMkt),
    HostBridge.sacTransfer_preserves_persistent_other_slots hIn slot hNonTemp hNonSac]

theorem poolSupplyFlow_accounting_and_isolation (poolOwner : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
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
  obtain ⟨e1, ⟨mut', snap⟩, _, _, _, e2, e3, h1, hSup, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  obtain ⟨hA, hfit⟩ := PoolAeneas.Proofs.supply_fit_of_ok () entry c hHost.synced hinv hdec (mutation, snap) hSup
  have hSum := PoolAeneas.Proofs.supply_summary_holds () entry c hHost.synced hinv hdec hA hfit
    (mutation, snap) hSup
  obtain ⟨_, _, _, c', _, _, _, _, _, _, _, _, hSnap, hInv', _, _, hCeq, _⟩ :=
    PoolAeneas.Proofs.supply_apply_spec () entry c hHost.synced hinv hdec hA hfit
      (mutation, snap) hSup
  dsimp only at hSnap
  have hFits : snap.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, show c'.hub_asset = c.hub_asset by rw [hCeq],
      hHost.hub_asset_eq]
    exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  rw [hSnap] at hGet
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2, ⟨c', hInv', hGet⟩,
    fun slot hNT hNonMkt => hSlot slot hNT (.inl rfl) hNonMkt, hEv⟩

theorem supplyFlow_accounting_and_isolation (poolOwner payer poolAddr : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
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
  obtain ⟨e1, hIn, hPool⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨h1, h2, h3, h4, h5, hGet, hSlot, hEv⟩ :=
    poolSupplyFlow_accounting_and_isolation poolOwner e1 next entry c (hHost.after_sacTransfer hIn)
      hinv hdec mutation hPool
  have hIso := inbound_then_pool_effects_isolated hIn ⟨fun slot hNT _ hM => hSlot slot hNT hM, hEv⟩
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
  obtain ⟨e1, out', _, _, _, e2, e3, h1, hWd, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  have hSum := PoolAeneas.Proofs.withdraw_summary_partial_nofit () isl entry c hHost.synced hinv hdec
    out hWd
  have hPoolInv := PoolAeneas.Proofs.withdraw_poolInv_nofit () isl entry c hHost.synced hinv hdec
    out hWd
  have hfit := PoolAeneas.Proofs.withdraw_fit_of_ok () isl entry c hHost.synced out hWd
  have hWdSpec := PoolAeneas.Proofs.withdraw_accounting_spec () isl entry c hHost.synced hinv hdec
    hfit out hWd
  have hSnap : out.snapshot = PoolAeneas.Proofs.snapOf out.cache :=
    hWdSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1
  have hHubEq : out.cache.hub_asset = c.hub_asset := by
    have hCeq := hWdSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2
    rw [hCeq]
  have hFits : out.snapshot.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, hHubEq, hHost.hub_asset_eq]
    exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2.1, hSum.2.2.2.2.2.1,
    hSum.2.2.2.2.2.2, hPoolInv, hGet, fun slot hNT hSac hM => hSlot slot hNT (.inr hSac) hM, hEv⟩

theorem borrowFlow_accounting_and_isolation (poolOwner poolAddr recipient : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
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
  obtain ⟨e1, out', _, _, _, e2, e3, h1, hBor, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  have hA := PoolAeneas.Proofs.borrow_fit_of_ok () entry c hHost.synced hdec out hBor
  have hSum := PoolAeneas.Proofs.borrow_summary_holds () entry c hHost.synced hinv hdec hA out hBor
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, hSnap, _, _, _, hCeq, _⟩ :=
    PoolAeneas.Proofs.borrow_accounting_spec () entry c hHost.synced hinv hdec hA out hBor
  have hFits : out.snapshot.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, show out.cache.hub_asset = c.hub_asset by rw [hCeq],
      hHost.hub_asset_eq]
    exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  exact ⟨hSum.1, hSum.2.1, hSum.2.2.1, hSum.2.2.2.1, hSum.2.2.2.2, hGet,
    fun slot hNT hSac hM => hSlot slot hNT (.inr hSac) hM, hEv⟩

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
  obtain ⟨e1, out', _, _, _, e2, e3, h1, hRep, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  have hSum := PoolAeneas.Proofs.repay_summary_holds_nofit () action c hHost.synced hinv hdec
    out hRep
  have hfit := PoolAeneas.Proofs.repay_fit_of_ok () action c hHost.synced out hRep
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, hSnap, _, _, _, hCeq⟩ :=
    PoolAeneas.Proofs.repay_accounting_spec () action c hHost.synced hinv hdec hfit out hRep
  have hFits : out.snapshot.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, show out.cache.hub_asset = c.hub_asset by rw [hCeq],
      hHost.hub_asset_eq]
    exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  exact ⟨hSum.1, hSum.2, hGet, fun slot hNT hSac hM => hSlot slot hNT (.inr hSac) hM, hEv⟩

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
  obtain ⟨e1, hIn, hPool⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨h1, h2, hGet, hSlot, hEv⟩ :=
    poolRepayFlow_accounting_and_isolation poolOwner poolAddr payer e1 next action c
      (hHost.after_sacTransfer hIn) hinv hdec out hPool
  have hIso := inbound_then_pool_effects_isolated hIn ⟨hSlot, hEv⟩
  exact ⟨h1, h2, hGet, hIso.1, hIso.2⟩

theorem netSettleFlow_accounting_and_isolation (poolOwner : StellarAsset.Address)
    (env next : EnvState) (entry : types.pool.PoolNetSettleEntry)
    (c : market_cache.Cache) (hHost : HostMarketSynced env entry.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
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
  obtain ⟨e1, ⟨res', snap⟩, _, _, _, e2, e3, h1, hNS, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  obtain ⟨hfitS, hfitD⟩ := PoolAeneas.Proofs.net_settle_fit_of_ok () entry c hHost.synced (res, snap) hNS
  obtain ⟨_, _, _, hg0, hgle, hns0, hnsle, hnd0, hndle, hpos, hzero, _, hidx,
    c', hSnap, hinv', h09, hsup', hbor', hc'eq⟩ :=
    PoolAeneas.Proofs.net_settle_apply_spec () entry c hHost.synced hinv hdec hfitS hfitD
      (res, snap) hNS
  dsimp only at hSnap
  have hCeil' : PoolAeneas.Proofs.ValueCeil c' := by
    have hsi := hinv.si_lo; have hbi := hinv.bi_lo
    refine hV.of_le
      (by rw [show c'.supply_index = c.supply_index by rw [hc'eq]]; exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega))
      (by rw [show c'.borrow_index = c.borrow_index by rw [hc'eq]]; exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega))
  have hFits : snap.hub_asset.asset < 2^64 := by
    rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, show c'.hub_asset = c.hub_asset by rw [hc'eq],
      hHost.hub_asset_eq]
    exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  rw [hSnap] at hGet
  exact ⟨hg0, hgle, hns0, hnsle, hnd0, hndle, hpos, hzero,
    by rw [hidx]; exact PoolAeneas.Proofs.indexOf_inRange hinv,
    ⟨c', hinv', hinv'.shares, hCeil', hinv'.cash, by rw [hc'eq], h09, hsup', hbor', hGet⟩,
    fun slot hNT hM => hSlot slot hNT (.inl rfl) hM, hEv⟩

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
  obtain ⟨e1, snap', _, _, _, e2, e3, h1, hSz, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  obtain ⟨hp0, c', hsnap, hinv', hcash, hdep, hbor⟩ :=
    PoolAeneas.Proofs.seize_apply_spec () entry c hHost.synced hinv hV.supply_value_fits snap hSz
  have hHubEq : c'.hub_asset = c.hub_asset := by
    cases hside : entry.side with
    | Deposit => rw [(hdep hside).2]
    | Borrow => rw [(hbor hside).2.2]
  have hCeil' : PoolAeneas.Proofs.ValueCeil c' := by
    have hsh := hinv.shares; unfold PoolAeneas.Proofs.SharesInv at hsh; have hbi := hinv.bi_lo
    cases hside : entry.side with
    | Deposit =>
      obtain ⟨_, hce⟩ := hdep hside
      exact hV.of_le (by rw [show c'.supplied = c.supplied by rw [hce], show c'.supply_index = c.supply_index by rw [hce]])
        (by rw [show c'.borrowed = c.borrowed by rw [hce], show c'.borrow_index = c.borrow_index by rw [hce]])
    | Borrow =>
      obtain ⟨hb, hsile, hce⟩ := hbor hside
      exact hV.of_le (by rw [show c'.supplied = c.supplied by rw [hce]]; exact Int.mul_le_mul_of_nonneg_left hsile (by omega))
        (by rw [show c'.borrow_index = c.borrow_index by rw [hce]]; exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega))
  have hFits : snap.hub_asset.asset < 2^64 := by
    rw [hsnap]; simp only [PoolAeneas.Proofs.snapOf, hHubEq, hHost.hub_asset_eq]; exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  exact ⟨hp0, hGet, ⟨c', hsnap, hinv', hinv'.shares, hCeil', hinv'.cash, hcash,
    fun hs => ⟨(hdep hs).1, by rw [(hdep hs).2]⟩, fun hs => ⟨(hbor hs).1, (hbor hs).2.1⟩⟩,
    fun slot hNT hM => hSlot slot hNT (.inl rfl) hM, hEv⟩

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
  obtain ⟨e1, ⟨out', snap⟩, _, _, _, e2, e3, h1, hAcc, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  obtain ⟨out'', hRec, hSnap⟩ := ResultLemmas.bind_eq_ok hAcc
  rw [snapshot_eq, bind_ok, ok.injEq, Prod.mk.injEq] at hSnap
  obtain ⟨hOutEq, hSnapEq⟩ := hSnap
  rw [hOutEq] at hRec hSnapEq
  rw [← hSnapEq] at h3
  obtain ⟨hamt, hsf, hact0, hactle, href, hcash, hCeq, hinv'⟩ :=
    PoolAeneas.Proofs.recapitalize_accounting_spec () hubAsset amount c hHost.synced hinv out hRec
  have hCeil' := PoolAeneas.Proofs.recapitalize_keeps_ceiling () hubAsset amount c hHost.synced
    hinv hV out hRec
  have hFits : (PoolAeneas.Proofs.snapOf out.cache).hub_asset.asset < 2^64 := by
    simp only [PoolAeneas.Proofs.snapOf, show out.cache.hub_asset = c.hub_asset by rw [hCeq],
      hHost.hub_asset_eq]
    exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  exact ⟨hamt, hsf, hact0, hactle, by omega, href, hcash, hinv', hinv'.shares, hCeil', hGet,
    fun slot hNT hSac hM => hSlot slot hNT (.inr hSac) hM, hEv⟩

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
  obtain ⟨e1, hIn, hPool⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨h1, h2, h3, h4, h5, h6, h7, h8, h9, h10, hGet, hSlot, hEv⟩ :=
    poolRecapitalizeFlow_accounting_and_isolation poolOwner poolAddr payer hubAsset e1 next amount
      c (hHost.after_sacTransfer hIn) hinv hV out hPool
  have hIso := inbound_then_pool_effects_isolated hIn ⟨hSlot, hEv⟩
  exact ⟨h1, h2, h3, h4, h5, h6, h7, h8, h9, h10, hGet, hIso.1, hIso.2⟩

theorem strategyFlow_accounting_and_isolation (poolOwner poolAddr receiver : StellarAsset.Address)
    (chargeFee : Bool) (env next : EnvState) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hHost : HostMarketSynced env action.hub_asset c)
    (hinv : PoolAeneas.Proofs.PoolInv c) (hpar : PoolAeneas.Proofs.ParamsOk c)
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
  obtain ⟨e1, ⟨out', snap⟩, _, _, _, e2, e3, h1, hAcc, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  obtain ⟨out'', hStrat, hSnap⟩ := ResultLemmas.bind_eq_ok hAcc
  rw [snapshot_eq, bind_ok, ok.injEq, Prod.mk.injEq] at hSnap
  obtain ⟨hOutEq, hSnapEq⟩ := hSnap
  rw [hOutEq] at hStrat hSnapEq
  rw [← hSnapEq] at h3
  have hA := PoolAeneas.Proofs.strategy_fit_of_ok () action chargeFee c hHost.synced hpar.1 out hStrat
  obtain ⟨hamt, hpos, _, hf0, hfle, hfz, minted, _, hm0, hpos', hact, hrec, hidx, hdec',
    hinv', _, _, hcash, hCeq, _⟩ :=
    PoolAeneas.Proofs.strategy_accounting_spec () action chargeFee c hHost.synced hinv hpar hA
      out hStrat
  have hCeil' := PoolAeneas.Proofs.strategy_keeps_ceiling () action chargeFee c hHost.synced
    hinv hpar hA out hStrat
  have hFits : (PoolAeneas.Proofs.snapOf out.cache).hub_asset.asset < 2^64 := by
    simp only [PoolAeneas.Proofs.snapOf, show out.cache.hub_asset = c.hub_asset by rw [hCeq],
      hHost.hub_asset_eq]
    exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  exact ⟨hamt, hpos, hf0, hfle, hfz, by omega, hact, hrec,
    by rw [hidx]; exact PoolAeneas.Proofs.indexOf_inRange hinv,
    by rw [hdec']; exact hpar.1,
    hcash, hinv', hinv'.shares, hCeil', hGet, fun slot hNT hSac hM => hSlot slot hNT (.inr hSac) hM, hEv⟩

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
  obtain ⟨e1, ⟨out', snap⟩, _, _, _, e2, e3, h1, hAcc, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  cases hExt
  obtain ⟨out'', hRev, hSnap⟩ := ResultLemmas.bind_eq_ok hAcc
  rw [snapshot_eq, bind_ok, ok.injEq, Prod.mk.injEq] at hSnap
  obtain ⟨hOutEq, hSnapEq⟩ := hSnap
  rw [hOutEq] at hRev hSnapEq
  rw [← hSnapEq] at h3
  have hfit := hV.revenue_fits hinv.shares (by have := hinv.si_lo; omega)
  obtain ⟨T, c1, _, hcr, hact0, hactle, _, hcash, hCeq, hinv', h09⟩ :=
    PoolAeneas.Proofs.revenue_accounting_spec () hubAsset c hHost.synced hinv hdec hfit out hRev
  have hc1Fields : c1.cash = c.cash ∧ c1.hub_asset = c.hub_asset := by
    obtain ⟨_, _, _, _, _, hz, hp⟩ := hcr
    rcases lt_or_eq_of_le hact0 with hpos | he
    · obtain ⟨_, _, _, _, _, hce, _⟩ := hp hpos; exact ⟨by rw [hce], by rw [hce]⟩
    · rw [hz he.symm]; exact ⟨rfl, rfl⟩
  have hCeil' := PoolAeneas.Proofs.revenue_keeps_ceiling () hubAsset c hHost.synced hinv hdec hV
    out hRev
  have hFits : (PoolAeneas.Proofs.snapOf out.cache).hub_asset.asset < 2^64 := by
    simp only [PoolAeneas.Proofs.snapOf, show out.cache.hub_asset = c1.hub_asset by rw [hCeq],
      hc1Fields.2, hHost.hub_asset_eq]
    exact hHost.asset_fits
  obtain ⟨hGet, hSlot, hEv⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
  exact ⟨hact0, hactle, by rw [hcash, hc1Fields.1], hinv', hinv'.shares, hCeil', h09, hGet,
    fun slot hNT hSac hM => hSlot slot hNT (.inr hSac) hM, hEv⟩

/-! ## 3. SAC Token Balance Conservation (`sacTransfer` & `tokenTransferFrom`) -/

/-- Mathematical token balance stored in a contract's persistent SAC balance slot
(`0` when the entry is absent). -/
abbrev sacBalanceVal := SacConservation.sacBalanceVal

/-- Uniform two-party SAC contract-balance conservation predicate for net transfer `delta`. -/
abbrev SacConservesDelta (_env next : EnvState) (fromId toId : Auth.ContractId) (delta : Int)
    (fromOpt toOpt : Option SacContractBalance.BalanceValue) : Prop :=
  0 ≤ delta ∧
  ∃ fromOpt' toOpt',
    SacContractBalance.read next.ctx.storage next.state.store fromId = .ok fromOpt' ∧
    SacContractBalance.read next.ctx.storage next.state.store toId = .ok toOpt' ∧
    (fromId ≠ toId →
      sacBalanceVal fromOpt' = sacBalanceVal fromOpt - delta ∧
      sacBalanceVal toOpt' = sacBalanceVal toOpt + delta) ∧
    (fromId = toId →
      sacBalanceVal fromOpt' = sacBalanceVal fromOpt ∧
      sacBalanceVal toOpt' = sacBalanceVal toOpt) ∧
    sacBalanceVal fromOpt' + sacBalanceVal toOpt' =
      sacBalanceVal fromOpt + sacBalanceVal toOpt

private theorem sacRead_congr_slot {ctx : LedgerState.StorageContext}
    {s1 s2 : LedgerState.Store} {owner : Auth.ContractId}
    (hEq : s2 (ctx.slot .persistent (SacContractBalance.key owner)) =
           s1 (ctx.slot .persistent (SacContractBalance.key owner))) :
    SacContractBalance.read ctx s2 owner = SacContractBalance.read ctx s1 owner :=
  SacContractBalance.read_congr_slot hEq

/-- Core SAC contract-to-contract balance conservation for `HostBridge.sacTransfer`. -/
theorem sacTransfer_contract_conserves_sum {env next : EnvState}
    {fromId toId : Auth.ContractId} {amt : Int}
    {fromOpt toOpt : Option SacContractBalance.BalanceValue}
    (hT : HostBridge.sacTransfer env (.contract fromId) (.contract toId) amt = ok next)
    (hFrom : SacContractBalance.read env.ctx.storage env.state.store fromId = .ok fromOpt)
    (hTo : SacContractBalance.read env.ctx.storage env.state.store toId = .ok toOpt) :
    SacConservesDelta env next fromId toId amt fromOpt toOpt :=
  SacConservation.sacTransfer_contract_conserves_sum hT hFrom hTo

/-- Core SAC contract-to-contract balance conservation for `HostBridge.tokenTransferFrom`
(used by `flashLoanHostFlow`'s pull-based `collect_repayment`). -/
theorem tokenTransferFrom_contract_conserves_sum {env next : EnvState}
    {spender : StellarAsset.Address} {ownerId destId : Auth.ContractId} {amt : Int}
    {ownerOpt destOpt : Option SacContractBalance.BalanceValue}
    (hT : HostBridge.tokenTransferFrom env spender (.contract ownerId) (.contract destId) amt = ok next)
    (hOwner : SacContractBalance.read env.ctx.storage env.state.store ownerId = .ok ownerOpt)
    (hDest : SacContractBalance.read env.ctx.storage env.state.store destId = .ok destOpt) :
    SacConservesDelta env next ownerId destId amt ownerOpt destOpt :=
  SacConservation.tokenTransferFrom_contract_conserves_sum hT hOwner hDest

/-- `HostBridge.tokenTransferFrom` between contract addresses preserves every non-temporary
storage slot outside `SacContractBalance.key` (allowance deduction touches only `.temporary`). -/
theorem tokenTransferFrom_contract_preserves_persistent_other_slots {env next : EnvState}
    {spender : StellarAsset.Address} {ownerId destId : Auth.ContractId} {amt : Int}
    (hT : HostBridge.tokenTransferFrom env spender (.contract ownerId) (.contract destId) amt = ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNonTemp : slot.durability ≠ .temporary)
    (hOutside : ∀ addr, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key addr)) :
    next.state.store slot = env.state.store slot :=
  SacConservation.tokenTransferFrom_contract_preserves_persistent_other_slots hT slot hNonTemp hOutside

/-- Self-transfer balance conservation for `HostBridge.sacTransfer` over any
`StellarAsset.Address` (classic account or contract). -/
theorem sacTransfer_self_preserves_balance {env next : EnvState}
    {who : StellarAsset.Address} {amt before : Int}
    (hT : HostBridge.sacTransfer env who who amt = ok next)
    (hBefore : StellarAsset.rawBalance env.ctx env.state who = .ok (before, env.state)) :
    0 ≤ amt ∧ 0 ≤ before ∧
    ∃ afterState, StellarAsset.rawBalance next.ctx next.state who = .ok (before, afterState) :=
  SacConservation.sacTransfer_self_preserves_balance hT hBefore

/-- Extract `SacContractBalance.read` directly from a successful `HostBridge.tokenBalance`
on a contract address without requiring a prior read hypothesis. -/
theorem tokenBalance_reads_contract_val_fresh {env next : EnvState}
    {id : Auth.ContractId} {bal : Int}
    (hBal : HostBridge.tokenBalance env (.contract id) = ok (bal, next)) :
    ∃ opt,
      SacContractBalance.read env.ctx.storage env.state.store id = .ok opt ∧
      bal = sacBalanceVal opt ∧
      ∀ owner opt',
        SacContractBalance.read env.ctx.storage env.state.store owner = .ok opt' →
        SacContractBalance.read next.ctx.storage next.state.store owner = .ok opt' := by
  have hRead : ∃ opt, SacContractBalance.read env.ctx.storage env.state.store id = .ok opt := by
    obtain ⟨pSt, hb, _⟩ := HostBridge.liftHost_val_env_ok hBal
    obtain ⟨live, hExt, hRaw, _⟩ := StellarAsset.balance_extends_ttl hb
    have hLiveStore := (StellarAsset.extend_preserves_fields hExt).1
    obtain ⟨⟨_, _⟩, hCb, _⟩ := SacContractBalance.map_eq_ok hRaw
    unfold SacContractBalance.balance at hCb
    obtain ⟨rawOpt, hRawRead, hCb⟩ := SacContractBalance.successfulBind hCb
    rw [hLiveStore] at hRawRead
    cases rawOpt with
    | none =>
      refine ⟨none, ?_⟩
      unfold SacContractBalance.read
      rw [hRawRead]
      simp [Option.mapM, Pure.pure, Except.pure, Bind.bind, Except.bind]
    | some raw =>
      obtain ⟨_, _, hCb⟩ := SacContractBalance.successfulBind hCb
      obtain ⟨v, hDec, _⟩ := SacContractBalance.successfulBind hCb
      refine ⟨some v, ?_⟩
      unfold SacContractBalance.read
      rw [hRawRead]
      simp [Option.mapM, Functor.map, Except.map, hDec, Bind.bind, Except.bind]
  obtain ⟨opt, hOpt⟩ := hRead
  exact ⟨opt, hOpt, SacConservation.tokenBalance_reads_contract_val hBal hOpt⟩

private theorem tokenTransferFrom_owner_read_exists {env next : EnvState}
    {spender : StellarAsset.Address} {ownerId destId : Auth.ContractId} {amt : Int}
    (hT : HostBridge.tokenTransferFrom env spender (.contract ownerId) (.contract destId) amt = ok next) :
    ∃ ownerOpt, SacContractBalance.read env.ctx.storage env.state.store ownerId = .ok ownerOpt := by
  obtain ⟨st, hTr, rfl⟩ := HostBridge.tokenTransferFrom_elim hT
  obtain ⟨hNonneg, _, live, allowStore, _, _, _, hAuth, hExt, hAllow, hSpend, _, _, _⟩ :=
    StellarAsset.transferFrom_ok_elim hTr
  obtain ⟨spentStore, hSpendSt, _⟩ := SacContractBalance.map_eq_ok hSpend
  obtain ⟨prevOpt, _, hR1, _, _, _, _⟩ := SacContractBalance.spend_bal_effect hNonneg hSpendSt
  have hNonTemp : (env.ctx.storage.slot .persistent (SacContractBalance.key ownerId)).durability ≠ .temporary := by
    simp [Storage.Context.slot]
  have hAllowSlot := SacAllowance.spend_preserves_non_temp hAllow _ hNonTemp
  have hExtSlot := congrFun (StellarAsset.extend_preserves_fields hExt).1
    (env.ctx.storage.slot .persistent (SacContractBalance.key ownerId))
  have hAuthSlot := (LedgerState.authorizeAddressOpt_default_preserves hAuth).2
    (env.ctx.storage.slot .persistent (SacContractBalance.key ownerId)) fun key hEq =>
      hNonTemp (hEq ▸ LedgerState.nonceSlot_durability key)
  refine ⟨prevOpt, ?_⟩
  rw [SacContractBalance.read_congr_slot (by rw [hAllowSlot, hExtSlot, hAuthSlot] :
      allowStore (env.ctx.storage.slot .persistent (SacContractBalance.key ownerId)) =
      env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key ownerId))) |>.symm]
  exact hR1

/-! ## 4. Real `flashLoanHostFlow` over Aeneas `ops.synced_market`, `ops.flash.terms` & `ops.flash.finalize` -/

/-- Host-level `require_wasm_receiver` check (`common/src/validation.rs:75-81`,
`contracts/pool/src/ops/flash.rs:49`): faithfully checks ONLY `AddressExecutable.lookup`
against `env.ctx.ttlContext` and `env.state.contractTtl`, requiring `receiverId` to resolve
to a deployed `.wasm` contract (without artificially rejecting `receiverId = poolId`, which
naturally fails `flash.rs:60-61`'s `require_balance(postPayoutBal == terms.balance_after_payout)`). -/
def requireWasmReceiver (env : EnvState) (receiverId : Auth.ContractId) : Result Unit := do
  match AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
      (.contract receiverId) with
  | .ok (some (.wasm _)) => ok ()
  | _ => fail .assertionFailure

private theorem requireWasmReceiver_ok {env : EnvState} {receiverId : Auth.ContractId}
    (hWasm : ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm h))) :
    requireWasmReceiver env receiverId = ok () := by
  obtain ⟨h, hLk⟩ := hWasm
  simp [requireWasmReceiver, hLk]

private theorem requireWasmReceiver_fail {env : EnvState} {receiverId : Auth.ContractId}
    (hNotWasm : ¬ ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm h))) :
    requireWasmReceiver env receiverId = .fail .assertionFailure := by
  unfold requireWasmReceiver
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

private theorem requireWasmReceiver_cases (env : EnvState) (receiverId : Auth.ContractId) :
    requireWasmReceiver env receiverId = ok () ∨
    requireWasmReceiver env receiverId = .fail .assertionFailure := by
  by_cases h : ∃ hHash : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm hHash))
  · exact .inl (requireWasmReceiver_ok h)
  · exact .inr (requireWasmReceiver_fail h)

private theorem requireWasmReceiver_of_ok {env : EnvState} {receiverId : Auth.ContractId}
    {u : Unit} (hOk : requireWasmReceiver env receiverId = ok u) :
    ∃ hHash : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext env.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm hHash)) := by
  unfold requireWasmReceiver at hOk
  cases hLk : AddressExecutable.lookup (fun _ => .ok false) env.ctx.ttlContext
      env.state.contractTtl (.contract receiverId) with
  | error _ => simp [hLk] at hOk
  | ok opt =>
    cases opt with
    | none => simp [hLk] at hOk
    | some ex =>
      cases ex with
      | wasm hHash => exact ⟨hHash, rfl⟩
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
  requireWasmReceiver e0 receiverId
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
  simp [flashLoanHostFlow, HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

/-- **Non-WASM receiver rejection & rollback (`contracts/pool/src/ops/flash.rs:49`,
`common/src/validation.rs:75-81`):** If `AddressExecutable.lookup` does not resolve
`receiverId` to a `.wasm` executable (e.g., missing contract, `.stellarAsset`, or access error),
`flashLoanHostFlow` fails before any transfer and `HostBridge.runAtomic` restores `env`. -/
theorem flashLoanHostFlow_non_wasm_receiver_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 : EnvState) (req : FlashLoanRequest)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hNotWasm : ¬ ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) e0.ctx.ttlContext e0.state.contractTtl
        (.contract receiverId) = .ok (some (.wasm h))) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [flashLoanHostFlow, hAuth, requireWasmReceiver_fail hNotWasm]

private theorem flash_terms_balance_after_payout_of_ok
    {amount : Std.I128} {fee_bps : Std.U32} {pre : Std.I128} {terms : ops.flash.FlashTerms}
    (hTerms : ops.flash.terms () amount fee_bps pre = ok terms) :
    terms.balance_after_payout.val = pre.val - amount.val := by
  unfold ops.flash.terms at hTerms
  obtain ⟨_, _, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨_, _, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨_, _, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨_, _, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨_, _, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨oSub, hOptSub, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨balOut, hSub, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨_, _, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨_, _, hRet⟩ := ResultLemmas.bind_eq_ok hTerms
  simp only [ok.injEq] at hRet; subst hRet
  simp only [lift, ok.injEq] at hOptSub
  subst oSub
  have hs := core.num.checked_sub_IScalar_bv_spec pre amount
  cases hchk : I128.checked_sub pre amount with
  | none =>
    rw [show core.num.checked_sub_IScalar pre amount = none from hchk] at hs
    rw [hchk] at hSub
    simp only [core.option.Option.unwrap_or_else,
      ops.flash.terms.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hSub
    exact absurd hSub (fun hf => by simp at hf)
  | some v =>
    rw [show core.num.checked_sub_IScalar pre amount = some v from hchk] at hs
    rw [hchk] at hSub
    simp only [core.option.Option.unwrap_or_else, ok.injEq] at hSub
    subst hSub
    exact hs.2.2.1

/-- **Faithful self-receiver (`receiverId = poolId`) failure at `flash.rs:60-61` balance check
& atomic rollback:** Even when `poolId` is itself a valid deployed `.wasm` contract passing
`requireWasmReceiver`, `sacTransfer poolId poolId amount` leaves `postPayoutBal = preBal`
unchanged while `terms.balance_after_payout = preBal - amount < preBal`, so the post-payout
`require_balance` check (`flash.rs:60-61`) fails with `.assertionFailure` and
`HostBridge.runAtomic` restores `env`. -/
theorem flashLoanHostFlow_self_receiver_fails_balance_check_rolls_back
    (poolOwner : StellarAsset.Address) (poolId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 e1 e2 e3 : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (preBal postPayoutBal : Int) (preBalI128 : Std.I128) (terms : ops.flash.FlashTerms)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hRecvWasm : ∃ h : ContractTtl.Hash,
      AddressExecutable.lookup (fun _ => .ok false) e0.ctx.ttlContext e0.state.contractTtl
        (.contract poolId) = .ok (some (.wasm h)))
    (hAmtPos : 0 < req.amount.val)
    (hHost : HostMarketSynced env req.hubAsset c)
    (hFlash : c.params.is_flashloanable = true)
    (hReserves : req.amount.val ≤ c.cash.val)
    (hPre : HostBridge.tokenBalance e0 (.contract poolId) = ok (preBal, e1))
    (hI128 : IScalar.tryMkOpt .I128 preBal = some preBalI128)
    (hTerms : ops.flash.terms () req.amount c.params.flashloan_fee preBalI128 = ok terms)
    (hPay : HostBridge.sacTransfer e1 (.contract poolId) (.contract poolId) req.amount.val = ok e2)
    (hBal : HostBridge.tokenBalance e2 (.contract poolId) = ok (postPayoutBal, e3)) :
    postPayoutBal ≠ terms.balance_after_payout.val ∧
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId poolId callbackBody) env req =
      (.fail .assertionFailure, env) := by
  obtain ⟨poolOpt0, hPoolE0, hBal0Eq, hPresE1⟩ := tokenBalance_reads_contract_val_fresh hPre
  obtain ⟨_, poolOpt2, _, hPoolE2, _, _, hSelf, _⟩ :=
    sacTransfer_contract_conserves_sum hPay (hPresE1 poolId poolOpt0 hPoolE0) (hPresE1 poolId poolOpt0 hPoolE0)
  have hPool2Eq : sacBalanceVal poolOpt2 = preBal := (hSelf rfl).1.trans hBal0Eq.symm
  obtain ⟨hBal1Eq, _⟩ := SacConservation.tokenBalance_reads_contract_val hBal hPoolE2
  have hPostEqPre : postPayoutBal = preBal := hBal1Eq.trans hPool2Eq
  have hPreI128 : preBalI128.val = preBal := by
    have hEq := IScalar.tryMkOpt_eq .I128 preBal
    rw [hI128] at hEq
    exact hEq.1
  have hOutEq : terms.balance_after_payout.val = preBal - req.amount.val := by
    rw [flash_terms_balance_after_payout_of_ok hTerms, hPreI128]
  have hMismatch : postPayoutBal ≠ terms.balance_after_payout.val := by omega
  refine ⟨hMismatch, HostBridge.runAtomic_fail_rolls_back ?_⟩
  unfold flashLoanHostFlow
  rw [hAuth, bind_ok, requireWasmReceiver_ok hRecvWasm, bind_ok,
    require_positive_amount_ok hAmtPos, bind_ok, hHost.synced, bind_ok,
    show massert (c.params.is_flashloanable = true) = ok () by simp [massert, hFlash], bind_ok,
    require_reserves_ok hReserves, bind_ok, hPre, bind_ok]
  change (Std.bind (Result.ofOption (IScalar.tryMkOpt .I128 preBal) .integerOverflow) _) = _
  rw [show Result.ofOption (IScalar.tryMkOpt .I128 preBal) .integerOverflow = ok preBalI128 by
      simp [Result.ofOption, hI128],
    bind_ok, hTerms, bind_ok, hPay, bind_ok, hBal, bind_ok]
  change (Std.bind (massert (postPayoutBal = terms.balance_after_payout.val)) _) = _
  rw [show massert (postPayoutBal = terms.balance_after_payout.val) = .fail .assertionFailure by
      simp [massert, hMismatch],
    bind_fail]

/-- **Universal self-receiver impossibility:** for ANY environment, owner, callback, and
request, `flashLoanHostFlow` with `receiverId = poolId` can never return `ok`. -/
theorem flashLoanHostFlow_self_receiver_ne_ok
    (poolOwner : StellarAsset.Address) (poolId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env : EnvState) (req : FlashLoanRequest) :
    ∀ out next, flashLoanHostFlow poolOwner poolId poolId callbackBody env req ≠ ok (out, next) := by
  intro out next hFlow
  unfold flashLoanHostFlow at hFlow
  obtain ⟨e0, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨uPos, hPos, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨c, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨preBal, e1⟩, hPre, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨preBalI128, hOpt, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨terms, hTerms, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e2, hPay, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨postPayoutBal, e3⟩, hBal, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, hChk, _⟩ := ResultLemmas.bind_eq_ok hFlow
  have hAmtPos : 0 < req.amount.val := PoolAeneas.Proofs.positive_of_ok () req.amount uPos hPos
  have hChkEq : postPayoutBal = terms.balance_after_payout.val := ResultLemmas.massert_eq_ok hChk
  have hPreI128 : preBalI128.val = preBal := by
    cases hTry : IScalar.tryMkOpt .I128 preBal with
    | none => simp [hTry, Result.ofOption, Result.fail_eq_vis] at hOpt
    | some v =>
      simp only [hTry, Result.ofOption, ok.injEq] at hOpt; subst hOpt
      exact (IScalar.tryMkOpt_eq .I128 preBal |> fun h => by rw [hTry] at h; exact h.1)
  obtain ⟨poolOpt0, hPoolE0, hBal0Eq, hPresE1⟩ := tokenBalance_reads_contract_val_fresh hPre
  obtain ⟨_, poolOpt2, _, hPoolE2, _, _, hSelf, _⟩ :=
    sacTransfer_contract_conserves_sum hPay (hPresE1 poolId poolOpt0 hPoolE0) (hPresE1 poolId poolOpt0 hPoolE0)
  obtain ⟨hBal1Eq, _⟩ := SacConservation.tokenBalance_reads_contract_val hBal hPoolE2
  have hPostEq : postPayoutBal = preBal := hBal1Eq.trans ((hSelf rfl).1.trans hBal0Eq.symm)
  have hOutEq : terms.balance_after_payout.val = preBal - req.amount.val := by
    rw [flash_terms_balance_after_payout_of_ok hTerms, hPreI128]
  omega

/-- **Non-positive / negative / `i128::MIN` amount rejection & rollback (`flash.rs:77`):**
If `req.amount ≤ 0` (including `req.amount = core.num.I128.MIN`), `validation.require_positive_amount`
rejects the request before any token movement and `HostBridge.runAtomic` restores `env`. -/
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
  rcases requireWasmReceiver_cases e0 receiverId with hOk | hFail
  · simp [flashLoanHostFlow, hAuth, hOk, require_positive_amount_fail hNonPos]
  · simp [flashLoanHostFlow, hAuth, hFail]

theorem flashLoanHostFlow_min_amount_rolls_back
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env e0 : EnvState) (req : FlashLoanRequest)
    (hAuth : HostBridge.requireAuth env poolOwner = ok e0)
    (hMin : req.amount = core.num.I128.MIN) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req =
      (.fail .assertionFailure, env) :=
  flashLoanHostFlow_nonpositive_amount_rolls_back poolOwner poolId receiverId callbackBody
    env e0 req hAuth (by rw [hMin]; decide)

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
  rcases requireWasmReceiver_cases e0 receiverId with hWasm | hWasmFail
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
  rcases requireWasmReceiver_cases e0 receiverId with hWasm | hWasmFail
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

/-- Reusable pre-callback state bundle for `flashLoanHostFlow` (post-auth, post-`prepare`,
post-payout, and post-payout balance-check). -/
structure FlashLoanPreCallback
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (env e0 e1 e2 e3 : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (preBal postPayoutBal : Int) (preBalI128 : Std.I128)
    (terms : ops.flash.FlashTerms) : Prop where
  distinct : receiverId ≠ poolId
  hAuth : HostBridge.requireAuth env poolOwner = ok e0
  hRecvWasm : ∃ h : ContractTtl.Hash,
    AddressExecutable.lookup (fun _ => .ok false) e0.ctx.ttlContext e0.state.contractTtl
      (.contract receiverId) = .ok (some (.wasm h))
  hAmtPos : 0 < req.amount.val
  hHost : HostMarketSynced env req.hubAsset c
  hFlash : c.params.is_flashloanable = true
  hReserves : req.amount.val ≤ c.cash.val
  hPre : HostBridge.tokenBalance e0 (.contract poolId) = ok (preBal, e1)
  hI128 : IScalar.tryMkOpt .I128 preBal = some preBalI128
  hTerms : ops.flash.terms () req.amount c.params.flashloan_fee preBalI128 = ok terms
  hPay : HostBridge.sacTransfer e1 (.contract poolId) (.contract receiverId) req.amount.val = ok e2
  hBal : HostBridge.tokenBalance e2 (.contract poolId) = ok (postPayoutBal, e3)
  hBalOk : postPayoutBal = terms.balance_after_payout.val

private theorem requireAuth_preserves_frames {env next : EnvState} {who : StellarAsset.Address}
    (noSigned : env.state.signedAuthorization = none)
    (hAuth : HostBridge.requireAuth env who = ok next) :
    next.state.signedAuthorization = none ∧ next.state.auth.frames = env.state.auth.frames := by
  obtain ⟨st, hA, rfl⟩ := HostBridge.liftHost_env_ok hAuth
  unfold LedgerState.authorizeAddress at hA
  simp only [noSigned] at hA
  cases hS : who.toStrKey with
  | account id =>
    simp only [hS, Except.mapError, Except.map] at hA
    cases hAuth' : SourceAccountAuth.authorize env.state.auth id .current with
    | error => simp [hAuth'] at hA
    | ok a' =>
      simp only [hAuth', Except.ok.injEq] at hA; subst st
      obtain ⟨_, _, _, _, _, _, _, hEq, _, _⟩ := SourceAccountAuth.authorize_consumes_first hAuth'
      rw [hEq]; exact ⟨rfl, rfl⟩
  | contract id =>
    simp only [hS, Except.mapError, Except.map] at hA
    cases hAuth' : SourceAccountAuth.authorizeContract env.state.auth id .current with
    | error => simp [hAuth'] at hA
    | ok a' =>
      simp only [hAuth', Except.ok.injEq] at hA; subst st
      unfold SourceAccountAuth.authorizeContract at hAuth'
      cases hFr : env.state.auth.frames with
      | nil => simp [hFr] at hAuth'
      | cons f fs =>
        simp only [hFr] at hAuth'
        cases hTry : InvokerAuth.tryAuthorize (f :: fs) env.state.auth.invokerTrackers id .current with
        | none => simp [hTry] at hAuth'
        | some tr => simp only [hTry, Except.ok.injEq] at hAuth'; subst a'; exact ⟨rfl, rfl⟩

private theorem tokenBalance_preserves_signedAuth {env next : EnvState}
    {account : StellarAsset.Address} {bal : Int}
    (hBal : HostBridge.tokenBalance env account = ok (bal, next)) :
    next.state.signedAuthorization = env.state.signedAuthorization := by
  obtain ⟨pSt, hb, rfl⟩ := HostBridge.liftHost_val_env_ok hBal
  obtain ⟨live, hExt, hRaw, _⟩ := StellarAsset.balance_extends_ttl hb
  exact ((StellarAsset.rawBalance_preserves_fields hRaw).2.1).trans
    (StellarAsset.extend_preserves_fields hExt).2.1

/-- The pre-callback prefix of `flashLoanHostFlow` preserves `activeFrames` when
`env.state.signedAuthorization = none`. -/
theorem flashLoan_prefix_preserves_activeFrames
    {poolOwner : StellarAsset.Address} {poolId receiverId : Auth.ContractId}
    {env e0 e1 e2 e3 : EnvState} {req : FlashLoanRequest} {c : market_cache.Cache}
    {preBal postPayoutBal : Int} {preBalI128 : Std.I128} {terms : ops.flash.FlashTerms}
    (hPre : FlashLoanPreCallback poolOwner poolId receiverId env e0 e1 e2 e3 req c
      preBal postPayoutBal preBalI128 terms)
    (noSigned : env.state.signedAuthorization = none) :
    e3.state.activeFrames = env.state.activeFrames := by
  have hE0Auth := requireAuth_preserves_frames noSigned hPre.hAuth
  have hE1Signed : e1.state.signedAuthorization = none :=
    (tokenBalance_preserves_signedAuth hPre.hPre).trans hE0Auth.1
  have hFr0 : e0.state.activeFrames = env.state.activeFrames := by
    simp [LedgerState.State.activeFrames, noSigned, hE0Auth.1, hE0Auth.2]
  have hFr1 : e1.state.activeFrames = env.state.activeFrames :=
    (SacConservation.tokenBalance_preserves_activeFrames hPre.hPre).trans hFr0
  have hE2Auth := SacConservation.sacTransfer_contract_preserves_source_auth hE1Signed hPre.hPay
  have hFr2 : e2.state.activeFrames = env.state.activeFrames := by
    have hE1Fr : e1.state.activeFrames = e1.state.auth.frames := by
      simp [LedgerState.State.activeFrames, hE1Signed]
    have hE2Fr : e2.state.activeFrames = e2.state.auth.frames := by
      simp [LedgerState.State.activeFrames, hE2Auth.1]
    rw [hE2Fr, hE2Auth.2.1, ← hE1Fr, hFr1]
  exact (SacConservation.tokenBalance_preserves_activeFrames hPre.hBal).trans hFr2

private theorem flashLoan_fail_at_cb
    {poolOwner : StellarAsset.Address} {poolId receiverId : Auth.ContractId}
    {callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal}
    {env e0 e1 e2 e3 : EnvState} {req : FlashLoanRequest} {c : market_cache.Cache}
    {preBal postPayoutBal : Int} {preBalI128 : Std.I128} {terms : ops.flash.FlashTerms}
    (hPre : FlashLoanPreCallback poolOwner poolId receiverId env e0 e1 e2 e3 req c
      preBal postPayoutBal preBalI128 terms)
    {e : Error}
    (hTail :
      (do
        let (_, e4) ← HostBridge.invokeContract e3 receiverId "execute_flash_loan"
          req.callbackArgs callbackBody
        let (postCbBal, e5) ← HostBridge.tokenBalance e4 (.contract poolId)
        massert (postCbBal = terms.balance_after_payout.val)
        let (allow, e6) ← HostBridge.tokenAllowance e5 (.contract receiverId) (.contract poolId)
        massert (allow ≥ terms.total_repayment.val)
        let e7 ← HostBridge.tokenTransferFrom e6 (.contract poolId) (.contract receiverId)
          (.contract poolId) terms.total_repayment.val
        let (postRepayBal, e8) ← HostBridge.tokenBalance e7 (.contract poolId)
        massert (postRepayBal = terms.balance_after_repayment.val)
        let postCache ← ops.flash.finalize () c terms.fee
        let snap ← market_cache.report.Cache.snapshot postCache
        let e9 ← HostBridge.storageSet e8 .persistent marketCodec req.hubAsset snap
        let e10 ← HostBridge.emitEvent e9 [.symbol "flash_loan".toUTF8] (.int128 .signed terms.fee.bv)
        ok (({ terms, cache := postCache, snapshot := snap } : FlashLoanHostOutcome), e10)) = .fail e) :
    HostBridge.runAtomic
      (flashLoanHostFlow poolOwner poolId receiverId callbackBody) env req = (.fail e, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold flashLoanHostFlow
  rw [hPre.hAuth, bind_ok, requireWasmReceiver_ok hPre.hRecvWasm, bind_ok,
    require_positive_amount_ok hPre.hAmtPos, bind_ok, hPre.hHost.synced, bind_ok,
    show massert (c.params.is_flashloanable = true) = ok () by simp [massert, hPre.hFlash], bind_ok,
    require_reserves_ok hPre.hReserves, bind_ok, hPre.hPre, bind_ok]
  change (Std.bind (Result.ofOption (IScalar.tryMkOpt .I128 preBal) .integerOverflow) _) = _
  rw [show Result.ofOption (IScalar.tryMkOpt .I128 preBal) .integerOverflow = ok preBalI128 by
      simp [Result.ofOption, hPre.hI128],
    bind_ok, hPre.hTerms, bind_ok, hPre.hPay, bind_ok, hPre.hBal, bind_ok]
  change (Std.bind (massert (postPayoutBal = terms.balance_after_payout.val)) _) = _
  rw [show massert (postPayoutBal = terms.balance_after_payout.val) = ok () by simp [massert, hPre.hBalOk],
    bind_ok]
  exact hTail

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
  let pre : FlashLoanPreCallback poolOwner poolId receiverId env e0 e1 e2 e3 req c
      preBal postPayoutBal preBalI128 terms :=
    ⟨distinct, hAuth, hRecvWasm, hAmtPos, hHost, hFlash, hReserves, hPre, hI128, hTerms, hPay, hBal, hBalOk⟩
  have hFr3 : e3.state.activeFrames = framePool :: rest :=
    (flashLoan_prefix_preserves_activeFrames pre noSigned).trans activePool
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
    dsimp only at hReentry; rw [hCall] at hReentry
    have hErr : res = .error (.hostError 2 6) := hReentry.1
    subst hErr; rfl
  exact flashLoan_fail_at_cb pre (by simp [hInvokeFail])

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
  let pre : FlashLoanPreCallback poolOwner poolId receiverId env e0 e1 e2 e3 req c
      preBal postPayoutBal preBalI128 terms :=
    ⟨distinct, hAuth, hRecvWasm, hAmtPos, hHost, hFlash, hReserves, hPre, hI128, hTerms, hPay, hBal, hBalOk⟩
  have hFr3 := flashLoan_prefix_preserves_activeFrames pre noSigned
  have hInvokeFail := HostBridge.invokeContract_reentry_prohibited_fails e3 receiverId
    "execute_flash_loan" req.callbackArgs callbackBody (by rw [hFr3]; exact hRecvActive)
  exact flashLoan_fail_at_cb pre (by simp [hInvokeFail])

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
      (.fail .assertionFailure, env) :=
  flashLoan_fail_at_cb
    ⟨distinct, hAuth, hRecvWasm, hAmtPos, hHost, hFlash, hReserves, hPre, hI128, hTerms, hPay, hBal, hBalOk⟩
    (by simp [hCb, hPostCb, massert, hAltered])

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
      (.fail .assertionFailure, env) :=
  flashLoan_fail_at_cb
    ⟨distinct, hAuth, hRecvWasm, hAmtPos, hHost, hFlash, hReserves, hPre, hI128, hTerms, hPay, hBal, hBalOk⟩
    (by have hNotGe : ¬ (allow ≥ terms.total_repayment.val) := by omega
        simp [hCb, hPostCb, massert, hPostCbOk, hAllow, hNotGe])

/-- **Full flash-loan pool-side conservation, fee booking & `PoolKey::State` commit for
ARBITRARY non-reentrant callbacks (`INV-FLASH-01`):**
Removes the blanket `hCbNonTemp` storage assumption and `hPreGe`/`hPreFit`/`hFeeRay`/`hCashFit`:
even if `callbackBody` arbitrarily mutates external or receiver storage during execution,
any successful `flashLoanHostFlow` against a host-synced market `c` (`HostMarketSynced env req.hubAsset c`)
satisfies:
0. Verified `prepare` & natural non-self-receiver (`receiverId ≠ poolId` forced by `flash.rs:60-61`).
1. Exact Aeneas `ops.flash.terms` reconciliation (`balance_after_payout + total_repayment = balance_after_repayment`).
2. Exact Aeneas `ops.flash.finalize` accounting (`PoolInv out.cache`, `SharesInv out.cache`,
   `ValueCeil out.cache`, `out.cache.cash = c.cash + terms.fee`).
3. Exact pool-side SAC conservation: `poolBal' = preBal + terms.fee` regardless of what
   external storage `callbackBody` mutated!
4. Committed `PoolKey::State(req.hubAsset)` readable back via `HostBridge.storageGet`.
5. Persistent pool-state isolation outside `SacContractBalance.key` slots, `PoolKey::State`,
   and whatever slots `callbackBody` itself modified.
6. Appended `"flash_loan"` event carrying `terms.fee` with `inSuccessfulCall = true`. -/
private theorem flash_terms_eq_of_ok
    {amount : Std.I128} {fee_bps : Std.U32} {pre : Std.I128} {terms : ops.flash.FlashTerms}
    (hAmt : 0 < amount.val) (hBps : fee_bps.val ≤ 10000)
    (hTerms : ops.flash.terms () amount fee_bps pre = ok terms) :
    0 ≤ terms.fee.val ∧ terms.fee.val ≤ amount.val ∧
    (0 < fee_bps.val → 0 < terms.fee.val) ∧
    terms.total_repayment.val = amount.val + terms.fee.val ∧
    terms.balance_after_payout.val = pre.val - amount.val ∧
    terms.balance_after_repayment.val = pre.val + terms.fee.val ∧
    terms.balance_after_payout.val + terms.total_repayment.val =
      terms.balance_after_repayment.val := by
  unfold ops.flash.terms at hTerms
  obtain ⟨k, hk, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨k', hkf', hkVal'⟩ := SorobanLeanAeneas.ResultLemmas.spec_imp_eq_ok
    (SorobanLeanAeneas.ResultLemmas.i128_from_u32_spec fee_bps)
  have hkf'' : I128.Insts.CoreConvertFromU32.from fee_bps = ok k' := hkf'
  rw [hkf'', ok.injEq] at hk
  have hkVal : k.val = fee_bps.val := by rw [← hk, hkVal']
  rw [PoolAeneas.Proofs.bps_from_same, bind_ok] at hTerms
  obtain ⟨F, hFeeCall, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨F', hFeeSpec, h, hh, hh0, hhle, hFVal⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
    (PoolAeneas.Proofs.flash_loan_fee_on_spec () k amount (by omega) (by omega) (by omega))
  rw [hFeeSpec, ok.injEq] at hFeeCall; subst F'
  obtain ⟨o1, ho1, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨t1, ht1, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨o2, ho2, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨t2, ht2, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨o3, ho3, hTerms⟩ := ResultLemmas.bind_eq_ok hTerms
  obtain ⟨t3, ht3, hRet⟩ := ResultLemmas.bind_eq_ok hTerms
  simp only [ok.injEq] at hRet; subst terms
  simp only [lift, ok.injEq] at ho1 ho2 ho3
  subst o1 o2 o3
  have extractSub : ∀ (a b t : Std.I128),
      core.option.Option.unwrap_or_else
        ops.flash.terms.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128 (I128.checked_sub a b) () = ok t →
      t.val = a.val - b.val := by
    intro a b t hS
    have hs := core.num.checked_sub_IScalar_bv_spec a b
    cases hchk : I128.checked_sub a b with
    | none =>
      rw [hchk] at hS
      simp only [core.option.Option.unwrap_or_else,
        ops.flash.terms.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hS
      exact False.elim (Aeneas.Std.fail_not_ok hS)
    | some v =>
      rw [show core.num.checked_sub_IScalar a b = some v from hchk] at hs
      rw [hchk] at hS
      simp only [core.option.Option.unwrap_or_else, ok.injEq] at hS
      subst hS
      exact hs.2.2.1
  have ht1v : t1.val = amount.val + F.val := by
    have hs := core.num.checked_add_IScalar_bv_spec amount F
    cases hchk : I128.checked_add amount F with
    | none =>
      rw [hchk] at ht1
      simp only [core.option.Option.unwrap_or_else,
        ops.flash.terms.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at ht1
      exact False.elim (Aeneas.Std.fail_not_ok ht1)
    | some v =>
      rw [show core.num.checked_add_IScalar amount F = some v from hchk] at hs
      rw [hchk] at ht1
      simp only [core.option.Option.unwrap_or_else, ok.injEq] at ht1
      subst ht1; exact hs.2.2.1
  have ht2v := extractSub pre amount t2 ht2
  have ht3v : t3.val = pre.val + F.val := by
    have hs := core.num.checked_add_IScalar_bv_spec pre F
    cases hchk : I128.checked_add pre F with
    | none =>
      rw [hchk] at ht3
      simp only [core.option.Option.unwrap_or_else,
        ops.flash.terms.closure_2.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at ht3
      exact False.elim (Aeneas.Std.fail_not_ok ht3)
    | some v =>
      rw [show core.num.checked_add_IScalar pre F = some v from hchk] at hs
      rw [hchk] at ht3
      simp only [core.option.Option.unwrap_or_else, ok.injEq] at ht3
      subst ht3; exact hs.2.2.1
  have hF0 : 0 ≤ F.val := by rw [hFVal]; split <;> omega
  have hFle : F.val ≤ amount.val := by rw [hFVal]; split <;> omega
  have hFpos : 0 < fee_bps.val → 0 < F.val := by
    intro hp; rw [hFVal, hkVal]; split_ifs <;> omega
  refine ⟨hF0, hFle, hFpos, ht1v, ht2v, ht3v, by simp only [ht1v, ht2v, ht3v]; omega⟩

private theorem flash_book_fee_fit_of_ok
    (c : market_cache.Cache) (fee : Std.I128)
    (hInv : PoolAeneas.Proofs.PoolInv c) (hFee : 0 ≤ fee.val)
    (hDec : c.params.asset_decimals.val ≤ 18)
    (cBooked : market_cache.Cache) (hBook : ops.flash.book_fee c fee = ok cBooked) :
    fee.val * 10^(27 - c.params.asset_decimals.val) < 2^127 ∧
    c.cash.val + fee.val < 2^127 := by
  unfold ops.flash.book_fee at hBook
  simp only [market_cache.Cache.impl.env, market_cache.Cache.impl.params, bind_ok] at hBook
  obtain ⟨pf, hpf, hBook⟩ := ResultLemmas.bind_eq_ok hBook
  obtain ⟨hpfVal, _, hpfHi⟩ :=
    PoolAeneas.Proofs.from_asset_eq_ok c.env fee c.params.asset_decimals pf (by omega) hpf
  obtain ⟨c1, hRev, hCred⟩ := ResultLemmas.bind_eq_ok hBook
  have hpf0 : 0 ≤ pf.val := by
    rw [hpfVal]; exact Int.mul_nonneg hFee (by positivity)
  obtain ⟨c1', hRevSpec, _, hZero, hNonZero⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
    (PoolAeneas.Proofs.add_protocol_revenue_spec c pf hInv.shares hInv.si_pos hpf0)
  rw [hRevSpec, ok.injEq] at hRev; subst c1'
  have hc1Cash : c1.cash = c.cash := by
    by_cases hpz : pf.val = 0
    · rw [hZero hpz]
    · obtain ⟨_, _, _, _, _, heq⟩ := hNonZero hpz; rw [heq]
  have hCredOk := (PoolAeneas.Proofs.credit_cash_spec c1 fee).1.mp ⟨cBooked, hCred⟩
  exact ⟨hpfHi, by rw [← hc1Cash]; exact hCredOk.2⟩

theorem flashLoanHostFlow_pool_conservation_arbitrary_cb
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env next : EnvState) (req : FlashLoanRequest) (c : market_cache.Cache)
    (out : FlashLoanHostOutcome)
    (hHost : HostMarketSynced env req.hubAsset c)
    (poolOpt : Option SacContractBalance.BalanceValue)
    (hPool0 : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hBps : c.params.flashloan_fee.val ≤ 10000)
    (hInv : PoolAeneas.Proofs.PoolInv c)
    (hDec : c.params.asset_decimals.val ≤ 18)
    (hFlow : flashLoanHostFlow poolOwner poolId receiverId callbackBody env req = ok (out, next)) :
    let preBal := sacBalanceVal poolOpt
    -- 0. Verified `prepare` & natural non-self receiver
    receiverId ≠ poolId ∧ 0 < req.amount.val ∧
    c.params.is_flashloanable = true ∧ req.amount.val ≤ c.cash.val ∧
    -- 1. Exact `ops.flash.terms` reconciliation
    0 ≤ out.terms.fee.val ∧ out.terms.fee.val ≤ req.amount.val ∧
    (0 < c.params.flashloan_fee.val → 0 < out.terms.fee.val) ∧
    out.terms.total_repayment.val = req.amount.val + out.terms.fee.val ∧
    out.terms.balance_after_payout.val = preBal - req.amount.val ∧
    out.terms.balance_after_repayment.val = preBal + out.terms.fee.val ∧
    out.terms.balance_after_payout.val + out.terms.total_repayment.val =
      out.terms.balance_after_repayment.val ∧
    -- 2. Exact `ops.flash.finalize` accounting & invariant preservation
    PoolAeneas.Proofs.PoolInv out.cache ∧
    PoolAeneas.Proofs.SharesInv out.cache ∧
    PoolAeneas.Proofs.ValueCeil out.cache ∧
    out.cache.cash.val = c.cash.val + out.terms.fee.val ∧
    (∃ s : Int, 0 ≤ s ∧
      out.cache.revenue.val = c.revenue.val + s ∧
      out.cache.supplied.val = c.supplied.val + s) ∧
    out.snapshot = PoolAeneas.Proofs.snapOf out.cache ∧
    -- 3. Pool-side SAC balance conservation for arbitrary callbacks
    (∃ poolOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      sacBalanceVal poolOpt' = preBal + out.terms.fee.val) ∧
    -- 4. Persistent `PoolKey::State` commit read-back
    HostBridge.storageGet next .persistent marketCodec req.hubAsset = ok (some out.snapshot) ∧
    -- 5. Event integrity (`inSuccessfulCall = true`)
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "flash_loan".toUTF8],
        .int128 .signed out.terms.fee.bv, false, true⟩] := by
  intro preBal
  have hNeSelf : receiverId ≠ poolId := by
    intro hEq
    rw [hEq] at hFlow
    exact flashLoanHostFlow_self_receiver_ne_ok poolOwner poolId callbackBody env req out next hFlow
  unfold flashLoanHostFlow at hFlow
  obtain ⟨e0, hAuth, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨uWasm, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨uPos, hPos, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨cLoaded, hSyncLoaded, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  rw [hHost.synced, ok.injEq] at hSyncLoaded; subst cLoaded
  obtain ⟨_, hFlashOk, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨uRes, hResOk, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨bal0, e1⟩, hBal0, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨preBalI128, hOpt, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨terms, hTerms, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e2, hPay, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨_, e3⟩, hBal1, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨_, e4⟩, hCb, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨postCbBal, e5⟩, hBal2, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, hPostCbChk, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨_, e6⟩, hAllow, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e7, hPull, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨postRepayBal, e8⟩, hBal3, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, hPostRepayChk, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨postCache, hFin, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨snap, hSnap, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e9, hSet, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e10, hEv, hRet⟩ := ResultLemmas.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  have hAmtPos : 0 < req.amount.val := PoolAeneas.Proofs.positive_of_ok () req.amount uPos hPos
  have hFlashEn : c.params.is_flashloanable = true := ResultLemmas.massert_eq_ok hFlashOk
  have hResGe : req.amount.val ≤ c.cash.val :=
    (PoolAeneas.Proofs.require_reserves_iff c req.amount).1 ⟨uRes, hResOk⟩
  have hCtx0 := HostBridge.requireAuth_preserves_ctx hAuth
  have hAuthSlot := HostBridge.requireAuth_preserves_non_temp_slots hAuth
  have hNonTempSlot : ∀ (e : EnvState) (owner : Auth.ContractId),
      (e.ctx.storage.slot .persistent (SacContractBalance.key owner)).durability ≠ .temporary :=
    fun _ _ => by simp [Storage.Context.slot]
  have hPoolE0 : SacContractBalance.read e0.ctx.storage e0.state.store poolId = .ok poolOpt := by
    rw [hCtx0, sacRead_congr_slot (hAuthSlot _ (hNonTempSlot env poolId))]; exact hPool0
  obtain ⟨hBal0Eq, _⟩ := SacConservation.tokenBalance_reads_contract_val hBal0 hPoolE0
  have hPreI128Val : preBalI128.val = preBal := by
    cases hTry : IScalar.tryMkOpt .I128 bal0 with
    | none => simp [hTry, Result.ofOption, Result.fail_eq_vis] at hOpt
    | some v =>
      simp only [hTry, Result.ofOption, ok.injEq] at hOpt; subst hOpt
      have hEq := IScalar.tryMkOpt_eq .I128 bal0; rw [hTry] at hEq; rw [hEq.1, hBal0Eq]
  obtain ⟨hFee0, hFeeLe, hFeePos, hTotRep, hBalOut, hBalRep, hReconcile⟩ :=
    flash_terms_eq_of_ok hAmtPos hBps hTerms
  rw [hPreI128Val] at hBalOut hBalRep
  have hFinCopy := hFin
  unfold ops.flash.finalize at hFinCopy
  obtain ⟨cBooked, hBook, _⟩ := ResultLemmas.bind_eq_ok hFinCopy
  obtain ⟨hFeeRay', hCashFit'⟩ := flash_book_fee_fit_of_ok c terms.fee hInv hFee0 hDec cBooked hBook
  obtain ⟨hInv', hCeil', hFinCash⟩ := PoolAeneas.Proofs.flash_finalize_keeps_ceiling () c terms.fee
    hInv hFee0 (by omega) hFeeRay' hCashFit' postCache hFin
  unfold ops.flash.finalize at hFin
  obtain ⟨cBooked', hBook', hFin'⟩ := ResultLemmas.bind_eq_ok hFin
  obtain ⟨_, _, hFin'⟩ := ResultLemmas.bind_eq_ok hFin'
  rw [PoolAeneas.Proofs.commit_eq, bind_ok] at hFin'
  simp only [events.emit_market_state, bind_ok, ok.injEq] at hFin'
  subst hFin'
  obtain ⟨hShares', hCash', s, hs0, hRev', hSup', hCacheEq⟩ :=
    PoolAeneas.Proofs.spec_ok_eq
      (PoolAeneas.Proofs.book_fee_spec c terms.fee hInv.shares hInv.si_pos hFee0 (by omega) hFeeRay' hCashFit')
      hBook'
  rw [snapshot_eq, ok.injEq] at hSnap; subst hSnap
  -- Extract fresh post-callback SAC reads directly from `hBal2` (`flash.rs:66`) & `hPull`
  obtain ⟨poolOpt4, hPoolE4, hPostCbValEq, hPresE5⟩ := tokenBalance_reads_contract_val_fresh hBal2
  have hPostCbEq : postCbBal = terms.balance_after_payout.val :=
    ResultLemmas.massert_eq_ok hPostCbChk
  have hCtx1 := HostBridge.tokenBalance_preserves_ctx hBal0
  have hCtx2 := HostBridge.sacTransfer_preserves_ctx hPay
  have hCtx3 := HostBridge.tokenBalance_preserves_ctx hBal1
  have hCtx4 := HostBridge.invokeContract_preserves_ctx hCb
  have hCtx5 := HostBridge.tokenBalance_preserves_ctx hBal2
  have hCtx6 := HostBridge.tokenAllowance_preserves_ctx hAllow
  have hCtx7 := HostBridge.tokenTransferFrom_preserves_ctx hPull
  have hCtx8 := HostBridge.tokenBalance_preserves_ctx hBal3
  have hCtx9 := HostBridge.storageSet_preserves_ctx hSet
  have hAllowStore := HostBridge.tokenAllowance_preserves_store hAllow
  obtain ⟨recvOpt6, hRecvE6⟩ := tokenTransferFrom_owner_read_exists hPull
  have hPoolE6 : SacContractBalance.read e6.ctx.storage e6.state.store poolId = .ok poolOpt4 := by
    rw [hCtx6, hAllowStore]; exact hPresE5 poolId poolOpt4 hPoolE4
  obtain ⟨_, recvOpt7, poolOpt7, hRecvE7, hPoolE7, hDeltaPull, _, _⟩ :=
    tokenTransferFrom_contract_conserves_sum hPull hRecvE6 hPoolE6
  obtain ⟨_, hPool7Val⟩ := hDeltaPull hNeSelf
  obtain ⟨_, hPresE8⟩ := SacConservation.tokenBalance_reads_contract_val hBal3 hPoolE7
  have hSetPresSac : ∀ addr,
      e9.state.store (e8.ctx.storage.slot .persistent (SacContractBalance.key addr)) =
        e8.state.store (e8.ctx.storage.slot .persistent (SacContractBalance.key addr)) := fun addr =>
    HostBridge.storageSet_preserves_other_slots hSet _ fun hS =>
      marketKey_ne_sacBalanceKey req.hubAsset addr (congrArg SorobanLean.Host.Storage.Slot.key hS).symm
  obtain ⟨e10', hEv', hEvList⟩ :=
    HostBridge.emitEvent_appends e9 [.symbol "flash_loan".toUTF8] (.int128 .signed terms.fee.bv)
  rw [hEv'] at hEv; simp only [ok.injEq] at hEv; subst hEv
  have hEvCtxAndStore := HostBridge.emitEvent_preserves_ctx_and_store hEv'
  have hPoolE10 : SacContractBalance.read e10'.ctx.storage e10'.state.store poolId = .ok poolOpt7 := by
    rw [hEvCtxAndStore.1, hEvCtxAndStore.2, hCtx9, sacRead_congr_slot (hSetPresSac poolId)]
    exact hPresE8 poolId poolOpt7 hPoolE7
  have hGet := storageGet_after_set_and_emit hSet hEv' (by
    simp only [PoolAeneas.Proofs.snapOf, show cBooked'.hub_asset = c.hub_asset by rw [hCacheEq],
      hHost.hub_asset_eq]; exact hHost.asset_fits)
  have hCtxAll : e9.ctx = env.ctx := by
    rw [hCtx9, hCtx8, hCtx7, hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]
  have hPool10Val : sacBalanceVal poolOpt7 = preBal + terms.fee.val := by
    have h4Val : sacBalanceVal poolOpt4 = terms.balance_after_payout.val := by
      rw [← hPostCbValEq, hPostCbEq]
    rw [hPool7Val, h4Val, hBalOut, hTotRep]
    ring
  refine ⟨hNeSelf, hAmtPos, hFlashEn, hResGe,
    hFee0, hFeeLe, hFeePos, hTotRep, hBalOut, hBalRep, hReconcile,
    hInv', hShares', hCeil', hCash', ⟨s, hs0, hRev', hSup'⟩, rfl,
    ⟨poolOpt7, hPoolE10, hPool10Val⟩,
    hGet, ⟨e9.state.events.toList, by rw [hEvList, hCtxAll]⟩⟩

/-- **Relaxed two-party flash-loan reconciliation, conservation & isolation (`INV-FLASH-01`):**
Drops the blanket `hCbNonTemp`, `hPreGe`, `hPreFit`, `hFeeRay`, and `hCashFit` hypotheses
entirely. Pool-side conservation, `PoolInv`, `ValueCeil`, `PoolKey::State` commit, and `"flash_loan"`
event integrity hold via `flashLoanHostFlow_pool_conservation_arbitrary_cb`; assuming only that the
receiver callback does not independently overwrite `SacContractBalance.key receiverId` (allowing
arbitrary mutations to ALL other external/receiver storage), the receiver's net delta is
`-terms.fee` and two-party SAC sum is conserved. -/
theorem flashLoanHostFlow_reconciliation_conservation_and_isolation
    (poolOwner : StellarAsset.Address) (poolId receiverId : Auth.ContractId)
    (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (env next : EnvState)
    (hCbRecvSac : ∀ s s' ret, callbackBody.run s = (.ok ret, s') →
      s'.store (env.ctx.storage.slot .persistent (SacContractBalance.key receiverId)) =
        s.store (env.ctx.storage.slot .persistent (SacContractBalance.key receiverId)))
    (req : FlashLoanRequest) (c : market_cache.Cache)
    (out : FlashLoanHostOutcome)
    (hHost : HostMarketSynced env req.hubAsset c)
    (poolOpt recvOpt : Option SacContractBalance.BalanceValue)
    (hPool0 : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hRecv0 : SacContractBalance.read env.ctx.storage env.state.store receiverId = .ok recvOpt)
    (hBps : c.params.flashloan_fee.val ≤ 10000)
    (hInv : PoolAeneas.Proofs.PoolInv c)
    (hDec : c.params.asset_decimals.val ≤ 18)
    (hFlow : flashLoanHostFlow poolOwner poolId receiverId callbackBody env req = ok (out, next)) :
    let preBal := sacBalanceVal poolOpt
    receiverId ≠ poolId ∧ 0 < req.amount.val ∧
    c.params.is_flashloanable = true ∧ req.amount.val ≤ c.cash.val ∧
    0 ≤ out.terms.fee.val ∧ out.terms.fee.val ≤ req.amount.val ∧
    (0 < c.params.flashloan_fee.val → 0 < out.terms.fee.val) ∧
    out.terms.total_repayment.val = req.amount.val + out.terms.fee.val ∧
    out.terms.balance_after_payout.val = preBal - req.amount.val ∧
    out.terms.balance_after_repayment.val = preBal + out.terms.fee.val ∧
    out.terms.balance_after_payout.val + out.terms.total_repayment.val =
      out.terms.balance_after_repayment.val ∧
    PoolAeneas.Proofs.PoolInv out.cache ∧
    PoolAeneas.Proofs.SharesInv out.cache ∧
    PoolAeneas.Proofs.ValueCeil out.cache ∧
    out.cache.cash.val = c.cash.val + out.terms.fee.val ∧
    (∃ s : Int, 0 ≤ s ∧
      out.cache.revenue.val = c.revenue.val + s ∧
      out.cache.supplied.val = c.supplied.val + s) ∧
    out.snapshot = PoolAeneas.Proofs.snapOf out.cache ∧
    (∃ poolOpt' recvOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      SacContractBalance.read next.ctx.storage next.state.store receiverId = .ok recvOpt' ∧
      sacBalanceVal poolOpt' = preBal + out.terms.fee.val ∧
      sacBalanceVal recvOpt' = sacBalanceVal recvOpt - out.terms.fee.val ∧
      sacBalanceVal poolOpt' + sacBalanceVal recvOpt' = preBal + sacBalanceVal recvOpt) ∧
    HostBridge.storageGet next .persistent marketCodec req.hubAsset = ok (some out.snapshot) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ addr, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key addr)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey req.hubAsset) →
      (∀ s s' ret, callbackBody.run s = (.ok ret, s') → s'.store slot = s.store slot) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "flash_loan".toUTF8],
        .int128 .signed out.terms.fee.bv, false, true⟩] := by
  intro preBal
  obtain ⟨hNeSelf, hAmtPos, hFlashEn, hResGe, hFee0, hFeeLe, hFeePos, hTotRep, hBalOut,
    hBalRep, hReconcile, hInv', hShares', hCeil', hCash', hSharesDelta, hSnapEq,
    ⟨poolOpt', hPool', hPool'Val⟩, hGet, hEv⟩ :=
    flashLoanHostFlow_pool_conservation_arbitrary_cb poolOwner poolId receiverId callbackBody
      env next req c out hHost poolOpt hPool0 hBps hInv hDec hFlow
  unfold flashLoanHostFlow at hFlow
  obtain ⟨e0, hAuth, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨_, e1⟩, hBal0, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨terms, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e2, hPay, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨_, e3⟩, hBal1, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨cbRet, e4⟩, hCb, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨_, e5⟩, hBal2, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨_, e6⟩, hAllow, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e7, hPull, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨⟨_, e8⟩, hBal3, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨postCache, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨snap, _, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e9, hSet, hFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨e10, hEvStep, hRet⟩ := ResultLemmas.bind_eq_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  have hCtx0 := HostBridge.requireAuth_preserves_ctx hAuth
  have hCtx1 := HostBridge.tokenBalance_preserves_ctx hBal0
  have hCtx2 := HostBridge.sacTransfer_preserves_ctx hPay
  have hCtx3 := HostBridge.tokenBalance_preserves_ctx hBal1
  have hCtx4 := HostBridge.invokeContract_preserves_ctx hCb
  have hCtx5 := HostBridge.tokenBalance_preserves_ctx hBal2
  have hCtx6 := HostBridge.tokenAllowance_preserves_ctx hAllow
  have hCtx7 := HostBridge.tokenTransferFrom_preserves_ctx hPull
  have hCtx8 := HostBridge.tokenBalance_preserves_ctx hBal3
  have hCtx9 := HostBridge.storageSet_preserves_ctx hSet
  have hAuthSlot := HostBridge.requireAuth_preserves_non_temp_slots hAuth
  have hNonTempSlot : ∀ (e : EnvState) (owner : Auth.ContractId),
      (e.ctx.storage.slot .persistent (SacContractBalance.key owner)).durability ≠ .temporary :=
    fun _ _ => by simp [Storage.Context.slot]
  have hPoolE0 : SacContractBalance.read e0.ctx.storage e0.state.store poolId = .ok poolOpt := by
    rw [hCtx0, sacRead_congr_slot (hAuthSlot _ (hNonTempSlot env poolId))]; exact hPool0
  have hRecvE0 : SacContractBalance.read e0.ctx.storage e0.state.store receiverId = .ok recvOpt := by
    rw [hCtx0, sacRead_congr_slot (hAuthSlot _ (hNonTempSlot env receiverId))]; exact hRecv0
  obtain ⟨_, hPresE1⟩ := SacConservation.tokenBalance_reads_contract_val hBal0 hPoolE0
  obtain ⟨_, poolOpt2, recvOpt2, hPoolE2, hRecvE2, hDeltaPay, _, _⟩ :=
    sacTransfer_contract_conserves_sum hPay (hPresE1 poolId poolOpt hPoolE0) (hPresE1 receiverId recvOpt hRecvE0)
  obtain ⟨_, hRecv2Val⟩ := hDeltaPay hNeSelf.symm
  obtain ⟨_, hPresE3⟩ := SacConservation.tokenBalance_reads_contract_val hBal1 hPoolE2
  have hRecvE4 : SacContractBalance.read e4.ctx.storage e4.state.store receiverId = .ok recvOpt2 := by
    have hSlotEq : e4.state.store (e3.ctx.storage.slot .persistent (SacContractBalance.key receiverId)) =
        e3.state.store (e3.ctx.storage.slot .persistent (SacContractBalance.key receiverId)) := by
      obtain ⟨childState, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hCb
      have hCtx30 : e3.ctx = env.ctx := by rw [hCtx3, hCtx2, hCtx1, hCtx0]
      simpa [LedgerState.popAuthFrame, LedgerState.pushAuthFrame, hCtx30] using
        hCbRecvSac _ childState cbRet hRun
    rw [hCtx4, sacRead_congr_slot hSlotEq]; exact hPresE3 receiverId recvOpt2 hRecvE2
  obtain ⟨poolOpt4, hPoolE4, _, hPresE5⟩ := tokenBalance_reads_contract_val_fresh hBal2
  have hAllowStore := HostBridge.tokenAllowance_preserves_store hAllow
  have hPoolE6 : SacContractBalance.read e6.ctx.storage e6.state.store poolId = .ok poolOpt4 := by
    rw [hCtx6, hAllowStore]; exact hPresE5 poolId poolOpt4 hPoolE4
  have hRecvE6 : SacContractBalance.read e6.ctx.storage e6.state.store receiverId = .ok recvOpt2 := by
    rw [hCtx6, hAllowStore]; exact hPresE5 receiverId recvOpt2 hRecvE4
  obtain ⟨_, recvOpt7, poolOpt7, hRecvE7, hPoolE7, hDeltaPull, _, _⟩ :=
    tokenTransferFrom_contract_conserves_sum hPull hRecvE6 hPoolE6
  obtain ⟨hRecv7Val, _⟩ := hDeltaPull hNeSelf
  obtain ⟨_, hPresE8⟩ := SacConservation.tokenBalance_reads_contract_val hBal3 hPoolE7
  have hSetPresSac : ∀ addr,
      e9.state.store (e8.ctx.storage.slot .persistent (SacContractBalance.key addr)) =
        e8.state.store (e8.ctx.storage.slot .persistent (SacContractBalance.key addr)) := fun addr =>
    HostBridge.storageSet_preserves_other_slots hSet _ fun hS =>
      marketKey_ne_sacBalanceKey req.hubAsset addr (congrArg SorobanLean.Host.Storage.Slot.key hS).symm
  have hEvCtxAndStore := HostBridge.emitEvent_preserves_ctx_and_store hEvStep
  have hRecvE10 : SacContractBalance.read e10.ctx.storage e10.state.store receiverId = .ok recvOpt7 := by
    rw [hEvCtxAndStore.1, hEvCtxAndStore.2, hCtx9, sacRead_congr_slot (hSetPresSac receiverId)]
    exact hPresE8 receiverId recvOpt7 hRecvE7
  have hOut : ∀ (e : EnvState), e.ctx = env.ctx → ∀ addr,
      ∀ slot, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key addr) →
      slot ≠ e.ctx.storage.slot .persistent (SacContractBalance.key addr) := fun e hC addr slot hNe => by
    rw [hC]; exact hNe
  have hIso : ∀ slot, slot.durability ≠ .temporary →
      (∀ addr, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key addr)) →
      slot ≠ env.ctx.storage.slot .persistent (marketCodec.encodeKey req.hubAsset) →
      (∀ s s' ret, callbackBody.run s = (.ok ret, s') → s'.store slot = s.store slot) →
      e10.state.store slot = env.state.store slot := by
    intro slot hNonTemp hNonSac hNonMkt hCbPres
    have hCbSlot : e4.state.store slot = e3.state.store slot := by
      obtain ⟨childState, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hCb
      simpa [LedgerState.popAuthFrame, LedgerState.pushAuthFrame] using hCbPres _ childState cbRet hRun
    rw [hEvCtxAndStore.2,
      HostBridge.storageSet_preserves_other_slots hSet slot (by
        rw [hCtx8, hCtx7, hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]; exact hNonMkt),
      HostBridge.tokenBalance_preserves_other_slots hBal3 slot (fun addr =>
        hOut e7 (by rw [hCtx7, hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]) addr slot (hNonSac addr)),
      tokenTransferFrom_contract_preserves_persistent_other_slots hPull slot hNonTemp (fun addr =>
        hOut e6 (by rw [hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]) addr slot (hNonSac addr)),
      congrFun hAllowStore slot,
      HostBridge.tokenBalance_preserves_other_slots hBal2 slot (fun addr =>
        hOut e4 (by rw [hCtx4, hCtx3, hCtx2, hCtx1, hCtx0]) addr slot (hNonSac addr)),
      hCbSlot,
      HostBridge.tokenBalance_preserves_other_slots hBal1 slot (fun addr =>
        hOut e2 (by rw [hCtx2, hCtx1, hCtx0]) addr slot (hNonSac addr)),
      HostBridge.sacTransfer_preserves_persistent_other_slots hPay slot hNonTemp (fun addr =>
        hOut e1 (by rw [hCtx1, hCtx0]) addr slot (hNonSac addr)),
      HostBridge.tokenBalance_preserves_other_slots hBal0 slot (fun addr =>
        hOut e0 hCtx0 addr slot (hNonSac addr)),
      hAuthSlot slot hNonTemp]
  refine ⟨hNeSelf, hAmtPos, hFlashEn, hResGe,
    hFee0, hFeeLe, hFeePos, hTotRep, hBalOut, hBalRep, hReconcile,
    hInv', hShares', hCeil', hCash', hSharesDelta, hSnapEq,
    ⟨poolOpt', recvOpt7, hPool', hRecvE10, hPool'Val,
      by rw [hRecv7Val, hRecv2Val, hTotRep]; ring,
      by rw [hPool'Val, hRecv7Val, hRecv2Val, hTotRep]; ring⟩,
    hGet, hIso, hEv⟩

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
  intro sacId poolId recvId recvWasmHash ownerAcct hubKey storageCtx ttlCtx ctx params cache
    poolInit recvInit initStore initTtl grant baseAuth env req approveCallback hSync
  have hPoolNeRecv : poolId ≠ recvId := by decide
  have hCtxPerm : ConcreteWitness.PermissiveCtx ctx sacId 1000000 :=
    ⟨rfl, fun _ => rfl, fun _ => rfl, by decide⟩
  let parties : List Auth.ContractId := [poolId, recvId]
  let bals0 : Auth.ContractId → Int :=
    fun id => if id = poolId then 50000 else if id = recvId then 100 else 0
  have hSlotNePR : storageCtx.slot .persistent (SacContractBalance.key poolId) ≠
      storageCtx.slot .persistent (SacContractBalance.key recvId) :=
    SacConservation.sacSlot_ne_of_ne hPoolNeRecv storageCtx
  have hKeyNePR : SacContractBalance.key poolId ≠ SacContractBalance.key recvId :=
    fun h => hSlotNePR (congrArg (storageCtx.slot .persistent) h)
  have hMetaNeAsset : storageCtx.slot .instance SacMetadata.metadataKey ≠
      storageCtx.slot .instance SacMetadata.assetKey := by
    intro h; have hk := congrArg SorobanLean.Host.Storage.Slot.key h
    simp [SorobanLean.Host.Storage.Context.slot, SacMetadata.assetKey, SacMetadata.metadataKey,
      SacMetadata.symbolValue] at hk
  let allowSlot := storageCtx.slot .temporary
    (SacAllowance.key (.contractAddress recvId) (.contractAddress poolId))
  let mktSlot := storageCtx.slot .persistent (marketCodec.encodeKey hubKey)
  have hMktNePool : mktSlot ≠ storageCtx.slot .persistent (SacContractBalance.key poolId) :=
    fun h => marketKey_ne_sacBalanceKey hubKey poolId (congrArg SorobanLean.Host.Storage.Slot.key h)
  have hMktNeRecv : mktSlot ≠ storageCtx.slot .persistent (SacContractBalance.key recvId) :=
    fun h => marketKey_ne_sacBalanceKey hubKey recvId (congrArg SorobanLean.Host.Storage.Slot.key h)
  have hInitPool : initStore (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
      some ⟨SacContractBalance.encode poolInit, some 1000000⟩ := by
    simp [initStore, Storage.Context.slot]
  have hInitRecv : initStore (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
      some ⟨SacContractBalance.encode recvInit, some 1000000⟩ := by
    simp [initStore, Storage.Context.slot, hKeyNePR.symm]
  have hInitAllow : initStore allowSlot = some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
    simp [initStore, allowSlot, Storage.Context.slot]
  have hInitMkt : initStore mktSlot =
      some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩ := by
    simp [initStore, mktSlot, Storage.Context.slot, marketKey_ne_sacBalanceKey]
  have hTtlRecvNeSac : ttlCtx.slot .persistent (.instance recvId) ≠
      ttlCtx.slot .persistent (.instance sacId) := by
    intro h; have hk := congrArg SorobanLean.Host.Storage.Slot.key h
    simp [ttlCtx, SorobanLean.Host.Storage.Context.slot] at hk
    exact absurd hk (by decide)
  have hInitTtlRecv : initTtl (ttlCtx.slot .persistent (.instance recvId)) =
      some ⟨.instance (.wasm recvWasmHash), some 1000000⟩ := by
    simp only [initTtl, hTtlRecvNeSac, ↓reduceIte]
  have hNoRef0 : ∀ cid ref, initStore ⟨cid, .persistent, .executableTag ref⟩ = none := by
    intro cid ref
    simp [initStore, Storage.Context.slot, SacContractBalance.key, marketCodec]
  have hNoRefTtl0 : ∀ ref, initTtl (ContractTtl.slot (.reference ref)) = none := by
    intro ref
    simp [initTtl, ContractTtl.slot, Storage.Context.slot]
  have hMetaKeyNe : SacMetadata.metadataKey ≠ SacMetadata.assetKey := by
    intro h; apply hMetaNeAsset; simp [h]
  have hWf0 : ConcreteWitness.WellFormedSacToken sacId parties 1000000 env.state bals0 := by
    refine ⟨rfl, by simp [env, initTtl, ttlCtx, ContractTtl.slot, Storage.Context.slot],
      hNoRef0, hNoRefTtl0, by simp [env, initStore, storageCtx, Storage.Context.slot],
      by simp [env, initStore, storageCtx, Storage.Context.slot, hMetaKeyNe], ?_⟩
    intro owner hIn
    rcases List.mem_cons.mp hIn with rfl | hIn2
    · exact ⟨hInitPool, by simp [bals0]; decide⟩
    · have : owner = recvId := by simpa using hIn2
      subst owner
      exact ⟨hInitRecv, by simp [bals0, hPoolNeRecv.symm]; decide⟩
  have hPreGet : HostBridge.storageGet env .persistent marketCodec hubKey =
      ok (some (PoolAeneas.Proofs.snapOf cache)) := by
    have hRt := marketCodec_roundtrip (PoolAeneas.Proofs.snapOf cache) (by simp [PoolAeneas.Proofs.snapOf, cache, hubKey])
    simp [HostBridge.storageGet, Storage.get, Storage.has,
      SorobanLean.Host.Storage.hasContractData, SorobanLean.Host.Storage.getContractData,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.valueAt, env, ctx, storageCtx, mktSlot, hInitMkt, hRt,
      Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError, Except.map]
  -- Step 0: requireAuth ownerAcct + requireWasmReceiver
  let curInv : Auth.Invocation RuntimeVal := ⟨sacId, "flash_loan", []⟩
  let auth0 : SourceAccountAuth.State :=
    { (baseAuth.pushFrame curInv) with
      trackers := [{ root := grant, consumed := [[]], frames := [{ invocation := curInv, matched := some [] }] }] }
  let e0 : EnvState := { env with state := { env.state with auth := auth0 } }
  have hAuthOk : HostBridge.requireAuth env (.account ownerAcct) = ok e0 := by
    simpa [e0, auth0, env, baseAuth, curInv, SourceAccountAuth.State.pushFrame] using
      ConcreteWitness.requireAuth_source_consume_root env ownerAcct curInv
        [⟨poolId, "flash_loan", []⟩] grant rfl rfl rfl rfl rfl
  have hWfE0 : ConcreteWitness.WellFormedSacToken sacId parties 1000000 e0.state bals0 :=
    hWf0.withAuth auth0
  have hRecvWasmOk : requireWasmReceiver e0 recvId = ok () :=
    requireWasmReceiver_ok ⟨recvWasmHash,
      ConcreteWitness.lookup_wasm_executable_ok ttlCtx initTtl recvId recvWasmHash
        (some 1000000) (fun _ => rfl) hInitTtlRecv⟩
  -- Step 1: pre-balance read (`50000`)
  have hBal0Ok : HostBridge.tokenBalance e0 (.contract poolId) = ok (50000, e0) := by
    have hEq : bals0 poolId = 50000 := by simp [bals0]
    exact hEq ▸ ConcreteWitness.tokenBalance_wellFormed hCtxPerm hWfE0 (by simp [parties])
  -- Step 2: `IScalar.tryMkOpt .I128 50000` & `ops.flash.terms () 10000 50 50000`
  have hTry50000 : IScalar.tryMkOpt .I128 50000 = some 50000#i128 := by decide
  have hTermsSpec := PoolAeneas.Proofs.terms_spec () 10000#i128 50#u32 50000#i128
    (by decide) (by decide) (by decide) (by decide)
  obtain ⟨terms, hTermsOk, hHalf, hHalfSpec, hFeeEq, _, _, _, hTotEq, hOutEq, hRepEq, _⟩ :=
    ResultLemmas.spec_imp_eq_ok hTermsSpec
  have h10000 : (10000#i128).val = 10000 := by decide
  have h50u : (50#u32).val = 50 := by decide
  have h50000 : (50000#i128).val = 50000 := by decide
  have h50 : hHalf = 50 := by unfold FixedPoint.HalfUpSpec.IsHalfUp at hHalfSpec; rw [h10000, h50u] at hHalfSpec; omega
  have hFee50 : terms.fee.val = 50 := by rw [hFeeEq, h50, h50u]; decide
  have hTot10050 : terms.total_repayment.val = 10050 := by rw [hTotEq, h10000, hFee50]; norm_num
  have hOut40000 : terms.balance_after_payout.val = 40000 := by rw [hOutEq, h10000, h50000]; norm_num
  have hRep50050 : terms.balance_after_repayment.val = 50050 := by rw [hRepEq, h50000, hFee50]; norm_num
  -- Step 3: Payout `sacTransfer e0 poolId recvId 10000`
  have hAuthPool : StellarAsset.authorize e0.state (.contract poolId) (some e0.ctx) = .ok e0.state :=
    ConcreteWitness.authorize_direct_invoker (cur := curInv) (inv := ⟨poolId, "flash_loan", []⟩) (rest := [])
      e0.state poolId e0.ctx rfl
      (by simp [e0, auth0, baseAuth, SourceAccountAuth.State.pushFrame])
      (by decide) (by decide)
  obtain ⟨e2, hPayOk, hE2Ctx, hWf2, hE2Auth, hE2Ttl, hE2Signed, _, _⟩ :=
    ConcreteWitness.sacTransfer_wellFormed_ok (src := poolId) (dst := recvId) (amt := 10000)
      hCtxPerm hWfE0 (by simp [parties]) (by simp [parties])
      hPoolNeRecv (by decide) (by simp [bals0])
      (by simp [bals0]; decide) (by simp [bals0, hPoolNeRecv.symm]; decide) hAuthPool
  have hE2Ctx' : e2.ctx = ctx := hE2Ctx
  have hE2Frames : e2.state.auth.frames = [curInv, ⟨poolId, "flash_loan", []⟩] := by
    rw [hE2Auth]; simp [auth0, baseAuth, SourceAccountAuth.State.pushFrame]
  have hE2Allow : e2.state.store allowSlot = some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
    rw [HostBridge.sacTransfer_preserves_other_slots rfl hPayOk allowSlot
      (fun addr h => by dsimp only [allowSlot, Storage.Context.slot] at h; cases h)]
    exact hInitAllow
  have hE2Mkt : e2.state.store mktSlot =
      some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩ := by
    rw [HostBridge.sacTransfer_preserves_persistent_other_slots hPayOk mktSlot
      (by simp [mktSlot, SorobanLean.Host.Storage.Context.slot])
      (fun addr h => marketKey_ne_sacBalanceKey hubKey addr (congrArg SorobanLean.Host.Storage.Slot.key h))]
    exact hInitMkt
  -- Step 4: Post-payout balance read (`40000`)
  have hBal1Ok : HostBridge.tokenBalance e2 (.contract poolId) = ok (40000, e2) := by
    have hBalEq : ConcreteWitness.updateBal bals0 poolId recvId 10000 poolId = 40000 := by
      simp [ConcreteWitness.updateBal, bals0, hPoolNeRecv]
    exact hBalEq ▸ ConcreteWitness.tokenBalance_wellFormed (hE2Ctx' ▸ hCtxPerm) hWf2 (by simp [parties])
  -- Step 5: Invoke receiver callback (`approveCallback` writes allowance `10050`, liveUntil `1000`)
  let entered := LedgerState.pushAuthFrame ⟨recvId, "execute_flash_loan", []⟩ e2.state
  let allowVal : SacAllowance.AllowanceValue := ⟨10050, 1000⟩
  let stAllow := SorobanLean.Host.Storage.updateSlot entered.store allowSlot
    (some ⟨SacAllowance.encode allowVal, some 1000⟩)
  have hWriteAllow : SacAllowance.write ctx.storage ctx.time entered.store
      (.contractAddress recvId) (.contractAddress poolId) 10050 1000 = .ok stAllow :=
    ConcreteWitness.sacAllowance_write_same_deadline_ok (sctx := storageCtx) (time := ctx.time)
      rfl (fun _ => rfl) (by decide) (by decide) (by decide) (by decide) hE2Allow
  have hBody : approveCallback.run entered = (.ok .void, { entered with store := stAllow }) := by
    simp [approveCallback, ExceptT.run, hWriteAllow]
  have hActiveReentry : LedgerState.reentryDistance e2.state.activeFrames recvId = none := by
    have hAct : e2.state.activeFrames = [curInv, ⟨poolId, "flash_loan", []⟩] := by
      simp [LedgerState.State.activeFrames, hE2Signed, hE2Frames]
    rw [hAct]; decide
  have hCallCb := ConcreteWitness.ledgerCall_ok hActiveReentry hBody
  let e4 : EnvState := { e2 with state := LedgerState.popAuthFrame { entered with store := stAllow } }
  have hCbOk : HostBridge.invokeContract e2 recvId "execute_flash_loan" [] approveCallback =
      ok (.void, e4) := by
    simp [HostBridge.invokeContract, HostBridge.liftHost, hCallCb, e4, Except.map]
  have hE4NonTemp : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → e4.state.store slot = e2.state.store slot := fun slot hNT => by
    have hNe : slot ≠ allowSlot := fun h => hNT (h ▸ rfl)
    simp [e4, LedgerState.popAuthFrame, stAllow, Storage.updateSlot, entered, LedgerState.pushAuthFrame, hNe]
  have hWf4 : ConcreteWitness.WellFormedSacToken sacId parties 1000000 e4.state
      (ConcreteWitness.updateBal bals0 poolId recvId 10000) :=
    hWf2.of_nonTemp_store (by simp [e4, LedgerState.popAuthFrame, entered, LedgerState.pushAuthFrame, hE2Signed])
      (by simp [e4, LedgerState.popAuthFrame, entered, LedgerState.pushAuthFrame]) hE4NonTemp
  have hE4Frames : e4.state.auth.frames = [curInv, ⟨poolId, "flash_loan", []⟩] := by
    simp [e4, entered, LedgerState.popAuthFrame, LedgerState.pushAuthFrame,
      SourceAccountAuth.State.popFrame, SourceAccountAuth.State.pushFrame, hE2Frames]
  have hE4AllowSlot : e4.state.store allowSlot = some ⟨SacAllowance.encode allowVal, some 1000⟩ := by
    simp [e4, LedgerState.popAuthFrame, stAllow]
  have hE4Mkt : e4.state.store mktSlot =
      some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩ := by
    rw [hE4NonTemp mktSlot (by simp [mktSlot, Storage.Context.slot])]
    exact hE2Mkt
  -- Step 6: Post-callback balance read (`40000`) + Step 7: Allowance check (`10050 ≥ 10050`)
  have hBal2Ok : HostBridge.tokenBalance e4 (.contract poolId) = ok (40000, e4) := by
    have hBalEq : ConcreteWitness.updateBal bals0 poolId recvId 10000 poolId = 40000 := by
      simp [ConcreteWitness.updateBal, bals0, hPoolNeRecv]
    exact hBalEq ▸ ConcreteWitness.tokenBalance_wellFormed (hE2Ctx' ▸ hCtxPerm) hWf4 (by simp [parties])
  have hAllowOk : HostBridge.tokenAllowance e4 (.contract recvId) (.contract poolId) = ok (10050, e4) := by
    have hExt4 := ConcreteWitness.sacExtend_wellFormed (hE2Ctx' ▸ hCtxPerm) hWf4
    have hRead4 := ConcreteWitness.sacAllowance_read_at (sctx := storageCtx) (time := ctx.time)
      rfl (fun _ => rfl) (by decide) (by decide) hE4AllowSlot
    have hAl := StellarAsset.allowance_effect ctx e4.state e4.state (.contract recvId) (.contract poolId)
      10050 (hE2Ctx' ▸ hExt4) hRead4
    have hE4Ctx' : e4.ctx = ctx := hE2Ctx'
    unfold HostBridge.tokenAllowance HostBridge.liftHost
    rw [hE4Ctx', hAl]; simp [Except.map]; rw [← hE4Ctx']
  -- Step 8: Pull repayment `tokenTransferFrom e4 poolId recvId poolId 10050`
  have hAuthPool4 : StellarAsset.authorize e4.state (.contract poolId) (some e4.ctx) = .ok e4.state :=
    ConcreteWitness.authorize_direct_invoker (cur := curInv) (inv := ⟨poolId, "flash_loan", []⟩) (rest := [])
      e4.state poolId e4.ctx
      (by simp [e4, LedgerState.popAuthFrame, entered, LedgerState.pushAuthFrame, hE2Signed])
      hE4Frames (by decide) (by decide)
  obtain ⟨e7, hPullOk, hE7Ctx, hWf7, _, _, _, _, _⟩ :=
    ConcreteWitness.sacTransferFrom_wellFormed_ok (spender := poolId) (owner := recvId) (dst := poolId)
      (oldAllow := 10050) (amt := 10050) (liveUntil := 1000) (auth' := e4.state.auth)
      (hE2Ctx' ▸ hCtxPerm) hWf4
      (by simp [parties]) (by simp [parties]) hPoolNeRecv.symm (by decide) (by decide)
      (by simp [ConcreteWitness.updateBal, bals0, hPoolNeRecv.symm])
      (by decide) (by decide)
      (by simp [ConcreteWitness.updateBal, bals0, hPoolNeRecv.symm]; decide)
      (by simp [ConcreteWitness.updateBal, bals0, hPoolNeRecv]; decide)
      (by rw [hE2Ctx']; decide) (by rw [hE2Ctx']; decide)
      (by simpa [allowSlot, Storage.Context.slot, hE2Ctx'] using hE4AllowSlot)
      (by simpa [e4] using hAuthPool4)
  have hE7Ctx' : e7.ctx = ctx := hE7Ctx.trans hE2Ctx'
  have hBalFinal : ConcreteWitness.updateBal (ConcreteWitness.updateBal bals0 poolId recvId 10000) recvId poolId 10050 =
      fun id => if id = poolId then 50050 else if id = recvId then 50 else 0 := by
    funext id
    by_cases hp : id = poolId
    · subst hp; simp [ConcreteWitness.updateBal, bals0, hPoolNeRecv]
    · by_cases hr : id = recvId
      · subst hr; simp [ConcreteWitness.updateBal, bals0, hPoolNeRecv.symm]
      · simp [ConcreteWitness.updateBal, bals0, hp, hr]
  rw [hBalFinal] at hWf7
  -- Step 9: Post-repayment balance read (`50050`)
  have hBal3Ok : HostBridge.tokenBalance e7 (.contract poolId) = ok (50050, e7) := by
    have hBalEq : (if poolId = poolId then (50050 : Int) else if poolId = recvId then 50 else 0) = 50050 := by simp
    exact hBalEq ▸ ConcreteWitness.tokenBalance_wellFormed (hE7Ctx' ▸ hCtxPerm) hWf7 (by simp [parties])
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
      cBooked.cash.val = 50050 ∧ cBooked.supplied.val = 50000 + 50 * 10^20 ∧
      cBooked.borrowed = cache.borrowed ∧ cBooked.supply_index = cache.supply_index ∧
      cBooked.borrow_index = cache.borrow_index ∧ cBooked.hub_asset = hubKey := by
    rw [hFeeEq50]; unfold ops.flash.book_fee
    simp only [market_cache.Cache.impl.env, market_cache.Cache.impl.params, bind_ok]
    obtain ⟨pf, hPfOk, hPfVal⟩ := ResultLemmas.spec_imp_eq_ok
      (PoolAeneas.Proofs.from_asset_spec () 50#i128 cache.params.asset_decimals
        (by omega) ⟨by rw [hCacheDec]; decide, by rw [hCacheDec]; decide⟩)
    have hPfEq : pf.val = 50 * 10^20 := by
      have h50v : (50#i128).val = 50 := by decide
      rw [hPfVal, h50v, hCacheDec]
    obtain ⟨c1, hC1Ok, _, _, hNz⟩ := ResultLemmas.spec_imp_eq_ok
      (PoolAeneas.Proofs.add_protocol_revenue_spec cache pf hCacheShares (by omega) (by omega))
    obtain ⟨s, _, hSq, _, hSup1, hC1Eq⟩ := hNz (by omega)
    have hsVal : s = 50 * 10^20 := by
      have := hSq (50 * 10^20) (by unfold FixedPoint.Spec.IsFloor; rw [hPfEq, hCacheSi]; decide)
      rw [hCacheSup] at this; omega
    obtain ⟨c2, hC2Ok⟩ := (PoolAeneas.Proofs.credit_cash_spec c1 50#i128).1.mpr
      ⟨by decide, by rw [show c1.cash = cache.cash by rw [hC1Eq], hCacheCash]; decide⟩
    obtain ⟨hC2Cash, hC2Eq⟩ := (PoolAeneas.Proofs.credit_cash_spec c1 50#i128).2 c2 hC2Ok
    refine ⟨c2, by rw [hPfOk, bind_ok, hC1Ok, bind_ok, hC2Ok], ?_, ?_, ?_, ?_, ?_, ?_⟩
    · rw [hC2Cash, show c1.cash = cache.cash by rw [hC1Eq], hCacheCash]; norm_num
    · rw [show c2.supplied = c1.supplied by rw [hC2Eq], hSup1, hCacheSup, hsVal]
    · rw [hC2Eq, hC1Eq]
    · rw [hC2Eq, hC1Eq]
    · rw [hC2Eq, hC1Eq]
    · rw [hC2Eq, hC1Eq]
  obtain ⟨cBooked, hBookOk, hBookedCash, hBookedSup, hBookedBor, hBookedSi, hBookedBi, hBookedHub⟩ := hBookSpec
  have hCeilOk : ∃ u, guards.require_within_entry_ceiling () cBooked = ok u := by
    rw [PoolAeneas.Proofs.require_within_entry_ceiling_spec () cBooked (by omega)
      (by rw [hBookedSi]; omega) (by rw [hBookedBor]; omega) (by rw [hBookedBi]; omega)]
    refine ⟨⟨by rw [hBookedSup]; unfold PoolAeneas.Proofs.MaxMarketEntry; norm_num,
        50000 + 50 * 10^20,
        by unfold FixedPoint.HalfUpSpec.IsHalfUp; rw [hBookedSup, hBookedSi, hCacheSi]; norm_num,
        by unfold PoolAeneas.Proofs.MaxMarketEntry; norm_num⟩,
      ⟨by rw [hBookedBor, hCacheBor]; unfold PoolAeneas.Proofs.MaxMarketEntry; norm_num,
        0, by unfold FixedPoint.HalfUpSpec.IsHalfUp; rw [hBookedBor, hCacheBor, hBookedBi, hCacheBi]; norm_num,
        by unfold PoolAeneas.Proofs.MaxMarketEntry; norm_num⟩⟩
  obtain ⟨_, hCeil⟩ := hCeilOk
  have hFinalizeOk : ops.flash.finalize () cache terms.fee = ok cBooked := by
    simp [ops.flash.finalize, hBookOk, hCeil, PoolAeneas.Proofs.commit_eq, events.emit_market_state, bind_ok]
  -- Step 11: `storageSet` + `emitEvent`
  let snap := PoolAeneas.Proofs.snapOf cBooked
  have hSnapOk : market_cache.report.Cache.snapshot cBooked = ok snap := snapshot_eq cBooked
  have hSetStep := ConcreteWitness.storageSet_ok e7 .persistent marketCodec hubKey snap
    (by rw [hE7Ctx']; exact fun _ => rfl)
  let mktSlot7 := e7.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey)
  let mktEntry7 : Storage.Entry RuntimeVal :=
    { value := marketCodec.encodeValue snap
      liveUntilLedger := match e7.state.store mktSlot7 with
        | some previous => previous.liveUntilLedger
        | none => e7.ctx.storage.ttlForNewEntry .persistent }
  let e9 : EnvState :=
    { e7 with state := { e7.state with store := Storage.updateSlot e7.state.store mktSlot7 (some mktEntry7) } }
  have hSetOk : HostBridge.storageSet e7 .persistent marketCodec hubKey snap = ok e9 := hSetStep.1
  obtain ⟨e10, hEvOk, hEvList⟩ :=
    HostBridge.emitEvent_appends e9 [.symbol "flash_loan".toUTF8] (.int128 .signed terms.fee.bv)
  -- Assemble the full `flashLoanHostFlow` execution
  have h10000 : (10000#i128).val = 10000 := by decide
  have hFlowOk : flashLoanHostFlow (.account ownerAcct) poolId recvId approveCallback env req =
      ok ({ terms, cache := cBooked, snapshot := snap }, e10) := by
    unfold flashLoanHostFlow; dsimp only [req]
    rw [hAuthOk, bind_ok, hRecvWasmOk, bind_ok, require_positive_amount_ok (by decide), bind_ok,
      hSync, bind_ok, show massert (true = true) = ok () from rfl, bind_ok,
      require_reserves_ok (by decide), bind_ok, hBal0Ok, bind_ok]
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
  have hSnapFits : snap.hub_asset.asset < 2^64 := by simp [snap, PoolAeneas.Proofs.snapOf, hBookedHub, hubKey]
  have hGetOk := storageGet_after_set_and_emit hSetOk hEvOk hSnapFits
  have hEvCtxAndStore := HostBridge.emitEvent_preserves_ctx_and_store hEvOk
  have hE10Ctx : e10.ctx = ctx := hEvCtxAndStore.1.trans (hSetStep.2.1.trans hE7Ctx')
  have hE9Pool : e9.state.store (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
      some ⟨SacContractBalance.encode ⟨50050, true, false⟩, some 1000000⟩ := by
    rw [show e9.state.store (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        e7.state.store (storageCtx.slot .persistent (SacContractBalance.key poolId)) from
      hSetStep.2.2.2.2.2.2 _ (by rw [hE7Ctx']; exact hMktNePool.symm)]
    simpa [Storage.Context.slot] using (hWf7.hasBal poolId (by simp [parties])).1
  have hE9Recv : e9.state.store (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
      some ⟨SacContractBalance.encode ⟨50, true, false⟩, some 1000000⟩ := by
    rw [show e9.state.store (storageCtx.slot .persistent (SacContractBalance.key recvId)) =
        e7.state.store (storageCtx.slot .persistent (SacContractBalance.key recvId)) from
      hSetStep.2.2.2.2.2.2 _ (by rw [hE7Ctx']; exact hMktNeRecv.symm)]
    simpa [Storage.Context.slot, hPoolNeRecv.symm] using (hWf7.hasBal recvId (by simp [parties])).1
  exact ⟨hPreGet, { terms, cache := cBooked, snapshot := snap }, e10, hFlowOk,
    hFee50, hTot10050, hOut40000, hRep50050, hBookedCash, hGetOk,
    ⟨some ⟨50050, true, false⟩, some ⟨50, true, false⟩,
      ConcreteWitness.sacBalanceRead_at (entryTtl := some 1000000) (by rw [hE10Ctx]; exact fun _ => rfl)
        (by decide) (by rw [hE10Ctx, hEvCtxAndStore.2]; exact hE9Pool),
      ConcreteWitness.sacBalanceRead_at (entryTtl := some 1000000) (by rw [hE10Ctx]; exact fun _ => rfl)
        (by decide) (by rw [hE10Ctx, hEvCtxAndStore.2]; exact hE9Recv),
      rfl, rfl⟩,
    ⟨e9.state.events.toList, by simpa [e9, hE7Ctx', ctx, LedgerState.Context.contractId] using hEvList⟩⟩

/-! ## 5. SAC Balance Conservation for All Pool & Controller→Pool Flows -/

private theorem poolMutatorFlow_conserves_sac {α β : Type}
    {poolOwner : StellarAsset.Address} {hubAsset : types.pool.HubAssetKey}
    {topic : String} {account : Result α}
    {extract : α → β × types.pool.MarketStateSnapshot × PoolTransfer × Std.I128}
    {env next : EnvState} {out : β}
    {fromId toId : Auth.ContractId} {delta : Int}
    {fromOpt toOpt : Option SacContractBalance.BalanceValue}
    (hFlow : poolMutatorFlow poolOwner hubAsset topic account extract env = ok (out, next))
    (hXfer : ∀ a snap xfer evAmt, account = ok a → extract a = (out, snap, xfer, evAmt) →
      xfer = .direct (.contract fromId) (.contract toId) delta ∨
      xfer = .nonzero (.contract fromId) (.contract toId) delta)
    (hFrom : SacContractBalance.read env.ctx.storage env.state.store fromId = .ok fromOpt)
    (hTo : SacContractBalance.read env.ctx.storage env.state.store toId = .ok toOpt) :
    SacConservesDelta env next fromId toId delta fromOpt toOpt := by
  obtain ⟨e1, a, snap, xfer, evAmt, e2, e3, h1, hAcc, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hFlow
  have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
  have hCtx2 := PoolTransfer.preserves_ctx h2
  have hCtx3 := HostBridge.storageSet_preserves_ctx h3
  have hEvCtxAndStore := HostBridge.emitEvent_preserves_ctx_and_store h4
  have hPersSet : ∀ owner e (hSet : HostBridge.storageSet e .persistent marketCodec hubAsset snap = ok e3),
      e3.state.store (e.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        e.state.store (e.ctx.storage.slot .persistent (SacContractBalance.key owner)) := fun owner e hSet =>
    HostBridge.storageSet_preserves_other_slots hSet _ fun hSlot =>
      marketKey_ne_sacBalanceKey hubAsset owner (congrArg SorobanLean.Host.Storage.Slot.key hSlot).symm
  have hReadAfter : ∀ (e : EnvState) (optF optT : Option SacContractBalance.BalanceValue)
      (hC : e.ctx = e2.ctx)
      (hSF : e.state.store (e2.ctx.storage.slot .persistent (SacContractBalance.key fromId)) =
        e2.state.store (e2.ctx.storage.slot .persistent (SacContractBalance.key fromId)))
      (hST : e.state.store (e2.ctx.storage.slot .persistent (SacContractBalance.key toId)) =
        e2.state.store (e2.ctx.storage.slot .persistent (SacContractBalance.key toId)))
      (hD : SacConservesDelta env e2 fromId toId delta fromOpt toOpt),
      SacConservesDelta env e fromId toId delta fromOpt toOpt := by
    intro e optF optT hC hSF hST ⟨h0, f', t', hF', hT', hNe, hEq, hSum⟩
    refine ⟨h0, f', t', ?_, ?_, hNe, hEq, hSum⟩
    · rw [hC, sacRead_congr_slot hSF]; exact hF'
    · rw [hC, sacRead_congr_slot hST]; exact hT'
  have hSac2 : SacConservesDelta env e2 fromId toId delta fromOpt toOpt := by
    have hAuthFrom : SacContractBalance.read e1.ctx.storage e1.state.store fromId = .ok fromOpt := by
      rw [hCtx1, sacRead_congr_slot (HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp [Storage.Context.slot]))]
      exact hFrom
    have hAuthTo : SacContractBalance.read e1.ctx.storage e1.state.store toId = .ok toOpt := by
      rw [hCtx1, sacRead_congr_slot (HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp [Storage.Context.slot]))]
      exact hTo
    rcases hXfer a snap xfer evAmt hAcc hExt with rfl | rfl
    · dsimp [PoolTransfer.run] at h2
      exact sacTransfer_contract_conserves_sum (env := e1) h2 hAuthFrom hAuthTo
    · by_cases hz : delta = 0
      · simp only [PoolTransfer.run, hz, ↓reduceIte, ok.injEq] at h2
        subst h2; subst hz
        exact ⟨le_refl 0, fromOpt, toOpt, hAuthFrom, hAuthTo, fun _ => ⟨by omega, by omega⟩, fun _ => ⟨rfl, rfl⟩, rfl⟩
      · simp only [PoolTransfer.run, hz, ↓reduceIte] at h2
        exact sacTransfer_contract_conserves_sum (env := e1) h2 hAuthFrom hAuthTo
  exact hReadAfter next fromOpt toOpt (hEvCtxAndStore.1.trans hCtx3)
    (by rw [hEvCtxAndStore.2]; exact hPersSet fromId e2 h3)
    (by rw [hEvCtxAndStore.2]; exact hPersSet toId e2 h3) hSac2

private theorem inbound_refund_conserves_sac {β : Type}
    {payerId poolId : Auth.ContractId}
    {grossAmt netAmt refundAmt : Int}
    {inner : EnvState → Result (β × EnvState)}
    {env next : EnvState} {out : β}
    {payerOpt poolOpt : Option SacContractBalance.BalanceValue}
    (hFlow : withInboundSacTransfer (.contract payerId) (.contract poolId) grossAmt inner env = ok (out, next))
    (hNet : 0 ≤ netAmt ∧ netAmt = grossAmt - refundAmt)
    (hInner : ∀ e1 poolOpt1 payerOpt1,
      inner e1 = ok (out, next) →
      SacContractBalance.read e1.ctx.storage e1.state.store poolId = .ok poolOpt1 →
      SacContractBalance.read e1.ctx.storage e1.state.store payerId = .ok payerOpt1 →
      SacConservesDelta e1 next poolId payerId refundAmt poolOpt1 payerOpt1)
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    SacConservesDelta env next payerId poolId netAmt payerOpt poolOpt := by
  obtain ⟨e1, hIn, hPoolFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨_, payerOpt1, poolOpt1, hPayer1, hPool1, hInNe, hInEq, hInSum⟩ :=
    sacTransfer_contract_conserves_sum hIn hPayer hPool
  obtain ⟨_, poolOpt2, payerOpt2, hPool2, hPayer2, hRefNe, hRefEq, hRefSum⟩ :=
    hInner e1 poolOpt1 payerOpt1 hPoolFlow hPool1 hPayer1
  refine ⟨hNet.1, payerOpt2, poolOpt2, hPayer2, hPool2, ?_, ?_, by omega⟩
  · intro hNe; obtain ⟨hP1, hPl1⟩ := hInNe hNe; obtain ⟨hPl2, hP2⟩ := hRefNe hNe.symm; omega
  · intro hEq; obtain ⟨hP1, hPl1⟩ := hInEq hEq; obtain ⟨hPl2, hP2⟩ := hRefEq hEq.symm; omega

private theorem repay_accounting_net_eq {action : types.pool.PoolAction}
    {out : ops.repay.RepayOutcome} (h : ops.repay.accounting () action = ok out) :
    0 ≤ out.mutation.actual_amount.val ∧
    out.mutation.actual_amount.val = action.amount.val - out.overpayment.val := by
  unfold ops.repay.accounting at h
  obtain ⟨⟨c0, p0⟩, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨⟨bu, ov⟩, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨o, ho, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨nr, hnr, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨_, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨pos1, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨c1, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨c2, hc2, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨snap, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨mut', hmut, hRet⟩ := ResultLemmas.bind_eq_ok h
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
  obtain ⟨_, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨c0, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨sf, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨ap, _, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨o, ho, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨rf, hrf, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨c1, hc1, h⟩ := ResultLemmas.bind_eq_ok h
  obtain ⟨_, _, hRet⟩ := ResultLemmas.bind_eq_ok h
  simp only [ok.injEq] at hRet; subst hRet
  have hSub := PoolAeneas.Proofs.sub_unwrap_eq_ok _ _
    (by intro v; simp [ops.recapitalize.accounting.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once])
    _ _ _ _ ho hrf
  have hNonneg : 0 ≤ ap.val := ((PoolAeneas.Proofs.credit_cash_spec c0 ap).1.mp ⟨c1, hc1⟩).1
  exact ⟨hNonneg, by dsimp only; omega⟩

/-- SAC balance conservation for `controllerSupplyPoolFlow` (`supplyFlow`). -/
theorem supplyFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (payerId poolId : Auth.ContractId)
    (env next : EnvState) (entry : types.pool.PoolSupplyEntry)
    (mutation : types.pool.PoolPositionMutation)
    (payerOpt poolOpt : Option SacContractBalance.BalanceValue)
    (hFlow : controllerSupplyPoolFlow poolOwner (.contract payerId) (.contract poolId) env entry =
      ok (mutation, next))
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    SacConservesDelta env next payerId poolId entry.action.amount.val payerOpt poolOpt := by
  obtain ⟨e1, hIn, hPoolFlow⟩ := ResultLemmas.bind_eq_ok hFlow
  obtain ⟨hNonneg, payerOpt', poolOpt', hPayer1, hPool1, hNe, hEq, hSum⟩ :=
    sacTransfer_contract_conserves_sum hIn hPayer hPool
  obtain ⟨e2, ⟨mut', snap⟩, _, _, _, _, e3, h1, _, hExt, h2, h3, h4⟩ := poolMutatorFlow_ok_elim hPoolFlow
  cases hExt
  obtain ⟨hCtx, hSlot⟩ := poolMutatorFlow_preserves_other_slots h1 h2 h3 h4
  have hSlotPres : ∀ owner,
      next.state.store (e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        e1.state.store (e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) := fun owner =>
    hSlot _ (by simp [Storage.Context.slot]) (.inl rfl) fun hS =>
      marketKey_ne_sacBalanceKey entry.action.hub_asset owner (congrArg Storage.Slot.key hS).symm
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
    SacConservesDelta env next poolId recipientId out.net_transfer.val poolOpt recipOpt := by
  refine poolMutatorFlow_conserves_sac hFlow ?_ hPool hRecip
  intro out' _ _ _ _ hExt; cases hExt; exact .inl rfl

/-- SAC balance conservation for `borrowFlow`. -/
theorem borrowFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (poolId recipientId : Auth.ContractId)
    (env next : EnvState) (entry : types.pool.PoolBorrowEntry)
    (out : ops.borrow.BorrowOutcome)
    (poolOpt recipOpt : Option SacContractBalance.BalanceValue)
    (hFlow : borrowFlow poolOwner (.contract poolId) (.contract recipientId) env entry = ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hRecip : SacContractBalance.read env.ctx.storage env.state.store recipientId = .ok recipOpt) :
    SacConservesDelta env next poolId recipientId out.mutation.actual_amount.val poolOpt recipOpt := by
  refine poolMutatorFlow_conserves_sac hFlow ?_ hPool hRecip
  intro out' _ _ _ _ hExt; cases hExt; exact .inl rfl

/-- SAC balance conservation for pool-side `poolRepayFlow` (outgoing overpayment refund). -/
theorem poolRepayFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (poolId payerId : Auth.ContractId)
    (env next : EnvState) (action : types.pool.PoolAction)
    (out : ops.repay.RepayOutcome)
    (poolOpt payerOpt : Option SacContractBalance.BalanceValue)
    (hFlow : poolRepayFlow poolOwner (.contract poolId) (.contract payerId) env action = ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt) :
    SacConservesDelta env next poolId payerId out.overpayment.val poolOpt payerOpt := by
  refine poolMutatorFlow_conserves_sac hFlow ?_ hPool hPayer
  intro out' _ _ _ _ hExt; cases hExt; exact .inr rfl

/-- SAC balance conservation for combined `controllerRepayPoolFlow` (`repayFlow`). -/
theorem repayFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (payerId poolId : Auth.ContractId)
    (env next : EnvState) (action : types.pool.PoolAction)
    (out : ops.repay.RepayOutcome)
    (payerOpt poolOpt : Option SacContractBalance.BalanceValue)
    (hFlow : controllerRepayPoolFlow poolOwner (.contract payerId) (.contract poolId) env action =
      ok (out, next))
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    SacConservesDelta env next payerId poolId out.mutation.actual_amount.val payerOpt poolOpt := by
  have hNet : 0 ≤ out.mutation.actual_amount.val ∧
      out.mutation.actual_amount.val = action.amount.val - out.overpayment.val := by
    obtain ⟨e1, _, hPoolFlow⟩ := ResultLemmas.bind_eq_ok hFlow
    obtain ⟨_, out', _, _, _, _, _, _, hAcc, hExt, _, _, _⟩ := poolMutatorFlow_ok_elim hPoolFlow
    cases hExt; exact repay_accounting_net_eq hAcc
  exact inbound_refund_conserves_sac hFlow hNet
    (fun e1 poolOpt1 payerOpt1 hPF hP1 hPy1 =>
      poolRepayFlow_conserves_sac_balances poolOwner poolId payerId e1 next action out poolOpt1 payerOpt1 hPF hP1 hPy1)
    hPayer hPool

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
    SacConservesDelta env next poolId payerId out.refund.val poolOpt payerOpt := by
  refine poolMutatorFlow_conserves_sac hFlow ?_ hPool hPayer
  intro ⟨out', snap⟩ _ _ _ _ hExt; cases hExt; exact .inr rfl

/-- SAC balance conservation for combined `controllerRecapitalizePoolFlow` (`recapitalizeFlow`). -/
theorem recapitalizeFlow_conserves_sac_balances (poolOwner : StellarAsset.Address)
    (payerId poolId : Auth.ContractId) (hubAsset : types.pool.HubAssetKey)
    (env next : EnvState) (amount : Std.I128)
    (out : ops.recapitalize.RecapitalizationOutcome)
    (payerOpt poolOpt : Option SacContractBalance.BalanceValue)
    (hFlow : controllerRecapitalizePoolFlow poolOwner (.contract payerId) (.contract poolId)
      hubAsset env amount = ok (out, next))
    (hPayer : SacContractBalance.read env.ctx.storage env.state.store payerId = .ok payerOpt)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    SacConservesDelta env next payerId poolId out.mutation.actual_amount.val payerOpt poolOpt := by
  have hNet : 0 ≤ out.mutation.actual_amount.val ∧
      out.mutation.actual_amount.val = amount.val - out.refund.val := by
    obtain ⟨e1, _, hPoolFlow⟩ := ResultLemmas.bind_eq_ok hFlow
    obtain ⟨_, ⟨out', snap⟩, _, _, _, _, _, _, hAcc, hExt, _, _, _⟩ := poolMutatorFlow_ok_elim hPoolFlow
    cases hExt
    obtain ⟨out'', hR, hS⟩ := ResultLemmas.bind_eq_ok hAcc
    rw [snapshot_eq, bind_ok, ok.injEq, Prod.mk.injEq] at hS
    obtain ⟨rfl, rfl⟩ := hS
    exact recapitalize_accounting_net_eq hR
  exact inbound_refund_conserves_sac hFlow hNet
    (fun e1 poolOpt1 payerOpt1 hPF hP1 hPy1 =>
      poolRecapitalizeFlow_conserves_sac_balances poolOwner poolId payerId hubAsset e1 next amount out poolOpt1 payerOpt1 hPF hP1 hPy1)
    hPayer hPool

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
    SacConservesDelta env next poolId receiverId out.mutation.amount_received.val poolOpt recvOpt := by
  refine poolMutatorFlow_conserves_sac hFlow ?_ hPool hRecv
  intro ⟨out', snap⟩ _ _ _ _ hExt; cases hExt; exact .inl rfl

/-- SAC balance conservation for `revenueFlow` (pays protocol revenue directly to `poolOwner`). -/
theorem revenueFlow_conserves_sac_balances (poolOwnerId poolId : Auth.ContractId)
    (env next : EnvState) (hubAsset : types.pool.HubAssetKey)
    (out : ops.revenue.RevenueOutcome)
    (poolOpt ownerOpt : Option SacContractBalance.BalanceValue)
    (hFlow : revenueFlow (.contract poolOwnerId) (.contract poolId) env hubAsset = ok (out, next))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hOwner : SacContractBalance.read env.ctx.storage env.state.store poolOwnerId = .ok ownerOpt) :
    SacConservesDelta env next poolId poolOwnerId out.mutation.actual_amount.val poolOpt ownerOpt := by
  refine poolMutatorFlow_conserves_sac hFlow ?_ hPool hOwner
  intro ⟨out', snap⟩ _ _ _ _ hExt; cases hExt; exact .inr rfl

/-! ## 6. Two-Step Host Round-Trip No-Drain / No-Underpayment & Concrete Non-Vacuity -/

private theorem HostMarketSynced.thread_snapshot {env1 : EnvState}
    {key1 key2 : types.pool.HubAssetKey} {snap1 : types.pool.MarketStateSnapshot}
    {c2 : market_cache.Cache}
    (hSameKey : key2 = key1) (hHost2 : HostMarketSynced env1 key2 c2)
    (hGet1 : HostBridge.storageGet env1 .persistent marketCodec key1 = ok (some snap1)) :
    ∃ raw2 : types.pool.PoolStateRaw,
      storedState key2 = ok raw2 ∧ snapshotOfRaw key2 raw2 = snap1 := by
  obtain ⟨raw2, hRaw2, hHost2Get⟩ := hHost2.host_synced
  rw [hSameKey] at hHost2Get
  have hEq := hHost2Get.symm.trans hGet1
  simp only [ok.injEq, Option.some.injEq] at hEq
  exact ⟨raw2, hRaw2, by simpa [hSameKey] using hEq⟩

private theorem twoStep_sac_roundtrip {e0 e1 e2 : EnvState} {aId bId : Auth.ContractId}
    {d1 d2 : Int} {a0 b0 : Option SacContractBalance.BalanceValue}
    (hNe : aId ≠ bId)
    (hS1 : SacConservesDelta e0 e1 aId bId d1 a0 b0)
    (hS2 : ∀ {b1 a1},
      SacContractBalance.read e1.ctx.storage e1.state.store bId = .ok b1 →
      SacContractBalance.read e1.ctx.storage e1.state.store aId = .ok a1 →
      SacConservesDelta e1 e2 bId aId d2 b1 a1) :
    ∃ a2 b2,
      SacContractBalance.read e2.ctx.storage e2.state.store aId = .ok a2 ∧
      SacContractBalance.read e2.ctx.storage e2.state.store bId = .ok b2 ∧
      sacBalanceVal a2 = sacBalanceVal a0 - d1 + d2 ∧
      sacBalanceVal b2 = sacBalanceVal b0 + d1 - d2 ∧
      sacBalanceVal a2 + sacBalanceVal b2 = sacBalanceVal a0 + sacBalanceVal b0 := by
  obtain ⟨_, a1, b1, ha1, hb1, hd1, _, _⟩ := hS1
  obtain ⟨ha1V, hb1V⟩ := hd1 hNe
  obtain ⟨_, b2, a2, hb2, ha2, hd2, _, _⟩ := hS2 hb1 ha1
  obtain ⟨hb2V, ha2V⟩ := hd2 hNe.symm
  exact ⟨a2, b2, ha2, hb2, by omega, by omega, by omega⟩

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
  have hSupPost := supplyFlow_accounting_and_isolation poolOwner (.contract payerId) (.contract poolId)
    env0 env1 supplyEntry c1 hHost1 hinv1 hdec1 supMut hSup
  obtain ⟨c1', _, hGet1⟩ := hSupPost.2.2.2.2.2.1
  obtain ⟨_, _, hPoolSup⟩ := ResultLemmas.bind_eq_ok hSup
  obtain ⟨e1', ⟨_, snap1⟩, _, _, _, _, _, _, hSupApp, hExtS, _, _, _⟩ := poolMutatorFlow_ok_elim hPoolSup
  cases hExtS
  obtain ⟨hA1, hfit1⟩ := PoolAeneas.Proofs.supply_fit_of_ok () supplyEntry c1 hHost1.synced hinv1 hdec1
    (supMut, snap1) hSupApp
  obtain ⟨_, _, minted, _, hFloorMint, hMint0, _, _, hPosMint, _, _⟩ :=
    PoolAeneas.Proofs.supply_apply_spec () supplyEntry c1 hHost1.synced hinv1 hdec1 hA1 hfit1
      (supMut, snap1) hSupApp
  have hdec2 : c2.params.asset_decimals.val ≤ 18 := by rw [hSameDec]; exact hdec1
  have hWdPost := withdrawFlow_accounting_and_isolation poolOwner (.contract poolId) (.contract payerId)
    isl env1 env2 wdEntry c2 hHost2 hinv2 hdec2 wdOut hWd
  have hGet2 := hWdPost.2.2.2.2.2.2.2.2.1
  obtain ⟨raw2, hRaw2, hMatchSnap⟩ := HostMarketSynced.thread_snapshot hSameKey hHost2 hGet1
  obtain ⟨_, _, _, _, _, _, _, _, hWdAcc, hExtW, _, _, _⟩ := poolMutatorFlow_ok_elim hWd
  cases hExtW
  have hfitWd := PoolAeneas.Proofs.withdraw_fit_of_ok () isl wdEntry c2 hHost2.synced wdOut hWdAcc
  obtain ⟨_, _, _, _, _, _, _, hAll, _, _, _, _, _, _, hNetLe, _⟩ :=
    PoolAeneas.Proofs.withdraw_accounting_spec () isl wdEntry c2 hHost2.synced hinv2 hdec2 hfitWd wdOut hWdAcc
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
  have hGrossLeF0 : wdOut.mutation.actual_amount.val ≤ F0 := (hAll r0 H0 F0 hr0 hH0 hF0).1
  unfold FixedPoint.Spec.IsFloor at hFloorMint hF0
  rw [ite_eq_left hinv1.si_pos] at hFloorMint
  rw [ite_eq_left hDenPos] at hF0
  have hIdxMul : minted * c2.supply_index.val ≤ minted * c1.supply_index.val :=
    Int.mul_le_mul_of_nonneg_left hIdxLe hMint0
  have hScaledLe : F0 * (10^27 * 10^(27 - c2.params.asset_decimals.val)) ≤
      supplyEntry.action.amount.val * (10^27 * 10^(27 - c2.params.asset_decimals.val)) := by
    rw [hPosEq] at hF0; rw [hSameDec]; have h1 := hF0.1; rw [hSameDec] at h1; nlinarith [hFloorMint.1]
  have hF0Le : F0 ≤ supplyEntry.action.amount.val := le_of_mul_le_mul_right hScaledLe hDenPos
  have hGrossLe : wdOut.mutation.actual_amount.val ≤ supplyEntry.action.amount.val := by omega
  have hNetLeDep : wdOut.net_transfer.val ≤ supplyEntry.action.amount.val := by omega
  obtain ⟨payerOpt2, poolOpt2, hPayer2, hPool2, hBalP, hBalPl, hBalSum⟩ :=
    twoStep_sac_roundtrip hNe
      (supplyFlow_conserves_sac_balances poolOwner payerId poolId env0 env1 supplyEntry supMut payerOpt0 poolOpt0 hSup hPayer0 hPool0)
      (fun hPl1 hPy1 => withdrawFlow_conserves_sac_balances poolOwner poolId payerId isl env1 env2 wdEntry wdOut _ _ hWd hPl1 hPy1)
  exact ⟨hGrossLe, hNetLeDep, ⟨c1', raw2, hRaw2, hGet1, hMatchSnap, hGet2⟩,
    payerOpt2, poolOpt2, hPayer2, hPool2, by omega, by omega, hBalSum⟩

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
  have hBorPost := borrowFlow_accounting_and_isolation poolOwner (.contract poolId)
    (.contract borrowerId) env0 env1 borEntry c1 hHost1 hinv1 hdec1 borOut hBor
  have hGet1 := hBorPost.2.2.2.2.2.1
  clear hBorPost
  obtain ⟨_, _, _, _, _, _, _, _, hBorAcc, hExtB, _, _, _⟩ := poolMutatorFlow_ok_elim hBor
  cases hExtB
  have hA1 := PoolAeneas.Proofs.borrow_fit_of_ok () borEntry c1 hHost1.synced hdec1 borOut hBorAcc
  obtain ⟨_, _, _, _, minted, hCeilMint, hMintPos, hPosMint, hBorAct, _⟩ :=
    PoolAeneas.Proofs.borrow_accounting_spec () borEntry c1 hHost1.synced hinv1 hdec1 hA1 borOut hBorAcc
  have hdec2 : c2.params.asset_decimals.val ≤ 18 := by rw [hSameDec]; exact hdec1
  have hRepPost := repayFlow_accounting_and_isolation poolOwner (.contract borrowerId)
    (.contract poolId) env1 env2 repAction c2 hHost2 hinv2 hdec2 repOut hRep
  have hGet2 := hRepPost.2.2.1
  clear hRepPost
  obtain ⟨raw2, hRaw2, hMatchSnap⟩ := HostMarketSynced.thread_snapshot hSameKey hHost2 hGet1
  obtain ⟨_, _, hPoolRep⟩ := ResultLemmas.bind_eq_ok hRep
  obtain ⟨_, _, _, _, _, _, _, _, hRepAcc, hExtR, _, _, _⟩ := poolMutatorFlow_ok_elim hPoolRep
  cases hExtR
  have hfitRep := PoolAeneas.Proofs.repay_fit_of_ok () repAction c2 hHost2.synced repOut hRepAcc
  obtain ⟨_, _, _, _, _, _, _, hRepCases, _⟩ :=
    PoolAeneas.Proofs.repay_accounting_spec () repAction c2 hHost2.synced hinv2 hdec2 hfitRep repOut hRepAcc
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
  have hRepGe : borEntry.action.amount.val ≤ repOut.mutation.actual_amount.val := by
    by_cases hGeD : D ≤ repAction.amount.val
    · have hActD := (hFull hGeD).2
      have hScaled : borEntry.action.amount.val * (10^27 * 10^(27 - c2.params.asset_decimals.val)) ≤
          D * (10^27 * 10^(27 - c2.params.asset_decimals.val)) := by
        rw [hPosEq] at hD; rw [hSameDec]; have h1 := hD.1; rw [hSameDec] at h1; nlinarith [hCeilMint.1]
      have hLeD := le_of_mul_le_mul_right hScaled hDenPos
      omega
    · obtain ⟨hActEq, hFl⟩ := hPart (by omega)
      unfold FixedPoint.Spec.IsFloor at hFl
      rw [ite_eq_left hinv2.bi_pos] at hFl
      rw [hPosEq, hClosed, sub_zero] at hFl
      have hScaled : borEntry.action.amount.val * (10^27 * 10^(27 - c2.params.asset_decimals.val)) ≤
          repAction.amount.val * (10^27 * 10^(27 - c2.params.asset_decimals.val)) := by
        rw [hSameDec]; have h1 := hFl.1; rw [hSameDec] at h1; nlinarith [hCeilMint.1]
      rw [hActEq]; exact le_of_mul_le_mul_right hScaled hDenPos
  have hSac1 := borrowFlow_conserves_sac_balances poolOwner poolId borrowerId env0 env1 borEntry
    borOut poolOpt0 borrowerOpt0 hBor hPool0 hBor0
  rw [hBorAct] at hSac1
  obtain ⟨poolOpt2, borrowerOpt2, hPool2, hBor2, hBalPl, hBalB, hBalSum⟩ :=
    twoStep_sac_roundtrip hNe.symm hSac1
      (fun hB1 hP1 => repayFlow_conserves_sac_balances poolOwner borrowerId poolId env1 env2 repAction repOut _ _ hRep hB1 hP1)
  exact ⟨hRepGe, ⟨raw2, hRaw2, hGet1, hMatchSnap, hGet2⟩,
    borrowerOpt2, poolOpt2, hBor2, hPool2, by omega, by omega, by omega⟩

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
  have hSetStep := ConcreteWitness.storageSet_ok env .persistent marketCodec hubKey snap (fun _ => rfl)
  have hGet := HostBridge.storageGet_after_set hSetStep.1 (marketCodec_roundtrip snap (by decide))
  obtain ⟨e2, hEv, hEvList⟩ := HostBridge.emitEvent_appends _
    [.symbol "supply".toUTF8] (.int128 .signed snap.cash.bv)
  exact ⟨_, e2, hSetStep.1, hGet, hEv, by simpa [env, state, ctx, LedgerState.Context.contractId] using hEvList⟩

/-! ## 7. Arbitrary-Length Multi-Step Pool Solvency & No-Drain Induction -/

private theorem sacTransfer_contract_dest_read_exists {env next : EnvState}
    {fromId destId : Auth.ContractId} {amt : Int}
    (hT : HostBridge.sacTransfer env (.contract fromId) (.contract destId) amt = ok next) :
    ∃ destOpt, SacContractBalance.read env.ctx.storage env.state.store destId = .ok destOpt := by
  obtain ⟨st, hTr, rfl⟩ := HostBridge.sacTransfer_elim hT
  obtain ⟨hNonneg, _, live, spent, received, _, hAuth, hExt, hSpend, hRec, _, _⟩ :=
    StellarAsset.transfer_ok_elim hTr
  obtain ⟨spentStore, hSpendSt, hSpEq⟩ := SacContractBalance.map_eq_ok hSpend
  obtain ⟨_, _, _, _, _, _, hSpOther⟩ := SacContractBalance.spend_bal_effect hNonneg hSpendSt
  obtain ⟨recStore, hRecSt, _⟩ := SacContractBalance.map_eq_ok hRec
  obtain ⟨midOpt, _, hR1, _, _, _, _⟩ := SacContractBalance.receive_bal_effect hRecSt
  have hNonNonce := (LedgerState.authorizeAddressOpt_default_preserves hAuth).2
  have hLiveSlot :
      live.store (env.ctx.storage.slot .persistent (SacContractBalance.key destId)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key destId)) := by
    rw [(StellarAsset.extend_preserves_fields hExt).1]
    exact hNonNonce _ fun key hEq => by
      have hDur := congrArg Storage.Slot.durability hEq
      simp [Storage.Context.slot, LedgerState.nonceSlot_durability] at hDur
  by_cases hSame : destId = fromId
  · subst hSame
    obtain ⟨prevOpt, _, hRS1, _, _, _, _⟩ := SacContractBalance.spend_bal_effect hNonneg hSpendSt
    refine ⟨prevOpt, ?_⟩
    rw [SacContractBalance.read_congr_slot hLiveSlot |>.symm]; exact hRS1
  · have hSpSlot :
        spent.store (env.ctx.storage.slot .persistent (SacContractBalance.key destId)) =
          live.store (env.ctx.storage.slot .persistent (SacContractBalance.key destId)) := by
      rw [← hSpEq]
      exact hSpOther _ (SacConservation.sacSlot_ne_of_ne hSame env.ctx.storage)
    refine ⟨midOpt, ?_⟩
    rw [SacContractBalance.read_congr_slot (hSpSlot.trans hLiveSlot) |>.symm]
    exact hR1

private theorem sacTransfer_from_contract_pool_bound {env next : EnvState}
    {poolId destId : Auth.ContractId} {amt : Int}
    {poolOpt : Option SacContractBalance.BalanceValue}
    (hT : HostBridge.sacTransfer env (.contract poolId) (.contract destId) amt = ok next)
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    0 ≤ amt ∧
    ∃ poolOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      sacBalanceVal poolOpt - amt ≤ sacBalanceVal poolOpt' := by
  obtain ⟨destOpt, hDest⟩ := sacTransfer_contract_dest_read_exists hT
  obtain ⟨hNonneg, poolOpt', _, hPool', _, hDiff, hSame, _⟩ :=
    sacTransfer_contract_conserves_sum hT hPool hDest
  refine ⟨hNonneg, poolOpt', hPool', ?_⟩
  by_cases hEq : poolId = destId
  · have hVal := (hSame hEq).1; omega
  · have hVal := (hDiff hEq).1; omega

private theorem poolMutatorFlow_sac_cash_le {poolId : Auth.ContractId}
    {env e1 e2 e3 next : EnvState} {hubAsset : types.pool.HubAssetKey}
    {topic : String} {poolOwner : StellarAsset.Address}
    {snap : types.pool.MarketStateSnapshot} {xfer : PoolTransfer} {evAmt : Std.I128}
    {destId : Auth.ContractId} {amt : Int}
    (h1 : HostBridge.requireAuth env poolOwner = ok e1)
    (h2 : xfer.run e1 = ok e2)
    (h3 : HostBridge.storageSet e2 .persistent marketCodec hubAsset snap = ok e3)
    (h4 : HostBridge.emitEvent e3 [.symbol topic.toUTF8] (.int128 .signed evAmt.bv) = ok next)
    (hXfer : xfer = .none ∧ amt = 0 ∨
             xfer = .direct (.contract poolId) (.contract destId) amt ∨
             xfer = .nonzero (.contract poolId) (.contract destId) amt)
    {poolOpt : Option SacContractBalance.BalanceValue}
    (hPool0 : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt) :
    0 ≤ amt ∧
    ∃ poolOpt',
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
      sacBalanceVal poolOpt - amt ≤ sacBalanceVal poolOpt' := by
  have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
  have hAuthSlot := HostBridge.requireAuth_preserves_non_temp_slots h1
  have hPool1 : SacContractBalance.read e1.ctx.storage e1.state.store poolId = .ok poolOpt := by
    rw [hCtx1, sacRead_congr_slot (hAuthSlot _ (by simp [Storage.Context.slot]))]; exact hPool0
  have hCtx2 := PoolTransfer.preserves_ctx h2
  have hPost : ∀ poolOpt2,
      SacContractBalance.read e2.ctx.storage e2.state.store poolId = .ok poolOpt2 →
      SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt2 := by
    intro poolOpt2 hPool2
    have hCtx3 := HostBridge.storageSet_preserves_ctx h3
    have hEv := HostBridge.emitEvent_preserves_ctx_and_store h4
    have hSlot3 : e3.state.store (e2.ctx.storage.slot .persistent (SacContractBalance.key poolId)) =
        e2.state.store (e2.ctx.storage.slot .persistent (SacContractBalance.key poolId)) :=
      HostBridge.storageSet_preserves_other_slots h3 _ fun hS =>
        marketKey_ne_sacBalanceKey hubAsset poolId (congrArg Storage.Slot.key hS).symm
    rw [hEv.1, hCtx3, sacRead_congr_slot ((congrFun hEv.2 _).trans hSlot3)]
    exact hPool2
  rcases hXfer with ⟨rfl, rfl⟩ | rfl | rfl
  · simp only [PoolTransfer.run, ok.injEq] at h2; subst h2
    exact ⟨le_refl _, poolOpt, hPost poolOpt hPool1, by omega⟩
  · obtain ⟨hNonneg, poolOpt2, hPool2, hLe⟩ := sacTransfer_from_contract_pool_bound h2 hPool1
    exact ⟨hNonneg, poolOpt2, hPost poolOpt2 hPool2, hLe⟩
  · by_cases hz : amt = 0
    · simp only [PoolTransfer.run, hz, ↓reduceIte, ok.injEq] at h2; subst h2
      exact ⟨by omega, poolOpt, hPost poolOpt hPool1, by omega⟩
    · simp only [PoolTransfer.run, hz, ↓reduceIte] at h2
      obtain ⟨hNonneg, poolOpt2, hPool2, hLe⟩ := sacTransfer_from_contract_pool_bound h2 hPool1
      exact ⟨hNonneg, poolOpt2, hPost poolOpt2 hPool2, hLe⟩

/-- Host-level market solvency and cash-backing invariant for a pool contract `poolId`
and market `hubAsset`: combines `PoolInv c`, `ValueCeil c`, `ParamsOk c`,
`ValidRateModel c.params`, `c.params.flashloan_fee ≤ 10000`, `PoolKey::State` persistence
consistency (`storageGet env .persistent marketCodec hubAsset = ok (some (snapOf c))`), and
SAC liquidity backing `c.cash ≤ sacBal(poolId)`. -/
structure PoolHostInv (poolId : Auth.ContractId) (hubAsset : types.pool.HubAssetKey)
    (env : EnvState) (c : market_cache.Cache) : Prop where
  inv : PoolAeneas.Proofs.PoolInv c
  ceil : PoolAeneas.Proofs.ValueCeil c
  par : PoolAeneas.Proofs.ParamsOk c
  rate : PoolAeneas.RatesProofs.ValidRateModel c.params
  bps : c.params.flashloan_fee.val ≤ 10000
  hub_eq : c.hub_asset = hubAsset
  asset_fits : hubAsset.asset < 2^64
  params_match : ∀ c0, market_cache.Cache.load () hubAsset = ok c0 → c0.params = c.params
  host_snap : HostBridge.storageGet env .persistent marketCodec hubAsset =
    ok (some (PoolAeneas.Proofs.snapOf c))
  sac_cash : ∃ poolOpt,
    SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt ∧
    c.cash.val ≤ sacBalanceVal poolOpt

private theorem synced_cache_inherits_poolHostInv {poolId : Auth.ContractId}
    {hubAsset : types.pool.HubAssetKey} {env : EnvState}
    {c cSynced : market_cache.Cache}
    (hInv : PoolHostInv poolId hubAsset env c)
    (hHost : HostMarketSynced env hubAsset cSynced) :
    PoolAeneas.Proofs.PoolInv cSynced ∧
    PoolAeneas.Proofs.ValueCeil cSynced ∧
    PoolAeneas.Proofs.ParamsOk cSynced ∧
    PoolAeneas.RatesProofs.ValidRateModel cSynced.params ∧
    cSynced.params.flashloan_fee.val ≤ 10000 ∧
    cSynced.cash = c.cash ∧
    cSynced.params = c.params := by
  obtain ⟨raw, hRaw, hSnapEq⟩ := HostMarketSynced.thread_snapshot rfl hHost hInv.host_snap
  have hSyncLoad := hHost.synced
  unfold ops.synced_market at hSyncLoad
  obtain ⟨c0, hLoad, _⟩ := PoolAeneas.Proofs.bind_eq_ok hSyncLoad
  obtain ⟨hSup, hBor, hRev, hBI, hSI, hCash, _⟩ :=
    PoolAeneas.Proofs.load_ok () hubAsset raw c0 hRaw hLoad
  have hParEq : c0.params = c.params := hInv.params_match c0 hLoad
  have hSnapFields : raw.supplied = c.supplied ∧ raw.borrowed = c.borrowed ∧
      raw.revenue = c.revenue ∧ raw.borrow_index = c.borrow_index ∧
      raw.supply_index = c.supply_index ∧ raw.cash = c.cash := by
    simp only [snapshotOfRaw, PoolAeneas.Proofs.snapOf,
      types.pool.MarketStateSnapshot.mk.injEq] at hSnapEq
    exact ⟨hSnapEq.2.2.2.2.2.1, hSnapEq.2.2.2.2.2.2.1, hSnapEq.2.2.2.2.2.2.2,
      hSnapEq.2.2.2.1, hSnapEq.2.2.1, hSnapEq.2.2.2.2.1⟩
  have hShares0 : PoolAeneas.Proofs.SharesInv c0 := by
    unfold PoolAeneas.Proofs.SharesInv
    rw [hRev, hSup, hBor, hSnapFields.1, hSnapFields.2.1, hSnapFields.2.2.1]
    exact hInv.inv.shares
  have hInv0 : PoolAeneas.Proofs.PoolInv c0 :=
    hInv.inv.of_eq hShares0
      (by rw [hCash, hSnapFields.2.2.2.2.2]; exact hInv.inv.cash)
      (by rw [hSI, hSnapFields.2.2.2.2.1])
      (by rw [hBI, hSnapFields.2.2.2.1])
  have hCeil0 : PoolAeneas.Proofs.ValueCeil c0 :=
    hInv.ceil.of_le
      (by rw [hSup, hSI, hSnapFields.1, hSnapFields.2.2.2.2.1])
      (by rw [hBor, hBI, hSnapFields.2.1, hSnapFields.2.2.2.1])
  have hRate0 : PoolAeneas.RatesProofs.ValidRateModel c0.params := by
    rw [hParEq]; exact hInv.rate
  have hSyncCopy := hHost.synced
  obtain ⟨_, hSyncOk, hInvS, hCashS, hParS, _, _⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
    (PoolAeneas.Proofs.synced_market_spec () hubAsset c0 hLoad hInv0 hRate0)
  rw [hSyncOk, ok.injEq] at hSyncCopy
  subst cSynced
  have hCeq : PoolAeneas.Proofs.ValueCeil _ :=
    PoolAeneas.Proofs.spec_ok_eq
      (PoolAeneas.Proofs.synced_market_keeps_ceiling () hubAsset c0 hLoad hInv0 hRate0 hCeil0)
      hSyncOk
  refine ⟨hInvS, hCeq, ?_, ?_, ?_, by rw [hCashS, hCash, hSnapFields.2.2.2.2.2], by rw [hParS, hParEq]⟩
  · constructor <;> rw [hParS, hParEq] <;> [exact hInv.par.1; exact hInv.par.2]
  · rw [hParS, hParEq]; exact hInv.rate
  · rw [hParS, hParEq]; exact hInv.bps

/-- All 8 pool-level host operations over `SorobanBridge.PoolHost`. -/
inductive PoolOp where
  | supply (payerId : Auth.ContractId) (entry : types.pool.PoolSupplyEntry)
  | withdraw (recipientId : Auth.ContractId) (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
  | borrow (recipientId : Auth.ContractId) (entry : types.pool.PoolBorrowEntry)
  | repay (payerId : Auth.ContractId) (action : types.pool.PoolAction)
  | net_settle (entry : types.pool.PoolNetSettleEntry)
  | strategy (receiverId : Auth.ContractId) (chargeFee : Bool) (action : types.pool.PoolAction)
  | flash_loan (receiverId : Auth.ContractId)
      (callbackBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
      (req : FlashLoanRequest)
  | claim_revenue (hubAsset : types.pool.HubAssetKey)

def PoolOp.hubAsset : PoolOp → types.pool.HubAssetKey
  | .supply _ e => e.action.hub_asset
  | .withdraw _ _ e => e.action.hub_asset
  | .borrow _ e => e.action.hub_asset
  | .repay _ a => a.hub_asset
  | .net_settle e => e.hub_asset
  | .strategy _ _ a => a.hub_asset
  | .flash_loan _ _ req => req.hubAsset
  | .claim_revenue k => k

def PoolOp.run (poolOwner : StellarAsset.Address) (poolId : Auth.ContractId)
    (env : EnvState) : PoolOp → Result EnvState
  | .supply payerId entry =>
    do let r ← supplyFlow poolOwner (.contract payerId) (.contract poolId) env entry; ok r.2
  | .withdraw recipientId isl entry =>
    do let r ← withdrawFlow poolOwner (.contract poolId) (.contract recipientId) isl env entry; ok r.2
  | .borrow recipientId entry =>
    do let r ← borrowFlow poolOwner (.contract poolId) (.contract recipientId) env entry; ok r.2
  | .repay payerId action =>
    do let r ← repayFlow poolOwner (.contract payerId) (.contract poolId) env action; ok r.2
  | .net_settle entry =>
    do let r ← netSettleFlow poolOwner env entry; ok r.2
  | .strategy receiverId chargeFee action =>
    do let r ← strategyFlow poolOwner (.contract poolId) (.contract receiverId) chargeFee env action; ok r.2
  | .flash_loan receiverId cb req =>
    do let r ← flashLoanHostFlow poolOwner poolId receiverId cb env req; ok r.2
  | .claim_revenue hubAsset =>
    do let r ← revenueFlow poolOwner (.contract poolId) env hubAsset; ok r.2

/-- Host-sync discipline for a single `PoolOp` step: target key matches `hubAsset`,
`HostMarketSynced env hubAsset cSynced` holds, external Controller payers (`supply`,
`repay`) are distinct from `poolId`, and `claim_revenue` pays out to a contract owner
(`Controller`, matching `SacContractBalance` host conservation). No entry-fit or
callback-storage assumptions are required. -/
structure PoolOp.StepSynced (poolOwner : StellarAsset.Address) (poolId : Auth.ContractId)
    (hubAsset : types.pool.HubAssetKey)
    (env : EnvState) (op : PoolOp) (cSynced : market_cache.Cache) : Prop where
  same_key : op.hubAsset = hubAsset
  host_synced : HostMarketSynced env hubAsset cSynced
  payer_ne_pool : match op with
    | .supply payerId _ => payerId ≠ poolId
    | .repay payerId _ => payerId ≠ poolId
    | _ => True
  owner_is_contract : match op with
    | .claim_revenue _ => ∃ ownerId, poolOwner = .contract ownerId
    | _ => True

/-- Execute an arbitrary finite sequence of interleaved `PoolOp` steps. -/
def runPoolTrace (poolOwner : StellarAsset.Address) (poolId : Auth.ContractId)
    (env : EnvState) : List PoolOp → Result EnvState
  | [] => ok env
  | op :: ops => do
    let e1 ← op.run poolOwner poolId env
    runPoolTrace poolOwner poolId e1 ops

/-- Step-by-step `HostMarketSynced` witness along an executed `PoolOp` trace. -/
inductive PoolTraceSynced (poolOwner : StellarAsset.Address) (poolId : Auth.ContractId)
    (hubAsset : types.pool.HubAssetKey) : EnvState → List PoolOp → Prop where
  | nil {env : EnvState} : PoolTraceSynced poolOwner poolId hubAsset env []
  | cons {env e1 : EnvState} {op : PoolOp} {ops : List PoolOp} {cSynced : market_cache.Cache} :
      PoolOp.StepSynced poolOwner poolId hubAsset env op cSynced →
      op.run poolOwner poolId env = ok e1 →
      PoolTraceSynced poolOwner poolId hubAsset e1 ops →
      PoolTraceSynced poolOwner poolId hubAsset env (op :: ops)

private theorem sacTransfer_contract_sender_read_exists {env next : EnvState}
    {fromId : Auth.ContractId} {dest : StellarAsset.Address} {amt : Int}
    (hT : HostBridge.sacTransfer env (.contract fromId) dest amt = ok next) :
    ∃ fromOpt, SacContractBalance.read env.ctx.storage env.state.store fromId = .ok fromOpt := by
  obtain ⟨st, hTr, rfl⟩ := HostBridge.sacTransfer_elim hT
  obtain ⟨hNonneg, _, live, spent, _, _, hAuth, hExt, hSpend, _, _, _⟩ :=
    StellarAsset.transfer_ok_elim hTr
  obtain ⟨spentStore, hSpendSt, _⟩ := SacContractBalance.map_eq_ok hSpend
  obtain ⟨prevOpt, _, hR1, _, _, _, _⟩ := SacContractBalance.spend_bal_effect hNonneg hSpendSt
  have hNonNonce := (LedgerState.authorizeAddressOpt_default_preserves hAuth).2
  have hLiveSlot :
      live.store (env.ctx.storage.slot .persistent (SacContractBalance.key fromId)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key fromId)) := by
    rw [(StellarAsset.extend_preserves_fields hExt).1]
    exact hNonNonce _ fun key hEq => by
      have hDur := congrArg Storage.Slot.durability hEq
      simp [Storage.Context.slot, LedgerState.nonceSlot_durability] at hDur
  refine ⟨prevOpt, ?_⟩
  rw [SacContractBalance.read_congr_slot hLiveSlot |>.symm]
  exact hR1

private theorem flash_finalize_preserves_params_hub
    {c c' : market_cache.Cache} {fee : Std.I128}
    (hInv : PoolAeneas.Proofs.PoolInv c) (hFee : 0 ≤ fee.val)
    (hDec : c.params.asset_decimals.val ≤ 18)
    (hFin : ops.flash.finalize () c fee = ok c') :
    c'.params = c.params ∧ c'.hub_asset = c.hub_asset := by
  unfold ops.flash.finalize at hFin
  obtain ⟨cB, hB, hFin⟩ := ResultLemmas.bind_eq_ok hFin
  obtain ⟨hFeeRay, hCashFit⟩ := flash_book_fee_fit_of_ok c fee hInv hFee hDec cB hB
  obtain ⟨_, _, hFin⟩ := ResultLemmas.bind_eq_ok hFin
  rw [PoolAeneas.Proofs.commit_eq, bind_ok] at hFin
  simp only [events.emit_market_state, bind_ok, ok.injEq] at hFin
  subst c'
  obtain ⟨_, _, _, _, _, _, hCeq⟩ := PoolAeneas.Proofs.spec_ok_eq
    (PoolAeneas.Proofs.book_fee_spec c fee hInv.shares hInv.si_pos hFee (by omega) hFeeRay hCashFit) hB
  exact ⟨by rw [hCeq], by rw [hCeq]⟩

/-- **Single-step preservation of `PoolHostInv` across all 8 `PoolOp` variants.** -/
theorem poolOp_preserves_poolHostInv
    (poolOwner : StellarAsset.Address) (poolId : Auth.ContractId)
    (hubAsset : types.pool.HubAssetKey) (env next : EnvState)
    (op : PoolOp) (c cSynced : market_cache.Cache)
    (hInv : PoolHostInv poolId hubAsset env c)
    (hStep : PoolOp.StepSynced poolOwner poolId hubAsset env op cSynced)
    (hRun : op.run poolOwner poolId env = ok next) :
    ∃ c' : market_cache.Cache, PoolHostInv poolId hubAsset next c' := by
  obtain ⟨hInvS, hCeilS, hParS, hRateS, hBpsS, hCashEqS, hParEqS⟩ :=
    synced_cache_inherits_poolHostInv hInv hStep.host_synced
  obtain ⟨poolOpt0, hPool0, hCashLe0⟩ := hInv.sac_cash
  have hCashLeS : cSynced.cash.val ≤ sacBalanceVal poolOpt0 := by rw [hCashEqS]; exact hCashLe0
  have hKeyEq := hStep.same_key
  have hHostSync := hStep.host_synced
  have hOwnerC := hStep.owner_is_contract
  cases op with
  | supply payerId entry =>
    have hPayerNe : payerId ≠ poolId := hStep.payer_ne_pool
    simp only [PoolOp.hubAsset] at hKeyEq
    simp only [PoolOp.run] at hRun
    obtain ⟨⟨m, next'⟩, hFlow, hEqNext⟩ := ResultLemmas.bind_eq_ok hRun
    simp only [ok.injEq] at hEqNext; subst hEqNext
    have hFlowCopy := hFlow
    obtain ⟨e1, hIn, hPoolSup⟩ := ResultLemmas.bind_eq_ok hFlow
    obtain ⟨e2, ⟨mut', snap⟩, _, _, _, e3, e4, h1, hSup, hExt, h2, h3, h4⟩ :=
      poolMutatorFlow_ok_elim hPoolSup
    cases hExt
    have hHost1 := hHostSync.after_sacTransfer hIn
    rw [← hKeyEq] at hHost1
    obtain ⟨hA, hfit⟩ := PoolAeneas.Proofs.supply_fit_of_ok () entry cSynced hHost1.synced
      hInvS hParS.1 (m, snap) hSup
    obtain ⟨_, _, _, c', _, _, _, _, _, _, _, _, hSnap, hInv', _, hCash', hCeq, hCeil⟩ :=
      PoolAeneas.Proofs.supply_apply_spec () entry cSynced hHost1.synced hInvS hParS.1 hA hfit
        (m, snap) hSup
    have hCeilC' : PoolAeneas.Proofs.ValueCeil c' :=
      PoolAeneas.Proofs.ValueCeil.of_entry_guard () c' hInv' hCeil
    have hParC' : PoolAeneas.Proofs.ParamsOk c' := by
      unfold PoolAeneas.Proofs.ParamsOk
      rw [show c'.params = cSynced.params by rw [hCeq]]; exact hParS
    have hRateC' : PoolAeneas.RatesProofs.ValidRateModel c'.params := by
      rw [show c'.params = cSynced.params by rw [hCeq]]; exact hRateS
    have hBpsC' : c'.params.flashloan_fee.val ≤ 10000 := by
      rw [show c'.params = cSynced.params by rw [hCeq]]; exact hBpsS
    have hHubC' : c'.hub_asset = hubAsset := by
      rw [show c'.hub_asset = cSynced.hub_asset by rw [hCeq], hHostSync.hub_asset_eq]
    have hFits : snap.hub_asset.asset < 2^64 := by
      dsimp only at hSnap
      rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, hHubC']; exact hInv.asset_fits
    obtain ⟨hGet, _, _⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
    dsimp only at hSnap
    rw [hKeyEq, hSnap] at hGet
    obtain ⟨payerOpt0, hPayer0⟩ := sacTransfer_contract_sender_read_exists hIn
    obtain ⟨_, _, poolOpt', _, hPool', hDelta, _, _⟩ :=
      supplyFlow_conserves_sac_balances poolOwner payerId poolId env next' entry m
        payerOpt0 poolOpt0 hFlowCopy hPayer0 hPool0
    have hPool'Val := (hDelta hPayerNe).2
    refine ⟨c', ⟨hInv', hCeilC', hParC', hRateC', hBpsC', hHubC', hInv.asset_fits,
      fun c0 hL => by rw [show c'.params = cSynced.params by rw [hCeq], hParEqS]; exact hInv.params_match c0 hL,
      hGet, ⟨poolOpt', hPool', by omega⟩⟩⟩
  | withdraw recipientId isl entry =>
    simp only [PoolOp.hubAsset] at hKeyEq
    simp only [PoolOp.run] at hRun
    obtain ⟨⟨out, next'⟩, hFlow, hEqNext⟩ := ResultLemmas.bind_eq_ok hRun
    simp only [ok.injEq] at hEqNext; subst hEqNext
    obtain ⟨e1, out', _, _, _, e2, e3, h1, hWd, hExt, h2, h3, h4⟩ :=
      poolMutatorFlow_ok_elim hFlow
    rw [← hKeyEq] at hHostSync
    cases hExt
    have hfit := PoolAeneas.Proofs.withdraw_fit_of_ok () isl entry cSynced hHostSync.synced out hWd
    have hWdSpec := PoolAeneas.Proofs.withdraw_accounting_spec () isl entry cSynced hHostSync.synced
      hInvS hParS.1 hfit out hWd
    have hSnap : out.snapshot = PoolAeneas.Proofs.snapOf out.cache :=
      hWdSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1
    have hInv' : PoolAeneas.Proofs.PoolInv out.cache :=
      hWdSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1
    have hCash' : out.cache.cash.val = cSynced.cash.val - out.net_transfer.val :=
      hWdSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1
    have hCeq : out.cache = { cSynced with
        supplied := out.cache.supplied, revenue := out.cache.revenue, cash := out.cache.cash } :=
      hWdSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2
    have hCeil' := PoolAeneas.Proofs.withdraw_keeps_ceiling () isl entry cSynced hHostSync.synced
      hInvS hParS.1 hfit hCeilS out hWd
    have hParC' : PoolAeneas.Proofs.ParamsOk out.cache := by
      unfold PoolAeneas.Proofs.ParamsOk
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hParS
    have hRateC' : PoolAeneas.RatesProofs.ValidRateModel out.cache.params := by
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hRateS
    have hBpsC' : out.cache.params.flashloan_fee.val ≤ 10000 := by
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hBpsS
    have hHubC' : out.cache.hub_asset = hubAsset := by
      rw [show out.cache.hub_asset = cSynced.hub_asset by rw [hCeq]]
      rw [hKeyEq] at hHostSync; exact hHostSync.hub_asset_eq
    have hFits : out.snapshot.hub_asset.asset < 2^64 := by
      rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, hHubC']; exact hInv.asset_fits
    obtain ⟨hGet, _, _⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
    rw [hKeyEq, hSnap] at hGet
    obtain ⟨_, poolOpt', hPool', hBalGe⟩ :=
      poolMutatorFlow_sac_cash_le (destId := recipientId) h1 h2 h3 h4 (.inr (.inl rfl)) hPool0
    refine ⟨out.cache, ⟨hInv', hCeil', hParC', hRateC', hBpsC', hHubC', hInv.asset_fits,
      fun c0 hL => by rw [show out.cache.params = cSynced.params by rw [hCeq], hParEqS]; exact hInv.params_match c0 hL,
      hGet, ⟨poolOpt', hPool', by omega⟩⟩⟩
  | borrow recipientId entry =>
    simp only [PoolOp.hubAsset] at hKeyEq
    simp only [PoolOp.run] at hRun
    obtain ⟨⟨out, next'⟩, hFlow, hEqNext⟩ := ResultLemmas.bind_eq_ok hRun
    simp only [ok.injEq] at hEqNext; subst hEqNext
    obtain ⟨e1, out', _, _, _, e2, e3, h1, hBor, hExt, h2, h3, h4⟩ :=
      poolMutatorFlow_ok_elim hFlow
    rw [← hKeyEq] at hHostSync
    cases hExt
    have hA := PoolAeneas.Proofs.borrow_fit_of_ok () entry cSynced hHostSync.synced hParS.1 out hBor
    obtain ⟨_, _, _, _, _, _, _, _, hAmtEq, _, _, hSnap, hInv', _, hCash', hCeq, _, _⟩ :=
      PoolAeneas.Proofs.borrow_accounting_spec () entry cSynced hHostSync.synced
        hInvS hParS.1 hA out hBor
    have hCeil' := PoolAeneas.Proofs.borrow_keeps_ceiling () entry cSynced hHostSync.synced
      hInvS hParS.1 hA out hBor
    have hParC' : PoolAeneas.Proofs.ParamsOk out.cache := by
      unfold PoolAeneas.Proofs.ParamsOk
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hParS
    have hRateC' : PoolAeneas.RatesProofs.ValidRateModel out.cache.params := by
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hRateS
    have hBpsC' : out.cache.params.flashloan_fee.val ≤ 10000 := by
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hBpsS
    have hHubC' : out.cache.hub_asset = hubAsset := by
      rw [show out.cache.hub_asset = cSynced.hub_asset by rw [hCeq]]
      rw [hKeyEq] at hHostSync; exact hHostSync.hub_asset_eq
    have hFits : out.snapshot.hub_asset.asset < 2^64 := by
      rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, hHubC']; exact hInv.asset_fits
    obtain ⟨hGet, _, _⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
    rw [hKeyEq, hSnap] at hGet
    obtain ⟨_, poolOpt', hPool', hBalGe⟩ :=
      poolMutatorFlow_sac_cash_le (destId := recipientId) h1 h2 h3 h4 (.inr (.inl rfl)) hPool0
    refine ⟨out.cache, ⟨hInv', hCeil', hParC', hRateC', hBpsC', hHubC', hInv.asset_fits,
      fun c0 hL => by rw [show out.cache.params = cSynced.params by rw [hCeq], hParEqS]; exact hInv.params_match c0 hL,
      hGet, ⟨poolOpt', hPool', by rw [hCash', ← hAmtEq]; omega⟩⟩⟩
  | repay payerId action =>
    have hPayerNe : payerId ≠ poolId := hStep.payer_ne_pool
    simp only [PoolOp.hubAsset] at hKeyEq
    simp only [PoolOp.run] at hRun
    obtain ⟨⟨out, next'⟩, hFlow, hEqNext⟩ := ResultLemmas.bind_eq_ok hRun
    simp only [ok.injEq] at hEqNext; subst hEqNext
    have hFlowCopy := hFlow
    obtain ⟨e1, hIn, hPoolRep⟩ := ResultLemmas.bind_eq_ok hFlow
    obtain ⟨e2, out', _, _, _, e3, e4, h1, hRep, hExt, h2, h3, h4⟩ :=
      poolMutatorFlow_ok_elim hPoolRep
    cases hExt
    have hHost1 := hHostSync.after_sacTransfer hIn
    rw [← hKeyEq] at hHost1
    have hfit := PoolAeneas.Proofs.repay_fit_of_ok () action cSynced hHost1.synced out hRep
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, hSnap, hInv', _, hCash', hCeq⟩ :=
      PoolAeneas.Proofs.repay_accounting_spec () action cSynced hHost1.synced
        hInvS hParS.1 hfit out hRep
    have hCeil' := PoolAeneas.Proofs.repay_keeps_ceiling () action cSynced hHost1.synced
      hInvS hParS.1 hfit hCeilS out hRep
    have hParC' : PoolAeneas.Proofs.ParamsOk out.cache := by
      unfold PoolAeneas.Proofs.ParamsOk
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hParS
    have hRateC' : PoolAeneas.RatesProofs.ValidRateModel out.cache.params := by
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hRateS
    have hBpsC' : out.cache.params.flashloan_fee.val ≤ 10000 := by
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hBpsS
    have hHubC' : out.cache.hub_asset = hubAsset := by
      rw [show out.cache.hub_asset = cSynced.hub_asset by rw [hCeq], hHostSync.hub_asset_eq]
    have hFits : out.snapshot.hub_asset.asset < 2^64 := by
      rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, hHubC']; exact hInv.asset_fits
    obtain ⟨hGet, _, _⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
    rw [hKeyEq, hSnap] at hGet
    obtain ⟨payerOpt0, hPayer0⟩ := sacTransfer_contract_sender_read_exists hIn
    obtain ⟨_, _, poolOpt', _, hPool', hDelta, _, _⟩ :=
      repayFlow_conserves_sac_balances poolOwner payerId poolId env next' action out
        payerOpt0 poolOpt0 hFlowCopy hPayer0 hPool0
    have hPool'Val := (hDelta hPayerNe).2
    refine ⟨out.cache, ⟨hInv', hCeil', hParC', hRateC', hBpsC', hHubC', hInv.asset_fits,
      fun c0 hL => by rw [show out.cache.params = cSynced.params by rw [hCeq], hParEqS]; exact hInv.params_match c0 hL,
      hGet, ⟨poolOpt', hPool', by omega⟩⟩⟩
  | net_settle entry =>
    simp only [PoolOp.hubAsset] at hKeyEq
    simp only [PoolOp.run] at hRun
    obtain ⟨⟨res, next'⟩, hFlow, hEqNext⟩ := ResultLemmas.bind_eq_ok hRun
    simp only [ok.injEq] at hEqNext; subst hEqNext
    obtain ⟨e1, ⟨res', snap⟩, _, _, _, e2, e3, h1, hNS, hExt, h2, h3, h4⟩ :=
      poolMutatorFlow_ok_elim hFlow
    cases hExt
    rw [← hKeyEq] at hHostSync
    obtain ⟨hfitS, hfitD⟩ :=
      PoolAeneas.Proofs.net_settle_fit_of_ok () entry cSynced hHostSync.synced (res, snap) hNS
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, c', hSnap, hInv', _, _, _, hc'eq⟩ :=
      PoolAeneas.Proofs.net_settle_apply_spec () entry cSynced hHostSync.synced
        hInvS hParS.1 hfitS hfitD (res, snap) hNS
    have hCeil' : PoolAeneas.Proofs.ValueCeil c' := by
      have hsi := hInvS.si_lo; have hbi := hInvS.bi_lo
      refine hCeilS.of_le
        (by rw [show c'.supply_index = cSynced.supply_index by rw [hc'eq]]
            exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega))
        (by rw [show c'.borrow_index = cSynced.borrow_index by rw [hc'eq]]
            exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega))
    have hParC' : PoolAeneas.Proofs.ParamsOk c' := by
      unfold PoolAeneas.Proofs.ParamsOk
      rw [show c'.params = cSynced.params by rw [hc'eq]]; exact hParS
    have hRateC' : PoolAeneas.RatesProofs.ValidRateModel c'.params := by
      rw [show c'.params = cSynced.params by rw [hc'eq]]; exact hRateS
    have hBpsC' : c'.params.flashloan_fee.val ≤ 10000 := by
      rw [show c'.params = cSynced.params by rw [hc'eq]]; exact hBpsS
    have hHubC' : c'.hub_asset = hubAsset := by
      rw [show c'.hub_asset = cSynced.hub_asset by rw [hc'eq]]
      rw [hKeyEq] at hHostSync; exact hHostSync.hub_asset_eq
    have hFits : snap.hub_asset.asset < 2^64 := by
      dsimp only at hSnap
      rw [hSnap]; simp only [PoolAeneas.Proofs.snapOf, hHubC']; exact hInv.asset_fits
    obtain ⟨hGet, _, _⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
    dsimp only at hSnap
    rw [hKeyEq, hSnap] at hGet
    obtain ⟨_, poolOpt', hPool', hBalGe⟩ :=
      poolMutatorFlow_sac_cash_le (destId := poolId) h1 h2 h3 h4 (.inl ⟨rfl, rfl⟩) hPool0
    refine ⟨c', ⟨hInv', hCeil', hParC', hRateC', hBpsC', hHubC', hInv.asset_fits,
      fun c0 hL => by rw [show c'.params = cSynced.params by rw [hc'eq], hParEqS]; exact hInv.params_match c0 hL,
      hGet, ⟨poolOpt', hPool', by rw [show c'.cash = cSynced.cash by rw [hc'eq]]; omega⟩⟩⟩
  | strategy receiverId chargeFee action =>
    simp only [PoolOp.hubAsset] at hKeyEq
    simp only [PoolOp.run] at hRun
    obtain ⟨⟨out, next'⟩, hFlow, hEqNext⟩ := ResultLemmas.bind_eq_ok hRun
    simp only [ok.injEq] at hEqNext; subst hEqNext
    obtain ⟨e1, ⟨out', snap⟩, _, _, _, e2, e3, h1, hAcc, hExt, h2, h3, h4⟩ :=
      poolMutatorFlow_ok_elim hFlow
    cases hExt
    obtain ⟨out'', hStrat, hSnap⟩ := ResultLemmas.bind_eq_ok hAcc
    rw [snapshot_eq, bind_ok, ok.injEq, Prod.mk.injEq] at hSnap
    obtain ⟨hOutEq, hSnapEq⟩ := hSnap
    rw [hOutEq] at hStrat hSnapEq
    rw [← hSnapEq] at h3
    rw [← hKeyEq] at hHostSync
    have hA := PoolAeneas.Proofs.strategy_fit_of_ok () action chargeFee cSynced hHostSync.synced
      hParS.1 out hStrat
    obtain ⟨_, _, _, _, _, _, minted, _, _, _, _, hRecvAmt, _, _, hInv', _, _, hCash', hCeq, _⟩ :=
      PoolAeneas.Proofs.strategy_accounting_spec () action chargeFee cSynced hHostSync.synced
        hInvS hParS hA out hStrat
    have hCeil' := PoolAeneas.Proofs.strategy_keeps_ceiling () action chargeFee cSynced hHostSync.synced
      hInvS hParS hA out hStrat
    have hParC' : PoolAeneas.Proofs.ParamsOk out.cache := by
      unfold PoolAeneas.Proofs.ParamsOk
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hParS
    have hRateC' : PoolAeneas.RatesProofs.ValidRateModel out.cache.params := by
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hRateS
    have hBpsC' : out.cache.params.flashloan_fee.val ≤ 10000 := by
      rw [show out.cache.params = cSynced.params by rw [hCeq]]; exact hBpsS
    have hHubC' : out.cache.hub_asset = hubAsset := by
      rw [show out.cache.hub_asset = cSynced.hub_asset by rw [hCeq]]
      rw [hKeyEq] at hHostSync; exact hHostSync.hub_asset_eq
    have hFits : (PoolAeneas.Proofs.snapOf out.cache).hub_asset.asset < 2^64 := by
      simp only [PoolAeneas.Proofs.snapOf, hHubC']; exact hInv.asset_fits
    obtain ⟨hGet, _, _⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
    rw [hKeyEq] at hGet
    obtain ⟨_, poolOpt', hPool', hBalGe⟩ :=
      poolMutatorFlow_sac_cash_le (destId := receiverId) h1 h2 h3 h4 (.inr (.inl rfl)) hPool0
    refine ⟨out.cache, ⟨hInv', hCeil', hParC', hRateC', hBpsC', hHubC', hInv.asset_fits,
      fun c0 hL => by rw [show out.cache.params = cSynced.params by rw [hCeq], hParEqS]; exact hInv.params_match c0 hL,
      hGet, ⟨poolOpt', hPool', by rw [hCash', ← hRecvAmt]; omega⟩⟩⟩
  | flash_loan receiverId cb req =>
    simp only [PoolOp.hubAsset] at hKeyEq
    simp only [PoolOp.run] at hRun
    obtain ⟨⟨out, next'⟩, hFlow, hEqNext⟩ := ResultLemmas.bind_eq_ok hRun
    simp only [ok.injEq] at hEqNext; subst hEqNext
    have hHostReq : HostMarketSynced env req.hubAsset cSynced := by
      rw [hKeyEq]; exact hHostSync
    obtain ⟨_, _, _, _, hFee0, _, _, _, _, _, _, hInv', _, hCeil', hCash', _, hSnapEq,
      ⟨poolOpt', hPool', hPool'Val⟩, hGet, _⟩ :=
      flashLoanHostFlow_pool_conservation_arbitrary_cb poolOwner poolId receiverId cb
        env next' req cSynced out hHostReq poolOpt0 hPool0 hBpsS hInvS hParS.1 hFlow
    have hFin : ops.flash.finalize () cSynced out.terms.fee = ok out.cache := by
      unfold flashLoanHostFlow at hFlow
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hFlow
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨cL, hSL, hF⟩ := ResultLemmas.bind_eq_ok hF
      rw [hHostReq.synced, ok.injEq] at hSL; subst cL
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨terms', _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨postCache, hFin', hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hF⟩ := ResultLemmas.bind_eq_ok hF
      obtain ⟨_, _, hRet⟩ := ResultLemmas.bind_eq_ok hF
      simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, _⟩ := hRet
      exact hFin'
    obtain ⟨hParOut, hHubOut⟩ :=
      flash_finalize_preserves_params_hub hInvS hFee0 hParS.1 hFin
    rw [hKeyEq, hSnapEq] at hGet
    have hParOutOk : PoolAeneas.Proofs.ParamsOk out.cache := by
      unfold PoolAeneas.Proofs.ParamsOk; rw [hParOut]; exact hParS
    refine ⟨out.cache, ⟨hInv', hCeil', hParOutOk,
      by rw [hParOut]; exact hRateS, by rw [hParOut]; exact hBpsS,
      by rw [hHubOut, hHostSync.hub_asset_eq], hInv.asset_fits,
      fun c0 hL => by rw [hParOut, hParEqS]; exact hInv.params_match c0 hL,
      hGet, ⟨poolOpt', hPool', by omega⟩⟩⟩
  | claim_revenue k =>
    simp only [PoolOp.hubAsset] at hKeyEq
    subst k
    obtain ⟨ownerId, rfl⟩ := hOwnerC
    simp only [PoolOp.run] at hRun
    obtain ⟨⟨out, next'⟩, hFlow, hEqNext⟩ := ResultLemmas.bind_eq_ok hRun
    simp only [ok.injEq] at hEqNext; subst hEqNext
    obtain ⟨e1, ⟨out', snap⟩, _, _, _, e2, e3, h1, hAcc, hExt, h2, h3, h4⟩ :=
      poolMutatorFlow_ok_elim hFlow
    cases hExt
    obtain ⟨out'', hRev, hSnap⟩ := ResultLemmas.bind_eq_ok hAcc
    rw [snapshot_eq, bind_ok, ok.injEq, Prod.mk.injEq] at hSnap
    obtain ⟨hOutEq, hSnapEq⟩ := hSnap
    rw [hOutEq] at hRev hSnapEq
    rw [← hSnapEq] at h3
    have hfit := hCeilS.revenue_fits hInvS.shares (by have := hInvS.si_lo; omega)
    have hDec18 : cSynced.params.asset_decimals.val ≤ 18 := hParS.1
    obtain ⟨T, c1, _, hcr, hact0, hactle, _, hCash', hCeq, hInv', _⟩ :=
      PoolAeneas.Proofs.revenue_accounting_spec () hubAsset cSynced hHostSync.synced
        hInvS (by omega) hfit out hRev
    have hc1Fields : c1.cash = cSynced.cash ∧ c1.hub_asset = cSynced.hub_asset ∧
        c1.params = cSynced.params := by
      obtain ⟨_, _, _, _, _, hz, hp⟩ := hcr
      rcases lt_or_eq_of_le hact0 with hpos | he
      · obtain ⟨_, _, _, _, _, hce, _⟩ := hp hpos; exact ⟨by rw [hce], by rw [hce], by rw [hce]⟩
      · rw [hz he.symm]; exact ⟨rfl, rfl, rfl⟩
    have hCeil' := PoolAeneas.Proofs.revenue_keeps_ceiling () hubAsset cSynced hHostSync.synced
      hInvS (by omega) hCeilS out hRev
    have hParC' : PoolAeneas.Proofs.ParamsOk out.cache := by
      unfold PoolAeneas.Proofs.ParamsOk
      rw [show out.cache.params = c1.params by rw [hCeq], hc1Fields.2.2]; exact hParS
    have hRateC' : PoolAeneas.RatesProofs.ValidRateModel out.cache.params := by
      rw [show out.cache.params = c1.params by rw [hCeq], hc1Fields.2.2]; exact hRateS
    have hBpsC' : out.cache.params.flashloan_fee.val ≤ 10000 := by
      rw [show out.cache.params = c1.params by rw [hCeq], hc1Fields.2.2]; exact hBpsS
    have hHubC' : out.cache.hub_asset = hubAsset := by
      rw [show out.cache.hub_asset = c1.hub_asset by rw [hCeq], hc1Fields.2.1, hHostSync.hub_asset_eq]
    have hFits : (PoolAeneas.Proofs.snapOf out.cache).hub_asset.asset < 2^64 := by
      simp only [PoolAeneas.Proofs.snapOf, hHubC']; exact hInv.asset_fits
    obtain ⟨hGet, _, _⟩ := poolMutatorFlow_isolation h1 h2 h3 h4 hFits
    obtain ⟨_, poolOpt', hPool', hBalGe⟩ :=
      poolMutatorFlow_sac_cash_le (destId := ownerId) h1 h2 h3 h4 (.inr (.inr rfl)) hPool0
    refine ⟨out.cache, ⟨hInv', hCeil', hParC', hRateC', hBpsC', hHubC', hInv.asset_fits,
      fun c0 hL => by rw [show out.cache.params = c1.params by rw [hCeq], hc1Fields.2.2, hParEqS]; exact hInv.params_match c0 hL,
      hGet, ⟨poolOpt', hPool', by rw [hCash', hc1Fields.1]; omega⟩⟩⟩

/-- **Arbitrary-length multi-step pool solvency & no-drain induction:**
For any finite sequence `ops : List PoolOp` interleaving `supply`, `withdraw`, `borrow`,
`repay`, `net_settle`, `strategy`, `flash_loan`, and `claim_revenue`, if `PoolHostInv`
holds initially (`PoolInv`, `ValueCeil`, `c.cash ≤ sacBal(pool)`), then `PoolHostInv`
(hence `PoolInv`, `ValueCeil`, and `c'.cash ≤ sacBal'(pool)`) is preserved at the end
of the trace. -/
theorem runPoolTrace_preserves_solvency_and_no_drain
    (poolOwner : StellarAsset.Address) (poolId : Auth.ContractId)
    (hubAsset : types.pool.HubAssetKey) :
    ∀ (ops : List PoolOp) (env next : EnvState) (c : market_cache.Cache),
      PoolHostInv poolId hubAsset env c →
      PoolTraceSynced poolOwner poolId hubAsset env ops →
      runPoolTrace poolOwner poolId env ops = ok next →
      ∃ c' : market_cache.Cache,
        PoolHostInv poolId hubAsset next c' ∧
        PoolAeneas.Proofs.PoolInv c' ∧
        PoolAeneas.Proofs.ValueCeil c' ∧
        ∃ poolOpt',
          SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
          c'.cash.val ≤ sacBalanceVal poolOpt' := by
  intro ops
  induction ops with
  | nil =>
    intro env next c hInv _ hRun
    simp only [runPoolTrace, ok.injEq] at hRun
    subst next
    exact ⟨c, hInv, hInv.inv, hInv.ceil, hInv.sac_cash⟩
  | cons op rest ih =>
    intro env next c hInv hTrace hRun
    cases hTrace with
    | cons hStep hOpRun hRest =>
      simp only [runPoolTrace] at hRun
      rw [hOpRun, bind_ok] at hRun
      obtain ⟨c1, hInv1⟩ := poolOp_preserves_poolHostInv poolOwner poolId hubAsset env _ op c _
        hInv hStep hOpRun
      exact ih _ next c1 hInv1 hRest hRun

/-- **Universal unauthorized-caller rollback over `PoolOp`:**
No unprivileged external caller (`poolOwner ≠ env.state.auth.source` with
`signedAuthorization = none` and active call frames) can execute ANY `PoolOp`:
the call fails with `.fail .panic` and `HostBridge.runAtomic` restores `env` cleanly. -/
private theorem poolOp_unauthorized_fail
    (wrongOwner : SourceAccountAuth.Account) (poolId : Auth.ContractId)
    (env : EnvState) (op : PoolOp)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : wrongOwner ≠ env.state.auth.source) :
    op.run (.account wrongOwner) poolId env = .fail .panic := by
  cases op with
  | supply payerId entry =>
    simp only [PoolOp.run, supplyFlow, controllerSupplyPoolFlow, poolSupplyFlow]
    rw [withInboundSacTransfer_unauth_fail noSigned nonempty wrong
      (fun _ h1 h2 h3 => poolMutator_unauth_fail h1 h2 h3), bind_fail]
  | withdraw recipientId isl entry =>
    simp [PoolOp.run, withdrawFlow, poolMutator_unauth_fail noSigned nonempty wrong, bind_fail]
  | borrow recipientId entry =>
    simp [PoolOp.run, borrowFlow, poolMutator_unauth_fail noSigned nonempty wrong, bind_fail]
  | repay payerId action =>
    simp only [PoolOp.run, repayFlow, controllerRepayPoolFlow, poolRepayFlow]
    rw [withInboundSacTransfer_unauth_fail noSigned nonempty wrong
      (fun _ h1 h2 h3 => poolMutator_unauth_fail h1 h2 h3), bind_fail]
  | net_settle entry =>
    simp [PoolOp.run, netSettleFlow, poolMutator_unauth_fail noSigned nonempty wrong, bind_fail]
  | strategy receiverId chargeFee action =>
    simp [PoolOp.run, strategyFlow, poolMutator_unauth_fail noSigned nonempty wrong, bind_fail]
  | flash_loan receiverId cb req =>
    simp [PoolOp.run, flashLoanHostFlow,
      HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong, bind_fail]
  | claim_revenue hubAsset =>
    simp [PoolOp.run, revenueFlow, poolMutator_unauth_fail noSigned nonempty wrong, bind_fail]

theorem poolOp_unauthorized_rollback
    (wrongOwner : SourceAccountAuth.Account) (poolId : Auth.ContractId)
    (env : EnvState) (op : PoolOp)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : wrongOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic (fun e _ => do let e' ← op.run (.account wrongOwner) poolId e; ok ((), e')) env () =
      (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back
    (by rw [poolOp_unauthorized_fail wrongOwner poolId env op noSigned nonempty wrong, bind_fail])

theorem runPoolTrace_unauthorized_rollback
    (wrongOwner : SourceAccountAuth.Account) (poolId : Auth.ContractId)
    (env : EnvState) (op : PoolOp) (rest : List PoolOp)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : wrongOwner ≠ env.state.auth.source) :
    HostBridge.runAtomic
      (fun e _ => do let e' ← runPoolTrace (.account wrongOwner) poolId e (op :: rest); ok ((), e')) env () =
      (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back
    (by simp [runPoolTrace, poolOp_unauthorized_fail wrongOwner poolId env op noSigned nonempty wrong, bind_fail])

private theorem poolMutatorFlow_step_eq {α β : Type}
    {poolOwner : StellarAsset.Address} {hubAsset : types.pool.HubAssetKey} {topic : String}
    {account : Result α} {extract : α → β × types.pool.MarketStateSnapshot × PoolTransfer × Std.I128}
    {env e1 e2 e3 e4 : EnvState} {a : α} {out : β} {snap : types.pool.MarketStateSnapshot}
    {xfer : PoolTransfer} {evAmt : Std.I128}
    (h1 : HostBridge.requireAuth env poolOwner = ok e1)
    (hAcc : account = ok a) (hExt : extract a = (out, snap, xfer, evAmt))
    (h2 : xfer.run e1 = ok e2)
    (h3 : HostBridge.storageSet e2 .persistent marketCodec hubAsset snap = ok e3)
    (h4 : HostBridge.emitEvent e3 [.symbol topic.toUTF8] (.int128 .signed evAmt.bv) = ok e4) :
    poolMutatorFlow poolOwner hubAsset topic account extract env = ok (out, e4) := by
  unfold poolMutatorFlow
  rw [h1, bind_ok, hAcc, bind_ok, hExt]
  change (do
    let e2 ← xfer.run e1
    let e3 ← HostBridge.storageSet e2 .persistent marketCodec hubAsset snap
    let e4 ← HostBridge.emitEvent e3 [.symbol topic.toUTF8] (.int128 .signed evAmt.bv)
    ok (out, e4)) = ok (out, e4)
  rw [h2, bind_ok, h3, bind_ok, h4, bind_ok]

/-- **Concrete multi-step non-vacuity witness for `runPoolTrace`:**
Executes a concrete 2-operation `List PoolOp` trace (`[PoolOp.net_settle ..., PoolOp.claim_revenue ...]`)
on a concrete Soroban `EnvState` with `PoolHostInv` (`sacBal(pool) = 50000 ≥ 1000 = c.cash`),
verifying that `PoolTraceSynced` is non-vacuously inhabited and `runPoolTrace` preserves
`PoolInv`, `ValueCeil`, and `c'.cash ≤ sacBal'(pool)`. -/
theorem runPoolTrace_concrete_nonvacuous :
    let sacId : Auth.ContractId := 99#256
    let poolId : Auth.ContractId := 1#256
    let ctrlId : Auth.ContractId := 8#256
    let ownerAcct : SourceAccountAuth.Account := 7#256
    let hubKey : types.pool.HubAssetKey := { hub_id := 1#u32, asset := 7 }
    let storageCtx : LedgerState.StorageContext :=
      { currentContract := sacId,
        footprint := fun _ => some .readWrite,
        temporaryMinLiveUntil := 100,
        persistentMinLiveUntil := 100 }
    let ctx : LedgerState.Context :=
      { storage := storageCtx,
        time := { sequence := 10, maxLiveUntil := 6311999 },
        source := ownerAcct }
    let params : types.pool.MarketParams :=
      { max_borrow_rate := 1000000000000000000000000000#i128,
        base_borrow_rate := 20000000000000000000000000#i128,
        slope1 := 40000000000000000000000000#i128,
        slope2 := 80000000000000000000000000#i128,
        slope3 := 160000000000000000000000000#i128,
        mid_utilization := 400000000000000000000000000#i128,
        optimal_utilization := 800000000000000000000000000#i128,
        max_utilization := 950000000000000000000000000#i128,
        reserve_factor := 1000#i128,
        is_flashloanable := true,
        flashloan_fee := 50#u32,
        asset_id := 0,
        asset_decimals := 7#u32 }
    let cache : market_cache.Cache :=
      { env := (),
        hub_asset := hubKey,
        params := params,
        last_timestamp := 10#u64,
        current_timestamp := 10#u64,
        supplied := 1000000000000000000000000000#i128,
        borrowed := 0#i128,
        revenue := 0#i128,
        borrow_index := 1000000000000000000000000000#i128,
        supply_index := 1000000000000000000000000000#i128,
        cash := 1000#i128 }
    let raw0 : types.pool.PoolStateRaw :=
      { last_timestamp := 10#u64,
        supply_index := 1000000000000000000000000000#i128,
        borrow_index := 1000000000000000000000000000#i128,
        cash := 1000#i128,
        supplied := 1000000000000000000000000000#i128,
        borrowed := 0#i128,
        revenue := 0#i128 }
    let poolInit : SacContractBalance.BalanceValue :=
      { amount := 50000, authorized := true, clawback := false }
    let initStore : LedgerState.Store := fun slot =>
      if slot = storageCtx.slot .persistent (SacContractBalance.key poolId) then
        some ⟨SacContractBalance.encode poolInit, some 1000000⟩
      else if slot = storageCtx.slot .persistent (marketCodec.encodeKey hubKey) then
        some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩
      else none
    let curInv : Auth.Invocation RuntimeVal := ⟨sacId, "trace", []⟩
    let ctrlInv : Auth.Invocation RuntimeVal := ⟨ctrlId, "call", []⟩
    let env : EnvState :=
      { ctx := ctx,
        state :=
          { store := initStore,
            auth := (SourceAccountAuth.State.start ownerAcct ctrlInv []).pushFrame curInv,
            contractTtl := fun _ => none,
            events := #[],
            signedAuthorization := none } }
    let pos0 : types.pool.ScaledPositionRaw := { scaled_amount := 0#i128 }
    let nsEntry : types.pool.PoolNetSettleEntry :=
      { hub_asset := hubKey, supply_position := pos0, debt_position := pos0, amount := 0#i128 }
    let trace : List PoolOp := [.net_settle nsEntry, .claim_revenue hubKey]
    storedState hubKey = ok raw0 →
    (∀ c0, market_cache.Cache.load () hubKey = ok c0 → c0.params = params) →
    ops.synced_market () hubKey = ok cache →
    ∃ next c',
      PoolTraceSynced (.contract ctrlId) poolId hubKey env trace ∧
      runPoolTrace (.contract ctrlId) poolId env trace = ok next ∧
      PoolHostInv poolId hubKey next c' ∧
      PoolAeneas.Proofs.PoolInv c' ∧
      PoolAeneas.Proofs.ValueCeil c' ∧
      ∃ poolOpt',
        SacContractBalance.read next.ctx.storage next.state.store poolId = .ok poolOpt' ∧
        c'.cash.val ≤ sacBalanceVal poolOpt' := by
  intro sacId poolId ctrlId ownerAcct hubKey storageCtx ctx params cache raw0 poolInit initStore
    curInv ctrlInv env pos0 nsEntry trace hRaw0 hLoadParams hSync
  have hMktNePool : storageCtx.slot .persistent (marketCodec.encodeKey hubKey) ≠
      storageCtx.slot .persistent (SacContractBalance.key poolId) := fun h =>
    marketKey_ne_sacBalanceKey hubKey poolId (congrArg Storage.Slot.key h)
  have hGet0 : HostBridge.storageGet env .persistent marketCodec hubKey =
      ok (some (PoolAeneas.Proofs.snapOf cache)) := by
    have hSlot : initStore (storageCtx.slot .persistent (marketCodec.encodeKey hubKey)) =
        some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), some 1000000⟩ := by
      simp [initStore, hMktNePool]
    have hRt := marketCodec_roundtrip (PoolAeneas.Proofs.snapOf cache) (by simp [PoolAeneas.Proofs.snapOf, cache, hubKey])
    simp [HostBridge.storageGet, Storage.get, Storage.has,
      SorobanLean.Host.Storage.hasContractData, SorobanLean.Host.Storage.getContractData,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.valueAt, env, ctx, storageCtx, hSlot, hRt,
      Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError, Except.map]
  have hPool0 : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok (some poolInit) := by
    have hSlot : initStore (storageCtx.slot .persistent (SacContractBalance.key poolId)) =
        some ⟨SacContractBalance.encode poolInit, some 1000000⟩ := by
      simp [initStore]
    have hDec : SacContractBalance.decode (SacContractBalance.encode poolInit) = .ok poolInit := by
      decide
    simp [SacContractBalance.read, SacContractBalance.readRaw, SacContractBalance.readLedgerSlot,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      Storage.valueAt, env, ctx, storageCtx, hSlot, Option.mapM, Functor.map, Except.map,
      Except.mapError, hDec, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have hHost0 : HostMarketSynced env hubKey cache :=
    { host_synced := ⟨raw0, hRaw0, by simpa [snapshotOfRaw, PoolAeneas.Proofs.snapOf, raw0, cache, hubKey] using hGet0⟩
      synced := hSync
      hub_asset_eq := rfl
      asset_fits := by decide }
  have hInv0 : PoolAeneas.Proofs.PoolInv cache :=
    { shares := ⟨by decide, by decide, by decide⟩
      cash := by decide
      si_lo := by decide
      si_hi := by decide
      bi_lo := by decide
      bi_hi := by decide }
  have hCeil0 : PoolAeneas.Proofs.ValueCeil cache := by
    have hv1 : (1000000000000000000000000000#i128 : Std.I128).val = 10^27 := by decide
    have hv0 : (0#i128 : Std.I128).val = 0 := by decide
    refine ⟨fun v hv => ?_, fun v hv => ?_⟩
    · unfold FixedPoint.HalfUpSpec.IsHalfUp at hv
      unfold PoolAeneas.Proofs.MaxMarketValue
      simp only [cache, hv1] at hv
      omega
    · unfold FixedPoint.HalfUpSpec.IsHalfUp at hv
      unfold PoolAeneas.Proofs.MaxMarketValue
      simp only [cache, hv0, hv1] at hv
      omega
  have hPar0 : PoolAeneas.Proofs.ParamsOk cache := ⟨by decide, by decide⟩
  have hRate0 : PoolAeneas.RatesProofs.ValidRateModel params :=
    { base_nonneg := by decide, s1_nonneg := by decide, s2_nonneg := by decide,
      s3_nonneg := by decide, s3_le_max := by decide, base_lt_max := by decide,
      max_le := by decide, sum_le_max := by decide, mid_pos := by decide,
      mid_lt_opt := by decide, opt_lt_ray := by decide, opt_le_maxu := by decide,
      maxu_le_ray := by decide, rf_nonneg := by decide, rf_lt_bps := by decide }
  have hPoolInv0 : PoolHostInv poolId hubKey env cache :=
    { inv := hInv0, ceil := hCeil0, par := hPar0, rate := hRate0, bps := by decide,
      hub_eq := rfl, asset_fits := by decide, params_match := hLoadParams,
      host_snap := hGet0, sac_cash := ⟨some poolInit, hPool0, by decide⟩ }
  have hAuth0 : HostBridge.requireAuth env (.contract ctrlId) = ok env :=
    ConcreteWitness.requireAuth_direct_invoker env ctrlId
      (cur := curInv) (inv := ctrlInv) (rest := [])
      rfl rfl (by decide) (by decide)
  -- Step 1: net_settle with zero amount and zero positions
  have hResNS := PoolAeneas.Proofs.spec_imp_eq_ok
    (PoolAeneas.Proofs.resolve_net_settle_spec () 0#i128 0#i128 0#i128
      cache.supply_index cache.borrow_index params.asset_decimals
      (by decide) (by decide) (by decide) (by decide) (by decide)
      ⟨0, by unfold FixedPoint.Spec.IsFloor; decide, by decide, by decide⟩
      ⟨0, by unfold FixedPoint.Spec.IsCeil; decide, by decide, by decide⟩)
  obtain ⟨⟨bs, bd, g⟩, hRns, hRnsPost⟩ := hResNS
  have hRnsF0 := hRnsPost 0 0
    (by unfold FixedPoint.Spec.IsFloor; decide)
    (by unfold FixedPoint.Spec.IsCeil; decide)
  have hZeroI128 : (0#i128 : Std.I128).val = 0 := by decide
  have hBs0 : bs.val = 0 := by
    obtain ⟨hLo, hHi⟩ := hRnsF0.1
    rw [hZeroI128] at hHi
    exact le_antisymm hHi hLo
  have hBd0 : bd.val = 0 := by
    obtain ⟨hLo, hHi⟩ := hRnsF0.2.1
    rw [hZeroI128] at hHi
    exact le_antisymm hHi hLo
  have hG0 : g.val = 0 := by
    have hLo := hRnsF0.2.2.1
    by_cases hgp : 0 < g.val
    · have hHi := (hRnsF0.2.2.2.1 hgp).1
      rw [hZeroI128] at hHi
      exact False.elim (not_lt_of_ge hHi hgp)
    · exact le_antisymm (not_lt.mp hgp) hLo
  have hBsZ : bs = 0#i128 := IScalar.eq_of_val_eq (by rw [hBs0, hZeroI128])
  have hBdZ : bd = 0#i128 := IScalar.eq_of_val_eq (by rw [hBd0, hZeroI128])
  have hGZ : g = 0#i128 := IScalar.eq_of_val_eq (by rw [hG0, hZeroI128])
  have hSubZ0 : math.fp.Ray.checked_sub 0#i128 () 0#i128 = ok 0#i128 := by
    obtain ⟨r, hr, hrVal⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
      (PoolAeneas.Proofs.ray_checked_sub_spec () 0#i128 0#i128 (by decide) (by decide))
    have hEq : r = 0#i128 := IScalar.eq_of_val_eq (by rw [hrVal, hZeroI128]; decide)
    rwa [hEq] at hr
  have hBurnSup0 : market_cache.shares.Cache.burn_supply cache 0#i128 = ok cache := by
    obtain ⟨r, hr, hrVal⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
      (PoolAeneas.Proofs.ray_checked_sub_spec () cache.supplied 0#i128 (by decide) (by decide))
    have hReq : r = cache.supplied := IScalar.eq_of_val_eq (by rw [hrVal, hZeroI128]; decide)
    rw [hReq] at hr
    have hRevOk : market_cache.shares.Cache.require_revenue_backed cache = ok () := by
      unfold market_cache.shares.Cache.require_revenue_backed
      rw [PoolAeneas.Proofs.ray_le_eq]
      simp [cache, massert]
    unfold market_cache.shares.Cache.burn_supply
    rw [hr, bind_ok]
    simpa [cache] using (by rw [hRevOk]; simp)
  have hBurnDeb0 : market_cache.shares.Cache.burn_debt cache 0#i128 = ok cache := by
    obtain ⟨r, hr, hrVal⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
      (PoolAeneas.Proofs.ray_checked_sub_spec () cache.borrowed 0#i128 (by decide) (by decide))
    have hReq : r = cache.borrowed := IScalar.eq_of_val_eq (by rw [hrVal, hZeroI128]; decide)
    rw [hReq] at hr
    unfold market_cache.shares.Cache.burn_debt
    rw [hr, bind_ok]
  have hSupDebt : guards.require_supply_for_debt () cache = ok () := by
    obtain ⟨⟨⟩, hOk⟩ := (PoolAeneas.Proofs.require_supply_for_debt_spec () cache).mpr (by simp [cache])
    exact hOk
  have hNonneg0 : validation.require_nonneg_amount () 0#i128 = ok () := by
    unfold validation.require_nonneg_amount massert
    simp
  have hNsApply : ∃ resNS, ops.net_settle.apply () nsEntry = ok (resNS, PoolAeneas.Proofs.snapOf cache) ∧
      resNS.settled_amount = 0#i128 := by
    refine ⟨{ supply_position := { scaled_amount := 0#i128 },
              debt_position := { scaled_amount := 0#i128 },
              market_index := PoolAeneas.Proofs.indexOf cache,
              settled_amount := 0#i128 }, ?_, rfl⟩
    unfold ops.net_settle.apply
    simp only [nsEntry, pos0, hNonneg0, bind_ok]
    rw [hSync, bind_ok]
    simp only [PoolAeneas.Proofs.ray_from_same, bind_ok]
    unfold market_cache.scale.Cache.resolve_net_settle
    rw [show rates.scaling.resolve_net_settle () 0#i128 0#i128 0#i128
        cache.supply_index cache.borrow_index cache.params.asset_decimals = ok (bs, bd, g) from hRns,
      bind_ok, hBsZ, hBdZ, hGZ]
    change (do
      let _ ← if (0#i128 : Std.I128) = 0#i128 then ok () else do
        let i ← math.fp.Ray.raw 0#i128
        massert (i > 0#i128)
        let i1 ← math.fp.Ray.raw 0#i128
        massert (i1 > 0#i128)
      let cache1 ← market_cache.shares.Cache.burn_supply cache 0#i128
      let cache2 ← market_cache.shares.Cache.burn_debt cache1 0#i128
      guards.require_supply_for_debt () cache2
      let snapshot ← market_cache.Cache.commit cache2
      let r ← math.fp.Ray.checked_sub 0#i128 () 0#i128
      let i ← math.fp.Ray.raw r
      let r1 ← math.fp.Ray.checked_sub 0#i128 () 0#i128
      let i1 ← math.fp.Ray.raw r1
      let mir ← market_cache.report.Cache.market_index cache2
      ok (types.pool.PoolNetSettleResult.mk (types.pool.ScaledPositionRaw.mk i)
            (types.pool.ScaledPositionRaw.mk i1) mir 0#i128, snapshot)) = _
    simp only [↓reduceIte, bind_ok, bind_tc_ok, hBurnSup0, hBurnDeb0, hSupDebt,
      PoolAeneas.Proofs.commit_eq, hSubZ0, math.fp.Ray.raw,
      market_cache.report.Cache.market_index, PoolAeneas.Proofs.indexOf,
      PoolAeneas.Proofs.snapOf]
  obtain ⟨resNS, hNsOk, hNsZero⟩ := hNsApply
  let slot1 := env.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey)
  let live1 := match env.state.store slot1 with
    | some previous => previous.liveUntilLedger
    | none => env.ctx.storage.ttlForNewEntry .persistent
  let store1 := Storage.updateSlot env.state.store slot1
    (some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), live1⟩)
  let eSet1 : EnvState := { env with state := { env.state with store := store1 } }
  have hSet1Step := ConcreteWitness.storageSet_ok env .persistent marketCodec hubKey
    (PoolAeneas.Proofs.snapOf cache) (fun _ => rfl)
  have hSet1 : HostBridge.storageSet env .persistent marketCodec hubKey
      (PoolAeneas.Proofs.snapOf cache) = ok eSet1 := hSet1Step.1
  obtain ⟨e1, hEv1, _⟩ := HostBridge.emitEvent_appends eSet1
    [.symbol "net_settle".toUTF8] (.int128 .signed resNS.settled_amount.bv)
  have hFlow1 : netSettleFlow (.contract ctrlId) env nsEntry = ok (resNS, e1) :=
    poolMutatorFlow_step_eq hAuth0 hNsOk rfl (by rfl) hSet1 hEv1
  have hEv1Ctx : e1.ctx = env.ctx := by
    have hC := HostBridge.emitEvent_preserves_ctx_and_store hEv1
    rw [hC.1]
  have hEv1Auth : e1.state.auth = env.state.auth ∧ e1.state.signedAuthorization = env.state.signedAuthorization := by
    unfold HostBridge.emitEvent at hEv1
    simp only [ok.injEq] at hEv1
    subst hEv1
    exact ⟨rfl, rfl⟩
  have hOp1 : (PoolOp.net_settle nsEntry).run (.contract ctrlId) poolId env = ok e1 := by
    simp [PoolOp.run, hFlow1]
  have hGet1 : HostBridge.storageGet e1 .persistent marketCodec hubKey =
      ok (some (PoolAeneas.Proofs.snapOf cache)) :=
    storageGet_after_set_and_emit hSet1 hEv1 (by simp [PoolAeneas.Proofs.snapOf, cache, hubKey])
  have hHost1 : HostMarketSynced e1 hubKey cache :=
    { host_synced := ⟨raw0, hRaw0, by simpa [snapshotOfRaw, PoolAeneas.Proofs.snapOf, raw0, cache, hubKey] using hGet1⟩
      synced := hSync
      hub_asset_eq := rfl
      asset_fits := by decide }
  -- Step 2: claim_revenue with zero revenue
  have hRenewTtl : ttl.renew_instance () = ok () := by
    unfold ttl.renew_instance constants.shared.TTL_THRESHOLD_INSTANCE
      constants.shared.TTL_BUMP_INSTANCE constants.shared.ONE_DAY_LEDGERS
      constants.shared.TTL_THRESHOLD_SAFETY_DAYS constants.shared.TTL_BUMP_INSTANCE_DAYS
      aeneas_pool_shim.Env.storage aeneas_pool_shim.Storage.instance aeneas_pool_shim.Instance.extend_ttl
    simp only [bind_ok, HMul.hMul, Mul.mul, UScalar.mul, UScalar.tryMk, UScalar.tryMkOpt]
    have hCb1 : UScalar.check_bounds UScalarTy.U32 ((17280#u32 : Std.U32).val.mul (30#u32 : Std.U32).val) = true := by decide
    have hCb2 : UScalar.check_bounds UScalarTy.U32 ((17280#u32 : Std.U32).val.mul (180#u32 : Std.U32).val) = true := by decide
    simp only [hCb1, hCb2, ↓reduceDIte, Result.ofOption, bind_ok]
  have hRenew : ops.renewed_market () hubKey = ok cache := by
    simp [ops.renewed_market, hRenewTtl, hSync]
  have hBurnRev0 : market_cache.shares.Cache.burn_claimable_revenue cache = ok (0#i128, cache) := by
    obtain ⟨⟨amtR, cR⟩, hBR, T, hT, hCl⟩ :=
      PoolAeneas.Proofs.spec_imp_eq_ok
        (PoolAeneas.Proofs.burn_claimable_revenue_spec cache (by decide) (by decide) (by decide) (by decide)
          (by decide) (by decide))
    have hT0 : T = 0 := by
      unfold FixedPoint.Spec.IsFloor at hT
      obtain ⟨hT1, hT2⟩ := hT
      have hv0 : (0#i128 : Std.I128).val = 0 := by decide
      have hv1 : (1000000000000000000000000000#i128 : Std.I128).val = 10^27 := by decide
      have hvD : (10^27 * 10^(27 - (7#u32 : Std.U32).val) : Int) = 10^47 := by decide
      simp only [cache, params, hv0, hv1] at hT1 hT2
      rw [hvD] at hT1 hT2
      omega
    have hAmt0 : amtR = 0#i128 := by
      have hLeT := hCl.2.1
      have hNn := hCl.2.2.1
      rw [hT0] at hLeT
      exact IScalar.eq_of_val_eq (by rw [hZeroI128]; exact le_antisymm hLeT hNn)
    have hcReq : cR = cache :=
      hCl.2.2.2.2.2.1 (by rw [hAmt0, hZeroI128])
    rwa [hAmt0, hcReq] at hBR
  have hExitUtil0 : guards.require_exit_utilization_below_max () cache = ok () := by
    have ⟨u, hu⟩ := (PoolAeneas.Proofs.require_exit_utilization_below_max_spec () cache 0 1000000000000000000000000000
      (by decide) (by decide) (by decide) (by decide) (by decide) (by decide)
      (by unfold FixedPoint.Spec.IsCeil; decide) (by decide)
      (by unfold FixedPoint.Spec.IsFloor; decide) (by decide)).mpr
      (.inr (.inr (.inl rfl)))
    exact hu
  have hDebit0 : market_cache.cash.Cache.debit_cash cache 0#i128 = ok cache := by
    obtain ⟨cD, hcD⟩ := (PoolAeneas.Proofs.debit_cash_spec cache 0#i128).1.mpr ⟨by decide, by decide⟩
    obtain ⟨hC0, _, hCeq⟩ := (PoolAeneas.Proofs.debit_cash_spec cache 0#i128).2 cD hcD
    have hcDeq : cD = cache := by
      have hcCash : cD.cash = cache.cash := IScalar.eq_of_val_eq (by simpa using hC0)
      rw [hCeq, hcCash]
    rwa [hcDeq] at hcD
  have hRevAcc : ∃ revOut, ops.revenue.accounting () hubKey = ok revOut ∧
      revOut.cache = cache ∧ revOut.mutation.actual_amount = 0#i128 := by
    refine ⟨{ cache := cache, mutation := { actual_amount := 0#i128 } }, ?_, rfl, rfl⟩
    unfold ops.revenue.accounting
    rw [hRenew, bind_ok, hBurnRev0, bind_ok]
    change (do
      guards.require_exit_utilization_below_max () cache
      guards.require_supply_for_debt () cache
      let cache2 ← market_cache.cash.Cache.debit_cash cache 0#i128
      let _ ← market_cache.Cache.commit cache2
      ok ({ cache := cache2,
            mutation := ({ actual_amount := 0#i128 } : types.pool.PoolAmountMutation) } :
          ops.revenue.RevenueOutcome)) = _
    rw [hExitUtil0]
    simp only [bind_tc_ok, hSupDebt, hDebit0, PoolAeneas.Proofs.commit_eq]
  obtain ⟨revOut, hRevOk, hRevCache, hRevZero⟩ := hRevAcc
  have hAuth1 : HostBridge.requireAuth e1 (.contract ctrlId) = ok e1 :=
    ConcreteWitness.requireAuth_direct_invoker e1 ctrlId
      (cur := curInv) (inv := ctrlInv) (rest := [])
      hEv1Auth.2
      (by rw [hEv1Auth.1]; rfl)
      (by decide) (by decide)
  let slot2 := e1.ctx.storage.slot .persistent (marketCodec.encodeKey hubKey)
  let live2 := match e1.state.store slot2 with
    | some previous => previous.liveUntilLedger
    | none => e1.ctx.storage.ttlForNewEntry .persistent
  let store2 := Storage.updateSlot e1.state.store slot2
    (some ⟨marketCodec.encodeValue (PoolAeneas.Proofs.snapOf cache), live2⟩)
  let eSet2 : EnvState := { e1 with state := { e1.state with store := store2 } }
  have hSet2Step := ConcreteWitness.storageSet_ok e1 .persistent marketCodec hubKey
    (PoolAeneas.Proofs.snapOf cache) (fun _ => by rw [hEv1Ctx])
  have hSet2 : HostBridge.storageSet e1 .persistent marketCodec hubKey
      (PoolAeneas.Proofs.snapOf cache) = ok eSet2 := hSet2Step.1
  obtain ⟨e2, hEv2, _⟩ := HostBridge.emitEvent_appends eSet2
    [.symbol "claim_revenue".toUTF8] (.int128 .signed revOut.mutation.actual_amount.bv)
  have hRevAcc2 : (do let o ← ops.revenue.accounting () hubKey
                      let s ← market_cache.report.Cache.snapshot o.cache
                      ok (o, s)) = ok (revOut, PoolAeneas.Proofs.snapOf cache) := by
    rw [hRevOk, bind_ok, snapshot_eq, bind_ok, hRevCache]
  have hFlow2 : revenueFlow (.contract ctrlId) (.contract poolId) e1 hubKey = ok (revOut, e2) :=
    poolMutatorFlow_step_eq hAuth1 hRevAcc2 rfl
      (by simp only [PoolTransfer.run, hRevZero, hZeroI128, ↓reduceIte])
      hSet2 hEv2
  have hOp2 : (PoolOp.claim_revenue hubKey).run (.contract ctrlId) poolId e1 = ok e2 := by
    simp [PoolOp.run, hFlow2]
  have hStep1 : PoolOp.StepSynced (.contract ctrlId) poolId hubKey env (.net_settle nsEntry) cache :=
    ⟨rfl, hHost0, trivial, trivial⟩
  have hStep2 : PoolOp.StepSynced (.contract ctrlId) poolId hubKey e1 (.claim_revenue hubKey) cache :=
    ⟨rfl, hHost1, trivial, ⟨ctrlId, rfl⟩⟩
  have hTraceSynced : PoolTraceSynced (.contract ctrlId) poolId hubKey env trace :=
    .cons hStep1 hOp1 (.cons hStep2 hOp2 .nil)
  have hTraceRun : runPoolTrace (.contract ctrlId) poolId env trace = ok e2 := by
    simp [trace, runPoolTrace, hOp1, hOp2]
  obtain ⟨c', hHostInv', hInv', hCeil', hSac'⟩ :=
    runPoolTrace_preserves_solvency_and_no_drain (.contract ctrlId) poolId hubKey trace
      env e2 cache hPoolInv0 hTraceSynced hTraceRun
  exact ⟨e2, c', hTraceSynced, hTraceRun, hHostInv', hInv', hCeil', hSac'⟩

end SorobanBridge.PoolHost

#assert_module_standard_axioms
