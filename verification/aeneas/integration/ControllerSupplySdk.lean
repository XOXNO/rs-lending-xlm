import ControllerSupplyCreation
import SupplyPriceAggregator

namespace LendingVerification.ControllerSupplySdk

open Aeneas.Std SorobanLean.Host ControllerSupplyHost
open SorobanLean.Wasm (Trap)

structure SupplyArgs where
  caller : StellarAsset.Address
  accountId : U64
  spoke : U32
  payments : List RuntimeVal

abbrev sdkArgumentError := ControllerSupplyHost.sdkArgumentError

/-- The SDK converts the four outer arguments before entering the Controller.
Converting a Vec checks its handle but leaves the element types lazy. -/
def decodeSupplyArgs (objects : GuestObjects.Table) :
    List GuestObjects.Word → Except Trap SupplyArgs
  | [caller, account, spoke, payments] => do
    let .ok callerValue := GuestInt256.decode objects caller | throw sdkArgumentError
    let .ok sender := StellarAsset.address callerValue | throw sdkArgumentError
    let .ok (.u64 accountId) := GuestInt256.decode objects account | throw sdkArgumentError
    let .ok (.u32 spokeId) := GuestInt256.decode objects spoke | throw sdkArgumentError
    let .ok elements := GuestObjects.readVector objects payments | throw sdkArgumentError
    return ⟨sender, ⟨accountId⟩, ⟨spokeId⟩, elements⟩
  | _ => .error GuestCall.invalidAction

def SupplyArgs.invocation (controller : GuestLedger.Context) (args : SupplyArgs) :
    Auth.Invocation RuntimeVal :=
  ⟨controller.contractId, "supply", [args.caller.value, .u64 args.accountId.bv,
    .u32 args.spoke.bv, .vector args.payments]⟩

abbrev paymentVal := ControllerSupplyHost.sdkPaymentVal

abbrev decodePayment := ControllerSupplyHost.decodeSdkPayment

theorem decode_canonical_payment {address addressId} (payment : Payment)
    (identity : addressId (address payment.1.asset) = some payment.1.asset) :
    decodePayment addressId (paymentVal address payment) = .ok payment :=
  decode_canonical_sdk_payment payment identity

private noncomputable def updatePaymentTotals (env : controller_aeneas.aeneas_soroban_shim.Env)
    (totals : List Payment) (payment : Payment) : Except Trap (List Payment) := do
  let (key, amount) := payment
  let .ok previous := (aeneas_soroban_shim.Map.get totals key).match | throw (.hostError 0 34)
  let next ← match (controller_aeneas.payment_legs.aggregate_payment_amount env previous amount).match with
    | .ok total => pure total
    | .vis (.fail .assertionFailure) _ => throw amountError
    | .vis (.fail .panic) _ => throw (.hostError 0 33)
    | _ => throw (.hostError 0 34)
  let .ok updated := (aeneas_soroban_shim.Map.set totals key next).match | throw (.hostError 0 34)
  return updated

/-- Run the extracted first-pass step on one SDK element. An error short
circuits before the decoder inspects the next vector element. -/
noncomputable def collectPayments (env : controller_aeneas.aeneas_soroban_shim.Env)
    (addressId : RuntimeVal → Option Nat) :
    List RuntimeVal → List Payment → List Payment → Except Trap (List Payment × List Payment)
  | [], totals, decoded => .ok (totals, decoded.reverse)
  | value :: rest, totals, decoded => do
    let payment ← decodePayment addressId value
    let updated ← updatePaymentTotals env totals payment
    collectPayments env addressId rest updated (payment :: decoded)

theorem collected_payments_come_from_sdk_vector {env addressId values totals prior after decoded}
    (scanned : collectPayments env addressId values totals prior = .ok (after, decoded)) :
    ∃ suffix, values.mapM (decodePayment addressId) = .ok suffix ∧ decoded = prior.reverse ++ suffix := by
  induction values generalizing totals prior after decoded with
  | nil =>
    simp [collectPayments] at scanned
    exact ⟨[], rfl, by simpa using scanned.2.symm⟩
  | cons value rest ih =>
    cases first : decodePayment addressId value with
    | error err => simp [collectPayments, first, Bind.bind, Except.bind] at scanned
    | ok payment =>
      cases updated : updatePaymentTotals env totals payment with
      | error err => simp [collectPayments, first, updated, Bind.bind, Except.bind] at scanned
      | ok next =>
        have loop : collectPayments env addressId rest next (payment :: prior) = .ok (after, decoded) := by
          simpa [collectPayments, first, updated, Bind.bind, Except.bind] using scanned
        obtain ⟨suffix, decodedTail, payments⟩ := ih loop
        exact ⟨payment :: suffix, by
          simp [List.mapM_cons, first, decodedTail, Bind.bind, Except.bind, Pure.pure, Except.pure],
          by simpa [List.reverse_cons, List.append_assoc] using payments⟩

theorem nonpositive_payment_precedes_later_decoding {env addressId value rest totals decoded key amount previous}
    (first : decodePayment addressId value = .ok (key, amount))
    (seen : aeneas_soroban_shim.Map.get totals key = .ok previous)
    (nonpositive : amount.val ≤ 0) :
    collectPayments env addressId (value :: rest) totals decoded = .error amountError := by
  have rejected := ControllerAeneas.Proofs.SupplyPayments.aggregate_amount_matches env previous amount
  rw [ite_eq_right (by omega)] at rejected
  simp [collectPayments, first, updatePaymentTotals, seen, rejected, Bind.bind, Except.bind]
  rfl

