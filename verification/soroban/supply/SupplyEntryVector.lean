import SupplyActionMap

namespace LendingSupply.SupplyEntryVector

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word
private abbrev Table := GuestObjects.Table
private abbrev frame := @ReceiptSubtraction.frame

/-- The outer contract record has one field containing the supply action. -/
def supplyEntryValue (action : RuntimeVal) : RuntimeVal :=
  .map [(.symbol "action".toUTF8, action)]

private def entryFields (action : RuntimeVal) (actionWire : Word) : GuestMap.Entries :=
  [(⟨.symbol "action".toUTF8, none⟩, ⟨action, some actionWire⟩)]

private theorem entry_from_memory (table : Table) (memory : MemoryState)
    (valuesAt : BitVec 32) (action : RuntimeVal) (actionWire : Word)
    (key : SymbolCodec.readSliceDescriptor memory 20228 0 = .ok "action".toUTF8)
    (loaded : GuestValueMemory.readWords (some memory) valuesAt.toNat 1 = .ok [actionWire])
    (decoded : GuestInt256.decode table actionWire = .ok action)
    (valid : SupplyActionMap.validReference table actionWire) :
    GuestMap.fromMemory table (some memory) 20228 valuesAt.toNat 1 false =
      .ok (entryFields action actionWire) := by
  let keyEntry : GuestObjects.VectorEntry := ⟨.symbol "action".toUTF8, none⟩
  have keyEntries : SymbolCodec.scanSlices (fun index => do
      let bytes ← SymbolCodec.readSliceDescriptor memory 20228 index
      let _ ← SymbolCodec.encode bytes
      return ⟨RuntimeVal.symbol bytes, none⟩) 0 1 = .ok [keyEntry] := by
    simp only [SymbolCodec.scanSlices, Bind.bind, Except.bind, key]
    rfl
  have valueEntry : GuestVector.readEntry table actionWire = .ok ⟨action, some actionWire⟩ := by
    simp [GuestVector.readEntry, decoded, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have singleton : GuestMap.fromKeysAndValues [keyEntry] [⟨action, some actionWire⟩] false =
      .ok (entryFields action actionWire) := rfl
  unfold GuestMap.fromMemory
  dsimp only
  rw [keyEntries]
  change (do
    let words ← GuestValueMemory.readWords (some memory) valuesAt.toNat 1
    for word in words do
      if (Value.rawTag word).isObject then
        let _ ← GuestObjects.lookup table word
        pure ()
    let values ← words.mapM (GuestVector.readEntry table)
    GuestMap.fromKeysAndValues [keyEntry] values false) = _
  rw [loaded]
  change (do
    for word in [actionWire] do
      if (Value.rawTag word).isObject then
        let _ ← GuestObjects.lookup table word
        pure ()
    let values ← [actionWire].mapM (GuestVector.readEntry table)
    GuestMap.fromKeysAndValues [keyEntry] values false) = _
  by_cases object : (Value.rawTag actionWire).isObject = true
  · obtain ⟨value, found⟩ := valid object
    simp only [List.forIn_cons, List.forIn_nil, object, ite_true, found, List.mapM_cons,
      List.mapM_nil, valueEntry, Bind.bind, Except.bind, Pure.pure, Except.pure, singleton]
  · simp only [List.forIn_cons, List.forIn_nil, ite_eq_right object, List.mapM_cons,
      List.mapM_nil, valueEntry, Bind.bind, Except.bind, Pure.pure, Except.pure, singleton]

private theorem decode_entry (table : Table) (action : RuntimeVal) (actionWire : Word)
    (room : table.size < 2^31) :
    GuestInt256.decode (table.push (.map (entryFields action actionWire)))
      (GuestObjects.reference table.size 76) = .ok (supplyEntryValue action) := by
  have found := GuestObjects.alloc_lookup table (.map (entryFields action actionWire)) room
  change GuestObjects.lookup (table.push (.map (entryFields action actionWire)))
    (GuestObjects.reference table.size 76) = .ok (.map (entryFields action actionWire)) at found
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (GuestObjects.readMap _ _).map RuntimeVal.map = _
  unfold GuestObjects.readMap GuestObjects.mapEntries
  rw [found]
  rfl

private def pushBackImport : Import := ⟨"v", "6", 1⟩
private def pushBackType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private theorem pushes_entry
    (table : Table) (memory : Option MemoryState) (previous : List GuestObjects.VectorEntry)
    (vectorWire entryWire : Word) (entry : RuntimeVal)
    (vector : GuestObjects.vectorEntries table vectorWire = .ok previous)
    (decoded : GuestInt256.decode table entryWire = .ok entry)
    (lengthRoom : previous.length + 1 < 2^32) (objectRoom : table.size < 2^31) :
    let next := previous ++ [⟨entry, some entryWire⟩]
    GuestVector.invoke pushBackImport #[.i64 vectorWire, .i64 entryWire] memory table =
      ⟨.ok (some (.i64 (GuestObjects.reference table.size 75))), memory, table.push (.vector next)⟩ := by
  dsimp only
  let next := previous ++ [({value := entry, source := some entryWire} : GuestObjects.VectorEntry)]
  have argument : GuestVector.readEntry table entryWire = .ok ⟨entry, some entryWire⟩ := by
    simp [GuestVector.readEntry, decoded, Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure]
  let result : Except Trap (Word × Table × Option MemoryState) := do
    let original ← GuestObjects.vectorEntries table vectorWire
    let inserted ← GuestVector.readEntry table entryWire
    let entries ← (VectorModel.pushBack original inserted).mapError GuestVector.errorTrap
    (GuestObjects.alloc table (.vector entries)).map fun (wire, objects) => (wire, objects, memory)
  change (match result with
    | .error error => (⟨.error error, memory, table⟩ : VM.HostReply Table)
    | .ok (wire, objects, memory) => ⟨.ok (some (.i64 wire)), memory, objects⟩) = _
  have alloc : GuestObjects.alloc table (.vector next) =
      .ok (GuestObjects.reference table.size 75, table.push (.vector next)) := by
    simp [GuestObjects.alloc, GuestObjects.Object.tag, objectRoom]
  have ok : result = .ok (GuestObjects.reference table.size 75, table.push (.vector next), memory) := by
    unfold result
    rw [vector]
    simp [argument, VectorModel.pushBack, lengthRoom, alloc, next, Except.mapError, Except.map,
      Bind.bind, Except.bind]
  rw [ok]

private theorem vector_after_map
    (table : Table) (index : Nat) (previous : List GuestObjects.VectorEntry) (entries : GuestMap.Entries)
    (found : table[index]? = some (.vector previous)) (room : table.size < 2^31) :
    GuestObjects.vectorEntries (table.push (.map entries)) (GuestObjects.reference index 75) = .ok previous := by
  have old := Array.getElem?_eq_some_iff.mp found
  have still := (Array.getElem?_push_lt (x := GuestObjects.Object.map entries) old.1).trans
    (congrArg some old.2)
  have lookup := GuestObjects.lookup_reference (table.push (.map entries)) index 75 (Nat.lt_trans old.1 room)
  unfold GuestObjects.vectorEntries
  rw [lookup, still]
  rfl

private theorem final_vector_decodes
    (table : Table) (entries : List GuestObjects.VectorEntry) (room : table.size < 2^31) :
    GuestInt256.decode (table.push (.vector entries)) (GuestObjects.reference table.size 75) =
      .ok (.vector (entries.map (·.value))) := by
  have found := GuestObjects.alloc_lookup table (.vector entries) room
  change GuestObjects.lookup (table.push (.vector entries)) (GuestObjects.reference table.size 75) =
    .ok (.vector entries) at found
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (GuestObjects.readVector _ _).map RuntimeVal.vector = _
  unfold GuestObjects.readVector GuestObjects.vectorEntries
  rw [found]
  rfl

private theorem vector_frame_reply
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (previous : List GuestObjects.VectorEntry)
    (vectorWire wrappedWire : Word) (wrapped : RuntimeVal)
    (exportedMemory : wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (vector : GuestObjects.vectorEntries state.objects vectorWire = .ok previous)
    (decoded : GuestInt256.decode state.objects wrappedWire = .ok wrapped)
    (lengthRoom : previous.length + 1 < 2^32) (objectRoom : state.objects.size < 2^31) :
    let next := previous ++ [⟨wrapped, some wrappedWire⟩]
    LinkedLedger.contractFrameHost protocol wasm ctx runChild pushBackImport
      #[.i64 vectorWire, .i64 wrappedWire] memory state =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 75))), memory,
        {state with objects := state.objects.push (.vector next)}⟩ := by
  dsimp only
  let args : Array SorobanLean.Wasm.Value := #[.i64 vectorWire, .i64 wrappedWire]
  have noAuth : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects pushBackImport args) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger protocol wasm ctx runChild pushBackImport args
    memory state exportedMemory rfl rfl (Or.inl (by decide)) rfl noAuth]
  have route : GuestLedger.route pushBackImport = some .vector := rfl
  simp only [GuestLedger.invoke, route]
  exact congrArg (fun reply : VM.HostReply Table =>
    (⟨reply.result, reply.memory, {state with objects := reply.state}⟩ :
      VM.HostReply GuestLedger.State))
    (pushes_entry state.objects memory previous vectorWire wrappedWire wrapped
      vector decoded lengthRoom objectRoom)

