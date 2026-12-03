import ControllerAeneas.Proofs.Repayment
import ControllerAeneas.Proofs.LiquidationVertical
import ControllerSupplyHost

namespace LendingVerification.ControllerRepayHost

open Aeneas Aeneas.Std SorobanLean.Host
open PoolSupplyHost (SupplyError Mutation TokenRegistry exceptSucceeded exceptUnmap)

abbrev Action := controller_aeneas.types.PoolAction
abbrev MutationResult := controller_aeneas.types.PoolPositionMutation
abbrev Account := controller_aeneas.types.Account
abbrev Cache := controller_aeneas.context.Context
abbrev PositionAction := controller_aeneas.events.PositionAction
abbrev Env := controller_aeneas.aeneas_soroban_shim.Env

structure PoolCall where
  pool : GuestLedger.Context
  info : LedgerContext.Info
  address : Nat → RuntimeVal
  addressId : RuntimeVal → Option Nat
  tokens : TokenRegistry

def poolAction (action : Action) : pool_aeneas.types.pool.PoolAction :=
  ⟨⟨action.position.scaled_amount⟩, action.amount, ⟨action.hub_asset.hub_id, action.hub_asset.asset⟩⟩

def mutationResult (mutation : Mutation) : MutationResult :=
  ⟨⟨mutation.position.scaled_amount⟩,
    ⟨mutation.market_index.borrow_index, mutation.market_index.supply_index⟩,
    mutation.actual_amount, mutation.asset_decimals⟩

def repayArgumentValues (call : PoolCall) (actions : List Action) : List RuntimeVal :=
  actions.map (PoolSupplyHost.actionVal call.address ∘ poolAction)

/-- Every action from the Controller decodes at the Pool with the same
market, scaled position and prefunded amount. -/
theorem repay_arguments_decode (call : PoolCall) (actions : List Action)
    (addressRoundTrip : ∀ action ∈ actions,
      call.addressId (call.address action.hub_asset.asset) = some action.hub_asset.asset) :
    (repayArgumentValues call actions).mapM (PoolSupplyHost.decodeAction call.addressId) =
      some (actions.map poolAction) := by
  induction actions with
  | nil => rfl
  | cons action rest ih =>
    have decoded := PoolSupplyHost.decode_canonical_action call.address call.addressId
      (poolAction action) (addressRoundTrip action (by simp))
    have tail := ih (fun action member => addressRoundTrip action (List.mem_cons_of_mem _ member))
    simp [repayArgumentValues, decoded, (show rest.mapM
      (PoolSupplyHost.decodeAction call.addressId ∘ PoolSupplyHost.actionVal call.address ∘ poolAction) =
      some (rest.map poolAction) from by
        simpa [repayArgumentValues, List.mapM_map, Function.comp_def] using tail)]

def closePoolFrame (state : GuestLedger.State) : GuestLedger.State :=
  PoolSupplyHost.popSignedFrame { state with auth := state.auth.popFrame }

/-- Enter Pool Repay with the Controller's actual argument vector. The
Pool owner check runs inside the child authorization frame. -/
def invokeRepayChild (call : PoolCall) (payer : StellarAsset.Address)
    (before : GuestLedger.State) (actions : List Action) :
    Except SupplyError ((GuestObjects.Word × GuestObjects.Table) × GuestLedger.State) := do
  let values := repayArgumentValues call actions
  let (wire, objects) ← (GuestInt256.encode before.objects (.vector values)).mapError .boundary
  let opened := PoolSupplyHost.pushAuthFrame { before with objects := objects }
    ⟨call.pool.contractId, "repay", [payer.value, .vector values]⟩
  let (returned, after) ← PoolSupplyHost.invokeRepayOnLedger call.pool call.info call.address
    call.addressId call.tokens payer ⟨opened.auth, opened.objects⟩ opened wire
  return (returned, closePoolFrame after)

/-- Once the argument vector has been encoded, Pool failure propagates
through the child frame with its exact error. -/
theorem repay_child_propagates_pool_error
    {call payer before actions wire objects error}
    (encoded : GuestInt256.encode before.objects (.vector (repayArgumentValues call actions)) =
      .ok (wire, objects))
    (rejected :
      let opened := PoolSupplyHost.pushAuthFrame { before with objects := objects }
        ⟨call.pool.contractId, "repay", [payer.value, .vector (repayArgumentValues call actions)]⟩
      PoolSupplyHost.invokeRepayOnLedger call.pool call.info call.address call.addressId
        call.tokens payer ⟨opened.auth, opened.objects⟩ opened wire = .error error) :
    invokeRepayChild call payer before actions = .error error := by
  dsimp only at rejected
  simp [invokeRepayChild, encoded, rejected, Except.mapError, Bind.bind, Except.bind]

/-- Decode a Pool mutation vector, check its length, then decode the rows. -/
def decodePoolMutationReturn (count : Nat) (returned : GuestObjects.Word × GuestObjects.Table) :
    Except SupplyError (List MutationResult) := do
  let values ← (PoolSupplyHost.readBatchArgument returned.2 returned.1).mapError .boundary
  unless values.length = count do throw (.boundary (.hostError 0 34))
  let some rows := values.mapM (fun value => (PoolSupplyHost.decodeMutation value).map mutationResult)
    | throw (.boundary .typeMismatch)
  return rows

abbrev decodeRepayReturn := decodePoolMutationReturn

private theorem decode_result_rows (mutations : List Mutation) :
    (mutations.map PoolSupplyHost.mutationVal).mapM
      (fun value => (PoolSupplyHost.decodeMutation value).map mutationResult) =
      some (mutations.map mutationResult) := by
  induction mutations with
  | nil => rfl
  | cons mutation rest ih => simp [PoolSupplyHost.decode_canonical_mutation, ih]

