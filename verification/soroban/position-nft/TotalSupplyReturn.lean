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
      fn.body = stackAlloc ++ wrapKeyBlocks continuations (keyLeaf tail) := by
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
          exact ⟨fn, continuations, tail, rfl, locals, depth,
            (allocator_sound allocation).trans (by rw [wrapped, selection_sound selected])⟩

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
      code := [.localTee 0, .const (.i64 2), .call 24] ++ totalSupplyLookup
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
      VM.Advances (VM.step artifact.core hostFn limits) (awaitingKey inst initial)
        (symbolCallFrame inst initial continuations tail) := by
  let wasm := artifact.core
  obtain ⟨defined, signature, fn, continuations, tail, code, locals, _, shape⟩ :=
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
  exact ⟨continuations, tail, .next callKey (.next getStack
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
    ∃ ready rest,
      VM.Advances (VM.step artifact.core hostFn limits) (symbolCallFrame inst initial continuations tail)
        (longSymbolImport ready 16352 rest) ∧
      ready.host = initial ∧ ready.inst.memory = inst.memory := by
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
  exact ⟨ready, finish, .next wrap (.next getGlobal (allocation.trans
    (.next setGlobal (prepareMaker.trans (.next enterMaker makerPath))))), rfl, rfl⟩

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
      final.frame.code = [] ∧ final.frame.stack = [] ∧ final.frame.labels = [] ∧
      final.inst.memory = some { memory with bytes := written } ∧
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
  refine ⟨status, written, final, statusStored, symbolStored, ?_, rfl, rfl, rfl, rfl, rfl, rfl⟩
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

private def wrapperCopyCode (wasm : Module) : Option (List Instr) := do
  let fn ← wasm.functions[28 - wasm.imports.size]?
  symbolWrapperTail fn.body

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
  unless LendingPositionNft.totalSupplyEntryChecked artifact.core do
    throw (IO.userError "Position NFT total_supply public entry differs from the checked proof")
  unless LendingPositionNft.totalSupplyKeyImportsChecked artifact.core do
    throw (IO.userError "Position NFT total_supply key imports differ from the checked proofs")
  unless LendingPositionNft.totalSupplyLayoutChecked artifact.core do
    throw (IO.userError "Position NFT total_supply initial memory differs from the checked proof")
  unless LendingPositionNft.totalSupplyKeyDispatchChecked artifact.core do
    throw (IO.userError "Position NFT total_supply key dispatch differs from the checked proof")
  unless LendingPositionNft.totalSupplyLongSymbolChecked artifact.core do
    throw (IO.userError "Position NFT total_supply long-symbol branch differs from the checked proof")
  unless LendingPositionNft.totalSupplySymbolWrapperChecked artifact.core do
    throw (IO.userError "Position NFT total_supply symbol wrapper differs from the checked proof")
  unless LendingPositionNft.totalSupplySymbolResultChecked artifact.core do
    throw (IO.userError "Position NFT total_supply symbol result differs from the checked proof")
  unless LendingPositionNft.totalSupplyReadbackChecked artifact.core do
    throw (IO.userError "Position NFT total_supply symbol readback differs from the checked proof")
  IO.println "Position NFT total_supply lookup and result encoding match the checked proofs."