private def entryOperands : List Instr :=
  [.localGet 12, .const (.i32 20228), .const (.i32 1), .localGet 5, .const (.i32 328),
    .numeric (.bin .i32 .add), .const (.i32 1)]

def entrySite : List Instr := entryOperands ++ [.call 138, .call 9, .localSet 12]

private def nestedBodies : Nat → List Instr → List (List Instr)
  | 0, _ => []
  | depth + 1, body => body :: body.flatMap fun
    | .block _ code | .loop _ code => nestedBodies depth code
    | .ite _ first second => nestedBodies depth first ++ nestedBodies depth second
    | _ => []

def controllerSupplyEntryChecked (wasm : Module) : Bool :=
  decide (9 < wasm.imports.size ∧ wasm.imports[9]? = some pushBackImport ∧
      (VM.functionType wasm 9).toOption = some pushBackType) &&
    wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0) &&
    (wasm.functions[275 - wasm.imports.size]?).any (fun fn =>
      (nestedBodies 12 fn.body).any fun code =>
        (List.range code.length).any fun offset =>
          ReceiptSubtraction.checksPrefix entrySite (code.drop offset))

private theorem matched_entry_site {wasm : Module}
    (checked : controllerSupplyEntryChecked wasm = true) :
    ∃ fn body index rest, wasm.functions[275 - wasm.imports.size]? = some fn ∧
      body ∈ nestedBodies 12 fn.body ∧ body.drop index = entrySite ++ rest := by
  have site := (Bool.and_eq_true_iff.mp checked).2
  cases found : wasm.functions[275 - wasm.imports.size]? with
  | none => simp [found] at site
  | some fn =>
    simp only [found, Option.any_some] at site
    obtain ⟨body, within, checked⟩ := List.any_eq_true.mp site
    obtain ⟨index, _, matched⟩ := List.any_eq_true.mp checked
    obtain ⟨rest, shape⟩ := ReceiptSubtraction.checked_has_prefix matched
    exact ⟨fn, body, index, rest, rfl, within, shape⟩

