import ControllerRepayHost
import ControllerAeneas.Proofs.WithdrawSettlement
import ControllerSupplyMarkets
import ControllerSupplyCreation
import SupplyPriceAggregator

namespace LendingVerification.ControllerLiquidationHost

open Aeneas Aeneas.Std SorobanLean.Host
open ControllerRepayHost
open PoolSupplyHost (SupplyError exceptSucceeded)
open ControllerSupplyHost (accountKey supplyPositionsKey borrowPositionsKey positionKey supplyPositionVal
  positionMapValue writeAccountPositionMap write_account_position_map_exact
  renewAccountPositionKeys renew_account_position_keys_preserves_values UsageRow UsageBuffer)
open ControllerAeneas.Proofs

abbrev Plan := controller_aeneas.positions.liquidation.math.LiquidationPlan
abbrev PositionKey := controller_aeneas.types.HubAssetKey
abbrev Seizure := controller_aeneas.types.SeizeEntry
abbrev FeeEntry := controller_aeneas.types.PoolSeizeEntry
abbrev Totals := controller_aeneas.risk.totals.AccountRiskTotals

abbrev AssetSeizureEntry := controller_aeneas.types.PoolWithdrawEntry

def assetSeizureValues (call : PoolCall) (entries : List AssetSeizureEntry) : List RuntimeVal :=
  entries.map fun entry =>
    PoolSupplyHost.withdrawEntryVal call.address ⟨poolAction entry.action, entry.protocol_fee⟩

theorem asset_seizure_arguments_decode (call : PoolCall) (entries : List AssetSeizureEntry)
    (addressRoundTrip : ∀ entry ∈ entries,
      call.addressId (call.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset) :
    (assetSeizureValues call entries).mapM (PoolSupplyHost.decodeWithdrawEntry call.addressId) =
      some (entries.map fun entry => ⟨poolAction entry.action, entry.protocol_fee⟩) := by
  induction entries with
  | nil => rfl
  | cons entry rest ih =>
    have decoded := PoolSupplyHost.decode_canonical_withdraw_entry call.address call.addressId
      ⟨poolAction entry.action, entry.protocol_fee⟩ (addressRoundTrip entry (by simp))
    have tail := ih (fun row member => addressRoundTrip row (List.mem_cons_of_mem _ member))
    simp only [assetSeizureValues] at tail ⊢
    simp [decoded, tail]

/-- Enter the owner-only Pool Withdraw endpoint and decode its gross mutations. -/
def invokeWithdrawChild (call : PoolCall) (receiver : StellarAsset.Address) (liquidation : Bool)
    (before : GuestLedger.State) (entries : List AssetSeizureEntry) :
    Except SupplyError (List MutationResult × GuestLedger.State) := do
  let values := assetSeizureValues call entries
  let (wire, objects) ← (GuestInt256.encode before.objects (.vector values)).mapError .boundary
  let opened := PoolSupplyHost.pushAuthFrame { before with objects := objects }
    ⟨call.pool.contractId, "withdraw", [receiver.value, .bool liquidation, .vector values]⟩
  let (returned, after) ← PoolSupplyHost.invokeWithdrawOnLedger call.pool call.info call.address
    call.addressId call.tokens receiver liquidation ⟨opened.auth, opened.objects⟩ opened wire
  let mutations ← decodePoolMutationReturn entries.length returned
  return (mutations, closePoolFrame after)

def invokeAssetSeizureChild (call : PoolCall) (liquidator : StellarAsset.Address) :=
  invokeWithdrawChild call liquidator true

theorem withdraw_child_returns_mutations
    {call receiver liquidation before entries mutations after}
    (ran : invokeWithdrawChild call receiver liquidation before entries = .ok (mutations, after)) :
    ∃ (opened : GuestLedger.State) (checked : GuestAuth.State) (renewed : GuestLedger.State)
      (legs : List (PoolSupplyHost.Mutation × PoolSupplyHost.Snapshot)) (scanned : GuestLedger.State)
      (returned : GuestObjects.Word × GuestObjects.Table),
      opened.store = before.store ∧
      PoolSupplyHost.authorizeOwner call.pool.storage (GuestLedger.commitStorageFrame opened.store)
        ⟨opened.auth, opened.objects⟩ = .ok checked ∧
      PoolSupplyHost.renewPoolSupplyInstance call.pool
        { opened with auth := checked.auth, objects := checked.objects } = .ok renewed ∧
      PoolSupplyHost.scanWithdrawLedger call.pool call.info call.address call.addressId call.tokens
        receiver liquidation [] renewed (assetSeizureValues call entries) = .ok (legs, scanned) ∧
      mutations = legs.map (mutationResult ∘ Prod.fst) ∧
      legs.length = entries.length ∧
      after = closePoolFrame (PoolSupplyHost.publishSupplyBatch call.pool call.address
        { scanned with objects := returned.2 } legs (GuestLedger.commitStorageFrame scanned.store)) := by
  unfold invokeWithdrawChild at ran
  obtain ⟨⟨wire, objects⟩, encoded, ran⟩ := exceptSucceeded ran
  let opened := PoolSupplyHost.pushAuthFrame { before with objects := objects }
    ⟨call.pool.contractId, "withdraw", [receiver.value, .bool liquidation, .vector (assetSeizureValues call entries)]⟩
  change (do
    let (returned, after) ← PoolSupplyHost.invokeWithdrawOnLedger call.pool call.info call.address
      call.addressId call.tokens receiver liquidation ⟨opened.auth, opened.objects⟩ opened wire
    let mutations ← decodePoolMutationReturn entries.length returned
    return (mutations, closePoolFrame after)) = .ok (mutations, after) at ran
  obtain ⟨⟨returned, committed⟩, called, ran⟩ := exceptSucceeded ran
  obtain ⟨decoded, decodedOk, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, closed⟩ := ran
  obtain ⟨values, checked, renewed, legs, scanned, args, owner, renewal, scan, count, result, state⟩ :=
    PoolSupplyHost.withdraw_commits_mutations called
  have decodedArgs := PoolSupplyHost.encoded_vector_decodes before.objects objects
    (assetSeizureValues call entries) wire (PoolSupplyHost.exceptUnmap encoded)
  have valuesEq : values = assetSeizureValues call entries := by
    simpa [PoolSupplyHost.readBatchArgument, opened, PoolSupplyHost.pushAuthFrame, decodedArgs,
      Bind.bind, Except.bind, Pure.pure, Except.pure] using args.symm
  subst values
  have countEq : legs.length = entries.length := by simpa [assetSeizureValues] using count
  have expected := decode_encoded_pool_mutations result (by simpa only [List.length_map] using countEq)
  have same := Except.ok.inj (decodedOk.symm.trans expected)
  exact ⟨opened, checked, renewed, legs, scanned, returned, rfl, owner, renewal, scan,
    by simpa only [List.map_map] using same, countEq, closed.symm.trans (congrArg closePoolFrame state)⟩

/-- Normal withdrawal and asset seizure share the same ordered Pool evidence.
Each payment is tied to the typed request decoded by the child. -/
theorem withdraw_child_accounts_payments
    {call receiver liquidation before entries mutations after view}
    (projection : PoolSupplyHost.MarketAccountingProjection call.pool.storage view)
    (tracked : PoolSupplyHost.Key → Prop)
    (ran : invokeWithdrawChild call receiver liquidation before entries = .ok (mutations, after))
    (identity : ∀ entry ∈ entries,
      call.addressId (call.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset)
    (covers : (∀ entry ∈ entries, tracked (poolAction entry.action).hub_asset) ∨
      PoolSupplyHost.MarketParamsCovered view call.address tracked (GuestLedger.commitStorageFrame before.store))
    (healthy : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant view
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame before.store) key) :
    ∃ payments : List (PoolSupplyHost.StagedWithdrawLeg × GuestLedger.State),
      mutations = payments.map (fun payment => mutationResult payment.1.outcome.mutation) ∧
      List.Forall₂ (fun entry => PoolSupplyHost.WithdrawPaymentFor call.pool call.address call.tokens
        receiver liquidation ⟨poolAction entry.action, entry.protocol_fee⟩) entries payments := by
  obtain ⟨opened, checked, renewed, _, _, _, store, _, renewal, scan, returned, _, _⟩ :=
    withdraw_child_returns_mutations ran
  have footprint (covered : ∀ entry ∈ entries, tracked (poolAction entry.action).hub_asset)
      {value} (member : value ∈ assetSeizureValues call entries)
      {entry} (decoded : PoolSupplyHost.decodeWithdrawEntry call.addressId value = some entry) :
      tracked entry.action.hub_asset := by
    obtain ⟨original, listed, rfl⟩ := List.mem_map.mp member
    rw [PoolSupplyHost.decode_canonical_withdraw_entry _ _ _ (identity original listed)] at decoded
    exact (Option.some.inj decoded) ▸ covered original listed
  have ready := fun key member =>
    PoolSupplyHost.instance_renewal_preserves_market_in_view projection renewal
      (by simpa only [store] using healthy key member)
  have readable : (∀ value ∈ assetSeizureValues call entries, ∀ entry,
      PoolSupplyHost.decodeWithdrawEntry call.addressId value = some entry → tracked entry.action.hub_asset) ∨
      PoolSupplyHost.MarketParamsCovered view call.address tracked (GuestLedger.commitStorageFrame renewed.store) :=
    covers.imp (fun covered _ mem _ eq => footprint covered mem eq)
    (fun covered => PoolSupplyHost.instance_renewal_preserves_params_in_view projection renewal
      (by simpa only [store] using covered))
  obtain ⟨⟨payments, ordered, rfl⟩, _⟩ :=
    PoolSupplyHost.withdraw_scan_accounts_payments projection tracked scan readable ready
  refine ⟨payments, by simpa [List.map_map, Function.comp_def] using returned, ?_⟩
  rw [assetSeizureValues, List.forall₂_map_left_iff] at ordered
  have relate {requests : List AssetSeizureEntry}
      {leaves : List (PoolSupplyHost.StagedWithdrawLeg × GuestLedger.State)}
      (pairs : List.Forall₂ (fun req payment =>
        PoolSupplyHost.WithdrawPayment call.pool call.address call.addressId call.tokens receiver liquidation
          (PoolSupplyHost.withdrawEntryVal call.address ⟨poolAction req.action, req.protocol_fee⟩) payment)
        requests leaves)
      (roundTrip : ∀ req ∈ requests,
        call.addressId (call.address req.action.hub_asset.asset) = some req.action.hub_asset.asset) :
      List.Forall₂ (fun req => PoolSupplyHost.WithdrawPaymentFor call.pool call.address call.tokens
        receiver liquidation ⟨poolAction req.action, req.protocol_fee⟩) requests leaves := by
    induction pairs with
    | nil => exact .nil
    | @cons req payment reqs rest head _ ih =>
      obtain ⟨entry, decoded, evidence⟩ := head
      rw [PoolSupplyHost.decode_canonical_withdraw_entry _ _ _ (roundTrip req (by simp))] at decoded
      cases Option.some.inj decoded
      exact .cons evidence (ih fun req mem => roundTrip req (List.mem_cons_of_mem _ mem))
  exact relate ordered identity

/-- The modeled Pool child returns the gross amounts in the Controller's
request order. Each token payout is bounded by the matching request, with
the exact difference between gross and net accounted for by the fee. -/
theorem asset_seizure_child_payment_bounds
    {call liquidator before entries mutations after} (tracked : PoolSupplyHost.Key → Prop)
    (ran : invokeAssetSeizureChild call liquidator before entries = .ok (mutations, after))
    (identity : ∀ entry ∈ entries,
      call.addressId (call.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset)
    (covers : ∀ entry ∈ entries, tracked (poolAction entry.action).hub_asset)
    (healthy : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame before.store) key) :
    ∃ payments : List (PoolSupplyHost.StagedWithdrawLeg × GuestLedger.State),
      mutations = payments.map (fun payment => mutationResult payment.1.outcome.mutation) ∧
      List.Forall₂ (fun entry payment =>
        PoolSupplyHost.payWithdraw call.pool call.address call.tokens liquidator
          ⟨poolAction entry.action, entry.protocol_fee⟩ payment.1 = .ok payment.2 ∧
        0 ≤ payment.1.outcome.net_transfer.val ∧
        payment.1.outcome.net_transfer.val + entry.protocol_fee.val = payment.1.outcome.mutation.actual_amount.val ∧
        payment.1.outcome.net_transfer.val ≤ payment.1.outcome.mutation.actual_amount.val ∧
        payment.1.outcome.mutation.actual_amount.val ≤ entry.action.amount.val) entries payments := by
  obtain ⟨payments, returned, ordered⟩ := withdraw_child_accounts_payments .execution tracked
    (liquidation := true) ran identity (.inl covers) healthy
  refine ⟨payments, returned, ordered.imp ?_⟩
  rintro req payment ⟨paid, nonneg, net, gross, _, fee, _⟩
  exact ⟨paid, nonneg, fee rfl, net, gross⟩

theorem asset_seizure_child_failure_rolls_back {call liquidator before entries error}
    (failed : invokeAssetSeizureChild call liquidator before entries = .error error) :
    Transaction.step (fun state input => invokeAssetSeizureChild call liquidator state input)
      before entries = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

noncomputable def prepareAssetSeizureBatch (env : ControllerRepayHost.Env) (account : Account)
    (permitted : List Seizure) (ctx : Cache) : Result (Account × Cache × List AssetSeizureEntry) := do
  let iterator ← aeneas_soroban_shim.Vec.iter permitted
  controller_aeneas.positions.liquidation.apply.apply_liquidation_seizures_loop iterator env account ctx []

/-- The extracted Controller function delegates exactly the entries
constructed by this loop to the withdrawal batch boundary. -/
theorem asset_seizure_source_delegates_to_withdraw_batch
    (env : ControllerRepayHost.Env) (liquidator : aeneas_soroban_shim.Address)
    (account : Account) (permitted : List Seizure) (ctx : Cache) :
    controller_aeneas.positions.liquidation.apply.apply_liquidation_seizures env liquidator account permitted ctx =
      (do
        let (borrower, cache, entries) ← prepareAssetSeizureBatch env account permitted ctx
        let (_, updated, next) ← positions.apply_withdraw_batch env borrower liquidator
          .Liquidation .LiqSeize entries cache
        .ok (updated, next)) := by
  simp only [controller_aeneas.positions.liquidation.apply.apply_liquidation_seizures,
    prepareAssetSeizureBatch, aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Vec.iter, bind_ok]

open controller_aeneas in
/-- The extracted Transfer preparation preserves every permitted leg's
asset, native amount and protocol fee in Pool request order. -/
theorem asset_seizure_requests_exact {env account permitted ctx borrower next entries}
    (ran : prepareAssetSeizureBatch env account permitted ctx = .ok (borrower, next, entries)) :
    borrower = account ∧
      entries.map (fun entry => (entry.action.hub_asset, entry.action.amount, entry.protocol_fee)) =
        permitted.map (fun entry => (entry.hub_asset, entry.amount, entry.protocol_fee)) := by
  let request := fun (entry : AssetSeizureEntry) =>
    (entry.action.hub_asset, entry.action.amount, entry.protocol_fee)
  let seizure := fun (entry : Seizure) => (entry.hub_asset, entry.amount, entry.protocol_fee)
  suffices ∀ (rows : List Seizure) (cache : Cache) (acc : List AssetSeizureEntry),
      positions.liquidation.apply.apply_liquidation_seizures_loop rows env account cache acc =
        .ok (borrower, next, entries) →
      borrower = account ∧ entries.map request = acc.map request ++ rows.map seizure by
    exact this permitted ctx [] (by simpa [prepareAssetSeizureBatch, aeneas_soroban_shim.Vec.iter] using ran)
  intro rows
  induction rows with
  | nil =>
    intro cache acc returned
    unfold positions.liquidation.apply.apply_liquidation_seizures_loop at returned
    rw [loop] at returned
    simp [positions.liquidation.apply.apply_liquidation_seizures_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next] at returned
    obtain ⟨rfl, _, rfl⟩ := returned
    exact ⟨rfl, by simp⟩
  | cons row rest ih =>
    intro cache acc returned
    unfold positions.liquidation.apply.apply_liquidation_seizures_loop at returned
    rw [loop] at returned
    obtain ⟨step, body, returned⟩ := pl_bind_ok returned
    simp only [positions.liquidation.apply.apply_liquidation_seizures_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, bind_ok] at body
    obtain ⟨checked, _, body⟩ := pl_bind_ok body
    obtain ⟨_, _, body⟩ := pl_bind_ok body
    obtain ⟨_, _, body⟩ := pl_bind_ok body
    obtain ⟨_, _, body⟩ := pl_bind_ok body
    obtain ⟨position, _, body⟩ := pl_bind_ok body
    obtain ⟨action, prepared, body⟩ := pl_bind_ok body
    unfold positions.make_pool_action at prepared
    obtain ⟨scaled, _, sameAction⟩ := pl_bind_ok prepared
    have actionEq := Result.ok_injective sameAction
    subst action
    have stepEq : step = .cont (rest, checked,
        acc ++ [⟨⟨scaled, row.amount, row.hub_asset⟩, row.protocol_fee⟩]) := by
      symm
      simpa only [bind_ok, aeneas_soroban_shim.Vec.push_back, Result.ok.injEq] using body
    subst step
    obtain ⟨same, mapped⟩ := ih checked _ returned
    exact ⟨same, by simpa [request, seizure, List.map_append, List.append_assoc] using mapped⟩

private def feeValue (call : PoolCall) (entry : FeeEntry) : Except SupplyError RuntimeVal :=
  match entry.side with
  | .Deposit => .ok (PoolSupplyHost.feeSeizureVal call.address
      ⟨entry.hub_asset.hub_id, entry.hub_asset.asset⟩ entry.position.scaled_amount)
  | .Borrow => .error (.boundary .typeMismatch)

/-- Call the Pool only for a nonempty fee list. The frame carries the
canonical deposit-side seizure arguments. -/
def invokeCreditFeeChild (call : PoolCall) (before : GuestLedger.State) (fees : List FeeEntry) :
    Except SupplyError GuestLedger.State :=
  match fees with
  | [] => .ok before
  | _ :: _ => do
    let values ← fees.mapM (feeValue call)
    let (wire, objects) ← (GuestInt256.encode before.objects (.vector values)).mapError .boundary
    let opened := PoolSupplyHost.pushAuthFrame { before with objects := objects }
      ⟨call.pool.contractId, "seize_positions", [.vector values]⟩
    let (_, after) ← PoolSupplyHost.invokeFeeSeizuresOnLedger call.pool call.info call.address
      call.addressId ⟨opened.auth, opened.objects⟩ opened wire
    return closePoolFrame after

structure LinkedCredit where
  borrower : Account
  receiver : Account
  cache : Cache
  fees : List FeeEntry

private def settleCreditFeeBatch (call : PoolCall) (pending : LinkedCredit)
    (before : GuestLedger.State) : Except SupplyError (LinkedCredit × GuestLedger.State) := do
  let cache ←
    (if pending.fees.isEmpty then pure pending.cache else do
      let (pool, cached) ← controllerResult (context.Context.cached_pool_address pending.cache)
      unless call.address pool = .contractAddress call.pool.contractId do
        throw (.boundary GuestCall.invalidAction)
      pure cached)
  let after ← invokeCreditFeeChild call before pending.fees
  return ({ pending with cache }, after)

/-- The extracted loop prepares the accounts and exact fee vector, then
the linked Pool invocation commits the fee effect before the risk check. -/
noncomputable def applyLinkedCredit (call : PoolCall) (env : ControllerRepayHost.Env)
    (account receiver : Account) (permitted : List Seizure) (ctx : Cache)
    (before : GuestLedger.State) : Except SupplyError (LinkedCredit × GuestLedger.State) := do
  let (borrower, receiver', pending, fees) ← controllerResult
    (controller_aeneas.positions.liquidation.apply.apply_liquidation_share_credit_loop
      permitted env account receiver ctx [])
  settleCreditFeeBatch call ⟨borrower, receiver', pending, fees⟩ before

theorem linked_credit_uses_fee_entries
    {call env account receiver permitted ctx before result after}
    (ran : applyLinkedCredit call env account receiver permitted ctx before = .ok (result, after)) :
    permitted.foldlM (creditShareDebit env) account = .ok result.borrower ∧
      permitted.foldlM (appendCreditFee env) [] = .ok result.fees ∧
      (∀ fee ∈ result.fees, fee.side = .Deposit ∧ 0 < fee.position.scaled_amount.val) ∧
      invokeCreditFeeChild call before result.fees = .ok after := by
  unfold applyLinkedCredit at ran
  obtain ⟨⟨borrower, receiver', pending, fees⟩, prepared, ran⟩ := exceptSucceeded ran
  unfold settleCreditFeeBatch at ran
  obtain ⟨cache, _, ran⟩ := exceptSucceeded ran
  obtain ⟨ledger, settled, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  obtain ⟨debits, recorded⟩ := credit_loop_projections env permitted account receiver ctx []
    (controller_result_accepted prepared)
  exact ⟨debits, recorded, credit_fee_entries_deposits env permitted [] fees recorded (by simp), settled⟩

structure CreditResult where
  received : I128
  permitted : List Seizure
  borrower : Account
  receiver : Account
  riskCache : Cache
  cache : Cache
  fees : List FeeEntry
  totals : Totals
  repayments : List RepaymentLeg

def liquidationTopics : List RuntimeVal :=
  [.symbol "position".toUTF8, .symbol "liquidation".toUTF8]

def liquidationData (payer : StellarAsset.Address) (accountId : U64) (received bonus : I128) :
    RuntimeVal :=
  .map [(.symbol "account_id".toUTF8, .u64 accountId.bv),
    (.symbol "bonus_bps".toUTF8, .int128 .signed bonus.bv),
    (.symbol "liquidator".toUTF8, payer.value),
    (.symbol "repaid_usd_wad".toUTF8, .int128 .signed received.bv)]

def publishLiquidationSummary (target : Option (BitVec 256 × U64)) (payer : StellarAsset.Address)
    (received bonus : I128) (state : GuestLedger.State) : GuestLedger.State :=
  match target with
  | none => state
  | some (controller, accountId) =>
    let events := GuestEvents.record state.events controller liquidationTopics
      (liquidationData payer accountId received bonus)
    {state with events := events}

/-- The post-scaling guard reads the receiver's expected portfolio before
any Credit writes or fee reclassification. -/
abbrev CreditReceiverCheck := Account → List Seizure → GuestLedger.State →
  Except SupplyError GuestLedger.State

noncomputable def positiveCreditMarkets (env : ControllerRepayHost.Env) (entries : List Seizure) :
    Except SupplyError (List PositionKey) := do
  let markets ← entries.mapM fun entry => do
    let net ← controllerResult (controller_aeneas.positions.liquidation.apply.credited_shares env entry)
    return if 0 < net.val then some entry.hub_asset else none
  return markets.filterMap id

theorem positive_credit_markets_exact {env entries markets}
    (ran : positiveCreditMarkets env entries = .ok markets) :
    ∃ credits : List I128,
      List.Forall₂ (fun entry net =>
        controller_aeneas.positions.liquidation.apply.credited_shares env entry = .ok net)
        entries credits ∧
      markets = (entries.zip credits).filterMap (fun (entry, net) =>
        if 0 < net.val then some entry.hub_asset else none) := by
  have scan : ∀ (rows : List Seizure) (keys : List (Option PositionKey)),
      rows.mapM (fun entry => do
        let net ← controllerResult (controller_aeneas.positions.liquidation.apply.credited_shares env entry)
        return if 0 < net.val then some entry.hub_asset else none) = .ok keys →
      ∃ credits : List I128,
        List.Forall₂ (fun entry net =>
          controller_aeneas.positions.liquidation.apply.credited_shares env entry = .ok net)
          rows credits ∧
        keys = (rows.zip credits).map (fun (entry, net) =>
          if 0 < net.val then some entry.hub_asset else none) := by
    intro rows
    induction rows with
    | nil =>
      intro keys built
      cases built
      exact ⟨[], .nil, rfl⟩
    | cons entry rest ih =>
      intro keys built
      rw [List.mapM_cons] at built
      obtain ⟨key, head, built⟩ := exceptSucceeded built
      obtain ⟨tail, more, built⟩ := exceptSucceeded built
      obtain ⟨net, shares, encoded⟩ := exceptSucceeded head
      obtain ⟨credits, exactMore, tailKeys⟩ := ih tail more
      have keyExact := (Except.ok.inj encoded).symm
      have allKeys := (Except.ok.inj built).symm
      exact ⟨net :: credits, .cons (controller_result_accepted shares) exactMore,
        by rw [allKeys, keyExact, tailKeys]; rfl⟩
  unfold positiveCreditMarkets at ran
  obtain ⟨keys, built, done⟩ := exceptSucceeded ran
  obtain ⟨credits, shares, keyList⟩ := scan entries keys built
  refine ⟨credits, shares, ?_⟩
  rw [← Except.ok.inj done, keyList, List.filterMap_map]
  rfl

def newCreditMarkets (existing candidates : List RuntimeVal) : List RuntimeVal :=
  candidates.eraseDups.filter (fun key => !existing.contains key)

def checkCreditIsolation (controller : GuestLedger.Context) (call : PoolCall)
    (before : GuestLedger.State) (market : RuntimeVal) : Except SupplyError GuestLedger.State := do
  let (decimals, after) ← (ControllerSupplyMarkets.poolIsolationDecimals controller call.pool
    call.address call.addressId market before).mapError .boundary
  if decimals < 3 then throw (.boundary (.hostError 0 109))
  return after

theorem credit_isolation_exact {controller call before market after}
    (ran : checkCreditIsolation controller call before market = .ok after) :
    ∃ decimals,
      ControllerSupplyMarkets.poolIsolationDecimals controller call.pool call.address
        call.addressId market before = .ok (decimals, after) ∧ 3 ≤ decimals := by
  unfold checkCreditIsolation at ran
  obtain ⟨⟨decimals, readState⟩, read, ran⟩ := exceptSucceeded ran
  dsimp only at ran
  split at ran
  · contradiction
  · rename_i permitted
    have same := Except.ok.inj ran
    rw [← same]
    exact ⟨decimals, PoolSupplyHost.exceptUnmap read, UInt32.not_lt.mp permitted⟩

theorem credit_isolation_rejects_low_decimals {controller call before market decimals after}
    (read : ControllerSupplyMarkets.poolIsolationDecimals controller call.pool call.address
      call.addressId market before = .ok (decimals, after))
    (wholeUnit : decimals < 3) :
    checkCreditIsolation controller call before market = .error (.boundary (.hostError 0 109)) := by
  simp [checkCreditIsolation, read, wholeUnit, Bind.bind, Except.bind, Except.mapError]
  rfl

def checkCreditPositionCount (controller : GuestLedger.Context) (before : GuestLedger.State)
    (freshReceiver : Bool) (held added : Nat) : Except SupplyError Unit :=
  if freshReceiver then .ok ()
  else do
    let limit ← (ControllerSupplyMarkets.readMaxSupplyPositions controller before).mapError .boundary
    (ControllerSupplyMarkets.supplyPositionLimit limit held added).mapError .boundary

/-- Existing receivers read the governed limit even for a top-up. Fresh
receivers skip only that limit. The isolation scan uses live Pool rows. -/
noncomputable def checkCreditReceiverLimits (controller : GuestLedger.Context)
    (call : PoolCall) (env : ControllerRepayHost.Env) (freshReceiver : Bool) : CreditReceiverCheck :=
  fun receiver permitted before => do
    let markets ← positiveCreditMarkets env permitted
    let encode := fun (key : controller_aeneas.types.HubAssetKey) =>
      (positionKey call.address ⟨key.hub_id, key.asset⟩).value
    let held := (receiver.supply_positions : List _).map (encode ∘ Prod.fst)
    let fresh := newCreditMarkets held (markets.map encode)
    checkCreditPositionCount controller before freshReceiver held.length fresh.length
    (ControllerSupplyMarkets.isolationMarkets held fresh).foldlM
      (checkCreditIsolation controller call) before

theorem credit_receiver_limits_exact {controller call env freshReceiver receiver permitted before after}
    (ran : checkCreditReceiverLimits controller call env freshReceiver receiver permitted before = .ok after) :
    ∃ markets,
      positiveCreditMarkets env permitted = .ok markets ∧
      let encode := fun (key : PositionKey) => (positionKey call.address ⟨key.hub_id, key.asset⟩).value
      let held := (receiver.supply_positions : List _).map (encode ∘ Prod.fst)
      let fresh := newCreditMarkets held (markets.map encode)
      (freshReceiver = true ∨
        ∃ limit, ControllerSupplyMarkets.readMaxSupplyPositions controller before = .ok limit ∧
          (fresh.isEmpty = true ∨ held.length + fresh.length ≤ limit.val)) ∧
      (ControllerSupplyMarkets.isolationMarkets held fresh).foldlM
        (checkCreditIsolation controller call) before = .ok after := by
  unfold checkCreditReceiverLimits at ran
  obtain ⟨markets, selected, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟩, count, scanned⟩ := exceptSucceeded ran
  refine ⟨markets, selected, ?_, scanned⟩
  unfold checkCreditPositionCount at count
  split at count
  · exact .inl ‹_›
  · obtain ⟨limit, read, admitted⟩ := exceptSucceeded count
    refine .inr ⟨limit, PoolSupplyHost.exceptUnmap read, ?_⟩
    let encode := fun (key : PositionKey) => (positionKey call.address ⟨key.hub_id, key.asset⟩).value
    let held := (receiver.supply_positions : List _).map (encode ∘ Prod.fst)
    let fresh := newCreditMarkets held (markets.map encode)
    change fresh.isEmpty = true ∨ held.length + fresh.length ≤ limit.val
    by_cases empty : fresh = []
    · exact .inl (by simp [empty])
    · have positive : 0 < fresh.length := List.length_pos_iff.mpr empty
      exact .inr (ControllerSupplyMarkets.new_positions_respect_limit positive
        (PoolSupplyHost.exceptUnmap admitted))

/-- Reading market decimals may renew Pool TTLs while preserving the
accounting rows returned by repayment. -/
theorem credit_receiver_limits_preserve_pool_rows
    {controller call env freshReceiver receiver permitted before after}
    (ran : checkCreditReceiverLimits controller call env freshReceiver receiver permitted before = .ok after) :
    PoolSupplyHost.PoolRowsPreserved call.pool.storage call.address before after := by
  obtain ⟨_, _, _, scanned⟩ := credit_receiver_limits_exact ran
  exact PoolSupplyHost.except_foldlM_preserves
    (relation := PoolSupplyHost.PoolRowsPreserved call.pool.storage call.address)
    (fun _ _ => ⟨rfl, rfl⟩) PoolSupplyHost.PoolRowsPreserved.trans
    (by
      intro state market next step
      obtain ⟨_, read, _⟩ := credit_isolation_exact step
      exact ControllerSupplyMarkets.pool_isolation_read_preserves_pool_rows read)
    scanned

abbrev UsageSide := controller_aeneas.spoke_usage.UsageSide

structure UsageExit where
  market : PoolSupplyHost.Key
  side : UsageSide
  shares : I128

def loadCreditUsage (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (store : GuestLedger.Store) (buffer : UsageBuffer) (market : PoolSupplyHost.Key) :
    Except SupplyError (Option UsageRow × GuestLedger.Store) :=
  match MapModel.get GuestMap.compareKey buffer (positionKey address market) with
  | .ok (_, row) => .ok (some row, store)
  | .error .missingValue =>
    (ControllerSupplyHost.readSpokeUsage controller address store spoke market).mapError .boundary
  | .error error => .error (.boundary (GuestObjects.mapError error))

private theorem load_credit_usage_preserves_values {controller address spoke store buffer market row after}
    (ran : loadCreditUsage controller address spoke store buffer market = .ok (row, after)) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt store slot := by
  unfold loadCreditUsage at ran
  split at ran
  · cases ran
    exact fun _ => rfl
  · exact ControllerSupplyHost.read_spoke_usage_preserves_values (PoolSupplyHost.exceptUnmap ran)
  · contradiction

/-- Replay a checked debit against the buffered row or the live persistent
row. A zero debit never reads a row, and a missing row stays missing. -/
noncomputable def bufferCreditUsage (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : ControllerRepayHost.Env) (spoke : U32) (state : GuestLedger.Store × UsageBuffer)
    (exit : UsageExit) : Except SupplyError (GuestLedger.Store × UsageBuffer) := do
  if exit.shares = 0#i128 then return state
  let (row, store) ← loadCreditUsage controller address spoke state.1 state.2 exit.market
  match row with
  | none => return (store, state.2)
  | some row =>
    let updated ← controllerResult (controller_aeneas.spoke_usage.exit_usage_row env exit.side row exit.shares)
    let buffered ← (MapModel.put GuestMap.compareKey state.2 (positionKey address exit.market)
      (exit.market, updated)).mapError (.boundary ∘ GuestObjects.mapError)
    return (store, buffered)

private noncomputable def liquidationUsageExit (controller : GuestLedger.Context)
    (address : Nat → RuntimeVal) (env : ControllerRepayHost.Env) (side : UsageSide) :
    RepaymentUsageExit (GuestLedger.Store × UsageBuffer) := fun spoke key debit usage =>
  (bufferCreditUsage controller address env spoke usage ⟨⟨key.hub_id, key.asset⟩, side, debit⟩).mapError
    (fun error => match error with
      | .accounting .assertionFailure => .boundary (.hostError 0 34)
      | other => other)

noncomputable def liquidationRepayUsageExit (controller : GuestLedger.Context)
    (address : Nat → RuntimeVal) (env : ControllerRepayHost.Env) :
    RepaymentUsageExit (GuestLedger.Store × UsageBuffer) :=
  liquidationUsageExit controller address env .Borrow

theorem liquidation_repay_usage_underflow_exact
    {controller address env spoke key debit usage row renewed}
    (nonzero : debit ≠ 0#i128) (nonnegative : 0 ≤ debit.val)
    (read : loadCreditUsage controller address spoke usage.1 usage.2 ⟨key.hub_id, key.asset⟩ = .ok (some row, renewed))
    (insufficient : row.borrowed_scaled_ray.val < debit.val) :
    liquidationRepayUsageExit controller address env spoke key debit usage =
      .error (.boundary (.hostError 0 34)) := by
  have denied := (SpokeUsage.exit_usage_row_spec env .Borrow row debit nonnegative).1 insufficient
  simp [liquidationRepayUsageExit, liquidationUsageExit, bufferCreditUsage, nonzero, read, denied, controllerResult,
    Except.mapError, Bind.bind, Except.bind]

theorem credit_fee_usage_underflow_exact
    {controller address env spoke key debit usage row renewed}
    (nonzero : debit ≠ 0#i128) (nonnegative : 0 ≤ debit.val)
    (read : loadCreditUsage controller address spoke usage.1 usage.2 ⟨key.hub_id, key.asset⟩ = .ok (some row, renewed))
    (insufficient : row.supplied_scaled_ray.val < debit.val) :
    liquidationUsageExit controller address env .Supply spoke key debit usage =
      .error (.boundary (.hostError 0 34)) := by
  have denied := (SpokeUsage.exit_usage_row_spec env .Supply row debit nonnegative).1 insufficient
  simp [liquidationUsageExit, bufferCreditUsage, nonzero, read, denied, controllerResult,
    Except.mapError, Bind.bind, Except.bind]

private noncomputable def scanCreditFeeUsage (controller : GuestLedger.Context) (call : PoolCall)
    (env : ControllerRepayHost.Env) (listing : RepayLegGate) :
    List Seizure → LinkedCredit → UsageBuffer → GuestLedger.State →
    Except SupplyError ((LinkedCredit × UsageBuffer) × GuestLedger.State)
  | [], pending, buffer, ledger => .ok ((pending, buffer), ledger)
  | entry :: rest, pending, buffer, ledger => do
    let checked ← listing entry.hub_asset ledger
    let step ← controllerResult
      (controller_aeneas.positions.liquidation.apply.apply_liquidation_share_credit_loop.body
        env (entry :: rest) pending.borrower pending.receiver pending.cache pending.fees)
    let .cont (_, borrower, receiver, cache, fees) := step | throw (.boundary (.hostError 0 34))
    let (store, nextBuffer) ← (fees.drop pending.fees.length).foldlM
      (fun state fee => liquidationUsageExit controller call.address env .Supply borrower.spoke_id
        fee.hub_asset fee.position.scaled_amount state)
      (GuestLedger.commitStorageFrame checked.store, buffer)
    scanCreditFeeUsage controller call env listing rest ⟨borrower, receiver, cache, fees⟩ nextBuffer
      { checked with store := GuestLedger.startStorageFrame store }

theorem credit_leg_appends_only_its_positive_fee
    {env account receiver entry rest ctx before borrower credited cache after}
    (ran : controller_aeneas.positions.liquidation.apply.apply_liquidation_share_credit_loop.body
      env (entry :: rest) account receiver ctx before = .ok (.cont (rest, borrower, credited, cache, after))) :
    ∃ fee net,
      controller_aeneas.positions.liquidation.math.split_seized_shares env
        entry.scaled_amount entry.bonus_scaled entry.liquidation_fees = .ok (fee, net) ∧
      after.drop before.length =
        if 0 < fee.val then [⟨entry.hub_asset, .Deposit, ⟨fee⟩⟩] else [] := by
  obtain ⟨_, _, _, _, same, _, appended⟩ :=
    credit_body_debits env account receiver entry rest ctx before ran
  cases same
  unfold appendCreditFee at appended
  obtain ⟨⟨fee, net⟩, splitFee, appended⟩ := pl_bind_ok appended
  change (if 0 < fee.val then Result.ok (before ++ [⟨entry.hub_asset, .Deposit, ⟨fee⟩⟩])
    else Result.ok before) = Result.ok after at appended
  refine ⟨fee, net, splitFee, ?_⟩
  by_cases positive : 0 < fee.val
  · have eq : after = before ++ [⟨entry.hub_asset, .Deposit, ⟨fee⟩⟩] := by
      simpa only [ite_eq_left positive, Result.ok.injEq] using appended.symm
    simp [eq, positive]
  · have eq : after = before := by
      simpa only [ite_eq_right positive, Result.ok.injEq] using appended.symm
    simp [eq, positive]

private theorem credit_fee_scan_projects {controller call env listing entries pending buffer ledger result usage after}
    (ran : scanCreditFeeUsage controller call env listing entries pending buffer ledger =
      .ok ((result, usage), after)) :
    entries.foldlM (creditShareDebit env) pending.borrower = .ok result.borrower ∧
      entries.foldlM (appendCreditFee env) pending.fees = .ok result.fees := by
  induction entries generalizing pending buffer ledger with
  | nil =>
    change Except.ok ((pending, buffer), ledger) = .ok ((result, usage), after) at ran
    cases ran
    exact ⟨rfl, rfl⟩
  | cons entry rest ih =>
    rw [scanCreditFeeUsage] at ran
    obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨step, prepared, ran⟩ := exceptSucceeded ran
    obtain ⟨borrower, receiver, cache, fees, continued, debit, fee⟩ :=
      credit_body_debits env pending.borrower pending.receiver entry rest pending.cache pending.fees
        (controller_result_accepted prepared)
    subst step
    obtain ⟨⟨_, _⟩, _, tail⟩ := exceptSucceeded ran
    simpa only [List.foldlM_cons, debit, fee, bind_tc_ok] using ih tail

private noncomputable def applyOrderedLinkedCredit (controller : GuestLedger.Context) (call : PoolCall)
    (env : ControllerRepayHost.Env) (account receiver : Account) (permitted : List Seizure) (ctx : Cache)
    (before : GuestLedger.State) (listing : RepayLegGate) (buffer : UsageBuffer) :
    Except SupplyError ((LinkedCredit × UsageBuffer) × GuestLedger.State) := do
  let ((pending, used), ledger) ← scanCreditFeeUsage controller call env listing permitted
    ⟨account, receiver, ctx, []⟩ buffer before
  let (result, after) ← settleCreditFeeBatch call pending ledger
  return ((result, used), after)

theorem credit_fee_rejection_precedes_pool_seizure
    {controller call env account receiver entry rest ctx before listing buffer checked borrower credited cache fees error}
    (listed : listing entry.hub_asset before = .ok checked)
    (prepared : controllerResult
      (controller_aeneas.positions.liquidation.apply.apply_liquidation_share_credit_loop.body
        env (entry :: rest) account receiver ctx []) = .ok (.cont (rest, borrower, credited, cache, fees)))
    (denied : fees.foldlM
      (fun state fee => liquidationUsageExit controller call.address env .Supply borrower.spoke_id
        fee.hub_asset fee.position.scaled_amount state)
      (GuestLedger.commitStorageFrame checked.store, buffer) = .error error) :
    Transaction.step
      (fun state () => applyOrderedLinkedCredit controller call env account receiver (entry :: rest) ctx state
        listing buffer) before () = (.error error, before) := by
  apply Transaction.step_error
  simp [applyOrderedLinkedCredit, scanCreditFeeUsage, listed, prepared, denied, Bind.bind, Except.bind]

private theorem ordered_linked_credit_uses_fee_entries
    {controller call env account receiver permitted ctx before listing buffer result used after}
    (ran : applyOrderedLinkedCredit controller call env account receiver permitted ctx before listing buffer =
      .ok ((result, used), after)) :
    ∃ ledger,
      permitted.foldlM (creditShareDebit env) account = .ok result.borrower ∧
      permitted.foldlM (appendCreditFee env) [] = .ok result.fees ∧
      invokeCreditFeeChild call ledger result.fees = .ok after := by
  unfold applyOrderedLinkedCredit at ran
  obtain ⟨⟨⟨pending, _⟩, ledger⟩, scan, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, paid, ran⟩ := exceptSucceeded ran
  cases ran
  unfold settleCreditFeeBatch at paid
  obtain ⟨_, _, paid⟩ := exceptSucceeded paid
  obtain ⟨_, child, paid⟩ := exceptSucceeded paid
  cases paid
  obtain ⟨debits, fees⟩ := credit_fee_scan_projects scan
  exact ⟨ledger, debits, fees, child⟩

noncomputable def invokeLiquidationRepayWithUsage (controller : GuestLedger.Context) (call : PoolCall)
    (check : StellarAsset.Authorize) (payer : StellarAsset.Address) (env : ControllerRepayHost.Env)
    (account : Account) (ctx : Cache) (offered : RepayOffers) (before : GuestLedger.State)
    (repaid : List ControllerRepayHost.RepayEntry) (gate : RepayLegGate) :
    Except SupplyError (((I128 × Account × Cache) × List RepaymentLeg × UsageBuffer) × GuestLedger.State) := do
  let ((credit, merged, legs), poolLedger) ← invokeFundedRepayWithUsage call check payer env account ctx
    offered before repaid gate (fun state => (GuestLedger.commitStorageFrame state.store, []))
    (liquidationRepayUsageExit controller call.address env)
  return (((credit, merged.borrower, merged.cache), legs, merged.usage.2),
    { poolLedger with store := GuestLedger.startStorageFrame merged.usage.1 })

theorem liquidation_repayment_retains_ordered_usage
    {controller call check payer env account ctx offered before repaid gate credit borrower cache legs retained after}
    (ran : invokeLiquidationRepayWithUsage controller call check payer env account ctx offered before repaid gate =
      .ok (((credit, borrower, cache), legs, retained), after)) :
    ∃ (poolLedger : GuestLedger.State) (store : GuestLedger.Store),
      invokeFundedRepayWithUsage call check payer env account ctx offered before repaid gate
        (fun state => (GuestLedger.commitStorageFrame state.store, []))
        (liquidationRepayUsageExit controller call.address env) =
        .ok ((credit, ⟨borrower, cache, (store, retained)⟩, legs), poolLedger) ∧
      after = { poolLedger with store := GuestLedger.startStorageFrame store } := by
  unfold invokeLiquidationRepayWithUsage at ran
  obtain ⟨⟨⟨_, ⟨_, _, store, _⟩, _⟩, poolLedger⟩, merged, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨poolLedger, store, merged, rfl⟩

private theorem normalized_repayment_usd_fits
    (normalized : NormSpec ctx account payments env snap bounds curve plan) :
    usdSum plan.repaid < 2^127 := by
  obtain ⟨_, _, _, _, _, _, _, _, recorded, _⟩ := normalized
  rw [← recorded]
  exact (PoolAeneas.Proofs.i128_bounds plan.repay_usd).2

/-- Both liquidation modes scale the same seizure plan against credit
derived from the linked Pool repayments. -/
private theorem linked_repayment_adjusts_seizures
    {plan : Plan} {controller call check payer env account ctx offered before gate received repaid repayCtx
      legs retained repaymentLedger planned permitted}
    (measured : invokeLiquidationRepayWithUsage controller call check payer env account ctx offered before
      plan.repayment.repaid gate = .ok (((received, repaid, repayCtx), legs, retained), repaymentLedger))
    (total : controller_aeneas.positions.liquidation.math.sum_repaid_usd env plan.repayment.repaid = .ok planned)
    (scaling : controller_aeneas.positions.liquidation.math.scale_seizures_to_received
      env plan.seized received planned = .ok permitted)
    (plannedFits : usdSum plan.repayment.repaid < 2^127)
    (planDomain : ∀ entry ∈ plan.repayment.repaid, 0 < entry.amount.val ∧ 0 ≤ entry.usd_wad.val)
    (addressRoundTrip : ∀ entry ∈ plan.repayment.repaid,
      call.addressId (call.address entry.hub_asset.asset) = some entry.hub_asset.asset)
    (safeShort : received.val < usdSum plan.repayment.repaid → ∀ e ∈ plan.seized, SeizeEntryOk e) :
    repaid.supply_positions = account.supply_positions ∧
      0 ≤ received.val ∧ received.val ≤ usdSum plan.repayment.repaid ∧
      ((received.val = usdSum plan.repayment.repaid ∧ permitted = plan.seized) ∨
        List.Forall₂ (ScaledEntry received.val (usdSum plan.repayment.repaid)) plan.seized permitted) := by
  obtain ⟨_, _, ordered, _⟩ := liquidation_repayment_retains_ordered_usage measured
  obtain ⟨_, _, _, _, funded, called, _, _, creditEq, merged⟩ :=
    funded_repay_with_usage_uses_pool_mutations ordered
  obtain ⟨_, _, nonneg, capped⟩ := funded_pool_credit_bounds funded called planDomain addressRoundTrip
  rw [← creditEq] at nonneg capped
  have collateral := repayment_batch_with_usage_preserves_collateral merged
  obtain ⟨expected, plannedOk, sum, _⟩ := spec_imp_eq_ok
    (sum_repaid_usd_nonneg env plan.repayment.repaid (fun e h => (planDomain e h).2) plannedFits)
  have samePlanned := Result.ok_injective (plannedOk.symm.trans total)
  subst expected
  obtain ⟨allowed, allowedOk, full, short⟩ := spec_imp_eq_ok
    (scale_seizures_to_received_spec env plan.seized received planned nonneg
      (by simpa only [sum] using safeShort))
  have samePermitted := Result.ok_injective (allowedOk.symm.trans scaling)
  subst allowed
  have adjusted : (received.val = usdSum plan.repayment.repaid ∧ permitted = plan.seized) ∨
      List.Forall₂ (ScaledEntry received.val (usdSum plan.repayment.repaid)) plan.seized permitted := by
    rcases capped.lt_or_eq with under | exactCredit
    · exact .inr (by simpa only [sum] using short ⟨by omega, by omega⟩)
    · exact .inl ⟨exactCredit, full (.inr (by omega))⟩
  exact ⟨collateral, nonneg, capped, adjusted⟩

structure AssetSeizureResult where
  received : controller_aeneas.math.fp.Wad
  borrower : Account
  cache : Cache
  entries : List AssetSeizureEntry
  mutations : List MutationResult
  repayments : List RepaymentLeg
  repaymentUsage : UsageBuffer

/-- Run measured repayment and the extracted Controller seizure loop, then
perform the Pool's liquidation withdrawal. Return the borrower and cache at
the boundary where the Controller will apply the ordered gross mutations. -/
noncomputable def executeFundedAssetSeizure (controller : GuestLedger.Context) (call : PoolCall)
    (check : StellarAsset.Authorize)
    (liquidator : StellarAsset.Address) (env : ControllerRepayHost.Env) (account : Account) (ctx : Cache)
    (offered : RepayOffers) (plan : Plan) (before : GuestLedger.State)
    (listing : Bool → RepayLegGate := fun _ _ state => .ok state) :
    Except SupplyError (AssetSeizureResult × GuestLedger.State) := do
  let hasRepayment : Except SupplyError Unit :=
    if (plan.repayment.repaid : List _).isEmpty then .error (.boundary (.hostError 0 16)) else .ok ()
  hasRepayment
  let (((received, repaid, repayCtx), repayments, repaymentUsage), repaidLedger) ←
    invokeLiquidationRepayWithUsage controller call check liquidator env account ctx offered before plan.repayment.repaid
      (listing false)
  let planned ← controllerResult (controller_aeneas.positions.liquidation.math.sum_repaid_usd
    env plan.repayment.repaid)
  let permitted ← controllerResult (controller_aeneas.positions.liquidation.math.scale_seizures_to_received
    env plan.seized received planned)
  let checked ← (permitted.map (·.hub_asset)).foldlM (fun ledger key => listing true key ledger) repaidLedger
  let (borrower, next, entries) ← controllerResult (prepareAssetSeizureBatch env repaid permitted repayCtx)
  let (mutations, after) ← invokeAssetSeizureChild call liquidator checked entries
  return (⟨received, borrower, next, entries, mutations, repayments, repaymentUsage⟩, after)

theorem funded_asset_seizure_uses_measured_repayment
    {controller call check liquidator env account ctx offered plan before listing result after}
    (ran : executeFundedAssetSeizure controller call check liquidator env account ctx offered plan before listing =
      .ok (result, after)) :
    (plan.repayment.repaid : List _) ≠ [] ∧ ∃ repaid repayCtx repaidLedger planned permitted checked,
      invokeLiquidationRepayWithUsage controller call check liquidator env account ctx offered before plan.repayment.repaid
        (listing false) =
        .ok (((result.received, repaid, repayCtx), result.repayments, result.repaymentUsage), repaidLedger) ∧
      controller_aeneas.positions.liquidation.math.sum_repaid_usd env plan.repayment.repaid = .ok planned ∧
      controller_aeneas.positions.liquidation.math.scale_seizures_to_received env plan.seized result.received planned =
        .ok permitted ∧
      (permitted.map (·.hub_asset)).foldlM (fun ledger key => listing true key ledger) repaidLedger = .ok checked ∧
      prepareAssetSeizureBatch env repaid permitted repayCtx = .ok (result.borrower, result.cache, result.entries) ∧
      invokeAssetSeizureChild call liquidator checked result.entries = .ok (result.mutations, after) := by
  unfold executeFundedAssetSeizure at ran
  obtain ⟨_, nonempty, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨⟨_, repaid, repayCtx⟩, _, _⟩, repaidLedger⟩, funded, ran⟩ := exceptSucceeded ran
  obtain ⟨planned, total, ran⟩ := exceptSucceeded ran
  obtain ⟨permitted, scaled, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, flagged, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _, _⟩, prepared, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, paid, ran⟩ := exceptSucceeded ran
  cases ran
  refine ⟨?_, repaid, repayCtx, repaidLedger, planned, permitted, checked, funded, controller_result_accepted total,
    controller_result_accepted scaled, flagged, controller_result_accepted prepared, paid⟩
  intro empty
  simp [empty] at nonempty

theorem asset_repay_rejection_precedes_seizure
    {controller call check liquidator env account ctx offered plan before listing error}
    (nonempty : (plan.repayment.repaid : List _) ≠ [])
    (denied : invokeLiquidationRepayWithUsage controller call check liquidator env account ctx offered before
      plan.repayment.repaid (listing false) = .error error) :
    Transaction.step
      (fun state () => executeFundedAssetSeizure controller call check liquidator env account ctx offered plan state listing)
      before () = (.error error, before) := by
  apply Transaction.step_error
  simp [executeFundedAssetSeizure, nonempty, denied, Bind.bind, Except.bind]

theorem funded_asset_seizure_payout_failure_rolls_back_repayment
    {controller call check liquidator env account ctx offered plan before received repaid repayCtx repaidLedger repayments repaymentUsage
      planned permitted borrower next entries listing checked error}
    (nonempty : (plan.repayment.repaid : List _) ≠ [])
    (total : controllerResult (controller_aeneas.positions.liquidation.math.sum_repaid_usd env plan.repayment.repaid) =
      .ok planned)
    (scaled : controllerResult (controller_aeneas.positions.liquidation.math.scale_seizures_to_received
      env plan.seized received planned) = .ok permitted)
    (prepared : controllerResult (prepareAssetSeizureBatch env repaid permitted repayCtx) =
      .ok (borrower, next, entries))
    (fundedLive : invokeLiquidationRepayWithUsage controller call check liquidator env account ctx offered before plan.repayment.repaid
      (listing false) = .ok (((received, repaid, repayCtx), repayments, repaymentUsage), repaidLedger))
    (flagged : (permitted.map (·.hub_asset)).foldlM (fun ledger key => listing true key ledger) repaidLedger = .ok checked)
    (failed : invokeAssetSeizureChild call liquidator checked entries = .error error) :
    Transaction.step (fun state () => executeFundedAssetSeizure controller call check liquidator env account ctx offered plan state listing)
      before () = (.error error, before) := by
  apply Transaction.step_error
  simp [executeFundedAssetSeizure, nonempty, fundedLive, total, scaled, flagged, prepared, failed,
    Bind.bind, Except.bind]

theorem funded_asset_seizure_listing_failure_rolls_back_repayment
    {controller call check liquidator env account ctx offered plan before received repaid repayCtx repaidLedger repayments repaymentUsage
      planned permitted listing error}
    (nonempty : (plan.repayment.repaid : List _) ≠ [])
    (funded : invokeLiquidationRepayWithUsage controller call check liquidator env account ctx offered before plan.repayment.repaid
      (listing false) = .ok (((received, repaid, repayCtx), repayments, repaymentUsage), repaidLedger))
    (total : controllerResult (controller_aeneas.positions.liquidation.math.sum_repaid_usd env plan.repayment.repaid) =
      .ok planned)
    (scaled : controllerResult (controller_aeneas.positions.liquidation.math.scale_seizures_to_received
      env plan.seized received planned) = .ok permitted)
    (blocked : (permitted.map (·.hub_asset)).foldlM (fun ledger key => listing true key ledger) repaidLedger =
      .error error) :
    Transaction.step (fun state () => executeFundedAssetSeizure controller call check liquidator env account ctx offered plan state listing)
      before () = (.error error, before) := by
  apply Transaction.step_error
  simp [executeFundedAssetSeizure, nonempty, funded, total, scaled, blocked, Bind.bind, Except.bind]

private noncomputable def creditAllowedSeizures (env : ControllerRepayHost.Env)
    (plan : Plan) (received : I128) : Except SupplyError (List Seizure) := do
  let planned ← controllerResult (controller_aeneas.positions.liquidation.math.sum_repaid_usd
    env plan.repayment.repaid)
  controllerResult (controller_aeneas.positions.liquidation.math.scale_seizures_to_received
    env plan.seized received planned)

private noncomputable def summarizeCredit (payer : StellarAsset.Address) (env : ControllerRepayHost.Env)
    (plan : Plan) (received : I128) (legs : List RepaymentLeg) (permitted : List Seizure)
    (credit : LinkedCredit) (settled : GuestLedger.State) (summary : Option (BitVec 256 × U64)) :
    Except SupplyError (CreditResult × GuestLedger.State) := do
  let announced := publishLiquidationSummary summary payer received plan.repayment.bonus settled
  let (totals, finalCtx) ← controllerResult
    (controller_aeneas.risk.totals.calculate_account_risk_totals
      env credit.cache credit.borrower.supply_positions credit.borrower.borrow_positions)
  return (⟨received, permitted, credit.borrower, credit.receiver, credit.cache, finalCtx, credit.fees,
    totals, legs⟩, announced)

private noncomputable def calculateCreditAfterRepayment (call : PoolCall)
    (payer : StellarAsset.Address) (env : ControllerRepayHost.Env) (repaid receiver : Account) (repayCtx : Cache)
    (plan : Plan) (received : I128) (legs : List RepaymentLeg) (repaymentLedger : GuestLedger.State)
    (summary : Option (BitVec 256 × U64)) (receiverCheck : CreditReceiverCheck) :
    Except SupplyError (CreditResult × GuestLedger.State) := do
  let permitted ← creditAllowedSeizures env plan received
  let checked ← receiverCheck receiver permitted repaymentLedger
  let (credit, settled) ← applyLinkedCredit call env repaid receiver permitted repayCtx checked
  summarizeCredit payer env plan received legs permitted credit settled summary

private noncomputable def calculateOrderedCreditAfterRepayment (controller : GuestLedger.Context) (call : PoolCall)
    (payer : StellarAsset.Address) (env : ControllerRepayHost.Env) (repaid receiver : Account) (repayCtx : Cache)
    (plan : Plan) (received : I128) (legs : List RepaymentLeg) (repaymentLedger : GuestLedger.State)
    (summary : Option (BitVec 256 × U64)) (receiverCheck : CreditReceiverCheck)
    (listing : RepayLegGate) (buffer : UsageBuffer) :
    Except SupplyError ((CreditResult × GuestLedger.State) × UsageBuffer) := do
  let permitted ← creditAllowedSeizures env plan received
  let checked ← receiverCheck receiver permitted repaymentLedger
  let ((credit, used), settled) ← applyOrderedLinkedCredit controller call env repaid receiver permitted repayCtx
    checked listing buffer
  let summarized ← summarizeCredit payer env plan received legs permitted credit settled summary
  return (summarized, used)

/-- The extracted arithmetic projection of measured Credit settlement.
The public settlement uses the per-leg usage-aware merge. -/
noncomputable def calculateFundedCredit (call : PoolCall) (check : StellarAsset.Authorize)
    (payer : StellarAsset.Address) (env : ControllerRepayHost.Env) (account receiver : Account) (ctx : Cache)
    (offered : RepayOffers) (plan : Plan) (before : GuestLedger.State)
    (summary : Option (BitVec 256 × U64) := none)
    (receiverCheck : CreditReceiverCheck := fun _ _ state => .ok state) :
    Except SupplyError (CreditResult × GuestLedger.State) := do
  let (((received, repaid, repayCtx), legs), repaymentLedger) ←
    invokeFundedLiquidationRepayWithLegs call check payer env account ctx offered before plan.repayment.repaid
  calculateCreditAfterRepayment call payer env repaid receiver repayCtx plan received legs repaymentLedger
    summary receiverCheck

/-- The liquidation summary reports the measured USD credit and plan
bonus after the Pool fee child. The risk calculation preserves the event. -/
theorem funded_credit_summary_event
    {call check payer env account receiver ctx offered plan before controller borrowerId result after receiverCheck}
    (ran : calculateFundedCredit call check payer env account receiver ctx offered plan before
      (some (controller, borrowerId)) receiverCheck = .ok (result, after)) :
    ∃ repaymentLedger checked settled,
      receiverCheck receiver result.permitted repaymentLedger = .ok checked ∧
      invokeCreditFeeChild call checked result.fees = .ok settled ∧
      after.events.toList = settled.events.toList ++
        [⟨controller, liquidationTopics,
          liquidationData payer borrowerId result.received plan.repayment.bonus, false⟩] := by
  unfold calculateFundedCredit calculateCreditAfterRepayment summarizeCredit at ran
  obtain ⟨⟨⟨⟨_, _, _⟩, _⟩, repaymentLedger⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, guard, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨credit, settled⟩, linked, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  exact ⟨repaymentLedger, checked, settled, guard, (linked_credit_uses_fee_entries linked).2.2.2,
    GuestEvents.record_order _ _ _ _⟩

/-- Measured-repayment backing and health for a successful funded Credit
liquidation with a seize-all plan. Both use the same receipt-adjusted seizures. -/
theorem funded_credit_seize_all_health
    {controller call check payer env account receiver ctx offered plan before summary result after receiverCheck
      gate received repaid repayCtx legs retained repaymentLedger listing used}
    (measured : invokeLiquidationRepayWithUsage controller call check payer env account ctx offered before
      plan.repayment.repaid gate = .ok (((received, repaid, repayCtx), legs, retained), repaymentLedger))
    (ran : calculateOrderedCreditAfterRepayment controller call payer env repaid receiver repayCtx plan received legs
      repaymentLedger summary receiverCheck listing retained = .ok ((result, after), used))
    {payments snap bounds curve normalizationCtx} (planCtx : Cache)
    (normalized : NormSpec normalizationCtx account payments env snap bounds curve plan.repayment)
    (estimateDomain : EstDomain snap bounds curve)
    (proportionRounded : 0 < snap.total_collateral.val →
      FixedPoint.HalfUpSpec.IsHalfUp (snap.weighted_collateral.val * 10^18)
        snap.total_collateral.val snap.proportion_seized.val)
    (maximum : controller_aeneas.positions.liquidation.curve.max_bonus_for_threshold env
      snap.proportion_seized = .ok bounds.max)
    (unhealthy : snap.hf.val < 10^18)
    (seizeAll : plan.repayment.seize_all = true)
    (planDomain : ∀ entry ∈ plan.repayment.repaid, 0 < entry.amount.val ∧ 0 ≤ entry.usd_wad.val)
    (addressRoundTrip : ∀ entry ∈ plan.repayment.repaid,
      call.addressId (call.address entry.hub_asset.asset) = some entry.hub_asset.asset)
    (keys : ((account.supply_positions : List _).map Prod.fst).Nodup)
    (positive : ∀ row ∈ account.supply_positions, 0 < row.2.scaled_amount.val)
    (snapshotValue : snap.total_collateral.val = lsum (rHU planCtx) account.supply_positions)
    (supplyDomain : ∀ row ∈ account.supply_positions, RawSupplyOK planCtx row)
    (seizures : SzOut (planLeg planCtx snap.total_collateral.val plan.repayment)
      Prod.fst planCtx account.supply_positions plan.seized)
    (safeShort : result.received.val < usdSum plan.repayment.repaid →
      ∀ e ∈ plan.seized, SeizeEntryOk e)
    (hs : ∀ row ∈ result.borrower.supply_positions, RawSupplyOK result.riskCache row)
    (hb : ∀ row ∈ result.borrower.borrow_positions, RawDebtOK result.riskCache row)
    (hsfit : lsum (rCeil result.riskCache) result.borrower.supply_positions < 2^127)
    (hbfit : lsum (rDebt .Ceil result.riskCache) result.borrower.borrow_positions < 2^127) :
    ∃ checked feeLedger creditLedger,
      receiverCheck receiver result.permitted repaymentLedger = .ok checked ∧
      invokeCreditFeeChild call feeLedger result.fees = .ok creditLedger ∧
      after = publishLiquidationSummary summary payer result.received plan.repayment.bonus creditLedger ∧
      result.borrower.borrow_positions = repaid.borrow_positions ∧
      result.cache = result.riskCache ∧
      0 ≤ result.received.val ∧ result.received.val ≤ usdSum plan.repayment.repaid ∧
      ((result.received.val = usdSum plan.repayment.repaid ∧ result.permitted = plan.seized) ∨
        List.Forall₂ (ScaledEntry result.received.val (usdSum plan.repayment.repaid))
          plan.seized result.permitted) ∧
      SeizeAllRepaymentBacked planCtx account.supply_positions plan.repayment
        result.received.val result.permitted ∧
      result.totals.weighted_collateral.val = lsum (fun row =>
        fv (seizeAllRemainingShares planCtx snap.total_collateral.val result.received.val
          (usdSum plan.repayment.repaid) plan.repayment row) (supplyIndexOf result.cache row.1)
          (priceOf result.cache row.1.asset) * rLT row / 10^4) account.supply_positions ∧
      result.totals.total_debt.val = lsum (rDebt .Ceil result.cache) repaid.borrow_positions ∧
      result.totals.health_factor.val =
        (if result.totals.total_debt.val = 0 then 2^127 - 1
         else min (2^127 - 1) (result.totals.weighted_collateral.val * 10^18 / result.totals.total_debt.val)) ∧
      (result.received.val = 0 → ∀ e ∈ result.permitted,
        e.scaled_amount.val = 0 ∧ e.bonus_scaled.val = 0 ∧
        e.amount.val = 0 ∧ e.protocol_fee.val = 0) ∧
      (result.received.val = 0 →
        result.totals.weighted_collateral.val = lsum (rLt result.cache) account.supply_positions) := by
  unfold calculateOrderedCreditAfterRepayment at ran
  obtain ⟨permitted, scaling, ran⟩ := exceptSucceeded ran
  unfold creditAllowedSeizures at scaling
  obtain ⟨planned, total, scaling⟩ := exceptSucceeded scaling
  obtain ⟨checked, guard, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨⟨borrower, receiver', creditCtx, fees⟩, _⟩, settledLedger⟩, credit, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, summarized, ran⟩ := exceptSucceeded ran
  cases ran
  unfold summarizeCredit at summarized
  obtain ⟨⟨totals, finalCtx⟩, valuation, summarized⟩ := exceptSucceeded summarized
  cases summarized
  obtain ⟨collateral, nonneg, capped, adjusted⟩ := linked_repayment_adjusts_seizures measured
    (controller_result_accepted total) (controller_result_accepted scaling)
    (normalized_repayment_usd_fits normalized)
    planDomain addressRoundTrip safeShort
  obtain ⟨feeLedger, debits, _, settled⟩ := ordered_linked_credit_uses_fee_entries credit
  have debtFrame := credit_debits_account_frame env permitted repaid borrower debits
  have debt := congrArg controller_aeneas.types.Account.borrow_positions debtFrame
  have backing := liquidation_measured_seize_all_share_value_bound normalized seizeAll
    estimateDomain proportionRounded maximum unhealthy planCtx account.supply_positions
    plan.seized permitted snapshotValue supplyDomain seizures nonneg adjusted
  obtain ⟨_, _, _, plannedPositive, _⟩ :=
    normalized.seize_all_measured_quote_coverage seizeAll (rfl : usdSum plan.repayment.repaid = _)
  have valued := controller_result_accepted valuation
  obtain ⟨post, postOk, weighted, denominator, health, zero⟩ :=
    liquidation_credit_seize_all_health env planCtx snap.total_collateral.val
      received.val (usdSum plan.repayment.repaid)
      plan.repayment seizeAll nonneg capped plannedPositive repaid plan.seized permitted
      (by simpa only [collateral] using keys) (by simpa only [collateral] using positive)
      (by simpa only [collateral] using seizures) adjusted
      (borrower, receiver', creditCtx) debits hs hb hsfit hbfit
  have same := Result.ok_injective (postOk.symm.trans valued)
  simp only [Prod.mk.injEq] at same
  obtain ⟨rfl, rfl⟩ := same
  exact ⟨checked, feeLedger, settledLedger, guard, settled, rfl, debt, rfl,
    nonneg, capped, adjusted, backing,
    by simpa only [collateral] using weighted, denominator, health,
    fun noCredit => zero_credit_seizure_amounts plannedPositive (by simpa only [noCredit] using adjusted),
    by simpa only [collateral] using zero⟩

/-- The successful calculation retains the exact linked repayment debits
and positive Credit fee shares that consume spoke usage. -/
theorem funded_credit_usage_inputs
    {call check payer env account receiver ctx offered plan before summary result after receiverCheck}
    (ran : calculateFundedCredit call check payer env account receiver ctx offered plan before summary receiverCheck =
      .ok (result, after)) :
    ∃ repaid debtDebits,
      repaymentUsageDebits env account result.repayments = .ok (repaid, debtDebits) ∧
      repaid.borrow_positions = result.borrower.borrow_positions ∧
      result.permitted.foldlM (creditShareDebit env) repaid = .ok result.borrower ∧
      ∀ fee ∈ result.fees, fee.side = .Deposit ∧ 0 < fee.position.scaled_amount.val := by
  unfold calculateFundedCredit calculateCreditAfterRepayment summarizeCredit at ran
  obtain ⟨⟨⟨⟨_, repaid, repayCtx⟩, legs⟩, repaymentLedger⟩, measured, ran⟩ := exceptSucceeded ran
  obtain ⟨permitted, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨borrower, _, _, fees⟩, _⟩, credit, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  obtain ⟨actions, funded, mutations, _, settlement, _, rfl⟩ :=
    funded_liquidation_repay_legs measured
  obtain ⟨debits, replayed, _⟩ := linked_repay_usage_debits settlement
  obtain ⟨debited, _, positiveFees, _⟩ := linked_credit_uses_fee_entries credit
  have framed := credit_debits_account_frame env permitted repaid borrower debited
  exact ⟨repaid, debits, replayed,
    (congrArg controller_aeneas.types.Account.borrow_positions framed).symm, debited, positiveFees⟩

/-- A late fee seizure or risk failure restores the ledger from before
funding, including the repayment and fee effects. -/
theorem funded_credit_rolls_back {call check payer env account receiver ctx offered plan before summary error}
    (failed : calculateFundedCredit call check payer env account receiver ctx offered plan before summary =
      .error error) :
    Transaction.step (fun state () =>
      calculateFundedCredit call check payer env account receiver ctx offered plan state summary) before () =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

def encodedPositionKey (address : Nat → RuntimeVal) (key : PositionKey) : GuestObjects.VectorEntry :=
  positionKey address ⟨key.hub_id, key.asset⟩

private def putPositionRow (address : Nat → RuntimeVal) (encode : α → RuntimeVal)
    (map : GuestMap.Entries) (row : PositionKey × α) : Except SorobanLean.Wasm.Trap GuestMap.Entries :=
  (MapModel.put GuestMap.compareKey map (encodedPositionKey address row.1)
    ⟨encode row.2, none⟩).mapError GuestObjects.mapError

def encodePositionRows (address : Nat → RuntimeVal) (encode : α → RuntimeVal)
    (rows : List (PositionKey × α)) : Except SorobanLean.Wasm.Trap GuestMap.Entries :=
  rows.foldlM (putPositionRow address encode) []

private theorem position_fold_lookup_frame {address : Nat → RuntimeVal} {encode : α → RuntimeVal}
    {rows : List (PositionKey × α)} {before after : GuestMap.Entries} {query}
    (written : rows.foldlM (putPositionRow address encode) before = .ok after)
    (ordered : GuestMap.Ordered before)
    (outside : query.value ∉ rows.map (fun row => (encodedPositionKey address row.1).value)) :
    MapModel.get GuestMap.compareKey after query = MapModel.get GuestMap.compareKey before query := by
  induction rows generalizing before after with
  | nil =>
    simp only [List.foldlM_nil, Pure.pure, Except.pure, Except.ok.injEq] at written
    subst after
    rfl
  | cons row rest ih =>
    rw [List.foldlM_cons] at written
    obtain ⟨next, put, restWritten⟩ := exceptSucceeded written
    simp only [List.map_cons, List.mem_cons, not_or] at outside
    have step := GuestMap.lookup_after_put_other ordered (Ne.symm outside.1)
      (PoolSupplyHost.exceptUnmap put)
    exact (ih restWritten step.1 outside.2).trans step.2

private theorem position_fold_lookup {address : Nat → RuntimeVal} {encode : α → RuntimeVal}
    {rows : List (PositionKey × α)} {before after : GuestMap.Entries}
    (written : rows.foldlM (putPositionRow address encode) before = .ok after)
    (ordered : GuestMap.Ordered before)
    (unique : (rows.map (fun row => (encodedPositionKey address row.1).value)).Nodup)
    {row : PositionKey × α} (member : row ∈ rows) :
    MapModel.get GuestMap.compareKey after (encodedPositionKey address row.1) =
      .ok ⟨encode row.2, none⟩ := by
  induction rows generalizing before after with
  | nil => simp at member
  | cons head rest ih =>
    rw [List.foldlM_cons] at written
    obtain ⟨next, put, restWritten⟩ := exceptSucceeded written
    have updated := PoolSupplyHost.exceptUnmap put
    have nextOrdered := (GuestMap.lookup_after_put_other (query := ⟨.void, none⟩) ordered
      (by simp [encodedPositionKey, positionKey]) updated).1
    have uniqueKeys := List.nodup_cons.mp unique
    rcases List.mem_cons.mp member with rfl | member
    · exact (position_fold_lookup_frame restWritten nextOrdered uniqueKeys.1).trans
        (GuestMap.lookup_after_put updated)
    · exact ih restWritten nextOrdered uniqueKeys.2 member

/-- Every returned row is visible in the SDK map built for persistence,
when its encoded market key is unique within that map. -/
theorem encoded_position_rows_lookup {address : Nat → RuntimeVal} {encode : α → RuntimeVal}
    {rows : List (PositionKey × α)} {encoded : GuestMap.Entries}
    (written : encodePositionRows address encode rows = .ok encoded)
    (unique : (rows.map (fun row => (encodedPositionKey address row.1).value)).Nodup)
    {row : PositionKey × α} (member : row ∈ rows) :
    MapModel.get GuestMap.compareKey encoded (encodedPositionKey address row.1) =
      .ok ⟨encode row.2, none⟩ :=
  position_fold_lookup written (by simp) unique member

theorem encoded_position_rows_missing {address : Nat → RuntimeVal} {encode : α → RuntimeVal}
    {rows : List (PositionKey × α)} {encoded : GuestMap.Entries} {query}
    (written : encodePositionRows address encode rows = .ok encoded)
    (outside : query.value ∉ rows.map (fun row => (encodedPositionKey address row.1).value)) :
    MapModel.get GuestMap.compareKey encoded query = .error .missingValue :=
  (position_fold_lookup_frame written (by simp) outside).trans
    (MapModel.get_missing (by rw [MapModel.find, VectorModel.binarySearchRange]; rfl))

/-- Ledger serialization preserves the encoded map's values and order.
The positions encoder creates entries without guest object references. -/
theorem encoded_position_rows_reconstruct {address : Nat → RuntimeVal} {encode : α → RuntimeVal}
    {rows : List (PositionKey × α)} {encoded : GuestMap.Entries}
    (written : encodePositionRows address encode rows = .ok encoded) :
    ((encoded.map fun (key, value) => (key.value, value.value)).map
      fun (key, value) => (⟨key, none⟩, ⟨value, none⟩)) = encoded := by
  have withoutReferences (row : GuestObjects.VectorEntry × GuestObjects.VectorEntry)
      (member : row ∈ encoded) : row.1.source = none ∧ row.2.source = none := by
    apply PoolSupplyHost.except_foldlM_preserves
      (relation := fun input output : GuestMap.Entries =>
        (∀ entry ∈ input, entry.1.source = none ∧ entry.2.source = none) →
        ∀ entry ∈ output, entry.1.source = none ∧ entry.2.source = none)
      (fun _ => id) (fun first second clean => second (first clean)) ?_ written (by simp) row member
    intro before item after step clean found included
    unfold putPositionRow at step
    have put := PoolSupplyHost.exceptUnmap step
    generalize keyEq : encodedPositionKey address item.1 = key at put
    have noRef : key.source = none := by
      rw [← keyEq]
      rfl
    cases searched : MapModel.find GuestMap.compareKey before key with
    | error err => simp [MapModel.put, searched, Bind.bind, Except.bind] at put
    | ok result =>
      cases result with
      | found index =>
        obtain ⟨_, rfl, _⟩ := MapModel.put_replaces searched put
        rcases List.mem_or_eq_of_mem_set included with inBefore | rfl
        · exact clean found inBefore
        · exact ⟨noRef, rfl⟩
      | missing index =>
        obtain ⟨_, rfl, _, _⟩ := MapModel.put_inserts searched put
        rcases List.mem_append.mp included with early | later
        · exact clean found (List.mem_of_mem_take early)
        · rcases List.mem_cons.mp later with rfl | late
          · exact ⟨noRef, rfl⟩
          · exact clean found (List.mem_of_mem_drop late)
  rw [List.map_map]
  conv => rhs; rw [← List.map_id encoded]
  apply List.map_congr_left
  rintro ⟨⟨key, keyRef⟩, ⟨value, valueRef⟩⟩ member
  obtain ⟨rfl, rfl⟩ := withoutReferences _ member
  rfl

def debtPositionVal (row : controller_aeneas.types.DebtPositionRaw) : RuntimeVal :=
  .map [(.symbol "scaled_amount".toUTF8, .int128 .signed row.scaled_amount.bv)]

structure CreditPositionRows where
  borrowerSupply : GuestMap.Entries
  borrowerDebt : GuestMap.Entries
  receiverSupply : GuestMap.Entries

def encodeCreditPositionRows (address : Nat → RuntimeVal) (result : CreditResult) :
    Except SorobanLean.Wasm.Trap CreditPositionRows := do
  let borrowerSupply ← encodePositionRows address supplyPositionVal result.borrower.supply_positions
  let borrowerDebt ← encodePositionRows address debtPositionVal result.borrower.borrow_positions
  let receiverSupply ← encodePositionRows address supplyPositionVal result.receiver.supply_positions
  return ⟨borrowerSupply, borrowerDebt, receiverSupply⟩

abbrev UsageRows := List (PoolSupplyHost.Key × UsageRow)

def persistCreditUsageRows (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (usage : UsageRows) (before : GuestLedger.Store) :
    Except Storage.Error GuestLedger.Store :=
  usage.foldlM (fun store (market, row) =>
    ControllerSupplyHost.persistSpokeUsage ctx address store spoke market row) before

def persistBorrowerPositionRows (ctx : GuestLedger.Context) (before : GuestLedger.Store)
    (borrower : U64) (supplyRows debtRows : GuestMap.Entries) : Except Storage.Error GuestLedger.Store := do
  let supply ← writeAccountPositionMap ctx.storage before (supplyPositionsKey borrower) supplyRows
  let debt ← writeAccountPositionMap ctx.storage supply (borrowPositionsKey borrower) debtRows
  renewAccountPositionKeys ctx debt borrower

def persistReceiverSupplyRow (ctx : GuestLedger.Context) (before : GuestLedger.Store)
    (receiver : U64) (row : GuestMap.Entries) : Except Storage.Error GuestLedger.Store := do
  let credited ← writeAccountPositionMap ctx.storage before (supplyPositionsKey receiver) row
  renewAccountPositionKeys ctx credited receiver

/-- Receiver finalization persists the retained usage buffer again, after
the borrower's position writes and before the receiver's supply write. -/
def persistCreditPositionRows (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (usage : UsageRows) (before : GuestLedger.Store)
    (borrower receiver : U64) (rows : CreditPositionRows) : Except Storage.Error GuestLedger.Store := do
  let renewed ← persistBorrowerPositionRows ctx before borrower rows.borrowerSupply rows.borrowerDebt
  let usageStore ← persistCreditUsageRows ctx address spoke usage renewed
  persistReceiverSupplyRow ctx usageStore receiver rows.receiverSupply

/-- Both finalizers write the three account maps, and the second usage
persist determines the other slot values from the same buffer. -/
theorem persisted_credit_position_rows_exact {ctx address spoke usage before borrower receiver rows after}
    (distinct : borrower ≠ receiver)
    (persisted : persistCreditPositionRows ctx address spoke usage before borrower receiver rows = .ok after) :
    let borrowerSupply := ctx.storage.slot .persistent (supplyPositionsKey borrower)
    let borrowerDebt := ctx.storage.slot .persistent (borrowPositionsKey borrower)
    let receiverSupply := ctx.storage.slot .persistent (supplyPositionsKey receiver)
    Storage.valueAt after borrowerSupply = positionMapValue rows.borrowerSupply ∧
    Storage.valueAt after borrowerDebt = positionMapValue rows.borrowerDebt ∧
    Storage.valueAt after receiverSupply = positionMapValue rows.receiverSupply ∧
    ∀ slot, slot ≠ borrowerSupply → slot ≠ borrowerDebt → slot ≠ receiverSupply →
      Storage.valueAt after slot =
        ControllerSupplyHost.spokeUsageValueAfter ctx address spoke slot (Storage.valueAt before slot) usage := by
  unfold persistCreditPositionRows at persisted
  obtain ⟨_, borrowerWrite, persisted⟩ := exceptSucceeded persisted
  obtain ⟨_, usageWrite, persisted⟩ := exceptSucceeded persisted
  unfold persistReceiverSupplyRow at persisted
  obtain ⟨_, receiverWrite, receiverRenewal⟩ := exceptSucceeded persisted
  unfold persistBorrowerPositionRows at borrowerWrite
  obtain ⟨_, supplyWrite, borrowerWrite⟩ := exceptSucceeded borrowerWrite
  obtain ⟨_, debtWrite, borrowerRenewal⟩ := exceptSucceeded borrowerWrite
  have supply := write_account_position_map_exact supplyWrite
  have debt := write_account_position_map_exact debtWrite
  have credited := write_account_position_map_exact receiverWrite
  have renewedBorrower := renew_account_position_keys_preserves_values borrowerRenewal
  have renewedReceiver := renew_account_position_keys_preserves_values receiverRenewal
  have usageValues := ControllerSupplyHost.persisted_spoke_usage_batch_values usageWrite
  have usageFrame (slot) (outside : ∀ row ∈ usage,
      slot ≠ ctx.storage.slot .persistent (ControllerSupplyHost.spokeUsageKey address spoke row.1)) :=
    (usageValues slot).trans (ControllerSupplyHost.spoke_usage_value_after_unrelated outside _)
  have usageSupply := usageFrame (ctx.storage.slot .persistent (supplyPositionsKey borrower)) (by
    intro row _
    simp (config := {decide := true}) [Storage.Context.slot, supplyPositionsKey, accountKey,
      ControllerSupplyHost.spokeUsageKey])
  have usageDebt := usageFrame (ctx.storage.slot .persistent (borrowPositionsKey borrower)) (by
    intro row _
    simp (config := {decide := true}) [Storage.Context.slot, borrowPositionsKey, accountKey,
      ControllerSupplyHost.spokeUsageKey])
  have borrowerSides : ctx.storage.slot .persistent (supplyPositionsKey borrower) ≠
      ctx.storage.slot .persistent (borrowPositionsKey borrower) := by
    simp (config := {decide := true}) [Storage.Context.slot, supplyPositionsKey,
      borrowPositionsKey, accountKey]
  have differentSupply : ctx.storage.slot .persistent (supplyPositionsKey borrower) ≠
      ctx.storage.slot .persistent (supplyPositionsKey receiver) := by
    intro equal
    have same := congrArg Storage.Slot.key equal
    simp [Storage.Context.slot, supplyPositionsKey, accountKey] at same
    exact distinct (UScalar.eq_of_val_eq (congrArg BitVec.toNat same))
  have receiverDebt : ctx.storage.slot .persistent (borrowPositionsKey borrower) ≠
      ctx.storage.slot .persistent (supplyPositionsKey receiver) := by
    simp (config := {decide := true}) [Storage.Context.slot, supplyPositionsKey,
      borrowPositionsKey, accountKey]
  refine ⟨?_, ?_, (renewedReceiver _).trans credited.1, ?_⟩
  · exact (renewedReceiver _).trans ((credited.2 _ differentSupply).trans
      (usageSupply.trans ((renewedBorrower _).trans ((debt.2 _ borrowerSides).trans supply.1))))
  · exact (renewedReceiver _).trans ((credited.2 _ receiverDebt).trans
      (usageDebt.trans ((renewedBorrower _).trans debt.1)))
  · intro slot outsideSupply outsideDebt outsideReceiver
    rw [renewedReceiver slot, credited.2 slot outsideReceiver, usageValues slot,
      renewedBorrower slot, debt.2 slot outsideDebt, supply.2 slot outsideSupply]

theorem credit_usage_zero_exit {controller address env spoke state exit}
    (zero : exit.shares = 0#i128) :
    bufferCreditUsage controller address env spoke state exit = .ok state := by
  simp [bufferCreditUsage, zero, Pure.pure, Except.pure]

theorem credit_usage_missing_exit {controller address env spoke state exit store}
    (nonzero : exit.shares ≠ 0#i128)
    (read : loadCreditUsage controller address spoke state.1 state.2 exit.market = .ok (none, store)) :
    bufferCreditUsage controller address env spoke state exit = .ok (store, state.2) := by
  simp [bufferCreditUsage, nonzero, read, Bind.bind, Except.bind, Pure.pure, Except.pure]

theorem credit_usage_existing_exit_exact {controller address env spoke state exit old store after}
    (nonzero : exit.shares ≠ 0#i128) (nonnegative : 0 ≤ exit.shares.val)
    (read : loadCreditUsage controller address spoke state.1 state.2 exit.market = .ok (some old, store))
    (ran : bufferCreditUsage controller address env spoke state exit = .ok after) :
    ∃ updated,
      (SpokeUsage.selectedUsage exit.side updated).val =
        (SpokeUsage.selectedUsage exit.side old).val - exit.shares.val ∧
      (match exit.side with
       | .Supply => updated.borrowed_scaled_ray = old.borrowed_scaled_ray
       | .Borrow => updated.supplied_scaled_ray = old.supplied_scaled_ray) ∧
      MapModel.put GuestMap.compareKey state.2 (positionKey address exit.market)
        (exit.market, updated) = .ok after.2 ∧ after.1 = store := by
  simp only [bufferCreditUsage, nonzero, ↓reduceIte, read, Bind.bind, Except.bind] at ran
  obtain ⟨updated, exactDebit, ran⟩ := exceptSucceeded ran
  obtain ⟨buffer, buffered, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at ran
  subst after
  have computed := controller_result_accepted exactDebit
  obtain ⟨reject, admit⟩ := SpokeUsage.exit_usage_row_spec env exit.side old exit.shares nonnegative
  have sufficient : exit.shares.val ≤ (SpokeUsage.selectedUsage exit.side old).val := by
    by_contra insufficient
    have failure := reject (lt_of_not_ge insufficient)
    rw [failure] at computed
    simpa using congrArg Result.match computed
  obtain ⟨expected, accepted, selected, other⟩ := spec_imp_eq_ok (admit sufficient)
  have same := Result.ok_injective (accepted.symm.trans computed)
  subst expected
  exact ⟨updated, selected, other, PoolSupplyHost.exceptUnmap buffered, rfl⟩

private theorem buffer_credit_usage_preserves_values {controller address env spoke state exit after}
    (ran : bufferCreditUsage controller address env spoke state exit = .ok after) :
    ∀ slot, Storage.valueAt after.1 slot = Storage.valueAt state.1 slot := by
  unfold bufferCreditUsage at ran
  split at ran
  · cases ran
    exact fun _ => rfl
  · obtain ⟨⟨row, store⟩, loaded, done⟩ := exceptSucceeded ran
    have kept := load_credit_usage_preserves_values loaded
    cases row with
    | none =>
      change Except.ok (store, state.2) = .ok after at done
      cases done
      exact kept
    | some row =>
      obtain ⟨_, _, done⟩ := exceptSucceeded done
      obtain ⟨_, _, done⟩ := exceptSucceeded done
      cases done
      exact kept

private theorem buffer_credit_usage_batch_preserves_values
    {controller address env spoke state after} {exits : List UsageExit}
    (ran : exits.foldlM (bufferCreditUsage controller address env spoke) state = .ok after) :
    ∀ slot, Storage.valueAt after.1 slot = Storage.valueAt state.1 slot := by
  induction exits generalizing state with
  | nil =>
    change Except.ok state = Except.ok after at ran
    cases ran
    exact fun _ => rfl
  | cons exit rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨next, first, tail⟩ := exceptSucceeded ran
    intro slot
    exact (ih tail slot).trans (buffer_credit_usage_preserves_values first slot)

def creditUsageExits (debts : List (PositionKey × I128)) (fees : List FeeEntry) : List UsageExit :=
  (debts.map fun (key, shares) => ⟨⟨key.hub_id, key.asset⟩, .Borrow, shares⟩) ++
  (fees.map fun fee => ⟨⟨fee.hub_asset.hub_id, fee.hub_asset.asset⟩, .Supply, fee.position.scaled_amount⟩)

/-- Finalization replay of admitted usage arithmetic. The extracted merge
checks each exit earlier in execution, so this replay does not give the
production ordering of failures or charges. -/
noncomputable def persistFundedCreditUsageWithBuffer (controller : GuestLedger.Context)
    (address : Nat → RuntimeVal) (env : ControllerRepayHost.Env) (account : Account)
    (result : CreditResult) (store : GuestLedger.Store) : Except SupplyError (UsageBuffer × GuestLedger.Store) := do
  let (_, debts) ← controllerResult (repaymentUsageDebits env account result.repayments)
  let (loaded, buffer) ← (creditUsageExits debts result.fees).foldlM
    (bufferCreditUsage controller address env account.spoke_id) (store, [])
  let persisted ← (persistCreditUsageRows controller address account.spoke_id (buffer.map Prod.snd) loaded).mapError .storage
  return (buffer, persisted)

noncomputable def persistFundedCreditUsage (controller : GuestLedger.Context)
    (address : Nat → RuntimeVal) (env : ControllerRepayHost.Env) (account : Account)
    (result : CreditResult) (store : GuestLedger.Store) : Except SupplyError (UsageRows × GuestLedger.Store) := do
  let (buffer, persisted) ← persistFundedCreditUsageWithBuffer controller address env account result store
  return (buffer.map Prod.snd, persisted)

/-- The accepted finalizer starts with repay debits from the linked merge,
then applies the positive Credit fee debits and persists the resulting buffer. -/
theorem funded_credit_usage_persists_buffer
    {call check payer env account receiver ctx offered plan before summary result announced
      controller input output rows}
    (calculated : calculateFundedCredit call check payer env account receiver ctx offered plan before summary =
      .ok (result, announced))
    (persisted : persistFundedCreditUsage controller call.address env account result input = .ok (rows, output)) :
    ∃ repaid debts loaded buffer,
      repaymentUsageDebits env account result.repayments = .ok (repaid, debts) ∧
      repaid.borrow_positions = result.borrower.borrow_positions ∧
      (∀ fee ∈ result.fees, fee.side = .Deposit ∧ 0 < fee.position.scaled_amount.val) ∧
      (creditUsageExits debts result.fees).foldlM
        (bufferCreditUsage controller call.address env account.spoke_id) (input, []) = .ok (loaded, buffer) ∧
      rows = buffer.map Prod.snd ∧
      ∀ slot, Storage.valueAt output slot = ControllerSupplyHost.spokeUsageValueAfter
        controller call.address account.spoke_id slot (Storage.valueAt input slot) (buffer.map Prod.snd) := by
  obtain ⟨repaid, debts, replayed, debt, _, fees⟩ := funded_credit_usage_inputs calculated
  unfold persistFundedCreditUsage at persisted
  obtain ⟨⟨retained, writtenStore⟩, bufferedWrite, persisted⟩ := exceptSucceeded persisted
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at persisted
  obtain ⟨rfl, rfl⟩ := persisted
  have persisted := bufferedWrite
  unfold persistFundedCreditUsageWithBuffer at persisted
  obtain ⟨⟨merged, exits⟩, traced, persisted⟩ := exceptSucceeded persisted
  have same := Result.ok_injective (replayed.symm.trans (controller_result_accepted traced))
  simp only [Prod.mk.injEq] at same
  obtain ⟨rfl, rfl⟩ := same
  obtain ⟨⟨loaded, buffer⟩, buffered, persisted⟩ := exceptSucceeded persisted
  obtain ⟨_, written, persisted⟩ := exceptSucceeded persisted
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at persisted
  obtain ⟨rfl, rfl⟩ := persisted
  refine ⟨repaid, debts, loaded, buffer, replayed, debt, fees, buffered, rfl, ?_⟩
  intro slot
  have written := PoolSupplyHost.exceptUnmap written
  have projected := ControllerSupplyHost.persisted_spoke_usage_batch_values written slot
  rw [← buffer_credit_usage_batch_preserves_values buffered slot]
  exact projected

/-- Link the admitted Credit calculation to spoke usage and position writes. -/
noncomputable def writeFundedCreditPositions (call : PoolCall) (check : StellarAsset.Authorize)
    (payer : StellarAsset.Address) (env : ControllerRepayHost.Env) (account receiver : Account)
    (ctx : Cache) (offered : RepayOffers) (plan : Plan) (controller : GuestLedger.Context)
    (borrowerId receiverId : U64) (before : GuestLedger.State) :
    Except SupplyError (CreditResult × GuestLedger.State) := do
  let (result, announced) ← calculateFundedCredit call check payer env account receiver ctx offered plan
    before (some (controller.contractId, borrowerId))
  let (usage, usageStore) ← persistFundedCreditUsage controller call.address env account result
    (GuestLedger.commitStorageFrame announced.store)
  let rows ← (encodeCreditPositionRows call.address result).mapError .boundary
  let store ← (persistCreditPositionRows controller call.address account.spoke_id
    usage usageStore borrowerId receiverId rows).mapError .storage
  return (result, {announced with store := GuestLedger.startStorageFrame store})

/-- Link the calculated accounts directly to the three persistent position
rows. The summary event survives the writes and other slot values frame. -/
theorem funded_credit_positions_persist_exact
    {call check payer env account receiver ctx offered plan controller borrowerId receiverId before result after}
    (ran : writeFundedCreditPositions call check payer env account receiver ctx offered plan controller
      borrowerId receiverId before = .ok (result, after))
    (distinct : borrowerId ≠ receiverId) :
    ∃ announced usageRows usageStore rows,
      calculateFundedCredit call check payer env account receiver ctx offered plan before
        (some (controller.contractId, borrowerId)) = .ok (result, announced) ∧
      persistFundedCreditUsage controller call.address env account result
        (GuestLedger.commitStorageFrame announced.store) = .ok (usageRows, usageStore) ∧
      encodeCreditPositionRows call.address result = .ok rows ∧
      after.events = announced.events ∧
      let store := GuestLedger.commitStorageFrame after.store
      let borrowerSupply := controller.storage.slot .persistent (supplyPositionsKey borrowerId)
      let borrowerDebt := controller.storage.slot .persistent (borrowPositionsKey borrowerId)
      let receiverSupply := controller.storage.slot .persistent (supplyPositionsKey receiverId)
      Storage.valueAt store borrowerSupply = positionMapValue rows.borrowerSupply ∧
      Storage.valueAt store borrowerDebt = positionMapValue rows.borrowerDebt ∧
      Storage.valueAt store receiverSupply = positionMapValue rows.receiverSupply ∧
      ∀ slot, slot ≠ borrowerSupply → slot ≠ borrowerDebt → slot ≠ receiverSupply →
        Storage.valueAt store slot =
          ControllerSupplyHost.spokeUsageValueAfter controller call.address account.spoke_id
            slot (Storage.valueAt usageStore slot) usageRows := by
  unfold writeFundedCreditPositions at ran
  obtain ⟨⟨credit, announced⟩, calculated, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨usageRows, usageStore⟩, usage, ran⟩ := exceptSucceeded ran
  obtain ⟨rows, encoded, ran⟩ := exceptSucceeded ran
  obtain ⟨store, persisted, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  refine ⟨announced, usageRows, usageStore, rows, calculated, usage, PoolSupplyHost.exceptUnmap encoded, rfl, ?_⟩
  simpa only [GuestLedger.commit_untouched_storage] using
    persisted_credit_position_rows_exact distinct (PoolSupplyHost.exceptUnmap persisted)

/-- The final position writes leave the replayed usage values in storage. -/
theorem funded_credit_usage_writeback_exact
    {call check payer env account receiver ctx offered plan controller borrowerId receiverId before result after}
    (ran : writeFundedCreditPositions call check payer env account receiver ctx offered plan controller
      borrowerId receiverId before = .ok (result, after))
    (distinct : borrowerId ≠ receiverId) :
    ∃ announced repaid debts loaded buffer,
      calculateFundedCredit call check payer env account receiver ctx offered plan before
        (some (controller.contractId, borrowerId)) = .ok (result, announced) ∧
      repaymentUsageDebits env account result.repayments = .ok (repaid, debts) ∧
      repaid.borrow_positions = result.borrower.borrow_positions ∧
      (creditUsageExits debts result.fees).foldlM
        (bufferCreditUsage controller call.address env account.spoke_id)
        (GuestLedger.commitStorageFrame announced.store, []) = .ok (loaded, buffer) ∧
      ∀ market,
        let slot := controller.storage.slot .persistent
          (ControllerSupplyHost.spokeUsageKey call.address account.spoke_id market)
        Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
          ControllerSupplyHost.spokeUsageValueAfter controller call.address account.spoke_id slot
            (Storage.valueAt (GuestLedger.commitStorageFrame announced.store) slot) (buffer.map Prod.snd) := by
  obtain ⟨announced, _, _, _, calculated, usage, _, _, _, _, _, frame⟩ :=
    funded_credit_positions_persist_exact ran distinct
  obtain ⟨repaid, debts, loaded, buffer, replayed, debt, _, buffered, rfl, values⟩ :=
    funded_credit_usage_persists_buffer calculated usage
  refine ⟨announced, repaid, debts, loaded, buffer, calculated, replayed, debt, buffered, ?_⟩
  intro market
  dsimp only
  rw [frame]
  · rw [values, ControllerSupplyHost.spoke_usage_value_after_replay]
  all_goals
    simp (config := {decide := true}) [Storage.Context.slot, ControllerSupplyHost.spokeUsageKey,
      supplyPositionsKey, borrowPositionsKey, accountKey]

theorem funded_credit_position_write_failure_rolls_back
    {call check payer env account receiver ctx offered plan controller borrowerId receiverId before error}
    (failed : writeFundedCreditPositions call check payer env account receiver ctx offered plan controller
      borrowerId receiverId before = .error error) :
    Transaction.step (fun state () =>
      writeFundedCreditPositions call check payer env account receiver ctx offered plan controller
        borrowerId receiverId state) before () = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem funded_credit_usage_write_failure_rolls_back
    {call check payer env account receiver ctx offered plan controller borrowerId receiverId before
      credit announced error}
    (calculated : calculateFundedCredit call check payer env account receiver ctx offered plan before
      (some (controller.contractId, borrowerId)) = .ok (credit, announced))
    (rejected : persistFundedCreditUsage controller call.address env account credit
      (GuestLedger.commitStorageFrame announced.store) = .error error) :
    Transaction.step (fun state () =>
      writeFundedCreditPositions call check payer env account receiver ctx offered plan controller
        borrowerId receiverId state) before () = (.error error, before) :=
  funded_credit_position_write_failure_rolls_back
    (by simp [writeFundedCreditPositions, calculated, rejected, Bind.bind, Except.bind])

/-- A failure in the receiver's usage persist restores the transaction even
after the first persist, borrower position writes and borrower TTL renewal. -/
theorem funded_credit_second_usage_write_failure_rolls_back
    {call check payer env account receiver ctx offered plan controller borrowerId receiverId before
      credit announced usage firstStore rows borrowerStore error}
    (calculated : calculateFundedCredit call check payer env account receiver ctx offered plan before
      (some (controller.contractId, borrowerId)) = .ok (credit, announced))
    (first : persistFundedCreditUsage controller call.address env account credit
      (GuestLedger.commitStorageFrame announced.store) = .ok (usage, firstStore))
    (encoded : encodeCreditPositionRows call.address credit = .ok rows)
    (borrower : persistBorrowerPositionRows controller firstStore borrowerId rows.borrowerSupply
      rows.borrowerDebt = .ok borrowerStore)
    (second : persistCreditUsageRows controller call.address account.spoke_id usage borrowerStore = .error error) :
    Transaction.step (fun state () =>
      writeFundedCreditPositions call check payer env account receiver ctx offered plan controller
        borrowerId receiverId state) before () = (.error (.storage error), before) :=
  funded_credit_position_write_failure_rolls_back (by
    simp [writeFundedCreditPositions, persistCreditPositionRows, calculated, first, encoded,
      borrower, second, Bind.bind, Except.bind, Except.mapError])

private def creditReceiverDeltaData (address : Nat → RuntimeVal) (entry : Seizure)
    (update : controller_aeneas.types.AccountPosition × I128) : RuntimeVal :=
  let (position, amount) := update
  ControllerSupplyHost.depositPositionDelta 15 entry.hub_asset.hub_id (address entry.hub_asset.asset)
    position.scaled_amount entry.market_index.supply_index amount position

/-- Encode the optional receiver delta with the final supply balance and
risk fields returned by the extracted production event calculation. -/
noncomputable def creditReceiverDelta (env : ControllerRepayHost.Env) (address : Nat → RuntimeVal)
    (receiver : Account) (entry : Seizure) : Except SupplyError (Option RuntimeVal) := do
  let update ← controllerResult (controller_aeneas.positions.liquidation.apply.share_credit_update
    env receiver entry)
  return update.map (creditReceiverDeltaData address entry)

theorem credit_receiver_delta_exact {env address receiver entry update}
    (ran : creditReceiverDelta env address receiver entry = .ok update) :
    ∃ delta,
      controller_aeneas.positions.liquidation.apply.share_credit_update env receiver entry = .ok delta ∧
      update = delta.map (creditReceiverDeltaData address entry) := by
  unfold creditReceiverDelta at ran
  obtain ⟨delta, computed, encoded⟩ := exceptSucceeded ran
  exact ⟨delta, controller_result_accepted computed, (Except.ok.inj encoded).symm⟩

private theorem credit_receiver_delta_list_exact {env address receiver entries updates}
    (ran : entries.mapM (creditReceiverDelta env address receiver) = .ok updates) :
    List.Forall₂ (fun entry update => ∃ delta,
      controller_aeneas.positions.liquidation.apply.share_credit_update env receiver entry = .ok delta ∧
      update = delta.map (creditReceiverDeltaData address entry)) entries updates := by
  induction entries generalizing updates with
  | nil =>
    change Except.ok [] = .ok updates at ran
    obtain rfl := Except.ok.inj ran
    exact .nil
  | cons entry rest ih =>
    rw [List.mapM_cons] at ran
    obtain ⟨delta, head, ran⟩ := exceptSucceeded ran
    obtain ⟨tail, done, ran⟩ := exceptSucceeded ran
    change Except.ok (delta :: tail) = .ok updates at ran
    obtain rfl := Except.ok.inj ran
    exact .cons (credit_receiver_delta_exact head) (ih done)

/-- Stage the receiver's position event. The caller supplies the receiver
account and passes the event buffer after the borrower's batch.
Credit admission requires Normal mode for existing receivers and creates
fresh receivers in Normal mode. Empty receiver deltas emit nothing. -/
noncomputable def publishCreditReceiverBatch (env : ControllerRepayHost.Env) (address : Nat → RuntimeVal)
    (controller : BitVec 256) (receiverId : U64)
    (result : CreditResult) (before : GuestLedger.State) :
    Except SupplyError GuestLedger.State := do
  let updates ← result.permitted.mapM (creditReceiverDelta env address result.receiver)
  let deposits := updates.filterMap id
  if deposits.isEmpty then return before
  let data := ControllerSupplyHost.positionBatchData receiverId (address result.receiver.owner)
    result.receiver.spoke_id 0#u32 deposits []
  let events := GuestEvents.record before.events controller ControllerSupplyHost.supplyBatchTopics data
  return {before with events := events}

theorem credit_receiver_batch_exact {env address controller receiverId result before after}
    (ran : publishCreditReceiverBatch env address controller receiverId result before =
      .ok after) :
    ∃ updates,
      List.Forall₂ (fun entry update => ∃ delta,
        controller_aeneas.positions.liquidation.apply.share_credit_update env result.receiver entry = .ok delta ∧
        update = delta.map (creditReceiverDeltaData address entry)) result.permitted updates ∧
      after.store = before.store ∧
      after.events.toList = before.events.toList ++
        if (updates.filterMap id).isEmpty then [] else
          [⟨controller, ControllerSupplyHost.supplyBatchTopics,
            ControllerSupplyHost.positionBatchData receiverId (address result.receiver.owner)
              result.receiver.spoke_id 0#u32 (updates.filterMap id) [], false⟩] := by
  unfold publishCreditReceiverBatch at ran
  obtain ⟨updates, computed, ran⟩ := exceptSucceeded ran
  refine ⟨updates, credit_receiver_delta_list_exact computed, ?_⟩
  cases empty : (updates.filterMap id).isEmpty with
  | false =>
    simp only [empty, Bool.false_eq_true, ↓reduceIte, Pure.pure, Except.pure, Except.ok.injEq] at ran
    subst after
    refine ⟨rfl, ?_⟩
    simpa only [empty, Bool.false_eq_true, ↓reduceIte] using GuestEvents.record_order _ _ _ _
  | true =>
    simp only [empty, ↓reduceIte, Pure.pure, Except.pure, Except.ok.injEq] at ran
    subst after
    simp

/-- The receiver finalizer starts after the borrower's event. It calculates
the receiver delta first, persists the retained usage buffer and receiver
supply row, then exposes the staged event with those writes. -/
noncomputable def finalizeCreditReceiver (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : ControllerRepayHost.Env) (spoke : U32) (receiverId : U64)
    (result : CreditResult) (usage : UsageRows) (before : GuestLedger.State) :
    Except SupplyError GuestLedger.State := do
  let staged ← publishCreditReceiverBatch env address controller.contractId receiverId result before
  let row ← (encodePositionRows address supplyPositionVal result.receiver.supply_positions).mapError .boundary
  let written ← (persistCreditUsageRows controller address spoke usage
    (GuestLedger.commitStorageFrame before.store)).mapError .storage
  let store ← (persistReceiverSupplyRow controller written receiverId row).mapError .storage
  return {staged with store := GuestLedger.startStorageFrame store}

theorem finalized_credit_receiver_matches_writes_and_event
    {controller address env spoke receiverId result usage before after}
    (ran : finalizeCreditReceiver controller address env spoke receiverId result usage before =
      .ok after) :
    ∃ staged persisted row,
      publishCreditReceiverBatch env address controller.contractId receiverId result before =
        .ok staged ∧
      persistCreditUsageRows controller address spoke usage (GuestLedger.commitStorageFrame before.store) =
        .ok persisted ∧
      encodePositionRows address supplyPositionVal result.receiver.supply_positions = .ok row ∧
      after.events = staged.events ∧
      Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (controller.storage.slot .persistent (supplyPositionsKey receiverId)) = positionMapValue row := by
  unfold finalizeCreditReceiver at ran
  obtain ⟨staged, event, ran⟩ := exceptSucceeded ran
  obtain ⟨row, encoded, ran⟩ := exceptSucceeded ran
  obtain ⟨persisted, usage, ran⟩ := exceptSucceeded ran
  obtain ⟨store, account, ran⟩ := exceptSucceeded ran
  change Except.ok _ = .ok after at ran
  obtain rfl := Except.ok.inj ran
  have written := PoolSupplyHost.exceptUnmap account
  unfold persistReceiverSupplyRow at written
  obtain ⟨_, put, renewed⟩ := exceptSucceeded written
  refine ⟨staged, persisted, row, event, PoolSupplyHost.exceptUnmap usage,
    PoolSupplyHost.exceptUnmap encoded, rfl, ?_⟩
  simpa only [GuestLedger.commit_untouched_storage] using
    (renew_account_position_keys_preserves_values renewed _).trans (write_account_position_map_exact put).1

/-- Reject the receiver finalizer without exposing its staged event when
the second usage write fails. The enclosing transaction owns rollback of
the earlier borrower and Pool effects. -/
theorem credit_receiver_usage_failure_suppresses_batch
    {controller address env spoke receiverId result usage before staged row error}
    (event : publishCreditReceiverBatch env address controller.contractId receiverId result before =
      .ok staged)
    (encoded : encodePositionRows address supplyPositionVal result.receiver.supply_positions = .ok row)
    (failed : persistCreditUsageRows controller address spoke usage (GuestLedger.commitStorageFrame before.store) =
      .error error) :
    finalizeCreditReceiver controller address env spoke receiverId result usage before =
      .error (.storage error) := by
  simp [finalizeCreditReceiver, event, encoded, failed, Bind.bind, Except.bind, Except.mapError]

abbrev CreditSeizureRow := Seizure × controller_aeneas.types.AccountPosition

def creditBorrowerSeizureDelta (address : Nat → RuntimeVal) (row : CreditSeizureRow) : RuntimeVal :=
  let (entry, position) := row
  ControllerSupplyHost.depositPositionDelta 5 entry.hub_asset.hub_id (address entry.hub_asset.asset)
    position.scaled_amount entry.market_index.supply_index entry.amount position

/-- Production uses the Pool mutation's actual amount after any refund,
its borrow index, and its resulting scaled balance. -/
def creditBorrowerRepayDelta (address : Nat → RuntimeVal) (leg : RepaymentLeg) : RuntimeVal :=
  let (action, mutation) := leg
  .vector [.u32 4, .u32 action.hub_asset.hub_id.bv, address action.hub_asset.asset,
    .int128 .signed mutation.position.scaled_amount.bv,
    .int128 .signed mutation.market_index.borrow_index.bv, .int128 .signed mutation.actual_amount.bv]

structure AssetMergeState where
  borrower : Account
  cache : Cache
  store : GuestLedger.Store
  usage : UsageBuffer
  deposits : List RuntimeVal

def assetSeizureDelta (address : Nat → RuntimeVal) (key : PositionKey)
    (mutation : MutationResult) (position : controller_aeneas.types.AccountPosition) : RuntimeVal :=
  ControllerSupplyHost.depositPositionDelta 5 key.hub_id (address key.asset)
    position.scaled_amount mutation.market_index.supply_index mutation.actual_amount position

/-- Mirror the production liquidation leg with restamping disabled.
The Host bridge supplies the live usage read and event buffer. -/
noncomputable def mergeAssetSeizureLeg (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : ControllerRepayHost.Env) (before : AssetMergeState)
    (leg : AssetSeizureEntry × MutationResult) : Except SupplyError AssetMergeState := do
  let (entry, mutation) := leg
  let key := entry.action.hub_asset
  let outcome ← controllerResult
    (controller_aeneas.positions.LegOutcome.Insts.CoreConvertFromShared0PoolPositionMutation.from mutation)
  let ((position, debit), indexed) ← controllerResult
    (controller_aeneas.positions.withdraw_settlement.prepare_withdraw_merge env
      before.borrower key outcome before.cache)
  let (store, usage) ← bufferCreditUsage controller address env before.borrower.spoke_id
    (before.store, before.usage) ⟨⟨key.hub_id, key.asset⟩, .Supply, debit⟩
  let (borrower, cache) ← controllerResult
    (controller_aeneas.positions.withdraw_settlement.finish_withdraw_merge before.borrower
      .LiqSeize key outcome position indexed)
  return ⟨borrower, cache, store, usage, before.deposits ++ [assetSeizureDelta address key mutation position]⟩

/-- Reconcile a backed Pool payout with the Controller's supply-share usage
counter using the same previous position, returned shares, and live index. -/
theorem withdraw_pool_payout_uses_controller_share_debit
    (env : ControllerRepayHost.Env) (account : Account)
    (entry : pool_aeneas.types.pool.PoolWithdrawEntry) (outcome : pool_aeneas.ops.withdraw.WithdrawOutcome)
    (cache : Cache) (raw : controller_aeneas.types.AccountPositionRaw)
    (usage : controller_aeneas.types.SpokeUsageRaw)
    (held : mapLookup account.supply_positions ⟨entry.action.hub_asset.hub_id, entry.action.hub_asset.asset⟩ = some raw)
    (sentPosition : entry.action.position.scaled_amount = raw.scaled_amount)
    (paid : PoolSupplyHost.WithdrawPayoutBacked entry outcome) :
    let market : controller_aeneas.types.HubAssetKey := ⟨entry.action.hub_asset.hub_id, entry.action.hub_asset.asset⟩
    ∃ merged position debit indexed,
      controller_aeneas.positions.LegOutcome.Insts.CoreConvertFromShared0PoolPositionMutation.from
        (mutationResult outcome.mutation) = .ok merged ∧
      controller_aeneas.positions.withdraw_settlement.prepare_withdraw_merge env account market merged cache =
        .ok ((position, debit), indexed) ∧
      position.scaled_amount = outcome.mutation.position.scaled_amount ∧
      outcome.net_transfer.val * PoolAeneas.Proofs.tokenBaseUnitNumerator outcome.mutation.asset_decimals.val ≤
        debit.val * outcome.mutation.market_index.supply_index.val ∧
      (debit.val ≤ usage.supplied_scaled_ray.val →
        ∃ next, controller_aeneas.spoke_usage.exit_usage_row env .Supply usage debit = .ok next ∧
          next.supplied_scaled_ray.val = usage.supplied_scaled_ray.val - debit.val ∧
          next.borrowed_scaled_ray = usage.borrowed_scaled_ray) := by
  dsimp only
  let mutation := mutationResult outcome.mutation
  let merged : controller_aeneas.positions.LegOutcome :=
    ⟨mutation.position.scaled_amount, mutation.market_index, mutation.actual_amount⟩
  obtain ⟨remaining, within, backed⟩ := paid
  rw [sentPosition] at within backed
  obtain ⟨original, debit, indexes, _, prepared, _, exactDebit, _, usageEntry⟩ :=
    prepare_withdraw_merge_exact env account _ merged cache raw usage held remaining within
  refine ⟨merged, _, debit, { cache with market_indexes := indexes }, withdrawal_outcome_exact mutation, prepared,
    rfl, ?_, ?_⟩
  · rw [exactDebit]
    exact backed
  · intro available
    simpa only [exactDebit] using usageEntry available

theorem asset_seizure_merge_leg_exact {controller address env before entry mutation after}
    (ran : mergeAssetSeizureLeg controller address env before (entry, mutation) = .ok after) :
    let key := entry.action.hub_asset
    ∃ (old : controller_aeneas.types.AccountPosition) (debit : I128),
      let updated := { old with scaled_amount := mutation.position.scaled_amount }
      controller_aeneas.positions.get_supply_position_or_panic env before.borrower key = .ok old ∧
      before.cache.put_market_index key mutation.market_index = .ok after.cache ∧
      controller_aeneas.math.fp.Ray.checked_sub old.scaled_amount env mutation.position.scaled_amount = .ok debit ∧
      bufferCreditUsage controller address env before.borrower.spoke_id (before.store, before.usage)
        ⟨⟨key.hub_id, key.asset⟩, .Supply, debit⟩ = .ok (after.store, after.usage) ∧
      controller_aeneas.supply_position.update_or_remove_supply_position before.borrower key updated =
        .ok after.borrower ∧
      after.deposits = before.deposits ++ [assetSeizureDelta address key mutation updated] := by
  dsimp only
  unfold mergeAssetSeizureLeg at ran
  obtain ⟨outcome, converted, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨position, debit⟩, indexed⟩, prepared, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨store, usage⟩, used, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨borrower, cache⟩, finished, ran⟩ := exceptSucceeded ran
  cases ran
  have same := Result.ok_injective ((controller_result_accepted converted).symm.trans
    (withdrawal_outcome_exact mutation))
  subst outcome
  have staged := controller_result_accepted prepared
  unfold controller_aeneas.positions.withdraw_settlement.prepare_withdraw_merge at staged
  obtain ⟨old, read, staged⟩ := pl_bind_ok staged
  obtain ⟨_, cacheWrite, staged⟩ := pl_bind_ok staged
  obtain ⟨_, burned, staged⟩ := pl_bind_ok staged
  simp only [Result.ok.injEq, Prod.mk.injEq] at staged
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := staged
  have written := controller_result_accepted finished
  unfold controller_aeneas.positions.withdraw_settlement.finish_withdraw_merge at written
  obtain ⟨_, row, written⟩ := pl_bind_ok written
  simp only [context.Context.record_supply_position_update, bind_ok, Result.ok.injEq, Prod.mk.injEq] at written
  obtain ⟨rfl, rfl⟩ := written
  exact ⟨old, _, read, cacheWrite, burned, used, row, rfl⟩

noncomputable def mergeAssetSeizureBatch (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (env : ControllerRepayHost.Env) (before : AssetMergeState)
    (entries : List AssetSeizureEntry) (results : List MutationResult) : Except SupplyError AssetMergeState := do
  unless results.length = entries.length do throw (.boundary (.hostError 0 34))
  (entries.zip results).foldlM (mergeAssetSeizureLeg controller address env) before

theorem asset_seizure_merge_batch_order {controller address env before entries results after}
    (ran : mergeAssetSeizureBatch controller address env before entries results = .ok after) :
    results.length = entries.length ∧
      (entries.zip results).foldlM (mergeAssetSeizureLeg controller address env) before = .ok after := by
  by_cases count : results.length = entries.length
  · exact ⟨count, by simpa [mergeAssetSeizureBatch, count] using ran⟩
  · simp [mergeAssetSeizureBatch, count, Bind.bind, Except.bind] at ran

def liquidationBorrowerBatch (controller : BitVec 256) (address : Nat → RuntimeVal)
    (borrowerId : U64) (borrowerMode : U32) (borrower : Account)
    (deposits : List RuntimeVal) (repayments : List RepaymentLeg) : List GuestEvents.ContractEvent :=
  if deposits.isEmpty && repayments.isEmpty then []
  else [⟨controller, ControllerSupplyHost.supplyBatchTopics,
    ControllerSupplyHost.positionBatchData borrowerId (address borrower.owner) borrower.spoke_id
      borrowerMode deposits (repayments.map (creditBorrowerRepayDelta address)), false⟩]

structure FinalizedAssetTransfer where
  merged : AssetMergeState
  totals : Totals
  riskCache : Cache

noncomputable def finalizeAssetTransfer (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (liquidator : StellarAsset.Address) (env : ControllerRepayHost.Env)
    (borrowerId : U64) (borrowerMode : U32) (plan : Plan) (settled : AssetSeizureResult)
    (payout : GuestLedger.State) : Except SupplyError (FinalizedAssetTransfer × GuestLedger.State) := do
  let merged ← mergeAssetSeizureBatch controller address env
    ⟨settled.borrower, settled.cache, GuestLedger.commitStorageFrame payout.store, settled.repaymentUsage, []⟩ settled.entries settled.mutations
  let announced := publishLiquidationSummary (some (controller.contractId, borrowerId))
    liquidator settled.received plan.repayment.bonus payout
  let (totals, riskCache) ← controllerResult (controller_aeneas.risk.totals.calculate_account_risk_totals
    env merged.cache merged.borrower.supply_positions merged.borrower.borrow_positions)
  let persisted ← (persistCreditUsageRows controller address merged.borrower.spoke_id
    (merged.usage.map Prod.snd) merged.store).mapError .storage
  let supply ← (encodePositionRows address supplyPositionVal merged.borrower.supply_positions).mapError .boundary
  let debt ← (encodePositionRows address debtPositionVal merged.borrower.borrow_positions).mapError .boundary
  let rows ← (persistBorrowerPositionRows controller persisted borrowerId supply debt).mapError .storage
  let events := liquidationBorrowerBatch controller.contractId address borrowerId borrowerMode
    merged.borrower merged.deposits settled.repayments
  return (⟨merged, totals, riskCache⟩, { announced with
    store := GuestLedger.startStorageFrame rows
    events := announced.events ++ events.toArray })

theorem finalized_asset_transfer_persists_merge
    {controller address liquidator env borrowerId borrowerMode plan settled payout result after}
    (ran : finalizeAssetTransfer controller address liquidator env borrowerId borrowerMode
      plan settled payout = .ok (result, after)) :
    ∃ persisted supply debt,
      mergeAssetSeizureBatch controller address env
        ⟨settled.borrower, settled.cache, GuestLedger.commitStorageFrame payout.store, settled.repaymentUsage, []⟩
        settled.entries settled.mutations = .ok result.merged ∧
      controller_aeneas.risk.totals.calculate_account_risk_totals env result.merged.cache
        result.merged.borrower.supply_positions result.merged.borrower.borrow_positions =
        .ok (result.totals, result.riskCache) ∧
      persistCreditUsageRows controller address result.merged.borrower.spoke_id
        (result.merged.usage.map Prod.snd) result.merged.store = .ok persisted ∧
      encodePositionRows address supplyPositionVal result.merged.borrower.supply_positions = .ok supply ∧
      encodePositionRows address debtPositionVal result.merged.borrower.borrow_positions = .ok debt ∧
      persistBorrowerPositionRows controller persisted borrowerId supply debt =
        .ok (GuestLedger.commitStorageFrame after.store) ∧
      after.events = (publishLiquidationSummary (some (controller.contractId, borrowerId))
        liquidator settled.received plan.repayment.bonus payout).events ++
        (liquidationBorrowerBatch controller.contractId address borrowerId borrowerMode result.merged.borrower
          result.merged.deposits settled.repayments).toArray := by
  unfold finalizeAssetTransfer at ran
  obtain ⟨merged, merge, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨totals, riskCache⟩, risk, ran⟩ := exceptSucceeded ran
  obtain ⟨persisted, usageWrite, ran⟩ := exceptSucceeded ran
  obtain ⟨supply, supplyEncoded, ran⟩ := exceptSucceeded ran
  obtain ⟨debt, debtEncoded, ran⟩ := exceptSucceeded ran
  obtain ⟨rows, written, ran⟩ := exceptSucceeded ran
  cases ran
  refine ⟨persisted, supply, debt, merge, controller_result_accepted risk, PoolSupplyHost.exceptUnmap usageWrite,
    PoolSupplyHost.exceptUnmap supplyEncoded, PoolSupplyHost.exceptUnmap debtEncoded, ?_, rfl⟩
  rw [GuestLedger.commit_untouched_storage]
  exact PoolSupplyHost.exceptUnmap written

theorem finalized_asset_transfer_ledger_exact
    {controller address liquidator env borrowerId borrowerMode plan settled payout result after}
    (ran : finalizeAssetTransfer controller address liquidator env borrowerId borrowerMode
      plan settled payout = .ok (result, after)) :
    ∃ supply debt,
      encodePositionRows address supplyPositionVal result.merged.borrower.supply_positions = .ok supply ∧
      encodePositionRows address debtPositionVal result.merged.borrower.borrow_positions = .ok debt ∧
      let store := GuestLedger.commitStorageFrame after.store
      let supplySlot := controller.storage.slot .persistent (supplyPositionsKey borrowerId)
      let debtSlot := controller.storage.slot .persistent (borrowPositionsKey borrowerId)
      Storage.valueAt store supplySlot = positionMapValue supply ∧
      Storage.valueAt store debtSlot = positionMapValue debt ∧
      ∀ slot, slot ≠ supplySlot → slot ≠ debtSlot →
        Storage.valueAt store slot = ControllerSupplyHost.spokeUsageValueAfter controller address
          result.merged.borrower.spoke_id slot (Storage.valueAt result.merged.store slot)
          (result.merged.usage.map Prod.snd) := by
  obtain ⟨_, supply, debt, _, _, usageWrite, supplyEncoded, debtEncoded, written, _⟩ :=
    finalized_asset_transfer_persists_merge ran
  unfold persistBorrowerPositionRows at written
  obtain ⟨_, supplyWrite, written⟩ := exceptSucceeded written
  obtain ⟨_, debtWrite, renewed⟩ := exceptSucceeded written
  have supplyEffect := write_account_position_map_exact supplyWrite
  have debtEffect := write_account_position_map_exact debtWrite
  have renewalEffect := renew_account_position_keys_preserves_values renewed
  refine ⟨supply, debt, supplyEncoded, debtEncoded, ?_, ?_, ?_⟩
  · have distinct : controller.storage.slot .persistent (supplyPositionsKey borrowerId) ≠
        controller.storage.slot .persistent (borrowPositionsKey borrowerId) := by
      simp (config := {decide := true}) [Storage.Context.slot, supplyPositionsKey, borrowPositionsKey, accountKey]
    rw [renewalEffect, debtEffect.2 _ distinct, supplyEffect.1]
  · rw [renewalEffect, debtEffect.1]
  · intro slot outsideSupply outsideDebt
    rw [renewalEffect, debtEffect.2 _ outsideDebt, supplyEffect.2 _ outsideSupply]
    exact ControllerSupplyHost.persisted_spoke_usage_batch_values usageWrite slot

noncomputable def settleFundedAssetTransfer (controller : GuestLedger.Context) (call : PoolCall)
    (check : StellarAsset.Authorize) (liquidator : StellarAsset.Address) (env : ControllerRepayHost.Env)
    (account : Account) (ctx : Cache) (offered : RepayOffers) (plan : Plan)
    (borrowerId : U64) (borrowerMode : U32) (before : GuestLedger.State)
    (listing : Bool → RepayLegGate := fun _ _ state => .ok state) :
    Except SupplyError (FinalizedAssetTransfer × GuestLedger.State) := do
  let (settled, payout) ← executeFundedAssetSeizure controller call check liquidator env account ctx offered plan before listing
  finalizeAssetTransfer controller call.address liquidator env borrowerId borrowerMode plan settled payout

/-- The modeled Transfer settlement sends the receipt-adjusted seizures
to the extracted withdrawal preparation. It computes health from the
positions merged from the Pool's returned mutations, before cleanup. -/
theorem funded_transfer_seize_all_health
    {controller call check liquidator env account ctx offered plan borrowerId borrowerMode before listing result after}
    (ran : settleFundedAssetTransfer controller call check liquidator env account ctx offered plan
      borrowerId borrowerMode before listing = .ok (result, after))
    {payments snap bounds curve normalizationCtx} (planCtx : Cache)
    (normalized : NormSpec normalizationCtx account payments env snap bounds curve plan.repayment)
    (estimateDomain : EstDomain snap bounds curve)
    (proportionRounded : 0 < snap.total_collateral.val →
      FixedPoint.HalfUpSpec.IsHalfUp (snap.weighted_collateral.val * 10^18)
        snap.total_collateral.val snap.proportion_seized.val)
    (maximum : controller_aeneas.positions.liquidation.curve.max_bonus_for_threshold env
      snap.proportion_seized = .ok bounds.max)
    (unhealthy : snap.hf.val < 10^18)
    (seizeAll : plan.repayment.seize_all = true)
    (planDomain : ∀ entry ∈ plan.repayment.repaid, 0 < entry.amount.val ∧ 0 ≤ entry.usd_wad.val)
    (addressRoundTrip : ∀ entry ∈ plan.repayment.repaid,
      call.addressId (call.address entry.hub_asset.asset) = some entry.hub_asset.asset)
    (snapshotValue : snap.total_collateral.val = lsum (rHU planCtx) account.supply_positions)
    (supplyDomain : ∀ row ∈ account.supply_positions, RawSupplyOK planCtx row)
    (seizures : SzOut (planLeg planCtx snap.total_collateral.val plan.repayment)
      Prod.fst planCtx account.supply_positions plan.seized)
    (safe : ∀ row ∈ plan.seized, SeizeEntryOk row)
    (hs : ∀ row ∈ result.merged.borrower.supply_positions, RawSupplyOK result.merged.cache row)
    (hb : ∀ row ∈ result.merged.borrower.borrow_positions, RawDebtOK result.merged.cache row)
    (hsfit : lsum (rCeil result.merged.cache) result.merged.borrower.supply_positions < 2^127)
    (hbfit : lsum (rDebt .Ceil result.merged.cache) result.merged.borrower.borrow_positions < 2^127) :
    ∃ settled payout repaid repayCtx permitted checked,
      executeFundedAssetSeizure controller call check liquidator env account ctx offered plan before listing =
        .ok (settled, payout) ∧
      prepareAssetSeizureBatch env repaid permitted repayCtx = .ok (settled.borrower, settled.cache, settled.entries) ∧
      invokeAssetSeizureChild call liquidator checked settled.entries = .ok (settled.mutations, payout) ∧
      settled.entries.map (fun entry => (entry.action.hub_asset, entry.action.amount, entry.protocol_fee)) =
        permitted.map (fun entry => (entry.hub_asset, entry.amount, entry.protocol_fee)) ∧
      SeizeAllRepaymentBacked planCtx account.supply_positions plan.repayment settled.received.val permitted ∧
      (settled.received.val = 0 → ∀ e ∈ permitted,
        e.scaled_amount.val = 0 ∧ e.bonus_scaled.val = 0 ∧ e.amount.val = 0 ∧ e.protocol_fee.val = 0) ∧
      result.riskCache = result.merged.cache ∧
      result.totals.weighted_collateral.val = lsum (rLt result.riskCache) result.merged.borrower.supply_positions ∧
      result.totals.total_debt.val = lsum (rDebt .Ceil result.riskCache) result.merged.borrower.borrow_positions ∧
      result.totals.health_factor.val =
        (if result.totals.total_debt.val = 0 then 2^127 - 1
         else min (2^127 - 1) (result.totals.weighted_collateral.val * 10^18 / result.totals.total_debt.val)) ∧
      (∀ tracked : PoolSupplyHost.Key → Prop,
        (∀ entry ∈ settled.entries,
          call.addressId (call.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset) →
        (∀ entry ∈ settled.entries, tracked (poolAction entry.action).hub_asset) →
        (∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
          call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame checked.store) key) →
        ∃ transfers : List (PoolSupplyHost.StagedWithdrawLeg × GuestLedger.State),
          settled.mutations = transfers.map (fun payment => mutationResult payment.1.outcome.mutation) ∧
          usdSum plan.repayment.repaid *
              (2 * lsum (fun row => row.2.1.outcome.net_transfer.val * seizureNativeQuote row.1)
                (permitted.zip transfers)) ≤
            settled.received.val * seizeAllValueCeiling planCtx account.supply_positions plan.repayment +
              usdSum plan.repayment.repaid *
                seizureRequestRounding (usdSum plan.repayment.repaid) settled.received.val permitted) := by
  unfold settleFundedAssetTransfer at ran
  obtain ⟨⟨settled, payout⟩, paid, finalized⟩ := exceptSucceeded ran
  obtain ⟨_, repaid, repayCtx, _, _, permitted, checked, measured, total, scaling, _, prepared, withdrew⟩ :=
    funded_asset_seizure_uses_measured_repayment paid
  obtain ⟨_, nonneg, _, adjusted⟩ :=
    linked_repayment_adjusts_seizures measured total scaling (normalized_repayment_usd_fits normalized)
      planDomain addressRoundTrip (fun _ => safe)
  have backing := liquidation_measured_seize_all_share_value_bound normalized seizeAll
    estimateDomain proportionRounded maximum unhealthy planCtx account.supply_positions
    plan.seized permitted snapshotValue supplyDomain seizures nonneg adjusted
  obtain ⟨_, _, _, plannedPositive, _⟩ :=
    normalized.seize_all_measured_quote_coverage seizeAll (rfl : usdSum plan.repayment.repaid = _)
  obtain ⟨_, _, _, _, valuation, _⟩ := finalized_asset_transfer_persists_merge finalized
  obtain ⟨⟨totals, riskCache⟩, valued, contextEq, _, _, weighted, debt, health⟩ :=
    spec_imp_eq_ok (calculate_account_risk_totals_spec env result.merged.cache
      result.merged.borrower.supply_positions result.merged.borrower.borrow_positions hs hb hsfit hbfit)
  have same := Result.ok_injective (valued.symm.trans valuation)
  simp only [Prod.mk.injEq] at same
  obtain ⟨rfl, rfl⟩ := same
  have cacheEq : result.riskCache = result.merged.cache := contextEq
  have requests := (asset_seizure_requests_exact prepared).2
  refine ⟨settled, payout, repaid, repayCtx, permitted, checked, paid, prepared, withdrew, requests, backing,
    fun noCredit => zero_credit_seizure_amounts plannedPositive (by simpa only [noCredit] using adjusted),
    cacheEq, by rw [cacheEq]; exact weighted, by rw [cacheEq]; exact debt,
    by rw [weighted, debt]; exact health, ?_⟩
  intro tracked identity covers healthy
  obtain ⟨transfers, mutations, paidLegs⟩ :=
    asset_seizure_child_payment_bounds tracked withdrew identity covers healthy
  obtain ⟨quotes, receiptBound⟩ := liquidation_seize_all_request_value_bound seizeAll plannedPositive
    supplyDomain seizures adjusted backing
  have nativeAmounts := paidLegs.imp (fun _ _ leg => leg.2.2.2.1.trans leg.2.2.2.2)
  have netValue {entries : List AssetSeizureEntry} {transfers : List (PoolSupplyHost.StagedWithdrawLeg × GuestLedger.State)}
      (bounds : List.Forall₂ (fun entry payment => payment.1.outcome.net_transfer.val ≤ entry.action.amount.val)
        entries transfers) (permitted : List Seizure)
      (requests : entries.map (fun entry => (entry.action.hub_asset, entry.action.amount, entry.protocol_fee)) =
        permitted.map (fun entry => (entry.hub_asset, entry.amount, entry.protocol_fee)))
      (quotes : ∀ entry ∈ permitted, 0 ≤ seizureNativeQuote entry) :
      lsum (fun row => row.2.1.outcome.net_transfer.val * seizureNativeQuote row.1) (permitted.zip transfers) ≤
        lsum (fun entry => entry.amount.val * seizureNativeQuote entry) permitted := by
    induction bounds generalizing permitted with
    | nil =>
      cases permitted with
      | nil => simp
      | cons entry rest => simp at requests
    | @cons req payment reqs rest net _ ih =>
      cases permitted with
      | nil => simp at requests
      | cons entry tail =>
        obtain ⟨same, remaining⟩ := List.cons.inj requests
        have amount : req.action.amount = entry.amount :=
          congrArg (fun row : PositionKey × I128 × I128 => row.2.1) same
        rw [amount] at net
        have leg := mul_le_mul_of_nonneg_right net (quotes entry (by simp))
        simpa [List.zip, lsum_cons] using
          add_le_add leg (ih tail remaining (fun row mem => quotes row (List.mem_cons_of_mem _ mem)))
  have payoutBound := netValue nativeAmounts permitted requests quotes
  refine ⟨transfers, mutations, ?_⟩
  exact (mul_le_mul_of_nonneg_left
    (mul_le_mul_of_nonneg_left payoutBound (by norm_num : (0 : Int) ≤ 2)) plannedPositive.le).trans receiptBound

theorem asset_transfer_finalization_failure_rolls_back
    {controller call check liquidator env account ctx offered plan borrowerId borrowerMode before listing settled payout error}
    (paid : executeFundedAssetSeizure controller call check liquidator env account ctx offered plan before listing =
      .ok (settled, payout))
    (failed : finalizeAssetTransfer controller call.address liquidator env borrowerId borrowerMode
      plan settled payout = .error error) :
    Transaction.step
      (fun state () => settleFundedAssetTransfer controller call check liquidator env account ctx offered plan
        borrowerId borrowerMode state listing) before () = (.error error, before) := by
  apply Transaction.step_error
  simp [settleFundedAssetTransfer, paid, failed, Bind.bind, Except.bind]

/-- The two vectors carry the gross seizure and repayment in their
respective production order. The Controller omits the batch if both are empty. -/
def creditBorrowerBatchEvents (controller : BitVec 256) (address : Nat → RuntimeVal)
    (borrowerId : U64) (borrowerMode : U32) (result : CreditResult)
    (seizures : List CreditSeizureRow) : List GuestEvents.ContractEvent :=
  liquidationBorrowerBatch controller address borrowerId borrowerMode result.borrower
    (seizures.map (creditBorrowerSeizureDelta address)) result.repayments

private noncomputable def commitFundedCredit (call : PoolCall) (env : ControllerRepayHost.Env)
    (controller : GuestLedger.Context) (spoke : U32) (borrowerId receiverId : U64) (borrowerMode : U32)
    (result : CreditResult) (announced : GuestLedger.State) (seizures : List CreditSeizureRow)
    (buffer : UsageBuffer) (firstStore : GuestLedger.Store) :
    Except SupplyError ((CreditResult × UsageBuffer) × GuestLedger.State) := do
  let supply ← (encodePositionRows call.address supplyPositionVal result.borrower.supply_positions).mapError .boundary
  let debt ← (encodePositionRows call.address debtPositionVal result.borrower.borrow_positions).mapError .boundary
  let written ← (persistBorrowerPositionRows controller firstStore borrowerId supply debt).mapError .storage
  let borrowerEvents := creditBorrowerBatchEvents controller.contractId call.address borrowerId
    borrowerMode result seizures
  let borrowerLedger := { announced with
    store := GuestLedger.startStorageFrame written
    events := announced.events ++ borrowerEvents.toArray }
  let after ← finalizeCreditReceiver controller call.address env spoke receiverId
    result (buffer.map Prod.snd) borrowerLedger
  return ((result, buffer), after)

noncomputable def finalizeFundedCreditWithUsage (call : PoolCall) (check : StellarAsset.Authorize)
    (payer : StellarAsset.Address) (env : ControllerRepayHost.Env) (account receiver : Account)
    (ctx : Cache) (offered : RepayOffers) (plan : Plan) (controller : GuestLedger.Context)
    (borrowerId receiverId : U64) (borrowerMode : U32) (before : GuestLedger.State)
    (receiverCheck : CreditReceiverCheck := fun _ _ state => .ok state) :
    Except SupplyError ((CreditResult × UsageBuffer) × GuestLedger.State) := do
  let (result, announced) ← calculateFundedCredit call check payer env account receiver ctx offered plan
    before (some (controller.contractId, borrowerId)) receiverCheck
  let (repaid, _) ← controllerResult (repaymentUsageDebits env account result.repayments)
  let (_, seizures) ← controllerResult (creditSeizureRows env repaid result.permitted)
  let (buffer, firstStore) ← persistFundedCreditUsageWithBuffer controller call.address env account result
    (GuestLedger.commitStorageFrame announced.store)
  commitFundedCredit call env controller account.spoke_id borrowerId receiverId borrowerMode result announced
    seizures buffer firstStore

noncomputable def finalizeFundedCredit (call : PoolCall) (check : StellarAsset.Authorize)
    (payer : StellarAsset.Address) (env : ControllerRepayHost.Env) (account receiver : Account)
    (ctx : Cache) (offered : RepayOffers) (plan : Plan) (controller : GuestLedger.Context)
    (borrowerId receiverId : U64) (borrowerMode : U32) (before : GuestLedger.State)
    (receiverCheck : CreditReceiverCheck := fun _ _ state => .ok state) :
    Except SupplyError (CreditResult × GuestLedger.State) := do
  let ((result, _), after) ← finalizeFundedCreditWithUsage call check payer env account receiver ctx offered plan
    controller borrowerId receiverId borrowerMode before receiverCheck
  return (result, after)

/-- The summary follows the Pool fee child. The borrower batch then uses
the extracted post-debit rows and linked repayment mutations. The receiver
can append a batch only after the borrower event and before cleanup. -/
theorem finalized_funded_credit_event_order
    {call check payer env account receiver ctx offered plan controller borrowerId receiverId
      borrowerMode before result after receiverCheck}
    (ran : finalizeFundedCredit call check payer env account receiver ctx offered plan controller
      borrowerId receiverId borrowerMode before receiverCheck = .ok (result, after)) :
    ∃ repaymentLedger checked settled repaid debts seizures updates,
      receiverCheck receiver result.permitted repaymentLedger = .ok checked ∧
      invokeCreditFeeChild call checked result.fees = .ok settled ∧
      repaymentUsageDebits env account result.repayments = .ok (repaid, debts) ∧
      creditSeizureRows env repaid result.permitted = .ok (result.borrower, seizures) ∧
      List.Forall₂ (fun entry update => ∃ delta,
        controller_aeneas.positions.liquidation.apply.share_credit_update env result.receiver entry = .ok delta ∧
        update = delta.map (creditReceiverDeltaData call.address entry)) result.permitted updates ∧
      after.events.toList = settled.events.toList ++
        [⟨controller.contractId, liquidationTopics,
          liquidationData payer borrowerId result.received plan.repayment.bonus, false⟩] ++
        creditBorrowerBatchEvents controller.contractId call.address borrowerId borrowerMode result seizures ++
        (if (updates.filterMap id).isEmpty then [] else
          [⟨controller.contractId, ControllerSupplyHost.supplyBatchTopics,
            ControllerSupplyHost.positionBatchData receiverId (call.address result.receiver.owner)
              result.receiver.spoke_id 0#u32 (updates.filterMap id) [], false⟩]) := by
  unfold finalizeFundedCredit at ran
  obtain ⟨⟨⟨_, _⟩, _⟩, core, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  have ran := core
  unfold finalizeFundedCreditWithUsage commitFundedCredit at ran
  obtain ⟨⟨calculated, announced⟩, calculation, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨repaid, debts⟩, repayment, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨borrower, seizures⟩, seizure, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨usage, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨finished, receiverWrite, ran⟩ := exceptSucceeded ran
  have same := Prod.mk.inj (Except.ok.inj ran)
  rw [← (Prod.mk.inj same.1).1, ← same.2]
  obtain ⟨expected, expectedDebts, replayed, _, debited, _⟩ := funded_credit_usage_inputs calculation
  have sameRepayment := Prod.mk.inj
    (Result.ok_injective (replayed.symm.trans (controller_result_accepted repayment)))
  rw [← sameRepayment.1] at seizure
  obtain ⟨expectedRows, rows, _⟩ :=
    credit_seizure_rows_from_debits env calculated.permitted expected calculated.borrower debited
  have actualRows := controller_result_accepted seizure
  have sameBorrower := (Prod.mk.inj (Result.ok_injective (actualRows.symm.trans rows))).1
  rw [sameBorrower] at actualRows
  obtain ⟨repaymentLedger, checked, settled, guard, feeChild, summary⟩ := funded_credit_summary_event calculation
  obtain ⟨_, _, _, event, _, _, kept, _⟩ := finalized_credit_receiver_matches_writes_and_event receiverWrite
  obtain ⟨updates, deltas, _, order⟩ := credit_receiver_batch_exact event
  refine ⟨repaymentLedger, checked, settled, expected, expectedDebts, seizures, updates, guard, feeChild, replayed,
    actualRows, deltas, ?_⟩
  rw [kept, order]
  simp only [Array.toList_append, summary]

/-- A rejected finalizer restores the original ledger, including any
borrower batch or successful Pool changes staged before a receiver error. -/
theorem finalized_funded_credit_failure_rolls_back
    {call check payer env account receiver ctx offered plan controller borrowerId receiverId
      borrowerMode before error receiverCheck}
    (failed : finalizeFundedCredit call check payer env account receiver ctx offered plan controller
      borrowerId receiverId borrowerMode before receiverCheck = .error error) :
    Transaction.step (fun state () =>
      finalizeFundedCredit call check payer env account receiver ctx offered plan controller
        borrowerId receiverId borrowerMode state receiverCheck) before () = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

abbrev LedgerAccount := ControllerSupplyHost.ExistingSupplyAccount

structure ExistingCreditRequest where
  liquidator : StellarAsset.Address
  borrowerId : U64
  payments : List ControllerSupplyHost.Payment
  receiverId : { id : U64 // id ≠ 0#u64 }

def liquidationInvocation (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (liquidator : StellarAsset.Address) (borrowerId : U64)
    (payments : List ControllerSupplyHost.Payment) (mode : RuntimeVal) : Auth.Invocation RuntimeVal :=
  ⟨controller.contractId, "liquidate",
    [liquidator.value, .u64 borrowerId.bv, .vector (payments.map (ControllerSupplyHost.sdkPaymentVal address)), mode]⟩

def creditInvocation (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (liquidator : StellarAsset.Address) (borrowerId receiverId : U64)
    (payments : List ControllerSupplyHost.Payment) : Auth.Invocation RuntimeVal :=
  liquidationInvocation controller address liquidator borrowerId payments
    (.vector [.symbol "Credit".toUTF8, .u64 receiverId.bv])

def existingCreditInvocation (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (request : ExistingCreditRequest) : Auth.Invocation RuntimeVal :=
  creditInvocation controller address request.liquidator request.borrowerId request.receiverId.val request.payments

/-- Production checks the distinct id before loading a receiver, then
checks the spoke, Normal mode, and current owner or active delegate in order. -/
def loadExistingCreditReceiver (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (before : GuestLedger.Store)
    (borrower : LedgerAccount) (request : ExistingCreditRequest) :
    Except SorobanLean.Wasm.Trap (LedgerAccount × GuestLedger.Store) := do
  let receiverId := request.receiverId.val
  if request.borrowerId = receiverId then throw (.hostError 0 133)
  let (receiver, loaded) ← ControllerSupplyHost.loadExistingSupplyAccount controller nftAt before receiverId
  unless receiver.spoke = borrower.spoke do throw (.hostError 0 310)
  unless receiver.mode = 0#u32 do throw (.hostError 0 25)
  let (allowed, checked) ← ControllerSupplyHost.ownerOrActiveDelegate controller loaded receiverId
    request.liquidator receiver.owner
  unless allowed do throw (.hostError 0 44)
  return (receiver, checked)

theorem existing_credit_receiver_self_rejected {controller nftAt before borrower request}
    (same : request.borrowerId = request.receiverId.val) :
    loadExistingCreditReceiver controller nftAt before borrower request = .error (.hostError 0 133) := by
  simp [loadExistingCreditReceiver, same, Bind.bind, Except.bind]
  rfl

theorem existing_credit_receiver_checks_exact {controller nftAt before borrower request receiver after}
    (ran : loadExistingCreditReceiver controller nftAt before borrower request = .ok (receiver, after)) :
    request.borrowerId ≠ request.receiverId.val ∧ receiver.spoke = borrower.spoke ∧ receiver.mode = 0#u32 ∧
      ∃ loaded,
        ControllerSupplyHost.loadExistingSupplyAccount controller nftAt before request.receiverId.val =
          .ok (receiver, loaded) ∧
        ControllerSupplyHost.ownerOrActiveDelegate controller loaded request.receiverId.val request.liquidator
          receiver.owner = .ok (true, after) ∧
        ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold loadExistingCreditReceiver at ran
  by_cases distinct : request.borrowerId = request.receiverId.val
  · simp [distinct, Bind.bind, Except.bind, throwThe, throw] at ran
  · simp only [distinct, ↓reduceIte, Pure.pure, Except.pure, Bind.bind, Except.bind] at ran
    obtain ⟨⟨loadedReceiver, loaded⟩, read, ran⟩ := exceptSucceeded ran
    by_cases sameSpoke : loadedReceiver.spoke = borrower.spoke
    · by_cases normal : loadedReceiver.mode = 0#u32
      · simp only [sameSpoke, normal, ↓reduceIte] at ran
        obtain ⟨⟨allowed, checked⟩, authorized, ran⟩ := exceptSucceeded ran
        cases allowed with
        | false => contradiction
        | true =>
          change Except.ok (loadedReceiver, checked) = .ok (receiver, after) at ran
          obtain ⟨rfl, rfl⟩ := Prod.mk.inj (Except.ok.inj ran)
          exact ⟨distinct, sameSpoke, normal, loaded, read, authorized, fun slot =>
            (ControllerSupplyHost.manager_check_preserves_values authorized slot).trans
              ((ControllerSupplyHost.loaded_existing_supply_effects read).2 slot)⟩
      · simp [sameSpoke, normal, throwThe, throw] at ran
    · simp [sameSpoke, throwThe, throw] at ran

theorem existing_credit_receiver_error_order {controller nftAt before borrower request}
    (distinct : request.borrowerId ≠ request.receiverId.val) :
    (∀ error,
      ControllerSupplyHost.loadExistingSupplyAccount controller nftAt before request.receiverId.val =
        .error error →
      loadExistingCreditReceiver controller nftAt before borrower request = .error error) ∧
    ∀ receiver loaded,
      ControllerSupplyHost.loadExistingSupplyAccount controller nftAt before request.receiverId.val =
        .ok (receiver, loaded) →
      (receiver.spoke ≠ borrower.spoke →
        loadExistingCreditReceiver controller nftAt before borrower request = .error (.hostError 0 310)) ∧
      (receiver.spoke = borrower.spoke → receiver.mode ≠ 0#u32 →
        loadExistingCreditReceiver controller nftAt before borrower request = .error (.hostError 0 25)) ∧
      (receiver.spoke = borrower.spoke → receiver.mode = 0#u32 → ∀ checked,
        ControllerSupplyHost.ownerOrActiveDelegate controller loaded request.receiverId.val request.liquidator
          receiver.owner = .ok (false, checked) →
        loadExistingCreditReceiver controller nftAt before borrower request = .error (.hostError 0 44)) := by
  constructor
  · intro error read
    simp [loadExistingCreditReceiver, distinct, read, Bind.bind, Except.bind]
  · intro receiver loaded read
    refine ⟨fun wrong => ?_, fun same wrong => ?_, fun same normal checked denied => ?_⟩
    · simp [loadExistingCreditReceiver, distinct, read, wrong, Bind.bind, Except.bind]
      rfl
    · simp [loadExistingCreditReceiver, distinct, read, same, wrong, Bind.bind, Except.bind]
      rfl
    · simp [loadExistingCreditReceiver, distinct, read, same, normal, denied, Bind.bind, Except.bind]
      rfl

structure CreditAdmission where
  borrower : Account
  receiver : Account
  borrowerMode : U32

def loadLiquidationBorrower {α : Type} (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (liquidator : StellarAsset.Address)
    (borrowerId : U64) (payments : List α) (invocation : Auth.Invocation RuntimeVal)
    (before : GuestLedger.State) (authorize : StellarAsset.Authorize := StellarAsset.authorize) :
    Except SorobanLean.Wasm.Trap (LedgerAccount × GuestLedger.Store × GuestLedger.State) := do
  let framed := PoolSupplyHost.pushAuthFrame before invocation
  let authorized ← authorize framed liquidator
  if ← ControllerSupplyHost.sessionFlag controller authorized .temporary "FlashLoanOngoing" then
    throw (.hostError 0 400)
  let (borrower, loaded) ← ControllerSupplyHost.loadExistingSupplyAccount controller nftAt
    (GuestLedger.commitStorageFrame authorized.store) borrowerId
  if payments.isEmpty then throw (.hostError 0 16)
  return (borrower, loaded, authorized)

def loadCreditBorrower (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal) (liquidator : StellarAsset.Address)
    (borrowerId receiverId : U64) (payments : List ControllerSupplyHost.Payment)
    (before : GuestLedger.State) :
    Except SorobanLean.Wasm.Trap (LedgerAccount × GuestLedger.Store × GuestLedger.State) :=
  loadLiquidationBorrower controller nftAt liquidator borrowerId payments
    (creditInvocation controller address liquidator borrowerId receiverId payments) before

theorem loaded_liquidation_borrower_exact
    {α : Type} {payments : List α}
    {controller nftAt liquidator borrowerId invocation before authorize borrower loaded authorized}
    (ran : loadLiquidationBorrower controller nftAt liquidator borrowerId payments invocation before authorize =
      .ok (borrower, loaded, authorized)) :
    authorize (PoolSupplyHost.pushAuthFrame before invocation) liquidator = .ok authorized ∧
    ControllerSupplyHost.sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false ∧
    ControllerSupplyHost.loadExistingSupplyAccount controller nftAt
      (GuestLedger.commitStorageFrame authorized.store) borrowerId = .ok (borrower, loaded) ∧ payments ≠ [] := by
  unfold loadLiquidationBorrower at ran
  obtain ⟨authorized', auth, ran⟩ := exceptSucceeded ran
  obtain ⟨ongoing, flag, ran⟩ := exceptSucceeded ran
  cases ongoing with
  | true => contradiction
  | false =>
    obtain ⟨⟨borrower', loaded'⟩, read, ran⟩ := exceptSucceeded ran
    by_cases empty : payments = []
    · simp only [empty, List.isEmpty_nil, ↓reduceIte] at ran
      contradiction
    · have nonempty : payments.isEmpty = false := by simpa using empty
      simp only [nonempty, Bool.false_eq_true, ↓reduceIte, Pure.pure, Except.pure,
        Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨rfl, rfl, rfl⟩ := ran
      exact ⟨auth, flag, read, empty⟩

/-- Admission begins with typed SDK arguments and source-account or invoker
authorization. Price refresh, plan construction and settlement follow. -/
def admitExistingCredit (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (request : ExistingCreditRequest)
    (before : GuestLedger.State) : Except SorobanLean.Wasm.Trap
      (CreditAdmission × GuestLedger.State) := do
  let (borrower, loaded, authorized) ← loadCreditBorrower controller nftAt address request.liquidator
    request.borrowerId request.receiverId.val request.payments before
  let (receiver, checked) ← loadExistingCreditReceiver controller nftAt loaded borrower request
  let sourceBorrower ← ControllerSupplyHost.decodeLoadedControllerAccount addressId borrower
  let sourceReceiver ← ControllerSupplyHost.decodeLoadedControllerAccount addressId receiver
  return (⟨sourceBorrower, sourceReceiver, borrower.mode⟩,
    { authorized with store := GuestLedger.startStorageFrame checked })

theorem existing_credit_pre_receiver_errors {controller nftAt address addressId request before} :
    let framed := PoolSupplyHost.pushAuthFrame before (existingCreditInvocation controller address request)
    (∀ error, StellarAsset.authorize framed request.liquidator = .error error →
      admitExistingCredit controller nftAt address addressId request before = .error error) ∧
    ∀ authorized, StellarAsset.authorize framed request.liquidator = .ok authorized →
      (ControllerSupplyHost.sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok true →
        admitExistingCredit controller nftAt address addressId request before = .error (.hostError 0 400)) ∧
      (ControllerSupplyHost.sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false →
        ∀ borrower loaded,
          ControllerSupplyHost.loadExistingSupplyAccount controller nftAt
            (GuestLedger.commitStorageFrame authorized.store) request.borrowerId = .ok (borrower, loaded) →
          request.payments = [] →
          admitExistingCredit controller nftAt address addressId request before = .error (.hostError 0 16)) := by
  dsimp only [existingCreditInvocation]
  constructor
  · intro error denied
    simp [admitExistingCredit, loadCreditBorrower, loadLiquidationBorrower, denied, Bind.bind, Except.bind]
  · intro authorized allowed
    refine ⟨fun flash => ?_, fun flash borrower loaded read empty => ?_⟩
    · simp [admitExistingCredit, loadCreditBorrower, loadLiquidationBorrower, allowed, flash, Bind.bind, Except.bind]
      rfl
    · have rejected : loadCreditBorrower controller nftAt address request.liquidator request.borrowerId
          request.receiverId.val request.payments before = .error (.hostError 0 16) := by
        unfold loadCreditBorrower loadLiquidationBorrower
        dsimp only
        rw [allowed]
        simp [flash, read, empty, Bind.bind, Except.bind]
        rfl
      simp [admitExistingCredit, rejected, Bind.bind, Except.bind]

theorem existing_credit_admission_exact {controller nftAt address addressId request before credit after}
    (ran : admitExistingCredit controller nftAt address addressId request before = .ok (credit, after)) :
    ∃ authorized borrower receiver loaded checked,
      StellarAsset.authorize
        (PoolSupplyHost.pushAuthFrame before (existingCreditInvocation controller address request))
        request.liquidator = .ok authorized ∧
      ControllerSupplyHost.sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false ∧
      ControllerSupplyHost.loadExistingSupplyAccount controller nftAt
        (GuestLedger.commitStorageFrame authorized.store) request.borrowerId = .ok (borrower, loaded) ∧
      request.payments ≠ [] ∧
      loadExistingCreditReceiver controller nftAt loaded borrower request = .ok (receiver, checked) ∧
      ControllerSupplyHost.decodeLoadedControllerAccount addressId borrower = .ok credit.borrower ∧
      ControllerSupplyHost.decodeLoadedControllerAccount addressId receiver = .ok credit.receiver ∧
      credit.borrowerMode = borrower.mode ∧ after = { authorized with store := GuestLedger.startStorageFrame checked } := by
  unfold admitExistingCredit at ran
  obtain ⟨⟨borrower, loaded, authorized⟩, loadedBorrower, ran⟩ := exceptSucceeded ran
  obtain ⟨auth, flag, read, nonempty⟩ := loaded_liquidation_borrower_exact loadedBorrower
  obtain ⟨⟨receiver, checked⟩, admitted, ran⟩ := exceptSucceeded ran
  obtain ⟨_, sourceBorrower, ran⟩ := exceptSucceeded ran
  obtain ⟨_, sourceReceiver, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  exact ⟨authorized, borrower, receiver, loaded, checked, auth, flag, read, nonempty, admitted,
    sourceBorrower, sourceReceiver, rfl, rfl⟩

noncomputable def creditPlanOffers (env : ControllerRepayHost.Env) (payments : List ControllerSupplyHost.Payment)
    (plan : Plan) : Except SupplyError RepayOffers := do
  let offered : RepayOffers ← (if plan.repayment.full_close then do
      let totals ← (ControllerSupplyHost.aggregateSupply env payments).mapError .boundary
      return some totals
    else pure none)
  if plan.repayment.repaid.isEmpty then throw (.boundary (.hostError 0 16))
  return offered

/-- Continue the admitted Credit call through extracted planning with the
supplied market and spoke context. For a full close the funding offers
come from the authenticated payment arguments. -/
noncomputable def planAdmittedCredit (env : ControllerRepayHost.Env) (payments : List ControllerSupplyHost.Payment)
    (borrower : Account) (prices : Cache) :
    Except SupplyError (Plan × Cache × RepayOffers) := do
  let (plan, cache) ← controllerResult (controller_aeneas.positions.liquidation.plan.build_liquidation_plan
    env borrower payments prices)
  let offered ← creditPlanOffers env payments plan
  return (plan, cache, offered)

theorem admitted_credit_plan_exact {env payments borrower prices plan cache offered}
    (ran : planAdmittedCredit env payments borrower prices = .ok (plan, cache, offered)) :
    controller_aeneas.positions.liquidation.plan.build_liquidation_plan
      env borrower payments prices = .ok (plan, cache) ∧ plan.repayment.repaid ≠ [] ∧
      (if plan.repayment.full_close then
        ∃ totals, ControllerSupplyHost.aggregateSupply env payments = .ok totals ∧ offered = some totals
      else offered = none) := by
  unfold planAdmittedCredit at ran
  obtain ⟨⟨built, ready⟩, planned, ran⟩ := exceptSucceeded ran
  obtain ⟨offers, approved, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl, rfl⟩ := ran
  unfold creditPlanOffers at approved
  obtain ⟨computedOffers, computed, approved⟩ := exceptSucceeded approved
  dsimp only at approved
  split at approved
  · contradiction
  · rename_i nonempty
    obtain rfl := Except.ok.inj approved
    refine ⟨controller_result_accepted planned, by simpa using nonempty, ?_⟩
    cases full : built.repayment.full_close with
    | false =>
      rw [full] at computed
      exact (Except.ok.inj computed).symm
    | true =>
      rw [full] at computed
      obtain ⟨totals, summed, done⟩ := exceptSucceeded computed
      exact ⟨totals, PoolSupplyHost.exceptUnmap summed, (Except.ok.inj done).symm⟩

noncomputable def planExistingCredit (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (env : ControllerRepayHost.Env) (prices : Cache)
    (request : ExistingCreditRequest) (before : GuestLedger.State) :
    Except SupplyError (CreditAdmission × Plan × Cache × RepayOffers × GuestLedger.State) := do
  let (credit, admitted) ← (admitExistingCredit controller nftAt address addressId request before).mapError .boundary
  let (plan, cache, offered) ← planAdmittedCredit env request.payments credit.borrower prices
  return (credit, plan, cache, offered, admitted)

theorem existing_credit_plan_uses_admitted_account
    {controller nftAt address addressId env prices request before credit plan cache offered after}
    (ran : planExistingCredit controller nftAt address addressId env prices request before =
      .ok (credit, plan, cache, offered, after)) :
    admitExistingCredit controller nftAt address addressId request before = .ok (credit, after) ∧
    planAdmittedCredit env request.payments credit.borrower prices = .ok (plan, cache, offered) := by
  unfold planExistingCredit at ran
  obtain ⟨⟨_, _⟩, admitted, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _, _⟩, planned, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl, rfl, rfl, rfl⟩ := ran
  exact ⟨PoolSupplyHost.exceptUnmap admitted, planned⟩

/-- Planning can renew account TTLs but leaves every ledger value intact.
Token and position changes therefore belong to later settlement. -/
theorem existing_credit_plan_preserves_ledger_values
    {controller nftAt address addressId env prices request before credit plan cache offered after}
    (ran : planExistingCredit controller nftAt address addressId env prices request before =
      .ok (credit, plan, cache, offered, after))
    (slot : Storage.Slot Auth.ContractId RuntimeVal) :
    Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  have admitted := (existing_credit_plan_uses_admitted_account ran).1
  obtain ⟨authorized, _, _, _, checked, auth, _, read, _, receiverRead, _, _, _, state⟩ :=
    existing_credit_admission_exact admitted
  have inputStore : authorized.store = before.store := by
    unfold StellarAsset.authorize at auth
    obtain ⟨_, _, done⟩ := exceptSucceeded auth
    have kept := congrArg GuestLedger.State.store (Except.ok.inj done).symm
    exact kept
  obtain ⟨_, _, _, _, _, _, receiverFrame⟩ := existing_credit_receiver_checks_exact receiverRead
  rw [state]
  change Storage.valueAt (GuestLedger.commitStorageFrame (GuestLedger.startStorageFrame checked)) slot = _
  rw [GuestLedger.commit_untouched_storage, receiverFrame slot,
    (ControllerSupplyHost.loaded_existing_supply_effects read).2 slot, inputStore]

/-- Compose existing-receiver admission, extracted planning, funded Credit
and both account finalizers. The supplied market context feeds the planner.
The result is the state immediately before production bad-debt cleanup. -/
noncomputable def executeExistingCreditBeforeCleanup (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (check : StellarAsset.Authorize)
    (env : ControllerRepayHost.Env) (prices : Cache) (request : ExistingCreditRequest)
    (before : GuestLedger.State) : Except SupplyError (CreditResult × GuestLedger.State) := do
  let (credit, plan, plannedCache, offered, admitted) ← planExistingCredit controller nftAt
    call.address call.addressId env prices request before
  finalizeFundedCredit call check request.liquidator env credit.borrower credit.receiver
    plannedCache offered plan controller request.borrowerId request.receiverId.val credit.borrowerMode
    admitted (checkCreditReceiverLimits controller call env false)

theorem existing_credit_execution_uses_live_receiver_guard
    {controller nftAt call check env prices request before result after}
    (ran : executeExistingCreditBeforeCleanup controller nftAt call check env prices request before =
      .ok (result, after)) :
    ∃ credit plan plannedCache offered admitted repaymentLedger checked settled,
      planExistingCredit controller nftAt call.address call.addressId env prices request before =
        .ok (credit, plan, plannedCache, offered, admitted) ∧
      checkCreditReceiverLimits controller call env false credit.receiver result.permitted repaymentLedger =
        .ok checked ∧
      invokeCreditFeeChild call checked result.fees = .ok settled := by
  unfold executeExistingCreditBeforeCleanup at ran
  obtain ⟨⟨credit, plan, plannedCache, offered, admitted⟩, planned, done⟩ := exceptSucceeded ran
  obtain ⟨repaymentLedger, checked, settled, _, _, _, _, guard, fee, _⟩ :=
    finalized_funded_credit_event_order done
  exact ⟨credit, plan, plannedCache, offered, admitted, repaymentLedger, checked, settled, planned, guard, fee⟩

theorem existing_credit_execution_failure_rolls_back
    {controller nftAt call check env prices request before error}
    (failed : executeExistingCreditBeforeCleanup controller nftAt call check env prices request before =
      .error error) :
    Transaction.step (fun state () =>
      executeExistingCreditBeforeCleanup controller nftAt call check env prices request state)
      before () = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- Rejecting the receipt-adjusted receiver portfolio restores the ledger
from before admission, even when the linked repayment already settled. -/
theorem existing_credit_receiver_limit_failure_rolls_back
    {controller nftAt call check env prices request before credit plan plannedCache offered admitted
      received repaid repayCtx legs repaymentLedger plannedUsd permitted error}
    (planned : planExistingCredit controller nftAt call.address call.addressId env prices request before =
      .ok (credit, plan, plannedCache, offered, admitted))
    (measured : invokeFundedLiquidationRepayWithLegs call check request.liquidator env credit.borrower
      plannedCache offered admitted plan.repayment.repaid =
        .ok (((received, repaid, repayCtx), legs), repaymentLedger))
    (total : controllerResult (controller_aeneas.positions.liquidation.math.sum_repaid_usd
      env plan.repayment.repaid) = .ok plannedUsd)
    (scaled : controllerResult (controller_aeneas.positions.liquidation.math.scale_seizures_to_received
      env plan.seized received plannedUsd) = .ok permitted)
    (denied : checkCreditReceiverLimits controller call env false credit.receiver permitted repaymentLedger =
      .error error) :
    Transaction.step (fun state () =>
      executeExistingCreditBeforeCleanup controller nftAt call check env prices request state)
      before () = (.error error, before) := by
  apply existing_credit_execution_failure_rolls_back
  simp [executeExistingCreditBeforeCleanup, planned, finalizeFundedCredit, finalizeFundedCreditWithUsage,
    calculateFundedCredit, calculateCreditAfterRepayment, creditAllowedSeizures,
    measured, total, scaled, denied, Bind.bind, Except.bind]

structure FreshCreditRequest where
  liquidator : StellarAsset.Address
  borrowerId : U64
  payments : List ControllerSupplyHost.Payment

/-- Credit(0) admits the borrower, then creates the receiving account in
the borrower's spoke. The shared mint helper permits deprecated spokes
for this unwind and initializes an empty Normal account. -/
def admitFreshCredit (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat) (request : FreshCreditRequest)
    (before : GuestLedger.State) : Except SorobanLean.Wasm.Trap
      (U64 × CreditAdmission × GuestLedger.State) := do
  let (borrower, loaded, authorized) ← loadCreditBorrower controller nftAt address request.liquidator
    request.borrowerId 0#u64 request.payments before
  let (id, receiver, minted) ← ControllerSupplyCreation.createNormalAccount controller nftAt request.liquidator
    borrower.spoke true {authorized with store := GuestLedger.startStorageFrame loaded}
  let sourceBorrower ← ControllerSupplyHost.decodeLoadedControllerAccount addressId borrower
  let sourceReceiver ← ControllerSupplyHost.decodeLoadedControllerAccount addressId receiver
  return (id, ⟨sourceBorrower, sourceReceiver, borrower.mode⟩, minted)

theorem fresh_credit_admission_exact {controller nftAt address addressId request before id credit admitted}
    (ran : admitFreshCredit controller nftAt address addressId request before = .ok (id, credit, admitted)) :
    ∃ borrower loaded authorized receiver,
      loadCreditBorrower controller nftAt address request.liquidator request.borrowerId 0#u64 request.payments before =
        .ok (borrower, loaded, authorized) ∧
      ControllerSupplyCreation.createNormalAccount controller nftAt request.liquidator borrower.spoke true
        {authorized with store := GuestLedger.startStorageFrame loaded} = .ok (id, receiver, admitted) ∧
      ControllerSupplyHost.decodeLoadedControllerAccount addressId borrower = .ok credit.borrower ∧
      ControllerSupplyHost.decodeLoadedControllerAccount addressId receiver = .ok credit.receiver ∧
      credit.borrowerMode = borrower.mode := by
  unfold admitFreshCredit at ran
  obtain ⟨⟨borrower, loaded, authorized⟩, loadedBorrower, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, receiver, _⟩, minted, ran⟩ := exceptSucceeded ran
  obtain ⟨_, sourceBorrower, ran⟩ := exceptSucceeded ran
  obtain ⟨_, sourceReceiver, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl, rfl⟩ := ran
  exact ⟨borrower, loaded, authorized, receiver, loadedBorrower, minted,
    sourceBorrower, sourceReceiver, rfl⟩

/-- The minted id is the one passed to the receiver finalizer and exposed
to the caller. This model stops before bad-debt cleanup. -/
noncomputable def executeFreshCreditBeforeCleanup (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (check : StellarAsset.Authorize)
    (env : ControllerRepayHost.Env) (prices : Cache) (request : FreshCreditRequest)
    (before : GuestLedger.State) : Except SupplyError ((U64 × CreditResult) × GuestLedger.State) := do
  let (id, credit, admitted) ← (admitFreshCredit controller nftAt call.address call.addressId request before).mapError .boundary
  let (plan, plannedCache, offered) ← planAdmittedCredit env request.payments credit.borrower prices
  let (result, after) ← finalizeFundedCredit call check request.liquidator env credit.borrower credit.receiver
    plannedCache offered plan controller request.borrowerId id credit.borrowerMode
    admitted (checkCreditReceiverLimits controller call env true)
  return ((id, result), after)

theorem fresh_credit_execution_exact
    {controller nftAt call check env prices request before id result after}
    (ran : executeFreshCreditBeforeCleanup controller nftAt call check env prices request before =
      .ok ((id, result), after)) :
    ∃ credit admitted plan plannedCache offered,
      admitFreshCredit controller nftAt call.address call.addressId request before = .ok (id, credit, admitted) ∧
      planAdmittedCredit env request.payments credit.borrower prices = .ok (plan, plannedCache, offered) ∧
      finalizeFundedCredit call check request.liquidator env credit.borrower credit.receiver
        plannedCache offered plan controller request.borrowerId id credit.borrowerMode admitted
        (checkCreditReceiverLimits controller call env true) = .ok (result, after) := by
  unfold executeFreshCreditBeforeCleanup at ran
  obtain ⟨⟨_, credit, admitted⟩, admission, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨plan, cache, offered⟩, planned, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, finalized, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := ran
  exact ⟨credit, admitted, plan, cache, offered, PoolSupplyHost.exceptUnmap admission, planned, finalized⟩

/-- The successful execution returns the NFT token id that was assigned
to the liquidator. The admission record initializes Normal metadata in the
borrower's spoke before any repayment. -/
theorem fresh_credit_returns_minted_nft
    {controller nftAt call check env prices request before id result after}
    (ran : executeFreshCreditBeforeCleanup controller nftAt call check env prices request before =
      .ok ((id, result), after)) :
    ∃ credit admitted borrower loaded authorized nft stored token minted,
      admitFreshCredit controller nftAt call.address call.addressId request before = .ok (id, credit, admitted) ∧
      loadCreditBorrower controller nftAt call.address request.liquidator request.borrowerId 0#u64
        request.payments before = .ok (borrower, loaded, authorized) ∧
      ControllerSupplyCreation.normalAccountTarget controller nftAt borrower.spoke true
        {authorized with store := GuestLedger.startStorageFrame loaded} = .ok (nft, stored) ∧
      ControllerSupplyCreation.mintPositionNft nft {authorized with store := GuestLedger.startStorageFrame stored}
        request.liquidator = .ok (token, minted) ∧
      id.val = token.val ∧
      Storage.valueAt (GuestLedger.commitStorageFrame minted.store)
        (nft.storage.slot .persistent (.vector [.symbol "Owner".toUTF8, .u32 token.bv])) =
        some request.liquidator.value ∧
      credit.receiver.supply_positions = [] ∧ credit.receiver.borrow_positions = [] ∧
      credit.receiver.spoke_id = borrower.spoke ∧
      Storage.valueAt (GuestLedger.commitStorageFrame admitted.store)
        (controller.storage.slot .persistent (accountKey "AccountMeta" id)) =
        some (ControllerSupplyCreation.accountMetadata borrower.spoke) := by
  obtain ⟨credit, admitted, _, _, _, admission, _, _⟩ := fresh_credit_execution_exact ran
  obtain ⟨borrower, loaded, authorized, receiver, read, created, _, decoded, _⟩ := fresh_credit_admission_exact admission
  obtain ⟨nft, stored, token, minted, target, mint, idExact, rfl, metadata⟩ :=
    ControllerSupplyCreation.created_normal_account_uses_minted_token created
  unfold ControllerSupplyHost.decodeLoadedControllerAccount at decoded
  split at decoded
  · rename_i _ owner _
    change Except.ok (⟨owner, borrower.spoke, [], []⟩ : Account) = .ok credit.receiver at decoded
    have receiverExact := Except.ok.inj decoded
    refine ⟨credit, admitted, borrower, loaded, authorized, nft, stored, token, minted,
      admission, read, target, mint, idExact, ControllerSupplyCreation.nft_mint_owner_exact mint, ?_⟩
    simp [← receiverExact, metadata]
  · contradiction

theorem fresh_credit_failure_restores_mint_and_ledger
    {controller nftAt call check env prices request before error}
    (failed : executeFreshCreditBeforeCleanup controller nftAt call check env prices request before = .error error) :
    Transaction.step (fun state () =>
      executeFreshCreditBeforeCleanup controller nftAt call check env prices request state)
      before () = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem fresh_credit_planning_failure_restores_mint
    {controller nftAt call check env prices request before id credit admitted error}
    (minted : admitFreshCredit controller nftAt call.address call.addressId request before =
      .ok (id, credit, admitted))
    (denied : planAdmittedCredit env request.payments credit.borrower prices = .error error) :
    Transaction.step (fun state () =>
      executeFreshCreditBeforeCleanup controller nftAt call check env prices request state)
      before () = (.error error, before) := by
  apply fresh_credit_failure_restores_mint_and_ledger
  simp [executeFreshCreditBeforeCleanup, minted, denied, Except.mapError, Bind.bind, Except.bind]

theorem fresh_credit_settlement_failure_restores_mint
    {controller nftAt call check env prices request before id credit admitted plan cache offered error}
    (minted : admitFreshCredit controller nftAt call.address call.addressId request before =
      .ok (id, credit, admitted))
    (planned : planAdmittedCredit env request.payments credit.borrower prices = .ok (plan, cache, offered))
    (denied : finalizeFundedCredit call check request.liquidator env credit.borrower credit.receiver
      cache offered plan controller request.borrowerId id credit.borrowerMode admitted
      (checkCreditReceiverLimits controller call env true) = .error error) :
    Transaction.step (fun state () =>
      executeFreshCreditBeforeCleanup controller nftAt call check env prices request state)
      before () = (.error error, before) := by
  apply fresh_credit_failure_restores_mint_and_ledger
  simp [executeFreshCreditBeforeCleanup, minted, planned, denied, Except.mapError, Bind.bind, Except.bind]

abbrev CreditOracleCall := GuestCall.Request → GuestLedger.State →
  Except SorobanLean.Wasm.Trap (RuntimeVal × GuestLedger.State)

def creditPortfolioMarkets (borrower : Account) : List PositionKey :=
  (borrower.supply_positions : List _).map Prod.fst ++ (borrower.borrow_positions : List _).map Prod.fst

/-- Check the flag used by a liquidation leg. Absent listings remain
admissible at this step, as in the production cached listing guard. -/
def checkCreditListingFlag (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (seizure : Bool) (before : GuestLedger.Store) (market : PositionKey) :
    Except SorobanLean.Wasm.Trap GuestLedger.Store := do
  let (listing, after) ← ControllerSupplyHost.readPersistent controller before
    (ControllerSupplyHost.spokeAssetKey address spoke ⟨market.hub_id, market.asset⟩) 518400 3110400
  let some config := listing | return after
  let blocked ← ControllerSupplyMarkets.boolField config (if seizure then "no_seize" else "paused")
  if blocked then throw (.hostError 0 (if seizure then 318 else 315))
  return after

theorem credit_listing_blocks_the_selected_leg
    {controller address spoke seizure before market config after}
    (read : ControllerSupplyHost.readPersistent controller before
      (ControllerSupplyHost.spokeAssetKey address spoke ⟨market.hub_id, market.asset⟩) 518400 3110400 =
        .ok (some config, after))
    (blocked : ControllerSupplyMarkets.boolField config (if seizure then "no_seize" else "paused") = .ok true) :
    checkCreditListingFlag controller address spoke seizure before market =
      .error (.hostError 0 (if seizure then 318 else 315)) := by
  simp [checkCreditListingFlag, read, blocked, Bind.bind, Except.bind]
  rfl

private def precheckLiquidationRepayFlags (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (payments : List ControllerSupplyHost.Payment) (store : GuestLedger.Store)
    (enabled : Bool) : Except SorobanLean.Wasm.Trap GuestLedger.Store :=
  if enabled then (payments.map Prod.fst).foldlM (checkCreditListingFlag controller address spoke false) store
  else .ok store

def loadCreditPlanningMarkets (controller : GuestLedger.Context) (call : PoolCall)
    (oracle : CreditOracleCall) (env : ControllerRepayHost.Env) (borrower : Account)
    (payments : List ControllerSupplyHost.Payment) (before : GuestLedger.State)
    (earlyRepayFlags : Bool := true) :
    Except SupplyError (Cache × GuestLedger.State) := do
  if (borrower.borrow_positions : List _).isEmpty then throw (.boundary (.hostError 0 101))
  let checked ← (precheckLiquidationRepayFlags controller call.address borrower.spoke_id payments
    (GuestLedger.commitStorageFrame before.store) earlyRepayFlags).mapError .boundary
  (ControllerSupplyMarkets.loadSupplyRiskMarkets controller call.pool call.info call.address call.addressId
    oracle (creditPortfolioMarkets borrower) ⟨env, [], []⟩
    {before with store := GuestLedger.startStorageFrame checked}).mapError .boundary

private theorem cache_entry_exists {κ ν : Type} {entries : List (κ × ν)} {key : κ}
    (present : key ∈ entries.map Prod.fst) :
    ∃ value, mapLookup entries key = some value := by
  classical
  unfold mapLookup
  cases found : entries.find? (fun row => decide (row.1 = key)) with
  | none =>
    obtain ⟨entry, mem, exactKey⟩ := List.mem_map.mp present
    have rejected := List.find?_eq_none.mp found entry mem
    simp [exactKey] at rejected
  | some entry => exact ⟨entry.2, rfl⟩

theorem live_credit_planning_cache_serves_portfolio
    {controller call oracle env borrower payments before earlyRepayFlags loaded after}
    (ran : loadCreditPlanningMarkets controller call oracle env borrower payments before earlyRepayFlags =
      .ok (loaded, after)) :
    ∀ market ∈ creditPortfolioMarkets borrower, Serves loaded market := by
  unfold loadCreditPlanningMarkets at ran
  split at ran
  · contradiction
  · obtain ⟨checked, _, loadedMarkets⟩ := exceptSucceeded ran
    obtain ⟨prices, indexes⟩ :=
      ControllerSupplyMarkets.load_empty_risk_cache_keys (PoolSupplyHost.exceptUnmap loadedMarkets)
    intro market member
    refine ⟨cache_entry_exists ?_, cache_entry_exists ?_⟩
    · rw [prices, List.mem_eraseDups]
      exact List.mem_map.mpr ⟨market, member, rfl⟩
    · have indexed : (market.hub_id, market.asset) ∈ loaded.market_indexes.map
        (fun entry => (entry.1.hub_id, entry.1.asset)) := by
        rw [indexes, List.mem_eraseDups]
        exact List.mem_map.mpr ⟨market, member, rfl⟩
      obtain ⟨entry, present, key⟩ := List.mem_map.mp indexed
      have exactKey : entry.1 = market := by
        rcases entry with ⟨⟨_, _⟩, _⟩
        cases market
        simp only [Prod.mk.injEq] at key
        obtain ⟨rfl, rfl⟩ := key
        rfl
      exact List.mem_map.mpr ⟨entry, present, exactKey⟩

/-- Aeneas' portfolio loader has no remaining opaque price or index
operations for the keys supplied by the linked reads. -/
theorem live_credit_planning_cache_is_used
    {controller call oracle env borrower payments before earlyRepayFlags loaded after}
    (ran : loadCreditPlanningMarkets controller call oracle env borrower payments before earlyRepayFlags =
      .ok (loaded, after)) :
    context.Context.load_markets loaded (creditPortfolioMarkets borrower) = .ok loaded :=
  load_markets_cached _ _ (live_credit_planning_cache_serves_portfolio ran)

/-- Numeric bounds for the borrower rows valued using the linked market cache. -/
structure LinkedLiquidationValuationBounds (loaded : Cache) (borrower : Account) : Prop where
  supply : ∀ row ∈ borrower.supply_positions,
      VD row.2.scaled_amount.val (supplyIndexOf loaded row.1) (priceOf loaded row.1.asset) ∧
      (row.2.liquidation_threshold.val : Int) ≤ 10^4 ∧ (row.2.loan_to_value.val : Int) ≤ 10^4
  debt : ∀ row ∈ borrower.borrow_positions,
      VD row.2.scaled_amount.val (borrowIndexOf loaded row.1) (priceOf loaded row.1.asset)
  supplyFits : lsum (rCeil loaded) borrower.supply_positions < 2^127
  debtFits : lsum (rDebt .Ceil loaded) borrower.borrow_positions < 2^127

/-- The successful linked market reads discharge the lookup premises of
the snapshot valuation proof for every supply and debt row. -/
theorem linked_liquidation_snapshot_values
    {controller call oracle env borrower payments before earlyRepayFlags loaded priced snap bounds valued}
    (read : loadCreditPlanningMarkets controller call oracle env borrower payments before earlyRepayFlags =
      .ok (loaded, priced))
    (prepared : controller_aeneas.positions.liquidation.plan.prepare_liquidation_snapshot
      env borrower payments loaded = .ok ((snap, bounds), valued))
    (numeric : LinkedLiquidationValuationBounds loaded borrower) :
    valued = loaded ∧ LiquidationSnapshotValues snap loaded borrower ∧ LiquidationSnapshotEstimateBounds snap bounds := by
  have serves := live_credit_planning_cache_serves_portfolio read
  refine prepared_liquidation_snapshot_values prepared ?_ ?_ numeric.supplyFits numeric.debtFits
  · intro row member
    exact ⟨serves row.1 (List.mem_append_left _ (List.mem_map_of_mem member)), numeric.supply row member⟩
  · intro row member
    exact ⟨serves row.1 (List.mem_append_right _ (List.mem_map_of_mem member)), numeric.debt row member⟩

/-- Decode the persisted configuration consumed by the extracted curve
calculation. A successful read renews the same persistent spoke key. -/
def decodeLiquidationSpoke : RuntimeVal → Except SorobanLean.Wasm.Trap controller_aeneas.types.SpokeConfig
  | .map [(.symbol maxField, .int128 .signed maxBonusHf),
      (.symbol deprecatedField, .bool deprecated),
      (.symbol factorField, .u32 factor),
      (.symbol targetField, .int128 .signed targetHf)] =>
    if maxField == "hf_for_max_bonus_wad".toUTF8 && deprecatedField == "is_deprecated".toUTF8 &&
      factorField == "liquidation_bonus_factor_bps".toUTF8 && targetField == "liquidation_target_hf_wad".toUTF8 then
      .ok ⟨deprecated, ⟨targetHf⟩, ⟨maxBonusHf⟩, ⟨factor⟩⟩
    else .error .typeMismatch
  | _ => .error .typeMismatch

private def liquidationSpokeFields (config : controller_aeneas.types.SpokeConfig) :
    List (RuntimeVal × RuntimeVal) :=
  [(.symbol "hf_for_max_bonus_wad".toUTF8, .int128 .signed config.hf_for_max_bonus_wad.bv),
    (.symbol "is_deprecated".toUTF8, .bool config.is_deprecated),
    (.symbol "liquidation_bonus_factor_bps".toUTF8, .u32 config.liquidation_bonus_factor_bps.bv),
    (.symbol "liquidation_target_hf_wad".toUTF8, .int128 .signed config.liquidation_target_hf_wad.bv)]

/-- Canonical SDK contract-type encoding of the persisted `SpokeConfig`. -/
def liquidationSpokeVal (config : controller_aeneas.types.SpokeConfig) : RuntimeVal :=
  .map (liquidationSpokeFields config)

theorem decode_liquidation_spoke_value (config : controller_aeneas.types.SpokeConfig) :
    decodeLiquidationSpoke (liquidationSpokeVal config) = .ok config := by
  cases config
  rfl

/-- Get and decode the persisted configuration before renewing its TTL,
as `Persistent::get<_, SpokeConfig>` does inside `get_shared`. -/
def loadLiquidationSpoke (controller : GuestLedger.Context) (spoke : U32)
    (before : GuestLedger.State) :
    Except SorobanLean.Wasm.Trap (controller_aeneas.types.SpokeConfig × GuestLedger.State) := do
  let store := GuestLedger.commitStorageFrame before.store
  let key := ControllerSupplyMarkets.configKey "Spoke" spoke
  let raw ← (Storage.getContractData controller.storage store .persistent key).mapError
    fun error => match error with
      | .missingValue => .hostError 0 300
      | other => GuestStorage.errorTrap other
  let config ← decodeLiquidationSpoke raw
  let stored ← (Storage.extendContractDataTtl controller.storage store controller.time .persistent
    key 518400 3110400).mapError GuestStorage.errorTrap
  return (config, {before with store := GuestLedger.startStorageFrame stored})

theorem live_liquidation_spoke_from_storage {controller spoke before config after}
    (read : loadLiquidationSpoke controller spoke before = .ok (config, after)) :
    let key := ControllerSupplyMarkets.configKey "Spoke" spoke
    let store := GuestLedger.commitStorageFrame before.store
    ∃ raw stored,
      Storage.getContractData controller.storage store .persistent key = .ok raw ∧
      decodeLiquidationSpoke raw = .ok config ∧
      Storage.extendContractDataTtl controller.storage store controller.time .persistent
        key 518400 3110400 = .ok stored ∧
      after = {before with store := GuestLedger.startStorageFrame stored} := by
  unfold loadLiquidationSpoke at read
  obtain ⟨raw, loaded, read⟩ := exceptSucceeded read
  obtain ⟨_, decoded, read⟩ := exceptSucceeded read
  obtain ⟨stored, ttl, done⟩ := exceptSucceeded read
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  obtain ⟨rfl, rfl⟩ := done
  exact ⟨raw, stored, PoolSupplyHost.exceptUnmap loaded, decoded, PoolSupplyHost.exceptUnmap ttl, rfl⟩

theorem live_liquidation_spoke_missing {controller spoke before}
    (missing : Storage.getContractData controller.storage (GuestLedger.commitStorageFrame before.store)
      .persistent (ControllerSupplyMarkets.configKey "Spoke" spoke) = .error .missingValue) :
    loadLiquidationSpoke controller spoke before = .error (.hostError 0 300) := by
  simp [loadLiquidationSpoke, missing, Except.mapError, Bind.bind, Except.bind]

theorem live_liquidation_spoke_decode_failure {controller spoke before raw error}
    (stored : Storage.getContractData controller.storage (GuestLedger.commitStorageFrame before.store)
      .persistent (ControllerSupplyMarkets.configKey "Spoke" spoke) = .ok raw)
    (malformed : decodeLiquidationSpoke raw = .error error) :
    loadLiquidationSpoke controller spoke before = .error error := by
  simp [loadLiquidationSpoke, stored, malformed, Except.mapError, Bind.bind, Except.bind]

/-- Every stored spoke has a canonical, valid configuration. Missing keys are allowed. -/
def ValidStoredSpokeCurves (controller : GuestLedger.Context) (store : GuestLedger.Store) : Prop :=
  ∀ (spoke : U32) raw, Storage.valueAt store
      (controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" spoke)) = some raw →
    ∃ config, raw = liquidationSpokeVal config ∧ ValidLiquidationCurveConfig config

private theorem stored_spoke_curves_of_same_values {controller before after}
    (same : ∀ id,
      let slot := controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" id)
      Storage.valueAt after slot = Storage.valueAt before slot)
    (previous : ValidStoredSpokeCurves controller before) : ValidStoredSpokeCurves controller after :=
  fun id raw found => previous id raw ((same id) ▸ found)

private theorem instance_write_preserves_spoke_curves {controller before key value after}
    (written : Storage.putContractData controller.storage before .instance key value = .ok after)
    (previous : ValidStoredSpokeCurves controller before) : ValidStoredSpokeCurves controller after := by
  apply stored_spoke_curves_of_same_values _ previous
  intro id
  have different : controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" id) ≠
      controller.storage.slot .instance key := by
    intro equal
    cases congrArg Storage.Slot.durability equal
  have same := (Storage.put_contract_data_effect _ _ _ _ _ _ written).2.2 _ different
  simp only [Storage.valueAt, same]

private def controllerInstanceKey (label : String) : RuntimeVal :=
  .vector [.symbol label.toUTF8]

/-- Constructor storage writes in source order. The projection omits
events and the admission of a freshly allocated contract instance. -/
def initializeControllerStorage (controller : GuestLedger.Context) (owner : RuntimeVal)
    (before : GuestLedger.Store) : Except Storage.Error GuestLedger.Store :=
  let keys := [("Owner", owner),
    ("PositionLimits", .map [(.symbol "max_borrow_positions".toUTF8, .u32 5),
      (.symbol "max_supply_positions".toUTF8, .u32 5)]),
    ("MinBorrowCollateralUsd", .int128 .signed 5000000000000000000),
    ("AppVersion", .u32 1), ("Paused", .bool true)]
  keys.foldlM (fun store entry =>
    Storage.putContractData controller.storage store .instance (controllerInstanceKey entry.1) entry.2) before

/-- A constructor on a fresh instance starts with a valid spoke ledger.
The freshness premise only concerns slots owned by this Controller. -/
theorem initialized_controller_has_valid_spoke_curves {controller owner before after}
    (fresh : ∀ key, before (controller.storage.slot .persistent key) = none)
    (initialized : initializeControllerStorage controller owner before = .ok after) :
    ValidStoredSpokeCurves controller after := by
  have base : ValidStoredSpokeCurves controller before := by
    intro id raw found
    simp [Storage.valueAt, fresh] at found
  unfold initializeControllerStorage at initialized
  have preserves := PoolSupplyHost.except_foldlM_preserves
    (relation := fun input output : GuestLedger.Store =>
      ValidStoredSpokeCurves controller input → ValidStoredSpokeCurves controller output)
    (fun _ prior => prior) (fun first second prior => second (first prior))
    (fun written prior => instance_write_preserves_spoke_curves written prior) initialized
  exact preserves base

/-- The modeled body of the current migration only updates the instance
app version after the strict version check. -/
def migrateControllerVersion (controller : GuestLedger.Context) (version : U32)
    (before : GuestLedger.State) : Except SorobanLean.Wasm.Trap (Unit × GuestLedger.State) := do
  let store := GuestLedger.commitStorageFrame before.store
  let key := controllerInstanceKey "AppVersion"
  let current ← (match Storage.getContractData controller.storage store .instance key with
    | .error .missingValue => .ok (1 : BitVec 32)
    | .error error => .error (GuestStorage.errorTrap error)
    | .ok (.u32 appVersion) => .ok appVersion
    | .ok _ => .error .typeMismatch)
  if current.toNat < version.val then do
    let migrated ← (Storage.putContractData controller.storage store .instance key
      (.u32 version.bv)).mapError GuestStorage.errorTrap
    return ((), {before with store := GuestLedger.startStorageFrame migrated})
  else .error (.hostError 0 34)

theorem migrate_controller_version_preserves_spoke_curves {controller version before after}
    (ran : migrateControllerVersion controller version before = .ok ((), after))
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame after.store) := by
  unfold migrateControllerVersion at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  split at ran
  · obtain ⟨_, written, done⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2]
    simpa only [GuestLedger.commit_untouched_storage] using
      instance_write_preserves_spoke_curves (PoolSupplyHost.exceptUnmap written) previous
  · contradiction

/-- Matches the typed executable update for Controller's current upgrade
body. Pausing touches only the `Paused` instance row. -/
def stageControllerUpgrade (controller : GuestLedger.Context) (hash : BitVec 256)
    (before : GuestLedger.State) : Except SorobanLean.Wasm.Trap (Unit × GuestLedger.State) := do
  let key := controllerInstanceKey "Paused"
  let store := GuestLedger.commitStorageFrame before.store
  let paused ← (match Storage.getContractData controller.storage store .instance key with
    | .error .missingValue => .ok false
    | .error error => .error (GuestStorage.errorTrap error)
    | .ok (.bool paused) => .ok paused
    | .ok _ => .error .typeMismatch)
  let staged ← (if paused then .ok before else do
    let next ← (Storage.putContractData controller.storage store .instance key (.bool true)).mapError
      GuestStorage.errorTrap
    let events := GuestEvents.record before.events controller.contractId
      [.symbol "paused".toUTF8] (.map [])
    pure {before with store := GuestLedger.startStorageFrame next, events := events})
  let refs := GuestExecutableStorage.effectiveReferences staged.store staged.contractTtl
  let upgraded ← GuestExecutableUpdate.update controller.ttlContext controller.contractId
    ⟨refs, staged.events⟩ (.wasm hash)
  return ((), {staged with contractTtl := upgraded.ledger, events := upgraded.events})

/-- The update operation itself preserves the stored curve invariant.
Execution of the replacement code is a later operation. -/
theorem staged_controller_upgrade_preserves_spoke_curves {controller hash before after}
    (ran : stageControllerUpgrade controller hash before = .ok ((), after))
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame after.store) := by
  unfold stageControllerUpgrade at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨staged, paused, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  rw [← done.2]
  change ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame staged.store)
  split at paused
  · cases paused
    exact previous
  · obtain ⟨_, written, done⟩ := exceptSucceeded paused
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
    rw [← done]
    simpa only [GuestLedger.commit_untouched_storage] using
      instance_write_preserves_spoke_curves (PoolSupplyHost.exceptUnmap written) previous

theorem live_liquidation_spoke_is_valid {controller spoke before config after}
    (read : loadLiquidationSpoke controller spoke before = .ok (config, after))
    (invariant : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidLiquidationCurveConfig config := by
  obtain ⟨raw, _, get, decoded, _, _⟩ := live_liquidation_spoke_from_storage read
  rw [Storage.get_contract_data_spec] at get
  split at get
  · contradiction
  · cases stored : Storage.valueAt (GuestLedger.commitStorageFrame before.store)
        (controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" spoke)) with
    | none => simp [stored] at get
    | some value =>
      simp only [stored, Except.ok.injEq] at get
      subst raw
      obtain ⟨valid, canonical, bounds⟩ := invariant spoke value stored
      rw [canonical, decode_liquidation_spoke_value] at decoded
      cases decoded
      exact bounds

/-- The modeled body of `storage::set_spoke` writes exactly the key read
by the liquidation planner, with the shared persistent TTL policy. -/
def persistLiquidationSpoke (controller : GuestLedger.Context) (store : GuestLedger.Store)
    (spoke : U32) (config : controller_aeneas.types.SpokeConfig) :
    Except Storage.Error GuestLedger.Store :=
  ControllerSupplyHost.writeSharedPersistent controller store
    (ControllerSupplyMarkets.configKey "Spoke" spoke) (liquidationSpokeVal config)

theorem persist_liquidation_spoke_preserves_validity {controller before spoke config after}
    (written : persistLiquidationSpoke controller before spoke config = .ok after)
    (previous : ValidStoredSpokeCurves controller before)
    (valid : ValidLiquidationCurveConfig config) :
    ValidStoredSpokeCurves controller after := by
  have ⟨stored, unchanged⟩ := ControllerSupplyHost.write_shared_persistent_exact written
  intro id raw entry
  by_cases same : controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" id) =
      controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" spoke)
  · rw [same, stored] at entry
    cases entry
    exact ⟨config, rfl, valid⟩
  · have other := unchanged _ same
    have prior : Storage.valueAt before
        (controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" id)) = some raw := by
      simpa only [Storage.valueAt, other] using entry
    exact previous id raw prior

theorem load_liquidation_spoke_preserves_validity {controller spoke before config after}
    (read : loadLiquidationSpoke controller spoke before = .ok (config, after))
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame after.store) := by
  obtain ⟨_, stored, _, _, renewed, rfl⟩ := live_liquidation_spoke_from_storage read
  rw [GuestLedger.commit_untouched_storage]
  intro id raw found
  rw [Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ renewed] at found
  exact previous id raw found

inductive LiquidationSpokeChange where
  | add
  | update (spoke : U32) (target maxBonusHealth : I128) (factor : U32)
  | remove (spoke : U32)

private def incrementSpokeId (controller : GuestLedger.Context) (before : GuestLedger.Store) :
    Except SorobanLean.Wasm.Trap (U32 × GuestLedger.Store) := do
  let key : RuntimeVal := .vector [.symbol "LastSpokeId".toUTF8]
  let current ← (match Storage.getContractData controller.storage before .instance key with
    | .error .missingValue => .ok (0 : BitVec 32)
    | .error error => .error (GuestStorage.errorTrap error)
    | .ok (.u32 id) => .ok id
    | .ok _ => .error .typeMismatch)
  if current = BitVec.allOnes 32 then .error (.hostError 0 33)
  else do
    let next := current + 1
    let written ← (Storage.putContractData controller.storage before .instance key
      (.u32 next)).mapError GuestStorage.errorTrap
    return (⟨next⟩, written)

private theorem increment_spoke_id_preserves_curves {controller before id after}
    (ran : incrementSpokeId controller before = .ok (id, after))
    (previous : ValidStoredSpokeCurves controller before) : ValidStoredSpokeCurves controller after := by
  unfold incrementSpokeId at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  split at ran
  · contradiction
  · obtain ⟨_, put, done⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    obtain ⟨rfl, rfl⟩ := done
    exact instance_write_preserves_spoke_curves (PoolSupplyHost.exceptUnmap put) previous

private instance (target maxBonusHealth : I128) (factor : U32) :
    Decidable (ValidLiquidationCurveInputs target maxBonusHealth factor) := by
  unfold ValidLiquidationCurveInputs
  infer_instance

/-- The modeled transaction body follows the extracted add, update and
deprecate effect ordering. Public authorization and instance renewal wrap it. -/
def prepareLiquidationSpokeChange (controller : GuestLedger.Context)
    (change : LiquidationSpokeChange) (before : GuestLedger.State) :
    Except SorobanLean.Wasm.Trap (U32 × controller_aeneas.types.SpokeConfig × GuestLedger.Store) := do
  match change with
  | .add =>
    let (id, stored) ← incrementSpokeId controller (GuestLedger.commitStorageFrame before.store)
    return (id, defaultSpokeCurveConfig, stored)
  | .update id target maxBonusHealth factor =>
    if ValidLiquidationCurveInputs target maxBonusHealth factor then do
      let (config, read) ← loadLiquidationSpoke controller id before
      return (id, { config with liquidation_target_hf_wad := target
                                hf_for_max_bonus_wad := maxBonusHealth
                                liquidation_bonus_factor_bps := factor },
        GuestLedger.commitStorageFrame read.store)
    else .error (.hostError 0 134)
  | .remove id =>
    let (config, read) ← loadLiquidationSpoke controller id before
    if config.is_deprecated then .error (.hostError 0 301)
    else return (id, { config with is_deprecated := true }, GuestLedger.commitStorageFrame read.store)

theorem prepared_liquidation_spoke_change_valid {controller change before id config stored}
    (ran : prepareLiquidationSpokeChange controller change before = .ok (id, config, stored))
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidLiquidationCurveConfig config ∧ ValidStoredSpokeCurves controller stored := by
  cases change with
  | add =>
    simp only [prepareLiquidationSpokeChange] at ran
    obtain ⟨⟨_, _⟩, incremented, done⟩ := exceptSucceeded ran
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    obtain ⟨rfl, rfl, rfl⟩ := done
    exact ⟨default_spoke_curve_config_valid, increment_spoke_id_preserves_curves incremented previous⟩
  | update id target maxBonusHealth factor =>
    simp only [prepareLiquidationSpokeChange] at ran
    split at ran
    · rename_i valid
      obtain ⟨⟨_, _⟩, read, done⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
      obtain ⟨rfl, rfl, rfl⟩ := done
      exact ⟨valid, load_liquidation_spoke_preserves_validity read previous⟩
    · contradiction
  | remove id =>
    simp only [prepareLiquidationSpokeChange] at ran
    obtain ⟨⟨_, _⟩, read, ran⟩ := exceptSucceeded ran
    split at ran
    · contradiction
    · simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
      obtain ⟨rfl, rfl, rfl⟩ := ran
      exact ⟨(deprecated_spoke_curve_config_iff _).mpr (live_liquidation_spoke_is_valid read previous),
        load_liquidation_spoke_preserves_validity read previous⟩

def updateSpokeTopics : List RuntimeVal :=
  [.symbol "config".toUTF8, .symbol "spoke".toUTF8]

/-- Default SDK event encoding is a map, with a nested `EventSpoke`. -/
def updateSpokeData (id : U32) (config : controller_aeneas.types.SpokeConfig) : RuntimeVal :=
  .map [(.symbol "spoke".toUTF8,
    .map (liquidationSpokeFields config ++ [(.symbol "spoke_id".toUTF8, .u32 id.bv)]))]

def applyLiquidationSpokeChange (controller : GuestLedger.Context) (change : LiquidationSpokeChange)
    (before : GuestLedger.State) : Except SorobanLean.Wasm.Trap (U32 × GuestLedger.State) := do
  let (id, config, staged) ← prepareLiquidationSpokeChange controller change before
  let stored ← (persistLiquidationSpoke controller staged id config).mapError GuestStorage.errorTrap
  return (id, {before with store := GuestLedger.startStorageFrame stored
                           events := GuestEvents.record before.events controller.contractId
                             updateSpokeTopics (updateSpokeData id config)})

/-- Every successful admin body keeps the spoke invariant and writes the
same configuration to persistent storage and the appended event. -/
theorem applied_liquidation_spoke_change_valid {controller change before id after}
    (ran : applyLiquidationSpokeChange controller change before = .ok (id, after))
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame after.store) ∧
    ∃ config staged,
      ValidLiquidationCurveConfig config ∧
      prepareLiquidationSpokeChange controller change before = .ok (id, config, staged) ∧
      persistLiquidationSpoke controller staged id config =
        .ok (GuestLedger.commitStorageFrame after.store) ∧
      after.events.toList = before.events.toList ++
        [⟨controller.contractId, updateSpokeTopics, updateSpokeData id config, false⟩] := by
  unfold applyLiquidationSpokeChange at ran
  obtain ⟨⟨_, config, staged⟩, prepared, ran⟩ := exceptSucceeded ran
  obtain ⟨stored, written, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  obtain ⟨rfl, rfl⟩ := done
  have written := PoolSupplyHost.exceptUnmap written
  have ⟨valid, prior⟩ := prepared_liquidation_spoke_change_valid prepared previous
  simp only [GuestLedger.commit_untouched_storage]
  exact ⟨persist_liquidation_spoke_preserves_validity written prior valid, config, staged, valid,
    prepared, written, GuestEvents.record_order _ _ _ _⟩

theorem invalid_liquidation_curve_rejects_before_storage {controller before id target maxBonusHealth factor}
    (invalid : ¬ ValidLiquidationCurveInputs target maxBonusHealth factor) :
    applyLiquidationSpokeChange controller (.update id target maxBonusHealth factor) before =
      .error (.hostError 0 134) := by
  simp [applyLiquidationSpokeChange, prepareLiquidationSpokeChange, invalid, Bind.bind, Except.bind]

theorem liquidation_spoke_change_failure_rolls_back {controller before change error}
    (failed : applyLiquidationSpokeChange controller change before = .error error) :
    Transaction.step (fun state op => applyLiquidationSpokeChange controller op state) before change =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- Every sequence of modeled admin transactions starting with valid stored
curves preserves that invariant, including failed writes and TTL failures. -/
theorem run_liquidation_spoke_changes_preserves_curves (controller : GuestLedger.Context)
    (before : GuestLedger.State) (changes : List LiquidationSpokeChange)
    (initial : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame
      (Transaction.run (fun state op => applyLiquidationSpokeChange controller op state) before changes).2.store) := by
  apply Transaction.run_preserves _ (fun state =>
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame state.store)) ?_ before initial changes
  intro _ _ _ _ previous applied
  exact (applied_liquidation_spoke_change_valid applied previous).1

theorem controller_upgrade_failure_rolls_back {controller hash before error}
    (failed : stageControllerUpgrade controller hash before = .error error) :
    Transaction.step (fun state target => stageControllerUpgrade controller target state)
      before hash = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

inductive ControllerSpokeLedgerOperation where
  | configure (change : LiquidationSpokeChange)
  | migrate (version : U32)
  | stageUpgrade (hash : BitVec 256)

/-- State transitions of the current code. This models scheduling an
upgrade through Soroban, and subsequent bodies continue to use this model. -/
def executeControllerSpokeLedgerOperation (controller : GuestLedger.Context)
    (before : GuestLedger.State) (operation : ControllerSpokeLedgerOperation) :
    Except SorobanLean.Wasm.Trap (RuntimeVal × GuestLedger.State) :=
  match operation with
  | .configure change => (applyLiquidationSpokeChange controller change before).map fun (id, after) =>
      (match change with | .add => .u32 id.bv | _ => .void, after)
  | .migrate version => (migrateControllerVersion controller version before).map fun (_, after) => (.void, after)
  | .stageUpgrade hash => (stageControllerUpgrade controller hash before).map fun (_, after) => (.void, after)

theorem executed_controller_spoke_ledger_operation_preserves_curves {controller before operation value after}
    (ran : executeControllerSpokeLedgerOperation controller before operation = .ok (value, after))
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame after.store) := by
  cases operation with
  | configure change =>
    change (applyLiquidationSpokeChange controller change before).map _ = _ at ran
    cases applied : applyLiquidationSpokeChange controller change before with
    | error error => simp [applied, Except.map] at ran
    | ok pair =>
      obtain ⟨id, next⟩ := pair
      simp only [applied, Except.map, Except.ok.injEq, Prod.mk.injEq] at ran
      rw [← ran.2]
      exact (applied_liquidation_spoke_change_valid applied previous).1
  | migrate version =>
    change (migrateControllerVersion controller version before).map _ = _ at ran
    cases migrated : migrateControllerVersion controller version before with
    | error error => simp [migrated, Except.map] at ran
    | ok pair =>
      obtain ⟨⟨⟩, next⟩ := pair
      simp only [migrated, Except.map, Except.ok.injEq, Prod.mk.injEq] at ran
      rw [← ran.2]
      exact migrate_controller_version_preserves_spoke_curves migrated previous
  | stageUpgrade hash =>
    change (stageControllerUpgrade controller hash before).map _ = _ at ran
    cases upgraded : stageControllerUpgrade controller hash before with
    | error error => simp [upgraded, Except.map] at ran
    | ok pair =>
      obtain ⟨⟨⟩, next⟩ := pair
      simp only [upgraded, Except.map, Except.ok.injEq, Prod.mk.injEq] at ran
      rw [← ran.2]
      exact staged_controller_upgrade_preserves_spoke_curves upgraded previous

/-- The constructor starts a valid spoke ledger. Any sequence of modeled
transactions of the current code keeps it valid through success and rollback. -/
theorem fresh_controller_spoke_transactions_preserve_curves
    {controller owner initialized} {before : GuestLedger.State}
    (operations : List ControllerSpokeLedgerOperation)
    (fresh : ∀ key, (GuestLedger.commitStorageFrame before.store)
      (controller.storage.slot .persistent key) = none)
    (deployed : initializeControllerStorage controller owner (GuestLedger.commitStorageFrame before.store) =
      .ok initialized) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame
      (Transaction.run (executeControllerSpokeLedgerOperation controller)
        {before with store := GuestLedger.startStorageFrame initialized} operations).2.store) := by
  refine Transaction.run_preserves (executeControllerSpokeLedgerOperation controller)
    (fun state => ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame state.store))
    ?_ {before with store := GuestLedger.startStorageFrame initialized} ?_ operations
  · intro _ _ _ _ valid ran
    exact executed_controller_spoke_ledger_operation_preserves_curves ran valid
  · simpa only [GuestLedger.commit_untouched_storage] using
      initialized_controller_has_valid_spoke_curves fresh deployed

def ControllerSpokeLedgerOperation.invocation (controller : GuestLedger.Context) :
    ControllerSpokeLedgerOperation → Auth.Invocation RuntimeVal
  | .configure .add => ⟨controller.contractId, "add_spoke", []⟩
  | .configure (.remove id) => ⟨controller.contractId, "remove_spoke", [.u32 id.bv]⟩
  | .configure (.update id target maximum factor) =>
    ⟨controller.contractId, "set_spoke_liquidation_curve",
      [.u32 id.bv, .int128 .signed target.bv, .int128 .signed maximum.bv, .u32 factor.bv]⟩
  | .migrate version => ⟨controller.contractId, "migrate", [.u32 version.bv]⟩
  | .stageUpgrade hash =>
    ⟨controller.contractId, "upgrade", [.bytes (Int256Codec.u256_val_to_be_bytes hash)]⟩

private def readControllerAdminOwner (controller : GuestLedger.Context) (state : GuestLedger.State) :
    Except SorobanLean.Wasm.Trap StellarAsset.Address := do
  let key := controllerInstanceKey "Owner"
  let store := GuestLedger.commitStorageFrame state.store
  let present ← (Storage.hasContractData controller.storage store .instance key).mapError
    GuestStorage.errorTrap
  if present then do
    let value ← (Storage.getContractData controller.storage store .instance key).mapError
      GuestStorage.errorTrap
    (StellarAsset.address value).mapError (fun _ => .unreachable)
  else .error (.hostError 0 2100)

private def renewControllerAdminInstance (controller : GuestLedger.Context) (before : GuestLedger.State) :
    Except SorobanLean.Wasm.Trap GuestLedger.State := do
  let refs := GuestExecutableStorage.effectiveReferences before.store before.contractTtl
  let ttl ← (ContractTtl.extendBoth controller.ttlContext refs controller.time controller.contractId
    518400 3110400).mapError GuestContractTtl.errorTrap
  return {before with contractTtl := ttl, store := GuestExecutableStorage.projectStorage ttl before.store}

/-- Typed public admin invocation. The owner check uses this operation's
actual invocation arguments and runs before both TTL renewals and the body. -/
def invokeControllerSpokeAdmin (controller : GuestLedger.Context) (authorize : StellarAsset.Authorize)
    (before : GuestLedger.State) (operation : ControllerSpokeLedgerOperation) :
    Except SorobanLean.Wasm.Trap (RuntimeVal × GuestLedger.State) := do
  let owner ← readControllerAdminOwner controller before
  let authorized ← authorize (PoolSupplyHost.pushAuthFrame before (operation.invocation controller)) owner
  let renewed ← renewControllerAdminInstance controller authorized
  let (result, committed) ← executeControllerSpokeLedgerOperation controller renewed operation
  return (result, PoolSupplyHost.popSignedFrame {committed with auth := committed.auth.popFrame})

/-- The modeled prefix authorizes exactly the stored owner. The body then
receives the Host state after instance and code TTL renewal. -/
theorem controller_spoke_admin_authorizes_then_renews
    {controller authorize before operation result after}
    (ran : invokeControllerSpokeAdmin controller authorize before operation = .ok (result, after)) :
    ∃ owner authorized ttl renewed committed,
      readControllerAdminOwner controller before = .ok owner ∧
      authorize (PoolSupplyHost.pushAuthFrame before (operation.invocation controller)) owner = .ok authorized ∧
      ContractTtl.extendBoth controller.ttlContext
        (GuestExecutableStorage.effectiveReferences authorized.store authorized.contractTtl)
        controller.time controller.contractId 518400 3110400 = .ok ttl ∧
      renewed = { authorized with
        contractTtl := ttl
        store := GuestExecutableStorage.projectStorage ttl authorized.store } ∧
      executeControllerSpokeLedgerOperation controller renewed operation = .ok (result, committed) ∧
      after = PoolSupplyHost.popSignedFrame {committed with auth := committed.auth.popFrame} := by
  unfold invokeControllerSpokeAdmin at ran
  obtain ⟨owner, read, ran⟩ := exceptSucceeded ran
  obtain ⟨authorized, auth, ran⟩ := exceptSucceeded ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, committed⟩, body, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  obtain ⟨rfl, rfl⟩ := done
  unfold renewControllerAdminInstance at renewal
  obtain ⟨ttl, extended, done⟩ := exceptSucceeded renewal
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
  exact ⟨owner, authorized, ttl, renewed, committed, read, auth, PoolSupplyHost.exceptUnmap extended,
    done.symm, body, rfl⟩

theorem controller_spoke_admin_error_order {controller authorize before operation} :
    (∀ error, readControllerAdminOwner controller before = .error error →
      invokeControllerSpokeAdmin controller authorize before operation = .error error) ∧
    (∀ owner error, readControllerAdminOwner controller before = .ok owner →
      authorize (PoolSupplyHost.pushAuthFrame before (operation.invocation controller)) owner = .error error →
      invokeControllerSpokeAdmin controller authorize before operation = .error error) ∧
    (∀ owner authorized error, readControllerAdminOwner controller before = .ok owner →
      authorize (PoolSupplyHost.pushAuthFrame before (operation.invocation controller)) owner = .ok authorized →
      renewControllerAdminInstance controller authorized = .error error →
      invokeControllerSpokeAdmin controller authorize before operation = .error error) := by
  refine ⟨?_, ?_, ?_⟩
  · intro error read
    simp [invokeControllerSpokeAdmin, read, Bind.bind, Except.bind]
  · intro owner error read auth
    simp [invokeControllerSpokeAdmin, read, auth, Bind.bind, Except.bind]
  · intro owner authorized error read auth ttl
    simp [invokeControllerSpokeAdmin, read, auth, ttl, Bind.bind, Except.bind]

theorem controller_spoke_admin_failure_rolls_back {controller authorize before operation error}
    (failed : invokeControllerSpokeAdmin controller authorize before operation = .error error) :
    Transaction.step (invokeControllerSpokeAdmin controller authorize) before operation =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem controller_spoke_admin_ttl_failure_rolls_back
    {controller authorize before operation owner authorized error}
    (read : readControllerAdminOwner controller before = .ok owner)
    (auth : authorize (PoolSupplyHost.pushAuthFrame before (operation.invocation controller)) owner =
      .ok authorized)
    (failed : ContractTtl.extendBoth controller.ttlContext
      (GuestExecutableStorage.effectiveReferences authorized.store authorized.contractTtl)
      controller.time controller.contractId 518400 3110400 = .error error) :
    Transaction.step (invokeControllerSpokeAdmin controller authorize) before operation =
      (.error (GuestContractTtl.errorTrap error), before) := by
  apply controller_spoke_admin_failure_rolls_back
  apply controller_spoke_admin_error_order.2.2 owner authorized _ read auth
  simp [renewControllerAdminInstance, failed, Except.mapError, Bind.bind, Except.bind]

private theorem renewed_admin_spoke_curves {controller authorize before owner authorized ttl}
    {operation : ControllerSpokeLedgerOperation}
    (auth : authorize (PoolSupplyHost.pushAuthFrame before (operation.invocation controller)) owner =
      .ok authorized)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller
      (GuestLedger.commitStorageFrame (GuestExecutableStorage.projectStorage ttl authorized.store)) := by
  apply stored_spoke_curves_of_same_values _ previous
  intro id
  let slot := controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" id)
  change Storage.valueAt (GuestLedger.commitStorageFrame
    (GuestExecutableStorage.projectStorage ttl authorized.store)) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot
  unfold Storage.valueAt GuestLedger.commitStorageFrame
  rw [GuestExecutableStorage.storage_projection_ordinary ttl authorized.store slot (by rfl)]
  rw [authFrame _ owner authorized auth]
  rfl

/-- Authorization may update its trackers, but if its implementation keeps
spoke values intact then the complete admin invocation does too. -/
theorem controller_spoke_admin_preserves_curves {controller authorize before operation result after}
    (ran : invokeControllerSpokeAdmin controller authorize before operation = .ok (result, after))
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame after.store) := by
  obtain ⟨_, _, _, _, _, _, auth, _, rfl, body, rfl⟩ :=
    controller_spoke_admin_authorizes_then_renews ran
  apply executed_controller_spoke_ledger_operation_preserves_curves body
  exact renewed_admin_spoke_curves auth authFrame previous

/-- Every modeled public admin transaction preserves the starting curve
invariant under classic authorization, including rejected transactions. -/
theorem signed_controller_spoke_admin_preserves_curves (controller : GuestLedger.Context)
    (before : GuestLedger.State) (operations : List ControllerSpokeLedgerOperation)
    (initial : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame
      (Transaction.run (invokeControllerSpokeAdmin controller
        (ControllerSupplyHost.authorizeSdkClassic controller)) before operations).2.store) := by
  refine Transaction.run_preserves
    (invokeControllerSpokeAdmin controller (ControllerSupplyHost.authorizeSdkClassic controller))
    (fun state => ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame state.store))
    ?_ before initial operations
  intro _ _ _ _ valid ran
  exact controller_spoke_admin_preserves_curves ran
    (ControllerSupplyHost.authorize_sdk_classic_preserves_storage controller) valid

private def decodeAdminU32 (objects : GuestObjects.Table) (wire : GuestObjects.Word) :
    Except SorobanLean.Wasm.Trap U32 :=
  match GuestInt256.decode objects wire with
  | .ok (.u32 bits) => .ok ⟨bits⟩
  | _ => .error ControllerSupplyHost.sdkArgumentError

private def decodeAdminI128 (objects : GuestObjects.Table) (wire : GuestObjects.Word) :
    Except SorobanLean.Wasm.Trap I128 :=
  match GuestInt256.decode objects wire with
  | .ok (.int128 .signed bits) => .ok ⟨bits⟩
  | _ => .error ControllerSupplyHost.sdkArgumentError

/-- Argument conversion for the supported admin exports. Each flat
parameter is converted in declaration order before entering the body. -/
def decodeControllerSpokeAdmin (objects : GuestObjects.Table) :
    String → List GuestObjects.Word → Except SorobanLean.Wasm.Trap ControllerSpokeLedgerOperation
  | "add_spoke", [] => .ok (.configure .add)
  | "remove_spoke", [id] => do
    return .configure (.remove (← decodeAdminU32 objects id))
  | "set_spoke_liquidation_curve", [id, target, maximum, factor] => do
    let spoke ← decodeAdminU32 objects id
    let target ← decodeAdminI128 objects target
    let maximum ← decodeAdminI128 objects maximum
    let factor ← decodeAdminU32 objects factor
    return .configure (.update spoke target maximum factor)
  | "migrate", [version] => do
    return .migrate (← decodeAdminU32 objects version)
  | "upgrade", [hash] => do
    let .ok (.bytes bytes) := GuestInt256.decode objects hash | throw ControllerSupplyHost.sdkArgumentError
    return .stageUpgrade (← (Int256Codec.u256_val_from_be_bytes bytes).mapError
      (fun _ => ControllerSupplyHost.sdkArgumentError))
  | _, _ => .error GuestCall.invalidAction

theorem decode_controller_upgrade_hash {objects wire hash}
    (decoded : GuestInt256.decode objects wire =
      .ok (.bytes (Int256Codec.u256_val_to_be_bytes hash))) :
    decodeControllerSpokeAdmin objects "upgrade" [wire] = .ok (.stageUpgrade hash) := by
  simp [decodeControllerSpokeAdmin, decoded, Int256Codec.u256_be_bytes_roundtrip, Bind.bind, Except.bind,
    Except.mapError, Pure.pure, Except.pure]

theorem decode_controller_upgrade_rejects_bad_length {objects wire bytes}
    (decoded : GuestInt256.decode objects wire = .ok (.bytes bytes))
    (length : bytes.size ≠ 32) :
    decodeControllerSpokeAdmin objects "upgrade" [wire] = .error ControllerSupplyHost.sdkArgumentError := by
  have size := Int256Codec.u256_val_from_be_bytes_spec bytes
  simp only [length, ↓reduceIte] at size
  cases read : Int256Codec.u256_val_from_be_bytes bytes with
  | error e => simp [decodeControllerSpokeAdmin, decoded, read, Bind.bind, Except.bind, Except.mapError]
  | ok hash => simp [read, Except.map] at size

/-- The modeled SDK entry decodes the wire arguments before the owner
lookup and encodes the result in the object's table after the body exits. -/
def invokeSdkControllerSpokeAdmin (controller : GuestLedger.Context) (authorize : StellarAsset.Authorize)
    (before : GuestLedger.State) (request : String × List GuestObjects.Word) :
    Except SorobanLean.Wasm.Trap (GuestObjects.Word × GuestLedger.State) := do
  let operation ← decodeControllerSpokeAdmin before.objects request.1 request.2
  let (result, committed) ← invokeControllerSpokeAdmin controller authorize before operation
  let (wire, objects) ← GuestInt256.encode committed.objects result
  return (wire, {committed with objects})

theorem sdk_controller_spoke_admin_uses_decoded_call {controller authorize before request wire after}
    (ran : invokeSdkControllerSpokeAdmin controller authorize before request = .ok (wire, after)) :
    ∃ operation result committed objects,
      decodeControllerSpokeAdmin before.objects request.1 request.2 = .ok operation ∧
      invokeControllerSpokeAdmin controller authorize before operation = .ok (result, committed) ∧
      GuestInt256.encode committed.objects result = .ok (wire, objects) ∧
      after = {committed with objects} := by
  unfold invokeSdkControllerSpokeAdmin at ran
  obtain ⟨operation, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨result, committed⟩, invoked, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, objects⟩, encoded, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl⟩ := ran
  exact ⟨operation, result, committed, objects, decoded, invoked, encoded, rfl⟩

theorem sdk_controller_spoke_admin_decode_failure {controller authorize before request error}
    (rejected : decodeControllerSpokeAdmin before.objects request.1 request.2 = .error error) :
    invokeSdkControllerSpokeAdmin controller authorize before request = .error error := by
  simp [invokeSdkControllerSpokeAdmin, rejected, Bind.bind, Except.bind]

theorem sdk_controller_spoke_admin_rolls_back {controller authorize before request error}
    (rejected : invokeSdkControllerSpokeAdmin controller authorize before request = .error error) :
    Transaction.step (invokeSdkControllerSpokeAdmin controller authorize) before request =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ rejected

/-- Arbitrary sequences of SDK requests preserve the spoke invariant under
the shared signed classic authorization model, including malformed calls. -/
theorem signed_sdk_controller_spoke_admin_preserves_curves (controller : GuestLedger.Context)
    (before : GuestLedger.State) (requests : List (String × List GuestObjects.Word))
    (initial : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame
      (Transaction.run (invokeSdkControllerSpokeAdmin controller
        (ControllerSupplyHost.authorizeSdkClassic controller)) before requests).2.store) := by
  refine Transaction.run_preserves
    (invokeSdkControllerSpokeAdmin controller (ControllerSupplyHost.authorizeSdkClassic controller))
    (fun state => ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame state.store))
    ?_ before initial requests
  intro _ _ _ _ valid ran
  obtain ⟨_, _, _, _, _, invoked, _, rfl⟩ := sdk_controller_spoke_admin_uses_decoded_call ran
  have preserved := controller_spoke_admin_preserves_curves invoked
    (ControllerSupplyHost.authorize_sdk_classic_preserves_storage controller) valid
  exact preserved

/-- The SDK return for a successful add is the ID used by the storage
and event effects. Its inline encoding does not allocate an object. -/
theorem sdk_add_spoke_returns_written_id {controller authorize before wire after}
    (ran : invokeSdkControllerSpokeAdmin controller authorize before ("add_spoke", []) = .ok (wire, after))
    (frame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (valid : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ∃ (id : U32) (config : controller_aeneas.types.SpokeConfig),
      wire = Value.fromU32 id.bv ∧
      Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" id)) =
          some (liquidationSpokeVal config) ∧ ValidLiquidationCurveConfig config := by
  obtain ⟨operation, result, _, _, decoded, invoked, encoded, rfl⟩ :=
    sdk_controller_spoke_admin_uses_decoded_call ran
  change Except.ok (.configure .add) = .ok operation at decoded
  cases decoded
  obtain ⟨_, authorized, ttl, _, _, _, auth, _, rfl, executed, rfl⟩ :=
    controller_spoke_admin_authorizes_then_renews invoked
  change (applyLiquidationSpokeChange controller .add _).map _ = _ at executed
  cases applied : applyLiquidationSpokeChange controller .add
      {authorized with contractTtl := ttl, store := GuestExecutableStorage.projectStorage ttl authorized.store} with
  | error error => simp [applied, Except.map] at executed
  | ok pair =>
    obtain ⟨id, committed⟩ := pair
    simp only [applied, Except.map, Except.ok.injEq, Prod.mk.injEq] at executed
    obtain ⟨rfl, rfl⟩ := executed
    change Except.ok (Value.fromU32 id.bv, _) = .ok (wire, _) at encoded
    have wireEq := congrArg Prod.fst (Except.ok.inj encoded)
    have prior := renewed_admin_spoke_curves (ttl := ttl) auth frame valid
    obtain ⟨_, config, _, validConfig, _, persisted, _⟩ :=
      applied_liquidation_spoke_change_valid applied prior
    exact ⟨id, config, wireEq.symm, (ControllerSupplyHost.write_shared_persistent_exact persisted).1, validConfig⟩

theorem check_credit_listing_preserves_values
    {controller address spoke seizure before market after}
    (checked : checkCreditListingFlag controller address spoke seizure before market = .ok after) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold checkCreditListingFlag at checked
  obtain ⟨⟨listing, stored⟩, read, checked⟩ := exceptSucceeded checked
  have values := ControllerSupplyHost.read_persistent_preserves_values read
  cases listing with
  | none =>
    cases checked
    exact values
  | some raw =>
    obtain ⟨blocked, _, checked⟩ := exceptSucceeded checked
    cases blocked <;> cases checked
    exact values

private theorem precheck_liquidation_repay_flags_preserves_values
    {controller address spoke payments before enabled after}
    (checked : precheckLiquidationRepayFlags controller address spoke payments before enabled = .ok after) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  unfold precheckLiquidationRepayFlags at checked
  split at checked
  · exact PoolSupplyHost.except_foldlM_preserves
      (relation := fun input output : GuestLedger.Store =>
        ∀ slot, Storage.valueAt output slot = Storage.valueAt input slot)
      (fun _ _ => rfl) (fun first second slot => (second slot).trans (first slot))
      (fun ran => check_credit_listing_preserves_values ran) checked
  · cases checked
    exact fun _ => rfl

def SpokeCurvesUnchanged (controller : GuestLedger.Context) (input output : GuestLedger.State) : Prop :=
  ∀ spoke : U32,
    let slot := controller.storage.slot .persistent (ControllerSupplyMarkets.configKey "Spoke" spoke)
    Storage.valueAt (GuestLedger.commitStorageFrame output.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame input.store) slot

/-- The modeled price call must preserve Controller spoke values. The
listed-asset reads and the Pool index call need no extra premise. -/
def PriceCallPreservesSpokeCurves (controller : GuestLedger.Context) (oracle : CreditOracleCall) : Prop :=
  ∀ request input reply output, request.functionName = "prices" →
    oracle request input = .ok (reply, output) → SpokeCurvesUnchanged controller input output

/-- The linked aggregator preserves Controller spoke rows through instance
and configuration TTL renewals. The provider and fallback calls carry
the same guarantee for the three delegated price methods. -/
theorem linked_reflector_prices_preserve_spoke_curves {controller info oracleAt call}
    (provider : SupplyPriceAggregator.PriceRoutePreserves call (SpokeCurvesUnchanged controller)) :
    PriceCallPreservesSpokeCurves controller (SupplyPriceAggregator.linkReflectorPrices info oracleAt call) := by
  have route := SupplyPriceAggregator.linked_price_route_preserves
    (oracleAt := oracleAt) (info := info) (relation := SpokeCurvesUnchanged controller)
    (fun _ _ => rfl) (fun first second spoke => (second spoke).trans (first spoke)) (by
      intro input output same spoke
      exact same _ rfl) provider
  intro request input reply output method called
  exact route request input reply output (Or.inl method) called

theorem load_credit_planning_preserves_spoke_curves
    {controller call oracle env borrower payments before earlyRepayFlags loaded after}
    (ran : loadCreditPlanningMarkets controller call oracle env borrower payments before earlyRepayFlags =
      .ok (loaded, after))
    (oracleFrame : PriceCallPreservesSpokeCurves controller oracle)
    (previous : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame after.store) := by
  unfold loadCreditPlanningMarkets at ran
  split at ran
  · contradiction
  · obtain ⟨checked, flags, markets⟩ := exceptSucceeded ran
    have readFrame := precheck_liquidation_repay_flags_preserves_values (PoolSupplyHost.exceptUnmap flags)
    have marketFrame := ControllerSupplyMarkets.supply_risk_loader_preserves
      (rel := SpokeCurvesUnchanged controller)
      (fun _ _ => rfl) (fun first second spoke => (second spoke).trans (first spoke))
      oracleFrame (fun _ _ _ _ indexes spoke => PoolSupplyHost.bulk_indexes_preserve_values indexes _)
      (PoolSupplyHost.exceptUnmap markets)
    intro spoke raw found
    have equal := marketFrame spoke
    dsimp only at equal
    rw [GuestLedger.commit_untouched_storage, readFrame] at equal
    exact previous spoke raw (equal ▸ found)

/-- Linked portfolio reads supply the extracted risk snapshot and the live
spoke configuration supplies its liquidation curve. Typed callers check
repayment listings before valuation. The SDK scanner already checked them. -/
noncomputable def planLiquidationWithLiveMarkets (controller : GuestLedger.Context) (call : PoolCall)
    (oracle : CreditOracleCall) (env : ControllerRepayHost.Env) (borrower : Account)
    (payments : List ControllerSupplyHost.Payment) (before : GuestLedger.State)
    (precheckedRepay : Bool := false) :
    Except SupplyError (Plan × Cache × RepayOffers × GuestLedger.State) := do
  let (loaded, priced) ← loadCreditPlanningMarkets controller call oracle env borrower payments before (!precheckedRepay)
  let ((snapshot, bounds), valued) ← controllerResult
    (controller_aeneas.positions.liquidation.plan.prepare_liquidation_snapshot env borrower payments loaded)
  let (config, configured) ← (loadLiquidationSpoke controller borrower.spoke_id priced).mapError .boundary
  let (plan, cache) ← controllerResult
    (controller_aeneas.positions.liquidation.plan.finish_liquidation_plan env borrower payments
      snapshot bounds config valued)
  let store := GuestLedger.commitStorageFrame configured.store
  let flags := (plan.seized.map (·.hub_asset)).foldlM
    (checkCreditListingFlag controller call.address borrower.spoke_id true) store
  let checked ← flags.mapError .boundary
  let offered ← creditPlanOffers env payments plan
  return (plan, cache, offered, {configured with store := GuestLedger.startStorageFrame checked})

noncomputable def planCreditWithLiveMarkets (controller : GuestLedger.Context) (call : PoolCall)
    (oracle : CreditOracleCall) (env : ControllerRepayHost.Env) (borrower : Account)
    (payments : List ControllerSupplyHost.Payment) (before : GuestLedger.State) :
    Except SupplyError (Plan × Cache × RepayOffers × GuestLedger.State) :=
  planLiquidationWithLiveMarkets controller call oracle env borrower payments before

theorem live_liquidation_plan_uses_linked_portfolio
    {controller call oracle env borrower payments before precheckedRepay plan cache offered after}
    (ran : planLiquidationWithLiveMarkets controller call oracle env borrower payments before precheckedRepay =
      .ok (plan, cache, offered, after)) :
    ∃ loaded priced snapshot bounds valued config configured checked,
      loadCreditPlanningMarkets controller call oracle env borrower payments before (!precheckedRepay) = .ok (loaded, priced) ∧
      context.Context.load_markets loaded (creditPortfolioMarkets borrower) = .ok loaded ∧
      controller_aeneas.positions.liquidation.plan.prepare_liquidation_snapshot env borrower payments loaded =
        .ok ((snapshot, bounds), valued) ∧
      loadLiquidationSpoke controller borrower.spoke_id priced = .ok (config, configured) ∧
      controller_aeneas.positions.liquidation.plan.finish_liquidation_plan env borrower payments
        snapshot bounds config valued = .ok (plan, cache) ∧
      (plan.seized.map (·.hub_asset)).foldlM (checkCreditListingFlag controller call.address borrower.spoke_id true)
        (GuestLedger.commitStorageFrame configured.store) = .ok checked ∧
      creditPlanOffers env payments plan = .ok offered ∧
      after = {configured with store := GuestLedger.startStorageFrame checked} := by
  unfold planLiquidationWithLiveMarkets at ran
  obtain ⟨⟨loaded, priced⟩, read, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨snapshot, bounds⟩, valued⟩, prepared, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨config, configured⟩, spoke, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, planned, ran⟩ := exceptSucceeded ran
  obtain ⟨checked, flags, ran⟩ := exceptSucceeded ran
  obtain ⟨_, offers, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl, rfl, rfl⟩ := ran
  exact ⟨loaded, priced, snapshot, bounds, valued, config, configured, checked, read,
    live_credit_planning_cache_is_used read, controller_result_accepted prepared, PoolSupplyHost.exceptUnmap spoke,
    controller_result_accepted planned, PoolSupplyHost.exceptUnmap flags, offers, rfl⟩

/-- The liquidation curve passed into normalization is computed from the
exact persisted spoke payload selected by the borrower's decoded spoke. -/
theorem live_liquidation_plan_uses_stored_curve
    {controller call oracle env borrower payments before precheckedRepay plan cache offered after}
    (ran : planLiquidationWithLiveMarkets controller call oracle env borrower payments before precheckedRepay =
      .ok (plan, cache, offered, after)) :
    ∃ (priced : GuestLedger.State), ∃ raw config curve snapshot bounds valued repayment normalized,
      Storage.getContractData controller.storage (GuestLedger.commitStorageFrame priced.store)
        .persistent (ControllerSupplyMarkets.configKey "Spoke" borrower.spoke_id) = .ok raw ∧
      decodeLiquidationSpoke raw = .ok config ∧
      controller_aeneas.positions.liquidation.curve.LiquidationCurve.from_config config = .ok curve ∧
      controller_aeneas.positions.liquidation.math.normalize_repayment_plan env borrower payments
        snapshot bounds curve valued = .ok (repayment, normalized) := by
  obtain ⟨_, priced, snap, bounds, valued, config, _, _, _, _, _, configRead, finished, _, _, _⟩ :=
    live_liquidation_plan_uses_linked_portfolio ran
  obtain ⟨raw, _, read, decoded, _, _⟩ := live_liquidation_spoke_from_storage configRead
  obtain ⟨curve, repayment, normalized, _, _, fromConfig, normalization, _, _, _⟩ :=
    finished_liquidation_plan_uses_config env borrower payments snap bounds config valued (plan, cache) finished
  exact ⟨priced, raw, config, curve, snap, bounds, valued, repayment, normalized,
    read, decoded, fromConfig, normalization⟩

/-- On the linked reflector route the planner uses a valid persisted
curve and preserves the invariant for subsequent modeled transactions. -/
theorem live_liquidation_plan_keeps_valid_spoke_curves
    {controller pool info oracleAt provider env borrower payments before precheckedRepay plan cache offered after}
    (ran : planLiquidationWithLiveMarkets controller pool
      (SupplyPriceAggregator.linkReflectorPrices info oracleAt provider) env borrower payments before precheckedRepay =
        .ok (plan, cache, offered, after))
    (providers : SupplyPriceAggregator.PriceRoutePreserves provider (SpokeCurvesUnchanged controller))
    (initial : ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store)) :
    ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame after.store) ∧
      ∃ (priced configured : GuestLedger.State) (config : controller_aeneas.types.SpokeConfig),
        loadLiquidationSpoke controller borrower.spoke_id priced = .ok (config, configured) ∧
        ValidLiquidationCurveConfig config := by
  obtain ⟨_, priced, _, _, _, config, configured, checked, read, _, _, spokeRead, _, flags, _, rfl⟩ :=
    live_liquidation_plan_uses_linked_portfolio ran
  have pricedValid := load_credit_planning_preserves_spoke_curves read
    (linked_reflector_prices_preserve_spoke_curves providers) initial
  refine ⟨?_, priced, configured, config, spokeRead, live_liquidation_spoke_is_valid spokeRead pricedValid⟩
  have configuredValid := load_liquidation_spoke_preserves_validity spokeRead pricedValid
  have same := PoolSupplyHost.except_foldlM_preserves
    (relation := fun input output : GuestLedger.Store =>
      ∀ slot, Storage.valueAt output slot = Storage.valueAt input slot)
    (fun _ _ => rfl) (fun first second slot => (second slot).trans (first slot))
    (fun success => check_credit_listing_preserves_values success) flags
  intro id raw found
  change Storage.valueAt (GuestLedger.commitStorageFrame (GuestLedger.startStorageFrame checked)) _ =
    some raw at found
  rw [GuestLedger.commit_untouched_storage, same] at found
  exact configuredValid id raw found

/-- For a nonempty seize-all plan, the linked planner supplies the unhealthy
snapshot and the exact repayment and share rows used by settlement. The
valuation bounds give the normalization spec in the same cache used by the
seizure calculation and returned to settlement. -/
theorem live_liquidation_seize_all_witness
    {controller call oracle env borrower payments before precheckedRepay plan cache offered after}
    (ran : planLiquidationWithLiveMarkets controller call oracle env borrower payments before precheckedRepay =
      .ok (plan, cache, offered, after))
    (seizeAll : plan.repayment.seize_all = true)
    (nonempty : (plan.seized : List _).isEmpty = false) :
    ∃ loaded priced snap bounds valued config configured,
      loadCreditPlanningMarkets controller call oracle env borrower payments before (!precheckedRepay) =
        .ok (loaded, priced) ∧
      controller_aeneas.positions.liquidation.plan.prepare_liquidation_snapshot env borrower payments loaded =
        .ok ((snap, bounds), valued) ∧
      loadLiquidationSpoke controller borrower.spoke_id priced = .ok (config, configured) ∧
      snap.hf.val < 10^18 ∧
      (0 < snap.total_collateral.val →
        FixedPoint.HalfUpSpec.IsHalfUp (snap.weighted_collateral.val * 10^18)
          snap.total_collateral.val snap.proportion_seized.val) ∧
      controller_aeneas.positions.liquidation.curve.max_bonus_for_threshold env
        snap.proportion_seized = .ok bounds.max ∧
      ((∀ curve repayment ready,
          controller_aeneas.positions.liquidation.curve.LiquidationCurve.from_config config = .ok curve →
          controller_aeneas.positions.liquidation.math.normalize_repayment_plan
            env borrower payments snap bounds curve valued = .ok (repayment, ready) →
          SeizureCalculationDomain borrower snap.total_collateral repayment ready) →
        ∃ curve ready,
          controller_aeneas.positions.liquidation.curve.LiquidationCurve.from_config config = .ok curve ∧
          controller_aeneas.positions.liquidation.math.normalize_repayment_plan
            env borrower payments snap bounds curve valued = .ok (plan.repayment, ready) ∧
          SzOut (planLeg ready snap.total_collateral.val plan.repayment) Prod.fst ready
            borrower.supply_positions plan.seized ∧ cache = ready ∧
          (LinkedLiquidationValuationBounds loaded borrower →
            ValidStoredSpokeCurves controller (GuestLedger.commitStorageFrame before.store) →
            PriceCallPreservesSpokeCurves controller oracle →
            snap.total_debt.val ≤ 10^36 →
            (borrower.borrow_positions : List _).length < 2^32 →
            (∀ merged, controller_aeneas.payment_legs.aggregate_positive_payments env payments = .ok merged →
              LiquidationRepaymentBounds loaded borrower merged) →
            ∃ merged,
              controller_aeneas.payment_legs.aggregate_positive_payments env payments = .ok merged ∧
              cache = loaded ∧ LiquidationSnapshotValues snap cache borrower ∧ EstDomain snap bounds curve ∧
              (∀ row ∈ borrower.supply_positions, RawSupplyOK cache row) ∧
              (plan.repayment.repays_all_debt = true ↔ plan.repayment.full_close = true ∧
                RepayCoversDebt cache borrower plan.repayment.repaid) ∧
              NormSpec cache borrower merged env snap bounds curve plan.repayment)) := by
  obtain ⟨loaded, priced, snap, bounds, valued, config, configured, _, read, _, prepared, configRead,
    finished, _, _, _⟩ := live_liquidation_plan_uses_linked_portfolio ran
  obtain ⟨_, _, _, _, _, _, _, _, unhealthy⟩ :=
    prepared_liquidation_snapshot_uses_totals env borrower payments loaded _ prepared
  obtain ⟨rounding, maximum⟩ := prepared_liquidation_snapshot_quote_inputs prepared
  refine ⟨loaded, priced, snap, bounds, valued, config, configured, read, prepared, configRead, unhealthy,
    rounding, maximum, ?_⟩
  intro seizureDomain
  obtain ⟨curve, ready, configured, normalized, shares, cacheEq⟩ :=
    finished_liquidation_seize_all_witness finished seizeAll nonempty seizureDomain
  refine ⟨curve, ready, configured, normalized, shares, cacheEq, ?_⟩
  intro numeric validLedger oracleFrame debtCap debtFits repaymentDomain
  have validConfig := live_liquidation_spoke_is_valid configRead
    (load_credit_planning_preserves_spoke_curves read oracleFrame validLedger)
  obtain ⟨valuedEq, snapshotValues, snapshotBounds⟩ := linked_liquidation_snapshot_values read prepared numeric
  rw [valuedEq] at normalized
  have estimate := liquidation_estimate_domain_from_config snapshotBounds configured validConfig debtCap
  obtain ⟨merged, aggregated, readyEq, coverage, spec⟩ :=
    normalized_seize_all_uses_repayment_bounds normalized seizeAll estimate debtFits repaymentDomain
  have settlementCache := cacheEq.trans readyEq
  rw [settlementCache]
  have serves := live_credit_planning_cache_serves_portfolio read
  refine ⟨merged, aggregated, rfl, snapshotValues, estimate, ?_, coverage, spec⟩
  intro row member
  exact ⟨serves row.1 (List.mem_append_left _ (List.mem_map_of_mem member)), numeric.supply row member⟩

theorem live_liquidation_empty_seizure_has_no_repayment
    {controller call oracle env borrower payments before precheckedRepay plan cache offered after}
    (ran : planLiquidationWithLiveMarkets controller call oracle env borrower payments before precheckedRepay =
      .ok (plan, cache, offered, after))
    (empty : (plan.seized : List _).isEmpty = true) :
    (plan.repayment.repaid : List _) = [] ∧ plan.repayment.repay_usd = controller_aeneas.math.fp.Wad.ZERO := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, finished, _, _, _⟩ :=
    live_liquidation_plan_uses_linked_portfolio ran
  obtain ⟨_, _, _, _, _, repayment⟩ := finished_liquidation_empty_seizure_refunds_all finished empty
  rw [repayment]
  exact ⟨rfl, rfl⟩

/-- Existing receiver execution with a fresh planning cache populated by
the configured aggregator and the linked Pool before any repayment. -/
noncomputable def executeExistingCreditWithLiveMarkets (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (check : StellarAsset.Authorize) (env : ControllerRepayHost.Env) (request : ExistingCreditRequest)
    (before : GuestLedger.State) : Except SupplyError ((U64 × CreditResult) × GuestLedger.State) := do
  let (credit, admitted) ← (admitExistingCredit controller nftAt call.address call.addressId request before).mapError .boundary
  let (plan, cache, offered, ready) ← planCreditWithLiveMarkets controller call oracle env credit.borrower
    request.payments admitted
  let (result, after) ← finalizeFundedCredit call check request.liquidator env credit.borrower credit.receiver
    cache offered plan controller request.borrowerId request.receiverId.val credit.borrowerMode
    ready (checkCreditReceiverLimits controller call env false)
  return ((request.receiverId.val, result), after)

/-- Fresh receiver execution starts the same linked planner after the
mint. Planning failure remains inside the transaction that owns the mint. -/
noncomputable def executeFreshCreditWithLiveMarkets (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (check : StellarAsset.Authorize) (env : ControllerRepayHost.Env) (request : FreshCreditRequest)
    (before : GuestLedger.State) : Except SupplyError ((U64 × CreditResult) × GuestLedger.State) := do
  let (id, credit, admitted) ← (admitFreshCredit controller nftAt call.address call.addressId request before).mapError .boundary
  let (plan, cache, offered, ready) ← planCreditWithLiveMarkets controller call oracle env credit.borrower
    request.payments admitted
  let (result, after) ← finalizeFundedCredit call check request.liquidator env credit.borrower credit.receiver
    cache offered plan controller request.borrowerId id credit.borrowerMode
    ready (checkCreditReceiverLimits controller call env true)
  return ((id, result), after)

theorem live_existing_credit_uses_linked_plan
    {controller nftAt call oracle check env request before id result after}
    (ran : executeExistingCreditWithLiveMarkets controller nftAt call oracle check env request before =
      .ok ((id, result), after)) :
    ∃ credit admitted plan cache offered ready,
      admitExistingCredit controller nftAt call.address call.addressId request before = .ok (credit, admitted) ∧
      planCreditWithLiveMarkets controller call oracle env credit.borrower request.payments admitted =
        .ok (plan, cache, offered, ready) ∧ id = request.receiverId.val ∧
      finalizeFundedCredit call check request.liquidator env credit.borrower credit.receiver
        cache offered plan controller request.borrowerId id credit.borrowerMode ready
        (checkCreditReceiverLimits controller call env false) = .ok (result, after) := by
  unfold executeExistingCreditWithLiveMarkets at ran
  obtain ⟨⟨credit, admitted⟩, admission, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨plan, cache, offered, ready⟩, planned, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, finalized, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := ran
  exact ⟨credit, admitted, plan, cache, offered, ready, PoolSupplyHost.exceptUnmap admission, planned, rfl, finalized⟩

theorem live_fresh_credit_execution_uses_linked_plan
    {controller nftAt call oracle check env request before id result after}
    (ran : executeFreshCreditWithLiveMarkets controller nftAt call oracle check env request before =
      .ok ((id, result), after)) :
    ∃ credit admitted plan cache offered ready,
      admitFreshCredit controller nftAt call.address call.addressId request before = .ok (id, credit, admitted) ∧
      planCreditWithLiveMarkets controller call oracle env credit.borrower request.payments admitted =
        .ok (plan, cache, offered, ready) ∧
      finalizeFundedCredit call check request.liquidator env credit.borrower credit.receiver
        cache offered plan controller request.borrowerId id credit.borrowerMode ready
        (checkCreditReceiverLimits controller call env true) = .ok (result, after) := by
  unfold executeFreshCreditWithLiveMarkets at ran
  obtain ⟨⟨_, credit, admitted⟩, admission, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨plan, cache, offered, ready⟩, planned, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, finalized, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := ran
  exact ⟨credit, admitted, plan, cache, offered, ready, PoolSupplyHost.exceptUnmap admission, planned, finalized⟩

theorem live_fresh_credit_planning_failure_restores_mint
    {controller nftAt call oracle check env request before id credit admitted error}
    (minted : admitFreshCredit controller nftAt call.address call.addressId request before =
      .ok (id, credit, admitted))
    (denied : planCreditWithLiveMarkets controller call oracle env credit.borrower request.payments admitted =
      .error error) :
    Transaction.step (fun state () =>
      executeFreshCreditWithLiveMarkets controller nftAt call oracle check env request state)
      before () = (.error error, before) := by
  apply Transaction.step_error
  simp [executeFreshCreditWithLiveMarkets, minted, denied, Except.mapError, Bind.bind, Except.bind]

theorem live_existing_credit_failure_rolls_back
    {controller nftAt call oracle check env request before error}
    (failed : executeExistingCreditWithLiveMarkets controller nftAt call oracle check env request before =
      .error error) :
    Transaction.step (fun state () =>
      executeExistingCreditWithLiveMarkets controller nftAt call oracle check env request state)
      before () = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem live_fresh_credit_failure_rolls_back
    {controller nftAt call oracle check env request before error}
    (failed : executeFreshCreditWithLiveMarkets controller nftAt call oracle check env request before =
      .error error) :
    Transaction.step (fun state () =>
      executeFreshCreditWithLiveMarkets controller nftAt call oracle check env request state)
      before () = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

def badDebtSeizureEntries (account : Account) : List FeeEntry :=
  ((account.supply_positions : List _).map fun (market, position) =>
    ⟨market, .Deposit, ⟨position.scaled_amount⟩⟩) ++
  ((account.borrow_positions : List _).map fun (market, position) =>
    ⟨market, .Borrow, ⟨position.scaled_amount⟩⟩)

private def badDebtMarket (entry : FeeEntry) : PoolSupplyHost.Key :=
  ⟨entry.hub_asset.hub_id, entry.hub_asset.asset⟩

def badDebtSeizureArgument (entry : FeeEntry) : PoolSupplyHost.Key × PoolSupplyHost.SeizureSide × I128 :=
  (badDebtMarket entry, (match entry.side with | .Deposit => .Deposit | .Borrow => .Borrow),
    entry.position.scaled_amount)

def badDebtSeizureValues (address : Nat → RuntimeVal) (account : Account) : List RuntimeVal :=
  (badDebtSeizureEntries account).map fun entry =>
    let (key, side, shares) := badDebtSeizureArgument entry
    PoolSupplyHost.seizureVal address key side shares

private theorem bad_debt_seizure_arguments_decode (call : PoolCall) (entries : List FeeEntry)
    (identity : ∀ entry ∈ entries,
      call.addressId (call.address entry.hub_asset.asset) = some entry.hub_asset.asset) :
    (entries.map fun entry =>
      let (key, side, shares) := badDebtSeizureArgument entry
      PoolSupplyHost.seizureVal call.address key side shares).mapM (PoolSupplyHost.decodeSeizure call.addressId) =
        some (entries.map badDebtSeizureArgument) := by
  induction entries with
  | nil => rfl
  | cons entry rest ih =>
    have head := PoolSupplyHost.decode_canonical_seizure call.address call.addressId
      (badDebtSeizureArgument entry).1 (badDebtSeizureArgument entry).2.1 (badDebtSeizureArgument entry).2.2
      (identity entry (by simp))
    have tail := ih (fun row mem => identity row (List.mem_cons_of_mem _ mem))
    simp [head, tail]

/-- The Pool child is authorized by its configured owner and sees all
remaining supplies in map order, followed by all remaining debts. -/
def invokeBadDebtSeizure (call : PoolCall) (before : GuestLedger.State) (account : Account) :
    Except SupplyError GuestLedger.State := do
  let values := badDebtSeizureValues call.address account
  let (wire, objects) ← (GuestInt256.encode before.objects (.vector values)).mapError .boundary
  let opened := PoolSupplyHost.pushAuthFrame { before with objects := objects }
    ⟨call.pool.contractId, "seize_positions", [.vector values]⟩
  let (_, settled) ← PoolSupplyHost.invokeSeizuresOnLedger call.pool call.info call.address
    call.addressId ⟨opened.auth, opened.objects⟩ opened wire
  return closePoolFrame settled

/-- The cleanup child stages the typed borrower entries in order and carries
all tracked market invariants through the mixed deposit and borrow batch. -/
theorem bad_debt_seizure_child_reconciles
    {call before account after} (tracked : PoolSupplyHost.Key → Prop)
    (ran : invokeBadDebtSeizure call before account = .ok after)
    (identity : ∀ entry ∈ badDebtSeizureEntries account,
      call.addressId (call.address entry.hub_asset.asset) = some entry.hub_asset.asset)
    (covers : ∀ entry ∈ badDebtSeizureEntries account, tracked (badDebtMarket entry))
    (initial : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame before.store) key) :
    (∃ (opened : GuestLedger.State) (checked : GuestAuth.State) (renewed : GuestLedger.State)
        (snapshots : List PoolSupplyHost.Snapshot) (scanned : GuestLedger.State),
      opened.store = before.store ∧
      PoolSupplyHost.authorizeOwner call.pool.storage (GuestLedger.commitStorageFrame opened.store)
        ⟨opened.auth, opened.objects⟩ = .ok checked ∧
      PoolSupplyHost.renewPoolSupplyInstance call.pool
        { opened with auth := checked.auth, objects := checked.objects } = .ok renewed ∧
      PoolSupplyHost.SeizureLedgerTrace call.pool call.info call.address call.addressId renewed
        ((badDebtSeizureEntries account).map badDebtSeizureArgument) snapshots scanned ∧
      after = closePoolFrame (PoolSupplyHost.publishMarketSnapshots call.pool call.address scanned snapshots
        (GuestLedger.commitStorageFrame scanned.store))) ∧
    ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame after.store) key := by
  unfold invokeBadDebtSeizure at ran
  obtain ⟨⟨wire, objects⟩, encoded, ran⟩ := exceptSucceeded ran
  let opened := PoolSupplyHost.pushAuthFrame { before with objects := objects }
    ⟨call.pool.contractId, "seize_positions", [.vector (badDebtSeizureValues call.address account)]⟩
  change (do
    let (_, settled) ← PoolSupplyHost.invokeSeizuresOnLedger call.pool call.info call.address
      call.addressId ⟨opened.auth, opened.objects⟩ opened wire
    return closePoolFrame settled) = .ok after at ran
  obtain ⟨⟨ack, settled⟩, called, closed⟩ := exceptSucceeded ran
  cases ack
  obtain ⟨values, checked, renewed, snapshots, scanned, args, owner, renewal, scan, published⟩ :=
    PoolSupplyHost.seizures_authorize_and_publish_snapshots called
  have decoded := PoolSupplyHost.encoded_vector_decodes before.objects objects
    (badDebtSeizureValues call.address account) wire (PoolSupplyHost.exceptUnmap encoded)
  have valuesEq : values = badDebtSeizureValues call.address account := by
    simpa [PoolSupplyHost.readBatchArgument, opened, PoolSupplyHost.pushAuthFrame, decoded,
      Bind.bind, Except.bind, Pure.pure, Except.pure] using args.symm
  subst values
  have ready := fun key included =>
    PoolSupplyHost.supply_instance_renewal_preserves_markets renewal (initial key included)
  obtain ⟨trace, preserved, _⟩ := PoolSupplyHost.scan_seizures_matches_accounting .execution tracked scan
    (bad_debt_seizure_arguments_decode call (badDebtSeizureEntries account) identity)
    (.inl (fun arg member => by
      obtain ⟨entry, present, rfl⟩ := List.mem_map.mp member
      exact covers entry present))
    ready
  have close : after = closePoolFrame settled := (Except.ok.inj closed).symm
  rw [published] at close
  refine ⟨⟨opened, checked, renewed, snapshots, scanned, rfl, owner, renewal, trace, close⟩, ?_⟩
  intro key included
  rw [close]
  change PoolSupplyHost.StoredSupplyInvariant call.pool.storage call.info.timestamp call.address call.addressId
    (GuestLedger.commitStorageFrame (GuestLedger.startStorageFrame
      (GuestLedger.commitStorageFrame scanned.store))) key
  rw [GuestLedger.commit_untouched_storage]
  exact preserved key included

def badDebtCleanupData (id : U64) (totals : Totals) : RuntimeVal :=
  .map [(.symbol "account_id".toUTF8, .u64 id.bv),
    (.symbol "total_borrow_usd_wad".toUTF8, .int128 .signed totals.total_debt.bv),
    (.symbol "total_collateral_usd_wad".toUTF8, .int128 .signed totals.total_collateral.bv)]

def badDebtCleanupTopics : List RuntimeVal := [.symbol "debt".toUTF8, .symbol "bad_debt".toUTF8]

/-- Socialization releases the remaining spoke usage, seizes both sides,
persists usage and emits the event with the pre-cleanup health totals.
The retained buffer is the input from the preceding Credit finalizers. -/
noncomputable def stageBadDebtCleanup (controller : GuestLedger.Context) (call : PoolCall)
    (env : ControllerRepayHost.Env) (id : U64) (account : Account) (totals : Totals)
    (retained : UsageBuffer) (before : GuestLedger.State) : Except SupplyError GuestLedger.State := do
  let exits := (badDebtSeizureEntries account).map fun entry =>
    ⟨badDebtMarket entry, (match entry.side with | .Deposit => .Supply | .Borrow => .Borrow),
      entry.position.scaled_amount⟩
  let (loaded, buffer) ← exits.foldlM (bufferCreditUsage controller call.address env account.spoke_id)
    (GuestLedger.commitStorageFrame before.store, retained)
  let settled ← invokeBadDebtSeizure call {before with store := GuestLedger.startStorageFrame loaded} account
  let store ← (persistCreditUsageRows controller call.address account.spoke_id (buffer.map Prod.snd)
    (GuestLedger.commitStorageFrame settled.store)).mapError .storage
  let events := GuestEvents.record settled.events controller.contractId badDebtCleanupTopics
    (badDebtCleanupData id totals)
  return {settled with store := GuestLedger.startStorageFrame store, events := events}

theorem staged_bad_debt_cleanup_event_order
    {controller call env id account totals retained before after}
    (ran : stageBadDebtCleanup controller call env id account totals retained before = .ok after) :
    ∃ loaded settled,
      invokeBadDebtSeizure call {before with store := GuestLedger.startStorageFrame loaded} account =
        .ok settled ∧ after.events.toList = settled.events.toList ++
          [⟨controller.contractId, badDebtCleanupTopics, badDebtCleanupData id totals, false⟩] := by
  unfold stageBadDebtCleanup at ran
  obtain ⟨⟨loaded, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨settled, seized, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨loaded, settled, seized, GuestEvents.record_order _ _ _ _⟩

/-- The accounting witness survives Controller spoke-usage writeback. -/
theorem staged_bad_debt_cleanup_reconciles
    {controller call env id account totals retained before after} (tracked : PoolSupplyHost.Key → Prop)
    (ran : stageBadDebtCleanup controller call env id account totals retained before = .ok after)
    (separate : call.pool.storage.currentContract ≠ controller.storage.currentContract)
    (identity : ∀ entry ∈ badDebtSeizureEntries account,
      call.addressId (call.address entry.hub_asset.asset) = some entry.hub_asset.asset)
    (covers : ∀ entry ∈ badDebtSeizureEntries account, tracked (badDebtMarket entry))
    (initial : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame before.store) key) :
    (∃ renewed snapshots scanned,
      PoolSupplyHost.SeizureLedgerTrace call.pool call.info call.address call.addressId renewed
        ((badDebtSeizureEntries account).map badDebtSeizureArgument) snapshots scanned ∧
      after.events.toList =
        (PoolSupplyHost.publishMarketSnapshots call.pool call.address scanned snapshots
          (GuestLedger.commitStorageFrame scanned.store)).events.toList ++
          [⟨controller.contractId, badDebtCleanupTopics, badDebtCleanupData id totals, false⟩]) ∧
    ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame after.store) key := by
  unfold stageBadDebtCleanup at ran
  obtain ⟨⟨loaded, buffer⟩, buffered, ran⟩ := exceptSucceeded ran
  obtain ⟨settled, seized, ran⟩ := exceptSucceeded ran
  obtain ⟨_, written, ran⟩ := exceptSucceeded ran
  cases ran
  have reads : PoolSupplyHost.PoolRowsPreserved call.pool.storage call.address before
      {before with store := GuestLedger.startStorageFrame loaded} := by
    apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
    intro slot _ _
    change Storage.valueAt (GuestLedger.commitStorageFrame (GuestLedger.startStorageFrame loaded)) slot = _
    rw [GuestLedger.commit_untouched_storage]
    exact buffer_credit_usage_batch_preserves_values buffered slot
  obtain ⟨⟨_, _, renewed, snapshots, scanned, _, _, _, trace, published⟩, accounted⟩ :=
    bad_debt_seizure_child_reconciles tracked seized identity covers
      (fun key member => reads.invariant (initial key member))
  constructor
  · refine ⟨renewed, snapshots, scanned, trace, ?_⟩
    rw [GuestEvents.record_order]
    rw [published]
    rfl
  · intro key member
    refine PoolSupplyHost.PoolRowsPreserved.invariant ?_ (accounted key member)
    apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
    intro slot contract _
    rw [show GuestLedger.commitStorageFrame (GuestLedger.startStorageFrame _) = _ from
      GuestLedger.commit_untouched_storage _]
    rw [ControllerSupplyHost.persisted_spoke_usage_batch_values (PoolSupplyHost.exceptUnmap written)]
    apply ControllerSupplyHost.spoke_usage_value_after_unrelated
    intro row _ equal
    exact separate (contract.symm.trans (congrArg Storage.Slot.contract equal))

theorem staged_bad_debt_cleanup_failure_rolls_back
    {controller call env id account totals retained before error}
    (failed : stageBadDebtCleanup controller call env id account totals retained before = .error error) :
    Transaction.step (fun state () => do
      let after ← stageBadDebtCleanup controller call env id account totals retained state
      return ((), after)) before () = (.error error, before) := by
  apply Transaction.step_error
  simp [failed, Bind.bind, Except.bind]

def borrowerAccountKeys (id : U64) : List RuntimeVal :=
  [accountKey "AccountMeta" id, supplyPositionsKey id, borrowPositionsKey id, accountKey "Delegates" id]

def removeCreditBorrower (controller : GuestLedger.Context) (id : U64)
    (before : GuestLedger.Store) : Except Storage.Error GuestLedger.Store :=
  (borrowerAccountKeys id).foldlM
    (fun store key => Storage.delContractData controller.storage store .persistent key) before

theorem borrower_account_removal_exact {controller id before after}
    (removed : removeCreditBorrower controller id before = .ok after)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) :
    after slot = if slot ∈ (borrowerAccountKeys id).map (controller.storage.slot .persistent)
      then none else before slot := by
  unfold removeCreditBorrower at removed
  generalize borrowerAccountKeys id = keys at *
  induction keys generalizing before with
  | nil =>
    change Except.ok before = .ok after at removed
    obtain rfl := Except.ok.inj removed
    simp
  | cons key rest ih =>
    rw [List.foldlM_cons] at removed
    obtain ⟨next, deleted, tail⟩ := exceptSucceeded removed
    obtain ⟨gone, frame⟩ := Storage.del_contract_data_effect controller.storage before next .persistent key deleted
    rw [ih tail]
    by_cases inRest : slot ∈ rest.map (controller.storage.slot .persistent)
    · simp [inRest]
    · by_cases atKey : slot = controller.storage.slot .persistent key
      · simp [atKey, gone]
      · simp [atKey, inRest, frame slot atKey]

abbrev PositionNftCall := GuestCall.Request → GuestLedger.State →
  Except SorobanLean.Wasm.Trap (RuntimeVal × GuestLedger.State)

/-- Production removes all Controller account rows, then burns the
position NFT through its configured contract. -/
def removeCreditBorrowerAndBurn (controller : GuestLedger.Context) (nftCall : PositionNftCall)
    (id : U64) (before : GuestLedger.State) : Except SupplyError GuestLedger.State := do
  let removed ← (removeCreditBorrower controller id (GuestLedger.commitStorageFrame before.store)).mapError .storage
  let nft ← (ControllerSupplyHost.instanceValue controller removed "PositionNft" 53).mapError .boundary
  let .contractAddress nft := nft | throw (.boundary .typeMismatch)
  if 2 ^ 32 ≤ id.val then throw (.boundary (.hostError 0 24))
  let (burned, after) ← (nftCall ⟨nft, "burn", [.u32 (BitVec.ofNat 32 id.val)]⟩
    {before with store := GuestLedger.startStorageFrame removed}).mapError .boundary
  let .void := burned | throw (.boundary .typeMismatch)
  return after

theorem borrower_rows_removed_before_nft_burn {controller nftCall id before after}
    (ran : removeCreditBorrowerAndBurn controller nftCall id before = .ok after) :
    ∃ removed nft,
      (∀ key ∈ borrowerAccountKeys id, removed (controller.storage.slot .persistent key) = none) ∧
      ControllerSupplyHost.instanceValue controller removed "PositionNft" 53 = .ok (.contractAddress nft) ∧
      nftCall ⟨nft, "burn", [.u32 (BitVec.ofNat 32 id.val)]⟩
        {before with store := GuestLedger.startStorageFrame removed} = .ok (.void, after) ∧
      removeCreditBorrower controller id (GuestLedger.commitStorageFrame before.store) = .ok removed := by
  unfold removeCreditBorrowerAndBurn at ran
  obtain ⟨removed, deleted, ran⟩ := exceptSucceeded ran
  obtain ⟨target, configured, ran⟩ := exceptSucceeded ran
  cases target <;> try contradiction
  rename_i nft
  dsimp only at ran
  split at ran
  · contradiction
  · obtain ⟨⟨value, returned⟩, burned, ran⟩ := exceptSucceeded ran
    cases value <;> try contradiction
    cases ran
    refine ⟨removed, nft, ?_, PoolSupplyHost.exceptUnmap configured, PoolSupplyHost.exceptUnmap burned,
      PoolSupplyHost.exceptUnmap deleted⟩
    intro key member
    rw [borrower_account_removal_exact (PoolSupplyHost.exceptUnmap deleted)]
    exact ite_eq_left (List.mem_map_of_mem member)

/-- The configured child burns the same token that identifies the deleted
borrower rows. The event names the owner read by the NFT, not the liquidator. -/
theorem linked_credit_borrower_nft_removed {controller nftAt id before after}
    (ran : removeCreditBorrowerAndBurn controller (ControllerSupplyCreation.callPositionNftBurn nftAt)
      id before = .ok after)
    (separate : ∀ nft, nftAt nft.contractId = some nft →
      controller.storage.currentContract ≠ nft.storage.currentContract) :
    ∃ (removed : GuestLedger.Store) (nft : GuestLedger.Context)
      (owner : StellarAsset.Address) (live : GuestLedger.State),
      (∀ key ∈ borrowerAccountKeys id, removed (controller.storage.slot .persistent key) = none) ∧
      (∀ key ∈ borrowerAccountKeys id, Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (controller.storage.slot .persistent key) = none) ∧
      ControllerSupplyHost.instanceValue controller removed "PositionNft" 53 = .ok (.contractAddress nft.contractId) ∧
      nftAt nft.contractId = some nft ∧
      Storage.valueAt (GuestLedger.commitStorageFrame live.store)
        (nft.storage.slot .persistent (.vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 id.val)])) =
        some owner.value ∧
      Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (nft.storage.slot .persistent (.vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 id.val)])) = none ∧
      after.events = GuestEvents.record before.events nft.contractId [.symbol "burn".toUTF8, owner.value]
        (.map [(.symbol "token_id".toUTF8, .u32 (BitVec.ofNat 32 id.val))]) ∧
      (∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
        slot ∉ (borrowerAccountKeys id).map (controller.storage.slot .persistent) →
        slot.contract ≠ nft.storage.currentContract → GuestExecutableStorage.refOfSlot slot = none →
        Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
          Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot) := by
  obtain ⟨removed, target, gone, configured, called, removedOk⟩ := borrower_rows_removed_before_nft_burn ran
  obtain ⟨nft, registered, exactTarget, burned⟩ := ControllerSupplyCreation.linked_position_nft_burn called
  obtain ⟨live, owner, _, _, _, ownerRead, effects, _, _, event, eventsBefore, frame⟩ :=
    ControllerSupplyCreation.burn_position_nft_effects burned
  cases exactTarget
  refine ⟨removed, nft, owner, live, gone, ?_, configured, registered, ownerRead, effects.1,
    by simpa only [eventsBefore] using event, ?_⟩
  · intro key member
    let slot := controller.storage.slot .persistent key
    have ordinary : GuestExecutableStorage.refOfSlot slot = none := by
      simp only [borrowerAccountKeys, List.mem_cons, List.not_mem_nil, or_false] at member
      rcases member with rfl | rfl | rfl | rfl <;> rfl
    change Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot = none
    rw [frame slot (separate nft registered) ordinary, GuestLedger.commit_untouched_storage]
    unfold Storage.valueAt
    rw [gone key member]
    rfl
  · intro slot outsideKeys outsideNft ordinary
    rw [frame slot outsideNft ordinary, GuestLedger.commit_untouched_storage]
    unfold Storage.valueAt
    rw [borrower_account_removal_exact removedOk, ite_eq_right outsideKeys]

theorem linked_credit_nft_failure_restores_borrower_rows
    {controller nftAt id before removed target error}
    (deleted : removeCreditBorrower controller id (GuestLedger.commitStorageFrame before.store) = .ok removed)
    (configured : ControllerSupplyHost.instanceValue controller removed "PositionNft" 53 =
      .ok (.contractAddress target))
    (fits : id.val < 2 ^ 32)
    (denied : ControllerSupplyCreation.callPositionNftBurn nftAt
      ⟨target, "burn", [.u32 (BitVec.ofNat 32 id.val)]⟩
      {before with store := GuestLedger.startStorageFrame removed} = .error error) :
    Transaction.step
      (fun state () => (removeCreditBorrowerAndBurn controller
        (ControllerSupplyCreation.callPositionNftBurn nftAt) id state).map (fun after => ((), after)))
      before () = (.error (.boundary error), before) := by
  apply Transaction.step_error
  simp only [removeCreditBorrowerAndBurn, deleted, configured, Except.mapError, Bind.bind, Except.bind,
    ite_eq_right (not_le.mpr fits), denied, Except.map]

/-- Empty borrowers are removed. Residual debt is socialized only when
the extracted insolvency and collateral-dust gate approves. -/
noncomputable def finishLiquidationCleanup (controller : GuestLedger.Context) (call : PoolCall)
    (nftCall : PositionNftCall) (env : ControllerRepayHost.Env) (id : U64) (borrower : Account)
    (totals : Totals)
    (retained : UsageBuffer) (before : GuestLedger.State) : Except SupplyError GuestLedger.State := do
  if (borrower.borrow_positions : List _).isEmpty then
    if (borrower.supply_positions : List _).isEmpty then
      return ← removeCreditBorrowerAndBurn controller nftCall id before
    else return before
  let socializable ← controllerResult (controller_aeneas.positions.liquidation.curve.is_socializable_bad_debt
    totals.total_debt totals.total_collateral)
  if !socializable then return before
  let staged ← stageBadDebtCleanup controller call env id borrower totals retained before
  removeCreditBorrowerAndBurn controller nftCall id staged

noncomputable def finishCreditCleanup (controller : GuestLedger.Context) (call : PoolCall)
    (nftCall : PositionNftCall) (env : ControllerRepayHost.Env) (id : U64) (result : CreditResult)
    (retained : UsageBuffer) (before : GuestLedger.State) : Except SupplyError GuestLedger.State :=
  finishLiquidationCleanup controller call nftCall env id result.borrower result.totals retained before

theorem liquidation_cleanup_branches_exact (controller : GuestLedger.Context) (call : PoolCall)
    (nftCall : PositionNftCall) (env : ControllerRepayHost.Env) (id : U64) (borrower : Account) (totals : Totals)
    (retained : UsageBuffer) (before : GuestLedger.State) :
    finishLiquidationCleanup controller call nftCall env id borrower totals retained before =
      if (borrower.borrow_positions : List _) = [] then
        if (borrower.supply_positions : List _) = [] then
          removeCreditBorrowerAndBurn controller nftCall id before
        else .ok before
      else if totals.total_collateral.val < totals.total_debt.val ∧
          totals.total_collateral.val ≤ 5 * 10^18 then
        stageBadDebtCleanup controller call env id borrower totals retained before >>=
          removeCreditBorrowerAndBurn controller nftCall id
      else .ok before := by
  unfold finishLiquidationCleanup
  simp only [List.isEmpty_iff]
  split
  · split <;> rfl
  · obtain ⟨eligible, returned, gate⟩ := spec_imp_eq_ok
      (is_socializable_bad_debt_spec totals.total_debt totals.total_collateral)
    cases eligible with
    | false =>
      have denied := fun h => Bool.false_ne_true (gate.mpr h)
      rw [ite_eq_right denied]
      simp [controllerResult, returned, Bind.bind, Except.bind, Pure.pure, Except.pure]
    | true =>
      have allowed := gate.mp rfl
      rw [ite_eq_left allowed]
      simp [controllerResult, returned, Bind.bind, Except.bind]

/-- Cleanup either retains the finalized account exactly or removes its
Controller rows and NFT. A later full account load fails at metadata in
both removal branches, even before consulting NFT ownership. -/
theorem liquidation_cleanup_borrower_state
    {controller call nftAt env id borrower totals retained before after}
    (ran : finishLiquidationCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt)
      env id borrower totals retained before = .ok after)
    (separate : ∀ nft, nftAt nft.contractId = some nft →
      controller.storage.currentContract ≠ nft.storage.currentContract) :
    let debtEmpty := (borrower.borrow_positions : List _) = []
    let supplyEmpty := (borrower.supply_positions : List _) = []
    let socializable := totals.total_collateral.val < totals.total_debt.val ∧ totals.total_collateral.val ≤ 5 * 10^18
    if (debtEmpty ∧ supplyEmpty) ∨ (¬debtEmpty ∧ socializable) then
      (∀ key ∈ borrowerAccountKeys id, Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (controller.storage.slot .persistent key) = none) ∧
      (Storage.enforce controller.storage (controller.storage.slot .persistent (accountKey "AccountMeta" id))
        .readOnly = .ok () → ControllerSupplyHost.loadExistingSupplyAccount controller nftAt
          (GuestLedger.commitStorageFrame after.store) id = .error (.hostError 0 24)) ∧
      ∃ (nft : GuestLedger.Context),
        nftAt nft.contractId = some nft ∧
        Storage.valueAt (GuestLedger.commitStorageFrame after.store)
          (nft.storage.slot .persistent (.vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 id.val)])) = none
    else after = before := by
  dsimp only
  rw [liquidation_cleanup_branches_exact] at ran
  have deleted {staged} (burned : removeCreditBorrowerAndBurn controller
      (ControllerSupplyCreation.callPositionNftBurn nftAt) id staged = .ok after) :
      (∀ key ∈ borrowerAccountKeys id, Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (controller.storage.slot .persistent key) = none) ∧
      (Storage.enforce controller.storage (controller.storage.slot .persistent (accountKey "AccountMeta" id))
        .readOnly = .ok () → ControllerSupplyHost.loadExistingSupplyAccount controller nftAt
          (GuestLedger.commitStorageFrame after.store) id = .error (.hostError 0 24)) ∧
      ∃ nft : GuestLedger.Context,
        nftAt nft.contractId = some nft ∧
        Storage.valueAt (GuestLedger.commitStorageFrame after.store)
          (nft.storage.slot .persistent (.vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 id.val)])) = none := by
    obtain ⟨_, nft, _, _, _, rows, _, registered, _, ownerGone, _, _⟩ :=
      linked_credit_borrower_nft_removed burned separate
    exact ⟨rows, fun read => ControllerSupplyHost.load_existing_account_missing_metadata read
      (rows _ (by simp [borrowerAccountKeys])), nft, registered, ownerGone⟩
  by_cases debt : (borrower.borrow_positions : List _) = []
  · by_cases supply : (borrower.supply_positions : List _) = []
    · simp only [debt, supply, ite_true, and_self, true_or] at ran ⊢
      exact deleted ran
    · simp [debt, supply] at ran ⊢
      exact ran.symm
  · by_cases social : totals.total_collateral.val < totals.total_debt.val ∧
        totals.total_collateral.val ≤ 5 * 10^18
    · simp only [debt, social, ite_false, ite_true, not_false_eq_true,
        false_and, false_or, true_and] at ran ⊢
      obtain ⟨_, _, burned⟩ := exceptSucceeded ran
      exact deleted burned
    · rw [ite_eq_right debt, ite_eq_right social] at ran
      simp only [debt, not_false_eq_true, false_and, false_or, true_and, ite_eq_right social]
      exact Except.ok.inj ran.symm

/-- The socializing branch carries the Pool's ordered accounting witness
through borrower deletion and NFT burn. The final ledger retains the Pool
accounting rows and appends the two cleanup events in order. -/
theorem finish_socialized_liquidation_reconciles
    {controller call nftAt env id borrower totals retained before after} (tracked : PoolSupplyHost.Key → Prop)
    (ran : finishLiquidationCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt)
      env id borrower totals retained before = .ok after)
    (debt : (borrower.borrow_positions : List _) ≠ [])
    (eligible : totals.total_collateral.val < totals.total_debt.val ∧ totals.total_collateral.val ≤ 5 * 10^18)
    (separateController : call.pool.storage.currentContract ≠ controller.storage.currentContract)
    (separateNft : ∀ nft, nftAt nft.contractId = some nft →
      controller.storage.currentContract ≠ nft.storage.currentContract ∧
        call.pool.storage.currentContract ≠ nft.storage.currentContract)
    (identity : ∀ entry ∈ badDebtSeizureEntries borrower,
      call.addressId (call.address entry.hub_asset.asset) = some entry.hub_asset.asset)
    (covers : ∀ entry ∈ badDebtSeizureEntries borrower, tracked (badDebtMarket entry))
    (initial : ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
      call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame before.store) key) :
    ∃ (staged renewed : GuestLedger.State) (snapshots : List PoolSupplyHost.Snapshot) (scanned : GuestLedger.State)
      (nft : GuestLedger.Context) (owner : StellarAsset.Address),
      PoolSupplyHost.SeizureLedgerTrace call.pool call.info call.address call.addressId renewed
        ((badDebtSeizureEntries borrower).map badDebtSeizureArgument) snapshots scanned ∧
      PoolSupplyHost.PoolRowsPreserved call.pool.storage call.address staged after ∧
      (∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant call.pool.storage
        call.info.timestamp call.address call.addressId (GuestLedger.commitStorageFrame after.store) key) ∧
      (∀ key ∈ borrowerAccountKeys id, Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (controller.storage.slot .persistent key) = none) ∧
      nftAt nft.contractId = some nft ∧
      Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (nft.storage.slot .persistent (.vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 id.val)])) = none ∧
      after.events.toList =
        (PoolSupplyHost.publishMarketSnapshots call.pool call.address scanned snapshots
          (GuestLedger.commitStorageFrame scanned.store)).events.toList ++
          [⟨controller.contractId, badDebtCleanupTopics, badDebtCleanupData id totals, false⟩,
           ⟨nft.contractId, [.symbol "burn".toUTF8, owner.value],
             .map [(.symbol "token_id".toUTF8, .u32 (BitVec.ofNat 32 id.val))], false⟩] := by
  rw [liquidation_cleanup_branches_exact, ite_eq_right debt, ite_eq_left eligible] at ran
  obtain ⟨staged, accounted, burned⟩ := exceptSucceeded ran
  obtain ⟨⟨renewed, snapshots, scanned, trace, cleanupEvent⟩, marketInvariants⟩ :=
    staged_bad_debt_cleanup_reconciles tracked accounted separateController identity covers initial
  obtain ⟨_, nft, owner, _, _, removed, _, registered, _, ownerGone, burnEvent, ordinary⟩ :=
    linked_credit_borrower_nft_removed burned (fun nft found => (separateNft nft found).1)
  have frame : PoolSupplyHost.PoolRowsPreserved call.pool.storage call.address staged after := by
    apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
    intro slot marketSlot ordinarySlot
    apply ordinary slot _ (marketSlot ▸ (separateNft nft registered).2) ordinarySlot
    intro found
    obtain ⟨key, _, equal⟩ := List.mem_map.mp found
    exact separateController (marketSlot.symm.trans (congrArg Storage.Slot.contract equal.symm))
  refine ⟨staged, renewed, snapshots, scanned, nft, owner, trace, frame,
    fun key member => frame.invariant (marketInvariants key member), removed, registered, ownerGone, ?_⟩
  rw [burnEvent, GuestEvents.record_order, cleanupEvent, List.append_assoc]
  rfl

/-- Finalize Transfer and run the same cleanup used by Credit. The transfer
return is zero even when cleanup removes the borrower's Position NFT. -/
noncomputable def executeAssetTransferAndCleanup (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (check : StellarAsset.Authorize) (liquidator : StellarAsset.Address) (env : ControllerRepayHost.Env)
    (account : Account) (ctx : Cache) (offered : RepayOffers) (plan : Plan)
    (borrowerId : U64) (borrowerMode : U32) (before : GuestLedger.State)
    (listing : Bool → RepayLegGate := fun _ _ state => .ok state) :
    Except SupplyError (U64 × GuestLedger.State) := do
  let (result, finalized) ← settleFundedAssetTransfer controller call check liquidator env account ctx offered plan
    borrowerId borrowerMode before listing
  let after ← finishLiquidationCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt) env
    borrowerId result.merged.borrower result.totals result.merged.usage finalized
  return (0#u64, after)

theorem asset_transfer_cleanup_uses_finalized_borrower
    {controller nftAt call check liquidator env account ctx offered plan borrowerId borrowerMode before listing id after}
    (ran : executeAssetTransferAndCleanup controller nftAt call check liquidator env account ctx offered plan
      borrowerId borrowerMode before listing = .ok (id, after)) :
    id = 0#u64 ∧ ∃ result finalized,
      settleFundedAssetTransfer controller call check liquidator env account ctx offered plan
        borrowerId borrowerMode before listing = .ok (result, finalized) ∧
      finishLiquidationCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt) env
        borrowerId result.merged.borrower result.totals result.merged.usage finalized = .ok after := by
  unfold executeAssetTransferAndCleanup at ran
  obtain ⟨⟨result, finalized⟩, settled, ran⟩ := exceptSucceeded ran
  obtain ⟨_, cleaned, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨rfl, result, finalized, settled, cleaned⟩

theorem asset_transfer_cleanup_failure_rolls_back
    {controller nftAt call check liquidator env account ctx offered plan borrowerId borrowerMode before listing
      result finalized error}
    (settled : settleFundedAssetTransfer controller call check liquidator env account ctx offered plan
      borrowerId borrowerMode before listing = .ok (result, finalized))
    (failed : finishLiquidationCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt) env
      borrowerId result.merged.borrower result.totals result.merged.usage finalized = .error error) :
    Transaction.step
      (fun state () => executeAssetTransferAndCleanup controller nftAt call check liquidator env account ctx offered plan
        borrowerId borrowerMode state listing) before () = (.error error, before) := by
  apply Transaction.step_error
  simp [executeAssetTransferAndCleanup, settled, failed, Bind.bind, Except.bind]

structure TransferLiquidationRequest where
  liquidator : StellarAsset.Address
  borrowerId : U64
  payments : List ControllerSupplyHost.Payment

def transferLiquidationInvocation (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (request : TransferLiquidationRequest) : Auth.Invocation RuntimeVal :=
  liquidationInvocation controller address request.liquidator request.borrowerId request.payments
    (.vector [.symbol "Transfer".toUTF8])

def admitTransferLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (request : TransferLiquidationRequest) (before : GuestLedger.State)
    (authorize : StellarAsset.Authorize := StellarAsset.authorize) :
    Except SorobanLean.Wasm.Trap ((Account × U32) × GuestLedger.State) := do
  let (borrower, loaded, authorized) ← loadLiquidationBorrower controller nftAt request.liquidator
    request.borrowerId request.payments (transferLiquidationInvocation controller call.address request) before authorize
  let source ← ControllerSupplyHost.decodeLoadedControllerAccount call.addressId borrower
  return ((source, borrower.mode), { authorized with store := GuestLedger.startStorageFrame loaded })

theorem transfer_liquidation_admission_exact {controller nftAt call request before authorize account mode after}
    (ran : admitTransferLiquidation controller nftAt call request before authorize = .ok ((account, mode), after)) :
    ∃ borrower loaded authorized,
      authorize (PoolSupplyHost.pushAuthFrame before
        (transferLiquidationInvocation controller call.address request)) request.liquidator = .ok authorized ∧
      ControllerSupplyHost.sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false ∧
      ControllerSupplyHost.loadExistingSupplyAccount controller nftAt
        (GuestLedger.commitStorageFrame authorized.store) request.borrowerId = .ok (borrower, loaded) ∧
      request.payments ≠ [] ∧ ControllerSupplyHost.decodeLoadedControllerAccount call.addressId borrower = .ok account ∧
      mode = borrower.mode ∧ after = { authorized with store := GuestLedger.startStorageFrame loaded } := by
  unfold admitTransferLiquidation at ran
  obtain ⟨⟨borrower, loaded, authorized⟩, read, ran⟩ := exceptSucceeded ran
  obtain ⟨_, decoded, ran⟩ := exceptSucceeded ran
  cases ran
  obtain ⟨authorization, flag, borrowerRead, nonempty⟩ := loaded_liquidation_borrower_exact read
  exact ⟨borrower, loaded, authorized, authorization, flag, borrowerRead, nonempty, decoded, rfl, rfl⟩

theorem transfer_liquidation_admission_errors {controller nftAt call request before}
    (authorize : StellarAsset.Authorize) :
    let invocation := transferLiquidationInvocation controller call.address request
    let authorization := authorize (PoolSupplyHost.pushAuthFrame before invocation) request.liquidator
    (∀ error, authorization = .error error →
      admitTransferLiquidation controller nftAt call request before authorize = .error error) ∧
    ∀ authorized, authorization = .ok authorized →
      (ControllerSupplyHost.sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok true →
        admitTransferLiquidation controller nftAt call request before authorize = .error (.hostError 0 400)) ∧
      (ControllerSupplyHost.sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false →
        ∀ borrower loaded, ControllerSupplyHost.loadExistingSupplyAccount controller nftAt
          (GuestLedger.commitStorageFrame authorized.store) request.borrowerId = .ok (borrower, loaded) →
        request.payments = [] →
        admitTransferLiquidation controller nftAt call request before authorize = .error (.hostError 0 16)) := by
  dsimp only
  constructor
  · intro error denied
    simp [admitTransferLiquidation, loadLiquidationBorrower, denied, Bind.bind, Except.bind]
  · intro authorized allowed
    constructor
    · intro flash
      simp [admitTransferLiquidation, loadLiquidationBorrower, allowed, flash, Bind.bind, Except.bind]
      rfl
    · intro flash borrower loaded read empty
      have rejected : loadLiquidationBorrower controller nftAt request.liquidator request.borrowerId
          request.payments (transferLiquidationInvocation controller call.address request) before authorize =
          .error (.hostError 0 16) := by
        unfold loadLiquidationBorrower
        dsimp only
        rw [allowed]
        simp only [Bind.bind, Except.bind, flash, Bool.false_eq_true, ↓reduceIte, read, empty, List.isEmpty_nil]
        rfl
      simp [admitTransferLiquidation, rejected, Bind.bind, Except.bind]

def transferListingGate (controller : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (seizure : Bool) : RepayLegGate := fun market ledger => do
  let store ← (checkCreditListingFlag controller address spoke seizure
    (GuestLedger.commitStorageFrame ledger.store) market).mapError .boundary
  return { ledger with store := GuestLedger.startStorageFrame store }

theorem transfer_listing_gate_reports_contract_error
    {controller address spoke seizure ledger market config after}
    (read : ControllerSupplyHost.readPersistent controller (GuestLedger.commitStorageFrame ledger.store)
      (ControllerSupplyHost.spokeAssetKey address spoke ⟨market.hub_id, market.asset⟩) 518400 3110400 =
        .ok (some config, after))
    (blocked : ControllerSupplyMarkets.boolField config (if seizure then "no_seize" else "paused") = .ok true) :
    transferListingGate controller address spoke seizure market ledger =
      .error (.boundary (.hostError 0 (if seizure then 318 else 315))) := by
  rw [transferListingGate]
  simp [credit_listing_blocks_the_selected_leg read blocked, Except.mapError, Bind.bind, Except.bind]

noncomputable def executeAdmittedTransferLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (check : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (request : TransferLiquidationRequest) (borrower : Account) (mode : U32)
    (admitted : GuestLedger.State) (precheckedRepay : Bool) :
    Except SupplyError (U64 × GuestLedger.State) := do
  let (plan, cache, offered, ready) ← planLiquidationWithLiveMarkets controller call oracle env borrower
    request.payments admitted precheckedRepay
  let (id, after) ← executeAssetTransferAndCleanup controller nftAt call check request.liquidator env borrower
    cache offered plan request.borrowerId mode ready (transferListingGate controller call.address borrower.spoke_id)
  return (id, closePoolFrame after)

/-- Typed Transfer enters the public authorization frame, plans using the
live portfolio and spoke, then carries out settlement and cleanup. -/
noncomputable def executeTransferLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (check : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (request : TransferLiquidationRequest) (before : GuestLedger.State) :
    Except SupplyError (U64 × GuestLedger.State) := do
  let ((borrower, mode), admitted) ← (admitTransferLiquidation controller nftAt call request before check).mapError .boundary
  executeAdmittedTransferLiquidation controller nftAt call oracle check env request borrower mode admitted false

theorem admitted_transfer_liquidation_exact
    {controller nftAt call oracle check env request borrower mode admitted precheckedRepay id after}
    (ran : executeAdmittedTransferLiquidation controller nftAt call oracle check env request borrower mode
      admitted precheckedRepay = .ok (id, after)) :
    id = 0#u64 ∧ ∃ plan cache offered ready settled,
      planLiquidationWithLiveMarkets controller call oracle env borrower request.payments admitted precheckedRepay =
        .ok (plan, cache, offered, ready) ∧
      executeAssetTransferAndCleanup controller nftAt call check request.liquidator env borrower cache offered plan
        request.borrowerId mode ready (transferListingGate controller call.address borrower.spoke_id) =
        .ok (id, settled) ∧ after = closePoolFrame settled := by
  unfold executeAdmittedTransferLiquidation at ran
  obtain ⟨⟨plan, cache, offered, ready⟩, planned, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, settled⟩, executed, ran⟩ := exceptSucceeded ran
  cases ran
  exact ⟨(asset_transfer_cleanup_uses_finalized_borrower executed).1, plan, cache, offered, ready, settled,
    planned, executed, rfl⟩

/-- The Transfer repayment gate runs before any Pool repayment call. -/
theorem admitted_transfer_empty_seizure_rejected
    {controller nftAt call oracle check env request borrower mode admitted precheckedRepay plan cache offered ready}
    (planned : planLiquidationWithLiveMarkets controller call oracle env borrower request.payments admitted
      precheckedRepay = .ok (plan, cache, offered, ready))
    (empty : (plan.seized : List _).isEmpty = true) :
    executeAdmittedTransferLiquidation controller nftAt call oracle check env request borrower mode
      admitted precheckedRepay = .error (.boundary (.hostError 0 16)) := by
  have payment := (live_liquidation_empty_seizure_has_no_repayment planned empty).1
  simp [executeAdmittedTransferLiquidation, planned, executeAssetTransferAndCleanup,
    settleFundedAssetTransfer, executeFundedAssetSeizure, payment, Bind.bind, Except.bind]

theorem typed_transfer_liquidation_exact {controller nftAt call oracle check env request before id after}
    (ran : executeTransferLiquidation controller nftAt call oracle check env request before = .ok (id, after)) :
    id = 0#u64 ∧ ∃ borrower mode admitted plan cache offered ready settled,
      admitTransferLiquidation controller nftAt call request before check = .ok ((borrower, mode), admitted) ∧
      planLiquidationWithLiveMarkets controller call oracle env borrower request.payments admitted =
        .ok (plan, cache, offered, ready) ∧
      executeAssetTransferAndCleanup controller nftAt call check request.liquidator env borrower cache offered plan
        request.borrowerId mode ready (transferListingGate controller call.address borrower.spoke_id) =
        .ok (id, settled) ∧ after = closePoolFrame settled := by
  unfold executeTransferLiquidation at ran
  obtain ⟨⟨⟨borrower, mode⟩, admitted⟩, admission, ran⟩ := exceptSucceeded ran
  obtain ⟨zero, plan, cache, offered, ready, settled, planned, executed, closed⟩ :=
    admitted_transfer_liquidation_exact ran
  exact ⟨zero, borrower, mode, admitted, plan, cache, offered,
    ready, settled, PoolSupplyHost.exceptUnmap admission, planned, executed, closed⟩

theorem typed_transfer_liquidation_failure_restores_entry {controller nftAt call oracle check env request before error}
    (failed : executeTransferLiquidation controller nftAt call oracle check env request before = .error error) :
    Transaction.step (fun ledger input => executeTransferLiquidation controller nftAt call oracle check env input ledger)
      before request = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

structure SdkLiquidationArgs where
  liquidator : StellarAsset.Address
  borrowerId : U64
  payments : List RuntimeVal

inductive SdkSeizeMode where
  | transfer
  | credit (receiverId : U64)

def SdkSeizeMode.value : SdkSeizeMode → RuntimeVal
  | .transfer => .vector [.symbol "Transfer".toUTF8]
  | .credit id => .vector [.symbol "Credit".toUTF8, .u64 id.bv]

def decodeSdkSeizeMode : List RuntimeVal → Except SorobanLean.Wasm.Trap SdkSeizeMode
  | [.symbol tag] =>
    if tag == "Transfer".toUTF8 then .ok .transfer else .error ControllerSupplyHost.sdkArgumentError
  | [.symbol tag, .u64 id] =>
    if tag == "Credit".toUTF8 then .ok (.credit ⟨id⟩) else .error ControllerSupplyHost.sdkArgumentError
  | _ => .error ControllerSupplyHost.sdkArgumentError

theorem sdk_credit_mode_preserves_receiver (id : U64) :
    decodeSdkSeizeMode [.symbol "Credit".toUTF8, .u64 id.bv] = .ok (.credit id) := by
  cases id
  rfl

def decodeSdkLiquidationArgs (objects : GuestObjects.Table) :
    List GuestObjects.Word → Except SorobanLean.Wasm.Trap (SdkLiquidationArgs × SdkSeizeMode)
  | [liquidator, borrower, payments, mode] => do
    let bad := ControllerSupplyHost.sdkArgumentError
    let .ok address := GuestInt256.decode objects liquidator | throw bad
    let .ok sender := StellarAsset.address address | throw bad
    let .ok (.u64 id) := GuestInt256.decode objects borrower | throw bad
    let .ok rows := GuestObjects.readVector objects payments | throw bad
    let .ok tags := GuestObjects.readVector objects mode | throw bad
    let selected ← decodeSdkSeizeMode tags
    return (⟨sender, ⟨id⟩, rows⟩, selected)
  | _ => .error GuestCall.invalidAction

def decodeTransferLiquidationArgs (objects : GuestObjects.Table) (wire : List GuestObjects.Word) :
    Except SorobanLean.Wasm.Trap SdkLiquidationArgs := do
  let (args, mode) ← decodeSdkLiquidationArgs objects wire
  let .transfer := mode | throw ControllerSupplyHost.sdkArgumentError
  return args

/-- Authorize the original SDK payment vector while its elements are still
lazy. The conversion of one row is only attempted as the planner visits it. -/
def SdkLiquidationArgs.invocation (controller : GuestLedger.Context)
    (args : SdkLiquidationArgs) (mode : SdkSeizeMode := .transfer) : Auth.Invocation RuntimeVal :=
  ⟨controller.contractId, "liquidate",
    [args.liquidator.value, .u64 args.borrowerId.bv, .vector args.payments,
      mode.value]⟩

def decodeLiquidationPlanningPayment (addressId : RuntimeVal → Option Nat) (value : RuntimeVal) :
    Except SorobanLean.Wasm.Trap ControllerSupplyHost.Payment :=
  -- Rust's typed Vec iterator unwraps the element conversion.
  (ControllerSupplyHost.decodeSdkPayment addressId value).mapError fun _ => .unreachable

def readLiquidationPlanningPayments (controller : GuestLedger.Context) (call : PoolCall) (spoke : U32) :
    GuestLedger.Store → List RuntimeVal →
    Except SorobanLean.Wasm.Trap (List ControllerSupplyHost.Payment × GuestLedger.Store)
  | store, [] => .ok ([], store)
  | store, value :: more => do
    let payment ← decodeLiquidationPlanningPayment call.addressId value
    let checked ← checkCreditListingFlag controller call.address spoke false store payment.1
    let (other, after) ← readLiquidationPlanningPayments controller call spoke checked more
    return (payment :: other, after)

theorem transfer_listing_error_precedes_tail_decode {controller call spoke store value more payment error}
    (decoded : decodeLiquidationPlanningPayment call.addressId value = .ok payment)
    (rejected : checkCreditListingFlag controller call.address spoke false store payment.1 = .error error) :
    readLiquidationPlanningPayments controller call spoke store (value :: more) = .error error := by
  simp [readLiquidationPlanningPayments, decoded, rejected, Bind.bind, Except.bind]

theorem malformed_transfer_payment_traps_before_listing {controller call spoke store value more error}
    (invalid : ControllerSupplyHost.decodeSdkPayment call.addressId value = .error error) :
    readLiquidationPlanningPayments controller call spoke store (value :: more) = .error .unreachable ∧
      GuestCall.recoveryCode .unreachable = some ⟨2, 6⟩ := by
  have first : decodeLiquidationPlanningPayment call.addressId value = .error .unreachable := by
    simp only [decodeLiquidationPlanningPayment, invalid, Except.mapError]
  constructor
  · simp only [readLiquidationPlanningPayments, first, Bind.bind, Except.bind]
  · rfl

theorem transfer_planning_scan_uses_sdk_rows {controller call spoke store values decoded after}
    (ran : readLiquidationPlanningPayments controller call spoke store values = .ok (decoded, after)) :
    values.mapM (decodeLiquidationPlanningPayment call.addressId) = .ok decoded ∧
      (decoded.map Prod.fst).foldlM
        (checkCreditListingFlag controller call.address spoke false) store = .ok after := by
  induction values generalizing store decoded after with
  | nil =>
    change Except.ok ([], store) = .ok (decoded, after) at ran
    cases ran
    exact ⟨rfl, rfl⟩
  | cons value more ih =>
    rw [readLiquidationPlanningPayments] at ran
    obtain ⟨payment, element, ran⟩ := exceptSucceeded ran
    obtain ⟨checked, flag, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨tail, final⟩, scan, ran⟩ := exceptSucceeded ran
    cases ran
    obtain ⟨decodedTail, checkedTail⟩ := ih scan
    exact ⟨by simp [List.mapM_cons, element, decodedTail, Bind.bind, Except.bind, Pure.pure, Except.pure],
      by simp [List.foldlM_cons, flag, checkedTail, Bind.bind, Except.bind]⟩

def admitSdkTransferLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (before : GuestLedger.State) (args : SdkLiquidationArgs) :
    Except SorobanLean.Wasm.Trap (TransferLiquidationRequest × Account × U32 × GuestLedger.State) := do
  let (borrower, loaded, authorized) ← loadLiquidationBorrower controller nftAt args.liquidator
    args.borrowerId args.payments (args.invocation controller) before authorize
  let source ← ControllerSupplyHost.decodeLoadedControllerAccount call.addressId borrower
  if (source.borrow_positions : List _).isEmpty then throw (.hostError 0 101)
  let (payments, checked) ← readLiquidationPlanningPayments controller call source.spoke_id loaded args.payments
  return (⟨args.liquidator, args.borrowerId, payments⟩, source, borrower.mode,
    { authorized with store := GuestLedger.startStorageFrame checked })

theorem sdk_transfer_admission_uses_original_vector {controller nftAt call authorize before args request borrower mode admitted}
    (ran : admitSdkTransferLiquidation controller nftAt call authorize before args =
      .ok (request, borrower, mode, admitted)) :
    ∃ (loadedBorrower : LedgerAccount) (loaded checked : GuestLedger.Store) (authorized : GuestLedger.State),
      loadLiquidationBorrower controller nftAt args.liquidator args.borrowerId args.payments
        (args.invocation controller) before authorize = .ok (loadedBorrower, loaded, authorized) ∧
      ControllerSupplyHost.decodeLoadedControllerAccount call.addressId loadedBorrower = .ok borrower ∧
      request.liquidator = args.liquidator ∧ request.borrowerId = args.borrowerId ∧ mode = loadedBorrower.mode ∧
      args.payments.mapM (decodeLiquidationPlanningPayment call.addressId) = .ok request.payments ∧
      (request.payments.map Prod.fst).foldlM (checkCreditListingFlag controller call.address borrower.spoke_id false)
        loaded = .ok checked ∧ admitted = { authorized with store := GuestLedger.startStorageFrame checked } := by
  unfold admitSdkTransferLiquidation at ran
  obtain ⟨⟨loadedBorrower, loaded, authorized⟩, admission, ran⟩ := exceptSucceeded ran
  obtain ⟨source, sourceDecoded, ran⟩ := exceptSucceeded ran
  split at ran
  · contradiction
  · obtain ⟨⟨_, checked⟩, scanned, ran⟩ := exceptSucceeded ran
    cases ran
    obtain ⟨decoded, flags⟩ := transfer_planning_scan_uses_sdk_rows scanned
    exact ⟨loadedBorrower, loaded, checked, authorized, admission, sourceDecoded, rfl, rfl, rfl, decoded, flags, rfl⟩

noncomputable def invokeDecodedSdkTransfer (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (authorize : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (before : GuestLedger.State) (args : SdkLiquidationArgs) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let (request, borrower, mode, admitted) ← (admitSdkTransferLiquidation controller nftAt call authorize
    before args).mapError .boundary
  let (id, committed) ← executeAdmittedTransferLiquidation controller nftAt call oracle authorize env
    request borrower mode admitted true
  let (returned, objects) ← (GuestObjects.encode committed.objects (.u64 id.bv)).mapError .boundary
  return (returned, { committed with objects })

noncomputable def invokeSdkTransferLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (authorize : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let args ← (decodeTransferLiquidationArgs before.objects wire).mapError .boundary
  invokeDecodedSdkTransfer controller nftAt call oracle authorize env before args

theorem sdk_transfer_returns_inline_zero {controller nftAt call oracle authorize env before wire returned final}
    (ran : invokeSdkTransferLiquidation controller nftAt call oracle authorize env before wire = .ok (returned, final)) :
    ∃ args request borrower mode admitted,
      decodeTransferLiquidationArgs before.objects wire = .ok args ∧
      admitSdkTransferLiquidation controller nftAt call authorize before args = .ok (request, borrower, mode, admitted) ∧
      executeAdmittedTransferLiquidation controller nftAt call oracle authorize env request borrower mode admitted true =
        .ok (0#u64, final) ∧
      returned = GuestU64.encodeInline 0 := by
  unfold invokeSdkTransferLiquidation at ran
  obtain ⟨args, decoded, ran⟩ := exceptSucceeded ran
  unfold invokeDecodedSdkTransfer at ran
  obtain ⟨⟨request, borrower, mode, admitted⟩, checked, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨id, committed⟩, settled, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨word, objects⟩, encoded, ran⟩ := exceptSucceeded ran
  have zero := (admitted_transfer_liquidation_exact settled).1
  subst id
  have inline : (0 : BitVec 64).toNat < GuestU64.smallMaxExclusive := by decide
  have same := PoolSupplyHost.exceptUnmap encoded
  change GuestObjects.encode committed.objects (.u64 (0 : BitVec 64)) = .ok (word, objects) at same
  simp only [GuestObjects.encode, inline, ↓reduceIte, Except.ok.injEq, Prod.mk.injEq] at same
  obtain ⟨rfl, rfl⟩ := same
  cases ran
  exact ⟨args, request, borrower, mode, admitted, PoolSupplyHost.exceptUnmap decoded,
    PoolSupplyHost.exceptUnmap checked, settled, rfl⟩

theorem sdk_transfer_failure_restores_entry {controller nftAt call oracle authorize env before wire error}
    (failed : invokeSdkTransferLiquidation controller nftAt call oracle authorize env before wire = .error error) :
    Transaction.step (invokeSdkTransferLiquidation controller nftAt call oracle authorize env) before wire =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem sdk_transfer_outer_decode_failure_precedes_admission
    {controller nftAt call oracle authorize env before wire error}
    (invalid : decodeTransferLiquidationArgs before.objects wire = .error error) :
    Transaction.step (invokeSdkTransferLiquidation controller nftAt call oracle authorize env) before wire =
      (.error (.boundary error), before) := by
  apply sdk_transfer_failure_restores_entry
  simp [invokeSdkTransferLiquidation, invalid, Except.mapError, Bind.bind, Except.bind]

theorem sdk_transfer_planning_scan_failure_restores_entry
    {controller nftAt call oracle authorize env before wire args borrower loaded authorized source error}
    (decoded : decodeTransferLiquidationArgs before.objects wire = .ok args)
    (admission : loadLiquidationBorrower controller nftAt args.liquidator args.borrowerId args.payments
      (args.invocation controller) before authorize = .ok (borrower, loaded, authorized))
    (position : ControllerSupplyHost.decodeLoadedControllerAccount call.addressId borrower = .ok source)
    (hasDebt : (source.borrow_positions : List _) ≠ [])
    (failed : readLiquidationPlanningPayments controller call source.spoke_id loaded args.payments = .error error) :
    Transaction.step (invokeSdkTransferLiquidation controller nftAt call oracle authorize env) before wire =
      (.error (.boundary error), before) := by
  apply sdk_transfer_failure_restores_entry
  simp [invokeSdkTransferLiquidation, invokeDecodedSdkTransfer, admitSdkTransferLiquidation, decoded, admission, position, hasDebt, failed,
    Except.mapError, Bind.bind, Except.bind]

noncomputable def invokeSignedSdkTransferLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (env : ControllerRepayHost.Env) :
    GuestLedger.State → List GuestObjects.Word → Except SupplyError (GuestObjects.Word × GuestLedger.State) :=
  invokeSdkTransferLiquidation controller nftAt call oracle (ControllerSupplyHost.authorizeSdkClassic controller) env

/-- Restore the signed invocation tracker, including nonce state, along
with all ledger effects if any later SDK or settlement stage fails. -/
theorem signed_sdk_transfer_failure_restores_nonce_state {controller nftAt call oracle env before wire error}
    (failed : invokeSignedSdkTransferLiquidation controller nftAt call oracle env before wire = .error error) :
    Transaction.step (invokeSignedSdkTransferLiquidation controller nftAt call oracle env) before wire =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem credit_socialization_then_burn
    {controller call nftCall env id result retained before after}
    (debt : (result.borrower.borrow_positions : List _) ≠ [])
    (eligible : result.totals.total_collateral.val < result.totals.total_debt.val ∧
      result.totals.total_collateral.val ≤ 5 * 10^18)
    (ran : finishCreditCleanup controller call nftCall env id result retained before = .ok after) :
    ∃ (settled staged : GuestLedger.State), ∃ (removed : GuestLedger.Store), ∃ nft,
      (∀ key ∈ borrowerAccountKeys id, removed (controller.storage.slot .persistent key) = none) ∧
      staged.events.toList = settled.events.toList ++
        [⟨controller.contractId, badDebtCleanupTopics, badDebtCleanupData id result.totals, false⟩] ∧
      nftCall ⟨nft, "burn", [.u32 (BitVec.ofNat 32 id.val)]⟩
        {staged with store := GuestLedger.startStorageFrame removed} = .ok (.void, after) := by
  rw [finishCreditCleanup, liquidation_cleanup_branches_exact, ite_eq_right debt, ite_eq_left eligible] at ran
  obtain ⟨staged, accounted, burned⟩ := exceptSucceeded ran
  obtain ⟨_, settled, _, events⟩ := staged_bad_debt_cleanup_event_order accounted
  obtain ⟨removed, nft, gone, _, burned, _⟩ := borrower_rows_removed_before_nft_burn burned
  exact ⟨settled, staged, removed, nft, gone, events, burned⟩

theorem credit_cleanup_failure_rolls_back
    {controller call nftCall env id result retained before error}
    (failed : finishCreditCleanup controller call nftCall env id result retained before = .error error) :
    Transaction.step (fun state () => do
      let after ← finishCreditCleanup controller call nftCall env id result retained state
      return ((), after)) before () = (.error error, before) := by
  apply Transaction.step_error
  simp [failed, Bind.bind, Except.bind]

/-- Finalization passes the actual buffered debit rows into cleanup. It
does not reconstruct a buffer from the persistent rows. -/
noncomputable def finalizeCreditAndCleanup (controller : GuestLedger.Context) (call : PoolCall)
    (nftCall : PositionNftCall) (check : StellarAsset.Authorize) (payer : StellarAsset.Address)
    (env : ControllerRepayHost.Env) (credit : CreditAdmission) (plan : Plan) (cache : Cache)
    (offered : RepayOffers) (borrowerId receiverId : U64) (fresh : Bool) (before : GuestLedger.State)
    (receiverCheck : CreditReceiverCheck := checkCreditReceiverLimits controller call env fresh) :
    Except SupplyError ((U64 × CreditResult) × GuestLedger.State) := do
  let ((result, retained), finalized) ← finalizeFundedCreditWithUsage call check payer env
    credit.borrower credit.receiver cache offered plan controller borrowerId receiverId credit.borrowerMode
    before receiverCheck
  let after ← finishCreditCleanup controller call nftCall env borrowerId result retained finalized
  return ((receiverId, result), after)

/-- Carry the usage exits from Pool repayment into Credit, fee bookkeeping,
the borrower and receiver writes, and the final cleanup. -/
noncomputable def finalizeOrderedCreditAndCleanup (controller : GuestLedger.Context) (call : PoolCall)
    (nftCall : PositionNftCall) (check : StellarAsset.Authorize) (payer : StellarAsset.Address)
    (env : ControllerRepayHost.Env) (credit : CreditAdmission) (plan : Plan) (cache : Cache)
    (offered : RepayOffers) (borrowerId receiverId : U64) (fresh : Bool) (before : GuestLedger.State)
    (receiverCheck : CreditReceiverCheck := checkCreditReceiverLimits controller call env fresh) :
    Except SupplyError ((U64 × CreditResult) × GuestLedger.State) := do
  let hasRepayment : Except SupplyError Unit :=
    if (plan.repayment.repaid : List _).isEmpty then .error (.boundary (.hostError 0 16)) else .ok ()
  hasRepayment
  let (((received, repaid, repayCtx), legs, repaymentUsage), repaidLedger) ←
    invokeLiquidationRepayWithUsage controller call check payer env credit.borrower cache offered before
      plan.repayment.repaid (transferListingGate controller call.address credit.borrower.spoke_id false)
  let ((result, announced), buffer) ← calculateOrderedCreditAfterRepayment controller call payer env
    repaid credit.receiver repayCtx plan received legs repaidLedger (some (controller.contractId, borrowerId))
    receiverCheck (transferListingGate controller call.address credit.borrower.spoke_id true) repaymentUsage
  let (_, seizures) ← controllerResult (creditSeizureRows env repaid result.permitted)
  let firstStore ← (persistCreditUsageRows controller call.address credit.borrower.spoke_id
    (buffer.map Prod.snd) (GuestLedger.commitStorageFrame announced.store)).mapError .storage
  let ((result, retained), finalized) ← commitFundedCredit call env controller credit.borrower.spoke_id
    borrowerId receiverId credit.borrowerMode result announced seizures buffer firstStore
  let after ← finishCreditCleanup controller call nftCall env borrowerId result retained finalized
  return ((receiverId, result), after)

theorem ordered_credit_carries_usage_into_writeback
    {controller call nftCall check payer env credit plan cache offered borrowerId receiverId fresh before
      receiverCheck id result after}
    (ran : finalizeOrderedCreditAndCleanup controller call nftCall check payer env credit plan cache offered
      borrowerId receiverId fresh before receiverCheck = .ok ((id, result), after)) :
    id = receiverId ∧ (plan.repayment.repaid : List _) ≠ [] ∧
      ∃ received repaid repayCtx legs repaymentUsage repaidLedger announced seizures
        buffer firstStore finalized,
      invokeLiquidationRepayWithUsage controller call check payer env credit.borrower cache offered before
        plan.repayment.repaid (transferListingGate controller call.address credit.borrower.spoke_id false) =
        .ok (((received, repaid, repayCtx), legs, repaymentUsage), repaidLedger) ∧
      calculateOrderedCreditAfterRepayment controller call payer env repaid credit.receiver repayCtx plan received
        legs repaidLedger (some (controller.contractId, borrowerId)) receiverCheck
        (transferListingGate controller call.address credit.borrower.spoke_id true) repaymentUsage =
        .ok ((result, announced), buffer) ∧
      persistCreditUsageRows controller call.address credit.borrower.spoke_id (buffer.map Prod.snd)
        (GuestLedger.commitStorageFrame announced.store) = .ok firstStore ∧
      commitFundedCredit call env controller credit.borrower.spoke_id borrowerId receiverId credit.borrowerMode
        result announced seizures buffer firstStore = .ok ((result, buffer), finalized) ∧
      finishCreditCleanup controller call nftCall env borrowerId result buffer finalized = .ok after := by
  unfold finalizeOrderedCreditAndCleanup at ran
  obtain ⟨_, nonempty, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨⟨received, repaid, repayCtx⟩, legs, repaymentUsage⟩, repaidLedger⟩, repayment, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨calculated, announced⟩, buffer⟩, calculation, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, seizures⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨firstStore, persist, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨⟨_, retained⟩, finalized⟩, committed, ran⟩ := exceptSucceeded ran
  obtain ⟨_, cleaned, ran⟩ := exceptSucceeded ran
  cases ran
  have preserved := committed
  unfold commitFundedCredit at preserved
  obtain ⟨_, _, preserved⟩ := exceptSucceeded preserved
  obtain ⟨_, _, preserved⟩ := exceptSucceeded preserved
  obtain ⟨_, _, preserved⟩ := exceptSucceeded preserved
  obtain ⟨_, _, preserved⟩ := exceptSucceeded preserved
  cases preserved
  refine ⟨rfl, ?_, received, repaid, repayCtx, legs, repaymentUsage, repaidLedger, announced, seizures,
    _, firstStore, finalized, repayment, calculation, PoolSupplyHost.exceptUnmap persist,
    committed, cleaned⟩
  intro empty
  simp [empty] at nonempty

theorem ordered_credit_repay_failure_precedes_receiver_checks
    {controller call nftCall check payer env credit plan cache offered borrowerId receiverId fresh before
      receiverCheck error}
    (nonempty : (plan.repayment.repaid : List _) ≠ [])
    (rejected : invokeLiquidationRepayWithUsage controller call check payer env credit.borrower cache offered before
      plan.repayment.repaid (transferListingGate controller call.address credit.borrower.spoke_id false) = .error error) :
    Transaction.step
      (fun state () => finalizeOrderedCreditAndCleanup controller call nftCall check payer env credit plan cache offered
        borrowerId receiverId fresh state receiverCheck) before () = (.error error, before) := by
  apply Transaction.step_error
  simp [finalizeOrderedCreditAndCleanup, nonempty, rejected, Bind.bind, Except.bind]

theorem finalized_credit_retains_usage_buffer
    {call check payer env account receiver ctx offered plan controller borrowerId receiverId borrowerMode before
      receiverCheck result buffer after}
    (ran : finalizeFundedCreditWithUsage call check payer env account receiver ctx offered plan controller
      borrowerId receiverId borrowerMode before receiverCheck = .ok ((result, buffer), after)) :
    ∃ announced firstStore,
      calculateFundedCredit call check payer env account receiver ctx offered plan before
        (some (controller.contractId, borrowerId)) receiverCheck = .ok (result, announced) ∧
      persistFundedCreditUsageWithBuffer controller call.address env account result
        (GuestLedger.commitStorageFrame announced.store) = .ok (buffer, firstStore) := by
  unfold finalizeFundedCreditWithUsage commitFundedCredit at ran
  obtain ⟨⟨credit, announced⟩, calculation, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨retained, firstStore⟩, buffered, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := ran
  exact ⟨announced, firstStore, calculation, buffered⟩

theorem finalized_credit_cleanup_uses_retained_buffer
    {controller call nftCall check payer env credit plan cache offered borrowerId receiverId fresh before
      receiverCheck id result after}
    (ran : finalizeCreditAndCleanup controller call nftCall check payer env credit plan cache offered
      borrowerId receiverId fresh before receiverCheck = .ok ((id, result), after)) :
    ∃ buffer finalized announced firstStore,
      id = receiverId ∧
      calculateFundedCredit call check payer env credit.borrower credit.receiver cache offered plan before
        (some (controller.contractId, borrowerId)) receiverCheck =
        .ok (result, announced) ∧
      persistFundedCreditUsageWithBuffer controller call.address env credit.borrower result
        (GuestLedger.commitStorageFrame announced.store) = .ok (buffer, firstStore) ∧
      finishCreditCleanup controller call nftCall env borrowerId result buffer finalized = .ok after := by
  unfold finalizeCreditAndCleanup at ran
  obtain ⟨⟨⟨_, buffer⟩, finalized⟩, finalizedStep, ran⟩ := exceptSucceeded ran
  obtain ⟨_, cleanup, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := ran
  obtain ⟨announced, firstStore, calculation, buffered⟩ := finalized_credit_retains_usage_buffer finalizedStep
  exact ⟨buffer, finalized, announced, firstStore, rfl, calculation, buffered, cleanup⟩

theorem finalized_credit_late_cleanup_failure
    {controller call nftCall check payer env credit plan cache offered borrowerId receiverId fresh before
      result buffer finalized error}
    (ran : finalizeFundedCreditWithUsage call check payer env credit.borrower credit.receiver cache offered plan
      controller borrowerId receiverId credit.borrowerMode before (checkCreditReceiverLimits controller call env fresh) =
      .ok ((result, buffer), finalized))
    (denied : finishCreditCleanup controller call nftCall env borrowerId result buffer finalized = .error error) :
    finalizeCreditAndCleanup controller call nftCall check payer env credit plan cache offered
      borrowerId receiverId fresh before = .error error := by
  simp [finalizeCreditAndCleanup, ran, denied, Bind.bind, Except.bind]

noncomputable def executeExistingCredit (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (check : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (request : ExistingCreditRequest) (before : GuestLedger.State) :
    Except SupplyError ((U64 × CreditResult) × GuestLedger.State) := do
  let (credit, admitted) ← (admitExistingCredit controller nftAt call.address call.addressId request before).mapError .boundary
  let (plan, cache, offered, ready) ← planCreditWithLiveMarkets controller call oracle env credit.borrower
    request.payments admitted
  finalizeOrderedCreditAndCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt)
    check request.liquidator env credit plan cache offered
    request.borrowerId request.receiverId.val false ready

noncomputable def executeFreshCredit (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (check : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (request : FreshCreditRequest) (before : GuestLedger.State) :
    Except SupplyError ((U64 × CreditResult) × GuestLedger.State) := do
  let (id, credit, admitted) ← (admitFreshCredit controller nftAt call.address call.addressId request before).mapError .boundary
  let (plan, cache, offered, ready) ← planCreditWithLiveMarkets controller call oracle env credit.borrower
    request.payments admitted
  finalizeOrderedCreditAndCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt)
    check request.liquidator env credit plan cache offered
    request.borrowerId id true ready

theorem existing_credit_returns_receiver_id
    {controller nftAt call oracle check env request before id result after}
    (ran : executeExistingCredit controller nftAt call oracle check env request before =
      .ok ((id, result), after)) :
    id = request.receiverId.val := by
  unfold executeExistingCredit at ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _, _, _⟩, _, ran⟩ := exceptSucceeded ran
  exact (ordered_credit_carries_usage_into_writeback ran).1

theorem fresh_credit_returns_admitted_receiver_id
    {controller nftAt call oracle check env request before id result after}
    (ran : executeFreshCredit controller nftAt call oracle check env request before =
      .ok ((id, result), after)) :
    ∃ credit admitted,
      admitFreshCredit controller nftAt call.address call.addressId request before = .ok (id, credit, admitted) := by
  unfold executeFreshCredit at ran
  obtain ⟨⟨receiverId, credit, admitted⟩, admission, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _, _, _⟩, _, ran⟩ := exceptSucceeded ran
  have idExact := (ordered_credit_carries_usage_into_writeback ran).1
  exact ⟨credit, admitted, idExact.symm ▸ PoolSupplyHost.exceptUnmap admission⟩

theorem existing_credit_cleanup_failure_restores_entry_ledger
    {controller nftAt call oracle check env request before credit admitted plan cache offered ready error}
    (admission : admitExistingCredit controller nftAt call.address call.addressId request before = .ok (credit, admitted))
    (planned : planCreditWithLiveMarkets controller call oracle env credit.borrower request.payments admitted =
      .ok (plan, cache, offered, ready))
    (denied : finalizeOrderedCreditAndCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt)
      check request.liquidator env credit plan cache offered
      request.borrowerId request.receiverId.val false ready = .error error) :
    Transaction.step (fun state () => executeExistingCredit controller nftAt call oracle check env request state)
      before () = (.error error, before) := by
  apply Transaction.step_error
  simp [executeExistingCredit, admission, planned, denied, Except.mapError, Bind.bind, Except.bind]

theorem fresh_credit_cleanup_failure_restores_entry_ledger
    {controller nftAt call oracle check env request before id credit admitted plan cache offered ready error}
    (admission : admitFreshCredit controller nftAt call.address call.addressId request before = .ok (id, credit, admitted))
    (planned : planCreditWithLiveMarkets controller call oracle env credit.borrower request.payments admitted =
      .ok (plan, cache, offered, ready))
    (denied : finalizeOrderedCreditAndCleanup controller call (ControllerSupplyCreation.callPositionNftBurn nftAt)
      check request.liquidator env credit plan cache offered
      request.borrowerId id true ready = .error error) :
    Transaction.step (fun state () => executeFreshCredit controller nftAt call oracle check env request state)
      before () = (.error error, before) := by
  apply Transaction.step_error
  simp [executeFreshCredit, admission, planned, denied, Except.mapError, Bind.bind, Except.bind]

def resolveSdkCreditReceiver (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (args : SdkLiquidationArgs) (requested : U64) (borrower : LedgerAccount)
    (loaded : GuestLedger.Store) (authorized : GuestLedger.State) :
    Except SorobanLean.Wasm.Trap (U64 × LedgerAccount × GuestLedger.State) := do
  let framed := { authorized with store := GuestLedger.startStorageFrame loaded }
  if fresh : requested = 0#u64 then
    ControllerSupplyCreation.createNormalAccount controller nftAt args.liquidator borrower.spoke true framed
  else do
    let (receiver, checked) ← loadExistingCreditReceiver controller nftAt loaded borrower
      ⟨args.liquidator, args.borrowerId, [], ⟨requested, fresh⟩⟩
    return (requested, receiver, { framed with store := GuestLedger.startStorageFrame checked })

theorem sdk_credit_receiver_keeps_requested_or_minted_id
    {controller nftAt args requested borrower loaded authorized id receiver after}
    (ran : resolveSdkCreditReceiver controller nftAt args requested borrower loaded authorized =
      .ok (id, receiver, after)) :
    (requested = 0#u64 ∧
      ControllerSupplyCreation.createNormalAccount controller nftAt args.liquidator borrower.spoke true
        { authorized with store := GuestLedger.startStorageFrame loaded } = .ok (id, receiver, after)) ∨
    (requested ≠ 0#u64 ∧ id = requested) := by
  unfold resolveSdkCreditReceiver at ran
  split at ran
  · exact .inl ⟨‹requested = 0#u64›, ran⟩
  · obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
    cases ran
    exact .inr ⟨‹requested ≠ 0#u64›, rfl⟩

def admitSdkCreditLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall)
    (authorize : StellarAsset.Authorize) (before : GuestLedger.State)
    (args : SdkLiquidationArgs) (requested : U64) :
    Except SorobanLean.Wasm.Trap (U64 × CreditAdmission × List ControllerSupplyHost.Payment × GuestLedger.State) := do
  let (borrower, loaded, authorized) ← loadLiquidationBorrower controller nftAt args.liquidator
    args.borrowerId args.payments (args.invocation controller (.credit requested)) before authorize
  let (id, receiver, resolved) ← resolveSdkCreditReceiver controller nftAt args requested borrower loaded authorized
  let source ← ControllerSupplyHost.decodeLoadedControllerAccount call.addressId borrower
  let destination ← ControllerSupplyHost.decodeLoadedControllerAccount call.addressId receiver
  if (source.borrow_positions : List _).isEmpty then throw (.hostError 0 101)
  let (payments, checked) ← readLiquidationPlanningPayments controller call source.spoke_id
    (GuestLedger.commitStorageFrame resolved.store) args.payments
  return (id, ⟨source, destination, borrower.mode⟩, payments,
    { resolved with store := GuestLedger.startStorageFrame checked })

theorem sdk_credit_receiver_error_precedes_payment_decode
    {controller nftAt call authorize before args requested borrower loaded authorized error}
    (borrowerRead : loadLiquidationBorrower controller nftAt args.liquidator args.borrowerId args.payments
      (args.invocation controller (.credit requested)) before authorize = .ok (borrower, loaded, authorized))
    (rejected : resolveSdkCreditReceiver controller nftAt args requested borrower loaded authorized = .error error) :
    admitSdkCreditLiquidation controller nftAt call authorize before args requested = .error error := by
  simp [admitSdkCreditLiquidation, borrowerRead, rejected, Bind.bind, Except.bind]

theorem sdk_credit_admission_uses_original_vector
    {controller nftAt call authorize before args requested id credit payments after}
    (ran : admitSdkCreditLiquidation controller nftAt call authorize before args requested =
      .ok (id, credit, payments, after)) :
    ∃ (borrower receiver : LedgerAccount) (loaded checked : GuestLedger.Store)
      (authorized resolved : GuestLedger.State),
      loadLiquidationBorrower controller nftAt args.liquidator args.borrowerId args.payments
        (args.invocation controller (.credit requested)) before authorize = .ok (borrower, loaded, authorized) ∧
      resolveSdkCreditReceiver controller nftAt args requested borrower loaded authorized =
        .ok (id, receiver, resolved) ∧
      ControllerSupplyHost.decodeLoadedControllerAccount call.addressId borrower = .ok credit.borrower ∧
      ControllerSupplyHost.decodeLoadedControllerAccount call.addressId receiver = .ok credit.receiver ∧
      credit.borrowerMode = borrower.mode ∧
      args.payments.mapM (decodeLiquidationPlanningPayment call.addressId) = .ok payments ∧
      (payments.map Prod.fst).foldlM (checkCreditListingFlag controller call.address credit.borrower.spoke_id false)
        (GuestLedger.commitStorageFrame resolved.store) = .ok checked ∧
      after = { resolved with store := GuestLedger.startStorageFrame checked } := by
  unfold admitSdkCreditLiquidation at ran
  obtain ⟨⟨borrower, loaded, authorized⟩, borrowerRead, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, receiver, resolved⟩, receiverRead, ran⟩ := exceptSucceeded ran
  obtain ⟨source, decoded, ran⟩ := exceptSucceeded ran
  obtain ⟨_, destination, ran⟩ := exceptSucceeded ran
  split at ran
  · contradiction
  · obtain ⟨⟨_, checked⟩, scan, ran⟩ := exceptSucceeded ran
    cases ran
    obtain ⟨rows, listing⟩ := transfer_planning_scan_uses_sdk_rows scan
    exact ⟨borrower, receiver, loaded, checked, authorized, resolved, borrowerRead, receiverRead, decoded,
      destination, rfl, rows, listing, rfl⟩

noncomputable def settleDecodedSdkCredit (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (authorize : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (before : GuestLedger.State) (args : SdkLiquidationArgs) (requested : U64) :
    Except SupplyError ((U64 × CreditResult) × GuestLedger.State) := do
  let (id, credit, payments, admitted) ← (admitSdkCreditLiquidation controller nftAt call authorize before args
    requested).mapError .boundary
  let (plan, cache, offered, ready) ← planLiquidationWithLiveMarkets controller call oracle env credit.borrower
    payments admitted true
  let fresh := requested == 0#u64
  finalizeOrderedCreditAndCleanup controller call
    (ControllerSupplyCreation.callPositionNftBurn nftAt) authorize args.liquidator env credit plan cache offered
    args.borrowerId id fresh ready

theorem settled_sdk_credit_returns_admitted_id
    {controller nftAt call oracle authorize env before args requested receiverId result committed}
    (ran : settleDecodedSdkCredit controller nftAt call oracle authorize env before args requested =
      .ok ((receiverId, result), committed)) :
    ∃ credit payments admitted plan cache offered ready,
      admitSdkCreditLiquidation controller nftAt call authorize before args requested =
        .ok (receiverId, credit, payments, admitted) ∧
      planLiquidationWithLiveMarkets controller call oracle env credit.borrower payments admitted true =
        .ok (plan, cache, offered, ready) ∧ (plan.repayment.repaid : List _) ≠ [] := by
  unfold settleDecodedSdkCredit at ran
  obtain ⟨⟨id, credit, payments, admitted⟩, receiver, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨plan, cache, offered, ready⟩, planned, ran⟩ := exceptSucceeded ran
  obtain ⟨exactId, nonempty, _⟩ := ordered_credit_carries_usage_into_writeback ran
  subst receiverId
  exact ⟨credit, payments, admitted, plan, cache, offered, ready,
    PoolSupplyHost.exceptUnmap receiver, planned, nonempty⟩

/-- Credit reaches the same repayment gate after resolving its receiver. -/
theorem sdk_credit_empty_seizure_rejected
    {controller nftAt call oracle authorize env before args requested receiverId credit payments admitted
      plan cache offered ready}
    (receiver : admitSdkCreditLiquidation controller nftAt call authorize before args requested =
      .ok (receiverId, credit, payments, admitted))
    (planned : planLiquidationWithLiveMarkets controller call oracle env credit.borrower payments admitted true =
      .ok (plan, cache, offered, ready))
    (empty : (plan.seized : List _).isEmpty = true) :
    settleDecodedSdkCredit controller nftAt call oracle authorize env before args requested =
      .error (.boundary (.hostError 0 16)) := by
  have payment := (live_liquidation_empty_seizure_has_no_repayment planned empty).1
  simp [settleDecodedSdkCredit, receiver, planned, finalizeOrderedCreditAndCleanup, payment,
    Bind.bind, Except.bind, Except.mapError]

noncomputable def invokeDecodedSdkCredit (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (authorize : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (before : GuestLedger.State) (args : SdkLiquidationArgs) (requested : U64) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let ((receiverId, _), committed) ← settleDecodedSdkCredit controller nftAt call oracle authorize env before args requested
  let (wire, objects) ← (GuestObjects.encode committed.objects (.u64 receiverId.bv)).mapError .boundary
  return (wire, closePoolFrame { committed with objects })

noncomputable def invokeSdkLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (authorize : StellarAsset.Authorize) (env : ControllerRepayHost.Env)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let (args, mode) ← (decodeSdkLiquidationArgs before.objects wire).mapError .boundary
  match mode with
  | .transfer => invokeDecodedSdkTransfer controller nftAt call oracle authorize env before args
  | .credit id => invokeDecodedSdkCredit controller nftAt call oracle authorize env before args id

noncomputable def invokeSignedSdkLiquidation (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (call : PoolCall) (oracle : CreditOracleCall)
    (env : ControllerRepayHost.Env) :
    GuestLedger.State → List GuestObjects.Word → Except SupplyError (GuestObjects.Word × GuestLedger.State) :=
  invokeSdkLiquidation controller nftAt call oracle (ControllerSupplyHost.authorizeSdkClassic controller) env

theorem sdk_liquidation_error_restores_ledger {controller nftAt call oracle authorize env before wire error}
    (failed : invokeSdkLiquidation controller nftAt call oracle authorize env before wire = .error error) :
    Transaction.step (invokeSdkLiquidation controller nftAt call oracle authorize env) before wire =
      (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- An empty seizure returned by live planning rejects either SDK mode
before repayment and restores the entry ledger, including a provisional
receiver mint on the fresh Credit path. -/
theorem sdk_empty_seizure_restores_ledger
    {controller : GuestLedger.Context} {nftAt : BitVec 256 → Option GuestLedger.Context}
    {call : PoolCall} {oracle : CreditOracleCall} {authorize : StellarAsset.Authorize}
    {env : ControllerRepayHost.Env} {before : GuestLedger.State} {wire : List GuestObjects.Word}
    {args : SdkLiquidationArgs} {mode : SdkSeizeMode} {plan : Plan}
    (decoded : decodeSdkLiquidationArgs before.objects wire = .ok (args, mode))
    (empty : (plan.seized : List _).isEmpty = true)
    (planned :
      (mode = .transfer ∧ ∃ request borrower positionMode admitted cache offered ready,
          admitSdkTransferLiquidation controller nftAt call authorize before args =
            .ok (request, borrower, positionMode, admitted) ∧
          planLiquidationWithLiveMarkets controller call oracle env borrower request.payments admitted true =
            .ok (plan, cache, offered, ready)) ∨
      (∃ requested receiverId credit payments admitted cache offered ready,
          mode = .credit requested ∧
          admitSdkCreditLiquidation controller nftAt call authorize before args requested =
            .ok (receiverId, credit, payments, admitted) ∧
          planLiquidationWithLiveMarkets controller call oracle env credit.borrower payments admitted true =
            .ok (plan, cache, offered, ready))) :
    Transaction.step (invokeSdkLiquidation controller nftAt call oracle authorize env) before wire =
      (.error (.boundary (.hostError 0 16)), before) := by
  apply sdk_liquidation_error_restores_ledger
  rcases planned with ⟨rfl, _, _, positionMode, _, _, _, _, admitted, live⟩ |
    ⟨_, _, _, _, _, _, _, _, rfl, admitted, live⟩
  · have rejected := admitted_transfer_empty_seizure_rejected (nftAt := nftAt)
      (check := authorize) (mode := positionMode) live empty
    simp [invokeSdkLiquidation, decoded, invokeDecodedSdkTransfer, admitted, rejected,
      Bind.bind, Except.bind, Except.mapError]
  · have rejected := sdk_credit_empty_seizure_rejected admitted live empty
    simp [invokeSdkLiquidation, decoded, invokeDecodedSdkCredit, rejected,
      Bind.bind, Except.bind, Except.mapError]

theorem sdk_dispatch_runs_transfer
    {controller nftAt call oracle authorize env before wire args}
    (decoded : decodeSdkLiquidationArgs before.objects wire = .ok (args, .transfer)) :
    invokeSdkLiquidation controller nftAt call oracle authorize env before wire =
      invokeSdkTransferLiquidation controller nftAt call oracle authorize env before wire := by
  simp [invokeSdkLiquidation, invokeSdkTransferLiquidation, decodeTransferLiquidationArgs, decoded,
    Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]

/-- SDK Credit encodes the resolved receiver, including a freshly minted ID. -/
theorem sdk_credit_return_encodes_resolved_receiver
    {controller nftAt call oracle authorize env before wire args requested returned after}
    (decoded : decodeSdkLiquidationArgs before.objects wire = .ok (args, .credit requested))
    (ran : invokeSdkLiquidation controller nftAt call oracle authorize env before wire = .ok (returned, after)) :
    ∃ (id : U64) (credit : CreditAdmission) (payments : List ControllerSupplyHost.Payment)
      (admitted : GuestLedger.State) (result : CreditResult) (committed : GuestLedger.State)
      (objects : GuestObjects.Table),
      admitSdkCreditLiquidation controller nftAt call authorize before args requested =
        .ok (id, credit, payments, admitted) ∧
      settleDecodedSdkCredit controller nftAt call oracle authorize env before args requested =
        .ok ((id, result), committed) ∧
      GuestObjects.encode committed.objects (.u64 id.bv) = .ok (returned, objects) ∧
      after = closePoolFrame { committed with objects } := by
  have credited : invokeDecodedSdkCredit controller nftAt call oracle authorize env before args requested =
      .ok (returned, after) := by
    simpa [invokeSdkLiquidation, decoded, Bind.bind, Except.bind, Except.mapError] using ran
  unfold invokeDecodedSdkCredit at credited
  obtain ⟨⟨⟨id, result⟩, committed⟩, settled, credited⟩ := exceptSucceeded credited
  obtain ⟨⟨_, objects⟩, encoded, credited⟩ := exceptSucceeded credited
  cases credited
  obtain ⟨credit, payments, admitted, _, _, _, _, guarded, _, _⟩ :=
    settled_sdk_credit_returns_admitted_id settled
  exact ⟨id, credit, payments, admitted, result, committed, objects, guarded, settled,
    PoolSupplyHost.exceptUnmap encoded, rfl⟩

theorem sdk_credit_return_encoding_failure_restores_entry
    {controller nftAt call oracle authorize env before wire args requested id result committed error}
    (decoded : decodeSdkLiquidationArgs before.objects wire = .ok (args, .credit requested))
    (settled : settleDecodedSdkCredit controller nftAt call oracle authorize env before args requested =
      .ok ((id, result), committed))
    (failed : GuestObjects.encode committed.objects (.u64 id.bv) = .error error) :
    Transaction.step (invokeSdkLiquidation controller nftAt call oracle authorize env) before wire =
      (.error (.boundary error), before) := by
  apply sdk_liquidation_error_restores_ledger
  simp [invokeSdkLiquidation, invokeDecodedSdkCredit, decoded, settled, failed, Bind.bind, Except.bind, Except.mapError]

/-- The pinned SDK converts Address by testing its tag. Constructing the
typed Address keeps the object handle. Resolving it in the ledger model is
pure and can wait until both argument conversions have completed. -/
def checkCleanupCallerTag (wire : GuestObjects.Word) : Except SorobanLean.Wasm.Trap Unit :=
  if SorobanLean.Host.Value.rawTag wire = 77#8 then .ok ()
  else .error ControllerSupplyHost.sdkArgumentError

def decodeCleanupCaller (objects : GuestObjects.Table) (wire : GuestObjects.Word) :
    Except SorobanLean.Wasm.Trap StellarAsset.Address :=
  (GuestObjects.readAddress objects wire).bind StellarAsset.address

/-- The SDK's u64 conversion first checks the small tag, then the object
tag. A typed object reaches the Host import, whose failure propagates
before the SDK can enter the contract body. -/
def decodeCleanupIdWith (readU64 : GuestObjects.Word → Except SorobanLean.Wasm.Trap GuestObjects.Word)
    (wire : GuestObjects.Word) : Except SorobanLean.Wasm.Trap U64 :=
  if SorobanLean.Host.Value.rawTag wire = 6#8 then
    .ok ⟨(SorobanLean.Host.Value.body wire).setWidth 64⟩
  else if SorobanLean.Host.Value.rawTag wire = 64#8 then (readU64 wire).map (fun id => ⟨id⟩)
  else .error ControllerSupplyHost.sdkArgumentError

abbrev decodeCleanupId (objects : GuestObjects.Table) := decodeCleanupIdWith (GuestObjects.readU64 objects)

def invokeCleanupSdk
    (execute : GuestLedger.State → StellarAsset.Address → U64 →
      Except SorobanLean.Wasm.Trap (Unit × GuestLedger.State))
    (before : GuestLedger.State) (wire : GuestObjects.Word × GuestObjects.Word) :
    Except SorobanLean.Wasm.Trap (Unit × GuestLedger.State) := do
  checkCleanupCallerTag wire.1
  let id ← decodeCleanupId before.objects wire.2
  let caller ← decodeCleanupCaller before.objects wire.1
  execute before caller id

def invokeForceCleanupSdk
    (execute : GuestLedger.State → U64 →
      Except SorobanLean.Wasm.Trap (Unit × GuestLedger.State))
    (before : GuestLedger.State) (wire : GuestObjects.Word) :
    Except SorobanLean.Wasm.Trap (Unit × GuestLedger.State) := do
  let id ← decodeCleanupId before.objects wire
  execute before id

theorem cleanup_id_inline {readU64 wire} (tag : SorobanLean.Host.Value.rawTag wire = 6#8) :
    decodeCleanupIdWith readU64 wire =
      .ok ⟨(SorobanLean.Host.Value.body wire).setWidth 64⟩ := by
  simp [decodeCleanupIdWith, tag]

theorem cleanup_id_object {readU64 wire} (tag : SorobanLean.Host.Value.rawTag wire = 64#8) :
    decodeCleanupIdWith readU64 wire = (readU64 wire).map (fun id => ⟨id⟩) := by
  simp [decodeCleanupIdWith, tag]

theorem cleanup_id_wrong_tag {readU64 wire}
    (wrongSmall : SorobanLean.Host.Value.rawTag wire ≠ 6#8)
    (wrongObject : SorobanLean.Host.Value.rawTag wire ≠ 64#8) :
    decodeCleanupIdWith readU64 wire = .error ControllerSupplyHost.sdkArgumentError := by
  rw [decodeCleanupIdWith, ite_eq_right wrongSmall, ite_eq_right wrongObject]

/-- A non-Address caller never reaches the account conversion. This holds
even when the second word would require a Host object import. -/
theorem malformed_cleanup_caller_precedes_account {execute before callerWord accountWord}
    (badCaller : SorobanLean.Host.Value.rawTag callerWord ≠ 77#8) :
    Transaction.step (invokeCleanupSdk execute) before (callerWord, accountWord) =
      (.error (.hostError 1 6), before) := by
  apply Transaction.step_error
  simp [invokeCleanupSdk, checkCleanupCallerTag, ite_eq_right badCaller, ControllerSupplyHost.sdkArgumentError,
    Bind.bind, Except.bind]

theorem malformed_cleanup_account_precedes_authorization {execute before callerWord accountWord}
    (callerTag : SorobanLean.Host.Value.rawTag callerWord = 77#8)
    (wrongSmall : SorobanLean.Host.Value.rawTag accountWord ≠ 6#8)
    (wrongObject : SorobanLean.Host.Value.rawTag accountWord ≠ 64#8) :
    Transaction.step (invokeCleanupSdk execute) before (callerWord, accountWord) =
      (.error (.hostError 1 6), before) := by
  apply Transaction.step_error
  simp [invokeCleanupSdk, checkCleanupCallerTag, callerTag,
    cleanup_id_wrong_tag wrongSmall wrongObject, ControllerSupplyHost.sdkArgumentError,
    Bind.bind, Except.bind]

theorem malformed_force_cleanup_account_precedes_owner_lookup {execute before accountWord}
    (wrongSmall : SorobanLean.Host.Value.rawTag accountWord ≠ 6#8)
    (wrongObject : SorobanLean.Host.Value.rawTag accountWord ≠ 64#8) :
    Transaction.step (invokeForceCleanupSdk execute) before accountWord =
      (.error (.hostError 1 6), before) := by
  apply Transaction.step_error
  simp [invokeForceCleanupSdk, cleanup_id_wrong_tag wrongSmall wrongObject,
    ControllerSupplyHost.sdkArgumentError, Bind.bind, Except.bind]

end LendingVerification.ControllerLiquidationHost
