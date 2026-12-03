import NativeStorageHas.HostSetup
import SorobanLean.Host.NativeDispatchArguments
import SorobanLean.Host.NativeScValConversion
import SorobanLean.Host.MeteredClassicAuth
import ControllerSupplySdk
import NativePoolSupplyAccounting
import NativeSupplyNonceRuntime
import NativeControllerStorage

namespace LendingVerification.NativeControllerSupply

open Aeneas.Std SorobanLean.Host
open SorobanLean.Wasm (Trap)
open ControllerSupplyHost
open PoolSupplyHost (Entry Mutation SupplyError)

abbrev Metered := ExceptT SupplyError (StateM Budget.Meter)
abbrev PoolOwnerGate := GuestLedger.State → Metered GuestAuth.State

private def unchangedMeter (result : Except SupplyError α) : Metered α :=
  ExceptT.mk fun meter => (result, meter)

private def boundary (result : Except Trap α) : Metered α :=
  unchangedMeter (result.mapError .boundary)

theorem run_bind (first : Metered α) (next : α → Metered β) (before : Budget.Meter) :
    (first >>= next).run before =
      match first.run before with
      | (.ok value, reached) => (next value).run reached
      | (.error error, reached) => (.error error, reached) := by
  rcases done : first.run before with ⟨status, nextMeter⟩
  change first before = (status, nextMeter) at done
  cases status <;> simp [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk,
    StateT.bind, StateT.pure, Pure.pure, done]

private theorem run_except_bind (first : Metered α) (next : α → Metered β) (before : Budget.Meter) :
    (ExceptT.bind first next).run before =
      match first.run before with
      | (.ok value, reached) => (next value).run reached
      | (.error failure, reached) => (.error failure, reached) :=
  run_bind first next before

private theorem run_boundary (result : Except Trap α) (meter : Budget.Meter) :
    (boundary result).run meter = (result.mapError .boundary, meter) := rfl

private theorem run_unchanged (result : Except SupplyError α) (meter : Budget.Meter) :
    (unchangedMeter result).run meter = (result, meter) := rfl

private theorem run_pure (value : α) (meter : Budget.Meter) :
    (pure value : Metered α).run meter = (.ok value, meter) := rfl

private theorem run_throw (error : SupplyError) (meter : Budget.Meter) :
    (throw error : Metered α).run meter = (.error error, meter) := rfl

private theorem metered_succeeded {first : Metered α} {next : α → Metered β}
    (ran : (first >>= next).run meter = (.ok result, charged)) :
    ∃ value reached, first.run meter = (.ok value, reached) ∧ (next value).run reached = (.ok result, charged) := by
  rw [run_bind] at ran
  rcases step : first.run meter with ⟨outcome, reached⟩
  rw [step] at ran
  cases outcome with
  | error err => cases ran
  | ok value => exact ⟨value, reached, rfl, ran⟩

private theorem boundary_succeeded {result : Except Trap α}
    (ran : (boundary result).run meter = (.ok value, charged)) :
    result = .ok value ∧ meter = charged := by
  cases result with
  | error err => cases ran
  | ok observed => cases ran; exact ⟨rfl, rfl⟩

structure PoolCall where
  legs : List NativePoolSupplyAccounting.Leg
  returned : RuntimeVal
  state : GuestLedger.State

private def poolBatch (ctx : NativePoolSupplyAccounting.Context) (values : List RuntimeVal)
    (before : NativeSupplyStorage.CachedPoolEffects) :
    Metered (List NativePoolSupplyAccounting.Leg × NativeSupplyStorage.CachedPoolEffects) :=
  ExceptT.mk fun meter =>
    let (result, after, charged) := (NativePoolSupplyAccounting.runBatch ctx values).run (before, meter)
    (result.map fun legs => (legs, after), charged)

structure PreparedPoolCall where
  values : List RuntimeVal
  state : GuestLedger.State

def preparePoolCall (ctx : NativePoolSupplyAccounting.Context) (entries : List Entry)
    (before : GuestLedger.State) : Except SupplyError PreparedPoolCall := do
  let args := .vector (entries.map (PoolSupplyHost.entryVal ctx.address))
  let (wire, objects) ← (GuestInt256.encode before.objects args).mapError .boundary
  let child := PoolSupplyHost.pushAuthFrame { before with objects } ⟨ctx.ledger.contractId, "supply", [args]⟩
  let values ← (PoolSupplyHost.readBatchArgument child.objects wire).mapError .boundary
  let qualified ← (PoolSupplyHost.authorizeOwner ctx.ledger.storage
    (GuestLedger.commitStorageFrame child.store) ⟨child.auth, child.objects⟩).mapError .boundary
  let renewed ← PoolSupplyHost.renewPoolSupplyInstance ctx.ledger
    {child with auth := qualified.auth, objects := qualified.objects}
  return ⟨values, renewed⟩

/-- Encoding the typed entries determines the exact Supply authorization
frame. An owner rejection at that frame skips instance renewal. -/
theorem prepare_pool_call_owner_rejects
    (encoded : GuestInt256.encode before.objects (.vector (entries.map (PoolSupplyHost.entryVal ctx.address))) =
      .ok (wire, objects))
    (rejected : PoolSupplyHost.authorizeOwner ctx.ledger.storage
      (GuestLedger.commitStorageFrame before.store)
      ⟨before.auth.pushFrame ⟨ctx.ledger.contractId, "supply",
        [.vector (entries.map (PoolSupplyHost.entryVal ctx.address))]⟩, objects⟩ = .error error) :
    preparePoolCall ctx entries before = .error (.boundary error) := by
  have decoded := PoolSupplyHost.encoded_vector_decodes _ _ _ _ encoded
  simp [preparePoolCall, encoded, PoolSupplyHost.pushAuthFrame, PoolSupplyHost.readBatchArgument, decoded,
    rejected, Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure]

theorem prepare_pool_call_missing_owner
    (encoded : GuestInt256.encode before.objects (.vector (entries.map (PoolSupplyHost.entryVal ctx.address))) =
      .ok (wire, objects))
    (missing : Storage.getContractData ctx.ledger.storage (GuestLedger.commitStorageFrame before.store)
      .instance (.vector [.symbol "Owner".toUTF8]) = .error .missingValue) :
    preparePoolCall ctx entries before = .error (.boundary (.hostError 0 2100)) :=
  prepare_pool_call_owner_rejects encoded (PoolSupplyHost.authorize_owner_missing missing)

def PreparedPoolCall.withCache (prepared : PreparedPoolCall)
    (cache : NativeSupplyStorage.PoolDecodedCache) : NativeSupplyStorage.CachedPoolEffects :=
  ⟨⟨⟨GuestLedger.commitStorageFrame prepared.state.store, prepared.state.events⟩,
    prepared.state.contractTtl⟩, cache⟩

def finishPoolCall (renewed : GuestLedger.State) (legs : List NativePoolSupplyAccounting.Leg)
    (after : NativeSupplyStorage.CachedPoolEffects) : Except Trap PoolCall := do
  let (output, outputObjects) ← PoolSupplyHost.encodeReturn renewed.objects (legs.map fun leg => leg.result.1)
  let returned ← GuestInt256.decode outputObjects output
  let state := PoolSupplyHost.popSignedFrame {renewed with
    store := GuestLedger.startStorageFrame after.effects.accounting.store
    contractTtl := after.effects.contractTtl
    events := after.effects.accounting.events
    auth := renewed.auth.popFrame
    objects := outputObjects }
  return ⟨legs, returned, state⟩

open NativeStorageProtocol28.NativeStorageHas in
/-- Use the native instance-map lookup for the Pool owner in this frame. -/
def readMeteredPoolOwner (costs : Budget.Schedule) (compareKey : NativeSupplyStorage.InstanceComparison)
    (converted : GuestLedger.State → Budget.Meter → Except Code.host.error.HostError
      NativeSupplyStorage.InstanceRows × Budget.Meter)
    (cached : GuestLedger.State → Option NativeSupplyStorage.InstanceRows)
    (child : GuestLedger.State) : Metered GuestAuth.State :=
  ExceptT.mk fun meter =>
    let (result, charged) := NativeSupplyStorage.runPoolOwnerGate costs compareKey
      (converted child) (cached child) ⟨child.auth, child.objects⟩ meter
    (result.mapError .boundary, charged)

open NativeStorageProtocol28.NativeStorageHas in
def renewMeteredPoolInstance (ctx : NativePoolSupplyAccounting.Context) (state : GuestLedger.State) :
    Metered GuestLedger.State :=
  ExceptT.mk fun meter =>
    let clock : StorageMutation.TtlClock := ⟨⟨ctx.ledger.time.sequence.toBitVec⟩, ctx.maxEntryTtl⟩
    let (result, reached) := (NativeSupplyStorage.renewPoolExecutableRows ctx.costs ctx.storageEffects
      ctx.admission clock ctx.depth ctx.compareRemaining ctx.contract).run meter
    (result.map (NativeSupplyStorage.publishPoolExecutableRenewal ctx.ledger state) |>.mapError .boundary, reached)

private def preparePoolCallWithOwnerGate (ctx : NativePoolSupplyAccounting.Context) (entries : List Entry)
    (before : GuestLedger.State) (ownerGate : PoolOwnerGate) :
    Metered PreparedPoolCall := do
  let args := .vector (entries.map (PoolSupplyHost.entryVal ctx.address))
  let (wire, objects) ← boundary (GuestInt256.encode before.objects args)
  let child := PoolSupplyHost.pushAuthFrame { before with objects } ⟨ctx.ledger.contractId, "supply", [args]⟩
  let values ← boundary (PoolSupplyHost.readBatchArgument child.objects wire)
  let qualified ← ownerGate child
  let renewed ← renewMeteredPoolInstance ctx
    {child with auth := qualified.auth, objects := qualified.objects}
  return ⟨values, renewed⟩

/-- The selected preparation path threads the meter from owner authorization
and instance renewal into the child batch. -/
def preparePoolCallMetered (ctx : NativePoolSupplyAccounting.Context) (entries : List Entry)
    (before : GuestLedger.State) (ownerGate : Option PoolOwnerGate) : Metered PreparedPoolCall :=
  match ownerGate with
  | none => unchangedMeter (preparePoolCall ctx entries before)
  | some gate => preparePoolCallWithOwnerGate ctx entries before gate

/-- SDK argument decoding, stored-owner authorization and instance renewal
precede the metered batch. The Controller receives the encoded child result
through its updated object table. -/
def callPool (ctx : NativePoolSupplyAccounting.Context) (entries : List Entry)
    (before : GuestLedger.State) (cache : NativeSupplyStorage.PoolDecodedCache)
    (ownerGate : Option PoolOwnerGate := none) : Metered PoolCall := do
  let prepared ← preparePoolCallMetered ctx entries before ownerGate
  let (legs, after) ← poolBatch ctx prepared.values (prepared.withCache cache)
  boundary (finishPoolCall prepared.state legs after)

theorem pool_batch_failure_stops_call
    (prepared : (preparePoolCallMetered ctx entries before ownerGate).run start = (.ok staged, batchMeter))
    (failed : (NativePoolSupplyAccounting.runBatch ctx staged.values).run
      (staged.withCache cache, batchMeter) = (.error error, after, charged)) :
    (callPool ctx entries before cache ownerGate).run start = (.error error, charged) := by
  have stopped : (poolBatch ctx staged.values (staged.withCache cache)).run batchMeter =
      (.error error, charged) := by
    change (match (NativePoolSupplyAccounting.runBatch ctx staged.values).run (staged.withCache cache, batchMeter) with
      | (result, state, next) => (result.map (fun legs => (legs, state)), next)) = _
    rw [failed]
    rfl
  simp only [callPool, run_bind, prepared, stopped]

theorem pool_preparation_failure_stops_call
    (failed : preparePoolCall ctx entries before = .error error) :
    (callPool ctx entries before cache).run meter = (.error error, meter) := by
  simp only [callPool, preparePoolCallMetered, run_bind, run_unchanged, failed]

theorem metered_pool_owner_rejection_stops_call
    (encoded : GuestInt256.encode before.objects (.vector (entries.map (PoolSupplyHost.entryVal ctx.address))) =
      .ok (wire, objects))
    (denied : let args := .vector (entries.map (PoolSupplyHost.entryVal ctx.address))
      let child := PoolSupplyHost.pushAuthFrame { before with objects } ⟨ctx.ledger.contractId, "supply", [args]⟩
      (gate child).run meter = (.error error, charged)) :
    (callPool ctx entries before cache (some gate)).run meter = (.error error, charged) := by
  have decoded := PoolSupplyHost.encoded_vector_decodes _ _ _ _ encoded
  have argument : PoolSupplyHost.readBatchArgument objects wire =
      .ok (entries.map (PoolSupplyHost.entryVal ctx.address)) := by
    simp [PoolSupplyHost.readBatchArgument, decoded, Bind.bind, Except.bind, Pure.pure, Except.pure]
  simp only [callPool, preparePoolCallMetered, preparePoolCallWithOwnerGate, run_bind, run_boundary, encoded, Except.mapError,
    PoolSupplyHost.pushAuthFrame, argument] at ⊢
  simp only [PoolSupplyHost.pushAuthFrame] at denied
  rw [denied]

theorem metered_pool_instance_renewal_rejection_stops_call
    (encoded : GuestInt256.encode before.objects (.vector (entries.map (PoolSupplyHost.entryVal ctx.address))) =
      .ok (wire, objects))
    (authorized : let args := .vector (entries.map (PoolSupplyHost.entryVal ctx.address))
      let child := PoolSupplyHost.pushAuthFrame { before with objects } ⟨ctx.ledger.contractId, "supply", [args]⟩
      (gate child).run meter = (.ok owner, afterOwner))
    (denied : let args := .vector (entries.map (PoolSupplyHost.entryVal ctx.address))
      let child := PoolSupplyHost.pushAuthFrame { before with objects } ⟨ctx.ledger.contractId, "supply", [args]⟩
      (renewMeteredPoolInstance ctx {child with auth := owner.auth, objects := owner.objects}).run afterOwner =
        (.error error, charged)) :
    (callPool ctx entries before cache (some gate)).run meter = (.error error, charged) := by
  have decoded := PoolSupplyHost.encoded_vector_decodes _ _ _ _ encoded
  have argument : PoolSupplyHost.readBatchArgument objects wire =
      .ok (entries.map (PoolSupplyHost.entryVal ctx.address)) := by
    simp [PoolSupplyHost.readBatchArgument, decoded, Bind.bind, Except.bind, Pure.pure, Except.pure]
  simp only [PoolSupplyHost.pushAuthFrame] at authorized denied
  simp only [callPool, preparePoolCallMetered, preparePoolCallWithOwnerGate, run_bind, run_boundary, encoded, Except.mapError,
    PoolSupplyHost.pushAuthFrame, argument, authorized, denied]

theorem prepared_pool_input_exact
    (ran : preparePoolCall ctx entries before = .ok prepared) :
    prepared.values = entries.map (PoolSupplyHost.entryVal ctx.address) := by
  unfold preparePoolCall at ran
  obtain ⟨⟨wire, objects⟩, encoded, remaining⟩ := PoolSupplyHost.exceptSucceeded ran
  have decoded := PoolSupplyHost.encoded_vector_decodes before.objects objects _ wire
    (PoolSupplyHost.exceptUnmap encoded)
  have argument : PoolSupplyHost.readBatchArgument objects wire =
      .ok (entries.map (PoolSupplyHost.entryVal ctx.address)) := by
    simp [PoolSupplyHost.readBatchArgument, decoded, Bind.bind, Except.bind, Pure.pure, Except.pure]
  simp only [PoolSupplyHost.pushAuthFrame, argument, Except.mapError, Bind.bind, Except.bind] at remaining
  split at remaining
  · cases remaining
  · split at remaining
    · cases remaining
    · cases remaining
      rfl

private theorem prepared_pool_preserves_nonce
    (ran : preparePoolCall ctx entries before = .ok prepared) (slot : Storage.Slot Unit AuthNonce.Key) :
    PoolSupplyHost.signedNonceAt prepared.state slot = PoolSupplyHost.signedNonceAt before slot := by
  unfold preparePoolCall at ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨renewed, renewal, done⟩ := PoolSupplyHost.exceptSucceeded ran
  cases done
  unfold PoolSupplyHost.renewPoolSupplyInstance at renewal
  obtain ⟨_, _, done⟩ := PoolSupplyHost.exceptSucceeded renewal
  cases done
  exact PoolSupplyHost.signed_nonce_after_push _ _ slot

private theorem finished_pool_preserves_nonce
    (ran : finishPoolCall renewed legs after = .ok result) (slot : Storage.Slot Unit AuthNonce.Key) :
    PoolSupplyHost.signedNonceAt result.state slot = PoolSupplyHost.signedNonceAt renewed slot := by
  unfold finishPoolCall at ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨_, _, done⟩ := PoolSupplyHost.exceptSucceeded ran
  cases done
  exact PoolSupplyHost.signed_nonce_after_pop _ slot

theorem pool_call_preserves_nonce
    (ran : (callPool ctx entries before cache).run meter = (.ok result, charged))
    (slot : Storage.Slot Unit AuthNonce.Key) :
    PoolSupplyHost.signedNonceAt result.state slot = PoolSupplyHost.signedNonceAt before slot := by
  unfold callPool at ran
  obtain ⟨prepared, _, entry, ran⟩ := metered_succeeded ran
  obtain ⟨⟨_, _⟩, _, _, ran⟩ := metered_succeeded ran
  have preparedOk : preparePoolCall ctx entries before = .ok prepared := congrArg Prod.fst entry
  exact (finished_pool_preserves_nonce (boundary_succeeded ran).1 slot).trans
    (prepared_pool_preserves_nonce preparedOk slot)

theorem prepared_pool_preserves_ordinary_storage
    (ran : preparePoolCall ctx entries before = .ok prepared)
    {slot : Storage.Slot Auth.ContractId RuntimeVal}
    (ordinary : GuestExecutableStorage.refOfSlot slot = none) :
    prepared.state.store slot = before.store slot := by
  unfold preparePoolCall at ran
  obtain ⟨⟨wire, objects⟩, _, remaining⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨_, _, remaining⟩ := PoolSupplyHost.exceptSucceeded remaining
  obtain ⟨qualified, _, remaining⟩ := PoolSupplyHost.exceptSucceeded remaining
  obtain ⟨renewed, renewal, done⟩ := PoolSupplyHost.exceptSucceeded remaining
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
  subst prepared
  unfold PoolSupplyHost.renewPoolSupplyInstance at renewal
  obtain ⟨ttl, _, state⟩ := PoolSupplyHost.exceptSucceeded renewal
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at state
  subst renewed
  exact GuestExecutableStorage.storage_projection_ordinary ttl _ _ ordinary

private theorem prepared_pool_preserves_market_values
    (ran : preparePoolCall ctx entries before = .ok prepared) :
    PoolSupplyHost.PoolRowsPreserved ctx.ledger.storage ctx.address before prepared.state := by
  apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
  intro slot _ ordinary
  unfold Storage.valueAt GuestLedger.commitStorageFrame
  rw [prepared_pool_preserves_ordinary_storage ran ordinary]

theorem finished_pool_return_exact
    (ran : finishPoolCall renewed legs after = .ok result) :
    result.legs = legs ∧ result.returned = .vector (legs.map fun leg => PoolSupplyHost.mutationVal leg.result.1) := by
  unfold finishPoolCall at ran
  obtain ⟨⟨wire, objects⟩, encoded, remaining⟩ := PoolSupplyHost.exceptSucceeded ran
  have decoded := PoolSupplyHost.encoded_return_decodes _ _ _ _ encoded
  simp only [decoded, Bind.bind, Except.bind, Pure.pure, Except.pure, List.map_map,
    Function.comp_def] at remaining
  cases remaining
  exact ⟨rfl, rfl⟩

theorem accepted_pool_call_runs_exact_batch
    (ran : (callPool ctx entries before cache).run meter = (.ok result, charged)) :
    ∃ prepared after,
      preparePoolCall ctx entries before = .ok prepared ∧
      (NativePoolSupplyAccounting.runBatch ctx (entries.map (PoolSupplyHost.entryVal ctx.address))).run
        (prepared.withCache cache, meter) = (.ok result.legs, after, charged) ∧
      result.returned = .vector (result.legs.map fun leg => PoolSupplyHost.mutationVal leg.result.1) := by
  simp only [callPool, preparePoolCallMetered, run_bind, run_unchanged] at ran
  cases ready : preparePoolCall ctx entries before with
  | error err =>
    rw [ready] at ran
    cases ran
  | ok prepared =>
    simp only [ready] at ran
    rcases batch : (NativePoolSupplyAccounting.runBatch ctx prepared.values).run
        (prepared.withCache cache, meter) with ⟨executed, after, nextMeter⟩
    have mapped : (poolBatch ctx prepared.values (prepared.withCache cache)).run meter =
        (executed.map (fun legs => (legs, after)), nextMeter) := by
      change (match (NativePoolSupplyAccounting.runBatch ctx prepared.values).run
          (prepared.withCache cache, meter) with
        | (result, reached, charged) => (result.map (fun legs => (legs, reached)), charged)) = _
      rw [batch]
    rw [mapped] at ran
    cases executed with
    | error err =>
      cases ran
    | ok legs =>
      simp only [Except.map, run_boundary] at ran
      cases finished : finishPoolCall prepared.state legs after with
      | error err =>
        simp only [finished, Except.mapError] at ran
        cases ran
      | ok returned =>
        simp only [finished, Except.mapError] at ran
        cases ran
        obtain ⟨legEq, resultEq⟩ := finished_pool_return_exact finished
        refine ⟨prepared, after, rfl, ?_, ?_⟩
        · rw [← prepared_pool_input_exact ready, legEq]
          exact batch
        · rw [legEq]
          exact resultEq

structure FundedCall where
  entries : List Entry
  funded : GuestLedger.State
  pool : PoolCall

/-- The token balance delta and original account shares determine the
child's actual Pool entries. This boundary leaves the meter unchanged
while executing Controller and token operations whose costs remain open. -/
def fundAndCall (ctx : NativePoolSupplyAccounting.Context) (tokenAt : TokenRegistry)
    (check : StellarAsset.Authorize) (caller : StellarAsset.Address) (positions : GuestMap.Entries)
    (before : GuestLedger.State) (deposits : List Deposit) (cache : NativeSupplyStorage.PoolDecodedCache)
    (ownerGate : Option PoolOwnerGate := none) :
    Metered FundedCall :=
  boundary (fundSacBatch ctx.address tokenAt check caller ctx.ledger.contractId positions deposits before) >>=
    fun (entries, funded) =>
    callPool ctx entries funded cache ownerGate >>= fun pool => pure ⟨entries, funded, pool⟩

theorem funded_call_uses_measured_receipts
    (ran : (fundAndCall ctx tokenAt check caller positions before deposits cache).run meter =
      (.ok result, charged)) :
    MeasuredSupplyBatch ctx.address tokenAt check caller ctx.ledger.contractId positions before deposits
      result.entries result.funded ∧
    (callPool ctx result.entries result.funded cache).run meter = (.ok result.pool, charged) := by
  cases funding : fundSacBatch ctx.address tokenAt check caller ctx.ledger.contractId positions deposits before with
  | ok pair =>
    obtain ⟨entries, funded⟩ := pair
    simp only [fundAndCall, run_bind, run_boundary, funding, Except.mapError] at ran
    rcases called : (callPool ctx entries funded cache).run meter with ⟨outcome, reached⟩
    cases outcome with
    | error err =>
      rw [called] at ran
      cases ran
    | ok pool =>
      simp only [called, run_pure] at ran
      cases ran
      exact ⟨funded_batch_measures_receipts funding, called⟩
  | error failure =>
    simp only [fundAndCall, run_bind, run_boundary, funding, Except.mapError] at ran
    cases ran

private theorem accepted_leg_credits_exact_amount
    (ran : (NativePoolSupplyAccounting.runLeg ctx entry).run before = (.ok leg, after)) :
    leg.result.1.actual_amount = entry.action.amount := by
  obtain ⟨_, _, _, executed, _, _⟩ := NativePoolSupplyAccounting.leg_uses_reached_market_and_commit ran
  let env := NativePoolSupplyAccounting.observedEnv
    (NativePoolSupplyAccounting.ledgerEnv ctx before.1.effects.accounting.store)
    entry.action.hub_asset leg.observed
  change PoolSupplyHost.executeSupplyLeg env entry = .ok (leg.committed, leg.result) at executed
  unfold PoolSupplyHost.executeSupplyLeg at executed
  cases prepared : (pool_aeneas.ops.supply.prepare env entry).match with
  | div =>
    have diverged := Result.match.isDiv.mp prepared
    simp [diverged] at executed
  | vis failure continuation =>
    cases failure
    have rejected := Result.match.isVis.mp prepared
    simp [rejected] at executed
  | ok pair =>
    obtain ⟨cache, position⟩ := pair
    have accepted := Result.match.isOk.mp prepared
    simp [accepted, PoolAeneas.Proofs.commit_eq, PoolAeneas.Proofs.position_mutation_eq] at executed
    rw [← executed.2]

private theorem aligned_pool_batch
    (executed : NativePoolSupplyAccounting.BatchExecution ctx seen before values legs after)
    (input : entries.map (PoolSupplyHost.entryVal ctx.address) = values)
    (codec : ∀ entry ∈ entries, ctx.addressId (ctx.address entry.action.hub_asset.asset) =
      some entry.action.hub_asset.asset) :
    List.Forall₂ (fun entry leg => leg.result.1.actual_amount = entry.action.amount) entries legs := by
  induction executed generalizing entries with
  | nil =>
    cases entries with
    | nil => exact .nil
    | cons first later => simp at input
  | cons decoded ran fresh tail ih =>
    cases entries with
    | nil => simp at input
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at input
      have canonical := PoolSupplyHost.decode_canonical_entry ctx.address ctx.addressId first (codec first (by simp))
      rw [← input.1, canonical] at decoded
      cases decoded
      exact .cons (accepted_leg_credits_exact_amount ran)
        (ih input.2 (fun entry member => codec entry (List.mem_cons_of_mem _ member)))

/-- Every returned mutation credits the actual, balance-measured receipt
in the corresponding funded entry, in the same order as the transfers. -/
theorem funded_pool_credits_measured_receipts
    (ran : (fundAndCall ctx tokenAt check caller positions before deposits cache).run meter =
      (.ok result, charged))
    (codec : ∀ deposit ∈ deposits, ctx.addressId (ctx.address deposit.market.asset) =
      some deposit.market.asset) :
    MeasuredSupplyBatch ctx.address tokenAt check caller ctx.ledger.contractId positions before deposits
      result.entries result.funded ∧
    List.Forall₂ (fun entry leg => leg.result.1.actual_amount = entry.action.amount)
      result.entries result.pool.legs ∧
    result.pool.returned = .vector (result.pool.legs.map fun leg => PoolSupplyHost.mutationVal leg.result.1) := by
  obtain ⟨measured, poolRan⟩ := funded_call_uses_measured_receipts ran
  obtain ⟨_, _, _, batch, returned⟩ := accepted_pool_call_runs_exact_batch poolRan
  obtain ⟨_, execution, _⟩ := NativePoolSupplyAccounting.accepted_batch_records_execution_and_publication batch
  have covered := measured_supply_covers_markets measured
    (fun key => ctx.addressId (ctx.address key.asset) = some key.asset) codec
  exact ⟨measured, aligned_pool_batch execution rfl covered, returned⟩

/-- Market readiness for the reached metered Pool states of this funded
child call. The entry values are fixed by the measured funding. -/
def PoolCallMarketsReady (ctx : NativePoolSupplyAccounting.Context) (entries : List Entry)
    (before : GuestLedger.State) (cache : NativeSupplyStorage.PoolDecodedCache)
    (meter : Budget.Meter) : Prop :=
  ∀ prepared, preparePoolCall ctx entries before = .ok prepared →
    NativePoolSupplyAccounting.BatchMarketsReady ctx [] (prepared.withCache cache, meter)
      (entries.map (PoolSupplyHost.entryVal ctx.address))

theorem funded_pool_accounts_for_mints
    (ran : (fundAndCall ctx tokenAt check caller positions before deposits cache).run meter =
      (.ok result, charged))
    (codec : ∀ deposit ∈ deposits, ctx.addressId (ctx.address deposit.market.asset) =
      some deposit.market.asset)
    (ready : PoolCallMarketsReady ctx result.entries result.funded cache meter) :
    (result.entries.map (fun entry => (positionKey ctx.address entry.action.hub_asset).value)).Nodup ∧
      List.Forall₂ (fun entry leg => ∃ minted, PoolSupplyHost.SupplyMint entry leg minted)
        result.entries (result.pool.legs.map NativePoolSupplyAccounting.Leg.result) := by
  obtain ⟨measured, poolRan⟩ := funded_call_uses_measured_receipts ran
  obtain ⟨prepared, _, preparedOk, batch, _⟩ := accepted_pool_call_runs_exact_batch poolRan
  obtain ⟨_, execution, _⟩ := NativePoolSupplyAccounting.accepted_batch_records_execution_and_publication batch
  have covered := measured_supply_covers_markets measured
    (fun key => ctx.addressId (ctx.address key.asset) = some key.asset) codec
  obtain ⟨sameKeys, minted⟩ := NativePoolSupplyAccounting.batch_execution_accounts_for_entries
    execution rfl covered (ready prepared preparedOk)
  have marketDistinct := (NativePoolSupplyAccounting.batch_execution_has_distinct_markets execution).1
  rw [sameKeys] at marketDistinct
  exact ⟨supply_position_keys_distinct marketDistinct covered, minted⟩

noncomputable def resolvePublic (controller : GuestLedger.Context) (pool : NativePoolSupplyAccounting.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (before : GuestLedger.State) (request : SupplyRequest) :
    Except SupplyError (List Deposit × ResolvedSupply × GuestLedger.State) := do
  let (rows, admitted) ← (admitSupply controller pool.address env before request).mapError .boundary
  let (plan, ready) ← (ControllerSupplyCreation.resolveSupplyWithCreation controller pool.ledger
    pool.info pool.address pool.addressId nftAt call request rows admitted).mapError .boundary
  (checkConfiguredPool controller pool.ledger (GuestLedger.commitStorageFrame ready.store)).mapError .boundary
  return (supplyDeposits rows, plan, ready)

def writebackEffects (state : GuestLedger.State) : PoolSupplyHost.MeteredEffects :=
  ⟨⟨GuestLedger.commitStorageFrame state.store, state.events⟩, state.contractTtl⟩

private def appendSupplyWriteback (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (staged : StagedSupplyWriteback) :
    Metered GuestLedger.State :=
  match staged.event with
  | none => pure staged.state
  | some payload => ExceptT.mk fun meter =>
    let (result, effects, reached) := NativeSupplyBudget.runContractEventAppend controller
      pool.address pool.costs (writebackEffects staged.state) meter supplyBatchTopics payload
    (result.map (fun _ => { staged.state with events := effects.accounting.events })
      |>.mapError .boundary, reached)

private noncomputable def finalizeSupplyMetered (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (plan : ResolvedSupply) (reached : FundedCall) :
    Metered GuestLedger.State := do
  let staged ← boundary (stageSupplyWriteback controller pool.address pool.addressId env
    admitted plan.writeback plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned)
  appendSupplyWriteback controller pool staged

open NativeStorageProtocol28.NativeStorageHas in
def controllerStorageContext (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) : NativeControllerStorage.Context :=
  let bytes := (SorobanLean.Wasm.Memory.disassembleLE controller.contractId.toNat 32).reverse
  { ledger := controller
    admitted := pool.admission
    contract := Aeneas.Std.Array.from (bytes.map fun byte => ⟨byte⟩) (by simp [bytes])
    costs := pool.costs
    effects := pool.storageEffects
    clock := ⟨⟨controller.time.sequence.toBitVec⟩, pool.maxEntryTtl⟩
    depth := pool.depth
    remaining := pool.compareRemaining }

private abbrev ControllerReadM := StateT NativeSupplyStorage.PoolDecodedCache Metered

private def liftControllerRead (result : Except Trap α) : ControllerReadM α :=
  fun cache => do
    let value ← boundary result
    pure (value, cache)

private def controllerReadSuccess : SupplyObservationSuccess ControllerReadM where
  reaches step value := ∃ cache start next charged, ((step.run cache).run start) = (.ok (value, next), charged)
  pureValue := by
    rintro α value reached ⟨cache, start, next, charged, ran⟩
    change (Except.ok (value, cache), start) = (.ok (reached, next), charged) at ran
    cases ran
    rfl
  bindValue := by
    rintro α β step next value ⟨cache, start, final, charged, ran⟩
    change ((do
      let (intermediate, cache') ← step.run cache
      (next intermediate).run cache') : Metered (β × NativeSupplyStorage.PoolDecodedCache)).run start =
      (.ok (value, final), charged) at ran
    obtain ⟨⟨intermediate, cache'⟩, reached, first, rest⟩ := metered_succeeded ran
    exact ⟨intermediate, ⟨cache, start, cache', reached, first⟩, ⟨cache', reached, final, charged, rest⟩⟩

private theorem lift_controller_read_projects (result : Except Trap α) :
    controllerReadSuccess.Agrees (liftControllerRead result) result := by
  rintro value ⟨cache, start, next, charged, ran⟩
  obtain ⟨reached, _, step, done⟩ := metered_succeeded ran
  obtain ⟨observed, _⟩ := boundary_succeeded step
  rw [run_pure] at done
  cases done
  exact observed

/-- Meter the reached persistent read and retain the decoded cache in the
same modeled invocation. The typed body must see the same ledger value. -/
private def meterControllerRead (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) : SupplyReadObserver ControllerReadM :=
  fun store key renewal =>
  fun cache => ExceptT.mk fun meter =>
    let (result, charged) := NativeControllerStorage.runStorageReadWithRenewal
      (controllerStorageContext controller pool) store key renewal cache meter
    ((result.map fun next => ((), next)).mapError .boundary, charged)

private def nftOwnerRenewal (value : RuntimeVal) : Option UInt32 :=
  if (StellarAsset.address value).isOk then some nftOwnerTtlWindow else none

/-- Meter the reached NFT storage read and renewal against the child's
footprint. The child cache starts empty and never replaces Controller rows. -/
private def meterNftOwner (pool : NativePoolSupplyAccounting.Context) : SupplyOwnerObserver ControllerReadM :=
  fun nft store tokenId cache => ExceptT.mk fun start =>
    let (result, reached) := NativeControllerStorage.runStorageReadWithRenewal
      (controllerStorageContext nft pool) store (nftOwnerKey tokenId)
      nftOwnerRenewal (fun _ => none) start nftOwnerTtlThreshold
    let returned := match result with
      | .ok _ => .ok ((), cache)
      | .error error =>
        .error (.boundary (if (GuestCall.recoveryCode error).isSome then .hostError 0 24 else error))
    (returned, reached)

/-- Effects of entering the resolved Position NFT VM, before its owner lookup. -/
abbrev NftEntry := GuestLedger.Context → Metered Unit

private def enterAndMeterNftOwner (pool : NativePoolSupplyAccounting.Context)
    (enter : Option NftEntry) : SupplyOwnerObserver ControllerReadM :=
  match enter with
  | none => meterNftOwner pool
  | some run => fun nft store tokenId cache => do
    run nft
    (meterNftOwner pool nft store tokenId).run cache

theorem metered_nft_owner_renewal_budget_failure
    (read : NativeControllerStorage.runStorageRead (controllerStorageContext nft pool) store (nftOwnerKey tokenId)
      (fun _ => none) start = (.ok (some raw, childCache), reached))
    (consistent : Storage.valueAt store (nft.storage.slot .persistent (nftOwnerKey tokenId)) = some raw)
    (decoded : StellarAsset.address raw = .ok owner)
    (denied : NativeControllerStorage.runStorageRenewalAt (controllerStorageContext nft pool) store
      (nftOwnerKey tokenId) nftOwnerTtlThreshold nftOwnerTtlWindow childCache reached = (.error (.hostError 7 5), charged)) :
    (((meterNftOwner pool nft store tokenId).run cache).run start) =
      (.error (.boundary (.hostError 7 5)), charged) := by
  have selected : nftOwnerRenewal raw = some nftOwnerTtlWindow := by simp [nftOwnerRenewal, decoded, Except.isOk, Except.toBool]
  have stopped := NativeControllerStorage.storage_read_renewal_at_failure read consistent selected denied
  simp only [meterNftOwner, StateT.run, ExceptT.run, ExceptT.mk, stopped,
    GuestCall.recovery_budget_limit, Option.isSome_none, Bool.false_eq_true, ↓reduceIte]

/-- The merge observes each durable usage read on its local cache miss.
The same shared merge consumes the returned Pool accounting mutations. -/
noncomputable def stageSupplyTrackingReads (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (plan : ResolvedSupply) (reached : FundedCall)
    (cache : NativeSupplyStorage.PoolDecodedCache) :
    Metered (StagedSupplyWriteback × NativeSupplyStorage.PoolDecodedCache) :=
  (stageSupplyWritebackObservingUsage liftControllerRead (meterControllerRead controller pool)
    controller pool.address pool.addressId env admitted plan.writeback plan.loadRiskMarkets
    reached.pool.state reached.entries reached.pool.returned).run cache

/-- Every successful metered writeback stage derives the same typed
positions, usage, ledger write plan and event payload. -/
theorem stage_supply_tracking_reads_projects
    (ran : (stageSupplyTrackingReads controller pool env admitted plan reached cache).run start =
      (.ok (staged, decoded), charged)) :
    stageSupplyWriteback controller pool.address pool.addressId env admitted plan.writeback
      plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .ok staged :=
  supply_usage_observation_success_projects controllerReadSuccess liftControllerRead
    (meterControllerRead controller pool) lift_controller_read_projects staged
    ⟨cache, start, decoded, charged, ran⟩

private def meterSupplyStorageImports (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (pending : StagedSupplyWriteback) (cache : NativeSupplyStorage.PoolDecodedCache) : Metered Unit :=
  ExceptT.mk fun meter =>
    let (result, reached) := NativeControllerStorage.runStorageOps (controllerStorageContext controller pool)
      pending.storageBefore meter pending.storageOps cache
    ((result.map fun _ => ()).mapError .boundary, reached)

private def finishTrackedWriteback (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (pending : StagedSupplyWriteback)
    (cache : NativeSupplyStorage.PoolDecodedCache) : Metered GuestLedger.State := do
  meterSupplyStorageImports controller pool pending cache
  appendSupplyWriteback controller pool pending

/-- After the merge has derived the typed writeback plan, replay
the Host storage imports before appending the event. The decoded cache is
the one reached by the earlier Controller reads. -/
private noncomputable def finalizeSupplyWithMeteredStorage (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (plan : ResolvedSupply) (reached : FundedCall)
    (cache : NativeSupplyStorage.PoolDecodedCache) :
    Metered GuestLedger.State := do
  let staged ← boundary (stageSupplyWriteback controller pool.address pool.addressId env
    admitted plan.writeback plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned)
  finishTrackedWriteback controller pool staged cache

private noncomputable def finalizeSupplyTrackingReads (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (admitted : GuestLedger.Store) (plan : ResolvedSupply) (reached : FundedCall)
    (cache : NativeSupplyStorage.PoolDecodedCache) : Metered GuestLedger.State := do
  let (staged, decoded) ← stageSupplyTrackingReads controller pool env admitted plan reached cache
  finishTrackedWriteback controller pool staged decoded

/-- The selected error is either the reached storage import failure or the
event append failure at the meter produced by those successful imports. -/
def ControllerStorageOrEventFailure (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (pending : StagedSupplyWriteback)
    (meter : Budget.Meter) (error : Trap) (charged : Budget.Meter)
    (cache : NativeSupplyStorage.PoolDecodedCache) : Prop :=
  let writes := NativeControllerStorage.runStorageOps (controllerStorageContext controller pool)
    pending.storageBefore meter pending.storageOps cache
  writes = (.error error, charged) ∨
    ∃ store atAppend payload failure, writes = (.ok store, atAppend) ∧ pending.event = some payload ∧
      error = PoolSupplyHost.budgetError failure ∧
      NativeSupplyBudget.ContractEventAppendChargeFailure controller pool.address pool.costs
        (writebackEffects pending.state) atAppend failure charged

private theorem tracked_writeback_failure
    (denied : ControllerStorageOrEventFailure controller pool pending meter error charged cache) :
    (finishTrackedWriteback controller pool pending cache).run meter = (.error (.boundary error), charged) := by
  simp only [finishTrackedWriteback, run_bind]
  rcases denied with rejected | ⟨store, atAppend, payload, failure, accepted, event, rfl, failed⟩
  · have stopped : (meterSupplyStorageImports controller pool pending cache).run meter =
        (.error (.boundary error), charged) := by
      simp only [meterSupplyStorageImports, ExceptT.run, ExceptT.mk, rejected, Except.map, Except.mapError]
    simp only [stopped]
  · have reachedAppend : (meterSupplyStorageImports controller pool pending cache).run meter = (.ok (), atAppend) := by
      simp only [meterSupplyStorageImports, ExceptT.run, ExceptT.mk, accepted, Except.map, Except.mapError]
    simp only [reachedAppend]
    have failedTrace := NativeSupplyBudget.contract_event_append_charge_failure_iff.mpr ⟨failure, rfl, failed⟩
    have stopped := NativeSupplyBudget.contract_event_append_failure_rolls_back
      (topics := supplyBatchTopics) (payload := payload) failedTrace
    simp only [appendSupplyWriteback, event, ExceptT.run, ExceptT.mk, stopped, Except.map, Except.mapError]

private theorem finalize_supply_storage_or_event_failure
    (staged : stageSupplyWriteback controller pool.address pool.addressId env admitted plan.writeback
      plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .ok pending)
    (denied : ControllerStorageOrEventFailure controller pool pending meter error charged cache) :
    (finalizeSupplyWithMeteredStorage controller pool env admitted plan reached cache).run meter =
      (.error (.boundary error), charged) := by
  simp only [finalizeSupplyWithMeteredStorage, run_bind, run_boundary, staged, Except.mapError]
  exact tracked_writeback_failure denied

private theorem append_supply_writeback_projects
    (appended : (appendSupplyWriteback controller pool staged).run meter = (.ok final, charged)) :
    staged.publish controller = final := by
  rcases staged with ⟨state, event, _, _⟩
  cases event with
  | none =>
    simp only [appendSupplyWriteback, run_pure] at appended
    cases appended
    rfl
  | some payload =>
    rcases chargedStep : PoolSupplyHost.runSupplyHostTrace controller pool.address pool.costs
        (writebackEffects state) meter NativeSupplyBudget.contractEventAppendCharges with ⟨result, next⟩
    cases result with
    | error err =>
      simp [appendSupplyWriteback, ExceptT.run, ExceptT.mk, NativeSupplyBudget.runContractEventAppend,
        chargedStep, Except.map, Except.mapError] at appended
      cases appended
    | ok effects =>
      have same := NativeSupplyBudget.contract_event_append_charges_preserve_effects chargedStep
      subst effects
      simp only [appendSupplyWriteback, ExceptT.run, ExceptT.mk, NativeSupplyBudget.runContractEventAppend,
        chargedStep, Except.map, Except.mapError] at appended
      cases appended
      rfl

private theorem finalize_supply_metered_value
    (ran : (finalizeSupplyMetered controller pool env admitted plan reached).run meter =
      (.ok final, charged)) :
    finalizeSupply controller pool.address pool.addressId env admitted plan.writeback
      plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .ok final := by
  unfold finalizeSupplyMetered at ran
  obtain ⟨_, _, staged, appended⟩ := metered_succeeded ran
  obtain ⟨written, _⟩ := boundary_succeeded staged
  rw [finalizeSupply, written]
  exact congrArg Except.ok (append_supply_writeback_projects appended)

/-- Erasing the Controller read and write meters from a successful
tracked run recovers the typed Supply settlement and event. -/
theorem finalize_supply_tracking_reads_projects
    (ran : (finalizeSupplyTrackingReads controller pool env admitted plan reached cache).run meter =
      (.ok final, charged)) :
    finalizeSupply controller pool.address pool.addressId env admitted plan.writeback
      plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .ok final ∧
    ∃ staged decoded afterReads afterWrites,
      (stageSupplyTrackingReads controller pool env admitted plan reached cache).run meter =
        (.ok (staged, decoded), afterReads) ∧
      NativeControllerStorage.runStorageOps (controllerStorageContext controller pool)
        staged.storageBefore afterReads staged.storageOps decoded =
          (.ok (GuestLedger.commitStorageFrame final.store), afterWrites) := by
  unfold finalizeSupplyTrackingReads at ran
  obtain ⟨⟨pending, decoded⟩, afterReads, staged, finished⟩ := metered_succeeded ran
  unfold finishTrackedWriteback at finished
  obtain ⟨_, afterWrites, written, appended⟩ := metered_succeeded finished
  have typed := stage_supply_tracking_reads_projects staged
  have published := append_supply_writeback_projects appended
  refine ⟨?_, pending, decoded, afterReads, afterWrites, staged, ?_⟩
  · rw [finalizeSupply, typed]
    exact congrArg Except.ok published
  · rcases storage : NativeControllerStorage.runStorageOps (controllerStorageContext controller pool)
      pending.storageBefore afterReads pending.storageOps decoded with ⟨result, reachedMeter⟩
    simp only [meterSupplyStorageImports, ExceptT.run, ExceptT.mk, storage] at written
    cases result with
    | error err => cases written
    | ok store =>
      have exactStore := NativeControllerStorage.supply_storage_success_matches_writeback
        (ctx := controllerStorageContext controller pool) (pending := pending) typed storage
      have sameStore : pending.state.store = final.store := by
        rw [← published]
        cases event : pending.event <;> simp only [StagedSupplyWriteback.publish, event]
      cases written
      rw [exactStore, sameStore]

private theorem finalize_supply_metered_stage_failure
    (failed : finalizeSupply controller pool.address pool.addressId env admitted plan.writeback
      plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .error error) :
    (finalizeSupplyMetered controller pool env admitted plan reached).run meter =
      (.error (.boundary error), meter) := by
  unfold finalizeSupply at failed
  cases stage : stageSupplyWriteback controller pool.address pool.addressId env admitted plan.writeback
      plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned with
  | error trap =>
    simp only [stage, Except.map, Except.error.injEq] at failed
    subst trap
    simp only [finalizeSupplyMetered, run_bind, run_boundary, stage, Except.mapError]
  | ok staged => simp [stage, Except.map] at failed

private theorem finalize_supply_metered_append_failure
    {failure : Budget.MeterError}
    (staged : stageSupplyWriteback controller pool.address pool.addressId env admitted plan.writeback
      plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .ok pending)
    (event : pending.event = some payload)
    (denied : NativeSupplyBudget.ContractEventAppendChargeFailure controller pool.address pool.costs
      (writebackEffects pending.state) meter failure charged) :
    (finalizeSupplyMetered controller pool env admitted plan reached).run meter =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), charged) := by
  have failed := NativeSupplyBudget.contract_event_append_charge_failure_iff.mpr ⟨failure, rfl, denied⟩
  have stopped := NativeSupplyBudget.contract_event_append_failure_rolls_back
    (topics := supplyBatchTopics) (payload := payload) failed
  simp only [finalizeSupplyMetered, run_bind, run_boundary, staged, Except.mapError]
  simp only [appendSupplyWriteback, event, ExceptT.run, ExceptT.mk, stopped, Except.map, Except.mapError]

private noncomputable def executeResolvedSupply (controller : GuestLedger.Context) (pool : NativePoolSupplyAccounting.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry)
    (check : StellarAsset.Authorize) (request : SupplyRequest) (deposits : List Deposit) (plan : ResolvedSupply)
    (ready : GuestLedger.State) (cache : NativeSupplyStorage.PoolDecodedCache)
    (ownerGate : Option PoolOwnerGate := none) (controllerStorageCache : Option NativeSupplyStorage.PoolDecodedCache := none)
    (deriveControllerCache : Bool := false) :
    Metered (U64 × GuestLedger.State) := do
  let reached ← fundAndCall pool tokenAt check request.caller plan.writeback.positions ready deposits cache ownerGate
  let admitted := GuestLedger.commitStorageFrame ready.store
  let final ← (match deriveControllerCache with
    | true =>
      finalizeSupplyTrackingReads controller pool env admitted plan reached (controllerStorageCache.getD (fun _ => none))
    | false =>
      match controllerStorageCache with
      | none => finalizeSupplyMetered controller pool env admitted plan reached
      | some decoded => finalizeSupplyWithMeteredStorage controller pool env admitted plan reached decoded)
  pure (plan.writeback.accountId, {final with auth := final.auth.popFrame})

noncomputable def runPublic (controller : GuestLedger.Context) (pool : NativePoolSupplyAccounting.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry)
    (check : StellarAsset.Authorize) (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (cache : NativeSupplyStorage.PoolDecodedCache) (before : GuestLedger.State) (request : SupplyRequest) :
    Metered (U64 × GuestLedger.State) :=
  unchangedMeter (resolvePublic controller pool env nftAt call before request) >>=
    fun (deposits, plan, ready) => executeResolvedSupply controller pool env tokenAt check request deposits plan ready cache

def isolationMarket (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (market : RuntimeVal) (state : GuestLedger.State) :
    Except Trap PoolSupplyHost.Key := do
  checkConfiguredPool controller pool.ledger (GuestLedger.commitStorageFrame state.store)
  ControllerSupplyMarkets.decodeIsolationKey pool.address pool.addressId market

abbrev IsolationState := GuestLedger.State × NativeSupplyStorage.PoolDecodedCache

def isolationEffects (before : IsolationState) : NativeSupplyStorage.CachedPoolEffects :=
  ⟨⟨⟨GuestLedger.commitStorageFrame before.1.store, before.1.events⟩, before.1.contractTtl⟩, before.2⟩

/-- The Pool's `get_sync_data` reads Params and State, then renews both TTLs.
The same lazy cache and meter proceed to the next call. -/
def checkIsolationMarket (controller : GuestLedger.Context) (pool : NativePoolSupplyAccounting.Context)
    (before : IsolationState) (market : RuntimeVal) : Metered IsolationState :=
  boundary (isolationMarket controller pool market before.1) >>= fun key =>
  ExceptT.mk fun meter =>
    let (observed, next, charged) := (NativePoolSupplyAccounting.loadMarket pool key).run (isolationEffects before, meter)
    let result := observed >>= fun value =>
      if value.params.asset_decimals.val < 3 then .error (.boundary (.hostError 0 109))
      else .ok ({before.1 with store := GuestLedger.startStorageFrame next.effects.accounting.store}, next.cache)
    (result, charged)

theorem accepted_isolation_market_uses_metered_load
    (ran : (checkIsolationMarket controller pool before market).run meter = (.ok after, charged)) :
    ∃ key observed next,
      isolationMarket controller pool market before.1 = .ok key ∧
      (NativePoolSupplyAccounting.loadMarket pool key).run (isolationEffects before, meter) =
        (.ok observed, next, charged) ∧
      3 ≤ observed.params.asset_decimals.val ∧
      after = ({before.1 with store := GuestLedger.startStorageFrame next.effects.accounting.store}, next.cache) := by
  simp only [checkIsolationMarket, run_bind, run_boundary] at ran
  cases decoded : isolationMarket controller pool market before.1 with
  | error err =>
    simp [decoded, Except.mapError] at ran
    cases ran
  | ok key =>
    simp only [decoded, Except.mapError, ExceptT.run, ExceptT.mk] at ran
    rcases loaded : (NativePoolSupplyAccounting.loadMarket pool key).run
        (isolationEffects before, meter) with ⟨result, next, reached⟩
    rw [show NativePoolSupplyAccounting.loadMarket pool key (isolationEffects before, meter) =
      (result, next, reached) from loaded] at ran
    cases result with
    | error err => cases ran
    | ok observed =>
      simp only [Bind.bind, Except.bind] at ran
      by_cases small : observed.params.asset_decimals.val < 3
      · simp [small] at ran
        cases ran
      · simp only [ite_eq_right small] at ran
        cases ran
        exact ⟨key, observed, next, rfl, loaded, Nat.le_of_not_gt small, rfl⟩

theorem accepted_isolation_market_remembers_rows
    (ran : (checkIsolationMarket controller pool before market).run meter = (.ok after, charged))
    (covered : ∀ key, isolationMarket controller pool market before.1 = .ok key →
      NativePoolSupplyAccounting.ReadAdmitted pool (GuestLedger.commitStorageFrame before.1.store)
        (PoolSupplyHost.paramsKey pool.address key) ∧
      NativePoolSupplyAccounting.ReadAdmitted pool (GuestLedger.commitStorageFrame before.1.store)
        (PoolSupplyHost.marketKey pool.address key))
    (coherent : NativeSupplyStorage.PoolCacheValuesAgree pool.ledger.storage
      (GuestLedger.commitStorageFrame before.1.store) before.2) :
    NativeSupplyStorage.PoolCacheValuesAgree pool.ledger.storage
      (GuestLedger.commitStorageFrame after.1.store) after.2 ∧
    ∃ (key : PoolSupplyHost.Key) (params state : ContractDataXdr.PersistentEntry),
      isolationMarket controller pool market before.1 = .ok key ∧
      after.2 = NativeSupplyStorage.updatePoolCache
        (NativeSupplyStorage.updatePoolCache before.2 (PoolSupplyHost.paramsKey pool.address key) (some params))
        (PoolSupplyHost.marketKey pool.address key) (some state) := by
  obtain ⟨key, observed, next, decoded, loaded, _, reached⟩ := accepted_isolation_market_uses_metered_load ran
  obtain ⟨params, state⟩ := covered key decoded
  obtain ⟨_, _, consistency, p, s, _, _, cached⟩ :=
    NativePoolSupplyAccounting.load_market_reads_agree params state coherent loaded
  rw [reached]
  refine ⟨?_, key, p, s, decoded, cached⟩
  simpa only [GuestLedger.commit_untouched_storage] using consistency

def openAdmittedAccount (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (request : SupplyRequest) (rows : List Payment) (admitted : GuestLedger.State) :
    Except Trap (U64 × ExistingSupplyAccount × GuestLedger.State) :=
  if request.accountId = 0#u64 then
    ControllerSupplyCreation.createAccount controller nftAt request admitted
  else do
    let (account, ready) ← admitExistingSupplyAccount controller nftAt address admitted request rows
    pure (request.accountId, account, ready)

theorem opened_supply_account_preserves_nonce {id : U64}
    (ran : openAdmittedAccount controller nftAt address request rows before = .ok (id, account, after))
    (slot : Storage.Slot Unit AuthNonce.Key) :
    PoolSupplyHost.signedNonceAt after slot = PoolSupplyHost.signedNonceAt before slot := by
  unfold openAdmittedAccount at ran
  split at ran
  · exact ControllerSupplyCreation.created_account_preserves_nonce ran slot
  · obtain ⟨⟨_, _⟩, existing, done⟩ := PoolSupplyHost.exceptSucceeded ran
    cases done
    exact existing_supply_admission_preserves_nonce existing slot

noncomputable def startPublicAccount (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (before : GuestLedger.State) (request : SupplyRequest) :
    Except Trap (List Payment × U64 × ExistingSupplyAccount × GuestLedger.State) := do
  let (rows, admitted) ← admitSupply controller pool.address env before request
  let (id, account, ready) ← openAdmittedAccount controller nftAt pool.address request rows admitted
  pure (rows, id, account, ready)

private theorem admitted_supply_frame
    (admittedOk : admitSupply controller address env before request = .ok (rows, admitted)) :
    admitted.store = before.store ∧ admitted.events = before.events := by
  unfold admitSupply at admittedOk
  obtain ⟨paused, _, remaining⟩ := PoolSupplyHost.exceptSucceeded admittedOk
  cases paused
  · obtain ⟨authorized, auth, remaining⟩ := PoolSupplyHost.exceptSucceeded remaining
    obtain ⟨ongoing, _, remaining⟩ := PoolSupplyHost.exceptSucceeded remaining
    cases ongoing
    · obtain ⟨_, _, done⟩ := PoolSupplyHost.exceptSucceeded remaining
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
      rw [← done.2]
      have store := StellarAsset.authorize_preserves_store auth
      have events := ControllerSupplyCreation.sac_authorization_preserves_events auth
      exact ⟨store, events⟩
    · contradiction
  · contradiction

theorem new_account_isolation_prefix_has_mint
    {markets : List RuntimeVal}
    (new : request.accountId = 0#u64)
    (openedOk : startPublicAccount controller pool env nftAt before request =
      .ok (rows, accountId, account, opened))
    (ran : (markets.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)).run meter =
      (.ok middle, reached)) :
    ∃ nft token, middle.1.events.toList = before.events.toList ++
      [ControllerSupplyCreation.positionNftMintEvent nft request.caller token] := by
  have preserved {initial after : IsolationState} {start finish : Budget.Meter}
      (steps : (markets.foldlM (checkIsolationMarket controller pool) initial).run start =
        (.ok after, finish)) : after.1.events = initial.1.events := by
    clear ran
    induction markets generalizing initial start with
    | nil =>
      simp only [List.foldlM_nil, run_pure] at steps
      cases steps
      rfl
    | cons market rest ih =>
      rw [List.foldlM_cons, run_bind] at steps
      rcases step : (checkIsolationMarket controller pool initial market).run start with ⟨result, charged⟩
      rw [step] at steps
      cases result with
      | error error => cases steps
      | ok next =>
        obtain ⟨_, _, _, _, _, _, nextState⟩ := accepted_isolation_market_uses_metered_load step
        have same := congrArg (fun (state : IsolationState) => state.1.events) nextState
        exact (ih steps).trans same
  rw [preserved ran]
  unfold startPublicAccount at openedOk
  obtain ⟨⟨payments, admitted⟩, accepted, openedOk⟩ := PoolSupplyHost.exceptSucceeded openedOk
  simp only [openAdmittedAccount, ite_eq_left new] at openedOk
  obtain ⟨⟨createdId, created, next⟩, minted, done⟩ := PoolSupplyHost.exceptSucceeded openedOk
  cases done
  obtain ⟨nft, token, appended⟩ := ControllerSupplyCreation.created_supply_account_records_mint minted
  let event := ControllerSupplyCreation.positionNftMintEvent nft request.caller token
  exact ⟨nft, token, appended.trans (congrArg (fun (buffer : GuestEvents.Buffer) => buffer.toList ++ [event])
    (admitted_supply_frame accepted).2)⟩

noncomputable def isolateAndResolveSupply (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (rows : List Payment) (id : U64) (account : ExistingSupplyAccount) (opened : GuestLedger.State) :
    Metered (List Deposit × ResolvedSupply × IsolationState) := do
  let (fresh, markets) ← boundary (ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened)
  let (checked, cache) ← markets.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)
  let (plan, ready) ← boundary (ControllerSupplyMarkets.finishSupplyMarkets controller pool.ledger
    pool.info pool.address pool.addressId call id account rows fresh checked)
  boundary (checkConfiguredPool controller pool.ledger (GuestLedger.commitStorageFrame ready.store))
  pure (supplyDeposits rows, plan, ready, cache)

noncomputable def resolvePublicWithIsolation (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (before : GuestLedger.State) (request : SupplyRequest) :
    Metered (List Deposit × ResolvedSupply × IsolationState) := do
  let (rows, id, account, opened) ← boundary (startPublicAccount controller pool env nftAt before request)
  isolateAndResolveSupply controller pool call rows id account opened

/-- Start with a cold admitted Pool cache, then use the cache and meter
produced by the ordered isolation reads for the Supply call. -/
noncomputable def runPublicWithIsolation (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (tokenAt : TokenRegistry) (check : StellarAsset.Authorize)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (before : GuestLedger.State) (request : SupplyRequest) : Metered (U64 × GuestLedger.State) :=
  resolvePublicWithIsolation controller pool env nftAt call before request >>=
    fun (deposits, plan, ready, cache) => executeResolvedSupply controller pool env tokenAt check request deposits plan ready cache

theorem isolation_error_precedes_funding
    (denied : (resolvePublicWithIsolation controller pool env nftAt call before request).run meter =
      (.error error, charged)) :
    (runPublicWithIsolation controller pool env tokenAt check nftAt call before request).run meter =
      (.error error, charged) := by
  simp only [runPublicWithIsolation, run_bind, denied]

theorem accepted_isolation_passes_cache_and_meter
    (resolved : (resolvePublicWithIsolation controller pool env nftAt call before request).run meter =
      (.ok (deposits, plan, ready, cache), charged)) :
    (runPublicWithIsolation controller pool env tokenAt check nftAt call before request).run meter =
      (executeResolvedSupply controller pool env tokenAt check request deposits plan ready cache).run charged := by
  simp only [runPublicWithIsolation, run_bind, resolved]

private def publishPublicResult (before : GuestLedger.State)
    (result : Except SupplyError (α × GuestLedger.State) × Budget.Meter) :
    Except SupplyError α × GuestLedger.State × Budget.Meter :=
  match result with
  | (.error error, charged) => (.error error, before, charged)
  | (.ok (id, after), charged) => (.ok id, after, charged)

noncomputable def transactPublicWithIsolation (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry)
    (check : StellarAsset.Authorize) (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (before : GuestLedger.State) (request : SupplyRequest) (meter : Budget.Meter) :
    Except SupplyError U64 × GuestLedger.State × Budget.Meter :=
  publishPublicResult before ((runPublicWithIsolation controller pool env tokenAt check nftAt call before request).run meter)

theorem public_with_isolation_failure_rolls_back
    (failed : (runPublicWithIsolation controller pool env tokenAt check nftAt call before request).run meter =
      (.error error, charged)) :
    transactPublicWithIsolation controller pool env tokenAt check nftAt call before request meter =
      (.error error, before, charged) := by
  simp only [transactPublicWithIsolation, failed, publishPublicResult]

private theorem isolation_scan_failure_stops_resolution
    {earlier later : List RuntimeVal}
    (selected : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, earlier ++ market :: later))
    (earlierRan : (earlier.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)).run meter =
      (.ok middle, reached))
    (checkFailed : (checkIsolationMarket controller pool middle market).run reached = (.error error, charged)) :
    (isolateAndResolveSupply controller pool call rows accountId account opened).run meter =
      (.error error, charged) := by
  simp only [isolateAndResolveSupply, run_bind, run_boundary, selected, Except.mapError,
    List.foldlM_append, earlierRan, List.foldlM_cons, checkFailed]

theorem isolation_market_load_failure_stops_resolution
    (selected : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, earlier ++ market :: later))
    (earlierRan : (earlier.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)).run meter =
      (.ok middle, reached))
    (decoded : isolationMarket controller pool market middle.1 = .ok key)
    (failed : (NativePoolSupplyAccounting.loadMarket pool key).run (isolationEffects middle, reached) =
      (.error error, after, charged)) :
    (isolateAndResolveSupply controller pool call rows accountId account opened).run meter =
      (.error error, charged) := by
  have checkFailed : (checkIsolationMarket controller pool middle market).run reached = (.error error, charged) := by
    simp only [checkIsolationMarket, run_bind, run_boundary]
    simp only [decoded, Except.mapError, ExceptT.run, ExceptT.mk]
    rw [show NativePoolSupplyAccounting.loadMarket pool key (isolationEffects middle, reached) =
      (.error error, after, charged) from failed]
    rfl
  exact isolation_scan_failure_stops_resolution selected earlierRan checkFailed

private theorem isolation_market_rejects_low_decimal
    (decoded : isolationMarket controller pool market middle.1 = .ok key)
    (loaded : (NativePoolSupplyAccounting.loadMarket pool key).run (isolationEffects middle, reached) =
      (.ok observed, afterLoad, charged))
    (low : observed.params.asset_decimals.val < 3) :
    (checkIsolationMarket controller pool middle market).run reached =
      (.error (.boundary (.hostError 0 109)), charged) := by
  simp only [checkIsolationMarket, run_bind, run_boundary]
  simp only [decoded, Except.mapError, ExceptT.run, ExceptT.mk]
  rw [show NativePoolSupplyAccounting.loadMarket pool key (isolationEffects middle, reached) =
    (.ok observed, afterLoad, charged) from loaded]
  simp [low, Bind.bind, Except.bind]

/-- Reject the first reached low-decimal market after its successful
metered load and TTL renewals. The failed public transaction restores the
entry ledger, including any staged NFT mint, and retains the reached meter. -/
theorem public_low_decimal_isolation_rolls_back
    {earlier later : List RuntimeVal}
    (openedOk : startPublicAccount controller pool env nftAt before request =
      .ok (rows, accountId, account, opened))
    (selected : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, earlier ++ market :: later))
    (earlierRan : (earlier.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)).run meter =
      (.ok middle, reached))
    (decoded : isolationMarket controller pool market middle.1 = .ok key)
    (loaded : (NativePoolSupplyAccounting.loadMarket pool key).run (isolationEffects middle, reached) =
      (.ok observed, afterLoad, charged))
    (low : observed.params.asset_decimals.val < 3) :
    transactPublicWithIsolation controller pool env tokenAt check nftAt call before request meter =
      (.error (.boundary (.hostError 0 109)), before, charged) := by
  have stopped := isolation_scan_failure_stops_resolution (accountId := accountId) (call := call)
    selected earlierRan (isolation_market_rejects_low_decimal decoded loaded low)
  apply public_with_isolation_failure_rolls_back
  apply isolation_error_precedes_funding
  simp only [resolvePublicWithIsolation, run_bind, run_boundary, openedOk, Except.mapError, stopped]

/-- A failed cold read during isolation stops the scan at that market.
Even if the account was created and earlier TTLs were renewed, the
public transaction returns the original savepoint with the reached meter. -/
theorem isolation_deser_failure_stops_execution
    {failure : Budget.MeterError} {earlier : List RuntimeVal}
    (openedOk : startPublicAccount controller pool env nftAt before request =
      .ok (rows, accountId, account, opened))
    (selected : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, earlier ++ market :: later))
    (earlierRan : (earlier.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)).run meter =
      (.ok middle, reached))
    (decoded : isolationMarket controller pool market middle.1 = .ok key)
    (failed : NativePoolSupplyAccounting.MarketDeserFailureAt pool key
      atCharge (isolationEffects middle, reached) failure after) :
    (runPublicWithIsolation controller pool env tokenAt check nftAt call before request).run meter =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), after.2) := by
  apply isolation_error_precedes_funding
  rcases after with ⟨_, _⟩
  have stopped := isolation_market_load_failure_stops_resolution (call := call) (accountId := accountId)
    selected earlierRan decoded (NativePoolSupplyAccounting.load_market_deser_failure failed)
  simp only [resolvePublicWithIsolation, run_bind, run_boundary, openedOk, Except.mapError, stopped]

theorem public_isolation_deser_failure_rolls_back
    {failure : Budget.MeterError} {earlier : List RuntimeVal}
    (openedOk : startPublicAccount controller pool env nftAt before request =
      .ok (rows, accountId, account, opened))
    (selected : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, earlier ++ market :: later))
    (earlierRan : (earlier.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)).run meter =
      (.ok middle, reached))
    (decoded : isolationMarket controller pool market middle.1 = .ok key)
    (failed : NativePoolSupplyAccounting.MarketDeserFailure pool key (isolationEffects middle, reached) failure after) :
    transactPublicWithIsolation controller pool env tokenAt check nftAt call before request meter =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), before, after.2) :=
  public_with_isolation_failure_rolls_back
    (isolation_deser_failure_stops_execution openedOk selected earlierRan decoded failed)

private theorem rejected_pool_batch_stops_execution
    (funded : fundSacBatch pool.address tokenAt check request.caller pool.ledger.contractId
      plan.writeback.positions deposits ready = .ok (entries, fundedState))
    (prepared : preparePoolCall pool entries fundedState = .ok staged)
    (failed : (NativePoolSupplyAccounting.runBatch pool staged.values).run (staged.withCache cache, reached) =
      (.error error, after, charged)) :
    (executeResolvedSupply controller pool env tokenAt check request deposits plan ready cache).run reached =
      (.error error, charged) := by
  have reachedPool : (preparePoolCallMetered pool entries fundedState none).run reached =
      (.ok staged, reached) := by
    simp only [preparePoolCallMetered, run_unchanged, prepared]
  have stopped := pool_batch_failure_stops_call reachedPool failed
  simp only [executeResolvedSupply, fundAndCall, run_bind, run_boundary, funded, Except.mapError, stopped]

/-- The public metered path retains the Pool's failure and charged meter
after token funding. A failed batch skips return encoding and Controller
writeback and restores the original public savepoint. -/
theorem public_pool_batch_failure_rolls_back
    (resolved : (resolvePublicWithIsolation controller pool env nftAt call before request).run meter =
      (.ok (deposits, plan, ready, cache), reached))
    (funded : fundSacBatch pool.address tokenAt check request.caller pool.ledger.contractId
      plan.writeback.positions deposits ready = .ok (entries, fundedState))
    (prepared : preparePoolCall pool entries fundedState = .ok staged)
    (failed : (NativePoolSupplyAccounting.runBatch pool staged.values).run (staged.withCache cache, reached) =
      (.error error, after, charged)) :
    transactPublicWithIsolation controller pool env tokenAt check nftAt call before request meter =
      (.error error, before, charged) := by
  apply public_with_isolation_failure_rolls_back
  rw [accepted_isolation_passes_cache_and_meter resolved]
  exact rejected_pool_batch_stops_execution funded prepared failed

/-- Connect a failed cold decode in a reached Pool leg to public rollback.
The savepoint precedes account resolution, token funding, and all Pool legs. -/
theorem public_pool_deser_failure_rolls_back
    {failure : Budget.MeterError}
    (resolved : (resolvePublicWithIsolation controller pool env nftAt call before request).run meter =
      (.ok (deposits, plan, ready, cache), reached))
    (funded : fundSacBatch pool.address tokenAt check request.caller pool.ledger.contractId
      plan.writeback.positions deposits ready = .ok (entries, fundedState))
    (prepared : preparePoolCall pool entries fundedState = .ok staged)
    (input : staged.values = earlier ++ value :: later)
    (earlierRan : NativePoolSupplyAccounting.BatchExecution pool [] (staged.withCache cache, reached)
      earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry pool.addressId value = some entry)
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (failed : NativePoolSupplyAccounting.MarketDeserFailure pool entry.action.hub_asset middle failure after) :
    transactPublicWithIsolation controller pool env tokenAt check nftAt call before request meter =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), before, after.2) := by
  rcases after with ⟨after, charged⟩
  apply public_pool_batch_failure_rolls_back resolved funded prepared (after := after)
  rw [input]
  exact NativePoolSupplyAccounting.batch_deser_failure_stops_publication earlierRan decoded nonnegative failed

private theorem accepted_execution_uses_pool_finalizer
    (ran : (executeResolvedSupply controller pool env tokenAt check request deposits plan ready cache).run meter =
      (.ok (resolvedId, after), charged)) :
    ∃ reached final fundedMeter,
      (fundAndCall pool tokenAt check request.caller plan.writeback.positions ready deposits cache).run meter =
        (.ok reached, fundedMeter) ∧
      finalizeSupply controller pool.address pool.addressId env (GuestLedger.commitStorageFrame ready.store)
        plan.writeback plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .ok final ∧
      resolvedId = plan.writeback.accountId ∧ after = {final with auth := final.auth.popFrame} := by
  unfold executeResolvedSupply at ran
  obtain ⟨reached, fundedMeter, funded, ran⟩ := metered_succeeded ran
  obtain ⟨final, _, finalized, ran⟩ := metered_succeeded ran
  rw [run_pure] at ran
  cases ran
  exact ⟨reached, final, fundedMeter, funded, finalize_supply_metered_value finalized, rfl, rfl⟩

theorem accepted_public_passes_pool_results_to_finalizer
    (ran : (runPublic controller pool env tokenAt check nftAt call cache before request).run meter =
      (.ok (resolvedId, after), charged)) :
    ∃ deposits plan ready reached final fundedMeter,
      resolvePublic controller pool env nftAt call before request = .ok (deposits, plan, ready) ∧
      (fundAndCall pool tokenAt check request.caller plan.writeback.positions ready deposits cache).run meter =
        (.ok reached, fundedMeter) ∧
      finalizeSupply controller pool.address pool.addressId env (GuestLedger.commitStorageFrame ready.store)
        plan.writeback plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .ok final ∧
      resolvedId = plan.writeback.accountId ∧ after = {final with auth := final.auth.popFrame} := by
  simp only [runPublic, run_bind, run_unchanged] at ran
  cases resolved : resolvePublic controller pool env nftAt call before request with
  | error err =>
    rw [resolved] at ran
    cases ran
  | ok triple =>
    obtain ⟨deposits, plan, ready⟩ := triple
    simp only [resolved] at ran
    obtain ⟨reached, final, fundedMeter, executed⟩ := accepted_execution_uses_pool_finalizer ran
    exact ⟨deposits, plan, ready, reached, final, fundedMeter, rfl, executed⟩

private theorem admitted_payments_distinct
    (ran : admitSupply controller address env before request = .ok (rows, admitted)) :
    (rows.map Prod.fst).Nodup := by
  unfold admitSupply at ran
  obtain ⟨paused, _, remaining⟩ := PoolSupplyHost.exceptSucceeded ran
  cases paused
  · obtain ⟨authorized, _, remaining⟩ := PoolSupplyHost.exceptSucceeded remaining
    obtain ⟨ongoing, _, remaining⟩ := PoolSupplyHost.exceptSucceeded remaining
    cases ongoing
    · obtain ⟨payments, aggregated, final⟩ := PoolSupplyHost.exceptSucceeded remaining
      cases final
      exact (aggregate_supply_success_exact aggregated).2.2.1
    · cases remaining
  · cases remaining

private theorem deposits_distinct_of_payments
    (distinct : (rows.map Prod.fst).Nodup) :
    ((supplyDeposits rows).map Deposit.market).Nodup := by
  let encodeKey (key : controller_aeneas.types.HubAssetKey) : PoolSupplyHost.Key := ⟨key.hub_id, key.asset⟩
  have injective : Function.Injective encodeKey := by
    intro first second eq
    cases first
    cases second
    simpa [encodeKey] using eq
  simpa [supplyDeposits, List.map_map, Function.comp_def, encodeKey] using
    distinct.map injective

private theorem admitted_deposits_distinct
    (accepted : admitSupply controller address env before request = .ok (rows, admitted)) :
    ((supplyDeposits rows).map Deposit.market).Nodup :=
  deposits_distinct_of_payments (admitted_payments_distinct accepted)

theorem resolved_public_input_properties
    (ran : resolvePublic controller pool env nftAt call before request = .ok (deposits, plan, ready)) :
    GuestMap.Ordered plan.writeback.positions ∧ (deposits.map Deposit.market).Nodup := by
  unfold resolvePublic at ran
  obtain ⟨⟨rows, admitted⟩, accepted, remaining⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨⟨resolved, staged⟩, resolution, configured⟩ := PoolSupplyHost.exceptSucceeded remaining
  cases found : checkConfiguredPool controller pool.ledger (GuestLedger.commitStorageFrame staged.store) with
  | error err => simp [found, Except.mapError, Bind.bind, Except.bind] at configured
  | ok accepted =>
    cases accepted
    simp [found, Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure] at configured
    obtain ⟨rfl, rfl, _⟩ := configured
    refine ⟨ControllerSupplyCreation.supply_resolution_starts_with_ordered_positions
      (PoolSupplyHost.exceptUnmap resolution), ?_⟩
    exact admitted_deposits_distinct (PoolSupplyHost.exceptUnmap accepted)

private theorem public_resolution_preserves_pool_rows
    (ran : resolvePublic controller pool env nftAt call before request = .ok (deposits, plan, ready))
    (controllerSeparate : pool.ledger.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft →
      pool.ledger.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows pool.ledger.storage pool.address call) :
    PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address before ready ∧
      RiskLoaderPreservesPoolRows pool.ledger.storage pool.address plan.loadRiskMarkets := by
  unfold resolvePublic at ran
  obtain ⟨⟨rows, admitted⟩, accepted, remaining⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨⟨resolved, staged⟩, resolution, remaining⟩ := PoolSupplyHost.exceptSucceeded remaining
  obtain ⟨configured, _, done⟩ := PoolSupplyHost.exceptSucceeded remaining
  cases configured
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  obtain ⟨_, rfl, rfl⟩ := done
  have admissionFrame := (admitted_supply_frame (PoolSupplyHost.exceptUnmap accepted)).1
  have preserved := PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
    (ctx := pool.ledger.storage) (address := pool.address) (after := admitted) (before := before)
    (fun _ _ _ => by rw [admissionFrame])
  obtain ⟨marketFrame, loader⟩ := ControllerSupplyCreation.supply_resolution_preserves_pool_rows
    controllerSeparate nftSeparate linked (PoolSupplyHost.exceptUnmap resolution)
  exact ⟨preserved.trans marketFrame, loader⟩

private theorem measured_funding_preserves_market_order
    (measured : MeasuredSupplyBatch address tokenAt check caller pool positions before deposits entries after) :
    entries.map (fun entry => entry.action.hub_asset) = deposits.map Deposit.market := by
  induction measured with
  | nil => rfl
  | cons _ _ _ _ market _ _ _ ih => simp only [List.map_cons, market, ih]

/-- The market invariant, read domain and cache consistency are premises
at the prepared Pool ledger before any market leg runs. -/
def PoolCallLedgerEvidence (ctx : NativePoolSupplyAccounting.Context) (entries : List Entry)
    (before : GuestLedger.State) (cache : NativeSupplyStorage.PoolDecodedCache) : Prop :=
  ∀ prepared, preparePoolCall ctx entries before = .ok prepared →
    (∀ entry ∈ entries, NativePoolSupplyAccounting.MarketLedgerAdmitted ctx
      (GuestLedger.commitStorageFrame prepared.state.store) entry.action.hub_asset) ∧
    NativeSupplyStorage.PoolCacheValuesAgree ctx.ledger.storage
      (GuestLedger.commitStorageFrame prepared.state.store) cache

private theorem value_of_preserved_pool_read
    {ctx : NativePoolSupplyAccounting.Context}
    (readable : Storage.enforce ctx.ledger.storage (ctx.ledger.storage.slot .persistent key) .readOnly = .ok ())
    (same : PoolSupplyHost.readPoolData ctx.ledger.storage after key =
      PoolSupplyHost.readPoolData ctx.ledger.storage before key)
    (read : Storage.valueAt before (ctx.ledger.storage.slot .persistent key) = some value) :
    Storage.valueAt after (ctx.ledger.storage.slot .persistent key) = some value := by
  unfold PoolSupplyHost.readPoolData at same
  rw [Storage.get_contract_data_spec, Storage.get_contract_data_spec, readable, read] at same
  cases stored : Storage.valueAt after (ctx.ledger.storage.slot .persistent key) with
  | none => simp [stored, Except.mapError] at same
  | some original =>
    simpa [stored, Except.mapError] using same

private theorem read_admission_of_preserved_pool_data
    (initial : NativePoolSupplyAccounting.ReadAdmitted ctx before key)
    (same : PoolSupplyHost.readPoolData ctx.ledger.storage after key =
      PoolSupplyHost.readPoolData ctx.ledger.storage before key) :
    NativePoolSupplyAccounting.ReadAdmitted ctx after key :=
  ⟨initial.1, fun value read => initial.2 value (value_of_preserved_pool_read initial.1.1 same.symm read)⟩

private theorem market_admission_of_preserved_rows
    (preserved : PoolSupplyHost.PoolRowsPreserved ctx.ledger.storage ctx.address before after)
    (initial : NativePoolSupplyAccounting.MarketLedgerAdmitted ctx
      (GuestLedger.commitStorageFrame before.store) market) :
    NativePoolSupplyAccounting.MarketLedgerAdmitted ctx (GuestLedger.commitStorageFrame after.store) market :=
  ⟨(fun ⟨raw, read⟩ => preserved.invariant (initial.1 ⟨raw, (preserved market).1.symm.trans read⟩)),
    read_admission_of_preserved_pool_data initial.2.1 (preserved market).1,
    read_admission_of_preserved_pool_data initial.2.2 (preserved market).2⟩

/-- In the isolation prefix the only cached Pool rows are readable Params
and State. This lets the cache travel across calls that preserve market data. -/
private def CoherentMarketCache (ctx : NativePoolSupplyAccounting.Context) (state : IsolationState) : Prop :=
  NativeSupplyStorage.PoolCacheValuesAgree ctx.ledger.storage
    (GuestLedger.commitStorageFrame state.1.store) state.2 ∧
  ∀ key row, state.2 key = some row →
    Storage.enforce ctx.ledger.storage (ctx.ledger.storage.slot .persistent key) .readOnly = .ok () ∧
    ∃ market, key = PoolSupplyHost.paramsKey ctx.address market ∨ key = PoolSupplyHost.marketKey ctx.address market

private theorem coherent_market_cache_preserved
    (coherent : CoherentMarketCache ctx (before, cache))
    (frame : PoolSupplyHost.PoolRowsPreserved ctx.ledger.storage ctx.address before after) :
    CoherentMarketCache ctx (after, cache) := by
  refine ⟨?_, coherent.2⟩
  intro key row found
  obtain ⟨readable, market, params | state⟩ := coherent.2 key row found
  · subst key
    exact value_of_preserved_pool_read readable (frame market).1 (coherent.1 _ _ found)
  · subst key
    exact value_of_preserved_pool_read readable (frame market).2 (coherent.1 _ _ found)

private def IsolationRowsAdmitted (ctx : NativePoolSupplyAccounting.Context)
    (state : GuestLedger.State) (market : RuntimeVal) : Prop :=
  ∀ key, ControllerSupplyMarkets.decodeIsolationKey ctx.address ctx.addressId market = .ok key →
    NativePoolSupplyAccounting.ReadAdmitted ctx (GuestLedger.commitStorageFrame state.store)
      (PoolSupplyHost.paramsKey ctx.address key) ∧
    NativePoolSupplyAccounting.ReadAdmitted ctx (GuestLedger.commitStorageFrame state.store)
      (PoolSupplyHost.marketKey ctx.address key)

private theorem isolation_admission_preserved
    (initial : IsolationRowsAdmitted ctx before market)
    (frame : PoolSupplyHost.PoolRowsPreserved ctx.ledger.storage ctx.address before after) :
    IsolationRowsAdmitted ctx after market := by
  intro key decoded
  obtain ⟨params, state⟩ := initial key decoded
  exact ⟨read_admission_of_preserved_pool_data params (frame key).1,
    read_admission_of_preserved_pool_data state (frame key).2⟩

private theorem isolation_step_preserves_ledger_evidence
    (ran : (checkIsolationMarket controller ctx before market).run meter = (.ok after, charged))
    (covered : IsolationRowsAdmitted ctx before.1 market)
    (coherent : CoherentMarketCache ctx before) :
    PoolSupplyHost.PoolRowsPreserved ctx.ledger.storage ctx.address before.1 after.1 ∧
      CoherentMarketCache ctx after := by
  have readDomain : ∀ key, isolationMarket controller ctx market before.1 = .ok key →
      NativePoolSupplyAccounting.ReadAdmitted ctx (GuestLedger.commitStorageFrame before.1.store)
        (PoolSupplyHost.paramsKey ctx.address key) ∧
      NativePoolSupplyAccounting.ReadAdmitted ctx (GuestLedger.commitStorageFrame before.1.store)
        (PoolSupplyHost.marketKey ctx.address key) := by
    intro key resolved
    unfold isolationMarket at resolved
    obtain ⟨_, _, decoded⟩ := PoolSupplyHost.exceptSucceeded resolved
    exact covered key decoded
  obtain ⟨_, _, _, _, loaded, _, final⟩ := accepted_isolation_market_uses_metered_load ran
  obtain ⟨consistent, key, params, state, decoded, cached⟩ :=
    accepted_isolation_market_remembers_rows ran readDomain coherent.1
  obtain ⟨paramAccess, stateAccess⟩ := readDomain key decoded
  refine ⟨?_, consistent, ?_⟩
  · apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
    intro slot _ _
    rw [final, GuestLedger.commit_untouched_storage]
    exact NativePoolSupplyAccounting.load_market_preserves_values loaded slot
  · intro other row found
    by_cases stateKey : other = PoolSupplyHost.marketKey ctx.address key
    · exact ⟨stateKey.symm ▸ stateAccess.1.1, key, .inr stateKey⟩
    by_cases paramsKey : other = PoolSupplyHost.paramsKey ctx.address key
    · exact ⟨paramsKey.symm ▸ paramAccess.1.1, key, .inl paramsKey⟩
    rw [cached] at found
    exact coherent.2 other row (by simpa [NativeSupplyStorage.updatePoolCache, stateKey, paramsKey] using found)

private theorem isolation_fold_preserves_ledger_evidence
    {markets : List RuntimeVal}
    (ran : (markets.foldlM (checkIsolationMarket controller ctx) before).run meter = (.ok after, charged))
    (covered : ∀ market ∈ markets, IsolationRowsAdmitted ctx before.1 market)
    (coherent : CoherentMarketCache ctx before) :
    PoolSupplyHost.PoolRowsPreserved ctx.ledger.storage ctx.address before.1 after.1 ∧
      CoherentMarketCache ctx after := by
  induction markets generalizing before meter with
  | nil =>
    simp only [List.foldlM_nil, run_pure] at ran
    cases ran
    exact ⟨fun _ => ⟨rfl, rfl⟩, coherent⟩
  | cons market rest ih =>
    rw [List.foldlM_cons, run_bind] at ran
    rcases step : (checkIsolationMarket controller ctx before market).run meter with ⟨result, reached⟩
    rw [step] at ran
    cases result with
    | error error => cases ran
    | ok middle =>
      obtain ⟨frame, cached⟩ := isolation_step_preserves_ledger_evidence step (covered _ (by simp)) coherent
      obtain ⟨later, final⟩ := ih ran (fun market mem =>
        isolation_admission_preserved (covered _ (List.mem_cons_of_mem _ mem)) frame) cached
      exact ⟨frame.trans later, final⟩

open NativeStorageProtocol28.NativeStorageHas in
private theorem isolation_scan_market_evidence
    {pool : NativePoolSupplyAccounting.Context} {markets : List RuntimeVal}
    (admission : NativePoolSupplyAccounting.CanonicalPoolAdmission pool)
    (ran : (markets.foldlM (checkIsolationMarket controller pool) before).run meter = (.ok after, charged))
    (domains : ∀ market ∈ markets, ∀ key,
      ControllerSupplyMarkets.decodeIsolationKey pool.address pool.addressId market = .ok key →
      NativePoolSupplyAccounting.MarketAssetIsContract pool key)
    (cached : NativePoolSupplyAccounting.CacheEnvelopesCertified pool before.2) :
    (∀ market ∈ markets, ∀ key,
      ControllerSupplyMarkets.decodeIsolationKey pool.address pool.addressId market = .ok key →
      NativePoolSupplyAccounting.MarketEntryEncodings pool key ∧
        ∀ slot ∈ [PoolSupplyHost.paramsKey pool.address key, PoolSupplyHost.marketKey pool.address key],
          Bridge.contractDataKey (.Contract pool.contract) (ScValEncode.encode slot) .Persistent ∈
            pool.admission.footprint.map Prod.fst) ∧
    NativePoolSupplyAccounting.CacheEnvelopesCertified pool after.2 := by
  induction markets generalizing before meter with
  | nil =>
    simp only [List.foldlM_nil, run_pure] at ran
    cases ran
    exact ⟨by simp, cached⟩
  | cons first later ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨middle, _, step, tail⟩ := metered_succeeded ran
    obtain ⟨key, _, _, resolved, loaded, _, updated⟩ := accepted_isolation_market_uses_metered_load step
    unfold isolationMarket at resolved
    obtain ⟨_, _, decoded⟩ := PoolSupplyHost.exceptSucceeded resolved
    have domain := domains first (List.mem_cons_self ..) key decoded
    obtain ⟨encoded, next⟩ := NativePoolSupplyAccounting.market_load_certifies_entry_encodings
      admission domain cached loaded
    have nextCache : NativePoolSupplyAccounting.CacheEnvelopesCertified pool middle.2 := by
      rw [updated]
      exact next
    obtain ⟨laterMarkets, final⟩ := ih tail
      (fun value present => domains value (List.mem_cons_of_mem _ present)) nextCache
    refine ⟨?_, final⟩
    intro market member selected observed
    rcases List.mem_cons.mp member with sameMarket | inTail
    · subst market
      have same := Except.ok.inj (decoded.symm.trans observed)
      subst selected
      exact ⟨encoded, NativePoolSupplyAccounting.loaded_market_keys_declared
        admission.footprint admission.ledger (domain.address_reads (by decide)) loaded⟩
    · exact laterMarkets market inTail selected observed

private theorem opened_admitted_account_properties
    {openedId : U64}
    (ran : openAdmittedAccount controller nftAt address request rows admitted = .ok (openedId, account, opened)) :
    GuestMap.Ordered account.positions ∧ openedId.val < 2 ^ 32 := by
  unfold openAdmittedAccount at ran
  split at ran
  · obtain ⟨_, _, _, _, _, _, _, empty, _⟩ :=
      ControllerSupplyCreation.created_supply_account_uses_minted_token ran
    exact ⟨by rw [empty]; exact .nil, ControllerSupplyCreation.created_supply_account_id_fits_nft ran⟩
  · obtain ⟨⟨loaded, ready⟩, existing, done⟩ := PoolSupplyHost.exceptSucceeded ran
    cases done
    exact ⟨admitted_supply_account_positions_ordered existing, existing_supply_account_id_fits_nft existing⟩

/-- The extracted Controller sync-read adapter must agree on each actual
metered Pool load. A successful decimals check also advances the source
and native cache relation. -/
def IsolationReadAdapter (pool : NativePoolSupplyAccounting.Context)
    (related : controller_aeneas.context.Context → IsolationState → Prop) : Prop :=
  ∀ source before (key : controller_aeneas.types.HubAssetKey) start observed next charged,
    related source before →
    (NativePoolSupplyAccounting.loadMarket pool ⟨key.hub_id, key.asset⟩).run (isolationEffects before, start) =
      (.ok observed, next, charged) →
    (NativePoolSupplyAccounting.ledgerEnv pool (GuestLedger.commitStorageFrame before.1.store)).params
      key.hub_id key.asset = Result.ok observed.params →
    ∃ (sync : controller_aeneas.types.PoolSyncData) (committed : controller_aeneas.context.Context),
      context.Context.cached_pool_sync_data source key = Result.ok (sync, committed) ∧
      sync.params.asset_decimals = observed.params.asset_decimals ∧
      (3 ≤ observed.params.asset_decimals.val →
        related committed
          ({before.1 with store := GuestLedger.startStorageFrame next.effects.accounting.store}, next.cache))

/-- Encode the SDK market argument from an extracted Controller scan key. -/
def isolationKeyVal (pool : NativePoolSupplyAccounting.Context)
    (market : controller_aeneas.types.HubAssetKey) : RuntimeVal :=
  (positionKey pool.address ⟨market.hub_id, market.asset⟩).value

private theorem isolation_load_reads_source_params
    {market : controller_aeneas.types.HubAssetKey} {before : IsolationState}
    (codec : pool.addressId (pool.address market.asset) = some market.asset)
    (admitted : IsolationRowsAdmitted pool before.1 (isolationKeyVal pool market))
    (coherent : CoherentMarketCache pool before)
    (resolved : isolationMarket controller pool (isolationKeyVal pool market) before.1 = .ok nativeKey)
    (loaded : (NativePoolSupplyAccounting.loadMarket pool nativeKey).run (isolationEffects before, meter) =
      (.ok observed, next, charged)) :
    (NativePoolSupplyAccounting.loadMarket pool ⟨market.hub_id, market.asset⟩).run (isolationEffects before, meter) =
      (.ok observed, next, charged) ∧
    (NativePoolSupplyAccounting.ledgerEnv pool (GuestLedger.commitStorageFrame before.1.store)).params
      market.hub_id market.asset = Result.ok observed.params := by
  unfold isolationMarket at resolved
  obtain ⟨_, _, decoded⟩ := PoolSupplyHost.exceptSucceeded resolved
  have expected := ControllerSupplyMarkets.decode_source_isolation_market market codec
  have keyExact : nativeKey = (⟨market.hub_id, market.asset⟩ : PoolSupplyHost.Key) :=
    Except.ok.inj (decoded.symm.trans expected)
  obtain ⟨params, state⟩ := admitted nativeKey decoded
  have reads := (NativePoolSupplyAccounting.load_market_reads_agree params state coherent.1 loaded).1
  rw [keyExact] at reads
  exact ⟨keyExact ▸ loaded, reads⟩

private theorem empty_isolation_cache_coherent :
    CoherentMarketCache pool (opened, fun _ => none) := by
  constructor <;> (intro key row found; cases found)

private theorem isolation_minimum_decimals :
    controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val = 3 := by
  unfold controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS
  rfl

open ControllerAeneas.Proofs.SupplyIsolation in
private theorem replay_metered_isolation_prefix
    {before after : IsolationState} {start stop : Budget.Meter} {sourceCache : controller_aeneas.context.Context}
    {keys : List controller_aeneas.types.HubAssetKey}
    (adapter : IsolationReadAdapter pool related)
    (ran : ((keys.map (isolationKeyVal pool)).foldlM (checkIsolationMarket controller pool) before).run start =
      (.ok after, stop))
    (domain : ∀ market ∈ keys.map (isolationKeyVal pool), IsolationRowsAdmitted pool before.1 market)
    (codec : ∀ market ∈ keys, pool.addressId (pool.address market.asset) = some market.asset)
    (coherent : CoherentMarketCache pool before)
    (frame : related sourceCache before) :
    ∃ settled, keys.foldlM checkMarket sourceCache = Result.ok settled ∧ related settled after ∧
      PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address before.1 after.1 ∧
      CoherentMarketCache pool after := by
  induction keys generalizing before start sourceCache with
  | nil =>
    simp only [List.map_nil, List.foldlM_nil, run_pure] at ran
    cases ran
    exact ⟨sourceCache, rfl, frame, fun _ => ⟨rfl, rfl⟩, coherent⟩
  | cons key more ih =>
    rw [List.map_cons, List.foldlM_cons] at ran
    obtain ⟨middle, nextMeter, first, later⟩ := metered_succeeded ran
    have admitted := domain (isolationKeyVal pool key) (by simp)
    obtain ⟨rowsFrame, nextCoherent⟩ := isolation_step_preserves_ledger_evidence first admitted coherent
    obtain ⟨_, observed, _, resolvedKey, loaded, enough, updated⟩ := accepted_isolation_market_uses_metered_load first
    obtain ⟨reached, reads⟩ :=
      isolation_load_reads_source_params (codec key (by simp)) admitted coherent resolvedKey loaded
    obtain ⟨sync, committed, returned, same, advances⟩ :=
      adapter sourceCache before key start observed _ nextMeter frame reached reads
    have safe : controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val ≤
        sync.params.asset_decimals.val := by rw [isolation_minimum_decimals, same]; exact enough
    have step : checkMarket sourceCache key = Result.ok committed := by
      simp [checkMarket, returned, massert, safe]
    obtain ⟨settled, completed, final, preserved, cached⟩ := ih later
      (fun market mem => isolation_admission_preserved (domain market (by simp [mem])) rowsFrame)
      (fun market mem => codec market (List.mem_cons_of_mem _ mem))
      nextCoherent (updated.symm ▸ advances enough)
    exact ⟨settled, by simp [List.foldlM_cons, step, completed], final, rowsFrame.trans preserved, cached⟩

open Classical ControllerAeneas.Proofs.SupplyIsolation in
/-- Replay the isolation stage of a successful metered resolution in the
generated Controller guard. Each reached native load supplies the same
decimals as its live ledger parameters. The cache and meter that reached
pricing come from that scan. -/
theorem metered_isolation_replays_generated_guard
    {controller pool call rows accountId account opened meter deposits plan ready cache reached
      env source typed args request nftAt admitted}
    (related : controller_aeneas.context.Context → IsolationState → Prop)
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id)
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted =
      .ok (accountId, account, opened))
    (decoded : decodeLoadedControllerAccount pool.addressId account = .ok typed)
    (covered : ∀ fresh markets,
      ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened = .ok (fresh, markets) →
      ∀ market ∈ markets, IsolationRowsAdmitted pool opened market)
    (adapter : IsolationReadAdapter pool related)
    (initial : related source (opened, fun _ => none))
    (resolved : (isolateAndResolveSupply controller pool call rows accountId account opened).run meter =
      (.ok (deposits, plan, ready, cache), reached)) :
    ∃ fresh markets isolated settled,
      markets.Nodup ∧
      ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened = .ok (fresh, markets) ∧
      (markets.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)).run meter =
        (.ok isolated, reached) ∧
      ControllerSupplyMarkets.finishSupplyMarkets controller pool.ledger pool.info pool.address pool.addressId
        call accountId account rows fresh isolated.1 = .ok (plan, ready) ∧
      cache = isolated.2 ∧
      controller_aeneas.risk.validation.require_whole_unit_isolation env source typed rows = Result.ok settled ∧
      related settled isolated := by
  have roundTrip := ControllerSupplySdk.sdk_aggregation_market_address_round_trips canonical aggregated
  have ordered := (opened_admitted_account_properties accountReady).1
  have unique := (aggregate_supply_success_exact
    (ControllerSupplySdk.sdk_aggregation_uses_decoded_payments aggregated).2).2.2.1
  unfold isolateAndResolveSupply at resolved
  obtain ⟨⟨fresh, markets⟩, prepMeter, prep, resolved⟩ := metered_succeeded resolved
  obtain ⟨isolated, isolatedMeter, isolation, resolved⟩ := metered_succeeded resolved
  obtain ⟨⟨_, _⟩, priceMeter, pricing, resolved⟩ := metered_succeeded resolved
  obtain ⟨_, _, configured, done⟩ := metered_succeeded resolved
  obtain ⟨prepared, prepUncharged⟩ := boundary_succeeded prep
  obtain ⟨priced, priceUncharged⟩ := boundary_succeeded pricing
  obtain ⟨_, configUncharged⟩ := boundary_succeeded configured
  simp only [run_pure] at done
  cases done
  cases prepUncharged
  cases priceUncharged
  cases configUncharged
  obtain ⟨schedule, fits, codec⟩ := ControllerSupplyMarkets.source_isolation_plan_matches_preparation
    canonical roundTrip ordered decoded prepared
  have scanned := isolation
  rw [schedule] at scanned
  have admitted := covered fresh markets prepared
  rw [schedule] at admitted
  obtain ⟨settled, replayed, final, _, _⟩ :=
    replay_metered_isolation_prefix adapter scanned admitted codec empty_isolation_cache_coherent initial
  exact ⟨fresh, markets, isolated, settled,
    ControllerSupplyMarkets.prepared_supply_isolation_markets_distinct canonical roundTrip ordered decoded unique prepared,
    prepared, isolation, priced, rfl, (isolation_exact env source typed rows unique fits).trans replayed, final⟩

open ControllerAeneas.Proofs.PositionLimits ControllerAeneas.Proofs.SupplyIsolation in
/-- The first reached low-decimal read fails both the generated isolation
guard and the metered resolution. The successful prefix supplies the actual
source context and the ledger and cache used by the rejecting load. -/
theorem metered_isolation_low_decimal_replays_generated_guard
    {earlier later : List controller_aeneas.types.HubAssetKey} {accountId : U64}
    (adapter : IsolationReadAdapter pool related)
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id)
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted =
      .ok (accountId, account, opened))
    (decoded : decodeLoadedControllerAccount pool.addressId account = .ok typed)
    (prepared : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, markets))
    (plan : isolationPlan (heldKeys typed .Deposit) (freshMarkets (heldKeys typed .Deposit) rows) =
      earlier ++ market :: later)
    (covered : ∀ value ∈ markets, IsolationRowsAdmitted pool opened value)
    (initial : related source (opened, fun _ => none))
    (prefixRan : ((earlier.map (isolationKeyVal pool)).foldlM (checkIsolationMarket controller pool)
      (opened, fun _ => none)).run meter = (.ok middle, reached))
    (resolved : isolationMarket controller pool (isolationKeyVal pool market) middle.1 = .ok nativeKey)
    (loaded : (NativePoolSupplyAccounting.loadMarket pool nativeKey).run (isolationEffects middle, reached) =
      (.ok observed, afterLoad, charged))
    (low : observed.params.asset_decimals.val < 3) :
    controller_aeneas.risk.validation.require_whole_unit_isolation env source typed rows =
      Result.fail .assertionFailure ∧
    (isolateAndResolveSupply controller pool call rows accountId account opened).run meter =
      (.error (.boundary (.hostError 0 109)), charged) := by
  have roundTrip := ControllerSupplySdk.sdk_aggregation_market_address_round_trips canonical aggregated
  have ordered := (opened_admitted_account_properties accountReady).1
  have unique := (aggregate_supply_success_exact
    (ControllerSupplySdk.sdk_aggregation_uses_decoded_payments aggregated).2).2.2.1
  obtain ⟨schedule, fits, codec⟩ := ControllerSupplyMarkets.source_isolation_plan_matches_preparation
    canonical roundTrip ordered decoded prepared
  change markets = (isolationPlan (heldKeys typed .Deposit) (freshMarkets (heldKeys typed .Deposit) rows)).map
    (isolationKeyVal pool) at schedule
  rw [plan, List.map_append, List.map_cons] at schedule
  rw [plan] at codec
  have prefixDomain : ∀ value ∈ earlier.map (isolationKeyVal pool), IsolationRowsAdmitted pool opened value :=
    fun value member => covered value (schedule ▸ List.mem_append_left _ member)
  have reachedDomain := covered (isolationKeyVal pool market)
    (schedule ▸ List.mem_append_right _ (List.mem_cons_self ..))
  obtain ⟨settled, passed, stillRelated, frame, coherent⟩ :=
    replay_metered_isolation_prefix adapter prefixRan prefixDomain
      (fun key member => codec key (List.mem_append_left _ member)) empty_isolation_cache_coherent initial
  obtain ⟨reachedLoad, reads⟩ := isolation_load_reads_source_params
    (codec market (List.mem_append_right _ (List.mem_cons_self ..)))
    (isolation_admission_preserved reachedDomain frame) coherent resolved loaded
  obtain ⟨sync, committed, returned, same, _⟩ :=
    adapter settled middle market reached observed afterLoad charged stillRelated reachedLoad reads
  have below : sync.params.asset_decimals < controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS := by
    rw [UScalar.lt_equiv, isolation_minimum_decimals, same]
    exact low
  refine ⟨isolation_rejects_low_decimal unique fits plan passed returned below, ?_⟩
  exact isolation_scan_failure_stops_resolution (schedule ▸ prepared) prefixRan
    (isolation_market_rejects_low_decimal resolved loaded low)

private theorem opened_account_properties
    (ran : startPublicAccount controller pool env nftAt before request = .ok (rows, accountId, account, opened))
    (controllerSeparate : pool.ledger.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft →
      pool.ledger.storage.currentContract ≠ nft.storage.currentContract) :
    PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address before opened ∧
      GuestMap.Ordered account.positions ∧ ((supplyDeposits rows).map Deposit.market).Nodup := by
  unfold startPublicAccount at ran
  obtain ⟨⟨payments, admitted⟩, accepted, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  have clean := (admitted_supply_frame accepted).1
  have frame := PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
    (ctx := pool.ledger.storage) (address := pool.address) (after := admitted) (before := before)
    (fun _ _ _ => by rw [clean])
  by_cases new : request.accountId = 0#u64
  · simp only [openAdmittedAccount, ite_eq_left new] at ran
    obtain ⟨⟨id, created, next⟩, minted, done⟩ := PoolSupplyHost.exceptSucceeded ran
    cases done
    obtain ⟨_, _, _, _, _, _, _, empty, _⟩ :=
      ControllerSupplyCreation.created_supply_account_uses_minted_token minted
    exact ⟨frame.trans (ControllerSupplyCreation.created_account_preserves_pool_rows
      controllerSeparate nftSeparate minted), by rw [empty]; exact .nil, admitted_deposits_distinct accepted⟩
  · simp only [openAdmittedAccount, ite_eq_right new] at ran
    obtain ⟨⟨_, _, _⟩, opened, done⟩ := PoolSupplyHost.exceptSucceeded ran
    cases done
    obtain ⟨⟨_, _⟩, existing, done⟩ := PoolSupplyHost.exceptSucceeded opened
    cases done
    exact ⟨frame.trans (existing_supply_admission_preserves_pool_rows existing),
      admitted_supply_account_positions_ordered existing, admitted_deposits_distinct accepted⟩

/-- Ledger coverage at transaction entry for the deposits and for the
markets selected by the whole-unit isolation rule. -/
def PublicSupplyLedgerAdmitted (controller : GuestLedger.Context) (pool : NativePoolSupplyAccounting.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (before : GuestLedger.State) (request : SupplyRequest) : Prop :=
  ∀ rows accountId account opened fresh markets,
    startPublicAccount controller pool env nftAt before request = .ok (rows, accountId, account, opened) →
    ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened = .ok (fresh, markets) →
    (∀ deposit ∈ supplyDeposits rows, NativePoolSupplyAccounting.MarketLedgerAdmitted pool
      (GuestLedger.commitStorageFrame before.store) deposit.market) ∧
    ∀ market ∈ markets, IsolationRowsAdmitted pool before market

def SupplyNativeRowsForMarkets (pool : NativePoolSupplyAccounting.Context)
    (before : GuestLedger.State) (rows : List Payment) (markets : List RuntimeVal) : Prop :=
  (∀ deposit ∈ supplyDeposits rows, NativePoolSupplyAccounting.MarketNativeRows pool
    (GuestLedger.commitStorageFrame before.store) deposit.market) ∧
  (∀ market ∈ markets, ∀ key,
    ControllerSupplyMarkets.decodeIsolationKey pool.address pool.addressId market = .ok key →
    NativePoolSupplyAccounting.MarketNativeRows pool (GuestLedger.commitStorageFrame before.store) key)

/-- Native row correspondence restricted to the markets selected by the
accepted Controller resolution. Market enrollment is checked by live reads. -/
def PublicSupplyNativeRows (controller : GuestLedger.Context) (pool : NativePoolSupplyAccounting.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (before : GuestLedger.State) (request : SupplyRequest) : Prop :=
  ∀ rows accountId account opened fresh markets,
    startPublicAccount controller pool env nftAt before request = .ok (rows, accountId, account, opened) →
    ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened = .ok (fresh, markets) →
    SupplyNativeRowsForMarkets pool before rows markets

private theorem native_rows_admit_supply_markets {tracked : PoolSupplyHost.Key → Prop}
    {rows : List Payment} {markets : List RuntimeVal}
    (covered : PoolSupplyHost.MarketParamsCovered (PoolSupplyHost.marketAccountingView pool.ledger.storage)
      pool.address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ market, tracked market →
      PoolSupplyHost.StoredSupplyInvariant (PoolSupplyHost.marketAccountingView pool.ledger.storage)
        pool.info.timestamp pool.address pool.addressId (GuestLedger.commitStorageFrame before.store) market)
    (distinct : (pool.admission.ledger.map Prod.fst).toList.Nodup)
    (native : SupplyNativeRowsForMarkets pool before rows markets) :
    (∀ deposit ∈ supplyDeposits rows, NativePoolSupplyAccounting.MarketLedgerAdmitted pool
      (GuestLedger.commitStorageFrame before.store) deposit.market) ∧
    ∀ market ∈ markets, IsolationRowsAdmitted pool before market := by
  obtain ⟨depositRows, isolationRows⟩ := native
  refine ⟨?_, ?_⟩
  · intro deposit member
    obtain ⟨params, state⟩ := NativePoolSupplyAccounting.market_native_rows_admit_reads distinct
      (depositRows deposit member)
    exact NativePoolSupplyAccounting.market_ledger_admitted_from_stored_accounting covered healthy params state
  · intro market member key decoded
    exact NativePoolSupplyAccounting.market_native_rows_admit_reads distinct (isolationRows market member key decoded)

theorem public_supply_admission_from_stored_accounting {tracked : PoolSupplyHost.Key → Prop}
    (covered : PoolSupplyHost.MarketParamsCovered (PoolSupplyHost.marketAccountingView pool.ledger.storage)
      pool.address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ market, tracked market →
      PoolSupplyHost.StoredSupplyInvariant (PoolSupplyHost.marketAccountingView pool.ledger.storage)
        pool.info.timestamp pool.address pool.addressId (GuestLedger.commitStorageFrame before.store) market)
    (distinct : (pool.admission.ledger.map Prod.fst).toList.Nodup)
    (native : PublicSupplyNativeRows controller pool env nftAt before request) :
    PublicSupplyLedgerAdmitted controller pool env nftAt before request :=
  fun _ _ _ _ _ _ accepted prepared =>
    native_rows_admit_supply_markets covered healthy distinct (native _ _ _ _ _ _ accepted prepared)

private theorem isolation_fold_preserves_nonce
    (slot : Storage.Slot Unit AuthNonce.Key) {markets : List RuntimeVal}
    (ran : (markets.foldlM (checkIsolationMarket controller ctx) before).run meter = (.ok after, charged)) :
    PoolSupplyHost.signedNonceAt after.1 slot = PoolSupplyHost.signedNonceAt before.1 slot := by
  induction markets generalizing before meter with
  | nil =>
    simp only [List.foldlM_nil, run_pure] at ran
    cases ran
    rfl
  | cons market rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨middle, _, first, later⟩ := metered_succeeded ran
    obtain ⟨_, _, _, _, _, _, frame⟩ := accepted_isolation_market_uses_metered_load first
    exact (ih later).trans (by rw [frame]; rfl)

theorem isolation_and_prices_preserve_nonce
    {id : U64}
    (slot : Storage.Slot Unit AuthNonce.Key)
    (linked : ControllerSupplyMarkets.PricesPreserveNonce slot call)
    (ran : (isolateAndResolveSupply controller pool call rows id account opened).run meter =
      (.ok (deposits, plan, ready, cache), reached)) :
    PoolSupplyHost.signedNonceAt ready slot = PoolSupplyHost.signedNonceAt opened slot ∧
      RiskLoaderPreservesNonce slot plan.loadRiskMarkets := by
  unfold isolateAndResolveSupply at ran
  obtain ⟨⟨_, _⟩, _, _, ran⟩ := metered_succeeded ran
  obtain ⟨⟨_, _⟩, _, isolation, ran⟩ := metered_succeeded ran
  obtain ⟨⟨_, _⟩, _, finish, ran⟩ := metered_succeeded ran
  obtain ⟨_, _, _, done⟩ := metered_succeeded ran
  simp only [run_pure] at done
  cases done
  obtain ⟨priced, loader⟩ := ControllerSupplyMarkets.finished_supply_markets_preserve_nonce slot linked
    (boundary_succeeded finish).1
  exact ⟨priced.trans (isolation_fold_preserves_nonce slot isolation), loader⟩

private theorem isolation_resolution_ledger_evidence
    {openedId : U64}
    (ran : (isolateAndResolveSupply controller pool call rows openedId account opened).run meter =
      (.ok (deposits, plan, ready, cache), reached))
    (openedFrame : PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address before opened)
    (ordered : GuestMap.Ordered account.positions)
    (distinct : ((supplyDeposits rows).map Deposit.market).Nodup)
    (admission : ∀ fresh markets,
      ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened = .ok (fresh, markets) →
      ∀ isolated isolationMeter,
      (markets.foldlM (checkIsolationMarket controller pool) (opened, fun _ => none)).run meter =
        (.ok isolated, isolationMeter) →
      isolated.2 = cache →
      (∀ deposit ∈ supplyDeposits rows, NativePoolSupplyAccounting.MarketLedgerAdmitted pool
        (GuestLedger.commitStorageFrame before.store) deposit.market) ∧
      ∀ market ∈ markets, IsolationRowsAdmitted pool before market)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows pool.ledger.storage pool.address call) :
    ((deposits.map Deposit.market).Nodup ∧ GuestMap.Ordered plan.writeback.positions) ∧
    RiskLoaderPreservesPoolRows pool.ledger.storage pool.address plan.loadRiskMarkets ∧
    (∀ deposit ∈ deposits, NativePoolSupplyAccounting.MarketLedgerAdmitted pool
      (GuestLedger.commitStorageFrame ready.store) deposit.market) ∧
    CoherentMarketCache pool (ready, cache) := by
  unfold isolateAndResolveSupply at ran
  obtain ⟨⟨fresh, markets⟩, prepareMeter, prepare, ran⟩ := metered_succeeded ran
  obtain ⟨⟨checked, warmed⟩, isolationMeter, isolation, ran⟩ := metered_succeeded ran
  obtain ⟨⟨resolved, staged⟩, _, finish, ran⟩ := metered_succeeded ran
  obtain ⟨_, _, _, done⟩ := metered_succeeded ran
  simp only [run_pure] at done
  cases done
  obtain ⟨prepared, sameMeter⟩ := boundary_succeeded prepare
  cases sameMeter
  obtain ⟨admitted, reads⟩ := admission _ _ prepared _ _ isolation rfl
  obtain ⟨isolatedFrame, coherent⟩ := isolation_fold_preserves_ledger_evidence isolation
    (fun market mem => isolation_admission_preserved (reads market mem) openedFrame)
    ⟨NativeSupplyStorage.empty_pool_cache_agrees _ _, by intro _ _ miss; cases miss⟩
  obtain ⟨finishedFrame, loader, positions⟩ :=
    ControllerSupplyMarkets.finished_supply_markets_preserve_pool_rows linked (boundary_succeeded finish).1
  have frame := openedFrame.trans (isolatedFrame.trans finishedFrame)
  exact ⟨⟨distinct, positions ▸ ordered⟩, loader,
    fun deposit mem => market_admission_of_preserved_rows frame (admitted deposit mem),
    coherent_market_cache_preserved coherent finishedFrame⟩

private theorem resolved_isolation_ledger_evidence
    (ran : (resolvePublicWithIsolation controller pool env nftAt call before request).run meter =
      (.ok (deposits, plan, ready, cache), reached))
    (initial : PublicSupplyLedgerAdmitted controller pool env nftAt before request)
    (controllerSeparate : pool.ledger.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft →
      pool.ledger.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows pool.ledger.storage pool.address call) :
    ((deposits.map Deposit.market).Nodup ∧ GuestMap.Ordered plan.writeback.positions) ∧
    RiskLoaderPreservesPoolRows pool.ledger.storage pool.address plan.loadRiskMarkets ∧
    (∀ deposit ∈ deposits, NativePoolSupplyAccounting.MarketLedgerAdmitted pool
      (GuestLedger.commitStorageFrame ready.store) deposit.market) ∧
    CoherentMarketCache pool (ready, cache) := by
  unfold resolvePublicWithIsolation at ran
  obtain ⟨⟨rows, accountId, account, opened⟩, _, start, ran⟩ := metered_succeeded ran
  have started := (boundary_succeeded start).1
  obtain ⟨openedFrame, ordered, distinct⟩ := opened_account_properties started controllerSeparate nftSeparate
  exact isolation_resolution_ledger_evidence ran openedFrame ordered distinct
    (fun fresh markets prepared _ _ _ _ => initial _ _ _ _ fresh markets started prepared) linked

/-- Funding and child preparation preserve the admitted market values. The
cache can be coupled separately, or instantiated with the empty cache. -/
theorem pool_call_ledger_evidence_before_funding
    (funded : MeasuredSupplyBatch ctx.address tokenAt check caller ctx.ledger.contractId positions
      before deposits entries after)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage check)
    (initial : ∀ deposit ∈ deposits, NativePoolSupplyAccounting.MarketLedgerAdmitted ctx
      (GuestLedger.commitStorageFrame before.store) deposit.market)
    (coherent : ∀ prepared, preparePoolCall ctx entries after = .ok prepared →
      NativeSupplyStorage.PoolCacheValuesAgree ctx.ledger.storage
        (GuestLedger.commitStorageFrame prepared.state.store) cache) :
    PoolCallLedgerEvidence ctx entries after cache := by
  intro prepared checked
  have preserved := (measured_supply_preserves_pool_rows (ctx := ctx.ledger.storage) funded authFrame).trans
    (prepared_pool_preserves_market_values checked)
  refine ⟨?_, coherent prepared checked⟩
  have admitted := measured_supply_covers_markets funded
    (NativePoolSupplyAccounting.MarketLedgerAdmitted ctx (GuestLedger.commitStorageFrame before.store)) initial
  intro entry member
  exact market_admission_of_preserved_rows preserved (admitted entry member)

private theorem funded_pool_readiness_of_distinct_deposits
    {request : SupplyRequest} {plan : ResolvedSupply}
    (distinct : (deposits.map Deposit.market).Nodup)
    (funded : (fundAndCall pool tokenAt check request.caller plan.writeback.positions admitted deposits cache).run
      meter = (.ok reached, charged))
    (codec : ∀ deposit ∈ deposits, pool.addressId (pool.address deposit.market.asset) = some deposit.market.asset)
    (ledger : PoolCallLedgerEvidence pool reached.entries reached.funded cache) :
    PoolCallMarketsReady pool reached.entries reached.funded cache meter := by
  obtain ⟨measured, _⟩ := funded_call_uses_measured_receipts funded
  rw [← measured_funding_preserves_market_order measured] at distinct
  intro prepared checked
  obtain ⟨initial, coherent⟩ := ledger prepared checked
  have entryCodec := measured_supply_covers_markets measured
    (fun key => pool.addressId (pool.address key.asset) = some key.asset) codec
  exact NativePoolSupplyAccounting.batch_ready_from_admitted_initial_ledger distinct entryCodec initial coherent

theorem funded_pool_readiness_from_ledger
    (resolved : resolvePublic controller pool env nftAt call before request = .ok (deposits, plan, admitted))
    (funded : (fundAndCall pool tokenAt check request.caller plan.writeback.positions admitted deposits cache).run
      meter = (.ok reached, charged))
    (codec : ∀ asset, pool.addressId (pool.address asset) = some asset)
    (ledger : PoolCallLedgerEvidence pool reached.entries reached.funded cache) :
    PoolCallMarketsReady pool reached.entries reached.funded cache meter :=
  funded_pool_readiness_of_distinct_deposits (resolved_public_input_properties resolved).2 funded (fun deposit _ => codec deposit.market.asset) ledger

/-- In the linked model, public Supply credits its measured receipts, merges
the corresponding Pool results, and returns the resolved account ID. -/
theorem accepted_public_supply_credits_receipts_and_writes
    (ran : (runPublic controller pool env tokenAt check nftAt call cache before request).run meter =
      (.ok (resolvedId, after), charged))
    (codec : ∀ asset, pool.addressId (pool.address asset) = some asset) :
    ∃ (deposits : List Deposit) (plan : ResolvedSupply) (ready : GuestLedger.State)
      (reached : FundedCall) (final : GuestLedger.State) (fundedMeter : Budget.Meter),
      resolvePublic controller pool env nftAt call before request = .ok (deposits, plan, ready) ∧
      (fundAndCall pool tokenAt check request.caller plan.writeback.positions ready deposits cache).run meter =
        (.ok reached, fundedMeter) ∧
      finalizeSupply controller pool.address pool.addressId env (GuestLedger.commitStorageFrame ready.store)
        plan.writeback plan.loadRiskMarkets reached.pool.state reached.entries
        (.vector ((reached.pool.legs.map fun leg => leg.result.1).map PoolSupplyHost.mutationVal)) = .ok final ∧
      MeasuredSupplyBatch pool.address tokenAt check request.caller pool.ledger.contractId
        plan.writeback.positions ready deposits reached.entries reached.funded ∧
      List.Forall₂ (fun entry leg => leg.result.1.actual_amount = entry.action.amount)
        reached.entries reached.pool.legs ∧
      SupplyWritebackEffects controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (reached.pool.legs.map fun leg => leg.result.1) final ∧
      resolvedId = plan.writeback.accountId ∧ after = {final with auth := final.auth.popFrame} := by
  obtain ⟨deposits, plan, ready, reached, final, fundedMeter, resolved, funded, finalized, returnedId, done⟩ :=
    accepted_public_passes_pool_results_to_finalizer ran
  obtain ⟨measured, matched, returned⟩ := funded_pool_credits_measured_receipts funded
    (fun deposit _ => codec deposit.market.asset)
  rw [returned] at finalized
  have encoded : .vector (reached.pool.legs.map fun leg => PoolSupplyHost.mutationVal leg.result.1) =
      RuntimeVal.vector ((reached.pool.legs.map fun leg => leg.result.1).map PoolSupplyHost.mutationVal) := by
    rw [List.map_map]
    rfl
  rw [encoded] at finalized
  have writeback := finalized_supply_has_writeback_effects
    (resolved_public_input_properties resolved).1 (measured_supply_reads_old_positions measured) finalized
  exact ⟨deposits, plan, ready, reached, final, fundedMeter, resolved, funded, finalized,
    measured, matched, writeback, returnedId, done⟩

/-- Every committed Controller entry uses the floor-rounded mint from its
actual Pool leg and increases spoke supply usage by that same mint.
Controller writeback preserves the Pool's committed market values. -/
theorem accepted_public_supply_persists_pool_mints
    (ran : (runPublic controller pool env tokenAt check nftAt call cache before request).run meter =
      (.ok (resolvedId, after), charged))
    (codec : ∀ asset, pool.addressId (pool.address asset) = some asset)
    (controllerSeparate : pool.ledger.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft →
      pool.ledger.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows pool.ledger.storage pool.address call)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage check)
    (ledger : ∀ deposits plan admitted,
      resolvePublic controller pool env nftAt call before request = .ok (deposits, plan, admitted) →
      ∀ deposit ∈ deposits, NativePoolSupplyAccounting.MarketLedgerAdmitted pool
        (GuestLedger.commitStorageFrame before.store) deposit.market)
    (coherent : ∀ deposits plan admitted reached prepared fundedMeter,
      resolvePublic controller pool env nftAt call before request = .ok (deposits, plan, admitted) →
      (fundAndCall pool tokenAt check request.caller plan.writeback.positions admitted deposits cache).run meter =
        (.ok reached, fundedMeter) →
      preparePoolCall pool reached.entries reached.funded = .ok prepared →
      NativeSupplyStorage.PoolCacheValuesAgree pool.ledger.storage
        (GuestLedger.commitStorageFrame prepared.state.store) cache) :
    ∃ (deposits : List Deposit) (plan : ResolvedSupply) (admitted : GuestLedger.State)
      (reached : FundedCall) (final : GuestLedger.State),
      MeasuredSupplyBatch pool.address tokenAt check request.caller pool.ledger.contractId
        plan.writeback.positions admitted deposits reached.entries reached.funded ∧
      SupplyWritesPoolMints controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame admitted.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (reached.pool.legs.map NativePoolSupplyAccounting.Leg.result) final ∧
      PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address reached.pool.state final ∧
      resolvedId = plan.writeback.accountId ∧ after = {final with auth := final.auth.popFrame} := by
  obtain ⟨deposits, plan, admitted, reached, final, fundedMeter, resolved, funded, finalized,
      measured, _, writeback, returned, done⟩ :=
    accepted_public_supply_credits_receipts_and_writes ran codec
  obtain ⟨frame, loader⟩ := public_resolution_preserves_pool_rows resolved controllerSeparate nftSeparate linked
  have childEvidence := pool_call_ledger_evidence_before_funding measured authFrame
    (fun deposit member => market_admission_of_preserved_rows frame
      (ledger deposits plan admitted resolved deposit member))
    (fun prepared ready => coherent deposits plan admitted reached prepared fundedMeter resolved funded ready)
  have ready := funded_pool_readiness_from_ledger resolved funded codec childEvidence
  obtain ⟨distinct, minted⟩ := funded_pool_accounts_for_mints funded
    (fun deposit _ => codec deposit.market.asset) ready
  have effects : SupplyWritebackEffects controller pool.address pool.addressId env
      (GuestLedger.commitStorageFrame admitted.store) plan.writeback plan.loadRiskMarkets reached.pool.state
      reached.entries ((reached.pool.legs.map NativePoolSupplyAccounting.Leg.result).map Prod.fst) final := by
    simpa only [List.map_map, Function.comp_def] using writeback
  exact ⟨deposits, plan, admitted, reached, final, measured,
    supply_writeback_credits_pool_mints effects distinct minted,
    finalized_supply_preserves_pool_rows controllerSeparate loader finalized, returned, done⟩

/-- Transaction-entry market coverage suffices for the metered path from
isolation through settlement. The Pool's mint determines both Controller
writes and the Pool keeps its committed market values after writeback. -/
theorem accepted_public_with_isolation_accounts_for_mints
    (ran : (runPublicWithIsolation controller pool env tokenAt check nftAt call before request).run meter =
      (.ok (resolvedId, after), charged))
    (codec : ∀ asset, pool.addressId (pool.address asset) = some asset)
    (controllerSeparate : pool.ledger.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft →
      pool.ledger.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows pool.ledger.storage pool.address call)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage check)
    (initial : PublicSupplyLedgerAdmitted controller pool env nftAt before request) :
    ∃ (deposits : List Deposit) (plan : ResolvedSupply) (ready : GuestLedger.State)
      (reached : FundedCall) (final : GuestLedger.State),
      MeasuredSupplyBatch pool.address tokenAt check request.caller pool.ledger.contractId
        plan.writeback.positions ready deposits reached.entries reached.funded ∧
      SupplyWritesPoolMints controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (reached.pool.legs.map NativePoolSupplyAccounting.Leg.result) final ∧
      SupplyWritebackEffects controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries ((reached.pool.legs.map NativePoolSupplyAccounting.Leg.result).map Prod.fst) final ∧
      PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address reached.pool.state final ∧
      resolvedId = plan.writeback.accountId ∧ after = {final with auth := final.auth.popFrame} := by
  unfold runPublicWithIsolation at ran
  obtain ⟨⟨deposits, plan, ready, cache⟩, reachedMeter, resolved, executed⟩ := metered_succeeded ran
  obtain ⟨reached, final, _, funded, finalized, returned, committed⟩ :=
    accepted_execution_uses_pool_finalizer executed
  obtain ⟨⟨distinct, ordered⟩, loader, admitted, coherent⟩ :=
    resolved_isolation_ledger_evidence resolved initial controllerSeparate nftSeparate linked
  obtain ⟨measured, _, wire⟩ := funded_pool_credits_measured_receipts funded
    (fun deposit _ => codec deposit.market.asset)
  have childEvidence := pool_call_ledger_evidence_before_funding measured authFrame admitted
    (fun prepared checked => by
      have fundingFrame := measured_supply_preserves_pool_rows (ctx := pool.ledger.storage) measured authFrame
      have preparationFrame := prepared_pool_preserves_market_values checked
      exact (coherent_market_cache_preserved coherent (fundingFrame.trans preparationFrame)).1)
  have readyForPool := funded_pool_readiness_of_distinct_deposits distinct funded (fun deposit _ => codec deposit.market.asset) childEvidence
  obtain ⟨distinctPositions, minted⟩ := funded_pool_accounts_for_mints funded
    (fun deposit _ => codec deposit.market.asset) readyForPool
  rw [wire] at finalized
  have finalizedTyped : finalizeSupply controller pool.address pool.addressId env
      (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
      reached.entries (.vector (((reached.pool.legs.map NativePoolSupplyAccounting.Leg.result).map Prod.fst).map
        PoolSupplyHost.mutationVal)) = .ok final := by
    simpa only [List.map_map, Function.comp_def] using finalized
  have effects := finalized_supply_has_writeback_effects ordered (measured_supply_reads_old_positions measured)
    finalizedTyped
  exact ⟨deposits, plan, ready, reached, final, measured,
    supply_writeback_credits_pool_mints effects distinctPositions minted, effects,
    finalized_supply_preserves_pool_rows controllerSeparate loader finalizedTyped, returned, committed⟩

noncomputable def transactPublic (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry)
    (check : StellarAsset.Authorize) (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (cache : NativeSupplyStorage.PoolDecodedCache) (before : GuestLedger.State) (request : SupplyRequest)
    (meter : Budget.Meter) : Except SupplyError U64 × GuestLedger.State × Budget.Meter :=
  publishPublicResult before ((runPublic controller pool env tokenAt check nftAt call cache before request).run meter)

theorem public_failure_restores_full_savepoint
    (failed : (runPublic controller pool env tokenAt check nftAt call cache before request).run meter =
      (.error error, charged)) :
    transactPublic controller pool env tokenAt check nftAt call cache before request meter =
      (.error error, before, charged) := by
  simp [transactPublic, failed, publishPublicResult]

/-- Failure after funding, Pool writes and Pool publication returns the
original ledger and the already charged Pool meter. -/
theorem controller_writeback_failure_reverts_funded_pool
    (resolved : resolvePublic controller pool env nftAt call before request = .ok (deposits, plan, ready))
    (funded : (fundAndCall pool tokenAt check request.caller plan.writeback.positions ready deposits cache).run
      meter = (.ok reached, charged))
    (failed : finalizeSupply controller pool.address pool.addressId env
      (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
      reached.entries reached.pool.returned = .error error) :
    transactPublic controller pool env tokenAt check nftAt call cache before request meter =
      (.error (.boundary error), before, charged) := by
  apply public_failure_restores_full_savepoint
  have stopped := finalize_supply_metered_stage_failure (plan := plan) (meter := charged) failed
  simp only [runPublic, executeResolvedSupply, run_bind, run_unchanged, resolved, funded, stopped]

/-- The selected account path starts with an empty Controller cache.
Metadata and portfolio reads retain their reached cache, which survives the
subsequent linked calls to other contracts. -/
def openAccountTrackingReads (controller : GuestLedger.Context) (pool : NativePoolSupplyAccounting.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (request : SupplyRequest) (rows : List Payment)
    (admitted : GuestLedger.State) (nftEntry : Option NftEntry := none) :
    Metered ((U64 × ExistingSupplyAccount × GuestLedger.State) × NativeSupplyStorage.PoolDecodedCache) := do
  if request.accountId = 0#u64 then
    let opened ← boundary (ControllerSupplyCreation.createAccount controller nftAt request admitted)
    return (opened, fun _ => none)
  else
    let ((account, ready), decoded) ←
      (admitExistingSupplyAccountObservingReads liftControllerRead (meterControllerRead controller pool)
        (enterAndMeterNftOwner pool nftEntry)
        controller nftAt pool.address admitted request rows).run (fun _ => none)
    return ((request.accountId, account, ready), decoded)

/-- A reached absent metadata row rejects the existing-account Supply
path after the read and before NFT lookup, with the read's meter. -/
theorem tracked_supply_missing_account_meta
    (existing : request.accountId ≠ 0#u64)
    (readable : Storage.enforce controller.storage
      (controller.storage.slot .persistent (accountKey "AccountMeta" request.accountId)) .readOnly = .ok ())
    (absent : Storage.valueAt (GuestLedger.commitStorageFrame admitted.store)
      (controller.storage.slot .persistent (accountKey "AccountMeta" request.accountId)) = none)
    (readCharged : ((meterControllerRead controller pool
      (GuestLedger.commitStorageFrame admitted.store) (accountKey "AccountMeta" request.accountId)
      (fun value => if supplyAccountMetaValid value then some 2073600 else none)).run (fun _ => none)).run meter =
        (.ok ((), cache), charged)) :
    (openAccountTrackingReads controller pool nftAt request rows admitted).run meter =
      (.error (.boundary (.hostError 0 24)), charged) := by
  have observed := missing_account_meta_read readable absent
  simp only [openAccountTrackingReads, existing, ↓reduceIte, run_bind,
    admitExistingSupplyAccountObservingReads, admitExistingSupplyAccountWith,
    loadExistingSupplyAccountObservingReads, loadExistingSupplyAccountWith]
  simp only [StateT.run, Bind.bind, StateT.bind]
  simp only [StateT.run] at readCharged
  simp only [run_except_bind, readCharged, observed]
  rfl

/-- The selected NFT read is reached only after valid Controller
metadata. Its budget error stops before either portfolio read. -/
theorem tracked_supply_nft_owner_budget_failure
    (existing : request.accountId ≠ 0#u64)
    (readCharged : ((meterControllerRead controller pool
      (GuestLedger.commitStorageFrame admitted.store) (accountKey "AccountMeta" request.accountId)
      (fun value => if supplyAccountMetaValid value then some 2073600 else none)).run (fun _ => none)).run meter =
        (.ok ((), cache), afterMeta))
    (metadata : readSupplyAccountMeta controller (GuestLedger.commitStorageFrame admitted.store)
      (accountKey "AccountMeta" request.accountId) =
        .ok (some (.map [(.symbol modeField, .u32 mode), (.symbol spokeField, .u32 spoke)]), withMeta))
    (valid : supplyMetaFieldsValid modeField mode spokeField = true)
    (target : resolveNftOwnerTarget controller nftAt withMeta request.accountId = .ok (nft, tokenId))
    (ownerRead : NativeControllerStorage.runStorageRead (controllerStorageContext nft pool) withMeta
      (nftOwnerKey tokenId) (fun _ => none) afterMeta = (.ok (some raw, childCache), afterRead))
    (consistent : Storage.valueAt withMeta (nft.storage.slot .persistent (nftOwnerKey tokenId)) = some raw)
    (decodedOwner : StellarAsset.address raw = .ok owner)
    (denied : NativeControllerStorage.runStorageRenewalAt (controllerStorageContext nft pool) withMeta
      (nftOwnerKey tokenId) nftOwnerTtlThreshold nftOwnerTtlWindow childCache afterRead = (.error (.hostError 7 5), charged)) :
    (openAccountTrackingReads controller pool nftAt request rows admitted).run meter =
      (.error (.boundary (.hostError 7 5)), charged) := by
  have failed := metered_nft_owner_renewal_budget_failure (cache := cache) ownerRead consistent decodedOwner denied
  simp only [openAccountTrackingReads, existing, ↓reduceIte, run_bind,
    admitExistingSupplyAccountObservingReads, admitExistingSupplyAccountWith,
    loadExistingSupplyAccountObservingReads, loadExistingSupplyAccountWith, resolveNftOwnerWith]
  simp only [StateT.run] at readCharged failed
  simp only [StateT.run, Bind.bind, StateT.bind, run_except_bind, readCharged, metadata,
    valid, ↓reduceIte, target, liftControllerRead, run_boundary, Except.mapError, run_pure,
    enterAndMeterNftOwner, failed]

/-- A mismatched stored spoke stops after the reached metered account
reads, before any entitlement observation. -/
theorem tracked_supply_spoke_mismatch
    (existing : request.accountId ≠ 0#u64)
    (loaded : ((loadExistingSupplyAccountObservingReads liftControllerRead (meterControllerRead controller pool)
      (meterNftOwner pool)
      controller nftAt (GuestLedger.commitStorageFrame admitted.store) request.accountId).run
        (fun _ => none)).run meter = (.ok ((account, loadedStore), cache), charged))
    (mismatch : account.spoke ≠ request.spoke) :
    (openAccountTrackingReads controller pool nftAt request rows admitted).run meter =
      (.error (.boundary (.hostError 0 310)), charged) := by
  simp only [openAccountTrackingReads, existing, ↓reduceIte, run_bind,
    admitExistingSupplyAccountObservingReads, admitExistingSupplyAccountWith, enterAndMeterNftOwner]
  simp only [StateT.run, Bind.bind, StateT.bind]
  change ((loadExistingSupplyAccountObservingReads liftControllerRead (meterControllerRead controller pool)
      (meterNftOwner pool)
      controller nftAt (GuestLedger.commitStorageFrame admitted.store) request.accountId)
      (fun _ => none)).run meter = _ at loaded
  rw [run_except_bind, loaded]
  simp only [mismatch, ↓reduceIte]
  rfl

/-- Successful tracked account reads recover the same typed positions,
NFT owner, and staged ledger as ordinary account admission. -/
theorem open_account_tracking_reads_projects
    {id : U64}
    (ran : (openAccountTrackingReads controller pool nftAt request rows admitted).run meter =
      (.ok ((id, account, opened), decoded), charged)) :
    openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened) := by
  unfold openAccountTrackingReads at ran
  unfold openAdmittedAccount
  by_cases fresh : request.accountId = 0#u64
  · simp only [fresh, ↓reduceIte] at ran ⊢
    obtain ⟨created, _, stage, done⟩ := metered_succeeded ran
    rw [run_pure] at done
    cases done
    exact (boundary_succeeded stage).1
  · simp only [fresh, ↓reduceIte] at ran ⊢
    obtain ⟨⟨⟨loaded, ready⟩, observed⟩, reached, stage, done⟩ := metered_succeeded ran
    rw [run_pure] at done
    cases done
    have accepted := supply_account_observation_success_projects controllerReadSuccess liftControllerRead
      (meterControllerRead controller pool) (meterNftOwner pool) lift_controller_read_projects (loaded, ready)
      ⟨fun _ => none, meter, observed, charged, stage⟩
    simp only [accepted, Bind.bind, Except.bind, Pure.pure, Except.pure]

private noncomputable def runSdkSupplyWithAdmission (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (tokenAt : TokenRegistry) (authorize : StellarAsset.Authorize)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (admit : ControllerSupplySdk.SupplyArgs → Metered (SupplyRequest × List Payment × GuestLedger.State))
    (before : GuestLedger.State) (wire : List GuestObjects.Word) (ownerGate : Option PoolOwnerGate := none)
    (controllerStorageCache : Option NativeSupplyStorage.PoolDecodedCache := none)
    (deriveControllerCache : Bool := false) (nftEntry : Option NftEntry := none) :
    Metered (GuestObjects.Word × GuestLedger.State) := do
  let args ← boundary (ControllerSupplySdk.decodeSupplyArgs before.objects wire)
  let (request, rows, admitted) ← admit args
  let finish := fun id account opened decoded => do
    let (deposits, plan, ready, cache) ← isolateAndResolveSupply controller pool call rows id account opened
    let (resolved, committed) ← executeResolvedSupply controller pool env tokenAt authorize request deposits plan ready
      cache ownerGate decoded deriveControllerCache
    let (word, objects) ← boundary (GuestObjects.encode committed.objects (.u64 resolved.bv))
    pure (word, popSignedFrame { committed with objects })
  match deriveControllerCache with
  | false =>
    let (id, account, opened) ← boundary (openAdmittedAccount controller nftAt pool.address request rows admitted)
    finish id account opened controllerStorageCache
  | true =>
    let ((id, account, opened), decoded) ← openAccountTrackingReads controller pool nftAt request rows admitted nftEntry
    finish id account opened (some decoded)

/-- The SDK words enter the same ordered isolation and Pool engine as the
typed boundary. The original payment vector is retained for authorization. -/
noncomputable def runSdkPublicWithIsolation (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (tokenAt : TokenRegistry) (authorize : StellarAsset.Authorize)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    Metered (GuestObjects.Word × GuestLedger.State) :=
  runSdkSupplyWithAdmission controller pool env tokenAt authorize nftAt call
    (fun args => boundary (ControllerSupplySdk.admitSdkSupply controller env pool.addressId authorize before args))
    before wire

private noncomputable def admitSdkSupplyMetered (controller : GuestLedger.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (addressId : RuntimeVal → Option Nat)
    (authorize : GuestLedger.State → StellarAsset.Address → Metered GuestLedger.State) (readPause readFlash : GuestLedger.State → Metered Bool)
    (before : GuestLedger.State) (args : ControllerSupplySdk.SupplyArgs) :
    Metered (SupplyRequest × List Payment × GuestLedger.State) := do
  let paused ← readPause before
  if paused then throw (.boundary (.hostError 0 1000))
  else
    let authorized ← authorize (pushSupplyFrame before (args.invocation controller)) args.caller
    let ongoing ← readFlash authorized
    if ongoing then throw (.boundary (.hostError 0 400))
    else
      let (request, rows) ← boundary (ControllerSupplySdk.aggregateSdkSupply env addressId args)
      pure (request, rows, authorized)

private noncomputable def admitSdkSupplyWithFlagReads (controller : GuestLedger.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (addressId : RuntimeVal → Option Nat)
    (authorize : StellarAsset.Authorize) (readPause readFlash : GuestLedger.State → Metered Bool)
    (before : GuestLedger.State) (args : ControllerSupplySdk.SupplyArgs) :
    Metered (SupplyRequest × List Payment × GuestLedger.State) :=
  admitSdkSupplyMetered controller env addressId (fun state caller => boundary (authorize state caller))
    readPause readFlash before args

private theorem sdk_flag_reads_specialize_to_semantic_admission
    (controller : GuestLedger.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (addressId : RuntimeVal → Option Nat) (authorize : StellarAsset.Authorize)
    (before : GuestLedger.State) (args : ControllerSupplySdk.SupplyArgs) (meter : Budget.Meter) :
    (admitSdkSupplyWithFlagReads controller env addressId authorize
      (fun state => boundary (sessionFlag controller state .instance "Paused"))
      (fun state => boundary (sessionFlag controller state .temporary "FlashLoanOngoing")) before args).run meter =
      ((ControllerSupplySdk.admitSdkSupply controller env addressId authorize before args).mapError .boundary,
        meter) := by
  unfold admitSdkSupplyWithFlagReads admitSdkSupplyMetered ControllerSupplySdk.admitSdkSupply
  cases paused : sessionFlag controller before .instance "Paused" with
  | error error =>
    simp only [run_bind, run_boundary, Except.mapError, *]
    rfl
  | ok flag =>
    cases flag
    · cases authorization : authorize (pushSupplyFrame before (args.invocation controller)) args.caller with
      | error error =>
        simp only [run_bind, run_boundary, Except.mapError, Bool.false_eq_true, ite_false, *]
        rfl
      | ok authorized =>
        cases ongoing : sessionFlag controller authorized .temporary "FlashLoanOngoing" with
        | error error =>
          simp only [run_bind, run_boundary, Except.mapError, Bool.false_eq_true, ite_false, *]
          simp_all [Bind.bind, Except.bind]
        | ok flag =>
          cases flag
          · cases ControllerSupplySdk.aggregateSdkSupply env addressId args <;>
              (simp only [run_bind, run_boundary, run_pure, Except.mapError, Bool.false_eq_true, ite_false, *]
               simp_all [Bind.bind, Except.bind, Pure.pure, Except.pure])
          · simp only [run_bind, run_boundary, run_throw, Except.mapError, Bool.false_eq_true, ite_false, ite_true, *]
            simp_all [Bind.bind, Except.bind]
            rfl
    · simp only [run_bind, run_boundary, run_throw, Except.mapError, ite_true, *]
      rfl

noncomputable def transactSdkPublicWithFlagReads (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (tokenAt : TokenRegistry) (authorize : StellarAsset.Authorize)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (readPause readFlash : GuestLedger.State → Metered Bool)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) (meter : Budget.Meter) :
    Except SupplyError GuestObjects.Word × GuestLedger.State × Budget.Meter :=
  publishPublicResult before
    ((runSdkSupplyWithAdmission controller pool env tokenAt authorize nftAt call
      (admitSdkSupplyWithFlagReads controller env pool.addressId authorize readPause readFlash before)
      before wire).run meter)

noncomputable def transactSdkPublicMetered (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (tokenAt : TokenRegistry) (authorize : StellarAsset.Authorize)
    (meteredAuthorize : GuestLedger.State → StellarAsset.Address → Metered GuestLedger.State)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (readPause readFlash : GuestLedger.State → Metered Bool)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) (meter : Budget.Meter)
    (ownerGate : Option PoolOwnerGate := none) (controllerStorageCache : Option NativeSupplyStorage.PoolDecodedCache := none)
    (deriveControllerCache : Bool := false) (nftEntry : Option NftEntry := none) :
    Except SupplyError GuestObjects.Word × GuestLedger.State × Budget.Meter :=
  publishPublicResult before
    ((runSdkSupplyWithAdmission controller pool env tokenAt authorize nftAt call
      (admitSdkSupplyMetered controller env pool.addressId meteredAuthorize readPause readFlash before)
      before wire ownerGate controllerStorageCache deriveControllerCache nftEntry).run meter)

def AuthorizationAgrees (meteredAuthorize : GuestLedger.State → StellarAsset.Address → Metered GuestLedger.State)
    (authorize : StellarAsset.Authorize) : Prop :=
  ∀ state caller start after charged, (meteredAuthorize state caller).run start = (.ok after, charged) →
    authorize state caller = .ok after

/-- A successful metered read must return the value selected by the SDK
from the same ledger state. A budget failure can still stop the read. -/
def FlagReadAgrees (read : GuestLedger.State → Metered Bool)
    (semantic : GuestLedger.State → Except Trap Bool) : Prop :=
  ∀ state meter value charged, (read state).run meter = (.ok value, charged) →
    semantic state = .ok value

theorem semantic_flag_read_agrees (read : GuestLedger.State → Except Trap Bool) :
    FlagReadAgrees (fun state => boundary (read state)) read := by
  intro _ _ _ _ ran
  exact (boundary_succeeded ran).1

private theorem metered_admission_success
    {controller env addressId authorize meteredAuthorize readPause readFlash before args meter request rows admitted charged}
    (ran : (admitSdkSupplyMetered controller env addressId meteredAuthorize readPause readFlash before args).run
      meter = (.ok (request, rows, admitted), charged))
    (authorizationAgrees : AuthorizationAgrees meteredAuthorize authorize)
    (pauseAgrees : FlagReadAgrees readPause (fun state => sessionFlag controller state .instance "Paused"))
    (flashAgrees : FlagReadAgrees readFlash (fun state => sessionFlag controller state .temporary "FlashLoanOngoing")) :
    ControllerSupplySdk.admitSdkSupply controller env addressId authorize before args =
      .ok (request, rows, admitted) ∧
    ∃ afterPause afterAuth,
      (readPause before).run meter = (.ok false, afterPause) ∧
      (meteredAuthorize (pushSupplyFrame before (args.invocation controller)) args.caller).run afterPause =
        (.ok admitted, afterAuth) ∧
      (readFlash admitted).run afterAuth = (.ok false, charged) := by
  unfold admitSdkSupplyMetered at ran
  obtain ⟨paused, afterPause, pauseRead, ran⟩ := metered_succeeded ran
  cases paused with
  | true => simp only [ite_true, run_throw] at ran; cases ran
  | false =>
    simp only [Bool.false_eq_true, ite_false] at ran
    obtain ⟨authorized, afterAuth, auth, ran⟩ := metered_succeeded ran
    have authOk := authorizationAgrees _ _ _ _ _ auth
    obtain ⟨ongoing, afterFlash, flashRead, ran⟩ := metered_succeeded ran
    cases ongoing with
    | true => simp only [ite_true, run_throw] at ran; cases ran
    | false =>
      simp only [Bool.false_eq_true, ite_false] at ran
      obtain ⟨⟨_, _⟩, reached, aggregated, done⟩ := metered_succeeded ran
      obtain ⟨aggregateOk, rfl⟩ := boundary_succeeded aggregated
      simp only [run_pure] at done
      cases done
      refine ⟨?_, afterPause, afterAuth, pauseRead, auth, flashRead⟩
      simp [ControllerSupplySdk.admitSdkSupply, pauseAgrees _ _ _ _ pauseRead, authOk,
        flashAgrees _ _ _ _ flashRead, aggregateOk, Bind.bind, Except.bind, Pure.pure, Except.pure]

theorem sdk_public_with_semantic_flags_matches_existing
    (controller : GuestLedger.Context) (pool : NativePoolSupplyAccounting.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry)
    (authorize : StellarAsset.Authorize) (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (before : GuestLedger.State) (wire : List GuestObjects.Word) (meter : Budget.Meter) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (fun state => boundary (sessionFlag controller state .instance "Paused"))
      (fun state => boundary (sessionFlag controller state .temporary "FlashLoanOngoing")) before wire meter =
    publishPublicResult before ((runSdkPublicWithIsolation controller pool env tokenAt authorize
      nftAt call before wire).run meter) := by
  simp only [transactSdkPublicWithFlagReads, runSdkPublicWithIsolation, runSdkSupplyWithAdmission,
    run_bind, run_boundary, sdk_flag_reads_specialize_to_semantic_admission]

theorem metered_sdk_pause_read_failure_restores_entry
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (failed : (readPause before).run meter = (.error error, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      readPause readFlash before wire meter = (.error error, before, charged) := by
  simp only [transactSdkPublicWithFlagReads, publishPublicResult, runSdkSupplyWithAdmission,
    admitSdkSupplyWithFlagReads, admitSdkSupplyMetered, run_bind, run_boundary, Except.mapError, decoded, failed]

theorem metered_sdk_paused_precedes_authorization
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (paused : (readPause before).run meter = (.ok true, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      readPause readFlash before wire meter = (.error (.boundary (.hostError 0 1000)), before, charged) := by
  simp only [transactSdkPublicWithFlagReads, publishPublicResult, runSdkSupplyWithAdmission,
    admitSdkSupplyWithFlagReads, admitSdkSupplyMetered, run_bind, run_boundary, Except.mapError, decoded, paused, ite_true, run_throw]

/-- A late Controller writeback error rolls back the public SDK call and
returns the meter reached by the successful Pool call. This meter includes
both modeled flag reads. -/
theorem metered_sdk_writeback_failure_reverts_funded_pool
    {readPause readFlash : GuestLedger.State → Metered Bool}
    {openedId : U64}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (admission : (admitSdkSupplyWithFlagReads controller env pool.addressId authorize
      readPause readFlash before args).run meter = (.ok (request, rows, admitted), afterAdmission))
    (opened : openAdmittedAccount controller nftAt pool.address request rows admitted =
      .ok (openedId, account, openedState))
    (isolated : (isolateAndResolveSupply controller pool call rows openedId account openedState).run afterAdmission =
      (.ok (deposits, plan, ready, cache), afterIsolation))
    (funded : (fundAndCall pool tokenAt authorize request.caller plan.writeback.positions
      ready deposits cache).run afterIsolation = (.ok reached, charged))
    (rejected : finalizeSupply controller pool.address pool.addressId env
      (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
      reached.entries reached.pool.returned = .error error) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      readPause readFlash before wire meter = (.error (.boundary error), before, charged) := by
  have stopped := finalize_supply_metered_stage_failure (plan := plan) (meter := charged) rejected
  simp only [transactSdkPublicWithFlagReads, publishPublicResult, runSdkSupplyWithAdmission,
    executeResolvedSupply, run_bind, run_boundary, Except.mapError, decoded, admission, opened,
    isolated, funded, stopped]

open NativeStorageProtocol28.NativeStorageHas in
/-- The pause flag uses the frame's instance cache and never constructs a
durable ledger key. The cold conversion callback is used at most once. -/
def readInstancePauseFlag (costs : Budget.Schedule) (compareKey : NativeSupplyStorage.InstanceComparison)
    (converted : GuestLedger.State → Budget.Meter → Except Code.host.error.HostError NativeSupplyStorage.InstanceRows × Budget.Meter)
    (cached : GuestLedger.State → Option NativeSupplyStorage.InstanceRows)
    (state : GuestLedger.State) : Metered Bool :=
  ExceptT.mk fun meter =>
    let (result, charged) := NativeSupplyStorage.runInstanceBoolRead costs compareKey (converted state)
      (cached state) (sessionFlagKey "Paused") meter
    (result.mapError .boundary, charged)

private theorem session_flag_of_slot {ctx : GuestLedger.Context} {state : GuestLedger.State} {durability label}
    (readable : Storage.enforce ctx.storage (ctx.storage.slot durability (sessionFlagKey label)) .readOnly =
      .ok ())
    (stored : Storage.valueAt (GuestLedger.commitStorageFrame state.store)
      (ctx.storage.slot durability (sessionFlagKey label)) = value) :
    sessionFlag ctx state durability label =
      match value with
      | none => .ok false
      | some (.bool flag) => .ok flag
      | some _ => .error .unreachable := by
  unfold sessionFlag
  dsimp only
  rw [Storage.has_contract_data_spec, readable]
  cases value with
  | none => simp [stored, Bind.bind, Except.bind, Except.mapError, Except.map, Pure.pure, Except.pure]
  | some value =>
    cases value <;> simp [stored, Bind.bind, Except.bind, Except.mapError, Except.map,
      Storage.get_contract_data_spec, readable, Pure.pure, Except.pure]

open NativeStorageProtocol28.NativeStorageHas in
/-- Instance lookup projection connects the native initialized rows and
comparator to the live Controller slot. Successful lookups then imply
SDK agreement for both the absent and present flag branches. -/
theorem metered_instance_pause_agrees_of_lookup_projection
    (projects : ∀ (state : GuestLedger.State) initial rows ready,
      NativeSupplyStorage.prepareInstanceFlagRows costs compareKey (converted state) (cached state) initial =
        (.ok rows, ready) →
      ∀ start result charged, NativeSupplyStorage.lookupInstanceFlag costs compareKey
        (sessionFlagKey "Paused") rows start = (.ok result, charged) →
      Storage.valueAt (GuestLedger.commitStorageFrame state.store)
        (controller.storage.slot .instance (sessionFlagKey "Paused")) = result) :
    FlagReadAgrees (readInstancePauseFlag costs compareKey converted cached)
      (fun state => sessionFlag controller state .instance "Paused") := by
  intro state meter value charged ran
  unfold readInstancePauseFlag at ran
  rcases native : NativeSupplyStorage.runInstanceBoolRead costs compareKey (converted state) (cached state)
      (sessionFlagKey "Paused") meter with ⟨observed, reached⟩
  simp only [ExceptT.run, ExceptT.mk, native] at ran
  cases observed with
  | error error => cases ran
  | ok flag =>
    cases ran
    unfold NativeSupplyStorage.runInstanceBoolRead NativeSupplyStorage.runInstanceRead at native
    simp only [NativeSupplyStorage.instanceImportEntry, Bool.false_eq_true, ite_false,
      NativeSupplyStorage.finish_instance_read_unmetered] at native
    split at native
    · cases native
    · rename_i rows ready initialized
      split at native
      · cases native
      · rename_i chargedHere absent
        cases native
        exact session_flag_of_slot (Storage.enforce_instance ..)
          (projects state meter rows ready initialized ready none _ absent)
      · rename_i _ afterPresence _
        rcases read : NativeSupplyStorage.lookupInstanceFlag costs compareKey (sessionFlagKey "Paused")
          rows afterPresence with ⟨observed, reached⟩
        rw [read] at native
        cases observed with
        | error error => cases native
        | ok value =>
          cases value with
          | none => cases native
          | some raw =>
            cases raw <;> try cases native
            exact session_flag_of_slot (Storage.enforce_instance ..)
              (projects state meter rows ready initialized afterPresence _ _ read)

open NativeStorageProtocol28.NativeStorageHas in
private theorem native_search_absent_cannot_find
    (cmp : MapLookup.KeyComparison κ) (values : Array κ)
    (different : ∀ i (inBounds : i < values.size) initial, (cmp values[i] initial).1 ≠ .ok .eq)
    (base size : Nat) (bound : base + size ≤ values.size) (meter : Budget.Meter) (index : Nat) :
    (MapLookup.searchRange cmp values base size bound meter).result ≠ .ok (.found index) := by
  intro found
  rw [MapLookup.searchRange] at found
  split at found
  · rename_i positive
    dsimp only at found
    let mid := base + size / 2
    have fits : mid < values.size := by dsimp [mid]; omega
    rcases tested : cmp values[mid] meter with ⟨result, reached⟩
    change cmp (getElem values (base + size / 2) (by omega)) meter = _ at tested
    rw [tested] at found
    cases result with
    | error error => cases found
    | ok order =>
      cases order with
      | eq => exact different mid fits meter (congrArg Prod.fst tested)
      | lt =>
        exact native_search_absent_cannot_find cmp values different (mid + 1)
          (size - (size / 2 + 1)) (by dsimp [mid]; omega) reached index found
      | gt =>
        exact native_search_absent_cannot_find cmp values different base (size / 2)
          (by omega) reached index found
  · cases found
termination_by size
decreasing_by all_goals omega

open NativeStorageProtocol28.NativeStorageHas in
private theorem native_lookup_absent_reads_none
    {rows : Array (κ × α)} {cmp : MapLookup.KeyComparison κ} {initial : Budget.Meter}
    (different : ∀ i (inBounds : i < rows.size) meter,
      (cmp rows[i].1 meter).1 ≠ .ok .eq)
    (read : MapLookup.getByKey costs entrySize rows cmp initial = (.ok value, charged)) :
    value = none := by
  unfold MapLookup.getByKey MapLookup.get at read
  split at read
  · cases read
  · rename_i reached paid
    dsimp only at read
    split at read
    · cases read
    · cases read
      rfl
    · rename_i index compared found
      have absent := native_search_absent_cannot_find cmp (rows.map Prod.fst)
        (by simpa using different) 0 (rows.map Prod.fst).size (by simp) reached index
      have searched : (MapLookup.search cmp (rows.map Prod.fst) reached).result =
          .ok (.found index) := by
        cases seen : (MapLookup.search cmp (rows.map Prod.fst) reached).result with
        | error error => simp [seen, Except.map] at found
        | ok position =>
          cases position <;> simp_all [Except.map]
      exact False.elim (absent searched)

private def instanceSlotValue (ctx : GuestLedger.Context) (key : RuntimeVal) (state : GuestLedger.State) :
    Option RuntimeVal :=
  Storage.valueAt (GuestLedger.commitStorageFrame state.store) (ctx.storage.slot .instance key)

private def instanceValueInRows (key : RuntimeVal) (rows : List (RuntimeVal × RuntimeVal)) : Option RuntimeVal :=
  (rows.find? fun row => row.1 == key).map Prod.snd

open NativeStorageProtocol28.NativeStorageHas in
/-- Derive the value returned by native search from the frame's decoded
instance rows. Cold initialization establishes sortedness. A warm cache
carries that property and the same slot value. -/
theorem instance_lookup_agrees_of_frame_projection
    (ctx : GuestLedger.Context) (key : RuntimeVal) {α : Type}
    {convert : α → Budget.Meter → Except Code.host.error.HostError RuntimeVal × Budget.Meter}
    {storage : GuestLedger.State → Option (List (α × α))}
    {cached : GuestLedger.State → Option NativeSupplyStorage.InstanceRows}
    {state : GuestLedger.State}
    (decode : α → RuntimeVal)
    (conversion : ∀ value initial decoded reached, convert value initial = (.ok decoded, reached) →
      decoded = decode value)
    (compareSound : ∀ query probe meter order, (compareKey query probe meter).1 = .ok order →
      order = ValueOrder.compareValues probe query)
    (cold : instanceValueInRows key
      (((storage state).getD []).map (fun entry => (decode entry.1, decode entry.2))) =
        instanceSlotValue ctx key state)
    (warm : ∀ state rows, cached state = some rows →
      NativeSupplyStorage.InstanceKeyOrder rows ∧ instanceValueInRows key rows.toList = instanceSlotValue ctx key state)
    {initial rows ready start result charged}
    (initialized : NativeSupplyStorage.prepareInstanceFlagRows costs compareKey
      (NativeSupplyStorage.convertInstanceScVals costs convert (storage state)) (cached state) initial =
        (.ok rows, ready))
    (ran : NativeSupplyStorage.lookupInstanceFlag costs compareKey key rows start = (.ok result, charged)) :
    instanceSlotValue ctx key state = result := by
  have sources := NativeSupplyStorage.prepared_instance_rows_from_cache_or_conversion initialized
  have same : instanceValueInRows key rows.toList = instanceSlotValue ctx key state := by
    rcases sources with cachedHere | ⟨_, _, converted⟩
    · exact (warm _ _ cachedHere).2
    · rw [NativeSupplyStorage.convert_instance_scvals_preserves_values decode conversion converted]
      exact cold
  rw [← same]
  unfold instanceValueInRows
  cases found : rows.toList.find? (fun row => row.1 == key) with
  | none =>
    refine (native_lookup_absent_reads_none ?_ ran).symm
    intro i inBounds meter equal
    have rejected := List.find?_eq_none.mp found rows[i]
      (by exact List.getElem_mem (l := rows.toList) (by simpa using inBounds))
    have sameKey := (ValueOrder.compareValues_eq_iff _ _).mp (compareSound _ _ _ _ equal).symm
    simp [sameKey] at rejected
  | some row =>
    have member := List.mem_of_find?_eq_some found
    have matched : row.1 = key := by simpa using List.find?_some found
    obtain ⟨target, bound, atIndex⟩ := List.getElem_of_mem member
    have fits : target < rows.size := by simpa using bound
    have arrived : rows[target] = row := by rw [← Array.getElem_toList, atIndex]
    have sorted := NativeSupplyStorage.prepared_instance_rows_ordered compareSound
      (fun r member => (warm state r member).1) initialized
    have picked : rows[target].1 = key := (congrArg Prod.fst arrived).trans matched
    have ordered := NativeSupplyStorage.instance_key_order_at sorted target fits picked
    rw [NativeSupplyStorage.instance_lookup_reads_ordered_slot target fits
      (fun i inBounds meter order compared => (compareSound _ _ _ _ compared).trans (ordered i inBounds)) ran,
      arrived]
    rfl

open NativeStorageProtocol28.NativeStorageHas in
/-- The Pause flag and Owner key use the same instance lookup theorem. -/
theorem metered_instance_pause_agrees_of_frame_projection
    {α : Type}
    {convert : α → Budget.Meter → Except Code.host.error.HostError RuntimeVal × Budget.Meter}
    {storage : GuestLedger.State → Option (List (α × α))}
    {cached : GuestLedger.State → Option NativeSupplyStorage.InstanceRows}
    (decode : α → RuntimeVal)
    (conversion : ∀ value initial decoded reached, convert value initial = (.ok decoded, reached) →
      decoded = decode value)
    (compareSound : ∀ key probe meter order, (compareKey key probe meter).1 = .ok order →
      order = ValueOrder.compareValues probe key)
    (cold : ∀ state, instanceValueInRows (sessionFlagKey "Paused")
      (((storage state).getD []).map (fun entry => (decode entry.1, decode entry.2))) =
        instanceSlotValue controller (sessionFlagKey "Paused") state)
    (warm : ∀ state rows, cached state = some rows →
      NativeSupplyStorage.InstanceKeyOrder rows ∧
        instanceValueInRows (sessionFlagKey "Paused") rows.toList = instanceSlotValue controller (sessionFlagKey "Paused") state) :
    FlagReadAgrees
      (readInstancePauseFlag costs compareKey
        (fun state => NativeSupplyStorage.convertInstanceScVals costs convert (storage state)) cached)
      (fun state => sessionFlag controller state .instance "Paused") := by
  apply metered_instance_pause_agrees_of_lookup_projection
  intro state initial rows ready initialized start result charged ran
  exact instance_lookup_agrees_of_frame_projection controller (sessionFlagKey "Paused") decode
    conversion compareSound (cold state) warm initialized ran

open NativeStorageProtocol28.NativeStorageHas in
/-- The Owner gate consumes the same stored value as the unmetered typed
gate whenever the metered frame read succeeds. This works for either a
cold decoded ScVal map or an already admitted warm map. -/
theorem metered_pool_owner_agrees_of_frame_projection
    {α : Type} {pool : GuestLedger.Context}
    {convert : α → Budget.Meter → Except Code.host.error.HostError RuntimeVal × Budget.Meter}
    {storage : GuestLedger.State → Option (List (α × α))}
    {cached : GuestLedger.State → Option NativeSupplyStorage.InstanceRows}
    (decode : α → RuntimeVal)
    (conversion : ∀ value initial decoded reached, convert value initial = (.ok decoded, reached) →
      decoded = decode value)
    (compareSound : ∀ key probe meter order, (compareKey key probe meter).1 = .ok order →
      order = ValueOrder.compareValues probe key)
    (cold : ∀ state, instanceValueInRows PoolSupplyHost.poolOwnerKey
      (((storage state).getD []).map (fun entry => (decode entry.1, decode entry.2))) =
        instanceSlotValue pool PoolSupplyHost.poolOwnerKey state)
    (warm : ∀ state rows, cached state = some rows →
      NativeSupplyStorage.InstanceKeyOrder rows ∧ instanceValueInRows PoolSupplyHost.poolOwnerKey rows.toList =
        instanceSlotValue pool PoolSupplyHost.poolOwnerKey state)
    (read : NativeSupplyStorage.runPoolOwnerRead costs compareKey
      (NativeSupplyStorage.convertInstanceScVals costs convert (storage child)) (cached child) meter =
        (.ok owner, charged)) :
    (readMeteredPoolOwner costs compareKey
      (fun state => NativeSupplyStorage.convertInstanceScVals costs convert (storage state)) cached child).run meter =
      ((PoolSupplyHost.authorizeOwner pool.storage (GuestLedger.commitStorageFrame child.store)
        ⟨child.auth, child.objects⟩).mapError .boundary, charged) := by
  have projected := NativeSupplyStorage.pool_owner_gate_matches_typed_authorization
    (ctx := pool.storage) (store := GuestLedger.commitStorageFrame child.store)
    (state := ⟨child.auth, child.objects⟩) (fun _ _ _ _ initialized _ _ _ ran =>
      instance_lookup_agrees_of_frame_projection pool PoolSupplyHost.poolOwnerKey decode conversion
        compareSound (cold child) warm initialized ran) read rfl
  simp only [readMeteredPoolOwner, ExceptT.run, ExceptT.mk, projected]

open NativeStorageProtocol28.NativeStorageHas in
/-- Use the instance row admitted for the Pool as the source of the cold
owner map. The child frame's instance cache starts empty. -/
def readAdmittedPoolOwner (pool : NativePoolSupplyAccounting.Context)
    (compareKey : NativeSupplyStorage.InstanceComparison)
    (convert : RuntimeVal → Budget.Meter → Except Code.host.error.HostError RuntimeVal × Budget.Meter) :
    PoolOwnerGate := fun child => ExceptT.mk fun meter =>
  match NativeSupplyStorage.chargeHostOperations pool.costs NativeSupplyStorage.poolOwnerKeyCharges meter with
  | (.error failure, charged) => (.error (.boundary failure), charged)
  | (.ok (), keyed) =>
    let converted := fun start =>
      match NativeSupplyStorage.admittedPoolInstanceRows pool.admission pool.contract with
      | .error error => (.error error, start)
      | .ok rows => NativeSupplyStorage.convertInstanceScVals pool.costs convert rows start
    let (result, reached) := NativeSupplyStorage.runPoolOwnerGate pool.costs compareKey
      converted none ⟨child.auth, child.objects⟩ keyed true
    (result.mapError .boundary, reached)

open NativeStorageProtocol28.NativeStorageHas in
/-- A successful read of the admitted XDR row chooses the owner used by the
typed gate when the instance slot still agrees with that row. -/
theorem metered_admitted_pool_owner_agrees
    {pool : NativePoolSupplyAccounting.Context}
    (decoded : NativeSupplyStorage.admittedPoolInstanceRows pool.admission pool.contract = .ok rows)
    (conversion : ∀ value initial observed reached, convert value initial = (.ok observed, reached) →
      observed = value)
    (compareSound : ∀ key probe meter order, (compareKey key probe meter).1 = .ok order →
      order = ValueOrder.compareValues probe key)
    (live : instanceValueInRows PoolSupplyHost.poolOwnerKey (rows.getD []) =
      instanceSlotValue pool.ledger PoolSupplyHost.poolOwnerKey child)
    (keyed : NativeSupplyStorage.chargeHostOperations pool.costs NativeSupplyStorage.poolOwnerKeyCharges meter =
      (.ok (), afterKey))
    (read : NativeSupplyStorage.runPoolOwnerRead pool.costs compareKey
      (NativeSupplyStorage.convertInstanceScVals pool.costs convert rows) none afterKey true = (.ok owner, charged))
    (authorized : NativeSupplyStorage.chargePoolOwnerAuthorization pool.costs true
      ⟨child.auth, child.objects⟩ owner charged = (.ok (), afterAuth)) :
    (readAdmittedPoolOwner pool compareKey convert child).run meter =
      ((PoolSupplyHost.authorizeOwner pool.ledger.storage (GuestLedger.commitStorageFrame child.store)
        ⟨child.auth, child.objects⟩).mapError .boundary, afterAuth) := by
  have projected := NativeSupplyStorage.pool_owner_gate_matches_typed_authorization
    (ctx := pool.ledger.storage) (store := GuestLedger.commitStorageFrame child.store)
    (state := ⟨child.auth, child.objects⟩) (fun _ _ _ _ initialized _ _ _ ran => by
      apply instance_lookup_agrees_of_frame_projection pool.ledger PoolSupplyHost.poolOwnerKey id
        conversion compareSound (state := child) (storage := fun _ => rows) (cached := fun _ => none)
      · simpa using live
      · intro _ _ impossible
        cases impossible
      · exact initialized
      · exact ran) read authorized
  simp only [readAdmittedPoolOwner, ExceptT.run, ExceptT.mk, keyed, decoded, projected]

theorem admitted_pool_owner_authorization_failure_preserves_meter
    {pool : NativePoolSupplyAccounting.Context}
    (decoded : NativeSupplyStorage.admittedPoolInstanceRows pool.admission pool.contract = .ok rows)
    (keyed : NativeSupplyStorage.chargeHostOperations pool.costs NativeSupplyStorage.poolOwnerKeyCharges meter =
      (.ok (), afterKey))
    (read : NativeSupplyStorage.runPoolOwnerRead pool.costs compareKey
      (NativeSupplyStorage.convertInstanceScVals pool.costs convert rows) none afterKey true = (.ok owner, charged))
    (failed : NativeSupplyStorage.chargePoolOwnerAuthorization pool.costs true
      ⟨child.auth, child.objects⟩ owner charged = (.error error, reached)) :
    (readAdmittedPoolOwner pool compareKey convert child).run meter = (.error (.boundary error), reached) := by
  have stopped := NativeSupplyStorage.pool_owner_authorization_failure_stops_gate read failed
  simp only [readAdmittedPoolOwner, ExceptT.run, ExceptT.mk, keyed, decoded, stopped, Except.mapError]

open NativeStorageProtocol28.NativeStorageHas in
/-- Construct the enum key once and pass it to the metered instance read.
The same key drives both of the subsequent storage calls. -/
def readSdkInstancePauseFlag (costs : Budget.Schedule) (compareKey : NativeSupplyStorage.InstanceComparison)
    (input : GuestLedger.State → NativeSupplyStorage.SdkSingletonKeyInput)
    (converted : GuestLedger.State → Budget.Meter → Except Code.host.error.HostError NativeSupplyStorage.InstanceRows × Budget.Meter)
    (cached : GuestLedger.State → Option NativeSupplyStorage.InstanceRows)
    (state : GuestLedger.State) : Metered Bool :=
  ExceptT.mk fun meter =>
    match NativeSupplyStorage.buildSdkSingletonKey costs (input state) meter with
    | (.error error, charged) => (.error (.boundary (NativeSupplyStorage.nativePresenceTrap error)), charged)
    | (.ok key, reached) =>
      let (result, charged) := NativeSupplyStorage.runInstanceBoolRead costs compareKey (converted state)
        (cached state) key reached
      (result.mapError .boundary, charged)

theorem metered_sdk_pause_key_build_failure_restores_entry
    {readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (failed : NativeSupplyStorage.buildSdkSingletonKey costs (input before) meter = (.error error, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (readSdkInstancePauseFlag costs compareKey input converted cached) readFlash before wire meter =
      (.error (.boundary (NativeSupplyStorage.nativePresenceTrap error)), before, charged) := by
  apply metered_sdk_pause_read_failure_restores_entry decoded
  simp only [readSdkInstancePauseFlag, ExceptT.run, ExceptT.mk, failed]

theorem metered_sdk_built_pause_key_runs_instance_read
    {input : GuestLedger.State → NativeSupplyStorage.SdkSingletonKeyInput}
    (located : (input state).memory = .ok memory)
    (loaded : SorobanLean.Wasm.Memory.load memory (input state).position 0 8 = .ok word)
    (encoded : SymbolCodec.encodeSmall "Paused".toUTF8 = .ok word)
    (built : NativeSupplyStorage.buildSdkSingletonKey costs (input state) meter = (.ok key, reached)) :
    (readSdkInstancePauseFlag costs compareKey input converted cached state).run meter =
      (readInstancePauseFlag costs compareKey converted cached state).run reached := by
  have pauseKey : key = sessionFlagKey "Paused" :=
    NativeSupplyStorage.sdk_singleton_key_of_symbol_word located loaded encoded built
  simp only [readSdkInstancePauseFlag, readInstancePauseFlag, ExceptT.run, ExceptT.mk, built, pauseKey]

open NativeStorageProtocol28.NativeStorageHas in
/-- The SDK-built key preserves ledger agreement at the meter reached by
its allocation and guest-memory read. -/
theorem metered_sdk_pause_agrees_of_symbol_projection
    (instanceRead : FlagReadAgrees (readInstancePauseFlag costs compareKey converted cached)
      (fun state => sessionFlag controller state .instance "Paused"))
    (payload : ∀ (state : GuestLedger.State) initial key reached,
      NativeSupplyStorage.buildSdkSingletonKey costs (input state) initial = (.ok key, reached) →
      ∃ memory word, (input state).memory = .ok memory ∧
        SorobanLean.Wasm.Memory.load memory (input state).position 0 8 = .ok word ∧
        SymbolCodec.encodeSmall "Paused".toUTF8 = .ok word) :
    FlagReadAgrees (readSdkInstancePauseFlag costs compareKey input converted cached)
      (fun state => sessionFlag controller state .instance "Paused") := by
  intro state meter value charged ran
  rcases built : NativeSupplyStorage.buildSdkSingletonKey costs (input state) meter with ⟨result, reached⟩
  cases result with
  | error error =>
    simp only [readSdkInstancePauseFlag, ExceptT.run, ExceptT.mk, built] at ran
    cases ran
  | ok key =>
    obtain ⟨_, _, located, loaded, encoded⟩ := payload _ _ _ _ built
    rw [metered_sdk_built_pause_key_runs_instance_read located loaded encoded built] at ran
    exact instanceRead _ _ _ _ ran

/-- Carry an instance read error through the public Supply savepoint
after successfully constructing the SDK pause key. -/
theorem metered_sdk_built_pause_read_failure_restores_entry
    {readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (built : NativeSupplyStorage.buildSdkSingletonKey costs (input before) meter =
      (.ok (sessionFlagKey "Paused"), reached))
    (failed : NativeSupplyStorage.runInstanceBoolRead costs compareKey (converted before)
       (cached before) (sessionFlagKey "Paused") reached = (.error error, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (readSdkInstancePauseFlag costs compareKey input converted cached) readFlash before wire meter =
      (.error (.boundary error), before, charged) := by
  apply metered_sdk_pause_read_failure_restores_entry decoded
  simp only [readSdkInstancePauseFlag, ExceptT.run, ExceptT.mk, built, failed, Except.mapError]

theorem metered_sdk_built_pause_true_precedes_authorization
    {readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (built : NativeSupplyStorage.buildSdkSingletonKey costs (input before) meter =
      (.ok (sessionFlagKey "Paused"), reached))
    (paused : NativeSupplyStorage.runInstanceBoolRead costs compareKey (converted before)
       (cached before) (sessionFlagKey "Paused") reached = (.ok true, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (readSdkInstancePauseFlag costs compareKey input converted cached) readFlash before wire meter =
      (.error (.boundary (.hostError 0 1000)), before, charged) := by
  apply metered_sdk_paused_precedes_authorization decoded
  simp only [readSdkInstancePauseFlag, ExceptT.run, ExceptT.mk, built, paused, Except.mapError]

theorem metered_sdk_instance_pause_failure_restores_entry
    {readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (failed : NativeSupplyStorage.runInstanceBoolRead costs compareKey (converted before)
       (cached before) (sessionFlagKey "Paused") meter = (.error error, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (readInstancePauseFlag costs compareKey converted cached) readFlash before wire meter =
      (.error (.boundary error), before, charged) := by
  apply metered_sdk_pause_read_failure_restores_entry decoded
  simp only [readInstancePauseFlag, ExceptT.run, ExceptT.mk, failed, Except.mapError]

open NativeStorageProtocol28.NativeStorageHas in
theorem metered_sdk_pause_collection_failure_restores_entry
    {α : Type} {entries : List (α × α)}
    (storage : GuestLedger.State → Option (List (α × α)))
    {convert : α → Budget.Meter → Except Code.host.error.HostError RuntimeVal × Budget.Meter}
    {cached : GuestLedger.State → Option NativeSupplyStorage.InstanceRows}
    {readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (cold : cached before = none) (loaded : storage before = some entries)
    (failed : NativeSupplyStorage.chargeInstanceCollection costs entries.length meter = (.error error, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (readInstancePauseFlag costs compareKey
        (fun state => NativeSupplyStorage.convertInstanceScVals costs convert (storage state)) cached)
      readFlash before wire meter =
      (.error (.boundary (NativeSupplyStorage.nativePresenceTrap error)), before, charged) := by
  have convertFailed := NativeSupplyStorage.instance_collection_failure_precedes_conversion
    (convert := convert) failed
  apply metered_sdk_instance_pause_failure_restores_entry decoded
  simp [NativeSupplyStorage.runInstanceBoolRead, NativeSupplyStorage.runInstanceRead,
    NativeSupplyStorage.instanceImportEntry,
    NativeSupplyStorage.prepareInstanceFlagRows,
    cold, loaded, convertFailed]

open NativeStorageProtocol28.NativeStorageHas in
/-- Failure converting the first stored key stops Supply before the value
conversion, instance-map scan, and caller authorization. -/
theorem metered_sdk_pause_key_conversion_failure_restores_entry
    (storage : GuestLedger.State → Option (List (RuntimeVal × RuntimeVal)))
    {cached : GuestLedger.State → Option NativeSupplyStorage.InstanceRows}
    {readFlash : GuestLedger.State → Metered Bool}
    {admitObject : Except Code.host.error.HostError Unit}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (cold : cached before = none) (loaded : storage before = some ((key, value) :: rest))
    (paid : NativeSupplyStorage.chargeInstanceCollection costs ((key, value) :: rest).length meter =
      (.ok (), reached))
    (failed : NativeSupplyStorage.convertInstanceHostVal costs admitObject remaining depth key reached =
      (.error error, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (readInstancePauseFlag costs compareKey
        (fun state => NativeSupplyStorage.convertInstanceScVals costs
          (NativeSupplyStorage.convertInstanceHostVal costs admitObject remaining depth) (storage state)) cached)
      readFlash before wire meter =
      (.error (.boundary (NativeSupplyStorage.nativePresenceTrap error)), before, charged) := by
  have convertFailed := NativeSupplyStorage.instance_key_conversion_failure_precedes_value paid failed
  apply metered_sdk_instance_pause_failure_restores_entry decoded
  simp [NativeSupplyStorage.runInstanceBoolRead, NativeSupplyStorage.runInstanceRead,
    NativeSupplyStorage.instanceImportEntry,
    NativeSupplyStorage.prepareInstanceFlagRows,
    cold, loaded, convertFailed]

/-- A stored true flag prevents authorization after both metered lookups.
The comparator's successful outcomes must agree with the slot's native order. -/
theorem metered_sdk_stored_pause_precedes_authorization
    {readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (initialized : NativeSupplyStorage.prepareInstanceFlagRows costs compareKey (converted before)
       (cached before) meter = (.ok rows, reached))
    (target : Nat) (fits : target < rows.size)
    (ordered : ∀ i (inBounds : i < rows.size) initial order,
      (compareKey (sessionFlagKey "Paused") rows[i].1 initial).1 = .ok order → order = compare i target)
    (stored : rows[target].2 = .bool true)
    (presence : NativeSupplyStorage.lookupInstanceFlag costs compareKey (sessionFlagKey "Paused")
      rows reached = (.ok first, afterPresence))
    (get : NativeSupplyStorage.lookupInstanceFlag costs compareKey (sessionFlagKey "Paused")
      rows afterPresence = (.ok second, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (readInstancePauseFlag costs compareKey converted cached) readFlash before wire meter =
      (.error (.boundary (.hostError 0 1000)), before, charged) := by
  have flag := NativeSupplyStorage.instance_bool_read_decodes_ordered_slot initialized target fits
    ordered presence get
  rw [stored] at flag
  apply metered_sdk_paused_precedes_authorization decoded
  simp only [readInstancePauseFlag, ExceptT.run, ExceptT.mk, flag, Except.mapError]

/-- Connect the SDK-built key and metered comparator to the stored pause
result. Cold map initialization supplies the order used by binary search. -/
theorem metered_sdk_built_stored_pause_precedes_authorization
    {readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (built : NativeSupplyStorage.buildSdkSingletonKey costs (input before) meter =
      (.ok (sessionFlagKey "Paused"), reached))
    (initialized : NativeSupplyStorage.prepareInstanceFlagRows costs
      (NativeSupplyStorage.compareDistinctInstanceKeys costs depth checkObject remaining)
      (converted before) (cached before) reached = (.ok rows, ready))
    (target : Nat) (fits : target < rows.size)
    (cachedOrdered : ∀ warmed, cached before = some warmed → NativeSupplyStorage.InstanceKeyOrder warmed)
    (fallback : ∀ key probe initial order, (remaining key probe initial).1 = .ok order →
      order = ValueOrder.compareValues probe key)
    (storedKey : rows[target].1 = sessionFlagKey "Paused")
    (stored : rows[target].2 = .bool true)
    (presence : NativeSupplyStorage.lookupInstanceFlag costs
      (NativeSupplyStorage.compareDistinctInstanceKeys costs depth checkObject remaining)
      (sessionFlagKey "Paused") rows ready = (.ok first, afterPresence))
    (get : NativeSupplyStorage.lookupInstanceFlag costs
      (NativeSupplyStorage.compareDistinctInstanceKeys costs depth checkObject remaining)
      (sessionFlagKey "Paused") rows afterPresence = (.ok second, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      (readSdkInstancePauseFlag costs
        (NativeSupplyStorage.compareDistinctInstanceKeys costs depth checkObject remaining) input converted cached)
      readFlash before wire meter = (.error (.boundary (.hostError 0 1000)), before, charged) := by
  have mapOrder := NativeSupplyStorage.prepared_instance_rows_ordered
    (fun _ _ _ _ compared => NativeSupplyStorage.distinct_instance_key_compare_success fallback compared)
    cachedOrdered initialized
  have ordered := NativeSupplyStorage.instance_key_order_at mapOrder target fits storedKey
  have flag := NativeSupplyStorage.instance_bool_read_decodes_ordered_slot initialized target fits
    (fun i inBounds _ _ compared =>
      (NativeSupplyStorage.distinct_instance_key_compare_success fallback compared).trans (ordered i inBounds))
    presence get
  rw [stored] at flag
  exact metered_sdk_built_pause_true_precedes_authorization decoded built flag

theorem metered_sdk_flash_read_failure_restores_entry
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : (readPause before).run meter = (.ok false, afterPause))
    (auth : authorize (pushSupplyFrame before (args.invocation controller)) args.caller = .ok authorized)
    (failed : (readFlash authorized).run afterPause = (.error error, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      readPause readFlash before wire meter = (.error error, before, charged) := by
  simp only [transactSdkPublicWithFlagReads, publishPublicResult, runSdkSupplyWithAdmission,
    admitSdkSupplyWithFlagReads, admitSdkSupplyMetered, run_bind, run_boundary, Except.mapError, decoded, unpaused, auth, failed,
    Bool.false_eq_true, ite_false]

theorem metered_sdk_flash_true_restores_entry
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : (readPause before).run meter = (.ok false, afterPause))
    (auth : authorize (pushSupplyFrame before (args.invocation controller)) args.caller = .ok authorized)
    (blocked : (readFlash authorized).run afterPause = (.ok true, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      readPause readFlash before wire meter = (.error (.boundary (.hostError 0 400)), before, charged) := by
  simp only [transactSdkPublicWithFlagReads, publishPublicResult, runSdkSupplyWithAdmission,
    admitSdkSupplyWithFlagReads, admitSdkSupplyMetered, run_bind, run_boundary, Except.mapError, decoded, unpaused, auth, blocked,
    Bool.false_eq_true, ite_false, ite_true, run_throw]

open NativeStorageProtocol28.NativeStorageHas in
/-- Adapter for the flash-loan flag read at the post-authorization state. -/
def readTemporaryFlashLoanFlag (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (view : GuestLedger.State → NativeSupplyStorage.PersistentTtlView) (depth : Nat)
    (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (readValue : Bridge.Entry → Budget.Meter → Except Trap RuntimeVal × Budget.Meter)
    (state : GuestLedger.State) : Metered Bool :=
  ExceptT.mk fun meter =>
    let (result, charged) := NativeSupplyStorage.runTemporaryBoolRead costs effects (view state)
      depth remaining contract (sessionFlagKey "FlashLoanOngoing") readValue meter
    (result.mapError .boundary, charged)

open NativeStorageProtocol28.NativeStorageHas in
/-- Discharge SDK flag agreement from the projected temporary slot. On a
hit, the metered comparator selects the actual native row to decode. -/
theorem metered_flash_agrees_of_slot_projection
    (readable : ∀ (state : GuestLedger.State) initial result charged,
      NativeSupplyStorage.runTemporaryReadPrelude costs effects (view state) depth remaining
        contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) initial = (.ok result, charged) →
      Storage.enforce controller.storage
        (controller.storage.slot .temporary (sessionFlagKey "FlashLoanOngoing")) .readOnly = .ok ())
    (absent : ∀ (state : GuestLedger.State) initial charged,
      NativeSupplyStorage.runTemporaryReadPrelude costs effects (view state) depth remaining
        contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) initial = (.ok none, charged) →
      Storage.valueAt (GuestLedger.commitStorageFrame state.store)
        (controller.storage.slot .temporary (sessionFlagKey "FlashLoanOngoing")) = none)
    (present : ∀ (state : GuestLedger.State) initial entry charged,
      NativeSupplyStorage.runTemporaryReadPrelude costs effects (view state) depth remaining
        contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) initial =
        (.ok (some entry), charged) →
      ∃ (target : Nat) (fits : target < (view state).ledger.size),
        (∀ index (inBounds : index < (view state).ledger.size) meter order,
          ((effects.withContractComparison costs depth remaining).compare
            (Bridge.contractDataKey (.Contract contract) (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) .Temporary)
            (view state).ledger[index].1 meter).1 = .ok order → order = compare index target) ∧
        ∀ nativeRow start (value : RuntimeVal) final,
          (view state).ledger[target].2 = some nativeRow →
          readValue nativeRow start = (.ok value, final) →
          Storage.valueAt (GuestLedger.commitStorageFrame state.store)
            (controller.storage.slot .temporary (sessionFlagKey "FlashLoanOngoing")) = some value) :
    FlagReadAgrees (readTemporaryFlashLoanFlag costs effects view depth remaining contract readValue)
      (fun state => sessionFlag controller state .temporary "FlashLoanOngoing") := by
  intro state meter value charged ran
  unfold readTemporaryFlashLoanFlag at ran
  rcases native : NativeSupplyStorage.runTemporaryBoolRead costs effects (view state) depth remaining
      contract (sessionFlagKey "FlashLoanOngoing") readValue meter with ⟨observed, reached⟩
  simp only [ExceptT.run, ExceptT.mk, native] at ran
  cases observed with
  | error error => cases ran
  | ok flag =>
    cases ran
    rcases NativeSupplyStorage.temporary_bool_read_success native with ⟨prelude, rfl⟩ | ⟨entry, beforeRead, prelude, decoded⟩
    · exact session_flag_of_slot (readable _ _ _ _ prelude) (absent _ _ _ prelude)
    · obtain ⟨target, fits, ordered, projects⟩ := present _ _ _ _ prelude
      have selected := NativeSupplyStorage.temporary_read_prelude_returns_ordered_row prelude target fits ordered
      exact session_flag_of_slot (readable _ _ _ _ prelude) (projects _ _ _ _ selected decoded)

open NativeStorageProtocol28.NativeStorageHas in
/-- The native enforcing footprint encodes read-only and read-write
access as a Bool at the matching ordered slot. An undeclared key has
no equal comparison in the footprint. -/
def FlashFootprintProjection (controller : GuestLedger.Context) (view : NativeSupplyStorage.PersistentTtlView)
    (costs : Budget.Schedule) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) : Prop :=
  let key := sessionFlagKey "FlashLoanOngoing"
  let cmp := MapLookup.compareContractData costs (ScValCompare.compareProjected costs depth remaining)
    contract (ScValEncode.encode key) .Temporary
  match controller.storage.footprint (controller.storage.slot .temporary key) with
  | none => ∀ i (_inBounds : i < view.footprint.size) initial,
      (cmp view.footprint[i].1 initial).1 ≠ .ok .eq
  | some access => ∃ (target : Nat) (fits : target < view.footprint.size),
      view.footprint[target].2 = (access == .readWrite) ∧
      ∀ i (_inBounds : i < view.footprint.size) initial order,
        (cmp view.footprint[i].1 initial).1 = .ok order → order = compare i target

open NativeStorageProtocol28.NativeStorageHas in
private theorem flash_footprint_hit_projects_access
    {controller : GuestLedger.Context} {view : NativeSupplyStorage.PersistentTtlView}
    (projects : FlashFootprintProjection controller view costs depth remaining contract)
    (hit : MapLookup.getByKey costs MapLookupMir.footprintSize view.footprint
      (MapLookup.compareContractData costs (ScValCompare.compareProjected costs depth remaining)
        contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) .Temporary) initial =
      (.ok (some writable), checked)) :
    controller.storage.footprint (controller.storage.slot .temporary (sessionFlagKey "FlashLoanOngoing")) =
      some (if writable then .readWrite else .readOnly) := by
  unfold FlashFootprintProjection at projects
  dsimp only at projects
  cases access : controller.storage.footprint
      (controller.storage.slot .temporary (sessionFlagKey "FlashLoanOngoing")) with
  | none =>
    rw [access] at projects
    have missed := native_lookup_absent_reads_none projects hit
    contradiction
  | some permission =>
    rw [access] at projects
    obtain ⟨target, fits, value, ordered⟩ := projects
    have selected := MapLookup.keyed_success_reads_target costs MapLookupMir.footprintSize
      view.footprint _ initial target fits ordered (congrArg Prod.fst hit)
    have writableEq := Option.some.inj selected
    rw [writableEq, value]
    cases permission <;> rfl

open NativeStorageProtocol28.NativeStorageHas in
/-- A reached footprint hit derives SDK read access from the projected
footprint, including rejection of an undeclared slot. -/
theorem metered_flash_prelude_enforces_projected_access
    {controller : GuestLedger.Context} {view : NativeSupplyStorage.PersistentTtlView}
    (ran : NativeSupplyStorage.runTemporaryReadPrelude costs effects view depth remaining
      contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) initial = (.ok result, charged))
    (projects : FlashFootprintProjection controller view costs depth remaining contract) :
    Storage.enforce controller.storage
      (controller.storage.slot .temporary (sessionFlagKey "FlashLoanOngoing")) .readOnly = .ok () := by
  obtain ⟨_, writable, _, hit⟩ := NativeSupplyStorage.temporary_read_prelude_has_declared_access ran
  unfold Storage.enforce
  rw [flash_footprint_hit_projects_access projects hit]
  cases writable <;> rfl

def flashSessionValue (controller : GuestLedger.Context) (store : GuestLedger.Store) : Option RuntimeVal :=
  Storage.valueAt store (controller.storage.slot .temporary (sessionFlagKey "FlashLoanOngoing"))

/-- The production setter stores true on entry and deletes the temporary
entry on exit. This is the storage effect independently of its caller. -/
def setFlashSession (controller : GuestLedger.Context) (store : GuestLedger.Store) (ongoing : Bool) :
    Except Storage.Error GuestLedger.Store :=
  let key := sessionFlagKey "FlashLoanOngoing"
  if ongoing then Storage.putContractData controller.storage store .temporary key (.bool true)
  else Storage.delContractData controller.storage store .temporary key

theorem set_flash_session_value {controller store ongoing after}
    (ran : setFlashSession controller store ongoing = .ok after) :
    flashSessionValue controller after = if ongoing then some (.bool true) else none := by
  cases ongoing
  · have deleted := Storage.del_contract_data_effect controller.storage store after .temporary
      (sessionFlagKey "FlashLoanOngoing") ran
    unfold flashSessionValue Storage.valueAt
    rw [deleted.1]
    rfl
  · exact (Storage.put_contract_data_effect controller.storage store after .temporary
      (sessionFlagKey "FlashLoanOngoing") (.bool true) ran).1

theorem set_flash_session_flag_reads_value {controller store ongoing after} (state : GuestLedger.State)
    (ran : setFlashSession controller store ongoing = .ok after) :
    sessionFlag controller {state with store := GuestLedger.startStorageFrame after}
      .temporary "FlashLoanOngoing" = .ok ongoing := by
  have written : Storage.enforce controller.storage
      (controller.storage.slot .temporary (sessionFlagKey "FlashLoanOngoing")) .readWrite = .ok () := by
    cases ongoing
    · exact Storage.write_access_of_del_contract_data_ok _ _ _ _ _ ran
    · exact Storage.write_access_of_put_contract_data_ok _ _ _ _ _ _ ran
  have stored := set_flash_session_value ran
  have readable := Storage.enforce_read_of_write _ _ written
  have selected := session_flag_of_slot
    (state := {state with store := GuestLedger.startStorageFrame after}) readable
    (by simpa only [GuestLedger.commit_untouched_storage] using stored :
      flashSessionValue controller (GuestLedger.commitStorageFrame (GuestLedger.startStorageFrame after)) =
        if ongoing then some (.bool true) else none)
  cases ongoing <;> exact selected

def FlashSessionIsBoolean (controller : GuestLedger.Context) (state : GuestLedger.State) : Prop :=
  ∀ value, flashSessionValue controller (GuestLedger.commitStorageFrame state.store) = some value →
    ∃ flag, value = .bool flag

theorem flash_session_set_is_boolean {controller store ongoing after} (state : GuestLedger.State)
    (ran : setFlashSession controller store ongoing = .ok after) :
    FlashSessionIsBoolean controller {state with store := GuestLedger.startStorageFrame after} := by
  intro value read
  change flashSessionValue controller (GuestLedger.commitStorageFrame (GuestLedger.startStorageFrame after)) =
    some value at read
  rw [GuestLedger.commit_untouched_storage, set_flash_session_value ran] at read
  cases ongoing
  · cases read
  · exact ⟨true, (Option.some.inj read).symm⟩

private def writeFlashSession (controller : GuestLedger.Context) (state : GuestLedger.State)
    (ongoing : Bool) : Except Trap GuestLedger.State := do
  let stored ← (setFlashSession controller (GuestLedger.commitStorageFrame state.store) ongoing).mapError
    GuestStorage.errorTrap
  return {state with store := GuestLedger.startStorageFrame stored}

private theorem write_flash_session_reads_flag {controller state ongoing after}
    (ran : writeFlashSession controller state ongoing = .ok after) :
    sessionFlag controller after .temporary "FlashLoanOngoing" = .ok ongoing := by
  unfold writeFlashSession at ran
  obtain ⟨_, written, done⟩ := PoolSupplyHost.exceptSucceeded ran
  cases done
  exact set_flash_session_flag_reads_value state (PoolSupplyHost.exceptUnmap written)

/-- The modeled Controller guard snapshots the prior flag, sets it for
the callback, and clears it on a successful exit from an outer window. -/
def withControllerFlashGuard (controller : GuestLedger.Context)
    (body : GuestLedger.State → Except Trap (α × GuestLedger.State)) (before : GuestLedger.State) :
    Except Trap (α × GuestLedger.State) := do
  let previous ← sessionFlag controller before .temporary "FlashLoanOngoing"
  let active ← writeFlashSession controller before true
  let (result, executed) ← body active
  let finished ← (if previous then .ok executed else writeFlashSession controller executed false)
  return (result, finished)

/-- An admitted callback sees the active guard. Its successful return
restores the original flag when the callback preserves the active window. -/
theorem controller_flash_guard_restores_previous_flag
    {α : Type} {body : GuestLedger.State → Except Trap (α × GuestLedger.State)}
    {controller before value after}
    (ran : withControllerFlashGuard controller body before = .ok (value, after))
    (preserves : ∀ active result executed, body active = .ok (result, executed) →
      sessionFlag controller active .temporary "FlashLoanOngoing" = .ok true →
      sessionFlag controller executed .temporary "FlashLoanOngoing" = .ok true) :
    ∃ previous active executed,
      sessionFlag controller before .temporary "FlashLoanOngoing" = .ok previous ∧
      sessionFlag controller active .temporary "FlashLoanOngoing" = .ok true ∧
      body active = .ok (value, executed) ∧
      sessionFlag controller after .temporary "FlashLoanOngoing" = .ok previous := by
  unfold withControllerFlashGuard at ran
  obtain ⟨previous, read, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨active, opened, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨⟨_, executed⟩, called, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨_, closed, done⟩ := PoolSupplyHost.exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  obtain ⟨rfl, rfl⟩ := done
  have guard := write_flash_session_reads_flag opened
  refine ⟨previous, active, executed, read, guard, called, ?_⟩
  cases previous
  · exact write_flash_session_reads_flag closed
  · cases closed
    exact preserves active _ executed called guard

theorem controller_flash_guard_failure_restores_entry
    {α : Type} {body : GuestLedger.State → Except Trap (α × GuestLedger.State)}
    {controller before error}
    (failed : withControllerFlashGuard controller body before = .error error) :
    Transaction.step (fun state () => withControllerFlashGuard controller body state) before () =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- A public Supply inside an active guard stops after authorization and
retains the meter reached by the flag read. -/
theorem metered_sdk_supply_rejects_entered_flash_guard
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (opened : writeFlashSession controller outer true = .ok before)
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : (readPause before).run meter = (.ok false, afterPause))
    (auth : authorize (pushSupplyFrame before (args.invocation controller)) args.caller = .ok authorized)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (read : (readFlash authorized).run afterPause = (.ok flag, charged))
    (agrees : FlagReadAgrees readFlash (fun state => sessionFlag controller state .temporary "FlashLoanOngoing")) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
      readPause readFlash before wire meter = (.error (.boundary (.hostError 0 400)), before, charged) := by
  have authorizationStore := authFrame _ _ _ auth
  change authorized.store = before.store at authorizationStore
  have active := write_flash_session_reads_flag opened
  have observed := agrees _ _ _ _ read
  have afterAuth : sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok true := by
    simpa [sessionFlag, authorizationStore] using active
  have flagEq := Except.ok.inj (observed.symm.trans afterAuth)
  exact metered_sdk_flash_true_restores_entry decoded unpaused auth (flagEq ▸ read)

/-- A successful outer guard actually clears the temporary row. Its
callback's last flag value does not affect that clearing write. -/
theorem controller_outer_flash_guard_clears_slot
    {α : Type} {body : GuestLedger.State → Except Trap (α × GuestLedger.State)}
    {controller outer result before}
    (inactive : sessionFlag controller outer .temporary "FlashLoanOngoing" = .ok false)
    (ran : withControllerFlashGuard controller body outer = .ok (result, before)) :
    ∃ active executed, writeFlashSession controller outer true = .ok active ∧
      body active = .ok (result, executed) ∧ writeFlashSession controller executed false = .ok before := by
  unfold withControllerFlashGuard at ran
  simp only [inactive, Bind.bind, Except.bind, Bool.false_eq_true, ite_false] at ran
  obtain ⟨active, opened, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨⟨_, executed⟩, called, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  obtain ⟨_, cleared, done⟩ := PoolSupplyHost.exceptSucceeded ran
  cases done
  exact ⟨active, executed, opened, called, cleared⟩

/-- After an outer flash guard closes, successful preflight passes
the original SDK payment vector to aggregation. The continuation
starts at the meter reached by the now-false flag read and uses the
cleared state as the public Supply savepoint. -/
theorem metered_sdk_supply_after_outer_flash_guard
    {α : Type} {body : GuestLedger.State → Except Trap (α × GuestLedger.State)}
    {guardResult : α}
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (inactive : sessionFlag controller outer .temporary "FlashLoanOngoing" = .ok false)
    (guard : withControllerFlashGuard controller body outer = .ok (guardResult, before))
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : (readPause before).run meter = (.ok false, afterPause))
    (auth : authorize (pushSupplyFrame before (args.invocation controller)) args.caller = .ok authorized)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (read : (readFlash authorized).run afterPause = (.ok flag, afterFlash))
    (agrees : FlagReadAgrees readFlash (fun state => sessionFlag controller state .temporary "FlashLoanOngoing")) :
    flag = false ∧
      transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call
        readPause readFlash before wire meter =
      publishPublicResult before ((runSdkSupplyWithAdmission controller pool env tokenAt authorize nftAt call
        (fun decodedArgs => do
          let (request, rows) ← boundary
            (ControllerSupplySdk.aggregateSdkSupply env pool.addressId decodedArgs)
          pure (request, rows, authorized))
        before wire).run afterFlash) := by
  obtain ⟨_, _, _, _, cleared⟩ := controller_outer_flash_guard_clears_slot inactive guard
  have authorizationStore := authFrame _ _ _ auth
  change authorized.store = before.store at authorizationStore
  have afterAuth : sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false := by
    simpa [sessionFlag, authorizationStore] using write_flash_session_reads_flag cleared
  have flagEq := Except.ok.inj ((agrees _ _ _ _ read).symm.trans afterAuth)
  refine ⟨flagEq, ?_⟩
  have clearRead : (readFlash authorized).run afterPause = (.ok false, afterFlash) := flagEq ▸ read
  simp only [transactSdkPublicWithFlagReads, runSdkSupplyWithAdmission, admitSdkSupplyWithFlagReads, admitSdkSupplyMetered,
    run_bind, run_boundary, Except.mapError, decoded, unpaused, auth, clearRead, Bool.false_eq_true, ite_false]

open NativeStorageProtocol28.NativeStorageHas in
/-- Both metered lookups target the native representation of the
Controller's temporary flash-loan slot. -/
def FlashLedgerProjection (controller : GuestLedger.Context) (state : GuestLedger.State)
    (view : NativeSupplyStorage.PersistentTtlView) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (encodeRow : RuntimeVal → Bridge.Entry) : Prop :=
  let raw := ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")
  let nativeKey := Bridge.contractDataKey (.Contract contract) raw .Temporary
  ∃ (target : Nat) (fits : target < view.ledger.size),
    view.ledger[target].2 =
      (flashSessionValue controller (GuestLedger.commitStorageFrame state.store)).map encodeRow ∧
    (∀ i (inBounds : i < view.ledger.size) initial order,
      ((MapLookup.compareContractData costs (ScValCompare.compareProjected costs depth remaining)
        contract raw .Temporary) view.ledger[i].1 initial).1 = .ok order → order = compare i target) ∧
    (∀ i (inBounds : i < view.ledger.size) initial order,
      ((effects.withContractComparison costs depth remaining).compare nativeKey
        view.ledger[i].1 initial).1 = .ok order → order = compare i target)

open NativeStorageProtocol28.NativeStorageHas in
/-- Derive the flag read from one projected native slot, including its
explicit empty form. Both metered searches use that slot. The conversion
callback has to decode the projected row value. -/
theorem metered_flash_agrees_of_projected_row
    (encodeRow : GuestLedger.State → RuntimeVal → Bridge.Entry)
    (footprint : ∀ state, FlashFootprintProjection controller (view state) costs depth remaining contract)
    (projects : ∀ state, FlashLedgerProjection controller state (view state) costs effects depth remaining
      contract (encodeRow state))
    (converts : ∀ state stored initial decoded charged,
      flashSessionValue controller (GuestLedger.commitStorageFrame state.store) = some stored →
      readValue (encodeRow state stored) initial = (.ok decoded, charged) → decoded = stored) :
    FlagReadAgrees (readTemporaryFlashLoanFlag costs effects view depth remaining contract readValue)
      (fun state => sessionFlag controller state .temporary "FlashLoanOngoing") := by
  intro state meter value charged ran
  unfold readTemporaryFlashLoanFlag at ran
  rcases native : NativeSupplyStorage.runTemporaryBoolRead costs effects (view state) depth remaining
      contract (sessionFlagKey "FlashLoanOngoing") readValue meter with ⟨observed, reached⟩
  simp only [ExceptT.run, ExceptT.mk, native] at ran
  cases observed with
  | error error => cases ran
  | ok flag =>
    cases ran
    obtain ⟨target, fits, projected, presenceOrder, readOrder⟩ := projects state
    rcases NativeSupplyStorage.temporary_bool_read_success native with
      ⟨prelude, rfl⟩ | ⟨entry, beforeRead, prelude, decoded⟩
    · have selected := NativeSupplyStorage.temporary_read_prelude_selects_slot prelude target fits
        presenceOrder readOrder
      rw [projected] at selected
      have empty := Option.map_eq_none_iff.mp selected.symm
      exact session_flag_of_slot (metered_flash_prelude_enforces_projected_access prelude (footprint state)) empty
    · have selected := NativeSupplyStorage.temporary_read_prelude_selects_slot prelude target fits
        presenceOrder readOrder
      rw [projected] at selected
      obtain ⟨stored, slot, encoded⟩ := Option.map_eq_some_iff.mp selected.symm
      rw [← encoded] at decoded
      have exactValue := converts state stored _ _ _ slot decoded
      rw [← exactValue] at slot
      exact session_flag_of_slot (metered_flash_prelude_enforces_projected_access prelude (footprint state)) slot

open NativeStorageProtocol28.NativeStorageHas in
/-- Specialize SDK flag agreement to the actual metered temporary value
reader. A present typed Boolean determines the warm cache or cold XDR
payload, so there is no comparison of SDK and native return values in
the premises. -/
theorem metered_flash_agrees_with_temporary_decoder
    {cached : Bridge.Entry → Option ContractDataXdr.Entry}
    (encodeRow : GuestLedger.State → RuntimeVal → Bridge.Entry)
    (footprint : ∀ state, FlashFootprintProjection controller (view state) costs (depth + 1) remaining contract)
    (projects : ∀ state, FlashLedgerProjection controller state (view state) costs effects (depth + 1) remaining
      contract (encodeRow state))
    (boolean : ∀ state, FlashSessionIsBoolean controller state)
    (payload : ∀ state flag,
      flashSessionValue controller (GuestLedger.commitStorageFrame state.store) = some (.bool flag) →
      let entry := encodeRow state (.bool flag)
      match cached entry with
      | some row => row.value = .bool flag
      | none => ∀ row, NativeSupplyStorage.decodeTemporaryContractRow entry.1 = .ok row →
          row.value = .bool flag) :
    FlagReadAgrees
      (readTemporaryFlashLoanFlag costs effects view (depth + 1) remaining contract
        (fun entry => NativeSupplyStorage.readTemporaryContractValue costs (depth + 1) remaining contract
          (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) admitObject remainingConversion (cached entry) entry))
      (fun state => sessionFlag controller state .temporary "FlashLoanOngoing") := by
  apply metered_flash_agrees_of_projected_row encodeRow footprint projects
  intro state stored initial decoded charged slot converted
  obtain ⟨flag, rfl⟩ := boolean state stored slot
  exact (NativeSupplyStorage.temporary_contract_bool_value_exact (payload state flag slot) converted).1

open NativeStorageProtocol28.NativeStorageHas in
/-- A present canonical Boolean entry feeds the native SDK read. Whether
cold or cached, conversion returns that Bool at the meter reached by the
lazy ledger read, after any decoding, allocation and key verification. -/
theorem metered_sdk_flash_uses_selected_boolean
    {state : GuestLedger.State} {cached : Bridge.Entry → Option ContractDataXdr.Entry}
    {meter : Budget.Meter}
    (selected : NativeSupplyStorage.runTemporaryReadPrelude costs effects (view state) (depth + 1)
      remaining contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) meter =
        (.ok (some entry), afterLookup))
    (source : match cached entry with
      | some row => row.value = .bool expected
      | none => ∀ row, NativeSupplyStorage.decodeTemporaryContractRow entry.1 = .ok row →
          row.value = .bool expected)
    (ran : (readTemporaryFlashLoanFlag costs effects view (depth + 1) remaining contract
      (fun row => NativeSupplyStorage.readTemporaryContractValue costs (depth + 1) remaining contract
        (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) admitObject remainingConversion (cached row) row)
      state).run meter = (.ok flag, charged)) :
    flag = expected ∧ charged =
      (LazyEntry.read costs NativeSupplyStorage.decodeTemporaryContractRow
        (NativeSupplyStorage.verifyDecodedContractDataKey costs (depth + 1) remaining contract
          (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) .Temporary)
        ⟨some entry.1, cached entry⟩ afterLookup).meter := by
  let convert := fun row => NativeSupplyStorage.readTemporaryContractValue costs (depth + 1) remaining contract
    (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) admitObject remainingConversion (cached row) row
  rcases native : NativeSupplyStorage.runTemporaryBoolRead costs effects (view state) (depth + 1) remaining
      contract (sessionFlagKey "FlashLoanOngoing") convert meter with ⟨outcome, reached⟩
  change (readTemporaryFlashLoanFlag costs effects view (depth + 1) remaining contract convert state).run meter =
    (.ok flag, charged) at ran
  simp only [readTemporaryFlashLoanFlag, ExceptT.run, ExceptT.mk, native] at ran
  cases outcome with
  | error error => cases ran
  | ok observed =>
    cases ran
    rcases NativeSupplyStorage.temporary_bool_read_success native with
      ⟨missing, _⟩ | ⟨actual, decoding, found, converted⟩
    · rw [selected] at missing
      cases missing
    · rw [selected] at found
      cases found
      obtain ⟨same, reached⟩ := NativeSupplyStorage.temporary_contract_bool_value_exact source converted
      exact ⟨RuntimeVal.bool.inj same, reached⟩

open NativeStorageProtocol28.NativeStorageHas in
/-- The native absence branch stops at the presence meter. Its ledger
projection agrees with the SDK's default false without a value read. -/
theorem metered_sdk_flash_absence_agrees
    {state : GuestLedger.State}
    (native : NativeSupplyStorage.runTemporaryReadPrelude costs effects (view state) depth remaining
      contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) meter = (.ok none, charged))
    (ledger : Storage.hasContractData controller.storage (GuestLedger.commitStorageFrame state.store)
      .temporary (sessionFlagKey "FlashLoanOngoing") = .ok false) :
    (readTemporaryFlashLoanFlag costs effects view depth remaining contract readValue state).run meter =
      (.ok false, charged) ∧ sessionFlag controller state .temporary "FlashLoanOngoing" = .ok false := by
  refine ⟨?_, session_flag_absence_skips_read ledger⟩
  simp [readTemporaryFlashLoanFlag, ExceptT.run, ExceptT.mk, NativeSupplyStorage.runTemporaryBoolRead,
    native, Except.mapError]

open NativeStorageProtocol28.NativeStorageHas in
theorem metered_sdk_flash_lookup_failure_restores_entry
    {readPause : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : (readPause before).run meter = (.ok false, afterPause))
    (auth : authorize (pushSupplyFrame before (args.invocation controller)) args.caller = .ok authorized)
    (failed : NativeSupplyStorage.runTemporaryReadPrelude costs effects (view authorized)
      depth remaining contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) afterPause =
        (.error error, charged)) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call readPause
      (readTemporaryFlashLoanFlag costs effects view depth remaining contract readValue) before wire meter =
        (.error (.boundary (NativeSupplyStorage.nativePresenceTrap error)), before, charged) := by
  apply metered_sdk_flash_read_failure_restores_entry decoded unpaused auth
  simp only [readTemporaryFlashLoanFlag, ExceptT.run, ExceptT.mk,
    NativeSupplyStorage.temporary_bool_read_stops_at_lookup_failure failed, Except.mapError]

open NativeStorageProtocol28.NativeStorageHas in
/-- A successfully converted non-Bool reaches the SDK unwrap trap. The
returned meter includes the value conversion and the savepoint restores authorization. -/
theorem metered_sdk_malformed_flash_value_restores_entry
    {readPause : GuestLedger.State → Metered Bool}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : (readPause before).run meter = (.ok false, afterPause))
    (auth : authorize (pushSupplyFrame before (args.invocation controller)) args.caller = .ok authorized)
    (selected : NativeSupplyStorage.runTemporaryReadPrelude costs effects (view authorized)
      depth remaining contract (ScValEncode.encode (sessionFlagKey "FlashLoanOngoing")) afterPause =
        (.ok (some entry), beforeConversion))
    (converted : readValue entry beforeConversion = (.ok value, charged))
    (malformed : ∀ flag, value ≠ .bool flag) :
    transactSdkPublicWithFlagReads controller pool env tokenAt authorize nftAt call readPause
      (readTemporaryFlashLoanFlag costs effects view depth remaining contract readValue) before wire meter =
        (.error (.boundary .unreachable), before, charged) := by
  apply metered_sdk_flash_read_failure_restores_entry decoded unpaused auth
  cases value <;> simp_all [readTemporaryFlashLoanFlag, ExceptT.run, ExceptT.mk,
    NativeSupplyStorage.runTemporaryBoolRead, Except.mapError]

noncomputable def transactSdkPublicWithIsolation (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (tokenAt : TokenRegistry) (authorize : StellarAsset.Authorize)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (before : GuestLedger.State) (wire : List GuestObjects.Word) (meter : Budget.Meter) :
    Except SupplyError GuestObjects.Word × GuestLedger.State × Budget.Meter :=
  publishPublicResult before ((runSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire).run meter)

theorem sdk_public_outer_decode_failure
    (denied : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .error error) :
    transactSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire meter =
      (.error (.boundary error), before, meter) := by
  simp only [transactSdkPublicWithIsolation, publishPublicResult, runSdkPublicWithIsolation, runSdkSupplyWithAdmission, run_bind, run_boundary, denied, Except.mapError]

theorem sdk_public_admission_failure
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (denied : ControllerSupplySdk.admitSdkSupply controller env pool.addressId authorize before args = .error error) :
    transactSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire meter =
      (.error (.boundary error), before, meter) := by
  simp only [transactSdkPublicWithIsolation, publishPublicResult, runSdkPublicWithIsolation, runSdkSupplyWithAdmission, run_bind, run_boundary,
    decoded, denied, Except.mapError]

theorem sdk_public_pause_read_failure_restores_entry
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (denied : sessionFlag controller before .instance "Paused" = .error error) :
    transactSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire meter =
      (.error (.boundary error), before, meter) :=
  sdk_public_admission_failure decoded
    (ControllerSupplySdk.sdk_supply_pause_read_error_precedes_authorization denied)

theorem sdk_public_flash_loan_read_failure_restores_entry
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : sessionFlag controller before .instance "Paused" = .ok false)
    (auth : authorize (pushSupplyFrame before (args.invocation controller)) args.caller = .ok authorized)
    (denied : sessionFlag controller authorized .temporary "FlashLoanOngoing" = .error error) :
    transactSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire meter =
      (.error (.boundary error), before, meter) :=
  sdk_public_admission_failure decoded
    (ControllerSupplySdk.sdk_supply_flash_loan_read_error_precedes_payments unpaused auth denied)

theorem sdk_public_failure_restores_entry
    (failed : (runSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire).run meter =
      (.error error, charged)) :
    transactSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire meter =
      (.error error, before, charged) := by
  simp only [transactSdkPublicWithIsolation, publishPublicResult, failed]

theorem sdk_public_isolation_failure_stops_funding
    {openedId : U64}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (admission : ControllerSupplySdk.admitSdkSupply controller env pool.addressId authorize before args =
      .ok (request, rows, admitted))
    (account : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (openedId, position, opened))
    (denied : (isolateAndResolveSupply controller pool call rows openedId position opened).run meter =
      (.error error, charged)) :
    transactSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire meter =
      (.error error, before, charged) := by
  apply sdk_public_failure_restores_entry
  simp only [runSdkPublicWithIsolation, runSdkSupplyWithAdmission, run_bind, run_boundary, Except.mapError, decoded, admission, account, denied]

private theorem isolation_resolution_uses_opened_account
    {openedId : U64}
    (ran : (isolateAndResolveSupply controller pool call rows openedId account opened).run meter =
      (.ok (deposits, plan, ready, cache), reached)) :
    deposits = supplyDeposits rows ∧ plan.writeback.accountId = openedId ∧
      plan.writeback.positions = account.positions := by
  unfold isolateAndResolveSupply at ran
  obtain ⟨⟨fresh, _⟩, _, _, ran⟩ := metered_succeeded ran
  obtain ⟨⟨checked, _⟩, _, _, ran⟩ := metered_succeeded ran
  obtain ⟨⟨planned, _⟩, _, finished, ran⟩ := metered_succeeded ran
  obtain ⟨_, _, _, done⟩ := metered_succeeded ran
  simp only [run_pure] at done
  cases done
  exact ⟨rfl, ControllerSupplyMarkets.finished_supply_keeps_account_identity (boundary_succeeded finished).1⟩

/-- Every funded market comes from an admitted SDK payment, even after
the measured funding pass replaces requested amounts with receipts. -/
private theorem sdk_resolved_deposits_round_trip
    {openedId : U64}
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id)
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (resolved : (isolateAndResolveSupply controller pool call rows openedId account opened).run meter =
      (.ok (deposits, plan, ready, cache), reached)) :
    ∀ deposit ∈ deposits, pool.addressId (pool.address deposit.market.asset) = some deposit.market.asset := by
  have codec := ControllerSupplySdk.sdk_aggregation_market_address_round_trips canonical aggregated
  rw [(isolation_resolution_uses_opened_account resolved).1]
  intro deposit member
  obtain ⟨payment, submitted, rfl⟩ := List.mem_map.mp member
  exact codec payment.1 (List.mem_map_of_mem submitted)

/-- Reaching the return stage guarantees an inline result even when the
object table has no room for an allocation. -/
theorem sdk_public_returns_inline_after_execution
    {openedId : U64}
    (decoded : ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args)
    (admission : ControllerSupplySdk.admitSdkSupply controller env pool.addressId authorize before args =
      .ok (request, rows, admitted))
    (account : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (openedId, position, opened))
    (isolated : (isolateAndResolveSupply controller pool call rows openedId position opened).run meter =
      (.ok (deposits, plan, ready, cache), reached))
    (executed : (executeResolvedSupply controller pool env tokenAt authorize request deposits plan ready cache).run reached =
      (.ok (resolved, committed), charged))
    : resolved.val < 2 ^ 32 ∧
      transactSdkPublicWithIsolation controller pool env tokenAt authorize nftAt call before wire meter =
        (.ok (GuestU64.encodeInline resolved.bv), popSignedFrame committed, charged) := by
  obtain ⟨_, _, _, _, _, same, _⟩ := accepted_execution_uses_pool_finalizer executed
  have fits : resolved.val < 2 ^ 32 := by
    rw [same, (isolation_resolution_uses_opened_account isolated).2.1]
    exact (opened_admitted_account_properties account).2
  refine ⟨fits, ?_⟩
  simp only [transactSdkPublicWithIsolation, publishPublicResult, runSdkPublicWithIsolation, runSdkSupplyWithAdmission, run_bind,
    run_boundary, Except.mapError, decoded, admission, account, isolated, executed,
    ControllerSupplySdk.encode_nft_account_inline _ _ fits, run_pure]

set_option maxHeartbeats 600000 in
/-- Every successful SDK run links the authorized arguments, measured
funding, extracted Pool legs and Controller writeback to one returned word. -/
theorem accepted_sdk_public_uses_measured_receipts
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (ran : transactSdkPublicMetered controller pool env tokenAt authorize meteredAuthorize nftAt call
      readPause readFlash before wire meter = (.ok word, after, charged))
    (authorizationAgrees : AuthorizationAgrees meteredAuthorize authorize)
    (pauseAgrees : FlagReadAgrees readPause (fun state => sessionFlag controller state .instance "Paused"))
    (flashAgrees : FlagReadAgrees readFlash (fun state => sessionFlag controller state .temporary "FlashLoanOngoing"))
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id) :
    ∃ (args : ControllerSupplySdk.SupplyArgs) (request : SupplyRequest) (rows : List Payment)
      (admitted ready final : GuestLedger.State) (plan : ResolvedSupply) (deposits : List Deposit)
      (reached : FundedCall) (objects : GuestObjects.Table) (id : U64)
      (account : ExistingSupplyAccount) (opened : GuestLedger.State) (cache : NativeSupplyStorage.PoolDecodedCache)
      (afterPause afterAuth afterAdmission budgetAtFunding fundedMeter : Budget.Meter),
      ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args ∧
      ControllerSupplySdk.admitSdkSupply controller env pool.addressId authorize before args =
        .ok (request, rows, admitted) ∧
      (readPause before).run meter = (.ok false, afterPause) ∧
      (meteredAuthorize (pushSupplyFrame before (args.invocation controller)) args.caller).run afterPause =
        (.ok admitted, afterAuth) ∧
      (readFlash admitted).run afterAuth = (.ok false, afterAdmission) ∧
      openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened) ∧
      (isolateAndResolveSupply controller pool call rows id account opened).run afterAdmission =
        (.ok (deposits, plan, ready, cache), budgetAtFunding) ∧
      (fundAndCall pool tokenAt authorize request.caller plan.writeback.positions ready deposits cache).run budgetAtFunding =
        (.ok reached, fundedMeter) ∧
      MeasuredSupplyBatch pool.address tokenAt authorize request.caller pool.ledger.contractId
        plan.writeback.positions ready deposits reached.entries reached.funded ∧
      List.Forall₂ (fun entry leg => leg.result.1.actual_amount = entry.action.amount)
        reached.entries reached.pool.legs ∧
      finalizeSupply controller pool.address pool.addressId env (GuestLedger.commitStorageFrame ready.store)
        plan.writeback plan.loadRiskMarkets reached.pool.state reached.entries reached.pool.returned = .ok final ∧
      SupplyWritebackEffects controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (reached.pool.legs.map fun leg => leg.result.1) final ∧
      plan.writeback.accountId.val < 2 ^ 32 ∧ word = GuestU64.encodeInline plan.writeback.accountId.bv ∧
      objects = final.objects ∧
      after = popSignedFrame {final with auth := final.auth.popFrame, objects} := by
  unfold transactSdkPublicMetered at ran
  have reached : (runSdkSupplyWithAdmission controller pool env tokenAt authorize nftAt call
      (admitSdkSupplyMetered controller env pool.addressId meteredAuthorize readPause readFlash before) before wire).run
      meter = (.ok (word, after), charged) := by
    revert ran
    generalize execution : (runSdkSupplyWithAdmission controller pool env tokenAt authorize nftAt call
      (admitSdkSupplyMetered controller env pool.addressId meteredAuthorize readPause readFlash before) before wire).run
      meter = outcome
    rcases outcome with ⟨result, chargedHere⟩
    cases result with
    | error error => simp [publishPublicResult]
    | ok pair =>
      rcases pair with ⟨returned, committed⟩
      intro done
      simp only [publishPublicResult, Prod.mk.injEq, Except.ok.injEq] at done
      obtain ⟨rfl, rfl, rfl⟩ := done
      rfl
  clear ran
  unfold runSdkSupplyWithAdmission at reached
  have ran := reached
  clear reached
  obtain ⟨args, afterDecode, decoded, ran⟩ := metered_succeeded ran
  obtain ⟨⟨request, rows, admitted⟩, afterAdmission, admission, ran⟩ := metered_succeeded ran
  obtain ⟨⟨id, account, opened⟩, afterOpen, openedOk, ran⟩ := metered_succeeded ran
  obtain ⟨⟨deposits, plan, ready, cache⟩, budgetAtFunding, isolated, ran⟩ := metered_succeeded ran
  obtain ⟨⟨resolved, committed⟩, _, executed, ran⟩ := metered_succeeded ran
  obtain ⟨⟨returned, objects⟩, _, encoded, ran⟩ := metered_succeeded ran
  rw [run_pure] at ran
  cases ran
  obtain ⟨readWords, sameDecode⟩ := boundary_succeeded decoded
  rw [← sameDecode] at admission
  obtain ⟨admittedOk, afterPause, afterAuth, pauseRead, qualified, flashRead⟩ :=
    metered_admission_success admission authorizationAgrees pauseAgrees flashAgrees
  obtain ⟨accountOk, sameOpen⟩ := boundary_succeeded openedOk
  obtain ⟨encodedOk, sameEncoding⟩ := boundary_succeeded encoded
  rw [← sameOpen] at isolated
  rw [sameEncoding] at executed
  obtain ⟨reached, final, fundedMeter, funded, finalized, rfl, rfl⟩ := accepted_execution_uses_pool_finalizer executed
  have codec := sdk_resolved_deposits_round_trip canonical
    (ControllerSupplySdk.sdk_admission_uses_aggregation admittedOk) isolated
  obtain ⟨measured, matched, encodedPool⟩ := funded_pool_credits_measured_receipts funded codec
  obtain ⟨_, sameId, positions⟩ := isolation_resolution_uses_opened_account isolated
  obtain ⟨ordered, idFits⟩ := opened_admitted_account_properties accountOk
  have fits : plan.writeback.accountId.val < 2 ^ 32 := by rw [sameId]; exact idFits
  have ordered : GuestMap.Ordered plan.writeback.positions := positions.symm ▸ ordered
  have sameEncoding := Except.ok.inj
    ((ControllerSupplySdk.encode_nft_account_inline final.objects _ fits).symm.trans encodedOk)
  have finalizedTyped : finalizeSupply controller pool.address pool.addressId env
      (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
      reached.entries (.vector ((reached.pool.legs.map fun leg => leg.result.1).map PoolSupplyHost.mutationVal)) =
      .ok final := by
    rw [encodedPool] at finalized
    simpa only [List.map_map, Function.comp_def] using finalized
  have effects := finalized_supply_has_writeback_effects ordered (measured_supply_reads_old_positions measured)
    finalizedTyped
  exact ⟨args, request, rows, admitted, ready, final, plan, deposits, reached, objects, id,
    account, opened, cache, afterPause, afterAuth, afterAdmission, budgetAtFunding, fundedMeter, readWords, admittedOk,
    pauseRead, qualified, flashRead, accountOk, isolated, funded, measured, matched,
    finalized, effects, fits, (congrArg Prod.fst sameEncoding).symm, (congrArg Prod.snd sameEncoding).symm, rfl⟩

set_option maxHeartbeats 600000 in
/-- A successful public SDK Supply with tracked Controller reads links
the authorized account and measured receipts to the exact typed writeback
and inline return. -/
theorem accepted_sdk_public_tracking_uses_measured_receipts
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (ran : transactSdkPublicMetered controller pool env tokenAt authorize meteredAuthorize nftAt call
      readPause readFlash before wire meter (deriveControllerCache := true) = (.ok word, after, charged))
    (authorizationAgrees : AuthorizationAgrees meteredAuthorize authorize)
    (pauseAgrees : FlagReadAgrees readPause (fun state => sessionFlag controller state .instance "Paused"))
    (flashAgrees : FlagReadAgrees readFlash (fun state => sessionFlag controller state .temporary "FlashLoanOngoing"))
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id) :
    ∃ (args : ControllerSupplySdk.SupplyArgs) (request : SupplyRequest) (rows : List Payment)
      (admitted : GuestLedger.State) (id : U64) (account : ExistingSupplyAccount)
      (opened ready final : GuestLedger.State) (plan : ResolvedSupply) (deposits : List Deposit) (reached : FundedCall)
      (cache : NativeSupplyStorage.PoolDecodedCache) (afterOpen atFunding atWriteback : Budget.Meter),
      ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args ∧
      ControllerSupplySdk.admitSdkSupply controller env pool.addressId authorize before args =
        .ok (request, rows, admitted) ∧
      openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened) ∧
      (isolateAndResolveSupply controller pool call rows id account opened).run afterOpen =
        (.ok (deposits, plan, ready, cache), atFunding) ∧
      (fundAndCall pool tokenAt authorize request.caller plan.writeback.positions ready deposits cache).run atFunding =
        (.ok reached, atWriteback) ∧
      plan.writeback.accountId = id ∧
      MeasuredSupplyBatch pool.address tokenAt authorize request.caller pool.ledger.contractId
        plan.writeback.positions ready deposits reached.entries reached.funded ∧
      List.Forall₂ (fun entry leg => leg.result.1.actual_amount = entry.action.amount)
        reached.entries reached.pool.legs ∧
      SupplyWritebackEffects controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (reached.pool.legs.map fun leg => leg.result.1) final ∧
      word = GuestU64.encodeInline id.bv ∧
      after = popSignedFrame {final with auth := final.auth.popFrame} := by
  unfold transactSdkPublicMetered at ran
  generalize execution : (runSdkSupplyWithAdmission controller pool env tokenAt authorize nftAt call
    (admitSdkSupplyMetered controller env pool.addressId meteredAuthorize readPause readFlash before) before wire
      (deriveControllerCache := true)).run meter = outcome at ran
  rcases outcome with ⟨result, reachedMeter⟩
  cases result with
  | error error => cases ran
  | ok pair =>
    rcases pair with ⟨returned, committed⟩
    simp only [publishPublicResult, Prod.mk.injEq, Except.ok.injEq] at ran
    obtain ⟨rfl, rfl, rfl⟩ := ran
    unfold runSdkSupplyWithAdmission at execution
    obtain ⟨args, afterDecode, decoded, execution⟩ := metered_succeeded execution
    obtain ⟨⟨request, rows, admitted⟩, _, admission, execution⟩ := metered_succeeded execution
    obtain ⟨⟨⟨id, account, opened⟩, accountCache⟩, afterOpen, accountRead, execution⟩ := metered_succeeded execution
    obtain ⟨⟨deposits, plan, ready, cache⟩, atFunding, isolated, execution⟩ := metered_succeeded execution
    obtain ⟨⟨resolved, finalized⟩, _, executed, execution⟩ := metered_succeeded execution
    obtain ⟨⟨word, objects⟩, _, encoded, finished⟩ := metered_succeeded execution
    rw [run_pure] at finished
    cases finished
    unfold executeResolvedSupply at executed
    obtain ⟨reached, atWriteback, funded, executed⟩ := metered_succeeded executed
    obtain ⟨final, _, staged, done⟩ := metered_succeeded executed
    rw [run_pure] at done
    cases done
    obtain ⟨readWords, rfl⟩ := boundary_succeeded decoded
    obtain ⟨admittedOk, _⟩ := metered_admission_success admission authorizationAgrees pauseAgrees flashAgrees
    have accountOk := open_account_tracking_reads_projects accountRead
    obtain ⟨_, sameId, positions⟩ := isolation_resolution_uses_opened_account isolated
    obtain ⟨ordered, idFits⟩ := opened_admitted_account_properties accountOk
    have codec := sdk_resolved_deposits_round_trip canonical
      (ControllerSupplySdk.sdk_admission_uses_aggregation admittedOk) isolated
    obtain ⟨measured, matched, encodedPool⟩ := funded_pool_credits_measured_receipts funded codec
    have typed : finalizeSupply controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (.vector ((reached.pool.legs.map fun leg => leg.result.1).map PoolSupplyHost.mutationVal)) =
        .ok final := by
      have projected := (finalize_supply_tracking_reads_projects staged).1
      rw [encodedPool] at projected
      simpa only [List.map_map, Function.comp_def] using projected
    have effects := finalized_supply_has_writeback_effects (positions.symm ▸ ordered)
      (measured_supply_reads_old_positions measured) typed
    have fits : plan.writeback.accountId.val < 2 ^ 32 := sameId.symm ▸ idFits
    have exactReturn := Except.ok.inj ((ControllerSupplySdk.encode_nft_account_inline
      final.objects plan.writeback.accountId fits).symm.trans (boundary_succeeded encoded).1)
    obtain ⟨rfl, rfl⟩ := Prod.mk.inj exactReturn
    exact ⟨args, request, rows, admitted, id, account, opened, ready, final, plan, deposits, reached,
      cache, afterOpen, atFunding, atWriteback, readWords, admittedOk, accountOk, isolated, funded,
      sameId, measured, matched, effects, by rw [sameId], rfl⟩

/-- On success, the SDK publishes the nonce installed by caller
authorization. The oracle and token authorization frames are sufficient
for the modeled balance reads and measured transfer batch. -/
theorem accepted_sdk_public_preserves_authorized_nonce
    (slot : Storage.Slot Unit AuthNonce.Key)
    {readPause readFlash : GuestLedger.State → Metered Bool}
    (ran : transactSdkPublicMetered controller pool env tokenAt authorize meteredAuthorize nftAt call
      readPause readFlash before wire meter = (.ok word, after, charged))
    (authorizationAgrees : AuthorizationAgrees meteredAuthorize authorize)
    (pauseAgrees : FlagReadAgrees readPause (fun state => sessionFlag controller state .instance "Paused"))
    (flashAgrees : FlagReadAgrees readFlash (fun state => sessionFlag controller state .temporary "FlashLoanOngoing"))
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id)
    (pricesFrame : ControllerSupplyMarkets.PricesPreserveNonce slot call)
    (authFrame : PoolSupplyHost.AuthorizationPreservesPresentNonce authorize) :
    ∃ (args : ControllerSupplySdk.SupplyArgs) (authorized : GuestLedger.State) (afterPause afterAuth : Budget.Meter),
      ControllerSupplySdk.decodeSupplyArgs before.objects wire = .ok args ∧
      (readPause before).run meter = (.ok false, afterPause) ∧
      (meteredAuthorize (pushSupplyFrame before (args.invocation controller)) args.caller).run afterPause =
        (.ok authorized, afterAuth) ∧
      ∀ nonce, PoolSupplyHost.signedNonceAt authorized slot = some nonce →
        PoolSupplyHost.signedNonceAt after slot = some nonce := by
  obtain ⟨args, _, _, authorized, ready, final, plan, deposits, reached, objects, id, account, opened, cache,
    afterPause, afterAuth, _, _, _, decoded, _, paused, signed, _, accountOk, isolated, funded,
    measured, _, finalized, _, _, _, _, committed⟩ :=
    accepted_sdk_public_uses_measured_receipts ran authorizationAgrees pauseAgrees flashAgrees canonical
  obtain ⟨priced, loader⟩ := isolation_and_prices_preserve_nonce slot pricesFrame isolated
  have openedFrame := opened_supply_account_preserves_nonce accountOk slot
  have poolFrame := pool_call_preserves_nonce (funded_call_uses_measured_receipts funded).2 slot
  have finalFrame := finalized_supply_preserves_nonce slot loader finalized
  refine ⟨args, authorized, afterPause, afterAuth, decoded, paused, signed, ?_⟩
  intro nonce present
  rw [committed, PoolSupplyHost.signed_nonce_after_pop]
  change PoolSupplyHost.signedNonceAt final slot = some nonce
  rw [finalFrame, poolFrame]
  exact measured_supply_preserves_present_nonce measured authFrame (priced.trans (openedFrame.trans present))

open NativeStorageProtocol28.NativeStorageHas in
private def supplyStorageEffects (pool : NativePoolSupplyAccounting.Context) : StorageAdmission.Effects :=
  StorageClone.ledgerKeyEffects pool.costs pool.depth
    (pool.storageEffects.withContractComparison pool.costs pool.depth pool.compareRemaining)

open NativeStorageProtocol28.NativeStorageHas in
/-- Metered ledger admission, the initial storage snapshot, and the remaining
Host setup run in sequence before the SDK receives its entry meter. -/
def prepareSdkSupplyStorage (pool : NativePoolSupplyAccounting.Context)
    (minimumTtl : U32) (readOnly readWrite : List Code.stellar_xdr.generated.ledger_key.LedgerKey)
    (inputs : List StorageAdmission.LedgerInput)
    (setup : StorageAdmission.Admitted → StorageAdmission.Step α) :
    StorageAdmission.Step (StorageAdmission.Admitted × α) :=
  ExceptT.mk fun start =>
    match (StorageAdmission.buildWithMinimumTtl pool.costs
      (supplyStorageEffects pool)
      ⟨pool.ledger.time.sequence.toBitVec⟩ minimumTtl readOnly readWrite inputs).run start with
    | (.error failure, reached) => (.error failure, reached)
    | (.ok admitted, afterAdmission) =>
      match (StorageAdmission.cloneInitialSnapshot pool.costs admitted).run afterAdmission with
      | (.error failure, reached) => (.error failure, reached)
      | (.ok snapshot, afterSnapshot) =>
        let (result, reached) := (setup { admitted with ledger := snapshot }).run afterSnapshot
        (result.map fun value => (admitted, value), reached)

open NativeStorageProtocol28.NativeStorageHas in
theorem sdk_supply_storage_preparation_success
    {pool : NativePoolSupplyAccounting.Context}
    (prepared : (prepareSdkSupplyStorage pool minimumTtl readOnly readWrite inputs setup).run start =
      (.ok (admitted, entry), sdkMeter)) :
    ∃ deadline afterAdmission afterSnapshot,
      LedgerContext.checkedLiveUntilLedger pool.ledger.time.sequence.toBitVec minimumTtl.bv = some deadline ∧
      (StorageAdmission.build pool.costs
        (supplyStorageEffects pool)
        ⟨pool.ledger.time.sequence.toBitVec⟩ readOnly readWrite inputs).run start = (.ok admitted, afterAdmission) ∧
      (StorageAdmission.cloneInitialSnapshot pool.costs admitted).run afterAdmission =
        (.ok admitted.ledger, afterSnapshot) ∧
      (setup admitted).run afterSnapshot = (.ok entry, sdkMeter) := by
  unfold prepareSdkSupplyStorage at prepared
  simp only [ExceptT.run, ExceptT.mk] at prepared
  split at prepared
  · cases prepared
  · rename_i admitted' afterAdmission built
    split at prepared
    · cases prepared
    · rename_i snapshot afterSnapshot cloned
      have exactRows := StorageAdmission.clone_initial_snapshot_preserves_rows cloned
      subst snapshot
      cases finished : (setup admitted').run afterSnapshot with
      | mk status reached =>
        change setup admitted' afterSnapshot = (status, reached) at finished
        rw [finished] at prepared
        cases status with
        | error error => cases prepared
        | ok value =>
          cases prepared
          obtain ⟨⟨deadline, checked⟩, rows⟩ := StorageAdmission.build_with_minimum_ttl_success built
          exact ⟨deadline, afterAdmission, afterSnapshot, checked, rows, cloned, finished⟩

structure SdkSupplyEntry where
  wire : List GuestObjects.Word
  objects : GuestObjects.Table
  authorization : Option (SignedAuthorization.State Unit) := none

def SdkSupplyEntry.initialize (entry : SdkSupplyEntry) (before : GuestLedger.State) : GuestLedger.State :=
  match entry.authorization with
  | none => { before with objects := entry.objects }
  | some signed =>
    { before with
        objects := entry.objects
        signedAuthorization := some signed
        auth := SourceAccountAuth.State.ofGrants signed.source [] }

@[simp] theorem SdkSupplyEntry.initialize_store (entry : SdkSupplyEntry) (before : GuestLedger.State) :
    (entry.initialize before).store = before.store := by
  unfold SdkSupplyEntry.initialize
  split <;> rfl

@[simp] theorem SdkSupplyEntry.initialize_objects (entry : SdkSupplyEntry) (before : GuestLedger.State) :
    (entry.initialize before).objects = entry.objects := by
  unfold SdkSupplyEntry.initialize
  split <;> rfl

open NativeStorageProtocol28.NativeStorageHas in
private def supplyHostError : Trap → Code.host.error.HostError
  | .hostError kind code => ⟨kind, code⟩
  | _ => ⟨2, 7⟩

def supplyFunctionName : ByteArray := "supply".toUTF8

/-- The state reached after native SCVal conversion and frame creation.
Object identifiers refer to the global Host table at this boundary. -/
structure NativeSupplyArguments where
  words : List GuestObjects.Word
  absolute : GuestObjects.Table

def SdkSupplyEntry.decodeArguments (entry : SdkSupplyEntry) : Except Trap (List RuntimeVal) :=
  entry.wire.mapM (GuestInt256.decode entry.objects)

open NativeStorageProtocol28.NativeStorageHas in
private def marshalSupplyArguments (schedule : Budget.Schedule) (captured : NativeSupplyArguments) :
    StorageAdmission.Step SdkSupplyEntry :=
  ExceptT.mk fun meter =>
    let (result, reached) := NativeDispatchArguments.prepareSdkArguments schedule
      captured.absolute captured.words meter
    (result.mapError supplyHostError |>.map fun (wire, objects) => ⟨wire, objects, none⟩, reached)

open NativeStorageProtocol28.NativeStorageHas in
private def checkedSupplyArguments (args : List RuntimeVal) (entry : SdkSupplyEntry) :
    StorageAdmission.Step Unit :=
  if entry.decodeArguments = .ok args then pure () else throw ⟨2, 7⟩

open NativeStorageProtocol28.NativeStorageHas in
private def chargeSupplyVmEntry (schedule : Budget.Schedule) : StorageAdmission.Step Unit :=
  ExceptT.mk fun start =>
    let (result, reached) := NativeDispatchArguments.chargeVmEntry schedule start
    (result.mapError supplyHostError, reached)

open NativeStorageProtocol28.NativeStorageHas in
/-- Start at a reached native frame, charge argument marshalling, and enter
the SDK with the relative words and their typed table. The value check
certifies that the projected global words still represent the XDR args. -/
def supplyDispatch (schedule : Budget.Schedule)
    (native : InvokeContractXdr.Invocation → StorageAdmission.Step NativeSupplyArguments)
    (enterSdk : StorageAdmission.Step Unit) (controller : BitVec 256)
    (invocation : InvokeContractXdr.Invocation) : StorageAdmission.Step SdkSupplyEntry :=
  if invocation.contract = controller ∧ invocation.functionName.data = supplyFunctionName.data then do
    let captured ← native invocation
    let .ok args := invocation.arguments | throw ⟨8, 8⟩
    let entry ← marshalSupplyArguments schedule captured
    checkedSupplyArguments args entry
    chargeSupplyVmEntry schedule
    enterSdk
    return entry
  else
    throw ⟨2, 6⟩

open NativeStorageProtocol28.NativeStorageHas in
theorem supply_dispatch_uses_invocation_arguments
    (ran : (supplyDispatch schedule native enterSdk controller invocation).run start = (.ok entry, reached)) :
    invocation.contract = controller ∧ invocation.functionName = supplyFunctionName ∧
      ∃ args, invocation.arguments = .ok args ∧ entry.decodeArguments = .ok args := by
  unfold supplyDispatch at ran
  split at ran
  · rename_i selected
    have symbolEq := congrArg ByteArray.mk selected.2
    obtain ⟨_, _, _, ran⟩ := StorageAdmission.bind_success ran
    split at ran
    · rename_i args arguments
      obtain ⟨bare, _, _, ran⟩ := StorageAdmission.bind_success ran
      obtain ⟨_, _, checked, ran⟩ := StorageAdmission.bind_success ran
      obtain ⟨_, _, _, ran⟩ := StorageAdmission.bind_success ran
      obtain ⟨_, _, _, ran⟩ := StorageAdmission.bind_success ran
      cases ran
      refine ⟨selected.1, symbolEq, args, arguments, ?_⟩
      unfold checkedSupplyArguments at checked
      split at checked
      · assumption
      · cases checked
    · cases ran
  · cases ran

open NativeStorageProtocol28.NativeStorageHas in
structure SupplyHostSetup extends
    HostSetup.Effects (ScValDecode.Parsed SignedAuthorization.Grant) InvokeContractXdr.Invocation
      Unit NativeSupplyArguments where
  enterSdk : StorageAdmission.Step Unit

open NativeStorageProtocol28.NativeStorageHas in
/-- Use the decoded invocation arguments to construct the global Host
words. The prefix enters the HostFunction frame and resolves the symbol,
and the continuation enters the contract frame with those words. -/
def SupplyHostSetup.withConvertedArguments (base : SupplyHostSetup)
    (schedule : Budget.Schedule) (conversion : NativeScValConversion.Effects) (depth : Nat)
    (startDispatch : InvokeContractXdr.Invocation → StorageAdmission.Step GuestObjects.Table)
    (enterFrame : InvokeContractXdr.Invocation → NativeSupplyArguments → StorageAdmission.Step Unit) :
    SupplyHostSetup :=
  { base with dispatch := fun _ invocation => do
      let global ← startDispatch invocation
      let .ok args := invocation.arguments | throw ⟨8, 8⟩
      let captured ← ExceptT.mk fun meter =>
        let (result, objects, charged) := (NativeScValConversion.convertArguments schedule conversion depth
          args).run (global, meter)
        ((result.mapError supplyHostError).map (fun words => NativeSupplyArguments.mk words objects), charged)
      enterFrame invocation captured
      return captured }

open NativeStorageProtocol28.NativeStorageHas in
def supplySourceAccount (source : Code.stellar_xdr.generated.account_id.AccountId) : SourceAccountAuth.Account :=
  BitVec.ofNat 256 (Int256Codec.bigEndianNat ⟨(MapLookup.publicKeyBytes source).toArray.map UInt8.ofNat⟩)

open NativeStorageProtocol28.NativeStorageHas in
/-- Start a fresh authorization manager from the submitted entries. The
nonce store comes from the invocation savepoint, while trackers and
verification bits are rebuilt for this invocation. -/
def installSupplyAuthorization (source : Code.stellar_xdr.generated.account_id.AccountId)
    (parsed : List (ScValDecode.Parsed SignedAuthorization.Grant)) (nonces : AuthNonce.State) :
    Except Code.host.error.HostError (SignedAuthorization.State Unit) := do
  let grants ← (parsed.mapM id).mapError fun _ => ⟨8, 8⟩
  (SignedAuthorization.State.ofGrants (supplySourceAccount source) grants nonces ()).mapError supplyHostError

open NativeStorageProtocol28.NativeStorageHas in
theorem installed_supply_authorization_uses_savepoint
    (installed : installSupplyAuthorization source parsed nonces = .ok signed) :
    signed.source = supplySourceAccount source ∧ signed.nonces = nonces ∧ signed.frames = [] := by
  unfold installSupplyAuthorization at installed
  obtain ⟨grants, _, installed⟩ := PoolSupplyHost.exceptSucceeded installed
  cases built : SignedAuthorization.State.ofGrants (supplySourceAccount source) grants nonces () with
  | error error => simp [built, Except.mapError] at installed
  | ok state =>
    have same : state = signed := by simpa [built, Except.mapError] using installed
    subst signed
    unfold SignedAuthorization.State.ofGrants at built
    obtain ⟨_, _, built⟩ := PoolSupplyHost.exceptSucceeded built
    cases built
    exact ⟨rfl, rfl, rfl⟩

open NativeStorageProtocol28.NativeStorageHas in
def sdkSupplyHostEffects (schedule : Budget.Schedule) (setup : SupplyHostSetup) (controller : BitVec 256)
    (nonces : AuthNonce.State) :
    HostSetup.Effects (ScValDecode.Parsed SignedAuthorization.Grant) InvokeContractXdr.Invocation
      (SignedAuthorization.State Unit) SdkSupplyEntry :=
  { begin := setup.begin
    decodeAuthorization := HostSetup.decodeAuthorizationOr setup.decodeAuthorization
    setSource := setup.setSource
    setLedger := setup.setLedger
    setAuthorization := fun source grants => do
      HostSetup.chargeAuthorizationTrackerCapacity schedule grants.length
      setup.setAuthorization source grants
      ExceptT.mk fun meter => (installSupplyAuthorization source grants nonces, meter)
    setPrng := setup.setPrng
    dispatch := fun signed invocation => do
      let entry ← supplyDispatch schedule (setup.dispatch ()) setup.enterSdk controller invocation
      return { entry with authorization := some signed } }

open NativeStorageProtocol28.NativeStorageHas in
private def sdkSupplyAuthContext (controller : GuestLedger.Context) (admitted : StorageAdmission.Admitted) :
    GuestLedger.Context :=
  { controller with signedAuthorization := controller.signedAuthorization.map fun config =>
    { config with nonceContext := NativeSupplyNonce.projectNonceContext admitted config.nonceContext } }

open NativeStorageProtocol28.NativeStorageHas in
def sdkSupplyAuthorize (controller : GuestLedger.Context) (admitted : StorageAdmission.Admitted) :
    StellarAsset.Authorize :=
  authorizeSdkClassic (sdkSupplyAuthContext controller admitted)

open NativeStorageProtocol28.NativeStorageHas in
def runSupplyNonce (pool : NativePoolSupplyAccounting.Context) (minimumTemporaryTtl : U32)
    (key : AuthNonce.Key) (expiration : UInt32) (start : Budget.Meter) : StorageMutation.MutationReceipt :=
  let clock : NativeSupplyNonceRuntime.Clock :=
    ⟨⟨pool.ledger.time.sequence.toBitVec⟩, pool.maxEntryTtl, minimumTemporaryTtl⟩
  NativeSupplyNonceRuntime.consume pool.costs pool.depth pool.compareRemaining clock
    pool.admission.footprint pool.admission.ledger key ⟨expiration.toBitVec⟩ start

open NativeStorageProtocol28.NativeStorageHas in
def writeMeteredSupplyNonce (pool : NativePoolSupplyAccounting.Context) (minimumTemporaryTtl : U32)
    (key : AuthNonce.Key) (expiration : UInt32) : Metered StorageMutation.LedgerRows :=
  ExceptT.mk fun start =>
    let receipt := runSupplyNonce pool minimumTemporaryTtl key expiration start
    (receipt.result.map (fun _ => receipt.rows) |>.mapError
      (fun error => .boundary (NativeSupplyStorage.nativePresenceTrap error)), receipt.meter)

open NativeStorageProtocol28.NativeStorageHas in
theorem metered_supply_nonce_receipt
    (paid : (writeMeteredSupplyNonce pool minimumTemporaryTtl key expiration).run start = (.ok rows, reached)) :
    let receipt := runSupplyNonce pool minimumTemporaryTtl key expiration start
    receipt.result = .ok () ∧ receipt.rows = rows ∧ receipt.meter = reached := by
  dsimp only
  cases result : (runSupplyNonce pool minimumTemporaryTtl key expiration start).result with
  | error failure =>
    simp [writeMeteredSupplyNonce, ExceptT.run, ExceptT.mk, result, Except.map, Except.mapError] at paid
    cases paid
  | ok success =>
    cases success
    simp [writeMeteredSupplyNonce, ExceptT.run, ExceptT.mk, result, Except.map, Except.mapError] at paid
    exact ⟨rfl, Except.ok.inj (congrArg Prod.fst paid), congrArg Prod.snd paid⟩

open NativeStorageProtocol28.NativeStorageHas in
/-- Publish the slot from the reached native rows. The comparison certifies
the typed view consumed by the rest of Supply. A projection mismatch
invalidates this execution of the model. -/
def publishSupplyNonce (admission : StorageAdmission.Admitted) (rows : StorageMutation.LedgerRows)
    (slot : Storage.Slot Unit AuthNonce.Key) (state : GuestLedger.State) : Except Trap GuestLedger.State := do
  let some signed := state.signedAuthorization | throw SignedAuthorization.internalError
  let observed := NativeSupplyNonce.projectNonceState { admission with ledger := rows } slot
  if observed = signed.nonces slot then
    return { state with
      signedAuthorization := some { signed with nonces := Storage.updateSlot signed.nonces slot observed } }
  else throw SignedAuthorization.internalError

open NativeStorageProtocol28.NativeStorageHas in
theorem publish_supply_nonce_agrees {admission : StorageAdmission.Admitted}
    (ran : publishSupplyNonce admission rows slot state = .ok after) :
    after = state ∧ ∃ signed, after.signedAuthorization = some signed ∧
      signed.nonces slot = NativeSupplyNonce.projectNonceState { admission with ledger := rows } slot := by
  unfold publishSupplyNonce at ran
  split at ran
  · rename_i signed source
    dsimp only at ran
    split at ran
    · rename_i coherent
      have unchanged : Storage.updateSlot signed.nonces slot
          (NativeSupplyNonce.projectNonceState { admission with ledger := rows } slot) = signed.nonces := by
        funext other
        by_cases same : other = slot
        · subst other
          simp [coherent]
        · simp [Storage.updateSlot, same]
      simp only [Pure.pure, Except.pure, Except.ok.injEq, unchanged] at ran
      subst after
      refine ⟨?_, signed, ?_, coherent.symm⟩
      · cases state
        simp_all
      · rfl
    · cases ran
  · cases ran

open NativeStorageProtocol28.NativeStorageHas in
theorem publish_supply_nonce_of_agreement {admission : StorageAdmission.Admitted}
    (authorization : state.signedAuthorization = some signed)
    (coherent : NativeSupplyNonce.projectNonceState { admission with ledger := rows } slot = signed.nonces slot) :
    publishSupplyNonce admission rows slot state = .ok state := by
  have ran : ∃ after, publishSupplyNonce admission rows slot state = .ok after := by
    simp [publishSupplyNonce, authorization, coherent, Pure.pure, Except.pure]
  obtain ⟨after, ran⟩ := ran
  rw [(publish_supply_nonce_agrees ran).1] at ran
  exact ran

private def completeMeteredAuthorization (pool : NativePoolSupplyAccounting.Context)
    (minimumTemporaryTtl : U32) (config : SignedAuthorization.Context)
    (decision : SignedAuthorization.Decision GuestLedger.State) : Metered GuestLedger.State :=
  match decision with
  | .ready _ => boundary (finishSdkClassicAuthorization config decision)
  | .consume _ _ _ key expiration => do
    let rows ← writeMeteredSupplyNonce pool minimumTemporaryTtl key expiration
    let typed ← boundary (finishSdkClassicAuthorization config decision)
    boundary (publishSupplyNonce pool.admission rows (config.nonceContext.slot .temporary key) typed)

/-- When a new address credential authenticates, publish its selected nonce
from the native storage receipt and pass on the reached SDK meter. -/
def sdkSupplyAuthorizeMetered (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (minimumTemporaryTtl : U32)
    (state : GuestLedger.State) (caller : StellarAsset.Address) : Metered GuestLedger.State := do
  let (config, decision) ← boundary (sdkClassicAuthorizationDecision
    (sdkSupplyAuthContext controller pool.admission) state caller)
  completeMeteredAuthorization pool minimumTemporaryTtl config decision

private def authenticateSdkClassicMetered (costs : Budget.Schedule)
    (load : GuestLedger.State → SacClassic.AccountId → MeteredClassicAuth.Step (Option SacClassic.Account))
    (pending : SignedAuthorization.State GuestLedger.State) (request : SignedAuthorization.Check) :
    MeteredClassicAuth.Step (SignedAuthorization.State GuestLedger.State) := do
  let .account signer := request.address | throw SignedAuthorization.invalidAction
  MeteredClassicAuth.check costs (load pending.effects) signer request.payload request.signature
  return pending

private theorem metered_classic_check_refines
    (accounts : ∀ state signer account start reached,
      (load state signer).run start = (.ok account, reached) →
        SacClassic.findAccount (StellarAsset.classicContext ctx) state.classic signer = .ok account)
    (ran : (authenticateSdkClassicMetered costs load pending request).run start = (.ok checked, reached)) :
    authenticateSdkClassic ctx pending request = .ok checked := by
  unfold authenticateSdkClassicMetered authenticateSdkClassic at *
  cases address : request.address with
  | contract id =>
    simp only [address] at ran
    change (Except.error SignedAuthorization.invalidAction, start) = _ at ran
    cases ran
  | account id =>
    rcases tested : (MeteredClassicAuth.check costs (load pending.effects) id
      request.payload request.signature).run start with ⟨answer, charged⟩
    change (MeteredClassicAuth.check costs (load pending.effects) id
      request.payload request.signature) start = _ at tested
    cases answer with
    | error failure =>
      simp [address, Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk,
        StateT.bind, StateT.pure, Pure.pure, tested] at ran
      cases ran
    | ok done =>
      cases done
      have accepted := MeteredClassicAuth.check_success_refines (accounts pending.effects id) tested
      simp [address, Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk,
        StateT.bind, Pure.pure, tested] at ran
      obtain ⟨rfl, _⟩ := ran
      simp [accepted, Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- Verify the selected classic credential at the live SDK meter before
touching its nonce. The account read supplies the reached enforcing result. -/
def sdkSupplyAuthorizeWithClassicMeter (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (minimumTemporaryTtl : U32)
    (load : GuestLedger.State → SacClassic.AccountId → MeteredClassicAuth.Step (Option SacClassic.Account))
    (state : GuestLedger.State) (caller : StellarAsset.Address) : Metered GuestLedger.State := do
  let some config := (sdkSupplyAuthContext controller pool.admission).signedAuthorization
    | throw (.boundary SignedAuthorization.internalError)
  let some signed := state.signedAuthorization | throw (.boundary SignedAuthorization.internalError)
  let operation := MeteredClassicAuth.beforeNonce config
    (authenticateSdkClassicMetered pool.costs load) (signed.withEffects state)
    (sdkClassicAuthAddress caller) .current (MeteredClassicAuth.meterPayload pool.costs config)
  let decision ← ExceptT.mk fun start =>
    let (result, reached) := operation.run start
    (result.mapError SupplyError.boundary, reached)
  completeMeteredAuthorization pool minimumTemporaryTtl config decision

/-- The native classic checker selects the same credential as the accounting
model and reaches the nonce operation with the signature charges applied. -/
theorem sdk_supply_metered_classic_refines
    (accounts : ∀ state signer account start reached,
      (load state signer).run start = (.ok account, reached) →
        SacClassic.findAccount (StellarAsset.classicContext (sdkSupplyAuthContext controller pool.admission))
          state.classic signer = .ok account)
    (ran : (sdkSupplyAuthorizeWithClassicMeter controller pool minimumTemporaryTtl load state caller).run start =
      (.ok authorized, reached)) :
    ∃ config signed decision beforeNonce,
      state.signedAuthorization = some signed ∧
      (MeteredClassicAuth.beforeNonce config (authenticateSdkClassicMetered pool.costs load)
        (signed.withEffects state) (sdkClassicAuthAddress caller) .current
        (MeteredClassicAuth.meterPayload pool.costs config)).run start =
          (.ok decision, beforeNonce) ∧
      sdkClassicAuthorizationDecision (sdkSupplyAuthContext controller pool.admission) state caller =
        .ok (config, decision) ∧
      (completeMeteredAuthorization pool minimumTemporaryTtl config decision).run beforeNonce =
        (.ok authorized, reached) := by
  unfold sdkSupplyAuthorizeWithClassicMeter at ran
  split at ran
  · rename_i config configured
    split at ran
    · rename_i signed installed
      rw [run_bind] at ran
      rcases checked : (MeteredClassicAuth.beforeNonce config (authenticateSdkClassicMetered pool.costs load)
          (signed.withEffects state) (sdkClassicAuthAddress caller) .current
          (MeteredClassicAuth.meterPayload pool.costs config)).run start with ⟨result, charged⟩
      change MeteredClassicAuth.beforeNonce config (authenticateSdkClassicMetered pool.costs load)
        (signed.withEffects state) (sdkClassicAuthAddress caller) .current
        (MeteredClassicAuth.meterPayload pool.costs config) start = _ at checked
      simp only [ExceptT.run, ExceptT.mk, checked, Except.mapError] at ran
      cases result with
      | error failure => cases ran
      | ok decision =>
        have modeled := MeteredClassicAuth.before_nonce_success_refines
          (fun _ _ _ _ _ accepted => metered_classic_check_refines accounts accepted) checked
        exact ⟨config, signed, decision, charged, installed, checked,
          by simp [sdkClassicAuthorizationDecision, configured, installed, modeled,
            Bind.bind, Except.bind, Pure.pure, Except.pure], ran⟩
    · cases ran
  · cases ran

open NativeStorageProtocol28.NativeStorageHas in
theorem sdk_supply_nonce_failure_stops_authorization
    {pool : NativePoolSupplyAccounting.Context} {failure : SupplyError}
    (selected : sdkClassicAuthorizationDecision (sdkSupplyAuthContext controller pool.admission) state caller =
      .ok (config, .consume authenticated index tracker key expiration))
    (rejected : (writeMeteredSupplyNonce pool minimumTemporaryTtl key expiration).run start = (.error failure, reached)) :
    (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl state caller).run start =
      (.error failure, reached) := by
  simp [sdkSupplyAuthorizeMetered, run_bind, run_boundary, Except.mapError, selected, completeMeteredAuthorization, rejected]

open NativeStorageProtocol28.NativeStorageHas in
/-- The nonce used by later Supply stages comes from the write at the
reached authorization budget and keeps that write's TTL. -/
theorem sdk_supply_authorized_nonce_matches_receipt
    {pool : NativePoolSupplyAccounting.Context}
    (selected : sdkClassicAuthorizationDecision (sdkSupplyAuthContext controller pool.admission) state caller =
      .ok (config, .consume authenticated index tracker key expiration))
    (accepted : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl state caller).run start =
      (.ok after, reached)) :
    let receipt := runSupplyNonce pool minimumTemporaryTtl key expiration start
    receipt.result = .ok () ∧ receipt.meter = reached ∧
      PoolSupplyHost.signedNonceAt after (config.nonceContext.slot .temporary key) =
        some ⟨(), some (max expiration config.nonceContext.temporaryMinLiveUntil)⟩ ∧
      ∃ signed, after.signedAuthorization = some signed ∧
        signed.nonces (config.nonceContext.slot .temporary key) =
          NativeSupplyNonce.projectNonceState { pool.admission with ledger := receipt.rows }
            (config.nonceContext.slot .temporary key) := by
  dsimp only
  simp only [sdkSupplyAuthorizeMetered, run_bind, run_boundary, Except.mapError, selected,
    completeMeteredAuthorization] at accepted
  rcases paid : (writeMeteredSupplyNonce pool minimumTemporaryTtl key expiration).run start with ⟨outcome, charged⟩
  rw [paid] at accepted
  cases outcome with
  | error failure => cases accepted
  | ok rows =>
    have ⟨written, exactRows, exactMeter⟩ := metered_supply_nonce_receipt paid
    cases typed : finishSdkClassicAuthorization config (.consume authenticated index tracker key expiration) with
    | error failure =>
      simp [typed] at accepted
      cases accepted
    | ok typedState =>
      cases published : publishSupplyNonce pool.admission rows (config.nonceContext.slot .temporary key) typedState with
      | error failure =>
        simp [typed, published] at accepted
        cases accepted
      | ok next =>
        simp [typed, published] at accepted
        obtain ⟨rfl, rfl⟩ := accepted
        obtain ⟨same, signed, authorization, value⟩ := publish_supply_nonce_agrees published
        have present := finish_sdk_classic_writes_nonce typed
        rw [exactRows]
        exact ⟨written, exactMeter, by rw [same]; exact present, signed, authorization, value⟩


theorem sdk_supply_metered_authorization_agrees (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (minimumTemporaryTtl : U32) :
    AuthorizationAgrees (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl)
      (sdkSupplyAuthorize controller pool.admission) := by
  intro state caller start after charged ran
  unfold sdkSupplyAuthorizeMetered at ran
  obtain ⟨⟨config, decision⟩, _, selected, ran⟩ := metered_succeeded ran
  have selectedOk := (boundary_succeeded selected).1
  have finished : finishSdkClassicAuthorization config decision = .ok after := by
    cases decision with
    | ready state => exact (boundary_succeeded ran).1
    | consume state index tracker key expiration =>
      unfold completeMeteredAuthorization at ran
      obtain ⟨_, _, _, ran⟩ := metered_succeeded ran
      obtain ⟨_, _, typed, published⟩ := metered_succeeded ran
      rw [(publish_supply_nonce_agrees (boundary_succeeded published).1).1]
      exact (boundary_succeeded typed).1
  simp [sdkSupplyAuthorize, authorizeSdkClassic, Bind.bind, Except.bind, selectedOk, finished]

open NativeStorageProtocol28.NativeStorageHas in
/-- Use the decoded admission rows as the Pool's typed initial state.
Unchanged contract frames keep their original guest object provenance. -/
def initializeSdkSupplyLedger (pool : NativePoolSupplyAccounting.Context)
    (entry : SdkSupplyEntry) (before : GuestLedger.State) : GuestLedger.State :=
  { entry.initialize before with
    store := NativePoolSupplyAccounting.withAdmittedPoolFrame pool before.store }

@[simp] theorem initialize_sdk_supply_store (pool : NativePoolSupplyAccounting.Context)
    (entry : SdkSupplyEntry) (before : GuestLedger.State) :
    GuestLedger.commitStorageFrame (initializeSdkSupplyLedger pool entry before).store =
      NativePoolSupplyAccounting.withAdmittedPoolStore pool (GuestLedger.commitStorageFrame before.store) :=
  NativePoolSupplyAccounting.commit_admitted_pool_frame pool before.store

@[simp] theorem initialize_sdk_supply_objects (pool : NativePoolSupplyAccounting.Context)
    (entry : SdkSupplyEntry) (before : GuestLedger.State) :
    (initializeSdkSupplyLedger pool entry before).objects = entry.objects :=
  entry.initialize_objects before

open NativeStorageProtocol28.NativeStorageHas in
/-- A setup failure preserves the entry state. On success the public SDK
uses the admitted maps and the meter that actually reached the call. -/
noncomputable def transactSdkPublicAfterStorageAdmission (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (env : controller_aeneas.aeneas_soroban_shim.Env)
    (tokenAt : TokenRegistry)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (minimumTemporaryTtl : U32) (readPause readFlash : GuestLedger.State → Metered Bool)
    (before : GuestLedger.State)
    (prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)) (meter : Budget.Meter)
    (rootAuthorization : NativePoolSupplyAccounting.Context → GuestLedger.State → StellarAsset.Address →
      Metered GuestLedger.State := fun admitted => sdkSupplyAuthorizeMetered controller admitted minimumTemporaryTtl)
    (ownerGate : Option (NativePoolSupplyAccounting.Context → PoolOwnerGate) := none)
    (controllerStorageCache : Option NativeSupplyStorage.PoolDecodedCache := none)
    (deriveControllerCache : Bool := false) (nftEntry : Option NftEntry := none) :
    Except SupplyError GuestObjects.Word × GuestLedger.State × Budget.Meter :=
  match prepare.run meter with
  | (.error failure, reached) =>
    (.error (.boundary (NativeSupplyStorage.nativePresenceTrap failure)), before, reached)
  | (.ok (admitted, entry), reached) =>
    match transactSdkPublicMetered controller { pool with admission := admitted } env tokenAt (sdkSupplyAuthorize controller admitted)
      (rootAuthorization { pool with admission := admitted })
      nftAt call readPause readFlash (initializeSdkSupplyLedger { pool with admission := admitted } entry before)
        entry.wire reached (ownerGate.map fun gate => gate {pool with admission := admitted})
        controllerStorageCache deriveControllerCache nftEntry with
    | (.error failure, _, charged) => (.error failure, before, charged)
    | accepted => accepted

open NativeStorageProtocol28.NativeStorageHas in
private theorem sdk_supply_success_after_storage_admission
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    (prepared : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (ran : transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start = (.ok word, after, charged)) :
    transactSdkPublicMetered controller pool env tokenAt (sdkSupplyAuthorize controller pool.admission)
      (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl) nftAt call
      readPause readFlash (initializeSdkSupplyLedger pool entry before) entry.wire sdkMeter = (.ok word, after, charged) := by
  simp only [transactSdkPublicAfterStorageAdmission, prepared, Option.map_none] at ran
  rcases observed : transactSdkPublicMetered controller pool env tokenAt (sdkSupplyAuthorize controller pool.admission)
    (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl) nftAt call
    readPause readFlash (initializeSdkSupplyLedger pool entry before) entry.wire sdkMeter with ⟨outcome, state, meter⟩
  rw [observed] at ran
  cases outcome with
  | error _ => cases ran
  | ok _ => cases ran; rfl

open NativeStorageProtocol28.NativeStorageHas in
open NativeStorageProtocol28.NativeStorageHas in
/-- The SDK transaction's successful result observes the root nonce from
the metered write receipt, through the linked Reflector price route,
account resolution, measured funding, and writeback. -/
theorem accepted_sdk_supply_nonce_matches_receipt
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    (prepared : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (ran : transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt
      (SupplyPriceAggregator.linkReflectorPrices info oracleAt provider) minimumTemporaryTtl readPause readFlash before prepare start = (.ok word, after, charged))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (selected : sdkClassicAuthorizationDecision (sdkSupplyAuthContext controller pool.admission)
        (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller =
      .ok (config, .consume authenticated index tracker key expiration))
    (pauseAgrees : FlagReadAgrees readPause (fun state => sessionFlag controller state .instance "Paused"))
    (flashAgrees : FlagReadAgrees readFlash (fun state => sessionFlag controller state .temporary "FlashLoanOngoing"))
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id)
    (providerFrame : SupplyPriceAggregator.PriceRoutePreserves provider
      (fun input output => PoolSupplyHost.signedNonceAt output (config.nonceContext.slot .temporary key) =
        PoolSupplyHost.signedNonceAt input (config.nonceContext.slot .temporary key))) :
    ∃ afterPause afterAuth,
      (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause) ∧
      let receipt := runSupplyNonce pool minimumTemporaryTtl key expiration afterPause
      receipt.result = .ok () ∧ receipt.meter = afterAuth ∧
        (PoolSupplyHost.signedNonceAt after (config.nonceContext.slot .temporary key) =
          NativeSupplyNonce.projectNonceState { pool.admission with ledger := receipt.rows }
            (config.nonceContext.slot .temporary key)) ∧
        (pool.admission.ledger.find? (fun row => NativeSupplyNonce.nonceKeyMatches key row.1) =
          some (NativeSupplyNonce.nativeNonceKey key, none) →
         NativeSupplyStorage.NativeAdmissionLayout pool.admission
           (ScValCompare.compareLedger pool.costs pool.depth pool.compareRemaining) →
         ∃ ttl, NativeSupplyNonceRuntime.nonceTtl
             ⟨⟨pool.ledger.time.sequence.toBitVec⟩, pool.maxEntryTtl, minimumTemporaryTtl⟩
             ⟨expiration.toBitVec⟩ = .ok ttl ∧
           receipt.rows.find? (fun row => NativeSupplyNonce.nonceKeyMatches key row.1) =
             some (NativeSupplyNonce.nativeNonceKey key, some (NativeSupplyNonceRuntime.writeValue key ttl).entry)) := by
  have pricesFrame : ControllerSupplyMarkets.PricesPreserveNonce (config.nonceContext.slot .temporary key)
      (SupplyPriceAggregator.linkReflectorPrices info oracleAt provider) := by
    intro request input reply output prices linked
    exact SupplyPriceAggregator.linked_prices_preserve_nonce (config.nonceContext.slot .temporary key)
      providerFrame request input reply output (Or.inl prices) linked
  obtain ⟨observed, authorized, afterPause, afterAuth, readArgs, paused, auth, kept⟩ :=
    accepted_sdk_public_preserves_authorized_nonce (config.nonceContext.slot .temporary key)
      (sdk_supply_success_after_storage_admission prepared ran)
      (sdk_supply_metered_authorization_agrees controller pool minimumTemporaryTtl)
      pauseAgrees flashAgrees canonical pricesFrame
      (authorize_sdk_classic_preserves_present_nonce (sdkSupplyAuthContext controller pool.admission))
  have same := Except.ok.inj ((by simpa only [initialize_sdk_supply_objects] using readArgs :
    ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok observed).symm.trans decoded)
  subst observed
  obtain ⟨committed, meter, present, signed, authorization, value⟩ :=
    sdk_supply_authorized_nonce_matches_receipt selected auth
  refine ⟨afterPause, afterAuth, paused, committed, meter, ?_, ?_⟩
  have observed : PoolSupplyHost.signedNonceAt authorized (config.nonceContext.slot .temporary key) =
      NativeSupplyNonce.projectNonceState
        { pool.admission with ledger := (runSupplyNonce pool minimumTemporaryTtl key expiration afterPause).rows }
        (config.nonceContext.slot .temporary key) := by
    simpa [PoolSupplyHost.signedNonceAt, authorization] using value
  · exact (kept _ present).trans (present.symm.trans observed)
  · intro fresh layout
    exact NativeSupplyNonceRuntime.successful_nonce_row fresh layout committed

open NativeStorageProtocol28.NativeStorageHas in
theorem sdk_supply_storage_failure_skips_sdk
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    {failure : Code.host.error.HostError}
    (failed : prepare.run start = (.error failure, reached))
    (rootAuthorization : NativePoolSupplyAccounting.Context → GuestLedger.State → StellarAsset.Address →
      Metered GuestLedger.State := fun admitted => sdkSupplyAuthorizeMetered controller admitted minimumTemporaryTtl) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (rootAuthorization := rootAuthorization) =
      (.error (.boundary (NativeSupplyStorage.nativePresenceTrap failure)), before, reached) := by
  simp [transactSdkPublicAfterStorageAdmission, failed]

open NativeStorageProtocol28.NativeStorageHas in
theorem sdk_supply_failure_restores_invocation_entry
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    {ownerGate : Option (NativePoolSupplyAccounting.Context → PoolOwnerGate)}
    {controllerStorageCache : Option NativeSupplyStorage.PoolDecodedCache} {deriveControllerCache : Bool}
    {nftEntry : Option NftEntry}
    (prepared : prepare.run start = (.ok (admitted, entry), reached))
    (failed : transactSdkPublicMetered controller { pool with admission := admitted } env tokenAt (sdkSupplyAuthorize controller admitted)
      (sdkSupplyAuthorizeMetered controller { pool with admission := admitted } minimumTemporaryTtl)
      nftAt call readPause readFlash (initializeSdkSupplyLedger { pool with admission := admitted } entry before)
        entry.wire reached (ownerGate.map fun gate => gate {pool with admission := admitted})
        controllerStorageCache deriveControllerCache nftEntry =
          (.error error, after, charged)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (controllerStorageCache := controllerStorageCache)
      (deriveControllerCache := deriveControllerCache) (nftEntry := nftEntry) = (.error error, before, charged) := by
  simp [transactSdkPublicAfterStorageAdmission, prepared, failed]

open NativeStorageProtocol28.NativeStorageHas in
/-- A reached isolation or Pool rejection in the metered SDK path restores the
invocation savepoint, including the caller nonce and any preceding effects.
The error and meter come from the reached load or batch after the successful
admission and account selection prefix. -/
theorem sdk_supply_pool_or_isolation_failure_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {id : U64}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (denied :
      (isolateAndResolveSupply controller pool call rows id account opened).run afterFlash = (.error error, charged) ∨
      ∃ deposits plan ready cache reached entries fundedState staged after,
        (isolateAndResolveSupply controller pool call rows id account opened).run afterFlash =
          (.ok (deposits, plan, ready, cache), reached) ∧
        fundSacBatch pool.address tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller
          pool.ledger.contractId plan.writeback.positions deposits ready = .ok (entries, fundedState) ∧
        preparePoolCall pool entries fundedState = .ok staged ∧
        (NativePoolSupplyAccounting.runBatch pool staged.values).run (staged.withCache cache, reached) =
          (.error error, after, charged)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start = (.error error, before, charged) := by
  apply sdk_supply_failure_restores_invocation_entry storageReady (after := initializeSdkSupplyLedger pool entry before)
  simp only [transactSdkPublicMetered, runSdkSupplyWithAdmission, admitSdkSupplyMetered, run_bind, run_boundary,
    initialize_sdk_supply_objects, decoded, Except.mapError, unpaused, Bool.false_eq_true, ite_false,
    authorized, noFlash, aggregated, run_pure, accountReady]
  rcases denied with isolated | ⟨_, _, _, _, _, _, _, _, _, resolved, funded, prepared, rejected⟩
  · simp only [isolated, publishPublicResult]
  · have stopped := rejected_pool_batch_stops_execution (controller := controller) (env := env) funded prepared rejected
    simp only [resolved, Option.map_none, stopped, publishPublicResult]

open NativeStorageProtocol28.NativeStorageHas
  ControllerAeneas.Proofs.PositionLimits ControllerAeneas.Proofs.SupplyIsolation in
/-- The SDK transaction and the generated guard reject the same reached
low-decimal market. The invocation savepoint, including signed nonce,
is restored while the meter retains the completed Pool load charges. -/
theorem sdk_supply_low_decimal_agrees_and_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {id : U64}
    {earlier later : List controller_aeneas.types.HubAssetKey}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (typedAccount : decodeLoadedControllerAccount pool.addressId account = .ok typed)
    (adapter : IsolationReadAdapter pool related)
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id)
    (initial : related source (opened, fun _ => none))
    (prepared : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, markets))
    (plan : isolationPlan (heldKeys typed .Deposit) (freshMarkets (heldKeys typed .Deposit) rows) =
      earlier ++ market :: later)
    (covered : ∀ value ∈ markets, IsolationRowsAdmitted pool opened value)
    (prefixRan : ((earlier.map (isolationKeyVal pool)).foldlM (checkIsolationMarket controller pool)
      (opened, fun _ => none)).run afterFlash = (.ok middle, reached))
    (resolved : isolationMarket controller pool (isolationKeyVal pool market) middle.1 = .ok nativeKey)
    (loaded : (NativePoolSupplyAccounting.loadMarket pool nativeKey).run (isolationEffects middle, reached) =
      (.ok observed, afterLoad, charged))
    (low : observed.params.asset_decimals.val < 3) :
    controller_aeneas.risk.validation.require_whole_unit_isolation env source typed rows =
      Result.fail .assertionFailure ∧
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start =
      (.error (.boundary (.hostError 0 109)), before, charged) := by
  obtain ⟨rejects, stopped⟩ := metered_isolation_low_decimal_replays_generated_guard (call := call)
    adapter canonical aggregated accountReady typedAccount prepared plan covered initial prefixRan resolved loaded low
  exact ⟨rejects, sdk_supply_pool_or_isolation_failure_rolls_back
    storageReady decoded unpaused authorized noFlash aggregated accountReady (.inl stopped)⟩

open NativeStorageProtocol28.NativeStorageHas in
/-- A funded Pool call failure restores the public invocation savepoint.
For metered owner lookup, the child rejection retains the initialization,
presence, or value-lookup meter reached before accounting. -/
theorem sdk_supply_funded_pool_failure_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {id : U64}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (resolved : (isolateAndResolveSupply controller pool call rows id account opened).run afterFlash =
      (.ok (deposits, plan, ready, cache), reached))
    (funded : fundSacBatch pool.address tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller
      pool.ledger.contractId plan.writeback.positions deposits ready = .ok (entries, fundedState))
    (failed : (callPool pool entries fundedState cache (ownerGate.map fun gate => gate pool)).run reached =
      (.error error, charged)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) = (.error error, before, charged) := by
  apply sdk_supply_failure_restores_invocation_entry storageReady (after := initializeSdkSupplyLedger pool entry before)
  simp only [transactSdkPublicMetered, runSdkSupplyWithAdmission, admitSdkSupplyMetered, run_bind, run_boundary,
    initialize_sdk_supply_objects, decoded, Except.mapError, unpaused, Bool.false_eq_true, ite_false,
    authorized, noFlash, aggregated, run_pure, accountReady, resolved, executeResolvedSupply,
    fundAndCall, funded, failed, publishPublicResult]

open NativeStorageProtocol28.NativeStorageHas NativePoolSupplyAccounting in
/-- After signed admission, measured funding, owner preparation and all
Pool leg writes, a failed batch event append charge skips return encoding
and Controller writeback. The public savepoint includes the signed nonce. -/
theorem sdk_supply_pool_batch_event_append_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {id : U64}
    {failure : Budget.MeterError}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (resolved : (isolateAndResolveSupply controller pool call rows id account opened).run afterFlash =
      (.ok (deposits, plan, ready, cache), reached))
    (funded : fundSacBatch pool.address tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller
      pool.ledger.contractId plan.writeback.positions deposits ready = .ok (entries, fundedState))
    (prepared : (preparePoolCallMetered pool entries fundedState (ownerGate.map fun gate => gate pool)).run
      reached = (.ok staged, batchMeter))
    (executed : BatchExecution pool [] (staged.withCache cache, batchMeter) staged.values legs written)
    (nonempty : legs.isEmpty = false)
    (denied : NativeSupplyBudget.ContractEventAppendChargeFailure pool.ledger pool.address pool.costs
      written.1.effects written.2 failure charged) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), before, charged) := by
  exact sdk_supply_funded_pool_failure_rolls_back storageReady decoded unpaused authorized noFlash aggregated
    accountReady resolved funded
    (pool_batch_failure_stops_call prepared (batch_event_append_charge_failure_rolls_back executed nonempty denied).1)

open NativeStorageProtocol28.NativeStorageHas NativePoolSupplyAccounting in
/-- A Pool accrual publication failure or a reached accounting rejection
in the funded list returns its exact error at the public SDK boundary.
Rollback discards funding transfers, Pool effects and the signed nonce. -/
theorem sdk_supply_pool_accounting_failure_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {id : U64}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (resolved : (isolateAndResolveSupply controller pool call rows id account opened).run afterFlash =
      (.ok (deposits, plan, ready, cache), reached))
    (funded : fundSacBatch pool.address tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller
      pool.ledger.contractId plan.writeback.positions deposits ready = .ok (entries, fundedState))
    (prepared : preparePoolCall pool entries fundedState = .ok staged)
    (selected : staged.values = earlier ++ value :: later)
    (earlierRan : BatchExecution pool [] (staged.withCache cache, reached) earlier legs middle)
    (poolDecoded : PoolSupplyHost.decodeEntry pool.addressId value = some leg)
    (nonnegative : 0 ≤ leg.action.amount.val ∧ 0 ≤ leg.action.position.scaled_amount.val)
    (loaded : (loadMarket pool leg.action.hub_asset).run middle = (.ok market, renewed))
    (clock : PoolSupplyHost.poolClock (observedEnv (ledgerEnv pool middle.1.effects.accounting.store)
      leg.action.hub_asset market) = .ok now)
    (failed :
      let observed := observedEnv (ledgerEnv pool middle.1.effects.accounting.store) leg.action.hub_asset market
      SupplyAccrualChargeRejection pool observed leg.action.hub_asset renewed error afterFailure ∨
      ((publishSupplyAccrual pool observed leg.action.hub_asset).run renewed = (.ok (), afterFailure) ∧
        SupplyAccountingRejection observed leg error)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start = (.error error, before, afterFailure.2) := by
  have ran : (runBatch pool (earlier ++ value :: later)).run (staged.withCache cache, reached) =
      (.error error, afterFailure) := by
    rcases failed with denied | ⟨published, rejected⟩
    · exact (batch_supply_accrual_append_failure earlierRan poolDecoded nonnegative loaded clock denied).1
    · exact (batch_supply_accounting_rejection_rolls_back earlierRan poolDecoded nonnegative loaded clock
        published rejected).1
  apply sdk_supply_pool_or_isolation_failure_rolls_back
    storageReady decoded unpaused authorized noFlash aggregated accountReady
  exact .inr ⟨deposits, plan, ready, cache, reached, entries, fundedState, staged, _,
    resolved, funded, prepared, selected.symm ▸ ran⟩

open NativeStorageProtocol28.NativeStorageHas in
/-- After signed admission and a successful funded Pool batch, the actual
returned mutations reach the ordered Controller merge. A reached spoke-cap
rejection restores the original invocation state and retains the meter
charged up to the Controller finalizer. -/
theorem sdk_supply_spoke_cap_failure_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {id : U64}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (resolved : (isolateAndResolveSupply controller pool call rows id account opened).run afterFlash =
      (.ok (deposits, plan, ready, cache), reached))
    (funded : (fundAndCall pool tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller
      plan.writeback.positions ready deposits cache).run reached = (.ok result, charged))
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id)
    (exceeded : SupplyBatchCapFailure controller pool.address pool.addressId env
      (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets result.pool.state
      result.entries (result.pool.legs.map fun leg => leg.result.1)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start = (.error (.boundary (.hostError 0 311)), before, charged) := by
  have codec := sdk_resolved_deposits_round_trip canonical aggregated resolved
  obtain ⟨_, receipts, returned⟩ := funded_pool_credits_measured_receipts funded codec
  have length : result.entries.length = (result.pool.legs.map fun leg => leg.result.1).length := by
    simpa only [List.length_map] using List.Forall₂.length_eq receipts
  have rejected := finalize_supply_rejects_spoke_cap length exceeded
  simp only [List.map_map, Function.comp_def] at rejected
  rw [← returned] at rejected
  have stopped := finalize_supply_metered_stage_failure (plan := plan) (meter := charged) rejected
  apply sdk_supply_failure_restores_invocation_entry storageReady (after := initializeSdkSupplyLedger pool entry before)
  simp only [transactSdkPublicMetered, runSdkSupplyWithAdmission, admitSdkSupplyMetered, run_bind, run_boundary,
    initialize_sdk_supply_objects, decoded, Except.mapError, unpaused, Bool.false_eq_true, ite_false,
    authorized, noFlash, aggregated, run_pure, accountReady, resolved, executeResolvedSupply, Option.map_none, funded,
    stopped, publishPublicResult]

open NativeStorageProtocol28.NativeStorageHas in
/-- If any Controller batch event append charge fails after writeback,
the linked invocation publishes no state and retains the reached meter. -/
theorem sdk_supply_controller_event_append_rolls_back
    {failure : Budget.MeterError}
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {id : U64}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (resolved : (isolateAndResolveSupply controller pool call rows id account opened).run afterFlash =
      (.ok (deposits, plan, ready, cache), reached))
    (funded : (fundAndCall pool tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller
      plan.writeback.positions ready deposits cache (ownerGate.map fun gate => gate pool)).run reached =
        (.ok result, afterPool))
    (staged : stageSupplyWriteback controller pool.address pool.addressId env
      (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets result.pool.state
      result.entries result.pool.returned = .ok pending)
    (event : pending.event = some payload)
    (denied : NativeSupplyBudget.ContractEventAppendChargeFailure controller pool.address pool.costs
      (writebackEffects pending.state) afterPool failure charged) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) =
        (.error (.boundary (PoolSupplyHost.budgetError failure)), before, charged) := by
  have stopped := finalize_supply_metered_append_failure (plan := plan) (reached := result) staged event denied
  apply sdk_supply_failure_restores_invocation_entry storageReady (after := initializeSdkSupplyLedger pool entry before)
  simp only [transactSdkPublicMetered, runSdkSupplyWithAdmission, admitSdkSupplyMetered, run_bind, run_boundary,
    initialize_sdk_supply_objects, decoded, Except.mapError, unpaused, Bool.false_eq_true, ite_false,
    authorized, noFlash, aggregated, run_pure, accountReady, resolved, executeResolvedSupply, funded,
    stopped, publishPublicResult]

open NativeStorageProtocol28.NativeStorageHas in
/-- After Pool success, either a Controller storage import failure or a
failure in the subsequent modeled event append restores the SDK invocation
entry and returns the meter of the reached failure. -/
theorem sdk_supply_controller_storage_or_event_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {id : U64}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (accountReady : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (resolved : (isolateAndResolveSupply controller pool call rows id account opened).run afterFlash =
      (.ok (deposits, plan, ready, cache), reached))
    (funded : (fundAndCall pool tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller
      plan.writeback.positions ready deposits cache (ownerGate.map fun gate => gate pool)).run reached =
        (.ok result, afterPool))
    (staged : stageSupplyWriteback controller pool.address pool.addressId env
      (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets result.pool.state
      result.entries result.pool.returned = .ok pending)
    (denied : ControllerStorageOrEventFailure controller pool pending afterPool error charged decodedCache) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (controllerStorageCache := some decodedCache) =
        (.error (.boundary error), before, charged) := by
  have stopped := finalize_supply_storage_or_event_failure (plan := plan) (reached := result) staged denied
  apply sdk_supply_failure_restores_invocation_entry storageReady (after := initializeSdkSupplyLedger pool entry before)
  simp only [transactSdkPublicMetered, runSdkSupplyWithAdmission, admitSdkSupplyMetered, run_bind, run_boundary,
    initialize_sdk_supply_objects, decoded, Except.mapError, unpaused, Bool.false_eq_true, ite_false,
    authorized, noFlash, aggregated, run_pure, accountReady, resolved, executeResolvedSupply, funded,
    stopped, publishPublicResult]

open NativeStorageProtocol28.NativeStorageHas in
/-- A reached failure in account loading, the merge, storage, or event
publication restores the entry savepoint on the SDK path that derives
its decoded cache. The first reached error keeps its meter. -/
theorem sdk_supply_tracked_reads_or_writeback_rolls_back
    {failure : SupplyError} {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    {nftEntry : Option NftEntry}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (failed : (openAccountTrackingReads controller pool nftAt request rows admitted nftEntry).run afterFlash =
      (.error failure, charged) ∨
      ∃ id account opened accountCache afterOpen deposits plan ready poolCache afterIsolation result afterPool,
        (openAccountTrackingReads controller pool nftAt request rows admitted nftEntry).run afterFlash =
          (.ok ((id, account, opened), accountCache), afterOpen) ∧
        (isolateAndResolveSupply controller pool call rows id account opened).run afterOpen =
          (.ok (deposits, plan, ready, poolCache), afterIsolation) ∧
        (fundAndCall pool tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller
          plan.writeback.positions ready deposits poolCache (ownerGate.map fun gate => gate pool)).run afterIsolation =
          (.ok result, afterPool) ∧
        let stage := (stageSupplyTrackingReads controller pool env (GuestLedger.commitStorageFrame ready.store)
          plan result accountCache).run afterPool
        stage = (.error failure, charged) ∨
          ∃ staged decoded afterMerge error, stage = (.ok (staged, decoded), afterMerge) ∧
            ControllerStorageOrEventFailure controller pool staged afterMerge error charged decoded ∧
            failure = .boundary error) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true)
      (nftEntry := nftEntry) =
        (.error failure, before, charged) := by
  apply sdk_supply_failure_restores_invocation_entry storageReady (after := initializeSdkSupplyLedger pool entry before)
  simp only [transactSdkPublicMetered, runSdkSupplyWithAdmission, admitSdkSupplyMetered, run_bind, run_boundary,
    initialize_sdk_supply_objects, decoded, Except.mapError, unpaused, Bool.false_eq_true, ite_false,
    authorized, noFlash, aggregated, run_pure]
  rcases failed with accountFailed | ⟨id, account, opened, accountCache, afterOpen, deposits, plan, ready, poolCache,
    afterIsolation, result, afterPool, accountReady, resolved, funded, writeback⟩
  · simp only [accountFailed, publishPublicResult]
  · have stopped : (finalizeSupplyTrackingReads controller pool env (GuestLedger.commitStorageFrame ready.store)
        plan result accountCache).run afterPool = (.error failure, charged) := by
      simp only [finalizeSupplyTrackingReads, run_bind]
      rcases writeback with mergeFailed | ⟨staged, decoded, afterMerge, error, reached, denied, rfl⟩
      · simp only [mergeFailed]
      · simp only [reached]
        exact tracked_writeback_failure denied
    simp only [accountReady, resolved, executeResolvedSupply, run_bind, funded, Option.getD, stopped, publishPublicResult]

open NativeStorageProtocol28.NativeStorageHas in
/-- A failure entering the configured NFT VM occurs after metadata and
target resolution, before any NFT or portfolio read. -/
theorem sdk_supply_nft_entry_failure_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)} {enter : NftEntry}
    {failure : SupplyError}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (existing : request.accountId ≠ 0#u64)
    (readCharged : ((meterControllerRead controller pool
      (GuestLedger.commitStorageFrame admitted.store) (accountKey "AccountMeta" request.accountId)
      (fun value => if supplyAccountMetaValid value then some 2073600 else none)).run (fun _ => none)).run afterFlash =
        (.ok ((), cache), afterMeta))
    (metadata : readSupplyAccountMeta controller (GuestLedger.commitStorageFrame admitted.store)
      (accountKey "AccountMeta" request.accountId) =
        .ok (some (.map [(.symbol modeField, .u32 mode), (.symbol spokeField, .u32 spoke)]), withMeta))
    (valid : supplyMetaFieldsValid modeField mode spokeField = true)
    (target : resolveNftOwnerTarget controller nftAt withMeta request.accountId = .ok (nft, tokenId))
    (denied : (enter nft).run afterMeta = (.error failure, charged)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true)
      (nftEntry := some enter) = (.error failure, before, charged) := by
  apply sdk_supply_tracked_reads_or_writeback_rolls_back storageReady decoded unpaused authorized noFlash aggregated
  apply Or.inl
  simp only [openAccountTrackingReads, existing, ↓reduceIte, run_bind,
    admitExistingSupplyAccountObservingReads, admitExistingSupplyAccountWith,
    loadExistingSupplyAccountObservingReads, loadExistingSupplyAccountWith, resolveNftOwnerWith]
  simp only [StateT.run] at readCharged
  simp only [StateT.run, Bind.bind, StateT.bind, run_except_bind, readCharged, metadata, valid,
    ↓reduceIte, target, liftControllerRead, run_boundary, Except.mapError, run_pure, enterAndMeterNftOwner,
    denied]

open NativeStorageProtocol28.NativeStorageHas in
/-- A loaded account in a different spoke returns SpokeMismatch and
restores the original ledger and events while retaining the read meter. -/
theorem sdk_supply_tracked_spoke_mismatch_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (existing : request.accountId ≠ 0#u64)
    (loaded : ((loadExistingSupplyAccountObservingReads liftControllerRead (meterControllerRead controller pool)
      (meterNftOwner pool)
      controller nftAt (GuestLedger.commitStorageFrame admitted.store) request.accountId).run
        (fun _ => none)).run afterFlash = (.ok ((account, loadedStore), cache), charged))
    (mismatch : account.spoke ≠ request.spoke) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true) =
        (.error (.boundary (.hostError 0 310)), before, charged) := by
  apply sdk_supply_tracked_reads_or_writeback_rolls_back storageReady decoded unpaused authorized noFlash aggregated
  exact Or.inl (tracked_supply_spoke_mismatch (rows := rows) existing loaded mismatch)

open NativeStorageProtocol28.NativeStorageHas in
/-- Missing account metadata returns AccountNotFound and rolls back
the public SDK entry, retaining the reached read meter. -/
theorem sdk_supply_tracked_missing_meta_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (existing : request.accountId ≠ 0#u64)
    (readable : Storage.enforce controller.storage
      (controller.storage.slot .persistent (accountKey "AccountMeta" request.accountId)) .readOnly = .ok ())
    (absent : Storage.valueAt (GuestLedger.commitStorageFrame admitted.store)
      (controller.storage.slot .persistent (accountKey "AccountMeta" request.accountId)) = none)
    (readCharged : ((meterControllerRead controller pool
      (GuestLedger.commitStorageFrame admitted.store) (accountKey "AccountMeta" request.accountId)
      (fun value => if supplyAccountMetaValid value then some 2073600 else none)).run (fun _ => none)).run
        afterFlash = (.ok ((), cache), charged)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true) =
        (.error (.boundary (.hostError 0 24)), before, charged) := by
  apply sdk_supply_tracked_reads_or_writeback_rolls_back storageReady decoded unpaused authorized noFlash aggregated
  exact Or.inl (tracked_supply_missing_account_meta (rows := rows) existing readable absent readCharged)

open NativeStorageProtocol28.NativeStorageHas in
/-- Budget exhaustion in the selected NFT owner renewal escapes the
SDK entry as Budget/ExceededLimit, restoring the invocation entry state. -/
theorem sdk_supply_tracked_nft_owner_budget_failure_rolls_back
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    (storageReady : prepare.run start = (.ok (pool.admission, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause))
    (authorized : (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
      (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
        afterPause = (.ok admitted, afterAuth))
    (noFlash : (readFlash admitted).run afterAuth = (.ok false, afterFlash))
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env pool.addressId args = .ok (request, rows))
    (existing : request.accountId ≠ 0#u64)
    (readCharged : ((meterControllerRead controller pool
      (GuestLedger.commitStorageFrame admitted.store) (accountKey "AccountMeta" request.accountId)
      (fun value => if supplyAccountMetaValid value then some 2073600 else none)).run (fun _ => none)).run afterFlash =
        (.ok ((), cache), afterMeta))
    (metadata : readSupplyAccountMeta controller (GuestLedger.commitStorageFrame admitted.store)
      (accountKey "AccountMeta" request.accountId) =
        .ok (some (.map [(.symbol modeField, .u32 mode), (.symbol spokeField, .u32 spoke)]), withMeta))
    (valid : supplyMetaFieldsValid modeField mode spokeField = true)
    (target : resolveNftOwnerTarget controller nftAt withMeta request.accountId = .ok (nft, tokenId))
    (ownerRead : NativeControllerStorage.runStorageRead (controllerStorageContext nft pool) withMeta
      (nftOwnerKey tokenId) (fun _ => none) afterMeta = (.ok (some raw, childCache), afterRead))
    (consistent : Storage.valueAt withMeta (nft.storage.slot .persistent (nftOwnerKey tokenId)) = some raw)
    (decodedOwner : StellarAsset.address raw = .ok owner)
    (denied : NativeControllerStorage.runStorageRenewalAt (controllerStorageContext nft pool) withMeta
      (nftOwnerKey tokenId) nftOwnerTtlThreshold nftOwnerTtlWindow childCache afterRead = (.error (.hostError 7 5), charged)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true) =
        (.error (.boundary (.hostError 7 5)), before, charged) := by
  apply sdk_supply_tracked_reads_or_writeback_rolls_back storageReady decoded unpaused authorized noFlash aggregated
  exact Or.inl (tracked_supply_nft_owner_budget_failure (rows := rows) existing readCharged metadata
    valid target ownerRead consistent decodedOwner denied)

open NativeStorageProtocol28.NativeStorageHas in
/-- Authorization failure skips the flash guard, account resolution and
all token and Pool operations, while returning the actual reached meter. -/
theorem sdk_supply_authorization_failure_rolls_back
    {failure : SupplyError} {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    {rootAuthorization : NativePoolSupplyAccounting.Context → GuestLedger.State → StellarAsset.Address →
      Metered GuestLedger.State}
    (prepared : prepare.run start = (.ok (admitted, entry), sdkMeter))
    (decoded : ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args)
    (unpaused : (readPause (initializeSdkSupplyLedger { pool with admission := admitted } entry before)).run
      sdkMeter = (.ok false, afterPause))
    (failed : (rootAuthorization { pool with admission := admitted }
      (pushSupplyFrame (initializeSdkSupplyLedger { pool with admission := admitted } entry before)
        (args.invocation controller)) args.caller).run afterPause = (.error failure, reached)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (rootAuthorization := rootAuthorization) =
        (.error failure, before, reached) := by
  simp only [transactSdkPublicAfterStorageAdmission, prepared, transactSdkPublicMetered, runSdkSupplyWithAdmission,
    admitSdkSupplyMetered, run_bind, run_boundary, initialize_sdk_supply_objects, decoded, Except.mapError,
    unpaused, Bool.false_eq_true, ite_false, failed, publishPublicResult]

open NativeStorageProtocol28.NativeStorageHas in
theorem sdk_supply_snapshot_failure_precedes_setup
    {pool : NativePoolSupplyAccounting.Context}
    {failure : Code.host.error.HostError}
    (built : (StorageAdmission.buildWithMinimumTtl pool.costs
      (supplyStorageEffects pool)
      ⟨pool.ledger.time.sequence.toBitVec⟩ minimumTtl readOnly readWrite inputs).run start = (.ok admitted, afterAdmission))
    (failed : (StorageAdmission.cloneInitialSnapshot pool.costs admitted).run afterAdmission =
      (.error failure, reached)) :
    (prepareSdkSupplyStorage pool minimumTtl readOnly readWrite inputs setup).run start =
      (.error failure, reached) := by
  change StorageAdmission.buildWithMinimumTtl pool.costs
    (supplyStorageEffects pool)
    ⟨pool.ledger.time.sequence.toBitVec⟩ minimumTtl readOnly readWrite inputs start = _ at built
  change StorageAdmission.cloneInitialSnapshot pool.costs admitted afterAdmission = _ at failed
  simp only [prepareSdkSupplyStorage, ExceptT.run, ExceptT.mk, built, failed]

open NativeStorageProtocol28.NativeStorageHas in
/-- The persistent minimum is checked at the reached footprint meter.
An overflow skips ledger admission, snapshot cloning, and public Supply. -/
theorem sdk_supply_minimum_ttl_overflow
    {pool : NativePoolSupplyAccounting.Context}
    (footprintReady : (StorageAdmission.buildFootprint pool.costs
      (supplyStorageEffects pool)
      readOnly readWrite).run start = (.ok footprint, afterFootprint))
    (overflow : LedgerContext.checkedLiveUntilLedger pool.ledger.time.sequence.toBitVec minimumTtl.bv = none) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before (prepareSdkSupplyStorage pool minimumTtl readOnly readWrite inputs setup)
      start = (.error (.boundary (.hostError 2 7)), before, afterFootprint) := by
  have failed := StorageAdmission.build_minimum_ttl_overflow (inputs := inputs) footprintReady
    (ledgerNum := ⟨pool.ledger.time.sequence.toBitVec⟩) (minimumTtl := minimumTtl) overflow
  change StorageAdmission.buildWithMinimumTtl pool.costs
    (supplyStorageEffects pool)
    ⟨pool.ledger.time.sequence.toBitVec⟩ minimumTtl readOnly readWrite inputs start = _ at failed
  have rejected : (prepareSdkSupplyStorage pool minimumTtl readOnly readWrite inputs setup).run start =
      (.error ⟨2, 7⟩, afterFootprint) := by
    simp only [prepareSdkSupplyStorage, ExceptT.run, ExceptT.mk, failed]
  exact sdk_supply_storage_failure_skips_sdk rejected

open NativeStorageProtocol28.NativeStorageHas in
/-- Resource validation feeds its decoded footprint and its reached budget
to enforcing admission. The restored set is available to later Host setup. -/
def prepareSdkSupplyInvocation (controller : BitVec 256) (pool : NativePoolSupplyAccounting.Context)
    (minimumTtl : U32) (encodedResources : ByteArray)
    (remainingXdr : ByteArray → Except Code.host.error.HostError StorageAdmission.ResourceFootprint)
    (restoredIndices : List U32) (inputs : List StorageAdmission.LedgerInput)
    (hostInput : HostSetup.Inputs) (setup : SupplyHostSetup) :
    StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry) :=
  ExceptT.mk fun start =>
    match (StorageAdmission.prepareResources pool.costs
      (supplyStorageEffects pool)
      (ResourceXdr.decodeOr remainingXdr) encodedResources restoredIndices).run start with
    | (.error failure, reached) => (.error failure, reached)
    | (.ok (declared, restored), reached) =>
      (prepareSdkSupplyStorage pool minimumTtl declared.readOnly declared.readWrite inputs
        (fun admitted => HostSetup.prepare pool.costs hostInput
          (sdkSupplyHostEffects pool.costs setup controller (NativeSupplyNonce.projectNonceState admitted))
          HostSetup.decodeInvocation restored admitted.ledger)).run reached

open NativeStorageProtocol28.NativeStorageHas in
theorem sdk_supply_invocation_resources_success
    {pool : NativePoolSupplyAccounting.Context}
    {setup : SupplyHostSetup}
    (prepared : (prepareSdkSupplyInvocation controller pool minimumTtl bytes remainingXdr indices inputs hostInput setup).run start =
      (.ok (admitted, entry), sdkMeter)) :
    ∃ (declared : StorageAdmission.ResourceFootprint) (restored : StorageAdmission.RestoredKeys) (reached : Budget.Meter),
      ResourceXdr.decodeOr remainingXdr bytes = .ok declared ∧
      (StorageAdmission.prepareResources pool.costs
        (supplyStorageEffects pool)
        (ResourceXdr.decodeOr remainingXdr) bytes indices).run start = (.ok (declared, restored), reached) ∧
      (prepareSdkSupplyStorage pool minimumTtl declared.readOnly declared.readWrite inputs
        (fun admitted => HostSetup.prepare pool.costs hostInput
          (sdkSupplyHostEffects pool.costs setup controller (NativeSupplyNonce.projectNonceState admitted))
          HostSetup.decodeInvocation restored admitted.ledger)).run reached =
        (.ok (admitted, entry), sdkMeter) ∧
      ∃ (source : Code.stellar_xdr.generated.account_id.AccountId) (args : List RuntimeVal)
        (grants : List (ScValDecode.Parsed SignedAuthorization.Grant))
        (signed : SignedAuthorization.State Unit) (bare : SdkSupplyEntry),
        List.Forall₂ (fun bytes grant => HostSetup.decodeAuthorizationOr setup.decodeAuthorization bytes = .ok grant)
          hostInput.authorizations grants ∧
        ResourceXdr.decodeSourceAccount hostInput.sourceAccount = .ok source ∧
        InvokeContractXdr.decode hostInput.hostFunction = .ok ⟨controller, supplyFunctionName, .ok args⟩ ∧
        installSupplyAuthorization source grants (NativeSupplyNonce.projectNonceState admitted) = .ok signed ∧
        bare.decodeArguments = .ok args ∧ entry = { bare with authorization := some signed } := by
  simp only [prepareSdkSupplyInvocation, ExceptT.run, ExceptT.mk] at prepared
  split at prepared
  · cases prepared
  · rename_i declared restored reached decoded
    obtain ⟨_, metered, _⟩ := StorageAdmission.prepare_resources_success decoded
    obtain ⟨_, _, _, _, _, _, setupRan⟩ := sdk_supply_storage_preparation_success prepared
    obtain ⟨source, invocation, grants, signed, _, _, _, _, _,
        authDecoded, sourceDecoded, functionDecoded, installed, dispatched⟩ :=
      HostSetup.prepared_dispatch_uses_decoded_inputs setupRan
    simp only [sdkSupplyHostEffects] at installed dispatched
    obtain ⟨_, _, _, installed⟩ := StorageAdmission.bind_success installed
    obtain ⟨_, _, _, installed⟩ := StorageAdmission.bind_success installed
    obtain ⟨bare, _, bareDispatched, finished⟩ := StorageAdmission.bind_success dispatched
    have entrySigned : entry = { bare with authorization := some signed } :=
      (Except.ok.inj (congrArg Prod.fst finished)).symm
    obtain ⟨destination, functionName, args, arguments, encoded⟩ :=
      supply_dispatch_uses_invocation_arguments bareDispatched
    cases invocation
    simp only at destination functionName arguments
    cases destination
    cases functionName
    cases arguments
    have parsed : InvokeContractXdr.decode hostInput.hostFunction =
        .ok ⟨controller, supplyFunctionName, .ok args⟩ := by
      unfold HostSetup.decodeInvocation at functionDecoded
      cases read : InvokeContractXdr.decode hostInput.hostFunction with
      | error error => simp [read, Except.mapError] at functionDecoded
      | ok call => simpa [read, Except.mapError] using functionDecoded
    exact ⟨declared, restored, reached, (StorageAdmission.metered_xdr_success metered).2, decoded, prepared,
      source, args, grants, signed, bare, HostSetup.collected_authorizations_in_order authDecoded, sourceDecoded,
      parsed, congrArg Prod.fst installed, encoded, entrySigned⟩

open NativeStorageProtocol28.NativeStorageHas in
/-- Failure in resource decoding or restored-key construction leaves the
invocation at entry, with the original error payload and reached meter. -/
theorem sdk_supply_resource_failure_skips_sdk
    {pool : NativePoolSupplyAccounting.Context}
    {failure : Code.host.error.HostError}
    (rejected : (StorageAdmission.prepareResources pool.costs
      (supplyStorageEffects pool)
      (ResourceXdr.decodeOr remainingXdr) bytes indices).run start = (.error failure, reached)) :
    transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before (prepareSdkSupplyInvocation controller.contractId pool minimumTtl bytes remainingXdr indices inputs hostInput setup)
      start = (.error (.boundary (NativeSupplyStorage.nativePresenceTrap failure)), before, reached) := by
  apply sdk_supply_storage_failure_skips_sdk
  change StorageAdmission.prepareResources pool.costs
    (supplyStorageEffects pool)
    (ResourceXdr.decodeOr remainingXdr) bytes indices start = _ at rejected
  simp only [prepareSdkSupplyInvocation, ExceptT.run, ExceptT.mk, rejected]

private theorem filter_except_keeps_members {α ε : Type} {test : α → Except ε Bool} {input output : List α}
    (ran : input.filterM test = .ok output) : output ⊆ input := by
  have filterPrefix {xs acc result : List α}
      (done : List.filterAuxM test xs acc = .ok result) :
      ∀ value ∈ result, value ∈ xs ∨ value ∈ acc := by
    induction xs generalizing acc with
    | nil =>
      cases done
      simp
    | cons first later ih =>
      rw [List.filterAuxM] at done
      obtain ⟨keep, _, rest⟩ := PoolSupplyHost.exceptSucceeded done
      intro value member
      rcases ih rest value member with tail | earlier
      · exact Or.inl (List.mem_cons_of_mem _ tail)
      · cases keep
        · exact Or.inr earlier
        · rcases List.mem_cons.mp earlier with rfl | prior
          · exact Or.inl (List.mem_cons_self ..)
          · exact Or.inr prior
  unfold List.filterM at ran
  obtain ⟨reversed, done, returned⟩ := PoolSupplyHost.exceptSucceeded ran
  have same : reversed.reverse = output := Except.ok.inj returned
  intro value member
  rw [← same, List.mem_reverse] at member
  exact (filterPrefix done value member).resolve_right (by simp)

private theorem prepared_isolation_market_origin
    (ready : ControllerSupplyMarkets.prepareSupplyMarkets controller address account rows opened =
      .ok (fresh, markets))
    (present : market ∈ markets) :
    (∃ row ∈ rows, (positionKey address ⟨row.1.hub_id, row.1.asset⟩).value = market) ∨
    (account.positions.map (fun entry => entry.1.value) = [market]) := by
  unfold ControllerSupplyMarkets.prepareSupplyMarkets at ready
  obtain ⟨_, _, ready⟩ := PoolSupplyHost.exceptSucceeded ready
  obtain ⟨picked, filtered, ready⟩ := PoolSupplyHost.exceptSucceeded ready
  obtain ⟨⟨⟩, _, ready⟩ := PoolSupplyHost.exceptSucceeded ready
  cases ready
  have fromFresh (member : market ∈ fresh.map fun row =>
      (positionKey address ⟨row.1.hub_id, row.1.asset⟩).value) :
      ∃ row ∈ rows, (positionKey address ⟨row.1.hub_id, row.1.asset⟩).value = market := by
    obtain ⟨row, member, same⟩ := List.mem_map.mp member
    exact ⟨row, filter_except_keeps_members filtered member, same⟩
  unfold ControllerSupplyMarkets.isolationMarkets
    ControllerAeneas.Proofs.SupplyIsolation.isolationPlan at present
  split at present
  · simp at present
  split at present
  · simp at present
  cases held : account.positions.map (fun entry => entry.1.value) with
  | nil =>
    rw [held] at present
    exact Or.inl (fromFresh present)
  | cons first rest =>
    cases rest with
    | nil =>
      rw [held] at present
      change market ∈ _ ++ [first] at present
      rcases List.mem_append.mp present with freshMember | sole
      · exact Or.inl (fromFresh freshMember)
      · have same := List.mem_singleton.mp sole
        exact Or.inr (by rw [same])
    | cons second rest =>
      rw [held] at present
      exact Or.inl (fromFresh present)

private theorem decoded_position_key_names_contract {pool : NativePoolSupplyAccounting.Context}
    (shaped : SupplyPositionKeyNamesContract value)
    (read : ControllerSupplyMarkets.decodeIsolationKey pool.address pool.addressId value = .ok key) :
    NativePoolSupplyAccounting.MarketAssetIsContract pool key := by
  obtain ⟨asset, hub, rfl⟩ := shaped
  cases found : pool.addressId (.contractAddress asset) with
  | none => simp [ControllerSupplyMarkets.decodeIsolationKey, found, throw] at read
  | some id =>
    by_cases exactAddress : pool.address id = .contractAddress asset
    · simp [ControllerSupplyMarkets.decodeIsolationKey, found, exactAddress, Pure.pure, Except.pure] at read
      cases read
      exact ⟨asset, exactAddress⟩
    · simp [ControllerSupplyMarkets.decodeIsolationKey, found, exactAddress, throw, Bind.bind, Except.bind] at read

private theorem opened_single_supply_position_comes_from_ledger
    {openedId : U64}
    (opened : openAdmittedAccount controller nftAt address request rows admitted = .ok (openedId, account, ready))
    (sole : account.positions.map (fun entry => entry.1.value) = [market]) :
    ∃ value, Storage.valueAt (GuestLedger.commitStorageFrame admitted.store)
      (controller.storage.slot .persistent (supplyPositionsKey request.accountId)) = some (.map [(market, value)]) := by
  unfold openAdmittedAccount at opened
  split at opened
  · obtain ⟨_, _, _, _, _, _, _, empty, _⟩ :=
      ControllerSupplyCreation.created_supply_account_uses_minted_token opened
    rw [empty] at sole
    cases sole
  · obtain ⟨⟨_, _⟩, existing, returned⟩ := PoolSupplyHost.exceptSucceeded opened
    cases returned
    obtain ⟨_, loaded⟩ := existing_supply_admission_uses_loaded_account existing
    have nonempty : account.positions ≠ [] := by
      intro empty
      rw [empty] at sole
      cases sole
    have stored := loaded_supply_positions_come_from_storage loaded nonempty
    cases held : account.positions with
    | nil => exact (nonempty held).elim
    | cons row later =>
      cases later with
      | nil =>
        simp only [held, List.map_cons, List.map_nil, List.cons.injEq, and_true] at sole
        exact ⟨row.2.value, by simpa [held, positionMapValue, sole] using stored⟩
      | cons second later =>
        simp [held] at sole

private theorem sdk_aggregation_keeps_account_id
    (aggregated : ControllerSupplySdk.aggregateSdkSupply env addressId args = .ok (request, rows)) :
    request.accountId = args.accountId := by
  unfold ControllerSupplySdk.aggregateSdkSupply at aggregated
  split at aggregated
  · contradiction
  · obtain ⟨⟨_, _⟩, _, aggregated⟩ := PoolSupplyHost.exceptSucceeded aggregated
    obtain ⟨_, _, returned⟩ := PoolSupplyHost.exceptSucceeded aggregated
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at returned
    rw [← returned.1]

private theorem resolved_sac_asset_is_contract
    (resolved : PoolSupplyHost.resolveSac address tokenAt key = .ok token) :
    ∃ id, address key.asset = .contractAddress id := by
  cases shape : address key.asset <;>
    try (simp [PoolSupplyHost.resolveSac, shape, throw, Bind.bind, Except.bind] at resolved)
  next id => exact ⟨id, rfl⟩

private theorem measured_entries_use_contract_assets
    {pool : NativePoolSupplyAccounting.Context}
    (measured : MeasuredSupplyBatch pool.address tokenAt check caller pool.ledger.contractId
      positions before deposits entries after) :
    ∀ entry ∈ entries, NativePoolSupplyAccounting.MarketAssetIsContract pool entry.action.hub_asset := by
  induction measured with
  | nil => simp
  | cons target _ _ _ market _ _ _ ih =>
    intro entry member
    rcases List.mem_cons.mp member with rfl | later
    · rw [market]
      exact resolved_sac_asset_is_contract target
    · exact ih entry later

private theorem opened_admitted_account_preserves_rows
    {pool : NativePoolSupplyAccounting.Context} {id : U64}
    (ran : openAdmittedAccount controller nftAt pool.address request rows admitted = .ok (id, account, opened))
    (controllerSeparate : pool.ledger.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft →
      pool.ledger.storage.currentContract ≠ nft.storage.currentContract) :
    PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address admitted opened := by
  unfold openAdmittedAccount at ran
  split at ran
  · exact ControllerSupplyCreation.created_account_preserves_pool_rows controllerSeparate nftSeparate ran
  · obtain ⟨⟨_, _⟩, existing, done⟩ := PoolSupplyHost.exceptSucceeded ran
    cases done
    exact existing_supply_admission_preserves_pool_rows existing

private theorem sdk_admitted_deposits_distinct
    (ran : ControllerSupplySdk.admitSdkSupply controller env addressId authorize before args =
      .ok (request, rows, admitted)) : ((supplyDeposits rows).map Deposit.market).Nodup := by
  apply deposits_distinct_of_payments
  have aggregated := ControllerSupplySdk.sdk_admission_uses_aggregation ran
  exact (aggregate_supply_success_exact (ControllerSupplySdk.sdk_aggregation_uses_decoded_payments aggregated).2).2.2.1

open NativeStorageProtocol28.NativeStorageHas in
set_option maxHeartbeats 600000 in
/-- The accepted metered SDK transaction obtains its mint proof from the
stored accounting invariant and the same Params and State rows it loads.
Successful native admission supplies access and exact typed rows from
the submitted entry-store encodings. -/
theorem accepted_sdk_public_mints_from_stored_accounting
    {readPause readFlash : GuestLedger.State → Metered Bool} {tracked : PoolSupplyHost.Key → Prop}
    {base : GuestLedger.StorageContext}
    (decodedFootprint : ResourceXdr.decode bytes =
      .ok (⟨readOnly, readWrite⟩ : StorageAdmission.ResourceFootprint))
    (prepared : (prepareSdkSupplyInvocation controller.contractId pool minimumTtl bytes remainingXdr restoredIndices inputs hostInput setup).run initial =
      (.ok (pool.admission, entry), sdkMeter))
    (ran : transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before
      (prepareSdkSupplyInvocation controller.contractId pool minimumTtl bytes remainingXdr restoredIndices inputs hostInput setup) initial = (.ok word, after, charged))
    (pauseAgrees : FlagReadAgrees readPause (fun state => sessionFlag controller state .instance "Paused"))
    (flashAgrees : FlagReadAgrees readFlash (fun state => sessionFlag controller state .temporary "FlashLoanOngoing"))
    (canonical : ∀ value id, pool.addressId value = some id → value = pool.address id)
    (controllerSeparate : pool.ledger.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft →
      pool.ledger.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows pool.ledger.storage pool.address call)
    (covered : PoolSupplyHost.MarketParamsCovered (PoolSupplyHost.marketAccountingView pool.ledger.storage)
      pool.address tracked (NativePoolSupplyAccounting.withAdmittedPoolStore pool (GuestLedger.commitStorageFrame before.store)))
    (healthy : ∀ market, tracked market →
      PoolSupplyHost.StoredSupplyInvariant (PoolSupplyHost.marketAccountingView pool.ledger.storage)
        pool.info.timestamp pool.address pool.addressId (NativePoolSupplyAccounting.withAdmittedPoolStore pool (GuestLedger.commitStorageFrame before.store)) market)
    (footprint : pool.ledger.storage = NativeSupplyStorage.withAdmittedPoolFootprint
      base pool.admission pool.contract)
    (heldAtEntry : ∀ args, ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args →
      StoredSoleSupplyPositionIsContract controller.storage (GuestLedger.commitStorageFrame before.store)
        args.accountId) :
    ∃ (raw : List RuntimeVal) (source : Code.stellar_xdr.generated.account_id.AccountId)
      (grants : List (ScValDecode.Parsed SignedAuthorization.Grant)) (signed : SignedAuthorization.State Unit)
      (bare : SdkSupplyEntry) (args : ControllerSupplySdk.SupplyArgs) (request : SupplyRequest) (rows : List Payment)
      (afterPause afterAuth : Budget.Meter) (admitted ready final : GuestLedger.State) (plan : ResolvedSupply) (deposits : List Deposit) (reached : FundedCall),
      InvokeContractXdr.decode hostInput.hostFunction = .ok ⟨controller.contractId, supplyFunctionName, .ok raw⟩ ∧
      List.Forall₂ (fun bytes grant => HostSetup.decodeAuthorizationOr setup.decodeAuthorization bytes = .ok grant)
        hostInput.authorizations grants ∧
      ResourceXdr.decodeSourceAccount hostInput.sourceAccount = .ok source ∧
      installSupplyAuthorization source grants (NativeSupplyNonce.projectNonceState pool.admission) = .ok signed ∧
      bare.decodeArguments = .ok raw ∧
      entry = { bare with authorization := some signed } ∧
      ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire = .ok args ∧
      ControllerSupplySdk.admitSdkSupply controller env pool.addressId (sdkSupplyAuthorize controller pool.admission) (initializeSdkSupplyLedger pool entry before) args =
        .ok (request, rows, admitted) ∧
      (readPause (initializeSdkSupplyLedger pool entry before)).run sdkMeter = (.ok false, afterPause) ∧
      (sdkSupplyAuthorizeMetered controller pool minimumTemporaryTtl
        (pushSupplyFrame (initializeSdkSupplyLedger pool entry before) (args.invocation controller)) args.caller).run
          afterPause = (.ok admitted, afterAuth) ∧
      MeasuredSupplyBatch pool.address tokenAt (sdkSupplyAuthorize controller pool.admission) request.caller pool.ledger.contractId
        plan.writeback.positions ready deposits reached.entries reached.funded ∧
      List.Forall₂ (fun entry leg => leg.result.1.actual_amount = entry.action.amount)
        reached.entries reached.pool.legs ∧
      SupplyWritesPoolMints controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (reached.pool.legs.map NativePoolSupplyAccounting.Leg.result) final ∧
      SupplyWritebackEffects controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (reached.pool.legs.map fun leg => leg.result.1) final ∧
      PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address reached.pool.state after ∧
      word = GuestU64.encodeInline plan.writeback.accountId.bv ∧
      after = popSignedFrame {final with auth := final.auth.popFrame} := by
  obtain ⟨declared, restored, reached, decoded, _, storageReady, source, raw, grants, signed, bare,
      authDecoded, sourceDecoded, invocation, installed, encoded, entrySigned⟩ :=
    sdk_supply_invocation_resources_success prepared
  have decodedResources := ResourceXdr.decoded_resources_bypass_projection (remaining := remainingXdr) decodedFootprint
  have canonicalKeys := ResourceXdr.decoded_resources_are_canonical decodedFootprint
  have same := Except.ok.inj (decoded.symm.trans decodedResources)
  subst declared
  obtain ⟨_, _, _, _, built, _, _⟩ := sdk_supply_storage_preparation_success storageReady
  have sdkRan := sdk_supply_success_after_storage_admission prepared ran
  have comparison := NativeSupplyStorage.native_admission_comparison (costs := pool.costs) (depth := pool.depth)
    (remaining := pool.compareRemaining) (effects := pool.storageEffects) canonicalKeys
  obtain ⟨layout, declaredKeys⟩ := NativeSupplyStorage.native_admission_layout_of_build
    (effects := supplyStorageEffects pool) comparison built
  have footprintCanonical := fun probe member => canonicalKeys probe ((declaredKeys probe).1.mp member)
  have ledgerCanonical := fun probe member => canonicalKeys probe ((declaredKeys probe).2.mp member)
  obtain ⟨args, request, rows, admitted, ready, final, plan, deposits, reached, objects, id,
    account, opened, cache, afterPause, afterAuth, _, _, _, decoded, admittedOk, pause, authorization, _, accountOk, isolated, funded,
    measured, matched, finalized, effects, _, returned, table, committed⟩ :=
    accepted_sdk_public_uses_measured_receipts sdkRan
      (sdk_supply_metered_authorization_agrees controller pool minimumTemporaryTtl) pauseAgrees flashAgrees canonical
  have authFrame : PoolSupplyHost.AuthorizationPreservesStorage (sdkSupplyAuthorize controller pool.admission) :=
    authorize_sdk_classic_preserves_storage _
  have admissionFrame := ControllerSupplySdk.sdk_admission_preserves_pool_rows
    (pool := pool.ledger.storage) (address := pool.address) authFrame admittedOk
  have openedFrame := admissionFrame.trans
    (opened_admitted_account_preserves_rows accountOk controllerSeparate nftSeparate)
  have codec := sdk_resolved_deposits_round_trip canonical
    (ControllerSupplySdk.sdk_admission_uses_aggregation admittedOk) isolated
  have exactDeposits := (isolation_resolution_uses_opened_account isolated).1
  obtain ⟨_, _, _, poolBatch, wire⟩ :=
    accepted_pool_call_runs_exact_batch (funded_call_uses_measured_receipts funded).2
  obtain ⟨_, execution, _⟩ := NativePoolSupplyAccounting.accepted_batch_records_execution_and_publication poolBatch
  have entryCodec := measured_supply_covers_markets measured
    (fun key => pool.addressId (pool.address key.asset) = some key.asset) codec
  have marketOrder := measured_funding_preserves_market_order measured
  obtain ⟨⟨marketsDistinct, _⟩, loader, admittedMarkets, coherent⟩ := isolation_resolution_ledger_evidence
    isolated openedFrame (opened_admitted_account_properties accountOk).1 (sdk_admitted_deposits_distinct admittedOk)
    (fun fresh markets prepared isolated _ scan cacheMatches => by
      let admission : NativePoolSupplyAccounting.CanonicalPoolAdmission pool :=
        ⟨layout.distinct, footprintCanonical, ledgerCanonical⟩
      have entryDomains := measured_entries_use_contract_assets measured
      have isolationDomains : ∀ market ∈ markets, ∀ key,
          ControllerSupplyMarkets.decodeIsolationKey pool.address pool.addressId market = .ok key →
          NativePoolSupplyAccounting.MarketAssetIsContract pool key := by
        intro market present key decodedKey
        rcases prepared_isolation_market_origin prepared present with ⟨payment, submitted, encodedKey⟩ | held
        · let deposit : Deposit := ⟨⟨payment.1.hub_id, payment.1.asset⟩, payment.2⟩
          have depositMember : deposit ∈ deposits := exactDeposits ▸ List.mem_map_of_mem submitted
          have entryMember : deposit.market ∈ reached.entries.map (fun entry => entry.action.hub_asset) := by
            rw [marketOrder]
            exact List.mem_map_of_mem depositMember
          obtain ⟨item, member, same⟩ := List.mem_map.mp entryMember
          have sameKey := ControllerSupplyMarkets.decode_source_isolation_market payment.1 (codec deposit depositMember)
          rw [encodedKey, decodedKey] at sameKey
          have fundedAsset := entryDomains item member
          rw [same] at fundedAsset
          exact (Except.ok.inj sameKey).symm ▸ fundedAsset
        · obtain ⟨_, stored⟩ := opened_single_supply_position_comes_from_ledger accountOk held
          have sameAccount := sdk_aggregation_keeps_account_id
            (ControllerSupplySdk.sdk_admission_uses_aggregation admittedOk)
          have outside : (controller.storage.slot .persistent
              (supplyPositionsKey args.accountId)).contract ≠ pool.ledger.storage.currentContract :=
            controllerSeparate.symm
          rw [ControllerSupplySdk.sdk_admission_preserves_store authFrame admittedOk,
            initialize_sdk_supply_store, sameAccount, Storage.valueAt,
            NativePoolSupplyAccounting.admitted_pool_store_keeps_other_contract outside] at stored
          have decodedEntry := decoded
          rw [initialize_sdk_supply_objects] at decodedEntry
          exact decoded_position_key_names_contract (heldAtEntry args decodedEntry _ _ stored) decodedKey
      obtain ⟨isolationEvidence, warmed⟩ := isolation_scan_market_evidence admission scan isolationDomains
        (NativePoolSupplyAccounting.empty_cache_envelopes_certified _)
      have poolKeys := NativePoolSupplyAccounting.accepted_batch_market_keys_declared footprintCanonical ledgerCanonical
        execution rfl entryCodec (fun item member => (entryDomains item member).address_reads (by decide))
      have poolEncodings := NativePoolSupplyAccounting.accepted_batch_certifies_entry_encodings
        admission execution rfl entryCodec entryDomains (cacheMatches ▸ warmed)
      have rowEvidence {market} :=
        NativePoolSupplyAccounting.market_native_rows_from_decoded_admission (key := market)
          (store := GuestLedger.commitStorageFrame before.store) layout footprint
      have selectedRows : SupplyNativeRowsForMarkets pool (initializeSdkSupplyLedger pool entry before) rows markets := by
        constructor
        · intro deposit present
          have inDeposits : deposit ∈ deposits := exactDeposits ▸ present
          have presentKey : deposit.market ∈ reached.entries.map (fun entry => entry.action.hub_asset) := by
            rw [marketOrder]
            exact List.mem_map_of_mem inDeposits
          obtain ⟨item, member, sameKey⟩ := List.mem_map.mp presentKey
          have declared := poolKeys item member
          have encoded := poolEncodings item member
          rw [sameKey] at declared encoded
          simpa only [initialize_sdk_supply_store] using rowEvidence declared encoded
        · intro market present key decodedKey
          obtain ⟨encoded, declared⟩ := isolationEvidence market present key decodedKey
          simpa only [initialize_sdk_supply_store] using rowEvidence declared encoded
      exact native_rows_admit_supply_markets (by simpa using covered) (by simpa using healthy)
        layout.distinct selectedRows) linked
  have children := pool_call_ledger_evidence_before_funding measured authFrame admittedMarkets (fun prepared checked => by
    have fundingFrame := measured_supply_preserves_pool_rows (ctx := pool.ledger.storage) measured authFrame
    exact (coherent_market_cache_preserved coherent
      (fundingFrame.trans (prepared_pool_preserves_market_values checked))).1)
  have marketReady := funded_pool_readiness_of_distinct_deposits marketsDistinct funded codec children
  obtain ⟨positionsDistinct, minted⟩ := funded_pool_accounts_for_mints funded codec marketReady
  have writes := supply_writeback_credits_pool_mints
    (by simpa only [List.map_map, Function.comp_def] using effects) positionsDistinct minted
  rw [wire] at finalized
  have preserved := finalized_supply_preserves_pool_rows controllerSeparate loader
    (by simpa only [List.map_map, Function.comp_def] using finalized :
      finalizeSupply controller pool.address pool.addressId env
        (GuestLedger.commitStorageFrame ready.store) plan.writeback plan.loadRiskMarkets reached.pool.state
        reached.entries (.vector ((reached.pool.legs.map fun leg => leg.result.1).map PoolSupplyHost.mutationVal)) =
        .ok final)
  have published := committed
  rw [table] at published
  have poolPublished : PoolSupplyHost.PoolRowsPreserved pool.ledger.storage pool.address reached.pool.state after := by
    rw [published]
    exact preserved
  exact ⟨raw, source, grants, signed, bare, args, request, rows, afterPause, afterAuth, admitted, ready,
    final, plan, deposits, reached, invocation, authDecoded, sourceDecoded, installed, encoded, entrySigned,
    by simpa using decoded, admittedOk, pause, authorization, measured, matched,
    writes, effects, poolPublished, returned, published⟩

end LendingVerification.NativeControllerSupply
