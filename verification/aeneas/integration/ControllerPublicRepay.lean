import ControllerLiquidationHost
import ControllerSupplySdk

namespace LendingVerification.ControllerPublicRepay

open Aeneas.Std SorobanLean.Host ControllerSupplyHost ControllerRepayHost
open PoolSupplyHost (SupplyError exceptSucceeded exceptUnmap)
open SorobanLean.Wasm (Trap)
open ControllerLiquidationHost (checkCreditListingFlag liquidationRepayUsageExit
  persistCreditUsageRows encodePositionRows debtPositionVal)

structure RepayArgs where
  caller : StellarAsset.Address
  accountId : U64
  payments : List RuntimeVal

def decodeRepayArgs (objects : GuestObjects.Table) :
    List GuestObjects.Word → Except Trap RepayArgs
  | [caller, account, payments] => do
    let .ok callerValue := GuestInt256.decode objects caller | throw sdkArgumentError
    let .ok sender := StellarAsset.address callerValue | throw sdkArgumentError
    let .ok (.u64 accountId) := GuestInt256.decode objects account | throw sdkArgumentError
    let .ok elements := GuestObjects.readVector objects payments | throw sdkArgumentError
    return ⟨sender, ⟨accountId⟩, elements⟩
  | _ => .error GuestCall.invalidAction

def RepayArgs.invocation (controller : GuestLedger.Context) (args : RepayArgs) :
    Auth.Invocation RuntimeVal :=
  ⟨controller.contractId, "repay", [args.caller.value, .u64 args.accountId.bv, .vector args.payments]⟩