theorem payment_overflow_precedes_later_decoding {env addressId value rest totals decoded key amount previous}
    (first : decodePayment addressId value = .ok (key, amount))
    (seen : aeneas_soroban_shim.Map.get totals key = .ok previous)
    (positive : 0 < amount.val)
    (overflow : 2^127 ≤ (previous.getD 0#i128).val + amount.val) :
    collectPayments env addressId (value :: rest) totals decoded = .error (.hostError 0 33) := by
  have outside : ¬ IScalar.check_bounds .I128 ((previous.getD 0#i128).val + amount.val) := by
    simp only [IScalar.check_bounds_eq_inBounds, IScalar.inBounds, IScalarTy.numBits]
    omega
  have rejected := ControllerAeneas.Proofs.SupplyPayments.aggregate_amount_matches env previous amount
  rw [ite_eq_left positive] at rejected
  simp only [IScalar.tryMkOpt, dite_eq_right outside, Aeneas.Std.Result.ofOption] at rejected
  simp [collectPayments, first, updatePaymentTotals, seen, rejected, Bind.bind, Except.bind]
  rfl

noncomputable def aggregateSdkSupply (env : controller_aeneas.aeneas_soroban_shim.Env)
    (addressId : RuntimeVal → Option Nat) (args : SupplyArgs) :
    Except Trap (SupplyRequest × List Payment) := do
  if args.payments.isEmpty then throw (.hostError 0 16)
  let (_, decoded) ← collectPayments env addressId args.payments [] []
  -- Reuse the proved extraction for rendering the admitted batch. Metering
  -- the native passes is outside this value-level model.
  let rows ← aggregateSupply env decoded
  return (⟨args.caller, args.accountId, args.spoke, decoded⟩, rows)

theorem sdk_aggregation_uses_decoded_payments {env addressId args request rows}
    (accepted : aggregateSdkSupply env addressId args = .ok (request, rows)) :
    args.payments.mapM (decodePayment addressId) = .ok request.payments ∧
      aggregateSupply env request.payments = .ok rows := by
  by_cases empty : args.payments = []
  · simp [aggregateSdkSupply, empty, Bind.bind, Except.bind, throwThe, throw] at accepted
  · have notEmpty : args.payments.isEmpty = false := by simpa using empty
    cases scanned : collectPayments env addressId args.payments [] [] with
    | error err => simp [aggregateSdkSupply, notEmpty, scanned, Bind.bind, Except.bind] at accepted
    | ok pair =>
      obtain ⟨totals, decoded⟩ := pair
      obtain ⟨values, reads, identical⟩ := collected_payments_come_from_sdk_vector scanned
      cases aggregated : aggregateSupply env decoded with
      | error err => simp [aggregateSdkSupply, notEmpty, scanned, aggregated, Bind.bind, Except.bind] at accepted
      | ok batch =>
        simp [aggregateSdkSupply, notEmpty, scanned, aggregated, Bind.bind, Except.bind,
          Pure.pure, Except.pure] at accepted
        obtain ⟨rfl, rfl⟩ := accepted
        exact ⟨by simpa [identical] using reads, aggregated⟩

private theorem decoded_payment_address_round_trips {address : Nat → RuntimeVal} {addressId value payment}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (decoded : decodePayment addressId value = .ok payment) :
    addressId (address payment.1.asset) = some payment.1.asset := by
  unfold decodePayment decodeSdkPayment at decoded
  split at decoded
  · rename_i market amount
    split at decoded
    · rename_i _ key found
      cases decoded
      unfold PoolSupplyHost.decodeMarketKey at found
      split at found
      · rename_i assetField asset hubField hub
        split at found
        · cases observed : addressId asset with
          | none => simp [observed] at found
          | some id =>
            simp only [observed, Option.map_some, Option.some.injEq] at found
            cases found
            exact canonical asset id observed ▸ observed
        · contradiction
      · contradiction
    · contradiction
  · contradiction

/-- Every market that survives normalization was decoded from a real SDK
payment. A finite address codec suffices for the admitted batch. -/
theorem sdk_aggregation_market_address_round_trips {address : Nat → RuntimeVal} {env addressId args request rows}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (accepted : aggregateSdkSupply env addressId args = .ok (request, rows)) :
    ∀ market ∈ rows.map Prod.fst, addressId (address market.asset) = some market.asset := by
  obtain ⟨decoded, aggregated⟩ := sdk_aggregation_uses_decoded_payments accepted
  have paymentCodec {values : List RuntimeVal} {payments : List Payment}
      (read : values.mapM (decodePayment addressId) = .ok payments) :
      ∀ market ∈ payments.map Prod.fst, addressId (address market.asset) = some market.asset := by
    induction values generalizing payments with
    | nil =>
      cases read
      simp
    | cons value more ih =>
      rw [List.mapM_cons] at read
      obtain ⟨payment, first, read⟩ := PoolSupplyHost.exceptSucceeded read
      obtain ⟨tail, later, read⟩ := PoolSupplyHost.exceptSucceeded read
      cases read
      intro market member
      simp only [List.map_cons, List.mem_cons] at member
      rcases member with same | member
      · subst market
        exact decoded_payment_address_round_trips canonical first
      · exact ih later market member
  have exactRows := (aggregate_supply_success_exact aggregated).2.2.2
  have keys : rows.map Prod.fst = ControllerAeneas.Proofs.SupplyPayments.firstSeenMarkets request.payments := by
    have projected := congrArg (List.map (Prod.fst : controller_aeneas.types.HubAssetKey × Int → _)) exactRows
    simpa [List.map_map, Function.comp_def] using projected
  intro market member
  rw [keys] at member
  exact paymentCodec decoded market
    (ControllerAeneas.Proofs.SupplyPayments.first_seen_markets_subset request.payments member)

abbrev Resolve := SupplyRequest → List Payment → GuestLedger.State →
  Except Trap (ResolvedSupply × GuestLedger.State)

abbrev SupplyError := PoolSupplyHost.SupplyError

abbrev authorizeClassic := ControllerSupplyHost.authorizeSdkClassic

noncomputable def admitSdkSupply (ctx : GuestLedger.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (addressId : RuntimeVal → Option Nat)
    (authorize : StellarAsset.Authorize) (before : GuestLedger.State) (args : SupplyArgs) :
    Except Trap (SupplyRequest × List Payment × GuestLedger.State) := do
  if ← sessionFlag ctx before .instance "Paused" then throw (.hostError 0 1000)
  let authorized ← authorize (pushSupplyFrame before (args.invocation ctx)) args.caller
  if ← sessionFlag ctx authorized .temporary "FlashLoanOngoing" then throw (.hostError 0 400)
  let (request, rows) ← aggregateSdkSupply env addressId args
  return (request, rows, authorized)

/-- The successful SDK admission passes through the batch produced by
decoding and normalizing the original payment vector. -/
theorem sdk_admission_uses_aggregation {ctx env addressId authorize before args request rows after}
    (ran : admitSdkSupply ctx env addressId authorize before args = .ok (request, rows, after)) :
    aggregateSdkSupply env addressId args = .ok (request, rows) := by
  unfold admitSdkSupply at ran
  obtain ⟨paused, _, ran⟩ := PoolSupplyHost.exceptSucceeded ran
  cases paused
  · obtain ⟨_, _, ran⟩ := PoolSupplyHost.exceptSucceeded ran
    obtain ⟨ongoing, _, ran⟩ := PoolSupplyHost.exceptSucceeded ran
    cases ongoing
    · obtain ⟨⟨_, _⟩, aggregated, done⟩ := PoolSupplyHost.exceptSucceeded ran
      cases done
      exact aggregated
    · contradiction
  · contradiction

theorem sdk_supply_pause_read_error_precedes_authorization
    (read : sessionFlag ctx before .instance "Paused" = .error error) :
    admitSdkSupply ctx env addressId authorize before args = .error error := by
  simp [admitSdkSupply, read, Bind.bind, Except.bind]

theorem sdk_supply_flash_loan_read_error_precedes_payments
    (unpaused : sessionFlag ctx before .instance "Paused" = .ok false)
    (auth : authorize (pushSupplyFrame before (args.invocation ctx)) args.caller = .ok authorized)
    (read : sessionFlag ctx authorized .temporary "FlashLoanOngoing" = .error error) :
    admitSdkSupply ctx env addressId authorize before args = .error error := by
  simp [admitSdkSupply, unpaused, auth, read, Bind.bind, Except.bind]

/-- Start at Soroban argument words and return the SDK-encoded account ID.
The outer transaction restores all effects if admission, funding, writeback
or return encoding fails. -/
noncomputable def invokeSdkSupply (controller pool : GuestLedger.Context)
    (info : LedgerContext.Info) (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry) (authorize : StellarAsset.Authorize)
    (resolve : Resolve)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) :
    Except SupplyError (GuestObjects.Word × GuestLedger.State) := do
  let args ← (decodeSupplyArgs before.objects wire).mapError .boundary
  let (request, rows, admitted) ← (admitSdkSupply controller env addressId authorize before args).mapError .boundary
  let (id, committed) ← invokeSupplyAfterAdmission controller pool info address addressId env
    tokenAt authorize resolve admitted request rows
  let (returned, objects) ← (GuestObjects.encode committed.objects (.u64 id.bv)).mapError .boundary
  return (returned, popSignedFrame { committed with objects })

theorem sdk_supply_failure_restores_savepoint {controller pool info address addressId env tokenAt authorize resolve before wire error}
    (failed : invokeSdkSupply controller pool info address addressId env tokenAt authorize resolve before wire = .error error) :
    Transaction.step (invokeSdkSupply controller pool info address addressId env tokenAt authorize resolve)
      before wire = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

theorem sdk_supply_argument_error_precedes_authorization
    {controller pool info address addressId env tokenAt authorize resolve before wire error}
    (invalid : decodeSupplyArgs before.objects wire = .error error) :
    Transaction.step (invokeSdkSupply controller pool info address addressId env tokenAt authorize resolve)
      before wire = (.error (.boundary error), before) := by
  apply sdk_supply_failure_restores_savepoint
  simp [invokeSdkSupply, invalid, Except.mapError, Bind.bind, Except.bind]

theorem sdk_supply_authorization_precedes_element_decoding
    {ctx env addressId authorize before args error}
    (unpaused : sessionFlag ctx before .instance "Paused" = .ok false)
    (denied : authorize (pushSupplyFrame before (args.invocation ctx)) args.caller = .error error) :
    admitSdkSupply ctx env addressId authorize before args = .error error := by
  simp [admitSdkSupply, unpaused, denied, Bind.bind, Except.bind]

/-- An unsigned source-account authorization denial stops Supply before
the flash flag or payments are examined. Rollback restores the original
invocation grants, storage, TTLs and events. -/
theorem source_account_caller_rejected
    {controller pool info address addressId env tokenAt resolve before wire args caller}
    (decoded : decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : sessionFlag controller before .instance "Paused" = .ok false)
    (payer : args.caller = .account caller)
    (rejected : SourceAccountAuth.authorize
      (before.auth.pushFrame (args.invocation controller)) caller .current = .error .invalidAction) :
    Transaction.step
      (invokeSdkSupply controller pool info address addressId env tokenAt StellarAsset.authorize resolve)
      before wire = (.error (.boundary (.hostError 9 6)), before) := by
  have denied : StellarAsset.authorize (pushSupplyFrame before (args.invocation controller))
      args.caller = .error (.hostError 9 6) := by
    simp [payer, StellarAsset.authorize, PoolSupplyHost.pushAuthFrame, rejected, GuestAuth.authTrap,
      Except.mapError, Bind.bind, Except.bind]
  apply sdk_supply_failure_restores_savepoint
  simp [invokeSdkSupply, decoded, sdk_supply_authorization_precedes_element_decoding
    (env := env) (addressId := addressId) unpaused denied, Except.mapError, Bind.bind, Except.bind]

/-- With an admitted unsigned source grant and no active flash loan, the
empty decoded vector fails before account resolution and releases the grant
consumption with the rest of the transaction state. -/
theorem source_account_empty_payments_roll_back
    {controller pool info address addressId env tokenAt resolve before wire args authorized}
    (decoded : decodeSupplyArgs before.objects wire = .ok args)
    (unpaused : sessionFlag controller before .instance "Paused" = .ok false)
    (payer : args.caller = .account before.auth.source)
    (accepted : StellarAsset.authorize (pushSupplyFrame before (args.invocation controller))
      (.account before.auth.source) = .ok authorized)
    (noFlash : sessionFlag controller authorized .temporary "FlashLoanOngoing" = .ok false)
    (empty : args.payments = []) :
    Transaction.step
      (invokeSdkSupply controller pool info address addressId env tokenAt StellarAsset.authorize resolve)
      before wire = (.error (.boundary (.hostError 0 16)), before) := by
  apply sdk_supply_failure_restores_savepoint
  simp [invokeSdkSupply, decoded, admitSdkSupply, unpaused, payer, accepted, noFlash,
    aggregateSdkSupply, empty, Except.mapError, Bind.bind, Except.bind, throwThe, throw]
  rfl

theorem sdk_supply_rejected_after_authorization_restores_nonce
    {controller pool info address addressId env tokenAt authorize resolve before wire args request rows admitted error}
    (decoded : decodeSupplyArgs before.objects wire = .ok args)
    (accepted : admitSdkSupply controller env addressId authorize before args = .ok (request, rows, admitted))
    (later : invokeSupplyAfterAdmission controller pool info address addressId env
      tokenAt authorize resolve admitted request rows = .error error) :
    Transaction.step (invokeSdkSupply controller pool info address addressId env tokenAt authorize resolve)
      before wire = (.error error, before) := by
  apply sdk_supply_failure_restores_savepoint
  simp [invokeSdkSupply, decoded, accepted, later, Except.mapError, Bind.bind, Except.bind]

theorem sdk_supply_success_returns_encoded_account
    {controller pool info address addressId env tokenAt authorize resolve before wire args request rows admitted
      account committed returned objects}
    (decoded : decodeSupplyArgs before.objects wire = .ok args)
    (accepted : admitSdkSupply controller env addressId authorize before args = .ok (request, rows, admitted))
    (executed : invokeSupplyAfterAdmission controller pool info address addressId env
      tokenAt authorize resolve admitted request rows = .ok (account, committed))
    (encoded : GuestObjects.encode committed.objects (.u64 account.bv) = .ok (returned, objects)) :
    Transaction.step (invokeSdkSupply controller pool info address addressId env tokenAt authorize resolve)
      before wire = (.ok returned, popSignedFrame { committed with objects }) := by
  apply Transaction.step_ok
  simp [invokeSdkSupply, decoded, accepted, executed, encoded, Except.mapError, Bind.bind, Except.bind,
    Pure.pure, Except.pure]

/-- The SDK encodes small account IDs inline. A larger ID needs one
object slot, so a full table produces the resource-limit trap. -/
theorem supply_return_encoding_exhausted_iff (table : GuestObjects.Table) (id : U64) (error : Trap) :
    GuestObjects.encode table (.u64 id.bv) = .error error ↔
      SorobanLean.Host.GuestU64.smallMaxExclusive ≤ id.val ∧ 2^31 ≤ table.size ∧
        error = .resourceLimit := by
  unfold GuestObjects.encode GuestObjects.alloc
  dsimp only
  by_cases inline : id.bv.toNat < SorobanLean.Host.GuestU64.smallMaxExclusive
  · rw [ite_eq_left inline]
    exact ⟨fun equal => by contradiction, fun limits => (Nat.not_le_of_lt inline limits.1).elim⟩
  by_cases room : table.size < 2^31
  · rw [ite_eq_right inline, ite_eq_left room]
    exact ⟨fun equal => by contradiction, fun limits => (Nat.not_le_of_lt room limits.2.1).elim⟩
  · rw [ite_eq_right inline, ite_eq_right room]
    exact ⟨fun equal => ⟨Nat.le_of_not_gt inline, Nat.le_of_not_gt room, (Except.error.inj equal).symm⟩,
      fun limits => by rw [limits.2.2]⟩

/-- Every NFT-backed account ID uses the inline Soroban U64 representation. -/
theorem encode_nft_account_inline (table : GuestObjects.Table) (account : U64)
    (fits : account.val < 2 ^ 32) :
    GuestObjects.encode table (.u64 account.bv) = .ok (GuestU64.encodeInline account.bv, table) := by
  have inline : account.bv.toNat < GuestU64.smallMaxExclusive := by
    change account.val < 2 ^ 56
    omega
  simp only [GuestObjects.encode, ite_eq_left inline]

theorem sdk_supply_return_encoding_failure_restores_entry
    {controller pool info address addressId env tokenAt authorize resolve before wire args request rows admitted
      account committed}
    (decoded : decodeSupplyArgs before.objects wire = .ok args)
    (accepted : admitSdkSupply controller env addressId authorize before args = .ok (request, rows, admitted))
    (executed : invokeSupplyAfterAdmission controller pool info address addressId env
      tokenAt authorize resolve admitted request rows = .ok (account, committed))
    (large : SorobanLean.Host.GuestU64.smallMaxExclusive ≤ account.val)
    (full : 2^31 ≤ committed.objects.size) :
    Transaction.step (invokeSdkSupply controller pool info address addressId env tokenAt authorize resolve)
      before wire = (.error (.boundary .resourceLimit), before) := by
  apply sdk_supply_failure_restores_savepoint
  have failed := (supply_return_encoding_exhausted_iff committed.objects account .resourceLimit).mpr
    ⟨large, full, rfl⟩
  simp [invokeSdkSupply, decoded, accepted, executed, failed, Except.mapError, Bind.bind, Except.bind]

noncomputable def invokeLinkedSdkSupply (controller pool : GuestLedger.Context)
    (info : LedgerContext.Info) (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : TokenRegistry) (authorize : StellarAsset.Authorize)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (oracleAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State)) :=
  invokeSdkSupply controller pool info address addressId env tokenAt authorize
    (ControllerSupplyCreation.resolveSupplyWithCreation controller pool info address addressId nftAt
      (SupplyPriceAggregator.linkReflectorPrices info oracleAt call))

theorem linked_supply_return_is_inline
    {controller pool info address addressId env tokenAt authorize nftAt oracleAt call admitted request rows id committed}
    (executed : invokeSupplyAfterAdmission controller pool info address addressId env tokenAt authorize
      (ControllerSupplyCreation.resolveSupplyWithCreation controller pool info address addressId nftAt
        (SupplyPriceAggregator.linkReflectorPrices info oracleAt call)) admitted request rows = .ok (id, committed)) :
    id.val < 2 ^ 32 ∧ GuestObjects.encode committed.objects (.u64 id.bv) =
      .ok (GuestU64.encodeInline id.bv, committed.objects) := by
  unfold invokeSupplyAfterAdmission at executed
  obtain ⟨⟨plan, _⟩, resolved, executed⟩ := PoolSupplyHost.exceptSucceeded executed
  obtain ⟨_, _, executed⟩ := PoolSupplyHost.exceptSucceeded executed
  obtain ⟨⟨_, _⟩, written, executed⟩ := PoolSupplyHost.exceptSucceeded executed
  unfold invokeControllerSupply at written
  obtain ⟨⟨_, _⟩, _, written⟩ := PoolSupplyHost.exceptSucceeded written
  cases written
  cases executed
  have fits := ControllerSupplyCreation.resolved_supply_account_id_fits_nft (PoolSupplyHost.exceptUnmap resolved)
  exact ⟨fits, encode_nft_account_inline _ _ fits⟩

theorem linked_supply_failure_restores_savepoint
    {controller pool info address addressId env tokenAt authorize nftAt oracleAt call before wire error}
    (failed : invokeLinkedSdkSupply controller pool info address addressId env tokenAt authorize
      nftAt oracleAt call before wire = .error error) :
    Transaction.step
      (invokeLinkedSdkSupply controller pool info address addressId env tokenAt authorize nftAt oracleAt call)
      before wire = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- Once SDK decoding and admission reach the account's market checks,
the exact error rolls back the transaction, including a staged NFT mint. -/
theorem linked_supply_market_rejection_restores_entry
    {controller pool info address addressId env tokenAt authorize nftAt oracleAt call before wire
      args request rows admitted account reached error}
    (decoded : decodeSupplyArgs before.objects wire = .ok args)
    (accepted : admitSdkSupply controller env addressId authorize before args = .ok (request, rows, admitted))
    (resolved :
      (request.accountId ≠ 0#u64 ∧
        admitExistingSupplyAccount controller nftAt address admitted request rows = .ok (account, reached)) ∨
      (request.accountId = 0#u64 ∧ ∃ accountId,
        ControllerSupplyCreation.createAccount controller nftAt request admitted = .ok (accountId, account, reached)))
    (denied : ControllerSupplyMarkets.validateSupplyMarkets controller address
      (ControllerSupplyMarkets.poolIsolationDecimals controller pool address addressId)
      (SupplyPriceAggregator.linkReflectorPrices info oracleAt call) account rows reached = .error error) :
    Transaction.step
      (invokeLinkedSdkSupply controller pool info address addressId env tokenAt authorize nftAt oracleAt call)
      before wire = (.error (.boundary error), before) := by
  apply linked_supply_failure_restores_savepoint
  have failed := ControllerSupplyCreation.resolved_supply_market_rejection (info := info) resolved denied
  simp [invokeLinkedSdkSupply, invokeSdkSupply, decoded, accepted, invokeSupplyAfterAdmission,
    failed, Bind.bind, Except.bind, Except.mapError]

/-- The SDK transaction restores the entry state when Controller writeback
rejects the exact mutation vector from a successful staged Pool call. The
boundary returns the Controller error unchanged. -/
theorem linked_supply_writeback_failure_restores_entry
    {controller pool info address addressId env tokenAt authorize nftAt oracleAt call before wire
      args request rows admitted plan ready entries funded poolWire poolObjects returned outputObjects
      poolEffects error}
    {mutations : List PoolSupplyHost.Mutation}
    (decoded : decodeSupplyArgs before.objects wire = .ok args)
    (accepted : admitSdkSupply controller env addressId authorize before args = .ok (request, rows, admitted))
    (resolved : ControllerSupplyCreation.resolveSupplyWithCreation controller pool info address addressId nftAt
      (SupplyPriceAggregator.linkReflectorPrices info oracleAt call) request rows admitted = .ok (plan, ready))
    (configured : checkConfiguredPool controller pool (GuestLedger.commitStorageFrame ready.store) = .ok ())
    (funding : fundSacBatch address tokenAt authorize request.caller pool.contractId plan.writeback.positions
      (supplyDeposits rows) ready = .ok (entries, funded))
    (encoded : GuestInt256.encode funded.objects (.vector (entries.map (PoolSupplyHost.entryVal address))) =
      .ok (poolWire, poolObjects))
    (poolRan : PoolSupplyHost.invokeLazyOnLedger pool info address addressId
      ⟨funded.auth.pushFrame ⟨pool.contractId, "supply", [.vector (entries.map (PoolSupplyHost.entryVal address))]⟩,
        poolObjects⟩ funded poolWire = .ok ((returned, outputObjects), poolEffects))
    (returnedBatch : GuestInt256.decode outputObjects returned =
      .ok (.vector (mutations.map PoolSupplyHost.mutationVal)))
    (rejected : finalizeSupply controller address addressId env (GuestLedger.commitStorageFrame ready.store)
      plan.writeback plan.loadRiskMarkets
      { poolEffects with auth := (funded.auth.pushFrame
        ⟨pool.contractId, "supply", [.vector (entries.map (PoolSupplyHost.entryVal address))]⟩).popFrame }
      entries (.vector (mutations.map PoolSupplyHost.mutationVal)) = .error error) :
    Transaction.step
      (invokeLinkedSdkSupply controller pool info address addressId env tokenAt authorize nftAt oracleAt call)
      before wire = (.error (.boundary error), before) := by
  apply linked_supply_failure_restores_savepoint
  have reached := funded_supply_reaches_finalizer
    (finish := finalizeSupply controller address addressId env (GuestLedger.commitStorageFrame ready.store)
      plan.writeback plan.loadRiskMarkets) funding encoded poolRan returnedBatch
  simp only [rejected, Except.mapError, Except.map] at reached
  simp [invokeLinkedSdkSupply, invokeSdkSupply, decoded, accepted, invokeSupplyAfterAdmission,
    resolved, configured, invokeControllerSupply, reached, Bind.bind, Except.bind, Except.mapError]

private theorem bindSucceeded {act : Except ε α} {next : α → Except ε β} {value : β}
    (ran : act >>= next = .ok value) :
    ∃ observed, act = .ok observed ∧ next observed = .ok value := by
  cases act with
  | error error => cases ran
  | ok observed => exact ⟨observed, rfl, ran⟩

private theorem mappedSucceeded {act : Except ε α} {map : ε → δ} {value : α}
    (ran : act.mapError map = .ok value) : act = .ok value := by
  cases act with
  | error error => cases ran
  | ok observed => cases ran; rfl

theorem authorize_classic_preserves_storage (ctx : GuestLedger.Context) :
    PoolSupplyHost.AuthorizationPreservesStorage (authorizeClassic ctx) :=
  ControllerSupplyHost.authorize_sdk_classic_preserves_storage ctx

theorem sdk_admission_preserves_store {controller env addressId authorize before args request rows after}
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (ran : admitSdkSupply controller env addressId authorize before args = .ok (request, rows, after)) :
    after.store = before.store := by
  unfold admitSdkSupply at ran
  obtain ⟨paused, _, ran⟩ := bindSucceeded ran
  cases paused
  · obtain ⟨authorized, auth, ran⟩ := bindSucceeded ran
    obtain ⟨ongoing, _, ran⟩ := bindSucceeded ran
    cases ongoing
    · obtain ⟨⟨_, _⟩, _, done⟩ := bindSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
      rw [← done.2.2]
      have preserved := authFrame _ _ _ auth
      exact preserved
    · contradiction
  · contradiction

theorem sdk_admission_preserves_pool_rows {controller pool env address addressId authorize before args request rows after}
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (ran : admitSdkSupply controller env addressId authorize before args = .ok (request, rows, after)) :
    PoolSupplyHost.PoolRowsPreserved pool address before after := by
  apply PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues
  intro slot _ _
  rw [sdk_admission_preserves_store authFrame ran]

/-- The next successful SDK admission preserves the storage used to resolve
the same account after Supply. Its decoded portfolio comes from writeback. -/
theorem sdk_supply_existing_resolution_follows_writeback
    {ctx controller pool info address addressId env admitted writeback loadMarkets initial entries
      mutations final typed nftAt call args request rows beforeNext plan after currentOwner authorize}
    (sameController : controller.storage.currentContract = ctx.storage.currentContract)
    (existing : request.accountId ≠ 0#u64)
    (sameAccount : request.accountId = writeback.accountId)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (decoded : decodeLoadedControllerAccount addressId (supplyWritebackAccount writeback) = .ok typed)
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries mutations final)
    (loader : RiskLoaderPreservesSlot
      (ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)) loadMarkets)
    (debtAtEntry : Storage.valueAt (GuestLedger.commitStorageFrame initial.store)
      (ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)) = positionMapValue writeback.debts)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (nextAdmission : admitSdkSupply controller env addressId authorize final args = .ok (request, rows, beforeNext))
    (nextResolution : ControllerSupplyCreation.resolveSupplyWithCreation controller pool info address addressId
      nftAt call request rows beforeNext = .ok (plan, after))
    (ownerRead : addressId plan.writeback.owner.value = some currentOwner) :
    ∃ portfolio, decodeLoadedControllerAccount addressId (supplyWritebackAccount plan.writeback) =
      .ok { typed with owner := currentOwner, spoke_id := plan.writeback.spoke, supply_positions := portfolio } :=
  ControllerSupplyCreation.supply_writeback_feeds_existing_resolution sameController existing sameAccount
    roundTrip decoded effects loader debtAtEntry (sdk_admission_preserves_store authFrame nextAdmission)
    nextResolution ownerRead

abbrev MarketParamsCovered (pool : GuestLedger.Context) (address : Nat → RuntimeVal)
    (tracked : PoolSupplyHost.Key → Prop) (before : GuestLedger.State) : Prop :=
  PoolSupplyHost.MarketParamsCovered pool.storage address tracked (GuestLedger.commitStorageFrame before.store)

private theorem supply_writes_preserve_params
    {ctx info address addressId premise store values legs after}
    (trace : PoolSupplyHost.SupplyLedgerWrites ctx info address addressId premise store values legs after) :
    (∀ value ∈ values, ∀ entry, PoolSupplyHost.decodeEntry addressId value = some entry →
      ∃ params, PoolSupplyHost.readPoolData ctx.storage store
        (PoolSupplyHost.paramsKey address entry.action.hub_asset) = .ok params) ∧
    (∀ key, PoolSupplyHost.readPoolData ctx.storage after (PoolSupplyHost.paramsKey address key) =
      PoolSupplyHost.readPoolData ctx.storage store (PoolSupplyHost.paramsKey address key)) := by
  induction trace with
  | nil => exact ⟨by simp, fun _ => rfl⟩
  | @cons store value values legs after entry staged sync renewed decoded loaded written accounting tail ih =>
    have paramsFrame (market : PoolSupplyHost.Key) :
        PoolSupplyHost.readPoolData ctx.storage staged.store (PoolSupplyHost.paramsKey address market) =
          PoolSupplyHost.readPoolData ctx.storage store (PoolSupplyHost.paramsKey address market) :=
      PoolSupplyHost.market_state_write_preserves_params loaded written market
    refine ⟨?_, fun key => (ih.2 key).trans (paramsFrame key)⟩
    intro input member target targetDecoded
    rcases List.mem_cons.mp member with rfl | inTail
    · have same := Option.some.inj (decoded.symm.trans targetDecoded)
      subst target
      exact PoolSupplyHost.load_sync_data_reads_params loaded
    · obtain ⟨params, read⟩ := ih.1 input inTail target targetDecoded
      exact ⟨params, (paramsFrame _).symm.trans read⟩

private theorem supply_instance_renewal_preserves_pool_rows {ctx address before after view}
    (renewed : PoolSupplyHost.renewPoolSupplyInstance ctx before = .ok after) :
    PoolSupplyHost.PoolRowsPreserved view address before after := by
  exact PoolSupplyHost.PoolRowsPreserved.ofOrdinaryValues fun _ _ ordinary =>
    PoolSupplyHost.supply_instance_renewal_preserves_ordinary_values renewed ordinary

set_option maxHeartbeats 600000 in
/-- A successful public Supply links the decoded and authorized request to
the resolved account, the exact token receipts, the sequential Pool
writes, and Controller writeback using the Pool's returned mutations. -/
theorem linked_supply_commits_measured_accounting
    {controller pool info address addressId env tokenAt authorize nftAt oracleAt call before wire returned final}
    (succeeded : invokeLinkedSdkSupply controller pool info address addressId env tokenAt authorize
      nftAt oracleAt call before wire = .ok (returned, final)) :
    ∃ args request rows admitted plan ready entries funded renewed legs poolStore
      batchWire batchObjects qualified written objects,
      let batch := RuntimeVal.vector (entries.map (PoolSupplyHost.entryVal address))
      let child := funded.auth.pushFrame ⟨pool.contractId, "supply", [batch]⟩
      let admittedStore := GuestLedger.commitStorageFrame ready.store
      let afterPool := { PoolSupplyHost.publishSupplyBatch pool address renewed legs poolStore with auth := child.popFrame }
      let mutations := legs.map Prod.fst
      decodeSupplyArgs before.objects wire = .ok args ∧
      admitSdkSupply controller env addressId authorize before args = .ok (request, rows, admitted) ∧
      ControllerSupplyCreation.resolveSupplyWithCreation controller pool info address addressId nftAt
        (SupplyPriceAggregator.linkReflectorPrices info oracleAt call) request rows admitted = .ok (plan, ready) ∧
      checkConfiguredPool controller pool admittedStore = .ok () ∧
      MeasuredSupplyBatch address tokenAt authorize request.caller pool.contractId
        plan.writeback.positions ready (supplyDeposits rows) entries funded ∧
      GuestInt256.encode funded.objects batch = .ok (batchWire, batchObjects) ∧
      PoolSupplyHost.authorizeOwner pool.storage (GuestLedger.commitStorageFrame funded.store)
        ⟨child, batchObjects⟩ = .ok qualified ∧
      PoolSupplyHost.renewPoolSupplyInstance pool funded = .ok renewed ∧
      PoolSupplyHost.scanLedgerEntries pool info address addressId []
        (GuestLedger.commitStorageFrame renewed.store) (entries.map (PoolSupplyHost.entryVal address)) =
        .ok (legs, poolStore) ∧
      (∃ steps : List (PoolSupplyHost.Key × pool_aeneas.market_cache.Cache),
        steps.length = legs.length ∧
        ∀ (schedule : Budget.Schedule) (meter : Budget.Meter),
          PoolSupplyHost.runSupplyHostTrace pool address schedule
            ⟨⟨GuestLedger.commitStorageFrame renewed.store, renewed.events⟩, renewed.contractTtl⟩ meter
            (PoolSupplyHost.supplyEffectTrace address steps (legs.map Prod.snd)) =
            (.ok ⟨⟨GuestLedger.commitStorageFrame afterPool.store, afterPool.events⟩,
              afterPool.contractTtl⟩, meter)) ∧
      (let values := entries.map (PoolSupplyHost.entryVal address)
       let initial := GuestLedger.commitStorageFrame renewed.store
       ∀ (tracked : PoolSupplyHost.Key → Prop),
        PoolSupplyHost.AuthorizationPreservesStorage authorize →
        pool.storage.currentContract ≠ controller.storage.currentContract →
        (∀ id nft, nftAt id = some nft → pool.storage.currentContract ≠ nft.storage.currentContract) →
        PoolSupplyHost.LinkedCallPreservesPoolRows pool.storage address call →
        ((∀ value ∈ values, ∀ entry, PoolSupplyHost.decodeEntry addressId value = some entry →
          tracked entry.action.hub_asset) ∨ MarketParamsCovered pool address tracked before) →
        (∀ key, tracked key →
          PoolSupplyHost.StoredSupplyInvariant pool.storage info.timestamp address addressId
            (GuestLedger.commitStorageFrame before.store) key) →
        PoolSupplyHost.SupplyLedgerWrites pool info address addressId (fun _ _ => True)
          initial values legs poolStore ∧
        (∀ key, tracked key →
          PoolSupplyHost.StoredSupplyInvariant pool.storage info.timestamp address addressId poolStore key ∧
          PoolSupplyHost.StoredSupplyInvariant pool.storage info.timestamp address addressId
            (GuestLedger.commitStorageFrame final.store) key) ∧
        ((∀ entry ∈ entries, addressId (address entry.action.hub_asset.asset) =
          some entry.action.hub_asset.asset) →
          (entries.map (fun entry => (positionKey address entry.action.hub_asset).value)).Nodup ∧
          SupplyWritesPoolMints controller address addressId env admittedStore
            plan.writeback plan.loadRiskMarkets
            afterPool
            entries legs final) ∧
        (MarketParamsCovered pool address tracked before → MarketParamsCovered pool address tracked final) ∧
        PoolSupplyHost.PoolRowsPreserved pool.storage address afterPool final ∧
        PoolSupplyHost.MarketParamsUnchanged pool.storage address
          (GuestLedger.commitStorageFrame before.store) (GuestLedger.commitStorageFrame final.store)) ∧
      (legs.map (fun leg => leg.2.hub_asset)).Nodup ∧
      finalizeSupply controller address addressId env admittedStore
        plan.writeback plan.loadRiskMarkets
        afterPool
        entries (.vector (mutations.map PoolSupplyHost.mutationVal)) = .ok written ∧
      GuestObjects.encode written.objects (.u64 plan.writeback.accountId.bv) = .ok (returned, objects) ∧
      final = popSignedFrame { written with objects, auth := written.auth.popFrame } ∧
      SupplyWritebackEffects controller address addressId env admittedStore
        plan.writeback plan.loadRiskMarkets
        afterPool
        entries mutations final := by
  unfold invokeLinkedSdkSupply at succeeded
  unfold invokeSdkSupply at succeeded
  obtain ⟨args, decoded, succeeded⟩ := bindSucceeded succeeded
  obtain ⟨⟨request, rows, admitted⟩, accepted, succeeded⟩ := bindSucceeded succeeded
  obtain ⟨⟨id, committed⟩, invoked, succeeded⟩ := bindSucceeded succeeded
  obtain ⟨⟨encoded, objects⟩, returnWire, finalState⟩ := bindSucceeded succeeded
  unfold invokeSupplyAfterAdmission at invoked
  obtain ⟨⟨plan, ready⟩, resolved, invoked⟩ := bindSucceeded invoked
  obtain ⟨configured, configuredOk, invoked⟩ := bindSucceeded invoked
  cases configured
  obtain ⟨⟨account, written⟩, controllerRan, committedState⟩ := bindSucceeded invoked
  unfold invokeControllerSupply at controllerRan
  obtain ⟨⟨result, state⟩, fundedRan, writtenState⟩ := bindSucceeded controllerRan
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at writtenState committedState finalState
  obtain ⟨rfl, rfl⟩ := committedState
  obtain ⟨rfl, rfl⟩ := writtenState
  obtain ⟨rfl, rfl⟩ := finalState
  unfold invokeFundedSupply at fundedRan
  obtain ⟨⟨entries, funded⟩, funding, fundedRan⟩ := bindSucceeded fundedRan
  obtain ⟨⟨batchWire, batchObjects⟩, encodedBatch, fundedRan⟩ := bindSucceeded fundedRan
  obtain ⟨⟨⟨returnedBatch, poolObjects⟩, poolEffects⟩, poolRan, fundedRan⟩ := bindSucceeded fundedRan
  obtain ⟨mutations, decodedBatch, fundedRan⟩ := bindSucceeded fundedRan
  obtain ⟨finished, finalized, finishedState⟩ := bindSucceeded fundedRan
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at finishedState
  obtain ⟨rfl, rfl⟩ := finishedState
  unfold PoolSupplyHost.invokeLazyOnLedger at poolRan
  obtain ⟨values, readBatch, poolRan⟩ := bindSucceeded poolRan
  obtain ⟨qualified, owner, poolRan⟩ := bindSucceeded poolRan
  obtain ⟨renewed, renewal, poolRan⟩ := bindSucceeded poolRan
  obtain ⟨⟨legs, poolStore⟩, scanned, poolRan⟩ := bindSucceeded poolRan
  obtain ⟨⟨returnedWord, returnedTable⟩, encodedReturn, published⟩ := bindSucceeded poolRan
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at published
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := published
  have batchDecoded := PoolSupplyHost.encoded_vector_decodes funded.objects batchObjects _ batchWire
    (mappedSucceeded encodedBatch)
  have exactInputs : values = entries.map (PoolSupplyHost.entryVal address) := by
    have read := mappedSucceeded readBatch
    simpa [PoolSupplyHost.readBatchArgument, batchDecoded, Bind.bind, Except.bind,
      Pure.pure, Except.pure] using read.symm
  subst values
  have exactOutputs := PoolSupplyHost.encoded_return_decodes _ _ _ _ (mappedSucceeded encodedReturn)
  rw [exactOutputs] at decodedBatch
  simp only [Except.mapError, Except.ok.injEq] at decodedBatch
  subst mutations
  obtain ⟨writes, distinctSnapshots, _⟩ := PoolSupplyHost.scanned_supply_ledger_writes_and_distinct_markets scanned
  have receipts := funded_batch_measures_receipts (mappedSucceeded funding)
  have ordered := ControllerSupplyCreation.supply_resolution_starts_with_ordered_positions
    (mappedSucceeded resolved)
  have effects := finalized_supply_has_writeback_effects (final := finished)
    ordered (measured_supply_reads_old_positions receipts) (mappedSucceeded finalized)
  obtain ⟨steps, traceLength, replay⟩ := PoolSupplyHost.supply_scan_effect_trace scanned
  exact ⟨args, request, rows, admitted, plan, ready, entries, funded, renewed, legs, poolStore,
    batchWire, batchObjects, qualified, finished, objects,
    mappedSucceeded decoded, mappedSucceeded accepted, mappedSucceeded resolved, mappedSucceeded configuredOk,
    receipts, mappedSucceeded encodedBatch, mappedSucceeded owner,
    renewal, scanned, ⟨steps, traceLength, fun schedule meter => by
      simpa only [PoolSupplyHost.publishSupplyBatch, PoolSupplyHost.publishMarketSnapshots,
        GuestLedger.commit_untouched_storage, List.isEmpty_map, List.map_map, Function.comp_def] using
        replay renewed.events renewed.contractTtl schedule meter⟩,
    (fun tracked authFrame controllerSeparate nftSeparate linked coverage healthy => by
      have admissionFrame := sdk_admission_preserves_pool_rows (pool := pool.storage) (address := address)
        authFrame (mappedSucceeded accepted)
      obtain ⟨resolutionFrame, loader⟩ := ControllerSupplyCreation.supply_resolution_preserves_pool_rows
        controllerSeparate nftSeparate (SupplyPriceAggregator.linked_prices_preserve_pool_rows linked)
        (mappedSucceeded resolved)
      have fundingFrame := measured_supply_preserves_pool_rows (ctx := pool.storage) receipts authFrame
      have frame := (admissionFrame.trans (resolutionFrame.trans fundingFrame)).trans
        (supply_instance_renewal_preserves_pool_rows renewal)
      obtain ⟨targets, paramsFrame⟩ := supply_writes_preserve_params writes
      have covers : ∀ value ∈ entries.map (PoolSupplyHost.entryVal address), ∀ entry,
          PoolSupplyHost.decodeEntry addressId value = some entry → tracked entry.action.hub_asset := by
        rcases coverage with decodedCoverage | paramsCoverage
        · exact decodedCoverage
        · intro value member entry decoded
          obtain ⟨params, read⟩ := targets value member entry decoded
          exact paramsCoverage _ _ ((frame entry.action.hub_asset).1.symm.trans read)
      obtain ⟨written, checked⟩ := PoolSupplyHost.supply_ledger_writes_preserve_invariants tracked writes covers fun key included =>
        frame.invariant (healthy key included)
      have finalization := finalized_supply_preserves_pool_rows controllerSeparate loader (mappedSucceeded finalized)
      have retained : PoolSupplyHost.MarketParamsUnchanged pool.storage address
          (GuestLedger.commitStorageFrame before.store) (GuestLedger.commitStorageFrame finished.store) := by
        intro key
        rw [(finalization key).1]
        simpa only [PoolSupplyHost.publishSupplyBatch, PoolSupplyHost.publishMarketSnapshots,
          GuestLedger.commit_untouched_storage] using (paramsFrame key).trans (frame key).1
      refine ⟨written, ?_, ?_, ?_, finalization, retained⟩
      · intro key included
        refine ⟨checked key included, finalization.invariant ?_⟩
        simpa only [PoolSupplyHost.publishSupplyBatch, PoolSupplyHost.publishMarketSnapshots,
          GuestLedger.commit_untouched_storage] using checked key included
      · intro codec
        obtain ⟨reportedKeys, accounted⟩ := PoolSupplyHost.supply_writes_account_for_batch written codec
        have inputKeys := distinctSnapshots
        rw [reportedKeys] at inputKeys
        have distinct := supply_position_keys_distinct inputKeys codec
        exact ⟨distinct, supply_writeback_credits_pool_mints effects distinct accounted⟩
      · intro covered key params read
        exact covered key params ((retained key).symm.trans read)),
    distinctSnapshots, mappedSucceeded finalized,
    mappedSucceeded returnWire, rfl, effects⟩

/-- The accounting invariant for a chosen set of initialized markets. -/
def TrackedMarketInvariant (pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (tracked : PoolSupplyHost.Key → Prop) (state : GuestLedger.State) : Prop :=
  ∀ key, tracked key → PoolSupplyHost.StoredSupplyInvariant pool.storage info.timestamp address addressId
    (GuestLedger.commitStorageFrame state.store) key

/-- Coverage checks the SDK admission output, before token funding. -/
def SupplyMarketsCovered (controller : GuestLedger.Context)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (addressId : RuntimeVal → Option Nat)
    (authorize : StellarAsset.Authorize) (tracked : PoolSupplyHost.Key → Prop)
    (before : GuestLedger.State) (wire : List GuestObjects.Word) : Prop :=
  ∀ args request rows admitted,
    decodeSupplyArgs before.objects wire = .ok args →
    admitSdkSupply controller env addressId authorize before args = .ok (request, rows, admitted) →
    ∀ payment ∈ rows, tracked ⟨payment.1.hub_id, payment.1.asset⟩

theorem linked_supply_preserves_tracked_markets
    {controller pool info address addressId env tokenAt authorize nftAt oracleAt call before wire returned final}
    {tracked : PoolSupplyHost.Key → Prop}
    (ran : invokeLinkedSdkSupply controller pool info address addressId env tokenAt authorize
      nftAt oracleAt call before wire = .ok (returned, final))
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (controllerSeparate : pool.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft → pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows pool.storage address call)
    (roundTrip : ∀ key, tracked key → addressId (address key.asset) = some key.asset)
    (covered : SupplyMarketsCovered controller env addressId authorize tracked before wire)
    (initial : TrackedMarketInvariant pool info address addressId tracked before) :
    TrackedMarketInvariant pool info address addressId tracked final := by
  obtain ⟨args, request, rows, admitted, _, _, entries, _, _, _, _, _, _, _, _, _,
    decoded, admittedOk, _, _, funding, _, _, _, _, _, accounting, _⟩ :=
    linked_supply_commits_measured_accounting ran
  have deposits : ∀ deposit ∈ supplyDeposits rows, tracked deposit.market := by
    intro deposit member
    obtain ⟨payment, present, rfl⟩ := List.mem_map.mp member
    exact covered args request rows admitted decoded admittedOk payment present
  have funded := measured_supply_covers_markets funding tracked deposits
  have poolCovered : ∀ value ∈ entries.map (PoolSupplyHost.entryVal address), ∀ entry,
      PoolSupplyHost.decodeEntry addressId value = some entry → tracked entry.action.hub_asset := by
    intro value member entry decoded
    obtain ⟨fundedEntry, present, rfl⟩ := List.mem_map.mp member
    have included := funded fundedEntry present
    rw [PoolSupplyHost.decode_canonical_entry address addressId fundedEntry (roundTrip _ included)] at decoded
    cases decoded
    exact included
  have preserved := (accounting tracked authFrame controllerSeparate nftSeparate linked (.inl poolCovered) initial).2.1
  exact fun key included => (preserved key included).2

theorem linked_supply_preserves_tracked_markets_from_params
    {controller pool info address addressId env tokenAt authorize nftAt oracleAt call before wire returned final}
    {tracked : PoolSupplyHost.Key → Prop}
    (ran : invokeLinkedSdkSupply controller pool info address addressId env tokenAt authorize
      nftAt oracleAt call before wire = .ok (returned, final))
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage authorize)
    (controllerSeparate : pool.storage.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft → pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows pool.storage address call)
    (covered : MarketParamsCovered pool address tracked before)
    (initial : TrackedMarketInvariant pool info address addressId tracked before) :
    TrackedMarketInvariant pool info address addressId tracked final ∧
      MarketParamsCovered pool address tracked final ∧
      PoolSupplyHost.MarketParamsUnchanged pool.storage address
        (GuestLedger.commitStorageFrame before.store) (GuestLedger.commitStorageFrame final.store) := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _,
    accounting, _⟩ := linked_supply_commits_measured_accounting ran
  have preserved := accounting tracked authFrame controllerSeparate nftSeparate linked (.inr covered) initial
  exact ⟨fun key included => (preserved.2.1 key included).2, preserved.2.2.2.1 covered, preserved.2.2.2.2.2⟩

/-- The modeled entries that establish or preserve market accounting. -/
inductive MarketCall where
  | create (auth : GuestAuth.State) (hub : U32) (parameters : RuntimeVal)
  | supply (wire : List GuestObjects.Word)
  | borrow (auth : GuestAuth.State) (receiver : StellarAsset.Address) (wire : GuestObjects.Word)
  | repay (auth : GuestAuth.State) (payer : StellarAsset.Address) (wire : GuestObjects.Word)
  | withdraw (auth : GuestAuth.State) (receiver : StellarAsset.Address) (liquidation : Bool)
      (wire : GuestObjects.Word)
  | seize (auth : GuestAuth.State) (wire : GuestObjects.Word)
  | updateIndexes (auth : GuestAuth.State) (argument : RuntimeVal)
  | updateParams (auth : GuestAuth.State) (market : PoolSupplyHost.Key)
      (model : pool_aeneas.types.pool.InterestRateModel)

inductive MarketCallResult where
  | completed
  | supplied (account : GuestObjects.Word)
  | borrowed (encoded : GuestObjects.Word × GuestObjects.Table)
  | repaid (encoded : GuestObjects.Word × GuestObjects.Table)
  | withdrawn (encoded : GuestObjects.Word × GuestObjects.Table)

/-- Deployment and address configuration shared by the modeled calls. -/
structure MarketHistoryContext where
  controller : GuestLedger.Context
  pool : GuestLedger.Context
  info : LedgerContext.Info
  address : Nat → RuntimeVal
  addressId : RuntimeVal → Option Nat
  env : controller_aeneas.aeneas_soroban_shim.Env
  tokenAt : TokenRegistry
  authorize : StellarAsset.Authorize
  nftAt : BitVec 256 → Option GuestLedger.Context
  oracleAt : BitVec 256 → Option GuestLedger.Context
  call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State)

