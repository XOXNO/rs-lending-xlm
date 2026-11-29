import ReceiptSubtraction
import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingVerification.PoolU64Result

open SorobanLean.Wasm
open SorobanLean.Host

private def maxInline : BitVec 64 := 72057594037927935

private def inlineCode : List Instr :=
  [.localGet 1, .const (.i64 8), .numeric (.bin .i64 .shl), .const (.i64 6), .numeric (.bin .i64 .or)]

private def boxedCode : List Instr := [.localGet 1, .call 23]

private def resultWrites : List Instr :=
  [.localSet 1, .localGet 0, .const (.i64 0), .memory (.store .i64 8 3 0),
    .localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]

private def choiceCondition : List Instr :=
  [.localGet 1, .const (.i64 maxInline), .numeric (.rel .i64 .leU)]

private def chooseCode : List Instr :=
  choiceCondition ++ [.ite (some .i64) inlineCode boxedCode]

private def encoderBody (pool : Module) : Option (List Instr) := do
  guard (pool.imports.size ≤ 86)
  let function ← pool.functions[86 - pool.imports.size]?
  return function.body

private def checkExact (expected actual : List Instr) : Bool :=
  LendingSupply.ReceiptSubtraction.checksPrefix expected actual && actual.length == expected.length

private theorem exact_code {expected actual : List Instr} (shape : checkExact expected actual = true) :
    actual = expected := by
  obtain ⟨shape, length⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨rest, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix shape
  have length := beq_iff_eq.mp length
  have empty : rest.length = 0 := by simp only [List.length_append] at length; omega
  obtain rfl := List.length_eq_zero_iff.mp empty
  simp

private def bodyChecked (body : List Instr) : Bool :=
  checkExact choiceCondition (body.take 3) &&
    match body.drop 3 with
    | .ite (some .i64) yes no :: rest =>
      checkExact inlineCode yes && checkExact boxedCode no && checkExact resultWrites rest
    | _ => false

def checked (pool : Module) : Bool :=
  (encoderBody pool).any bodyChecked

private theorem checked_body {pool : Module} (shape : checked pool = true) :
    encoderBody pool = some (chooseCode ++ resultWrites) := by
  cases result : encoderBody pool with
  | none => simp [checked, result] at shape
  | some code =>
    have shape : bodyChecked code = true := by simpa [checked, result] using shape
    unfold bodyChecked at shape
    obtain ⟨condition, rest⟩ := Bool.and_eq_true_iff.mp shape
    split at rest
    · rename_i yes no suffix tail
      obtain ⟨arms, suffixShape⟩ := Bool.and_eq_true_iff.mp rest
      obtain ⟨small, large⟩ := Bool.and_eq_true_iff.mp arms
      have both := (List.take_append_drop 3 code).symm
      rw [exact_code condition, tail, exact_code small, exact_code large, exact_code suffixShape] at both
      simpa [chooseCode] using both
    · contradiction

