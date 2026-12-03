import PoolSupplyHost
import SourceBranches.PoolOwnerAdmission

open Aeneas Aeneas.Std pool_aeneas SorobanLean.Host
open LendingVerification.PoolSupplyHost

namespace LendingVerification.PoolOwnerAuthorization

private theorem consumes_no_matching_tracker
    {trackers : List (Auth.Tracker RuntimeVal)} {allowRoot : Bool}
    (noMatch : ∀ tracker ∈ trackers, tracker.extendMatch allowRoot .current = none) :
    SourceAccountAuth.consumeFirst allowRoot .current trackers = none := by
  induction trackers with
  | nil => rfl
  | cons tracker rest ih =>
    rw [SourceAccountAuth.consumeFirst, noMatch tracker (by simp)]
    rw [ih (fun remaining member => noMatch remaining (List.mem_cons_of_mem _ member))]
    rfl

/-- A fresh SourceAccount call rejects the wrong source principal and any
grant list without a root matching the full current invocation. -/
theorem source_account_denied (source owner : SourceAccountAuth.Account)
    (invocation : Auth.Invocation RuntimeVal) (grants : List (Auth.Tree RuntimeVal))
    (denial : owner ≠ source ∨ ∀ grant ∈ grants, grant.invocation ≠ invocation) :
    SourceAccountAuth.authorize (SourceAccountAuth.State.start source invocation grants)
      owner .current = .error .invalidAction := by
  let started := SourceAccountAuth.State.start source invocation grants
  change SourceAccountAuth.authorize started owner .current = _
  rcases denial with wrongSource | wrongRoots
  · apply SourceAccountAuth.authorize_wrong_source
    · simp [started, SourceAccountAuth.State.start, SourceAccountAuth.State.pushFrame]
    · exact wrongSource
  · have noMatch : SourceAccountAuth.consumeFirst
        (SourceAccountAuth.allowNewRoot started.trackers) .current started.trackers = none := by
      apply consumes_no_matching_tracker
      intro tracker member
      simp only [started, SourceAccountAuth.State.start, SourceAccountAuth.State.pushFrame,
        SourceAccountAuth.State.ofGrants, List.mem_map, List.map_map,
        Function.comp_def] at member
      obtain ⟨grant, present, rfl⟩ := member
      simp [Auth.Tracker.push, Auth.Tracker.extendMatch, Auth.nearestMatched, Auth.select,
        Auth.Invocation.withArgs, wrongRoots grant present]
    have frame : started.frames = [invocation] := rfl
    simp [SourceAccountAuth.authorize, frame, noMatch]

/-- At the shared reached owner prelude, decode the stored address through
the same guest object allocation and derive the exact Host Auth/InvalidAction
from credentials. An empty grant list satisfies the nonmatching-root case. -/
theorem authorize_owner_fresh_source_denied {ctx store objects source owner invocation grants}
    (stored : Storage.getContractData ctx store .instance poolOwnerKey = .ok (.address owner))
    (capacity : objects.size < 2^31)
    (denial : owner ≠ source ∨ ∀ grant ∈ grants, grant.invocation ≠ invocation) :
    authorizeOwner ctx store ⟨SourceAccountAuth.State.start source invocation grants, objects⟩ =
      .error (.hostError 9 6) := by
  let object := GuestObjects.Object.scalar (.address owner)
  let wire := GuestObjects.reference objects.size object.tag
  let encoded := objects.push object
  have room : objects.size < 2147483648 := capacity
  have encoding : GuestInt256.encode objects (.address owner) = .ok (wire, encoded) := by
    simp [GuestInt256.encode, GuestObjects.encode, GuestObjects.alloc, room, wire, encoded, object]
  have decoded : GuestObjects.readAccount encoded wire = .ok owner := by
    have lookup := GuestObjects.alloc_lookup objects object capacity
    change GuestObjects.lookup encoded wire = .ok object at lookup
    simp [GuestObjects.readAccount, lookup, object, Bind.bind, Except.bind, Pure.pure, Except.pure]
  exact authorize_owner_source_account_denied stored encoding decoded
    (source_account_denied source owner invocation grants denial)

/-- The generated owner prelude with its one SDK authorization method
supplied as a function. The actual generated definition uses the opaque SDK
method at that call site. -/
def sourceOwnerPrelude (env : aeneas_pool_shim.Env)
    (check : aeneas_pool_shim.Address → Result Unit) : Result aeneas_pool_shim.Address := do
  let stored ← ownable.get_owner env
  match stored with
  | none => Result.fail .panic
  | some owner =>
    check owner
    Result.ok owner

theorem generated_owner_prelude (env : aeneas_pool_shim.Env) :
    ownable.enforce_owner_auth env =
      sourceOwnerPrelude env aeneas_pool_shim.Address.require_auth := rfl