theorem decode_encoded_pool_mutations {objects returned mutations count}
    (encoded : PoolSupplyHost.encodeReturn objects mutations = .ok returned)
    (length : mutations.length = count) :
    decodePoolMutationReturn count returned = .ok (mutations.map mutationResult) := by
  have payload := PoolSupplyHost.encoded_return_decodes objects returned.2 mutations returned.1 encoded
  have read : PoolSupplyHost.readBatchArgument returned.2 returned.1 =
      .ok (mutations.map PoolSupplyHost.mutationVal) := by
    simp [PoolSupplyHost.readBatchArgument, payload, Bind.bind, Except.bind, Pure.pure, Except.pure]
  simp only [decodePoolMutationReturn, read, Except.mapError, Bind.bind, Except.bind, List.length_map,
    length, ↓reduceIte, decode_result_rows, Pure.pure, Except.pure]

/-- A successful child invocation supplies the exact ordered Pool
mutations. The result count follows from the actual Pool scan. -/
theorem repay_child_returns_mutations
    {call payer before actions returned after}
    (ran : invokeRepayChild call payer before actions = .ok (returned, after)) :
    ∃ opened wire checked renewed legs scanned committed,
      opened.store = before.store ∧
      PoolSupplyHost.readBatchArgument opened.objects wire = .ok (repayArgumentValues call actions) ∧
      PoolSupplyHost.authorizeOwner call.pool.storage (GuestLedger.commitStorageFrame opened.store)
        ⟨opened.auth, opened.objects⟩ = .ok checked ∧
      PoolSupplyHost.invokeRepayOnLedger call.pool call.info call.address call.addressId
        call.tokens payer ⟨opened.auth, opened.objects⟩ opened wire =
        .ok (returned, committed) ∧
      PoolSupplyHost.scanRepayLedger call.pool call.info call.address call.addressId call.tokens payer
        [] renewed (repayArgumentValues call actions) = .ok (legs, scanned) ∧
      committed = PoolSupplyHost.publishSupplyBatch call.pool call.address
        { scanned with objects := returned.2 } legs (GuestLedger.commitStorageFrame scanned.store) ∧
      after = closePoolFrame committed ∧
      decodeRepayReturn actions.length returned = .ok (legs.map (mutationResult ∘ Prod.fst)) ∧
      PoolSupplyHost.renewPoolSupplyInstance call.pool
        { opened with auth := checked.auth, objects := checked.objects } = .ok renewed := by
  unfold invokeRepayChild at ran
  obtain ⟨⟨wire, objects⟩, encoded, ran⟩ := exceptSucceeded ran
  let opened := PoolSupplyHost.pushAuthFrame { before with objects := objects }
    ⟨call.pool.contractId, "repay", [payer.value, .vector (repayArgumentValues call actions)]⟩
  change (do
    let (returned, after) ← PoolSupplyHost.invokeRepayOnLedger call.pool call.info call.address
      call.addressId call.tokens payer ⟨opened.auth, opened.objects⟩ opened wire
    return (returned, closePoolFrame after)) =
      .ok (returned, after) at ran
  obtain ⟨⟨poolReturn, poolAfter⟩, called, completed⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at completed
  obtain ⟨rfl, closed⟩ := completed
  obtain ⟨values, checked, renewed, legs, scanned, args, owner, renewal, scan, count, result, state⟩ :=
    PoolSupplyHost.repay_commits_mutations called
  have decoded := PoolSupplyHost.encoded_vector_decodes before.objects objects
    (repayArgumentValues call actions) wire (exceptUnmap encoded)
  have valuesEq : values = repayArgumentValues call actions := by
    simpa [PoolSupplyHost.readBatchArgument, opened, PoolSupplyHost.pushAuthFrame, decoded,
      Bind.bind, Except.bind, Pure.pure, Except.pure] using args.symm
  subst values
  have countEq : legs.length = actions.length := by simpa [repayArgumentValues] using count
  refine ⟨opened, wire, checked, renewed, legs, scanned, poolAfter, rfl, args, owner, called, scan,
    state, closed.symm, ?_, renewal⟩
  simpa only [List.map_map] using decode_encoded_pool_mutations result
    (by simpa only [List.length_map] using countEq)

theorem repay_child_accounts_settlements
    {call payer before actions returned after mutations} (tracked : PoolSupplyHost.Key → Prop)
    (ran : invokeRepayChild call payer before actions = .ok (returned, after))
    (decoded : decodeRepayReturn actions.length returned = .ok mutations)
    (roundTrip : ∀ asset, call.addressId (call.address asset) = some asset)
    (covered : PoolSupplyHost.MarketParamsCovered (PoolSupplyHost.marketAccountingView call.pool.storage)
      call.address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant
      (PoolSupplyHost.marketAccountingView call.pool.storage) call.info.timestamp call.address call.addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    ∃ settlements,
      List.Forall₂ (fun action => PoolSupplyHost.RepaySettlement call.pool call.info call.address
        call.addressId call.tokens payer (poolAction action)) actions settlements ∧
      mutations = settlements.map (fun step => mutationResult step.1.outcome.mutation) := by
  obtain ⟨opened, _, checked, renewed, _, _, _, store, _, _, _, scan, _, _, result, renewal⟩ :=
    repay_child_returns_mutations ran
  have ready := fun key member =>
    PoolSupplyHost.instance_renewal_preserves_market_in_view .ledger renewal
      (by simpa only [store] using healthy key member)
  have readable := PoolSupplyHost.instance_renewal_preserves_params_in_view .ledger renewal
    (by simpa only [store] using covered)
  obtain ⟨⟨settlements, paired, rfl⟩, _⟩ :=
    PoolSupplyHost.repay_scan_accounts_settlements .ledger tracked scan (.inr readable) ready
  rw [repayArgumentValues, List.forall₂_map_left_iff] at paired
  refine ⟨settlements, paired.imp ?_, by simpa [List.map_map, Function.comp_def] using Except.ok.inj (decoded.symm.trans result)⟩
  rintro action step ⟨typed, parsed, evidence⟩
  rw [Function.comp_apply, PoolSupplyHost.decode_canonical_action _ _ _
    (roundTrip action.hub_asset.asset)] at parsed
  exact (Option.some.inj parsed).symm ▸ evidence

/-- The linked child preserves the Pool invariants for every tracked market
through debt burns, cash credits, refunds and child-frame closure. -/
theorem repay_child_preserves_markets
    {call payer before actions returned after} (tracked : PoolSupplyHost.Key → Prop)
    (ran : invokeRepayChild call payer before actions = .ok (returned, after))
    (addressRoundTrip : ∀ action ∈ actions,
      call.addressId (call.address action.hub_asset.asset) = some action.hub_asset.asset)
    (covers : ∀ action ∈ actions, tracked (poolAction action).hub_asset)
    (healthy : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame before.store) key) :
    ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame after.store) key := by
  obtain ⟨opened, wire, _, _, _, _, committed, beforeStore, argument, _, called, _, _, closed, _⟩ :=
    repay_child_returns_mutations ran
  have preserved := PoolSupplyHost.repay_preserves_supply_invariants .execution tracked called
    (.inl (fun values read value member decodedAction decoded => by
      have equal := argument.symm.trans read
      cases equal
      change value ∈ actions.map (PoolSupplyHost.actionVal call.address ∘ poolAction) at member
      obtain ⟨action, inActions, rfl⟩ := List.mem_map.mp member
      have canonical := PoolSupplyHost.decode_canonical_action call.address call.addressId
        (poolAction action) (addressRoundTrip action inActions)
      rw [Function.comp_apply, canonical] at decoded
      exact (Option.some.inj decoded) ▸ covers action inActions))
    (by simpa only [beforeStore] using healthy)
  rw [closed]
  exact preserved.1