private def atWord (state : VM.State σ) (output : BitVec 32) (elapsed : BitVec 64)
    (code : List Instr) (stack : List Value) : VM.State σ :=
  { state with frame := { state.frame with code, stack, locals := #[.i32 output, .i64 elapsed] } }

private def inlineLabel : VM.Label := ⟨.block, some .i64, [], resultWrites⟩

private def inBranch (state : VM.State σ) (output : BitVec 32) (elapsed : BitVec 64)
    (code : List Instr) (stack : List Value) : VM.State σ :=
  atWord { state with frame := { state.frame with labels := inlineLabel :: state.frame.labels } }
    output elapsed code stack

private theorem inlineWire (table : GuestObjects.Table) (elapsed : BitVec 64)
    (fits : elapsed.toNat < 2^56) :
    GuestInt256.decode table ((elapsed <<< 8) ||| 6) = .ok (.u64 elapsed) := by
  have same : (elapsed.setWidth 56).setWidth 64 = elapsed := by
    apply BitVec.eq_of_toNat_eq
    simp only [BitVec.toNat_setWidth, Nat.mod_eq_of_lt fits,
      Nat.mod_eq_of_lt elapsed.isLt]
  have wire : ((elapsed <<< 8) ||| 6) =
      SorobanLean.Host.Value.pack (elapsed.setWidth 56) 6 := by
    rw [SorobanLean.Host.Value.pack_shift_or, same]
    rfl
  rw [wire]
  simp [GuestInt256.decode, GuestInt256.extendSmall, ScalarCodec.extendSmall, same]

/-- The encoder's small-number arm computes the exact U64 guest value before
    its two-word result write. This arm leaves the VM instance and Host unchanged. -/
theorem loaded_pool_encoder_inline_u64 {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (output : BitVec 32) (elapsed : BitVec 64) (fits : elapsed.toNat < 2^56) :
    let word := (elapsed <<< 8) ||| 6
    encoderBody pool.core = some (chooseCode ++ resultWrites) ∧
    GuestInt256.decode state.host.objects word = .ok (.u64 elapsed) ∧
    VM.Advances (VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits)
      (atWord state output elapsed (chooseCode ++ resultWrites) [])
      (atWord state output elapsed resultWrites [.i64 word]) := by
  dsimp only
  refine ⟨checked_body shape, inlineWire _ _ fits, ?_⟩
  let step := VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits
  let cond := Integer.evalRel .leU elapsed maxInline
  let branchInst := Instr.ite (some .i64) inlineCode boxedCode
  have reaches : VM.Advances step (atWord state output elapsed (chooseCode ++ resultWrites) [])
      (atWord state output elapsed (branchInst :: resultWrites) [.i32 cond]) :=
    .next rfl (.next rfl (.next rfl .refl))
  have atMost : elapsed.toNat ≤ maxInline.toNat := by
    change elapsed.toNat ≤ 72057594037927935
    omega
  have flag : cond = 1 := by
    change (BitVec.ofBool (elapsed.ule maxInline)).setWidth 32 = _
    rw [BitVec.ule_eq_decide]
    simp only [atMost]
    rfl
  have branch : step (atWord state output elapsed (branchInst :: resultWrites) [.i32 cond]) =
      .next (inBranch state output elapsed inlineCode []) := by
    rw [flag]
    rfl
  have packs : VM.Advances step (inBranch state output elapsed inlineCode [])
      (inBranch state output elapsed [] [.i64 ((elapsed <<< 8) ||| 6)]) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))
  have exits : step (inBranch state output elapsed [] [.i64 ((elapsed <<< 8) ||| 6)]) =
      .next (atWord state output elapsed resultWrites [.i64 ((elapsed <<< 8) ||| 6)]) := by
    let point := inBranch state output elapsed [] [.i64 ((elapsed <<< 8) ||| 6)]
    have labels : point.frame.labels = inlineLabel :: state.frame.labels := rfl
    have ended := VM.end_label_step pool.core
      (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits point inlineLabel _ labels
    simpa [point, inBranch, atWord, inlineLabel, Value.type] using ended
  exact reaches.trans (.next branch (packs.trans (.next exits .refl)))

private def objectImport : Import := ⟨"i", "_", 0⟩

private def objectAbi : FuncType := ⟨#[.i64], some .i64⟩

def objectChecked (pool : Module) : Bool :=
  decide (23 < pool.imports.size ∧ pool.imports[23]? = some objectImport ∧
    (VM.functionType pool 23).toOption = some objectAbi) &&
  pool.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

private def appendValue (state : GuestLedger.State) (elapsed : BitVec 64) : GuestLedger.State :=
  { state with objects := state.objects.push (.scalar (.u64 elapsed)) }

private theorem boxed_reply (wasm : Module) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (state : GuestLedger.State) (memory : Option MemoryState)
    (elapsed : BitVec 64) (room : state.objects.size < 2^31)
    (visible : wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true) :
    LinkedLedger.contractFrameHost 28 wasm ctx nested objectImport #[.i64 elapsed] memory state =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 64))), memory,
        appendValue state elapsed⟩ := by
  have noAuth : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects objectImport #[.i64 elapsed]) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger 28 wasm ctx nested objectImport
    #[.i64 elapsed] memory state visible rfl rfl (Or.inl (by change "i" ≠ "l"; decide)) rfl noAuth]
  have route : GuestLedger.route objectImport = some .integer := rfl
  have invoke : GuestInt256.invoke objectImport #[.i64 elapsed] memory state.objects =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 64))), memory,
        (appendValue state elapsed).objects⟩ := by
    change (match GuestObjects.alloc state.objects (.scalar (.u64 elapsed)) with
      | .error trap => (⟨.error trap, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
      | .ok (wire, table) => ⟨.ok (some (.i64 wire)), memory, table⟩) = _
    simp [GuestObjects.alloc, GuestObjects.Object.tag, appendValue, room]
  simp only [GuestLedger.invoke, route, invoke]
  rfl

private theorem boxed_wire (table : GuestObjects.Table) (elapsed : BitVec 64)
    (room : table.size < 2^31) :
    GuestInt256.decode (table.push (.scalar (.u64 elapsed))) (GuestObjects.reference table.size 64) =
      .ok (.u64 elapsed) := by
  have found := GuestObjects.alloc_lookup table (.scalar (.u64 elapsed)) room
  change GuestObjects.lookup (table.push (.scalar (.u64 elapsed))) (GuestObjects.reference table.size 64) =
    .ok (.scalar (.u64 elapsed)) at found
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (if SorobanLean.Host.Value.rawTag (GuestObjects.reference table.size 64) = 64 then
      GuestObjects.readU64 (table.push (.scalar (.u64 elapsed))) (GuestObjects.reference table.size 64)
      else .error GuestObjects.unexpectedType).map RuntimeVal.u64 = _
  rw [GuestObjects.rawTag_reference, ite_eq_left rfl]
  unfold GuestObjects.readU64
  rw [found]
  rfl

/-- The encoder's large-number arm allocates one exact U64 object through
    the linked Host and reaches the result write with its canonical reference. -/
theorem loaded_pool_encoder_object_u64 {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (checkedImport : objectChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (output : BitVec 32) (elapsed : BitVec 64) (large : 2^56 ≤ elapsed.toNat)
    (room : state.host.objects.size < 2^31) :
    let word := GuestObjects.reference state.host.objects.size 64
    encoderBody pool.core = some (chooseCode ++ resultWrites) ∧
    GuestInt256.decode (appendValue state.host elapsed).objects word = .ok (.u64 elapsed) ∧
    VM.Advances (VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits)
      (atWord state output elapsed (chooseCode ++ resultWrites) [])
      (atWord {state with «host» := appendValue state.host elapsed} output elapsed
        resultWrites [.i64 word]) := by
  dsimp only
  refine ⟨checked_body shape, boxed_wire _ _ room, ?_⟩
  obtain ⟨imported, visible⟩ := Bool.and_eq_true_iff.mp checkedImport
  obtain ⟨importBound, foundImport, typeErased⟩ := of_decide_eq_true imported
  have foundType : VM.functionType pool.core 23 = .ok objectAbi := by
    cases h : VM.functionType pool.core 23 <;> simp_all [Except.toOption]
  let machineHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
  let step := VM.step pool.core machineHost limits
  let word := GuestObjects.reference state.host.objects.size 64
  let cond := Integer.evalRel .leU elapsed maxInline
  let branchInst := Instr.ite (some .i64) inlineCode boxedCode
  have reaches : VM.Advances step (atWord state output elapsed (chooseCode ++ resultWrites) [])
      (atWord state output elapsed (branchInst :: resultWrites) [.i32 cond]) :=
    .next rfl (.next rfl (.next rfl .refl))
  have tooLarge : ¬ elapsed.toNat ≤ maxInline.toNat := by
    change ¬ elapsed.toNat ≤ 72057594037927935
    omega
  have flag : cond = 0 := by
    change (BitVec.ofBool (elapsed.ule maxInline)).setWidth 32 = _
    rw [BitVec.ule_eq_decide]
    simp only [tooLarge]
    rfl
  have branch : step (atWord state output elapsed (branchInst :: resultWrites) [.i32 cond]) =
      .next (inBranch state output elapsed boxedCode []) := by
    rw [flag]
    rfl
  let after := {state with «host» := appendValue state.host elapsed}
  let atImport := inBranch state output elapsed [] [.i64 elapsed]
  have gets : step (inBranch state output elapsed boxedCode []) =
      .next (inBranch state output elapsed [.call 23] [.i64 elapsed]) := rfl
  have box : step (inBranch state output elapsed [.call 23] [.i64 elapsed]) =
      .next (inBranch after output elapsed [] [.i64 word]) := by
    have called := VM.call_import_step pool.core machineHost limits atImport [] 23 objectAbi
      objectImport importBound foundImport foundType
    simp only [objectAbi, atImport, inBranch, atWord] at called
    have args : (List.take #[ValType.i64].size [Value.i64 elapsed]).reverse.toArray =
        #[.i64 elapsed] := rfl
    rw [args] at called
    have reply := boxed_reply pool.core ctx nested state.host state.inst.memory elapsed room visible
    change machineHost objectImport #[.i64 elapsed] state.inst.memory state.host = _ at reply
    rw [reply] at called
    simpa [step, inBranch, atWord, after, word, Value.type] using called
  have exits : step (inBranch after output elapsed [] [.i64 word]) =
      .next (atWord after output elapsed resultWrites [.i64 word]) := by
    let point := inBranch after output elapsed [] [.i64 word]
    have labels : point.frame.labels = inlineLabel :: state.frame.labels := rfl
    have ended := VM.end_label_step pool.core machineHost limits point inlineLabel _ labels
    simpa [step, point, inBranch, atWord, inlineLabel, after, Value.type] using ended
  exact reaches.trans (.next branch (.next gets (.next box (.next exits .refl))))

private abbrev frame := @LendingSupply.ReceiptSubtraction.frame

private theorem store_word (memory : Memory.LinearMemory) (out offset : BitVec 32)
    (word : BitVec 64) (bounds : Memory.effectiveAddress out offset + 8 ≤ memory.size) :
    ∃ written, Memory.store memory out offset 8 word = .ok written := by
  unfold Memory.store
  rw [ite_eq_left bounds]
  exact ⟨_, rfl⟩

private theorem writes_words (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (output : BitVec 32) (elapsed word : BitVec 64)
    (visible : state.inst.memory = some memory) (bounds : output.toNat + 16 ≤ memory.bytes.size) :
    ∃ written,
      Memory.loadU 64 8 written output 0 = .ok 0 ∧
      Memory.loadU 64 8 written output 8 = .ok word ∧
      VM.Advances (VM.step wasm guestHost limits)
        (atWord state output elapsed resultWrites [.i64 word])
        (atWord { state with inst := { state.inst with memory := some { memory with bytes := written } } }
          output word [] []) ∧
      ∃ middle, Memory.store memory.bytes output 0 8 (0#64) = .ok middle ∧
        Memory.store middle output 8 8 word = .ok written := by
  obtain ⟨middle, statusStore⟩ := store_word memory.bytes output 0 0 (by
    change output.toNat + 8 ≤ memory.bytes.size
    omega)
  have middleSize := (Memory.store_spec statusStore).1
  obtain ⟨written, valueStore⟩ := store_word middle output 8 word (by
    change output.toNat + 8 + 8 ≤ middle.size
    rw [middleSize]
    omega)
  have bothReads := LendingSupply.ReceiptSubtraction.reads_written_receipt memory.bytes middle
    written output (word ++ (0#64)) bounds
  simp only [BitVec.extractLsb'_append_eq_right, BitVec.extractLsb'_append_eq_left] at bothReads
  obtain ⟨statusRead, valueRead⟩ := bothReads statusStore valueStore
  let writeValue := [Instr.localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]
  let middleMemory := { memory with bytes := middle }
  let statusState := atWord state output word [] []
  let valueState := { statusState with inst := { statusState.inst with memory := some middleMemory } }
  have statusStep := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits statusState
    memory output 0 0 middle writeValue visible statusStore
  have valueStep := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits valueState
    middleMemory output 8 word written [] rfl valueStore
  exact ⟨written, statusRead, valueRead,
    .next rfl (.next rfl (.next rfl (.next statusStep
      (.next rfl (.next rfl (.next valueStep .refl)))))),
    middle, statusStore, valueStore⟩

private def encoderAbi : FuncType := ⟨#[.i32, .i64], none⟩

def callerChecked (pool : Module) : Bool :=
  decide (pool.imports.size ≤ 86 ∧ (VM.functionType pool 86).toOption = some encoderAbi) &&
    (pool.functions[86 - pool.imports.size]?).any (fun function => function.locals.isEmpty)

/-- The checked internal call returns to its caller after writing zero status
    and the canonical U64 Val to the two result words. The only Host change
    is the optional allocation of a U64 object for the large encoding. -/
theorem loaded_u64_encoder_call {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (checkedImport : objectChecked pool.core = true)
    (checkedCaller : callerChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (memory : MemoryState)
    (output : BitVec 32) (elapsed : BitVec 64) (tail : List Value) (rest : List Instr)
    (code : state.frame.code = .call 86 :: rest)
    (stack : state.frame.stack = .i64 elapsed :: .i32 output :: tail)
    (visible : state.inst.memory = some memory) (bounds : output.toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 2 ≤ limits.locals)
    (room : 2^56 ≤ elapsed.toNat → state.host.objects.size < 2^31) :
    let step := VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits
    ∃ word written objects,
      GuestInt256.decode objects word = .ok (.u64 elapsed) ∧
      Memory.loadU 64 8 written output 0 = .ok 0 ∧
      Memory.loadU 64 8 written output 8 = .ok word ∧
      objects = (if elapsed.toNat < 2^56 then state.host.objects
        else state.host.objects.push (.scalar (.u64 elapsed))) ∧
      VM.Advances step state
        (frame { state with
          «host» := { state.host with objects }
          inst := { state.inst with memory := some { memory with bytes := written } } }
          state.frame.locals rest tail) := by
  dsimp only
  let wasm := pool.core
  let guestHost := LinkedLedger.contractFrameHost 28 wasm ctx nested
  let step := VM.step wasm guestHost limits
  let before := frame state state.frame.locals (.call 86 :: rest) (.i64 elapsed :: .i32 output :: tail)
  let caller := { before.frame with code := rest, stack := tail }
  let entered : VM.State GuestLedger.State := { before with
    frame := { result := none, code := chooseCode ++ resultWrites, locals := #[.i32 output, .i64 elapsed] }
    callers := caller :: before.callers }
  obtain ⟨abi, locals⟩ := Bool.and_eq_true_iff.mp checkedCaller
  obtain ⟨isDefined, typeErased⟩ := of_decide_eq_true abi
  have typed : VM.functionType wasm 86 = .ok encoderAbi := by
    cases found : VM.functionType wasm 86 <;> simp_all [wasm, Except.toOption]
  cases found : wasm.functions[86 - wasm.imports.size]? with
  | none => simp [wasm, found] at locals
  | some function =>
    have emptyLocals : function.locals = #[] := by
      have : function.locals.isEmpty = true := by simpa [wasm, found] using locals
      exact Array.isEmpty_iff.mp this
    have body : function.body = chooseCode ++ resultWrites := by
      have codeShape := checked_body shape
      simpa [encoderBody, wasm, isDefined, found, guard, Bind.bind, Option.bind] using codeShape
    have enter : step before = .next entered := by
      have call := VM.call_defined_step wasm guestHost limits before rest 86 encoderAbi function
        isDefined found typed
      have fits : ¬ 2 > limits.locals := Nat.not_lt.mpr localsRoom
      simpa [step, before, caller, entered, frame, LendingSupply.ReceiptSubtraction.frame,
        encoderAbi, emptyLocals, body, Value.type, fits] using call
    let objects := if elapsed.toNat < 2^56 then state.host.objects
      else state.host.objects.push (.scalar (.u64 elapsed))
    let afterEncoding := { entered with «host» := { state.host with objects } }
    have encoded : ∃ word, GuestInt256.decode objects word = .ok (.u64 elapsed) ∧
        VM.Advances step entered (atWord afterEncoding output elapsed resultWrites [.i64 word]) := by
      by_cases fits : elapsed.toNat < 2^56
      · obtain ⟨_, decoded, advanced⟩ := loaded_pool_encoder_inline_u64 pool shape ctx nested
          limits entered output elapsed fits
        exact ⟨_, by simpa [objects, fits, entered, before, LendingSupply.ReceiptSubtraction.frame] using decoded,
          by simpa [step, objects, fits, afterEncoding, atWord, entered, before, LendingSupply.ReceiptSubtraction.frame] using advanced⟩
      · obtain ⟨_, decoded, advanced⟩ := loaded_pool_encoder_object_u64 pool shape checkedImport
          ctx nested limits entered output elapsed (by omega) (room (by omega))
        exact ⟨_, by simpa [objects, fits, appendValue, entered, before, LendingSupply.ReceiptSubtraction.frame] using decoded,
          by simpa [step, objects, fits, appendValue, afterEncoding, atWord, entered, before, LendingSupply.ReceiptSubtraction.frame]
            using advanced⟩
    obtain ⟨word, decoded, encoded⟩ := encoded
    obtain ⟨written, status, value, wrote, _⟩ :=
      writes_words wasm guestHost limits afterEncoding memory output elapsed word visible bounds
    let done := atWord { afterEncoding with inst := { afterEncoding.inst with
      memory := some { memory with bytes := written } } } output word [] []
    let resumed := frame { state with
      «host» := { state.host with objects }
      inst := { state.inst with memory := some { memory with bytes := written } } }
      state.frame.locals rest tail
    have leaves : step done = .next resumed := by
      have ended := VM.end_function_step wasm guestHost limits done rfl
      simpa [step, done, resumed, afterEncoding, entered, before, caller, atWord,
        frame, LendingSupply.ReceiptSubtraction.frame] using ended
    have actual : before = state := by
      simp only [before, LendingSupply.ReceiptSubtraction.frame, ← code, ← stack]
    exact ⟨word, written, objects, decoded, status, value, rfl,
      actual ▸ .next enter (encoded.trans (wrote.trans (.next leaves .refl)))⟩

end LendingVerification.PoolU64Result

#audit_soroban_theorem LendingVerification.PoolU64Result.loaded_pool_encoder_inline_u64
#audit_soroban_theorem LendingVerification.PoolU64Result.loaded_pool_encoder_object_u64
#audit_soroban_theorem LendingVerification.PoolU64Result.loaded_u64_encoder_call
