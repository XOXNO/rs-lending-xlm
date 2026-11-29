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
  let entry ← wasm.exports.find? (fun entry => entry.name == "total_supply" && entry.kind == .func)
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

private def supplyKey : RuntimeVal := .vector [.symbol "TotalSupply".toUTF8]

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

end LendingPositionNft

#audit_soroban_theorem LendingPositionNft.loaded_total_supply_returns_u32
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_missing_returns_zero
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_absent_after_key
#audit_soroban_theorem LendingPositionNft.loaded_total_supply_present_after_key

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Position NFT Wasm path")
  let bytes ← IO.FS.readBinFile (System.FilePath.mk path)
  let .ok artifact := Contract.load bytes 28
    | throw (IO.userError "Position NFT Wasm failed to load as Protocol 28")
  unless LendingPositionNft.totalSupplyReturnChecked artifact.core do
    throw (IO.userError "Position NFT total_supply return differs from the checked proof")
  unless LendingPositionNft.totalSupplyHelperChecked artifact.core do
    throw (IO.userError "Position NFT total_supply lookup differs from the checked proof")
  unless LendingPositionNft.totalSupplyHasChecked artifact.core do
    throw (IO.userError "Position NFT total_supply storage-presence call differs from the checked proof")
  unless LendingPositionNft.totalSupplyGetChecked artifact.core do
    throw (IO.userError "Position NFT total_supply storage-read import differs from the checked proof")
  IO.println "Position NFT total_supply lookup and result encoding match the checked proofs."
