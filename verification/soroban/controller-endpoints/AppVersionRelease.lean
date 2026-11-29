import AppVersionEndpoint
import PublicExportArity

namespace LendingController.AppVersionRelease

open SorobanLean.Wasm hiding Value
open SorobanLean.Host
open LendingSupply

def releaseHash : ContractTtl.Hash := 0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b

private def initializedChecked (wasm : Module) : Bool :=
  match VM.instantiate wasm with
  | .error _ => false
  | .ok inst =>
    decide (inst.globals[0]? = some (.i32 16384)) &&
      inst.memory.any fun memory =>
        decide (memory.bytes.size = 65536 ∧
          (Memory.loadU 32 4 memory.bytes 16776 0).toOption = some 6 ∧
          (SymbolCodec.newFromLinearMemory inst.memory 18029 10).toOption = some "AppVersion".toUTF8)

private def globalChecked (wasm : Module) : Bool :=
  wasm.globals[0]?.any fun global => global.mutable && decide (global.init.type = .i32)

private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

/-- All release checks consumed by the AppVersion endpoint theorem. -/
def controllerAppVersionReleaseChecked (artifact : LinkedLedger.Artifact 28) : Bool :=
  artifact.hash == releaseHash &&
  AppVersionRead.controllerAppVersionReadChecked artifact.loaded.core &&
  AppVersionKey.controllerAppVersionKeyChecked artifact.loaded.core &&
  PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.loaded.core &&
  SupplyFlashSymbol.controllerFlashSymbolChecked artifact.loaded.core &&
  SupplyFlashRecord.controllerFlashRecordChecked artifact.loaded.core &&
  BalanceRequest.controllerBalanceRequestsChecked artifact.loaded.core &&
  BalanceRequest.controllerBalanceVectorImportChecked artifact.loaded.core &&
  memoryExported artifact.loaded.core &&
  (LinkedLedger.link artifact.loaded.core).toOption.isSome &&
  (LinkedLedger.checkExport artifact.loaded.core "get_app_version" 0).toOption.isSome &&
  globalChecked artifact.loaded.core &&
  initializedChecked artifact.loaded.core

/-- An accepted linked artifact carries the exact release hash of its decoded bytes. -/
theorem checked_release_hash (artifact : LinkedLedger.Artifact 28)
    (checked : controllerAppVersionReleaseChecked artifact = true) :
    LinkedLedger.codeHash artifact.bytes = releaseHash := by
  simp only [controllerAppVersionReleaseChecked, Bool.and_eq_true] at checked
  rw [← artifact.hash_matches]
  exact beq_iff_eq.mp checked.1.1.1.1.1.1.1.1.1.1.1.1

private theorem ok_of_option {result : Except ε α} {value : α} (ok : result.toOption = some value) :
    result = .ok value := by
  cases result <;> simp_all [Except.toOption]

private theorem ok_unit_of_some {result : Except ε Unit} (ok : result.toOption.isSome = true) :
    result = .ok () := by
  cases result with
  | error err => simp [Except.toOption] at ok
  | ok value => cases value; rfl

private theorem checked_initialized {wasm : Module} (checked : initializedChecked wasm = true) :
    ∃ inst, (VM.instantiate wasm = .ok inst) ∧ inst.globals[0]? = some (.i32 16384) ∧
      ∃ memory, inst.memory = some memory ∧ memory.bytes.size = 65536 ∧
        Memory.loadU 32 4 memory.bytes 16776 0 = .ok 6 ∧
        SymbolCodec.newFromLinearMemory inst.memory 18029 10 = .ok "AppVersion".toUTF8 := by
  unfold initializedChecked at checked
  cases init : VM.instantiate wasm with
  | error err => simp [init] at checked
  | ok inst =>
    rw [init] at checked
    obtain ⟨stack, contents⟩ := Bool.and_eq_true_iff.mp checked
    refine ⟨inst, rfl, of_decide_eq_true stack, ?_⟩
    cases visible : inst.memory with
    | none => simp [visible] at contents
    | some memory =>
      simp only [visible, Option.any_some] at contents
      obtain ⟨size, descriptor, literal⟩ := of_decide_eq_true contents
      exact ⟨memory, rfl, size, ok_of_option descriptor, ok_of_option literal⟩

