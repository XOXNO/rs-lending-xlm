import SorobanBridge.PoolHost
import EntrypointsAeneas.Proofs.MarketAccrue
import PoolAeneas.Proofs.Reconciliation
import PoolAeneas.Proofs.AllLegs
import SorobanLeanAeneas.CrossContract
import Audit

open Aeneas Aeneas.Std Result
open SorobanLean.Host SorobanLean.SDK
open SorobanLeanAeneas
open SorobanLeanAeneas.HostBridge SorobanLeanAeneas.CrossContract
  SorobanLeanAeneas.ResultLemmas SorobanLeanAeneas.SacConservation
open pool_aeneas PoolAeneas.Proofs SorobanBridge.PoolHost

namespace SorobanBridge.NetSettlement

/-- Controller position maps projected to scaled shares. Risk stamps are outside this projection. -/
abbrev PositionMap := List (RuntimeVal × Std.I128)

/-- Production `AccountPositionRaw` value, including the four risk stamps.
The host `#[contracttype]` struct map sorts field names lexically. -/
structure RawSupplyPosition where
  scaledAmount : Std.I128
  liquidationThreshold : Std.U32
  liquidationBonus : Std.U32
  loanToValue : Std.U32
  liquidationFees : Std.U32
  deriving Repr, DecidableEq

/-- Production `DebtPositionRaw` has one named field. -/
structure RawDebtPosition where
  scaledAmount : Std.I128
  deriving Repr, DecidableEq

abbrev RawSupplyMap := List (RuntimeVal × RawSupplyPosition)
abbrev RawDebtMap := List (RuntimeVal × RawDebtPosition)

/-- Production `HubAssetKey`: an address, not the extraction shim's natural number. -/
structure ProductionMarketKey where
  hubId : Std.U32
  asset : RuntimeVal
  deriving Repr, DecidableEq

/-- `#[contracttype]` struct fields are symbol-keyed and sorted. -/
def encodeProductionHubAsset (key : ProductionMarketKey) : RuntimeVal :=
  .map [(.symbol "asset".toUTF8, key.asset),
        (.symbol "hub_id".toUTF8, .u32 key.hubId.bv)]

def productionPositionKey (key : ProductionMarketKey) : RuntimeVal :=
  encodeProductionHubAsset key

/-- The extracted accounting snapshot projected to the pool's stored raw
state. The market identity is carried by the separate storage key. -/
def rawStateOfSnapshot (snapshot : types.pool.MarketStateSnapshot) :
    types.pool.PoolStateRaw :=
  { supplied := snapshot.supplied, borrowed := snapshot.borrowed,
    revenue := snapshot.revenue, borrow_index := snapshot.borrow_index,
    supply_index := snapshot.supply_index, last_timestamp := snapshot.timestamp,
    cash := snapshot.cash }

/-- The raw state read by `Cache.load`. Unlike an event snapshot, its timestamp
is the last completed accrual, which can precede the current ledger time. -/
def rawStateOfCache (cache : market_cache.Cache) : types.pool.PoolStateRaw :=
  { supplied := cache.supplied, borrowed := cache.borrowed,
    revenue := cache.revenue, borrow_index := cache.borrow_index,
    supply_index := cache.supply_index, last_timestamp := cache.last_timestamp,
    cash := cache.cash }

theorem rawStateOfCache_eq_snapshot_of_current (cache : market_cache.Cache)
    (hCurrent : cache.last_timestamp = cache.current_timestamp) :
    rawStateOfCache cache = rawStateOfSnapshot (snapOf cache) := by
  cases cache
  simp_all [rawStateOfCache, rawStateOfSnapshot, snapOf]

theorem rawStateOfCache_ne_snapshot_of_elapsed (cache : market_cache.Cache)
    (hElapsed : cache.last_timestamp ≠ cache.current_timestamp) :
    rawStateOfCache cache ≠ rawStateOfSnapshot (snapOf cache) := by
  intro hEq
  exact hElapsed (congrArg types.pool.PoolStateRaw.last_timestamp hEq)

/-- Source-shaped cache construction from a stored raw state and the current
ledger timestamp. Market parameters and identity come from the template. -/
def cacheFromStoredRaw (template : market_cache.Cache) (now : Std.U64)
    (raw : types.pool.PoolStateRaw) : market_cache.Cache :=
  { template with
    last_timestamp := raw.last_timestamp, current_timestamp := now,
    supplied := raw.supplied, borrowed := raw.borrowed, revenue := raw.revenue,
    borrow_index := raw.borrow_index, supply_index := raw.supply_index,
    cash := raw.cash }

theorem cacheFromStoredRaw_projects (template : market_cache.Cache)
    (now : Std.U64) (raw : types.pool.PoolStateRaw) :
    rawStateOfCache (cacheFromStoredRaw template now raw) = raw := by
  cases raw
  rfl

theorem cacheFromStoredRaw_self (cache : market_cache.Cache) :
    cacheFromStoredRaw cache cache.current_timestamp (rawStateOfCache cache) =
      cache := by
  cases cache
  rfl

theorem cacheFromStoredRaw_atTime (cache : market_cache.Cache) (now : Std.U64) :
    cacheFromStoredRaw cache now (rawStateOfCache cache) =
      { cache with current_timestamp := now } := by
  cases cache
  rfl

theorem rawStateOfSnapshot_roundtrip (snapshot : types.pool.MarketStateSnapshot) :
    snapshotOfRaw snapshot.hub_asset (rawStateOfSnapshot snapshot) = snapshot := by
  cases snapshot
  rfl

private def encodeProductionPoolState (state : types.pool.PoolStateRaw) : RuntimeVal :=
  .map [(.symbol "borrow_index".toUTF8, .int128 .signed state.borrow_index.bv),
        (.symbol "borrowed".toUTF8, .int128 .signed state.borrowed.bv),
        (.symbol "cash".toUTF8, .int128 .signed state.cash.bv),
        (.symbol "last_timestamp".toUTF8, .u64 state.last_timestamp.bv),
        (.symbol "revenue".toUTF8, .int128 .signed state.revenue.bv),
        (.symbol "supplied".toUTF8, .int128 .signed state.supplied.bv),
        (.symbol "supply_index".toUTF8, .int128 .signed state.supply_index.bv)]

private def decodeProductionPoolState : RuntimeVal → Except HostError types.pool.PoolStateRaw
  | .map [(.symbol biKey, .int128 .signed bi),
          (.symbol borrowedKey, .int128 .signed borrowed),
          (.symbol cashKey, .int128 .signed cash),
          (.symbol timestampKey, .u64 timestamp),
          (.symbol revenueKey, .int128 .signed revenue),
          (.symbol suppliedKey, .int128 .signed supplied),
          (.symbol siKey, .int128 .signed si)] =>
      if biKey != "borrow_index".toUTF8 || borrowedKey != "borrowed".toUTF8 ||
         cashKey != "cash".toUTF8 || timestampKey != "last_timestamp".toUTF8 ||
         revenueKey != "revenue".toUTF8 || suppliedKey != "supplied".toUTF8 ||
         siKey != "supply_index".toUTF8 then .error .unexpectedType
      else .ok ⟨⟨supplied⟩, ⟨borrowed⟩, ⟨revenue⟩, ⟨bi⟩, ⟨si⟩, ⟨timestamp⟩, ⟨cash⟩⟩
  | _ => .error .unexpectedType

/-- Production-shaped `PoolKey::State(HubAssetKey)` and `PoolStateRaw`. -/
def productionPoolStateCodec :
    Storage.Codec ProductionMarketKey RuntimeVal types.pool.PoolStateRaw RuntimeVal HostError where
  encodeKey key := StorageCodecs.taggedKey "State" [encodeProductionHubAsset key]
  encodeValue := encodeProductionPoolState
  decodeValue := decodeProductionPoolState

theorem productionPoolStateCodec_roundtrip (state : types.pool.PoolStateRaw) :
    productionPoolStateCodec.decodeValue (productionPoolStateCodec.encodeValue state) =
      .ok state := by
  cases state
  simp [productionPoolStateCodec, decodeProductionPoolState, encodeProductionPoolState]

theorem productionPoolStateKey_injective :
    Function.Injective productionPoolStateCodec.encodeKey := by
  intro a b h
  cases a with
  | mk ah aa =>
    cases b with
    | mk bh ba =>
      simp [productionPoolStateCodec, encodeProductionHubAsset,
        StorageCodecs.taggedKey] at h
      obtain ⟨hAsset, hHub⟩ := h
      cases hAsset
      cases ah
      cases bh
      simp_all

theorem productionPositionKey_injective : Function.Injective productionPositionKey := by
  intro a b h
  exact productionPoolStateKey_injective
    (congrArg (fun value => StorageCodecs.taggedKey "State" [value]) h)

private def encodeRawSupply (p : RawSupplyPosition) : RuntimeVal :=
  .map [(.symbol "liquidation_bonus".toUTF8, .u32 p.liquidationBonus.bv),
        (.symbol "liquidation_fees".toUTF8, .u32 p.liquidationFees.bv),
        (.symbol "liquidation_threshold".toUTF8, .u32 p.liquidationThreshold.bv),
        (.symbol "loan_to_value".toUTF8, .u32 p.loanToValue.bv),
        (.symbol "scaled_amount".toUTF8, .int128 .signed p.scaledAmount.bv)]

private def decodeRawSupply : RuntimeVal → Except HostError RawSupplyPosition
  | .map [(.symbol bonusKey, .u32 bonus), (.symbol feesKey, .u32 fees),
          (.symbol thresholdKey, .u32 threshold), (.symbol ltvKey, .u32 ltv),
          (.symbol scaledKey, .int128 .signed scaled)] => do
      if bonusKey != "liquidation_bonus".toUTF8 ||
         feesKey != "liquidation_fees".toUTF8 ||
         thresholdKey != "liquidation_threshold".toUTF8 ||
         ltvKey != "loan_to_value".toUTF8 ||
         scaledKey != "scaled_amount".toUTF8 then
        .error .unexpectedType
      else
        .ok ⟨⟨scaled⟩, ⟨threshold⟩, ⟨bonus⟩, ⟨ltv⟩, ⟨fees⟩⟩
  | _ => .error .unexpectedType

private def encodeRawDebt (p : RawDebtPosition) : RuntimeVal :=
  .map [(.symbol "scaled_amount".toUTF8, .int128 .signed p.scaledAmount.bv)]

private def decodeRawDebt : RuntimeVal → Except HostError RawDebtPosition
  | .map [(.symbol scaledKey, .int128 .signed scaled)] =>
      if scaledKey = "scaled_amount".toUTF8 then .ok ⟨⟨scaled⟩⟩
      else .error .unexpectedType
  | _ => .error .unexpectedType

private theorem rawSupply_roundtrip (p : RawSupplyPosition) :
    decodeRawSupply (encodeRawSupply p) = .ok p := by
  simp [decodeRawSupply, encodeRawSupply]

private theorem rawDebt_roundtrip (p : RawDebtPosition) :
    decodeRawDebt (encodeRawDebt p) = .ok p := by
  simp [decodeRawDebt, encodeRawDebt]

/-- The production-shaped supply map codec retains risk stamps in storage. -/
def rawSupplyCodec :
    Storage.Codec Std.U64 RuntimeVal RawSupplyMap RuntimeVal HostError where
  encodeKey id := StorageCodecs.taggedKey "SupplyPositions" [.u64 id.bv]
  encodeValue positions := .map (positions.map fun (key, raw) => (key, encodeRawSupply raw))
  decodeValue
    | .map entries => entries.mapM fun (key, value) => do
        let raw ← decodeRawSupply value
        .ok (key, raw)
    | _ => .error .unexpectedType

/-- The production-shaped debt map codec retains its named scaled field. -/
def rawDebtCodec :
    Storage.Codec Std.U64 RuntimeVal RawDebtMap RuntimeVal HostError where
  encodeKey id := StorageCodecs.taggedKey "BorrowPositions" [.u64 id.bv]
  encodeValue positions := .map (positions.map fun (key, raw) => (key, encodeRawDebt raw))
  decodeValue
    | .map entries => entries.mapM fun (key, value) => do
        let raw ← decodeRawDebt value
        .ok (key, raw)
    | _ => .error .unexpectedType

theorem rawSupplyCodec_roundtrip (positions : RawSupplyMap) :
    rawSupplyCodec.decodeValue (rawSupplyCodec.encodeValue positions) = .ok positions := by
  change List.mapM _ (positions.map _) = _
  induction positions with
  | nil => rfl
  | cons p rest ih =>
    rcases p with ⟨key, raw⟩
    rw [List.map_cons, List.mapM_cons]
    simp [rawSupply_roundtrip, ih]

theorem rawDebtCodec_roundtrip (positions : RawDebtMap) :
    rawDebtCodec.decodeValue (rawDebtCodec.encodeValue positions) = .ok positions := by
  change List.mapM _ (positions.map _) = _
  induction positions with
  | nil => rfl
  | cons p rest ih =>
    rcases p with ⟨key, raw⟩
    rw [List.map_cons, List.mapM_cons]
    simp [rawDebt_roundtrip, ih]

/-- Erasing only risk stamps yields the share map used by reconciliation. -/
def projectRawSupply (positions : RawSupplyMap) : PositionMap :=
  positions.map fun (key, raw) => (key, raw.scaledAmount)

def projectRawDebt (positions : RawDebtMap) : PositionMap :=
  positions.map fun (key, raw) => (key, raw.scaledAmount)

private def sideCodec (side : String) :
    Storage.Codec Std.U64 RuntimeVal PositionMap RuntimeVal HostError where
  encodeKey id := StorageCodecs.taggedKey side [.u64 id.bv]
  encodeValue positions := .map (positions.map fun (key, shares) => (key, .int128 .signed shares.bv))
  decodeValue
    | .map entries => entries.mapM fun
      | (key, .int128 .signed shares) => .ok (key, ⟨shares⟩)
      | _ => .error .unexpectedType
    | _ => .error .unexpectedType

private theorem sideCodec_roundtrip (side : String) (positions : PositionMap) :
    (sideCodec side).decodeValue ((sideCodec side).encodeValue positions) = .ok positions := by
  change List.mapM _ (positions.map _) = _
  induction positions with
  | nil => rfl
  | cons p rest ih =>
    rcases p with ⟨key, ⟨shares⟩⟩
    rw [List.map_cons, List.mapM_cons]
    simp [ih]

/-- The old scaled-only projection cannot decode a production supply-map
value: its entries contain the full `AccountPositionRaw` struct. -/
theorem scaledOnlyCodec_rejects_raw_supply (key : RuntimeVal) (raw : RawSupplyPosition) :
    (sideCodec "SupplyPositions").decodeValue
      (rawSupplyCodec.encodeValue [(key, raw)]) = .error .unexpectedType := by
  simp [sideCodec, rawSupplyCodec, encodeRawSupply]

/-- The production debt map also stores a named one-field struct rather than
a bare `i128`. -/
theorem scaledOnlyCodec_rejects_raw_debt (key : RuntimeVal) (raw : RawDebtPosition) :
    (sideCodec "BorrowPositions").decodeValue
      (rawDebtCodec.encodeValue [(key, raw)]) = .error .unexpectedType := by
  simp [sideCodec, rawDebtCodec, encodeRawDebt]

private def readAt {K V E : Type} (env : EnvState) (contract : Auth.ContractId)
    (codec : Storage.Codec K RuntimeVal V RuntimeVal E) (key : K) :=
  storageGet (withContractEnv env contract) .persistent codec key

/-- A missing persistent slot returns `none` when that particular slot is
readable. This requires only one footprint entry, not access to every account. -/
private theorem readAt_empty_slot {K V E : Type} (env : EnvState)
    (contract : Auth.ContractId)
    (codec : Storage.Codec K RuntimeVal V RuntimeVal E) (key : K)
    (hAbsent : env.state.store
      ⟨contract, .persistent, codec.encodeKey key⟩ = none)
    (hReadable : env.ctx.storage.footprint
      ⟨contract, .persistent, codec.encodeKey key⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨contract, .persistent, codec.encodeKey key⟩ = some .readWrite) :
    readAt env contract codec key = ok none := by
  rcases hReadable with hReadable | hReadable <;>
    simp [readAt, storageGet, Storage.get, Storage.has,
      SorobanLean.Host.Storage.hasContractData,
      SorobanLean.Host.Storage.valueAt,
      SorobanLean.Host.Storage.enforce,
      SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.Context.slot,
      withContractEnv, withContractCtx, hAbsent, hReadable]

/-- A permitted host read is precisely the decode of its persistent store
slot. The right-hand side does not depend on the transaction footprint. -/
private theorem readAt_eq_slot_decode {K V E : Type} (env : EnvState)
    (contract : Auth.ContractId)
    (codec : Storage.Codec K RuntimeVal V RuntimeVal E) (key : K)
    (hReadable : env.ctx.storage.footprint
      ⟨contract, .persistent, codec.encodeKey key⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨contract, .persistent, codec.encodeKey key⟩ = some .readWrite) :
    readAt env contract codec key =
      match env.state.store ⟨contract, .persistent, codec.encodeKey key⟩ with
      | none => ok none
      | some entry =>
          match codec.decodeValue entry.value with
          | .ok value => ok (some value)
          | .error _ => fail .panic := by
  rcases hReadable with hReadable | hReadable <;>
    simp [readAt, storageGet, Storage.get, Storage.has,
      SorobanLean.Host.Storage.hasContractData,
      SorobanLean.Host.Storage.getContractData,
      SorobanLean.Host.Storage.valueAt,
      SorobanLean.Host.Storage.enforce,
      SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.Context.slot,
      withContractEnv, withContractCtx, hReadable]
  all_goals
    cases hSlot : env.state.store
      ⟨contract, .persistent, codec.encodeKey key⟩ with
    | none => simp
    | some entry =>
        have hPure : (pure entry.value :
            Except SorobanLean.Host.Storage.Error RuntimeVal) =
            .ok entry.value := rfl
        cases hDecode : codec.decodeValue entry.value <;>
          simp [hDecode, hPure, Except.map, Except.mapError]

private theorem readAt_frame {K V E : Type} {before after : EnvState} {contract : Auth.ContractId}
    {codec : Storage.Codec K RuntimeVal V RuntimeVal E} {key : K}
    (hCtx : after.ctx = before.ctx)
    (hSlot : after.state.store ⟨contract, .persistent, codec.encodeKey key⟩ =
      before.state.store ⟨contract, .persistent, codec.encodeKey key⟩) :
    readAt after contract codec key = readAt before contract codec key := by
  exact storageGet_congr_slot (by simp [withContractEnv, hCtx]) hSlot

private theorem readAt_after_set {K V E : Type} {before after : EnvState} {contract : Auth.ContractId}
    {codec : Storage.Codec K RuntimeVal V RuntimeVal E} {key : K} {value : V}
    (hSet : storageSetOn before contract codec key value = ok after)
    (hCodec : codec.decodeValue (codec.encodeValue value) = .ok value) :
    readAt after contract codec key = ok (some value) := by
  unfold storageSetOn at hSet
  obtain ⟨mid, hWrite, hRet⟩ := result_bind_ok hSet
  simp only [ok.injEq] at hRet
  subst after
  have hCtx := storageSet_preserves_ctx hWrite
  unfold readAt
  have hEnv : withContractEnv { before with state := mid.state } contract = mid := by
    cases mid
    simp_all only [withContractEnv]
  rw [hEnv]
  exact storageGet_after_set hWrite hCodec

private theorem readAt_after_remove {K V E : Type} {before after : EnvState} {contract : Auth.ContractId}
    {codec : Storage.Codec K RuntimeVal V RuntimeVal E} {key : K}
    (hRemove : storageRemoveOn before contract codec key = ok after) :
    readAt after contract codec key = ok none := by
  unfold storageRemoveOn at hRemove
  obtain ⟨mid, hWrite, hRet⟩ := result_bind_ok hRemove
  simp only [ok.injEq] at hRet
  subst after
  have hCtx := storageRemove_preserves_ctx hWrite
  unfold readAt
  have hEnv : withContractEnv { before with state := mid.state } contract = mid := by
    cases mid
    simp_all only [withContractEnv]
  rw [hEnv]
  exact storageGet_after_remove hWrite

/-- Raw controller map reads use the production-shaped value codecs. An absent
slot is the empty map, matching `storage::get_*_positions`. -/
def readRawSupply (env : EnvState) (controller : Auth.ContractId)
    (account : Std.U64) : Result RawSupplyMap := do
  let value ← readAt env controller rawSupplyCodec account
  ok (value.getD [])

def readRawDebt (env : EnvState) (controller : Auth.ContractId)
    (account : Std.U64) : Result RawDebtMap := do
  let value ← readAt env controller rawDebtCodec account
  ok (value.getD [])

theorem readRawSupply_empty_slot (env : EnvState)
    (controller : Auth.ContractId) (account : Std.U64)
    (hAbsent : env.state.store
      ⟨controller, .persistent, rawSupplyCodec.encodeKey account⟩ = none)
    (hReadable : env.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey account⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey account⟩ = some .readWrite) :
    readRawSupply env controller account = ok [] := by
  simp [readRawSupply, readAt_empty_slot env controller rawSupplyCodec
    account hAbsent hReadable]

theorem readRawDebt_empty_slot (env : EnvState)
    (controller : Auth.ContractId) (account : Std.U64)
    (hAbsent : env.state.store
      ⟨controller, .persistent, rawDebtCodec.encodeKey account⟩ = none)
    (hReadable : env.ctx.storage.footprint
      ⟨controller, .persistent, rawDebtCodec.encodeKey account⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨controller, .persistent, rawDebtCodec.encodeKey account⟩ = some .readWrite) :
    readRawDebt env controller account = ok [] := by
  simp [readRawDebt, readAt_empty_slot env controller rawDebtCodec
    account hAbsent hReadable]

def writeRawSupply (env : EnvState) (controller : Auth.ContractId)
    (account : Std.U64) (positions : RawSupplyMap) : Result EnvState :=
  match positions with
  | [] => storageRemoveOn env controller rawSupplyCodec account
  | _ :: _ => storageSetOn env controller rawSupplyCodec account positions

def writeRawDebt (env : EnvState) (controller : Auth.ContractId)
    (account : Std.U64) (positions : RawDebtMap) : Result EnvState :=
  match positions with
  | [] => storageRemoveOn env controller rawDebtCodec account
  | _ :: _ => storageSetOn env controller rawDebtCodec account positions

theorem writeRawSupply_preserves_sacBal (env next : EnvState)
    (controller tokenId : Auth.ContractId) (account : Std.U64)
    (positions : RawSupplyMap) (hDistinct : controller ≠ tokenId)
    (hWrite : writeRawSupply env controller account positions = ok next) :
    ∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  cases positions with
  | nil => exact storageRemoveOn_preserves_sacBal hDistinct hWrite
  | cons _ _ => exact storageSetOn_preserves_sacBal hDistinct hWrite

theorem writeRawDebt_preserves_sacBal (env next : EnvState)
    (controller tokenId : Auth.ContractId) (account : Std.U64)
    (positions : RawDebtMap) (hDistinct : controller ≠ tokenId)
    (hWrite : writeRawDebt env controller account positions = ok next) :
    ∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  cases positions with
  | nil => exact storageRemoveOn_preserves_sacBal hDistinct hWrite
  | cons _ _ => exact storageSetOn_preserves_sacBal hDistinct hWrite

theorem readRawSupply_after_write {env next : EnvState} {controller : Auth.ContractId}
    {account : Std.U64} {positions : RawSupplyMap}
    (h : writeRawSupply env controller account positions = ok next) :
    readRawSupply next controller account = ok positions := by
  cases positions with
  | nil =>
    unfold readRawSupply
    rw [readAt_after_remove h, bind_ok]
    rfl
  | cons head tail =>
    unfold readRawSupply
    rw [readAt_after_set h (rawSupplyCodec_roundtrip _), bind_ok]
    rfl

theorem readRawDebt_after_write {env next : EnvState} {controller : Auth.ContractId}
    {account : Std.U64} {positions : RawDebtMap}
    (h : writeRawDebt env controller account positions = ok next) :
    readRawDebt next controller account = ok positions := by
  cases positions with
  | nil =>
    unfold readRawDebt
    rw [readAt_after_remove h, bind_ok]
    rfl
  | cons head tail =>
    unfold readRawDebt
    rw [readAt_after_set h (rawDebtCodec_roundtrip _), bind_ok]
    rfl

private def writeSide (env : EnvState) (controller : Auth.ContractId) (side : String)
    (account : Std.U64) (positions : PositionMap) : Result EnvState :=
  match positions with
  | [] => storageRemoveOn env controller (sideCodec side) account
  | _ :: _ => storageSetOn env controller (sideCodec side) account positions

private def readSide (env : EnvState) (controller : Auth.ContractId) (side : String)
    (account : Std.U64) : Result PositionMap := do
  let value ← readAt env controller (sideCodec side) account
  ok (value.getD [])

private theorem readSide_after_write {env next : EnvState} {controller : Auth.ContractId}
    {side : String} {account : Std.U64} {positions : PositionMap}
    (h : writeSide env controller side account positions = ok next) :
    readSide next controller side account = ok positions := by
  cases positions with
  | nil =>
    unfold readSide
    rw [readAt_after_remove h, bind_ok]
    rfl
  | cons head tail =>
    unfold readSide
    rw [readAt_after_set h (sideCodec_roundtrip side _), bind_ok]
    rfl

private theorem writeSide_frame {env next : EnvState} {controller : Auth.ContractId}
    {side : String} {account : Std.U64} {positions : PositionMap}
    (h : writeSide env controller side account positions = ok next)
    {K V E : Type} {contract : Auth.ContractId}
    {codec : Storage.Codec K RuntimeVal V RuntimeVal E} {key : K}
    (hNe : (⟨contract, .persistent, codec.encodeKey key⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨controller, .persistent, (sideCodec side).encodeKey account⟩) :
    readAt next contract codec key = readAt env contract codec key := by
  cases positions with
  | nil => exact readAt_frame (storageRemoveOn_preserves_ctx h) (storageRemoveOn_preserves_other_slots h _ hNe)
  | cons head tail => exact readAt_frame (storageSetOn_preserves_ctx h) (storageSetOn_preserves_other_slots h _ hNe)

/-- Read the scaled shares at one market key from a projected controller map. -/
def lookup (key : RuntimeVal) (positions : PositionMap) : Option Std.I128 :=
  (positions.find? (fun p => decide (p.1 = key))).map Prod.snd

/-- Mirror the controller's zero removes position behavior for scaled shares. -/
def replacePosition (key : RuntimeVal) (shares : Std.I128) (positions : PositionMap) :
    PositionMap :=
  let others := positions.filter (fun p => decide (p.1 ≠ key))
  if shares = 0#i128 then others else (key, shares) :: others

/-- Production controller `update_or_remove_*_position` on raw maps. The
new supply record carries the risk stamps written by the controller. -/
def replaceRawSupply (key : RuntimeVal) (raw : RawSupplyPosition)
    (positions : RawSupplyMap) : RawSupplyMap :=
  let others := positions.filter (fun p => decide (p.1 ≠ key))
  if raw.scaledAmount = 0#i128 then others else (key, raw) :: others

def replaceRawDebt (key : RuntimeVal) (raw : RawDebtPosition)
    (positions : RawDebtMap) : RawDebtMap :=
  let others := positions.filter (fun p => decide (p.1 ≠ key))
  if raw.scaledAmount = 0#i128 then others else (key, raw) :: others

private theorem projectRawSupply_filter (key : RuntimeVal) (positions : RawSupplyMap) :
    projectRawSupply (positions.filter (fun p => decide (p.1 ≠ key))) =
      (projectRawSupply positions).filter (fun p => decide (p.1 ≠ key)) := by
  induction positions with
  | nil => rfl
  | cons p rest ih =>
    rcases p with ⟨k, raw⟩
    by_cases hk : k = key
    · simpa [projectRawSupply, hk] using ih
    · simpa [projectRawSupply, hk] using
        congrArg (List.cons (k, raw.scaledAmount)) ih

private theorem projectRawDebt_filter (key : RuntimeVal) (positions : RawDebtMap) :
    projectRawDebt (positions.filter (fun p => decide (p.1 ≠ key))) =
      (projectRawDebt positions).filter (fun p => decide (p.1 ≠ key)) := by
  induction positions with
  | nil => rfl
  | cons p rest ih =>
    rcases p with ⟨k, raw⟩
    by_cases hk : k = key
    · simpa [projectRawDebt, hk] using ih
    · simpa [projectRawDebt, hk] using
        congrArg (List.cons (k, raw.scaledAmount)) ih

theorem projectRawSupply_replace (key : RuntimeVal) (raw : RawSupplyPosition)
    (positions : RawSupplyMap) :
    projectRawSupply (replaceRawSupply key raw positions) =
      replacePosition key raw.scaledAmount (projectRawSupply positions) := by
  by_cases hz : raw.scaledAmount = 0#i128
  · simpa [replaceRawSupply, replacePosition, hz] using
      projectRawSupply_filter key positions
  · have hFilter := projectRawSupply_filter key positions
    simp only [replaceRawSupply, replacePosition, hz, ↓reduceIte]
    simpa [projectRawSupply] using congrArg (List.cons (key, raw.scaledAmount)) hFilter

theorem projectRawDebt_replace (key : RuntimeVal) (raw : RawDebtPosition)
    (positions : RawDebtMap) :
    projectRawDebt (replaceRawDebt key raw positions) =
      replacePosition key raw.scaledAmount (projectRawDebt positions) := by
  by_cases hz : raw.scaledAmount = 0#i128
  · simpa [replaceRawDebt, replacePosition, hz] using
      projectRawDebt_filter key positions
  · have hFilter := projectRawDebt_filter key positions
    simp only [replaceRawDebt, replacePosition, hz, ↓reduceIte]
    simpa [projectRawDebt] using congrArg (List.cons (key, raw.scaledAmount)) hFilter

private theorem lookup_replaced (key : RuntimeVal) (shares : Std.I128) (positions : PositionMap) :
    lookup key (replacePosition key shares positions) =
      if shares = 0#i128 then none else some shares := by
  by_cases hz : shares = 0#i128
  · simp [lookup, replacePosition, hz]
  · simp [lookup, replacePosition, hz]

private theorem find_filter_other (key other : RuntimeVal) (hOther : other ≠ key) :
    ∀ positions : PositionMap,
      (positions.filter (fun p => decide (p.1 ≠ key))).find?
        (fun p => decide (p.1 = other)) =
      positions.find? (fun p => decide (p.1 = other)) := by
  intro positions
  induction positions with
  | nil => rfl
  | cons p rest ih =>
    rcases p with ⟨k, shares⟩
    by_cases hk : k = key
    · subst k
      simpa [List.filter_cons, List.find?_cons, hOther.symm] using ih
    · by_cases ho : k = other
      · subst k
        simp [hOther]
      · simpa [List.filter_cons, List.find?_cons, hk, ho] using ih

private theorem lookup_filter_other (key other : RuntimeVal) (hOther : other ≠ key)
    (positions : PositionMap) :
    lookup other (positions.filter (fun p => decide (p.1 ≠ key))) =
      lookup other positions := by
  unfold lookup
  rw [find_filter_other key other hOther positions]

/-- Replacing one market's scaled position leaves every other market key's
lookup unchanged, including when the selected position is deleted. -/
theorem lookup_other_after_replace (key other : RuntimeVal) (shares : Std.I128)
    (positions : PositionMap) (hOther : other ≠ key) :
    lookup other (replacePosition key shares positions) = lookup other positions := by
  by_cases hz : shares = 0#i128
  · simp only [replacePosition, hz, ↓reduceIte]
    exact lookup_filter_other key other hOther positions
  · simp only [replacePosition, hz, ↓reduceIte]
    simpa [lookup, hOther.symm] using lookup_filter_other key other hOther positions

/-- At the same timestamp, the stored market snapshot supplies every mutable balance and index.
The template supplies the environment and market parameters. -/
def loadMarket (template : market_cache.Cache) (snapshot : types.pool.MarketStateSnapshot) :
    market_cache.Cache :=
  { template with
    hub_asset := snapshot.hub_asset
    last_timestamp := snapshot.timestamp
    supplied := snapshot.supplied
    borrowed := snapshot.borrowed
    revenue := snapshot.revenue
    supply_index := snapshot.supply_index
    borrow_index := snapshot.borrow_index
    cash := snapshot.cash }

private theorem loadMarket_snapshot (c : market_cache.Cache)
    (hTime : c.last_timestamp = c.current_timestamp) :
    loadMarket c (snapOf c) = c := by
  cases c
  simp_all [loadMarket, snapOf]

structure SettlementScope where
  controller : Auth.ContractId
  pool : Auth.ContractId
  account : Std.U64
  positionKey : RuntimeVal

/-- Projected read of the controller's two persistent maps and the pool's State entry. -/
def readSettlement (scope : SettlementScope) (key : types.pool.HubAssetKey) (env : EnvState) :
    Result (PositionMap × PositionMap × types.pool.MarketStateSnapshot) := do
  let supply ← readSide env scope.controller "SupplyPositions" scope.account
  let debt ← readSide env scope.controller "BorrowPositions" scope.account
  let market ← readAt env scope.pool marketCodec key
  match market with
  | some value => ok (supply, debt, value)
  | none => fail .panic

private theorem readSettlement_side_reads (scope : SettlementScope)
    (key : types.pool.HubAssetKey) (env : EnvState)
    (supply debt : PositionMap) (snapshot : types.pool.MarketStateSnapshot)
    (hRead : readSettlement scope key env = ok (supply, debt, snapshot)) :
    readSide env scope.controller "SupplyPositions" scope.account = ok supply ∧
    readSide env scope.controller "BorrowPositions" scope.account = ok debt := by
  unfold readSettlement at hRead
  obtain ⟨readSupply, hSupply, hRead⟩ := result_bind_ok hRead
  obtain ⟨readDebt, hDebt, hRead⟩ := result_bind_ok hRead
  obtain ⟨market, _, hRead⟩ := result_bind_ok hRead
  cases market with
  | none => simp [Result.fail_eq_vis] at hRead
  | some value =>
    simp only [ok.injEq, Prod.mk.injEq] at hRead
    obtain ⟨rfl, rfl, _⟩ := hRead
    exact ⟨hSupply, hDebt⟩

private def settlementEntry (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (amount : Std.I128) (supply debt : PositionMap) : Result types.pool.PoolNetSettleEntry :=
  match lookup scope.positionKey supply, lookup scope.positionKey debt with
  | some s, some d => ok ⟨key, amount, ⟨s⟩, ⟨d⟩⟩
  | _, _ => fail .panic

/-- Commit one market snapshot and the corresponding account position maps.
This projected write order matches pool commit followed by controller finalization. -/
def commitAccountMarket (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (env : EnvState) (supply debt : PositionMap) (snapshot : types.pool.MarketStateSnapshot) :
    Result EnvState := do
  let afterPool ← storageSetOn env scope.pool marketCodec key snapshot
  let afterSupply ← writeSide afterPool scope.controller "SupplyPositions" scope.account supply
  writeSide afterSupply scope.controller "BorrowPositions" scope.account debt

/-- Pool commit followed by the controller's supply-only finalizer branch. -/
def commitSupplyMarket (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (env : EnvState) (supply : PositionMap)
    (snapshot : types.pool.MarketStateSnapshot) : Result EnvState := do
  let afterPool ← storageSetOn env scope.pool marketCodec key snapshot
  writeSide afterPool scope.controller "SupplyPositions" scope.account supply

/-- Pool commit followed by the controller's debt-only finalizer branch. -/
def commitDebtMarket (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (env : EnvState) (debt : PositionMap)
    (snapshot : types.pool.MarketStateSnapshot) : Result EnvState := do
  let afterPool ← storageSetOn env scope.pool marketCodec key snapshot
  writeSide afterPool scope.controller "BorrowPositions" scope.account debt

/-- The accounting and storage projection of the successful same-market strategy branch,
with an empty route, no close withdrawal, and successful controller gates. -/
def settleFromStorage (scope : SettlementScope) (template : market_cache.Cache)
    (amount : Std.I128) (env : EnvState) :
    Result (types.pool.PoolNetSettleResult × EnvState) := do
  let (supply, debt, snapshot) ← readSettlement scope template.hub_asset env
  let entry ← settlementEntry scope template.hub_asset amount supply debt
  let (result, market) ← netSettleWithLoad () entry (ok (loadMarket template snapshot))
  let next ← commitAccountMarket scope entry.hub_asset env
    (replacePosition scope.positionKey result.supply_position.scaled_amount supply)
    (replacePosition scope.positionKey result.debt_position.scaled_amount debt) market
  ok (result, next)

/-- Any successful projected account-and-market commit is visible on the next
read, including deletion of either empty controller position map. -/
theorem readSettlement_after_commit (scope : SettlementScope) (key : types.pool.HubAssetKey)
    {env next : EnvState} {supply debt : PositionMap} {snapshot : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hFits : snapshot.hub_asset.asset < 2^64)
    (hCommit : commitAccountMarket scope key env supply debt snapshot = ok next) :
    readSettlement scope key next = ok (supply, debt, snapshot) := by
  unfold commitAccountMarket at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (marketCodec_roundtrip snapshot hFits)
  have hSupplyRead := readSide_after_write hSupply
  have hDebtRead := readSide_after_write hDebt
  have hPoolSupply := writeSide_frame hSupply (contract := scope.pool) (codec := marketCodec)
    (key := key) (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolDebt := writeSide_frame hDebt (contract := scope.pool) (codec := marketCodec)
    (key := key) (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSupplyDebt := writeSide_frame hDebt (codec := sideCodec "SupplyPositions")
    (contract := scope.controller) (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [sideCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠ "BorrowPositions".toByteArray) hKey)
  have hSupplyNext : readSide next scope.controller "SupplyPositions" scope.account = ok supply := by
    unfold readSide at hSupplyRead ⊢
    rw [hSupplyDebt, hSupplyRead]
  unfold readSettlement
  rw [hSupplyNext, bind_ok, hDebtRead, bind_ok, hPoolDebt, hPoolSupply, hPoolRead, bind_ok]

private theorem loadMarket_after_settlement (c : market_cache.Cache)
    (snapshot : types.pool.MarketStateSnapshot)
    (hTime : c.last_timestamp = c.current_timestamp) :
    loadMarket c (snapOf (netSettleCache c snapshot)) = netSettleCache c snapshot := by
  cases c
  simp_all [loadMarket, snapOf, netSettleCache]

/-- Projected collateral-side write order for credit-mode liquidation: pool fee
reclassification, debtor position update, then receiver position update. -/
def commitCreditCollateral (scope : SettlementScope) (receiver : Std.U64)
    (key : types.pool.HubAssetKey) (env : EnvState)
    (debtorSupply receiverSupply : PositionMap)
    (snapshot : types.pool.MarketStateSnapshot) : Result EnvState := do
  let afterPool ← storageSetOn env scope.pool marketCodec key snapshot
  let afterDebtor ← writeSide afterPool scope.controller "SupplyPositions" scope.account debtorSupply
  writeSide afterDebtor scope.controller "SupplyPositions" receiver receiverSupply

def readCreditCollateral (scope : SettlementScope) (receiver : Std.U64)
    (key : types.pool.HubAssetKey) (env : EnvState) :
    Result (PositionMap × PositionMap × types.pool.MarketStateSnapshot) := do
  let debtorSupply ← readSide env scope.controller "SupplyPositions" scope.account
  let receiverSupply ← readSide env scope.controller "SupplyPositions" receiver
  let market ← readAt env scope.pool marketCodec key
  match market with
  | some value => ok (debtorSupply, receiverSupply, value)
  | none => fail .panic

private theorem sideCodec_key_injective (side : String) {a b : Std.U64}
    (h : (sideCodec side).encodeKey a = (sideCodec side).encodeKey b) : a = b := by
  simp only [sideCodec, StorageCodecs.taggedKey, RuntimeVal.vector.injEq,
    List.cons.injEq, RuntimeVal.u64.injEq] at h
  cases a with
  | mk av =>
    cases b with
    | mk bv =>
      simp_all

private theorem readSide_after_pool_write {before after : EnvState}
    (controller pool : Auth.ContractId) (side : String) (account : Std.U64)
    (key : types.pool.HubAssetKey) (snapshot : types.pool.MarketStateSnapshot)
    (hContracts : controller ≠ pool)
    (hWrite : storageSetOn before pool marketCodec key snapshot = ok after) :
    readSide after controller side account = readSide before controller side account := by
  unfold readSide
  rw [readAt_frame (storageSetOn_preserves_ctx hWrite)
    (storageSetOn_preserves_other_slots hWrite _ (by
      intro h
      exact hContracts (congrArg Storage.Slot.contract h)))]

private theorem readSide_after_other_account_write {before after : EnvState}
    (controller : Auth.ContractId) (side : String) (written readAccount : Std.U64)
    (positions : PositionMap) (hAccounts : written ≠ readAccount)
    (hWrite : writeSide before controller side written positions = ok after) :
    readSide after controller side readAccount =
      readSide before controller side readAccount := by
  unfold readSide
  rw [writeSide_frame hWrite (contract := controller) (codec := sideCodec side)
    (key := readAccount) (by
      intro h
      exact hAccounts (sideCodec_key_injective side (congrArg Storage.Slot.key h)).symm)]

private theorem readSide_after_other_side_write {before after : EnvState}
    (controller : Auth.ContractId) (written readAccount : Std.U64)
    (positions : PositionMap) (readSupply : Bool)
    (hWrite : writeSide before controller
      (if readSupply then "BorrowPositions" else "SupplyPositions") written positions = ok after) :
    readSide after controller
      (if readSupply then "SupplyPositions" else "BorrowPositions") readAccount =
      readSide before controller
      (if readSupply then "SupplyPositions" else "BorrowPositions") readAccount := by
  unfold readSide
  rw [writeSide_frame hWrite (contract := controller)
    (codec := sideCodec (if readSupply then "SupplyPositions" else "BorrowPositions"))
    (key := readAccount) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      cases readSupply
      · simp [sideCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "BorrowPositions".toByteArray ≠
          "SupplyPositions".toByteArray) hKey.1
      · simp [sideCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey.1)]

/-- After a supply-only finalizer, the next call reads the new supply map and
the previously stored debt map. -/
theorem readSettlement_after_supply_commit (scope : SettlementScope)
    (key : types.pool.HubAssetKey) {env next : EnvState}
    {supply oldDebt : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hFits : snapshot.hub_asset.asset < 2^64)
    (hOldDebt : readSide env scope.controller "BorrowPositions" scope.account = ok oldDebt)
    (hCommit : commitSupplyMarket scope key env supply snapshot = ok next) :
    readSettlement scope key next = ok (supply, oldDebt, snapshot) := by
  unfold commitSupplyMarket at hCommit
  obtain ⟨afterPool, hPool, hSupply⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (marketCodec_roundtrip snapshot hFits)
  have hSupplyRead := readSide_after_write hSupply
  have hDebtPool := readSide_after_pool_write scope.controller scope.pool
    "BorrowPositions" scope.account key snapshot hContracts hPool
  have hDebtSupply := readSide_after_other_side_write scope.controller
    scope.account scope.account supply false hSupply
  simp only [Bool.false_eq_true, ↓reduceIte] at hDebtSupply
  have hPoolSupply := writeSide_frame hSupply (contract := scope.pool)
    (codec := marketCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  unfold readSettlement
  rw [hSupplyRead, bind_ok, hDebtSupply, hDebtPool, hOldDebt, bind_ok,
    hPoolSupply, hPoolRead, bind_ok]

/-- After a debt-only finalizer, the next call reads the new debt map and the
previously stored supply map. -/
theorem readSettlement_after_debt_commit (scope : SettlementScope)
    (key : types.pool.HubAssetKey) {env next : EnvState}
    {oldSupply debt : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hFits : snapshot.hub_asset.asset < 2^64)
    (hOldSupply : readSide env scope.controller "SupplyPositions" scope.account = ok oldSupply)
    (hCommit : commitDebtMarket scope key env debt snapshot = ok next) :
    readSettlement scope key next = ok (oldSupply, debt, snapshot) := by
  unfold commitDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hDebt⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (marketCodec_roundtrip snapshot hFits)
  have hDebtRead := readSide_after_write hDebt
  have hSupplyPool := readSide_after_pool_write scope.controller scope.pool
    "SupplyPositions" scope.account key snapshot hContracts hPool
  have hSupplyDebt := readSide_after_other_side_write scope.controller
    scope.account scope.account debt true hDebt
  simp at hSupplyDebt
  have hPoolDebt := writeSide_frame hDebt (contract := scope.pool)
    (codec := marketCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  unfold readSettlement
  rw [hSupplyDebt, hSupplyPool, hOldSupply, bind_ok, hDebtRead, bind_ok,
    hPoolDebt, hPoolRead, bind_ok]

/-- Committing one account's two maps leaves both maps of every other account
unchanged. This is the frame needed to keep a complete account book in sync. -/
theorem other_account_reads_after_commit (scope : SettlementScope)
    (key : types.pool.HubAssetKey) (other : Std.U64)
    {env next : EnvState} {supply debt : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ other)
    (hCommit : commitAccountMarket scope key env supply debt snapshot = ok next) :
    readSide next scope.controller "SupplyPositions" other =
      readSide env scope.controller "SupplyPositions" other ∧
    readSide next scope.controller "BorrowPositions" other =
      readSide env scope.controller "BorrowPositions" other := by
  unfold commitAccountMarket at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  constructor
  · calc
      readSide next scope.controller "SupplyPositions" other =
          readSide afterSupply scope.controller "SupplyPositions" other :=
            readSide_after_other_side_write scope.controller scope.account other debt true hDebt
      _ = readSide afterPool scope.controller "SupplyPositions" other :=
            readSide_after_other_account_write scope.controller "SupplyPositions"
              scope.account other supply hAccounts hSupply
      _ = readSide env scope.controller "SupplyPositions" other :=
            readSide_after_pool_write scope.controller scope.pool "SupplyPositions" other
              key snapshot hContracts hPool
  · calc
      readSide next scope.controller "BorrowPositions" other =
          readSide afterSupply scope.controller "BorrowPositions" other :=
            readSide_after_other_account_write scope.controller "BorrowPositions"
              scope.account other debt hAccounts hDebt
      _ = readSide afterPool scope.controller "BorrowPositions" other :=
            readSide_after_other_side_write scope.controller scope.account other supply false hSupply
      _ = readSide env scope.controller "BorrowPositions" other :=
            readSide_after_pool_write scope.controller scope.pool "BorrowPositions" other
              key snapshot hContracts hPool

private theorem credit_commit_other_reads (scope : SettlementScope) (receiver other : Std.U64)
    (key : types.pool.HubAssetKey) {env next : EnvState}
    {debtorSupply receiverSupply : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hDebtorOther : scope.account ≠ other) (hReceiverOther : receiver ≠ other)
    (hCommit : commitCreditCollateral scope receiver key env debtorSupply receiverSupply snapshot = ok next) :
    readSide next scope.controller "SupplyPositions" other =
      readSide env scope.controller "SupplyPositions" other ∧
    readSide next scope.controller "BorrowPositions" other =
      readSide env scope.controller "BorrowPositions" other := by
  unfold commitCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtor, hReceiver⟩ := result_bind_ok hCommit
  constructor
  · calc
      readSide next scope.controller "SupplyPositions" other =
          readSide afterDebtor scope.controller "SupplyPositions" other :=
            readSide_after_other_account_write scope.controller "SupplyPositions"
              receiver other receiverSupply hReceiverOther hReceiver
      _ = readSide afterPool scope.controller "SupplyPositions" other :=
            readSide_after_other_account_write scope.controller "SupplyPositions"
              scope.account other debtorSupply hDebtorOther hDebtor
      _ = readSide env scope.controller "SupplyPositions" other :=
            readSide_after_pool_write scope.controller scope.pool "SupplyPositions" other
              key snapshot hContracts hPool
  · calc
      readSide next scope.controller "BorrowPositions" other =
          readSide afterDebtor scope.controller "BorrowPositions" other := by
            simpa using readSide_after_other_side_write scope.controller receiver other
              receiverSupply false hReceiver
      _ = readSide afterPool scope.controller "BorrowPositions" other := by
            simpa using readSide_after_other_side_write scope.controller scope.account other
              debtorSupply false hDebtor
      _ = readSide env scope.controller "BorrowPositions" other :=
            readSide_after_pool_write scope.controller scope.pool "BorrowPositions" other
              key snapshot hContracts hPool

private theorem credit_commit_debt_frame (scope : SettlementScope) (receiver account : Std.U64)
    (key : types.pool.HubAssetKey) {env next : EnvState}
    {debtorSupply receiverSupply : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitCreditCollateral scope receiver key env debtorSupply receiverSupply snapshot = ok next) :
    readSide next scope.controller "BorrowPositions" account =
      readSide env scope.controller "BorrowPositions" account := by
  unfold commitCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtor, hReceiver⟩ := result_bind_ok hCommit
  calc
    readSide next scope.controller "BorrowPositions" account =
        readSide afterDebtor scope.controller "BorrowPositions" account := by
          simpa using readSide_after_other_side_write scope.controller receiver account
            receiverSupply false hReceiver
    _ = readSide afterPool scope.controller "BorrowPositions" account := by
          simpa using readSide_after_other_side_write scope.controller scope.account account
            debtorSupply false hDebtor
    _ = readSide env scope.controller "BorrowPositions" account :=
          readSide_after_pool_write scope.controller scope.pool "BorrowPositions" account
            key snapshot hContracts hPool

def projectedShare (key : RuntimeVal) (positions : PositionMap) : Int :=
  ((lookup key positions).getD 0#i128).val

private theorem projectedShare_replaced (key : RuntimeVal) (shares : Std.I128)
    (positions : PositionMap) :
    projectedShare key (replacePosition key shares positions) = shares.val := by
  by_cases hz : shares = 0#i128
  · simp [projectedShare, lookup_replaced, hz]
  · simp [projectedShare, lookup_replaced, hz]

theorem projectedShare_rawSupply_replaced (key : RuntimeVal)
    (raw : RawSupplyPosition) (positions : RawSupplyMap) :
    projectedShare key (projectRawSupply (replaceRawSupply key raw positions)) =
      raw.scaledAmount.val := by
  rw [projectRawSupply_replace]
  exact projectedShare_replaced key raw.scaledAmount (projectRawSupply positions)

theorem projectedShare_rawDebt_replaced (key : RuntimeVal)
    (raw : RawDebtPosition) (positions : RawDebtMap) :
    projectedShare key (projectRawDebt (replaceRawDebt key raw positions)) =
      raw.scaledAmount.val := by
  rw [projectRawDebt_replace]
  exact projectedShare_replaced key raw.scaledAmount (projectRawDebt positions)

/-- Production-shaped controller and pool read. Account map values retain
their full contracttype records until the accounting projection is applied. -/
def readRawSettlement (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (env : EnvState) :
    Result (RawSupplyMap × RawDebtMap × types.pool.MarketStateSnapshot) := do
  let supply ← readRawSupply env scope.controller scope.account
  let debt ← readRawDebt env scope.controller scope.account
  let market ← readAt env scope.pool marketCodec key
  match market with
  | some value => ok (supply, debt, value)
  | none => fail .panic

/-- Pool snapshot and both full controller maps, in production finalization order. -/
def commitRawAccountMarket (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (env : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (snapshot : types.pool.MarketStateSnapshot) : Result EnvState := do
  let afterPool ← storageSetOn env scope.pool marketCodec key snapshot
  let afterSupply ← writeRawSupply afterPool scope.controller scope.account supply
  writeRawDebt afterSupply scope.controller scope.account debt

private theorem rawSupplyWrite_frame {env next : EnvState} {controller : Auth.ContractId}
    {account : Std.U64} {positions : RawSupplyMap}
    (h : writeRawSupply env controller account positions = ok next)
    {K V E : Type} {contract : Auth.ContractId}
    {otherCodec : Storage.Codec K RuntimeVal V RuntimeVal E} {key : K}
    (hNe : (⟨contract, .persistent, otherCodec.encodeKey key⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨controller, .persistent, rawSupplyCodec.encodeKey account⟩) :
    readAt next contract otherCodec key = readAt env contract otherCodec key := by
  cases positions with
  | nil =>
    exact readAt_frame (storageRemoveOn_preserves_ctx h)
      (storageRemoveOn_preserves_other_slots h _ hNe)
  | cons head tail =>
    exact readAt_frame (storageSetOn_preserves_ctx h)
      (storageSetOn_preserves_other_slots h _ hNe)

private theorem rawDebtWrite_frame {env next : EnvState} {controller : Auth.ContractId}
    {account : Std.U64} {positions : RawDebtMap}
    (h : writeRawDebt env controller account positions = ok next)
    {K V E : Type} {contract : Auth.ContractId}
    {otherCodec : Storage.Codec K RuntimeVal V RuntimeVal E} {key : K}
    (hNe : (⟨contract, .persistent, otherCodec.encodeKey key⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨controller, .persistent, rawDebtCodec.encodeKey account⟩) :
    readAt next contract otherCodec key = readAt env contract otherCodec key := by
  cases positions with
  | nil =>
    exact readAt_frame (storageRemoveOn_preserves_ctx h)
      (storageRemoveOn_preserves_other_slots h _ hNe)
  | cons head tail =>
    exact readAt_frame (storageSetOn_preserves_ctx h)
      (storageSetOn_preserves_other_slots h _ hNe)

theorem readRawSettlement_after_commit (scope : SettlementScope)
    (key : types.pool.HubAssetKey) {env next : EnvState}
    {supply : RawSupplyMap} {debt : RawDebtMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hFits : snapshot.hub_asset.asset < 2^64)
    (hCommit : commitRawAccountMarket scope key env supply debt snapshot = ok next) :
    readRawSettlement scope key next = ok (supply, debt, snapshot) := by
  unfold commitRawAccountMarket at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (marketCodec_roundtrip snapshot hFits)
  have hSupplyRead := readRawSupply_after_write hSupply
  have hDebtRead := readRawDebt_after_write hDebt
  have hPoolSupply := rawSupplyWrite_frame hSupply
    (contract := scope.pool) (otherCodec := marketCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolDebt := rawDebtWrite_frame hDebt
    (contract := scope.pool) (otherCodec := marketCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSupplyDebt := rawDebtWrite_frame hDebt
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠ "BorrowPositions".toByteArray) hKey)
  have hSupplyNext : readRawSupply next scope.controller scope.account = ok supply := by
    unfold readRawSupply at hSupplyRead ⊢
    rw [hSupplyDebt, hSupplyRead]
  unfold readRawSettlement
  rw [hSupplyNext, bind_ok, hDebtRead, bind_ok, hPoolDebt, hPoolSupply,
      hPoolRead, bind_ok]

/-- A second call reads the first committed raw maps and pool totals; after
its own commit, a third call reads the second values. -/
theorem chained_raw_commits_visible (scope : SettlementScope)
    (key : types.pool.HubAssetKey) {start middle finish : EnvState}
    {supply₁ supply₂ : RawSupplyMap} {debt₁ debt₂ : RawDebtMap}
    {snapshot₁ snapshot₂ : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hFits₁ : snapshot₁.hub_asset.asset < 2^64)
    (hFits₂ : snapshot₂.hub_asset.asset < 2^64)
    (hFirst : commitRawAccountMarket scope key start supply₁ debt₁ snapshot₁ = ok middle)
    (hSecond : commitRawAccountMarket scope key middle supply₂ debt₂ snapshot₂ = ok finish) :
    readRawSettlement scope key middle = ok (supply₁, debt₁, snapshot₁) ∧
    readRawSettlement scope key finish = ok (supply₂, debt₂, snapshot₂) := by
  exact ⟨readRawSettlement_after_commit scope key hContracts hFits₁ hFirst,
    readRawSettlement_after_commit scope key hContracts hFits₂ hSecond⟩

/-- Full production-shaped controller and pool storage boundary. The asset is
represented as a host runtime address value, and the pool stores only raw totals. -/
def readProductionSettlement (scope : SettlementScope) (key : ProductionMarketKey)
    (env : EnvState) : Result (RawSupplyMap × RawDebtMap × types.pool.PoolStateRaw) := do
  let supply ← readRawSupply env scope.controller scope.account
  let debt ← readRawDebt env scope.controller scope.account
  let market ← readAt env scope.pool productionPoolStateCodec key
  match market with
  | some value => ok (supply, debt, value)
  | none => fail .panic

private theorem readProductionSettlement_side_reads (scope : SettlementScope)
    (key : ProductionMarketKey) (env : EnvState)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw)
    (hRead : readProductionSettlement scope key env = ok (supply, debt, state)) :
    readRawSupply env scope.controller scope.account = ok supply ∧
    readRawDebt env scope.controller scope.account = ok debt ∧
    readAt env scope.pool productionPoolStateCodec key = ok (some state) := by
  unfold readProductionSettlement at hRead
  obtain ⟨readSupply, hSupply, hRead⟩ := result_bind_ok hRead
  obtain ⟨readDebt, hDebt, hRead⟩ := result_bind_ok hRead
  obtain ⟨readMarket, hMarket, hRead⟩ := result_bind_ok hRead
  cases readMarket with
  | none => simp [Result.fail_eq_vis] at hRead
  | some market =>
    simp only [ok.injEq, Prod.mk.injEq] at hRead
    obtain ⟨rfl, rfl, rfl⟩ := hRead
    exact ⟨hSupply, hDebt, hMarket⟩

def commitProductionSettlement (scope : SettlementScope) (key : ProductionMarketKey)
    (env : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw) : Result EnvState := do
  let afterPool ← storageSetOn env scope.pool productionPoolStateCodec key state
  let afterSupply ← writeRawSupply afterPool scope.controller scope.account supply
  writeRawDebt afterSupply scope.controller scope.account debt

/-- Pool and controller storage commits for a same-market net settlement do
not debit or credit any SAC token balance. -/
theorem commitProductionSettlement_preserves_sacBal
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw) (tokenId : Auth.ContractId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    ∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  unfold commitProductionSettlement at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  intro owner
  rw [writeRawDebt_preserves_sacBal afterSupply next scope.controller tokenId
      scope.account debt hTokenController hDebt owner,
    writeRawSupply_preserves_sacBal afterPool afterSupply scope.controller tokenId
      scope.account supply hTokenController hSupply owner,
    storageSetOn_preserves_sacBal hTokenPool hPool owner]

/-- Production finalizer branches for ordinary one-side position mutations. -/
def commitProductionSupplyMarket (scope : SettlementScope)
    (key : ProductionMarketKey) (env : EnvState)
    (supply : RawSupplyMap) (state : types.pool.PoolStateRaw) : Result EnvState := do
  let afterPool ← storageSetOn env scope.pool productionPoolStateCodec key state
  writeRawSupply afterPool scope.controller scope.account supply

def commitProductionDebtMarket (scope : SettlementScope)
    (key : ProductionMarketKey) (env : EnvState)
    (debt : RawDebtMap) (state : types.pool.PoolStateRaw) : Result EnvState := do
  let afterPool ← storageSetOn env scope.pool productionPoolStateCodec key state
  writeRawDebt afterPool scope.controller scope.account debt

/-- The pool state and controller debt-map writes in a debt-only finalizer
never move SAC tokens. Any accepted repayment receipt belongs to the
preceding token-transfer step. -/
theorem commitProductionDebtMarket_preserves_sacBal
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next : EnvState) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw) (tokenId : Auth.ContractId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hCommit : commitProductionDebtMarket scope key env debt state = ok next) :
    ∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  unfold commitProductionDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hDebt⟩ := result_bind_ok hCommit
  intro owner
  rw [writeRawDebt_preserves_sacBal afterPool next scope.controller tokenId
      scope.account debt hTokenController hDebt owner,
    storageSetOn_preserves_sacBal hTokenPool hPool owner]

/-- After a successful production-shaped commit, all three raw values are
fresh reads from their distinct persistent storage slots. -/
theorem readProductionSettlement_after_commit (scope : SettlementScope)
    (key : ProductionMarketKey) {env next : EnvState}
    {supply : RawSupplyMap} {debt : RawDebtMap} {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    readProductionSettlement scope key next = ok (supply, debt, state) := by
  unfold commitProductionSettlement at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (productionPoolStateCodec_roundtrip state)
  have hSupplyRead := readRawSupply_after_write hSupply
  have hDebtRead := readRawDebt_after_write hDebt
  have hPoolSupply := rawSupplyWrite_frame hSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolDebt := rawDebtWrite_frame hDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSupplyDebt := rawDebtWrite_frame hDebt
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠ "BorrowPositions".toByteArray) hKey)
  have hSupplyNext : readRawSupply next scope.controller scope.account = ok supply := by
    unfold readRawSupply at hSupplyRead ⊢
    rw [hSupplyDebt, hSupplyRead]
  unfold readProductionSettlement
  rw [hSupplyNext, bind_ok, hDebtRead, bind_ok, hPoolDebt, hPoolSupply,
      hPoolRead, bind_ok]

/-- Supply-only finalization exposes the new full supply map and pool state
while preserving the previously stored debt map. -/
theorem readProductionSettlement_after_supply_commit (scope : SettlementScope)
    (key : ProductionMarketKey) {env next : EnvState}
    {supply : RawSupplyMap} {oldDebt : RawDebtMap}
    {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hOldDebt : readRawDebt env scope.controller scope.account = ok oldDebt)
    (hCommit : commitProductionSupplyMarket scope key env supply state = ok next) :
    readProductionSettlement scope key next = ok (supply, oldDebt, state) := by
  unfold commitProductionSupplyMarket at hCommit
  obtain ⟨afterPool, hPool, hSupply⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (productionPoolStateCodec_roundtrip state)
  have hSupplyRead := readRawSupply_after_write hSupply
  have hPoolSupply := rawSupplyWrite_frame hSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key) (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtSupply := rawSupplyWrite_frame hSupply
    (contract := scope.controller) (otherCodec := rawDebtCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey)
  have hDebtPool : readRawDebt afterPool scope.controller scope.account =
      readRawDebt env scope.controller scope.account := by
    unfold readRawDebt
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  have hDebtNext : readRawDebt next scope.controller scope.account = ok oldDebt := by
    have hFrame : readRawDebt next scope.controller scope.account =
        readRawDebt afterPool scope.controller scope.account := by
      unfold readRawDebt
      rw [hDebtSupply]
    exact hFrame.trans (hDebtPool.trans hOldDebt)
  unfold readProductionSettlement
  rw [hSupplyRead, bind_ok, hDebtNext, bind_ok, hPoolSupply, hPoolRead, bind_ok]

/-- Debt-only finalization exposes the new full debt map and pool state
while preserving the previously stored supply map. -/
theorem readProductionSettlement_after_debt_commit (scope : SettlementScope)
    (key : ProductionMarketKey) {env next : EnvState}
    {oldSupply : RawSupplyMap} {debt : RawDebtMap}
    {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hOldSupply : readRawSupply env scope.controller scope.account = ok oldSupply)
    (hCommit : commitProductionDebtMarket scope key env debt state = ok next) :
    readProductionSettlement scope key next = ok (oldSupply, debt, state) := by
  unfold commitProductionDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hDebt⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (productionPoolStateCodec_roundtrip state)
  have hDebtRead := readRawDebt_after_write hDebt
  have hPoolDebt := rawDebtWrite_frame hDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key) (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSupplyDebt := rawDebtWrite_frame hDebt
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey)
  have hSupplyPool : readRawSupply afterPool scope.controller scope.account =
      readRawSupply env scope.controller scope.account := by
    unfold readRawSupply
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  have hSupplyNext : readRawSupply next scope.controller scope.account = ok oldSupply := by
    have hFrame : readRawSupply next scope.controller scope.account =
        readRawSupply afterPool scope.controller scope.account := by
      unfold readRawSupply
      rw [hSupplyDebt]
    exact hFrame.trans (hSupplyPool.trans hOldSupply)
  unfold readProductionSettlement
  rw [hSupplyNext, bind_ok, hDebtRead, bind_ok, hPoolDebt, hPoolRead, bind_ok]

private theorem rawSupplyCodec_key_injective {a b : Std.U64}
    (h : rawSupplyCodec.encodeKey a = rawSupplyCodec.encodeKey b) : a = b := by
  simp only [rawSupplyCodec, StorageCodecs.taggedKey, RuntimeVal.vector.injEq,
    List.cons.injEq, RuntimeVal.u64.injEq] at h
  cases a with
  | mk av =>
    cases b with
    | mk bv => simp_all

private theorem rawDebtCodec_key_injective {a b : Std.U64}
    (h : rawDebtCodec.encodeKey a = rawDebtCodec.encodeKey b) : a = b := by
  simp only [rawDebtCodec, StorageCodecs.taggedKey, RuntimeVal.vector.injEq,
    List.cons.injEq, RuntimeVal.u64.injEq] at h
  cases a with
  | mk av =>
    cases b with
    | mk bv => simp_all

private theorem other_raw_account_reads_after_supply_commit
    (scope : SettlementScope) (key : ProductionMarketKey)
    (other : Std.U64) {env next : EnvState}
    {supply : RawSupplyMap} {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hOther : scope.account ≠ other)
    (hCommit : commitProductionSupplyMarket scope key env supply state = ok next) :
    readRawSupply next scope.controller other = readRawSupply env scope.controller other ∧
    readRawDebt next scope.controller other = readRawDebt env scope.controller other := by
  unfold commitProductionSupplyMarket at hCommit
  obtain ⟨afterPool, hPool, hSupply⟩ := result_bind_ok hCommit
  have hSupplyFrame : readRawSupply next scope.controller other =
      readRawSupply afterPool scope.controller other := by
    unfold readRawSupply
    rw [rawSupplyWrite_frame hSupply (contract := scope.controller)
      (otherCodec := rawSupplyCodec) (key := other) (by
        intro h
        exact hOther (rawSupplyCodec_key_injective
          (congrArg Storage.Slot.key h)).symm)]
  have hDebtFrame : readRawDebt next scope.controller other =
      readRawDebt afterPool scope.controller other := by
    unfold readRawDebt
    rw [rawSupplyWrite_frame hSupply (contract := scope.controller)
      (otherCodec := rawDebtCodec) (key := other) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "BorrowPositions".toByteArray ≠
          "SupplyPositions".toByteArray) hKey.1)]
  have hPoolSupply : readRawSupply afterPool scope.controller other =
      readRawSupply env scope.controller other := by
    unfold readRawSupply
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  have hPoolDebt : readRawDebt afterPool scope.controller other =
      readRawDebt env scope.controller other := by
    unfold readRawDebt
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  exact ⟨hSupplyFrame.trans hPoolSupply, hDebtFrame.trans hPoolDebt⟩

private theorem other_raw_account_reads_after_debt_commit
    (scope : SettlementScope) (key : ProductionMarketKey)
    (other : Std.U64) {env next : EnvState}
    {debt : RawDebtMap} {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hOther : scope.account ≠ other)
    (hCommit : commitProductionDebtMarket scope key env debt state = ok next) :
    readRawSupply next scope.controller other = readRawSupply env scope.controller other ∧
    readRawDebt next scope.controller other = readRawDebt env scope.controller other := by
  unfold commitProductionDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hDebt⟩ := result_bind_ok hCommit
  have hSupplyFrame : readRawSupply next scope.controller other =
      readRawSupply afterPool scope.controller other := by
    unfold readRawSupply
    rw [rawDebtWrite_frame hDebt (contract := scope.controller)
      (otherCodec := rawSupplyCodec) (key := other) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey.1)]
  have hDebtFrame : readRawDebt next scope.controller other =
      readRawDebt afterPool scope.controller other := by
    unfold readRawDebt
    rw [rawDebtWrite_frame hDebt (contract := scope.controller)
      (otherCodec := rawDebtCodec) (key := other) (by
        intro h
        exact hOther (rawDebtCodec_key_injective
          (congrArg Storage.Slot.key h)).symm)]
  have hPoolSupply : readRawSupply afterPool scope.controller other =
      readRawSupply env scope.controller other := by
    unfold readRawSupply
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  have hPoolDebt : readRawDebt afterPool scope.controller other =
      readRawDebt env scope.controller other := by
    unfold readRawDebt
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  exact ⟨hSupplyFrame.trans hPoolSupply, hDebtFrame.trans hPoolDebt⟩

theorem chained_production_commits_visible (scope : SettlementScope)
    (key : ProductionMarketKey) {start middle finish : EnvState}
    {supply₁ supply₂ : RawSupplyMap} {debt₁ debt₂ : RawDebtMap}
    {state₁ state₂ : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hFirst : commitProductionSettlement scope key start supply₁ debt₁ state₁ = ok middle)
    (hSecond : commitProductionSettlement scope key middle supply₂ debt₂ state₂ = ok finish) :
    readProductionSettlement scope key middle = ok (supply₁, debt₁, state₁) ∧
    readProductionSettlement scope key finish = ok (supply₂, debt₂, state₂) := by
  exact ⟨readProductionSettlement_after_commit scope key hContracts hFirst,
    readProductionSettlement_after_commit scope key hContracts hSecond⟩

/-- Full-map reads for another account are unchanged by a successful
production-shaped settlement, including empty-map removal. -/
theorem other_raw_account_reads_after_production_commit (scope : SettlementScope)
    (key : ProductionMarketKey) (other : Std.U64) {env next : EnvState}
    {supply : RawSupplyMap} {debt : RawDebtMap} {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hOther : scope.account ≠ other)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    readRawSupply next scope.controller other = readRawSupply env scope.controller other ∧
    readRawDebt next scope.controller other = readRawDebt env scope.controller other := by
  unfold commitProductionSettlement at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hPoolSupply : readRawSupply afterPool scope.controller other =
      readRawSupply env scope.controller other := by
    unfold readRawSupply
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  have hPoolDebt : readRawDebt afterPool scope.controller other =
      readRawDebt env scope.controller other := by
    unfold readRawDebt
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  have hSupplyOther : readRawSupply afterSupply scope.controller other =
      readRawSupply afterPool scope.controller other := by
    unfold readRawSupply
    rw [rawSupplyWrite_frame hSupply (contract := scope.controller)
      (otherCodec := rawSupplyCodec) (key := other) (by
        intro h
        exact hOther (rawSupplyCodec_key_injective (congrArg Storage.Slot.key h)).symm)]
  have hDebtOther : readRawDebt next scope.controller other =
      readRawDebt afterSupply scope.controller other := by
    unfold readRawDebt
    rw [rawDebtWrite_frame hDebt (contract := scope.controller)
      (otherCodec := rawDebtCodec) (key := other) (by
        intro h
        exact hOther (rawDebtCodec_key_injective (congrArg Storage.Slot.key h)).symm)]
  have hDebtSupply : readRawSupply next scope.controller other =
      readRawSupply afterSupply scope.controller other := by
    unfold readRawSupply
    rw [rawDebtWrite_frame hDebt (contract := scope.controller)
      (otherCodec := rawSupplyCodec) (key := other) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey.1)]
  have hSupplyDebt : readRawDebt afterSupply scope.controller other =
      readRawDebt afterPool scope.controller other := by
    unfold readRawDebt
    rw [rawSupplyWrite_frame hSupply (contract := scope.controller)
      (otherCodec := rawDebtCodec) (key := other) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "BorrowPositions".toByteArray ≠
          "SupplyPositions".toByteArray) hKey.1)]
  exact ⟨hDebtSupply.trans (hSupplyOther.trans hPoolSupply),
    hDebtOther.trans (hSupplyDebt.trans hPoolDebt)⟩

/-- Transfer liquidation's financial-slot order when repayment and seizure
target the same market: the repayment pool snapshot is committed first;
seizure overwrites that snapshot; finalization then writes both debtor maps.
The account remains in controller memory between the two pool calls. -/
def commitProductionTransferLiquidationSameMarket (scope : SettlementScope)
    (key : ProductionMarketKey) (env : EnvState)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap) : Result EnvState := do
  let afterRepay ← storageSetOn env scope.pool productionPoolStateCodec key repayState
  commitProductionSettlement scope key afterRepay debtorSupply debtorDebt seizeState

/-- Immediately after repayment, the next pool call sees the repaid market
totals while controller storage still contains the original position maps. -/
theorem readProductionTransferLiquidation_after_repay
    (scope : SettlementScope) (key : ProductionMarketKey)
    {env afterRepay : EnvState} {repayState : types.pool.PoolStateRaw}
    {oldSupply : RawSupplyMap} {oldDebt : RawDebtMap}
    (hContracts : scope.controller ≠ scope.pool)
    (hSupply : readRawSupply env scope.controller scope.account = ok oldSupply)
    (hDebt : readRawDebt env scope.controller scope.account = ok oldDebt)
    (hRepay : storageSetOn env scope.pool productionPoolStateCodec key repayState =
      ok afterRepay) :
    readProductionSettlement scope key afterRepay =
      ok (oldSupply, oldDebt, repayState) := by
  have hPool := readAt_after_set hRepay (productionPoolStateCodec_roundtrip repayState)
  have hSupplyFrame : readRawSupply afterRepay scope.controller scope.account =
      readRawSupply env scope.controller scope.account := by
    unfold readRawSupply
    rw [readAt_frame (storageSetOn_preserves_ctx hRepay)
      (storageSetOn_preserves_other_slots hRepay _ (by
        intro h; exact hContracts (congrArg Storage.Slot.contract h)))]
  have hDebtFrame : readRawDebt afterRepay scope.controller scope.account =
      readRawDebt env scope.controller scope.account := by
    unfold readRawDebt
    rw [readAt_frame (storageSetOn_preserves_ctx hRepay)
      (storageSetOn_preserves_other_slots hRepay _ (by
        intro h; exact hContracts (congrArg Storage.Slot.contract h)))]
  unfold readProductionSettlement
  rw [hSupplyFrame, hSupply, bind_ok, hDebtFrame, hDebt, bind_ok,
    hPool, bind_ok]

/-- A successful same-market transfer liquidation exposes the repayment
snapshot to the seizure call, then exposes the seizure snapshot and both final
debtor maps to the following controller call. -/
theorem readProductionTransferLiquidation_same_market_after_commit
    (scope : SettlementScope) (key : ProductionMarketKey)
    {env next : EnvState} {repayState seizeState : types.pool.PoolStateRaw}
    {oldSupply newSupply : RawSupplyMap} {oldDebt newDebt : RawDebtMap}
    (hContracts : scope.controller ≠ scope.pool)
    (hSupply : readRawSupply env scope.controller scope.account = ok oldSupply)
    (hDebt : readRawDebt env scope.controller scope.account = ok oldDebt)
    (hCommit : commitProductionTransferLiquidationSameMarket scope key env
      repayState seizeState newSupply newDebt = ok next) :
    ∃ afterRepay,
      storageSetOn env scope.pool productionPoolStateCodec key repayState = ok afterRepay ∧
      readProductionSettlement scope key afterRepay =
        ok (oldSupply, oldDebt, repayState) ∧
      readProductionSettlement scope key next =
        ok (newSupply, newDebt, seizeState) := by
  unfold commitProductionTransferLiquidationSameMarket at hCommit
  obtain ⟨afterRepay, hRepay, hFinal⟩ := result_bind_ok hCommit
  exact ⟨afterRepay, hRepay,
    readProductionTransferLiquidation_after_repay scope key hContracts hSupply hDebt hRepay,
    readProductionSettlement_after_commit scope key hContracts hFinal⟩

/-- Credit liquidation's collateral-side storage order: pool state, debtor
supply map, receiver supply map. Debt repayment is a separate market leg. -/
def commitProductionCreditCollateral (scope : SettlementScope)
    (receiver : Std.U64) (key : ProductionMarketKey) (env : EnvState)
    (debtorSupply receiverSupply : RawSupplyMap)
    (state : types.pool.PoolStateRaw) : Result EnvState := do
  let afterPool ← storageSetOn env scope.pool productionPoolStateCodec key state
  let afterDebtor ← writeRawSupply afterPool scope.controller scope.account debtorSupply
  writeRawSupply afterDebtor scope.controller receiver receiverSupply

/-- Financial persistent-slot order in the successful credit liquidation path:
debt repayment pool write, collateral fee-seizure pool write, debtor supply
and debt finalization, then receiver supply finalization. Spoke usage and
events are outside this projection. -/
def commitProductionCreditLiquidation (scope : SettlementScope)
    (receiver : Std.U64) (debtKey collateralKey : ProductionMarketKey)
    (env : EnvState) (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) :
    Result EnvState := do
  let afterDebtPool ← storageSetOn env scope.pool productionPoolStateCodec debtKey debtState
  let afterCollateralPool ← storageSetOn afterDebtPool scope.pool
    productionPoolStateCodec collateralKey collateralState
  let afterDebtorSupply ← writeRawSupply afterCollateralPool scope.controller
    scope.account debtorSupply
  let afterDebtorDebt ← writeRawDebt afterDebtorSupply scope.controller
    scope.account debtorDebt
  writeRawSupply afterDebtorDebt scope.controller receiver receiverSupply

/-- Credit liquidation also exposes the repaid pool state to its fee-seizure
call before any debtor or receiver position maps are persisted. -/
theorem readProductionCreditLiquidation_after_repay
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    {env next : EnvState} {repayState seizeState : types.pool.PoolStateRaw}
    {oldSupply newDebtorSupply newReceiverSupply : RawSupplyMap}
    {oldDebt newDebt : RawDebtMap}
    (hContracts : scope.controller ≠ scope.pool)
    (hSupply : readRawSupply env scope.controller scope.account = ok oldSupply)
    (hDebt : readRawDebt env scope.controller scope.account = ok oldDebt)
    (hCommit : commitProductionCreditLiquidation scope receiver key key env
      repayState seizeState newDebtorSupply newDebt newReceiverSupply = ok next) :
    ∃ afterRepay,
      storageSetOn env scope.pool productionPoolStateCodec key repayState = ok afterRepay ∧
      readProductionSettlement scope key afterRepay =
        ok (oldSupply, oldDebt, repayState) := by
  unfold commitProductionCreditLiquidation at hCommit
  obtain ⟨afterRepay, hRepay, _⟩ := result_bind_ok hCommit
  exact ⟨afterRepay, hRepay,
    readProductionTransferLiquidation_after_repay scope key
      hContracts hSupply hDebt hRepay⟩

def readProductionCreditCollateral (scope : SettlementScope)
    (receiver : Std.U64) (key : ProductionMarketKey) (env : EnvState) :
    Result (RawSupplyMap × RawSupplyMap × types.pool.PoolStateRaw) := do
  let debtorSupply ← readRawSupply env scope.controller scope.account
  let receiverSupply ← readRawSupply env scope.controller receiver
  let market ← readAt env scope.pool productionPoolStateCodec key
  match market with
  | some value => ok (debtorSupply, receiverSupply, value)
  | none => fail .panic

/-- After the actual financial-slot write order, the next call sees both
credit-mode supply maps, the debtor's repaid debt map, and the final collateral
pool state. This holds even when debt and collateral name the same market. -/
theorem readProductionCreditLiquidation_after_commit (scope : SettlementScope)
    (receiver : Std.U64) (debtKey collateralKey : ProductionMarketKey)
    {env next : EnvState} {debtState collateralState : types.pool.PoolStateRaw}
    {debtorSupply : RawSupplyMap} {debtorDebt : RawDebtMap}
    {receiverSupply : RawSupplyMap}
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiver)
    (hCommit : commitProductionCreditLiquidation scope receiver debtKey
      collateralKey env debtState collateralState debtorSupply debtorDebt
      receiverSupply = ok next) :
    readProductionCreditCollateral scope receiver collateralKey next =
      ok (debtorSupply, receiverSupply, collateralState) ∧
    readRawDebt next scope.controller scope.account = ok debtorDebt := by
  unfold commitProductionCreditLiquidation at hCommit
  obtain ⟨afterDebtPool, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterCollateralPool, hCollateralPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hCollateralPool
    (productionPoolStateCodec_roundtrip collateralState)
  have hDebtorSupplyRead := readRawSupply_after_write hDebtorSupply
  have hDebtorDebtRead := readRawDebt_after_write hDebtorDebt
  have hReceiverSupplyRead := readRawSupply_after_write hReceiverSupply
  have hPoolAfterDebtorSupply := rawSupplyWrite_frame hDebtorSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := collateralKey)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolAfterDebtorDebt := rawDebtWrite_frame hDebtorDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := collateralKey)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := collateralKey)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSupplyAfterDebt := rawDebtWrite_frame hDebtorDebt
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey)
  have hSupplyAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      exact hAccounts (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hDebtAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.controller) (otherCodec := rawDebtCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hDebtorSupplyNext : readRawSupply next scope.controller scope.account =
      ok debtorSupply := by
    unfold readRawSupply at hDebtorSupplyRead ⊢
    rw [hSupplyAfterReceiver, hSupplyAfterDebt, hDebtorSupplyRead]
  have hDebtorDebtNext : readRawDebt next scope.controller scope.account =
      ok debtorDebt := by
    unfold readRawDebt at hDebtorDebtRead ⊢
    rw [hDebtAfterReceiver, hDebtorDebtRead]
  have hPoolNext : readAt next scope.pool productionPoolStateCodec collateralKey =
      ok (some collateralState) := by
    rw [hPoolAfterReceiver, hPoolAfterDebtorDebt,
      hPoolAfterDebtorSupply, hPoolRead]
  constructor
  · unfold readProductionCreditCollateral
    rw [hDebtorSupplyNext, bind_ok, hReceiverSupplyRead, bind_ok,
      hPoolNext, bind_ok]
  · exact hDebtorDebtNext

/-- Pool state readback respects the exact write order. If repayment and
collateral seizure target one market, the later seizure snapshot is visible;
otherwise the debt market retains the repayment snapshot. -/
theorem readProductionCreditLiquidation_debt_market (scope : SettlementScope)
    (receiver : Std.U64) (debtKey collateralKey : ProductionMarketKey)
    {env next : EnvState} {debtState collateralState : types.pool.PoolStateRaw}
    {debtorSupply : RawSupplyMap} {debtorDebt : RawDebtMap}
    {receiverSupply : RawSupplyMap}
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionCreditLiquidation scope receiver debtKey
      collateralKey env debtState collateralState debtorSupply debtorDebt
      receiverSupply = ok next) :
    readAt next scope.pool productionPoolStateCodec debtKey =
      ok (some (if debtKey = collateralKey then collateralState else debtState)) := by
  unfold commitProductionCreditLiquidation at hCommit
  obtain ⟨afterDebtPool, hDebtPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterCollateralPool, hCollateralPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ := result_bind_ok hCommit
  have hPoolAfterDebtorSupply := rawSupplyWrite_frame hDebtorSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := debtKey)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolAfterDebtorDebt := rawDebtWrite_frame hDebtorDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := debtKey)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := debtKey)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  rw [hPoolAfterReceiver, hPoolAfterDebtorDebt, hPoolAfterDebtorSupply]
  by_cases hSame : debtKey = collateralKey
  · subst collateralKey
    simpa using readAt_after_set hCollateralPool
      (productionPoolStateCodec_roundtrip collateralState)
  · have hNe : (⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey debtKey⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨scope.pool, .persistent,
          productionPoolStateCodec.encodeKey collateralKey⟩ := by
      intro heq
      exact hSame (productionPoolStateKey_injective
        (congrArg Storage.Slot.key heq))
    have hFrame := readAt_frame (storageSetOn_preserves_ctx hCollateralPool)
      (storageSetOn_preserves_other_slots hCollateralPool _ hNe)
    rw [hFrame]
    simpa [hSame] using readAt_after_set hDebtPool
      (productionPoolStateCodec_roundtrip debtState)

/-- When the credit liquidation has no protocol-fee seizure entry, production
skips the collateral pool call. The financial write order is then one debt
pool write, debtor supply/debt persistence, and receiver supply persistence. -/
def commitProductionCreditLiquidationNoFee (scope : SettlementScope)
    (receiver : Std.U64) (debtKey : ProductionMarketKey)
    (env : EnvState) (debtState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) : Result EnvState := do
  let afterDebtor ← commitProductionSettlement scope debtKey env
    debtorSupply debtorDebt debtState
  writeRawSupply afterDebtor scope.controller receiver receiverSupply

theorem readProductionCreditLiquidationNoFee_after_commit
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey : ProductionMarketKey)
    {env next : EnvState} {debtState : types.pool.PoolStateRaw}
    {debtorSupply : RawSupplyMap} {debtorDebt : RawDebtMap}
    {receiverSupply : RawSupplyMap}
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiver)
    (hCommit : commitProductionCreditLiquidationNoFee scope receiver debtKey
      env debtState debtorSupply debtorDebt receiverSupply = ok next) :
    readProductionSettlement scope debtKey next =
      ok (debtorSupply, debtorDebt, debtState) ∧
    readRawSupply next scope.controller receiver = ok receiverSupply := by
  unfold commitProductionCreditLiquidationNoFee at hCommit
  obtain ⟨afterDebtor, hDebtor, hReceiver⟩ := result_bind_ok hCommit
  have hRead := readProductionSettlement_after_commit scope debtKey
    hContracts hDebtor
  have hSupplyFrame := rawSupplyWrite_frame hReceiver
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      exact hAccounts (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hDebtFrame := rawSupplyWrite_frame hReceiver
    (contract := scope.controller) (otherCodec := rawDebtCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hPoolFrame := rawSupplyWrite_frame hReceiver
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := debtKey)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSameRead : readProductionSettlement scope debtKey next =
      readProductionSettlement scope debtKey afterDebtor := by
    unfold readProductionSettlement readRawSupply readRawDebt
    rw [hSupplyFrame, hDebtFrame, hPoolFrame]
  exact ⟨hSameRead.trans hRead, readRawSupply_after_write hReceiver⟩

/-- The next credit-mode call reads both committed full supply structs and
the committed pool totals, even when either map is removed at zero. -/
theorem readProductionCreditCollateral_after_commit (scope : SettlementScope)
    (receiver : Std.U64) (key : ProductionMarketKey)
    {env next : EnvState} {debtorSupply receiverSupply : RawSupplyMap}
    {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hDistinct : scope.account ≠ receiver)
    (hCommit : commitProductionCreditCollateral scope receiver key env
      debtorSupply receiverSupply state = ok next) :
    readProductionCreditCollateral scope receiver key next =
      ok (debtorSupply, receiverSupply, state) := by
  unfold commitProductionCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtor, hReceiver⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (productionPoolStateCodec_roundtrip state)
  have hDebtorRead := readRawSupply_after_write hDebtor
  have hReceiverRead := readRawSupply_after_write hReceiver
  have hDebtorFrame := rawSupplyWrite_frame hReceiver
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      exact hDistinct (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hPoolDebtor := rawSupplyWrite_frame hDebtor
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key) (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolReceiver := rawSupplyWrite_frame hReceiver
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key) (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtorNext : readRawSupply next scope.controller scope.account =
      ok debtorSupply := by
    unfold readRawSupply at hDebtorRead ⊢
    rw [hDebtorFrame, hDebtorRead]
  unfold readProductionCreditCollateral
  rw [hDebtorNext, bind_ok, hReceiverRead, bind_ok,
      hPoolReceiver, hPoolDebtor, hPoolRead, bind_ok]

/-- Credit-mode collateral writes do not mutate any account's debt map.
The debt leg is accounted for by its separate repayment operation. -/
theorem readRawDebt_after_production_credit_commit (scope : SettlementScope)
    (receiver account : Std.U64) (key : ProductionMarketKey)
    {env next : EnvState} {debtorSupply receiverSupply : RawSupplyMap}
    {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionCreditCollateral scope receiver key env
      debtorSupply receiverSupply state = ok next) :
    readRawDebt next scope.controller account =
      readRawDebt env scope.controller account := by
  unfold commitProductionCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtor, hReceiver⟩ := result_bind_ok hCommit
  have hPoolFrame : readRawDebt afterPool scope.controller account =
      readRawDebt env scope.controller account := by
    unfold readRawDebt
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  have hDebtorFrame : readRawDebt afterDebtor scope.controller account =
      readRawDebt afterPool scope.controller account := by
    unfold readRawDebt
    rw [rawSupplyWrite_frame hDebtor (contract := scope.controller)
      (otherCodec := rawDebtCodec) (key := account) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "BorrowPositions".toByteArray ≠
          "SupplyPositions".toByteArray) hKey.1)]
  have hReceiverFrame : readRawDebt next scope.controller account =
      readRawDebt afterDebtor scope.controller account := by
    unfold readRawDebt
    rw [rawSupplyWrite_frame hReceiver (contract := scope.controller)
      (otherCodec := rawDebtCodec) (key := account) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "BorrowPositions".toByteArray ≠
          "SupplyPositions".toByteArray) hKey.1)]
  exact hReceiverFrame.trans (hDebtorFrame.trans hPoolFrame)

private theorem readRawSupply_after_production_credit_commit_other
    (scope : SettlementScope) (receiver account : Std.U64)
    (key : ProductionMarketKey)
    {env next : EnvState} {debtorSupply receiverSupply : RawSupplyMap}
    {state : types.pool.PoolStateRaw}
    (hContracts : scope.controller ≠ scope.pool)
    (hDebtor : scope.account ≠ account) (hReceiver : receiver ≠ account)
    (hCommit : commitProductionCreditCollateral scope receiver key env
      debtorSupply receiverSupply state = ok next) :
    readRawSupply next scope.controller account =
      readRawSupply env scope.controller account := by
  unfold commitProductionCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtorWrite, hReceiverWrite⟩ := result_bind_ok hCommit
  have hPoolFrame : readRawSupply afterPool scope.controller account =
      readRawSupply env scope.controller account := by
    unfold readRawSupply
    rw [readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h)))]
  have hDebtorFrame : readRawSupply afterDebtor scope.controller account =
      readRawSupply afterPool scope.controller account := by
    unfold readRawSupply
    rw [rawSupplyWrite_frame hDebtorWrite (contract := scope.controller)
      (otherCodec := rawSupplyCodec) (key := account) (by
        intro h
        exact hDebtor (rawSupplyCodec_key_injective
          (congrArg Storage.Slot.key h)).symm)]
  have hReceiverFrame : readRawSupply next scope.controller account =
      readRawSupply afterDebtor scope.controller account := by
    unfold readRawSupply
    rw [rawSupplyWrite_frame hReceiverWrite (contract := scope.controller)
      (otherCodec := rawSupplyCodec) (key := account) (by
        intro h
        exact hReceiver (rawSupplyCodec_key_injective
          (congrArg Storage.Slot.key h)).symm)]
  exact hReceiverFrame.trans (hDebtorFrame.trans hPoolFrame)

def readAccountSharesRaw (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (account : Std.U64) (env : EnvState) : Result (Int × Int) := do
  let supply ← readRawSupply env controller account
  let debt ← readRawDebt env controller account
  ok (projectedShare positionKey (projectRawSupply supply),
      projectedShare positionKey (projectRawDebt debt))

private theorem readAccountSharesRaw_supply_only
    (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (account : Std.U64) (env next : EnvState)
    (newSupply : RawSupplyMap) (oldShares : Int × Int)
    (hSupply : readRawSupply next controller account = ok newSupply)
    (hDebt : readRawDebt next controller account = readRawDebt env controller account)
    (hBefore : readAccountSharesRaw controller positionKey account env = ok oldShares) :
    readAccountSharesRaw controller positionKey account next =
      ok (projectedShare positionKey (projectRawSupply newSupply), oldShares.2) := by
  unfold readAccountSharesRaw at hBefore ⊢
  obtain ⟨oldSupply, _, hBefore⟩ := result_bind_ok hBefore
  obtain ⟨oldDebt, hOldDebt, hBefore⟩ := result_bind_ok hBefore
  simp only [ok.injEq] at hBefore
  rw [hSupply, bind_ok, hDebt, hOldDebt, bind_ok]
  exact congrArg Prod.snd hBefore |>.symm ▸ rfl

/-- The finite share book agrees with full raw controller storage values.
This is the relation needed to replace the earlier scaled-only projection. -/
def StoredBookRaw {n : Nat} (controller : Auth.ContractId)
    (positionKey : RuntimeVal) (ids : Fin n → Std.U64)
    (env : EnvState) (book : AccountShareBook n) : Prop :=
  ∀ i, readAccountSharesRaw controller positionKey (ids i) env = ok (book i)

theorem StoredBookRaw.selected_matches_read {n : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (ids : Fin n → Std.U64) (env : EnvState) (book : AccountShareBook n)
    (i : Fin n) (supply : RawSupplyMap) (debt : RawDebtMap)
    (snapshot : types.pool.MarketStateSnapshot)
    (hSelected : ids i = scope.account)
    (hStored : StoredBookRaw scope.controller scope.positionKey ids env book)
    (hRead : readRawSettlement scope key env = ok (supply, debt, snapshot)) :
    projectedShare scope.positionKey (projectRawSupply supply) = (book i).1 ∧
    projectedShare scope.positionKey (projectRawDebt debt) = (book i).2 := by
  unfold readRawSettlement at hRead
  obtain ⟨readSupply, hSupply, hRead⟩ := result_bind_ok hRead
  obtain ⟨readDebt, hDebt, hRead⟩ := result_bind_ok hRead
  obtain ⟨readMarket, _, hRead⟩ := result_bind_ok hRead
  cases readMarket with
  | none => simp [Result.fail_eq_vis] at hRead
  | some market =>
    simp only [ok.injEq, Prod.mk.injEq] at hRead
    obtain ⟨rfl, rfl, _⟩ := hRead
    have hAccount := hStored i
    rw [hSelected] at hAccount
    unfold readAccountSharesRaw at hAccount
    rw [hSupply, bind_ok, hDebt, bind_ok] at hAccount
    simp only [ok.injEq] at hAccount
    exact ⟨congrArg Prod.fst hAccount, congrArg Prod.snd hAccount⟩

/-- The selected entry of a complete raw-storage book is exactly the share
projection of the values a production-shaped settlement read obtains. -/
theorem StoredBookRaw.selected_matches_production_read {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin n → Std.U64) (env : EnvState) (book : AccountShareBook n)
    (i : Fin n) (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw)
    (hSelected : ids i = scope.account)
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hRead : readProductionSettlement scope key env = ok (supply, debt, state)) :
    projectedShare (productionPositionKey key) (projectRawSupply supply) = (book i).1 ∧
    projectedShare (productionPositionKey key) (projectRawDebt debt) = (book i).2 := by
  unfold readProductionSettlement at hRead
  obtain ⟨readSupply, hSupply, hRead⟩ := result_bind_ok hRead
  obtain ⟨readDebt, hDebt, hRead⟩ := result_bind_ok hRead
  obtain ⟨readMarket, _, hRead⟩ := result_bind_ok hRead
  cases readMarket with
  | none => simp [Result.fail_eq_vis] at hRead
  | some market =>
    simp only [ok.injEq, Prod.mk.injEq] at hRead
    obtain ⟨rfl, rfl, _⟩ := hRead
    have hAccount := hStored i
    rw [hSelected] at hAccount
    unfold readAccountSharesRaw at hAccount
    rw [hSupply, bind_ok, hDebt, bind_ok] at hAccount
    simp only [ok.injEq] at hAccount
    exact ⟨congrArg Prod.fst hAccount, congrArg Prod.snd hAccount⟩

private theorem StoredBookRaw.selected_matches_raw_maps {n : Nat}
    (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (env : EnvState) (book : AccountShareBook n)
    (i : Fin n) (supply : RawSupplyMap) (debt : RawDebtMap)
    (hStored : StoredBookRaw controller positionKey ids env book)
    (hSupply : readRawSupply env controller (ids i) = ok supply)
    (hDebt : readRawDebt env controller (ids i) = ok debt) :
    projectedShare positionKey (projectRawSupply supply) = (book i).1 ∧
    projectedShare positionKey (projectRawDebt debt) = (book i).2 := by
  have hAccount := hStored i
  unfold readAccountSharesRaw at hAccount
  rw [hSupply, bind_ok, hDebt, bind_ok] at hAccount
  simp only [ok.injEq] at hAccount
  exact ⟨congrArg Prod.fst hAccount, congrArg Prod.snd hAccount⟩

private theorem StoredBookRaw.supply_matches_raw_read {n : Nat}
    (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (env : EnvState) (book : AccountShareBook n)
    (i : Fin n) (supply : RawSupplyMap)
    (hStored : StoredBookRaw controller positionKey ids env book)
    (hSupply : readRawSupply env controller (ids i) = ok supply) :
    projectedShare positionKey (projectRawSupply supply) = (book i).1 := by
  have hAccount := hStored i
  unfold readAccountSharesRaw at hAccount
  rw [hSupply, bind_ok] at hAccount
  obtain ⟨debt, _, hAccount⟩ := result_bind_ok hAccount
  simp only [ok.injEq] at hAccount
  exact congrArg Prod.fst hAccount

/-- A production-shaped commit changes only the selected account's finite
share-book entry. The entry is computed from full raw structs read back from
storage; all other enumerated accounts remain unchanged. -/
theorem StoredBookRaw.after_production_commit {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin n → Std.U64) (book : AccountShareBook n) (i : Fin n)
    {env next : EnvState} {supply : RawSupplyMap} {debt : RawDebtMap}
    {state : types.pool.PoolStateRaw}
    (hBook : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    StoredBookRaw scope.controller (productionPositionKey key) ids next
      (Function.update book i
        (projectedShare (productionPositionKey key) (projectRawSupply supply),
         projectedShare (productionPositionKey key) (projectRawDebt debt))) := by
  intro j
  by_cases hSame : j = i
  · subst j
    have hRead := readProductionSettlement_after_commit scope key hContracts hCommit
    unfold readProductionSettlement at hRead
    obtain ⟨readSupply, hSupply, hRead⟩ := result_bind_ok hRead
    obtain ⟨readDebt, hDebt, hRead⟩ := result_bind_ok hRead
    obtain ⟨readMarket, _, hRead⟩ := result_bind_ok hRead
    cases readMarket with
    | none => simp [Result.fail_eq_vis] at hRead
    | some market =>
      simp only [ok.injEq, Prod.mk.injEq] at hRead
      obtain ⟨rfl, rfl, _⟩ := hRead
      simp [hSelected, Function.update_self, readAccountSharesRaw, hSupply, hDebt]
  · have hOther : scope.account ≠ ids j := by
      intro heq
      exact hSame (hIds (hSelected.trans heq)).symm
    obtain ⟨hSupply, hDebt⟩ :=
      other_raw_account_reads_after_production_commit scope key (ids j)
        hContracts hOther hCommit
    simpa only [StoredBookRaw, Function.update_of_ne hSame,
      readAccountSharesRaw, hSupply, hDebt] using hBook j

/-- The same production commit updates the selected account's projection at
any market key. This is the storage frame used for other markets. -/
theorem StoredBookRaw.after_production_commit_at_key {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (book : AccountShareBook n) (i : Fin n)
    {env next : EnvState} {supply : RawSupplyMap} {debt : RawDebtMap}
    {state : types.pool.PoolStateRaw}
    (hBook : StoredBookRaw scope.controller positionKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    StoredBookRaw scope.controller positionKey ids next
      (Function.update book i
        (projectedShare positionKey (projectRawSupply supply),
         projectedShare positionKey (projectRawDebt debt))) := by
  intro j
  by_cases hSame : j = i
  · subst j
    have hRead := readProductionSettlement_after_commit scope key hContracts hCommit
    unfold readProductionSettlement at hRead
    obtain ⟨readSupply, hSupply, hRead⟩ := result_bind_ok hRead
    obtain ⟨readDebt, hDebt, hRead⟩ := result_bind_ok hRead
    obtain ⟨readMarket, _, hRead⟩ := result_bind_ok hRead
    cases readMarket with
    | none => simp [Result.fail_eq_vis] at hRead
    | some market =>
      simp only [ok.injEq, Prod.mk.injEq] at hRead
      obtain ⟨rfl, rfl, _⟩ := hRead
      simp [hSelected, Function.update_self, readAccountSharesRaw, hSupply, hDebt]
  · have hOther : scope.account ≠ ids j := by
      intro heq
      exact hSame (hIds (hSelected.trans heq)).symm
    obtain ⟨hSupply, hDebt⟩ :=
      other_raw_account_reads_after_production_commit scope key (ids j)
        hContracts hOther hCommit
    simpa only [StoredBookRaw, Function.update_of_ne hSame,
      readAccountSharesRaw, hSupply, hDebt] using hBook j

/-- Supply-only production finalization replaces one account's supply
projection while its debt shares and every other account remain unchanged. -/
theorem StoredBookRaw.after_production_supply_commit_at_key {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (positionKey : RuntimeVal) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw) (newSupply : RawSupplyMap)
    (newState : types.pool.PoolStateRaw)
    (hStored : StoredBookRaw scope.controller positionKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionSupplyMarket scope key env newSupply newState = ok next) :
    StoredBookRaw scope.controller positionKey ids next
      (Function.update book i
        (projectedShare positionKey (projectRawSupply newSupply), (book i).2)) := by
  obtain ⟨hOldSupply, hOldDebt, _⟩ :=
    readProductionSettlement_side_reads scope key env oldSupply oldDebt oldState hRead
  have hMatch := StoredBookRaw.selected_matches_raw_maps scope.controller
    positionKey ids env book i oldSupply oldDebt hStored
    (by simpa only [hSelected] using hOldSupply)
    (by simpa only [hSelected] using hOldDebt)
  have hNext := readProductionSettlement_after_supply_commit scope key
    hContracts hOldDebt hCommit
  obtain ⟨hNewSupply, hNewDebt, _⟩ :=
    readProductionSettlement_side_reads scope key next newSupply oldDebt newState hNext
  intro j
  by_cases hSame : j = i
  · subst j
    unfold readAccountSharesRaw
    rw [hSelected, hNewSupply, bind_ok, hNewDebt, bind_ok]
    simp only [Function.update_self, hMatch.2]
  · have hOther : scope.account ≠ ids j := by
      intro heq
      exact hSame (hIds (hSelected.trans heq)).symm
    obtain ⟨hSupplyFrame, hDebtFrame⟩ :=
      other_raw_account_reads_after_supply_commit scope key (ids j)
        hContracts hOther hCommit
    simpa only [Function.update_of_ne hSame, readAccountSharesRaw,
      hSupplyFrame, hDebtFrame] using hStored j

/-- Debt-only production finalization replaces one account's debt
projection while its supply shares and every other account remain unchanged. -/
theorem StoredBookRaw.after_production_debt_commit_at_key {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (positionKey : RuntimeVal) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw) (newDebt : RawDebtMap)
    (newState : types.pool.PoolStateRaw)
    (hStored : StoredBookRaw scope.controller positionKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionDebtMarket scope key env newDebt newState = ok next) :
    StoredBookRaw scope.controller positionKey ids next
      (Function.update book i
        ((book i).1, projectedShare positionKey (projectRawDebt newDebt))) := by
  obtain ⟨hOldSupply, hOldDebt, _⟩ :=
    readProductionSettlement_side_reads scope key env oldSupply oldDebt oldState hRead
  have hMatch := StoredBookRaw.selected_matches_raw_maps scope.controller
    positionKey ids env book i oldSupply oldDebt hStored
    (by simpa only [hSelected] using hOldSupply)
    (by simpa only [hSelected] using hOldDebt)
  have hNext := readProductionSettlement_after_debt_commit scope key
    hContracts hOldSupply hCommit
  obtain ⟨hNewSupply, hNewDebt, _⟩ :=
    readProductionSettlement_side_reads scope key next oldSupply newDebt newState hNext
  intro j
  by_cases hSame : j = i
  · subst j
    unfold readAccountSharesRaw
    rw [hSelected, hNewSupply, bind_ok, hNewDebt, bind_ok]
    simp only [Function.update_self, hMatch.1]
  · have hOther : scope.account ≠ ids j := by
      intro heq
      exact hSame (hIds (hSelected.trans heq)).symm
    obtain ⟨hSupplyFrame, hDebtFrame⟩ :=
      other_raw_account_reads_after_debt_commit scope key (ids j)
        hContracts hOther hCommit
    simpa only [Function.update_of_ne hSame, readAccountSharesRaw,
      hSupplyFrame, hDebtFrame] using hStored j

theorem StoredBookRaw.after_production_supply_replacement {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin n → Std.U64) (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState newState : types.pool.PoolStateRaw)
    (newSupply : RawSupplyPosition)
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionSupplyMarket scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      newState = ok next) :
    StoredBookRaw scope.controller (productionPositionKey key) ids next
      (Function.update book i (newSupply.scaledAmount.val, (book i).2)) := by
  have hUpdated := StoredBookRaw.after_production_supply_commit_at_key scope key
    (productionPositionKey key) ids book i env next oldSupply oldDebt
    oldState (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
    newState hStored hIds hSelected hContracts hRead hCommit
  simpa only [projectedShare_rawSupply_replaced] using hUpdated

theorem StoredBookRaw.after_production_debt_replacement {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin n → Std.U64) (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState newState : types.pool.PoolStateRaw)
    (newDebt : RawDebtPosition)
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionDebtMarket scope key env
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      newState = ok next) :
    StoredBookRaw scope.controller (productionPositionKey key) ids next
      (Function.update book i ((book i).1, newDebt.scaledAmount.val)) := by
  have hUpdated := StoredBookRaw.after_production_debt_commit_at_key scope key
    (productionPositionKey key) ids book i env next oldSupply oldDebt
    oldState (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
    newState hStored hIds hSelected hContracts hRead hCommit
  simpa only [projectedShare_rawDebt_replaced] using hUpdated

theorem StoredBookRaw.other_market_after_production_supply_replacement {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (otherKey : RuntimeVal) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState newState : types.pool.PoolStateRaw)
    (newSupply : RawSupplyPosition)
    (hOtherKey : otherKey ≠ productionPositionKey key)
    (hStored : StoredBookRaw scope.controller otherKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionSupplyMarket scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      newState = ok next) :
    StoredBookRaw scope.controller otherKey ids next book := by
  obtain ⟨hOldSupply, hOldDebt, _⟩ :=
    readProductionSettlement_side_reads scope key env oldSupply oldDebt oldState hRead
  have hMatch := StoredBookRaw.selected_matches_raw_maps scope.controller
    otherKey ids env book i oldSupply oldDebt hStored
    (by simpa only [hSelected] using hOldSupply)
    (by simpa only [hSelected] using hOldDebt)
  have hOther : projectedShare otherKey
      (projectRawSupply (replaceRawSupply (productionPositionKey key)
        newSupply oldSupply)) = (book i).1 := by
    rw [projectRawSupply_replace]
    simpa [projectedShare, lookup_other_after_replace, hOtherKey] using hMatch.1
  have hUpdated := StoredBookRaw.after_production_supply_commit_at_key
    scope key otherKey ids book i env next oldSupply oldDebt oldState
    (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
    newState hStored hIds hSelected hContracts hRead hCommit
  simpa only [hOther, Function.update_eq_self] using hUpdated

theorem StoredBookRaw.other_market_after_production_debt_replacement {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (otherKey : RuntimeVal) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState newState : types.pool.PoolStateRaw)
    (newDebt : RawDebtPosition)
    (hOtherKey : otherKey ≠ productionPositionKey key)
    (hStored : StoredBookRaw scope.controller otherKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionDebtMarket scope key env
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      newState = ok next) :
    StoredBookRaw scope.controller otherKey ids next book := by
  obtain ⟨hOldSupply, hOldDebt, _⟩ :=
    readProductionSettlement_side_reads scope key env oldSupply oldDebt oldState hRead
  have hMatch := StoredBookRaw.selected_matches_raw_maps scope.controller
    otherKey ids env book i oldSupply oldDebt hStored
    (by simpa only [hSelected] using hOldSupply)
    (by simpa only [hSelected] using hOldDebt)
  have hOther : projectedShare otherKey
      (projectRawDebt (replaceRawDebt (productionPositionKey key)
        newDebt oldDebt)) = (book i).2 := by
    rw [projectRawDebt_replace]
    simpa [projectedShare, lookup_other_after_replace, hOtherKey] using hMatch.2
  have hUpdated := StoredBookRaw.after_production_debt_commit_at_key
    scope key otherKey ids book i env next oldSupply oldDebt oldState
    (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
    newState hStored hIds hSelected hContracts hRead hCommit
  simpa only [hOther, Function.update_eq_self] using hUpdated

/-- When the controller replaces both positions with returned raw records,
the next production-shaped read gives the exact returned scaled shares in
the finite book. Zero shares remove their corresponding raw map entry. -/
theorem StoredBookRaw.after_production_position_replacement {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin n → Std.U64) (book : AccountShareBook n) (i : Fin n)
    {env next : EnvState} (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    {state : types.pool.PoolStateRaw}
    (hBook : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt) state = ok next) :
    StoredBookRaw scope.controller (productionPositionKey key) ids next
      (Function.update book i (newSupply.scaledAmount.val, newDebt.scaledAmount.val)) := by
  have hUpdated := StoredBookRaw.after_production_commit scope key ids book i
    hBook hIds hSelected hContracts hCommit
  simpa only [projectedShare_rawSupply_replaced,
    projectedShare_rawDebt_replaced] using hUpdated

/-- Credit-mode collateral storage changes exactly the debtor and receiver
supply entries in a raw-storage book. Every debt share remains unchanged. -/
theorem StoredBookRaw.after_production_credit_commit_at_key {n : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (key : ProductionMarketKey) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (book : AccountShareBook n)
    (debtor receiver : Fin n)
    {env next : EnvState} {debtorSupply receiverSupply : RawSupplyMap}
    {state : types.pool.PoolStateRaw}
    (hStored : StoredBookRaw scope.controller positionKey ids env book)
    (hIds : Function.Injective ids)
    (hDebtor : ids debtor = scope.account)
    (hReceiver : ids receiver = receiverId)
    (hDistinct : debtor ≠ receiver)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hCommit : commitProductionCreditCollateral scope receiverId key env
      debtorSupply receiverSupply state = ok next) :
    StoredBookRaw scope.controller positionKey ids next
      (Function.update
        (Function.update book debtor
          (projectedShare positionKey (projectRawSupply debtorSupply),
           (book debtor).2))
        receiver
          (projectedShare positionKey (projectRawSupply receiverSupply),
           (book receiver).2)) := by
  have hReads := readProductionCreditCollateral_after_commit scope receiverId key
    hContracts hAccounts hCommit
  unfold readProductionCreditCollateral at hReads
  obtain ⟨readDebtor, hDebtorRead, hReads⟩ := result_bind_ok hReads
  obtain ⟨readReceiver, hReceiverRead, hReads⟩ := result_bind_ok hReads
  obtain ⟨readMarket, _, hReads⟩ := result_bind_ok hReads
  cases readMarket with
  | none => simp [Result.fail_eq_vis] at hReads
  | some market =>
    simp only [ok.injEq, Prod.mk.injEq] at hReads
    obtain ⟨rfl, rfl, _⟩ := hReads
    intro j
    have hDebtFrame := readRawDebt_after_production_credit_commit scope
      receiverId (ids j) key hContracts hCommit
    by_cases hjReceiver : j = receiver
    · subst j
      have hAccount := readAccountSharesRaw_supply_only scope.controller
        positionKey receiverId env next readReceiver (book receiver)
        (by simpa only [hReceiver] using hReceiverRead)
        (by simpa only [hReceiver] using hDebtFrame)
        (by simpa only [hReceiver] using hStored receiver)
      simpa only [hReceiver, Function.update_self] using hAccount
    · by_cases hjDebtor : j = debtor
      · subst j
        have hAccount := readAccountSharesRaw_supply_only scope.controller
          positionKey scope.account env next readDebtor (book debtor)
          (by simpa only [hDebtor] using hDebtorRead)
          (by simpa only [hDebtor] using hDebtFrame)
          (by simpa only [hDebtor] using hStored debtor)
        simpa only [hDebtor, Function.update_of_ne hDistinct,
          Function.update_self] using hAccount
      · have hOtherDebtor : scope.account ≠ ids j := by
          intro heq
          exact hjDebtor (hIds (hDebtor.trans heq)).symm
        have hOtherReceiver : receiverId ≠ ids j := by
          intro heq
          exact hjReceiver (hIds (hReceiver.trans heq)).symm
        have hSupplyFrame := readRawSupply_after_production_credit_commit_other
          scope receiverId (ids j) key hContracts hOtherDebtor
            hOtherReceiver hCommit
        simpa only [Function.update_of_ne hjReceiver,
          Function.update_of_ne hjDebtor, readAccountSharesRaw,
          hSupplyFrame, hDebtFrame] using hStored j

/-- Updating the two credit-mode collateral accounts at one production
market key preserves their shares at every distinct market key. -/
theorem StoredBookRaw.other_market_after_production_credit_commit {n : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (key : ProductionMarketKey) (otherKey : RuntimeVal)
    (ids : Fin n → Std.U64) (book : AccountShareBook n)
    (debtor receiver : Fin n)
    (env next : EnvState) (debtorMap receiverMap : RawSupplyMap)
    (newDebtor newReceiver : RawSupplyPosition)
    (state : types.pool.PoolStateRaw)
    (hOtherKey : otherKey ≠ productionPositionKey key)
    (hStored : StoredBookRaw scope.controller otherKey ids env book)
    (hIds : Function.Injective ids)
    (hDebtor : ids debtor = scope.account)
    (hReceiver : ids receiver = receiverId)
    (hDistinct : debtor ≠ receiver)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hDebtorRead : readRawSupply env scope.controller scope.account = ok debtorMap)
    (hReceiverRead : readRawSupply env scope.controller receiverId = ok receiverMap)
    (hCommit : commitProductionCreditCollateral scope receiverId key env
      (replaceRawSupply (productionPositionKey key) newDebtor debtorMap)
      (replaceRawSupply (productionPositionKey key) newReceiver receiverMap)
      state = ok next) :
    StoredBookRaw scope.controller otherKey ids next book := by
  have hDebtorStored := StoredBookRaw.supply_matches_raw_read scope.controller
    otherKey ids env book debtor debtorMap hStored (hDebtor ▸ hDebtorRead)
  have hReceiverStored := StoredBookRaw.supply_matches_raw_read scope.controller
    otherKey ids env book receiver receiverMap hStored (hReceiver ▸ hReceiverRead)
  have hDebtorOther : projectedShare otherKey
      (projectRawSupply (replaceRawSupply (productionPositionKey key)
        newDebtor debtorMap)) = (book debtor).1 := by
    rw [projectRawSupply_replace]
    simpa [projectedShare, lookup_other_after_replace, hOtherKey] using hDebtorStored
  have hReceiverOther : projectedShare otherKey
      (projectRawSupply (replaceRawSupply (productionPositionKey key)
        newReceiver receiverMap)) = (book receiver).1 := by
    rw [projectRawSupply_replace]
    simpa [projectedShare, lookup_other_after_replace, hOtherKey] using hReceiverStored
  have hUpdated := StoredBookRaw.after_production_credit_commit_at_key
    scope receiverId key otherKey ids book debtor receiver hStored hIds
    hDebtor hReceiver hDistinct hContracts hAccounts hCommit
  simpa only [hDebtorOther, hReceiverOther, Function.update_eq_self]
    using hUpdated

/-- Every enumerated market's book is obtained from the same raw controller
position maps, projected through that market's production address key. -/
def StoredMarketsRaw {markets accounts : Nat} (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey) (ids : Fin accounts → Std.U64)
    (env : EnvState) (books : Fin markets → AccountShareBook accounts) : Prop :=
  ∀ market, StoredBookRaw controller (productionPositionKey (keys market))
    ids env (books market)

/-- Credit-mode collateral storage updates exactly the debtor and receiver
in the selected production market book, preserving every other market book. -/
theorem StoredMarketsRaw.after_production_credit_commit {markets accounts : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (debtor receiver : Fin accounts)
    (key : ProductionMarketKey)
    (env next : EnvState) (debtorMap receiverMap : RawSupplyMap)
    (newDebtor newReceiver : RawSupplyPosition)
    (state : types.pool.PoolStateRaw)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market)
    (hDebtor : ids debtor = scope.account)
    (hReceiver : ids receiver = receiverId)
    (hDistinct : debtor ≠ receiver)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hDebtorRead : readRawSupply env scope.controller scope.account = ok debtorMap)
    (hReceiverRead : readRawSupply env scope.controller receiverId = ok receiverMap)
    (hCommit : commitProductionCreditCollateral scope receiverId key env
      (replaceRawSupply (productionPositionKey key) newDebtor debtorMap)
      (replaceRawSupply (productionPositionKey key) newReceiver receiverMap)
      state = ok next) :
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update
          (Function.update (books market) debtor
            (newDebtor.scaledAmount.val, (books market debtor).2))
          receiver
            (newReceiver.scaledAmount.val, (books market receiver).2))) := by
  intro otherMarket
  by_cases hSame : otherMarket = market
  · subst otherMarket
    have hTarget := StoredBookRaw.after_production_credit_commit_at_key
      scope receiverId key (productionPositionKey key) ids (books market)
      debtor receiver (by simpa only [hKey] using hStored market)
      hIds hDebtor hReceiver hDistinct hContracts hAccounts hCommit
    simpa only [Function.update_self, ← hKey,
      projectedShare_rawSupply_replaced] using hTarget
  · have hOtherKey : productionPositionKey (keys otherMarket) ≠
        productionPositionKey key := by
      intro heq
      exact hSame (hKeys (productionPositionKey_injective
        (heq.trans (congrArg productionPositionKey hKey))))
    have hOther := StoredBookRaw.other_market_after_production_credit_commit
      scope receiverId key (productionPositionKey (keys otherMarket))
      ids (books otherMarket) debtor receiver env next debtorMap receiverMap
      newDebtor newReceiver state hOtherKey (hStored otherMarket)
      hIds hDebtor hReceiver hDistinct hContracts hAccounts
      hDebtorRead hReceiverRead hCommit
    simpa only [Function.update_of_ne hSame] using hOther

/-- Replacing one market's raw positions preserves every enumerated account's
stored share-book entry for a distinct market position key. -/
theorem StoredBookRaw.other_market_after_production_replacement {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (otherKey : RuntimeVal) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (newState : types.pool.PoolStateRaw)
    (hOtherKey : otherKey ≠ productionPositionKey key)
    (hStored : StoredBookRaw scope.controller otherKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt) newState = ok next) :
    StoredBookRaw scope.controller otherKey ids next book := by
  unfold readProductionSettlement at hRead
  obtain ⟨readSupply, hSupply, hRead⟩ := result_bind_ok hRead
  obtain ⟨readDebt, hDebt, hRead⟩ := result_bind_ok hRead
  obtain ⟨readMarket, _, hRead⟩ := result_bind_ok hRead
  cases readMarket with
  | none => simp [Result.fail_eq_vis] at hRead
  | some market =>
    simp only [ok.injEq, Prod.mk.injEq] at hRead
    obtain ⟨rfl, rfl, _⟩ := hRead
    rw [← hSelected] at hSupply hDebt
    have hMatch := StoredBookRaw.selected_matches_raw_maps scope.controller
      otherKey ids env book i readSupply readDebt hStored hSupply hDebt
    have hSupplyOther : projectedShare otherKey
        (projectRawSupply (replaceRawSupply (productionPositionKey key)
          newSupply readSupply)) =
        projectedShare otherKey (projectRawSupply readSupply) := by
      rw [projectRawSupply_replace]
      simp [projectedShare, lookup_other_after_replace, hOtherKey]
    have hDebtOther : projectedShare otherKey
        (projectRawDebt (replaceRawDebt (productionPositionKey key)
          newDebt readDebt)) =
        projectedShare otherKey (projectRawDebt readDebt) := by
      rw [projectRawDebt_replace]
      simp [projectedShare, lookup_other_after_replace, hOtherKey]
    have hUpdated := StoredBookRaw.after_production_commit_at_key scope key
      otherKey ids book i hStored hIds hSelected hContracts hCommit
    simpa only [hSupplyOther, hDebtOther, hMatch.1, hMatch.2,
      Function.update_eq_self] using hUpdated

/-- A production-shaped commit changes only the chosen account in the chosen
market's raw-storage book; all other account/market entries remain equal. -/
theorem StoredMarketsRaw.after_production_replacement {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (key : ProductionMarketKey) (env next : EnvState)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState newState : types.pool.PoolStateRaw)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt) newState = ok next) :
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account
          (newSupply.scaledAmount.val, newDebt.scaledAmount.val))) := by
  intro other
  by_cases hSame : other = market
  · subst other
    have hSelectedStored : StoredBookRaw scope.controller
        (productionPositionKey key) ids env (books market) := by
      simpa only [hKey] using hStored market
    simpa only [Function.update_self, ← hKey] using
      (StoredBookRaw.after_production_position_replacement scope key ids
        (books market) account oldSupply oldDebt newSupply newDebt
        hSelectedStored hIds hAccount hContracts hCommit)
  · have hOtherKey : productionPositionKey (keys other) ≠
        productionPositionKey key := by
      intro heq
      exact hSame (hKeys (productionPositionKey_injective
        (heq.trans (congrArg productionPositionKey hKey))))
    have hOther := StoredBookRaw.other_market_after_production_replacement
      scope key (productionPositionKey (keys other)) ids (books other)
      account env next oldSupply oldDebt oldState newSupply newDebt newState
      hOtherKey (hStored other) hIds hAccount hContracts hRead hCommit
    simpa only [Function.update_of_ne hSame] using hOther

theorem StoredMarketsRaw.after_production_supply_replacement
    {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (key : ProductionMarketKey) (env next : EnvState)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState newState : types.pool.PoolStateRaw)
    (newSupply : RawSupplyPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionSupplyMarket scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      newState = ok next) :
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account
          (newSupply.scaledAmount.val, (books market account).2))) := by
  intro other
  by_cases hSame : other = market
  · subst other
    have hTarget := StoredBookRaw.after_production_supply_replacement scope
      key ids (books market) account env next oldSupply oldDebt oldState
      newState newSupply (by simpa only [hKey] using hStored market)
      hIds hAccount hContracts hRead hCommit
    simpa only [Function.update_self, ← hKey] using hTarget
  · have hOtherKey : productionPositionKey (keys other) ≠
        productionPositionKey key := by
      intro heq
      exact hSame (hKeys (productionPositionKey_injective
        (heq.trans (congrArg productionPositionKey hKey))))
    have hOther := StoredBookRaw.other_market_after_production_supply_replacement
      scope key (productionPositionKey (keys other)) ids (books other)
      account env next oldSupply oldDebt oldState newState newSupply
      hOtherKey (hStored other) hIds hAccount hContracts hRead hCommit
    simpa only [Function.update_of_ne hSame] using hOther

theorem StoredMarketsRaw.after_production_debt_replacement
    {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (key : ProductionMarketKey) (env next : EnvState)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState newState : types.pool.PoolStateRaw)
    (newDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hCommit : commitProductionDebtMarket scope key env
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      newState = ok next) :
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, newDebt.scaledAmount.val))) := by
  intro other
  by_cases hSame : other = market
  · subst other
    have hTarget := StoredBookRaw.after_production_debt_replacement scope
      key ids (books market) account env next oldSupply oldDebt oldState
      newState newDebt (by simpa only [hKey] using hStored market)
      hIds hAccount hContracts hRead hCommit
    simpa only [Function.update_self, ← hKey] using hTarget
  · have hOtherKey : productionPositionKey (keys other) ≠
        productionPositionKey key := by
      intro heq
      exact hSame (hKeys (productionPositionKey_injective
        (heq.trans (congrArg productionPositionKey hKey))))
    have hOther := StoredBookRaw.other_market_after_production_debt_replacement
      scope key (productionPositionKey (keys other)) ids (books other)
      account env next oldSupply oldDebt oldState newState newDebt
      hOtherKey (hStored other) hIds hAccount hContracts hRead hCommit
    simpa only [Function.update_of_ne hSame] using hOther

/-- Each cache's financial fields are read from its distinct production pool
state slot. The address and hub identity live in the encoded storage key. -/
def StoredProductionPoolMarkets {markets : Nat} (pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (env : EnvState) (caches : Fin markets → market_cache.Cache) : Prop :=
  ∀ market, readAt env pool productionPoolStateCodec (keys market) =
    ok (some (rawStateOfSnapshot (snapOf (caches market))))

/-- Cache-load storage relation, including the last accrual timestamp. This
allows a market to be read after elapsed time and before `global_sync`. -/
def StoredProductionPoolCacheMarkets {markets : Nat} (pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (env : EnvState) (caches : Fin markets → market_cache.Cache) : Prop :=
  ∀ market, readAt env pool productionPoolStateCodec (keys market) =
    ok (some (rawStateOfCache (caches market)))

theorem StoredProductionPoolMarkets.to_cache_of_current {markets : Nat}
    (pool : Auth.ContractId) (keys : Fin markets → ProductionMarketKey)
    (env : EnvState) (caches : Fin markets → market_cache.Cache)
    (hStored : StoredProductionPoolMarkets pool keys env caches)
    (hCurrent : ∀ market,
      (caches market).last_timestamp = (caches market).current_timestamp) :
    StoredProductionPoolCacheMarkets pool keys env caches := by
  intro market
  rw [rawStateOfCache_eq_snapshot_of_current _ (hCurrent market)]
  exact hStored market

/-- Host model of the state-reading portion of production `Cache.load`.
`template` carries the separately stored market params and market identity. -/
def loadCacheFromHost (env : EnvState) (pool : Auth.ContractId)
    (key : ProductionMarketKey) (template : market_cache.Cache)
    (now : Std.U64) : Result (Option market_cache.Cache) := do
  let raw? ← readAt env pool productionPoolStateCodec key
  ok (raw?.map (cacheFromStoredRaw template now))

theorem loadCacheFromHost_of_read (env : EnvState) (pool : Auth.ContractId)
    (key : ProductionMarketKey) (template : market_cache.Cache)
    (now : Std.U64) (raw : types.pool.PoolStateRaw)
    (hRead : readAt env pool productionPoolStateCodec key = ok (some raw)) :
    loadCacheFromHost env pool key template now =
      ok (some (cacheFromStoredRaw template now raw)) := by
  simp [loadCacheFromHost, hRead]

theorem loadCacheFromHost_of_stored_cache (env : EnvState)
    (pool : Auth.ContractId) (key : ProductionMarketKey)
    (cache : market_cache.Cache)
    (hStored : readAt env pool productionPoolStateCodec key =
      ok (some (rawStateOfCache cache))) :
    loadCacheFromHost env pool key cache cache.current_timestamp =
      ok (some cache) := by
  rw [loadCacheFromHost_of_read env pool key cache cache.current_timestamp
    (rawStateOfCache cache) hStored, cacheFromStoredRaw_self]

/-- A successful state write is visible to the next load, including the
stored accrual timestamp and every financial field. -/
theorem loadCacheFromHost_after_write (env next : EnvState)
    (pool : Auth.ContractId) (key : ProductionMarketKey)
    (template : market_cache.Cache) (now : Std.U64)
    (raw : types.pool.PoolStateRaw)
    (hWrite : storageSetOn env pool productionPoolStateCodec key raw = ok next) :
    loadCacheFromHost next pool key template now =
      ok (some (cacheFromStoredRaw template now raw)) := by
  exact loadCacheFromHost_of_read next pool key template now raw
    (readAt_after_set hWrite (productionPoolStateCodec_roundtrip raw))

theorem loadCacheFromHost_after_write_projects (env next : EnvState)
    (pool : Auth.ContractId) (key : ProductionMarketKey)
    (template : market_cache.Cache) (now : Std.U64)
    (raw : types.pool.PoolStateRaw)
    (hWrite : storageSetOn env pool productionPoolStateCodec key raw = ok next) :
    ∃ loaded, loadCacheFromHost next pool key template now = ok (some loaded) ∧
      rawStateOfCache loaded = raw := by
  exact ⟨cacheFromStoredRaw template now raw,
    loadCacheFromHost_after_write env next pool key template now raw hWrite,
    cacheFromStoredRaw_projects template now raw⟩

/-- A production-shaped settlement updates exactly one pool state slot;
controller writes cannot alter any pool slot. -/
theorem StoredProductionPoolMarkets.after_production_commit {markets : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (key : ProductionMarketKey) (c' : market_cache.Cache)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (hStored : StoredProductionPoolMarkets scope.pool keys env caches)
    (hKeys : Function.Injective keys) (hKey : key = keys market)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionSettlement scope key env supply debt
      (rawStateOfSnapshot (snapOf c')) = ok next) :
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market c') := by
  unfold commitProductionSettlement at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  intro other
  have hPoolFrame : readAt next scope.pool productionPoolStateCodec (keys other) =
      readAt afterPool scope.pool productionPoolStateCodec (keys other) := by
    rw [rawDebtWrite_frame hDebt (contract := scope.pool)
      (otherCodec := productionPoolStateCodec) (key := keys other)
      (fun h => hContracts (congrArg Storage.Slot.contract h).symm)]
    rw [rawSupplyWrite_frame hSupply (contract := scope.pool)
      (otherCodec := productionPoolStateCodec) (key := keys other)
      (fun h => hContracts (congrArg Storage.Slot.contract h).symm)]
  by_cases hSame : other = market
  · subst other
    rw [hPoolFrame]
    simpa only [Function.update_self, ← hKey] using
      (readAt_after_set hPool (productionPoolStateCodec_roundtrip
        (rawStateOfSnapshot (snapOf c'))))
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey key := by
      rw [hKey]
      intro heq
      exact hSame (hKeys (productionPoolStateKey_injective heq))
    have hNeSlot : (⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys other)⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨scope.pool, .persistent, productionPoolStateCodec.encodeKey key⟩ := by
      intro heq
      exact hNeKey (congrArg Storage.Slot.key heq)
    have hFrame := readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ hNeSlot)
    rw [hPoolFrame]
    simpa only [Function.update_of_ne hSame] using hFrame.trans (hStored other)

theorem StoredProductionPoolMarkets.after_production_supply_commit {markets : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (key : ProductionMarketKey) (c' : market_cache.Cache)
    (env next : EnvState) (supply : RawSupplyMap)
    (hStored : StoredProductionPoolMarkets scope.pool keys env caches)
    (hKeys : Function.Injective keys) (hKey : key = keys market)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionSupplyMarket scope key env supply
      (rawStateOfSnapshot (snapOf c')) = ok next) :
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market c') := by
  unfold commitProductionSupplyMarket at hCommit
  obtain ⟨afterPool, hPool, hSupply⟩ := result_bind_ok hCommit
  intro other
  have hPoolFrame := rawSupplyWrite_frame hSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := keys other)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  by_cases hSame : other = market
  · subst other
    rw [hPoolFrame]
    simpa only [Function.update_self, ← hKey] using
      (readAt_after_set hPool (productionPoolStateCodec_roundtrip
        (rawStateOfSnapshot (snapOf c'))))
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey key := by
      rw [hKey]
      intro heq
      exact hSame (hKeys (productionPoolStateKey_injective heq))
    have hNeSlot : (⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys other)⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨scope.pool, .persistent, productionPoolStateCodec.encodeKey key⟩ := by
      intro heq
      exact hNeKey (congrArg Storage.Slot.key heq)
    have hFrame := readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ hNeSlot)
    rw [hPoolFrame]
    simpa only [Function.update_of_ne hSame] using hFrame.trans (hStored other)

theorem StoredProductionPoolMarkets.after_production_debt_commit {markets : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (key : ProductionMarketKey) (c' : market_cache.Cache)
    (env next : EnvState) (debt : RawDebtMap)
    (hStored : StoredProductionPoolMarkets scope.pool keys env caches)
    (hKeys : Function.Injective keys) (hKey : key = keys market)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionDebtMarket scope key env debt
      (rawStateOfSnapshot (snapOf c')) = ok next) :
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market c') := by
  unfold commitProductionDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hDebt⟩ := result_bind_ok hCommit
  intro other
  have hPoolFrame := rawDebtWrite_frame hDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := keys other)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  by_cases hSame : other = market
  · subst other
    rw [hPoolFrame]
    simpa only [Function.update_self, ← hKey] using
      (readAt_after_set hPool (productionPoolStateCodec_roundtrip
        (rawStateOfSnapshot (snapOf c'))))
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey key := by
      rw [hKey]
      intro heq
      exact hSame (hKeys (productionPoolStateKey_injective heq))
    have hNeSlot : (⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys other)⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨scope.pool, .persistent, productionPoolStateCodec.encodeKey key⟩ := by
      intro heq
      exact hNeKey (congrArg Storage.Slot.key heq)
    have hFrame := readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ hNeSlot)
    rw [hPoolFrame]
    simpa only [Function.update_of_ne hSame] using hFrame.trans (hStored other)

/-- Credit-mode collateral storage updates one production pool state slot,
while both controller supply-map writes preserve every pool slot. -/
theorem StoredProductionPoolMarkets.after_production_credit_commit {markets : Nat}
    (scope : SettlementScope) (receiver : Std.U64)
    (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (key : ProductionMarketKey) (c' : market_cache.Cache)
    (env next : EnvState) (debtorSupply receiverSupply : RawSupplyMap)
    (hStored : StoredProductionPoolMarkets scope.pool keys env caches)
    (hKeys : Function.Injective keys) (hKey : key = keys market)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionCreditCollateral scope receiver key env
      debtorSupply receiverSupply (rawStateOfSnapshot (snapOf c')) = ok next) :
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market c') := by
  unfold commitProductionCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtor, hReceiver⟩ := result_bind_ok hCommit
  intro other
  have hPoolFrame : readAt next scope.pool productionPoolStateCodec (keys other) =
      readAt afterPool scope.pool productionPoolStateCodec (keys other) := by
    rw [rawSupplyWrite_frame hReceiver (contract := scope.pool)
      (otherCodec := productionPoolStateCodec) (key := keys other)
      (fun h => hContracts (congrArg Storage.Slot.contract h).symm)]
    rw [rawSupplyWrite_frame hDebtor (contract := scope.pool)
      (otherCodec := productionPoolStateCodec) (key := keys other)
      (fun h => hContracts (congrArg Storage.Slot.contract h).symm)]
  by_cases hSame : other = market
  · subst other
    rw [hPoolFrame]
    simpa only [Function.update_self, ← hKey] using
      (readAt_after_set hPool (productionPoolStateCodec_roundtrip
        (rawStateOfSnapshot (snapOf c'))))
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey key := by
      rw [hKey]
      intro heq
      exact hSame (hKeys (productionPoolStateKey_injective heq))
    have hNeSlot : (⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys other)⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨scope.pool, .persistent, productionPoolStateCodec.encodeKey key⟩ := by
      intro heq
      exact hNeKey (congrArg Storage.Slot.key heq)
    have hFrame := readAt_frame (storageSetOn_preserves_ctx hPool)
      (storageSetOn_preserves_other_slots hPool _ hNeSlot)
    rw [hPoolFrame]
    simpa only [Function.update_of_ne hSame] using hFrame.trans (hStored other)

/-- Read both scaled share balances for one enumerated account and market.
An absent position contributes zero, matching the finite accounting book. -/
def readAccountShares (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (account : Std.U64) (env : EnvState) : Result (Int × Int) := do
  let supply ← readSide env controller "SupplyPositions" account
  let debt ← readSide env controller "BorrowPositions" account
  ok (projectedShare positionKey supply, projectedShare positionKey debt)

/-- Every entry of a finite book is the value currently read from controller
storage. The enumeration must separately be shown to cover all live accounts. -/
def StoredBook {n : Nat} (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (env : EnvState) (book : AccountShareBook n) : Prop :=
  ∀ i, readAccountShares controller positionKey (ids i) env = ok (book i)

/-- A freshly minted account with absent position maps extends the stored
book by a zero-share entry. NFT minting and freshness are separate obligations. -/
theorem StoredBook.append_zero {n : Nat} (controller : Auth.ContractId)
    (positionKey : RuntimeVal) (ids : Fin n → Std.U64)
    (env : EnvState) (book : AccountShareBook n) (newId : Std.U64)
    (hStored : StoredBook controller positionKey ids env book)
    (hSupply : readSide env controller "SupplyPositions" newId = ok [])
    (hDebt : readSide env controller "BorrowPositions" newId = ok []) :
    StoredBook controller positionKey (Fin.snoc ids newId) env
      (Fin.snoc book (0, 0)) := by
  intro j
  cases j using Fin.lastCases with
  | last =>
    simp only [Fin.snoc_last]
    simp [readAccountShares, hSupply, hDebt, projectedShare, lookup]
  | cast j =>
    simpa only [Fin.snoc_castSucc] using hStored j

theorem StoredBook.append_zero_ids_injective {n : Nat} (ids : Fin n → Std.U64)
    (newId : Std.U64) (hIds : Function.Injective ids)
    (hFresh : ∀ i, newId ≠ ids i) :
    Function.Injective (Fin.snoc ids newId) := by
  apply Fin.snoc_injective_of_injective hIds
  rintro ⟨i, hi⟩
  exact hFresh i hi.symm

/-- A selected account's position maps from `readSettlement` are exactly its
entry in a stored finite book; no separate book/share agreement is needed. -/
theorem StoredBook.selected_matches_read {n : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (ids : Fin n → Std.U64) (env : EnvState) (book : AccountShareBook n)
    (i : Fin n) (supply debt : PositionMap)
    (snapshot : types.pool.MarketStateSnapshot)
    (hSelected : ids i = scope.account)
    (hStored : StoredBook scope.controller scope.positionKey ids env book)
    (hRead : readSettlement scope key env = ok (supply, debt, snapshot)) :
    projectedShare scope.positionKey supply = (book i).1 ∧
    projectedShare scope.positionKey debt = (book i).2 := by
  unfold readSettlement at hRead
  obtain ⟨readSupply, hSupply, hRead⟩ := result_bind_ok hRead
  obtain ⟨readDebt, hDebt, hRead⟩ := result_bind_ok hRead
  obtain ⟨readMarket, _, hRead⟩ := result_bind_ok hRead
  cases readMarket with
  | none => simp [Result.fail_eq_vis] at hRead
  | some market =>
    simp only [ok.injEq, Prod.mk.injEq] at hRead
    obtain ⟨rfl, rfl, _⟩ := hRead
    have hAccount := hStored i
    rw [hSelected] at hAccount
    unfold readAccountShares at hAccount
    rw [hSupply, bind_ok, hDebt, bind_ok] at hAccount
    simp only [ok.injEq] at hAccount
    exact ⟨congrArg Prod.fst hAccount, congrArg Prod.snd hAccount⟩

private theorem StoredBook.supply_matches_read {n : Nat}
    (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (env : EnvState) (book : AccountShareBook n)
    (i : Fin n) (supply : PositionMap)
    (hStored : StoredBook controller positionKey ids env book)
    (hSupply : readSide env controller "SupplyPositions" (ids i) = ok supply) :
    projectedShare positionKey supply = (book i).1 := by
  have hAccount := hStored i
  unfold readAccountShares at hAccount
  rw [hSupply, bind_ok] at hAccount
  obtain ⟨debt, _, hAccount⟩ := result_bind_ok hAccount
  simp only [ok.injEq] at hAccount
  exact congrArg Prod.fst hAccount

private theorem readAccountShares_after_commit (scope : SettlementScope)
    (key : types.pool.HubAssetKey) {env next : EnvState}
    {supply debt : PositionMap} {snapshot : types.pool.MarketStateSnapshot}
    (hCommit : commitAccountMarket scope key env supply debt snapshot = ok next) :
    readAccountShares scope.controller scope.positionKey scope.account next =
      ok (projectedShare scope.positionKey supply, projectedShare scope.positionKey debt) := by
  unfold commitAccountMarket at hCommit
  obtain ⟨afterPool, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hSupplyRead := readSide_after_write hSupply
  have hDebtRead := readSide_after_write hDebt
  have hSupplyFrame := readSide_after_other_side_write scope.controller
    scope.account scope.account debt true hDebt
  have hSupplyFrame' : readSide next scope.controller "SupplyPositions" scope.account =
      readSide afterSupply scope.controller "SupplyPositions" scope.account := by
    simpa using hSupplyFrame
  unfold readAccountShares
  rw [hSupplyFrame', hSupplyRead, bind_ok, hDebtRead, bind_ok]

/-- One projected account-and-market commit updates exactly one entry of the
stored finite book; every other enumerated account still reads its old shares. -/
theorem StoredBook.after_commit {n : Nat} (scope : SettlementScope)
    (key : types.pool.HubAssetKey) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    {env next : EnvState} {supply debt : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hBook : StoredBook scope.controller scope.positionKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitAccountMarket scope key env supply debt snapshot = ok next) :
    StoredBook scope.controller scope.positionKey ids next
      (Function.update book i
        (projectedShare scope.positionKey supply, projectedShare scope.positionKey debt)) := by
  intro j
  by_cases hSame : j = i
  · subst j
    simpa only [hSelected, Function.update_self] using
      readAccountShares_after_commit scope key hCommit
  · have hOther : scope.account ≠ ids j := by
      intro heq
      exact hSame (hIds (hSelected.trans heq)).symm
    obtain ⟨hSupply, hDebt⟩ :=
      other_account_reads_after_commit scope key (ids j) hContracts hOther hCommit
    simp only [StoredBook] at hBook
    simpa only [Function.update_of_ne hSame, readAccountShares, hSupply, hDebt]
      using hBook j

/-- Replacing one market key in the selected account's maps preserves the
stored book for any other market key, across every enumerated account. -/
theorem StoredBook.other_market_after_commit {n : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (otherKey : RuntimeVal) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot committedSnapshot : types.pool.MarketStateSnapshot)
    (newSupply newDebt : Std.I128)
    (hOtherKey : otherKey ≠ scope.positionKey)
    (hStored : StoredBook scope.controller otherKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readSettlement scope key env = ok (supply, debt, beforeSnapshot))
    (hCommit : commitAccountMarket scope key env
      (replacePosition scope.positionKey newSupply supply)
      (replacePosition scope.positionKey newDebt debt) committedSnapshot = ok next) :
    StoredBook scope.controller otherKey ids next book := by
  let otherScope : SettlementScope := { scope with positionKey := otherKey }
  have hOtherRead : readSettlement otherScope key env = ok (supply, debt, beforeSnapshot) := by
    simpa [otherScope, readSettlement] using hRead
  have hMatch := StoredBook.selected_matches_read otherScope key ids env book i supply debt
    beforeSnapshot hSelected hStored hOtherRead
  have hSupplyOther : projectedShare otherKey
      (replacePosition scope.positionKey newSupply supply) = projectedShare otherKey supply := by
    simp [projectedShare, lookup_other_after_replace, hOtherKey]
  have hDebtOther : projectedShare otherKey
      (replacePosition scope.positionKey newDebt debt) = projectedShare otherKey debt := by
    simp [projectedShare, lookup_other_after_replace, hOtherKey]
  have hOtherCommit : commitAccountMarket otherScope key env
      (replacePosition scope.positionKey newSupply supply)
      (replacePosition scope.positionKey newDebt debt) committedSnapshot = ok next := by
    simpa [otherScope, commitAccountMarket] using hCommit
  have hUpdated := StoredBook.after_commit otherScope key ids book i hStored hIds
    hSelected hContracts hOtherCommit
  simpa only [otherScope, hSupplyOther, hDebtOther, hMatch.1, hMatch.2,
    Function.update_eq_self] using hUpdated

/-- Every market's finite account book agrees with the same controller storage
maps, projected at that market's distinct position key. -/
def StoredMarkets {markets accounts : Nat} (controller : Auth.ContractId)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (env : EnvState) (books : Fin markets → AccountShareBook accounts) : Prop :=
  ∀ market, StoredBook controller (positionKeys market) ids env (books market)

/-- Each modeled cache is the market snapshot actually read from pool storage.
Encoded market keys must be distinct when using this predicate inductively. -/
def StoredPoolMarkets {markets : Nat} (pool : Auth.ContractId)
    (keys : Fin markets → types.pool.HubAssetKey)
    (env : EnvState) (caches : Fin markets → market_cache.Cache) : Prop :=
  ∀ market, readAt env pool marketCodec (keys market) =
    ok (some (snapOf (caches market)))

/-- A successful pool write replaces the selected stored snapshot and leaves
every other encoded market slot unchanged. -/
theorem StoredPoolMarkets.after_write {markets : Nat}
    (pool : Auth.ContractId) (keys : Fin markets → types.pool.HubAssetKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (key : types.pool.HubAssetKey) (c' : market_cache.Cache)
    (env next : EnvState)
    (hStored : StoredPoolMarkets pool keys env caches)
    (hKeys : Function.Injective (fun m => marketCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hFits : (snapOf c').hub_asset.asset < 2^64)
    (hWrite : storageSetOn env pool marketCodec key (snapOf c') = ok next) :
    StoredPoolMarkets pool keys next (Function.update caches market c') := by
  intro other
  by_cases hSame : other = market
  · subst other
    simpa only [StoredPoolMarkets, Function.update_self, ← hKey] using
      (readAt_after_set hWrite (marketCodec_roundtrip (snapOf c') hFits))
  · have hNeKey : marketCodec.encodeKey (keys other) ≠ marketCodec.encodeKey key := by
      rw [hKey]
      intro heq
      exact hSame (hKeys heq)
    have hNeSlot : (⟨pool, .persistent, marketCodec.encodeKey (keys other)⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨pool, .persistent, marketCodec.encodeKey key⟩ := by
      intro heq
      exact hNeKey (congrArg Storage.Slot.key heq)
    have hFrame := readAt_frame (storageSetOn_preserves_ctx hWrite)
      (storageSetOn_preserves_other_slots hWrite _ hNeSlot)
    simpa only [Function.update_of_ne hSame] using hFrame.trans (hStored other)

/-- Writing a controller position map cannot change any pool-market snapshot
when controller and pool contracts have distinct IDs. -/
theorem StoredPoolMarkets.after_controller_write {markets : Nat}
    (controller pool : Auth.ContractId)
    (keys : Fin markets → types.pool.HubAssetKey)
    (caches : Fin markets → market_cache.Cache)
    (side : String) (account : Std.U64) (positions : PositionMap)
    {env next : EnvState}
    (hStored : StoredPoolMarkets pool keys env caches)
    (hContracts : controller ≠ pool)
    (hWrite : writeSide env controller side account positions = ok next) :
    StoredPoolMarkets pool keys next caches := by
  intro market
  have hNe : (⟨pool, .persistent, marketCodec.encodeKey (keys market)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨controller, .persistent, (sideCodec side).encodeKey account⟩ := by
    intro heq
    exact hContracts (congrArg Storage.Slot.contract heq).symm
  exact (writeSide_frame hWrite hNe).trans (hStored market)

/-- A net-settlement commit writes one pool snapshot and then both controller
position maps, without changing another market's stored pool snapshot. -/
theorem StoredPoolMarkets.after_account_commit {markets : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (keys : Fin markets → types.pool.HubAssetKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (env next : EnvState) (supply debt : PositionMap)
    (c' : market_cache.Cache)
    (hStored : StoredPoolMarkets scope.pool keys env caches)
    (hKeys : Function.Injective (fun m => marketCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hFits : (snapOf c').hub_asset.asset < 2^64)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitAccountMarket scope key env supply debt (snapOf c') = ok next) :
    StoredPoolMarkets scope.pool keys next (Function.update caches market c') := by
  unfold commitAccountMarket at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hPoolStored := StoredPoolMarkets.after_write scope.pool keys caches market key c'
    env afterPool hStored hKeys hKey hFits hPool
  have hSupplyStored := StoredPoolMarkets.after_controller_write scope.controller scope.pool
    keys (Function.update caches market c') "SupplyPositions" scope.account supply
    hPoolStored hContracts hSupply
  exact StoredPoolMarkets.after_controller_write scope.controller scope.pool keys
    (Function.update caches market c') "BorrowPositions" scope.account debt
    hSupplyStored hContracts hDebt

/-- A supply-only commit stores the selected pool cache and preserves every
other pool-market snapshot. -/
theorem StoredPoolMarkets.after_supply_commit {markets : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (keys : Fin markets → types.pool.HubAssetKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (env next : EnvState) (supply : PositionMap) (c' : market_cache.Cache)
    (hStored : StoredPoolMarkets scope.pool keys env caches)
    (hKeys : Function.Injective (fun m => marketCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hFits : (snapOf c').hub_asset.asset < 2^64)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitSupplyMarket scope key env supply (snapOf c') = ok next) :
    StoredPoolMarkets scope.pool keys next (Function.update caches market c') := by
  unfold commitSupplyMarket at hCommit
  obtain ⟨afterPool, hPool, hWrite⟩ := result_bind_ok hCommit
  have hPoolStored := StoredPoolMarkets.after_write scope.pool keys caches market key c'
    env afterPool hStored hKeys hKey hFits hPool
  exact StoredPoolMarkets.after_controller_write scope.controller scope.pool keys
    (Function.update caches market c') "SupplyPositions" scope.account supply
    hPoolStored hContracts hWrite

/-- A debt-only commit stores the selected pool cache and preserves every
other pool-market snapshot. -/
theorem StoredPoolMarkets.after_debt_commit {markets : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (keys : Fin markets → types.pool.HubAssetKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (env next : EnvState) (debt : PositionMap) (c' : market_cache.Cache)
    (hStored : StoredPoolMarkets scope.pool keys env caches)
    (hKeys : Function.Injective (fun m => marketCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hFits : (snapOf c').hub_asset.asset < 2^64)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitDebtMarket scope key env debt (snapOf c') = ok next) :
    StoredPoolMarkets scope.pool keys next (Function.update caches market c') := by
  unfold commitDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hWrite⟩ := result_bind_ok hCommit
  have hPoolStored := StoredPoolMarkets.after_write scope.pool keys caches market key c'
    env afterPool hStored hKeys hKey hFits hPool
  exact StoredPoolMarkets.after_controller_write scope.controller scope.pool keys
    (Function.update caches market c') "BorrowPositions" scope.account debt
    hPoolStored hContracts hWrite

/-- The projected credit collateral commit persists the selected pool cache
while preserving the stored snapshots of every other market. -/
theorem StoredPoolMarkets.after_credit_commit {markets : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (key : types.pool.HubAssetKey)
    (keys : Fin markets → types.pool.HubAssetKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (env next : EnvState) (debtorSupply receiverSupply : PositionMap)
    (c' : market_cache.Cache)
    (hStored : StoredPoolMarkets scope.pool keys env caches)
    (hKeys : Function.Injective (fun m => marketCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hFits : (snapOf c').hub_asset.asset < 2^64)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitCreditCollateral scope receiverId key env
      debtorSupply receiverSupply (snapOf c') = ok next) :
    StoredPoolMarkets scope.pool keys next (Function.update caches market c') := by
  unfold commitCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtor, hReceiver⟩ := result_bind_ok hCommit
  have hPoolStored := StoredPoolMarkets.after_write scope.pool keys caches market key c'
    env afterPool hStored hKeys hKey hFits hPool
  have hDebtorStored := StoredPoolMarkets.after_controller_write scope.controller scope.pool
    keys (Function.update caches market c') "SupplyPositions" scope.account debtorSupply
    hPoolStored hContracts hDebtor
  exact StoredPoolMarkets.after_controller_write scope.controller scope.pool keys
    (Function.update caches market c') "SupplyPositions" receiverId receiverSupply
    hDebtorStored hContracts hReceiver

/-- A one-market commit updates one entry of that market's stored book and
leaves every account entry in every other market's stored book unchanged. -/
theorem StoredMarkets.after_commit {markets accounts : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot committedSnapshot : types.pool.MarketStateSnapshot)
    (newSupply newDebt : Std.I128)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readSettlement scope key env = ok (supply, debt, beforeSnapshot))
    (hCommit : commitAccountMarket scope key env
      (replacePosition scope.positionKey newSupply supply)
      (replacePosition scope.positionKey newDebt debt) committedSnapshot = ok next) :
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account (newSupply.val, newDebt.val))) := by
  intro otherMarket
  by_cases hSame : otherMarket = market
  · subst otherMarket
    have hTarget := StoredBook.after_commit scope key ids (books market) account
      (hKey ▸ hStored market) hIds hAccount hContracts hCommit
    simpa only [StoredMarkets, Function.update_self, ← hKey,
      projectedShare_replaced] using hTarget
  · have hOtherKey : positionKeys otherMarket ≠ scope.positionKey := by
      rw [hKey]
      intro heq
      exact hSame (hKeys heq)
    have hOther := StoredBook.other_market_after_commit scope key
      (positionKeys otherMarket) ids (books otherMarket) account env next supply debt
      beforeSnapshot committedSnapshot newSupply newDebt hOtherKey
      (hStored otherMarket) hIds hAccount hContracts hRead hCommit
    simpa only [Function.update_of_ne hSame] using hOther

/-- The modeled settlement call preserves all other markets' stored account
books, including other positions inside the settled account's two maps. -/
theorem StoredMarkets.after_settlement {markets accounts : Nat}
    (scope : SettlementScope) (template : market_cache.Cache)
    (amount : Std.I128)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (result : types.pool.PoolNetSettleResult)
    (supply debt : PositionMap) (snapshot : types.pool.MarketStateSnapshot)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readSettlement scope template.hub_asset env = ok (supply, debt, snapshot))
    (hRun : settleFromStorage scope template amount env = ok (result, next)) :
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account (settlementShares result))) := by
  unfold settleFromStorage at hRun
  rw [hRead, bind_ok] at hRun
  obtain ⟨entry, hEntry, hRun⟩ := result_bind_ok hRun
  have hEntryKey : entry.hub_asset = template.hub_asset := by
    unfold settlementEntry at hEntry
    cases hS : lookup scope.positionKey supply <;>
      cases hD : lookup scope.positionKey debt <;>
      simp [hS, hD] at hEntry
    cases hEntry
    rfl
  obtain ⟨⟨r, committedSnapshot⟩, _, hRun⟩ := result_bind_ok hRun
  obtain ⟨committed, hCommit, hDone⟩ := result_bind_ok hRun
  simp only [ok.injEq, Prod.mk.injEq] at hDone
  obtain ⟨rfl, rfl⟩ := hDone
  rw [hEntryKey] at hCommit
  simpa only [settlementShares] using
    (StoredMarkets.after_commit scope template.hub_asset positionKeys ids books market account
      env committed supply debt snapshot committedSnapshot r.supply_position.scaled_amount
      r.debt_position.scaled_amount hStored hKeys hIds hKey hAccount hContracts hRead hCommit)

/-- Pool-only mutations, including index accrual and revenue booking, cannot
change any controller position-map read. -/
theorem StoredBook.after_pool_write {n : Nat}
    (controller pool : Auth.ContractId) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (book : AccountShareBook n)
    (key : types.pool.HubAssetKey) (snapshot : types.pool.MarketStateSnapshot)
    {env next : EnvState}
    (hStored : StoredBook controller positionKey ids env book)
    (hContracts : controller ≠ pool)
    (hWrite : storageSetOn env pool marketCodec key snapshot = ok next) :
    StoredBook controller positionKey ids next book := by
  intro i
  have hSupply := readSide_after_pool_write controller pool "SupplyPositions"
    (ids i) key snapshot hContracts hWrite
  have hDebt := readSide_after_pool_write controller pool "BorrowPositions"
    (ids i) key snapshot hContracts hWrite
  simpa only [readAccountShares, hSupply, hDebt] using hStored i

/-- A pool-market storage write leaves every controller account's shares in
every enumerated market unchanged. -/
theorem StoredMarkets.after_pool_write {markets accounts : Nat}
    (controller pool : Auth.ContractId)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (key : types.pool.HubAssetKey) (snapshot : types.pool.MarketStateSnapshot)
    {env next : EnvState}
    (hStored : StoredMarkets controller positionKeys ids env books)
    (hContracts : controller ≠ pool)
    (hWrite : storageSetOn env pool marketCodec key snapshot = ok next) :
    StoredMarkets controller positionKeys ids next books := by
  intro market
  exact StoredBook.after_pool_write controller pool (positionKeys market) ids
    (books market) key snapshot (hStored market) hContracts hWrite

/-- Accrual can change indexes and mint equal revenue/supply shares while all
enumerated account positions remain unchanged in controller storage. -/
theorem index_update_preserves_stored_reconciliation {n : Nat}
    (controller pool : Auth.ContractId) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (book : AccountShareBook n)
    (key : types.pool.HubAssetKey) (c c' : market_cache.Cache)
    (env next : EnvState)
    (hContracts : controller ≠ pool)
    (hBook : SharesReconcile c book)
    (hStored : StoredBook controller positionKey ids env book)
    (hDomain : AccrualDomain c)
    (hRun : interest.global_sync () c = ok c')
    (hWrite : storageSetOn env pool marketCodec key (snapOf c') = ok next) :
    SharesReconcile c' book ∧ StoredBook controller positionKey ids next book ∧
      c'.cash = c.cash := by
  have hReconcile := global_sync_reconciles () c book hBook hDomain
  rw [hRun] at hReconcile
  have hSpec := global_sync_spec () c hDomain
  rw [hRun] at hSpec
  have hCash : c'.cash = c.cash := by
    have hPost := by simpa using hSpec
    rcases hPost with ⟨_, hEq⟩ | ⟨_, _, mid, hChunk, _, hEq⟩
    · rw [hEq]
    · obtain ⟨_, _, _, _, _, _, _, _, _, hCache⟩ := hChunk
      rw [hEq, hCache]
  exact ⟨by simpa using hReconcile,
    StoredBook.after_pool_write controller pool positionKey ids book key (snapOf c')
      hStored hContracts hWrite, hCash⟩

/-- Pool revenue claims burn protocol-owned shares and debit only the paid cash.
Controller account maps still read as the same reconciled book. The outbound
SAC transfer and controller-to-accumulator forwarding are separate host flows. -/
theorem revenue_claim_preserves_stored_reconciliation {n : Nat}
    (controller pool : Auth.ContractId) (positionKey : RuntimeVal)
    (ids : Fin n → Std.U64) (book : AccountShareBook n)
    (key : types.pool.HubAssetKey) (c : market_cache.Cache)
    (env next : EnvState) (out : ops.revenue.RevenueOutcome)
    (hContracts : controller ≠ pool)
    (hBook : SharesReconcile c book)
    (hStored : StoredBook controller positionKey ids env book)
    (hSync : ops.synced_market () key = ok c)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 27)
    (hValue : ValueCeil c)
    (hRun : ops.revenue.accounting () key = ok out)
    (hWrite : storageSetOn env pool marketCodec key (snapOf out.cache) = ok next) :
    SharesReconcile out.cache book ∧
    StoredBook controller positionKey ids next book ∧
    out.cache.cash.val = c.cash.val - out.mutation.actual_amount.val := by
  obtain ⟨hRecon, _, hCash⟩ :=
    revenue_reconciles () key c book hBook hSync hInv hDecimals hValue out hRun
  exact ⟨hRecon,
    StoredBook.after_pool_write controller pool positionKey ids book key (snapOf out.cache)
      hStored hContracts hWrite,
    hCash⟩

/-- Index accrual preserves exact share reconciliation in every enumerated
market and leaves every account's stored shares unchanged. -/
theorem index_update_preserves_all_markets {markets accounts : Nat}
    (controller pool : Auth.ContractId)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (key : types.pool.HubAssetKey)
    (env next : EnvState) (c' : market_cache.Cache)
    (hContracts : controller ≠ pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hKey : key = poolKeys market)
    (hFits : (snapOf c').hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets pool poolKeys env caches)
    (hDomain : AccrualDomain (caches market))
    (hRun : interest.global_sync () (caches market) = ok c')
    (hWrite : storageSetOn env pool marketCodec key (snapOf c') = ok next) :
    MarketsReconcile (Function.update caches market c') books ∧
    StoredMarkets controller positionKeys ids next books ∧
    StoredPoolMarkets pool poolKeys next (Function.update caches market c') ∧
    c'.cash = (caches market).cash := by
  obtain ⟨hRecon, _, hCash⟩ :=
    index_update_preserves_stored_reconciliation controller pool
      (positionKeys market) ids (books market) key (caches market) c' env next
      hContracts (hAll market) (hStored market) hDomain hRun hWrite
  exact ⟨by simpa only [Function.update_eq_self] using
      hAll.update market c' (books market) hRecon,
    StoredMarkets.after_pool_write controller pool positionKeys ids books key
      (snapOf c') hStored hContracts hWrite,
    StoredPoolMarkets.after_write pool poolKeys caches market key c' env next
      hStoredPool hPoolKeys hKey hFits hWrite, hCash⟩

theorem global_sync_preserves_hub_asset (c c' : market_cache.Cache)
    (hDomain : AccrualDomain c)
    (hRun : interest.global_sync () c = ok c') :
    c'.hub_asset = c.hub_asset := by
  have hSpec := global_sync_spec () c hDomain
  rw [hRun] at hSpec
  have hPost := by simpa using hSpec
  rcases hPost with ⟨_, hEq⟩ | ⟨_, _, mid, hChunk, _, hEq⟩
  · rw [hEq]
  · obtain ⟨_, _, _, _, _, _, _, _, _, hCache⟩ := hChunk
    rw [hEq, hCache]

theorem global_sync_preserves_poolInv_and_params (c c' : market_cache.Cache)
    (hInv : PoolInv c) (hRates : PoolAeneas.RatesProofs.ValidRateModel c.params)
    (hRun : interest.global_sync () c = ok c') :
    PoolInv c' ∧ c'.params = c.params := by
  have hSpec := global_sync_spec () c (AccrualDomain.of_poolInv hInv hRates)
  rw [hRun] at hSpec
  have hPost := by simpa using hSpec
  rcases hPost with ⟨_, hEq⟩ | ⟨_, _, mid, hChunk, _, hEq⟩
  · rw [hEq]; exact ⟨hInv, rfl⟩
  · obtain ⟨hShares, hBiLo, hBiHi, hSiLo, hSiHi, _, _, _, _, hCache⟩ := hChunk
    have hCash : mid.cash = c.cash := by rw [hCache]
    have hParams : mid.params = c.params := by rw [hCache]
    rw [hEq]
    exact ⟨⟨by simpa [SharesInv] using hShares,
      by simpa [hCash] using hInv.cash,
      by simpa using le_trans hInv.si_lo hSiLo,
      by simpa using hSiHi,
      by simpa using le_trans hInv.bi_lo hBiLo,
      by simpa using hBiHi⟩,
      by simp [hParams]⟩

/-- A successful sync advances the stored accrual timestamp to the current
ledger time when the ledger clock has not gone backwards. -/
theorem global_sync_current_timestamp (c synced : market_cache.Cache)
    (hDomain : AccrualDomain c)
    (hClock : c.last_timestamp.val ≤ c.current_timestamp.val)
    (hRun : interest.global_sync () c = ok synced) :
    synced.last_timestamp = synced.current_timestamp := by
  have hSpec := global_sync_spec () c hDomain
  rw [hRun] at hSpec
  have hPost := by simpa using hSpec
  rcases hPost with ⟨hNoop, hEq⟩ | ⟨_, hTime, mid, hChunk, _, hEq⟩
  · rw [hEq]
    exact UScalar.eq_of_val_eq (by omega)
  · rw [hEq]

/-- Accrual before an action mints the same number of supplied and protocol
revenue shares. It changes neither debt shares nor cash. -/
theorem global_sync_accounting_delta (c synced : market_cache.Cache)
    (hDomain : AccrualDomain c)
    (hRun : interest.global_sync () c = ok synced) :
    synced.supplied.val - c.supplied.val =
      synced.revenue.val - c.revenue.val ∧
    synced.borrowed = c.borrowed ∧ synced.cash = c.cash := by
  have hSpec := global_sync_spec () c hDomain
  rw [hRun] at hSpec
  have hPost := by simpa using hSpec
  rcases hPost with ⟨_, hEq⟩ | ⟨_, _, mid, hChunk, _, hEq⟩
  · rw [hEq]
    exact ⟨by omega, rfl, rfl⟩
  · obtain ⟨_, _, _, _, _, sh, _, hRevenue, hSupply, hCache⟩ := hChunk
    have hBorrowed : mid.borrowed = c.borrowed := by rw [hCache]
    have hCash : mid.cash = c.cash := by rw [hCache]
    rw [hEq]
    refine ⟨?_, by simpa using hBorrowed, by simpa using hCash⟩
    change mid.supplied.val - c.supplied.val =
      mid.revenue.val - c.revenue.val
    omega

/-- A stateful sequence of the extracted per-market accrual calculation and
the corresponding modeled pool-state commit. The tail starts from the actual
post-write host state, including when a market key repeats. -/
inductive IndexBatchTrace {markets : Nat} (pool : Auth.ContractId)
    (poolKeys : Fin markets → types.pool.HubAssetKey) :
    EnvState → (Fin markets → market_cache.Cache) → List (Fin markets) →
    EnvState → (Fin markets → market_cache.Cache) → Prop where
  | nil (env : EnvState) (caches : Fin markets → market_cache.Cache) :
      IndexBatchTrace pool poolKeys env caches [] env caches
  | cons {env next final : EnvState}
      {caches finalCaches : Fin markets → market_cache.Cache}
      {market : Fin markets} {rest : List (Fin markets)} {c' : market_cache.Cache}
      (hRun : interest.global_sync () (caches market) = ok c')
      (hWrite : storageSetOn env pool marketCodec (poolKeys market) (snapOf c') = ok next)
      (tail : IndexBatchTrace pool poolKeys next (Function.update caches market c')
        rest final finalCaches) :
      IndexBatchTrace pool poolKeys env caches (market :: rest) final finalCaches

/-- A concrete host execution exists for any finite index-update list when
every selected market is already current and the transaction permits writes.
This witnesses repeated and interleaved writes without assuming a trace. -/
theorem IndexBatchTrace.noop_exists {markets : Nat}
    (pool : Auth.ContractId) (poolKeys : Fin markets → types.pool.HubAssetKey)
    (caches : Fin markets → market_cache.Cache)
    (marketsToUpdate : List (Fin markets)) (env : EnvState)
    (hCurrent : ∀ market,
      (caches market).current_timestamp.val ≤ (caches market).last_timestamp.val)
    (hRW : ∀ slot, env.ctx.storage.footprint slot = some .readWrite) :
    ∃ final,
      IndexBatchTrace pool poolKeys env caches marketsToUpdate final caches := by
  induction marketsToUpdate generalizing env with
  | nil => exact ⟨env, .nil env caches⟩
  | cons market rest ih =>
    have hRun := global_sync_noop () (caches market) (hCurrent market)
    obtain ⟨next, hWrite, hCtx, _, _, _, _⟩ :=
      ConcreteWitness.storageSetOn_ok env pool marketCodec (poolKeys market)
        (snapOf (caches market)) hRW
    have hRWNext : ∀ slot, next.ctx.storage.footprint slot = some .readWrite := by
      intro slot; rw [hCtx]; exact hRW slot
    obtain ⟨final, hTail⟩ := ih next hRWNext
    exact ⟨final, .cons hRun hWrite
      (by simpa only [Function.update_eq_self] using hTail)⟩

/-- Accrual-domain markets admit an actual finite modeled batch execution,
including elapsed-time accrual and repeated keys. The successful sync result
is obtained from the extracted `global_sync` specification at each step. -/
theorem IndexBatchTrace.exists_of_poolInv {markets : Nat}
    (pool : Auth.ContractId) (poolKeys : Fin markets → types.pool.HubAssetKey)
    (marketsToUpdate : List (Fin markets)) :
    ∀ (env : EnvState) (caches : Fin markets → market_cache.Cache),
      (∀ market, PoolInv (caches market)) →
      (∀ market, PoolAeneas.RatesProofs.ValidRateModel (caches market).params) →
      (∀ slot, env.ctx.storage.footprint slot = some .readWrite) →
      ∃ final finalCaches,
        IndexBatchTrace pool poolKeys env caches marketsToUpdate final finalCaches := by
  induction marketsToUpdate with
  | nil =>
    intro env caches _ _ _
    exact ⟨env, caches, .nil env caches⟩
  | cons market rest ih =>
    intro env caches hInv hRates hRW
    have hDomain : AccrualDomain (caches market) :=
      AccrualDomain.of_poolInv (hInv market) (hRates market)
    obtain ⟨c', hRun, _⟩ :=
      PoolAeneas.Proofs.spec_imp_eq_ok (global_sync_spec () (caches market) hDomain)
    obtain ⟨hInv', hParams'⟩ :=
      global_sync_preserves_poolInv_and_params (caches market) c'
        (hInv market) (hRates market) hRun
    have hRates' : PoolAeneas.RatesProofs.ValidRateModel c'.params := by
      rw [hParams']; exact hRates market
    obtain ⟨next, hWrite, hCtx, _, _, _, _⟩ :=
      ConcreteWitness.storageSetOn_ok env pool marketCodec (poolKeys market)
        (snapOf c') hRW
    have hRWNext : ∀ slot, next.ctx.storage.footprint slot = some .readWrite := by
      intro slot; rw [hCtx]; exact hRW slot
    have hInvNext : ∀ m, PoolInv ((Function.update caches market c') m) := by
      intro m
      by_cases hSame : m = market
      · subst m; simpa only [Function.update_self] using hInv'
      · simpa only [Function.update_of_ne hSame] using hInv m
    have hRatesNext : ∀ m,
        PoolAeneas.RatesProofs.ValidRateModel ((Function.update caches market c') m).params := by
      intro m
      by_cases hSame : m = market
      · subst m; simpa only [Function.update_self] using hRates'
      · simpa only [Function.update_of_ne hSame] using hRates m
    obtain ⟨final, finalCaches, hTail⟩ :=
      ih next (Function.update caches market c') hInvNext hRatesNext hRWNext
    exact ⟨final, finalCaches, .cons hRun hWrite hTail⟩

/-- Any finite index-update sequence preserves the account book, all stored
market snapshots, and each market's cash. A repeated key uses the cache and
host state committed by the preceding occurrence. -/
theorem IndexBatchTrace.preserves_all_markets {markets accounts : Nat}
    (controller pool tokenId : Auth.ContractId)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (hContracts : controller ≠ pool)
    (hPoolToken : pool ≠ tokenId)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hAssetsFit : ∀ market, (poolKeys market).asset < 2^64)
    {env final : EnvState} {caches finalCaches : Fin markets → market_cache.Cache}
    {marketsToUpdate : List (Fin markets)}
    (hTrace : IndexBatchTrace pool poolKeys env caches marketsToUpdate final finalCaches)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets pool poolKeys env caches)
    (hPoolInv : ∀ market, PoolInv (caches market))
    (hRates : ∀ market, PoolAeneas.RatesProofs.ValidRateModel (caches market).params)
    (hValue : ∀ market, ValueCeil (caches market))
    (hKeyed : ∀ market, (caches market).hub_asset = poolKeys market) :
    MarketsReconcile finalCaches books ∧
    StoredMarkets controller positionKeys ids final books ∧
    StoredPoolMarkets pool poolKeys final finalCaches ∧
    (∀ market, PoolInv (finalCaches market)) ∧
    (∀ market, PoolAeneas.RatesProofs.ValidRateModel (finalCaches market).params) ∧
    (∀ market, ValueCeil (finalCaches market)) ∧
    (∀ market, (finalCaches market).hub_asset = poolKeys market) ∧
    (∀ market, (finalCaches market).cash = (caches market).cash) ∧
    ∀ owner, sacBalOf tokenId final.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  induction hTrace with
  | nil => exact ⟨hAll, hStored, hStoredPool, hPoolInv, hRates, hValue,
      hKeyed, fun _ => rfl, fun _ => rfl⟩
  | @cons env next final caches finalCaches market rest c' hRun hWrite tail ih =>
    have hDomain : AccrualDomain (caches market) :=
      AccrualDomain.of_poolInv (hPoolInv market) (hRates market)
    obtain ⟨hInv', hParams'⟩ :=
      global_sync_preserves_poolInv_and_params (caches market) c'
        (hPoolInv market) (hRates market) hRun
    have hRates' : PoolAeneas.RatesProofs.ValidRateModel c'.params := by
      rw [hParams']; exact hRates market
    have hValue' : ValueCeil c' := by
      have hSpec := global_sync_keeps_ceiling () (caches market) hDomain (hValue market)
      rw [hRun] at hSpec
      simpa using hSpec
    have hKey' : c'.hub_asset = poolKeys market :=
      (global_sync_preserves_hub_asset (caches market) c' hDomain hRun).trans (hKeyed market)
    have hFits : (snapOf c').hub_asset.asset < 2^64 := by
      simpa only [snapOf, hKey'] using hAssetsFit market
    obtain ⟨hAll1, hStored1, hPool1, hCash1⟩ :=
      index_update_preserves_all_markets controller pool poolKeys positionKeys ids
        caches books market (poolKeys market) env next c'
        hContracts hPoolKeys rfl hFits hAll hStored hStoredPool hDomain hRun hWrite
    have hPoolInv1 : ∀ m, PoolInv ((Function.update caches market c') m) := by
      intro m
      by_cases hSame : m = market
      · subst m; simpa only [Function.update_self] using hInv'
      · simpa only [Function.update_of_ne hSame] using hPoolInv m
    have hRates1 : ∀ m, PoolAeneas.RatesProofs.ValidRateModel ((Function.update caches market c') m).params := by
      intro m
      by_cases hSame : m = market
      · subst m; simpa only [Function.update_self] using hRates'
      · simpa only [Function.update_of_ne hSame] using hRates m
    have hValue1 : ∀ m, ValueCeil ((Function.update caches market c') m) := by
      intro m
      by_cases hSame : m = market
      · subst m; simpa only [Function.update_self] using hValue'
      · simpa only [Function.update_of_ne hSame] using hValue m
    have hKeyed1 : ∀ m, ((Function.update caches market c') m).hub_asset = poolKeys m := by
      intro m
      by_cases hSame : m = market
      · subst m
        simpa only [Function.update_self] using hKey'
      · simpa only [Function.update_of_ne hSame] using hKeyed m
    obtain ⟨hAllF, hStoredF, hPoolF, hInvF, hRatesF, hValueF, hKeyedF, hCashF, hBalF⟩ :=
      ih hAll1 hStored1 hPool1 hPoolInv1 hRates1 hValue1 hKeyed1
    refine ⟨hAllF, hStoredF, hPoolF, hInvF, hRatesF, hValueF, hKeyedF, ?_, ?_⟩
    · intro m
      by_cases hSame : m = market
      · subst m
        exact (hCashF market).trans (by simpa only [Function.update_self] using hCash1)
      · simpa only [Function.update_of_ne hSame] using hCashF m
    · intro owner
      exact (hBalF owner).trans
        (storageSetOn_preserves_sacBal hPoolToken hWrite owner)

/-- Construct and verify the full modeled index-update batch from a valid
initial market book and writable host context. No execution trace or successful
sync result is assumed: both are constructed from the extracted sync proof and
the Soroban host storage-write witness. -/
theorem index_batch_exists_and_preserves_all_markets {markets accounts : Nat}
    (controller pool tokenId : Auth.ContractId)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (env : EnvState) (caches : Fin markets → market_cache.Cache)
    (marketsToUpdate : List (Fin markets))
    (hContracts : controller ≠ pool) (hPoolToken : pool ≠ tokenId)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hAssetsFit : ∀ market, (poolKeys market).asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets pool poolKeys env caches)
    (hPoolInv : ∀ market, PoolInv (caches market))
    (hRates : ∀ market, PoolAeneas.RatesProofs.ValidRateModel (caches market).params)
    (hValue : ∀ market, ValueCeil (caches market))
    (hKeyed : ∀ market, (caches market).hub_asset = poolKeys market)
    (hRW : ∀ slot, env.ctx.storage.footprint slot = some .readWrite) :
    ∃ final finalCaches,
      IndexBatchTrace pool poolKeys env caches marketsToUpdate final finalCaches ∧
      MarketsReconcile finalCaches books ∧
      StoredMarkets controller positionKeys ids final books ∧
      StoredPoolMarkets pool poolKeys final finalCaches ∧
      (∀ market, PoolInv (finalCaches market)) ∧
      (∀ market, PoolAeneas.RatesProofs.ValidRateModel (finalCaches market).params) ∧
      (∀ market, ValueCeil (finalCaches market)) ∧
      (∀ market, (finalCaches market).hub_asset = poolKeys market) ∧
      (∀ market, (finalCaches market).cash = (caches market).cash) ∧
      ∀ owner, sacBalOf tokenId final.state.store owner =
        sacBalOf tokenId env.state.store owner := by
  obtain ⟨final, finalCaches, hTrace⟩ :=
    IndexBatchTrace.exists_of_poolInv pool poolKeys marketsToUpdate env caches
      hPoolInv hRates hRW
  obtain ⟨hRecon, hStored', hPoolStored', hInv', hRates', hValue', hKeyed', hCash', hBal'⟩ :=
    hTrace.preserves_all_markets controller pool tokenId poolKeys positionKeys ids books
      hContracts hPoolToken hPoolKeys hAssetsFit hAll hStored hStoredPool
      hPoolInv hRates hValue hKeyed
  exact ⟨final, finalCaches, hTrace, hRecon, hStored', hPoolStored',
    hInv', hRates', hValue', hKeyed', hCash', hBal'⟩

/-- Claiming protocol-owned revenue leaves account positions untouched and
preserves reconciliation across every enumerated market. -/
theorem revenue_claim_preserves_all_markets {markets accounts : Nat}
    (controller pool : Auth.ContractId)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (key : types.pool.HubAssetKey)
    (env next : EnvState) (out : ops.revenue.RevenueOutcome)
    (hContracts : controller ≠ pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hKey : key = poolKeys market)
    (hFits : (snapOf out.cache).hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets pool poolKeys env caches)
    (hSync : ops.synced_market () key = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 27)
    (hValue : ValueCeil (caches market))
    (hRun : ops.revenue.accounting () key = ok out)
    (hWrite : storageSetOn env pool marketCodec key (snapOf out.cache) = ok next) :
    MarketsReconcile (Function.update caches market out.cache) books ∧
    StoredMarkets controller positionKeys ids next books ∧
    StoredPoolMarkets pool poolKeys next (Function.update caches market out.cache) ∧
    out.cache.cash.val = (caches market).cash.val - out.mutation.actual_amount.val := by
  obtain ⟨hRecon, _, hCash⟩ :=
    revenue_claim_preserves_stored_reconciliation controller pool
      (positionKeys market) ids (books market) key (caches market) env next out
      hContracts (hAll market) (hStored market) hSync hInv hDecimals hValue
      hRun hWrite
  exact ⟨by simpa only [Function.update_eq_self] using
      hAll.update market out.cache (books market) hRecon,
    StoredMarkets.after_pool_write controller pool positionKeys ids books key
      (snapOf out.cache) hStored hContracts hWrite,
    StoredPoolMarkets.after_write pool poolKeys caches market key out.cache env next
      hStoredPool hPoolKeys hKey hFits hWrite, hCash⟩

/-- Recapitalization changes only pool cash; it preserves every account share
and exact share reconciliation across all enumerated markets. -/
theorem recapitalize_preserves_all_markets {markets accounts : Nat}
    (controller pool : Auth.ContractId)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (key : types.pool.HubAssetKey)
    (amount : Std.I128) (env next : EnvState)
    (out : ops.recapitalize.RecapitalizationOutcome)
    (hContracts : controller ≠ pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hKey : key = poolKeys market)
    (hFits : (snapOf out.cache).hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets pool poolKeys env caches)
    (hSync : ops.synced_market () key = ok (caches market))
    (hInv : PoolInv (caches market))
    (hRun : ops.recapitalize.accounting () key amount = ok out)
    (hWrite : storageSetOn env pool marketCodec key (snapOf out.cache) = ok next) :
    MarketsReconcile (Function.update caches market out.cache) books ∧
    StoredMarkets controller positionKeys ids next books ∧
    StoredPoolMarkets pool poolKeys next (Function.update caches market out.cache) ∧
    out.cache.cash.val = (caches market).cash.val + out.mutation.actual_amount.val ∧
    amount.val = out.mutation.actual_amount.val + out.refund.val := by
  obtain ⟨hRecon, _, hCash, hSplit⟩ :=
    recapitalize_reconciles () key amount (caches market) (books market)
      (hAll market) hSync hInv out hRun
  exact ⟨by simpa only [Function.update_eq_self] using
      hAll.update market out.cache (books market) hRecon,
    StoredMarkets.after_pool_write controller pool positionKeys ids books key
      (snapOf out.cache) hStored hContracts hWrite,
    StoredPoolMarkets.after_write pool poolKeys caches market key out.cache env next
      hStoredPool hPoolKeys hKey hFits hWrite, hCash, hSplit⟩

private theorem readAccountShares_supply_only {before after : EnvState}
    (controller : Auth.ContractId) (positionKey : RuntimeVal) (account : Std.U64)
    (newSupply : PositionMap) (old : Int × Int)
    (hSupply : readSide after controller "SupplyPositions" account = ok newSupply)
    (hDebt : readSide after controller "BorrowPositions" account =
      readSide before controller "BorrowPositions" account)
    (hOld : readAccountShares controller positionKey account before = ok old) :
    readAccountShares controller positionKey account after =
      ok (projectedShare positionKey newSupply, old.2) := by
  unfold readAccountShares at hOld ⊢
  obtain ⟨oldSupply, _, hOld⟩ := result_bind_ok hOld
  obtain ⟨oldDebt, hOldDebt, hOld⟩ := result_bind_ok hOld
  simp only [ok.injEq] at hOld
  have hDebtValue := congrArg Prod.snd hOld
  rw [hSupply, bind_ok, hDebt, hOldDebt, bind_ok]
  have hDebtVal : projectedShare positionKey oldDebt = old.2 := by
    simpa only [Prod.snd] using hDebtValue
  rw [hDebtVal]

/-- A supply-only commit changes exactly the selected account's supply share
in the finite stored book. Its debt share and every other account stay fixed. -/
theorem StoredBook.after_supply_commit {n : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (ids : Fin n → Std.U64) (book : AccountShareBook n) (i : Fin n)
    {env next : EnvState} {supply : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hStored : StoredBook scope.controller scope.positionKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitSupplyMarket scope key env supply snapshot = ok next) :
    StoredBook scope.controller scope.positionKey ids next
      (Function.update book i (projectedShare scope.positionKey supply, (book i).2)) := by
  unfold commitSupplyMarket at hCommit
  obtain ⟨afterPool, hPool, hWrite⟩ := result_bind_ok hCommit
  intro j
  have hDebtWrite := readSide_after_other_side_write scope.controller
    scope.account (ids j) supply false hWrite
  simp only [Bool.false_eq_true, ↓reduceIte] at hDebtWrite
  have hDebtPool := readSide_after_pool_write scope.controller scope.pool
    "BorrowPositions" (ids j) key snapshot hContracts hPool
  have hDebtFrame : readSide next scope.controller "BorrowPositions" (ids j) =
      readSide env scope.controller "BorrowPositions" (ids j) :=
    hDebtWrite.trans hDebtPool
  by_cases hSame : j = i
  · subst j
    have hSupplyRead := readSide_after_write hWrite
    have hSelectedRead := readAccountShares_supply_only scope.controller
      scope.positionKey scope.account supply (book i) hSupplyRead
      (by simpa only [hSelected] using hDebtFrame)
      (by simpa only [hSelected] using hStored i)
    simpa only [hSelected, Function.update_self] using hSelectedRead
  · have hOther : scope.account ≠ ids j := by
      intro heq
      exact hSame (hIds (hSelected.trans heq)).symm
    have hSupplyWrite := readSide_after_other_account_write scope.controller
      "SupplyPositions" scope.account (ids j) supply hOther hWrite
    have hSupplyPool := readSide_after_pool_write scope.controller scope.pool
      "SupplyPositions" (ids j) key snapshot hContracts hPool
    have hSupplyFrame : readSide next scope.controller "SupplyPositions" (ids j) =
        readSide env scope.controller "SupplyPositions" (ids j) :=
      hSupplyWrite.trans hSupplyPool
    simpa only [Function.update_of_ne hSame, readAccountShares,
      hSupplyFrame, hDebtFrame] using hStored j

private theorem readAccountShares_debt_only {before after : EnvState}
    (controller : Auth.ContractId) (positionKey : RuntimeVal) (account : Std.U64)
    (newDebt : PositionMap) (old : Int × Int)
    (hSupply : readSide after controller "SupplyPositions" account =
      readSide before controller "SupplyPositions" account)
    (hDebt : readSide after controller "BorrowPositions" account = ok newDebt)
    (hOld : readAccountShares controller positionKey account before = ok old) :
    readAccountShares controller positionKey account after =
      ok (old.1, projectedShare positionKey newDebt) := by
  unfold readAccountShares at hOld ⊢
  obtain ⟨oldSupply, hOldSupply, hOld⟩ := result_bind_ok hOld
  obtain ⟨oldDebt, _, hOld⟩ := result_bind_ok hOld
  simp only [ok.injEq] at hOld
  have hSupplyValue := congrArg Prod.fst hOld
  rw [hSupply, hOldSupply, bind_ok, hDebt, bind_ok]
  have hSupplyVal : projectedShare positionKey oldSupply = old.1 := by
    simpa only [Prod.fst] using hSupplyValue
  rw [hSupplyVal]

/-- A debt-only commit changes exactly the selected account's debt share in
the finite stored book. Its supply share and every other account stay fixed. -/
theorem StoredBook.after_debt_commit {n : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (ids : Fin n → Std.U64) (book : AccountShareBook n) (i : Fin n)
    {env next : EnvState} {debt : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hStored : StoredBook scope.controller scope.positionKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitDebtMarket scope key env debt snapshot = ok next) :
    StoredBook scope.controller scope.positionKey ids next
      (Function.update book i ((book i).1, projectedShare scope.positionKey debt)) := by
  unfold commitDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hWrite⟩ := result_bind_ok hCommit
  intro j
  have hSupplyWrite := readSide_after_other_side_write scope.controller
    scope.account (ids j) debt true hWrite
  simp at hSupplyWrite
  have hSupplyPool := readSide_after_pool_write scope.controller scope.pool
    "SupplyPositions" (ids j) key snapshot hContracts hPool
  have hSupplyFrame : readSide next scope.controller "SupplyPositions" (ids j) =
      readSide env scope.controller "SupplyPositions" (ids j) :=
    hSupplyWrite.trans hSupplyPool
  by_cases hSame : j = i
  · subst j
    have hDebtRead := readSide_after_write hWrite
    have hSelectedRead := readAccountShares_debt_only scope.controller
      scope.positionKey scope.account debt (book i)
      (by simpa only [hSelected] using hSupplyFrame) hDebtRead
      (by simpa only [hSelected] using hStored i)
    simpa only [hSelected, Function.update_self] using hSelectedRead
  · have hOther : scope.account ≠ ids j := by
      intro heq
      exact hSame (hIds (hSelected.trans heq)).symm
    have hDebtWrite := readSide_after_other_account_write scope.controller
      "BorrowPositions" scope.account (ids j) debt hOther hWrite
    have hDebtPool := readSide_after_pool_write scope.controller scope.pool
      "BorrowPositions" (ids j) key snapshot hContracts hPool
    have hDebtFrame : readSide next scope.controller "BorrowPositions" (ids j) =
        readSide env scope.controller "BorrowPositions" (ids j) :=
      hDebtWrite.trans hDebtPool
    simpa only [Function.update_of_ne hSame, readAccountShares,
      hSupplyFrame, hDebtFrame] using hStored j

/-- Replacing one supply position before a supply-only commit preserves the
stored book projected at every other market key. -/
theorem StoredBook.other_market_after_supply_commit {n : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (otherKey : RuntimeVal) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot committedSnapshot : types.pool.MarketStateSnapshot)
    (newSupply : Std.I128)
    (hOtherKey : otherKey ≠ scope.positionKey)
    (hStored : StoredBook scope.controller otherKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readSettlement scope key env = ok (supply, debt, beforeSnapshot))
    (hCommit : commitSupplyMarket scope key env
      (replacePosition scope.positionKey newSupply supply) committedSnapshot = ok next) :
    StoredBook scope.controller otherKey ids next book := by
  let otherScope : SettlementScope := { scope with positionKey := otherKey }
  have hOtherRead : readSettlement otherScope key env = ok (supply, debt, beforeSnapshot) := by
    simpa [otherScope, readSettlement] using hRead
  have hMatch := StoredBook.selected_matches_read otherScope key ids env book i supply debt
    beforeSnapshot hSelected hStored hOtherRead
  have hSupplyOther : projectedShare otherKey
      (replacePosition scope.positionKey newSupply supply) = projectedShare otherKey supply := by
    simp [projectedShare, lookup_other_after_replace, hOtherKey]
  have hOtherCommit : commitSupplyMarket otherScope key env
      (replacePosition scope.positionKey newSupply supply) committedSnapshot = ok next := by
    simpa [otherScope, commitSupplyMarket] using hCommit
  have hUpdated := StoredBook.after_supply_commit otherScope key ids book i
    hStored hIds hSelected hContracts hOtherCommit
  simpa only [otherScope, hSupplyOther, hMatch.1, Function.update_eq_self]
    using hUpdated

/-- Replacing one debt position before a debt-only commit preserves the
stored book projected at every other market key. -/
theorem StoredBook.other_market_after_debt_commit {n : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (otherKey : RuntimeVal) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot committedSnapshot : types.pool.MarketStateSnapshot)
    (newDebt : Std.I128)
    (hOtherKey : otherKey ≠ scope.positionKey)
    (hStored : StoredBook scope.controller otherKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readSettlement scope key env = ok (supply, debt, beforeSnapshot))
    (hCommit : commitDebtMarket scope key env
      (replacePosition scope.positionKey newDebt debt) committedSnapshot = ok next) :
    StoredBook scope.controller otherKey ids next book := by
  let otherScope : SettlementScope := { scope with positionKey := otherKey }
  have hOtherRead : readSettlement otherScope key env = ok (supply, debt, beforeSnapshot) := by
    simpa [otherScope, readSettlement] using hRead
  have hMatch := StoredBook.selected_matches_read otherScope key ids env book i supply debt
    beforeSnapshot hSelected hStored hOtherRead
  have hDebtOther : projectedShare otherKey
      (replacePosition scope.positionKey newDebt debt) = projectedShare otherKey debt := by
    simp [projectedShare, lookup_other_after_replace, hOtherKey]
  have hOtherCommit : commitDebtMarket otherScope key env
      (replacePosition scope.positionKey newDebt debt) committedSnapshot = ok next := by
    simpa [otherScope, commitDebtMarket] using hCommit
  have hUpdated := StoredBook.after_debt_commit otherScope key ids book i
    hStored hIds hSelected hContracts hOtherCommit
  simpa only [otherScope, hDebtOther, hMatch.2, Function.update_eq_self]
    using hUpdated

/-- A production-shaped supply-only commit changes one account entry in one
market and preserves the stored books of every other market. -/
theorem StoredMarkets.after_supply_commit {markets accounts : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot committedSnapshot : types.pool.MarketStateSnapshot)
    (newSupply : Std.I128)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readSettlement scope key env = ok (supply, debt, beforeSnapshot))
    (hCommit : commitSupplyMarket scope key env
      (replacePosition scope.positionKey newSupply supply) committedSnapshot = ok next) :
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account
          (newSupply.val, (books market account).2))) := by
  intro otherMarket
  by_cases hSame : otherMarket = market
  · subst otherMarket
    have hTarget := StoredBook.after_supply_commit scope key ids (books market) account
      (hKey ▸ hStored market) hIds hAccount hContracts hCommit
    simpa only [Function.update_self, ← hKey, projectedShare_replaced] using hTarget
  · have hOtherKey : positionKeys otherMarket ≠ scope.positionKey := by
      rw [hKey]
      intro heq
      exact hSame (hKeys heq)
    have hOther := StoredBook.other_market_after_supply_commit scope key
      (positionKeys otherMarket) ids (books otherMarket) account env next supply debt
      beforeSnapshot committedSnapshot newSupply hOtherKey (hStored otherMarket)
      hIds hAccount hContracts hRead hCommit
    simpa only [Function.update_of_ne hSame] using hOther

/-- A production-shaped debt-only commit changes one account entry in one
market and preserves the stored books of every other market. -/
theorem StoredMarkets.after_debt_commit {markets accounts : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot committedSnapshot : types.pool.MarketStateSnapshot)
    (newDebt : Std.I128)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readSettlement scope key env = ok (supply, debt, beforeSnapshot))
    (hCommit : commitDebtMarket scope key env
      (replacePosition scope.positionKey newDebt debt) committedSnapshot = ok next) :
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, newDebt.val))) := by
  intro otherMarket
  by_cases hSame : otherMarket = market
  · subst otherMarket
    have hTarget := StoredBook.after_debt_commit scope key ids (books market) account
      (hKey ▸ hStored market) hIds hAccount hContracts hCommit
    simpa only [Function.update_self, ← hKey, projectedShare_replaced] using hTarget
  · have hOtherKey : positionKeys otherMarket ≠ scope.positionKey := by
      rw [hKey]
      intro heq
      exact hSame (hKeys heq)
    have hOther := StoredBook.other_market_after_debt_commit scope key
      (positionKeys otherMarket) ids (books otherMarket) account env next supply debt
      beforeSnapshot committedSnapshot newDebt hOtherKey (hStored otherMarket)
      hIds hAccount hContracts hRead hCommit
    simpa only [Function.update_of_ne hSame] using hOther

/-- Credit-mode collateral settlement changes exactly the debtor and receiver
supply entries of the stored book. Both debt entries and every other account
remain equal to their pre-commit storage reads. -/
theorem StoredBook.after_credit_commit {n : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (key : types.pool.HubAssetKey) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (debtor receiver : Fin n)
    {env next : EnvState} {debtorSupply receiverSupply : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hStored : StoredBook scope.controller scope.positionKey ids env book)
    (hIds : Function.Injective ids)
    (hDebtor : ids debtor = scope.account)
    (hReceiver : ids receiver = receiverId)
    (hDistinct : debtor ≠ receiver)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hCommit : commitCreditCollateral scope receiverId key env
      debtorSupply receiverSupply snapshot = ok next) :
    StoredBook scope.controller scope.positionKey ids next
      (Function.update
        (Function.update book debtor
          (projectedShare scope.positionKey debtorSupply, (book debtor).2))
        receiver (projectedShare scope.positionKey receiverSupply, (book receiver).2)) := by
  intro j
  unfold commitCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtorWrite, hReceiverWrite⟩ := result_bind_ok hCommit
  have hDebtFrame := credit_commit_debt_frame scope receiverId (ids j) key
    hContracts (by
      unfold commitCreditCollateral
      rw [hPool, bind_ok, hDebtorWrite, bind_ok]
      exact hReceiverWrite)
  by_cases hjReceiver : j = receiver
  · subst j
    have hNewSupply := readSide_after_write hReceiverWrite
    have hAccount := readAccountShares_supply_only scope.controller scope.positionKey
      receiverId receiverSupply (book receiver) hNewSupply (by simpa [hReceiver] using hDebtFrame)
      (by simpa [hReceiver] using hStored receiver)
    simpa only [hReceiver, Function.update_self] using hAccount
  · by_cases hjDebtor : j = debtor
    · subst j
      have hDebtorRead := readSide_after_write hDebtorWrite
      have hDebtorFrame := readSide_after_other_account_write scope.controller
        "SupplyPositions" receiverId scope.account receiverSupply hAccounts.symm
        hReceiverWrite
      have hNewSupply : readSide next scope.controller "SupplyPositions" scope.account =
          ok debtorSupply := by rw [hDebtorFrame, hDebtorRead]
      have hAccount := readAccountShares_supply_only scope.controller scope.positionKey
        scope.account debtorSupply (book debtor) hNewSupply
        (by simpa [hDebtor] using hDebtFrame)
        (by simpa [hDebtor] using hStored debtor)
      simpa only [hDebtor, Function.update_of_ne hDistinct, Function.update_self]
        using hAccount
    · have hOtherDebtor : scope.account ≠ ids j := by
        intro heq
        exact hjDebtor (hIds (hDebtor.trans heq)).symm
      have hOtherReceiver : receiverId ≠ ids j := by
        intro heq
        exact hjReceiver (hIds (hReceiver.trans heq)).symm
      have hOriginalCommit : commitCreditCollateral scope receiverId key env
          debtorSupply receiverSupply snapshot = ok next := by
        unfold commitCreditCollateral
        rw [hPool, bind_ok, hDebtorWrite, bind_ok]
        exact hReceiverWrite
      obtain ⟨hSupplyFrame, hDebtFrame'⟩ := credit_commit_other_reads scope receiverId
        (ids j) key hContracts hOtherDebtor hOtherReceiver hOriginalCommit
      simpa only [Function.update_of_ne hjReceiver, Function.update_of_ne hjDebtor,
        readAccountShares, hSupplyFrame, hDebtFrame'] using hStored j

/-- Committing credit-mode collateral for one market leaves the stored share
book of every other market unchanged, even for the two written accounts. -/
theorem StoredBook.other_market_after_credit_commit {n : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (key : types.pool.HubAssetKey) (otherKey : RuntimeVal)
    (ids : Fin n → Std.U64) (book : AccountShareBook n)
    (debtor receiver : Fin n)
    (env next : EnvState) (debtorMap receiverMap : PositionMap)
    (newDebtor newReceiver : Std.I128)
    (snapshot : types.pool.MarketStateSnapshot)
    (hOtherKey : otherKey ≠ scope.positionKey)
    (hStored : StoredBook scope.controller otherKey ids env book)
    (hIds : Function.Injective ids)
    (hDebtor : ids debtor = scope.account)
    (hReceiver : ids receiver = receiverId)
    (hDistinct : debtor ≠ receiver)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hDebtorRead : readSide env scope.controller "SupplyPositions" scope.account = ok debtorMap)
    (hReceiverRead : readSide env scope.controller "SupplyPositions" receiverId = ok receiverMap)
    (hCommit : commitCreditCollateral scope receiverId key env
      (replacePosition scope.positionKey newDebtor debtorMap)
      (replacePosition scope.positionKey newReceiver receiverMap) snapshot = ok next) :
    StoredBook scope.controller otherKey ids next book := by
  let otherScope : SettlementScope := { scope with positionKey := otherKey }
  have hDebtorStored := StoredBook.supply_matches_read scope.controller otherKey ids env
    book debtor debtorMap hStored (hDebtor ▸ hDebtorRead)
  have hReceiverStored := StoredBook.supply_matches_read scope.controller otherKey ids env
    book receiver receiverMap hStored (hReceiver ▸ hReceiverRead)
  have hDebtorOther : projectedShare otherKey
      (replacePosition scope.positionKey newDebtor debtorMap) = (book debtor).1 := by
    simpa [projectedShare, lookup_other_after_replace scope.positionKey otherKey
      newDebtor debtorMap hOtherKey] using hDebtorStored
  have hReceiverOther : projectedShare otherKey
      (replacePosition scope.positionKey newReceiver receiverMap) = (book receiver).1 := by
    simpa [projectedShare, lookup_other_after_replace scope.positionKey otherKey
      newReceiver receiverMap hOtherKey] using hReceiverStored
  have hOtherCommit : commitCreditCollateral otherScope receiverId key env
      (replacePosition scope.positionKey newDebtor debtorMap)
      (replacePosition scope.positionKey newReceiver receiverMap) snapshot = ok next := by
    simpa [otherScope, commitCreditCollateral] using hCommit
  have hUpdated := StoredBook.after_credit_commit otherScope receiverId key ids book
    debtor receiver hStored hIds hDebtor hReceiver hDistinct hContracts hAccounts hOtherCommit
  simpa only [otherScope, hDebtorOther, hReceiverOther, Function.update_eq_self]
    using hUpdated

/-- A two-account collateral seizure updates only the selected market's two
account entries in the storage-backed books of all enumerated markets. -/
theorem StoredMarkets.after_credit_commit {markets accounts : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (key : types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (debtor receiver : Fin accounts)
    (env next : EnvState) (debtorMap receiverMap : PositionMap)
    (newDebtor newReceiver : Std.I128)
    (snapshot : types.pool.MarketStateSnapshot)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hKey : scope.positionKey = positionKeys market)
    (hDebtor : ids debtor = scope.account)
    (hReceiver : ids receiver = receiverId)
    (hDistinct : debtor ≠ receiver)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hDebtorRead : readSide env scope.controller "SupplyPositions" scope.account = ok debtorMap)
    (hReceiverRead : readSide env scope.controller "SupplyPositions" receiverId = ok receiverMap)
    (hCommit : commitCreditCollateral scope receiverId key env
      (replacePosition scope.positionKey newDebtor debtorMap)
      (replacePosition scope.positionKey newReceiver receiverMap) snapshot = ok next) :
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update
          (Function.update (books market) debtor
            (newDebtor.val, (books market debtor).2))
          receiver (newReceiver.val, (books market receiver).2))) := by
  intro otherMarket
  by_cases hSame : otherMarket = market
  · subst otherMarket
    have hTarget := StoredBook.after_credit_commit scope receiverId key ids
      (books market) debtor receiver (hKey ▸ hStored market) hIds hDebtor hReceiver
      hDistinct hContracts hAccounts hCommit
    simpa only [Function.update_self, ← hKey, projectedShare_replaced] using hTarget
  · have hOtherKey : positionKeys otherMarket ≠ scope.positionKey := by
      rw [hKey]
      intro heq
      exact hSame (hKeys heq)
    have hOther := StoredBook.other_market_after_credit_commit scope receiverId key
      (positionKeys otherMarket) ids (books otherMarket) debtor receiver env next
      debtorMap receiverMap newDebtor newReceiver snapshot hOtherKey
      (hStored otherMarket) hIds hDebtor hReceiver hDistinct hContracts hAccounts
      hDebtorRead hReceiverRead hCommit
    simpa only [Function.update_of_ne hSame] using hOther

/-- The next credit-mode collateral read observes both account writes and the
pool's committed fee-reclassification snapshot, even when either map is empty. -/
theorem readCreditCollateral_after_commit (scope : SettlementScope) (receiver : Std.U64)
    (key : types.pool.HubAssetKey) {env next : EnvState}
    {debtorSupply receiverSupply : PositionMap}
    {snapshot : types.pool.MarketStateSnapshot}
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiver)
    (hFits : snapshot.hub_asset.asset < 2^64)
    (hCommit : commitCreditCollateral scope receiver key env debtorSupply receiverSupply snapshot = ok next) :
    readCreditCollateral scope receiver key next =
      ok (debtorSupply, receiverSupply, snapshot) := by
  unfold commitCreditCollateral at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtor, hDebtor, hReceiver⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hPool (marketCodec_roundtrip snapshot hFits)
  have hDebtorRead := readSide_after_write hDebtor
  have hReceiverRead := readSide_after_write hReceiver
  have hPoolDebtor := writeSide_frame hDebtor (contract := scope.pool)
    (codec := marketCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolReceiver := writeSide_frame hReceiver (contract := scope.pool)
    (codec := marketCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtorReceiver := writeSide_frame hReceiver (contract := scope.controller)
    (codec := sideCodec "SupplyPositions") (key := scope.account) (by
      intro h
      exact hAccounts (sideCodec_key_injective _ (congrArg Storage.Slot.key h)))
  have hDebtorNext : readSide next scope.controller "SupplyPositions" scope.account =
      ok debtorSupply := by
    unfold readSide at hDebtorRead ⊢
    rw [hDebtorReceiver, hDebtorRead]
  unfold readCreditCollateral
  rw [hDebtorNext, bind_ok, hReceiverRead, bind_ok,
    hPoolReceiver, hPoolDebtor, hPoolRead, bind_ok]

/-- A successful extracted deposit-fee seizure plus the projected two-account
commit preserves credit-mode collateral reconciliation and makes both updated
positions and pool totals visible on the next read. Debt repayment is a separate
market leg and must be composed with its own repayment theorem. -/
theorem credit_collateral_commit_reconciles {n : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (key : types.pool.HubAssetKey) (env next : EnvState)
    (c : market_cache.Cache) (book : AccountShareBook n)
    (ids : Fin n → Std.U64)
    (debtor receiver : Fin n) (seized credited : Int)
    (fee newDebtor newReceiver : Std.I128)
    (debtorMap receiverMap : PositionMap)
    (snapshot : types.pool.MarketStateSnapshot)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hDistinct : debtor ≠ receiver)
    (hIds : Function.Injective ids)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiver = receiverId)
    (hKey : c.hub_asset = key) (hAsset : key.asset < 2^64)
    (hBook : SharesReconcile c book) (hInv : PoolInv c) (hValue : ValueCeil c)
    (hStored : StoredBook scope.controller scope.positionKey ids env book)
    (hSplit : seized = credited + fee.val)
    (hCredited : 0 ≤ credited) (hHeld : seized ≤ (book debtor).1)
    (hNewDebtor : newDebtor.val = (book debtor).1 - seized)
    (hNewReceiver : newReceiver.val = (book receiver).1 + credited)
    (hRun : seizeWithLoad () ⟨key, .Deposit, ⟨fee⟩⟩ (ok c) = ok snapshot)
    (hCommit : commitCreditCollateral scope receiverId key env
      (replacePosition scope.positionKey newDebtor debtorMap)
      (replacePosition scope.positionKey newReceiver receiverMap) snapshot = ok next) :
    ∃ c' : market_cache.Cache,
      snapshot = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' ∧
      SharesReconcile c'
        (Function.update
          (Function.update book debtor ((book debtor).1 - seized, (book debtor).2))
          receiver ((book receiver).1 + credited, (book receiver).2)) ∧
      newDebtor.val =
        (Function.update
          (Function.update book debtor ((book debtor).1 - seized, (book debtor).2))
          receiver ((book receiver).1 + credited, (book receiver).2) debtor).1 ∧
      newReceiver.val =
        (Function.update
          (Function.update book debtor ((book debtor).1 - seized, (book debtor).2))
          receiver ((book receiver).1 + credited, (book receiver).2) receiver).1 ∧
      readCreditCollateral scope receiverId key next = ok
        (replacePosition scope.positionKey newDebtor debtorMap,
         replacePosition scope.positionKey newReceiver receiverMap, snapOf c') ∧
      lookup scope.positionKey (replacePosition scope.positionKey newDebtor debtorMap) =
        (if newDebtor = 0#i128 then none else some newDebtor) ∧
      lookup scope.positionKey (replacePosition scope.positionKey newReceiver receiverMap) =
        (if newReceiver = 0#i128 then none else some newReceiver) ∧
      StoredBook scope.controller scope.positionKey ids next
        (Function.update
          (Function.update book debtor ((book debtor).1 - seized, (book debtor).2))
          receiver ((book receiver).1 + credited, (book receiver).2)) := by
  obtain ⟨_, c', hSnapshot, hInv', hCash, hDeposit, _⟩ :=
    seize_with_load_spec () ⟨key, .Deposit, ⟨fee⟩⟩ (ok c) c rfl hInv
      hValue.supply_value_fits snapshot hRun
  obtain ⟨hRevenue, hCache⟩ := hDeposit rfl
  have hSupply : c'.supplied = c.supplied := by rw [hCache]
  have hDebt : c'.borrowed = c.borrowed := by rw [hCache]
  have hValue' : ValueCeil c' := by
    rw [hCache]
    exact hValue
  have hShares :=
    credit_liquidation_reconciles c c' book debtor receiver hDistinct seized credited fee.val
      hBook hSplit hCredited hHeld hSupply hDebt hRevenue hCash
  have hAssetC : c.hub_asset.asset < 2^64 := by rw [hKey]; exact hAsset
  have hAssetC' : c'.hub_asset.asset < 2^64 := by rw [hCache]; exact hAssetC
  have hFits : (snapOf c').hub_asset.asset < 2^64 := by
    simpa only [snapOf] using hAssetC'
  have hStorage : StoredBook scope.controller scope.positionKey ids next
      (Function.update
        (Function.update book debtor ((book debtor).1 - seized, (book debtor).2))
        receiver ((book receiver).1 + credited, (book receiver).2)) := by
    simpa only [projectedShare_replaced, hNewDebtor, hNewReceiver] using
      (StoredBook.after_credit_commit scope receiverId key ids book debtor receiver
        hStored hIds hDebtorId hReceiverId hDistinct hContracts hAccounts hCommit)
  refine ⟨c', hSnapshot, hInv', hValue', hShares.1, ?_, ?_, ?_,
    lookup_replaced .., lookup_replaced .., hStorage⟩
  · rw [Function.update_of_ne hDistinct, Function.update_self]
    exact hNewDebtor
  · rw [Function.update_self]
    exact hNewReceiver
  · rw [hSnapshot] at hCommit
    exact readCreditCollateral_after_commit scope receiverId key hContracts hAccounts hFits hCommit

/-- Credit-mode collateral seizure preserves pool-share reconciliation and
controller-storage correspondence in every enumerated market. The pool debt
repayment leg and underlying-token transfers remain separate obligations. -/
theorem credit_collateral_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (key : types.pool.HubAssetKey)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (debtor receiver : Fin accounts)
    (env next : EnvState) (seized credited : Int)
    (fee newDebtor newReceiver : Std.I128)
    (debtorMap receiverMap : PositionMap)
    (snapshot : types.pool.MarketStateSnapshot)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hDistinct : debtor ≠ receiver)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hPoolKey : key = poolKeys market)
    (hSnapshotFits : snapshot.hub_asset.asset < 2^64)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hPositionKey : scope.positionKey = positionKeys market)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiver = receiverId)
    (hKey : (caches market).hub_asset = key) (hAsset : key.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hInv : PoolInv (caches market)) (hValue : ValueCeil (caches market))
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets scope.pool poolKeys env caches)
    (hSplit : seized = credited + fee.val)
    (hCredited : 0 ≤ credited) (hHeld : seized ≤ (books market debtor).1)
    (hNewDebtor : newDebtor.val = (books market debtor).1 - seized)
    (hNewReceiver : newReceiver.val = (books market receiver).1 + credited)
    (hDebtorRead : readSide env scope.controller "SupplyPositions" scope.account = ok debtorMap)
    (hReceiverRead : readSide env scope.controller "SupplyPositions" receiverId = ok receiverMap)
    (hRun : seizeWithLoad () ⟨key, .Deposit, ⟨fee⟩⟩
      (ok (caches market)) = ok snapshot)
    (hCommit : commitCreditCollateral scope receiverId key env
      (replacePosition scope.positionKey newDebtor debtorMap)
      (replacePosition scope.positionKey newReceiver receiverMap) snapshot = ok next) :
    ∃ c' : market_cache.Cache,
      snapshot = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' ∧
      MarketsReconcile (Function.update caches market c')
        (Function.update books market
          (Function.update
            (Function.update (books market) debtor
              ((books market debtor).1 - seized, (books market debtor).2))
            receiver ((books market receiver).1 + credited, (books market receiver).2))) ∧
      StoredMarkets scope.controller positionKeys ids next
        (Function.update books market
          (Function.update
            (Function.update (books market) debtor
              ((books market debtor).1 - seized, (books market debtor).2))
            receiver ((books market receiver).1 + credited, (books market receiver).2))) ∧
      StoredPoolMarkets scope.pool poolKeys next (Function.update caches market c') ∧
      readCreditCollateral scope receiverId key next = ok
        (replacePosition scope.positionKey newDebtor debtorMap,
         replacePosition scope.positionKey newReceiver receiverMap, snapOf c') := by
  have hSelectedStored : StoredBook scope.controller scope.positionKey ids env
      (books market) := by simpa only [hPositionKey] using hStored market
  obtain ⟨c', hSnapshot, hInv', hValue', hReconcile, _, _, hNextRead, _, _, _⟩ :=
    credit_collateral_commit_reconciles scope receiverId key env next (caches market)
      (books market) ids debtor receiver seized credited fee newDebtor newReceiver
      debtorMap receiverMap snapshot hContracts hAccounts hDistinct hIds hDebtorId
      hReceiverId hKey hAsset (hAll market) hInv hValue hSelectedStored hSplit
      hCredited hHeld hNewDebtor hNewReceiver hRun hCommit
  have hAllStored := StoredMarkets.after_credit_commit scope receiverId key positionKeys
    ids books market debtor receiver env next debtorMap receiverMap newDebtor newReceiver
    snapshot hStored hKeys hIds hPositionKey hDebtorId hReceiverId hDistinct
    hContracts hAccounts hDebtorRead hReceiverRead hCommit
  have hPoolStored : StoredPoolMarkets scope.pool poolKeys next
      (Function.update caches market c') := by
    have hFits : (snapOf c').hub_asset.asset < 2^64 := by
      simpa only [← hSnapshot] using hSnapshotFits
    have hCommit' : commitCreditCollateral scope receiverId key env
        (replacePosition scope.positionKey newDebtor debtorMap)
        (replacePosition scope.positionKey newReceiver receiverMap) (snapOf c') = ok next := by
      simpa only [← hSnapshot] using hCommit
    exact StoredPoolMarkets.after_credit_commit scope receiverId key poolKeys caches market
      env next _ _ c' hStoredPool hPoolKeys hPoolKey hFits hContracts hCommit'
  refine ⟨c', hSnapshot, hInv', hValue', hAll.update market c' _ hReconcile,
    ?_, hPoolStored, hNextRead⟩
  simpa only [hNewDebtor, hNewReceiver] using hAllStored

/-- Extracted credit-mode collateral seizure composed with production-shaped
raw controller maps and pool state across all enumerated markets. The debt
repayment leg and external token movement are separate obligations. -/
theorem production_credit_collateral_preserves_all_markets
    {markets accounts : Nat}
    (scope : SettlementScope) (receiverId : Std.U64)
    (extractedKey : types.pool.HubAssetKey)
    (key : ProductionMarketKey)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (debtor receiver : Fin accounts)
    (env next : EnvState) (seized credited : Int) (fee : Std.I128)
    (debtorMap receiverMap : RawSupplyMap)
    (newDebtor newReceiver : RawSupplyPosition)
    (snapshot : types.pool.MarketStateSnapshot)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiverId)
    (hDistinct : debtor ≠ receiver)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiver = receiverId)
    (hAll : MarketsReconcile caches books)
    (hInv : PoolInv (caches market)) (hValue : ValueCeil (caches market))
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolMarkets scope.pool keys env caches)
    (hSplit : seized = credited + fee.val)
    (hCredited : 0 ≤ credited) (hHeld : seized ≤ (books market debtor).1)
    (hNewDebtor : newDebtor.scaledAmount.val = (books market debtor).1 - seized)
    (hNewReceiver : newReceiver.scaledAmount.val =
      (books market receiver).1 + credited)
    (hDebtorRead : readRawSupply env scope.controller scope.account = ok debtorMap)
    (hReceiverRead : readRawSupply env scope.controller receiverId = ok receiverMap)
    (hRun : seizeWithLoad () ⟨extractedKey, .Deposit, ⟨fee⟩⟩
      (ok (caches market)) = ok snapshot)
    (hCommit : commitProductionCreditCollateral scope receiverId key env
      (replaceRawSupply (productionPositionKey key) newDebtor debtorMap)
      (replaceRawSupply (productionPositionKey key) newReceiver receiverMap)
      (rawStateOfSnapshot snapshot) = ok next) :
    ∃ c' : market_cache.Cache,
      snapshot = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' ∧
      MarketsReconcile (Function.update caches market c')
        (Function.update books market
          (Function.update
            (Function.update (books market) debtor
              ((books market debtor).1 - seized, (books market debtor).2))
            receiver
              ((books market receiver).1 + credited, (books market receiver).2))) ∧
      StoredMarketsRaw scope.controller keys ids next
        (Function.update books market
          (Function.update
            (Function.update (books market) debtor
              ((books market debtor).1 - seized, (books market debtor).2))
            receiver
              ((books market receiver).1 + credited, (books market receiver).2))) ∧
      StoredProductionPoolMarkets scope.pool keys next
        (Function.update caches market c') ∧
      readProductionCreditCollateral scope receiverId key next =
        ok (replaceRawSupply (productionPositionKey key) newDebtor debtorMap,
            replaceRawSupply (productionPositionKey key) newReceiver receiverMap,
            rawStateOfSnapshot snapshot) := by
  obtain ⟨_, c', hSnapshot, hInv', hCash, hDeposit, _⟩ :=
    seize_with_load_spec () ⟨extractedKey, .Deposit, ⟨fee⟩⟩
      (ok (caches market)) (caches market) rfl hInv
      hValue.supply_value_fits snapshot hRun
  obtain ⟨hRevenue, hCache⟩ := hDeposit rfl
  have hSupply : c'.supplied = (caches market).supplied := by rw [hCache]
  have hDebt : c'.borrowed = (caches market).borrowed := by rw [hCache]
  have hValue' : ValueCeil c' := by rw [hCache]; exact hValue
  have hReconcile := credit_liquidation_reconciles
    (caches market) c' (books market) debtor receiver hDistinct
    seized credited fee.val (hAll market) hSplit hCredited hHeld
    hSupply hDebt hRevenue hCash
  have hRawBooks := StoredMarketsRaw.after_production_credit_commit
    scope receiverId keys ids books market debtor receiver key env next
    debtorMap receiverMap newDebtor newReceiver (rawStateOfSnapshot snapshot)
    hStored hKeys hIds hKey hDebtorId hReceiverId hDistinct hContracts
    hAccounts hDebtorRead hReceiverRead hCommit
  have hCommit' : commitProductionCreditCollateral scope receiverId key env
      (replaceRawSupply (productionPositionKey key) newDebtor debtorMap)
      (replaceRawSupply (productionPositionKey key) newReceiver receiverMap)
      (rawStateOfSnapshot (snapOf c')) = ok next := by
    simpa only [← hSnapshot] using hCommit
  have hRawPool := StoredProductionPoolMarkets.after_production_credit_commit
    scope receiverId keys caches market key c' env next _ _
    hStoredPool hKeys hKey hContracts hCommit'
  have hNext := readProductionCreditCollateral_after_commit scope receiverId key
    hContracts hAccounts hCommit
  refine ⟨c', hSnapshot, hInv', hValue',
    hAll.update market c' _ hReconcile.1, ?_, hRawPool, hNext⟩
  simpa only [hNewDebtor, hNewReceiver] using hRawBooks

/-- A successful extracted pool supply leg and the controller's supply-only
storage branch preserve exact share reconciliation in every enumerated market.
The caller-to-pool token transfer and controller action construction are
separate source/host obligations represented by the explicit entry premise. -/
theorem supply_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (entry : types.pool.PoolSupplyEntry)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot : types.pool.MarketStateSnapshot)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hPoolKey : entry.action.hub_asset = poolKeys market)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hPositionKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hSnapshotFits : r.2.hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets scope.pool poolKeys env caches)
    (hRead : readSettlement scope entry.action.hub_asset env =
      ok (supply, debt, beforeSnapshot))
    (hSync : ops.synced_market () entry.action.hub_asset = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val =
      projectedShare scope.positionKey supply)
    (hRun : ops.supply.apply () entry = ok r)
    (hCommit : commitSupplyMarket scope entry.action.hub_asset env
      (replacePosition scope.positionKey r.1.position.scaled_amount supply)
      r.2 = ok next) :
    ∃ c' : market_cache.Cache,
      r.2 = snapOf c' ∧ PoolInv c' ∧
      MarketsReconcile (Function.update caches market c')
        (Function.update books market
          (Function.update (books market) account
            (r.1.position.scaled_amount.val, (books market account).2))) ∧
      StoredMarkets scope.controller positionKeys ids next
        (Function.update books market
          (Function.update (books market) account
            (r.1.position.scaled_amount.val, (books market account).2))) ∧
      StoredPoolMarkets scope.pool poolKeys next (Function.update caches market c') ∧
      readSettlement scope entry.action.hub_asset next = ok
        (replacePosition scope.positionKey r.1.position.scaled_amount supply,
         debt, snapOf c') ∧
      c'.cash.val = (caches market).cash.val + r.1.actual_amount.val := by
  have hSelectedStored : StoredBook scope.controller scope.positionKey ids env
      (books market) := by simpa only [hPositionKey] using hStored market
  have hMatches := StoredBook.selected_matches_read scope entry.action.hub_asset ids env
    (books market) account supply debt beforeSnapshot hAccount hSelectedStored hRead
  have hPositionBook : entry.action.position.scaled_amount.val =
      (books market account).1 := hPosition.trans hMatches.1
  obtain ⟨c', hSnapshot, hInv', hRecon, hCash⟩ :=
    supply_reconciles () entry (caches market) (books market) account
      (hAll market) hSync hInv hDecimals hPositionBook r hRun
  have hAllStored := StoredMarkets.after_supply_commit scope entry.action.hub_asset
    positionKeys ids books market account env next supply debt beforeSnapshot r.2
    r.1.position.scaled_amount hStored hKeys hIds hPositionKey hAccount hContracts
    hRead hCommit
  have hFits : (snapOf c').hub_asset.asset < 2^64 := by
    simpa only [← hSnapshot] using hSnapshotFits
  have hCommit' : commitSupplyMarket scope entry.action.hub_asset env
      (replacePosition scope.positionKey r.1.position.scaled_amount supply)
      (snapOf c') = ok next := by
    simpa only [← hSnapshot] using hCommit
  have hPoolStored := StoredPoolMarkets.after_supply_commit scope entry.action.hub_asset
    poolKeys caches market env next _ c' hStoredPool hPoolKeys hPoolKey hFits
    hContracts hCommit'
  have hOldDebt := (readSettlement_side_reads scope entry.action.hub_asset env supply debt
    beforeSnapshot hRead).2
  have hNext := readSettlement_after_supply_commit scope entry.action.hub_asset
    hContracts hSnapshotFits hOldDebt hCommit
  refine ⟨c', hSnapshot, hInv', hAll.update market c' _ hRecon,
    hAllStored, hPoolStored, ?_, hCash⟩
  simpa only [hSnapshot] using hNext

/-- Reusable debt-only storage bridge for extracted borrow and repayment legs. -/
theorem debt_commit_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot : types.pool.MarketStateSnapshot)
    (newDebt : Std.I128) (c' : market_cache.Cache)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hPoolKey : key = poolKeys market)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hPositionKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hFits : (snapOf c').hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets scope.pool poolKeys env caches)
    (hRead : readSettlement scope key env = ok (supply, debt, beforeSnapshot))
    (hLocal : SharesReconcile c'
      (Function.update (books market) account
        ((books market account).1, newDebt.val)))
    (hCommit : commitDebtMarket scope key env
      (replacePosition scope.positionKey newDebt debt) (snapOf c') = ok next) :
    MarketsReconcile (Function.update caches market c')
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, newDebt.val))) ∧
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, newDebt.val))) ∧
    StoredPoolMarkets scope.pool poolKeys next (Function.update caches market c') ∧
    readSettlement scope key next = ok
      (supply, replacePosition scope.positionKey newDebt debt, snapOf c') := by
  have hAllStored := StoredMarkets.after_debt_commit scope key positionKeys ids books
    market account env next supply debt beforeSnapshot (snapOf c') newDebt
    hStored hKeys hIds hPositionKey hAccount hContracts hRead hCommit
  have hPoolStored := StoredPoolMarkets.after_debt_commit scope key poolKeys caches market
    env next _ c' hStoredPool hPoolKeys hPoolKey hFits hContracts hCommit
  have hOldSupply := (readSettlement_side_reads scope key env supply debt
    beforeSnapshot hRead).1
  exact ⟨hAll.update market c' _ hLocal, hAllStored, hPoolStored,
    readSettlement_after_debt_commit scope key hContracts hFits hOldSupply hCommit⟩

/-- Borrowing mints exactly the debtor's new shares, commits the debt-only
controller branch, and keeps every other market reconciled and storage-backed. -/
theorem borrow_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (entry : types.pool.PoolBorrowEntry)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot : types.pool.MarketStateSnapshot)
    (r : ops.borrow.BorrowOutcome)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hPoolKey : entry.action.hub_asset = poolKeys market)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hPositionKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hSnapshotFits : r.snapshot.hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets scope.pool poolKeys env caches)
    (hRead : readSettlement scope entry.action.hub_asset env =
      ok (supply, debt, beforeSnapshot))
    (hSync : ops.synced_market () entry.action.hub_asset = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val =
      projectedShare scope.positionKey debt)
    (hRun : ops.borrow.accounting () entry = ok r)
    (hCommit : commitDebtMarket scope entry.action.hub_asset env
      (replacePosition scope.positionKey r.mutation.position.scaled_amount debt)
      r.snapshot = ok next) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
    MarketsReconcile (Function.update caches market r.cache)
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, r.mutation.position.scaled_amount.val))) ∧
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, r.mutation.position.scaled_amount.val))) ∧
    StoredPoolMarkets scope.pool poolKeys next (Function.update caches market r.cache) ∧
    readSettlement scope entry.action.hub_asset next = ok
      (supply, replacePosition scope.positionKey r.mutation.position.scaled_amount debt,
       snapOf r.cache) ∧
    r.cache.cash.val = (caches market).cash.val - r.mutation.actual_amount.val := by
  have hSelectedStored : StoredBook scope.controller scope.positionKey ids env
      (books market) := by simpa only [hPositionKey] using hStored market
  have hMatches := StoredBook.selected_matches_read scope entry.action.hub_asset ids env
    (books market) account supply debt beforeSnapshot hAccount hSelectedStored hRead
  have hPositionBook : entry.action.position.scaled_amount.val =
      (books market account).2 := hPosition.trans hMatches.2
  obtain ⟨hSnapshot, hInv', hRecon, hCash⟩ :=
    borrow_reconciles () entry (caches market) (books market) account
      (hAll market) hSync hInv hDecimals hPositionBook r hRun
  have hFits : (snapOf r.cache).hub_asset.asset < 2^64 := by
    simpa only [← hSnapshot] using hSnapshotFits
  have hCommit' : commitDebtMarket scope entry.action.hub_asset env
      (replacePosition scope.positionKey r.mutation.position.scaled_amount debt)
      (snapOf r.cache) = ok next := by
    simpa only [← hSnapshot] using hCommit
  obtain ⟨hReconAll, hStoredAll, hPoolStored, hNext⟩ :=
    debt_commit_preserves_all_markets scope entry.action.hub_asset poolKeys
      positionKeys ids caches books market account env next supply debt beforeSnapshot
      r.mutation.position.scaled_amount r.cache hContracts hPoolKeys hPoolKey hKeys
      hIds hPositionKey hAccount hFits hAll hStored hStoredPool hRead hRecon hCommit'
  exact ⟨hSnapshot, hInv', hReconAll, hStoredAll, hPoolStored, hNext, hCash⟩

/-- Repayment burns exactly the debtor's returned shares; accepted tokens
increase pool cash and any excess is accounted as the explicit refund. -/
theorem repay_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (action : types.pool.PoolAction)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot : types.pool.MarketStateSnapshot)
    (r : ops.repay.RepayOutcome)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hPoolKey : action.hub_asset = poolKeys market)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hPositionKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hSnapshotFits : r.snapshot.hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets scope.pool poolKeys env caches)
    (hRead : readSettlement scope action.hub_asset env =
      ok (supply, debt, beforeSnapshot))
    (hSync : ops.synced_market () action.hub_asset = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hPosition : action.position.scaled_amount.val =
      projectedShare scope.positionKey debt)
    (hRun : ops.repay.accounting () action = ok r)
    (hCommit : commitDebtMarket scope action.hub_asset env
      (replacePosition scope.positionKey r.mutation.position.scaled_amount debt)
      r.snapshot = ok next) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
    MarketsReconcile (Function.update caches market r.cache)
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, r.mutation.position.scaled_amount.val))) ∧
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, r.mutation.position.scaled_amount.val))) ∧
    StoredPoolMarkets scope.pool poolKeys next (Function.update caches market r.cache) ∧
    readSettlement scope action.hub_asset next = ok
      (supply, replacePosition scope.positionKey r.mutation.position.scaled_amount debt,
       snapOf r.cache) ∧
    r.cache.cash.val = (caches market).cash.val + r.mutation.actual_amount.val ∧
    action.amount.val = r.mutation.actual_amount.val + r.overpayment.val := by
  have hSelectedStored : StoredBook scope.controller scope.positionKey ids env
      (books market) := by simpa only [hPositionKey] using hStored market
  have hMatches := StoredBook.selected_matches_read scope action.hub_asset ids env
    (books market) account supply debt beforeSnapshot hAccount hSelectedStored hRead
  have hPositionBook : action.position.scaled_amount.val =
      (books market account).2 := hPosition.trans hMatches.2
  obtain ⟨hSnapshot, hInv', hRecon, hCash, hRefund⟩ :=
    repay_reconciles () action (caches market) (books market) account
      (hAll market) hSync hInv hDecimals hPositionBook r hRun
  have hFits : (snapOf r.cache).hub_asset.asset < 2^64 := by
    simpa only [← hSnapshot] using hSnapshotFits
  have hCommit' : commitDebtMarket scope action.hub_asset env
      (replacePosition scope.positionKey r.mutation.position.scaled_amount debt)
      (snapOf r.cache) = ok next := by
    simpa only [← hSnapshot] using hCommit
  obtain ⟨hReconAll, hStoredAll, hPoolStored, hNext⟩ :=
    debt_commit_preserves_all_markets scope action.hub_asset poolKeys
      positionKeys ids caches books market account env next supply debt beforeSnapshot
      r.mutation.position.scaled_amount r.cache hContracts hPoolKeys hPoolKey hKeys
      hIds hPositionKey hAccount hFits hAll hStored hStoredPool hRead hRecon hCommit'
  exact ⟨hSnapshot, hInv', hReconAll, hStoredAll, hPoolStored, hNext, hCash, hRefund⟩

/-- Reusable supply-only storage bridge for extracted supply and withdrawal
legs, including transfer-mode liquidation withdrawal. -/
theorem supply_commit_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (key : types.pool.HubAssetKey)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot : types.pool.MarketStateSnapshot)
    (newSupply : Std.I128) (c' : market_cache.Cache)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hPoolKey : key = poolKeys market)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hPositionKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hFits : (snapOf c').hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets scope.pool poolKeys env caches)
    (hRead : readSettlement scope key env = ok (supply, debt, beforeSnapshot))
    (hLocal : SharesReconcile c'
      (Function.update (books market) account
        (newSupply.val, (books market account).2)))
    (hCommit : commitSupplyMarket scope key env
      (replacePosition scope.positionKey newSupply supply) (snapOf c') = ok next) :
    MarketsReconcile (Function.update caches market c')
      (Function.update books market
        (Function.update (books market) account
          (newSupply.val, (books market account).2))) ∧
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account
          (newSupply.val, (books market account).2))) ∧
    StoredPoolMarkets scope.pool poolKeys next (Function.update caches market c') ∧
    readSettlement scope key next = ok
      (replacePosition scope.positionKey newSupply supply, debt, snapOf c') := by
  have hAllStored := StoredMarkets.after_supply_commit scope key positionKeys ids books
    market account env next supply debt beforeSnapshot (snapOf c') newSupply
    hStored hKeys hIds hPositionKey hAccount hContracts hRead hCommit
  have hPoolStored := StoredPoolMarkets.after_supply_commit scope key poolKeys caches market
    env next _ c' hStoredPool hPoolKeys hPoolKey hFits hContracts hCommit
  have hOldDebt := (readSettlement_side_reads scope key env supply debt
    beforeSnapshot hRead).2
  exact ⟨hAll.update market c' _ hLocal, hAllStored, hPoolStored,
    readSettlement_after_supply_commit scope key hContracts hFits hOldDebt hCommit⟩

/-- Normal and transfer-liquidation withdrawals burn the returned supply
shares, debit only net cash paid, and preserve the other markets' stored state. -/
theorem withdraw_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (isLiquidation : Bool)
    (entry : types.pool.PoolWithdrawEntry)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (supply debt : PositionMap)
    (beforeSnapshot : types.pool.MarketStateSnapshot)
    (r : ops.withdraw.WithdrawOutcome)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hPoolKey : entry.action.hub_asset = poolKeys market)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hPositionKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hSnapshotFits : r.snapshot.hub_asset.asset < 2^64)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets scope.pool poolKeys env caches)
    (hRead : readSettlement scope entry.action.hub_asset env =
      ok (supply, debt, beforeSnapshot))
    (hSync : ops.synced_market () entry.action.hub_asset = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val =
      projectedShare scope.positionKey supply)
    (hRun : ops.withdraw.accounting () isLiquidation entry = ok r)
    (hCommit : commitSupplyMarket scope entry.action.hub_asset env
      (replacePosition scope.positionKey r.mutation.position.scaled_amount supply)
      r.snapshot = ok next) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
    MarketsReconcile (Function.update caches market r.cache)
      (Function.update books market
        (Function.update (books market) account
          (r.mutation.position.scaled_amount.val, (books market account).2))) ∧
    StoredMarkets scope.controller positionKeys ids next
      (Function.update books market
        (Function.update (books market) account
          (r.mutation.position.scaled_amount.val, (books market account).2))) ∧
    StoredPoolMarkets scope.pool poolKeys next (Function.update caches market r.cache) ∧
    readSettlement scope entry.action.hub_asset next = ok
      (replacePosition scope.positionKey r.mutation.position.scaled_amount supply,
       debt, snapOf r.cache) ∧
    r.cache.cash.val = (caches market).cash.val - r.net_transfer.val := by
  have hSelectedStored : StoredBook scope.controller scope.positionKey ids env
      (books market) := by simpa only [hPositionKey] using hStored market
  have hMatches := StoredBook.selected_matches_read scope entry.action.hub_asset ids env
    (books market) account supply debt beforeSnapshot hAccount hSelectedStored hRead
  have hPositionBook : entry.action.position.scaled_amount.val =
      (books market account).1 := hPosition.trans hMatches.1
  obtain ⟨hSnapshot, hInv', hRecon, hCash⟩ :=
    withdraw_reconciles () isLiquidation entry (caches market) (books market) account
      (hAll market) hSync hInv hDecimals hPositionBook r hRun
  have hFits : (snapOf r.cache).hub_asset.asset < 2^64 := by
    simpa only [← hSnapshot] using hSnapshotFits
  have hCommit' : commitSupplyMarket scope entry.action.hub_asset env
      (replacePosition scope.positionKey r.mutation.position.scaled_amount supply)
      (snapOf r.cache) = ok next := by
    simpa only [← hSnapshot] using hCommit
  obtain ⟨hReconAll, hStoredAll, hPoolStored, hNext⟩ :=
    supply_commit_preserves_all_markets scope entry.action.hub_asset poolKeys
      positionKeys ids caches books market account env next supply debt beforeSnapshot
      r.mutation.position.scaled_amount r.cache hContracts hPoolKeys hPoolKey hKeys
      hIds hPositionKey hAccount hFits hAll hStored hStoredPool hRead hRecon hCommit'
  exact ⟨hSnapshot, hInv', hReconAll, hStoredAll, hPoolStored, hNext, hCash⟩

/-- On success, the next read sees the exact returned positions in the two controller
maps and the pool totals resulting from the same extracted step. -/
theorem settlement_reads_committed (scope : SettlementScope) (template c : market_cache.Cache)
    (amount : Std.I128) (env next : EnvState) (result : types.pool.PoolNetSettleResult)
    (supply debt : PositionMap) (snapshot : types.pool.MarketStateSnapshot)
    (oldSupply oldDebt : Std.I128)
    (hContracts : scope.controller ≠ scope.pool)
    (hKey : c.hub_asset = template.hub_asset) (hAsset : template.hub_asset.asset < 2^64)
    (hRead : readSettlement scope template.hub_asset env = ok (supply, debt, snapshot))
    (hLoad : loadMarket template snapshot = c)
    (hSupply : lookup scope.positionKey supply = some oldSupply)
    (hDebt : lookup scope.positionKey debt = some oldDebt)
    (hInv : PoolInv c) (hValue : ValueCeil c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    {n : Nat} (book : AccountShareBook n) (i : Fin n) (hBook : SharesReconcile c book)
    (hBookSupply : oldSupply.val = (book i).1) (hBookDebt : oldDebt.val = (book i).2)
    (hRun : settleFromStorage scope template amount env = ok (result, next)) :
    ∃ market : types.pool.MarketStateSnapshot,
      let c' := netSettleCache c market
      let supply' := replacePosition scope.positionKey result.supply_position.scaled_amount supply
      let debt' := replacePosition scope.positionKey result.debt_position.scaled_amount debt
      netSettleWithLoad () ⟨template.hub_asset, amount, ⟨oldSupply⟩, ⟨oldDebt⟩⟩ (ok c) =
        ok (result, market) ∧
      commitAccountMarket scope template.hub_asset env supply' debt' (snapOf c') = ok next ∧
      readSettlement scope template.hub_asset next = ok (supply', debt', snapOf c') ∧
      lookup scope.positionKey supply' =
        (if result.supply_position.scaled_amount = 0#i128 then none else some result.supply_position.scaled_amount) ∧
      lookup scope.positionKey debt' =
        (if result.debt_position.scaled_amount = 0#i128 then none else some result.debt_position.scaled_amount) ∧
      PoolInv c' ∧ ValueCeil c' ∧ SharesReconcile c' (Function.update book i (settlementShares result)) := by
  unfold settleFromStorage at hRun
  rw [hRead, bind_ok] at hRun
  have hEntry : settlementEntry scope template.hub_asset amount supply debt =
      ok ⟨template.hub_asset, amount, ⟨oldSupply⟩, ⟨oldDebt⟩⟩ := by
    unfold settlementEntry
    rw [hSupply, hDebt]
  change (do
    let entry ← settlementEntry scope template.hub_asset amount supply debt
    let output ← netSettleWithLoad () entry (ok (loadMarket template snapshot))
    let state ← commitAccountMarket scope entry.hub_asset env
      (replacePosition scope.positionKey output.1.supply_position.scaled_amount supply)
      (replacePosition scope.positionKey output.1.debt_position.scaled_amount debt) output.2
    ok (output.1, state)) = ok (result, next) at hRun
  rw [hEntry, bind_ok, hLoad] at hRun
  obtain ⟨⟨r, market⟩, hStep, hRun⟩ := result_bind_ok hRun
  obtain ⟨committed, hCommit, hDone⟩ := result_bind_ok hRun
  simp only [ok.injEq, Prod.mk.injEq] at hDone
  obtain ⟨rfl, rfl⟩ := hDone
  obtain ⟨hMarket, hInv', hValue', hBook', _, _, _⟩ :=
    net_settle_reconciles () ⟨template.hub_asset, amount, ⟨oldSupply⟩, ⟨oldDebt⟩⟩
      c book i hBook hInv hValue hDecimals hBookSupply hBookDebt _ hStep
  change market = snapOf (netSettleCache c market) at hMarket
  have hFits : market.hub_asset.asset < 2^64 := by
    rw [hMarket]
    simpa [snapOf, netSettleCache, hKey] using hAsset
  refine ⟨market, hStep, ?_, ?_, lookup_replaced .., lookup_replaced ..,
    hInv', hValue', hBook'⟩
  · rw [← hMarket]
    exact hCommit
  · rw [← hMarket]
    exact readSettlement_after_commit scope _ hContracts hFits hCommit

/-- A successful projected settlement keeps every enumerated account's storage
read equal to the finite book, replacing only the settled account with the
scaled positions returned by the pool. -/
theorem StoredBook.after_settlement {n : Nat}
    (scope : SettlementScope) (template : market_cache.Cache)
    (amount : Std.I128) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (result : types.pool.PoolNetSettleResult)
    (supply debt : PositionMap) (snapshot : types.pool.MarketStateSnapshot)
    (hStored : StoredBook scope.controller scope.positionKey ids env book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hRead : readSettlement scope template.hub_asset env = ok (supply, debt, snapshot))
    (hRun : settleFromStorage scope template amount env = ok (result, next)) :
    StoredBook scope.controller scope.positionKey ids next
      (Function.update book i (settlementShares result)) := by
  unfold settleFromStorage at hRun
  rw [hRead, bind_ok] at hRun
  obtain ⟨entry, _, hRun⟩ := result_bind_ok hRun
  obtain ⟨⟨r, market⟩, _, hRun⟩ := result_bind_ok hRun
  obtain ⟨committed, hCommit, hDone⟩ := result_bind_ok hRun
  simp only [ok.injEq, Prod.mk.injEq] at hDone
  obtain ⟨rfl, rfl⟩ := hDone
  have hStorage := StoredBook.after_commit scope entry.hub_asset ids book i
    hStored hIds hSelected hContracts hCommit
  simpa only [settlementShares, projectedShare_replaced] using hStorage

/-- A same-market settlement preserves both exact pool-share reconciliation
and the fact that the entire enumerated book is read from committed controller
storage. The market snapshot is the one read by the next invocation. -/
theorem settlement_preserves_stored_reconciliation {n : Nat}
    (scope : SettlementScope) (template c : market_cache.Cache)
    (amount : Std.I128) (ids : Fin n → Std.U64)
    (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (result : types.pool.PoolNetSettleResult)
    (supply debt : PositionMap) (snapshot : types.pool.MarketStateSnapshot)
    (oldSupply oldDebt : Std.I128)
    (hContracts : scope.controller ≠ scope.pool)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hKey : c.hub_asset = template.hub_asset)
    (hAsset : template.hub_asset.asset < 2^64)
    (hRead : readSettlement scope template.hub_asset env = ok (supply, debt, snapshot))
    (hLoad : loadMarket template snapshot = c)
    (hSupply : lookup scope.positionKey supply = some oldSupply)
    (hDebt : lookup scope.positionKey debt = some oldDebt)
    (hInv : PoolInv c) (hValue : ValueCeil c)
    (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hBook : SharesReconcile c book)
    (hStored : StoredBook scope.controller scope.positionKey ids env book)
    (hRun : settleFromStorage scope template amount env = ok (result, next)) :
    ∃ market : types.pool.MarketStateSnapshot,
      SharesReconcile (netSettleCache c market)
        (Function.update book i (settlementShares result)) ∧
      StoredBook scope.controller scope.positionKey ids next
        (Function.update book i (settlementShares result)) ∧
      readSettlement scope template.hub_asset next = ok
        (replacePosition scope.positionKey result.supply_position.scaled_amount supply,
         replacePosition scope.positionKey result.debt_position.scaled_amount debt,
         snapOf (netSettleCache c market)) := by
  have hMatches := StoredBook.selected_matches_read scope template.hub_asset ids env book i
    supply debt snapshot hSelected hStored hRead
  have hBookSupply : oldSupply.val = (book i).1 := by
    rw [← hMatches.1]
    simp [projectedShare, hSupply]
  have hBookDebt : oldDebt.val = (book i).2 := by
    rw [← hMatches.2]
    simp [projectedShare, hDebt]
  obtain ⟨market, _, _, hNext, _, _, _, _, hReconcile⟩ :=
    settlement_reads_committed scope template c amount env next result supply debt snapshot
      oldSupply oldDebt hContracts hKey hAsset hRead hLoad hSupply hDebt hInv hValue
      hDecimals book i hBook hBookSupply hBookDebt hRun
  exact ⟨market, hReconcile,
    StoredBook.after_settlement scope template amount ids book i env next result supply debt
      snapshot hStored hIds hSelected hContracts hRead hRun,
    hNext⟩

/-- Extracted net-settlement arithmetic composed with production-shaped raw
controller maps and raw pool state. The caller must establish that the
extracted operation's returned records are the records given to the host
commit, and that the shim market identity denotes the host address key. -/
theorem production_settlement_preserves_stored_reconciliation {n : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (template c : market_cache.Cache) (entry : types.pool.PoolNetSettleEntry)
    (ids : Fin n → Std.U64) (book : AccountShareBook n) (i : Fin n)
    (env next : EnvState) (result : types.pool.PoolNetSettleResult)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldSnapshot marketSnapshot : types.pool.MarketStateSnapshot)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, rawStateOfSnapshot oldSnapshot))
    (hLoad : loadMarket template oldSnapshot = c)
    (hEntrySupply : entry.supply_position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawSupply oldSupply))
    (hEntryDebt : entry.debt_position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebt))
    (hInv : PoolInv c) (hValue : ValueCeil c)
    (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hBook : SharesReconcile c book)
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hRun : netSettleWithLoad () entry (ok (loadMarket template oldSnapshot)) =
      ok (result, marketSnapshot))
    (hNewSupply : newSupply.scaledAmount = result.supply_position.scaled_amount)
    (hNewDebt : newDebt.scaledAmount = result.debt_position.scaled_amount)
    (hCommit : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot marketSnapshot) = ok next) :
    SharesReconcile (netSettleCache c marketSnapshot)
      (Function.update book i (settlementShares result)) ∧
    StoredBookRaw scope.controller (productionPositionKey key) ids next
      (Function.update book i (settlementShares result)) ∧
    readProductionSettlement scope key next =
      ok (replaceRawSupply (productionPositionKey key) newSupply oldSupply,
          replaceRawDebt (productionPositionKey key) newDebt oldDebt,
          rawStateOfSnapshot marketSnapshot) := by
  have hMatch := StoredBookRaw.selected_matches_production_read scope key ids env book i
    oldSupply oldDebt (rawStateOfSnapshot oldSnapshot) hSelected hStored hRead
  have hSupply : entry.supply_position.scaled_amount.val = (book i).1 :=
    hEntrySupply.trans hMatch.1
  have hDebt : entry.debt_position.scaled_amount.val = (book i).2 :=
    hEntryDebt.trans hMatch.2
  have hRun' : netSettleWithLoad () entry (ok c) = ok (result, marketSnapshot) := by
    simpa [hLoad] using hRun
  obtain ⟨_, _, _, hRecon, _, _, _⟩ :=
    net_settle_reconciles () entry c book i hBook hInv hValue hDecimals
      hSupply hDebt (result, marketSnapshot) hRun'
  have hStorage := StoredBookRaw.after_production_position_replacement scope key
    ids book i oldSupply oldDebt newSupply newDebt hStored hIds hSelected
    hContracts hCommit
  have hNext := readProductionSettlement_after_commit scope key hContracts hCommit
  exact ⟨hRecon, by simpa [settlementShares, hNewSupply, hNewDebt] using hStorage,
    hNext⟩

/-- Production-shaped same-market settlement preserves reconciliation and
fresh storage correspondence for every enumerated market. The complete
account and market enumerations remain caller obligations. -/
theorem production_settlement_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (template : market_cache.Cache) (entry : types.pool.PoolNetSettleEntry)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (result : types.pool.PoolNetSettleResult)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldSnapshot marketSnapshot : types.pool.MarketStateSnapshot)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, rawStateOfSnapshot oldSnapshot))
    (hLoad : loadMarket template oldSnapshot = caches market)
    (hEntrySupply : entry.supply_position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawSupply oldSupply))
    (hEntryDebt : entry.debt_position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebt))
    (hInv : PoolInv (caches market)) (hValue : ValueCeil (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolMarkets scope.pool keys env caches)
    (hRun : netSettleWithLoad () entry (ok (loadMarket template oldSnapshot)) =
      ok (result, marketSnapshot))
    (hNewSupply : newSupply.scaledAmount = result.supply_position.scaled_amount)
    (hNewDebt : newDebt.scaledAmount = result.debt_position.scaled_amount)
    (hCommit : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot marketSnapshot) = ok next) :
    let c' := netSettleCache (caches market) marketSnapshot
    MarketsReconcile (Function.update caches market c')
      (Function.update books market
        (Function.update (books market) account (settlementShares result))) ∧
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account (settlementShares result))) ∧
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market c') ∧
    readProductionSettlement scope key next =
      ok (replaceRawSupply (productionPositionKey key) newSupply oldSupply,
          replaceRawDebt (productionPositionKey key) newDebt oldDebt,
          rawStateOfSnapshot marketSnapshot) := by
  have hSelectedStored : StoredBookRaw scope.controller
      (productionPositionKey key) ids env (books market) := by
    simpa only [hKey] using hStored market
  obtain ⟨hLocal, _, hNext⟩ :=
    production_settlement_preserves_stored_reconciliation scope key template
      (caches market) entry ids (books market) account env next result
      oldSupply oldDebt oldSnapshot marketSnapshot newSupply newDebt
      hContracts hIds hAccount hRead hLoad hEntrySupply hEntryDebt
      hInv hValue hDecimals (hAll market) hSelectedStored hRun
      hNewSupply hNewDebt hCommit
  have hMatches := StoredBookRaw.selected_matches_production_read scope key
    ids env (books market) account oldSupply oldDebt
    (rawStateOfSnapshot oldSnapshot) hAccount hSelectedStored hRead
  have hSupply : entry.supply_position.scaled_amount.val =
      (books market account).1 := hEntrySupply.trans hMatches.1
  have hDebt : entry.debt_position.scaled_amount.val =
      (books market account).2 := hEntryDebt.trans hMatches.2
  have hRun' : netSettleWithLoad () entry (ok (caches market)) =
      ok (result, marketSnapshot) := by simpa [hLoad] using hRun
  obtain ⟨hSnapshot, _, _, _, _, _, _⟩ :=
    net_settle_reconciles () entry (caches market) (books market) account
      (hAll market) hInv hValue hDecimals hSupply hDebt
      (result, marketSnapshot) hRun'
  have hCommit' : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot (snapOf (netSettleCache (caches market) marketSnapshot))) =
        ok next := by simpa only [← hSnapshot] using hCommit
  have hRawBooks := StoredMarketsRaw.after_production_replacement scope keys ids
    books market account key env next oldSupply oldDebt
    (rawStateOfSnapshot oldSnapshot)
    (rawStateOfSnapshot marketSnapshot) newSupply newDebt
    hContracts hKeys hIds hKey hAccount hStored hRead hCommit
  have hRawPool := StoredProductionPoolMarkets.after_production_commit scope
    keys caches market key (netSettleCache (caches market) marketSnapshot)
    env next _ _ hStoredPool hKeys hKey hContracts hCommit'
  exact ⟨hAll.update market (netSettleCache (caches market) marketSnapshot) _ hLocal,
    by simpa [settlementShares, hNewSupply, hNewDebt] using hRawBooks,
    hRawPool, hNext⟩

/-- Reusable production-shaped supply-only storage composition. A local
accounting theorem supplies `hLocal`; this lemma carries it through all raw
controller books, pool slots, and the next read. -/
theorem production_supply_commit_preserves_all_markets
    {markets accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw) (newSupply : RawSupplyPosition)
    (c' : market_cache.Cache)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolMarkets scope.pool keys env caches)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hLocal : SharesReconcile c'
      (Function.update (books market) account
        (newSupply.scaledAmount.val, (books market account).2)))
    (hCommit : commitProductionSupplyMarket scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (rawStateOfSnapshot (snapOf c')) = ok next) :
    MarketsReconcile (Function.update caches market c')
      (Function.update books market
        (Function.update (books market) account
          (newSupply.scaledAmount.val, (books market account).2))) ∧
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account
          (newSupply.scaledAmount.val, (books market account).2))) ∧
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market c') ∧
    readProductionSettlement scope key next =
      ok (replaceRawSupply (productionPositionKey key) newSupply oldSupply,
          oldDebt, rawStateOfSnapshot (snapOf c')) := by
  have hRawBooks := StoredMarketsRaw.after_production_supply_replacement
    scope keys ids books market account key env next oldSupply oldDebt
    oldState (rawStateOfSnapshot (snapOf c')) newSupply hContracts hKeys
    hIds hKey hAccount hStored hRead hCommit
  have hRawPool := StoredProductionPoolMarkets.after_production_supply_commit
    scope keys caches market key c' env next _ hStoredPool hKeys hKey
    hContracts hCommit
  have hOldDebt := (readProductionSettlement_side_reads scope key env
    oldSupply oldDebt oldState hRead).2.1
  exact ⟨hAll.update market c' _ hLocal, hRawBooks, hRawPool,
    readProductionSettlement_after_supply_commit scope key hContracts
      hOldDebt hCommit⟩

/-- Reusable production-shaped debt-only storage composition for borrowing
and repayment, with the untouched supply side preserved. -/
theorem production_debt_commit_preserves_all_markets
    {markets accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw) (newDebt : RawDebtPosition)
    (c' : market_cache.Cache)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolMarkets scope.pool keys env caches)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hLocal : SharesReconcile c'
      (Function.update (books market) account
        ((books market account).1, newDebt.scaledAmount.val)))
    (hCommit : commitProductionDebtMarket scope key env
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot (snapOf c')) = ok next) :
    MarketsReconcile (Function.update caches market c')
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, newDebt.scaledAmount.val))) ∧
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, newDebt.scaledAmount.val))) ∧
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market c') ∧
    readProductionSettlement scope key next =
      ok (oldSupply,
          replaceRawDebt (productionPositionKey key) newDebt oldDebt,
          rawStateOfSnapshot (snapOf c')) := by
  have hRawBooks := StoredMarketsRaw.after_production_debt_replacement
    scope keys ids books market account key env next oldSupply oldDebt
    oldState (rawStateOfSnapshot (snapOf c')) newDebt hContracts hKeys
    hIds hKey hAccount hStored hRead hCommit
  have hRawPool := StoredProductionPoolMarkets.after_production_debt_commit
    scope keys caches market key c' env next _ hStoredPool hKeys hKey
    hContracts hCommit
  have hOldSupply := (readProductionSettlement_side_reads scope key env
    oldSupply oldDebt oldState hRead).1
  exact ⟨hAll.update market c' _ hLocal, hRawBooks, hRawPool,
    readProductionSettlement_after_debt_commit scope key hContracts
      hOldSupply hCommit⟩

/-- Extracted supply accounting joined to production-shaped one-side
controller storage and pool state across all enumerated markets. -/
theorem production_supply_preserves_all_markets
    {markets accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (entry : types.pool.PoolSupplyEntry)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw) (newSupply : RawSupplyPosition)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolMarkets scope.pool keys env caches)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hSync : ops.synced_market () entry.action.hub_asset = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawSupply oldSupply))
    (hRun : ops.supply.apply () entry = ok r)
    (hNewSupply : newSupply.scaledAmount = r.1.position.scaled_amount)
    (hCommit : commitProductionSupplyMarket scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (rawStateOfSnapshot r.2) = ok next) :
    ∃ c' : market_cache.Cache,
      r.2 = snapOf c' ∧ PoolInv c' ∧
      MarketsReconcile (Function.update caches market c')
        (Function.update books market
          (Function.update (books market) account
            (r.1.position.scaled_amount.val, (books market account).2))) ∧
      StoredMarketsRaw scope.controller keys ids next
        (Function.update books market
          (Function.update (books market) account
            (r.1.position.scaled_amount.val, (books market account).2))) ∧
      StoredProductionPoolMarkets scope.pool keys next
        (Function.update caches market c') ∧
      readProductionSettlement scope key next =
        ok (replaceRawSupply (productionPositionKey key) newSupply oldSupply,
            oldDebt, rawStateOfSnapshot r.2) ∧
      c'.cash.val = (caches market).cash.val + r.1.actual_amount.val := by
  have hSelectedStored : StoredBookRaw scope.controller
      (productionPositionKey key) ids env (books market) := by
    simpa only [hKey] using hStored market
  have hMatches := StoredBookRaw.selected_matches_production_read scope key
    ids env (books market) account oldSupply oldDebt oldState
    hAccount hSelectedStored hRead
  have hPositionBook : entry.action.position.scaled_amount.val =
      (books market account).1 := hPosition.trans hMatches.1
  obtain ⟨c', hSnapshot, hInv', hRecon, hCash⟩ :=
    supply_reconciles () entry (caches market) (books market) account
      (hAll market) hSync hInv hDecimals hPositionBook r hRun
  have hCommit' : commitProductionSupplyMarket scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (rawStateOfSnapshot (snapOf c')) = ok next := by
    simpa only [← hSnapshot] using hCommit
  have hLocal : SharesReconcile c'
      (Function.update (books market) account
        (newSupply.scaledAmount.val, (books market account).2)) := by
    simpa only [hNewSupply] using hRecon
  obtain ⟨hAll', hStored', hPool', hNext⟩ :=
    production_supply_commit_preserves_all_markets scope key keys ids caches
      books market account env next oldSupply oldDebt oldState newSupply c'
      hContracts hKeys hIds hKey hAccount hAll hStored hStoredPool hRead
      hLocal hCommit'
  exact ⟨c', hSnapshot, hInv',
    by simpa only [hNewSupply] using hAll',
    by simpa only [hNewSupply] using hStored', hPool',
    by simpa only [hSnapshot] using hNext, hCash⟩

/-- Borrowing with a production-shaped debt-map commit preserves all raw
storage books and pool slots; pool cash falls by the disbursed amount. -/
theorem production_borrow_preserves_all_markets
    {markets accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (entry : types.pool.PoolBorrowEntry)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw) (newDebt : RawDebtPosition)
    (r : ops.borrow.BorrowOutcome)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolMarkets scope.pool keys env caches)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hSync : ops.synced_market () entry.action.hub_asset = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebt))
    (hRun : ops.borrow.accounting () entry = ok r)
    (hNewDebt : newDebt.scaledAmount = r.mutation.position.scaled_amount)
    (hCommit : commitProductionDebtMarket scope key env
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot r.snapshot) = ok next) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
    MarketsReconcile (Function.update caches market r.cache)
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, r.mutation.position.scaled_amount.val))) ∧
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, r.mutation.position.scaled_amount.val))) ∧
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market r.cache) ∧
    readProductionSettlement scope key next =
      ok (oldSupply,
          replaceRawDebt (productionPositionKey key) newDebt oldDebt,
          rawStateOfSnapshot r.snapshot) ∧
    r.cache.cash.val = (caches market).cash.val - r.mutation.actual_amount.val := by
  have hSelectedStored : StoredBookRaw scope.controller
      (productionPositionKey key) ids env (books market) := by
    simpa only [hKey] using hStored market
  have hMatches := StoredBookRaw.selected_matches_production_read scope key
    ids env (books market) account oldSupply oldDebt oldState
    hAccount hSelectedStored hRead
  have hPositionBook : entry.action.position.scaled_amount.val =
      (books market account).2 := hPosition.trans hMatches.2
  obtain ⟨hSnapshot, hInv', hRecon, hCash⟩ :=
    borrow_reconciles () entry (caches market) (books market) account
      (hAll market) hSync hInv hDecimals hPositionBook r hRun
  have hCommit' : commitProductionDebtMarket scope key env
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot (snapOf r.cache)) = ok next := by
    simpa only [← hSnapshot] using hCommit
  have hLocal : SharesReconcile r.cache
      (Function.update (books market) account
        ((books market account).1, newDebt.scaledAmount.val)) := by
    simpa only [hNewDebt] using hRecon
  obtain ⟨hAll', hStored', hPool', hNext⟩ :=
    production_debt_commit_preserves_all_markets scope key keys ids caches
      books market account env next oldSupply oldDebt oldState newDebt r.cache
      hContracts hKeys hIds hKey hAccount hAll hStored hStoredPool hRead
      hLocal hCommit'
  exact ⟨hSnapshot, hInv',
    by simpa only [hNewDebt] using hAll',
    by simpa only [hNewDebt] using hStored', hPool',
    by simpa only [hSnapshot] using hNext, hCash⟩

/-- Repayment with a production-shaped debt-map commit preserves all raw
books and pool slots; accepted cash plus refund equals the requested amount. -/
theorem production_repay_preserves_all_markets
    {markets accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (action : types.pool.PoolAction)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw) (newDebt : RawDebtPosition)
    (r : ops.repay.RepayOutcome)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolMarkets scope.pool keys env caches)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hSync : ops.synced_market () action.hub_asset = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hPosition : action.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebt))
    (hRun : ops.repay.accounting () action = ok r)
    (hNewDebt : newDebt.scaledAmount = r.mutation.position.scaled_amount)
    (hCommit : commitProductionDebtMarket scope key env
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot r.snapshot) = ok next) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
    MarketsReconcile (Function.update caches market r.cache)
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, r.mutation.position.scaled_amount.val))) ∧
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account
          ((books market account).1, r.mutation.position.scaled_amount.val))) ∧
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market r.cache) ∧
    readProductionSettlement scope key next =
      ok (oldSupply,
          replaceRawDebt (productionPositionKey key) newDebt oldDebt,
          rawStateOfSnapshot r.snapshot) ∧
    r.cache.cash.val = (caches market).cash.val + r.mutation.actual_amount.val ∧
    action.amount.val = r.mutation.actual_amount.val + r.overpayment.val := by
  have hSelectedStored : StoredBookRaw scope.controller
      (productionPositionKey key) ids env (books market) := by
    simpa only [hKey] using hStored market
  have hMatches := StoredBookRaw.selected_matches_production_read scope key
    ids env (books market) account oldSupply oldDebt oldState
    hAccount hSelectedStored hRead
  have hPositionBook : action.position.scaled_amount.val =
      (books market account).2 := hPosition.trans hMatches.2
  obtain ⟨hSnapshot, hInv', hRecon, hCash, hRefund⟩ :=
    repay_reconciles () action (caches market) (books market) account
      (hAll market) hSync hInv hDecimals hPositionBook r hRun
  have hCommit' : commitProductionDebtMarket scope key env
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot (snapOf r.cache)) = ok next := by
    simpa only [← hSnapshot] using hCommit
  have hLocal : SharesReconcile r.cache
      (Function.update (books market) account
        ((books market account).1, newDebt.scaledAmount.val)) := by
    simpa only [hNewDebt] using hRecon
  obtain ⟨hAll', hStored', hPool', hNext⟩ :=
    production_debt_commit_preserves_all_markets scope key keys ids caches
      books market account env next oldSupply oldDebt oldState newDebt r.cache
      hContracts hKeys hIds hKey hAccount hAll hStored hStoredPool hRead
      hLocal hCommit'
  exact ⟨hSnapshot, hInv',
    by simpa only [hNewDebt] using hAll',
    by simpa only [hNewDebt] using hStored', hPool',
    by simpa only [hSnapshot] using hNext, hCash, hRefund⟩

/-- Normal and liquidation-mode withdrawals with production-shaped supply
storage preserve all enumerated market books; pool cash falls by the net
underlying transfer, after any withheld liquidation fee. -/
theorem production_withdraw_preserves_all_markets
    {markets accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (isLiquidation : Bool) (entry : types.pool.PoolWithdrawEntry)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw) (newSupply : RawSupplyPosition)
    (r : ops.withdraw.WithdrawOutcome)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolMarkets scope.pool keys env caches)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hSync : ops.synced_market () entry.action.hub_asset = ok (caches market))
    (hInv : PoolInv (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawSupply oldSupply))
    (hRun : ops.withdraw.accounting () isLiquidation entry = ok r)
    (hNewSupply : newSupply.scaledAmount = r.mutation.position.scaled_amount)
    (hCommit : commitProductionSupplyMarket scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (rawStateOfSnapshot r.snapshot) = ok next) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
    MarketsReconcile (Function.update caches market r.cache)
      (Function.update books market
        (Function.update (books market) account
          (r.mutation.position.scaled_amount.val, (books market account).2))) ∧
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account
          (r.mutation.position.scaled_amount.val, (books market account).2))) ∧
    StoredProductionPoolMarkets scope.pool keys next
      (Function.update caches market r.cache) ∧
    readProductionSettlement scope key next =
      ok (replaceRawSupply (productionPositionKey key) newSupply oldSupply,
          oldDebt, rawStateOfSnapshot r.snapshot) ∧
    r.cache.cash.val = (caches market).cash.val - r.net_transfer.val := by
  have hSelectedStored : StoredBookRaw scope.controller
      (productionPositionKey key) ids env (books market) := by
    simpa only [hKey] using hStored market
  have hMatches := StoredBookRaw.selected_matches_production_read scope key
    ids env (books market) account oldSupply oldDebt oldState
    hAccount hSelectedStored hRead
  have hPositionBook : entry.action.position.scaled_amount.val =
      (books market account).1 := hPosition.trans hMatches.1
  obtain ⟨hSnapshot, hInv', hRecon, hCash⟩ :=
    withdraw_reconciles () isLiquidation entry (caches market)
      (books market) account (hAll market) hSync hInv hDecimals
      hPositionBook r hRun
  have hCommit' : commitProductionSupplyMarket scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (rawStateOfSnapshot (snapOf r.cache)) = ok next := by
    simpa only [← hSnapshot] using hCommit
  have hLocal : SharesReconcile r.cache
      (Function.update (books market) account
        (newSupply.scaledAmount.val, (books market account).2)) := by
    simpa only [hNewSupply] using hRecon
  obtain ⟨hAll', hStored', hPool', hNext⟩ :=
    production_supply_commit_preserves_all_markets scope key keys ids caches
      books market account env next oldSupply oldDebt oldState newSupply r.cache
      hContracts hKeys hIds hKey hAccount hAll hStored hStoredPool hRead
      hLocal hCommit'
  exact ⟨hSnapshot, hInv',
    by simpa only [hNewSupply] using hAll',
    by simpa only [hNewSupply] using hStored', hPool',
    by simpa only [hSnapshot] using hNext, hCash⟩

/-- A successful settlement in one market preserves both pool-share
reconciliation and controller-storage correspondence across every modeled
market. The account and market enumerations must cover the protocol state. -/
theorem settlement_preserves_all_markets {markets accounts : Nat}
    (scope : SettlementScope) (template : market_cache.Cache)
    (amount : Std.I128)
    (poolKeys : Fin markets → types.pool.HubAssetKey)
    (positionKeys : Fin markets → RuntimeVal) (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (env next : EnvState) (result : types.pool.PoolNetSettleResult)
    (supply debt : PositionMap) (snapshot : types.pool.MarketStateSnapshot)
    (oldSupply oldDebt : Std.I128)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective (fun m => marketCodec.encodeKey (poolKeys m)))
    (hPoolKey : template.hub_asset = poolKeys market)
    (hKeys : Function.Injective positionKeys) (hIds : Function.Injective ids)
    (hPositionKey : scope.positionKey = positionKeys market)
    (hAccount : ids account = scope.account)
    (hMarketKey : (caches market).hub_asset = template.hub_asset)
    (hAsset : template.hub_asset.asset < 2^64)
    (hRead : readSettlement scope template.hub_asset env = ok (supply, debt, snapshot))
    (hLoad : loadMarket template snapshot = caches market)
    (hSupply : lookup scope.positionKey supply = some oldSupply)
    (hDebt : lookup scope.positionKey debt = some oldDebt)
    (hInv : PoolInv (caches market)) (hValue : ValueCeil (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hAll : MarketsReconcile caches books)
    (hStored : StoredMarkets scope.controller positionKeys ids env books)
    (hStoredPool : StoredPoolMarkets scope.pool poolKeys env caches)
    (hRun : settleFromStorage scope template amount env = ok (result, next)) :
    ∃ marketSnapshot : types.pool.MarketStateSnapshot,
      MarketsReconcile
        (Function.update caches market (netSettleCache (caches market) marketSnapshot))
        (Function.update books market
          (Function.update (books market) account (settlementShares result))) ∧
      StoredMarkets scope.controller positionKeys ids next
        (Function.update books market
          (Function.update (books market) account (settlementShares result))) ∧
      StoredPoolMarkets scope.pool poolKeys next
        (Function.update caches market (netSettleCache (caches market) marketSnapshot)) ∧
      readSettlement scope template.hub_asset next = ok
        (replacePosition scope.positionKey result.supply_position.scaled_amount supply,
         replacePosition scope.positionKey result.debt_position.scaled_amount debt,
         snapOf (netSettleCache (caches market) marketSnapshot)) := by
  have hSelectedStored : StoredBook scope.controller scope.positionKey ids env
      (books market) := by simpa only [hPositionKey] using hStored market
  have hMatches := StoredBook.selected_matches_read scope template.hub_asset ids env
    (books market) account supply debt snapshot hAccount hSelectedStored hRead
  have hBookSupply : oldSupply.val = (books market account).1 := by
    rw [← hMatches.1]
    simp [projectedShare, hSupply]
  have hBookDebt : oldDebt.val = (books market account).2 := by
    rw [← hMatches.2]
    simp [projectedShare, hDebt]
  obtain ⟨marketSnapshot, _, hCommit, hNextRead, _, _, _, _, hLocal⟩ :=
    settlement_reads_committed scope template (caches market) amount env next result
      supply debt snapshot oldSupply oldDebt hContracts hMarketKey hAsset hRead hLoad
      hSupply hDebt hInv hValue hDecimals (books market) account (hAll market)
      hBookSupply hBookDebt hRun
  have hFits : (snapOf (netSettleCache (caches market) marketSnapshot)).hub_asset.asset <
      2^64 := by
    simpa [snapOf, netSettleCache, hMarketKey] using hAsset
  exact ⟨marketSnapshot,
    hAll.update market (netSettleCache (caches market) marketSnapshot) _ hLocal,
    StoredMarkets.after_settlement scope template amount positionKeys ids books market account
      env next result supply debt snapshot hStored hKeys hIds hPositionKey hAccount
      hContracts hRead hRun,
    StoredPoolMarkets.after_account_commit scope template.hub_asset poolKeys caches market
      env next _ _ (netSettleCache (caches market) marketSnapshot) hStoredPool hPoolKeys
      hPoolKey hFits hContracts hCommit,
    hNextRead⟩

/-- The second modeled call reloads the committed first step. These two steps
therefore instantiate the reconciliation and cumulative rounding theorem. -/
theorem consecutive_settlements_trace (scope : SettlementScope) (c : market_cache.Cache)
    (firstAmount secondAmount : Std.I128) (before middle after : EnvState)
    (first second : types.pool.PoolNetSettleResult)
    (supply debt : PositionMap) (oldSupply oldDebt : Std.I128)
    (hContracts : scope.controller ≠ scope.pool) (hAsset : c.hub_asset.asset < 2^64)
    (hTime : c.last_timestamp = c.current_timestamp)
    (hRead : readSettlement scope c.hub_asset before = ok (supply, debt, snapOf c))
    (hSupply : lookup scope.positionKey supply = some oldSupply)
    (hDebt : lookup scope.positionKey debt = some oldDebt)
    (hInv : PoolInv c) (hValue : ValueCeil c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    {n : Nat} (book : AccountShareBook n) (ids : Fin n → Std.U64) (i : Fin n)
    (hBook : SharesReconcile c book)
    (hStored : StoredBook scope.controller scope.positionKey ids before book)
    (hIds : Function.Injective ids) (hSelected : ids i = scope.account)
    (hFirst : settleFromStorage scope c firstAmount before = ok (first, middle))
    (hSecond : settleFromStorage scope c secondAmount middle = ok (second, after)) :
    ∃ final finalBook supplyAfter debtAfter,
      NetSettleTrace c book [first.settled_amount.val, second.settled_amount.val] final finalBook ∧
      readSettlement scope c.hub_asset after = ok (supplyAfter, debtAfter, snapOf final) ∧
      lookup scope.positionKey supplyAfter =
        (if second.supply_position.scaled_amount = 0#i128 then none else some second.supply_position.scaled_amount) ∧
      lookup scope.positionKey debtAfter =
        (if second.debt_position.scaled_amount = 0#i128 then none else some second.debt_position.scaled_amount) ∧
      SharesReconcile final finalBook ∧
      StoredBook scope.controller scope.positionKey ids after finalBook := by
  have hMatches := StoredBook.selected_matches_read scope c.hub_asset ids before book i
    supply debt (snapOf c) hSelected hStored hRead
  have hBookSupply : oldSupply.val = (book i).1 := by
    rw [← hMatches.1]
    simp [projectedShare, hSupply]
  have hBookDebt : oldDebt.val = (book i).2 := by
    rw [← hMatches.2]
    simp [projectedShare, hDebt]
  obtain ⟨midMarket, hFirstStep, _, hMidRead, hMidSupply, hMidDebt, hMidInv, hMidValue, hMidBook⟩ :=
    settlement_reads_committed scope c c firstAmount before middle first supply debt (snapOf c)
      oldSupply oldDebt hContracts rfl hAsset hRead (loadMarket_snapshot c hTime)
      hSupply hDebt hInv hValue hDecimals book i hBook hBookSupply hBookDebt hFirst
  let c1 := netSettleCache c midMarket
  let book1 := Function.update book i (settlementShares first)
  let supply1 := replacePosition scope.positionKey first.supply_position.scaled_amount supply
  let debt1 := replacePosition scope.positionKey first.debt_position.scaled_amount debt
  have hMidStored : StoredBook scope.controller scope.positionKey ids middle book1 :=
    StoredBook.after_settlement scope c firstAmount ids book i before middle first supply debt
      (snapOf c) hStored hIds hSelected hContracts hRead hFirst
  have hInputs : lookup scope.positionKey supply1 = some first.supply_position.scaled_amount ∧
      lookup scope.positionKey debt1 = some first.debt_position.scaled_amount := by
    have hEntry : ∃ entry, settlementEntry scope c.hub_asset secondAmount supply1 debt1 = ok entry := by
      unfold settleFromStorage at hSecond
      rw [hMidRead, bind_ok] at hSecond
      obtain ⟨entry, hEntry, _⟩ := result_bind_ok hSecond
      exact ⟨entry, hEntry⟩
    obtain ⟨entry, hEntry⟩ := hEntry
    change lookup scope.positionKey supply1 = _ at hMidSupply
    change lookup scope.positionKey debt1 = _ at hMidDebt
    by_cases hS : first.supply_position.scaled_amount = 0#i128
    · simp [hS] at hMidSupply
      simp [settlementEntry, hMidSupply, Result.fail_eq_vis] at hEntry
    · by_cases hD : first.debt_position.scaled_amount = 0#i128
      · simp [hS] at hMidSupply
        simp [hD] at hMidDebt
        simp [settlementEntry, hMidSupply, hMidDebt, Result.fail_eq_vis] at hEntry
      · simpa [hS, hD] using And.intro hMidSupply hMidDebt
  have hSupply1 : first.supply_position.scaled_amount.val = (book1 i).1 := by
    simp [book1, settlementShares]
  have hDebt1 : first.debt_position.scaled_amount.val = (book1 i).2 := by
    simp [book1, settlementShares]
  obtain ⟨lastMarket, hLastStep, _, hLastRead, hLastSupply, hLastDebt, _, _, hLastBook⟩ :=
    settlement_reads_committed scope c c1 secondAmount middle after second supply1 debt1 (snapOf c1)
      first.supply_position.scaled_amount first.debt_position.scaled_amount hContracts rfl hAsset
      hMidRead (loadMarket_after_settlement c midMarket hTime) hInputs.1 hInputs.2
      hMidInv hMidValue hDecimals book1 i hMidBook hSupply1 hDebt1 hSecond
  have hLastStored : StoredBook scope.controller scope.positionKey ids after
      (Function.update book1 i (settlementShares second)) :=
    StoredBook.after_settlement scope c secondAmount ids book1 i middle after second
      supply1 debt1 (snapOf c1) hMidStored hIds hSelected hContracts hMidRead hSecond
  exact ⟨_, _, _, _, .cons i () _ _ rfl hBookSupply hBookDebt hFirstStep
    (.cons i () _ _ rfl hSupply1 hDebt1 hLastStep (.nil _ _)),
    hLastRead, hLastSupply, hLastDebt, hLastBook, hLastStored⟩

/-- Pool-side financial-slot projection of an ordered bad-debt seizure batch.
Each seizure commits its market snapshot before the next entry runs. -/
def commitProductionBadDebtPoolBatch (pool : Auth.ContractId) :
    List (ProductionMarketKey × types.pool.PoolStateRaw) → EnvState → Result EnvState
  | [], env => ok env
  | (key, state) :: rest, env => do
      let afterWrite ← storageSetOn env pool productionPoolStateCodec key state
      commitProductionBadDebtPoolBatch pool rest afterWrite

/-- The value a later pool call sees after an ordered seizure batch. Repeated
market keys take their final committed value. -/
def badDebtBatchLatest (key : ProductionMarketKey)
    (initial : Option types.pool.PoolStateRaw) :
    List (ProductionMarketKey × types.pool.PoolStateRaw) →
      Option types.pool.PoolStateRaw
  | [] => initial
  | (writtenKey, state) :: rest =>
      badDebtBatchLatest key (if writtenKey = key then some state else initial) rest

/-- Every market read observes its last write in the batch, including when
deposit and debt entries use the same market key. -/
theorem read_after_bad_debt_pool_batch (pool : Auth.ContractId)
    (key : ProductionMarketKey)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState) (initial : Option types.pool.PoolStateRaw)
    (hRead : readAt env pool productionPoolStateCodec key = ok initial)
    (hBatch : commitProductionBadDebtPoolBatch pool writes env = ok next) :
    readAt next pool productionPoolStateCodec key =
      ok (badDebtBatchLatest key initial writes) := by
  induction writes generalizing env initial with
  | nil =>
      simp only [commitProductionBadDebtPoolBatch, ok.injEq] at hBatch
      subst next
      simpa [badDebtBatchLatest] using hRead
  | cons head rest ih =>
      rcases head with ⟨writtenKey, state⟩
      simp only [commitProductionBadDebtPoolBatch] at hBatch
      obtain ⟨mid, hWrite, hRest⟩ := result_bind_ok hBatch
      have hMid : readAt mid pool productionPoolStateCodec key =
          ok (if writtenKey = key then some state else initial) := by
        by_cases hSame : writtenKey = key
        · subst writtenKey
          simpa using
            (readAt_after_set hWrite (productionPoolStateCodec_roundtrip state))
        · have hNe : (⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ :
              Storage.Slot Auth.ContractId RuntimeVal) ≠
              ⟨pool, .persistent, productionPoolStateCodec.encodeKey writtenKey⟩ := by
            intro hEq
            exact hSame (productionPoolStateKey_injective
              (congrArg Storage.Slot.key hEq).symm)
          simpa [hSame] using
            (readAt_frame (storageSetOn_preserves_ctx hWrite)
              (storageSetOn_preserves_other_slots hWrite _ hNe)).trans hRead
      simpa [badDebtBatchLatest] using ih mid
        (if writtenKey = key then some state else initial) hMid hRest

/-- A next-call cache load after an arbitrary ordered batch reconstructs the
last committed state for that market, even when the key was written twice. -/
theorem loadCacheFromHost_after_bad_debt_batch (pool : Auth.ContractId)
    (key : ProductionMarketKey)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState) (initial : Option types.pool.PoolStateRaw)
    (template : market_cache.Cache) (now : Std.U64)
    (latest : types.pool.PoolStateRaw)
    (hRead : readAt env pool productionPoolStateCodec key = ok initial)
    (hBatch : commitProductionBadDebtPoolBatch pool writes env = ok next)
    (hLatest : badDebtBatchLatest key initial writes = some latest) :
    loadCacheFromHost next pool key template now =
      ok (some (cacheFromStoredRaw template now latest)) := by
  apply loadCacheFromHost_of_read
  rw [read_after_bad_debt_pool_batch pool key writes env next initial hRead hBatch]
  simp [hLatest]

private theorem readAt_after_bad_debt_pool_batch_other_contract
    {K V E : Type} (pool contract : Auth.ContractId)
    (codec : Storage.Codec K RuntimeVal V RuntimeVal E) (key : K)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState) (hContracts : contract ≠ pool)
    (hBatch : commitProductionBadDebtPoolBatch pool writes env = ok next) :
    readAt next contract codec key = readAt env contract codec key := by
  induction writes generalizing env with
  | nil =>
      simp only [commitProductionBadDebtPoolBatch, ok.injEq] at hBatch
      subst next
      rfl
  | cons head rest ih =>
      rcases head with ⟨writtenKey, state⟩
      simp only [commitProductionBadDebtPoolBatch] at hBatch
      obtain ⟨mid, hWrite, hRest⟩ := result_bind_ok hBatch
      have hNe : (⟨contract, .persistent, codec.encodeKey key⟩ :
          Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨pool, .persistent, productionPoolStateCodec.encodeKey writtenKey⟩ := by
        intro hEq
        exact hContracts (congrArg Storage.Slot.contract hEq)
      exact (ih mid hRest).trans
        (readAt_frame (storageSetOn_preserves_ctx hWrite)
          (storageSetOn_preserves_other_slots hWrite _ hNe))

/-- Pool seizure writes do not move SAC balances. -/
theorem bad_debt_pool_batch_preserves_sac_balances
    (pool tokenId : Auth.ContractId)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState) (hDistinct : pool ≠ tokenId)
    (hBatch : commitProductionBadDebtPoolBatch pool writes env = ok next) :
    ∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  induction writes generalizing env with
  | nil =>
      simp only [commitProductionBadDebtPoolBatch, ok.injEq] at hBatch
      subst next
      intro owner
      rfl
  | cons head rest ih =>
      rcases head with ⟨key, state⟩
      simp only [commitProductionBadDebtPoolBatch] at hBatch
      obtain ⟨mid, hWrite, hRest⟩ := result_bind_ok hBatch
      intro owner
      rw [ih mid hRest owner, storageSetOn_preserves_sacBal hDistinct hWrite owner]

/-- Interest accrual followed by same-market net settlement reconciles the
post-settlement account shares with pool totals. Accrual mints equal supplied
and protocol revenue shares, while the settlement itself moves no cash. -/
theorem net_settle_after_accrual_reconciles {accounts : Nat}
    (c synced : market_cache.Cache) (book : AccountShareBook accounts)
    (account : Fin accounts) (entry : types.pool.PoolNetSettleEntry)
    (result : types.pool.PoolNetSettleResult)
    (snapshot : types.pool.MarketStateSnapshot)
    (hBook : SharesReconcile c book)
    (hInv : PoolInv c)
    (hRates : PoolAeneas.RatesProofs.ValidRateModel c.params)
    (hValue : ValueCeil c)
    (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hSupply : entry.supply_position.scaled_amount.val = (book account).1)
    (hDebt : entry.debt_position.scaled_amount.val = (book account).2)
    (hSync : interest.global_sync () c = ok synced)
    (hSettle : netSettleWithLoad () entry (ok synced) = ok (result, snapshot)) :
    let final := netSettleCache synced snapshot
    snapshot = snapOf final ∧ PoolInv final ∧ ValueCeil final ∧
      SharesReconcile final
        (Function.update book account (settlementShares result)) ∧
      final.cash = c.cash ∧
      synced.supplied.val - c.supplied.val =
        synced.revenue.val - c.revenue.val ∧
      synced.borrowed = c.borrowed := by
  have hDomain : AccrualDomain c := AccrualDomain.of_poolInv hInv hRates
  have hSyncedBook : SharesReconcile synced book := by
    have h := global_sync_reconciles () c book hBook hDomain
    rw [hSync] at h
    simpa using h
  obtain ⟨hSyncedInv, hParams⟩ :=
    global_sync_preserves_poolInv_and_params c synced hInv hRates hSync
  have hSyncedValue : ValueCeil synced := by
    have h := global_sync_keeps_ceiling () c hDomain hValue
    rw [hSync] at h
    simpa using h
  have hSyncedDecimals : synced.params.asset_decimals.val ≤ 18 := by
    rw [hParams]
    exact hDecimals
  obtain ⟨hSnapshot, hFinalInv, hFinalValue, hFinalBook, _, _, _⟩ :=
    net_settle_reconciles () entry synced book account hSyncedBook hSyncedInv
      hSyncedValue hSyncedDecimals hSupply hDebt (result, snapshot) hSettle
  obtain ⟨hAccrualShares, hAccrualDebt, hAccrualCash⟩ :=
    global_sync_accounting_delta c synced hDomain hSync
  exact ⟨hSnapshot, hFinalInv, hFinalValue, hFinalBook,
    by simpa [netSettleCache] using hAccrualCash,
    hAccrualShares, hAccrualDebt⟩

/-- Accrual followed by seizure preserves share reconciliation, including
protocol revenue shares minted during synchronization. -/
theorem bad_debt_seize_after_accrual_reconciles {accounts : Nat}
    (c synced : market_cache.Cache) (book : AccountShareBook accounts)
    (account : Fin accounts) (entry : types.pool.PoolSeizeEntry)
    (snapshot : types.pool.MarketStateSnapshot)
    (hBook : SharesReconcile c book)
    (hInv : PoolInv c)
    (hRates : PoolAeneas.RatesProofs.ValidRateModel c.params)
    (hValue : ValueCeil c)
    (hShares : entry.position.scaled_amount.val =
      match entry.side with
      | .Deposit => (book account).1
      | .Borrow => (book account).2)
    (hSync : interest.global_sync () c = ok synced)
    (hSeize : seizeWithLoad () entry (ok synced) = ok snapshot) :
    let final := seizeCache synced snapshot
    let position := match entry.side with
      | .Deposit => (0, (book account).2)
      | .Borrow => ((book account).1, 0)
    snapshot = snapOf final ∧ PoolInv final ∧ ValueCeil final ∧
      SharesReconcile final (Function.update book account position) ∧
      final.cash = c.cash ∧
      synced.supplied.val - c.supplied.val =
        synced.revenue.val - c.revenue.val ∧
      synced.borrowed = c.borrowed := by
  have hDomain : AccrualDomain c := AccrualDomain.of_poolInv hInv hRates
  have hSyncedBook : SharesReconcile synced book := by
    have h := global_sync_reconciles () c book hBook hDomain
    rw [hSync] at h
    simpa using h
  have hSyncedInv : PoolInv synced :=
    (global_sync_preserves_poolInv_and_params c synced hInv hRates hSync).1
  have hSyncedValue : ValueCeil synced := by
    have h := global_sync_keeps_ceiling () c hDomain hValue
    rw [hSync] at h
    simpa using h
  obtain ⟨hSnapshot, hFinalInv, hFinalValue, hFinalBook, _, _⟩ :=
    seize_reconciles () entry synced book account hSyncedBook hSyncedInv
      hSyncedValue hShares snapshot hSeize
  obtain ⟨hAccrualShares, hAccrualDebt, hAccrualCash⟩ :=
    global_sync_accounting_delta c synced hDomain hSync
  exact ⟨hSnapshot, hFinalInv, hFinalValue, hFinalBook,
    by simpa [seizeCache] using hAccrualCash,
    hAccrualShares, hAccrualDebt⟩

/-- The extracted seizure entrypoint uses the loaded market and its successful
interest synchronization result before applying the seizure. -/
private theorem seizeWithLoad_of_apply_and_sync
    (entry : types.pool.PoolSeizeEntry)
    (cache synced : market_cache.Cache)
    (snapshot : types.pool.MarketStateSnapshot)
    (hLoad : market_cache.Cache.load () entry.hub_asset = ok cache)
    (hSync : interest.global_sync () cache = ok synced)
    (hApply : ops.seize.apply () entry = ok snapshot) :
    seizeWithLoad () entry (ok synced) = ok snapshot := by
  rw [seize_apply_eq_with_load] at hApply
  unfold ops.synced_market at hApply
  rw [hLoad, bind_ok, hSync] at hApply
  exact hApply

/-- The extracted storage shim is keyed only by market, so two successful
`Cache.load` calls for the same key return the same cache. This is a useful
diagnostic for repeated-market traces: a changed cache cannot be reloaded
through this shim, even if the host storage write has committed. -/
theorem extracted_cache_load_same_key
    (key : types.pool.HubAssetKey) (before after : market_cache.Cache)
    (hBefore : market_cache.Cache.load () key = ok before)
    (hAfter : market_cache.Cache.load () key = ok after) :
    before = after := by
  rw [hBefore] at hAfter
  simp only [ok.injEq] at hAfter
  exact hAfter

theorem extracted_cache_load_cannot_observe_changed_state
    (key : types.pool.HubAssetKey) (before after : market_cache.Cache)
    (hBefore : market_cache.Cache.load () key = ok before)
    (hAfter : market_cache.Cache.load () key = ok after)
    (hChanged : rawStateOfSnapshot (snapOf before) ≠
      rawStateOfSnapshot (snapOf after)) : False := by
  exact hChanged (congrArg (fun c => rawStateOfSnapshot (snapOf c))
    (extracted_cache_load_same_key key before after hBefore hAfter))

/-- Each trace step uses the extracted post-load seizure body on the cache
represented by the current host state. The cache's params and timestamp still
need a host load correspondence proof for deployed entrypoint coverage. -/
inductive ProductionBadDebtTrace {markets accounts : Nat}
    (pool : Auth.ContractId) (keys : Fin markets → ProductionMarketKey)
    (account : Fin accounts) :
    List (Fin markets × types.shared.AccountPositionType) →
    List (ProductionMarketKey × types.pool.PoolStateRaw) →
    (Fin markets → market_cache.Cache) →
    (Fin markets → AccountShareBook accounts) → EnvState →
    (Fin markets → market_cache.Cache) →
    (Fin markets → AccountShareBook accounts) → EnvState → Prop where
  | nil (caches books env) :
      ProductionBadDebtTrace pool keys account [] [] caches books env caches books env
  | cons (caches books before afterWrite finalCaches finalBooks finalEnv)
      (market : Fin markets) (entry : types.pool.PoolSeizeEntry)
      (synced : market_cache.Cache)
      (snapshot : types.pool.MarketStateSnapshot)
      (restSides : List (Fin markets × types.shared.AccountPositionType))
      (rest : List (ProductionMarketKey × types.pool.PoolStateRaw))
      (hMarket : entry.hub_asset = (caches market).hub_asset)
      (hStored : readAt before pool productionPoolStateCodec (keys market) =
        ok (some (rawStateOfCache (caches market))))
      (hShares : entry.position.scaled_amount.val =
        match entry.side with
        | .Deposit => (books market account).1
        | .Borrow => (books market account).2)
      (hClock : (caches market).last_timestamp.val ≤
        (caches market).current_timestamp.val)
      (hSync : interest.global_sync () (caches market) = ok synced)
      (hRun : seizeWithLoad () entry (ok synced) = ok snapshot)
      (hWrite : storageSetOn before pool productionPoolStateCodec (keys market)
        (rawStateOfSnapshot snapshot) = ok afterWrite)
      (hRest : ProductionBadDebtTrace pool keys account restSides rest
        (Function.update caches market (seizeCache synced snapshot))
        (Function.update books market
          (Function.update (books market) account
            (match entry.side with
             | .Deposit => (0, (books market account).2)
             | .Borrow => ((books market account).1, 0))))
        afterWrite finalCaches finalBooks finalEnv) :
      ProductionBadDebtTrace pool keys account
        ((market, entry.side) :: restSides)
        ((keys market, rawStateOfSnapshot snapshot) :: rest)
        caches books before finalCaches finalBooks finalEnv

private def badDebtSideShares (side : types.shared.AccountPositionType)
    (shares : Int × Int) : Int :=
  match side with
  | .Deposit => shares.1
  | .Borrow => shares.2

/-- A nonzero projected share must come from an entry in the controller map.
This is the list-level coverage fact behind production's `Map::iter` loops. -/
theorem projectedShare_nonzero_mem_keys (key : RuntimeVal) (positions : PositionMap)
    (hNonzero : projectedShare key positions ≠ 0) :
    key ∈ positions.map Prod.fst := by
  induction positions with
  | nil => simp [projectedShare, lookup] at hNonzero
  | cons head rest ih =>
      rcases head with ⟨headKey, shares⟩
      by_cases hKey : headKey = key
      · simp [hKey]
      · have hTail : projectedShare key rest ≠ 0 := by
          simpa [projectedShare, lookup, hKey] using hNonzero
        simp only [List.map_cons, List.mem_cons]
        exact Or.inr (ih hTail)

theorem projectedRawSupply_nonzero_mem_keys (key : RuntimeVal)
    (positions : RawSupplyMap)
    (hNonzero : projectedShare key (projectRawSupply positions) ≠ 0) :
    key ∈ positions.map Prod.fst := by
  have h := projectedShare_nonzero_mem_keys key (projectRawSupply positions) hNonzero
  simpa [projectRawSupply, List.map_map, Function.comp_def] using h

theorem projectedRawDebt_nonzero_mem_keys (key : RuntimeVal)
    (positions : RawDebtMap)
    (hNonzero : projectedShare key (projectRawDebt positions) ≠ 0) :
    key ∈ positions.map Prod.fst := by
  have h := projectedShare_nonzero_mem_keys key (projectRawDebt positions) hNonzero
  simpa [projectRawDebt, List.map_map, Function.comp_def] using h

/-- Market-side sequence produced by the two production cleanup loops: all
supply entries first, then all borrow entries. -/
def badDebtRawSides (supply : RawSupplyMap) (debt : RawDebtMap) :
    List (RuntimeVal × types.shared.AccountPositionType) :=
  supply.map (fun p => (p.1, .Deposit)) ++
    debt.map (fun p => (p.1, .Borrow))

theorem badDebtRawSides_has_nonzero_supply (key : RuntimeVal)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (hNonzero : projectedShare key (projectRawSupply supply) ≠ 0) :
    (key, .Deposit) ∈ badDebtRawSides supply debt := by
  have hKey := projectedRawSupply_nonzero_mem_keys key supply hNonzero
  simp only [badDebtRawSides, List.mem_append]
  left
  obtain ⟨p, hp, hEq⟩ := List.mem_map.mp hKey
  exact List.mem_map.mpr ⟨p, hp, by simp [← hEq]⟩

theorem badDebtRawSides_has_nonzero_debt (key : RuntimeVal)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (hNonzero : projectedShare key (projectRawDebt debt) ≠ 0) :
    (key, .Borrow) ∈ badDebtRawSides supply debt := by
  have hKey := projectedRawDebt_nonzero_mem_keys key debt hNonzero
  simp only [badDebtRawSides, List.mem_append]
  right
  obtain ⟨p, hp, hEq⟩ := List.mem_map.mp hKey
  exact List.mem_map.mpr ⟨p, hp, by simp [← hEq]⟩

def badDebtTraceRawSides {markets : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (steps : List (Fin markets × types.shared.AccountPositionType)) :
    List (RuntimeVal × types.shared.AccountPositionType) :=
  steps.map (fun p => (productionPositionKey (keys p.1), p.2))

/-- Finite-market projection of the two controller maps. The index records
which enumerated market owns each production `HubAssetKey`. -/
def rawBadDebtSupplyOfIndexed {markets : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (positions : List (Fin markets × RawSupplyPosition)) : RawSupplyMap :=
  positions.map (fun p => (productionPositionKey (keys p.1), p.2))

def rawBadDebtDebtOfIndexed {markets : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (positions : List (Fin markets × RawDebtPosition)) : RawDebtMap :=
  positions.map (fun p => (productionPositionKey (keys p.1), p.2))

/-- The source cleanup loop visits every supply entry before every debt entry. -/
def badDebtStepsOfIndexed {markets : Nat}
    (supply : List (Fin markets × RawSupplyPosition))
    (debt : List (Fin markets × RawDebtPosition)) :
    List (Fin markets × types.shared.AccountPositionType) :=
  supply.map (fun p => (p.1, .Deposit)) ++
    debt.map (fun p => (p.1, .Borrow))

theorem badDebtStepsOfIndexed_raw_order {markets : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (supply : List (Fin markets × RawSupplyPosition))
    (debt : List (Fin markets × RawDebtPosition)) :
    badDebtTraceRawSides keys (badDebtStepsOfIndexed supply debt) =
      badDebtRawSides (rawBadDebtSupplyOfIndexed keys supply)
        (rawBadDebtDebtOfIndexed keys debt) := by
  simp [badDebtTraceRawSides, badDebtStepsOfIndexed, badDebtRawSides,
    rawBadDebtSupplyOfIndexed, rawBadDebtDebtOfIndexed,
    List.map_append, List.map_map, Function.comp_def]

theorem badDebtTraceRawSides_mem_injective {markets : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (steps : List (Fin markets × types.shared.AccountPositionType))
    (market : Fin markets) (side : types.shared.AccountPositionType)
    (hKeys : Function.Injective (fun m => productionPositionKey (keys m)))
    (hMem : (productionPositionKey (keys market), side) ∈
      badDebtTraceRawSides keys steps) :
    (market, side) ∈ steps := by
  obtain ⟨p, hp, hEq⟩ := List.mem_map.mp hMem
  rcases p with ⟨found, foundSide⟩
  have hMarket : found = market := hKeys (congrArg Prod.fst hEq)
  have hSide : foundSide = side := congrArg Prod.snd hEq
  subst found
  subst foundSide
  exact hp

/-- If the trace side sequence equals the controller's two raw-map iterations,
every nonzero recorded position is represented by a seizure step. -/
theorem bad_debt_coverage_from_raw_maps {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (account : Fin accounts)
    (env : EnvState) (books : Fin markets → AccountShareBook accounts)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (steps : List (Fin markets × types.shared.AccountPositionType))
    (hSelected : ids account = scope.account)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hSupplyRead : readRawSupply env scope.controller scope.account = ok supply)
    (hDebtRead : readRawDebt env scope.controller scope.account = ok debt)
    (hTraceOrder : badDebtTraceRawSides keys steps = badDebtRawSides supply debt)
    (hKeys : Function.Injective (fun m => productionPositionKey (keys m))) :
    ∀ market side,
      badDebtSideShares side (books market account) = 0 ∨
        (market, side) ∈ steps := by
  intro market side
  have hBook := hStored market account
  rw [hSelected] at hBook
  unfold readAccountSharesRaw at hBook
  rw [hSupplyRead, bind_ok, hDebtRead, bind_ok] at hBook
  simp only [ok.injEq] at hBook
  have hSupplyBook := congrArg Prod.fst hBook
  have hDebtBook := congrArg Prod.snd hBook
  cases side with
  | Deposit =>
      by_cases hZero : (books market account).1 = 0
      · exact Or.inl hZero
      · right
        have hNonzero : projectedShare (productionPositionKey (keys market))
            (projectRawSupply supply) ≠ 0 := by
          intro hEq
          exact hZero (hSupplyBook.symm.trans hEq)
        have hMem := badDebtRawSides_has_nonzero_supply
          (productionPositionKey (keys market)) supply debt hNonzero
        rw [← hTraceOrder] at hMem
        exact badDebtTraceRawSides_mem_injective keys steps market .Deposit hKeys hMem
  | Borrow =>
      by_cases hZero : (books market account).2 = 0
      · exact Or.inl hZero
      · right
        have hNonzero : projectedShare (productionPositionKey (keys market))
            (projectRawDebt debt) ≠ 0 := by
          intro hEq
          exact hZero (hDebtBook.symm.trans hEq)
        have hMem := badDebtRawSides_has_nonzero_debt
          (productionPositionKey (keys market)) supply debt hNonzero
        rw [← hTraceOrder] at hMem
        exact badDebtTraceRawSides_mem_injective keys steps market .Borrow hKeys hMem

theorem ProductionBadDebtTrace.preserves_zero_side {markets accounts : Nat}
    {pool : Auth.ContractId} {keys : Fin markets → ProductionMarketKey}
    {account : Fin accounts}
    {steps : List (Fin markets × types.shared.AccountPositionType)}
    {writes : List (ProductionMarketKey × types.pool.PoolStateRaw)}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {books finalBooks : Fin markets → AccountShareBook accounts}
    {env finalEnv : EnvState}
    (trace : ProductionBadDebtTrace pool keys account steps writes
      caches books env finalCaches finalBooks finalEnv)
    (target : Fin markets) (side : types.shared.AccountPositionType)
    (hZero : badDebtSideShares side (books target account) = 0) :
    badDebtSideShares side (finalBooks target account) = 0 := by
  induction trace with
  | nil => exact hZero
  | cons caches books before afterWrite finalCaches finalBooks finalEnv market entry
      synced snapshot restSides rest hMarket hStored hShares hClock hSync hRun hWrite hRest ih =>
      apply ih
      by_cases hm : target = market
      · subst target
        cases side <;> cases hs : entry.side <;>
          simp [badDebtSideShares] at hZero ⊢ <;> exact hZero
      · simpa only [Function.update_of_ne hm] using hZero

theorem ProductionBadDebtTrace.covered_side_zero {markets accounts : Nat}
    {pool : Auth.ContractId} {keys : Fin markets → ProductionMarketKey}
    {account : Fin accounts}
    {steps : List (Fin markets × types.shared.AccountPositionType)}
    {writes : List (ProductionMarketKey × types.pool.PoolStateRaw)}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {books finalBooks : Fin markets → AccountShareBook accounts}
    {env finalEnv : EnvState}
    (trace : ProductionBadDebtTrace pool keys account steps writes
      caches books env finalCaches finalBooks finalEnv)
    (target : Fin markets) (side : types.shared.AccountPositionType)
    (hCovered : (target, side) ∈ steps) :
    badDebtSideShares side (finalBooks target account) = 0 := by
  induction trace with
  | nil => simp at hCovered
  | cons caches books before afterWrite finalCaches finalBooks finalEnv market entry
      synced snapshot restSides rest hMarket hStored hShares hClock hSync hRun hWrite hRest ih =>
      simp only [List.mem_cons] at hCovered
      rcases hCovered with hHead | hTail
      · have hm : target = market := congrArg Prod.fst hHead
        have hs : side = entry.side := congrArg Prod.snd hHead
        subst target
        subst side
        have hStep : badDebtSideShares entry.side
            ((Function.update books market
              (Function.update (books market) account
                (match entry.side with
                 | .Deposit => (0, (books market account).2)
                 | .Borrow => ((books market account).1, 0)))) market account) = 0 := by
          cases entry.side <;> simp [badDebtSideShares]
        exact hRest.preserves_zero_side market entry.side hStep
      · exact ih hTail

/-- Seizing one account never changes any other account's share book entry,
even across repeated writes to the same market. -/
theorem ProductionBadDebtTrace.other_account_unchanged {markets accounts : Nat}
    {pool : Auth.ContractId} {keys : Fin markets → ProductionMarketKey}
    {account : Fin accounts}
    {steps : List (Fin markets × types.shared.AccountPositionType)}
    {writes : List (ProductionMarketKey × types.pool.PoolStateRaw)}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {books finalBooks : Fin markets → AccountShareBook accounts}
    {env finalEnv : EnvState}
    (trace : ProductionBadDebtTrace pool keys account steps writes
      caches books env finalCaches finalBooks finalEnv)
    (market : Fin markets) (other : Fin accounts) (hOther : other ≠ account) :
    finalBooks market other = books market other := by
  induction trace with
  | nil => rfl
  | cons caches books before afterWrite finalCaches finalBooks finalEnv selected entry
      synced snapshot restSides rest hMarket hStored hShares hClock hSync hRun hWrite hRest ih =>
      rw [ih]
      by_cases hm : market = selected
      · subst market
        simp only [Function.update_self, Function.update_of_ne hOther]
      · simp only [Function.update_of_ne hm]

theorem ProductionBadDebtTrace.commits_batch {markets accounts : Nat}
    {pool : Auth.ContractId} {keys : Fin markets → ProductionMarketKey}
    {account : Fin accounts}
    {steps : List (Fin markets × types.shared.AccountPositionType)}
    {writes : List (ProductionMarketKey × types.pool.PoolStateRaw)}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {books finalBooks : Fin markets → AccountShareBook accounts}
    {env finalEnv : EnvState}
    (trace : ProductionBadDebtTrace pool keys account steps writes
      caches books env finalCaches finalBooks finalEnv) :
    commitProductionBadDebtPoolBatch pool writes env = ok finalEnv := by
  induction trace with
  | nil => rfl
  | cons _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ hWrite _ ih =>
      simp only [commitProductionBadDebtPoolBatch]
      rw [hWrite, bind_ok]
      exact ih

/-- Every successful trace retains exact share reconciliation in every
enumerated market, plus pool invariants and the value ceiling. -/
theorem ProductionBadDebtTrace.preserves_accounting {markets accounts : Nat}
    {pool : Auth.ContractId} {keys : Fin markets → ProductionMarketKey}
    {account : Fin accounts}
    {steps : List (Fin markets × types.shared.AccountPositionType)}
    {writes : List (ProductionMarketKey × types.pool.PoolStateRaw)}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {books finalBooks : Fin markets → AccountShareBook accounts}
    {env finalEnv : EnvState}
    (trace : ProductionBadDebtTrace pool keys account steps writes
      caches books env finalCaches finalBooks finalEnv)
    (hBooks : MarketsReconcile caches books)
    (hInv : ∀ market, PoolInv (caches market))
    (hRates : ∀ market,
      PoolAeneas.RatesProofs.ValidRateModel (caches market).params)
    (hValue : ∀ market, ValueCeil (caches market)) :
    MarketsReconcile finalCaches finalBooks ∧
      (∀ market, PoolInv (finalCaches market)) ∧
      (∀ market, ValueCeil (finalCaches market)) ∧
      (∀ market, (finalCaches market).cash = (caches market).cash) := by
  induction trace with
  | nil => exact ⟨hBooks, hInv, hValue, fun _ => rfl⟩
  | cons caches books before afterWrite finalCaches finalBooks finalEnv market entry
      synced snapshot restSides rest hMarket hStored hShares hClock hSync hRun hWrite hRest ih =>
      obtain ⟨hSnapshot, hStepInv, hStepValue, hStepBooks, hCash, _, _⟩ :=
        bad_debt_seize_after_accrual_reconciles (caches market) synced
          (books market) account entry snapshot (hBooks market) (hInv market)
          (hRates market) (hValue market) hShares hSync hRun
      have hBooks' := hBooks.update market (seizeCache synced snapshot)
        (Function.update (books market) account
          (match entry.side with
           | .Deposit => (0, (books market account).2)
           | .Borrow => ((books market account).1, 0))) hStepBooks
      have hInv' : ∀ m, PoolInv
          (Function.update caches market (seizeCache synced snapshot) m) := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa using hStepInv
        · simpa only [Function.update_of_ne hm] using hInv m
      have hValue' : ∀ m, ValueCeil
          (Function.update caches market (seizeCache synced snapshot) m) := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa using hStepValue
        · simpa only [Function.update_of_ne hm] using hValue m
      have hParams : synced.params = (caches market).params :=
        (global_sync_preserves_poolInv_and_params (caches market) synced
          (hInv market) (hRates market) hSync).2
      have hRates' : ∀ m,
          PoolAeneas.RatesProofs.ValidRateModel
            (Function.update caches market (seizeCache synced snapshot) m).params := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa [seizeCache, hParams] using hRates market
        · simpa only [Function.update_of_ne hm] using hRates m
      obtain ⟨hFinalBooks, hFinalInv, hFinalValue, hRestCash⟩ :=
        ih hBooks' hInv' hRates' hValue'
      refine ⟨hFinalBooks, hFinalInv, hFinalValue, ?_⟩
      intro m
      rw [hRestCash m]
      by_cases hm : m = market
      · subst m
        simpa using hCash
      · simp [Function.update_of_ne hm]

theorem StoredProductionPoolMarkets.after_seize_write {markets : Nat}
    (pool : Auth.ContractId) (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (cache' : market_cache.Cache)
    (snapshot : types.pool.MarketStateSnapshot) (env next : EnvState)
    (hStored : StoredProductionPoolMarkets pool keys env caches)
    (hKeys : Function.Injective (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hSnapshot : snapshot = snapOf cache')
    (hWrite : storageSetOn env pool productionPoolStateCodec (keys market)
      (rawStateOfSnapshot snapshot) = ok next) :
    StoredProductionPoolMarkets pool keys next
      (Function.update caches market cache') := by
  intro other
  by_cases hSame : other = market
  · subst other
    simpa only [Function.update_self, ← hSnapshot] using
      (readAt_after_set hWrite
        (productionPoolStateCodec_roundtrip (rawStateOfSnapshot snapshot)))
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey (keys market) := by
      intro hEq
      exact hSame (hKeys hEq)
    have hNeSlot : (⟨pool, .persistent,
          productionPoolStateCodec.encodeKey (keys other)⟩ :
          Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨pool, .persistent, productionPoolStateCodec.encodeKey (keys market)⟩ := by
      intro hEq
      exact hNeKey (congrArg Storage.Slot.key hEq)
    have hFrame := readAt_frame (storageSetOn_preserves_ctx hWrite)
      (storageSetOn_preserves_other_slots hWrite _ hNeSlot)
    simpa only [Function.update_of_ne hSame] using hFrame.trans (hStored other)

/-- After a successful sync, the raw state written by the extracted seizure
cache and its emitted snapshot agree, including the accrual timestamp. -/
theorem seize_commit_raw_eq_snapshot
    (synced : market_cache.Cache) (snapshot : types.pool.MarketStateSnapshot)
    (hCurrent : synced.last_timestamp = synced.current_timestamp)
    (hSnapshot : snapshot = snapOf (seizeCache synced snapshot)) :
    rawStateOfCache (seizeCache synced snapshot) =
      rawStateOfSnapshot snapshot := by
  have hSeizedCurrent : (seizeCache synced snapshot).last_timestamp =
      (seizeCache synced snapshot).current_timestamp := by
    simpa [seizeCache] using hCurrent
  rw [rawStateOfCache_eq_snapshot_of_current _ hSeizedCurrent, ← hSnapshot]

theorem net_settle_commit_raw_eq_snapshot
    (synced : market_cache.Cache) (snapshot : types.pool.MarketStateSnapshot)
    (hCurrent : synced.last_timestamp = synced.current_timestamp)
    (hSnapshot : snapshot = snapOf (netSettleCache synced snapshot)) :
    rawStateOfCache (netSettleCache synced snapshot) =
      rawStateOfSnapshot snapshot := by
  have hSettledCurrent : (netSettleCache synced snapshot).last_timestamp =
      (netSettleCache synced snapshot).current_timestamp := by
    simpa [netSettleCache] using hCurrent
  rw [rawStateOfCache_eq_snapshot_of_current _ hSettledCurrent, ← hSnapshot]

/-- A seizure write restores the raw cache-load relation for the selected
market; every other market retains its prior stored last-accrual timestamp. -/
theorem StoredProductionPoolCacheMarkets.after_seize_write {markets : Nat}
    (pool : Auth.ContractId) (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (cache' : market_cache.Cache)
    (snapshot : types.pool.MarketStateSnapshot) (env next : EnvState)
    (hStored : StoredProductionPoolCacheMarkets pool keys env caches)
    (hKeys : Function.Injective (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hSnapshot : snapshot = snapOf cache')
    (hCurrent : cache'.last_timestamp = cache'.current_timestamp)
    (hWrite : storageSetOn env pool productionPoolStateCodec (keys market)
      (rawStateOfSnapshot snapshot) = ok next) :
    StoredProductionPoolCacheMarkets pool keys next
      (Function.update caches market cache') := by
  intro other
  by_cases hSame : other = market
  · subst other
    simpa only [Function.update_self, ← hSnapshot,
      rawStateOfCache_eq_snapshot_of_current cache' hCurrent] using
      (readAt_after_set hWrite
        (productionPoolStateCodec_roundtrip (rawStateOfSnapshot snapshot)))
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey (keys market) := by
      intro hEq
      exact hSame (hKeys hEq)
    have hNeSlot : (⟨pool, .persistent,
          productionPoolStateCodec.encodeKey (keys other)⟩ :
          Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨pool, .persistent, productionPoolStateCodec.encodeKey (keys market)⟩ := by
      intro hEq
      exact hNeKey (congrArg Storage.Slot.key hEq)
    have hFrame := readAt_frame (storageSetOn_preserves_ctx hWrite)
      (storageSetOn_preserves_other_slots hWrite _ hNeSlot)
    simpa only [Function.update_of_ne hSame] using hFrame.trans (hStored other)

/-- Pool state write and controller map finalization preserve the cache-load
storage relation for every enumerated market. -/
theorem StoredProductionPoolCacheMarkets.after_production_commit {markets : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache) (market : Fin markets)
    (key : ProductionMarketKey) (c' : market_cache.Cache)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (hStored : StoredProductionPoolCacheMarkets scope.pool keys env caches)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hCurrent : c'.last_timestamp = c'.current_timestamp)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionSettlement scope key env supply debt
      (rawStateOfSnapshot (snapOf c')) = ok next) :
    StoredProductionPoolCacheMarkets scope.pool keys next
      (Function.update caches market c') := by
  unfold commitProductionSettlement at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hPoolStored : StoredProductionPoolCacheMarkets scope.pool keys afterPool
      (Function.update caches market c') := by
    apply StoredProductionPoolCacheMarkets.after_seize_write scope.pool keys caches
      market c' (snapOf c') env afterPool hStored hKeys rfl hCurrent
    simpa only [hKey] using hPool
  intro other
  have hPoolSupply := rawSupplyWrite_frame hSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := keys other)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolDebt := rawDebtWrite_frame hDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := keys other)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  exact hPoolDebt.trans (hPoolSupply.trans (hPoolStored other))

/-- Production-shaped same-market net settlement after an overdue market has
been loaded and synchronized. Controller positions and the pool's raw state
are both visible to the next call after finalization. -/
theorem production_net_settle_after_accrual_one_market {accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (book : AccountShareBook accounts)
    (account : Fin accounts) (c synced : market_cache.Cache)
    (entry : types.pool.PoolNetSettleEntry)
    (result : types.pool.PoolNetSettleResult)
    (snapshot : types.pool.MarketStateSnapshot)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hIds : Function.Injective ids) (hSelected : ids account = scope.account)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, rawStateOfCache c))
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hBook : SharesReconcile c book)
    (hInv : PoolInv c)
    (hRates : PoolAeneas.RatesProofs.ValidRateModel c.params)
    (hValue : ValueCeil c)
    (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hClock : c.last_timestamp.val ≤ c.current_timestamp.val)
    (hEntryMarket : entry.hub_asset = c.hub_asset)
    (hEntrySupply : entry.supply_position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawSupply oldSupply))
    (hEntryDebt : entry.debt_position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebt))
    (hSync : interest.global_sync () c = ok synced)
    (hSettle : netSettleWithLoad () entry (ok synced) = ok (result, snapshot))
    (hNewSupply : newSupply.scaledAmount = result.supply_position.scaled_amount)
    (hNewDebt : newDebt.scaledAmount = result.debt_position.scaled_amount)
    (hCommit : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot snapshot) = ok next) :
    let final := netSettleCache synced snapshot
    SharesReconcile final (Function.update book account (settlementShares result)) ∧
      PoolInv final ∧ ValueCeil final ∧
      StoredBookRaw scope.controller (productionPositionKey key) ids next
        (Function.update book account (settlementShares result)) ∧
      readProductionSettlement scope key next =
        ok (replaceRawSupply (productionPositionKey key) newSupply oldSupply,
          replaceRawDebt (productionPositionKey key) newDebt oldDebt,
          rawStateOfCache final) ∧
      loadCacheFromHost next scope.pool key final final.current_timestamp =
        ok (some final) ∧ final.cash = c.cash ∧
      snapshot.hub_asset = entry.hub_asset := by
  have hMatches := StoredBookRaw.selected_matches_production_read scope key ids
    env book account oldSupply oldDebt (rawStateOfCache c) hSelected hStored hRead
  have hSupply : entry.supply_position.scaled_amount.val = (book account).1 :=
    hEntrySupply.trans hMatches.1
  have hDebt : entry.debt_position.scaled_amount.val = (book account).2 :=
    hEntryDebt.trans hMatches.2
  obtain ⟨hSnapshot, hFinalInv, hFinalValue, hFinalBook, hCash, _, _⟩ :=
    net_settle_after_accrual_reconciles c synced book account entry result snapshot
      hBook hInv hRates hValue hDecimals hSupply hDebt hSync hSettle
  have hSyncedCurrent := global_sync_current_timestamp c synced
    (AccrualDomain.of_poolInv hInv hRates) hClock hSync
  have hSyncedKey := global_sync_preserves_hub_asset c synced
    (AccrualDomain.of_poolInv hInv hRates) hSync
  have hRawEq := net_settle_commit_raw_eq_snapshot synced snapshot
    hSyncedCurrent hSnapshot
  have hStoredNext := StoredBookRaw.after_production_position_replacement scope
    key ids book account oldSupply oldDebt newSupply newDebt hStored hIds
      hSelected hContracts hCommit
  have hNext := readProductionSettlement_after_commit scope key hContracts hCommit
  have hPoolRead := (readProductionSettlement_side_reads scope key next
    (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
    (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
    (rawStateOfSnapshot snapshot) hNext).2.2
  have hPoolReadFinal : readAt next scope.pool productionPoolStateCodec key =
      ok (some (rawStateOfCache (netSettleCache synced snapshot))) := by
    rw [hRawEq]
    exact hPoolRead
  have hSnapshotMarket : snapshot.hub_asset = synced.hub_asset := by
    rw [hSnapshot]
    rfl
  exact ⟨hFinalBook, hFinalInv, hFinalValue,
    by simpa [settlementShares, hNewSupply, hNewDebt] using hStoredNext,
    by simpa only [hRawEq] using hNext,
    loadCacheFromHost_of_stored_cache next scope.pool key
      (netSettleCache synced snapshot) hPoolReadFinal,
    hCash, hSnapshotMarket.trans (hSyncedKey.trans hEntryMarket.symm)⟩

/-- Accrual and net settlement update one market/account pair while every
other enumerated controller position and pool raw state remains reconciled. -/
theorem production_net_settle_after_accrual_all_markets
    {markets accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (synced : market_cache.Cache) (entry : types.pool.PoolNetSettleEntry)
    (result : types.pool.PoolNetSettleResult)
    (snapshot : types.pool.MarketStateSnapshot)
    (env next : EnvState) (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hSelected : ids account = scope.account)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, rawStateOfCache (caches market)))
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hStoredPool : StoredProductionPoolCacheMarkets scope.pool keys env caches)
    (hBooks : MarketsReconcile caches books)
    (hInv : PoolInv (caches market))
    (hRates : PoolAeneas.RatesProofs.ValidRateModel (caches market).params)
    (hValue : ValueCeil (caches market))
    (hDecimals : (caches market).params.asset_decimals.val ≤ 18)
    (hAllInv : ∀ m, PoolInv (caches m))
    (hAllRates : ∀ m,
      PoolAeneas.RatesProofs.ValidRateModel (caches m).params)
    (hAllValue : ∀ m, ValueCeil (caches m))
    (hAllDecimals : ∀ m, (caches m).params.asset_decimals.val ≤ 18)
    (tokenId : Auth.ContractId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hClock : (caches market).last_timestamp.val ≤
      (caches market).current_timestamp.val)
    (hEntryMarket : entry.hub_asset = (caches market).hub_asset)
    (hEntrySupply : entry.supply_position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawSupply oldSupply))
    (hEntryDebt : entry.debt_position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebt))
    (hSync : interest.global_sync () (caches market) = ok synced)
    (hSettle : netSettleWithLoad () entry (ok synced) = ok (result, snapshot))
    (hNewSupply : newSupply.scaledAmount = result.supply_position.scaled_amount)
    (hNewDebt : newDebt.scaledAmount = result.debt_position.scaled_amount)
    (hCommit : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot snapshot) = ok next) :
    let final := netSettleCache synced snapshot
    MarketsReconcile (Function.update caches market final)
      (Function.update books market
        (Function.update (books market) account (settlementShares result))) ∧
    StoredMarketsRaw scope.controller keys ids next
      (Function.update books market
        (Function.update (books market) account (settlementShares result))) ∧
    StoredProductionPoolCacheMarkets scope.pool keys next
      (Function.update caches market final) ∧
    readProductionSettlement scope key next =
      ok (replaceRawSupply (productionPositionKey key) newSupply oldSupply,
        replaceRawDebt (productionPositionKey key) newDebt oldDebt,
        rawStateOfCache final) ∧
    (∀ m, PoolInv ((Function.update caches market final) m)) ∧
    (∀ m, PoolAeneas.RatesProofs.ValidRateModel
      ((Function.update caches market final) m).params) ∧
    (∀ m, ValueCeil ((Function.update caches market final) m)) ∧
    (∀ m, ((Function.update caches market final) m).params.asset_decimals.val ≤ 18) ∧
    (∀ m, ((Function.update caches market final) m).cash = (caches m).cash) ∧
    (∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner) := by
  have hSelectedStored : StoredBookRaw scope.controller
      (productionPositionKey key) ids env (books market) := by
    simpa only [hKey] using hStored market
  obtain ⟨hLocal, hFinalInv, hFinalValue, _, hNext, _, hFinalCash, _⟩ :=
    production_net_settle_after_accrual_one_market scope key ids (books market)
      account (caches market) synced entry result snapshot env next
      oldSupply oldDebt newSupply newDebt hContracts hIds hSelected hRead
      hSelectedStored (hBooks market) hInv hRates hValue hDecimals hClock
      hEntryMarket hEntrySupply hEntryDebt hSync hSettle hNewSupply hNewDebt hCommit
  have hRawBooks := StoredMarketsRaw.after_production_replacement scope keys ids
    books market account key env next oldSupply oldDebt
    (rawStateOfCache (caches market)) (rawStateOfSnapshot snapshot)
    newSupply newDebt hContracts hKeys hIds hKey hSelected hStored hRead hCommit
  obtain ⟨hSnapshot, _, _, _, _, _, _⟩ :=
    net_settle_after_accrual_reconciles (caches market) synced
      (books market) account entry result snapshot (hBooks market)
      hInv hRates hValue hDecimals
      (hEntrySupply.trans
        (StoredBookRaw.selected_matches_production_read scope key ids env
          (books market) account oldSupply oldDebt
          (rawStateOfCache (caches market)) hSelected hSelectedStored hRead).1)
      (hEntryDebt.trans
        (StoredBookRaw.selected_matches_production_read scope key ids env
          (books market) account oldSupply oldDebt
          (rawStateOfCache (caches market)) hSelected hSelectedStored hRead).2)
      hSync hSettle
  have hSyncedCurrent := global_sync_current_timestamp (caches market) synced
    (AccrualDomain.of_poolInv hInv hRates) hClock hSync
  have hFinalCurrent : (netSettleCache synced snapshot).last_timestamp =
      (netSettleCache synced snapshot).current_timestamp := by
    simpa [netSettleCache] using hSyncedCurrent
  have hCommit' : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      (rawStateOfSnapshot (snapOf (netSettleCache synced snapshot))) =
        ok next := by simpa only [← hSnapshot] using hCommit
  have hKeysEncoded : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)) := by
    intro a b h
    exact hKeys (productionPoolStateKey_injective h)
  have hRawPool := StoredProductionPoolCacheMarkets.after_production_commit
    scope keys caches market key (netSettleCache synced snapshot)
    env next _ _ hStoredPool hKeysEncoded hKey hFinalCurrent hContracts hCommit'
  have hParams : synced.params = (caches market).params :=
    (global_sync_preserves_poolInv_and_params (caches market) synced
      hInv hRates hSync).2
  refine ⟨hBooks.update market (netSettleCache synced snapshot) _ hLocal,
    by simpa [settlementShares, hNewSupply, hNewDebt] using hRawBooks,
    hRawPool, hNext, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · intro m
    by_cases hm : m = market
    · subst m
      simpa using hFinalInv
    · simpa only [Function.update_of_ne hm] using hAllInv m
  · intro m
    by_cases hm : m = market
    · subst m
      simpa [netSettleCache, hParams] using hAllRates market
    · simpa only [Function.update_of_ne hm] using hAllRates m
  · intro m
    by_cases hm : m = market
    · subst m
      simpa using hFinalValue
    · simpa only [Function.update_of_ne hm] using hAllValue m
  · intro m
    by_cases hm : m = market
    · subst m
      simpa [netSettleCache, hParams] using hAllDecimals market
    · simpa only [Function.update_of_ne hm] using hAllDecimals m
  · intro m
    by_cases hm : m = market
    · subst m
      simpa using hFinalCash
    · simp [Function.update_of_ne hm]
  · exact commitProductionSettlement_preserves_sacBal scope key env next
      _ _ _ tokenId hTokenPool hTokenController hCommit

/-- Financial state tracked between production-shaped net settlements. -/
structure ProductionNetSettlementState (markets accounts : Nat) where
  caches : Fin markets → market_cache.Cache
  books : Fin markets → AccountShareBook accounts
  env : EnvState

structure ProductionNetSettlementInvariant {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (state : ProductionNetSettlementState markets accounts) : Prop where
  reconcile : MarketsReconcile state.caches state.books
  controller : StoredMarketsRaw scope.controller keys ids state.env state.books
  pool : StoredProductionPoolCacheMarkets scope.pool keys state.env state.caches
  inv : ∀ market, PoolInv (state.caches market)
  rates : ∀ market,
    PoolAeneas.RatesProofs.ValidRateModel (state.caches market).params
  ceil : ∀ market, ValueCeil (state.caches market)
  decimals : ∀ market, (state.caches market).params.asset_decimals.val ≤ 18

def cacheAtTime (cache : market_cache.Cache) (now : Std.U64) :
    market_cache.Cache :=
  { cache with current_timestamp := now }

theorem rawStateOfCache_atTime (cache : market_cache.Cache) (now : Std.U64) :
    rawStateOfCache (cacheAtTime cache now) = rawStateOfCache cache := by
  rfl

def ProductionNetSettlementState.withTime {markets accounts : Nat}
    (state : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (now : Std.U64) :
    ProductionNetSettlementState markets accounts :=
  { caches := Function.update state.caches market
      (cacheAtTime (state.caches market) now),
    books := state.books, env := state.env }

theorem ProductionNetSettlementInvariant.withTime {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (state : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (now : Std.U64)
    (hInv : ProductionNetSettlementInvariant scope keys ids state) :
    ProductionNetSettlementInvariant scope keys ids
      (state.withTime market now) := by
  constructor
  · intro other
    by_cases hSame : other = market
    · subst other
      simp only [ProductionNetSettlementState.withTime, Function.update_self]
      exact ⟨(hInv.reconcile market).supply,
        (hInv.reconcile market).debt,
        (hInv.reconcile market).nonnegative⟩
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.reconcile other
  · simpa [ProductionNetSettlementState.withTime] using hInv.controller
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa [ProductionNetSettlementState.withTime,
        rawStateOfCache_atTime] using hInv.pool market
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.pool other
  · intro other
    by_cases hSame : other = market
    · subst other
      simp only [ProductionNetSettlementState.withTime, Function.update_self]
      exact ⟨(hInv.inv market).shares, (hInv.inv market).cash,
        (hInv.inv market).si_lo, (hInv.inv market).si_hi,
        (hInv.inv market).bi_lo, (hInv.inv market).bi_hi⟩
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.inv other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa [ProductionNetSettlementState.withTime, cacheAtTime] using hInv.rates market
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.rates other
  · intro other
    by_cases hSame : other = market
    · subst other
      simp only [ProductionNetSettlementState.withTime, Function.update_self]
      exact hInv.ceil market
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.ceil other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa [ProductionNetSettlementState.withTime, cacheAtTime] using hInv.decimals market
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.decimals other

/-- Refreshing a market's ledger time is exactly the cache reconstructed by a
host read of its unchanged stored raw state. -/
theorem ProductionNetSettlementInvariant.withTime_load {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (state : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (now : Std.U64)
    (hInv : ProductionNetSettlementInvariant scope keys ids state) :
    loadCacheFromHost state.env scope.pool (keys market)
      (state.caches market) now =
        ok (some ((state.withTime market now).caches market)) := by
  rw [loadCacheFromHost_of_read state.env scope.pool (keys market)
    (state.caches market) now (rawStateOfCache (state.caches market))
    (hInv.pool market)]
  simp only [cacheFromStoredRaw_atTime,
    ProductionNetSettlementState.withTime, Function.update_self, cacheAtTime]

/-- The successful extracted sync and post-load settlement body, followed by
the production-shaped pool/controller commit for one chosen market/account. -/
structure ProductionNetSettlementWitness {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (state : ProductionNetSettlementState markets accounts) where
  market : Fin markets
  account : Fin accounts
  key : ProductionMarketKey
  synced : market_cache.Cache
  entry : types.pool.PoolNetSettleEntry
  result : types.pool.PoolNetSettleResult
  snapshot : types.pool.MarketStateSnapshot
  nextEnv : EnvState
  oldSupply : RawSupplyMap
  oldDebt : RawDebtMap
  newSupply : RawSupplyPosition
  newDebt : RawDebtPosition
  key_eq : key = keys market
  account_eq : ids account = scope.account
  read : readProductionSettlement scope key state.env =
    ok (oldSupply, oldDebt, rawStateOfCache (state.caches market))
  clock : (state.caches market).last_timestamp.val ≤
    (state.caches market).current_timestamp.val
  entry_market : entry.hub_asset = (state.caches market).hub_asset
  entry_supply : entry.supply_position.scaled_amount.val =
    projectedShare (productionPositionKey key) (projectRawSupply oldSupply)
  entry_debt : entry.debt_position.scaled_amount.val =
    projectedShare (productionPositionKey key) (projectRawDebt oldDebt)
  sync : interest.global_sync () (state.caches market) = ok synced
  settle : netSettleWithLoad () entry (ok synced) = ok (result, snapshot)
  new_supply : newSupply.scaledAmount = result.supply_position.scaled_amount
  new_debt : newDebt.scaledAmount = result.debt_position.scaled_amount
  commit : commitProductionSettlement scope key state.env
    (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
    (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
    (rawStateOfSnapshot snapshot) = ok nextEnv

def ProductionNetSettlementWitness.nextState {markets accounts : Nat}
    {scope : SettlementScope} {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {state : ProductionNetSettlementState markets accounts}
    (w : ProductionNetSettlementWitness scope keys ids state) :
    ProductionNetSettlementState markets accounts :=
  { caches := Function.update state.caches w.market
      (netSettleCache w.synced w.snapshot),
    books := Function.update state.books w.market
      (Function.update (state.books w.market) w.account
        (settlementShares w.result)),
    env := w.nextEnv }

def ProductionNetSettlementStep {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) :
    ProductionNetSettlementState markets accounts →
      ProductionNetSettlementState markets accounts → Prop :=
  fun before after => ∃ w : ProductionNetSettlementWitness scope keys ids before,
    after = w.nextState

inductive ProductionNetSettlementChain {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) :
    ProductionNetSettlementState markets accounts →
      ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionNetSettlementChain scope keys ids state state
  | cons {before middle after}
      (step : ProductionNetSettlementStep scope keys ids before middle)
      (tail : ProductionNetSettlementChain scope keys ids middle after) :
      ProductionNetSettlementChain scope keys ids before after
  | refresh {before after} (market : Fin markets) (now : Std.U64)
      (hAdvance : (before.caches market).current_timestamp.val ≤ now.val)
      (tail : ProductionNetSettlementChain scope keys ids
        (before.withTime market now) after) :
      ProductionNetSettlementChain scope keys ids before after

theorem ProductionNetSettlementStep.preserves {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementInvariant scope keys ids before)
    (hStep : ProductionNetSettlementStep scope keys ids before after) :
    ProductionNetSettlementInvariant scope keys ids after ∧
      (∀ market, (after.caches market).cash = (before.caches market).cash) ∧
      (∀ owner, sacBalOf tokenId after.env.state.store owner =
        sacBalOf tokenId before.env.state.store owner) := by
  obtain ⟨w, rfl⟩ := hStep
  obtain ⟨hRecon, hController, hPool, _, hInv, hRates, hValue,
      hDecimals, hCash, hBal⟩ :=
    production_net_settle_after_accrual_all_markets scope w.key keys ids
      before.caches before.books w.market w.account w.synced w.entry
      w.result w.snapshot before.env w.nextEnv w.oldSupply w.oldDebt
      w.newSupply w.newDebt hContracts hKeys hIds w.key_eq w.account_eq
      w.read hBefore.controller hBefore.pool hBefore.reconcile
      (hBefore.inv w.market) (hBefore.rates w.market)
      (hBefore.ceil w.market) (hBefore.decimals w.market)
      hBefore.inv hBefore.rates hBefore.ceil hBefore.decimals
      tokenId hTokenPool hTokenController w.clock w.entry_market
      w.entry_supply w.entry_debt
      w.sync w.settle w.new_supply w.new_debt w.commit
  exact ⟨⟨hRecon, hController, hPool, hInv, hRates, hValue, hDecimals⟩,
    hCash, hBal⟩

/-- Every finite chain of successful production-shaped same-market net
settlements preserves exact books, host storage, pool bounds, rates, cash, and
SAC balances. The market index may repeat arbitrarily. -/
theorem ProductionNetSettlementChain.preserves {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementInvariant scope keys ids before)
    (hChain : ProductionNetSettlementChain scope keys ids before after) :
    ProductionNetSettlementInvariant scope keys ids after ∧
      (∀ market, (after.caches market).cash = (before.caches market).cash) ∧
      (∀ owner, sacBalOf tokenId after.env.state.store owner =
        sacBalOf tokenId before.env.state.store owner) := by
  induction hChain with
  | nil => exact ⟨hBefore, fun _ => rfl, fun _ => rfl⟩
  | cons step tail ih =>
      obtain ⟨hMiddle, hCashStep, hBalStep⟩ :=
        ProductionNetSettlementStep.preserves scope keys ids tokenId _ _
          hContracts hKeys hIds hTokenPool hTokenController hBefore step
      obtain ⟨hFinal, hCashTail, hBalTail⟩ := ih hMiddle
      exact ⟨hFinal,
        fun market => (hCashTail market).trans (hCashStep market),
        fun owner => (hBalTail owner).trans (hBalStep owner)⟩
  | refresh market now hAdvance tail ih =>
      have hRefreshed := ProductionNetSettlementInvariant.withTime
        scope keys ids _ market now hBefore
      obtain ⟨hFinal, hCashTail, hBalTail⟩ := ih hRefreshed
      exact ⟨hFinal,
        fun m => (hCashTail m).trans (by
          by_cases hm : m = market
          · subst m
            simp [ProductionNetSettlementState.withTime, cacheAtTime]
          · simp [ProductionNetSettlementState.withTime,
              Function.update_of_ne hm]),
        fun owner => hBalTail owner⟩

/-- After any finite settlement chain, the next call reloads the committed
pool fields and every enumerated controller position for every market. -/
theorem ProductionNetSettlementChain.next_call_reads {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementInvariant scope keys ids before)
    (hChain : ProductionNetSettlementChain scope keys ids before after) :
    (∀ market, loadCacheFromHost after.env scope.pool (keys market)
      (after.caches market) (after.caches market).current_timestamp =
        ok (some (after.caches market))) ∧
    (∀ market account,
      readAccountSharesRaw scope.controller (productionPositionKey (keys market))
        (ids account) after.env = ok (after.books market account)) := by
  obtain ⟨hFinal, _, _⟩ := ProductionNetSettlementChain.preserves
    scope keys ids tokenId before after hContracts hKeys hIds
      hTokenPool hTokenController hBefore hChain
  exact ⟨fun market => loadCacheFromHost_of_stored_cache after.env scope.pool
    (keys market) (after.caches market) (hFinal.pool market),
    fun market account => (hFinal.controller market) account⟩

/-- The final next-call read of every market is the cache obtained by applying
all extracted seizure steps in batch order. -/
theorem ProductionBadDebtTrace.preserves_stored_pool_markets
    {markets accounts : Nat}
    {pool : Auth.ContractId} {keys : Fin markets → ProductionMarketKey}
    {account : Fin accounts}
    {steps : List (Fin markets × types.shared.AccountPositionType)}
    {writes : List (ProductionMarketKey × types.pool.PoolStateRaw)}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {books finalBooks : Fin markets → AccountShareBook accounts}
    {env finalEnv : EnvState}
    (trace : ProductionBadDebtTrace pool keys account steps writes
      caches books env finalCaches finalBooks finalEnv)
    (hKeys : Function.Injective (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hStored : StoredProductionPoolCacheMarkets pool keys env caches)
    (hBooks : MarketsReconcile caches books)
    (hInv : ∀ market, PoolInv (caches market))
    (hRates : ∀ market,
      PoolAeneas.RatesProofs.ValidRateModel (caches market).params)
    (hValue : ∀ market, ValueCeil (caches market)) :
    StoredProductionPoolCacheMarkets pool keys finalEnv finalCaches := by
  induction trace with
  | nil => exact hStored
  | cons caches books before afterWrite finalCaches finalBooks finalEnv market entry
      synced snapshot restSides rest hMarket hRead hShares hClock hSync hRun hWrite hRest ih =>
      obtain ⟨hSnapshot, hStepInv, hStepValue, hStepBooks, _, _, _⟩ :=
        bad_debt_seize_after_accrual_reconciles (caches market) synced
          (books market) account entry snapshot (hBooks market) (hInv market)
          (hRates market) (hValue market) hShares hSync hRun
      have hSyncedCurrent : synced.last_timestamp = synced.current_timestamp :=
        global_sync_current_timestamp (caches market) synced
          (AccrualDomain.of_poolInv (hInv market) (hRates market)) hClock hSync
      have hStored' := StoredProductionPoolCacheMarkets.after_seize_write pool keys caches
        market (seizeCache synced snapshot) snapshot before afterWrite
        hStored hKeys hSnapshot (by simpa [seizeCache] using hSyncedCurrent) hWrite
      have hBooks' := hBooks.update market (seizeCache synced snapshot)
        (Function.update (books market) account
          (match entry.side with
           | .Deposit => (0, (books market account).2)
           | .Borrow => ((books market account).1, 0))) hStepBooks
      have hInv' : ∀ m, PoolInv
          (Function.update caches market (seizeCache synced snapshot) m) := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa using hStepInv
        · simpa only [Function.update_of_ne hm] using hInv m
      have hValue' : ∀ m, ValueCeil
          (Function.update caches market (seizeCache synced snapshot) m) := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa using hStepValue
        · simpa only [Function.update_of_ne hm] using hValue m
      have hParams : synced.params = (caches market).params :=
        (global_sync_preserves_poolInv_and_params (caches market) synced
          (hInv market) (hRates market) hSync).2
      have hRates' : ∀ m,
          PoolAeneas.RatesProofs.ValidRateModel
            (Function.update caches market (seizeCache synced snapshot) m).params := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa [seizeCache, hParams] using hRates market
        · simpa only [Function.update_of_ne hm] using hRates m
      exact ih hStored' hBooks' hInv' hRates' hValue'

/-- Production cleanup removes both raw position-map slots after the ordered
pool seizure batch. Account metadata, delegates, spoke usage, and NFT burn are
separate effects of the controller cleanup path. -/
def commitProductionBadDebtCleanup (scope : SettlementScope)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env : EnvState) : Result EnvState := do
  let afterPool ← commitProductionBadDebtPoolBatch scope.pool writes env
  let afterSupply ← writeRawSupply afterPool scope.controller scope.account []
  writeRawDebt afterSupply scope.controller scope.account []

/-- Pool seizure and removal of the selected account's two map slots leave
both raw position maps of every other account untouched. -/
theorem readRawMaps_after_bad_debt_cleanup_other
    (scope : SettlementScope)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState) (other : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hOther : scope.account ≠ other)
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next) :
    readRawSupply next scope.controller other =
      readRawSupply env scope.controller other ∧
    readRawDebt next scope.controller other =
      readRawDebt env scope.controller other := by
  unfold commitProductionBadDebtCleanup at hCommit
  obtain ⟨afterPool, hBatch, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  constructor
  · unfold readRawSupply
    rw [rawDebtWrite_frame hDebt
      (contract := scope.controller) (otherCodec := rawSupplyCodec) (key := other)
      (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey.1),
      rawSupplyWrite_frame hSupply
        (contract := scope.controller) (otherCodec := rawSupplyCodec) (key := other)
        (by
          intro h
          exact hOther (rawSupplyCodec_key_injective
            (congrArg Storage.Slot.key h)).symm),
      readAt_after_bad_debt_pool_batch_other_contract scope.pool scope.controller
        rawSupplyCodec other writes env afterPool hContracts hBatch]
  · unfold readRawDebt
    rw [rawDebtWrite_frame hDebt
      (contract := scope.controller) (otherCodec := rawDebtCodec) (key := other)
      (by
        intro h
        exact hOther (rawDebtCodec_key_injective
          (congrArg Storage.Slot.key h)).symm),
      rawSupplyWrite_frame hSupply
        (contract := scope.controller) (otherCodec := rawDebtCodec) (key := other)
        (by
          intro h
          have hKey := congrArg Storage.Slot.key h
          simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
          exact (by decide : "BorrowPositions".toByteArray ≠
            "SupplyPositions".toByteArray) hKey.1),
      readAt_after_bad_debt_pool_batch_other_contract scope.pool scope.controller
        rawDebtCodec other writes env afterPool hContracts hBatch]

theorem StoredMarketsRaw.after_bad_debt_cleanup
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (account : Fin accounts)
    (steps : List (Fin markets × types.shared.AccountPositionType))
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (caches finalCaches : Fin markets → market_cache.Cache)
    (books finalBooks : Fin markets → AccountShareBook accounts)
    (env afterPool next : EnvState)
    (trace : ProductionBadDebtTrace scope.pool keys account steps writes
      caches books env finalCaches finalBooks afterPool)
    (hStored : StoredMarketsRaw scope.controller keys ids env books)
    (hIds : Function.Injective ids) (hSelected : ids account = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hComplete : ∀ market, finalBooks market account = (0, 0))
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next) :
    StoredMarketsRaw scope.controller keys ids next finalBooks := by
  intro market other
  by_cases hSame : other = account
  · subst other
    have hSupply : readRawSupply next scope.controller scope.account = ok [] := by
      unfold commitProductionBadDebtCleanup at hCommit
      obtain ⟨afterPool', hBatch, hCommit⟩ := result_bind_ok hCommit
      obtain ⟨afterSupply, hWriteSupply, hWriteDebt⟩ := result_bind_ok hCommit
      have hFrame := rawDebtWrite_frame hWriteDebt
        (contract := scope.controller) (otherCodec := rawSupplyCodec)
        (key := scope.account) (by
          intro h
          have hKey := congrArg Storage.Slot.key h
          simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
          exact (by decide : "SupplyPositions".toByteArray ≠
            "BorrowPositions".toByteArray) hKey)
      unfold readRawSupply
      rw [hFrame]
      exact readRawSupply_after_write hWriteSupply
    have hDebt : readRawDebt next scope.controller scope.account = ok [] := by
      unfold commitProductionBadDebtCleanup at hCommit
      obtain ⟨afterPool', hBatch, hCommit⟩ := result_bind_ok hCommit
      obtain ⟨afterSupply, hWriteSupply, hWriteDebt⟩ := result_bind_ok hCommit
      exact readRawDebt_after_write hWriteDebt
    rw [hSelected]
    unfold readAccountSharesRaw
    rw [hSupply, bind_ok, hDebt, bind_ok]
    rw [hComplete market]
    simp [projectedShare, lookup, projectRawSupply, projectRawDebt]
  · have hOther : scope.account ≠ ids other := by
      intro hEq
      exact hSame (hIds (hSelected.trans hEq)).symm
    obtain ⟨hSupply, hDebt⟩ := readRawMaps_after_bad_debt_cleanup_other
      scope writes env next (ids other) hContracts hOther hCommit
    have hFrame : readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) (ids other) next =
        readAccountSharesRaw scope.controller
          (productionPositionKey (keys market)) (ids other) env := by
      unfold readAccountSharesRaw
      rw [hSupply, hDebt]
    rw [hFrame, hStored market other,
      trace.other_account_unchanged market other hSame]

/-- All market totals and both removed position maps are visible to the next
call after a successful extracted seizure trace and controller finalization. -/
theorem production_bad_debt_cleanup_batch_accounted
    {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (account : Fin accounts)
    (steps : List (Fin markets × types.shared.AccountPositionType))
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (caches finalCaches : Fin markets → market_cache.Cache)
    (books finalBooks : Fin markets → AccountShareBook accounts)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (env afterPool next : EnvState) (tokenId : Auth.ContractId)
    (trace : ProductionBadDebtTrace scope.pool keys account steps writes
      caches books env finalCaches finalBooks afterPool)
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hSelected : ids account = scope.account)
    (hStoredController : StoredMarketsRaw scope.controller keys ids env books)
    (hSupplyRead : readRawSupply env scope.controller scope.account = ok supply)
    (hDebtRead : readRawDebt env scope.controller scope.account = ok debt)
    (hTraceOrder : badDebtTraceRawSides keys steps = badDebtRawSides supply debt)
    (hStored : StoredProductionPoolCacheMarkets scope.pool keys env caches)
    (hBooks : MarketsReconcile caches books)
    (hInv : ∀ market, PoolInv (caches market))
    (hRates : ∀ market,
      PoolAeneas.RatesProofs.ValidRateModel (caches market).params)
    (hValue : ∀ market, ValueCeil (caches market)) :
    MarketsReconcile finalCaches finalBooks ∧
      StoredMarketsRaw scope.controller keys ids next finalBooks ∧
      StoredProductionPoolCacheMarkets scope.pool keys next finalCaches ∧
      readRawSupply next scope.controller scope.account = ok [] ∧
      readRawDebt next scope.controller scope.account = ok [] ∧
      (∀ market, finalBooks market account = (0, 0)) ∧
      (∀ market, (finalCaches market).cash = (caches market).cash) ∧
      (∀ owner, sacBalOf tokenId next.state.store owner =
        sacBalOf tokenId env.state.store owner) := by
  have hPositionKeys : Function.Injective
      (fun m => productionPositionKey (keys m)) := by
    intro a b h
    apply hKeys
    change StorageCodecs.taggedKey "State" [productionPositionKey (keys a)] =
      StorageCodecs.taggedKey "State" [productionPositionKey (keys b)]
    exact congrArg (fun value => StorageCodecs.taggedKey "State" [value]) h
  have hCoverage := bad_debt_coverage_from_raw_maps scope keys ids account env books
    supply debt steps hSelected hStoredController hSupplyRead hDebtRead
    hTraceOrder hPositionKeys
  have hComplete : ∀ market, finalBooks market account = (0, 0) := by
    intro market
    have hSupply : (finalBooks market account).1 = 0 := by
      rcases hCoverage market .Deposit with hZero | hCovered
      · exact trace.preserves_zero_side market .Deposit hZero
      · exact trace.covered_side_zero market .Deposit hCovered
    have hDebt : (finalBooks market account).2 = 0 := by
      rcases hCoverage market .Borrow with hZero | hCovered
      · exact trace.preserves_zero_side market .Borrow hZero
      · exact trace.covered_side_zero market .Borrow hCovered
    exact Prod.ext hSupply hDebt
  have hControllerStored := StoredMarketsRaw.after_bad_debt_cleanup
    scope keys ids account steps writes caches finalCaches books finalBooks
    env afterPool next trace hStoredController hIds hSelected hContracts
    hComplete hCommit
  have hBatch := trace.commits_batch
  have hAccounted := trace.preserves_accounting hBooks hInv hRates hValue
  have hPoolStored := trace.preserves_stored_pool_markets hKeys hStored
    hBooks hInv hRates hValue
  unfold commitProductionBadDebtCleanup at hCommit
  rw [hBatch, bind_ok] at hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hSupplyRead := readRawSupply_after_write hSupply
  have hDebtRead := readRawDebt_after_write hDebt
  have hSupplyDebt := rawDebtWrite_frame hDebt
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey)
  have hSupplyNext : readRawSupply next scope.controller scope.account = ok [] := by
    unfold readRawSupply at hSupplyRead ⊢
    rw [hSupplyDebt, hSupplyRead]
  refine ⟨hAccounted.1, hControllerStored, ?_, hSupplyNext, hDebtRead, hComplete,
    hAccounted.2.2.2, ?_⟩
  · intro market
    have hPoolSupply := rawSupplyWrite_frame hSupply
      (contract := scope.pool) (otherCodec := productionPoolStateCodec)
      (key := keys market)
      (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
    have hPoolDebt := rawDebtWrite_frame hDebt
      (contract := scope.pool) (otherCodec := productionPoolStateCodec)
      (key := keys market)
      (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
    exact hPoolDebt.trans (hPoolSupply.trans (hPoolStored market))
  · intro owner
    rw [storageRemoveOn_preserves_sacBal hTokenController hDebt owner,
      storageRemoveOn_preserves_sacBal hTokenController hSupply owner]
    exact bad_debt_pool_batch_preserves_sac_balances scope.pool tokenId writes
      env afterPool hTokenPool hBatch owner

/-- Financial-slot projection of same-market bad-debt cleanup: deposit then
debt pool writes, followed by removal of both controller position maps. -/
def commitProductionBadDebtSameMarket (scope : SettlementScope)
    (key : ProductionMarketKey) (env : EnvState)
    (depositState debtState : types.pool.PoolStateRaw) : Result EnvState :=
  commitProductionTransferLiquidationSameMarket scope key env
    depositState debtState [] []

/-- Pool seizure and controller-map deletion touch only their own contracts'
financial slots. Every SAC token balance is unchanged by the modeled cleanup. -/
theorem commitProductionBadDebtSameMarket_preserves_sac_balances
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next : EnvState) (depositState debtState : types.pool.PoolStateRaw)
    (tokenId : Auth.ContractId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenCtrl : scope.controller ≠ tokenId)
    (hCommit : commitProductionBadDebtSameMarket scope key env
      depositState debtState = ok next) :
    ∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  unfold commitProductionBadDebtSameMarket
    commitProductionTransferLiquidationSameMarket
    commitProductionSettlement at hCommit
  obtain ⟨afterDeposit, hDeposit, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebt, hDebt, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hRemoveDebt⟩ := result_bind_ok hCommit
  intro owner
  change storageRemoveOn afterDebt scope.controller rawSupplyCodec scope.account =
    ok afterSupply at hSupply
  change storageRemoveOn afterSupply scope.controller rawDebtCodec scope.account =
    ok next at hRemoveDebt
  rw [storageRemoveOn_preserves_sacBal hTokenCtrl hRemoveDebt owner,
    storageRemoveOn_preserves_sacBal hTokenCtrl hSupply owner,
    storageSetOn_preserves_sacBal hTokenPool hDebt owner,
    storageSetOn_preserves_sacBal hTokenPool hDeposit owner]

/-- Pool seizure of both sides and removal of the raw account maps reconcile
against the next call's final pool state. There is no token cash movement. -/
theorem production_bad_debt_same_market_accounted
    {accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (book : AccountShareBook accounts)
    (account : Fin accounts) (cache : market_cache.Cache)
    (deposit debt : types.pool.PoolSeizeEntry)
    (first second : types.pool.MarketStateSnapshot)
    (env next : EnvState)
    (tokenId : Auth.ContractId)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenCtrl : scope.controller ≠ tokenId)
    (hSelected : ids account = scope.account)
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hBook : SharesReconcile cache book)
    (hInv : PoolInv cache) (hValue : ValueCeil cache)
    (hDepositSide : deposit.side = .Deposit)
    (hDebtSide : debt.side = .Borrow)
    (hDepositShares : deposit.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawSupply oldSupply))
    (hDebtShares : debt.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebt))
    (hFirst : seizeWithLoad () deposit (ok cache) = ok first)
    (hSecond : seizeWithLoad () debt
      (ok (seizeCache cache first)) = ok second)
    (hCommit : commitProductionBadDebtSameMarket scope key env
      (rawStateOfSnapshot first) (rawStateOfSnapshot second) = ok next) :
    ∃ afterDeposit,
      readProductionSettlement scope key afterDeposit =
        ok (oldSupply, oldDebt, rawStateOfSnapshot first) ∧
      readProductionSettlement scope key next =
        ok ([], [], rawStateOfSnapshot second) ∧
      PoolInv (seizeCache (seizeCache cache first) second) ∧
      SharesReconcile (seizeCache (seizeCache cache first) second)
        (Function.update book account (0, 0)) ∧
      (seizeCache (seizeCache cache first) second).cash = cache.cash ∧
      (seizeCache (seizeCache cache first) second).revenue.val =
        cache.revenue.val + (book account).1 ∧
      (seizeCache (seizeCache cache first) second).borrowed.val =
        cache.borrowed.val - (book account).2 ∧
      (∀ owner, sacBalOf tokenId next.state.store owner =
        sacBalOf tokenId env.state.store owner) := by
  have hPositions := StoredBookRaw.selected_matches_production_read
    scope key ids env book account oldSupply oldDebt oldState
    hSelected hStored hRead
  have hDepositBook : deposit.position.scaled_amount.val = (book account).1 :=
    hDepositShares.trans hPositions.1
  have hDebtBook : debt.position.scaled_amount.val = (book account).2 :=
    hDebtShares.trans hPositions.2
  obtain ⟨_, _, hFinalInv, _, hFinalBook, hCash, hRevenue, hBorrowed, _⟩ :=
    bad_debt_seize_both_sides_same_market_reconciles cache book account
      deposit debt first second hBook hInv hValue hDepositSide hDebtSide
      hDepositBook hDebtBook hFirst hSecond
  have hCommit' : commitProductionTransferLiquidationSameMarket scope key env
      (rawStateOfSnapshot first) (rawStateOfSnapshot second) [] [] = ok next :=
    hCommit
  obtain ⟨afterDeposit, _, hMidRead, hFinalRead⟩ :=
    readProductionTransferLiquidation_same_market_after_commit scope key
      hContracts (readProductionSettlement_side_reads scope key env
        oldSupply oldDebt oldState hRead).1
      (readProductionSettlement_side_reads scope key env
        oldSupply oldDebt oldState hRead).2.1 hCommit'
  exact ⟨afterDeposit, hMidRead, hFinalRead, hFinalInv, hFinalBook,
    hCash, hRevenue, hBorrowed,
    commitProductionBadDebtSameMarket_preserves_sac_balances scope key
      env next (rawStateOfSnapshot first) (rawStateOfSnapshot second)
      tokenId hTokenPool hTokenCtrl hCommit⟩

/-- The zero-fee credit path has no collateral pool call. Its final read still
returns the repaid pool state and both debtor maps plus the receiver map, and
the complete share transfer reconciles without minting protocol revenue. -/
theorem production_credit_liquidation_same_market_no_fee_accounted
    {accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (book : AccountShareBook accounts)
    (debtor receiver : Fin accounts) (receiverId : Std.U64)
    (cache : market_cache.Cache) (repayAction : types.pool.PoolAction)
    (repay : ops.repay.RepayOutcome) (seized credited : Int)
    (env next : EnvState)
    (oldDebtorSupply oldReceiverSupply : RawSupplyMap)
    (oldDebtorDebt : RawDebtMap) (oldState : types.pool.PoolStateRaw)
    (newDebtorSupply newReceiverSupply : RawSupplyPosition)
    (newDebtorDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : debtor ≠ receiver) (hScopeAccounts : scope.account ≠ receiverId)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiver = receiverId)
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hRead : readProductionSettlement scope key env =
      ok (oldDebtorSupply, oldDebtorDebt, oldState))
    (hReceiverRead : readRawSupply env scope.controller receiverId =
      ok oldReceiverSupply)
    (hBook : SharesReconcile cache book) (hInv : PoolInv cache)
    (hDecimals : cache.params.asset_decimals.val ≤ 18)
    (hRepaySync : ops.synced_market () repayAction.hub_asset = ok cache)
    (hDebtPosition : repayAction.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebtorDebt))
    (hRepay : ops.repay.accounting () repayAction = ok repay)
    (hSplit : seized = credited) (hCredited : 0 ≤ credited)
    (hHeld : seized ≤ (book debtor).1)
    (hNewDebtorSupply : newDebtorSupply.scaledAmount.val =
      projectedShare (productionPositionKey key)
        (projectRawSupply oldDebtorSupply) - seized)
    (hNewReceiverSupply : newReceiverSupply.scaledAmount.val =
      projectedShare (productionPositionKey key)
        (projectRawSupply oldReceiverSupply) + credited)
    (hNewDebt : newDebtorDebt.scaledAmount = repay.mutation.position.scaled_amount)
    (hCommit : commitProductionCreditLiquidationNoFee scope receiverId key env
      (rawStateOfSnapshot repay.snapshot)
      (replaceRawSupply (productionPositionKey key) newDebtorSupply oldDebtorSupply)
      (replaceRawDebt (productionPositionKey key) newDebtorDebt oldDebtorDebt)
      (replaceRawSupply (productionPositionKey key) newReceiverSupply oldReceiverSupply) = ok next) :
    readProductionSettlement scope key next =
      ok (replaceRawSupply (productionPositionKey key) newDebtorSupply oldDebtorSupply,
          replaceRawDebt (productionPositionKey key) newDebtorDebt oldDebtorDebt,
          rawStateOfSnapshot repay.snapshot) ∧
    readRawSupply next scope.controller receiverId =
      ok (replaceRawSupply (productionPositionKey key) newReceiverSupply oldReceiverSupply) ∧
    PoolInv repay.cache ∧
    SharesReconcile repay.cache
      (Function.update
        (Function.update book debtor
          ((book debtor).1 - seized,
            repay.mutation.position.scaled_amount.val))
        receiver ((book receiver).1 + credited, (book receiver).2)) ∧
    projectedShare (productionPositionKey key)
      (projectRawSupply (replaceRawSupply (productionPositionKey key)
        newDebtorSupply oldDebtorSupply)) = (book debtor).1 - seized ∧
    projectedShare (productionPositionKey key)
      (projectRawSupply (replaceRawSupply (productionPositionKey key)
        newReceiverSupply oldReceiverSupply)) = (book receiver).1 + credited ∧
    projectedShare (productionPositionKey key)
      (projectRawDebt (replaceRawDebt (productionPositionKey key)
        newDebtorDebt oldDebtorDebt)) = repay.mutation.position.scaled_amount.val ∧
    repay.cache.cash.val = cache.cash.val + repay.mutation.actual_amount.val := by
  have hPositions := StoredBookRaw.selected_matches_production_read
    scope key ids env book debtor oldDebtorSupply oldDebtorDebt oldState
    hDebtorId hStored hRead
  have hReceiverBook : projectedShare (productionPositionKey key)
      (projectRawSupply oldReceiverSupply) = (book receiver).1 :=
    StoredBookRaw.supply_matches_raw_read scope.controller
      (productionPositionKey key) ids env book receiver oldReceiverSupply
      hStored (by simpa only [hReceiverId] using hReceiverRead)
  have hDebtBook : repayAction.position.scaled_amount.val = (book debtor).2 :=
    hDebtPosition.trans hPositions.2
  obtain ⟨_, hRepayInv, hRecon, hCash⟩ :=
    credit_liquidation_same_market_no_fee_reconciles cache book
      debtor receiver hAccounts () repayAction repay seized credited
      hBook hRepaySync hInv hDecimals hDebtBook hRepay
      hSplit hCredited hHeld
  have hReads := readProductionCreditLiquidationNoFee_after_commit
    scope receiverId key hContracts hScopeAccounts hCommit
  exact ⟨hReads.1, hReads.2, hRepayInv, hRecon,
    by rw [projectedShare_rawSupply_replaced, hNewDebtorSupply, hPositions.1],
    by rw [projectedShare_rawSupply_replaced, hNewReceiverSupply, hReceiverBook],
    by rw [projectedShare_rawDebt_replaced, hNewDebt], hCash⟩

/-- Same-market credit liquidation joined across extracted pool accounting
and production-shaped storage. The repayment snapshot is visible to the
fee-seizure call; final reads expose both debtor maps and the receiver map. -/
theorem production_credit_liquidation_same_market_accounted
    {accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (book : AccountShareBook accounts)
    (debtor receiver : Fin accounts) (receiverId : Std.U64)
    (cache : market_cache.Cache) (repayAction : types.pool.PoolAction)
    (repay : ops.repay.RepayOutcome)
    (collateralKey : types.pool.HubAssetKey)
    (fee : Std.I128) (seized credited : Int)
    (snapshot : types.pool.MarketStateSnapshot)
    (env next : EnvState)
    (oldDebtorSupply oldReceiverSupply : RawSupplyMap)
    (oldDebtorDebt : RawDebtMap) (oldState : types.pool.PoolStateRaw)
    (newDebtorSupply newReceiverSupply : RawSupplyPosition)
    (newDebtorDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : debtor ≠ receiver) (hScopeAccounts : scope.account ≠ receiverId)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiver = receiverId)
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hRead : readProductionSettlement scope key env =
      ok (oldDebtorSupply, oldDebtorDebt, oldState))
    (hReceiverRead : readRawSupply env scope.controller receiverId =
      ok oldReceiverSupply)
    (hBook : SharesReconcile cache book) (hInv : PoolInv cache)
    (hValue : ValueCeil cache)
    (hDecimals : cache.params.asset_decimals.val ≤ 18)
    (hRepaySync : ops.synced_market () repayAction.hub_asset = ok cache)
    (hDebtPosition : repayAction.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebtorDebt))
    (hRepay : ops.repay.accounting () repayAction = ok repay)
    (hSplit : seized = credited + fee.val)
    (hCredited : 0 ≤ credited) (hHeld : seized ≤ (book debtor).1)
    (hSeize : seizeWithLoad () ⟨collateralKey, .Deposit, ⟨fee⟩⟩
      (ok repay.cache) = ok snapshot)
    (hNewDebtorSupply : newDebtorSupply.scaledAmount.val =
      projectedShare (productionPositionKey key)
        (projectRawSupply oldDebtorSupply) - seized)
    (hNewReceiverSupply : newReceiverSupply.scaledAmount.val =
      projectedShare (productionPositionKey key)
        (projectRawSupply oldReceiverSupply) + credited)
    (hNewDebt : newDebtorDebt.scaledAmount = repay.mutation.position.scaled_amount)
    (hCommit : commitProductionCreditLiquidation scope receiverId key key env
      (rawStateOfSnapshot repay.snapshot) (rawStateOfSnapshot snapshot)
      (replaceRawSupply (productionPositionKey key) newDebtorSupply oldDebtorSupply)
      (replaceRawDebt (productionPositionKey key) newDebtorDebt oldDebtorDebt)
      (replaceRawSupply (productionPositionKey key) newReceiverSupply oldReceiverSupply) = ok next) :
    ∃ finalCache afterRepay,
      snapshot = snapOf finalCache ∧ PoolInv finalCache ∧
      readProductionSettlement scope key afterRepay =
        ok (oldDebtorSupply, oldDebtorDebt, rawStateOfSnapshot repay.snapshot) ∧
      readProductionCreditCollateral scope receiverId key next =
        ok (replaceRawSupply (productionPositionKey key) newDebtorSupply oldDebtorSupply,
            replaceRawSupply (productionPositionKey key) newReceiverSupply oldReceiverSupply,
            rawStateOfSnapshot snapshot) ∧
      readRawDebt next scope.controller scope.account =
        ok (replaceRawDebt (productionPositionKey key) newDebtorDebt oldDebtorDebt) ∧
      SharesReconcile finalCache
        (Function.update
          (Function.update book debtor
            ((book debtor).1 - seized,
              repay.mutation.position.scaled_amount.val))
          receiver
            ((book receiver).1 + credited, (book receiver).2)) ∧
      projectedShare (productionPositionKey key)
        (projectRawSupply (replaceRawSupply (productionPositionKey key)
          newDebtorSupply oldDebtorSupply)) = (book debtor).1 - seized ∧
      projectedShare (productionPositionKey key)
        (projectRawSupply (replaceRawSupply (productionPositionKey key)
          newReceiverSupply oldReceiverSupply)) = (book receiver).1 + credited ∧
      projectedShare (productionPositionKey key)
        (projectRawDebt (replaceRawDebt (productionPositionKey key)
          newDebtorDebt oldDebtorDebt)) = repay.mutation.position.scaled_amount.val ∧
      finalCache.cash.val = cache.cash.val + repay.mutation.actual_amount.val := by
  have hPositions := StoredBookRaw.selected_matches_production_read
    scope key ids env book debtor oldDebtorSupply oldDebtorDebt oldState
    hDebtorId hStored hRead
  have hDebtBook : repayAction.position.scaled_amount.val = (book debtor).2 :=
    hDebtPosition.trans hPositions.2
  have hReceiverBook : projectedShare (productionPositionKey key)
      (projectRawSupply oldReceiverSupply) = (book receiver).1 :=
    StoredBookRaw.supply_matches_raw_read scope.controller
      (productionPositionKey key) ids env book receiver oldReceiverSupply
      hStored (by simpa only [hReceiverId] using hReceiverRead)
  obtain ⟨finalCache, hSnapshot, hFinalInv, hRecon, hCash⟩ :=
    credit_liquidation_same_market_reconciles cache book debtor receiver
      hAccounts () repayAction repay collateralKey fee seized credited snapshot
      hBook hRepaySync hInv hValue hDecimals hDebtBook hRepay
      hSplit hCredited hHeld hSeize
  obtain ⟨afterRepay, _, hMidRead⟩ :=
    readProductionCreditLiquidation_after_repay scope receiverId key
      hContracts (readProductionSettlement_side_reads scope key env
        oldDebtorSupply oldDebtorDebt oldState hRead).1
      (readProductionSettlement_side_reads scope key env
        oldDebtorSupply oldDebtorDebt oldState hRead).2.1 hCommit
  have hFinalRead := readProductionCreditLiquidation_after_commit scope
    receiverId key key hContracts hScopeAccounts hCommit
  refine ⟨finalCache, afterRepay, hSnapshot, hFinalInv, hMidRead,
    hFinalRead.1, hFinalRead.2, ?_, ?_, ?_, ?_, hCash⟩
  · simpa [Function.update] using hRecon
  · rw [projectedShare_rawSupply_replaced, hNewDebtorSupply, hPositions.1]
  · rw [projectedShare_rawSupply_replaced, hNewReceiverSupply, hReceiverBook]
  · rw [projectedShare_rawDebt_replaced, hNewDebt]

/-- Same-market transfer liquidation joined across extracted pool accounting
and production-shaped storage. The repayment snapshot is visible to the
seizure call, and the next controller call reads both returned positions and
the seizure snapshot. -/
theorem production_transfer_liquidation_same_market_accounted
    {accounts : Nat}
    (scope : SettlementScope) (key : ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (book : AccountShareBook accounts)
    (account : Fin accounts) (cache : market_cache.Cache)
    (repayAction : types.pool.PoolAction)
    (withdrawEntry : types.pool.PoolWithdrawEntry)
    (repay : ops.repay.RepayOutcome) (withdraw : ops.withdraw.WithdrawOutcome)
    (env next : EnvState)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (oldState : types.pool.PoolStateRaw)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (hContracts : scope.controller ≠ scope.pool)
    (hSelected : ids account = scope.account)
    (hStored : StoredBookRaw scope.controller (productionPositionKey key) ids env book)
    (hRead : readProductionSettlement scope key env =
      ok (oldSupply, oldDebt, oldState))
    (hBook : SharesReconcile cache book) (hInv : PoolInv cache)
    (hDecimals : cache.params.asset_decimals.val ≤ 18)
    (hRepaySync : ops.synced_market () repayAction.hub_asset = ok cache)
    (hWithdrawSync : ops.synced_market () withdrawEntry.action.hub_asset =
      ok repay.cache)
    (hDebtPosition : repayAction.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawDebt oldDebt))
    (hSupplyPosition : withdrawEntry.action.position.scaled_amount.val =
      projectedShare (productionPositionKey key) (projectRawSupply oldSupply))
    (hRepay : ops.repay.accounting () repayAction = ok repay)
    (hWithdraw : ops.withdraw.accounting () true withdrawEntry = ok withdraw)
    (hNewSupply : newSupply.scaledAmount = withdraw.mutation.position.scaled_amount)
    (hNewDebt : newDebt.scaledAmount = repay.mutation.position.scaled_amount)
    (hCommit : commitProductionTransferLiquidationSameMarket scope key env
      (rawStateOfSnapshot repay.snapshot) (rawStateOfSnapshot withdraw.snapshot)
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt) = ok next) :
    ∃ afterRepay,
      readProductionSettlement scope key afterRepay =
        ok (oldSupply, oldDebt, rawStateOfSnapshot repay.snapshot) ∧
      readProductionSettlement scope key next =
        ok (replaceRawSupply (productionPositionKey key) newSupply oldSupply,
            replaceRawDebt (productionPositionKey key) newDebt oldDebt,
            rawStateOfSnapshot withdraw.snapshot) ∧
      SharesReconcile withdraw.cache
        (Function.update book account
          (withdraw.mutation.position.scaled_amount.val,
            repay.mutation.position.scaled_amount.val)) ∧
      projectedShare (productionPositionKey key)
        (projectRawSupply (replaceRawSupply (productionPositionKey key)
          newSupply oldSupply)) = withdraw.mutation.position.scaled_amount.val ∧
      projectedShare (productionPositionKey key)
        (projectRawDebt (replaceRawDebt (productionPositionKey key)
          newDebt oldDebt)) = repay.mutation.position.scaled_amount.val ∧
      withdraw.cache.cash.val = cache.cash.val +
        repay.mutation.actual_amount.val - withdraw.net_transfer.val := by
  have hPositions := StoredBookRaw.selected_matches_production_read
    scope key ids env book account oldSupply oldDebt oldState
    hSelected hStored hRead
  have hDebtBook : repayAction.position.scaled_amount.val = (book account).2 :=
    hDebtPosition.trans hPositions.2
  have hSupplyBook : withdrawEntry.action.position.scaled_amount.val =
      (book account).1 := hSupplyPosition.trans hPositions.1
  obtain ⟨hSnapshot, _, hReconcile, _, hCash, _⟩ :=
    transfer_liquidation_same_market_reconciles cache book account
      () () repayAction withdrawEntry repay withdraw hBook hRepaySync
      hWithdrawSync hInv hDecimals hDebtBook hSupplyBook hRepay hWithdraw
  obtain ⟨afterRepay, _, hMidRead, hFinalRead⟩ :=
    readProductionTransferLiquidation_same_market_after_commit scope key
      hContracts (readProductionSettlement_side_reads scope key env
        oldSupply oldDebt oldState hRead).1
      (readProductionSettlement_side_reads scope key env
        oldSupply oldDebt oldState hRead).2.1 hCommit
  exact ⟨afterRepay, hMidRead, hFinalRead, hReconcile,
    by rw [projectedShare_rawSupply_replaced, hNewSupply],
    by rw [projectedShare_rawDebt_replaced, hNewDebt], hCash⟩

/-- A production pool-state write leaves all raw controller position maps
unchanged when the controller and pool have distinct contract IDs. -/
theorem StoredMarketsRaw.after_pool_state_write {markets accounts : Nat}
    (controller pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (key : ProductionMarketKey) (raw : types.pool.PoolStateRaw)
    {env next : EnvState}
    (hStored : StoredMarketsRaw controller keys ids env books)
    (hDistinct : controller ≠ pool)
    (hWrite : storageSetOn env pool productionPoolStateCodec key raw = ok next) :
    StoredMarketsRaw controller keys ids next books := by
  intro market account
  have hSupply : readRawSupply next controller (ids account) =
      readRawSupply env controller (ids account) := by
    unfold readRawSupply
    rw [readAt_frame (storageSetOn_preserves_ctx hWrite)
      (storageSetOn_preserves_other_slots hWrite _ (by
        intro h
        exact hDistinct (congrArg Storage.Slot.contract h)))]
  have hDebt : readRawDebt next controller (ids account) =
      readRawDebt env controller (ids account) := by
    unfold readRawDebt
    rw [readAt_frame (storageSetOn_preserves_ctx hWrite)
      (storageSetOn_preserves_other_slots hWrite _ (by
        intro h
        exact hDistinct (congrArg Storage.Slot.contract h)))]
  simpa only [readAccountSharesRaw, hSupply, hDebt] using hStored market account

/-- Stateful production raw-slot execution of an index update batch. A repeated
key reads the cache and host state resulting from its previous occurrence. -/
inductive ProductionIndexBatchTrace {markets : Nat} (pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey) :
    EnvState → (Fin markets → market_cache.Cache) → List (Fin markets) →
    EnvState → (Fin markets → market_cache.Cache) → Prop where
  | nil (env : EnvState) (caches : Fin markets → market_cache.Cache) :
      ProductionIndexBatchTrace pool keys env caches [] env caches
  | cons {env next final : EnvState}
      {caches finalCaches : Fin markets → market_cache.Cache}
      {market : Fin markets} {rest : List (Fin markets)} {synced : market_cache.Cache}
      (hClock : (caches market).last_timestamp.val ≤
        (caches market).current_timestamp.val)
      (hSync : interest.global_sync () (caches market) = ok synced)
      (hWrite : storageSetOn env pool productionPoolStateCodec (keys market)
        (rawStateOfSnapshot (snapOf synced)) = ok next)
      (tail : ProductionIndexBatchTrace pool keys next
        (Function.update caches market synced) rest final finalCaches) :
      ProductionIndexBatchTrace pool keys env caches (market :: rest) final finalCaches

/-- Every committed production index batch preserves exact shares, raw pool
and controller storage, pool bounds, and token balances. -/
theorem ProductionIndexBatchTrace.preserves {markets accounts : Nat}
    (controller pool tokenId : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (hContracts : controller ≠ pool) (hPoolToken : pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    {env final : EnvState} {caches finalCaches : Fin markets → market_cache.Cache}
    {batch : List (Fin markets)}
    (trace : ProductionIndexBatchTrace pool keys env caches batch final finalCaches)
    (hBooks : MarketsReconcile caches books)
    (hController : StoredMarketsRaw controller keys ids env books)
    (hPool : StoredProductionPoolCacheMarkets pool keys env caches)
    (hInv : ∀ m, PoolInv (caches m))
    (hRates : ∀ m, PoolAeneas.RatesProofs.ValidRateModel (caches m).params)
    (hValue : ∀ m, ValueCeil (caches m)) :
    MarketsReconcile finalCaches books ∧
    StoredMarketsRaw controller keys ids final books ∧
    StoredProductionPoolCacheMarkets pool keys final finalCaches ∧
    (∀ m, PoolInv (finalCaches m)) ∧
    (∀ m, PoolAeneas.RatesProofs.ValidRateModel (finalCaches m).params) ∧
    (∀ m, ValueCeil (finalCaches m)) ∧
    (∀ m, (finalCaches m).cash = (caches m).cash) ∧
    (∀ owner, sacBalOf tokenId final.state.store owner =
      sacBalOf tokenId env.state.store owner) := by
  induction trace with
  | nil => exact ⟨hBooks, hController, hPool, hInv, hRates,
      hValue, fun _ => rfl, fun _ => rfl⟩
  | @cons before next final caches finalCaches market rest synced
      hClock hSync hWrite tail ih =>
    have hDomain := AccrualDomain.of_poolInv (hInv market) (hRates market)
    have hBook' : SharesReconcile synced (books market) := by
      have h := global_sync_reconciles () (caches market) (books market)
        (hBooks market) hDomain
      rw [hSync] at h
      simpa using h
    have hBooks' : MarketsReconcile
        (Function.update caches market synced) books := by
      simpa only [Function.update_eq_self] using
        hBooks.update market synced (books market) hBook'
    have hController' := StoredMarketsRaw.after_pool_state_write
      controller pool keys ids books (keys market)
      (rawStateOfSnapshot (snapOf synced)) hController hContracts hWrite
    have hCurrent := global_sync_current_timestamp (caches market) synced
      hDomain hClock hSync
    have hPool' := StoredProductionPoolCacheMarkets.after_seize_write
      pool keys caches market synced (snapOf synced) before next
      hPool hKeys rfl hCurrent hWrite
    obtain ⟨hInvSync, hParams⟩ :=
      global_sync_preserves_poolInv_and_params (caches market) synced
        (hInv market) (hRates market) hSync
    have hValueSync : ValueCeil synced := by
      have h := global_sync_keeps_ceiling () (caches market) hDomain (hValue market)
      rw [hSync] at h
      simpa using h
    have hInv' : ∀ m, PoolInv ((Function.update caches market synced) m) := by
      intro m
      by_cases hm : m = market
      · subst m; simpa using hInvSync
      · simpa only [Function.update_of_ne hm] using hInv m
    have hRates' : ∀ m, PoolAeneas.RatesProofs.ValidRateModel
        ((Function.update caches market synced) m).params := by
      intro m
      by_cases hm : m = market
      · subst m; simpa [hParams] using hRates market
      · simpa only [Function.update_of_ne hm] using hRates m
    have hValue' : ∀ m, ValueCeil ((Function.update caches market synced) m) := by
      intro m
      by_cases hm : m = market
      · subst m; simpa using hValueSync
      · simpa only [Function.update_of_ne hm] using hValue m
    obtain ⟨hBooksF, hControllerF, hPoolF, hInvF, hRatesF, hValueF,
      hCashF, hBalanceF⟩ := ih hBooks' hController' hPool' hInv' hRates' hValue'
    refine ⟨hBooksF, hControllerF, hPoolF, hInvF, hRatesF, hValueF, ?_, ?_⟩
    · intro m
      by_cases hm : m = market
      · subst m
        exact (hCashF market).trans (by
          simpa only [Function.update_self] using
            (global_sync_accounting_delta (caches market) synced hDomain hSync).2.2)
      · simpa only [Function.update_of_ne hm] using hCashF m
    · intro owner
      exact (hBalanceF owner).trans
        (storageSetOn_preserves_sacBal hPoolToken hWrite owner)

/-- Construct a production raw-slot batch from the extracted sync result and
the Soroban host write witness. The per-market clock condition is retained
through repetitions because a completed sync stores the current timestamp. -/
theorem ProductionIndexBatchTrace.exists_of_poolInv {markets : Nat}
    (pool : Auth.ContractId) (keys : Fin markets → ProductionMarketKey)
    (batch : List (Fin markets)) :
    ∀ (env : EnvState) (caches : Fin markets → market_cache.Cache),
      (∀ m, PoolInv (caches m)) →
      (∀ m, PoolAeneas.RatesProofs.ValidRateModel (caches m).params) →
      (∀ m, (caches m).last_timestamp.val ≤ (caches m).current_timestamp.val) →
      (∀ slot, env.ctx.storage.footprint slot = some .readWrite) →
      ∃ final finalCaches,
        ProductionIndexBatchTrace pool keys env caches batch final finalCaches := by
  induction batch with
  | nil =>
      intro env caches _ _ _ _
      exact ⟨env, caches, .nil env caches⟩
  | cons market rest ih =>
      intro env caches hInv hRates hClock hRW
      have hDomain := AccrualDomain.of_poolInv (hInv market) (hRates market)
      obtain ⟨synced, hSync, _⟩ :=
        PoolAeneas.Proofs.spec_imp_eq_ok
          (global_sync_spec () (caches market) hDomain)
      obtain ⟨hInvSync, hParams⟩ :=
        global_sync_preserves_poolInv_and_params (caches market) synced
          (hInv market) (hRates market) hSync
      have hCurrent := global_sync_current_timestamp (caches market) synced
        hDomain (hClock market) hSync
      obtain ⟨next, hWrite, hCtx, _, _, _, _⟩ :=
        ConcreteWitness.storageSetOn_ok env pool productionPoolStateCodec
          (keys market) (rawStateOfSnapshot (snapOf synced)) hRW
      have hRWNext : ∀ slot, next.ctx.storage.footprint slot = some .readWrite := by
        intro slot; rw [hCtx]; exact hRW slot
      have hInvNext : ∀ m, PoolInv ((Function.update caches market synced) m) := by
        intro m
        by_cases hm : m = market
        · subst m; simpa using hInvSync
        · simpa only [Function.update_of_ne hm] using hInv m
      have hRatesNext : ∀ m, PoolAeneas.RatesProofs.ValidRateModel
          ((Function.update caches market synced) m).params := by
        intro m
        by_cases hm : m = market
        · subst m; simpa [hParams] using hRates market
        · simpa only [Function.update_of_ne hm] using hRates m
      have hClockNext : ∀ m,
          ((Function.update caches market synced) m).last_timestamp.val ≤
            ((Function.update caches market synced) m).current_timestamp.val := by
        intro m
        by_cases hm : m = market
        · subst m; simp [hCurrent]
        · simpa only [Function.update_of_ne hm] using hClock m
      obtain ⟨final, finalCaches, hTail⟩ := ih next
        (Function.update caches market synced) hInvNext hRatesNext
          hClockNext hRWNext
      exact ⟨final, finalCaches, .cons (hClock market) hSync hWrite hTail⟩

/-- The next production pool load reads every final cache from the committed
raw state after an arbitrary finite index batch. -/
theorem ProductionIndexBatchTrace.next_call_reads {markets accounts : Nat}
    (controller pool tokenId : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (hContracts : controller ≠ pool) (hPoolToken : pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    {env final : EnvState} {caches finalCaches : Fin markets → market_cache.Cache}
    {batch : List (Fin markets)}
    (trace : ProductionIndexBatchTrace pool keys env caches batch final finalCaches)
    (hBooks : MarketsReconcile caches books)
    (hController : StoredMarketsRaw controller keys ids env books)
    (hPool : StoredProductionPoolCacheMarkets pool keys env caches)
    (hInv : ∀ m, PoolInv (caches m))
    (hRates : ∀ m, PoolAeneas.RatesProofs.ValidRateModel (caches m).params)
    (hValue : ∀ m, ValueCeil (caches m)) :
    (∀ m, loadCacheFromHost final pool (keys m) (finalCaches m)
      (finalCaches m).current_timestamp = ok (some (finalCaches m))) ∧
    (∀ m account, readAccountSharesRaw controller
      (productionPositionKey (keys m)) (ids account) final = ok (books m account)) := by
  obtain ⟨_, hControllerF, hPoolF, _, _, _, _, _⟩ :=
    trace.preserves controller pool tokenId keys ids books hContracts
      hPoolToken hKeys hBooks hController hPool hInv hRates hValue
  exact ⟨fun m => loadCacheFromHost_of_stored_cache final pool
    (keys m) (finalCaches m) (hPoolF m),
    fun m account => hControllerF m account⟩

/-- The two Aeneas extractions assign separate Lean names to the same Rust
`PoolStateRaw` layout. This is the field-preserving translation. -/
def entrypointPoolStateToPoolState
    (raw : entrypoints_aeneas.common.types.pool.PoolStateRaw) :
    types.pool.PoolStateRaw :=
  { supplied := raw.supplied, borrowed := raw.borrowed,
    revenue := raw.revenue, borrow_index := raw.borrow_index,
    supply_index := raw.supply_index, last_timestamp := raw.last_timestamp,
    cash := raw.cash }

/-- The extracted entrypoint cache and extracted pool cache agree on every
stored financial field. Market identity and parameters are checked separately. -/
def EntrypointPoolCacheMatches
    (source : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache)
    (target : market_cache.Cache) : Prop :=
  source.supplied = target.supplied ∧
  source.borrowed = target.borrowed ∧
  source.revenue = target.revenue ∧
  source.borrow_index = target.borrow_index ∧
  source.supply_index = target.supply_index ∧
  source.last_timestamp = target.last_timestamp ∧
  source.cash = target.cash

/-- The raw payload assembled by the extracted production `Cache.commit`
is exactly the state used by the production Soroban codec, provided the two
extracted caches describe the same market state. -/
theorem entrypoint_commit_payload_matches_raw_slot
    (source : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache)
    (target : market_cache.Cache)
    (hMatch : EntrypointPoolCacheMatches source target) :
    entrypointPoolStateToPoolState
      (EntrypointsAeneas.Proofs.MarketAccrue.commitRaw source) =
        rawStateOfCache target := by
  rcases hMatch with ⟨hSupply, hDebt, hRevenue, hBorrowIndex,
    hSupplyIndex, hTime, hCash⟩
  simp [entrypointPoolStateToPoolState,
    EntrypointsAeneas.Proofs.MarketAccrue.commitRaw,
    rawStateOfCache, hSupply, hDebt, hRevenue, hBorrowIndex,
    hSupplyIndex, hTime, hCash]

/-- If the host executes the extracted commit payload as a production raw
slot write, the following load obtains precisely that committed pool cache.
The host-write premise is the outstanding source-to-host effect bridge. -/
theorem next_load_after_entrypoint_commit_payload
    (source : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache)
    (target : market_cache.Cache) (env next : EnvState)
    (pool : Auth.ContractId) (key : ProductionMarketKey)
    (hMatch : EntrypointPoolCacheMatches source target)
    (hWrite : storageSetOn env pool productionPoolStateCodec key
      (entrypointPoolStateToPoolState
        (EntrypointsAeneas.Proofs.MarketAccrue.commitRaw source)) = ok next) :
    loadCacheFromHost next pool key target target.current_timestamp =
      ok (some target) := by
  rw [entrypoint_commit_payload_matches_raw_slot source target hMatch] at hWrite
  exact loadCacheFromHost_of_stored_cache next pool key target
    (readAt_after_set hWrite
      (productionPoolStateCodec_roundtrip (rawStateOfCache target)))

/-- A write needs permission for its own persistent slot. Other storage
footprint entries may be read-only or absent. -/
private theorem sourceCommitSet_ok_of_slot_writable
    (env : EnvState) (pool : Auth.ContractId) (key : ProductionMarketKey)
    (raw : types.pool.PoolStateRaw)
    (hRW : env.ctx.storage.footprint
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ =
        some .readWrite) :
    ∃ next, storageSetOn env pool productionPoolStateCodec key raw = ok next := by
  let scopedEnv := withContractEnv env pool
  let slot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩
  have hEnf : Storage.enforce scopedEnv.ctx.storage slot .readWrite = .ok () := by
    simp [Storage.enforce, Storage.Access.permits, scopedEnv,
      withContractEnv, withContractCtx, slot, hRW]
  let liveUntil := match env.state.store slot with
    | some previous => previous.liveUntilLedger
    | none => scopedEnv.ctx.storage.ttlForNewEntry .persistent
  let store' := Storage.updateSlot env.state.store slot
    (some ⟨productionPoolStateCodec.encodeValue raw, liveUntil⟩)
  have hPut : Storage.putContractData scopedEnv.ctx.storage env.state.store
      .persistent (productionPoolStateCodec.encodeKey key)
      (productionPoolStateCodec.encodeValue raw) = .ok store' := by
    unfold Storage.putContractData
    simp only [show scopedEnv.ctx.storage.slot .persistent
      (productionPoolStateCodec.encodeKey key) = slot from rfl, hEnf,
      Bind.bind, Except.bind, Pure.pure, Except.pure]
    dsimp only [store', liveUntil]
    cases env.state.store slot <;> rfl
  refine ⟨{ env with state := { env.state with store := store' } }, ?_⟩
  unfold storageSetOn
  have hBase : HostBridge.storageSet scopedEnv .persistent
      productionPoolStateCodec key raw =
        ok { scopedEnv with state := { scopedEnv.state with store := store' } } := by
    have hPutScoped : Storage.putContractData scopedEnv.ctx.storage
        scopedEnv.state.store .persistent (productionPoolStateCodec.encodeKey key)
        (productionPoolStateCodec.encodeValue raw) = .ok store' := by
      simpa [scopedEnv, withContractEnv] using hPut
    simp only [HostBridge.storageSet, HostBridge.liftStorageError,
      HostBridge.liftHost, Storage.set, Except.map, Except.mapError]
    rw [hPutScoped]
  rw [hBase]
  simp only [bind_ok]
  rfl

/-- A writable Soroban host context constructs the storage effect for the
exact raw payload assembled by the extracted production commit. The resulting
next host call reads every committed financial field. The interpretation of
the extracted SDK `Persistent.set` as this host write remains a separate
source-to-host correspondence obligation. -/
theorem next_load_after_entrypoint_commit_payload_of_writable
    (source : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache)
    (target : market_cache.Cache) (env : EnvState)
    (pool : Auth.ContractId) (key : ProductionMarketKey)
    (hMatch : EntrypointPoolCacheMatches source target)
    (hRW : env.ctx.storage.footprint
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ =
        some .readWrite) :
    ∃ next,
      storageSetOn env pool productionPoolStateCodec key
        (entrypointPoolStateToPoolState
          (EntrypointsAeneas.Proofs.MarketAccrue.commitRaw source)) = ok next ∧
      loadCacheFromHost next pool key target target.current_timestamp =
        ok (some target) := by
  obtain ⟨next, hWrite⟩ :=
    sourceCommitSet_ok_of_slot_writable env pool key
      (entrypointPoolStateToPoolState
        (EntrypointsAeneas.Proofs.MarketAccrue.commitRaw source)) hRW
  exact ⟨next, hWrite,
    next_load_after_entrypoint_commit_payload source target env next pool key
      hMatch hWrite⟩

/-- Two source-derived commit payloads for one market can be executed in order
by the stateful host writer. The intervening load sees the first payload and
the final load sees the second, even when the two caches differ. This is a
host interpretation of the generated writes, not a proof that the extracted
stateless SDK `Persistent.set` performs these effects. -/
theorem two_entrypoint_commit_payloads_same_market_read_last
    (source₁ source₂ : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache)
    (target₁ target₂ : market_cache.Cache) (env : EnvState)
    (pool : Auth.ContractId) (key : ProductionMarketKey)
    (hMatch₁ : EntrypointPoolCacheMatches source₁ target₁)
    (hMatch₂ : EntrypointPoolCacheMatches source₂ target₂)
    (hRW : env.ctx.storage.footprint
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ =
        some .readWrite) :
    ∃ middle final,
      storageSetOn env pool productionPoolStateCodec key
        (entrypointPoolStateToPoolState
          (EntrypointsAeneas.Proofs.MarketAccrue.commitRaw source₁)) =
        ok middle ∧
      loadCacheFromHost middle pool key target₁ target₁.current_timestamp =
        ok (some target₁) ∧
      storageSetOn middle pool productionPoolStateCodec key
        (entrypointPoolStateToPoolState
          (EntrypointsAeneas.Proofs.MarketAccrue.commitRaw source₂)) =
        ok final ∧
      loadCacheFromHost final pool key target₂ target₂.current_timestamp =
        ok (some target₂) := by
  obtain ⟨middle, hFirstWrite, hFirstRead⟩ :=
    next_load_after_entrypoint_commit_payload_of_writable
      source₁ target₁ env pool key hMatch₁ hRW
  have hSecondRW : middle.ctx.storage.footprint
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ =
        some .readWrite := by
    rw [storageSetOn_preserves_ctx hFirstWrite]
    exact hRW
  obtain ⟨final, hSecondWrite, hSecondRead⟩ :=
    next_load_after_entrypoint_commit_payload_of_writable
      source₂ target₂ middle pool key hMatch₂ hSecondRW
  exact ⟨middle, final, hFirstWrite, hFirstRead,
    hSecondWrite, hSecondRead⟩

/-- Given externally interpreted params, raw state, and ledger time, the
generated production `Cache.load` returns a cache matching the pool-model
financial state. This isolates the remaining external-read interpretation. -/
theorem entrypoint_load_matches_host_cache
    (sourceEnv : entrypoints_aeneas.aeneas_entrypoints_shim.Env)
    (sourceKey : entrypoints_aeneas.common.types.pool.HubAssetKey)
    (rawParams : entrypoints_aeneas.common.types.pool.MarketParamsRaw)
    (rawState : entrypoints_aeneas.common.types.pool.PoolStateRaw)
    (params : entrypoints_aeneas.common.types.pool.MarketParams)
    (target : market_cache.Cache)
    (hParamsRead : pool_ops_aeneas.storage.read_params
      sourceEnv sourceKey = ok rawParams)
    (hPersistentGet : hostPersistentGet
      entrypoints_aeneas.common.types.pool.PoolStateRaw
      (entrypoints_aeneas.common.types.pool.PoolKey.State sourceKey) =
        ok (some rawState))
    (hParamsDecode :
      entrypoints_aeneas.common.types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from
        rawParams = ok params)
    (hNow : pool_ops_aeneas.time.now_ms sourceEnv =
      ok target.current_timestamp)
    (hRaw : entrypointPoolStateToPoolState rawState = rawStateOfCache target) :
    ∃ source : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache,
      entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache.load
        sourceEnv sourceKey = ok source ∧
      EntrypointPoolCacheMatches source target ∧
      source.current_timestamp = target.current_timestamp := by
  let source : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache :=
    { env := sourceEnv, hub_asset := sourceKey, params := params,
      last_timestamp := rawState.last_timestamp,
      current_timestamp := target.current_timestamp,
      supplied := rawState.supplied, borrowed := rawState.borrowed,
      revenue := rawState.revenue, borrow_index := rawState.borrow_index,
      supply_index := rawState.supply_index, cash := rawState.cash }
  have hLoad : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache.load
      sourceEnv sourceKey = ok source := by
    simpa [source, EntrypointsAeneas.Proofs.MarketAccrue.decodedPoolState] using
      (EntrypointsAeneas.Proofs.MarketAccrue.load_eq_of_external_reads
        sourceEnv sourceKey rawParams rawState params
        (EntrypointsAeneas.Proofs.MarketAccrue.decodedPoolState rawState)
        target.current_timestamp hParamsRead
        (EntrypointsAeneas.Proofs.MarketAccrue.read_state_of_persistent_get
          sourceEnv sourceKey rawState hPersistentGet) hParamsDecode
        (EntrypointsAeneas.Proofs.MarketAccrue.decodePoolState_eq rawState) hNow)
  have hSupplied : rawState.supplied = target.supplied := by
    simpa [entrypointPoolStateToPoolState, rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.supplied hRaw
  have hBorrowed : rawState.borrowed = target.borrowed := by
    simpa [entrypointPoolStateToPoolState, rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.borrowed hRaw
  have hRevenue : rawState.revenue = target.revenue := by
    simpa [entrypointPoolStateToPoolState, rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.revenue hRaw
  have hBorrowIndex : rawState.borrow_index = target.borrow_index := by
    simpa [entrypointPoolStateToPoolState, rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.borrow_index hRaw
  have hSupplyIndex : rawState.supply_index = target.supply_index := by
    simpa [entrypointPoolStateToPoolState, rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.supply_index hRaw
  have hTime : rawState.last_timestamp = target.last_timestamp := by
    simpa [entrypointPoolStateToPoolState, rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.last_timestamp hRaw
  have hCash : rawState.cash = target.cash := by
    simpa [entrypointPoolStateToPoolState, rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.cash hRaw
  exact ⟨source, hLoad, by
    simp [EntrypointPoolCacheMatches, source, hSupplied, hBorrowed,
      hRevenue, hBorrowIndex, hSupplyIndex, hTime, hCash], rfl⟩

/-- A fixed finite index for every controller `u64` account ID. The enormous
cardinality is mathematical: no proof evaluates or enumerates this function. -/
def allAccountIds : Fin (2^64) → Std.U64 :=
  fun i => ⟨i.val, i.isLt⟩

theorem allAccountIds_surjective : Function.Surjective allAccountIds := by
  intro id
  exact ⟨⟨id.val, id.bv.isLt⟩, by cases id; rfl⟩

theorem allAccountIds_injective : Function.Injective allAccountIds := by
  intro a b h
  apply Fin.ext
  exact congrArg UScalar.val h

/-- If the raw-storage relation is established for the fixed account-ID
universe, it covers every controller account ID without a registry premise. -/
theorem StoredMarketsRaw.all_account_ids_read {markets : Nat}
    (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (env : EnvState)
    (books : Fin markets → AccountShareBook (2^64))
    (hStored : StoredMarketsRaw controller keys allAccountIds env books) :
    ∀ market (id : Std.U64), ∃ i : Fin (2^64),
      allAccountIds i = id ∧
      readAccountSharesRaw controller (productionPositionKey (keys market))
        id env = ok (books market i) := by
  intro market id
  obtain ⟨i, hi⟩ := allAccountIds_surjective id
  exact ⟨i, hi, hi ▸ hStored market i⟩

/-- An all-zero controller map initializes the complete fixed account book.
The read premise can be discharged from a concrete empty host store. -/
theorem StoredMarketsRaw.zero_all_account_ids {markets : Nat}
    (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (env : EnvState)
    (hSupply : ∀ id : Std.U64, readRawSupply env controller id = ok [])
    (hDebt : ∀ id : Std.U64, readRawDebt env controller id = ok []) :
    StoredMarketsRaw controller keys allAccountIds env
      (fun _ _ => (0, 0)) := by
  intro market account
  simp [readAccountSharesRaw, hSupply, hDebt, projectRawSupply,
    projectRawDebt, projectedShare, lookup]

/-- Base case for a fixed, complete `u64` account book: zero market shares,
empty controller maps, and a matching raw pool slot establish the full
production settlement invariant without selecting an account list. -/
theorem ProductionNetSettlementInvariant.zero_all_account_ids {markets : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache) (env : EnvState)
    (hSupply : ∀ id : Std.U64,
      readRawSupply env scope.controller id = ok [])
    (hDebt : ∀ id : Std.U64,
      readRawDebt env scope.controller id = ok [])
    (hPool : StoredProductionPoolCacheMarkets scope.pool keys env caches)
    (hInv : ∀ m, PoolInv (caches m))
    (hRates : ∀ m,
      PoolAeneas.RatesProofs.ValidRateModel (caches m).params)
    (hValue : ∀ m, ValueCeil (caches m))
    (hDecimals : ∀ m, (caches m).params.asset_decimals.val ≤ 18)
    (hZero : ∀ m,
      (caches m).supplied.val = 0 ∧
      (caches m).borrowed.val = 0 ∧
      (caches m).revenue.val = 0) :
    ProductionNetSettlementInvariant scope keys allAccountIds
      { caches := caches, books := fun _ _ => (0, 0), env := env } := by
  constructor
  · intro market
    exact SharesReconcile.zeroBook (caches market)
      (hZero market).1 (hZero market).2.1 (hZero market).2.2
  · exact StoredMarketsRaw.zero_all_account_ids scope.controller keys env
      hSupply hDebt
  · exact hPool
  · exact hInv
  · exact hRates
  · exact hValue
  · exact hDecimals

/-- The production settlement chain's next-call storage theorem covers every
possible controller account ID when instantiated with the fixed full book. -/
theorem ProductionNetSettlementChain.next_call_reads_all_ids {markets : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets (2^64))
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementInvariant scope keys allAccountIds before)
    (hChain : ProductionNetSettlementChain scope keys allAccountIds before after) :
    ∀ market (id : Std.U64), ∃ i : Fin (2^64),
      allAccountIds i = id ∧
      readAccountSharesRaw scope.controller (productionPositionKey (keys market))
        id after.env = ok (after.books market i) := by
  have hReads := (ProductionNetSettlementChain.next_call_reads
    scope keys allAccountIds tokenId before after hContracts hKeys
    allAccountIds_injective hTokenPool hTokenController hBefore hChain).2
  intro market id
  obtain ⟨i, hi⟩ := allAccountIds_surjective id
  exact ⟨i, hi, hi ▸ hReads market i⟩

/-- Repeated production index updates preserve raw controller reads for every
possible account ID, including IDs absent from the live NFT set. -/
theorem ProductionIndexBatchTrace.next_call_reads_all_ids {markets : Nat}
    (controller pool tokenId : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (books : Fin markets → AccountShareBook (2^64))
    (hContracts : controller ≠ pool) (hPoolToken : pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    {env final : EnvState} {caches finalCaches : Fin markets → market_cache.Cache}
    {batch : List (Fin markets)}
    (trace : ProductionIndexBatchTrace pool keys env caches batch final finalCaches)
    (hBooks : MarketsReconcile caches books)
    (hController : StoredMarketsRaw controller keys allAccountIds env books)
    (hPool : StoredProductionPoolCacheMarkets pool keys env caches)
    (hInv : ∀ m, PoolInv (caches m))
    (hRates : ∀ m, PoolAeneas.RatesProofs.ValidRateModel (caches m).params)
    (hValue : ∀ m, ValueCeil (caches m)) :
    ∀ market (id : Std.U64), ∃ i : Fin (2^64),
      allAccountIds i = id ∧
      readAccountSharesRaw controller (productionPositionKey (keys market))
        id final = ok (books market i) := by
  have hReads := (trace.next_call_reads controller pool tokenId keys
    allAccountIds books hContracts hPoolToken hKeys hBooks hController
    hPool hInv hRates hValue).2
  intro market id
  obtain ⟨i, hi⟩ := allAccountIds_surjective id
  exact ⟨i, hi, hi ▸ hReads market i⟩

/-- Footprint-independent decode of a controller supply slot. An absent slot
denotes the empty map, as in production `get_supply_positions`. -/
def rawSupplyOfStore (store : LedgerState.Store)
    (controller : Auth.ContractId) (id : Std.U64) : Result RawSupplyMap :=
  match store ⟨controller, .persistent, rawSupplyCodec.encodeKey id⟩ with
  | none => ok []
  | some entry =>
      match rawSupplyCodec.decodeValue entry.value with
      | .ok positions => ok positions
      | .error _ => fail .panic

def rawDebtOfStore (store : LedgerState.Store)
    (controller : Auth.ContractId) (id : Std.U64) : Result RawDebtMap :=
  match store ⟨controller, .persistent, rawDebtCodec.encodeKey id⟩ with
  | none => ok []
  | some entry =>
      match rawDebtCodec.decodeValue entry.value with
      | .ok positions => ok positions
      | .error _ => fail .panic

def accountSharesOfStore (store : LedgerState.Store)
    (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (id : Std.U64) : Result (Int × Int) := do
  let supply ← rawSupplyOfStore store controller id
  let debt ← rawDebtOfStore store controller id
  ok (projectedShare positionKey (projectRawSupply supply),
      projectedShare positionKey (projectRawDebt debt))

/-- The complete controller book can be related directly to persistent
storage without making any transaction footprint assumption. -/
def StoredMarketsRawSlots {markets accounts : Nat}
    (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (store : LedgerState.Store)
    (books : Fin markets → AccountShareBook accounts) : Prop :=
  ∀ market account,
    accountSharesOfStore store controller (productionPositionKey (keys market))
      (ids account) = ok (books market account)

/-- Empty persistent storage establishes the controller half of the full
`u64` account book with no host-footprint or NFT registry premise. -/
theorem StoredMarketsRawSlots.zero_all_account_ids_of_empty_store
    {markets : Nat} (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (store : LedgerState.Store)
    (hEmpty : ∀ slot, store slot = none) :
    StoredMarketsRawSlots controller keys allAccountIds store
      (fun _ _ => (0, 0)) := by
  intro market account
  simp [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
    hEmpty, projectRawSupply, projectRawDebt, projectedShare, lookup]

/-- A permitted supply read observes exactly the footprint-independent slot
projection, including absent and malformed values. -/
theorem readRawSupply_eq_store_of_readable (env : EnvState)
    (controller : Auth.ContractId) (id : Std.U64)
    (hReadable : env.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey id⟩ = some .readWrite) :
    readRawSupply env controller id =
      rawSupplyOfStore env.state.store controller id := by
  unfold readRawSupply rawSupplyOfStore
  rw [readAt_eq_slot_decode env controller rawSupplyCodec id hReadable]
  cases hSlot : env.state.store
      ⟨controller, .persistent, rawSupplyCodec.encodeKey id⟩ with
  | none => simp
  | some entry =>
      cases hDecode : rawSupplyCodec.decodeValue entry.value <;>
        simp [hDecode]

theorem readRawDebt_eq_store_of_readable (env : EnvState)
    (controller : Auth.ContractId) (id : Std.U64)
    (hReadable : env.ctx.storage.footprint
      ⟨controller, .persistent, rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨controller, .persistent, rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    readRawDebt env controller id =
      rawDebtOfStore env.state.store controller id := by
  unfold readRawDebt rawDebtOfStore
  rw [readAt_eq_slot_decode env controller rawDebtCodec id hReadable]
  cases hSlot : env.state.store
      ⟨controller, .persistent, rawDebtCodec.encodeKey id⟩ with
  | none => simp
  | some entry =>
      cases hDecode : rawDebtCodec.decodeValue entry.value <;>
        simp [hDecode]

theorem readAccountSharesRaw_eq_store_of_readable (env : EnvState)
    (controller : Auth.ContractId) (positionKey : RuntimeVal)
    (id : Std.U64)
    (hSupply : env.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hDebt : env.ctx.storage.footprint
      ⟨controller, .persistent, rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨controller, .persistent, rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    readAccountSharesRaw controller positionKey id env =
      accountSharesOfStore env.state.store controller positionKey id := by
  unfold readAccountSharesRaw accountSharesOfStore
  rw [readRawSupply_eq_store_of_readable env controller id hSupply,
    readRawDebt_eq_store_of_readable env controller id hDebt]

/-- The global slot book supplies the selected account's value to a normal
call that has access to only that account's two position slots. -/
theorem StoredMarketsRawSlots.selected_read {markets : Nat}
    (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (env : EnvState)
    (books : Fin markets → AccountShareBook (2^64))
    (market : Fin markets) (id : Std.U64)
    (hStored : StoredMarketsRawSlots controller keys allAccountIds
      env.state.store books)
    (hSupply : env.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hDebt : env.ctx.storage.footprint
      ⟨controller, .persistent, rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨controller, .persistent, rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw controller (productionPositionKey (keys market))
        id env = ok (books market i) := by
  obtain ⟨i, hi⟩ := allAccountIds_surjective id
  refine ⟨i, hi, ?_⟩
  rw [readAccountSharesRaw_eq_store_of_readable env controller
    (productionPositionKey (keys market)) id hSupply hDebt]
  exact hi ▸ hStored market i

/-- Pool-only writes frame every raw controller position slot, without any
assumption about the transaction's controller-slot read footprint. -/
theorem StoredMarketsRawSlots.after_pool_state_write {markets accounts : Nat}
    (controller pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (key : ProductionMarketKey) (raw : types.pool.PoolStateRaw)
    {env next : EnvState}
    (hStored : StoredMarketsRawSlots controller keys ids env.state.store books)
    (hContracts : controller ≠ pool)
    (hWrite : storageSetOn env pool productionPoolStateCodec key raw = ok next) :
    StoredMarketsRawSlots controller keys ids next.state.store books := by
  intro market account
  have hSupplySlot := storageSetOn_preserves_other_slots hWrite
    (⟨controller, .persistent,
      rawSupplyCodec.encodeKey (ids account)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h))
  have hDebtSlot := storageSetOn_preserves_other_slots hWrite
    (⟨controller, .persistent,
      rawDebtCodec.encodeKey (ids account)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h))
  simpa [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
    hSupplySlot, hDebtSlot] using hStored market account

/-- A production settlement commit changes no raw position slot belonging to
another account. This statement does not require that account in the call's
footprint and applies to every market projection of its two maps. -/
theorem accountSharesOfStore_after_production_commit_other
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw) (other : Std.U64)
    (positionKey : RuntimeVal)
    (hContracts : scope.controller ≠ scope.pool)
    (hOther : other ≠ scope.account)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    accountSharesOfStore next.state.store scope.controller positionKey other =
      accountSharesOfStore env.state.store scope.controller positionKey other := by
  unfold commitProductionSettlement at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hSupplyPool := storageSetOn_preserves_other_slots hPool
    (⟨scope.controller, .persistent, rawSupplyCodec.encodeKey other⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h))
  have hDebtPool := storageSetOn_preserves_other_slots hPool
    (⟨scope.controller, .persistent, rawDebtCodec.encodeKey other⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h))
  have hSupplyWrite : afterSupply.state.store
      ⟨scope.controller, .persistent, rawSupplyCodec.encodeKey other⟩ =
      afterPool.state.store
      ⟨scope.controller, .persistent, rawSupplyCodec.encodeKey other⟩ := by
    cases supply with
    | nil =>
        apply storageRemoveOn_preserves_other_slots hSupply
        intro h
        exact hOther (rawSupplyCodec_key_injective
          (congrArg Storage.Slot.key h))
    | cons _ _ =>
        apply storageSetOn_preserves_other_slots hSupply
        intro h
        exact hOther (rawSupplyCodec_key_injective
          (congrArg Storage.Slot.key h))
  have hDebtWrite : next.state.store
      ⟨scope.controller, .persistent, rawDebtCodec.encodeKey other⟩ =
      afterSupply.state.store
      ⟨scope.controller, .persistent, rawDebtCodec.encodeKey other⟩ := by
    cases debt with
    | nil =>
        apply storageRemoveOn_preserves_other_slots hDebt
        intro h
        exact hOther (rawDebtCodec_key_injective
          (congrArg Storage.Slot.key h))
    | cons _ _ =>
        apply storageSetOn_preserves_other_slots hDebt
        intro h
        exact hOther (rawDebtCodec_key_injective
          (congrArg Storage.Slot.key h))
  have hSupplyDebt : next.state.store
      ⟨scope.controller, .persistent, rawSupplyCodec.encodeKey other⟩ =
      afterSupply.state.store
      ⟨scope.controller, .persistent, rawSupplyCodec.encodeKey other⟩ := by
    cases debt with
    | nil =>
        apply storageRemoveOn_preserves_other_slots hDebt
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey.1
    | cons _ _ =>
        apply storageSetOn_preserves_other_slots hDebt
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey.1
  have hDebtSupply : afterSupply.state.store
      ⟨scope.controller, .persistent, rawDebtCodec.encodeKey other⟩ =
      afterPool.state.store
      ⟨scope.controller, .persistent, rawDebtCodec.encodeKey other⟩ := by
    cases supply with
    | nil =>
        apply storageRemoveOn_preserves_other_slots hSupply
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "BorrowPositions".toByteArray ≠
          "SupplyPositions".toByteArray) hKey.1
    | cons _ _ =>
        apply storageSetOn_preserves_other_slots hSupply
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "BorrowPositions".toByteArray ≠
          "SupplyPositions".toByteArray) hKey.1
  simp [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
    hSupplyDebt, hSupplyWrite, hSupplyPool,
    hDebtWrite, hDebtSupply, hDebtPool]

/-- The global raw book remains correct for every account other than the
one selected by this production settlement commit. -/
theorem StoredMarketsRawSlots.after_production_commit_other
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (account : Fin accounts) (key : ProductionMarketKey)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw)
    (hStored : StoredMarketsRawSlots scope.controller keys ids env.state.store books)
    (hContracts : scope.controller ≠ scope.pool)
    (hIds : Function.Injective ids)
    (hAccount : ids account = scope.account)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    ∀ market other, other ≠ account →
      accountSharesOfStore next.state.store scope.controller
        (productionPositionKey (keys market)) (ids other) =
        ok (books market other) := by
  intro market other hOther
  have hDifferent : ids other ≠ scope.account := by
    intro hEq
    exact hOther (hIds (hEq.trans hAccount.symm))
  rw [accountSharesOfStore_after_production_commit_other
    scope key env next supply debt state (ids other)
    (productionPositionKey (keys market)) hContracts hDifferent hCommit]
  exact hStored market other

/-- One account's decoded raw maps determine that account's share entry in
every market of the global slot book. -/
theorem StoredMarketsRawSlots.selected_matches_raw_maps
    {markets accounts : Nat} (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (store : LedgerState.Store) (account : Fin accounts)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (hStored : StoredMarketsRawSlots controller keys ids store books)
    (hSupply : rawSupplyOfStore store controller (ids account) = ok supply)
    (hDebt : rawDebtOfStore store controller (ids account) = ok debt) :
    ∀ market, books market account =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply supply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt debt)) := by
  intro market
  have h := hStored market account
  simp only [accountSharesOfStore, hSupply, hDebt, bind_ok,
    ok.injEq] at h
  exact h.symm

/-- Replacing one market's two entries in the selected account's raw maps
produces exactly the corresponding one-market update to the global book. -/
theorem settlement_replacement_next_book_matches_maps
    {markets accounts : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (key : ProductionMarketKey)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (result : types.pool.PoolNetSettleResult)
    (hKeys : Function.Injective keys) (hKey : key = keys market)
    (hOld : ∀ other, books other account =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply oldSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt oldDebt)))
    (hNewSupply : newSupply.scaledAmount = result.supply_position.scaled_amount)
    (hNewDebt : newDebt.scaledAmount = result.debt_position.scaled_amount) :
    ∀ other,
      (Function.update books market
        (Function.update (books market) account
          (settlementShares result))) other account =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply
          (replaceRawSupply (productionPositionKey key) newSupply oldSupply)),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt
          (replaceRawDebt (productionPositionKey key) newDebt oldDebt))) := by
  intro other
  by_cases hSame : other = market
  · subst other
    simp only [Function.update_self, settlementShares, hNewSupply.symm,
      hNewDebt.symm, ← hKey]
    exact Prod.ext
      (projectedShare_rawSupply_replaced _ newSupply oldSupply).symm
      (projectedShare_rawDebt_replaced _ newDebt oldDebt).symm
  · have hOtherKey : productionPositionKey (keys other) ≠
        productionPositionKey key := by
      intro heq
      exact hSame (hKeys (productionPositionKey_injective
        (heq.trans (congrArg productionPositionKey hKey))))
    have hSupplyOther : projectedShare (productionPositionKey (keys other))
        (projectRawSupply
          (replaceRawSupply (productionPositionKey key) newSupply oldSupply)) =
        projectedShare (productionPositionKey (keys other))
          (projectRawSupply oldSupply) := by
      rw [projectRawSupply_replace]
      simp [projectedShare, lookup_other_after_replace, hOtherKey]
    have hDebtOther : projectedShare (productionPositionKey (keys other))
        (projectRawDebt
          (replaceRawDebt (productionPositionKey key) newDebt oldDebt)) =
        projectedShare (productionPositionKey (keys other))
          (projectRawDebt oldDebt) := by
      rw [projectRawDebt_replace]
      simp [projectedShare, lookup_other_after_replace, hOtherKey]
    simpa only [Function.update_of_ne hSame,
      hSupplyOther, hDebtOther] using hOld other

/-- A transfer liquidation's one-account share mutation matches both raw-map
replacements in every market, including markets not touched by the call. -/
theorem transfer_replacement_next_book_matches_maps
    {markets accounts : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (newShares : Int × Int)
    (hKeys : Function.Injective keys)
    (hOld : ∀ other, books other account =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply oldSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt oldDebt)))
    (hShares : newShares =
      (newSupply.scaledAmount.val, newDebt.scaledAmount.val)) :
    ∀ other,
      (Function.update books market
        (Function.update (books market) account newShares)) other account =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply (replaceRawSupply
          (productionPositionKey (keys market)) newSupply oldSupply)),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt (replaceRawDebt
          (productionPositionKey (keys market)) newDebt oldDebt))) := by
  intro other
  by_cases hSame : other = market
  · subst other
    simp only [Function.update_self, hShares]
    exact Prod.ext
      (projectedShare_rawSupply_replaced _ newSupply oldSupply).symm
      (projectedShare_rawDebt_replaced _ newDebt oldDebt).symm
  · have hDifferent : productionPositionKey (keys other) ≠
        productionPositionKey (keys market) := by
      intro heq
      exact hSame (hKeys (productionPositionKey_injective heq))
    have hSupply : projectedShare (productionPositionKey (keys other))
        (projectRawSupply (replaceRawSupply
          (productionPositionKey (keys market)) newSupply oldSupply)) =
        projectedShare (productionPositionKey (keys other))
          (projectRawSupply oldSupply) := by
      rw [projectRawSupply_replace]
      simp [projectedShare, lookup_other_after_replace, hDifferent]
    have hDebt : projectedShare (productionPositionKey (keys other))
        (projectRawDebt (replaceRawDebt
          (productionPositionKey (keys market)) newDebt oldDebt)) =
        projectedShare (productionPositionKey (keys other))
          (projectRawDebt oldDebt) := by
      rw [projectRawDebt_replace]
      simp [projectedShare, lookup_other_after_replace, hDifferent]
    simpa only [Function.update_of_ne hSame, hSupply, hDebt] using hOld other

/-- The selected account's raw slot book reflects both committed maps when
its two slots are readable on the next call. -/
theorem accountSharesOfStore_after_production_commit_selected
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw) (positionKey : RuntimeVal)
    (hContracts : scope.controller ≠ scope.pool)
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    accountSharesOfStore next.state.store scope.controller positionKey
      scope.account =
      ok (projectedShare positionKey (projectRawSupply supply),
        projectedShare positionKey (projectRawDebt debt)) := by
  have hRead := readProductionSettlement_after_commit scope key
    hContracts hCommit
  obtain ⟨hSupply, hDebt, _⟩ :=
    readProductionSettlement_side_reads scope key next supply debt state hRead
  have hSupplyStore : rawSupplyOfStore next.state.store
      scope.controller scope.account = ok supply :=
    (readRawSupply_eq_store_of_readable next scope.controller
      scope.account hSupplyReadable).symm.trans hSupply
  have hDebtStore : rawDebtOfStore next.state.store
      scope.controller scope.account = ok debt :=
    (readRawDebt_eq_store_of_readable next scope.controller
      scope.account hDebtReadable).symm.trans hDebt
  simp only [accountSharesOfStore, hSupplyStore, hDebtStore, bind_ok]

/-- A production settlement preserves the footprint-independent controller
book when its next book records the two committed maps for the selected
account and keeps every other account unchanged. -/
theorem StoredMarketsRawSlots.after_production_commit
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books nextBooks : Fin markets → AccountShareBook accounts)
    (account : Fin accounts) (key : ProductionMarketKey)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw)
    (hStored : StoredMarketsRawSlots scope.controller keys ids env.state.store books)
    (hContracts : scope.controller ≠ scope.pool)
    (hIds : Function.Injective ids)
    (hAccount : ids account = scope.account)
    (hOtherBooks : ∀ market other, other ≠ account →
      nextBooks market other = books market other)
    (hSelectedBooks : ∀ market, nextBooks market account =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply supply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt debt)))
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    StoredMarketsRawSlots scope.controller keys ids next.state.store nextBooks := by
  intro market other
  by_cases hSame : other = account
  · subst other
    have hSelected := accountSharesOfStore_after_production_commit_selected
      scope key env next supply debt state
      (productionPositionKey (keys market)) hContracts
      hSupplyReadable hDebtReadable hCommit
    have hAtId : ids account = scope.account := hAccount
    calc
      accountSharesOfStore next.state.store scope.controller
          (productionPositionKey (keys market)) (ids account) =
          ok (projectedShare (productionPositionKey (keys market))
                (projectRawSupply supply),
              projectedShare (productionPositionKey (keys market))
                (projectRawDebt debt)) := by simpa only [hAtId] using hSelected
      _ = ok (nextBooks market account) := congrArg ok (hSelectedBooks market).symm
  · have hOther := StoredMarketsRawSlots.after_production_commit_other
      scope keys ids books account key env next supply debt state
      hStored hContracts hIds hAccount hCommit market other hSame
    calc
      accountSharesOfStore next.state.store scope.controller
          (productionPositionKey (keys market)) (ids other) =
          ok (books market other) := hOther
      _ = ok (nextBooks market other) := congrArg ok
        (hOtherBooks market other hSame).symm

/-- A production settlement's actual raw-map replacement and ordered host
commit preserve the complete global controller book. Only the settled
market/account entry changes. The old and new selected slots must decode to
their supplied maps; other accounts need no footprint access. -/
theorem StoredMarketsRawSlots.after_production_replacement
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (account : Fin accounts)
    (key : ProductionMarketKey) (env next : EnvState)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (result : types.pool.PoolNetSettleResult)
    (newState : types.pool.PoolStateRaw)
    (hStored : StoredMarketsRawSlots scope.controller keys ids env.state.store books)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hKey : key = keys market) (hAccount : ids account = scope.account)
    (hOldSupply : rawSupplyOfStore env.state.store scope.controller
      scope.account = ok oldSupply)
    (hOldDebt : rawDebtOfStore env.state.store scope.controller
      scope.account = ok oldDebt)
    (hNewSupply : newSupply.scaledAmount = result.supply_position.scaled_amount)
    (hNewDebt : newDebt.scaledAmount = result.debt_position.scaled_amount)
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hCommit : commitProductionSettlement scope key env
      (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
      (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
      newState = ok next) :
    StoredMarketsRawSlots scope.controller keys ids next.state.store
      (Function.update books market
        (Function.update (books market) account (settlementShares result))) := by
  have hOld := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids books env.state.store account oldSupply oldDebt
    hStored (hAccount ▸ hOldSupply) (hAccount ▸ hOldDebt)
  apply StoredMarketsRawSlots.after_production_commit
    scope keys ids books
    (Function.update books market
      (Function.update (books market) account (settlementShares result)))
    account key env next
    (replaceRawSupply (productionPositionKey key) newSupply oldSupply)
    (replaceRawDebt (productionPositionKey key) newDebt oldDebt)
    newState hStored hContracts hIds hAccount
  · intro otherMarket other hOther
    by_cases hSame : otherMarket = market
    · subst otherMarket
      simp only [Function.update_self, Function.update_of_ne hOther]
    · simp only [Function.update_of_ne hSame]
  · exact settlement_replacement_next_book_matches_maps
      keys books market account key oldSupply oldDebt newSupply newDebt result
      hKeys hKey hOld hNewSupply hNewDebt
  · exact hSupplyReadable
  · exact hDebtReadable
  · exact hCommit

private theorem writeRawSupply_preserves_ctx {env next : EnvState}
    {controller : Auth.ContractId} {account : Std.U64}
    {positions : RawSupplyMap}
    (hWrite : writeRawSupply env controller account positions = ok next) :
    next.ctx = env.ctx := by
  cases positions with
  | nil => exact storageRemoveOn_preserves_ctx hWrite
  | cons _ _ => exact storageSetOn_preserves_ctx hWrite

private theorem writeRawDebt_preserves_ctx {env next : EnvState}
    {controller : Auth.ContractId} {account : Std.U64}
    {positions : RawDebtMap}
    (hWrite : writeRawDebt env controller account positions = ok next) :
    next.ctx = env.ctx := by
  cases positions with
  | nil => exact storageRemoveOn_preserves_ctx hWrite
  | cons _ _ => exact storageSetOn_preserves_ctx hWrite

theorem commitProductionSettlement_preserves_ctx
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (state : types.pool.PoolStateRaw)
    (hCommit : commitProductionSettlement scope key env supply debt state = ok next) :
    next.ctx = env.ctx := by
  unfold commitProductionSettlement at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  exact (writeRawDebt_preserves_ctx hDebt).trans
    ((writeRawSupply_preserves_ctx hSupply).trans
      (storageSetOn_preserves_ctx hPool))

/-- A successful extracted settlement step preserves the global raw-slot
book and the transaction context. Only the selected account's two slots need
to be readable in this transaction. -/
theorem ProductionNetSettlementWitness.preserves_slot_books
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {state : ProductionNetSettlementState markets accounts}
    (w : ProductionNetSettlementWitness scope keys ids state)
    (hStored : StoredMarketsRawSlots scope.controller keys ids
      state.env.state.store state.books)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hSupplyReadable : state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite) :
    StoredMarketsRawSlots scope.controller keys ids
      w.nextState.env.state.store w.nextState.books ∧
    w.nextState.env.ctx = state.env.ctx := by
  have hRead := readProductionSettlement_side_reads
    scope w.key state.env w.oldSupply w.oldDebt
    (rawStateOfCache (state.caches w.market)) w.read
  have hOldSupply : rawSupplyOfStore state.env.state.store
      scope.controller scope.account = ok w.oldSupply :=
    (readRawSupply_eq_store_of_readable state.env scope.controller
      scope.account hSupplyReadable).symm.trans hRead.1
  have hOldDebt : rawDebtOfStore state.env.state.store
      scope.controller scope.account = ok w.oldDebt :=
    (readRawDebt_eq_store_of_readable state.env scope.controller
      scope.account hDebtReadable).symm.trans hRead.2.1
  have hCtx := commitProductionSettlement_preserves_ctx
    scope w.key state.env w.nextEnv
    (replaceRawSupply (productionPositionKey w.key) w.newSupply w.oldSupply)
    (replaceRawDebt (productionPositionKey w.key) w.newDebt w.oldDebt)
    (rawStateOfSnapshot w.snapshot) w.commit
  have hSupplyNext : w.nextEnv.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      w.nextEnv.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
    rw [hCtx]
    exact hSupplyReadable
  have hDebtNext : w.nextEnv.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      w.nextEnv.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
    rw [hCtx]
    exact hDebtReadable
  have hStoredNext := StoredMarketsRawSlots.after_production_replacement
    scope keys ids state.books w.market w.account w.key state.env w.nextEnv
    w.oldSupply w.oldDebt w.newSupply w.newDebt w.result
    (rawStateOfSnapshot w.snapshot) hStored hContracts hKeys hIds
    w.key_eq w.account_eq hOldSupply hOldDebt w.new_supply w.new_debt
    hSupplyNext hDebtNext w.commit
  exact ⟨by simpa only [ProductionNetSettlementWitness.nextState] using
    hStoredNext, by simpa only [ProductionNetSettlementWitness.nextState]
    using hCtx⟩

/-- Every finite chain of successful production settlements and time
refreshes preserves the complete controller slot book. The two slots for the
fixed selected account are the only controller footprint entries needed. -/
theorem ProductionNetSettlementChain.preserves_slot_books
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hStored : StoredMarketsRawSlots scope.controller keys ids
      before.env.state.store before.books)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hChain : ProductionNetSettlementChain scope keys ids before after) :
    StoredMarketsRawSlots scope.controller keys ids
      after.env.state.store after.books ∧
    after.env.ctx = before.env.ctx := by
  induction hChain with
  | nil => exact ⟨hStored, rfl⟩
  | cons step tail ih =>
      obtain ⟨w, rfl⟩ := step
      obtain ⟨hMiddle, hCtxMiddle⟩ := w.preserves_slot_books
        hStored hContracts hKeys hIds hSupplyReadable hDebtReadable
      have hSupplyMiddle : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hSupplyReadable
      have hDebtMiddle : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hDebtReadable
      obtain ⟨hFinal, hCtxFinal⟩ := ih hMiddle hSupplyMiddle hDebtMiddle
      exact ⟨hFinal, hCtxFinal.trans hCtxMiddle⟩
  | refresh market now hAdvance tail ih =>
      obtain ⟨hFinal, hCtxFinal⟩ := ih
        (by simpa only [ProductionNetSettlementState.withTime] using hStored)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hSupplyReadable)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hDebtReadable)
      exact ⟨hFinal, by simpa only [ProductionNetSettlementState.withTime]
        using hCtxFinal⟩

/-- After any finite settlement chain, a later transaction with the final
store and access to one account's two slots reads that account's committed
shares in every market. The later transaction may have a different footprint. -/
theorem ProductionNetSettlementChain.next_call_reads_slot_book
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (before after : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hStored : StoredMarketsRawSlots scope.controller keys allAccountIds
      before.env.state.store before.books)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hChain : ProductionNetSettlementChain scope keys allAccountIds before after)
    (hStore : nextCall.state.store = after.env.state.store)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (after.books market i) := by
  have hFinal := (ProductionNetSettlementChain.preserves_slot_books
    scope keys allAccountIds before after hContracts hKeys
    allAccountIds_injective hStored hSupplyReadable hDebtReadable hChain).1
  have hNextStore : StoredMarketsRawSlots scope.controller keys allAccountIds
      nextCall.state.store after.books := by
    simpa only [hStore] using hFinal
  exact StoredMarketsRawSlots.selected_read scope.controller keys nextCall
    after.books market id hNextStore hNextSupply hNextDebt

/-- A successful cross-contract typed set writes the encoded value to the
selected persistent slot, regardless of the previous slot contents. -/
private theorem storageSetOn_slot_value {K V E : Type}
    (env next : EnvState) (contract : Auth.ContractId)
    (codec : Storage.Codec K RuntimeVal V RuntimeVal E)
    (key : K) (value : V)
    (hWrite : storageSetOn env contract codec key value = ok next) :
    SorobanLean.Host.Storage.valueAt next.state.store
      ⟨contract, .persistent, codec.encodeKey key⟩ =
      some (codec.encodeValue value) := by
  unfold storageSetOn at hWrite
  obtain ⟨after, hSet, hRet⟩ := result_bind_ok hWrite
  simp only [ok.injEq] at hRet
  subst next
  unfold HostBridge.storageSet at hSet
  obtain ⟨store, hPut, hAfter⟩ := HostBridge.liftStorageError_env_ok hSet
  subst after
  have hValue := (SorobanLean.Host.Storage.put_contract_data_effect
    (withContractEnv env contract).ctx.storage env.state.store store
    .persistent (codec.encodeKey key) (codec.encodeValue value) hPut).1
  simpa only [withContractEnv, withContractCtx,
    SorobanLean.Host.Storage.Context.slot] using hValue

/-- Footprint-independent decode of a production pool state slot. -/
def rawPoolOfStore (store : LedgerState.Store)
    (pool : Auth.ContractId) (key : ProductionMarketKey) :
    Result (Option types.pool.PoolStateRaw) :=
  match store ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ with
  | none => ok none
  | some entry =>
      match productionPoolStateCodec.decodeValue entry.value with
      | .ok raw => ok (some raw)
      | .error _ => fail .panic

/-- Pool caches describe their corresponding raw persistent state slots,
without assuming a transaction can read every market at once. -/
def StoredProductionPoolCacheMarketsSlots {markets : Nat}
    (pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (store : LedgerState.Store)
    (caches : Fin markets → market_cache.Cache) : Prop :=
  ∀ market, rawPoolOfStore store pool (keys market) =
    ok (some (rawStateOfCache (caches market)))

private theorem rawPoolOfStore_after_set
    (env next : EnvState) (pool : Auth.ContractId)
    (key : ProductionMarketKey) (raw : types.pool.PoolStateRaw)
    (hWrite : storageSetOn env pool productionPoolStateCodec key raw = ok next) :
    rawPoolOfStore next.state.store pool key = ok (some raw) := by
  have hValue := storageSetOn_slot_value env next pool
    productionPoolStateCodec key raw hWrite
  cases hSlot : next.state.store
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ with
  | none =>
      simp [SorobanLean.Host.Storage.valueAt, hSlot] at hValue
  | some entry =>
      have hEncoded : entry.value = productionPoolStateCodec.encodeValue raw := by
        simpa [SorobanLean.Host.Storage.valueAt, hSlot] using hValue
      simp only [rawPoolOfStore, hSlot, hEncoded,
        productionPoolStateCodec_roundtrip]

/-- A successful debt-map write is reflected in the persistent slot itself,
including the empty-map removal branch. This does not depend on the caller's
read footprint. -/
theorem rawDebtOfStore_after_write {env next : EnvState}
    {controller : Auth.ContractId} {account : Std.U64}
    {debt : RawDebtMap}
    (hWrite : writeRawDebt env controller account debt = ok next) :
    rawDebtOfStore next.state.store controller account = ok debt := by
  cases debt with
  | nil =>
      have hClear := storageRemoveOn_clears_slot hWrite
      simp [rawDebtOfStore, hClear]
  | cons head tail =>
      have hValue := storageSetOn_slot_value env next controller
        rawDebtCodec account (head :: tail) hWrite
      cases hSlot : next.state.store
          ⟨controller, .persistent, rawDebtCodec.encodeKey account⟩ with
      | none =>
          simp [SorobanLean.Host.Storage.valueAt, hSlot] at hValue
      | some entry =>
          have hEncoded : entry.value =
              rawDebtCodec.encodeValue (head :: tail) := by
            simpa [SorobanLean.Host.Storage.valueAt, hSlot] using hValue
          simp only [rawDebtOfStore, hSlot, hEncoded,
            rawDebtCodec_roundtrip]

private theorem rawSupplyWrite_store_frame {env next : EnvState}
    {controller : Auth.ContractId} {account : Std.U64}
    {positions : RawSupplyMap}
    (hWrite : writeRawSupply env controller account positions = ok next)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (hNe : slot ≠ ⟨controller, .persistent,
      rawSupplyCodec.encodeKey account⟩) :
    next.state.store slot = env.state.store slot := by
  cases positions with
  | nil => exact storageRemoveOn_preserves_other_slots hWrite slot hNe
  | cons _ _ => exact storageSetOn_preserves_other_slots hWrite slot hNe

private theorem rawDebtWrite_store_frame {env next : EnvState}
    {controller : Auth.ContractId} {account : Std.U64}
    {positions : RawDebtMap}
    (hWrite : writeRawDebt env controller account positions = ok next)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (hNe : slot ≠ ⟨controller, .persistent,
      rawDebtCodec.encodeKey account⟩) :
    next.state.store slot = env.state.store slot := by
  cases positions with
  | nil => exact storageRemoveOn_preserves_other_slots hWrite slot hNe
  | cons _ _ => exact storageSetOn_preserves_other_slots hWrite slot hNe

/-- Pool state slots after the ordered pool write and both controller map
writes. The selected market contains the supplied raw state; other market
slots are unchanged, with no pool read-footprint premise. -/
theorem StoredProductionPoolCacheMarketsSlots.after_production_commit
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches nextCaches : Fin markets → market_cache.Cache)
    (market : Fin markets) (key : ProductionMarketKey)
    (env next : EnvState) (supply : RawSupplyMap) (debt : RawDebtMap)
    (raw : types.pool.PoolStateRaw)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hOtherCaches : ∀ other, other ≠ market →
      nextCaches other = caches other)
    (hSelectedCache : rawStateOfCache (nextCaches market) = raw)
    (hCommit : commitProductionSettlement scope key env supply debt raw = ok next) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store nextCaches := by
  unfold commitProductionSettlement at hCommit
  obtain ⟨afterPool, hPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  intro other
  have hSupplyFrame := rawSupplyWrite_store_frame hSupply
    (⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys other)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtFrame := rawDebtWrite_store_frame hDebt
    (⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys other)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h).symm)
  by_cases hSame : other = market
  · subst other
    have hPoolRaw := rawPoolOfStore_after_set env afterPool scope.pool
      key raw hPool
    have hSlotEq : next.state.store
        ⟨scope.pool, .persistent,
          productionPoolStateCodec.encodeKey (keys market)⟩ =
        afterPool.state.store
        ⟨scope.pool, .persistent,
          productionPoolStateCodec.encodeKey (keys market)⟩ :=
      hDebtFrame.trans hSupplyFrame
    simpa only [hKey, rawPoolOfStore, hSlotEq,
      hSelectedCache] using hPoolRaw
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey key := by
      intro hEq
      exact hSame (hKeys (hEq.trans
        (congrArg productionPoolStateCodec.encodeKey hKey)))
    have hPoolFrame := storageSetOn_preserves_other_slots hPool
      (⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys other)⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) (by
          intro hEq
          exact hNeKey (congrArg Storage.Slot.key hEq))
    have hSlotEq : next.state.store
        ⟨scope.pool, .persistent,
          productionPoolStateCodec.encodeKey (keys other)⟩ =
        env.state.store
        ⟨scope.pool, .persistent,
          productionPoolStateCodec.encodeKey (keys other)⟩ :=
      (hDebtFrame.trans hSupplyFrame).trans hPoolFrame
    simpa only [rawPoolOfStore, hSlotEq,
      hOtherCaches other hSame] using hStored other

/-- The production debt-only finalizer writes the selected pool state before
the controller debt map. The selected raw pool slot contains the new cache,
including `last_timestamp`; all other market slots keep their old cache. -/
theorem StoredProductionPoolCacheMarketsSlots.after_production_debt_commit
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches nextCaches : Fin markets → market_cache.Cache)
    (market : Fin markets) (env next : EnvState)
    (debt : RawDebtMap) (raw : types.pool.PoolStateRaw)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hOtherCaches : ∀ other, other ≠ market →
      nextCaches other = caches other)
    (hSelectedCache : rawStateOfCache (nextCaches market) = raw)
    (hCommit : commitProductionDebtMarket scope (keys market) env
      debt raw = ok next) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store nextCaches := by
  unfold commitProductionDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hDebt⟩ := result_bind_ok hCommit
  intro other
  have hFrame := rawDebtWrite_store_frame hDebt
    (⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys other)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h).symm)
  by_cases hSame : other = market
  · subst other
    have hRaw := rawPoolOfStore_after_set env afterPool scope.pool
      (keys market) raw hPool
    simpa only [rawPoolOfStore, hFrame, hSelectedCache] using hRaw
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey (keys market) := by
      intro hEq
      exact hSame (hKeys hEq)
    have hPoolFrame := storageSetOn_preserves_other_slots hPool
      (⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys other)⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) (by
          intro hEq
          exact hNeKey (congrArg Storage.Slot.key hEq))
    simpa only [rawPoolOfStore, hFrame, hPoolFrame,
      hOtherCaches other hSame] using hStored other

/-- A successful settlement witness preserves the footprint-independent raw
pool slots when the starting books and caches satisfy their financial
invariants. The selected account's two raw maps connect its entry shares to
the reconciled book. -/
theorem ProductionNetSettlementWitness.preserves_pool_slots
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {state : ProductionNetSettlementState markets accounts}
    (w : ProductionNetSettlementWitness scope keys ids state)
    (hBooks : MarketsReconcile state.caches state.books)
    (hInv : ∀ market, PoolInv (state.caches market))
    (hRates : ∀ market,
      PoolAeneas.RatesProofs.ValidRateModel (state.caches market).params)
    (hValue : ∀ market, ValueCeil (state.caches market))
    (hDecimals : ∀ market,
      (state.caches market).params.asset_decimals.val ≤ 18)
    (hControllerSlots : StoredMarketsRawSlots scope.controller keys ids
      state.env.state.store state.books)
    (hPoolSlots : StoredProductionPoolCacheMarketsSlots scope.pool keys
      state.env.state.store state.caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hSupplyReadable : state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      w.nextState.env.state.store w.nextState.caches := by
  have hRead := readProductionSettlement_side_reads
    scope w.key state.env w.oldSupply w.oldDebt
    (rawStateOfCache (state.caches w.market)) w.read
  have hOldSupply : rawSupplyOfStore state.env.state.store
      scope.controller scope.account = ok w.oldSupply :=
    (readRawSupply_eq_store_of_readable state.env scope.controller
      scope.account hSupplyReadable).symm.trans hRead.1
  have hOldDebt : rawDebtOfStore state.env.state.store
      scope.controller scope.account = ok w.oldDebt :=
    (readRawDebt_eq_store_of_readable state.env scope.controller
      scope.account hDebtReadable).symm.trans hRead.2.1
  have hOld := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids state.books state.env.state.store
    w.account w.oldSupply w.oldDebt hControllerSlots
    (w.account_eq ▸ hOldSupply) (w.account_eq ▸ hOldDebt)
  have hOldMarket : state.books w.market w.account =
      (projectedShare (productionPositionKey w.key)
        (projectRawSupply w.oldSupply),
       projectedShare (productionPositionKey w.key)
        (projectRawDebt w.oldDebt)) := by
    simpa only [← w.key_eq] using hOld w.market
  have hSupplyBook : w.entry.supply_position.scaled_amount.val =
      (state.books w.market w.account).1 :=
    w.entry_supply.trans (congrArg Prod.fst hOldMarket).symm
  have hDebtBook : w.entry.debt_position.scaled_amount.val =
      (state.books w.market w.account).2 :=
    w.entry_debt.trans (congrArg Prod.snd hOldMarket).symm
  have hSnapshot := (net_settle_after_accrual_reconciles
    (state.caches w.market) w.synced (state.books w.market)
    w.account w.entry w.result w.snapshot
    (hBooks w.market) (hInv w.market) (hRates w.market)
    (hValue w.market) (hDecimals w.market)
    hSupplyBook hDebtBook w.sync w.settle).1
  have hCurrent := global_sync_current_timestamp
    (state.caches w.market) w.synced
    (AccrualDomain.of_poolInv (hInv w.market) (hRates w.market))
    w.clock w.sync
  have hRawEq := net_settle_commit_raw_eq_snapshot
    w.synced w.snapshot hCurrent hSnapshot
  have hKeysEncoded : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
    fun _ _ h => hKeys (productionPoolStateKey_injective h)
  have hNext := StoredProductionPoolCacheMarketsSlots.after_production_commit
    scope keys state.caches
    (Function.update state.caches w.market
      (netSettleCache w.synced w.snapshot))
    w.market w.key state.env w.nextEnv
    (replaceRawSupply (productionPositionKey w.key) w.newSupply w.oldSupply)
    (replaceRawDebt (productionPositionKey w.key) w.newDebt w.oldDebt)
    (rawStateOfSnapshot w.snapshot)
    hPoolSlots hContracts hKeysEncoded w.key_eq
    (by intro other hOther; simp only [Function.update_of_ne hOther])
    (by simpa only [Function.update_self] using hRawEq)
    w.commit
  simpa only [ProductionNetSettlementWitness.nextState] using hNext

theorem StoredProductionPoolCacheMarketsSlots.withTime
    {markets accounts : Nat} (pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (state : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (now : Std.U64)
    (hStored : StoredProductionPoolCacheMarketsSlots pool keys
      state.env.state.store state.caches) :
    StoredProductionPoolCacheMarketsSlots pool keys
      (state.withTime market now).env.state.store
      (state.withTime market now).caches := by
  intro other
  by_cases hSame : other = market
  · subst other
    simpa [ProductionNetSettlementState.withTime,
      rawStateOfCache_atTime] using hStored market
  · simpa [ProductionNetSettlementState.withTime,
      Function.update_of_ne hSame] using hStored other

/-- Repeated successful settlement steps preserve both complete raw slot
relations. The financial invariant supplies reconciliation and pool bounds;
the slot relations themselves do not require a footprint covering all IDs. -/
theorem ProductionNetSettlementChain.preserves_all_slots
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementInvariant scope keys ids before)
    (hControllerSlots : StoredMarketsRawSlots scope.controller keys ids
      before.env.state.store before.books)
    (hPoolSlots : StoredProductionPoolCacheMarketsSlots scope.pool keys
      before.env.state.store before.caches)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hChain : ProductionNetSettlementChain scope keys ids before after) :
    StoredMarketsRawSlots scope.controller keys ids
      after.env.state.store after.books ∧
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      after.env.state.store after.caches ∧
    after.env.ctx = before.env.ctx := by
  induction hChain with
  | nil => exact ⟨hControllerSlots, hPoolSlots, rfl⟩
  | cons step tail ih =>
      obtain ⟨w, rfl⟩ := step
      have hFinancial := (ProductionNetSettlementStep.preserves
        scope keys ids tokenId _ _ hContracts hKeys hIds
        hTokenPool hTokenController hBefore ⟨w, rfl⟩).1
      obtain ⟨hControllerNext, hCtxNext⟩ := w.preserves_slot_books
        hControllerSlots hContracts hKeys hIds
        hSupplyReadable hDebtReadable
      have hPoolNext := w.preserves_pool_slots
        hBefore.reconcile hBefore.inv hBefore.rates hBefore.ceil
        hBefore.decimals hControllerSlots hPoolSlots hContracts hKeys
        hSupplyReadable hDebtReadable
      have hSupplyNext : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxNext]
        exact hSupplyReadable
      have hDebtNext : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxNext]
        exact hDebtReadable
      obtain ⟨hControllerFinal, hPoolFinal, hCtxFinal⟩ :=
        ih hFinancial hControllerNext hPoolNext hSupplyNext hDebtNext
      exact ⟨hControllerFinal, hPoolFinal, hCtxFinal.trans hCtxNext⟩
  | refresh market now hAdvance tail ih =>
      have hFinancial := ProductionNetSettlementInvariant.withTime
        scope keys ids _ market now hBefore
      obtain ⟨hControllerFinal, hPoolFinal, hCtxFinal⟩ := ih hFinancial
        (by simpa only [ProductionNetSettlementState.withTime] using
          hControllerSlots)
        (StoredProductionPoolCacheMarketsSlots.withTime
          scope.pool keys _ market now hPoolSlots)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hSupplyReadable)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hDebtReadable)
      exact ⟨hControllerFinal, hPoolFinal,
        by simpa only [ProductionNetSettlementState.withTime] using hCtxFinal⟩

theorem readPoolRaw_eq_store_of_readable (env : EnvState)
    (pool : Auth.ContractId) (key : ProductionMarketKey)
    (hReadable : env.ctx.storage.footprint
      ⟨pool, .persistent,
        productionPoolStateCodec.encodeKey key⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨pool, .persistent,
        productionPoolStateCodec.encodeKey key⟩ = some .readWrite) :
    readAt env pool productionPoolStateCodec key =
      rawPoolOfStore env.state.store pool key := by
  rw [readAt_eq_slot_decode env pool productionPoolStateCodec key hReadable]
  cases hSlot : env.state.store
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ with
  | none => simp [rawPoolOfStore, hSlot]
  | some entry =>
      cases hDecode : productionPoolStateCodec.decodeValue entry.value <;>
        simp [rawPoolOfStore, hSlot, hDecode]

/-- After two source-derived commits to one production pool-state slot, a
fresh call with the final store and read permission reconstructs the second
cache. The source-to-host interpretation of each SDK write is still explicit
in the two modeled `storageSetOn` steps. -/
theorem two_entrypoint_commits_next_call_reads_last
    (source₁ source₂ : entrypoints_aeneas.pool_ops_aeneas.market_cache.Cache)
    (target₁ target₂ : market_cache.Cache) (env nextCall : EnvState)
    (pool : Auth.ContractId) (key : ProductionMarketKey)
    (hMatch₁ : EntrypointPoolCacheMatches source₁ target₁)
    (hMatch₂ : EntrypointPoolCacheMatches source₂ target₂)
    (hRW : env.ctx.storage.footprint
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ =
        some .readWrite)
    (hNextReadable : nextCall.ctx.storage.footprint
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ =
        some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨pool, .persistent, productionPoolStateCodec.encodeKey key⟩ =
        some .readWrite) :
    ∃ middle final,
      storageSetOn env pool productionPoolStateCodec key
        (entrypointPoolStateToPoolState
          (EntrypointsAeneas.Proofs.MarketAccrue.commitRaw source₁)) =
        ok middle ∧
      loadCacheFromHost middle pool key target₁ target₁.current_timestamp =
        ok (some target₁) ∧
      storageSetOn middle pool productionPoolStateCodec key
        (entrypointPoolStateToPoolState
          (EntrypointsAeneas.Proofs.MarketAccrue.commitRaw source₂)) =
        ok final ∧
      (nextCall.state.store = final.state.store →
        loadCacheFromHost nextCall pool key target₂
          target₂.current_timestamp = ok (some target₂)) := by
  obtain ⟨middle, final, hFirstWrite, hFirstRead, hSecondWrite, _⟩ :=
    two_entrypoint_commit_payloads_same_market_read_last
      source₁ source₂ target₁ target₂ env pool key hMatch₁ hMatch₂ hRW
  refine ⟨middle, final, hFirstWrite, hFirstRead, hSecondWrite, ?_⟩
  intro hStore
  have hRawFinal : rawPoolOfStore final.state.store pool key =
      ok (some (rawStateOfCache target₂)) := by
    rw [← entrypoint_commit_payload_matches_raw_slot source₂ target₂ hMatch₂]
    exact rawPoolOfStore_after_set middle final pool key _ hSecondWrite
  have hRawNext : rawPoolOfStore nextCall.state.store pool key =
      ok (some (rawStateOfCache target₂)) := by
    rw [hStore]
    exact hRawFinal
  have hRead : readAt nextCall pool productionPoolStateCodec key =
      ok (some (rawStateOfCache target₂)) := by
    rw [readPoolRaw_eq_store_of_readable nextCall pool key hNextReadable]
    exact hRawNext
  exact loadCacheFromHost_of_stored_cache nextCall pool key target₂ hRead

/-- A later call with permission for one market state slot reloads the exact
cache represented by that persistent slot, regardless of its other footprint
entries. -/
theorem StoredProductionPoolCacheMarketsSlots.selected_load
    {markets : Nat} (pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (env : EnvState) (caches : Fin markets → market_cache.Cache)
    (market : Fin markets)
    (hStored : StoredProductionPoolCacheMarketsSlots pool keys
      env.state.store caches)
    (hReadable : env.ctx.storage.footprint
      ⟨pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      env.ctx.storage.footprint
      ⟨pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite) :
    loadCacheFromHost env pool (keys market) (caches market)
      (caches market).current_timestamp = ok (some (caches market)) := by
  have hRead : readAt env pool productionPoolStateCodec (keys market) =
      ok (some (rawStateOfCache (caches market))) := by
    rw [readPoolRaw_eq_store_of_readable env pool (keys market) hReadable]
    exact hStored market
  exact loadCacheFromHost_of_stored_cache env pool (keys market)
    (caches market) hRead

/-- A later call with the debt-only finalizer's committed store reloads the
selected pool state, including the last accrual timestamp. The next call can
have a different footprint, as long as it can read this one slot. -/
theorem debt_only_commit_next_call_reads_pool
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches nextCaches : Fin markets → market_cache.Cache)
    (market : Fin markets) (env next nextCall : EnvState)
    (debt : RawDebtMap) (raw : types.pool.PoolStateRaw)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hOtherCaches : ∀ other, other ≠ market →
      nextCaches other = caches other)
    (hSelectedCache : rawStateOfCache (nextCaches market) = raw)
    (hCommit : commitProductionDebtMarket scope (keys market) env
      debt raw = ok next)
    (hStore : nextCall.state.store = next.state.store)
    (hReadable : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (nextCaches market) (nextCaches market).current_timestamp =
      ok (some (nextCaches market)) := by
  have hAfter := StoredProductionPoolCacheMarketsSlots.after_production_debt_commit
    scope keys caches nextCaches market env next debt raw hStored
    hContracts hKeys hOtherCaches hSelectedCache hCommit
  have hNext : StoredProductionPoolCacheMarketsSlots scope.pool keys
      nextCall.state.store nextCaches := by
    simpa only [hStore] using hAfter
  exact StoredProductionPoolCacheMarketsSlots.selected_load
    scope.pool keys nextCall nextCaches market hNext hReadable

/-- A later call with the debt-only finalizer's committed store reads exactly
the new controller debt map, including an empty map removed from storage. -/
theorem debt_only_commit_next_call_reads_debt
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next nextCall : EnvState) (debt : RawDebtMap)
    (raw : types.pool.PoolStateRaw)
    (hCommit : commitProductionDebtMarket scope key env debt raw = ok next)
    (hStore : nextCall.state.store = next.state.store)
    (hReadable : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite) :
    readRawDebt nextCall scope.controller scope.account = ok debt := by
  unfold commitProductionDebtMarket at hCommit
  obtain ⟨afterPool, _, hDebt⟩ := result_bind_ok hCommit
  rw [readRawDebt_eq_store_of_readable nextCall scope.controller
    scope.account hReadable, hStore]
  exact rawDebtOfStore_after_write hDebt

/-- A debt-only finalizer leaves the controller's supply map untouched and
stores the new debt map. A fresh call with the committed store reloads both
position shares for any chosen market key. -/
theorem debt_only_commit_next_call_reads_account
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next nextCall : EnvState) (oldSupply : RawSupplyMap)
    (debt : RawDebtMap) (raw : types.pool.PoolStateRaw)
    (positionKey : RuntimeVal)
    (hContracts : scope.controller ≠ scope.pool)
    (hOldSupply : rawSupplyOfStore env.state.store scope.controller
      scope.account = ok oldSupply)
    (hCommit : commitProductionDebtMarket scope key env debt raw = ok next)
    (hStore : nextCall.state.store = next.state.store)
    (hSupplyReadable : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite) :
    readAccountSharesRaw scope.controller positionKey scope.account nextCall =
      ok (projectedShare positionKey (projectRawSupply oldSupply),
        projectedShare positionKey (projectRawDebt debt)) := by
  unfold commitProductionDebtMarket at hCommit
  obtain ⟨afterPool, hPool, hDebt⟩ := result_bind_ok hCommit
  have hDebtFrame := rawDebtWrite_store_frame hDebt
    (⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey)
  have hPoolFrame := storageSetOn_preserves_other_slots hPool
    (⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h))
  have hSupplyRaw : rawSupplyOfStore nextCall.state.store scope.controller
      scope.account = ok oldSupply := by
    rw [hStore]
    simpa only [rawSupplyOfStore, hDebtFrame, hPoolFrame] using hOldSupply
  have hSupplyRead : readRawSupply nextCall scope.controller scope.account =
      ok oldSupply := by
    rw [readRawSupply_eq_store_of_readable nextCall scope.controller
      scope.account hSupplyReadable]
    exact hSupplyRaw
  have hDebtRead : readRawDebt nextCall scope.controller scope.account =
      ok debt := by
    rw [readRawDebt_eq_store_of_readable nextCall scope.controller
      scope.account hDebtReadable, hStore]
    exact rawDebtOfStore_after_write hDebt
  simp [readAccountSharesRaw, hSupplyRead, hDebtRead]

theorem StoredProductionPoolCacheMarketsSlots.after_pool_state_write
    {markets : Nat} (pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (caches nextCaches : Fin markets → market_cache.Cache)
    (market : Fin markets) (env next : EnvState)
    (raw : types.pool.PoolStateRaw)
    (hStored : StoredProductionPoolCacheMarketsSlots pool keys
      env.state.store caches)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hOtherCaches : ∀ other, other ≠ market →
      nextCaches other = caches other)
    (hSelectedCache : rawStateOfCache (nextCaches market) = raw)
    (hWrite : storageSetOn env pool productionPoolStateCodec
      (keys market) raw = ok next) :
    StoredProductionPoolCacheMarketsSlots pool keys
      next.state.store nextCaches := by
  intro other
  by_cases hSame : other = market
  · subst other
    have hRaw := rawPoolOfStore_after_set env next pool
      (keys market) raw hWrite
    simpa only [hSelectedCache] using hRaw
  · have hNeKey : productionPoolStateCodec.encodeKey (keys other) ≠
        productionPoolStateCodec.encodeKey (keys market) := by
      intro hEq
      exact hSame (hKeys hEq)
    have hFrame := storageSetOn_preserves_other_slots hWrite
      (⟨pool, .persistent,
        productionPoolStateCodec.encodeKey (keys other)⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) (by
          intro hEq
          exact hNeKey (congrArg Storage.Slot.key hEq))
    simpa only [rawPoolOfStore, hFrame,
      hOtherCaches other hSame] using hStored other

/-- After any finite same-account settlement chain, a later transaction
using the committed store reloads both the selected market's pool totals and
the selected account's position shares. Its footprint needs only those three
persistent slots; it can differ from the settlement transaction's footprint. -/
theorem ProductionNetSettlementChain.next_call_reads_pool_and_positions
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementInvariant scope keys allAccountIds before)
    (hControllerSlots : StoredMarketsRawSlots scope.controller keys
      allAccountIds before.env.state.store before.books)
    (hPoolSlots : StoredProductionPoolCacheMarketsSlots scope.pool keys
      before.env.state.store before.caches)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hChain : ProductionNetSettlementChain scope keys allAccountIds before after)
    (hStore : nextCall.state.store = after.env.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (after.caches market) (after.caches market).current_timestamp =
      ok (some (after.caches market)) ∧
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (after.books market i) := by
  obtain ⟨hControllerFinal, hPoolFinal, _⟩ :=
    ProductionNetSettlementChain.preserves_all_slots
      scope keys allAccountIds tokenId before after
      hContracts hKeys allAccountIds_injective hTokenPool hTokenController
      hBefore hControllerSlots hPoolSlots hSupplyReadable hDebtReadable hChain
  have hControllerNext : StoredMarketsRawSlots scope.controller keys
      allAccountIds nextCall.state.store after.books := by
    simpa only [hStore] using hControllerFinal
  have hPoolNext : StoredProductionPoolCacheMarketsSlots scope.pool keys
      nextCall.state.store after.caches := by
    simpa only [hStore] using hPoolFinal
  exact ⟨StoredProductionPoolCacheMarketsSlots.selected_load
      scope.pool keys nextCall after.caches market hPoolNext hNextPool,
    StoredMarketsRawSlots.selected_read scope.controller keys nextCall
      after.books market id hControllerNext hNextSupply hNextDebt⟩

/-- Financial and storage invariant phrased entirely in terms of persistent
slots. It does not require one host footprint to read every account or pool
market. -/
structure ProductionNetSettlementSlotInvariant {markets accounts : Nat}
    (scope : SettlementScope) (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (state : ProductionNetSettlementState markets accounts) : Prop where
  reconcile : MarketsReconcile state.caches state.books
  controller : StoredMarketsRawSlots scope.controller keys ids
    state.env.state.store state.books
  pool : StoredProductionPoolCacheMarketsSlots scope.pool keys
    state.env.state.store state.caches
  inv : ∀ market, PoolInv (state.caches market)
  rates : ∀ market,
    PoolAeneas.RatesProofs.ValidRateModel (state.caches market).params
  ceil : ∀ market, ValueCeil (state.caches market)
  decimals : ∀ market, (state.caches market).params.asset_decimals.val ≤ 18

/-- Compose the extracted ordinary-repay share and cash equations with the
debt-only production storage finalizer. A later call with the committed store
sees the updated debt position and the committed pool state. The finalizer is
an explicit host-effect premise; this theorem does not identify it with the
complete deployed controller entrypoint. -/
theorem production_repay_next_call_reads_committed
    {markets accounts : Nat}
    (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (state : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (account : Fin accounts)
    (action : types.pool.PoolAction)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (newDebt : RawDebtPosition) (r : ops.repay.RepayOutcome)
    (next nextCall : EnvState)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids state)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hAccount : ids account = scope.account)
    (hOldSupply : rawSupplyOfStore state.env.state.store scope.controller
      scope.account = ok oldSupply)
    (hOldDebt : rawDebtOfStore state.env.state.store scope.controller
      scope.account = ok oldDebt)
    (hSync : ops.synced_market () action.hub_asset = ok (state.caches market))
    (hPosition : action.position.scaled_amount.val =
      projectedShare (productionPositionKey (keys market))
        (projectRawDebt oldDebt))
    (hRun : ops.repay.accounting () action = ok r)
    (hNewDebt : newDebt.scaledAmount = r.mutation.position.scaled_amount)
    (hFinalCurrent : r.cache.last_timestamp = r.cache.current_timestamp)
    (hCommit : commitProductionDebtMarket scope (keys market) state.env
      (replaceRawDebt (productionPositionKey (keys market)) newDebt oldDebt)
      (rawStateOfSnapshot r.snapshot) = ok next)
    (hStore : nextCall.state.store = next.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite) :
    SharesReconcile r.cache
      (Function.update (state.books market) account
        ((state.books market account).1,
          r.mutation.position.scaled_amount.val)) ∧
    r.cache.cash.val = (state.caches market).cash.val +
      r.mutation.actual_amount.val ∧
    action.amount.val = r.mutation.actual_amount.val + r.overpayment.val ∧
    loadCacheFromHost nextCall scope.pool (keys market) r.cache
      r.cache.current_timestamp = ok (some r.cache) ∧
    readAccountSharesRaw scope.controller
      (productionPositionKey (keys market)) scope.account nextCall =
      ok ((state.books market account).1,
        r.mutation.position.scaled_amount.val) := by
  have hOld := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids state.books state.env.state.store
    account oldSupply oldDebt hBefore.controller
    (hAccount ▸ hOldSupply) (hAccount ▸ hOldDebt)
  have hOldMarket : state.books market account =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply oldSupply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt oldDebt)) := hOld market
  have hPositionBook : action.position.scaled_amount.val =
      (state.books market account).2 :=
    hPosition.trans (congrArg Prod.snd hOldMarket).symm
  obtain ⟨hSnapshot, _, hReconcile, hCash, hRefund⟩ :=
    repay_reconciles () action (state.caches market)
      (state.books market) account (hBefore.reconcile market)
      hSync (hBefore.inv market) (hBefore.decimals market)
      hPositionBook r hRun
  have hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
    fun _ _ h => hKeys (productionPoolStateKey_injective h)
  have hRawCache : rawStateOfCache r.cache =
      rawStateOfSnapshot r.snapshot := by
    rw [hSnapshot]
    exact rawStateOfCache_eq_snapshot_of_current r.cache hFinalCurrent
  have hPoolRead := debt_only_commit_next_call_reads_pool
    scope keys state.caches (Function.update state.caches market r.cache)
    market state.env next nextCall
    (replaceRawDebt (productionPositionKey (keys market)) newDebt oldDebt)
    (rawStateOfSnapshot r.snapshot) hBefore.pool hContracts hPoolKeys
    (by intro other hNe; simp only [Function.update_of_ne hNe])
    (by simpa only [Function.update_self] using hRawCache)
    hCommit hStore hNextPool
  have hAccountRead := debt_only_commit_next_call_reads_account
    scope (keys market) state.env next nextCall oldSupply
    (replaceRawDebt (productionPositionKey (keys market)) newDebt oldDebt)
    (rawStateOfSnapshot r.snapshot) (productionPositionKey (keys market))
    hContracts hOldSupply hCommit hStore hNextSupply hNextDebt
  refine ⟨hReconcile, hCash, hRefund, ?_, ?_⟩
  · simpa only [Function.update_self] using hPoolRead
  · rw [projectedShare_rawDebt_replaced] at hAccountRead
    rw [congrArg Prod.fst hOldMarket]
    simpa only [hNewDebt] using hAccountRead

theorem ProductionNetSettlementSlotInvariant.withTime
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (state : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (now : Std.U64)
    (hInv : ProductionNetSettlementSlotInvariant scope keys ids state) :
    ProductionNetSettlementSlotInvariant scope keys ids
      (state.withTime market now) := by
  constructor
  · intro other
    by_cases hSame : other = market
    · subst other
      simp only [ProductionNetSettlementState.withTime, Function.update_self]
      exact ⟨(hInv.reconcile market).supply,
        (hInv.reconcile market).debt,
        (hInv.reconcile market).nonnegative⟩
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.reconcile other
  · simpa [ProductionNetSettlementState.withTime] using hInv.controller
  · exact StoredProductionPoolCacheMarketsSlots.withTime
      scope.pool keys state market now hInv.pool
  · intro other
    by_cases hSame : other = market
    · subst other
      simp only [ProductionNetSettlementState.withTime, Function.update_self]
      exact ⟨(hInv.inv market).shares, (hInv.inv market).cash,
        (hInv.inv market).si_lo, (hInv.inv market).si_hi,
        (hInv.inv market).bi_lo, (hInv.inv market).bi_hi⟩
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.inv other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa [ProductionNetSettlementState.withTime, cacheAtTime]
        using hInv.rates market
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.rates other
  · intro other
    by_cases hSame : other = market
    · subst other
      simp only [ProductionNetSettlementState.withTime, Function.update_self]
      exact hInv.ceil market
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.ceil other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa [ProductionNetSettlementState.withTime, cacheAtTime]
        using hInv.decimals market
    · simpa [ProductionNetSettlementState.withTime,
        Function.update_of_ne hSame] using hInv.decimals other

theorem ProductionNetSettlementWitness.preserves_slot_invariant
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {state : ProductionNetSettlementState markets accounts}
    (w : ProductionNetSettlementWitness scope keys ids state)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids state)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hSupplyReadable : state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite) :
    ProductionNetSettlementSlotInvariant scope keys ids w.nextState := by
  have hRead := readProductionSettlement_side_reads
    scope w.key state.env w.oldSupply w.oldDebt
    (rawStateOfCache (state.caches w.market)) w.read
  have hOldSupply : rawSupplyOfStore state.env.state.store
      scope.controller scope.account = ok w.oldSupply :=
    (readRawSupply_eq_store_of_readable state.env scope.controller
      scope.account hSupplyReadable).symm.trans hRead.1
  have hOldDebt : rawDebtOfStore state.env.state.store
      scope.controller scope.account = ok w.oldDebt :=
    (readRawDebt_eq_store_of_readable state.env scope.controller
      scope.account hDebtReadable).symm.trans hRead.2.1
  have hOld := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids state.books state.env.state.store
    w.account w.oldSupply w.oldDebt hBefore.controller
    (w.account_eq ▸ hOldSupply) (w.account_eq ▸ hOldDebt)
  have hOldMarket : state.books w.market w.account =
      (projectedShare (productionPositionKey w.key)
        (projectRawSupply w.oldSupply),
       projectedShare (productionPositionKey w.key)
        (projectRawDebt w.oldDebt)) := by
    simpa only [← w.key_eq] using hOld w.market
  have hSupplyBook : w.entry.supply_position.scaled_amount.val =
      (state.books w.market w.account).1 :=
    w.entry_supply.trans (congrArg Prod.fst hOldMarket).symm
  have hDebtBook : w.entry.debt_position.scaled_amount.val =
      (state.books w.market w.account).2 :=
    w.entry_debt.trans (congrArg Prod.snd hOldMarket).symm
  obtain ⟨_, hFinalInv, hFinalValue, hFinalRecon, _, _, _⟩ :=
    net_settle_after_accrual_reconciles
      (state.caches w.market) w.synced (state.books w.market)
      w.account w.entry w.result w.snapshot
      (hBefore.reconcile w.market) (hBefore.inv w.market)
      (hBefore.rates w.market) (hBefore.ceil w.market)
      (hBefore.decimals w.market)
      hSupplyBook hDebtBook w.sync w.settle
  have hParams : w.synced.params = (state.caches w.market).params :=
    (global_sync_preserves_poolInv_and_params
      (state.caches w.market) w.synced
      (hBefore.inv w.market) (hBefore.rates w.market) w.sync).2
  have hControllerNext := (w.preserves_slot_books hBefore.controller
    hContracts hKeys hIds hSupplyReadable hDebtReadable).1
  have hPoolNext := w.preserves_pool_slots
    hBefore.reconcile hBefore.inv hBefore.rates hBefore.ceil
    hBefore.decimals hBefore.controller hBefore.pool hContracts hKeys
    hSupplyReadable hDebtReadable
  constructor
  · simpa only [ProductionNetSettlementWitness.nextState] using
      hBefore.reconcile.update w.market
        (netSettleCache w.synced w.snapshot)
        (Function.update (state.books w.market) w.account
          (settlementShares w.result)) hFinalRecon
  · exact hControllerNext
  · exact hPoolNext
  · intro other
    by_cases hSame : other = w.market
    · subst other
      simpa only [ProductionNetSettlementWitness.nextState,
        Function.update_self] using hFinalInv
    · simpa only [ProductionNetSettlementWitness.nextState,
        Function.update_of_ne hSame] using hBefore.inv other
  · intro other
    by_cases hSame : other = w.market
    · subst other
      simpa [ProductionNetSettlementWitness.nextState, netSettleCache,
        hParams] using hBefore.rates w.market
    · simpa only [ProductionNetSettlementWitness.nextState,
        Function.update_of_ne hSame] using hBefore.rates other
  · intro other
    by_cases hSame : other = w.market
    · subst other
      simpa only [ProductionNetSettlementWitness.nextState,
        Function.update_self] using hFinalValue
    · simpa only [ProductionNetSettlementWitness.nextState,
        Function.update_of_ne hSame] using hBefore.ceil other
  · intro other
    by_cases hSame : other = w.market
    · subst other
      simpa [ProductionNetSettlementWitness.nextState, netSettleCache,
        hParams] using hBefore.decimals w.market
    · simpa only [ProductionNetSettlementWitness.nextState,
        Function.update_of_ne hSame] using hBefore.decimals other

/-- Full financial reconciliation and both persistent slot relations survive
arbitrary successful settlements and time refreshes using only the selected
account's two controller footprint entries. -/
theorem ProductionNetSettlementChain.preserves_slot_invariant
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hChain : ProductionNetSettlementChain scope keys ids before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    after.env.ctx = before.env.ctx := by
  induction hChain with
  | nil => exact ⟨hBefore, rfl⟩
  | cons step tail ih =>
      obtain ⟨w, rfl⟩ := step
      have hMiddle := w.preserves_slot_invariant hBefore
        hContracts hKeys hIds hSupplyReadable hDebtReadable
      have hCtxMiddle := (w.preserves_slot_books hBefore.controller
        hContracts hKeys hIds hSupplyReadable hDebtReadable).2
      have hSupplyMiddle : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hSupplyReadable
      have hDebtMiddle : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hDebtReadable
      obtain ⟨hFinal, hCtxFinal⟩ := ih hMiddle
        hSupplyMiddle hDebtMiddle
      exact ⟨hFinal, hCtxFinal.trans hCtxMiddle⟩
  | refresh market now hAdvance tail ih =>
      obtain ⟨hFinal, hCtxFinal⟩ := ih
        (ProductionNetSettlementSlotInvariant.withTime
          scope keys ids _ market now hBefore)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hSupplyReadable)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hDebtReadable)
      exact ⟨hFinal, by simpa only [ProductionNetSettlementState.withTime]
        using hCtxFinal⟩

/-- Combined next-call readback from the footprint-independent financial
invariant. A fresh call sees the committed pool state and any chosen account's
shares with permission for only those three slots. -/
theorem ProductionNetSettlementChain.next_call_reads_from_slot_invariant
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (before after : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys
      allAccountIds before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hChain : ProductionNetSettlementChain scope keys allAccountIds before after)
    (hStore : nextCall.state.store = after.env.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (after.caches market) (after.caches market).current_timestamp =
      ok (some (after.caches market)) ∧
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (after.books market i) := by
  have hFinal := (ProductionNetSettlementChain.preserves_slot_invariant
    scope keys allAccountIds before after hContracts hKeys
    allAccountIds_injective hBefore hSupplyReadable hDebtReadable hChain).1
  have hControllerNext : StoredMarketsRawSlots scope.controller keys
      allAccountIds nextCall.state.store after.books := by
    simpa only [hStore] using hFinal.controller
  have hPoolNext : StoredProductionPoolCacheMarketsSlots scope.pool keys
      nextCall.state.store after.caches := by
    simpa only [hStore] using hFinal.pool
  exact ⟨StoredProductionPoolCacheMarketsSlots.selected_load
      scope.pool keys nextCall after.caches market hPoolNext hNextPool,
    StoredMarketsRawSlots.selected_read scope.controller keys nextCall
      after.books market id hControllerNext hNextSupply hNextDebt⟩

/-- Arbitrarily repeated production index updates preserve the complete
footprint-independent controller book. -/
theorem ProductionIndexBatchTrace.preserves_slot_books {markets accounts : Nat}
    (controller pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (hContracts : controller ≠ pool)
    {env final : EnvState} {caches finalCaches : Fin markets → market_cache.Cache}
    {batch : List (Fin markets)}
    (trace : ProductionIndexBatchTrace pool keys env caches batch final finalCaches)
    (hStored : StoredMarketsRawSlots controller keys ids env.state.store books) :
    StoredMarketsRawSlots controller keys ids final.state.store books := by
  induction trace with
  | nil => exact hStored
  | cons hClock hSync hWrite tail ih =>
      exact ih (StoredMarketsRawSlots.after_pool_state_write
        controller pool keys ids books _ _ hStored hContracts hWrite)

/-- Repeated pool-only index writes preserve the slot-based financial
invariant. This includes exact share reconciliation while interest accrual
changes pool totals, revenue, and indexes without moving token balances. -/
theorem ProductionIndexBatchTrace.preserves_slot_invariant
    {markets accounts : Nat}
    (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    {env final : EnvState}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {batch : List (Fin markets)}
    (trace : ProductionIndexBatchTrace scope.pool keys
      env caches batch final finalCaches)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids
      ⟨caches, books, env⟩) :
    ProductionNetSettlementSlotInvariant scope keys ids
      ⟨finalCaches, books, final⟩ := by
  induction trace with
  | nil => exact hBefore
  | @cons before next final caches finalCaches market rest synced
      hClock hSync hWrite tail ih =>
      have hDomain := AccrualDomain.of_poolInv
        (hBefore.inv market) (hBefore.rates market)
      have hBook' : SharesReconcile synced (books market) := by
        have h := global_sync_reconciles () (caches market)
          (books market) (hBefore.reconcile market) hDomain
        rw [hSync] at h
        simpa using h
      have hBooks' : MarketsReconcile
          (Function.update caches market synced) books := by
        simpa only [Function.update_eq_self] using
          hBefore.reconcile.update market synced (books market) hBook'
      have hController' := StoredMarketsRawSlots.after_pool_state_write
        scope.controller scope.pool keys ids books (keys market)
        (rawStateOfSnapshot (snapOf synced)) hBefore.controller
        hContracts hWrite
      have hCurrent := global_sync_current_timestamp
        (caches market) synced hDomain hClock hSync
      have hRawEq := rawStateOfCache_eq_snapshot_of_current
        synced hCurrent
      have hPool' := StoredProductionPoolCacheMarketsSlots.after_pool_state_write
        scope.pool keys caches (Function.update caches market synced)
        market before next (rawStateOfSnapshot (snapOf synced))
        hBefore.pool hKeys
        (by intro other hOther; simp only [Function.update_of_ne hOther])
        (by simpa only [Function.update_self] using hRawEq)
        hWrite
      obtain ⟨hInvSync, hParams⟩ :=
        global_sync_preserves_poolInv_and_params
          (caches market) synced (hBefore.inv market)
          (hBefore.rates market) hSync
      have hValueSync : ValueCeil synced := by
        have h := global_sync_keeps_ceiling () (caches market)
          hDomain (hBefore.ceil market)
        rw [hSync] at h
        simpa using h
      have hMid : ProductionNetSettlementSlotInvariant scope keys ids
          ⟨Function.update caches market synced, books, next⟩ := by
        refine ⟨hBooks', hController', hPool', ?_, ?_, ?_, ?_⟩
        · intro other
          by_cases hSame : other = market
          · subst other
            simpa only [Function.update_self] using hInvSync
          · simpa only [Function.update_of_ne hSame] using hBefore.inv other
        · intro other
          by_cases hSame : other = market
          · subst other
            simpa [hParams] using hBefore.rates market
          · simpa only [Function.update_of_ne hSame] using hBefore.rates other
        · intro other
          by_cases hSame : other = market
          · subst other
            simpa only [Function.update_self] using hValueSync
          · simpa only [Function.update_of_ne hSame] using hBefore.ceil other
        · intro other
          by_cases hSame : other = market
          · subst other
            simpa [hParams] using hBefore.decimals market
          · simpa only [Function.update_of_ne hSame] using
              hBefore.decimals other
      exact ih hMid

/-- Pool-only index batches change neither market cash nor SAC balances.
This balance result uses only the extracted sync and the actual host writes;
it does not assume global read access to every controller or pool slot. -/
theorem ProductionIndexBatchTrace.preserves_cash_and_sac
    {markets : Nat} (pool tokenId : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (hPoolToken : pool ≠ tokenId)
    {env final : EnvState}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {batch : List (Fin markets)}
    (trace : ProductionIndexBatchTrace pool keys
      env caches batch final finalCaches)
    (hInv : ∀ market, PoolInv (caches market))
    (hRates : ∀ market,
      PoolAeneas.RatesProofs.ValidRateModel (caches market).params) :
    (∀ market, (finalCaches market).cash = (caches market).cash) ∧
    (∀ owner, sacBalOf tokenId final.state.store owner =
      sacBalOf tokenId env.state.store owner) := by
  induction trace with
  | nil => exact ⟨fun _ => rfl, fun _ => rfl⟩
  | @cons before next final caches finalCaches market rest synced
      hClock hSync hWrite tail ih =>
      have hDomain := AccrualDomain.of_poolInv
        (hInv market) (hRates market)
      obtain ⟨hInvSync, hParams⟩ :=
        global_sync_preserves_poolInv_and_params
          (caches market) synced (hInv market) (hRates market) hSync
      have hInv' : ∀ other,
          PoolInv ((Function.update caches market synced) other) := by
        intro other
        by_cases hSame : other = market
        · subst other
          simpa only [Function.update_self] using hInvSync
        · simpa only [Function.update_of_ne hSame] using hInv other
      have hRates' : ∀ other,
          PoolAeneas.RatesProofs.ValidRateModel
            ((Function.update caches market synced) other).params := by
        intro other
        by_cases hSame : other = market
        · subst other
          simpa [hParams] using hRates market
        · simpa only [Function.update_of_ne hSame] using hRates other
      obtain ⟨hCashFinal, hSacFinal⟩ := ih hInv' hRates'
      constructor
      · intro other
        by_cases hSame : other = market
        · subst other
          exact (hCashFinal market).trans (by
            simpa only [Function.update_self] using
              (global_sync_accounting_delta
                (caches market) synced hDomain hSync).2.2)
        · simpa only [Function.update_of_ne hSame]
            using hCashFinal other
      · intro owner
        exact (hSacFinal owner).trans
          (storageSetOn_preserves_sacBal hPoolToken hWrite owner)

theorem ProductionIndexBatchTrace.preserves_ctx
    {markets : Nat} (pool : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    {env final : EnvState}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {batch : List (Fin markets)}
    (trace : ProductionIndexBatchTrace pool keys
      env caches batch final finalCaches) :
    final.ctx = env.ctx := by
  induction trace with
  | nil => rfl
  | cons hClock hSync hWrite tail ih =>
      exact ih.trans (storageSetOn_preserves_ctx hWrite)

/-- Composable successful production actions covered by the slot-based
accounting invariant. A settlement changes one market/account, an index batch
changes pool state, and a refresh changes only the cache clock. -/
inductive ProductionAccountingTrace {markets accounts : Nat}
    (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionAccountingTrace scope keys ids state state
  | settle {before after}
      (w : ProductionNetSettlementWitness scope keys ids before)
      (tail : ProductionAccountingTrace scope keys ids w.nextState after) :
      ProductionAccountingTrace scope keys ids before after
  | index {before after : ProductionNetSettlementState markets accounts}
      {nextEnv : EnvState}
      {nextCaches : Fin markets → market_cache.Cache}
      {batch : List (Fin markets)}
      (step : ProductionIndexBatchTrace scope.pool keys
        before.env before.caches batch nextEnv nextCaches)
      (tail : ProductionAccountingTrace scope keys ids
        ⟨nextCaches, before.books, nextEnv⟩ after) :
      ProductionAccountingTrace scope keys ids before after
  | refresh {before after}
      (market : Fin markets) (now : Std.U64)
      (hAdvance : (before.caches market).current_timestamp.val ≤ now.val)
      (tail : ProductionAccountingTrace scope keys ids
        (before.withTime market now) after) :
      ProductionAccountingTrace scope keys ids before after

theorem ProductionAccountingTrace.preserves_slot_invariant
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTrace scope keys ids before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    after.env.ctx = before.env.ctx := by
  induction trace with
  | nil => exact ⟨hBefore, rfl⟩
  | settle w tail ih =>
      have hMiddle := w.preserves_slot_invariant hBefore
        hContracts hKeys hIds hSupplyReadable hDebtReadable
      have hCtxMiddle := (w.preserves_slot_books hBefore.controller
        hContracts hKeys hIds hSupplyReadable hDebtReadable).2
      have hSupplyMiddle : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hSupplyReadable
      have hDebtMiddle : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hDebtReadable
      obtain ⟨hFinal, hCtxFinal⟩ := ih hMiddle
        hSupplyMiddle hDebtMiddle
      exact ⟨hFinal, hCtxFinal.trans hCtxMiddle⟩
  | @index before after nextEnv nextCaches batch step tail ih =>
      have hKeysEncoded : Function.Injective
          (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
        fun _ _ h => hKeys (productionPoolStateKey_injective h)
      have hMiddle := ProductionIndexBatchTrace.preserves_slot_invariant
        scope keys ids _ hContracts hKeysEncoded step hBefore
      have hCtxMiddle := step.preserves_ctx
      have hSupplyMiddle : nextEnv.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          nextEnv.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hSupplyReadable
      have hDebtMiddle : nextEnv.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          nextEnv.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hDebtReadable
      obtain ⟨hFinal, hCtxFinal⟩ := ih hMiddle
        hSupplyMiddle hDebtMiddle
      exact ⟨hFinal, hCtxFinal.trans hCtxMiddle⟩
  | refresh market now hAdvance tail ih =>
      obtain ⟨hFinal, hCtxFinal⟩ := ih
        (ProductionNetSettlementSlotInvariant.withTime
          scope keys ids _ market now hBefore)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hSupplyReadable)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hDebtReadable)
      exact ⟨hFinal, by simpa only [ProductionNetSettlementState.withTime]
        using hCtxFinal⟩

/-- A later transaction reloads the committed market state and selected
account after any interleaving of successful settlements, index batches, and
clock refreshes. -/
theorem ProductionAccountingTrace.next_call_reads
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (before after : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys
      allAccountIds before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTrace scope keys allAccountIds before after)
    (hStore : nextCall.state.store = after.env.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (after.caches market) (after.caches market).current_timestamp =
      ok (some (after.caches market)) ∧
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (after.books market i) := by
  have hFinal := (ProductionAccountingTrace.preserves_slot_invariant
    scope keys allAccountIds before after hContracts hKeys
    allAccountIds_injective hBefore hSupplyReadable hDebtReadable trace).1
  have hControllerNext : StoredMarketsRawSlots scope.controller keys
      allAccountIds nextCall.state.store after.books := by
    simpa only [hStore] using hFinal.controller
  have hPoolNext : StoredProductionPoolCacheMarketsSlots scope.pool keys
      nextCall.state.store after.caches := by
    simpa only [hStore] using hFinal.pool
  exact ⟨StoredProductionPoolCacheMarketsSlots.selected_load
      scope.pool keys nextCall after.caches market hPoolNext hNextPool,
    StoredMarketsRawSlots.selected_read scope.controller keys nextCall
      after.books market id hControllerNext hNextSupply hNextDebt⟩

/-- Pool seizure writes leave every persistent slot owned by another
contract untouched, independent of that slot's transaction footprint. -/
theorem commitProductionBadDebtPoolBatch_preserves_other_contract_slot
    (pool controller : Auth.ContractId)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (hContracts : controller ≠ pool)
    (hOwner : slot.contract = controller)
    (hBatch : commitProductionBadDebtPoolBatch pool writes env = ok next) :
    next.state.store slot = env.state.store slot := by
  induction writes generalizing env with
  | nil =>
      simp only [commitProductionBadDebtPoolBatch, ok.injEq] at hBatch
      subst next
      rfl
  | cons head rest ih =>
      rcases head with ⟨key, raw⟩
      simp only [commitProductionBadDebtPoolBatch] at hBatch
      obtain ⟨afterWrite, hWrite, hRest⟩ := result_bind_ok hBatch
      exact (ih afterWrite hRest).trans
        (storageSetOn_preserves_other_slots hWrite slot (by
          intro hEq
          exact hContracts (hOwner.symm.trans
            (congrArg Storage.Slot.contract hEq))))

/-- Successful bad-debt cleanup removes both raw map slots of the selected
account. Every market projection of that account is consequently zero, with
no host read-footprint premise. -/
theorem accountSharesOfStore_after_bad_debt_cleanup_selected
    (scope : SettlementScope)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState) (positionKey : RuntimeVal)
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next) :
    accountSharesOfStore next.state.store scope.controller
      positionKey scope.account = ok (0, 0) := by
  unfold commitProductionBadDebtCleanup at hCommit
  obtain ⟨afterPool, hBatch, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hSupplyCleared := storageRemoveOn_clears_slot hSupply
  have hDebtCleared := storageRemoveOn_clears_slot hDebt
  have hSupplyFrame := rawDebtWrite_store_frame hDebt
    (⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey)
  have hSupplySlot : next.state.store
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = none :=
    hSupplyFrame.trans hSupplyCleared
  simp [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
    hSupplySlot, hDebtCleared, projectRawSupply, projectRawDebt,
    projectedShare, lookup]

/-- Pool seizure and selected-account map deletion preserve every other
account's raw supply and debt slots across all markets. -/
theorem accountSharesOfStore_after_bad_debt_cleanup_other
    (scope : SettlementScope)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState) (other : Std.U64)
    (positionKey : RuntimeVal)
    (hContracts : scope.controller ≠ scope.pool)
    (hOther : other ≠ scope.account)
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next) :
    accountSharesOfStore next.state.store scope.controller
      positionKey other =
      accountSharesOfStore env.state.store scope.controller
        positionKey other := by
  unfold commitProductionBadDebtCleanup at hCommit
  obtain ⟨afterPool, hBatch, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hSupplyPool := commitProductionBadDebtPoolBatch_preserves_other_contract_slot
    scope.pool scope.controller writes env afterPool
    (⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey other⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) hContracts rfl hBatch
  have hDebtPool := commitProductionBadDebtPoolBatch_preserves_other_contract_slot
    scope.pool scope.controller writes env afterPool
    (⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey other⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) hContracts rfl hBatch
  have hSupplyWrite := rawSupplyWrite_store_frame hSupply
    (⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey other⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hOther (rawSupplyCodec_key_injective
          (congrArg Storage.Slot.key h)))
  have hDebtWrite := rawDebtWrite_store_frame hDebt
    (⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey other⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hOther (rawDebtCodec_key_injective
          (congrArg Storage.Slot.key h)))
  have hSupplyDebt := rawDebtWrite_store_frame hDebt
    (⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey other⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "SupplyPositions".toByteArray ≠
          "BorrowPositions".toByteArray) hKey.1)
  have hDebtSupply := rawSupplyWrite_store_frame hSupply
    (⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey other⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        have hKey := congrArg Storage.Slot.key h
        simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
        exact (by decide : "BorrowPositions".toByteArray ≠
          "SupplyPositions".toByteArray) hKey.1)
  simp [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
    hSupplyDebt, hSupplyWrite, hSupplyPool,
    hDebtWrite, hDebtSupply, hDebtPool]

/-- Cleanup preserves the footprint-independent global controller book when
the seizure trace has cleared both selected-account sides in every market. -/
theorem StoredMarketsRawSlots.after_bad_debt_cleanup
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books finalBooks : Fin markets → AccountShareBook accounts)
    (account : Fin accounts)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env next : EnvState)
    (hStored : StoredMarketsRawSlots scope.controller keys ids
      env.state.store books)
    (hContracts : scope.controller ≠ scope.pool)
    (hIds : Function.Injective ids)
    (hSelected : ids account = scope.account)
    (hComplete : ∀ market, finalBooks market account = (0, 0))
    (hOtherBooks : ∀ market other, other ≠ account →
      finalBooks market other = books market other)
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next) :
    StoredMarketsRawSlots scope.controller keys ids
      next.state.store finalBooks := by
  intro market other
  by_cases hSame : other = account
  · subst other
    have hSelectedStore :=
      accountSharesOfStore_after_bad_debt_cleanup_selected
        scope writes env next (productionPositionKey (keys market)) hCommit
    simpa only [hSelected, hComplete market] using hSelectedStore
  · have hDifferent : ids other ≠ scope.account := by
      intro hEq
      exact hSame (hIds (hEq.trans hSelected.symm))
    calc
      accountSharesOfStore next.state.store scope.controller
          (productionPositionKey (keys market)) (ids other) =
          accountSharesOfStore env.state.store scope.controller
            (productionPositionKey (keys market)) (ids other) :=
        accountSharesOfStore_after_bad_debt_cleanup_other
          scope writes env next (ids other)
          (productionPositionKey (keys market))
          hContracts hDifferent hCommit
      _ = ok (books market other) := hStored market other
      _ = ok (finalBooks market other) :=
        congrArg ok (hOtherBooks market other hSame).symm

/-- Source iteration over the selected account's two raw maps covers every
nonzero book side, using the persistent-slot relation rather than a global
host read footprint. -/
theorem bad_debt_coverage_from_raw_store
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (account : Fin accounts)
    (env : EnvState) (books : Fin markets → AccountShareBook accounts)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (steps : List (Fin markets × types.shared.AccountPositionType))
    (hSelected : ids account = scope.account)
    (hStored : StoredMarketsRawSlots scope.controller keys ids
      env.state.store books)
    (hSupplyStore : rawSupplyOfStore env.state.store scope.controller
      scope.account = ok supply)
    (hDebtStore : rawDebtOfStore env.state.store scope.controller
      scope.account = ok debt)
    (hTraceOrder : badDebtTraceRawSides keys steps = badDebtRawSides supply debt)
    (hKeys : Function.Injective
      (fun m => productionPositionKey (keys m))) :
    ∀ market side,
      badDebtSideShares side (books market account) = 0 ∨
        (market, side) ∈ steps := by
  have hBook := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids books env.state.store account supply debt
    hStored (hSelected ▸ hSupplyStore) (hSelected ▸ hDebtStore)
  intro market side
  have hSupplyBook := congrArg Prod.fst (hBook market)
  have hDebtBook := congrArg Prod.snd (hBook market)
  cases side with
  | Deposit =>
      by_cases hZero : (books market account).1 = 0
      · exact Or.inl hZero
      · right
        have hNonzero : projectedShare (productionPositionKey (keys market))
            (projectRawSupply supply) ≠ 0 := by
          intro hEq
          exact hZero (hSupplyBook.trans hEq)
        have hMem := badDebtRawSides_has_nonzero_supply
          (productionPositionKey (keys market)) supply debt hNonzero
        rw [← hTraceOrder] at hMem
        exact badDebtTraceRawSides_mem_injective keys steps
          market .Deposit hKeys hMem
  | Borrow =>
      by_cases hZero : (books market account).2 = 0
      · exact Or.inl hZero
      · right
        have hNonzero : projectedShare (productionPositionKey (keys market))
            (projectRawDebt debt) ≠ 0 := by
          intro hEq
          exact hZero (hDebtBook.trans hEq)
        have hMem := badDebtRawSides_has_nonzero_debt
          (productionPositionKey (keys market)) supply debt hNonzero
        rw [← hTraceOrder] at hMem
        exact badDebtTraceRawSides_mem_injective keys steps
          market .Borrow hKeys hMem

/-- Source-ordered seizure plus controller cleanup leaves the complete
footprint-independent book aligned with persistent storage, including zero
shares for the selected account in every enumerated market. -/
theorem ProductionBadDebtTrace.preserves_controller_slot_book_after_cleanup
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (account : Fin accounts)
    (steps : List (Fin markets × types.shared.AccountPositionType))
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (caches finalCaches : Fin markets → market_cache.Cache)
    (books finalBooks : Fin markets → AccountShareBook accounts)
    (env afterPool next : EnvState)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (trace : ProductionBadDebtTrace scope.pool keys account steps writes
      caches books env finalCaches finalBooks afterPool)
    (hStored : StoredMarketsRawSlots scope.controller keys ids
      env.state.store books)
    (hSupplyStore : rawSupplyOfStore env.state.store scope.controller
      scope.account = ok supply)
    (hDebtStore : rawDebtOfStore env.state.store scope.controller
      scope.account = ok debt)
    (hTraceOrder : badDebtTraceRawSides keys steps = badDebtRawSides supply debt)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hSelected : ids account = scope.account)
    (hContracts : scope.controller ≠ scope.pool)
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next) :
    StoredMarketsRawSlots scope.controller keys ids
      next.state.store finalBooks ∧
    (∀ market, finalBooks market account = (0, 0)) := by
  have hPositionKeys : Function.Injective
      (fun m => productionPositionKey (keys m)) := by
    intro a b h
    apply hKeys
    change StorageCodecs.taggedKey "State" [productionPositionKey (keys a)] =
      StorageCodecs.taggedKey "State" [productionPositionKey (keys b)]
    exact congrArg (fun value => StorageCodecs.taggedKey "State" [value]) h
  have hCoverage := bad_debt_coverage_from_raw_store
    scope keys ids account env books supply debt steps hSelected
    hStored hSupplyStore hDebtStore hTraceOrder hPositionKeys
  have hComplete : ∀ market, finalBooks market account = (0, 0) := by
    intro market
    have hSupply : (finalBooks market account).1 = 0 := by
      rcases hCoverage market .Deposit with hZero | hCovered
      · exact trace.preserves_zero_side market .Deposit hZero
      · exact trace.covered_side_zero market .Deposit hCovered
    have hDebt : (finalBooks market account).2 = 0 := by
      rcases hCoverage market .Borrow with hZero | hCovered
      · exact trace.preserves_zero_side market .Borrow hZero
      · exact trace.covered_side_zero market .Borrow hCovered
    exact Prod.ext hSupply hDebt
  have hFinal := StoredMarketsRawSlots.after_bad_debt_cleanup
    scope keys ids books finalBooks account writes env next hStored
    hContracts hIds hSelected hComplete
    (fun market other hOther =>
      trace.other_account_unchanged market other hOther)
    hCommit
  exact ⟨hFinal, hComplete⟩

/-- Each ordered bad-debt seizure writes the pool raw state represented by
the reconciled cache. Repeated market keys retain their latest persistent
value without requiring one footprint to read every pool market. -/
theorem ProductionBadDebtTrace.preserves_pool_slots
    {markets accounts : Nat}
    {pool : Auth.ContractId} {keys : Fin markets → ProductionMarketKey}
    {account : Fin accounts}
    {steps : List (Fin markets × types.shared.AccountPositionType)}
    {writes : List (ProductionMarketKey × types.pool.PoolStateRaw)}
    {caches finalCaches : Fin markets → market_cache.Cache}
    {books finalBooks : Fin markets → AccountShareBook accounts}
    {env finalEnv : EnvState}
    (trace : ProductionBadDebtTrace pool keys account steps writes
      caches books env finalCaches finalBooks finalEnv)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hStored : StoredProductionPoolCacheMarketsSlots pool keys
      env.state.store caches)
    (hBooks : MarketsReconcile caches books)
    (hInv : ∀ market, PoolInv (caches market))
    (hRates : ∀ market,
      PoolAeneas.RatesProofs.ValidRateModel (caches market).params)
    (hValue : ∀ market, ValueCeil (caches market)) :
    StoredProductionPoolCacheMarketsSlots pool keys
      finalEnv.state.store finalCaches := by
  induction trace with
  | nil => exact hStored
  | cons caches books before afterWrite finalCaches finalBooks finalEnv market entry
      synced snapshot restSides rest hMarket hRead hShares hClock hSync hRun hWrite hRest ih =>
      obtain ⟨hSnapshot, hStepInv, hStepValue, hStepBooks, _, _, _⟩ :=
        bad_debt_seize_after_accrual_reconciles (caches market) synced
          (books market) account entry snapshot (hBooks market)
          (hInv market) (hRates market) (hValue market)
          hShares hSync hRun
      have hSyncedCurrent : synced.last_timestamp = synced.current_timestamp :=
        global_sync_current_timestamp (caches market) synced
          (AccrualDomain.of_poolInv (hInv market) (hRates market))
          hClock hSync
      have hRawEq := seize_commit_raw_eq_snapshot
        synced snapshot hSyncedCurrent hSnapshot
      have hStored' := StoredProductionPoolCacheMarketsSlots.after_pool_state_write
        pool keys caches
        (Function.update caches market (seizeCache synced snapshot))
        market before afterWrite (rawStateOfSnapshot snapshot)
        hStored hKeys
        (by intro other hOther; simp only [Function.update_of_ne hOther])
        (by simpa only [Function.update_self] using hRawEq)
        hWrite
      have hBooks' := hBooks.update market (seizeCache synced snapshot)
        (Function.update (books market) account
          (match entry.side with
           | .Deposit => (0, (books market account).2)
           | .Borrow => ((books market account).1, 0))) hStepBooks
      have hInv' : ∀ m, PoolInv
          (Function.update caches market (seizeCache synced snapshot) m) := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa using hStepInv
        · simpa only [Function.update_of_ne hm] using hInv m
      have hValue' : ∀ m, ValueCeil
          (Function.update caches market (seizeCache synced snapshot) m) := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa using hStepValue
        · simpa only [Function.update_of_ne hm] using hValue m
      have hParams : synced.params = (caches market).params :=
        (global_sync_preserves_poolInv_and_params (caches market) synced
          (hInv market) (hRates market) hSync).2
      have hRates' : ∀ m,
          PoolAeneas.RatesProofs.ValidRateModel
            (Function.update caches market (seizeCache synced snapshot) m).params := by
        intro m
        by_cases hm : m = market
        · subst m
          simpa [seizeCache, hParams] using hRates market
        · simpa only [Function.update_of_ne hm] using hRates m
      exact ih hStored' hBooks' hInv' hRates' hValue'

/-- Removing the selected controller maps after the seizure batch leaves all
committed pool state slots untouched. -/
theorem StoredProductionPoolCacheMarketsSlots.after_bad_debt_cleanup
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (env afterPool next : EnvState)
    (caches : Fin markets → market_cache.Cache)
    (hPool : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterPool.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hBatch : commitProductionBadDebtPoolBatch scope.pool writes env = ok afterPool)
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store caches := by
  unfold commitProductionBadDebtCleanup at hCommit
  rw [hBatch, bind_ok] at hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  intro market
  have hSupplyFrame := rawSupplyWrite_store_frame hSupply
    (⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys market)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtFrame := rawDebtWrite_store_frame hDebt
    (⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys market)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h).symm)
  simpa only [rawPoolOfStore, hDebtFrame, hSupplyFrame]
    using hPool market

/-- Source-ordered bad-debt seizure and controller cleanup preserve exact
reconciliation, both footprint-independent storage relations, market cash,
and SAC balances. Both sides of the selected account's book finish at zero. -/
theorem production_bad_debt_cleanup_slot_accounted
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) (account : Fin accounts)
    (steps : List (Fin markets × types.shared.AccountPositionType))
    (writes : List (ProductionMarketKey × types.pool.PoolStateRaw))
    (caches finalCaches : Fin markets → market_cache.Cache)
    (books finalBooks : Fin markets → AccountShareBook accounts)
    (env afterPool next : EnvState) (tokenId : Auth.ContractId)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (trace : ProductionBadDebtTrace scope.pool keys account steps writes
      caches books env finalCaches finalBooks afterPool)
    (hCommit : commitProductionBadDebtCleanup scope writes env = ok next)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hSelected : ids account = scope.account)
    (hControllerSlots : StoredMarketsRawSlots scope.controller keys ids
      env.state.store books)
    (hSupplyStore : rawSupplyOfStore env.state.store scope.controller
      scope.account = ok supply)
    (hDebtStore : rawDebtOfStore env.state.store scope.controller
      scope.account = ok debt)
    (hTraceOrder : badDebtTraceRawSides keys steps = badDebtRawSides supply debt)
    (hPoolSlots : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hBooks : MarketsReconcile caches books)
    (hInv : ∀ market, PoolInv (caches market))
    (hRates : ∀ market,
      PoolAeneas.RatesProofs.ValidRateModel (caches market).params)
    (hValue : ∀ market, ValueCeil (caches market)) :
    MarketsReconcile finalCaches finalBooks ∧
    StoredMarketsRawSlots scope.controller keys ids next.state.store finalBooks ∧
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store finalCaches ∧
    (∀ market, finalBooks market account = (0, 0)) ∧
    (∀ market, (finalCaches market).cash = (caches market).cash) ∧
    (∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner) := by
  obtain ⟨hControllerFinal, hComplete⟩ :=
    trace.preserves_controller_slot_book_after_cleanup
      scope keys ids account steps writes caches finalCaches books finalBooks
      env afterPool next supply debt hControllerSlots hSupplyStore
      hDebtStore hTraceOrder hKeys hIds hSelected hContracts hCommit
  have hPoolAfter := trace.preserves_pool_slots hKeys hPoolSlots
    hBooks hInv hRates hValue
  have hBatch := trace.commits_batch
  have hPoolFinal := StoredProductionPoolCacheMarketsSlots.after_bad_debt_cleanup
    scope keys writes env afterPool next finalCaches hPoolAfter
    hContracts hBatch hCommit
  have hAccounted := trace.preserves_accounting hBooks hInv hRates hValue
  refine ⟨hAccounted.1, hControllerFinal, hPoolFinal,
    hComplete, hAccounted.2.2.2, ?_⟩
  unfold commitProductionBadDebtCleanup at hCommit
  rw [hBatch, bind_ok] at hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  intro owner
  rw [storageRemoveOn_preserves_sacBal hTokenController hDebt owner,
    storageRemoveOn_preserves_sacBal hTokenController hSupply owner]
  exact bad_debt_pool_batch_preserves_sac_balances
    scope.pool tokenId writes env afterPool hTokenPool hBatch owner

/-- In transfer liquidation, the preliminary repayment pool write cannot
change controller positions. The final pool/controller commit then updates
only the debtor's two maps in the complete persistent-slot book. -/
theorem StoredMarketsRawSlots.after_transfer_liquidation_same_market_commit
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books nextBooks : Fin markets → AccountShareBook accounts)
    (account : Fin accounts) (key : ProductionMarketKey)
    (env next : EnvState)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (hStored : StoredMarketsRawSlots scope.controller keys ids
      env.state.store books)
    (hContracts : scope.controller ≠ scope.pool)
    (hIds : Function.Injective ids)
    (hAccount : ids account = scope.account)
    (hOtherBooks : ∀ market other, other ≠ account →
      nextBooks market other = books market other)
    (hSelectedBooks : ∀ market, nextBooks market account =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt debtorDebt)))
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hCommit : commitProductionTransferLiquidationSameMarket scope key env
      repayState seizeState debtorSupply debtorDebt = ok next) :
    StoredMarketsRawSlots scope.controller keys ids
      next.state.store nextBooks := by
  unfold commitProductionTransferLiquidationSameMarket at hCommit
  obtain ⟨afterRepay, hRepay, hFinal⟩ := result_bind_ok hCommit
  have hAfterRepay := StoredMarketsRawSlots.after_pool_state_write
    scope.controller scope.pool keys ids books key repayState
    hStored hContracts hRepay
  exact StoredMarketsRawSlots.after_production_commit
    scope keys ids books nextBooks account key afterRepay next
    debtorSupply debtorDebt seizeState hAfterRepay hContracts hIds
    hAccount hOtherBooks hSelectedBooks hSupplyReadable hDebtReadable hFinal

/-- The final seizure write in a same-market transfer liquidation supersedes
the preliminary repayment write in that market's persistent pool slot. -/
theorem StoredProductionPoolCacheMarketsSlots.after_transfer_liquidation_same_market_commit
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches nextCaches : Fin markets → market_cache.Cache)
    (market : Fin markets) (key : ProductionMarketKey)
    (env next : EnvState)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hOtherCaches : ∀ other, other ≠ market →
      nextCaches other = caches other)
    (hSelectedCache : rawStateOfCache (nextCaches market) = seizeState)
    (hCommit : commitProductionTransferLiquidationSameMarket scope key env
      repayState seizeState debtorSupply debtorDebt = ok next) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store nextCaches := by
  unfold commitProductionTransferLiquidationSameMarket at hCommit
  obtain ⟨afterRepay, hRepay, hFinal⟩ := result_bind_ok hCommit
  let repaidCaches := Function.update caches market
    (cacheFromStoredRaw (caches market)
      (caches market).current_timestamp repayState)
  have hAfterRepay : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterRepay.state.store repaidCaches := by
    apply StoredProductionPoolCacheMarketsSlots.after_pool_state_write
      scope.pool keys caches repaidCaches market env afterRepay repayState
      hStored hKeys
    · intro other hOther
      simp only [repaidCaches, Function.update_of_ne hOther]
    · simp only [repaidCaches, Function.update_self]
      exact cacheFromStoredRaw_projects _ _ _
    · simpa only [hKey] using hRepay
  exact StoredProductionPoolCacheMarketsSlots.after_production_commit
    scope keys repaidCaches nextCaches market key afterRepay next
    debtorSupply debtorDebt seizeState hAfterRepay hContracts hKeys hKey
    (by intro other hOther
        rw [hOtherCaches other hOther]
        simp only [repaidCaches, Function.update_of_ne hOther])
    hSelectedCache hFinal

/-- Credit liquidation's two pool writes and three controller map writes
leave every account other than the debtor and receiver untouched in the
complete raw-slot book. -/
theorem accountSharesOfStore_after_credit_liquidation_other
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey collateralKey : ProductionMarketKey)
    (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (other : Std.U64) (positionKey : RuntimeVal)
    (hContracts : scope.controller ≠ scope.pool)
    (hOtherDebtor : other ≠ scope.account)
    (hOtherReceiver : other ≠ receiver)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    accountSharesOfStore next.state.store scope.controller
      positionKey other =
      accountSharesOfStore env.state.store scope.controller
        positionKey other := by
  unfold commitProductionCreditLiquidation at hCommit
  obtain ⟨afterDebtPool, hDebtPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterCollateralPool, hCollateralPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ := result_bind_ok hCommit
  let supplySlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨scope.controller, .persistent, rawSupplyCodec.encodeKey other⟩
  let debtSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨scope.controller, .persistent, rawDebtCodec.encodeKey other⟩
  have hPoolSupply : afterCollateralPool.state.store supplySlot =
      env.state.store supplySlot :=
    (storageSetOn_preserves_other_slots hCollateralPool supplySlot (by
      intro h; exact hContracts (congrArg Storage.Slot.contract h))).trans
    (storageSetOn_preserves_other_slots hDebtPool supplySlot (by
      intro h; exact hContracts (congrArg Storage.Slot.contract h)))
  have hPoolDebt : afterCollateralPool.state.store debtSlot =
      env.state.store debtSlot :=
    (storageSetOn_preserves_other_slots hCollateralPool debtSlot (by
      intro h; exact hContracts (congrArg Storage.Slot.contract h))).trans
    (storageSetOn_preserves_other_slots hDebtPool debtSlot (by
      intro h; exact hContracts (congrArg Storage.Slot.contract h)))
  have hSupplyDebtor := rawSupplyWrite_store_frame hDebtorSupply
    supplySlot (by
      intro h
      exact hOtherDebtor (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hDebtDebtor := rawDebtWrite_store_frame hDebtorDebt
    debtSlot (by
      intro h
      exact hOtherDebtor (rawDebtCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hSupplyReceiver := rawSupplyWrite_store_frame hReceiverSupply
    supplySlot (by
      intro h
      exact hOtherReceiver (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hSupplyDebt := rawDebtWrite_store_frame hDebtorDebt
    supplySlot (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [supplySlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey.1)
  have hDebtSupply := rawSupplyWrite_store_frame hDebtorSupply
    debtSlot (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hDebtReceiver := rawSupplyWrite_store_frame hReceiverSupply
    debtSlot (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hSupplyFinal : next.state.store supplySlot = env.state.store supplySlot :=
    (hSupplyReceiver.trans (hSupplyDebt.trans hSupplyDebtor)).trans hPoolSupply
  have hDebtFinal : next.state.store debtSlot = env.state.store debtSlot :=
    (hDebtReceiver.trans (hDebtDebtor.trans hDebtSupply)).trans hPoolDebt
  simpa only [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
    supplySlot, debtSlot, hSupplyFinal, hDebtFinal]

/-- Credit liquidation persists debt repayment and collateral seizure in
order. In the same market the collateral state supersedes the repayment
state; in distinct markets both final raw slots remain represented. -/
theorem StoredProductionPoolCacheMarketsSlots.after_credit_liquidation_commit
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache)
    (debtMarket collateralMarket : Fin markets)
    (receiver : Std.U64) (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hCommit : commitProductionCreditLiquidation scope receiver
      (keys debtMarket) (keys collateralMarket) env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    let repaidCaches := Function.update caches debtMarket
      (cacheFromStoredRaw (caches debtMarket)
        (caches debtMarket).current_timestamp debtState)
    let finalCaches := Function.update repaidCaches collateralMarket
      (cacheFromStoredRaw (repaidCaches collateralMarket)
        (repaidCaches collateralMarket).current_timestamp collateralState)
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store finalCaches := by
  unfold commitProductionCreditLiquidation at hCommit
  obtain ⟨afterDebtPool, hDebtPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterCollateralPool, hCollateralPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ := result_bind_ok hCommit
  let repaidCaches := Function.update caches debtMarket
    (cacheFromStoredRaw (caches debtMarket)
      (caches debtMarket).current_timestamp debtState)
  let finalCaches := Function.update repaidCaches collateralMarket
    (cacheFromStoredRaw (repaidCaches collateralMarket)
      (repaidCaches collateralMarket).current_timestamp collateralState)
  have hRepaid : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterDebtPool.state.store repaidCaches := by
    apply StoredProductionPoolCacheMarketsSlots.after_pool_state_write
      scope.pool keys caches repaidCaches debtMarket env afterDebtPool
      debtState hStored hKeys
    · intro other hOther
      simp only [repaidCaches, Function.update_of_ne hOther]
    · simp only [repaidCaches, Function.update_self]
      exact cacheFromStoredRaw_projects _ _ _
    · exact hDebtPool
  have hCollateral : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterCollateralPool.state.store finalCaches := by
    apply StoredProductionPoolCacheMarketsSlots.after_pool_state_write
      scope.pool keys repaidCaches finalCaches collateralMarket
      afterDebtPool afterCollateralPool collateralState hRepaid hKeys
    · intro other hOther
      simp only [finalCaches, Function.update_of_ne hOther]
    · simp only [finalCaches, Function.update_self]
      exact cacheFromStoredRaw_projects _ _ _
    · exact hCollateralPool
  change StoredProductionPoolCacheMarketsSlots scope.pool keys
    next.state.store finalCaches
  intro market
  let poolSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys market)⟩
  have hDebtorSupplyFrame := rawSupplyWrite_store_frame hDebtorSupply
    poolSlot (by
      intro h
      exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtorDebtFrame := rawDebtWrite_store_frame hDebtorDebt
    poolSlot (by
      intro h
      exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hReceiverSupplyFrame := rawSupplyWrite_store_frame hReceiverSupply
    poolSlot (by
      intro h
      exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolFrame : next.state.store poolSlot =
      afterCollateralPool.state.store poolSlot :=
    (hReceiverSupplyFrame.trans hDebtorDebtFrame).trans hDebtorSupplyFrame
  simpa only [rawPoolOfStore, poolSlot, hPoolFrame]
    using hCollateral market

/-- Credit liquidation updates the receiver's supply map but leaves the
receiver's debt map byte-for-byte unchanged in persistent storage. -/
theorem rawDebtOfStore_after_credit_liquidation_receiver
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey collateralKey : ProductionMarketKey)
    (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : receiver ≠ scope.account)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    rawDebtOfStore next.state.store scope.controller receiver =
      rawDebtOfStore env.state.store scope.controller receiver := by
  unfold commitProductionCreditLiquidation at hCommit
  obtain ⟨afterDebtPool, hDebtPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterCollateralPool, hCollateralPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ := result_bind_ok hCommit
  let debtSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨scope.controller, .persistent, rawDebtCodec.encodeKey receiver⟩
  have hPoolFrame : afterCollateralPool.state.store debtSlot =
      env.state.store debtSlot :=
    (storageSetOn_preserves_other_slots hCollateralPool debtSlot (by
      intro h; exact hContracts (congrArg Storage.Slot.contract h))).trans
    (storageSetOn_preserves_other_slots hDebtPool debtSlot (by
      intro h; exact hContracts (congrArg Storage.Slot.contract h)))
  have hDebtorSupplyFrame := rawSupplyWrite_store_frame hDebtorSupply
    debtSlot (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hDebtorDebtFrame := rawDebtWrite_store_frame hDebtorDebt
    debtSlot (by
      intro h
      exact hAccounts (rawDebtCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hReceiverSupplyFrame := rawSupplyWrite_store_frame hReceiverSupply
    debtSlot (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey)
  have hSlotEq : next.state.store debtSlot = env.state.store debtSlot :=
    (hReceiverSupplyFrame.trans
      (hDebtorDebtFrame.trans hDebtorSupplyFrame)).trans hPoolFrame
  simpa only [rawDebtOfStore, debtSlot, hSlotEq]

/-- Separate the two supply reads from the credit-mode collateral readback. -/
private theorem readProductionCreditCollateral_side_reads
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey) (env : EnvState)
    (debtorSupply receiverSupply : RawSupplyMap)
    (state : types.pool.PoolStateRaw)
    (hRead : readProductionCreditCollateral scope receiver key env =
      ok (debtorSupply, receiverSupply, state)) :
    readRawSupply env scope.controller scope.account = ok debtorSupply ∧
    readRawSupply env scope.controller receiver = ok receiverSupply := by
  unfold readProductionCreditCollateral at hRead
  obtain ⟨observedDebtor, hDebtor, hRead⟩ := result_bind_ok hRead
  obtain ⟨observedReceiver, hReceiver, hRead⟩ := result_bind_ok hRead
  obtain ⟨observedMarket, _, hRead⟩ := result_bind_ok hRead
  cases observedMarket with
  | none => simp [Result.fail_eq_vis] at hRead
  | some market =>
    simp only [ok.injEq, Prod.mk.injEq] at hRead
    obtain ⟨rfl, rfl, _⟩ := hRead
    exact ⟨hDebtor, hReceiver⟩

/-- Every market entry of the debtor's controller book is the projection of
the two raw maps committed by credit liquidation. -/
theorem accountSharesOfStore_after_credit_liquidation_debtor
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey collateralKey : ProductionMarketKey)
    (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (positionKey : RuntimeVal)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiver)
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    accountSharesOfStore next.state.store scope.controller
      positionKey scope.account =
      ok (projectedShare positionKey (projectRawSupply debtorSupply),
        projectedShare positionKey (projectRawDebt debtorDebt)) := by
  have hRead := readProductionCreditLiquidation_after_commit scope receiver
    debtKey collateralKey hContracts hAccounts hCommit
  have hSupplyRead := (readProductionCreditCollateral_side_reads scope
    receiver collateralKey next debtorSupply receiverSupply collateralState
    hRead.1).1
  have hSupplyStore : rawSupplyOfStore next.state.store scope.controller
      scope.account = ok debtorSupply :=
    (readRawSupply_eq_store_of_readable next scope.controller scope.account
      hSupplyReadable).symm.trans hSupplyRead
  have hDebtStore : rawDebtOfStore next.state.store scope.controller
      scope.account = ok debtorDebt :=
    (readRawDebt_eq_store_of_readable next scope.controller scope.account
      hDebtReadable).symm.trans hRead.2
  simp only [accountSharesOfStore, hSupplyStore, hDebtStore, bind_ok]

/-- The receiver gains the committed supply map and retains its previous
debt map in every market, including when both liquidation legs share one pool. -/
theorem accountSharesOfStore_after_credit_liquidation_receiver
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey collateralKey : ProductionMarketKey)
    (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (receiverDebt : RawDebtMap)
    (positionKey : RuntimeVal)
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiver)
    (hReceiverDebt : rawDebtOfStore env.state.store scope.controller
      receiver = ok receiverDebt)
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readWrite)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    accountSharesOfStore next.state.store scope.controller
      positionKey receiver =
      ok (projectedShare positionKey (projectRawSupply receiverSupply),
        projectedShare positionKey (projectRawDebt receiverDebt)) := by
  have hRead := readProductionCreditLiquidation_after_commit scope receiver
    debtKey collateralKey hContracts hAccounts hCommit
  have hSupplyRead := (readProductionCreditCollateral_side_reads scope
    receiver collateralKey next debtorSupply receiverSupply collateralState
    hRead.1).2
  have hSupplyStore : rawSupplyOfStore next.state.store scope.controller
      receiver = ok receiverSupply :=
    (readRawSupply_eq_store_of_readable next scope.controller receiver
      hSupplyReadable).symm.trans hSupplyRead
  have hDebtStore : rawDebtOfStore next.state.store scope.controller
      receiver = ok receiverDebt := by
    rw [rawDebtOfStore_after_credit_liquidation_receiver scope receiver
      debtKey collateralKey env next debtState collateralState
      debtorSupply debtorDebt receiverSupply hContracts hAccounts.symm
      hCommit]
    exact hReceiverDebt
  simp only [accountSharesOfStore, hSupplyStore, hDebtStore, bind_ok]

/-- Credit liquidation preserves the complete controller book in raw
persistent slots: debtor supply/debt are replaced, receiver supply is replaced,
receiver debt is retained, and all other accounts keep both maps. -/
theorem StoredMarketsRawSlots.after_credit_liquidation_commit
    {markets accounts : Nat} (scope : SettlementScope)
    (receiver : Std.U64)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books nextBooks : Fin markets → AccountShareBook accounts)
    (debtor receiverAccount : Fin accounts)
    (debtKey collateralKey : ProductionMarketKey)
    (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (receiverDebt : RawDebtMap)
    (hStored : StoredMarketsRawSlots scope.controller keys ids
      env.state.store books)
    (hContracts : scope.controller ≠ scope.pool)
    (hIds : Function.Injective ids)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiverAccount = receiver)
    (hAccounts : scope.account ≠ receiver)
    (hReceiverDebt : rawDebtOfStore env.state.store scope.controller
      receiver = ok receiverDebt)
    (hOtherBooks : ∀ market other, other ≠ debtor →
      other ≠ receiverAccount →
      nextBooks market other = books market other)
    (hDebtorBooks : ∀ market, nextBooks market debtor =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt debtorDebt)))
    (hReceiverBooks : ∀ market, nextBooks market receiverAccount =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply receiverSupply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt receiverDebt)))
    (hDebtorSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtorDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hReceiverSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readWrite)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    StoredMarketsRawSlots scope.controller keys ids
      next.state.store nextBooks := by
  intro market other
  by_cases hDebtor : other = debtor
  · subst other
    rw [hDebtorId]
    exact (accountSharesOfStore_after_credit_liquidation_debtor
      scope receiver debtKey collateralKey env next debtState
      collateralState debtorSupply debtorDebt receiverSupply
      (productionPositionKey (keys market)) hContracts hAccounts
      hDebtorSupplyReadable hDebtorDebtReadable hCommit).trans
      (congrArg ok (hDebtorBooks market).symm)
  by_cases hReceiver : other = receiverAccount
  · subst other
    rw [hReceiverId]
    exact (accountSharesOfStore_after_credit_liquidation_receiver
      scope receiver debtKey collateralKey env next debtState
      collateralState debtorSupply debtorDebt receiverSupply receiverDebt
      (productionPositionKey (keys market)) hContracts hAccounts
      hReceiverDebt hReceiverSupplyReadable hCommit).trans
      (congrArg ok (hReceiverBooks market).symm)
  have hOtherDebtor : ids other ≠ scope.account := by
    intro hEq
    exact hDebtor (hIds (hEq.trans hDebtorId.symm))
  have hOtherReceiver : ids other ≠ receiver := by
    intro hEq
    exact hReceiver (hIds (hEq.trans hReceiverId.symm))
  exact (accountSharesOfStore_after_credit_liquidation_other
    scope receiver debtKey collateralKey env next debtState collateralState
    debtorSupply debtorDebt receiverSupply (ids other)
    (productionPositionKey (keys market)) hContracts hOtherDebtor
    hOtherReceiver hCommit).trans
    ((hStored market other).trans
      (congrArg ok (hOtherBooks market other hDebtor hReceiver).symm))

/-- Replacing the two liquidation participants' raw maps at one market gives
the corresponding global two-account book update, including unchanged
positions for those same accounts in every other market. -/
theorem credit_replacement_next_books_match_maps
    {markets accounts : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (books : Fin markets → AccountShareBook accounts)
    (market : Fin markets) (debtor receiver : Fin accounts)
    (oldDebtorSupply oldReceiverSupply : RawSupplyMap)
    (oldDebtorDebt receiverDebt : RawDebtMap)
    (newDebtorSupply newReceiverSupply : RawSupplyPosition)
    (newDebtorDebt : RawDebtPosition)
    (debtorShares receiverShares : Int × Int)
    (hKeys : Function.Injective keys) (hAccounts : debtor ≠ receiver)
    (hOldDebtor : ∀ other, books other debtor =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply oldDebtorSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt oldDebtorDebt)))
    (hOldReceiver : ∀ other, books other receiver =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply oldReceiverSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt receiverDebt)))
    (hDebtorShares : debtorShares =
      (newDebtorSupply.scaledAmount.val, newDebtorDebt.scaledAmount.val))
    (hReceiverShares : receiverShares =
      (newReceiverSupply.scaledAmount.val, (books market receiver).2)) :
    let nextBooks := Function.update books market
      (Function.update (Function.update (books market) debtor debtorShares)
        receiver receiverShares)
    (∀ other, nextBooks other debtor =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply (replaceRawSupply
          (productionPositionKey (keys market)) newDebtorSupply
          oldDebtorSupply)),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt (replaceRawDebt
          (productionPositionKey (keys market)) newDebtorDebt
          oldDebtorDebt)))) ∧
    (∀ other, nextBooks other receiver =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply (replaceRawSupply
          (productionPositionKey (keys market)) newReceiverSupply
          oldReceiverSupply)),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt receiverDebt))) := by
  dsimp only
  constructor
  · intro other
    by_cases hSame : other = market
    · subst other
      simp only [Function.update_self,
        Function.update_of_ne hAccounts, hDebtorShares]
      exact Prod.ext
        (projectedShare_rawSupply_replaced _ newDebtorSupply
          oldDebtorSupply).symm
        (projectedShare_rawDebt_replaced _ newDebtorDebt
          oldDebtorDebt).symm
    · have hDifferent : productionPositionKey (keys other) ≠
          productionPositionKey (keys market) := by
        intro heq
        exact hSame (hKeys (productionPositionKey_injective heq))
      have hSupply : projectedShare (productionPositionKey (keys other))
          (projectRawSupply (replaceRawSupply
            (productionPositionKey (keys market)) newDebtorSupply
            oldDebtorSupply)) =
          projectedShare (productionPositionKey (keys other))
            (projectRawSupply oldDebtorSupply) := by
        rw [projectRawSupply_replace]
        simp [projectedShare, lookup_other_after_replace, hDifferent]
      have hDebt : projectedShare (productionPositionKey (keys other))
          (projectRawDebt (replaceRawDebt
            (productionPositionKey (keys market)) newDebtorDebt
            oldDebtorDebt)) =
          projectedShare (productionPositionKey (keys other))
            (projectRawDebt oldDebtorDebt) := by
        rw [projectRawDebt_replace]
        simp [projectedShare, lookup_other_after_replace, hDifferent]
      simpa only [Function.update_of_ne hSame, hSupply, hDebt]
        using hOldDebtor other
  · intro other
    by_cases hSame : other = market
    · subst other
      simp only [Function.update_self, hReceiverShares]
      have hReceiverDebtAt : (books market receiver).2 =
          projectedShare (productionPositionKey (keys market))
            (projectRawDebt receiverDebt) :=
        congrArg Prod.snd (hOldReceiver market)
      exact Prod.ext
        (projectedShare_rawSupply_replaced _ newReceiverSupply
          oldReceiverSupply).symm
        hReceiverDebtAt
    · have hDifferent : productionPositionKey (keys other) ≠
          productionPositionKey (keys market) := by
        intro heq
        exact hSame (hKeys (productionPositionKey_injective heq))
      have hSupply : projectedShare (productionPositionKey (keys other))
          (projectRawSupply (replaceRawSupply
            (productionPositionKey (keys market)) newReceiverSupply
            oldReceiverSupply)) =
          projectedShare (productionPositionKey (keys other))
            (projectRawSupply oldReceiverSupply) := by
        rw [projectRawSupply_replace]
        simp [projectedShare, lookup_other_after_replace, hDifferent]
      simpa only [Function.update_of_ne hSame, hSupply]
        using hOldReceiver other

/-- The final transfer-mode storage writes do not move SAC balances. Any
token transfer belongs to the preceding pool repayment or withdrawal leg. -/
theorem commitProductionTransferLiquidationSameMarket_preserves_sacBal
    (scope : SettlementScope) (key : ProductionMarketKey)
    (env next : EnvState)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (tokenId : Auth.ContractId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hCommit : commitProductionTransferLiquidationSameMarket scope key env
      repayState seizeState debtorSupply debtorDebt = ok next) :
    ∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  unfold commitProductionTransferLiquidationSameMarket at hCommit
  obtain ⟨afterRepay, hRepay, hFinal⟩ := result_bind_ok hCommit
  intro owner
  rw [commitProductionSettlement_preserves_sacBal scope key afterRepay
    next debtorSupply debtorDebt seizeState tokenId hTokenPool
    hTokenController hFinal owner,
    storageSetOn_preserves_sacBal hTokenPool hRepay owner]

/-- Credit-mode debt and collateral pool-state writes and all three
controller-map writes preserve each SAC balance at the finalization gate. -/
theorem commitProductionCreditLiquidation_preserves_sacBal
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey collateralKey : ProductionMarketKey)
    (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (tokenId : Auth.ContractId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    ∀ owner, sacBalOf tokenId next.state.store owner =
      sacBalOf tokenId env.state.store owner := by
  unfold commitProductionCreditLiquidation at hCommit
  obtain ⟨afterDebtPool, hDebtPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterCollateralPool, hCollateralPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ := result_bind_ok hCommit
  intro owner
  rw [writeRawSupply_preserves_sacBal afterDebtorDebt next scope.controller
      tokenId receiver receiverSupply hTokenController hReceiverSupply owner,
    writeRawDebt_preserves_sacBal afterDebtorSupply afterDebtorDebt
      scope.controller tokenId scope.account debtorDebt hTokenController
      hDebtorDebt owner,
    writeRawSupply_preserves_sacBal afterCollateralPool afterDebtorSupply
      scope.controller tokenId scope.account debtorSupply hTokenController
      hDebtorSupply owner,
    storageSetOn_preserves_sacBal hTokenPool hCollateralPool owner,
    storageSetOn_preserves_sacBal hTokenPool hDebtPool owner]

/-- Share reconciliation depends only on the financial fields persisted in
the pool's raw state. A cache reconstructed on a later call therefore carries
the same reconciliation proof as the extracted final cache. -/
theorem SharesReconcile.of_rawStateOfCache_eq
    {accounts : Nat} (source stored : market_cache.Cache)
    (book : AccountShareBook accounts)
    (hRaw : rawStateOfCache source = rawStateOfCache stored)
    (hSource : SharesReconcile source book) :
    SharesReconcile stored book := by
  have hSupplied : source.supplied = stored.supplied := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.supplied hRaw
  have hBorrowed : source.borrowed = stored.borrowed := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.borrowed hRaw
  have hRevenue : source.revenue = stored.revenue := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.revenue hRaw
  constructor
  · simpa only [← hSupplied, ← hRevenue] using hSource.supply
  · simpa only [← hBorrowed] using hSource.debt
  · exact hSource.nonnegative

/-- The pool share, cash and index bounds are likewise properties of the
stored raw financial fields, independent of the cache's load timestamp. -/
theorem PoolInv.of_rawStateOfCache_eq
    (source stored : market_cache.Cache)
    (hRaw : rawStateOfCache source = rawStateOfCache stored)
    (hSource : PoolInv source) : PoolInv stored := by
  have hSupplied : source.supplied = stored.supplied := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.supplied hRaw
  have hBorrowed : source.borrowed = stored.borrowed := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.borrowed hRaw
  have hRevenue : source.revenue = stored.revenue := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.revenue hRaw
  have hCash : source.cash = stored.cash := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.cash hRaw
  have hSupplyIndex : source.supply_index = stored.supply_index := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.supply_index hRaw
  have hBorrowIndex : source.borrow_index = stored.borrow_index := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.borrow_index hRaw
  exact ⟨by simpa only [SharesInv, ← hRevenue, ← hSupplied,
        ← hBorrowed] using hSource.shares,
    by simpa only [← hCash] using hSource.cash,
    by simpa only [← hSupplyIndex] using hSource.si_lo,
    by simpa only [← hSupplyIndex] using hSource.si_hi,
    by simpa only [← hBorrowIndex] using hSource.bi_lo,
    by simpa only [← hBorrowIndex] using hSource.bi_hi⟩

theorem ValueCeil.of_rawStateOfCache_eq
    (source stored : market_cache.Cache)
    (hRaw : rawStateOfCache source = rawStateOfCache stored)
    (hSource : ValueCeil source) : ValueCeil stored := by
  have hSupplied : source.supplied = stored.supplied := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.supplied hRaw
  have hBorrowed : source.borrowed = stored.borrowed := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.borrowed hRaw
  have hSupplyIndex : source.supply_index = stored.supply_index := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.supply_index hRaw
  have hBorrowIndex : source.borrow_index = stored.borrow_index := by
    simpa only [rawStateOfCache] using
      congrArg types.pool.PoolStateRaw.borrow_index hRaw
  exact ⟨by simpa only [ValueCeil, ← hSupplied, ← hSupplyIndex]
      using hSource.1,
    by simpa only [ValueCeil, ← hBorrowed, ← hBorrowIndex]
      using hSource.2⟩

/-- In a same-market credit liquidation, the second pool write is the state
observed by the next call. The intermediate repayment write does not survive
in that market's final persistent slot. -/
theorem StoredProductionPoolCacheMarketsSlots.after_credit_liquidation_same_market_commit
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache)
    (market : Fin markets) (receiver : Std.U64)
    (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (finalCache : market_cache.Cache)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hFinalRaw : rawStateOfCache finalCache = collateralState)
    (hCommit : commitProductionCreditLiquidation scope receiver
      (keys market) (keys market) env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store (Function.update caches market finalCache) := by
  have hBase := StoredProductionPoolCacheMarketsSlots.after_credit_liquidation_commit
    scope keys caches market market receiver env next debtState collateralState
    debtorSupply debtorDebt receiverSupply hStored hContracts hKeys hCommit
  intro other
  by_cases hSame : other = market
  · subst other
    have hSelected := hBase market
    simpa only [Function.update_self, cacheFromStoredRaw_projects,
      hFinalRaw] using hSelected
  · have hOther := hBase other
    simpa only [Function.update_of_ne hSame] using hOther

/-- A successful same-market credit liquidation finalizer preserves the
global slot invariant when the extracted pool leg supplies its local
reconciliation and bounds, and the two account maps match its final book.
Only the touched controller slots need host read permission. -/
theorem ProductionNetSettlementSlotInvariant.after_credit_liquidation_same_market_commit
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (debtor receiverAccount : Fin accounts)
    (receiver : Std.U64) (next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (receiverDebt : RawDebtMap)
    (finalCache : market_cache.Cache)
    (finalBook : AccountShareBook accounts)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiverAccount = receiver)
    (hAccounts : scope.account ≠ receiver)
    (hReceiverDebt : rawDebtOfStore before.env.state.store
      scope.controller receiver = ok receiverDebt)
    (hLocal : SharesReconcile finalCache finalBook)
    (hFinalInv : PoolInv finalCache)
    (hFinalValue : ValueCeil finalCache)
    (hFinalParams : finalCache.params = (before.caches market).params)
    (hFinalRaw : rawStateOfCache finalCache = collateralState)
    (hOtherBook : ∀ other, other ≠ debtor → other ≠ receiverAccount →
      finalBook other = before.books market other)
    (hDebtorBook : ∀ other,
      (Function.update before.books market finalBook) other debtor =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply debtorSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt debtorDebt)))
    (hReceiverBook : ∀ other,
      (Function.update before.books market finalBook) other receiverAccount =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply receiverSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt receiverDebt)))
    (hDebtorSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtorDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hReceiverSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readWrite)
    (hCommit : commitProductionCreditLiquidation scope receiver
      (keys market) (keys market) before.env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    ProductionNetSettlementSlotInvariant scope keys ids
      ⟨Function.update before.caches market finalCache,
       Function.update before.books market finalBook, next⟩ := by
  have hOtherBooks : ∀ m other, other ≠ debtor →
      other ≠ receiverAccount →
      (Function.update before.books market finalBook) m other =
        before.books m other := by
    intro m other hDebtor hReceiver
    by_cases hSame : m = market
    · subst m
      simpa only [Function.update_self] using
        hOtherBook other hDebtor hReceiver
    · simp only [Function.update_of_ne hSame]
  have hController := StoredMarketsRawSlots.after_credit_liquidation_commit
    scope receiver keys ids before.books
    (Function.update before.books market finalBook) debtor receiverAccount
    (keys market) (keys market) before.env next debtState collateralState
    debtorSupply debtorDebt receiverSupply receiverDebt hBefore.controller
    hContracts hIds hDebtorId hReceiverId hAccounts hReceiverDebt
    hOtherBooks hDebtorBook hReceiverBook hDebtorSupplyReadable
    hDebtorDebtReadable hReceiverSupplyReadable hCommit
  have hPool := StoredProductionPoolCacheMarketsSlots.after_credit_liquidation_same_market_commit
    scope keys before.caches market receiver before.env next debtState
    collateralState debtorSupply debtorDebt receiverSupply finalCache
    hBefore.pool hContracts hKeys hFinalRaw hCommit
  constructor
  · exact hBefore.reconcile.update market finalCache finalBook hLocal
  · exact hController
  · exact hPool
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self] using hFinalInv
    · simpa only [Function.update_of_ne hSame] using hBefore.inv other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self, hFinalParams] using
        hBefore.rates market
    · simpa only [Function.update_of_ne hSame] using
        hBefore.rates other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self] using hFinalValue
    · simpa only [Function.update_of_ne hSame] using hBefore.ceil other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self, hFinalParams] using
        hBefore.decimals market
    · simpa only [Function.update_of_ne hSame] using
        hBefore.decimals other

/-- Any state satisfying the complete persistent-slot invariant can be read
by a fresh transaction with permission for just one pool slot and one
account's two position slots. This applies after credit liquidation as well
as after settlement or index updates. -/
theorem ProductionNetSettlementSlotInvariant.next_call_reads
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (state : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hInv : ProductionNetSettlementSlotInvariant scope keys
      allAccountIds state)
    (hStore : nextCall.state.store = state.env.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (state.caches market) (state.caches market).current_timestamp =
      ok (some (state.caches market)) ∧
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (state.books market i) := by
  have hController : StoredMarketsRawSlots scope.controller keys
      allAccountIds nextCall.state.store state.books := by
    simpa only [hStore] using hInv.controller
  have hPool : StoredProductionPoolCacheMarketsSlots scope.pool keys
      nextCall.state.store state.caches := by
    simpa only [hStore] using hInv.pool
  exact ⟨StoredProductionPoolCacheMarketsSlots.selected_load
      scope.pool keys nextCall state.caches market hPool hNextPool,
    StoredMarketsRawSlots.selected_read scope.controller keys nextCall
      state.books market id hController hNextSupply hNextDebt⟩

/-- Extracted same-market credit arithmetic reconciles from the complete
raw-slot book using only the two participants' decoded maps. No footprint
permission for unrelated accounts or markets is needed. -/
theorem credit_liquidation_same_market_slot_reconciles
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (debtor receiverAccount : Fin accounts)
    (receiver : Std.U64)
    (repayAction : types.pool.PoolAction)
    (repay : ops.repay.RepayOutcome)
    (collateralKey : types.pool.HubAssetKey)
    (fee : Std.I128) (seized credited : Int)
    (snapshot : types.pool.MarketStateSnapshot)
    (oldDebtorSupply oldReceiverSupply : RawSupplyMap)
    (oldDebtorDebt receiverDebt : RawDebtMap)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hAccounts : debtor ≠ receiverAccount)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiverAccount = receiver)
    (hDebtorSupply : rawSupplyOfStore before.env.state.store
      scope.controller scope.account = ok oldDebtorSupply)
    (hDebtorDebt : rawDebtOfStore before.env.state.store
      scope.controller scope.account = ok oldDebtorDebt)
    (hReceiverSupply : rawSupplyOfStore before.env.state.store
      scope.controller receiver = ok oldReceiverSupply)
    (hReceiverDebt : rawDebtOfStore before.env.state.store
      scope.controller receiver = ok receiverDebt)
    (hRepaySync : ops.synced_market () repayAction.hub_asset =
      ok (before.caches market))
    (hDebtPosition : repayAction.position.scaled_amount.val =
      projectedShare (productionPositionKey (keys market))
        (projectRawDebt oldDebtorDebt))
    (hRepay : ops.repay.accounting () repayAction = ok repay)
    (hSplit : seized = credited + fee.val)
    (hCredited : 0 ≤ credited)
    (hHeld : seized ≤ (before.books market debtor).1)
    (hSeize : seizeWithLoad () ⟨collateralKey, .Deposit, ⟨fee⟩⟩
      (ok repay.cache) = ok snapshot) :
    ∃ finalCache : market_cache.Cache,
      snapshot = snapOf finalCache ∧ PoolInv finalCache ∧
      SharesReconcile finalCache
        (Function.update
          (Function.update (before.books market) debtor
            ((before.books market debtor).1 - seized,
              repay.mutation.position.scaled_amount.val))
          receiverAccount
            ((before.books market receiverAccount).1 + credited,
              (before.books market receiverAccount).2)) ∧
      finalCache.cash.val =
        (before.caches market).cash.val + repay.mutation.actual_amount.val ∧
      (∀ other, before.books other debtor =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply oldDebtorSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt oldDebtorDebt))) ∧
      (∀ other, before.books other receiverAccount =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply oldReceiverSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt receiverDebt))) := by
  have hOldDebtor := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids before.books before.env.state.store debtor
    oldDebtorSupply oldDebtorDebt hBefore.controller
    (hDebtorId ▸ hDebtorSupply) (hDebtorId ▸ hDebtorDebt)
  have hOldReceiver := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids before.books before.env.state.store
    receiverAccount oldReceiverSupply receiverDebt hBefore.controller
    (hReceiverId ▸ hReceiverSupply) (hReceiverId ▸ hReceiverDebt)
  have hDebtBook : repayAction.position.scaled_amount.val =
      (before.books market debtor).2 :=
    hDebtPosition.trans (congrArg Prod.snd (hOldDebtor market)).symm
  obtain ⟨finalCache, hSnapshot, hFinalInv, hRecon, hCash⟩ :=
    credit_liquidation_same_market_reconciles
      (before.caches market) (before.books market) debtor receiverAccount
      hAccounts () repayAction repay collateralKey fee seized credited
      snapshot (hBefore.reconcile market) hRepaySync (hBefore.inv market)
      (hBefore.ceil market) (hBefore.decimals market) hDebtBook
      hRepay hSplit hCredited hHeld hSeize
  refine ⟨finalCache, hSnapshot, hFinalInv, ?_, hCash,
    hOldDebtor, hOldReceiver⟩
  simpa only [Function.update_idem, Function.update_self,
    Function.update_of_ne hAccounts.symm] using hRecon

/-- A successful credit-mode financial-slot finalizer preserves the host
context, including the storage footprint used by a following step. -/
theorem commitProductionCreditLiquidation_preserves_ctx
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey collateralKey : ProductionMarketKey)
    (env next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey env debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    next.ctx = env.ctx := by
  unfold commitProductionCreditLiquidation at hCommit
  obtain ⟨afterDebtPool, hDebtPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterCollateralPool, hCollateralPool, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ := result_bind_ok hCommit
  exact (writeRawSupply_preserves_ctx hReceiverSupply).trans
    ((writeRawDebt_preserves_ctx hDebtorDebt).trans
      ((writeRawSupply_preserves_ctx hDebtorSupply).trans
        ((storageSetOn_preserves_ctx hCollateralPool).trans
          (storageSetOn_preserves_ctx hDebtPool))))

/-- Evidence for one same-market credit liquidation. Each field is a
separate source-accounting or host-storage obligation; the invariant itself
is derived rather than stored in this witness. -/
structure ProductionCreditLiquidationWitness
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts) where
  market : Fin markets
  debtor : Fin accounts
  receiverAccount : Fin accounts
  receiver : Std.U64
  next : EnvState
  debtState : types.pool.PoolStateRaw
  collateralState : types.pool.PoolStateRaw
  debtorSupply : RawSupplyMap
  debtorDebt : RawDebtMap
  receiverSupply : RawSupplyMap
  receiverDebt : RawDebtMap
  finalCache : market_cache.Cache
  finalBook : AccountShareBook accounts
  debtorId : ids debtor = scope.account
  receiverId : ids receiverAccount = receiver
  accountsDistinct : scope.account ≠ receiver
  receiverDebtStored : rawDebtOfStore before.env.state.store
    scope.controller receiver = ok receiverDebt
  localReconcile : SharesReconcile finalCache finalBook
  finalInv : PoolInv finalCache
  finalValue : ValueCeil finalCache
  finalParams : finalCache.params = (before.caches market).params
  finalRaw : rawStateOfCache finalCache = collateralState
  otherBook : ∀ other, other ≠ debtor → other ≠ receiverAccount →
    finalBook other = before.books market other
  debtorBook : ∀ other,
    (Function.update before.books market finalBook) other debtor =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt debtorDebt))
  receiverBook : ∀ other,
    (Function.update before.books market finalBook) other receiverAccount =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply receiverSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt receiverDebt))
  debtorSupplyReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite
  debtorDebtReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey scope.account⟩ = some .readWrite
  receiverSupplyReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey receiver⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey receiver⟩ = some .readWrite
  commit : commitProductionCreditLiquidation scope receiver
    (keys market) (keys market) before.env debtState collateralState
    debtorSupply debtorDebt receiverSupply = ok next

def ProductionCreditLiquidationWitness.nextState
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionCreditLiquidationWitness scope keys ids before) :
    ProductionNetSettlementState markets accounts :=
  ⟨Function.update before.caches w.market w.finalCache,
   Function.update before.books w.market w.finalBook, w.next⟩

theorem ProductionCreditLiquidationWitness.preserves_slot_invariant
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionCreditLiquidationWitness scope keys ids before)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids) :
    ProductionNetSettlementSlotInvariant scope keys ids w.nextState := by
  exact ProductionNetSettlementSlotInvariant.after_credit_liquidation_same_market_commit
    scope keys ids before w.market w.debtor w.receiverAccount w.receiver
    w.next w.debtState w.collateralState w.debtorSupply w.debtorDebt
    w.receiverSupply w.receiverDebt w.finalCache w.finalBook hBefore
    hContracts hPoolKeys hIds w.debtorId w.receiverId w.accountsDistinct
    w.receiverDebtStored w.localReconcile w.finalInv w.finalValue
    w.finalParams w.finalRaw w.otherBook w.debtorBook w.receiverBook
    w.debtorSupplyReadable w.debtorDebtReadable w.receiverSupplyReadable
    w.commit

theorem ProductionCreditLiquidationWitness.preserves_ctx
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionCreditLiquidationWitness scope keys ids before) :
    w.nextState.env.ctx = before.env.ctx := by
  exact commitProductionCreditLiquidation_preserves_ctx scope w.receiver
    (keys w.market) (keys w.market) before.env w.next w.debtState
    w.collateralState w.debtorSupply w.debtorDebt w.receiverSupply w.commit

/-- A trace can alternate any already-proved settlement/index/clock segment
with successful same-market credit liquidations. Credit witnesses expose
their source and host obligations at every repetition. -/
inductive ProductionAccountingTraceWithCredit {markets accounts : Nat}
    (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionAccountingTraceWithCredit scope keys ids state state
  | segment {before middle after}
      (existing : ProductionAccountingTrace scope keys ids before middle)
      (tail : ProductionAccountingTraceWithCredit scope keys ids middle after) :
      ProductionAccountingTraceWithCredit scope keys ids before after
  | credit {before after}
      (step : ProductionCreditLiquidationWitness scope keys ids before)
      (tail : ProductionAccountingTraceWithCredit scope keys ids
        step.nextState after) :
      ProductionAccountingTraceWithCredit scope keys ids before after

theorem ProductionAccountingTraceWithCredit.preserves_slot_invariant
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithCredit scope keys ids before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    after.env.ctx = before.env.ctx := by
  induction trace with
  | nil => exact ⟨hBefore, rfl⟩
  | @segment before middle after existing tail ih =>
      have hSegment := ProductionAccountingTrace.preserves_slot_invariant
        scope keys ids before middle hContracts hKeys hIds hBefore
        hSupplyReadable hDebtReadable existing
      have hSupplyMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hSegment.2]
        exact hSupplyReadable
      have hDebtMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hSegment.2]
        exact hDebtReadable
      obtain ⟨hFinal, hCtxFinal⟩ := ih hSegment.1
        hSupplyMiddle hDebtMiddle
      exact ⟨hFinal, hCtxFinal.trans hSegment.2⟩
  | @credit before after step tail ih =>
      have hMiddle := step.preserves_slot_invariant hBefore
        hContracts hPoolKeys hIds
      have hCtxMiddle := step.preserves_ctx
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hDebtReadable
      obtain ⟨hFinal, hCtxFinal⟩ := ih hMiddle
        hSupplyMiddle hDebtMiddle
      exact ⟨hFinal, hCtxFinal.trans hCtxMiddle⟩

/-- After any finite mixed trace, a fresh transaction can read the last
committed pool cache and any account's raw share pair using only their three
persistent slots. Repeated credit-mode liquidations may name the same market
and receiver. -/
theorem ProductionAccountingTraceWithCredit.next_call_reads
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (before after : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hBefore : ProductionNetSettlementSlotInvariant scope keys
      allAccountIds before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithCredit scope keys
      allAccountIds before after)
    (hStore : nextCall.state.store = after.env.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (after.caches market) (after.caches market).current_timestamp =
      ok (some (after.caches market)) ∧
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (after.books market i) := by
  have hAfter := (ProductionAccountingTraceWithCredit.preserves_slot_invariant
    scope keys allAccountIds before after hContracts hKeys hPoolKeys
    allAccountIds_injective hBefore hSupplyReadable hDebtReadable trace).1
  exact ProductionNetSettlementSlotInvariant.next_call_reads
    scope keys after nextCall market id hAfter hStore
    hNextPool hNextSupply hNextDebt

/-- Cash backing at the credit-liquidation finalization gate. The source
repayment must account for exactly the token amount delivered net of refund;
the five finalizer writes themselves preserve every SAC balance. -/
theorem credit_liquidation_finalizer_preserves_cash_backing
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey collateralKey : ProductionMarketKey)
    (beforeReceipt afterReceipt next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (tokenId : Auth.ContractId) (oldCash finalCash actual : Int)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hOldBacked : oldCash ≤
      sacBalOf tokenId beforeReceipt.state.store scope.pool)
    (hReceipt : sacBalOf tokenId afterReceipt.state.store scope.pool =
      sacBalOf tokenId beforeReceipt.state.store scope.pool + actual)
    (hCash : finalCash = oldCash + actual)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey afterReceipt debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    finalCash ≤ sacBalOf tokenId next.state.store scope.pool := by
  have hFinalizer := commitProductionCreditLiquidation_preserves_sacBal
    scope receiver debtKey collateralKey afterReceipt next debtState
    collateralState debtorSupply debtorDebt receiverSupply tokenId
    hTokenPool hTokenController hCommit scope.pool
  omega

/-- A successful SAC inbound transfer followed by a refund delivers exactly
`offered - refund` to the pool. Coupled with the extracted cash increment and
the credit finalizer, it preserves pool cash backing. -/
theorem credit_liquidation_inbound_refund_preserves_cash_backing
    (scope : SettlementScope) (receiver : Std.U64)
    (debtKey collateralKey : ProductionMarketKey)
    (beforeReceipt afterInbound afterReceipt next : EnvState)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (tokenId payerId : Auth.ContractId)
    (offered refund oldCash finalCash actual : Int)
    (hPayerPool : payerId ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hOldBacked : oldCash ≤
      sacBalOf tokenId beforeReceipt.state.store scope.pool)
    (hActual : actual = offered - refund)
    (hCash : finalCash = oldCash + actual)
    (hInbound : sacTransferOn beforeReceipt tokenId
      (.contract payerId) (.contract scope.pool) offered = ok afterInbound)
    (hRefund : sacTransferOn afterInbound tokenId
      (.contract scope.pool) (.contract payerId) refund = ok afterReceipt)
    (hCommit : commitProductionCreditLiquidation scope receiver
      debtKey collateralKey afterReceipt debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    finalCash ≤ sacBalOf tokenId next.state.store scope.pool ∧
    sacBalOf tokenId next.state.store payerId =
      sacBalOf tokenId beforeReceipt.state.store payerId - actual ∧
    sacBalOf tokenId next.state.store scope.pool =
      sacBalOf tokenId beforeReceipt.state.store scope.pool + actual := by
  have hInboundPool :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).2.1
  have hInboundPayer :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).1
  have hRefundPool :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).1
  have hRefundPayer :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).2.1
  have hReceipt : sacBalOf tokenId afterReceipt.state.store scope.pool =
      sacBalOf tokenId beforeReceipt.state.store scope.pool + actual := by
    rw [hRefundPool, hInboundPool, hActual]
    omega
  have hPayerReceipt : sacBalOf tokenId afterReceipt.state.store payerId =
      sacBalOf tokenId beforeReceipt.state.store payerId - actual := by
    rw [hRefundPayer, hInboundPayer, hActual]
    omega
  have hFinalizer := commitProductionCreditLiquidation_preserves_sacBal
    scope receiver debtKey collateralKey afterReceipt next debtState
    collateralState debtorSupply debtorDebt receiverSupply tokenId
    hTokenPool hTokenController hCommit
  refine ⟨credit_liquidation_finalizer_preserves_cash_backing
    scope receiver debtKey collateralKey beforeReceipt afterReceipt next
    debtState collateralState debtorSupply debtorDebt receiverSupply tokenId
    oldCash finalCash actual hTokenPool hTokenController hOldBacked
    hReceipt hCash hCommit, ?_, ?_⟩
  · rw [hFinalizer payerId]
    exact hPayerReceipt
  · rw [hFinalizer scope.pool]
    exact hReceipt

/-- A successful token transfer changes no controller position slot or pool
state slot when the SAC token contract is distinct from those contracts.
Thus the pre-finalizer share invariant survives both inbound payment and
refund before the pool state writes begin. -/
theorem ProductionNetSettlementSlotInvariant.after_sacTransferOn
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (state : ProductionNetSettlementState markets accounts)
    (next : EnvState) (tokenId : Auth.ContractId)
    (sender dest : StellarAsset.Address) (amount : Int)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids state)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTransfer : sacTransferOn state.env tokenId sender dest amount = ok next) :
    ProductionNetSettlementSlotInvariant scope keys ids
      ⟨state.caches, state.books, next⟩ ∧ next.ctx = state.env.ctx := by
  have hController : StoredMarketsRawSlots scope.controller keys ids
      next.state.store state.books := by
    intro market account
    let supplySlot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨scope.controller, .persistent, rawSupplyCodec.encodeKey (ids account)⟩
    let debtSlot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨scope.controller, .persistent, rawDebtCodec.encodeKey (ids account)⟩
    have hSupply : next.state.store supplySlot = state.env.state.store supplySlot :=
      sacTransferOn_preserves_non_sac_slots hTransfer supplySlot
        (by simp [supplySlot]) (by
          intro owner hEq
          exact hTokenController (congrArg Storage.Slot.contract hEq))
    have hDebt : next.state.store debtSlot = state.env.state.store debtSlot :=
      sacTransferOn_preserves_non_sac_slots hTransfer debtSlot
        (by simp [debtSlot]) (by
          intro owner hEq
          exact hTokenController (congrArg Storage.Slot.contract hEq))
    simpa only [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
      supplySlot, debtSlot, hSupply, hDebt] using
      hBefore.controller market account
  have hPool : StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store state.caches := by
    intro market
    let poolSlot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩
    have hSlot : next.state.store poolSlot = state.env.state.store poolSlot :=
      sacTransferOn_preserves_non_sac_slots hTransfer poolSlot
        (by simp [poolSlot]) (by
          intro owner hEq
          exact hTokenPool (congrArg Storage.Slot.contract hEq))
    simpa only [rawPoolOfStore, poolSlot, hSlot] using
      hBefore.pool market
  refine ⟨⟨hBefore.reconcile, hController, hPool,
    hBefore.inv, hBefore.rates, hBefore.ceil, hBefore.decimals⟩,
    (sacTransferOn_elim hTransfer).1⟩

/-- One same-market credit liquidation can be composed across the receipt,
refund, pool-state writes, and controller-map finalizer. The final state
retains share reconciliation and raw-slot correspondence while its cash is
backed by the exact SAC token balance delivered net of refund. -/
theorem ProductionCreditLiquidationWitness.after_inbound_refund_accounted
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts)
    (afterInbound afterReceipt : EnvState)
    (w : ProductionCreditLiquidationWitness scope keys ids
      ⟨before.caches, before.books, afterReceipt⟩)
    (tokenId payerId : Auth.ContractId)
    (offered refund actual : Int)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (_hTokenMarket : (keys w.market).asset = (.contract tokenId : StellarAsset.Address).value)
    (hCashBacked : (before.caches w.market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (hActual : actual = offered - refund)
    (hCash : w.finalCache.cash.val =
      (before.caches w.market).cash.val + actual)
    (hInbound : sacTransferOn before.env tokenId
      (.contract payerId) (.contract scope.pool) offered = ok afterInbound)
    (hRefund : sacTransferOn afterInbound tokenId
      (.contract scope.pool) (.contract payerId) refund = ok afterReceipt) :
    ProductionNetSettlementSlotInvariant scope keys ids w.nextState ∧
    w.finalCache.cash.val ≤
      sacBalOf tokenId w.nextState.env.state.store scope.pool ∧
    sacBalOf tokenId w.nextState.env.state.store payerId =
      sacBalOf tokenId before.env.state.store payerId - actual ∧
    sacBalOf tokenId w.nextState.env.state.store scope.pool =
      sacBalOf tokenId before.env.state.store scope.pool + actual ∧
    w.nextState.env.ctx = before.env.ctx := by
  let afterInboundState : ProductionNetSettlementState markets accounts :=
    ⟨before.caches, before.books, afterInbound⟩
  have hInboundInv := ProductionNetSettlementSlotInvariant.after_sacTransferOn
    scope keys ids before afterInbound tokenId
    (.contract payerId) (.contract scope.pool) offered hBefore
    hTokenController hTokenPool hInbound
  have hRefundInv := ProductionNetSettlementSlotInvariant.after_sacTransferOn
    scope keys ids afterInboundState afterReceipt tokenId
    (.contract scope.pool) (.contract payerId) refund hInboundInv.1
    hTokenController hTokenPool hRefund
  have hFinalInv := w.preserves_slot_invariant hRefundInv.1
    hContracts hPoolKeys hIds
  have hFinalCash := credit_liquidation_inbound_refund_preserves_cash_backing
    scope w.receiver (keys w.market) (keys w.market) before.env
    afterInbound afterReceipt w.next w.debtState w.collateralState
    w.debtorSupply w.debtorDebt w.receiverSupply tokenId payerId
    offered refund (before.caches w.market).cash.val w.finalCache.cash.val
    actual hPayerPool hTokenPool hTokenController hCashBacked hActual
    hCash hInbound hRefund w.commit
  exact ⟨hFinalInv, hFinalCash.1, hFinalCash.2.1, hFinalCash.2.2,
    w.preserves_ctx |>.trans (hRefundInv.2.trans hInboundInv.2)⟩

/-- Financial write order of the deployed same-market transfer route:
`repay::accounting` commits before `repay::apply` refunds, and
`withdraw::accounting` commits before `withdraw::apply` pays collateral.
Controller position maps are persisted after both pool calls. This projects
only financial slots and SAC transfers, not auth, events or plan validation. -/
def commitProductionTransferLiquidationSourceOrder
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env : EnvState)
    (offered refund payout : Int)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap) : Result EnvState := do
  let afterInbound ← sacTransferOn env tokenId
    (.contract payerId) (.contract scope.pool) offered
  let afterRepay ← storageSetOn afterInbound scope.pool
    productionPoolStateCodec key repayState
  let afterRefund ← sacTransferOn afterRepay tokenId
    (.contract scope.pool) (.contract payerId) refund
  let afterSeize ← storageSetOn afterRefund scope.pool
    productionPoolStateCodec key seizeState
  let afterPayout ← sacTransferOn afterSeize tokenId
    (.contract scope.pool) (.contract payerId) payout
  let afterSupply ← writeRawSupply afterPayout scope.controller
    scope.account debtorSupply
  writeRawDebt afterSupply scope.controller scope.account debtorDebt

/-- Financial write order of an ordinary repayment: receive the offered
tokens, commit the repaid pool state, refund excess, then persist the debtor's
new controller map. Authorization and event effects are outside this model. -/
def commitProductionRepaySourceOrder
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env : EnvState)
    (offered refund : Int) (repaidState : types.pool.PoolStateRaw)
    (debt : RawDebtMap) : Result EnvState := do
  let afterInbound ← sacTransferOn env tokenId
    (.contract payerId) (.contract scope.pool) offered
  let afterRepay ← storageSetOn afterInbound scope.pool
    productionPoolStateCodec key repaidState
  let afterRefund ← sacTransferOn afterRepay tokenId
    (.contract scope.pool) (.contract payerId) refund
  writeRawDebt afterRefund scope.controller scope.account debt

/-- The source-ordered ordinary repay changes the pool's SAC balance by the
accepted amount, including when a positive excess is refunded. -/
theorem repay_source_order_pool_balance_delta
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund actual : Int) (repaidState : types.pool.PoolStateRaw)
    (debt : RawDebtMap)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (hActual : actual = offered - refund)
    (hCommit : commitProductionRepaySourceOrder scope key tokenId payerId
      env offered refund repaidState debt = ok next) :
    sacBalOf tokenId next.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
  unfold commitProductionRepaySourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hDebt⟩ := result_bind_ok hCommit
  have hInboundPool :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).2.1
  have hRepayPool := storageSetOn_preserves_sacBal hTokenPool hRepay scope.pool
  have hRefundPool :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).1
  have hDebtPool := writeRawDebt_preserves_sacBal afterRefund next
    scope.controller tokenId scope.account debt hTokenController
    hDebt scope.pool
  rw [hDebtPool, hRefundPool, hRepayPool, hInboundPool]
  omega

/-- The same ordinary repay debits the contract payer by precisely the
accepted amount after the excess refund. -/
theorem repay_source_order_payer_balance_delta
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund actual : Int) (repaidState : types.pool.PoolStateRaw)
    (debt : RawDebtMap)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (hActual : actual = offered - refund)
    (hCommit : commitProductionRepaySourceOrder scope key tokenId payerId
      env offered refund repaidState debt = ok next) :
    sacBalOf tokenId next.state.store payerId =
      sacBalOf tokenId env.state.store payerId - actual := by
  unfold commitProductionRepaySourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hDebt⟩ := result_bind_ok hCommit
  have hInboundPayer :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).1
  have hRepayPayer := storageSetOn_preserves_sacBal hTokenPool hRepay payerId
  have hRefundPayer :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).2.1
  have hDebtPayer := writeRawDebt_preserves_sacBal afterRefund next
    scope.controller tokenId scope.account debt hTokenController
    hDebt payerId
  rw [hDebtPayer, hRefundPayer, hRepayPayer, hInboundPayer]
  omega

/-- The ordinary-repay pool state is backed by SAC tokens when written,
after the excess refund, and after the controller debt-map write. The
intermediate gate requires the refund to be nonnegative; successful extracted
repay accounting supplies that fact. -/
theorem repay_source_order_cash_gates
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund actual oldCash : Int)
    (repaidState : types.pool.PoolStateRaw) (debt : RawDebtMap)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (_hTokenMarket : key.asset =
      (.contract tokenId : StellarAsset.Address).value)
    (hOldBacked : oldCash ≤ sacBalOf tokenId env.state.store scope.pool)
    (hActual : actual = offered - refund)
    (hRefundNonneg : 0 ≤ refund)
    (hRepayCash : repaidState.cash.val = oldCash + actual)
    (hCommit : commitProductionRepaySourceOrder scope key tokenId payerId
      env offered refund repaidState debt = ok next) :
    ∃ afterRepay afterRefund : EnvState,
      rawPoolOfStore afterRepay.state.store scope.pool key =
        ok (some repaidState) ∧
      repaidState.cash.val ≤
        sacBalOf tokenId afterRepay.state.store scope.pool ∧
      repaidState.cash.val ≤
        sacBalOf tokenId afterRefund.state.store scope.pool ∧
      rawPoolOfStore next.state.store scope.pool key =
        ok (some repaidState) ∧
      repaidState.cash.val ≤
        sacBalOf tokenId next.state.store scope.pool ∧
      sacBalOf tokenId next.state.store scope.pool =
        sacBalOf tokenId env.state.store scope.pool + actual := by
  have hFinalPool := repay_source_order_pool_balance_delta
    scope key tokenId payerId env next offered refund actual repaidState debt
    hTokenPool hTokenController hPayerPool hActual hCommit
  unfold commitProductionRepaySourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hDebt⟩ := result_bind_ok hCommit
  have hInboundPool :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).2.1
  have hRepayPool := storageSetOn_preserves_sacBal hTokenPool hRepay scope.pool
  have hRefundPool :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).1
  have hRepayBalance : sacBalOf tokenId afterRepay.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + offered := by
    rw [hRepayPool, hInboundPool]
  have hRefundBalance : sacBalOf tokenId afterRefund.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
    rw [hRefundPool, hRepayBalance, hActual]
    omega
  have hRawRepay := rawPoolOfStore_after_set afterInbound afterRepay
    scope.pool key repaidState hRepay
  have hPoolFrame := rawDebtWrite_store_frame hDebt
    (⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey key⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hRawRefund : rawPoolOfStore afterRefund.state.store scope.pool key =
      ok (some repaidState) := by
    have hSlot := sacTransferOn_preserves_non_sac_slots hRefund
      (⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey key⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) (by simp) (by
          intro owner hEq
          exact hTokenPool (congrArg Storage.Slot.contract hEq))
    simpa only [rawPoolOfStore, hSlot] using hRawRepay
  refine ⟨afterRepay, afterRefund, hRawRepay, ?_, ?_, ?_, ?_, hFinalPool⟩
  · rw [hRepayCash, hRepayBalance]
    omega
  · rw [hRepayCash, hRefundBalance]
    omega
  · simpa only [rawPoolOfStore, hPoolFrame] using hRawRefund
  · rw [hRepayCash, hFinalPool]
    omega

/-- A successful extracted ordinary-repay leg supplies the accepted-cash and
refund arithmetic required by every source-ordered SAC backing gate. This
joins the pool accounting result to the token and host-write model, while the
controller's complete call-to-host correspondence remains a premise. -/
theorem repay_accounting_source_order_cash_gates
    {accounts : Nat} (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (action : types.pool.PoolAction)
    (cache : market_cache.Cache) (book : AccountShareBook accounts)
    (account : Fin accounts) (r : ops.repay.RepayOutcome)
    (debt : RawDebtMap)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (hTokenMarket : key.asset =
      (.contract tokenId : StellarAsset.Address).value)
    (hOldBacked : cache.cash.val ≤
      sacBalOf tokenId env.state.store scope.pool)
    (hBook : SharesReconcile cache book)
    (hSync : ops.synced_market () action.hub_asset = ok cache)
    (hInv : PoolInv cache)
    (hDecimals : cache.params.asset_decimals.val ≤ 18)
    (hPosition : action.position.scaled_amount.val = (book account).2)
    (hRun : ops.repay.accounting () action = ok r)
    (hCommit : commitProductionRepaySourceOrder scope key tokenId payerId
      env action.amount.val r.overpayment.val
      (rawStateOfSnapshot r.snapshot) debt = ok next) :
    SharesReconcile r.cache
      (Function.update book account
        ((book account).1, r.mutation.position.scaled_amount.val)) ∧
    ∃ afterRepay afterRefund : EnvState,
      rawPoolOfStore afterRepay.state.store scope.pool key =
        ok (some (rawStateOfSnapshot r.snapshot)) ∧
      (rawStateOfSnapshot r.snapshot).cash.val ≤
        sacBalOf tokenId afterRepay.state.store scope.pool ∧
      (rawStateOfSnapshot r.snapshot).cash.val ≤
        sacBalOf tokenId afterRefund.state.store scope.pool ∧
      rawPoolOfStore next.state.store scope.pool key =
        ok (some (rawStateOfSnapshot r.snapshot)) ∧
      (rawStateOfSnapshot r.snapshot).cash.val ≤
        sacBalOf tokenId next.state.store scope.pool ∧
      sacBalOf tokenId next.state.store scope.pool =
        sacBalOf tokenId env.state.store scope.pool +
          r.mutation.actual_amount.val := by
  obtain ⟨hSnapshot, _, hReconcile, hCash, hRefund⟩ :=
    repay_reconciles () action cache book account hBook hSync hInv
      hDecimals hPosition r hRun
  have hActualNonneg := repay_summary_holds_nofit () action cache
    hSync hInv hDecimals r hRun
  have hRefundNonneg : 0 ≤ r.overpayment.val := by omega
  have hActual : r.mutation.actual_amount.val =
      action.amount.val - r.overpayment.val := by omega
  have hRawCash : (rawStateOfSnapshot r.snapshot).cash.val =
      cache.cash.val + r.mutation.actual_amount.val := by
    rw [hSnapshot]
    exact hCash
  exact ⟨hReconcile,
    repay_source_order_cash_gates scope key tokenId payerId env next
      action.amount.val r.overpayment.val r.mutation.actual_amount.val
      cache.cash.val (rawStateOfSnapshot r.snapshot) debt hContracts
      hTokenPool hTokenController hPayerPool hTokenMarket hOldBacked
      hActual hRefundNonneg hRawCash hCommit⟩

/-- A finite sequence of successful source-ordered ordinary repayments for
one SAC market. Each step records the extracted accounting equations and a
successful host effect; a later step starts from the preceding committed
store and cash field. The payer may change between calls. -/
inductive ProductionRepayCashTrace
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId : Auth.ContractId) :
    EnvState → Int → EnvState → Int → Prop where
  | nil (env : EnvState) (cash : Int) :
      ProductionRepayCashTrace scope key tokenId env cash env cash
  | cons {env next final : EnvState} {oldCash finalCash : Int}
      (payerId : Auth.ContractId)
      (offered refund actual : Int)
      (repaidState : types.pool.PoolStateRaw) (debt : RawDebtMap)
      (hPayerPool : payerId ≠ scope.pool)
      (hActual : actual = offered - refund)
      (hRefundNonneg : 0 ≤ refund)
      (hCash : repaidState.cash.val = oldCash + actual)
      (hCommit : commitProductionRepaySourceOrder scope key tokenId payerId
        env offered refund repaidState debt = ok next)
      (tail : ProductionRepayCashTrace scope key tokenId next
        repaidState.cash.val final finalCash) :
      ProductionRepayCashTrace scope key tokenId env oldCash final finalCash

/-- Across any number of ordinary repayments, pool SAC balance changes by
exactly the cumulative change in committed cash. Initial backing therefore
implies final backing; each intermediate pool commit and refund is backed by
`repay_source_order_cash_gates`. -/
theorem ProductionRepayCashTrace.preserves_backing_and_delta
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId : Auth.ContractId) (env final : EnvState)
    (oldCash finalCash : Int)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenMarket : key.asset =
      (.contract tokenId : StellarAsset.Address).value)
    (hOldBacked : oldCash ≤ sacBalOf tokenId env.state.store scope.pool)
    (trace : ProductionRepayCashTrace scope key tokenId env oldCash
      final finalCash) :
    finalCash ≤ sacBalOf tokenId final.state.store scope.pool ∧
    sacBalOf tokenId final.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool +
        (finalCash - oldCash) := by
  induction trace with
  | nil => exact ⟨hOldBacked, by omega⟩
  | cons payerId offered refund actual repaidState debt hPayerPool
      hActual hRefundNonneg hCash hCommit tail ih =>
      obtain ⟨_, _, _, _, _, _, hNextBacked, hPoolDelta⟩ :=
        repay_source_order_cash_gates scope key tokenId payerId
          _ _ offered refund actual _ repaidState debt
          hContracts hTokenPool hTokenController hPayerPool
          hTokenMarket hOldBacked hActual hRefundNonneg hCash hCommit
      obtain ⟨hFinalBacked, hTailDelta⟩ := ih hNextBacked
      refine ⟨hFinalBacked, ?_⟩
      rw [hTailDelta, hPoolDelta]
      omega

/-- Exact pool SAC balance change across the source-ordered transfer route.
The two pool-state writes and final controller-map writes move no tokens. -/
theorem transfer_liquidation_source_order_pool_balance_delta
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund payout actual : Int)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (hActual : actual = offered - refund)
    (hCommit : commitProductionTransferLiquidationSourceOrder scope key
      tokenId payerId env offered refund payout repayState seizeState
      debtorSupply debtorDebt = ok next) :
    sacBalOf tokenId next.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual - payout := by
  unfold commitProductionTransferLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterPayout, hPayout, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hInboundPool :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).2.1
  have hRepayPool := storageSetOn_preserves_sacBal hTokenPool hRepay scope.pool
  have hRefundPool :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).1
  have hSeizePool := storageSetOn_preserves_sacBal hTokenPool hSeize scope.pool
  have hPayoutPool :=
    ((sacTransferOn_balance_effect hPayout).2.2 hPayerPool.symm).1
  have hSupplyPool := writeRawSupply_preserves_sacBal afterPayout afterSupply
    scope.controller tokenId scope.account debtorSupply hTokenController
    hSupply scope.pool
  have hDebtPool := writeRawDebt_preserves_sacBal afterSupply next
    scope.controller tokenId scope.account debtorDebt hTokenController
    hDebt scope.pool
  rw [hDebtPool, hSupplyPool, hPayoutPool, hSeizePool, hRefundPool,
    hRepayPool, hInboundPool]
  omega

/-- The payer loses exactly the net debt receipt and receives exactly the
collateral payout in the source-ordered transfer route. -/
theorem transfer_liquidation_source_order_payer_balance_delta
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund payout actual : Int)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (hActual : actual = offered - refund)
    (hCommit : commitProductionTransferLiquidationSourceOrder scope key
      tokenId payerId env offered refund payout repayState seizeState
      debtorSupply debtorDebt = ok next) :
    sacBalOf tokenId next.state.store payerId =
      sacBalOf tokenId env.state.store payerId - actual + payout := by
  unfold commitProductionTransferLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterPayout, hPayout, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hInboundPayer :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).1
  have hRepayPayer := storageSetOn_preserves_sacBal hTokenPool hRepay payerId
  have hRefundPayer :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).2.1
  have hSeizePayer := storageSetOn_preserves_sacBal hTokenPool hSeize payerId
  have hPayoutPayer :=
    ((sacTransferOn_balance_effect hPayout).2.2 hPayerPool.symm).2.1
  have hSupplyPayer := writeRawSupply_preserves_sacBal afterPayout afterSupply
    scope.controller tokenId scope.account debtorSupply hTokenController
    hSupply payerId
  have hDebtPayer := writeRawDebt_preserves_sacBal afterSupply next
    scope.controller tokenId scope.account debtorDebt hTokenController
    hDebt payerId
  rw [hDebtPayer, hSupplyPayer, hPayoutPayer, hSeizePayer, hRefundPayer,
    hRepayPayer, hInboundPayer]
  omega

/-- In the deployed financial order, both pool writes are backed at their
commit gates. The repayment state remains backed after refund, and the final
seizure state remains backed after collateral payout and controller writes. -/
theorem transfer_liquidation_source_order_cash_gates
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund payout actual oldCash : Int)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (_hTokenMarket : key.asset =
      (.contract tokenId : StellarAsset.Address).value)
    (hOldBacked : oldCash ≤ sacBalOf tokenId env.state.store scope.pool)
    (hActual : actual = offered - refund)
    (hRefundNonneg : 0 ≤ refund)
    (hPayoutNonneg : 0 ≤ payout)
    (hRepayCash : repayState.cash.val = oldCash + actual)
    (hSeizeCash : seizeState.cash.val = oldCash + actual - payout)
    (hCommit : commitProductionTransferLiquidationSourceOrder scope key
      tokenId payerId env offered refund payout repayState seizeState
      debtorSupply debtorDebt = ok next) :
    ∃ afterRepay afterRefund afterSeize : EnvState,
      rawPoolOfStore afterRepay.state.store scope.pool key =
        ok (some repayState) ∧
      repayState.cash.val ≤
        sacBalOf tokenId afterRepay.state.store scope.pool ∧
      repayState.cash.val ≤
        sacBalOf tokenId afterRefund.state.store scope.pool ∧
      rawPoolOfStore afterSeize.state.store scope.pool key =
        ok (some seizeState) ∧
      seizeState.cash.val ≤
        sacBalOf tokenId afterSeize.state.store scope.pool ∧
      seizeState.cash.val ≤
        sacBalOf tokenId next.state.store scope.pool ∧
      sacBalOf tokenId next.state.store scope.pool =
        sacBalOf tokenId env.state.store scope.pool + actual - payout := by
  have hFinalPool := transfer_liquidation_source_order_pool_balance_delta
    scope key tokenId payerId env next offered refund payout actual
    repayState seizeState debtorSupply debtorDebt hTokenPool
    hTokenController hPayerPool hActual hCommit
  unfold commitProductionTransferLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  have hInboundPool :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).2.1
  have hRepayPool := storageSetOn_preserves_sacBal hTokenPool hRepay scope.pool
  have hRefundPool :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).1
  have hSeizePool := storageSetOn_preserves_sacBal hTokenPool hSeize scope.pool
  have hRepayBalance : sacBalOf tokenId afterRepay.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + offered := by
    rw [hRepayPool, hInboundPool]
  have hRefundBalance : sacBalOf tokenId afterRefund.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
    rw [hRefundPool, hRepayBalance, hActual]
    omega
  have hSeizeBalance : sacBalOf tokenId afterSeize.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
    rw [hSeizePool, hRefundBalance]
  refine ⟨afterRepay, afterRefund, afterSeize,
    rawPoolOfStore_after_set afterInbound afterRepay scope.pool key
      repayState hRepay,
    ?_, ?_,
    rawPoolOfStore_after_set afterRefund afterSeize scope.pool key
      seizeState hSeize,
    ?_, ?_, hFinalPool⟩
  · rw [hRepayCash, hRepayBalance]
    omega
  · rw [hRepayCash, hRefundBalance]
    omega
  · rw [hSeizeCash, hSeizeBalance]
    omega
  · rw [hSeizeCash, hFinalPool]
    omega

/-- A SAC transfer cannot change any controller position slot when its token
contract is distinct from the controller. No share reconciliation is needed
between the repayment and seizure writes. -/
theorem StoredMarketsRawSlots.after_sacTransferOn
    {markets accounts : Nat} (controller tokenId : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books : Fin markets → AccountShareBook accounts)
    (env next : EnvState) (sender dest : StellarAsset.Address) (amount : Int)
    (hStored : StoredMarketsRawSlots controller keys ids env.state.store books)
    (hDistinct : controller ≠ tokenId)
    (hTransfer : sacTransferOn env tokenId sender dest amount = ok next) :
    StoredMarketsRawSlots controller keys ids next.state.store books := by
  intro market account
  let supplySlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨controller, .persistent, rawSupplyCodec.encodeKey (ids account)⟩
  let debtSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨controller, .persistent, rawDebtCodec.encodeKey (ids account)⟩
  have hSupply : next.state.store supplySlot = env.state.store supplySlot :=
    sacTransferOn_preserves_non_sac_slots hTransfer supplySlot
      (by simp [supplySlot]) (by
        intro owner hEq
        exact hDistinct (congrArg Storage.Slot.contract hEq))
  have hDebt : next.state.store debtSlot = env.state.store debtSlot :=
    sacTransferOn_preserves_non_sac_slots hTransfer debtSlot
      (by simp [debtSlot]) (by
        intro owner hEq
        exact hDistinct (congrArg Storage.Slot.contract hEq))
  simpa only [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
    supplySlot, debtSlot, hSupply, hDebt] using hStored market account

/-- A SAC transfer preserves every market's persisted pool state when the
asset contract and pool contract have distinct storage namespaces. -/
theorem StoredProductionPoolCacheMarketsSlots.after_sacTransferOn
    {markets : Nat} (pool tokenId : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache)
    (env next : EnvState) (sender dest : StellarAsset.Address) (amount : Int)
    (hStored : StoredProductionPoolCacheMarketsSlots pool keys env.state.store caches)
    (hDistinct : pool ≠ tokenId)
    (hTransfer : sacTransferOn env tokenId sender dest amount = ok next) :
    StoredProductionPoolCacheMarketsSlots pool keys next.state.store caches := by
  intro market
  let poolSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨pool, .persistent, productionPoolStateCodec.encodeKey (keys market)⟩
  have hSlot : next.state.store poolSlot = env.state.store poolSlot :=
    sacTransferOn_preserves_non_sac_slots hTransfer poolSlot
      (by simp [poolSlot]) (by
        intro owner hEq
        exact hDistinct (congrArg Storage.Slot.contract hEq))
  simpa only [rawPoolOfStore, poolSlot, hSlot] using hStored market

/-- Persisting one account's two controller maps updates its entry across
all market projections and preserves every other account's raw slots. -/
theorem StoredMarketsRawSlots.after_controller_map_writes
    {markets accounts : Nat} (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books nextBooks : Fin markets → AccountShareBook accounts)
    (account : Fin accounts) (selected : Std.U64)
    (env afterSupply next : EnvState)
    (supply : RawSupplyMap) (debt : RawDebtMap)
    (hStored : StoredMarketsRawSlots controller keys ids env.state.store books)
    (hIds : Function.Injective ids)
    (hAccount : ids account = selected)
    (hOtherBooks : ∀ market other, other ≠ account →
      nextBooks market other = books market other)
    (hSelectedBooks : ∀ market, nextBooks market account =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply supply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt debt)))
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨controller, .persistent,
        rawSupplyCodec.encodeKey selected⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨controller, .persistent,
        rawSupplyCodec.encodeKey selected⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨controller, .persistent,
        rawDebtCodec.encodeKey selected⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨controller, .persistent,
        rawDebtCodec.encodeKey selected⟩ = some .readWrite)
    (hSupply : writeRawSupply env controller selected supply = ok afterSupply)
    (hDebt : writeRawDebt afterSupply controller selected debt = ok next) :
    StoredMarketsRawSlots controller keys ids next.state.store nextBooks := by
  have hSupplyRead := readRawSupply_after_write hSupply
  have hDebtRead := readRawDebt_after_write hDebt
  have hSupplyDebt := rawDebtWrite_frame hDebt
    (contract := controller) (otherCodec := rawSupplyCodec)
    (key := selected) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey)
  have hSupplyNext : readRawSupply next controller selected = ok supply := by
    unfold readRawSupply at hSupplyRead ⊢
    rw [hSupplyDebt, hSupplyRead]
  have hSupplyStore : rawSupplyOfStore next.state.store controller selected =
      ok supply :=
    (readRawSupply_eq_store_of_readable next controller selected
      hSupplyReadable).symm.trans hSupplyNext
  have hDebtStore : rawDebtOfStore next.state.store controller selected =
      ok debt :=
    (readRawDebt_eq_store_of_readable next controller selected
      hDebtReadable).symm.trans hDebtRead
  intro market other
  by_cases hSame : other = account
  · subst other
    simp only [accountSharesOfStore, hAccount, hSupplyStore,
      hDebtStore, bind_ok, hSelectedBooks market]
  · have hDifferent : ids other ≠ selected := by
      intro hEq
      exact hSame (hIds (hEq.trans hAccount.symm))
    let supplySlot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨controller, .persistent, rawSupplyCodec.encodeKey (ids other)⟩
    let debtSlot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨controller, .persistent, rawDebtCodec.encodeKey (ids other)⟩
    have hSupplyFrame := rawSupplyWrite_store_frame hSupply supplySlot (by
      intro hEq
      exact hDifferent (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key hEq)))
    have hDebtFrame := rawDebtWrite_store_frame hDebt debtSlot (by
      intro hEq
      exact hDifferent (rawDebtCodec_key_injective
        (congrArg Storage.Slot.key hEq)))
    have hSupplyAcrossDebt := rawDebtWrite_store_frame hDebt supplySlot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [supplySlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey.1)
    have hDebtAcrossSupply := rawSupplyWrite_store_frame hSupply debtSlot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
    simpa only [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
      supplySlot, debtSlot, hSupplyAcrossDebt, hSupplyFrame,
      hDebtFrame, hDebtAcrossSupply,
      hOtherBooks market other hSame] using hStored market other

/-- Every market's persistent pool slot has the expected final cache after
the deployed financial order: receipt, repayment write, refund, seizure
write, payout, then controller-map writes. -/
theorem StoredProductionPoolCacheMarketsSlots.after_transfer_liquidation_source_order
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches nextCaches : Fin markets → market_cache.Cache)
    (market : Fin markets) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund payout : Int)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hKey : key = keys market)
    (hOtherCaches : ∀ other, other ≠ market →
      nextCaches other = caches other)
    (hSelectedCache : rawStateOfCache (nextCaches market) = seizeState)
    (hCommit : commitProductionTransferLiquidationSourceOrder scope key
      tokenId payerId env offered refund payout repayState seizeState
      debtorSupply debtorDebt = ok next) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys
      next.state.store nextCaches := by
  unfold commitProductionTransferLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterPayout, hPayout, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hInboundStored := StoredProductionPoolCacheMarketsSlots.after_sacTransferOn
    scope.pool tokenId keys caches env afterInbound _ _ offered
    hStored hTokenPool hInbound
  let repaidCaches := Function.update caches market
    (cacheFromStoredRaw (caches market)
      (caches market).current_timestamp repayState)
  have hRepayStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterRepay.state.store repaidCaches := by
    apply StoredProductionPoolCacheMarketsSlots.after_pool_state_write
      scope.pool keys caches repaidCaches market afterInbound afterRepay repayState
      hInboundStored hKeys
    · intro other hOther
      simp only [repaidCaches, Function.update_of_ne hOther]
    · simp only [repaidCaches, Function.update_self]
      exact cacheFromStoredRaw_projects _ _ _
    · simpa only [hKey] using hRepay
  have hRefundStored := StoredProductionPoolCacheMarketsSlots.after_sacTransferOn
    scope.pool tokenId keys repaidCaches afterRepay afterRefund _ _ refund
    hRepayStored hTokenPool hRefund
  have hSeizeStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterSeize.state.store nextCaches := by
    apply StoredProductionPoolCacheMarketsSlots.after_pool_state_write
      scope.pool keys repaidCaches nextCaches market afterRefund afterSeize
      seizeState hRefundStored hKeys
    · intro other hOther
      rw [hOtherCaches other hOther]
      simp only [repaidCaches, Function.update_of_ne hOther]
    · simpa only [hKey] using hSelectedCache
    · simpa only [hKey] using hSeize
  have hPayoutStored := StoredProductionPoolCacheMarketsSlots.after_sacTransferOn
    scope.pool tokenId keys nextCaches afterSeize afterPayout _ _ payout
    hSeizeStored hTokenPool hPayout
  intro other
  have hSupplyFrame := rawSupplyWrite_store_frame hSupply
    (⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys other)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtFrame := rawDebtWrite_store_frame hDebt
    (⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys other)⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) (by
        intro h
        exact hContracts (congrArg Storage.Slot.contract h).symm)
  simpa only [rawPoolOfStore, hDebtFrame, hSupplyFrame] using
    hPayoutStored other

/-- A later read in the same footprint sees the source-ordered seizure pool
state and the debtor's committed supply and debt maps. -/
theorem readProductionSettlement_after_transfer_liquidation_source_order
    (scope : SettlementScope) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund payout : Int)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hCommit : commitProductionTransferLiquidationSourceOrder scope key
      tokenId payerId env offered refund payout repayState seizeState
      debtorSupply debtorDebt = ok next) :
    readProductionSettlement scope key next =
      ok (debtorSupply, debtorDebt, seizeState) := by
  unfold commitProductionTransferLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterPayout, hPayout, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hPoolRead := readAt_after_set hSeize
    (productionPoolStateCodec_roundtrip seizeState)
  have hPoolPayout : readAt afterPayout scope.pool productionPoolStateCodec key =
      readAt afterSeize scope.pool productionPoolStateCodec key := by
    apply readAt_frame (sacTransferOn_elim hPayout).1
    exact sacTransferOn_preserves_non_sac_slots hPayout
      ⟨scope.pool, .persistent, productionPoolStateCodec.encodeKey key⟩
      (by simp) (by
        intro owner hEq
        exact hTokenPool (congrArg Storage.Slot.contract hEq))
  have hSupplyRead := readRawSupply_after_write hSupply
  have hDebtRead := readRawDebt_after_write hDebt
  have hPoolSupply := rawSupplyWrite_frame hSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolDebt := rawDebtWrite_frame hDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec) (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSupplyDebt := rawDebtWrite_frame hDebt
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey)
  have hSupplyNext : readRawSupply next scope.controller scope.account =
      ok debtorSupply := by
    unfold readRawSupply at hSupplyRead ⊢
    rw [hSupplyDebt, hSupplyRead]
  unfold readProductionSettlement
  rw [hSupplyNext, bind_ok, hDebtRead, bind_ok, hPoolDebt, hPoolSupply,
    hPoolPayout, hPoolRead, bind_ok]

/-- Source-ordered transfer liquidation updates precisely the debtor's
persistent controller maps across every market projection. -/
theorem StoredMarketsRawSlots.after_transfer_liquidation_source_order
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books nextBooks : Fin markets → AccountShareBook accounts)
    (account : Fin accounts) (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund payout : Int)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (hStored : StoredMarketsRawSlots scope.controller keys ids
      env.state.store books)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hIds : Function.Injective ids)
    (hAccount : ids account = scope.account)
    (hOtherBooks : ∀ market other, other ≠ account →
      nextBooks market other = books market other)
    (hSelectedBooks : ∀ market, nextBooks market account =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt debtorDebt)))
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hCommit : commitProductionTransferLiquidationSourceOrder scope key
      tokenId payerId env offered refund payout repayState seizeState
      debtorSupply debtorDebt = ok next) :
    StoredMarketsRawSlots scope.controller keys ids next.state.store nextBooks := by
  unfold commitProductionTransferLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterPayout, hPayout, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  have hInboundStored := StoredMarketsRawSlots.after_sacTransferOn
    scope.controller tokenId keys ids books env afterInbound
    _ _ offered hStored hTokenController hInbound
  have hRepayStored := StoredMarketsRawSlots.after_pool_state_write
    scope.controller scope.pool keys ids books key repayState
    hInboundStored hContracts hRepay
  have hRefundStored := StoredMarketsRawSlots.after_sacTransferOn
    scope.controller tokenId keys ids books afterRepay afterRefund
    _ _ refund hRepayStored hTokenController hRefund
  have hSeizeStored := StoredMarketsRawSlots.after_pool_state_write
    scope.controller scope.pool keys ids books key seizeState
    hRefundStored hContracts hSeize
  have hPayoutStored := StoredMarketsRawSlots.after_sacTransferOn
    scope.controller tokenId keys ids books afterSeize afterPayout
    _ _ payout hSeizeStored hTokenController hPayout
  exact StoredMarketsRawSlots.after_controller_map_writes
    scope.controller keys ids books nextBooks account scope.account
    afterPayout afterSupply next debtorSupply debtorDebt hPayoutStored
    hIds hAccount hOtherBooks hSelectedBooks hSupplyReadable
    hDebtReadable hSupply hDebt

/-- Extracted transfer-mode repayment and liquidation withdrawal reconcile
against the complete raw-slot book with only the debtor's decoded maps. The
cash equations here supply the two storage-gate cash premises above. -/
theorem transfer_liquidation_same_market_slot_reconciles
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (account : Fin accounts)
    (repayAction : types.pool.PoolAction)
    (withdrawEntry : types.pool.PoolWithdrawEntry)
    (repay : ops.repay.RepayOutcome)
    (withdraw : ops.withdraw.WithdrawOutcome)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hAccount : ids account = scope.account)
    (hSupplyStore : rawSupplyOfStore before.env.state.store
      scope.controller scope.account = ok oldSupply)
    (hDebtStore : rawDebtOfStore before.env.state.store
      scope.controller scope.account = ok oldDebt)
    (hRepaySync : ops.synced_market () repayAction.hub_asset =
      ok (before.caches market))
    (hWithdrawSync : ops.synced_market () withdrawEntry.action.hub_asset =
      ok repay.cache)
    (hDebtPosition : repayAction.position.scaled_amount.val =
      projectedShare (productionPositionKey (keys market))
        (projectRawDebt oldDebt))
    (hSupplyPosition : withdrawEntry.action.position.scaled_amount.val =
      projectedShare (productionPositionKey (keys market))
        (projectRawSupply oldSupply))
    (hRepay : ops.repay.accounting () repayAction = ok repay)
    (hWithdraw : ops.withdraw.accounting () true withdrawEntry = ok withdraw) :
    withdraw.snapshot = snapOf withdraw.cache ∧
    PoolInv withdraw.cache ∧
    SharesReconcile withdraw.cache
      (Function.update (before.books market) account
        (withdraw.mutation.position.scaled_amount.val,
          repay.mutation.position.scaled_amount.val)) ∧
    repay.cache.cash.val = (before.caches market).cash.val +
      repay.mutation.actual_amount.val ∧
    withdraw.cache.cash.val = (before.caches market).cash.val +
      repay.mutation.actual_amount.val - withdraw.net_transfer.val ∧
    repayAction.amount.val = repay.mutation.actual_amount.val +
      repay.overpayment.val ∧
    (∀ other, before.books other account =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply oldSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt oldDebt))) := by
  have hOld := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids before.books before.env.state.store account
    oldSupply oldDebt hBefore.controller
    (hAccount ▸ hSupplyStore) (hAccount ▸ hDebtStore)
  have hDebtBook : repayAction.position.scaled_amount.val =
      (before.books market account).2 :=
    hDebtPosition.trans (congrArg Prod.snd (hOld market)).symm
  have hSupplyBook : withdrawEntry.action.position.scaled_amount.val =
      (before.books market account).1 :=
    hSupplyPosition.trans (congrArg Prod.fst (hOld market)).symm
  have hLocal := transfer_liquidation_same_market_reconciles
    (before.caches market) (before.books market) account () ()
    repayAction withdrawEntry repay withdraw (hBefore.reconcile market)
    hRepaySync hWithdrawSync (hBefore.inv market)
    (hBefore.decimals market) hDebtBook hSupplyBook hRepay hWithdraw
  exact ⟨hLocal.1, hLocal.2.1, hLocal.2.2.1,
    hLocal.2.2.2.1, hLocal.2.2.2.2.1,
    hLocal.2.2.2.2.2, hOld⟩

/-- A source-ordered same-market transfer liquidation restores the full
reconciliation and persistent-slot invariant. The token movements have been
included in the host commit, so this transition can be chained with later
calls that load the resulting controller and pool slots. -/
theorem ProductionNetSettlementSlotInvariant.after_transfer_liquidation_source_order
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (account : Fin accounts)
    (tokenId payerId : Auth.ContractId) (next : EnvState)
    (offered refund payout : Int)
    (repayState seizeState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (finalCache : market_cache.Cache)
    (finalBook : AccountShareBook accounts)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hAccount : ids account = scope.account)
    (hLocal : SharesReconcile finalCache finalBook)
    (hFinalInv : PoolInv finalCache)
    (hFinalValue : ValueCeil finalCache)
    (hFinalParams : finalCache.params = (before.caches market).params)
    (hFinalRaw : rawStateOfCache finalCache = seizeState)
    (hOtherBook : ∀ other, other ≠ account →
      finalBook other = before.books market other)
    (hSelectedBook : ∀ other,
      (Function.update before.books market finalBook) other account =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply debtorSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt debtorDebt)))
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hCommit : commitProductionTransferLiquidationSourceOrder scope
      (keys market) tokenId payerId before.env offered refund payout
      repayState seizeState debtorSupply debtorDebt = ok next) :
    ProductionNetSettlementSlotInvariant scope keys ids
      ⟨Function.update before.caches market finalCache,
       Function.update before.books market finalBook, next⟩ := by
  have hOtherBooks : ∀ m other, other ≠ account →
      (Function.update before.books market finalBook) m other =
        before.books m other := by
    intro m other hOther
    by_cases hSame : m = market
    · subst m
      simpa only [Function.update_self] using hOtherBook other hOther
    · simp only [Function.update_of_ne hSame]
  have hController :=
    StoredMarketsRawSlots.after_transfer_liquidation_source_order
      scope keys ids before.books
      (Function.update before.books market finalBook) account
      (keys market) tokenId payerId before.env next offered refund payout
      repayState seizeState debtorSupply debtorDebt hBefore.controller
      hContracts hTokenController hIds hAccount hOtherBooks hSelectedBook
      hSupplyReadable hDebtReadable hCommit
  have hPool :=
    StoredProductionPoolCacheMarketsSlots.after_transfer_liquidation_source_order
      scope keys before.caches
      (Function.update before.caches market finalCache) market
      (keys market) tokenId payerId before.env next offered refund payout
      repayState seizeState debtorSupply debtorDebt hBefore.pool
      hContracts hTokenPool hKeys rfl
      (by intro other hOther
          simp only [Function.update_of_ne hOther])
      (by simp only [Function.update_self]; exact hFinalRaw) hCommit
  constructor
  · exact hBefore.reconcile.update market finalCache finalBook hLocal
  · exact hController
  · exact hPool
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self] using hFinalInv
    · simpa only [Function.update_of_ne hSame] using hBefore.inv other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self, hFinalParams] using
        hBefore.rates market
    · simpa only [Function.update_of_ne hSame] using hBefore.rates other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self] using hFinalValue
    · simpa only [Function.update_of_ne hSame] using hBefore.ceil other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self, hFinalParams] using
        hBefore.decimals market
    · simpa only [Function.update_of_ne hSame] using hBefore.decimals other

/-- In the source-ordered host model, extracted repayment and withdrawal determine the final
share book used by the storage transition. All other accounts and markets
retain their previous entries, so a second call can load the committed book. -/
theorem transfer_liquidation_same_market_source_order_slot_invariant
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (account : Fin accounts)
    (tokenId payerId : Auth.ContractId) (next : EnvState)
    (repayAction : types.pool.PoolAction)
    (withdrawEntry : types.pool.PoolWithdrawEntry)
    (repay : ops.repay.RepayOutcome)
    (withdraw : ops.withdraw.WithdrawOutcome)
    (oldSupply : RawSupplyMap) (oldDebt : RawDebtMap)
    (newSupply : RawSupplyPosition) (newDebt : RawDebtPosition)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hAccount : ids account = scope.account)
    (hSupplyStore : rawSupplyOfStore before.env.state.store
      scope.controller scope.account = ok oldSupply)
    (hDebtStore : rawDebtOfStore before.env.state.store
      scope.controller scope.account = ok oldDebt)
    (hRepaySync : ops.synced_market () repayAction.hub_asset =
      ok (before.caches market))
    (hWithdrawSync : ops.synced_market () withdrawEntry.action.hub_asset =
      ok repay.cache)
    (hDebtPosition : repayAction.position.scaled_amount.val =
      projectedShare (productionPositionKey (keys market))
        (projectRawDebt oldDebt))
    (hSupplyPosition : withdrawEntry.action.position.scaled_amount.val =
      projectedShare (productionPositionKey (keys market))
        (projectRawSupply oldSupply))
    (hRepay : ops.repay.accounting () repayAction = ok repay)
    (hWithdraw : ops.withdraw.accounting () true withdrawEntry = ok withdraw)
    (hNewSupply : newSupply.scaledAmount =
      withdraw.mutation.position.scaled_amount)
    (hNewDebt : newDebt.scaledAmount =
      repay.mutation.position.scaled_amount)
    (hFinalValue : ValueCeil withdraw.cache)
    (hFinalParams : withdraw.cache.params = (before.caches market).params)
    (hFinalRaw : rawStateOfCache withdraw.cache =
      rawStateOfSnapshot withdraw.snapshot)
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hCommit : commitProductionTransferLiquidationSourceOrder
      scope (keys market) tokenId payerId before.env
      repayAction.amount.val repay.overpayment.val withdraw.net_transfer.val
      (rawStateOfSnapshot repay.snapshot)
      (rawStateOfSnapshot withdraw.snapshot)
      (replaceRawSupply (productionPositionKey (keys market))
        newSupply oldSupply)
      (replaceRawDebt (productionPositionKey (keys market))
        newDebt oldDebt) = ok next) :
    ProductionNetSettlementSlotInvariant scope keys ids
      ⟨Function.update before.caches market withdraw.cache,
       Function.update before.books market
         (Function.update (before.books market) account
           (withdraw.mutation.position.scaled_amount.val,
            repay.mutation.position.scaled_amount.val)), next⟩ := by
  obtain ⟨_, hFinalInv, hLocal, _, _, _, hOld⟩ :=
    transfer_liquidation_same_market_slot_reconciles scope keys ids
      before market account repayAction withdrawEntry repay withdraw
      oldSupply oldDebt hBefore hAccount hSupplyStore hDebtStore
      hRepaySync hWithdrawSync hDebtPosition hSupplyPosition hRepay hWithdraw
  have hKeysPlain : Function.Injective keys := by
    intro a b hEq
    exact hKeys (congrArg productionPoolStateCodec.encodeKey hEq)
  have hSelected := transfer_replacement_next_book_matches_maps
    keys before.books market account oldSupply oldDebt newSupply newDebt
    (withdraw.mutation.position.scaled_amount.val,
      repay.mutation.position.scaled_amount.val)
    hKeysPlain hOld (by rw [hNewSupply, hNewDebt])
  apply ProductionNetSettlementSlotInvariant.after_transfer_liquidation_source_order
    scope keys ids before market account tokenId payerId next
    repayAction.amount.val repay.overpayment.val withdraw.net_transfer.val
    (rawStateOfSnapshot repay.snapshot)
    (rawStateOfSnapshot withdraw.snapshot)
    (replaceRawSupply (productionPositionKey (keys market))
      newSupply oldSupply)
    (replaceRawDebt (productionPositionKey (keys market))
      newDebt oldDebt)
    withdraw.cache
    (Function.update (before.books market) account
      (withdraw.mutation.position.scaled_amount.val,
        repay.mutation.position.scaled_amount.val))
    hBefore hContracts hTokenController hTokenPool hKeys hIds hAccount
    hLocal hFinalInv hFinalValue hFinalParams hFinalRaw
    (by intro other hOther
        simp only [Function.update_of_ne hOther])
    hSelected hSupplyReadable hDebtReadable hCommit

/-- Source and host premises for one same-market transfer liquidation. The
witness contains the extracted repayment and withdrawal results and the
ordered financial host commit, rather than a pre-proved accounting outcome. -/
structure ProductionSameMarketTransferWitness
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets)
    (before : ProductionNetSettlementState markets accounts) where
  account : Fin accounts
  payerId : Auth.ContractId
  next : EnvState
  repayAction : types.pool.PoolAction
  withdrawEntry : types.pool.PoolWithdrawEntry
  repay : ops.repay.RepayOutcome
  withdraw : ops.withdraw.WithdrawOutcome
  oldSupply : RawSupplyMap
  oldDebt : RawDebtMap
  newSupply : RawSupplyPosition
  newDebt : RawDebtPosition
  payerPool : payerId ≠ scope.pool
  tokenMarket : (keys market).asset =
    (.contract tokenId : StellarAsset.Address).value
  accountId : ids account = scope.account
  supplyStored : rawSupplyOfStore before.env.state.store
    scope.controller scope.account = ok oldSupply
  debtStored : rawDebtOfStore before.env.state.store
    scope.controller scope.account = ok oldDebt
  repaySync : ops.synced_market () repayAction.hub_asset =
    ok (before.caches market)
  withdrawSync : ops.synced_market () withdrawEntry.action.hub_asset =
    ok repay.cache
  debtPosition : repayAction.position.scaled_amount.val =
    projectedShare (productionPositionKey (keys market))
      (projectRawDebt oldDebt)
  supplyPosition : withdrawEntry.action.position.scaled_amount.val =
    projectedShare (productionPositionKey (keys market))
      (projectRawSupply oldSupply)
  repayOk : ops.repay.accounting () repayAction = ok repay
  withdrawOk : ops.withdraw.accounting () true withdrawEntry = ok withdraw
  newSupplyMatches : newSupply.scaledAmount =
    withdraw.mutation.position.scaled_amount
  newDebtMatches : newDebt.scaledAmount =
    repay.mutation.position.scaled_amount
  finalValue : ValueCeil withdraw.cache
  finalParams : withdraw.cache.params = (before.caches market).params
  finalRaw : rawStateOfCache withdraw.cache =
    rawStateOfSnapshot withdraw.snapshot
  supplyReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite
  debtReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey scope.account⟩ = some .readWrite
  commit : commitProductionTransferLiquidationSourceOrder
    scope (keys market) tokenId payerId before.env
    repayAction.amount.val repay.overpayment.val withdraw.net_transfer.val
    (rawStateOfSnapshot repay.snapshot)
    (rawStateOfSnapshot withdraw.snapshot)
    (replaceRawSupply (productionPositionKey (keys market))
      newSupply oldSupply)
    (replaceRawDebt (productionPositionKey (keys market))
      newDebt oldDebt) = ok next

def ProductionSameMarketTransferWitness.nextState
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64} {tokenId : Auth.ContractId}
    {market : Fin markets}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSameMarketTransferWitness scope keys ids tokenId market before) :
    ProductionNetSettlementState markets accounts :=
  ⟨Function.update before.caches market w.withdraw.cache,
   Function.update before.books market
     (Function.update (before.books market) w.account
       (w.withdraw.mutation.position.scaled_amount.val,
        w.repay.mutation.position.scaled_amount.val)), w.next⟩

theorem ProductionSameMarketTransferWitness.preserves_slot_invariant
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64} {tokenId : Auth.ContractId}
    {market : Fin markets}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSameMarketTransferWitness scope keys ids tokenId market before)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids) :
    ProductionNetSettlementSlotInvariant scope keys ids w.nextState := by
  exact transfer_liquidation_same_market_source_order_slot_invariant
    scope keys ids before market w.account tokenId w.payerId w.next
    w.repayAction w.withdrawEntry w.repay w.withdraw
    w.oldSupply w.oldDebt w.newSupply w.newDebt hBefore hContracts
    hTokenController hTokenPool hKeys hIds w.accountId w.supplyStored
    w.debtStored w.repaySync w.withdrawSync w.debtPosition
    w.supplyPosition w.repayOk w.withdrawOk w.newSupplyMatches
    w.newDebtMatches w.finalValue w.finalParams w.finalRaw
    w.supplyReadable w.debtReadable w.commit

theorem ProductionSameMarketTransferWitness.preserves_cash_backing
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64} {tokenId : Auth.ContractId}
    {market : Fin markets}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSameMarketTransferWitness scope keys ids tokenId market before)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (_hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hBacked : (before.caches market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool) :
    (w.nextState.caches market).cash.val ≤
      sacBalOf tokenId w.nextState.env.state.store scope.pool ∧
    sacBalOf tokenId w.nextState.env.state.store w.payerId =
      sacBalOf tokenId before.env.state.store w.payerId -
        w.repay.mutation.actual_amount.val + w.withdraw.net_transfer.val ∧
    sacBalOf tokenId w.nextState.env.state.store scope.pool =
      sacBalOf tokenId before.env.state.store scope.pool +
        w.repay.mutation.actual_amount.val - w.withdraw.net_transfer.val := by
  obtain ⟨hWithdrawSnapshot, _, _, hRepayCash, hFinalCash,
    hRefund, _⟩ := transfer_liquidation_same_market_slot_reconciles
      scope keys ids before market w.account w.repayAction w.withdrawEntry
      w.repay w.withdraw w.oldSupply w.oldDebt hBefore w.accountId
      w.supplyStored w.debtStored w.repaySync w.withdrawSync
      w.debtPosition w.supplyPosition w.repayOk w.withdrawOk
  have hDebtBook : w.repayAction.position.scaled_amount.val =
      (before.books market w.account).2 := by
    have hOld := StoredMarketsRawSlots.selected_matches_raw_maps
      scope.controller keys ids before.books before.env.state.store
      w.account w.oldSupply w.oldDebt hBefore.controller
      (w.accountId ▸ w.supplyStored) (w.accountId ▸ w.debtStored)
    exact w.debtPosition.trans (congrArg Prod.snd (hOld market)).symm
  obtain ⟨hRepaySnapshot, hRepayInv, _, _, _⟩ := (repay_reconciles () w.repayAction
    (before.caches market) (before.books market) w.account
    (hBefore.reconcile market) w.repaySync (hBefore.inv market)
    (hBefore.decimals market) hDebtBook w.repay w.repayOk)
  have hRepayBound := repay_summary_holds_nofit () w.repayAction
    (before.caches market) w.repaySync (hBefore.inv market)
    (hBefore.decimals market) w.repay w.repayOk
  have hRefundNonneg : 0 ≤ w.repay.overpayment.val := by omega
  have hRepayParams := repay_preserves_params () w.repayAction
    (before.caches market) w.repay w.repaySync (hBefore.inv market)
    (hBefore.decimals market) w.repayOk
  have hRepayDecimals : w.repay.cache.params.asset_decimals.val ≤ 18 := by
    rw [hRepayParams]
    exact hBefore.decimals market
  have hWithdrawFit := withdraw_fit_of_ok () true w.withdrawEntry
    w.repay.cache w.withdrawSync w.withdraw w.withdrawOk
  have hWithdrawSpec := withdraw_accounting_spec () true w.withdrawEntry
    w.repay.cache w.withdrawSync hRepayInv hRepayDecimals
    hWithdrawFit w.withdraw w.withdrawOk
  dsimp only at hWithdrawSpec
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, hPayoutNonneg, _⟩ :=
    hWithdrawSpec
  have hRepayStateCash :
      (rawStateOfSnapshot w.repay.snapshot).cash.val =
        w.repay.cache.cash.val := by
    rw [hRepaySnapshot]
    rfl
  have hSeizeStateCash :
      (rawStateOfSnapshot w.withdraw.snapshot).cash.val =
        w.withdraw.cache.cash.val := by
    rw [hWithdrawSnapshot]
    rfl
  have hActual : w.repay.mutation.actual_amount.val =
      w.repayAction.amount.val - w.repay.overpayment.val := by omega
  have hSeizeCash : w.withdraw.cache.cash.val =
      (before.caches market).cash.val +
        w.repay.mutation.actual_amount.val -
        w.withdraw.net_transfer.val := hFinalCash
  obtain ⟨_, _, _, _, _, _, _, _, hCash, hPool⟩ :=
    transfer_liquidation_source_order_cash_gates scope (keys market)
      tokenId w.payerId before.env w.next w.repayAction.amount.val
      w.repay.overpayment.val w.withdraw.net_transfer.val
      w.repay.mutation.actual_amount.val (before.caches market).cash.val
      (rawStateOfSnapshot w.repay.snapshot)
      (rawStateOfSnapshot w.withdraw.snapshot)
      (replaceRawSupply (productionPositionKey (keys market))
        w.newSupply w.oldSupply)
      (replaceRawDebt (productionPositionKey (keys market))
        w.newDebt w.oldDebt)
      hTokenPool hTokenController w.payerPool w.tokenMarket hBacked
      hActual hRefundNonneg hPayoutNonneg
      (by rw [hRepayStateCash]; exact hRepayCash)
      (by rw [hSeizeStateCash]; exact hSeizeCash) w.commit
  have hPayer := transfer_liquidation_source_order_payer_balance_delta
    scope (keys market) tokenId w.payerId before.env w.next
    w.repayAction.amount.val w.repay.overpayment.val
    w.withdraw.net_transfer.val w.repay.mutation.actual_amount.val
    (rawStateOfSnapshot w.repay.snapshot)
    (rawStateOfSnapshot w.withdraw.snapshot)
    (replaceRawSupply (productionPositionKey (keys market))
      w.newSupply w.oldSupply)
    (replaceRawDebt (productionPositionKey (keys market))
      w.newDebt w.oldDebt)
    hTokenPool hTokenController w.payerPool hActual w.commit
  rw [← w.finalRaw] at hCash
  exact ⟨by simpa only [ProductionSameMarketTransferWitness.nextState,
      Function.update_self, rawStateOfCache] using hCash,
    hPayer, hPool⟩

theorem ProductionSameMarketTransferWitness.preserves_ctx
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64} {tokenId : Auth.ContractId}
    {market : Fin markets}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSameMarketTransferWitness scope keys ids tokenId market before) :
    w.nextState.env.ctx = before.env.ctx := by
  have hOrdered := w.commit
  unfold commitProductionTransferLiquidationSourceOrder at hOrdered
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hOrdered
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterPayout, hPayout, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSupply, hSupply, hDebt⟩ := result_bind_ok hCommit
  calc
    w.nextState.env.ctx = w.next.ctx := rfl
    _ = afterSupply.ctx := writeRawDebt_preserves_ctx hDebt
    _ = afterPayout.ctx := writeRawSupply_preserves_ctx hSupply
    _ = afterSeize.ctx := (sacTransferOn_elim hPayout).1
    _ = afterRefund.ctx := storageSetOn_preserves_ctx hSeize
    _ = afterRepay.ctx := (sacTransferOn_elim hRefund).1
    _ = afterInbound.ctx := storageSetOn_preserves_ctx hRepay
    _ = before.env.ctx := (sacTransferOn_elim hInbound).1

/-- Any finite chain of successful transfer liquidations on the same market
retains the complete slot invariant and the SAC cash gate. -/
inductive ProductionSameMarketTransferTrace
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionSameMarketTransferTrace scope keys ids
      tokenId market state state
  | cons {before after}
      (step : ProductionSameMarketTransferWitness scope keys ids
        tokenId market before)
      (tail : ProductionSameMarketTransferTrace scope keys ids
        tokenId market step.nextState after) :
      ProductionSameMarketTransferTrace scope keys ids tokenId market
        before after

theorem ProductionSameMarketTransferTrace.preserves_slot_and_cash
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hBacked : (before.caches market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (trace : ProductionSameMarketTransferTrace scope keys ids tokenId market
      before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    (after.caches market).cash.val ≤
      sacBalOf tokenId after.env.state.store scope.pool := by
  induction trace with
  | nil => exact ⟨hBefore, hBacked⟩
  | cons step tail ih =>
      have hStepInv := step.preserves_slot_invariant hBefore hContracts
        hTokenController hTokenPool hKeys hIds
      have hStepCash := step.preserves_cash_backing hBefore hContracts
        hTokenController hTokenPool hBacked
      exact ih hStepInv hStepCash.1

/-- A finite sequence of same-market transfer liquidations with its exact
aggregate pool receipt minus collateral payout. Refunds are already excluded
from each step's actual debt receipt. -/
inductive ProductionSameMarketTransferFlow
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Int → Prop where
  | nil (state) : ProductionSameMarketTransferFlow scope keys ids tokenId
      market state state 0
  | cons {before after net}
      (step : ProductionSameMarketTransferWitness scope keys ids
        tokenId market before)
      (tail : ProductionSameMarketTransferFlow scope keys ids
        tokenId market step.nextState after net) :
      ProductionSameMarketTransferFlow scope keys ids tokenId market
        before after
        (step.repay.mutation.actual_amount.val -
          step.withdraw.net_transfer.val + net)

/-- Every transfer trace has an exact aggregate pool flow witness. -/
theorem ProductionSameMarketTransferTrace.has_pool_flow
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets)
    (before after : ProductionNetSettlementState markets accounts)
    (trace : ProductionSameMarketTransferTrace scope keys ids tokenId market
      before after) :
    ∃ net, ProductionSameMarketTransferFlow scope keys ids tokenId market
      before after net := by
  induction trace with
  | nil => exact ⟨0, .nil _⟩
  | cons step tail ih =>
      obtain ⟨net, hTail⟩ := ih
      exact ⟨step.repay.mutation.actual_amount.val -
        step.withdraw.net_transfer.val + net, .cons step hTail⟩

/-- The final SAC pool balance is the initial balance plus the exact sum of
actual debt receipts less collateral payouts for every successful step. -/
theorem ProductionSameMarketTransferFlow.pool_balance_delta
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets)
    (before after : ProductionNetSettlementState markets accounts)
    (net : Int)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hBacked : (before.caches market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (flow : ProductionSameMarketTransferFlow scope keys ids tokenId market
      before after net) :
    sacBalOf tokenId after.env.state.store scope.pool =
      sacBalOf tokenId before.env.state.store scope.pool + net := by
  induction flow with
  | nil => omega
  | cons step tail ih =>
      have hStepInv := step.preserves_slot_invariant hBefore hContracts
        hTokenController hTokenPool hKeys hIds
      have hStepCash := step.preserves_cash_backing hBefore hContracts
        hTokenController hTokenPool hBacked
      have hTail := ih hStepInv hStepCash.1
      rw [hTail, hStepCash.2.2]
      omega

/-- A mixed trace may interleave settlement/index/clock segments, credit
liquidations, and source-ordered transfer liquidations on any market. -/
inductive ProductionAccountingTraceWithLiquidations
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionAccountingTraceWithLiquidations scope keys ids
      state state
  | segment {before middle after}
      (existing : ProductionAccountingTraceWithCredit scope keys ids
        before middle)
      (tail : ProductionAccountingTraceWithLiquidations scope keys ids
        middle after) :
      ProductionAccountingTraceWithLiquidations scope keys ids before after
  | transfer {before after} (tokenId : Auth.ContractId)
      (market : Fin markets)
      (step : ProductionSameMarketTransferWitness scope keys ids tokenId
        market before)
      (hTokenController : scope.controller ≠ tokenId)
      (hTokenPool : scope.pool ≠ tokenId)
      (tail : ProductionAccountingTraceWithLiquidations scope keys ids
        step.nextState after) :
      ProductionAccountingTraceWithLiquidations scope keys ids before after

/-- Complete controller and pool slot accounting survives any finite mixed
trace of the modeled operations, with fresh-call footprints preserved. -/
theorem ProductionAccountingTraceWithLiquidations.preserves_slot_invariant
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithLiquidations scope keys ids
      before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    after.env.ctx = before.env.ctx := by
  induction trace with
  | nil => exact ⟨hBefore, rfl⟩
  | @segment before middle after existing tail ih =>
      have hSegment := ProductionAccountingTraceWithCredit.preserves_slot_invariant
        scope keys ids before middle hContracts hKeys hPoolKeys hIds
        hBefore hSupplyReadable hDebtReadable existing
      have hSupplyMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hSegment.2]
        exact hSupplyReadable
      have hDebtMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hSegment.2]
        exact hDebtReadable
      obtain ⟨hFinal, hCtxFinal⟩ := ih hSegment.1
        hSupplyMiddle hDebtMiddle
      exact ⟨hFinal, hCtxFinal.trans hSegment.2⟩
  | @transfer before after tokenId market step hTokenController hTokenPool
      tail ih =>
      have hMiddle := step.preserves_slot_invariant hBefore hContracts
        hTokenController hTokenPool hPoolKeys hIds
      have hCtxMiddle := step.preserves_ctx
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hDebtReadable
      obtain ⟨hFinal, hCtxFinal⟩ := ih hMiddle
        hSupplyMiddle hDebtMiddle
      exact ⟨hFinal, hCtxFinal.trans hCtxMiddle⟩

/-- After any finite mixed trace, a fresh transaction can read the last
committed pool cache and any account's raw share pair using only their three
persistent slots. This includes repeated transfer and credit liquidations. -/
theorem ProductionAccountingTraceWithLiquidations.next_call_reads
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (before after : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hBefore : ProductionNetSettlementSlotInvariant scope keys
      allAccountIds before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithLiquidations scope keys
      allAccountIds before after)
    (hStore : nextCall.state.store = after.env.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (after.caches market) (after.caches market).current_timestamp =
      ok (some (after.caches market)) ∧
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (after.books market i) := by
  have hAfter := (ProductionAccountingTraceWithLiquidations.preserves_slot_invariant
    scope keys allAccountIds before after hContracts hKeys hPoolKeys
    allAccountIds_injective hBefore hSupplyReadable hDebtReadable trace).1
  exact ProductionNetSettlementSlotInvariant.next_call_reads
    scope keys after nextCall market id hAfter hStore
    hNextPool hNextSupply hNextDebt

/-- A net settlement changes share claims and accrual indexes while leaving
every market cash field and every SAC balance unchanged. This uses the
footprint-independent controller book for its extracted share premises. -/
theorem ProductionNetSettlementWitness.preserves_cash_and_sac_slots
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {state : ProductionNetSettlementState markets accounts}
    (w : ProductionNetSettlementWitness scope keys ids state)
    (tokenId : Auth.ContractId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids state)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hSupplyReadable : state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      state.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite) :
    (∀ market, (w.nextState.caches market).cash =
      (state.caches market).cash) ∧
    (∀ owner, sacBalOf tokenId w.nextState.env.state.store owner =
      sacBalOf tokenId state.env.state.store owner) := by
  have hRead := readProductionSettlement_side_reads scope w.key state.env
    w.oldSupply w.oldDebt (rawStateOfCache (state.caches w.market)) w.read
  have hSupplyStore : rawSupplyOfStore state.env.state.store
      scope.controller scope.account = ok w.oldSupply :=
    (readRawSupply_eq_store_of_readable state.env scope.controller
      scope.account hSupplyReadable).symm.trans hRead.1
  have hDebtStore : rawDebtOfStore state.env.state.store
      scope.controller scope.account = ok w.oldDebt :=
    (readRawDebt_eq_store_of_readable state.env scope.controller
      scope.account hDebtReadable).symm.trans hRead.2.1
  have hOld := StoredMarketsRawSlots.selected_matches_raw_maps
    scope.controller keys ids state.books state.env.state.store
    w.account w.oldSupply w.oldDebt hBefore.controller
    (w.account_eq ▸ hSupplyStore) (w.account_eq ▸ hDebtStore)
  have hOldMarket : state.books w.market w.account =
      (projectedShare (productionPositionKey w.key)
        (projectRawSupply w.oldSupply),
       projectedShare (productionPositionKey w.key)
        (projectRawDebt w.oldDebt)) := by
    simpa only [← w.key_eq] using hOld w.market
  have hSupplyBook : w.entry.supply_position.scaled_amount.val =
      (state.books w.market w.account).1 :=
    w.entry_supply.trans (congrArg Prod.fst hOldMarket).symm
  have hDebtBook : w.entry.debt_position.scaled_amount.val =
      (state.books w.market w.account).2 :=
    w.entry_debt.trans (congrArg Prod.snd hOldMarket).symm
  obtain ⟨_, _, _, _, hCash, _, _⟩ :=
    net_settle_after_accrual_reconciles
      (state.caches w.market) w.synced (state.books w.market)
      w.account w.entry w.result w.snapshot
      (hBefore.reconcile w.market) (hBefore.inv w.market)
      (hBefore.rates w.market) (hBefore.ceil w.market)
      (hBefore.decimals w.market) hSupplyBook hDebtBook w.sync w.settle
  constructor
  · intro other
    by_cases hSame : other = w.market
    · subst other
      simpa only [ProductionNetSettlementWitness.nextState,
        Function.update_self] using hCash
    · simp only [ProductionNetSettlementWitness.nextState,
        Function.update_of_ne hSame]
  · intro owner
    exact commitProductionSettlement_preserves_sacBal scope w.key
      state.env w.nextEnv
      (replaceRawSupply (productionPositionKey w.key) w.newSupply w.oldSupply)
      (replaceRawDebt (productionPositionKey w.key) w.newDebt w.oldDebt)
      (rawStateOfSnapshot w.snapshot) tokenId hTokenPool
      hTokenController w.commit owner

/-- Settlements, index batches, and clock refreshes preserve all market cash
fields and every SAC balance while maintaining the complete slot invariant. -/
theorem ProductionAccountingTrace.preserves_cash_and_sac_slots
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTrace scope keys ids before after) :
    (∀ market, (after.caches market).cash =
      (before.caches market).cash) ∧
    (∀ owner, sacBalOf tokenId after.env.state.store owner =
      sacBalOf tokenId before.env.state.store owner) := by
  induction trace with
  | nil => exact ⟨fun _ => rfl, fun _ => rfl⟩
  | settle w tail ih =>
      have hStep := w.preserves_cash_and_sac_slots tokenId hBefore
        hTokenPool hTokenController hSupplyReadable hDebtReadable
      have hMiddle := w.preserves_slot_invariant hBefore
        hContracts hKeys hIds hSupplyReadable hDebtReadable
      have hCtxMiddle := (w.preserves_slot_books hBefore.controller
        hContracts hKeys hIds hSupplyReadable hDebtReadable).2
      have hSupplyMiddle : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hSupplyReadable
      have hDebtMiddle : w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          w.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hDebtReadable
      obtain ⟨hCashTail, hSacTail⟩ := ih hMiddle
        hSupplyMiddle hDebtMiddle
      exact ⟨fun m => (hCashTail m).trans (hStep.1 m),
        fun owner => (hSacTail owner).trans (hStep.2 owner)⟩
  | @index state after nextEnv nextCaches batch step tail ih =>
      have hKeysEncoded : Function.Injective
          (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
        fun _ _ h => hKeys (productionPoolStateKey_injective h)
      have hMiddle := ProductionIndexBatchTrace.preserves_slot_invariant
        scope keys ids _ hContracts hKeysEncoded step hBefore
      have hStep := step.preserves_cash_and_sac scope.pool tokenId keys
        hTokenPool hBefore.inv hBefore.rates
      have hCtxMiddle := step.preserves_ctx
      have hSupplyMiddle : nextEnv.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          nextEnv.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hSupplyReadable
      have hDebtMiddle : nextEnv.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          nextEnv.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtxMiddle]
        exact hDebtReadable
      obtain ⟨hCashTail, hSacTail⟩ := ih hMiddle
        hSupplyMiddle hDebtMiddle
      exact ⟨fun m => (hCashTail m).trans (hStep.1 m),
        fun owner => (hSacTail owner).trans (hStep.2 owner)⟩
  | refresh market now hAdvance tail ih =>
      have hMiddle := ProductionNetSettlementSlotInvariant.withTime
        scope keys ids _ market now hBefore
      obtain ⟨hCashTail, hSacTail⟩ := ih hMiddle
        (by simpa only [ProductionNetSettlementState.withTime] using
          hSupplyReadable)
        (by simpa only [ProductionNetSettlementState.withTime] using
          hDebtReadable)
      exact ⟨fun m => (hCashTail m).trans (by
          by_cases hSame : m = market
          · subst m
            simp [ProductionNetSettlementState.withTime, cacheAtTime]
          · simp [ProductionNetSettlementState.withTime,
              Function.update_of_ne hSame]),
        fun owner => hSacTail owner⟩

/-- Repeated same-market transfers may be separated by any finite run of
settlements, index updates, and clock refreshes. The market and token are fixed
so that each transfer uses the same SAC cash-backing gate. -/
inductive ProductionAccountingTraceWithTransfer
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionAccountingTraceWithTransfer scope keys ids
      tokenId market state state
  | segment {before middle after}
      (step : ProductionAccountingTrace scope keys ids before middle)
      (tail : ProductionAccountingTraceWithTransfer scope keys ids tokenId
        market middle after) :
      ProductionAccountingTraceWithTransfer scope keys ids tokenId market
        before after
  | transfer {before after}
      (step : ProductionSameMarketTransferWitness scope keys ids tokenId
        market before)
      (tail : ProductionAccountingTraceWithTransfer scope keys ids tokenId
        market step.nextState after) :
      ProductionAccountingTraceWithTransfer scope keys ids tokenId market
        before after

/-- The complete stored-share invariant and SAC cash backing survive any
finite interleaving of no-money actions and same-market transfer liquidations. -/
theorem ProductionAccountingTraceWithTransfer.preserves_slot_and_cash
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hBacked : (before.caches market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithTransfer scope keys ids tokenId
      market before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    (after.caches market).cash.val ≤
      sacBalOf tokenId after.env.state.store scope.pool := by
  induction trace with
  | nil => exact ⟨hBefore, hBacked⟩
  | @segment before middle after step tail ih =>
      have hStep := step.preserves_slot_invariant scope keys ids before middle
        hContracts hKeys hIds hBefore hSupplyReadable hDebtReadable
      have hCash := step.preserves_cash_and_sac_slots scope keys ids tokenId
        before middle hContracts hKeys hIds hTokenPool hTokenController
        hBefore hSupplyReadable hDebtReadable
      have hBackedMiddle : (middle.caches market).cash.val ≤
          sacBalOf tokenId middle.env.state.store scope.pool := by
        rw [hCash.1 market, hCash.2 scope.pool]
        exact hBacked
      have hSupplyMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hSupplyReadable
      have hDebtMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hDebtReadable
      exact ih hStep.1 hBackedMiddle hSupplyMiddle hDebtMiddle
  | transfer step tail ih =>
      have hKeysEncoded : Function.Injective
          (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
        fun _ _ h => hKeys (productionPoolStateKey_injective h)
      have hStepInv := step.preserves_slot_invariant hBefore hContracts
        hTokenController hTokenPool hKeysEncoded hIds
      have hStepCash := step.preserves_cash_backing hBefore hContracts
        hTokenController hTokenPool hBacked
      have hCtx := step.preserves_ctx
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hDebtReadable
      exact ih hStepInv hStepCash.1 hSupplyMiddle hDebtMiddle

/-- Cash attributed to one SAC token across every enumerated market whose
stored asset key names that token. This avoids treating separate market cash
figures as independently backed by the same pool balance. -/
def tokenCashTotal {markets accounts : Nat}
    (keys : Fin markets → ProductionMarketKey)
    (tokenId : Auth.ContractId)
    (state : ProductionNetSettlementState markets accounts) : Int :=
  ((Finset.univ : Finset (Fin markets)).filter
    (fun m => (keys m).asset =
      (.contract tokenId : StellarAsset.Address).value)).sum
    (fun m => (state.caches m).cash.val)

private theorem sum_cache_cash_update {markets : Nat}
    (s : Finset (Fin markets)) (caches : Fin markets → market_cache.Cache)
    (market : Fin markets) (newCache : market_cache.Cache)
    (hMem : market ∈ s) :
    s.sum (fun m => ((Function.update caches market newCache) m).cash.val) =
      s.sum (fun m => (caches m).cash.val) -
        (caches market).cash.val + newCache.cash.val := by
  have hOther : (s.erase market).sum
      (fun m => ((Function.update caches market newCache) m).cash.val) =
      (s.erase market).sum (fun m => (caches m).cash.val) := by
    apply Finset.sum_congr rfl
    intro m hm
    rw [Function.update_of_ne (Finset.ne_of_mem_erase hm)]
  have hOld := Finset.sum_erase_add s (fun m => (caches m).cash.val) hMem
  have hNew := Finset.sum_erase_add s
    (fun m => ((Function.update caches market newCache) m).cash.val) hMem
  rw [Function.update_self] at hNew
  omega

/-- A source-ordered transfer changes total cash attributed to its token by
exactly the same net amount as the pool's SAC balance. The initial gate covers
the aggregate across markets, so one market cannot spend another's backing. -/
theorem ProductionSameMarketTransferWitness.preserves_token_cash_backing
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64} {tokenId : Auth.ContractId}
    {market : Fin markets}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSameMarketTransferWitness scope keys ids tokenId market before)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool) :
    tokenCashTotal keys tokenId w.nextState ≤
      sacBalOf tokenId w.nextState.env.state.store scope.pool ∧
    tokenCashTotal keys tokenId w.nextState =
      tokenCashTotal keys tokenId before +
        w.repay.mutation.actual_amount.val - w.withdraw.net_transfer.val := by
  let tokenMarkets := (Finset.univ : Finset (Fin markets)).filter
    (fun m => (keys m).asset =
      (.contract tokenId : StellarAsset.Address).value)
  have hMem : market ∈ tokenMarkets := by
    simp [tokenMarkets, w.tokenMarket]
  have hOneLeTotal : (before.caches market).cash.val ≤
      tokenCashTotal keys tokenId before := by
    unfold tokenCashTotal
    exact Finset.single_le_sum
      (fun m _ => (hBefore.inv m).cash) hMem
  have hOneBacked : (before.caches market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool :=
    hOneLeTotal.trans hBacked
  have hPool := (w.preserves_cash_backing hBefore hContracts
    hTokenController hTokenPool hOneBacked).2.2
  obtain ⟨_, _, _, _, hCashDelta, _, _⟩ :=
    transfer_liquidation_same_market_slot_reconciles
      scope keys ids before market w.account w.repayAction w.withdrawEntry
      w.repay w.withdraw w.oldSupply w.oldDebt hBefore w.accountId
      w.supplyStored w.debtStored w.repaySync w.withdrawSync
      w.debtPosition w.supplyPosition w.repayOk w.withdrawOk
  have hTotal : tokenCashTotal keys tokenId w.nextState =
      tokenCashTotal keys tokenId before +
        w.repay.mutation.actual_amount.val - w.withdraw.net_transfer.val := by
    unfold tokenCashTotal
    change tokenMarkets.sum
      (fun m => ((Function.update before.caches market w.withdraw.cache) m).cash.val) =
        tokenMarkets.sum (fun m => (before.caches m).cash.val) +
          w.repay.mutation.actual_amount.val - w.withdraw.net_transfer.val
    rw [sum_cache_cash_update tokenMarkets before.caches market
      w.withdraw.cache hMem]
    omega
  constructor
  · rw [hTotal, hPool]
    omega
  · exact hTotal

/-- No-money actions preserve the sum of cash for each token, even when that
token is used by several markets. -/
theorem ProductionAccountingTrace.preserves_token_cash
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTrace scope keys ids before after) :
    tokenCashTotal keys tokenId after = tokenCashTotal keys tokenId before ∧
    sacBalOf tokenId after.env.state.store scope.pool =
      sacBalOf tokenId before.env.state.store scope.pool := by
  obtain ⟨hCash, hSac⟩ := trace.preserves_cash_and_sac_slots
    scope keys ids tokenId before after hContracts hKeys hIds hTokenPool
    hTokenController hBefore hSupplyReadable hDebtReadable
  constructor
  · unfold tokenCashTotal
    apply Finset.sum_congr rfl
    intro m _
    exact congrArg (fun x => x.val) (hCash m)
  · exact hSac scope.pool

/-- The per-token aggregate cash gate holds after any finite interleaving of
settlement, index, clock and same-market transfer steps. In particular a
transfer cannot consume cash attributed to another market of the same token. -/
theorem ProductionAccountingTraceWithTransfer.preserves_token_cash_backing
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) (market : Fin markets)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithTransfer scope keys ids tokenId
      market before after) :
    tokenCashTotal keys tokenId after ≤
      sacBalOf tokenId after.env.state.store scope.pool := by
  induction trace with
  | nil => exact hBacked
  | @segment before middle after step tail ih =>
      have hStep := step.preserves_slot_invariant scope keys ids before middle
        hContracts hKeys hIds hBefore hSupplyReadable hDebtReadable
      have hCash := step.preserves_token_cash scope keys ids tokenId before
        middle hContracts hKeys hIds hTokenPool hTokenController hBefore
        hSupplyReadable hDebtReadable
      have hBackedMiddle : tokenCashTotal keys tokenId middle ≤
          sacBalOf tokenId middle.env.state.store scope.pool := by
        rw [hCash.1, hCash.2]
        exact hBacked
      have hSupplyMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hSupplyReadable
      have hDebtMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hDebtReadable
      exact ih hStep.1 hBackedMiddle hSupplyMiddle hDebtMiddle
  | transfer step tail ih =>
      have hKeysEncoded : Function.Injective
          (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
        fun _ _ h => hKeys (productionPoolStateKey_injective h)
      have hStepInv := step.preserves_slot_invariant hBefore hContracts
        hTokenController hTokenPool hKeysEncoded hIds
      have hStepCash := step.preserves_token_cash_backing hBefore hContracts
        hTokenController hTokenPool hBacked
      have hCtx := step.preserves_ctx
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hDebtReadable
      exact ih hStepInv hStepCash.1 hSupplyMiddle hDebtMiddle

/-- Final-state financial projection of one same-market credit liquidation.
It groups the measured receipt and refund before the pool/controller finalizer;
the deployed repayment pool write occurs between those transfers, so this
witness alone does not establish that intermediate commit gate. -/
structure ProductionCreditTokenWitness
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before : ProductionNetSettlementState markets accounts) where
  payerId : Auth.ContractId
  afterInbound : EnvState
  afterReceipt : EnvState
  offered : Int
  refund : Int
  actual : Int
  credit : ProductionCreditLiquidationWitness scope keys ids
    ⟨before.caches, before.books, afterReceipt⟩
  payerPool : payerId ≠ scope.pool
  tokenMarket : (keys credit.market).asset =
    (.contract tokenId : StellarAsset.Address).value
  actualEq : actual = offered - refund
  cashDelta : credit.finalCache.cash.val =
    (before.caches credit.market).cash.val + actual
  inbound : sacTransferOn before.env tokenId
    (.contract payerId) (.contract scope.pool) offered = ok afterInbound
  refundOk : sacTransferOn afterInbound tokenId
    (.contract scope.pool) (.contract payerId) refund = ok afterReceipt

def ProductionCreditTokenWitness.nextState
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {tokenId : Auth.ContractId}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionCreditTokenWitness scope keys ids tokenId before) :
    ProductionNetSettlementState markets accounts :=
  w.credit.nextState

/-- The measured credit receipt raises the sum of all cash for its token by
exactly the amount that reaches the pool net of refund; share credit moves no
collateral tokens. This uses the finalizer's explicit cash equation. -/
theorem ProductionCreditTokenWitness.preserves_token_cash_backing
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {tokenId : Auth.ContractId}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionCreditTokenWitness scope keys ids tokenId before)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool) :
    ProductionNetSettlementSlotInvariant scope keys ids w.nextState ∧
    tokenCashTotal keys tokenId w.nextState ≤
      sacBalOf tokenId w.nextState.env.state.store scope.pool ∧
    tokenCashTotal keys tokenId w.nextState =
      tokenCashTotal keys tokenId before + w.actual ∧
    sacBalOf tokenId w.nextState.env.state.store scope.pool =
      sacBalOf tokenId before.env.state.store scope.pool + w.actual ∧
    w.nextState.env.ctx = before.env.ctx := by
  let tokenMarkets := (Finset.univ : Finset (Fin markets)).filter
    (fun m => (keys m).asset =
      (.contract tokenId : StellarAsset.Address).value)
  have hMem : w.credit.market ∈ tokenMarkets := by
    simp [tokenMarkets, w.tokenMarket]
  have hOneLeTotal : (before.caches w.credit.market).cash.val ≤
      tokenCashTotal keys tokenId before := by
    unfold tokenCashTotal
    exact Finset.single_le_sum
      (fun m _ => (hBefore.inv m).cash) hMem
  have hOneBacked : (before.caches w.credit.market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool :=
    hOneLeTotal.trans hBacked
  have hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
    fun _ _ h => hKeys (productionPoolStateKey_injective h)
  have hCredit := w.credit.after_inbound_refund_accounted scope keys ids
    before w.afterInbound w.afterReceipt tokenId w.payerId w.offered
    w.refund w.actual hBefore hContracts hPoolKeys hIds hTokenController
    hTokenPool w.payerPool w.tokenMarket hOneBacked w.actualEq
    w.cashDelta w.inbound w.refundOk
  have hCashDelta : w.credit.finalCache.cash.val =
      (before.caches w.credit.market).cash.val + w.actual := w.cashDelta
  have hTotal : tokenCashTotal keys tokenId w.nextState =
      tokenCashTotal keys tokenId before + w.actual := by
    unfold tokenCashTotal
    change tokenMarkets.sum
      (fun m => ((Function.update before.caches w.credit.market
        w.credit.finalCache) m).cash.val) =
        tokenMarkets.sum (fun m => (before.caches m).cash.val) + w.actual
    rw [sum_cache_cash_update tokenMarkets before.caches w.credit.market
      w.credit.finalCache hMem]
    omega
  have hPool : sacBalOf tokenId w.nextState.env.state.store scope.pool =
      sacBalOf tokenId before.env.state.store scope.pool + w.actual :=
    hCredit.2.2.2.1
  refine ⟨hCredit.1, ?_, hTotal, hPool, hCredit.2.2.2.2⟩
  rw [hTotal, hPool]
  omega

/-- A token-specific financial trace with arbitrary market choices. Successful
credit and transfer liquidations may alternate with settlements, repeated-key
index batches, and clock refreshes. -/
inductive ProductionAccountingTraceWithTokenLiquidations
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionAccountingTraceWithTokenLiquidations scope
      keys ids tokenId state state
  | segment {before middle after}
      (step : ProductionAccountingTrace scope keys ids before middle)
      (tail : ProductionAccountingTraceWithTokenLiquidations scope keys ids
        tokenId middle after) :
      ProductionAccountingTraceWithTokenLiquidations scope keys ids tokenId
        before after
  | transfer {before after} (market : Fin markets)
      (step : ProductionSameMarketTransferWitness scope keys ids tokenId
        market before)
      (tail : ProductionAccountingTraceWithTokenLiquidations scope keys ids
        tokenId step.nextState after) :
      ProductionAccountingTraceWithTokenLiquidations scope keys ids tokenId
        before after
  | credit {before after}
      (step : ProductionCreditTokenWitness scope keys ids tokenId before)
      (tail : ProductionAccountingTraceWithTokenLiquidations scope keys ids
        tokenId step.nextState after) :
      ProductionAccountingTraceWithTokenLiquidations scope keys ids tokenId
        before after

/-- Successful mixed token-specific actions preserve stored share
reconciliation and the aggregate cash gate through any finite repetition,
including transfers and credits on different markets of one token. -/
theorem ProductionAccountingTraceWithTokenLiquidations.preserves_slot_and_token_cash
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithTokenLiquidations scope keys ids
      tokenId before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    tokenCashTotal keys tokenId after ≤
      sacBalOf tokenId after.env.state.store scope.pool := by
  induction trace with
  | nil => exact ⟨hBefore, hBacked⟩
  | @segment before middle after step tail ih =>
      have hStep := step.preserves_slot_invariant scope keys ids before middle
        hContracts hKeys hIds hBefore hSupplyReadable hDebtReadable
      have hCash := step.preserves_token_cash scope keys ids tokenId before
        middle hContracts hKeys hIds hTokenPool hTokenController hBefore
        hSupplyReadable hDebtReadable
      have hBackedMiddle : tokenCashTotal keys tokenId middle ≤
          sacBalOf tokenId middle.env.state.store scope.pool := by
        rw [hCash.1, hCash.2]
        exact hBacked
      have hSupplyMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hSupplyReadable
      have hDebtMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hDebtReadable
      exact ih hStep.1 hBackedMiddle hSupplyMiddle hDebtMiddle
  | transfer market step tail ih =>
      have hKeysEncoded : Function.Injective
          (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
        fun _ _ h => hKeys (productionPoolStateKey_injective h)
      have hStepInv := step.preserves_slot_invariant hBefore hContracts
        hTokenController hTokenPool hKeysEncoded hIds
      have hStepCash := step.preserves_token_cash_backing hBefore hContracts
        hTokenController hTokenPool hBacked
      have hCtx := step.preserves_ctx
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hDebtReadable
      exact ih hStepInv hStepCash.1 hSupplyMiddle hDebtMiddle
  | credit step tail ih =>
      have hStep := step.preserves_token_cash_backing hBefore hContracts
        hKeys hIds hTokenController hTokenPool hBacked
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2.2.2.2]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2.2.2.2]
        exact hDebtReadable
      exact ih hStep.1 hStep.2.1 hSupplyMiddle hDebtMiddle

/-- Financial write order of one same-market credit liquidation. The pool
commits repayment before refund, then commits fee-share seizure; the controller
persists the debtor and receiver maps after both pool calls. This projects the
financial slots for one leg, omitting authorization, planning, and events. -/
def commitProductionCreditLiquidationSourceOrder
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env : EnvState)
    (offered refund : Int)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) : Result EnvState := do
  let afterInbound ← sacTransferOn env tokenId
    (.contract payerId) (.contract scope.pool) offered
  let afterRepay ← storageSetOn afterInbound scope.pool
    productionPoolStateCodec key debtState
  let afterRefund ← sacTransferOn afterRepay tokenId
    (.contract scope.pool) (.contract payerId) refund
  let afterSeize ← storageSetOn afterRefund scope.pool
    productionPoolStateCodec key collateralState
  let afterDebtorSupply ← writeRawSupply afterSeize scope.controller
    scope.account debtorSupply
  let afterDebtorDebt ← writeRawDebt afterDebtorSupply scope.controller
    scope.account debtorDebt
  writeRawSupply afterDebtorDebt scope.controller receiver receiverSupply

/-- The source-ordered credit route preserves the exact net pool receipt and
backs both the repayment commit and the fee-share seizure commit. -/
theorem credit_liquidation_source_order_cash_gates
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund actual oldCash : Int)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (hOldBacked : oldCash ≤ sacBalOf tokenId env.state.store scope.pool)
    (hActual : actual = offered - refund)
    (hRefundNonneg : 0 ≤ refund)
    (hDebtCash : debtState.cash.val = oldCash + actual)
    (hCollateralCash : collateralState.cash.val = oldCash + actual)
    (hCommit : commitProductionCreditLiquidationSourceOrder scope receiver
      key tokenId payerId env offered refund debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    ∃ afterRepay afterRefund afterSeize : EnvState,
      rawPoolOfStore afterRepay.state.store scope.pool key =
        ok (some debtState) ∧
      debtState.cash.val ≤
        sacBalOf tokenId afterRepay.state.store scope.pool ∧
      debtState.cash.val ≤
        sacBalOf tokenId afterRefund.state.store scope.pool ∧
      rawPoolOfStore afterSeize.state.store scope.pool key =
        ok (some collateralState) ∧
      collateralState.cash.val ≤
        sacBalOf tokenId afterSeize.state.store scope.pool ∧
      collateralState.cash.val ≤
        sacBalOf tokenId next.state.store scope.pool ∧
      sacBalOf tokenId next.state.store scope.pool =
        sacBalOf tokenId env.state.store scope.pool + actual := by
  unfold commitProductionCreditLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  have hInboundPool :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).2.1
  have hRepayPool := storageSetOn_preserves_sacBal hTokenPool hRepay scope.pool
  have hRefundPool :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).1
  have hSeizePool := storageSetOn_preserves_sacBal hTokenPool hSeize scope.pool
  have hSupplyPool := writeRawSupply_preserves_sacBal afterSeize
    afterDebtorSupply scope.controller tokenId scope.account debtorSupply
    hTokenController hDebtorSupply scope.pool
  have hDebtPool := writeRawDebt_preserves_sacBal afterDebtorSupply
    afterDebtorDebt scope.controller tokenId scope.account debtorDebt
    hTokenController hDebtorDebt scope.pool
  have hReceiverPool := writeRawSupply_preserves_sacBal afterDebtorDebt
    next scope.controller tokenId receiver receiverSupply hTokenController
    hReceiverSupply scope.pool
  have hRepayBalance : sacBalOf tokenId afterRepay.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + offered := by
    rw [hRepayPool, hInboundPool]
  have hRefundBalance : sacBalOf tokenId afterRefund.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
    rw [hRefundPool, hRepayBalance, hActual]
    omega
  have hSeizeBalance : sacBalOf tokenId afterSeize.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
    rw [hSeizePool, hRefundBalance]
  have hFinalBalance : sacBalOf tokenId next.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
    rw [hReceiverPool, hDebtPool, hSupplyPool, hSeizeBalance]
  refine ⟨afterRepay, afterRefund, afterSeize,
    rawPoolOfStore_after_set afterInbound afterRepay scope.pool key
      debtState hRepay,
    ?_, ?_,
    rawPoolOfStore_after_set afterRefund afterSeize scope.pool key
      collateralState hSeize,
    ?_, ?_, hFinalBalance⟩
  · rw [hDebtCash, hRepayBalance]
    omega
  · rw [hDebtCash, hRefundBalance]
    omega
  · rw [hCollateralCash, hSeizeBalance]
    omega
  · rw [hCollateralCash, hFinalBalance]
    omega

/-- Source-ordered credit repayment and fee seizure leave every pool raw slot
equal to the corresponding final cache, including other markets that share
the same token. The refund is framed across pool state storage. -/
theorem StoredProductionPoolCacheMarketsSlots.after_credit_liquidation_source_order
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache)
    (market : Fin markets) (receiver : Std.U64)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund : Int)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (finalCache : market_cache.Cache)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hFinalRaw : rawStateOfCache finalCache = collateralState)
    (hCommit : commitProductionCreditLiquidationSourceOrder scope receiver
      (keys market) tokenId payerId env offered refund debtState
      collateralState debtorSupply debtorDebt receiverSupply = ok next) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys next.state.store
      (Function.update caches market finalCache) := by
  unfold commitProductionCreditLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  have hInboundStored := StoredProductionPoolCacheMarketsSlots.after_sacTransferOn
    scope.pool tokenId keys caches env afterInbound _ _ offered
    hStored hTokenPool hInbound
  let repaidCaches := Function.update caches market
    (cacheFromStoredRaw (caches market)
      (caches market).current_timestamp debtState)
  have hRepayStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterRepay.state.store repaidCaches := by
    apply StoredProductionPoolCacheMarketsSlots.after_pool_state_write
      scope.pool keys caches repaidCaches market afterInbound afterRepay
      debtState hInboundStored hKeys
    · intro other hOther
      simp only [repaidCaches, Function.update_of_ne hOther]
    · simp only [repaidCaches, Function.update_self]
      exact cacheFromStoredRaw_projects _ _ _
    · exact hRepay
  have hRefundStored := StoredProductionPoolCacheMarketsSlots.after_sacTransferOn
    scope.pool tokenId keys repaidCaches afterRepay afterRefund _ _ refund
    hRepayStored hTokenPool hRefund
  have hSeizeStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterSeize.state.store (Function.update caches market finalCache) := by
    apply StoredProductionPoolCacheMarketsSlots.after_pool_state_write
      scope.pool keys repaidCaches (Function.update caches market finalCache)
      market afterRefund afterSeize collateralState hRefundStored hKeys
    · intro other hOther
      simp only [Function.update_of_ne hOther, repaidCaches]
    · simp only [Function.update_self]
      exact hFinalRaw
    · exact hSeize
  intro other
  let poolSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys other)⟩
  have hSupplyFrame := rawSupplyWrite_store_frame hDebtorSupply poolSlot (by
    intro h
    exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtFrame := rawDebtWrite_store_frame hDebtorDebt poolSlot (by
    intro h
    exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hReceiverFrame := rawSupplyWrite_store_frame hReceiverSupply poolSlot (by
    intro h
    exact hContracts (congrArg Storage.Slot.contract h).symm)
  simpa only [rawPoolOfStore, poolSlot, hReceiverFrame, hDebtFrame,
    hSupplyFrame] using hSeizeStored other

/-- A later call reads the debtor and receiver's committed controller maps
and the final pool state after the source-ordered receipt, repayment write,
refund, fee seizure write, and controller writes. -/
theorem readProductionCreditLiquidation_after_source_order
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) {env next : EnvState}
    {offered refund : Int}
    {debtState collateralState : types.pool.PoolStateRaw}
    {debtorSupply : RawSupplyMap} {debtorDebt : RawDebtMap}
    {receiverSupply : RawSupplyMap}
    (hContracts : scope.controller ≠ scope.pool)
    (hAccounts : scope.account ≠ receiver)
    (hCommit : commitProductionCreditLiquidationSourceOrder scope receiver
      key tokenId payerId env offered refund debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    readProductionCreditCollateral scope receiver key next =
      ok (debtorSupply, receiverSupply, collateralState) ∧
    readRawDebt next scope.controller scope.account = ok debtorDebt := by
  unfold commitProductionCreditLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  have hPoolRead := readAt_after_set hSeize
    (productionPoolStateCodec_roundtrip collateralState)
  have hDebtorSupplyRead := readRawSupply_after_write hDebtorSupply
  have hDebtorDebtRead := readRawDebt_after_write hDebtorDebt
  have hReceiverSupplyRead := readRawSupply_after_write hReceiverSupply
  have hPoolAfterDebtorSupply := rawSupplyWrite_frame hDebtorSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolAfterDebtorDebt := rawDebtWrite_frame hDebtorDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSupplyAfterDebt := rawDebtWrite_frame hDebtorDebt
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey)
  have hSupplyAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      exact hAccounts (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hDebtAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.controller) (otherCodec := rawDebtCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hDebtorSupplyNext : readRawSupply next scope.controller scope.account =
      ok debtorSupply := by
    unfold readRawSupply at hDebtorSupplyRead ⊢
    rw [hSupplyAfterReceiver, hSupplyAfterDebt, hDebtorSupplyRead]
  have hDebtorDebtNext : readRawDebt next scope.controller scope.account =
      ok debtorDebt := by
    unfold readRawDebt at hDebtorDebtRead ⊢
    rw [hDebtAfterReceiver, hDebtorDebtRead]
  have hPoolNext : readAt next scope.pool productionPoolStateCodec key =
      ok (some collateralState) := by
    rw [hPoolAfterReceiver, hPoolAfterDebtorDebt,
      hPoolAfterDebtorSupply, hPoolRead]
  constructor
  · unfold readProductionCreditCollateral
    rw [hDebtorSupplyNext, bind_ok, hReceiverSupplyRead, bind_ok,
      hPoolNext, bind_ok]
  · exact hDebtorDebtNext

/-- Replacing one receiver supply map changes only that account's supply
shares in the complete controller book; its debt map and every other account
remain backed by the same raw slots. -/
theorem StoredMarketsRawSlots.after_receiver_supply_write
    {markets accounts : Nat} (controller : Auth.ContractId)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (books nextBooks : Fin markets → AccountShareBook accounts)
    (receiverAccount : Fin accounts) (receiver : Std.U64)
    (env next : EnvState)
    (receiverSupply : RawSupplyMap) (receiverDebt : RawDebtMap)
    (hStored : StoredMarketsRawSlots controller keys ids env.state.store books)
    (hIds : Function.Injective ids)
    (hReceiverId : ids receiverAccount = receiver)
    (hReceiverDebt : rawDebtOfStore env.state.store controller receiver =
      ok receiverDebt)
    (hOtherBooks : ∀ market other, other ≠ receiverAccount →
      nextBooks market other = books market other)
    (hReceiverBooks : ∀ market, nextBooks market receiverAccount =
      (projectedShare (productionPositionKey (keys market))
        (projectRawSupply receiverSupply),
       projectedShare (productionPositionKey (keys market))
        (projectRawDebt receiverDebt)))
    (hSupplyReadable : next.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiver⟩ =
        some .readOnly ∨
      next.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiver⟩ =
        some .readWrite)
    (hWrite : writeRawSupply env controller receiver receiverSupply = ok next) :
    StoredMarketsRawSlots controller keys ids next.state.store nextBooks := by
  have hSupplyRead := readRawSupply_after_write hWrite
  have hSupplyStore : rawSupplyOfStore next.state.store controller receiver =
      ok receiverSupply :=
    (readRawSupply_eq_store_of_readable next controller receiver
      hSupplyReadable).symm.trans hSupplyRead
  intro market other
  by_cases hSame : other = receiverAccount
  · subst other
    have hDebtFrame := rawSupplyWrite_store_frame hWrite
      (⟨controller, .persistent, rawDebtCodec.encodeKey receiver⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) (by
          intro h
          have hKey := congrArg Storage.Slot.key h
          simp [rawSupplyCodec, rawDebtCodec,
            StorageCodecs.taggedKey] at hKey
          exact (by decide : "BorrowPositions".toByteArray ≠
            "SupplyPositions".toByteArray) hKey)
    have hDebtStore : rawDebtOfStore next.state.store controller receiver =
        ok receiverDebt := by
      simpa only [rawDebtOfStore, hDebtFrame] using hReceiverDebt
    simpa only [accountSharesOfStore, hReceiverId, hSupplyStore,
      hDebtStore, bind_ok] using congrArg ok (hReceiverBooks market).symm
  · have hDifferent : ids other ≠ receiver := by
      intro hEq
      exact hSame (hIds (hEq.trans hReceiverId.symm))
    let supplySlot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨controller, .persistent, rawSupplyCodec.encodeKey (ids other)⟩
    let debtSlot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨controller, .persistent, rawDebtCodec.encodeKey (ids other)⟩
    have hSupplyFrame := rawSupplyWrite_store_frame hWrite supplySlot (by
      intro hEq
      exact hDifferent (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key hEq)))
    have hDebtFrame := rawSupplyWrite_store_frame hWrite debtSlot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
    simpa only [accountSharesOfStore, rawSupplyOfStore, rawDebtOfStore,
      supplySlot, debtSlot, hSupplyFrame, hDebtFrame,
      hOtherBooks market other hSame] using hStored market other

/-- Neither token movement nor pool writes nor the debtor's map writes
change the receiver's debt map in a source-ordered credit liquidation. -/
theorem rawDebtOfStore_after_credit_source_order_receiver
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund : Int)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hAccounts : receiver ≠ scope.account)
    (hCommit : commitProductionCreditLiquidationSourceOrder scope receiver
      key tokenId payerId env offered refund debtState collateralState
      debtorSupply debtorDebt receiverSupply = ok next) :
    rawDebtOfStore next.state.store scope.controller receiver =
      rawDebtOfStore env.state.store scope.controller receiver := by
  unfold commitProductionCreditLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  let debtSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨scope.controller, .persistent, rawDebtCodec.encodeKey receiver⟩
  have hInboundFrame := sacTransferOn_preserves_non_sac_slots hInbound
    debtSlot (by simp [debtSlot]) (by
      intro owner hEq
      exact hTokenController (congrArg Storage.Slot.contract hEq))
  have hRepayFrame := storageSetOn_preserves_other_slots hRepay
    debtSlot (by
      intro hEq
      exact hContracts (congrArg Storage.Slot.contract hEq))
  have hRefundFrame := sacTransferOn_preserves_non_sac_slots hRefund
    debtSlot (by simp [debtSlot]) (by
      intro owner hEq
      exact hTokenController (congrArg Storage.Slot.contract hEq))
  have hSeizeFrame := storageSetOn_preserves_other_slots hSeize
    debtSlot (by
      intro hEq
      exact hContracts (congrArg Storage.Slot.contract hEq))
  have hDebtorSupplyFrame := rawSupplyWrite_store_frame hDebtorSupply
    debtSlot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hDebtorDebtFrame := rawDebtWrite_store_frame hDebtorDebt
    debtSlot (by
      intro hEq
      exact hAccounts (rawDebtCodec_key_injective
        (congrArg Storage.Slot.key hEq)))
  have hReceiverSupplyFrame := rawSupplyWrite_store_frame hReceiverSupply
    debtSlot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey)
  have hSlotEq : next.state.store debtSlot = env.state.store debtSlot :=
    hReceiverSupplyFrame.trans (hDebtorDebtFrame.trans
      (hDebtorSupplyFrame.trans (hSeizeFrame.trans
        (hRefundFrame.trans (hRepayFrame.trans hInboundFrame)))))
  simpa only [rawDebtOfStore, debtSlot, hSlotEq]

/-- Source-ordered same-market credit liquidation restores the complete
controller-book and pool-slot invariant after receipt, repayment commit,
refund, fee-share seizure commit, and both accounts' map writes. -/
theorem ProductionNetSettlementSlotInvariant.after_credit_liquidation_source_order
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (debtor receiverAccount : Fin accounts)
    (receiver : Std.U64) (tokenId payerId : Auth.ContractId)
    (next : EnvState) (offered refund : Int)
    (debtState collateralState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (receiverDebt : RawDebtMap)
    (finalCache : market_cache.Cache)
    (finalBook : AccountShareBook accounts)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiverAccount = receiver)
    (hAccounts : scope.account ≠ receiver)
    (hReceiverDebt : rawDebtOfStore before.env.state.store
      scope.controller receiver = ok receiverDebt)
    (hLocal : SharesReconcile finalCache finalBook)
    (hFinalInv : PoolInv finalCache)
    (hFinalValue : ValueCeil finalCache)
    (hFinalParams : finalCache.params = (before.caches market).params)
    (hFinalRaw : rawStateOfCache finalCache = collateralState)
    (hOtherBook : ∀ other, other ≠ debtor → other ≠ receiverAccount →
      finalBook other = before.books market other)
    (hDebtorBook : ∀ other,
      (Function.update before.books market finalBook) other debtor =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply debtorSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt debtorDebt)))
    (hReceiverBook : ∀ other,
      (Function.update before.books market finalBook) other receiverAccount =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply receiverSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt receiverDebt)))
    (hDebtorSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtorDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hReceiverSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readWrite)
    (hCommit : commitProductionCreditLiquidationSourceOrder scope receiver
      (keys market) tokenId payerId before.env offered refund debtState
      collateralState debtorSupply debtorDebt receiverSupply = ok next) :
    ProductionNetSettlementSlotInvariant scope keys ids
      ⟨Function.update before.caches market finalCache,
       Function.update before.books market finalBook, next⟩ := by
  let finalBooks := Function.update before.books market finalBook
  let debtorBooks : Fin markets → AccountShareBook accounts :=
    fun m => Function.update (before.books m) debtor
      (projectedShare (productionPositionKey (keys m))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys m))
        (projectRawDebt debtorDebt))
  have hDifferentAccounts : debtor ≠ receiverAccount := by
    intro h
    subst receiverAccount
    exact hAccounts (hDebtorId.symm.trans hReceiverId)
  have hSource := hCommit
  unfold commitProductionCreditLiquidationSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  have hInboundStored := StoredMarketsRawSlots.after_sacTransferOn
    scope.controller tokenId keys ids before.books before.env afterInbound
    _ _ offered hBefore.controller hTokenController hInbound
  have hRepayStored := StoredMarketsRawSlots.after_pool_state_write
    scope.controller scope.pool keys ids before.books (keys market)
    debtState hInboundStored hContracts hRepay
  have hRefundStored := StoredMarketsRawSlots.after_sacTransferOn
    scope.controller tokenId keys ids before.books afterRepay afterRefund
    _ _ refund hRepayStored hTokenController hRefund
  have hSeizeStored := StoredMarketsRawSlots.after_pool_state_write
    scope.controller scope.pool keys ids before.books (keys market)
    collateralState hRefundStored hContracts hSeize
  have hDebtorOther : ∀ m other, other ≠ debtor →
      debtorBooks m other = before.books m other := by
    intro m other hOther
    simp only [debtorBooks, Function.update_of_ne hOther]
  have hDebtorSelected : ∀ m, debtorBooks m debtor =
      (projectedShare (productionPositionKey (keys m))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys m))
        (projectRawDebt debtorDebt)) := by
    intro m
    simp only [debtorBooks, Function.update_self]
  have hReceiverCtx := writeRawSupply_preserves_ctx hReceiverSupply
  have hDebtorSupplyReadableAt : afterDebtorDebt.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      afterDebtorDebt.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
    rw [← hReceiverCtx]
    exact hDebtorSupplyReadable
  have hDebtorDebtReadableAt : afterDebtorDebt.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      afterDebtorDebt.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
    rw [← hReceiverCtx]
    exact hDebtorDebtReadable
  have hDebtorStored := StoredMarketsRawSlots.after_controller_map_writes
    scope.controller keys ids before.books debtorBooks debtor scope.account
    afterSeize afterDebtorSupply afterDebtorDebt debtorSupply debtorDebt
    hSeizeStored hIds hDebtorId hDebtorOther hDebtorSelected
    hDebtorSupplyReadableAt hDebtorDebtReadableAt hDebtorSupply hDebtorDebt
  have hReceiverDebtFinal : rawDebtOfStore next.state.store
      scope.controller receiver = ok receiverDebt := by
    have hFrame := rawDebtOfStore_after_credit_source_order_receiver
      scope receiver (keys market) tokenId payerId before.env next offered
      refund debtState collateralState debtorSupply debtorDebt receiverSupply
      hContracts hTokenController hAccounts.symm hSource
    exact hFrame.trans hReceiverDebt
  have hReceiverDebtAt : rawDebtOfStore afterDebtorDebt.state.store
      scope.controller receiver = ok receiverDebt := by
    let slot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨scope.controller, .persistent, rawDebtCodec.encodeKey receiver⟩
    have hFrame := rawSupplyWrite_store_frame hReceiverSupply slot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [slot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey)
    simpa only [rawDebtOfStore, slot, hFrame] using hReceiverDebtFinal
  have hOtherFinal : ∀ m other, other ≠ receiverAccount →
      finalBooks m other = debtorBooks m other := by
    intro m other hOther
    by_cases hDebtor : other = debtor
    · subst other
      simpa only [debtorBooks, Function.update_self] using
        hDebtorBook m
    · by_cases hMarket : m = market
      · subst m
        simpa only [finalBooks, Function.update_self, debtorBooks,
          Function.update_of_ne hDebtor] using
          hOtherBook other hDebtor hOther
      · simp only [finalBooks, debtorBooks,
          Function.update_of_ne hMarket,
          Function.update_of_ne hDebtor]
  have hReceiverFinal : ∀ m, finalBooks m receiverAccount =
      (projectedShare (productionPositionKey (keys m))
        (projectRawSupply receiverSupply),
       projectedShare (productionPositionKey (keys m))
        (projectRawDebt receiverDebt)) := hReceiverBook
  have hController := StoredMarketsRawSlots.after_receiver_supply_write
    scope.controller keys ids debtorBooks finalBooks receiverAccount
    receiver afterDebtorDebt next receiverSupply receiverDebt hDebtorStored
    hIds hReceiverId hReceiverDebtAt hOtherFinal hReceiverFinal
    hReceiverSupplyReadable hReceiverSupply
  have hPool := StoredProductionPoolCacheMarketsSlots.after_credit_liquidation_source_order
    scope keys before.caches market receiver tokenId payerId before.env next
    offered refund debtState collateralState debtorSupply debtorDebt
    receiverSupply finalCache hBefore.pool hContracts hTokenPool hKeys
    hFinalRaw hSource
  constructor
  · exact hBefore.reconcile.update market finalCache finalBook hLocal
  · exact hController
  · exact hPool
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self] using hFinalInv
    · simpa only [Function.update_of_ne hSame] using hBefore.inv other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self, hFinalParams] using
        hBefore.rates market
    · simpa only [Function.update_of_ne hSame] using hBefore.rates other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self] using hFinalValue
    · simpa only [Function.update_of_ne hSame] using hBefore.ceil other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self, hFinalParams] using
        hBefore.decimals market
    · simpa only [Function.update_of_ne hSame] using hBefore.decimals other

/-- Source-ordered same-market credit step with explicit extracted share and
cash equations, ordered SAC receipt/refund, and persistent host writes. -/
structure ProductionSourceOrderCreditWitness
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before : ProductionNetSettlementState markets accounts) where
  market : Fin markets
  debtor : Fin accounts
  receiverAccount : Fin accounts
  receiver : Std.U64
  payerId : Auth.ContractId
  next : EnvState
  offered : Int
  refund : Int
  actual : Int
  debtState : types.pool.PoolStateRaw
  collateralState : types.pool.PoolStateRaw
  debtorSupply : RawSupplyMap
  debtorDebt : RawDebtMap
  receiverSupply : RawSupplyMap
  receiverDebt : RawDebtMap
  finalCache : market_cache.Cache
  finalBook : AccountShareBook accounts
  debtorId : ids debtor = scope.account
  receiverId : ids receiverAccount = receiver
  accountsDistinct : scope.account ≠ receiver
  payerPool : payerId ≠ scope.pool
  tokenMarket : (keys market).asset =
    (.contract tokenId : StellarAsset.Address).value
  receiverDebtStored : rawDebtOfStore before.env.state.store
    scope.controller receiver = ok receiverDebt
  localReconcile : SharesReconcile finalCache finalBook
  finalInv : PoolInv finalCache
  finalValue : ValueCeil finalCache
  finalParams : finalCache.params = (before.caches market).params
  finalRaw : rawStateOfCache finalCache = collateralState
  otherBook : ∀ other, other ≠ debtor → other ≠ receiverAccount →
    finalBook other = before.books market other
  debtorBook : ∀ other,
    (Function.update before.books market finalBook) other debtor =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt debtorDebt))
  receiverBook : ∀ other,
    (Function.update before.books market finalBook) other receiverAccount =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply receiverSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt receiverDebt))
  actualEq : actual = offered - refund
  refundNonneg : 0 ≤ refund
  debtCash : debtState.cash.val =
    (before.caches market).cash.val + actual
  finalCash : finalCache.cash.val =
    (before.caches market).cash.val + actual
  debtorSupplyReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite
  debtorDebtReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey scope.account⟩ = some .readWrite
  receiverSupplyReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey receiver⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey receiver⟩ = some .readWrite
  commit : commitProductionCreditLiquidationSourceOrder scope receiver
    (keys market) tokenId payerId before.env offered refund debtState
    collateralState debtorSupply debtorDebt receiverSupply = ok next

def ProductionSourceOrderCreditWitness.nextState
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {tokenId : Auth.ContractId}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSourceOrderCreditWitness scope keys ids tokenId before) :
    ProductionNetSettlementState markets accounts :=
  ⟨Function.update before.caches w.market w.finalCache,
   Function.update before.books w.market w.finalBook, w.next⟩

/-- A source-ordered credit step preserves complete stored-share accounting
and the aggregate SAC cash gate, including both intermediate pool commits. -/
theorem ProductionSourceOrderCreditWitness.preserves_slot_and_token_cash
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {tokenId : Auth.ContractId}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSourceOrderCreditWitness scope keys ids tokenId before)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool) :
    ProductionNetSettlementSlotInvariant scope keys ids w.nextState ∧
    tokenCashTotal keys tokenId w.nextState ≤
      sacBalOf tokenId w.nextState.env.state.store scope.pool ∧
    tokenCashTotal keys tokenId w.nextState =
      tokenCashTotal keys tokenId before + w.actual ∧
    sacBalOf tokenId w.nextState.env.state.store scope.pool =
      sacBalOf tokenId before.env.state.store scope.pool + w.actual ∧
    w.nextState.env.ctx = before.env.ctx := by
  let tokenMarkets := (Finset.univ : Finset (Fin markets)).filter
    (fun m => (keys m).asset =
      (.contract tokenId : StellarAsset.Address).value)
  have hMem : w.market ∈ tokenMarkets := by
    simp [tokenMarkets, w.tokenMarket]
  have hOneLeTotal : (before.caches w.market).cash.val ≤
      tokenCashTotal keys tokenId before := by
    unfold tokenCashTotal
    exact Finset.single_le_sum (fun m _ => (hBefore.inv m).cash) hMem
  have hOneBacked : (before.caches w.market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool :=
    hOneLeTotal.trans hBacked
  have hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
    fun _ _ h => hKeys (productionPoolStateKey_injective h)
  have hSlots := ProductionNetSettlementSlotInvariant.after_credit_liquidation_source_order
    scope keys ids before w.market w.debtor w.receiverAccount w.receiver
    tokenId w.payerId w.next w.offered w.refund w.debtState
    w.collateralState w.debtorSupply w.debtorDebt w.receiverSupply
    w.receiverDebt w.finalCache w.finalBook hBefore hContracts
    hTokenController hTokenPool hPoolKeys hIds w.debtorId w.receiverId
    w.accountsDistinct w.receiverDebtStored w.localReconcile w.finalInv
    w.finalValue w.finalParams w.finalRaw w.otherBook w.debtorBook
    w.receiverBook w.debtorSupplyReadable w.debtorDebtReadable
    w.receiverSupplyReadable w.commit
  have hGate := credit_liquidation_source_order_cash_gates scope w.receiver
    (keys w.market) tokenId w.payerId before.env w.next w.offered
    w.refund w.actual (before.caches w.market).cash.val w.debtState
    w.collateralState w.debtorSupply w.debtorDebt w.receiverSupply
    hTokenPool hTokenController w.payerPool hOneBacked w.actualEq
    w.refundNonneg w.debtCash (by rw [← w.finalRaw]; exact w.finalCash)
    w.commit
  obtain ⟨_, _, _, _, _, _, _, _, _, hPool⟩ := hGate
  have hTotal : tokenCashTotal keys tokenId w.nextState =
      tokenCashTotal keys tokenId before + w.actual := by
    unfold tokenCashTotal
    change tokenMarkets.sum
      (fun m => ((Function.update before.caches w.market
        w.finalCache) m).cash.val) =
        tokenMarkets.sum (fun m => (before.caches m).cash.val) + w.actual
    rw [sum_cache_cash_update tokenMarkets before.caches w.market
      w.finalCache hMem]
    have hCash := w.finalCash
    omega
  have hCtx : w.next.ctx = before.env.ctx := by
    have hCommit := w.commit
    unfold commitProductionCreditLiquidationSourceOrder at hCommit
    obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterSeize, hSeize, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
      result_bind_ok hCommit
    calc
      w.next.ctx = afterDebtorDebt.ctx := writeRawSupply_preserves_ctx hReceiverSupply
      _ = afterDebtorSupply.ctx := writeRawDebt_preserves_ctx hDebtorDebt
      _ = afterSeize.ctx := writeRawSupply_preserves_ctx hDebtorSupply
      _ = afterRefund.ctx := storageSetOn_preserves_ctx hSeize
      _ = afterRepay.ctx := (sacTransferOn_elim hRefund).1
      _ = afterInbound.ctx := storageSetOn_preserves_ctx hRepay
      _ = before.env.ctx := (sacTransferOn_elim hInbound).1
  refine ⟨hSlots, ?_, hTotal, hPool, hCtx⟩
  change tokenCashTotal keys tokenId w.nextState ≤
    sacBalOf tokenId w.next.state.store scope.pool
  rw [hTotal, hPool]
  omega

/-- Source-ordered same-token liquidation trace. Each credit step checks its
repayment commit before refund and its fee-seizure commit afterward. -/
inductive ProductionAccountingTraceWithSourceLiquidations
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionAccountingTraceWithSourceLiquidations scope
      keys ids tokenId state state
  | segment {before middle after}
      (step : ProductionAccountingTrace scope keys ids before middle)
      (tail : ProductionAccountingTraceWithSourceLiquidations scope keys ids
        tokenId middle after) :
      ProductionAccountingTraceWithSourceLiquidations scope keys ids tokenId
        before after
  | transfer {before after} (market : Fin markets)
      (step : ProductionSameMarketTransferWitness scope keys ids tokenId
        market before)
      (tail : ProductionAccountingTraceWithSourceLiquidations scope keys ids
        tokenId step.nextState after) :
      ProductionAccountingTraceWithSourceLiquidations scope keys ids tokenId
        before after
  | credit {before after}
      (step : ProductionSourceOrderCreditWitness scope keys ids tokenId before)
      (tail : ProductionAccountingTraceWithSourceLiquidations scope keys ids
        tokenId step.nextState after) :
      ProductionAccountingTraceWithSourceLiquidations scope keys ids tokenId
        before after

/-- Complete stored-share reconciliation and the per-token aggregate cash
gate are inductive across source-ordered transfer and credit liquidations,
settlements, index batches, and clock refreshes. -/
theorem ProductionAccountingTraceWithSourceLiquidations.preserves_slot_and_token_cash
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithSourceLiquidations scope keys ids
      tokenId before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    tokenCashTotal keys tokenId after ≤
      sacBalOf tokenId after.env.state.store scope.pool := by
  induction trace with
  | nil => exact ⟨hBefore, hBacked⟩
  | @segment before middle after step tail ih =>
      have hStep := step.preserves_slot_invariant scope keys ids before middle
        hContracts hKeys hIds hBefore hSupplyReadable hDebtReadable
      have hCash := step.preserves_token_cash scope keys ids tokenId before
        middle hContracts hKeys hIds hTokenPool hTokenController hBefore
        hSupplyReadable hDebtReadable
      have hBackedMiddle : tokenCashTotal keys tokenId middle ≤
          sacBalOf tokenId middle.env.state.store scope.pool := by
        rw [hCash.1, hCash.2]
        exact hBacked
      have hSupplyMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hSupplyReadable
      have hDebtMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hDebtReadable
      exact ih hStep.1 hBackedMiddle hSupplyMiddle hDebtMiddle
  | transfer market step tail ih =>
      have hKeysEncoded : Function.Injective
          (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
        fun _ _ h => hKeys (productionPoolStateKey_injective h)
      have hStepInv := step.preserves_slot_invariant hBefore hContracts
        hTokenController hTokenPool hKeysEncoded hIds
      have hStepCash := step.preserves_token_cash_backing hBefore hContracts
        hTokenController hTokenPool hBacked
      have hCtx := step.preserves_ctx
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hDebtReadable
      exact ih hStepInv hStepCash.1 hSupplyMiddle hDebtMiddle
  | credit step tail ih =>
      have hStep := step.preserves_slot_and_token_cash hBefore hContracts
        hKeys hIds hTokenController hTokenPool hBacked
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2.2.2.2]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2.2.2.2]
        exact hDebtReadable
      exact ih hStep.1 hStep.2.1 hSupplyMiddle hDebtMiddle

/-- Source financial order for the zero-fee same-market credit branch. The
fee-seizure pool call is absent: receipt, repayment commit, refund, then the
debtor and receiver controller maps. -/
def commitProductionCreditNoFeeSourceOrder
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env : EnvState)
    (offered refund : Int) (debtState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) : Result EnvState := do
  let afterInbound ← sacTransferOn env tokenId
    (.contract payerId) (.contract scope.pool) offered
  let afterRepay ← storageSetOn afterInbound scope.pool
    productionPoolStateCodec key debtState
  let afterRefund ← sacTransferOn afterRepay tokenId
    (.contract scope.pool) (.contract payerId) refund
  let afterDebtorSupply ← writeRawSupply afterRefund scope.controller
    scope.account debtorSupply
  let afterDebtorDebt ← writeRawDebt afterDebtorSupply scope.controller
    scope.account debtorDebt
  writeRawSupply afterDebtorDebt scope.controller receiver receiverSupply

/-- The zero-fee credit route keeps its repayment commit backed both before
and after refund; the final controller writes do not move SAC tokens. -/
theorem credit_no_fee_source_order_cash_gates
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund actual oldCash : Int)
    (debtState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hPayerPool : payerId ≠ scope.pool)
    (hOldBacked : oldCash ≤ sacBalOf tokenId env.state.store scope.pool)
    (hActual : actual = offered - refund)
    (hRefundNonneg : 0 ≤ refund)
    (hDebtCash : debtState.cash.val = oldCash + actual)
    (hCommit : commitProductionCreditNoFeeSourceOrder scope receiver key
      tokenId payerId env offered refund debtState debtorSupply debtorDebt
      receiverSupply = ok next) :
    ∃ afterRepay afterRefund : EnvState,
      rawPoolOfStore afterRepay.state.store scope.pool key =
        ok (some debtState) ∧
      debtState.cash.val ≤
        sacBalOf tokenId afterRepay.state.store scope.pool ∧
      debtState.cash.val ≤
        sacBalOf tokenId afterRefund.state.store scope.pool ∧
      debtState.cash.val ≤
        sacBalOf tokenId next.state.store scope.pool ∧
      sacBalOf tokenId next.state.store scope.pool =
        sacBalOf tokenId env.state.store scope.pool + actual := by
  unfold commitProductionCreditNoFeeSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  have hInboundPool :=
    ((sacTransferOn_balance_effect hInbound).2.2 hPayerPool).2.1
  have hRepayPool := storageSetOn_preserves_sacBal hTokenPool hRepay scope.pool
  have hRefundPool :=
    ((sacTransferOn_balance_effect hRefund).2.2 hPayerPool.symm).1
  have hSupplyPool := writeRawSupply_preserves_sacBal afterRefund
    afterDebtorSupply scope.controller tokenId scope.account debtorSupply
    hTokenController hDebtorSupply scope.pool
  have hDebtPool := writeRawDebt_preserves_sacBal afterDebtorSupply
    afterDebtorDebt scope.controller tokenId scope.account debtorDebt
    hTokenController hDebtorDebt scope.pool
  have hReceiverPool := writeRawSupply_preserves_sacBal afterDebtorDebt
    next scope.controller tokenId receiver receiverSupply hTokenController
    hReceiverSupply scope.pool
  have hRepayBalance : sacBalOf tokenId afterRepay.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + offered := by
    rw [hRepayPool, hInboundPool]
  have hRefundBalance : sacBalOf tokenId afterRefund.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
    rw [hRefundPool, hRepayBalance, hActual]
    omega
  have hFinalBalance : sacBalOf tokenId next.state.store scope.pool =
      sacBalOf tokenId env.state.store scope.pool + actual := by
    rw [hReceiverPool, hDebtPool, hSupplyPool, hRefundBalance]
  refine ⟨afterRepay, afterRefund,
    rawPoolOfStore_after_set afterInbound afterRepay scope.pool key
      debtState hRepay, ?_, ?_, ?_, hFinalBalance⟩
  · rw [hDebtCash, hRepayBalance]
    omega
  · rw [hDebtCash, hRefundBalance]
    omega
  · rw [hDebtCash, hFinalBalance]
    omega

/-- In the zero-fee source route the repayment state is the final pool state;
the refund and all three controller map writes preserve every pool raw slot. -/
theorem StoredProductionPoolCacheMarketsSlots.after_credit_no_fee_source_order
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (caches : Fin markets → market_cache.Cache)
    (market : Fin markets) (receiver : Std.U64)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund : Int) (debtState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (finalCache : market_cache.Cache)
    (hStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      env.state.store caches)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hFinalRaw : rawStateOfCache finalCache = debtState)
    (hCommit : commitProductionCreditNoFeeSourceOrder scope receiver
      (keys market) tokenId payerId env offered refund debtState
      debtorSupply debtorDebt receiverSupply = ok next) :
    StoredProductionPoolCacheMarketsSlots scope.pool keys next.state.store
      (Function.update caches market finalCache) := by
  unfold commitProductionCreditNoFeeSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  have hInboundStored := StoredProductionPoolCacheMarketsSlots.after_sacTransferOn
    scope.pool tokenId keys caches env afterInbound _ _ offered
    hStored hTokenPool hInbound
  have hRepayStored : StoredProductionPoolCacheMarketsSlots scope.pool keys
      afterRepay.state.store (Function.update caches market finalCache) := by
    apply StoredProductionPoolCacheMarketsSlots.after_pool_state_write
      scope.pool keys caches (Function.update caches market finalCache)
      market afterInbound afterRepay debtState hInboundStored hKeys
    · intro other hOther
      simp only [Function.update_of_ne hOther]
    · simp only [Function.update_self]
      exact hFinalRaw
    · exact hRepay
  have hRefundStored := StoredProductionPoolCacheMarketsSlots.after_sacTransferOn
    scope.pool tokenId keys (Function.update caches market finalCache)
    afterRepay afterRefund _ _ refund hRepayStored hTokenPool hRefund
  intro other
  let poolSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨scope.pool, .persistent,
      productionPoolStateCodec.encodeKey (keys other)⟩
  have hSupplyFrame := rawSupplyWrite_store_frame hDebtorSupply poolSlot (by
    intro h
    exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hDebtFrame := rawDebtWrite_store_frame hDebtorDebt poolSlot (by
    intro h
    exact hContracts (congrArg Storage.Slot.contract h).symm)
  have hReceiverFrame := rawSupplyWrite_store_frame hReceiverSupply poolSlot (by
    intro h
    exact hContracts (congrArg Storage.Slot.contract h).symm)
  simpa only [rawPoolOfStore, poolSlot, hReceiverFrame, hDebtFrame,
    hSupplyFrame] using hRefundStored other

/-- The receiver's debt map is unchanged by the no-fee credit route. -/
theorem rawDebtOfStore_after_credit_no_fee_source_order_receiver
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) (env next : EnvState)
    (offered refund : Int) (debtState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hAccounts : receiver ≠ scope.account)
    (hCommit : commitProductionCreditNoFeeSourceOrder scope receiver key
      tokenId payerId env offered refund debtState debtorSupply debtorDebt
      receiverSupply = ok next) :
    rawDebtOfStore next.state.store scope.controller receiver =
      rawDebtOfStore env.state.store scope.controller receiver := by
  unfold commitProductionCreditNoFeeSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  let debtSlot : Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨scope.controller, .persistent, rawDebtCodec.encodeKey receiver⟩
  have hInboundFrame := sacTransferOn_preserves_non_sac_slots hInbound
    debtSlot (by simp [debtSlot]) (by
      intro owner hEq
      exact hTokenController (congrArg Storage.Slot.contract hEq))
  have hRepayFrame := storageSetOn_preserves_other_slots hRepay
    debtSlot (by
      intro hEq
      exact hContracts (congrArg Storage.Slot.contract hEq))
  have hRefundFrame := sacTransferOn_preserves_non_sac_slots hRefund
    debtSlot (by simp [debtSlot]) (by
      intro owner hEq
      exact hTokenController (congrArg Storage.Slot.contract hEq))
  have hDebtorSupplyFrame := rawSupplyWrite_store_frame hDebtorSupply
    debtSlot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hDebtorDebtFrame := rawDebtWrite_store_frame hDebtorDebt
    debtSlot (by
      intro hEq
      exact hAccounts (rawDebtCodec_key_injective
        (congrArg Storage.Slot.key hEq)))
  have hReceiverSupplyFrame := rawSupplyWrite_store_frame hReceiverSupply
    debtSlot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [debtSlot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey)
  have hSlotEq : next.state.store debtSlot = env.state.store debtSlot :=
    hReceiverSupplyFrame.trans (hDebtorDebtFrame.trans
      (hDebtorSupplyFrame.trans (hRefundFrame.trans
        (hRepayFrame.trans hInboundFrame))))
  simpa only [rawDebtOfStore, debtSlot, hSlotEq]

/-- Source-ordered zero-fee credit liquidation restores the complete
controller-book and pool-slot invariant after receipt, repayment commit,
refund, and both accounts' map writes. -/
theorem ProductionNetSettlementSlotInvariant.after_credit_no_fee_source_order
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before : ProductionNetSettlementState markets accounts)
    (market : Fin markets) (debtor receiverAccount : Fin accounts)
    (receiver : Std.U64) (tokenId payerId : Auth.ContractId)
    (next : EnvState) (offered refund : Int)
    (debtState : types.pool.PoolStateRaw)
    (debtorSupply : RawSupplyMap) (debtorDebt : RawDebtMap)
    (receiverSupply : RawSupplyMap) (receiverDebt : RawDebtMap)
    (finalCache : market_cache.Cache)
    (finalBook : AccountShareBook accounts)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)))
    (hIds : Function.Injective ids)
    (hDebtorId : ids debtor = scope.account)
    (hReceiverId : ids receiverAccount = receiver)
    (hAccounts : scope.account ≠ receiver)
    (hReceiverDebt : rawDebtOfStore before.env.state.store
      scope.controller receiver = ok receiverDebt)
    (hLocal : SharesReconcile finalCache finalBook)
    (hFinalInv : PoolInv finalCache)
    (hFinalValue : ValueCeil finalCache)
    (hFinalParams : finalCache.params = (before.caches market).params)
    (hFinalRaw : rawStateOfCache finalCache = debtState)
    (hOtherBook : ∀ other, other ≠ debtor → other ≠ receiverAccount →
      finalBook other = before.books market other)
    (hDebtorBook : ∀ other,
      (Function.update before.books market finalBook) other debtor =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply debtorSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt debtorDebt)))
    (hReceiverBook : ∀ other,
      (Function.update before.books market finalBook) other receiverAccount =
        (projectedShare (productionPositionKey (keys other))
          (projectRawSupply receiverSupply),
         projectedShare (productionPositionKey (keys other))
          (projectRawDebt receiverDebt)))
    (hDebtorSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtorDebtReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (hReceiverSupplyReadable : next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readOnly ∨
      next.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey receiver⟩ = some .readWrite)
    (hCommit : commitProductionCreditNoFeeSourceOrder scope receiver
      (keys market) tokenId payerId before.env offered refund debtState
      debtorSupply debtorDebt receiverSupply = ok next) :
    ProductionNetSettlementSlotInvariant scope keys ids
      ⟨Function.update before.caches market finalCache,
       Function.update before.books market finalBook, next⟩ := by
  let finalBooks := Function.update before.books market finalBook
  let debtorBooks : Fin markets → AccountShareBook accounts :=
    fun m => Function.update (before.books m) debtor
      (projectedShare (productionPositionKey (keys m))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys m))
        (projectRawDebt debtorDebt))
  have hDifferentAccounts : debtor ≠ receiverAccount := by
    intro h
    subst receiverAccount
    exact hAccounts (hDebtorId.symm.trans hReceiverId)
  have hSource := hCommit
  unfold commitProductionCreditNoFeeSourceOrder at hCommit
  obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  have hInboundStored := StoredMarketsRawSlots.after_sacTransferOn
    scope.controller tokenId keys ids before.books before.env afterInbound
    _ _ offered hBefore.controller hTokenController hInbound
  have hRepayStored := StoredMarketsRawSlots.after_pool_state_write
    scope.controller scope.pool keys ids before.books (keys market)
    debtState hInboundStored hContracts hRepay
  have hRefundStored := StoredMarketsRawSlots.after_sacTransferOn
    scope.controller tokenId keys ids before.books afterRepay afterRefund
    _ _ refund hRepayStored hTokenController hRefund
  have hDebtorOther : ∀ m other, other ≠ debtor →
      debtorBooks m other = before.books m other := by
    intro m other hOther
    simp only [debtorBooks, Function.update_of_ne hOther]
  have hDebtorSelected : ∀ m, debtorBooks m debtor =
      (projectedShare (productionPositionKey (keys m))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys m))
        (projectRawDebt debtorDebt)) := by
    intro m
    simp only [debtorBooks, Function.update_self]
  have hReceiverCtx := writeRawSupply_preserves_ctx hReceiverSupply
  have hDebtorSupplyReadableAt : afterDebtorDebt.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      afterDebtorDebt.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
    rw [← hReceiverCtx]
    exact hDebtorSupplyReadable
  have hDebtorDebtReadableAt : afterDebtorDebt.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      afterDebtorDebt.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
    rw [← hReceiverCtx]
    exact hDebtorDebtReadable
  have hDebtorStored := StoredMarketsRawSlots.after_controller_map_writes
    scope.controller keys ids before.books debtorBooks debtor scope.account
    afterRefund afterDebtorSupply afterDebtorDebt debtorSupply debtorDebt
    hRefundStored hIds hDebtorId hDebtorOther hDebtorSelected
    hDebtorSupplyReadableAt hDebtorDebtReadableAt hDebtorSupply hDebtorDebt
  have hReceiverDebtFinal : rawDebtOfStore next.state.store
      scope.controller receiver = ok receiverDebt := by
    have hFrame := rawDebtOfStore_after_credit_no_fee_source_order_receiver
      scope receiver (keys market) tokenId payerId before.env next offered
      refund debtState debtorSupply debtorDebt receiverSupply
      hContracts hTokenController hAccounts.symm hSource
    exact hFrame.trans hReceiverDebt
  have hReceiverDebtAt : rawDebtOfStore afterDebtorDebt.state.store
      scope.controller receiver = ok receiverDebt := by
    let slot : Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨scope.controller, .persistent, rawDebtCodec.encodeKey receiver⟩
    have hFrame := rawSupplyWrite_store_frame hReceiverSupply slot (by
      intro hEq
      have hKey := congrArg Storage.Slot.key hEq
      simp [slot, rawSupplyCodec, rawDebtCodec,
        StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey)
    simpa only [rawDebtOfStore, slot, hFrame] using hReceiverDebtFinal
  have hOtherFinal : ∀ m other, other ≠ receiverAccount →
      finalBooks m other = debtorBooks m other := by
    intro m other hOther
    by_cases hDebtor : other = debtor
    · subst other
      simpa only [debtorBooks, Function.update_self] using
        hDebtorBook m
    · by_cases hMarket : m = market
      · subst m
        simpa only [finalBooks, Function.update_self, debtorBooks,
          Function.update_of_ne hDebtor] using
          hOtherBook other hDebtor hOther
      · simp only [finalBooks, debtorBooks,
          Function.update_of_ne hMarket,
          Function.update_of_ne hDebtor]
  have hReceiverFinal : ∀ m, finalBooks m receiverAccount =
      (projectedShare (productionPositionKey (keys m))
        (projectRawSupply receiverSupply),
       projectedShare (productionPositionKey (keys m))
        (projectRawDebt receiverDebt)) := hReceiverBook
  have hController := StoredMarketsRawSlots.after_receiver_supply_write
    scope.controller keys ids debtorBooks finalBooks receiverAccount
    receiver afterDebtorDebt next receiverSupply receiverDebt hDebtorStored
    hIds hReceiverId hReceiverDebtAt hOtherFinal hReceiverFinal
    hReceiverSupplyReadable hReceiverSupply
  have hPool := StoredProductionPoolCacheMarketsSlots.after_credit_no_fee_source_order
    scope keys before.caches market receiver tokenId payerId before.env next
    offered refund debtState debtorSupply debtorDebt
    receiverSupply finalCache hBefore.pool hContracts hTokenPool hKeys
    hFinalRaw hSource
  constructor
  · exact hBefore.reconcile.update market finalCache finalBook hLocal
  · exact hController
  · exact hPool
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self] using hFinalInv
    · simpa only [Function.update_of_ne hSame] using hBefore.inv other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self, hFinalParams] using
        hBefore.rates market
    · simpa only [Function.update_of_ne hSame] using hBefore.rates other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self] using hFinalValue
    · simpa only [Function.update_of_ne hSame] using hBefore.ceil other
  · intro other
    by_cases hSame : other = market
    · subst other
      simpa only [Function.update_self, hFinalParams] using
        hBefore.decimals market
    · simpa only [Function.update_of_ne hSame] using hBefore.decimals other

structure ProductionSourceOrderCreditNoFeeWitness
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before : ProductionNetSettlementState markets accounts) where
  market : Fin markets
  debtor : Fin accounts
  receiverAccount : Fin accounts
  receiver : Std.U64
  payerId : Auth.ContractId
  next : EnvState
  offered : Int
  refund : Int
  actual : Int
  debtState : types.pool.PoolStateRaw
  debtorSupply : RawSupplyMap
  debtorDebt : RawDebtMap
  receiverSupply : RawSupplyMap
  receiverDebt : RawDebtMap
  finalCache : market_cache.Cache
  finalBook : AccountShareBook accounts
  debtorId : ids debtor = scope.account
  receiverId : ids receiverAccount = receiver
  accountsDistinct : scope.account ≠ receiver
  payerPool : payerId ≠ scope.pool
  tokenMarket : (keys market).asset =
    (.contract tokenId : StellarAsset.Address).value
  receiverDebtStored : rawDebtOfStore before.env.state.store
    scope.controller receiver = ok receiverDebt
  localReconcile : SharesReconcile finalCache finalBook
  finalInv : PoolInv finalCache
  finalValue : ValueCeil finalCache
  finalParams : finalCache.params = (before.caches market).params
  finalRaw : rawStateOfCache finalCache = debtState
  otherBook : ∀ other, other ≠ debtor → other ≠ receiverAccount →
    finalBook other = before.books market other
  debtorBook : ∀ other,
    (Function.update before.books market finalBook) other debtor =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply debtorSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt debtorDebt))
  receiverBook : ∀ other,
    (Function.update before.books market finalBook) other receiverAccount =
      (projectedShare (productionPositionKey (keys other))
        (projectRawSupply receiverSupply),
       projectedShare (productionPositionKey (keys other))
        (projectRawDebt receiverDebt))
  actualEq : actual = offered - refund
  refundNonneg : 0 ≤ refund
  debtCash : debtState.cash.val =
    (before.caches market).cash.val + actual
  finalCash : finalCache.cash.val =
    (before.caches market).cash.val + actual
  debtorSupplyReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite
  debtorDebtReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawDebtCodec.encodeKey scope.account⟩ = some .readWrite
  receiverSupplyReadable : next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey receiver⟩ = some .readOnly ∨
    next.ctx.storage.footprint
    ⟨scope.controller, .persistent,
      rawSupplyCodec.encodeKey receiver⟩ = some .readWrite
  commit : commitProductionCreditNoFeeSourceOrder scope receiver
    (keys market) tokenId payerId before.env offered refund debtState
    debtorSupply debtorDebt receiverSupply = ok next

def ProductionSourceOrderCreditNoFeeWitness.nextState
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {tokenId : Auth.ContractId}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSourceOrderCreditNoFeeWitness scope keys ids tokenId before) :
    ProductionNetSettlementState markets accounts :=
  ⟨Function.update before.caches w.market w.finalCache,
   Function.update before.books w.market w.finalBook, w.next⟩

/-- A zero-fee source-ordered credit step preserves complete stored-share
accounting and the aggregate SAC cash gate through the repayment commit and refund. -/
theorem ProductionSourceOrderCreditNoFeeWitness.preserves_slot_and_token_cash
    {markets accounts : Nat} {scope : SettlementScope}
    {keys : Fin markets → ProductionMarketKey}
    {ids : Fin accounts → Std.U64}
    {tokenId : Auth.ContractId}
    {before : ProductionNetSettlementState markets accounts}
    (w : ProductionSourceOrderCreditNoFeeWitness scope keys ids tokenId before)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool) :
    ProductionNetSettlementSlotInvariant scope keys ids w.nextState ∧
    tokenCashTotal keys tokenId w.nextState ≤
      sacBalOf tokenId w.nextState.env.state.store scope.pool ∧
    tokenCashTotal keys tokenId w.nextState =
      tokenCashTotal keys tokenId before + w.actual ∧
    sacBalOf tokenId w.nextState.env.state.store scope.pool =
      sacBalOf tokenId before.env.state.store scope.pool + w.actual ∧
    w.nextState.env.ctx = before.env.ctx := by
  let tokenMarkets := (Finset.univ : Finset (Fin markets)).filter
    (fun m => (keys m).asset =
      (.contract tokenId : StellarAsset.Address).value)
  have hMem : w.market ∈ tokenMarkets := by
    simp [tokenMarkets, w.tokenMarket]
  have hOneLeTotal : (before.caches w.market).cash.val ≤
      tokenCashTotal keys tokenId before := by
    unfold tokenCashTotal
    exact Finset.single_le_sum (fun m _ => (hBefore.inv m).cash) hMem
  have hOneBacked : (before.caches w.market).cash.val ≤
      sacBalOf tokenId before.env.state.store scope.pool :=
    hOneLeTotal.trans hBacked
  have hPoolKeys : Function.Injective
      (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
    fun _ _ h => hKeys (productionPoolStateKey_injective h)
  have hSlots := ProductionNetSettlementSlotInvariant.after_credit_no_fee_source_order
    scope keys ids before w.market w.debtor w.receiverAccount w.receiver
    tokenId w.payerId w.next w.offered w.refund w.debtState
    w.debtorSupply w.debtorDebt w.receiverSupply
    w.receiverDebt w.finalCache w.finalBook hBefore hContracts
    hTokenController hTokenPool hPoolKeys hIds w.debtorId w.receiverId
    w.accountsDistinct w.receiverDebtStored w.localReconcile w.finalInv
    w.finalValue w.finalParams w.finalRaw w.otherBook w.debtorBook
    w.receiverBook w.debtorSupplyReadable w.debtorDebtReadable
    w.receiverSupplyReadable w.commit
  have hGate := credit_no_fee_source_order_cash_gates scope w.receiver
    (keys w.market) tokenId w.payerId before.env w.next w.offered
    w.refund w.actual (before.caches w.market).cash.val w.debtState
    w.debtorSupply w.debtorDebt w.receiverSupply
    hTokenPool hTokenController w.payerPool hOneBacked w.actualEq
    w.refundNonneg w.debtCash
    w.commit
  obtain ⟨_, _, _, _, _, _, hPool⟩ := hGate
  have hTotal : tokenCashTotal keys tokenId w.nextState =
      tokenCashTotal keys tokenId before + w.actual := by
    unfold tokenCashTotal
    change tokenMarkets.sum
      (fun m => ((Function.update before.caches w.market
        w.finalCache) m).cash.val) =
        tokenMarkets.sum (fun m => (before.caches m).cash.val) + w.actual
    rw [sum_cache_cash_update tokenMarkets before.caches w.market
      w.finalCache hMem]
    have hCash := w.finalCash
    omega
  have hCtx : w.next.ctx = before.env.ctx := by
    have hCommit := w.commit
    unfold commitProductionCreditNoFeeSourceOrder at hCommit
    obtain ⟨afterInbound, hInbound, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
    obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
      result_bind_ok hCommit
    calc
      w.next.ctx = afterDebtorDebt.ctx := writeRawSupply_preserves_ctx hReceiverSupply
      _ = afterDebtorSupply.ctx := writeRawDebt_preserves_ctx hDebtorDebt
      _ = afterRefund.ctx := writeRawSupply_preserves_ctx hDebtorSupply
      _ = afterRepay.ctx := (sacTransferOn_elim hRefund).1
      _ = afterInbound.ctx := storageSetOn_preserves_ctx hRepay
      _ = before.env.ctx := (sacTransferOn_elim hInbound).1
  refine ⟨hSlots, ?_, hTotal, hPool, hCtx⟩
  change tokenCashTotal keys tokenId w.nextState ≤
    sacBalOf tokenId w.next.state.store scope.pool
  rw [hTotal, hPool]
  omega

/-! Zero-fee credit calls can be repeated after reading the prior commit. -/

inductive ProductionSourceOrderCreditNoFeeTrace
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionSourceOrderCreditNoFeeTrace scope keys ids tokenId
      state state
  | step {before after}
      (w : ProductionSourceOrderCreditNoFeeWitness scope keys ids tokenId before)
      (tail : ProductionSourceOrderCreditNoFeeTrace scope keys ids tokenId
        w.nextState after) :
      ProductionSourceOrderCreditNoFeeTrace scope keys ids tokenId before after

theorem ProductionSourceOrderCreditNoFeeTrace.preserves_slot_and_token_cash
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (trace : ProductionSourceOrderCreditNoFeeTrace scope keys ids tokenId
      before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    tokenCashTotal keys tokenId after ≤
      sacBalOf tokenId after.env.state.store scope.pool := by
  induction trace with
  | nil => exact ⟨hBefore, hBacked⟩
  | step w tail ih =>
      have hStep := w.preserves_slot_and_token_cash hBefore hContracts
        hKeys hIds hTokenController hTokenPool hBacked
      exact ih hStep.1 hStep.2.1

/-- Same-token trace with source-ordered positive-fee and zero-fee credit
liquidations, transfers, settlements, index batches, and clock refreshes. -/
inductive ProductionAccountingTraceWithBothCreditModes
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionAccountingTraceWithBothCreditModes scope
      keys ids tokenId state state
  | segment {before middle after}
      (step : ProductionAccountingTrace scope keys ids before middle)
      (tail : ProductionAccountingTraceWithBothCreditModes scope keys ids
        tokenId middle after) :
      ProductionAccountingTraceWithBothCreditModes scope keys ids tokenId
        before after
  | transfer {before after} (market : Fin markets)
      (step : ProductionSameMarketTransferWitness scope keys ids tokenId
        market before)
      (tail : ProductionAccountingTraceWithBothCreditModes scope keys ids
        tokenId step.nextState after) :
      ProductionAccountingTraceWithBothCreditModes scope keys ids tokenId
        before after
  | credit {before after}
      (step : ProductionSourceOrderCreditWitness scope keys ids tokenId before)
      (tail : ProductionAccountingTraceWithBothCreditModes scope keys ids
        tokenId step.nextState after) :
      ProductionAccountingTraceWithBothCreditModes scope keys ids tokenId
        before after
  | creditNoFee {before after}
      (step : ProductionSourceOrderCreditNoFeeWitness scope keys ids tokenId before)
      (tail : ProductionAccountingTraceWithBothCreditModes scope keys ids
        tokenId step.nextState after) :
      ProductionAccountingTraceWithBothCreditModes scope keys ids tokenId
        before after

/-- Complete stored-share reconciliation and the per-token aggregate cash
gate are inductive across both credit branches, transfers, settlements,
index batches, and clock refreshes. -/
theorem ProductionAccountingTraceWithBothCreditModes.preserves_slot_and_token_cash
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hIds : Function.Injective ids)
    (hTokenPool : scope.pool ≠ tokenId)
    (hTokenController : scope.controller ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithBothCreditModes scope keys ids
      tokenId before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after ∧
    tokenCashTotal keys tokenId after ≤
      sacBalOf tokenId after.env.state.store scope.pool := by
  induction trace with
  | nil => exact ⟨hBefore, hBacked⟩
  | @segment before middle after step tail ih =>
      have hStep := step.preserves_slot_invariant scope keys ids before middle
        hContracts hKeys hIds hBefore hSupplyReadable hDebtReadable
      have hCash := step.preserves_token_cash scope keys ids tokenId before
        middle hContracts hKeys hIds hTokenPool hTokenController hBefore
        hSupplyReadable hDebtReadable
      have hBackedMiddle : tokenCashTotal keys tokenId middle ≤
          sacBalOf tokenId middle.env.state.store scope.pool := by
        rw [hCash.1, hCash.2]
        exact hBacked
      have hSupplyMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hSupplyReadable
      have hDebtMiddle : middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          middle.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2]
        exact hDebtReadable
      exact ih hStep.1 hBackedMiddle hSupplyMiddle hDebtMiddle
  | transfer market step tail ih =>
      have hKeysEncoded : Function.Injective
          (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
        fun _ _ h => hKeys (productionPoolStateKey_injective h)
      have hStepInv := step.preserves_slot_invariant hBefore hContracts
        hTokenController hTokenPool hKeysEncoded hIds
      have hStepCash := step.preserves_token_cash_backing hBefore hContracts
        hTokenController hTokenPool hBacked
      have hCtx := step.preserves_ctx
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hCtx]
        exact hDebtReadable
      exact ih hStepInv hStepCash.1 hSupplyMiddle hDebtMiddle
  | credit step tail ih =>
      have hStep := step.preserves_slot_and_token_cash hBefore hContracts
        hKeys hIds hTokenController hTokenPool hBacked
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2.2.2.2]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2.2.2.2]
        exact hDebtReadable
      exact ih hStep.1 hStep.2.1 hSupplyMiddle hDebtMiddle
  | creditNoFee step tail ih =>
      have hStep := step.preserves_slot_and_token_cash hBefore hContracts
        hKeys hIds hTokenController hTokenPool hBacked
      have hSupplyMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2.2.2.2]
        exact hSupplyReadable
      have hDebtMiddle : step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
          step.nextState.env.ctx.storage.footprint
          ⟨scope.controller, .persistent,
            rawDebtCodec.encodeKey scope.account⟩ = some .readWrite := by
        rw [hStep.2.2.2.2]
        exact hDebtReadable
      exact ih hStep.1 hStep.2.1 hSupplyMiddle hDebtMiddle

/-- A later call reads the debtor and receiver's committed controller maps
and the repaid pool state after source-ordered receipt, repayment write,
refund, and controller writes with no fee-seizure call. -/
theorem readProductionCreditNoFee_after_source_order
    (scope : SettlementScope) (receiver : Std.U64)
    (key : ProductionMarketKey)
    (tokenId payerId : Auth.ContractId) {env next : EnvState}
    {offered refund : Int}
    {debtState : types.pool.PoolStateRaw}
    {debtorSupply : RawSupplyMap} {debtorDebt : RawDebtMap}
    {receiverSupply : RawSupplyMap}
    (hContracts : scope.controller ≠ scope.pool)
    (hTokenPool : scope.pool ≠ tokenId)
    (hAccounts : scope.account ≠ receiver)
    (hCommit : commitProductionCreditNoFeeSourceOrder scope receiver
      key tokenId payerId env offered refund debtState
      debtorSupply debtorDebt receiverSupply = ok next) :
    readProductionCreditCollateral scope receiver key next =
      ok (debtorSupply, receiverSupply, debtState) ∧
    readRawDebt next scope.controller scope.account = ok debtorDebt := by
  unfold commitProductionCreditNoFeeSourceOrder at hCommit
  obtain ⟨afterInbound, _, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRepay, hRepay, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterRefund, hRefund, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorSupply, hDebtorSupply, hCommit⟩ := result_bind_ok hCommit
  obtain ⟨afterDebtorDebt, hDebtorDebt, hReceiverSupply⟩ :=
    result_bind_ok hCommit
  have hPoolRead := readAt_after_set hRepay
    (productionPoolStateCodec_roundtrip debtState)
  have hPoolAfterRefund : readAt afterRefund scope.pool
      productionPoolStateCodec key = readAt afterRepay scope.pool
      productionPoolStateCodec key := by
    apply readAt_frame (sacTransferOn_elim hRefund).1
    apply sacTransferOn_preserves_non_sac_slots hRefund
    · simp
    · intro owner hEq
      exact hTokenPool (congrArg Storage.Slot.contract hEq)
  have hDebtorSupplyRead := readRawSupply_after_write hDebtorSupply
  have hDebtorDebtRead := readRawDebt_after_write hDebtorDebt
  have hReceiverSupplyRead := readRawSupply_after_write hReceiverSupply
  have hPoolAfterDebtorSupply := rawSupplyWrite_frame hDebtorSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolAfterDebtorDebt := rawDebtWrite_frame hDebtorDebt
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hPoolAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.pool) (otherCodec := productionPoolStateCodec)
    (key := key)
    (fun h => hContracts (congrArg Storage.Slot.contract h).symm)
  have hSupplyAfterDebt := rawDebtWrite_frame hDebtorDebt
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "SupplyPositions".toByteArray ≠
        "BorrowPositions".toByteArray) hKey)
  have hSupplyAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.controller) (otherCodec := rawSupplyCodec)
    (key := scope.account) (by
      intro h
      exact hAccounts (rawSupplyCodec_key_injective
        (congrArg Storage.Slot.key h)))
  have hDebtAfterReceiver := rawSupplyWrite_frame hReceiverSupply
    (contract := scope.controller) (otherCodec := rawDebtCodec)
    (key := scope.account) (by
      intro h
      have hKey := congrArg Storage.Slot.key h
      simp [rawSupplyCodec, rawDebtCodec, StorageCodecs.taggedKey] at hKey
      exact (by decide : "BorrowPositions".toByteArray ≠
        "SupplyPositions".toByteArray) hKey.1)
  have hDebtorSupplyNext : readRawSupply next scope.controller scope.account =
      ok debtorSupply := by
    unfold readRawSupply at hDebtorSupplyRead ⊢
    rw [hSupplyAfterReceiver, hSupplyAfterDebt, hDebtorSupplyRead]
  have hDebtorDebtNext : readRawDebt next scope.controller scope.account =
      ok debtorDebt := by
    unfold readRawDebt at hDebtorDebtRead ⊢
    rw [hDebtAfterReceiver, hDebtorDebtRead]
  have hPoolNext : readAt next scope.pool productionPoolStateCodec key =
      ok (some debtState) := by
    rw [hPoolAfterReceiver, hPoolAfterDebtorDebt,
      hPoolAfterDebtorSupply, hPoolAfterRefund, hPoolRead]
  constructor
  · unfold readProductionCreditCollateral
    rw [hDebtorSupplyNext, bind_ok, hReceiverSupplyRead, bind_ok,
      hPoolNext, bind_ok]
  · exact hDebtorDebtNext

theorem ProductionAccountingTraceWithBothCreditModes.next_call_reads
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (tokenId : Auth.ContractId)
    (before after : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hTokenController : scope.controller ≠ tokenId)
    (hTokenPool : scope.pool ≠ tokenId)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys
      allAccountIds before)
    (hBacked : tokenCashTotal keys tokenId before ≤
      sacBalOf tokenId before.env.state.store scope.pool)
    (hSupplyReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey scope.account⟩ = some .readWrite)
    (hDebtReadable : before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readOnly ∨
      before.env.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey scope.account⟩ = some .readWrite)
    (trace : ProductionAccountingTraceWithBothCreditModes scope keys
      allAccountIds tokenId before after)
    (hStore : nextCall.state.store = after.env.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (after.caches market) (after.caches market).current_timestamp =
      ok (some (after.caches market)) ∧
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (after.books market i) := by
  have hAfter := (ProductionAccountingTraceWithBothCreditModes.preserves_slot_and_token_cash
    scope keys allAccountIds tokenId before after hContracts hKeys
    allAccountIds_injective hTokenPool hTokenController hBefore hBacked
    hSupplyReadable hDebtReadable trace).1
  exact ProductionNetSettlementSlotInvariant.next_call_reads
    scope keys after nextCall market id hAfter hStore
    hNextPool hNextSupply hNextDebt

/-! A settlement trace whose account may change at every step. -/

def SettlementScope.withAccount (scope : SettlementScope) (account : Std.U64) :
    SettlementScope :=
  { scope with account }

/-- Unlike `ProductionAccountingTrace`, each settlement may select a different
controller account. Read permissions are required for that step's account
only; index updates and clock refreshes may be interleaved freely. -/
inductive ProductionCrossAccountSettlementTrace {markets accounts : Nat}
    (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64) :
    ProductionNetSettlementState markets accounts →
    ProductionNetSettlementState markets accounts → Prop where
  | nil (state) : ProductionCrossAccountSettlementTrace scope keys ids state state
  | settle {before after} (account : Std.U64)
      (w : ProductionNetSettlementWitness (scope.withAccount account)
        keys ids before)
      (supplyReadable : before.env.ctx.storage.footprint
        ⟨scope.controller, .persistent,
          rawSupplyCodec.encodeKey account⟩ = some .readOnly ∨
        before.env.ctx.storage.footprint
        ⟨scope.controller, .persistent,
          rawSupplyCodec.encodeKey account⟩ = some .readWrite)
      (debtReadable : before.env.ctx.storage.footprint
        ⟨scope.controller, .persistent,
          rawDebtCodec.encodeKey account⟩ = some .readOnly ∨
        before.env.ctx.storage.footprint
        ⟨scope.controller, .persistent,
          rawDebtCodec.encodeKey account⟩ = some .readWrite)
      (tail : ProductionCrossAccountSettlementTrace scope keys ids
        w.nextState after) :
      ProductionCrossAccountSettlementTrace scope keys ids before after
  | index {before after : ProductionNetSettlementState markets accounts}
      {nextEnv : EnvState}
      {nextCaches : Fin markets → market_cache.Cache}
      {batch : List (Fin markets)}
      (step : ProductionIndexBatchTrace scope.pool keys
        before.env before.caches batch nextEnv nextCaches)
      (tail : ProductionCrossAccountSettlementTrace scope keys ids
        ⟨nextCaches, before.books, nextEnv⟩ after) :
      ProductionCrossAccountSettlementTrace scope keys ids before after
  | refresh {before after} (market : Fin markets) (now : Std.U64)
      (hAdvance : (before.caches market).current_timestamp.val ≤ now.val)
      (tail : ProductionCrossAccountSettlementTrace scope keys ids
        (before.withTime market now) after) :
      ProductionCrossAccountSettlementTrace scope keys ids before after

/-- Every market's shares, pool bounds, and decoded controller/pool slots
reconcile after an arbitrary finite cross-account settlement trace. -/
theorem ProductionCrossAccountSettlementTrace.preserves_slot_invariant
    {markets accounts : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (ids : Fin accounts → Std.U64)
    (before after : ProductionNetSettlementState markets accounts)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys) (hIds : Function.Injective ids)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys ids before)
    (trace : ProductionCrossAccountSettlementTrace scope keys ids before after) :
    ProductionNetSettlementSlotInvariant scope keys ids after := by
  induction trace with
  | nil => exact hBefore
  | settle account w supplyReadable debtReadable tail ih =>
      have hLocal : ∀ {s : ProductionNetSettlementState markets accounts},
          ProductionNetSettlementSlotInvariant scope keys ids s →
          ProductionNetSettlementSlotInvariant
            (scope.withAccount account) keys ids s := by
        intro s h
        exact ⟨h.reconcile,
          by simpa [SettlementScope.withAccount] using h.controller,
          by simpa [SettlementScope.withAccount] using h.pool,
          h.inv, h.rates, h.ceil, h.decimals⟩
      have hNext := w.preserves_slot_invariant (hLocal hBefore)
        hContracts hKeys hIds
        supplyReadable debtReadable
      have hBase : ProductionNetSettlementSlotInvariant scope keys ids
          w.nextState :=
        ⟨hNext.reconcile,
          by simpa [SettlementScope.withAccount] using hNext.controller,
          by simpa [SettlementScope.withAccount] using hNext.pool,
          hNext.inv, hNext.rates, hNext.ceil, hNext.decimals⟩
      exact ih hBase
  | index step tail ih =>
      have hKeysEncoded : Function.Injective
          (fun m => productionPoolStateCodec.encodeKey (keys m)) :=
        fun _ _ h => hKeys (productionPoolStateKey_injective h)
      have hNext := ProductionIndexBatchTrace.preserves_slot_invariant
        scope keys ids _ hContracts hKeysEncoded step hBefore
      exact ih hNext
  | refresh market now hAdvance tail ih =>
      exact ih (ProductionNetSettlementSlotInvariant.withTime
        scope keys ids _ market now hBefore)

/-- A later call can load any market and account from the final committed
store, even when successive settlements involved different accounts. -/
theorem ProductionCrossAccountSettlementTrace.next_call_reads
    {markets : Nat} (scope : SettlementScope)
    (keys : Fin markets → ProductionMarketKey)
    (before after : ProductionNetSettlementState markets (2^64))
    (nextCall : EnvState) (market : Fin markets) (id : Std.U64)
    (hContracts : scope.controller ≠ scope.pool)
    (hKeys : Function.Injective keys)
    (hBefore : ProductionNetSettlementSlotInvariant scope keys
      allAccountIds before)
    (trace : ProductionCrossAccountSettlementTrace scope keys
      allAccountIds before after)
    (hStore : nextCall.state.store = after.env.state.store)
    (hNextPool : nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.pool, .persistent,
        productionPoolStateCodec.encodeKey (keys market)⟩ = some .readWrite)
    (hNextSupply : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawSupplyCodec.encodeKey id⟩ = some .readWrite)
    (hNextDebt : nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readOnly ∨
      nextCall.ctx.storage.footprint
      ⟨scope.controller, .persistent,
        rawDebtCodec.encodeKey id⟩ = some .readWrite) :
    loadCacheFromHost nextCall scope.pool (keys market)
      (after.caches market) (after.caches market).current_timestamp =
      ok (some (after.caches market)) ∧
    ∃ i : Fin (2^64), allAccountIds i = id ∧
      readAccountSharesRaw scope.controller
        (productionPositionKey (keys market)) id nextCall =
        ok (after.books market i) := by
  have hAfter := trace.preserves_slot_invariant scope keys allAccountIds
    before after hContracts hKeys allAccountIds_injective hBefore
  exact ProductionNetSettlementSlotInvariant.next_call_reads
    scope keys after nextCall market id hAfter hStore
    hNextPool hNextSupply hNextDebt

end SorobanBridge.NetSettlement

#assert_module_standard_axioms
