import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import ReceiptSubtraction

namespace LendingSupply.SupplyActionMap

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word
private abbrev Table := GuestObjects.Table
private abbrev frame := @ReceiptSubtraction.frame

private def fieldName (name : String) : GuestObjects.VectorEntry :=
  ⟨.symbol name.toUTF8, none⟩

private def actionFields (receipt : BitVec 128) (asset position : RuntimeVal)
    (amountWire assetWire positionWire : Word) : GuestMap.Entries :=
  [(fieldName "amount", ⟨.int128 .signed receipt, some amountWire⟩),
   (fieldName "hub_asset", ⟨asset, some assetWire⟩),
   (fieldName "position", ⟨position, some positionWire⟩)]

/-- The action map layout consumed by PoolSupplyEntry. -/
def poolActionValue (receipt : BitVec 128) (asset position : RuntimeVal) : RuntimeVal :=
  .map [(.symbol "amount".toUTF8, .int128 .signed receipt),
    (.symbol "hub_asset".toUTF8, asset), (.symbol "position".toUTF8, position)]

/-- The compiler uses one fixed descriptor table for the three Pool action keys. -/
def actionKeys (memory : MemoryState) : Prop :=
  SymbolCodec.readSliceDescriptor memory 20300 0 = .ok "amount".toUTF8 ∧
  SymbolCodec.readSliceDescriptor memory 20300 1 = .ok "hub_asset".toUTF8 ∧
  SymbolCodec.readSliceDescriptor memory 20300 2 = .ok "position".toUTF8

/-- Linear-memory map construction validates referenced objects before decoding fields. -/
def validReference (table : Table) (wire : Word) : Prop :=
  (Value.rawTag wire).isObject = true → ∃ object, GuestObjects.lookup table wire = .ok object

/-- A fresh action map keeps all earlier guest object handles valid. -/
def actionMapAllocation (before after : Table) (wire : Word) : Prop :=
  wire = GuestObjects.reference before.size 76 ∧
    ∃ entries, after = before.push (.map entries)

