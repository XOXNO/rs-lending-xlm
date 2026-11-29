import SupplyAggregation

namespace LendingSupply.SupplyAggregationInit

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private def vectorImport : Import := ⟨"v", "_", 4⟩
private def mapImport : Import := ⟨"m", "_", 4⟩
private def noArgsType : FuncType := ⟨#[], some .i64⟩
private def initializers : List Instr := [.call 7, .localSet 5, .call 2, .localSet 6]

def checked (wasm : Module) : Bool :=
  decide (7 < wasm.imports.size ∧ wasm.imports[7]? = some vectorImport ∧
    (VM.functionType wasm 7).toOption = some noArgsType ∧
    2 < wasm.imports.size ∧ wasm.imports[2]? = some mapImport ∧
    (VM.functionType wasm 2).toOption = some noArgsType ∧
    wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0) = true) &&
  (SupplyAggregation.nonemptyContinuation wasm).any (ReceiptSubtraction.checksPrefix initializers)

private theorem type_checked {wasm : Module} {index : Nat}
    (typed : (VM.functionType wasm index).toOption = some noArgsType) :
    VM.functionType wasm index = .ok noArgsType := by
  cases actual : VM.functionType wasm index <;> simp_all [Except.toOption]

private theorem new_map (objects : GuestObjects.Table) (memory : Option MemoryState)
    (room : objects.size < 2^31) : GuestMap.invoke mapImport #[] memory objects =
      ⟨.ok (some (.i64 (GuestObjects.reference objects.size 76))), memory,
        objects.push (.map [])⟩ := by
  have allocated : GuestObjects.alloc objects (.map []) =
      .ok (GuestObjects.reference objects.size 76, objects.push (.map [])) := by
    simp [GuestObjects.alloc, GuestObjects.Object.tag, room]
  change (match (GuestObjects.alloc objects (.map [])).map (fun (wire, next) => (wire, next, memory)) with
    | .error err => (⟨.error err, memory, objects⟩ : VM.HostReply GuestObjects.Table)
    | .ok (wire, next, updated) => ⟨.ok (some (.i64 wire)), updated, next⟩) = _
  rw [allocated]
  rfl

/-- The admitted nonempty batch begins aggregation with an empty ordered vector
    and an empty accumulation map. The exact object handles are stored in f181
    locals five and six in that order. -/
