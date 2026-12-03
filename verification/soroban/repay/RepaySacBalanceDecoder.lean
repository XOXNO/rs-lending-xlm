import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingRepay.SacBalanceDecoder

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

/-- The compiled signed-small decoder's arithmetic shifts recover all 128
bits, including the high sign word of a negative 56-bit payload. -/
theorem signed_small_decoder_limbs (body : BitVec 56) :
    ScalarCodec.obj_from_i128_pieces ((Value.pack body 11).sshiftRight 63)
      ((Value.pack body 11).sshiftRight 8) =
      ScalarCodec.extendSmall .signed 128 body := by
  apply BitVec.eq_of_getLsbD_eq_iff.mpr
  intro index inWide
  simp only [ScalarCodec.obj_from_i128_pieces, ScalarCodec.extendSmall, Value.pack,
    BitVec.getLsbD_append, BitVec.getLsbD_sshiftRight, BitVec.getLsbD_signExtend,
    BitVec.msb_append, decide_eq_true inWide, Bool.true_and]
  by_cases low : index < 64
  · by_cases payload : index < 56
    · have shifted : 8 + index < 64 := by omega
      have belowTag : ¬ 8 + index < 8 := by omega
      simp [low, payload, shifted, belowTag]
    · have shifted : ¬ 8 + index < 64 := by omega
      simp [low, payload, shifted]
  · have highFits : index - 64 < 64 := by omega
    have abovePayload : ¬ index < 56 := by omega
    by_cases firstHigh : index = 64
    · subst index
      simp [BitVec.msb_eq_getLsbD_last]
    · have shifted : ¬ 63 + (index - 64) < 64 := by omega
      simp [low, highFits, abovePayload, shifted]

private abbrev frame := @ReceiptSubtraction.frame

private def highImport : Import := ⟨"i", "8", 0⟩

private def lowImport : Import := ⟨"i", "7", 0⟩

private def limbType : FuncType := ⟨#[.i64], some .i64⟩

private def storeAt (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)

private def storeLocal (index : Nat) (offset : BitVec 32) : List Instr :=
  [.localGet 0, .localGet index, storeAt offset]

private def storeShifted (amount : BitVec 64) (offset : BitVec 32) : List Instr :=
  [.localGet 0, .localGet 1, .const (.i64 amount), .numeric (.bin .i64 .shrS), storeAt offset]

private def smallStores : List Instr := storeShifted 63 24 ++ storeShifted 8 16

private def objectReadsAt (high low : Nat) : List Instr :=
  [.localGet 1, .call high, .localSet 3, .localGet 1, .call low, .localSet 1]

private abbrev objectReads := objectReadsAt 43 44

private def objectStores : List Instr := storeLocal 3 24 ++ storeLocal 1 16

private def smallGuard : List Instr := [.localGet 2, .const (.i32 11), .numeric (.rel .i32 .ne), .brIf 2]

private def inObjectBranch : List Instr := [.localGet 1, .numeric .wrapI64, .const (.i32 255),
  .numeric (.bin .i32 .and), .localTee 2, .const (.i32 69), .numeric (.rel .i32 .ne)]

private def body (wasm : Module) (index : Nat) : Option (List Instr) := do
  guard (wasm.imports.size ≤ index)
  return (← wasm.functions[index - wasm.imports.size]?).body

private def decoderError : List Instr :=
  [.localGet 0, .const (.i64 34359740419), storeAt 8, .const (.i64 1)]

private def decoderCodeAt (high low : Nat) : List Instr :=
  let inner := Instr.block none
    (inObjectBranch ++ .ite none (smallGuard ++ smallStores ++ [Instr.br 1]) [] ::
      (objectReadsAt high low ++ objectStores))
  let outer := Instr.block (some .i64)
    (Instr.block none [inner, .const (.i64 0), .br 1] :: decoderError)
  [.localGet 0, outer, storeAt 0]

private abbrev decoderCode := decoderCodeAt 43 44

private def decoderBranches (wasm : Module) : Option (List Instr × List Instr) := do
  let decoder ← body wasm 183
  let [.localGet 0, .block (some .i64) status, .memory (.store .i64 8 3 0)] := decoder | none
  let .block none arm :: rejected := status | none
  guard (ReceiptSubtraction.checksPrefix decoderError rejected && rejected.length == decoderError.length)
  let [.block none branch, .const (.i64 0), .br 1] := arm | none
  guard (ReceiptSubtraction.checksPrefix inObjectBranch branch)
  let .ite none inline [] :: object := branch.drop inObjectBranch.length | none
  let .br 1 :: stores := inline.reverse | none
  return (stores.reverse, object)

private def branchesChecked (wasm : Module) : Bool :=
  (decoderBranches wasm).any fun (small, object) =>
    (let code := smallGuard ++ smallStores
     ReceiptSubtraction.checksPrefix code small && code.length == small.length) &&
    (let code := objectReads ++ objectStores
     ReceiptSubtraction.checksPrefix code object && code.length == object.length)

def checked (wasm : Module) : Bool :=
  decide (44 < wasm.imports.size ∧ wasm.imports[43]? = some highImport ∧
    wasm.imports[44]? = some lowImport ∧
    (VM.functionType wasm 43).toOption = some limbType ∧
    (VM.functionType wasm 44).toOption = some limbType ∧
    wasm.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0) = true) &&
  branchesChecked wasm

private theorem exact_code {expected actual : List Instr}
    (matchesPrefix : ReceiptSubtraction.checksPrefix expected actual = true)
    (sameSize : expected.length = actual.length) : actual = expected := by
  obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix matchesPrefix
  simp only [List.length_append] at sameSize
  have empty : rest = [] := List.length_eq_zero_iff.mp (by omega)
  simp [empty]