structure MarketHistoryState where
  ledger : GuestLedger.State
  initialized : PoolSupplyHost.Key → Prop

/-- Only a committed creation adds a market to the initialized set. -/
noncomputable def invokeMarketCall (ctx : MarketHistoryContext) (before : MarketHistoryState) :
    MarketCall → Except SupplyError (MarketCallResult × MarketHistoryState)
  | .create auth hub parameters => do
    let (_, ledger) ← PoolSupplyHost.createMarketOnLedger ctx.pool ctx.info ctx.address ctx.addressId auth
      before.ledger hub parameters
    let some row := PoolSupplyHost.decodeParams ctx.addressId parameters | throw (.boundary .typeMismatch)
    return (.completed, ⟨ledger, fun key => key = ⟨hub, row.asset_id⟩ ∨ before.initialized key⟩)
  | .supply wire => do
    let (account, ledger) ← invokeLinkedSdkSupply ctx.controller ctx.pool ctx.info ctx.address ctx.addressId ctx.env
      ctx.tokenAt ctx.authorize ctx.nftAt ctx.oracleAt ctx.call before.ledger wire
    return (.supplied account, { before with ledger })
  | .borrow auth receiver wire => do
    let (encoded, ledger) ← PoolSupplyHost.invokeBorrowOnLedger ctx.pool ctx.info ctx.address ctx.addressId
      ctx.tokenAt receiver auth before.ledger wire
    return (.borrowed encoded, { before with ledger })
  | .repay auth payer wire => do
    let (encoded, ledger) ← PoolSupplyHost.invokeRepayOnLedger ctx.pool ctx.info ctx.address ctx.addressId
      ctx.tokenAt payer auth before.ledger wire
    return (.repaid encoded, { before with ledger })
  | .withdraw auth receiver liquidation wire => do
    let (encoded, ledger) ← PoolSupplyHost.invokeWithdrawOnLedger ctx.pool ctx.info ctx.address ctx.addressId
      ctx.tokenAt receiver liquidation auth before.ledger wire
    return (.withdrawn encoded, { before with ledger })
  | .seize auth wire => do
    let (_, ledger) ← PoolSupplyHost.invokeSeizuresOnLedger ctx.pool ctx.info ctx.address ctx.addressId
      auth before.ledger wire
    return (.completed, { before with ledger })
  | .updateIndexes auth argument => do
    let (_, ledger) ← PoolSupplyHost.updateIndexesOnLedger ctx.pool ctx.info ctx.address ctx.addressId
      auth before.ledger argument
    return (.completed, { before with ledger })
  | .updateParams auth market model => do
    let (_, ledger) ← PoolSupplyHost.updateParamsOnLedger ctx.pool ctx.info ctx.address ctx.addressId
      auth before.ledger market model
    return (.completed, { before with ledger })

