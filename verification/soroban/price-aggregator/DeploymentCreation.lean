import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingPriceAggregator.DeploymentCreation

open SorobanLean.Host SorobanLean.Wasm

def ownerValue : StrKey.Address → RuntimeVal
  | .account id => .address id
  | .contract id => .contractAddress id

def request (deployer : SourceAccountAuth.Account) (salt : BitVec 256)
    (artifact : LinkedLedger.Artifact 28) (owner : StrKey.Address) : ContractCreation.Request :=
  ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, [ownerValue owner]⟩

def sourceGrant (creation : ContractCreation.Request) (deployer : SourceAccountAuth.Account) :
    Auth.Tree RuntimeVal :=
  .node (CreationAuth.frame creation (.account deployer)) []

def initial (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (grants : List (Auth.Tree RuntimeVal)) : GuestLedger.State :=
  { store := GuestLedger.startStorageFrame ledger.store
    auth := SourceAccountAuth.State.ofGrants ctx.source grants
    objects := #[]
    contractTtl := ledger.contractTtl
    events := #[]
    prngBase := ctx.initialPrng
    prngFrame := none
    classic := ledger.classic }

private def finish (result : Except Trap RuntimeVal × GuestLedger.State) :
    Except Trap (GuestLedger.Invocation × GuestLedger.LedgerState) := do
  let (outcome, next) := result
  let value ← outcome
  return (⟨value, next.events⟩, ⟨GuestLedger.commitStorageFrame next.store,
    next.contractTtl, next.classic⟩)

private theorem public_create (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (ledger : GuestLedger.LedgerState) (creation : ContractCreation.Request)
    (grants : List (Auth.Tree RuntimeVal)) :
    LinkedLedger.runHostFunction registry ctx fuel depth ledger (.createContractV2 creation grants) =
      finish (LinkedLedger.deploy ctx (LinkedLedger.runChild registry ctx fuel depth)
        (initial ctx ledger grants) creation) := rfl

private theorem stage_via_authority (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (creation : ContractCreation.Request) :
    LinkedLedger.stageCreation ctx state creation = (do
      let auth ← CreationAuth.authorize state.auth creation
      let some info := ctx.ledgerInfo | throw (Trap.hostError 2 7)
      let refs := GuestExecutableStorage.effectiveReferences state.store state.contractTtl
      let (id, ttl) ← ContractCreation.stage info.networkId ctx.ttlContext refs creation
      return (id, { state with auth, contractTtl := ttl })) := by
  change (do
    let authorized ← (do return { state with auth := ← CreationAuth.authorize state.auth creation } :
      Except Trap GuestLedger.State)
    let some info := ctx.ledgerInfo | throw (Trap.hostError 2 7)
    let refs := GuestExecutableStorage.effectiveReferences authorized.store authorized.contractTtl
    let (id, ttl) ← ContractCreation.stage info.networkId ctx.ttlContext refs creation
    return (id, { authorized with contractTtl := ttl })) = _
  generalize CreationAuth.authorize state.auth creation = verdict
  cases verdict <;> rfl

private theorem no_matching_root
    (invocation : Auth.Invocation RuntimeVal) (grants : List (Auth.Tree RuntimeVal))
    (mismatch : ∀ grant ∈ grants, grant.invocation ≠ invocation) :
    SourceAccountAuth.consumeFirst true .current
      (grants.map fun grant => ({ root := grant } : Auth.Tracker RuntimeVal).push invocation) =
      none := by
  induction grants with
  | nil => rfl
  | cons grant rest ih =>
    have mismatchFirst := mismatch grant (by simp)
    have mismatchRest : ∀ tree ∈ rest, tree.invocation ≠ invocation :=
      fun tree mem => mismatch tree (List.mem_cons_of_mem _ mem)
    simp [SourceAccountAuth.consumeFirst, Auth.Tracker.push, Auth.Tracker.extendMatch,
      Auth.nearestMatched, Auth.select, Auth.Invocation.withArgs, mismatchFirst]
    exact ih mismatchRest

/-- A fresh source-account creation frame can only consume a grant at its
    root, with the exact deployer, salt, executable, and constructor vector. -/
theorem account_creation_without_matching_grant
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (ledger : GuestLedger.LedgerState) (deployer : SourceAccountAuth.Account)
    (salt : BitVec 256) (artifact : LinkedLedger.Artifact 28) (args : List RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal))
    (mismatch : ∀ grant ∈ grants, grant.invocation ≠ CreationAuth.frame
      ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, args⟩ (.account deployer)) :
    Transaction.step (LinkedLedger.runHostFunction registry ctx fuel depth) ledger
      (.createContractV2 ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, args⟩ grants) =
        (.error (.hostError 9 6), ledger) := by
  let creation : ContractCreation.Request :=
    ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, args⟩
  let inv := CreationAuth.frame creation (.account deployer)
  let state := SourceAccountAuth.State.start ctx.source inv grants
  have canStart : SourceAccountAuth.allowNewRoot state.trackers = true := by
    simp [state, SourceAccountAuth.State.start, SourceAccountAuth.State.ofGrants,
      SourceAccountAuth.State.pushFrame, SourceAccountAuth.allowNewRoot,
      SourceAccountAuth.blocksNewRoot, Auth.Tracker.push]
  have unmatched : SourceAccountAuth.consumeFirst true .current state.trackers = none := by
    simpa [state, SourceAccountAuth.State.start, SourceAccountAuth.State.ofGrants,
      SourceAccountAuth.State.pushFrame, List.map_map, Function.comp_def] using
      no_matching_root inv grants mismatch
  have inFrame : state.frames.isEmpty = false := rfl
  have denied : SourceAccountAuth.authorize state deployer .current = .error .invalidAction := by
    simp [SourceAccountAuth.authorize, inFrame, canStart, unmatched]
  have authDenied : CreationAuth.authorize (initial ctx ledger grants).auth creation =
      .error (.hostError 9 6) := by
    change (SourceAccountAuth.authorize state deployer .current).mapError GuestAuth.authTrap = _
    rw [denied]
    rfl
  apply Transaction.step_error
  rw [public_create]
  change finish (LinkedLedger.deploy ctx (LinkedLedger.runChild registry ctx fuel depth)
    (initial ctx ledger grants) creation) = _
  simp [LinkedLedger.deploy, stage_via_authority, authDenied, finish, Bind.bind, Except.bind]

theorem account_creation_without_grant (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (ledger : GuestLedger.LedgerState) (deployer : SourceAccountAuth.Account)
    (salt : BitVec 256) (artifact : LinkedLedger.Artifact 28) (args : List RuntimeVal) :
    Transaction.step (LinkedLedger.runHostFunction registry ctx fuel depth) ledger
      (.createContractV2 ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, args⟩ []) =
        (.error (.hostError 9 6), ledger) :=
  account_creation_without_matching_grant registry ctx fuel depth ledger deployer salt artifact args []
    (by simp)

theorem no_deployer_grant (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (ledger : GuestLedger.LedgerState) (deployer : SourceAccountAuth.Account)
    (salt : BitVec 256) (artifact : LinkedLedger.Artifact 28) (owner : StrKey.Address) :
    Transaction.step (LinkedLedger.runHostFunction registry ctx fuel depth) ledger
      (.createContractV2 (request deployer salt artifact owner) []) =
        (.error (.hostError 9 6), ledger) :=
  account_creation_without_grant registry ctx fuel depth ledger deployer salt artifact [ownerValue owner]

/-- A fresh source-account grant matches the complete creation frame, including
    the executable, salt, and the proposed owner's address. -/
private theorem source_grant_consumed (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (deployer : SourceAccountAuth.Account) (salt : BitVec 256)
    (artifact : LinkedLedger.Artifact 28) (owner : StrKey.Address) (source : ctx.source = deployer) :
    let creation := request deployer salt artifact owner
    let frame := CreationAuth.frame creation (.account deployer)
    let grant := sourceGrant creation deployer
    CreationAuth.authorize (initial ctx ledger [grant]).auth creation =
      .ok { source := deployer, frames := [frame], trackers :=
        [{ root := grant, consumed := [[]], frames := [⟨frame, some []⟩] }] } := by
  simp [sourceGrant, CreationAuth.authorize, ContractCreation.Request.deployer, request,
    initial, source, SourceAccountAuth.State.ofGrants, SourceAccountAuth.State.pushFrame,
    SourceAccountAuth.authorize, SourceAccountAuth.consumeFirst, SourceAccountAuth.allowNewRoot,
    SourceAccountAuth.blocksNewRoot, Auth.Tracker.push, Auth.Tracker.extendMatch, Auth.select,
    Auth.nearestMatched, Auth.Invocation.withArgs, Auth.Tree.invocation, Except.mapError]

/-- A properly authorized creation stages a fresh instance and frame, using
    only the admitted code and the instance's read-write footprint entry. -/
theorem source_account_stage (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (deployer : SourceAccountAuth.Account) (salt : BitVec 256)
    (artifact : LinkedLedger.Artifact 28) (owner : StrKey.Address) (info : LedgerContext.Info)
    (source : ctx.source = deployer) (metadata : ctx.ledgerInfo = some info)
    (writable : Storage.enforce ctx.ttlContext
      (ContractTtl.slot (.instance (ContractId.derive info.networkId
        (.fromAddress (.account deployer) salt)))) .readWrite = .ok ())
    (fresh : (GuestExecutableStorage.effectiveReferences (GuestLedger.startStorageFrame ledger.store)
      ledger.contractTtl) (ContractTtl.slot (.instance (ContractId.derive info.networkId
        (.fromAddress (.account deployer) salt)))) = none)
    (executablePresent : ContractCreation.executablePresent ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences (GuestLedger.startStorageFrame ledger.store)
        ledger.contractTtl) (.wasm artifact.hash) = .ok true) :
    let creation := request deployer salt artifact owner
    let frame := CreationAuth.frame creation (.account deployer)
    let grant := sourceGrant creation deployer
    let id := ContractId.derive info.networkId creation.preimage
    let refs := GuestExecutableStorage.effectiveReferences
      (GuestLedger.startStorageFrame ledger.store) ledger.contractTtl
    let ttl := Storage.updateSlot refs (ContractTtl.slot (.instance id))
      (some ⟨.instance creation.executable, some ctx.ttlContext.persistentMinLiveUntil⟩)
    LinkedLedger.stageCreation ctx (initial ctx ledger [grant]) creation =
      .ok (id, { initial ctx ledger [grant] with
        auth := { source := deployer, frames := [frame], trackers :=
          [{ root := grant, consumed := [[]], frames := [⟨frame, some []⟩] }] },
        contractTtl := ttl }) := by
  dsimp only
  let creation := request deployer salt artifact owner
  let refs := GuestExecutableStorage.effectiveReferences (GuestLedger.startStorageFrame ledger.store)
    ledger.contractTtl
  let id := ContractId.derive info.networkId creation.preimage
  let slot := ContractTtl.slot (.instance id)
  let next := Storage.updateSlot refs slot
    (some ⟨.instance creation.executable, some ctx.ttlContext.persistentMinLiveUntil⟩)
  change Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance id)) .readWrite = .ok () at writable
  change refs (ContractTtl.slot (.instance id)) = none at fresh
  have absent : Storage.hasContractData ctx.ttlContext refs .persistent (.instance id) = .ok false := by
    rw [Storage.has_contract_data_spec, ContractTtl.context_slot,
      Storage.enforce_read_of_write _ _ writable]
    simp [Storage.valueAt, fresh, Except.map]
  have write : Storage.putContractData ctx.ttlContext refs .persistent (.instance id)
      (.instance creation.executable) = .ok next := by
    rw [Storage.put_contract_data_spec, ContractTtl.context_slot, writable]
    simp [fresh, next, slot, Storage.Context.ttlForNewEntry]
  have shape : ContractCreation.compatible creation.preimage creation.executable = true := rfl
  have staged : ContractCreation.stage info.networkId ctx.ttlContext refs creation = .ok (id, next) := by
    change (do
      unless ContractCreation.compatible creation.preimage creation.executable do
        throw (Trap.hostError 8 2)
      if ← (Storage.hasContractData ctx.ttlContext refs .persistent (.instance id)).mapError
          GuestStorage.errorTrap then throw (Trap.hostError 3 4)
      unless ← ContractCreation.executablePresent ctx.ttlContext refs creation.executable do
        throw (Trap.hostError 3 3)
      let ttl ← (Storage.putContractData ctx.ttlContext refs .persistent (.instance id)
        (.instance creation.executable)).mapError GuestStorage.errorTrap
      return (id, ttl)) = .ok (id, next)
    have present : ContractCreation.executablePresent ctx.ttlContext refs creation.executable =
        .ok true := executablePresent
    simp [shape, absent, present, write, Bind.bind, Except.bind, Except.mapError]
    rfl
  rw [stage_via_authority, source_grant_consumed _ _ _ _ _ _ source]
  have stagedExact : ContractCreation.stage info.networkId ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences (GuestLedger.startStorageFrame ledger.store)
        ledger.contractTtl) (request deployer salt artifact owner) = .ok (id, next) := staged
  simp only [metadata, initial, Bind.bind, Except.bind, stagedExact]
  rfl

/-- Once the linked Wasm constructor has returned void, public creation returns
    the derived address and commits that child frame's storage, TTL, and events. -/
theorem commits_void_constructor (registry : LinkedLedger.Registry 28)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (ledger : GuestLedger.LedgerState)
    (deployer : SourceAccountAuth.Account) (salt : BitVec 256) (owner : StrKey.Address)
    (artifact : LinkedLedger.Artifact 28) (id : Auth.ContractId)
    (staged next : GuestLedger.State)
    (prepared : LinkedLedger.stageCreation ctx
      (initial ctx ledger [sourceGrant (request deployer salt artifact owner) deployer])
      (request deployer salt artifact owner) = .ok (id, staged))
    (child : LinkedLedger.runChild registry ctx fuel depth
      ⟨id, "__constructor", [ownerValue owner]⟩ staged = (.ok .void, next)) :
    LinkedLedger.runHostFunction registry ctx fuel depth ledger
      (.createContractV2 (request deployer salt artifact owner)
        [sourceGrant (request deployer salt artifact owner) deployer]) =
      .ok (⟨.contractAddress id, next.events⟩,
        ⟨GuestLedger.commitStorageFrame next.store, next.contractTtl, next.classic⟩) := by
  rw [public_create, LinkedLedger.successful_constructor_commits _ _ _ _ _ _
    id (.account deployer) salt rfl prepared child]
  rfl

/-- A recoverable failure in the actual linked child returns Context/InvalidAction
    and rolls back the outer public creation, even after the instance was staged. -/
theorem recoverable_constructor_failure_rolls_back (registry : LinkedLedger.Registry 28)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (ledger : GuestLedger.LedgerState)
    (deployer : SourceAccountAuth.Account) (salt : BitVec 256)
    (artifact : LinkedLedger.Artifact 28) (args : List RuntimeVal) (id : Auth.ContractId)
    (staged next : GuestLedger.State) (failure : Trap)
    (prepared : LinkedLedger.stageCreation ctx
      (initial ctx ledger [sourceGrant ⟨.fromAddress (.account deployer) salt,
        .wasm artifact.hash, args⟩ deployer])
      ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, args⟩ = .ok (id, staged))
    (child : LinkedLedger.runChild registry ctx fuel depth
      ⟨id, "__constructor", args⟩ staged = (.error failure, next))
    (recoverable : (GuestCall.recoveryCode failure).isSome = true) :
    let creation : ContractCreation.Request :=
      ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, args⟩
    Transaction.step (LinkedLedger.runHostFunction registry ctx fuel depth) ledger
      (.createContractV2 creation [sourceGrant creation deployer]) =
      (.error (.hostError 2 6), ledger) := by
  dsimp only
  apply Transaction.step_error
  rw [public_create, LinkedLedger.failed_constructor_restores_state _ _ _ _ _
    id (.account deployer) salt failure next rfl prepared child]
  simp [finish, LinkedLedger.constructorTrap, recoverable, GuestCall.invalidAction,
    Bind.bind, Except.bind]

end LendingPriceAggregator.DeploymentCreation

#audit_soroban_theorem LendingPriceAggregator.DeploymentCreation.account_creation_without_matching_grant
#audit_soroban_theorem LendingPriceAggregator.DeploymentCreation.account_creation_without_grant
#audit_soroban_theorem LendingPriceAggregator.DeploymentCreation.no_deployer_grant

#audit_soroban_theorem LendingPriceAggregator.DeploymentCreation.source_account_stage
#audit_soroban_theorem LendingPriceAggregator.DeploymentCreation.commits_void_constructor
#audit_soroban_theorem LendingPriceAggregator.DeploymentCreation.recoverable_constructor_failure_rolls_back
