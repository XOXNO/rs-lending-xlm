import ControllerLiquidationHost
import ControllerSupplySdk

namespace LendingVerification.ControllerWithdrawHost

open Aeneas.Std SorobanLean.Host ControllerSupplyHost ControllerRepayHost
open ControllerLiquidationHost (AssetSeizureEntry checkCreditListingFlag invokeWithdrawChild withdraw_child_returns_mutations)
open PoolSupplyHost (SupplyError exceptSucceeded exceptUnmap)
open SorobanLean.Wasm (Trap)
open ControllerAeneas.Proofs (withdrawal_outcome_exact pl_bind_ok spec_imp_eq_ok heldSupplyShares
  updated_supply_has_scaled_shares updated_supply_preserves_other_market updated_supply_preserves_unique_markets)
open ControllerLiquidationHost (bufferCreditUsage)

structure WithdrawArgs where
  caller : StellarAsset.Address
  accountId : U64
  payments : List RuntimeVal
  recipient : Option StellarAsset.Address

def decodeWithdrawArgs (objects : GuestObjects.Table) :
    List GuestObjects.Word → Except Trap WithdrawArgs
  | [caller, account, payments, recipient] => do
    let .ok callerValue := GuestInt256.decode objects caller | throw sdkArgumentError
    let .ok sender := StellarAsset.address callerValue | throw sdkArgumentError
    let .ok (.u64 accountId) := GuestInt256.decode objects account | throw sdkArgumentError
    let .ok elements := GuestObjects.readVector objects payments | throw sdkArgumentError
    let .ok target := GuestInt256.decode objects recipient | throw sdkArgumentError
    let receiver ← match target with
      | .void => .ok none
      | value => match StellarAsset.address value with
        | .ok address => .ok (some address)
        | .error _ => .error sdkArgumentError
    return ⟨sender, ⟨accountId⟩, elements, receiver⟩
  | _ => .error GuestCall.invalidAction

def WithdrawArgs.invocation (controller : GuestLedger.Context) (args : WithdrawArgs) :
    Auth.Invocation RuntimeVal :=
  ⟨controller.contractId, "withdraw", [args.caller.value, .u64 args.accountId.bv, .vector args.payments,
    args.recipient.map StellarAsset.Address.value |>.getD .void]⟩

private def withdrawHeldPosition (address : Nat → RuntimeVal) (account : ExistingSupplyAccount)
    (market : controller_aeneas.types.HubAssetKey) : Except Trap controller_aeneas.types.AccountPositionRaw := do
  let value ← (MapModel.get GuestMap.compareKey account.positions
    (positionKey address ⟨market.hub_id, market.asset⟩)).mapError fun error =>
      if error = .missingValue then .hostError 0 121 else GuestObjects.mapError error
  decodeSupplyRaw value.value