def controllerResult (result : Result α) : Except SupplyError α :=
  match result.match with
  | .ok value => .ok value
  | .vis (.fail error) _ => .error (.accounting error)
  | .div => .error .diverged

noncomputable def mergeRepay (env : Env) (account : Account) (ctx : Cache) (action : PositionAction)
    (actions : List Action) (mutations : List MutationResult) : Except SupplyError (Account × Cache) :=
  controllerResult ((actions.zip mutations).foldlM
    (ControllerAeneas.Proofs.mergeRepayMutation env action) (account, ctx))

/-- Pool Repay followed by the extracted Controller repayment merge.
The Controller account and cache are returned as values for settlement. -/
noncomputable def invokeRepay (call : PoolCall) (payer : StellarAsset.Address)
    (env : Env) (account : Account) (ctx : Cache) (action : PositionAction)
    (before : GuestLedger.State) (actions : List Action) :
    Except SupplyError (((List MutationResult) × Account × Cache) × GuestLedger.State) := do
  let (returned, after) ← invokeRepayChild call payer before actions
  let mutations ← decodeRepayReturn actions.length returned
  let (account', ctx') ← mergeRepay env account ctx action actions mutations
  return ((mutations, account', ctx'), after)

/-- The linked execution takes its repayment vector from the child call,
then executes the same ordered merge as the extracted Controller batch. -/
theorem repay_merges_scanned_mutations
    {call payer env account ctx action before actions returned after}
    (ran : invokeRepayChild call payer before actions = .ok (returned, after)) :
    ∃ renewed legs scanned,
      PoolSupplyHost.scanRepayLedger call.pool call.info call.address call.addressId call.tokens payer
        [] renewed (repayArgumentValues call actions) = .ok (legs, scanned) ∧
      invokeRepay call payer env account ctx action before actions = (do
        let mutations := legs.map (mutationResult ∘ Prod.fst)
        let (account', ctx') ← mergeRepay env account ctx action actions mutations
        return ((mutations, account', ctx'), after)) := by
  obtain ⟨_, _, _, renewed, legs, scanned, _, _, _, _, _, scan, _, _, decoded, _⟩ :=
    repay_child_returns_mutations ran
  exact ⟨renewed, legs, scanned, scan, by simp [invokeRepay, ran, decoded, Bind.bind, Except.bind]⟩

/-- A late Controller rejection restores the input ledger even when Pool
Repay already staged debt writes, token refunds, and events. -/
theorem repay_merge_failure_rolls_back
    {call payer env account ctx action before actions returned after mutations error}
    (called : invokeRepayChild call payer before actions = .ok (returned, after))
    (decoded : decodeRepayReturn actions.length returned = .ok mutations)
    (rejected : mergeRepay env account ctx action actions mutations = .error error) :
    Transaction.step (invokeRepay call payer env account ctx action) before actions =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ (by simp [invokeRepay, called, decoded, rejected, Bind.bind, Except.bind])

open ControllerAeneas.Proofs (selectedRepayPull mapLookup recvLeg usdSum)

abbrev RepayEntry := controller_aeneas.types.RepayEntry
abbrev RepayOffers := Option (List (controller_aeneas.types.HubAssetKey × I128))

/-- In-memory state while liquidation funds the planned repayment legs. -/
structure RepayFunding where
  ledger : GuestLedger.State
  cache : Cache
  receivedUsd : I128

theorem controller_result_accepted {run : Result α} {out : α}
    (ran : controllerResult run = .ok out) : run = .ok out := by
  unfold controllerResult at ran
  split at ran
  · cases ran
    exact Result.match.isOk.mp ‹_›
  · contradiction
  · contradiction

/-- The linked repayment changes the borrow map and preserves the
collateral rows from planning. -/
theorem linked_repay_account_frame
    {call payer env account ctx action before actions mutations updated cache after}
    (ran : invokeRepay call payer env account ctx action before actions =
      .ok ((mutations, updated, cache), after)) :
    updated = {account with borrow_positions := updated.borrow_positions} := by
  unfold invokeRepay at ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨rows, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨next, nextCache⟩, merged, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := ran
  exact ControllerAeneas.Proofs.repayment_merge_account_frame env action
    (actions.zip rows) account ctx (controller_result_accepted merged)

/-- Every linked Pool result contributes the usage debit from the matching
extracted Controller merge leg. -/
theorem linked_repay_usage_debits
    {call payer env account ctx action before actions mutations updated cache after}
    (ran : invokeRepay call payer env account ctx action before actions =
      .ok ((mutations, updated, cache), after)) :
    ∃ debits,
      ControllerAeneas.Proofs.repaymentUsageDebits env account (actions.zip mutations) =
        .ok (updated, debits) ∧
      debits.map Prod.fst = (actions.zip mutations).map (fun leg => leg.1.hub_asset) := by
  unfold invokeRepay at ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨rows, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨next, nextCache⟩, merged, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := ran
  exact ControllerAeneas.Proofs.repayment_usage_debits_from_merge env action
    (actions.zip rows) account ctx (controller_result_accepted merged)

