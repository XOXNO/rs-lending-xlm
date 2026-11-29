import ContractError

namespace LendingVerification.PoolReservesMissing

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev frame := @ReceiptSubtraction.frame

private def stateKey (market : RuntimeVal) : RuntimeVal :=
  .vector [.symbol "State".toUTF8, market]

private def hasImport : Import := ⟨"l", "0", 1⟩

private def hasType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def presenceType : FuncType := ⟨#[.i64, .i64], some .i32⟩

private def presenceBody : List Instr :=
  [.localGet 0, .localGet 1, .call 25, .const (.i64 1), .numeric (.rel .i64 .eq)]

-- The pinned foundation's permissive wire theorem does not expose the actual
-- validated persistent path. Open these definitions only for the bridge.
open Lean Elab Tactic in
local macro "unfold_has_dispatch" : tactic => do
  let moduleName := `SorobanLean.Host.GuestStorage
  let privateName := Name.num (`_private ++ moduleName) 0 ++ moduleName
  let id := fun name => mkIdent (Name.str privateName name)
  let op := id "operation"
  let invoke := id "invokeOperation"
  let exec := id "execute"
  let validate := id "validateLedgerKey"
  `(tactic| unfold GuestStorage.invokeStorageValidated $op $invoke $exec $validate)

private def observedState (state : GuestLedger.State) : GuestLedger.State :=
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  { state with
    store := store
    contractTtl := GuestExecutableStorage.projectReferences store state.contractTtl }

private theorem missing_host_reply
    (pool : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState)
    (market : RuntimeVal) (keyWire : BitVec 64)
    (visible : pool.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (decoded : GuestInt256.decode state.objects keyWire = .ok (stateKey market))
    (admitted : GuestLedger.admissibleStorageKey (stateKey market) = true)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent (stateKey market)) .readOnly = .ok ())
    (absent : state.store (ctx.storage.slot .persistent (stateKey market)) = none) :
    LinkedLedger.contractFrameHost 28 pool ctx nested hasImport #[.i64 keyWire, .i64 1#64] memory state =
      ⟨.ok (some (.i64 0)), memory, observedState state⟩ := by
  have signedRequest : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects hasImport #[.i64 keyWire, .i64 1#64]) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ visible rfl rfl
    (.inr (by decide)) rfl signedRequest]
  have route : GuestLedger.route hasImport = some .storage := rfl
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  let slot := ctx.storage.slot .persistent (stateKey market)
  have missing : store slot = none :=
    (GuestExecutableStorage.storage_projection_ordinary _ _ slot rfl).trans absent
  have contains : Storage.hasContractData ctx.storage store .persistent (stateKey market) = .ok false := by
    rw [Storage.has_contract_data_spec, readable, Storage.valueAt]
    change Except.map Option.isSome (.ok (Option.map Storage.Entry.value (store slot))) = _
    rw [missing]
    rfl
  let wireState : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨store, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl GuestObjects.VectorEntry.value
  have hasResult : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode
      GuestVector.readEntry GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation
      hasImport #[.i64 keyWire, .i64 1#64] memory wireState =
      ⟨.ok (some (.i64 0)), memory, wireState⟩ := by
    dsimp only [hasImport]
    unfold_has_dispatch
    have durable : GuestStorage.decodeDurability 1#64 = .ok .persistent := rfl
    simp [wireState, decoded, durable, admitted, contains, Bind.bind, Except.bind, Except.mapError,
      Pure.pure, Except.pure, SorobanLean.Host.Value.fromBool]
    rfl
  rw [GuestLedger.invoke, route]
  dsimp only [observedState]
  rw [show (⟨_, _, _⟩ : GuestStorage.WireState _ _ _ _) = wireState by rfl]
  rw [show GuestExecutableStorage.validation ctx.ttlContext state.contractTtl _ = validation by rfl]
  rw [hasResult]

private def site : ContractError.Site := ⟨45, 40, 0⟩

private def marker : BitVec 32 := 16880

private def missingCode : List Instr := ContractError.rejectCode site marker 30

private def defined (wasm : Module) (index : Nat) : Option Function :=
  if wasm.imports.size ≤ index then wasm.functions[index - wasm.imports.size]? else none

private def body (wasm : Module) (index : Nat) : Option (List Instr) :=
  (defined wasm index).map (·.body)

private def presenceChecked (wasm : Module) : Bool :=
  decide (25 < wasm.imports.size ∧ wasm.imports[25]? = some hasImport ∧
    (VM.functionType wasm 25).toOption = some hasType ∧
    (VM.functionType wasm 98).toOption = some presenceType ∧
    wasm.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true) &&
  (defined wasm 98).any fun fn =>
    fn.locals.isEmpty &&
      ReceiptSubtraction.checksPrefix presenceBody fn.body &&
      fn.body.length == presenceBody.length

private theorem present_code {wasm : Module} (accepted : presenceChecked wasm = true) :
    25 < wasm.imports.size ∧ wasm.imports[25]? = some hasImport ∧
    VM.functionType wasm 25 = .ok hasType ∧
    VM.functionType wasm 98 = .ok presenceType ∧
    (wasm.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0)) = true ∧
    wasm.imports.size ≤ 98 ∧
    ∃ fn, wasm.functions[98 - wasm.imports.size]? = some fn ∧ fn.locals = #[] ∧
      fn.body = presenceBody := by
  obtain ⟨abi, shape⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨importIndex, hasFound, hasSig, presentSig, memory⟩ := of_decide_eq_true abi
  have typedHas : VM.functionType wasm 25 = .ok hasType := by
    cases h : VM.functionType wasm 25 <;> simp_all [Except.toOption]
  have typedPresent : VM.functionType wasm 98 = .ok presenceType := by
    cases h : VM.functionType wasm 98 <;> simp_all [Except.toOption]
  by_cases isDefined : wasm.imports.size ≤ 98
  · cases fn : wasm.functions[98 - wasm.imports.size]? with
    | none => simp [defined, isDefined, fn] at shape
    | some f =>
      have shape : f.locals = #[] ∧ ReceiptSubtraction.checksPrefix presenceBody f.body = true ∧
          f.body.length = presenceBody.length := by
        simpa [defined, isDefined, fn, Bool.and_eq_true, and_assoc] using shape
      obtain ⟨locals, code, count⟩ := shape
      obtain ⟨rest, exactCode⟩ := ReceiptSubtraction.checked_has_prefix code
      have empty : rest.length = 0 := by
        rw [exactCode, List.length_append] at count
        omega
      obtain rfl := List.length_eq_zero_iff.mp empty
      refine ⟨importIndex, hasFound, typedHas, typedPresent, memory, isDefined, f, rfl,
        locals, ?_⟩
      simpa using exactCode
  · simp [defined, isDefined] at shape

/-- The compiled state-existence helper evaluates the validated persistent
storage test and converts false to the Wasm i32 branch condition. -/
private theorem presence_returns_false {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (accepted : presenceChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (market : RuntimeVal) (keyWire : BitVec 64)
    (rest : List Instr)
    (code : state.frame.code = .call 98 :: rest)
    (stack : state.frame.stack = [.i64 1#64, .i64 keyWire])
    (rooms : 2 ≤ limits.locals)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok (stateKey market))
    (admitted : GuestLedger.admissibleStorageKey (stateKey market) = true)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent (stateKey market)) .readOnly = .ok ())
    (absent : state.host.store (ctx.storage.slot .persistent (stateKey market)) = none) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    VM.Advances (VM.step pool.core linkedHost limits) state
      (frame { state with «host» := observedState state.host } state.frame.locals rest [.i32 0]) := by
  dsimp only
  let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
  let step := VM.step pool.core linkedHost limits
  let before := frame state state.frame.locals (.call 98 :: rest) [.i64 1#64, .i64 keyWire]
  let caller := (frame state state.frame.locals rest []).frame
  let locals := #[SorobanLean.Wasm.Value.i64 keyWire, .i64 1#64]
  let entered : VM.State GuestLedger.State := { state with
    frame := { result := some .i32, locals := locals, code := presenceBody }
    callers := caller :: state.callers }
  obtain ⟨hasIndex, hasFound, hasSig, presentSig, memory, isDefined, fn, located, fnLocals, fnBody⟩ :=
    present_code accepted
  have enter : step before = .next entered := by
    have call := VM.call_defined_step pool.core linkedHost limits before rest 98 presenceType fn
      isDefined located presentSig
    have localLimit : ¬ 2 > limits.locals := Nat.not_lt.mpr rooms
    simpa [step, before, entered, caller, locals, ReceiptSubtraction.frame, presenceType,
      fnLocals, fnBody, SorobanLean.Wasm.Value.type, localLimit] using call
  let compare := [Instr.const (.i64 1), .numeric (.rel .i64 .eq)]
  let pending := frame entered locals (.call 25 :: compare) [.i64 1#64, .i64 keyWire]
  let after := frame { entered with «host» := observedState state.host } locals compare [.i64 0#64]
  have tested : step pending = .next after := by
    have call := VM.call_import_step pool.core linkedHost limits pending compare 25 hasType hasImport
      hasIndex hasFound hasSig
    have reply := missing_host_reply pool.core ctx nested state.host state.inst.memory market keyWire
      memory decoded admitted readable absent
    simp [step, pending, after, entered, caller, locals, ReceiptSubtraction.frame, hasType,
      SorobanLean.Wasm.Value.type, linkedHost] at call ⊢
    rw [reply] at call
    exact call
  let returned := frame { entered with «host» := observedState state.host } locals [] [.i32 0]
  let resumed := frame { state with «host» := observedState state.host } state.frame.locals rest [.i32 0]
  have leave : step returned = .next resumed := by
    have finished := VM.end_function_step pool.core linkedHost limits returned rfl
    simpa [step, returned, resumed, entered, caller, ReceiptSubtraction.frame,
      SorobanLean.Wasm.Value.type] using finished
  have actual : before = state := by simp only [before, ReceiptSubtraction.frame, ← code, ← stack]
  exact actual ▸ .next enter (.next rfl (.next rfl
    (.next tested (.next rfl (.next rfl (.next leave .refl))))))

private def storageCalls (instructions : List Instr) : List Nat :=
  instructions.filterMap fun
    | .call index => if index = 48 || index = 49 then some index else none
    | _ => none

private def stateReadBlock (wasm : Module) : Option (List Instr) := do
  let read ← body wasm 48
  read.findSome? fun
    | .block none inner => some inner
    | _ => none

private def statePresentBranch (wasm : Module) : Option (List Instr × List Instr) := do
  let block ← stateReadBlock wasm
  let .localGet 3 :: .call 44 :: .localTee 1 :: .const (.i64 1) :: .call 98 ::
      .ite none yes [] :: rest := block | none
  return (yes, rest)

def checked (wasm : Module) : Bool :=
  ContractError.failWrapperChecked site wasm && presenceChecked wasm &&
  (wasm.exports.find? (fun entry => entry.name == "get_reserves" && entry.kind == .func)).any
    (fun entry => (body wasm entry.index).any (fun code => storageCalls code == [48, 49])) &&
  (statePresentBranch wasm).any
    (fun (_, reject) => ContractError.rejectCodeChecked site marker 30 reject)

/-- Locate the state test and exact failure continuation in the loaded artifact. -/
theorem loaded_missing_branch_code {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) :
    ∃ yes, statePresentBranch pool.core = some (yes, missingCode) := by
  have branch := (Bool.and_eq_true_iff.mp shape).2
  cases actual : statePresentBranch pool.core with
  | none => simp [actual] at branch
  | some pair =>
    obtain ⟨yes, reject⟩ := pair
    have checkedCode : ContractError.rejectCodeChecked site marker 30 reject = true := by
      simpa [actual] using branch
    exact ⟨yes, congrArg (fun rest => some (yes, rest)) (ContractError.checked_reject_code checkedCode)⟩

/-- Once the checked Pool state-existence test has produced false, the
compiled branch reaches the exact PoolNotInitialized error. It performs
no Host work before rejection and keeps this frame's Host state intact. -/
theorem loaded_reserves_absence_branch {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (byte : BitVec 32)
    (yes : List Instr) (branch : statePresentBranch pool.core = some (yes, missingCode))
    (code : state.frame.code = .ite none yes [] :: missingCode)
    (stack : state.frame.stack = [.i32 0])
    (visible : state.inst.memory = some memory)
    (diagnostic : Memory.loadU 32 1 memory.bytes marker 0 = .ok byte)
    (capacity : 1 ≤ limits.locals) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    statePresentBranch pool.core = some (yes, missingCode) ∧
      ∃ final, VM.Terminates (VM.step pool.core linkedHost limits) state 9
        (.error (.hostError 0 30)) final ∧
        final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  refine ⟨branch, ?_⟩
  let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
  let step := VM.step pool.core linkedHost limits
  let missing := frame state state.frame.locals missingCode []
  let skipped := { missing with frame := { missing.frame with
    code := []
    labels := ⟨.block, none, [], missingCode⟩ :: missing.frame.labels } }
  have before : { state with frame := { state.frame with code := .ite none yes [] :: missingCode } } = state := by
    simp [← code]
  have takeEmpty : step state = .next skipped := by
    have choose := VM.if_step pool.core linkedHost limits state none yes [] missingCode
    rw [before, stack] at choose
    exact choose
  have enterReject : step skipped = .next missing := rfl
  have validWrapper := (Bool.and_eq_true_iff.mp
    (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp shape).1).1).1
  obtain ⟨final, rejected, noHost, noInstance⟩ :=
    ContractError.loaded_contract_error_traps pool site validWrapper ctx nested limits missing marker 30
      memory byte rfl rfl visible diagnostic capacity
  exact ⟨final, .next takeEmpty (.next enterReject rejected), noHost, noInstance⟩

/-- From the admitted encoded state key, the loaded Pool queries the
persistent state slot and takes the exact missing-market error branch.
The key construction and outer request entry precede this trace. -/
theorem loaded_reserves_missing_from_state_key {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (byte : BitVec 32)
    (market : RuntimeVal) (keyWire : BitVec 64)
    (yes : List Instr) (branch : statePresentBranch pool.core = some (yes, missingCode))
    (code : state.frame.code = .call 98 :: .ite none yes [] :: missingCode)
    (stack : state.frame.stack = [.i64 1#64, .i64 keyWire])
    (visible : state.inst.memory = some memory)
    (diagnostic : Memory.loadU 32 1 memory.bytes marker 0 = .ok byte)
    (localsRoom : 2 ≤ limits.locals)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok (stateKey market))
    (admitted : GuestLedger.admissibleStorageKey (stateKey market) = true)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent (stateKey market)) .readOnly = .ok ())
    (absent : state.host.store (ctx.storage.slot .persistent (stateKey market)) = none) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    ∃ count final, VM.Terminates (VM.step pool.core linkedHost limits) state count
      (.error (.hostError 0 30)) final ∧
      final.host = observedState state.host ∧ final.inst = state.inst := by
  dsimp only
  let rest := Instr.ite none yes [] :: missingCode
  let ready := frame { state with «host» := observedState state.host } state.frame.locals rest [.i32 0]
  have hasCheck := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp shape).1).1).2
  have absentFlag := presence_returns_false pool hasCheck ctx nested limits state market keyWire rest
    code stack localsRoom decoded admitted readable absent
  have errorLocalCapacity : 1 ≤ limits.locals := by omega
  obtain ⟨_, final, terminated, preservesHost, preservesInstance⟩ :=
    loaded_reserves_absence_branch pool shape ctx nested limits ready memory byte yes branch
      rfl rfl visible diagnostic errorLocalCapacity
  obtain ⟨count, reachesError⟩ := absentFlag.thenTerminates terminated
  exact ⟨count, final, reachesError, preservesHost, preservesInstance⟩

end LendingVerification.PoolReservesMissing

#audit_soroban_theorem LendingVerification.PoolReservesMissing.loaded_missing_branch_code
#audit_soroban_theorem LendingVerification.PoolReservesMissing.loaded_reserves_absence_branch
#audit_soroban_theorem LendingVerification.PoolReservesMissing.loaded_reserves_missing_from_state_key

open SorobanLean.Wasm in
def main : List String → IO Unit
  | [path] => do
    let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
      | throw (IO.userError "invalid Pool Wasm")
    unless LendingVerification.PoolReservesMissing.checked pool.core do
      throw (IO.userError "Pool reserve missing-market branch changed")
    IO.println "Pool reserve uses the exact post-existence PoolNotInitialized error before TTL renewal."
  | _ => throw (IO.userError "expected Pool Wasm path")