private theorem from_action_memory
    (table : Table) (memory : MemoryState) (valuesAt : BitVec 32)
    (receipt : BitVec 128) (asset position : RuntimeVal) (amountWire assetWire positionWire : Word)
    (keys : actionKeys memory)
    (loaded : GuestValueMemory.readWords (some memory) valuesAt.toNat 3 = .ok [amountWire, assetWire, positionWire])
    (amount : GuestInt256.decode table amountWire = .ok (.int128 .signed receipt))
    (hub : GuestInt256.decode table assetWire = .ok asset)
    (pos : GuestInt256.decode table positionWire = .ok position)
    (amountRef : validReference table amountWire)
    (assetRef : validReference table assetWire)
    (positionRef : validReference table positionWire) :
    GuestMap.fromMemory table (some memory) 20300 valuesAt.toNat 3 false =
      .ok (actionFields receipt asset position amountWire assetWire positionWire) := by
  obtain ⟨key0, key1, key2⟩ := keys
  have keyEntries : SymbolCodec.scanSlices (fun index => do
      let bytes ← SymbolCodec.readSliceDescriptor memory 20300 index
      let _ ← SymbolCodec.encode bytes
      return ⟨RuntimeVal.symbol bytes, none⟩) 0 3 =
        .ok [fieldName "amount", fieldName "hub_asset", fieldName "position"] := by
    simp only [SymbolCodec.scanSlices, Bind.bind, Except.bind, key0, Nat.reduceAdd, key1, key2]
    rfl
  have readAmount : GuestVector.readEntry table amountWire = .ok ⟨.int128 .signed receipt, some amountWire⟩ := by
    simp [GuestVector.readEntry, amount, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have readAsset : GuestVector.readEntry table assetWire = .ok ⟨asset, some assetWire⟩ := by
    simp [GuestVector.readEntry, hub, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have readPosition : GuestVector.readEntry table positionWire = .ok ⟨position, some positionWire⟩ := by
    simp [GuestVector.readEntry, pos, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have sorted : GuestMap.fromKeysAndValues [fieldName "amount", fieldName "hub_asset", fieldName "position"]
      [⟨.int128 .signed receipt, some amountWire⟩, ⟨asset, some assetWire⟩, ⟨position, some positionWire⟩]
      false = .ok (actionFields receipt asset position amountWire assetWire positionWire) := by
    have increasing (a b : String)
        (order : compare a.toUTF8.data.toList b.toUTF8.data.toList = .lt) :
        GuestMap.compareKey (fieldName a) (fieldName b) = .ok .lt := by
      unfold GuestMap.compareKey fieldName
      rw [ValueOrder.compareValues_symbol, order]
    have first := increasing "amount" "hub_asset" rfl
    have second := increasing "hub_asset" "position" rfl
    simp [GuestMap.fromKeysAndValues, MapModel.fromSorted, MapModel.validateOrder,
      first, second, actionFields, Except.mapError, Except.map, Bind.bind, Except.bind, Pure.pure,
      Except.pure]
  have checked (wire : Word) (valid : validReference table wire) :
      (if (Value.rawTag wire).isObject then do
          let _ ← GuestObjects.lookup table wire
          pure (.yield PUnit.unit)
        else pure (.yield PUnit.unit) : Except Trap (ForInStep PUnit)) =
        .ok (.yield PUnit.unit) := by
    split
    next isObject =>
      obtain ⟨object, found⟩ := valid isObject
      rw [show (do
        let _ ← GuestObjects.lookup table wire
        pure (.yield PUnit.unit) : Except Trap (ForInStep PUnit)) =
          (GuestObjects.lookup table wire).bind (fun _ => .ok (.yield PUnit.unit)) from rfl]
      rw [found]
      rfl
    next => rfl
  unfold GuestMap.fromMemory
  dsimp only
  rw [keyEntries]
  change (do
    let words ← GuestValueMemory.readWords (some memory) valuesAt.toNat 3
    for word in words do
      if (Value.rawTag word).isObject then
        let _ ← GuestObjects.lookup table word
        pure ()
    let values ← words.mapM (GuestVector.readEntry table)
    GuestMap.fromKeysAndValues [fieldName "amount", fieldName "hub_asset", fieldName "position"] values false) = _
  rw [loaded]
  change (do
    for word in [amountWire, assetWire, positionWire] do
      if (Value.rawTag word).isObject then
        let _ ← GuestObjects.lookup table word
        pure ()
    let values ← [amountWire, assetWire, positionWire].mapM (GuestVector.readEntry table)
    GuestMap.fromKeysAndValues [fieldName "amount", fieldName "hub_asset", fieldName "position"] values false) = _
  simp only [List.forIn_cons, List.forIn_nil]
  rw [checked amountWire amountRef, checked assetWire assetRef, checked positionWire positionRef]
  simp only [List.mapM_cons, List.mapM_nil, readAmount, readAsset, readPosition,
    Bind.bind, Except.bind, Pure.pure, Except.pure, sorted]

private theorem map_wire_decodes (table : Table) (receipt : BitVec 128) (asset position : RuntimeVal)
    (amountWire assetWire positionWire : Word) (room : table.size < 2^31) :
    let entries := actionFields receipt asset position amountWire assetWire positionWire
    GuestInt256.decode (table.push (.map entries)) (GuestObjects.reference table.size 76) =
      .ok (poolActionValue receipt asset position) := by
  dsimp only
  let entries := actionFields receipt asset position amountWire assetWire positionWire
  have found := GuestObjects.alloc_lookup table (.map entries) room
  change GuestObjects.lookup (table.push (.map entries)) (GuestObjects.reference table.size 76) =
    .ok (.map entries) at found
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (GuestObjects.readMap (table.push (.map entries)) (GuestObjects.reference table.size 76)).map
    RuntimeVal.map = .ok (poolActionValue receipt asset position)
  unfold GuestObjects.readMap GuestObjects.mapEntries
  rw [found]
  rfl

private def mapImport : Import := ⟨"m", "9", 6⟩
private def helperType : FuncType := ⟨#[.i32, .i32, .i32, .i32], some .i64⟩
private def importType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private def packU32Local (index : Nat) : List Instr :=
  [.localGet index, .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or)]

private def packArguments : List Instr :=
  packU32Local 0 ++ packU32Local 2 ++ packU32Local 1

private def runMapImport : List Instr := packArguments ++ [.call 40]

private def countGuard : List Instr :=
  [.localGet 1, .localGet 3, .numeric (.rel .i32 .ne), .ite none [.unreachable] []]

private def mapBody : List Instr := countGuard ++ runMapImport

private def mapOperands : List Instr :=
  [.localGet 0, .const (.i32 20300), .const (.i32 3), .localGet 3, .const (.i32 3)]

private def checkedHelperBody : List Instr → Bool
  | .localGet 1 :: .localGet 3 :: .numeric (.rel .i32 .ne) :: .ite none [.unreachable] [] :: tail =>
    ReceiptSubtraction.checksPrefix runMapImport tail && decide (tail.length = runMapImport.length)
  | _ => false

private theorem exact_helper_body {code : List Instr}
    (checked : checkedHelperBody code = true) : code = mapBody := by
  unfold checkedHelperBody at checked
  split at checked
  · rename_i tail
    obtain ⟨matched, length⟩ := Bool.and_eq_true_iff.mp checked
    obtain ⟨rest, shape⟩ := ReceiptSubtraction.checked_has_prefix matched
    have len := of_decide_eq_true length
    rw [shape, List.length_append] at len
    have empty : rest = [] := List.length_eq_zero_iff.mp (by omega)
    simp [shape, empty, mapBody, countGuard]
  · contradiction

def controllerActionMapChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 138 ∧ (VM.functionType wasm 138).toOption = some helperType ∧
    40 < wasm.imports.size ∧ wasm.imports[40]? = some mapImport ∧
    (VM.functionType wasm 40).toOption = some importType) &&
    wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0) &&
    (wasm.functions[138 - wasm.imports.size]?).any (fun fn => fn.locals.isEmpty && checkedHelperBody fn.body)