/-- Process a planned liquidation repayment in source order. Select the
offer, measure the Pool balance change, credit the extracted USD
valuation, and read the debt position for the prefunded Pool action. -/
noncomputable def fundRepayLeg (call : PoolCall) (check : StellarAsset.Authorize) (env : Env)
    (payer : StellarAsset.Address) (account : Account) (offered : RepayOffers)
    (before : RepayFunding) (entry : RepayEntry) : Except SupplyError (Action × RepayFunding) := do
  let cache ← controllerResult (controller_aeneas.positions.enforce_spoke_asset_flags
    env before.cache account.spoke_id entry.hub_asset .AllowOnExit)
  let some requested := selectedRepayPull offered entry | throw (.boundary (.hostError 0 34))
  if requested.val ≤ 0 then throw (.boundary ControllerSupplyHost.amountError)
  let market : PoolSupplyHost.Key := ⟨entry.hub_asset.hub_id, entry.hub_asset.asset⟩
  let token ← (PoolSupplyHost.resolveSac call.address call.tokens market).mapError .boundary
  let (received, ledger) ← (ControllerSupplyHost.measureSacReceipt call.address token check
    before.ledger payer call.pool.contractId market requested).mapError .boundary
  let credit ← controllerResult
    (controller_aeneas.positions.liquidation.apply.credit_repayment_receipt env entry received)
  let total ← controllerResult (controller_aeneas.math.fp.Wad.checked_add before.receivedUsd env credit)
  let some debt := mapLookup account.borrow_positions entry.hub_asset | throw (.boundary (.hostError 0 34))
  return (⟨⟨debt.scaled_amount⟩, received, entry.hub_asset⟩, ⟨ledger, cache, total⟩)

/-- A successful funding leg sends its measured receipt and original debt
shares to the Pool. The three token calls establish the actual balance delta. -/
theorem funded_repay_leg_exact {call check env payer account offered before entry action after}
    (funded : fundRepayLeg call check env payer account offered before entry = .ok (action, after)) :
    ∃ (requested : I128) (token : GuestLedger.Context) (debt : controller_aeneas.types.DebtPositionRaw)
      (pre post : BitVec 128) (read : GuestLedger.State) (transfer : RuntimeVal × GuestLedger.State),
      selectedRepayPull offered entry = some requested ∧ 0 < requested.val ∧
      PoolSupplyHost.resolveSac call.address call.tokens ⟨entry.hub_asset.hub_id, entry.hub_asset.asset⟩ =
        .ok token ∧
      PoolSupplyHost.callSac token before.ledger "balance" [.contractAddress call.pool.contractId] check =
        .ok (.int128 .signed pre, read) ∧
      PoolSupplyHost.callSac token read "transfer"
        [payer.value, .contractAddress call.pool.contractId, .int128 .signed requested.bv] check = .ok transfer ∧
      PoolSupplyHost.callSac token transfer.2 "balance" [.contractAddress call.pool.contractId] check =
        .ok (.int128 .signed post, after.ledger) ∧
      mapLookup account.borrow_positions entry.hub_asset = some debt ∧
      action.hub_asset = entry.hub_asset ∧ action.position.scaled_amount = debt.scaled_amount ∧
      action.amount.val = post.toInt - pre.toInt := by
  unfold fundRepayLeg at funded
  obtain ⟨cache, _, funded⟩ := exceptSucceeded funded
  split at funded
  · rename_i requested selected
    by_cases nonpositive : requested.val ≤ 0
    · simp [nonpositive, Bind.bind, Except.bind, throw] at funded
    · simp only [nonpositive, ↓reduceIte] at funded
      obtain ⟨token, target, funded⟩ := exceptSucceeded funded
      obtain ⟨⟨received, ledger⟩, measured, funded⟩ := exceptSucceeded funded
      obtain ⟨credit, _, funded⟩ := exceptSucceeded funded
      obtain ⟨total, _, funded⟩ := exceptSucceeded funded
      split at funded
      · rename_i debt debtRead
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at funded
        obtain ⟨rfl, rfl⟩ := funded
        obtain ⟨pre, post, read, sent, preBalance, transfer, postBalance, _, exactDelta⟩ :=
          ControllerSupplyHost.sac_measurement_reads_balances (exceptUnmap measured)
        exact ⟨requested, token, debt, pre, post, read, sent, selected, by omega,
          exceptUnmap target, preBalance, transfer, postBalance, debtRead, rfl, rfl, exactDelta⟩
      · contradiction
  · contradiction

/-- A successful funding leg increases the USD accumulator by the exact
receipt credit. The plan domain and the sign of the token receipt are explicit. -/
theorem funded_repay_leg_credit {call check env payer account offered before entry action after}
    (funded : fundRepayLeg call check env payer account offered before entry = .ok (action, after))
    (planned : 0 < entry.amount.val) (usd : 0 ≤ entry.usd_wad.val) (nonneg : 0 ≤ action.amount.val) :
    after.receivedUsd.val = before.receivedUsd.val +
      recvLeg entry.usd_wad.val entry.amount.val action.amount.val := by
  unfold fundRepayLeg at funded
  obtain ⟨cache, _, funded⟩ := exceptSucceeded funded
  split at funded
  · rename_i requested _
    by_cases nonpositive : requested.val ≤ 0
    · simp [nonpositive, Bind.bind, Except.bind, throw] at funded
    · simp only [nonpositive, ↓reduceIte] at funded
      obtain ⟨token, _, funded⟩ := exceptSucceeded funded
      obtain ⟨⟨received, ledger⟩, _, funded⟩ := exceptSucceeded funded
      obtain ⟨credit, credited, funded⟩ := exceptSucceeded funded
      obtain ⟨total, added, funded⟩ := exceptSucceeded funded
      split at funded
      · simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at funded
        obtain ⟨rfl, rfl⟩ := funded
        obtain ⟨value, accepted, exactCredit⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
          (ControllerAeneas.Proofs.credit_repayment_receipt_spec env entry received planned usd nonneg)
        have same := Result.ok_injective (accepted.symm.trans (controller_result_accepted credited))
        subst value
        have sum : controller_aeneas.math.fp.checked_add_raw env before.receivedUsd credit =
            .ok total := by
          simpa [controller_aeneas.math.fp.Wad.checked_add] using controller_result_accepted added
        have fits : -2^127 ≤ before.receivedUsd.val + credit.val ∧
            before.receivedUsd.val + credit.val < 2^127 := by
          by_contra outside
          exact ControllerAeneas.Proofs.checked_add_raw_fail env _ _ outside total sum
        obtain ⟨value, exactSum, sumValue⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
          (ControllerAeneas.Proofs.checked_add_raw_spec env before.receivedUsd credit fits)
        have sameTotal := Result.ok_injective (exactSum.symm.trans sum)
        subst value
        simpa only [exactCredit] using sumValue
      · contradiction
  · contradiction