def MarketHistoryInvariant (ctx : MarketHistoryContext) (state : MarketHistoryState) : Prop :=
  TrackedMarketInvariant ctx.pool ctx.info ctx.address ctx.addressId state.initialized state.ledger

private theorem successful_seizure_scan_decodes_arguments
    {ctx info address addressId before values snapshots after}
    (ran : PoolSupplyHost.scanSeizures ctx info address addressId before values = .ok (snapshots, after)) :
    ∃ args, values.mapM (PoolSupplyHost.decodeSeizure addressId) = some args := by
  induction values generalizing before snapshots after with
  | nil => exact ⟨[], rfl⟩
  | cons value more ih =>
    rw [PoolSupplyHost.scanSeizures] at ran
    split at ran
    · rename_i key side shares decoded
      obtain ⟨_, _, ran⟩ := bindSucceeded ran
      obtain ⟨⟨_, _⟩, scanned, _⟩ := bindSucceeded ran
      obtain ⟨args, tail⟩ := ih scanned
      exact ⟨(key, side, shares) :: args, by simp [List.mapM_cons, decoded, tail]⟩
    · contradiction

private def MarketHistoryAccountingInView (ctx : MarketHistoryContext)
    (view : GuestLedger.StorageContext) (state : MarketHistoryState) : Prop :=
  let store := GuestLedger.commitStorageFrame state.ledger.store
  (∀ key, state.initialized key → PoolSupplyHost.StoredSupplyInvariant view ctx.info.timestamp
    ctx.address ctx.addressId store key) ∧ PoolSupplyHost.MarketParamsCovered view ctx.address state.initialized store

def MarketHistoryDecimalsPreserved (ctx : MarketHistoryContext) (view : GuestLedger.StorageContext)
    (before after : MarketHistoryState) : Prop :=
  ∀ key, before.initialized key → after.initialized key ∧
    PoolSupplyHost.storedMarketDecimals view ctx.address ctx.addressId
      (GuestLedger.commitStorageFrame after.ledger.store) key =
    PoolSupplyHost.storedMarketDecimals view ctx.address ctx.addressId
      (GuestLedger.commitStorageFrame before.ledger.store) key