/-- Both bytecode paths used by the signed Controller field decoder are checked
against the loaded module, including the two object imports and signed shifts. -/
theorem loaded_decoder_branches {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) :
    decoderBranches pool.core = some (smallGuard ++ smallStores, objectReads ++ objectStores) := by
  have located := (Bool.and_eq_true_iff.mp shape).2
  cases actual : decoderBranches pool.core with
  | none => simp [branchesChecked, actual] at located
  | some pair =>
    obtain ⟨inline, object⟩ := pair
    have agreement : (ReceiptSubtraction.checksPrefix (smallGuard ++ smallStores) inline = true ∧
        (smallGuard ++ smallStores).length = inline.length) ∧
        (ReceiptSubtraction.checksPrefix (objectReads ++ objectStores) object = true ∧
        (objectReads ++ objectStores).length = object.length) := by
      simpa [branchesChecked, actual, Bool.and_eq_true, beq_iff_eq] using located
    rw [exact_code agreement.1.1 agreement.1.2, exact_code agreement.2.1 agreement.2.2]

private def exactFlat (expected actual : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix expected actual && expected.length == actual.length

private theorem flat_shape {expected actual : List Instr}
    (shape : exactFlat expected actual = true) : actual = expected := by
  obtain ⟨pre, count⟩ := Bool.and_eq_true_iff.mp shape
  exact exact_code pre (beq_iff_eq.mp count)

private def checkInline (yes : List Instr) : Bool :=
  match yes.reverse with
  | .br 1 :: reversed => exactFlat (smallGuard ++ smallStores) reversed.reverse
  | _ => false

private theorem inline_list {yes : List Instr} (shape : checkInline yes = true) :
    yes = smallGuard ++ smallStores ++ [Instr.br 1] := by
  unfold checkInline at shape
  split at shape
  · rename_i suffix reversed selected
    have exact := flat_shape shape
    have reconstructed := congrArg List.reverse selected
    simpa [exact, List.reverse_reverse, List.reverse_cons] using reconstructed
  · contradiction

private def checkInner (high low : Nat) (inside : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix inObjectBranch inside &&
    match inside.drop inObjectBranch.length with
    | .ite none yes [] :: object => checkInline yes && exactFlat (objectReadsAt high low ++ objectStores) object
    | _ => false

private theorem inner_list {high low : Nat} {inside : List Instr} (shape : checkInner high low inside = true) :
    inside = inObjectBranch ++ .ite none (smallGuard ++ smallStores ++ [Instr.br 1]) [] ::
      (objectReadsAt high low ++ objectStores) := by
  obtain ⟨condition, rest⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨tail, rfl⟩ := ReceiptSubtraction.checked_has_prefix condition
  simp only [List.drop_left] at rest
  split at rest
  · obtain ⟨small, big⟩ := Bool.and_eq_true_iff.mp rest
    rw [inline_list small, flat_shape big]
  · contradiction

private def checkDecoderBody (high low : Nat) : List Instr → Bool
  | [.localGet 0, .block (some .i64) (.block none [.block none inside, .const (.i64 0), .br 1] ::
        failure), .memory (.store .i64 8 3 0)] =>
      checkInner high low inside && exactFlat decoderError failure
  | _ => false

private theorem decoder_list {high low : Nat} {instructions : List Instr} (shape : checkDecoderBody high low instructions = true) :
    instructions = decoderCodeAt high low := by
  unfold checkDecoderBody at shape
  split at shape
  · rename_i suffix inside failure
    obtain ⟨parts, error⟩ := Bool.and_eq_true_iff.mp shape
    rw [inner_list parts, flat_shape error]
    rfl
  · contradiction

private theorem limb_tag (word : BitVec 64) :
    Integer.wrapI64 word &&& (255#32) = (Value.rawTag word).setWidth 32 := by
  apply BitVec.eq_of_toNat_eq
  unfold Integer.wrapI64 Value.rawTag
  rw [BitVec.toNat_and]
  change (word.setWidth 32).toNat &&& (2^8 - 1) = _
  rw [Nat.and_two_pow_sub_one_eq_mod, BitVec.toNat_setWidth, BitVec.toNat_setWidth,
    BitVec.extractLsb'_toNat, Nat.shiftRight_zero]
  have small : word.toNat % 2^8 < 2^32 :=
    Nat.lt_trans (Nat.mod_lt _ (by decide : 0 < 2^8)) (by decide : 2^8 < 2^32)
  rw [Nat.mod_mod_of_dvd _ (by decide : 2^8 ∣ 2^32), Nat.mod_eq_of_lt small]

private theorem store_possible (memory : MemoryState) (output offset : BitVec 32) (value : BitVec 64)
    (range : output.toNat + offset.toNat + 8 ≤ memory.bytes.size) :
    ∃ updated, Memory.store memory.bytes output offset 8 value = .ok updated := by
  refine ⟨Memory.writeBytes memory.bytes (output.toNat + offset.toNat)
    (Memory.disassembleLE value.toNat 8), ?_⟩
  simp [Memory.store, Memory.effectiveAddress, range]

private def withBytes {σ : Type} (state : VM.State σ) (memory : MemoryState)
    (bytes : Memory.LinearMemory) : VM.State σ :=
  { state with inst := { state.inst with memory := some { memory with bytes } } }

private def localsOf (output : BitVec 32) (input : BitVec 64) (tag : BitVec 32)
    (extra : BitVec 64) : Array SorobanLean.Wasm.Value :=
  #[.i32 output, .i64 input, .i32 tag, .i64 extra]

private theorem inline_stores
    (pool : Module) (linkedHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (output : BitVec 32) (input : BitVec 64)
    (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (tag : BitVec 32) (extra : BitVec 64)
    (visible : state.inst.memory = some memory) (range : output.toNat + 32 ≤ memory.bytes.size) :
    ∃ first final,
      Memory.store memory.bytes output 24 8 (input.sshiftRight 63) = .ok first ∧
      Memory.store first output 16 8 (input.sshiftRight 8) = .ok final ∧
      VM.Advances (VM.step pool linkedHost limits)
        (frame state (localsOf output input tag extra) (smallStores ++ rest) tail)
        (frame (withBytes state memory final) (localsOf output input tag extra) rest tail) := by
  obtain ⟨first, hi⟩ := store_possible memory output 24 (input.sshiftRight 63) range
  let middle := { memory with bytes := first }
  have sameSize : first.size = memory.bytes.size := (Memory.store_spec hi).1
  have lowerRange : output.toNat + (16#32).toNat + 8 ≤ middle.bytes.size := by
    dsimp [middle]
    rw [sameSize]
    omega
  obtain ⟨final, lo⟩ := store_possible middle output 16 (input.sshiftRight 8) lowerRange
  let step := VM.step pool linkedHost limits
  let afterHigh := frame (withBytes state memory first) (localsOf output input tag extra)
    (storeShifted 8 16 ++ rest) tail
  have highStore := ReceiptSubtraction.step_store_i64_with_tail pool linkedHost limits
    (frame state (localsOf output input tag extra) []) memory output 24
    (input.sshiftRight 63) first tail (storeShifted 8 16 ++ rest) visible hi
  have upper : VM.Advances step (frame state (localsOf output input tag extra) (smallStores ++ rest) tail) afterHigh :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next highStore .refl))))
  have lowStore := ReceiptSubtraction.step_store_i64_with_tail pool linkedHost limits
    (frame (withBytes state memory first) (localsOf output input tag extra) []) middle output 16
    (input.sshiftRight 8) final tail rest rfl lo
  have lower : VM.Advances step afterHigh
      (frame (withBytes state memory final) (localsOf output input tag extra) rest tail) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next lowStore .refl))))
  exact ⟨first, final, hi, lo, upper.trans lower⟩