def buildWithdrawEntries (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (account : ExistingSupplyAccount) :
    GuestLedger.Store → List Payment → Except Trap (List AssetSeizureEntry × GuestLedger.Store)
  | store, [] => .ok ([], store)
  | store, (market, amount) :: more => do
    let checked ← checkCreditListingFlag controller address account.spoke false store market
    let raw ← withdrawHeldPosition address account market
    let (tail, after) ← buildWithdrawEntries controller address account checked more
    return (⟨⟨⟨raw.scaled_amount⟩, amount, market⟩, 0#i128⟩ :: tail, after)

def WithdrawEntryFromLedger (address : Nat → RuntimeVal) (account : ExistingSupplyAccount)
    (payment : Payment) (entry : AssetSeizureEntry) : Prop :=
  ∃ stored raw,
    MapModel.get GuestMap.compareKey account.positions
      (positionKey address ⟨payment.1.hub_id, payment.1.asset⟩) = .ok stored ∧
    decodeSupplyRaw stored.value = .ok raw ∧
    entry = ⟨⟨⟨raw.scaled_amount⟩, payment.2, payment.1⟩, 0#i128⟩

theorem withdraw_entries_use_held_positions
    (ran : buildWithdrawEntries controller address account before rows = .ok (entries, after)) :
    List.Forall₂ (WithdrawEntryFromLedger address account) rows entries := by
  induction rows generalizing before entries after with
  | nil =>
    change Except.ok ([], before) = .ok (entries, after) at ran
    cases ran
    exact .nil
  | cons row more ih =>
    obtain ⟨market, amount⟩ := row
    rw [buildWithdrawEntries] at ran
    obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨raw, read, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨_, _⟩, scanned, ran⟩ := exceptSucceeded ran
    cases ran
    unfold withdrawHeldPosition at read
    obtain ⟨value, found, decoded⟩ := exceptSucceeded read
    exact .cons ⟨value, raw, exceptUnmap found, decoded, rfl⟩ (ih scanned)

theorem withdraw_entry_guards_preserve_listing_values
    (ran : buildWithdrawEntries controller address account before rows = .ok (entries, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  induction rows generalizing before entries after with
  | nil =>
    change Except.ok ([], before) = .ok (entries, after) at ran
    cases ran
    intro slot
    rfl
  | cons row more ih =>
    obtain ⟨market, amount⟩ := row
    rw [buildWithdrawEntries] at ran
    obtain ⟨_, checked, ran⟩ := exceptSucceeded ran
    obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨_, _⟩, scanned, ran⟩ := exceptSucceeded ran
    cases ran
    intro slot
    exact (ih scanned slot).trans (ControllerLiquidationHost.check_credit_listing_preserves_values checked slot)

theorem withdraw_entry_errors_follow_listing_guard
    (row : Payment) (more : List Payment) (controller : GuestLedger.Context)
    (address : Nat → RuntimeVal) (account : ExistingSupplyAccount) (store : GuestLedger.Store) :
    (∀ error, checkCreditListingFlag controller address account.spoke false store row.1 = .error error →
      buildWithdrawEntries controller address account store (row :: more) = .error error) ∧
    (∀ checked, checkCreditListingFlag controller address account.spoke false store row.1 = .ok checked →
      MapModel.get GuestMap.compareKey account.positions
        (positionKey address ⟨row.1.hub_id, row.1.asset⟩) = .error .missingValue →
      buildWithdrawEntries controller address account store (row :: more) = .error (.hostError 0 121)) := by
  obtain ⟨market, amount⟩ := row
  constructor
  · intro error blocked
    simp [buildWithdrawEntries, blocked, Bind.bind, Except.bind]
  · intro checked allowed missing
    simp [buildWithdrawEntries, withdrawHeldPosition, allowed, missing, Except.mapError, Bind.bind, Except.bind]

/-- Admission follows the Controller's guard order before entering the
normal Pool Withdraw child. Position values decode only at requested keys. -/
noncomputable def prepareWithdraw (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (env : Env) (args : WithdrawArgs) (before : GuestLedger.State) :
    Except Trap (ExistingSupplyAccount × StellarAsset.Address × List AssetSeizureEntry × GuestLedger.State) := do
  let authorized ← authorize (PoolSupplyHost.pushAuthFrame before (args.invocation controller)) args.caller
  if ← sessionFlag controller authorized .temporary "FlashLoanOngoing" then throw (.hostError 0 400)
  let (account, read) ← loadExistingSupplyAccount controller nftAt
    (GuestLedger.commitStorageFrame authorized.store) args.accountId
  let (allowed, checked) ← ownerOrActiveDelegate controller read args.accountId args.caller account.owner
  unless allowed do throw (.hostError 0 44)
  checkConfiguredPool controller call.pool checked
  let recipient := args.recipient.getD args.caller
  if recipient = .contract controller.contractId ∨ recipient = .contract call.pool.contractId then
    throw (.hostError 0 412)
  if args.payments.isEmpty then throw (.hostError 0 16)
  let (_, decoded) ← ControllerSupplySdk.collectPayments env call.addressId args.payments [] []
  let rows ← aggregateSupply env decoded
  let (entries, store) ← buildWithdrawEntries controller call.address account checked rows
  return (account, recipient, entries, { authorized with store := GuestLedger.startStorageFrame store })

theorem prepared_withdraw_uses_live_account
    (ran : prepareWithdraw controller nftAt call authorize env args before =
      .ok (account, recipient, entries, ready)) :
    ∃ authorized read checked decoded rows store,
      authorize (PoolSupplyHost.pushAuthFrame before (args.invocation controller)) args.caller = .ok authorized ∧
      sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false ∧
      loadExistingSupplyAccount controller nftAt (GuestLedger.commitStorageFrame authorized.store) args.accountId =
        .ok (account, read) ∧
      ownerOrActiveDelegate controller read args.accountId args.caller account.owner = .ok (true, checked) ∧
      checkConfiguredPool controller call.pool checked = .ok () ∧
      recipient = args.recipient.getD args.caller ∧
      recipient ≠ .contract controller.contractId ∧ recipient ≠ .contract call.pool.contractId ∧
      args.payments.mapM (decodeSdkPayment call.addressId) = .ok decoded ∧
      aggregateSupply env decoded = .ok rows ∧
      buildWithdrawEntries controller call.address account checked rows = .ok (entries, store) ∧
      List.Forall₂ (WithdrawEntryFromLedger call.address account) rows entries ∧
      ready = { authorized with store := GuestLedger.startStorageFrame store } := by
  unfold prepareWithdraw at ran
  obtain ⟨authorized, auth, ran⟩ := exceptSucceeded ran
  obtain ⟨flash, flag, ran⟩ := exceptSucceeded ran
  cases flash
  · obtain ⟨⟨account, read⟩, live, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨allowed, checked⟩, rights, ran⟩ := exceptSucceeded ran
    cases allowed
    · contradiction
    · obtain ⟨⟨⟩, pool, ran⟩ := exceptSucceeded ran
      dsimp only at ran
      split at ran
      · contradiction
      · rename_i external
        split at ran
        · contradiction
        · obtain ⟨⟨_, decoded⟩, collected, ran⟩ := exceptSucceeded ran
          obtain ⟨rows, merged, ran⟩ := exceptSucceeded ran
          obtain ⟨⟨entries, store⟩, built, ran⟩ := exceptSucceeded ran
          cases ran
          obtain ⟨payments, decodedRows, order⟩ := ControllerSupplySdk.collected_payments_come_from_sdk_vector collected
          have canonical : payments = decoded := by simpa using order.symm
          subst payments
          exact ⟨authorized, read, checked, decoded, rows, store, auth, flag, live, rights,
            pool, rfl, fun equal => external (Or.inl equal), fun equal => external (Or.inr equal),
            decodedRows, merged, built, withdraw_entries_use_held_positions built, rfl⟩
  · contradiction

private noncomputable def withdrawArgsThroughPool (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (env : Env) (before : GuestLedger.State) (args : WithdrawArgs) :
    Except SupplyError (ExistingSupplyAccount × List AssetSeizureEntry × List MutationResult × GuestLedger.State) := do
  let (account, recipient, entries, ready) ← (prepareWithdraw controller nftAt call authorize env args before)
    |>.mapError .boundary
  let (mutations, provisional) ← invokeWithdrawChild call recipient false ready entries
  return (account, entries, mutations, provisional)

/-- Execute the Controller prefix through the normal Pool child. The
returned state is provisional until the outer Controller checks solvency. -/
noncomputable def withdrawThroughPool (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (env : Env) (before : GuestLedger.State)
    (wire : List GuestObjects.Word) :
    Except SupplyError (ExistingSupplyAccount × List AssetSeizureEntry × List MutationResult × GuestLedger.State) := do
  let args ← (decodeWithdrawArgs before.objects wire).mapError .boundary
  withdrawArgsThroughPool controller nftAt call authorize env before args

/-- Every mutation returned to the Controller by the linked Pool is tied in
order to a request built from the live NFT-authorized account's held rows. -/
theorem withdraw_child_uses_live_controller_positions
    (ran : withdrawThroughPool controller nftAt call authorize env before wire =
      .ok (account, entries, mutations, provisional)) :
    ∃ (args : WithdrawArgs) (authorized ready opened renewed scanned : GuestLedger.State)
      (read checked : GuestLedger.Store) (decoded rows : List Payment)
      (recipient : StellarAsset.Address) (poolAuth : GuestAuth.State)
      (legs : List (PoolSupplyHost.Mutation × PoolSupplyHost.Snapshot))
      (returned : GuestObjects.Word × GuestObjects.Table),
      decodeWithdrawArgs before.objects wire = .ok args ∧
      authorize (PoolSupplyHost.pushAuthFrame before (args.invocation controller)) args.caller = .ok authorized ∧
      loadExistingSupplyAccount controller nftAt (GuestLedger.commitStorageFrame authorized.store) args.accountId =
        .ok (account, read) ∧
      ownerOrActiveDelegate controller read args.accountId args.caller account.owner = .ok (true, checked) ∧
      aggregateSupply env decoded = .ok rows ∧
      List.Forall₂ (WithdrawEntryFromLedger call.address account) rows entries ∧
      prepareWithdraw controller nftAt call authorize env args before = .ok (account, recipient, entries, ready) ∧
      opened.store = ready.store ∧
      PoolSupplyHost.authorizeOwner call.pool.storage (GuestLedger.commitStorageFrame opened.store)
        ⟨opened.auth, opened.objects⟩ = .ok poolAuth ∧
      PoolSupplyHost.renewPoolSupplyInstance call.pool
        { opened with auth := poolAuth.auth, objects := poolAuth.objects } = .ok renewed ∧
      PoolSupplyHost.scanWithdrawLedger call.pool call.info call.address call.addressId call.tokens
        recipient false [] renewed (ControllerLiquidationHost.assetSeizureValues call entries) = .ok (legs, scanned) ∧
      mutations = legs.map (mutationResult ∘ Prod.fst) ∧ mutations.length = entries.length ∧
      provisional = closePoolFrame (PoolSupplyHost.publishSupplyBatch call.pool call.address
        { scanned with objects := returned.2 } legs (GuestLedger.commitStorageFrame scanned.store)) := by
  unfold withdrawThroughPool withdrawArgsThroughPool at ran
  obtain ⟨args, decodedArgs, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, recipient, _, ready⟩, prepared, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, called, ran⟩ := exceptSucceeded ran
  cases ran
  have readyState := exceptUnmap prepared
  obtain ⟨authorized, read, checked, decoded, rows, _, auth, _, accountRead, rights, _, _, _, _, _, merged, _, held, _⟩ :=
    prepared_withdraw_uses_live_account readyState
  obtain ⟨opened, poolAuth, renewed, legs, scanned, returned, store, owner, ttl, batch, results, count, published⟩ :=
    withdraw_child_returns_mutations called
  refine ⟨args, authorized, ready, opened, renewed, scanned, read, checked, decoded, rows, recipient,
    poolAuth, legs, returned, exceptUnmap decodedArgs, auth, accountRead, rights, merged, held,
    readyState, store, owner, ttl, batch, results, ?_, published⟩
  simpa only [results, List.length_map] using count

structure WithdrawMergeState where
  account : Account
  cache : Cache
  ledger : GuestLedger.State
  usage : UsageBuffer
  events : List RuntimeVal

/-- Resolve the listing and the risk refresh decision for an open position.
The extracted refresh itself writes the risk parameters. -/
abbrev WithdrawRiskDecision :=
  Account → controller_aeneas.types.HubAssetKey → controller_aeneas.types.AccountPosition →
    Cache → GuestLedger.State →
    Except SupplyError (Option (controller_aeneas.types.AssetConfig × Bool) × Cache × GuestLedger.State)

abbrev WithdrawListingReader := U32 → controller_aeneas.types.HubAssetKey → GuestLedger.State →
  Except SupplyError (Option controller_aeneas.types.AssetConfig × GuestLedger.State)

/-- The admission scan already observed each requested market's listing.
The cache records present rows and leaves missing rows uncached. -/
def withdrawalListingSnapshot (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (entries : List AssetSeizureEntry) (store : GuestLedger.Store)
    (market : controller_aeneas.types.HubAssetKey) : Option RuntimeVal :=
  if entries.any (fun entry => entry.action.hub_asset.hub_id == market.hub_id &&
      entry.action.hub_asset.asset == market.asset) then
    Storage.valueAt store (controller.storage.slot .persistent
      (spokeAssetKey address spoke ⟨market.hub_id, market.asset⟩))
  else none

theorem withdrawal_snapshot_agrees_with_admitted_storage
    (prepared : prepareWithdraw controller nftAt call authorize env args before =
      .ok (account, recipient, entries, ready)) :
    ∃ authorized read checked,
      authorize (PoolSupplyHost.pushAuthFrame before (args.invocation controller)) args.caller = .ok authorized ∧
      loadExistingSupplyAccount controller nftAt (GuestLedger.commitStorageFrame authorized.store) args.accountId =
        .ok (account, read) ∧
      ownerOrActiveDelegate controller read args.accountId args.caller account.owner = .ok (true, checked) ∧
      ∀ entry ∈ entries,
        withdrawalListingSnapshot controller call.address account.spoke entries
          (GuestLedger.commitStorageFrame ready.store) entry.action.hub_asset =
        Storage.valueAt checked (controller.storage.slot .persistent
          (spokeAssetKey call.address account.spoke ⟨entry.action.hub_asset.hub_id, entry.action.hub_asset.asset⟩)) := by
  obtain ⟨authorized, read, checked, _, _, _, auth, _, accountRead, rights, _, _, _, _, _, _, built, _, shape⟩ :=
    prepared_withdraw_uses_live_account prepared
  refine ⟨authorized, read, checked, auth, accountRead, rights, ?_⟩
  intro entry member
  have requested : entries.any (fun candidate => candidate.action.hub_asset.hub_id == entry.action.hub_asset.hub_id &&
      candidate.action.hub_asset.asset == entry.action.hub_asset.asset) = true :=
    List.any_eq_true.mpr ⟨entry, member, by simp⟩
  rw [withdrawalListingSnapshot, ite_eq_left requested, shape, GuestLedger.commit_untouched_storage]
  exact withdraw_entry_guards_preserve_listing_values built _

/-- A cache hit reuses the admitted bytes through both risk passes.
An uncached lookup uses the shared persistent read and its TTL policy. -/
def readWithdrawalListing (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (snapshot : controller_aeneas.types.HubAssetKey → Option RuntimeVal) : WithdrawListingReader :=
  fun requestedSpoke market ledger => do
    if requestedSpoke ≠ spoke then throw (.boundary (.hostError 0 310))
    let parse := fun value => (decodeSupplyListing value).mapError SupplyError.boundary
    match snapshot market with
    | some value =>
      let (config, _) ← parse value
      return (some config, ledger)
    | none =>
      let (value, stored) ← (readPersistent controller (GuestLedger.commitStorageFrame ledger.store)
        (spokeAssetKey address spoke ⟨market.hub_id, market.asset⟩) 518400 3110400).mapError .boundary
      let next := {ledger with store := GuestLedger.startStorageFrame stored}
      match value with
      | none => return (none, next)
      | some found =>
        let (config, _) ← parse found
        return (some config, next)

theorem withdrawal_listing_cache_hit_uses_admitted_row
    (hit : snapshot market = some value) (decoded : decodeSupplyListing value = .ok (config, cap)) :
    readWithdrawalListing controller address spoke snapshot spoke market ledger = .ok (some config, ledger) := by
  simp [readWithdrawalListing, hit, decoded, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]

theorem withdrawal_uncached_listing_uses_persistent_read
    (miss : snapshot market = none)
    (read : readPersistent controller (GuestLedger.commitStorageFrame ledger.store)
      (spokeAssetKey address spoke ⟨market.hub_id, market.asset⟩) 518400 3110400 = .ok (some value, after))
    (decoded : decodeSupplyListing value = .ok (config, cap)) :
    readWithdrawalListing controller address spoke snapshot spoke market ledger =
      .ok (some config, { ledger with store := GuestLedger.startStorageFrame after }) := by
  simp [readWithdrawalListing, miss, read, decoded, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]

private noncomputable def evaluateWithdrawRefreshHealth (load : RiskMarketLoader) (account : Account)
    (market : controller_aeneas.types.HubAssetKey) (position : controller_aeneas.types.AccountPosition)
    (config : controller_aeneas.types.AssetConfig) (cache : Cache) (ledger : GuestLedger.State) :
    Except SupplyError (Bool × Cache × GuestLedger.State) := do
  let replacement ← controllerResult (controller_aeneas.types.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
    { position with liquidation_threshold := config.liquidation_threshold })
  let supply ← controllerResult (aeneas_soroban_shim.Map.set account.supply_positions market replacement)
  let keys := (supply : List _).map Prod.fst ++ (account.borrow_positions : List _).map Prod.fst
  let (loaded, observed) ← (load keys cache ledger).mapError .boundary
  let (totals, valued) ← controllerResult (controller_aeneas.risk.totals.calculate_account_risk_totals
    cache.env loaded supply account.borrow_positions)
  let allowed ← controllerResult (controller_aeneas.risk.position_params.clears_refresh_health_gate totals.health_factor)
  return (allowed, valued, observed)

/-- Listed positions refresh immediately when the tuple cannot favor a
liquidator or the account has no debt. Otherwise the updated position is
valued with the proposed threshold through the linked portfolio reads. -/
noncomputable def decideWithdrawRisk (listing : WithdrawListingReader)
    (load : RiskMarketLoader) : WithdrawRiskDecision := fun account market position cache ledger => do
  let (config, read) ← listing account.spoke_id market ledger
  let some config := config | return (none, cache, read)
  let favors ← controllerResult (controller_aeneas.risk.position_params.favors_liquidator position config)
  if !favors || (account.borrow_positions : List _).isEmpty then
    return (some (config, true), cache, read)
  let (allowed, valued, observed) ← evaluateWithdrawRefreshHealth load account market position config cache read
  return (some (config, allowed), valued, observed)

theorem withdraw_refresh_health_uses_proposed_threshold
    (ran : evaluateWithdrawRefreshHealth load account market position config cache ledger =
      .ok (allowed, valued, observed)) :
    ∃ replacement supply loaded totals,
      controller_aeneas.types.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
        { position with liquidation_threshold := config.liquidation_threshold } = .ok replacement ∧
      aeneas_soroban_shim.Map.set account.supply_positions market replacement = .ok supply ∧
      load ((supply : List _).map Prod.fst ++ (account.borrow_positions : List _).map Prod.fst) cache ledger =
        .ok (loaded, observed) ∧
      controller_aeneas.risk.totals.calculate_account_risk_totals cache.env loaded supply account.borrow_positions =
        .ok (totals, valued) ∧
      controller_aeneas.risk.position_params.clears_refresh_health_gate totals.health_factor = .ok allowed := by
  unfold evaluateWithdrawRefreshHealth at ran
  obtain ⟨replacement, converted, ran⟩ := exceptSucceeded ran
  obtain ⟨supply, inserted, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨loaded, _⟩, read, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨totals, _⟩, calculated, ran⟩ := exceptSucceeded ran
  obtain ⟨_, tested, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨replacement, supply, loaded, totals, controller_result_accepted converted,
    controller_result_accepted inserted, exceptUnmap read, controller_result_accepted calculated,
    controller_result_accepted tested⟩

theorem withdraw_risk_decision_without_debt_skips_portfolio
    (debtFree : (account.borrow_positions : List _).isEmpty = true)
    (read : listing account.spoke_id market before = .ok (some config, after))
    (compared : controller_aeneas.risk.position_params.favors_liquidator position config = .ok favors) :
    decideWithdrawRisk listing load account market position cache before = .ok (some (config, true), cache, after) := by
  have comparison : controllerResult (controller_aeneas.risk.position_params.favors_liquidator position config) =
      .ok favors := by rw [compared]; rfl
  cases favors <;>
    simp [decideWithdrawRisk, read, comparison, debtFree, Bind.bind, Except.bind, Pure.pure, Except.pure]

noncomputable def refreshWithdrawPosition (decision : WithdrawRiskDecision) (account : Account)
    (market : controller_aeneas.types.HubAssetKey) (position : controller_aeneas.types.AccountPosition)
    (cache : Cache) (ledger : GuestLedger.State) :
    Except SupplyError (controller_aeneas.types.AccountPosition × Cache × GuestLedger.State) := do
  if position.scaled_amount = 0#i128 then return (position, cache, ledger)
  let (listing, refreshed, after) ← decision account market position cache ledger
  let some (config, permit) := listing | return (position, refreshed, after)
  let risk ← controllerResult (controller_aeneas.risk.position_params.refresh_listed_supply_params
    refreshed.env position config permit)
  return (risk, refreshed, after)

theorem withdraw_refresh_preserves_shares
    (ran : refreshWithdrawPosition decision account market position cache ledger = .ok (risk, updated, after)) :
    risk.scaled_amount = position.scaled_amount := by
  unfold refreshWithdrawPosition at ran
  split at ran
  · cases ran
    rfl
  · obtain ⟨⟨listing, _, _⟩, _, ran⟩ := exceptSucceeded ran
    cases listing with
    | none =>
      cases ran
      rfl
    | some config =>
      obtain ⟨config, permit⟩ := config
      obtain ⟨_, refreshed, ran⟩ := exceptSucceeded ran
      cases ran
      exact listed_supply_refresh_preserves_shares (controller_result_accepted refreshed)

def withdrawDelta (address : Nat → RuntimeVal) (market : controller_aeneas.types.HubAssetKey)
    (mutation : MutationResult) (position : controller_aeneas.types.AccountPosition) : RuntimeVal :=
  depositPositionDelta 2 market.hub_id (address market.asset) position.scaled_amount
    mutation.market_index.supply_index mutation.actual_amount position

/-- Apply a normal withdrawal mutation to the held position and the spoke
usage buffer, then record the same gross Pool amount in the event delta. -/
noncomputable def mergeWithdrawLeg (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : Env) (decision : WithdrawRiskDecision) (before : WithdrawMergeState)
    (leg : AssetSeizureEntry × MutationResult) : Except SupplyError WithdrawMergeState := do
  let (entry, mutation) := leg
  let market := entry.action.hub_asset
  let outcome ← controllerResult
    (controller_aeneas.positions.LegOutcome.Insts.CoreConvertFromShared0PoolPositionMutation.from mutation)
  let ((position, debit), indexed) ← controllerResult
    (controller_aeneas.positions.withdraw_settlement.prepare_withdraw_merge env before.account market outcome before.cache)
  let (store, usage) ← bufferCreditUsage controller address env before.account.spoke_id
    (GuestLedger.commitStorageFrame before.ledger.store, before.usage) ⟨⟨market.hub_id, market.asset⟩, .Supply, debit⟩
  let (risk, cache, after) ← refreshWithdrawPosition decision before.account market position indexed
    { before.ledger with store := GuestLedger.startStorageFrame store }
  let (account, finalCache) ← controllerResult
    (controller_aeneas.positions.withdraw_settlement.finish_withdraw_merge before.account .Withdraw market outcome risk cache)
  return ⟨account, finalCache, after, usage, before.events ++ [withdrawDelta address market mutation risk]⟩

theorem merge_withdraw_leg_uses_pool_mutation
    (ran : mergeWithdrawLeg controller address env decision before (entry, mutation) = .ok after) :
    let market := entry.action.hub_asset
    ∃ (old risk : controller_aeneas.types.AccountPosition) (debit : I128)
      (indexed : Cache) (store : GuestLedger.Store),
      controller_aeneas.positions.get_supply_position_or_panic env before.account market = .ok old ∧
      before.cache.put_market_index market mutation.market_index = .ok indexed ∧
      controller_aeneas.math.fp.Ray.checked_sub old.scaled_amount env mutation.position.scaled_amount = .ok debit ∧
      bufferCreditUsage controller address env before.account.spoke_id
        (GuestLedger.commitStorageFrame before.ledger.store, before.usage)
        ⟨⟨market.hub_id, market.asset⟩, .Supply, debit⟩ = .ok (store, after.usage) ∧
      refreshWithdrawPosition decision before.account market
        { old with scaled_amount := mutation.position.scaled_amount } indexed
        { before.ledger with store := GuestLedger.startStorageFrame store } =
          .ok (risk, after.cache, after.ledger) ∧
      risk.scaled_amount = mutation.position.scaled_amount ∧
      controller_aeneas.supply_position.update_or_remove_supply_position before.account market risk =
        .ok after.account ∧
      after.events = before.events ++ [withdrawDelta address market mutation risk] ∧
      controller_aeneas.positions.withdraw_settlement.prepare_withdraw_merge env before.account market
        ⟨mutation.position.scaled_amount, mutation.market_index, mutation.actual_amount⟩ before.cache =
        .ok (({ old with scaled_amount := mutation.position.scaled_amount }, debit), indexed) := by
  dsimp only
  unfold mergeWithdrawLeg at ran
  obtain ⟨outcome, converted, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨position, debit⟩, indexed⟩, prepared, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨store, usage⟩, buffered, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨risk, cache, ledger⟩, refreshed, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨account, finalCache⟩, finished, ran⟩ := exceptSucceeded ran
  cases ran
  have same := Result.ok_injective ((controller_result_accepted converted).symm.trans
    (withdrawal_outcome_exact mutation))
  subst outcome
  have extracted := controller_result_accepted prepared
  unfold controller_aeneas.positions.withdraw_settlement.prepare_withdraw_merge at extracted
  obtain ⟨old, positionRead, extracted⟩ := pl_bind_ok extracted
  obtain ⟨_, indexWrite, extracted⟩ := pl_bind_ok extracted
  obtain ⟨_, sharesBurned, extracted⟩ := pl_bind_ok extracted
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := Prod.mk.inj (Result.ok_injective extracted)
  have written := controller_result_accepted finished
  unfold controller_aeneas.positions.withdraw_settlement.finish_withdraw_merge at written
  obtain ⟨_, row, written⟩ := pl_bind_ok written
  simp only [context.Context.record_supply_position_update, bind_ok,
    Result.ok.injEq, Prod.mk.injEq] at written
  obtain ⟨rfl, rfl⟩ := written
  exact ⟨old, risk, _, _, store, positionRead, indexWrite, sharesBurned, buffered, refreshed,
    withdraw_refresh_preserves_shares refreshed, row, rfl, controller_result_accepted prepared⟩

/-- The debit applied by the Controller merge uses the same opening shares
that it submitted to Pool Withdraw. -/
def WithdrawDebitApplied (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : Env) (decision : WithdrawRiskDecision) (before : WithdrawMergeState)
    (legs : List (AssetSeizureEntry × MutationResult)) (leg : AssetSeizureEntry × MutationResult) : Prop :=
  let (entry, mutation) := leg
  let market := entry.action.hub_asset
  ∃ (prior applied : WithdrawMergeState) (debit : I128)
    (risk : controller_aeneas.types.AccountPosition) (store : GuestLedger.Store),
    (∃ earlier later, legs = earlier ++ leg :: later ∧
      earlier.foldlM (mergeWithdrawLeg controller address env decision) before = .ok prior) ∧
    mergeWithdrawLeg controller address env decision prior leg = .ok applied ∧
    debit.val = entry.action.position.scaled_amount.val - mutation.position.scaled_amount.val ∧
    bufferCreditUsage controller address env prior.account.spoke_id
      (GuestLedger.commitStorageFrame prior.ledger.store, prior.usage)
      ⟨⟨market.hub_id, market.asset⟩, .Supply, debit⟩ = .ok (store, applied.usage) ∧
    risk.scaled_amount = mutation.position.scaled_amount ∧
    controller_aeneas.supply_position.update_or_remove_supply_position prior.account market risk = .ok applied.account ∧
    (∀ old loaded, debit ≠ 0#i128 →
      ControllerLiquidationHost.loadCreditUsage controller address prior.account.spoke_id
        (GuestLedger.commitStorageFrame prior.ledger.store) prior.usage ⟨market.hub_id, market.asset⟩ =
        .ok (some old, loaded) →
      ∃ next,
        next.supplied_scaled_ray.val = old.supplied_scaled_ray.val - debit.val ∧
        next.borrowed_scaled_ray = old.borrowed_scaled_ray ∧
        MapModel.put GuestMap.compareKey prior.usage (positionKey address ⟨market.hub_id, market.asset⟩)
          (⟨market.hub_id, market.asset⟩, next) = .ok applied.usage)

private theorem fold_withdraw_preserves_untouched_shares
    {controller address env decision market} {before after : WithdrawMergeState}
    {legs : List (AssetSeizureEntry × MutationResult)}
    (ran : legs.foldlM (mergeWithdrawLeg controller address env decision) before = .ok after)
    (untouched : market ∉ legs.map (fun leg => leg.1.action.hub_asset)) :
    heldSupplyShares after.account market = heldSupplyShares before.account market := by
  induction legs generalizing before with
  | nil =>
    change Except.ok before = .ok after at ran
    rw [Except.ok.inj ran]
  | cons first tail ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨next, merged, tailRan⟩ := exceptSucceeded ran
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, written, _, _⟩ :=
      merge_withdraw_leg_uses_pool_mutation merged
    simp only [List.map_cons, List.mem_cons, not_or] at untouched
    rw [ih tailRan untouched.2]
    have kept := updated_supply_preserves_other_market (fun same => untouched.1 same.symm) written
    simp only [heldSupplyShares, kept]

private theorem fold_withdraw_debits_opening_shares
    {controller address env decision before after legs}
    (ran : legs.foldlM (mergeWithdrawLeg controller address env decision) before = .ok after)
    (distinct : (legs.map fun leg => leg.1.action.hub_asset).Nodup)
    (holdings : ∀ leg ∈ legs, ∃ raw,
      ControllerAeneas.Proofs.mapLookup before.account.supply_positions leg.1.action.hub_asset = some raw ∧
      leg.1.action.position.scaled_amount = raw.scaled_amount)
    (remaining : ∀ leg ∈ legs, 0 ≤ leg.2.position.scaled_amount.val ∧
      leg.2.position.scaled_amount.val ≤ leg.1.action.position.scaled_amount.val) :
    ∀ leg ∈ legs, WithdrawDebitApplied controller address env decision before legs leg ∧
      heldSupplyShares after.account leg.1.action.hub_asset = leg.2.position.scaled_amount := by
  induction legs generalizing before with
  | nil => simp
  | cons first tail ih =>
    simp only [List.foldlM_cons] at ran
    obtain ⟨next, merged, tailRan⟩ := exceptSucceeded ran
    obtain ⟨old, risk, debit, indexed, store, _, _, _, used, _, shares, written, _, prepared⟩ :=
      merge_withdraw_leg_uses_pool_mutation merged
    have unique := List.nodup_cons.mp distinct
    intro leg member
    rcases List.mem_cons.mp member with rfl | inTail
    · obtain ⟨raw, live, opening⟩ := holdings leg (by simp)
      obtain ⟨nonnegative, within⟩ := remaining leg (by simp)
      obtain ⟨_, expectedDebit, _, _, expected, _, amount, _⟩ :=
        ControllerAeneas.Proofs.prepare_withdraw_merge_exact env before.account leg.1.action.hub_asset
          ⟨leg.2.position.scaled_amount, leg.2.market_index, leg.2.actual_amount⟩ before.cache
          raw ⟨0#i128, 0#i128⟩ live nonnegative (opening ▸ within)
      have debitEq : debit = expectedDebit := congrArg (fun result : (_ × I128) × Cache => result.1.2)
        (Result.ok_injective (prepared.symm.trans expected))
      have recorded : debit.val = leg.1.action.position.scaled_amount.val - leg.2.position.scaled_amount.val := by
        rw [debitEq, amount, opening]
      have debitNonnegative : 0 ≤ debit.val := by rw [recorded]; exact sub_nonneg.mpr within
      refine ⟨⟨before, next, debit, risk, store, ⟨[], tail, rfl, rfl⟩, merged, recorded, used, shares, written, ?_⟩, ?_⟩
      · intro old loaded nonzero read
        obtain ⟨updated, supplied, borrowed, buffered, _⟩ :=
          ControllerLiquidationHost.credit_usage_existing_exit_exact nonzero debitNonnegative read used
        exact ⟨updated, supplied, borrowed, buffered⟩
      · exact (fold_withdraw_preserves_untouched_shares tailRan unique.1).trans
          ((updated_supply_has_scaled_shares written).trans shares)
    · have kept (item : AssetSeizureEntry × MutationResult) (included : item ∈ tail) :=
        ControllerAeneas.Proofs.updated_supply_preserves_other_market
          (fun eq => unique.1 (List.mem_map.mpr ⟨item, included, eq.symm⟩)) written
      obtain ⟨⟨prior, applied, charged, position, loaded, ⟨earlier, later, order, reached⟩,
        settled, amount, usage, scaled, persisted, accounted⟩, finalShares⟩ :=
        ih tailRan unique.2 (fun item included => by
          rw [kept item included]
          exact holdings item (List.mem_cons_of_mem _ included))
          (fun item included => remaining item (List.mem_cons_of_mem _ included)) leg inTail
      refine ⟨⟨prior, applied, charged, position, loaded, ⟨first :: earlier, later, ?_, ?_⟩,
        settled, amount, usage, scaled, persisted, accounted⟩, finalShares⟩
      · simp only [List.cons_append, order]
      · simp only [List.foldlM_cons, merged, Bind.bind, Except.bind]
        exact reached

noncomputable def mergeWithdrawBatch (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : Env) (decision : WithdrawRiskDecision) (before : WithdrawMergeState)
    (entries : List AssetSeizureEntry) (results : List MutationResult) : Except SupplyError WithdrawMergeState := do
  unless results.length = entries.length do throw (.boundary (.hostError 0 34))
  (entries.zip results).foldlM (mergeWithdrawLeg controller address env decision) before

private noncomputable def reconcileWithdraw (controller : GuestLedger.Context)
    (call : PoolCall) (env : Env) (decision : WithdrawRiskDecision)
    (account : ExistingSupplyAccount) (entries : List AssetSeizureEntry)
    (mutations : List MutationResult) (provisional : GuestLedger.State) :
    Except SupplyError (List Payment × WithdrawMergeState) := do
  let typed ← (decodeLoadedControllerAccount call.addressId account).mapError .boundary
  let merged ← mergeWithdrawBatch controller call.address env decision
    ⟨typed, ⟨env, [], []⟩, provisional, [], []⟩ entries mutations
  return ((entries.zip mutations).map fun (entry, mutation) =>
    (entry.action.hub_asset, mutation.actual_amount), merged)

private theorem reconcile_withdraw_books_opening_shares
    {controller call env decision account entries mutations provisional paid merged rows}
    (ran : reconcileWithdraw controller call env decision account entries mutations provisional = .ok (paid, merged))
    (canonical : ∀ value id, call.addressId value = some id → value = call.address id)
    (roundTrip : ∀ asset, call.addressId (call.address asset) = some asset)
    (ordered : GuestMap.Ordered account.positions)
    (held : List.Forall₂ (WithdrawEntryFromLedger call.address account) rows entries)
    (distinct : (rows.map Prod.fst).Nodup)
    (remaining : List.Forall₂ (fun entry mutation =>
      0 ≤ mutation.position.scaled_amount.val ∧
      mutation.position.scaled_amount.val ≤ entry.action.position.scaled_amount.val) entries mutations) :
    ∃ (opening : WithdrawMergeState),
      decodeLoadedControllerAccount call.addressId account = .ok opening.account ∧
      opening.ledger = provisional ∧
      (entries.zip mutations).foldlM (mergeWithdrawLeg controller call.address env decision) opening = .ok merged ∧
      ∀ leg ∈ entries.zip mutations,
        WithdrawDebitApplied controller call.address env decision opening (entries.zip mutations) leg ∧
        heldSupplyShares merged.account leg.1.action.hub_asset = leg.2.position.scaled_amount := by
  unfold reconcileWithdraw at ran
  obtain ⟨typed, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨_, mergedBatch, ran⟩ := exceptSucceeded ran
  cases ran
  unfold mergeWithdrawBatch at mergedBatch
  split at mergedBatch
  · have fromLedger : List.Forall₂ (fun entry row =>
        (∃ raw, ControllerAeneas.Proofs.mapLookup typed.supply_positions entry.action.hub_asset = some raw ∧
          entry.action.position.scaled_amount = raw.scaled_amount) ∧ entry.action.hub_asset = row.1)
        entries rows := by
      apply held.flip.imp
      rintro entry row ⟨stored, raw, read, parsed, rfl⟩
      exact ⟨⟨raw, decoded_account_reads_held_supply canonical roundTrip ordered (exceptUnmap decoded)
        row.1 read parsed, rfl⟩, rfl⟩
    obtain ⟨holdings, aligned⟩ := (List.forall₂_and_left _ _).mp fromLedger
    have sameMarkets : (entries.map fun entry => entry.action.hub_asset) = rows.map Prod.fst := by
      have same : List.Forall₂ Eq (entries.map fun entry => entry.action.hub_asset) (rows.map Prod.fst) :=
        List.forall₂_map_left_iff.mpr (List.forall₂_map_right_iff.mpr aligned)
      simpa only [List.forall₂_eq_eq_eq] using same
    have zipMarkets : ((entries.zip mutations).map fun leg => leg.1.action.hub_asset) =
        entries.map (fun entry => entry.action.hub_asset) := by
      change (entries.zip mutations).map ((fun entry : AssetSeizureEntry => entry.action.hub_asset) ∘ Prod.fst) = _
      rw [← List.map_map, List.map_fst_zip remaining.length_eq.le]
    refine ⟨_, exceptUnmap decoded, rfl, mergedBatch, fold_withdraw_debits_opening_shares mergedBatch ?_ ?_ ?_⟩
    · simpa only [zipMarkets, sameMarkets] using distinct
    · rintro ⟨entry, mutation⟩ member
      exact holdings entry (List.of_mem_zip member).1
    · rintro ⟨entry, mutation⟩ member
      exact List.forall₂_zip remaining member
  · contradiction

/-- Reconcile linked Pool payouts with the loaded Controller account.
The position and usage buffers are still provisional. -/
noncomputable def withdrawThroughMerge (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (env : Env) (decision : WithdrawRiskDecision)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    Except SupplyError (List Payment × WithdrawMergeState) := do
  let (account, entries, mutations, provisional) ← withdrawThroughPool controller nftAt call authorize env before wire
  reconcileWithdraw controller call env decision account entries mutations provisional

theorem withdraw_merge_uses_linked_results
    (ran : withdrawThroughMerge controller nftAt call authorize env decision before wire = .ok (paid, merged)) :
    ∃ account typed entries mutations provisional,
      withdrawThroughPool controller nftAt call authorize env before wire = .ok (account, entries, mutations, provisional) ∧
      decodeLoadedControllerAccount call.addressId account = .ok typed ∧
      entries.length = mutations.length ∧
      (entries.zip mutations).foldlM (mergeWithdrawLeg controller call.address env decision)
        ⟨typed, ⟨env, [], []⟩, provisional, [], []⟩ = .ok merged ∧
      paid = (entries.zip mutations).map (fun (entry, mutation) => (entry.action.hub_asset, mutation.actual_amount)) := by
  unfold withdrawThroughMerge reconcileWithdraw at ran
  obtain ⟨⟨account, entries, mutations, provisional⟩, pool, ran⟩ := exceptSucceeded ran
  obtain ⟨typed, converted, ran⟩ := exceptSucceeded ran
  obtain ⟨staged, reconciled, ran⟩ := exceptSucceeded ran
  cases ran
  unfold mergeWithdrawBatch at reconciled
  split at reconciled
  · rename_i same
    exact ⟨account, typed, entries, mutations, provisional, pool, exceptUnmap converted, same.symm, reconciled, rfl⟩
  · contradiction

/-- The post-Pool restamp and solvency check can read linked markets and
append risk deltas. It receives the merged account and has no usage buffer. -/
abbrev WithdrawPostRisk := Account → Cache → GuestLedger.State →
  Except SupplyError (Account × List RuntimeVal × GuestLedger.State)

abbrev WithdrawRestamp := Account → Cache → GuestLedger.State →
  Except SupplyError (Account × Cache × List RuntimeVal × GuestLedger.State)

open Classical in
/-- Restamp one held position using the production LTV and liquidation
parameter operation. On the first change, load indices for the original
portfolio before appending the parameter-update event. -/
noncomputable def restampWithdrawPosition (listing : WithdrawListingReader) (loadIndexes : RiskMarketLoader)
    (keys : List controller_aeneas.types.HubAssetKey)
    (state : Account × Cache × List RuntimeVal × GuestLedger.State)
    (market : controller_aeneas.types.HubAssetKey) (address : Nat → RuntimeVal) :
    Except SupplyError (Account × Cache × List RuntimeVal × GuestLedger.State) := do
  let (account, cache, events, ledger) := state
  let (listed, observed) ← listing account.spoke_id market ledger
  let some config := listed | return (account, cache, events, observed)
  let row ← controllerResult (aeneas_soroban_shim.Map.get account.supply_positions market)
  let some row := row | return (account, cache, events, observed)
  let position ← controllerResult (controller_aeneas.types.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw.from row)
  let favors ← controllerResult (controller_aeneas.risk.position_params.favors_liquidator position config)
  let restamped ← controllerResult (controller_aeneas.risk.position_params.refresh_listed_supply_params
    cache.env position config (!favors))
  if restamped = position then return (account, cache, events, observed)
  let updated ← controllerResult
    (controller_aeneas.supply_position.update_or_remove_supply_position account market restamped)
  let fetch : Except SupplyError (Cache × GuestLedger.State) :=
    if events.isEmpty then (loadIndexes keys cache observed).mapError .boundary else .ok (cache, observed)
  let (ready, after) ← fetch
  let (index, current) ← controllerResult (ready.cached_market_index market)
  let delta := depositPositionDelta 7 market.hub_id (address market.asset) restamped.scaled_amount
    index.supply_index 0#i128 restamped
  return (updated, current, events ++ [delta], after)

noncomputable def restampWithdrawPortfolio (listing : WithdrawListingReader) (loadIndexes : RiskMarketLoader)
    (address : Nat → RuntimeVal) : WithdrawRestamp := fun account cache ledger =>
  let supply := (account.supply_positions : List _).map Prod.fst
  let keys := supply ++ (account.borrow_positions : List _).map Prod.fst
  supply.foldlM (fun state market => restampWithdrawPosition listing loadIndexes keys state market address)
    (account, cache, [], ledger)

theorem withdraw_restamp_changes_only_risk_parameters
    (ran : restampWithdrawPosition listing loadIndexes keys (account, cache, events, ledger) market address =
      .ok (updated, current, deltas, after)) :
    (updated = account ∧ deltas = events) ∨
    ∃ config row position favors restamped index,
      aeneas_soroban_shim.Map.get account.supply_positions market = .ok (some row) ∧
      controller_aeneas.types.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw.from row =
        .ok position ∧
      controller_aeneas.risk.position_params.favors_liquidator position config = .ok favors ∧
      controller_aeneas.risk.position_params.refresh_listed_supply_params cache.env position config (!favors) =
        .ok restamped ∧
      restamped.scaled_amount = position.scaled_amount ∧
      controller_aeneas.supply_position.update_or_remove_supply_position account market restamped = .ok updated ∧
      deltas = events ++ [depositPositionDelta 7 market.hub_id (address market.asset)
        restamped.scaled_amount index 0#i128 restamped] := by
  unfold restampWithdrawPosition at ran
  obtain ⟨⟨listed, _⟩, _, ran⟩ := exceptSucceeded ran
  cases listed with
  | none =>
    cases ran
    exact .inl ⟨rfl, rfl⟩
  | some config =>
    obtain ⟨row, found, ran⟩ := exceptSucceeded ran
    cases row with
    | none =>
      cases ran
      exact .inl ⟨rfl, rfl⟩
    | some row =>
      obtain ⟨position, converted, ran⟩ := exceptSucceeded ran
      obtain ⟨favors, compared, ran⟩ := exceptSucceeded ran
      obtain ⟨restamped, refreshed, ran⟩ := exceptSucceeded ran
      split at ran
      · cases ran
        exact .inl ⟨rfl, rfl⟩
      · obtain ⟨_, written, ran⟩ := exceptSucceeded ran
        obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
        obtain ⟨⟨index, _⟩, _, ran⟩ := exceptSucceeded ran
        cases ran
        exact .inr ⟨config, row, position, favors, restamped, index.supply_index,
          controller_result_accepted found, controller_result_accepted converted,
          controller_result_accepted compared, controller_result_accepted refreshed,
          listed_supply_refresh_preserves_shares (controller_result_accepted refreshed),
          controller_result_accepted written, rfl⟩

theorem withdraw_restamp_preserves_account_balances
    (ran : restampWithdrawPortfolio listing loadIndexes address account cache ledger =
      .ok (updated, current, deltas, after)) :
    updated = { account with supply_positions := updated.supply_positions } ∧
      (∀ market, heldSupplyShares updated market = heldSupplyShares account market) ∧
      (((account.supply_positions : List _).map Prod.fst).Nodup →
        ((updated.supply_positions : List _).map Prod.fst).Nodup) := by
  have frame {stepKeys keys : List controller_aeneas.types.HubAssetKey}
      {input : Account × Cache × List RuntimeVal × GuestLedger.State}
      (read : stepKeys.foldlM (fun state market =>
        restampWithdrawPosition listing loadIndexes keys state market address) input =
        .ok (updated, current, deltas, after)) :
      updated = { input.1 with supply_positions := updated.supply_positions } ∧
        (∀ market, heldSupplyShares updated market = heldSupplyShares input.1 market) ∧
        (((input.1.supply_positions : List _).map Prod.fst).Nodup →
          ((updated.supply_positions : List _).map Prod.fst).Nodup) := by
    induction stepKeys generalizing input with
    | nil =>
      change Except.ok input = .ok (updated, current, deltas, after) at read
      rw [Except.ok.inj read]
      exact ⟨rfl, fun _ => rfl, id⟩
    | cons market tail ih =>
      rw [List.foldlM_cons] at read
      obtain ⟨old, cache, events, ledger⟩ := input
      obtain ⟨⟨next, nextCache, nextEvents, nextLedger⟩, step, read⟩ := exceptSucceeded read
      have later := ih read
      rcases withdraw_restamp_changes_only_risk_parameters step with ⟨rfl, _⟩ | changed
      · exact later
      · obtain ⟨_, row, position, _, _, _, found, converted, _, _, scaled, wrote, _⟩ := changed
        refine ⟨?_, ?_, fun unique => later.2.2 (updated_supply_preserves_unique_markets wrote unique)⟩
        · have identity := later.1
          rw [ControllerAeneas.Proofs.update_or_remove_supply_position_exact] at wrote
          obtain ⟨_, _, wrote⟩ := pl_bind_ok wrote
          obtain ⟨_, _, wrote⟩ := pl_bind_ok wrote
          rw [← Result.ok_injective wrote] at identity
          exact identity
        · intro query
          refine (later.2.1 query).trans ?_
          by_cases same : market = query
          · subst query
            have looked := Result.ok_injective ((ControllerAeneas.Proofs.map_get_eq _ _).symm.trans found)
            obtain ⟨_, original, unchanged, _⟩ := spec_imp_eq_ok (ControllerAeneas.Proofs.account_position_from_spec row)
            have positionShares := congrArg controller_aeneas.types.AccountPosition.scaled_amount
              (Result.ok_injective (converted.symm.trans original))
            rw [updated_supply_has_scaled_shares wrote, scaled, positionShares, unchanged, heldSupplyShares, looked]
            rfl
          · simp only [heldSupplyShares, updated_supply_preserves_other_market same wrote]
  exact frame ran

noncomputable def readMinimumWithdrawCollateral (controller : GuestLedger.Context) (ledger : GuestLedger.State) :
    Except SupplyError I128 :=
  match Storage.getContractData controller.storage (GuestLedger.commitStorageFrame ledger.store)
      .instance (.vector [.symbol "MinBorrowCollateralUsd".toUTF8]) with
  | .error .missingValue => controllerResult controller_aeneas.constants.production.shared.DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD
  | .error error => .error (.boundary (GuestStorage.errorTrap error))
  | .ok (.int128 .signed value) => .ok ⟨value⟩
  | .ok _ => .error (.boundary .typeMismatch)

noncomputable def checkWithdrawWholeCollateral (env : Env) (cache : Cache)
    (entry : controller_aeneas.types.HubAssetKey × controller_aeneas.types.AccountPositionRaw) :
    Except SupplyError Unit := do
  let position ← controllerResult (controller_aeneas.types.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw.from entry.2)
  let (feed, priced) ← controllerResult (cache.cached_price entry.1.asset)
  if controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val ≤ feed.asset_decimals.val then
    return ()
  let (index, _) ← controllerResult (priced.cached_market_index entry.1)
  let accrued ← controllerResult (controller_aeneas.math.fp.Ray.mul position.scaled_amount env index.supply_index)
  let units ← controllerResult (controller_aeneas.math.fp.Ray.to_asset_floor accrued env feed.asset_decimals)
  if units.val < 2 then throw (.boundary (.hostError 0 126))
  return ()

/-- Check the restamped account using linked market data and generated Rust
valuation. Debt-free accounts bypass the portfolio and collateral checks. -/
noncomputable def checkWithdrawSolvency (controller : GuestLedger.Context) (load : RiskMarketLoader)
    (account : Account) (cache : Cache) (ledger : GuestLedger.State) : Except SupplyError GuestLedger.State := do
  if (account.borrow_positions : List _).isEmpty then return ledger
  let keys := (account.supply_positions : List _).map Prod.fst ++ (account.borrow_positions : List _).map Prod.fst
  let (markets, observed) ← (load keys cache ledger).mapError .boundary
  let (totals, valued) ← controllerResult (controller_aeneas.risk.totals.calculate_account_risk_totals
    cache.env markets account.supply_positions account.borrow_positions)
  if totals.ltv_collateral.val < totals.total_debt.val then throw (.boundary (.hostError 0 100))
  if totals.health_factor.val < 10^18 then throw (.boundary (.hostError 0 100))
  let floor ← readMinimumWithdrawCollateral controller observed
  if floor.val ≠ 0 ∧ totals.ltv_collateral.val < floor.val then throw (.boundary (.hostError 0 126))
  (account.supply_positions : List _).forM (checkWithdrawWholeCollateral cache.env valued)
  return observed

theorem withdraw_solvency_checks_exact
    (ran : checkWithdrawSolvency controller load account cache ledger = .ok after) :
    ((account.borrow_positions : List _).isEmpty = true ∧ after = ledger) ∨
    ∃ markets totals valued floor,
      (account.borrow_positions : List _).isEmpty = false ∧
      load ((account.supply_positions : List _).map Prod.fst ++ (account.borrow_positions : List _).map Prod.fst)
        cache ledger = .ok (markets, after) ∧
      controller_aeneas.risk.totals.calculate_account_risk_totals
        cache.env markets account.supply_positions account.borrow_positions = .ok (totals, valued) ∧
      totals.total_debt.val ≤ totals.ltv_collateral.val ∧ 10^18 ≤ totals.health_factor.val ∧
      readMinimumWithdrawCollateral controller after = .ok floor ∧
      (floor.val = 0 ∨ floor.val ≤ totals.ltv_collateral.val) ∧
      ∀ row ∈ (account.supply_positions : List _), checkWithdrawWholeCollateral cache.env valued row = .ok () := by
  unfold checkWithdrawSolvency at ran
  split at ran
  · rename_i debtFree
    exact .inl ⟨debtFree, (Except.ok.inj ran).symm⟩
  · rename_i debt
    obtain ⟨⟨markets, _⟩, read, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨totals, valued⟩, valuedOk, ran⟩ := exceptSucceeded ran
    dsimp only at ran
    split at ran
    · contradiction
    rename_i covered
    split at ran
    · contradiction
    rename_i health
    obtain ⟨floor, floorRead, ran⟩ := exceptSucceeded ran
    split at ran
    · contradiction
    rename_i respectsFloor
    obtain ⟨⟨⟩, whole, ran⟩ := exceptSucceeded ran
    cases ran
    refine .inr ⟨markets, totals, valued, floor, by simpa using debt, exceptUnmap read,
      controller_result_accepted valuedOk, by omega, by omega, floorRead, by omega, ?_⟩
    generalize (account.supply_positions : List _) = rows at whole ⊢
    induction rows with
    | nil => simp
    | cons row rest ih =>
      change (checkWithdrawWholeCollateral cache.env valued row >>= fun _ =>
        List.forM rest (checkWithdrawWholeCollateral cache.env valued)) = .ok ⟨⟩ at whole
      obtain ⟨⟨⟩, first, tail⟩ := exceptSucceeded whole
      intro checked member
      rcases List.mem_cons.mp member with rfl | inRest
      · exact first
      · exact ih tail checked inRest

theorem withdraw_solvency_rejects_before_floor_read
    (debt : (account.borrow_positions : List _).isEmpty = false)
    (observed : load ((account.supply_positions : List _).map Prod.fst ++
      (account.borrow_positions : List _).map Prod.fst) cache ledger = .ok (markets, after))
    (valued : controller_aeneas.risk.totals.calculate_account_risk_totals
      cache.env markets account.supply_positions account.borrow_positions = .ok (totals, refreshed))
    (failed : totals.ltv_collateral.val < totals.total_debt.val ∨ totals.health_factor.val < 10^18) :
    checkWithdrawSolvency controller load account cache ledger = .error (.boundary (.hostError 0 100)) := by
  have loadOk : (load ((account.supply_positions : List _).map Prod.fst ++
      (account.borrow_positions : List _).map Prod.fst) cache ledger).mapError SupplyError.boundary =
        .ok (markets, after) := by rw [observed]; rfl
  have totalsOk : controllerResult (controller_aeneas.risk.totals.calculate_account_risk_totals
      cache.env markets account.supply_positions account.borrow_positions) = .ok (totals, refreshed) := by
    rw [valued]
    rfl
  by_cases insufficient : totals.ltv_collateral.val < totals.total_debt.val
  · simp only [checkWithdrawSolvency, debt, Bool.false_eq_true, ↓reduceIte, loadOk, totalsOk, insufficient,
      Bind.bind, Except.bind]
    rfl
  · have unhealthy := failed.resolve_left insufficient
    simp only [checkWithdrawSolvency, debt, Bool.false_eq_true, ↓reduceIte, loadOk, totalsOk, insufficient,
      unhealthy, Bind.bind, Except.bind]
    rfl

/-- The restamp boundary supplies the updated positions and risk deltas.
Solvency is checked here against that same account. -/
noncomputable def checkedWithdrawPostRisk (controller : GuestLedger.Context) (load : RiskMarketLoader)
    (restamp : Account → Cache → GuestLedger.State →
      Except SupplyError (Account × Cache × List RuntimeVal × GuestLedger.State)) : WithdrawPostRisk :=
  fun account cache ledger => do
    let (updated, refreshed, events, observed) ← restamp account cache ledger
    let after ← checkWithdrawSolvency controller load updated refreshed observed
    return (updated, events, after)

theorem checked_withdraw_post_risk_uses_restamped_account
    (ran : checkedWithdrawPostRisk controller load restamp account cache ledger = .ok (updated, events, after)) :
    ∃ refreshed observed, restamp account cache ledger = .ok (updated, refreshed, events, observed) ∧
      checkWithdrawSolvency controller load updated refreshed observed = .ok after := by
  unfold checkedWithdrawPostRisk at ran
  obtain ⟨⟨_, refreshed, _, observed⟩, restamped, ran⟩ := exceptSucceeded ran
  obtain ⟨_, solvent, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨refreshed, observed, restamped, solvent⟩

/-- Publish the Controller changes only after its post-Pool checks succeed.
An empty account uses the shared account removal and Position NFT burn. -/
noncomputable def finalizeWithdraw (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (nftCall : ControllerLiquidationHost.PositionNftCall) (check : WithdrawPostRisk)
    (accountId : U64) (metadata : ExistingSupplyAccount) (paid : List Payment) (merged : WithdrawMergeState) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let (account, riskEvents, checked) ← check merged.account merged.cache merged.ledger
  let usage ← (ControllerLiquidationHost.persistCreditUsageRows controller address account.spoke_id
    (merged.usage.map Prod.snd) (GuestLedger.commitStorageFrame checked.store)).mapError .storage
  let rows ← (ControllerLiquidationHost.encodePositionRows address supplyPositionVal account.supply_positions)
    |>.mapError .boundary
  let saved ← (persistSupplyPositionMap controller usage accountId rows).mapError .storage
  let persisted := { checked with store := GuestLedger.startStorageFrame saved }
  let cleanup : Except SupplyError GuestLedger.State :=
    if (account.supply_positions : List _).isEmpty && (account.borrow_positions : List _).isEmpty then
    ControllerLiquidationHost.removeCreditBorrowerAndBurn controller nftCall accountId persisted
    else .ok persisted
  let after ← cleanup
  let deltas := merged.events ++ riskEvents
  let published := if deltas.isEmpty then after else
    { after with events := after.events.push ⟨controller.contractId, supplyBatchTopics,
      positionBatchData accountId metadata.owner.value account.spoke_id metadata.mode deltas [], false⟩ }
  let (word, objects) ← (GuestInt256.encode published.objects (.vector (paid.map (sdkPaymentVal address))))
    |>.mapError .boundary
  return (word, closePoolFrame { published with objects })

theorem finalize_withdraw_checks_before_persisting
    (ran : finalizeWithdraw controller address nftCall check accountId metadata paid merged = .ok (word, final)) :
    ∃ (account : Account) (riskEvents : List RuntimeVal) (checked : GuestLedger.State)
      (usage : GuestLedger.Store) (rows : GuestMap.Entries) (saved : GuestLedger.Store)
      (after published : GuestLedger.State) (objects : GuestObjects.Table),
      check merged.account merged.cache merged.ledger = .ok (account, riskEvents, checked) ∧
      ControllerLiquidationHost.persistCreditUsageRows controller address account.spoke_id
        (merged.usage.map Prod.snd) (GuestLedger.commitStorageFrame checked.store) = .ok usage ∧
      ControllerLiquidationHost.encodePositionRows address supplyPositionVal account.supply_positions = .ok rows ∧
      persistSupplyPositionMap controller usage accountId rows = .ok saved ∧
      (let persisted := { checked with store := GuestLedger.startStorageFrame saved }
       if (account.supply_positions : List _).isEmpty && (account.borrow_positions : List _).isEmpty then
         ControllerLiquidationHost.removeCreditBorrowerAndBurn controller nftCall accountId persisted
       else .ok persisted) = .ok after ∧
      (let deltas := merged.events ++ riskEvents
       published = if deltas.isEmpty then after else
         { after with events := after.events.push ⟨controller.contractId, supplyBatchTopics,
           positionBatchData accountId metadata.owner.value account.spoke_id metadata.mode deltas [], false⟩ }) ∧
      GuestInt256.encode published.objects (.vector (paid.map (sdkPaymentVal address))) = .ok (word, objects) ∧
      final = closePoolFrame { published with objects } := by
  unfold finalizeWithdraw at ran
  obtain ⟨⟨account, deltas, checked⟩, solvent, ran⟩ := exceptSucceeded ran
  obtain ⟨usage, writtenUsage, ran⟩ := exceptSucceeded ran
  obtain ⟨rows, encodedRows, ran⟩ := exceptSucceeded ran
  obtain ⟨saved, writtenRows, ran⟩ := exceptSucceeded ran
  obtain ⟨after, clean, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨returned, objects⟩, encoded, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨account, deltas, checked, usage, rows, saved, after, _, objects, solvent,
    exceptUnmap writtenUsage, exceptUnmap encodedRows, exceptUnmap writtenRows, clean, rfl,
    exceptUnmap encoded, rfl⟩

private theorem withdraw_cleanup_keeps_saved_accounting
    {controller nftAt id rows usage saved address} {account : Account} {checked after : GuestLedger.State}
    (encoded : ControllerLiquidationHost.encodePositionRows address supplyPositionVal account.supply_positions = .ok rows)
    (wrote : persistSupplyPositionMap controller usage id rows = .ok saved)
    (cleaned : (let persisted := { checked with store := GuestLedger.startStorageFrame saved }
      if (account.supply_positions : List _).isEmpty && (account.borrow_positions : List _).isEmpty then
        ControllerLiquidationHost.removeCreditBorrowerAndBurn controller
          (ControllerSupplyCreation.callPositionNftBurn nftAt) id persisted
      else .ok persisted) = .ok after)
    (separate : ∀ nft, nftAt nft.contractId = some nft →
      controller.storage.currentContract ≠ nft.storage.currentContract) :
    let committed := GuestLedger.commitStorageFrame after.store
    Storage.valueAt committed (controller.storage.slot .persistent (supplyPositionsKey id)) =
      positionMapValue rows ∧
    ∀ market,
      let slot := controller.storage.slot .persistent (spokeUsageKey address account.spoke_id market)
      Storage.valueAt committed slot = Storage.valueAt usage slot := by
  dsimp only at cleaned
  have positionWrite := persisted_supply_positions_exact wrote
  have distinct (market : PoolSupplyHost.Key) :
      controller.storage.slot .persistent (spokeUsageKey address account.spoke_id market) ≠
        controller.storage.slot .persistent (supplyPositionsKey id) := by
    simp (config := {decide := true}) [Storage.Context.slot, spokeUsageKey, supplyPositionsKey, accountKey]
  split at cleaned
  · rename_i empty
    obtain ⟨_, nft, _, _, _, removed, _, registered, _, _, _, frame⟩ :=
      ControllerLiquidationHost.linked_credit_borrower_nft_removed cleaned separate
    constructor
    · have noSupply : (account.supply_positions : List _).isEmpty = true := (Bool.and_eq_true_iff.mp empty).1
      have null : (account.supply_positions : List _) = [] := by simpa using noSupply
      rw [null] at encoded
      change Except.ok [] = .ok rows at encoded
      cases encoded
      exact removed _ (by simp [ControllerLiquidationHost.borrowerAccountKeys])
    · intro market
      let slot := controller.storage.slot .persistent (spokeUsageKey address account.spoke_id market)
      have outside : slot ∉ (ControllerLiquidationHost.borrowerAccountKeys id).map
          (controller.storage.slot .persistent) := by
        simp (config := {decide := true}) [slot, ControllerLiquidationHost.borrowerAccountKeys,
          Storage.Context.slot, spokeUsageKey, supplyPositionsKey, borrowPositionsKey, accountKey]
      have kept := frame slot outside (separate nft registered) rfl
      rw [GuestLedger.commit_untouched_storage] at kept
      exact kept.trans (positionWrite.2 slot (distinct market))
  · cases cleaned
    simp only [GuestLedger.commit_untouched_storage]
    exact ⟨positionWrite.1, fun market => positionWrite.2 _ (distinct market)⟩

/-- Read the committed position value using the shared SDK map lookup and
row decoder. An absent account map is treated as an empty map. -/
def readStoredSupplyShares (address : Nat → RuntimeVal) (market : PoolSupplyHost.Key)
    (stored : Option RuntimeVal) : Except Trap I128 :=
  match stored with
  | none => oldSupplyPosition address [] market
  | some (.map values) =>
    oldSupplyPosition address (values.map fun (key, value) => (⟨key, none⟩, ⟨value, none⟩)) market
  | some _ => .error .typeMismatch

private theorem encoded_supply_shares_read_back
    {address : Nat → RuntimeVal} {addressId : RuntimeVal → Option Nat}
    {encoded} {account : Account}
    (roundTrip : ∀ id, addressId (address id) = some id)
    (unique : ((account.supply_positions : List _).map Prod.fst).Nodup)
    (written : ControllerLiquidationHost.encodePositionRows address supplyPositionVal
      account.supply_positions = .ok encoded)
    (market : controller_aeneas.types.HubAssetKey) :
    readStoredSupplyShares address ⟨market.hub_id, market.asset⟩ (positionMapValue encoded) =
      .ok (heldSupplyShares account market) := by
  classical
  let key := ControllerLiquidationHost.encodedPositionKey address
  have injective : Function.Injective (fun market => (key market).value) := by
    intro a b same
    simp [key, ControllerLiquidationHost.encodedPositionKey, positionKey] at same
    have asset := congrArg addressId same.1
    rw [roundTrip, roundTrip, Option.some.injEq] at asset
    have hub : a.hub_id = b.hub_id :=
      UScalar.eq_of_val_eq (by simpa only [U32.bv_toNat] using congrArg BitVec.toNat same.2)
    exact congrArg₂ controller_aeneas.types.HubAssetKey.mk hub asset
  have packed : readStoredSupplyShares address ⟨market.hub_id, market.asset⟩ (positionMapValue encoded) =
      oldSupplyPosition address encoded ⟨market.hub_id, market.asset⟩ := by
    by_cases empty : encoded.isEmpty = true
    · have nil : encoded = [] := by simpa using empty
      simp [nil, positionMapValue, readStoredSupplyShares]
    · rw [positionMapValue, ite_eq_right empty]
      exact congrArg (fun rows => oldSupplyPosition address rows ⟨market.hub_id, market.asset⟩)
        (ControllerLiquidationHost.encoded_position_rows_reconstruct written)
  rw [packed]
  unfold heldSupplyShares ControllerAeneas.Proofs.mapLookup
  cases found : (account.supply_positions : List _).find? (fun row => decide (row.1 = market)) with
  | none =>
    have missing : (key market).value ∉ (account.supply_positions : List _).map
        (fun row => (key row.1).value) := by
      intro member
      obtain ⟨row, included, matchKey⟩ := List.mem_map.mp member
      exact List.find?_eq_none.mp found row included (by simp [injective matchKey])
    exact old_supply_position_missing (ControllerLiquidationHost.encoded_position_rows_missing written missing)
  | some row =>
    have same : row.1 = market := by simpa using List.find?_some found
    have keys : ((account.supply_positions : List _).map (fun row => (key row.1).value)).Nodup := by
      simpa only [List.map_map, Function.comp_def] using unique.map injective
    have lookup := ControllerLiquidationHost.encoded_position_rows_lookup written keys
      (List.mem_of_find?_eq_some found)
    rw [same] at lookup
    exact old_supply_position_existing lookup

/-- Modeled withdrawal publication with explicit risk and NFT boundaries. -/
noncomputable def invokeControllerWithdraw (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (env : Env) (decision : WithdrawRiskDecision)
    (nftCall : ControllerLiquidationHost.PositionNftCall) (check : WithdrawPostRisk)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let args ← (decodeWithdrawArgs before.objects wire).mapError .boundary
  let (metadata, entries, mutations, provisional) ← withdrawArgsThroughPool controller nftAt call authorize env before args
  let (paid, merged) ← reconcileWithdraw controller call env decision metadata entries mutations provisional
  finalizeWithdraw controller call.address nftCall check args.accountId metadata paid merged

/-- Use the shared live price and index loader for post-Pool solvency and
the configured Position NFT for the empty-account burn. -/
noncomputable def invokeCheckedControllerWithdraw (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (env : Env)
    (oracle : ControllerLiquidationHost.CreditOracleCall)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let load := ControllerSupplyMarkets.loadSupplyRiskMarkets controller call.pool call.info
    call.address call.addressId oracle
  let indexes := ControllerSupplyMarkets.loadSupplyRiskIndexes controller call.pool call.info call.address call.addressId
  let args ← (decodeWithdrawArgs before.objects wire).mapError .boundary
  let (metadata, recipient, entries, ready) ← (prepareWithdraw controller nftAt call authorize env args before)
    |>.mapError .boundary
  let snapshot := withdrawalListingSnapshot controller call.address metadata.spoke entries
    (GuestLedger.commitStorageFrame ready.store)
  let listing := readWithdrawalListing controller call.address metadata.spoke snapshot
  let (mutations, provisional) ← invokeWithdrawChild call recipient false ready entries
  let (paid, merged) ← reconcileWithdraw controller call env (decideWithdrawRisk listing load)
    metadata entries mutations provisional
  finalizeWithdraw controller call.address (ControllerSupplyCreation.callPositionNftBurn nftAt)
    (checkedWithdrawPostRisk controller load (restampWithdrawPortfolio listing indexes call.address))
    args.accountId metadata paid merged

/-- A late rejection, including a solvency or NFT callback error, restores
the entry ledger and discards the provisional Pool payout in the model. -/
theorem controller_withdraw_failure_rolls_back
    (failed : invokeControllerWithdraw controller nftAt call authorize env decision nftCall check before wire =
      .error error) :
    Transaction.step (invokeControllerWithdraw controller nftAt call authorize env decision nftCall check)
      before wire = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem withdraw_solvency_failure_discards_pool_payout
    (staged : withdrawThroughMerge controller nftAt call authorize env decision before wire = .ok (paid, merged))
    (rejected : check merged.account merged.cache merged.ledger = .error error) :
    Transaction.step (invokeControllerWithdraw controller nftAt call authorize env decision nftCall check)
      before wire = (.error error, before) := by
  unfold withdrawThroughMerge at staged
  obtain ⟨⟨metadata, entries, mutations, provisional⟩, pool, mergedBatch⟩ := exceptSucceeded staged
  unfold withdrawThroughPool at pool
  obtain ⟨args, decoded, pool⟩ := exceptSucceeded pool
  apply controller_withdraw_failure_rolls_back
  simp [invokeControllerWithdraw, decoded, pool, mergedBatch, finalizeWithdraw, rejected, Bind.bind, Except.bind]

theorem controller_withdraw_settlement_or_rollback
    (controller : GuestLedger.Context) (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : PoolCall) (authorize : StellarAsset.Authorize) (env : Env) (decision : WithdrawRiskDecision)
    (nftCall : ControllerLiquidationHost.PositionNftCall) (check : WithdrawPostRisk)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    match Transaction.step (invokeControllerWithdraw controller nftAt call authorize env decision nftCall check)
      before wire with
    | (.error _, final) => final = before
    | (.ok word, final) =>
      ∃ (args : WithdrawArgs) (metadata : ExistingSupplyAccount) (paid : List Payment)
        (merged : WithdrawMergeState) (entries : List AssetSeizureEntry)
        (mutations : List MutationResult) (provisional : GuestLedger.State),
        decodeWithdrawArgs before.objects wire = .ok args ∧
        withdrawThroughPool controller nftAt call authorize env before wire =
          .ok (metadata, entries, mutations, provisional) ∧
        withdrawThroughMerge controller nftAt call authorize env decision before wire = .ok (paid, merged) ∧
        finalizeWithdraw controller call.address nftCall check args.accountId metadata paid merged =
          .ok (word, final) := by
  cases run : invokeControllerWithdraw controller nftAt call authorize env decision nftCall check before wire with
  | error error => rw [controller_withdraw_failure_rolls_back run]
  | ok outcome =>
    obtain ⟨word, final⟩ := outcome
    rw [Transaction.step_ok _ _ _ _ _ run]
    unfold invokeControllerWithdraw at run
    obtain ⟨args, decoded, run⟩ := exceptSucceeded run
    obtain ⟨⟨metadata, entries, mutations, provisional⟩, staged, run⟩ := exceptSucceeded run
    obtain ⟨⟨paid, merged⟩, reconciled, run⟩ := exceptSucceeded run
    have pool : withdrawThroughPool controller nftAt call authorize env before wire =
        .ok (metadata, entries, mutations, provisional) := by
      simp [withdrawThroughPool, decoded, staged, Bind.bind, Except.bind]
    have merge : withdrawThroughMerge controller nftAt call authorize env decision before wire = .ok (paid, merged) := by
      simp [withdrawThroughMerge, pool, reconciled, Bind.bind, Except.bind]
    exact ⟨args, metadata, paid, merged, entries, mutations, provisional, exceptUnmap decoded, pool, merge, run⟩

/-- Every successful linked withdrawal runs concrete risk checks after the
restamp. An empty account must also complete the configured NFT burn.
A failure anywhere restores the transaction entry ledger. -/
theorem checked_controller_withdraw_uses_live_solvency
    (controller : GuestLedger.Context) (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : PoolCall) (authorize : StellarAsset.Authorize) (env : Env)
    (oracle : ControllerLiquidationHost.CreditOracleCall)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    let load := ControllerSupplyMarkets.loadSupplyRiskMarkets controller call.pool call.info call.address call.addressId oracle
    let indexes := ControllerSupplyMarkets.loadSupplyRiskIndexes controller call.pool call.info call.address call.addressId
    match Transaction.step (invokeCheckedControllerWithdraw controller nftAt call authorize env oracle)
      before wire with
    | (.error _, final) => final = before
    | (.ok _, _) =>
      ∃ (args : WithdrawArgs) (metadata : ExistingSupplyAccount) (recipient : StellarAsset.Address)
        (entries : List AssetSeizureEntry) (ready : GuestLedger.State)
        (paid : List Payment) (merged : WithdrawMergeState) (account : Account)
        (refreshed : Cache) (riskEvents : List RuntimeVal) (observed checked burned : GuestLedger.State)
        (saved : GuestLedger.Store),
        let listing := readWithdrawalListing controller call.address metadata.spoke
          (withdrawalListingSnapshot controller call.address metadata.spoke entries (GuestLedger.commitStorageFrame ready.store))
        decodeWithdrawArgs before.objects wire = .ok args ∧
        prepareWithdraw controller nftAt call authorize env args before = .ok (metadata, recipient, entries, ready) ∧
        withdrawThroughMerge controller nftAt call authorize env (decideWithdrawRisk listing load) before wire =
          .ok (paid, merged) ∧
        restampWithdrawPortfolio listing indexes call.address merged.account merged.cache merged.ledger =
          .ok (account, refreshed, riskEvents, observed) ∧
        checkWithdrawSolvency controller load account refreshed observed = .ok checked ∧
        ((account.supply_positions : List _).isEmpty = true → (account.borrow_positions : List _).isEmpty = true →
          ControllerLiquidationHost.removeCreditBorrowerAndBurn controller
            (ControllerSupplyCreation.callPositionNftBurn nftAt) args.accountId
            { checked with store := GuestLedger.startStorageFrame saved } = .ok burned) := by
  dsimp only
  cases run : invokeCheckedControllerWithdraw controller nftAt call authorize env oracle before wire with
  | error error => rw [Transaction.step_error _ _ _ _ run]
  | ok outcome =>
    obtain ⟨word, final⟩ := outcome
    rw [Transaction.step_ok _ _ _ _ _ run]
    unfold invokeCheckedControllerWithdraw at run
    obtain ⟨args, decoded, run⟩ := exceptSucceeded run
    obtain ⟨⟨metadata, recipient, entries, ready⟩, prepared, run⟩ := exceptSucceeded run
    obtain ⟨⟨mutations, provisional⟩, pool, run⟩ := exceptSucceeded run
    obtain ⟨⟨paid, merged⟩, reconciled, finalized⟩ := exceptSucceeded run
    obtain ⟨account, events, checked, _, _, saved, burned, _, _, risk, _, _, _, cleanup, _⟩ :=
      finalize_withdraw_checks_before_persisting finalized
    obtain ⟨refreshed, observed, restamped, solvent⟩ := checked_withdraw_post_risk_uses_restamped_account risk
    refine ⟨args, metadata, recipient, entries, ready, paid, merged, account, refreshed, events, observed,
      checked, burned, saved, exceptUnmap decoded, exceptUnmap prepared, ?_, restamped, solvent, ?_⟩
    · simp [withdrawThroughMerge, withdrawThroughPool, withdrawArgsThroughPool, decoded, prepared, pool,
        reconciled, Bind.bind, Except.bind, Pure.pure, Except.pure]
    · intro noSupply noDebt
      simpa [noSupply, noDebt] using cleanup

/-- Each returned payout is backed by the share debit from the authorized
account. The Pool's remaining shares survive the risk refresh into the
published position map. A failure restores the transaction entry state. -/
theorem checked_controller_withdraw_payouts_or_rollback
    (controller : GuestLedger.Context) (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : PoolCall) (authorize : StellarAsset.Authorize) (env : Env)
    (oracle : ControllerLiquidationHost.CreditOracleCall)
    (before : GuestLedger.State) (wire : List GuestObjects.Word)
    (tracked : PoolSupplyHost.Key → Prop)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (roundTrip : ∀ asset, call.addressId (call.address asset) = some asset)
    (canonical : ∀ value id, call.addressId value = some id → value = call.address id)
    (nftSeparate : ∀ nft, nftAt nft.contractId = some nft →
      controller.storage.currentContract ≠ nft.storage.currentContract)
    (covered : PoolSupplyHost.MarketParamsCovered (PoolSupplyHost.marketAccountingView call.pool.storage)
      call.address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant
      (PoolSupplyHost.marketAccountingView call.pool.storage) call.info.timestamp call.address call.addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    match Transaction.step (invokeCheckedControllerWithdraw controller nftAt call authorize env oracle)
      before wire with
    | (.error _, final) => final = before
    | (.ok word, final) =>
      ∃ (args : WithdrawArgs) (account : ExistingSupplyAccount) (recipient : StellarAsset.Address) (rows : List Payment)
        (ready : GuestLedger.State) (opening merged : WithdrawMergeState)
        (entries : List AssetSeizureEntry)
        (payments : List (PoolSupplyHost.StagedWithdrawLeg × GuestLedger.State)),
        let mutations := payments.map (fun payment => mutationResult payment.1.outcome.mutation)
        let listing := readWithdrawalListing controller call.address account.spoke
          (withdrawalListingSnapshot controller call.address account.spoke entries (GuestLedger.commitStorageFrame ready.store))
        let load := ControllerSupplyMarkets.loadSupplyRiskMarkets controller call.pool call.info call.address call.addressId oracle
        let indexes := ControllerSupplyMarkets.loadSupplyRiskIndexes controller call.pool call.info call.address call.addressId
        let legs := entries.zip mutations
        decodeWithdrawArgs before.objects wire = .ok args ∧
        prepareWithdraw controller nftAt call authorize env args before = .ok (account, recipient, entries, ready) ∧
        recipient ≠ .contract call.pool.contractId ∧
        List.Forall₂ (WithdrawEntryFromLedger call.address account) rows entries ∧
        List.Forall₂ (fun entry => PoolSupplyHost.WithdrawPaymentFor call.pool call.address call.tokens
          recipient false ⟨poolAction entry.action, entry.protocol_fee⟩) entries payments ∧
        decodeLoadedControllerAccount call.addressId account = .ok opening.account ∧
        invokeWithdrawChild call recipient false ready entries = .ok (mutations, opening.ledger) ∧
        legs.foldlM (mergeWithdrawLeg controller call.address env (decideWithdrawRisk listing load)) opening = .ok merged ∧
        (∀ leg ∈ legs,
          WithdrawDebitApplied controller call.address env (decideWithdrawRisk listing load) opening legs leg) ∧
        finalizeWithdraw controller call.address (ControllerSupplyCreation.callPositionNftBurn nftAt)
          (checkedWithdrawPostRisk controller load (restampWithdrawPortfolio listing indexes call.address))
          args.accountId account (legs.map fun (entry, mutation) => (entry.action.hub_asset, mutation.actual_amount))
          merged = .ok (word, final) ∧
        (∃ (restamped : Account) (storedRows : GuestMap.Entries) (checked : GuestLedger.State)
            (riskEvents : List RuntimeVal),
          checkedWithdrawPostRisk controller load (restampWithdrawPortfolio listing indexes call.address)
            merged.account merged.cache merged.ledger = .ok (restamped, riskEvents, checked) ∧
          (∀ leg ∈ legs,
            let market := leg.1.action.hub_asset
            heldSupplyShares restamped market = leg.2.position.scaled_amount ∧
            readStoredSupplyShares call.address ⟨market.hub_id, market.asset⟩
              (Storage.valueAt (GuestLedger.commitStorageFrame final.store)
                (controller.storage.slot .persistent (supplyPositionsKey args.accountId))) =
              .ok leg.2.position.scaled_amount) ∧
          ControllerLiquidationHost.encodePositionRows call.address supplyPositionVal
            restamped.supply_positions = .ok storedRows ∧
          Storage.valueAt (GuestLedger.commitStorageFrame final.store)
            (controller.storage.slot .persistent (supplyPositionsKey args.accountId)) = positionMapValue storedRows ∧
          ∀ market,
            let slot := controller.storage.slot .persistent (spokeUsageKey call.address restamped.spoke_id market)
            Storage.valueAt (GuestLedger.commitStorageFrame final.store) slot =
              spokeUsageValueAfter controller call.address restamped.spoke_id slot
                (Storage.valueAt (GuestLedger.commitStorageFrame checked.store) slot) (merged.usage.map Prod.snd)) ∧
        GuestInt256.decode final.objects word = .ok (.vector
          ((legs.map fun (entry, mutation) => (entry.action.hub_asset, mutation.actual_amount)).map (sdkPaymentVal call.address))) := by
  cases run : invokeCheckedControllerWithdraw controller nftAt call authorize env oracle before wire with
  | error error => rw [Transaction.step_error _ _ _ _ run]
  | ok outcome =>
    obtain ⟨word, final⟩ := outcome
    rw [Transaction.step_ok _ _ _ _ _ run]
    unfold invokeCheckedControllerWithdraw at run
    obtain ⟨args, decoded, run⟩ := exceptSucceeded run
    obtain ⟨⟨metadata, recipient, entries, ready⟩, prepared, run⟩ := exceptSucceeded run
    obtain ⟨⟨mutations, provisional⟩, pool, run⟩ := exceptSucceeded run
    obtain ⟨⟨paid, merged⟩, reconciled, finalized⟩ := exceptSucceeded run
    obtain ⟨authorized, read, checked, _, rows, store, auth, _, accountRead, rights, _, _, _, distinct,
      _, grouped, built, held, readyState⟩ := prepared_withdraw_uses_live_account (exceptUnmap prepared)
    have same : PoolSupplyHost.PoolRowsPreserved (PoolSupplyHost.marketAccountingView call.pool.storage)
        call.address before ready := by
      apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
      intro slot _ _
      rw [readyState, GuestLedger.commit_untouched_storage]
      exact (withdraw_entry_guards_preserve_listing_values built slot).trans
        ((manager_check_preserves_values rights slot).trans
          (((loaded_existing_supply_effects accountRead).2 slot).trans
            (by rw [authFrame _ _ _ auth]; rfl)))
    obtain ⟨payments, returned, ordered⟩ :=
      ControllerLiquidationHost.withdraw_child_accounts_payments .ledger tracked pool
        (fun entry _ => roundTrip entry.action.hub_asset.asset)
        (.inr (covered.of_params_frame fun key => (same key).1))
        (fun key member => same.invariant (healthy key member))
    have remaining : List.Forall₂ (fun entry mutation =>
        0 ≤ mutation.position.scaled_amount.val ∧
        mutation.position.scaled_amount.val ≤ entry.action.position.scaled_amount.val) entries mutations := by
      rw [returned, List.forall₂_map_right_iff]
      apply ordered.imp
      rintro entry payment ⟨_, _, _, _, _, _, payout⟩
      exact ⟨payout.1, payout.2.1⟩
    obtain ⟨opening, typed, fromPool, folded, debits⟩ := reconcile_withdraw_books_opening_shares
      reconciled canonical roundTrip (loaded_existing_supply_effects accountRead).1 held
      (aggregate_supply_success_exact grouped).2.2.1 remaining
    have paidEq : paid = (entries.zip mutations).map
        (fun (entry, mutation) => (entry.action.hub_asset, mutation.actual_amount)) := by
      unfold reconcileWithdraw at reconciled
      obtain ⟨_, _, reconciled⟩ := exceptSucceeded reconciled
      obtain ⟨_, _, reconciled⟩ := exceptSucceeded reconciled
      cases reconciled
      rfl
    obtain ⟨restamped, riskEvents, checked, _, storedRows, _, after, published, objects, accepted, usageWritten, packed, written,
      cleaned, publishedEq, encoded, finished⟩ :=
      finalize_withdraw_checks_before_persisting finalized
    obtain ⟨_, _, risk, _⟩ := checked_withdraw_post_risk_uses_restamped_account accepted
    refine ⟨args, metadata, recipient, rows, ready, opening, merged, entries, payments,
      exceptUnmap decoded, exceptUnmap prepared, distinct, held, ordered,
      typed, ?_, ?_, ?_, ?_, ?_, ?_⟩
    · simpa only [← returned, fromPool] using pool
    · simpa only [← returned] using folded
    · rw [← returned]
      exact fun leg member => (debits leg member).1
    · simpa only [← returned, ← paidEq] using finalized
    · have storage := withdraw_cleanup_keeps_saved_accounting packed written cleaned nftSeparate
      have same : final.store = after.store := by
        rw [finished]
        change published.store = after.store
        rw [publishedEq]
        split <;> rfl
      have unique := decoded_account_has_unique_supply_markets canonical
        (loaded_existing_supply_effects accountRead).1 typed
      have mergedUnique := PoolSupplyHost.except_foldlM_preserves
        (relation := fun input output : WithdrawMergeState =>
          ((input.account.supply_positions : List _).map Prod.fst).Nodup →
          ((output.account.supply_positions : List _).map Prod.fst).Nodup)
        (fun _ => id) (fun first second clean => second (first clean)) (by
          intro _ _ _ step
          obtain ⟨_, _, _, _, _, _, _, _, _, _, _, updated, _, _⟩ := merge_withdraw_leg_uses_pool_mutation step
          exact updated_supply_preserves_unique_markets updated) folded unique
      have retained := withdraw_restamp_preserves_account_balances risk
      refine ⟨restamped, storedRows, checked, riskEvents, accepted, ?_, packed, ?_, ?_⟩
      · rw [← returned]
        intro leg member
        have shares := (retained.2.1 _).trans (debits leg member).2
        refine ⟨shares, ?_⟩
        rw [same, storage.1,
          encoded_supply_shares_read_back roundTrip (retained.2.2 mergedUnique) packed, shares]
      · rw [same]
        exact storage.1
      · intro market
        change Storage.valueAt (GuestLedger.commitStorageFrame final.store) _ = _
        rw [same]
        exact (storage.2 market).trans (persisted_spoke_usage_batch_values usageWritten _)
    · rw [finished, ← returned, ← paidEq]
      exact PoolSupplyHost.encoded_vector_decodes published.objects objects _ word encoded

end LendingVerification.ControllerWithdrawHost