abbrev RepayLegGate := controller_aeneas.types.HubAssetKey → GuestLedger.State →
  Except SupplyError GuestLedger.State

noncomputable def fundRepayBatch (call : PoolCall) (check : StellarAsset.Authorize) (env : Env)
    (payer : StellarAsset.Address) (account : Account) (offered : RepayOffers)
    (before : RepayFunding) (entries : List RepayEntry) (gate : RepayLegGate := fun _ state => .ok state) :
    Except SupplyError (List Action × RepayFunding) :=
  match entries with
  | [] => .ok ([], before)
  | entry :: rest => do
    let checked ← gate entry.hub_asset before.ledger
    let (action, next) ← fundRepayLeg call check env payer account offered { before with ledger := checked } entry
    let (actions, after) ← fundRepayBatch call check env payer account offered next rest gate
    return (action :: actions, after)

/-- The measured action batch preserves the plan's ordered market keys. -/
theorem funded_repay_batch_markets {call check env payer account offered before repaid gate actions after}
    (funded : fundRepayBatch call check env payer account offered before repaid gate = .ok (actions, after)) :
    actions.map (fun action => action.hub_asset) = repaid.map (fun entry => entry.hub_asset) := by
  induction repaid generalizing before actions after with
  | nil =>
    simp only [fundRepayBatch, Except.ok.injEq, Prod.mk.injEq] at funded
    obtain ⟨rfl, _⟩ := funded
    rfl
  | cons entry rest ih =>
    rw [fundRepayBatch] at funded
    obtain ⟨_, _, funded⟩ := exceptSucceeded funded
    obtain ⟨⟨action, next⟩, first, funded⟩ := exceptSucceeded funded
    obtain ⟨⟨remaining, final⟩, tail, funded⟩ := exceptSucceeded funded
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at funded
    obtain ⟨rfl, rfl⟩ := funded
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, key, _, _⟩ := funded_repay_leg_exact first
    simp only [List.map_cons, key, ih tail]

/-- The credit consumed by seizure adjustment sums the same receipt values
passed to the Pool, in plan order. -/
theorem funded_repay_batch_credit {call check env payer account offered before repaid gate actions after}
    (funded : fundRepayBatch call check env payer account offered before repaid gate = .ok (actions, after))
    (planDomain : ∀ entry ∈ repaid, 0 < (entry : RepayEntry).amount.val ∧ 0 ≤ entry.usd_wad.val)
    (nonneg : ∀ action ∈ actions, 0 ≤ (action : Action).amount.val) :
    actions.length = repaid.length ∧ (after.receivedUsd.val = before.receivedUsd.val +
      ((repaid.zip actions).map (fun pair =>
        recvLeg pair.1.usd_wad.val pair.1.amount.val pair.2.amount.val)).sum) ∧
      before.receivedUsd.val ≤ after.receivedUsd.val ∧
      after.receivedUsd.val ≤ before.receivedUsd.val + usdSum repaid := by
  induction repaid generalizing before actions after with
  | nil =>
    simp only [fundRepayBatch, Except.ok.injEq, Prod.mk.injEq] at funded
    obtain ⟨rfl, rfl⟩ := funded
    simp [ControllerAeneas.Proofs.usdSum]
  | cons entry rest ih =>
    rw [fundRepayBatch] at funded
    obtain ⟨_, _, funded⟩ := exceptSucceeded funded
    obtain ⟨⟨action, next⟩, first, funded⟩ := exceptSucceeded funded
    obtain ⟨⟨remaining, final⟩, tail, funded⟩ := exceptSucceeded funded
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at funded
    obtain ⟨rfl, rfl⟩ := funded
    obtain ⟨planned, usd⟩ := planDomain entry (by simp)
    have firstCredit := funded_repay_leg_credit first planned usd (nonneg action (by simp))
    dsimp only at firstCredit
    obtain ⟨length, restCredit, restMin, restMax⟩ := ih tail
      (fun entry member => planDomain entry (List.mem_cons_of_mem _ member))
      (fun action member => nonneg action (List.mem_cons_of_mem _ member))
    obtain ⟨creditMin, creditMax, _⟩ := ControllerAeneas.Proofs.recvLeg_bounds
      entry.usd_wad.val entry.amount.val action.amount.val usd planned (nonneg action (by simp))
    simp only [List.length_cons, length, List.zip_cons_cons, List.map_cons, List.sum_cons,
      ControllerAeneas.Proofs.usdSum_cons]
    exact ⟨trivial, by omega, by omega, by omega⟩

abbrev RepaymentLeg := Action × MutationResult

abbrev RepaymentUsageExit (σ : Type) := U32 → controller_aeneas.types.HubAssetKey → I128 →
  σ → Except SupplyError σ

structure RepaymentMergeState (σ : Type) where
  borrower : Account
  cache : Cache
  usage : σ

