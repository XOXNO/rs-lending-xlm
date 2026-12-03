import ControllerAeneas.Proofs.SupplyRiskLoad
import ControllerAeneas.Proofs.SupplySourceMarkets
import ControllerAeneas.Proofs.SpokeUsage
import ControllerAeneas.Proofs.SupplyPayments
import ControllerAeneas.Proofs.SupplyDeposit
import ControllerAeneas.Proofs.SupplyEntry
import ControllerAeneas.Proofs.AccountLoad
import ControllerAeneas.Proofs.SupplyMerge
import PoolSupplyHost
import SorobanLean.Host.StellarAsset

namespace LendingVerification.ControllerSupplyHost

open Aeneas.Std SorobanLean.Host
open SorobanLean.Wasm (Trap)
open PoolSupplyHost (Entry Key Mutation exceptSucceeded exceptUnmap)
open ControllerAeneas.Proofs (supply_position_row_exact)

def amountError : Trap := .hostError 0 14

/-- The SDK balance return is a signed i128. Use the extracted checked
subtraction from the production token helper. -/
def receipt (pre post : RuntimeVal) : Except Trap I128 :=
  match pre, post with
  | .int128 .signed before, .int128 .signed after =>
    match (controller_aeneas.receipt.checked_receipt ⟨before⟩ ⟨after⟩).match with
    | .ok (some received) => .ok received
    | _ => .error amountError
  | _, _ => .error .typeMismatch

theorem receipt_exact {before after : BitVec 128} {delta : I128}
    (measured : receipt (.int128 .signed before) (.int128 .signed after) = .ok delta) :
    delta.val = after.toInt - before.toInt := by
  let pre : I128 := ⟨before⟩
  let post : I128 := ⟨after⟩
  have spec := core.num.checked_sub_IScalar_bv_spec post pre
  cases h : core.num.checked_sub_IScalar post pre with
  | none =>
    have sub : I128.checked_sub ⟨after⟩ ⟨before⟩ = none := h
    simp [receipt, controller_aeneas.receipt.checked_receipt, sub] at measured
  | some value =>
    have sub : I128.checked_sub ⟨after⟩ ⟨before⟩ = some value := h
    simp [receipt, controller_aeneas.receipt.checked_receipt, sub] at measured
    subst delta
    rw [h] at spec
    exact spec.2.2.1

theorem receipt_overflow {before after : BitVec 128}
    (outside : after.toInt - before.toInt < I128.min ∨ I128.max < after.toInt - before.toInt) :
    receipt (.int128 .signed before) (.int128 .signed after) = .error amountError := by
  let pre : I128 := ⟨before⟩
  let post : I128 := ⟨after⟩
  have spec := core.num.checked_sub_IScalar_bv_spec post pre
  cases h : core.num.checked_sub_IScalar post pre with
  | none =>
    have sub : I128.checked_sub ⟨after⟩ ⟨before⟩ = none := h
    simp [receipt, controller_aeneas.receipt.checked_receipt, sub]
  | some delta =>
    rw [h] at spec
    have low : I128.min ≤ after.toInt - before.toInt := by
      simpa [I128.min, IScalar.min, IScalarTy.numBits, pre, post, IScalar.val] using spec.1
    have high : after.toInt - before.toInt ≤ I128.max := by
      simpa [I128.max, IScalar.max, IScalarTy.numBits, pre, post, IScalar.val] using spec.2.1
    omega

private theorem receipt_inputs {pre post : RuntimeVal} {delta : I128}
    (measured : receipt pre post = .ok delta) :
    ∃ before after, pre = .int128 .signed before ∧ post = .int128 .signed after ∧
      delta.val = after.toInt - before.toInt := by
  cases pre <;> try (simp [receipt] at measured; done)
  rename_i preSign before
  cases post <;> try (simp [receipt] at measured; done)
  rename_i postSign after
  cases preSign <;> cases postSign <;> try (simp [receipt] at measured; done)
  exact ⟨before, after, rfl, rfl, receipt_exact measured⟩

abbrev pushSupplyFrame := PoolSupplyHost.pushAuthFrame
abbrev popSignedFrame := PoolSupplyHost.popSignedFrame
abbrev callSac := PoolSupplyHost.callSac

/-- These calls target the same token contract and measure the same Pool
address on both sides of the transfer. Each call threads its successor
ledger, including any token TTL and event effects. -/
def measureSacReceipt (assetAddress : Nat → RuntimeVal) (token : GuestLedger.Context)
    (check : StellarAsset.Authorize)
    (state : GuestLedger.State) (caller : StellarAsset.Address) (pool : BitVec 256)
    (key : Key) (requested : I128) : Except Trap (I128 × GuestLedger.State) := do
  if requested.val ≤ 0 then throw amountError
  unless assetAddress key.asset = .contractAddress token.contractId do throw .typeMismatch
  let destination := RuntimeVal.contractAddress pool
  let (pre, read) ← callSac token state "balance" [destination] check
  let (_, transferred) ← callSac token read "transfer"
    [caller.value, destination, .int128 .signed requested.bv] check
  let (post, next) ← callSac token transferred "balance" [destination] check
  let received ← receipt pre post
  return (received, next)

theorem sac_measurement_reads_balances
    {assetAddress token check state caller pool key requested received next}
    (prepared : measureSacReceipt assetAddress token check state caller pool key requested =
      .ok (received, next)) :
    ∃ (before after : BitVec 128) (read : GuestLedger.State)
      (transferred : RuntimeVal × GuestLedger.State),
      callSac token state "balance" [.contractAddress pool] check =
        .ok (.int128 .signed before, read) ∧
      callSac token read "transfer"
        [caller.value, .contractAddress pool, .int128 .signed requested.bv] check = .ok transferred ∧
      callSac token transferred.2 "balance" [.contractAddress pool] check =
        .ok (.int128 .signed after, next) ∧
      assetAddress key.asset = .contractAddress token.contractId ∧
      received.val = after.toInt - before.toInt := by
  unfold measureSacReceipt at prepared
  by_cases positive : requested.val ≤ 0
  · simp [positive, Bind.bind, Except.bind, throw] at prepared
  by_cases sameToken : assetAddress key.asset = .contractAddress token.contractId
  · simp only [positive, sameToken, ↓reduceIte, Bind.bind, Except.bind] at prepared
    cases read : callSac token state "balance" [.contractAddress pool] check with
    | error err => simp [read] at prepared
    | ok pre =>
      obtain ⟨value, readState⟩ := pre
      cases sent : callSac token readState "transfer"
          [caller.value, .contractAddress pool, .int128 .signed requested.bv] check with
      | error err => simp [read, sent] at prepared
      | ok transferred =>
        obtain ⟨transferValue, transferState⟩ := transferred
        cases observed : callSac token transferState "balance" [.contractAddress pool] check with
        | error err => simp [read, sent, observed] at prepared
        | ok post =>
          obtain ⟨observedValue, observedState⟩ := post
          simp only [read, sent, observed] at prepared
          cases measured : receipt value observedValue with
          | error err => simp [measured] at prepared
          | ok measuredAmount =>
            obtain ⟨before, after, rfl, rfl, delta⟩ := receipt_inputs measured
            simp [measured, Pure.pure, Except.pure] at prepared
            obtain ⟨rfl, rfl⟩ := prepared
            exact ⟨before, after, readState, (transferValue, transferState),
              rfl, sent, observed, sameToken, delta⟩
  · simp [positive, sameToken, Bind.bind, Except.bind, throw] at prepared

def prepareSacLeg (assetAddress : Nat → RuntimeVal) (token : GuestLedger.Context)
    (check : StellarAsset.Authorize)
    (state : GuestLedger.State) (caller : StellarAsset.Address) (pool : BitVec 256)
    (key : Key) (readOld : Except Trap I128) (requested : I128) : Except Trap (Entry × GuestLedger.State) := do
  let (received, next) ← measureSacReceipt assetAddress token check state caller pool key requested
  let old ← readOld
  return (⟨⟨⟨old⟩, received, key⟩⟩, next)

theorem prepared_leg_uses_measured_receipt
    {assetAddress token check state caller pool key readOld requested entry next}
    (prepared : prepareSacLeg assetAddress token check state caller pool key readOld requested = .ok (entry, next)) :
    ∃ (before after : BitVec 128) (read : GuestLedger.State)
      (transferred : RuntimeVal × GuestLedger.State),
      callSac token state "balance" [.contractAddress pool] check =
        .ok (.int128 .signed before, read) ∧
      callSac token read "transfer"
        [caller.value, .contractAddress pool, .int128 .signed requested.bv] check = .ok transferred ∧
      callSac token transferred.2 "balance" [.contractAddress pool] check =
        .ok (.int128 .signed after, next) ∧
      assetAddress entry.action.hub_asset.asset = .contractAddress token.contractId ∧
      entry.action.hub_asset = key ∧ readOld = .ok entry.action.position.scaled_amount ∧
      entry.action.amount.val = after.toInt - before.toInt := by
  unfold prepareSacLeg at prepared
  obtain ⟨⟨received, funded⟩, measured, prepared⟩ := exceptSucceeded prepared
  obtain ⟨old, position, prepared⟩ := exceptSucceeded prepared
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at prepared
  obtain ⟨rfl, rfl⟩ := prepared
  obtain ⟨pre, post, read, transferred, beforeBalance, sent, afterBalance, target, delta⟩ :=
    sac_measurement_reads_balances measured
  exact ⟨pre, post, read, transferred, beforeBalance, sent, afterBalance, target, rfl, position, delta⟩

/-- Connect the token measurement to the Pool accounting theorem.
The same typed entry is consumed by the extracted Pool leg. -/
theorem prepared_supply_credits_balance_delta
    {assetAddress token check state caller pool key readOld requested entry next env cache result}
    (prepared : prepareSacLeg assetAddress token check state caller pool key readOld requested = .ok (entry, next))
    (sync : pool_aeneas.ops.synced_market env entry.action.hub_asset = .ok cache)
    (invariant : PoolAeneas.Proofs.PoolInv cache) (decimals : cache.params.asset_decimals.val ≤ 18)
    (applied : pool_aeneas.ops.supply.apply env entry = .ok result) :
    ∃ (before after : BitVec 128) (read : GuestLedger.State)
      (transferred : RuntimeVal × GuestLedger.State) (minted : Int) (committed : pool_aeneas.market_cache.Cache),
      callSac token state "balance" [.contractAddress pool] check =
        .ok (.int128 .signed before, read) ∧
      callSac token read "transfer"
        [caller.value, .contractAddress pool, .int128 .signed requested.bv] check = .ok transferred ∧
      callSac token transferred.2 "balance" [.contractAddress pool] check =
        .ok (.int128 .signed after, next) ∧
      assetAddress entry.action.hub_asset.asset = .contractAddress token.contractId ∧
      PoolAeneas.Proofs.SupplyAccountingSummary env entry cache committed result minted ∧
      committed.cash.val - cache.cash.val = after.toInt - before.toInt ∧
      readOld = .ok entry.action.position.scaled_amount ∧
      result.1.position.scaled_amount.val - entry.action.position.scaled_amount.val =
        committed.supplied.val - cache.supplied.val := by
  obtain ⟨before, after, read, transferred, pre, sent, post, target, _, position, delta⟩ :=
    prepared_leg_uses_measured_receipt prepared
  obtain ⟨minted, committed, accounted⟩ :=
    PoolAeneas.Proofs.supply_accounting_vertical_spec env entry cache sync invariant decimals result applied
  refine ⟨before, after, read, transferred, minted, committed, pre, sent, post, target, accounted, ?_, position, accounted.positionPoolConservation⟩
  · have cash := accounted.cashExact
    omega

/-- The production Controller's checked position difference equals the
Pool mint. Its buffered spoke row adds exactly that mint using the returned
index and decimals, preserves debt usage, and enforces the rational cap. -/
theorem supply_usage_from_pool_mutation
    {env entry before after result minted}
    (accounting : PoolAeneas.Proofs.SupplyAccountingSummary env entry before after result minted)
    (controllerEnv : controller_aeneas.aeneas_soroban_shim.Env)
    (usage : controller_aeneas.types.SpokeUsageRaw) (cap : I128)
    (decimals : result.1.asset_decimals.val < 27)
    (positive : 0 < result.1.market_index.supply_index.val)
    (capNonnegative : 0 ≤ cap.val)
    (rescaleFits : cap.val * 10^(27 - result.1.asset_decimals.val) < 2^127)
    (usageNonnegative : 0 ≤ usage.supplied_scaled_ray.val) :
    ∃ delta,
      controller_aeneas.math.fp.Ray.checked_sub result.1.position.scaled_amount controllerEnv
        entry.action.position.scaled_amount = .ok delta ∧ delta.val = minted ∧
      let updated := controller_aeneas.spoke_usage.entry_usage_row controllerEnv .Supply usage
        delta cap result.1.market_index.supply_index result.1.asset_decimals
      let next := usage.supplied_scaled_ray.val + minted
      let capNumerator := cap.val * 10^(27 - result.1.asset_decimals.val) * 10^27
      (∀ row : controller_aeneas.types.SpokeUsageRaw, updated = .ok row ↔
        row.supplied_scaled_ray.val = next ∧ row.borrowed_scaled_ray = usage.borrowed_scaled_ray ∧
        next * result.1.market_index.supply_index.val ≤ capNumerator) ∧
      (updated = .fail .panic ↔ 2^127 ≤ next ∨
        (next < 2^127 ∧ capNumerator < next * result.1.market_index.supply_index.val)) := by
  have old := accounting.positionNonnegative
  have mint := accounting.mintedNonnegative
  have new := accounting.positionExact
  have ordered : entry.action.position.scaled_amount.val ≤ result.1.position.scaled_amount.val := by
    omega
  obtain ⟨delta, sub, exactDelta⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
    (ControllerAeneas.Proofs.checked_sub_nonneg_spec controllerEnv
      result.1.position.scaled_amount entry.action.position.scaled_amount old ordered)
  have mintedDelta : delta.val = minted := by omega
  refine ⟨delta, by simp [controller_aeneas.math.fp.Ray.checked_sub, sub], mintedDelta, ?_⟩
  have capRow := ControllerAeneas.Proofs.SpokeUsage.supply_entry_usage_row_admitted controllerEnv
    usage delta cap result.1.market_index.supply_index result.1.asset_decimals
    decimals positive capNonnegative rescaleFits usageNonnegative (mintedDelta ▸ mint)
  simpa only [mintedDelta] using capRow