private theorem checked_signatures {wasm : Module} (checked : controllerActionMapChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 138 ∧ VM.functionType wasm 138 = .ok helperType ∧
      wasm.functions[138 - wasm.imports.size]? = some fn ∧ fn.locals = #[] ∧ fn.body = mapBody ∧
      40 < wasm.imports.size ∧ wasm.imports[40]? = some mapImport ∧ VM.functionType wasm 40 = .ok importType := by
  obtain ⟨left, inspected⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨shape, _⟩ := Bool.and_eq_true_iff.mp left
  obtain ⟨defined, type, imported, found, importSig⟩ := of_decide_eq_true shape
  have functionType : VM.functionType wasm 138 = .ok helperType := by
    cases h : VM.functionType wasm 138 <;> simp_all [Except.toOption]
  have hostType : VM.functionType wasm 40 = .ok importType := by
    cases h : VM.functionType wasm 40 <;> simp_all [Except.toOption]
  cases h : wasm.functions[138 - wasm.imports.size]? with
  | none => simp [h] at inspected
  | some fn =>
    have good : fn.locals.isEmpty = true ∧ checkedHelperBody fn.body = true := by
      simpa [h, Bool.and_eq_true] using inspected
    exact ⟨fn, defined, functionType, rfl, Array.isEmpty_iff.mp good.1, exact_helper_body good.2,
      imported, found, hostType⟩

private theorem packed_u32 (bits : BitVec 32) :
    (bits.setWidth 64 <<< 32) ||| 4 = Value.fromU32 bits := by
  simp [Value.fromU32, Value.packFields_shift_or, Value.Tag.u32Val]

private theorem map_frame_reply
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : MemoryState) (keysAt valuesAt count : BitVec 32)
    (entries : GuestMap.Entries)
    (exportedMemory : wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (read : GuestMap.fromMemory state.objects (some memory) keysAt.toNat valuesAt.toNat count.toNat false = .ok entries)
    (capacity : state.objects.size < 2^31) :
    LinkedLedger.contractFrameHost protocol wasm ctx runChild mapImport
      #[.i64 (Value.fromU32 keysAt), .i64 (Value.fromU32 valuesAt), .i64 (Value.fromU32 count)]
      (some memory) state =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 76))), some memory,
        {state with objects := state.objects.push (.map entries)}⟩ := by
  let args : Array SorobanLean.Wasm.Value :=
    #[.i64 (Value.fromU32 keysAt), .i64 (Value.fromU32 valuesAt), .i64 (Value.fromU32 count)]
  have noAuth : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects mapImport args) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger protocol wasm ctx runChild mapImport args
    (some memory) state exportedMemory rfl rfl (Or.inl (by decide)) rfl noAuth]
  have route : GuestLedger.route mapImport = some .map := rfl
  have reply := GuestMap.new_from_memory_wire state.objects (some memory) false mapImport
    keysAt valuesAt count entries rfl read capacity
  simp only [GuestLedger.invoke, route]
  exact congrArg (fun reply : VM.HostReply Table =>
    (⟨reply.result, reply.memory, {state with objects := reply.state}⟩ :
      VM.HostReply GuestLedger.State)) reply

