import SupplyPaymentIterator
import SorobanLean.ProofAudit

namespace LendingSupply.SupplyPaymentTuple

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private def helperIndex : Nat := 329
private def helperType : FuncType := ⟨#[.i64, .i32], none⟩
private def unpackIndex : Nat := 54
private def unpackImport : Import := ⟨"v", "h", 6⟩
private def unpackType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private def beforeImport : List Instr :=
  [.localGet 0, .localGet 1, .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or), .const (.i64 8589934596)]
private def helperCode : List Instr := beforeImport ++ [.call unpackIndex, .drop]

def checked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ helperIndex ∧ (VM.functionType wasm helperIndex).toOption = some helperType ∧
    unpackIndex < wasm.imports.size ∧ wasm.imports[unpackIndex]? = some unpackImport ∧
    (VM.functionType wasm unpackIndex).toOption = some unpackType ∧
    wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0) = true) &&
  wasm.functions[helperIndex - wasm.imports.size]?.any (fun fn =>
    fn.locals.isEmpty && LendingController.PauseSymbol.codeMatches 20 helperCode fn.body)

private theorem observed_type {wasm : Module} {index : Nat} {spec : FuncType}
    (observed : (VM.functionType wasm index).toOption = some spec) :
    VM.functionType wasm index = .ok spec := by
  cases typed : VM.functionType wasm index <;> simp_all [Except.toOption]

private abbrev point (state : VM.State σ) (code : List Instr) (stack : List SorobanLean.Wasm.Value) :=
  {state with frame := {state.frame with code, stack}}