/-- Optional Controller reads apply the same persistent TTL policy as
`get_user` and `get_shared`. A missing row does not renew TTL. -/
def readPersistent (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (key : RuntimeVal) (threshold extendTo : UInt32) :
    Except Trap (Option RuntimeVal × GuestLedger.Store) := do
  match Storage.getContractData ctx.storage store .persistent key with
  | .error .missingValue => return (none, store)
  | .error error => throw (GuestStorage.errorTrap error)
  | .ok value =>
    let next ← (Storage.extendContractDataTtl ctx.storage store ctx.time .persistent key
      threshold extendTo).mapError GuestStorage.errorTrap
    return (some value, next)

theorem read_persistent_preserves_values {ctx before key threshold extendTo value after}
    (read : readPersistent ctx before key threshold extendTo = .ok (value, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold readPersistent at read
  split at read
  · cases read
    intro slot
    rfl
  · contradiction
  · obtain ⟨next, extended, done⟩ := exceptSucceeded read
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2]
    exact Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ (exceptUnmap extended)

def instanceValue (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (label : String) (missing : UInt32) : Except Trap RuntimeVal :=
  (Storage.getContractData ctx.storage store .instance (.vector [.symbol label.toUTF8])).mapError
    fun error => match error with
      | .missingValue => .hostError 0 missing
      | other => GuestStorage.errorTrap other

/-- Resolve the Controller's Pool address and validate the supplied context
against it in both multi-market isolation reads and the public Supply call. -/
def checkConfiguredPool (controller pool : GuestLedger.Context)
    (store : GuestLedger.Store) : Except Trap Unit := do
  let .contractAddress configured ← instanceValue controller store "Pool" 30
    | throw .typeMismatch
  unless configured = pool.contractId do throw .typeMismatch

def spokeUsageKey (address : Nat → RuntimeVal) (spoke : U32) (market : Key) : RuntimeVal :=
  .vector [.symbol "SpokeUsage".toUTF8, .u32 spoke.bv,
    .map [(.symbol "asset".toUTF8, address market.asset), (.symbol "hub_id".toUTF8, .u32 market.hub_id.bv)]]

def spokeUsageVal (row : controller_aeneas.types.SpokeUsageRaw) : RuntimeVal :=
  .map [(.symbol "borrowed_scaled_ray".toUTF8, .int128 .signed row.borrowed_scaled_ray.bv),
    (.symbol "supplied_scaled_ray".toUTF8, .int128 .signed row.supplied_scaled_ray.bv)]

def emptySpokeUsage (row : controller_aeneas.types.SpokeUsageRaw) : Prop :=
  row.supplied_scaled_ray = 0#i128 ∧ row.borrowed_scaled_ray = 0#i128

instance (row : controller_aeneas.types.SpokeUsageRaw) : Decidable (emptySpokeUsage row) := by
  unfold emptySpokeUsage
  infer_instance

/-- The Controller's shared persistent write sets the entry before extending
its TTL. Both the spoke configuration and usage use this policy. -/
def writeSharedPersistent (ctx : GuestLedger.Context) (before : GuestLedger.Store)
    (key value : RuntimeVal) : Except Storage.Error GuestLedger.Store := do
  let written ← Storage.putContractData ctx.storage before .persistent key value
  Storage.extendContractDataTtl ctx.storage written ctx.time .persistent key 518400 3110400

theorem write_shared_persistent_exact {ctx before key value after}
    (persisted : writeSharedPersistent ctx before key value = .ok after) :
    let slot := ctx.storage.slot .persistent key
    Storage.valueAt after slot = some value ∧
    ∀ other, other ≠ slot → after other = before other := by
  obtain ⟨written, put, renewed⟩ := exceptSucceeded persisted
  have effects := Storage.put_contract_data_effect ctx.storage before written .persistent key value put
  have kept := Storage.extend_contract_data_ttl_preserves_value ctx.storage written after ctx.time
    .persistent key 518400 3110400 renewed
  refine ⟨(kept _).trans effects.1, ?_⟩
  intro other different
  exact (Storage.extend_contract_data_ttl_other_slot ctx.storage written after ctx.time .persistent
    key 518400 3110400 renewed other different).trans (effects.2.2 other different)

def sharedPersistentDeadline (time : Storage.LedgerTime) (old : UInt32) : UInt32 :=
  let target := UInt32.ofNat (min (time.sequence.toNat + 3110400) time.maxLiveUntil.toNat)
  if old.toNat - time.sequence.toNat ≤ 518400 ∧ old.toNat < target.toNat
  then target else old

/-- A shared write retains the existing deadline, or starts with the
new-entry deadline. Extension uses the ledger maximum and shared threshold. -/
theorem write_shared_persistent_deadline {ctx before key value after}
    (persisted : writeSharedPersistent ctx before key value = .ok after) :
    let slot := ctx.storage.slot .persistent key
    ∃ old : UInt32,
      (before slot).elim (ctx.storage.ttlForNewEntry .persistent) Storage.Entry.liveUntilLedger =
        some old ∧ Storage.ttlAt after slot = some (sharedPersistentDeadline ctx.time old) := by
  let slot := ctx.storage.slot .persistent key
  obtain ⟨written, put, renewed⟩ := exceptSucceeded persisted
  have previous := (Storage.put_contract_data_effect ctx.storage before written .persistent key
    value put).2.1
  change Storage.ttlAt written slot = _ at previous
  rw [Storage.extend_contract_data_ttl_spec] at renewed
  change (Storage.prepareTtl ctx.storage written ctx.time slot 3110400).map _ = .ok after at renewed
  cases ready : Storage.prepareTtl ctx.storage written ctx.time slot 3110400 with
  | error err => simp [ready, Except.map] at renewed
  | ok entry =>
    have prepared := Storage.prepare_ttl_entry ctx.storage written ctx.time slot 3110400 entry ready
    have prior : (before slot).elim (ctx.storage.ttlForNewEntry .persistent) Storage.Entry.liveUntilLedger =
        some entry.liveUntil := previous.symm.trans (by simp [Storage.ttlAt, prepared])
    refine ⟨entry.liveUntil, prior, ?_⟩
    by_cases eligible : entry.remaining ctx.time ≤ (518400 : UInt32).toNat
    · simp only [ready, Except.map, eligible, ↓reduceIte, Except.ok.injEq] at renewed
      subst after
      rw [Storage.ttlAt, Storage.apply_ttl_at_slot _ _ _ _ prepared]
      have within : entry.liveUntil.toNat - ctx.time.sequence.toNat ≤ 518400 := eligible
      simp only [sharedPersistentDeadline, within, true_and, Option.bind_some]
      rfl
    · simp only [ready, Except.map, eligible, ↓reduceIte, Except.ok.injEq] at renewed
      subst after
      rw [Storage.ttlAt, prepared]
      have beyond : ¬ entry.liveUntil.toNat - ctx.time.sequence.toNat ≤ 518400 := eligible
      simp only [sharedPersistentDeadline, beyond, false_and, ↓reduceIte, Option.bind_some]

/-- Controller deletes an empty row. Otherwise it writes the SDK contract
type and renews that same persistent key using the shared TTL policy. -/
def persistSpokeUsage (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (before : GuestLedger.Store) (spoke : U32) (market : Key)
    (row : controller_aeneas.types.SpokeUsageRaw) : Except Storage.Error GuestLedger.Store :=
  let key := spokeUsageKey address spoke market
  if emptySpokeUsage row then
    Storage.delContractData ctx.storage before .persistent key
  else
    writeSharedPersistent ctx before key (spokeUsageVal row)

theorem persisted_spoke_usage_exact {ctx address before spoke market row after}
    (persisted : persistSpokeUsage ctx address before spoke market row = .ok after) :
    let slot := ctx.storage.slot .persistent (spokeUsageKey address spoke market)
    Storage.valueAt after slot = (if emptySpokeUsage row then none else some (spokeUsageVal row)) ∧
    ∀ other, other ≠ slot → after other = before other := by
  by_cases empty : emptySpokeUsage row
  · have deleted := Storage.del_contract_data_effect ctx.storage before after .persistent
      (spokeUsageKey address spoke market)
      (by simpa only [persistSpokeUsage, empty, ↓reduceIte] using persisted)
    exact ⟨by simp [Storage.valueAt, empty, deleted.1], deleted.2⟩
  · simpa only [empty, ↓reduceIte] using
      (write_shared_persistent_exact
        (by simpa only [persistSpokeUsage, empty, ↓reduceIte] using persisted :
          writeSharedPersistent ctx before (spokeUsageKey address spoke market) (spokeUsageVal row) =
            .ok after))

/-- The usage row is either deleted or renewed by the shared write. -/
theorem persisted_spoke_usage_deadline {ctx address before spoke market row after}
    (persisted : persistSpokeUsage ctx address before spoke market row = .ok after) :
    let slot := ctx.storage.slot .persistent (spokeUsageKey address spoke market)
    if emptySpokeUsage row then
      Storage.ttlAt after slot = none
    else
      ∃ old : UInt32,
        (before slot).elim (ctx.storage.ttlForNewEntry .persistent) Storage.Entry.liveUntilLedger =
          some old ∧ Storage.ttlAt after slot = some (sharedPersistentDeadline ctx.time old) := by
  by_cases empty : emptySpokeUsage row
  · have deleted := (Storage.del_contract_data_effect ctx.storage before after .persistent
      (spokeUsageKey address spoke market)
      (by simpa only [persistSpokeUsage, empty, ↓reduceIte] using persisted)).1
    simp [empty, Storage.ttlAt, deleted]
  · simpa only [empty, ↓reduceIte] using
      (write_shared_persistent_deadline
        (by simpa only [persistSpokeUsage, empty, ↓reduceIte] using persisted :
          writeSharedPersistent ctx before (spokeUsageKey address spoke market) (spokeUsageVal row) =
            .ok after))

private theorem spoke_usage_deadline_replay (time : Storage.LedgerTime) (old : UInt32) :
    sharedPersistentDeadline time (sharedPersistentDeadline time old) = sharedPersistentDeadline time old := by
  unfold sharedPersistentDeadline
  dsimp only
  split
  · rw [ite_eq_right (by simp)]
  · rfl

/-- An accepted second write of the same usage row cannot extend its
deadline again at the same ledger time if intervening writes frame the slot. -/
theorem persisted_spoke_usage_replay_deadline {ctx address before spoke market row first middle after}
    (written : persistSpokeUsage ctx address before spoke market row = .ok first)
    (replayed : persistSpokeUsage ctx address middle spoke market row = .ok after)
    (frame : middle (ctx.storage.slot .persistent (spokeUsageKey address spoke market)) =
      first (ctx.storage.slot .persistent (spokeUsageKey address spoke market))) :
    let slot := ctx.storage.slot .persistent (spokeUsageKey address spoke market)
    Storage.ttlAt after slot = Storage.ttlAt first slot := by
  have firstDeadline := persisted_spoke_usage_deadline written
  have lastDeadline := persisted_spoke_usage_deadline replayed
  dsimp only at firstDeadline lastDeadline ⊢
  by_cases empty : emptySpokeUsage row
  · rw [ite_eq_left empty] at firstDeadline lastDeadline
    rw [firstDeadline, lastDeadline]
  · rw [ite_eq_right empty] at firstDeadline lastDeadline
    obtain ⟨old, _, firstTtl⟩ := firstDeadline
    obtain ⟨renewed, prior, lastTtl⟩ := lastDeadline
    rw [frame] at prior
    cases stored : first (ctx.storage.slot .persistent (spokeUsageKey address spoke market)) with
    | none => simp [Storage.ttlAt, stored] at firstTtl
    | some entry =>
      have same : renewed = sharedPersistentDeadline ctx.time old := by
        rw [stored] at prior
        simp only [Option.elim_some] at prior
        rw [Storage.ttlAt, stored] at firstTtl
        exact Option.some.inj (prior.symm.trans firstTtl)
      rw [lastTtl, firstTtl, same, spoke_usage_deadline_replay]

/-- Project the value of one slot across a sequence of usage writes. Later
writes to the same slot take precedence. -/
def spokeUsageValueAfter (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (spoke : U32)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) (old : Option RuntimeVal)
    (rows : List (Key × controller_aeneas.types.SpokeUsageRaw)) : Option RuntimeVal :=
  rows.foldl (fun value (market, row) =>
    if slot = ctx.storage.slot .persistent (spokeUsageKey address spoke market)
    then if emptySpokeUsage row then none else some (spokeUsageVal row)
    else value) old

theorem spoke_usage_value_after_unrelated {ctx address spoke slot rows}
    (outside : ∀ row ∈ rows,
      slot ≠ ctx.storage.slot .persistent (spokeUsageKey address spoke row.1)) (old : Option RuntimeVal) :
    spokeUsageValueAfter ctx address spoke slot old rows = old := by
  induction rows with
  | nil => rfl
  | cons row rest ih =>
    rcases row with ⟨market, row⟩
    change spokeUsageValueAfter ctx address spoke slot
      (if slot = ctx.storage.slot .persistent (spokeUsageKey address spoke market)
       then if emptySpokeUsage row then none else some (spokeUsageVal row)
       else old) rest = old
    rw [ite_eq_right (outside (market, row) (by simp))]
    exact ih (fun row mem => outside row (List.mem_cons_of_mem _ mem))

theorem spoke_usage_value_after_replay (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (slot : Storage.Slot Auth.ContractId RuntimeVal) (old : Option RuntimeVal)
    (rows : List (Key × controller_aeneas.types.SpokeUsageRaw)) :
    spokeUsageValueAfter ctx address spoke slot (spokeUsageValueAfter ctx address spoke slot old rows) rows =
      spokeUsageValueAfter ctx address spoke slot old rows := by
  have projection : (∀ input, spokeUsageValueAfter ctx address spoke slot input rows = input) ∨
      (∃ final, ∀ input, spokeUsageValueAfter ctx address spoke slot input rows = final) := by
    induction rows with
    | nil => exact .inl (fun _ => rfl)
    | cons row rest ih =>
      rcases row with ⟨market, row⟩
      by_cases matchSlot : slot = ctx.storage.slot .persistent (spokeUsageKey address spoke market)
      · refine .inr ⟨spokeUsageValueAfter ctx address spoke slot
          (if emptySpokeUsage row then none else some (spokeUsageVal row)) rest, fun input => ?_⟩
        change spokeUsageValueAfter ctx address spoke slot (if _ then _ else input) rest = _
        rw [ite_eq_left matchSlot]
      · simpa only [spokeUsageValueAfter, List.foldl_cons, ite_eq_right matchSlot] using ih
  rcases projection with unchanged | ⟨final, written⟩
  · exact unchanged _
  · rw [written, written]

theorem persisted_spoke_usage_batch_values {ctx address spoke rows before after}
    (ran : rows.foldlM (fun store (market, row) =>
      persistSpokeUsage ctx address store spoke market row) before = .ok after)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) :
    Storage.valueAt after slot = spokeUsageValueAfter ctx address spoke slot
      (Storage.valueAt before slot) rows := by
  induction rows generalizing before with
  | nil =>
    change Except.ok before = Except.ok after at ran
    cases ran
    rfl
  | cons head tail ih =>
    rcases head with ⟨market, row⟩
    rw [List.foldlM_cons] at ran
    obtain ⟨next, stored, rest⟩ := exceptSucceeded ran
    obtain ⟨value, frame⟩ := persisted_spoke_usage_exact stored
    rw [ih rest]
    change spokeUsageValueAfter ctx address spoke slot (Storage.valueAt next slot) tail =
      spokeUsageValueAfter ctx address spoke slot
        (if slot = ctx.storage.slot .persistent (spokeUsageKey address spoke market)
          then if emptySpokeUsage row then none else some (spokeUsageVal row)
          else Storage.valueAt before slot) tail
    by_cases same : slot = ctx.storage.slot .persistent (spokeUsageKey address spoke market)
    · rw [ite_eq_left same]
      rw [← same] at value
      exact congrArg (fun old => spokeUsageValueAfter ctx address spoke slot old tail)
        value
    · rw [ite_eq_right same]
      exact congrArg (fun old => spokeUsageValueAfter ctx address spoke slot old tail)
        (congrArg (fun entry => entry.map Storage.Entry.value)
          (frame slot same))

/-- The modeled persistent write carries the exact Controller row computed
from the same Pool mint and preserves every other storage slot. -/
theorem supply_usage_write_matches_pool
    {env entry before after result minted}
    (accounting : PoolAeneas.Proofs.SupplyAccountingSummary env entry before after result minted)
    {controllerEnv usage cap delta row ctx address ledger spoke written}
    (decimals : result.1.asset_decimals.val < 27)
    (positive : 0 < result.1.market_index.supply_index.val)
    (capNonnegative : 0 ≤ cap.val)
    (rescaleFits : cap.val * 10^(27 - result.1.asset_decimals.val) < 2^127)
    (usageNonnegative : 0 ≤ usage.supplied_scaled_ray.val)
    (subtracted : controller_aeneas.math.fp.Ray.checked_sub result.1.position.scaled_amount
      controllerEnv entry.action.position.scaled_amount = .ok delta)
    (buffered : controller_aeneas.spoke_usage.entry_usage_row controllerEnv .Supply usage
      delta cap result.1.market_index.supply_index result.1.asset_decimals = .ok row)
    (persisted : persistSpokeUsage ctx address ledger spoke entry.action.hub_asset row = .ok written) :
    let slot := ctx.storage.slot .persistent (spokeUsageKey address spoke entry.action.hub_asset)
    row.supplied_scaled_ray.val = usage.supplied_scaled_ray.val + minted ∧
      row.borrowed_scaled_ray = usage.borrowed_scaled_ray ∧
      Storage.valueAt written slot = (if emptySpokeUsage row then none else some (spokeUsageVal row)) ∧
      ∀ other, other ≠ slot → written other = ledger other := by
  obtain ⟨calculated, checked, _, accepted, _⟩ := supply_usage_from_pool_mutation
    accounting controllerEnv usage cap decimals positive capNonnegative rescaleFits usageNonnegative
  rw [subtracted] at checked
  simp only [Aeneas.Std.Result.ok.injEq] at checked
  subst calculated
  obtain ⟨supply, debt, _⟩ := (accepted row).mp buffered
  exact ⟨supply, debt, persisted_spoke_usage_exact persisted⟩

def supplyPositionVal (row : controller_aeneas.types.AccountPositionRaw) : RuntimeVal :=
  .map [(.symbol "liquidation_bonus".toUTF8, .u32 row.liquidation_bonus.bv),
    (.symbol "liquidation_fees".toUTF8, .u32 row.liquidation_fees.bv),
    (.symbol "liquidation_threshold".toUTF8, .u32 row.liquidation_threshold.bv),
    (.symbol "loan_to_value".toUTF8, .u32 row.loan_to_value.bv),
    (.symbol "scaled_amount".toUTF8, .int128 .signed row.scaled_amount.bv)]

def accountKey (label : String) (accountId : U64) : RuntimeVal :=
  .vector [.symbol label.toUTF8, .u64 accountId.bv]

def supplyPositionsKey := accountKey "SupplyPositions"
def borrowPositionsKey := accountKey "BorrowPositions"

def positionKey (address : Nat → RuntimeVal) (market : Key) :
    GuestObjects.VectorEntry :=
  ⟨.map [(.symbol "asset".toUTF8, address market.asset),
    (.symbol "hub_id".toUTF8, .u32 market.hub_id.bv)], none⟩

/-- Distinct Pool markets give distinct Controller map keys when the
ledger address encoding round-trips the actual batch assets. -/
theorem supply_position_keys_distinct {address : Nat → RuntimeVal} {addressId : RuntimeVal → Option Nat}
    {entries : List Entry}
    (distinct : (entries.map (fun entry => entry.action.hub_asset)).Nodup)
    (codec : ∀ entry ∈ entries, addressId (address entry.action.hub_asset.asset) =
      some entry.action.hub_asset.asset) :
    (entries.map (fun entry => (positionKey address entry.action.hub_asset).value)).Nodup := by
  rw [List.nodup_iff_pairwise_ne, List.pairwise_map] at distinct ⊢
  apply distinct.imp_of_mem
  intro first later firstIn laterIn different same
  simp [positionKey] at same
  have asset := congrArg addressId same.1
  rw [codec first firstIn, codec later laterIn, Option.some.injEq] at asset
  have hub : first.action.hub_asset.hub_id = later.action.hub_asset.hub_id :=
    UScalar.eq_of_val_eq (by simpa only [U32.bv_toNat] using congrArg BitVec.toNat same.2)
  have equalMarkets := congrArg₂ pool_aeneas.types.pool.HubAssetKey.mk hub asset
  exact different equalMarkets


/-- The SDK decodes every field of a stored position before using it. -/
def decodeSupplyRaw : RuntimeVal → Except Trap controller_aeneas.types.AccountPositionRaw
  | .map [(.symbol bonus, .u32 bonusValue), (.symbol fees, .u32 feeValue),
      (.symbol threshold, .u32 thresholdValue), (.symbol ltv, .u32 ltvValue),
      (.symbol amount, .int128 .signed scaled)] =>
    if bonus == "liquidation_bonus".toUTF8 && fees == "liquidation_fees".toUTF8 &&
      threshold == "liquidation_threshold".toUTF8 && ltv == "loan_to_value".toUTF8 &&
      amount == "scaled_amount".toUTF8 then
      .ok ⟨⟨scaled⟩, ⟨thresholdValue⟩, ⟨bonusValue⟩, ⟨ltvValue⟩, ⟨feeValue⟩⟩
    else .error .typeMismatch
  | _ => .error .typeMismatch

private def lookupSupplyRaw (address : Nat → RuntimeVal) (positions : GuestMap.Entries)
    (market : Key) : Except Trap (Option controller_aeneas.types.AccountPositionRaw) :=
  match MapModel.get GuestMap.compareKey positions (positionKey address market) with
  | .ok row => (decodeSupplyRaw row.value).map some
  | .error .missingValue => .ok none
  | .error error => .error (GuestObjects.mapError error)

def oldSupplyPosition (address : Nat → RuntimeVal) (positions : GuestMap.Entries)
    (market : Key) : Except Trap I128 :=
  (lookupSupplyRaw address positions market).map fun row =>
    row.map (·.scaled_amount) |>.getD 0#i128

theorem old_supply_position_existing {address positions market row ref}
    (found : MapModel.get GuestMap.compareKey positions (positionKey address market) =
      .ok ⟨supplyPositionVal row, ref⟩) :
    oldSupplyPosition address positions market = .ok row.scaled_amount := by
  simp [oldSupplyPosition, lookupSupplyRaw, found, supplyPositionVal, decodeSupplyRaw, Except.map]

theorem old_supply_position_missing {address positions market}
    (missing : MapModel.get GuestMap.compareKey positions (positionKey address market) =
      .error .missingValue) :
    oldSupplyPosition address positions market = .ok 0#i128 := by
  simp [oldSupplyPosition, lookupSupplyRaw, missing, Except.map]

/-- Apply the extracted production row decision to the SDK ordered map. The
risk fields supplied here are the fields after Controller risk refresh. -/
def mergeSupplyPosition (address : Nat → RuntimeVal) (market : Key)
    (position : controller_aeneas.types.AccountPosition) (positions : GuestMap.Entries) :
    Except (MapModel.Error Trap) GuestMap.Entries :=
  match (controller_aeneas.supply_position.supply_position_row position).match with
  | .ok (some row) => MapModel.put GuestMap.compareKey positions (positionKey address market)
      ⟨supplyPositionVal row, none⟩
  | .ok none => do
    let key := positionKey address market
    if ← MapModel.has GuestMap.compareKey positions key then
      MapModel.del GuestMap.compareKey positions key
    else
      return positions
  | _ => .error .internalError

theorem merged_supply_position_visible {address market position positions after row}
    (encoded : controller_aeneas.supply_position.supply_position_row position = .ok (some row))
    (merged : mergeSupplyPosition address market position positions = .ok after) :
    MapModel.get GuestMap.compareKey after (positionKey address market) =
      .ok ⟨supplyPositionVal row, none⟩ := by
  apply GuestMap.lookup_after_put
  simpa [mergeSupplyPosition, encoded] using merged

/-- When source and Host write the same refreshed position, the extracted
account lookup and the ordered SDK map expose the same full nonzero row. -/
theorem supply_position_map_matches_extracted_update
    {address market before after account updated position}
    (nonzero : position.scaled_amount ≠ 0#i128)
    (source : controller_aeneas.supply_position.update_or_remove_supply_position account
      ⟨market.hub_id, market.asset⟩ position = .ok updated)
    (host : mergeSupplyPosition address market position before = .ok after) :
    ∃ row : controller_aeneas.types.AccountPositionRaw,
      row.scaled_amount = position.scaled_amount ∧
      ControllerAeneas.Proofs.mapLookup updated.supply_positions ⟨market.hub_id, market.asset⟩ =
        some row ∧
      MapModel.get GuestMap.compareKey after (positionKey address market) =
        .ok ⟨supplyPositionVal row, none⟩ := by
  have encoded := supply_position_row_exact position
  simp only [nonzero, ↓reduceIte] at encoded
  exact ⟨_, rfl, ControllerAeneas.Proofs.updated_supply_has_exact_row encoded source,
    merged_supply_position_visible encoded host⟩

private theorem merge_supply_position_frame {address market position before after query}
    (ordered : GuestMap.Ordered before)
    (different : (positionKey address market).value ≠ (query : GuestObjects.VectorEntry).value)
    (ran : mergeSupplyPosition address market position before = .ok after) :
    GuestMap.Ordered after ∧ MapModel.get GuestMap.compareKey after query =
      MapModel.get GuestMap.compareKey before query := by
  by_cases zero : position.scaled_amount = 0#i128
  · simp only [mergeSupplyPosition, supply_position_row_exact, ite_eq_left zero, Result.match.ok] at ran
    cases checked : MapModel.has GuestMap.compareKey before (positionKey address market) with
    | error err => simp [checked, Bind.bind, Except.bind] at ran
    | ok present =>
      cases present
      · simp only [checked, Bind.bind, Except.bind, Bool.false_eq_true, ↓reduceIte,
          Pure.pure, Except.pure, Except.ok.injEq] at ran
        subst after
        exact ⟨ordered, rfl⟩
      · simp only [checked, Bind.bind, Except.bind, ↓reduceIte] at ran
        exact GuestMap.lookup_after_del_other ordered different ran
  · simp only [mergeSupplyPosition, supply_position_row_exact, ite_eq_right zero, Result.match.ok] at ran
    exact GuestMap.lookup_after_put_other ordered different ran


def positionMapValue (positions : GuestMap.Entries) : Option RuntimeVal :=
  if positions.isEmpty then none else
    some (.map (positions.map fun (key, value) => (key.value, value.value)))

def writeAccountPositionMap (ctx : GuestLedger.StorageContext) (before : GuestLedger.Store)
    (key : RuntimeVal) (positions : GuestMap.Entries) : Except Storage.Error GuestLedger.Store :=
  if positions.isEmpty then Storage.delContractData ctx before .persistent key
  else Storage.putContractData ctx before .persistent key
    (.map (positions.map fun (key, value) => (key.value, value.value)))

theorem write_account_position_map_exact {ctx before key positions after}
    (wrote : writeAccountPositionMap ctx before key positions = .ok after) :
    Storage.valueAt after (ctx.slot .persistent key) = positionMapValue positions ∧
      ∀ other, other ≠ ctx.slot .persistent key →
        Storage.valueAt after other = Storage.valueAt before other := by
  by_cases empty : positions.isEmpty
  · have removed : Storage.delContractData ctx before .persistent key = .ok after := by
      simpa [writeAccountPositionMap, empty] using wrote
    have effects := Storage.del_contract_data_effect ctx before after .persistent key removed
    exact ⟨by simp [Storage.valueAt, positionMapValue, empty, effects.1],
      fun other different => by simp [Storage.valueAt, effects.2 other different]⟩
  · have stored : Storage.putContractData ctx before .persistent key
        (.map (positions.map fun (key, value) => (key.value, value.value))) = .ok after := by
      simpa [writeAccountPositionMap, empty] using wrote
    have effects := Storage.put_contract_data_effect ctx before after .persistent key _ stored
    exact ⟨by simpa [positionMapValue, empty] using effects.1,
      fun other different => by simp [Storage.valueAt, effects.2.2 other different]⟩

private def renewAccountKey (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (key : RuntimeVal) : Except Storage.Error GuestLedger.Store := do
  if ← Storage.hasContractData ctx.storage store .persistent key then
    Storage.extendContractDataTtl ctx.storage store ctx.time .persistent key 518400 2073600
  else
    return store

def renewAccountPositionKeys (ctx : GuestLedger.Context) (stored : GuestLedger.Store)
    (accountId : U64) : Except Storage.Error GuestLedger.Store :=
  [accountKey "AccountMeta" accountId, supplyPositionsKey accountId,
    borrowPositionsKey accountId, accountKey "Delegates" accountId].foldlM
      (renewAccountKey ctx) stored

def persistSupplyPositionMap (ctx : GuestLedger.Context) (before : GuestLedger.Store)
    (accountId : U64) (positions : GuestMap.Entries) : Except Storage.Error GuestLedger.Store := do
  let stored ← writeAccountPositionMap ctx.storage before (supplyPositionsKey accountId) positions
  renewAccountPositionKeys ctx stored accountId

private theorem renew_account_keys_preserves_values {ctx before after}
    (keys : List RuntimeVal) (renewed : keys.foldlM (renewAccountKey ctx) before = .ok after)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) :
    Storage.valueAt after slot = Storage.valueAt before slot := by
  induction keys generalizing before with
  | nil =>
    simp only [List.foldlM_nil, Pure.pure, Except.pure, Except.ok.injEq] at renewed
    subst after
    rfl
  | cons key more ih =>
    simp only [List.foldlM_cons] at renewed
    cases present : Storage.hasContractData ctx.storage before .persistent key with
    | error err => simp [renewAccountKey, present, Bind.bind, Except.bind] at renewed
    | ok presentValue =>
      cases presentValue
      · exact ih (by simpa [renewAccountKey, present, Bind.bind, Except.bind, Pure.pure, Except.pure]
          using renewed)
      · cases extended : Storage.extendContractDataTtl ctx.storage before ctx.time .persistent
          key 518400 2073600 with
        | error err => simp [renewAccountKey, present, extended, Bind.bind, Except.bind] at renewed
        | ok middle =>
          have tail : more.foldlM (renewAccountKey ctx) middle = .ok after := by
            simpa [renewAccountKey, present, extended, Bind.bind, Except.bind] using renewed
          exact (ih tail).trans (Storage.extend_contract_data_ttl_preserves_value ctx.storage
            before middle ctx.time .persistent key 518400 2073600 extended slot)

theorem renew_account_position_keys_preserves_values {ctx before after accountId}
    (renewed : renewAccountPositionKeys ctx before accountId = .ok after)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) :
    Storage.valueAt after slot = Storage.valueAt before slot :=
  renew_account_keys_preserves_values _ renewed slot

theorem persisted_supply_positions_exact {ctx before accountId positions after}
    (persisted : persistSupplyPositionMap ctx before accountId positions = .ok after) :
    let slot := ctx.storage.slot .persistent (supplyPositionsKey accountId)
    Storage.valueAt after slot = (if positions.isEmpty then none else
      some (.map (positions.map fun (key, value) => (key.value, value.value)))) ∧
    ∀ other, other ≠ slot → Storage.valueAt after other = Storage.valueAt before other := by
  unfold persistSupplyPositionMap at persisted
  obtain ⟨_, wrote, renewed⟩ := exceptSucceeded persisted
  have effects := write_account_position_map_exact wrote
  exact ⟨(renew_account_position_keys_preserves_values renewed _).trans effects.1,
    fun other different => (renew_account_position_keys_preserves_values renewed other).trans
      (effects.2 other different)⟩

/-- The nonzero returned Pool balance is stored with the refreshed risk
fields. This is the map operation before the account-level write. -/
theorem merge_pool_supply_position
    {address positions merged market mutation} {risk : controller_aeneas.types.AccountPosition}
    (positive : (mutation : Mutation).position.scaled_amount ≠ 0#i128)
    (updated : mergeSupplyPosition address market
      { risk with scaled_amount := mutation.position.scaled_amount } positions = .ok merged) :
    ∃ row : controller_aeneas.types.AccountPositionRaw,
      row.scaled_amount = mutation.position.scaled_amount ∧
      MapModel.get GuestMap.compareKey merged (positionKey address market) =
        .ok ⟨supplyPositionVal row, none⟩ := by
  let position : controller_aeneas.types.AccountPosition :=
    { risk with scaled_amount := mutation.position.scaled_amount }
  have encoded := supply_position_row_exact position
  have nonzero : position.scaled_amount ≠ 0#i128 := positive
  simp only [nonzero, ↓reduceIte] at encoded
  exact ⟨_, rfl, merged_supply_position_visible encoded updated⟩

/-- Controller commits buffered spoke rows before the account position map
and then renews the live account keys. Event publication follows this stage. -/
def persistSupplyRows (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (before : GuestLedger.Store) (accountId : U64) (spoke : U32)
    (rows : List (Key × controller_aeneas.types.SpokeUsageRaw))
    (positions : GuestMap.Entries) : Except Storage.Error GuestLedger.Store := do
  let stored ← rows.foldlM (fun store (market, row) =>
    persistSpokeUsage ctx address store spoke market row) before
  persistSupplyPositionMap ctx stored accountId positions

/-- The SDK operations reached after the Controller has merged the Pool results. -/
inductive SupplyStorageOp where
  | put (key value : RuntimeVal)
  | remove (key : RuntimeVal)
  | extend (key : RuntimeVal) (extendTo : UInt32)
  | extendIfPresent (key : RuntimeVal) (extendTo : UInt32)
  deriving Repr

def SupplyStorageOp.apply (ctx : GuestLedger.Context) (store : GuestLedger.Store) :
    SupplyStorageOp → Except Storage.Error GuestLedger.Store
  | .put key value => Storage.putContractData ctx.storage store .persistent key value
  | .remove key => Storage.delContractData ctx.storage store .persistent key
  | .extend key extendTo => Storage.extendContractDataTtl ctx.storage store ctx.time .persistent key 518400 extendTo
  | .extendIfPresent key extendTo => do
    if ← Storage.hasContractData ctx.storage store .persistent key then
      Storage.extendContractDataTtl ctx.storage store ctx.time .persistent key 518400 extendTo
    else return store

private def usageStorageOps (address : Nat → RuntimeVal) (spoke : U32)
    (row : Key × controller_aeneas.types.SpokeUsageRaw) : List SupplyStorageOp :=
  let key := spokeUsageKey address spoke row.1
  if emptySpokeUsage row.2 then [.remove key]
  else [.put key (spokeUsageVal row.2), .extend key 3110400]

def supplyStorageOps (address : Nat → RuntimeVal) (accountId : U64) (spoke : U32)
    (rows : List (Key × controller_aeneas.types.SpokeUsageRaw)) (positions : GuestMap.Entries) :
    List SupplyStorageOp :=
  let supplyKey := supplyPositionsKey accountId
  let write := match positionMapValue positions with
    | none => SupplyStorageOp.remove supplyKey
    | some value => .put supplyKey value
  rows.flatMap (usageStorageOps address spoke) ++ (write ::
    [accountKey "AccountMeta" accountId, supplyKey, borrowPositionsKey accountId,
      accountKey "Delegates" accountId].map (fun key => .extendIfPresent key 2073600))

private theorem usage_storage_ops_match (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (rows : List (Key × controller_aeneas.types.SpokeUsageRaw)) (store : GuestLedger.Store) :
    (rows.flatMap (usageStorageOps address spoke)).foldlM (SupplyStorageOp.apply ctx) store =
      rows.foldlM (fun before (key, value) => persistSpokeUsage ctx address before spoke key value) store := by
  induction rows generalizing store with
  | nil => rfl
  | cons row rest ih =>
    obtain ⟨key, value⟩ := row
    by_cases empty : emptySpokeUsage value <;>
      simp [usageStorageOps, empty, persistSpokeUsage, writeSharedPersistent, SupplyStorageOp.apply,
        ih, bind_assoc]

/-- The operations are derived from the exact usage rows and positions
produced by writeback. Pure replay is the existing Controller finalizer. -/
theorem supply_storage_ops_match (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (before : GuestLedger.Store) (accountId : U64) (spoke : U32)
    (rows : List (Key × controller_aeneas.types.SpokeUsageRaw)) (positions : GuestMap.Entries) :
    (supplyStorageOps address accountId spoke rows positions).foldlM (SupplyStorageOp.apply ctx) before =
      persistSupplyRows ctx address before accountId spoke rows positions := by
  simp only [supplyStorageOps, List.foldlM_append, usage_storage_ops_match, persistSupplyRows]
  congr 1
  funext stored
  simp only [persistSupplyPositionMap, positionMapValue, writeAccountPositionMap,
    renewAccountPositionKeys, renewAccountKey, List.map_cons, List.map_nil, List.foldlM_cons, List.foldlM_nil]
  cases positions.isEmpty <;> simp [SupplyStorageOp.apply]

private theorem spoke_slot_ne_supply_map (ctx : GuestLedger.StorageContext)
    (address : Nat → RuntimeVal) (spoke : U32) (market : Key) (accountId : U64) :
    ctx.slot .persistent (spokeUsageKey address spoke market) ≠
      ctx.slot .persistent (supplyPositionsKey accountId) := by
  simp [Storage.Context.slot, spokeUsageKey, supplyPositionsKey, accountKey]

/-- Supply map writeback and account TTL renewal preserve each buffered
spoke row's value. This applies to every market after the usage batch. -/
theorem supply_rows_commit_together
    {ctx address before accountId spoke rows positions after}
    (persisted : persistSupplyRows ctx address before accountId spoke rows positions = .ok after) :
    ∃ stored,
      rows.foldlM (fun store (market, row) =>
        persistSpokeUsage ctx address store spoke market row) before = .ok stored ∧
      Storage.valueAt after (ctx.storage.slot .persistent (supplyPositionsKey accountId)) =
        (if positions.isEmpty then none else
          some (.map (positions.map fun (key, value) => (key.value, value.value)))) ∧
      ∀ market, Storage.valueAt after (ctx.storage.slot .persistent (spokeUsageKey address spoke market)) =
        Storage.valueAt stored (ctx.storage.slot .persistent (spokeUsageKey address spoke market)) := by
  cases buffered : rows.foldlM (fun store (market, row) =>
      persistSpokeUsage ctx address store spoke market row) before with
  | error err => simp only [persistSupplyRows, buffered, Bind.bind, Except.bind] at persisted
                 contradiction
  | ok stored =>
    have account : persistSupplyPositionMap ctx stored accountId positions = .ok after := by
      simpa only [persistSupplyRows, buffered, Bind.bind, Except.bind] using persisted
    have exactMap := persisted_supply_positions_exact account
    exact ⟨stored, rfl, exactMap.1, fun market =>
      exactMap.2 _ (spoke_slot_ne_supply_map ctx.storage address spoke market accountId)⟩

/-- The resolved account and buffered Controller writes at finalization. -/
structure SupplyWriteback where
  accountId : U64
  owner : StellarAsset.Address
  spoke : U32
  mode : U32
  positions : GuestMap.Entries
  debts : GuestMap.Entries
  prices : List (Nat × controller_aeneas.types.PriceFeedRaw)

/-- The returned Pool mutation supplies the balance and index. The funded
entry supplies the measured amount. Risk fields come from Controller refresh. -/
structure SupplyEventLeg where
  mutation : Mutation
  risk : controller_aeneas.types.AccountPosition

def depositPositionDelta (action : BitVec 32) (hub : U32) (asset : RuntimeVal)
    (scaled index amount : I128) (risk : controller_aeneas.types.AccountPosition) : RuntimeVal :=
  .vector [.u32 action, .u32 hub.bv, asset,
    .int128 .signed scaled.bv, .int128 .signed index.bv, .int128 .signed amount.bv,
    .u32 (IScalar.hcast .U32 risk.liquidation_threshold).bv,
    .u32 (IScalar.hcast .U32 risk.liquidation_bonus).bv,
    .u32 (IScalar.hcast .U32 risk.loan_to_value).bv,
    .u32 (IScalar.hcast .U32 risk.liquidation_fees).bv]

private def depositDelta (address : Nat → RuntimeVal) (entry : Entry)
    (leg : SupplyEventLeg) : RuntimeVal :=
  depositPositionDelta 0 entry.action.hub_asset.hub_id (address entry.action.hub_asset.asset)
    leg.mutation.position.scaled_amount leg.mutation.market_index.supply_index entry.action.amount leg.risk

def supplyBatchTopics : List RuntimeVal :=
  [.symbol "position".toUTF8, .symbol "batch_update".toUTF8]

def positionBatchData (accountId : U64) (owner : RuntimeVal) (spoke mode : U32)
    (deposits borrows : List RuntimeVal) : RuntimeVal :=
  .vector [.u64 accountId.bv, .vector [owner, .u32 spoke.bv, .u32 mode.bv],
    .vector deposits, .vector borrows]

def supplyBatchData (address : Nat → RuntimeVal) (writeback : SupplyWriteback)
    (entries : List Entry) (legs : List SupplyEventLeg) : RuntimeVal :=
  positionBatchData writeback.accountId writeback.owner.value writeback.spoke writeback.mode
    ((entries.zip legs).map fun (entry, leg) => depositDelta address entry leg) []

def spokeAssetKey (address : Nat → RuntimeVal) (spoke : U32) (market : Key) : RuntimeVal :=
  .vector [.symbol "SpokeAsset".toUTF8, .u32 spoke.bv, (positionKey address market).value]

private def listingField (fields : List (RuntimeVal × RuntimeVal)) (label : String) :
    Option RuntimeVal :=
  (fields.find? fun field => field.1 == .symbol label.toUTF8).map Prod.snd

private def listingBps (fields : List (RuntimeVal × RuntimeVal)) (label : String) : Except Trap I128 :=
  match listingField fields label with
  | some (.u32 value) => .ok ⟨BitVec.ofNat 128 value.toNat⟩
  | _ => .error .typeMismatch

def decodeSupplyListing (value : RuntimeVal) :
    Except Trap (controller_aeneas.types.AssetConfig × I128) := do
  let .map fields := value | throw .typeMismatch
  let some (.int128 .signed cap) := listingField fields "supply_cap" | throw .typeMismatch
  let some (.bool collateralizable) := listingField fields "is_collateralizable" | throw .typeMismatch
  let some (.bool borrowable) := listingField fields "is_borrowable" | throw .typeMismatch
  let ltv ← listingBps fields "loan_to_value"
  let threshold ← listingBps fields "liquidation_threshold"
  let bonus ← listingBps fields "liquidation_bonus"
  let fees ← listingBps fields "liquidation_fees"
  return (⟨ltv, threshold, bonus, fees, collateralizable, borrowable⟩, ⟨cap⟩)

/-- Admission loads and renews the listing. The merge uses that snapshot. -/
def admittedSupplyListing (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (admitted : GuestLedger.Store) (spoke : U32) (market : Key) :
    Except Trap (controller_aeneas.types.AssetConfig × I128) := do
  let value ← (Storage.getContractData ctx.storage admitted .persistent
    (spokeAssetKey address spoke market)).mapError fun
      | .missingValue => .hostError 0 307
      | error => GuestStorage.errorTrap error
  decodeSupplyListing value

private def riskResult (result : Aeneas.Std.Result α) : Except Trap α :=
  match result.match with
  | .ok value => .ok value
  | .vis (.fail .panic) _ => .error (.hostError 0 33)
  | _ => .error (.hostError 0 34)

/-- Supplies only the prices and indexes for portfolio keys, with any linked
call effects. Position inputs and risk totals are evaluated below. -/
abbrev RiskMarketLoader :=
  List controller_aeneas.types.HubAssetKey → controller_aeneas.context.Context →
    GuestLedger.State → Except Trap (controller_aeneas.context.Context × GuestLedger.State)

private def decodeRiskKey (addressId : RuntimeVal → Option Nat) : RuntimeVal →
    Except Trap controller_aeneas.types.HubAssetKey
  | .map [(.symbol assetField, asset), (.symbol hubField, .u32 hub)] => do
    unless assetField == "asset".toUTF8 && hubField == "hub_id".toUTF8 do throw .typeMismatch
    let some id := addressId asset | throw .typeMismatch
    return ⟨⟨hub⟩, id⟩
  | _ => .error .typeMismatch

private def decodeRiskDebt : RuntimeVal → Except Trap controller_aeneas.types.DebtPositionRaw
  | .map [(.symbol field, .int128 .signed scaled)] =>
    if field == "scaled_amount".toUTF8 then .ok ⟨⟨scaled⟩⟩ else .error .typeMismatch
  | _ => .error .typeMismatch

private def riskPortfolio (addressId : RuntimeVal → Option Nat)
    (decode : RuntimeVal → Except Trap α) (rows : GuestMap.Entries) :
    Except Trap (List (controller_aeneas.types.HubAssetKey × α)) :=
  rows.mapM fun (key, value) => do
    let market ← decodeRiskKey addressId key.value
    let position ← decode value.value
    return (market, position)

private noncomputable def hypotheticalSupplyHealth (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (cache : controller_aeneas.context.Context) (state : GuestLedger.State)
    (market : Key) (positions debts : GuestMap.Entries)
    (position : controller_aeneas.types.AccountPosition) (threshold : I128) :
    Except Trap (I128 × controller_aeneas.context.Context × GuestLedger.State) := do
  let row ← riskResult (controller_aeneas.types.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
    { position with liquidation_threshold := threshold })
  let hypothetical ← (MapModel.put GuestMap.compareKey positions
    (positionKey address market) ⟨supplyPositionVal row, none⟩).mapError GuestObjects.mapError
  let supply ← riskPortfolio addressId decodeSupplyRaw hypothetical
  let borrow ← riskPortfolio addressId decodeRiskDebt debts
  let (loaded, next) ← loadMarkets (supply.map Prod.fst ++ borrow.map Prod.fst) cache state
  let (totals, refreshed) ← riskResult
    (controller_aeneas.risk.totals.calculate_account_risk_totals cache.env loaded supply borrow)
  return (totals.health_factor, refreshed, next)

/-- Successful market loading supplies every key needed by the valuation. -/
def RiskMarketLoaderServes (loadMarkets : RiskMarketLoader) : Prop :=
  ∀ {keys before state loaded after},
    loadMarkets keys before state = .ok (loaded, after) →
    ∀ key ∈ keys, ControllerAeneas.Proofs.Serves loaded key

open controller_aeneas ControllerAeneas.Proofs in
/-- Market loading preserves every warm price and index lookup. -/
def RiskMarketLoaderRetains (loadMarkets : RiskMarketLoader) : Prop :=
  ∀ {keys cache state loaded after},
    loadMarkets keys cache state = .ok (loaded, after) →
    (∀ asset feed, mapLookup cache.token_prices asset = some feed →
      mapLookup loaded.token_prices asset = some feed) ∧
    (∀ key index, mapLookup cache.market_indexes key = some index →
      mapLookup loaded.market_indexes key = some index)

open controller_aeneas ControllerAeneas.Proofs in
/-- Replay one successful linked load using the incoming cache and the
typed values that the Soroban loader actually produced. -/
noncomputable def sourceMarketReplay (cache observed : context.Context) : context.Context :=
  { cache with env := {
    readPrice := fun asset => (mapLookup observed.token_prices asset).map fun p =>
      (p.price_wad, p.asset_decimals, p.timestamp)
    readIndex := fun hub asset => match mapLookup observed.market_indexes ⟨hub, asset⟩ with
      | some row => (row.borrow_index, row.supply_index)
      | none => (0#i128, 0#i128) } }

open controller_aeneas ControllerAeneas.Proofs in
/-- The source load starts from the original warm rows and consumes the
observed replies for misses. Every requested index is present, so the
replay's default index is unused. -/
theorem source_risk_market_load_agrees
    {loadMarkets observedKeys sourceKeys cache state loaded after}
    (complete : RiskMarketLoaderServes loadMarkets)
    (retains : RiskMarketLoaderRetains loadMarkets)
    (order : List.Perm observedKeys sourceKeys)
    (ran : loadMarkets observedKeys cache state = .ok (loaded, after)) :
    ∃ source,
      context.Context.load_markets (sourceMarketReplay cache loaded) sourceKeys = Result.ok source ∧
      ∀ key ∈ observedKeys, SupplyRiskOrder.MarketValuesAgree loaded source key := by
  let replay := sourceMarketReplay cache loaded
  have observedPrice (asset) :
      oraclePrice replay.env asset = mapLookup loaded.token_prices asset := by
    cases found : mapLookup loaded.token_prices asset with
    | none => simp [replay, sourceMarketReplay, oraclePrice, found]
    | some row =>
      cases row
      simp [replay, sourceMarketReplay, oraclePrice, found]
  have pricesResolve : SupplySourceMarkets.PricesResolve replay sourceKeys := by
    intro key member _
    obtain ⟨price, present⟩ := (complete ran key (order.mem_iff.mpr member)).1
    exact ⟨price, (observedPrice key.asset).trans present⟩
  obtain ⟨source, sourceRan⟩ :=
    (SupplySourceMarkets.load_markets_returns_iff replay sourceKeys).mpr pricesResolve
  obtain ⟨prices, indexes⟩ := SupplySourceMarkets.load_markets_lookups sourceRan
  obtain ⟨warmPrice, warmIndex⟩ := retains ran
  refine ⟨source, sourceRan, ?_⟩
  intro key member
  have requested := order.mem_iff.mp member
  have assetRequested : ∃ k ∈ sourceKeys, k.asset = key.asset := ⟨key, requested, rfl⟩
  constructor
  · rw [prices, ite_eq_left assetRequested, observedPrice]
    change mapLookup loaded.token_prices key.asset =
      (mapLookup cache.token_prices key.asset).or (mapLookup loaded.token_prices key.asset)
    cases cached : mapLookup cache.token_prices key.asset with
    | none => rfl
    | some price => exact warmPrice _ price cached
  · obtain ⟨row, found⟩ := (complete ran key member).2
    have observedIndex : poolIndex replay.env key = row := by
      cases key
      cases row
      simp [replay, sourceMarketReplay, poolIndex, found]
    rw [indexes, ite_eq_left requested, observedIndex]
    change mapLookup loaded.market_indexes key = (mapLookup cache.market_indexes key).or (some row)
    cases cached : mapLookup cache.market_indexes key with
    | none => exact found
    | some index => exact warmIndex _ index cached

private noncomputable def storedSupplyRiskPosition
    (old : Option controller_aeneas.types.AccountPositionRaw)
    (listing : controller_aeneas.types.AssetConfig) :
    Except Trap controller_aeneas.types.AccountPosition :=
  match old with
    | some row => riskResult (controller_aeneas.types.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw.from row)
    | none => pure ⟨0#i128, listing.liquidation_threshold, listing.liquidation_bonus,
        listing.loan_to_value, listing.liquidation_fees⟩

private noncomputable def refreshSupplyRisk (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (cache : controller_aeneas.context.Context) (state : GuestLedger.State)
    (market : Key) (positions debts : GuestMap.Entries) (mutation : Mutation)
    (old : Option controller_aeneas.types.AccountPositionRaw) (listing : controller_aeneas.types.AssetConfig) :
    Except Trap (controller_aeneas.types.AccountPosition × controller_aeneas.context.Context × GuestLedger.State) := do
  let position ← storedSupplyRiskPosition old listing
  let position := { position with scaled_amount := mutation.position.scaled_amount }
  let key : controller_aeneas.types.HubAssetKey := ⟨market.hub_id, market.asset⟩
  let index : controller_aeneas.types.MarketIndexRaw :=
    ⟨mutation.market_index.borrow_index, mutation.market_index.supply_index⟩
  let indexes ← riskResult (aeneas_soroban_shim.Map.set cache.market_indexes key index)
  let cache := { cache with market_indexes := indexes }
  let favors ← riskResult (controller_aeneas.risk.position_params.favors_liquidator position listing)
  let approval : Except Trap (Bool × controller_aeneas.context.Context × GuestLedger.State) :=
    if !favors || debts.isEmpty then .ok (true, cache, state)
    else do
      let (health, nextCache, nextState) ← hypotheticalSupplyHealth address addressId loadMarkets
        cache state market positions debts position listing.liquidation_threshold
      let allowed ← riskResult (controller_aeneas.risk.position_params.clears_refresh_health_gate health)
      return (allowed, nextCache, nextState)
  let (permit, cache, state) ← approval
  let refreshed ← riskResult
    (controller_aeneas.risk.position_params.refresh_listed_supply_params cache.env position listing permit)
  return (refreshed, cache, state)

private theorem risk_result_accepted {result : Aeneas.Std.Result α} {value : α}
    (ran : riskResult result = .ok value) : result = .ok value := by
  unfold riskResult at ran
  split at ran
  · cases ran
    exact Result.match.isOk.mp ‹_›
  · contradiction
  · contradiction

/-- The modeled indebted health path and extracted threshold check agree
when the SDK portfolio decodes to the source insertion and the source
market-load model yields the cache observed at the Soroban boundary. -/
theorem hypothetical_supply_health_agrees_with_source
    {address addressId loadMarkets cache state market positions debts position threshold
      account health valued after}
    (complete : RiskMarketLoaderServes loadMarkets)
    (debt : riskPortfolio addressId decodeRiskDebt debts = .ok account.borrow_positions)
    (insertionMatches : ∀ row inserted supply,
      MapModel.put GuestMap.compareKey positions (positionKey address market)
        ⟨supplyPositionVal row, none⟩ = .ok inserted →
      riskPortfolio addressId decodeSupplyRaw inserted = .ok supply →
      aeneas_soroban_shim.Map.set account.supply_positions
        ⟨market.hub_id, market.asset⟩ row = Result.ok supply)
    (loadMatches : ∀ keys loaded next,
      loadMarkets keys cache state = .ok (loaded, next) →
      context.Context.load_markets cache keys = Result.ok loaded)
    (ran : hypotheticalSupplyHealth address addressId loadMarkets cache state market positions debts
      position threshold = .ok (health, valued, after)) :
    controller_aeneas.risk.supply_refresh.clears_min_hf cache.env cache account
      ⟨market.hub_id, market.asset⟩ position threshold =
        Result.ok (decide (1050000000000000000 ≤ health.val), valued) := by
  unfold hypotheticalSupplyHealth at ran
  obtain ⟨row, encoded, ran⟩ := exceptSucceeded ran
  obtain ⟨inserted, updated, ran⟩ := exceptSucceeded ran
  obtain ⟨supply, supplied, ran⟩ := exceptSucceeded ran
  obtain ⟨borrow, borrowed, ran⟩ := exceptSucceeded ran
  have sameDebt := Except.ok.inj (borrowed.symm.trans debt)
  subst borrow
  obtain ⟨⟨loaded, next⟩, reached, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨totals, refreshed⟩, valuation, finished⟩ := exceptSucceeded ran
  change Except.ok (totals.health_factor, refreshed, next) =
    .ok (health, valued, after) at finished
  simp only [Except.ok.injEq, Prod.mk.injEq] at finished
  obtain ⟨rfl, rfl, rfl⟩ := finished
  exact ControllerAeneas.Proofs.SupplyRiskLoad.clears_min_hf_after_load
    (risk_result_accepted encoded) (insertionMatches row inserted supply (exceptUnmap updated) supplied)
    (loadMatches _ _ _ reached) (complete reached) (risk_result_accepted valuation)

/-- For a debt-free position the modeled Host refresh and extracted full
refresh return the same complete risk row given the same decoded position. -/
theorem debt_free_merge_refresh_matches_source
    {address addressId loadMarkets cache state market positions mutation old listing
      account sourceCache position sourceNext changed sourcePosition hostPosition hostNext hostState}
    (empty : account.borrow_positions = [])
    (loaded : storedSupplyRiskPosition old listing = .ok position)
    (source : controller_aeneas.risk.supply_refresh.refresh_supply_risk_params cache.env
      sourceCache account ⟨market.hub_id, market.asset⟩
      { position with scaled_amount := mutation.position.scaled_amount } listing .FullTuple =
        .ok (changed, sourceNext, sourcePosition))
    (host : refreshSupplyRisk address addressId loadMarkets cache state market positions [] mutation
      old listing = .ok (hostPosition, hostNext, hostState)) :
    sourcePosition = hostPosition := by
  unfold refreshSupplyRisk at host
  obtain ⟨oldPosition, read, host⟩ := exceptSucceeded host
  have same := Except.ok.inj (read.symm.trans loaded)
  subst oldPosition
  obtain ⟨_, _, host⟩ := exceptSucceeded host
  obtain ⟨favors, decided, host⟩ := exceptSucceeded host
  have favorsEq := risk_result_accepted decided
  simp only [List.isEmpty_nil, Bool.or_true, ite_true, Bind.bind, Except.bind] at host
  obtain ⟨refreshed, calculated, host⟩ := exceptSucceeded host
  have fields := risk_result_accepted calculated
  have hostFields := congrArg Prod.fst (Except.ok.inj host)
  rw [ControllerAeneas.Proofs.SupplyRefresh.refresh_execution] at source
  cases favors <;>
    simp only [favorsEq, controller_aeneas.types.Account.debt_free, empty,
      aeneas_soroban_shim.Map.is_empty, List.isEmpty_nil, Bool.false_eq_true, ite_false, ite_true,
      Aeneas.Std.bind_ok] at source
  all_goals
    obtain ⟨sourceRefreshed, calculatedSource, rest⟩ :=
      ControllerAeneas.Proofs.SupplyRefresh.returned_from_bind source
    obtain ⟨_, _, finished⟩ := ControllerAeneas.Proofs.SupplyRefresh.returned_from_bind rest
    have same := Result.ok_injective (calculatedSource.symm.trans fields)
    have sourceFields := congrArg (fun (out : Bool × controller_aeneas.context.Context ×
      controller_aeneas.types.AccountPosition) => out.2.2) (Result.ok_injective finished)
    exact sourceFields.symm.trans (same.trans hostFields)

private theorem rustSucceeded {action : Result α} {next : α → Result β} {out : β}
    (ran : (action >>= next) = .ok out) :
    ∃ value, action = .ok value ∧ next value = .ok out := by
  cases action with
  | ret value => exact ⟨value, rfl, by simpa only [bind_tc_ok] using ran⟩
  | vis input continuation => simp at ran
  | div => simp at ran

theorem listed_supply_refresh_preserves_shares {env position listing permit risk}
    (ran : controller_aeneas.risk.position_params.refresh_listed_supply_params env position listing permit =
      .ok risk) : risk.scaled_amount = position.scaled_amount :=
  (ControllerAeneas.Proofs.SupplyRefresh.listed_params_preserve_shares ran).1
private theorem refresh_supply_risk_keeps_pool_shares
    {address addressId load cache state market positions debts mutation old listing risk refreshed after}
    (ran : refreshSupplyRisk address addressId load cache state market positions debts mutation old listing =
      .ok (risk, refreshed, after)) :
    risk.scaled_amount = mutation.position.scaled_amount := by
  unfold refreshSupplyRisk at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨permit, _, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, refreshedRisk, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  rw [← done.1]
  exact listed_supply_refresh_preserves_shares (risk_result_accepted refreshedRisk)

theorem supply_refresh_without_debt_skips_health
    {address addressId cache state market positions mutation old listing}
    (first second : RiskMarketLoader) :
    refreshSupplyRisk address addressId first cache state market positions [] mutation old listing =
      refreshSupplyRisk address addressId second cache state market positions [] mutation old listing := by
  simp [refreshSupplyRisk]

theorem extracted_supply_health_gate_exact (health : I128) :
    controller_aeneas.risk.position_params.clears_refresh_health_gate health =
      .ok (decide (1050000000000000000 ≤ health.val)) :=
  ControllerAeneas.Proofs.SupplyRefresh.hypothetical_health_gate health

theorem extracted_supply_refresh_preserves_balance_and_selects_tuple
    {env position listing permit refreshed}
    (ran : controller_aeneas.risk.position_params.refresh_listed_supply_params
      env position listing permit = .ok refreshed) :
    refreshed.scaled_amount = position.scaled_amount ∧
      (refreshed.liquidation_threshold, refreshed.liquidation_bonus, refreshed.liquidation_fees) =
        if permit then (listing.liquidation_threshold, listing.liquidation_bonus, listing.liquidation_fees)
        else (position.liquidation_threshold, position.liquidation_bonus, position.liquidation_fees) :=
  ControllerAeneas.Proofs.SupplyRefresh.listed_params_preserve_shares ran

abbrev UsageRow := controller_aeneas.types.SpokeUsageRaw
abbrev UsageBuffer := List (GuestObjects.VectorEntry × (Key × UsageRow))

private def decodeSpokeUsage : RuntimeVal → Except Trap UsageRow
  | .map [(.symbol debtField, .int128 .signed debt), (.symbol supplyField, .int128 .signed supply)] => do
    unless debtField == "borrowed_scaled_ray".toUTF8 && supplyField == "supplied_scaled_ray".toUTF8
      do throw .typeMismatch
    return { borrowed_scaled_ray := ⟨debt⟩, supplied_scaled_ray := ⟨supply⟩ }
  | _ => throw .typeMismatch

def readSpokeUsage (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (store : GuestLedger.Store) (spoke : U32) (market : Key) :
    Except Trap (Option UsageRow × GuestLedger.Store) := do
  let key := spokeUsageKey address spoke market
  match Storage.getContractData ctx.storage store .persistent key with
  | .error .missingValue => return (none, store)
  | .error err => throw (GuestStorage.errorTrap err)
  | .ok raw => do
    let row ← decodeSpokeUsage raw
    let next ← (Storage.extendContractDataTtl ctx.storage store ctx.time
      .persistent key 518400 3110400).mapError GuestStorage.errorTrap
    return (some row, next)

def readSupplyUsage (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (store : GuestLedger.Store) (spoke : U32) (market : Key) :
    Except Trap (UsageRow × GuestLedger.Store) := do
  let (row, next) ← readSpokeUsage ctx address store spoke market
  return (row.getD ⟨0#i128, 0#i128⟩, next)

theorem read_supply_usage_existing {ctx address before spoke market row after}
    (read : Storage.getContractData ctx.storage before .persistent (spokeUsageKey address spoke market) =
      .ok (spokeUsageVal row))
    (renewed : Storage.extendContractDataTtl ctx.storage before ctx.time .persistent
      (spokeUsageKey address spoke market) 518400 3110400 = .ok after) :
    readSupplyUsage ctx address before spoke market = .ok (row, after) := by
  cases row
  simp [readSupplyUsage, readSpokeUsage, decodeSpokeUsage, read, spokeUsageVal, renewed, Bind.bind, Except.bind, Except.mapError,
    Pure.pure, Except.pure]

private def usageDelta (env : controller_aeneas.aeneas_soroban_shim.Env)
    (old : I128) (mutation : Mutation) : Except Trap I128 :=
  match (controller_aeneas.math.fp.Ray.checked_sub mutation.position.scaled_amount env old).match with
  | .ok delta => .ok delta
  | _ => .error (.hostError 0 33)

def updateSupplyUsage (env : controller_aeneas.aeneas_soroban_shim.Env)
    (usage : UsageRow) (delta cap : I128) (mutation : Mutation) : Except Trap UsageRow :=
  let index := mutation.market_index.supply_index
  let decimals := mutation.asset_decimals
  match (controller_aeneas.spoke_usage.entry_usage_row env .Supply usage delta cap index decimals).match with
  | .ok updated => .ok updated
  | .vis (.fail .panic) _ =>
    -- The extraction erases contract panic codes. Recover the failing stage
    -- using the same extracted computations and their production order.
    match (controller_aeneas.math.fp.Ray.from_asset env cap decimals).match with
    | .ok _ =>
      if index = 0#i128 then .error (.hostError 0 55)
      else
        match (controller_aeneas.rates.scaling.calculate_scaled_cap env cap decimals index).match with
        | .ok _ =>
          match (controller_aeneas.math.fp.Ray.checked_add usage.supplied_scaled_ray env delta).match with
          | .ok _ => .error (.hostError 0 311)
          | _ => .error (.hostError 0 33)
        | _ => .error (.hostError 0 34)
    | _ => .error (.hostError 0 33)
  | _ => .error (.hostError 0 34)

theorem update_supply_usage_success {env usage delta cap mutation row}
    (extracted : controller_aeneas.spoke_usage.entry_usage_row env .Supply usage delta cap
      mutation.market_index.supply_index mutation.asset_decimals = .ok row) :
    updateSupplyUsage env usage delta cap mutation = .ok row := by
  simp [updateSupplyUsage, extracted]

theorem update_supply_usage_cap_rejection {env usage delta cap mutation}
    (decimals : mutation.asset_decimals.val < 27)
    (positive : 0 < mutation.market_index.supply_index.val)
    (capNonnegative : 0 ≤ cap.val)
    (rescaleFits : cap.val * 10^(27 - mutation.asset_decimals.val) < 2^127)
    (usageNonnegative : 0 ≤ usage.supplied_scaled_ray.val)
    (deltaNonnegative : 0 ≤ delta.val)
    (fits : usage.supplied_scaled_ray.val + delta.val < 2^127)
    (above : cap.val * 10^(27 - mutation.asset_decimals.val) * 10^27 <
      (usage.supplied_scaled_ray.val + delta.val) * mutation.market_index.supply_index.val) :
    updateSupplyUsage env usage delta cap mutation = .error (.hostError 0 311) := by
  have rejected := (ControllerAeneas.Proofs.SpokeUsage.supply_entry_usage_row_admitted env
    usage delta cap mutation.market_index.supply_index mutation.asset_decimals
    decimals positive capNonnegative rescaleFits usageNonnegative deltaNonnegative).2
  have extracted := rejected.mpr (Or.inr ⟨fits, above⟩)
  have scaledNonnegative : 0 ≤ cap.val * 10^(27 - mutation.asset_decimals.val) := by positivity
  obtain ⟨scaled, rescaled, _⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
    (ControllerAeneas.Proofs.sz_from_asset_val env cap mutation.asset_decimals decimals
      ⟨by omega, rescaleFits⟩)
  obtain ⟨limit, computed, _⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
    (ControllerAeneas.Proofs.SpokeUsage.asset_cap_value env cap mutation.asset_decimals
      mutation.market_index.supply_index decimals positive capNonnegative rescaleFits)
  obtain ⟨total, totalComputed, _⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
    (ControllerAeneas.Proofs.checked_add_raw_spec env usage.supplied_scaled_ray delta
      ⟨by omega, fits⟩)
  have added : controller_aeneas.math.fp.Ray.checked_add usage.supplied_scaled_ray env delta =
      .ok total := by simp [controller_aeneas.math.fp.Ray.checked_add, totalComputed]
  have index : mutation.market_index.supply_index ≠ 0#i128 := by
    intro zero
    rw [zero] at positive
    exact (by decide : ¬ 0 < (0#i128).val) positive
  simp [updateSupplyUsage, extracted, rescaled, index, computed, added]

private structure SupplyMerge where
  positions : GuestMap.Entries
  usage : UsageBuffer
  state : GuestLedger.State
  riskCache : controller_aeneas.context.Context
  events : List SupplyEventLeg

private def loadSupplyUsage (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (cache : UsageBuffer) (store : GuestLedger.Store) (spoke : U32) (market : Key) :
    Except Trap (UsageRow × GuestLedger.Store) :=
  match MapModel.get GuestMap.compareKey cache (positionKey address market) with
  | .ok (_, usage) => .ok (usage, store)
  | .error .missingValue => readSupplyUsage ctx address store spoke market
  | .error error => .error (GuestObjects.mapError error)

private noncomputable def mergeSupplyLegWith [Monad m]
    (lift : ∀ {α}, Except Trap α → m α)
    (loadUsage : UsageBuffer → GuestLedger.Store → U32 → Key → m (UsageRow × GuestLedger.Store))
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback)
    (before : SupplyMerge) (leg : Entry × Mutation) : m SupplyMerge := do
  let (entry, mutation) := leg
  let market := entry.action.hub_asset
  let key := positionKey address market
  let (listing, cap) ← lift (admittedSupplyListing ctx address admitted writeback.spoke market)
  let old ← lift (lookupSupplyRaw address before.positions market)
  let (risk, riskCache, state) ← lift (refreshSupplyRisk address addressId loadMarkets before.riskCache
    before.state market before.positions writeback.debts mutation old listing)
  let delta ← lift (usageDelta before.riskCache.env (old.map (·.scaled_amount) |>.getD 0#i128) mutation)
  let (usage, store) ← loadUsage before.usage
    (GuestLedger.commitStorageFrame state.store) writeback.spoke market
  let updated ← lift (updateSupplyUsage before.riskCache.env usage delta cap mutation)
  let buffered ← lift ((MapModel.put GuestMap.compareKey before.usage key (market, updated)).mapError
    GuestObjects.mapError)
  let positions ← lift ((mergeSupplyPosition address market risk before.positions).mapError GuestObjects.mapError)
  return ⟨positions, buffered, { state with store := GuestLedger.startStorageFrame store },
    riskCache, ⟨mutation, risk⟩ :: before.events⟩

private noncomputable def mergeSupplyLeg (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback)
    (before : SupplyMerge) (leg : Entry × Mutation) : Except Trap SupplyMerge :=
  mergeSupplyLegWith id (loadSupplyUsage ctx address) ctx address addressId loadMarkets admitted writeback before leg

/-- The modeled merge consults the admitted listing before reading old shares,
matching the extracted entry's first failing operation. -/
theorem supply_merge_listing_error_precedes_position
    {ctx address addressId loadMarkets admitted writeback before entry mutation error}
    (denied : admittedSupplyListing ctx address admitted writeback.spoke entry.action.hub_asset =
      .error error) :
    mergeSupplyLeg ctx address addressId loadMarkets admitted writeback before (entry, mutation) =
      .error error := by
  simp [mergeSupplyLeg, mergeSupplyLegWith, denied, Bind.bind, Except.bind]

/-- The usage check observes the post-Pool index and the exact positions
and usage brought forward by the preceding legs. -/
theorem supply_merge_usage_error
    {ctx address addressId loadMarkets admitted writeback before entry mutation old listing cap
      risk riskCache riskState delta usage usageStore error}
    (positionRead : lookupSupplyRaw address before.positions entry.action.hub_asset = .ok old)
    (listed : admittedSupplyListing ctx address admitted writeback.spoke entry.action.hub_asset =
      .ok (listing, cap))
    (riskRead : refreshSupplyRisk address addressId loadMarkets before.riskCache before.state
      entry.action.hub_asset before.positions writeback.debts mutation old listing =
        .ok (risk, riskCache, riskState))
    (subtracted : usageDelta before.riskCache.env (old.map (·.scaled_amount) |>.getD 0#i128) mutation = .ok delta)
    (usageRead : loadSupplyUsage ctx address before.usage (GuestLedger.commitStorageFrame riskState.store)
      writeback.spoke entry.action.hub_asset = .ok (usage, usageStore))
    (denied : updateSupplyUsage before.riskCache.env usage delta cap mutation = .error error) :
    mergeSupplyLeg ctx address addressId loadMarkets admitted writeback before (entry, mutation) =
      .error error := by
  simp [mergeSupplyLeg, mergeSupplyLegWith, positionRead, listed, riskRead, subtracted, usageRead, denied, Bind.bind, Except.bind]

/-- The accounting inputs and mutations used in one actual merge step. The
position map and the spoke buffer both start at the preceding step's state. -/
def SupplyMergeAccounting (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback)
    (before : SupplyMerge) (leg : Entry × Mutation) (after : SupplyMerge)
    (usagePost : UsageRow → UsageRow → Prop := fun _ _ => True) : Prop :=
  let market := leg.1.action.hub_asset
  let mutation := leg.2
  ∃ (old : Option controller_aeneas.types.AccountPositionRaw) (listing : controller_aeneas.types.AssetConfig)
    (cap : I128) (risk : controller_aeneas.types.AccountPosition) (usageState : GuestLedger.State)
    (usage : UsageRow) (usageStore : GuestLedger.Store) (delta : I128) (updated : UsageRow),
    lookupSupplyRaw address before.positions market = .ok old ∧
    admittedSupplyListing ctx address admitted writeback.spoke market = .ok (listing, cap) ∧
    refreshSupplyRisk address addressId loadMarkets before.riskCache before.state market before.positions
      writeback.debts mutation old listing = .ok (risk, after.riskCache, usageState) ∧
    loadSupplyUsage ctx address before.usage (GuestLedger.commitStorageFrame usageState.store)
      writeback.spoke market = .ok (usage, usageStore) ∧
    usageDelta before.riskCache.env (old.map (·.scaled_amount) |>.getD 0#i128) mutation = .ok delta ∧
    controller_aeneas.spoke_usage.entry_usage_row before.riskCache.env .Supply usage delta cap
      mutation.market_index.supply_index mutation.asset_decimals = .ok updated ∧
    MapModel.put GuestMap.compareKey before.usage (positionKey address market) (market, updated) =
      .ok after.usage ∧
    mergeSupplyPosition address market risk before.positions = .ok after.positions ∧
    risk.scaled_amount = mutation.position.scaled_amount ∧
    after.events = ⟨mutation, risk⟩ :: before.events ∧
    after.state.store = GuestLedger.startStorageFrame usageStore ∧
    updated.supplied_scaled_ray.val = usage.supplied_scaled_ray.val +
      (mutation.position.scaled_amount.val - ((old.map (·.scaled_amount)).getD 0#i128).val) ∧
    updated.borrowed_scaled_ray = usage.borrowed_scaled_ray ∧
    (∃ limit, controller_aeneas.rates.scaling.calculate_scaled_cap before.riskCache.env cap
        mutation.asset_decimals mutation.market_index.supply_index = .ok limit ∧
      updated.supplied_scaled_ray.val ≤ limit.val) ∧
    usagePost usage updated

/-- A nonzero Pool balance is visible in the updated Controller position map. -/
theorem supply_merge_position_has_pool_shares
    {ctx address addressId loadMarkets admitted writeback before leg after}
    (step : SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg after)
    (nonzero : leg.2.position.scaled_amount ≠ 0#i128) :
    ∃ row : controller_aeneas.types.AccountPositionRaw,
      row.scaled_amount = leg.2.position.scaled_amount ∧
      MapModel.get GuestMap.compareKey after.positions (positionKey address leg.1.action.hub_asset) =
        .ok ⟨supplyPositionVal row, none⟩ := by
  obtain ⟨_, _, _, risk, _, _, _, _, _, _, _, _, _, _, _, _, merged, shares, _⟩ := step
  have riskNonzero : risk.scaled_amount ≠ 0#i128 := fun zero => nonzero (shares.symm.trans zero)
  have encoded := supply_position_row_exact risk
  simp only [riskNonzero, ↓reduceIte] at encoded
  exact ⟨_, shares, merged_supply_position_visible encoded merged⟩


private theorem updated_supply_usage_comes_from_extraction {env usage delta cap mutation row}
    (ran : updateSupplyUsage env usage delta cap mutation = .ok row) :
    controller_aeneas.spoke_usage.entry_usage_row env .Supply usage delta cap
      mutation.market_index.supply_index mutation.asset_decimals = .ok row := by
  dsimp only [updateSupplyUsage] at ran
  generalize extraction : (controller_aeneas.spoke_usage.entry_usage_row env .Supply usage delta cap
    mutation.market_index.supply_index mutation.asset_decimals).match = view at ran
  cases view with
  | ok updated =>
    cases ran
    exact Result.match.isOk.mp extraction
  | vis input continuation =>
    cases input with
    | fail error =>
      cases error <;>
        first | contradiction
              | (split at ran <;> repeat' first | contradiction | split at ran)
  | div => contradiction

private theorem supply_delta_exact {env old mutation delta}
    (ran : usageDelta env old mutation = .ok delta) :
    delta.val = mutation.position.scaled_amount.val - old.val := by
  unfold usageDelta at ran
  split at ran
  · cases ran
    have subtracted := Result.match.isOk.mp ‹_›
    unfold controller_aeneas.math.fp.Ray.checked_sub at subtracted
    obtain ⟨_, result, done⟩ := rustSucceeded subtracted
    simp only [Result.ok.injEq] at done
    subst delta
    have checked := result
    unfold controller_aeneas.math.fp.checked_sub_nonneg at checked
    obtain ⟨⟨⟩, _, checked⟩ := rustSucceeded checked
    obtain ⟨⟨⟩, oldValid, checked⟩ := rustSucceeded checked
    obtain ⟨⟨⟩, ordered, _⟩ := rustSucceeded checked
    have oldValid := (massert_ok _).mp oldValid
    have ordered := (massert_ok _).mp ordered
    simp only [IScalar.lt_equiv] at oldValid ordered
    obtain ⟨_, exactSub, value⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
      (ControllerAeneas.Proofs.checked_sub_nonneg_spec _ _ _ (Int.not_lt.mp oldValid) (Int.not_lt.mp ordered))
    rw [exactSub] at result
    simp only [Result.ok.injEq] at result
    simpa only [← result] using value
  · contradiction

private theorem extracted_supply_usage_amounts {env usage delta cap row} {mutation : Mutation}
    (ran : controller_aeneas.spoke_usage.entry_usage_row env .Supply usage delta cap
      mutation.market_index.supply_index mutation.asset_decimals = .ok row) :
    row.supplied_scaled_ray.val = usage.supplied_scaled_ray.val + delta.val ∧
      row.borrowed_scaled_ray = usage.borrowed_scaled_ray ∧
      ∃ limit, controller_aeneas.rates.scaling.calculate_scaled_cap env cap
          mutation.asset_decimals mutation.market_index.supply_index = .ok limit ∧
        row.supplied_scaled_ray.val ≤ limit.val := by
  unfold controller_aeneas.spoke_usage.entry_usage_row at ran
  obtain ⟨shares, guarded, done⟩ := rustSucceeded ran
  simp only [controller_aeneas.math.fp.Ray.raw, bind_ok,
    controller_aeneas.spoke_usage.UsageSide.set_scaled] at done
  simp only [Result.ok.injEq] at done
  subst row
  suffices shares.val = usage.supplied_scaled_ray.val + delta.val ∧
      ∃ limit, controller_aeneas.rates.scaling.calculate_scaled_cap env cap
          mutation.asset_decimals mutation.market_index.supply_index = .ok limit ∧
        shares.val ≤ limit.val from ⟨this.1, rfl, this.2⟩
  unfold controller_aeneas.spoke_usage.enforce_spoke_cap at guarded
  obtain ⟨limit, computed, guarded⟩ := rustSucceeded guarded
  simp only [controller_aeneas.spoke_usage.UsageSide.scaled, bind_ok,
    ControllerAeneas.Proofs.ray_from_same] at guarded
  obtain ⟨sum, added, guarded⟩ := rustSucceeded guarded
  obtain ⟨passed, compared, guarded⟩ := rustSucceeded guarded
  cases passed
  · simp [controller_aeneas.spoke_usage.UsageSide.cap_error] at guarded
  · simp only [↓reduceIte] at guarded
    simp only [Result.ok.injEq] at guarded
    subst shares
    have within : sum.val ≤ limit.val := by
      simpa only [ControllerAeneas.Proofs.sz_ray_le, Result.ok.injEq, decide_eq_true_eq] using compared
    refine ⟨?_, limit, computed, within⟩
    unfold controller_aeneas.math.fp.Ray.checked_add at added
    obtain ⟨_, raw, done⟩ := rustSucceeded added
    simp only [Result.ok.injEq] at done
    subst sum
    have fits : -2^127 ≤ usage.supplied_scaled_ray.val + delta.val ∧
        usage.supplied_scaled_ray.val + delta.val < 2^127 := by
      by_contra overflow
      exact ControllerAeneas.Proofs.checked_add_raw_fail _ _ _ overflow _ raw
    obtain ⟨_, exactAdd, value⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
      (ControllerAeneas.Proofs.checked_add_raw_spec _ _ _ fits)
    rw [exactAdd] at raw
    simp only [Result.ok.injEq] at raw
    simpa only [← raw] using value


private theorem merged_supply_leg_accounts
    {ctx address addressId loadMarkets admitted writeback before leg after}
    (ran : mergeSupplyLeg ctx address addressId loadMarkets admitted writeback before leg = .ok after) :
    SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg after := by
  obtain ⟨entry, mutation⟩ := leg
  unfold mergeSupplyLeg mergeSupplyLegWith at ran
  obtain ⟨⟨listing, cap⟩, listed, ran⟩ := exceptSucceeded ran
  obtain ⟨old, position, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨risk, cache, state⟩, refreshed, ran⟩ := exceptSucceeded ran
  obtain ⟨delta, subtracted, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨usage, store⟩, loaded, ran⟩ := exceptSucceeded ran
  obtain ⟨updated, accepted, ran⟩ := exceptSucceeded ran
  obtain ⟨buffer, buffered, ran⟩ := exceptSucceeded ran
  obtain ⟨positions, merged, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
  subst after
  have extracted := updated_supply_usage_comes_from_extraction accepted
  obtain ⟨usageValue, debtValue, withinCap⟩ := extracted_supply_usage_amounts extracted
  rw [supply_delta_exact subtracted] at usageValue
  exact ⟨old, listing, cap, risk, state, usage, store, delta, updated, position, listed, refreshed,
    loaded, subtracted, extracted, exceptUnmap buffered, exceptUnmap merged,
    refresh_supply_risk_keeps_pool_shares refreshed, rfl, rfl, usageValue, debtValue, withinCap, trivial⟩

/-- Each returned Pool mutation is consumed once, in order, and its
Controller buffers feed directly into the next merge. -/
inductive SupplyMergeAccountingSteps (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) :
    SupplyMerge → List (Entry × Mutation) → SupplyMerge → Prop where
  | nil : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before [] before
  | cons : SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg middle →
      SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback middle rest after →
      SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before (leg :: rest) after

private theorem merged_supply_legs_account
    {ctx address addressId loadMarkets admitted writeback before legs after}
    (ran : legs.foldlM (mergeSupplyLeg ctx address addressId loadMarkets admitted writeback) before =
      .ok after) :
    SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before legs after := by
  induction legs generalizing before with
  | nil =>
    cases ran
    exact .nil
  | cons leg rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨_, step, tail⟩ := exceptSucceeded ran
    exact .cons (merged_supply_leg_accounts step) (ih tail)

/-- The accounting step uses the old position submitted to the Pool. -/
def SupplyMergeUsesFundedPositions (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) :
    SupplyMerge → List (Entry × Mutation) → SupplyMerge → Prop
  | before, [], after => before = after
  | before, leg :: rest, after =>
    ∃ middle : SupplyMerge,
      oldSupplyPosition address before.positions leg.1.action.hub_asset = .ok leg.1.action.position.scaled_amount ∧
      SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg middle
        (fun usage updated => updated.supplied_scaled_ray.val = usage.supplied_scaled_ray.val +
          (leg.2.position.scaled_amount.val - leg.1.action.position.scaled_amount.val)) ∧
      SupplyMergeUsesFundedPositions ctx address addressId loadMarkets admitted writeback middle rest after

theorem supply_merge_uses_funded_positions
    {ctx address addressId loadMarkets admitted writeback before legs after}
    (steps : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before legs after)
    (ordered : GuestMap.Ordered before.positions)
    (distinct : legs.Pairwise (fun a b =>
      (positionKey address a.1.action.hub_asset).value ≠ (positionKey address b.1.action.hub_asset).value))
    (funded : ∀ leg ∈ legs,
      oldSupplyPosition address before.positions leg.1.action.hub_asset = .ok leg.1.action.position.scaled_amount) :
    SupplyMergeUsesFundedPositions ctx address addressId loadMarkets admitted writeback before legs after := by
  induction steps with
  | nil => rfl
  | @cons before first middle rest after step _ ih =>
    obtain ⟨other, distinctTail⟩ := List.pairwise_cons.mp distinct
    obtain ⟨old, listing, cap, risk, usageState, usage, usageStore, delta, updated,
      position, listed, refreshed, loaded, subtracted, extracted, buffered, merged, exactRisk,
      event, stored, shares, debt, within, _⟩ := step
    have oldKnown := funded first (by simp)
    have oldAmount : (old.map (·.scaled_amount) |>.getD 0#i128) = first.1.action.position.scaled_amount := by
      simpa [oldSupplyPosition, position, Except.map] using oldKnown
    have orderedMiddle := (merge_supply_position_frame (query := ⟨.void, none⟩) ordered
      (by simp [positionKey]) merged).1
    refine ⟨middle, oldKnown, ?_, ih orderedMiddle distinctTail ?_⟩
    · exact ⟨old, listing, cap, risk, usageState, usage, usageStore, delta, updated,
        position, listed, refreshed, loaded, subtracted, extracted, buffered, merged, exactRisk,
        event, stored, shares, debt, within, by simpa only [oldAmount] using shares⟩
    · intro entry member
      have unchanged := (merge_supply_position_frame ordered (other entry member) merged).2
      simpa [oldSupplyPosition, lookupSupplyRaw, unchanged] using funded entry (by simp [member])


private theorem supply_merge_usage_post
    {ctx address addressId loadMarkets admitted writeback before leg after}
    {p q : UsageRow → UsageRow → Prop}
    (step : SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg after p)
    (refineUsage : ∀ usage updated, p usage updated → q usage updated) :
    SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg after q := by
  obtain ⟨old, listing, cap, risk, usageState, usage, usageStore, delta, updated,
    position, listed, refreshed, loaded, subtracted, extracted, buffered, merged, exactRisk,
    event, stored, shares, debt, within, post⟩ := step
  exact ⟨old, listing, cap, risk, usageState, usage, usageStore, delta, updated,
    position, listed, refreshed, loaded, subtracted, extracted, buffered, merged, exactRisk,
    event, stored, shares, debt, within, refineUsage usage updated post⟩

/-- The Controller's actual usage reads and buffered writes account for the
exact shares minted by the paired Pool legs. -/
def SupplyMergeCreditsPoolMints (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) :
    SupplyMerge → List (Entry × (Mutation × PoolSupplyHost.Snapshot)) → SupplyMerge → Prop
  | before, [], after => before = after
  | before, (entry, leg) :: rest, after =>
    ∃ (middle : SupplyMerge) (minted : Int),
      PoolSupplyHost.SupplyMint entry leg minted ∧
      SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before (entry, leg.1) middle
        (fun usage updated => updated.supplied_scaled_ray.val = usage.supplied_scaled_ray.val + minted) ∧
      SupplyMergeCreditsPoolMints ctx address addressId loadMarkets admitted writeback middle rest after

private theorem supply_merge_credits_pool_mints
    {ctx address addressId loadMarkets admitted writeback before after entries legs}
    (controller : SupplyMergeUsesFundedPositions ctx address addressId loadMarkets admitted writeback
      before (entries.zip (legs.map Prod.fst)) after)
    (pool : List.Forall₂ (fun entry leg => ∃ minted, PoolSupplyHost.SupplyMint entry leg minted) entries legs) :
    SupplyMergeCreditsPoolMints ctx address addressId loadMarkets admitted writeback
      before (entries.zip legs) after := by
  induction pool generalizing before with
  | nil => exact controller
  | @cons entry leg entries legs accounted _ ih =>
    obtain ⟨middle, _, step, later⟩ := controller
    obtain ⟨minted, poolMint⟩ := accounted
    have exactPosition : leg.1.position.scaled_amount.val =
        entry.action.position.scaled_amount.val + minted := by
      obtain ⟨_, _, _, summary⟩ := poolMint
      exact summary.positionExact
    refine ⟨middle, minted, poolMint, supply_merge_usage_post step ?_, ih later⟩
    intro usage updated added
    change updated.supplied_scaled_ray.val = usage.supplied_scaled_ray.val +
      (leg.1.position.scaled_amount.val - entry.action.position.scaled_amount.val) at added
    omega


private def startSupplyMerge (env : controller_aeneas.aeneas_soroban_shim.Env)
    (writeback : SupplyWriteback) (state : GuestLedger.State) : SupplyMerge :=
  ⟨writeback.positions, [], state, ⟨env, writeback.prices, []⟩, []⟩

structure StagedSupplyWriteback where
  state : GuestLedger.State
  event : Option RuntimeVal
  storageBefore : GuestLedger.Store
  storageOps : List SupplyStorageOp

def StagedSupplyWriteback.publish (ctx : GuestLedger.Context) (staged : StagedSupplyWriteback) :
    GuestLedger.State :=
  match staged.event with
  | none => staged.state
  | some payload =>
    let state := staged.state
    { state with
      events := GuestEvents.record state.events ctx.contractId supplyBatchTopics payload }

/-- The Controller merges each returned leg in order, persisting usage and
positions before publishing the batch with the same refreshed rows. -/
private noncomputable def stageSupplyWritebackWith [Monad m]
    (lift : ∀ {α}, Except Trap α → m α)
    (merge : SupplyMerge → Entry × Mutation → m SupplyMerge)
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (writeback : SupplyWriteback)
    (state : GuestLedger.State) (entries : List Entry) (returned : RuntimeVal) :
    m StagedSupplyWriteback := do
  let .vector values := returned | lift (.error .typeMismatch)
  unless entries.length = values.length do lift (.error (.hostError 0 34))
  let some mutations := values.mapM PoolSupplyHost.decodeMutation | lift (.error .typeMismatch)
  let merged ← (entries.zip mutations).foldlM merge
    (startSupplyMerge env writeback state)
  let store ← lift ((persistSupplyRows ctx address (GuestLedger.commitStorageFrame merged.state.store)
    writeback.accountId writeback.spoke (merged.usage.map Prod.snd) merged.positions).mapError
    GuestStorage.errorTrap)
  let event := if entries.isEmpty then none else
    some (supplyBatchData address writeback entries merged.events.reverse)
  let storageBefore := GuestLedger.commitStorageFrame merged.state.store
  let ops := supplyStorageOps address writeback.accountId writeback.spoke (merged.usage.map Prod.snd) merged.positions
  return ⟨{ merged.state with store := GuestLedger.startStorageFrame store }, event, storageBefore, ops⟩

noncomputable def stageSupplyWriteback (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (loadMarkets : RiskMarketLoader)
    (state : GuestLedger.State) (entries : List Entry) (returned : RuntimeVal) : Except Trap StagedSupplyWriteback :=
  stageSupplyWritebackWith id (mergeSupplyLeg ctx address addressId loadMarkets admitted writeback)
    ctx address env writeback state entries returned

/-- A read observer receives the renewal policy chosen by the SDK
decoder. Missing values never reach that policy. -/
abbrev SupplyReadObserver (m : Type → Type) :=
  GuestLedger.Store → RuntimeVal → (RuntimeVal → Option UInt32) → m Unit

private def loadSupplyUsageObserving [Monad m]
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m)
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (cache : UsageBuffer) (store : GuestLedger.Store) (spoke : U32) (market : Key) :
    m (UsageRow × GuestLedger.Store) :=
  match MapModel.get GuestMap.compareKey cache (positionKey address market) with
  | .error .missingValue => do
    observe store (spokeUsageKey address spoke market)
      (fun value => if (decodeSpokeUsage value).isOk then some 3110400 else none)
    lift (readSupplyUsage ctx address store spoke market)
  | result => lift (match result with
    | .ok (_, usage) => .ok (usage, store)
    | .error error => .error (GuestObjects.mapError error))

/-- Observe the durable spoke-usage read exactly on a local cache miss,
after the preceding listing and risk operations. The typed merge and
persistence are shared with the ordinary Controller finalizer. -/
noncomputable def stageSupplyWritebackObservingUsage [Monad m]
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m)
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (loadMarkets : RiskMarketLoader)
    (state : GuestLedger.State) (entries : List Entry) (returned : RuntimeVal) : m StagedSupplyWriteback :=
  stageSupplyWritebackWith lift (mergeSupplyLegWith lift (loadSupplyUsageObserving lift observe ctx address)
    ctx address addressId loadMarkets admitted writeback)
    ctx address env writeback state entries returned

/-- With successful no-op observations the shared stage reduces to the
same typed finalizer used by the accounting theorems. -/
theorem supply_usage_noop_observation_matches :
    stageSupplyWritebackObservingUsage (m := Except Trap) id (fun _ _ _ => .ok ())
      ctx address addressId env admitted writeback loadMarkets state entries returned =
    stageSupplyWriteback ctx address addressId env admitted writeback loadMarkets state entries returned := by
  have same : loadSupplyUsageObserving (m := Except Trap) id (fun _ _ _ => .ok ()) ctx address =
      loadSupplyUsage ctx address := by
    funext cache store spoke market
    cases found : MapModel.get GuestMap.compareKey cache (positionKey address market) with
    | ok row => obtain ⟨_, _⟩ := row; simp [loadSupplyUsageObserving, loadSupplyUsage, found]
    | error err => cases err <;> simp [loadSupplyUsageObserving, loadSupplyUsage, found, Bind.bind, Except.bind]
  simp only [stageSupplyWritebackObservingUsage, stageSupplyWriteback, same]
  rfl

/-- A successful observed run has a reached value. A bind can reach a
value only after both operations succeeded. -/
structure SupplyObservationSuccess (m : Type → Type) [Monad m] where
  reaches : {α : Type} → m α → α → Prop
  pureValue : ∀ {α : Type} {value reached : α}, reaches (pure value) reached → value = reached
  bindValue : ∀ {α β : Type} {step : m α} {next : α → m β} {value : β},
    reaches (step >>= next) value → ∃ intermediate, reaches step intermediate ∧ reaches (next intermediate) value

namespace SupplyObservationSuccess

variable {m : Type → Type} [Monad m]

def Agrees (rules : SupplyObservationSuccess m) (observed : m α) (typed : Except Trap α) : Prop :=
  ∀ value, rules.reaches observed value → typed = .ok value

theorem pure_agrees (rules : SupplyObservationSuccess m) (value : α) :
    rules.Agrees (pure value) (.ok value) :=
  fun _ ran => congrArg Except.ok (rules.pureValue ran)

theorem bind_agrees (rules : SupplyObservationSuccess m)
    {observed : m α} {typed : Except Trap α} {next : α → m β} {thenTyped : α → Except Trap β}
    (first : rules.Agrees observed typed)
    (rest : ∀ value, rules.Agrees (next value) (thenTyped value)) :
    rules.Agrees (observed >>= next) (typed >>= thenTyped) := by
  intro value ran
  obtain ⟨mid, step, tail⟩ := rules.bindValue ran
  rw [first mid step]
  exact rest mid value tail

theorem after_observation_agrees (rules : SupplyObservationSuccess m)
    {observation : m Unit} {observed : m α} {typed : Except Trap α}
    (continuation : rules.Agrees observed typed) :
    rules.Agrees (observation >>= fun _ => observed) typed := by
  intro value ran
  obtain ⟨_, _, rest⟩ := rules.bindValue ran
  exact continuation value rest

theorem failed_bind_agrees (rules : SupplyObservationSuccess m)
    {observed : m α} {error : Trap} {next : α → m β}
    (first : rules.Agrees observed (.error error)) :
    rules.Agrees (observed >>= next) (.error error) := by
  intro _ ran
  obtain ⟨mid, step, _⟩ := rules.bindValue ran
  cases first mid step

private theorem fold_agrees (rules : SupplyObservationSuccess m)
    {observed : β → α → m β} {typed : β → α → Except Trap β}
    (steps : ∀ state input, rules.Agrees (observed state input) (typed state input))
    (inputs : List α) (initial : β) :
    rules.Agrees (inputs.foldlM observed initial) (inputs.foldlM typed initial) := by
  induction inputs generalizing initial with
  | nil => exact rules.pure_agrees _
  | cons input rest ih => exact rules.bind_agrees (steps _ _) ih

end SupplyObservationSuccess

/-- Erasing successful read observations recovers the exact typed merge,
storage plan and event payload. -/
theorem supply_usage_observation_success_projects {m : Type → Type} [Monad m]
    (rules : SupplyObservationSuccess m)
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m)
    (liftAgrees : ∀ {α} (operation : Except Trap α), rules.Agrees (lift operation) operation) :
    rules.Agrees (stageSupplyWritebackObservingUsage lift observe ctx address addressId env admitted
      writeback loadMarkets state entries returned)
      (stageSupplyWriteback ctx address addressId env admitted writeback loadMarkets state entries returned) := by
  have observedUsage : ∀ cache store spoke market,
      rules.Agrees (loadSupplyUsageObserving lift observe ctx address cache store spoke market)
        (loadSupplyUsage ctx address cache store spoke market) := by
    intro cache store spoke market
    cases found : MapModel.get GuestMap.compareKey cache (positionKey address market) with
    | ok row =>
      obtain ⟨_, _⟩ := row
      simp only [loadSupplyUsageObserving, loadSupplyUsage, found]
      apply liftAgrees
    | error err =>
      cases err <;> simp only [loadSupplyUsageObserving, loadSupplyUsage, found]
      all_goals first | apply liftAgrees | exact rules.after_observation_agrees (liftAgrees _)
  have legs : ∀ before leg,
      rules.Agrees (mergeSupplyLegWith lift (loadSupplyUsageObserving lift observe ctx address)
        ctx address addressId loadMarkets admitted writeback before leg)
        (mergeSupplyLeg ctx address addressId loadMarkets admitted writeback before leg) := by
    intro before leg
    rcases leg with ⟨entry, mutation⟩
    unfold mergeSupplyLeg mergeSupplyLegWith
    apply rules.bind_agrees (liftAgrees _)
    rintro ⟨listing, cap⟩
    apply rules.bind_agrees (liftAgrees _)
    intro old
    apply rules.bind_agrees (liftAgrees _)
    rintro ⟨risk, cache, state⟩
    apply rules.bind_agrees (liftAgrees _)
    intro delta
    apply rules.bind_agrees (observedUsage _ _ _ _)
    rintro ⟨usage, store⟩
    apply rules.bind_agrees (liftAgrees _)
    intro updated
    apply rules.bind_agrees (liftAgrees _)
    intro buffered
    apply rules.bind_agrees (liftAgrees _)
    intro positions
    apply rules.pure_agrees
  unfold stageSupplyWritebackObservingUsage stageSupplyWriteback stageSupplyWritebackWith
  split
  · rename_i values
    by_cases count : entries.length = values.length
    · simp only [count, ↓reduceIte]
      split
      · apply rules.bind_agrees (rules.fold_agrees legs _ _)
        intro merged
        apply rules.bind_agrees (liftAgrees _)
        intro store
        apply rules.pure_agrees
      · apply liftAgrees
    · simp only [count, ↓reduceIte]
      exact rules.failed_bind_agrees (liftAgrees _)
  · apply liftAgrees

theorem staged_supply_storage_ops
    (staged : stageSupplyWriteback ctx address addressId env admitted writeback loadMarkets state entries returned =
      .ok pending) :
    pending.storageOps.foldlM (SupplyStorageOp.apply ctx) pending.storageBefore =
      .ok (GuestLedger.commitStorageFrame pending.state.store) := by
  unfold stageSupplyWriteback stageSupplyWritebackWith at staged
  split at staged
  · rename_i values
    by_cases len : entries.length = values.length
    · simp only [len, ite_true] at staged
      split at staged
      · obtain ⟨merged, _, staged⟩ := exceptSucceeded staged
        obtain ⟨store, persisted, done⟩ := exceptSucceeded staged
        cases done
        rw [supply_storage_ops_match]
        simpa only [GuestLedger.commit_untouched_storage] using (exceptUnmap persisted)
      · contradiction
    · simp [len, Bind.bind, Except.bind] at staged
  · contradiction

noncomputable def finalizeSupply (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (loadMarkets : RiskMarketLoader)
    (state : GuestLedger.State) (entries : List Entry) (returned : RuntimeVal) :
    Except Trap GuestLedger.State :=
  (stageSupplyWriteback ctx address addressId env admitted writeback loadMarkets state entries returned).map
    (StagedSupplyWriteback.publish ctx)

private theorem decodeSupplyMutations (mutations : List Mutation) :
    mutations.mapM (PoolSupplyHost.decodeMutation ∘ PoolSupplyHost.mutationVal) =
      some mutations := by
  induction mutations with
  | nil => rfl
  | cons mutation rest ih => simp [PoolSupplyHost.decode_canonical_mutation, ih]

theorem finalize_supply_publishes_exact_batch
    {ctx address addressId env admitted writeback loadMarkets state merged store}
    {entries : List Entry} {mutations : List Mutation}
    (length : entries.length = mutations.length)
    (merge : (entries.zip mutations).foldlM (mergeSupplyLeg ctx address addressId loadMarkets admitted writeback)
      (startSupplyMerge env writeback state) = .ok merged)
    (persisted : persistSupplyRows ctx address (GuestLedger.commitStorageFrame merged.state.store)
      writeback.accountId writeback.spoke (merged.usage.map Prod.snd) merged.positions = .ok store) :
    finalizeSupply ctx address addressId env admitted writeback loadMarkets state entries
      (.vector (mutations.map PoolSupplyHost.mutationVal)) =
        .ok { merged.state with
          store := GuestLedger.startStorageFrame store
          events := if entries.isEmpty then merged.state.events else
            GuestEvents.record merged.state.events ctx.contractId supplyBatchTopics
              (supplyBatchData address writeback entries merged.events.reverse) } := by
  simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, length, merge, persisted, decodeSupplyMutations,
    Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  cases entries <;> simp [StagedSupplyWriteback.publish]

private theorem merged_supply_event_mutations {ctx address addressId loadMarkets admitted writeback legs before after}
    (steps : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before legs after) :
    after.events.reverse.map SupplyEventLeg.mutation =
      before.events.reverse.map SupplyEventLeg.mutation ++ legs.map Prod.snd := by
  induction steps with
  | nil => simp
  | cons step _ ih =>
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, event, _⟩ := step
    simpa [event, List.append_assoc] using ih

/-- The SDK starts the merge from the resolved account and the Pool child
state. It commits the positions and usage produced by the ordered merge
and publishes the corresponding event. -/
def SupplyWritebackEffects (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (loadMarkets : RiskMarketLoader)
    (initial : GuestLedger.State)
    (entries : List Entry) (mutations : List Mutation) (final : GuestLedger.State) : Prop :=
  ∃ pending : SupplyMerge,
    let legs := pending.events.reverse
    SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback (startSupplyMerge env writeback initial)
      (entries.zip mutations) pending ∧
    legs.map SupplyEventLeg.mutation = mutations ∧
    persistSupplyRows ctx address (GuestLedger.commitStorageFrame pending.state.store)
      writeback.accountId writeback.spoke (pending.usage.map Prod.snd) pending.positions =
        .ok (GuestLedger.commitStorageFrame final.store) ∧
    Storage.valueAt (GuestLedger.commitStorageFrame final.store)
        (ctx.storage.slot .persistent (supplyPositionsKey writeback.accountId)) =
      (if pending.positions.isEmpty then none else
        some (.map (pending.positions.map fun (key, value) => (key.value, value.value)))) ∧
    final.events = (if entries.isEmpty then pending.state.events else
      GuestEvents.record pending.state.events ctx.contractId supplyBatchTopics
        (supplyBatchData address writeback entries legs)) ∧
    ((entries.map (fun entry => (positionKey address entry.action.hub_asset).value)).Nodup →
      SupplyMergeUsesFundedPositions ctx address addressId loadMarkets admitted writeback (startSupplyMerge env writeback initial)
        (entries.zip mutations) pending)

theorem finalized_supply_has_writeback_effects
    {ctx address addressId env admitted writeback loadMarkets state entries mutations final}
    (ordered : GuestMap.Ordered writeback.positions)
    (funded : ∀ entry ∈ entries,
      oldSupplyPosition address writeback.positions entry.action.hub_asset = .ok entry.action.position.scaled_amount)
    (ran : finalizeSupply ctx address addressId env admitted writeback loadMarkets state entries
      (.vector (mutations.map PoolSupplyHost.mutationVal)) = .ok final) :
    SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets state entries mutations final := by
  have lengthOk : entries.length = mutations.length := by
    by_contra mismatch
    simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, mismatch, Bind.bind, Except.bind] at ran
  cases merged : (entries.zip mutations).foldlM
      (mergeSupplyLeg ctx address addressId loadMarkets admitted writeback)
      (startSupplyMerge env writeback state) with
  | error error =>
    simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, lengthOk, merged, decodeSupplyMutations, Bind.bind, Except.bind] at ran
  | ok pending =>
    cases persisted : persistSupplyRows ctx address (GuestLedger.commitStorageFrame pending.state.store)
        writeback.accountId writeback.spoke (pending.usage.map Prod.snd) pending.positions with
    | error error =>
      simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, lengthOk, merged, persisted, decodeSupplyMutations, Bind.bind, Except.bind,
        Except.mapError] at ran
    | ok store =>
      have effects := finalize_supply_publishes_exact_batch lengthOk merged persisted
      rw [effects] at ran
      cases ran
      have accounted := merged_supply_legs_account merged
      have mutationsInOrder : pending.events.reverse.map SupplyEventLeg.mutation = mutations := by
        have aligned := merged_supply_event_mutations accounted
        simpa [startSupplyMerge, List.map_snd_zip, lengthOk.ge] using aligned
      obtain ⟨_, _, positions, _⟩ := supply_rows_commit_together persisted
      refine ⟨pending, accounted, mutationsInOrder, ?_, ?_, rfl, ?_⟩
      · simpa only [GuestLedger.commit_untouched_storage] using persisted
      · simpa only [GuestLedger.commit_untouched_storage] using positions
      · intro distinct
        apply supply_merge_uses_funded_positions accounted ordered
        · have keys : ((entries.zip mutations).map Prod.fst).map
              (fun entry => (positionKey address entry.action.hub_asset).value) =
                entries.map (fun entry => (positionKey address entry.action.hub_asset).value) := by
            rw [List.map_fst_zip lengthOk.le]
          have pairwise := distinct
          rw [← keys, List.nodup_iff_pairwise_ne, List.pairwise_map, List.pairwise_map] at pairwise
          exact pairwise
        · intro leg member
          exact funded _ (List.of_mem_zip member).1

/-- The same Controller buffers that commit to the ledger account for every
paired Pool mint. -/
def SupplyWritesPoolMints (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (loadMarkets : RiskMarketLoader)
    (initial : GuestLedger.State) (entries : List Entry)
    (legs : List (Mutation × PoolSupplyHost.Snapshot)) (final : GuestLedger.State) : Prop :=
  ∃ pending : SupplyMerge,
    SupplyMergeCreditsPoolMints ctx address addressId loadMarkets admitted writeback
      (startSupplyMerge env writeback initial)
      (entries.zip legs) pending ∧
    persistSupplyRows ctx address (GuestLedger.commitStorageFrame pending.state.store)
      writeback.accountId writeback.spoke (pending.usage.map Prod.snd) pending.positions =
        .ok (GuestLedger.commitStorageFrame final.store)

theorem supply_writeback_credits_pool_mints
    {ctx address addressId env admitted writeback loadMarkets initial entries legs final}
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries (legs.map Prod.fst) final)
    (distinct : (entries.map (fun entry => (positionKey address entry.action.hub_asset).value)).Nodup)
    (pool : List.Forall₂ (fun entry leg => ∃ minted, PoolSupplyHost.SupplyMint entry leg minted) entries legs) :
    SupplyWritesPoolMints ctx address addressId env admitted writeback loadMarkets initial entries legs final := by
  obtain ⟨pending, _, _, persisted, _, _, controller⟩ := effects
  exact ⟨pending, supply_merge_credits_pool_mints (controller distinct) pool, persisted⟩


def RiskLoaderPreservesPoolRows (pool : GuestLedger.StorageContext) (address : Nat → RuntimeVal)
    (load : RiskMarketLoader) : Prop :=
  ∀ markets cache before loaded after, load markets cache before = .ok (loaded, after) →
    PoolSupplyHost.PoolRowsPreserved pool address before after

def RiskLoaderPreservesNonce (slot : Storage.Slot Unit AuthNonce.Key) (load : RiskMarketLoader) : Prop :=
  ∀ markets cache before loaded after, load markets cache before = .ok (loaded, after) →
    PoolSupplyHost.signedNonceAt after slot = PoolSupplyHost.signedNonceAt before slot

def RiskLoaderPreservesSlot (slot : Storage.Slot Auth.ContractId RuntimeVal) (load : RiskMarketLoader) : Prop :=
  ∀ markets cache before loaded after, load markets cache before = .ok (loaded, after) →
    Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot

private theorem hypothetical_health_preserves_frame
    {address addressId load cache before market positions debts position threshold health refreshed after}
    {frame : GuestLedger.State → GuestLedger.State → Prop}
    (loader : ∀ markets cache before loaded after, load markets cache before = .ok (loaded, after) → frame before after)
    (ran : hypotheticalSupplyHealth address addressId load cache before market positions debts position threshold =
      .ok (health, refreshed, after)) :
    frame before after := by
  unfold hypotheticalSupplyHealth at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, next⟩, loaded, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, _, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  rw [← done.2.2]
  exact loader _ _ _ _ _ loaded

private theorem supply_risk_refresh_preserves_frame
    {address addressId load cache before market positions debts mutation old listing position refreshed after}
    {frame : GuestLedger.State → GuestLedger.State → Prop}
    (loader : ∀ markets cache before loaded after, load markets cache before = .ok (loaded, after) → frame before after)
    (refl : ∀ state, frame state state)
    (ran : refreshSupplyRisk address addressId load cache before market positions debts mutation old listing =
      .ok (position, refreshed, after)) :
    frame before after := by
  unfold refreshSupplyRisk at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _, next⟩, approved, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  rw [← done.2.2]
  split at approved
  · cases approved
    exact refl _
  · obtain ⟨⟨_, _, settled⟩, healthy, approved⟩ := exceptSucceeded approved
    obtain ⟨_, _, done⟩ := exceptSucceeded approved
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2.2]
    exact hypothetical_health_preserves_frame loader healthy

theorem read_spoke_usage_preserves_values {ctx address before spoke market row after}
    (ran : readSpokeUsage ctx address before spoke market = .ok (row, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold readSpokeUsage at ran
  dsimp only at ran
  split at ran
  · cases ran
    exact fun _ => rfl
  · contradiction
  · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨_, renewed, done⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2]
    exact Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ (exceptUnmap renewed)

private theorem loaded_usage_preserves_values {ctx address cache before spoke market row after}
    (ran : loadSupplyUsage ctx address cache before spoke market = .ok (row, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold loadSupplyUsage at ran
  split at ran
  · cases ran
    exact fun _ => rfl
  · unfold readSupplyUsage at ran
    obtain ⟨⟨loaded, store⟩, read, done⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2]
    exact read_spoke_usage_preserves_values read
  · contradiction

private theorem merged_leg_preserves_pool_rows
    {pool ctx address addressId load admitted writeback before leg after}
    (loader : RiskLoaderPreservesPoolRows pool address load)
    (ran : mergeSupplyLeg ctx address addressId load admitted writeback before leg = .ok after) :
    PoolSupplyHost.PoolRowsPreserved pool address before.state after.state := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, refreshed, usage, _, _, _, _, _, _, stored, _⟩ :=
    merged_supply_leg_accounts ran
  have refreshedFrame := supply_risk_refresh_preserves_frame loader (fun _ _ => ⟨rfl, rfl⟩) refreshed
  apply refreshedFrame.trans
  apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
  intro slot _ _
  rw [stored, GuestLedger.commit_untouched_storage]
  exact loaded_usage_preserves_values usage slot

private theorem merged_leg_preserves_nonce
    (slot : Storage.Slot Unit AuthNonce.Key) (loader : RiskLoaderPreservesNonce slot load)
    (ran : mergeSupplyLeg ctx address addressId load admitted writeback before leg = .ok after) :
    PoolSupplyHost.signedNonceAt after.state slot = PoolSupplyHost.signedNonceAt before.state slot := by
  rcases leg with ⟨entry, mutation⟩
  unfold mergeSupplyLeg mergeSupplyLegWith at ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _, refreshedState⟩, refreshed, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, done⟩ := exceptSucceeded ran
  cases done
  change PoolSupplyHost.signedNonceAt refreshedState slot = PoolSupplyHost.signedNonceAt before.state slot
  exact supply_risk_refresh_preserves_frame loader (fun _ => rfl) refreshed

theorem finalized_supply_preserves_nonce
    (slot : Storage.Slot Unit AuthNonce.Key)
    (loader : RiskLoaderPreservesNonce slot load)
    (ran : finalizeSupply ctx address addressId env admitted writeback load before entries returned = .ok after) :
    PoolSupplyHost.signedNonceAt after slot = PoolSupplyHost.signedNonceAt before slot := by
  unfold finalizeSupply at ran
  cases staged : stageSupplyWriteback ctx address addressId env admitted writeback load before entries returned with
  | error error => simp [staged, Except.map] at ran
  | ok pending =>
    simp only [staged, Except.map, Except.ok.injEq] at ran
    rw [← ran]
    have same : PoolSupplyHost.signedNonceAt (pending.publish ctx) slot =
        PoolSupplyHost.signedNonceAt pending.state slot := by
      cases pending with
      | mk state event _ _ => cases event <;> rfl
    rw [same]
    unfold stageSupplyWriteback stageSupplyWritebackWith at staged
    split at staged
    · rename_i values
      by_cases len : entries.length = values.length
      · simp only [len, ite_true] at staged
        split at staged
        · obtain ⟨merged, mergedRun, staged⟩ := exceptSucceeded staged
          obtain ⟨_, _, done⟩ := exceptSucceeded staged
          cases done
          change PoolSupplyHost.signedNonceAt merged.state slot = PoolSupplyHost.signedNonceAt before slot
          exact PoolSupplyHost.except_foldlM_preserves
            (relation := fun x y : SupplyMerge => PoolSupplyHost.signedNonceAt y.state slot = PoolSupplyHost.signedNonceAt x.state slot)
            (fun _ => rfl) (fun first second => second.trans first)
            (fun step => merged_leg_preserves_nonce slot loader step) mergedRun
        · contradiction
      · simp [len, Bind.bind, Except.bind] at staged
    · contradiction

private theorem persisted_supply_preserves_slot
    {ctx address before accountId spoke rows positions after}
    (ran : persistSupplyRows ctx address before accountId spoke rows positions = .ok after)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (outsideUsage : ∀ market, slot ≠ ctx.storage.slot .persistent (spokeUsageKey address spoke market))
    (outsideSupply : slot ≠ ctx.storage.slot .persistent (supplyPositionsKey accountId)) :
    Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold persistSupplyRows at ran
  obtain ⟨middle, usage, positions⟩ := exceptSucceeded ran
  have usageFrame := PoolSupplyHost.except_foldlM_preserves
    (relation := fun x y => Storage.valueAt y slot = Storage.valueAt x slot)
    (fun _ => rfl) (fun first second => second.trans first) (by
      intro state row next persisted
      exact congrArg (Option.map Storage.Entry.value)
        ((persisted_spoke_usage_exact persisted).2 slot (outsideUsage row.1))) usage
  exact ((persisted_supply_positions_exact positions).2 slot outsideSupply).trans usageFrame

private theorem persisted_supply_preserves_other_contract
    {ctx address before accountId spoke rows positions after}
    (ran : persistSupplyRows ctx address before accountId spoke rows positions = .ok after)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) (separate : slot.contract ≠ ctx.storage.currentContract) :
    Storage.valueAt after slot = Storage.valueAt before slot :=
  persisted_supply_preserves_slot ran slot
    (fun _ same => separate (congrArg Storage.Slot.contract same))
    (fun same => separate (congrArg Storage.Slot.contract same))

/-- Supply's merge, usage persistence, and account TTL renewals preserve the
borrow position value. The linked valuation reads must preserve that slot. -/
theorem supply_writeback_preserves_debt_value
    {ctx address addressId env admitted writeback loadMarkets initial entries mutations final}
    (loader : RiskLoaderPreservesSlot
      (ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)) loadMarkets)
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries mutations final) :
    let slot := ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)
    Storage.valueAt (GuestLedger.commitStorageFrame final.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame initial.store) slot := by
  let slot := ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)
  obtain ⟨pending, steps, _, persisted, _, _, _⟩ := effects
  have preserved {before after : SupplyMerge} {legs}
      (steps : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before legs after) :
      Storage.valueAt (GuestLedger.commitStorageFrame after.state.store) slot =
        Storage.valueAt (GuestLedger.commitStorageFrame before.state.store) slot := by
    induction steps with
    | nil => rfl
    | cons step _ ih =>
      obtain ⟨_, _, _, _, _, _, _, _, _, _, _, refreshed, usage, _, _, _, _, _, _, stored, _⟩ := step
      rw [ih, stored, GuestLedger.commit_untouched_storage]
      exact (loaded_usage_preserves_values usage slot).trans
        (supply_risk_refresh_preserves_frame (frame := fun before after =>
          Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
            Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot)
          loader (fun _ => rfl) refreshed)
  exact (persisted_supply_preserves_slot persisted slot
    (fun market => by simp [slot, Storage.Context.slot, borrowPositionsKey, accountKey, spokeUsageKey])
    (by simp [slot, Storage.Context.slot, borrowPositionsKey, supplyPositionsKey, accountKey]; decide)).trans
      (preserved steps)

theorem finalized_supply_preserves_pool_rows
    {pool ctx address addressId env admitted writeback load state entries final}
    {mutations : List Mutation}
    (separate : pool.currentContract ≠ ctx.storage.currentContract)
    (loader : RiskLoaderPreservesPoolRows pool address load)
    (ran : finalizeSupply ctx address addressId env admitted writeback load state entries
      (.vector (mutations.map PoolSupplyHost.mutationVal)) = .ok final) :
    PoolSupplyHost.PoolRowsPreserved pool address state final := by
  have lengthOk : entries.length = mutations.length := by
    by_contra mismatch
    simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, mismatch, Bind.bind, Except.bind] at ran
  cases merged : (entries.zip mutations).foldlM
      (mergeSupplyLeg ctx address addressId load admitted writeback)
      (startSupplyMerge env writeback state) with
  | error error =>
    simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, lengthOk, merged, decodeSupplyMutations, Bind.bind, Except.bind] at ran
  | ok pending =>
    cases persisted : persistSupplyRows ctx address (GuestLedger.commitStorageFrame pending.state.store)
        writeback.accountId writeback.spoke (pending.usage.map Prod.snd) pending.positions with
    | error error =>
      simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, lengthOk, merged, persisted, decodeSupplyMutations, Bind.bind, Except.bind,
        Except.mapError] at ran
    | ok store =>
      rw [finalize_supply_publishes_exact_batch lengthOk merged persisted] at ran
      cases ran
      have frame := PoolSupplyHost.except_foldlM_preserves
        (relation := fun (x y : SupplyMerge) => PoolSupplyHost.PoolRowsPreserved pool address x.state y.state)
        (fun _ _ => ⟨rfl, rfl⟩) (fun first second => first.trans second)
        (fun ran => merged_leg_preserves_pool_rows loader ran) merged
      apply frame.trans
      apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
      intro slot contract _
      rw [GuestLedger.commit_untouched_storage]
      exact persisted_supply_preserves_other_contract persisted slot (contract ▸ separate)

theorem finalize_supply_rejects_mismatched_results
    {ctx address addressId env admitted writeback loadMarkets state} {entries : List Entry} {values : List RuntimeVal}
    (wrongLength : entries.length ≠ values.length) :
    finalizeSupply ctx address addressId env admitted writeback loadMarkets state entries (.vector values) =
      .error (.hostError 0 34) := by
  simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, wrongLength, Bind.bind, Except.bind]

theorem finalize_supply_rejects_failed_merge
    {ctx address addressId env admitted writeback loadMarkets state error}
    {entries : List Entry} {mutations : List Mutation}
    (length : entries.length = mutations.length)
    (failed : (entries.zip mutations).foldlM (mergeSupplyLeg ctx address addressId loadMarkets admitted writeback)
      (startSupplyMerge env writeback state) = .error error) :
    finalizeSupply ctx address addressId env admitted writeback loadMarkets state entries
      (.vector (mutations.map PoolSupplyHost.mutationVal)) = .error error := by
  simp [finalizeSupply, stageSupplyWriteback, stageSupplyWritebackWith, Except.map, length, failed, decodeSupplyMutations, Bind.bind, Except.bind]

/-- A failing merge leg stops finalization at that leg and preserves its
exact error, regardless of how many legs merged before it. This composes
with the extracted spoke-cap check and the public SDK savepoint. -/
theorem finalize_supply_rejects_after_merge_prefix
    {ctx address addressId env admitted writeback loadMarkets state error}
    {entries : List Entry} {mutations : List Mutation}
    {earlier later : List (Entry × Mutation)} {leg : Entry × Mutation} {pending : SupplyMerge}
    (length : entries.length = mutations.length)
    (ordered : entries.zip mutations = earlier ++ leg :: later)
    (accepted : earlier.foldlM (mergeSupplyLeg ctx address addressId loadMarkets admitted writeback)
      (startSupplyMerge env writeback state) = .ok pending)
    (denied : mergeSupplyLeg ctx address addressId loadMarkets admitted writeback pending leg = .error error) :
    finalizeSupply ctx address addressId env admitted writeback loadMarkets state entries
      (.vector (mutations.map PoolSupplyHost.mutationVal)) = .error error := by
  apply finalize_supply_rejects_failed_merge length
  simp [ordered, List.foldlM_append, accepted, List.foldlM_cons, denied, Bind.bind, Except.bind]

/-- The cap comparison, in mathematical integers, at a reached Supply merge.
The preceding scaling and share addition must be representable. -/
structure SupplyCapExceeded (usage : UsageRow) (delta cap : I128) (mutation : Mutation) : Prop where
  decimals : mutation.asset_decimals.val < 27
  positiveIndex : 0 < mutation.market_index.supply_index.val
  nonnegativeCap : 0 ≤ cap.val
  rescaleFits : cap.val * 10^(27 - mutation.asset_decimals.val) < 2^127
  nonnegativeUsage : 0 ≤ usage.supplied_scaled_ray.val
  nonnegativeDelta : 0 ≤ delta.val
  shareSumFits : usage.supplied_scaled_ray.val + delta.val < 2^127
  aboveCap : cap.val * 10^(27 - mutation.asset_decimals.val) * 10^27 <
    (usage.supplied_scaled_ray.val + delta.val) * mutation.market_index.supply_index.val

private def ReachedSupplyCap (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader) (admitted : GuestLedger.Store)
    (writeback : SupplyWriteback) (pending : SupplyMerge) (leg : Entry × Mutation) : Prop :=
  let market := leg.1.action.hub_asset
  ∃ old listing cap risk riskCache riskState delta usage usageStore,
    lookupSupplyRaw address pending.positions market = .ok old ∧
    admittedSupplyListing ctx address admitted writeback.spoke market = .ok (listing, cap) ∧
    refreshSupplyRisk address addressId loadMarkets pending.riskCache pending.state market
      pending.positions writeback.debts leg.2 old listing = .ok (risk, riskCache, riskState) ∧
    usageDelta pending.riskCache.env (old.map (·.scaled_amount) |>.getD 0#i128) leg.2 = .ok delta ∧
    loadSupplyUsage ctx address pending.usage (GuestLedger.commitStorageFrame riskState.store)
      writeback.spoke market = .ok (usage, usageStore) ∧
    SupplyCapExceeded usage delta cap leg.2

/-- In the actual merge order, the selected leg exceeds the cap using the
post-Pool index and the positions and usage reached after earlier legs. -/
def SupplyBatchCapFailure (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (loadMarkets : RiskMarketLoader)
    (state : GuestLedger.State) (entries : List Entry) (mutations : List Mutation) : Prop :=
  ∃ earlier leg later pending,
    entries.zip mutations = earlier ++ leg :: later ∧
    earlier.foldlM (mergeSupplyLeg ctx address addressId loadMarkets admitted writeback)
      (startSupplyMerge env writeback state) = .ok pending ∧
    ReachedSupplyCap ctx address addressId loadMarkets admitted writeback pending leg

theorem finalize_supply_rejects_spoke_cap
    {ctx address addressId env admitted writeback loadMarkets state entries mutations}
    (length : entries.length = mutations.length)
    (failure : SupplyBatchCapFailure ctx address addressId env admitted writeback loadMarkets state entries mutations) :
    finalizeSupply ctx address addressId env admitted writeback loadMarkets state entries
      (.vector (mutations.map PoolSupplyHost.mutationVal)) = .error (.hostError 0 311) := by
  obtain ⟨earlier, ⟨entry, mutation⟩, later, pending, ordered, accepted, reached⟩ := failure
  obtain ⟨_, _, _, _, _, _, _, _, _, position, listing, risk, delta, usage, cap⟩ := reached
  have denied := update_supply_usage_cap_rejection (env := pending.riskCache.env)
    cap.decimals cap.positiveIndex cap.nonnegativeCap
    cap.rescaleFits cap.nonnegativeUsage cap.nonnegativeDelta cap.shareSumFits cap.aboveCap
  exact finalize_supply_rejects_after_merge_prefix length ordered accepted
    (supply_merge_usage_error position listing risk delta usage denied)

/-- A payment selects a token and a market. The scaled position comes from
the resolved account map after each token receipt is measured. -/
structure Deposit where
  market : Key
  requested : I128

abbrev TokenRegistry := PoolSupplyHost.TokenRegistry
abbrev resolveSac := PoolSupplyHost.resolveSac

def fundSacBatch (assetAddress : Nat → RuntimeVal) (tokenAt : TokenRegistry) (check : StellarAsset.Authorize)
    (caller : StellarAsset.Address) (pool : BitVec 256) (positions : GuestMap.Entries) :
    List Deposit → GuestLedger.State → Except Trap (List Entry × GuestLedger.State)
  | [], state => .ok ([], state)
  | deposit :: rest, state => do
    let token ← resolveSac assetAddress tokenAt deposit.market
    let (entry, funded) ← prepareSacLeg assetAddress token check state caller pool
      deposit.market (oldSupplyPosition assetAddress positions deposit.market) deposit.requested
    let (entries, after) ← fundSacBatch assetAddress tokenAt check caller pool positions rest funded
    return (entry :: entries, after)

/-- The measured transfers run in the same order as the prepared Pool batch. -/
inductive MeasuredSupplyBatch (address : Nat → RuntimeVal) (tokenAt : TokenRegistry)
    (check : StellarAsset.Authorize) (caller : StellarAsset.Address) (pool : BitVec 256)
    (positions : GuestMap.Entries) :
    GuestLedger.State → List Deposit → List Entry → GuestLedger.State → Prop
  | nil (state) : MeasuredSupplyBatch address tokenAt check caller pool positions state [] [] state
  | cons {state after next read token entries deposits}
      {transferred : RuntimeVal × GuestLedger.State} {entry : Entry} {deposit : Deposit} {pre post : BitVec 128}
      (target : resolveSac address tokenAt deposit.market = .ok token)
      (balanceBefore : callSac token state "balance" [.contractAddress pool] check =
        .ok (.int128 .signed pre, read))
      (transfer : callSac token read "transfer"
        [caller.value, .contractAddress pool, .int128 .signed deposit.requested.bv] check = .ok transferred)
      (balanceAfter : callSac token transferred.2 "balance" [.contractAddress pool] check =
        .ok (.int128 .signed post, next))
      (market : entry.action.hub_asset = deposit.market)
      (position : oldSupplyPosition address positions deposit.market = .ok entry.action.position.scaled_amount)
      (received : entry.action.amount.val = post.toInt - pre.toInt)
      (tail : MeasuredSupplyBatch address tokenAt check caller pool positions next deposits entries after) :
      MeasuredSupplyBatch address tokenAt check caller pool positions state (deposit :: deposits)
        (entry :: entries) after

theorem funded_batch_measures_receipts {address tokenAt check caller pool positions deposits before entries after}
    (funded : fundSacBatch address tokenAt check caller pool positions deposits before = .ok (entries, after)) :
    MeasuredSupplyBatch address tokenAt check caller pool positions before deposits entries after := by
  induction deposits generalizing before entries after with
  | nil =>
    simp [fundSacBatch] at funded
    obtain ⟨rfl, rfl⟩ := funded
    exact .nil _
  | cons deposit rest ih =>
    cases target : resolveSac address tokenAt deposit.market with
    | error err => simp [fundSacBatch, target, Bind.bind, Except.bind] at funded
    | ok token =>
      cases leg : prepareSacLeg address token check before caller pool
          deposit.market (oldSupplyPosition address positions deposit.market) deposit.requested with
      | error err => simp [fundSacBatch, target, leg, Bind.bind, Except.bind] at funded
      | ok pair =>
        obtain ⟨entry, next⟩ := pair
        cases tail : fundSacBatch address tokenAt check caller pool positions rest next with
        | error err => simp [fundSacBatch, target, leg, tail, Bind.bind, Except.bind] at funded
        | ok pair =>
          obtain ⟨remaining, final⟩ := pair
          simp [fundSacBatch, target, leg, tail, Bind.bind, Except.bind, Pure.pure, Except.pure] at funded
          obtain ⟨rfl, rfl⟩ := funded
          obtain ⟨_, _, _, _, pre, transfer, post, _, market, position, received⟩ :=
            prepared_leg_uses_measured_receipt leg
          exact .cons target pre transfer post market position received (ih tail)

theorem measured_supply_reads_old_positions {address tokenAt check caller pool positions before deposits entries after}
    (funded : MeasuredSupplyBatch address tokenAt check caller pool positions before deposits entries after) :
    ∀ entry ∈ entries, oldSupplyPosition address positions entry.action.hub_asset =
      .ok entry.action.position.scaled_amount := by
  induction funded with
  | nil => simp
  | cons _ _ _ _ market position _ _ ih =>
    intro entry member
    rcases List.mem_cons.mp member with rfl | later
    · simpa only [market] using position
    · exact ih entry later


theorem measured_supply_covers_markets
    {address tokenAt check caller pool positions before deposits entries after}
    (funded : MeasuredSupplyBatch address tokenAt check caller pool positions before deposits entries after)
    (tracked : Key → Prop) (covered : ∀ deposit ∈ deposits, tracked deposit.market) :
    ∀ entry ∈ entries, tracked entry.action.hub_asset := by
  induction funded with
  | nil => simp
  | cons _ _ _ _ market _ _ _ ih =>
    intro entry member
    rcases List.mem_cons.mp member with rfl | later
    · rw [market]
      exact covered _ List.mem_cons_self
    · exact ih (fun deposit present => covered deposit (List.mem_cons_of_mem _ present)) entry later


/-- The measured balance reads and transfer leave every Pool market row
intact, so the Pool invariant can be established before funding. -/
theorem measured_supply_preserves_pool_rows
    {ctx address tokenAt check caller pool positions before deposits entries after}
    (funded : MeasuredSupplyBatch address tokenAt check caller pool positions before deposits entries after)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage check) :
    PoolSupplyHost.PoolRowsPreserved ctx address before after := by
  induction funded with
  | nil _ => exact fun _ => ⟨rfl, rfl⟩
  | @cons state after next read token entries deposits transferred entry deposit pre post
      _ balanceBefore transfer balanceAfter _ _ _ _ ih =>
    obtain ⟨returned, moved⟩ := transferred
    have first := PoolSupplyHost.sac_balance_preserves_pool_rows
      (ctx := ctx) (address := address) (who := .contract pool) balanceBefore
    have second := PoolSupplyHost.sac_transfer_preserves_pool_rows
      (ctx := ctx) (address := address) (receiver := .contract pool) transfer authFrame
    have third := PoolSupplyHost.sac_balance_preserves_pool_rows
      (ctx := ctx) (address := address) (who := .contract pool) balanceAfter
    exact first.trans (second.trans (third.trans ih))

theorem measured_supply_preserves_present_nonce
    (funded : MeasuredSupplyBatch address tokenAt check caller pool positions before deposits entries after)
    (authFrame : PoolSupplyHost.AuthorizationPreservesPresentNonce check)
    (present : PoolSupplyHost.signedNonceAt before slot = some nonce) :
    PoolSupplyHost.signedNonceAt after slot = some nonce := by
  induction funded with
  | nil _ => exact present
  | cons _ balanceBefore transfer balanceAfter _ _ _ _ ih =>
    have first := PoolSupplyHost.sac_balance_preserves_nonce (who := .contract pool) (slot := slot) balanceBefore
    have second := PoolSupplyHost.sac_transfer_preserves_present_nonce (receiver := .contract pool) (slot := slot)
      transfer authFrame (first.trans present)
    have third := PoolSupplyHost.sac_balance_preserves_nonce (who := .contract pool) (slot := slot) balanceAfter
    exact ih (third.trans second)

/-- Invoke the modeled Pool endpoint with the exact ordered entries built by
Controller funding. The Controller result writer runs after the Pool call. -/
def invokeFundedSupply (pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tokenAt : TokenRegistry) (check : StellarAsset.Authorize) (caller : StellarAsset.Address)
    (positions : GuestMap.Entries)
    (finish : GuestLedger.State → List Entry → RuntimeVal → Except Trap GuestLedger.State)
    (before : GuestLedger.State) (deposits : List Deposit) :
    Except PoolSupplyHost.SupplyError (RuntimeVal × GuestLedger.State) := do
  let (entries, funded) ← (fundSacBatch address tokenAt check caller pool.contractId positions deposits before).mapError .boundary
  let args := RuntimeVal.vector (entries.map (PoolSupplyHost.entryVal address))
  let (wire, objects) ← (GuestInt256.encode funded.objects args).mapError .boundary
  let child := funded.auth.pushFrame ⟨pool.contractId, "supply", [args]⟩
  let ((returned, decodedObjects), effects) ← PoolSupplyHost.invokeLazyOnLedger pool info
    address addressId ⟨child, objects⟩ funded wire
  let result ← (GuestInt256.decode decodedObjects returned).mapError .boundary
  let final ← (finish { effects with auth := child.popFrame } entries result).mapError .boundary
  return (result, final)

/-- After funding and a successful Pool call, the Controller finalizer
sees exactly the decoded Pool result and the child's staged state. -/
theorem funded_supply_reaches_finalizer
    {pool info address addressId tokenAt check caller positions finish before deposits entries funded
      wire objects returned outputObjects effects result}
    (funding : fundSacBatch address tokenAt check caller pool.contractId positions deposits before =
      .ok (entries, funded))
    (encode : GuestInt256.encode funded.objects (.vector (entries.map (PoolSupplyHost.entryVal address))) =
      .ok (wire, objects))
    (poolRan : PoolSupplyHost.invokeLazyOnLedger pool info address addressId
      ⟨funded.auth.pushFrame ⟨pool.contractId, "supply", [.vector (entries.map (PoolSupplyHost.entryVal address))]⟩,
        objects⟩ funded wire = .ok ((returned, outputObjects), effects))
    (decoded : GuestInt256.decode outputObjects returned = .ok result) :
    let child := funded.auth.pushFrame
      ⟨pool.contractId, "supply", [.vector (entries.map (PoolSupplyHost.entryVal address))]⟩
    invokeFundedSupply pool info address addressId tokenAt check caller positions finish before deposits =
      ((finish { effects with auth := child.popFrame } entries result).mapError
        PoolSupplyHost.SupplyError.boundary).map (fun final => (result, final)) := by
  dsimp only
  simp only [invokeFundedSupply, funding, Except.mapError, Bind.bind, Except.bind, encode,
    poolRan, decoded, Except.map, Pure.pure, Except.pure]

set_option maxHeartbeats 500000 in
/-- The measured Controller request reaches the staged Pool ledger. A
failure in Controller writeback after a successful Pool call restores the
savepoint from before funding, including the Pool's TTL and storage writes. -/
theorem funded_supply_commit_or_rollback
    {pool info address addressId tokenAt check caller positions finish before deposits entries funded
      wire objects qualified renewed legs store returned decodedObjects}
    (funding : fundSacBatch address tokenAt check caller pool.contractId positions deposits before =
      .ok (entries, funded))
    (encode : GuestInt256.encode funded.objects (.vector (entries.map (PoolSupplyHost.entryVal address))) =
      .ok (wire, objects))
    (owner : PoolSupplyHost.authorizeOwner pool.storage (GuestLedger.commitStorageFrame funded.store)
      ⟨funded.auth.pushFrame ⟨pool.contractId, "supply", [.vector (entries.map (PoolSupplyHost.entryVal address))]⟩,
        objects⟩ = .ok qualified)
    (renewedInstance : PoolSupplyHost.renewPoolSupplyInstance pool funded = .ok renewed)
    (scanned : PoolSupplyHost.scanLedgerEntries pool info address addressId []
      (GuestLedger.commitStorageFrame renewed.store) (entries.map (PoolSupplyHost.entryVal address)) =
        .ok (legs, store))
    (encodedReturn : PoolSupplyHost.encodeReturn qualified.objects (legs.map Prod.fst) =
      .ok (returned, decodedObjects)) :
    let values := entries.map (PoolSupplyHost.entryVal address)
    let child := funded.auth.pushFrame ⟨pool.contractId, "supply", [.vector values]⟩
    let result := RuntimeVal.vector ((legs.map Prod.fst).map PoolSupplyHost.mutationVal)
    let afterPool := { PoolSupplyHost.publishSupplyBatch pool address renewed legs store with
      auth := child.popFrame }
    Transaction.step (invokeFundedSupply pool info address addressId tokenAt check caller positions finish)
      before deposits =
        match finish afterPool entries result with
        | .ok final => (.ok result, final)
        | .error error => (.error (.boundary error), before) := by
  dsimp only
  have argument := PoolSupplyHost.encoded_vector_decodes funded.objects objects _ wire encode
  have argumentRead : PoolSupplyHost.readBatchArgument objects wire =
      .ok (entries.map (PoolSupplyHost.entryVal address)) := by
    simp [PoolSupplyHost.readBatchArgument, argument, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have executed := PoolSupplyHost.supply_from_ledger_commits
    (ctx := pool) (info := info) (address := address) (addressId := addressId)
    (auth := ⟨funded.auth.pushFrame
      ⟨pool.contractId, "supply", [.vector (entries.map (PoolSupplyHost.entryVal address))]⟩, objects⟩)
    (before := funded) (wire := wire) (values := entries.map (PoolSupplyHost.entryVal address))
    (qualified := qualified) (renewed := renewed) (legs := legs) (store := store)
    (encoded := (returned, decodedObjects))
    argumentRead owner renewedInstance scanned encodedReturn
  have returnedValue := PoolSupplyHost.encoded_return_decodes _ _ _ _ encodedReturn
  rw [Transaction.step, funded_supply_reaches_finalizer funding encode executed returnedValue]
  generalize finish
    { PoolSupplyHost.publishSupplyBatch pool address renewed legs store with
      auth := (funded.auth.pushFrame
        ⟨pool.contractId, "supply", [.vector (entries.map (PoolSupplyHost.entryVal address))]⟩).popFrame }
    entries (.vector ((legs.map Prod.fst).map PoolSupplyHost.mutationVal)) = finalized
  cases finalized <;> rfl

/-- A rejection by Controller funding, Pool, or Controller writeback rolls
back the common savepoint, including token balances, TTLs saved in the
ledger state, and both contracts' buffered events. -/
theorem funded_supply_failure_restores_ledger
    {pool info address addressId tokenAt check caller positions finish before deposits error}
    (failed : invokeFundedSupply pool info address addressId tokenAt check caller positions finish before deposits =
      .error error) :
    Transaction.step (invokeFundedSupply pool info address addressId tokenAt check caller positions finish)
      before deposits = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- Project the funded execution onto the public Controller return. Pool
mutations are consumed by the finalizer and the resolved account ID is returned. -/
noncomputable def invokeControllerSupply (controller pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry) (check : StellarAsset.Authorize) (caller : StellarAsset.Address)
    (writeback : SupplyWriteback)
    (loadMarkets : RiskMarketLoader) (before : GuestLedger.State) (deposits : List Deposit) :
    Except PoolSupplyHost.SupplyError (U64 × GuestLedger.State) := do
  let (_, final) ← invokeFundedSupply pool info address addressId tokenAt check caller writeback.positions
    (finalizeSupply controller address addressId env (GuestLedger.commitStorageFrame before.store) writeback loadMarkets) before deposits
  return (writeback.accountId, final)

theorem controller_supply_commit_result
    {controller pool info address addressId env tokenAt check caller writeback loadMarkets before deposits result after}
    (committed : Transaction.step (invokeFundedSupply pool info address addressId tokenAt check caller writeback.positions
        (finalizeSupply controller address addressId env (GuestLedger.commitStorageFrame before.store) writeback loadMarkets)) before deposits = (.ok result, after)) :
    Transaction.step (invokeControllerSupply controller pool info address addressId env tokenAt check caller
      writeback loadMarkets) before deposits = (.ok writeback.accountId, after) := by
  unfold Transaction.step at committed ⊢
  unfold invokeControllerSupply
  split at committed
  · rename_i value state executed
    simp only [Prod.mk.injEq, Except.ok.injEq] at committed
    obtain ⟨rfl, rfl⟩ := committed
    simp [executed, Bind.bind, Except.bind, Pure.pure, Except.pure]
  · simp only [Prod.mk.injEq] at committed
    cases committed.1

theorem controller_supply_failure_rolls_back
    {controller pool info address addressId env tokenAt check caller writeback loadMarkets before deposits error}
    (failed : invokeFundedSupply pool info address addressId tokenAt check caller writeback.positions
      (finalizeSupply controller address addressId env (GuestLedger.commitStorageFrame before.store) writeback loadMarkets) before deposits = .error error) :
    Transaction.step (invokeControllerSupply controller pool info address addressId env tokenAt check caller
      writeback loadMarkets) before deposits = (.error error, before) := by
  apply Transaction.step_error
  simp [invokeControllerSupply, failed, Bind.bind, Except.bind]

abbrev Payment := controller_aeneas.types.HubAssetKey × I128

def sdkArgumentError : Trap := .hostError 1 6

def sdkPaymentVal (address : Nat → RuntimeVal) (payment : Payment) : RuntimeVal :=
  .vector [(positionKey address ⟨payment.1.hub_id, payment.1.asset⟩).value,
    .int128 .signed payment.2.bv]

def decodeSdkPayment (addressId : RuntimeVal → Option Nat) : RuntimeVal → Except Trap Payment
  | .vector [market, .int128 .signed amount] => do
    let some key := PoolSupplyHost.decodeMarketKey addressId market | throw sdkArgumentError
    return (⟨key.hub_id, key.asset⟩, ⟨amount⟩)
  | _ => .error sdkArgumentError

theorem decode_canonical_sdk_payment {address addressId} (payment : Payment)
    (identity : addressId (address payment.1.asset) = some payment.1.asset) :
    decodeSdkPayment addressId (sdkPaymentVal address payment) = .ok payment := by
  obtain ⟨⟨hub, asset⟩, amount⟩ := payment
  simp [decodeSdkPayment, sdkPaymentVal, positionKey, PoolSupplyHost.decodeMarketKey, identity,
    Pure.pure, Except.pure]

def authenticateSdkClassic (ctx : GuestLedger.Context) :
    SignedAuthorization.Authenticate GuestLedger.State := fun pending request => do
  let .account signer := request.address | throw SignedAuthorization.invalidAction
  ClassicAccountAuth.check (StellarAsset.classicContext ctx) pending.effects.classic signer
    request.payload request.signature
  return pending

def sdkClassicAuthAddress : StellarAsset.Address → StrKey.Address
  | .account id => .account id
  | .contract id => .contract id

def sdkClassicAuthorizationDecision (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (sender : StellarAsset.Address) :
    Except Trap (SignedAuthorization.Context × SignedAuthorization.Decision GuestLedger.State) := do
  let some config := ctx.signedAuthorization | throw SignedAuthorization.internalError
  let some signed := state.signedAuthorization | throw SignedAuthorization.internalError
  let decision ← SignedAuthorization.authorizeBeforeNonce config (authenticateSdkClassic ctx)
    (signed.withEffects state) (sdkClassicAuthAddress sender) .current
  return (config, decision)

def finishSdkClassicAuthorization (config : SignedAuthorization.Context)
    (decision : SignedAuthorization.Decision GuestLedger.State) : Except Trap GuestLedger.State := do
  let authorized ← decision.finish config
  return { authorized.effects with signedAuthorization := some (authorized.withEffects ()) }

/-- Authorize a classic account against the current signed invocation, using
the same authenticated decision as the metered Supply entry. -/
def authorizeSdkClassic (ctx : GuestLedger.Context) : StellarAsset.Authorize := fun state sender => do
  let (config, decision) ← sdkClassicAuthorizationDecision ctx state sender
  finishSdkClassicAuthorization config decision

private theorem authenticate_sdk_classic_returns_pending
    (ran : authenticateSdkClassic ctx pending request = .ok checked) : checked = pending := by
  unfold authenticateSdkClassic at ran
  split at ran
  · obtain ⟨_, _, done⟩ := exceptSucceeded ran
    cases done
    rfl
  · contradiction

private theorem sdk_classic_authorization_witness
    (ran : authorizeSdkClassic ctx before sender = .ok after) :
    ∃ config signed decision authorized,
      before.signedAuthorization = some signed ∧
      SignedAuthorization.authorizeBeforeNonce config (authenticateSdkClassic ctx)
        (signed.withEffects before) (sdkClassicAuthAddress sender) .current = .ok decision ∧
      decision.finish config = .ok authorized ∧
      after = { authorized.effects with signedAuthorization := some (authorized.withEffects ()) } := by
  unfold authorizeSdkClassic at ran
  obtain ⟨⟨config, decision⟩, selected, ran⟩ := exceptSucceeded ran
  unfold finishSdkClassicAuthorization at ran
  obtain ⟨authorized, finished, ran⟩ := exceptSucceeded ran
  cases ran
  unfold sdkClassicAuthorizationDecision at selected
  split at selected
  · split at selected
    · rename_i signed source
      obtain ⟨_, staged, done⟩ := exceptSucceeded selected
      cases done
      exact ⟨_, signed, _, authorized, source, staged, finished, rfl⟩
    · contradiction
  · contradiction

theorem authorize_sdk_classic_preserves_storage (ctx : GuestLedger.Context) :
    PoolSupplyHost.AuthorizationPreservesStorage (authorizeSdkClassic ctx) := by
  intro before sender after ran
  obtain ⟨config, signed, decision, authorized, _, staged, finished, rfl⟩ :=
    sdk_classic_authorization_witness ran
  have authorizedOk : SignedAuthorization.authorize config (authenticateSdkClassic ctx)
      (signed.withEffects before) (sdkClassicAuthAddress sender) .current = .ok authorized := by
    unfold SignedAuthorization.authorize
    rw [staged]
    exact finished
  change authorized.effects.store = before.store
  exact congrArg GuestLedger.State.store (SignedAuthorization.authorize_preserves_effects authorizedOk
    (fun _ _ _ authenticated => congrArg SignedAuthorization.State.effects
      (authenticate_sdk_classic_returns_pending authenticated)))

theorem authorize_sdk_classic_preserves_present_nonce (ctx : GuestLedger.Context) :
    PoolSupplyHost.AuthorizationPreservesPresentNonce (authorizeSdkClassic ctx) := by
  intro before sender after slot entry ran present
  obtain ⟨config, signed, decision, authorized, source, staged, finished, rfl⟩ :=
    sdk_classic_authorization_witness ran
  have same := SignedAuthorization.authorize_before_nonce_preserves_nonces staged
    (fun _ _ _ authenticated => congrArg SignedAuthorization.State.nonces
      (authenticate_sdk_classic_returns_pending authenticated))
  have reached : decision.reached.nonces slot = some entry := by
    simpa [same, PoolSupplyHost.signedNonceAt, source, SignedAuthorization.State.withEffects] using present
  change authorized.nonces slot = some entry
  exact SignedAuthorization.decision_preserves_present_nonce finished reached

theorem finish_sdk_classic_writes_nonce
    (ran : finishSdkClassicAuthorization config (.consume state index tracker key expiration) = .ok after) :
    PoolSupplyHost.signedNonceAt after (config.nonceContext.slot .temporary key) =
      some ⟨(), some (max expiration config.nonceContext.temporaryMinLiveUntil)⟩ := by
  unfold finishSdkClassicAuthorization at ran
  obtain ⟨signed, finished, done⟩ := exceptSucceeded ran
  cases done
  change signed.nonces (config.nonceContext.slot .temporary key) = _
  exact SignedAuthorization.finished_address_writes_nonce finished

theorem authorize_source_preserves_storage :
    PoolSupplyHost.AuthorizationPreservesStorage StellarAsset.authorize := by
  intro before sender after ran
  unfold StellarAsset.authorize at ran
  obtain ⟨_, _, done⟩ := exceptSucceeded ran
  cases done
  rfl

structure SupplyRequest where
  caller : StellarAsset.Address
  accountId : U64
  spoke : U32
  payments : List Payment

def sessionFlagKey (label : String) : RuntimeVal :=
  .vector [.symbol label.toUTF8]

/-- SDK storage get probes presence before reading and converting a present
value. A failed Bool conversion reaches the SDK's optimized unwrap trap. -/
def sessionFlag (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (durability : Storage.Durability) (label : String) : Except Trap Bool := do
  let store := GuestLedger.commitStorageFrame state.store
  let key := sessionFlagKey label
  let present ← (Storage.hasContractData ctx.storage store durability key).mapError GuestStorage.errorTrap
  if !present then return false
  let value ← (Storage.getContractData ctx.storage store durability key).mapError GuestStorage.errorTrap
  match value with
  | .bool flag => return flag
  | _ => .error .unreachable

theorem session_flag_absence_skips_read {ctx state durability label}
    (absent : Storage.hasContractData ctx.storage (GuestLedger.commitStorageFrame state.store)
      durability (sessionFlagKey label) = .ok false) :
    sessionFlag ctx state durability label = .ok false := by
  simp [sessionFlag, absent, Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure]

theorem session_flag_presence_error_precedes_read {ctx state durability label error}
    (denied : Storage.hasContractData ctx.storage (GuestLedger.commitStorageFrame state.store)
      durability (sessionFlagKey label) = .error error) :
    sessionFlag ctx state durability label = .error (GuestStorage.errorTrap error) := by
  simp [sessionFlag, denied, Except.mapError, Bind.bind, Except.bind]

theorem session_flag_malformed_value_traps {ctx state durability label value}
    (present : Storage.hasContractData ctx.storage (GuestLedger.commitStorageFrame state.store)
      durability (sessionFlagKey label) = .ok true)
    (read : Storage.getContractData ctx.storage (GuestLedger.commitStorageFrame state.store)
      durability (sessionFlagKey label) = .ok value)
    (malformed : ∀ flag, value ≠ .bool flag) :
    sessionFlag ctx state durability label = .error .unreachable := by
  cases value <;> simp_all [sessionFlag, Except.mapError, Bind.bind, Except.bind]

def supplyInvocation (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (request : SupplyRequest) : Auth.Invocation RuntimeVal :=
  ⟨ctx.contractId, "supply", [request.caller.value, .u64 request.accountId.bv, .u32 request.spoke.bv,
    .vector (request.payments.map fun (key, amount) =>
      .vector [.map [(.symbol "asset".toUTF8, address key.asset),
        (.symbol "hub_id".toUTF8, .u32 key.hub_id.bv)], .int128 .signed amount.bv])]⟩

def paymentError : ControllerAeneas.Proofs.SupplyPayments.PaymentRejection → Trap
  | .empty => .hostError 0 16
  | .nonpositive => amountError
  | .overflow => .hostError 0 33

/-- Aeneas runs the production aggregation; the proved integer plan
distinguishes the contract errors that the extraction shim erases. -/
noncomputable def aggregateSupply (env : controller_aeneas.aeneas_soroban_shim.Env)
    (payments : List Payment) : Except Trap (List Payment) :=
  match (controller_aeneas.payment_legs.aggregate_positive_payments env payments).match with
  | .ok rows => .ok rows
  | _ => match ControllerAeneas.Proofs.SupplyPayments.planSupplyPayments payments with
    | .error reason => .error (paymentError reason)
    | .ok _ => .error (.hostError 0 34)

theorem aggregate_supply_rejects_first_error {env payments reason}
    (rejected : ControllerAeneas.Proofs.SupplyPayments.planSupplyPayments payments = .error reason) :
    aggregateSupply env payments = .error (paymentError reason) := by
  have agrees := ControllerAeneas.Proofs.SupplyPayments.aggregate_batch_matches_plan env payments
  rw [rejected] at agrees
  simp [aggregateSupply, agrees, rejected]

theorem aggregate_supply_success_exact {env payments rows}
    (accepted : aggregateSupply env payments = .ok rows) :
    payments ≠ [] ∧ (∀ payment ∈ payments, 0 < payment.2.val) ∧
      (rows.map Prod.fst).Nodup ∧
      rows.map (fun row => (row.1, row.2.val)) =
        (ControllerAeneas.Proofs.SupplyPayments.firstSeenMarkets payments).map
          (fun key => (key, ControllerAeneas.Proofs.SupplyPayments.totalPaidFor payments key)) := by
  unfold aggregateSupply at accepted
  cases result : (controller_aeneas.payment_legs.aggregate_positive_payments env payments).match with
  | ok actual =>
    simp [result] at accepted
    subst rows
    exact ControllerAeneas.Proofs.SupplyPayments.successful_batch_exact env payments actual
      (Aeneas.Std.Result.match.isOk.mp result)
  | vis effect continuation =>
    simp only [result] at accepted
    split at accepted <;> contradiction
  | div =>
    simp only [result] at accepted
    split at accepted <;> contradiction

/-- Scope starts with typed SDK arguments and source-account or invoker
authorization. The pause, authorization, reentrancy and payment checks
run before the account/NFT and price stages. -/
noncomputable def admitSupply (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (before : GuestLedger.State)
    (request : SupplyRequest) : Except Trap (List Payment × GuestLedger.State) := do
  if ← sessionFlag ctx before .instance "Paused" then throw (.hostError 0 1000)
  let framed := { before with auth := before.auth.pushFrame (supplyInvocation ctx address request) }
  let authorized ← StellarAsset.authorize framed request.caller
  if ← sessionFlag ctx authorized .temporary "FlashLoanOngoing" then throw (.hostError 0 400)
  let rows ← aggregateSupply env request.payments
  return (rows, authorized)

theorem supply_pause_precedes_auth_and_payments
    {ctx address env before request}
    (paused : sessionFlag ctx before .instance "Paused" = .ok true) :
    admitSupply ctx address env before request = .error (.hostError 0 1000) := by
  simp [admitSupply, paused, Bind.bind, Except.bind, throwThe, throw]
  rfl

theorem supply_auth_precedes_flash_and_payments
    {ctx address env before request error}
    (unpaused : sessionFlag ctx before .instance "Paused" = .ok false)
    (denied : StellarAsset.authorize
      { before with auth := before.auth.pushFrame (supplyInvocation ctx address request) }
      request.caller = .error error) :
    admitSupply ctx address env before request = .error error := by
  simp [admitSupply, unpaused, denied, Bind.bind, Except.bind]

theorem supply_flash_precedes_payment_validation
    {ctx address env before request authorized}
    (unpaused : sessionFlag ctx before .instance "Paused" = .ok false)
    (auth : StellarAsset.authorize
      { before with auth := before.auth.pushFrame (supplyInvocation ctx address request) }
      request.caller = .ok authorized)
    (ongoing : sessionFlag ctx authorized .temporary "FlashLoanOngoing" = .ok true) :
    admitSupply ctx address env before request = .error (.hostError 0 400) := by
  simp [admitSupply, unpaused, auth, ongoing, Bind.bind, Except.bind, Pure.pure, Except.pure,
    throwThe, throw]
  rfl

def supplyDeposits (rows : List Payment) : List Deposit :=
  rows.map fun (key, amount) => ⟨⟨key.hub_id, key.asset⟩, amount⟩

structure ResolvedSupply where
  writeback : SupplyWriteback
  loadRiskMarkets : RiskMarketLoader

noncomputable def invokeSupplyAfterAdmission (controller pool : GuestLedger.Context)
    (info : LedgerContext.Info) (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry) (check : StellarAsset.Authorize)
    (resolve : SupplyRequest → List Payment → GuestLedger.State → Except Trap (ResolvedSupply × GuestLedger.State))
    (admitted : GuestLedger.State) (request : SupplyRequest) (rows : List Payment) :
    Except PoolSupplyHost.SupplyError (U64 × GuestLedger.State) := do
  let (plan, ready) ← (resolve request rows admitted).mapError .boundary
  (checkConfiguredPool controller pool (GuestLedger.commitStorageFrame ready.store)).mapError .boundary
  let (id, final) ← invokeControllerSupply controller pool info address addressId env tokenAt check request.caller
    plan.writeback plan.loadRiskMarkets ready (supplyDeposits rows)
  return (id, { final with auth := final.auth.popFrame })

/-- The remaining resolver represents account/NFT, listing and price work.
The composed entry fixes ordering and passes the admitted amounts to funding. -/
noncomputable def invokePublicSupply (controller pool : GuestLedger.Context)
    (info : LedgerContext.Info) (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry) (check : StellarAsset.Authorize)
    (resolve : SupplyRequest → List Payment → GuestLedger.State → Except Trap (ResolvedSupply × GuestLedger.State))
    (before : GuestLedger.State) (request : SupplyRequest) :
    Except PoolSupplyHost.SupplyError (U64 × GuestLedger.State) := do
  let (rows, admitted) ← (admitSupply controller address env before request).mapError .boundary
  invokeSupplyAfterAdmission controller pool info address addressId env tokenAt check resolve admitted request rows

theorem public_supply_admission_failure_rolls_back
    {controller pool info address addressId env tokenAt check resolve before request error}
    (denied : admitSupply controller address env before request = .error error) :
    Transaction.step (invokePublicSupply controller pool info address addressId env tokenAt check resolve)
      before request = (.error (.boundary error), before) := by
  apply Transaction.step_error
  simp [invokePublicSupply, denied, Bind.bind, Except.bind, Except.mapError]

theorem public_supply_resolution_failure_rolls_back
    {controller pool info address addressId env tokenAt check resolve before request rows admitted error}
    (accepted : admitSupply controller address env before request = .ok (rows, admitted))
    (denied : resolve request rows admitted = .error error) :
    Transaction.step (invokePublicSupply controller pool info address addressId env tokenAt check resolve)
      before request = (.error (.boundary error), before) := by
  apply Transaction.step_error
  simp [invokePublicSupply, invokeSupplyAfterAdmission, accepted, denied, Bind.bind, Except.bind, Except.mapError]

theorem public_supply_missing_pool_precedes_funding
    {controller pool info address addressId env tokenAt check resolve before request rows admitted plan ready}
    (accepted : admitSupply controller address env before request = .ok (rows, admitted))
    (resolved : resolve request rows admitted = .ok (plan, ready))
    (missing : Storage.getContractData controller.storage (GuestLedger.commitStorageFrame ready.store)
      .instance (.vector [.symbol "Pool".toUTF8]) = .error .missingValue) :
    Transaction.step (invokePublicSupply controller pool info address addressId env tokenAt check resolve)
      before request = (.error (.boundary (.hostError 0 30)), before) := by
  have rejected : checkConfiguredPool controller pool (GuestLedger.commitStorageFrame ready.store) =
      .error (.hostError 0 30) := by
    simp only [checkConfiguredPool, instanceValue, missing, Except.mapError, Bind.bind, Except.bind]
  apply Transaction.step_error
  simp [invokePublicSupply, invokeSupplyAfterAdmission, accepted, resolved, rejected, Bind.bind, Except.bind, Except.mapError]

theorem public_supply_success_uses_admitted_payments
    {controller pool info address addressId env tokenAt check resolve before request
      rows admitted plan ready id final}
    (accepted : admitSupply controller address env before request = .ok (rows, admitted))
    (resolved : resolve request rows admitted = .ok (plan, ready))
    (configured : checkConfiguredPool controller pool (GuestLedger.commitStorageFrame ready.store) = .ok ())
    (committed : invokeControllerSupply controller pool info address addressId env tokenAt check request.caller
      plan.writeback plan.loadRiskMarkets ready (supplyDeposits rows) = .ok (id, final)) :
    Transaction.step (invokePublicSupply controller pool info address addressId env tokenAt check resolve)
      before request = (.ok id, { final with auth := final.auth.popFrame }) := by
  apply Transaction.step_ok
  simp [invokePublicSupply, invokeSupplyAfterAdmission, accepted, resolved, configured, committed, Bind.bind, Except.bind,
    Except.mapError, Pure.pure, Except.pure]

/-- A late error restores the pre-invocation ledger, including any
tentative writes made by the account resolver. -/
theorem public_supply_late_failure_rolls_back
    {controller pool info address addressId env tokenAt check resolve before request
      rows admitted plan ready error}
    (accepted : admitSupply controller address env before request = .ok (rows, admitted))
    (resolved : resolve request rows admitted = .ok (plan, ready))
    (configured : checkConfiguredPool controller pool (GuestLedger.commitStorageFrame ready.store) = .ok ())
    (failed : invokeControllerSupply controller pool info address addressId env tokenAt check request.caller
      plan.writeback plan.loadRiskMarkets ready (supplyDeposits rows) = .error error) :
    Transaction.step (invokePublicSupply controller pool info address addressId env tokenAt check resolve)
      before request = (.error error, before) := by
  apply Transaction.step_error
  simp [invokePublicSupply, invokeSupplyAfterAdmission, accepted, resolved, configured, failed, Bind.bind, Except.bind, Except.mapError]

private def accountNotFound : Trap := .hostError 0 24

def nftOwnerKey (tokenId : U32) : RuntimeVal :=
  .vector [.symbol "Owner".toUTF8, .u32 tokenId.bv]

def nftOwnerTtlThreshold : UInt32 := 501120
def nftOwnerTtlWindow : UInt32 := 518400

private def positionNftOwner (nft : GuestLedger.Context) (store : GuestLedger.Store)
    (id : U32) : Except Trap (StellarAsset.Address × GuestLedger.Store) := do
  let key := nftOwnerKey id
  let raw ← (Storage.getContractData nft.storage store .persistent key).mapError fun error =>
    if error = .missingValue then .hostError 0 200 else GuestStorage.errorTrap error
  let owner ← StellarAsset.address raw
  let next ← (Storage.extendContractDataTtl nft.storage store nft.time
    .persistent key nftOwnerTtlThreshold nftOwnerTtlWindow).mapError GuestStorage.errorTrap
  return (owner, next)

/-- The address is read from the Controller instance. The supplied context
registry identifies the known Position NFT implementation at that address. -/
def resolveNftOwnerTarget (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (store : GuestLedger.Store)
    (accountId : U64) : Except Trap (GuestLedger.Context × U32) := do
  let configured := Storage.getContractData controller.storage store .instance
    (.vector [.symbol "PositionNft".toUTF8])
  let nftId ← match configured with
    | .ok (.contractAddress address) => pure address
    | .error .missingValue => throw accountNotFound
    | .error error => throw (GuestStorage.errorTrap error)
    | .ok _ => throw .typeMismatch
  if 2 ^ 32 ≤ accountId.val then throw accountNotFound
  let some nft := nftAt nftId | throw accountNotFound
  unless nft.contractId = nftId do throw accountNotFound
  return (nft, ⟨BitVec.ofNat 32 accountId.val⟩)

abbrev SupplyOwnerObserver (m : Type → Type) :=
  GuestLedger.Context → GuestLedger.Store → U32 → m Unit

/-- Only the resolved child can observe the owner row. Run that
observation before exposing the typed lookup result to the Controller. -/
def resolveNftOwnerWith [Monad m] (lift : ∀ {α}, Except Trap α → m α)
    (observe : SupplyOwnerObserver m) (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (store : GuestLedger.Store)
    (accountId : U64) : m (StellarAsset.Address × GuestLedger.Store) := do
  let (nft, tokenId) ← lift (resolveNftOwnerTarget controller nftAt store accountId)
  observe nft store tokenId
  lift (match positionNftOwner nft store tokenId with
    | .ok loaded => .ok loaded
    | .error error => if (GuestCall.recoveryCode error).isSome then .error accountNotFound else .error error)

private def resolveNftOwner (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (store : GuestLedger.Store)
    (accountId : U64) : Except Trap (StellarAsset.Address × GuestLedger.Store) :=
  resolveNftOwnerWith id (fun _ _ _ => .ok ()) controller nftAt store accountId

private theorem resolved_nft_owner_id_fits {controller nftAt store accountId owner after}
    (ran : resolveNftOwner controller nftAt store accountId = .ok (owner, after)) :
    accountId.val < 2 ^ 32 := by
  by_contra! tooLarge
  unfold resolveNftOwner resolveNftOwnerWith at ran
  obtain ⟨_, chosen, _⟩ := exceptSucceeded ran
  unfold resolveNftOwnerTarget at chosen
  simp only [tooLarge, ite_true, Bind.bind, Except.bind, Pure.pure, Except.pure] at chosen
  split at chosen <;> contradiction

private theorem position_nft_owner_preserves_values {nft before id owner after}
    (read : positionNftOwner nft before id = .ok (owner, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold positionNftOwner at read
  obtain ⟨_, _, read⟩ := exceptSucceeded read
  obtain ⟨_, _, read⟩ := exceptSucceeded read
  obtain ⟨_, renewed, read⟩ := exceptSucceeded read
  cases read
  exact Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ (exceptUnmap renewed)

private theorem resolved_nft_owner_preserves_values {controller nftAt before accountId owner after}
    (ran : resolveNftOwner controller nftAt before accountId = .ok (owner, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold resolveNftOwner resolveNftOwnerWith resolveNftOwnerTarget at ran
  simp only [Bind.bind, Except.bind, Pure.pure, Except.pure] at ran
  repeat' first | contradiction | split at ran
  all_goals
    cases ran
    exact position_nft_owner_preserves_values (by assumption)

theorem configured_nft_owner_read
    {controller nftAt store accountId nftId nft owner after}
    (configured : Storage.getContractData controller.storage store .instance
      (.vector [.symbol "PositionNft".toUTF8]) = .ok (.contractAddress nftId))
    (inRange : accountId.val < 2 ^ 32)
    (registered : nftAt nftId = some nft) (target : nft.contractId = nftId)
    (owned : positionNftOwner nft store ⟨BitVec.ofNat 32 accountId.val⟩ = .ok (owner, after)) :
    resolveNftOwner controller nftAt store accountId = .ok (owner, after) := by
  simp only [resolveNftOwner, resolveNftOwnerWith, resolveNftOwnerTarget, id_eq, configured, not_le.mpr inRange, registered, target, owned,
    Bind.bind, Except.bind, Pure.pure, Except.pure, ↓reduceIte]

theorem configured_nft_out_of_range
    {controller nftAt store accountId nftId}
    (configured : Storage.getContractData controller.storage store .instance
      (.vector [.symbol "PositionNft".toUTF8]) = .ok (.contractAddress nftId))
    (outside : 2 ^ 32 ≤ accountId.val) :
    resolveNftOwner controller nftAt store accountId = .error accountNotFound := by
  simp only [resolveNftOwner, resolveNftOwnerWith, resolveNftOwnerTarget, id_eq, configured, outside, Bind.bind, Except.bind, Pure.pure, Except.pure,
    ↓reduceIte]
  rfl

/-- A readable, absent owner row in the configured NFT is the NFT's
missing-token rejection, mapped to Controller AccountNotFound. -/
theorem configured_nft_missing_owner_row {accountId : U64}
    (configured : Storage.getContractData controller.storage store .instance
      (.vector [.symbol "PositionNft".toUTF8]) = .ok (.contractAddress nftId))
    (inRange : accountId.val < 2 ^ 32)
    (registered : nftAt nftId = some nft) (target : nft.contractId = nftId)
    (missing : Storage.getContractData nft.storage store .persistent
      (.vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 accountId.val)]) = .error .missingValue) :
    resolveNftOwner controller nftAt store accountId = .error (.hostError 0 24) := by
  have child : positionNftOwner nft store ⟨BitVec.ofNat 32 accountId.val⟩ =
      .error (.hostError 0 200) := by
    unfold positionNftOwner nftOwnerKey
    dsimp only
    rw [missing]
    rfl
  simp only [resolveNftOwner, resolveNftOwnerWith, resolveNftOwnerTarget, id_eq, configured, not_le.mpr inRange, registered, target, child,
    Bind.bind, Except.bind, Pure.pure, Except.pure, ↓reduceIte]
  rfl

theorem nft_owner_malformed_row_precedes_renewal {id : U32}
    (read : Storage.getContractData nft.storage store .persistent
      (.vector [.symbol "Owner".toUTF8, .u32 id.bv]) = .ok raw)
    (invalid : StellarAsset.address raw = .error error) :
    positionNftOwner nft store id = .error error := by
  unfold positionNftOwner nftOwnerKey
  dsimp only
  rw [read]
  simp only [Except.mapError, Bind.bind, Except.bind, invalid]

/-- A nonrecoverable child error crosses the try-call boundary unchanged. -/
theorem configured_nft_propagates_unrecoverable_failure {accountId : U64}
    (configured : Storage.getContractData controller.storage store .instance
      (.vector [.symbol "PositionNft".toUTF8]) = .ok (.contractAddress nftId))
    (inRange : accountId.val < 2 ^ 32)
    (registered : nftAt nftId = some nft) (target : nft.contractId = nftId)
    (failed : positionNftOwner nft store ⟨BitVec.ofNat 32 accountId.val⟩ = .error error)
    (unrecoverable : GuestCall.recoveryCode error = none) :
    resolveNftOwner controller nftAt store accountId = .error error := by
  simp only [resolveNftOwner, resolveNftOwnerWith, resolveNftOwnerTarget, id_eq, configured, not_le.mpr inRange, registered, target, failed,
    unrecoverable, Option.isSome_none, Bool.false_eq_true, Bind.bind, Except.bind, Pure.pure,
    Except.pure, ↓reduceIte]

/-- The SDK model and the extracted call select the same owner after
the instance address read and the checked token-ID narrowing. -/
theorem configured_nft_success_matches_extracted {accountId : U64}
    {addressId : RuntimeVal → Option Nat}
    (configured : Storage.getContractData controller.storage store .instance
      (.vector [.symbol "PositionNft".toUTF8]) = .ok (.contractAddress nftId))
    (inRange : accountId.val < 2 ^ 32)
    (registered : nftAt nftId = some nft) (target : nft.contractId = nftId)
    (owned : positionNftOwner nft store ⟨BitVec.ofNat 32 accountId.val⟩ = .ok (owner, after))
    (targetEncoding : addressId (.contractAddress nftId) = some sourceNft)
    (ownerEncoding : addressId owner.value = some sourceOwner)
    (sourceConfigured : _root_.storage.protocol.try_get_position_nft env = .ok (some sourceNft))
    (sourceReply : _root_.external.position_nft.PositionNftClient.try_owner_of
      ⟨env, sourceNft⟩ (Aeneas.Std.UScalar.cast .U32 accountId) = .ok (.Ok (.Ok sourceOwner))) :
    resolveNftOwner controller nftAt store accountId = .ok (owner, after) ∧
    addressId (.contractAddress nftId) = some sourceNft ∧
    addressId owner.value = some sourceOwner ∧
    controller_aeneas.storage.try_account_owner env accountId = .ok (some sourceOwner) := by
  refine ⟨configured_nft_owner_read configured inRange registered target owned, targetEncoding, ownerEncoding, ?_⟩
  rw [ControllerAeneas.Proofs.AccountLoad.configured_owner_lookup_in_order]
  simp only [sourceConfigured, Aeneas.Std.bind_ok]
  rw [ControllerAeneas.Proofs.AccountLoad.nft_owner_query_in_order, ite_eq_left inRange]
  simp [sourceReply]

/-- Without truncating an unmintable account ID, both paths stop after
the configured address read and before the NFT child call. -/
theorem configured_nft_range_rejection_matches_extracted {accountId : U64}
    (configured : Storage.getContractData controller.storage store .instance
      (.vector [.symbol "PositionNft".toUTF8]) = .ok (.contractAddress nftId))
    (outside : 2 ^ 32 ≤ accountId.val)
    (sourceConfigured : _root_.storage.protocol.try_get_position_nft env = .ok (some sourceNft)) :
    resolveNftOwner controller nftAt store accountId = .error (.hostError 0 24) ∧
    controller_aeneas.storage.try_account_owner env accountId = .ok none := by
  refine ⟨configured_nft_out_of_range configured outside, ?_⟩
  rw [ControllerAeneas.Proofs.AccountLoad.configured_owner_lookup_in_order]
  simp only [sourceConfigured, Aeneas.Std.bind_ok]
  rw [ControllerAeneas.Proofs.AccountLoad.nft_owner_query_in_order, ite_eq_right (not_lt.mpr outside)]

structure ExistingSupplyAccount where
  owner : StellarAsset.Address
  spoke : U32
  mode : U32
  positions : GuestMap.Entries
  debts : GuestMap.Entries

/-- Decode the ledger account into the shared Aeneas account representation.
The SDK position maps still carry raw balances and stamped risk fields. -/
def decodeLoadedControllerAccount (addressId : RuntimeVal → Option Nat)
    (account : ExistingSupplyAccount) : Except Trap controller_aeneas.types.Account := do
  let some owner := addressId account.owner.value | throw .typeMismatch
  let supply ← riskPortfolio addressId decodeSupplyRaw account.positions
  let debt ← riskPortfolio addressId decodeRiskDebt account.debts
  return ⟨owner, account.spoke, supply, debt⟩

private theorem risk_key_codec {address : Nat → RuntimeVal} {addressId value market}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (read : decodeRiskKey addressId value = .ok market) :
    value = (positionKey address ⟨market.hub_id, market.asset⟩).value ∧
      addressId (address market.asset) = some market.asset := by
  unfold decodeRiskKey at read
  split at read
  · rename_i assetField asset hubField hub
    split at read
    · rename_i _ id decoded
      by_cases labels : (assetField == "asset".toUTF8 && hubField == "hub_id".toUTF8) = true
      · simp only [labels, ↓reduceIte, Pure.pure, Except.pure] at read
        cases read
        obtain ⟨rfl, rfl⟩ := by simpa only [Bool.and_eq_true, beq_iff_eq] using labels
        exact ⟨by simp only [positionKey, canonical asset id decoded],
          canonical asset id decoded ▸ decoded⟩
      · simp only [labels] at read
        contradiction
    · split at read <;> contradiction
  · contradiction

private theorem risk_key_of_canonical_addresses {address : Nat → RuntimeVal} {addressId value market}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (read : decodeRiskKey addressId value = .ok market) :
    value = (positionKey address ⟨market.hub_id, market.asset⟩).value :=
  (risk_key_codec canonical read).1

private theorem risk_portfolio_rows {addressId} {decode : RuntimeVal → Except Trap α} {rows decoded}
    (ran : riskPortfolio addressId decode rows = .ok decoded) :
    List.Forall₂ (fun (row : GuestObjects.VectorEntry × GuestObjects.VectorEntry) (item : _ × α) =>
      decodeRiskKey addressId row.1.value = .ok item.1 ∧ decode row.2.value = .ok item.2) rows decoded := by
  induction rows generalizing decoded with
  | nil =>
    cases ran
    exact .nil
  | cons row rest ih =>
    unfold riskPortfolio at ran
    simp only [List.mapM_cons] at ran
    obtain ⟨⟨market, position⟩, first, ran⟩ := exceptSucceeded ran
    obtain ⟨tail, more, ran⟩ := exceptSucceeded ran
    obtain ⟨_, key, first⟩ := exceptSucceeded first
    obtain ⟨_, value, first⟩ := exceptSucceeded first
    cases first
    cases ran
    exact .cons ⟨key, value⟩ (ih more)

/-- A successful raw SDK position lookup gives the same row to the extracted
Controller account when the address decoder accepts only canonical addresses. -/
theorem decoded_account_reads_held_supply
    {address : Nat → RuntimeVal} {addressId account typed}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (market : controller_aeneas.types.HubAssetKey) {stored raw}
    (found : MapModel.get GuestMap.compareKey account.positions
      (positionKey address ⟨market.hub_id, market.asset⟩) = .ok stored)
    (read : decodeSupplyRaw stored.value = .ok raw) :
    ControllerAeneas.Proofs.mapLookup typed.supply_positions market = some raw := by
  classical
  unfold decodeLoadedControllerAccount at decoded
  split at decoded
  · obtain ⟨supply, supplied, decoded⟩ := exceptSucceeded decoded
    obtain ⟨_, _, decoded⟩ := exceptSucceeded decoded
    cases decoded
    have rows := risk_portfolio_rows supplied
    let key := positionKey address ⟨market.hub_id, market.asset⟩
    have canonicalKey : decodeRiskKey addressId key.value = .ok market := by
      cases market
      simp [key, positionKey, decodeRiskKey, roundTrip, Pure.pure, Except.pure]
    have lookup (index : Nat) (valid : index < account.positions.length)
        (same : account.positions[index].1.value = key.value) :
        account.positions[index].2 = stored := by
      have atRow := MapModel.get_by_ordered_pos ordered valid
        (fun row => by simp [GuestMap.compareKey])
        (fun a b increasing => by
          simp only [GuestMap.compareKey, Except.ok.injEq] at increasing ⊢
          rw [← ValueOrder.compareValues_swap, increasing]
          rfl)
      have atKey : MapModel.get GuestMap.compareKey account.positions key =
          .ok account.positions[index].2 := by
        simpa only [MapModel.get, MapModel.find, GuestMap.compareKey, same] using atRow
      exact Except.ok.inj (atKey.symm.trans found)
    change (supply.find? (fun row => decide (row.1 = market))).map Prod.snd = some raw
    cases selected : supply.find? (fun row => decide (row.1 = market)) with
    | none =>
      cases searched : MapModel.find GuestMap.compareKey account.positions key with
      | error error => simp [MapModel.get, key, searched, Bind.bind, Except.bind] at found
      | ok result =>
        cases result with
        | missing index =>
          have absent := MapModel.get_missing searched
          rw [found] at absent
          contradiction
        | found index =>
          obtain ⟨valid, equal⟩ := MapModel.find_equal_key searched
          have output : index < supply.length := rows.length_eq ▸ valid
          have atRow := (rows.get valid output).1
          simp only [List.get_eq_getElem] at atRow
          have same := (ValueOrder.compareValues_eq_iff _ _).mp (Except.ok.inj equal)
          rw [show account.positions[index].1.value = key.value from same, canonicalKey] at atRow
          exact False.elim (List.find?_eq_none.mp selected supply[index] (List.getElem_mem output)
            (by simp [← Except.ok.inj atRow]))
    | some row =>
      have marketEq : row.1 = market := by simpa using List.find?_some selected
      obtain ⟨index, valid, rfl⟩ := List.mem_iff_getElem.mp (List.mem_of_find?_eq_some selected)
      have input : index < account.positions.length := rows.length_eq.symm ▸ valid
      obtain ⟨decodedKey, decodedRow⟩ := rows.get input valid
      simp only [List.get_eq_getElem] at decodedKey decodedRow
      rw [show supply[index].1 = market from marketEq] at decodedKey
      have same := risk_key_of_canonical_addresses canonical decodedKey
      rw [lookup index input same, read] at decodedRow
      exact congrArg some (Except.ok.inj decodedRow).symm
  · contradiction

/-- The SDK's missing-key result also means the extracted map has no row. -/
theorem decoded_account_reads_missing_supply
    {address : Nat → RuntimeVal} {addressId account typed}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (market : controller_aeneas.types.HubAssetKey)
    (missing : MapModel.get GuestMap.compareKey account.positions
      (positionKey address ⟨market.hub_id, market.asset⟩) = .error .missingValue) :
    ControllerAeneas.Proofs.mapLookup typed.supply_positions market = none := by
  classical
  unfold decodeLoadedControllerAccount at decoded
  split at decoded
  · obtain ⟨supply, supplied, decoded⟩ := exceptSucceeded decoded
    obtain ⟨_, _, decoded⟩ := exceptSucceeded decoded
    cases decoded
    have rows := risk_portfolio_rows supplied
    change (supply.find? (fun row => decide (row.1 = market))).map Prod.snd = none
    cases selected : supply.find? (fun row => decide (row.1 = market)) with
    | none => rfl
    | some row =>
      have marketEq : row.1 = market := by simpa using List.find?_some selected
      obtain ⟨index, valid, rfl⟩ := List.mem_iff_getElem.mp (List.mem_of_find?_eq_some selected)
      have input : index < account.positions.length := rows.length_eq.symm ▸ valid
      have decodedKey := (rows.get input valid).1
      simp only [List.get_eq_getElem] at decodedKey
      rw [marketEq] at decodedKey
      have same := risk_key_of_canonical_addresses canonical decodedKey
      have atRow := MapModel.get_by_ordered_pos ordered input
        (fun row => by simp [GuestMap.compareKey])
        (fun a b increasing => by
          simp only [GuestMap.compareKey, Except.ok.injEq] at increasing ⊢
          rw [← ValueOrder.compareValues_swap, increasing]
          rfl)
      have found : MapModel.get GuestMap.compareKey account.positions
          (positionKey address ⟨market.hub_id, market.asset⟩) = .ok account.positions[index].2 := by
        simpa only [MapModel.get, MapModel.find, GuestMap.compareKey, same] using atRow
      rw [missing] at found
      contradiction
  · contradiction

def sourceSupplyEntry (entry : Entry) : controller_aeneas.types.PoolSupplyEntry :=
  ⟨⟨⟨entry.action.position.scaled_amount⟩, entry.action.amount,
    ⟨entry.action.hub_asset.hub_id, entry.action.hub_asset.asset⟩⟩⟩

/-- Feed the observed token receipt to the extracted Rust constructor. Both
the present- and absent-position paths use the shares from the decoded SDK map. -/
theorem decoded_supply_entry_uses_host_shares
    {address : Nat → RuntimeVal} {addressId account typed}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (entry : Entry) (listing : controller_aeneas.types.AssetConfig)
    (old : oldSupplyPosition address account.positions entry.action.hub_asset =
      .ok entry.action.position.scaled_amount) :
    controller_aeneas.positions.supply_deposit.supply_entry_from_receipt typed
      (sourceSupplyEntry entry).action.hub_asset listing entry.action.amount =
        Aeneas.Std.Result.ok (sourceSupplyEntry entry) := by
  let market := (sourceSupplyEntry entry).action.hub_asset
  let key := positionKey address entry.action.hub_asset
  rw [ControllerAeneas.Proofs.SupplyDeposit.supply_entry_from_receipt_exact]
  change Aeneas.Std.Result.ok (⟨⟨⟨((ControllerAeneas.Proofs.mapLookup
    typed.supply_positions market).map (·.scaled_amount)).getD 0#i128⟩,
    entry.action.amount, market⟩⟩ : controller_aeneas.types.PoolSupplyEntry) = _
  have agrees : ((ControllerAeneas.Proofs.mapLookup typed.supply_positions market).map
      (·.scaled_amount)).getD 0#i128 = entry.action.position.scaled_amount := by
    cases read : MapModel.get GuestMap.compareKey account.positions key with
    | error err =>
      cases err <;> simp [oldSupplyPosition, lookupSupplyRaw, key, read, Except.map] at old
      have sourceRead := decoded_account_reads_missing_supply canonical ordered decoded market read
      simpa [sourceRead] using old
    | ok row =>
      cases scanned : decodeSupplyRaw row.value with
      | error error => simp [oldSupplyPosition, lookupSupplyRaw, key, read, scanned, Except.map] at old
      | ok raw =>
        have sourceRead := decoded_account_reads_held_supply canonical roundTrip ordered decoded market read scanned
        simpa [oldSupplyPosition, lookupSupplyRaw, key, read, scanned, Except.map, sourceRead] using old
  rw [agrees]
  rfl

/-- Every Host-funded Pool entry in the measured batch is the exact extracted
Controller constructor applied to that entry's observed amount, in the same
entry order. The listing parameters do not affect the old scaled shares. -/
theorem measured_supply_batch_uses_source_constructor
    {address : Nat → RuntimeVal} {addressId account typed tokenAt check caller pool before deposits entries after}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (funded : MeasuredSupplyBatch address tokenAt check caller pool account.positions
      before deposits entries after)
    (listing : controller_aeneas.types.HubAssetKey → controller_aeneas.types.AssetConfig) :
    entries.mapM (fun entry => let market := (sourceSupplyEntry entry).action.hub_asset
      controller_aeneas.positions.supply_deposit.supply_entry_from_receipt typed market
        (listing market) entry.action.amount) =
        Aeneas.Std.Result.ok (entries.map sourceSupplyEntry) := by
  have observed := measured_supply_reads_old_positions funded
  clear funded
  induction entries with
  | nil => rfl
  | cons entry rest ih =>
    have head := decoded_supply_entry_uses_host_shares canonical roundTrip ordered decoded entry
      (listing (sourceSupplyEntry entry).action.hub_asset) (observed entry (by simp))
    have tail := ih (fun row mem => observed row (List.mem_cons_of_mem _ mem))
    simp [List.mapM_cons, head, tail, Bind.bind, Pure.pure]

/-- Canonical address decoding preserves the unique market keys of the
ordered SDK position map. -/
theorem decoded_account_has_unique_supply_markets
    {address : Nat → RuntimeVal} {addressId account typed}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed) :
    ((typed.supply_positions : List _).map Prod.fst).Nodup := by
  unfold decodeLoadedControllerAccount at decoded
  split at decoded
  · obtain ⟨supply, supplied, decoded⟩ := exceptSucceeded decoded
    obtain ⟨_, _, decoded⟩ := exceptSucceeded decoded
    cases decoded
    change (supply.map Prod.fst).Nodup
    have preserve {rows output} (decodedRows : List.Forall₂
        (fun (row : GuestObjects.VectorEntry × GuestObjects.VectorEntry)
            (item : controller_aeneas.types.HubAssetKey × controller_aeneas.types.AccountPositionRaw) =>
          decodeRiskKey addressId row.1.value = .ok item.1 ∧ decodeSupplyRaw row.2.value = .ok item.2) rows output)
        (order : GuestMap.Ordered rows) : (output.map Prod.fst).Nodup := by
      induction decodedRows with
      | nil => simp
      | @cons raw typed rawTail typedTail head tail ih =>
        have sorted := List.pairwise_cons.mp order
        apply List.nodup_cons.mpr
        refine ⟨?_, ih sorted.2⟩
        intro duplicate
        obtain ⟨row, member, same⟩ := List.mem_map.mp duplicate
        obtain ⟨index, valid, rfl⟩ := List.mem_iff_getElem.mp member
        have input : index < rawTail.length := tail.length_eq.symm ▸ valid
        have rawMember := List.getElem_mem (l := rawTail) input
        have laterKey := (tail.get input valid).1
        rw [List.get_eq_getElem, List.get_eq_getElem, same] at laterKey
        have equal := (risk_key_of_canonical_addresses canonical head.1).trans
          (risk_key_of_canonical_addresses canonical laterKey).symm
        have less := sorted.1 _ rawMember
        simp [MapModel.KeyLt, GuestMap.compareKey, equal] at less
    exact preserve (risk_portfolio_rows supplied) ordered
  · contradiction

private theorem decoded_account_portfolios {addressId account typed}
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed) :
    riskPortfolio addressId decodeSupplyRaw account.positions = .ok typed.supply_positions ∧
      riskPortfolio addressId decodeRiskDebt account.debts = .ok typed.borrow_positions := by
  unfold decodeLoadedControllerAccount at decoded
  split at decoded
  · obtain ⟨_, supply, decoded⟩ := exceptSucceeded decoded
    obtain ⟨_, debt, decoded⟩ := exceptSucceeded decoded
    cases decoded
    exact ⟨supply, debt⟩
  · contradiction

open Classical in
/-- Decoding preserves the ordered supply keys and the market selected by
each successful SDK map membership lookup. -/
theorem decoded_supply_slots_match_map
    {address : Nat → RuntimeVal} {addressId account typed}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed) :
    (account.positions.map fun row => row.1.value) =
      (typed.supply_positions : List _).map
        (fun row => (positionKey address ⟨row.1.hub_id, row.1.asset⟩).value) ∧
      (∀ market ∈ (typed.supply_positions : List _).map Prod.fst,
        addressId (address market.asset) = some market.asset) ∧
      ∀ market : controller_aeneas.types.HubAssetKey, ∀ {present : Bool},
        addressId (address market.asset) = some market.asset →
        MapModel.has GuestMap.compareKey account.positions
          (positionKey address ⟨market.hub_id, market.asset⟩) = .ok present →
        present = decide (market ∈ (typed.supply_positions : List _).map Prod.fst) := by
  have rows := risk_portfolio_rows (decoded_account_portfolios decoded).1
  have keys {input : GuestMap.Entries}
      {output : List (controller_aeneas.types.HubAssetKey × controller_aeneas.types.AccountPositionRaw)}
      (pairs : List.Forall₂ (fun raw typed =>
        decodeRiskKey addressId raw.1.value = .ok typed.1 ∧ decodeSupplyRaw raw.2.value = .ok typed.2) input output) :
      (input.map fun row => row.1.value) = output.map
        (fun row => (positionKey address ⟨row.1.hub_id, row.1.asset⟩).value) := by
    induction pairs with
    | nil => rfl
    | cons first later ih =>
      simp [risk_key_of_canonical_addresses canonical first.1, ih]
  refine ⟨keys rows, ?_, ?_⟩
  · intro market member
    obtain ⟨row, inRows, rfl⟩ := List.mem_map.mp member
    obtain ⟨index, output, rfl⟩ := List.mem_iff_getElem.mp inRows
    have input : index < account.positions.length := rows.length_eq.symm ▸ output
    exact (risk_key_codec canonical (rows.get input output).1).2
  intro market present roundTrip found
  let key := positionKey address ⟨market.hub_id, market.asset⟩
  have decodedKey : decodeRiskKey addressId key.value = .ok market := by
    cases market
    simp [key, positionKey, decodeRiskKey, roundTrip, Pure.pure, Except.pure]
  have reverse a b (less : GuestMap.compareKey a b = .ok .lt) : GuestMap.compareKey b a = .ok .gt := by
    simp only [GuestMap.compareKey, Except.ok.injEq] at less ⊢
    rw [← ValueOrder.compareValues_swap, less]
    rfl
  apply Bool.eq_iff_iff.mpr
  rw [decide_eq_true_eq]
  constructor
  · intro returnedTrue
    subst present
    change MapModel.has GuestMap.compareKey account.positions key = .ok true at found
    cases returned : MapModel.find GuestMap.compareKey account.positions key with
    | error err => simp [MapModel.has, returned, Except.map] at found
    | ok status =>
      cases status with
      | missing index => simp [MapModel.has, returned, Except.map] at found
      | found index =>
        obtain ⟨input, same⟩ := MapModel.find_equal_key returned
        have sameValue : account.positions[index].1.value = key.value :=
          (ValueOrder.compareValues_eq_iff _ _).mp (Except.ok.inj same)
        have output : index < (typed.supply_positions : List _).length := rows.length_eq ▸ input
        have read := (rows.get input output).1
        simp only [List.get_eq_getElem, sameValue, decodedKey, Except.ok.injEq] at read
        exact List.mem_map.mpr ⟨typed.supply_positions[index], List.getElem_mem output, read.symm⟩
  · intro member
    obtain ⟨row, inRows, same⟩ := List.mem_map.mp member
    obtain ⟨index, output, rfl⟩ := List.mem_iff_getElem.mp inRows
    have input : index < account.positions.length := rows.length_eq.symm ▸ output
    have read := (rows.get input output).1
    simp only [List.get_eq_getElem, same] at read
    have sameValue := risk_key_of_canonical_addresses canonical read
    have atKey := MapModel.find_at_key ordered input (by simp [GuestMap.compareKey]) reverse
    have atQuery : MapModel.find GuestMap.compareKey account.positions key = .ok (.found index) := by
      simpa only [MapModel.find, GuestMap.compareKey, sameValue, key] using atKey
    exact Except.ok.inj (found.symm.trans (MapModel.has_found atQuery))

private def SupplyPositionDecodes (addressId : RuntimeVal → Option Nat)
    (row : GuestObjects.VectorEntry × GuestObjects.VectorEntry) : Prop :=
  ∃ (market : controller_aeneas.types.HubAssetKey) (raw : controller_aeneas.types.AccountPositionRaw),
    decodeRiskKey addressId row.1.value = .ok market ∧ decodeSupplyRaw row.2.value = .ok raw

private theorem risk_supply_portfolio_of_decodable_rows {addressId rows}
    (decodable : ∀ row ∈ rows, SupplyPositionDecodes addressId row) :
    ∃ portfolio, riskPortfolio addressId decodeSupplyRaw rows = .ok portfolio := by
  induction rows with
  | nil => exact ⟨[], rfl⟩
  | cons row rest ih =>
    obtain ⟨market, raw, readKey, readValue⟩ := decodable row (List.mem_cons_self ..)
    obtain ⟨tail, readsTail⟩ := ih (fun row member => decodable row (List.mem_cons_of_mem _ member))
    refine ⟨(market, raw) :: tail, ?_⟩
    unfold riskPortfolio at readsTail ⊢
    simp [Bind.bind, Except.bind, Pure.pure, Except.pure] at readsTail
    rw [List.mapM_cons]
    simp [readKey, readValue, readsTail, Bind.bind, Except.bind, Pure.pure, Except.pure]

private theorem merged_supply_portfolio_decodes
    {address addressId market risk rows next before}
    (roundTrip : addressId (address market.asset) = some market.asset)
    (decoded : riskPortfolio addressId decodeSupplyRaw rows = .ok before)
    (merged : mergeSupplyPosition address market risk rows = .ok next) :
    ∃ portfolio, riskPortfolio addressId decodeSupplyRaw next = .ok portfolio := by
  have pairs := risk_portfolio_rows decoded
  have oldRows : ∀ row ∈ rows, SupplyPositionDecodes addressId row := by
    intro row included
    obtain ⟨index, valid, rfl⟩ := List.mem_iff_getElem.mp included
    have out : index < before.length := pairs.length_eq ▸ valid
    exact ⟨before[index].1, before[index].2, pairs.get valid out⟩
  apply risk_supply_portfolio_of_decodable_rows
  let key := positionKey address market
  by_cases zero : risk.scaled_amount = 0#i128
  · simp only [mergeSupplyPosition, supply_position_row_exact, ite_eq_left zero, Result.match.ok] at merged
    change (do
      if ← MapModel.has GuestMap.compareKey rows key then MapModel.del GuestMap.compareKey rows key
      else pure rows) = .ok next at merged
    cases found : MapModel.find GuestMap.compareKey rows key with
    | error err => simp [MapModel.has, found, Except.map, Bind.bind, Except.bind] at merged
    | ok result =>
      cases result with
      | missing index =>
        have same : rows = next := by
          simpa [MapModel.has, found, Except.map, Bind.bind, Except.bind, Pure.pure, Except.pure] using merged
        exact same ▸ oldRows
      | found index =>
        have removed : MapModel.del GuestMap.compareKey rows key = .ok next := by
          simpa only [MapModel.has, found, Except.map, Bind.bind, Except.bind, ↓reduceIte] using merged
        obtain ⟨_, rfl, _, _⟩ := MapModel.del_removes found removed
        exact fun row member => oldRows row (List.mem_of_mem_eraseIdx member)
  · have encoded := supply_position_row_exact risk
    simp only [zero, ↓reduceIte] at encoded
    let raw : controller_aeneas.types.AccountPositionRaw := {
      scaled_amount := risk.scaled_amount
      liquidation_threshold := IScalar.hcast .U32 risk.liquidation_threshold
      liquidation_bonus := IScalar.hcast .U32 risk.liquidation_bonus
      loan_to_value := IScalar.hcast .U32 risk.loan_to_value
      liquidation_fees := IScalar.hcast .U32 risk.liquidation_fees }
    let value : GuestObjects.VectorEntry := ⟨supplyPositionVal raw, none⟩
    have inserted : MapModel.put GuestMap.compareKey rows key value = .ok next := by
      simpa only [mergeSupplyPosition, encoded, Result.match.ok] using merged
    have newRow : SupplyPositionDecodes addressId (key, value) := by
      refine ⟨⟨market.hub_id, market.asset⟩, raw, ?_, ?_⟩
      · simp [key, positionKey, decodeRiskKey, roundTrip, Pure.pure, Except.pure]
      · simp [value, supplyPositionVal, decodeSupplyRaw]
    have splice (left right : Nat) :
        ∀ row ∈ rows.take left ++ (key, value) :: rows.drop right, SupplyPositionDecodes addressId row := by
      intro row member
      rcases List.mem_append.mp member with before | during
      · exact oldRows row (List.mem_of_mem_take before)
      · rcases List.mem_cons.mp during with same | after
        · exact same.symm ▸ newRow
        · exact oldRows row (List.mem_of_mem_drop after)
    cases found : MapModel.find GuestMap.compareKey rows key with
    | error err => simp [MapModel.put, found, Bind.bind, Except.bind] at inserted
    | ok result =>
      cases result with
      | missing index =>
        obtain ⟨_, rfl, _, _⟩ := MapModel.put_inserts found inserted
        exact splice index index
      | found index =>
        obtain ⟨valid, rfl, _⟩ := MapModel.put_replaces found inserted
        rw [List.set_eq_take_append_cons_drop, ite_eq_left valid]
        exact splice index (index + 1)

/-- Every successful insert, replacement or removal of a Supply row
keeps the account decodable and retains its typed owner, spoke and debt map. -/
theorem merged_supply_account_decodes
    {address addressId account typed market risk next}
    (roundTrip : addressId (address market.asset) = some market.asset)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (merged : mergeSupplyPosition address market risk account.positions = .ok next) :
    ∃ portfolio,
      decodeLoadedControllerAccount addressId { account with positions := next } =
        .ok { typed with supply_positions := portfolio } := by
  obtain ⟨portfolio, updated⟩ := merged_supply_portfolio_decodes roundTrip
    (decoded_account_portfolios decoded).1 merged
  unfold decodeLoadedControllerAccount at decoded
  split at decoded
  · rename_i _ owner ownerRead
    obtain ⟨_, _, decoded⟩ := exceptSucceeded decoded
    obtain ⟨_, debtRead, decoded⟩ := exceptSucceeded decoded
    cases decoded
    refine ⟨portfolio, ?_⟩
    simp [decodeLoadedControllerAccount, ownerRead, updated, debtRead, Bind.bind, Except.bind, Pure.pure, Except.pure]
  · contradiction

private abbrev SupplyRiskRow := controller_aeneas.types.HubAssetKey ×
  controller_aeneas.types.AccountPositionRaw

private def supplyRiskRowOr (addressId : RuntimeVal → Option Nat) (fallback : SupplyRiskRow)
    (entry : GuestObjects.VectorEntry × GuestObjects.VectorEntry) : SupplyRiskRow :=
  let decoded : Except Trap SupplyRiskRow := do
    let key ← decodeRiskKey addressId entry.1.value
    let position ← decodeSupplyRaw entry.2.value
    return (key, position)
  decoded.toOption.getD fallback

private theorem decoded_supply_map {addressId rows supply}
    (decoded : riskPortfolio addressId decodeSupplyRaw rows = .ok supply)
    (fallback : SupplyRiskRow) :
    rows.map (supplyRiskRowOr addressId fallback) = supply := by
  have linked := risk_portfolio_rows decoded
  clear decoded
  induction linked with
  | nil => rfl
  | cons head _ tail =>
    simp [supplyRiskRowOr, head.1, head.2, Bind.bind, Except.bind, Pure.pure, Except.pure,
      Except.toOption, tail]

open Classical in
private theorem replace_unique_market {rows : List SupplyRiskRow} {market index row}
    (distinct : (rows.map Prod.fst).Nodup) (valid : index < rows.length)
    (key : rows[index].1 = market) :
    rows.set index (market, row) =
      rows.map (fun entry => if entry.1 = market then (market, row) else entry) := by
  classical
  apply List.ext_getElem (by simp)
  intro other first second
  have within : other < rows.length := by simpa using second
  rw [List.getElem_set, List.getElem_map]
  by_cases same : index = other
  · subst other
    simp [key]
  · have different : rows[other].1 ≠ market := by
      intro atMarket
      apply same
      apply (distinct.getElem_inj_iff (hi := by simpa using valid)
        (hj := by simpa using within)).mp
      simpa only [List.getElem_map] using key.trans atMarket.symm
    simp [same, different]

/-- A successful SDK put and decode produce the same hypothetical account
rows as the extracted Map.set. Replacement preserves the decoded order.
On insertion the SDK chooses a sorted slot and Map.set appends the row. -/
theorem decoded_supply_put_permuted
    {address addressId account typed market row inserted supply}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : addressId (address market.asset) = some market.asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (updated : MapModel.put GuestMap.compareKey account.positions (positionKey address market)
      ⟨supplyPositionVal row, none⟩ = .ok inserted)
    (supplied : riskPortfolio addressId decodeSupplyRaw inserted = .ok supply) :
    ∃ hypothetical,
      aeneas_soroban_shim.Map.set typed.supply_positions ⟨market.hub_id, market.asset⟩ row =
        Result.ok hypothetical ∧ List.Perm supply hypothetical := by
  classical
  let key : controller_aeneas.types.HubAssetKey := ⟨market.hub_id, market.asset⟩
  let rawKey := positionKey address market
  let rawValue : GuestObjects.VectorEntry := ⟨supplyPositionVal row, none⟩
  let project := supplyRiskRowOr addressId (key, row)
  have readKey : decodeRiskKey addressId rawKey.value = .ok key := by
    simp [rawKey, key, positionKey, decodeRiskKey, roundTrip, Pure.pure, Except.pure]
  have readValue : decodeSupplyRaw rawValue.value = .ok row := by
    simp [rawValue, supplyPositionVal, decodeSupplyRaw]
  have projected : project (rawKey, rawValue) = (key, row) := by
    simp [project, supplyRiskRowOr, readKey, readValue, Bind.bind, Except.bind, Pure.pure, Except.pure,
      Except.toOption]
  have before : account.positions.map project = typed.supply_positions :=
    decoded_supply_map (decoded_account_portfolios decoded).1 _
  have after : inserted.map project = supply := decoded_supply_map supplied _
  change MapModel.put GuestMap.compareKey account.positions rawKey rawValue = .ok inserted at updated
  change ∃ hypothetical, aeneas_soroban_shim.Map.set typed.supply_positions key row =
    Result.ok hypothetical ∧ List.Perm supply hypothetical
  cases search : MapModel.find GuestMap.compareKey account.positions rawKey with
  | error error => simp [MapModel.put, search, Bind.bind, Except.bind] at updated
  | ok result =>
    cases result with
    | found index =>
      obtain ⟨valid, equal⟩ := MapModel.find_equal_key search
      have within : index < typed.supply_positions.length := by
        rw [← before, List.length_map]
        exact valid
      have atIndex := ((risk_portfolio_rows (decoded_account_portfolios decoded).1).get valid within).1
      simp only [List.get_eq_getElem] at atIndex
      have same := (ValueOrder.compareValues_eq_iff _ _).mp (Except.ok.inj equal)
      rw [show account.positions[index].1.value = rawKey.value from same, readKey] at atIndex
      have ownsKey : typed.supply_positions[index].1 = key := (Except.ok.inj atIndex).symm
      have existsKey : typed.supply_positions.any (fun entry => decide (entry.1 = key)) = true :=
        List.any_eq_true.mpr ⟨typed.supply_positions[index], List.getElem_mem within, by simp [ownsKey]⟩
      obtain ⟨_, replaced, _⟩ := MapModel.put_replaces search updated
      rw [replaced, List.map_set, before, projected] at after
      have exactRows := replace_unique_market (row := row)
        (decoded_account_has_unique_supply_markets canonical ordered decoded) within ownsKey
      refine ⟨supply, ?_, List.Perm.refl _⟩
      simp only [aeneas_soroban_shim.Map.set, existsKey, ↓reduceIte]
      rw [← exactRows, after]
    | missing index =>
      have missing := decoded_account_reads_missing_supply canonical ordered decoded key
        (MapModel.get_missing search)
      have absent : typed.supply_positions.any (fun entry => decide (entry.1 = key)) = false := by
        unfold ControllerAeneas.Proofs.mapLookup at missing
        cases selected : typed.supply_positions.find? (fun entry => decide (entry.1 = key)) with
        | none => exact List.any_eq_false.mpr (List.find?_eq_none.mp selected)
        | some entry => simp [selected] at missing
      obtain ⟨_, placed, _, _⟩ := MapModel.put_inserts search updated
      rw [placed, List.map_append, List.map_cons, List.map_take, List.map_drop, before, projected] at after
      refine ⟨typed.supply_positions ++ [(key, row)], ?_, ?_⟩
      · simp only [aeneas_soroban_shim.Map.set, absent, Bool.false_eq_true, ↓reduceIte]
      · rw [← after]
        have moved := List.perm_middle (a := (key, row))
          (l₁ := typed.supply_positions.take index) (l₂ := typed.supply_positions.drop index)
        rw [List.take_append_drop] at moved
        exact moved.trans (List.perm_append_comm (l₁ := [(key, row)]))

open ControllerAeneas.Proofs ControllerAeneas.Proofs.SupplyRiskLoad in
/-- Arithmetic conditions on a reached hypothetical portfolio. -/
def SupplyRiskValuationDomain (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (loadMarkets : RiskMarketLoader) (cache : controller_aeneas.context.Context)
    (state : GuestLedger.State) (market : Key) (account : ExistingSupplyAccount)
    (typed : controller_aeneas.types.Account)
    (position : controller_aeneas.types.AccountPosition) (threshold : I128) : Prop :=
  ∀ row inserted supply loaded next,
    controller_aeneas.types.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
      { position with liquidation_threshold := threshold } = Result.ok row →
    MapModel.put GuestMap.compareKey account.positions (positionKey address market)
      ⟨supplyPositionVal row, none⟩ = .ok inserted →
    riskPortfolio addressId decodeSupplyRaw inserted = .ok supply →
    loadMarkets (portfolioKeys supply typed.borrow_positions) cache state = .ok (loaded, next) →
    (∀ entry ∈ supply, RawSupplyOK loaded entry) ∧
    (∀ entry ∈ typed.borrow_positions, RawDebtOK loaded entry) ∧
    lsum (rCeil loaded) supply < 2^127 ∧
    lsum (rDebt .Ceil loaded) typed.borrow_positions < 2^127

open ControllerAeneas.Proofs ControllerAeneas.Proofs.SupplyRiskLoad in
/-- The decoded ledger account and the observed market lookups determine
the generated threshold decision within the stated arithmetic domain.
Each valuation retains the cache produced by its own loader. -/
theorem decoded_hypothetical_supply_health_agrees
    {address addressId loadMarkets cache state market} {account : ExistingSupplyAccount}
    {typed position threshold health valued after}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : addressId (address market.asset) = some market.asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (complete : RiskMarketLoaderServes loadMarkets)
    (retains : RiskMarketLoaderRetains loadMarkets)
    (valuationDomain : SupplyRiskValuationDomain address addressId loadMarkets cache state market account typed
      position threshold)
    (ran : hypotheticalSupplyHealth address addressId loadMarkets cache state market
      account.positions account.debts position threshold = .ok (health, valued, after)) :
    ∃ sourceCache,
      controller_aeneas.risk.supply_refresh.clears_min_hf (sourceMarketReplay cache valued).env
        (sourceMarketReplay cache valued) typed
        ⟨market.hub_id, market.asset⟩ position threshold =
          Result.ok (decide (1050000000000000000 ≤ health.val), sourceCache) := by
  unfold hypotheticalSupplyHealth at ran
  obtain ⟨row, encoded, ran⟩ := exceptSucceeded ran
  obtain ⟨inserted, updated, ran⟩ := exceptSucceeded ran
  obtain ⟨supply, supplied, ran⟩ := exceptSucceeded ran
  obtain ⟨borrow, borrowed, ran⟩ := exceptSucceeded ran
  have sameDebt := Except.ok.inj (borrowed.symm.trans (decoded_account_portfolios decoded).2)
  subst borrow
  obtain ⟨⟨loaded, next⟩, reached, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨totals, refreshed⟩, valuation, finished⟩ := exceptSucceeded ran
  change Except.ok (totals.health_factor, refreshed, next) =
    .ok (health, valued, after) at finished
  simp only [Except.ok.injEq, Prod.mk.injEq] at finished
  obtain ⟨rfl, rfl, rfl⟩ := finished
  have updated := exceptUnmap updated
  obtain ⟨hypothetical, insertedSource, order⟩ :=
    decoded_supply_put_permuted canonical roundTrip ordered decoded updated supplied
  obtain ⟨supplyOK, debtOK, supplyFits, debtFits⟩ :=
    valuationDomain row inserted supply loaded next (risk_result_accepted encoded) updated supplied reached
  have keyOrder : List.Perm (portfolioKeys supply typed.borrow_positions)
      (portfolioKeys hypothetical typed.borrow_positions) :=
    (order.map Prod.fst).append_right (typed.borrow_positions.map Prod.fst)
  obtain ⟨sourceCache, sourceLoad, sameValues⟩ :=
    source_risk_market_load_agrees (loadMarkets := loadMarkets) complete retains keyOrder reached
  have served := SupplySourceMarkets.load_markets_serves sourceLoad
  have agreement := clears_min_hf_after_matching_load
    (env := (sourceMarketReplay cache loaded).env) (risk_result_accepted encoded)
    insertedSource sourceLoad served order (List.Perm.refl _) sameValues supplyOK debtOK
    supplyFits debtFits (risk_result_accepted valuation)
  exact ⟨sourceCache, by simpa only [agreement.2] using agreement.1⟩

open controller_aeneas ControllerAeneas.Proofs in
private theorem decoded_supply_position_for_refresh
    {address addressId account typed market listing old position}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (read : lookupSupplyRaw address account.positions market = .ok old)
    (converted : storedSupplyRiskPosition old listing = .ok position) :
    types.Account.get_or_create_supply_position typed ⟨market.hub_id, market.asset⟩ listing =
      Result.ok position := by
  let marketKey : types.HubAssetKey := ⟨market.hub_id, market.asset⟩
  change types.Account.get_or_create_supply_position typed marketKey listing = Result.ok position
  cases found : MapModel.get GuestMap.compareKey account.positions (positionKey address market) with
  | error err =>
    cases err <;> simp [lookupSupplyRaw, found] at read
    subst old
    have source := decoded_account_reads_missing_supply canonical ordered decoded marketKey found
    have fields := Except.ok.inj converted
    simp [types.Account.get_or_create_supply_position, SupplyPayments.clone_key, map_get_eq,
      source, core.option.Option.map, core.option.Option.unwrap_or, math.fp.Ray.ZERO, ← fields]
  | ok raw =>
    cases scanned : decodeSupplyRaw raw.value with
    | error err => simp [lookupSupplyRaw, found, scanned, Except.map] at read
    | ok row =>
      simp only [lookupSupplyRaw, found, scanned, Except.map, Except.ok.injEq] at read
      subst old
      have source := decoded_account_reads_held_supply canonical roundTrip ordered decoded marketKey found scanned
      have fields := risk_result_accepted converted
      simp [types.Account.get_or_create_supply_position, SupplyPayments.clone_key, map_get_eq,
        source, core.option.Option.map, core.option.Option.unwrap_or,
        types.Account.get_or_create_supply_position.closure.Insts.CoreOpsFunctionFnOnceTupleAccountPositionRawAccountPosition.call_once,
        fields]

open Classical controller_aeneas ControllerAeneas.Proofs in
/-- The extracted full refresh starts from the SDK's decoded position
and the latest Pool index. It returns the same complete risk record as
the Host refresh on both the skipped and evaluated health branches. -/
theorem decoded_supply_risk_refresh_agrees
    {address addressId loadMarkets cache state market account typed mutation old listing refreshedRisk valued after}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (read : lookupSupplyRaw address account.positions market = .ok old)
    (complete : RiskMarketLoaderServes loadMarkets)
    (retains : RiskMarketLoaderRetains loadMarkets)
    (valuationDomain : ∀ prior indexed,
      storedSupplyRiskPosition old listing = .ok prior →
      context.Context.put_market_index cache ⟨market.hub_id, market.asset⟩
        ⟨mutation.market_index.borrow_index, mutation.market_index.supply_index⟩ = Result.ok indexed →
      risk.position_params.favors_liquidator
        { prior with scaled_amount := mutation.position.scaled_amount } listing = Result.ok true →
      account.debts.isEmpty = false →
      SupplyRiskValuationDomain address addressId loadMarkets indexed state market account typed
        { prior with scaled_amount := mutation.position.scaled_amount } listing.liquidation_threshold)
    (ran : refreshSupplyRisk address addressId loadMarkets cache state market account.positions
      account.debts mutation old listing = .ok (refreshedRisk, valued, after)) :
    let key : types.HubAssetKey := ⟨market.hub_id, market.asset⟩
    let index : types.MarketIndexRaw := ⟨mutation.market_index.borrow_index, mutation.market_index.supply_index⟩
    ∃ prior indexed checked,
      types.Account.get_or_create_supply_position typed key listing = Result.ok prior ∧
      context.Context.put_market_index (sourceMarketReplay cache valued) key index = Result.ok indexed ∧
      risk.supply_refresh.refresh_supply_risk_params indexed.env indexed typed key
        { prior with scaled_amount := mutation.position.scaled_amount } listing .FullTuple =
          Result.ok (decide (refreshedRisk ≠ { prior with scaled_amount := mutation.position.scaled_amount }),
            checked, refreshedRisk) := by
  classical
  dsimp only
  unfold refreshSupplyRisk at ran
  obtain ⟨prior, converted, ran⟩ := exceptSucceeded ran
  obtain ⟨indexes, updated, ran⟩ := exceptSucceeded ran
  let key : types.HubAssetKey := ⟨market.hub_id, market.asset⟩
  let index : types.MarketIndexRaw := ⟨mutation.market_index.borrow_index, mutation.market_index.supply_index⟩
  let indexed : context.Context := { cache with market_indexes := indexes }
  let position : types.AccountPosition := { prior with scaled_amount := mutation.position.scaled_amount }
  have indexClones : types.MarketIndexRaw.Insts.CoreCloneClone.clone index = Result.ok index := by
    cases index
    simp [types.MarketIndexRaw.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneI128.clone]
  have setIndex : aeneas_soroban_shim.Map.set cache.market_indexes key index = Result.ok indexes :=
    risk_result_accepted updated
  have savedIndex {observed : context.Context} :
      context.Context.put_market_index (sourceMarketReplay cache observed) key index =
        Result.ok (sourceMarketReplay indexed observed) := by
    simp [context.Context.put_market_index, SupplyPayments.clone_key, indexClones, sourceMarketReplay,
      indexed, setIndex]
  have indexStored : context.Context.put_market_index cache key index = Result.ok indexed := by
    simp [context.Context.put_market_index, SupplyPayments.clone_key, indexClones, indexed, setIndex]
  obtain ⟨favors, favorable, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨permit, riskCache, riskState⟩, gate, ran⟩ := exceptSucceeded ran
  obtain ⟨refreshed, applied, finished⟩ := exceptSucceeded ran
  change Except.ok (refreshed, riskCache, riskState) = .ok (refreshedRisk, valued, after) at finished
  simp only [Except.ok.injEq, Prod.mk.injEq] at finished
  obtain ⟨rfl, rfl, rfl⟩ := finished
  let replay := sourceMarketReplay indexed riskCache
  have appliedSource :
      risk.position_params.refresh_listed_supply_params replay.env position listing permit = Result.ok refreshed :=
    (SupplyRefresh.listed_params_env_independent replay.env riskCache.env position listing permit).trans
      (risk_result_accepted applied)
  have isEmpty : typed.borrow_positions.isEmpty = account.debts.isEmpty := by
    have rows := risk_portfolio_rows (decoded_account_portfolios decoded).2
    rw [Bool.eq_iff_iff, List.isEmpty_iff_length_eq_zero, List.isEmpty_iff_length_eq_zero, rows.length_eq]
  have debtFree : types.Account.debt_free typed = Result.ok account.debts.isEmpty := by
    simp [types.Account.debt_free, aeneas_soroban_shim.Map.is_empty, isEmpty]
  have favorsSource : risk.position_params.favors_liquidator position listing = Result.ok favors :=
    risk_result_accepted favorable
  have sourceGate :
      ∃ next, (if !favors || account.debts.isEmpty then Result.ok (true, replay)
        else risk.supply_refresh.clears_min_hf replay.env replay typed key position
          listing.liquidation_threshold) = Result.ok (permit, next) := by
    by_cases skip : (!favors || account.debts.isEmpty) = true
    · simp only [skip, ↓reduceIte, Except.ok.injEq, Prod.mk.injEq] at gate
      exact ⟨replay, by simp only [skip, ↓reduceIte, ← gate.1]⟩
    · simp only [skip] at gate
      obtain ⟨⟨health, loaded, next⟩, observed, gate⟩ := exceptSucceeded gate
      obtain ⟨accepted, allowed, done⟩ := exceptSucceeded gate
      change Except.ok (accepted, loaded, next) = .ok (permit, riskCache, riskState) at done
      simp only [Except.ok.injEq, Prod.mk.injEq] at done
      obtain ⟨rfl, rfl, rfl⟩ := done
      have decision := risk_result_accepted allowed
      rw [SupplyRefresh.hypothetical_health_gate, Result.ok.injEq] at decision
      have mustFavor : favors = true := by
        cases favors with
        | true => rfl
        | false => exact (skip rfl).elim
      have debtPresent : account.debts.isEmpty = false := by
        cases eq : account.debts.isEmpty with
        | false => rfl
        | true => exact (skip (by simp [mustFavor, eq])).elim
      have domain := valuationDomain prior indexed converted indexStored
        (favorsSource.trans (congrArg Result.ok mustFavor)) debtPresent
      obtain ⟨source, sourceRan⟩ := decoded_hypothetical_supply_health_agrees canonical
        (roundTrip market.asset) ordered decoded complete retains domain observed
      exact ⟨source, by simpa only [skip, Bool.false_eq_true, ↓reduceIte, ← decision] using sourceRan⟩
  obtain ⟨checked, decided⟩ := sourceGate
  refine ⟨prior, replay, checked,
    decoded_supply_position_for_refresh canonical roundTrip ordered decoded read converted, savedIndex, ?_⟩
  rw [SupplyRefresh.refresh_execution]
  have decision :
      (do
        let favors ← risk.position_params.favors_liquidator position listing
        if favors then
          let empty ← types.Account.debt_free typed
          if empty then Result.ok (true, replay)
          else risk.supply_refresh.clears_min_hf replay.env replay typed key position listing.liquidation_threshold
        else Result.ok (true, replay)) = Result.ok (permit, checked) := by
    cases favors with
    | false =>
      simpa only [favorsSource, bind_ok, Bool.false_eq_true, Bool.not_false, Bool.true_or, ↓reduceIte]
        using decided
    | true =>
      simp only [favorsSource, debtFree, bind_ok, ↓reduceIte]
      simpa only [Bool.not_true, Bool.false_or] using decided
  change Aeneas.Std.bind _ _ = _
  rw [decision]
  simp only [bind_ok, SupplyRefresh.account_position_ne_exact]
  change (Aeneas.Std.bind (risk.position_params.refresh_listed_supply_params replay.env position listing permit)
    fun result => Result.ok (decide (result ≠ position), checked, result)) =
      Result.ok (decide (refreshed ≠ position), checked, refreshed)
  rw [appliedSource, bind_ok]

open Classical controller_aeneas ControllerAeneas.Proofs in
/-- The extracted read, index update, full refresh and map write for one
nonzero merged position. -/
def SupplySourceRiskRow (account : types.Account) (market : Key) (mutation : Mutation)
    (listing : types.AssetConfig) (before observed : context.Context)
    (refreshed : types.AccountPosition) (row : types.AccountPositionRaw) : Prop :=
  let key : types.HubAssetKey := ⟨market.hub_id, market.asset⟩
  let index : types.MarketIndexRaw := ⟨mutation.market_index.borrow_index, mutation.market_index.supply_index⟩
  ∃ prior indexed checked updated,
    types.Account.get_or_create_supply_position account key listing = Result.ok prior ∧
    context.Context.put_market_index (sourceMarketReplay before observed) key index = Result.ok indexed ∧
    risk.supply_refresh.refresh_supply_risk_params indexed.env indexed account key
      { prior with scaled_amount := mutation.position.scaled_amount } listing .FullTuple =
        Result.ok (decide (refreshed ≠ { prior with scaled_amount := mutation.position.scaled_amount }),
          checked, refreshed) ∧
    supply_position.update_or_remove_supply_position account key refreshed = Result.ok updated ∧
    mapLookup updated.supply_positions key = some row

open controller_aeneas in
/-- Bounds for the particular listing and old position read by the reached
merge. A leg that skips the health gate has no valuation obligation. -/
def SupplyMergeValuationDomain (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (loadMarkets : RiskMarketLoader)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (before : SupplyMerge)
    (leg : Entry × Mutation) (account : ExistingSupplyAccount) (typed : types.Account) : Prop :=
  let market := leg.1.action.hub_asset
  let mutation := leg.2
  ∀ listing cap old prior indexed,
    admittedSupplyListing ctx address admitted writeback.spoke market = .ok (listing, cap) →
    lookupSupplyRaw address account.positions market = .ok old →
    storedSupplyRiskPosition old listing = .ok prior →
    context.Context.put_market_index before.riskCache ⟨market.hub_id, market.asset⟩
      ⟨mutation.market_index.borrow_index, mutation.market_index.supply_index⟩ = Result.ok indexed →
    risk.position_params.favors_liquidator
      { prior with scaled_amount := mutation.position.scaled_amount } listing = Result.ok true →
    account.debts.isEmpty = false →
    SupplyRiskValuationDomain address addressId loadMarkets indexed before.state market account typed
      { prior with scaled_amount := mutation.position.scaled_amount } listing.liquidation_threshold

open Classical controller_aeneas ControllerAeneas.Proofs in
/-- The successful modeled merge buffers the exact source-refreshed position
for the event and writes its full encoded row to the SDK position map. -/
theorem supply_merge_records_source_risk_row
    {ctx address addressId loadMarkets admitted writeback before leg after account typed}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (positions : account.positions = before.positions)
    (debts : account.debts = writeback.debts)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (complete : RiskMarketLoaderServes loadMarkets)
    (retains : RiskMarketLoaderRetains loadMarkets)
    (valuationDomain : SupplyMergeValuationDomain ctx address addressId loadMarkets admitted writeback
      before leg account typed)
    (step : SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg after)
    (nonzero : leg.2.position.scaled_amount ≠ 0#i128) :
    ∃ listing refreshed row,
      admittedSupplyListing ctx address admitted writeback.spoke leg.1.action.hub_asset =
        .ok listing ∧
      SupplySourceRiskRow typed leg.1.action.hub_asset leg.2 listing.1 before.riskCache after.riskCache
        refreshed row ∧
      MapModel.get GuestMap.compareKey after.positions (positionKey address leg.1.action.hub_asset) =
        .ok ⟨supplyPositionVal row, none⟩ ∧
      row.scaled_amount = leg.2.position.scaled_amount ∧
      after.events = ⟨leg.2, refreshed⟩ :: before.events := by
  classical
  obtain ⟨old, listing, cap, refreshed, riskState, _, _, _, _, read, listed, ran, _, _, _, _,
    hostWrite, shares, event, _⟩ := step
  have readAccount : lookupSupplyRaw address account.positions leg.1.action.hub_asset = .ok old := by
    rwa [positions]
  have ranAccount : refreshSupplyRisk address addressId loadMarkets before.riskCache before.state
      leg.1.action.hub_asset account.positions account.debts leg.2 old listing =
        .ok (refreshed, after.riskCache, riskState) := by
    rwa [positions, debts]
  obtain ⟨prior, indexed, checked, oldRead, indexRead, sourceRefresh⟩ :=
    decoded_supply_risk_refresh_agrees canonical roundTrip ordered decoded readAccount complete retains
      (fun prior indexed converted stored favors debt =>
        valuationDomain listing cap old prior indexed listed readAccount converted stored favors debt) ranAccount
  let key : types.HubAssetKey := ⟨leg.1.action.hub_asset.hub_id, leg.1.action.hub_asset.asset⟩
  have nonzeroRisk : refreshed.scaled_amount ≠ 0#i128 := by simpa [shares] using nonzero
  have wrote : ∃ updated,
      supply_position.update_or_remove_supply_position typed key refreshed = Result.ok updated := by
    rw [update_or_remove_supply_position_exact, supply_position_row_exact]
    simp only [nonzeroRisk, ↓reduceIte, bind_ok]
    unfold aeneas_soroban_shim.Map.set
    split <;> simp only [bind_ok] <;> exact ⟨_, rfl⟩
  obtain ⟨updated, sourceWrite⟩ := wrote
  obtain ⟨row, rowShares, sourceRow, hostRow⟩ :=
    supply_position_map_matches_extracted_update nonzeroRisk sourceWrite hostWrite
  exact ⟨(listing, cap), refreshed, row, listed,
    ⟨prior, indexed, checked, updated, oldRead, indexRead, sourceRefresh, sourceWrite, sourceRow⟩,
    hostRow, rowShares.trans shares, event⟩

/-- Later legs at different markets preserve a merged row. The same risk
record stays buffered for event publication, and the final durable position
map contains the serialized row. -/
theorem supply_writeback_preserves_merged_row
    {ctx address addressId loadMarkets admitted writeback middle pending legs market mutation risk row store}
    (ordered : GuestMap.Ordered middle.positions)
    (tail : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback middle legs pending)
    (distinct : ∀ leg ∈ legs,
      (positionKey address leg.1.action.hub_asset).value ≠ (positionKey address market).value)
    (visible : MapModel.get GuestMap.compareKey middle.positions (positionKey address market) =
      .ok ⟨supplyPositionVal row, none⟩)
    (event : (⟨mutation, risk⟩ : SupplyEventLeg) ∈ middle.events)
    (persisted : persistSupplyRows ctx address (GuestLedger.commitStorageFrame pending.state.store)
      writeback.accountId writeback.spoke (pending.usage.map Prod.snd) pending.positions = .ok store) :
    ∃ values,
      Storage.valueAt store (ctx.storage.slot .persistent (supplyPositionsKey writeback.accountId)) =
        some (.map values) ∧
      ((positionKey address market).value, supplyPositionVal row) ∈ values ∧
      (⟨mutation, risk⟩ : SupplyEventLeg) ∈ pending.events.reverse := by
  have preserved :
      MapModel.get GuestMap.compareKey pending.positions (positionKey address market) =
        .ok ⟨supplyPositionVal row, none⟩ ∧ (⟨mutation, risk⟩ : SupplyEventLeg) ∈ pending.events := by
    clear persisted
    induction tail with
    | nil => exact ⟨visible, event⟩
    | cons step _ ih =>
      obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, wrote, _, buffered, _⟩ := step
      have frame := merge_supply_position_frame ordered (distinct _ (List.mem_cons_self ..)) wrote
      exact ih frame.1 (fun leg member => distinct leg (List.mem_cons_of_mem _ member))
        (frame.2.trans visible) (by rw [buffered]; exact List.mem_cons_of_mem _ event)
  let key := positionKey address market
  have found :
      ∃ offset, MapModel.find GuestMap.compareKey pending.positions key = .ok (.found offset) := by
    have looked : MapModel.get GuestMap.compareKey pending.positions key =
        .ok ⟨supplyPositionVal row, none⟩ := preserved.1
    cases searched : MapModel.find GuestMap.compareKey pending.positions key with
    | error err => simp [MapModel.get, searched, Bind.bind, Except.bind] at looked
    | ok result =>
      cases result with
      | missing offset =>
        rw [MapModel.get_missing searched] at looked
        contradiction
      | found offset => exact ⟨offset, rfl⟩
  obtain ⟨offset, searched⟩ := found
  obtain ⟨valid, equal⟩ := MapModel.find_equal_key searched
  obtain ⟨_, looked⟩ := MapModel.get_found searched
  have stored := Except.ok.inj (looked.symm.trans preserved.1)
  have sameKey := (ValueOrder.compareValues_eq_iff _ _).mp (Except.ok.inj equal)
  have nonempty : pending.positions.isEmpty = false := by
    cases rows : pending.positions with
    | nil => simp [rows] at valid
    | cons => rfl
  obtain ⟨_, _, exactMap, _⟩ := supply_rows_commit_together persisted
  refine ⟨pending.positions.map (fun (key, value) => (key.value, value.value)),
    by simpa [nonempty] using exactMap, ?_, List.mem_reverse.mpr preserved.2⟩
  exact List.mem_map.mpr ⟨pending.positions[offset], List.getElem_mem valid,
    Prod.ext sameKey (congrArg GuestObjects.VectorEntry.value stored)⟩

/-- The final publication pairs the buffered risk record with the funded
entry at its original batch offset. The emitted delta therefore uses the
same risk fields matched to the source result by the merge theorem. -/
theorem supply_batch_event_records_merged_risk
    {ctx address addressId loadMarkets admitted writeback}
    {before middle pending : SupplyMerge}
    {legs earlier entry later mutation risk} {final : GuestLedger.State}
    (buffered : middle.events = ⟨mutation, risk⟩ :: before.events)
    (offset : earlier.length = before.events.length)
    (tail : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback middle legs pending)
    (published : final.events = GuestEvents.record pending.state.events ctx.contractId supplyBatchTopics
      (supplyBatchData address writeback (earlier ++ entry :: later) pending.events.reverse)) :
    ∃ deposits,
      final.events = GuestEvents.record pending.state.events ctx.contractId supplyBatchTopics
        (positionBatchData writeback.accountId writeback.owner.value writeback.spoke writeback.mode deposits []) ∧
      deposits[earlier.length]? = some (depositDelta address entry ⟨mutation, risk⟩) := by
  have extended : ∃ suffix, pending.events.reverse = middle.events.reverse ++ suffix := by
    clear published buffered offset
    induction tail with
    | nil => exact ⟨[], by simp⟩
    | @cons _ leg _ _ _ step _ ih =>
      obtain ⟨_, _, _, refreshed, _, _, _, _, _, _, _, _, _, _, _, _, _, _, event, _⟩ := step
      obtain ⟨suffix, ran⟩ := ih
      exact ⟨⟨leg.2, refreshed⟩ :: suffix, by rw [ran, event, List.reverse_cons, List.append_assoc]; rfl⟩
  obtain ⟨suffix, recorded⟩ := extended
  have entryAt : (earlier ++ entry :: later)[earlier.length]? = some entry := by
    rw [List.getElem?_append_right (by rfl)]
    simp
  have eventAt : pending.events.reverse[earlier.length]? = some (⟨mutation, risk⟩ : SupplyEventLeg) := by
    rw [recorded, buffered, List.reverse_cons, List.append_assoc, List.getElem?_append_right]
    · simp [offset]
    · simpa only [List.length_reverse] using offset.ge
  have paired : ((earlier ++ entry :: later).zip pending.events.reverse)[earlier.length]? =
      some (entry, (⟨mutation, risk⟩ : SupplyEventLeg)) := List.getElem?_zip_eq_some.mpr ⟨entryAt, eventAt⟩
  refine ⟨_, published, ?_⟩
  rw [List.getElem?_map, paired]
  rfl

private theorem split_supply_merge_steps
    {ctx address addressId loadMarkets admitted writeback initial pending earlierLegs leg suffix}
    (steps : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback
      initial (earlierLegs ++ leg :: suffix) pending) :
    ∃ before middle,
      SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback initial earlierLegs before ∧
      SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg middle ∧
      SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback middle suffix pending := by
  induction earlierLegs generalizing initial with
  | nil =>
    cases steps with
    | cons selected rest => exact ⟨_, _, .nil, selected, rest⟩
  | cons first prior ih =>
    cases steps with
    | cons firstStep remaining =>
      obtain ⟨before, middle, prefixSteps, selected, rest⟩ := ih remaining
      exact ⟨before, middle, .cons firstStep prefixSteps, selected, rest⟩

private theorem supply_merge_step_keeps_order
    {ctx address addressId loadMarkets admitted writeback before leg after}
    (ordered : GuestMap.Ordered before.positions)
    (step : SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before leg after) :
    GuestMap.Ordered after.positions := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, wrote, _⟩ := step
  -- The frame lemma also proves order. A scalar key differs from any market key.
  exact (merge_supply_position_frame (query := ⟨.u32 0, none⟩) ordered (by simp [positionKey]) wrote).1

private theorem supply_merge_steps_keep_order
    {ctx address addressId loadMarkets admitted writeback before legs after}
    (ordered : GuestMap.Ordered before.positions)
    (steps : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before legs after) :
    GuestMap.Ordered after.positions := by
  induction steps with
  | nil => exact ordered
  | cons step _ ih => exact ih (supply_merge_step_keeps_order ordered step)

def supplyWritebackAccount (writeback : SupplyWriteback) : ExistingSupplyAccount :=
  ⟨writeback.owner, writeback.spoke, writeback.mode, writeback.positions, writeback.debts⟩

private def supplyMergeAccount (writeback : SupplyWriteback) (before : SupplyMerge) : ExistingSupplyAccount :=
  { supplyWritebackAccount writeback with positions := before.positions }

/-- The resolved account can be decoded at batch entry. -/
def SupplyWritebackAccountDecodes (addressId : RuntimeVal → Option Nat) (writeback : SupplyWriteback) : Prop :=
  ∃ typed, decodeLoadedControllerAccount addressId (supplyWritebackAccount writeback) = .ok typed

/-- A successful merge prefix retains the decoded account's identity and
debt rows. Only its decoded supply portfolio changes. -/
theorem supply_merge_steps_preserve_account_decode
    {ctx address addressId loadMarkets admitted writeback before legs after typed}
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (decoded : decodeLoadedControllerAccount addressId (supplyMergeAccount writeback before) = .ok typed)
    (steps : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before legs after) :
    ∃ portfolio,
      decodeLoadedControllerAccount addressId (supplyMergeAccount writeback after) =
        .ok { typed with supply_positions := portfolio } := by
  induction steps generalizing typed with
  | nil => exact ⟨typed.supply_positions, decoded⟩
  | @cons _ leg _ _ _ step _ ih =>
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, wrote, _⟩ := step
    obtain ⟨middlePortfolio, reached⟩ := merged_supply_account_decodes
      (roundTrip leg.1.action.hub_asset.asset) decoded wrote
    obtain ⟨portfolio, afterRead⟩ := ih (typed := { typed with supply_positions := middlePortfolio }) reached
    exact ⟨portfolio, afterRead⟩

/-- The successful writeback commits the decodable result of the same
ordered batch, preserving the initial typed owner, spoke, and debt rows. -/
theorem supply_writeback_preserves_account_decode
    {ctx address addressId env admitted writeback loadMarkets initial entries mutations final typed}
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (decoded : decodeLoadedControllerAccount addressId (supplyWritebackAccount writeback) = .ok typed)
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries mutations final) :
    ∃ (pending : SupplyMerge), ∃ portfolio,
      decodeLoadedControllerAccount addressId (supplyMergeAccount writeback pending) =
        .ok { typed with supply_positions := portfolio } ∧
      Storage.valueAt (GuestLedger.commitStorageFrame final.store)
        (ctx.storage.slot .persistent (supplyPositionsKey writeback.accountId)) =
          positionMapValue pending.positions := by
  obtain ⟨pending, steps, _, _, stored, _, _⟩ := effects
  obtain ⟨portfolio, reached⟩ := supply_merge_steps_preserve_account_decode
    (before := startSupplyMerge env writeback initial) roundTrip decoded steps
  exact ⟨pending, portfolio, reached, stored⟩

/-- Valuation bounds are required only for the decoded portfolio at the
selected leg's actual merge position. -/
def SupplySelectedRiskReady (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (loadMarkets : RiskMarketLoader)
    (state : GuestLedger.State) (earlier : List Entry) (earlierMutations : List Mutation)
    (entry : Entry) (mutation : Mutation) : Prop :=
  ∀ before middle typed,
    SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback
      (startSupplyMerge env writeback state) (earlier.zip earlierMutations) before →
    SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before (entry, mutation) middle →
    decodeLoadedControllerAccount addressId (supplyMergeAccount writeback before) = .ok typed →
    SupplyMergeValuationDomain ctx address addressId loadMarkets admitted writeback before
      (entry, mutation) (supplyMergeAccount writeback before) typed

/-- A source-refreshed position accounts for the matching durable row and
the funded entry's event delta at the specified batch offset. -/
def SupplySelectedRiskSettlement (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (writeback : SupplyWriteback) (loadMarkets : RiskMarketLoader)
    (state : GuestLedger.State) (earlier later : List (Entry × Mutation)) (entry : Entry)
    (mutation : Mutation) (offset : Nat) (final : GuestLedger.State) : Prop :=
  ∃ (before middle pending : SupplyMerge), ∃ typed listing refreshed row values deposits,
    SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback
      (startSupplyMerge env writeback state) earlier before ∧
    SupplyMergeAccounting ctx address addressId loadMarkets admitted writeback before (entry, mutation) middle ∧
    SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback middle later pending ∧
    persistSupplyRows ctx address (GuestLedger.commitStorageFrame pending.state.store)
      writeback.accountId writeback.spoke (pending.usage.map Prod.snd) pending.positions =
        .ok (GuestLedger.commitStorageFrame final.store) ∧
    decodeLoadedControllerAccount addressId (supplyMergeAccount writeback before) = .ok typed ∧
    admittedSupplyListing ctx address admitted writeback.spoke entry.action.hub_asset = .ok listing ∧
    SupplySourceRiskRow typed entry.action.hub_asset mutation listing.1 before.riskCache middle.riskCache refreshed row ∧
    row.scaled_amount = mutation.position.scaled_amount ∧
    Storage.valueAt (GuestLedger.commitStorageFrame final.store)
      (ctx.storage.slot .persistent (supplyPositionsKey writeback.accountId)) = some (.map values) ∧
    ((positionKey address entry.action.hub_asset).value, supplyPositionVal row) ∈ values ∧
    final.events = GuestEvents.record pending.state.events ctx.contractId supplyBatchTopics
      (positionBatchData writeback.accountId writeback.owner.value writeback.spoke writeback.mode deposits []) ∧
    deposits[offset]? = some (depositDelta address entry ⟨mutation, refreshed⟩)

/-- For a successful finalizer and any selected nonzero leg in its distinct
funded batch, the exact source-refreshed position determines both the
committed SDK map row and the emitted delta at that leg's offset. The input
bounds apply to the reached portfolio after the preceding legs. -/
theorem finalized_supply_stores_and_emits_source_risk
    {ctx address addressId env admitted writeback loadMarkets state final
      earlier entry later earlierMutations mutation laterMutations}
    (offset : earlier.length = earlierMutations.length)
    (nonzero : mutation.position.scaled_amount ≠ 0#i128)
    (ordered : GuestMap.Ordered writeback.positions)
    (distinct : ((earlier ++ entry :: later).map
      (fun funded => (positionKey address funded.action.hub_asset).value)).Nodup)
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (complete : RiskMarketLoaderServes loadMarkets)
    (retains : RiskMarketLoaderRetains loadMarkets)
    (initialDecode : SupplyWritebackAccountDecodes addressId writeback)
    (ready : SupplySelectedRiskReady ctx address addressId env admitted writeback loadMarkets state
      earlier earlierMutations entry mutation)
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets state
      (earlier ++ entry :: later) (earlierMutations ++ mutation :: laterMutations) final) :
    SupplySelectedRiskSettlement ctx address addressId env admitted writeback loadMarkets state
      (earlier.zip earlierMutations) (later.zip laterMutations) entry mutation earlier.length final := by
  obtain ⟨pending, steps, _, persisted, _, published, _⟩ := effects
  rw [List.zip_append offset, List.zip_cons_cons] at steps
  obtain ⟨before, middle, prefixSteps, selected, following⟩ := split_supply_merge_steps steps
  have orderedBefore := supply_merge_steps_keep_order ordered prefixSteps
  have orderedMiddle := supply_merge_step_keeps_order orderedBefore selected
  obtain ⟨initialTyped, entryDecoded⟩ := initialDecode
  obtain ⟨portfolio, decoded⟩ := supply_merge_steps_preserve_account_decode
    (before := startSupplyMerge env writeback state) roundTrip entryDecoded prefixSteps
  let typed := { initialTyped with supply_positions := portfolio }
  have arithmetic := ready before middle typed prefixSteps selected decoded
  obtain ⟨listing, refreshed, row, listed, source, visible, shares, event⟩ :=
    supply_merge_records_source_risk_row canonical roundTrip rfl rfl orderedBefore decoded complete retains
      arithmetic selected nonzero
  have noOverwrite : ∀ leg ∈ later.zip laterMutations,
      (positionKey address leg.1.action.hub_asset).value ≠ (positionKey address entry.action.hub_asset).value := by
    rw [List.map_append, List.map_cons, List.nodup_iff_pairwise_ne, List.pairwise_append, List.pairwise_cons] at distinct
    intro leg member
    exact (distinct.2.1.1 _ (List.mem_map_of_mem (List.of_mem_zip member).1)).symm
  obtain ⟨values, stored, member, _⟩ := supply_writeback_preserves_merged_row orderedMiddle following
    noOverwrite visible (by rw [event]; exact List.mem_cons_self ..) persisted
  have eventOffset : earlier.length = before.events.length := by
    have counts := congrArg List.length (merged_supply_event_mutations prefixSteps)
    simpa [startSupplyMerge, List.length_zip, Nat.min_eq_left offset.le] using counts.symm
  have recorded : final.events = GuestEvents.record pending.state.events ctx.contractId supplyBatchTopics
      (supplyBatchData address writeback (earlier ++ entry :: later) pending.events.reverse) := by
    simpa using published
  obtain ⟨deposits, emitted, payload⟩ := supply_batch_event_records_merged_risk event eventOffset following recorded
  exact ⟨before, middle, pending, typed, listing, refreshed, row, values, deposits, prefixSteps, selected,
    following, persisted, decoded, listed, source, shares, stored, member, emitted, payload⟩

private def positionEntries : RuntimeVal → Except Trap GuestMap.Entries
  | .map values => do
    GuestInt256.validateDecodedValue (.map values)
    return values.map fun (key, value) => (⟨key, none⟩, ⟨value, none⟩)
  | _ => .error .typeMismatch

private theorem position_entries_are_ordered {value positions}
    (ran : positionEntries value = .ok positions) : GuestMap.Ordered positions := by
  unfold positionEntries at ran
  split at ran
  · rename_i values
    obtain ⟨_, valid, done⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
    subst positions
    unfold GuestMap.Ordered
    rw [List.pairwise_map]
    exact MapModel.adjacent_sorted_pairwise (fun a b c first second => by
      exact congrArg Except.ok (ValueOrder.compareValues_lt_trans a b c
        (Except.ok.inj first) (Except.ok.inj second))) _
      (GuestInt256.admitted_map_keys_ordered values valid)
  · contradiction

/-- A stored position map passes Host value conversion before the SDK
renews the ledger entry. A missing row produces an empty map. -/
private def readAccountPositionEntries (ctx : GuestLedger.Context) (before : GuestLedger.Store)
    (key : RuntimeVal) : Except Trap (GuestMap.Entries × GuestLedger.Store) := do
  match Storage.getContractData ctx.storage before .persistent key with
  | .error .missingValue => return ([], before)
  | .error error => throw (GuestStorage.errorTrap error)
  | .ok value =>
    let entries ← positionEntries value
    let next ← (Storage.extendContractDataTtl ctx.storage before ctx.time .persistent key
      518400 2073600).mapError GuestStorage.errorTrap
    return (entries, next)

private theorem read_account_position_entries_effects {ctx before key positions after}
    (ran : readAccountPositionEntries ctx before key = .ok (positions, after)) :
    GuestMap.Ordered positions ∧
      ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold readAccountPositionEntries at ran
  split at ran
  · cases ran
    exact ⟨List.Pairwise.nil, fun _ => rfl⟩
  · contradiction
  · obtain ⟨_, decoded, ran⟩ := exceptSucceeded ran
    obtain ⟨_, renewed, done⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.1, ← done.2]
    exact ⟨position_entries_are_ordered decoded,
      Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ (exceptUnmap renewed)⟩

private def clearPositionReferences (rows : GuestMap.Entries) : GuestMap.Entries :=
  (rows.map fun row => (row.1.value, row.2.value)).map
    fun (key, value) => (⟨key, none⟩, ⟨value, none⟩)

private theorem risk_portfolio_after_clearing_references
    (addressId : RuntimeVal → Option Nat) (decode : RuntimeVal → Except Trap α) (rows : GuestMap.Entries) :
    riskPortfolio addressId decode (clearPositionReferences rows) = riskPortfolio addressId decode rows := by
  unfold riskPortfolio clearPositionReferences
  induction rows with
  | nil => rfl
  | cons row rest ih =>
    cases row
    simp only [List.map_cons, List.mapM_cons, ih]

private theorem reread_account_position_entries_exact {ctx before key rows positions after}
    (stored : Storage.valueAt before (ctx.storage.slot .persistent key) = positionMapValue rows)
    (read : readAccountPositionEntries ctx before key = .ok (positions, after)) :
    positions = clearPositionReferences rows := by
  have access : Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readOnly = .ok () ∨
      Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readOnly = .error .exceededLimit := by
    unfold Storage.enforce
    split
    · exact Or.inl rfl
    · exact Or.inr rfl
  unfold readAccountPositionEntries at read
  rw [Storage.get_contract_data_spec, stored] at read
  rcases access with allowed | denied
  · rw [allowed] at read
    cases rows with
    | nil =>
      change Except.ok ([], before) = .ok (positions, after) at read
      cases read
      rfl
    | cons row rest =>
      simp only [positionMapValue, List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte] at read
      obtain ⟨_, decoded, read⟩ := exceptSucceeded read
      obtain ⟨_, _, finished⟩ := exceptSucceeded read
      unfold positionEntries at decoded
      obtain ⟨_, _, decoded⟩ := exceptSucceeded decoded
      have same := congrArg Prod.fst (Except.ok.inj finished)
      exact same.symm.trans (Except.ok.inj decoded).symm
  · rw [denied] at read
    contradiction

def supplyMetaFieldsValid (modeField : ByteArray) (mode : BitVec 32)
    (spokeField : ByteArray) : Bool :=
  modeField == "mode".toUTF8 && spokeField == "spoke_id".toUTF8 && mode.toNat ≤ 3

def supplyAccountMetaValid : RuntimeVal → Bool
  | .map [(.symbol modeField, .u32 mode), (.symbol spokeField, .u32 _)] =>
    supplyMetaFieldsValid modeField mode spokeField
  | _ => false

/-- SDK decoding selects whether a present row reaches its TTL import. -/
private def readCheckedSupplyPersistent (controller : GuestLedger.Context) (store : GuestLedger.Store)
    (key : RuntimeVal) (valid : RuntimeVal → Bool) (extendTo : UInt32) :
    Except Trap (Option RuntimeVal × GuestLedger.Store) := do
  match Storage.getContractData controller.storage store .persistent key with
  | .error .missingValue => return (none, store)
  | .error error => throw (GuestStorage.errorTrap error)
  | .ok value =>
    if valid value then
      let next ← (Storage.extendContractDataTtl controller.storage store controller.time
        .persistent key 518400 extendTo).mapError GuestStorage.errorTrap
      return (some value, next)
    else throw .typeMismatch

def readSupplyAccountMeta (controller : GuestLedger.Context) (store : GuestLedger.Store)
    (key : RuntimeVal) : Except Trap (Option RuntimeVal × GuestLedger.Store) :=
  readCheckedSupplyPersistent controller store key supplyAccountMetaValid 2073600

theorem malformed_supply_account_meta_skips_renewal
    (read : Storage.getContractData controller.storage store .persistent key = .ok value)
    (invalid : supplyAccountMetaValid value = false) :
    readSupplyAccountMeta controller store key = .error .typeMismatch := by
  simp only [readSupplyAccountMeta, readCheckedSupplyPersistent, read, invalid, Bool.false_eq_true, ↓reduceIte]
  rfl

private theorem read_checked_supply_persistent_projects
    (ran : readCheckedSupplyPersistent controller store key valid extendTo = .ok (value, after)) :
    readPersistent controller store key 518400 extendTo = .ok (value, after) := by
  cases read : Storage.getContractData controller.storage store .persistent key with
  | error error => cases error <;> simp_all [readCheckedSupplyPersistent, readPersistent, throw, throwThe]
  | ok raw =>
    by_cases admitted : valid raw = true
    · simpa only [readCheckedSupplyPersistent, readPersistent, read, admitted, ↓reduceIte] using ran
    · simp [readCheckedSupplyPersistent, read, admitted] at ran

private theorem read_supply_account_meta_projects
    (ran : readSupplyAccountMeta controller store key = .ok (value, after)) :
    readPersistent controller store key 518400 2073600 = .ok (value, after) :=
  read_checked_supply_persistent_projects (valid := supplyAccountMetaValid) ran

def loadExistingSupplyAccountWith [Monad m] (lift : ∀ {α}, Except Trap α → m α)
    (readMeta : GuestLedger.Store → RuntimeVal → m (Option RuntimeVal × GuestLedger.Store))
    (readPositions : GuestLedger.Store → RuntimeVal → m (GuestMap.Entries × GuestLedger.Store))
    (resolveOwner : GuestLedger.Store → U64 → m (StellarAsset.Address × GuestLedger.Store))
    (before : GuestLedger.Store)
    (accountId : U64) : m (ExistingSupplyAccount × GuestLedger.Store) := do
  let (metadata, withMeta) ← readMeta before (accountKey "AccountMeta" accountId)
  let some (.map [(.symbol modeField, .u32 mode), (.symbol spokeField, .u32 spoke)]) := metadata
    | lift (.error (if metadata.isNone then accountNotFound else .typeMismatch))
  unless supplyMetaFieldsValid modeField mode spokeField do
    lift (.error .typeMismatch)
  let (owner, withOwner) ← resolveOwner withMeta accountId
  let (positions, withSupply) ← readPositions withOwner (supplyPositionsKey accountId)
  let (debts, withDebt) ← readPositions withSupply (accountKey "BorrowPositions" accountId)
  return (⟨owner, ⟨spoke⟩, ⟨mode⟩, positions, debts⟩, withDebt)

def loadExistingSupplyAccount (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (before : GuestLedger.Store)
    (accountId : U64) : Except Trap (ExistingSupplyAccount × GuestLedger.Store) :=
  loadExistingSupplyAccountWith id (readSupplyAccountMeta controller)
    (readAccountPositionEntries controller) (resolveNftOwner controller nftAt) before accountId

theorem existing_supply_malformed_metadata_precedes_owner_lookup
    (read : Storage.getContractData controller.storage store .persistent (accountKey "AccountMeta" accountId) =
      .ok value)
    (invalid : supplyAccountMetaValid value = false) :
    loadExistingSupplyAccount controller nftAt store accountId = .error .typeMismatch := by
  simp [loadExistingSupplyAccount, loadExistingSupplyAccountWith,
    malformed_supply_account_meta_skips_renewal read invalid, Bind.bind, Except.bind]

/-- A successful ledger reread recovers the exact typed portfolios from
the serialized position maps. Owner and spoke are the values loaded for
this invocation, including after any NFT ownership change. -/
theorem loaded_existing_supply_account_decodes_from_maps
    {controller nftAt before accountId account after addressId earlier typed currentOwner}
    (storedSupply : Storage.valueAt before (controller.storage.slot .persistent (supplyPositionsKey accountId)) =
      positionMapValue earlier.positions)
    (storedDebt : Storage.valueAt before (controller.storage.slot .persistent (borrowPositionsKey accountId)) =
      positionMapValue earlier.debts)
    (decoded : decodeLoadedControllerAccount addressId earlier = .ok typed)
    (ownerRead : addressId account.owner.value = some currentOwner)
    (loaded : loadExistingSupplyAccount controller nftAt before accountId = .ok (account, after)) :
    decodeLoadedControllerAccount addressId account =
      .ok { typed with owner := currentOwner, spoke_id := account.spoke } := by
  unfold loadExistingSupplyAccount loadExistingSupplyAccountWith at loaded
  obtain ⟨⟨_, _⟩, metadata, loaded⟩ := exceptSucceeded loaded
  dsimp only at loaded
  split at loaded
  · split at loaded
    · obtain ⟨⟨owner, _⟩, owned, loaded⟩ := exceptSucceeded loaded
      obtain ⟨⟨positions, _⟩, supply, loaded⟩ := exceptSucceeded loaded
      obtain ⟨⟨debts, _⟩, debt, finished⟩ := exceptSucceeded loaded
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at finished
      rw [← finished.1]
      have supplyExact := reread_account_position_entries_exact
        ((resolved_nft_owner_preserves_values owned _).trans
          ((read_persistent_preserves_values (read_supply_account_meta_projects metadata) _).trans storedSupply)) supply
      have debtExact := reread_account_position_entries_exact
        (((read_account_position_entries_effects supply).2 _).trans
          ((resolved_nft_owner_preserves_values owned _).trans
            ((read_persistent_preserves_values (read_supply_account_meta_projects metadata) _).trans storedDebt))) debt
      have loadedOwner : addressId owner.value = some currentOwner := by
        rw [← finished.1] at ownerRead
        exact ownerRead
      obtain ⟨supplyRows, debtRows⟩ := decoded_account_portfolios decoded
      simp only [decodeLoadedControllerAccount, loadedOwner, supplyExact, debtExact,
        risk_portfolio_after_clearing_references, supplyRows, debtRows,
        Bind.bind, Except.bind, Pure.pure, Except.pure]
    · contradiction
  · contradiction

/-- A later successful load on the same Controller recovers the portfolio
committed by Supply, with the current owner and metadata. The debt map is
the one carried across the two executions. -/
theorem supply_writeback_feeds_existing_account_decode
    {ctx nextCtx address addressId env admitted writeback loadMarkets initial entries mutations
      final typed nftAt account nextStore currentOwner}
    (sameController : nextCtx.storage.currentContract = ctx.storage.currentContract)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (decoded : decodeLoadedControllerAccount addressId (supplyWritebackAccount writeback) = .ok typed)
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries mutations final)
    (loader : RiskLoaderPreservesSlot
      (ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)) loadMarkets)
    (debtAtEntry : Storage.valueAt (GuestLedger.commitStorageFrame initial.store)
      (ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)) = positionMapValue writeback.debts)
    (loaded : loadExistingSupplyAccount nextCtx nftAt (GuestLedger.commitStorageFrame final.store)
      writeback.accountId = .ok (account, nextStore))
    (ownerRead : addressId account.owner.value = some currentOwner) :
    ∃ portfolio, decodeLoadedControllerAccount addressId account =
      .ok { typed with owner := currentOwner, spoke_id := account.spoke, supply_positions := portfolio } := by
  obtain ⟨pending, portfolio, afterDecode, supplyStored⟩ :=
    supply_writeback_preserves_account_decode roundTrip decoded effects
  have sameSlot : nextCtx.storage.slot .persistent (supplyPositionsKey writeback.accountId) =
      ctx.storage.slot .persistent (supplyPositionsKey writeback.accountId) := by
    simp [Storage.Context.slot, sameController]
  have debtStored : Storage.valueAt (GuestLedger.commitStorageFrame final.store)
      (nextCtx.storage.slot .persistent (borrowPositionsKey writeback.accountId)) = positionMapValue writeback.debts := by
    have kept := supply_writeback_preserves_debt_value loader effects
    simpa only [Storage.Context.slot, sameController] using kept.trans debtAtEntry
  refine ⟨portfolio, ?_⟩
  exact loaded_existing_supply_account_decodes_from_maps (sameSlot ▸ supplyStored) debtStored
    afterDecode ownerRead loaded

/-- Ordinary Repay loads metadata, NFT ownership and the debt map. The
empty in-memory supply map does not mean the ledger account has no supply. -/
def loadRepayAccount (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (before : GuestLedger.Store)
    (accountId : U64) : Except Trap (ExistingSupplyAccount × GuestLedger.Store) := do
  let (metadata, withMeta) ← readSupplyAccountMeta controller before (accountKey "AccountMeta" accountId)
  let some (.map [(.symbol modeField, .u32 mode), (.symbol spokeField, .u32 spoke)]) := metadata
    | throw (if metadata.isNone then .hostError 0 13 else .typeMismatch)
  unless supplyMetaFieldsValid modeField mode spokeField do
    throw .typeMismatch
  let (owner, withOwner) ← resolveNftOwner controller nftAt withMeta accountId
  let (debts, withDebt) ← readAccountPositionEntries controller withOwner (borrowPositionsKey accountId)
  return (⟨owner, ⟨spoke⟩, ⟨mode⟩, [], debts⟩, withDebt)

def readRepayPosition (address : Nat → RuntimeVal) (account : ExistingSupplyAccount)
    (market : Key) : Except Trap controller_aeneas.types.DebtPositionRaw := do
  let row ← (MapModel.get GuestMap.compareKey account.debts (positionKey address market)).mapError
    fun error => if error = .missingValue then .hostError 0 120 else GuestObjects.mapError error
  decodeRiskDebt row.value

theorem loaded_repay_account_effects {controller nftAt before accountId account after}
    (ran : loadRepayAccount controller nftAt before accountId = .ok (account, after)) :
    account.positions = [] ∧ GuestMap.Ordered account.debts ∧
      ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold loadRepayAccount at ran
  obtain ⟨⟨_, _⟩, metadata, ran⟩ := exceptSucceeded ran
  dsimp only at ran
  split at ran
  · split at ran
    · obtain ⟨⟨_, _⟩, owned, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨_, _⟩, debt, done⟩ := exceptSucceeded ran
      cases done
      obtain ⟨ordered, debtFrame⟩ := read_account_position_entries_effects debt
      exact ⟨rfl, ordered, fun slot =>
        (debtFrame slot).trans ((resolved_nft_owner_preserves_values owned slot).trans
          (read_persistent_preserves_values (read_supply_account_meta_projects metadata) slot))⟩
    · contradiction
  · split at ran <;> contradiction

theorem missing_account_meta_read {id : U64}
    (readable : Storage.enforce controller.storage
      (controller.storage.slot .persistent (accountKey "AccountMeta" id)) .readOnly = .ok ())
    (absent : Storage.valueAt store (controller.storage.slot .persistent (accountKey "AccountMeta" id)) = none) :
    readSupplyAccountMeta controller store (accountKey "AccountMeta" id) = .ok (none, store) := by
  have metadata : Storage.getContractData controller.storage store .persistent (accountKey "AccountMeta" id) =
      .error .missingValue := by
    rw [Storage.get_contract_data_spec, readable, absent]
  simp [readSupplyAccountMeta, readCheckedSupplyPersistent, metadata, Pure.pure, Except.pure]

theorem load_existing_account_missing_metadata {id : U64}
    (readable : Storage.enforce controller.storage
      (controller.storage.slot .persistent (accountKey "AccountMeta" id)) .readOnly = .ok ())
    (absent : Storage.valueAt store (controller.storage.slot .persistent (accountKey "AccountMeta" id)) = none) :
    loadExistingSupplyAccount controller nftAt store id = .error (.hostError 0 24) := by
  simp [loadExistingSupplyAccount, loadExistingSupplyAccountWith, missing_account_meta_read readable absent,
    accountNotFound, Bind.bind, Except.bind]

/-- Supply and ordinary Repay read the same metadata row, with the
same decode and TTL policy. Their mandatory lookups use different
contract errors when that row is absent. -/
theorem supply_and_repay_missing_account_meta {id : U64}
    (missing : readSupplyAccountMeta controller store (accountKey "AccountMeta" id) =
      .ok (none, store))
    (source : storage.try_get_account_meta env id = .ok none) :
    loadExistingSupplyAccount controller nftAt store id = .error (.hostError 0 24) ∧
    loadRepayAccount controller nftAt store id = .error (.hostError 0 13) ∧
    controller_aeneas.storage.get_account env id = .fail .panic ∧
    controller_aeneas.storage.get_account_borrow_only env id = .fail .panic := by
  refine ⟨?_, ?_, ControllerAeneas.Proofs.AccountLoad.mandatory_account_absent (.inl source),
    ControllerAeneas.Proofs.AccountLoad.borrow_only_metadata_absent source⟩
  · simp [loadExistingSupplyAccount, loadExistingSupplyAccountWith, missing, accountNotFound,
      Bind.bind, Except.bind]
  · simp only [loadRepayAccount, missing, Bind.bind, Except.bind]
    rfl

/-- An unresolved NFT owner after valid metadata rejects both loaders
before any position map can be read. -/
theorem supply_and_repay_unresolved_account_owner {id : U64}
    (metadata : readSupplyAccountMeta controller store (accountKey "AccountMeta" id) =
      .ok (some (.map [(.symbol modeField, .u32 mode), (.symbol spokeField, .u32 spoke)]), withMeta))
    (valid : supplyMetaFieldsValid modeField mode spokeField = true)
    (owner : resolveNftOwner controller nftAt withMeta id = .error (.hostError 0 24))
    (sourceMeta : storage.try_get_account_meta env id = .ok (some typedMeta))
    (sourceOwner : controller_aeneas.storage.try_account_owner env id = .ok none) :
    loadExistingSupplyAccount controller nftAt store id = .error (.hostError 0 24) ∧
    loadRepayAccount controller nftAt store id = .error (.hostError 0 24) ∧
    controller_aeneas.storage.get_account env id = .fail .panic ∧
    controller_aeneas.storage.get_account_borrow_only env id = .fail .panic := by
  refine ⟨?_, ?_, ControllerAeneas.Proofs.AccountLoad.mandatory_account_absent
    (.inr ⟨typedMeta, sourceMeta, sourceOwner⟩),
    ControllerAeneas.Proofs.AccountLoad.borrow_only_owner_absent sourceMeta sourceOwner⟩
  · simp [loadExistingSupplyAccount, loadExistingSupplyAccountWith, metadata, valid, owner, Bind.bind, Except.bind]
  · simp [loadRepayAccount, metadata, valid, owner, Bind.bind, Except.bind]

private def managerActive : Option RuntimeVal → Except Trap Bool
  | none => .ok false
  | some (.map [(.symbol field, .bool active)]) =>
    if field == "is_active".toUTF8 then .ok active else .error .typeMismatch
  | _ => .error .typeMismatch

private def managerRowValid (value : RuntimeVal) : Bool :=
  (managerActive (some value)).isOk

private def delegateGrantValid : RuntimeVal → Bool
  | .map [(.symbol delegatesField, .vector _), (.symbol grantField, grantedBy)] =>
    delegatesField == "delegates".toUTF8 && grantField == "granted_by".toUTF8 &&
      (StellarAsset.address grantedBy).isOk
  | _ => false

private def ownerOrActiveDelegateWith [Monad m]
    (lift : ∀ {α}, Except Trap α → m α)
    (read : GuestLedger.Store → RuntimeVal → (RuntimeVal → Bool) → UInt32 →
      m (Option RuntimeVal × GuestLedger.Store))
    (store : GuestLedger.Store) (accountId : U64) (caller owner : StellarAsset.Address) :
    m (Bool × GuestLedger.Store) := do
  if caller = owner then return (true, store)
  let (manager, managed) ← read store
    (.vector [.symbol "PositionManager".toUTF8, caller.value]) managerRowValid 3110400
  let active ← lift (managerActive manager)
  unless active do return (false, managed)
  let (grant, checked) ← read managed (accountKey "Delegates" accountId) delegateGrantValid 2073600
  match grant with
  | none => return (false, checked)
  | some (.map [(.symbol delegatesField, .vector delegates), (.symbol grantField, grantedBy)]) =>
    unless delegatesField == "delegates".toUTF8 && grantField == "granted_by".toUTF8 do
      lift (.error .typeMismatch)
    return (grantedBy == owner.value && delegates.contains caller.value, checked)
  | _ => lift (.error .typeMismatch)

def ownerOrActiveDelegate (controller : GuestLedger.Context) (store : GuestLedger.Store)
    (accountId : U64) (caller owner : StellarAsset.Address) : Except Trap (Bool × GuestLedger.Store) :=
  ownerOrActiveDelegateWith id (readCheckedSupplyPersistent controller) store accountId caller owner

private def ownerOrActiveDelegateObserving [Monad m]
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m)
    (controller : GuestLedger.Context) (store : GuestLedger.Store)
    (accountId : U64) (caller owner : StellarAsset.Address) : m (Bool × GuestLedger.Store) :=
  ownerOrActiveDelegateWith lift (fun store key valid extendTo => do
    observe store key (fun value => if valid value then some extendTo else none)
    lift (readCheckedSupplyPersistent controller store key valid extendTo)) store accountId caller owner

/-- Opening one's own account reaches neither manager nor grant storage. -/
theorem observed_supply_owner_skips_delegate_reads {m : Type → Type} [Monad m]
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m) :
    ownerOrActiveDelegateObserving lift observe controller store accountId owner owner =
      pure (true, store) := by
  simp only [ownerOrActiveDelegateObserving, ownerOrActiveDelegateWith, ↓reduceIte]

private theorem observed_supply_delegate_projects {m : Type → Type} [Monad m]
    (rules : SupplyObservationSuccess m)
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m)
    (liftAgrees : ∀ {α} (operation : Except Trap α), rules.Agrees (lift operation) operation) :
    rules.Agrees (ownerOrActiveDelegateObserving lift observe controller store accountId caller owner)
      (ownerOrActiveDelegate controller store accountId caller owner) := by
  unfold ownerOrActiveDelegateObserving ownerOrActiveDelegate ownerOrActiveDelegateWith
  by_cases same : caller = owner
  · simp only [same, ↓reduceIte]
    apply rules.pure_agrees
  · simp only [same, ↓reduceIte]
    apply rules.bind_agrees (rules.after_observation_agrees (liftAgrees _))
    rintro ⟨manager, managed⟩
    apply rules.bind_agrees (liftAgrees _)
    intro active
    cases active
    · apply rules.pure_agrees
    · simp only [↓reduceIte]
      apply rules.bind_agrees (rules.after_observation_agrees (liftAgrees _))
      rintro ⟨grant, checked⟩
      dsimp only
      split
      · apply rules.pure_agrees
      · split
        · apply rules.pure_agrees
        · exact rules.failed_bind_agrees (liftAgrees _)
      · apply liftAgrees

theorem stale_manager_grant_cannot_extend_supply
    {controller store accountId caller owner managed checked delegates grantedBy}
    (different : caller ≠ owner)
    (active : readCheckedSupplyPersistent controller store
      (.vector [.symbol "PositionManager".toUTF8, caller.value]) managerRowValid 3110400 =
        .ok (some (.map [(.symbol "is_active".toUTF8, .bool true)]), managed))
    (grant : readCheckedSupplyPersistent controller managed (accountKey "Delegates" accountId) delegateGrantValid 2073600 =
      .ok (some (.map [(.symbol "delegates".toUTF8, .vector delegates),
        (.symbol "granted_by".toUTF8, grantedBy)]), checked))
    (stale : grantedBy ≠ owner.value) :
    ownerOrActiveDelegate controller store accountId caller owner = .ok (false, checked) := by
  simp only [ownerOrActiveDelegate, ownerOrActiveDelegateWith, managerActive, different, ↓reduceIte, active, Bind.bind, Except.bind,
    Pure.pure, Except.pure, beq_self_eq_true, Bool.true_and, grant]
  simp [stale]

private def checkExistingMarkets (address : Nat → RuntimeVal) (positions : GuestMap.Entries) :
    List Payment → Except Trap Unit
  | [] => .ok ()
  | (key, _) :: rest => do
    let present ← (MapModel.has GuestMap.compareKey positions
      (positionKey address ⟨key.hub_id, key.asset⟩)).mapError GuestObjects.mapError
    unless present do throw (.hostError 0 44)
    checkExistingMarkets address positions rest

def admitExistingSupplyAccountWith [Monad m] (lift : ∀ {α}, Except Trap α → m α)
    (load : GuestLedger.Store → U64 → m (ExistingSupplyAccount × GuestLedger.Store))
    (authorize : GuestLedger.Store → U64 → StellarAsset.Address → StellarAsset.Address →
      m (Bool × GuestLedger.Store))
    (address : Nat → RuntimeVal)
    (before : GuestLedger.State) (request : SupplyRequest) (rows : List Payment) :
    m (ExistingSupplyAccount × GuestLedger.State) := do
  let (account, loaded) ← load
    (GuestLedger.commitStorageFrame before.store) request.accountId
  unless account.spoke = request.spoke do lift (.error (.hostError 0 310))
  let (canExtend, checked) ← authorize loaded request.accountId request.caller account.owner
  unless canExtend do lift (checkExistingMarkets address account.positions rows)
  return (account, { before with store := GuestLedger.startStorageFrame checked })

def admitExistingSupplyAccount (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (before : GuestLedger.State) (request : SupplyRequest) (rows : List Payment) :
    Except Trap (ExistingSupplyAccount × GuestLedger.State) :=
  admitExistingSupplyAccountWith id (loadExistingSupplyAccount controller nftAt)
    (ownerOrActiveDelegate controller) address before request rows

/-- The SDK account loader with observation of the reached metadata
and portfolio reads. NFT ownership is resolved between them. -/
def loadExistingSupplyAccountObservingReads [Monad m]
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m)
    (observeOwner : SupplyOwnerObserver m)
    (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (before : GuestLedger.Store)
    (accountId : U64) : m (ExistingSupplyAccount × GuestLedger.Store) :=
  loadExistingSupplyAccountWith lift
    (fun store key => do
      observe store key (fun value => if supplyAccountMetaValid value then some 2073600 else none)
      lift (readSupplyAccountMeta controller store key))
    (fun store key => do
      observe store key (fun value => if (positionEntries value).isOk then some 2073600 else none)
      lift (readAccountPositionEntries controller store key))
    (resolveNftOwnerWith lift observeOwner controller nftAt) before accountId

/-- Only after a matching stored spoke can admission observe entitlement. -/
def admitExistingSupplyAccountObservingReads [Monad m]
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m)
    (observeOwner : SupplyOwnerObserver m)
    (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (before : GuestLedger.State) (request : SupplyRequest) (rows : List Payment) :
    m (ExistingSupplyAccount × GuestLedger.State) :=
  admitExistingSupplyAccountWith lift (loadExistingSupplyAccountObservingReads lift observe observeOwner controller nftAt)
    (ownerOrActiveDelegateObserving lift observe controller) address before request rows

theorem existing_supply_spoke_mismatch
    (loaded : loadExistingSupplyAccount controller nftAt
      (GuestLedger.commitStorageFrame before.store) request.accountId = .ok (account, after))
    (mismatch : account.spoke ≠ request.spoke) :
    admitExistingSupplyAccount controller nftAt address before request rows =
      .error (.hostError 0 310) := by
  simp [admitExistingSupplyAccount, admitExistingSupplyAccountWith, loaded, mismatch, Bind.bind, Except.bind]

/-- A successful typed account decode agrees with the extracted assembly
when its individual metadata, NFT and portfolio observations agree. -/
theorem loaded_supply_matches_extracted_account {id : U64}
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (sourceMeta : _root_.storage.try_get_account_meta env id = .ok (some ⟨account.spoke, mode⟩))
    (owner : controller_aeneas.storage.try_account_owner env id = .ok (some typed.owner))
    (supply : _root_.storage.get_supply_positions env id = .ok typed.supply_positions)
    (debt : _root_.storage.get_debt_positions env id = .ok typed.borrow_positions) :
    typed.spoke_id = account.spoke ∧ controller_aeneas.storage.get_account env id = .ok typed := by
  have spoke : typed.spoke_id = account.spoke := by
    unfold decodeLoadedControllerAccount at decoded
    split at decoded
    · obtain ⟨_, _, decoded⟩ := exceptSucceeded decoded
      obtain ⟨_, _, decoded⟩ := exceptSucceeded decoded
      cases decoded
      rfl
    · contradiction
  refine ⟨spoke, ?_⟩
  have assembled := ControllerAeneas.Proofs.AccountLoad.mandatory_account_from_observations sourceMeta owner supply debt
  rcases typed with ⟨owner, actualSpoke, supply, debt⟩
  cases spoke
  exact assembled

/-- At the account-effect boundary the extracted branch compares the
same metadata spoke as the SDK ledger admission. -/
theorem supply_spoke_mismatch_agrees_with_aeneas
    (existing : request.accountId ≠ 0#u64)
    (loaded : loadExistingSupplyAccount controller nftAt
      (GuestLedger.commitStorageFrame before.store) request.accountId = .ok (account, after))
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (sourceMeta : _root_.storage.try_get_account_meta env request.accountId = .ok (some ⟨account.spoke, mode⟩))
    (owner : controller_aeneas.storage.try_account_owner env request.accountId = .ok (some typed.owner))
    (supply : _root_.storage.get_supply_positions env request.accountId = .ok typed.supply_positions)
    (debt : _root_.storage.get_debt_positions env request.accountId = .ok typed.borrow_positions)
    (mismatch : account.spoke ≠ request.spoke) :
    admitExistingSupplyAccount controller nftAt address before request rows = .error (.hostError 0 310) ∧
    controller_aeneas.account_store.load_or_create_account env caller request.accountId request.spoke
      .Normal .Supply cache = .fail .assertionFailure := by
  obtain ⟨spoke, sourceRead⟩ := loaded_supply_matches_extracted_account decoded sourceMeta owner supply debt
  refine ⟨existing_supply_spoke_mismatch loaded mismatch, ?_⟩
  have rejected : typed.spoke_id ≠ request.spoke := spoke ▸ mismatch
  simp [ControllerAeneas.Proofs.SupplyEntry.existing_supply_load _ _ _ _ _ existing, sourceRead, rejected]

theorem supply_account_noop_observation_matches :
    admitExistingSupplyAccountObservingReads (m := Except Trap) id (fun _ _ _ => .ok ()) (fun _ _ _ => .ok ())
      controller nftAt address before request rows =
    admitExistingSupplyAccount controller nftAt address before request rows := by
  rfl

/-- Successful metered metadata and portfolio observations preserve the
typed account, NFT owner, and ledger frame used by Supply admission. -/
theorem supply_account_observation_success_projects {m : Type → Type} [Monad m]
    (rules : SupplyObservationSuccess m)
    (lift : ∀ {α}, Except Trap α → m α) (observe : SupplyReadObserver m)
    (observeOwner : SupplyOwnerObserver m)
    (liftAgrees : ∀ {α} (operation : Except Trap α), rules.Agrees (lift operation) operation) :
    rules.Agrees (admitExistingSupplyAccountObservingReads lift observe observeOwner controller nftAt address before request rows)
      (admitExistingSupplyAccount controller nftAt address before request rows) := by
  have owner : ∀ store id, rules.Agrees
      (resolveNftOwnerWith lift observeOwner controller nftAt store id)
      (resolveNftOwner controller nftAt store id) := by
    intro store id
    unfold resolveNftOwner resolveNftOwnerWith
    apply rules.bind_agrees (liftAgrees _)
    rintro ⟨nft, id⟩
    exact rules.after_observation_agrees (liftAgrees _)
  have load : ∀ store id, rules.Agrees
      (loadExistingSupplyAccountWith lift
        (fun store key => do
          observe store key (fun value => if supplyAccountMetaValid value then some 2073600 else none)
          lift (readSupplyAccountMeta controller store key))
        (fun store key => do
          observe store key (fun value => if (positionEntries value).isOk then some 2073600 else none)
          lift (readAccountPositionEntries controller store key))
        (resolveNftOwnerWith lift observeOwner controller nftAt) store id)
      (loadExistingSupplyAccount controller nftAt store id) := by
    intro store id
    unfold loadExistingSupplyAccount loadExistingSupplyAccountWith
    apply rules.bind_agrees (rules.after_observation_agrees (liftAgrees _))
    rintro ⟨metadata, withMeta⟩
    dsimp only
    split
    · rename_i _ modeField mode spokeField spoke
      by_cases good : supplyMetaFieldsValid modeField mode spokeField = true
      · simp only [good, ↓reduceIte]
        apply rules.bind_agrees (owner _ _)
        rintro ⟨owner, withOwner⟩
        apply rules.bind_agrees (rules.after_observation_agrees (liftAgrees _))
        rintro ⟨positions, withSupply⟩
        apply rules.bind_agrees (rules.after_observation_agrees (liftAgrees _))
        rintro ⟨debts, withDebt⟩
        apply rules.pure_agrees
      · simp only [good]
        exact rules.failed_bind_agrees (liftAgrees _)
    · apply liftAgrees
  unfold admitExistingSupplyAccountObservingReads admitExistingSupplyAccount admitExistingSupplyAccountWith
  apply rules.bind_agrees (load _ _)
  rintro ⟨account, loaded⟩
  by_cases same : account.spoke = request.spoke
  · simp only [same, ↓reduceIte]
    apply rules.bind_agrees (observed_supply_delegate_projects rules lift observe liftAgrees)
    rintro ⟨canExtend, checked⟩
    cases canExtend
    · simp only [Bool.false_eq_true, ↓reduceIte]
      apply rules.bind_agrees (liftAgrees _)
      intro _
      apply rules.pure_agrees
    · simp only [↓reduceIte]
      apply rules.pure_agrees
  · simp only [same, ↓reduceIte]
    exact rules.failed_bind_agrees (liftAgrees _)

private theorem loaded_existing_supply_account_properties {controller nftAt before accountId account after}
    (ran : loadExistingSupplyAccount controller nftAt before accountId = .ok (account, after)) :
    accountId.val < 2 ^ 32 ∧ GuestMap.Ordered account.positions ∧
      ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold loadExistingSupplyAccount loadExistingSupplyAccountWith at ran
  obtain ⟨⟨_, _⟩, metadata, ran⟩ := exceptSucceeded ran
  dsimp only at ran
  split at ran
  · split at ran
    · obtain ⟨⟨_, _⟩, owned, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨_, _⟩, supply, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨_, _⟩, debt, done⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
      rw [← done.1, ← done.2]
      obtain ⟨ordered, supplyFrame⟩ := read_account_position_entries_effects supply
      have debtFrame := (read_account_position_entries_effects debt).2
      exact ⟨resolved_nft_owner_id_fits owned, ordered, fun slot => (debtFrame slot).trans ((supplyFrame slot).trans
        ((resolved_nft_owner_preserves_values owned slot).trans
          (read_persistent_preserves_values (read_supply_account_meta_projects metadata) slot)))⟩
    · contradiction
  · contradiction

theorem loaded_existing_supply_effects {controller nftAt before accountId account after}
    (ran : loadExistingSupplyAccount controller nftAt before accountId = .ok (account, after)) :
    GuestMap.Ordered account.positions ∧
      ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot :=
  (loaded_existing_supply_account_properties ran).2

theorem existing_supply_account_id_fits_nft {controller nftAt address before request rows account after}
    (ran : admitExistingSupplyAccount controller nftAt address before request rows = .ok (account, after)) :
    request.accountId.val < 2 ^ 32 := by
  unfold admitExistingSupplyAccount admitExistingSupplyAccountWith at ran
  obtain ⟨⟨_, _⟩, loaded, _⟩ := exceptSucceeded ran
  exact (loaded_existing_supply_account_properties loaded).1

theorem manager_check_preserves_values {controller before accountId caller owner allowed after}
    (ran : ownerOrActiveDelegate controller before accountId caller owner = .ok (allowed, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold ownerOrActiveDelegate ownerOrActiveDelegateWith at ran
  split at ran
  · cases ran
    intro slot
    rfl
  · obtain ⟨⟨_, middle⟩, manager, ran⟩ := exceptSucceeded ran
    dsimp only at ran
    obtain ⟨active, _, ran⟩ := exceptSucceeded ran
    cases active
    · cases ran
      exact read_persistent_preserves_values (read_checked_supply_persistent_projects manager)
    · obtain ⟨⟨_, _⟩, grant, ran⟩ := exceptSucceeded ran
      dsimp only at ran
      simp only [Bind.bind, Except.bind, Pure.pure, Except.pure] at ran
      repeat' first | contradiction | split at ran
      all_goals
        cases ran
        intro slot
        exact (read_persistent_preserves_values (read_checked_supply_persistent_projects grant) slot).trans
          (read_persistent_preserves_values (read_checked_supply_persistent_projects manager) slot)

private theorem existing_supply_admission_effects {controller nftAt address before request rows account after}
    (ran : admitExistingSupplyAccount controller nftAt address before request rows = .ok (account, after)) :
    GuestMap.Ordered account.positions ∧ after.signedAuthorization = before.signedAuthorization ∧
      ∀ slot, Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
        Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  unfold admitExistingSupplyAccount admitExistingSupplyAccountWith at ran
  obtain ⟨⟨initial, _⟩, loaded, ran⟩ := exceptSucceeded ran
  dsimp only at ran
  split at ran
  · obtain ⟨⟨canExtend, checked⟩, managed, ran⟩ := exceptSucceeded ran
    have accepted : account = initial ∧ after.store = GuestLedger.startStorageFrame checked ∧
        after.signedAuthorization = before.signedAuthorization := by
      cases canExtend
      · obtain ⟨_, _, accepted⟩ := exceptSucceeded ran
        cases accepted
        exact ⟨rfl, rfl, rfl⟩
      · cases ran
        exact ⟨rfl, rfl, rfl⟩
    obtain ⟨ordered, values⟩ := loaded_existing_supply_effects loaded
    refine ⟨by simpa only [accepted.1] using ordered, accepted.2.2, fun slot => ?_⟩
    rw [accepted.2.1, GuestLedger.commit_untouched_storage]
    exact (manager_check_preserves_values managed slot).trans (values slot)
  · contradiction

theorem existing_supply_admission_preserves_pool_rows {controller nftAt address before request rows account after pool}
    (ran : admitExistingSupplyAccount controller nftAt address before request rows = .ok (account, after)) :
    PoolSupplyHost.PoolRowsPreserved pool address before after :=
  PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues fun slot _ _ => (existing_supply_admission_effects ran).2.2 slot

theorem admitted_supply_account_positions_ordered {controller nftAt address before request rows account after}
    (ran : admitExistingSupplyAccount controller nftAt address before request rows = .ok (account, after)) :
    GuestMap.Ordered account.positions := (existing_supply_admission_effects ran).1

/-- Manager and third-party admission retain the account loaded from
metadata, the current NFT owner, and the two persistent position maps. -/
theorem existing_supply_admission_uses_loaded_account
    {controller nftAt address before request rows account after}
    (ran : admitExistingSupplyAccount controller nftAt address before request rows = .ok (account, after)) :
    ∃ store, loadExistingSupplyAccount controller nftAt (GuestLedger.commitStorageFrame before.store)
      request.accountId = .ok (account, store) := by
  unfold admitExistingSupplyAccount admitExistingSupplyAccountWith at ran
  obtain ⟨⟨initial, store⟩, loaded, ran⟩ := exceptSucceeded ran
  dsimp only at ran
  split at ran
  · obtain ⟨⟨canExtend, _⟩, _, ran⟩ := exceptSucceeded ran
    cases canExtend
    · obtain ⟨_, _, accepted⟩ := exceptSucceeded ran
      cases accepted
      exact ⟨store, loaded⟩
    · cases ran
      exact ⟨store, loaded⟩
  · contradiction


theorem existing_supply_admission_preserves_nonce
    (ran : admitExistingSupplyAccount controller nftAt address before request rows = .ok (account, after))
    (slot : Storage.Slot Unit AuthNonce.Key) :
    PoolSupplyHost.signedNonceAt after slot = PoolSupplyHost.signedNonceAt before slot := by
  unfold PoolSupplyHost.signedNonceAt
  rw [(existing_supply_admission_effects ran).2.1]

/-- An admitted third-party batch can only top up keys in the live account
map. The check is over the already-aggregated Controller batch. -/
theorem existing_market_check_covers_all_payments {address positions rows}
    (checked : checkExistingMarkets address positions rows = .ok ()) :
    ∀ payment ∈ rows, MapModel.has GuestMap.compareKey positions
      (positionKey address ⟨payment.1.hub_id, payment.1.asset⟩) = .ok true := by
  induction rows with
  | nil => simp
  | cons payment rest ih =>
    obtain ⟨key, amount⟩ := payment
    cases found : MapModel.has GuestMap.compareKey positions
        (positionKey address ⟨key.hub_id, key.asset⟩) with
    | error err => simp [checkExistingMarkets, found, Bind.bind, Except.bind, Except.mapError] at checked
    | ok present =>
      cases present
      · simp [checkExistingMarkets, found, Bind.bind, Except.bind, Except.mapError, throwThe, throw] at checked
      · have tail : checkExistingMarkets address positions rest = .ok () := by
          simpa [checkExistingMarkets, found, Bind.bind, Except.bind, Except.mapError,
            Pure.pure, Except.pure] using checked
        intro payment member
        rcases List.mem_cons.mp member with rfl | other
        · exact found
        · exact ih tail payment other

theorem admitted_third_party_tops_up_only
    {controller nftAt address before request rows account loaded checked admitted}
    (read : loadExistingSupplyAccount controller nftAt
      (GuestLedger.commitStorageFrame before.store) request.accountId = .ok (account, loaded))
    (sameSpoke : account.spoke = request.spoke)
    (thirdParty : ownerOrActiveDelegate controller loaded request.accountId request.caller
      account.owner = .ok (false, checked))
    (accepted : admitExistingSupplyAccount controller nftAt address before request rows =
      .ok (account, admitted)) :
    ∀ payment ∈ rows, MapModel.has GuestMap.compareKey account.positions
      (positionKey address ⟨payment.1.hub_id, payment.1.asset⟩) = .ok true := by
  apply existing_market_check_covers_all_payments
  cases gate : checkExistingMarkets address account.positions rows with
  | ok success =>
    cases success
    rfl
  | error error =>
    simp [admitExistingSupplyAccount, admitExistingSupplyAccountWith, read, sameSpoke, thirdParty, gate, Bind.bind, Except.bind]
      at accepted

/-- The successful account gate uses the owner returned by the configured
Position NFT. A payer without extension rights can only top up held markets. -/
def ExistingSupplyAuthority (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (before : GuestLedger.State) (request : SupplyRequest) (rows : List Payment)
    (account : ExistingSupplyAccount) : Prop :=
  ∃ metadata withMeta withOwner loaded checked canExtend,
    readPersistent controller (GuestLedger.commitStorageFrame before.store)
      (accountKey "AccountMeta" request.accountId) 518400 2073600 = .ok (metadata, withMeta) ∧
    resolveNftOwner controller nftAt withMeta request.accountId = .ok (account.owner, withOwner) ∧
    loadExistingSupplyAccount controller nftAt (GuestLedger.commitStorageFrame before.store)
      request.accountId = .ok (account, loaded) ∧
    account.spoke = request.spoke ∧
    ownerOrActiveDelegate controller loaded request.accountId request.caller account.owner =
      .ok (canExtend, checked) ∧
    (canExtend = false → ∀ payment ∈ rows, MapModel.has GuestMap.compareKey account.positions
      (positionKey address ⟨payment.1.hub_id, payment.1.asset⟩) = .ok true)

theorem admitted_existing_supply_authority
    (accepted : admitExistingSupplyAccount controller nftAt address before request rows = .ok (account, after)) :
    ExistingSupplyAuthority controller nftAt address before request rows account := by
  have ran := accepted
  unfold admitExistingSupplyAccount admitExistingSupplyAccountWith at ran
  obtain ⟨⟨initial, loaded⟩, accountRead, ran⟩ := exceptSucceeded ran
  dsimp only at ran
  split at ran
  · rename_i sameSpoke
    obtain ⟨⟨canExtend, checked⟩, rights, ran⟩ := exceptSucceeded ran
    have same : account = initial := by
      cases canExtend
      · obtain ⟨_, _, done⟩ := exceptSucceeded ran
        cases done
        rfl
      · cases ran
        rfl
    subst account
    have load := accountRead
    unfold loadExistingSupplyAccount loadExistingSupplyAccountWith at load
    obtain ⟨⟨metadata, withMeta⟩, readMeta, load⟩ := exceptSucceeded load
    dsimp only at load
    split at load
    · split at load
      · obtain ⟨⟨_, withOwner⟩, owner, load⟩ := exceptSucceeded load
        obtain ⟨_, _, load⟩ := exceptSucceeded load
        obtain ⟨_, _, done⟩ := exceptSucceeded load
        cases done
        refine ⟨_, withMeta, withOwner, _, checked, canExtend, read_supply_account_meta_projects readMeta, owner,
          accountRead, ?_, rights, ?_⟩
        · simpa using sameSpoke
        · intro denied
          subst canExtend
          exact admitted_third_party_tops_up_only accountRead (by simpa using sameSpoke) rights accepted
      · contradiction
    · contradiction
  · contradiction

/-- The existing-account branch passes the loaded account and requested ID
directly to the market resolver. -/
def resolveSupplyAccount (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (create : SupplyRequest → List Payment → GuestLedger.State → Except Trap (ResolvedSupply × GuestLedger.State))
    (listMarkets : U64 → ExistingSupplyAccount → List Payment → GuestLedger.State →
      Except Trap (ResolvedSupply × GuestLedger.State))
    (request : SupplyRequest) (rows : List Payment) (before : GuestLedger.State) :
    Except Trap (ResolvedSupply × GuestLedger.State) := do
  if request.accountId = 0#u64 then create request rows before
  else
    let (account, admitted) ← admitExistingSupplyAccount controller nftAt address before request rows
    listMarkets request.accountId account rows admitted

theorem existing_supply_resolver_uses_loaded_account
    {controller nftAt address create listMarkets request rows before account admitted}
    (existing : request.accountId ≠ 0#u64)
    (loaded : admitExistingSupplyAccount controller nftAt address before request rows =
      .ok (account, admitted)) :
    resolveSupplyAccount controller nftAt address create listMarkets request rows before =
      listMarkets request.accountId account rows admitted := by
  simp [resolveSupplyAccount, existing, loaded, Bind.bind, Except.bind]

/-- The SDK position key stores the token contract and its hub ID. -/
def SupplyPositionKeyNamesContract (value : RuntimeVal) : Prop :=
  ∃ (asset : BitVec 256) (hub : BitVec 32),
    value = .map [(.symbol "asset".toUTF8, .contractAddress asset),
      (.symbol "hub_id".toUTF8, .u32 hub)]

private theorem position_row_after_merge
    (merged : mergeSupplyPosition address market position before = .ok after)
    (member : row ∈ after) : row ∈ before ∨ row.1 = positionKey address market := by
  let key := positionKey address market
  unfold mergeSupplyPosition at merged
  split at merged
  · rename_i payload _
    cases found : MapModel.find GuestMap.compareKey before key with
    | error err => simp [MapModel.put, key, found, Bind.bind, Except.bind] at merged
    | ok target =>
      cases target with
      | found index =>
        rw [(MapModel.put_replaces found merged).2.1] at member
        exact (List.mem_or_eq_of_mem_set member).imp_right (congrArg Prod.fst)
      | missing index =>
        rw [(MapModel.put_inserts found merged).2.1, List.mem_append] at member
        rcases member with left | right
        · exact Or.inl (List.mem_of_mem_take left)
        · rcases List.mem_cons.mp right with rfl | later
          · exact Or.inr rfl
          · exact Or.inl (List.mem_of_mem_drop later)
  · cases found : MapModel.find GuestMap.compareKey before key with
    | error err => simp [MapModel.has, key, found, Bind.bind, Except.bind, Except.map] at merged
    | ok target =>
      cases target with
      | found index =>
        have removed : MapModel.del GuestMap.compareKey before key = .ok after := by
          simpa [MapModel.has, key, found, Bind.bind, Except.bind, Except.map] using merged
        rw [(MapModel.del_removes found removed).2.1] at member
        exact Or.inl (List.mem_of_mem_eraseIdx member)
      | missing index =>
        simp [MapModel.has, key, found, Bind.bind, Except.bind, Except.map, Pure.pure, Except.pure] at merged
        exact Or.inl (merged ▸ member)
  all_goals contradiction

private theorem supply_merge_preserves_contract_position_keys
    (steps : SupplyMergeAccountingSteps ctx address addressId loadMarkets admitted writeback before legs after)
    (opening : ∀ row ∈ before.positions, SupplyPositionKeyNamesContract row.1.value)
    (funded : ∀ leg ∈ legs, ∃ asset, address leg.1.action.hub_asset.asset = RuntimeVal.contractAddress asset) :
    ∀ row ∈ after.positions, SupplyPositionKeyNamesContract row.1.value := by
  induction steps with
  | nil => exact opening
  | @cons before leg middle rest after step _ ih =>
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, merged, _⟩ := step
    apply ih ?_ (fun other member => funded other (List.mem_cons_of_mem _ member))
    intro row member
    rcases position_row_after_merge merged member with retained | changed
    · exact opening row retained
    · obtain ⟨asset, encoded⟩ := funded leg (List.mem_cons_self ..)
      exact ⟨asset, leg.1.action.hub_asset.hub_id.bv, by simp [changed, positionKey, encoded]⟩

/-- The actual map committed by Supply has contract-address keys when
the opening positions and funded entries have contract-address keys. -/
theorem supply_writeback_preserves_contract_position_keys
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries mutations final)
    (opening : ∀ row ∈ writeback.positions, SupplyPositionKeyNamesContract row.1.value)
    (funded : ∀ entry ∈ entries, ∃ asset, address entry.action.hub_asset.asset = RuntimeVal.contractAddress asset) :
    ∃ committed : GuestMap.Entries,
      Storage.valueAt (GuestLedger.commitStorageFrame final.store)
        (ctx.storage.slot .persistent (supplyPositionsKey writeback.accountId)) = positionMapValue committed ∧
      ∀ row ∈ committed, SupplyPositionKeyNamesContract row.1.value := by
  obtain ⟨pending, steps, _, _, wrote, _, _⟩ := effects
  exact ⟨pending.positions, wrote,
    supply_merge_preserves_contract_position_keys steps opening
      (fun leg member => funded leg.1 (List.of_mem_zip member).1)⟩

/-- A successful account load retains the key values read from the ledger
even when the current invocation resolves a different NFT owner. -/
theorem loaded_supply_positions_preserve_contract_keys
    (stored : Storage.valueAt before
      (controller.storage.slot .persistent (supplyPositionsKey accountId)) = positionMapValue committed)
    (keys : ∀ row ∈ committed, SupplyPositionKeyNamesContract row.1.value)
    (loaded : loadExistingSupplyAccount controller nftAt before accountId = .ok (account, after)) :
    ∀ row ∈ account.positions, SupplyPositionKeyNamesContract row.1.value := by
  unfold loadExistingSupplyAccount loadExistingSupplyAccountWith at loaded
  obtain ⟨⟨_, _⟩, metadata, loaded⟩ := exceptSucceeded loaded
  dsimp only at loaded
  split at loaded
  · split at loaded
    · obtain ⟨⟨_, _⟩, owned, loaded⟩ := exceptSucceeded loaded
      obtain ⟨⟨positions, _⟩, supply, loaded⟩ := exceptSucceeded loaded
      obtain ⟨⟨_, _⟩, _, finished⟩ := exceptSucceeded loaded
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at finished
      have supplyExact := reread_account_position_entries_exact
        ((resolved_nft_owner_preserves_values owned _).trans
          ((read_persistent_preserves_values (read_supply_account_meta_projects metadata) _).trans stored)) supply
      intro row member
      rw [← finished.1, supplyExact, clearPositionReferences, List.map_map] at member
      obtain ⟨original, present, rfl⟩ := List.mem_map.mp member
      exact keys original present
    · contradiction
  · contradiction

/-- The next account load on the same Controller obtains its contract
asset keys from the preceding successful Supply writeback. -/
theorem supply_writeback_feeds_contract_position_keys
    (sameController : next.storage.currentContract = ctx.storage.currentContract)
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries mutations final)
    (opening : ∀ row ∈ writeback.positions, SupplyPositionKeyNamesContract row.1.value)
    (funded : ∀ entry ∈ entries, ∃ asset, address entry.action.hub_asset.asset = RuntimeVal.contractAddress asset)
    (loaded : loadExistingSupplyAccount next nftAt (GuestLedger.commitStorageFrame final.store)
      writeback.accountId = .ok (account, after)) :
    ∀ row ∈ account.positions, SupplyPositionKeyNamesContract row.1.value := by
  obtain ⟨_, stored, keys⟩ := supply_writeback_preserves_contract_position_keys effects opening funded
  apply loaded_supply_positions_preserve_contract_keys _ keys loaded
  simpa only [Storage.Context.slot, sameController] using stored

private theorem loaded_nonempty_position_entries_come_from_storage
    (read : readAccountPositionEntries ctx before key = .ok (positions, after))
    (nonempty : positions ≠ []) :
    Storage.valueAt before (ctx.storage.slot .persistent key) = positionMapValue positions := by
  unfold readAccountPositionEntries at read
  split at read
  · cases read
    exact (nonempty rfl).elim
  · contradiction
  · rename_i value obtained
    obtain ⟨_, decoded, read⟩ := exceptSucceeded read
    obtain ⟨_, _, returned⟩ := exceptSucceeded read
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at returned
    rw [← returned.1] at nonempty ⊢
    have stored : Storage.valueAt before (ctx.storage.slot .persistent key) = some value := by
      rw [Storage.get_contract_data_spec] at obtained
      split at obtained
      · contradiction
      · cases same : Storage.valueAt before (ctx.storage.slot .persistent key) with
        | none => simp [same] at obtained
        | some observed =>
          simp only [same, Except.ok.injEq] at obtained
          rw [obtained]
    rw [stored]
    unfold positionEntries at decoded
    split at decoded
    · rename_i fields
      obtain ⟨_, _, encoded⟩ := exceptSucceeded decoded
      simp only [Pure.pure, Except.pure, Except.ok.injEq] at encoded
      rw [← encoded] at nonempty ⊢
      cases fields with
      | nil => exact (nonempty rfl).elim
      | cons field rest =>
        simp only [positionMapValue, List.map_cons, List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte]
        congr 2
        simp [List.map_map, Function.comp_def]
    · contradiction

/-- A nonempty supply portfolio read by the SDK is the position map that
was present at entry, with the original key and value order. -/
theorem loaded_supply_positions_come_from_storage
    (loaded : loadExistingSupplyAccount controller nftAt before accountId = .ok (account, after))
    (nonempty : account.positions ≠ []) :
    Storage.valueAt before (controller.storage.slot .persistent (supplyPositionsKey accountId)) =
      positionMapValue account.positions := by
  unfold loadExistingSupplyAccount loadExistingSupplyAccountWith at loaded
  obtain ⟨⟨_, _⟩, metadata, loaded⟩ := exceptSucceeded loaded
  dsimp only at loaded
  split at loaded
  · split at loaded
    · obtain ⟨⟨_, _⟩, owned, loaded⟩ := exceptSucceeded loaded
      obtain ⟨⟨_, _⟩, supply, loaded⟩ := exceptSucceeded loaded
      obtain ⟨⟨_, _⟩, _, finished⟩ := exceptSucceeded loaded
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at finished
      rw [← finished.1] at nonempty ⊢
      rw [← read_persistent_preserves_values (read_supply_account_meta_projects metadata) _,
        ← resolved_nft_owner_preserves_values owned _]
      exact loaded_nonempty_position_entries_come_from_storage supply nonempty
    · contradiction
  · contradiction

/-- The ledger prerequisite for checking a sole existing position during
Supply isolation. Other portfolios do not supply a prior key to that scan. -/
def StoredSoleSupplyPositionIsContract (ctx : GuestLedger.StorageContext)
    (store : GuestLedger.Store) (accountId : U64) : Prop :=
  ∀ key value, Storage.valueAt store (ctx.slot .persistent (supplyPositionsKey accountId)) =
    some (.map [(key, value)]) → SupplyPositionKeyNamesContract key

theorem supply_writeback_preserves_stored_sole_position_contract
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries mutations final)
    (opening : ∀ row ∈ writeback.positions, SupplyPositionKeyNamesContract row.1.value)
    (funded : ∀ entry ∈ entries, ∃ asset, address entry.action.hub_asset.asset = RuntimeVal.contractAddress asset) :
    StoredSoleSupplyPositionIsContract ctx.storage
      (GuestLedger.commitStorageFrame final.store) writeback.accountId := by
  obtain ⟨committed, stored, keys⟩ := supply_writeback_preserves_contract_position_keys effects opening funded
  intro key value sole
  rw [stored] at sole
  cases committed with
  | nil => simp [positionMapValue] at sole
  | cons row later =>
    cases later with
    | nil =>
      simp [positionMapValue] at sole
      exact sole.1 ▸ keys row (by simp)
    | cons next rest => simp [positionMapValue] at sole

end LendingVerification.ControllerSupplyHost
