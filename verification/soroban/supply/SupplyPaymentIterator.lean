import SupplyCursor
import PauseSymbol
import SorobanLean.ProofAudit

namespace LendingSupply.SupplyPaymentIterator

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private def iteratorIndex : Nat := 182
private def iteratorType : FuncType := ⟨#[.i32, .i32], none⟩
private def iteratorLocals : Array (Nat × ValType) := #[(1, .i32)]
private def getImport : Import := ⟨"v", "1", 1⟩
private def getType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def exhausted : List Instr :=
  [.localGet 0, .const (.i64 2), .memory (.store .i64 8 3 0), .ret]

private def increment : List Instr :=
  [.localGet 1, .localGet 2, .const (.i32 1), .numeric (.bin .i32 .add),
    .memory (.store .i32 4 2 8)]

private def fetch : List Instr :=
  [.localGet 0, .localGet 1, .memory (.load .i64 8 false 3 0), .localGet 2,
    .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or), .call 14, .call 328] ++ increment

private def iteratorCode : List Instr :=
  [.localGet 1, .memory (.load .i32 4 false 2 8), .localTee 2,
    .localGet 1, .memory (.load .i32 4 false 2 12), .numeric (.rel .i32 .geU),
    .ite none exhausted []] ++ fetch

def checked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ iteratorIndex ∧
    (VM.functionType wasm iteratorIndex).toOption = some iteratorType ∧
    14 < wasm.imports.size ∧ wasm.imports[14]? = some getImport ∧
    (VM.functionType wasm 14).toOption = some getType ∧
    wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0) = true) &&
  wasm.functions[iteratorIndex - wasm.imports.size]?.any (fun fn =>
    decide (fn.locals = iteratorLocals) && LendingController.PauseSymbol.codeMatches 40 iteratorCode fn.body)

private theorem observed_type {wasm : Module} {index : Nat} {spec : FuncType}
    (observed : (VM.functionType wasm index).toOption = some spec) :
    VM.functionType wasm index = .ok spec := by
  cases typed : VM.functionType wasm index <;> simp_all [Except.toOption]

private abbrev point (state : VM.State σ) (code : List Instr) (stack : List SorobanLean.Wasm.Value) :=
  {state with frame := {state.frame with code, stack}}

private abbrev writeLocal (state : VM.State σ) (loc : Nat) (word : SorobanLean.Wasm.Value) :=
  {state with frame := {state.frame with locals := state.frame.locals.setIfInBounds loc word}}