/-- In the production debt merge, usage is checked after computing the
scaled debit and before updating the index and debt row. The Host supplies
that operation while the remaining steps reuse the extracted Rust. -/
noncomputable def mergeRepaymentLegWithUsage {σ : Type} (env : Env)
    (exit : RepaymentUsageExit σ) (before : RepaymentMergeState σ) (leg : RepaymentLeg) :
    Except SupplyError (RepaymentMergeState σ) := do
  let key := leg.1.hub_asset
  let amount := leg.2.position.scaled_amount
  let old ← controllerResult (controller_aeneas.positions.get_debt_position_or_panic env before.borrower key)
  let debit ← controllerResult (controller_aeneas.math.fp.Ray.checked_sub old.scaled_amount env amount)
  let usage ← exit before.borrower.spoke_id key debit before.usage
  let cache ← controllerResult (before.cache.put_market_index key leg.2.market_index)
  let borrower ← controllerResult (controller_aeneas.supply_position.update_or_remove_debt_position
    before.borrower key ⟨amount⟩)
  return ⟨borrower, cache, usage⟩

theorem repayment_leg_usage_precedes_index_and_position
    {σ : Type} {env exit} {before : RepaymentMergeState σ} {leg old debit error}
    (read : controllerResult
      (controller_aeneas.positions.get_debt_position_or_panic env before.borrower leg.1.hub_asset) = .ok old)
    (subtracted : controllerResult (controller_aeneas.math.fp.Ray.checked_sub old.scaled_amount env
      leg.2.position.scaled_amount) = .ok debit)
    (denied : exit before.borrower.spoke_id leg.1.hub_asset debit before.usage = .error error) :
    mergeRepaymentLegWithUsage env exit before leg = .error error := by
  simp [mergeRepaymentLegWithUsage, read, subtracted, denied, Bind.bind, Except.bind]

theorem repayment_leg_with_usage_exact
    {σ : Type} {env exit} {before after : RepaymentMergeState σ} {leg}
    (ran : mergeRepaymentLegWithUsage env exit before leg = .ok after) :
    ∃ (old : controller_aeneas.types.DebtPosition) (debit : I128),
      controller_aeneas.positions.get_debt_position_or_panic env before.borrower leg.1.hub_asset = .ok old ∧
      controller_aeneas.math.fp.Ray.checked_sub old.scaled_amount env leg.2.position.scaled_amount = .ok debit ∧
      exit before.borrower.spoke_id leg.1.hub_asset debit before.usage = .ok after.usage ∧
      before.cache.put_market_index leg.1.hub_asset leg.2.market_index = .ok after.cache ∧
      controller_aeneas.supply_position.update_or_remove_debt_position before.borrower leg.1.hub_asset
        ⟨leg.2.position.scaled_amount⟩ = .ok after.borrower := by
  unfold mergeRepaymentLegWithUsage at ran
  obtain ⟨old, read, ran⟩ := exceptSucceeded ran
  obtain ⟨debit, subtracted, ran⟩ := exceptSucceeded ran
  obtain ⟨_, checked, ran⟩ := exceptSucceeded ran
  obtain ⟨_, indexed, ran⟩ := exceptSucceeded ran
  obtain ⟨_, written, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨old, debit, controller_result_accepted read, controller_result_accepted subtracted,
    checked, controller_result_accepted indexed, controller_result_accepted written⟩

/-- With an agreeing abstract spoke-exit condition, a concrete per-leg
merge projects to exactly the extracted Controller result. -/
theorem repayment_leg_with_usage_projects
    {σ : Type} {env exit} {before after : RepaymentMergeState σ} {leg}
    (ran : mergeRepaymentLegWithUsage env exit before leg = .ok after)
    (gate : ∀ debit, exit before.borrower.spoke_id leg.1.hub_asset debit before.usage = .ok after.usage →
      context.Context.apply_spoke_exit before.cache before.borrower.spoke_id .Borrow leg.1.hub_asset debit =
        .ok before.cache) :
    ControllerAeneas.Proofs.mergeRepayMutation env .LiqRepay (before.borrower, before.cache) leg =
      .ok (after.borrower, after.cache) := by
  obtain ⟨old, debit, read, subtracted, used, indexed, written⟩ := repayment_leg_with_usage_exact ran
  exact (ControllerAeneas.Proofs.repay_merge_result_eq env before.borrower .LiqRepay
    leg.1.hub_asset leg.2 before.cache).trans (by
      simp [read, subtracted, gate debit used, indexed, written])

theorem repayment_batch_with_usage_projects
    {σ : Type} {env : Env} {exit : RepaymentUsageExit σ} {legs : List RepaymentLeg}
    {before after : RepaymentMergeState σ}
    (ran : legs.foldlM (mergeRepaymentLegWithUsage env exit) before = .ok after)
    (agrees : ∀ (state : RepaymentMergeState σ) key debit next,
      exit state.borrower.spoke_id key debit state.usage = .ok next →
      context.Context.apply_spoke_exit state.cache state.borrower.spoke_id .Borrow key debit = .ok state.cache) :
    legs.foldlM (ControllerAeneas.Proofs.mergeRepayMutation env .LiqRepay) (before.borrower, before.cache) =
      .ok (after.borrower, after.cache) := by
  induction legs generalizing before after with
  | nil =>
    change Except.ok before = .ok after at ran
    cases ran
    rfl
  | cons leg rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨step, first, tail⟩ := exceptSucceeded ran
    have projected := repayment_leg_with_usage_projects first
      (fun debit used => agrees before leg.1.hub_asset debit step.usage used)
    rw [List.foldlM_cons, projected, bind_tc_eq, bind_ok]
    exact ih tail

theorem repayment_batch_with_usage_preserves_collateral
    {σ : Type} {env : Env} {exit : RepaymentUsageExit σ} {legs : List RepaymentLeg}
    {before after : RepaymentMergeState σ}
    (ran : legs.foldlM (mergeRepaymentLegWithUsage env exit) before = .ok after) :
    after.borrower.supply_positions = before.borrower.supply_positions := by
  induction legs generalizing before after with
  | nil =>
    change Except.ok before = .ok after at ran
    cases ran
    rfl
  | cons leg rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨step, first, tail⟩ := exceptSucceeded ran
    obtain ⟨_, _, _, _, _, _, written⟩ := repayment_leg_with_usage_exact first
    rw [ControllerAeneas.Proofs.update_or_remove_debt_position_eq] at written
    obtain ⟨_, _, returned⟩ := ControllerAeneas.Proofs.pl_bind_ok written
    have same := congrArg controller_aeneas.types.Account.supply_positions (Result.ok_injective returned)
    exact (ih tail).trans same.symm