private theorem entry_operands
    (wasm : Module) (frameHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (base : BitVec 32) (vectorWire : Word)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (vectorLocal : state.frame.locals[12]? = some (.i64 vectorWire))
    (baseLocal : state.frame.locals[5]? = some (.i32 base)) :
    VM.Advances (VM.step wasm frameHost limits)
      (frame state state.frame.locals (entryOperands ++ .call 138 :: rest) tail)
      (frame state state.frame.locals (.call 138 :: rest)
        (.i32 1 :: .i32 (base + 328) :: .i32 1 :: .i32 20228 :: .i64 vectorWire :: tail)) := by
  let continuation :=
    [.const (.i32 20228), .const (.i32 1), .localGet 5, .const (.i32 328),
      .numeric (.bin .i32 .add), .const (.i32 1), .call 138] ++ rest
  have carriesVector : VM.step wasm frameHost limits
      (frame state state.frame.locals (entryOperands ++ .call 138 :: rest) tail) =
      .next (frame state state.frame.locals continuation (.i64 vectorWire :: tail)) := by
    have step := VM.local_get_step wasm frameHost limits (frame state state.frame.locals [] tail)
      continuation 12
    simpa [ReceiptSubtraction.frame, continuation, entryOperands, vectorLocal] using step
  let next := [.const (.i32 328), .numeric (.bin .i32 .add), .const (.i32 1), .call 138] ++ rest
  let beforeBase := .i32 1 :: .i32 20228 :: .i64 vectorWire :: tail
  have suppliesBase : VM.step wasm frameHost limits
      (frame state state.frame.locals (.localGet 5 :: next) beforeBase) =
      .next (frame state state.frame.locals next (.i32 base :: beforeBase)) := by
    have step := VM.local_get_step wasm frameHost limits (frame state state.frame.locals [] beforeBase)
      next 5
    simpa [ReceiptSubtraction.frame, baseLocal] using step
  exact .next carriesVector (.next rfl (.next rfl (.next suppliesBase
    (.next rfl (.next rfl (.next rfl .refl))))))

/-- Run the verified entry wrapper from a caller already positioned at its
checked instruction sequence. This form composes with the preceding copy. -/
theorem loaded_wrap_and_append_supply_entry_in_frame {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerSupplyEntryChecked controller.core = true)
    (mapChecked : SupplyActionMap.controllerActionMapChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (base : BitVec 32)
    (action : RuntimeVal) (actionWire : Word) (vectorIndex : Nat) (previous : List GuestObjects.VectorEntry)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = entrySite ++ rest) (stack : state.frame.stack = tail)
    (vectorLocal : state.frame.locals[12]? = some (.i64 (GuestObjects.reference vectorIndex 75)))
    (baseLocal : state.frame.locals[5]? = some (.i32 base))
    (visible : state.inst.memory = some memory)
    (key : SymbolCodec.readSliceDescriptor memory 20228 0 = .ok "action".toUTF8)
    (loaded : GuestValueMemory.readWords (some memory) (base + 328).toNat 1 = .ok [actionWire])
    (decoded : GuestInt256.decode state.host.objects actionWire = .ok action)
    (valid : SupplyActionMap.validReference state.host.objects actionWire)
    (previousVector : state.host.objects[vectorIndex]? = some (.vector previous))
    (localRoom : 4 ≤ limits.locals) (objectRoom : state.host.objects.size + 1 < 2^31)
    (lengthRoom : previous.length + 1 < 2^32) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    ∃ wire objects,
      GuestInt256.decode objects wire =
        .ok (.vector (previous.map (·.value) ++ [supplyEntryValue action])) ∧
      VM.Advances (VM.step controller.core frameHost limits) state
        (frame {state with «host» := {state.host with objects}}
          (state.frame.locals.setIfInBounds 12 (.i64 wire)) rest tail) := by
  dsimp only
  let wasm := controller.core
  let frameHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
  let step := VM.step wasm frameHost limits
  let vectorWire := GuestObjects.reference vectorIndex 75
  let valuesAt := base + 328
  let entries := entryFields action actionWire
  let wrappedWire := GuestObjects.reference state.host.objects.size 76
  let wrappedObjects := state.host.objects.push (.map entries)
  let wrappedState : GuestLedger.State := {state.host with objects := wrappedObjects}
  let finalItems := previous ++ [({value := supplyEntryValue action, source := some wrappedWire} :
    GuestObjects.VectorEntry)]
  let wire := GuestObjects.reference wrappedObjects.size 75
  let objects := wrappedObjects.push (.vector finalItems)
  have startRoom : state.host.objects.size < 2^31 := by omega
  have wrappedRoom : wrappedObjects.size < 2^31 := by simpa [wrappedObjects] using objectRoom
  let afterWrap := .call 9 :: .localSet 12 :: rest
  let atMap := frame state state.frame.locals (.call 138 :: afterWrap)
    (.i32 1 :: .i32 valuesAt :: .i32 1 :: .i32 20228 :: .i64 vectorWire :: tail)
  have operands := entry_operands wasm frameHost limits state base vectorWire afterWrap tail vectorLocal baseLocal
  have reads := entry_from_memory state.host.objects memory valuesAt action actionWire key loaded decoded valid
  have wrap := SupplyActionMap.loaded_dense_map_call controller mapChecked ctx runChild limits atMap memory
    20228 valuesAt 1 entries afterWrap (.i64 vectorWire :: tail) rfl rfl visible reads localRoom startRoom
  let atAppend := frame {state with «host» := wrappedState} state.frame.locals afterWrap
    (.i64 wrappedWire :: .i64 vectorWire :: tail)
  have wrapped : VM.Advances step atMap atAppend := wrap
  have openParts := Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1
  obtain ⟨isImport, imported, signature⟩ := of_decide_eq_true openParts.1
  have pushType : VM.functionType wasm 9 = .ok pushBackType := by
    change VM.functionType controller.core 9 = .ok pushBackType
    cases h : VM.functionType controller.core 9 <;> simp_all [Except.toOption]
  let beforeSet := frame {state with «host» := {state.host with objects}} state.frame.locals
    (.localSet 12 :: rest) (.i64 wire :: tail)
  have append : step atAppend = .next beforeSet := by
    have vector := vector_after_map state.host.objects vectorIndex previous entries previousVector startRoom
    have entry := decode_entry state.host.objects action actionWire startRoom
    have reply : frameHost pushBackImport #[.i64 vectorWire, .i64 wrappedWire] state.inst.memory wrappedState =
        ⟨.ok (some (.i64 wire)), state.inst.memory, {state.host with objects}⟩ :=
      vector_frame_reply protocol wasm ctx runChild wrappedState state.inst.memory previous vectorWire
        wrappedWire (supplyEntryValue action) openParts.2 vector entry lengthRoom wrappedRoom
    have hostStep := VM.call_import_step wasm frameHost limits atAppend (.localSet 12 :: rest)
      9 pushBackType pushBackImport isImport imported pushType
    simpa [step, atAppend, afterWrap, beforeSet, ReceiptSubtraction.frame, pushBackType,
      SorobanLean.Wasm.Value.type, reply, wrappedState] using hostStep
  let finish := frame {state with «host» := {state.host with objects}}
    (state.frame.locals.setIfInBounds 12 (.i64 wire)) rest tail
  have saved : step beforeSet = .next finish := by
    have assign := VM.local_write_step wasm frameHost limits beforeSet rest 12 false
    simpa [step, beforeSet, finish, ReceiptSubtraction.frame, vectorLocal, SorobanLean.Wasm.Value.type]
      using assign
  have decodes : GuestInt256.decode objects wire =
      .ok (.vector (previous.map (·.value) ++ [supplyEntryValue action])) := by
    simpa [objects, wire, finalItems] using final_vector_decodes wrappedObjects finalItems wrappedRoom
  have start : frame state state.frame.locals (entrySite ++ rest) tail = state := by
    simp only [ReceiptSubtraction.frame, ← code, ← stack]
  have ran := operands.trans (wrapped.trans (.next append (.next saved .refl)))
  exact ⟨wire, objects, decodes, start ▸ ran⟩

/-- At the checked loop site, the Controller wraps the action map as a
SupplyEntry, appends it to the existing vector, and saves the resulting
vector handle. The preceding copy of the action word and the live descriptor
are premises. The trace changes the object table and the vector local. -/
theorem loaded_wrap_and_append_supply_entry {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerSupplyEntryChecked controller.core = true)
    (mapChecked : SupplyActionMap.controllerActionMapChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (base : BitVec 32)
    (action : RuntimeVal) (actionWire : Word) (vectorIndex : Nat) (previous : List GuestObjects.VectorEntry)
    (tail : List SorobanLean.Wasm.Value)
    (vectorLocal : state.frame.locals[12]? = some (.i64 (GuestObjects.reference vectorIndex 75)))
    (baseLocal : state.frame.locals[5]? = some (.i32 base))
    (visible : state.inst.memory = some memory)
    (key : SymbolCodec.readSliceDescriptor memory 20228 0 = .ok "action".toUTF8)
    (loaded : GuestValueMemory.readWords (some memory) (base + 328).toNat 1 = .ok [actionWire])
    (decoded : GuestInt256.decode state.host.objects actionWire = .ok action)
    (valid : SupplyActionMap.validReference state.host.objects actionWire)
    (previousVector : state.host.objects[vectorIndex]? = some (.vector previous))
    (localRoom : 4 ≤ limits.locals) (objectRoom : state.host.objects.size + 1 < 2^31)
    (lengthRoom : previous.length + 1 < 2^32) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    ∃ fn body index rest wire objects,
      controller.core.functions[275 - controller.core.imports.size]? = some fn ∧
      body ∈ nestedBodies 12 fn.body ∧ body.drop index = entrySite ++ rest ∧
      GuestInt256.decode objects wire =
        .ok (.vector (previous.map (·.value) ++ [supplyEntryValue action])) ∧
      VM.Advances (VM.step controller.core frameHost limits)
        (frame state state.frame.locals (body.drop index) tail)
        (frame {state with «host» := {state.host with objects}}
          (state.frame.locals.setIfInBounds 12 (.i64 wire)) rest tail) := by
  dsimp only
  obtain ⟨fn, body, index, rest, found, within, shape⟩ := matched_entry_site checked
  let atEntry := frame state state.frame.locals (body.drop index) tail
  obtain ⟨wire, objects, decoded, ran⟩ :=
    loaded_wrap_and_append_supply_entry_in_frame controller checked mapChecked ctx runChild limits
      atEntry memory base action actionWire vectorIndex previous rest tail shape rfl vectorLocal baseLocal
      visible key loaded decoded valid previousVector localRoom objectRoom lengthRoom
  exact ⟨fn, body, index, rest, wire, objects, found, within, shape, decoded, ran⟩

def controllerSupplyEntryKeyChecked (wasm : Module) : Bool :=
  (VM.instantiate wasm).toOption.any fun inst => inst.memory.any fun memory =>
    Memory.assembleLE (Memory.readBytes memory.bytes 20228 4) == 20220 &&
    Memory.assembleLE (Memory.readBytes memory.bytes 20232 4) == 6 &&
    (SymbolCodec.readSliceDescriptor memory 20228 0).toOption.any (· == "action".toUTF8)

end LendingSupply.SupplyEntryVector

#audit_soroban_theorem LendingSupply.SupplyEntryVector.loaded_wrap_and_append_supply_entry_in_frame
#audit_soroban_theorem LendingSupply.SupplyEntryVector.loaded_wrap_and_append_supply_entry
