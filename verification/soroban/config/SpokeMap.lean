import SpokeStorage
import SupplyActionMap
import SorobanLean.ProofAudit

namespace LendingConfig.SpokeMap

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix frame)
open LendingSupply.SupplyActionMap (controllerActionMapChecked loaded_dense_map_call validReference)
open SpokeStorage (SpokeConfig)

abbrev Word := GuestObjects.Word
private abbrev Table := GuestObjects.Table

private def keysAt : BitVec 32 := 20676

private def fieldNames : List String :=
  ["hf_for_max_bonus_wad", "is_deprecated", "liquidation_bonus_factor_bps", "liquidation_target_hf_wad"]

private def fieldName (name : String) : GuestObjects.VectorEntry := ⟨.symbol name.toUTF8, none⟩

def spokeKeys (memory : MemoryState) : Prop :=
  SymbolCodec.readSliceDescriptor memory keysAt.toNat 0 = .ok "hf_for_max_bonus_wad".toUTF8 ∧
  SymbolCodec.readSliceDescriptor memory keysAt.toNat 1 = .ok "is_deprecated".toUTF8 ∧
  SymbolCodec.readSliceDescriptor memory keysAt.toNat 2 = .ok "liquidation_bonus_factor_bps".toUTF8 ∧
  SymbolCodec.readSliceDescriptor memory keysAt.toNat 3 = .ok "liquidation_target_hf_wad".toUTF8

private def initialDescriptorsChecked (wasm : Module) : Bool :=
  match (VM.instantiate wasm).toOption.bind (·.memory) with
  | none => false
  | some memory =>
    (fieldNames.zipIdx).all fun (name, index) =>
      (SymbolCodec.readSliceDescriptor memory keysAt.toNat index).toOption == some name.toUTF8

structure FieldWords where
  threshold : Word
  deprecated : Word
  factor : Word
  target : Word

private def FieldWords.list (words : FieldWords) : List Word :=
  [words.threshold, words.deprecated, words.factor, words.target]

structure PreparedFields (table : Table) (memory : MemoryState) (valuesAt : BitVec 32)
    (config : SpokeConfig) where
  words : FieldWords
  loaded : GuestValueMemory.readWords (some memory) valuesAt.toNat 4 = .ok words.list
  threshold : GuestInt256.decode table words.threshold = .ok (.int128 .signed config.maxBonusThreshold)
  deprecated : GuestInt256.decode table words.deprecated = .ok (.bool config.deprecated)
  factor : GuestInt256.decode table words.factor = .ok (.u32 config.liquidationBonusFactor)
  target : GuestInt256.decode table words.target = .ok (.int128 .signed config.liquidationTarget)
  references : ∀ word, word ∈ words.list → validReference table word

private def fieldValues (config : SpokeConfig) (words : FieldWords) : List GuestObjects.VectorEntry :=
  [⟨.int128 .signed config.maxBonusThreshold, some words.threshold⟩,
   ⟨.bool config.deprecated, some words.deprecated⟩,
   ⟨.u32 config.liquidationBonusFactor, some words.factor⟩,
   ⟨.int128 .signed config.liquidationTarget, some words.target⟩]

private def fields (config : SpokeConfig) (words : FieldWords) : GuestMap.Entries :=
  (fieldNames.map fieldName).zip (fieldValues config words)

private theorem checked_reference (table : Table) (wire : Word) (valid : validReference table wire) :
    (if (Value.rawTag wire).isObject then do
        let _ ← GuestObjects.lookup table wire
        pure (.yield PUnit.unit)
      else pure (.yield PUnit.unit) : Except Trap (ForInStep PUnit)) = .ok (.yield PUnit.unit) := by
  split
  next objectTag =>
    obtain ⟨object, found⟩ := valid objectTag
    change (GuestObjects.lookup table wire).bind (fun _ => .ok (ForInStep.yield PUnit.unit)) = _
    rw [found]
    rfl
  next => rfl