/-- Ordinary repayment uses the caller's funds and the borrower's debt.
There is no owner-or-delegate gate for the payer. -/
noncomputable def prepareRepay (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (env : Env) (args : RepayArgs) (before : GuestLedger.State) :
    Except Trap (ExistingSupplyAccount × List Payment × GuestLedger.State) := do
  let authorized ← authorize (PoolSupplyHost.pushAuthFrame before (args.invocation controller)) args.caller
  if ← sessionFlag controller authorized .temporary "FlashLoanOngoing" then throw (.hostError 0 400)
  if args.payments.isEmpty then throw (.hostError 0 16)
  let (_, decoded) ← ControllerSupplySdk.collectPayments env call.addressId args.payments [] []
  let rows ← aggregateSupply env decoded
  let (account, read) ← loadRepayAccount controller nftAt
    (GuestLedger.commitStorageFrame authorized.store) args.accountId
  checkConfiguredPool controller call.pool read
  return (account, rows, { authorized with store := GuestLedger.startStorageFrame read })

theorem public_repay_admission_reads_debt_only
    (ran : prepareRepay controller nftAt call authorize env args before = .ok (account, payments, admitted)) :
    ∃ (authorized : GuestLedger.State) (read : GuestLedger.Store) (decoded : List Payment),
      authorize (PoolSupplyHost.pushAuthFrame before (args.invocation controller)) args.caller = .ok authorized ∧
      sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false ∧
      args.payments.mapM (decodeSdkPayment call.addressId) = .ok decoded ∧
      aggregateSupply env decoded = .ok payments ∧
      loadRepayAccount controller nftAt (GuestLedger.commitStorageFrame authorized.store) args.accountId =
        .ok (account, read) ∧
      checkConfiguredPool controller call.pool read = .ok () ∧
      account.positions = [] ∧ admitted = { authorized with store := GuestLedger.startStorageFrame read } := by
  unfold prepareRepay at ran
  obtain ⟨authorized, auth, ran⟩ := exceptSucceeded ran
  obtain ⟨flash, flag, ran⟩ := exceptSucceeded ran
  cases flash
  · simp only [Bool.false_eq_true, ite_false] at ran
    by_cases empty : args.payments.isEmpty = true
    · rw [ite_eq_left empty] at ran
      contradiction
    · rw [ite_eq_right empty] at ran
      obtain ⟨⟨_, decoded⟩, collected, ran⟩ := exceptSucceeded ran
      obtain ⟨_, grouped, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨_, read⟩, loaded, ran⟩ := exceptSucceeded ran
      obtain ⟨⟨⟩, configured, ran⟩ := exceptSucceeded ran
      cases ran
      obtain ⟨suffix, decodedRows, order⟩ := ControllerSupplySdk.collected_payments_come_from_sdk_vector collected
      have canonical : suffix = decoded := by simpa using order.symm
      subst suffix
      exact ⟨authorized, read, decoded, auth, flag, decodedRows, grouped, loaded, configured,
        (loaded_repay_account_effects loaded).1, rfl⟩
  · contradiction

def fundRepayPayment (controller : GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (payer : StellarAsset.Address)
    (account : ExistingSupplyAccount) (before : GuestLedger.State) (payment : Payment) :
    Except SupplyError (Action × GuestLedger.State) := do
  let (key, requested) := payment
  let market : PoolSupplyHost.Key := ⟨key.hub_id, key.asset⟩
  let admitted ← (checkCreditListingFlag controller call.address account.spoke false
    (GuestLedger.commitStorageFrame before.store) key).mapError .boundary
  let debt ← (readRepayPosition call.address account market).mapError .boundary
  let token ← (PoolSupplyHost.resolveSac call.address call.tokens market).mapError .boundary
  let (received, after) ← (measureSacReceipt call.address token authorize
    { before with store := GuestLedger.startStorageFrame admitted } payer
    call.pool.contractId market requested).mapError .boundary
  return (⟨⟨debt.scaled_amount⟩, received, payment.1⟩, after)

theorem funded_public_repay_payment_exact {controller call authorize payer account before payment action after}
    (ran : fundRepayPayment controller call authorize payer account before payment = .ok (action, after)) :
    let market : PoolSupplyHost.Key := ⟨payment.1.hub_id, payment.1.asset⟩
    ∃ (admitted : GuestLedger.Store) (debt : controller_aeneas.types.DebtPositionRaw)
      (token : GuestLedger.Context) (pre post : BitVec 128)
      (read : GuestLedger.State) (sent : RuntimeVal × GuestLedger.State),
      checkCreditListingFlag controller call.address account.spoke false
        (GuestLedger.commitStorageFrame before.store) payment.1 = .ok admitted ∧
      readRepayPosition call.address account market = .ok debt ∧
      PoolSupplyHost.resolveSac call.address call.tokens market = .ok token ∧
      PoolSupplyHost.callSac token { before with store := GuestLedger.startStorageFrame admitted }
        "balance" [.contractAddress call.pool.contractId] authorize = .ok (.int128 .signed pre, read) ∧
      PoolSupplyHost.callSac token read "transfer"
        [payer.value, .contractAddress call.pool.contractId, .int128 .signed payment.2.bv] authorize = .ok sent ∧
      PoolSupplyHost.callSac token sent.2 "balance" [.contractAddress call.pool.contractId] authorize =
        .ok (.int128 .signed post, after) ∧
      action.hub_asset = payment.1 ∧ action.position.scaled_amount = debt.scaled_amount ∧
      action.amount.val = post.toInt - pre.toInt := by
  unfold fundRepayPayment at ran
  obtain ⟨admitted, flags, ran⟩ := exceptSucceeded ran
  obtain ⟨debt, held, ran⟩ := exceptSucceeded ran
  obtain ⟨token, resolved, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, measured, ran⟩ := exceptSucceeded ran
  cases ran
  obtain ⟨pre, post, read, sent, beforeBalance, transfer, afterBalance, _, delta⟩ :=
    sac_measurement_reads_balances (exceptUnmap measured)
  exact ⟨admitted, debt, token, pre, post, read, sent, exceptUnmap flags, exceptUnmap held,
    exceptUnmap resolved, beforeBalance, transfer, afterBalance, rfl, rfl, delta⟩

def fundRepayPayments (controller : GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (payer : StellarAsset.Address) (account : ExistingSupplyAccount) :
    GuestLedger.State → List Payment → Except SupplyError (List Action × GuestLedger.State)
  | before, [] => .ok ([], before)
  | before, payment :: tail => do
    let (action, next) ← fundRepayPayment controller call authorize payer account before payment
    let (actions, after) ← fundRepayPayments controller call authorize payer account next tail
    return (action :: actions, after)

theorem repay_funding_follows_payment_order {controller call authorize payer account before payments actions after}
    (ran : fundRepayPayments controller call authorize payer account before payments = .ok (actions, after)) :
    ∃ trace : List (GuestLedger.State × GuestLedger.State),
      List.Forall₂ (fun (leg : Payment × Action) (states : GuestLedger.State × GuestLedger.State) =>
        fundRepayPayment controller call authorize payer account states.1 leg.1 = .ok (leg.2, states.2))
        (payments.zip actions) trace ∧
      (trace.map Prod.fst) ++ [after] = before :: trace.map Prod.snd ∧ actions.length = payments.length := by
  induction payments generalizing before actions after with
  | nil =>
    change Except.ok ([], before) = .ok (actions, after) at ran
    cases ran
    exact ⟨[], .nil, rfl, rfl⟩
  | cons payment tail ih =>
    rw [fundRepayPayments] at ran
    obtain ⟨⟨action, next⟩, funded, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨actions', last⟩, rest, ran⟩ := exceptSucceeded ran
    cases ran
    obtain ⟨trace, paired, chained, count⟩ := ih rest
    exact ⟨(before, next) :: trace, .cons funded paired, congrArg (before :: ·) chained, congrArg Nat.succ count⟩

theorem repay_funding_preserves_pool_rows {controller call authorize payer account before payments actions after view}
    (ran : fundRepayPayments controller call authorize payer account before payments = .ok (actions, after))
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize) :
    PoolSupplyHost.PoolRowsPreserved view call.address before after := by
  induction payments generalizing before actions after with
  | nil =>
    change Except.ok ([], before) = .ok (actions, after) at ran
    cases ran
    exact fun _ => ⟨rfl, rfl⟩
  | cons payment tail ih =>
    rw [fundRepayPayments] at ran
    obtain ⟨⟨action, next⟩, funded, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨_, _⟩, rest, ran⟩ := exceptSucceeded ran
    cases ran
    obtain ⟨admitted, _, _, _, _, _, _, flags, _, _, balanceBefore, transfer, balanceAfter, _, _, _⟩ :=
      funded_public_repay_payment_exact funded
    have listing : PoolSupplyHost.PoolRowsPreserved view call.address before
        { before with store := GuestLedger.startStorageFrame admitted } := by
      apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
      intro slot _ _
      rw [GuestLedger.commit_untouched_storage]
      exact ControllerLiquidationHost.check_credit_listing_preserves_values flags slot
    have first := PoolSupplyHost.sac_balance_preserves_pool_rows
      (ctx := view) (address := call.address) (who := .contract call.pool.contractId) balanceBefore
    have second := PoolSupplyHost.sac_transfer_preserves_pool_rows
      (ctx := view) (address := call.address) (receiver := .contract call.pool.contractId) transfer authFrame
    have third := PoolSupplyHost.sac_balance_preserves_pool_rows
      (ctx := view) (address := call.address) (who := .contract call.pool.contractId) balanceAfter
    exact listing.trans (first.trans (second.trans (third.trans (ih rest))))

abbrev UsageState := GuestLedger.Store × UsageBuffer

def ordinaryRepayDelta (address : Nat → RuntimeVal) (leg : RepaymentLeg) : RuntimeVal :=
  let (action, mutation) := leg
  .vector [.u32 3, .u32 action.hub_asset.hub_id.bv, address action.hub_asset.asset,
    .int128 .signed mutation.position.scaled_amount.bv,
    .int128 .signed mutation.market_index.borrow_index.bv, .int128 .signed mutation.actual_amount.bv]

/-- Persist the debt-only finalization, keeping the account and its NFT
even when the last debt is repaid. -/
def finalizeRepay (controller : GuestLedger.Context) (address : Nat → RuntimeVal) (args : RepayArgs)
    (metadata : ExistingSupplyAccount) (legs : List RepaymentLeg)
    (poolLedger : GuestLedger.State) (merged : RepaymentMergeState UsageState) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let usage ← (persistCreditUsageRows controller address metadata.spoke (merged.usage.2.map Prod.snd)
    merged.usage.1).mapError .storage
  let rows ← (encodePositionRows address debtPositionVal merged.borrower.borrow_positions).mapError .boundary
  let stored ← (writeAccountPositionMap controller.storage usage (borrowPositionsKey args.accountId) rows)
    |>.mapError .storage
  let renewed ← (renewAccountPositionKeys controller stored args.accountId).mapError .storage
  let events := if legs.isEmpty then poolLedger.events else poolLedger.events.push
    ⟨controller.contractId, supplyBatchTopics, positionBatchData args.accountId metadata.owner.value
      metadata.spoke metadata.mode [] (legs.map (ordinaryRepayDelta address)), false⟩
  let (word, objects) ← (GuestInt256.encode poolLedger.objects .void).mapError .boundary
  return (word, closePoolFrame { poolLedger with store := GuestLedger.startStorageFrame renewed, events, objects })

theorem finalized_public_repay_writes_debt
    (ran : finalizeRepay controller address args metadata legs poolLedger merged = .ok (word, final)) :
    ∃ rows objects,
      encodePositionRows address debtPositionVal merged.borrower.borrow_positions = .ok rows ∧
      GuestInt256.encode poolLedger.objects .void = .ok (word, objects) ∧ final.objects = objects ∧
      (let committed := GuestLedger.commitStorageFrame final.store
       let debtSlot := controller.storage.slot .persistent (borrowPositionsKey args.accountId)
       Storage.valueAt committed debtSlot = positionMapValue rows ∧
       ∀ slot, slot ≠ debtSlot → Storage.valueAt committed slot =
         spokeUsageValueAfter controller address metadata.spoke slot
           (Storage.valueAt merged.usage.1 slot) (merged.usage.2.map Prod.snd)) ∧
      final.events = if legs.isEmpty then poolLedger.events else poolLedger.events.push
        ⟨controller.contractId, supplyBatchTopics, positionBatchData args.accountId metadata.owner.value
          metadata.spoke metadata.mode [] (legs.map (ordinaryRepayDelta address)), false⟩ := by
  unfold finalizeRepay at ran
  obtain ⟨usage, writtenUsage, ran⟩ := exceptSucceeded ran
  obtain ⟨rows, encodedRows, ran⟩ := exceptSucceeded ran
  obtain ⟨stored, writtenRows, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewedKeys, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, objects⟩, encoded, ran⟩ := exceptSucceeded ran
  cases ran
  have positionWrite := write_account_position_map_exact (exceptUnmap writtenRows)
  have renewal := renew_account_position_keys_preserves_values (exceptUnmap renewedKeys)
  refine ⟨rows, objects, exceptUnmap encodedRows, exceptUnmap encoded, rfl, ?_, rfl⟩
  simp only [closePoolFrame, PoolSupplyHost.popSignedFrame, GuestLedger.commit_untouched_storage]
  exact ⟨(renewal _).trans positionWrite.1, fun slot other =>
    (renewal slot).trans ((positionWrite.2 slot other).trans
      (persisted_spoke_usage_batch_values (exceptUnmap writtenUsage) slot))⟩

noncomputable def invokePublicRepay (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (env : Env) (before : GuestLedger.State)
    (wire : List GuestObjects.Word) : Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let args ← (decodeRepayArgs before.objects wire).mapError .boundary
  let (metadata, payments, admitted) ← (prepareRepay controller nftAt call authorize env args before)
    |>.mapError .boundary
  let (actions, funded) ← fundRepayPayments controller call authorize args.caller metadata admitted payments
  let (returned, poolLedger) ← invokeRepayChild call args.caller funded actions
  let mutations ← decodeRepayReturn actions.length returned
  let account ← (decodeLoadedControllerAccount call.addressId metadata).mapError .boundary
  let legs := actions.zip mutations
  let merged ← legs.foldlM (mergeRepaymentLegWithUsage env (liquidationRepayUsageExit controller call.address env))
    ⟨account, ⟨env, [], []⟩, (GuestLedger.commitStorageFrame poolLedger.store, [])⟩
  finalizeRepay controller call.address args metadata legs poolLedger merged

/-- The mandatory loader's first rejection escapes the public Repay
entry before any funding and restores the transaction-entry state. -/
theorem public_repay_account_load_failure_rolls_back
    (decoded : decodeRepayArgs before.objects wire = .ok args)
    (auth : authorize (PoolSupplyHost.pushAuthFrame before (args.invocation controller)) args.caller = .ok authorized)
    (flash : sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false)
    (nonempty : args.payments.isEmpty = false)
    (collected : ControllerSupplySdk.collectPayments env call.addressId args.payments [] [] =
      .ok (collectedRows, payments))
    (grouped : aggregateSupply env payments = .ok rows)
    (rejected : loadRepayAccount controller nftAt (GuestLedger.commitStorageFrame authorized.store)
      args.accountId = .error error) :
    Transaction.step (invokePublicRepay controller nftAt call authorize env) before wire =
      (.error (.boundary error), before) := by
  apply Transaction.step_error
  simp [invokePublicRepay, decoded, prepareRepay, auth, flash, nonempty, collected,
    grouped, rejected, Except.mapError, Bind.bind, Except.bind]

/-- A Pool child rejection after Controller funding wins over decoding
the Pool result and Controller writeback. Rollback includes the funding
transfers as well as any successful Pool legs. -/
theorem public_repay_pool_error_rolls_back
    {controller nftAt call authorize env before wire args metadata payments admitted actions funded error}
    (decoded : decodeRepayArgs before.objects wire = .ok args)
    (prepared : prepareRepay controller nftAt call authorize env args before =
      .ok (metadata, payments, admitted))
    (funding : fundRepayPayments controller call authorize args.caller metadata admitted payments =
      .ok (actions, funded))
    (rejected : invokeRepayChild call args.caller funded actions = .error error) :
    Transaction.step (invokePublicRepay controller nftAt call authorize env) before wire =
      (.error error, before) := by
  apply Transaction.step_error
  simp [invokePublicRepay, decoded, prepared, funding, rejected, Except.mapError, Bind.bind, Except.bind]

/-- The public model settles the caller's measured payments through Pool
Repay, then applies the returned debt and usage debits and publishes the
same mutations. Any rejection restores the transaction-entry state. -/
theorem public_repay_settlement_or_rollback
    (controller : GuestLedger.Context) (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : PoolCall) (authorize : StellarAsset.Authorize) (env : Env)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) (tracked : PoolSupplyHost.Key → Prop)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (roundTrip : ∀ asset, call.addressId (call.address asset) = some asset)
    (covered : PoolSupplyHost.MarketParamsCovered (PoolSupplyHost.marketAccountingView call.pool.storage)
      call.address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant
      (PoolSupplyHost.marketAccountingView call.pool.storage) call.info.timestamp call.address call.addressId
      (GuestLedger.commitStorageFrame before.store) key) :
    match Transaction.step (invokePublicRepay controller nftAt call authorize env) before wire with
    | (.error _, final) => final = before
    | (.ok word, final) =>
      ∃ (args : RepayArgs) (metadata : ExistingSupplyAccount) (payments : List Payment)
        (admitted funded poolLedger : GuestLedger.State) (actions : List Action)
        (returned : GuestObjects.Word × GuestObjects.Table) (mutations : List MutationResult)
        (account : Account) (merged : RepaymentMergeState UsageState) (rows : GuestMap.Entries)
        (settlements : List (PoolSupplyHost.StagedRepayLeg × GuestLedger.State)),
        let legs := actions.zip mutations
        let exit := liquidationRepayUsageExit controller call.address env
        decodeRepayArgs before.objects wire = .ok args ∧
        prepareRepay controller nftAt call authorize env args before = .ok (metadata, payments, admitted) ∧
        fundRepayPayments controller call authorize args.caller metadata admitted payments = .ok (actions, funded) ∧
        invokeRepayChild call args.caller funded actions = .ok (returned, poolLedger) ∧
        decodeRepayReturn actions.length returned = .ok mutations ∧
        List.Forall₂ (fun action => PoolSupplyHost.RepaySettlement call.pool call.info call.address
          call.addressId call.tokens args.caller (poolAction action)) actions settlements ∧
        mutations = settlements.map (fun step => mutationResult step.1.outcome.mutation) ∧
        decodeLoadedControllerAccount call.addressId metadata = .ok account ∧
        legs.foldlM (mergeRepaymentLegWithUsage env exit)
          ⟨account, ⟨env, [], []⟩, (GuestLedger.commitStorageFrame poolLedger.store, [])⟩ = .ok merged ∧
        encodePositionRows call.address debtPositionVal merged.borrower.borrow_positions = .ok rows ∧
        GuestInt256.encode poolLedger.objects .void = .ok (word, final.objects) ∧
        (let committed := GuestLedger.commitStorageFrame final.store
         let debtSlot := controller.storage.slot .persistent (borrowPositionsKey args.accountId)
         Storage.valueAt committed debtSlot = positionMapValue rows ∧
         ∀ slot, slot ≠ debtSlot → Storage.valueAt committed slot =
           spokeUsageValueAfter controller call.address metadata.spoke slot
             (Storage.valueAt merged.usage.1 slot) (merged.usage.2.map Prod.snd)) ∧
        final.events = if legs.isEmpty then poolLedger.events else poolLedger.events.push
          ⟨controller.contractId, supplyBatchTopics, positionBatchData args.accountId metadata.owner.value
            metadata.spoke metadata.mode [] (legs.map (ordinaryRepayDelta call.address)), false⟩ := by
  cases run : invokePublicRepay controller nftAt call authorize env before wire with
  | error error => rw [Transaction.step_error _ _ _ _ run]
  | ok outcome =>
    obtain ⟨word, final⟩ := outcome
    rw [Transaction.step_ok _ _ _ _ _ run]
    unfold invokePublicRepay at run
    obtain ⟨args, decoded, run⟩ := exceptSucceeded run
    obtain ⟨⟨metadata, payments, admitted⟩, prepared, run⟩ := exceptSucceeded run
    obtain ⟨⟨actions, funded⟩, paid, run⟩ := exceptSucceeded run
    obtain ⟨⟨returned, poolLedger⟩, pool, run⟩ := exceptSucceeded run
    obtain ⟨mutations, response, run⟩ := exceptSucceeded run
    obtain ⟨account, typed, run⟩ := exceptSucceeded run
    obtain ⟨merged, recorded, finalized⟩ := exceptSucceeded run
    obtain ⟨authorized, read, _, auth, _, _, _, loaded, _, _, shape⟩ :=
      public_repay_admission_reads_debt_only (exceptUnmap prepared)
    have admission : PoolSupplyHost.PoolRowsPreserved (PoolSupplyHost.marketAccountingView call.pool.storage)
        call.address before admitted := by
      apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
      intro slot _ _
      rw [shape, GuestLedger.commit_untouched_storage]
      exact ((loaded_repay_account_effects loaded).2.2 slot).trans (by rw [authFrame _ _ _ auth]; rfl)
    have funding := admission.trans (repay_funding_preserves_pool_rows paid authFrame)
    obtain ⟨settlements, paired, exactMutations⟩ := repay_child_accounts_settlements tracked pool response roundTrip
      (covered.of_params_frame fun key => (funding key).1) (fun key member => funding.invariant (healthy key member))
    obtain ⟨rows, _, packed, encoded, objects, stored, published⟩ := finalized_public_repay_writes_debt finalized
    exact ⟨args, metadata, payments, admitted, funded, poolLedger, actions, returned, mutations, account,
      merged, rows, settlements, exceptUnmap decoded, exceptUnmap prepared, paid, pool, response,
      paired, exactMutations, exceptUnmap typed,
      recorded, packed, by simpa only [objects] using encoded, stored, published⟩

end LendingVerification.ControllerPublicRepay
