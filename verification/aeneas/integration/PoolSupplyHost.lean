import PoolAeneas.Proofs.SupplyBatch
import PoolAeneas.Proofs.SupplyRounding
import PoolAeneas.Proofs.ValueCeiling
import PoolAeneas.Proofs.BorrowVertical
import PoolAeneas.Proofs.RepayVertical
import PoolAeneas.Proofs.Legs2
import PoolAeneas.Proofs.SettlementBacking
import SourceBranches.PoolRepayRefund
import SorobanLean.Host.GuestLedger
import SorobanLean.Host.BudgetDispatch
import SorobanLean.Host.StellarAsset

namespace LendingVerification.PoolSupplyHost

open Aeneas Aeneas.Std pool_aeneas SorobanLean.Host

abbrev Key := types.pool.HubAssetKey
abbrev Entry := types.pool.PoolSupplyEntry
abbrev Snapshot := types.pool.MarketStateSnapshot

def pushAuthFrame (state : GuestLedger.State) (invocation : Auth.Invocation RuntimeVal) :
    GuestLedger.State :=
  { state with
    auth := state.auth.pushFrame invocation
    signedAuthorization := state.signedAuthorization.map (·.pushFrame invocation) }

def popSignedFrame (state : GuestLedger.State) : GuestLedger.State :=
  { state with signedAuthorization := state.signedAuthorization.map (·.popFrame) }

/-- The selected nonce persists independently of invocation matching frames. -/
def signedNonceAt (state : GuestLedger.State) (slot : Storage.Slot Unit AuthNonce.Key) :
    Option (Storage.Entry Unit) :=
  state.signedAuthorization.bind (fun signed => signed.nonces slot)

@[simp] theorem signed_nonce_after_push (state : GuestLedger.State)
    (invocation : Auth.Invocation RuntimeVal) (slot : Storage.Slot Unit AuthNonce.Key) :
    signedNonceAt (pushAuthFrame state invocation) slot = signedNonceAt state slot := by
  unfold signedNonceAt pushAuthFrame
  cases state.signedAuthorization <;> rfl

@[simp] theorem signed_nonce_after_pop (state : GuestLedger.State) (slot : Storage.Slot Unit AuthNonce.Key) :
    signedNonceAt (popSignedFrame state) slot = signedNonceAt state slot := by
  unfold signedNonceAt popSignedFrame
  cases state.signedAuthorization <;> rfl

/-- Execute a Stellar Asset Contract child call under its own
authorization frame. The caller's authorization tracker survives the pop. -/
def callSac (token : GuestLedger.Context) (state : GuestLedger.State)
    (function : String) (args : List RuntimeVal) (check : StellarAsset.Authorize) :
    Except SorobanLean.Wasm.Trap (RuntimeVal × GuestLedger.State) := do
  let framed := pushAuthFrame state ⟨token.contractId, function, args⟩
  let (value, next) ← StellarAsset.invoke token framed function args check
  return (value, popSignedFrame { next with auth := next.auth.popFrame })

abbrev TokenRegistry := BitVec 256 → Option GuestLedger.Context

def resolveSac (address : Nat → RuntimeVal) (tokenAt : TokenRegistry) (market : Key) :
    Except SorobanLean.Wasm.Trap GuestLedger.Context := do
  let .contractAddress id := address market.asset | throw .typeMismatch
  let some token := tokenAt id | throw GuestCall.invalidAction
  unless token.contractId = id do throw GuestCall.invalidAction
  return token

private def field (label : String) (value : RuntimeVal) : RuntimeVal × RuntimeVal :=
  (.symbol label.toUTF8, value)

private def signed (value : I128) : RuntimeVal := .int128 .signed (BitVec.ofInt 128 value.val)
private def u32 (value : U32) : RuntimeVal := .u32 (BitVec.ofNat 32 value.val)
private def u64 (value : U64) : RuntimeVal := .u64 (BitVec.ofNat 64 value.val)

private def poolMarketKey (tag : String) (address : Nat → RuntimeVal) (key : Key) : RuntimeVal :=
  .vector [.symbol tag.toUTF8,
    .map [field "asset" (address key.asset), field "hub_id" (u32 key.hub_id)]]

def marketKey := poolMarketKey "State"
def paramsKey := poolMarketKey "Params"

private def decodeI128 : RuntimeVal → Option I128
  | .int128 .signed word => some ⟨word⟩
  | _ => none

private def decodeU32 : RuntimeVal → Option U32
  | .u32 word => some ⟨word⟩
  | _ => none

private def decodeU64 : RuntimeVal → Option U64
  | .u64 word => some ⟨word⟩
  | _ => none

private def decodeBool : RuntimeVal → Option Bool
  | .bool value => some value
  | _ => none

private def getField (fields : List (RuntimeVal × RuntimeVal)) (label : String) : Option RuntimeVal :=
  ((fields.find? fun pair => pair.1 == .symbol label.toUTF8).map Prod.snd)

def decodeState : RuntimeVal → Option aeneas_pool_shim.MarketState
  | .map fields => do
    let read := getField fields
    return ⟨← read "supplied" >>= decodeI128, ← read "borrowed" >>= decodeI128,
      ← read "revenue" >>= decodeI128, ← read "borrow_index" >>= decodeI128,
      ← read "supply_index" >>= decodeI128, ← read "last_timestamp" >>= decodeU64,
      ← read "cash" >>= decodeI128⟩
  | _ => none

def decodeParams (addressId : RuntimeVal → Option Nat) : RuntimeVal → Option aeneas_pool_shim.MarketParams
  | .map fields => do
    let read := getField fields
    return ⟨← read "max_borrow_rate" >>= decodeI128, ← read "base_borrow_rate" >>= decodeI128,
      ← read "slope1" >>= decodeI128, ← read "slope2" >>= decodeI128, ← read "slope3" >>= decodeI128,
      ← read "mid_utilization" >>= decodeI128, ← read "optimal_utilization" >>= decodeI128,
      ← read "max_utilization" >>= decodeI128, ← read "reserve_factor" >>= decodeU32,
      ← read "is_flashloanable" >>= decodeBool, ← read "flashloan_fee" >>= decodeU32,
      ← read "asset_id" >>= addressId, ← read "asset_decimals" >>= decodeU32⟩
  | _ => none

/-- The SDK's persistent get returns none for a missing key, and the Pool
maps that case to PoolNotInitialized. Other storage errors propagate. -/
def readPoolData (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (key : RuntimeVal) : Except SorobanLean.Wasm.Trap RuntimeVal :=
  (Storage.getContractData ctx store .persistent key).mapError fun
    | .missingValue => .hostError 0 30
    | error => GuestStorage.errorTrap error

theorem read_pool_data_same_access {first second : GuestLedger.StorageContext} {store key}
    (contract : first.currentContract = second.currentContract)
    (access : Storage.enforce first (first.slot .persistent key) .readOnly =
      Storage.enforce second (second.slot .persistent key) .readOnly) :
    readPoolData first store key = readPoolData second store key := by
  have slot : first.slot .persistent key = second.slot .persistent key := by
    simp [Storage.Context.slot, contract]
  unfold readPoolData
  rw [Storage.get_contract_data_spec, Storage.get_contract_data_spec, access, slot]

/-- This read-only view is used to state accounting facts about the whole
ledger. Executions continue to check their own storage footprints. -/
def marketAccountingView (ctx : GuestLedger.StorageContext) : GuestLedger.StorageContext :=
  { ctx with footprint := fun _ => some .readOnly }

theorem market_accounting_access (ctx : GuestLedger.StorageContext) (key : RuntimeVal) :
    Storage.enforce (marketAccountingView ctx) (ctx.slot .persistent key) .readOnly = .ok () := by
  simp [marketAccountingView, Storage.enforce, Storage.Access.permits]

private theorem pool_data_read_access {ctx store key value}
    (read : readPoolData ctx store key = .ok value) :
    Storage.enforce ctx (ctx.slot .persistent key) .readOnly = .ok () := by
  unfold readPoolData at read
  rw [Storage.get_contract_data_spec] at read
  cases permitted : Storage.enforce ctx (ctx.slot .persistent key) .readOnly with
  | error error => rw [permitted] at read; contradiction
  | ok result => cases result; rfl

private def readDecoded (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (key : RuntimeVal) (decode : RuntimeVal → Option α) : Aeneas.Std.Result α :=
  match readPoolData ctx store key with
  | .error _ => .fail .panic
  | .ok value =>
    match decode value with
    | none => .fail .panic
    | some row => .ok row

/-- Supply's extracted reads use the same persistent ledger and timestamp as
the typed Host invocation. -/
def ledgerEnv (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (timestamp : BitVec 64) (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) :
    aeneas_pool_shim.Env where
  timestampSeconds := ⟨timestamp⟩
  marketExists hub asset :=
    match Storage.hasContractData ctx store .persistent (paramsKey address ⟨hub, asset⟩) with
    | .ok present => .ok present
    | .error _ => .fail .panic
  params hub asset := readDecoded ctx store (paramsKey address ⟨hub, asset⟩) (decodeParams addressId)
  state hub asset := readDecoded ctx store (marketKey address ⟨hub, asset⟩) decodeState

theorem ledger_env_params_of_read {ctx store timestamp address addressId} {key : Key}
    (read : readPoolData ctx store (paramsKey address key) = .ok raw)
    (decoded : decodeParams addressId raw = some params) :
    (ledgerEnv ctx store timestamp address addressId).params key.hub_id key.asset = .ok params := by
  cases key
  simp [ledgerEnv, readDecoded, read, decoded]

theorem ledger_env_params_reads_pool_data {ctx store timestamp address addressId} {key : Key}
    (ran : (ledgerEnv ctx store timestamp address addressId).params key.hub_id key.asset = .ok params) :
    ∃ raw, readPoolData ctx store (paramsKey address key) = .ok raw := by
  cases key
  rename_i hub asset
  cases read : readPoolData ctx store (paramsKey address ⟨hub, asset⟩) with
  | error error => simp [ledgerEnv, readDecoded, read] at ran
  | ok raw => exact ⟨raw, rfl⟩

theorem ledger_env_state_of_read {ctx store timestamp address addressId} {key : Key}
    (read : readPoolData ctx store (marketKey address key) = .ok raw)
    (decoded : decodeState raw = some state) :
    (ledgerEnv ctx store timestamp address addressId).state key.hub_id key.asset = .ok state := by
  cases key
  simp [ledgerEnv, readDecoded, read, decoded]

/-- The generated cache loader consumes the exact values read from the two
persistent keys, with the invocation's checked millisecond clock. -/
theorem ledger_cache_load {ctx store timestamp address addressId} (key : Key)
    (paramVal stateVal : RuntimeVal) (params : aeneas_pool_shim.MarketParams)
    (state : aeneas_pool_shim.MarketState) (typedParams : types.pool.MarketParams)
    (typedState : types.pool.PoolState) (now : U64)
    (paramRead : Storage.getContractData ctx store .persistent (paramsKey address key) = .ok paramVal)
    (stateRead : Storage.getContractData ctx store .persistent (marketKey address key) = .ok stateVal)
    (paramDecode : decodeParams addressId paramVal = some params)
    (stateDecode : decodeState stateVal = some state)
    (paramConvert : types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from
      params.toRaw = .ok typedParams)
    (stateConvert : types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from
      state.toRaw = .ok typedState)
    (clock : time.now_ms (ledgerEnv ctx store timestamp address addressId) = .ok now) :
    market_cache.Cache.load (ledgerEnv ctx store timestamp address addressId) key =
      .ok {
        env := ledgerEnv ctx store timestamp address addressId
        hub_asset := key
        params := typedParams
        last_timestamp := typedState.last_timestamp
        current_timestamp := now
        supplied := typedState.supplied
        borrowed := typedState.borrowed
        revenue := typedState.revenue
        borrow_index := typedState.borrow_index
        supply_index := typedState.supply_index
        cash := typedState.cash } := by
  have cloneKey : types.pool.HubAssetKey.Insts.CoreCloneClone.clone key = .ok key := by
    cases key
    simp [types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
      aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, lift]
  have hparams : storage.read_params (ledgerEnv ctx store timestamp address addressId) key =
      .ok params.toRaw := by
    simp only [storage.read_params, ledgerEnv, readDecoded, readPoolData, paramRead, Except.mapError, paramDecode, bind_ok]
  have hstate : storage.read_state (ledgerEnv ctx store timestamp address addressId) key =
      .ok state.toRaw := by
    simp only [storage.read_state, ledgerEnv, readDecoded, readPoolData, stateRead, Except.mapError, stateDecode, bind_ok]
  simp only [market_cache.Cache.load, hparams, hstate, storage.renew_market,
    paramConvert, stateConvert, clock, cloneKey, aeneas_pool_shim.Env.Insts.CoreCloneClone.clone,
    bind_ok]

/-- A missing Params row is the first cache-read failure. Preserve its
contract code at the SDK boundary while identifying the erased Aeneas panic. -/
theorem missing_supply_params {ctx store timestamp address addressId} (key : Key)
    (missing : Storage.getContractData ctx store .persistent (paramsKey address key) =
      .error .missingValue) :
    readPoolData ctx store (paramsKey address key) = .error (.hostError 0 30) ∧
      market_cache.Cache.load (ledgerEnv ctx store timestamp address addressId) key =
        .fail .panic := by
  have trap : readPoolData ctx store (paramsKey address key) = .error (.hostError 0 30) := by
    simp [readPoolData, missing, Except.mapError]
  exact ⟨trap, by simp [market_cache.Cache.load, storage.read_params, ledgerEnv, readDecoded, trap]⟩

/-- State is only read after Params passes decoding. A missing State row
returns the same contract error before accrual or accounting. -/
theorem missing_supply_state {ctx store timestamp address addressId} (key : Key)
    (params : RuntimeVal) (typed : aeneas_pool_shim.MarketParams)
    (read : readPoolData ctx store (paramsKey address key) = .ok params)
    (decoded : decodeParams addressId params = some typed)
    (missing : Storage.getContractData ctx store .persistent (marketKey address key) =
      .error .missingValue) :
    readPoolData ctx store (marketKey address key) = .error (.hostError 0 30) ∧
      market_cache.Cache.load (ledgerEnv ctx store timestamp address addressId) key =
        .fail .panic := by
  have trap : readPoolData ctx store (marketKey address key) = .error (.hostError 0 30) := by
    simp [readPoolData, missing, Except.mapError]
  exact ⟨trap, by simp [market_cache.Cache.load, storage.read_params, storage.read_state,
    ledgerEnv, readDecoded, read, decoded, trap]⟩

/-- The SDK source maps checked milliseconds overflow to MathOverflow. -/
def poolClock (env : aeneas_pool_shim.Env) : Except SorobanLean.Wasm.Trap U64 :=
  match (time.now_ms env).match with
  | .ok now => .ok now
  | _ => .error (.hostError 0 33)

theorem supply_clock_overflow (env : aeneas_pool_shim.Env)
    (overflow : ¬ UScalar.inBounds .U64 (env.timestampSeconds.val * (1000#u64).val)) :
    time.now_ms env = .fail .integerOverflow ∧ poolClock env = .error (.hostError 0 33) := by
  have exceeds : ¬ UScalar.check_bounds .U64 (env.timestampSeconds.val * (1000#u64).val) :=
    fun h => overflow (UScalar.check_bounds_imp_inBounds h)
  have rejected : time.now_ms env = .fail .integerOverflow := by
    change UScalar.mul env.timestampSeconds (1000#u64) = _
    rw [UScalar.mul, UScalar.tryMk, UScalar.tryMkOpt, dite_eq_right exceeds]
    rfl
  exact ⟨rejected, by simp [poolClock, rejected]⟩

theorem supply_clock_representable (env : aeneas_pool_shim.Env)
    (fits : UScalar.inBounds .U64 (env.timestampSeconds.val * (1000#u64).val)) :
    ∃ now, time.now_ms env = .ok now := by
  change ∃ now, UScalar.mul env.timestampSeconds (1000#u64) = .ok now
  have checked := (UScalar.check_bounds_eq_inBounds .U64 _).2 fits
  rw [UScalar.mul, UScalar.tryMk, UScalar.tryMkOpt, dite_eq_left checked]
  exact ⟨_, rfl⟩

/-- The synchronized cache follows from the generated cache load and accrual
proof. The starting invariant and validated rate model are protocol premises. -/
private theorem rustBindSucceeded {act : Result α} {next : α → Result β} {value : β}
    (ran : act >>= next = .ok value) :
    ∃ observed, act = .ok observed ∧ next observed = .ok value := by
  cases result : act.match with
  | ok observed =>
    have ranAct := Result.match.isOk.mp result
    exact ⟨observed, ranAct, by simpa [ranAct] using ran⟩
  | div =>
    have ranAct := Result.match.isDiv.mp result
    simp [ranAct] at ran
  | vis effect continuation =>
    have ranAct := Result.match.isVis.mp result
    simp [ranAct] at ran

private theorem loaded_cache_keeps_market_key {env key cache}
    (ran : market_cache.Cache.load env key = .ok cache) : cache.hub_asset = key := by
  have cloneKey : types.pool.HubAssetKey.Insts.CoreCloneClone.clone key = .ok key := by
    cases key
    simp [types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
      aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, lift]
  simp only [market_cache.Cache.load, storage.renew_market, bind_ok, cloneKey,
    aeneas_pool_shim.Env.Insts.CoreCloneClone.clone] at ran
  obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
  obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
  obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
  obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
  obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
  rw [← Result.ok_injective ran]

theorem ledger_market_ready {ctx store timestamp address addressId} (entry : Entry)
    (loaded : market_cache.Cache)
    (load : market_cache.Cache.load (ledgerEnv ctx store timestamp address addressId)
      entry.action.hub_asset = .ok loaded)
    (invariant : PoolAeneas.Proofs.PoolInv loaded)
    (model : PoolAeneas.RatesProofs.ValidRateModel loaded.params)
    (decimals : loaded.params.asset_decimals.val ≤ 18) :
    PoolAeneas.Proofs.SupplyMarketReady (ledgerEnv ctx store timestamp address addressId) entry := by
  obtain ⟨synced, returned, inv, _, sameParams, _, _, sameKey⟩ :=
    PoolAeneas.Proofs.spec_imp_eq_ok (PoolAeneas.Proofs.synced_market_spec
      _ entry.action.hub_asset loaded load invariant model)
  exact ⟨synced, returned, inv, by rwa [sameParams], sameKey.trans (loaded_cache_keeps_market_key load)⟩

def stateVal (state : types.pool.PoolStateRaw) : RuntimeVal :=
  .map [field "borrow_index" (signed state.borrow_index), field "borrowed" (signed state.borrowed),
    field "cash" (signed state.cash), field "last_timestamp" (u64 state.last_timestamp),
    field "revenue" (signed state.revenue), field "supplied" (signed state.supplied),
    field "supply_index" (signed state.supply_index)]

def snapshotVal (address : Nat → RuntimeVal) (snapshot : Snapshot) : RuntimeVal :=
  .vector [u32 snapshot.hub_asset.hub_id, address snapshot.hub_asset.asset, u64 snapshot.timestamp,
    signed snapshot.supply_index, signed snapshot.borrow_index, signed snapshot.cash,
    signed snapshot.supplied, signed snapshot.borrowed, signed snapshot.revenue]

def batchTopics : List RuntimeVal :=
  [.symbol "market".toUTF8, .symbol "batch_state_update".toUTF8]

/-- Accounting effects expressed using the shared Soroban storage and event models. -/
structure Effects where
  store : GuestLedger.Store
  events : GuestEvents.Buffer

def writeMarkets (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (store : GuestLedger.Store) (caches : List market_cache.Cache) :
    Except Storage.Error GuestLedger.Store :=
  caches.foldlM (fun current cache =>
    Storage.putContractData ctx current .persistent (marketKey address cache.hub_asset)
      (stateVal (PoolAeneas.Proofs.supplyWritePayload cache))) store

def applyEffects (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (before : Effects) (caches : List market_cache.Cache) (snapshots : List Snapshot) :
    Except Storage.Error Effects := do
  let store ← writeMarkets ctx address before.store caches
  let events := if snapshots.isEmpty then before.events else
    GuestEvents.record before.events ctx.currentContract batchTopics
      (.vector (snapshots.map (snapshotVal address)))
  return ⟨store, events⟩

theorem write_markets_frame (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (caches : List market_cache.Cache) (before after : GuestLedger.Store)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (outside : ∀ cache ∈ caches, slot ≠ ctx.slot .persistent (marketKey address cache.hub_asset))
    (writes : writeMarkets ctx address before caches = .ok after) :
    after slot = before slot := by
  induction caches generalizing before with
  | nil =>
    change Except.ok before = Except.ok after at writes
    rw [← Except.ok.inj writes]
  | cons cache more ih =>
    simp only [writeMarkets, List.foldlM_cons] at writes
    cases first : Storage.putContractData ctx before .persistent (marketKey address cache.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) with
    | error error => simp [first, Bind.bind, Except.bind] at writes
    | ok middle =>
      have later : writeMarkets ctx address middle more = .ok after := by
        simpa [first, Bind.bind, Except.bind, writeMarkets] using writes
      have unchanged := Storage.put_contract_data_effect ctx before middle .persistent
        (marketKey address cache.hub_asset) (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) first
      exact (ih middle (fun c h => outside c (List.mem_cons_of_mem _ h)) later).trans
        (unchanged.2.2 slot (outside cache (by simp)))

/-- A write is visible at its exact ledger slot when subsequent writes use
different keys. Earlier writes may address any slot. -/
theorem write_market_visible (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (earlier later : List market_cache.Cache) (cache : market_cache.Cache)
    (before after : GuestLedger.Store)
    (separate : ∀ next ∈ later, ctx.slot .persistent (marketKey address cache.hub_asset) ≠
      ctx.slot .persistent (marketKey address next.hub_asset))
    (writes : writeMarkets ctx address before (earlier ++ cache :: later) = .ok after) :
    Storage.valueAt after (ctx.slot .persistent (marketKey address cache.hub_asset)) =
      some (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) := by
  induction earlier generalizing before with
  | nil =>
    simp only [List.nil_append, writeMarkets, List.foldlM_cons] at writes
    cases first : Storage.putContractData ctx before .persistent (marketKey address cache.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) with
    | error error => simp [first, Bind.bind, Except.bind] at writes
    | ok middle =>
      have tail : writeMarkets ctx address middle later = .ok after := by
        simpa [first, Bind.bind, Except.bind, writeMarkets] using writes
      have preserved := write_markets_frame ctx address later middle after _ separate tail
      exact (congrArg (fun entry => entry.map Storage.Entry.value) preserved).trans
        (Storage.put_contract_data_effect ctx before middle .persistent _ _ first).1
  | cons head more ih =>
    simp only [List.cons_append, writeMarkets, List.foldlM_cons] at writes
    cases first : Storage.putContractData ctx before .persistent (marketKey address head.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload head)) with
    | error error => simp [first, Bind.bind, Except.bind] at writes
    | ok middle =>
      exact ih middle (by simpa [first, Bind.bind, Except.bind, writeMarkets] using writes)

abbrev poolOwnerKey : RuntimeVal := .vector [.symbol "Owner".toUTF8]

/-- Ownable reads the instance key through SDK `Storage::get`. The SDK
checks presence before requesting the value. -/
def readPoolOwner (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store) :
    Except SorobanLean.Wasm.Trap (Option RuntimeVal) := do
  let present ← (Storage.hasContractData ctx store .instance poolOwnerKey).mapError GuestStorage.errorTrap
  if present then
    (Storage.getContractData ctx store .instance poolOwnerKey).mapError GuestStorage.errorTrap |>.map some
  else
    return none

theorem read_pool_owner_slot (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store) :
    readPoolOwner ctx store = .ok (Storage.valueAt store (ctx.slot .instance poolOwnerKey)) := by
  cases slot : Storage.valueAt store (ctx.slot .instance poolOwnerKey) <;>
    simp [readPoolOwner, Storage.hasContractData, Storage.getContractData, Storage.enforce_instance,
      slot, Except.mapError, Except.map, Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- The typed SDK conversion accepts both address kinds. A malformed
stored value fails its optimized conversion before `require_auth`. -/
def requirePoolOwner (state : GuestAuth.State) (stored : Option RuntimeVal) :
    Except SorobanLean.Wasm.Trap GuestAuth.State := do
  let owner ← match stored with
    | none => .error (.hostError 0 2100)
    | some (.address account) => .ok (.address account)
    | some (.contractAddress contract) => .ok (.contractAddress contract)
    | some _ => .error .unreachable
  let (wire, objects) ← GuestInt256.encode state.objects owner
  let reply := GuestAuth.invoke ⟨"a", "0", 0⟩ #[.i64 wire] none { state with objects }
  let _ ← reply.result
  return reply.state

def authorizeOwner (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (state : GuestAuth.State) : Except SorobanLean.Wasm.Trap GuestAuth.State := do
  requirePoolOwner state (← readPoolOwner ctx store)

private theorem read_pool_owner_absent {ctx store}
    (missing : Storage.getContractData ctx store .instance poolOwnerKey = .error .missingValue) :
    readPoolOwner ctx store = .ok none := by
  rw [read_pool_owner_slot]
  cases slot : Storage.valueAt store (ctx.slot .instance poolOwnerKey) with
  | none => rfl
  | some value =>
    simp [Storage.getContractData, Storage.enforce_instance, slot, Bind.bind, Except.bind,
      Pure.pure, Except.pure] at missing

theorem read_pool_owner_present {ctx store owner}
    (stored : Storage.getContractData ctx store .instance poolOwnerKey = .ok owner) :
    readPoolOwner ctx store = .ok (some owner) := by
  rw [read_pool_owner_slot]
  cases slot : Storage.valueAt store (ctx.slot .instance poolOwnerKey) <;>
    simp [Storage.getContractData, Storage.enforce_instance, slot, Bind.bind, Except.bind,
      Pure.pure, Except.pure] at stored ⊢
  exact stored

theorem authorize_owner_missing {ctx store state}
    (missing : Storage.getContractData ctx store .instance poolOwnerKey = .error .missingValue) :
    authorizeOwner ctx store state = .error (.hostError 0 2100) := by
  rw [authorizeOwner, read_pool_owner_absent missing]
  rfl

theorem authorize_owner_malformed {ctx store state owner}
    (stored : Storage.getContractData ctx store .instance poolOwnerKey = .ok owner)
    (notAccount : ∀ id, owner ≠ .address id)
    (notContract : ∀ id, owner ≠ .contractAddress id) :
    authorizeOwner ctx store state = .error .unreachable := by
  rw [authorizeOwner, read_pool_owner_present stored]
  cases owner <;> first | rfl | exact False.elim (notAccount _ rfl) | exact False.elim (notContract _ rfl)

private theorem authorize_owner_import_failed {ctx store state owner wire encoded error}
    (stored : Storage.getContractData ctx store .instance poolOwnerKey = .ok owner)
    (address : (∃ id, owner = .address id) ∨ ∃ id, owner = .contractAddress id)
    (encoding : GuestInt256.encode state.objects owner = .ok (wire, encoded))
    (failed : (GuestAuth.invoke ⟨"a", "0", 0⟩ #[.i64 wire] none { state with objects := encoded }).result =
      .error error) :
    authorizeOwner ctx store state = .error error := by
  rcases address with ⟨id, rfl⟩ | ⟨id, rfl⟩ <;>
    simp [authorizeOwner, read_pool_owner_present stored, requirePoolOwner, encoding, failed, Bind.bind, Except.bind]

/-- In the source-account mode, an owner grant that does not match the
current invocation fails as Auth/InvalidAction. -/
theorem authorize_owner_source_account_denied {ctx store state owner wire encoded}
    (stored : Storage.getContractData ctx store .instance (.vector [.symbol "Owner".toUTF8]) =
      .ok (.address owner))
    (encoding : GuestInt256.encode state.objects (.address owner) = .ok (wire, encoded))
    (decoded : GuestObjects.readAccount encoded wire = .ok owner)
    (denied : SourceAccountAuth.authorize state.auth owner .current = .error .invalidAction) :
    authorizeOwner ctx store state = .error (.hostError 9 6) := by
  apply authorize_owner_import_failed stored (.inl ⟨owner, rfl⟩) encoding
  rw [GuestAuth.require_auth_wire { state with objects := encoded } none wire owner decoded]
  simp [denied, GuestAuth.authTrap]

/-- In the modeled contract-invoker path, a different invoker without a
matching invoker grant fails as Auth/InvalidAction. -/
theorem authorize_owner_contract_denied {ctx store state owner wire encoded current invoker ancestors}
    (stored : Storage.getContractData ctx store .instance (.vector [.symbol "Owner".toUTF8]) =
      .ok (.contractAddress owner))
    (encoding : GuestInt256.encode state.objects (.contractAddress owner) = .ok (wire, encoded))
    (decoded : GuestObjects.readAddress encoded wire = .ok (.contractAddress owner))
    (frames : state.auth.frames = current :: invoker :: ancestors)
    (different : invoker.contract ≠ owner)
    (ungranted : InvokerAuth.consumeFirst current.contract owner .current state.auth.invokerTrackers =
      none) :
    authorizeOwner ctx store state = .error (.hostError 9 6) := by
  apply authorize_owner_import_failed stored (.inr ⟨owner, rfl⟩) encoding
  rw [GuestAuth.require_auth_contract_noninvoker_wire { state with objects := encoded } none wire owner
    current invoker ancestors frames decoded different ungranted]
  rfl

/-- The immediate calling Controller can authorize Supply only through the
owner address loaded from the Pool's instance storage. -/
theorem stored_owner_authorizes_direct_invoker
    (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store) (state : GuestAuth.State)
    (current caller : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (wire : GuestObjects.Word) (encoded : GuestObjects.Table)
    (stored : Storage.getContractData ctx store .instance (.vector [.symbol "Owner".toUTF8]) =
      .ok (.contractAddress caller.contract))
    (encoding : GuestInt256.encode state.objects (.contractAddress caller.contract) =
      .ok (wire, encoded))
    (address : GuestObjects.readAddress encoded wire = .ok (.contractAddress caller.contract))
    (frames : state.auth.frames = current :: caller :: ancestors)
    (contractCall : caller.isContractCall = true) :
    authorizeOwner ctx store state = .ok { state with objects := encoded } := by
  have checked := GuestAuth.require_auth_direct_invoker_wire { state with objects := encoded }
    none wire current caller ancestors frames contractCall address
  rw [authorizeOwner, read_pool_owner_present stored]
  simp only [requirePoolOwner, Bind.bind, Except.bind, encoding, checked, Pure.pure, Except.pure]

/-- Decode canonical SDK contract-type maps. Address handles are interpreted
by the same address projection used for storage keys and event values. -/
def decodeAction (addressId : RuntimeVal → Option Nat) : RuntimeVal → Option types.pool.PoolAction
  | .map [(amountKey, .int128 .signed amount),
      (marketField, .map [(assetKey, asset), (hubKey, .u32 hub)]),
      (positionKey, .map [(scaledKey, .int128 .signed scaled)])] => do
    if !(amountKey == .symbol "amount".toUTF8 && marketField == .symbol "hub_asset".toUTF8 &&
        assetKey == .symbol "asset".toUTF8 && hubKey == .symbol "hub_id".toUTF8 &&
        positionKey == .symbol "position".toUTF8 && scaledKey == .symbol "scaled_amount".toUTF8)
      then none else
    let assetId ← addressId asset
    some ⟨⟨⟨scaled⟩⟩, ⟨amount⟩, ⟨⟨hub⟩, assetId⟩⟩
  | _ => none

def decodeEntry (addressId : RuntimeVal → Option Nat) : RuntimeVal → Option Entry
  | .map [(key, action)] =>
    if key == .symbol "action".toUTF8 then (decodeAction addressId action).map (fun row => ⟨row⟩) else none
  | _ => none

def actionVal (address : Nat → RuntimeVal) (action : types.pool.PoolAction) : RuntimeVal :=
  .map [field "amount" (.int128 .signed action.amount.bv),
    field "hub_asset" (.map [field "asset" (address action.hub_asset.asset),
      field "hub_id" (.u32 action.hub_asset.hub_id.bv)]),
    field "position" (.map [field "scaled_amount" (.int128 .signed action.position.scaled_amount.bv)])]

def entryVal (address : Nat → RuntimeVal) (entry : Entry) : RuntimeVal :=
  .map [field "action" (actionVal address entry.action)]

theorem decode_canonical_action (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (action : types.pool.PoolAction) (identity : addressId (address action.hub_asset.asset) =
      some action.hub_asset.asset) :
    decodeAction addressId (actionVal address action) = some action := by
  simp [decodeAction, actionVal, field, identity]

theorem decode_canonical_entry (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (entry : Entry) (identity : addressId (address entry.action.hub_asset.asset) =
      some entry.action.hub_asset.asset) :
    decodeEntry addressId (entryVal address entry) = some entry := by
  simp [decodeEntry, entryVal, field, decode_canonical_action _ _ _ identity]

def readBatchArgument (objects : GuestObjects.Table)
    (wire : GuestObjects.Word) : Except SorobanLean.Wasm.Trap (List RuntimeVal) := do
  let value ← GuestInt256.decode objects wire
  let .vector values := value | throw .typeMismatch
  return values

inductive SupplyError where
  | boundary (error : SorobanLean.Wasm.Trap)
  | accounting (error : Error)
  | diverged
  | storage (error : Storage.Error)

abbrev Mutation := types.pool.PoolPositionMutation

/-- Use the extracted pre-commit cache for both the SDK mutation and the
ledger write. The extraction models the Host commit as a value projection. -/
def executeSupplyLeg (env : aeneas_pool_shim.Env) (entry : Entry) :
    Result (market_cache.Cache × (Mutation × Snapshot)) := do
  let (cache, position) ← ops.supply.prepare env entry
  let snapshot ← market_cache.Cache.commit cache
  let mutation ← market_cache.report.Cache.position_mutation cache position entry.action.amount
  Result.ok (cache, (mutation, snapshot))

theorem execute_supply_leg_projects (env : aeneas_pool_shim.Env) (entry : Entry) :
    (do let (_, result) ← executeSupplyLeg env entry; Result.ok result) = ops.supply.apply env entry := by
  simp only [executeSupplyLeg, ops.supply.apply, Aeneas.Std.bind_assoc]
  congr 1
  funext pair
  obtain ⟨cache, position⟩ := pair
  change (do
    let pair ← (do
      let snapshot ← market_cache.Cache.commit cache
      let mutation ← market_cache.report.Cache.position_mutation cache position entry.action.amount
      Result.ok (cache, (mutation, snapshot)))
    Result.ok pair.2) = (do
      let snapshot ← market_cache.Cache.commit cache
      let mutation ← market_cache.report.Cache.position_mutation cache position entry.action.amount
      Result.ok (mutation, snapshot))
  simp only [Aeneas.Std.bind_assoc_eq, Aeneas.Std.bind_tc_ok]
  rfl

theorem execute_supply_leg_fails {env entry error}
    (failed : ops.supply.apply env entry = .fail error) :
    executeSupplyLeg env entry = .fail error := by
  have projection := execute_supply_leg_projects env entry
  cases run : (executeSupplyLeg env entry).match with
  | ok pair =>
    obtain ⟨cache, result⟩ := pair
    have okRun := Result.match.isOk.mp run
    simp [okRun, failed] at projection
  | div =>
    have diverged := Result.match.isDiv.mp run
    simp [diverged, failed] at projection
  | vis effect continuation =>
    cases effect with
    | fail other =>
      have failedRun : executeSupplyLeg env entry = .fail other := by
        rw [Result.match.isVis.mp run, Result.fail_eq_vis]
        congr
        funext impossible
        exact PEmpty.elim impossible
      simp [failedRun, failed] at projection
      simpa only [projection] using failedRun

/-- Source order for the SDK iterator: decode this entry, run its extracted
leg, and check its market key before inspecting the next element. -/
def scanEntries (addressId : RuntimeVal → Option Nat) (env : aeneas_pool_shim.Env)
    (seen : List Key) : List RuntimeVal → Except SupplyError (List market_cache.Cache × List (Mutation × Snapshot))
  | [] => .ok ([], [])
  | value :: rest => do
    let some entry := decodeEntry addressId value | throw (.boundary .typeMismatch)
    if entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0 then
      throw (.boundary (.hostError 0 14))
    else
      match (executeSupplyLeg env entry).match with
      | .vis (.fail error) _ => throw (.accounting error)
      | .div => throw .diverged
      | .ok (cache, result) =>
        let key := result.2.hub_asset
        match (aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
            types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen key).match with
        | .vis (.fail error) _ => throw (.accounting error)
        | .div => throw .diverged
        | .ok true => throw (.boundary (.hostError 0 16))
        | .ok false =>
          let (writes, later) ← scanEntries addressId env (seen ++ [key]) rest
          return (cache :: writes, result :: later)

theorem earlier_leg_failure_precedes_later_decoding
    {addressId env seen value rest entry error}
    (decoded : decodeEntry addressId value = some entry)
    (amount : 0 ≤ entry.action.amount.val) (position : 0 ≤ entry.action.position.scaled_amount.val)
    (rejected : ops.supply.apply env entry = Result.fail error) :
    scanEntries addressId env seen (value :: rest) = .error (.accounting error) := by
  simp [scanEntries, decoded, execute_supply_leg_fails rejected, not_lt.mpr amount, not_lt.mpr position]
  rfl

theorem negative_supply_returns_exact_contract_error {addressId env seen value rest entry}
    (decoded : decodeEntry addressId value = some entry)
    (negative : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) :
    ops.supply.apply env entry = Result.fail .assertionFailure ∧
      scanEntries addressId env seen (value :: rest) = .error (.boundary (.hostError 0 14)) := by
  constructor
  · by_cases amount : entry.action.amount.val < 0
    · exact PoolAeneas.Proofs.supply_rejects_negative_amount_first env entry amount
    · exact PoolAeneas.Proofs.supply_rejects_negative_position_first env entry (not_lt.mp amount)
        (negative.resolve_left amount)
  · simp [scanEntries, decoded, negative]
    rfl

theorem repeated_supply_returns_exact_contract_error
    {addressId env seen value rest entry cache result}
    (decoded : decodeEntry addressId value = some entry)
    (amount : 0 ≤ entry.action.amount.val) (position : 0 ≤ entry.action.position.scaled_amount.val)
    (applies : executeSupplyLeg env entry = Result.ok (cache, result))
    (repeatMarket : aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
      types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen result.2.hub_asset = Result.ok true) :
    scanEntries addressId env seen (value :: rest) = .error (.boundary (.hostError 0 16)) := by
  simp [scanEntries, decoded, applies, not_lt.mpr amount, not_lt.mpr position, repeatMarket]
  rfl

/-- The arithmetic result erases contract error codes. Keep the reached
guard as a witness when assigning the SDK contract error. -/
inductive SupplyGuardError where
  | insolvent
  | roundsToZero
  | marketCeiling

def SupplyGuardError.trap : SupplyGuardError → SorobanLean.Wasm.Trap
  | .insolvent => .hostError 0 123
  | .roundsToZero => .hostError 0 51
  | .marketCeiling => .hostError 0 136

inductive ReachedSupplyGuard (env : aeneas_pool_shim.Env) (entry : Entry) : SupplyGuardError → Prop
  | insolvent (cache : market_cache.Cache) (position : math.fp.Ray) (shortfall : I128)
      (loaded : ops.load_leg env entry.action = .ok (cache, position))
      (computed : guards.backing_shortfall cache = .ok shortfall)
      (nonzero : shortfall ≠ 0#i128) : ReachedSupplyGuard env entry .insolvent
  | roundsToZero (cache : market_cache.Cache) (position minted : math.fp.Ray)
      (loaded : ops.load_leg env entry.action = .ok (cache, position))
      (backed : guards.require_backed_market env cache = .ok ())
      (scaled : market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = .ok minted)
      (nonzero : entry.action.amount ≠ 0#i128) (zero : minted = 0#i128) :
      ReachedSupplyGuard env entry .roundsToZero
  | marketCeiling (cache raised : market_cache.Cache) (position minted updated : math.fp.Ray)
      (loaded : ops.load_leg env entry.action = .ok (cache, position))
      (backed : guards.require_backed_market env cache = .ok ())
      (scaled : market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = .ok minted)
      (nonzeroGuard : entry.action.amount = 0#i128 ∨ minted > 0#i128)
      (added : math.fp.Ray.checked_add position env minted = .ok updated)
      (total : market_cache.shares.Cache.mint_supply cache minted = .ok raised)
      (ceiling : guards.require_within_entry_ceiling env raised = .fail .assertionFailure) :
      ReachedSupplyGuard env entry .marketCeiling

theorem reached_supply_guard_rejects_preparation {env entry guard}
    (reached : ReachedSupplyGuard env entry guard) :
    ops.supply.prepare env entry = Result.fail .assertionFailure := by
  cases reached with
  | insolvent cache position shortfall loaded computed nonzero =>
    simp [ops.supply.prepare, loaded, guards.require_backed_market, computed, nonzero, massert]
  | roundsToZero cache position minted loaded backed scaled nonzero zero =>
    simp [ops.supply.prepare, loaded, backed, scaled, nonzero, zero, math.fp.Ray.raw, massert]
  | marketCeiling cache raised position minted updated loaded backed scaled nonzeroGuard added total ceiling =>
    rw [PoolAeneas.Proofs.supply_prepare_after_mint loaded backed scaled nonzeroGuard added total]
    simp [ceiling]

theorem reached_supply_ceiling {env entry}
    (rejected : PoolAeneas.Proofs.SupplyCeilingRejection env entry) :
    ReachedSupplyGuard env entry .marketCeiling := by
  obtain ⟨cache, raised, position, minted, updated, loaded, backed, scaled, mintAllowed,
    added, total, invariant, exceeds⟩ := rejected
  exact .marketCeiling cache raised position minted updated loaded backed scaled mintAllowed added total
    (PoolAeneas.Proofs.supply_entry_ceiling_rejects invariant exceeds)

theorem reached_supply_guard_rejects {env entry guard}
    (reached : ReachedSupplyGuard env entry guard) :
    ops.supply.apply env entry = Result.fail .assertionFailure := by
  simp [ops.supply.apply, reached_supply_guard_rejects_preparation reached]

/-- Pool's checked raw additions map overflow to MathOverflow. -/
def checkedSupplyAdd (left right : I128) : Except SorobanLean.Wasm.Trap I128 :=
  match I128.checked_add left right with
  | none => .error (.hostError 0 33)
  | some updated => .ok updated

private theorem checkedRayAddFails {env : aeneas_pool_shim.Env} {left right : math.fp.Ray}
    (overflow : I128.checked_add left right = none) :
    math.fp.Ray.checked_add left env right = .fail .panic := by
  simp [math.fp.Ray.checked_add, math.fp.checked_add_raw, overflow, lift,
    core.option.Option.unwrap_or_else,
    math.fp.checked_add_raw.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

private theorem supplyMintGuardPasses (amount : I128) (minted : math.fp.Ray)
    (accepted : amount = 0#i128 ∨ minted > 0#i128) :
    (if amount = 0#i128 then Result.ok () else do
      let raw ← math.fp.Ray.raw minted
      massert (0 < raw.val)) = .ok () := by
  by_cases zero : amount = 0#i128
  · simp [zero]
  · have positive : 0 < minted.val := by simpa [IScalar.lt_equiv] using accepted.resolve_left zero
    simp [zero, math.fp.Ray.raw, massert, positive]

theorem supply_position_add_overflow {env entry cache position minted}
    (loaded : ops.load_leg env entry.action = .ok (cache, position))
    (backed : guards.require_backed_market env cache = .ok ())
    (scaled : market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = .ok minted)
    (accepted : entry.action.amount = 0#i128 ∨ minted > 0#i128)
    (overflow : I128.checked_add position minted = none) :
    checkedSupplyAdd position minted = .error (.hostError 0 33) ∧
      ops.supply.apply env entry = .fail .panic := by
  exact ⟨by simp [checkedSupplyAdd, overflow], by
    simp [ops.supply.apply, ops.supply.prepare, loaded, backed, scaled, supplyMintGuardPasses _ _ accepted,
      checkedRayAddFails overflow]⟩

theorem supply_market_shares_add_overflow {env entry cache position minted updated}
    (loaded : ops.load_leg env entry.action = .ok (cache, position))
    (backed : guards.require_backed_market env cache = .ok ())
    (scaled : market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = .ok minted)
    (accepted : entry.action.amount = 0#i128 ∨ minted > 0#i128)
    (positionAdded : math.fp.Ray.checked_add position env minted = .ok updated)
    (overflow : I128.checked_add cache.supplied minted = none) :
    checkedSupplyAdd cache.supplied minted = .error (.hostError 0 33) ∧
      ops.supply.apply env entry = .fail .panic := by
  exact ⟨by simp [checkedSupplyAdd, overflow], by
    simp [ops.supply.apply, ops.supply.prepare, loaded, backed, scaled, supplyMintGuardPasses _ _ accepted,
      positionAdded, market_cache.shares.Cache.mint_supply, checkedRayAddFails overflow]⟩

theorem supply_cash_add_overflow {env entry cache position minted updated raised}
    (loaded : ops.load_leg env entry.action = .ok (cache, position))
    (backed : guards.require_backed_market env cache = .ok ())
    (scaled : market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = .ok minted)
    (accepted : entry.action.amount = 0#i128 ∨ minted > 0#i128)
    (positionAdded : math.fp.Ray.checked_add position env minted = .ok updated)
    (sharesAdded : market_cache.shares.Cache.mint_supply cache minted = .ok raised)
    (ceiling : guards.require_within_entry_ceiling env raised = .ok ())
    (nonnegative : 0 ≤ entry.action.amount.val)
    (overflow : I128.checked_add raised.cash entry.action.amount = none) :
    checkedSupplyAdd raised.cash entry.action.amount = .error (.hostError 0 33) ∧
      ops.supply.apply env entry = .fail .panic := by
  have failed : market_cache.cash.Cache.credit_cash raised entry.action.amount = .fail .panic := by
    simp [market_cache.cash.Cache.credit_cash, validation.require_nonneg_amount,
      nonnegative, massert, overflow, lift, core.option.Option.unwrap_or_else,
      market_cache.cash.Cache.credit_cash.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
  exact ⟨by simp [checkedSupplyAdd, overflow], by
    simp [ops.supply.apply, PoolAeneas.Proofs.supply_prepare_after_mint loaded backed scaled accepted
      positionAdded sharesAdded, ceiling, failed]⟩

inductive SupplyAddition where
  | positionShares
  | marketShares
  | marketCash

/-- Every checked addition has the same mint prefix. Later additions
require the earlier writes to the in-memory cache to have succeeded. -/
def ReachedSupplyAdditionOverflow (env : aeneas_pool_shim.Env) (entry : Entry)
    (addition : SupplyAddition) : Prop :=
  ∃ cache position minted,
    ops.load_leg env entry.action = .ok (cache, position) ∧
    guards.require_backed_market env cache = .ok () ∧
    market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = .ok minted ∧
    (entry.action.amount = 0#i128 ∨ minted > 0#i128) ∧
    match addition with
    | .positionShares => I128.checked_add position minted = none
    | .marketShares =>
      ∃ updated, math.fp.Ray.checked_add position env minted = .ok updated ∧
        I128.checked_add cache.supplied minted = none
    | .marketCash =>
      ∃ updated raised, math.fp.Ray.checked_add position env minted = .ok updated ∧
        market_cache.shares.Cache.mint_supply cache minted = .ok raised ∧
        guards.require_within_entry_ceiling env raised = .ok () ∧
        0 ≤ entry.action.amount.val ∧ I128.checked_add raised.cash entry.action.amount = none

private theorem supply_prepare_failed_of_apply_failed {env entry error}
    (failed : ops.supply.apply env entry = .fail error) : ops.supply.prepare env entry = .fail error := by
  cases run : (ops.supply.prepare env entry).match with
  | ok pair =>
    obtain ⟨cache, position⟩ := pair
    simp [ops.supply.apply, Result.match.isOk.mp run, PoolAeneas.Proofs.commit_eq,
      PoolAeneas.Proofs.position_mutation_eq] at failed
  | div => simp [ops.supply.apply, Result.match.isDiv.mp run] at failed
  | vis effect continuation =>
    cases effect with
    | fail observed =>
      have prepared : ops.supply.prepare env entry = .fail observed := by
        rw [Result.match.isVis.mp run, Result.fail_eq_vis]
        congr
        funext impossible
        exact PEmpty.elim impossible
      rw [prepared]
      simpa [ops.supply.apply, prepared] using failed

theorem reached_supply_addition_rejects_preparation {env entry addition}
    (reached : ReachedSupplyAdditionOverflow env entry addition) :
    ops.supply.prepare env entry = .fail .panic := by
  obtain ⟨_, _, _, loaded, backed, scaled, accepted, overflow⟩ := reached
  apply supply_prepare_failed_of_apply_failed
  cases addition with
  | positionShares => exact (supply_position_add_overflow loaded backed scaled accepted overflow).2
  | marketShares =>
    obtain ⟨_, added, overflow⟩ := overflow
    exact (supply_market_shares_add_overflow loaded backed scaled accepted added overflow).2
  | marketCash =>
    obtain ⟨_, _, added, total, ceiling, nonnegative, overflow⟩ := overflow
    exact (supply_cash_add_overflow loaded backed scaled accepted added total ceiling nonnegative overflow).2

theorem scan_matches_extracted_batch {addressId env seen values entries legs writes}
    (decoded : List.Forall₂ (fun value entry => decodeEntry addressId value = some entry) values entries)
    (steps : PoolAeneas.Proofs.SupplyLegs env seen entries legs)
    (accounting : List.Forall₂ (fun (entry, result) cache =>
      PoolAeneas.Proofs.SupplyLegAccounting env entry result cache) (entries.zip legs) writes) :
    scanEntries addressId env seen values = .ok (writes, legs) := by
  induction steps generalizing values writes with
  | nil =>
    cases decoded
    cases accounting
    rfl
  | @cons seen entry rest result tail applies fresh _ ih =>
    cases decoded with
    | cons first later =>
      have checked : aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
          types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen result.2.hub_asset =
          Result.ok false := fresh
      have amount : 0 ≤ entry.action.amount.val := by
        apply not_lt.mp
        intro negative
        have rejected := PoolAeneas.Proofs.supply_rejects_negative_amount_first env entry negative
        simp [rejected] at applies
      have position : 0 ≤ entry.action.position.scaled_amount.val := by
        apply not_lt.mp
        intro negative
        have rejected := PoolAeneas.Proofs.supply_rejects_negative_position_first env entry amount negative
        simp [rejected] at applies
      cases accounting with
      | cons head tail =>
        obtain ⟨_, _, summary, _⟩ := head
        have computed (cache : market_cache.Cache)
            (prepared : ops.supply.prepare env entry = .ok (cache, result.1.position.scaled_amount)) :
            executeSupplyLeg env entry = .ok (cache, result) := by
          have projected : (⟨⟨result.1.position.scaled_amount⟩, PoolAeneas.Proofs.indexOf cache,
              entry.action.amount, cache.params.asset_decimals⟩, PoolAeneas.Proofs.snapOf cache) = result := by
            simpa [ops.supply.apply, prepared, PoolAeneas.Proofs.commit_eq,
              PoolAeneas.Proofs.position_mutation_eq] using applies
          simp [executeSupplyLeg, prepared, PoolAeneas.Proofs.commit_eq,
            PoolAeneas.Proofs.position_mutation_eq, projected]
        have returned := computed _ summary.prepared
        simp [scanEntries, first, returned, checked, ih later tail, not_lt.mpr amount,
          not_lt.mpr position, Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- For SDK values decoding to the extracted batch inputs, a successful
generated batch fixes the scan's write caches and the returned mutations. -/
theorem scan_matches_generated_return {addressId env values entries mutations}
    (decoded : List.Forall₂ (fun value entry => decodeEntry addressId value = some entry) values entries)
    (ready : ∀ entry ∈ entries, PoolAeneas.Proofs.SupplyMarketReady env entry)
    (returned : ops.supply.apply_batch env entries = .ok mutations) :
    ∃ writes legs,
      scanEntries addressId env [] values = .ok (writes, legs) ∧ mutations = legs.map Prod.fst ∧
      List.Forall₂ (fun (entry, result) cache =>
        PoolAeneas.Proofs.SupplyLegAccounting env entry result cache) (entries.zip legs) writes := by
  obtain ⟨legs, steps, exactMutations⟩ := PoolAeneas.Proofs.supply_batch_invert returned
  obtain ⟨writes, accounting⟩ := PoolAeneas.Proofs.supply_batch_accounting steps ready
  exact ⟨writes, legs, scan_matches_extracted_batch decoded steps accounting, exactMutations, accounting⟩

/-- The SDK's mutation contract type, after converting the result vector. -/
def mutationVal (mutation : Mutation) : RuntimeVal :=
  .map [field "actual_amount" (signed mutation.actual_amount),
    field "asset_decimals" (u32 mutation.asset_decimals),
    field "market_index" (.map [field "borrow_index" (signed mutation.market_index.borrow_index),
      field "supply_index" (signed mutation.market_index.supply_index)]),
    field "position" (.map [field "scaled_amount" (signed mutation.position.scaled_amount)])]

/-- Decode the canonical SDK return type used by the Controller client. -/
def decodeMutation : RuntimeVal → Option Mutation
  | .map [(actualKey, .int128 .signed actual), (decimalsKey, .u32 decimals),
      (marketKey, .map [(borrowKey, .int128 .signed borrow), (supplyKey, .int128 .signed supply)]),
      (positionKey, .map [(scaledKey, .int128 .signed scaled)])] =>
    if actualKey == .symbol "actual_amount".toUTF8 && decimalsKey == .symbol "asset_decimals".toUTF8 &&
      marketKey == .symbol "market_index".toUTF8 && borrowKey == .symbol "borrow_index".toUTF8 &&
      supplyKey == .symbol "supply_index".toUTF8 && positionKey == .symbol "position".toUTF8 &&
      scaledKey == .symbol "scaled_amount".toUTF8 then
      some ⟨⟨⟨scaled⟩⟩, ⟨⟨borrow⟩, ⟨supply⟩⟩, ⟨actual⟩, ⟨decimals⟩⟩
    else none
  | _ => none

theorem decode_canonical_mutation (mutation : Mutation) :
    decodeMutation (mutationVal mutation) = some mutation := by
  simp [decodeMutation, mutationVal, field, signed, u32]

def encodeReturn (objects : GuestObjects.Table) (mutations : List Mutation) :=
  GuestInt256.encode objects (.vector (mutations.map mutationVal))

theorem encoded_vector_decodes (objects after : GuestObjects.Table)
    (values : List RuntimeVal) (wire : GuestObjects.Word)
    (encoded : GuestInt256.encode objects (.vector values) = .ok (wire, after)) :
    GuestInt256.decode after wire = .ok (.vector values) := by
  change (GuestInt256.validateDecodedValue (.vector values) >>= fun _ =>
    GuestObjects.alloc objects (.vector (values.map fun value => ⟨value, none⟩))) =
      .ok (wire, after) at encoded
  cases valid : GuestInt256.validateDecodedValue (.vector values) with
  | error error => simp [valid, Bind.bind, Except.bind] at encoded
  | ok success =>
    simp only [valid, Bind.bind, Except.bind, GuestObjects.alloc] at encoded
    split at encoded
    · rename_i capacity
      cases encoded
      exact GuestInt256.decode_encoded_vector objects values capacity
    · contradiction

theorem encoded_return_decodes (objects after : GuestObjects.Table)
    (mutations : List Mutation) (wire : GuestObjects.Word)
    (encoded : encodeReturn objects mutations = .ok (wire, after)) :
    GuestInt256.decode after wire = .ok (.vector (mutations.map mutationVal)) :=
  encoded_vector_decodes objects after _ wire encoded

/-- Persistent market renewal uses the same keys as the ledger read adapter. -/
def renewMarket (ctx : GuestLedger.StorageContext) (time : Storage.LedgerTime)
    (address : Nat → RuntimeVal) (store : GuestLedger.Store) (key : Key) :
    Except Storage.Error GuestLedger.Store := do
  let params ← Storage.extendContractDataTtl ctx store time .persistent
    (paramsKey address key) 518400 3110400
  Storage.extendContractDataTtl ctx params time .persistent
    (marketKey address key) 518400 3110400

theorem renew_market_preserves_values {ctx time address before after key}
    (renewed : renewMarket ctx time address before key = .ok after) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  cases hparams : Storage.extendContractDataTtl ctx before time .persistent
      (paramsKey address key) 518400 3110400 with
  | error error => simp [renewMarket, hparams, Bind.bind, Except.bind] at renewed
  | ok middle =>
    have hstate : Storage.extendContractDataTtl ctx middle time .persistent
        (marketKey address key) 518400 3110400 = .ok after := by
      simpa [renewMarket, hparams, Bind.bind, Except.bind] using renewed
    intro slot
    exact (Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ hstate slot).trans
      (Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ hparams slot)

/-- Both Pool views read Params, then State, then renew both keys.
The SDK values are decoded before any of the TTL operations. -/
def loadSyncData (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (store : GuestLedger.Store) (key : Key) :
    Except SorobanLean.Wasm.Trap (types.pool.PoolSyncData × GuestLedger.Store) := do
  let paramVal ← readPoolData ctx.storage store (paramsKey address key)
  let some params := decodeParams addressId paramVal | throw .typeMismatch
  let stateVal ← readPoolData ctx.storage store (marketKey address key)
  let some state := decodeState stateVal | throw .typeMismatch
  let next ← (renewMarket ctx.storage ctx.time address store key).mapError GuestStorage.errorTrap
  return (⟨params.toRaw, state.toRaw⟩, next)

theorem load_sync_data_preserves_values {ctx address addressId before key sync after}
    (loaded : loadSyncData ctx address addressId before key = .ok (sync, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  simp only [loadSyncData, Bind.bind, Except.bind] at loaded
  split at loaded
  · contradiction
  rename_i paramVal _
  split at loaded
  · rename_i params _
    split at loaded
    · contradiction
    rename_i stateVal _
    split at loaded
    · rename_i state _
      cases ttl : renewMarket ctx.storage ctx.time address before key with
      | error error => simp [ttl, Except.mapError] at loaded
      | ok next =>
        simp [ttl, Except.mapError, Pure.pure, Except.pure] at loaded
        rw [← loaded.2]
        exact renew_market_preserves_values ttl
    · contradiction
  · contradiction

theorem load_sync_data_reads_rows {ctx address addressId store key sync after}
    (loaded : loadSyncData ctx address addressId store key = .ok (sync, after)) :
    ∃ params state, readPoolData ctx.storage store (paramsKey address key) = .ok params ∧
      readPoolData ctx.storage store (marketKey address key) = .ok state := by
  unfold loadSyncData at loaded
  simp only [Bind.bind, Except.bind] at loaded
  split at loaded
  · contradiction
  · rename_i params readParams
    split at loaded
    · split at loaded
      · contradiction
      · rename_i state readState
        exact ⟨params, state, readParams, readState⟩
    · contradiction

theorem load_sync_data_reads_params {ctx address addressId store key sync after}
    (loaded : loadSyncData ctx address addressId store key = .ok (sync, after)) :
    ∃ params, readPoolData ctx.storage store (paramsKey address key) = .ok params := by
  obtain ⟨params, _, read, _⟩ := load_sync_data_reads_rows loaded
  exact ⟨params, read⟩

def decodeMarketKey (addressId : RuntimeVal → Option Nat) : RuntimeVal → Option Key
  | .map [(assetKey, asset), (hubKey, .u32 hub)] =>
    if assetKey == .symbol "asset".toUTF8 && hubKey == .symbol "hub_id".toUTF8 then
      (addressId asset).map fun assetId => ⟨⟨hub⟩, assetId⟩
    else none
  | _ => none

/-- The Pool endpoint uses one checked clock, then decodes and simulates
each market in SDK iteration order. Simulation changes only the returned
indexes. The ledger effects come from loading and renewing the market. -/
def scanBulkIndexes (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : aeneas_pool_shim.Env) (now : U64) :
    List RuntimeVal → GuestLedger.Store →
      Except SorobanLean.Wasm.Trap (List types.pool.MarketIndex × GuestLedger.Store)
  | [], store => .ok ([], store)
  | value :: rest, store => do
    let some key := decodeMarketKey addressId value | throw .typeMismatch
    let (sync, renewed) ← loadSyncData ctx address addressId store key
    let index ← match (rates.simulate.simulate_update_indexes env now sync).match with
      | .ok index => pure index
      | .vis (.fail .integerOverflow) _ => throw (.hostError 0 33)
      | .vis (.fail .divisionByZero) _ => throw (.hostError 0 55)
      | _ => throw (.hostError 0 34)
    let (later, after) ← scanBulkIndexes ctx address addressId env now rest renewed
    return (index :: later, after)

/-- Relates each returned index to its decoded request, the actual
storage and TTL effects, and the extracted simulation. -/
inductive BulkIndexSteps (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : aeneas_pool_shim.Env) (now : U64) :
    List RuntimeVal → GuestLedger.Store → List types.pool.MarketIndex → GuestLedger.Store → Prop
  | nil : BulkIndexSteps ctx address addressId env now [] store [] store
  | cons : decodeMarketKey addressId value = some key →
      loadSyncData ctx address addressId store key = .ok (sync, renewed) →
      rates.simulate.simulate_update_indexes env now sync = .ok index →
      BulkIndexSteps ctx address addressId env now rest renewed later after →
      BulkIndexSteps ctx address addressId env now (value :: rest) store (index :: later) after

theorem bulk_indexes_follow_extracted_simulation
    {ctx address addressId env now values before indexes after}
    (steps : BulkIndexSteps ctx address addressId env now values before indexes after) :
    scanBulkIndexes ctx address addressId env now values before = .ok (indexes, after) ∧
      indexes.length = values.length ∧
      ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  induction steps with
  | nil => exact ⟨rfl, rfl, fun _ => rfl⟩
  | cons decoded loaded simulated _ ih =>
    obtain ⟨scanned, aligned, values⟩ := ih
    refine ⟨?_, by simpa using aligned, fun slot =>
      (values slot).trans (load_sync_data_preserves_values loaded slot)⟩
    simp [scanBulkIndexes, decoded, loaded, simulated, scanned, Bind.bind, Except.bind,
      Pure.pure, Except.pure]

theorem bulk_indexes_stop_at_missing_params
    {ctx address addressId env now value rest store key}
    (decoded : decodeMarketKey addressId value = some key)
    (missing : Storage.getContractData ctx.storage store .persistent (paramsKey address key) =
      .error .missingValue) :
    scanBulkIndexes ctx address addressId env now (value :: rest) store = .error (.hostError 0 30) := by
  simp [scanBulkIndexes, decoded, loadSyncData, readPoolData, missing, Except.mapError,
    Bind.bind, Except.bind]

def marketIndexVal (index : types.pool.MarketIndex) : RuntimeVal :=
  .map [field "borrow_index" (signed index.borrow_index), field "supply_index" (signed index.supply_index)]

def decodeMarketIndex : RuntimeVal → Option types.pool.MarketIndex
  | .map [(borrowField, .int128 .signed borrow), (supplyField, .int128 .signed supply)] =>
    if borrowField == .symbol "borrow_index".toUTF8 && supplyField == .symbol "supply_index".toUTF8 then
      some ⟨⟨borrow⟩, ⟨supply⟩⟩
    else none
  | _ => none

theorem decode_canonical_market_index (index : types.pool.MarketIndex) :
    decodeMarketIndex (marketIndexVal index) = some index := by
  cases index
  simp [decodeMarketIndex, marketIndexVal, field, signed]

def invokeBulkIndexes (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (before : GuestLedger.State) (args : RuntimeVal) :
    Except SorobanLean.Wasm.Trap (RuntimeVal × GuestLedger.State) := do
  let .vector values := args | throw .typeMismatch
  let store := GuestLedger.commitStorageFrame before.store
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  let now ← poolClock env
  let (indexes, after) ← scanBulkIndexes ctx address addressId env now values store
  return (.vector (indexes.map marketIndexVal), { before with store := GuestLedger.startStorageFrame after })

theorem bulk_indexes_commit_simulated_values {ctx info address addressId before values now indexes after}
    (clock : poolClock (ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store)
      info.timestamp address addressId) = .ok now)
    (steps : BulkIndexSteps ctx address addressId (ledgerEnv ctx.storage
      (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId)
      now values (GuestLedger.commitStorageFrame before.store) indexes after) :
    ∃ final,
      Transaction.step (invokeBulkIndexes ctx info address addressId) before (.vector values) =
        (.ok (.vector (indexes.map marketIndexVal)), final) ∧
      final.events = before.events ∧ indexes.length = values.length ∧
      ∀ slot,
        Storage.valueAt (GuestLedger.commitStorageFrame final.store) slot =
          Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  obtain ⟨scanned, length, valuesPreserved⟩ := bulk_indexes_follow_extracted_simulation steps
  refine ⟨{ before with store := GuestLedger.startStorageFrame after }, ?_, rfl, length, ?_⟩
  · apply Transaction.step_ok
    simp [invokeBulkIndexes, clock, scanned, Bind.bind, Except.bind, Pure.pure, Except.pure]
  · simpa only [GuestLedger.commit_untouched_storage] using valuesPreserved

theorem bulk_indexes_failure_rolls_back {ctx info address addressId before args error}
    (failed : invokeBulkIndexes ctx info address addressId before args = .error error) :
    Transaction.step (invokeBulkIndexes ctx info address addressId) before args = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem bulk_indexes_clock_failure_precedes_market_reads {ctx info address addressId before values}
    (overflow : ¬ UScalar.inBounds .U64 (info.timestamp.toNat * (1000#u64).val)) :
    Transaction.step (invokeBulkIndexes ctx info address addressId) before (.vector values) =
      (.error (.hostError 0 33), before) := by
  have clock := (supply_clock_overflow (ledgerEnv ctx.storage
    (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId) overflow).2
  apply bulk_indexes_failure_rolls_back
  simp [invokeBulkIndexes, clock, Bind.bind, Except.bind]

/-- The state and result of one Pool write. Subsequent legs read `store`. -/
structure StagedSupplyLeg where
  cache : market_cache.Cache
  result : Mutation × Snapshot
  store : GuestLedger.Store

def commitSupplyMarket (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (store : GuestLedger.Store) (cache : market_cache.Cache) : Except SupplyError GuestLedger.Store :=
  (Storage.putContractData ctx store .persistent (marketKey address cache.hub_asset)
    (stateVal (PoolAeneas.Proofs.supplyWritePayload cache))).mapError .storage

private inductive SupplyRejection where
  | guard (error : SupplyGuardError)
  | addition (error : SupplyAddition)
  | scaling (error : PoolAeneas.Proofs.SupplyScalingFailure)

private def recoverSupplyScalingFailure (cache : market_cache.Cache) (amount : I128) :
    Option SupplyRejection :=
  let decimals := cache.params.asset_decimals.val
  let value := amount.val * 10^(27 - decimals)
  if decimals < 27 then
    if -2^127 ≤ value ∧ value < 2^127 then
      if cache.supply_index = 0#i128 then some (.scaling .zeroIndex)
      else
        let quotient := value * 10^27 / cache.supply_index.val
        if 0 < cache.supply_index.val ∧ ¬ (-2^127 ≤ quotient ∧ quotient < 2^127) then
          some (.scaling .quotientOverflow)
        else none
    else some (.scaling .rescaleOverflow)
  else none

private def recoverSupplyRejection (env : aeneas_pool_shim.Env) (entry : Entry) :
    Option SupplyRejection := do
  let .ok (cache, position) := (ops.load_leg env entry.action).match | none
  match (guards.require_backed_market env cache).match with
  | .vis (.fail .assertionFailure) _ => some (.guard .insolvent)
  | .ok _ =>
    let .ok minted := (market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount).match
      | recoverSupplyScalingFailure cache entry.action.amount
    if entry.action.amount ≠ 0#i128 ∧ minted.val ≤ 0 then some (.guard .roundsToZero) else
    let .ok _ := (math.fp.Ray.checked_add position env minted).match |
      if I128.checked_add position minted = none then some (.addition .positionShares) else none
    let .ok raised := (market_cache.shares.Cache.mint_supply cache minted).match |
      if I128.checked_add cache.supplied minted = none then some (.addition .marketShares) else none
    match (guards.require_within_entry_ceiling env raised).match with
    | .vis (.fail .assertionFailure) _ => some (.guard .marketCeiling)
    | .ok _ =>
      if 0 ≤ entry.action.amount.val ∧ I128.checked_add raised.cash entry.action.amount = none then
        some (.addition .marketCash)
      else none
    | _ => none
  | _ => none

theorem reached_supply_guard_recovers_contract_error {env entry guard}
    (reached : ReachedSupplyGuard env entry guard) :
    recoverSupplyRejection env entry = some (.guard guard) := by
  cases reached with
  | insolvent cache position shortfall loaded computed nonzero =>
    simp [recoverSupplyRejection, loaded, guards.require_backed_market, computed, nonzero, massert]
  | roundsToZero cache position minted loaded backed scaled nonzero zero =>
    simp [recoverSupplyRejection, loaded, backed, scaled, nonzero, zero]
  | marketCeiling cache raised position minted updated loaded backed scaled nonzeroGuard added total ceiling =>
    have positiveMint : entry.action.amount.val ≠ 0 → 0 < minted.val := by
      intro nonzero
      have positive := nonzeroGuard.resolve_left (by simpa using nonzero)
      simpa [IScalar.lt_equiv] using positive
    simp [recoverSupplyRejection, loaded, backed, scaled, added, total, ceiling]
    exact positiveMint

theorem reached_supply_addition_identified {env entry addition}
    (reached : ReachedSupplyAdditionOverflow env entry addition) :
    recoverSupplyRejection env entry = some (.addition addition) := by
  obtain ⟨cache, _, minted, loaded, backed, scaled, accepted, overflow⟩ := reached
  have mintOk : ¬ (entry.action.amount ≠ 0#i128 ∧ minted.val ≤ 0) := by
    rintro ⟨nonzero, nonpositive⟩
    have positive : 0 < minted.val := by simpa [IScalar.lt_equiv] using accepted.resolve_left nonzero
    omega
  cases addition with
  | positionShares =>
    simp only [recoverSupplyRejection, loaded, backed, scaled, Result.match.ok, ite_eq_right mintOk,
      checkedRayAddFails overflow, Result.match.fail, ite_eq_left overflow]
  | marketShares =>
    obtain ⟨_, added, overflow⟩ := overflow
    have rejected : market_cache.shares.Cache.mint_supply cache minted = .fail .panic := by
      simp [market_cache.shares.Cache.mint_supply, checkedRayAddFails overflow]
    simp only [recoverSupplyRejection, loaded, backed, scaled, Result.match.ok, ite_eq_right mintOk,
      added, rejected, Result.match.fail, ite_eq_left overflow]
  | marketCash =>
    obtain ⟨_, _, added, total, ceiling, nonnegative, overflow⟩ := overflow
    simp only [recoverSupplyRejection, loaded, backed, scaled, Result.match.ok, ite_eq_right mintOk,
      added, total, ceiling, ite_eq_left (And.intro nonnegative overflow)]

/-- Recover the contract code from the reached source check before mapping a
failed preparation to the SDK error. Preserve unclassified Aeneas errors. -/
def classifySupplyFailure (env : aeneas_pool_shim.Env) (entry : Entry) : Error → SupplyError
  | .assertionFailure =>
    match recoverSupplyRejection env entry with
    | some (.guard guard) => .boundary guard.trap
    | some (.scaling .zeroIndex) => .boundary (.hostError 0 55)
    | _ => .accounting .assertionFailure
  | .panic =>
    match recoverSupplyRejection env entry with
    | some (.addition _) | some (.scaling .rescaleOverflow) | some (.scaling .quotientOverflow) =>
      .boundary (.hostError 0 33)
    | _ => .accounting .panic
  | error => .accounting error

theorem reached_supply_guard_classified {env entry guard}
    (reached : ReachedSupplyGuard env entry guard) :
    classifySupplyFailure env entry .assertionFailure = .boundary guard.trap := by
  simp only [classifySupplyFailure, reached_supply_guard_recovers_contract_error reached]

theorem reached_supply_addition_classified {env entry addition}
    (reached : ReachedSupplyAdditionOverflow env entry addition) :
    classifySupplyFailure env entry .panic = .boundary (.hostError 0 33) := by
  simp only [classifySupplyFailure, reached_supply_addition_identified reached]

def supplyScalingTrap : PoolAeneas.Proofs.SupplyScalingFailure → SorobanLean.Wasm.Trap
  | .rescaleOverflow => .hostError 0 33
  | .zeroIndex => .hostError 0 55
  | .quotientOverflow => .hostError 0 33

theorem reached_supply_scaling_classified {env entry failure}
    (reached : PoolAeneas.Proofs.ReachedSupplyScalingFailure env entry failure) :
    classifySupplyFailure env entry failure.sourceError = .boundary (supplyScalingTrap failure) := by
  obtain ⟨cache, _, loaded, backed, decimals, reason⟩ := reached
  cases failure with
  | rescaleOverflow =>
    have scaled := PoolAeneas.Proofs.SupplyAdmission.supply_rescale_overflows
      (env := cache.env) (index := cache.supply_index) decimals reason
    simp only [PoolAeneas.Proofs.SupplyScalingFailure.sourceError, classifySupplyFailure,
      recoverSupplyRejection, loaded, backed, Result.match.ok,
      market_cache.scale.Cache.calculate_scaled_supply, scaled, Result.match.fail,
      recoverSupplyScalingFailure, ite_eq_left decimals, ite_eq_right reason, supplyScalingTrap]
  | zeroIndex =>
    obtain ⟨fits, zero⟩ := reason
    have scaled := PoolAeneas.Proofs.SupplyAdmission.supply_zero_index_rejects
      (env := cache.env) decimals fits zero
    simp only [PoolAeneas.Proofs.SupplyScalingFailure.sourceError, classifySupplyFailure,
      recoverSupplyRejection, loaded, backed, Result.match.ok,
      market_cache.scale.Cache.calculate_scaled_supply, scaled, Result.match.fail,
      recoverSupplyScalingFailure, ite_eq_left decimals, ite_eq_left fits, ite_eq_left zero,
      supplyScalingTrap]
  | quotientOverflow =>
    obtain ⟨fits, positive, overflow⟩ := reason
    have nonzero : cache.supply_index ≠ 0#i128 := by
      intro zero
      simp [zero] at positive
    have scaled := PoolAeneas.Proofs.SupplyAdmission.supply_scaled_quotient_overflows
      (env := cache.env) decimals fits positive overflow
    simp only [PoolAeneas.Proofs.SupplyScalingFailure.sourceError, classifySupplyFailure,
      recoverSupplyRejection, loaded, backed, Result.match.ok,
      market_cache.scale.Cache.calculate_scaled_supply, scaled, Result.match.fail,
      recoverSupplyScalingFailure, ite_eq_left decimals, ite_eq_left fits, ite_eq_right nonzero,
      ite_eq_left (And.intro positive overflow), supplyScalingTrap]

/-- Cache loading reads and decodes Params then State and renews both TTLs
before consulting the checked clock. The extracted leg uses that exact
ledger view. The SDK write occurs before the duplicate-market check. -/
def stageSupplyLeg (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (store : GuestLedger.Store) (entry : Entry) : Except SupplyError StagedSupplyLeg := do
  if entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0 then
    throw (.boundary (.hostError 0 14))
  let (_, renewed) ← (loadSyncData ctx address addressId store entry.action.hub_asset).mapError .boundary
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  let _ ← (poolClock env).mapError .boundary
  match (executeSupplyLeg env entry).match with
  | .vis (.fail error) _ => throw (classifySupplyFailure env entry error)
  | .div => throw .diverged
  | .ok (cache, result) =>
    let after ← commitSupplyMarket ctx.storage address renewed cache
    return ⟨cache, result, after⟩

theorem staged_supply_exact_write {ctx info address addressId store entry staged}
    (executed : stageSupplyLeg ctx info address addressId store entry = .ok staged) :
    ∃ sync renewed,
      loadSyncData ctx address addressId store entry.action.hub_asset = .ok (sync, renewed) ∧
      executeSupplyLeg (ledgerEnv ctx.storage store info.timestamp address addressId) entry =
        .ok (staged.cache, staged.result) ∧
      Storage.putContractData ctx.storage renewed .persistent
        (marketKey address staged.cache.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload staged.cache)) = .ok staged.store := by
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  by_cases negative : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0
  · simp [stageSupplyLeg, negative, Bind.bind, Except.bind, throwThe, throw] at executed
  cases read : loadSyncData ctx address addressId store entry.action.hub_asset with
  | error err => simp [stageSupplyLeg, negative, read, Except.mapError, Bind.bind, Except.bind] at executed
  | ok pair =>
    obtain ⟨sync, renewed⟩ := pair
    cases clock : poolClock env with
    | error err => simp [stageSupplyLeg, negative, read, ← show env = ledgerEnv ctx.storage store info.timestamp address addressId from rfl, clock,
        Except.mapError, Bind.bind, Except.bind] at executed
    | ok now =>
      have started := executed
      simp only [stageSupplyLeg, negative, ↓reduceIte, ← show env = ledgerEnv ctx.storage store info.timestamp address addressId from rfl,
        read, clock, Except.mapError, Bind.bind, Except.bind] at started
      cases run : (executeSupplyLeg env entry).match with
      | div => simp [run] at started
      | vis effect continuation =>
        cases effect with
        | fail error => simp [run, throwThe, throw] at started
      | ok pair =>
        obtain ⟨cache, result⟩ := pair
        cases written : Storage.putContractData ctx.storage renewed .persistent
            (marketKey address cache.hub_asset) (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) with
        | error err => simp [run, commitSupplyMarket, written, Except.mapError] at started
        | ok after =>
          simp [run, commitSupplyMarket, written, Except.mapError,
            Pure.pure, Except.pure] at started
          subst staged
          exact ⟨sync, renewed, rfl, Result.match.isOk.mp run, written⟩

theorem staged_supply_has_pool_accounting {ctx info address addressId store entry staged}
    (executed : stageSupplyLeg ctx info address addressId store entry = .ok staged)
    (ready : PoolAeneas.Proofs.SupplyMarketReady
      (ledgerEnv ctx.storage store info.timestamp address addressId) entry) :
    PoolAeneas.Proofs.SupplyLegAccounting (ledgerEnv ctx.storage store info.timestamp address addressId)
      entry staged.result staged.cache := by
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  obtain ⟨_, _, _, evaluated, _⟩ := staged_supply_exact_write executed
  have ran : executeSupplyLeg env entry = .ok (staged.cache, staged.result) := evaluated
  have projection := execute_supply_leg_projects env entry
  have applied : ops.supply.apply env entry = .ok staged.result := by
    simpa [ran] using projection.symm
  obtain ⟨synced, loaded, invariant, decimals, key⟩ := ready
  obtain ⟨minted, expected, summary⟩ :=
    PoolAeneas.Proofs.supply_accounting_vertical_spec env entry synced loaded invariant decimals staged.result applied
  have committed : expected = staged.cache := by
    have actual := ran
    simp [executeSupplyLeg, summary.prepared, PoolAeneas.Proofs.commit_eq,
      PoolAeneas.Proofs.position_mutation_eq] at actual
    exact actual.1
  have reportedKey : staged.result.2.hub_asset = entry.action.hub_asset := by
    rw [summary.snapshotExact]
    change expected.hub_asset = _
    rw [summary.frame]
    exact key
  exact ⟨synced, minted, committed ▸ summary, reportedKey⟩

/-- The accounting facts carried by a market in the ledger before accrual. -/
def StoredSupplyInvariant (ctx : GuestLedger.StorageContext) (timestamp : BitVec 64)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (store : GuestLedger.Store) (key : Key) : Prop :=
  ∃ cache, market_cache.Cache.load (ledgerEnv ctx store timestamp address addressId) key = .ok cache ∧
    PoolAeneas.Proofs.PoolInv cache ∧ PoolAeneas.RatesProofs.ValidRateModel cache.params ∧
    cache.params.asset_decimals.val ≤ 18 ∧ PoolAeneas.Proofs.ValueCeil cache

/-- Every market with a readable Params row belongs to the tracked set. -/
def MarketParamsCovered (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (tracked : Key → Prop) (store : GuestLedger.Store) : Prop :=
  ∀ key params, readPoolData ctx store (paramsKey address key) = .ok params → tracked key

def MarketParamsUnchanged (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (before after : GuestLedger.Store) : Prop :=
  ∀ key, readPoolData ctx after (paramsKey address key) = readPoolData ctx before (paramsKey address key)

theorem MarketParamsCovered.of_params_frame {ctx address tracked before after}
    (covered : MarketParamsCovered ctx address tracked before)
    (frame : ∀ key, readPoolData ctx after (paramsKey address key) =
      readPoolData ctx before (paramsKey address key)) :
    MarketParamsCovered ctx address tracked after :=
  fun key params read => covered key params ((frame key).symm.trans read)

private theorem market_target_covered {explicit : Prop} {ctx address tracked store key}
    (covered : explicit ∨ MarketParamsCovered ctx address tracked store)
    (named : explicit → tracked key)
    (loaded : ∃ params, readPoolData ctx store (paramsKey address key) = .ok params) :
    tracked key := by
  obtain ⟨params, read⟩ := loaded
  exact covered.elim named (fun coverage => coverage key params read)

private theorem pool_data_same_value {ctx before after key}
    (same : Storage.valueAt after (ctx.slot .persistent key) =
      Storage.valueAt before (ctx.slot .persistent key)) :
    readPoolData ctx after key = readPoolData ctx before key := by
  unfold readPoolData
  rw [Storage.get_contract_data_spec, Storage.get_contract_data_spec, same]

theorem params_and_state_slots_distinct (ctx : GuestLedger.StorageContext)
    (address : Nat → RuntimeVal) (params state : Key) :
    ctx.slot .persistent (paramsKey address params) ≠ ctx.slot .persistent (marketKey address state) := by
  intro equal
  have keys := congrArg Storage.Slot.key equal
  simp [Storage.Context.slot, paramsKey, marketKey, poolMarketKey, field] at keys
  exact (by decide : "Params".toByteArray ≠ "State".toByteArray) keys.1

private theorem signedPayload (value : I128) : signed value = .int128 .signed value.bv := by
  unfold signed
  rw [← IScalar.bv_toInt_eq, BitVec.ofInt_toInt]

private theorem u32Payload (value : U32) : u32 value = .u32 value.bv := by
  unfold u32
  rw [← U32.bv_toNat, ← BitVec.ofNatLT_eq_ofNat value.bv.isLt, BitVec.ofNatLT_toNat]

theorem market_slots_distinct (ctx : GuestLedger.StorageContext)
    {address : Nat → RuntimeVal} {addressId : RuntimeVal → Option Nat} {first second : Key}
    (firstId : addressId (address first.asset) = some first.asset)
    (secondId : addressId (address second.asset) = some second.asset)
    (different : first ≠ second) :
    ctx.slot .persistent (marketKey address first) ≠ ctx.slot .persistent (marketKey address second) := by
  intro same
  have payload := congrArg Storage.Slot.key same
  simp [Storage.Context.slot, marketKey, poolMarketKey, field, u32Payload] at payload
  have asset := congrArg addressId payload.1
  rw [firstId, secondId, Option.some.injEq] at asset
  have hub : first.hub_id = second.hub_id :=
    UScalar.eq_of_val_eq (by simpa only [U32.bv_toNat] using congrArg BitVec.toNat payload.2)
  exact different (congrArg₂ types.pool.HubAssetKey.mk hub asset)

theorem params_key_injective {address : Nat → RuntimeVal} {addressId : RuntimeVal → Option Nat}
    (roundTrip : ∀ asset, addressId (address asset) = some asset) :
    Function.Injective (paramsKey address) := by
  intro first second equal
  simp [paramsKey, poolMarketKey, field, u32Payload] at equal
  have asset := congrArg addressId equal.1
  rw [roundTrip, roundTrip, Option.some.injEq] at asset
  have hub : first.hub_id = second.hub_id :=
    UScalar.eq_of_val_eq (by simpa only [U32.bv_toNat] using congrArg BitVec.toNat equal.2)
  exact congrArg₂ types.pool.HubAssetKey.mk hub asset

private theorem symbolEqual (a b : ByteArray) : (RuntimeVal.symbol a == .symbol b) = decide (a = b) := by
  rw [Bool.beq_eq_decide_eq]
  simp

private theorem decode_state_payload (raw : types.pool.PoolStateRaw) :
    decodeState (stateVal raw) =
      some ⟨raw.supplied, raw.borrowed, raw.revenue, raw.borrow_index, raw.supply_index,
        raw.last_timestamp, raw.cash⟩ := by
  have timestampPayload (value : U64) : u64 value = .u64 value.bv := by
    unfold u64
    rw [← U64.bv_toNat, ← BitVec.ofNatLT_eq_ofNat value.bv.isLt, BitVec.ofNatLT_toNat]
  simp (config := { decide := true }) [decodeState, stateVal,
    getField, field, signedPayload, timestampPayload, List.find?, symbolEqual, decodeI128, decodeU64]


private theorem asserted {condition : Prop} [Decidable condition]
    {next : Unit → Result α} {value : α} (ran : massert condition >>= next = .ok value) :
    condition ∧ next () = .ok value := by
  by_cases holds : condition
  · exact ⟨holds, by simpa [massert, holds] using ran⟩
  · simp [massert, holds] at ran

private theorem add_succeeded_exact {x y total : I128} (ran : (x + y : Result I128) = .ok total) :
    total.val = x.val + y.val := by
  have spec := IScalar.add_equiv x y
  rw [ran, Result.match.ok] at spec
  exact spec.2.1

private theorem u32_cast (raw : U32) :
    ∃ converted, I128.Insts.CoreConvertFromU32.from raw = .ok converted ∧
      converted.val = raw.val := by
  simp only [I128.Insts.CoreConvertFromU32.from, IScalar.tryMk]
  have bounded := U32.lt_succ_max raw
  generalize castValue : (raw.val : Int) = value
  have spec := IScalar.tryMkOpt_eq IScalarTy.I128 value
  cases selected : IScalar.tryMkOpt IScalarTy.I128 value with
  | none =>
    rw [selected] at spec
    exfalso
    apply spec
    simp only [IScalar.inBounds, IScalarTy.numBits]
    omega
  | some converted =>
    rw [selected] at spec
    exact ⟨converted, rfl, spec.1⟩

/-- Acceptance by the extracted Rust validator establishes the rate and
decimal bounds used by the Pool accounting proofs. -/
theorem validated_market_params {env raw typed}
    (validated : types.pool.MarketParamsRaw.verify raw env = .ok ())
    (converted : types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from raw = .ok typed) :
    PoolAeneas.RatesProofs.ValidRateModel typed ∧ typed.asset_decimals.val ≤ 18 := by
  unfold types.pool.MarketParamsRaw.verify at validated
  obtain ⟨decimals, validated⟩ := asserted validated
  obtain ⟨_, validated⟩ := asserted validated
  unfold types.pool.MarketParamsRaw.rate_model_view at validated
  simp only [Aeneas.Std.bind_ok] at validated
  unfold types.pool.InterestRateModel.verify at validated
  obtain ⟨base, checked⟩ := asserted validated
  obtain ⟨slope1, checked⟩ := asserted checked
  obtain ⟨slope2, checked⟩ := asserted checked
  obtain ⟨slope3, checked⟩ := asserted checked
  obtain ⟨_, checked⟩ := asserted checked
  obtain ⟨_, checked⟩ := asserted checked
  obtain ⟨slope3Max, checked⟩ := asserted checked
  obtain ⟨baseMax, checked⟩ := asserted checked
  have maxRate : constants.pool.MAX_BORROW_RATE_RAY = .ok 2000000000000000000000000000#i128 := by
    unfold constants.pool.MAX_BORROW_RATE_RAY constants.shared.RAY
    rfl
  rw [maxRate, Aeneas.Std.bind_ok] at checked
  obtain ⟨maxBound, checked⟩ := asserted checked
  obtain ⟨_, added1, checked⟩ := rustBindSucceeded checked
  obtain ⟨_, added2, checked⟩ := rustBindSucceeded checked
  obtain ⟨_, added3, checked⟩ := rustBindSucceeded checked
  obtain ⟨sum, checked⟩ := asserted checked
  obtain ⟨mid, checked⟩ := asserted checked
  obtain ⟨opt, checked⟩ := asserted checked
  obtain ⟨optRay, checked⟩ := asserted checked
  obtain ⟨maxOpt, checked⟩ := asserted checked
  obtain ⟨maxRay, checked⟩ := asserted checked
  obtain ⟨_, _, checked⟩ := rustBindSucceeded checked
  obtain ⟨_, _, checked⟩ := rustBindSucceeded checked
  obtain ⟨_, _, checked⟩ := rustBindSucceeded checked
  obtain ⟨_, checked⟩ := asserted checked
  obtain ⟨_, _, checked⟩ := rustBindSucceeded checked
  obtain ⟨_, checked⟩ := asserted checked
  obtain ⟨reserve, cast, checked⟩ := rustBindSucceeded checked
  obtain ⟨_, reserveBound, _⟩ := rustBindSucceeded checked
  have reserveLimit : reserve < constants.shared.BPS := by
    by_contra rejected
    simp [massert, rejected] at reserveBound
  simp only [types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from,
    PoolAeneas.Proofs.ray_from_same, Aeneas.Std.bind_ok, cast, PoolAeneas.Proofs.bps_from_same,
    aeneas_pool_shim.Address.Insts.CoreCloneClone.clone] at converted
  have typedEq := Result.ok_injective converted
  subst typed
  obtain ⟨expected, castExpected, reserveExact⟩ := u32_cast raw.reserve_factor
  have sameReserve := Result.ok_injective (castExpected.symm.trans cast)
  subst expected
  have sumExact := add_succeeded_exact added3
  rw [add_succeeded_exact added2, add_succeeded_exact added1] at sumExact
  dsimp at sumExact
  have zeroVal : (0#i128).val = 0 := by decide
  have maxRateVal : (2000000000000000000000000000#i128).val = 2 * 10^27 := by decide
  have rayVal : constants.shared.RAY.val = 10^27 := by unfold constants.shared.RAY; decide
  have bpsVal : constants.shared.BPS.val = 10000 := by unfold constants.shared.BPS; decide
  have decimalsVal : constants.shared.WAD_DECIMALS.val = 18 := by unfold constants.shared.WAD_DECIMALS; decide
  simp only [IScalar.le_equiv, IScalar.lt_equiv, zeroVal, maxRateVal, rayVal, bpsVal] at base slope1 slope2 slope3 slope3Max baseMax maxBound sum mid opt optRay maxOpt maxRay reserveLimit
  simp only [UScalar.le_equiv, decimalsVal] at decimals
  refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
    (try dsimp) <;> omega

private theorem market_params_conversion_succeeds (raw : types.pool.MarketParamsRaw) :
    ∃ params, types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from raw = .ok params := by
  obtain ⟨reserve, cast, _⟩ := u32_cast raw.reserve_factor
  simp [types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from,
    PoolAeneas.Proofs.ray_from_same, PoolAeneas.Proofs.bps_from_same, cast,
    aeneas_pool_shim.Address.Insts.CoreCloneClone.clone]

private theorem cache_load_reads_decimals {ctx store time address addressId key cache}
    (loaded : market_cache.Cache.load (ledgerEnv ctx store time address addressId) key = .ok cache) :
    ∃ wire row, readPoolData ctx store (paramsKey address key) = .ok wire ∧
      decodeParams addressId wire = some row ∧ cache.params.asset_decimals = row.asset_decimals := by
  simp only [market_cache.Cache.load, storage.renew_market,
    aeneas_pool_shim.Env.Insts.CoreCloneClone.clone, bind_ok] at loaded
  obtain ⟨raw, read, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨typed, converted, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
  rw [← Result.ok_injective loaded]
  obtain ⟨row, decoded, same⟩ := rustBindSucceeded (show
    storage.read_params (ledgerEnv ctx store time address addressId) key = .ok raw from read)
  have rawEq := Result.ok_injective same
  subst raw
  have decimals : typed.asset_decimals = row.asset_decimals := by
    obtain ⟨cast, castExact, _⟩ := u32_cast row.reserve_factor
    simp only [types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from,
      PoolAeneas.Proofs.ray_from_same, aeneas_pool_shim.MarketParams.toRaw, castExact,
      PoolAeneas.Proofs.bps_from_same, aeneas_pool_shim.Address.Insts.CoreCloneClone.clone,
      bind_ok] at converted
    rw [← Result.ok_injective converted]
  cases key with
  | mk hub asset =>
    cases read : readPoolData ctx store (paramsKey address ⟨hub, asset⟩) with
    | error err => simp [ledgerEnv, readDecoded, read] at decoded
    | ok wire =>
      cases rowDecode : decodeParams addressId wire with
      | none => simp [ledgerEnv, readDecoded, read, rowDecode] at decoded
      | some observed =>
        simp only [ledgerEnv, readDecoded, read, rowDecode] at decoded
        exact ⟨wire, observed, rfl, rowDecode, decimals.trans
          (congrArg aeneas_pool_shim.MarketParams.asset_decimals (Result.ok_injective decoded)).symm⟩

/-- Loading the exact rows written by market creation establishes the
initial invariant used by the linked Supply theorem. -/
theorem created_market_is_supply_ready
    {ctx store timestamp address addressId key paramsWire stateWire params now initial validationEnv}
    (paramsRead : Storage.getContractData ctx store .persistent (paramsKey address key) = .ok paramsWire)
    (stateRead : Storage.getContractData ctx store .persistent (marketKey address key) = .ok stateWire)
    (decoded : decodeParams addressId paramsWire = some params)
    (verified : types.pool.MarketParamsRaw.verify params.toRaw validationEnv = .ok ())
    (genesis : ops.market.initial_state now = .ok initial)
    (written : stateWire = stateVal initial)
    (clock : time.now_ms (ledgerEnv ctx store timestamp address addressId) = .ok now) :
    StoredSupplyInvariant ctx timestamp address addressId store key := by
  obtain ⟨typed, converted⟩ := market_params_conversion_succeeds params.toRaw
  obtain ⟨rate, decimals⟩ := validated_market_params verified converted
  subst stateWire
  have decode := decode_state_payload initial
  have load := ledger_cache_load key _ _ params _ typed
    ⟨initial.supplied, initial.borrowed, initial.revenue, initial.borrow_index, initial.supply_index,
      initial.last_timestamp, initial.cash⟩ now paramsRead stateRead decoded decode converted
    (by simp [aeneas_pool_shim.MarketState.toRaw,
      types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from, PoolAeneas.Proofs.ray_from_same])
    clock
  unfold ops.market.initial_state at genesis
  have shape := Result.ok_injective genesis
  subst initial
  refine ⟨_, load, ?_, rate, decimals, ?_⟩
  · constructor <;> dsimp [PoolAeneas.Proofs.SharesInv] <;> (try unfold constants.shared.RAY) <;> decide
  · have zeroWithin (index : Int) : PoolAeneas.Proofs.ValueWithin 0 index := by
      intro value rounded
      simp only [zero_mul] at rounded
      have zero := FixedPoint.HalfUpSpec.IsHalfUp.unique (by norm_num) rounded
        (show FixedPoint.HalfUpSpec.IsHalfUp 0 (10^27) 0 from by
          norm_num [FixedPoint.HalfUpSpec.IsHalfUp])
      subst value
      norm_num [PoolAeneas.Proofs.MaxMarketValue]
    exact ⟨zeroWithin _, zeroWithin _⟩

private theorem cache_reloads_at_written_state
    {ctx before after timestamp address addressId key original written}
    (loaded : market_cache.Cache.load (ledgerEnv ctx before timestamp address addressId) key =
      .ok original)
    (params : readPoolData ctx after (paramsKey address key) =
      readPoolData ctx before (paramsKey address key))
    (state : readPoolData ctx after (marketKey address key) =
      .ok (stateVal (PoolAeneas.Proofs.supplyWritePayload written))) :
    market_cache.Cache.load (ledgerEnv ctx after timestamp address addressId) key =
      .ok { original with
        env := ledgerEnv ctx after timestamp address addressId,
        supplied := written.supplied, borrowed := written.borrowed, revenue := written.revenue,
        borrow_index := written.borrow_index, supply_index := written.supply_index,
        last_timestamp := written.last_timestamp, cash := written.cash } := by
  have cloneKey : types.pool.HubAssetKey.Insts.CoreCloneClone.clone key = .ok key := by
    cases key
    simp [types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
      aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, lift]
  simp only [market_cache.Cache.load, storage.renew_market, Aeneas.Std.bind_ok, cloneKey,
    aeneas_pool_shim.Env.Insts.CoreCloneClone.clone] at loaded ⊢
  obtain ⟨rawParams, paramsRead, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, converted, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨now, clock, loaded⟩ := rustBindSucceeded loaded
  rw [← Result.ok_injective loaded]
  have nextParams : storage.read_params (ledgerEnv ctx after timestamp address addressId) key =
      .ok rawParams := by
    simpa only [storage.read_params, ledgerEnv, readDecoded, params] using paramsRead
  have nextClock : time.now_ms (ledgerEnv ctx after timestamp address addressId) = .ok now := clock
  have nextState : storage.read_state (ledgerEnv ctx after timestamp address addressId) key =
      .ok (PoolAeneas.Proofs.supplyWritePayload written) := by
    simp only [storage.read_state, ledgerEnv, readDecoded, state, decode_state_payload, Aeneas.Std.bind_ok]
    rfl
  simp [nextParams, nextState, converted, nextClock,
    types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from,
    PoolAeneas.Proofs.supplyWritePayload, PoolAeneas.Proofs.ray_from_same]

private theorem cache_reloads_unchanged
    {ctx before after timestamp address addressId key original}
    (loaded : market_cache.Cache.load (ledgerEnv ctx before timestamp address addressId) key =
      .ok original)
    (params : readPoolData ctx after (paramsKey address key) =
      readPoolData ctx before (paramsKey address key))
    (state : readPoolData ctx after (marketKey address key) =
      readPoolData ctx before (marketKey address key)) :
    market_cache.Cache.load (ledgerEnv ctx after timestamp address addressId) key =
      .ok { original with env := ledgerEnv ctx after timestamp address addressId } := by
  have paramsSame : storage.read_params (ledgerEnv ctx after timestamp address addressId) key =
      storage.read_params (ledgerEnv ctx before timestamp address addressId) key := by
    simp only [storage.read_params, ledgerEnv, readDecoded, params]
  have stateSame : storage.read_state (ledgerEnv ctx after timestamp address addressId) key =
      storage.read_state (ledgerEnv ctx before timestamp address addressId) key := by
    simp only [storage.read_state, ledgerEnv, readDecoded, state]
  have clockSame : time.now_ms (ledgerEnv ctx after timestamp address addressId) =
      time.now_ms (ledgerEnv ctx before timestamp address addressId) := rfl
  simp only [market_cache.Cache.load, storage.renew_market, Aeneas.Std.bind_ok,
    aeneas_pool_shim.Env.Insts.CoreCloneClone.clone] at loaded ⊢
  simp only [paramsSame, stateSame, clockSame]
  obtain ⟨_, paramsRead, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, stateRead, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, stateDecoded, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, paramsDecoded, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, clock, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, keyCloned, loaded⟩ := rustBindSucceeded loaded
  rw [← Result.ok_injective loaded]
  simp [paramsRead, stateRead, stateDecoded, paramsDecoded, clock, keyCloned]

/-- The cached accounting depends on the market's two values and the
checked current clock. A new context can reuse it when those values agree. -/
theorem stored_supply_invariant_rebase
    {ctx nextCtx initialTime nextTime address addressId store nextStore key now}
    (healthy : StoredSupplyInvariant ctx initialTime address addressId store key)
    (params : readPoolData nextCtx nextStore (paramsKey address key) =
      readPoolData ctx store (paramsKey address key))
    (state : readPoolData nextCtx nextStore (marketKey address key) =
      readPoolData ctx store (marketKey address key))
    (clock : time.now_ms (ledgerEnv nextCtx nextStore nextTime address addressId) = .ok now) :
    StoredSupplyInvariant nextCtx nextTime address addressId nextStore key := by
  obtain ⟨cache, loaded, invariant, model, decimals, ceil⟩ := healthy
  have reload : market_cache.Cache.load (ledgerEnv nextCtx nextStore nextTime address addressId) key =
      .ok { cache with env := ledgerEnv nextCtx nextStore nextTime address addressId, current_timestamp := now } := by
    simp only [market_cache.Cache.load, storage.renew_market, bind_ok,
      aeneas_pool_shim.Env.Insts.CoreCloneClone.clone] at loaded ⊢
    obtain ⟨rawParams, paramsRead, loaded⟩ := rustBindSucceeded loaded
    obtain ⟨rawState, stateRead, loaded⟩ := rustBindSucceeded loaded
    obtain ⟨_, stateDecoded, loaded⟩ := rustBindSucceeded loaded
    obtain ⟨_, paramsDecoded, loaded⟩ := rustBindSucceeded loaded
    obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
    obtain ⟨_, keyCloned, loaded⟩ := rustBindSucceeded loaded
    rw [← Result.ok_injective loaded]
    have nextParams : storage.read_params (ledgerEnv nextCtx nextStore nextTime address addressId) key =
        .ok rawParams := by
      simpa only [storage.read_params, ledgerEnv, readDecoded, params] using paramsRead
    have nextState : storage.read_state (ledgerEnv nextCtx nextStore nextTime address addressId) key =
        .ok rawState := by
      simpa only [storage.read_state, ledgerEnv, readDecoded, state] using stateRead
    simp [nextParams, nextState, stateDecoded, paramsDecoded, clock, keyCloned]
  exact ⟨_, reload, ⟨invariant.shares, invariant.cash, invariant.si_lo, invariant.si_hi,
    invariant.bi_lo, invariant.bi_hi⟩, model, decimals, ceil⟩

theorem stored_supply_invariant_at_checked_clock
    {ctx initialTime nextTime address addressId store key now}
    (healthy : StoredSupplyInvariant ctx initialTime address addressId store key)
    (clock : time.now_ms (ledgerEnv ctx store nextTime address addressId) = .ok now) :
    StoredSupplyInvariant ctx nextTime address addressId store key :=
  stored_supply_invariant_rebase healthy rfl rfl clock

theorem stored_supply_invariant_rebase_same_clock
    {ctx nextCtx timestamp address addressId store nextStore key}
    (healthy : StoredSupplyInvariant ctx timestamp address addressId store key)
    (params : readPoolData nextCtx nextStore (paramsKey address key) =
      readPoolData ctx store (paramsKey address key))
    (state : readPoolData nextCtx nextStore (marketKey address key) =
      readPoolData ctx store (marketKey address key)) :
    StoredSupplyInvariant nextCtx timestamp address addressId nextStore key := by
  have clock : ∃ now, time.now_ms (ledgerEnv ctx store timestamp address addressId) = .ok now := by
    obtain ⟨cache, ran, _⟩ := healthy
    simp only [market_cache.Cache.load, storage.renew_market, bind_ok,
      aeneas_pool_shim.Env.Insts.CoreCloneClone.clone] at ran
    obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
    obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
    obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
    obtain ⟨_, _, ran⟩ := rustBindSucceeded ran
    obtain ⟨now, ran, _⟩ := rustBindSucceeded ran
    exact ⟨now, ran⟩
  obtain ⟨now, checked⟩ := clock
  exact stored_supply_invariant_rebase healthy params state checked

/-- A successful transaction read has the same value as the accounting view. -/
theorem live_pool_read_matches_accounting_view {ctx store key value}
    (read : readPoolData ctx store key = .ok value) :
    readPoolData (marketAccountingView ctx) store key = .ok value := by
  have same := read_pool_data_same_access
    (first := marketAccountingView ctx) (second := ctx) (store := store) (key := key)
    rfl ((market_accounting_access ctx key).trans (pool_data_read_access read).symm)
  exact same.trans read

theorem loaded_market_uses_accounting_invariant
    {ctx} {info : LedgerContext.Info} {address addressId store key sync renewed}
    (loaded : loadSyncData ctx address addressId store key = .ok (sync, renewed))
    (healthy : StoredSupplyInvariant (marketAccountingView ctx.storage)
      info.timestamp address addressId store key) :
    StoredSupplyInvariant ctx.storage info.timestamp address addressId store key := by
  obtain ⟨params, state, readParams, readState⟩ := load_sync_data_reads_rows loaded
  exact stored_supply_invariant_rebase_same_clock healthy
    (readParams.trans (live_pool_read_matches_accounting_view readParams).symm)
    (readState.trans (live_pool_read_matches_accounting_view readState).symm)

/-- Accounting can be stated over the current footprint or the same
contract's whole stored ledger. Neither changes the executing context. -/
inductive MarketAccountingProjection (runtime : GuestLedger.StorageContext) :
    GuestLedger.StorageContext → Prop where
  | execution : MarketAccountingProjection runtime runtime
  | ledger : MarketAccountingProjection runtime (marketAccountingView runtime)

theorem MarketAccountingProjection.contract {runtime view}
    (projection : MarketAccountingProjection runtime view) :
    view.currentContract = runtime.currentContract := by
  cases projection <;> rfl

theorem MarketAccountingProjection.slot {runtime view}
    (projection : MarketAccountingProjection runtime view) (key : RuntimeVal) :
    view.slot .persistent key = runtime.slot .persistent key := by
  rw [Storage.Context.slot, Storage.Context.slot, projection.contract]

theorem MarketAccountingProjection.access {runtime view key}
    (projection : MarketAccountingProjection runtime view)
    (granted : Storage.enforce runtime (runtime.slot .persistent key) .readOnly = .ok ()) :
    Storage.enforce view (view.slot .persistent key) .readOnly = .ok () := by
  cases projection
  · exact granted
  · exact market_accounting_access _ _

theorem MarketAccountingProjection.read {runtime view store key value}
    (projection : MarketAccountingProjection runtime view)
    (read : readPoolData runtime store key = .ok value) : readPoolData view store key = .ok value := by
  cases projection
  · exact read
  · exact live_pool_read_matches_accounting_view read

theorem MarketAccountingProjection.loaded {ctx view} {info : LedgerContext.Info}
    {address addressId store key sync renewed}
    (projection : MarketAccountingProjection ctx.storage view)
    (read : loadSyncData ctx address addressId store key = .ok (sync, renewed))
    (healthy : StoredSupplyInvariant view info.timestamp address addressId store key) :
    StoredSupplyInvariant ctx.storage info.timestamp address addressId store key := by
  cases projection
  · exact healthy
  · exact loaded_market_uses_accounting_invariant read healthy

private theorem market_state_write_preserves_params_in_view
    {ctx : GuestLedger.Context} {address addressId store requested sync renewed after}
    {cache : market_cache.Cache} {view : GuestLedger.StorageContext}
    (loaded : loadSyncData ctx address addressId store requested = .ok (sync, renewed))
    (written : Storage.putContractData ctx.storage renewed .persistent
      (marketKey address cache.hub_asset)
      (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) = .ok after)
    (contract : view.currentContract = ctx.storage.currentContract) (key : Key) :
    readPoolData view after (paramsKey address key) =
      readPoolData view store (paramsKey address key) := by
  have effect := Storage.put_contract_data_effect ctx.storage renewed after .persistent _ _ written
  have unchanged := effect.2.2 _ (params_and_state_slots_distinct ctx.storage address key cache.hub_asset)
  apply pool_data_same_value
  have slot : view.slot .persistent (paramsKey address key) = ctx.storage.slot .persistent (paramsKey address key) := by
    simp [Storage.Context.slot, contract]
  rw [slot]
  exact (congrArg (Option.map Storage.Entry.value) unchanged).trans (load_sync_data_preserves_values loaded _)

theorem market_state_write_preserves_params
    {ctx : GuestLedger.Context} {address addressId store requested sync renewed after}
    {cache : market_cache.Cache}
    (loaded : loadSyncData ctx address addressId store requested = .ok (sync, renewed))
    (written : Storage.putContractData ctx.storage renewed .persistent
      (marketKey address cache.hub_asset)
      (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) = .ok after)
    (key : Key) :
    readPoolData ctx.storage after (paramsKey address key) =
      readPoolData ctx.storage store (paramsKey address key) :=
  market_state_write_preserves_params_in_view loaded written rfl key

/-- Writes preserve the invariant when the persisted cache is healthy.
The touched slot is decoded again, and all other slots keep their values. -/
private theorem market_write_preserves_invariants_in_view
    {ctx : GuestLedger.Context} {timestamp address addressId store requested sync renewed after}
    {view : GuestLedger.StorageContext}
    {cache : market_cache.Cache}
    (loaded : loadSyncData ctx address addressId store requested = .ok (sync, renewed))
    (written : Storage.putContractData ctx.storage renewed .persistent
      (marketKey address cache.hub_asset)
      (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) = .ok after)
    (invariant : PoolAeneas.Proofs.PoolInv cache) (ceiling : PoolAeneas.Proofs.ValueCeil cache)
    (contract : view.currentContract = ctx.storage.currentContract)
    (readWritten : Storage.enforce view (view.slot .persistent (marketKey address cache.hub_asset))
      .readOnly = .ok ())
    (key : Key) :
    StoredSupplyInvariant view timestamp address addressId store key →
    StoredSupplyInvariant view timestamp address addressId after key := by
  intro valid
  have effect := Storage.put_contract_data_effect ctx.storage renewed after .persistent _ _ written
  have ttl := load_sync_data_preserves_values loaded
  have unchanged (slot : Storage.Slot Auth.ContractId RuntimeVal)
      (different : slot ≠ ctx.storage.slot .persistent (marketKey address cache.hub_asset)) :
      Storage.valueAt after slot = Storage.valueAt store slot := by
    have same := congrArg (Option.map Storage.Entry.value) (effect.2.2 slot different)
    exact same.trans (ttl slot)
  have slot (value : RuntimeVal) : view.slot .persistent value = ctx.storage.slot .persistent value := by
    simp [Storage.Context.slot, contract]
  have params : readPoolData view after (paramsKey address key) = readPoolData view store (paramsKey address key) := by
    apply pool_data_same_value
    rw [slot]
    exact unchanged _ (params_and_state_slots_distinct ctx.storage address key cache.hub_asset)
  obtain ⟨previous, read, inv, model, decimals, ceil⟩ := valid
  by_cases same : view.slot .persistent (marketKey address key) =
      view.slot .persistent (marketKey address cache.hub_asset)
  · have stored : readPoolData view after (marketKey address key) =
        .ok (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) := by
      rw [readPoolData, Storage.get_contract_data_spec, same, readWritten, slot, effect.1]
      rfl
    have nextLoad := cache_reloads_at_written_state read params stored
    refine ⟨_, nextLoad, ?_, model, decimals, ceiling⟩
    exact ⟨invariant.shares, invariant.cash,
      invariant.si_lo, invariant.si_hi,
      invariant.bi_lo, invariant.bi_hi⟩
  · have state : readPoolData view after (marketKey address key) = readPoolData view store (marketKey address key) := by
      apply pool_data_same_value
      simp only [slot] at same ⊢
      exact unchanged _ same
    have nextLoad := cache_reloads_unchanged read params state
    exact ⟨_, nextLoad, ⟨inv.shares, inv.cash, inv.si_lo, inv.si_hi, inv.bi_lo, inv.bi_hi⟩,
      model, decimals, ceil⟩

theorem market_write_preserves_stored_invariants
    {ctx : GuestLedger.Context} {timestamp address addressId store requested sync renewed after}
    {cache : market_cache.Cache}
    (loaded : loadSyncData ctx address addressId store requested = .ok (sync, renewed))
    (written : Storage.putContractData ctx.storage renewed .persistent
      (marketKey address cache.hub_asset)
      (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) = .ok after)
    (invariant : PoolAeneas.Proofs.PoolInv cache) (ceiling : PoolAeneas.Proofs.ValueCeil cache)
    (key : Key) :
    StoredSupplyInvariant ctx.storage timestamp address addressId store key →
    StoredSupplyInvariant ctx.storage timestamp address addressId after key :=
  market_write_preserves_invariants_in_view loaded written invariant ceiling rfl
    (Storage.enforce_read_of_write _ _
      (Storage.write_access_of_put_contract_data_ok ctx.storage renewed after .persistent _ _ written)) key

private theorem MarketAccountingProjection.state_write {ctx view timestamp address addressId store requested
    sync renewed after} {cache : market_cache.Cache}
    (projection : MarketAccountingProjection ctx.storage view)
    (loaded : loadSyncData ctx address addressId store requested = .ok (sync, renewed))
    (written : Storage.putContractData ctx.storage renewed .persistent
      (marketKey address cache.hub_asset)
      (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) = .ok after)
    (invariant : PoolAeneas.Proofs.PoolInv cache) (ceiling : PoolAeneas.Proofs.ValueCeil cache)
    (key : Key) :
    StoredSupplyInvariant view timestamp address addressId store key →
    StoredSupplyInvariant view timestamp address addressId after key :=
  market_write_preserves_invariants_in_view loaded written invariant ceiling projection.contract
    (projection.access (Storage.enforce_read_of_write _ _
      (Storage.write_access_of_put_contract_data_ok ctx.storage renewed after .persistent _ _ written))) key

theorem staged_supply_guard_error {ctx info address addressId store entry sync renewed now guard}
    (nonnegative : ¬ (entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0))
    (read : loadSyncData ctx address addressId store entry.action.hub_asset = .ok (sync, renewed))
    (clock : poolClock (ledgerEnv ctx.storage store info.timestamp address addressId) = .ok now)
    (guardReached : ReachedSupplyGuard (ledgerEnv ctx.storage store info.timestamp address addressId)
      entry guard) :
    stageSupplyLeg ctx info address addressId store entry = .error (.boundary guard.trap) := by
  have rejected := execute_supply_leg_fails (reached_supply_guard_rejects guardReached)
  have classified := reached_supply_guard_classified guardReached
  simp [stageSupplyLeg, nonnegative, read, clock, rejected, classified,
    Except.mapError, Bind.bind, Except.bind]
  rfl

private def requireNewSupplyMarket (seen : List Key) (key : Key) : Except SupplyError Unit :=
  match (aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
      types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen key).match with
  | .vis (.fail error) _ => .error (.accounting error)
  | .div => .error .diverged
  | .ok true => .error (.boundary (.hostError 0 16))
  | .ok false => .ok ()

local instance : DecidableEq Key
  | ⟨hub, asset⟩, ⟨otherHub, otherAsset⟩ =>
    decidable_of_iff (hub = otherHub ∧ asset = otherAsset) (by simp)

section
private theorem supply_key_eq (a b : Key) :
    types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq a b = .ok (decide (a = b)) := by
  rcases a with ⟨hub, asset⟩
  rcases b with ⟨otherHub, otherAsset⟩
  by_cases same : hub = otherHub
  · subst otherHub
    simp [types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq,
      aeneas_pool_shim.Address.Insts.CoreCmpPartialEqAddress.eq, Bool.beq_eq_decide_eq]
  · simp [types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq, same]

private theorem supply_market_search (seen : List Key) (key : Key) :
    (aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
      types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen key) =
        .ok (decide (key ∈ seen)) := by
  induction seen with
  | nil => simp [aeneas_pool_shim.Vec.contains, aeneas_pool_shim.Vec.containsBy]
  | cons first later ih =>
    by_cases same : key = first
    · simp [aeneas_pool_shim.Vec.contains, aeneas_pool_shim.Vec.containsBy,
        supply_key_eq, same]
    · simpa [aeneas_pool_shim.Vec.contains, aeneas_pool_shim.Vec.containsBy,
        supply_key_eq, same] using ih

theorem checked_supply_market_not_seen {seen key}
    (fresh : aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
      types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen key = .ok false) :
    key ∉ seen := by
  intro member
  simp [supply_market_search, member] at fresh

private theorem new_supply_market_not_seen {seen key} (fresh : requireNewSupplyMarket seen key = .ok ()) :
    key ∉ seen := by
  intro member
  simp [requireNewSupplyMarket, supply_market_search, member] at fresh

end

def scanLedgerEntries (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) :
    List Key → GuestLedger.Store → List RuntimeVal → Except SupplyError (List (Mutation × Snapshot) × GuestLedger.Store)
  | _, store, [] => .ok ([], store)
  | seen, store, value :: rest => do
    let some entry := decodeEntry addressId value | throw (.boundary .typeMismatch)
    let staged ← stageSupplyLeg ctx info address addressId store entry
    let key := staged.result.2.hub_asset
    requireNewSupplyMarket seen key
    let (later, after) ← scanLedgerEntries ctx info address addressId (seen ++ [key]) staged.store rest
    return (staged.result :: later, after)

/-- The successful scan starts each leg at the previous leg's staged store.
Each step carries the exact storage write and the extracted accounting
guarantee under the market invariant for that step's input ledger. -/
inductive SupplyLedgerWrites (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (premise : GuestLedger.Store → Entry → Prop) :
    GuestLedger.Store → List RuntimeVal → List (Mutation × Snapshot) → GuestLedger.Store → Prop
  | nil (store) : SupplyLedgerWrites ctx info address addressId premise store [] [] store
  | cons {store value values legs after entry} {staged : StagedSupplyLeg} {sync renewed}
      (decoded : decodeEntry addressId value = some entry)
      (loaded : loadSyncData ctx address addressId store entry.action.hub_asset = .ok (sync, renewed))
      (written : Storage.putContractData ctx.storage renewed .persistent
        (marketKey address staged.cache.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload staged.cache)) = .ok staged.store)
      (accounting : premise store entry → PoolAeneas.Proofs.SupplyLegAccounting
          (ledgerEnv ctx.storage store info.timestamp address addressId) entry staged.result staged.cache)
      (tail : SupplyLedgerWrites ctx info address addressId premise staged.store values legs after) :
      SupplyLedgerWrites ctx info address addressId premise store (value :: values) (staged.result :: legs) after

theorem scanned_supply_ledger_writes_and_distinct_markets {ctx info address addressId seen store values legs after}
    (scanned : scanLedgerEntries ctx info address addressId seen store values = .ok (legs, after)) :
    SupplyLedgerWrites ctx info address addressId
      (fun store entry => PoolAeneas.Proofs.SupplyMarketReady
        (ledgerEnv ctx.storage store info.timestamp address addressId) entry) store values legs after ∧
      (legs.map (fun leg => leg.2.hub_asset)).Nodup ∧
      ∀ leg ∈ legs, leg.2.hub_asset ∉ seen := by
  induction values generalizing seen store legs after with
  | nil =>
    simp [scanLedgerEntries] at scanned
    obtain ⟨rfl, rfl⟩ := scanned
    exact ⟨.nil _, by simp, by simp⟩
  | cons value values ih =>
    cases decoded : decodeEntry addressId value with
    | none => simp [scanLedgerEntries, decoded, throw] at scanned
    | some entry =>
      cases executed : stageSupplyLeg ctx info address addressId store entry with
      | error error => simp [scanLedgerEntries, decoded, executed, Bind.bind, Except.bind] at scanned
      | ok staged =>
        cases fresh : requireNewSupplyMarket seen staged.result.2.hub_asset with
        | error error =>
          simp [scanLedgerEntries, decoded, executed, fresh, Bind.bind, Except.bind] at scanned
        | ok ignored =>
          cases ignored
          cases tail : scanLedgerEntries ctx info address addressId (seen ++ [staged.result.2.hub_asset])
              staged.store values with
          | error error =>
            simp [scanLedgerEntries, decoded, executed, fresh, tail, Bind.bind, Except.bind] at scanned
          | ok pair =>
            obtain ⟨later, final⟩ := pair
            simp [scanLedgerEntries, decoded, executed, fresh, tail, Bind.bind, Except.bind,
              Pure.pure, Except.pure] at scanned
            obtain ⟨rfl, rfl⟩ := scanned
            obtain ⟨_, _, loaded, _, written⟩ := staged_supply_exact_write executed
            obtain ⟨laterWrites, distinct, disjoint⟩ := ih tail
            have headFresh := new_supply_market_not_seen fresh
            refine ⟨.cons decoded loaded written (staged_supply_has_pool_accounting executed) laterWrites,
              List.nodup_cons.mpr ⟨?_, distinct⟩, ?_⟩
            · intro member
              obtain ⟨laterLeg, present, same⟩ := List.mem_map.mp member
              exact disjoint laterLeg present (by simp [same])
            · intro leg member
              rcases List.mem_cons.mp member with rfl | present
              · exact headFresh
              · exact fun seenBefore => disjoint leg present (List.mem_append_left _ seenBefore)

/-- A single pre-batch invariant suffices. Each successful Supply write
preserves the invariant for all tracked markets, and every decoded leg
then has unconditional accounting evidence. -/
theorem supply_ledger_writes_preserve_invariants
    {ctx info address addressId store values legs after} (tracked : Key → Prop)
    (trace : SupplyLedgerWrites ctx info address addressId
      (fun store entry => PoolAeneas.Proofs.SupplyMarketReady
        (ledgerEnv ctx.storage store info.timestamp address addressId) entry) store values legs after)
    (covers : ∀ value ∈ values, ∀ entry, decodeEntry addressId value = some entry →
      tracked entry.action.hub_asset)
    (initial : ∀ key, tracked key →
      StoredSupplyInvariant ctx.storage info.timestamp address addressId store key) :
    SupplyLedgerWrites ctx info address addressId (fun _ _ => True) store values legs after ∧
      ∀ key, tracked key → StoredSupplyInvariant ctx.storage info.timestamp address addressId after key := by
  induction trace with
  | nil store => exact ⟨.nil store, initial⟩
  | @cons store value values legs after entry staged sync renewed decoded loaded written accounting tail ih =>
    obtain ⟨loadedCache, load, inv, model, decimals, _⟩ :=
      initial entry.action.hub_asset (covers value (by simp) entry decoded)
    have ready := ledger_market_ready entry loadedCache load inv model decimals
    have exactAccounting := accounting ready
    have accountingDetails := exactAccounting
    obtain ⟨_, _, summary, _⟩ := accountingDetails
    have ceiling := PoolAeneas.Proofs.ValueCeil.of_entry_guard _ _ summary.invariantPreserved summary.entryCeiling
    obtain ⟨later, preserved⟩ := ih
      (fun value member => covers value (List.mem_cons_of_mem _ member))
      (fun key member => market_write_preserves_stored_invariants loaded written summary.invariantPreserved
        ceiling key (initial key member))
    exact ⟨.cons decoded loaded written (fun _ => exactAccounting) later, preserved⟩

def MintsUseLedgerDecimals (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (store : GuestLedger.Store)
    (legs : List (Mutation × Snapshot)) : Prop :=
  ∀ leg ∈ legs, ∃ wire row,
    readPoolData ctx store (paramsKey address leg.2.hub_asset) = .ok wire ∧
    decodeParams addressId wire = some row ∧ leg.1.asset_decimals = row.asset_decimals ∧
    row.asset_decimals.val ≤ 18

/-- Decimals of the market's decoded persistent Params row. -/
def storedMarketDecimals (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (store : GuestLedger.Store) (key : Key) : Option U32 :=
  ((readPoolData ctx store (paramsKey address key)).toOption.bind (decodeParams addressId)).map
    aeneas_pool_shim.MarketParams.asset_decimals

theorem MarketParamsUnchanged.decimals {ctx address addressId before after}
    (frame : MarketParamsUnchanged ctx address before after) (key : Key) :
    storedMarketDecimals ctx address addressId after key = storedMarketDecimals ctx address addressId before key := by
  unfold storedMarketDecimals
  rw [frame key]

theorem StoredSupplyInvariant.read_decimals {ctx time address addressId store key}
    (healthy : StoredSupplyInvariant ctx time address addressId store key) :
    ∃ decimals, storedMarketDecimals ctx address addressId store key = some decimals ∧ decimals.val ≤ 18 := by
  obtain ⟨cache, loaded, _, _, supported, _⟩ := healthy
  obtain ⟨wire, row, read, decoded, exactDecimals⟩ := cache_load_reads_decimals loaded
  refine ⟨row.asset_decimals, ?_, by rwa [← exactDecimals]⟩
  unfold storedMarketDecimals
  rw [read]
  change (decodeParams addressId wire).map _ = _
  rw [decoded]
  rfl

/-- Every market remains accounted for, including markets outside the
transaction footprint. A leg uses the invariant only after its live
Params and State reads have succeeded. -/
theorem supply_ledger_writes_preserve_accounting_view
    {ctx info address addressId store values legs after} (tracked : Key → Prop)
    (trace : SupplyLedgerWrites ctx info address addressId
      (fun store entry => PoolAeneas.Proofs.SupplyMarketReady
        (ledgerEnv ctx.storage store info.timestamp address addressId) entry) store values legs after)
    (covered : MarketParamsCovered (marketAccountingView ctx.storage) address tracked store)
    (initial : ∀ key, tracked key → StoredSupplyInvariant (marketAccountingView ctx.storage)
      info.timestamp address addressId store key) :
    SupplyLedgerWrites ctx info address addressId (fun _ _ => True) store values legs after ∧
      (∀ key, tracked key → StoredSupplyInvariant (marketAccountingView ctx.storage)
        info.timestamp address addressId after key) ∧
      MarketParamsCovered (marketAccountingView ctx.storage) address tracked after ∧
      MintsUseLedgerDecimals (marketAccountingView ctx.storage) address addressId store legs ∧
      MarketParamsUnchanged (marketAccountingView ctx.storage) address store after := by
  induction trace with
  | nil store => exact ⟨.nil store, initial, covered, fun _ absent => (List.not_mem_nil absent).elim, fun _ => rfl⟩
  | @cons store value values legs after entry staged sync renewed decoded loaded written accounting tail ih =>
    obtain ⟨params, read⟩ := load_sync_data_reads_params loaded
    have included := covered entry.action.hub_asset params (live_pool_read_matches_accounting_view read)
    obtain ⟨cached, load, inv, model, decimals, _⟩ :=
      loaded_market_uses_accounting_invariant loaded (initial _ included)
    have exactAccounting := accounting (ledger_market_ready entry cached load inv model decimals)
    have details := exactAccounting
    obtain ⟨_, _, summary, key⟩ := details
    obtain ⟨synced, ran, _, _, sameParams, _, _, _⟩ :=
      PoolAeneas.Proofs.spec_imp_eq_ok (PoolAeneas.Proofs.synced_market_spec
        _ entry.action.hub_asset cached load inv model)
    have same := Result.ok_injective (summary.synchronized.symm.trans ran)
    obtain ⟨wire, row, readParams, decodedParams, storedDecimals⟩ := cache_load_reads_decimals load
    have ceiling := PoolAeneas.Proofs.ValueCeil.of_entry_guard _ _ summary.invariantPreserved summary.entryCeiling
    have kept := market_state_write_preserves_params_in_view
      (view := marketAccountingView ctx.storage) loaded written rfl
    obtain ⟨later, preserved, params, mintedDecimals, retained⟩ := ih
      (covered.of_params_frame kept)
      (fun key member => market_write_preserves_invariants_in_view (view := marketAccountingView ctx.storage)
        loaded written summary.invariantPreserved ceiling rfl (market_accounting_access _ _) key (initial key member))
    refine ⟨.cons decoded loaded written (fun _ => exactAccounting) later, preserved, params, ?_,
      fun key => (retained key).trans (kept key)⟩
    intro leg member
    rcases List.mem_cons.mp member with rfl | tailMember
    · refine ⟨wire, row, ?_, decodedParams, ?_, by rwa [← storedDecimals]⟩
      · rw [key]
        exact live_pool_read_matches_accounting_view readParams
      · rw [summary.assetDecimalsExact, same, sameParams, storedDecimals]
    · obtain ⟨wire, row, readParams, decodedParams, exactDecimals, supported⟩ := mintedDecimals leg tailMember
      rw [kept] at readParams
      exact ⟨wire, row, readParams, decodedParams, exactDecimals, supported⟩

/-- The mint and accounting committed for one original batch entry. -/
def SupplyMint (entry : Entry) (leg : Mutation × Snapshot) (minted : Int) : Prop :=
  ∃ env before after, PoolAeneas.Proofs.SupplyAccountingSummary env entry before after leg minted

def supplyHistoryMarketLegs (market : Key) (batches : List (List Entry × List (Mutation × Snapshot))) :
    List (Entry × (Mutation × Snapshot)) :=
  (batches.flatMap fun batch => batch.1.zip batch.2).filter
    fun leg => decide (leg.1.action.hub_asset = market)

/-- The successful mint witnesses from any number of settled batches can be
combined for one market. Each remainder uses that leg's returned index. -/
theorem supply_batch_history_rounding (market : Key) (decimals : Nat)
    (supported : decimals ≤ 18) (batches : List (List Entry × List (Mutation × Snapshot)))
    (settled : ∀ batch ∈ batches, List.Forall₂
      (fun entry leg => ∃ minted, SupplyMint entry leg minted) batch.1 batch.2)
    (sameDecimals : ∀ batch ∈ batches, ∀ leg ∈ batch.1.zip batch.2,
      leg.1.action.hub_asset = market → leg.2.1.asset_decimals.val = decimals) :
    let legs := supplyHistoryMarketLegs market batches
    let remainder := (legs.map fun leg => PoolAeneas.Proofs.supplyMutationRemainder leg.1 leg.2.1).sum
    let indexBound := (legs.map fun leg => leg.2.1.market_index.supply_index.val - 1).sum
    0 ≤ remainder ∧ remainder ≤ indexBound ∧
      ((legs.length : Int) ≤ 10^(18 - decimals) →
        remainder < PoolAeneas.Proofs.tokenBaseUnitNumerator decimals) := by
  dsimp only
  apply PoolAeneas.Proofs.supply_rounding_across_indices market decimals supported
  rintro ⟨entry, leg⟩ member
  unfold supplyHistoryMarketLegs at member
  obtain ⟨flattened, key⟩ := List.mem_filter.mp member
  obtain ⟨batch, inHistory, paired⟩ := List.mem_flatMap.mp flattened
  have sameMarket := of_decide_eq_true key
  obtain ⟨minted, env, before, after, summary⟩ :=
    List.forall₂_zip (settled batch inHistory) paired
  exact ⟨sameMarket, sameDecimals batch inHistory (entry, leg) paired sameMarket,
    env, before, after, minted, summary⟩

/-- Successful accounting identifies each snapshot with the market encoded
at the corresponding position in the Controller's Pool batch. -/
theorem supply_writes_account_for_batch
    {ctx info address addressId store after} {entries : List Entry} {legs : List (Mutation × Snapshot)}
    (writes : SupplyLedgerWrites ctx info address addressId (fun _ _ => True) store
      (entries.map (entryVal address)) legs after)
    (codec : ∀ entry ∈ entries, addressId (address entry.action.hub_asset.asset) =
      some entry.action.hub_asset.asset) :
    legs.map (fun leg => leg.2.hub_asset) = entries.map (fun entry => entry.action.hub_asset) ∧
      List.Forall₂ (fun entry leg => ∃ minted, SupplyMint entry leg minted) entries legs := by
  generalize valuesEq : entries.map (entryVal address) = values at writes
  induction writes generalizing entries with
  | nil =>
    cases entries with
    | nil => exact ⟨rfl, .nil⟩
    | cons first later => simp at valuesEq
  | @cons _ _ _ _ _ entry staged _ _ decoded _ _ accounting _ ih =>
    cases entries with
    | nil => simp at valuesEq
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at valuesEq
      have canonical := decode_canonical_entry address addressId first (codec first (by simp))
      rw [← valuesEq.1, canonical] at decoded
      cases decoded
      obtain ⟨before, minted, accounted, key⟩ := accounting trivial
      obtain ⟨keys, laterAccounting⟩ :=
        ih (fun entry member => codec entry (List.mem_cons_of_mem _ member)) valuesEq.2
      refine ⟨?_, .cons ⟨minted, _, before, staged.cache, accounted⟩ laterAccounting⟩
      rw [List.map_cons, List.map_cons, key, keys]


def renewPoolSupplyInstance (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    Except SupplyError GuestLedger.State := do
  let refs := GuestExecutableStorage.effectiveReferences state.store state.contractTtl
  let ttl ← (ContractTtl.extendBoth ctx.ttlContext refs ctx.time ctx.contractId
    518400 3110400).mapError fun error => .boundary (GuestContractTtl.errorTrap error)
  return { state with
    contractTtl := ttl
    store := GuestExecutableStorage.projectStorage ttl state.store }

theorem supply_instance_renewal_preserves_ordinary_values
    {ctx before after}
    (renewed : renewPoolSupplyInstance ctx before = .ok after)
    {slot : Storage.Slot Auth.ContractId RuntimeVal}
    (ordinary : GuestExecutableStorage.refOfSlot slot = none) :
    Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  unfold renewPoolSupplyInstance at renewed
  simp only [Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure] at renewed
  split at renewed
  · contradiction
  · cases renewed
    simp only [Storage.valueAt, GuestLedger.commitStorageFrame,
      GuestExecutableStorage.storage_projection_ordinary _ _ _ ordinary]

theorem supply_instance_renewal_preserves_markets
    {ctx address addressId timestamp before after key}
    (renewed : renewPoolSupplyInstance ctx before = .ok after)
    (healthy : StoredSupplyInvariant ctx.storage timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    StoredSupplyInvariant ctx.storage timestamp address addressId
      (GuestLedger.commitStorageFrame after.store) key := by
  obtain ⟨cache, load, inv, model, decimals, ceil⟩ := healthy
  have loadAfter := cache_reloads_unchanged load
    (pool_data_same_value (supply_instance_renewal_preserves_ordinary_values renewed rfl))
    (pool_data_same_value (supply_instance_renewal_preserves_ordinary_values renewed rfl))
  exact ⟨_, loadAfter, ⟨inv.shares, inv.cash, inv.si_lo, inv.si_hi, inv.bi_lo, inv.bi_hi⟩,
    model, decimals, ceil⟩

theorem supply_instance_renewal_preserves_params
    {ctx address before after tracked}
    (renewed : renewPoolSupplyInstance ctx before = .ok after)
    (covered : MarketParamsCovered ctx.storage address tracked (GuestLedger.commitStorageFrame before.store)) :
    MarketParamsCovered ctx.storage address tracked (GuestLedger.commitStorageFrame after.store) :=
  fun key params read => covered key params
    ((pool_data_same_value (supply_instance_renewal_preserves_ordinary_values renewed rfl)).symm.trans read)

theorem instance_renewal_preserves_market_in_view
    {ctx view address addressId timestamp before after key}
    (projection : MarketAccountingProjection ctx.storage view)
    (renewed : renewPoolSupplyInstance ctx before = .ok after)
    (healthy : StoredSupplyInvariant view timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    StoredSupplyInvariant view timestamp address addressId (GuestLedger.commitStorageFrame after.store) key := by
  have ordinary (key : RuntimeVal) (slot : GuestExecutableStorage.refOfSlot
      (ctx.storage.slot .persistent key) = none) :
      readPoolData view (GuestLedger.commitStorageFrame after.store) key =
        readPoolData view (GuestLedger.commitStorageFrame before.store) key := by
    apply pool_data_same_value
    rw [projection.slot]
    exact supply_instance_renewal_preserves_ordinary_values renewed slot
  exact stored_supply_invariant_rebase_same_clock healthy
    (ordinary (paramsKey address key) rfl) (ordinary (marketKey address key) rfl)

theorem instance_renewal_preserves_params_in_view
    {ctx view address before after tracked}
    (projection : MarketAccountingProjection ctx.storage view)
    (renewed : renewPoolSupplyInstance ctx before = .ok after)
    (covered : MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store)) :
    MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame after.store) := by
  apply covered.of_params_frame
  intro key
  apply pool_data_same_value
  rw [projection.slot]
  exact supply_instance_renewal_preserves_ordinary_values renewed rfl

theorem instance_renewal_keeps_market_params {ctx view address before after}
    (projection : MarketAccountingProjection ctx.storage view)
    (renewed : renewPoolSupplyInstance ctx before = .ok after) :
    MarketParamsUnchanged view address (GuestLedger.commitStorageFrame before.store)
      (GuestLedger.commitStorageFrame after.store) := by
  intro key
  apply pool_data_same_value
  rw [projection.slot]
  exact supply_instance_renewal_preserves_ordinary_values renewed rfl

private def poolResult (result : Result α) : Except SupplyError α :=
  match result.match with
  | .ok value => .ok value
  | .vis (.fail error) _ => .error (.accounting error)
  | .div => .error .diverged

private theorem get_written_market_data {ctx : GuestLedger.StorageContext}
    {before after : GuestLedger.Store} {key value : RuntimeVal}
    (written : Storage.putContractData ctx before .persistent key value = .ok after) :
    Storage.getContractData ctx after .persistent key = .ok value := by
  have access := Storage.enforce_read_of_write _ _
    (Storage.write_access_of_put_contract_data_ok ctx before after .persistent key value written)
  have visible := (Storage.put_contract_data_effect ctx before after .persistent key value written).1
  rw [Storage.get_contract_data_spec, access, visible]

def marketParamsVal (address : Nat → RuntimeVal) (params : types.pool.MarketParamsRaw) : RuntimeVal :=
  .map [field "asset_decimals" (u32 params.asset_decimals), field "asset_id" (address params.asset_id),
    field "base_borrow_rate" (signed params.base_borrow_rate), field "flashloan_fee" (u32 params.flashloan_fee),
    field "is_flashloanable" (.bool params.is_flashloanable), field "max_borrow_rate" (signed params.max_borrow_rate),
    field "max_utilization" (signed params.max_utilization), field "mid_utilization" (signed params.mid_utilization),
    field "optimal_utilization" (signed params.optimal_utilization), field "reserve_factor" (u32 params.reserve_factor),
    field "slope1" (signed params.slope1), field "slope2" (signed params.slope2), field "slope3" (signed params.slope3)]

private theorem decode_market_params_payload {address addressId} (raw : types.pool.MarketParamsRaw)
    (asset : addressId (address raw.asset_id) = some raw.asset_id) :
    (decodeParams addressId (marketParamsVal address raw)).map aeneas_pool_shim.MarketParams.toRaw =
      some raw := by
  cases raw
  simp (config := { decide := true }) [decodeParams, marketParamsVal, getField, field, signedPayload,
    u32Payload, symbolEqual, List.find?, decodeI128, decodeU32, decodeBool,
    aeneas_pool_shim.MarketParams.toRaw, asset]

private def recordMarketParams (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (events : GuestEvents.Buffer) (key : Key) (wire : RuntimeVal) : GuestEvents.Buffer :=
  GuestEvents.record events ctx.contractId [.symbol "market".toUTF8, .symbol "batch_params_update".toUTF8]
    (.vector [.map [field "asset" (address key.asset), field "hub_id" (u32 key.hub_id), field "params" wire]])

/-- The modeled body of Pool market creation after SDK argument marshaling. -/
def createMarketOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (auth : GuestAuth.State) (before : GuestLedger.State) (hub : U32)
    (paramsWire : RuntimeVal) : Except SupplyError (Unit × GuestLedger.State) := do
  let some params := decodeParams addressId paramsWire | throw (.boundary .typeMismatch)
  unless paramsWire = marketParamsVal address params.toRaw do throw (.boundary .typeMismatch)
  let _ ← (authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth).mapError .boundary
  let renewed ← renewPoolSupplyInstance ctx before
  let store := GuestLedger.commitStorageFrame renewed.store
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  poolResult (types.pool.MarketParamsRaw.verify params.toRaw env)
  let key : Key := ⟨hub, params.asset_id⟩
  let present ← (Storage.hasContractData ctx.storage store .persistent (paramsKey address key)).mapError
    (.boundary ∘ GuestStorage.errorTrap)
  if present then throw (.boundary (.hostError 0 2))
  let withParams ← (Storage.putContractData ctx.storage store .persistent (paramsKey address key) paramsWire)
    |>.mapError (.boundary ∘ GuestStorage.errorTrap)
  let now ← (poolClock env).mapError .boundary
  let initial ← poolResult (ops.market.initial_state now)
  let withState ← (Storage.putContractData ctx.storage withParams .persistent (marketKey address key)
    (stateVal initial)).mapError (.boundary ∘ GuestStorage.errorTrap)
  let after ← (renewMarket ctx.storage ctx.time address withState key).mapError (.boundary ∘ GuestStorage.errorTrap)
  return ((), { renewed with
    store := GuestLedger.startStorageFrame after
    events := recordMarketParams ctx address renewed.events key paramsWire })

theorem exceptSucceeded {run : Except ε α} {next : α → Except ε β} {result : β}
    (succeeded : run >>= next = .ok result) :
    ∃ value, run = .ok value ∧ next value = .ok result := by
  cases run with
  | error error => cases succeeded
  | ok value => exact ⟨value, rfl, succeeded⟩

theorem exceptUnmap {run : Except ε α} {map : ε → δ} {value : α}
    (succeeded : run.mapError map = .ok value) : run = .ok value := by
  cases run <;> cases succeeded
  rfl

private theorem poolResultAccepted {run : Result α} {value : α}
    (succeeded : poolResult run = .ok value) : run = .ok value := by
  unfold poolResult at succeeded
  split at succeeded
  · cases succeeded
    exact Result.match.isOk.mp ‹_›
  · contradiction
  · contradiction

private theorem pool_ttl_value (env : aeneas_pool_shim.Env) : ttl.renew_instance env = .ok () := by
  simp only [ttl.renew_instance, aeneas_pool_shim.Env.storage, bind_ok,
    aeneas_pool_shim.Storage.instance, aeneas_pool_shim.Instance.extend_ttl,
    constants.shared.TTL_THRESHOLD_INSTANCE, constants.shared.TTL_BUMP_INSTANCE,
    constants.shared.ONE_DAY_LEDGERS, constants.shared.TTL_THRESHOLD_SAFETY_DAYS,
    constants.shared.TTL_BUMP_INSTANCE_DAYS]
  obtain ⟨_, threshold, _⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
    (U32.mul_spec (x := 17280#u32) (y := 30#u32) (by scalar_tac))
  obtain ⟨_, bump, _⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
    (U32.mul_spec (x := 17280#u32) (y := 180#u32) (by scalar_tac))
  simp [threshold, bump]

private theorem initialized_market_params_present {ctx store timestamp address addressId key original}
    (loaded : market_cache.Cache.load (ledgerEnv ctx store timestamp address addressId) key =
      .ok original) :
    Storage.hasContractData ctx store .persistent (paramsKey address key) = .ok true := by
  unfold market_cache.Cache.load at loaded
  obtain ⟨_, params, _⟩ := rustBindSucceeded loaded
  unfold storage.read_params ledgerEnv readDecoded at params
  cases value : readPoolData ctx store (paramsKey address key) with
  | error error => simp [value] at params
  | ok raw =>
    unfold readPoolData at value
    have read := exceptUnmap value
    rw [Storage.get_contract_data_spec] at read
    rw [Storage.has_contract_data_spec]
    split at read
    · contradiction
    · rename_i access
      rw [access]
      split at read
      · rename_i stored present
        simp [present, Except.map]
      · contradiction

private theorem market_state_alias_implies_params_alias {address : Nat → RuntimeVal} {a b : Key}
    (same : marketKey address a = marketKey address b) :
    paramsKey address a = paramsKey address b := by
  simp [marketKey, paramsKey, poolMarketKey, field] at same ⊢
  exact same

/-- State created by the modeled Pool entry satisfies the same ledger
invariant consumed by every linked Supply leg. -/
theorem market_creation_establishes_supply_invariant
    {ctx info address addressId auth before hub paramsWire after view}
    (projection : MarketAccountingProjection ctx.storage view)
    (created : createMarketOnLedger ctx info address addressId auth before hub paramsWire = .ok ((), after)) :
    ∃ params renewed, decodeParams addressId paramsWire = some params ∧
      renewPoolSupplyInstance ctx before = .ok renewed ∧
      ops.market.create (ledgerEnv ctx.storage (GuestLedger.commitStorageFrame renewed.store)
        info.timestamp address addressId) hub params.toRaw = .ok () ∧
      StoredSupplyInvariant view info.timestamp address addressId
        (GuestLedger.commitStorageFrame after.store) ⟨hub, params.asset_id⟩ ∧
      (∀ market, StoredSupplyInvariant view info.timestamp address addressId
          (GuestLedger.commitStorageFrame before.store) market →
        StoredSupplyInvariant view info.timestamp address addressId
          (GuestLedger.commitStorageFrame after.store) market) ∧
      (∀ market, paramsKey address market ≠ paramsKey address ⟨hub, params.asset_id⟩ →
        readPoolData view (GuestLedger.commitStorageFrame after.store) (paramsKey address market) =
          readPoolData view (GuestLedger.commitStorageFrame before.store) (paramsKey address market)) ∧
      storedMarketDecimals view address addressId (GuestLedger.commitStorageFrame after.store)
        ⟨hub, params.asset_id⟩ = some params.asset_decimals ∧
      (∀ market, StoredSupplyInvariant view info.timestamp address addressId
          (GuestLedger.commitStorageFrame before.store) market →
        storedMarketDecimals view address addressId (GuestLedger.commitStorageFrame after.store) market =
          storedMarketDecimals view address addressId (GuestLedger.commitStorageFrame before.store) market) := by
  unfold createMarketOnLedger at created
  split at created
  · rename_i params decoded
    have canonical : paramsWire = marketParamsVal address params.toRaw := by
      by_contra malformed
      simp [malformed, Bind.bind, Except.bind, throw] at created
    simp only [canonical, ↓reduceIte, Pure.pure, Except.pure] at created
    obtain ⟨_, _, created⟩ := exceptSucceeded created
    obtain ⟨renewed, renewedInstance, created⟩ := exceptSucceeded created
    obtain ⟨checked, verified, created⟩ := exceptSucceeded created
    cases checked
    obtain ⟨present, presence, created⟩ := exceptSucceeded created
    cases present
    · obtain ⟨withParams, wroteParams, created⟩ := exceptSucceeded created
      obtain ⟨now, checkedClock, created⟩ := exceptSucceeded created
      obtain ⟨initial, initialized, created⟩ := exceptSucceeded created
      obtain ⟨withState, wroteState, created⟩ := exceptSucceeded created
      obtain ⟨final, extended, created⟩ := exceptSucceeded created
      simp only [Except.ok.injEq, Prod.mk.injEq, true_and] at created
      subst after
      let key : Key := ⟨hub, params.asset_id⟩
      have sameValues := renew_market_preserves_values (exceptUnmap extended)
      have stateEffects := Storage.put_contract_data_effect ctx.storage withParams withState .persistent
        (marketKey address key) (stateVal initial) (exceptUnmap wroteState)
      have sameParams := stateEffects.2.2 _ (params_and_state_slots_distinct ctx.storage address key key)
      have paramsRead := get_written_market_data (exceptUnmap wroteParams)
      have stateRead := get_written_market_data (exceptUnmap wroteState)
      have getParams : Storage.getContractData ctx.storage final .persistent (paramsKey address key) =
          .ok paramsWire := by
        rw [Storage.get_contract_data_spec, sameValues]
        rw [Storage.valueAt, sameParams, ← Storage.valueAt, ← Storage.get_contract_data_spec]
        simpa only [canonical] using paramsRead
      have getState : Storage.getContractData ctx.storage final .persistent (marketKey address key) =
          .ok (stateVal initial) := by
        rwa [Storage.get_contract_data_spec, sameValues, ← Storage.get_contract_data_spec]
      have clock : time.now_ms (ledgerEnv ctx.storage final info.timestamp address addressId) = .ok now := by
        have ran := exceptUnmap checkedClock
        unfold poolClock at ran
        split at ran
        · cases ran
          exact Result.match.isOk.mp ‹_›
        · contradiction
      let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame renewed.store)
        info.timestamp address addressId
      have validated : types.pool.MarketParamsRaw.verify params.toRaw env = .ok () :=
        poolResultAccepted verified
      have genesis := poolResultAccepted initialized
      have absent : storage.market_exists env key = .ok false := by
        simp only [storage.market_exists, env, ledgerEnv, key, exceptUnmap presence]
      have clockBefore : time.now_ms env = .ok now := clock
      have instanceOk := pool_ttl_value env
      have asset : params.toRaw.asset_id = params.asset_id := rfl
      have extracted : ops.market.create env hub params.toRaw = .ok () := by
        simp [ops.market.create, instanceOk, validated, aeneas_pool_shim.Address.Insts.CoreCloneClone.clone,
          asset, ← show key = ⟨hub, params.asset_id⟩ from rfl, absent,
          massert, storage.write_params, clockBefore, genesis, storage.write_state, storage.renew_market,
          events.emit_market_params]
      have paramsEffects := Storage.put_contract_data_effect ctx.storage _ _ .persistent _ _
        (exceptUnmap wroteParams)
      have unchanged (slot : Storage.Slot Auth.ContractId RuntimeVal)
          (awayParams : slot ≠ ctx.storage.slot .persistent (paramsKey address key))
          (awayState : slot ≠ ctx.storage.slot .persistent (marketKey address key)) :
          Storage.valueAt final slot = Storage.valueAt (GuestLedger.commitStorageFrame renewed.store) slot :=
        (sameValues slot).trans ((congrArg (Option.map Storage.Entry.value) (stateEffects.2.2 slot awayState)).trans
          (congrArg (Option.map Storage.Entry.value) (paramsEffects.2.2 slot awayParams)))
      have paramsAccess := Storage.enforce_read_of_write _ _
        (Storage.write_access_of_put_contract_data_ok ctx.storage _ _ .persistent _ _ (exceptUnmap wroteParams))
      have absentInView : Storage.hasContractData view (GuestLedger.commitStorageFrame renewed.store)
          .persistent (paramsKey address key) = .ok false := by
        have runtimeAbsent := exceptUnmap presence
        rw [Storage.has_contract_data_spec, paramsAccess] at runtimeAbsent
        rw [Storage.has_contract_data_spec, projection.access paramsAccess, projection.slot]
        exact runtimeAbsent
      have untouched (readKey : RuntimeVal) (separateParams : readKey ≠ paramsKey address key)
          (separateState : readKey ≠ marketKey address key) :
          readPoolData view final readKey =
            readPoolData view (GuestLedger.commitStorageFrame renewed.store) readKey := by
        apply pool_data_same_value
        rw [projection.slot]
        exact unchanged _ (fun same => separateParams (congrArg Storage.Slot.key same))
          (fun same => separateState (congrArg Storage.Slot.key same))
      have paramsReadInView := projection.read
        (show readPoolData ctx.storage final (paramsKey address key) = .ok paramsWire by
          simp [readPoolData, getParams, Except.mapError])
      have retained (market : Key) (distinct : paramsKey address market ≠ paramsKey address key) :
          readPoolData view final (paramsKey address market) =
            readPoolData view (GuestLedger.commitStorageFrame before.store) (paramsKey address market) :=
        (untouched _ distinct (fun same => params_and_state_slots_distinct ctx.storage address market key
          (congrArg (ctx.storage.slot .persistent) same))).trans
          (instance_renewal_keeps_market_params projection renewedInstance market)
      refine ⟨params, renewed, decoded, renewedInstance, extracted, ?_, ?_, ?_, ?_, ?_⟩
      · rw [GuestLedger.commit_untouched_storage]
        have stateReadInView := projection.read
          (show readPoolData ctx.storage final (marketKey address key) = .ok (stateVal initial) by
            simp [readPoolData, getState, Except.mapError])
        exact created_market_is_supply_ready (exceptUnmap paramsReadInView) (exceptUnmap stateReadInView)
          decoded validated genesis rfl clock
      · intro other healthy
        rw [GuestLedger.commit_untouched_storage]
        obtain ⟨old, loaded, invariant, model, decimals, ceiling⟩ :=
          instance_renewal_preserves_market_in_view projection renewedInstance healthy
        have present := initialized_market_params_present loaded
        have distinctParams : paramsKey address other ≠ paramsKey address key := by
          intro same
          rw [same, absentInView] at present
          contradiction
        have paramsUnchanged := untouched (paramsKey address other) distinctParams
          (fun same => params_and_state_slots_distinct ctx.storage address other key
            (congrArg (ctx.storage.slot .persistent) same))
        have stateUnchanged := untouched (marketKey address other)
          (fun same => params_and_state_slots_distinct ctx.storage address key other
            (congrArg (ctx.storage.slot .persistent) same.symm))
          (fun same => distinctParams (market_state_alias_implies_params_alias same))
        exact ⟨_, cache_reloads_unchanged loaded paramsUnchanged stateUnchanged,
          ⟨invariant.shares, invariant.cash, invariant.si_lo, invariant.si_hi,
          invariant.bi_lo, invariant.bi_hi⟩, model, decimals, ceiling⟩
      · intro market distinct
        rw [GuestLedger.commit_untouched_storage]
        exact retained market distinct
      · unfold storedMarketDecimals
        rw [GuestLedger.commit_untouched_storage, show (⟨hub, params.asset_id⟩ : Key) = key from rfl,
          paramsReadInView]
        change (decodeParams addressId paramsWire).map _ = _
        rw [decoded]
        rfl
      · intro market healthy
        obtain ⟨_, loaded, _⟩ := instance_renewal_preserves_market_in_view projection renewedInstance healthy
        have present := initialized_market_params_present loaded
        have different : paramsKey address market ≠ paramsKey address key := by
          intro same
          rw [same, absentInView] at present
          contradiction
        rw [storedMarketDecimals, storedMarketDecimals, GuestLedger.commit_untouched_storage,
          retained market different]
    · contradiction
  · contradiction

theorem market_creation_failure_rolls_back
    {ctx info address addressId auth before hub wire error}
    (failed : createMarketOnLedger ctx info address addressId auth before hub wire = .error error) :
    Transaction.step (fun state input => createMarketOnLedger ctx info address addressId auth
      state input.1 input.2) before (hub, wire) = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- The ceiling flag returned by the generated loop determines whether
Rust publishes a ceiling event before committing the market snapshot. -/
def syncWithCeiling (env : aeneas_pool_shim.Env) (before : market_cache.Cache) :
    Result (market_cache.Cache × Bool) := do
  let needed ← market_cache.Cache.needs_accrual before
  if needed then
    let elapsed ← market_cache.Cache.elapsed_ms before
    let (cache, capped) ← interest.global_sync_loop elapsed env before false
    let after ← market_cache.Cache.mark_accrued cache
    .ok (after, capped)
  else
    .ok (before, false)

theorem sync_with_ceiling_projects {env before after capped}
    (ran : syncWithCeiling env before = .ok (after, capped)) :
    interest.global_sync env before = .ok after := by
  unfold syncWithCeiling at ran
  obtain ⟨needed, checked, ran⟩ := rustBindSucceeded ran
  cases needed
  · have equal := Result.ok_injective ran
    cases equal
    simp [interest.global_sync, checked]
  · simp only [↓reduceIte] at ran
    obtain ⟨elapsed, elapsedTime, ran⟩ := rustBindSucceeded ran
    obtain ⟨⟨cache, flag⟩, loop, ran⟩ := rustBindSucceeded ran
    obtain ⟨marked, markedCache, ran⟩ := rustBindSucceeded ran
    have equal := Result.ok_injective ran
    cases equal
    cases capped <;>
      simp [interest.global_sync, checked, elapsedTime, loop, markedCache,
        market_cache.Cache.impl.hub_asset, events.emit_market_value_ceiling]

/-- The diagnostic flag comes from the same extracted accrual chunks as
the synchronized cache. A clock at or before the last update emits no flag. -/
theorem sync_with_ceiling_records_chunks (env : aeneas_pool_shim.Env) (before : market_cache.Cache)
    (domain : PoolAeneas.Proofs.AccrualDomain before) :
    Aeneas.Std.WP.spec (syncWithCeiling env before) (fun result =>
      ∃ last, PoolAeneas.Proofs.AccrualProgress env
        (before.current_timestamp.val - before.last_timestamp.val) before 0 last result.2 ∧
      PoolAeneas.Proofs.ChunkPost before last ∧
      result.1 = if before.current_timestamp.val ≤ before.last_timestamp.val
        then before else { last with last_timestamp := last.current_timestamp }) := by
  let elapsed := core.num.U64.saturating_sub before.current_timestamp before.last_timestamp
  have elapsedCall : market_cache.Cache.elapsed_ms before = .ok elapsed := rfl
  have elapsedExact : elapsed.val = before.current_timestamp.val - before.last_timestamp.val :=
    PoolAeneas.Proofs.sat_sub_u64_val _ _
  by_cases noTime : before.current_timestamp.val ≤ before.last_timestamp.val
  · have zero : elapsed.val = 0 := by omega
    have needed : market_cache.Cache.needs_accrual before = .ok false := by
      simp [market_cache.Cache.needs_accrual, elapsedCall, zero]
    rw [syncWithCeiling, needed, bind_ok]
    change Aeneas.Std.WP.spec (.ok (before, false)) _
    rw [WP.spec_ok]
    refine ⟨before, ?_, PoolAeneas.Proofs.ChunkPost.refl domain, by simp [noTime]⟩
    have idle := PoolAeneas.Proofs.AccrualProgress.start (env := env) (elapsed := 0) (initial := before)
    simpa only [Nat.sub_eq_zero_of_le noTime] using idle
  · have positive : 0 < elapsed.val := by omega
    have needed : market_cache.Cache.needs_accrual before = .ok true := by
      simp [market_cache.Cache.needs_accrual, elapsedCall, positive]
    obtain ⟨⟨last, capped⟩, ran, progress, post, _⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
      (PoolAeneas.Proofs.global_sync_loop_records_chunks env before elapsed domain)
    rw [syncWithCeiling, needed, bind_ok]
    change Aeneas.Std.WP.spec (do
      let time ← market_cache.Cache.elapsed_ms before
      let (cache, held) ← interest.global_sync_loop time env before false
      let synced ← market_cache.Cache.mark_accrued cache
      .ok (synced, held)) _
    rw [elapsedCall, bind_ok, ran, bind_ok]
    change Aeneas.Std.WP.spec
      (Aeneas.Std.bind (market_cache.Cache.mark_accrued last) (fun synced => .ok (synced, capped))) _
    rw [show market_cache.Cache.mark_accrued last =
      .ok { last with last_timestamp := last.current_timestamp } from rfl, bind_ok, WP.spec_ok]
    exact ⟨last, elapsedExact ▸ progress, post, by simp [noTime]⟩

abbrev valueCeilingTopics : List RuntimeVal :=
  [.symbol "market".toUTF8, .symbol "value_ceiling".toUTF8]

abbrev valueCeilingPayload (address : Nat → RuntimeVal) (key : Key) : RuntimeVal :=
  .map [field "asset" (address key.asset), field "hub_id" (u32 key.hub_id)]

def recordAccruedMarket (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (events : GuestEvents.Buffer) (cache : market_cache.Cache) (capped : Bool) (snapshot : Snapshot)
    (publishSnapshot : Bool := true) : GuestEvents.Buffer :=
  let events := if capped then
    GuestEvents.record events ctx.contractId valueCeilingTopics (valueCeilingPayload address cache.hub_asset)
    else events
  if publishSnapshot then
    GuestEvents.record events ctx.contractId batchTopics (.vector [snapshotVal address snapshot])
  else events

def accrueMarketOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (before : GuestLedger.State) (key : Key) (publishSnapshot : Bool := true) :
    Except SupplyError GuestLedger.State := do
  let store := GuestLedger.commitStorageFrame before.store
  let (_, renewed) ← (loadSyncData ctx address addressId store key).mapError .boundary
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  let _ ← (poolClock env).mapError .boundary
  let initial ← poolResult (market_cache.Cache.load env key)
  let (cache, capped) ← poolResult (syncWithCeiling env initial)
  let committed ← commitSupplyMarket ctx.storage address renewed cache
  let snapshot ← poolResult (market_cache.Cache.commit cache)
  return { before with
    store := GuestLedger.startStorageFrame committed,
    events := recordAccruedMarket ctx address before.events cache capped snapshot publishSnapshot }

private theorem accrued_market_reads_params
    {ctx info address addressId before key publishSnapshot after}
    (ran : accrueMarketOnLedger ctx info address addressId before key publishSnapshot = .ok after) :
    ∃ params, readPoolData ctx.storage (GuestLedger.commitStorageFrame before.store)
      (paramsKey address key) = .ok params := by
  unfold accrueMarketOnLedger at ran
  obtain ⟨⟨_, _⟩, loaded, _⟩ := exceptSucceeded ran
  exact load_sync_data_reads_params (exceptUnmap loaded)

theorem accrued_market_matches_extraction
    {ctx info address addressId before key after publishSnapshot view}
    (projection : MarketAccountingProjection ctx.storage view)
    (ran : accrueMarketOnLedger ctx info address addressId before key publishSnapshot = .ok after)
    (healthy : StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    let store := GuestLedger.commitStorageFrame before.store
    let env := ledgerEnv ctx.storage store info.timestamp address addressId
    (∀ tail, ops.market.accrue_loop.body env (key :: tail) = .ok (.cont tail)) ∧
    (∀ tracked, StoredSupplyInvariant view info.timestamp address addressId store tracked →
      StoredSupplyInvariant view info.timestamp address addressId
        (GuestLedger.commitStorageFrame after.store) tracked) ∧
    ∃ (old committed : market_cache.Cache) (capped : Bool),
      market_cache.Cache.load env key = .ok old ∧ interest.global_sync env old = .ok committed ∧
      syncWithCeiling env old = .ok (committed, capped) ∧
      Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (ctx.storage.slot .persistent (marketKey address committed.hub_asset)) =
        some (stateVal (PoolAeneas.Proofs.supplyWritePayload committed)) ∧
      old.borrow_index.val ≤ committed.borrow_index.val ∧ old.supply_index.val ≤ committed.supply_index.val ∧
      committed.cash = old.cash ∧
      (∀ readView, MarketAccountingProjection ctx.storage readView → ∀ key,
        readPoolData readView (GuestLedger.commitStorageFrame after.store) (paramsKey address key) =
          readPoolData readView store (paramsKey address key)) ∧
      after.events = recordAccruedMarket ctx address before.events committed capped
        (PoolAeneas.Proofs.snapOf committed) publishSnapshot := by
  dsimp only
  unfold accrueMarketOnLedger at ran
  obtain ⟨⟨data, renewed⟩, loaded, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨initial, cacheRead, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨cache, capped⟩, synced, ran⟩ := exceptSucceeded ran
  obtain ⟨store, committed, ran⟩ := exceptSucceeded ran
  obtain ⟨snapshot, reported, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at ran
  subst after
  have read := poolResultAccepted cacheRead
  have cappedRun := poolResultAccepted synced
  have sync := sync_with_ceiling_projects cappedRun
  have reports := poolResultAccepted reported
  rw [PoolAeneas.Proofs.commit_eq] at reports
  have snapshotExact := Result.ok_injective reports
  subst snapshot
  obtain ⟨old, reading, oldInv, model, _, oldCeiling⟩ := projection.loaded (info := info) (exceptUnmap loaded) healthy
  have same := Result.ok_injective (reading.symm.trans read)
  subst old
  let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId
  have synchronized : ops.synced_market env key = .ok cache := by
    simp [ops.synced_market, env, read, sync]
  obtain ⟨expected, extracted, invariant, cash, _, borrowMonotone, supplyMonotone⟩ :=
    PoolAeneas.Proofs.spec_imp_eq_ok (PoolAeneas.Proofs.synced_market_spec env key initial read oldInv model)
  have expectedCache := Result.ok_injective (extracted.symm.trans synchronized)
  subst expected
  obtain ⟨bounded, value, ceiling⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
    (PoolAeneas.Proofs.global_sync_keeps_ceiling env initial
      (PoolAeneas.Proofs.AccrualDomain.of_poolInv oldInv model) oldCeiling)
  have sameBounded := Result.ok_injective (value.symm.trans sync)
  subst bounded
  refine ⟨?_, ?_, initial, cache, capped, read, sync, cappedRun, ?_,
    borrowMonotone, supplyMonotone.1, cash, ?_, rfl⟩
  · intro tail
    simp [ops.market.accrue_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      read, sync, PoolAeneas.Proofs.commit_eq, events.emit_market_state]
  · intro tracked invariantBefore
    rw [GuestLedger.commit_untouched_storage]
    exact projection.state_write (exceptUnmap loaded) (exceptUnmap committed)
      invariant ceiling tracked invariantBefore
  · rw [GuestLedger.commit_untouched_storage]
    exact (Storage.put_contract_data_effect ctx.storage renewed store .persistent _ _
      (exceptUnmap committed)).1

  · intro readView viewProjection retained
    rw [GuestLedger.commit_untouched_storage]
    exact market_state_write_preserves_params_in_view
      (exceptUnmap loaded) (exceptUnmap committed) viewProjection.contract retained

private def scanUpdateIndexes (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) :
    GuestLedger.State → List RuntimeVal → Except SupplyError GuestLedger.State
  | state, [] => .ok state
  | state, value :: more => do
    let some key := decodeMarketKey addressId value | throw (.boundary .typeMismatch)
    let next ← accrueMarketOnLedger ctx info address addressId state key
    scanUpdateIndexes ctx info address addressId next more

/-- Pool `update_indexes` reads each SDK element lazily. Duplicate keys are
allowed and observe prior writes from the same invocation. -/
def updateIndexesOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (auth : GuestAuth.State) (before : GuestLedger.State) (argument : RuntimeVal) :
    Except SupplyError (Unit × GuestLedger.State) := do
  let .vector values := argument | throw (.boundary .typeMismatch)
  let _ ← (authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth).mapError .boundary
  let renewed ← renewPoolSupplyInstance ctx before
  let result ← scanUpdateIndexes ctx info address addressId renewed values
  return ((), result)

private theorem scan_update_indexes_preserves_invariants
    {ctx info address addressId values before after view} (projection : MarketAccountingProjection ctx.storage view) (tracked : Key → Prop)
    (executed : scanUpdateIndexes ctx info address addressId before values = .ok after)
    (covered : MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (initial : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame after.store) key) ∧
    MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame after.store) ∧
    (∀ key, readPoolData view (GuestLedger.commitStorageFrame after.store) (paramsKey address key) =
      readPoolData view (GuestLedger.commitStorageFrame before.store) (paramsKey address key)) := by
  induction values generalizing before after with
  | nil =>
    simp only [scanUpdateIndexes, Except.ok.injEq] at executed
    subst after
    exact ⟨initial, covered, fun _ => rfl⟩
  | cons value more ih =>
    rw [scanUpdateIndexes] at executed
    split at executed
    · rename_i key decoded
      obtain ⟨next, staged, scanned⟩ := exceptSucceeded executed
      obtain ⟨params, read⟩ := accrued_market_reads_params staged
      obtain ⟨_, preserved, _, _, _, _, _, _, _, _, _, _, frame, _⟩ :=
        accrued_market_matches_extraction projection staged (initial key (covered key params (projection.read read)))
      obtain ⟨healthy, readable, retained⟩ := ih scanned (covered.of_params_frame (frame view projection))
        (fun key member => preserved key (initial key member))
      exact ⟨healthy, readable, fun market => (retained market).trans (frame view projection market)⟩
    · contradiction

/-- Production accrual preserves the ledger invariant that the next
Supply consumes, across an entire batch of requested markets. -/
theorem update_indexes_preserves_supply_invariant
    {ctx info address addressId auth before argument after view} (projection : MarketAccountingProjection ctx.storage view) (tracked : Key → Prop)
    (accepted : updateIndexesOnLedger ctx info address addressId auth before argument = .ok ((), after))
    (covered : MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (initial : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame after.store) key) ∧
    MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame after.store) ∧
    (∀ key, readPoolData view (GuestLedger.commitStorageFrame after.store) (paramsKey address key) =
      readPoolData view (GuestLedger.commitStorageFrame before.store) (paramsKey address key)) := by
  unfold updateIndexesOnLedger at accepted
  split at accepted
  swap
  · contradiction
  obtain ⟨_, _, accepted⟩ := exceptSucceeded accepted
  obtain ⟨renewed, renewal, accepted⟩ := exceptSucceeded accepted
  obtain ⟨final, scanned, accepted⟩ := exceptSucceeded accepted
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq, true_and] at accepted
  subst final
  obtain ⟨invariant, coverage, retained⟩ := scan_update_indexes_preserves_invariants projection tracked scanned
    (instance_renewal_preserves_params_in_view projection renewal covered)
    (fun key member => instance_renewal_preserves_market_in_view projection renewal (initial key member))
  refine ⟨invariant, coverage, fun key => (retained key).trans ?_⟩
  apply pool_data_same_value
  rw [projection.slot]
  exact supply_instance_renewal_preserves_ordinary_values renewal rfl

theorem update_indexes_failure_rolls_back
    {ctx info address addressId auth before argument error}
    (failed : updateIndexesOnLedger ctx info address addressId auth before argument = .error error) :
    Transaction.step (updateIndexesOnLedger ctx info address addressId auth) before argument =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- A missing Params row after an earlier staged write returns the
production PoolNotInitialized code and restores the original savepoint. -/
theorem update_indexes_missing_market_after_write
    {ctx info address addressId auth before authorized renewed staged first second more firstKey secondKey}
    (owner : authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok authorized)
    (renewal : renewPoolSupplyInstance ctx before = .ok renewed)
    (decodedFirst : decodeMarketKey addressId first = some firstKey)
    (decodedSecond : decodeMarketKey addressId second = some secondKey)
    (firstWrite : accrueMarketOnLedger ctx info address addressId renewed firstKey = .ok staged)
    (missing : Storage.getContractData ctx.storage (GuestLedger.commitStorageFrame staged.store)
      .persistent (paramsKey address secondKey) = .error .missingValue) :
    Transaction.step (updateIndexesOnLedger ctx info address addressId auth) before
      (.vector (first :: second :: more)) = (.error (.boundary (.hostError 0 30)), before) := by
  have failedLeg : accrueMarketOnLedger ctx info address addressId staged secondKey =
      .error (.boundary (.hostError 0 30)) := by
    simp [accrueMarketOnLedger, loadSyncData, readPoolData, missing, Except.mapError, Bind.bind, Except.bind]
  have failsTail : scanUpdateIndexes ctx info address addressId staged (second :: more) =
      .error (.boundary (.hostError 0 30)) := by
    rw [scanUpdateIndexes]
    simp [decodedSecond, failedLeg, Bind.bind, Except.bind]
  have failsScan : scanUpdateIndexes ctx info address addressId renewed (first :: second :: more) =
      .error (.boundary (.hostError 0 30)) := by
    rw [scanUpdateIndexes]
    simp [decodedFirst, firstWrite, failsTail, Bind.bind, Except.bind]
  apply update_indexes_failure_rolls_back
  simp [updateIndexesOnLedger, owner, renewal, failsScan, Except.mapError, Bind.bind, Except.bind]

/-- The modeled body of Pool `update_params` after SDK marshaling.
The old curve accrues first, then the new Params row is staged and verified. -/
def updateParamsOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (auth : GuestAuth.State) (before : GuestLedger.State) (key : Key)
    (model : types.pool.InterestRateModel) : Except SupplyError (Unit × GuestLedger.State) := do
  let _ ← (authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth).mapError .boundary
  let renewed ← renewPoolSupplyInstance ctx before
  let accrued ← accrueMarketOnLedger ctx info address addressId renewed key false
  let store := GuestLedger.commitStorageFrame accrued.store
  let wire ← (readPoolData ctx.storage store (paramsKey address key)).mapError .boundary
  let some previous := decodeParams addressId wire | throw (.boundary .typeMismatch)
  let newParams ← poolResult (ops.market.apply_rate_model previous.toRaw model)
  let payload := marketParamsVal address newParams
  let after ← (Storage.putContractData ctx.storage store .persistent (paramsKey address key) payload).mapError .storage
  let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame renewed.store) info.timestamp address addressId
  poolResult (types.pool.MarketParamsRaw.verify newParams env)
  return ((), { accrued with
    store := GuestLedger.startStorageFrame after
    events := recordMarketParams ctx address accrued.events key payload })

private theorem cache_reloads_with_params
    {ctx before after timestamp address addressId key original raw typed}
    (loaded : market_cache.Cache.load (ledgerEnv ctx before timestamp address addressId) key = .ok original)
    (state : readPoolData ctx after (marketKey address key) =
      readPoolData ctx before (marketKey address key))
    (read : storage.read_params (ledgerEnv ctx after timestamp address addressId) key = .ok raw)
    (converted : types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from raw = .ok typed) :
    market_cache.Cache.load (ledgerEnv ctx after timestamp address addressId) key =
      .ok { original with env := ledgerEnv ctx after timestamp address addressId, params := typed } := by
  have stateSame : storage.read_state (ledgerEnv ctx after timestamp address addressId) key =
      storage.read_state (ledgerEnv ctx before timestamp address addressId) key := by
    simp only [storage.read_state, ledgerEnv, readDecoded, state]
  have clockSame : time.now_ms (ledgerEnv ctx after timestamp address addressId) =
      time.now_ms (ledgerEnv ctx before timestamp address addressId) := rfl
  simp only [market_cache.Cache.load, storage.renew_market, bind_ok,
    aeneas_pool_shim.Env.Insts.CoreCloneClone.clone] at loaded ⊢
  simp only [read, bind_ok, stateSame, clockSame]
  obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, stateRead, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, stateDecoded, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, _, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, clock, loaded⟩ := rustBindSucceeded loaded
  obtain ⟨_, keyCloned, loaded⟩ := rustBindSucceeded loaded
  rw [← Result.ok_injective loaded]
  simp [stateRead, stateDecoded, converted, clock, keyCloned]

private theorem written_params_preserve_invariants
    {ctx view : GuestLedger.StorageContext} {timestamp address addressId before after key raw env}
    (projection : MarketAccountingProjection ctx view)
    (written : Storage.putContractData ctx before .persistent (paramsKey address key)
      (marketParamsVal address raw) = .ok after)
    (validated : types.pool.MarketParamsRaw.verify raw env = .ok ())
    (codec : addressId (address raw.asset_id) = some raw.asset_id) (tracked : Key)
    (healthy : StoredSupplyInvariant view timestamp address addressId before tracked) :
    StoredSupplyInvariant view timestamp address addressId after tracked := by
  have write := Storage.put_contract_data_effect ctx before after .persistent _ _ written
  have sameValue (slot : Storage.Slot Auth.ContractId RuntimeVal)
      (outside : slot ≠ ctx.slot .persistent (paramsKey address key)) :
      Storage.valueAt after slot = Storage.valueAt before slot :=
    congrArg (Option.map Storage.Entry.value) (write.2.2 slot outside)
  have state : readPoolData view after (marketKey address tracked) =
      readPoolData view before (marketKey address tracked) := by
    apply pool_data_same_value
    rw [projection.slot]
    exact sameValue _ (Ne.symm (params_and_state_slots_distinct ctx address key tracked))
  obtain ⟨cache, load, inv, model, decimals, ceiling⟩ := healthy
  by_cases same : view.slot .persistent (paramsKey address tracked) = view.slot .persistent (paramsKey address key)
  · have access := Storage.enforce_read_of_write _ _
      (Storage.write_access_of_put_contract_data_ok ctx before after .persistent _ _ written)
    have params : readPoolData view after (paramsKey address tracked) = .ok (marketParamsVal address raw) := by
      rw [readPoolData, Storage.get_contract_data_spec, same, projection.access access, projection.slot, write.1]
      rfl
    have read : storage.read_params (ledgerEnv view after timestamp address addressId) tracked = .ok raw := by
      have decoded := decode_market_params_payload raw codec
      cases decodedRow : decodeParams addressId (marketParamsVal address raw) with
      | none => simp [decodedRow] at decoded
      | some row =>
        simp only [decodedRow, Option.map_some, Option.some.injEq] at decoded
        simp [storage.read_params, ledgerEnv, readDecoded, params, decodedRow, decoded]
    obtain ⟨typed, converted⟩ := market_params_conversion_succeeds raw
    obtain ⟨checkedModel, checkedDecimals⟩ := validated_market_params validated converted
    exact ⟨_, cache_reloads_with_params load state read converted,
      ⟨inv.shares, inv.cash, inv.si_lo, inv.si_hi, inv.bi_lo, inv.bi_hi⟩, checkedModel, checkedDecimals, ceiling⟩
  · have params : readPoolData view after (paramsKey address tracked) = readPoolData view before (paramsKey address tracked) := by
      apply pool_data_same_value
      simp only [projection.slot] at same ⊢
      exact sameValue _ same
    exact ⟨_, cache_reloads_unchanged load params state,
      ⟨inv.shares, inv.cash, inv.si_lo, inv.si_hi, inv.bi_lo, inv.bi_hi⟩, model, decimals, ceiling⟩

/-- The modeled replacement agrees with the extracted endpoint and
preserves the ledger invariant used by later Supply invocations. -/
theorem update_params_preserves_supply_invariant
    {ctx info address addressId auth before key model after view}
    (projection : MarketAccountingProjection ctx.storage view) (tracked : Key → Prop)
    (accepted : updateParamsOnLedger ctx info address addressId auth before key model = .ok ((), after))
    (covered : MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (codec : ∀ wire row, decodeParams addressId wire = some row →
      addressId (address row.asset_id) = some row.asset_id)
    (initial : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame after.store) key) ∧
    MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame after.store) ∧
    ∃ (renewed accrued : GuestLedger.State) (previous updated : types.pool.MarketParamsRaw),
      renewPoolSupplyInstance ctx before = .ok renewed ∧
      accrueMarketOnLedger ctx info address addressId renewed key false = .ok accrued ∧
      ops.market.replace_rate_model
        (ledgerEnv ctx.storage (GuestLedger.commitStorageFrame renewed.store) info.timestamp address addressId)
        key model = .ok () ∧
      ops.market.apply_rate_model previous model = .ok updated ∧
      updated.asset_id = previous.asset_id ∧ updated.asset_decimals = previous.asset_decimals ∧
      Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (ctx.storage.slot .persistent (paramsKey address key)) = some (marketParamsVal address updated) ∧
      (∀ key, readPoolData view (GuestLedger.commitStorageFrame after.store) (marketKey address key) =
        readPoolData view (GuestLedger.commitStorageFrame accrued.store) (marketKey address key)) ∧
      after.events = recordMarketParams ctx address accrued.events key (marketParamsVal address updated) ∧
      (∀ market, storedMarketDecimals view address addressId (GuestLedger.commitStorageFrame after.store) market =
        storedMarketDecimals view address addressId (GuestLedger.commitStorageFrame before.store) market) := by
  unfold updateParamsOnLedger at accepted
  obtain ⟨_, _, accepted⟩ := exceptSucceeded accepted
  obtain ⟨renewed, renewal, accepted⟩ := exceptSucceeded accepted
  obtain ⟨accrued, didAccrue, accepted⟩ := exceptSucceeded accepted
  obtain ⟨wire, read, accepted⟩ := exceptSucceeded accepted
  split at accepted
  · rename_i previous decoded
    obtain ⟨updated, applied, accepted⟩ := exceptSucceeded accepted
    obtain ⟨store, wrote, accepted⟩ := exceptSucceeded accepted
    obtain ⟨checked, verified, accepted⟩ := exceptSucceeded accepted
    cases checked
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq, true_and] at accepted
    subst after
    let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame renewed.store) info.timestamp address addressId
    have coveredRenewed := instance_renewal_preserves_params_in_view projection renewal covered
    obtain ⟨oldParams, oldRead⟩ := accrued_market_reads_params didAccrue
    have oldHealthy := instance_renewal_preserves_market_in_view projection renewal
      (initial key (coveredRenewed key oldParams (projection.read oldRead)))
    have accrual := accrued_market_matches_extraction projection didAccrue oldHealthy
    obtain ⟨_, preserve, old, synced, _, loaded, synchronized, _, _, _, _, _, retainedParams, _⟩ := accrual
    have readOld : readPoolData ctx.storage (GuestLedger.commitStorageFrame renewed.store) (paramsKey address key) =
        .ok wire := (retainedParams _ .execution key).symm.trans (exceptUnmap read)
    have oldRaw : storage.read_params env key = .ok previous.toRaw := by
      simp only [env, storage.read_params, ledgerEnv, readDecoded, readOld, decoded, bind_ok]
    have applyModel := poolResultAccepted applied
    have assetStable : updated.asset_id = previous.asset_id ∧ updated.asset_decimals = previous.asset_decimals := by
      unfold ops.market.apply_rate_model at applyModel
      rw [← Result.ok_injective applyModel]
      exact ⟨rfl, rfl⟩
    have valid : types.pool.MarketParamsRaw.verify updated env = .ok () := poolResultAccepted verified
    have readCache : market_cache.Cache.load env key = .ok old := loaded
    have syncedCache : interest.global_sync env old = .ok synced := synchronized
    have extracted : ops.market.replace_rate_model env key model = .ok () := by
      simp [ops.market.replace_rate_model, ops.renewed_market, pool_ttl_value, ops.synced_market,
        readCache, syncedCache, PoolAeneas.Proofs.commit_eq, poolResultAccepted applied, oldRaw, valid,
        storage.write_params, events.emit_market_params]
    have roundtrip : addressId (address updated.asset_id) = some updated.asset_id := by
      rw [assetStable.1]
      exact codec wire previous decoded
    have committed := Storage.put_contract_data_effect ctx.storage (GuestLedger.commitStorageFrame accrued.store)
      store .persistent (paramsKey address key) (marketParamsVal address updated) (exceptUnmap wrote)
    have originalParams (market : Key) :
        readPoolData view (GuestLedger.commitStorageFrame accrued.store) (paramsKey address market) =
          readPoolData view (GuestLedger.commitStorageFrame before.store) (paramsKey address market) := by
      rw [retainedParams _ projection market]
      apply pool_data_same_value
      rw [projection.slot]
      exact supply_instance_renewal_preserves_ordinary_values renewal rfl
    have otherParams (market : Key) (different : paramsKey address market ≠ paramsKey address key) :
        readPoolData view store (paramsKey address market) =
          readPoolData view (GuestLedger.commitStorageFrame accrued.store) (paramsKey address market) := by
      apply pool_data_same_value
      rw [projection.slot]
      exact congrArg (Option.map Storage.Entry.value) (committed.2.2 _
        (fun equal => different (congrArg Storage.Slot.key equal)))
    refine ⟨?_, ?_, renewed, accrued, previous.toRaw, updated, renewal, didAccrue, extracted,
      poolResultAccepted applied, assetStable.1, assetStable.2, ?_, ?_, rfl, ?_⟩
    · intro retained member
      rw [GuestLedger.commit_untouched_storage]
      exact written_params_preserve_invariants projection (exceptUnmap wrote) valid roundtrip retained
        (preserve retained (instance_renewal_preserves_market_in_view projection renewal (initial retained member)))
    · intro retained params readable
      by_cases same : paramsKey address retained = paramsKey address key
      · exact coveredRenewed retained oldParams (same.symm ▸ projection.read oldRead)
      · rw [GuestLedger.commit_untouched_storage, otherParams retained same,
          retainedParams _ projection retained] at readable
        exact coveredRenewed retained params readable
    · rw [GuestLedger.commit_untouched_storage]
      exact committed.1
    · intro retained
      rw [GuestLedger.commit_untouched_storage]
      apply pool_data_same_value
      rw [projection.slot]
      exact congrArg (Option.map Storage.Entry.value) (committed.2.2 _
        (Ne.symm (params_and_state_slots_distinct ctx.storage address key retained)))
    · intro market
      unfold storedMarketDecimals
      rw [GuestLedger.commit_untouched_storage, ← originalParams market]
      by_cases same : paramsKey address market = paramsKey address key
      · have visible : readPoolData view store (paramsKey address key) =
            .ok (marketParamsVal address updated) := by
          have access := Storage.enforce_read_of_write _ _
            (Storage.write_access_of_put_contract_data_ok ctx.storage _ _ _ _ _ (exceptUnmap wrote))
          rw [readPoolData, Storage.get_contract_data_spec, projection.access access, projection.slot, committed.1]
          rfl
        rw [same, visible, projection.read (exceptUnmap read)]
        change (decodeParams addressId (marketParamsVal address updated)).map _ =
          (decodeParams addressId wire).map _
        rw [decoded]
        have decodedDecimals := congrArg (Option.map types.pool.MarketParamsRaw.asset_decimals)
          (decode_market_params_payload updated roundtrip)
        simpa only [Option.map_map, Function.comp_def, aeneas_pool_shim.MarketParams.toRaw,
          Option.map_some, assetStable.2] using decodedDecimals
      · rw [otherParams market same]
  · contradiction

theorem update_params_failure_rolls_back
    {ctx info address addressId auth before key model error}
    (failed : updateParamsOnLedger ctx info address addressId auth before key model = .error error) :
    Transaction.step (fun state input => updateParamsOnLedger ctx info address addressId auth
      state input.1 input.2) before (key, model) = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- Even after the old state and new Params row have both been staged,
a rejected validator restores the entry savepoint. -/
theorem invalid_replacement_after_writes_rolls_back
    {ctx info address addressId auth before key model authorized renewed accrued wire previous updated staged error}
    (owner : authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok authorized)
    (renewal : renewPoolSupplyInstance ctx before = .ok renewed)
    (accrual : accrueMarketOnLedger ctx info address addressId renewed key false = .ok accrued)
    (read : readPoolData ctx.storage (GuestLedger.commitStorageFrame accrued.store) (paramsKey address key) =
      .ok wire)
    (decoded : decodeParams addressId wire = some previous)
    (applied : ops.market.apply_rate_model previous.toRaw model = .ok updated)
    (written : Storage.putContractData ctx.storage (GuestLedger.commitStorageFrame accrued.store)
      .persistent (paramsKey address key) (marketParamsVal address updated) = .ok staged)
    (rejected : types.pool.MarketParamsRaw.verify updated
      (ledgerEnv ctx.storage (GuestLedger.commitStorageFrame renewed.store) info.timestamp address addressId) =
        .fail error) :
    Transaction.step (fun state input => updateParamsOnLedger ctx info address addressId auth
      state input.1 input.2) before (key, model) = (.error (.accounting error), before) := by
  apply update_params_failure_rolls_back
  simp [updateParamsOnLedger, owner, renewal, accrual, read, decoded, poolResult, applied, written,
    rejected, Except.mapError, Bind.bind, Except.bind]

def publishMarketSnapshots (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (state : GuestLedger.State) (snapshots : List Snapshot) (store : GuestLedger.Store) :
    GuestLedger.State :=
  { state with
    store := GuestLedger.startStorageFrame store
    events := if snapshots.isEmpty then state.events else
      GuestEvents.record state.events ctx.contractId batchTopics
        (.vector (snapshots.map (snapshotVal address))) }

def publishSupplyBatch (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (state : GuestLedger.State) (legs : List (Mutation × Snapshot)) (store : GuestLedger.Store) :
    GuestLedger.State :=
  publishMarketSnapshots ctx address state (legs.map Prod.snd) store

/-- Public Pool entry after dispatch. The caller supplies the child frame
and SDK object table. Each leg runs against the prior leg's pending store. -/
def invokeLazyOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (auth : GuestAuth.State) (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SupplyError ((GuestObjects.Word × GuestObjects.Table) × GuestLedger.State) := do
  let values ← (readBatchArgument auth.objects wire).mapError .boundary
  let checked ← (authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth).mapError .boundary
  let renewed ← renewPoolSupplyInstance ctx before
  let (legs, store) ← scanLedgerEntries ctx info address addressId []
    (GuestLedger.commitStorageFrame renewed.store) values
  let returned ← (encodeReturn checked.objects (legs.map Prod.fst)).mapError .boundary
  return (returned, publishSupplyBatch ctx address renewed legs store)

/-- A successful owner-authorized Pool Supply preserves the full ledger
accounting even when its footprint omits other initialized markets. -/
theorem pool_supply_preserves_accounting_view
    {ctx info address addressId auth before wire returned final} (tracked : Key → Prop)
    (ran : invokeLazyOnLedger ctx info address addressId auth before wire = .ok (returned, final))
    (covered : MarketParamsCovered (marketAccountingView ctx.storage) address tracked
      (GuestLedger.commitStorageFrame before.store))
    (initial : ∀ key, tracked key → StoredSupplyInvariant (marketAccountingView ctx.storage) info.timestamp
      address addressId (GuestLedger.commitStorageFrame before.store) key) :
    (∀ key, tracked key → StoredSupplyInvariant (marketAccountingView ctx.storage) info.timestamp
      address addressId (GuestLedger.commitStorageFrame final.store) key) ∧
    MarketParamsCovered (marketAccountingView ctx.storage) address tracked
      (GuestLedger.commitStorageFrame final.store) := by
  unfold invokeLazyOnLedger at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨legs, store⟩, scanned, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, rfl⟩ := Except.ok.inj ran
  have ordinary (key : RuntimeVal) (slot : GuestExecutableStorage.refOfSlot
      ((marketAccountingView ctx.storage).slot .persistent key) = none) :
      readPoolData (marketAccountingView ctx.storage)
      (GuestLedger.commitStorageFrame renewed.store) key = readPoolData (marketAccountingView ctx.storage)
        (GuestLedger.commitStorageFrame before.store) key :=
    pool_data_same_value (supply_instance_renewal_preserves_ordinary_values renewal slot)
  have ready := fun key member => stored_supply_invariant_rebase_same_clock (initial key member)
    (ordinary (paramsKey address key) rfl) (ordinary (marketKey address key) rfl)
  obtain ⟨writes, _, _⟩ := scanned_supply_ledger_writes_and_distinct_markets scanned
  have kept := supply_ledger_writes_preserve_accounting_view tracked writes
    (covered.of_params_frame fun key => ordinary (paramsKey address key) rfl) ready
  simpa only [publishSupplyBatch, publishMarketSnapshots, GuestLedger.commit_untouched_storage] using
    And.intro kept.2.1 kept.2.2.1

theorem supply_from_ledger_commits {ctx info address addressId auth before wire values qualified renewed legs store encoded}
    (argument : readBatchArgument auth.objects wire = .ok values)
    (authorized : authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok qualified)
    (instanceRenewed : renewPoolSupplyInstance ctx before = .ok renewed)
    (scanned : scanLedgerEntries ctx info address addressId []
      (GuestLedger.commitStorageFrame renewed.store) values = .ok (legs, store))
    (encoding : encodeReturn qualified.objects (legs.map Prod.fst) = .ok encoded) :
    invokeLazyOnLedger ctx info address addressId auth before wire =
      .ok (encoded, publishSupplyBatch ctx address renewed legs store) := by
  simp [invokeLazyOnLedger, argument, authorized, instanceRenewed, scanned, encoding,
    Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]

theorem supply_pool_failure_rolls_back {ctx info address addressId auth before wire error}
    (failed : invokeLazyOnLedger ctx info address addressId auth before wire = .error error) :
    Transaction.step (invokeLazyOnLedger ctx info address addressId auth) before wire =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem repeated_supply_reads_pending_write {ctx info address addressId seen store first second tail entry staged error}
    (decoded : decodeEntry addressId first = some entry)
    (executed : stageSupplyLeg ctx info address addressId store entry = .ok staged)
    (fresh : requireNewSupplyMarket seen staged.result.2.hub_asset = .ok ())
    (rejected : scanLedgerEntries ctx info address addressId (seen ++ [staged.result.2.hub_asset])
      staged.store (second :: tail) = .error error) :
    scanLedgerEntries ctx info address addressId seen store (first :: second :: tail) = .error error := by
  rw [scanLedgerEntries]
  simp [decoded, executed, fresh, rejected, Bind.bind, Except.bind]

abbrev BorrowEntry := types.pool.PoolBorrowEntry

structure StagedBorrowLeg where
  outcome : ops.borrow.BorrowOutcome
  state : GuestLedger.State

private def borrowAccounting (env : aeneas_pool_shim.Env) (entry : BorrowEntry)
    (synced : market_cache.Cache) : Except SupplyError ops.borrow.BorrowOutcome :=
  let execution := ops.borrow.accounting env entry
  match execution.match with
  | .vis (.fail .assertionFailure) _ =>
    if entry.action.amount.val = 0 then .error (.boundary (.hostError 0 14))
    else if synced.cash.val < entry.action.amount.val then .error (.boundary (.hostError 0 112))
    else match (guards.require_liquidation_buffer env synced entry.action.amount).match with
      | .vis (.fail .assertionFailure) _ => .error (.boundary (.hostError 0 112))
      | _ => .error (.accounting .assertionFailure)
  | _ => poolResult execution

private theorem borrow_accounting_success {env entry synced outcome}
    (ran : borrowAccounting env entry synced = .ok outcome) :
    ops.borrow.accounting env entry = .ok outcome := by
  dsimp only [borrowAccounting] at ran
  split at ran
  · split at ran
    · contradiction
    · split at ran
      · contradiction
      · split at ran <;> contradiction
  · exact poolResultAccepted ran

/-- Borrow checks signs, reads the live Pool rows, and commits the exact
generated accounting cache before calling the token. -/
def stageBorrowLeg (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (before : GuestLedger.State) (entry : BorrowEntry) : Except SupplyError StagedBorrowLeg := do
  if entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0 then
    throw (.boundary (.hostError 0 14))
  let store := GuestLedger.commitStorageFrame before.store
  let (_, renewed) ← (loadSyncData ctx address addressId store entry.action.hub_asset).mapError .boundary
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  let _ ← (poolClock env).mapError .boundary
  let initial ← poolResult (market_cache.Cache.load env entry.action.hub_asset)
  let (synced, capped) ← poolResult (syncWithCeiling env initial)
  let outcome ← borrowAccounting env entry synced
  let after ← commitSupplyMarket ctx.storage address renewed outcome.cache
  return ⟨outcome, { before with
    store := GuestLedger.startStorageFrame after
    events := recordAccruedMarket ctx address before.events synced capped outcome.snapshot false }⟩

/-- The debt returned to the caller, market debt, and cash debit all
come from one extracted execution against the live ledger. -/
theorem staged_borrow_matches_accounting
    {ctx info address addressId before entry staged view}
    (projection : MarketAccountingProjection ctx.storage view)
    (ran : stageBorrowLeg ctx info address addressId before entry = .ok staged) :
    let store := GuestLedger.commitStorageFrame before.store
    (∃ params, readPoolData view store (paramsKey address entry.action.hub_asset) = .ok params) ∧
    (∀ market, readPoolData view (GuestLedger.commitStorageFrame staged.state.store)
      (paramsKey address market) = readPoolData view store (paramsKey address market)) ∧
    (StoredSupplyInvariant view info.timestamp address addressId store entry.action.hub_asset →
    let env := ledgerEnv ctx.storage store info.timestamp address addressId
    let outcome := staged.outcome
    ∃ synced minted,
      ops.synced_market env entry.action.hub_asset = .ok synced ∧
      ops.borrow.accounting env entry = .ok outcome ∧
      FixedPoint.Spec.IsCeil
        (entry.action.amount.val * 10^(27 - synced.params.asset_decimals.val) * 10^27)
        synced.borrow_index.val minted ∧
      0 < minted ∧ 0 < entry.action.amount.val ∧ outcome.mutation.actual_amount = entry.action.amount ∧
      outcome.mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val + minted ∧
      outcome.cache.borrowed.val = synced.borrowed.val + minted ∧
      outcome.cache.cash.val = synced.cash.val - outcome.mutation.actual_amount.val ∧
      outcome.snapshot = PoolAeneas.Proofs.snapOf outcome.cache ∧
      Storage.valueAt (GuestLedger.commitStorageFrame staged.state.store)
        (ctx.storage.slot .persistent (marketKey address outcome.cache.hub_asset)) =
        some (stateVal (PoolAeneas.Proofs.supplyWritePayload outcome.cache)) ∧
      ∀ tracked, StoredSupplyInvariant view info.timestamp address addressId store tracked →
        StoredSupplyInvariant view info.timestamp address addressId
          (GuestLedger.commitStorageFrame staged.state.store) tracked) := by
  dsimp only
  unfold stageBorrowLeg at ran
  split at ran
  · contradiction
  · obtain ⟨⟨data, renewed⟩, loaded, ran⟩ := exceptSucceeded ran
    obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨initial, cacheRead, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨synced, capped⟩, syncRun, ran⟩ := exceptSucceeded ran
    obtain ⟨outcome, accounted, ran⟩ := exceptSucceeded ran
    obtain ⟨final, written, ran⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at ran
    subst staged
    refine ⟨?_, ?_, ?_⟩
    · obtain ⟨params, read⟩ := load_sync_data_reads_params (exceptUnmap loaded)
      exact ⟨params, projection.read read⟩
    · intro market
      rw [GuestLedger.commit_untouched_storage]
      exact market_state_write_preserves_params_in_view
        (exceptUnmap loaded) (exceptUnmap written) projection.contract market
    intro healthyInView
    have healthy := projection.loaded (info := info) (exceptUnmap loaded) healthyInView
    let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId
    have read : market_cache.Cache.load env entry.action.hub_asset = .ok initial :=
      poolResultAccepted cacheRead
    have sync : interest.global_sync env initial = .ok synced :=
      sync_with_ceiling_projects (poolResultAccepted syncRun)
    have synchronized : ops.synced_market env entry.action.hub_asset = .ok synced := by
      simp [ops.synced_market, read, sync]
    obtain ⟨old, oldRead, inv, model, decimals, _⟩ := healthy
    have same := Result.ok_injective (oldRead.symm.trans read)
    subst old
    obtain ⟨projected, projectedOk, syncedInv, _, sameParams, _, _⟩ :=
      PoolAeneas.Proofs.spec_imp_eq_ok
        (PoolAeneas.Proofs.synced_market_spec env entry.action.hub_asset initial read inv model)
    have sameSynced := Result.ok_injective (projectedOk.symm.trans synchronized)
    subst projected
    have syncedDecimals : synced.params.asset_decimals.val ≤ 18 := by rwa [sameParams]
    have accounting : ops.borrow.accounting env entry = .ok outcome := borrow_accounting_success accounted
    obtain ⟨positive, _, _, _, minted, rounded, mintedPos, position, amount, _, _, snapshot,
      committedInv, debt, cash, _, _, ceilingGuard⟩ :=
        PoolAeneas.Proofs.borrow_accounting_spec_nofit env entry synced synchronized syncedInv
          syncedDecimals outcome accounting
    have ceiling := PoolAeneas.Proofs.ValueCeil.of_entry_guard env outcome.cache committedInv ceilingGuard
    have wrote : Storage.putContractData ctx.storage renewed .persistent
        (marketKey address outcome.cache.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload outcome.cache)) = .ok final := exceptUnmap written
    refine ⟨synced, minted, synchronized, accounting, rounded, mintedPos, positive, amount, position,
      debt, ?_, snapshot, ?_, ?_⟩
    · simpa only [amount] using cash
    · rw [GuestLedger.commit_untouched_storage]
      exact (Storage.put_contract_data_effect ctx.storage renewed final .persistent _ _ wrote).1
    · intro tracked invariant
      rw [GuestLedger.commit_untouched_storage]
      exact projection.state_write (exceptUnmap loaded) wrote committedInv ceiling tracked invariant

def payBorrow (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tokenAt : TokenRegistry) (receiver : StellarAsset.Address) (staged : StagedBorrowLeg) :
    Except SupplyError GuestLedger.State := do
  let cache := staged.outcome.cache
  let token ← (resolveSac address tokenAt ⟨cache.hub_asset.hub_id, cache.params.asset_id⟩).mapError .boundary
  let (_, transferred) ← (callSac token staged.state "transfer"
    [.contractAddress ctx.contractId, receiver.value, signed staged.outcome.mutation.actual_amount]
    StellarAsset.authorize).mapError .boundary
  return transferred

theorem borrow_pays_cash_debit
    {ctx info address addressId tokenAt receiver before entry staged transferred}
    (ran : stageBorrowLeg ctx info address addressId before entry = .ok staged)
    (paid : payBorrow ctx address tokenAt receiver staged = .ok transferred)
    (healthy : StoredSupplyInvariant ctx.storage info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) entry.action.hub_asset) :
    ∃ (synced : market_cache.Cache) (token : GuestLedger.Context) (returned : RuntimeVal),
      ops.synced_market (ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store)
        info.timestamp address addressId) entry.action.hub_asset = .ok synced ∧
      resolveSac address tokenAt ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ =
        .ok token ∧
      synced.cash.val - staged.outcome.cache.cash.val = entry.action.amount.val ∧
      callSac token staged.state "transfer"
        [.contractAddress ctx.contractId, receiver.value, .int128 .signed entry.action.amount.bv]
        StellarAsset.authorize = .ok (returned, transferred) := by
  obtain ⟨synced, _, synchronized, _, _, _, _, amount, _, _, cash, _, _, _⟩ :=
    (staged_borrow_matches_accounting .execution ran).2.2 healthy
  unfold payBorrow at paid
  obtain ⟨token, resolved, paid⟩ := exceptSucceeded paid
  obtain ⟨⟨returned, next⟩, moved, paid⟩ := exceptSucceeded paid
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at paid
  subst next
  refine ⟨synced, token, returned, synchronized, exceptUnmap resolved, ?_, ?_⟩
  · rw [amount] at cash
    omega
  · simpa only [amount, signedPayload] using exceptUnmap moved

/-- The accounting values that both Supply and Borrow read. -/
def PoolRowsPreserved (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (before after : GuestLedger.State) : Prop :=
  ∀ key,
    readPoolData ctx (GuestLedger.commitStorageFrame after.store) (paramsKey address key) =
      readPoolData ctx (GuestLedger.commitStorageFrame before.store) (paramsKey address key) ∧
    readPoolData ctx (GuestLedger.commitStorageFrame after.store) (marketKey address key) =
      readPoolData ctx (GuestLedger.commitStorageFrame before.store) (marketKey address key)

theorem PoolRowsPreserved.in_execution_frame
    {ctx address before after}
    (preserved : PoolRowsPreserved (marketAccountingView ctx) address before after) :
    PoolRowsPreserved ctx address before after := by
  have project (key : RuntimeVal) (same : readPoolData (marketAccountingView ctx)
        (GuestLedger.commitStorageFrame after.store) key = readPoolData (marketAccountingView ctx)
          (GuestLedger.commitStorageFrame before.store) key) :
      readPoolData ctx (GuestLedger.commitStorageFrame after.store) key =
        readPoolData ctx (GuestLedger.commitStorageFrame before.store) key := by
    cases access : Storage.enforce ctx (ctx.slot .persistent key) .readOnly with
    | error error =>
      unfold readPoolData
      rw [Storage.get_contract_data_spec, Storage.get_contract_data_spec, access]
    | ok granted =>
      cases granted
      have reads (store : GuestLedger.Store) : readPoolData ctx store key =
          readPoolData (marketAccountingView ctx) store key :=
        read_pool_data_same_access rfl (access.trans (market_accounting_access ctx key).symm)
      rw [reads, reads]
      exact same
  intro key
  exact ⟨project _ (preserved key).1, project _ (preserved key).2⟩

/-- The oracle and its providers leave market accounting rows intact on
successful calls along the supported price route. -/
def LinkedCallPreservesPoolRows (ctx : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (call : GuestCall.Request → GuestLedger.State → Except SorobanLean.Wasm.Trap
      (RuntimeVal × GuestLedger.State)) : Prop :=
  ∀ request before value after, (request.functionName = "prices" ∨ request.functionName = "resolution" ∨
    request.functionName = "lastprice") →
    call request before = .ok (value, after) → PoolRowsPreserved ctx address before after

theorem except_foldlM_preserves {step : σ → α → Except ε σ} {relation : σ → σ → Prop}
    (refl : ∀ s, relation s s)
    (trans : ∀ {s t u}, relation s t → relation t u → relation s u)
    (localStep : ∀ {s item t}, step s item = .ok t → relation s t)
    {items : List α} {before after : σ} (ran : items.foldlM step before = .ok after) :
    relation before after := by
  induction items generalizing before with
  | nil =>
    simp [List.foldlM, Pure.pure, Except.pure] at ran
    subst before
    exact refl _
  | cons item rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨middle, entry, tail⟩ := exceptSucceeded ran
    exact trans (localStep entry) (ih tail)

theorem PoolRowsPreserved.ofOrdinaryValues
    {ctx : GuestLedger.StorageContext} {address} {before after : GuestLedger.State}
    (same : ∀ slot, slot.contract = ctx.currentContract →
      GuestExecutableStorage.refOfSlot slot = none →
      Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
        Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot) :
    PoolRowsPreserved ctx address before after := by
  intro key
  exact ⟨pool_data_same_value (same (ctx.slot .persistent (paramsKey address key)) rfl rfl),
    pool_data_same_value (same (ctx.slot .persistent (marketKey address key)) rfl rfl)⟩

theorem scan_bulk_indexes_preserves_values
    {ctx address addressId env now values before indexes after}
    (ran : scanBulkIndexes ctx address addressId env now values before = .ok (indexes, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  induction values generalizing before indexes after with
  | nil =>
    cases ran
    exact fun _ => rfl
  | cons value rest ih =>
    rw [scanBulkIndexes] at ran
    split at ran
    · obtain ⟨⟨sync, renewed⟩, loaded, ran⟩ := exceptSucceeded ran
      dsimp only at ran
      split at ran
      · simp only [Pure.pure, Except.pure, Bind.bind, Except.bind] at ran
        cases scanned : scanBulkIndexes ctx address addressId env now rest renewed with
        | error error => simp [scanned] at ran
        | ok pair =>
          obtain ⟨later, final⟩ := pair
          simp [scanned] at ran
          rw [← ran.2]
          exact fun slot => (ih scanned slot).trans (load_sync_data_preserves_values loaded slot)
      all_goals contradiction
    · contradiction

theorem bulk_indexes_preserve_nonce
    (ran : invokeBulkIndexes ctx info address addressId before args = .ok (ret, after))
    (slot : Storage.Slot Unit AuthNonce.Key) : signedNonceAt after slot = signedNonceAt before slot := by
  unfold invokeBulkIndexes at ran
  split at ran
  · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨_, _⟩, _, done⟩ := exceptSucceeded ran
    cases done
    rfl
  · contradiction

theorem bulk_indexes_preserve_values {ctx info address addressId before args ret after}
    (ran : invokeBulkIndexes ctx info address addressId before args = .ok (ret, after)) :
    ∀ slot, Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  unfold invokeBulkIndexes at ran
  split at ran
  · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨indexes, store⟩, scanned, done⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2]
    intro slot
    rw [GuestLedger.commit_untouched_storage]
    exact scan_bulk_indexes_preserves_values scanned slot
  · contradiction

theorem bulk_indexes_preserve_pool_rows {ctx info address addressId before args ret after}
    (ran : invokeBulkIndexes ctx info address addressId before args = .ok (ret, after)) :
    PoolRowsPreserved ctx.storage address before after :=
  PoolRowsPreserved.ofOrdinaryValues (fun slot _ _ => bulk_indexes_preserve_values ran slot)

theorem PoolRowsPreserved.trans {ctx address before middle after}
    (first : PoolRowsPreserved ctx address before middle)
    (second : PoolRowsPreserved ctx address middle after) :
    PoolRowsPreserved ctx address before after :=
  fun key => ⟨(second key).1.trans (first key).1, (second key).2.trans (first key).2⟩

theorem stored_supply_invariant_of_same_reads {ctx timestamp address addressId before after key}
    (params : readPoolData ctx after (paramsKey address key) = readPoolData ctx before (paramsKey address key))
    (state : readPoolData ctx after (marketKey address key) = readPoolData ctx before (marketKey address key))
    (healthy : StoredSupplyInvariant ctx timestamp address addressId before key) :
    StoredSupplyInvariant ctx timestamp address addressId after key := by
  obtain ⟨cache, load, inv, model, decimals, ceiling⟩ := healthy
  exact ⟨_, cache_reloads_unchanged load params state,
    ⟨inv.shares, inv.cash, inv.si_lo, inv.si_hi, inv.bi_lo, inv.bi_hi⟩, model, decimals, ceiling⟩

theorem PoolRowsPreserved.invariant {ctx timestamp address addressId before after key}
    (same : PoolRowsPreserved ctx address before after)
    (healthy : StoredSupplyInvariant ctx timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    StoredSupplyInvariant ctx timestamp address addressId (GuestLedger.commitStorageFrame after.store) key :=
  stored_supply_invariant_of_same_reads (same key).1 (same key).2 healthy

private theorem pool_rows_of_sac_slot_frame {ctx token : GuestLedger.StorageContext} {address}
    {before after : GuestLedger.State}
    (frame : ∀ slot, (∀ owner, slot ≠ token.slot .persistent (SacContractBalance.key owner)) →
      after.store slot = before.store slot) :
    PoolRowsPreserved ctx address before after := by
  intro key
  have unchanged (dataKey : RuntimeVal) (outside : ∀ owner, (ctx.slot .persistent dataKey) ≠
      token.slot .persistent (SacContractBalance.key owner)) :
      readPoolData ctx (GuestLedger.commitStorageFrame after.store) dataKey =
        readPoolData ctx (GuestLedger.commitStorageFrame before.store) dataKey := by
    apply pool_data_same_value
    simp only [GuestLedger.commitStorageFrame, Storage.valueAt, frame _ outside]
  constructor
  · apply unchanged
    intro owner equal
    have same := congrArg Storage.Slot.key equal
    simp [Storage.Context.slot, paramsKey, poolMarketKey, SacContractBalance.key, field] at same
  · apply unchanged
    intro owner equal
    have same := congrArg Storage.Slot.key equal
    simp [Storage.Context.slot, marketKey, poolMarketKey, SacContractBalance.key, field] at same

/-- Authorization may update trackers and nonces. This property restricts
the callback's effects on contract-data storage. -/
def AuthorizationPreservesStorage (check : StellarAsset.Authorize) : Prop :=
  ∀ before who after, check before who = .ok after → after.store = before.store

private theorem sac_transfer_reaches_linked_token
    {token before check value after} {sender receiver : StellarAsset.Address} {quantity : I128}
    (moved : callSac token before "transfer"
      [sender.value, receiver.value, .int128 .signed quantity.bv] check = .ok (value, after))
    : ∃ paid,
      StellarAsset.transfer token
        (pushAuthFrame before ⟨token.contractId, "transfer", [sender.value, receiver.value, .int128 .signed quantity.bv]⟩)
        sender receiver none quantity.val check = .ok paid ∧
      after = popSignedFrame { paid with auth := paid.auth.popFrame } := by
  unfold callSac at moved
  obtain ⟨⟨result, paid⟩, invoked, closed⟩ := exceptSucceeded moved
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at closed
  obtain ⟨rfl, rfl⟩ := closed
  rw [StellarAsset.transfer_result] at invoked
  have executed : StellarAsset.transfer token
      (pushAuthFrame before ⟨token.contractId, "transfer", [sender.value, receiver.value, .int128 .signed quantity.bv]⟩)
      sender receiver none quantity.val check = .ok paid := by
    cases sender <;> cases receiver <;>
      simp only [StellarAsset.Address.value, StellarAsset.address,
        StellarAsset.recipient, StellarAsset.amount, Except.map, Bind.bind, Except.bind,
        IScalar.bv_toInt_eq] at invoked ⊢
    all_goals
      split at invoked
      · contradiction
      · rename_i next executed
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at invoked
        obtain ⟨_, rfl⟩ := invoked
        exact executed
  exact ⟨paid, executed, rfl⟩

theorem sac_transfer_preserves_pool_rows
    {ctx address token before check value after} {sender receiver : StellarAsset.Address} {quantity : I128}
    (moved : callSac token before "transfer"
      [sender.value, receiver.value, .int128 .signed quantity.bv] check = .ok (value, after))
    (authFrame : AuthorizationPreservesStorage check) : PoolRowsPreserved ctx address before after := by
  obtain ⟨_, executed, rfl⟩ := sac_transfer_reaches_linked_token moved
  apply pool_rows_of_sac_slot_frame (token := token.storage)
  intro slot outside
  exact StellarAsset.transfer_preserves_other_slots_of_authorize executed slot outside fun checked accepted => by
    exact congrFun (authFrame _ _ _ accepted) slot


def AuthorizationPreservesPresentNonce (check : StellarAsset.Authorize) : Prop :=
  ∀ before caller after slot entry,
    check before caller = .ok after → signedNonceAt before slot = some entry →
    signedNonceAt after slot = some entry

theorem sac_transfer_preserves_present_nonce
    {token before check value after} {sender receiver : StellarAsset.Address} {quantity : I128}
    (moved : callSac token before "transfer"
      [sender.value, receiver.value, .int128 .signed quantity.bv] check = .ok (value, after))
    (authFrame : AuthorizationPreservesPresentNonce check)
    (present : signedNonceAt before slot = some entry) : signedNonceAt after slot = some entry := by
  obtain ⟨paid, executed, rfl⟩ := sac_transfer_reaches_linked_token moved
  obtain ⟨checked, authorized, unchanged⟩ := StellarAsset.transfer_signed_authorization executed
  have framed := authFrame _ _ _ _ _ authorized (by simpa only [signed_nonce_after_push] using present)
  rw [signed_nonce_after_pop]
  change signedNonceAt paid slot = some entry
  simpa only [signedNonceAt, unchanged] using framed

theorem sac_balance_preserves_nonce {token before check value after} {who : StellarAsset.Address}
    (read : callSac token before "balance" [who.value] check = .ok (value, after)) :
    signedNonceAt after slot = signedNonceAt before slot := by
  unfold callSac at read
  obtain ⟨⟨_, next⟩, invoked, done⟩ := exceptSucceeded read
  cases done
  rw [signed_nonce_after_pop]
  have unchanged := StellarAsset.balance_call_preserves_signed_authorization who invoked
  change signedNonceAt next slot = signedNonceAt before slot
  unfold signedNonceAt
  rw [unchanged]
  exact signed_nonce_after_push _ _ slot

theorem sac_balance_preserves_pool_rows {ctx address token before check value after} {who : StellarAsset.Address}
    (read : callSac token before "balance" [who.value] check = .ok (value, after)) :
    PoolRowsPreserved ctx address before after := by
  unfold callSac at read
  obtain ⟨⟨result, next⟩, invoked, closed⟩ := exceptSucceeded read
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at closed
  obtain ⟨rfl, rfl⟩ := closed
  apply pool_rows_of_sac_slot_frame (token := token.storage)
  intro slot outside
  exact StellarAsset.balance_call_preserves_other_slots who invoked slot outside

theorem borrow_payment_preserves_market_rows
    {ctx : GuestLedger.Context} {address tokenAt receiver staged paid view}
    (moved : payBorrow ctx address tokenAt receiver staged = .ok paid) :
    PoolRowsPreserved view address staged.state paid := by
  unfold payBorrow at moved
  obtain ⟨token, _, moved⟩ := exceptSucceeded moved
  obtain ⟨⟨value, final⟩, transferCall, returned⟩ := exceptSucceeded moved
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at returned
  subst paid
  have sent : callSac token staged.state "transfer"
      [(StellarAsset.Address.contract ctx.contractId).value, receiver.value,
        .int128 .signed staged.outcome.mutation.actual_amount.bv] StellarAsset.authorize = .ok (value, final) := by
    simpa only [signedPayload, StellarAsset.Address.value] using exceptUnmap transferCall
  exact sac_transfer_preserves_pool_rows (ctx := view) (address := address) sent
    (fun _ _ _ => StellarAsset.authorize_preserves_store)

/-- Borrow's SDK map has the same single `action` field as Supply. Token
payment precedes duplicate-market rejection, as in the production batch. -/
def scanBorrowLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tokenAt : TokenRegistry) (receiver : StellarAsset.Address) :
    List Key → GuestLedger.State → List RuntimeVal → Except SupplyError (List (Mutation × Snapshot) × GuestLedger.State)
  | _, state, [] => .ok ([], state)
  | seen, state, value :: more => do
    let some entry := decodeEntry addressId value | throw (.boundary .typeMismatch)
    let staged ← stageBorrowLeg ctx info address addressId state ⟨entry.action⟩
    let transferred ← payBorrow ctx address tokenAt receiver staged
    let key := staged.outcome.snapshot.hub_asset
    requireNewSupplyMarket seen key
    let (tail, after) ← scanBorrowLedger ctx info address addressId tokenAt receiver (seen ++ [key]) transferred more
    return ((staged.outcome.mutation, staged.outcome.snapshot) :: tail, after)

private def invokeOwnerMutationBatch (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (scan : GuestLedger.State → List RuntimeVal → Except SupplyError (List (Mutation × Snapshot) × GuestLedger.State))
    (auth : GuestAuth.State) (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SupplyError ((GuestObjects.Word × GuestObjects.Table) × GuestLedger.State) := do
  let values ← (readBatchArgument auth.objects wire).mapError .boundary
  let checked ← (authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth).mapError .boundary
  let renewed ← renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects }
  let (legs, after) ← scan renewed values
  let encoded ← (encodeReturn after.objects (legs.map Prod.fst)).mapError .boundary
  return (encoded, publishSupplyBatch ctx address { after with objects := encoded.2 }
    legs (GuestLedger.commitStorageFrame after.store))

def invokeBorrowOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tokenAt : TokenRegistry) (receiver : StellarAsset.Address) (auth : GuestAuth.State)
    (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SupplyError ((GuestObjects.Word × GuestObjects.Table) × GuestLedger.State) :=
  invokeOwnerMutationBatch ctx address (scanBorrowLedger ctx info address addressId tokenAt receiver []) auth before wire

/-- The modeled execution witnesses for the ordered Borrow results. -/
inductive BorrowLedgerSteps (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tokenAt : TokenRegistry) (receiver : StellarAsset.Address) :
    GuestLedger.State → List RuntimeVal → List (Mutation × Snapshot) → GuestLedger.State → Prop
  | nil (state) : BorrowLedgerSteps ctx info address addressId tokenAt receiver state [] [] state
  | cons {before value values entry staged paid legs final}
      (decoded : decodeEntry addressId value = some entry)
      (accounted : stageBorrowLeg ctx info address addressId before ⟨entry.action⟩ = .ok staged)
      (sent : payBorrow ctx address tokenAt receiver staged = .ok paid)
      (tail : BorrowLedgerSteps ctx info address addressId tokenAt receiver paid values legs final) :
      BorrowLedgerSteps ctx info address addressId tokenAt receiver before (value :: values)
        ((staged.outcome.mutation, staged.outcome.snapshot) :: legs) final

private theorem borrow_scan_steps {ctx info address addressId tokenAt receiver seen before values legs after}
    (ran : scanBorrowLedger ctx info address addressId tokenAt receiver seen before values = .ok (legs, after)) :
    BorrowLedgerSteps ctx info address addressId tokenAt receiver before values legs after := by
  induction values generalizing seen before legs after with
  | nil =>
    simp [scanBorrowLedger] at ran
    obtain ⟨rfl, rfl⟩ := ran
    exact .nil _
  | cons value more ih =>
    rw [scanBorrowLedger] at ran
    split at ran
    · rename_i entry decoded
      obtain ⟨staged, accounted, ran⟩ := exceptSucceeded ran
      obtain ⟨paid, sent, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨tail, final⟩, scanned, ran⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨rfl, rfl⟩ := ran
      exact .cons decoded accounted sent (ih scanned)
    · contradiction

/-- A successful owner-authorized Borrow stages the accounting and token
effects in order and returns precisely the mutations recorded by the batch. -/
theorem borrow_commits_paid_mutations
    {ctx info address addressId tokenAt receiver auth before wire returned final}
    (ran : invokeBorrowOnLedger ctx info address addressId tokenAt receiver auth before wire =
      .ok (returned, final)) :
    ∃ values checked renewed legs after,
      readBatchArgument auth.objects wire = .ok values ∧
      authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked ∧
      renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } = .ok renewed ∧
      BorrowLedgerSteps ctx info address addressId tokenAt receiver renewed values legs after ∧
      encodeReturn after.objects (legs.map Prod.fst) = .ok returned ∧
      final = publishSupplyBatch ctx address { after with objects := returned.2 }
        legs (GuestLedger.commitStorageFrame after.store) := by
  unfold invokeBorrowOnLedger invokeOwnerMutationBatch at ran
  obtain ⟨values, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, owner, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨legs, after⟩, scanned, ran⟩ := exceptSucceeded ran
  obtain ⟨encoded, encodedOk, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  exact ⟨values, checked, renewed, legs, after, exceptUnmap decoded, exceptUnmap owner, renewal,
    borrow_scan_steps scanned, exceptUnmap encodedOk, rfl⟩

/-- Every successful Borrow batch preserves all tracked markets,
including the token call between consecutive Pool writes. -/
theorem borrow_preserves_supply_invariants
    {ctx info address addressId tokenAt receiver auth before wire returned final view} (projection : MarketAccountingProjection ctx.storage view) (tracked : Key → Prop)
    (ran : invokeBorrowOnLedger ctx info address addressId tokenAt receiver auth before wire =
      .ok (returned, final))
    (covered : MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (initial : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame final.store) key) ∧
    MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame final.store) ∧
    MarketParamsUnchanged view address (GuestLedger.commitStorageFrame before.store)
      (GuestLedger.commitStorageFrame final.store) := by
  obtain ⟨_, _, renewed, _, _, decoded, _, renewal, trace, encoded, rfl⟩ := borrow_commits_paid_mutations ran
  simp only [publishSupplyBatch, publishMarketSnapshots, GuestLedger.commit_untouched_storage]
  have ready := fun market included => instance_renewal_preserves_market_in_view projection renewal (initial market included)
  have readable := instance_renewal_preserves_params_in_view projection renewal covered
  have kept := instance_renewal_keeps_market_params (address := address) projection renewal
  clear ran covered initial renewal decoded encoded
  induction trace with
  | nil => exact ⟨ready, readable, kept⟩
  | @cons next value values entry staged paid legs final decoded accounted sent _ ih =>
    obtain ⟨⟨params, read⟩, stagedParams, accounting⟩ := staged_borrow_matches_accounting projection accounted
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, preserved⟩ :=
      accounting (ready entry.action.hub_asset (readable _ params read))
    have payment := borrow_payment_preserves_market_rows (view := view) sent
    exact ih
      (fun key member => payment.invariant (preserved key (ready key member)))
      ((readable.of_params_frame stagedParams).of_params_frame (fun key => (payment key).1))
      (fun key => (payment key).1.trans ((stagedParams key).trans (kept key)))

theorem borrow_failure_restores_ledger {ctx info address addressId tokenAt receiver auth before wire error}
    (failed : invokeBorrowOnLedger ctx info address addressId tokenAt receiver auth before wire = .error error) :
    Transaction.step (invokeBorrowOnLedger ctx info address addressId tokenAt receiver auth) before wire =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- A token rejection happens after the accounting write. It wins over
later SDK decoding and restores the Pool and token savepoint. -/
theorem borrow_token_rejection_after_write
    {ctx info address addressId tokenAt receiver auth before wire value more checked renewed entry staged error}
    (argument : readBatchArgument auth.objects wire = .ok (value :: more))
    (owner : authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked)
    (renewal : renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } =
      .ok renewed)
    (decoded : decodeEntry addressId value = some entry)
    (accounted : stageBorrowLeg ctx info address addressId renewed ⟨entry.action⟩ = .ok staged)
    (rejected : payBorrow ctx address tokenAt receiver staged = .error error) :
    Transaction.step (invokeBorrowOnLedger ctx info address addressId tokenAt receiver auth) before wire =
      (.error error, before) := by
  have scanned : scanBorrowLedger ctx info address addressId tokenAt receiver [] renewed (value :: more) =
      .error error := by
    rw [scanBorrowLedger]
    simp [decoded, accounted, rejected, Bind.bind, Except.bind]
  apply borrow_failure_restores_ledger
  simp [invokeBorrowOnLedger, invokeOwnerMutationBatch, argument, owner, renewal, scanned, Except.mapError, Bind.bind, Except.bind]

def withdrawEntryVal (address : Nat → RuntimeVal) (entry : types.pool.PoolWithdrawEntry) : RuntimeVal :=
  .map [field "action" (actionVal address entry.action), field "protocol_fee" (signed entry.protocol_fee)]

def decodeWithdrawEntry (addressId : RuntimeVal → Option Nat) : RuntimeVal → Option types.pool.PoolWithdrawEntry
  | .map [(actionField, action), (feeField, .int128 .signed fee)] => do
    if actionField == .symbol "action".toUTF8 && feeField == .symbol "protocol_fee".toUTF8 then
      return ⟨← decodeAction addressId action, ⟨fee⟩⟩
    else none
  | _ => none

theorem decode_canonical_withdraw_entry (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (entry : types.pool.PoolWithdrawEntry)
    (identity : addressId (address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset) :
    decodeWithdrawEntry addressId (withdrawEntryVal address entry) = some entry := by
  cases entry
  simp [decodeWithdrawEntry, withdrawEntryVal, field,
    decode_canonical_action _ _ _ identity, signedPayload]

structure StagedWithdrawLeg where
  outcome : ops.withdraw.WithdrawOutcome
  state : GuestLedger.State

/-- Load ledger market rows, run the extracted withdrawal accounting and
commit the gross mutation's market state before the net token transfer. -/
def stageWithdrawLeg (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (liquidation : Bool) (before : GuestLedger.State) (entry : types.pool.PoolWithdrawEntry) :
    Except SupplyError StagedWithdrawLeg := do
  if entry.protocol_fee.val < 0 ∨ entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0 then
    throw (.boundary (.hostError 0 14))
  let store := GuestLedger.commitStorageFrame before.store
  let (_, renewed) ← (loadSyncData ctx address addressId store entry.action.hub_asset).mapError .boundary
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  let _ ← (poolClock env).mapError .boundary
  let initial ← poolResult (market_cache.Cache.load env entry.action.hub_asset)
  let (synced, capped) ← poolResult (syncWithCeiling env initial)
  let outcome ← poolResult (ops.withdraw.accounting env liquidation entry)
  let after ← commitSupplyMarket ctx.storage address renewed outcome.cache
  return ⟨outcome, { before with
    store := GuestLedger.startStorageFrame after
    events := recordAccruedMarket ctx address before.events synced capped outcome.snapshot false }⟩

def WithdrawPayoutBacked (entry : types.pool.PoolWithdrawEntry) (outcome : ops.withdraw.WithdrawOutcome) : Prop :=
  let mutation := outcome.mutation
  0 ≤ mutation.position.scaled_amount.val ∧
  mutation.position.scaled_amount.val ≤ entry.action.position.scaled_amount.val ∧
  outcome.net_transfer.val * PoolAeneas.Proofs.tokenBaseUnitNumerator mutation.asset_decimals.val ≤
    (entry.action.position.scaled_amount.val - mutation.position.scaled_amount.val) *
      mutation.market_index.supply_index.val

theorem staged_withdraw_matches_accounting
    {ctx info address addressId liquidation before entry staged view}
    (projection : MarketAccountingProjection ctx.storage view)
    (ran : stageWithdrawLeg ctx info address addressId liquidation before entry = .ok staged) :
    let store := GuestLedger.commitStorageFrame before.store
    (∃ params, readPoolData view store (paramsKey address entry.action.hub_asset) = .ok params) ∧
    (∀ market, readPoolData view (GuestLedger.commitStorageFrame staged.state.store)
      (paramsKey address market) = readPoolData view store (paramsKey address market)) ∧
    (StoredSupplyInvariant view info.timestamp address addressId store entry.action.hub_asset →
    let env := ledgerEnv ctx.storage store info.timestamp address addressId
    let outcome := staged.outcome
    ∃ synced capped,
      ops.synced_market env entry.action.hub_asset = .ok synced ∧
      ops.withdraw.accounting env liquidation entry = .ok outcome ∧
      PoolAeneas.Proofs.WithdrawSourceSpec liquidation entry synced outcome ∧
      WithdrawPayoutBacked entry outcome ∧
      PoolAeneas.Proofs.supplierBackingNumerator synced ≤
        PoolAeneas.Proofs.supplierBackingNumerator outcome.cache ∧
      staged.state.events = recordAccruedMarket ctx address before.events synced capped outcome.snapshot false ∧
      Storage.valueAt (GuestLedger.commitStorageFrame staged.state.store)
        (ctx.storage.slot .persistent (marketKey address outcome.cache.hub_asset)) =
        some (stateVal (PoolAeneas.Proofs.supplyWritePayload outcome.cache)) ∧
      ∀ tracked, StoredSupplyInvariant view info.timestamp address addressId store tracked →
        StoredSupplyInvariant view info.timestamp address addressId
          (GuestLedger.commitStorageFrame staged.state.store) tracked) := by
  dsimp only
  unfold stageWithdrawLeg at ran
  split at ran
  · contradiction
  · obtain ⟨⟨_, renewed⟩, loaded, ran⟩ := exceptSucceeded ran
    obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨initial, cacheRead, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨synced, capped⟩, syncRun, ran⟩ := exceptSucceeded ran
    obtain ⟨outcome, accounted, ran⟩ := exceptSucceeded ran
    obtain ⟨final, written, ran⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at ran
    subst staged
    refine ⟨?_, ?_, ?_⟩
    · obtain ⟨params, read⟩ := load_sync_data_reads_params (exceptUnmap loaded)
      exact ⟨params, projection.read read⟩
    · intro market
      rw [GuestLedger.commit_untouched_storage]
      exact market_state_write_preserves_params_in_view
        (exceptUnmap loaded) (exceptUnmap written) projection.contract market
    intro healthyInView
    have healthy := projection.loaded (info := info) (exceptUnmap loaded) healthyInView
    let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId
    have read : market_cache.Cache.load env entry.action.hub_asset = .ok initial := poolResultAccepted cacheRead
    have sync : interest.global_sync env initial = .ok synced :=
      sync_with_ceiling_projects (poolResultAccepted syncRun)
    have synchronized : ops.synced_market env entry.action.hub_asset = .ok synced := by
      simp [ops.synced_market, read, sync]
    obtain ⟨old, oldRead, inv, model, _, oldCeiling⟩ := healthy
    have same := Result.ok_injective (oldRead.symm.trans read)
    subst old
    obtain ⟨projected, projectedOk, syncedInv, _, sameParams, _, _⟩ :=
      PoolAeneas.Proofs.spec_imp_eq_ok
        (PoolAeneas.Proofs.synced_market_spec env entry.action.hub_asset initial read inv model)
    have sameSynced := Result.ok_injective (projectedOk.symm.trans synchronized)
    subst projected
    have syncedDecimals : synced.params.asset_decimals.val ≤ 18 := by rwa [sameParams]
    obtain ⟨bounded, value, syncedCeiling⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
      (PoolAeneas.Proofs.global_sync_keeps_ceiling env initial
        (PoolAeneas.Proofs.AccrualDomain.of_poolInv inv model) oldCeiling)
    have sameBounded := Result.ok_injective (value.symm.trans sync)
    subst bounded
    have accounting : ops.withdraw.accounting env liquidation entry = .ok outcome := poolResultAccepted accounted
    have spec := PoolAeneas.Proofs.withdraw_source_spec env liquidation entry synced synchronized syncedInv
      syncedDecimals outcome accounting
    have payout := PoolAeneas.Proofs.withdraw_payout_bounded_by_share_burn env liquidation entry synced synchronized
      syncedInv syncedDecimals outcome accounting
    have reports := spec
    unfold PoolAeneas.Proofs.WithdrawSourceSpec at reports
    obtain ⟨_, _, _, _, _, remaining, within, _, _, _, _, _, _, _, _, index, decimals, _⟩ := reports
    have backedPayout : WithdrawPayoutBacked entry outcome := by
      unfold WithdrawPayoutBacked
      dsimp only
      rw [index, decimals]
      exact ⟨remaining, within, payout⟩
    have backing := PoolAeneas.Proofs.withdraw_preserves_supplier_backing env liquidation entry synced
      synchronized syncedInv syncedDecimals outcome accounting
    have outcomeInvariant := PoolAeneas.Proofs.withdraw_poolInv_nofit env liquidation entry synced
      synchronized syncedInv syncedDecimals outcome accounting
    have ceiling := PoolAeneas.Proofs.withdraw_keeps_ceiling env liquidation entry synced synchronized syncedInv
      syncedDecimals (PoolAeneas.Proofs.withdraw_fit_of_ok env liquidation entry synced synchronized outcome accounting)
      syncedCeiling outcome accounting
    have wrote : Storage.putContractData ctx.storage renewed .persistent
        (marketKey address outcome.cache.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload outcome.cache)) = .ok final := exceptUnmap written
    refine ⟨synced, capped, synchronized, accounting, spec, backedPayout, backing.2.2.2, rfl, ?_, ?_⟩
    · rw [GuestLedger.commit_untouched_storage]
      exact (Storage.put_contract_data_effect ctx.storage renewed final .persistent _ _ wrote).1
    · intro tracked invariant
      rw [GuestLedger.commit_untouched_storage]
      exact projection.state_write (exceptUnmap loaded) wrote outcomeInvariant ceiling tracked invariant

private def withdrawTransfer (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tokenAt : TokenRegistry) (receiver : StellarAsset.Address) (staged : StagedWithdrawLeg) :
    Except SorobanLean.Wasm.Trap (RuntimeVal × GuestLedger.State) := do
  let cache := staged.outcome.cache
  let token ← resolveSac address tokenAt ⟨cache.hub_asset.hub_id, cache.params.asset_id⟩
  callSac token staged.state "transfer"
    [.contractAddress ctx.contractId, receiver.value, signed staged.outcome.net_transfer] StellarAsset.authorize

def withdrawNeedsZeroTransfer (entry : types.pool.PoolWithdrawEntry) (staged : StagedWithdrawLeg) : Prop :=
  (0 < entry.action.position.scaled_amount.val ∨ entry.action.amount.val = 2^127 - 1) ∧
    staged.outcome.mutation.position.scaled_amount.val = 0

private instance (entry : types.pool.PoolWithdrawEntry) (staged : StagedWithdrawLeg) :
    Decidable (withdrawNeedsZeroTransfer entry staged) := by
  unfold withdrawNeedsZeroTransfer
  infer_instance

/-- A zero close attempts the footprint-only child call and catches recoverable
child failures. Other zero payouts skip the token, and nonzero payouts propagate failure. -/
def payWithdraw (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tokenAt : TokenRegistry) (receiver : StellarAsset.Address) (entry : types.pool.PoolWithdrawEntry)
    (staged : StagedWithdrawLeg) : Except SupplyError GuestLedger.State :=
  if staged.outcome.net_transfer.val = 0 then
    if withdrawNeedsZeroTransfer entry staged then
      match withdrawTransfer ctx address tokenAt receiver staged with
      | .ok (_, after) => .ok after
      | .error error => if (GuestCall.recoveryCode error).isSome then .ok staged.state else .error (.boundary error)
    else .ok staged.state
  else (withdrawTransfer ctx address tokenAt receiver staged).map Prod.snd |>.mapError .boundary

def scanWithdrawLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tokenAt : TokenRegistry) (receiver : StellarAsset.Address) (liquidation : Bool) :
    List Key → GuestLedger.State → List RuntimeVal → Except SupplyError (List (Mutation × Snapshot) × GuestLedger.State)
  | _, state, [] => .ok ([], state)
  | seen, state, value :: more => do
    let some entry := decodeWithdrawEntry addressId value | throw (.boundary .typeMismatch)
    let staged ← stageWithdrawLeg ctx info address addressId liquidation state entry
    let paid ← payWithdraw ctx address tokenAt receiver entry staged
    let key := staged.outcome.snapshot.hub_asset
    requireNewSupplyMarket seen key
    let (tail, after) ← scanWithdrawLedger ctx info address addressId tokenAt receiver liquidation
      (seen ++ [key]) paid more
    return ((staged.outcome.mutation, staged.outcome.snapshot) :: tail, after)

def invokeWithdrawOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) (tokenAt : TokenRegistry)
    (receiver : StellarAsset.Address) (liquidation : Bool) (auth : GuestAuth.State)
    (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SupplyError ((GuestObjects.Word × GuestObjects.Table) × GuestLedger.State) :=
  invokeOwnerMutationBatch ctx address (scanWithdrawLedger ctx info address addressId tokenAt receiver liquidation [])
    auth before wire

private theorem withdraw_scan_length {ctx info address addressId tokenAt receiver liquidation seen before values legs after}
    (ran : scanWithdrawLedger ctx info address addressId tokenAt receiver liquidation seen before values =
      .ok (legs, after)) : legs.length = values.length := by
  induction values generalizing seen before legs after with
  | nil => simp_all [scanWithdrawLedger]
  | cons value more ih =>
    rw [scanWithdrawLedger] at ran
    split at ran
    · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨tail, final⟩, scanned, ran⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨rfl, rfl⟩ := ran
      simp [ih scanned]
    · contradiction

theorem withdraw_commits_mutations
    {ctx info address addressId tokenAt receiver liquidation auth before wire returned final}
    (ran : invokeWithdrawOnLedger ctx info address addressId tokenAt receiver liquidation auth before wire =
      .ok (returned, final)) :
    ∃ values checked renewed legs after,
      readBatchArgument auth.objects wire = .ok values ∧
      authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked ∧
      renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } = .ok renewed ∧
      scanWithdrawLedger ctx info address addressId tokenAt receiver liquidation [] renewed values = .ok (legs, after) ∧
      legs.length = values.length ∧
      encodeReturn after.objects (legs.map Prod.fst) = .ok returned ∧
      final = publishSupplyBatch ctx address { after with objects := returned.2 }
        legs (GuestLedger.commitStorageFrame after.store) := by
  unfold invokeWithdrawOnLedger invokeOwnerMutationBatch at ran
  obtain ⟨values, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, owner, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨legs, after⟩, scanned, ran⟩ := exceptSucceeded ran
  obtain ⟨encoded, encodedOk, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  exact ⟨values, checked, renewed, legs, after, exceptUnmap decoded, exceptUnmap owner, renewal,
    scanned, withdraw_scan_length scanned, exceptUnmap encodedOk, rfl⟩

private theorem withdraw_transfer_success {ctx address tokenAt receiver staged value after}
    (ran : withdrawTransfer ctx address tokenAt receiver staged = .ok (value, after)) :
    ∃ token,
      resolveSac address tokenAt ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ =
        .ok token ∧
      callSac token staged.state "transfer"
        [.contractAddress ctx.contractId, receiver.value, signed staged.outcome.net_transfer]
        StellarAsset.authorize = .ok (value, after) := by
  unfold withdrawTransfer at ran
  obtain ⟨token, resolved, sent⟩ := exceptSucceeded ran
  exact ⟨token, resolved, sent⟩

/-- Every successful payout either leaves the staged state untouched or
performs a single SAC transfer from the Pool for the extracted net amount. -/
theorem withdraw_payment_exact {ctx address tokenAt receiver entry staged after}
    (ran : payWithdraw ctx address tokenAt receiver entry staged = .ok after) :
    (staged.outcome.net_transfer.val = 0 ∧ after = staged.state) ∨
    ∃ token value,
      resolveSac address tokenAt ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ =
        .ok token ∧
      callSac token staged.state "transfer"
        [.contractAddress ctx.contractId, receiver.value, signed staged.outcome.net_transfer]
        StellarAsset.authorize = .ok (value, after) := by
  unfold payWithdraw at ran
  split at ran
  · rename_i zero
    split at ran
    · split at ran
      · rename_i value paid sent
        cases ran
        obtain ⟨token, resolved, invoked⟩ := withdraw_transfer_success sent
        exact .inr ⟨token, value, resolved, invoked⟩
      · split at ran
        · exact .inl ⟨zero, (Except.ok.inj ran).symm⟩
        · contradiction
    · exact .inl ⟨zero, (Except.ok.inj ran).symm⟩
  · cases sent : withdrawTransfer ctx address tokenAt receiver staged with
    | error error => simp [sent, Except.map, Except.mapError] at ran
    | ok pair =>
      obtain ⟨value, paid⟩ := pair
      simp [sent, Except.map, Except.mapError] at ran
      subst after
      obtain ⟨token, resolved, invoked⟩ := withdraw_transfer_success sent
      exact .inr ⟨token, value, resolved, invoked⟩

private theorem withdrawal_transfer_steps
    {token before after sender receiver amount}
    (ran : StellarAsset.transfer token before sender receiver none amount = .ok after) :
    ∃ checked live spent received events,
      StellarAsset.authorize before sender = .ok checked ∧
      StellarAsset.extend token checked = .ok live ∧
      StellarAsset.spend token live sender amount = .ok spent ∧
      StellarAsset.receive token spent receiver amount = .ok received ∧
      StellarAsset.transferEvent token received sender receiver none amount = .ok events ∧
      after = { received with events } := by
  unfold StellarAsset.transfer at ran
  split at ran
  · contradiction
  · obtain ⟨checked, authorized, ran⟩ := exceptSucceeded ran
    obtain ⟨live, extended, ran⟩ := exceptSucceeded ran
    change (do
      let spent ← StellarAsset.spend token live sender amount
      let received ← StellarAsset.receive token spent receiver amount
      let events ← StellarAsset.transferEvent token received sender receiver none amount
      pure { received with events }) = .ok after at ran
    obtain ⟨spent, debit, ran⟩ := exceptSucceeded ran
    obtain ⟨received, credit, ran⟩ := exceptSucceeded ran
    obtain ⟨events, emitted, ran⟩ := exceptSucceeded ran
    exact ⟨checked, live, spent, received, events, authorized, extended, debit, credit, emitted,
      (Except.ok.inj ran).symm⟩

private theorem positive_contract_spend_writes_balance
    {token before after sender amount}
    (positive : 0 < amount) (ran : StellarAsset.spend token before (.contract sender) amount = .ok after) :
    ∃ balance,
      SacContractBalance.read token.storage before.store sender = .ok (some balance) ∧
      Storage.valueAt after.store (token.storage.slot .persistent (SacContractBalance.key sender)) =
        some ⟨SacContractBalance.encode { balance with amount := balance.amount - amount }, none⟩ := by
  simp only [StellarAsset.spend, Except.map] at ran
  split at ran
  · contradiction
  · rename_i store debited
    cases ran
    cases read : SacContractBalance.read token.storage before.store sender with
    | error err =>
      unfold SacContractBalance.spend at debited
      obtain ⟨⟨⟩, _, spent⟩ := exceptSucceeded debited
      simp [SacContractBalance.spendWithoutAuthorization, read, Bind.bind, Except.bind] at spent
    | ok row =>
      cases row with
      | none =>
        have missing := SacContractBalance.spend_missing token.storage token.time before.store sender amount read
        unfold SacContractBalance.spend at debited
        obtain ⟨⟨⟩, _, spent⟩ := exceptSucceeded debited
        simp [missing, positive] at spent
      | some balance =>
        exact ⟨balance, rfl,
          (SacContractBalance.spend_existing_effect _ _ _ _ _ _ _ balance read debited).2.2.2.1⟩

/-- Every positive modeled Pool withdrawal spends the exact net amount
from the Pool's SAC balance before crediting the requested recipient. -/
theorem withdraw_positive_payment_debits_pool_balance
    {ctx address tokenAt receiver entry staged after}
    (ran : payWithdraw ctx address tokenAt receiver entry staged = .ok after)
    (positive : 0 < staged.outcome.net_transfer.val) :
    ∃ (token : GuestLedger.Context) (live spent received : GuestLedger.State)
      (balance : SacContractBalance.BalanceValue) (events : GuestEvents.Buffer),
      resolveSac address tokenAt
        ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ = .ok token ∧
      live.store = staged.state.store ∧
      SacContractBalance.read token.storage staged.state.store ctx.contractId = .ok (some balance) ∧
      Storage.valueAt spent.store (token.storage.slot .persistent (SacContractBalance.key ctx.contractId)) =
        some ⟨SacContractBalance.encode
          { balance with amount := balance.amount - staged.outcome.net_transfer.val }, none⟩ ∧
      StellarAsset.spend token live (.contract ctx.contractId) staged.outcome.net_transfer.val = .ok spent ∧
      spent.classic = staged.state.classic ∧
      StellarAsset.receive token spent receiver staged.outcome.net_transfer.val = .ok received ∧
      after = popSignedFrame { received with events, auth := received.auth.popFrame } := by
  rcases withdraw_payment_exact ran with ⟨zero, _⟩ | ⟨token, reply, resolved, sent⟩
  · omega
  · have moved : callSac token staged.state "transfer"
        [(StellarAsset.Address.contract ctx.contractId).value, receiver.value,
          .int128 .signed staged.outcome.net_transfer.bv] StellarAsset.authorize = .ok (reply, after) := by
      simpa only [signedPayload, StellarAsset.Address.value] using sent
    obtain ⟨paid, executed, closed⟩ := sac_transfer_reaches_linked_token moved
    obtain ⟨checked, live, spent, received, events, auth, extended, debit, credit, _, rfl⟩ :=
      withdrawal_transfer_steps executed
    have sameStore : live.store = staged.state.store := by
      unfold StellarAsset.extend at extended
      obtain ⟨_, _, extended⟩ := exceptSucceeded extended
      cases extended
      have unchanged := StellarAsset.authorize_preserves_store auth
      exact unchanged
    have sameClassic : spent.classic = staged.state.classic := by
      have spentFrame := debit
      simp only [StellarAsset.spend, Except.map] at spentFrame
      split at spentFrame
      · contradiction
      · cases spentFrame
        unfold StellarAsset.extend at extended
        obtain ⟨_, _, extended⟩ := exceptSucceeded extended
        cases extended
        unfold StellarAsset.authorize at auth
        obtain ⟨_, _, done⟩ := exceptSucceeded auth
        cases done
        rfl
    obtain ⟨balance, read, wrote⟩ := positive_contract_spend_writes_balance positive debit
    exact ⟨token, live, spent, received, balance, events, resolved, sameStore,
      sameStore ▸ read, wrote, debit, sameClassic, credit, closed⟩

private theorem contract_receive_writes_balance
    {ctx time store after owner amount authRequired clawbackEnabled}
    (ran : SacContractBalance.receive ctx time store owner amount authRequired clawbackEnabled = .ok after) :
    ∃ (prior : Option SacContractBalance.BalanceValue) (credited : SacContractBalance.BalanceValue),
      SacContractBalance.read ctx store owner = .ok prior ∧
      credited.amount = ((prior.map SacContractBalance.BalanceValue.amount).getD 0) + amount ∧
      Storage.valueAt after (ctx.slot .persistent (SacContractBalance.key owner)) =
        some ⟨SacContractBalance.encode credited, none⟩ := by
  have checked := ran
  unfold SacContractBalance.receive at checked
  obtain ⟨⟨⟩, allowed, checked⟩ := exceptSucceeded checked
  cases read : SacContractBalance.read ctx store owner with
  | error error =>
    simp [read, Bind.bind, Except.bind] at checked
  | ok row =>
    cases row with
    | some balance =>
      exact ⟨some balance, { balance with amount := balance.amount + amount }, rfl, rfl,
        (SacContractBalance.receive_existing_effect _ _ _ _ _ _ _ _ balance read ran).2.2.1⟩
    | none =>
      change (do
        let authorized ← SacContractBalance.authorized ctx store owner authRequired
        unless authorized do throw (SorobanLean.Wasm.Trap.hostError 0 11)) = .ok () at allowed
      have noAuth : authRequired () = .ok false := by
        cases issuer : authRequired () with
        | error error => simp [SacContractBalance.authorized, read, issuer, Bind.bind, Except.bind] at allowed
        | ok flag =>
          cases flag <;> simp [SacContractBalance.authorized, read, issuer, Bind.bind, Except.bind,
            Pure.pure, Except.pure, throwThe, throw] at allowed ⊢
      cases issuer : clawbackEnabled () with
      | error error => simp [read, issuer, Except.map, Bind.bind, Except.bind] at checked
      | ok flag =>
        exact ⟨none, ⟨amount, true, flag⟩, rfl, by simp,
          (SacContractBalance.receive_missing_effect _ _ _ _ _ _ _ _ flag read noAuth issuer ran).2.1⟩

/-- For a distinct contract recipient, both balance effects survive
publication and the token authorization-frame pop. A missing recipient
balance is credited from zero. -/
theorem withdraw_contract_payment_balance_changes
    {ctx address tokenAt entry staged after recipient}
    (ran : payWithdraw ctx address tokenAt (.contract recipient) entry staged = .ok after)
    (positive : 0 < staged.outcome.net_transfer.val) (distinct : ctx.contractId ≠ recipient) :
    ∃ (token : GuestLedger.Context) (pool : SacContractBalance.BalanceValue)
      (prior : Option SacContractBalance.BalanceValue) (credited : SacContractBalance.BalanceValue),
      resolveSac address tokenAt
        ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ = .ok token ∧
      SacContractBalance.read token.storage staged.state.store ctx.contractId = .ok (some pool) ∧
      SacContractBalance.read token.storage staged.state.store recipient = .ok prior ∧
      credited.amount = (prior.map SacContractBalance.BalanceValue.amount).getD 0 +
        staged.outcome.net_transfer.val ∧
      Storage.valueAt after.store (token.storage.slot .persistent (SacContractBalance.key ctx.contractId)) =
        some ⟨SacContractBalance.encode { pool with amount := pool.amount - staged.outcome.net_transfer.val }, none⟩ ∧
      Storage.valueAt after.store (token.storage.slot .persistent (SacContractBalance.key recipient)) =
        some ⟨SacContractBalance.encode credited, none⟩ := by
  obtain ⟨token, live, spent, received, pool, _, resolved, sameStore,
    poolRead, debited, debit, _, credit, rfl⟩ := withdraw_positive_payment_debits_pool_balance ran positive
  have poolDifferent : token.storage.slot .persistent (SacContractBalance.key ctx.contractId) ≠
      token.storage.slot .persistent (SacContractBalance.key recipient) := by
    intro same
    have key := congrArg Storage.Slot.key same
    apply distinct
    simpa [Storage.Context.slot, SacContractBalance.key] using key
  have recipientUnchanged : spent.store (token.storage.slot .persistent (SacContractBalance.key recipient)) =
      live.store (token.storage.slot .persistent (SacContractBalance.key recipient)) := by
    simp only [StellarAsset.spend, Except.map] at debit
    split at debit
    · contradiction
    · rename_i store moved
      cases debit
      exact SacContractBalance.spend_preserves_other_slot _ _ _ _ _ _ _ moved _ poolDifferent.symm
  simp only [StellarAsset.receive, Except.map] at credit
  split at credit
  · contradiction
  · rename_i store moved
    cases credit
    obtain ⟨prior, credited, read, amountEq, wrote⟩ := contract_receive_writes_balance moved
    have sameRecipient : SacContractBalance.read token.storage staged.state.store recipient =
        SacContractBalance.read token.storage spent.store recipient := by
      unfold SacContractBalance.read SacContractBalance.readRaw
      simp only [Storage.valueAt, recipientUnchanged, sameStore]
    have paidPool := SacContractBalance.receive_preserves_other_slot _ _ _ _ _ _ _ _ moved _ poolDifferent
    refine ⟨token, pool, prior, credited, resolved, poolRead, sameRecipient.trans read, amountEq, ?_, wrote⟩
    change Storage.valueAt store _ = _
    rw [Storage.valueAt, paidPool, ← Storage.valueAt]
    exact debited

/-- A successful classic credit uses the token's asset and changes only the
classic part of the ledger. -/
private theorem withdrawal_classic_credit_exact
    {token spent received recipient amount}
    (ran : StellarAsset.receive token spent (.account recipient) amount = .ok received) :
    ∃ asset updated, SacMetadata.asset token.storage spent.store = .ok asset ∧
      SacClassic.applyDelta (StellarAsset.classicContext token) asset spent.classic recipient amount = .ok updated ∧
      received = { spent with classic := updated } := by
  change ((SacMetadata.asset token.storage spent.store).bind fun asset => do
    unless ← SacClassic.authorized (StellarAsset.classicContext token) asset spent.classic recipient do
      throw (SorobanLean.Wasm.Trap.hostError 0 11)
    if amount > SacClassic.maxI64 then throw SacClassic.amountOverflow
    let updated ← SacClassic.applyDelta (StellarAsset.classicContext token) asset spent.classic recipient amount
    pure { spent with classic := updated }) = .ok received at ran
  obtain ⟨asset, metadata, ran⟩ := exceptSucceeded ran
  obtain ⟨allowed, _, ran⟩ := exceptSucceeded ran
  cases allowed
  · contradiction
  · split at ran
    · contradiction
    · obtain ⟨updated, moved, ran⟩ := exceptSucceeded ran
      exact ⟨asset, updated, metadata, moved, (Except.ok.inj ran).symm⟩

/-- The four classic credit outcomes after a successful SAC transfer. An
issuer receives a redemption, so there is no classic account credit. -/
def ClassicWithdrawalCredit (asset : ContractId.Asset) (who : SacClassic.AccountId)
    (amount : Int) (before after : SacClassic.State) : Prop :=
  match SacClassic.issuer asset with
  | none => ∃ (old : Option SacClassic.Account) (new : SacClassic.Account),
      before.accounts who = old ∧ new.balance = (old.map SacClassic.Account.balance).getD 0 + amount ∧
      after = before.putAccount who new
  | some issuer => if issuer = who then after = before else
      ∃ old : SacClassic.Trustline, before.trustlines asset who = some old ∧
        after = before.putTrustline asset who { old with balance := old.balance + amount }

private theorem classic_withdrawal_credit_exact
    (ran : SacClassic.applyDelta context asset before who amount = .ok after) :
    ClassicWithdrawalCredit asset who amount before after := by
  by_cases fits : SacClassic.fitsI64 amount
  · simp only [SacClassic.applyDelta, fits, ↓reduceIte] at ran
    unfold ClassicWithdrawalCredit
    cases kind : SacClassic.issuer asset with
    | none =>
      simp only [kind] at ran
      obtain ⟨old, read, ran⟩ := exceptSucceeded ran
      have row : before.accounts who = old := by
        unfold SacClassic.findAccount at read
        obtain ⟨⟨⟩, _, projected⟩ := exceptSucceeded read
        exact Except.ok.inj projected
      cases old with
      | none =>
        obtain ⟨new, created, ran⟩ := exceptSucceeded ran
        have deposited : new.balance = amount := by
          unfold SacClassic.newAccount at created
          repeat' first | contradiction | split at created
          cases created
          rfl
        change (do
          SacClassic.enforce context (.account who) .readWrite
          pure (before.putAccount who new)) = .ok after at ran
        obtain ⟨⟨⟩, _, wrote⟩ := exceptSucceeded ran
        exact ⟨none, new, row, by simp [deposited], (Except.ok.inj wrote).symm⟩
      | some old =>
        obtain ⟨bounds, _, ran⟩ := exceptSucceeded ran
        obtain ⟨balance, computed, ran⟩ := exceptSucceeded ran
        have amountExact := (SacClassic.changed_balance_effect old.balance amount balance bounds computed).1
        change (do
          SacClassic.enforce context (.account who) .readWrite
          pure (before.putAccount who { old with balance })) = .ok after at ran
        obtain ⟨⟨⟩, _, wrote⟩ := exceptSucceeded ran
        exact ⟨some old, { old with balance }, row, amountExact, (Except.ok.inj wrote).symm⟩
    | some issuer =>
      simp only [kind] at ran
      dsimp only
      split at ran
      · rename_i same
        rw [ite_eq_left same]
        exact (Except.ok.inj ran).symm
      · rename_i different
        rw [ite_eq_right different]
        obtain ⟨old, read, ran⟩ := exceptSucceeded ran
        have row : before.trustlines asset who = some old := by
          unfold SacClassic.readTrustline at read
          obtain ⟨⟨⟩, _, done⟩ := exceptSucceeded read
          split at done
          · rename_i entry existing
            rw [existing]
            exact congrArg some (Except.ok.inj done)
          · contradiction
        obtain ⟨bounds, _, ran⟩ := exceptSucceeded ran
        obtain ⟨balance, computed, ran⟩ := exceptSucceeded ran
        have value := (SacClassic.changed_balance_effect old.balance amount balance bounds computed).1
        change (do
          SacClassic.enforce context (.trustline asset who) .readWrite
          pure (before.putTrustline asset who { old with balance })) = .ok after at ran
        obtain ⟨⟨⟩, _, wrote⟩ := exceptSucceeded ran
        exact ⟨old, row, by rw [← value]; exact (Except.ok.inj wrote).symm⟩
  · rw [SacClassic.checked_delta_overflow _ _ _ _ _ fits] at ran
    contradiction

/-- Every positive payout to a classic address produces the exact native
account credit, trustline credit, or issuer redemption for the resolved SAC. -/
theorem withdraw_classic_payment_balance_changes
    {ctx address tokenAt entry staged after recipient}
    (ran : payWithdraw ctx address tokenAt (.account recipient) entry staged = .ok after)
    (positive : 0 < staged.outcome.net_transfer.val) :
    ∃ (token : GuestLedger.Context) (asset : ContractId.Asset) (spent : GuestLedger.State)
      (pool : SacContractBalance.BalanceValue),
      resolveSac address tokenAt
        ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ = .ok token ∧
      SacMetadata.asset token.storage spent.store = .ok asset ∧
      SacContractBalance.read token.storage staged.state.store ctx.contractId = .ok (some pool) ∧
      Storage.valueAt after.store (token.storage.slot .persistent (SacContractBalance.key ctx.contractId)) =
        some ⟨SacContractBalance.encode { pool with amount := pool.amount - staged.outcome.net_transfer.val }, none⟩ ∧
      ClassicWithdrawalCredit asset recipient staged.outcome.net_transfer.val staged.state.classic after.classic := by
  obtain ⟨token, _, spent, _, pool, _, resolved, _, read, debited, _, sameClassic, credit, rfl⟩ :=
    withdraw_positive_payment_debits_pool_balance ran positive
  obtain ⟨asset, _, observed, applied, rfl⟩ := withdrawal_classic_credit_exact credit
  exact ⟨token, asset, spent, pool, resolved, observed, read, debited,
    sameClassic ▸ classic_withdrawal_credit_exact applied⟩

/-- The Pool debit survives the complete positive payout to any distinct
recipient. For a classic recipient, the credit uses the classic ledger. -/
theorem withdraw_positive_payment_commits_pool_debit
    {ctx address tokenAt receiver entry staged after}
    (ran : payWithdraw ctx address tokenAt receiver entry staged = .ok after)
    (positive : 0 < staged.outcome.net_transfer.val)
    (distinct : receiver ≠ .contract ctx.contractId) :
    ∃ (token : GuestLedger.Context) (pool : SacContractBalance.BalanceValue),
      resolveSac address tokenAt
        ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ = .ok token ∧
      SacContractBalance.read token.storage staged.state.store ctx.contractId = .ok (some pool) ∧
      Storage.valueAt after.store (token.storage.slot .persistent (SacContractBalance.key ctx.contractId)) =
        some ⟨SacContractBalance.encode { pool with amount := pool.amount - staged.outcome.net_transfer.val }, none⟩ := by
  cases receiver with
  | account id =>
    obtain ⟨token, _, _, pool, resolved, _, read, debited, _⟩ :=
      withdraw_classic_payment_balance_changes ran positive
    exact ⟨token, pool, resolved, read, debited⟩
  | contract id =>
    have separate : ctx.contractId ≠ id := by
      intro same
      exact distinct (congrArg StellarAsset.Address.contract same.symm)
    obtain ⟨token, pool, _, _, resolved, read, _, _, debited, _⟩ :=
      withdraw_contract_payment_balance_changes ran positive separate
    exact ⟨token, pool, resolved, read, debited⟩

/-- The successful leg books and transfers the same net amount. The Pool's
cash delta and its SAC balance delta are measured at their respective
stage-entry states. -/
theorem withdraw_pool_cash_matches_token_debit
    {ctx info address addressId liquidation before entry staged view tokenAt receiver paid}
    (projection : MarketAccountingProjection ctx.storage view)
    (ran : stageWithdrawLeg ctx info address addressId liquidation before entry = .ok staged)
    (healthy : StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) entry.action.hub_asset)
    (sent : payWithdraw ctx address tokenAt receiver entry staged = .ok paid)
    (positive : 0 < staged.outcome.net_transfer.val)
    (distinct : receiver ≠ .contract ctx.contractId) :
    ∃ (synced : market_cache.Cache) (token : GuestLedger.Context) (pool : SacContractBalance.BalanceValue),
      ops.synced_market
        (ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId)
        entry.action.hub_asset = .ok synced ∧
      resolveSac address tokenAt
        ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ = .ok token ∧
      SacContractBalance.read token.storage staged.state.store ctx.contractId = .ok (some pool) ∧
      Storage.valueAt paid.store (token.storage.slot .persistent (SacContractBalance.key ctx.contractId)) =
        some ⟨SacContractBalance.encode { pool with amount := pool.amount - staged.outcome.net_transfer.val }, none⟩ ∧
      staged.outcome.cache.cash.val = synced.cash.val - staged.outcome.net_transfer.val := by
  obtain ⟨_, _, exactAccounting⟩ := staged_withdraw_matches_accounting projection ran
  obtain ⟨synced, _, reached, _, source, _⟩ := exactAccounting healthy
  unfold PoolAeneas.Proofs.WithdrawSourceSpec at source
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, cash, _⟩ := source
  obtain ⟨token, pool, resolved, read, debited⟩ :=
    withdraw_positive_payment_commits_pool_debit sent positive distinct
  exact ⟨synced, token, pool, reached, resolved, read, debited, cash⟩

theorem withdraw_payment_preserves_market_rows
    {ctx address tokenAt receiver entry staged after view}
    (ran : payWithdraw ctx address tokenAt receiver entry staged = .ok after) :
    PoolRowsPreserved view address staged.state after := by
  rcases withdraw_payment_exact ran with ⟨_, rfl⟩ | ⟨token, value, _, sent⟩
  · exact fun _ => ⟨rfl, rfl⟩
  · have moved : callSac token staged.state "transfer"
        [(StellarAsset.Address.contract ctx.contractId).value, receiver.value,
          .int128 .signed staged.outcome.net_transfer.bv] StellarAsset.authorize = .ok (value, after) := by
      simpa only [signedPayload, StellarAsset.Address.value] using sent
    exact sac_transfer_preserves_pool_rows moved (fun _ _ _ => StellarAsset.authorize_preserves_store)

/-- The accounting and payout amounts for one accepted withdrawal input. The
return mutation reports gross withdrawal while the token call uses net. -/
def WithdrawPaymentFor (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tokenAt : TokenRegistry) (receiver : StellarAsset.Address) (liquidation : Bool)
    (entry : types.pool.PoolWithdrawEntry)
    (payment : StagedWithdrawLeg × GuestLedger.State) : Prop :=
  payWithdraw ctx address tokenAt receiver entry payment.1 = .ok payment.2 ∧
  0 ≤ payment.1.outcome.net_transfer.val ∧
  payment.1.outcome.net_transfer.val ≤ payment.1.outcome.mutation.actual_amount.val ∧
  payment.1.outcome.mutation.actual_amount.val ≤ entry.action.amount.val ∧
  (liquidation = false →
    payment.1.outcome.net_transfer.val = payment.1.outcome.mutation.actual_amount.val) ∧
  (liquidation = true →
    payment.1.outcome.net_transfer.val + entry.protocol_fee.val = payment.1.outcome.mutation.actual_amount.val) ∧
  WithdrawPayoutBacked entry payment.1.outcome

def WithdrawPayment (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (tokenAt : TokenRegistry)
    (receiver : StellarAsset.Address) (liquidation : Bool) (value : RuntimeVal)
    (payment : StagedWithdrawLeg × GuestLedger.State) : Prop :=
  ∃ entry, decodeWithdrawEntry addressId value = some entry ∧
    WithdrawPaymentFor ctx address tokenAt receiver liquidation entry payment

/-- Recover the ordered accounting and token payouts from the same
successful scan that produced the Pool return mutations. -/
theorem withdraw_scan_accounts_payments
    {ctx info address addressId tokenAt receiver liquidation seen before values legs after view} (projection : MarketAccountingProjection ctx.storage view)
    (tracked : Key → Prop)
    (ran : scanWithdrawLedger ctx info address addressId tokenAt receiver liquidation seen before values =
      .ok (legs, after))
    (covered : (∀ value ∈ values, ∀ entry, decodeWithdrawEntry addressId value = some entry →
      tracked entry.action.hub_asset) ∨
      MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    (∃ payments,
      List.Forall₂ (WithdrawPayment ctx address addressId tokenAt receiver liquidation) values payments ∧
      legs = payments.map (fun payment => (payment.1.outcome.mutation, payment.1.outcome.snapshot))) ∧
    (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame after.store) key) ∧
    (MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store) →
      MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame after.store)) ∧
    MarketParamsUnchanged view address (GuestLedger.commitStorageFrame before.store)
      (GuestLedger.commitStorageFrame after.store) := by
  induction values generalizing seen before legs after with
  | nil =>
    simp only [scanWithdrawLedger, Except.ok.injEq, Prod.mk.injEq] at ran
    obtain ⟨rfl, rfl⟩ := ran
    exact ⟨⟨[], .nil, rfl⟩, healthy, id, fun _ => rfl⟩
  | cons value more ih =>
    rw [scanWithdrawLedger] at ran
    split at ran
    · rename_i entry decoded
      obtain ⟨staged, accounted, ran⟩ := exceptSucceeded ran
      obtain ⟨paid, sent, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨tail, last⟩, rest, ran⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨rfl, rfl⟩ := ran
      obtain ⟨loaded, stagedParams, accounting⟩ := staged_withdraw_matches_accounting projection accounted
      have target := market_target_covered covered (fun named => named _ (by simp) _ decoded) loaded
      obtain ⟨_, _, _, _, source, payout, _, _, _, written⟩ := accounting (healthy entry.action.hub_asset target)
      have payment := withdraw_payment_preserves_market_rows (view := view) sent
      have keeps := fun (old : MarketParamsCovered view address tracked
        (GuestLedger.commitStorageFrame before.store)) =>
        (old.of_params_frame stagedParams).of_params_frame (fun key => (payment key).1)
      obtain ⟨⟨payments, ordered, rfl⟩, invariant, params, retained⟩ :=
        ih rest (covered.imp (fun named value member => named value (List.mem_cons_of_mem _ member)) keeps)
          (fun key member => payment.invariant (written key (healthy key member)))
      obtain ⟨_, _, _, _, gross, _, _, _, _, _, _, full, fee, netNonneg, net, _⟩ := source
      refine ⟨⟨(staged, paid) :: payments, .cons ⟨entry, decoded, sent, netNonneg, net, gross, ?_, ?_, payout⟩ ordered, rfl⟩,
        invariant, params ∘ keeps, fun key => (retained key).trans
          ((payment key).1.trans (stagedParams key))⟩
      · intro normal
        exact full (fun withFee => Bool.noConfusion (normal.symm.trans withFee.1))
      · intro liquidationMode
        change staged.outcome.net_transfer.val + entry.protocol_fee.val = staged.outcome.mutation.actual_amount.val
        by_cases feeIsZero : entry.protocol_fee.val = 0
        · rw [feeIsZero, add_zero]
          exact full (fun withFee => withFee.2 feeIsZero)
        · have deducted := (fee ⟨liquidationMode, feeIsZero⟩).2
          omega
    · contradiction

theorem withdraw_preserves_market_invariants
    {ctx info address addressId tokenAt receiver liquidation auth before wire returned final view} (projection : MarketAccountingProjection ctx.storage view) (tracked : Key → Prop)
    (ran : invokeWithdrawOnLedger ctx info address addressId tokenAt receiver liquidation auth before wire =
      .ok (returned, final))
    (covered : MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame final.store) key) ∧
    MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame final.store) ∧
    MarketParamsUnchanged view address (GuestLedger.commitStorageFrame before.store)
      (GuestLedger.commitStorageFrame final.store) := by
  obtain ⟨_, _, renewed, _, _, _, _, renewal, scan, _, _, rfl⟩ := withdraw_commits_mutations ran
  simp only [publishSupplyBatch, publishMarketSnapshots, GuestLedger.commit_untouched_storage]
  have ready := fun key member => instance_renewal_preserves_market_in_view projection renewal (healthy key member)
  have readable := instance_renewal_preserves_params_in_view projection renewal covered
  obtain ⟨_, invariants, params, retained⟩ := withdraw_scan_accounts_payments projection tracked scan (.inr readable) ready
  exact ⟨invariants, params readable, fun key => (retained key).trans
    (instance_renewal_keeps_market_params projection renewal key)⟩

/-- The authorized Pool entry settles the decoded legs in order, publishes
their accounting snapshots, and encodes the same mutations. Each token
payout is backed by the removed shares. A failure restores the entry state. -/
theorem withdraw_settlement_or_rollback
    (ctx : GuestLedger.Context) (info : LedgerContext.Info) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (tokenAt : TokenRegistry)
    (receiver : StellarAsset.Address) (liquidation : Bool) (auth : GuestAuth.State)
    (before : GuestLedger.State) (wire : GuestObjects.Word) (tracked : Key → Prop)
    (covered : MarketParamsCovered (marketAccountingView ctx.storage) address tracked
      (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ key, tracked key → StoredSupplyInvariant (marketAccountingView ctx.storage)
      info.timestamp address addressId (GuestLedger.commitStorageFrame before.store) key) :
    match Transaction.step (invokeWithdrawOnLedger ctx info address addressId tokenAt receiver liquidation auth)
      before wire with
    | (.error _, final) => final = before
    | (.ok returned, final) =>
      ∃ values checked renewed payments paid,
        let legs := payments.map (fun payment : StagedWithdrawLeg × GuestLedger.State =>
          (payment.1.outcome.mutation, payment.1.outcome.snapshot))
        readBatchArgument auth.objects wire = .ok values ∧
        authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked ∧
        renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } = .ok renewed ∧
        List.Forall₂ (WithdrawPayment ctx address addressId tokenAt receiver liquidation) values payments ∧
        scanWithdrawLedger ctx info address addressId tokenAt receiver liquidation [] renewed values = .ok (legs, paid) ∧
        encodeReturn paid.objects (legs.map Prod.fst) = .ok returned ∧
        final = publishSupplyBatch ctx address { paid with objects := returned.2 }
          legs (GuestLedger.commitStorageFrame paid.store) := by
  cases run : invokeWithdrawOnLedger ctx info address addressId tokenAt receiver liquidation auth before wire with
  | error error => rw [Transaction.step_error _ _ _ _ run]
  | ok outcome =>
    obtain ⟨returned, final⟩ := outcome
    rw [Transaction.step_ok _ _ _ _ _ run]
    obtain ⟨values, checked, renewed, _, paid, decoded, owner, renewal, scan, _, encoded, published⟩ :=
      withdraw_commits_mutations run
    have ready := fun key member => instance_renewal_preserves_market_in_view .ledger renewal (healthy key member)
    have readable := instance_renewal_preserves_params_in_view .ledger renewal covered
    obtain ⟨⟨payments, matched, rfl⟩, _⟩ :=
      withdraw_scan_accounts_payments .ledger tracked scan (.inr readable) ready
    exact ⟨values, checked, renewed, payments, paid, decoded, owner, renewal, matched, scan, encoded, published⟩

/-- A recoverable zero-close failure preserves the committed leg and discards
the failed SAC child. A resource failure still aborts the outer call. -/
theorem withdraw_zero_close_recovery {ctx address tokenAt receiver entry staged error}
    (zero : staged.outcome.net_transfer.val = 0)
    (close : withdrawNeedsZeroTransfer entry staged)
    (rejected : withdrawTransfer ctx address tokenAt receiver staged = .error error) :
    payWithdraw ctx address tokenAt receiver entry staged =
      if (GuestCall.recoveryCode error).isSome then .ok staged.state else .error (.boundary error) := by
  simp only [payWithdraw, ite_eq_left zero, ite_eq_left close, rejected]

theorem withdraw_token_rejection_after_write
    {ctx info address addressId tokenAt receiver liquidation auth before wire value more checked renewed entry staged error}
    (argument : readBatchArgument auth.objects wire = .ok (value :: more))
    (owner : authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked)
    (renewal : renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } =
      .ok renewed)
    (decoded : decodeWithdrawEntry addressId value = some entry)
    (accounted : stageWithdrawLeg ctx info address addressId liquidation renewed entry = .ok staged)
    (rejected : payWithdraw ctx address tokenAt receiver entry staged = .error error) :
    Transaction.step (invokeWithdrawOnLedger ctx info address addressId tokenAt receiver liquidation auth) before wire =
      (.error error, before) := by
  have scanned : scanWithdrawLedger ctx info address addressId tokenAt receiver liquidation [] renewed (value :: more) =
      .error error := by
    rw [scanWithdrawLedger]
    simp [decoded, accounted, rejected, Bind.bind, Except.bind]
  apply Transaction.step_error
  simp [invokeWithdrawOnLedger, invokeOwnerMutationBatch, argument, owner, renewal, scanned, Except.mapError,
    Bind.bind, Except.bind]

structure StagedRepayLeg where
  outcome : ops.repay.RepayOutcome
  state : GuestLedger.State

/-- Repay books the net receipt and burns debt before any refund is attempted. -/
def stageRepayLeg (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (before : GuestLedger.State) (action : types.pool.PoolAction) : Except SupplyError StagedRepayLeg := do
  if action.amount.val < 0 ∨ action.position.scaled_amount.val < 0 then
    throw (.boundary (.hostError 0 14))
  let store := GuestLedger.commitStorageFrame before.store
  let (_, renewed) ← (loadSyncData ctx address addressId store action.hub_asset).mapError .boundary
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  let _ ← (poolClock env).mapError .boundary
  let initial ← poolResult (market_cache.Cache.load env action.hub_asset)
  let (synced, capped) ← poolResult (syncWithCeiling env initial)
  let outcome ← poolResult (ops.repay.accounting env action)
  let after ← commitSupplyMarket ctx.storage address renewed outcome.cache
  return ⟨outcome, { before with
    store := GuestLedger.startStorageFrame after
    events := recordAccruedMarket ctx address before.events synced capped outcome.snapshot false }⟩

/-- The SDK payload reconstructs the extracted accounting inputs from the live
ledger. The stored state and snapshot agree with that execution, including
the two repayment rounding rules. -/
theorem staged_repay_matches_accounting
    {ctx info address addressId before action staged view}
    (projection : MarketAccountingProjection ctx.storage view)
    (ran : stageRepayLeg ctx info address addressId before action = .ok staged) :
    let store := GuestLedger.commitStorageFrame before.store
    (∃ params, readPoolData view store (paramsKey address action.hub_asset) = .ok params) ∧
    (∀ market, readPoolData view (GuestLedger.commitStorageFrame staged.state.store)
      (paramsKey address market) = readPoolData view store (paramsKey address market)) ∧
    ops.repay.accounting (ledgerEnv ctx.storage store info.timestamp address addressId) action = .ok staged.outcome ∧
    (StoredSupplyInvariant view info.timestamp address addressId store action.hub_asset →
    let env := ledgerEnv ctx.storage store info.timestamp address addressId
    let outcome := staged.outcome
    ∃ synced capped,
      ops.synced_market env action.hub_asset = .ok synced ∧
      PoolAeneas.Proofs.RepayAccountingSummary action synced outcome ∧
      staged.state.events = recordAccruedMarket ctx address before.events synced capped outcome.snapshot false ∧
      Storage.valueAt (GuestLedger.commitStorageFrame staged.state.store)
        (ctx.storage.slot .persistent (marketKey address outcome.cache.hub_asset)) =
        some (stateVal (PoolAeneas.Proofs.supplyWritePayload outcome.cache)) ∧
      ∀ tracked, StoredSupplyInvariant view info.timestamp address addressId store tracked →
        StoredSupplyInvariant view info.timestamp address addressId
          (GuestLedger.commitStorageFrame staged.state.store) tracked) := by
  dsimp only
  unfold stageRepayLeg at ran
  split at ran
  · contradiction
  · obtain ⟨⟨_, renewed⟩, loaded, ran⟩ := exceptSucceeded ran
    obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨initial, cacheRead, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨synced, capped⟩, syncRun, ran⟩ := exceptSucceeded ran
    obtain ⟨outcome, accounted, ran⟩ := exceptSucceeded ran
    obtain ⟨final, written, ran⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at ran
    subst staged
    have accounting := poolResultAccepted accounted
    refine ⟨?_, ?_, accounting, ?_⟩
    · obtain ⟨params, read⟩ := load_sync_data_reads_params (exceptUnmap loaded)
      exact ⟨params, projection.read read⟩
    · intro market
      rw [GuestLedger.commit_untouched_storage]
      exact market_state_write_preserves_params_in_view
        (exceptUnmap loaded) (exceptUnmap written) projection.contract market
    intro healthyInView
    have healthy := projection.loaded (info := info) (exceptUnmap loaded) healthyInView
    let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId
    have read : market_cache.Cache.load env action.hub_asset = .ok initial := poolResultAccepted cacheRead
    have sync : interest.global_sync env initial = .ok synced :=
      sync_with_ceiling_projects (poolResultAccepted syncRun)
    have synchronized : ops.synced_market env action.hub_asset = .ok synced := by
      simp [ops.synced_market, read, sync]
    obtain ⟨old, oldRead, inv, model, decimals, oldCeiling⟩ := healthy
    have same := Result.ok_injective (oldRead.symm.trans read)
    subst old
    obtain ⟨projected, projectedOk, syncedInv, _, sameParams, _, _⟩ :=
      PoolAeneas.Proofs.spec_imp_eq_ok
        (PoolAeneas.Proofs.synced_market_spec env action.hub_asset initial read inv model)
    have sameSynced := Result.ok_injective (projectedOk.symm.trans synchronized)
    subst projected
    have syncedDecimals : synced.params.asset_decimals.val ≤ 18 := by rwa [sameParams]
    obtain ⟨bounded, value, syncedCeiling⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
      (PoolAeneas.Proofs.global_sync_keeps_ceiling env initial
        (PoolAeneas.Proofs.AccrualDomain.of_poolInv inv model) oldCeiling)
    have sameBounded := Result.ok_injective (value.symm.trans sync)
    subst bounded
    have summary := PoolAeneas.Proofs.repay_accounting_summary_nofit env action synced synchronized
      syncedInv syncedDecimals outcome accounting
    have ceiling := PoolAeneas.Proofs.repay_keeps_ceiling env action synced synchronized syncedInv
      syncedDecimals (PoolAeneas.Proofs.repay_fit_of_ok env action synced synchronized outcome accounting)
      syncedCeiling outcome accounting
    have wrote : Storage.putContractData ctx.storage renewed .persistent
        (marketKey address outcome.cache.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload outcome.cache)) = .ok final := exceptUnmap written
    refine ⟨synced, capped, synchronized, summary, rfl, ?_, ?_⟩
    · rw [GuestLedger.commit_untouched_storage]
      exact (Storage.put_contract_data_effect ctx.storage renewed final .persistent _ _ wrote).1
    · intro tracked invariant
      rw [GuestLedger.commit_untouched_storage]
      exact projection.state_write (exceptUnmap loaded) wrote
        summary.invariantPreserved ceiling tracked invariant

private def sendRepayRefund (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tokenAt : TokenRegistry) (payer : StellarAsset.Address) (state : GuestLedger.State)
    (hub : U32) (asset : Nat) (amount : I128) :=
  do
    let token ← resolveSac address tokenAt ⟨hub, asset⟩
    callSac token state "transfer" [.contractAddress ctx.contractId, payer.value, signed amount]
      StellarAsset.authorize

def refundRepay (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tokenAt : TokenRegistry) (payer : StellarAsset.Address) (staged : StagedRepayLeg) :
    Except SupplyError GuestLedger.State := do
  let amount := staged.outcome.overpayment
  if amount.val = 0 then return staged.state
  let cache := staged.outcome.cache
  let (_, refunded) ← (sendRepayRefund ctx address tokenAt payer staged.state cache.hub_asset.hub_id
    cache.params.asset_id amount).mapError .boundary
  return refunded

def repayPrincipalId : StellarAsset.Address → Nat
  | .account id => 2 * id.toNat
  | .contract id => 2 * id.toNat + 1

private def projectRepayRefund : Except ε α → Result Unit
  | .ok _ => .ok ()
  | .error _ => .fail .panic

/-- Interpret the source token client at the post-accounting frame. Token
handles use the market address map. Sender and recipient use tagged principal
IDs, so accounts and contracts remain distinct. -/
def repayRefundEnv (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tokenAt : TokenRegistry) (payer : StellarAsset.Address) (staged : StagedRepayLeg)
    (base : aeneas_pool_shim.Env) : aeneas_pool_shim.Env :=
  let pool := repayPrincipalId (.contract ctx.contractId)
  let recipient := repayPrincipalId payer
  SourceBranches.PoolRepayRefund.withTokenEffects base (.ok pool) fun asset sender payee amount =>
    if sender = pool ∧ payee = recipient then
      projectRepayRefund
        (sendRepayRefund ctx address tokenAt payer staged.state staged.outcome.cache.hub_asset.hub_id asset amount)
    else .fail .panic

def repayRefundCache (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tokenAt : TokenRegistry) (payer : StellarAsset.Address) (staged : StagedRepayLeg) :
    market_cache.Cache :=
  { staged.outcome.cache with
    env := repayRefundEnv ctx address tokenAt payer staged staged.outcome.cache.env }

/-- The generated refund continuation observes the actual staged child
transfer. The Host result keeps the child state or the exact error, while
the extraction projects it to unit success or panic. -/
theorem repay_refund_continuation_matches {ctx address tokenAt payer staged}
    (nonnegative : 0 ≤ staged.outcome.overpayment.val) :
    market_cache.cash.Cache.transfer_out (repayRefundCache ctx address tokenAt payer staged)
      (repayPrincipalId payer) staged.outcome.overpayment =
        projectRepayRefund (refundRepay ctx address tokenAt payer staged) := by
  have zeroEq : staged.outcome.overpayment = 0#i128 ↔ staged.outcome.overpayment.val = 0 := by
    change staged.outcome.overpayment = 0#i128 ↔
      staged.outcome.overpayment.val = (0#i128).val
    exact ⟨congrArg IScalar.val, IScalar.eq_of_val_eq⟩
  by_cases zero : staged.outcome.overpayment.val = 0
  · simp [market_cache.cash.Cache.transfer_out, validation.require_nonneg_amount,
      massert, zeroEq, zero, refundRepay, projectRepayRefund, Pure.pure, Except.pure]
  · cases sent : sendRepayRefund ctx address tokenAt payer staged.state
      staged.outcome.cache.hub_asset.hub_id staged.outcome.cache.params.asset_id
      staged.outcome.overpayment <;>
      simp [market_cache.cash.Cache.transfer_out, validation.require_nonneg_amount,
        nonnegative, massert, zeroEq, zero, refundRepay, repayRefundCache, repayRefundEnv,
        SourceBranches.PoolRepayRefund.withTokenEffects, sent, projectRepayRefund,
        aeneas_pool_shim.token.Client.new, aeneas_pool_shim.Env.current_contract_address,
        aeneas_pool_shim.token.Client.transfer, Bind.bind, Except.bind, Except.mapError, Pure.pure,
        Except.pure]

/-- Run the complete generated leg with ledger reads and the staged token
callback in one environment. The callback projects the modeled result,
and the returned DTOs are exactly those booked from the input ledger. -/
theorem repay_apply_matches_staged_refund {ctx address tokenAt payer staged env action}
    (booked : ops.repay.accounting env action = .ok staged.outcome)
    (nonnegative : 0 ≤ staged.outcome.overpayment.val) :
    ops.repay.apply (repayRefundEnv ctx address tokenAt payer staged env)
      (repayPrincipalId payer) action = (do
        projectRepayRefund (refundRepay ctx address tokenAt payer staged)
        Result.ok (staged.outcome.mutation, staged.outcome.snapshot)) := by
  let effects := repayRefundEnv ctx address tokenAt payer staged env
  have replay : ops.repay.accounting effects action =
      .ok { staged.outcome with cache := { staged.outcome.cache with env := effects } } :=
    SourceBranches.PoolRepayRefund.accounting_with_token_effects
      effects.currentContract effects.transferToken booked
  have transfers : market_cache.cash.Cache.transfer_out { staged.outcome.cache with env := effects }
      (repayPrincipalId payer) staged.outcome.overpayment =
    market_cache.cash.Cache.transfer_out (repayRefundCache ctx address tokenAt payer staged)
      (repayPrincipalId payer) staged.outcome.overpayment := by
    simp only [market_cache.cash.Cache.transfer_out, validation.require_nonneg_amount,
      aeneas_pool_shim.token.Client.new, bind_ok, aeneas_pool_shim.Env.current_contract_address,
      aeneas_pool_shim.token.Client.transfer]
    rfl
  change ops.repay.apply effects (repayPrincipalId payer) action = _
  simp only [ops.repay.apply, replay, bind_ok, transfers, repay_refund_continuation_matches nonnegative]

/-- Zero overpayment skips the child call entirely. Every other successful
refund executes the market token transfer with the extracted amount. -/
theorem repay_refund_matches_accounting {ctx address tokenAt payer staged refunded}
    (ran : refundRepay ctx address tokenAt payer staged = .ok refunded) :
    (staged.outcome.overpayment.val = 0 ∧ refunded = staged.state) ∨
    (staged.outcome.overpayment.val ≠ 0 ∧ ∃ token value,
      resolveSac address tokenAt ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ =
        .ok token ∧
      callSac token staged.state "transfer"
        [.contractAddress ctx.contractId, payer.value, signed staged.outcome.overpayment]
        StellarAsset.authorize = .ok (value, refunded)) := by
  simp only [refundRepay] at ran
  split at ran
  · exact .inl ⟨‹_›, (by simpa only [Pure.pure, Except.pure, Except.ok.injEq] using ran.symm)⟩
  · obtain ⟨⟨value, final⟩, transfer, returned⟩ := exceptSucceeded ran
    have send := exceptUnmap transfer
    unfold sendRepayRefund at send
    obtain ⟨token, resolved, sent⟩ := exceptSucceeded send
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at returned
    subst refunded
    exact .inr ⟨‹_›, token, value, resolved, sent⟩

theorem repay_refund_preserves_market_rows
    {ctx : GuestLedger.Context} {address tokenAt payer staged refunded view}
    (ran : refundRepay ctx address tokenAt payer staged = .ok refunded) :
    PoolRowsPreserved view address staged.state refunded := by
  rcases repay_refund_matches_accounting ran with ⟨_, rfl⟩ | ⟨_, token, value, _, sent⟩
  · exact fun _ => ⟨rfl, rfl⟩
  · have moved : callSac token staged.state "transfer"
        [(StellarAsset.Address.contract ctx.contractId).value, payer.value,
          .int128 .signed staged.outcome.overpayment.bv] StellarAsset.authorize = .ok (value, refunded) := by
      simpa only [signedPayload, StellarAsset.Address.value] using sent
    exact sac_transfer_preserves_pool_rows (ctx := view) (address := address) moved
      (fun _ _ _ => StellarAsset.authorize_preserves_store)

def scanRepayLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tokenAt : TokenRegistry) (payer : StellarAsset.Address) :
    List Key → GuestLedger.State → List RuntimeVal → Except SupplyError (List (Mutation × Snapshot) × GuestLedger.State)
  | _, state, [] => .ok ([], state)
  | seen, state, value :: more => do
    let some action := decodeAction addressId value | throw (.boundary .typeMismatch)
    let staged ← stageRepayLeg ctx info address addressId state action
    let refunded ← refundRepay ctx address tokenAt payer staged
    let key := staged.outcome.snapshot.hub_asset
    requireNewSupplyMarket seen key
    let (tail, after) ← scanRepayLedger ctx info address addressId tokenAt payer (seen ++ [key]) refunded more
    return ((staged.outcome.mutation, staged.outcome.snapshot) :: tail, after)

def invokeRepayOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tokenAt : TokenRegistry) (payer : StellarAsset.Address) (auth : GuestAuth.State)
    (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SupplyError ((GuestObjects.Word × GuestObjects.Table) × GuestLedger.State) :=
  invokeOwnerMutationBatch ctx address (scanRepayLedger ctx info address addressId tokenAt payer []) auth before wire

/-- Continue the same scan after its successful prefix, carrying both the
staged ledger and the duplicate-market history into the suffix. -/
theorem repay_scan_resumes_after_prefix
    {ctx info address addressId tokenAt payer seen before prefixValues prefixLegs reached}
    (ran : scanRepayLedger ctx info address addressId tokenAt payer seen before prefixValues =
      .ok (prefixLegs, reached))
    (suffix : List RuntimeVal) :
    scanRepayLedger ctx info address addressId tokenAt payer seen before (prefixValues ++ suffix) =
      (scanRepayLedger ctx info address addressId tokenAt payer
        (seen ++ prefixLegs.map (·.2.hub_asset)) reached suffix).map
          (fun (legs, after) => (prefixLegs ++ legs, after)) := by
  induction prefixValues generalizing seen before prefixLegs reached with
  | nil =>
    simp only [scanRepayLedger, Except.ok.injEq, Prod.mk.injEq] at ran
    obtain ⟨rfl, rfl⟩ := ran
    simp only [List.nil_append, List.map_nil, List.append_nil]
    cases scanRepayLedger ctx info address addressId tokenAt payer seen before suffix <;> rfl
  | cons value more ih =>
    rw [scanRepayLedger] at ran
    split at ran
    · rename_i action decoded
      obtain ⟨staged, accounted, ran⟩ := exceptSucceeded ran
      obtain ⟨refunded, sent, ran⟩ := exceptSucceeded ran
      obtain ⟨_, fresh, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨tail, final⟩, scanned, ran⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨rfl, rfl⟩ := ran
      rw [List.cons_append, scanRepayLedger]
      simp only [decoded, accounted, sent, fresh, Bind.bind, Except.bind]
      rw [ih scanned]
      simp only [List.map_cons]
      have history : seen ++ staged.outcome.snapshot.hub_asset :: tail.map (·.2.hub_asset) =
          (seen ++ [staged.outcome.snapshot.hub_asset]) ++ tail.map (·.2.hub_asset) := by
        simp only [List.append_assoc, List.cons_append, List.nil_append]
      rw [history]
      cases scanRepayLedger ctx info address addressId tokenAt payer
        ((seen ++ [staged.outcome.snapshot.hub_asset]) ++ tail.map (·.2.hub_asset)) final suffix <;>
        rfl
    · contradiction

private theorem repay_scan_length {ctx info address addressId tokenAt payer seen before values legs after}
    (ran : scanRepayLedger ctx info address addressId tokenAt payer seen before values =
      .ok (legs, after)) :
    legs.length = values.length := by
  induction values generalizing seen before legs after with
  | nil => simp_all [scanRepayLedger]
  | cons value more ih =>
    rw [scanRepayLedger] at ran
    split at ran
    · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨tail, final⟩, scanned, ran⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨rfl, rfl⟩ := ran
      simp [ih scanned]
    · contradiction

/-- An accepted scan passed the negative amount gate for each decoded action. -/
theorem repay_scan_nonnegative {ctx info address addressId tokenAt payer seen before values legs after}
    (ran : scanRepayLedger ctx info address addressId tokenAt payer seen before values =
      .ok (legs, after)) :
    ∀ value ∈ values, ∀ action, decodeAction addressId value = some action → 0 ≤ action.amount.val := by
  induction values generalizing seen before legs after with
  | nil => simp
  | cons value more ih =>
    rw [scanRepayLedger] at ran
    split at ran
    · rename_i head decoded
      obtain ⟨staged, accounted, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨tail, final⟩, scanned, _⟩ := exceptSucceeded ran
      intro input member action accepted
      rcases List.mem_cons.mp member with rfl | member
      · have same := Option.some.inj (decoded.symm.trans accepted)
        subst action
        by_contra negative
        have invalid : head.amount.val < 0 ∨ head.position.scaled_amount.val < 0 :=
          .inl (by omega)
        simp [stageRepayLeg, invalid, throwThe, throw, Bind.bind, Except.bind] at accounted
      · exact ih scanned input member action accepted
    · contradiction

/-- Every successful Repay return encodes the mutations emitted by the
ledger scan, one per input action and in the same order. -/
theorem repay_commits_mutations
    {ctx info address addressId tokenAt payer auth before wire returned final}
    (ran : invokeRepayOnLedger ctx info address addressId tokenAt payer auth before wire =
      .ok (returned, final)) :
    ∃ values checked renewed legs after,
      readBatchArgument auth.objects wire = .ok values ∧
      authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked ∧
      renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } = .ok renewed ∧
      scanRepayLedger ctx info address addressId tokenAt payer [] renewed values = .ok (legs, after) ∧
      legs.length = values.length ∧
      encodeReturn after.objects (legs.map Prod.fst) = .ok returned ∧
      final = publishSupplyBatch ctx address { after with objects := returned.2 }
        legs (GuestLedger.commitStorageFrame after.store) := by
  unfold invokeRepayOnLedger invokeOwnerMutationBatch at ran
  obtain ⟨values, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, owner, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨legs, after⟩, scanned, ran⟩ := exceptSucceeded ran
  obtain ⟨encoded, encodedOk, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  exact ⟨values, checked, renewed, legs, after, exceptUnmap decoded, exceptUnmap owner, renewal,
    scanned, repay_scan_length scanned, exceptUnmap encodedOk, rfl⟩

/-- A settled Repay leg retains its entry ledger and exact extracted
accounting result. The refund is the generated token continuation
interpreted at that leg's staged ledger. -/
def RepaySettlement (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tokenAt : TokenRegistry) (payer : StellarAsset.Address) (action : types.pool.PoolAction)
    (step : StagedRepayLeg × GuestLedger.State) : Prop :=
  ∃ before synced,
    let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store)
      info.timestamp address addressId
    stageRepayLeg ctx info address addressId before action = .ok step.1 ∧
    ops.synced_market env action.hub_asset = .ok synced ∧
    ops.repay.accounting env action = .ok step.1.outcome ∧
    PoolAeneas.Proofs.RepayAccountingSummary action synced step.1.outcome ∧
    refundRepay ctx address tokenAt payer step.1 = .ok step.2 ∧
    ops.repay.apply (repayRefundEnv ctx address tokenAt payer step.1 env) (repayPrincipalId payer)
      action = .ok (step.1.outcome.mutation, step.1.outcome.snapshot)

theorem repay_scan_accounts_settlements
    {ctx info address addressId tokenAt payer seen before values legs after view} (projection : MarketAccountingProjection ctx.storage view) (tracked : Key → Prop)
    (ran : scanRepayLedger ctx info address addressId tokenAt payer seen before values = .ok (legs, after))
    (covered : (∀ value ∈ values, ∀ action, decodeAction addressId value = some action → tracked action.hub_asset) ∨
      MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    (∃ settlements,
      List.Forall₂ (fun value step =>
        ∃ action, decodeAction addressId value = some action ∧
          RepaySettlement ctx info address addressId tokenAt payer action step)
        values settlements ∧
      legs = settlements.map (fun step => (step.1.outcome.mutation, step.1.outcome.snapshot))) ∧
    (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame after.store) key) ∧
    (MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store) →
      MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame after.store)) ∧
    MarketParamsUnchanged view address (GuestLedger.commitStorageFrame before.store)
      (GuestLedger.commitStorageFrame after.store) := by
  induction values generalizing seen before legs after with
  | nil =>
    simp [scanRepayLedger] at ran
    obtain ⟨rfl, rfl⟩ := ran
    exact ⟨⟨[], .nil, rfl⟩, healthy, id, fun _ => rfl⟩
  | cons value more ih =>
    rw [scanRepayLedger] at ran
    split at ran
    · rename_i action decoded
      obtain ⟨staged, accounted, ran⟩ := exceptSucceeded ran
      obtain ⟨refunded, sent, ran⟩ := exceptSucceeded ran
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨tail, final⟩, scanned, ran⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨rfl, rfl⟩ := ran
      obtain ⟨loaded, stagedParams, booked, accounting⟩ := staged_repay_matches_accounting projection accounted
      have target := market_target_covered covered (fun named => named _ (by simp) _ decoded) loaded
      obtain ⟨synced, _, synchronized, summary, _, _, preserves⟩ :=
        accounting (healthy action.hub_asset target)
      have applied := repay_apply_matches_staged_refund (ctx := ctx) (address := address)
        (tokenAt := tokenAt) (payer := payer) booked summary.overpaymentNonnegative
      rw [sent, projectRepayRefund, bind_ok] at applied
      have refund := repay_refund_preserves_market_rows (view := view) sent
      have keeps := fun (old : MarketParamsCovered view address tracked
        (GuestLedger.commitStorageFrame before.store)) =>
        (old.of_params_frame stagedParams).of_params_frame (fun key => (refund key).1)
      obtain ⟨⟨settlements, paired, rfl⟩, invariants, params, retained⟩ := ih scanned
        (covered.imp (fun named value member => named value (List.mem_cons_of_mem _ member)) keeps)
        (fun market member => refund.invariant (preserves market (healthy market member)))
      exact ⟨⟨(staged, refunded) :: settlements,
        .cons ⟨action, decoded, before, synced, accounted, synchronized, booked, summary, sent, applied⟩
          paired, rfl⟩,
        invariants, params ∘ keeps, fun key => (retained key).trans
        ((refund key).1.trans (stagedParams key))⟩
    · contradiction

/-- A successful owner-authorized Repay batch preserves the global market
invariants through accrual, the debt burn, the cash credit, and child refunds. -/
theorem repay_preserves_supply_invariants
    {ctx info address addressId tokenAt payer auth before wire returned final view} (projection : MarketAccountingProjection ctx.storage view) (tracked : Key → Prop)
    (ran : invokeRepayOnLedger ctx info address addressId tokenAt payer auth before wire = .ok (returned, final))
    (covered : (∀ values, readBatchArgument auth.objects wire = .ok values →
      ∀ value ∈ values, ∀ action, decodeAction addressId value = some action → tracked action.hub_asset) ∨
      MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (initial : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame final.store) key) ∧
    (MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store) →
      MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame final.store)) ∧
    MarketParamsUnchanged view address (GuestLedger.commitStorageFrame before.store)
      (GuestLedger.commitStorageFrame final.store) := by
  unfold invokeRepayOnLedger invokeOwnerMutationBatch at ran
  obtain ⟨values, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, owner, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨legs, after⟩, scanned, ran⟩ := exceptSucceeded ran
  obtain ⟨encoded, _, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨_, rfl⟩ := ran
  simp only [publishSupplyBatch, publishMarketSnapshots, GuestLedger.commit_untouched_storage]
  have keeps := instance_renewal_preserves_params_in_view projection renewal (address := address) (tracked := tracked)
  obtain ⟨_, invariants, params, retained⟩ := repay_scan_accounts_settlements projection tracked scanned
    (covered.imp (fun named => named values (exceptUnmap decoded)) keeps)
    (fun market included => instance_renewal_preserves_market_in_view projection renewal (initial market included))
  exact ⟨invariants, params ∘ keeps, fun key => (retained key).trans
    (instance_renewal_keeps_market_params projection renewal key)⟩

theorem repay_failure_restores_ledger {ctx info address addressId tokenAt payer auth before wire error}
    (failed : invokeRepayOnLedger ctx info address addressId tokenAt payer auth before wire = .error error) :
    Transaction.step (invokeRepayOnLedger ctx info address addressId tokenAt payer auth) before wire =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- A scan error propagates before return encoding or publication. -/
theorem invoke_repay_scan_failure
    {ctx info address addressId tokenAt payer auth before wire values checked renewed error}
    (argument : readBatchArgument auth.objects wire = .ok values)
    (owner : authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked)
    (renewal : renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } =
      .ok renewed)
    (scanned : scanRepayLedger ctx info address addressId tokenAt payer [] renewed values = .error error) :
    invokeRepayOnLedger ctx info address addressId tokenAt payer auth before wire = .error error := by
  simp [invokeRepayOnLedger, invokeOwnerMutationBatch, argument, owner, renewal, scanned,
    Except.mapError, Bind.bind, Except.bind]

/-- After any successful prefix, a refund rejection aborts the generated
leg and wins over the remaining scan. The failed invocation restores its
original entry state, including all effects of the successful prefix. -/
theorem repay_refund_source_abort_and_rollback
    {ctx info address addressId tokenAt payer auth before wire prefixValues prefixLegs reached
      value more checked renewed action staged token error}
    (argument : readBatchArgument auth.objects wire = .ok (prefixValues ++ value :: more))
    (owner : authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked)
    (renewal : renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } =
      .ok renewed)
    (prefixRun : scanRepayLedger ctx info address addressId tokenAt payer [] renewed prefixValues =
      .ok (prefixLegs, reached))
    (decoded : decodeAction addressId value = some action)
    (accounted : stageRepayLeg ctx info address addressId reached action = .ok staged)
    (nonnegative : 0 ≤ staged.outcome.overpayment.val)
    (nonzero : staged.outcome.overpayment.val ≠ 0)
    (resolved : resolveSac address tokenAt
      ⟨staged.outcome.cache.hub_asset.hub_id, staged.outcome.cache.params.asset_id⟩ = .ok token)
    (childRejected : callSac token staged.state "transfer"
      [.contractAddress ctx.contractId, payer.value, signed staged.outcome.overpayment]
      StellarAsset.authorize = .error error) :
    let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame reached.store) info.timestamp address addressId
    ops.repay.apply (repayRefundEnv ctx address tokenAt payer staged env) (repayPrincipalId payer)
      action = .fail .panic ∧
    invokeRepayOnLedger ctx info address addressId tokenAt payer auth before wire = .error (.boundary error) ∧
    Transaction.step (invokeRepayOnLedger ctx info address addressId tokenAt payer auth) before wire =
      (.error (.boundary error), before) := by
  have rejected : refundRepay ctx address tokenAt payer staged = .error (.boundary error) := by
    simp [refundRepay, nonzero, sendRepayRefund, resolved, childRejected, Bind.bind, Except.bind,
      Except.mapError]
  have suffixRejected : scanRepayLedger ctx info address addressId tokenAt payer
      (prefixLegs.map (·.2.hub_asset)) reached (value :: more) = .error (.boundary error) := by
    rw [scanRepayLedger]
    simp [decoded, accounted, rejected, Bind.bind, Except.bind]
  have scanned : scanRepayLedger ctx info address addressId tokenAt payer
      [] renewed (prefixValues ++ value :: more) = .error (.boundary error) := by
    rw [repay_scan_resumes_after_prefix prefixRun, List.nil_append, suffixRejected]
    rfl
  have failed := invoke_repay_scan_failure argument owner renewal scanned
  obtain ⟨_, _, booked, _⟩ := staged_repay_matches_accounting .ledger accounted
  dsimp only
  rw [repay_apply_matches_staged_refund booked nonnegative, rejected, projectRepayRefund, bind_fail]
  exact ⟨rfl, failed, repay_failure_restores_ledger failed⟩

abbrev SeizureSide := types.shared.AccountPositionType

def seizureVal (address : Nat → RuntimeVal) (key : Key) (side : SeizureSide) (shares : I128) : RuntimeVal :=
  .map [field "hub_asset" (.map [field "asset" (address key.asset), field "hub_id" (u32 key.hub_id)]),
    field "position" (.map [field "scaled_amount" (signed shares)]),
    field "side" (.u32 (match side with | .Deposit => 1 | .Borrow => 2))]

def decodeSeizure (addressId : RuntimeVal → Option Nat) : RuntimeVal → Option (Key × SeizureSide × I128)
  | .map [(hubField, key), (positionField, .map [(scaledField, .int128 .signed shares)]),
      (sideField, .u32 side)] => do
    if hubField == .symbol "hub_asset".toUTF8 && positionField == .symbol "position".toUTF8 &&
        scaledField == .symbol "scaled_amount".toUTF8 && sideField == .symbol "side".toUTF8 then
      let market ← decodeMarketKey addressId key
      let tag ← if side == 1 then some types.shared.AccountPositionType.Deposit
        else if side == 2 then some types.shared.AccountPositionType.Borrow else none
      some (market, tag, ⟨shares⟩)
    else none
  | _ => none

theorem decode_canonical_seizure (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (key : Key) (side : SeizureSide) (shares : I128)
    (identity : addressId (address key.asset) = some key.asset) :
    decodeSeizure addressId (seizureVal address key side shares) = some (key, side, shares) := by
  cases key
  cases side <;> simp [decodeSeizure, seizureVal, decodeMarketKey, field, signed, u32, identity]

def feeSeizureVal (address : Nat → RuntimeVal) (key : Key) (shares : I128) : RuntimeVal :=
  seizureVal address key .Deposit shares

def decodeFeeSeizure (addressId : RuntimeVal → Option Nat) (wire : RuntimeVal) : Option (Key × I128) := do
  let (key, side, shares) ← decodeSeizure addressId wire
  match side with
  | .Deposit => some (key, shares)
  | .Borrow => none

theorem decode_canonical_fee_seizure (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (key : Key) (shares : I128) (identity : addressId (address key.asset) = some key.asset) :
    decodeFeeSeizure addressId (feeSeizureVal address key shares) = some (key, shares) := by
  simp [decodeFeeSeizure, feeSeizureVal, decode_canonical_seizure address addressId key .Deposit shares identity]

structure StagedSeizure where
  cache : market_cache.Cache
  snapshot : Snapshot
  state : GuestLedger.State

def seizeAccruedCache (cache : market_cache.Cache) (side : SeizureSide) (shares : I128) :
    Result market_cache.Cache :=
  match side with
  | .Deposit => market_cache.shares.Cache.absorb_supply_as_revenue cache shares
  | .Borrow => do
    let badDebt ← market_cache.scale.Cache.unscale_borrow_ceil_ray cache shares
    let socialized ← interest.apply_bad_debt_to_supply_index cache badDebt
    market_cache.shares.Cache.burn_debt socialized shares

/-- Both seizure sides commit the cache used for their snapshot. The
borrow side socializes indexed debt before burning the shares. -/
def stageSeizure (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (before : GuestLedger.State) (key : Key) (side : SeizureSide) (shares : I128) :
    Except SupplyError StagedSeizure := do
  if shares.val < 0 then throw (.boundary (.hostError 0 14))
  let store := GuestLedger.commitStorageFrame before.store
  let (_, renewed) ← (loadSyncData ctx address addressId store key).mapError .boundary
  let env := ledgerEnv ctx.storage store info.timestamp address addressId
  let _ ← (poolClock env).mapError .boundary
  let initial ← poolResult (market_cache.Cache.load env key)
  let (synced, capped) ← poolResult (syncWithCeiling env initial)
  let cache ← poolResult (seizeAccruedCache synced side shares)
  let after ← commitSupplyMarket ctx.storage address renewed cache
  let snapshot := PoolAeneas.Proofs.snapOf cache
  return ⟨cache, snapshot, { before with
    store := GuestLedger.startStorageFrame after
    events := recordAccruedMarket ctx address before.events synced capped snapshot false }⟩

def stageFeeSeizure (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (before : GuestLedger.State) (key : Key) (shares : I128) : Except SupplyError StagedSeizure :=
  stageSeizure ctx info address addressId before key .Deposit shares

/-- Exact cash and share accounting for either branch, after accrual. -/
def SeizureAccounting (side : SeizureSide) (shares : I128)
    (synced cache : market_cache.Cache) : Prop :=
  cache.cash = synced.cash ∧
  (side = .Deposit → cache.revenue.val = synced.revenue.val + shares.val ∧
    cache = { synced with revenue := cache.revenue }) ∧
  (side = .Borrow → cache.borrowed.val = synced.borrowed.val - shares.val ∧
    10^24 ≤ cache.supply_index.val ∧ cache.supply_index.val ≤ synced.supply_index.val ∧
    cache = { synced with borrowed := cache.borrowed, supply_index := cache.supply_index })

/-- A successful seizure applies the source arithmetic to the accrued
market, writes that exact cache, and preserves all tracked markets. -/
theorem staged_seizure_matches_accounting
    {ctx info address addressId before key side shares staged view}
    (projection : MarketAccountingProjection ctx.storage view)
    (ran : stageSeizure ctx info address addressId before key side shares = .ok staged) :
    let store := GuestLedger.commitStorageFrame before.store
    (∃ params, readPoolData view store (paramsKey address key) = .ok params) ∧
    (∀ market, readPoolData view (GuestLedger.commitStorageFrame staged.state.store)
      (paramsKey address market) = readPoolData view store (paramsKey address market)) ∧
    (StoredSupplyInvariant view info.timestamp address addressId store key →
    let env := ledgerEnv ctx.storage store info.timestamp address addressId
    ∃ initial synced capped,
      market_cache.Cache.load env key = .ok initial ∧
      ops.synced_market env key = .ok synced ∧
      staged.cache.cash = initial.cash ∧
      ops.seize.apply env ⟨key, side, ⟨shares⟩⟩ = .ok staged.snapshot ∧
      SeizureAccounting side shares synced staged.cache ∧
      staged.state.events = recordAccruedMarket ctx address before.events synced capped staged.snapshot false ∧
      Storage.valueAt (GuestLedger.commitStorageFrame staged.state.store)
        (ctx.storage.slot .persistent (marketKey address key)) =
        some (stateVal (PoolAeneas.Proofs.supplyWritePayload staged.cache)) ∧
      ∀ tracked, StoredSupplyInvariant view info.timestamp address addressId store tracked →
        StoredSupplyInvariant view info.timestamp address addressId
          (GuestLedger.commitStorageFrame staged.state.store) tracked) := by
  dsimp only
  unfold stageSeizure at ran
  split at ran
  · contradiction
  · rename_i nonnegative
    obtain ⟨⟨_, renewed⟩, loaded, ran⟩ := exceptSucceeded ran
    obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨initial, cacheRead, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨synced, capped⟩, syncRun, ran⟩ := exceptSucceeded ran
    obtain ⟨cache, reclassified, ran⟩ := exceptSucceeded ran
    obtain ⟨final, written, ran⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at ran
    subst staged
    refine ⟨?_, ?_, ?_⟩
    · obtain ⟨params, read⟩ := load_sync_data_reads_params (exceptUnmap loaded)
      exact ⟨params, projection.read read⟩
    · intro market
      rw [GuestLedger.commit_untouched_storage]
      exact market_state_write_preserves_params_in_view
        (exceptUnmap loaded) (exceptUnmap written) projection.contract market
    intro healthyInView
    have healthy := projection.loaded (info := info) (exceptUnmap loaded) healthyInView
    let env := ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId
    have read : market_cache.Cache.load env key = .ok initial := poolResultAccepted cacheRead
    have sync : interest.global_sync env initial = .ok synced :=
      sync_with_ceiling_projects (poolResultAccepted syncRun)
    have synchronized : ops.synced_market env key = .ok synced := by
      simp [ops.synced_market, read, sync]
    obtain ⟨old, oldRead, inv, model, _, oldCeiling⟩ := healthy
    have same := Result.ok_injective (oldRead.symm.trans read)
    subst old
    obtain ⟨projected, projectedOk, syncedInv, syncCash, _, _, _, syncedKey⟩ :=
      PoolAeneas.Proofs.spec_imp_eq_ok
        (PoolAeneas.Proofs.synced_market_spec env key initial read inv model)
    have sameSynced := Result.ok_injective (projectedOk.symm.trans synchronized)
    subst projected
    obtain ⟨bounded, value, syncedCeiling⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
      (PoolAeneas.Proofs.global_sync_keeps_ceiling env initial
        (PoolAeneas.Proofs.AccrualDomain.of_poolInv inv model) oldCeiling)
    have sameBounded := Result.ok_injective (value.symm.trans sync)
    subst bounded
    have accepted := poolResultAccepted reclassified
    have nonneg : 0 ≤ shares.val := by omega
    obtain ⟨cacheInv, cash, deposit, borrow⟩ := PoolAeneas.Proofs.seize_cache_spec
      ⟨key, side, ⟨shares⟩⟩ synced cache syncedInv syncedCeiling.supply_value_fits nonneg accepted
    have accounting : ops.seize.apply env ⟨key, side, ⟨shares⟩⟩ =
        .ok (PoolAeneas.Proofs.snapOf cache) := by
      obtain ⟨_, amountOk⟩ := (PoolAeneas.Proofs.require_nonneg_amount_iff env shares).2 nonneg
      simp only [ops.seize.apply, amountOk, synchronized, PoolAeneas.Proofs.ray_from_same, bind_ok]
      change (seizeAccruedCache synced side shares >>= market_cache.Cache.commit) = _
      simp [accepted, PoolAeneas.Proofs.commit_eq]
    have wrote : Storage.putContractData ctx.storage renewed .persistent
        (marketKey address cache.hub_asset)
        (stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) = .ok final := exceptUnmap written
    have keyUnchanged : cache.hub_asset = synced.hub_asset := by
      cases selected : side
      · rw [(deposit selected).2]
      · rw [(borrow selected).2.2]
    have cacheKey := keyUnchanged.trans (syncedKey.trans (loaded_cache_keeps_market_key read))
    have invCeiling := PoolAeneas.Proofs.seize_cache_keeps_ceiling syncedInv syncedCeiling nonneg
      (fun selected => (deposit selected).2) borrow
    refine ⟨initial, synced, capped, read, synchronized, cash.trans syncCash, accounting,
      ⟨cash, deposit, ?_⟩, rfl, ?_, ?_⟩
    · intro selected
      obtain ⟨debt, upper, unchanged⟩ := borrow selected
      exact ⟨debt, cacheInv.si_lo, upper, unchanged⟩
    · rw [GuestLedger.commit_untouched_storage, ← cacheKey]
      exact (Storage.put_contract_data_effect ctx.storage renewed final .persistent _ _ wrote).1
    · intro tracked invariant
      rw [GuestLedger.commit_untouched_storage]
      exact projection.state_write (exceptUnmap loaded) wrote cacheInv invCeiling
        tracked invariant

theorem staged_fee_seizure_matches_accounting
    {ctx info address addressId before key shares staged}
    (ran : stageFeeSeizure ctx info address addressId before key shares = .ok staged)
    (healthy : StoredSupplyInvariant ctx.storage info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    let store := GuestLedger.commitStorageFrame before.store
    let env := ledgerEnv ctx.storage store info.timestamp address addressId
    ∃ synced capped,
      ops.synced_market env key = .ok synced ∧
      ops.seize.apply env ⟨key, .Deposit, ⟨shares⟩⟩ = .ok staged.snapshot ∧
      staged.cache.revenue.val = synced.revenue.val + shares.val ∧
      staged.cache = {synced with revenue := staged.cache.revenue} ∧
      staged.state.events = recordAccruedMarket ctx address before.events synced capped staged.snapshot false ∧
      Storage.valueAt (GuestLedger.commitStorageFrame staged.state.store)
        (ctx.storage.slot .persistent (marketKey address key)) =
        some (stateVal (PoolAeneas.Proofs.supplyWritePayload staged.cache)) ∧
      ∀ tracked, StoredSupplyInvariant ctx.storage info.timestamp address addressId store tracked →
        StoredSupplyInvariant ctx.storage info.timestamp address addressId
          (GuestLedger.commitStorageFrame staged.state.store) tracked := by
  obtain ⟨_, synced, capped, _, synchronized, _, extracted, effect, events, written, preserve⟩ :=
    (staged_seizure_matches_accounting .execution ran).2.2 healthy
  exact ⟨synced, capped, synchronized, extracted, (effect.2.1 rfl).1, (effect.2.1 rfl).2,
    events, written, preserve⟩

def scanSeizures (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) :
    GuestLedger.State → List RuntimeVal → Except SupplyError (List Snapshot × GuestLedger.State)
  | before, [] => .ok ([], before)
  | before, value :: more => do
    let some (key, side, shares) := decodeSeizure addressId value | throw (.boundary .typeMismatch)
    let staged ← stageSeizure ctx info address addressId before key side shares
    let (tail, after) ← scanSeizures ctx info address addressId staged.state more
    return (staged.snapshot :: tail, after)

/-- The state written by each seizure is the input to the next, including
when a deposit and a debt leg use the same market. -/
inductive SeizureLedgerTrace (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) :
    GuestLedger.State → List (Key × SeizureSide × I128) → List Snapshot → GuestLedger.State → Prop
  | nil (state) : SeizureLedgerTrace ctx info address addressId state [] [] state
  | cons {before key side shares initial synced staged more snapshots after}
      (stagedOk : stageSeizure ctx info address addressId before key side shares = .ok staged)
      (loaded : market_cache.Cache.load
        (ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId) key =
          .ok initial)
      (accrued : ops.synced_market
        (ledgerEnv ctx.storage (GuestLedger.commitStorageFrame before.store) info.timestamp address addressId) key =
          .ok synced)
      (cash : staged.cache.cash = initial.cash)
      (accounting : SeizureAccounting side shares synced staged.cache)
      (written : Storage.valueAt (GuestLedger.commitStorageFrame staged.state.store)
        (ctx.storage.slot .persistent (marketKey address key)) =
          some (stateVal (PoolAeneas.Proofs.supplyWritePayload staged.cache)))
      (tail : SeizureLedgerTrace ctx info address addressId staged.state more snapshots after) :
      SeizureLedgerTrace ctx info address addressId before ((key, side, shares) :: more)
        (staged.snapshot :: snapshots) after

theorem scan_seizures_matches_accounting
    {ctx info address addressId before values snapshots after arguments view} (projection : MarketAccountingProjection ctx.storage view) (tracked : Key → Prop)
    (ran : scanSeizures ctx info address addressId before values = .ok (snapshots, after))
    (decoded : values.mapM (decodeSeizure addressId) = some arguments)
    (covered : (∀ arg ∈ arguments, tracked arg.1) ∨
      MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store))
    (initial : ∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    SeizureLedgerTrace ctx info address addressId before arguments snapshots after ∧
      (∀ key, tracked key → StoredSupplyInvariant view info.timestamp address addressId
        (GuestLedger.commitStorageFrame after.store) key) ∧
      (MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame before.store) →
        MarketParamsCovered view address tracked (GuestLedger.commitStorageFrame after.store)) ∧
      MarketParamsUnchanged view address (GuestLedger.commitStorageFrame before.store)
        (GuestLedger.commitStorageFrame after.store) := by
  induction values generalizing before snapshots after arguments with
  | nil =>
    change some [] = some arguments at decoded
    cases decoded
    obtain ⟨rfl, rfl⟩ := Except.ok.inj ran
    exact ⟨.nil _, initial, id, fun _ => rfl⟩
  | cons value more ih =>
    rw [scanSeizures] at ran
    split at ran
    · rename_i key side shares entry
      rw [List.mapM_cons, entry] at decoded
      cases decodedTail : more.mapM (decodeSeizure addressId) with
      | none =>
        rw [decodedTail] at decoded
        contradiction
      | some args =>
        rw [decodedTail] at decoded
        change some ((key, side, shares) :: args) = some arguments at decoded
        cases decoded
        obtain ⟨staged, accounted, ran⟩ := exceptSucceeded ran
        obtain ⟨⟨tail, final⟩, scanned, ran⟩ := exceptSucceeded ran
        obtain ⟨rfl, rfl⟩ := Except.ok.inj ran
        obtain ⟨read, frame, accounting⟩ := staged_seizure_matches_accounting projection accounted
        have target := market_target_covered covered (fun named => named (key, side, shares) (by simp)) read
        obtain ⟨_, _, _, loaded, synced, cash, _, effect, _, written, preserve⟩ :=
          accounting (initial key target)
        have keeps := fun (old : MarketParamsCovered view address tracked
          (GuestLedger.commitStorageFrame before.store)) => old.of_params_frame frame
        obtain ⟨steps, preserved, params, retained⟩ := ih scanned decodedTail
          (covered.imp (fun named arg member => named arg (List.mem_cons_of_mem _ member)) keeps)
          (fun market member => preserve market (initial market member))
        exact ⟨.cons accounted loaded synced cash effect written steps, preserved, params ∘ keeps,
          fun market => (retained market).trans (frame market)⟩
    · contradiction

private def invokeOwnerSeizureBatch (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (scan : GuestLedger.State → List RuntimeVal → Except SupplyError (List Snapshot × GuestLedger.State))
    (auth : GuestAuth.State) (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SupplyError (Unit × GuestLedger.State) := do
  let values ← (readBatchArgument auth.objects wire).mapError .boundary
  let checked ← (authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth).mapError .boundary
  let renewed ← renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects }
  let (snapshots, after) ← scan renewed values
  return ((), publishMarketSnapshots ctx address after snapshots (GuestLedger.commitStorageFrame after.store))

/-- Owner-authorized mixed seizure batch used by Controller bad-debt cleanup. -/
def invokeSeizuresOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (auth : GuestAuth.State) (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SupplyError (Unit × GuestLedger.State) :=
  invokeOwnerSeizureBatch ctx address (scanSeizures ctx info address addressId) auth before wire

theorem seizures_authorize_and_publish_snapshots {ctx info address addressId auth before wire final}
    (ran : invokeSeizuresOnLedger ctx info address addressId auth before wire = .ok ((), final)) :
    ∃ values checked renewed snapshots after,
      readBatchArgument auth.objects wire = .ok values ∧
      authorizeOwner ctx.storage (GuestLedger.commitStorageFrame before.store) auth = .ok checked ∧
      renewPoolSupplyInstance ctx { before with auth := checked.auth, objects := checked.objects } = .ok renewed ∧
      scanSeizures ctx info address addressId renewed values = .ok (snapshots, after) ∧
      final = publishMarketSnapshots ctx address after snapshots (GuestLedger.commitStorageFrame after.store) := by
  unfold invokeSeizuresOnLedger invokeOwnerSeizureBatch at ran
  obtain ⟨values, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, authorized, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨snapshots, after⟩, scanned, ran⟩ := exceptSucceeded ran
  exact ⟨values, checked, renewed, snapshots, after, exceptUnmap decoded, exceptUnmap authorized,
    renewal, scanned, (congrArg Prod.snd (Except.ok.inj ran)).symm⟩

theorem seizure_batch_failure_rolls_back {ctx info address addressId auth before wire error}
    (failed : invokeSeizuresOnLedger ctx info address addressId auth before wire = .error error) :
    Transaction.step (invokeSeizuresOnLedger ctx info address addressId auth) before wire =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- Seizure runs every deposit-side fee entry in order. The production Pool
seizure batch allows repeated markets and publishes one ordered snapshot batch. -/
def scanFeeSeizures (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) :
    GuestLedger.State → List RuntimeVal → Except SupplyError (List Snapshot × GuestLedger.State)
  | state, [] => .ok ([], state)
  | state, value :: more => do
    let some (key, shares) := decodeFeeSeizure addressId value | throw (.boundary .typeMismatch)
    let staged ← stageFeeSeizure ctx info address addressId state key shares
    let (tail, after) ← scanFeeSeizures ctx info address addressId staged.state more
    return (staged.snapshot :: tail, after)

/-- Deposit-side branch of the owner-only Pool seizure entry. -/
def invokeFeeSeizuresOnLedger (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (auth : GuestAuth.State) (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SupplyError (Unit × GuestLedger.State) :=
  invokeOwnerSeizureBatch ctx address (scanFeeSeizures ctx info address addressId) auth before wire

private theorem fee_scan_preserves_markets {ctx info address addressId before values snapshots after}
    (tracked : Key → Prop)
    (ran : scanFeeSeizures ctx info address addressId before values = .ok (snapshots, after))
    (covers : ∀ value ∈ values, ∀ key shares, decodeFeeSeizure addressId value = some (key, shares) → tracked key)
    (initial : ∀ key, tracked key → StoredSupplyInvariant ctx.storage info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    ∀ key, tracked key → StoredSupplyInvariant ctx.storage info.timestamp address addressId
      (GuestLedger.commitStorageFrame after.store) key := by
  induction values generalizing before snapshots after with
  | nil =>
    simp only [scanFeeSeizures, Except.ok.injEq, Prod.mk.injEq] at ran
    obtain ⟨_, rfl⟩ := ran
    exact initial
  | cons value more ih =>
    rw [scanFeeSeizures] at ran
    split at ran
    · rename_i key shares decoded
      obtain ⟨staged, accounted, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨tail, final⟩, scanned, ran⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨_, rfl⟩ := ran
      obtain ⟨_, _, _, _, _, _, _, _, preserves⟩ := staged_fee_seizure_matches_accounting accounted
        (initial key (covers value (by simp) key shares decoded))
      exact ih scanned (fun value member => covers value (List.mem_cons_of_mem _ member))
        (fun market member => preserves market (initial market member))
    · contradiction

theorem fee_seizures_preserve_markets {ctx info address addressId auth before wire final}
    (tracked : Key → Prop)
    (ran : invokeFeeSeizuresOnLedger ctx info address addressId auth before wire = .ok ((), final))
    (covers : ∀ values, readBatchArgument auth.objects wire = .ok values →
      ∀ value ∈ values, ∀ key shares, decodeFeeSeizure addressId value = some (key, shares) → tracked key)
    (initial : ∀ key, tracked key → StoredSupplyInvariant ctx.storage info.timestamp address addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    ∀ key, tracked key → StoredSupplyInvariant ctx.storage info.timestamp address addressId
      (GuestLedger.commitStorageFrame final.store) key := by
  unfold invokeFeeSeizuresOnLedger invokeOwnerSeizureBatch at ran
  obtain ⟨values, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, _, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨snapshots, after⟩, scanned, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨_, rfl⟩ := ran
  intro key member
  change StoredSupplyInvariant ctx.storage info.timestamp address addressId
    (GuestLedger.commitStorageFrame (GuestLedger.startStorageFrame
      (GuestLedger.commitStorageFrame after.store))) key
  rw [GuestLedger.commit_untouched_storage]
  exact fee_scan_preserves_markets tracked scanned (covers values (exceptUnmap decoded))
    (fun market included => supply_instance_renewal_preserves_markets renewal (initial market included))
    key member

theorem fee_seizure_failure_restores_ledger {ctx info address addressId auth before wire error}
    (failed : invokeFeeSeizuresOnLedger ctx info address addressId auth before wire = .error error) :
    Transaction.step (invokeFeeSeizuresOnLedger ctx info address addressId auth) before wire =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- The stores that roll back together. The meter is deliberately separate. -/
structure MeteredEffects where
  accounting : Effects
  contractTtl : ContractTtl.State

/-- The native VM drops transient memory on frame pop. The peak continues
to account for the maximum observed memory usage. -/
def refundMemory (memory : Budget.Dimension) (amount : UInt64) : Budget.Dimension :=
  { memory with consumed := memory.consumed - min memory.consumed amount }

theorem refund_preserves_peak (memory : Budget.Dimension) (amount : UInt64) :
    (refundMemory memory amount).peak = memory.peak := rfl

def refundMeter (meter : Budget.Meter) (amount : UInt64) : Budget.Meter :=
  { meter with normal := { meter.normal with memory := refundMemory meter.normal.memory amount } }

inductive SupplyHostOp where
  | charge (kind : Budget.CostType) (iterations : UInt64) (input : Option UInt64)
  | refund (amount : UInt64)
  | renewInstance
  | renewPersistent (key : RuntimeVal)
  | meteredStorage (run : GuestLedger.Store → Budget.Meter →
      Except SorobanLean.Wasm.Trap GuestLedger.Store × Budget.Meter)
  | write (key value : RuntimeVal)
  | publish (snapshots : List Snapshot)
  | reject (error : SorobanLean.Wasm.Trap)

def supplyLegEffects (address : Nat → RuntimeVal) (requested : Key)
    (cache : market_cache.Cache) : List SupplyHostOp :=
  [.renewPersistent (paramsKey address requested),
   .renewPersistent (marketKey address requested),
   .write (marketKey address cache.hub_asset)
     (stateVal (PoolAeneas.Proofs.supplyWritePayload cache))]

/-- Ledger effects after instance renewal. Each leg retains the requested
key and the exact cache returned by the extracted accounting step. -/
def supplyEffectTrace (address : Nat → RuntimeVal)
    (steps : List (Key × market_cache.Cache)) (snapshots : List Snapshot) : List SupplyHostOp :=
  (steps.flatMap fun (key, cache) => supplyLegEffects address key cache) ++ [.publish snapshots]

def budgetError : Budget.MeterError → SorobanLean.Wasm.Trap
  | .internalError => .hostError 7 7
  | .exceededLimit => .hostError 7 5

def supplyHostStep (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (schedule : Budget.Schedule) (state : MeteredEffects) (meter : Budget.Meter) :
    SupplyHostOp → Except SorobanLean.Wasm.Trap MeteredEffects × Budget.Meter
  | .charge kind iterations input =>
    let charged := Budget.bulkCharge schedule meter kind iterations input
    (charged.1.map (fun _ => state) |>.mapError budgetError, charged.2)
  | .refund amount => (.ok state, refundMeter meter amount)
  | .renewInstance =>
    let frame := GuestLedger.startStorageFrame state.accounting.store
    let refs := GuestExecutableStorage.effectiveReferences frame state.contractTtl
    let next := ContractTtl.extendBoth ctx.ttlContext refs ctx.time ctx.contractId 518400 3110400
    let projected := next.map fun ttl =>
      { contractTtl := ttl
        accounting := { state.accounting with
          store := GuestLedger.commitStorageFrame (GuestExecutableStorage.projectStorage ttl frame) } }
    (projected.mapError GuestContractTtl.errorTrap, meter)
  | .renewPersistent key =>
    let next := Storage.extendContractDataTtl ctx.storage state.accounting.store ctx.time
      .persistent key 518400 3110400
    ((next.map fun store => { state with accounting := { state.accounting with store } }).mapError
      GuestStorage.errorTrap, meter)
  | .meteredStorage run =>
    let (result, charged) := run state.accounting.store meter
    (result.map fun store => { state with accounting := { state.accounting with store } }, charged)
  | .write key value =>
    let next := Storage.putContractData ctx.storage state.accounting.store .persistent key value
    ((next.map fun store => { state with accounting := { state.accounting with store } }).mapError
      GuestStorage.errorTrap, meter)
  | .publish snapshots =>
    let events := if snapshots.isEmpty then state.accounting.events else
      GuestEvents.record state.accounting.events ctx.contractId batchTopics
        (.vector (snapshots.map (snapshotVal address)))
    (.ok { state with accounting := { state.accounting with events } }, meter)
  | .reject error => (.error error, meter)

def runSupplyHostTrace (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (schedule : Budget.Schedule)
    (state : MeteredEffects) (meter : Budget.Meter) :
    List SupplyHostOp → Except SorobanLean.Wasm.Trap MeteredEffects × Budget.Meter
  | [] => (.ok state, meter)
  | op :: rest =>
    match supplyHostStep ctx address schedule state meter op with
    | (.error error, charged) => (.error error, charged)
    | (.ok next, charged) => runSupplyHostTrace ctx address schedule next charged rest

private theorem loaded_sync_data_renews_market {ctx address addressId before key sync after}
    (loaded : loadSyncData ctx address addressId before key = .ok (sync, after)) :
    renewMarket ctx.storage ctx.time address before key = .ok after := by
  unfold loadSyncData at loaded
  simp only [Bind.bind, Except.bind] at loaded
  split at loaded
  · contradiction
  split at loaded
  · split at loaded
    · contradiction
    split at loaded
    · cases ttl : renewMarket ctx.storage ctx.time address before key with
      | error error => simp [ttl, Except.mapError] at loaded
      | ok next =>
        simp [ttl, Except.mapError, Pure.pure, Except.pure] at loaded
        rw [loaded.2]
    · contradiction
  · contradiction

/-- Derive the ordered effect trace from the public scan's successful
decode, ledger reads and Aeneas write witnesses. Replaying the typed
effects reconstructs the staged store and published event. -/
theorem supply_scan_effect_trace {ctx info address addressId seen store values legs after}
    (scanned : scanLedgerEntries ctx info address addressId seen store values = .ok (legs, after)) :
    ∃ steps : List (Key × market_cache.Cache),
      steps.length = legs.length ∧
      ∀ (events : GuestEvents.Buffer) (ttl : ContractTtl.State)
          (schedule : Budget.Schedule) (meter : Budget.Meter),
        runSupplyHostTrace ctx address schedule ⟨⟨store, events⟩, ttl⟩ meter
          (supplyEffectTrace address steps (legs.map Prod.snd)) =
          (.ok ⟨⟨after, if legs.isEmpty then events else
            GuestEvents.record events ctx.contractId batchTopics
              (.vector (legs.map fun leg => snapshotVal address leg.2))⟩, ttl⟩, meter) := by
  have writes := (scanned_supply_ledger_writes_and_distinct_markets scanned).1
  -- Keep the complete snapshot vector fixed across the induction. A batch
  -- publishes once, after all legs have updated the same staged store.
  suffices ∃ steps : List (Key × market_cache.Cache),
      steps.length = legs.length ∧
      ∀ snapshots (events : GuestEvents.Buffer) (ttl : ContractTtl.State)
          (schedule : Budget.Schedule) (meter : Budget.Meter),
        runSupplyHostTrace ctx address schedule ⟨⟨store, events⟩, ttl⟩ meter
          (supplyEffectTrace address steps snapshots) =
          (.ok ⟨⟨after, if snapshots.isEmpty then events else
            GuestEvents.record events ctx.contractId batchTopics
              (.vector (snapshots.map (snapshotVal address)))⟩, ttl⟩, meter) by
    obtain ⟨steps, length, replay⟩ := this
    refine ⟨steps, length, fun events ttl schedule meter => ?_⟩
    simpa [List.map_map, Function.comp_def] using replay (legs.map Prod.snd) events ttl schedule meter
  clear scanned
  induction writes with
  | nil store =>
    exact ⟨[], rfl, fun _ _ _ _ _ => rfl⟩
  | @cons store value values legs after entry staged sync renewed decoded loaded written accounting tail ih =>
    obtain ⟨steps, length, replay⟩ := ih
    have renewal := loaded_sync_data_renews_market loaded
    unfold renewMarket at renewal
    cases params : Storage.extendContractDataTtl ctx.storage store ctx.time .persistent
        (paramsKey address entry.action.hub_asset) 518400 3110400 with
    | error err => simp [params, Bind.bind, Except.bind] at renewal
    | ok middle =>
      have state : Storage.extendContractDataTtl ctx.storage middle ctx.time .persistent
          (marketKey address entry.action.hub_asset) 518400 3110400 = .ok renewed := by
        simpa [params, Bind.bind, Except.bind] using renewal
      refine ⟨(entry.action.hub_asset, staged.cache) :: steps, by simp [length], ?_⟩
      intro snapshots events ttl schedule meter
      simpa only [supplyEffectTrace, List.flatMap_cons, List.append_assoc, supplyLegEffects,
        List.cons_append, List.nil_append, runSupplyHostTrace, supplyHostStep,
        params, state, written, Except.map, Except.mapError] using replay snapshots events ttl schedule meter

def runMeteredSupply (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (schedule : Budget.Schedule)
    (before : MeteredEffects) (meter : Budget.Meter) (ops : List SupplyHostOp) :
    Except SorobanLean.Wasm.Trap Unit × MeteredEffects × Budget.Meter :=
  match runSupplyHostTrace ctx address schedule before meter ops with
  | (.ok next, charged) => (.ok (), next, charged)
  | (.error error, charged) => (.error error, before, charged)

private theorem trace_after_success {ctx address schedule} (earlier later : List SupplyHostOp)
    (before middle : MeteredEffects) (meter metered : Budget.Meter)
    (accepted : runSupplyHostTrace ctx address schedule before meter earlier = (.ok middle, metered)) :
    runSupplyHostTrace ctx address schedule before meter (earlier ++ later) =
      runSupplyHostTrace ctx address schedule middle metered later := by
  induction earlier generalizing before meter with
  | nil =>
    simp [runSupplyHostTrace] at accepted
    obtain ⟨rfl, rfl⟩ := accepted
    rfl
  | cons op earlier ih =>
    cases checkpoint : supplyHostStep ctx address schedule before meter op with
    | mk outcome charged =>
      cases outcome with
      | error error => simp [runSupplyHostTrace, checkpoint] at accepted
      | ok next =>
        have followed : runSupplyHostTrace ctx address schedule next charged earlier = (.ok middle, metered) := by
          simpa [runSupplyHostTrace, checkpoint] using accepted
        simpa [runSupplyHostTrace, checkpoint] using ih next charged followed

/-- Failure at any supplied Host checkpoint returns its exact trap, keeps all
three pre-call stores (data, events, and contract TTL), and keeps the meter
produced by the failed operation. Later checkpoints are skipped. -/
theorem supply_checkpoint_failure_rolls_back {ctx address schedule before middle meter metered charged error}
    (earlier later : List SupplyHostOp) (op : SupplyHostOp)
    (accepted : runSupplyHostTrace ctx address schedule before meter earlier = (.ok middle, metered))
    (failed : supplyHostStep ctx address schedule middle metered op = (.error error, charged)) :
    runMeteredSupply ctx address schedule before meter (earlier ++ op :: later) =
      (.error error, before, charged) := by
  unfold runMeteredSupply
  rw [trace_after_success earlier (op :: later) before middle meter metered accepted]
  simp [runSupplyHostTrace, failed]

/-- Refunds from frames freed during unwind take effect after the error.
They affect the retained meter while ledger rollback remains atomic. -/
def runMeteredSupplyWithUnwind (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (schedule : Budget.Schedule) (before : MeteredEffects) (meter : Budget.Meter)
    (ops : List SupplyHostOp) (unwindRefunds : List UInt64) :
    Except SorobanLean.Wasm.Trap Unit × MeteredEffects × Budget.Meter :=
  let (result, committed, charged) := runMeteredSupply ctx address schedule before meter ops
  (result, committed, unwindRefunds.foldl refundMeter charged)

theorem supply_failure_with_unwind_refunds {ctx address schedule before middle meter metered charged error}
    (earlier later : List SupplyHostOp) (op : SupplyHostOp) (refunds : List UInt64)
    (accepted : runSupplyHostTrace ctx address schedule before meter earlier = (.ok middle, metered))
    (failed : supplyHostStep ctx address schedule middle metered op = (.error error, charged)) :
    runMeteredSupplyWithUnwind ctx address schedule before meter (earlier ++ op :: later) refunds =
      (.error error, before, refunds.foldl refundMeter charged) := by
  simp [runMeteredSupplyWithUnwind,
    supply_checkpoint_failure_rolls_back earlier later op accepted failed]

theorem supply_budget_failure {ctx address schedule before middle meter metered charged}
    (earlier later : List SupplyHostOp) (kind : Budget.CostType)
    (iterations : UInt64) (input : Option UInt64)
    (accepted : runSupplyHostTrace ctx address schedule before meter earlier = (.ok middle, metered))
    (exhausted : Budget.bulkCharge schedule metered kind iterations input =
      (.error .exceededLimit, charged)) :
    runMeteredSupply ctx address schedule before meter
      (earlier ++ .charge kind iterations input :: later) =
      (.error (.hostError 7 5), before, charged) := by
  apply supply_checkpoint_failure_rolls_back earlier later _ accepted
  simp [supplyHostStep, exhausted, budgetError, Except.map, Except.mapError]

theorem supply_persistent_ttl_failure {ctx address schedule before middle meter metered cause}
    (earlier later : List SupplyHostOp) (key : RuntimeVal)
    (accepted : runSupplyHostTrace ctx address schedule before meter earlier = (.ok middle, metered))
    (denied : Storage.extendContractDataTtl ctx.storage middle.accounting.store ctx.time
      .persistent key 518400 3110400 = .error cause) :
    runMeteredSupply ctx address schedule before meter (earlier ++ .renewPersistent key :: later) =
      (.error (GuestStorage.errorTrap cause), before, metered) := by
  apply supply_checkpoint_failure_rolls_back earlier later _ accepted
  simp [supplyHostStep, denied, Except.map, Except.mapError]

theorem supply_instance_or_code_ttl_failure {ctx address schedule before middle meter metered cause}
    (earlier later : List SupplyHostOp)
    (accepted : runSupplyHostTrace ctx address schedule before meter earlier = (.ok middle, metered))
    (denied : ContractTtl.extendBoth ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences (GuestLedger.startStorageFrame middle.accounting.store)
        middle.contractTtl) ctx.time ctx.contractId 518400 3110400 = .error cause) :
    runMeteredSupply ctx address schedule before meter (earlier ++ .renewInstance :: later) =
      (.error (GuestContractTtl.errorTrap cause), before, metered) := by
  apply supply_checkpoint_failure_rolls_back earlier later _ accepted
  simp [supplyHostStep, denied, Except.map, Except.mapError]

/-- The accounting witness identifies the reached assertion. The same
checkpoint retains its specific contract code and rolls back prior effects. -/
theorem supply_guard_error_rolls_back {ctx address schedule before middle meter metered env entry guard}
    (earlier later : List SupplyHostOp)
    (accepted : runSupplyHostTrace ctx address schedule before meter earlier = (.ok middle, metered))
    (reached : ReachedSupplyGuard env entry guard) :
    ops.supply.apply env entry = Result.fail .assertionFailure ∧
      runMeteredSupply ctx address schedule before meter (earlier ++ .reject guard.trap :: later) =
        (.error guard.trap, before, metered) := by
  exact ⟨reached_supply_guard_rejects reached,
    supply_checkpoint_failure_rolls_back earlier later (.reject guard.trap) accepted rfl⟩

/-- Enter the signed authorization manager with the actual Pool owner and
the current Supply frame. The authentication callback is supplied by the
Host, including custom-account effects if present. -/
def authorizeSignedOwner (ctx : GuestLedger.Context)
    (authenticate : SignedAuthorization.Authenticate MeteredEffects)
    (before : SignedAuthorization.State MeteredEffects) :
    Except SorobanLean.Wasm.Trap (SignedAuthorization.State MeteredEffects) := do
  let some config := ctx.signedAuthorization | throw SignedAuthorization.internalError
  let current :: _ := before.frames | throw SignedAuthorization.internalError
  unless current.contract = ctx.contractId ∧ current.function = "supply" do
    throw SignedAuthorization.invalidAction
  let owner ← (Storage.getContractData ctx.storage before.effects.accounting.store .instance
      (.vector [.symbol "Owner".toUTF8])).mapError fun
    | .missingValue => .hostError 0 2100
    | error => GuestStorage.errorTrap error
  let address ← match owner with
    | .address id => pure (StrKey.Address.account id)
    | .contractAddress id => pure (StrKey.Address.contract id)
    | _ => throw GuestObjects.invalidValue
  SignedAuthorization.authorize config authenticate before address .current

/-- The signed Supply model can use the shared classic-account verifier.
Custom account callbacks use the caller-supplied authenticator above. -/
def authenticateClassicSupply (ctx : SacClassic.Context) (ledger : SacClassic.State) :
    SignedAuthorization.Authenticate MeteredEffects := fun before request => do
  let .account signer := request.address | throw SignedAuthorization.invalidAction
  ClassicAccountAuth.check ctx ledger signer request.payload request.signature
  return before

/-- The authorization prefix accounts for charges before the authorization
decision. Both it and the subsequent Supply operations share a savepoint. -/
def runSignedMeteredSupply (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (authenticate : SignedAuthorization.Authenticate MeteredEffects) (schedule : Budget.Schedule)
    (before : SignedAuthorization.State MeteredEffects) (meter : Budget.Meter)
    (authorization ops : List SupplyHostOp) (unwindRefunds : List UInt64) :
    Except SorobanLean.Wasm.Trap Unit × SignedAuthorization.State MeteredEffects × Budget.Meter :=
  let finishError := fun error charged =>
    (.error error, before, unwindRefunds.foldl refundMeter charged)
  match runSupplyHostTrace ctx address schedule before.effects meter authorization with
  | (.error error, charged) => finishError error charged
  | (.ok pending, charged) =>
    match authorizeSignedOwner ctx authenticate (before.withEffects pending) with
    | .error error => finishError error charged
    | .ok admitted =>
      match runMeteredSupplyWithUnwind ctx address schedule admitted.effects charged ops unwindRefunds with
      | (.error error, _, finalMeter) => (.error error, before, finalMeter)
      | (.ok (), after, finalMeter) => (.ok (), admitted.withEffects after, finalMeter)

/-- Every rejected signed invocation restores its full pre-call savepoint. -/
theorem signed_supply_error_restores_savepoint
    {ctx address authenticate schedule before meter authorization ops refunds error}
    (failed : (runSignedMeteredSupply ctx address authenticate schedule before meter
      authorization ops refunds).1 = .error error) :
    (runSignedMeteredSupply ctx address authenticate schedule before meter
      authorization ops refunds).2.1 = before := by
  cases prefixResult : runSupplyHostTrace ctx address schedule before.effects meter authorization with
  | mk outcome charged =>
    cases outcome with
    | error failure => simp [runSignedMeteredSupply, prefixResult]
    | ok pending =>
      cases authResult : authorizeSignedOwner ctx authenticate (before.withEffects pending) with
      | error failure => simp [runSignedMeteredSupply, prefixResult, authResult]
      | ok admitted =>
        rcases executed : runMeteredSupplyWithUnwind ctx address schedule admitted.effects charged
            ops refunds with ⟨result, after, finalMeter⟩
        cases result with
        | error failure => simp [runSignedMeteredSupply, prefixResult, authResult, executed]
        | ok success =>
          simp [runSignedMeteredSupply, prefixResult, authResult, executed] at failed

/-- An accepted signed call commits the nonce recorded by authorization and
the accounting effects of the successful Supply trace. -/
theorem signed_supply_success_commits
    {ctx address authenticate schedule before meter authorization ops refunds pending authMeter admitted after charged}
    (prefixDone : runSupplyHostTrace ctx address schedule before.effects meter authorization =
      (.ok pending, authMeter))
    (authorized : authorizeSignedOwner ctx authenticate (before.withEffects pending) = .ok admitted)
    (executed : runSupplyHostTrace ctx address schedule admitted.effects authMeter ops =
      (.ok after, charged)) :
    runSignedMeteredSupply ctx address authenticate schedule before meter authorization ops refunds =
      (.ok (), admitted.withEffects after, refunds.foldl refundMeter charged) := by
  simp [runSignedMeteredSupply, prefixDone, authorized, runMeteredSupplyWithUnwind,
    runMeteredSupply, executed]


theorem signed_supply_prefix_failure_rolls_back
    {ctx address authenticate schedule before meter authorization ops refunds charged error}
    (failed : runSupplyHostTrace ctx address schedule before.effects meter authorization =
      (.error error, charged)) :
    runSignedMeteredSupply ctx address authenticate schedule before meter authorization ops refunds =
      (.error error, before, refunds.foldl refundMeter charged) := by
  simp [runSignedMeteredSupply, failed]

theorem signed_supply_denial_rolls_back
    {ctx address authenticate schedule before meter authorization ops refunds pending charged error}
    (prefixDone : runSupplyHostTrace ctx address schedule before.effects meter authorization =
      (.ok pending, charged))
    (denied : authorizeSignedOwner ctx authenticate (before.withEffects pending) = .error error) :
    runSignedMeteredSupply ctx address authenticate schedule before meter authorization ops refunds =
      (.error error, before, refunds.foldl refundMeter charged) := by
  simp [runSignedMeteredSupply, prefixDone, denied]

theorem signed_supply_checkpoint_failure_rolls_back
    {ctx address authenticate schedule before pending admitted middle meter authMeter metered charged error}
    (authorization earlier later : List SupplyHostOp) (op : SupplyHostOp) (refunds : List UInt64)
    (prefixDone : runSupplyHostTrace ctx address schedule before.effects meter authorization =
      (.ok pending, authMeter))
    (authorized : authorizeSignedOwner ctx authenticate (before.withEffects pending) = .ok admitted)
    (accepted : runSupplyHostTrace ctx address schedule admitted.effects authMeter earlier =
      (.ok middle, metered))
    (failed : supplyHostStep ctx address schedule middle metered op = (.error error, charged)) :
    runSignedMeteredSupply ctx address authenticate schedule before meter
      authorization (earlier ++ op :: later) refunds =
      (.error error, before, refunds.foldl refundMeter charged) := by
  simp [runSignedMeteredSupply, prefixDone, authorized,
    supply_failure_with_unwind_refunds earlier later op refunds accepted failed]

end LendingVerification.PoolSupplyHost