/-- To link the actual generated prelude it suffices to refine the one
opaque SDK call for the observed owner, independently of the body. -/
theorem generated_owner_prelude_at_owner {env handle}
    (sourceOwner : env.owner = Result.ok (some handle))
    (check : aeneas_pool_shim.Address → Result Unit)
    (linked : aeneas_pool_shim.Address.require_auth handle = check handle) :
    ownable.enforce_owner_auth env = sourceOwnerPrelude env check := by
  have read := (SourceBranches.PoolOwnerAdmission.owner_prelude env).1.trans sourceOwner
  simp [generated_owner_prelude, sourceOwnerPrelude, read, linked]

/-- Aeneas has no Host error fields. The adapter projects an observed Host
error to source abort while the Host theorem retains its specific trap. -/
def projectedAuth : Except SorobanLean.Wasm.Trap GuestAuth.State → Result Unit
  | .error _ => Result.fail .panic
  | .ok _ => Result.ok ()

private theorem require_stored_owner_denied {ctx store objects source owner invocation grants}
    (stored : Storage.getContractData ctx store .instance poolOwnerKey = .ok (.address owner))
    (failure : authorizeOwner ctx store ⟨SourceAccountAuth.State.start source invocation grants, objects⟩ =
      .error (.hostError 9 6)) :
    requirePoolOwner ⟨SourceAccountAuth.State.start source invocation grants, objects⟩
      (some (.address owner)) = .error (.hostError 9 6) := by
  simpa [authorizeOwner, read_pool_owner_present stored, Bind.bind, Except.bind] using failure

/-- Connect the exact Host denial to the source prelude with the decoded owner
and the Host implementation of the single opaque SDK method. Both admitted
bodies remain abstract, and the proof starts after public argument decoding. -/
theorem denied_owner_stops_host_and_source {ctx store objects source owner invocation grants env handle}
    (address : aeneas_pool_shim.Address → RuntimeVal)
    (sameOwner : address handle = .address owner)
    (sourceOwner : env.owner = Result.ok (some handle))
    (stored : Storage.getContractData ctx store .instance poolOwnerKey = .ok (.address owner))
    (capacity : objects.size < 2^31)
    (denial : owner ≠ source ∨ ∀ grant ∈ grants, grant.invocation ≠ invocation)
    (hostBody : GuestAuth.State → Except SorobanLean.Wasm.Trap Unit)
    (sourceBody : aeneas_pool_shim.Address → Result Unit) :
    let state : GuestAuth.State := ⟨SourceAccountAuth.State.start source invocation grants, objects⟩
    (do
      let entered ← authorizeOwner ctx store state
      hostBody entered) = .error (.hostError 9 6) ∧
    (do
      let authorized ← sourceOwnerPrelude env (fun candidate =>
        projectedAuth (requirePoolOwner state (some (address candidate))))
      sourceBody authorized) = Result.fail .panic := by
  dsimp only
  have exactFailure := authorize_owner_fresh_source_denied stored capacity denial
  have sdkFailure := require_stored_owner_denied stored exactFailure
  have typedRead := (SourceBranches.PoolOwnerAdmission.owner_prelude env).1.trans sourceOwner
  exact ⟨by simp [exactFailure, Bind.bind, Except.bind],
    by simp [sourceOwnerPrelude, typedRead, sameOwner, sdkFailure, projectedAuth]⟩

/-- Refine the generated SDK authorization call at the decoded owner with
fresh source-account authorization. The Host returns Auth/InvalidAction
and the generated prelude aborts before the operation. -/
theorem fresh_source_denial_at_generated_owner
    {ctx store objects source owner invocation grants env handle}
    (address : aeneas_pool_shim.Address → RuntimeVal)
    (sameOwner : address handle = .address owner)
    (sourceOwner : env.owner = Result.ok (some handle))
    (stored : Storage.getContractData ctx store .instance poolOwnerKey = .ok (.address owner))
    (capacity : objects.size < 2^31)
    (denial : owner ≠ source ∨ ∀ grant ∈ grants, grant.invocation ≠ invocation)
    (linked : aeneas_pool_shim.Address.require_auth handle =
      projectedAuth (requirePoolOwner
        ⟨SourceAccountAuth.State.start source invocation grants, objects⟩
        (some (address handle)))) :
    authorizeOwner ctx store ⟨SourceAccountAuth.State.start source invocation grants, objects⟩ =
      .error (.hostError 9 6) ∧ ownable.enforce_owner_auth env = Result.fail .panic := by
  have hostFailure := authorize_owner_fresh_source_denied stored capacity denial
  have sdkFailure := require_stored_owner_denied stored hostFailure
  refine ⟨hostFailure, SourceBranches.PoolOwnerAdmission.owner_denial_propagates env handle
    .panic sourceOwner ?_⟩
  simp [linked, sameOwner, sdkFailure, projectedAuth]

end LendingVerification.PoolOwnerAuthorization