noncomputable def invokeFundedRepayWithUsage {σ : Type} (call : PoolCall) (check : StellarAsset.Authorize)
    (payer : StellarAsset.Address) (env : Env) (account : Account) (ctx : Cache) (offered : RepayOffers)
    (before : GuestLedger.State) (repaid : List RepayEntry) (gate : RepayLegGate)
    (usage : GuestLedger.State → σ) (exit : RepaymentUsageExit σ) :
    Except SupplyError ((I128 × RepaymentMergeState σ × List RepaymentLeg) × GuestLedger.State) := do
  let (actions, funded) ← fundRepayBatch call check env payer account offered ⟨before, ctx, 0#i128⟩ repaid gate
  let (returned, poolLedger) ← invokeRepayChild call payer funded.ledger actions
  let mutations ← decodeRepayReturn actions.length returned
  let legs := actions.zip mutations
  let merged ← legs.foldlM (mergeRepaymentLegWithUsage env exit) ⟨account, funded.cache, usage poolLedger⟩
  return ((funded.receivedUsd, merged, legs), poolLedger)

theorem funded_repay_with_usage_uses_pool_mutations
    {σ : Type} {call check payer env account ctx offered before repaid gate usage exit credit legs poolLedger}
    {merged : RepaymentMergeState σ}
    (ran : invokeFundedRepayWithUsage call check payer env account ctx offered before repaid gate usage exit =
      .ok ((credit, merged, legs), poolLedger)) :
    ∃ actions funded returned mutations,
      fundRepayBatch call check env payer account offered ⟨before, ctx, 0#i128⟩ repaid gate =
        .ok (actions, funded) ∧
      invokeRepayChild call payer funded.ledger actions = .ok (returned, poolLedger) ∧
      decodeRepayReturn actions.length returned = .ok mutations ∧
      legs = actions.zip mutations ∧ credit = funded.receivedUsd ∧
      legs.foldlM (mergeRepaymentLegWithUsage env exit) ⟨account, funded.cache, usage poolLedger⟩ = .ok merged := by
  unfold invokeFundedRepayWithUsage at ran
  obtain ⟨⟨actions, funded⟩, fundedOk, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨returned, _⟩, child, ran⟩ := exceptSucceeded ran
  obtain ⟨mutations, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨_, mergedOk, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨actions, funded, returned, mutations, fundedOk, child, decoded, rfl, rfl, mergedOk⟩

theorem funded_repay_usage_rejection_rolls_back_pool
    {σ : Type} {call check payer env account ctx offered before repaid gate}
    {usage : GuestLedger.State → σ} {exit : RepaymentUsageExit σ}
    {actions funded returned poolLedger mutations error}
    (fundedOk : fundRepayBatch call check env payer account offered ⟨before, ctx, 0#i128⟩ repaid gate =
      .ok (actions, funded))
    (child : invokeRepayChild call payer funded.ledger actions = .ok (returned, poolLedger))
    (decoded : decodeRepayReturn actions.length returned = .ok mutations)
    (denied : (actions.zip mutations).foldlM (mergeRepaymentLegWithUsage env exit)
      ⟨account, funded.cache, usage poolLedger⟩ = .error error) :
    Transaction.step
      (fun state input => invokeFundedRepayWithUsage call check payer env account ctx offered state input gate usage exit)
      before repaid = (.error error, before) := by
  apply Transaction.step_error
  simp [invokeFundedRepayWithUsage, fundedOk, child, decoded, denied, Bind.bind, Except.bind]

/-- Retain the ordered request and response pairs used by the Controller merge. -/
noncomputable def invokeFundedLiquidationRepayWithLegs (call : PoolCall) (check : StellarAsset.Authorize)
    (payer : StellarAsset.Address) (env : Env) (account : Account) (ctx : Cache) (offered : RepayOffers)
    (before : GuestLedger.State) (repaid : List RepayEntry) (gate : RepayLegGate := fun _ state => .ok state) :
    Except SupplyError (((I128 × Account × Cache) × List RepaymentLeg) × GuestLedger.State) := do
  let (actions, funded) ← fundRepayBatch call check env payer account offered ⟨before, ctx, 0#i128⟩ repaid gate
  let ((mutations, updated, cache), settled) ← invokeRepay call payer env account funded.cache .LiqRepay
    funded.ledger actions
  return (((funded.receivedUsd, updated, cache), actions.zip mutations), settled)

/-- The Pool child receives the actions built from funded legs, and the USD
credit returned for seizure adjustment comes from the same measurements. -/
noncomputable def invokeFundedLiquidationRepay (call : PoolCall) (check : StellarAsset.Authorize)
    (payer : StellarAsset.Address) (env : Env) (account : Account) (ctx : Cache) (offered : RepayOffers)
    (before : GuestLedger.State) (repaid : List RepayEntry) (gate : RepayLegGate := fun _ state => .ok state) :
    Except SupplyError ((I128 × Account × Cache) × GuestLedger.State) := do
  let ((result, _), settled) ← invokeFundedLiquidationRepayWithLegs
    call check payer env account ctx offered before repaid gate
  return (result, settled)

theorem funded_liquidation_repay_legs
    {call check payer env account ctx offered before repaid gate credit updated cache legs after}
    (ran : invokeFundedLiquidationRepayWithLegs call check payer env account ctx offered before repaid gate =
      .ok (((credit, updated, cache), legs), after)) :
    ∃ actions funded mutations,
      fundRepayBatch call check env payer account offered ⟨before, ctx, 0#i128⟩ repaid gate =
        .ok (actions, funded) ∧
      invokeRepay call payer env account funded.cache .LiqRepay funded.ledger actions =
        .ok ((mutations, updated, cache), after) ∧
      credit = funded.receivedUsd ∧ legs = actions.zip mutations := by
  unfold invokeFundedLiquidationRepayWithLegs at ran
  obtain ⟨⟨actions, funded⟩, funding, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨mutations, _, _⟩, _⟩, settlement, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨⟨rfl, rfl, rfl⟩, rfl⟩, rfl⟩ := ran
  exact ⟨actions, funded, mutations, funding, settlement, rfl, rfl⟩