theorem loaded_supply_initializes_aggregation {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (accepted : checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : BitVec 64) (scratch : BitVec 32)
    (publicRest : List Instr) (room : state.host.objects.size + 1 < 2^31) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let vector := GuestObjects.reference state.host.objects.size 75
    let vectorTable := state.host.objects.push (.vector [])
    let map := GuestObjects.reference vectorTable.size 76
    let objects := vectorTable.push (.map [])
    ∃ rest,
      SupplyAggregation.nonemptyContinuation artifact.core = some (initializers ++ rest) ∧
      let before := SupplyAggregation.aggregationState state wire scratch publicRest (initializers ++ rest)
      let next := {before with
        frame := {before.frame with
          code := rest
          locals := (before.frame.locals.setIfInBounds 5 (.i64 vector)).setIfInBounds 6 (.i64 map)}
        «host» := {before.host with objects}}
      VM.Advances (VM.step artifact.core guestHost limits) before next := by
  dsimp only
  obtain ⟨abi, shape⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨vectorExists, vectorFound, vectorTyped, mapExists, mapFound, mapTyped, memoryExport⟩ :=
    of_decide_eq_true abi
  obtain ⟨rest, code⟩ : ∃ rest, SupplyAggregation.nonemptyContinuation artifact.core = some (initializers ++ rest) := by
    cases found : SupplyAggregation.nonemptyContinuation artifact.core with
    | none => simp [found] at shape
    | some instructions =>
      rw [found, Option.any_some] at shape
      obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix shape
      exact ⟨rest, rfl⟩
  refine ⟨rest, code, ?_⟩
  let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
  let step := VM.step artifact.core callback limits
  let before := SupplyAggregation.aggregationState state wire scratch publicRest (initializers ++ rest)
  let vector := GuestObjects.reference state.host.objects.size 75
  let vectorTable := state.host.objects.push (.vector [])
  let map := GuestObjects.reference vectorTable.size 76
  let objects := vectorTable.push (.map [])
  let afterVector := {before with
    frame := {before.frame with
      code := .localSet 5 :: .call 2 :: .localSet 6 :: rest
      stack := [.i64 vector]}
    «host» := {before.host with objects := vectorTable}}
  let atMap := {afterVector with
    frame := {afterVector.frame with
      code := .call 2 :: .localSet 6 :: rest
      stack := []
      locals := before.frame.locals.setIfInBounds 5 (.i64 vector)}}
  let afterMap := {atMap with
    frame := {atMap.frame with code := .localSet 6 :: rest, stack := [.i64 map]}
    «host» := {atMap.host with objects}}
  have allocateVector : step before = .next afterVector := by
    have linked := LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested vectorImport #[]
      before.inst.memory before.host memoryExport rfl rfl (.inl (by decide)) rfl
      (by cases before.host.signedAuthorization <;> rfl)
    have reply : callback vectorImport #[] before.inst.memory before.host =
        ⟨.ok (some (.i64 vector)), before.inst.memory, {before.host with objects := vectorTable}⟩ := by
      change callback vectorImport #[] before.inst.memory before.host = _ at linked
      rw [linked]
      have route : GuestLedger.route vectorImport = some .vector := rfl
      simp only [GuestLedger.invoke, route]
      have emptyVector : GuestVector.invoke vectorImport #[] before.inst.memory before.host.objects =
          ⟨.ok (some (.i64 vector)), before.inst.memory, vectorTable⟩ :=
        GuestVector.new_wire _ _ (by change state.host.objects.size < 2^31; omega)
      rw [emptyVector]
    have called := VM.call_import_step artifact.core callback limits before
      (.localSet 5 :: .call 2 :: .localSet 6 :: rest) 7 noArgsType vectorImport vectorExists vectorFound
      (type_checked vectorTyped)
    have empty : before.frame.stack = [] := rfl
    simp only [noArgsType, empty, List.take_zero, List.reverse_nil, Array.size_empty,
      Array.map_empty, ne_self_iff_false, ↓reduceIte, reply, Option.map_some,
      SorobanLean.Wasm.Value.type, List.drop_zero, List.append_nil] at called
    exact called
  have saveVector : step afterVector = .next atMap := rfl
  have allocateMap : step atMap = .next afterMap := by
    have linked := LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested mapImport #[]
      atMap.inst.memory atMap.host memoryExport rfl rfl (.inl (by decide)) rfl
      (by cases atMap.host.signedAuthorization <;> rfl)
    have reply : callback mapImport #[] atMap.inst.memory atMap.host =
        ⟨.ok (some (.i64 map)), atMap.inst.memory, {atMap.host with objects}⟩ := by
      change callback mapImport #[] atMap.inst.memory atMap.host = _ at linked
      rw [linked]
      have route : GuestLedger.route mapImport = some .map := rfl
      simp only [GuestLedger.invoke, route]
      rw [new_map _ _ (show atMap.host.objects.size < 2^31 by
        change vectorTable.size < 2^31; simpa [vectorTable] using room)]
    have called := VM.call_import_step artifact.core callback limits atMap (.localSet 6 :: rest) 2 noArgsType
      mapImport mapExists mapFound (type_checked mapTyped)
    simpa [step, atMap, noArgsType, afterVector, afterMap, SorobanLean.Wasm.Value.type, reply] using called
  exact .next allocateVector (.next saveVector (.next allocateMap (.next rfl .refl)))

set_option maxHeartbeats 800000 in
/-- A checked nonempty batch continues from the admitted payment vector to the
    actual f181 aggregation locals. No map or vector is assumed to exist in the
    initial object table. The trace allocates both through the linked Host. -/
theorem loaded_supply_nonempty_batch_initializes_accumulators {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (batchChecked : SupplyAggregation.controllerSupplyAggregationChecked artifact.core = true)
    (initializersChecked : checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : BitVec 64) (sp : BitVec 32)
    (entries : List GuestObjects.VectorEntry)
    (atContinuation : SupplyExport.afterSupplyAuthorization artifact.core = some state.frame.code)
    (assets : state.frame.locals[3]? = some (.i64 wire))
    (empty : state.frame.stack = []) (stackValue : state.inst.globals[0]? = some (.i32 sp))
    (capacity : 12 ≤ limits.locals) (room : state.host.objects.size + 1 < 2^31)
    (decoded : GuestObjects.vectorEntries state.host.objects wire = .ok entries)
    (fits : entries.length < 2^32) (nonempty : 0 < entries.length) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let vector := GuestObjects.reference state.host.objects.size 75
    let vectorTable := state.host.objects.push (.vector [])
    let map := GuestObjects.reference vectorTable.size 76
    let objects := vectorTable.push (.map [])
    ∃ publicRest rest final,
      SupplyAggregation.nonemptyContinuation artifact.core = some (initializers ++ rest) ∧
      VM.Advances (VM.step artifact.core callback limits) state final ∧
      final.frame.code = rest ∧ final.frame.stack = [] ∧
      final.frame.locals[0]? = some (.i64 wire) ∧
      final.frame.locals[1]? = some (.i32 (sp - 112)) ∧
      final.frame.locals[5]? = some (.i64 vector) ∧ final.frame.locals[6]? = some (.i64 map) ∧
      final.callers = {state.frame with code := publicRest} :: state.callers ∧
      final.inst.memory = state.inst.memory ∧ final.host = {state.host with objects} := by
  intro callback vector vectorTable map objects
  obtain ⟨publicRest, aggregationRest, tail, _, throughGuard⟩ :=
    SupplyAggregation.loaded_supply_nonempty_batch_reaches_checked_aggregation artifact batchChecked
      ctx nested limits state wire sp entries atContinuation assets empty stackValue capacity decoded fits nonempty
  obtain ⟨rest, code, initialized⟩ := loaded_supply_initializes_aggregation artifact initializersChecked
    ctx nested limits state wire (sp - 112) publicRest room
  have same := Option.some.inj (tail.symm.trans code)
  rw [same] at throughGuard
  exact ⟨publicRest, rest, _, code, throughGuard.trans initialized, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

end LendingSupply.SupplyAggregationInit

#audit_soroban_theorem LendingSupply.SupplyAggregationInit.loaded_supply_initializes_aggregation
#audit_soroban_theorem LendingSupply.SupplyAggregationInit.loaded_supply_nonempty_batch_initializes_accumulators

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Controller Wasm path")
  let .ok artifact := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "failed to load pinned Controller")
  unless LendingSupply.SupplyAggregationInit.checked artifact.core do
    throw (IO.userError "Controller supply aggregation initializers differ from the checked proof")
  IO.println "Controller supply aggregation vector and map initializers match."