private theorem market_creation_enrolls_accounting
    {ctx : MarketHistoryContext} {before after auth hub parameters returned view}
    (projection : PoolSupplyHost.MarketAccountingProjection ctx.pool.storage view)
    (initial : ∀ key, before.initialized key → PoolSupplyHost.StoredSupplyInvariant view ctx.info.timestamp
      ctx.address ctx.addressId (GuestLedger.commitStorageFrame before.ledger.store) key)
    (ran : invokeMarketCall ctx before (.create auth hub parameters) = .ok (returned, after)) :
    (∀ key, after.initialized key → PoolSupplyHost.StoredSupplyInvariant view ctx.info.timestamp
      ctx.address ctx.addressId (GuestLedger.commitStorageFrame after.ledger.store) key) ∧
      ((∀ asset, ctx.addressId (ctx.address asset) = some asset) →
        PoolSupplyHost.MarketParamsCovered view ctx.address before.initialized
          (GuestLedger.commitStorageFrame before.ledger.store) →
        PoolSupplyHost.MarketParamsCovered view ctx.address after.initialized
          (GuestLedger.commitStorageFrame after.ledger.store)) ∧
      MarketHistoryDecimalsPreserved ctx view before after := by
  simp only [invokeMarketCall] at ran
  obtain ⟨⟨⟨⟩, _⟩, created, ran⟩ := bindSucceeded ran
  obtain ⟨row, _, decoded, _, _, initialized, noLoss, paramsFrame, _, decimals⟩ :=
    PoolSupplyHost.market_creation_establishes_supply_invariant projection created
  simp only [decoded, Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨_, rfl⟩ := ran
  refine ⟨?_, ?_, fun key member => ⟨Or.inr member, decimals key (initial key member)⟩⟩
  · intro key enrolled
    rcases enrolled with rfl | prior
    · exact initialized
    · exact noLoss key (initial key prior)
  · intro roundTrip coverage key params read
    by_cases newMarket : key = ⟨hub, row.asset_id⟩
    · exact Or.inl newMarket
    · have distinct := fun same => newMarket (PoolSupplyHost.params_key_injective roundTrip same)
      exact Or.inr (coverage key params ((paramsFrame key distinct).symm.trans read))

private theorem market_call_preserves_accounting_in_view
    {ctx : MarketHistoryContext} {before after request returned view}
    (projection : PoolSupplyHost.MarketAccountingProjection ctx.pool.storage view)
    (supply : ∀ wire returned final, invokeLinkedSdkSupply ctx.controller ctx.pool ctx.info ctx.address
        ctx.addressId ctx.env ctx.tokenAt ctx.authorize ctx.nftAt ctx.oracleAt ctx.call before.ledger wire =
          .ok (returned, final) →
        MarketHistoryAccountingInView ctx view { before with ledger := final } ∧
        PoolSupplyHost.MarketParamsUnchanged view ctx.address
          (GuestLedger.commitStorageFrame before.ledger.store) (GuestLedger.commitStorageFrame final.store))
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (initial : MarketHistoryAccountingInView ctx view before)
    (ran : invokeMarketCall ctx before request = .ok (returned, after)) :
    MarketHistoryAccountingInView ctx view after ∧ MarketHistoryDecimalsPreserved ctx view before after := by
  obtain ⟨healthy, readable⟩ := initial
  have kept (state : GuestLedger.State)
      (frame : PoolSupplyHost.MarketParamsUnchanged view ctx.address
        (GuestLedger.commitStorageFrame before.ledger.store) (GuestLedger.commitStorageFrame state.store)) :
      MarketHistoryDecimalsPreserved ctx view before { before with ledger := state } :=
    fun key member => ⟨member, frame.decimals key⟩
  cases request with
  | create auth hub parameters =>
    obtain ⟨accounting, coverage, decimals⟩ := market_creation_enrolls_accounting projection healthy ran
    exact ⟨⟨accounting, coverage roundTrip readable⟩, decimals⟩
  | supply wire =>
    simp only [invokeMarketCall] at ran
    obtain ⟨⟨account, ledger⟩, accepted, ran⟩ := bindSucceeded ran
    cases ran
    obtain ⟨accounting, retained⟩ := supply wire account ledger accepted
    exact ⟨accounting, kept ledger retained⟩
  | borrow auth receiver wire =>
    simp only [invokeMarketCall] at ran
    obtain ⟨⟨encoded, ledger⟩, accepted, ran⟩ := bindSucceeded ran
    cases ran
    obtain ⟨preserved, params, retained⟩ := PoolSupplyHost.borrow_preserves_supply_invariants
      projection before.initialized accepted readable healthy
    exact ⟨⟨preserved, params⟩, kept ledger retained⟩
  | repay auth payer wire =>
    simp only [invokeMarketCall] at ran
    obtain ⟨⟨encoded, ledger⟩, accepted, ran⟩ := bindSucceeded ran
    cases ran
    obtain ⟨preserved, params, retained⟩ :=
      PoolSupplyHost.repay_preserves_supply_invariants projection before.initialized accepted (.inr readable) healthy
    exact ⟨⟨preserved, params readable⟩, kept ledger retained⟩
  | withdraw auth receiver liquidation wire =>
    simp only [invokeMarketCall] at ran
    obtain ⟨⟨encoded, ledger⟩, accepted, ran⟩ := bindSucceeded ran
    cases ran
    obtain ⟨preserved, params, retained⟩ := PoolSupplyHost.withdraw_preserves_market_invariants
      projection before.initialized accepted readable healthy
    exact ⟨⟨preserved, params⟩, kept ledger retained⟩
  | seize auth wire =>
    simp only [invokeMarketCall] at ran
    obtain ⟨⟨⟨⟩, ledger⟩, accepted, ran⟩ := bindSucceeded ran
    cases ran
    obtain ⟨_, _, _, snapshots, committed, _, _, renewed, scanned, rfl⟩ :=
      PoolSupplyHost.seizures_authorize_and_publish_snapshots accepted
    obtain ⟨args, arguments⟩ := successful_seizure_scan_decodes_arguments scanned
    have ready := PoolSupplyHost.instance_renewal_preserves_params_in_view projection renewed readable
    obtain ⟨_, preserved, params, retained⟩ := PoolSupplyHost.scan_seizures_matches_accounting projection before.initialized
      scanned arguments (.inr ready)
      (fun key member => PoolSupplyHost.instance_renewal_preserves_market_in_view projection renewed
        (healthy key member))
    have viewUnchanged : PoolSupplyHost.MarketParamsUnchanged view ctx.address
        (GuestLedger.commitStorageFrame before.ledger.store)
        (GuestLedger.commitStorageFrame (PoolSupplyHost.publishMarketSnapshots ctx.pool ctx.address
          committed snapshots (GuestLedger.commitStorageFrame committed.store)).store) := by
      intro key
      simpa only [PoolSupplyHost.publishMarketSnapshots, GuestLedger.commit_untouched_storage] using
        (retained key).trans (PoolSupplyHost.instance_renewal_keeps_market_params projection renewed key)
    exact ⟨by simpa only [MarketHistoryAccountingInView, PoolSupplyHost.publishMarketSnapshots,
      GuestLedger.commit_untouched_storage] using And.intro preserved (params ready), kept _ viewUnchanged⟩
  | updateIndexes auth argument =>
    simp only [invokeMarketCall] at ran
    obtain ⟨⟨⟨⟩, ledger⟩, accepted, ran⟩ := bindSucceeded ran
    cases ran
    obtain ⟨preserved, params, retained⟩ := PoolSupplyHost.update_indexes_preserves_supply_invariant projection
      before.initialized accepted readable healthy
    exact ⟨⟨preserved, params⟩, kept ledger retained⟩
  | updateParams auth market model =>
    simp only [invokeMarketCall] at ran
    obtain ⟨⟨⟨⟩, ledger⟩, accepted, ran⟩ := bindSucceeded ran
    cases ran
    obtain ⟨preserved, params, _, _, _, _, _, _, _, _, _, _, _, _, _, decimals⟩ :=
      PoolSupplyHost.update_params_preserves_supply_invariant projection
      before.initialized accepted readable (fun _ row _ => roundTrip row.asset_id) healthy
    exact ⟨⟨preserved, params⟩, fun key member => ⟨member, decimals key⟩⟩

/-- Each modeled entry preserves accounting for all initialized markets.
Successful market reads establish membership in the initialized set. -/
theorem market_call_preserves_accounting
    {ctx : MarketHistoryContext} {before after request returned}
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage ctx.authorize)
    (controllerSeparate : ctx.pool.storage.currentContract ≠ ctx.controller.storage.currentContract)
    (nftSeparate : ∀ id nft, ctx.nftAt id = some nft →
      ctx.pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows ctx.pool.storage ctx.address ctx.call)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (initial : MarketHistoryInvariant ctx before ∧
      MarketParamsCovered ctx.pool ctx.address before.initialized before.ledger)
    (ran : invokeMarketCall ctx before request = .ok (returned, after)) :
    MarketHistoryInvariant ctx after ∧
      MarketParamsCovered ctx.pool ctx.address after.initialized after.ledger :=
  (market_call_preserves_accounting_in_view .execution
    (fun _ _ _ supply => by
      obtain ⟨healthy, readable, retained⟩ := linked_supply_preserves_tracked_markets_from_params
        supply authFrame controllerSeparate nftSeparate linked initial.2 initial.1
      exact ⟨⟨healthy, readable⟩, retained⟩) roundTrip initial ran).1

theorem market_history_preserves_accounting
    {ctx : MarketHistoryContext} {before : MarketHistoryState} {requests : List MarketCall}
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage ctx.authorize)
    (controllerSeparate : ctx.pool.storage.currentContract ≠ ctx.controller.storage.currentContract)
    (nftSeparate : ∀ id nft, ctx.nftAt id = some nft →
      ctx.pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows ctx.pool.storage ctx.address ctx.call)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (initial : MarketHistoryInvariant ctx before ∧
      MarketParamsCovered ctx.pool ctx.address before.initialized before.ledger) :
    let final := (Transaction.run (invokeMarketCall ctx) before requests).2
    MarketHistoryInvariant ctx final ∧ MarketParamsCovered ctx.pool ctx.address final.initialized final.ledger :=
  Transaction.run_preserves (invokeMarketCall ctx)
    (fun state => MarketHistoryInvariant ctx state ∧
      MarketParamsCovered ctx.pool ctx.address state.initialized state.ledger)
    (fun _ _ _ _ healthy ran =>
      market_call_preserves_accounting authFrame controllerSeparate nftSeparate linked roundTrip healthy ran)
    before initial requests

theorem rejected_market_call_restores_history
    {ctx : MarketHistoryContext} {before : MarketHistoryState} {request error}
    (failed : invokeMarketCall ctx before request = .error error) :
    Transaction.step (invokeMarketCall ctx) before request = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

/-- The accounting witness can be reused at another checked ledger timestamp.
The subsequent call still checks its own storage access and TTL effects. -/
theorem market_history_at_checked_timestamp {ctx : MarketHistoryContext} {state : MarketHistoryState} {info : LedgerContext.Info} {now}
    (initial : MarketHistoryInvariant ctx state)
    (clock : time.now_ms (PoolSupplyHost.ledgerEnv ctx.pool.storage
      (GuestLedger.commitStorageFrame state.ledger.store) info.timestamp ctx.address ctx.addressId) = .ok now) :
    MarketHistoryInvariant { ctx with info } state :=
  fun key present => PoolSupplyHost.stored_supply_invariant_at_checked_clock (initial key present) clock

/-- Ledger contexts can change their time, TTL limits, and write permissions
while exposing the same persistent market rows to the extracted reads. -/
structure MarketHistoryReadView (first next : MarketHistoryContext) : Prop where
  address : next.address = first.address
  addressId : next.addressId = first.addressId
  reads : ∀ store key, PoolSupplyHost.readPoolData next.pool.storage store key =
    PoolSupplyHost.readPoolData first.pool.storage store key

theorem market_history_read_view_of_access {first next : MarketHistoryContext}
    (address : next.address = first.address) (addressId : next.addressId = first.addressId)
    (pool : next.pool.storage.currentContract = first.pool.storage.currentContract)
    (footprint : ∀ key,
      Storage.enforce next.pool.storage (next.pool.storage.slot .persistent key) .readOnly =
      Storage.enforce first.pool.storage (first.pool.storage.slot .persistent key) .readOnly) :
    MarketHistoryReadView first next :=
  ⟨address, addressId, fun _ key => PoolSupplyHost.read_pool_data_same_access pool (footprint key)⟩

private theorem MarketHistoryReadView.refl (ctx : MarketHistoryContext) : MarketHistoryReadView ctx ctx :=
  ⟨rfl, rfl, fun _ _ => rfl⟩

private theorem MarketHistoryReadView.between {base first next : MarketHistoryContext}
    (previous : MarketHistoryReadView base first) (upcoming : MarketHistoryReadView base next) :
    MarketHistoryReadView first next :=
  ⟨upcoming.address.trans previous.address.symm, upcoming.addressId.trans previous.addressId.symm,
    fun store key => (upcoming.reads store key).trans (previous.reads store key).symm⟩

theorem market_history_rebase {first next : MarketHistoryContext} {state : MarketHistoryState}
    (view : MarketHistoryReadView first next)
    (clockFits : UScalar.inBounds .U64 (next.info.timestamp.toNat * 1000))
    (initial : MarketHistoryInvariant first state ∧
      MarketParamsCovered first.pool first.address state.initialized state.ledger) :
    MarketHistoryInvariant next state ∧
      MarketParamsCovered next.pool next.address state.initialized state.ledger := by
  let store := GuestLedger.commitStorageFrame state.ledger.store
  let env := PoolSupplyHost.ledgerEnv next.pool.storage store next.info.timestamp next.address next.addressId
  obtain ⟨now, clock⟩ := PoolSupplyHost.supply_clock_representable env clockFits
  refine ⟨?_, ?_⟩
  · intro key member
    have nextClock : time.now_ms (PoolSupplyHost.ledgerEnv next.pool.storage store next.info.timestamp
        first.address first.addressId) = .ok now := by
      simpa only [env, view.address, view.addressId] using clock
    change PoolSupplyHost.StoredSupplyInvariant next.pool.storage next.info.timestamp
      next.address next.addressId store key
    rw [view.address, view.addressId]
    exact PoolSupplyHost.stored_supply_invariant_rebase (initial.1 key member)
      (view.reads store _) (view.reads store _) nextClock
  · intro key params read
    apply initial.2 key params
    rw [view.address, view.reads] at read
    exact read

/-- The context is supplied anew for each invocation, even if a rejected
transaction rolls back all of its ledger effects. -/
noncomputable def runMarketLedgerHistory (ctx : MarketHistoryContext) (before : MarketHistoryState)
    (calls : List (MarketHistoryContext × MarketCall)) : MarketHistoryContext × MarketHistoryState :=
  calls.foldl (fun state (next, call) => (next, (Transaction.step (invokeMarketCall next) state.2 call).2))
    (ctx, before)

structure MarketHistoryLedger (base next : MarketHistoryContext) : Prop where
  view : MarketHistoryReadView base next
  clock : UScalar.inBounds .U64 (next.info.timestamp.toNat * 1000)
  authorization : PoolSupplyHost.AuthorizationPreservesStorage next.authorize
  controllerSeparate : next.pool.storage.currentContract ≠ next.controller.storage.currentContract
  nftSeparate : ∀ id nft, next.nftAt id = some nft → next.pool.storage.currentContract ≠ nft.storage.currentContract
  linked : PoolSupplyHost.LinkedCallPreservesPoolRows next.pool.storage next.address next.call

theorem market_history_preserves_accounting_across_ledgers
    {base ctx : MarketHistoryContext} {before : MarketHistoryState}
    (calls : List (MarketHistoryContext × MarketCall))
    (view : MarketHistoryReadView base ctx)
    (roundTrip : ∀ asset, base.addressId (base.address asset) = some asset)
    (ledgers : ∀ call ∈ calls, MarketHistoryLedger base call.1)
    (initial : MarketHistoryInvariant ctx before ∧
      MarketParamsCovered ctx.pool ctx.address before.initialized before.ledger) :
    let (finalCtx, final) := runMarketLedgerHistory ctx before calls
    MarketHistoryReadView base finalCtx ∧ MarketHistoryInvariant finalCtx final ∧
      MarketParamsCovered finalCtx.pool finalCtx.address final.initialized final.ledger := by
  induction calls generalizing ctx before with
  | nil => exact ⟨view, initial⟩
  | cons head rest ih =>
    obtain ⟨next, request⟩ := head
    have ledger := ledgers (next, request) (by simp)
    change MarketHistoryLedger base next at ledger
    have nextInitial := market_history_rebase (view.between ledger.view) ledger.clock initial
    have tail := fun call member => ledgers call (List.mem_cons_of_mem _ member)
    have preserved : MarketHistoryInvariant next (Transaction.step (invokeMarketCall next) before request).2 ∧
        MarketParamsCovered next.pool next.address (Transaction.step (invokeMarketCall next) before request).2.initialized
          (Transaction.step (invokeMarketCall next) before request).2.ledger := by
      cases ran : invokeMarketCall next before request with
      | error error =>
        rw [Transaction.step_error _ _ _ _ ran]
        exact nextInitial
      | ok outcome =>
        obtain ⟨value, final⟩ := outcome
        rw [Transaction.step_ok _ _ _ _ _ ran]
        have nextCodec : ∀ asset, next.addressId (next.address asset) = some asset := by
          rw [ledger.view.address, ledger.view.addressId]
          exact roundTrip
        exact market_call_preserves_accounting ledger.authorization ledger.controllerSeparate
          ledger.nftSeparate ledger.linked nextCodec nextInitial ran
    exact ih ledger.view tail preserved