def entryState (state : VM.State σ) (tuple : BitVec 64) (destination : BitVec 32)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  {state with
    frame := {result := none, locals := #[.i64 tuple, .i32 destination], code := helperCode}
    callers := (point state rest saved).frame :: state.callers}

private def arguments (wire : BitVec 64) (destination : BitVec 32) : Array SorobanLean.Wasm.Value :=
  #[.i64 wire, .i64 (Value.fromU32 destination), .i64 (Value.fromU32 2)]

def unpack (state : GuestLedger.State) (memory : Option MemoryState) (tuple : BitVec 64)
    (destination : BitVec 32) : Except Trap (MemoryState × GuestObjects.Table) := do
  let entries ← GuestObjects.vectorEntries state.objects tuple
  GuestVector.unpackToMemory state.objects memory entries destination.toNat 2

private theorem unpack_reply (wasm : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (tuple : BitVec 64) (destination : BitVec 32)
    (exported : wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0) = true) :
    LinkedLedger.contractFrameHost 28 wasm ctx nested unpackImport (arguments tuple destination) memory state =
      match unpack state memory tuple destination with
      | .error error => ⟨.error error, memory, state⟩
      | .ok (updated, objects) => ⟨.ok (some (.i64 Value.fromVoid)), some updated, {state with objects}⟩ := by
  have notAuth : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects unpackImport (arguments tuple destination)) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger 28 wasm ctx nested unpackImport
    (arguments tuple destination) memory state exported rfl rfl (Or.inl (by decide)) rfl notAuth]
  have route : GuestLedger.route unpackImport = some .vector := rfl
  have direct : GuestVector.invoke unpackImport (arguments tuple destination) memory state.objects =
      match unpack state memory tuple destination with
      | .error error => ⟨.error error, memory, state.objects⟩
      | .ok (updated, objects) => ⟨.ok (some (.i64 Value.fromVoid)), some updated, objects⟩ := by
    let result : Except Trap (BitVec 64 × GuestObjects.Table × Option MemoryState) := do
      let vector ← GuestObjects.vectorEntries state.objects tuple
      let start ← ((GuestObjects.readU32 (Value.fromU32 destination)).map BitVec.toNat).mapError
        (fun _ => GuestObjects.invalidValue)
      let count ← ((GuestObjects.readU32 (Value.fromU32 2)).map BitVec.toNat).mapError
        (fun _ => GuestObjects.invalidValue)
      let (updated, objects) ← GuestVector.unpackToMemory state.objects memory vector start count
      return (Value.fromVoid, objects, some updated)
    change (match result with
    | .error error => (⟨.error error, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
    | .ok (wire, objects, updated) => ⟨.ok (some (.i64 wire)), updated, objects⟩) = _
    have aim : result = (unpack state memory tuple destination).map
        (fun (updated, objects) => (Value.fromVoid, objects, some updated)) := by
      simp only [result, unpack, SupplyPaymentIterator.tag_index, Except.map, Except.mapError,
        Bind.bind, Except.bind]
      cases vector : GuestObjects.vectorEntries state.objects tuple with
      | error => rfl
      | ok entries =>
        cases result : GuestVector.unpackToMemory state.objects memory entries destination.toNat 2 with
        | error => rfl
        | ok values => cases values; rfl
    rw [aim]
    cases run : unpack state memory tuple destination with
    | error => rfl
    | ok values => cases values; rfl
  simp only [GuestLedger.invoke, route, direct]
  cases decoded : unpack state memory tuple destination with
  | error => cases state <;> rfl
  | ok values => cases values; rfl

/-- A two-field payment tuple is copied to guest memory in key/amount order.
    Both translated wires come from the actual two entries in the Host vector. -/
theorem unpack_exact_fields (state : GuestLedger.State) (memory : MemoryState) (tuple : BitVec 64)
    (destination : BitVec 32) (key amount : GuestObjects.VectorEntry)
    (keyWire amountWire : BitVec 64) (afterKey objects : GuestObjects.Table)
    (vector : GuestObjects.vectorEntries state.objects tuple = .ok [key, amount])
    (writable : GuestValueMemory.checkRange (some memory) destination.toNat 2 = .ok memory)
    (marshalKey : GuestVector.returnEntry state.objects key = .ok (keyWire, afterKey))
    (marshalAmount : GuestVector.returnEntry afterKey amount = .ok (amountWire, objects)) :
    unpack state (some memory) tuple destination =
      .ok (GuestValueMemory.writeWords memory destination.toNat [keyWire, amountWire], objects) := by
  simp [unpack, vector, GuestVector.unpackToMemory, writable, GuestVector.marshalEntries, marshalKey,
    marshalAmount, Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- Once the vector is decoded, the arity error precedes destination validation
    and either entry's marshalling. -/
theorem unpack_rejects_wrong_arity (state : GuestLedger.State) (memory : Option MemoryState) (tuple : BitVec 64)
    (destination : BitVec 32) (entries : List GuestObjects.VectorEntry)
    (found : GuestObjects.vectorEntries state.objects tuple = .ok entries)
    (wrong : entries.length ≠ 2) :
    unpack state memory tuple destination = .error (.hostError 4 9) := by
  simp [unpack, found, Bind.bind, Except.bind, GuestVector.unpack_wrong_length _ _ _ _ _ wrong]

set_option maxHeartbeats 1100000 in
/-- Execute the checked Controller f329 entry through its linked v.h unpack
    call. The Host determines the exact result, memory, and object table from
    the tuple. Success leaves the Host Void return for the next Wasm drop. -/
theorem loaded_tuple_unpack_call {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (accepted : checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (tuple : BitVec 64) (destination : BitVec 32)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call helperIndex :: rest)
    (stack : state.frame.stack = .i32 destination :: .i64 tuple :: saved)
    (room : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let entry := entryState state tuple destination rest saved
    ∃ before,
      VM.Advances (VM.step artifact.core callback limits) state before ∧
      before.frame.code = [.call unpackIndex, .drop] ∧
      before.frame.stack = [.i64 (Value.fromU32 2), .i64 (Value.fromU32 destination), .i64 tuple] ∧
      before.frame.locals = #[.i64 tuple, .i32 destination] ∧
      before.inst = state.inst ∧ before.callers = entry.callers ∧ before.host = state.host ∧
      VM.step artifact.core callback limits before =
        match unpack state.host state.inst.memory tuple destination with
        | .error error => .done (.error error) (point before [.drop] before.frame.stack)
        | .ok (updated, objects) =>
          .next {point before [.drop] [.i64 Value.fromVoid] with
            inst := {before.inst with memory := some updated}
            «host» := {state.host with objects}} := by
  intro callback entry
  obtain ⟨abi, bodyChecked⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨defined, helperTyped, imported, importFound, importTyped, memoryExport⟩ := of_decide_eq_true abi
  obtain ⟨fn, found, locals, body⟩ :
      ∃ fn, artifact.core.functions[helperIndex - artifact.core.imports.size]? = some fn ∧
        fn.locals = #[] ∧ fn.body = helperCode := by
    cases lookup : artifact.core.functions[helperIndex - artifact.core.imports.size]? with
    | none => simp [lookup] at bodyChecked
    | some fn =>
      rw [lookup, Option.any_some] at bodyChecked
      obtain ⟨locals, body⟩ := Bool.and_eq_true_iff.mp bodyChecked
      exact ⟨fn, rfl, Array.isEmpty_iff.mp locals, LendingController.PauseSymbol.code_matches body⟩
  let step := VM.step artifact.core callback limits
  let codeAt (offset : Nat) := helperCode.drop offset
  let tagged := Value.fromU32 destination
  let count := Value.fromU32 2
  let before := point entry (codeAt 8) [.i64 count, .i64 tagged, .i64 tuple]
  have packedDestination : (Integer.extendI32U destination <<< 32) ||| 4 = tagged :=
    SupplyPaymentIterator.packed_index destination
  have stepPack : step (point entry (codeAt 6) [.i64 4, .i64 (Integer.extendI32U destination <<< 32), .i64 tuple]) =
      .next (point entry (codeAt 7) [.i64 tagged, .i64 tuple]) := by
    rw [← packedDestination]
    rfl
  have start : state = point state (.call helperIndex :: rest) (.i32 destination :: .i64 tuple :: saved) := by
    cases state with
    | mk frame callers inst live =>
      cases frame
      simp_all
  have enter : step state = .next entry := by
    have entered := VM.call_defined_step artifact.core callback limits
      (point state [] (.i32 destination :: .i64 tuple :: saved)) rest helperIndex helperType fn
      defined found (observed_type helperTyped)
    rw [locals, body] at entered
    let actualArgs : Array SorobanLean.Wasm.Value := #[.i64 tuple, .i32 destination]
    have args : ((point state [] (.i32 destination :: .i64 tuple :: saved)).frame.stack.take
        helperType.params.size).reverse.toArray = actualArgs := rfl
    have argsSize : actualArgs.size = helperType.params.size := rfl
    have argsType : actualArgs.map SorobanLean.Wasm.Value.type = helperType.params := by
      simp [actualArgs, helperType, SorobanLean.Wasm.Value.type]
    simp only [args, argsSize, argsType, ne_self_iff_false, ↓reduceIte] at entered
    change step (point state (.call helperIndex :: rest) (.i32 destination :: .i64 tuple :: saved)) =
      (if limits.locals < 2 then
        .done (.error .resourceLimit) (point state (.call helperIndex :: rest) (.i32 destination :: .i64 tuple :: saved))
      else .next entry) at entered
    rw [ite_eq_right (Nat.not_lt.mpr room)] at entered
    exact (congrArg step start).trans entered
  refine ⟨before, ?_, rfl, rfl, rfl, rfl, rfl, rfl, ?_⟩
  · refine .next enter (.next rfl (.next rfl (.next rfl (.next rfl ?_))))
    exact .next rfl (.next rfl (.next stepPack (.next rfl .refl)))
  · have called := VM.call_import_step artifact.core callback limits
      (point entry [] [.i64 count, .i64 tagged, .i64 tuple]) [.drop] unpackIndex unpackType unpackImport
      imported importFound (observed_type importTyped)
    have argList : ((point entry [] [.i64 count, .i64 tagged, .i64 tuple]).frame.stack.take
        unpackType.params.size).reverse.toArray = arguments tuple destination := rfl
    have size : (arguments tuple destination).size = unpackType.params.size := rfl
    have typed : (arguments tuple destination).map SorobanLean.Wasm.Value.type = unpackType.params := by
      simp [arguments, unpackType, SorobanLean.Wasm.Value.type]
    have remainder : (point entry [] [.i64 count, .i64 tagged, .i64 tuple]).frame.stack.drop
        unpackType.params.size = [] := rfl
    have reply : callback unpackImport (arguments tuple destination) entry.inst.memory entry.host = _ :=
      unpack_reply artifact.core ctx nested state.host state.inst.memory tuple destination memoryExport
    simp only [argList, size, typed, remainder, ne_self_iff_false, ↓reduceIte, reply] at called
    cases result : unpack state.host state.inst.memory tuple destination with
    | error error =>
      simp only [result] at called
      exact called
    | ok values =>
      obtain ⟨memory, objects⟩ := values
      simp only [result, Option.map_some, SorobanLean.Wasm.Value.type, unpackType, ↓reduceIte] at called
      exact called

end LendingSupply.SupplyPaymentTuple

#audit_soroban_theorem LendingSupply.SupplyPaymentTuple.unpack_exact_fields
#audit_soroban_theorem LendingSupply.SupplyPaymentTuple.unpack_rejects_wrong_arity
#audit_soroban_theorem LendingSupply.SupplyPaymentTuple.loaded_tuple_unpack_call