private theorem checked_global {wasm : Module} (checked : globalChecked wasm = true) :
    ∃ global, wasm.globals[0]? = some global ∧ global.mutable = true ∧ global.init.type = .i32 := by
  unfold globalChecked at checked
  cases found : wasm.globals[0]? with
  | none => simp [found] at checked
  | some global =>
    simp only [found, Option.any_some, Bool.and_eq_true] at checked
    exact ⟨global, rfl, checked.1, of_decide_eq_true checked.2⟩

def request (grants : List (Auth.Tree RuntimeVal)) : GuestLedger.Request :=
  ⟨"get_app_version", [], grants⟩

private theorem prepared (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (grants : List (Auth.Tree RuntimeVal)) :
    ∃ initial, GuestLedger.prepare ctx ledger.store (request grants) ledger.contractTtl ledger.classic =
      .ok (#[], initial) ∧ initial.objects = #[] ∧ initial.contractTtl = ledger.contractTtl ∧
      initial.store = GuestLedger.startStorageFrame ledger.store := by
  exact ⟨_, rfl, rfl, rfl, rfl⟩

private theorem resolves_pinned (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (registry : LinkedLedger.Registry 28) (artifact : LinkedLedger.Artifact 28) (initial : GuestLedger.State)
    (registryHit : registry.find? (·.hash == releaseHash) = some artifact)
    (initialTtl : initial.contractTtl = ledger.contractTtl)
    (instanceAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance ctx.contractId)) .readOnly = .ok ())
    (codeAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.code releaseHash)) .readOnly = .ok ())
    (instanceDeadline codeDeadline : Option UInt32)
    (instanceStored : ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) =
      some ⟨.instance (.wasm releaseHash), instanceDeadline⟩)
    (codeStored : ledger.contractTtl (ContractTtl.slot (.code releaseHash)) = some ⟨.wasmCode, codeDeadline⟩) :
    LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact) := by
  let references := GuestExecutableStorage.effectiveReferences initial.store initial.contractTtl
  have instanceFound : references (ContractTtl.slot (.instance ctx.contractId)) =
      some ⟨.instance (.wasm releaseHash), instanceDeadline⟩ := by
    change initial.contractTtl (ContractTtl.slot (.instance ctx.contractId)) = _
    exact initialTtl ▸ instanceStored
  have codeFound : references (ContractTtl.slot (.code releaseHash)) = some ⟨.wasmCode, codeDeadline⟩ := by
    change initial.contractTtl (ContractTtl.slot (.code releaseHash)) = _
    exact initialTtl ▸ codeStored
  have loadInstance := ContractTtl.load_instance_present ctx.ttlContext references ctx.contractId
    (.wasm releaseHash) instanceDeadline instanceAccess instanceFound
  have loadCode : Storage.getContractData ctx.ttlContext references .persistent (.code releaseHash) = .ok .wasmCode := by
    simp [Storage.get_contract_data_spec, codeAccess, Storage.valueAt, codeFound]
  simp [LinkedLedger.resolve, references, loadInstance, loadCode, registryHit, Bind.bind, Except.bind,
    Pure.pure, Except.pure, Except.mapError]

/-- Reconcile the two modeled executable-reference views after one absent-key
    read or two present-key reads, then commit the storage frame. -/
def normalizedLedger (ledger : GuestLedger.LedgerState) (hasVersion : Bool) : GuestLedger.LedgerState :=
  let store := GuestExecutableStorage.projectStorage ledger.contractTtl (GuestLedger.startStorageFrame ledger.store)
  let references := GuestExecutableStorage.projectReferences store ledger.contractTtl
  let finalStore := if hasVersion then GuestExecutableStorage.projectStorage references store else store
  let finalReferences := if hasVersion then GuestExecutableStorage.projectReferences finalStore references else references
  ⟨GuestLedger.commitStorageFrame finalStore, finalReferences, ledger.classic⟩