theorem funded_repay_gate_rejection_precedes_transfer {call check env payer account offered before entry rest gate error}
    (denied : gate entry.hub_asset before.ledger = .error error) :
    fundRepayBatch call check env payer account offered before (entry :: rest) gate = .error error := by
  simp [fundRepayBatch, denied, Bind.bind, Except.bind]

/-- In the modeled linked liquidation repayment, both the credited USD
and the child call's action batch come from the funding execution. -/
theorem funded_liquidation_repay_uses_funding
    {call check payer env account ctx offered before repaid gate credit updated cache after}
    (ran : invokeFundedLiquidationRepay call check payer env account ctx offered before repaid gate =
      .ok ((credit, updated, cache), after)) :
    ∃ actions funded mutations,
      fundRepayBatch call check env payer account offered ⟨before, ctx, 0#i128⟩ repaid gate =
        .ok (actions, funded) ∧
      invokeRepay call payer env account funded.cache .LiqRepay funded.ledger actions =
        .ok ((mutations, updated, cache), after) ∧ credit = funded.receivedUsd := by
  unfold invokeFundedLiquidationRepay at ran
  obtain ⟨⟨⟨⟨_, _, _⟩, legs⟩, _⟩, detailed, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := ran
  obtain ⟨actions, funded, mutations, funding, settlement, credit, _⟩ :=
    funded_liquidation_repay_legs detailed
  exact ⟨actions, funded, mutations, funding, settlement, credit⟩

/-- The Pool's own amount gate supplies receipt nonnegativity before any
Controller merge. This is shared by the projected and usage-aware paths. -/
theorem funded_pool_credit_bounds
    {call check payer env account ctx offered before repaid gate actions funded returned next}
    (measured : fundRepayBatch call check env payer account offered ⟨before, ctx, 0#i128⟩ repaid gate =
      .ok (actions, funded))
    (called : invokeRepayChild call payer funded.ledger actions = .ok (returned, next))
    (planDomain : ∀ entry ∈ repaid, 0 < (entry : RepayEntry).amount.val ∧ 0 ≤ entry.usd_wad.val)
    (addressRoundTrip : ∀ entry ∈ repaid,
      call.addressId (call.address (entry : RepayEntry).hub_asset.asset) = some entry.hub_asset.asset) :
    actions.length = repaid.length ∧
      funded.receivedUsd.val = ((repaid.zip actions).map (fun pair =>
        recvLeg pair.1.usd_wad.val pair.1.amount.val pair.2.amount.val)).sum ∧
      0 ≤ funded.receivedUsd.val ∧ funded.receivedUsd.val ≤ usdSum repaid := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, scan, _, _, _⟩ := repay_child_returns_mutations called
  have nonneg : ∀ action ∈ actions, 0 ≤ (action : Action).amount.val := by
    intro action member
    have keyMember : action.hub_asset ∈ repaid.map (fun entry => entry.hub_asset) := by
      rw [← funded_repay_batch_markets measured]
      exact List.mem_map.mpr ⟨action, member, rfl⟩
    obtain ⟨entry, presentInPlan, key⟩ := List.mem_map.mp keyMember
    let value := PoolSupplyHost.actionVal call.address (poolAction action)
    have present : value ∈ repayArgumentValues call actions := List.mem_map.mpr ⟨action, member, rfl⟩
    have decoded := PoolSupplyHost.decode_canonical_action call.address call.addressId
      (poolAction action) (by simpa only [poolAction, key] using addressRoundTrip entry presentInPlan)
    exact PoolSupplyHost.repay_scan_nonnegative scan value present (poolAction action) decoded
  simpa using funded_repay_batch_credit measured planDomain nonneg

/-- On acceptance, the Pool's own amount gate supplies receipt
nonnegativity. The returned credit is the sum of the per-leg floor or
cap applied to the same actions the Pool received. -/
theorem funded_liquidation_repay_exact_credit
    {call check payer env account ctx offered before repaid gate credit updated cache after}
    (ran : invokeFundedLiquidationRepay call check payer env account ctx offered before repaid gate =
      .ok ((credit, updated, cache), after))
    (planDomain : ∀ entry ∈ repaid, 0 < (entry : RepayEntry).amount.val ∧ 0 ≤ entry.usd_wad.val)
    (addressRoundTrip : ∀ entry ∈ repaid,
      call.addressId (call.address (entry : RepayEntry).hub_asset.asset) = some entry.hub_asset.asset) :
    ∃ actions funded mutations,
      fundRepayBatch call check env payer account offered ⟨before, ctx, 0#i128⟩ repaid gate =
        .ok (actions, funded) ∧
      invokeRepay call payer env account funded.cache .LiqRepay funded.ledger actions =
        .ok ((mutations, updated, cache), after) ∧
      actions.length = repaid.length ∧
      (credit.val = ((repaid.zip actions).map (fun pair =>
        recvLeg pair.1.usd_wad.val pair.1.amount.val pair.2.amount.val)).sum) ∧
      0 ≤ credit.val ∧ credit.val ≤ usdSum repaid := by
  obtain ⟨actions, funded, mutations, measured, settled, creditEq⟩ :=
    funded_liquidation_repay_uses_funding ran
  have child := settled
  unfold invokeRepay at child
  obtain ⟨⟨returned, next⟩, called, _⟩ := exceptSucceeded child
  obtain ⟨length, exactCredit, minimum, maximum⟩ := funded_pool_credit_bounds measured called planDomain addressRoundTrip
  exact ⟨actions, funded, mutations, measured, settled, length, by simpa [creditEq] using exactCredit,
    by simpa [creditEq] using minimum, by simpa [creditEq] using maximum⟩

/-- An error restores the ledger from before the first transfer, even
when the Pool child or the Controller merge rejects after funding. -/
theorem funded_liquidation_repay_rolls_back {call check payer env account ctx offered before repaid error}
    (failed : invokeFundedLiquidationRepay call check payer env account ctx offered before repaid =
      .error error) :
    Transaction.step (invokeFundedLiquidationRepay call check payer env account ctx offered) before repaid =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

end LendingVerification.ControllerRepayHost
