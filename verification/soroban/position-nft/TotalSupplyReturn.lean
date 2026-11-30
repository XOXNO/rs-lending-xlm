import Lean.Elab.Tactic
import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingPositionNft

open SorobanLean.Wasm
abbrev Wire := SorobanLean.Host.Value.Word

private def totalSupplyReturn : List Instr :=
  [.numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or)]

private def totalSupplyBody (wasm : Module) : Option (List Instr) := do
  let entry ← wasm.exports.find? (fun entry => entry.name = "total_supply" && entry.kind = .func)
  if entry.index < wasm.imports.size then none
  else wasm.functions[entry.index - wasm.imports.size]?.map (·.body)

def totalSupplyReturnChecked (wasm : Module) : Bool :=
  (totalSupplyBody wasm).any fun body => match body with
    | [.call 53, .numeric (.extendI32 false), .const (.i64 shift), .numeric (.bin .i64 .shl),
        .const (.i64 tag), .numeric (.bin .i64 .or)] => decide (shift = 32 ∧ tag = 4)
    | _ => false

private theorem loaded_body_is_expected {wasm : Module}
    (checked : totalSupplyReturnChecked wasm = true) :
    totalSupplyBody wasm = some (.call 53 :: totalSupplyReturn) := by
  unfold totalSupplyReturnChecked at checked
  cases found : totalSupplyBody wasm with
  | none => simp [found] at checked
  | some code =>
    simp only [found, Option.any_some] at checked
    split at checked
    · obtain ⟨rfl, rfl⟩ := of_decide_eq_true checked
      rfl
    · contradiction

private def atReturn (state : VM.State σ) (code : List Instr) (stack : List Value) : VM.State σ :=
  { state with frame := { state.frame with code, stack } }

private theorem u32_tagged_word (value : BitVec 32) :
    ((Integer.extendI32U value <<< 32) ||| 4) = SorobanLean.Host.Value.fromU32 value := by
  unfold Integer.extendI32U SorobanLean.Host.Value.fromU32 SorobanLean.Host.Value.packFields
    SorobanLean.Host.Value.pack
  rw [show SorobanLean.Host.Value.Tag.u32Val = 4 from rfl]
  rw [BitVec.eq_of_getLsbD_eq_iff]
  intro i inside
  simp only [BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft, BitVec.getLsbD_append,
    BitVec.getLsbD_setWidth]
  by_cases low : i < 8
  · simp [inside, low, show i < 32 by omega, BitVec.getElem_eq_testBit_toNat]
  · have tagClear : (4 : Nat).testBit i = false :=
      Nat.testBit_lt_two_pow
        (Nat.lt_of_lt_of_le (show 4 < 2^3 by decide)
          (Nat.pow_le_pow_right (by decide) (show 3 ≤ i by omega)))
    by_cases high : i < 32
    · simp [inside, low, high, tagClear, show i - 8 < 24 by omega, BitVec.getElem_eq_testBit_toNat]
    · simp [inside, low, high, tagClear, show ¬ i - 8 < 24 by omega,
        show i - 8 - 24 = i - 32 by omega, show i - 32 < 64 by omega,
        BitVec.getElem_eq_testBit_toNat]

private theorem totalSupply_return_steps (wasm : Module) (hostFn : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (value : BitVec 32) :
    VM.Advances (VM.step wasm hostFn limits) (atReturn state totalSupplyReturn [.i32 value])
      (atReturn state [] [.i64 (SorobanLean.Host.Value.fromU32 value)]) := by
  rw [← u32_tagged_word]
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))

/-- The checked export's continuation encodes any U32 helper result in the
    canonical Host wire format, keeping the Host, instance, and caller stack.
    This starts after the helper returns. -/
theorem loaded_total_supply_returns_u32 {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyReturnChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (value : BitVec 32) :
    ∃ tail, totalSupplyBody artifact.core = some (.call 53 :: tail) ∧
      VM.Advances (VM.step artifact.core hostFn limits) (atReturn state tail [.i32 value])
        (atReturn state [] [.i64 (SorobanLean.Host.Value.fromU32 value)]) := by
  exact ⟨totalSupplyReturn, loaded_body_is_expected checked,
    totalSupply_return_steps artifact.core hostFn limits state value⟩

private def totalSupplyRead : List Instr :=
  [.localGet 0, .const (.i64 2), .call 0, .localTee 0, .const (.i64 255), .numeric (.bin .i64 .and),
    .const (.i64 4), .numeric (.rel .i64 .ne), .brIf 1, .localGet 0, .const (.i64 32),
    .numeric (.bin .i64 .shrU), .numeric .wrapI64]

private def totalSupplyLookup : List Instr :=
  [.ite (some .i32) totalSupplyRead [.const (.i32 0)], .ret]

private def totalSupplyHelperBody (wasm : Module) : Option (List Instr) :=
  if 53 < wasm.imports.size then none
  else wasm.functions[53 - wasm.imports.size]?.map (·.body)

def totalSupplyHelperChecked (wasm : Module) : Bool :=
  (totalSupplyHelperBody wasm).any fun code => match code with
    | [.block none [.const (.i32 keyPtr), .call 59, .localTee 0, .const (.i64 durability), .call 24,
        .ite (some .i32) [.localGet 0, .const (.i64 readDurability), .call 0, .localTee 0,
          .const (.i64 mask), .numeric (.bin .i64 .and), .const (.i64 tag), .numeric (.rel .i64 .ne),
          .brIf 1, .localGet 0, .const (.i64 shift), .numeric (.bin .i64 .shrU), .numeric .wrapI64]
          [.const (.i32 missing)], .ret], .unreachable] =>
        decide (keyPtr = 16552 ∧ durability = 2 ∧ readDurability = 2 ∧ mask = 255 ∧ tag = 4 ∧
          shift = 32 ∧ missing = 0)
    | _ => false

private theorem loaded_helper_body_is_expected {wasm : Module}
    (checked : totalSupplyHelperChecked wasm = true) :
    totalSupplyHelperBody wasm = some [
      .block none ([.const (.i32 16552), .call 59, .localTee 0, .const (.i64 2), .call 24] ++
        totalSupplyLookup), .unreachable] := by
  unfold totalSupplyHelperChecked at checked
  cases found : totalSupplyHelperBody wasm with
  | none => simp [found] at checked
  | some code =>
    simp only [found, Option.any_some] at checked
    split at checked
    · obtain ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
      rfl
    · contradiction

private def resultFrame : VM.Frame := { result := some .i64 }

private def lookupReady (state : VM.State σ) (keyWire : Wire) (present : BitVec 32) : VM.State σ :=
  { state with
    frame := {
      result := some .i32
      locals := #[.i64 keyWire]
      code := totalSupplyLookup
      stack := [.i32 present]
      labels := [⟨.block, none, [], [.unreachable]⟩] }
    callers := [{ resultFrame with code := totalSupplyReturn }, resultFrame] }

private def wrapperReturnReady (state : VM.State σ) (supply : BitVec 32) : VM.State σ :=
  { state with
    frame := { result := some .i64, code := totalSupplyReturn, stack := [.i32 supply] }
    callers := [resultFrame] }

private theorem finish_wrapper (wasm : Module) (hostFn : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (supply : BitVec 32) :
    ∃ steps final, VM.Terminates (VM.step wasm hostFn limits) (wrapperReturnReady state supply)
      steps (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 supply)))) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  let point := wrapperReturnReady state supply
  let wire := SorobanLean.Host.Value.fromU32 supply
  let wrapperEnd := atReturn point [] [.i64 wire]
  let final := { wrapperEnd with frame := { resultFrame with stack := [.i64 wire] }, callers := [] }
  have advanced := totalSupply_return_steps wasm hostFn limits point supply
  have returned : VM.step wasm hostFn limits wrapperEnd = .next final := by
    simpa [final, wrapperEnd, point, atReturn, wrapperReturnReady, resultFrame, Value.type] using
      VM.end_function_step wasm hostFn limits wrapperEnd rfl
  have completed : VM.step wasm hostFn limits final = .done (.ok (some (.i64 wire))) final := by
    simpa [final, wrapperEnd, point, atReturn, wrapperReturnReady, resultFrame, Value.type] using
      VM.end_function_step wasm hostFn limits final rfl
  obtain ⟨steps, terminated⟩ := advanced.thenTerminates (.next returned (.done completed))
  exact ⟨steps, final, terminated, rfl, rfl⟩

private theorem totalSupplyMissing (wasm : Module) (hostFn : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (keyWire : Wire) :
    VM.Advances (VM.step wasm hostFn limits) (lookupReady state keyWire 0)
      (wrapperReturnReady state 0) :=
  .next rfl (.next rfl (.next rfl (.next rfl .refl)))

/-- Once the checked instance lookup reports absence, the helper skips the
    value read and the loaded export terminates with canonical U32 zero.
    The continuation itself preserves all Host and Wasm instance state. -/
theorem loaded_total_supply_missing_returns_zero {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (wrapperChecked : totalSupplyReturnChecked artifact.core = true)
    (helperChecked : totalSupplyHelperChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (keyWire : Wire) :
    totalSupplyBody artifact.core = some (.call 53 :: totalSupplyReturn) ∧
      totalSupplyHelperBody artifact.core = some [
        .block none ([.const (.i32 16552), .call 59, .localTee 0, .const (.i64 2), .call 24] ++
          totalSupplyLookup), .unreachable] ∧
      ∃ steps final, VM.Terminates (VM.step artifact.core hostFn limits) (lookupReady state keyWire 0)
        steps (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 0)))) final ∧
        final.host = state.host ∧ final.inst = state.inst := by
  refine ⟨loaded_body_is_expected wrapperChecked, loaded_helper_body_is_expected helperChecked, ?_⟩
  obtain ⟨tailSteps, final, tail, sameHost, sameInstance⟩ :=
    finish_wrapper artifact.core hostFn limits state 0
  obtain ⟨steps, terminated⟩ :=
    (totalSupplyMissing artifact.core hostFn limits state keyWire).thenTerminates tail
  exact ⟨steps, final, terminated, sameHost, sameInstance⟩

open SorobanLean.Host

def supplyKey : RuntimeVal := .vector [.symbol "TotalSupply".toUTF8]

private def storageHasImport : Import := ⟨"l", "0", 1⟩

private def storageReadAbi : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def checkedHasFunction : Function := ⟨6, #[],
  [.localGet 0, .localGet 1, .call 12, .const (.i64 1), .numeric (.rel .i64 .eq)]⟩

private def hasFunctionAbi : FuncType := ⟨#[.i64, .i64], some .i32⟩

private def hasVisibleMemory (wasm : Module) : Bool :=
  wasm.exports.any fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0