/-- Read normalization preserves each ordinary committed storage slot, including AppVersion. -/
theorem normalized_ordinary_slot (ledger : GuestLedger.LedgerState) (hasVersion : Bool)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (ordinary : GuestExecutableStorage.refOfSlot slot = none) :
    (normalizedLedger ledger hasVersion).store slot = ledger.store slot := by
  have unchanged := congrFun (GuestLedger.commit_untouched_storage ledger.store) slot
  change ((GuestLedger.startStorageFrame ledger.store) slot).map
    (fun entry => ⟨entry.value.value, entry.liveUntilLedger⟩) = ledger.store slot at unchanged
  cases hasVersion <;> simpa [normalizedLedger, GuestLedger.commitStorageFrame, ordinary] using unchanged

/-- Neither code nor instance TTL records change during these storage reads. -/
theorem normalized_pinned_entries (ledger : GuestLedger.LedgerState) (hasVersion : Bool) (id : Auth.ContractId) :
    (normalizedLedger ledger hasVersion).contractTtl (ContractTtl.slot (.code releaseHash)) =
      ledger.contractTtl (ContractTtl.slot (.code releaseHash)) ∧
    (normalizedLedger ledger hasVersion).contractTtl (ContractTtl.slot (.instance id)) =
      ledger.contractTtl (ContractTtl.slot (.instance id)) := by
  cases hasVersion <;> exact ⟨rfl, rfl⟩

/-- The exact pinned ordinary public getter and outer transaction. The ledger
    premises identify the registered release and an absent or typed AppVersion
    slot. The step cutoff is a Lean runner condition. -/
theorem pinned_controller_app_version
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (grants : List (Auth.Tree RuntimeVal))
    (artifact : LinkedLedger.Artifact 28) (accepted : controllerAppVersionReleaseChecked artifact = true)
    (registryHit : registry.find? (·.hash == releaseHash) = some artifact)
    (instanceAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance ctx.contractId)) .readOnly = .ok ())
    (codeAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.code releaseHash)) .readOnly = .ok ())
    (instanceDeadline codeDeadline : Option UInt32)
    (instanceStored : ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) =
      some ⟨.instance (.wasm releaseHash), instanceDeadline⟩)
    (codeStored : ledger.contractTtl (ContractTtl.slot (.code releaseHash)) = some ⟨.wasmCode, codeDeadline⟩)
    (value : Option (BitVec 32)) (deadline : Option UInt32)
    (stored : ledger.store (ctx.storage.slot .instance AppVersionRead.key) =
      value.map (fun version => ⟨.u32 version, deadline⟩)) :
    let call := request grants
    let result : GuestLedger.Invocation := ⟨.u32 (value.getD 1), #[]⟩
    let next := normalizedLedger ledger value.isSome
    ∃ count,
      (count ≤ fuel → LinkedLedger.runExport registry ctx fuel maxChildDepth ledger call = .ok (result, next) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger call = (.ok result, next)) ∧
      (fuel < count → LinkedLedger.runExport registry ctx fuel maxChildDepth ledger call = .error .outOfFuel ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger call = (.error .outOfFuel, ledger)) := by
  intro call result next
  simp only [controllerAppVersionReleaseChecked, Bool.and_eq_true] at accepted
  obtain ⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨_, getter⟩, key⟩, copy⟩, longSymbol⟩, vector⟩, balance⟩,
    imported⟩, memoryExport⟩, linked⟩, exported⟩, global⟩, initialized⟩ := accepted
  obtain ⟨globalDecl, foundGlobal, mutable, typed⟩ := checked_global global
  obtain ⟨inst, instantiated, stack, memory, visible, size, descriptor, literal⟩ := checked_initialized initialized
  obtain ⟨initial, preparation, objects, initialTtl, initialStore⟩ := prepared ctx ledger grants
  have room : initial.objects.size + 1 < 2^31 := by rw [objects]; decide
  have resolution := resolves_pinned ctx ledger registry artifact initial registryHit initialTtl instanceAccess codeAccess
    instanceDeadline codeDeadline instanceStored codeStored
  have validName : SymbolCodec.validateObject call.functionName.toUTF8 = .ok "get_app_version".toUTF8 := by rfl
  have endpoint := AppVersionEndpoint.loaded_app_version_linked_endpoint registry ctx fuel maxChildDepth
    ledger call artifact initial inst "get_app_version".toUTF8 getter key copy longSymbol vector balance imported
    memoryExport rfl validName preparation resolution (ok_unit_of_some linked) instantiated (ok_unit_of_some exported)
    globalDecl foundGlobal mutable typed stack memory visible size descriptor literal room value deadline stored
  have ledgerProjection :
      (let read := AppVersionEndpoint.normalizedReadState initial value
       (⟨GuestLedger.commitStorageFrame read.store, read.contractTtl, ledger.classic⟩ : GuestLedger.LedgerState)) = next := by
    have afterStore (state : GuestLedger.State) : (PauseStorage.afterRead state).store =
        GuestExecutableStorage.projectStorage state.contractTtl state.store := rfl
    have afterTtl (state : GuestLedger.State) : (PauseStorage.afterRead state).contractTtl =
        GuestExecutableStorage.projectReferences (GuestExecutableStorage.projectStorage state.contractTtl state.store)
          state.contractTtl := rfl
    cases value <;> simp [next, normalizedLedger, AppVersionEndpoint.normalizedReadState,
      afterStore, afterTtl, initialStore, initialTtl]
  dsimp only at endpoint ledgerProjection
  rw [ledgerProjection] at endpoint
  exact endpoint