/-- The modeled Pool begins with no readable Params rows. Successful market
creation enrolls markets for every subsequent modeled call. -/
theorem initialized_market_history_preserves_accounting
    {ctx : MarketHistoryContext} {ledger : GuestLedger.State} {requests : List MarketCall}
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage ctx.authorize)
    (controllerSeparate : ctx.pool.storage.currentContract ≠ ctx.controller.storage.currentContract)
    (nftSeparate : ∀ id nft, ctx.nftAt id = some nft →
      ctx.pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows ctx.pool.storage ctx.address ctx.call)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (empty : ∀ key params, PoolSupplyHost.readPoolData ctx.pool.storage
      (GuestLedger.commitStorageFrame ledger.store) (PoolSupplyHost.paramsKey ctx.address key) ≠ .ok params) :
    let final := (Transaction.run (invokeMarketCall ctx) ⟨ledger, fun _ => False⟩ requests).2
    MarketHistoryInvariant ctx final ∧ MarketParamsCovered ctx.pool ctx.address final.initialized final.ledger :=
  market_history_preserves_accounting authFrame controllerSeparate nftSeparate linked roundTrip
    ⟨fun _ impossible => impossible.elim, fun key params read => empty key params read⟩

abbrev SupplyBatch := List PoolSupplyHost.Entry × List (PoolSupplyHost.Mutation × PoolSupplyHost.Snapshot)

/-- The successful SDK outcome connects the caller's authorized request and
resolved NFT account to the actual receipt, mint, and writeback batch. -/
def PublicSupplyBatchSettlement (ctx : MarketHistoryContext) (before : GuestLedger.State)
    (wire : List GuestObjects.Word) (returned : GuestObjects.Word) (final : GuestLedger.State)
    (batch : SupplyBatch) : Prop :=
  let (entries, legs) := batch
  ∃ args request rows admitted plan ready funded renewed poolStore batchWire batchObjects qualified,
    let store := GuestLedger.commitStorageFrame ready.store
    let values := entries.map (PoolSupplyHost.entryVal ctx.address)
    let child := funded.auth.pushFrame ⟨ctx.pool.contractId, "supply", [.vector values]⟩
    let poolAfter := { PoolSupplyHost.publishSupplyBatch ctx.pool ctx.address renewed legs poolStore with
      auth := child.popFrame }
    decodeSupplyArgs before.objects wire = .ok args ∧
    admitSdkSupply ctx.controller ctx.env ctx.addressId ctx.authorize before args =
      .ok (request, rows, admitted) ∧
    ControllerSupplyCreation.resolveSupplyWithCreation ctx.controller ctx.pool ctx.info ctx.address
      ctx.addressId ctx.nftAt (SupplyPriceAggregator.linkReflectorPrices ctx.info ctx.oracleAt ctx.call)
      request rows admitted = .ok (plan, ready) ∧
    ControllerSupplyCreation.SupplyAccountAuthority ctx.controller ctx.nftAt ctx.address
      admitted request rows plan.writeback ∧
    checkConfiguredPool ctx.controller ctx.pool store = .ok () ∧
    MeasuredSupplyBatch ctx.address ctx.tokenAt ctx.authorize request.caller ctx.pool.contractId
      plan.writeback.positions ready (supplyDeposits rows) entries funded ∧
    GuestInt256.encode funded.objects (.vector values) = .ok (batchWire, batchObjects) ∧
    PoolSupplyHost.authorizeOwner ctx.pool.storage (GuestLedger.commitStorageFrame funded.store)
      ⟨child, batchObjects⟩ = .ok qualified ∧
    PoolSupplyHost.renewPoolSupplyInstance ctx.pool funded = .ok renewed ∧
    PoolSupplyHost.SupplyLedgerWrites ctx.pool ctx.info ctx.address ctx.addressId (fun _ _ => True)
      (GuestLedger.commitStorageFrame renewed.store) values legs poolStore ∧
    List.Forall₂ (fun entry leg => ∃ minted, PoolSupplyHost.SupplyMint entry leg minted) entries legs ∧
    SupplyWritesPoolMints ctx.controller ctx.address ctx.addressId ctx.env store
      plan.writeback plan.loadRiskMarkets poolAfter entries legs final ∧
    SupplyWritebackEffects ctx.controller ctx.address ctx.addressId ctx.env store
      plan.writeback plan.loadRiskMarkets poolAfter entries (legs.map Prod.fst) final ∧
    (entries.map (fun entry => (positionKey ctx.address entry.action.hub_asset).value)).Nodup ∧
    PoolSupplyHost.PoolRowsPreserved ctx.pool.storage ctx.address poolAfter final ∧
    returned = GuestU64.encodeInline plan.writeback.accountId.bv

def PublicSupplySettlement (ctx : MarketHistoryContext) (before : GuestLedger.State)
    (wire : List GuestObjects.Word) (returned : GuestObjects.Word) (final : GuestLedger.State) : Prop :=
  ∃ batch, PublicSupplyBatchSettlement ctx before wire returned final batch

/-- The successful public settlement supplies the exact finalizer run and
its selected loader. On a decodable, range-valid leg, the committed map row
and published event delta come from the extracted full risk refresh. -/
theorem public_supply_batch_records_source_risk
    {ctx : MarketHistoryContext} {before wire returned final earlier entry later
      earlierLegs selected laterLegs}
    (settled : PublicSupplyBatchSettlement ctx before wire returned final
      (earlier ++ entry :: later, earlierLegs ++ selected :: laterLegs))
    (offset : earlier.length = earlierLegs.length)
    (nonzero : selected.1.position.scaled_amount ≠ 0#i128)
    (canonical : ∀ value id, ctx.addressId value = some id → value = ctx.address id)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (initialDecode : ∀ args request rows admitted plan prepared,
      decodeSupplyArgs before.objects wire = .ok args →
      admitSdkSupply ctx.controller ctx.env ctx.addressId ctx.authorize before args =
        .ok (request, rows, admitted) →
      ControllerSupplyCreation.resolveSupplyWithCreation ctx.controller ctx.pool ctx.info ctx.address
        ctx.addressId ctx.nftAt (SupplyPriceAggregator.linkReflectorPrices ctx.info ctx.oracleAt ctx.call)
        request rows admitted = .ok (plan, prepared) →
      SupplyWritebackAccountDecodes ctx.addressId plan.writeback)
    (ready : ∀ (plan : ResolvedSupply) admitted poolAfter,
      SupplyWritebackEffects ctx.controller ctx.address ctx.addressId ctx.env admitted
        plan.writeback plan.loadRiskMarkets poolAfter (earlier ++ entry :: later)
        ((earlierLegs ++ selected :: laterLegs).map Prod.fst) final →
      SupplySelectedRiskReady ctx.controller ctx.address ctx.addressId ctx.env admitted
        plan.writeback plan.loadRiskMarkets poolAfter earlier (earlierLegs.map Prod.fst) entry selected.1) :
    ∃ (plan : ResolvedSupply), ∃ admitted poolAfter minted,
      returned = GuestU64.encodeInline plan.writeback.accountId.bv ∧
      PoolSupplyHost.SupplyMint entry selected minted ∧
      SupplyWritebackEffects ctx.controller ctx.address ctx.addressId ctx.env admitted
        plan.writeback plan.loadRiskMarkets poolAfter (earlier ++ entry :: later)
        ((earlierLegs ++ selected :: laterLegs).map Prod.fst) final ∧
      SupplySelectedRiskSettlement ctx.controller ctx.address ctx.addressId ctx.env admitted
        plan.writeback plan.loadRiskMarkets poolAfter (earlier.zip (earlierLegs.map Prod.fst))
        (later.zip (laterLegs.map Prod.fst)) entry selected.1 earlier.length final := by
  obtain ⟨_, _, _, _, plan, _, _, _, _, _, _, _, sdkDecoded, accepted, resolution, _, _, _, _, _, _, _, mints, _, effects,
    distinct, _, returnedId⟩ :=
    settled
  have pair : (entry, selected) ∈ (earlier ++ entry :: later).zip (earlierLegs ++ selected :: laterLegs) := by
    rw [List.zip_append offset, List.zip_cons_cons]
    exact List.mem_append.mpr (Or.inr (List.mem_cons_self ..))
  obtain ⟨minted, mint⟩ := List.forall₂_zip mints pair
  have ordered := ControllerSupplyCreation.supply_resolution_starts_with_ordered_positions resolution
  have loader := ControllerSupplyCreation.supply_resolution_selects_risk_loader resolution
  have complete : RiskMarketLoaderServes plan.loadRiskMarkets := by
    rw [loader]
    exact ControllerSupplyMarkets.supply_risk_market_loader_serves _ _ _ _ _ _
  have retains : RiskMarketLoaderRetains plan.loadRiskMarkets := by
    rw [loader]
    exact ControllerSupplyMarkets.supply_risk_market_loader_retains _ _ _ _ _ _
  have entryDecoded := initialDecode _ _ _ _ _ _ sdkDecoded accepted resolution
  have reached := ready plan _ _ effects
  have aligned : earlier.length = (earlierLegs.map Prod.fst).length := by simpa using offset
  refine ⟨plan, _, _, minted, returnedId, mint, effects, ?_⟩
  apply finalized_supply_stores_and_emits_source_risk (later := later)
    (laterMutations := laterLegs.map Prod.fst) aligned nonzero ordered distinct
    canonical roundTrip complete retains entryDecoded reached
  simpa only [List.map_append, List.map_cons] using effects

/-- The settled batch carries the decimals read from the transaction-entry
ledger, before Controller funding, Pool writes, and TTL renewals. -/
def PublicSupplyStoredSettlement (ctx : MarketHistoryContext) (before : GuestLedger.State)
    (wire : List GuestObjects.Word) (returned : GuestObjects.Word) (final : GuestLedger.State) : Prop :=
  ∃ batch, PublicSupplyBatchSettlement ctx before wire returned final batch ∧
    PoolSupplyHost.MintsUseLedgerDecimals (PoolSupplyHost.marketAccountingView ctx.pool.storage)
      ctx.address ctx.addressId (GuestLedger.commitStorageFrame before.store) batch.2

/-- Whole-ledger accounting and coverage use a read-only view of the same
store. The transaction still runs with its original footprint. -/
def MarketHistoryStoredAccounting (ctx : MarketHistoryContext) (state : MarketHistoryState) : Prop :=
  MarketHistoryAccountingInView ctx (PoolSupplyHost.marketAccountingView ctx.pool.storage) state

theorem market_history_stored_accounting_rebase
    {first next : MarketHistoryContext} {state : MarketHistoryState}
    (contract : next.pool.storage.currentContract = first.pool.storage.currentContract)
    (address : next.address = first.address) (addressId : next.addressId = first.addressId)
    (clockFits : UScalar.inBounds .U64 (next.info.timestamp.toNat * 1000))
    (healthy : MarketHistoryStoredAccounting first state) :
    MarketHistoryStoredAccounting next state := by
  let oldView := PoolSupplyHost.marketAccountingView first.pool.storage
  let nextView := PoolSupplyHost.marketAccountingView next.pool.storage
  let store := GuestLedger.commitStorageFrame state.ledger.store
  have reads (key : RuntimeVal) : PoolSupplyHost.readPoolData nextView store key =
      PoolSupplyHost.readPoolData oldView store key :=
    PoolSupplyHost.read_pool_data_same_access contract
      ((PoolSupplyHost.market_accounting_access next.pool.storage key).trans
        (PoolSupplyHost.market_accounting_access first.pool.storage key).symm)
  let env := PoolSupplyHost.ledgerEnv nextView store next.info.timestamp first.address first.addressId
  obtain ⟨now, clock⟩ := PoolSupplyHost.supply_clock_representable env clockFits
  obtain ⟨accounting, covered⟩ := healthy
  refine ⟨?_, ?_⟩
  · intro key member
    change PoolSupplyHost.StoredSupplyInvariant nextView next.info.timestamp next.address next.addressId store key
    rw [address, addressId]
    exact PoolSupplyHost.stored_supply_invariant_rebase (accounting key member) (reads _) (reads _) clock
  · intro key params read
    apply covered key params
    change PoolSupplyHost.readPoolData nextView store (PoolSupplyHost.paramsKey next.address key) = .ok params at read
    rwa [address, reads] at read

theorem public_supply_preserves_stored_accounting
    {ctx : MarketHistoryContext} {before : MarketHistoryState} {wire returned final}
    (ran : invokeLinkedSdkSupply ctx.controller ctx.pool ctx.info ctx.address ctx.addressId ctx.env
      ctx.tokenAt ctx.authorize ctx.nftAt ctx.oracleAt ctx.call before.ledger wire = .ok (returned, final))
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage ctx.authorize)
    (controllerSeparate : ctx.pool.storage.currentContract ≠ ctx.controller.storage.currentContract)
    (nftSeparate : ∀ id nft, ctx.nftAt id = some nft →
      ctx.pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows
      (PoolSupplyHost.marketAccountingView ctx.pool.storage) ctx.address ctx.call)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (initial : MarketHistoryStoredAccounting ctx before) :
    PublicSupplyStoredSettlement ctx before.ledger wire returned final ∧
      MarketHistoryStoredAccounting ctx { before with ledger := final } ∧
      PoolSupplyHost.MarketParamsUnchanged (PoolSupplyHost.marketAccountingView ctx.pool.storage)
        ctx.address (GuestLedger.commitStorageFrame before.ledger.store)
        (GuestLedger.commitStorageFrame final.store) := by
  let view := PoolSupplyHost.marketAccountingView ctx.pool.storage
  obtain ⟨args, request, rows, admitted, plan, ready, entries, funded, renewed, legs, poolStore,
    batchWire, batchObjects, qualified, written, _, decoded, accepted, resolved, configured, measured,
    batchEncoded, owner, renewal, scanned, _, _, distinctSnapshots, finalized, encoded, finalShape, effects⟩ :=
    linked_supply_commits_measured_accounting ran
  have admissionFrame := sdk_admission_preserves_pool_rows (pool := view) (address := ctx.address) authFrame accepted
  obtain ⟨resolutionFrame, loader⟩ := ControllerSupplyCreation.supply_resolution_preserves_pool_rows
    (view := view) controllerSeparate nftSeparate
    (SupplyPriceAggregator.linked_prices_preserve_pool_rows (pool := view) linked) resolved
  have fundingFrame := measured_supply_preserves_pool_rows (ctx := view) measured authFrame
  have frame := (admissionFrame.trans (resolutionFrame.trans fundingFrame)).trans
    (supply_instance_renewal_preserves_pool_rows renewal)
  obtain ⟨writes, _, _⟩ := PoolSupplyHost.scanned_supply_ledger_writes_and_distinct_markets scanned
  obtain ⟨ledgerWrites, preserved, params, mintDecimals, retained⟩ := PoolSupplyHost.supply_ledger_writes_preserve_accounting_view
    before.initialized writes (initial.2.of_params_frame fun key => (frame key).1)
    (fun key member => frame.invariant (initial.1 key member))
  let batch := RuntimeVal.vector (entries.map (PoolSupplyHost.entryVal ctx.address))
  let child := funded.auth.pushFrame ⟨ctx.pool.contractId, "supply", [batch]⟩
  let poolAfter := { PoolSupplyHost.publishSupplyBatch ctx.pool ctx.address renewed legs poolStore with
    auth := child.popFrame }
  have writtenFrame : PoolSupplyHost.PoolRowsPreserved view ctx.address poolAfter written :=
    finalized_supply_preserves_pool_rows (pool := view) controllerSeparate loader finalized
  have finalization : PoolSupplyHost.PoolRowsPreserved view ctx.address poolAfter final := by
    rw [finalShape]
    exact writtenFrame
  have codec : ∀ entry ∈ entries, ctx.addressId (ctx.address entry.action.hub_asset.asset) =
      some entry.action.hub_asset.asset := fun entry _ => roundTrip entry.action.hub_asset.asset
  obtain ⟨keys, accounting⟩ := PoolSupplyHost.supply_writes_account_for_batch ledgerWrites codec
  rw [keys] at distinctSnapshots
  have distinct := supply_position_keys_distinct distinctSnapshots codec
  have mint := supply_writeback_credits_pool_mints effects distinct accounting
  have inline := encode_nft_account_inline written.objects plan.writeback.accountId
    (ControllerSupplyCreation.resolved_supply_account_id_fits_nft resolved)
  have returnedId := congrArg Prod.fst (Except.ok.inj (encoded.symm.trans inline))
  have frameRuntime := PoolSupplyHost.PoolRowsPreserved.in_execution_frame
    (ctx := ctx.pool.storage) finalization
  refine ⟨⟨(entries, legs), ⟨args, request, rows, admitted, plan, ready, funded, renewed, poolStore,
    batchWire, batchObjects, qualified, decoded, accepted, resolved,
    ControllerSupplyCreation.resolved_supply_uses_nft_authority resolved, configured, measured, batchEncoded, owner,
    renewal, ledgerWrites, accounting, mint, effects, distinct, frameRuntime, returnedId⟩, ?_⟩,
    ⟨?_, ?_⟩, ?_⟩
  · intro leg member
    obtain ⟨wire, row, read, decoded, exactDecimals, supported⟩ := mintDecimals leg member
    exact ⟨wire, row, ((frame leg.2.hub_asset).1).symm.trans read, decoded, exactDecimals, supported⟩
  · intro key member
    apply finalization.invariant
    simpa only [poolAfter, PoolSupplyHost.publishSupplyBatch, PoolSupplyHost.publishMarketSnapshots,
      GuestLedger.commit_untouched_storage] using preserved key member
  · have poolParams : PoolSupplyHost.MarketParamsCovered view ctx.address before.initialized
        (GuestLedger.commitStorageFrame poolAfter.store) := by
      simpa only [poolAfter, PoolSupplyHost.publishSupplyBatch, PoolSupplyHost.publishMarketSnapshots,
        GuestLedger.commit_untouched_storage] using params
    exact poolParams.of_params_frame (fun key => (finalization key).1)
  · intro key
    rw [(finalization key).1]
    simpa only [poolAfter, PoolSupplyHost.publishSupplyBatch, PoolSupplyHost.publishMarketSnapshots,
      GuestLedger.commit_untouched_storage] using (retained key).trans (frame key).1

