import ControllerPublicRepay

namespace LendingVerification.ControllerRepaySourceAccount

open SorobanLean.Host ControllerPublicRepay

/-- Repay uses the decoded caller, account ID and original payment vector as its
authorization invocation. Successful decoding admits either representation of the
U64 account ID. -/
theorem decode_source_account_args {objects callerWord accountWord paymentsWord caller accountId payments}
    (callerRead : GuestInt256.decode objects callerWord = .ok (.address caller))
    (accountRead : GuestInt256.decode objects accountWord = .ok (.u64 accountId))
    (paymentsRead : GuestObjects.readVector objects paymentsWord = .ok payments) :
    decodeRepayArgs objects [callerWord, accountWord, paymentsWord] =
      .ok ⟨.account caller, ⟨accountId⟩, payments⟩ := by
  simp [decodeRepayArgs, callerRead, accountRead, paymentsRead, StellarAsset.address]
  rfl

theorem decode_inline_account_id (objects : GuestObjects.Table) (payload : Value.Body) :
    GuestInt256.decode objects (Value.pack payload 6) =
      .ok (.u64 (GuestInt256.extendSmall .unsigned 64 payload)) := by
  simp [GuestInt256.decode]

theorem decode_object_account_id {objects : GuestObjects.Table}
    {wire id : GuestObjects.Word} (tag : Value.rawTag wire = 64)
    (read : GuestObjects.readU64 objects wire = .ok id) :
    GuestInt256.decode objects wire = .ok (.u64 id) := by
  unfold GuestInt256.decode
  rw [tag]
  change ((if Value.rawTag wire = 64 then GuestObjects.readU64 objects wire
    else .error GuestObjects.unexpectedType).map RuntimeVal.u64) = .ok (.u64 id)
  simp [tag, read, Except.map]

private theorem source_account_rejection_rolls_back
    {controller nftAt call env before wire args}
    (decoded : decodeRepayArgs before.objects wire = .ok args)
    (denied : StellarAsset.authorize
      (PoolSupplyHost.pushAuthFrame before (args.invocation controller)) args.caller =
        .error (.hostError 9 6)) :
    invokePublicRepay controller nftAt call StellarAsset.authorize env before wire =
        .error (.boundary (.hostError 9 6)) ∧
      Transaction.step (invokePublicRepay controller nftAt call StellarAsset.authorize env)
        before wire = (.error (.boundary (.hostError 9 6)), before) := by
  have failed : invokePublicRepay controller nftAt call StellarAsset.authorize env before wire =
      .error (.boundary (.hostError 9 6)) := by
    simp [invokePublicRepay, decoded, prepareRepay, denied, Except.mapError, Bind.bind, Except.bind]
  exact ⟨failed, Transaction.step_error _ _ _ _ failed⟩

/-- The modeled unsigned source-account check rejects a different Repay payer
before payment validation. The transaction preserves the entry state. -/
theorem source_account_caller_mismatch {controller nftAt call env before wire args caller}
    (decoded : decodeRepayArgs before.objects wire = .ok args)
    (payer : args.caller = .account caller)
    (wrongSource : caller ≠ before.auth.source) :
    invokePublicRepay controller nftAt call StellarAsset.authorize env before wire =
        .error (.boundary (.hostError 9 6)) ∧
      Transaction.step (invokePublicRepay controller nftAt call StellarAsset.authorize env)
        before wire = (.error (.boundary (.hostError 9 6)), before) := by
  apply source_account_rejection_rolls_back decoded
  rw [payer]
  have rejected := SourceAccountAuth.authorize_wrong_source
    (state := before.auth.pushFrame (args.invocation controller)) (args := .current)
    (by simp [SourceAccountAuth.State.pushFrame]) wrongSource
  simp [StellarAsset.authorize, PoolSupplyHost.pushAuthFrame, rejected, GuestAuth.authTrap,
    Except.mapError, Bind.bind, Except.bind]