def totalSupplyHasChecked (wasm : Module) : Bool :=
  hasVisibleMemory wasm &&
  decide (12 < wasm.imports.size ∧ wasm.imports.size ≤ 24 ∧
    wasm.imports[12]? = some storageHasImport ∧ (VM.functionType wasm 12).toOption = some storageReadAbi ∧
    (VM.functionType wasm 24).toOption = some hasFunctionAbi) &&
  (wasm.functions[24 - wasm.imports.size]?).any fun function => match function with
    | ⟨6, locals, [.localGet 0, .localGet 1, .call 12, .const (.i64 yes), .numeric (.rel .i64 .eq)]⟩ =>
      decide (locals = #[] ∧ yes = 1)
    | _ => false

private theorem checked_has_abi {wasm : Module} (checked : totalSupplyHasChecked wasm = true) :
    12 < wasm.imports.size ∧ wasm.imports.size ≤ 24 ∧
    wasm.imports[12]? = some storageHasImport ∧ VM.functionType wasm 12 = .ok storageReadAbi ∧
    VM.functionType wasm 24 = .ok hasFunctionAbi ∧
    wasm.functions[24 - wasm.imports.size]? = some checkedHasFunction ∧
    hasVisibleMemory wasm = true := by
  obtain ⟨memoryAndAbi, function⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨memoryExported, abi⟩ := Bool.and_eq_true_iff.mp memoryAndAbi
  obtain ⟨isImport, isDefined, imported, importType, functionType⟩ := of_decide_eq_true abi
  have typeFound {value : Except Trap FuncType} {signature : FuncType}
      (found : value.toOption = some signature) : value = .ok signature := by
    cases value <;> simp_all [Except.toOption]
  refine ⟨isImport, isDefined, imported, typeFound importType, typeFound functionType, ?_, memoryExported⟩
  cases found : wasm.functions[24 - wasm.imports.size]? with
  | none => simp [found] at function
  | some code =>
    simp only [found, Option.any_some] at function
    split at function
    · obtain ⟨rfl, rfl⟩ := of_decide_eq_true function
      rfl
    · contradiction

private def projectedReadHostState (state : GuestLedger.State) : GuestLedger.State :=
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  { state with store, contractTtl := GuestExecutableStorage.projectReferences store state.contractTtl }

-- Expose the validated dispatcher's concrete operation while leaving the
-- symbolic key and storage answer intact.
private def exposeStorageOperation : Lean.Elab.Tactic.TacticM Unit := do
  let goal ← Lean.Elab.Tactic.getMainGoal
  goal.withContext do
    let target ← Lean.Meta.whnf (← goal.getType)
    let some (_, lhs, rhs) := target.eq? | throwError "Expected an equation"
    let outer ← Lean.Meta.withTransparency .all (Lean.Meta.whnf lhs)
    let some call := outer.getAppArgs.find? (fun arg =>
      arg.getAppFn.constName?.any (fun n => n.toString.endsWith ".GuestStorage.execute"))
      | throwError "Expected a storage operation"
    let reduced ← Lean.Meta.withTransparency .all (Lean.Meta.whnf call)
    let equation ← Lean.Meta.mkEq (outer.replace fun e => if e == call then some reduced else none) rhs
    let next ← goal.change equation
    Lean.Elab.Tactic.replaceMainGoal [next]

private theorem invoke_total_supply_has (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (keyWire : Wire) (key : GuestInt256.decode state.objects keyWire = .ok supplyKey) (memory)
    (present : Bool)
    (entry : (state.store (ctx.storage.slot .instance supplyKey)).isSome = present) :
    GuestLedger.invoke ctx storageHasImport #[.i64 keyWire, .i64 2#64] memory state =
      ⟨.ok (some (.i64 (SorobanLean.Host.Value.fromBool present))), memory,
        projectedReadHostState state⟩ := by
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  let slot := ctx.storage.slot .instance supplyKey
  have projected : store slot = state.store slot :=
    GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl
  have has : Storage.hasContractData ctx.storage store .instance supplyKey = .ok present := by
    rw [Storage.has_contract_data_spec, Storage.enforce_instance]
    change (Except.ok ((store slot).map Storage.Entry.value).isSome : Except Storage.Error Bool) = _
    rw [projected, Option.isSome_map]
    exact congrArg Except.ok entry
  let view : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨store, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl
    GuestObjects.VectorEntry.value
  have reply :
      GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
        GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation
        storageHasImport #[.i64 keyWire, .i64 2#64] memory view =
        ⟨.ok (some (.i64 (SorobanLean.Host.Value.fromBool present))), memory, view⟩ := by
    run_tac exposeStorageOperation
    simp only [view, key, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
    change (match (Storage.hasContractData ctx.storage store .instance supplyKey).mapError
        GuestStorage.errorTrap with
      | .error trap => (⟨.error trap, memory, view⟩ :
          VM.HostReply (GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId))
      | .ok found => ⟨.ok (some (.i64 (SorobanLean.Host.Value.fromBool found))), memory, view⟩) = _
    rw [has]
    rfl
  have routed : GuestLedger.route storageHasImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  simp only [validation, view, store, reply, projectedReadHostState]

private def lookupHasCallReady (state : VM.State σ) (keyWire : Wire) : VM.State σ :=
  atReturn (lookupReady state keyWire 0) (.call 24 :: totalSupplyLookup) [.i64 2, .i64 keyWire]

private theorem advance_has (wasm : Module) (checked : totalSupplyHasChecked wasm = true)
    (protocol : UInt32) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (keyWire : Wire) (key : GuestInt256.decode state.host.objects keyWire = .ok supplyKey)
    (present : Bool)
    (entry : (state.host.store (ctx.storage.slot .instance supplyKey)).isSome = present)
    (localsRoom : 2 ≤ limits.locals) :
    let machineHost := LinkedLedger.contractFrameHost protocol wasm ctx nested
    VM.Advances (VM.step wasm machineHost limits) (lookupHasCallReady state keyWire)
      (lookupReady { state with «host» := projectedReadHostState state.host } keyWire
        (BitVec.ofBool present |>.setWidth 32)) := by
  intro machineHost
  obtain ⟨inImports, inDefined, imported, importType, functionType, function, memoryExported⟩ :=
    checked_has_abi checked
  let step := VM.step wasm machineHost limits
  let before := lookupHasCallReady state keyWire
  let entered := { before with
    frame := {
      result := some .i32
      locals := #[.i64 keyWire, .i64 2#64]
      code := checkedHasFunction.body }
    callers := { before.frame with code := totalSupplyLookup, stack := [] } :: before.callers }
  have enterHas : step before = .next entered := by
    have used := VM.call_defined_step wasm machineHost limits before totalSupplyLookup 24
      hasFunctionAbi checkedHasFunction inDefined function functionType
    simpa [step, before, lookupHasCallReady, lookupReady, atReturn, hasFunctionAbi,
      checkedHasFunction, entered, Value.type, Nat.not_lt.mpr localsRoom] using used
  let hostResult := SorobanLean.Host.Value.fromBool present
  let rest := [Instr.const (.i64 1), .numeric (.rel .i64 .eq)]
  let beforeImport := atReturn entered [] [.i64 2, .i64 keyWire]
  have arguments : VM.Advances step entered (atReturn beforeImport (.call 12 :: rest) [.i64 2, .i64 keyWire]) :=
    .next rfl (.next rfl .refl)
  let updated := { entered with «host» := projectedReadHostState state.host }
  let afterImport := atReturn updated rest [.i64 hostResult]
  have visible :
      machineHost storageHasImport #[.i64 keyWire, .i64 2#64] state.inst.memory state.host =
        ⟨.ok (some (.i64 hostResult)), state.inst.memory, projectedReadHostState state.host⟩ := by
    have route := LinkedLedger.contractFrameHost_ledger protocol wasm ctx nested storageHasImport
      #[.i64 keyWire, .i64 2#64] state.inst.memory state.host memoryExported rfl rfl
      (Or.inr (by decide)) rfl (by cases state.host.signedAuthorization <;> rfl)
    rw [show machineHost storageHasImport #[.i64 keyWire, .i64 2#64] state.inst.memory state.host =
      GuestLedger.invoke ctx storageHasImport #[.i64 keyWire, .i64 2#64] state.inst.memory state.host from route]
    exact invoke_total_supply_has ctx state.host keyWire key state.inst.memory present entry

  have callHas : step (atReturn beforeImport (.call 12 :: rest) [.i64 2, .i64 keyWire]) =
      .next afterImport := by
    have used := VM.call_import_step wasm machineHost limits beforeImport rest 12
      storageReadAbi storageHasImport inImports imported importType
    simp [beforeImport, atReturn, entered, before, lookupHasCallReady, lookupReady,
      storageReadAbi, Value.type] at used
    rw [visible] at used
    simpa [step, beforeImport, atReturn, entered, before, lookupHasCallReady, lookupReady,
      afterImport, updated, Value.type] using used
  have hasReturn : VM.Advances step afterImport
      (lookupReady { state with «host» := projectedReadHostState state.host } keyWire
        (BitVec.ofBool present |>.setWidth 32)) := by
    cases present <;> exact .next rfl (.next rfl (.next rfl .refl))
  exact .next enterHas (arguments.trans (.next callHas hasReturn))

/-- On the checked absent-key path, executing the instance-storage presence
    import and then the loaded export's continuation returns canonical U32 zero.
    The theorem starts at the call to the presence helper, after key construction.
    The VM instance is preserved and the Host only applies the read projection. -/
theorem loaded_total_supply_absent_after_key {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (wrapperChecked : totalSupplyReturnChecked artifact.core = true)
    (helperChecked : totalSupplyHelperChecked artifact.core = true)
    (hasChecked : totalSupplyHasChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State)
    (keyWire : Wire) (key : GuestInt256.decode state.host.objects keyWire = .ok supplyKey)
    (absent : state.host.store (ctx.storage.slot .instance supplyKey) = none)
    (localsRoom : 2 ≤ limits.locals) :
    let machineHost := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    ∃ steps final, VM.Terminates (VM.step artifact.core machineHost limits)
      (lookupHasCallReady state keyWire) steps
      (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 0)))) final ∧
      final.host = projectedReadHostState state.host ∧ final.inst = state.inst := by
  intro machineHost
  have presence := advance_has artifact.core hasChecked protocol ctx nested limits state keyWire key false
    (by rw [absent]; rfl) localsRoom
  obtain ⟨_, _, steps, final, finish, hostUnchanged, instanceUnchanged⟩ :=
    loaded_total_supply_missing_returns_zero artifact wrapperChecked helperChecked machineHost limits
      { state with «host» := projectedReadHostState state.host } keyWire
  obtain ⟨totalSteps, terminated⟩ := presence.thenTerminates finish
  exact ⟨totalSteps, final, terminated, hostUnchanged, instanceUnchanged⟩

private def storageGetImport : Import := ⟨"l", "1", 1⟩

def totalSupplyGetChecked (wasm : Module) : Bool :=
  decide (0 < wasm.imports.size ∧ wasm.imports[0]? = some storageGetImport ∧
    (VM.functionType wasm 0).toOption = some storageReadAbi)

private theorem invoke_total_supply_get (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (keyWire : Wire) (key : GuestInt256.decode state.objects keyWire = .ok supplyKey)
    (memory : Option MemoryState) (supply : BitVec 32) (deadline : Option UInt32)
    (entry : state.store (ctx.storage.slot .instance supplyKey) = some ⟨⟨.u32 supply, none⟩, deadline⟩) :
    GuestLedger.invoke ctx storageGetImport #[.i64 keyWire, .i64 2#64] memory state =
      ⟨.ok (some (.i64 (SorobanLean.Host.Value.fromU32 supply))), memory,
        projectedReadHostState state⟩ := by
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  let slot := ctx.storage.slot .instance supplyKey
  have projected : store slot = state.store slot :=
    GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl
  have looked : Storage.valueAt store slot = some ⟨.u32 supply, none⟩ := by
    unfold Storage.valueAt
    rw [projected, entry]
    rfl
  have get : Storage.getContractData ctx.storage store .instance supplyKey = .ok ⟨.u32 supply, none⟩ := by
    rw [Storage.get_contract_data_spec, Storage.enforce_instance,
      show Storage.valueAt store (ctx.storage.slot .instance supplyKey) = some ⟨.u32 supply, none⟩
        from looked]
  let view : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨store, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl
    GuestObjects.VectorEntry.value
  have reply :
      GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
        GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation
        storageGetImport #[.i64 keyWire, .i64 2#64] memory view =
        ⟨.ok (some (.i64 (SorobanLean.Host.Value.fromU32 supply))), memory, view⟩ := by
    run_tac exposeStorageOperation
    simp only [view, key, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
    rw [show GuestStorage.decodeDurability 2#64 = .ok .instance by rfl]
    simp only at *
    rw [get]
    rfl
  have routed : GuestLedger.route storageGetImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  simp only [validation, view, store, reply, projectedReadHostState]

private theorem u32_tag_check (supply : BitVec 32) :
    Integer.evalRel .ne (SorobanLean.Host.Value.fromU32 supply &&& 255#64) 4#64 = 0 := by
  have tag : SorobanLean.Host.Value.fromU32 supply &&& 255#64 = 4#64 := by
    apply BitVec.eq_of_toNat_eq
    rw [BitVec.toNat_and, SorobanLean.Host.Value.fromU32_nat]
    change (supply.toNat * 2^32 + 4) &&& (2^8 - 1) = 4
    rw [Nat.and_two_pow_sub_one_eq_mod]
    omega
  rw [tag]
  rfl

private theorem u32_shift_and_wrap (supply : BitVec 32) :
    Integer.wrapI64 (SorobanLean.Host.Value.fromU32 supply >>> 32) = supply := by
  apply BitVec.eq_of_toNat_eq
  unfold Integer.wrapI64
  rw [BitVec.toNat_setWidth, BitVec.toNat_ushiftRight, SorobanLean.Host.Value.fromU32_nat]
  rw [Nat.shiftRight_eq_div_pow]
  have bound := supply.isLt
  omega

private theorem advance_get (wasm : Module) (checked : totalSupplyGetChecked wasm = true)
    (memoryExported : hasVisibleMemory wasm = true)
    (protocol : UInt32) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (keyWire : Wire) (key : GuestInt256.decode state.host.objects keyWire = .ok supplyKey)
    (supply : BitVec 32) (deadline : Option UInt32)
    (entry : state.host.store (ctx.storage.slot .instance supplyKey) = some ⟨⟨.u32 supply, none⟩, deadline⟩) :
    let machineHost := LinkedLedger.contractFrameHost protocol wasm ctx nested
    VM.Advances (VM.step wasm machineHost limits) (lookupReady state keyWire 1)
      (wrapperReturnReady { state with «host» := projectedReadHostState state.host } supply) := by
  intro machineHost
  obtain ⟨inImports, imported, abi⟩ := of_decide_eq_true checked
  have importType : VM.functionType wasm 0 = .ok storageReadAbi := by
    cases found : VM.functionType wasm 0 <;> simp_all [Except.toOption]
  let step := VM.step wasm machineHost limits
  let before := lookupReady state keyWire 1
  let entered := { before with frame := {
    before.frame with
    stack := []
    code := totalSupplyRead
    labels := ⟨.block, some .i32, [], [.ret]⟩ :: before.frame.labels } }
  let rest := totalSupplyRead.drop 3
  let beforeImport := atReturn entered [] [.i64 2, .i64 keyWire]
  have arguments : VM.Advances step before (atReturn beforeImport (.call 0 :: rest) [.i64 2, .i64 keyWire]) :=
    .next rfl (.next rfl (.next rfl .refl))
  let returned := SorobanLean.Host.Value.fromU32 supply
  let readState := { entered with «host» := projectedReadHostState state.host }
  let afterImport := atReturn readState rest [.i64 returned]
  have visible :
      machineHost storageGetImport #[.i64 keyWire, .i64 2#64] state.inst.memory state.host =
        ⟨.ok (some (.i64 returned)), state.inst.memory, projectedReadHostState state.host⟩ := by
    have route := LinkedLedger.contractFrameHost_ledger protocol wasm ctx nested storageGetImport
      #[.i64 keyWire, .i64 2#64] state.inst.memory state.host memoryExported rfl rfl
      (Or.inr (by decide)) rfl (by cases state.host.signedAuthorization <;> rfl)
    rw [show machineHost storageGetImport #[.i64 keyWire, .i64 2#64] state.inst.memory state.host =
      GuestLedger.invoke ctx storageGetImport #[.i64 keyWire, .i64 2#64] state.inst.memory state.host from route]
    exact invoke_total_supply_get ctx state.host keyWire key state.inst.memory supply deadline entry

  have callGet : step (atReturn beforeImport (.call 0 :: rest) [.i64 2, .i64 keyWire]) =
      .next afterImport := by
    have used := VM.call_import_step wasm machineHost limits beforeImport rest 0
      storageReadAbi storageGetImport inImports imported importType
    simp [beforeImport, atReturn, entered, before, lookupReady, storageReadAbi, Value.type] at used
    rw [visible] at used
    simpa [step, beforeImport, atReturn, entered, before, lookupReady, afterImport, readState,
      Value.type] using used
  let checkedState := { afterImport with frame := { afterImport.frame with locals := #[.i64 returned] } }
  have tagTrace : VM.Advances step afterImport
      (atReturn checkedState (totalSupplyRead.drop 8)
        [.i32 (Integer.evalRel .ne (returned &&& 255#64) 4#64)]) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))
  have acceptedTag : VM.Advances step afterImport
      (atReturn checkedState (totalSupplyRead.drop 8) [.i32 0]) := by
    rw [show Integer.evalRel .ne (returned &&& 255#64) 4#64 = 0 from u32_tag_check supply] at tagTrace
    exact tagTrace
  have decoded : VM.Advances step (atReturn checkedState (totalSupplyRead.drop 8) [.i32 0])
      (atReturn checkedState [] [.i32 supply]) := by
    rw [← u32_shift_and_wrap supply]
    exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))
  let atEnd := atReturn checkedState [] [.i32 supply]
  let atRet := { atEnd with frame := { atEnd.frame with
    labels := [⟨.block, none, [], [.unreachable]⟩], code := [.ret] } }
  have endIf : step atEnd = .next atRet := by
    have ended := VM.end_label_step wasm machineHost limits atEnd ⟨.block, some .i32, [], [.ret]⟩ _
      rfl
    simpa [step, atRet, atEnd, checkedState, afterImport, atReturn, readState, entered, before,
      lookupReady, Value.type] using ended
  exact arguments.trans (.next callGet
    (acceptedTag.trans (decoded.trans (.next endIf (.next rfl .refl)))))

/-- An ordinary instance slot opened from the ledger, containing a U32,
    passes the checked presence and value read. The export terminates with the
    exact canonical U32. The key builder's output and the VM locals bound are
    explicit premises. The read path preserves the Wasm instance. -/
theorem loaded_total_supply_present_after_key {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (wrapperChecked : totalSupplyReturnChecked artifact.core = true)
    (helperChecked : totalSupplyHelperChecked artifact.core = true)
    (hasChecked : totalSupplyHasChecked artifact.core = true)
    (getChecked : totalSupplyGetChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State)
    (keyWire : Wire) (key : GuestInt256.decode state.host.objects keyWire = .ok supplyKey)
    (supply : BitVec 32) (deadline : Option UInt32)
    (entry : state.host.store (ctx.storage.slot .instance supplyKey) = some ⟨⟨.u32 supply, none⟩, deadline⟩)
    (localsRoom : 2 ≤ limits.locals) :
    let machineHost := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    totalSupplyBody artifact.core = some (.call 53 :: totalSupplyReturn) ∧
      (totalSupplyHelperBody artifact.core = some [
        .block none ([.const (.i32 16552), .call 59, .localTee 0, .const (.i64 2), .call 24] ++
          totalSupplyLookup), .unreachable]) ∧
      ∃ steps final, VM.Terminates (VM.step artifact.core machineHost limits)
        (lookupHasCallReady state keyWire) steps
        (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 supply)))) final ∧
        final.host = projectedReadHostState (projectedReadHostState state.host) ∧
        final.inst = state.inst := by
  intro machineHost
  refine ⟨loaded_body_is_expected wrapperChecked, loaded_helper_body_is_expected helperChecked, ?_⟩
  have presence := advance_has artifact.core hasChecked protocol ctx nested limits state keyWire key true
    (by rw [entry]; rfl) localsRoom
  let afterHas := { state with «host» := projectedReadHostState state.host }
  have afterHasEntry : afterHas.host.store (ctx.storage.slot .instance supplyKey) =
      some ⟨⟨.u32 supply, none⟩, deadline⟩ :=
    (GuestExecutableStorage.storage_projection_ordinary state.host.contractTtl state.host.store
      (ctx.storage.slot .instance supplyKey) rfl).trans entry
  obtain ⟨_, _, _, _, _, _, memoryExported⟩ := checked_has_abi hasChecked
  have read := advance_get artifact.core getChecked memoryExported protocol ctx nested limits afterHas
    keyWire key supply deadline afterHasEntry
  obtain ⟨tailSteps, final, tail, sameHost, sameInstance⟩ :=
    finish_wrapper artifact.core machineHost limits
      { afterHas with «host» := projectedReadHostState afterHas.host } supply
  obtain ⟨totalSteps, terminated⟩ := (presence.trans read).thenTerminates tail
  exact ⟨totalSteps, final, terminated, sameHost, sameInstance⟩

private def supplySignature : FuncType := ⟨#[], some .i64⟩
private def lookupSignature : FuncType := ⟨#[], some .i32⟩

private def supplyExport (wasm : Module) : Option Export :=
  wasm.exports.find? fun item => item.name = "total_supply" && item.kind = .func

def totalSupplyEntryChecked (wasm : Module) : Bool :=
  (supplyExport wasm).any (fun entry => entry.index == 74) &&
  decide (wasm.imports.size ≤ 53 ∧
    (VM.functionType wasm 74).toOption = some supplySignature ∧
    (VM.functionType wasm 53).toOption = some lookupSignature) &&
  (wasm.functions[74 - wasm.imports.size]?).any (fun fn => fn.locals == #[]) &&
  (wasm.functions[53 - wasm.imports.size]?).any (fun fn => fn.locals == #[(1, .i64)])

private theorem found_function_type {value : Except Trap FuncType} {signature : FuncType}
    (found : value.toOption = some signature) : value = .ok signature := by
  cases value <;> simp_all [Except.toOption]

private theorem checked_entry (wasm : Module) (parsed : totalSupplyEntryChecked wasm = true)
    (wrapperChecked : totalSupplyReturnChecked wasm = true)
    (helperChecked : totalSupplyHelperChecked wasm = true) :
    ∃ entry wrapper lookup,
      supplyExport wasm = some entry ∧ entry.index = 74 ∧ wasm.imports.size ≤ 53 ∧
      VM.functionType wasm 74 = .ok supplySignature ∧
      VM.functionType wasm 53 = .ok lookupSignature ∧
      wasm.functions[74 - wasm.imports.size]? = some wrapper ∧
      wasm.functions[53 - wasm.imports.size]? = some lookup ∧
      wrapper.locals = #[] ∧ lookup.locals = #[(1, .i64)] ∧
      wrapper.body = .call 53 :: totalSupplyReturn ∧
      lookup.body = [
        .block none ([.const (.i32 16552), .call 59, .localTee 0, .const (.i64 2), .call 24] ++
          totalSupplyLookup), .unreachable] := by
  simp only [totalSupplyEntryChecked, Bool.and_eq_true, decide_eq_true_eq] at parsed
  obtain ⟨⟨⟨header, inDefined, wrapperType, helperType⟩, wrapperLocals⟩, helperLocals⟩ := parsed
  have wrapperType := found_function_type wrapperType
  have helperType := found_function_type helperType
  have wrapperBody := loaded_body_is_expected wrapperChecked
  have helperBody := loaded_helper_body_is_expected helperChecked
  cases exported : supplyExport wasm with
  | none => simp [exported] at header
  | some entry =>
    have index : entry.index = 74 := by simpa only [exported, Option.any_some, beq_iff_eq] using header
    have otherExport :
        (wasm.exports.find? fun item => item.name = "total_supply" && item.kind = .func) =
          some entry := exported
    have outerDefined : ¬ 74 < wasm.imports.size := by omega
    have helperDefined : ¬ 53 < wasm.imports.size := by omega
    simp only [totalSupplyBody, otherExport, Bind.bind, Option.bind, index, outerDefined, ite_false] at wrapperBody
    simp only [totalSupplyHelperBody, helperDefined, ite_false] at helperBody
    cases outer : wasm.functions[74 - wasm.imports.size]? with
    | none => simp [outer] at wrapperLocals
    | some wrapper =>
      cases inner : wasm.functions[53 - wasm.imports.size]? with
      | none => simp [inner] at helperLocals
      | some lookup =>
        simp only [outer, Option.any_some, beq_iff_eq] at wrapperLocals
        simp only [inner, Option.any_some, beq_iff_eq] at helperLocals
        simp only [outer, Option.map_some, Option.some.injEq] at wrapperBody
        simp only [inner, Option.map_some, Option.some.injEq] at helperBody
        exact ⟨entry, wrapper, lookup, rfl, index, inDefined, wrapperType, helperType,
          rfl, rfl, wrapperLocals, helperLocals, wrapperBody, helperBody⟩

private def supplyStart (inst : VM.Instance) (state : σ) : VM.State σ where
  frame := { resultFrame with code := .call 53 :: totalSupplyReturn }
  callers := [resultFrame]
  inst := inst
  «host» := state

private def awaitingKey (inst : VM.Instance) (state : σ) : VM.State σ where
  frame := {
    result := some .i32
    locals := #[.i64 0]
    code := [.call 59, .localTee 0, .const (.i64 2), .call 24] ++ totalSupplyLookup
    stack := [.i32 16552]
    labels := [⟨.block, none, [], [.unreachable]⟩] }
  callers := [{ resultFrame with code := totalSupplyReturn }, resultFrame]
  inst := inst
  «host» := state

/-- The checked public Wasm entry reaches the compiled key-builder boundary.
    The initial result frame is the one supplied by the VM export runner.
    Execution has not accessed linear memory or run any Host import. -/
theorem loaded_total_supply_enters_key_builder {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol) (entryChecked : totalSupplyEntryChecked artifact.core = true)
    (wrapperChecked : totalSupplyReturnChecked artifact.core = true)
    (helperChecked : totalSupplyHelperChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (initial : σ) (inst : VM.Instance)
    (localsRoom : 1 ≤ limits.locals) :
    ∃ exported function,
      supplyExport artifact.core = some exported ∧
      VM.functionType artifact.core exported.index = .ok supplySignature ∧
      artifact.core.imports.size ≤ exported.index ∧
      artifact.core.functions[exported.index - artifact.core.imports.size]? = some function ∧
      function.locals = #[] ∧ function.body = .call 53 :: totalSupplyReturn ∧
      VM.Advances (VM.step artifact.core hostFn limits) (supplyStart inst initial)
        (awaitingKey inst initial) := by
  let wasm := artifact.core
  obtain ⟨exported, wrapper, lookup, found, index, defined, wrapperType, lookupType,
    wrapperFound, lookupFound, wrapperLocals, lookupLocals, wrapperBody, lookupBody⟩ :=
    checked_entry wasm entryChecked wrapperChecked helperChecked
  refine ⟨exported, wrapper, found, ?_, ?_, ?_, wrapperLocals, wrapperBody, ?_⟩
  · simpa only [index] using wrapperType
  · change wasm.imports.size ≤ exported.index
    omega
  · simpa only [index] using wrapperFound
  let before := supplyStart inst initial
  let entered : VM.State σ := { before with
    frame := {
      result := some .i32
      locals := #[.i64 0]
      code := lookup.body }
    callers := [{ resultFrame with code := totalSupplyReturn }, resultFrame] }
  have pushed : VM.step wasm hostFn limits before = .next entered := by
    have ran := VM.call_defined_step wasm hostFn limits before totalSupplyReturn 53
      lookupSignature lookup defined lookupFound lookupType
    simpa [before, supplyStart, resultFrame, lookupSignature, lookupLocals, entered,
      ValType.zero, Nat.not_lt.mpr localsRoom] using ran
  refine .next pushed ?_
  simp only [entered, lookupBody]
  exact .next rfl (.next rfl .refl)

private def supplySymbolBytes : ByteArray := "TotalSupply".toUTF8
private def storageSymbolImport : Import := ⟨"b", "j", 1⟩
private def storageVectorImport : Import := ⟨"v", "g", 1⟩

def totalSupplyKeyImportsChecked (wasm : Module) : Bool :=
  decide (wasm.imports[15]? = some storageSymbolImport ∧
    wasm.imports[11]? = some storageVectorImport ∧
    (VM.functionType wasm 15).toOption = some storageReadAbi ∧
    (VM.functionType wasm 11).toOption = some storageReadAbi)

private def supplySymbolWire (state : GuestLedger.State) : Wire :=
  GuestObjects.reference state.objects.size 74

private def afterSupplySymbol (state : GuestLedger.State) : GuestLedger.State :=
  { state with objects := state.objects.push (.symbol supplySymbolBytes) }

private theorem supply_symbol_decoded (state : GuestLedger.State)
    (room : state.objects.size < 2^31) :
    GuestInt256.decode (afterSupplySymbol state).objects (supplySymbolWire state) =
      .ok (.symbol supplySymbolBytes) := by
  have found := GuestObjects.alloc_lookup state.objects (.symbol supplySymbolBytes) room
  change GuestObjects.lookup (afterSupplySymbol state).objects (supplySymbolWire state) =
    .ok (.symbol supplySymbolBytes) at found
  unfold GuestInt256.decode
  rw [show SorobanLean.Host.Value.rawTag (supplySymbolWire state) = 74 from
    GuestObjects.rawTag_reference state.objects.size 74]
  change (GuestObjects.readSymbolObject (afterSupplySymbol state).objects (supplySymbolWire state)).map
    RuntimeVal.symbol = .ok (.symbol supplySymbolBytes)
  simp [GuestObjects.readSymbolObject, found, Bind.bind, Except.bind, Pure.pure, Except.pure, Except.map]

/-- At the key helper's checked symbol import, reading the pinned TotalSupply
    text returns a fresh symbol handle, with memory and other Host state intact.
    This starts at the Host import with the label's memory bytes in place. -/
theorem loaded_total_supply_symbol_from_memory {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyKeyImportsChecked artifact.core = true)
    (memoryExported : hasVisibleMemory artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (state : GuestLedger.State)
    (memory : Option MemoryState)
    (labelBytes : SymbolCodec.newFromLinearMemory memory 16732 11 = .ok supplySymbolBytes)
    (room : state.objects.size < 2^31) :
    artifact.core.imports[15]? = some storageSymbolImport ∧
      VM.functionType artifact.core 15 = .ok storageReadAbi ∧
      LinkedLedger.contractFrameHost protocol artifact.core ctx nested storageSymbolImport
        #[.i64 (SorobanLean.Host.Value.fromU32 16732#32), .i64 (SorobanLean.Host.Value.fromU32 11#32)]
        memory state =
      ⟨.ok (some (.i64 (supplySymbolWire state))), memory, afterSupplySymbol state⟩ := by
  obtain ⟨imported, _, signature, _⟩ := of_decide_eq_true checked
  refine ⟨imported, found_function_type signature, ?_⟩
  rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _
    memoryExported rfl rfl (Or.inl (by decide)) rfl (by cases state.signedAuthorization <;> rfl)]
  have response : GuestSymbol.invoke storageSymbolImport
      #[.i64 (SorobanLean.Host.Value.fromU32 16732#32), .i64 (SorobanLean.Host.Value.fromU32 11#32)]
      memory state.objects =
      ⟨.ok (some (.i64 (supplySymbolWire state))), memory, (afterSupplySymbol state).objects⟩ :=
    GuestSymbol.new_from_memory_wire state.objects memory 16732 11 supplySymbolBytes labelBytes room
  have routed : GuestLedger.route storageSymbolImport = some .symbol := rfl
  unfold GuestLedger.invoke
  rw [routed]
  simp [response, afterSupplySymbol]

private def supplySymbolEntry (state : GuestLedger.State) : GuestObjects.VectorEntry :=
  ⟨.symbol supplySymbolBytes, some (supplySymbolWire state)⟩

/-- When the key helper passes the fresh symbol handle in its one-word buffer,
    the linked vector import produces a handle decoding to `[TotalSupply]`.
    The lemma accounts for the fresh symbol and vector allocations. The
    compiled buffer writes must establish the memory premise. -/
theorem loaded_total_supply_vector_from_memory {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyKeyImportsChecked artifact.core = true)
    (memoryExported : hasVisibleMemory artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (state : GuestLedger.State)
    (memory : Option MemoryState) (start : BitVec 32)
    (wordAt : GuestValueMemory.readWords memory start.toNat 1 = .ok [supplySymbolWire state])
    (room : state.objects.size + 1 < 2^31) :
    let table := (afterSupplySymbol state).objects
    let wire := GuestObjects.reference table.size 75
    let result := { state with objects := table.push (.vector [supplySymbolEntry state]) }
    artifact.core.imports[11]? = some storageVectorImport ∧
      VM.functionType artifact.core 11 = .ok storageReadAbi ∧
      LinkedLedger.contractFrameHost protocol artifact.core ctx nested storageVectorImport
        #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 1#32)]
        memory (afterSupplySymbol state) = ⟨.ok (some (.i64 wire)), memory, result⟩ ∧
      GuestInt256.decode result.objects wire = .ok supplyKey := by
  intro table wire result
  obtain ⟨_, imported, _, signature⟩ := of_decide_eq_true checked
  have tableRoom : table.size < 2^31 := by
    simpa [table, afterSupplySymbol] using room
  refine ⟨imported, found_function_type signature, ?_, ?_⟩
  · have symbol := supply_symbol_decoded state (by omega)
    have read : GuestVector.readFromMemory table memory start.toNat 1 = .ok [supplySymbolEntry state] := by
      unfold GuestVector.readFromMemory
      rw [wordAt]
      simp [GuestVector.readEntry, table, symbol, supplySymbolEntry, Bind.bind, Except.bind,
        Pure.pure, Except.pure, Except.mapError]
    rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _
      memoryExported rfl rfl (Or.inl (by decide)) rfl
      (by dsimp only [afterSupplySymbol]; cases state.signedAuthorization <;> rfl)]
    have response : GuestVector.invoke storageVectorImport
        #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 1#32)]
        memory table = ⟨.ok (some (.i64 wire)), memory, result.objects⟩ :=
      GuestVector.new_from_memory_wire table memory start 1 [supplySymbolEntry state] read tableRoom
    have routed : GuestLedger.route storageVectorImport = some .vector := rfl
    unfold GuestLedger.invoke
    rw [routed]
    change (⟨(GuestVector.invoke storageVectorImport _ memory table).result,
      (GuestVector.invoke storageVectorImport _ memory table).memory,
      { afterSupplySymbol state with
        objects := (GuestVector.invoke storageVectorImport _ memory table).state }⟩ :
        VM.HostReply GuestLedger.State) = _
    rw [response]
    rfl
  · have located := GuestObjects.alloc_lookup table (.vector [supplySymbolEntry state]) tableRoom
    change GuestObjects.lookup result.objects wire = .ok (.vector [supplySymbolEntry state]) at located
    unfold GuestInt256.decode
    rw [show SorobanLean.Host.Value.rawTag wire = 75 from GuestObjects.rawTag_reference table.size 75]
    change (GuestObjects.readVector result.objects wire).map RuntimeVal.vector = .ok supplyKey
    simp [GuestObjects.readVector, GuestObjects.vectorEntries, located, supplyKey, supplySymbolEntry,
      supplySymbolBytes, Bind.bind, Except.bind, Pure.pure, Except.pure, Except.map]

def totalSupplyLayoutChecked (wasm : Module) : Bool :=
  (wasm.globals[0]?).any (fun decl => decl.mutable && decide (decl.init = .i32 16384)) &&
  ((VM.instantiate wasm).toOption.bind (·.memory)).any fun memory =>
    decide ((Memory.loadU 32 4 memory.bytes 16552 0).toOption = some 0 ∧
      ((SymbolCodec.newFromLinearMemory (some memory) 16732 11).map (·.data)).toOption =
        some supplySymbolBytes.data)

/-- The checked Position NFT instance has the stack global expected by the
    key builder, the zero discriminant for TotalSupply at 16552, and the
    eleven-byte TotalSupply symbol at 16732. This concerns the VM instance
    before any guest instruction. -/
theorem loaded_total_supply_initial_memory {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyLayoutChecked artifact.core = true)
    (inst : VM.Instance) (instantiated : VM.instantiate artifact.core = .ok inst) :
    ∃ memory global, inst.memory = some memory ∧ artifact.core.globals[0]? = some global ∧
      global.mutable = true ∧ global.init = .i32 16384 ∧
      Memory.loadU 32 4 memory.bytes 16552 0 = .ok 0 ∧
      SymbolCodec.newFromLinearMemory (some memory) 16732 11 = .ok supplySymbolBytes := by
  unfold totalSupplyLayoutChecked at checked
  obtain ⟨declaration, data⟩ := Bool.and_eq_true_iff.mp checked
  simp only [instantiated, Except.toOption, Option.bind_some] at data
  cases decl : artifact.core.globals[0]? with
  | none => simp [decl] at declaration
  | some global =>
    simp only [decl, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] at declaration
    cases mem : inst.memory with
    | none => simp [mem] at data
    | some memory =>
      simp only [mem, Option.any_some] at data
      obtain ⟨discriminant, labelData⟩ := of_decide_eq_true data
      refine ⟨memory, global, rfl, rfl, declaration.1, declaration.2, ?_, ?_⟩
      · cases load : Memory.loadU 32 4 memory.bytes 16552 0 <;> simp_all [Except.toOption]
      · cases label : SymbolCodec.newFromLinearMemory (some memory) 16732 11 with
        | error trap => simp [label, Except.map] at labelData
        | ok actual =>
          have same : actual.data = supplySymbolBytes.data := by
            simpa [label, Except.map] using labelData
          exact congrArg Except.ok (ByteArray.ext same)

private def stackAlloc : List Instr :=
  [.globalGet 0, .const (.i32 16), .numeric (.bin .i32 .sub), .localTee 1, .globalSet 0]

private def keySelector : List Instr :=
  [.localGet 0, .memory (.load .i32 4 false 2 0), .const (.i32 1),
    .numeric (.bin .i32 .sub), .brTable #[1, 2, 3, 4] 0]

private def symbolArguments : List Instr :=
  [.localGet 1, .const (.i32 16732), .const (.i32 11)]

private def keyLeaf (rest : List Instr) : List Instr :=
  .block none keySelector :: (symbolArguments ++ .call 28 :: rest)

private def wrapKeyBlocks (continuations : List (List Instr)) (leaf : List Instr) : List Instr :=
  match continuations with
  | [] => leaf
  | tail :: more => .block none (wrapKeyBlocks more leaf) :: tail

private def unwrapKeyBlocks : Nat → List Instr → Option (List (List Instr) × List Instr)
  | 0, code => some ([], code)
  | depth + 1, .block none body :: tail => do
    let (continuations, leaf) ← unwrapKeyBlocks depth body
    return (tail :: continuations, leaf)
  | _ + 1, _ => none

private theorem unwrap_sound {depth : Nat} {code : List Instr}
    {continuations : List (List Instr)} {leaf : List Instr}
    (parsed : unwrapKeyBlocks depth code = some (continuations, leaf)) :
    code = wrapKeyBlocks continuations leaf ∧ continuations.length = depth := by
  induction depth generalizing code continuations leaf with
  | zero =>
    simp only [unwrapKeyBlocks, Option.some.injEq, Prod.mk.injEq] at parsed
    obtain ⟨rfl, rfl⟩ := parsed
    exact ⟨rfl, rfl⟩
  | succ depth ih =>
    cases code with
    | nil => simp [unwrapKeyBlocks] at parsed
    | cons first tail =>
      cases first <;> try (simp [unwrapKeyBlocks] at parsed)
      case block output body =>
        cases output with
        | some output => simp [unwrapKeyBlocks] at parsed
        | none =>
          cases inner : unwrapKeyBlocks depth body with
          | none => simp [unwrapKeyBlocks, inner, Bind.bind, Option.bind] at parsed
          | some result =>
            obtain ⟨remaining, found⟩ := result
            obtain ⟨bodyShape, size⟩ := ih inner
            simp [unwrapKeyBlocks, inner, Bind.bind, Option.bind, Pure.pure] at parsed
            obtain ⟨rfl, rfl⟩ := parsed
            simp [wrapKeyBlocks, bodyShape, size]

private def selectorAfterAlloc : List Instr → Option (List Instr)
  | .globalGet 0 :: .const (.i32 space) :: .numeric (.bin .i32 .sub) :: .localTee 1 :: .globalSet 0 :: rest =>
    if space = 16 then some rest else none
  | _ => none

private def selectionAfterZero : List Instr → Option (List Instr)
  | .block none [.localGet 0, .memory (.load .i32 4 false 2 offset), .const (.i32 one),
      .numeric (.bin .i32 .sub), .brTable targets 0] ::
      .localGet 1 :: .const (.i32 labelPtr) :: .const (.i32 labelLen) :: .call 28 :: rest =>
      if offset = 0 ∧ one = 1 ∧ targets = #[1, 2, 3, 4] ∧ labelPtr = 16732 ∧ labelLen = 11
      then some rest else none
  | _ => none

private def keyContinuations (wasm : Module) : Option (List (List Instr)) := do
  let fn ← wasm.functions[59 - wasm.imports.size]?
  let afterAlloc ← selectorAfterAlloc fn.body
  (unwrapKeyBlocks 7 afterAlloc).map Prod.fst

private def totalSupplyBranchLookup (wasm : Module) : Option (List Instr) := do
  let fn ← wasm.functions[59 - wasm.imports.size]?
  let afterAlloc ← selectorAfterAlloc fn.body
  let (_, leaf) ← unwrapKeyBlocks 7 afterAlloc
  selectionAfterZero leaf

private def keyFunctionSignature : FuncType := ⟨#[.i32], some .i64⟩

def totalSupplyKeyDispatchChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 59 ∧ (VM.functionType wasm 59).toOption = some keyFunctionSignature) &&
  (wasm.functions[59 - wasm.imports.size]?).any fun fn =>
    decide (fn.locals = #[(1, .i32), (2, .i64)]) &&
      ((selectorAfterAlloc fn.body).bind (unwrapKeyBlocks 7)).any fun parsed =>
        (selectionAfterZero parsed.2).isSome

private theorem allocator_sound {code rest : List Instr}
    (parsed : selectorAfterAlloc code = some rest) : code = stackAlloc ++ rest := by
  unfold selectorAfterAlloc at parsed
  split at parsed
  · split at parsed
    · rename_i space tail fixed
      rw [fixed, Option.some.inj parsed]
      rfl
    · contradiction
  · contradiction

private theorem selection_sound {code rest : List Instr}
    (parsed : selectionAfterZero code = some rest) : code = keyLeaf rest := by
  unfold selectionAfterZero at parsed
  split at parsed
  · split at parsed
    · rename_i guard
      obtain ⟨rfl, rfl, rfl, rfl, rfl⟩ := guard
      cases Option.some.inj parsed
      rfl
    · contradiction
  · contradiction

private theorem checked_key_dispatch {wasm : Module} (checked : totalSupplyKeyDispatchChecked wasm = true) :
    wasm.imports.size ≤ 59 ∧ VM.functionType wasm 59 = .ok keyFunctionSignature ∧
    ∃ fn continuations tail, wasm.functions[59 - wasm.imports.size]? = some fn ∧
      fn.locals = #[(1, .i32), (2, .i64)] ∧ continuations.length = 7 ∧
      fn.body = stackAlloc ++ wrapKeyBlocks continuations (keyLeaf tail) ∧
      keyContinuations wasm = some continuations ∧ totalSupplyBranchLookup wasm = some tail := by
  obtain ⟨abi, body⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, signature⟩ := of_decide_eq_true abi
  refine ⟨defined, found_function_type signature, ?_⟩
  cases found : wasm.functions[59 - wasm.imports.size]? with
  | none => simp [found] at body
  | some fn =>
    simp only [found, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] at body
    obtain ⟨locals, shape⟩ := body
    cases allocation : selectorAfterAlloc fn.body with
    | none => simp [allocation] at shape
    | some rest =>
      cases selector : unwrapKeyBlocks 7 rest with
      | none => simp [allocation, selector] at shape
      | some pair =>
        obtain ⟨continuations, leaf⟩ := pair
        simp only [allocation, Option.bind_some, selector, Option.any_some] at shape
        cases selected : selectionAfterZero leaf with
        | none => simp [selected] at shape
        | some tail =>
          obtain ⟨wrapped, depth⟩ := unwrap_sound selector
          refine ⟨fn, continuations, tail, rfl, locals, depth,
            (allocator_sound allocation).trans (by rw [wrapped, selection_sound selected]), ?_, ?_⟩
          · simp [keyContinuations, Bind.bind, Option.bind, found, allocation, selector]
          · simp [totalSupplyBranchLookup, Bind.bind, Option.bind, found, allocation, selector, selected]

private def keyLabels (base : List VM.Label) (continuations : List (List Instr)) : List VM.Label :=
  continuations.foldl (fun labels tail => ⟨.block, none, [], tail⟩ :: labels) base

private def keyFrame (state : VM.State σ) (code : List Instr) (labels : List VM.Label)
    (stack : List Value := []) : VM.State σ :=
  { state with frame := { state.frame with code, labels, stack } }

private theorem enters_key_blocks (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (leaf : List Instr) (continuations : List (List Instr)) (base : List VM.Label) :
    VM.Advances (VM.step wasm hostFn limits)
      (keyFrame state (wrapKeyBlocks continuations leaf) base)
      (keyFrame state leaf (keyLabels base continuations)) := by
  induction continuations generalizing base with
  | nil => exact .refl
  | cons tail remaining ih =>
    exact .next rfl (ih (⟨.block, none, [], tail⟩ :: base))

private theorem load_selector_zero (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (rest : List Instr) (memory : MemoryState)
    (memoryPresent : state.inst.memory = some memory)
    (discriminant : Memory.loadU 32 4 memory.bytes 16552 0 = .ok 0) :
    let op := MemoryOp.load .i32 4 false 2 0
    let before := atReturn state (.memory op :: rest) [.i32 16552]
    VM.step wasm hostFn limits before = .next (atReturn state rest [.i32 0]) := by
  intro op before
  have read : Operands.evalMemory op state.inst.memory [.i32 16552#32] = .ok (some memory, [.i32 0#32]) := by
    rw [memoryPresent]
    change Operands.evalMemory (.load .i32 4 false 2 0) (some memory) [.i32 16552] = _
    rw [Operands.load_step memory 16552 0 .i32 4 2 false [] (by decide)]
    change ((Memory.loadU 32 4 memory.bytes 16552 0).mapError Trap.memory).map _ = _
    rw [discriminant]
    rfl
  let done : Except Trap (VM.Step σ) := do
    let (updatedMemory, resultStack) ← Operands.evalMemory op state.inst.memory [.i32 16552#32]
    return .next { (atReturn state rest resultStack) with inst := { state.inst with memory := updatedMemory } }
  change (match done with
    | .error trap => VM.Step.done (.error trap) before
    | .ok transition => transition) = _
  simp [done, read]
  rw [← memoryPresent]
  rfl

private def symbolCallFrame (inst : VM.Instance) (initial : σ)
    (continuations : List (List Instr)) (tail : List Instr) : VM.State σ :=
  let before := awaitingKey inst initial
  { before with
    frame := {
      result := some .i64
      locals := #[.i32 16552, .i32 16368, .i64 0, .i64 0]
      code := .call 28 :: tail
      stack := [.i32 11, .i32 16732, .i32 16368]
      labels := keyLabels [] continuations }
    callers := { before.frame with
      code := [Instr.localTee 0, .const (.i64 2), .call 24] ++ totalSupplyLookup
      stack := [] } :: before.callers
    inst := { inst with globals := inst.globals.setIfInBounds 0 (.i32 16368) } }

/-- From the public lookup's call to the key builder, the artifact's zero
    discriminant selects the symbol-construction arm. No memory write or
    Host import occurs before this call of the compiled symbol helper. -/
theorem loaded_total_supply_selects_key_symbol {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (dispatchChecked : totalSupplyKeyDispatchChecked artifact.core = true)
    (layoutChecked : totalSupplyLayoutChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (initial : σ) (inst : VM.Instance)
    (instantiated : VM.instantiate artifact.core = .ok inst)
    (globalValue : inst.globals[0]? = some (.i32 16384))
    (localsRoom : 4 ≤ limits.locals) :
    ∃ continuations tail,
      keyContinuations artifact.core = some continuations ∧
      totalSupplyBranchLookup artifact.core = some tail ∧
      VM.Advances (VM.step artifact.core hostFn limits) (awaitingKey inst initial)
        (symbolCallFrame inst initial continuations tail) := by
  let wasm := artifact.core
  obtain ⟨defined, signature, fn, continuations, tail, code, locals, _, shape, joinsShape, leafShape⟩ :=
    checked_key_dispatch dispatchChecked
  obtain ⟨memory, decl, memoryPresent, globalFound, mutable, globalType, discriminant, _⟩ :=
    loaded_total_supply_initial_memory artifact layoutChecked inst instantiated
  let step := VM.step wasm hostFn limits
  let before := awaitingKey inst initial
  let rest := [.localTee 0, .const (.i64 2), .call 24] ++ totalSupplyLookup
  let blocks := wrapKeyBlocks continuations (keyLeaf tail)
  let entered := { before with
    frame := {
      result := some .i64
      locals := #[.i32 16552, .i32 0, .i64 0, .i64 0]
      code := stackAlloc ++ blocks }
    callers := { before.frame with code := rest, stack := [] } :: before.callers }
  have callKey : step before = .next entered := by
    have enteredKey := VM.call_defined_step wasm hostFn limits before rest 59
      keyFunctionSignature fn defined code signature
    have shapeLocals : (#[Value.i32 16552#32, .i32 0#32] ++ Array.replicate 2 (.i64 0#64)) =
        #[Value.i32 16552#32, .i32 0#32, .i64 0#64, .i64 0#64] := by decide
    simpa [step, before, awaitingKey, keyFunctionSignature, locals, shape, blocks, entered, rest,
      Value.type, ValType.zero, Nat.not_lt.mpr localsRoom, shapeLocals] using enteredKey
  let afterGet := atReturn entered (stackAlloc.drop 1 ++ blocks) [.i32 16384]
  have getStack : step entered = .next afterGet := by
    have got := VM.global_get_step wasm hostFn limits entered (stackAlloc.drop 1 ++ blocks) 0
    simpa [step, entered, before, awaitingKey, stackAlloc, afterGet, atReturn, globalValue] using got
  let toSet := { entered with frame := { entered.frame with
    locals := #[.i32 16552, .i32 16368, .i64 0, .i64 0]
    code := .globalSet 0 :: blocks
    stack := [.i32 16368] } }
  have reserve : VM.Advances step afterGet toSet := .next rfl (.next rfl (.next rfl .refl))
  let afterAlloc := { toSet with
    frame := { toSet.frame with code := blocks, stack := [] }
    inst := { inst with globals := inst.globals.setIfInBounds 0 (.i32 16368) } }
  have setStack : step toSet = .next afterAlloc := by
    have stored := VM.global_set_step wasm hostFn limits toSet blocks 0
    simpa [step, wasm, toSet, afterAlloc, entered, before, awaitingKey, Value.type, globalFound,
      mutable, globalType] using stored
  have blocksTrace := enters_key_blocks wasm hostFn limits afterAlloc (keyLeaf tail) continuations []
  let innerLabel : VM.Label := ⟨.block, none, [], symbolArguments ++ .call 28 :: tail⟩
  let outerLabels := keyLabels [] continuations
  let selected := keyFrame afterAlloc (keySelector.drop 1) (innerLabel :: outerLabels) [.i32 16552]
  have beforeSelection : VM.Advances step (keyFrame afterAlloc (keyLeaf tail) outerLabels) selected :=
    .next rfl (.next rfl .refl)
  let matched := keyFrame afterAlloc (keySelector.drop 2) (innerLabel :: outerLabels) [.i32 0]
  have selectZero : step selected = .next matched := by
    let remainder := keySelector.drop 2
    have loaded := load_selector_zero wasm hostFn limits selected remainder memory memoryPresent discriminant
    simpa [step, selected, matched, remainder, keyFrame, atReturn, keySelector] using loaded
  have chooseSymbol : VM.Advances step matched (symbolCallFrame inst initial continuations tail) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))
  exact ⟨continuations, tail, joinsShape, leafShape, .next callKey (.next getStack
    (reserve.trans (.next setStack (blocksTrace.trans (beforeSelection.trans (.next selectZero chooseSymbol))))))⟩

private def longSymbolGuard : List Instr :=
  [.localGet 2, .const (.i32 9), .numeric (.rel .i32 .gtU), .brIf 0]

private def longSymbolCode : List Instr :=
  [.localGet 1] ++ totalSupplyReturn ++ [.localGet 2] ++ totalSupplyReturn ++ [.call 15]

private def symbolMaker (short rest : List Instr) : List Instr :=
  .block (some .i64) (.block none (longSymbolGuard ++ short) :: longSymbolCode) :: rest

private def symbolFunctionBody (wasm : Module) : Option (List Instr) :=
  if 45 < wasm.imports.size then none
  else wasm.functions[45 - wasm.imports.size]?.map (·.body)

def totalSupplyLongSymbolChecked (wasm : Module) : Bool :=
  (symbolFunctionBody wasm).any fun code => match code with
    | .block (some .i64) [
        .block none (.localGet 2 :: .const (.i32 max) :: .numeric (.rel .i32 .gtU) :: .brIf 0 :: _),
        .localGet 1, .numeric (.extendI32 false), .const (.i64 firstShift),
        .numeric (.bin .i64 .shl), .const (.i64 firstTag), .numeric (.bin .i64 .or),
        .localGet 2, .numeric (.extendI32 false), .const (.i64 secondShift),
        .numeric (.bin .i64 .shl), .const (.i64 secondTag), .numeric (.bin .i64 .or), .call 15] :: _ =>
        decide (max = 9 ∧ firstShift = 32 ∧ firstTag = 4 ∧ secondShift = 32 ∧ secondTag = 4)
    | _ => false

private theorem checked_symbol_maker {wasm : Module} (checked : totalSupplyLongSymbolChecked wasm = true) :
    ∃ short rest, symbolFunctionBody wasm = some (symbolMaker short rest) := by
  unfold totalSupplyLongSymbolChecked at checked
  cases found : symbolFunctionBody wasm with
  | none => simp [found] at checked
  | some code =>
    simp only [Option.any_some, found] at checked
    split at checked
    · obtain ⟨rfl, rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
      exact ⟨_, _, rfl⟩
    · contradiction

private def longSymbolEntry (state : VM.State σ) (out : BitVec 32)
    (short rest : List Instr) : VM.State σ :=
  { state with frame := {
    result := none
    locals := #[.i32 out, .i32 16732, .i32 11, .i32 0, .i32 0, .i32 0, .i64 0]
    code := symbolMaker short rest } }

private def longSymbolImport (state : VM.State σ) (out : BitVec 32) (rest : List Instr) : VM.State σ :=
  { state with frame := {
    result := none
    locals := #[.i32 out, .i32 16732, .i32 11, .i32 0, .i32 0, .i32 0, .i64 0]
    stack := [.i64 (SorobanLean.Host.Value.fromU32 11), .i64 (SorobanLean.Host.Value.fromU32 16732)]
    labels := [⟨.block, some .i64, [], rest⟩]
    code := [.call 15] } }

private def advanceStraight (step : VM.State σ → VM.Step σ) : Nat → VM.State σ → Option (VM.State σ)
  | 0, state => some state
  | count + 1, state =>
    match step state with
    | .next next => advanceStraight step count next
    | .done .. => none

private theorem advanceStraight_sound {step : VM.State σ → VM.Step σ} {count : Nat}
    {before after : VM.State σ} (processed : advanceStraight step count before = some after) :
    VM.Advances step before after := by
  induction count generalizing before with
  | zero =>
    cases Option.some.inj processed
    exact .refl
  | succ count ih =>
    cases moved : step before with
    | next next => exact .next moved (ih (by simpa [advanceStraight, moved] using processed))
    | done cause final => simp [advanceStraight, moved] at processed

/-- The checked symbol maker takes the long-symbol branch for the eleven-byte
    label and reaches b/j with canonical U32 position and length. This
    segment starts in the compiled symbol maker with its call frame ready. -/
theorem loaded_total_supply_symbol_maker_reaches_import {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyLongSymbolChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (out : BitVec 32) :
    ∃ short rest, symbolFunctionBody artifact.core = some (symbolMaker short rest) ∧
      VM.Advances (VM.step artifact.core hostFn limits) (longSymbolEntry state out short rest)
        (longSymbolImport state out rest) := by
  obtain ⟨short, rest, body⟩ := checked_symbol_maker checked
  exact ⟨short, rest, body, advanceStraight_sound (count := 18) rfl⟩

private def symbolFnSignature : FuncType := ⟨#[.i32, .i32, .i32], none⟩
private def symbolWrapperAlloc : List Instr :=
  [.globalGet 0, .const (.i32 16), .numeric (.bin .i32 .sub), .localTee 3, .globalSet 0]
private def symbolWrapperCall : List Instr := [.localGet 3, .localGet 1, .localGet 2, .call 45]

private def symbolWrapperTail : List Instr → Option (List Instr)
  | .globalGet 0 :: .const (.i32 alloc) :: .numeric (.bin .i32 .sub) :: .localTee 3 ::
      .globalSet 0 :: .localGet 3 :: .localGet 1 :: .localGet 2 :: .call 45 :: tail =>
    if alloc = 16 then some tail else none
  | _ => none

private def wrapperCopyCode (wasm : Module) : Option (List Instr) := do
  let fn ← wasm.functions[28 - wasm.imports.size]?
  symbolWrapperTail fn.body

def totalSupplySymbolWrapperChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 28 ∧
    (VM.functionType wasm 28).toOption = some symbolFnSignature ∧
    (VM.functionType wasm 45).toOption = some symbolFnSignature) &&
  (wasm.functions[28 - wasm.imports.size]?).any
    (fun fn => decide (fn.locals = #[(1, .i32)]) && (symbolWrapperTail fn.body).isSome) &&
  (wasm.functions[45 - wasm.imports.size]?).any (fun fn => decide (fn.locals = #[(3, .i32), (1, .i64)]))

private theorem symbol_wrapper_sound {code tail : List Instr}
    (parsed : symbolWrapperTail code = some tail) : code = symbolWrapperAlloc ++ symbolWrapperCall ++ tail := by
  unfold symbolWrapperTail at parsed
  split at parsed
  · split at parsed
    · rename_i alloc concrete fixed
      rw [fixed, Option.some.inj parsed]
      rfl
    · contradiction
  · contradiction

private theorem symbol_wrapper_checked {wasm : Module} (checked : totalSupplySymbolWrapperChecked wasm = true)
    (longChecked : totalSupplyLongSymbolChecked wasm = true) :
    wasm.imports.size ≤ 28 ∧
    VM.functionType wasm 28 = .ok symbolFnSignature ∧ VM.functionType wasm 45 = .ok symbolFnSignature ∧
    ∃ wrapper maker tail short finish,
      wasm.functions[28 - wasm.imports.size]? = some wrapper ∧
      wasm.functions[45 - wasm.imports.size]? = some maker ∧
      wrapper.locals = #[(1, .i32)] ∧ maker.locals = #[(3, .i32), (1, .i64)] ∧
      wrapper.body = symbolWrapperAlloc ++ symbolWrapperCall ++ tail ∧
      maker.body = symbolMaker short finish := by
  obtain ⟨outer, longLocals⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨abi, wrapperShape⟩ := Bool.and_eq_true_iff.mp outer
  obtain ⟨defined, wrapperType, makerType⟩ := of_decide_eq_true abi
  refine ⟨defined, found_function_type wrapperType, found_function_type makerType, ?_⟩
  have makerDefined : ¬ 45 < wasm.imports.size := by omega
  obtain ⟨short, finish, makerShape⟩ := checked_symbol_maker longChecked
  simp only [symbolFunctionBody, makerDefined, ite_false] at makerShape
  cases wrapperFound : wasm.functions[28 - wasm.imports.size]? with
  | none => simp [wrapperFound] at wrapperShape
  | some wrapper =>
    simp only [wrapperFound, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] at wrapperShape
    cases wrapperTail : symbolWrapperTail wrapper.body with
    | none => simp [wrapperTail] at wrapperShape
    | some tail =>
      cases makerFound : wasm.functions[45 - wasm.imports.size]? with
      | none => simp [makerFound] at longLocals
      | some maker =>
        simp only [makerFound, Option.any_some, decide_eq_true_eq] at longLocals
        simp only [makerFound, Option.map_some, Option.some.injEq] at makerShape
        exact ⟨wrapper, maker, tail, short, finish, rfl, rfl, wrapperShape.1, longLocals,
          symbol_wrapper_sound wrapperTail, makerShape⟩

private def setSymbolStack (source : VM.State σ) : VM.State σ :=
  { source with inst := { source.inst with globals := source.inst.globals.setIfInBounds 0 (.i32 16352) } }

/-- The checked symbol-buffer wrapper runs from the call selected by the key
    dispatch into the long-symbol import. It allocates its Wasm stack frame
    and preserves memory and all Host state up to b/j. -/
theorem loaded_total_supply_enters_symbol_import {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (wrapperChecked : totalSupplySymbolWrapperChecked artifact.core = true)
    (longChecked : totalSupplyLongSymbolChecked artifact.core = true)
    (layoutChecked : totalSupplyLayoutChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (initial : σ) (inst : VM.Instance)
    (instantiated : VM.instantiate artifact.core = .ok inst)
    (hasStackGlobal : 0 < inst.globals.size) (localsRoom : 7 ≤ limits.locals)
    (continuations : List (List Instr)) (tail : List Instr) :
    ∃ ready rest short suffix,
      VM.Advances (VM.step artifact.core hostFn limits) (symbolCallFrame inst initial continuations tail)
        (longSymbolImport ready 16352 rest) ∧
      ready.host = initial ∧ ready.inst.memory = inst.memory ∧
      ready.inst.globals.size = inst.globals.size ∧
      symbolFunctionBody artifact.core = some (symbolMaker short rest) ∧
      wrapperCopyCode artifact.core = some suffix ∧
      ready.callers =
        { result := none, locals := #[.i32 16368, .i32 16732, .i32 11, .i32 16352], code := suffix } ::
        { (symbolCallFrame inst initial continuations tail).frame with stack := [], code := tail } ::
        (symbolCallFrame inst initial continuations tail).callers := by
  let wasm := artifact.core
  obtain ⟨defined, wrapperType, makerType, wrapper, maker, suffix, short, finish, wrapperFound,
    makerFound, wrapperLocals, makerLocals, wrapperBody, makerBody⟩ :=
      symbol_wrapper_checked wrapperChecked longChecked
  obtain ⟨_, _, _, mutableGlobal, isMutable, isI32, _, _⟩ :=
    loaded_total_supply_initial_memory artifact layoutChecked inst instantiated
  let step := VM.step wasm hostFn limits
  let before := symbolCallFrame inst initial continuations tail
  let wrapped := { before with
    frame := {
      result := none
      locals := #[.i32 16368, .i32 16732, .i32 11, .i32 0]
      code := symbolWrapperAlloc ++ symbolWrapperCall ++ suffix }
    callers := { before.frame with stack := [], code := tail } :: before.callers }
  have wrapperRoom : 4 ≤ limits.locals := by omega
  have wrap : step before = .next wrapped := by
    have used := VM.call_defined_step wasm hostFn limits before tail 28
      symbolFnSignature wrapper defined wrapperFound wrapperType
    have localsShape : (#[Value.i32 16368#32, .i32 16732#32, .i32 11#32] ++
        Array.replicate 1 (.i32 0#32)) = #[Value.i32 16368#32, .i32 16732#32, .i32 11#32, .i32 0#32] := by decide
    simpa [step, before, wrapped, symbolCallFrame, symbolFnSignature, wrapperLocals, wrapperBody,
      Value.type, ValType.zero, Nat.not_lt.mpr wrapperRoom, localsShape] using used
  have hasGlobal : wrapped.inst.globals[0]? = some (.i32 16368) := by
    change (inst.globals.setIfInBounds 0 (.i32 16368))[0]? = _
    rw [Array.getElem?_setIfInBounds_self_of_lt hasStackGlobal]
  let obtained := atReturn wrapped (symbolWrapperAlloc.drop 1 ++ symbolWrapperCall ++ suffix) [.i32 16368]
  have getGlobal : step wrapped = .next obtained := by
    have got := VM.global_get_step wasm hostFn limits wrapped
      (symbolWrapperAlloc.drop 1 ++ symbolWrapperCall ++ suffix) 0
    rw [hasGlobal] at got
    exact got
  let allocated := { wrapped with frame := {
    wrapped.frame with
    locals := #[.i32 16368, .i32 16732, .i32 11, .i32 16352]
    code := Instr.globalSet 0 :: symbolWrapperCall ++ suffix
    stack := [.i32 16352] } }
  have allocation : VM.Advances step obtained allocated := advanceStraight_sound (count := 3) rfl
  let reserved := atReturn (setSymbolStack allocated) (symbolWrapperCall ++ suffix) []
  have setGlobal : step allocated = .next reserved := by
    have set := VM.global_set_step wasm hostFn limits allocated (symbolWrapperCall ++ suffix) 0
    simpa [step, wasm, allocated, reserved, setSymbolStack, atReturn, Value.type,
      mutableGlobal, isMutable, isI32] using set
  let preCall := atReturn reserved [] [.i32 11, .i32 16732, .i32 16352]
  have prepareMaker : VM.Advances step reserved
      (atReturn preCall (.call 45 :: suffix) [.i32 11, .i32 16732, .i32 16352]) :=
    advanceStraight_sound (count := 3) rfl
  let ready := { preCall with callers := { preCall.frame with stack := [], code := suffix } :: preCall.callers }
  have enterMaker : step (atReturn preCall (.call 45 :: suffix) [.i32 11, .i32 16732, .i32 16352]) =
      .next (longSymbolEntry ready 16352 short finish) := by
    have makerDefined : wasm.imports.size ≤ 45 := Nat.le_trans defined (by decide)
    have entered := VM.call_defined_step wasm hostFn limits preCall suffix 45 symbolFnSignature maker
      makerDefined makerFound makerType
    have makerShape : (#[Value.i32 16352#32, .i32 16732#32, .i32 11#32] ++
        (Array.replicate 3 (.i32 0#32)).push (.i64 0#64)) =
        #[Value.i32 16352#32, .i32 16732#32, .i32 11#32, .i32 0#32, .i32 0#32, .i32 0#32,
          .i64 0#64] := by decide
    simpa [step, preCall, atReturn, ready, longSymbolEntry, symbolFnSignature, makerLocals,
      makerBody, Value.type, ValType.zero, Nat.not_lt.mpr localsRoom, makerShape] using entered
  have makerPath : VM.Advances step (longSymbolEntry ready 16352 short finish)
      (longSymbolImport ready 16352 finish) := advanceStraight_sound (count := 18) rfl
  have makerDefined : ¬ 45 < wasm.imports.size :=
    Nat.not_lt.mpr (Nat.le_trans defined (by decide))
  have makerResult : symbolFunctionBody wasm = some (symbolMaker short finish) := by
    have makerInWasm : wasm.functions[45 - wasm.imports.size]? = some maker := makerFound
    simp [symbolFunctionBody, makerDefined, makerInWasm, makerBody]
  have wrapperResult : wrapperCopyCode wasm = some suffix := by
    have wrapperInWasm : wasm.functions[28 - wasm.imports.size]? = some wrapper := wrapperFound
    unfold wrapperCopyCode
    rw [wrapperInWasm]
    change symbolWrapperTail wrapper.body = some suffix
    rw [wrapperBody]
    rfl
  exact ⟨ready, finish, short, suffix, .next wrap (.next getGlobal (allocation.trans
    (.next setGlobal (prepareMaker.trans (.next enterMaker makerPath))))),
    rfl, rfl, by simp [ready, preCall, reserved, setSymbolStack, allocated, wrapped, before,
      atReturn, symbolCallFrame], makerResult, wrapperResult, rfl⟩

private def writeWord (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)

private def symbolResultCode : List Instr :=
  [.localSet 6, .localGet 0, .const (.i64 0), writeWord 0,
    .localGet 0, .localGet 6, writeWord 8]

def totalSupplySymbolResultChecked (wasm : Module) : Bool :=
  (symbolFunctionBody wasm).any fun body => match body with
    | [.block (some .i64) _, .localSet 6, .localGet 0, .const (.i64 status),
        .memory (.store .i64 8 3 first), .localGet 0, .localGet 6, .memory (.store .i64 8 3 last)] =>
      decide (status = 0 ∧ first = 0 ∧ last = 8)
    | _ => false

private theorem checked_symbol_result {wasm : Module} (checked : totalSupplySymbolResultChecked wasm = true)
    {short rest : List Instr} (body : symbolFunctionBody wasm = some (symbolMaker short rest)) :
    rest = symbolResultCode := by
  unfold totalSupplySymbolResultChecked at checked
  simp only [body, Option.any_some, symbolMaker] at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rename_i shape
    exact congrArg List.tail shape
  · contradiction

private theorem take_memory_step (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (offset : BitVec 32) (rest : List Instr)
    (inStack outStack : List Value) (nextMemory : Option MemoryState)
    (evaluated : Operands.evalMemory (.store .i64 8 3 offset) state.inst.memory inStack = .ok (nextMemory, outStack)) :
    VM.step wasm hostFn limits (atReturn state (writeWord offset :: rest) inStack) =
      .next { (atReturn state rest outStack) with inst := { state.inst with memory := nextMemory } } := by
  let before := atReturn state (writeWord offset :: rest) inStack
  let done : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory (.store .i64 8 3 offset) state.inst.memory inStack
    return .next { (atReturn state rest stack) with inst := { state.inst with memory } }
  change (match done with
    | .error trap => VM.Step.done (.error trap) before
    | .ok transition => transition) = _
  simp [done, evaluated]
  rfl

private theorem take_i64_store (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (rest : List Instr) (pointer offset : BitVec 32)
    (word : Wire) (memory : MemoryState) (written : Memory.LinearMemory)
    (present : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes pointer offset 8 word = .ok written) :
    VM.step wasm hostFn limits (atReturn state (writeWord offset :: rest) [.i64 word, .i32 pointer]) =
      .next { (atReturn state rest []) with
        inst := { state.inst with memory := some { memory with bytes := written } } } := by
  apply take_memory_step
  rw [present]
  have useStore := Operands.store_step memory pointer offset .i64 8 3 word [] (by decide)
  simp only [Operands.pack] at useStore
  rw [useStore]
  change (Except.map _ ((Memory.store memory.bytes pointer offset 8 word).mapError Trap.memory)) = _
  rw [stored]
  rfl

private theorem bounded_i64_store (memory : Memory.LinearMemory) (pointer offset : BitVec 32)
    (word : Wire) (bounds : Memory.effectiveAddress pointer offset + 8 ≤ memory.size) :
    ∃ written, Memory.store memory pointer offset 8 word = .ok written := by
  unfold Memory.store
  rw [ite_eq_left bounds]
  exact ⟨_, rfl⟩

set_option maxHeartbeats 600000 in
/-- With the checked symbol return frame and a sufficient Wasm stack buffer,
    the maker calls b/j and writes its status and symbol reference. It preserves
    other Host state and specifies the exact linear-memory stores. -/
theorem loaded_total_supply_writes_symbol_result {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (longChecked : totalSupplyLongSymbolChecked artifact.core = true)
    (resultChecked : totalSupplySymbolResultChecked artifact.core = true)
    (keyImportsChecked : totalSupplyKeyImportsChecked artifact.core = true)
    (memoryExported : hasVisibleMemory artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (mem : state.inst.memory = some memory)
    (labelBytes : SymbolCodec.newFromLinearMemory (some memory) 16732 11 = .ok supplySymbolBytes)
    (room : state.host.objects.size < 2^31) (stackFits : 16368 ≤ memory.bytes.size) :
    ∃ statusBytes written final,
      Memory.store memory.bytes 16352 0 8 (0#64) = .ok statusBytes ∧
      Memory.store statusBytes 16352 8 8 (supplySymbolWire state.host) = .ok written ∧
      VM.Advances (VM.step artifact.core (LinkedLedger.contractFrameHost protocol artifact.core ctx nested) limits)
        (longSymbolImport state 16352 symbolResultCode) final ∧
      final.frame.result = none ∧ final.frame.code = [] ∧ final.frame.stack = [] ∧ final.frame.labels = [] ∧
      final.inst.memory = some { memory with bytes := written } ∧ final.inst.globals = state.inst.globals ∧
      final.callers = state.callers ∧ final.host = afterSupplySymbol state.host := by
  let wasm := artifact.core
  let hostFn := LinkedLedger.contractFrameHost protocol wasm ctx nested
  let step := VM.step wasm hostFn limits
  obtain ⟨short, rest, shape⟩ := checked_symbol_maker longChecked
  have resultShape := checked_symbol_result resultChecked shape
  subst rest
  obtain ⟨imported, types, reply⟩ :=
    loaded_total_supply_symbol_from_memory artifact keyImportsChecked memoryExported ctx nested
      state.host (some memory) labelBytes room
  have isImport : 15 < wasm.imports.size := by
    by_cases inside : 15 < wasm.imports.size
    · exact inside
    · rw [Array.getElem?_eq_none (Nat.le_of_not_gt inside)] at imported
      contradiction
  let before := longSymbolImport state 16352 symbolResultCode
  let symbol := supplySymbolWire state.host
  let updated := { before with «host» := afterSupplySymbol state.host }
  let fromImport := atReturn updated [] [.i64 symbol]
  have called : step before = .next fromImport := by
    have used := VM.call_import_step wasm hostFn limits before [] 15 storageReadAbi storageSymbolImport
      isImport imported types
    simp [before, longSymbolImport, storageReadAbi, Value.type] at used
    have delivered : hostFn storageSymbolImport
        #[.i64 (SorobanLean.Host.Value.fromU32 16732#32), .i64 (SorobanLean.Host.Value.fromU32 11#32)]
        (some memory) state.host =
        ⟨.ok (some (.i64 symbol)), some memory, afterSupplySymbol state.host⟩ := reply
    rw [mem, delivered, ← mem] at used
    simpa [step, before, longSymbolImport, fromImport, atReturn, updated, Value.type] using used
  let endBlock := atReturn { fromImport with frame := { fromImport.frame with labels := [] } }
    symbolResultCode [.i64 symbol]
  have ended : step fromImport = .next endBlock := by
    have used := VM.end_label_step wasm hostFn limits fromImport ⟨.block, some .i64, [], symbolResultCode⟩ [] rfl
    simpa [step, endBlock, fromImport, before, longSymbolImport, atReturn, updated, Value.type] using used
  let withWire := { endBlock with frame := { endBlock.frame with
    locals := #[.i32 16352, .i32 16732, .i32 11, .i32 0, .i32 0, .i32 0, .i64 symbol] } }
  let statusRest := symbolResultCode.drop 4
  let firstWriteFrame := atReturn withWire (writeWord 0 :: statusRest) [.i64 0, .i32 16352]
  have writeStatusArgs : VM.Advances step endBlock firstWriteFrame := advanceStraight_sound (count := 3) rfl
  have statusFits : Memory.effectiveAddress 16352 0 + 8 ≤ memory.bytes.size := by
    change 16360 ≤ memory.bytes.size
    omega
  obtain ⟨status, statusStored⟩ := bounded_i64_store memory.bytes 16352 0 0 statusFits
  let withStatus := { withWire with inst := { withWire.inst with memory := some { memory with bytes := status } } }
  have writeStatus : step firstWriteFrame = .next (atReturn withStatus statusRest []) :=
    take_i64_store wasm hostFn limits withWire statusRest 16352 0 0 memory status mem statusStored
  have statusSize := (Memory.store_spec statusStored).1
  have symbolFits : Memory.effectiveAddress 16352 8 + 8 ≤ status.size := by
    change 16368 ≤ status.size
    omega
  obtain ⟨written, symbolStored⟩ := bounded_i64_store status 16352 8 symbol symbolFits
  let symbolWrite := atReturn withStatus [writeWord 8] [.i64 symbol, .i32 16352]
  have writeSymbolArgs : VM.Advances step (atReturn withStatus statusRest []) symbolWrite :=
    advanceStraight_sound (count := 2) rfl
  let final := { (atReturn withStatus [] []) with
    inst := { withStatus.inst with memory := some { memory with bytes := written } } }
  have writeSymbol : step symbolWrite = .next final := by
    have present : withStatus.inst.memory = some { memory with bytes := status } := rfl
    have ran := take_i64_store wasm hostFn limits withStatus [] 16352 8 symbol
      { memory with bytes := status } written present symbolStored
    simpa only [step, symbolWrite, final] using ran
  refine ⟨status, written, final, statusStored, symbolStored, ?_, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  exact .next called (.next ended (writeStatusArgs.trans (.next writeStatus
    (writeSymbolArgs.trans (.next writeSymbol .refl)))))

/-- The two checked result writes can be read with the widths used by the
    symbol wrapper. The second store leaves the four-byte status intact. -/
theorem reads_total_supply_symbol_result
    (original status written : Memory.LinearMemory) (symbol : Wire)
    (statusStore : Memory.store original 16352 0 8 (0#64) = .ok status)
    (symbolStore : Memory.store status 16352 8 8 symbol = .ok written)
    (bounds : 16368 ≤ original.size) :
    Memory.loadU 32 4 written 16352 0 = .ok 0 ∧
      Memory.loadU 64 8 written 16352 8 = .ok symbol := by
  obtain ⟨statusSize, statusAt, _⟩ := Memory.store_spec statusStore
  obtain ⟨writtenSize, _, unchanged⟩ := Memory.store_spec symbolStore
  have readStatusFits : 16352 + 4 ≤ written.size := by omega
  have statusBytes : Memory.readBytes written 16352 4 = [0#8, 0#8, 0#8, 0#8] := by
    apply List.ext_getElem?
    intro index
    by_cases within : index < 4
    · rw [Memory.readBytes_get readStatusFits within]
      have beforeSymbol : 16352 + index < Memory.effectiveAddress 16352 8 := by
        change 16352 + index < 16360
        omega
      rw [unchanged _ (.inl beforeSymbol)]
      have firstByte := statusAt index (by omega)
      have zeroByte : status[16352 + index]? = some 0#8 := by
        simpa only [show Memory.effectiveAddress 16352 0 = 16352 by rfl, BitVec.toNat_zero,
          Nat.zero_div] using firstByte
      rw [zeroByte, List.getElem?_eq_getElem (by simpa using within)]
      have indexCases : index = 0 ∨ index = 1 ∨ index = 2 ∨ index = 3 := by omega
      rcases indexCases with rfl | rfl | rfl | rfl <;> rfl
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length readStatusFits]; omega),
          List.getElem?_eq_none (by simpa using Nat.le_of_not_gt within)]
  constructor
  · unfold Memory.loadU Memory.load
    have fits : Memory.effectiveAddress 16352 0 + 4 ≤ written.size := readStatusFits
    rw [ite_eq_left fits]
    change (Except.ok (BitVec.ofNat 32 (Memory.assembleLE (Memory.readBytes written 16352 4)))).map
      (BitVec.setWidth 32) = _
    rw [statusBytes]
    rfl
  · have roundtrip := Memory.store_load_roundtrip status 16352 8 8 symbol
    have fits : Memory.effectiveAddress 16352 8 + 8 ≤ status.size := by
      change 16368 ≤ status.size
      omega
    rw [symbolStore, ite_eq_left fits] at roundtrip
    change (Memory.load written 16352 8 8).map BitVec.toNat =
      .ok (symbol.toNat % 256^8) at roundtrip
    have limited : symbol.toNat % 256^8 = symbol.toNat := Nat.mod_eq_of_lt symbol.isLt
    rw [limited] at roundtrip
    have raw : (Memory.loadU 64 8 written 16352 8).map BitVec.toNat = .ok symbol.toNat :=
      (Memory.loadU_spec written 16352 8 64 8 (by decide)).trans roundtrip
    cases decoded : Memory.loadU 64 8 written 16352 8 with
    | error trap =>
      rw [decoded] at raw
      change Except.error trap = Except.ok symbol.toNat at raw
      cases raw
    | ok read =>
      rw [decoded] at raw
      change Except.ok read.toNat = Except.ok symbol.toNat at raw
      exact congrArg Except.ok (BitVec.eq_of_toNat_eq (Except.ok.inj raw))

private def readSymbolStatus : Instr := .memory (.load .i32 4 false 2 0)
private def readSymbolWord : Instr := .memory (.load .i64 8 false 3 8)

private def copySymbolSuccess : List Instr :=
  [.localGet 0, .localGet 3, readSymbolWord, writeWord 8, .const (.i64 0)]

private def copySymbolFinish : List Instr :=
  [writeWord 0, .localGet 3, .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0]

private def copySymbol : List Instr :=
  [.localGet 0, .localGet 3, readSymbolStatus, .ite (some .i64) [.const (.i64 1)] copySymbolSuccess] ++
    copySymbolFinish

def totalSupplyReadbackChecked (wasm : Module) : Bool :=
  (wrapperCopyCode wasm).any fun words => match words with
  | [.localGet 0, .localGet 3, .memory (.load .i32 4 false 2 statusOffset),
      .ite (some .i64) [.const (.i64 failure)] [
        .localGet 0, .localGet 3, .memory (.load .i64 8 false 3 readOffset),
        .memory (.store .i64 8 3 writeOffset), .const (.i64 success)],
      .memory (.store .i64 8 3 statusStore), .localGet 3, .const (.i32 releaseStack),
      .numeric (.bin .i32 .add), .globalSet 0] =>
    decide (statusOffset = 0 ∧ failure = 1 ∧ readOffset = 8 ∧ writeOffset = 8 ∧ success = 0 ∧
      statusStore = 0 ∧ releaseStack = 16)
  | _ => false

private theorem checked_readback {wasm : Module} (checked : totalSupplyReadbackChecked wasm = true) :
    wrapperCopyCode wasm = some copySymbol := by
  unfold totalSupplyReadbackChecked at checked
  cases found : wrapperCopyCode wasm with
  | none => simp [found] at checked
  | some tail =>
    simp only [found, Option.any_some] at checked
    split at checked
    · obtain ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
      rfl
    · contradiction

private theorem checked_memory_load_step (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (width : ValType) (length align : Nat) (offset pointer : BitVec 32)
    (rest : List Instr) (stack : List Value) (memory : MemoryState)
    (present : state.inst.memory = some memory)
    (valid : Operands.validLoad width length align false)
    (word : BitVec (Operands.bits width))
    (loaded : Memory.loadU (Operands.bits width) length memory.bytes pointer offset = .ok word) :
    VM.step wasm hostFn limits
      (atReturn state (.memory (.load width length false align offset) :: rest) (.i32 pointer :: stack)) =
      .next (atReturn state rest (Operands.pack width word :: stack)) := by
  let before := atReturn state (.memory (.load width length false align offset) :: rest) (.i32 pointer :: stack)
  have evaluated : Operands.evalMemory (.load width length false align offset) state.inst.memory
      (.i32 pointer :: stack) = .ok (some memory, Operands.pack width word :: stack) := by
    rw [present, Operands.load_step memory pointer offset width length align false stack valid]
    change ((Memory.loadU (Operands.bits width) length memory.bytes pointer offset).mapError Trap.memory).map _ = _
    rw [loaded]
    rfl
  let done : Except Trap (VM.Step σ) := do
    let (nextMemory, nextStack) ← Operands.evalMemory (.load width length false align offset)
      state.inst.memory (.i32 pointer :: stack)
    return .next { (atReturn state rest nextStack) with inst := { state.inst with memory := nextMemory } }
  change (match done with
    | .error trap => VM.Step.done (.error trap) before
    | .ok transition => transition) = _
  simp [done, evaluated]
  rw [← present]
  rfl

private def wrapperReadback (state : VM.State σ) : VM.State σ :=
  { state with frame := {
    result := none
    locals := #[.i32 16368, .i32 16732, .i32 11, .i32 16352]
    code := copySymbol } }

private def wrapperBeforeCopy (state : VM.State σ) (wire : Wire) : VM.State σ :=
  let before := wrapperReadback state
  { before with frame := { before.frame with
    stack := [.i64 wire, .i32 16368, .i32 16368]
    code := [writeWord 8, .const (.i64 0)]
    labels := [⟨.block, some .i64, [.i32 16368], copySymbolFinish⟩] } }

/-- After the symbol helper has written the stack buffer, the checked wrapper
    reads its zero status, selects the successful arm, and loads the exact
    symbol reference for the copy into the outer key buffer. -/
theorem loaded_total_supply_reads_symbol_for_copy {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyReadbackChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (original status : Memory.LinearMemory) (written : MemoryState) (wire : Wire)
    (present : state.inst.memory = some written)
    (statusStore : Memory.store original 16352 0 8 (0#64) = .ok status)
    (symbolStore : Memory.store status 16352 8 8 wire = .ok written.bytes)
    (bounds : 16368 ≤ original.size) :
    wrapperCopyCode artifact.core = some copySymbol ∧
      VM.Advances (VM.step artifact.core hostFn limits) (wrapperReadback state)
        (wrapperBeforeCopy state wire) := by
  refine ⟨checked_readback checked, ?_⟩
  obtain ⟨statusWord, symbolWord⟩ :=
    reads_total_supply_symbol_result original status written.bytes wire statusStore symbolStore bounds
  let wasm := artifact.core
  let step := VM.step wasm hostFn limits
  let entry := wrapperReadback state
  let tail := copySymbol.drop 3
  let prepared := atReturn entry (readSymbolStatus :: tail) [.i32 16352, .i32 16368]
  have statusArgs : VM.Advances step entry prepared := advanceStraight_sound (count := 2) rfl
  let afterStatus := atReturn entry tail [.i32 0, .i32 16368]
  have getStatus : step prepared = .next afterStatus :=
    checked_memory_load_step wasm hostFn limits entry .i32 4 2 0 16352 tail [.i32 16368]
      written present (by decide) 0 statusWord
  let chosen := { afterStatus with frame := { afterStatus.frame with
    labels := [⟨.block, some .i64, [.i32 16368], copySymbolFinish⟩] } }
  let beforeSymbol := atReturn chosen [readSymbolWord, writeWord 8, .const (.i64 0)]
    [.i32 16352, .i32 16368, .i32 16368]
  have choose : VM.Advances step afterStatus beforeSymbol := advanceStraight_sound (count := 3) rfl
  have getSymbol : step beforeSymbol = .next (wrapperBeforeCopy state wire) :=
    checked_memory_load_step wasm hostFn limits chosen .i64 8 3 8 16352 [writeWord 8, .const (.i64 0)]
      [.i32 16368, .i32 16368] written present (by decide) wire symbolWord
  exact statusArgs.trans (.next getStatus (choose.trans (.next getSymbol .refl)))

private theorem take_store_on_stack (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (rest : List Instr) (pointer offset : BitVec 32)
    (word : Wire) (stack : List Value) (memory : MemoryState) (written : Memory.LinearMemory)
    (present : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes pointer offset 8 word = .ok written) :
    VM.step wasm hostFn limits (atReturn state (writeWord offset :: rest)
      (.i64 word :: .i32 pointer :: stack)) =
      .next { (atReturn state rest stack) with
        inst := { state.inst with memory := some { memory with bytes := written } } } := by
  apply take_memory_step
  rw [present]
  have useStore := Operands.store_step memory pointer offset .i64 8 3 word stack (by decide)
  simp only [Operands.pack] at useStore
  rw [useStore]
  change (Except.map _ ((Memory.store memory.bytes pointer offset 8 word).mapError Trap.memory)) = _
  rw [stored]
  rfl

set_option maxHeartbeats 600000 in
/-- The wrapper copies the symbol and success status into f59's result
    buffer, then restores the stack global. It leaves the host state intact. -/
theorem loaded_total_supply_copies_symbol {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyReadbackChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (wire : Wire) (mem : state.inst.memory = some memory)
    (fits : 16384 ≤ memory.bytes.size)
    (global : Global) (globalFound : artifact.core.globals[0]? = some global)
    (mutable : global.mutable = true) (globalType : global.init.type = .i32) :
    wrapperCopyCode artifact.core = some copySymbol ∧
    ∃ symbolBytes copied final,
      Memory.store memory.bytes 16368 8 8 wire = .ok symbolBytes ∧
      Memory.store symbolBytes 16368 0 8 (0#64) = .ok copied ∧
      VM.Advances (VM.step artifact.core hostFn limits) (wrapperBeforeCopy state wire) final ∧
      final.frame.result = none ∧ final.frame.code = [] ∧ final.frame.stack = [] ∧ final.frame.labels = [] ∧
      final.inst.memory = some { memory with bytes := copied } ∧
      final.inst.globals = state.inst.globals.setIfInBounds 0 (.i32 16368) ∧
      final.host = state.host ∧ final.callers = state.callers := by
  refine ⟨checked_readback checked, ?_⟩
  let wasm := artifact.core
  let step := VM.step wasm hostFn limits
  let before := wrapperBeforeCopy state wire
  obtain ⟨symbolBytes, wroteSymbol⟩ := bounded_i64_store memory.bytes 16368 8 wire fits
  let afterSymbol := { (atReturn before [.const (.i64 0)] [.i32 16368]) with
    inst := { state.inst with memory := some { memory with bytes := symbolBytes } } }
  have writeSymbol : step before = .next afterSymbol := by
    have ran := take_store_on_stack wasm hostFn limits before [.const (.i64 0)] 16368 8
      wire [.i32 16368] memory symbolBytes mem wroteSymbol
    exact ran
  let beforeJoin := atReturn afterSymbol [] [.i64 0, .i32 16368]
  have pushed : step afterSymbol = .next beforeJoin := rfl
  let ready := { (atReturn beforeJoin copySymbolFinish [.i64 0, .i32 16368]) with
    frame := { (atReturn beforeJoin copySymbolFinish [.i64 0, .i32 16368]).frame with labels := [] } }
  have joined : step beforeJoin = .next ready := by
    have ran := VM.end_label_step wasm hostFn limits beforeJoin
      ⟨.block, some .i64, [.i32 16368], copySymbolFinish⟩ [] rfl
    simpa [step, beforeJoin, ready, atReturn, afterSymbol, before, wrapperBeforeCopy, Value.type] using ran
  have symbolSize := (Memory.store_spec wroteSymbol).1
  have statusFits : Memory.effectiveAddress 16368 0 + 8 ≤ symbolBytes.size := by
    change 16376 ≤ symbolBytes.size
    omega
  obtain ⟨copied, wroteStatus⟩ := bounded_i64_store symbolBytes 16368 0 0 statusFits
  let afterStatus := { (atReturn ready (copySymbolFinish.drop 1) []) with
    inst := { state.inst with memory := some { memory with bytes := copied } } }
  have writeStatus : step ready = .next afterStatus := by
    have present : ready.inst.memory = some { memory with bytes := symbolBytes } := rfl
    have ran := take_i64_store wasm hostFn limits ready (copySymbolFinish.drop 1) 16368 0
      0 { memory with bytes := symbolBytes } copied present wroteStatus
    exact ran
  let beforeRelease := atReturn afterStatus [.globalSet 0] [.i32 16368]
  have restoreArgs : VM.Advances step afterStatus beforeRelease := advanceStraight_sound (count := 3) rfl
  let final := { (atReturn afterStatus [] []) with inst := {
    afterStatus.inst with globals := state.inst.globals.setIfInBounds 0 (.i32 16368) } }
  have released : step beforeRelease = .next final := by
    have ran := VM.global_set_step wasm hostFn limits beforeRelease [] 0
    have beforeGlobals : afterStatus.inst.globals = state.inst.globals := rfl
    cases actual : global.init with
    | i32 tag =>
      simpa [step, wasm, beforeRelease, final, atReturn, globalFound, mutable, actual, Value.type,
        beforeGlobals] using ran
    | i64 tag => simp [actual, Value.type] at globalType
  have ran : VM.Advances step before final :=
    .next writeSymbol (.next pushed (.next joined (.next writeStatus (restoreArgs.trans (.next released .refl)))))
  exact ⟨symbolBytes, copied, final, wroteSymbol, wroteStatus, ran, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

private theorem read_from_word_store (original written : Memory.LinearMemory)
    (pointer offset : BitVec 32) (word : Wire)
    (stored : Memory.store original pointer offset 8 word = .ok written)
    (fits : Memory.effectiveAddress pointer offset + 8 ≤ original.size) :
    Memory.loadU 64 8 written pointer offset = .ok word := by
  have roundtrip := Memory.store_load_roundtrip original pointer offset 8 word
  rw [stored, ite_eq_left fits] at roundtrip
  change (Memory.load written pointer offset 8).map BitVec.toNat = .ok (word.toNat % 256^8)
    at roundtrip
  rw [Nat.mod_eq_of_lt (show word.toNat < 256^8 from word.isLt)] at roundtrip
  have raw := (Memory.loadU_spec written pointer offset 64 8 (by decide)).trans roundtrip
  cases decoded : Memory.loadU 64 8 written pointer offset with
  | error trap =>
    rw [decoded] at raw
    change Except.error trap = Except.ok word.toNat at raw
    cases raw
  | ok read =>
    rw [decoded] at raw
    change Except.ok read.toNat = Except.ok word.toNat at raw
    exact congrArg Except.ok (BitVec.eq_of_toNat_eq (Except.ok.inj raw))

private theorem preserve_byte_window (before after : Memory.LinearMemory)
    (start count : Nat) (beforeFits : start + count ≤ before.size)
    (afterFits : start + count ≤ after.size)
    (same : ∀ n, n < count → before[start + n]? = after[start + n]?) :
    Memory.readBytes before start count = Memory.readBytes after start count := by
  apply List.ext_getElem?
  intro i
  by_cases inside : i < count
  · rw [Memory.readBytes_get beforeFits inside, Memory.readBytes_get afterFits inside, same _ inside]
  · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length beforeFits]; omega),
        List.getElem?_eq_none (by rw [Memory.readBytes_length afterFits]; omega)]

private theorem store_zero_prefix (before written : Memory.LinearMemory) (pointer : BitVec 32)
    (stored : Memory.store before pointer 0 8 (0#64) = .ok written)
    (fits : pointer.toNat + 8 ≤ before.size) :
    Memory.loadU 32 4 written pointer 0 = .ok 0 := by
  obtain ⟨size, bytes, _⟩ := Memory.store_spec stored
  have loadFits : pointer.toNat + 4 ≤ written.size := by omega
  have copiedZeros : Memory.readBytes written pointer.toNat 4 = [0#8, 0#8, 0#8, 0#8] := by
    apply List.ext_getElem?
    intro i
    by_cases inside : i < 4
    · rw [Memory.readBytes_get loadFits inside]
      have value := bytes i (by omega)
      have atStart : Memory.effectiveAddress pointer 0 = pointer.toNat := by simp [Memory.effectiveAddress]
      rw [atStart, BitVec.toNat_zero, Nat.zero_div] at value
      rw [value, List.getElem?_eq_getElem (by simpa using inside)]
      have choices : i = 0 ∨ i = 1 ∨ i = 2 ∨ i = 3 := by omega
      rcases choices with rfl | rfl | rfl | rfl <;> rfl
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length loadFits]; omega),
          List.getElem?_eq_none (by simpa using Nat.le_of_not_gt inside)]
  unfold Memory.loadU Memory.load
  have atStart : Memory.effectiveAddress pointer 0 = pointer.toNat := by simp [Memory.effectiveAddress]
  rw [atStart, ite_eq_left loadFits, copiedZeros]
  rfl

/-- A word and then a disjoint zero status are readable in the widths used
    by the key builder. These are the two stores performed by the wrapper. -/
theorem reads_total_supply_copied_symbol (original symbolBytes copied : Memory.LinearMemory)
    (wire : Wire) (wordStore : Memory.store original 16368 8 8 wire = .ok symbolBytes)
    (statusStore : Memory.store symbolBytes 16368 0 8 (0#64) = .ok copied)
    (fits : 16384 ≤ original.size) :
    Memory.loadU 32 4 copied 16368 0 = .ok 0 ∧
      Memory.loadU 64 8 copied 16368 8 = .ok wire := by
  obtain ⟨symbolSize, _, _⟩ := Memory.store_spec wordStore
  obtain ⟨copiedSize, _, untouched⟩ := Memory.store_spec statusStore
  have symbolFits : 16376 + 8 ≤ symbolBytes.size := by omega
  have copiedFits : 16376 + 8 ≤ copied.size := by omega
  have statusFits : (16368#32).toNat + 8 ≤ symbolBytes.size := by
    change 16376 ≤ symbolBytes.size
    omega
  refine ⟨store_zero_prefix symbolBytes copied 16368 statusStore statusFits, ?_⟩
  have wordAfter := read_from_word_store original symbolBytes 16368 8 wire wordStore fits
  have same : Memory.readBytes symbolBytes 16376 8 = Memory.readBytes copied 16376 8 :=
    preserve_byte_window symbolBytes copied 16376 8 symbolFits copiedFits (by
      intro j _
      symm
      apply untouched
      right
      change 16376 ≤ 16376 + j
      omega)
  have start : Memory.effectiveAddress 16368 8 = 16376 := rfl
  simpa only [Memory.loadU, Memory.load, start, ite_eq_left symbolFits, ite_eq_left copiedFits, same] using wordAfter

private def vectorBranchAfterSymbol : List Instr :=
  [.localGet 1, readSymbolStatus, .brIf 5, .localGet 1, .localGet 1, readSymbolWord, .call 29, .br 4]

private def checkVectorBranch : List Instr → Bool
  | [.localGet 1, .memory (.load .i32 4 false 2 status), .brIf 5, .localGet 1, .localGet 1,
      .memory (.load .i64 8 false 3 word), .call 29, .br 4] => decide (status = 0 ∧ word = 8)
  | _ => false

def totalSupplyVectorBranchChecked (wasm : Module) : Bool :=
  (totalSupplyBranchLookup wasm).any checkVectorBranch

private theorem checked_vector_branch {wasm : Module} (checked : totalSupplyVectorBranchChecked wasm = true) :
    totalSupplyBranchLookup wasm = some vectorBranchAfterSymbol := by
  unfold totalSupplyVectorBranchChecked at checked
  cases found : totalSupplyBranchLookup wasm with
  | none => simp [found] at checked
  | some code =>
    simp only [found, Option.any_some, checkVectorBranch] at checked
    split at checked
    · obtain ⟨rfl, rfl⟩ := of_decide_eq_true checked
      rfl
    · contradiction

private def vectorBranchEntry (state : VM.State σ) : VM.State σ :=
  { state with frame := { state.frame with
    result := some .i64
    locals := #[.i32 16552, .i32 16368, .i64 0, .i64 0]
    code := vectorBranchAfterSymbol
    stack := [] } }

/-- With the result bytes written by f28 in place, f59 skips the failure
    branch and calls f29 with the checked symbol handle and output pointer. -/
theorem loaded_total_supply_selects_vector {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyVectorBranchChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (original symbolBytes : Memory.LinearMemory) (copied : MemoryState) (wire : Wire)
    (mem : state.inst.memory = some copied)
    (wordStore : Memory.store original 16368 8 8 wire = .ok symbolBytes)
    (statusStore : Memory.store symbolBytes 16368 0 8 (0#64) = .ok copied.bytes)
    (fits : 16384 ≤ original.size) :
    totalSupplyBranchLookup artifact.core = some vectorBranchAfterSymbol ∧
      VM.Advances (VM.step artifact.core hostFn limits) (vectorBranchEntry state)
        (atReturn (vectorBranchEntry state) [.call 29, .br 4] [.i64 wire, .i32 16368]) := by
  refine ⟨checked_vector_branch checked, ?_⟩
  obtain ⟨statusWord, symbolWord⟩ :=
    reads_total_supply_copied_symbol original symbolBytes copied.bytes wire wordStore statusStore fits
  let wasm := artifact.core
  let step := VM.step wasm hostFn limits
  let entry := vectorBranchEntry state
  let tail := vectorBranchAfterSymbol.drop 2
  let readyStatus := atReturn entry (readSymbolStatus :: tail) [.i32 16368]
  have args : step entry = .next readyStatus := rfl
  let afterStatus := atReturn entry tail [.i32 0]
  have checkedStatus : step readyStatus = .next afterStatus :=
    checked_memory_load_step wasm hostFn limits entry .i32 4 2 0 16368 tail []
      copied mem (by decide) 0 statusWord
  let readyWord := atReturn entry [readSymbolWord, .call 29, .br 4] [.i32 16368, .i32 16368]
  have skipped : VM.Advances step afterStatus readyWord := advanceStraight_sound (count := 3) rfl
  have checkedWord : step readyWord = .next (atReturn entry [.call 29, .br 4] [.i64 wire, .i32 16368]) :=
    checked_memory_load_step wasm hostFn limits entry .i64 8 3 8 16368 [.call 29, .br 4]
      [.i32 16368] copied mem (by decide) wire symbolWord
  exact .next args (.next checkedStatus (skipped.trans (.next checkedWord .refl)))

private def vectorWriterAbi : FuncType := ⟨#[.i32, .i64], none⟩
private def vectorEncoderAbi : FuncType := ⟨#[.i32, .i32], some .i64⟩

private def vectorReserve : List Instr :=
  [.globalGet 0, .const (.i32 16), .numeric (.bin .i32 .sub), .localTee 2, .globalSet 0]

private def vectorWriterBody : List Instr :=
  vectorReserve ++ [.localGet 2, .localGet 1, writeWord 8, .localGet 2, .const (.i32 8),
    .numeric (.bin .i32 .add), .const (.i32 1), .call 80, .localSet 1, .localGet 0,
    .const (.i64 0), writeWord 0, .localGet 0, .localGet 1, writeWord 8, .localGet 2,
    .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0]

private def vectorEncoderBody : List Instr :=
  [.localGet 0] ++ totalSupplyReturn ++ [.localGet 1] ++ totalSupplyReturn ++ [.call 11]

private def vectorWriterCheck : List Instr → Bool
  | [.globalGet 0, .const (.i32 stackBytes), .numeric (.bin .i32 .sub), .localTee 2, .globalSet 0,
      .localGet 2, .localGet 1, .memory (.store .i64 8 3 inputOffset), .localGet 2,
      .const (.i32 pointerOffset), .numeric (.bin .i32 .add), .const (.i32 count), .call 80,
      .localSet 1, .localGet 0, .const (.i64 status), .memory (.store .i64 8 3 statusOffset),
      .localGet 0, .localGet 1, .memory (.store .i64 8 3 outputOffset), .localGet 2,
      .const (.i32 free), .numeric (.bin .i32 .add), .globalSet 0] =>
    decide (stackBytes = 16 ∧ inputOffset = 8 ∧ pointerOffset = 8 ∧ count = 1 ∧ status = 0 ∧
      statusOffset = 0 ∧ outputOffset = 8 ∧ free = 16)
  | _ => false

private def vectorEncoderCheck : List Instr → Bool
  | [.localGet 0, .numeric (.extendI32 false), .const (.i64 ptrShift), .numeric (.bin .i64 .shl),
      .const (.i64 ptrTag), .numeric (.bin .i64 .or),
      .localGet 1, .numeric (.extendI32 false), .const (.i64 countShift), .numeric (.bin .i64 .shl),
      .const (.i64 countTag), .numeric (.bin .i64 .or), .call 11] =>
    decide (ptrShift = 32 ∧ ptrTag = 4 ∧ countShift = 32 ∧ countTag = 4)
  | _ => false

def totalSupplyVectorCodeChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 29 ∧
    (VM.functionType wasm 29).toOption = some vectorWriterAbi ∧
    (VM.functionType wasm 80).toOption = some vectorEncoderAbi) &&
  (wasm.functions[29 - wasm.imports.size]?).any
    (fun fn => decide (fn.locals = #[(1, .i32)]) && vectorWriterCheck fn.body) &&
  (wasm.functions[80 - wasm.imports.size]?).any
    (fun fn => decide (fn.locals = #[]) && vectorEncoderCheck fn.body)

private theorem checked_vector_writer {code : List Instr} (checked : vectorWriterCheck code = true) :
    code = vectorWriterBody := by
  unfold vectorWriterCheck at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

private theorem checked_vector_encoder {code : List Instr} (checked : vectorEncoderCheck code = true) :
    code = vectorEncoderBody := by
  unfold vectorEncoderCheck at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

private theorem checked_vector_code {wasm : Module} (checked : totalSupplyVectorCodeChecked wasm = true) :
    wasm.imports.size ≤ 29 ∧ VM.functionType wasm 29 = .ok vectorWriterAbi ∧
    VM.functionType wasm 80 = .ok vectorEncoderAbi ∧
    ∃ writer encoder, wasm.functions[29 - wasm.imports.size]? = some writer ∧
      wasm.functions[80 - wasm.imports.size]? = some encoder ∧
      writer.locals = #[(1, .i32)] ∧ encoder.locals = #[] ∧
      writer.body = vectorWriterBody ∧ encoder.body = vectorEncoderBody := by
  obtain ⟨first, encode⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨layout, write⟩ := Bool.and_eq_true_iff.mp first
  obtain ⟨defined, writerType, encoderType⟩ := of_decide_eq_true layout
  refine ⟨defined, found_function_type writerType, found_function_type encoderType, ?_⟩
  cases writerFound : wasm.functions[29 - wasm.imports.size]? with
  | none => simp [writerFound] at write
  | some writer =>
    cases encoderFound : wasm.functions[80 - wasm.imports.size]? with
    | none => simp [encoderFound] at encode
    | some encoder =>
      simp only [writerFound, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] at write
      simp only [encoderFound, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] at encode
      exact ⟨writer, encoder, rfl, rfl, write.1, encode.1, checked_vector_writer write.2,
        checked_vector_encoder encode.2⟩

set_option maxRecDepth 6000 in
private theorem vector_word_after_store (before : MemoryState) (written : Memory.LinearMemory) (word : Wire)
    (stored : Memory.store before.bytes 16352 8 8 word = .ok written)
    (fits : 16368 ≤ before.bytes.size) :
    GuestValueMemory.readWords (some { before with bytes := written }) 16360 1 = .ok [word] := by
  have size := (Memory.store_spec stored).1
  have rangeFits : 16368 ≤ written.size := by omega
  have loaded := read_from_word_store before.bytes written 16352 8 word stored fits
  have exactWord : BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written 16360 8)) = word := by
    change (Except.map (BitVec.setWidth 64)
      (if 16360 + 8 ≤ written.size then
        .ok (BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written 16360 8)))
      else .error Memory.Trap.outOfBounds)) = .ok word at loaded
    rw [ite_eq_left (show 16360 + 8 ≤ written.size from rangeFits)] at loaded
    change Except.ok (BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written 16360 8))) = _ at loaded
    exact Except.ok.inj loaded
  change (do
    let available ← GuestValueMemory.checkRange (some { before with bytes := written }) 16360 1
    return [BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes available.bytes 16360 8))]) = _
  have loadedRange :
      GuestValueMemory.checkRange (some { before with bytes := written }) 16360 1 =
        .ok { before with bytes := written } := by
    unfold GuestValueMemory.checkRange
    rw [ite_eq_right (by decide : ¬ 2^32 ≤ 16360 + 8 * 1)]
    change (if written.size < 16368 then _ else _) = _
    rw [ite_eq_right (Nat.not_lt.mpr rangeFits)]
  rw [loadedRange]
  change Except.ok [BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written 16360 8))] = _
  rw [exactWord]

private def vectorCall (state : VM.State σ) (wire : Wire) : VM.State σ :=
  atReturn (vectorBranchEntry state) [.call 29, .br 4] [.i64 wire, .i32 16368]

private def writerLocals (wire : Wire) : Array Value := #[.i32 16368, .i64 wire, .i32 16352]

private def vectorAllocate (state : VM.State σ) (symbol : Wire) (memory : MemoryState) : VM.State σ :=
  let source := vectorCall state symbol
  { source with
    inst := { state.inst with
      globals := state.inst.globals.setIfInBounds 0 (.i32 16352)
      memory := some memory }
    frame := {
      result := some .i64
      locals := #[.i32 16360, .i32 1]
      stack := [.i64 (SorobanLean.Host.Value.fromU32 1), .i64 (SorobanLean.Host.Value.fromU32 16360)]
      code := [.call 11] }
    callers := { result := none, locals := writerLocals symbol, code := vectorWriterBody.drop 13 } ::
      { source.frame with code := [.br 4], stack := [] } :: source.callers }

private theorem checked_restore_i32 (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (rest : List Instr) (value : BitVec 32)
    (global : Global) (found : wasm.globals[0]? = some global)
    (mutable : global.mutable = true) (type : global.init.type = .i32) :
    VM.step wasm hostFn limits (atReturn state (.globalSet 0 :: rest) [.i32 value]) =
      .next { (atReturn state rest []) with inst := { state.inst with
        globals := state.inst.globals.setIfInBounds 0 (.i32 value) } } := by
  let base := atReturn state [] [.i32 value]
  have ran := VM.global_set_step wasm hostFn limits base rest 0
  cases declaration : global.init with
  | i32 init => simpa [base, atReturn, found, mutable, declaration, Value.type] using ran
  | i64 init => simp [declaration, Value.type] at type

set_option maxHeartbeats 700000 in
/-- The checked vector writer reserves its stack, writes the symbol once,
    and passes the exact one-word buffer to the linked vector import. -/
theorem loaded_total_supply_vector_prepares_import {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyVectorCodeChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (mem : state.inst.memory = some memory)
    (global : Global) (found : artifact.core.globals[0]? = some global)
    (mutable : global.mutable = true) (type : global.init.type = .i32)
    (initialStack : state.inst.globals[0]? = some (.i32 16368))
    (localsRoom : 3 ≤ limits.locals) (fits : 16368 ≤ memory.bytes.size) (symbol : Wire) :
    ∃ written,
      Memory.store memory.bytes 16352 8 8 symbol = .ok written ∧
      GuestValueMemory.readWords (some { memory with bytes := written }) 16360 1 = .ok [symbol] ∧
      VM.Advances (VM.step artifact.core hostFn limits) (vectorCall state symbol)
        (vectorAllocate state symbol { memory with bytes := written }) := by
  let wasm := artifact.core
  let step := VM.step wasm hostFn limits
  obtain ⟨defined, writerType, encoderType, writer, encoder, writerFound, encoderFound,
    savedWriter, savedEncoder, codeWriter, codeEncoder⟩ := checked_vector_code checked
  let before := vectorCall state symbol
  let entered := { before with
    frame := {
      result := none
      locals := (#[.i32 16368, .i64 symbol] : Array Value).push (.i32 0)
      code := vectorWriterBody }
    callers := { before.frame with stack := [], code := [.br 4] } :: before.callers }
  have called : step before = .next entered := by
    have ran := VM.call_defined_step wasm hostFn limits before [.br 4] 29
      vectorWriterAbi writer defined writerFound writerType
    simpa [step, before, vectorCall, atReturn, vectorWriterAbi, savedWriter, codeWriter,
      ValType.zero, Value.type, entered, Nat.not_lt.mpr localsRoom] using ran
  let afterGet := atReturn entered (vectorWriterBody.drop 1) [.i32 16368]
  have got : step entered = .next afterGet := by
    have read := VM.global_get_step wasm hostFn limits entered (vectorWriterBody.drop 1) 0
    simpa [step, afterGet, atReturn, entered, before, vectorCall, vectorBranchEntry,
      vectorWriterBody, vectorReserve, initialStack] using read
  let stackState := { entered with frame := { entered.frame with locals := writerLocals symbol } }
  let beforeSet := atReturn stackState (vectorWriterBody.drop 4) [.i32 16352]
  have reserve := advanceStraight_sound (count := 3)
    (show advanceStraight step 3 afterGet = some beforeSet from rfl)
  let reserved := { (atReturn stackState (vectorWriterBody.drop 5) []) with inst := {
    entered.inst with globals := state.inst.globals.setIfInBounds 0 (.i32 16352) } }
  have setStack : step beforeSet = .next reserved :=
    checked_restore_i32 wasm hostFn limits stackState (vectorWriterBody.drop 5) 16352
      global found mutable type
  let toWrite := atReturn reserved (vectorWriterBody.drop 7) [.i64 symbol, .i32 16352]
  have writeArgs := advanceStraight_sound (count := 2)
    (show advanceStraight step 2 reserved = some toWrite from rfl)
  obtain ⟨written, stored⟩ := bounded_i64_store memory.bytes 16352 8 symbol fits
  let bufferedMem := { memory with bytes := written }
  let buffered := { (atReturn reserved (vectorWriterBody.drop 8) []) with inst := {
    reserved.inst with memory := some bufferedMem } }
  have wrote : step toWrite = .next buffered :=
    take_i64_store wasm hostFn limits reserved (vectorWriterBody.drop 8) 16352 8 symbol
      memory written mem stored
  let beforeEncoder := atReturn buffered (vectorWriterBody.drop 12) [.i32 1, .i32 16360]
  have encoderArgs := advanceStraight_sound (count := 4)
    (show advanceStraight step 4 buffered = some beforeEncoder from rfl)
  let endWrapper := { buffered.frame with stack := [], code := vectorWriterBody.drop 13 }
  let encoderEntry := { buffered with
    frame := { result := some .i64, locals := #[.i32 16360, .i32 1], code := vectorEncoderBody }
    callers := endWrapper :: buffered.callers }
  have encoderCalled : step beforeEncoder = .next encoderEntry := by
    have encoderDefined : wasm.imports.size ≤ 80 := Nat.le_trans defined (by decide)
    have depth : 2 ≤ limits.locals := by omega
    have ran := VM.call_defined_step wasm hostFn limits beforeEncoder (vectorWriterBody.drop 13) 80
      vectorEncoderAbi encoder encoderDefined encoderFound encoderType
    simpa [step, beforeEncoder, atReturn, encoderEntry, endWrapper, vectorEncoderAbi,
      savedEncoder, codeEncoder, Value.type, Nat.not_lt.mpr depth, vectorWriterBody, vectorReserve]
      using ran
  have marshal := advanceStraight_sound (count := 12)
    (show advanceStraight step 12 encoderEntry = some (vectorAllocate state symbol bufferedMem) from rfl)
  refine ⟨written, stored, vector_word_after_store memory written symbol stored fits, ?_⟩
  exact .next called (.next got (reserve.trans (.next setStack (writeArgs.trans (.next wrote
    (encoderArgs.trans (.next encoderCalled marshal)))))))

private def supplyKeyWire (state : GuestLedger.State) : Wire :=
  GuestObjects.reference (afterSupplySymbol state).objects.size 75

private def afterSupplyKey (state : GuestLedger.State) : GuestLedger.State :=
  { state with objects := (afterSupplySymbol state).objects.push (.vector [supplySymbolEntry state]) }

set_option maxHeartbeats 700000 in
/-- The linked vector call reads the fresh symbol, creates the exact key,
    returns through f80, and f29 serializes the key and restores the stack. -/
theorem loaded_total_supply_writes_key_result {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (codeChecked : totalSupplyVectorCodeChecked artifact.core = true)
    (importsChecked : totalSupplyKeyImportsChecked artifact.core = true)
    (memoryExported : hasVisibleMemory artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (initial : GuestLedger.State)
    (hostAtSymbol : state.host = afterSupplySymbol initial)
    (choice : MemoryState)
    (suppliedSymbol : GuestValueMemory.readWords (some choice) 16360 1 = .ok [supplySymbolWire initial])
    (room : initial.objects.size + 1 < 2^31) (fits : 16384 ≤ choice.bytes.size)
    (global : Global) (found : artifact.core.globals[0]? = some global)
    (mutable : global.mutable = true) (type : global.init.type = .i32) :
    ∃ statusBytes written final,
      Memory.store choice.bytes 16368 0 8 (0#64) = .ok statusBytes ∧
      Memory.store statusBytes 16368 8 8 (supplyKeyWire initial) = .ok written ∧
      VM.Advances (VM.step artifact.core (LinkedLedger.contractFrameHost protocol artifact.core ctx nested) limits)
        (vectorAllocate state (supplySymbolWire initial) choice) final ∧
      final.frame.result = none ∧ final.frame.code = [] ∧ final.frame.stack = [] ∧ final.frame.labels = [] ∧
      final.inst.memory = some { choice with bytes := written } ∧
      final.inst.globals =
        (state.inst.globals.setIfInBounds 0 (.i32 16352)).setIfInBounds 0 (.i32 16368) ∧
      final.host = afterSupplyKey initial ∧
      final.callers = { (vectorCall state (supplySymbolWire initial)).frame with code := [.br 4], stack := [] }
        :: state.callers ∧
      GuestInt256.decode final.host.objects (supplyKeyWire initial) = .ok supplyKey := by
  let wasm := artifact.core
  let callback := LinkedLedger.contractFrameHost protocol wasm ctx nested
  let step := VM.step wasm callback limits
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _⟩ := checked_vector_code codeChecked
  obtain ⟨imported, importType, response, keyDecoded⟩ :=
    loaded_total_supply_vector_from_memory artifact importsChecked memoryExported ctx nested
      initial (some choice) 16360 suppliedSymbol room
  have inside : 11 < wasm.imports.size := by
    by_cases known : 11 < wasm.imports.size
    · exact known
    · rw [Array.getElem?_eq_none (Nat.le_of_not_gt known)] at imported
      contradiction
  let key := supplyKeyWire initial
  let before := vectorAllocate state (supplySymbolWire initial) choice
  let called := atReturn { before with «host» := afterSupplyKey initial } [] [.i64 key]
  have created : step before = .next called := by
    have ran := VM.call_import_step wasm callback limits before [] 11 storageReadAbi storageVectorImport
      inside imported importType
    have delivered : callback storageVectorImport
        #[.i64 (SorobanLean.Host.Value.fromU32 16360#32), .i64 (SorobanLean.Host.Value.fromU32 1#32)]
        (some choice) (afterSupplySymbol initial) = ⟨.ok (some (.i64 key)), some choice, afterSupplyKey initial⟩ :=
      response
    simp [before, vectorAllocate, storageReadAbi, Value.type, vectorCall, vectorBranchEntry, atReturn] at ran
    rw [hostAtSymbol, delivered, ← hostAtSymbol] at ran
    simpa [step, before, called, vectorAllocate, vectorCall, vectorBranchEntry, atReturn, Value.type]
      using ran
  let resultFrame : VM.Frame := {
    result := none
    locals := writerLocals (supplySymbolWire initial)
    code := vectorWriterBody.drop 13
    stack := [.i64 key] }
  let returned := { called with frame := resultFrame, callers := called.callers.drop 1 }
  have toWriter : step called = .next returned := by
    have ran := VM.end_function_step wasm callback limits called rfl
    simpa [step, returned, resultFrame, called, before, vectorAllocate, atReturn, Value.type] using ran
  let afterKey := { returned with frame := { returned.frame with locals := writerLocals key } }
  let statusTail := vectorWriterBody.drop 17
  let toStatus := atReturn afterKey (writeWord 0 :: statusTail) [.i64 0, .i32 16368]
  have statusArgs := advanceStraight_sound (count := 3)
    (show advanceStraight step 3 returned = some toStatus from rfl)
  have statusFits : Memory.effectiveAddress 16368 0 + 8 ≤ choice.bytes.size := by
    change 16376 ≤ choice.bytes.size
    omega
  obtain ⟨status, storedStatus⟩ := bounded_i64_store choice.bytes 16368 0 0 statusFits
  let withStatus := { (atReturn afterKey statusTail []) with
    inst := { afterKey.inst with memory := some { choice with bytes := status } } }
  have wroteStatus : step toStatus = .next withStatus :=
    take_i64_store wasm callback limits afterKey statusTail 16368 0 0 choice status rfl storedStatus
  have statusSize := (Memory.store_spec storedStatus).1
  have valueFits : Memory.effectiveAddress 16368 8 + 8 ≤ status.size := by
    change 16384 ≤ status.size
    omega
  obtain ⟨written, storedKey⟩ := bounded_i64_store status 16368 8 key valueFits
  let valueTail := vectorWriterBody.drop 20
  let toValue := atReturn withStatus (writeWord 8 :: valueTail) [.i64 key, .i32 16368]
  have valueArgs := advanceStraight_sound (count := 2)
    (show advanceStraight step 2 withStatus = some toValue from rfl)
  let withValue := { (atReturn withStatus valueTail []) with
    inst := { withStatus.inst with memory := some { choice with bytes := written } } }
  have wroteValue : step toValue = .next withValue :=
    take_i64_store wasm callback limits withStatus valueTail 16368 8 key
      { choice with bytes := status } written rfl storedKey
  let toRestore := atReturn withValue [.globalSet 0] [.i32 16368]
  have restoreArgs := advanceStraight_sound (count := 3)
    (show advanceStraight step 3 withValue = some toRestore from rfl)
  let final := { (atReturn withValue [] []) with inst := { withValue.inst with
    globals := withValue.inst.globals.setIfInBounds 0 (.i32 16368) } }
  have restored : step toRestore = .next final :=
    checked_restore_i32 wasm callback limits withValue [] 16368 global found mutable type
  have ran : VM.Advances step before final := .next created (.next toWriter
    (statusArgs.trans (.next wroteStatus (valueArgs.trans (.next wroteValue
      (restoreArgs.trans (.next restored .refl)))))))
  exact ⟨status, written, final, storedStatus, storedKey, ran, rfl, rfl, rfl, rfl, rfl, rfl, rfl,
    rfl, keyDecoded⟩

private def keyReadValue : Instr := .memory (.load .i64 8 false 3 8)
private def keyReadStatus : Instr := .memory (.load .i64 8 false 3 0)
private def keyUnpack : List Instr :=
  [.localGet 1, keyReadValue, .localSet 2, .localGet 1, keyReadStatus, .numeric (.eqz .i64), .brIf 1]
private def keyEpilogue : List Instr :=
  [.localGet 1, .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0, .localGet 2]

private def checkKeyContinuations : List (List Instr) → Bool
  | [[.localGet 1, .const (.i32 free), .numeric (.bin .i32 .add), .globalSet 0, .localGet 2],
      [.unreachable],
      [.localGet 1, .memory (.load .i64 8 false 3 word), .localSet 2, .localGet 1,
        .memory (.load .i64 8 false 3 flag), .numeric (.eqz .i64), .brIf 1],
      _, _, _, _] => decide (free = 16 ∧ word = 8 ∧ flag = 0)
  | _ => false

def totalSupplyKeyReturnChecked (wasm : Module) : Bool :=
  (keyContinuations wasm).any checkKeyContinuations

private theorem key_continuations_ok {wasm : Module} (checked : totalSupplyKeyReturnChecked wasm = true)
    {continuations : List (List Instr)} (found : keyContinuations wasm = some continuations) :
    ∃ branch3 branch4 branch5 branch6,
      continuations = [keyEpilogue, [.unreachable], keyUnpack, branch3, branch4, branch5, branch6] := by
  unfold totalSupplyKeyReturnChecked at checked
  simp only [found, Option.any_some, checkKeyContinuations] at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl⟩ := of_decide_eq_true checked
    exact ⟨_, _, _, _, rfl⟩
  · contradiction

private theorem reads_written_key (initial status written : Memory.LinearMemory) (key : Wire)
    (statusStore : Memory.store initial 16368 0 8 (0#64) = .ok status)
    (keyStore : Memory.store status 16368 8 8 key = .ok written)
    (fits : 16384 ≤ initial.size) :
    Memory.loadU 64 8 written 16368 0 = .ok 0 ∧ Memory.loadU 64 8 written 16368 8 = .ok key := by
  obtain ⟨statusSize, _, _⟩ := Memory.store_spec statusStore
  obtain ⟨writtenSize, _, unchanged⟩ := Memory.store_spec keyStore
  have fitsFlag : 16368 + 8 ≤ initial.size := by omega
  have a : 16368 + 8 ≤ status.size := by omega
  have b : 16368 + 8 ≤ written.size := by omega
  have fitsData : 16376 + 8 ≤ status.size := by omega
  have flag := read_from_word_store initial status 16368 0 0 statusStore fitsFlag
  have value := read_from_word_store status written 16368 8 key keyStore fitsData
  refine ⟨?_, value⟩
  have same : Memory.readBytes status 16368 8 = Memory.readBytes written 16368 8 :=
    preserve_byte_window status written 16368 8 a b (by
      intro j inside
      symm
      apply unchanged
      left
      change 16368 + j < 16376
      omega)
  have start : Memory.effectiveAddress 16368 0 = 16368 := rfl
  simpa only [Memory.loadU, Memory.load, start, ite_eq_left a, ite_eq_left b, same] using flag

private def keyAfterVector (state : VM.State σ) (continuations : List (List Instr)) : VM.State σ :=
  let lookup := awaitingKey state.inst state.host
  { lookup with
    frame := {
      result := some .i64
      locals := #[.i32 16552, .i32 16368, .i64 0, .i64 0]
      code := [.br 4]
      labels := keyLabels [] continuations }
    callers := { lookup.frame with
      code := [Instr.localTee 0, .const (.i64 2), .call 24] ++ totalSupplyLookup
      stack := [] } :: lookup.callers }

set_option maxHeartbeats 700000 in
/-- The checked key helper branches out of variant selection, reads the
    written key and its successful status, restores the Wasm stack, and
    hands the unchanged handle to the instance-storage lookup. -/
theorem loaded_total_supply_returns_key_to_lookup {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyKeyReturnChecked artifact.core = true)
    (continuations : List (List Instr)) (shape : keyContinuations artifact.core = some continuations)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (initial status : Memory.LinearMemory) (written : MemoryState) (key : Wire)
    (memoryPresent : state.inst.memory = some written)
    (statusStore : Memory.store initial 16368 0 8 (0#64) = .ok status)
    (keyStore : Memory.store status 16368 8 8 key = .ok written.bytes)
    (fits : 16384 ≤ initial.size)
    (global : Global) (found : artifact.core.globals[0]? = some global)
    (mutable : global.mutable = true) (type : global.init.type = .i32) :
    let released := { state with inst := { state.inst with globals := state.inst.globals.setIfInBounds 0 (.i32 16384) } }
    VM.Advances (VM.step artifact.core hostFn limits) (keyAfterVector state continuations)
      (lookupHasCallReady released key) := by
  intro released
  obtain ⟨third, fourth, fifth, sixth, layout⟩ := key_continuations_ok checked shape
  subst continuations
  obtain ⟨flag, wire⟩ := reads_written_key initial status written.bytes key statusStore keyStore fits
  let wasm := artifact.core
  let step := VM.step wasm hostFn limits
  let before := keyAfterVector state [keyEpilogue, [.unreachable], keyUnpack, third, fourth, fifth, sixth]
  let outerLabels : List VM.Label := [⟨.block, none, [], [.unreachable]⟩, ⟨.block, none, [], keyEpilogue⟩]
  let readFrame := keyFrame before keyUnpack outerLabels
  have joins : step before = .next readFrame := rfl
  let restValue := keyUnpack.drop 2
  let toValue := atReturn readFrame (keyReadValue :: restValue) [.i32 16368]
  have valueAddr : step readFrame = .next toValue := rfl
  let gotValue := atReturn readFrame restValue [.i64 key]
  have readsValue : step toValue = .next gotValue :=
    checked_memory_load_step wasm hostFn limits readFrame .i64 8 3 8 16368 restValue [] written
      memoryPresent (by decide) key wire
  let marked := { readFrame with frame := { readFrame.frame with locals := #[.i32 16552, .i32 16368, .i64 key, .i64 0] } }
  let restFlag := keyUnpack.drop 5
  let toFlag := atReturn marked (keyReadStatus :: restFlag) [.i32 16368]
  have saveValue := advanceStraight_sound (count := 2)
    (show advanceStraight step 2 gotValue = some toFlag from rfl)
  let gotFlag := atReturn marked restFlag [.i64 0]
  have readsFlag : step toFlag = .next gotFlag :=
    checked_memory_load_step wasm hostFn limits marked .i64 8 3 0 16368 restFlag [] written
      memoryPresent (by decide) 0 flag
  let beforeRelease := keyFrame marked (keyEpilogue.drop 3) [] [.i32 16384]
  have success := advanceStraight_sound (count := 5)
    (show advanceStraight step 5 gotFlag = some beforeRelease from rfl)
  let atRelease := keyFrame marked [] []
  let done := { (atReturn atRelease [.localGet 2] []) with inst := released.inst }
  have restores : step beforeRelease = .next done :=
    checked_restore_i32 wasm hostFn limits atRelease [.localGet 2] 16384 global found mutable type
  let result := atReturn done [] [.i64 key]
  have loaded : step done = .next result := rfl
  let lookup := awaitingKey state.inst state.host
  let resumed := { released with
    frame := { lookup.frame with
      code := [Instr.localTee 0, .const (.i64 2), .call 24] ++ totalSupplyLookup
      stack := [.i64 key] }
    callers := lookup.callers }
  have finishes : step result = .next resumed := by
    have ran := VM.end_function_step wasm hostFn limits result rfl
    simpa [step, result, done, atRelease, marked, readFrame, before, keyAfterVector,
      keyFrame, atReturn, resumed, lookup, awaitingKey, released, Value.type] using ran
  let afterTee : VM.State σ := atReturn
    { resumed with frame := { resumed.frame with locals := #[.i64 key] } }
    ([Instr.const (.i64 2), .call 24] ++ totalSupplyLookup) [.i64 key]
  have tee : step resumed = .next afterTee := rfl
  have pushes : step afterTee = .next (lookupHasCallReady released key) := rfl
  have outward : VM.Advances step resumed (lookupHasCallReady released key) :=
    .next tee (.next pushes .refl)
  exact .next joins (.next valueAddr (.next readsValue (saveValue.trans
    (.next readsFlag (success.trans (.next restores (.next loaded (.next finishes outward))))))))


/-- Every structurally checked guest segment used by the total_supply proof. -/
structure TotalSupplyChecks (wasm : Module) : Prop where
  entry : totalSupplyEntryChecked wasm = true
  returnU32 : totalSupplyReturnChecked wasm = true
  lookup : totalSupplyHelperChecked wasm = true
  has : totalSupplyHasChecked wasm = true
  get : totalSupplyGetChecked wasm = true
  imports : totalSupplyKeyImportsChecked wasm = true
  initialMemory : totalSupplyLayoutChecked wasm = true
  dispatch : totalSupplyKeyDispatchChecked wasm = true
  symbolMaker : totalSupplyLongSymbolChecked wasm = true
  symbolWrapper : totalSupplySymbolWrapperChecked wasm = true
  symbolResult : totalSupplySymbolResultChecked wasm = true
  readback : totalSupplyReadbackChecked wasm = true
  vectorBranch : totalSupplyVectorBranchChecked wasm = true
  vectorCode : totalSupplyVectorCodeChecked wasm = true
  keyReturn : totalSupplyKeyReturnChecked wasm = true

private theorem resume_void (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (caller : VM.Frame) (rest : List VM.Frame)
    (result : state.frame.result = none) (code : state.frame.code = [])
    (stack : state.frame.stack = []) (labels : state.frame.labels = [])
    (saved : state.callers = caller :: rest) :
    VM.step wasm hostFn limits state = .next { state with frame := caller, callers := rest } := by
  cases state with
  | mk current others inst hostState =>
    cases current with
    | mk outcome operands locals instructions blocks =>
      simp only at result code stack labels saved
      subst outcome operands instructions blocks others
      let before : VM.State σ := {
        frame := { result := none, locals }
        callers := caller :: rest
        inst := inst
        «host» := hostState }
      have ran := VM.end_function_step wasm hostFn limits before rfl
      simpa [before] using ran

private def symbolCopyCaller (code : List Instr) : VM.Frame :=
  { result := none, locals := #[.i32 16368, .i32 16732, .i32 11, .i32 16352], code }

set_option maxHeartbeats 1200000 in
/-- Runs the checked guest key builder from the start of the public Wasm
    export to its instance-storage lookup. The only Host changes are the
    two checked object allocations for the symbol and its vector. -/
theorem loaded_total_supply_builds_key {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol) (checks : TotalSupplyChecks artifact.core)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State)
    (instantiated : VM.instantiate artifact.core = .ok inst)
    (initialStack : inst.globals[0]? = some (.i32 16384))
    (memory : MemoryState) (mem : inst.memory = some memory) (fits : 16384 ≤ memory.bytes.size)
    (localsRoom : 7 ≤ limits.locals) (objectRoom : initial.objects.size + 1 < 2^31) :
    let step := VM.step artifact.core (LinkedLedger.contractFrameHost protocol artifact.core ctx nested) limits
    ∃ final,
      VM.Advances step (supplyStart inst initial) (lookupHasCallReady final (supplyKeyWire initial)) ∧
      final.host = afterSupplyKey initial ∧
      GuestInt256.decode final.host.objects (supplyKeyWire initial) = .ok supplyKey := by
  intro step
  let wasm := artifact.core
  let hostFn := LinkedLedger.contractFrameHost protocol wasm ctx nested
  have n1 : 1 ≤ limits.locals := by omega
  have n3 : 3 ≤ limits.locals := by omega
  have n4 : 4 ≤ limits.locals := by omega
  have nGlobal : 0 < inst.globals.size := by
    by_cases room : 0 < inst.globals.size
    · exact room
    · rw [Array.getElem?_eq_none (Nat.le_of_not_gt room)] at initialStack
      contradiction
  obtain ⟨_, _, _, _, _, _, _, _, publicEntry⟩ :=
    loaded_total_supply_enters_key_builder artifact checks.entry checks.returnU32 checks.lookup hostFn
      limits initial inst n1
  obtain ⟨continuations, tail, joinCode, tailCode, selectSymbol⟩ :=
    loaded_total_supply_selects_key_symbol artifact checks.dispatch checks.initialMemory hostFn limits
      initial inst instantiated initialStack n4
  obtain ⟨atSymbol, makerTail, shortCode, copyTail, symbolEntry, initialHost, initialMem, symbolGlobalsSize, makerShape,
    copyShape, savedCallers⟩ :=
    loaded_total_supply_enters_symbol_import artifact checks.symbolWrapper checks.symbolMaker checks.initialMemory
      hostFn limits initial inst instantiated nGlobal localsRoom continuations tail
  obtain ⟨_, _, _, _, _, _, memoryExported⟩ := checked_has_abi checks.has
  obtain ⟨pinnedMemory, global, pinnedMem, globalFound, mutable, init, _, label⟩ :=
    loaded_total_supply_initial_memory artifact checks.initialMemory inst instantiated
  have globalType : global.init.type = .i32 := by simp [init, Value.type]
  have sameMemory : pinnedMemory = memory := Option.some.inj (pinnedMem.symm.trans mem)
  subst pinnedMemory
  have makerTailEq := checked_symbol_result checks.symbolResult makerShape
  have copyTailEq := Option.some.inj (copyShape.symm.trans (checked_readback checks.readback))
  have tailEq := Option.some.inj (tailCode.symm.trans (checked_vector_branch checks.vectorBranch))
  subst makerTail
  subst copyTail
  subst tail
  have symbolMem : atSymbol.inst.memory = some memory := initialMem.trans mem
  have symbolRoom : atSymbol.host.objects.size < 2^31 := by
    rw [initialHost]
    omega
  obtain ⟨innerStatus, innerWritten, endMaker, innerFlag, innerSymbol, symbolRun, resultMaker,
    codeMaker, stackMaker, labelsMaker, memMaker, globalsMaker, callsMaker, hostMaker⟩ :=
    loaded_total_supply_writes_symbol_result artifact checks.symbolMaker checks.symbolResult checks.imports
      memoryExported ctx nested limits atSymbol memory symbolMem label symbolRoom (by omega)
  let baseKey := symbolCallFrame inst initial continuations vectorBranchAfterSymbol
  let savedKey : VM.Frame := { baseKey.frame with code := vectorBranchAfterSymbol, stack := [] }
  let savedCopy := symbolCopyCaller copySymbol
  have makerCallers : endMaker.callers = savedCopy :: savedKey :: baseKey.callers :=
    callsMaker.trans savedCallers
  have toCopy : step endMaker = .next (wrapperReadback { endMaker with callers := savedKey :: baseKey.callers }) :=
    resume_void wasm hostFn limits endMaker savedCopy _ resultMaker codeMaker stackMaker labelsMaker makerCallers
  let copyBase := { endMaker with callers := savedKey :: baseKey.callers }
  let firstSymbol := supplySymbolWire atSymbol.host
  let makerMemory := { memory with bytes := innerWritten }
  obtain ⟨_, readSymbol⟩ :=
    loaded_total_supply_reads_symbol_for_copy artifact checks.readback hostFn limits copyBase
      memory.bytes innerStatus makerMemory firstSymbol memMaker innerFlag innerSymbol (by omega)
  have firstSize := (Memory.store_spec innerFlag).1
  have symbolSize := (Memory.store_spec innerSymbol).1
  have copiedFits : 16384 ≤ makerMemory.bytes.size := by
    change 16384 ≤ innerWritten.size
    omega
  obtain ⟨outerSymbol, copied, copyDone, wroteSymbol, wroteStatus, copyRun, resultCopy,
    codeCopy, stackCopy, labelsCopy, memCopied, globalsCopy, hostCopy, callsCopy⟩ :=
    (loaded_total_supply_copies_symbol artifact checks.readback hostFn limits copyBase
      makerMemory firstSymbol memMaker copiedFits global globalFound mutable globalType).2
  let beforeVector := keyAfterVector copyDone continuations
  have backToKey : step copyDone = .next (vectorBranchEntry beforeVector) := by
    have recordedCalls : copyDone.callers = savedKey :: baseKey.callers := callsCopy
    exact resume_void wasm hostFn limits copyDone savedKey baseKey.callers resultCopy codeCopy
      stackCopy labelsCopy recordedCalls
  let copiedMem := { makerMemory with bytes := copied }
  obtain ⟨_, selectVector⟩ :=
    loaded_total_supply_selects_vector artifact checks.vectorBranch hostFn limits beforeVector
      makerMemory.bytes outerSymbol copiedMem firstSymbol memCopied wroteSymbol wroteStatus copiedFits
  have stackGlobalSize : 0 < copyBase.inst.globals.size := by
    change 0 < endMaker.inst.globals.size
    rw [globalsMaker, symbolGlobalsSize]
    exact nGlobal
  have stackForVector : beforeVector.inst.globals[0]? = some (.i32 16368) := by
    change copyDone.inst.globals[0]? = _
    rw [globalsCopy]
    exact Array.getElem?_setIfInBounds_self_of_lt stackGlobalSize
  obtain ⟨vectorBuffer, wroteVectorSymbol, vectorWord, prepareVector⟩ :=
    loaded_total_supply_vector_prepares_import artifact checks.vectorCode hostFn limits beforeVector
      copiedMem memCopied global globalFound mutable globalType stackForVector n3 (by
        have high := (Memory.store_spec wroteSymbol).1
        have low := (Memory.store_spec wroteStatus).1
        change 16368 ≤ copied.size
        omega) firstSymbol
  have hostVector : beforeVector.host = afterSupplySymbol initial := by
    change copyDone.host = _
    exact hostCopy.trans (hostMaker.trans (congrArg afterSupplySymbol initialHost))
  have symbolIdentity : firstSymbol = supplySymbolWire initial := congrArg supplySymbolWire initialHost
  let packed := { copiedMem with bytes := vectorBuffer }
  have packedFits : 16384 ≤ packed.bytes.size := by
    have high := (Memory.store_spec wroteSymbol).1
    have low := (Memory.store_spec wroteStatus).1
    have arg := (Memory.store_spec wroteVectorSymbol).1
    change 16384 ≤ vectorBuffer.size
    change outerSymbol.size = innerWritten.size at high
    change vectorBuffer.size = copied.size at arg
    omega
  rw [symbolIdentity] at vectorWord prepareVector selectVector
  obtain ⟨keyStatus, out, vectorDone, markedStatus, storedKey, vectorRun, resultVector,
    codeVector, stackVector, labelsVector, memVector, _, hostKey, callsVector, keyDecoded⟩ :=
    loaded_total_supply_writes_key_result artifact checks.vectorCode checks.imports memoryExported
      ctx nested limits beforeVector initial hostVector packed vectorWord objectRoom packedFits
      global globalFound mutable globalType
  let afterVector := keyAfterVector vectorDone continuations
  have resumeKey : step vectorDone = .next afterVector := by
    exact resume_void wasm hostFn limits vectorDone _ _ resultVector codeVector stackVector labelsVector callsVector
  have keyHandoff :=
    loaded_total_supply_returns_key_to_lookup artifact checks.keyReturn continuations joinCode hostFn limits
      vectorDone packed.bytes keyStatus { packed with bytes := out } (supplyKeyWire initial) memVector
      markedStatus storedKey packedFits global globalFound mutable globalType
  let endKey := { vectorDone with inst := { vectorDone.inst with
    globals := vectorDone.inst.globals.setIfInBounds 0 (.i32 16384) } }
  have first : VM.Advances step (supplyStart inst initial) (longSymbolImport atSymbol 16352 symbolResultCode) :=
    publicEntry.trans (selectSymbol.trans symbolEntry)
  have second : VM.Advances step (longSymbolImport atSymbol 16352 symbolResultCode) (vectorBranchEntry beforeVector) :=
    symbolRun.trans (.next toCopy (readSymbol.trans (copyRun.trans (.next backToKey .refl))))
  have third : VM.Advances step (vectorBranchEntry beforeVector) afterVector :=
    selectVector.trans (prepareVector.trans (vectorRun.trans (.next resumeKey .refl)))
  exact ⟨endKey, first.trans (second.trans (third.trans keyHandoff)), hostKey, keyDecoded⟩

private def totalSupplyEntryAt
    (value : Option (BitVec 32 × Option UInt32)) : Option (Storage.Entry GuestObjects.VectorEntry) :=
  value.map fun (word, deadline) => ⟨⟨.u32 word, none⟩, deadline⟩

private def totalSupplyValue (value : Option (BitVec 32 × Option UInt32)) : BitVec 32 :=
  (value.map Prod.fst).getD 0

private def totalSupplyReadState
    (initial : GuestLedger.State) (value : Option (BitVec 32 × Option UInt32)) : GuestLedger.State :=
  let first := projectedReadHostState (afterSupplyKey initial)
  if value.isSome then projectedReadHostState first else first

set_option maxHeartbeats 600000 in
/-- The public Wasm frame reaches the exact terminal value for either
    ordinary instance-slot case. This proves the complete finite trace in
    the linked frame interpreter, separately from its fuel bound. -/
theorem loaded_total_supply_terminates {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol) (checks : TotalSupplyChecks artifact.core)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State)
    (instantiated : VM.instantiate artifact.core = .ok inst)
    (initialStack : inst.globals[0]? = some (.i32 16384))
    (memory : MemoryState) (mem : inst.memory = some memory) (fits : 16384 ≤ memory.bytes.size)
    (localsRoom : 7 ≤ limits.locals) (objectRoom : initial.objects.size + 1 < 2^31)
    (entry : Option (BitVec 32 × Option UInt32))
    (entryFound : initial.store (ctx.storage.slot .instance supplyKey) = totalSupplyEntryAt entry) :
    let step := VM.step artifact.core (LinkedLedger.contractFrameHost protocol artifact.core ctx nested) limits
    ∃ count final,
      VM.Terminates step (supplyStart inst initial) count
        (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 (totalSupplyValue entry))))) final ∧
      final.host = totalSupplyReadState initial entry := by
  intro step
  obtain ⟨starting, toLookup, hostUpdated, key⟩ :=
    loaded_total_supply_builds_key artifact checks ctx nested limits inst initial instantiated
      initialStack memory mem fits localsRoom objectRoom
  have sameEntry : starting.host.store (ctx.storage.slot .instance supplyKey) = totalSupplyEntryAt entry := by
    rw [hostUpdated]
    exact entryFound
  have room : 2 ≤ limits.locals := by omega
  cases entry with
  | none =>
    obtain ⟨_, final, absent, hostAbsent, _⟩ :=
      loaded_total_supply_absent_after_key artifact checks.returnU32 checks.lookup checks.has
        ctx nested limits starting (supplyKeyWire initial) key sameEntry room
    obtain ⟨count, whole⟩ := toLookup.thenTerminates absent
    have hostResult : final.host = totalSupplyReadState initial none := by
      rw [hostAbsent, hostUpdated]
      rfl
    exact ⟨count, final, whole, hostResult⟩
  | some pair =>
    obtain ⟨supply, deadline⟩ := pair
    obtain ⟨_, _, _, final, present, hostPresent, _⟩ :=
      loaded_total_supply_present_after_key artifact checks.returnU32 checks.lookup checks.has checks.get
        ctx nested limits starting (supplyKeyWire initial) key supply deadline sameEntry room
    obtain ⟨count, whole⟩ := toLookup.thenTerminates present
    have hostResult : final.host = totalSupplyReadState initial (some (supply, deadline)) := by
      rw [hostPresent, hostUpdated]
      rfl
    exact ⟨count, final, whole, hostResult⟩

private def supplyQuery (grants : List (Auth.Tree RuntimeVal)) : GuestLedger.Request :=
  { functionName := "total_supply", args := [], grants := grants }

def supplyInitial (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (grants : List (Auth.Tree RuntimeVal)) : GuestLedger.State :=
  { store := GuestLedger.startStorageFrame ledger.store
    auth := SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, "total_supply", []⟩ grants
    objects := #[]
    contractTtl := ledger.contractTtl
    events := #[]
    prngBase := ctx.initialPrng
    prngFrame := none
    classic := ledger.classic }

private theorem decode_query_u32 (objects : GuestObjects.Table) (word : BitVec 32) :
    GuestInt256.decode objects (SorobanLean.Host.Value.fromU32 word) = .ok (.u32 word) := by
  unfold GuestInt256.decode
  rw [SorobanLean.Host.Value.fromU32, SorobanLean.Host.Value.rawTag_packFields]
  change (GuestInt256.readU32 (SorobanLean.Host.Value.fromU32 word)).map RuntimeVal.u32 = _
  simp [GuestInt256.readU32, GuestObjects.readU32, SorobanLean.Host.Value.fromU32,
    SorobanLean.Host.Value.tryU32, Except.map]
  rfl

private theorem finish_query_u32 (state : GuestLedger.State) (word : BitVec 32)
    (admissible : state.inadmissibleInstanceKeys = []) :
    GuestLedger.finishInvocation (some (.i64 (SorobanLean.Host.Value.fromU32 word))) state =
      .ok (⟨.u32 word, state.events⟩,
        ⟨GuestLedger.commitStorageFrame state.store, state.contractTtl, state.classic⟩) := by
  simp [GuestLedger.finishInvocation, decode_query_u32, GuestError.checkReturn, admissible,
    Bind.bind, Except.bind, Pure.pure, Except.pure]

private def supplyObservation (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (grants : List (Auth.Tree RuntimeVal)) (entry : Option (BitVec 32 × Option UInt32)) :
    GuestLedger.Invocation × GuestLedger.LedgerState :=
  let final := totalSupplyReadState (supplyInitial ctx ledger grants) entry
  (⟨.u32 (totalSupplyValue entry), #[]⟩,
    ⟨GuestLedger.commitStorageFrame final.store, final.contractTtl, final.classic⟩)

private theorem run_before_trace_end {m : Module} {«host» : VM.Host σ} {limits : VM.LimitsConfig}
    (execution : VM.Terminates (VM.step m «host» limits) initial count result final)
    (short : fuel < count) : (VM.run m «host» limits fuel initial).1 = .error .outOfFuel := by
  induction execution generalizing fuel with
  | done stopped =>
    have zero : fuel = 0 := by omega
    rw [zero, VM.run]
  | next advanced rest ih =>
    cases fuel with
    | zero => rfl
    | succ fuel =>
      rw [VM.run, advanced]
      exact ih (by omega)

set_option maxHeartbeats 850000 in
/-- From an admitted request on the pinned linked module, the public
    transaction returns the exact instance U32 or the absent default. It
    emits no events and commits precisely the ledger read projection.
    The finite trace witnesses how much model fuel is needed. Its count
    does not include production CPU or memory costs. -/
theorem linked_total_supply_public
    {protocol : UInt32} (registry : LinkedLedger.Registry protocol)
    (artifact : LinkedLedger.Artifact protocol) (checks : TotalSupplyChecks artifact.loaded.core)
    (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (grants : List (Auth.Tree RuntimeVal)) (fuel childDepth : Nat)
    (inst : VM.Instance) (memory : MemoryState)
    (resolved : LinkedLedger.resolve registry ctx (supplyInitial ctx ledger grants) = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (checked : LinkedLedger.checkExport artifact.loaded.core "total_supply" 0 = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok inst)
    (initialStack : inst.globals[0]? = some (.i32 16384))
    (mem : inst.memory = some memory) (fits : 16384 ≤ memory.bytes.size)
    (entry : Option (BitVec 32 × Option UInt32))
    (entryFound : (supplyInitial ctx ledger grants).store (ctx.storage.slot .instance supplyKey) =
      totalSupplyEntryAt entry) :
    let hostFn := LinkedLedger.contractFrameHost protocol artifact.loaded.core ctx
      (LinkedLedger.runChild registry ctx fuel childDepth)
    let exactOutcome := supplyObservation ctx ledger grants entry
    ∃ count final,
      VM.Terminates (VM.step artifact.loaded.core hostFn {}) (supplyStart inst (supplyInitial ctx ledger grants))
        count (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 (totalSupplyValue entry))))) final ∧
      final.host = totalSupplyReadState (supplyInitial ctx ledger grants) entry ∧
      (count ≤ fuel →
        LinkedLedger.runExport registry ctx fuel childDepth ledger (supplyQuery grants) = .ok exactOutcome ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel childDepth) ledger (supplyQuery grants) =
          (.ok exactOutcome.1, exactOutcome.2)) ∧
      (fuel < count →
        LinkedLedger.runExport registry ctx fuel childDepth ledger (supplyQuery grants) = .error .outOfFuel ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel childDepth) ledger (supplyQuery grants) =
          (.error .outOfFuel, ledger)) := by
  intro hostFn exactOutcome
  let initial := supplyInitial ctx ledger grants
  let request := supplyQuery grants
  let argv : Array Value := #[]
  have prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic =
      .ok (argv, initial) := rfl
  obtain ⟨exported, fn, foundExport, signature, defined, foundFn, locals, code, _⟩ :=
    loaded_total_supply_enters_key_builder artifact.loaded checks.entry checks.returnU32 checks.lookup
      hostFn {} initial inst (by decide)
  obtain ⟨count, final, termination, resultState⟩ :=
    loaded_total_supply_terminates artifact.loaded checks ctx (LinkedLedger.runChild registry ctx fuel childDepth)
      {} inst initial instantiated initialStack memory mem fits (by decide)
      (by change 0 + 1 < 2^31; decide) entry entryFound
  have publicName : request.functionName.startsWith "__" = false := by
    change "total_supply".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  have nameValid : SymbolCodec.validateObject request.functionName.toUTF8 = .ok "total_supply".toUTF8 := rfl
  have exportFound :
      (artifact.loaded.core.exports.find? fun item => item.name = request.functionName && item.kind = .func) =
        some exported := foundExport
  have checkExport : LinkedLedger.checkExport artifact.loaded.core request.functionName argv.size = .ok () :=
    checked
  have capacity : fn.locals.foldl (fun n (length, _) => n + length) argv.size ≤ ({} : VM.LimitsConfig).locals := by
    rw [locals]
    decide
  have publicTrace :
      VM.Terminates (VM.step artifact.loaded.core hostFn {})
        { frame := {
            result := supplySignature.result
            locals := fn.locals.foldl (fun acc (length, kind) => acc ++ Array.replicate length kind.zero) argv
            code := fn.body }
          callers := [{ result := supplySignature.result }]
          inst := inst
          «host» := initial }
        count (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 (totalSupplyValue entry))))) final := by
    simpa [locals, code, argv, supplyStart, supplySignature, resultFrame] using termination
  have parameterTypes : argv.map Value.type = supplySignature.params := by
    simp [argv, supplySignature]
  refine ⟨count, final, termination, resultState, ?_, ?_⟩
  · intro enough
    obtain ⟨exportRun, tx⟩ := LinkedLedger.runExport_terminates registry ctx fuel childDepth ledger request
      artifact argv initial inst "total_supply".toUTF8 exported supplySignature fn count
      (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 (totalSupplyValue entry))))) final
      nameValid publicName prepared resolved linked instantiated checkExport exportFound signature parameterTypes defined
      foundFn capacity publicTrace enough
    have keyList : final.host.inadmissibleInstanceKeys = [] := by
      rw [resultState]
      cases entry <;> rfl
    have finished := finish_query_u32 final.host (totalSupplyValue entry) keyList
    have projected : (⟨.u32 (totalSupplyValue entry), final.host.events⟩,
        ⟨GuestLedger.commitStorageFrame final.host.store, final.host.contractTtl, final.host.classic⟩) =
          exactOutcome := by
      rw [resultState]
      cases entry <;> rfl
    rw [projected] at finished
    dsimp only [Except.mapError, Except.bind] at exportRun tx
    rw [finished] at exportRun tx
    exact ⟨exportRun, tx⟩
  · intro short
    have vmRun := VM.runExportOnInstance_defined artifact.loaded.core hostFn initial
      request.functionName argv fuel {} exported supplySignature fn inst exportFound signature
      parameterTypes defined foundFn capacity
    dsimp only at vmRun
    have failure := LinkedLedger.runExport_resolvedWasm registry ctx fuel childDepth ledger request
      artifact argv initial inst "total_supply".toUTF8 nameValid publicName prepared resolved linked instantiated checkExport
    dsimp only at failure
    rw [vmRun, run_before_trace_end publicTrace short] at failure
    exact ⟨failure, Transaction.step_error _ _ _ _ failure⟩

/-- The frame and executable-reference views of the same admitted ledger
    agree before the query. This holds when the embedder has already
    normalized its shared executable-reference storage. -/
def TotalSupplyCoherentReferences (ledger : GuestLedger.LedgerState) : Prop :=
  let view := GuestLedger.startStorageFrame ledger.store
  GuestExecutableStorage.projectStorage ledger.contractTtl view = view ∧
  GuestExecutableStorage.projectReferences view ledger.contractTtl = ledger.contractTtl

private theorem supply_projection_coherent (ctx : GuestLedger.Context)
    (ledger : GuestLedger.LedgerState) (grants : List (Auth.Tree RuntimeVal))
    (coherent : TotalSupplyCoherentReferences ledger) :
    projectedReadHostState (afterSupplyKey (supplyInitial ctx ledger grants)) =
      afterSupplyKey (supplyInitial ctx ledger grants) := by
  obtain ⟨view, refs⟩ := coherent
  simp [projectedReadHostState, afterSupplyKey, afterSupplySymbol, supplyInitial, view, refs]

/-- In a coherent ledger, the public query's exact committed observation is
    a U32 response, no events, and the original ledger. -/
theorem total_supply_observation_preserves_ledger (ctx : GuestLedger.Context)
    (ledger : GuestLedger.LedgerState) (grants : List (Auth.Tree RuntimeVal))
    (entry : Option (BitVec 32 × Option UInt32)) (coherent : TotalSupplyCoherentReferences ledger) :
    supplyObservation ctx ledger grants entry = (⟨.u32 (totalSupplyValue entry), #[]⟩, ledger) := by
  have stable := supply_projection_coherent ctx ledger grants coherent
  have normalized :
      totalSupplyReadState (supplyInitial ctx ledger grants) entry =
        afterSupplyKey (supplyInitial ctx ledger grants) := by
    cases entry <;> simp [totalSupplyReadState, stable]
  unfold supplyObservation
  rw [normalized]
  cases ledger
  simp [afterSupplyKey, supplyInitial, GuestLedger.commit_untouched_storage]

set_option maxHeartbeats 800000 in
/-- The full public query preserves a coherent input ledger. No account
    authorization grant is required by the NFT export. The actual trace count remains the
    condition for sufficiency of the model's interpreter fuel. -/
theorem linked_total_supply_preserves_ledger
    {protocol : UInt32} (registry : LinkedLedger.Registry protocol)
    (artifact : LinkedLedger.Artifact protocol) (checks : TotalSupplyChecks artifact.loaded.core)
    (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (grants : List (Auth.Tree RuntimeVal)) (fuel childDepth : Nat)
    (inst : VM.Instance) (memory : MemoryState)
    (resolved : LinkedLedger.resolve registry ctx (supplyInitial ctx ledger grants) = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (checked : LinkedLedger.checkExport artifact.loaded.core "total_supply" 0 = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok inst)
    (initialStack : inst.globals[0]? = some (.i32 16384))
    (mem : inst.memory = some memory) (fits : 16384 ≤ memory.bytes.size)
    (entry : Option (BitVec 32 × Option UInt32))
    (entryFound : (supplyInitial ctx ledger grants).store (ctx.storage.slot .instance supplyKey) =
      totalSupplyEntryAt entry)
    (coherent : TotalSupplyCoherentReferences ledger) :
    let hostFn := LinkedLedger.contractFrameHost protocol artifact.loaded.core ctx
      (LinkedLedger.runChild registry ctx fuel childDepth)
    ∃ count final,
      VM.Terminates (VM.step artifact.loaded.core hostFn {}) (supplyStart inst (supplyInitial ctx ledger grants))
        count (.ok (some (.i64 (SorobanLean.Host.Value.fromU32 (totalSupplyValue entry))))) final ∧
      (count ≤ fuel →
        LinkedLedger.runExport registry ctx fuel childDepth ledger (supplyQuery grants) =
          .ok (⟨.u32 (totalSupplyValue entry), #[]⟩, ledger) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel childDepth) ledger (supplyQuery grants) =
          (.ok ⟨.u32 (totalSupplyValue entry), #[]⟩, ledger)) := by
  intro hostFn
  obtain ⟨count, final, trace, _, run, _⟩ :=
    linked_total_supply_public registry artifact checks ctx ledger grants fuel childDepth inst memory
      resolved linked checked instantiated initialStack mem fits entry entryFound
  exact ⟨count, final, trace, fun enough => by
    simpa [total_supply_observation_preserves_ledger ctx ledger grants entry coherent] using run enough⟩


set_option maxHeartbeats 700000 in
/-- The prepared query's exact public observation, stated on committed ledger rows. -/
theorem linked_total_supply_cases
    {protocol : UInt32} (registry : LinkedLedger.Registry protocol)
    (artifact : LinkedLedger.Artifact protocol) (checks : TotalSupplyChecks artifact.loaded.core)
    (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (grants : List (Auth.Tree RuntimeVal)) (fuel childDepth : Nat)
    (inst : VM.Instance) (memory : MemoryState)
    (resolve : LinkedLedger.resolve registry ctx (supplyInitial ctx ledger grants) = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (checked : LinkedLedger.checkExport artifact.loaded.core "total_supply" 0 = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok inst)
    (initialStack : inst.globals[0]? = some (.i32 16384))
    (mem : inst.memory = some memory) (fits : 16384 ≤ memory.bytes.size)
    (value : Option (BitVec 32 × Option UInt32))
    (stored : ledger.store (ctx.storage.slot .instance supplyKey) =
      value.map (fun (word, deadline) => ⟨.u32 word, deadline⟩)) :
    let request : GuestLedger.Request := ⟨"total_supply", [], grants⟩
    let result : GuestLedger.Invocation := ⟨.u32 ((value.map Prod.fst).getD 0), #[]⟩
    let firstData := GuestExecutableStorage.projectStorage ledger.contractTtl (GuestLedger.startStorageFrame ledger.store)
    let firstReferences := GuestExecutableStorage.projectReferences firstData ledger.contractTtl
    let data := if value.isSome then GuestExecutableStorage.projectStorage firstReferences firstData else firstData
    let references := if value.isSome then GuestExecutableStorage.projectReferences data firstReferences else firstReferences
    let next : GuestLedger.LedgerState := ⟨GuestLedger.commitStorageFrame data, references, ledger.classic⟩
    ∃ count,
      (count ≤ fuel → LinkedLedger.runExport registry ctx fuel childDepth ledger request = .ok (result, next) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel childDepth) ledger request = (.ok result, next)) ∧
      (fuel < count → LinkedLedger.runExport registry ctx fuel childDepth ledger request = .error .outOfFuel ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel childDepth) ledger request =
          (.error .outOfFuel, ledger)) := by
  have found : (supplyInitial ctx ledger grants).store (ctx.storage.slot .instance supplyKey) =
      totalSupplyEntryAt value := by
    change (GuestLedger.startStorageFrame ledger.store) (ctx.storage.slot .instance supplyKey) = _
    unfold GuestLedger.startStorageFrame
    rw [stored]
    cases value <;> rfl
  obtain ⟨count, _, _, _, run, short⟩ :=
    linked_total_supply_public registry artifact checks ctx ledger grants fuel childDepth inst memory
      resolve linked checked instantiated initialStack mem fits value found
  cases value <;> exact ⟨count, run, short⟩

end LendingPositionNft

#audit_soroban_theorem LendingPositionNft.loaded_total_supply_returns_u32
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_missing_returns_zero
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_absent_after_key
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_present_after_key
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_enters_key_builder
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_symbol_from_memory
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_vector_from_memory
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_initial_memory
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_selects_key_symbol
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_symbol_maker_reaches_import
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_enters_symbol_import
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_writes_symbol_result
#audit_soroban_theorem LendingPositionNft.reads_total_supply_symbol_result
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_reads_symbol_for_copy
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_copies_symbol
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_selects_vector
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_vector_prepares_import
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_writes_key_result
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_returns_key_to_lookup
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_builds_key
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_terminates
#audit_soroban_theorem LendingPositionNft.linked_total_supply_public
#audit_soroban_theorem LendingPositionNft.total_supply_observation_preserves_ledger
#audit_soroban_theorem LendingPositionNft.linked_total_supply_preserves_ledger

open SorobanLean.Wasm in
#audit_soroban_theorem LendingPositionNft.linked_total_supply_cases

namespace LendingPositionNft.TotalSupplyRelease

open SorobanLean.Wasm hiding Value
open SorobanLean.Host

def releaseHash : ContractTtl.Hash :=
  0x74ff76ca61f8e62de42fc3fdf5fd68fe969b6974fa362081ae1f4ffef5e2cffb

private def shapeChecked (wasm : Module) : Bool :=
  totalSupplyEntryChecked wasm && totalSupplyReturnChecked wasm && totalSupplyHelperChecked wasm &&
  totalSupplyHasChecked wasm && totalSupplyGetChecked wasm && totalSupplyKeyImportsChecked wasm &&
  totalSupplyLayoutChecked wasm && totalSupplyKeyDispatchChecked wasm && totalSupplyLongSymbolChecked wasm &&
  totalSupplySymbolWrapperChecked wasm && totalSupplySymbolResultChecked wasm && totalSupplyReadbackChecked wasm &&
  totalSupplyVectorBranchChecked wasm && totalSupplyVectorCodeChecked wasm && totalSupplyKeyReturnChecked wasm

private def initializedChecked (wasm : Module) : Bool :=
  match VM.instantiate wasm with
  | .error _ => false
  | .ok inst =>
    decide (inst.globals[0]? = some (.i32 16384)) &&
      inst.memory.any (fun memory => decide (16384 ≤ memory.bytes.size))

def artifactChecked (artifact : LinkedLedger.Artifact 28) : Bool :=
  artifact.hash == releaseHash && shapeChecked artifact.loaded.core &&
    (LinkedLedger.link artifact.loaded.core).toOption.isSome &&
    (LinkedLedger.checkExport artifact.loaded.core "total_supply" 0).toOption.isSome &&
    initializedChecked artifact.loaded.core

def registryChecked (registry : LinkedLedger.Registry 28) : Bool :=
  match registry with
  | controller :: pool :: nft :: _ =>
    controller.hash != releaseHash && pool.hash != releaseHash && artifactChecked nft
  | _ => false

theorem checked_release_hash (artifact : LinkedLedger.Artifact 28)
    (checked : artifactChecked artifact = true) : artifact.hash = releaseHash := by
  simp only [artifactChecked, Bool.and_eq_true] at checked
  exact beq_iff_eq.mp checked.1.1.1.1

theorem checked_shape {wasm : Module} (checked : shapeChecked wasm = true) :
    TotalSupplyChecks wasm := by
  simp only [shapeChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨entry, returnU32⟩, lookup⟩, has⟩, get⟩, imports⟩, initialMemory⟩,
    dispatch⟩, symbolMaker⟩, symbolWrapper⟩, symbolResult⟩, readback⟩, vectorBranch⟩,
    vectorCode⟩, keyReturn⟩ := checked
  exact ⟨entry, returnU32, lookup, has, get, imports, initialMemory, dispatch, symbolMaker,
    symbolWrapper, symbolResult, readback, vectorBranch, vectorCode, keyReturn⟩

theorem checked_initialized {wasm : Module} (checked : initializedChecked wasm = true) :
    ∃ inst, VM.instantiate wasm = .ok inst ∧ inst.globals[0]? = some (.i32 16384) ∧
      ∃ memory, inst.memory = some memory ∧ 16384 ≤ memory.bytes.size := by
  unfold initializedChecked at checked
  cases init : VM.instantiate wasm with
  | error err => simp [init] at checked
  | ok inst =>
    rw [init] at checked
    obtain ⟨stack, visible⟩ := Bool.and_eq_true_iff.mp checked
    refine ⟨inst, rfl, of_decide_eq_true stack, ?_⟩
    cases memory : inst.memory with
    | none => simp [memory] at visible
    | some state =>
      simp only [memory, Option.any_some] at visible
      exact ⟨state, rfl, of_decide_eq_true visible⟩

theorem ok_unit_of_some {result : Except ε Unit} (ok : result.toOption.isSome = true) :
    result = .ok () := by
  cases result with
  | error err => simp [Except.toOption] at ok
  | ok value => cases value; rfl

end LendingPositionNft.TotalSupplyRelease

#audit_soroban_theorem LendingPositionNft.TotalSupplyRelease.checked_release_hash