/-- The Pool identity and address encoding stay fixed. Each invocation
supplies its own footprint, checked clock, and authorization context. -/
structure MarketHistoryStoredLedger (base next : MarketHistoryContext) : Prop where
  contract : next.pool.storage.currentContract = base.pool.storage.currentContract
  address : next.address = base.address
  addressId : next.addressId = base.addressId
  clock : UScalar.inBounds .U64 (next.info.timestamp.toNat * 1000)
  authorization : PoolSupplyHost.AuthorizationPreservesStorage next.authorize
  controllerSeparate : next.pool.storage.currentContract ≠ next.controller.storage.currentContract
  nftSeparate : ∀ id nft, next.nftAt id = some nft → next.pool.storage.currentContract ≠ nft.storage.currentContract
  linked : PoolSupplyHost.LinkedCallPreservesPoolRows
    (PoolSupplyHost.marketAccountingView next.pool.storage) next.address next.call

private theorem MarketHistoryStoredLedger.round_trip {base next : MarketHistoryContext}
    (ledger : MarketHistoryStoredLedger base next)
    (codec : ∀ asset, base.addressId (base.address asset) = some asset) :
    ∀ asset, next.addressId (next.address asset) = some asset := by
  rw [ledger.address, ledger.addressId]
  exact codec

private theorem MarketHistoryStoredLedger.decimals_view {base next : MarketHistoryContext}
    (ledger : MarketHistoryStoredLedger base next) (store : GuestLedger.Store) (key : PoolSupplyHost.Key) :
    PoolSupplyHost.storedMarketDecimals (PoolSupplyHost.marketAccountingView next.pool.storage)
      next.address next.addressId store key =
    PoolSupplyHost.storedMarketDecimals (PoolSupplyHost.marketAccountingView base.pool.storage)
      base.address base.addressId store key := by
  unfold PoolSupplyHost.storedMarketDecimals
  rw [ledger.address, ledger.addressId, PoolSupplyHost.read_pool_data_same_access
    (first := PoolSupplyHost.marketAccountingView next.pool.storage)
    (second := PoolSupplyHost.marketAccountingView base.pool.storage) ledger.contract
    ((PoolSupplyHost.market_accounting_access next.pool.storage _).trans
      (PoolSupplyHost.market_accounting_access base.pool.storage _).symm)]

private theorem market_call_preserves_stored_accounting
    {base ctx : MarketHistoryContext} {before after request returned}
    (ledger : MarketHistoryStoredLedger base ctx)
    (roundTrip : ∀ asset, base.addressId (base.address asset) = some asset)
    (initial : MarketHistoryStoredAccounting ctx before)
    (ran : invokeMarketCall ctx before request = .ok (returned, after)) :
    MarketHistoryStoredAccounting ctx after ∧
      MarketHistoryDecimalsPreserved ctx (PoolSupplyHost.marketAccountingView ctx.pool.storage) before after :=
  market_call_preserves_accounting_in_view .ledger
    (fun _ _ _ supply => (public_supply_preserves_stored_accounting supply ledger.authorization
      ledger.controllerSeparate ledger.nftSeparate ledger.linked (ledger.round_trip roundTrip) initial).2)
    (ledger.round_trip roundTrip) initial ran

theorem market_history_preserves_stored_accounting_across_ledgers
    {base ctx : MarketHistoryContext} {before : MarketHistoryState}
    (calls : List (MarketHistoryContext × MarketCall))
    (contract : ctx.pool.storage.currentContract = base.pool.storage.currentContract)
    (address : ctx.address = base.address) (addressId : ctx.addressId = base.addressId)
    (roundTrip : ∀ asset, base.addressId (base.address asset) = some asset)
    (ledgers : ∀ call ∈ calls, MarketHistoryStoredLedger base call.1)
    (initial : MarketHistoryStoredAccounting ctx before) :
    let (finalCtx, final) := runMarketLedgerHistory ctx before calls
    finalCtx.pool.storage.currentContract = base.pool.storage.currentContract ∧
      finalCtx.address = base.address ∧ finalCtx.addressId = base.addressId ∧
      MarketHistoryStoredAccounting finalCtx final ∧
      MarketHistoryDecimalsPreserved base (PoolSupplyHost.marketAccountingView base.pool.storage)
        before final := by
  induction calls generalizing ctx before with
  | nil => exact ⟨contract, address, addressId, initial, fun _ member => ⟨member, rfl⟩⟩
  | cons head rest ih =>
    obtain ⟨next, request⟩ := head
    have ledger : MarketHistoryStoredLedger base next := ledgers (next, request) (by simp)
    have entered := market_history_stored_accounting_rebase (ledger.contract.trans contract.symm)
      (ledger.address.trans address.symm) (ledger.addressId.trans addressId.symm) ledger.clock initial
    let stepped := (Transaction.step (invokeMarketCall next) before request).2
    have preserved : MarketHistoryStoredAccounting next stepped ∧
        MarketHistoryDecimalsPreserved next (PoolSupplyHost.marketAccountingView next.pool.storage) before stepped := by
      dsimp only [stepped]
      cases ran : invokeMarketCall next before request with
      | error error =>
        rw [Transaction.step_error _ _ _ _ ran]
        exact ⟨entered, fun _ member => ⟨member, rfl⟩⟩
      | ok outcome =>
        obtain ⟨value, final⟩ := outcome
        rw [Transaction.step_ok _ _ _ _ _ ran]
        exact market_call_preserves_stored_accounting ledger roundTrip entered ran
    obtain ⟨finalPool, finalAddress, finalAddressId, finalAccounting, remainder⟩ :=
      ih ledger.contract ledger.address ledger.addressId
        (fun call member => ledgers call (List.mem_cons_of_mem _ member)) preserved.1
    refine ⟨finalPool, finalAddress, finalAddressId, finalAccounting, ?_⟩
    intro key member
    obtain ⟨stillInitialized, decimals⟩ := preserved.2 key member
    rw [ledger.decimals_view, ledger.decimals_view] at decimals
    obtain ⟨finalInitialized, finalDecimals⟩ := remainder key stillInitialized
    exact ⟨finalInitialized, finalDecimals.trans decimals⟩

/-- The batches, in execution order, from every committed public Supply in
the history. Rejections and other endpoints do not contribute a batch. -/
inductive SettledSupplyHistory :
    MarketHistoryState → List (MarketHistoryContext × MarketCall) → List SupplyBatch → Prop
  | nil (before : MarketHistoryState) : SettledSupplyHistory before [] []
  | skip {before ctx call calls batches}
      (noSupply : ∀ wire returned after, call = .supply wire →
        invokeMarketCall ctx before call ≠ .ok (.supplied returned, after))
      (later : SettledSupplyHistory (Transaction.step (invokeMarketCall ctx) before call).2 calls batches) :
      SettledSupplyHistory before ((ctx, call) :: calls) batches
  | commit {before ctx wire calls batches batch returned after}
      (ran : invokeMarketCall ctx before (.supply wire) = .ok (.supplied returned, after))
      (settlement : PublicSupplyBatchSettlement ctx before.ledger wire returned after.ledger batch)
      (later : SettledSupplyHistory after calls batches) :
      SettledSupplyHistory before ((ctx, .supply wire) :: calls) (batch :: batches)

/-- Every settled batch in a mixed history uses the selected initialized
market's entry-ledger decimals, even as the index and footprints change. -/
theorem settled_supply_history_uses_market_decimals
    {base ctx : MarketHistoryContext} {before : MarketHistoryState}
    (calls : List (MarketHistoryContext × MarketCall)) (market : PoolSupplyHost.Key) (decimals : U32)
    (contract : ctx.pool.storage.currentContract = base.pool.storage.currentContract)
    (address : ctx.address = base.address) (addressId : ctx.addressId = base.addressId)
    (roundTrip : ∀ asset, base.addressId (base.address asset) = some asset)
    (ledgers : ∀ call ∈ calls, MarketHistoryStoredLedger base call.1)
    (initial : MarketHistoryStoredAccounting ctx before) (tracked : before.initialized market)
    (observed : PoolSupplyHost.storedMarketDecimals (PoolSupplyHost.marketAccountingView base.pool.storage)
      base.address base.addressId (GuestLedger.commitStorageFrame before.ledger.store) market = some decimals) :
    ∃ batches, SettledSupplyHistory before calls batches ∧
      (∀ batch ∈ batches, List.Forall₂
        (fun entry leg => ∃ minted, PoolSupplyHost.SupplyMint entry leg minted) batch.1 batch.2) ∧
      (∀ batch ∈ batches, ∀ leg ∈ batch.1.zip batch.2,
        leg.1.action.hub_asset = market → leg.2.1.asset_decimals = decimals) := by
  induction calls generalizing ctx before with
  | nil => exact ⟨[], .nil _, fun _ member => (List.not_mem_nil member).elim,
      fun _ member => (List.not_mem_nil member).elim⟩
  | cons head calls ih =>
    obtain ⟨next, call⟩ := head
    have ledger : MarketHistoryStoredLedger base next := ledgers (next, call) (by simp)
    have entered := market_history_stored_accounting_rebase (ledger.contract.trans contract.symm)
      (ledger.address.trans address.symm) (ledger.addressId.trans addressId.symm) ledger.clock initial
    have tailLedgers := fun invocation member => ledgers invocation (List.mem_cons_of_mem _ member)
    cases ran : invokeMarketCall next before call with
    | error error =>
      obtain ⟨batches, history, mints, same⟩ :=
        ih ledger.contract ledger.address ledger.addressId tailLedgers entered tracked observed
      refine ⟨batches, .skip (fun _ _ _ _ impossible => ?_) ?_, mints, same⟩
      · rw [ran] at impossible
        contradiction
      · simpa only [Transaction.step_error _ _ _ _ ran] using history
    | ok outcome =>
      obtain ⟨returned, after⟩ := outcome
      obtain ⟨healthy, stable⟩ := market_call_preserves_stored_accounting ledger roundTrip entered ran
      obtain ⟨stillTracked, decimalsPreserved⟩ := stable market tracked
      rw [ledger.decimals_view, ledger.decimals_view] at decimalsPreserved
      obtain ⟨batches, history, mints, same⟩ :=
        ih ledger.contract ledger.address ledger.addressId tailLedgers healthy stillTracked
          (decimalsPreserved.trans observed)
      by_cases supply : ∃ wire, call = .supply wire
      · obtain ⟨wire, rfl⟩ := supply
        have publicRun := ran
        simp only [invokeMarketCall] at publicRun
        obtain ⟨⟨account, final⟩, accepted, shape⟩ := bindSucceeded publicRun
        cases shape
        obtain ⟨⟨batch, settled, ledgerDecimals⟩, _⟩ := public_supply_preserves_stored_accounting
          accepted ledger.authorization ledger.controllerSeparate ledger.nftSeparate ledger.linked
          (ledger.round_trip roundTrip) entered
        have witness := settled
        obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, writes, _⟩ := witness
        obtain ⟨keys, headMints⟩ := PoolSupplyHost.supply_writes_account_for_batch writes
          (fun entry _ => ledger.round_trip roundTrip entry.action.hub_asset.asset)
        have mapped : List.Forall₂ Eq (batch.1.map (fun entry => entry.action.hub_asset))
            (batch.2.map (fun leg => leg.2.hub_asset)) := by
          rwa [List.forall₂_eq_eq_eq, eq_comm]
        have pairedKeys : List.Forall₂ (fun entry leg => entry.action.hub_asset = leg.2.hub_asset)
            batch.1 batch.2 := by
          simpa only [List.forall₂_map_left_iff, List.forall₂_map_right_iff] using mapped
        refine ⟨batch :: batches, .commit ran settled history, ?_, ?_⟩
        · intro nextBatch member
          rcases List.mem_cons.mp member with rfl | tailMember
          · exact headMints
          · exact mints _ tailMember
        · intro nextBatch member leg inBatch target
          rcases List.mem_cons.mp member with rfl | tailMember
          · have key := (List.forall₂_zip pairedKeys inBatch).symm.trans target
            have inLegs := (List.of_mem_zip inBatch).2
            obtain ⟨params, row, read, decoded, reported, _⟩ := ledgerDecimals leg.2 inLegs
            rw [key] at read
            have actual : PoolSupplyHost.storedMarketDecimals
                (PoolSupplyHost.marketAccountingView next.pool.storage) next.address next.addressId
                (GuestLedger.commitStorageFrame before.ledger.store) market = some row.asset_decimals := by
              unfold PoolSupplyHost.storedMarketDecimals
              rw [read]
              change (PoolSupplyHost.decodeParams next.addressId params).map _ = _
              rw [decoded]
              rfl
            rw [ledger.decimals_view, observed] at actual
            exact reported.trans (Option.some.inj actual).symm
          · exact same _ tailMember _ inBatch target
      · refine ⟨batches, .skip (fun wire _ _ eq => (supply ⟨wire, eq⟩).elim) ?_, mints, same⟩
        simpa only [Transaction.step_ok _ _ _ _ _ ran] using history