/-- The modeled unsigned source-account check rejects when the exact decoded
Repay invocation has no matching grant. The transaction preserves the entry state. -/
theorem source_account_missing_grant {controller nftAt call env before wire args}
    (decoded : decodeRepayArgs before.objects wire = .ok args)
    (payer : args.caller = .account before.auth.source)
    (missingGrant :
      let framed := before.auth.pushFrame (args.invocation controller)
      SourceAccountAuth.consumeFirst (SourceAccountAuth.allowNewRoot framed.trackers)
        .current framed.trackers = none) :
    invokePublicRepay controller nftAt call StellarAsset.authorize env before wire =
        .error (.boundary (.hostError 9 6)) ∧
      Transaction.step (invokePublicRepay controller nftAt call StellarAsset.authorize env)
        before wire = (.error (.boundary (.hostError 9 6)), before) := by
  apply source_account_rejection_rolls_back decoded
  rw [payer]
  have rejected : SourceAccountAuth.authorize
      (before.auth.pushFrame (args.invocation controller)) before.auth.source .current =
      .error .invalidAction := by
    simp only [SourceAccountAuth.State.pushFrame] at missingGrant
    simp [SourceAccountAuth.authorize, SourceAccountAuth.State.pushFrame, missingGrant]
  simp [StellarAsset.authorize, PoolSupplyHost.pushAuthFrame, rejected, GuestAuth.authTrap,
    Except.mapError, Bind.bind, Except.bind]

/-- Decision reached by the pinned enforcing Host's account-tracker scan in a
fresh top-level frame whose installed entries all use SourceAccount credentials.
Root invocations are the recorded contract, symbol and original argument values.
The projection starts after successful Host preparation and comparisons. -/
def nativeRootSourceAccountDecision (source payer : SourceAccountAuth.Account)
    (request : Auth.Invocation RuntimeVal) (grants : List (Auth.Tree RuntimeVal)) :
    Except SourceAccountAuth.Error Unit :=
  if payer = source ∧ ∃ grant ∈ grants, grant.invocation = request then .ok ()
  else .error .invalidAction

theorem native_root_invalid_action_iff (source payer : SourceAccountAuth.Account)
    (request : Auth.Invocation RuntimeVal) (grants : List (Auth.Tree RuntimeVal)) :
    nativeRootSourceAccountDecision source payer request grants = .error .invalidAction ↔
      payer ≠ source ∨ ∀ grant ∈ grants, grant.invocation ≠ request := by
  by_cases same : payer = source <;>
    simp [nativeRootSourceAccountDecision, same, not_exists, not_and]

private theorem fresh_trackers_allow_roots (request : Auth.Invocation RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal)) :
    SourceAccountAuth.allowNewRoot
      (SourceAccountAuth.State.start source request grants).trackers = true := by
  simp [SourceAccountAuth.allowNewRoot, SourceAccountAuth.blocksNewRoot,
    SourceAccountAuth.State.start, SourceAccountAuth.State.pushFrame, SourceAccountAuth.State.ofGrants,
    Auth.Tracker.push, List.map_map, Function.comp_def]

/-- At the first call, native source-account tracking can only match an entry's
root. A grant with merely a matching descendant does not authorize Repay. -/
theorem fresh_root_scan_none_iff (request : Auth.Invocation RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal)) :
    SourceAccountAuth.consumeFirst true .current
        (SourceAccountAuth.State.start source request grants).trackers = none ↔
      ∀ grant ∈ grants, grant.invocation ≠ request := by
  induction grants with
  | nil => simp [SourceAccountAuth.State.start, SourceAccountAuth.State.pushFrame,
      SourceAccountAuth.State.ofGrants, SourceAccountAuth.consumeFirst]
  | cons grant rest ih =>
    by_cases exactRoot : grant.invocation = request
    · simp [SourceAccountAuth.State.start, SourceAccountAuth.State.pushFrame,
        SourceAccountAuth.State.ofGrants, SourceAccountAuth.consumeFirst, Auth.Tracker.push,
        Auth.Tracker.extendMatch, Auth.nearestMatched, Auth.select, Auth.Invocation.withArgs, exactRoot]
    · simp only [SourceAccountAuth.State.start, SourceAccountAuth.State.pushFrame,
        SourceAccountAuth.State.ofGrants, List.map_cons] at ih ⊢
      simp [SourceAccountAuth.consumeFirst, Auth.Tracker.push, Auth.Tracker.extendMatch,
        Auth.nearestMatched, Auth.select, Auth.Invocation.withArgs, exactRoot]
      simpa [List.map_map, Function.comp_def, Auth.Tracker.push] using ih