def entryState (state : VM.State σ) (base : BitVec 32) (rest : List Instr) : VM.State σ :=
  {state with
    frame := {result := none, locals := #[.i32 (base + 64), .i32 (base + 48), .i32 0], code := iteratorCode}
    callers := (point (writeLocal state 2 (.i32 (base + 64))) rest []).frame :: state.callers}

set_option maxHeartbeats 1100000 in
/-- The released first-payment block calls f182 with the actual output and cursor
    pointers. The caller retains the output pointer in local two. -/
theorem loaded_supply_enters_payment_iterator {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (accepted : checked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (path : SupplyCursor.LoopPath) (base oldOutput : BitVec 32)
    (code : state.frame.code = path.body) (empty : state.frame.stack = [])
    (baseAt : state.frame.locals[1]? = some (.i32 base))
    (outputAt : state.frame.locals[2]? = some (.i32 oldOutput))
    (room : 3 ≤ limits.locals) :
    VM.Advances (VM.step artifact.core hostFn limits) state (entryState state base path.bodyTail) := by
  obtain ⟨abi, fnChecked⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨defined, typed, _, _, _, _⟩ := of_decide_eq_true abi
  have typeFound := observed_type typed
  obtain ⟨fn, found, locals, body⟩ :
      ∃ fn, artifact.core.functions[iteratorIndex - artifact.core.imports.size]? = some fn ∧
        fn.locals = iteratorLocals ∧ fn.body = iteratorCode := by
    cases lookup : artifact.core.functions[iteratorIndex - artifact.core.imports.size]? with
    | none => simp [lookup] at fnChecked
    | some fn =>
      rw [lookup, Option.any_some] at fnChecked
      obtain ⟨locals, body⟩ := Bool.and_eq_true_iff.mp fnChecked
      exact ⟨fn, rfl, of_decide_eq_true locals, LendingController.PauseSymbol.code_matches body⟩
  let step := VM.step artifact.core hostFn limits
  let codeAt (offset : Nat) := SupplyCursor.firstPayment.drop offset ++ path.bodyTail
  let withOutput := writeLocal state 2 (.i32 (base + 64))
  have start : state = point state (codeAt 0) [] := by
    cases state with
    | mk frame callers inst live =>
      cases frame
      simp_all [codeAt, SupplyCursor.LoopPath.body]
  have getBase : step state = .next (point state (codeAt 1) [.i32 base]) := by
    have first := VM.local_get_step artifact.core hostFn limits (point state [] []) (codeAt 1) 1
    rw [show step state = step (point state (codeAt 0) []) from congrArg step start]
    simp only [baseAt] at first
    exact first
  have subtract : step (point state (codeAt 2) [.i32 (-64), .i32 base]) =
      .next (point state (codeAt 3) [.i32 (base + 64)]) := by
    have offset : base - (-64 : BitVec 32) = base + 64 := by bv_decide
    rw [← offset]
    rfl
  have keepOutput : step (point state (codeAt 3) [.i32 (base + 64)]) =
      .next (point withOutput (codeAt 4) [.i32 (base + 64)]) := by
    have tee := VM.local_write_step artifact.core hostFn limits (point state [] [.i32 (base + 64)]) (codeAt 4) 2 true
    simp only [outputAt, SorobanLean.Wasm.Value.type, ↓reduceIte] at tee
    exact tee
  have baseRetained : withOutput.frame.locals[1]? = some (.i32 base) := by
    simpa only [withOutput, Array.getElem?_setIfInBounds_ne (by decide : 2 ≠ 1)] using baseAt
  have getAgain : step (point withOutput (codeAt 4) [.i32 (base + 64)]) =
      .next (point withOutput (codeAt 5) [.i32 base, .i32 (base + 64)]) := by
    have take := VM.local_get_step artifact.core hostFn limits (point withOutput [] [.i32 (base + 64)]) (codeAt 5) 1
    simp only [baseRetained] at take
    exact take
  have call : step (point withOutput (codeAt 7) [.i32 (base + 48), .i32 (base + 64)]) =
      .next (entryState state base path.bodyTail) := by
    have enter := VM.call_defined_step artifact.core hostFn limits
      (point withOutput [] [.i32 (base + 48), .i32 (base + 64)]) path.bodyTail
      iteratorIndex iteratorType fn defined found typeFound
    have capacity : ¬ limits.locals < 3 := by omega
    rw [locals, body] at enter
    let actualArgs : Array SorobanLean.Wasm.Value := #[.i32 (base + 64), .i32 (base + 48)]
    have args : ((point withOutput [] [.i32 (base + 48), .i32 (base + 64)]).frame.stack.take
        iteratorType.params.size).reverse.toArray = actualArgs := rfl
    have argsSize : actualArgs.size = iteratorType.params.size := rfl
    have argsType : actualArgs.map SorobanLean.Wasm.Value.type = iteratorType.params := by
      simp [actualArgs, iteratorType, SorobanLean.Wasm.Value.type]
    simp only [args, argsSize, argsType, ne_self_iff_false, ↓reduceIte] at enter
    change step (point withOutput (codeAt 7) [.i32 (base + 48), .i32 (base + 64)]) =
      (if limits.locals < 3 then
        .done (.error .resourceLimit) (point withOutput (codeAt 7) [.i32 (base + 48), .i32 (base + 64)])
      else .next (entryState state base path.bodyTail)) at enter
    rw [ite_eq_right capacity] at enter
    exact enter
  refine .next getBase (.next rfl (.next subtract (.next keepOutput (.next getAgain ?_))))
  exact .next rfl (.next rfl (.next call .refl))

private theorem packed_index (index : BitVec 32) :
    (Integer.extendI32U index <<< 32) ||| 4 = Value.fromU32 index := by
  apply BitVec.eq_of_toNat_eq
  rw [BitVec.toNat_or, BitVec.toNat_shiftLeft, Integer.extendI32U_spec, Value.fromU32_nat]
  change (index.toNat <<< 32) % 2^64 ||| 4 = _
  have bound : (index.toNat <<< 32) < 2^64 := by
    rw [Nat.shiftLeft_eq]
    have := index.isLt
    omega
  rw [Nat.mod_eq_of_lt bound, ← Nat.shiftLeft_add_eq_or_of_lt (by decide : 4 < 2^32), Nat.shiftLeft_eq]

private theorem tag_index (index : BitVec 32) :
    GuestObjects.readU32 (Value.fromU32 index) = .ok index := by
  have canonical : Value.minor (Value.fromU32 index) = 0 := Value.minor_packFields _ _ _
  simp [GuestObjects.readU32, canonical, Pure.pure, Except.pure]

private theorem get_reply (wasm : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState)
    (vectorWire : BitVec 64) (index : BitVec 32) (entries : List GuestObjects.VectorEntry)
    (exported : wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0) = true)
    (vector : GuestObjects.vectorEntries state.objects vectorWire = .ok entries)
    (bound : index.toNat < entries.length) :
    LinkedLedger.contractFrameHost 28 wasm ctx nested getImport #[.i64 vectorWire, .i64 (Value.fromU32 index)]
        memory state =
      match GuestVector.returnEntry state.objects entries[index.toNat] with
      | .ok (wire, objects) => ⟨.ok (some (.i64 wire)), memory, {state with objects}⟩
      | .error trap => ⟨.error trap, memory, state⟩ := by
  have notAuth : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects getImport #[.i64 vectorWire, .i64 (Value.fromU32 index)]) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger 28 wasm ctx nested getImport
    #[.i64 vectorWire, .i64 (Value.fromU32 index)] memory state exported rfl rfl (Or.inl (by decide)) rfl notAuth]
  have exactEntry : VectorModel.get entries index.toNat = .ok entries[index.toNat] := by
    rw [VectorModel.get_spec, dite_eq_left bound]
  have route : GuestLedger.route getImport = some .vector := rfl
  have direct : GuestVector.invoke getImport #[.i64 vectorWire, .i64 (Value.fromU32 index)] memory state.objects =
      match GuestVector.returnEntry state.objects entries[index.toNat] with
      | .ok (wire, objects) => ⟨.ok (some (.i64 wire)), memory, objects⟩
      | .error trap => ⟨.error trap, memory, state.objects⟩ := by
    let result : Except Trap (BitVec 64 × GuestObjects.Table × Option MemoryState) := do
      let loadedVector ← GuestObjects.vectorEntries state.objects vectorWire
      let index ← ((GuestObjects.readU32 (Value.fromU32 index)).map BitVec.toNat).mapError
        (fun _ => GuestObjects.invalidValue)
      let loadedEntry ← (VectorModel.get loadedVector index).mapError GuestVector.errorTrap
      let (word, objects) ← GuestVector.returnEntry state.objects loadedEntry
      return (word, objects, memory)
    change (match result with
    | .error error => (⟨.error error, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
    | .ok (word, objects, nextMemory) => ⟨.ok (some (.i64 word)), nextMemory, objects⟩) = _
    simp only [result, vector, tag_index, exactEntry, Except.map, Except.mapError, Bind.bind, Except.bind]
    cases fetched : GuestVector.returnEntry state.objects entries[index.toNat] with
    | error => rfl
    | ok value => cases value; rfl
  simp only [GuestLedger.invoke, route, direct]
  cases fetched : GuestVector.returnEntry state.objects entries[index.toNat] with
  | error => cases state <;> rfl
  | ok value => cases value <;> rfl

def afterGet : List Instr := .call 328 :: increment

set_option maxHeartbeats 1400000 in
/-- For any in-range payment index, f182 reads the checked cursor and fetches the
    exact original entry through the linked vector ABI. A marshalling error is
    the exact Host trap at that call, before payment decoding or increment. -/
theorem loaded_payment_iterator_fetches_in_range {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (accepted : checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (caller : VM.State GuestLedger.State) (base : BitVec 32) (callerRest : List Instr)
    (memory : MemoryState) (wire : BitVec 64) (index : BitVec 32) (entries : List GuestObjects.VectorEntry)
    (visible : caller.inst.memory = some memory)
    (indexRead : Memory.load memory.bytes (base + 48) 8 4 = .ok index)
    (countRead : Memory.load memory.bytes (base + 48) 12 4 = .ok (BitVec.ofNat 32 entries.length))
    (vectorRead : Memory.load memory.bytes (base + 48) 0 8 = .ok wire)
    (vector : GuestObjects.vectorEntries caller.host.objects wire = .ok entries)
    (fits : entries.length < 2^32) (bound : index.toNat < entries.length) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let entry := entryState caller base callerRest
    ∃ before,
      VM.Advances (VM.step artifact.core callback limits) entry before ∧
      before.frame.code = .call 14 :: afterGet ∧
      before.frame.stack = [.i64 (Value.fromU32 index), .i64 wire, .i32 (base + 64)] ∧
      before.frame.locals = #[.i32 (base + 64), .i32 (base + 48), .i32 index] ∧
      before.inst = caller.inst ∧ before.callers = entry.callers ∧ before.host = caller.host ∧
      VM.step artifact.core callback limits before =
        match GuestVector.returnEntry caller.host.objects entries[index.toNat] with
        | .error trap => .done (.error trap) (point before afterGet before.frame.stack)
        | .ok (value, objects) =>
          .next {point before afterGet [.i64 value, .i32 (base + 64)] with
            «host» := {caller.host with objects}} := by
  intro callback entry
  obtain ⟨abi, _⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨_, _, imported, importFound, importType, exported⟩ := of_decide_eq_true abi
  let step := VM.step artifact.core callback limits
  let cursor := base + 48
  let output := base + 64
  let count := BitVec.ofNat 32 entries.length
  let withIndex := writeLocal entry 2 (.i32 index)
  let tail (offset : Nat) := iteratorCode.drop offset
  let atGet := point withIndex (.call 14 :: afterGet) [.i64 (Value.fromU32 index), .i64 wire, .i32 output]
  have readIndex := ReceiptSubtraction.step_load_i32 artifact.core callback limits entry memory cursor 8
    4 2 index [] (tail 2) (by decide) visible (by rw [Memory.loadU, indexRead]; rfl)
  have readCount := ReceiptSubtraction.step_load_i32 artifact.core callback limits withIndex memory cursor 12
    4 2 count [.i32 index] (tail 5) (by decide) visible (by rw [Memory.loadU, countRead]; rfl)
  have readVector := ReceiptSubtraction.step_load_i64 artifact.core callback limits withIndex memory cursor 0 wire
    [.i32 output] (tail 10) visible (by rw [Memory.loadU, vectorRead]; rfl)
  have countNat : count.toNat = entries.length := by
    simp [count, BitVec.toNat_ofNat, Nat.mod_eq_of_lt fits]
  have inRange : Integer.evalRel .geU index count = 0 := by
    have no : count.ule index = false := Bool.eq_false_iff.mpr (fun yes =>
      (Nat.not_le_of_lt bound) (countNat ▸ BitVec.ule_iff_toNat_le.mp yes))
    simp [Integer.evalRel, no]
  have compare : step (point withIndex (tail 5) [.i32 count, .i32 index]) =
      .next (point withIndex (tail 6) [.i32 0]) := by
    rw [← inRange]
    rfl
  let falseBranch := {point withIndex [] [] with frame := {(point withIndex [] []).frame with
    labels := ⟨.block, none, [], fetch⟩ :: withIndex.frame.labels}}
  have skipExhausted : step (point withIndex (tail 6) [.i32 0]) = .next falseBranch := rfl
  have closeBranch : step falseBranch = .next (point withIndex fetch []) := rfl
  have packIndex : step (point withIndex (tail 15)
        [.i64 4, .i64 (Integer.extendI32U index <<< 32), .i64 wire, .i32 output]) = .next atGet := by
    change _ = VM.Step.next (point withIndex (.call 14 :: afterGet) [.i64 (Value.fromU32 index), .i64 wire, .i32 output])
    rw [← packed_index]
    rfl
  refine ⟨atGet, ?_, rfl, rfl, rfl, rfl, rfl, rfl, ?_⟩
  · refine .next rfl (.next readIndex (.next rfl (.next rfl (.next readCount (.next compare ?_)))))
    refine .next skipExhausted (.next closeBranch (.next rfl (.next rfl (.next readVector ?_))))
    exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next packIndex .refl)))))
  · have actual := get_reply artifact.core ctx nested caller.host caller.inst.memory wire index entries
      exported vector bound
    have call := VM.call_import_step artifact.core callback limits
      (point withIndex [] [.i64 (Value.fromU32 index), .i64 wire, .i32 output]) afterGet 14
      getType getImport imported importFound (observed_type importType)
    have reply : callback getImport #[.i64 wire, .i64 (Value.fromU32 index)] withIndex.inst.memory withIndex.host = _ :=
      actual
    have args : ((point withIndex [] [.i64 (Value.fromU32 index), .i64 wire, .i32 output]).frame.stack.take
        getType.params.size).reverse.toArray = #[.i64 wire, .i64 (Value.fromU32 index)] := rfl
    have restStack : (point withIndex [] [.i64 (Value.fromU32 index), .i64 wire, .i32 output]).frame.stack.drop
        getType.params.size = [.i32 output] := rfl
    simp only [args, restStack] at call
    have size : (#[.i64 wire, .i64 (Value.fromU32 index)] : Array SorobanLean.Wasm.Value).size = getType.params.size := rfl
    have types : (#[.i64 wire, .i64 (Value.fromU32 index)] : Array SorobanLean.Wasm.Value).map SorobanLean.Wasm.Value.type =
      getType.params := by simp [getType, SorobanLean.Wasm.Value.type]
    simp only [size, types, ne_self_iff_false, ↓reduceIte] at call
    cases fetched : GuestVector.returnEntry caller.host.objects entries[index.toNat] with
    | error trap =>
      simp only [reply, fetched] at call
      exact call
    | ok result =>
      obtain ⟨value, objects⟩ := result
      simp only [reply, fetched, Option.map_some, SorobanLean.Wasm.Value.type, getType, ↓reduceIte] at call
      exact call

/-- The first element is fetched from the original vector. On return the loaded
    payment word and output pointer are ready for f328. A marshalling trap
    terminates this step with the original Host and instance. -/
def FirstFetch (wasm : Module) (callback : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (cursor : VM.State GuestLedger.State) (path : SupplyCursor.LoopPath) (base : BitVec 32)
    (vector : BitVec 64) (first : GuestObjects.VectorEntry) : Prop :=
  ∃ before,
    VM.Advances (VM.step wasm callback limits) cursor before ∧
    before.frame.code = .call 14 :: afterGet ∧
    before.frame.stack = [.i64 (Value.fromU32 0), .i64 vector, .i32 (base + 64)] ∧
    before.frame.locals = #[.i32 (base + 64), .i32 (base + 48), .i32 0] ∧
    before.inst = cursor.inst ∧ before.callers = (entryState cursor base path.bodyTail).callers ∧
    before.host = cursor.host ∧
    VM.step wasm callback limits before =
      match GuestVector.returnEntry cursor.host.objects first with
      | .error trap => .done (.error trap) (point before afterGet before.frame.stack)
      | .ok (value, objects) =>
        .next {point before afterGet [.i64 value, .i32 (base + 64)] with
          «host» := {cursor.host with objects}}

private theorem cursor_field (memory : Memory.LinearMemory) (base offset : BitVec 32) (bytes : Nat)
    (fits : base.toNat + 48 < 2^32) (offsetFits : 48 + offset.toNat < 2^32) :
    Memory.load memory (base + 48) offset bytes = Memory.load memory base (48 + offset) bytes := by
  have same : Memory.effectiveAddress (base + 48) offset = Memory.effectiveAddress base (48 + offset) := by
    simp only [Memory.effectiveAddress, BitVec.toNat_add]
    change (base.toNat + 48) % 2^32 + offset.toNat = base.toNat + (48 + offset.toNat) % 2^32
    rw [Nat.mod_eq_of_lt fits, Nat.mod_eq_of_lt offsetFits, Nat.add_assoc]
  unfold Memory.load
  rw [same]

set_option maxHeartbeats 800000 in
theorem loaded_supply_fetches_first_payment {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (accepted : checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (cursor : VM.State GuestLedger.State) (path : SupplyCursor.LoopPath) (base oldOutput : BitVec 32)
    (memory : MemoryState) (wire : BitVec 64)
    (first : GuestObjects.VectorEntry) (remaining : List GuestObjects.VectorEntry)
    (code : cursor.frame.code = path.body) (empty : cursor.frame.stack = [])
    (baseAt : cursor.frame.locals[1]? = some (.i32 base))
    (outputAt : cursor.frame.locals[2]? = some (.i32 oldOutput))
    (room : 3 ≤ limits.locals) (visible : cursor.inst.memory = some memory)
    (indexRead : Memory.load memory.bytes base 56 4 = .ok (0 : BitVec 32))
    (countRead : Memory.load memory.bytes base 60 4 = .ok (BitVec.ofNat 32 (1 + remaining.length)))
    (vectorRead : Memory.load memory.bytes base 48 8 = .ok wire)
    (vector : GuestObjects.vectorEntries cursor.host.objects wire = .ok (first :: remaining))
    (baseFits : base.toNat + 48 < 2^32) (countFits : 1 + remaining.length < 2^32) :
    FirstFetch artifact.core (LinkedLedger.contractFrameHost 28 artifact.core ctx nested)
      limits cursor path base wire first := by
  let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
  have entered := loaded_supply_enters_payment_iterator artifact accepted callback limits cursor path base oldOutput
    code empty baseAt outputAt room
  have count : (first :: remaining).length = 1 + remaining.length := by simp [Nat.add_comm]
  obtain ⟨before, throughGet, atGet, stack, locals, instanceFrame, callers, hostFrame, fetchResult⟩ :=
    loaded_payment_iterator_fetches_in_range artifact accepted ctx nested limits cursor base path.bodyTail
      memory wire 0 (first :: remaining) visible
      (by rw [cursor_field _ _ _ _ baseFits (by decide)]; exact indexRead)
      (by rw [cursor_field _ _ _ _ baseFits (by decide), count]; exact countRead)
      (by rw [cursor_field _ _ _ _ baseFits (by decide)]; exact vectorRead)
      vector (by rw [count]; exact countFits) (by simp)
  exact ⟨before, entered.trans throughGet, atGet, stack, locals, instanceFrame, callers, hostFrame, fetchResult⟩

end LendingSupply.SupplyPaymentIterator

#audit_soroban_theorem LendingSupply.SupplyPaymentIterator.loaded_supply_enters_payment_iterator

#audit_soroban_theorem LendingSupply.SupplyPaymentIterator.loaded_payment_iterator_fetches_in_range

#audit_soroban_theorem LendingSupply.SupplyPaymentIterator.loaded_supply_fetches_first_payment