/-- Bound cumulative mint rounding using every committed public Supply
in a modeled history. The opening ledger determines the decimals, and
the execution determines the receipts, minted shares, and indices. -/
theorem public_supply_history_rounding
    {ctx : MarketHistoryContext} {before : MarketHistoryState}
    (calls : List (MarketHistoryContext × MarketCall)) (market : PoolSupplyHost.Key)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (ledgers : ∀ call ∈ calls, MarketHistoryStoredLedger ctx call.1)
    (initial : MarketHistoryStoredAccounting ctx before) (tracked : before.initialized market) :
    ∃ decimals : U32,
      PoolSupplyHost.storedMarketDecimals (PoolSupplyHost.marketAccountingView ctx.pool.storage)
        ctx.address ctx.addressId (GuestLedger.commitStorageFrame before.ledger.store) market = some decimals ∧
      ∃ batches, SettledSupplyHistory before calls batches ∧
        let legs := PoolSupplyHost.supplyHistoryMarketLegs market batches
        let remainder := (legs.map fun leg => PoolAeneas.Proofs.supplyMutationRemainder leg.1 leg.2.1).sum
        let indexBound := (legs.map fun leg => leg.2.1.market_index.supply_index.val - 1).sum
        0 ≤ remainder ∧ remainder ≤ indexBound ∧
          ((legs.length : Int) ≤ 10^(18 - decimals.val) →
            remainder < PoolAeneas.Proofs.tokenBaseUnitNumerator decimals.val) := by
  obtain ⟨decimals, observed, supported⟩ := (initial.1 market tracked).read_decimals
  obtain ⟨batches, history, mints, same⟩ := settled_supply_history_uses_market_decimals
    calls market decimals rfl rfl rfl roundTrip ledgers initial tracked observed
  exact ⟨decimals, observed, batches, history, PoolSupplyHost.supply_batch_history_rounding
    market decimals.val supported batches mints
    (fun batch included leg paired key => congrArg UScalar.val (same batch included leg paired key))⟩

/-- A public Supply commits the measured receipts, the extracted Pool mints,
Controller writeback and events together, or restores the entry state.
The linked call and authorization premises describe the host boundary. -/
theorem public_supply_settlement_or_rollback
    {ctx : MarketHistoryContext} {before : MarketHistoryState} (wire : List GuestObjects.Word)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage ctx.authorize)
    (controllerSeparate : ctx.pool.storage.currentContract ≠ ctx.controller.storage.currentContract)
    (nftSeparate : ∀ id nft, ctx.nftAt id = some nft →
      ctx.pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows
      (PoolSupplyHost.marketAccountingView ctx.pool.storage) ctx.address ctx.call)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (initial : MarketHistoryStoredAccounting ctx before) :
    match Transaction.step (invokeLinkedSdkSupply ctx.controller ctx.pool ctx.info ctx.address
      ctx.addressId ctx.env ctx.tokenAt ctx.authorize ctx.nftAt ctx.oracleAt ctx.call) before.ledger wire with
    | (.error _, final) => final = before.ledger
    | (.ok returned, final) => PublicSupplyStoredSettlement ctx before.ledger wire returned final ∧
      MarketHistoryStoredAccounting ctx { before with ledger := final } := by
  cases ran : invokeLinkedSdkSupply ctx.controller ctx.pool ctx.info ctx.address
      ctx.addressId ctx.env ctx.tokenAt ctx.authorize ctx.nftAt ctx.oracleAt ctx.call before.ledger wire with
  | error error => rw [Transaction.step_error _ _ _ _ ran]
  | ok outcome =>
    obtain ⟨returned, final⟩ := outcome
    rw [Transaction.step_ok _ _ _ _ _ ran]
    obtain ⟨settled, accounting, _⟩ :=
      public_supply_preserves_stored_accounting ran authFrame controllerSeparate
        nftSeparate linked roundTrip initial
    exact ⟨settled, accounting⟩

/-- Every call in the modeled history can have its own footprint. Starting
from an empty Pool, the next successful public Supply uses the accrued
market accounting. A rejection restores the entry ledger. -/
theorem public_supply_after_stored_market_history
    {base next : MarketHistoryContext} {genesis : GuestLedger.State}
    (history : List (MarketHistoryContext × MarketCall)) (wire : List GuestObjects.Word)
    (ledgers : ∀ call ∈ history, MarketHistoryStoredLedger base call.1)
    (nextLedger : MarketHistoryStoredLedger base next)
    (roundTrip : ∀ asset, base.addressId (base.address asset) = some asset)
    (empty : ∀ key params, PoolSupplyHost.readPoolData (PoolSupplyHost.marketAccountingView base.pool.storage)
      (GuestLedger.commitStorageFrame genesis.store) (PoolSupplyHost.paramsKey base.address key) ≠ .ok params) :
    let before := (runMarketLedgerHistory base ⟨genesis, fun _ => False⟩ history).2
    match Transaction.step (invokeLinkedSdkSupply next.controller next.pool next.info next.address
      next.addressId next.env next.tokenAt next.authorize next.nftAt next.oracleAt next.call) before.ledger wire with
    | (.error _, final) => final = before.ledger
    | (.ok returned, final) => PublicSupplyStoredSettlement next before.ledger wire returned final ∧
      MarketHistoryStoredAccounting next { before with ledger := final } := by
  let reached := runMarketLedgerHistory base ⟨genesis, fun _ => False⟩ history
  have preserved := market_history_preserves_stored_accounting_across_ledgers
    (ctx := base) (before := ⟨genesis, fun _ => False⟩) history rfl rfl rfl roundTrip ledgers
    ⟨fun _ impossible => impossible.elim, fun key params read => empty key params read⟩
  change reached.1.pool.storage.currentContract = base.pool.storage.currentContract ∧
    reached.1.address = base.address ∧ reached.1.addressId = base.addressId ∧
    MarketHistoryStoredAccounting reached.1 reached.2 ∧
    MarketHistoryDecimalsPreserved base (PoolSupplyHost.marketAccountingView base.pool.storage)
      ⟨genesis, fun _ => False⟩ reached.2 at preserved
  obtain ⟨contract, address, addressId, healthy, _⟩ := preserved
  have entered := market_history_stored_accounting_rebase (nextLedger.contract.trans contract.symm)
    (nextLedger.address.trans address.symm) (nextLedger.addressId.trans addressId.symm) nextLedger.clock healthy
  change (match Transaction.step (invokeLinkedSdkSupply next.controller next.pool next.info next.address
    next.addressId next.env next.tokenAt next.authorize next.nftAt next.oracleAt next.call) reached.2.ledger wire with
    | (.error _, final) => final = reached.2.ledger
    | (.ok returned, final) => PublicSupplyStoredSettlement next reached.2.ledger wire returned final ∧
      MarketHistoryStoredAccounting next { reached.2 with ledger := final })
  exact public_supply_settlement_or_rollback wire nextLedger.authorization nextLedger.controllerSeparate
    nextLedger.nftSeparate nextLedger.linked (nextLedger.round_trip roundTrip) entered

/-- The SDK transaction either preserves its entry savepoint on failure or
commits the exact Supply settlement and preserves market accounting. -/
def PublicSupplyOutcome (ctx : MarketHistoryContext) (before : MarketHistoryState)
    (wire : List GuestObjects.Word) (outcome : Except SupplyError GuestObjects.Word × GuestLedger.State) : Prop :=
  match outcome with
  | (.error _, final) => final = before.ledger
  | (.ok returned, final) =>
    PublicSupplySettlement ctx before.ledger wire returned final ∧
    MarketHistoryInvariant ctx { before with ledger := final } ∧
    MarketParamsCovered ctx.pool ctx.address before.initialized final

private theorem public_supply_from_covered_ledger
    {ctx : MarketHistoryContext} {before : MarketHistoryState} (wire : List GuestObjects.Word)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage ctx.authorize)
    (controllerSeparate : ctx.pool.storage.currentContract ≠ ctx.controller.storage.currentContract)
    (nftSeparate : ∀ id nft, ctx.nftAt id = some nft →
      ctx.pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows ctx.pool.storage ctx.address ctx.call)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (initial : MarketHistoryInvariant ctx before ∧
      MarketParamsCovered ctx.pool ctx.address before.initialized before.ledger) :
    PublicSupplyOutcome ctx before wire (Transaction.step (invokeLinkedSdkSupply ctx.controller ctx.pool ctx.info
      ctx.address ctx.addressId ctx.env ctx.tokenAt ctx.authorize ctx.nftAt ctx.oracleAt ctx.call)
      before.ledger wire) := by
  unfold PublicSupplyOutcome
  cases ran : invokeLinkedSdkSupply ctx.controller ctx.pool ctx.info ctx.address ctx.addressId ctx.env
      ctx.tokenAt ctx.authorize ctx.nftAt ctx.oracleAt ctx.call before.ledger wire with
  | error error => rw [Transaction.step_error _ _ _ _ ran]
  | ok outcome =>
    obtain ⟨returned, final⟩ := outcome
    rw [Transaction.step_ok _ _ _ _ _ ran]
    obtain ⟨args, request, rows, admitted, plan, ready, entries, funded, renewed, legs, poolStore,
      batchWire, batchObjects, qualified, written, _, decoded, accepted, resolved, configured, measured,
      batchEncoded, owner, renewal, _, _, accounting,
      _, _, encoded, _, effects⟩ := linked_supply_commits_measured_accounting ran
    obtain ⟨ledgerWrites, markets, shareWrites, params, poolFrame, _⟩ :=
      accounting before.initialized authFrame controllerSeparate
      nftSeparate linked (.inr initial.2) initial.1
    have inline := encode_nft_account_inline written.objects plan.writeback.accountId
      (ControllerSupplyCreation.resolved_supply_account_id_fits_nft resolved)
    have returnedId := congrArg Prod.fst (Except.ok.inj (encoded.symm.trans inline))
    have mints := (PoolSupplyHost.supply_writes_account_for_batch ledgerWrites
      (fun entry _ => roundTrip entry.action.hub_asset.asset)).2
    obtain ⟨distinct, exactWrites⟩ := shareWrites (fun entry _ => roundTrip entry.action.hub_asset.asset)
    exact ⟨⟨(entries, legs), args, request, rows, admitted, plan, ready, funded, renewed, poolStore,
      batchWire, batchObjects, qualified, decoded, accepted, resolved,
      ControllerSupplyCreation.resolved_supply_uses_nft_authority resolved, configured, measured, batchEncoded, owner,
      renewal, ledgerWrites, mints, exactWrites,
      effects, distinct, poolFrame, returnedId⟩, fun key member => (markets key member).2, params initial.2⟩

/-- From an empty modeled Pool, a mixed history establishes the accounting
premises of the next public Supply at the same ledger context. -/
theorem public_supply_after_market_history
    {ctx : MarketHistoryContext} {genesis : GuestLedger.State}
    (history : List MarketCall) (wire : List GuestObjects.Word)
    (authFrame : PoolSupplyHost.AuthorizationPreservesStorage ctx.authorize)
    (controllerSeparate : ctx.pool.storage.currentContract ≠ ctx.controller.storage.currentContract)
    (nftSeparate : ∀ id nft, ctx.nftAt id = some nft →
      ctx.pool.storage.currentContract ≠ nft.storage.currentContract)
    (linked : PoolSupplyHost.LinkedCallPreservesPoolRows ctx.pool.storage ctx.address ctx.call)
    (roundTrip : ∀ asset, ctx.addressId (ctx.address asset) = some asset)
    (empty : ∀ key params, PoolSupplyHost.readPoolData ctx.pool.storage
      (GuestLedger.commitStorageFrame genesis.store) (PoolSupplyHost.paramsKey ctx.address key) ≠ .ok params) :
    let before := (Transaction.run (invokeMarketCall ctx) ⟨genesis, fun _ => False⟩ history).2
    PublicSupplyOutcome ctx before wire (Transaction.step (invokeLinkedSdkSupply ctx.controller ctx.pool ctx.info
      ctx.address ctx.addressId ctx.env ctx.tokenAt ctx.authorize ctx.nftAt ctx.oracleAt ctx.call) before.ledger wire) :=
  public_supply_from_covered_ledger wire authFrame controllerSeparate nftSeparate linked roundTrip
    (initialized_market_history_preserves_accounting authFrame controllerSeparate nftSeparate linked roundTrip empty)

/-- The next Supply can run at a different ledger from any earlier call.
Its own clock and TTL limits apply, while prior accounting survives the
context change when the persistent market reads agree. -/
theorem public_supply_after_ledger_history
    {base next : MarketHistoryContext} {genesis : GuestLedger.State}
    (history : List (MarketHistoryContext × MarketCall)) (wire : List GuestObjects.Word)
    (ledgers : ∀ call ∈ history, MarketHistoryLedger base call.1)
    (nextLedger : MarketHistoryLedger base next)
    (roundTrip : ∀ asset, base.addressId (base.address asset) = some asset)
    (empty : ∀ key params, PoolSupplyHost.readPoolData base.pool.storage
      (GuestLedger.commitStorageFrame genesis.store) (PoolSupplyHost.paramsKey base.address key) ≠ .ok params) :
    let before := (runMarketLedgerHistory base ⟨genesis, fun _ => False⟩ history).2
    PublicSupplyOutcome next before wire (Transaction.step (invokeLinkedSdkSupply next.controller next.pool
      next.info next.address next.addressId next.env next.tokenAt next.authorize next.nftAt next.oracleAt next.call)
      before.ledger wire) := by
  have invariant := market_history_preserves_accounting_across_ledgers
    (before := ⟨genesis, fun _ => False⟩) history
    (MarketHistoryReadView.refl base) roundTrip ledgers
    ⟨fun _ impossible => impossible.elim, fun key params read => empty key params read⟩
  let reached := runMarketLedgerHistory base ⟨genesis, fun _ => False⟩ history
  change MarketHistoryReadView base reached.1 ∧ MarketHistoryInvariant reached.1 reached.2 ∧
    MarketParamsCovered reached.1.pool reached.1.address reached.2.initialized reached.2.ledger at invariant
  have reloaded := market_history_rebase (invariant.1.between nextLedger.view) nextLedger.clock invariant.2
  exact public_supply_from_covered_ledger wire nextLedger.authorization nextLedger.controllerSeparate
    nextLedger.nftSeparate nextLedger.linked (by simpa only [nextLedger.view.address, nextLedger.view.addressId]
      using roundTrip) reloaded

end LendingVerification.ControllerSupplySdk