/-- The pinned public getter rejects a row whose valid wire has the wrong tag. -/
theorem pinned_controller_app_version_wrong_tag
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (grants : List (Auth.Tree RuntimeVal))
    (artifact : LinkedLedger.Artifact 28) (accepted : controllerAppVersionReleaseChecked artifact = true)
    (registryHit : registry.find? (·.hash == releaseHash) = some artifact)
    (instanceAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance ctx.contractId)) .readOnly = .ok ())
    (codeAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.code releaseHash)) .readOnly = .ok ())
    (instanceDeadline codeDeadline : Option UInt32)
    (instanceStored : ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) =
      some ⟨.instance (.wasm releaseHash), instanceDeadline⟩)
    (codeStored : ledger.contractTtl (ContractTtl.slot (.code releaseHash)) = some ⟨.wasmCode, codeDeadline⟩)
    (value : RuntimeVal) (deadline : Option UInt32)
    (stored : ledger.store (ctx.storage.slot .instance AppVersionRead.key) = some ⟨value, deadline⟩)
    (wire : BitVec 64) (objects : GuestObjects.Table)
    (marshal : GuestInt256.encode (AppVersionKey.appVersionKeyObjects #[]) value = .ok (wire, objects))
    (wrongTag : wire &&& 255 ≠ 4) :
    let call := request grants
    ∃ count,
      (count ≤ fuel → LinkedLedger.runExport registry ctx fuel maxChildDepth ledger call = .error (.hostError 1 6) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger call =
          (.error (.hostError 1 6), ledger)) ∧
      (fuel < count → LinkedLedger.runExport registry ctx fuel maxChildDepth ledger call = .error .outOfFuel ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger call =
          (.error .outOfFuel, ledger)) := by
  intro call
  simp only [controllerAppVersionReleaseChecked, Bool.and_eq_true] at accepted
  obtain ⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨_, getter⟩, key⟩, copy⟩, longSymbol⟩, vector⟩, balance⟩,
    imported⟩, memoryExport⟩, linked⟩, exported⟩, global⟩, initialized⟩ := accepted
  obtain ⟨globalDecl, foundGlobal, mutable, typed⟩ := checked_global global
  obtain ⟨inst, instantiated, stack, memory, visible, size, descriptor, literal⟩ := checked_initialized initialized
  obtain ⟨initial, preparation, empty, initialTtl, _⟩ := prepared ctx ledger grants
  have room : initial.objects.size + 1 < 2^31 := by rw [empty]; decide
  have resolution := resolves_pinned ctx ledger registry artifact initial registryHit initialTtl instanceAccess codeAccess
    instanceDeadline codeDeadline instanceStored codeStored
  have validName : SymbolCodec.validateObject call.functionName.toUTF8 = .ok "get_app_version".toUTF8 := by rfl
  have encoded : GuestInt256.encode (AppVersionKey.appVersionKeyObjects initial.objects) value = .ok (wire, objects) := by
    rwa [empty]
  exact AppVersionEndpoint.loaded_app_version_linked_wrong_tag registry ctx fuel maxChildDepth
    ledger call artifact initial inst "get_app_version".toUTF8 getter key copy longSymbol vector balance imported
    memoryExport rfl validName preparation resolution (ok_unit_of_some linked) instantiated (ok_unit_of_some exported)
    globalDecl foundGlobal mutable typed stack memory visible size descriptor literal room value deadline stored
    wire objects encoded wrongTag

/-- The pinned getter rejects all nonzero prepared arities before entering Wasm. -/
theorem pinned_controller_app_version_wrong_arity
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (grants : List (Auth.Tree RuntimeVal))
    (artifact : LinkedLedger.Artifact 28) (accepted : controllerAppVersionReleaseChecked artifact = true)
    (registryHit : registry.find? (·.hash == releaseHash) = some artifact)
    (instanceAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance ctx.contractId)) .readOnly = .ok ())
    (codeAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.code releaseHash)) .readOnly = .ok ())
    (instanceDeadline codeDeadline : Option UInt32)
    (instanceStored : ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) =
      some ⟨.instance (.wasm releaseHash), instanceDeadline⟩)
    (codeStored : ledger.contractTtl (ContractTtl.slot (.code releaseHash)) = some ⟨.wasmCode, codeDeadline⟩)
    (args : List RuntimeVal) (argv : Array SorobanLean.Wasm.Value) (objects : GuestObjects.Table)
    (encoded : GuestLedger.encodeArgs args = .ok (argv, objects)) (nonzero : 0 < args.length) :
    let call : GuestLedger.Request := ⟨"get_app_version", args, grants⟩
    let trap := Trap.hostError 1 (if 32 < args.length then 2 else 9)
    LinkedLedger.runExport registry ctx fuel maxChildDepth ledger call = .error trap ∧
      Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger call = (.error trap, ledger) := by
  intro call trap
  simp only [controllerAppVersionReleaseChecked, Bool.and_eq_true] at accepted
  have admitted : LinkedLedger.checkExport artifact.loaded.core "get_app_version" 0 = .ok () :=
    ok_unit_of_some accepted.1.1.2
  have linked : LinkedLedger.link artifact.loaded.core = .ok () := ok_unit_of_some accepted.1.1.1.2
  obtain ⟨inst, instantiated, _⟩ := checked_initialized accepted.2
  have argumentCount := LendingVerification.PublicExportArity.encoded_size args argv objects encoded
  let initial : GuestLedger.State :=
    ⟨GuestLedger.startStorageFrame ledger.store,
      SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, "get_app_version", args⟩ grants,
      objects, ledger.contractTtl, #[], ctx.initialPrng, none, [], ledger.classic, [], none⟩
  have preparation : GuestLedger.prepare ctx ledger.store call ledger.contractTtl ledger.classic = .ok (argv, initial) := by
    simp [GuestLedger.prepare, call, encoded, initial, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have resolution := resolves_pinned ctx ledger registry artifact initial registryHit rfl instanceAccess codeAccess
    instanceDeadline codeDeadline instanceStored codeStored
  have rejected : LinkedLedger.checkExport artifact.loaded.core "get_app_version" argv.size = .error trap := by
    rw [argumentCount]
    exact LendingVerification.PublicExportArity.checked_zero_rejects_positive
      artifact.loaded.core "get_app_version" args.length admitted nonzero
  have failed := LendingVerification.PublicExportArity.public_preflight_error_result
    registry ctx fuel maxChildDepth ledger call artifact argv initial inst "get_app_version".toUTF8 trap
    rfl (by change "get_app_version".startsWith "__" = false; rw [String.startsWith_string_eq_false_iff]; decide) preparation resolution linked instantiated rejected
  exact ⟨failed, Transaction.step_error _ _ _ _ failed⟩

end LendingController.AppVersionRelease

#audit_soroban_theorem LendingController.AppVersionRelease.pinned_controller_app_version

#audit_soroban_theorem LendingController.AppVersionRelease.normalized_ordinary_slot

#audit_soroban_theorem LendingController.AppVersionRelease.normalized_pinned_entries

#audit_soroban_theorem LendingController.AppVersionRelease.checked_release_hash

#audit_soroban_theorem LendingController.AppVersionRelease.pinned_controller_app_version_wrong_tag

#audit_soroban_theorem LendingController.AppVersionRelease.pinned_controller_app_version_wrong_arity