/-- The checked inline branch writes signed high/low words to the exact
Controller decoder offsets. Recombination recovers the full i128 signed value. -/
theorem loaded_inline_cash_limbs {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (memory : MemoryState)
    (output : BitVec 32) (payload : BitVec 56) (tail : List SorobanLean.Wasm.Value)
    (extra : BitVec 64)
    (visible : state.inst.memory = some memory) (range : output.toNat + 32 ≤ memory.bytes.size) :
    let wire := Value.pack payload 11
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    let locals := localsOf output wire 11 extra
    decoderBranches pool.core = some (smallGuard ++ smallStores, objectReads ++ objectStores) ∧
    ∃ first final,
      Memory.store memory.bytes output 24 8 (wire.sshiftRight 63) = .ok first ∧
      Memory.store first output 16 8 (wire.sshiftRight 8) = .ok final ∧
      ScalarCodec.obj_from_i128_pieces (wire.sshiftRight 63) (wire.sshiftRight 8) =
        ScalarCodec.extendSmall .signed 128 payload ∧
      VM.Advances (VM.step pool.core linkedHost limits)
        (frame state locals (smallStores ++ [Instr.br 1]) tail)
        (frame (withBytes state memory final) locals [Instr.br 1] tail) := by
  dsimp only
  obtain ⟨first, final, high, low, stores⟩ := inline_stores pool.core
    (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits state memory
    output (Value.pack payload 11) tail [Instr.br 1] 11 extra visible range
  exact ⟨loaded_decoder_branches pool shape, first, final, high, low, signed_small_decoder_limbs payload,
    stores⟩

def pieceImport (high : Bool) : Import :=
  if high then highImport else lowImport

def piece (high : Bool) : BitVec 128 → BitVec 64 :=
  if high then ScalarCodec.obj_to_i128_hi64 else ScalarCodec.obj_to_i128_lo64

private theorem limb_reply (pool : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (high : Bool) (wire : BitVec 64)
    (visible : pool.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0) = true) :
    LinkedLedger.contractFrameHost 28 pool ctx nested (pieceImport high) #[.i64 wire] memory state =
      ⟨(GuestInt256.readInt128Object state.objects .signed wire).map
        (fun bits => some (.i64 (piece high bits))), memory, state⟩ := by
  have calls : GuestCall.supports (pieceImport high) = false := by cases high <;> rfl
  have deploys : ContractCreation.supports (pieceImport high) = false := by cases high <;> rfl
  have uploads : (pieceImport high).moduleName ≠ "l" := by cases high <;> decide
  have delegates : GuestDelegatedAccountAuth.supports (pieceImport high) = false := by cases high <;> rfl
  have signedReq : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects (pieceImport high) #[.i64 wire]) = none := by
    cases high <;> cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ visible calls deploys
    (.inl uploads) delegates signedReq]
  have route : GuestLedger.route (pieceImport high) = some .integer := by cases high <;> rfl
  simp only [GuestLedger.invoke, route]
  rw [GuestInt256.int128_piece_wire state.objects memory (pieceImport high) .signed
    (piece high) wire (by cases high <;> rfl)]
  cases GuestInt256.readInt128Object state.objects .signed wire <;> rfl

/-- Host behavior required by the checked i128 decoder. -/
def LimbReplies (callback : VM.Host GuestLedger.State) : Prop :=
  ∀ (state : GuestLedger.State) (memory : Option MemoryState) (high : Bool) (wire : BitVec 64),
    callback (pieceImport high) #[.i64 wire] memory state =
      ⟨(GuestInt256.readInt128Object state.objects .signed wire).map
        (fun bits => some (.i64 (piece high bits))), memory, state⟩

/-- The loaded signed-object branch calls the exact high and low limb
imports, preserves the Host frame, and stores the unrounded 128-bit value. -/
private theorem object_cash_limbs_at {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (high low : Nat)
    (highIndex : high < pool.core.imports.size) (lowIndex : low < pool.core.imports.size)
    (highFound : pool.core.imports[high]? = some highImport)
    (lowFound : pool.core.imports[low]? = some lowImport)
    (highType : VM.functionType pool.core high = .ok limbType)
    (lowType : VM.functionType pool.core low = .ok limbType)
    (linkedHost : VM.Host GuestLedger.State) (replies : LimbReplies linkedHost)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (memory : MemoryState)
    (output : BitVec 32) (wire : BitVec 64) (bits : BitVec 128) (extra : BitVec 64)
    (tail : List SorobanLean.Wasm.Value)
    (visible : state.inst.memory = some memory) (range : output.toNat + 32 ≤ memory.bytes.size)
    (valid : GuestInt256.readInt128Object state.host.objects .signed wire = .ok bits) :
    let hi := ScalarCodec.obj_to_i128_hi64 bits
    let lo := ScalarCodec.obj_to_i128_lo64 bits
    ∃ first final,
      Memory.store memory.bytes output 24 8 hi = .ok first ∧
      Memory.store first output 16 8 lo = .ok final ∧
      ScalarCodec.obj_from_i128_pieces hi lo = bits ∧
      VM.Advances (VM.step pool.core linkedHost limits)
        (frame state (localsOf output wire 69 extra) (objectReadsAt high low ++ objectStores) tail)
        (frame (withBytes state memory final) (localsOf output lo 69 hi) [] tail) := by
  dsimp only
  let step := VM.step pool.core linkedHost limits
  let hi := ScalarCodec.obj_to_i128_hi64 bits
  let lo := ScalarCodec.obj_to_i128_lo64 bits
  let startLocals := localsOf output wire 69 extra
  let highLocals := localsOf output wire 69 hi
  let bothLocals := localsOf output lo 69 hi
  let highRest := [.localSet 3, .localGet 1, .call low, .localSet 1] ++ objectStores
  let lowRest := .localSet 1 :: objectStores
  let beforeHigh := frame state startLocals (.call high :: highRest) (.i64 wire :: tail)
  let afterHigh := frame state startLocals highRest (.i64 hi :: tail)
  let beforeLow := frame state highLocals (.call low :: lowRest) (.i64 wire :: tail)
  let afterLow := frame state highLocals lowRest (.i64 lo :: tail)
  have readHigh : step beforeHigh = .next afterHigh := by
    have reply := replies state.host state.inst.memory true wire
    rw [valid] at reply
    change linkedHost highImport #[.i64 wire] state.inst.memory state.host = _ at reply
    have h := VM.call_import_step pool.core linkedHost limits beforeHigh highRest high limbType highImport
      highIndex highFound highType
    simpa [step, beforeHigh, afterHigh, ReceiptSubtraction.frame, limbType, SorobanLean.Wasm.Value.type,
      reply, Except.map, piece, hi] using h
  have readLow : step beforeLow = .next afterLow := by
    have reply := replies state.host state.inst.memory false wire
    rw [valid] at reply
    change linkedHost lowImport #[.i64 wire] state.inst.memory state.host = _ at reply
    have h := VM.call_import_step pool.core linkedHost limits beforeLow lowRest low limbType lowImport
      lowIndex lowFound lowType
    simpa [step, beforeLow, afterLow, ReceiptSubtraction.frame, limbType, SorobanLean.Wasm.Value.type,
      reply, Except.map, piece, lo] using h
  have values : VM.Advances step
      (frame state startLocals (objectReadsAt high low ++ objectStores) tail)
      (frame state bothLocals objectStores tail) :=
    .next rfl (.next readHigh (.next rfl (.next rfl (.next readLow (.next rfl .refl)))))
  obtain ⟨first, higher⟩ := store_possible memory output 24 hi range
  let middle := { memory with bytes := first }
  have sameSize : first.size = memory.bytes.size := (Memory.store_spec higher).1
  have lowerRange : output.toNat + (16#32).toNat + 8 ≤ middle.bytes.size := by
    dsimp [middle]
    rw [sameSize]
    omega
  obtain ⟨final, lower⟩ := store_possible middle output 16 lo lowerRange
  have saveHigh := ReceiptSubtraction.step_store_i64_with_tail pool.core linkedHost limits
    (frame state bothLocals []) memory output 24 hi first tail (storeLocal 1 16) visible higher
  have saveLow := ReceiptSubtraction.step_store_i64_with_tail pool.core linkedHost limits
    (frame (withBytes state memory first) bothLocals []) middle output 16 lo final tail [] rfl lower
  have stores : VM.Advances step (frame state bothLocals objectStores tail)
      (frame (withBytes state memory final) bothLocals [] tail) :=
    .next rfl (.next rfl (.next saveHigh (.next rfl (.next rfl (.next saveLow .refl)))))
  exact ⟨first, final, higher, lower,
    ScalarCodec.i128_from_extracted_pieces bits, values.trans stores⟩

private def decoderType : FuncType := ⟨#[.i32, .i64], none⟩

private def decoderLocals : Array (Nat × ValType) := #[(1, .i32), (1, .i64)]

def wholeChecked (wasm : Module) : Bool :=
  checked wasm &&
  decide (wasm.imports.size ≤ 183 ∧ (VM.functionType wasm 183).toOption = some decoderType) &&
  (wasm.functions[183 - wasm.imports.size]?).any fun fn =>
    fn.locals == decoderLocals && checkDecoderBody 43 44 fn.body

/-- Check the signed i128 decoder at a specified guest function and pair of
Host import indices. Both import symbols and signatures must match. -/
def signedDecoderCheckedAt (wasm : Module) (index high low : Nat) : Bool :=
  decide (high < wasm.imports.size ∧ low < wasm.imports.size ∧
    wasm.imports[high]? = some highImport ∧ wasm.imports[low]? = some lowImport ∧
    (VM.functionType wasm high).toOption = some limbType ∧
    (VM.functionType wasm low).toOption = some limbType ∧
    wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some decoderType) &&
  (wasm.functions[index - wasm.imports.size]?).any fun fn =>
    fn.locals == decoderLocals && checkDecoderBody high low fn.body

theorem signed_decoder_shape_at {wasm : Module} {index high low : Nat}
    (checked : signedDecoderCheckedAt wasm index high low = true) :
    ∃ fn, wasm.functions[index - wasm.imports.size]? = some fn ∧
      fn.locals = decoderLocals ∧ fn.body = decoderCodeAt high low := by
  obtain ⟨_, shape⟩ := Bool.and_eq_true_iff.mp checked
  cases h : wasm.functions[index - wasm.imports.size]? with
  | none => simp [h] at shape
  | some fn =>
    have exact : fn.locals = decoderLocals ∧ checkDecoderBody high low fn.body = true := by
      simpa [h, Bool.and_eq_true] using shape
    exact ⟨fn, rfl, exact.1, decoder_list exact.2⟩

private def storeStatus : List Instr := [storeAt 0]

private def successFlag : List Instr := [.const (.i64 0), .br 1]

private def smallPath : List Instr := smallGuard ++ smallStores ++ [Instr.br 1]

private def objectPath (high low : Nat) : List Instr := objectReadsAt high low ++ objectStores

private def preDecision (high low : Nat) : List Instr := .ite none smallPath [] :: objectPath high low

private def outerLabel (output : BitVec 32) : VM.Label :=
  ⟨.block, some .i64, [.i32 output], storeStatus⟩

private def middleLabel (output : BitVec 32) : VM.Label :=
  ⟨.block, none, [.i32 output], decoderError⟩

private def innerLabel (output : BitVec 32) : VM.Label :=
  ⟨.block, none, [.i32 output], successFlag⟩

private def ifLabel (high low : Nat) (output : BitVec 32) : VM.Label :=
  ⟨.block, none, [.i32 output], objectPath high low⟩

private def replaceLabels {σ : Type} (state : VM.State σ) (labels : List VM.Label) : VM.State σ :=
  {state with frame := {state.frame with labels}}

private def addFrame {σ : Type} (high low : Nat) (state : VM.State σ) (output : BitVec 32) (wire : BitVec 64)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value) : VM.State σ :=
  { state with
    frame := { result := none, locals := localsOf output wire 0 0, code := decoderCodeAt high low }
    callers := (frame state state.frame.locals rest tail).frame :: state.callers }

private theorem enters_decoder (index high low : Nat) (wasm : Module) (linkedHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (output : BitVec 32) (wire : BitVec 64)
    (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (defined : wasm.imports.size ≤ index) (signature : VM.functionType wasm index = .ok decoderType)
    (fn : Function) (found : wasm.functions[index - wasm.imports.size]? = some fn)
    (locals : fn.locals = decoderLocals) (body : fn.body = decoderCodeAt high low) (localsRoom : 4 ≤ limits.locals) :
    VM.step wasm linkedHost limits (frame state state.frame.locals (.call index :: rest)
      (.i64 wire :: .i32 output :: tail)) = .next (addFrame high low state output wire rest tail) := by
  let before := frame state state.frame.locals (.call index :: rest) (.i64 wire :: .i32 output :: tail)
  have entered := VM.call_defined_step wasm linkedHost limits before rest index decoderType fn
    defined found signature
  have available : ¬ 4 > limits.locals := Nat.not_lt.mpr localsRoom
  rw [locals, body] at entered
  simpa [before, ReceiptSubtraction.frame, decoderType, addFrame, decoderLocals, localsOf,
    SorobanLean.Wasm.Value.type, ValType.zero, available] using entered

private theorem decoder_tag_steps (high low : Nat) (wasm : Module) (linkedHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (output : BitVec 32) (wire : BitVec 64)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value) (tag : BitVec 32)
    (wireTag : (Value.rawTag wire).setWidth 32 = tag) :
    let initial := addFrame high low state output wire rest tail
    let decision := frame (replaceLabels initial [innerLabel output, middleLabel output, outerLabel output])
      (localsOf output wire tag 0) (preDecision high low)
      [.i32 (Integer.evalRel .ne tag (69#32)), .i32 output]
    VM.Advances (VM.step wasm linkedHost limits) initial decision := by
  dsimp only
  let started := addFrame high low state output wire rest tail
  let inInner := frame (replaceLabels started [innerLabel output, middleLabel output, outerLabel output])
    (localsOf output wire 0 0) (inObjectBranch ++ (preDecision high low)) [.i32 output]
  let atTee := frame (replaceLabels started [innerLabel output, middleLabel output, outerLabel output])
    (localsOf output wire 0 0)
    (.localTee 2 :: .const (.i32 69) :: .numeric (.rel .i32 .ne) :: (preDecision high low))
    [.i32 (Integer.wrapI64 wire &&& 255#32), .i32 output]
  have begins : VM.Advances (VM.step wasm linkedHost limits) started inInner :=
    .next rfl (.next rfl (.next rfl (.next rfl .refl)))
  have mask : VM.Advances (VM.step wasm linkedHost limits) inInner atTee :=
    .next rfl (.next rfl (.next rfl (.next rfl .refl)))
  have tagged : Integer.wrapI64 wire &&& 255#32 = tag := (limb_tag wire).trans wireTag
  refine begins.trans (mask.trans ?_)
  unfold atTee
  rw [tagged]
  exact .next rfl (.next rfl (.next rfl .refl))

private theorem finish_decoder (high low : Nat) (wasm : Module) (linkedHost : VM.Host σ) (limits : VM.LimitsConfig)
    (caller : VM.State σ) (output : BitVec 32) (wire : BitVec 64) (rest : List Instr)
    (tail : List SorobanLean.Wasm.Value)
    (memory : MemoryState) (beforeStatus : Memory.LinearMemory) (locals : Array SorobanLean.Wasm.Value)
    (range : output.toNat + 8 ≤ beforeStatus.size) :
    let active := addFrame high low caller output wire rest tail
    let advanced := withBytes active memory beforeStatus
    let begun := frame (replaceLabels advanced [middleLabel output, outerLabel output])
      locals successFlag [.i32 output]
    ∃ final, Memory.store beforeStatus output 0 8 (0#64) = .ok final ∧
      VM.Advances (VM.step wasm linkedHost limits) begun
        (frame (withBytes caller memory final) caller.frame.locals rest tail) := by
  dsimp only
  let active := addFrame high low caller output wire rest tail
  let advanced := withBytes active memory beforeStatus
  let initial := frame (replaceLabels advanced [middleLabel output, outerLabel output])
    locals successFlag [.i32 output]
  let pending := frame (replaceLabels advanced []) locals storeStatus [.i64 0, .i32 output]
  let before := { memory with bytes := beforeStatus }
  obtain ⟨final, written⟩ := store_possible before output 0 0 range
  let finished := frame (replaceLabels (withBytes active memory final) []) locals [] []
  let step := VM.step wasm linkedHost limits
  have prefixSteps : VM.Advances step initial pending := .next rfl (.next rfl .refl)
  have store := ReceiptSubtraction.step_store_i64 wasm linkedHost limits
    (frame (replaceLabels advanced []) locals []) before output 0 0 final [] rfl written
  have returns : step finished = .next
      (frame (withBytes caller memory final) caller.frame.locals rest tail) := by
    have stop := VM.end_function_step wasm linkedHost limits finished rfl
    simpa [step, finished, withBytes, active, addFrame, replaceLabels, ReceiptSubtraction.frame] using stop
  exact ⟨final, written, prefixSteps.trans (.next store (.next returns .refl))⟩

/-- A signed Controller amount is either the canonical inline word for its payload
or a decoded signed object in the current invocation-local table. -/
inductive SignedWire (objects : GuestObjects.Table) (wire : BitVec 64) : BitVec 128 → Prop where
  | inline (payload : BitVec 56) (encoded : wire = Value.pack payload 11) :
      SignedWire objects wire (ScalarCodec.extendSmall .signed 128 payload)
  | boxed (bits : BitVec 128)
      (decoded : GuestInt256.readInt128Object objects .signed wire = .ok bits) :
    SignedWire objects wire bits

private theorem repack (wire : BitVec 64) :
    Value.pack (Value.body wire) (Value.rawTag wire) = wire := by
  exact BitVec.extractLsb'_append_extractLsb'

private theorem signed_wire_from_decoded (objects : GuestObjects.Table) (wire : BitVec 64)
    (bits : BitVec 128) (decoded : GuestInt256.decode objects wire = .ok (.int128 .signed bits)) :
    SignedWire objects wire bits := by
  unfold GuestInt256.decode at decoded
  split at decoded
  case h_12 _ tag =>
    have rawTag : Value.rawTag wire = 11 := BitVec.eq_of_toNat_eq tag
    have exactBits := (RuntimeVal.int128.inj (Except.ok.inj decoded)).2
    subst bits
    exact .inline (Value.body wire) (by rw [← rawTag]; exact (repack wire).symm)
  case h_23 =>
    cases read : GuestInt256.readInt128Object objects .signed wire with
    | error _ => simp [read, Except.map] at decoded
    | ok amount =>
      have exactBits : amount = bits := by simpa [read, Except.map] using decoded
      exact .boxed bits (exactBits ▸ read)
  case h_29 =>
    unfold GuestObjects.readAddress at decoded
    cases found : GuestObjects.lookup objects wire <;>
      simp only [found, Bind.bind, Except.bind] at decoded
    · contradiction
    · split at decoded <;> simp_all [Pure.pure, Except.pure]
  case h_30 =>
    unfold GuestObjects.readMuxedAddress at decoded
    cases found : GuestObjects.lookup objects wire <;>
      simp only [found, Bind.bind, Except.bind] at decoded
    · contradiction
    · split at decoded <;> simp_all [Pure.pure, Except.pure]
  all_goals
    first
    | solve | simp at decoded
    | solve | split at decoded <;> simp at decoded
    | solve | dsimp only at decoded; split at decoded <;> simp at decoded
    | solve | unfold Except.map at decoded; split at decoded <;> simp at decoded

private theorem read_tag {objects : GuestObjects.Table} {wire : BitVec 64} {bits : BitVec 128}
    (typed : GuestInt256.readInt128Object objects .signed wire = .ok bits) :
    Value.rawTag wire = 69 := by
  by_cases tag : Value.rawTag wire = 69
  · exact tag
  · have notTag : (Value.rawTag wire != ScalarCodec.int128ObjectTag .signed) = true :=
      bne_iff_ne.mpr tag
    unfold GuestInt256.readInt128Object at typed
    simp [notTag, Bind.bind, Except.bind] at typed

/-- Execute the entire loaded Controller signed-amount decoder from its call. On
both representations it stores the exact two signed limbs and zero status,
retains Host state, and returns to the original guest frame. -/
theorem loaded_signed_decoder_call_at {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (index highImportIndex lowImportIndex : Nat)
    (shape : signedDecoderCheckedAt pool.core index highImportIndex lowImportIndex = true)
    (linkedHost : VM.Host GuestLedger.State) (replies : LimbReplies linkedHost)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (memory : MemoryState)
    (output : BitVec 32) (wire : BitVec 64) (bits : BitVec 128)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call index :: rest)
    (stack : state.frame.stack = .i64 wire :: .i32 output :: tail)
    (localRoom : 4 ≤ limits.locals)
    (visible : state.inst.memory = some memory) (range : output.toNat + 32 ≤ memory.bytes.size)
    (typed : GuestInt256.decode state.host.objects wire = .ok (.int128 .signed bits)) :
    ∃ hi lo first second final,
      ScalarCodec.obj_from_i128_pieces hi lo = bits ∧
      Memory.store memory.bytes output 24 8 hi = .ok first ∧
      Memory.store first output 16 8 lo = .ok second ∧
      Memory.store second output 0 8 (0#64) = .ok final ∧
      VM.Advances (VM.step pool.core linkedHost limits) state
        (frame (withBytes state memory final) state.frame.locals rest tail) := by
  let step := VM.step pool.core linkedHost limits
  obtain ⟨highIndex, lowIndex, highFound, lowFound, highSig, lowSig, defined, sig⟩ :=
    of_decide_eq_true (Bool.and_eq_true_iff.mp shape).1
  have highType : VM.functionType pool.core highImportIndex = .ok limbType := by
    cases h : VM.functionType pool.core highImportIndex <;> simp_all [Except.toOption]
  have lowType : VM.functionType pool.core lowImportIndex = .ok limbType := by
    cases h : VM.functionType pool.core lowImportIndex <;> simp_all [Except.toOption]
  have signature : VM.functionType pool.core index = .ok decoderType := by
    cases h : VM.functionType pool.core index <;> simp_all [Except.toOption]
  obtain ⟨fn, found, localTypes, body⟩ := signed_decoder_shape_at shape
  have entered := enters_decoder index highImportIndex lowImportIndex pool.core linkedHost limits state output wire tail rest
    defined signature fn found localTypes body localRoom
  have actual : frame state state.frame.locals (.call index :: rest) (.i64 wire :: .i32 output :: tail) = state := by
    simp only [ReceiptSubtraction.frame, ← code, ← stack]
  have enters : step state = .next (addFrame highImportIndex lowImportIndex state output wire rest tail) := actual ▸ entered
  cases signed_wire_from_decoded state.host.objects wire bits typed with
  | inline payload canonical =>
    subst wire
    let wire := Value.pack payload 11
    let active := addFrame highImportIndex lowImportIndex state output wire rest tail
    let inner := replaceLabels active [ifLabel highImportIndex lowImportIndex output, innerLabel output, middleLabel output, outerLabel output]
    have tag : (Value.rawTag wire).setWidth 32 = 11 := by simp [wire]
    have tested := decoder_tag_steps highImportIndex lowImportIndex pool.core linkedHost limits state output wire rest tail 11 tag
    let locals := localsOf output wire 11 0
    let decision := frame (replaceLabels active [innerLabel output, middleLabel output, outerLabel output])
      locals (preDecision highImportIndex lowImportIndex) [.i32 (Integer.evalRel .ne 11#32 69#32), .i32 output]
    let enteredSmall := frame inner locals smallPath [.i32 output]
    have intoSmall : step decision = .next enteredSmall := by
      have h := VM.if_step pool.core linkedHost limits decision none smallPath [] (objectPath highImportIndex lowImportIndex)
      simpa [step, decision, enteredSmall, inner, ifLabel, replaceLabels, preDecision,
        ReceiptSubtraction.frame, Integer.evalRel] using h
    let tagCheck := frame inner locals (.brIf 2 :: smallStores ++ [Instr.br 1]) [.i32 0, .i32 output]
    let comparison := frame inner locals
      (.numeric (.rel .i32 .ne) :: .brIf 2 :: smallStores ++ [Instr.br 1])
      [.i32 11, .i32 11, .i32 output]
    have putsOperands : VM.Advances step enteredSmall comparison := .next rfl (.next rfl .refl)
    have matchesTag : step comparison = .next tagCheck := rfl
    have compares := VM.Advances.next intoSmall (putsOperands.trans (.next matchesTag .refl))
    have accepted : step tagCheck = .next (frame inner locals (smallStores ++ [Instr.br 1]) [.i32 output]) := by
      have h := VM.branch_if_step pool.core linkedHost limits tagCheck 2 (smallStores ++ [Instr.br 1])
      simpa [step, tagCheck, ReceiptSubtraction.frame] using h
    have choose := compares.trans (.next accepted .refl)
    obtain ⟨first, second, high, low, limbSteps⟩ := inline_stores pool.core linkedHost limits
      inner memory output wire [.i32 output] [Instr.br 1] 11 0 visible range
    have exact := signed_small_decoder_limbs payload
    let after := frame (replaceLabels (withBytes active memory second) [middleLabel output, outerLabel output])
      locals successFlag [.i32 output]
    have leaves : step (frame (withBytes inner memory second) locals [.br 1] [.i32 output]) =
        .next after := rfl
    have size : second.size = memory.bytes.size := (Memory.store_spec low).1.trans (Memory.store_spec high).1
    obtain ⟨final, status, returns⟩ := finish_decoder highImportIndex lowImportIndex pool.core linkedHost limits state
      output wire rest tail memory second locals (by rw [size]; omega)
    exact ⟨wire.sshiftRight 63, wire.sshiftRight 8, first, second, final, exact, high, low, status,
      .next enters (tested.trans (choose.trans (limbSteps.trans (.next leaves returns))))⟩
  | boxed bits decoded =>
    let active := addFrame highImportIndex lowImportIndex state output wire rest tail
    let inner := replaceLabels active [innerLabel output, middleLabel output, outerLabel output]
    have tag : (Value.rawTag wire).setWidth 32 = 69 := by
      rw [read_tag decoded]
      rfl
    have tested := decoder_tag_steps highImportIndex lowImportIndex pool.core linkedHost limits state output wire rest tail 69 tag
    let locals := localsOf output wire 69 0
    let skipped := frame (replaceLabels active [ifLabel highImportIndex lowImportIndex output, innerLabel output, middleLabel output, outerLabel output])
      locals [] [.i32 output]
    let decision := frame inner locals (preDecision highImportIndex lowImportIndex) [.i32 (Integer.evalRel .ne 69#32 69#32), .i32 output]
    have skip : step decision = .next skipped := by
      have h := VM.if_step pool.core linkedHost limits decision none smallPath [] (objectPath highImportIndex lowImportIndex)
      simpa [step, decision, skipped, inner, ifLabel, preDecision, replaceLabels,
        ReceiptSubtraction.frame, Integer.evalRel] using h
    have ended : step skipped = .next (frame inner locals (objectPath highImportIndex lowImportIndex) [.i32 output]) := by
      have h := VM.end_label_step pool.core linkedHost limits skipped (ifLabel highImportIndex lowImportIndex output)
        [innerLabel output, middleLabel output, outerLabel output] rfl
      simpa [step, skipped, inner, ifLabel, replaceLabels, ReceiptSubtraction.frame] using h
    have choose := VM.Advances.next skip (.next ended .refl)
    obtain ⟨first, second, high, low, exact, limbSteps⟩ := object_cash_limbs_at pool
      highImportIndex lowImportIndex highIndex lowIndex highFound lowFound highType lowType linkedHost replies
      limits inner memory output wire bits 0 [.i32 output] visible range decoded
    let finishedLocals := localsOf output (ScalarCodec.obj_to_i128_lo64 bits) 69
      (ScalarCodec.obj_to_i128_hi64 bits)
    let after := frame (replaceLabels (withBytes active memory second) [middleLabel output, outerLabel output])
      finishedLocals successFlag [.i32 output]
    let endInner := frame (withBytes inner memory second) finishedLocals [] [.i32 output]
    have leaves : step endInner = .next after := by
      have h := VM.end_label_step pool.core linkedHost limits endInner (innerLabel output)
        [middleLabel output, outerLabel output] rfl
      simpa [step, endInner, inner, after, innerLabel, withBytes, replaceLabels,
        ReceiptSubtraction.frame] using h
    have size : second.size = memory.bytes.size := (Memory.store_spec low).1.trans (Memory.store_spec high).1
    obtain ⟨final, status, returns⟩ := finish_decoder highImportIndex lowImportIndex pool.core linkedHost limits state
      output wire rest tail memory second finishedLocals (by rw [size]; omega)
    exact ⟨_, _, first, second, final, exact, high, low, status,
      .next enters (tested.trans (choose.trans (limbSteps.trans (.next leaves returns))))⟩


theorem loaded_signed_decoder_call {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : wholeChecked pool.core = true) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (memory : MemoryState)
    (output : BitVec 32) (wire : BitVec 64) (bits : BitVec 128)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call 183 :: rest)
    (stack : state.frame.stack = .i64 wire :: .i32 output :: tail)
    (localRoom : 4 ≤ limits.locals)
    (visible : state.inst.memory = some memory) (range : output.toNat + 32 ≤ memory.bytes.size)
    (typed : GuestInt256.decode state.host.objects wire = .ok (.int128 .signed bits)) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    ∃ hi lo first second final,
      ScalarCodec.obj_from_i128_pieces hi lo = bits ∧
      Memory.store memory.bytes output 24 8 hi = .ok first ∧
      Memory.store first output 16 8 lo = .ok second ∧
      Memory.store second output 0 8 (0#64) = .ok final ∧
      VM.Advances (VM.step pool.core linkedHost limits) state
        (frame (withBytes state memory final) state.frame.locals rest tail) := by
  obtain ⟨imports, body⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨branches, loc⟩ := Bool.and_eq_true_iff.mp imports
  obtain ⟨lo, hf, lf, ht, lt, mem⟩ := of_decide_eq_true (Bool.and_eq_true_iff.mp branches).1
  obtain ⟨d, ty⟩ := of_decide_eq_true loc
  have shared : signedDecoderCheckedAt pool.core 183 43 44 = true := by
    unfold signedDecoderCheckedAt
    rw [Bool.and_eq_true]
    exact ⟨decide_eq_true ⟨by omega, lo, hf, lf, ht, lt, d, ty⟩, body⟩
  exact loaded_signed_decoder_call_at pool 183 43 44 shared
    (LinkedLedger.contractFrameHost 28 pool.core ctx nested)
    (fun st memView high word => limb_reply pool.core ctx nested st memView high word mem) limits state memory
    output wire bits rest tail code stack localRoom visible range typed


end LendingRepay.SacBalanceDecoder

#audit_soroban_theorem LendingRepay.SacBalanceDecoder.loaded_signed_decoder_call

#audit_soroban_theorem LendingRepay.SacBalanceDecoder.loaded_signed_decoder_call_at