private theorem packed_map_args (wasm : Module) (frameHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (keysAt valuesAt count : BitVec 32) :
    let locals : Array SorobanLean.Wasm.Value := #[.i32 keysAt, .i32 count, .i32 valuesAt, .i32 count]
    VM.Advances (VM.step wasm frameHost limits)
      (frame state locals runMapImport)
      (frame state locals [.call 40]
        [.i64 (Value.fromU32 count), .i64 (Value.fromU32 valuesAt), .i64 (Value.fromU32 keysAt)]) := by
  dsimp only
  rw [← packed_u32 count, ← packed_u32 valuesAt, ← packed_u32 keysAt]
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
    (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
    (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))))))))))))))

private theorem passes_count_guard (wasm : Module) (frameHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (keysAt valuesAt count : BitVec 32) :
    let locals : Array SorobanLean.Wasm.Value := #[.i32 keysAt, .i32 count, .i32 valuesAt, .i32 count]
    VM.Advances (VM.step wasm frameHost limits)
      (frame state locals mapBody)
      (frame state locals runMapImport) := by
  dsimp only
  let locals : Array SorobanLean.Wasm.Value := #[.i32 keysAt, .i32 count, .i32 valuesAt, .i32 count]
  let label : VM.Label := ⟨.block, none, [], runMapImport⟩
  let inside := frame {state with frame := {state.frame with labels := label :: state.frame.labels}}
    locals []
  have close : VM.step wasm frameHost limits inside = .next (frame state locals runMapImport) := by
    have closed := VM.end_label_step wasm frameHost limits inside label state.frame.labels rfl
    simpa [inside, label, ReceiptSubtraction.frame] using closed
  let rest := [.ite none [.unreachable] []] ++ runMapImport
  have compared : Integer.evalRel .ne count count = 0 := by simp [Integer.evalRel]
  have evaluated : Operands.evalNumeric (.rel .i32 .ne) [.i32 count, .i32 count] = .ok [.i32 0] := by
    change Except.ok [SorobanLean.Wasm.Value.i32 (Integer.evalRel .ne count count)] = _
    rw [compared]
  have step := VM.numeric_step wasm frameHost limits (frame state locals [])
    (.rel .i32 .ne) [.i32 count, .i32 count] [.i32 0] rest evaluated
  exact .next rfl (.next rfl (.next step (.next rfl (.next close .refl))))

/-- Execute the released Controller's dense map helper when the equal counts,
descriptor table and guest words have already been established. The result
is a fresh map object and the parent frame receives its exact handle. -/
theorem loaded_dense_map_call {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerActionMapChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (keysAt valuesAt count : BitVec 32)
    (entries : GuestMap.Entries) (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call 138 :: rest)
    (stack : state.frame.stack = .i32 count :: .i32 valuesAt :: .i32 count :: .i32 keysAt :: tail)
    (visible : state.inst.memory = some memory)
    (mapRead : GuestMap.fromMemory state.host.objects (some memory) keysAt.toNat valuesAt.toNat
      count.toNat false = .ok entries)
    (localRoom : 4 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    let wire := GuestObjects.reference state.host.objects.size 76
    let objects := state.host.objects.push (.map entries)
    VM.Advances (VM.step controller.core frameHost limits) state
      (frame {state with «host» := {state.host with objects}}
        state.frame.locals rest (.i64 wire :: tail)) := by
  dsimp only
  let wasm := controller.core
  let frameHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
  let step := VM.step wasm frameHost limits
  let before := frame state state.frame.locals (.call 138 :: rest)
    (.i32 count :: .i32 valuesAt :: .i32 count :: .i32 keysAt :: tail)
  let caller := {before.frame with code := rest, stack := tail}
  let locals : Array SorobanLean.Wasm.Value := #[.i32 keysAt, .i32 count, .i32 valuesAt, .i32 count]
  let entered : VM.State GuestLedger.State := {before with
    frame := {result := some .i64, locals, code := mapBody}
    callers := caller :: before.callers}
  obtain ⟨fn, defined, type, function, noLocals, body, imported, importedAt, signature⟩ :=
    checked_signatures checked
  have enter : step before = .next entered := by
    have call := VM.call_defined_step wasm frameHost limits before rest 138 helperType fn defined function type
    have enough : ¬ 4 > limits.locals := Nat.not_lt.mpr localRoom
    simpa [step, entered, before, caller, locals, helperType, ReceiptSubtraction.frame, noLocals, body,
      SorobanLean.Wasm.Value.type, enough] using call
  let atImport := frame entered locals [.call 40]
    [.i64 (Value.fromU32 count), .i64 (Value.fromU32 valuesAt), .i64 (Value.fromU32 keysAt)]
  let wire := GuestObjects.reference state.host.objects.size 76
  let objects := state.host.objects.push (.map entries)
  let done := frame {entered with «host» := {state.host with objects}} locals [] [.i64 wire]
  have invoke : step atImport = .next done := by
    have exported := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
    have reply : frameHost mapImport
        #[.i64 (Value.fromU32 keysAt), .i64 (Value.fromU32 valuesAt), .i64 (Value.fromU32 count)]
        (some memory) state.host =
          ⟨.ok (some (.i64 wire)), some memory, {state.host with objects}⟩ :=
      map_frame_reply protocol wasm ctx runChild state.host memory keysAt valuesAt count entries exported mapRead objectRoom
    have called := VM.call_import_step wasm frameHost limits atImport [] 40 importType mapImport
      imported importedAt signature
    have unchanged : {state.inst with memory := some memory} = state.inst := by
      rw [← visible]
    simpa [step, atImport, ReceiptSubtraction.frame, done, entered, before, locals, importType,
      SorobanLean.Wasm.Value.type, wire, objects, visible, reply, unchanged] using called
  let finished := frame {state with «host» := {state.host with objects}} state.frame.locals rest
    (.i64 wire :: tail)
  have leave : step done = .next finished := by
    have returned := VM.end_function_step wasm frameHost limits done rfl
    simpa [step, done, finished, entered, before, caller, ReceiptSubtraction.frame, SorobanLean.Wasm.Value.type]
      using returned
  have current : before = state := by
    simp only [before, ReceiptSubtraction.frame, ← code, ← stack]
  have run := (passes_count_guard wasm frameHost limits entered keysAt valuesAt count).trans
    ((packed_map_args wasm frameHost limits entered keysAt valuesAt count).trans (.next invoke (.next leave .refl)))
  exact current ▸ .next enter run

/-- Starting at the Controller's call to helper 138 with the action descriptors
and three field words, run the released instructions and the linked m/9 import.
The returned map contains the exact signed receipt and the supplied hub-asset
and position values. The caller establishes the already written fields and
live descriptors. -/
theorem loaded_action_map_call {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerActionMapChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (valuesAt : BitVec 32)
    (receipt : BitVec 128) (asset position : RuntimeVal) (amountWire assetWire positionWire : Word)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call 138 :: rest)
    (stack : state.frame.stack = .i32 3 :: .i32 valuesAt :: .i32 3 :: .i32 20300 :: tail)
    (visible : state.inst.memory = some memory) (keys : actionKeys memory)
    (loaded : GuestValueMemory.readWords (some memory) valuesAt.toNat 3 = .ok [amountWire, assetWire, positionWire])
    (amount : GuestInt256.decode state.host.objects amountWire = .ok (.int128 .signed receipt))
    (hub : GuestInt256.decode state.host.objects assetWire = .ok asset)
    (pos : GuestInt256.decode state.host.objects positionWire = .ok position)
    (amountRef : validReference state.host.objects amountWire)
    (assetRef : validReference state.host.objects assetWire)
    (positionRef : validReference state.host.objects positionWire)
    (localRoom : 4 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    ∃ wire objects, actionMapAllocation state.host.objects objects wire ∧
      GuestInt256.decode objects wire = .ok (poolActionValue receipt asset position) ∧
      VM.Advances (VM.step controller.core frameHost limits) state
        (frame {state with «host» := {state.host with objects}}
          state.frame.locals rest (.i64 wire :: tail)) := by
  dsimp only
  let entries := actionFields receipt asset position amountWire assetWire positionWire
  let objects := state.host.objects.push (.map entries)
  let wire := GuestObjects.reference state.host.objects.size 76
  have mapRead := from_action_memory state.host.objects memory valuesAt receipt asset position
    amountWire assetWire positionWire keys loaded amount hub pos amountRef assetRef positionRef
  have ran := loaded_dense_map_call controller checked ctx runChild limits state memory
    20300 valuesAt 3 entries rest tail code stack visible mapRead localRoom objectRoom
  exact ⟨wire, objects, ⟨rfl, entries, rfl⟩, map_wire_decodes _ _ _ _ _ _ _ objectRoom, ran⟩

/-- Instructions after the map helper returns in the serializer block. -/
def actionResultWrites : List Instr :=
  [.memory (.store .i64 8 3 8), .const (.i64 0), .localSet 4]

private def mapCallSite : List Instr :=
  mapOperands ++ .call 138 :: actionResultWrites

private def checkBlock : Instr → Bool
  | .block none code =>
    (List.range code.length).any fun index =>
      ReceiptSubtraction.checksPrefix mapCallSite (code.drop index) &&
        decide ((code.drop index).length = mapCallSite.length)
  | _ => false

def controllerActionMapSiteChecked (wasm : Module) : Bool :=
  (wasm.functions[277 - wasm.imports.size]?).any fun fn => fn.body.any checkBlock

private theorem matched_site {wasm : Module}
    (site : controllerActionMapSiteChecked wasm = true) :
    ∃ fn code index, wasm.functions[277 - wasm.imports.size]? = some fn ∧
      .block none code ∈ fn.body ∧ code.drop index = mapCallSite := by
  unfold controllerActionMapSiteChecked at site
  cases found : wasm.functions[277 - wasm.imports.size]? with
  | none => simp [found] at site
  | some fn =>
    have accepted : fn.body.any checkBlock = true := by simpa [found] using site
    obtain ⟨instr, within, blockChecked⟩ := List.any_eq_true.mp accepted
    unfold checkBlock at blockChecked
    split at blockChecked
    · rename_i code
      obtain ⟨index, _, accepted⟩ := List.any_eq_true.mp blockChecked
      obtain ⟨prefixOk, lengthOk⟩ := Bool.and_eq_true_iff.mp accepted
      obtain ⟨rest, shape⟩ := ReceiptSubtraction.checked_has_prefix prefixOk
      have length := of_decide_eq_true lengthOk
      have empty : rest = [] := by
        rw [shape, List.length_append] at length
        exact List.length_eq_zero_iff.mp (by omega)
      exact ⟨fn, code, index, rfl, within, by simpa [empty] using shape⟩
    · contradiction

private theorem puts_action_map_operands
    (wasm : Module) (frameHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (out valuesAt : BitVec 32) (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (outputLocal : state.frame.locals[0]? = some (.i32 out))
    (valuesLocal : state.frame.locals[3]? = some (.i32 valuesAt)) :
    VM.Advances (VM.step wasm frameHost limits)
      (frame state state.frame.locals (mapOperands ++ .call 138 :: rest) tail)
      (frame state state.frame.locals (.call 138 :: rest)
        (.i32 3 :: .i32 valuesAt :: .i32 3 :: .i32 20300 :: .i32 out :: tail)) := by
  let initial := frame state state.frame.locals [] tail
  let afterOutput :=
    [.const (.i32 20300), .const (.i32 3), .localGet 3, .const (.i32 3), .call 138] ++ rest
  have first : VM.step wasm frameHost limits
      (frame state state.frame.locals (mapOperands ++ .call 138 :: rest) tail) =
      .next (frame state state.frame.locals afterOutput (.i32 out :: tail)) := by
    have step := VM.local_get_step wasm frameHost limits initial afterOutput 0
    simpa [initial, afterOutput, mapOperands, ReceiptSubtraction.frame, outputLocal] using step
  let args := .i32 3 :: .i32 20300 :: .i32 out :: tail
  let afterValues := .const (.i32 3) :: .call 138 :: rest
  have values : VM.step wasm frameHost limits
      (frame state state.frame.locals (.localGet 3 :: afterValues) args) =
      .next (frame state state.frame.locals afterValues (.i32 valuesAt :: args)) := by
    have step := VM.local_get_step wasm frameHost limits
      (frame state state.frame.locals [] args) afterValues 3
    simpa [ReceiptSubtraction.frame, valuesLocal] using step
  exact .next first (.next rfl (.next rfl (.next values (.next rfl .refl))))

/-- Follow the released serializer's action-map call site through its operand
instructions, the Wasm helper and the linked Host. The final stack is ready
for the checked store in helper 277. The amount wire, the other fields and
the static key descriptors must already be available in memory. -/
theorem loaded_action_map_at_serializer {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerActionMapChecked controller.core = true)
    (siteChecked : controllerActionMapSiteChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (out valuesAt : BitVec 32)
    (receipt : BitVec 128) (asset position : RuntimeVal) (amountWire assetWire positionWire : Word)
    (tail : List SorobanLean.Wasm.Value)
    (outputLocal : state.frame.locals[0]? = some (.i32 out))
    (valuesLocal : state.frame.locals[3]? = some (.i32 valuesAt))
    (visible : state.inst.memory = some memory) (keys : actionKeys memory)
    (loaded : GuestValueMemory.readWords (some memory) valuesAt.toNat 3 = .ok [amountWire, assetWire, positionWire])
    (amount : GuestInt256.decode state.host.objects amountWire = .ok (.int128 .signed receipt))
    (hub : GuestInt256.decode state.host.objects assetWire = .ok asset)
    (pos : GuestInt256.decode state.host.objects positionWire = .ok position)
    (amountRef : validReference state.host.objects amountWire)
    (assetRef : validReference state.host.objects assetWire)
    (positionRef : validReference state.host.objects positionWire)
    (localRoom : 4 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    ∃ fn code index wire objects,
      controller.core.functions[277 - controller.core.imports.size]? = some fn ∧
      .block none code ∈ fn.body ∧ code.drop index = mapCallSite ∧
      actionMapAllocation state.host.objects objects wire ∧
      GuestInt256.decode objects wire = .ok (poolActionValue receipt asset position) ∧
      VM.Advances (VM.step controller.core frameHost limits)
        (frame state state.frame.locals (code.drop index) tail)
        (frame {state with «host» := {state.host with objects}} state.frame.locals
          actionResultWrites (.i64 wire :: .i32 out :: tail)) := by
  dsimp only
  let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
  obtain ⟨fn, code, index, found, contains, shape⟩ := matched_site siteChecked
  let continuation := actionResultWrites
  let atCall := frame state state.frame.locals (.call 138 :: continuation)
    (.i32 3 :: .i32 valuesAt :: .i32 3 :: .i32 20300 :: .i32 out :: tail)
  have operands := puts_action_map_operands controller.core frameHost limits state out valuesAt
    continuation tail outputLocal valuesLocal
  obtain ⟨wire, objects, allocated, decoded, returned⟩ :=
    loaded_action_map_call controller checked ctx runChild limits atCall memory valuesAt receipt
      asset position amountWire assetWire positionWire continuation (.i32 out :: tail) rfl rfl
      visible keys loaded amount hub pos amountRef assetRef positionRef localRoom objectRoom
  refine ⟨fn, code, index, wire, objects, found, contains, shape, allocated, decoded, ?_⟩
  rw [shape]
  exact operands.trans returned

def controllerActionMapKeysChecked (wasm : Module) : Bool :=
  (VM.instantiate wasm).toOption.any fun inst => inst.memory.any fun memory =>
    let hasKey := fun index (key : ByteArray) =>
      (SymbolCodec.readSliceDescriptor memory 20300 index).toOption.any (· == key)
    hasKey 0 "amount".toUTF8 && hasKey 1 "hub_asset".toUTF8 && hasKey 2 "position".toUTF8

end LendingSupply.SupplyActionMap

#audit_soroban_theorem LendingSupply.SupplyActionMap.loaded_dense_map_call
#audit_soroban_theorem LendingSupply.SupplyActionMap.loaded_action_map_call
#audit_soroban_theorem LendingSupply.SupplyActionMap.loaded_action_map_at_serializer