private theorem fields_from_memory (table : Table) (memory : MemoryState) (valuesAt : BitVec 32)
    (config : SpokeConfig) (keys : spokeKeys memory)
    (prepared : PreparedFields table memory valuesAt config) :
    GuestMap.fromMemory table (some memory) keysAt.toNat valuesAt.toNat 4 false =
      .ok (fields config prepared.words) := by
  obtain ⟨key0, key1, key2, key3⟩ := keys
  have keyEntries : SymbolCodec.scanSlices (fun index => do
      let bytes ← SymbolCodec.readSliceDescriptor memory keysAt.toNat index
      let _ ← SymbolCodec.encode bytes
      return ⟨RuntimeVal.symbol bytes, none⟩) 0 4 = .ok (fieldNames.map fieldName) := by
    simp only [SymbolCodec.scanSlices, Bind.bind, Except.bind, key0, Nat.reduceAdd, key1, key2, key3]
    rfl
  let words := prepared.words
  have entry (wire : Word) (value : RuntimeVal) (decoded : GuestInt256.decode table wire = .ok value) :
      GuestVector.readEntry table wire = .ok ⟨value, some wire⟩ := by
    simp [GuestVector.readEntry, decoded, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have first := entry words.threshold (.int128 .signed config.maxBonusThreshold) prepared.threshold
  have second := entry words.deprecated (.bool config.deprecated) prepared.deprecated
  have third := entry words.factor (.u32 config.liquidationBonusFactor) prepared.factor
  have fourth := entry words.target (.int128 .signed config.liquidationTarget) prepared.target
  have sorted : GuestMap.fromKeysAndValues (fieldNames.map fieldName)
      (fieldValues config words) false = .ok (fields config words) := by
    have increasing (a b : String) (order : compare a.toUTF8.data.toList b.toUTF8.data.toList = .lt) :
        GuestMap.compareKey (fieldName a) (fieldName b) = .ok .lt := by
      unfold GuestMap.compareKey fieldName
      rw [ValueOrder.compareValues_symbol, order]
    simp [GuestMap.fromKeysAndValues, MapModel.fromSorted, MapModel.validateOrder, fields, fieldNames,
      fieldValues, increasing "hf_for_max_bonus_wad" "is_deprecated" rfl,
      increasing "is_deprecated" "liquidation_bonus_factor_bps" rfl,
      increasing "liquidation_bonus_factor_bps" "liquidation_target_hf_wad" rfl,
      Except.mapError, Except.map, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have refs (word : Word) (member : word ∈ words.list) :=
    checked_reference table word (prepared.references word member)
  unfold GuestMap.fromMemory
  dsimp only
  rw [keyEntries]
  change (do
    let words ← GuestValueMemory.readWords (some memory) valuesAt.toNat 4
    for word in words do
      if (Value.rawTag word).isObject then
        let _ ← GuestObjects.lookup table word
        pure ()
    let values ← words.mapM (GuestVector.readEntry table)
    GuestMap.fromKeysAndValues (fieldNames.map fieldName) values false) = _
  rw [prepared.loaded]
  change (do
    for word in words.list do
      if (Value.rawTag word).isObject then
        let _ ← GuestObjects.lookup table word
        pure ()
    let values ← words.list.mapM (GuestVector.readEntry table)
    GuestMap.fromKeysAndValues (fieldNames.map fieldName) values false) = _
  simp only [FieldWords.list, List.forIn_cons, List.forIn_nil]
  rw [refs words.threshold (by simp [FieldWords.list]), refs words.deprecated (by simp [FieldWords.list]),
    refs words.factor (by simp [FieldWords.list]), refs words.target (by simp [FieldWords.list])]
  simp only [List.mapM_cons, List.mapM_nil, first, second, third, fourth, Bind.bind, Except.bind,
    Pure.pure, Except.pure]
  exact sorted

private theorem map_decodes (table : Table) (config : SpokeConfig) (words : FieldWords)
    (room : table.size < 2^31) :
    GuestInt256.decode (table.push (.map (fields config words))) (GuestObjects.reference table.size 76) =
      .ok config.encode := by
  have found := GuestObjects.alloc_lookup table (.map (fields config words)) room
  change GuestObjects.lookup (table.push (.map (fields config words))) (GuestObjects.reference table.size 76) =
    .ok (.map (fields config words)) at found
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (GuestObjects.readMap (table.push (.map (fields config words)))
    (GuestObjects.reference table.size 76)).map RuntimeVal.map = .ok config.encode
  unfold GuestObjects.readMap GuestObjects.mapEntries
  rw [found]
  rfl

private def bodyTail (wasm : Module) : Option (List Instr) := do
  guard (wasm.imports.size ≤ 251)
  let encoder ← wasm.functions[251 - wasm.imports.size]?
  let .block none _ :: rest := encoder.body.drop 14 | none
  return rest

private def preparedStores : List Instr :=
  [.localGet 1, .localGet 1, .memory (.load .i64 8 false 3 40), .memory (.store .i64 8 3 24),
    .localGet 1, .localGet 5, .memory (.store .i64 8 3 8),
    .localGet 1, .localGet 3, .memory (.store .i64 8 3 0),
    .localGet 1, .localGet 4, .const (.i64 32), .numeric (.bin .i64 .shl), .const (.i64 4),
    .numeric (.bin .i64 .or), .memory (.store .i64 8 3 16)]

private def mapOperands : List Instr :=
  [.const (.i32 keysAt), .const (.i32 4), .localGet 1, .const (.i32 4)]
private def restore : List Instr :=
  [.localGet 1, .const (.i32 48), .numeric (.bin .i32 .add), .globalSet 0]

private def serializerTail : List Instr := preparedStores ++ mapOperands ++ .call 138 :: restore

def checked (wasm : Module) : Bool :=
  controllerActionMapChecked wasm && initialDescriptorsChecked wasm &&
    (wasm.globals[0]?).any (fun decl => decl.mutable && decl.init.type == .i32) &&
    (bodyTail wasm).any (fun body => checksPrefix serializerTail body && body.length == serializerTail.length)

/-- The descriptor checker establishes the four names in fresh instance memory.
    A later caller supplies the same reads for its live memory. -/
theorem checked_initial_spoke_keys (wasm : Module) (shape : checked wasm = true)
    (inst : VM.Instance) (memory : MemoryState)
    (initialized : VM.instantiate wasm = .ok inst) (visible : inst.memory = some memory) :
    spokeKeys memory := by
  obtain ⟨prefixChecks, _⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨mapChecks, _⟩ := Bool.and_eq_true_iff.mp prefixChecks
  obtain ⟨_, keysChecked⟩ := Bool.and_eq_true_iff.mp mapChecks
  have checkWord (result : Except Trap ByteArray) (name : ByteArray)
      (check : result.toOption = some name) : result = .ok name := by
    cases result <;> simp_all [Except.toOption]
  simp only [initialDescriptorsChecked, initialized, Except.toOption, Option.bind_some, visible]
    at keysChecked
  simp only [fieldNames, List.zipIdx_cons, List.zipIdx_nil, Nat.reduceAdd, List.all_cons,
    List.all_nil, Bool.and_true, Bool.and_eq_true, beq_iff_eq] at keysChecked
  exact ⟨checkWord _ _ keysChecked.1, checkWord _ _ keysChecked.2.1,
    checkWord _ _ keysChecked.2.2.1, checkWord _ _ keysChecked.2.2.2⟩

private theorem checked_body {wasm : Module}
    (shape : (bodyTail wasm).any (fun body => checksPrefix serializerTail body &&
      body.length == serializerTail.length) = true) : bodyTail wasm = some serializerTail := by
  cases found : bodyTail wasm with
  | none => simp [found] at shape
  | some body =>
    have accepted : checksPrefix serializerTail body = true ∧ body.length = serializerTail.length := by
      simpa only [found, Option.any, Bool.and_eq_true, beq_iff_eq] using shape
    obtain ⟨rest, formed⟩ := checked_has_prefix accepted.1
    have empty : rest = [] := by
      have length := accepted.2
      rw [formed, List.length_append] at length
      exact List.length_eq_zero_iff.mp (by omega)
    simp [formed, empty]

/-- After f251 writes its four typed words, the checked serializer suffix
    invokes the real dense-map helper, restores the scratch global and
    returns the newly allocated SpokeConfig map to its caller. -/
theorem loaded_spoke_map_return {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (valuesAt : BitVec 32)
    (config : SpokeConfig) (caller : VM.Frame) (callers : List VM.Frame)
    (stackFrame : state.callers = caller :: callers)
    (result : state.frame.result = some .i64) (noBlocks : state.frame.labels = [])
    (scratchLocal : state.frame.locals[1]? = some (.i32 valuesAt))
    (visible : state.inst.memory = some memory) (keys : spokeKeys memory)
    (prepared : PreparedFields state.host.objects memory valuesAt config)
    (localRoom : 4 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31) :
    let dispatch := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    let wire := GuestObjects.reference state.host.objects.size 76
    ∃ objects, bodyTail controller.core = some serializerTail ∧
      GuestInt256.decode objects wire = .ok config.encode ∧
      VM.Advances (VM.step controller.core dispatch limits)
        (frame state state.frame.locals (mapOperands ++ .call 138 :: restore))
        {state with
          inst := {state.inst with globals := state.inst.globals.setIfInBounds 0 (.i32 (valuesAt + 48))}
          «host» := {state.host with objects}
          frame := {caller with stack := .i64 wire :: caller.stack}
          callers} := by
  dsimp only
  obtain ⟨prefixChecks, codeChecked⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨mapChecks, globalChecked⟩ := Bool.and_eq_true_iff.mp prefixChecks
  obtain ⟨mapChecked, _⟩ := Bool.and_eq_true_iff.mp mapChecks
  have shape := checked_body codeChecked
  let dispatch := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
  let step := VM.step controller.core dispatch limits
  let wire := GuestObjects.reference state.host.objects.size 76
  let entries := fields config prepared.words
  let objects := state.host.objects.push (.map entries)
  let atMap := frame state state.frame.locals (.call 138 :: restore)
    [.i32 4, .i32 valuesAt, .i32 4, .i32 keysAt]
  let afterMap := {state with «host» := {state.host with objects}}
  have pushes : VM.Advances step
      (frame state state.frame.locals (mapOperands ++ .call 138 :: restore)) atMap := by
    have pointer := VM.local_get_step controller.core dispatch limits
      (frame state state.frame.locals [] [.i32 4, .i32 keysAt]) (.const (.i32 4) :: .call 138 :: restore) 1
    have getLocal : step
        (frame state state.frame.locals (.localGet 1 :: .const (.i32 4) :: .call 138 :: restore)
          [.i32 4, .i32 keysAt]) =
        .next (frame state state.frame.locals (.const (.i32 4) :: .call 138 :: restore)
          [.i32 valuesAt, .i32 4, .i32 keysAt]) := by
      simpa [step, frame, scratchLocal] using pointer
    exact .next rfl (.next rfl (.next getLocal (.next rfl .refl)))
  have mapRead := fields_from_memory state.host.objects memory valuesAt config keys prepared
  have constructed : VM.Advances step atMap (frame afterMap state.frame.locals restore [.i64 wire]) :=
    loaded_dense_map_call controller mapChecked ctx runChild limits atMap memory keysAt valuesAt 4 entries
      restore [] rfl rfl visible mapRead localRoom objectRoom
  have localBase : step (frame afterMap state.frame.locals restore [.i64 wire]) =
      .next (frame afterMap state.frame.locals (restore.drop 1) [.i32 valuesAt, .i64 wire]) := by
    have getBase := VM.local_get_step controller.core dispatch limits
      (frame afterMap state.frame.locals [] [.i64 wire]) (restore.drop 1) 1
    simpa [step, frame, restore, scratchLocal] using getBase
  let restored := {afterMap with inst :=
    {state.inst with globals := state.inst.globals.setIfInBounds 0 (.i32 (valuesAt + 48))}}
  let done := frame restored state.frame.locals [] [.i64 wire]
  have restoredGlobal : step
      (frame afterMap state.frame.locals [.globalSet 0] [.i32 (valuesAt + 48), .i64 wire]) = .next done := by
    have setGlobal := VM.global_set_step controller.core dispatch limits
      (frame afterMap state.frame.locals [] [.i32 (valuesAt + 48), .i64 wire]) [] 0
    cases decl : controller.core.globals[0]? with
    | none => simp [decl] at globalChecked
    | some global =>
      have accepted : global.mutable = true ∧ global.init.type = .i32 := by
        simpa only [decl, Option.any, Bool.and_eq_true, beq_iff_eq] using globalChecked
      have matchedType : global.init.type = (SorobanLean.Wasm.Value.i32 (valuesAt + 48)).type :=
        accepted.2
      simpa [step, frame, done, restored, afterMap, decl, accepted.1, matchedType] using setGlobal
  have exit : step done = .next {restored with
      frame := {caller with stack := .i64 wire :: caller.stack}, callers} := by
    have finished := VM.end_function_step controller.core dispatch limits done noBlocks
    simpa [step, frame, done, restored, afterMap, result, stackFrame, SorobanLean.Wasm.Value.type] using finished
  exact ⟨objects, shape, map_decodes _ _ _ objectRoom, pushes.trans (constructed.trans
    (.next localBase (.next rfl (.next rfl (.next restoredGlobal (.next exit .refl))))))⟩

def checkArtifact (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless checked artifact.core do
    throw (IO.userError "Controller SpokeConfig encoder or descriptor table differs")
  IO.println "Controller f251 SpokeConfig map construction and return match."

end LendingConfig.SpokeMap

#audit_soroban_theorem LendingConfig.SpokeMap.checked_initial_spoke_keys
#audit_soroban_theorem LendingConfig.SpokeMap.loaded_spoke_map_return