theorem fresh_source_account_decision_matches (source payer : SourceAccountAuth.Account)
    (request : Auth.Invocation RuntimeVal) (grants : List (Auth.Tree RuntimeVal)) :
    (SourceAccountAuth.authorize (SourceAccountAuth.State.start source request grants) payer .current).map
      (fun _ => ()) = nativeRootSourceAccountDecision source payer request grants := by
  let initial := SourceAccountAuth.State.start source request grants
  have roots : SourceAccountAuth.allowNewRoot initial.trackers = true :=
    fresh_trackers_allow_roots request grants
  have inFrame : initial.frames.isEmpty = false := rfl
  have initialSource : initial.source = source := rfl
  by_cases same : payer = source
  · have auth : SourceAccountAuth.authorize initial payer .current =
        match SourceAccountAuth.consumeFirst true .current initial.trackers with
        | some trackers => .ok { initial with trackers }
        | none => .error .invalidAction := by
      simp [SourceAccountAuth.authorize, inFrame, initialSource, same, roots]
      rfl
    change (SourceAccountAuth.authorize initial payer .current).map (fun _ => ()) = _
    rw [auth]
    have noRoot := fresh_root_scan_none_iff (source := source) request grants
    change SourceAccountAuth.consumeFirst true .current initial.trackers = none ↔ _ at noRoot
    cases decision : SourceAccountAuth.consumeFirst true .current initial.trackers with
    | none =>
      have absent : ¬ ∃ grant ∈ grants, grant.invocation = request := by
        rintro ⟨grant, present, matched⟩
        exact (noRoot.mp decision grant present) matched
      simp [nativeRootSourceAccountDecision, absent, Except.map]
    | some _ =>
      have present : ∃ grant ∈ grants, grant.invocation = request := by
        by_contra absent
        have rejected := noRoot.mpr (by simpa only [not_exists, not_and] using absent)
        rw [decision] at rejected
        contradiction
      simp [nativeRootSourceAccountDecision, same, present, Except.map]
  · have denied := SourceAccountAuth.authorize_wrong_source
      (state := initial) (args := .current)
      (List.isEmpty_eq_false_iff.mp inFrame) (by rwa [initialSource])
    change (SourceAccountAuth.authorize initial payer .current).map (fun _ => ()) = _
    simp [nativeRootSourceAccountDecision, same, denied, Except.map]

/-- The fresh source-account root decision shared by Supply and Repay. -/
theorem fresh_source_account_denial_projects
    {state : SourceAccountAuth.State} {request : Auth.Invocation RuntimeVal}
    {source payer : SourceAccountAuth.Account} {grants : List (Auth.Tree RuntimeVal)}
    (fresh : state = SourceAccountAuth.State.ofGrants source grants)
    (denied : nativeRootSourceAccountDecision source payer request grants = .error .invalidAction) :
    SourceAccountAuth.authorize (state.pushFrame request) payer .current = .error .invalidAction := by
  have model := fresh_source_account_decision_matches source payer request grants
  rw [denied] at model
  rw [fresh]
  change SourceAccountAuth.authorize (SourceAccountAuth.State.start source request grants) payer .current =
    .error .invalidAction
  cases resolved : SourceAccountAuth.authorize
      (SourceAccountAuth.State.start source request grants) payer .current <;>
    simp_all [Except.map]

/-- The SDK Repay model and the extracted Rust entry both stop at the reviewed
native root decision. The model restores the whole entry state. The reviewed native error path
restores storage and suppresses publication of failed contract events.
Aeneas models the SDK's nonreturning auth operation as a supplied failure. -/
theorem native_repay_source_account_denial
    {controller nftAt call env before wire args payer source grants}
    (decoded : decodeRepayArgs before.objects wire = .ok args)
    (caller : args.caller = .account payer)
    (fresh : before.auth = SourceAccountAuth.State.ofGrants source grants)
    (denied : nativeRootSourceAccountDecision source payer (args.invocation controller) grants =
      .error .invalidAction) :
    invokePublicRepay controller nftAt call StellarAsset.authorize env before wire =
        .error (.boundary (.hostError 9 6)) ∧
      Transaction.step (invokePublicRepay controller nftAt call StellarAsset.authorize env)
        before wire = (.error (.boundary (.hostError 9 6)), before) ∧
      ∀ rustCaller rustPayments error,
        aeneas_soroban_shim.Address.require_auth rustCaller = Aeneas.Std.Result.fail error →
        controller_aeneas.positions.repay_entry.process_repay env rustCaller args.accountId rustPayments =
          Aeneas.Std.Result.fail error := by
  have deniedAuth := fresh_source_account_denial_projects fresh denied
  have rejected := source_account_rejection_rolls_back (controller := controller)
    (nftAt := nftAt) (call := call) (env := env) decoded (by
    simp [StellarAsset.authorize, PoolSupplyHost.pushAuthFrame, caller, deniedAuth, GuestAuth.authTrap,
      Except.mapError, Bind.bind, Except.bind])
  exact ⟨rejected.1, rejected.2, fun rustCaller rustPayments error rustAuth => by
    simp [controller_aeneas.positions.repay_entry.process_repay,
      controller_aeneas.risk.validation.entry_auth.require_authorized_caller, rustAuth]⟩

end LendingVerification.ControllerRepaySourceAccount
