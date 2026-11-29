import ReceiptSubtraction
import SorobanLean.Host.GuestValueMemory
import SorobanLean.ProofAudit

namespace LendingSupply.ThreeWordCopy

open SorobanLean.Wasm
open SorobanLean

abbrev Word := BitVec 64

private def advanceCode (cursorIndex : Nat) : List Instr :=
  [.localGet cursorIndex, .const (.i32 8), .numeric (.bin .i32 .add), .localSet cursorIndex]

private def loadCode : Instr := .memory (.load .i64 8 false 3 0)
private def storeCode : Instr := .memory (.store .i64 8 3 0)

private def destinationCode (cursorIndex baseIndex : Nat) : List Instr :=
  [.localGet baseIndex, .const (.i32 24), .numeric (.bin .i32 .add), .localGet cursorIndex,
    .numeric (.bin .i32 .add)]

private def addressCode (cursorIndex baseIndex : Nat) : List Instr :=
  destinationCode cursorIndex baseIndex ++
    [.localGet cursorIndex, .localGet baseIndex, .numeric (.bin .i32 .add)]

private def wordBody (cursorIndex baseIndex : Nat) : List Instr :=
  addressCode cursorIndex baseIndex ++ loadCode :: storeCode :: advanceCode cursorIndex ++ [.br 1]

private def loopBody (cursorIndex baseIndex : Nat) : List Instr :=
  [.localGet cursorIndex, .const (.i32 24), .numeric (.rel .i32 .ne),
    .ite none (wordBody cursorIndex baseIndex) []]

/-- The exact decoded copy loop, parameterized by its cursor and scratch-base locals. -/
def loopInstr (cursorIndex baseIndex : Nat) : Instr := .loop none (loopBody cursorIndex baseIndex)

private def backEdge : List Instr → Bool
  | [.br 1] => true
  | _ => false

private theorem checked_back_edge {code : List Instr} (checked : backEdge code = true) :
    code = [.br 1] := by
  unfold backEdge at checked
  split at checked
  · rfl
  · contradiction

/-- Check the complete loop at the head of a decoded continuation. -/
def loopChecked (cursorIndex baseIndex : Nat) : List Instr → Bool
  | .loop none [.localGet cursor, .const (.i32 last), .numeric (.rel .i32 .ne), .ite none body []] :: _ =>
    let flat := addressCode cursorIndex baseIndex ++ loadCode :: storeCode :: advanceCode cursorIndex
    decide (cursor = cursorIndex ∧ last = 24) && ReceiptSubtraction.checksPrefix flat body &&
      backEdge (body.drop flat.length)
  | _ => false

theorem checked_loop {cursorIndex baseIndex : Nat} {code : List Instr}
    (checked : loopChecked cursorIndex baseIndex code = true) :
    ∃ tail, code = loopInstr cursorIndex baseIndex :: tail := by
  unfold loopChecked at checked
  split at checked
  · rename_i _ cursor last body tail
    obtain ⟨⟨values, front⟩, edge⟩ :=
      (Bool.and_eq_true_iff.mp checked).imp_left Bool.and_eq_true_iff.mp
    obtain ⟨rfl, rfl⟩ := of_decide_eq_true values
    obtain ⟨rest, bodyIs⟩ := ReceiptSubtraction.checked_has_prefix front
    rw [bodyIs, List.drop_left] at edge
    simp only [checked_back_edge edge] at bodyIs
    exact ⟨tail, by simp [loopInstr, loopBody, wordBody, bodyIs, List.append_assoc]⟩
  · contradiction

private def copyFrame (state : VM.State σ) (cursorIndex : Nat) (cursor : BitVec 32)
    (code : List Instr) (stack : List Value) (labels : List VM.Label) : VM.State σ :=
  let locals := state.frame.locals.setIfInBounds cursorIndex (.i32 cursor)
  { state with frame := { state.frame with code, stack, locals, labels } }

private def loopLabel (cursorIndex baseIndex : Nat) (tail : List Instr) : VM.Label :=
  ⟨.loop (loopBody cursorIndex baseIndex), none, [], tail⟩

private def branchLabel : VM.Label := ⟨.block, none, [], []⟩

private def loopFrame (state : VM.State σ) (cursorIndex baseIndex : Nat)
    (cursor : BitVec 32) (tail : List Instr) : VM.State σ :=
  copyFrame state cursorIndex cursor (loopBody cursorIndex baseIndex) []
    (loopLabel cursorIndex baseIndex tail :: state.frame.labels)

private theorem get_local (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex : Nat) (cursor : BitVec 32)
    {i : Nat} {value : Value}
    (lookup : (state.frame.locals.setIfInBounds cursorIndex (.i32 cursor))[i]? = some value)
    (rest : List Instr) (stack : List Value) (labels : List VM.Label) :
    VM.step wasm guestHost limits (copyFrame state cursorIndex cursor (.localGet i :: rest) stack labels) =
      .next (copyFrame state cursorIndex cursor rest (value :: stack) labels) := by
  simpa [copyFrame, lookup] using
    VM.local_get_step wasm guestHost limits (copyFrame state cursorIndex cursor rest stack labels) rest i

private theorem set_cursor (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex : Nat) (cursor next : BitVec 32)
    (valid : cursorIndex < state.frame.locals.size) (rest : List Instr) (labels : List VM.Label) :
    VM.step wasm guestHost limits (copyFrame state cursorIndex cursor (.localSet cursorIndex :: rest)
      [.i32 next] labels) = .next (copyFrame state cursorIndex next rest [] labels) := by
  simpa [copyFrame, valid, Value.type] using
    VM.local_write_step wasm guestHost limits (copyFrame state cursorIndex cursor rest [.i32 next] labels)
      rest cursorIndex false

private theorem memory_update_eq (memory written : MemoryState)
    (limit : written.maxPages = memory.maxPages) :
    ({ memory with bytes := written.bytes } : MemoryState) = written := by
  cases memory
  cases written
  simp_all

private theorem store_in_copy_frame (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex : Nat) (cursor address : BitVec 32) (word : Word)
    (rest : List Instr) (labels : List VM.Label) (memory written : MemoryState)
    (visible : state.inst.memory = some memory) (sameLimit : written.maxPages = memory.maxPages)
    (stored : Memory.store memory.bytes address 0 8 word = .ok written.bytes) :
    VM.step wasm guestHost limits
      (copyFrame state cursorIndex cursor (storeCode :: rest) [.i64 word, .i32 address] labels) =
      .next (copyFrame { state with inst := { state.inst with memory := some written } }
        cursorIndex cursor rest [] labels) := by
  have wrote := ReceiptSubtraction.step_store_i64 wasm guestHost limits
    (copyFrame state cursorIndex cursor [] [] labels) memory address 0 word written.bytes rest visible stored
  rw [memory_update_eq memory written sameLimit] at wrote
  exact wrote

private theorem copy_word (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex baseIndex : Nat) (cursor base : BitVec 32)
    (valid : cursorIndex < state.frame.locals.size) (distinct : cursorIndex ≠ baseIndex)
    (baseLocal : state.frame.locals[baseIndex]? = some (.i32 base))
    (more : cursor ≠ 24) (tail : List Instr) (memory written : MemoryState) (word : Word)
    (visible : state.inst.memory = some memory) (sameLimit : written.maxPages = memory.maxPages)
    (loaded : Memory.loadU 64 8 memory.bytes (cursor + base) 0 = .ok word)
    (stored : Memory.store memory.bytes (base + 24 + cursor) 0 8 word = .ok written.bytes) :
    let updated := { state with inst := { state.inst with memory := some written } }
    VM.Advances (VM.step wasm guestHost limits) (loopFrame state cursorIndex baseIndex cursor tail)
      (loopFrame updated cursorIndex baseIndex (cursor + 8) tail) := by
  dsimp only
  let step := VM.step wasm guestHost limits
  let loopLabels := loopLabel cursorIndex baseIndex tail :: state.frame.labels
  let bodyLabels := branchLabel :: loopLabels
  let body := wordBody cursorIndex baseIndex
  let testCode := Instr.ite none body []
  let initial := loopFrame state cursorIndex baseIndex cursor tail
  let withCode := copyFrame state cursorIndex cursor
  have cursorFound : (state.frame.locals.setIfInBounds cursorIndex (.i32 cursor))[cursorIndex]? =
      some (.i32 cursor) := Array.getElem?_setIfInBounds_self_of_lt valid
  have baseFound : (state.frame.locals.setIfInBounds cursorIndex (.i32 cursor))[baseIndex]? =
      some (.i32 base) := (Array.getElem?_setIfInBounds_ne distinct).trans baseLocal
  have getCursor := get_local wasm guestHost limits state cursorIndex cursor cursorFound
  have getBase := get_local wasm guestHost limits state cursorIndex cursor baseFound
  have flag : Integer.evalRel .ne cursor 24 = 1 := by
    have nonzero : (cursor != (24 : BitVec 32)) = true := bne_iff_ne.mpr more
    simp only [Integer.evalRel, nonzero]
    rfl
  have compare : step (withCode [.numeric (.rel .i32 .ne), testCode] [.i32 24, .i32 cursor] loopLabels) =
      .next (withCode [testCode] [.i32 1] loopLabels) := by
    change VM.Step.next (withCode [testCode] [.i32 (Integer.evalRel .ne cursor 24)] loopLabels) = _
    rw [flag]
  have enters : VM.Advances step initial (withCode body [] bodyLabels) :=
    .next (getCursor _ _ _) (.next rfl (.next compare (.next rfl .refl)))
  let sourceAddress := cursor + base
  let destAddress := base + 24 + cursor
  let continuation := advanceCode cursorIndex ++ [.br 1]
  let atStoreCode := storeCode :: continuation
  let atLoad := withCode (loadCode :: atStoreCode) [.i32 sourceAddress, .i32 destAddress] bodyLabels
  have addresses : VM.Advances step (withCode body [] bodyLabels) atLoad :=
    .next (getBase _ _ _) (.next rfl (.next rfl (.next (getCursor _ _ _) (.next rfl
      (.next (getCursor _ _ _) (.next (getBase _ _ _) (.next rfl .refl)))))))
  let atStore := withCode atStoreCode [.i64 word, .i32 destAddress] bodyLabels
  have didLoad : step atLoad = .next atStore :=
    ReceiptSubtraction.step_load_i64 wasm guestHost limits (withCode [] [] bodyLabels)
      memory sourceAddress 0 word [.i32 destAddress] atStoreCode visible loaded
  let updated := { state with inst := { state.inst with memory := some written } }
  let afterStore := copyFrame updated cursorIndex cursor continuation [] bodyLabels
  have didStore : step atStore = .next afterStore :=
    store_in_copy_frame wasm guestHost limits state cursorIndex cursor destAddress word
      continuation bodyLabels memory written visible sameLimit stored
  have getUpdated := get_local wasm guestHost limits updated cursorIndex cursor cursorFound
  have putCursor := set_cursor wasm guestHost limits updated cursorIndex cursor (cursor + 8) valid
  have again : VM.Advances step afterStore (loopFrame updated cursorIndex baseIndex (cursor + 8) tail) :=
    .next (getUpdated _ _ _) (.next rfl (.next rfl (.next (putCursor _ _) (.next rfl .refl))))
  exact enters.trans (addresses.trans (.next didLoad (.next didStore again)))

private theorem finish_loop (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex baseIndex : Nat) (valid : cursorIndex < state.frame.locals.size)
    (tail : List Instr) :
    VM.Advances (VM.step wasm guestHost limits) (loopFrame state cursorIndex baseIndex 24 tail)
      (copyFrame state cursorIndex 24 tail [] state.frame.labels) :=
  let lookup := Array.getElem?_setIfInBounds_self_of_lt (a := Value.i32 (24#32)) valid
  .next (get_local wasm guestHost limits state cursorIndex 24 lookup _ _ _)
    (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))

def scratchWord (memory : MemoryState) (address : Nat) : Word :=
  BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes memory.bytes address 8))

def putScratchWord (memory : MemoryState) (address : Nat) (word : Word) : MemoryState :=
  Host.GuestValueMemory.writeWords memory address [word]

theorem scratch_size (memory : MemoryState) (address : Nat) (word : Word) :
    (putScratchWord memory address word).bytes.size = memory.bytes.size :=
  Host.GuestValueMemory.write_words_size _ _ _

theorem scratch_words (memory : MemoryState) (start : Nat)
    (bounds : start + 24 ≤ memory.bytes.size) (range : start + 24 < 2^32) :
    Host.GuestValueMemory.readWords (some memory) start 3 =
      .ok [scratchWord memory start, scratchWord memory (start + 8), scratchWord memory (start + 16)] := by
  have available : Host.GuestValueMemory.checkRange (some memory) start 3 = .ok memory := by
    simp [Host.GuestValueMemory.checkRange, Nat.not_le_of_lt range, Nat.not_lt.mpr bounds]
  simp only [Host.GuestValueMemory.readWords, available, Bind.bind, Except.bind, Pure.pure, Except.pure]
  rfl

private theorem read_bytes_around_write (memory : Memory.LinearMemory)
    (readStart writeStart : Nat) (bytes : List Memory.Byte)
    (bounds : readStart + 8 ≤ memory.size)
    (disjoint : readStart + 8 ≤ writeStart ∨ writeStart + bytes.length ≤ readStart) :
    Memory.readBytes (Memory.writeBytes memory writeStart bytes) readStart 8 =
      Memory.readBytes memory readStart 8 := by
  have afterBounds : readStart + 8 ≤ (Memory.writeBytes memory writeStart bytes).size := by
    simpa only [Memory.writeBytes_size] using bounds
  apply List.ext_getElem?
  intro i
  by_cases inside : i < 8
  · rw [Memory.readBytes_get afterBounds inside, Memory.readBytes_get bounds inside]
    exact Memory.writeBytes_outside memory bytes (by omega)
  · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length afterBounds]; omega),
      List.getElem?_eq_none (by rw [Memory.readBytes_length bounds]; omega)]

theorem scratch_word_preserved (memory : MemoryState) (readAt writeAt : Nat) (word : Word)
    (bounds : readAt + 8 ≤ memory.bytes.size)
    (disjoint : readAt + 8 ≤ writeAt ∨ writeAt + 8 ≤ readAt) :
    scratchWord (putScratchWord memory writeAt word) readAt = scratchWord memory readAt := by
  unfold scratchWord putScratchWord Host.GuestValueMemory.writeWords
  simp only
  rw [read_bytes_around_write memory.bytes readAt writeAt _ bounds]
  simpa only [Host.GuestValueMemory.encode_words_length, List.length_singleton, Nat.mul_one] using disjoint

theorem scratch_word_written (memory : MemoryState) (address : Nat) (word : Word)
    (bounds : address + 8 ≤ memory.bytes.size) :
    scratchWord (putScratchWord memory address word) address = word := by
  have bytes := Host.GuestValueMemory.write_words_snapshot memory address [word] bounds
  unfold scratchWord putScratchWord
  rw [show 8 = 8 * [word].length from rfl, bytes]
  change BitVec.ofNat 64 (Memory.assembleLE (Memory.disassembleLE word.toNat 8)) = word
  rw [Memory.assemble_disassemble]
  simp [Nat.mod_eq_of_lt (show word.toNat < 256^8 from word.isLt)]

private theorem scratch_addresses (base cursor : BitVec 32) (offset : cursor.toNat ≤ 16)
    (range : base.toNat + 48 < 2^32) :
    (cursor + base).toNat = base.toNat + cursor.toNat ∧
    (base + 24).toNat = base.toNat + 24 ∧
    (base + 24 + cursor).toNat = base.toNat + 24 + cursor.toNat := by
  have first : base.toNat + 24 < 2^32 := by omega
  have start : (base + 24).toNat = base.toNat + 24 := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt first
  refine ⟨?_, start, ?_⟩
  · rw [BitVec.toNat_add, Nat.mod_eq_of_lt (by omega)]
    omega
  · rw [BitVec.toNat_add, start, Nat.mod_eq_of_lt (by omega)]

private theorem scratch_store (memory : MemoryState) (base cursor : BitVec 32) (word : Word)
    (offset : cursor.toNat ≤ 16) (range : base.toNat + 48 < 2^32)
    (bounds : base.toNat + 48 ≤ memory.bytes.size) :
    Memory.store memory.bytes (base + 24 + cursor) 0 8 word =
      .ok (putScratchWord memory (base.toNat + 24 + cursor.toNat) word).bytes := by
  have writeAt := (scratch_addresses base cursor offset range).2.2
  have fits : base.toNat + 24 + cursor.toNat + 8 ≤ memory.bytes.size := by omega
  unfold Memory.store
  simp only [Memory.effectiveAddress, writeAt, show (0 : BitVec 32).toNat = 0 from rfl, Nat.add_zero,
    ite_eq_left fits, putScratchWord, Host.GuestValueMemory.writeWords,
    Host.GuestValueMemory.encodeWords, List.flatMap_cons, List.flatMap_nil, List.append_nil]

set_option maxHeartbeats 1200000 in
private theorem copy_bounded_word (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (cursorIndex baseIndex : Nat) (base : BitVec 32)
    (valid : cursorIndex < state.frame.locals.size) (distinct : cursorIndex ≠ baseIndex)
    (baseLocal : state.frame.locals[baseIndex]? = some (.i32 base))
    (cursor : BitVec 32) (offset : cursor.toNat ≤ 16) (tail : List Instr)
    (memory : MemoryState) (word : Word) (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 48 ≤ memory.bytes.size)
    (range : base.toNat + 48 < 2^32)
    (source : scratchWord memory (base.toNat + cursor.toNat) = word) :
    let written := putScratchWord memory (base.toNat + 24 + cursor.toNat) word
    let updated := { state with inst := { state.inst with memory := some written } }
    VM.Advances (VM.step wasm guestHost limits)
      (loopFrame state cursorIndex baseIndex cursor tail)
      (loopFrame updated cursorIndex baseIndex (cursor + 8) tail) := by
  have readAt := (scratch_addresses base cursor offset range).1
  have fitsRead : base.toNat + cursor.toNat + 8 ≤ memory.bytes.size := by omega
  have loaded : Memory.loadU 64 8 memory.bytes (cursor + base) 0 = .ok word := by
    unfold Memory.loadU Memory.load
    simp only [Memory.effectiveAddress, readAt, show (0 : BitVec 32).toNat = 0 from rfl, Nat.add_zero,
      ite_eq_left fitsRead, Except.map, BitVec.setWidth_eq]
    exact congrArg Except.ok source
  let written := putScratchWord memory (base.toNat + 24 + cursor.toNat) word
  have stored := scratch_store memory base cursor word offset range bounds
  have more : cursor ≠ 24 := by
    intro h
    rw [h, show (24 : BitVec 32).toNat = 24 from rfl] at offset
    omega
  have pageLimit : written.maxPages = memory.maxPages := by
    simp only [written, putScratchWord, Host.GuestValueMemory.writeWords]
  exact copy_word wasm guestHost limits state cursorIndex baseIndex cursor base valid distinct baseLocal
    more tail memory written word
    visible pageLimit loaded stored

private theorem initial_cursor {locals : Array Value} {cursorIndex : Nat}
    (cursorLocal : locals[cursorIndex]? = some (.i32 0)) :
    cursorIndex < locals.size ∧ locals.setIfInBounds cursorIndex (.i32 0) = locals := by
  have valid : cursorIndex < locals.size := by
    by_cases inside : cursorIndex < locals.size
    · exact inside
    · rw [Array.getElem?_eq_none (by omega)] at cursorLocal
      contradiction
  refine ⟨valid, Array.ext_getElem? ?_⟩
  intro i
  by_cases same : cursorIndex = i
  · subst i
    rw [Array.getElem?_setIfInBounds_self_of_lt valid, cursorLocal]
  · exact Array.getElem?_setIfInBounds_ne same

/-- Execute the exact three-word Wasm scratch copy. The source stays available
while the three adjacent words are copied into the destination. The loop
resumes at `tail` with its cursor at 24, preserving every other local and the
remaining VM state except for the destination memory writes. -/
theorem copies_three_words (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex baseIndex : Nat) (base : BitVec 32) (tail : List Instr)
    (memory : MemoryState) (first second third : Word)
    (code : state.frame.code = loopInstr cursorIndex baseIndex :: tail)
    (emptyStack : state.frame.stack = [])
    (cursorLocal : state.frame.locals[cursorIndex]? = some (.i32 0))
    (baseLocal : state.frame.locals[baseIndex]? = some (.i32 base))
    (distinct : cursorIndex ≠ baseIndex) (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 48 ≤ memory.bytes.size) (range : base.toNat + 48 < 2^32)
    (words : Host.GuestValueMemory.readWords (some memory) base.toNat 3 = .ok [first, second, third]) :
    ∃ written,
      Host.GuestValueMemory.readWords (some written) (base + 24).toNat 3 = .ok [first, second, third] ∧
      VM.Advances (VM.step wasm guestHost limits) state
        { state with
          inst := { state.inst with memory := some written }
          frame := { state.frame with
            code := tail
            locals := state.frame.locals.setIfInBounds cursorIndex (.i32 24) } } := by
  obtain ⟨valid, unchanged⟩ := initial_cursor cursorLocal
  let source := base.toNat
  let to := source + 24
  let afterFirst := putScratchWord memory to first
  let afterSecond := putScratchWord afterFirst (to + 8) second
  let written := putScratchWord afterSecond (to + 16) third
  have afterFirstSize : afterFirst.bytes.size = memory.bytes.size := scratch_size ..
  have afterSecondSize : afterSecond.bytes.size = memory.bytes.size := (scratch_size ..).trans afterFirstSize
  have finalSize : written.bytes.size = memory.bytes.size := (scratch_size ..).trans afterSecondSize
  have reads := scratch_words memory source (by change source + 24 ≤ _; omega)
    (by change source + 24 < _; omega)
  have initial := Except.ok.inj (reads.symm.trans words)
  have firstAtBase : scratchWord memory source = first := List.cons.inj initial |>.1
  have secondAtBase : scratchWord memory (source + 8) = second :=
    List.cons.inj (List.cons.inj initial).2 |>.1
  have thirdAtBase : scratchWord memory (source + 16) = third :=
    List.cons.inj (List.cons.inj (List.cons.inj initial).2).2 |>.1
  have sourceSecond : scratchWord afterFirst (source + 8) = second :=
    (scratch_word_preserved memory (source + 8) to first (by omega) (.inl (by omega))).trans secondAtBase
  have sourceThird : scratchWord afterSecond (source + 16) = third :=
    (scratch_word_preserved afterFirst (source + 16) (to + 8) second (by omega) (.inl (by omega))).trans
      ((scratch_word_preserved memory (source + 16) to first (by omega)
        (.inl (by omega))).trans thirdAtBase)
  have destFirst : scratchWord written to = first :=
    (scratch_word_preserved afterSecond to (to + 16) third (by omega) (.inl (by omega))).trans
      ((scratch_word_preserved afterFirst to (to + 8) second (by omega)
        (.inl (by omega))).trans (scratch_word_written memory to first (by omega)))
  have destSecond : scratchWord written (to + 8) = second :=
    (scratch_word_preserved afterSecond (to + 8) (to + 16) third
      (by omega) (.inl (by omega))).trans (scratch_word_written afterFirst (to + 8) second (by omega))
  have destThird : scratchWord written (to + 16) = third :=
    scratch_word_written afterSecond (to + 16) third (by omega)
  have destAddress : (base + 24).toNat = to :=
    (scratch_addresses base 0 (by decide) range).2.1
  have destWords : Host.GuestValueMemory.readWords (some written) (base + 24).toNat 3 =
      .ok [first, second, third] := by
    rw [destAddress, scratch_words written to (by omega) (by omega), destFirst, destSecond, destThird]
  let after (memory : MemoryState) := { state with inst := { state.inst with memory := some memory } }
  have stepFirst := copy_bounded_word wasm guestHost limits state cursorIndex baseIndex
    base valid distinct baseLocal 0 (by decide) tail memory first visible bounds range
    (by simpa using firstAtBase)
  have stepSecond := copy_bounded_word wasm guestHost limits (after afterFirst) cursorIndex baseIndex
    base valid distinct baseLocal 8 (by decide) tail afterFirst second rfl (by omega) range sourceSecond
  have stepThird := copy_bounded_word wasm guestHost limits (after afterSecond) cursorIndex baseIndex
    base valid distinct baseLocal 16 (by decide) tail afterSecond third rfl (by omega) range sourceThird
  have began : VM.step wasm guestHost limits
      (copyFrame state cursorIndex 0 (loopInstr cursorIndex baseIndex :: tail) [] state.frame.labels) =
      .next (loopFrame state cursorIndex baseIndex 0 tail) := rfl
  have start : copyFrame state cursorIndex 0 (loopInstr cursorIndex baseIndex :: tail) [] state.frame.labels =
      state := by
    simp only [copyFrame, unchanged, ← code, ← emptyStack]
  have trace := VM.Advances.next began (stepFirst.trans (stepSecond.trans (stepThird.trans
    (finish_loop wasm guestHost limits (after written) cursorIndex baseIndex valid tail))))
  rw [start] at trace
  refine ⟨written, destWords, ?_⟩
  simpa only [after, copyFrame, ← emptyStack] using trace

private def initializeWordFlat (cursorIndex baseIndex : Nat) : List Instr :=
  destinationCode cursorIndex baseIndex ++ .const (.i64 2) :: storeCode :: advanceCode cursorIndex

private def initializeWord (cursorIndex baseIndex : Nat) : List Instr :=
  initializeWordFlat cursorIndex baseIndex ++ [.br 1]

private def resetCursor (cursorIndex baseIndex : Nat) (copyTail : List Instr) : List Instr :=
  .const (.i32 0) :: .localSet cursorIndex :: loopInstr cursorIndex baseIndex :: copyTail

private def initBody (cursorIndex baseIndex : Nat) (result : Option ValType)
    (copyTail : List Instr) : List Instr :=
  [.localGet cursorIndex, .const (.i32 24), .numeric (.rel .i32 .eq),
    .ite result (resetCursor cursorIndex baseIndex copyTail) (initializeWord cursorIndex baseIndex)]

/-- Outer loop that initializes three destination words to the Void Val. -/
def initLoopInstr (cursorIndex baseIndex : Nat) (result : Option ValType) (copyTail : List Instr) : Instr :=
  .loop result (initBody cursorIndex baseIndex result copyTail)

private def resetChecked (cursorIndex baseIndex : Nat) : List Instr → Bool
  | .const (.i32 initial) :: .localSet cursor :: copy =>
    decide (initial = 0 ∧ cursor = cursorIndex) && loopChecked cursorIndex baseIndex copy
  | _ => false

private theorem checked_reset {cursorIndex baseIndex : Nat} {code : List Instr}
    (checked : resetChecked cursorIndex baseIndex code = true) :
    ∃ copyTail, code = resetCursor cursorIndex baseIndex copyTail := by
  unfold resetChecked at checked
  split at checked
  · obtain ⟨values, copy⟩ := Bool.and_eq_true_iff.mp checked
    obtain ⟨rfl, rfl⟩ := of_decide_eq_true values
    obtain ⟨tail, rfl⟩ := checked_loop copy
    exact ⟨tail, rfl⟩
  · contradiction

/-- Check both the outer initializer and the reset and copy it enters. -/
def initLoopChecked (cursorIndex baseIndex : Nat) (result : Option ValType) : List Instr → Bool
  | .loop outer [.localGet cursor, .const (.i32 last), .numeric (.rel .i32 .eq), .ite branch yes no] :: _ =>
    let flat := initializeWordFlat cursorIndex baseIndex
    decide (outer = result ∧ branch = result ∧ cursor = cursorIndex ∧ last = 24) &&
      resetChecked cursorIndex baseIndex yes && ReceiptSubtraction.checksPrefix flat no &&
      backEdge (no.drop flat.length)
  | _ => false

theorem checked_init_loop {cursorIndex baseIndex : Nat} {result : Option ValType} {code : List Instr}
    (checked : initLoopChecked cursorIndex baseIndex result code = true) :
    ∃ copyTail outerTail, code = initLoopInstr cursorIndex baseIndex result copyTail :: outerTail := by
  unfold initLoopChecked at checked
  split at checked
  · rename_i _ outer cursor last branch yes no tail
    obtain ⟨left, edge⟩ := Bool.and_eq_true_iff.mp checked
    obtain ⟨left, front⟩ := Bool.and_eq_true_iff.mp left
    obtain ⟨values, reset⟩ := Bool.and_eq_true_iff.mp left
    obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true values
    obtain ⟨copyTail, rfl⟩ := checked_reset reset
    obtain ⟨rest, noIs⟩ := ReceiptSubtraction.checked_has_prefix front
    rw [noIs, List.drop_left] at edge
    rw [checked_back_edge edge] at noIs
    exact ⟨copyTail, tail, by simp [initLoopInstr, initBody, initializeWord, noIs]⟩
  · contradiction

private def initLabel (cursorIndex baseIndex : Nat) (result : Option ValType)
    (copyTail outerTail : List Instr) : VM.Label :=
  ⟨.loop (initBody cursorIndex baseIndex result copyTail), result, [], outerTail⟩

private def initFrame (state : VM.State σ) (cursorIndex baseIndex : Nat) (result : Option ValType)
    (cursor : BitVec 32) (copyTail outerTail : List Instr) : VM.State σ :=
  copyFrame state cursorIndex cursor (initBody cursorIndex baseIndex result copyTail) []
    (initLabel cursorIndex baseIndex result copyTail outerTail :: state.frame.labels)

/-- The active initializer labels and continuation at the inner copy entry. -/
def innerCopyEntry (state : VM.State σ) (cursorIndex baseIndex : Nat) (result : Option ValType)
    (copyTail outerTail : List Instr) (written : MemoryState) : VM.State σ :=
  { state with
    inst := { state.inst with memory := some written }
    frame := { state.frame with
      code := loopInstr cursorIndex baseIndex :: copyTail
      labels := ⟨.block, result, [], []⟩ ::
        initLabel cursorIndex baseIndex result copyTail outerTail :: state.frame.labels } }

set_option maxHeartbeats 1200000 in
private theorem initialize_bounded_word (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex baseIndex : Nat) (result : Option ValType)
    (base cursor : BitVec 32) (offset : cursor.toNat ≤ 16)
    (valid : cursorIndex < state.frame.locals.size) (distinct : cursorIndex ≠ baseIndex)
    (baseLocal : state.frame.locals[baseIndex]? = some (.i32 base))
    (copyTail outerTail : List Instr) (memory : MemoryState) (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 48 ≤ memory.bytes.size) (range : base.toNat + 48 < 2^32) :
    let written := putScratchWord memory (base.toNat + 24 + cursor.toNat) 2
    let updated := { state with inst := { state.inst with memory := some written } }
    VM.Advances (VM.step wasm guestHost limits) (initFrame state cursorIndex baseIndex result cursor copyTail outerTail)
      (initFrame updated cursorIndex baseIndex result (cursor + 8) copyTail outerTail) := by
  dsimp only
  let step := VM.step wasm guestHost limits
  let outerLabels := initLabel cursorIndex baseIndex result copyTail outerTail :: state.frame.labels
  let labels := (⟨.block, result, [], []⟩ : VM.Label) :: outerLabels
  let no := initializeWord cursorIndex baseIndex
  let branch := Instr.ite result (resetCursor cursorIndex baseIndex copyTail) no
  let withCode := copyFrame state cursorIndex cursor
  have cursorFound : (state.frame.locals.setIfInBounds cursorIndex (.i32 cursor))[cursorIndex]? =
      some (.i32 cursor) := Array.getElem?_setIfInBounds_self_of_lt valid
  have baseFound : (state.frame.locals.setIfInBounds cursorIndex (.i32 cursor))[baseIndex]? =
      some (.i32 base) := (Array.getElem?_setIfInBounds_ne distinct).trans baseLocal
  have getCursor := get_local wasm guestHost limits state cursorIndex cursor cursorFound
  have getBase := get_local wasm guestHost limits state cursorIndex cursor baseFound
  have more : cursor ≠ 24 := by
    intro h
    rw [h, show (24 : BitVec 32).toNat = 24 from rfl] at offset
    omega
  have unequal : (cursor == (24 : BitVec 32)) = false := beq_eq_false_iff_ne.mpr more
  have flag : Integer.evalRel .eq cursor 24 = 0 := by
    unfold Integer.evalRel
    rw [unequal]
    rfl
  have compare : step (withCode [.numeric (.rel .i32 .eq), branch] [.i32 24, .i32 cursor] outerLabels) =
      .next (withCode [branch] [.i32 0] outerLabels) := by
    change VM.Step.next (withCode [branch] [.i32 (Integer.evalRel .eq cursor 24)] outerLabels) = _
    rw [flag]
  have enters : VM.Advances step (initFrame state cursorIndex baseIndex result cursor copyTail outerTail)
      (withCode no [] labels) :=
    .next (getCursor _ _ _) (.next rfl (.next compare (.next rfl .refl)))
  let destination := base + 24 + cursor
  let continuation := advanceCode cursorIndex ++ [.br 1]
  let atStore := withCode (storeCode :: continuation) [.i64 2, .i32 destination] labels
  have address : VM.Advances step (withCode no [] labels) atStore :=
    .next (getBase _ _ _) (.next rfl (.next rfl (.next (getCursor _ _ _)
      (.next rfl (.next rfl .refl)))))
  let written := putScratchWord memory (base.toNat + 24 + cursor.toNat) 2
  let updated := { state with inst := { state.inst with memory := some written } }
  let afterStore := copyFrame updated cursorIndex cursor continuation [] labels
  have didStore : step atStore = .next afterStore := by
    have stored : Memory.store memory.bytes destination 0 8 (2#64) = .ok written.bytes :=
      scratch_store memory base cursor 2 offset range bounds
    have sameLimit : written.maxPages = memory.maxPages := by
      simp only [written, putScratchWord, Host.GuestValueMemory.writeWords]
    exact store_in_copy_frame wasm guestHost limits state cursorIndex cursor destination (2#64)
      continuation labels memory written visible sameLimit stored
  have getUpdated := get_local wasm guestHost limits updated cursorIndex cursor cursorFound
  have putCursor := set_cursor wasm guestHost limits updated cursorIndex cursor (cursor + 8) valid
  have again : VM.Advances step afterStore (initFrame updated cursorIndex baseIndex result (cursor + 8) copyTail outerTail) :=
    .next (getUpdated _ _ _) (.next rfl (.next rfl (.next (putCursor _ _) (.next rfl .refl))))
  exact enters.trans (address.trans (.next didStore again))

set_option maxHeartbeats 1200000 in
private theorem finish_initialization (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex baseIndex : Nat) (result : Option ValType)
    (valid : cursorIndex < state.frame.locals.size) (copyTail outerTail : List Instr) :
    VM.Advances (VM.step wasm guestHost limits) (initFrame state cursorIndex baseIndex result 24 copyTail outerTail)
      (copyFrame state cursorIndex 0 (loopInstr cursorIndex baseIndex :: copyTail) []
        (⟨.block, result, [], []⟩ :: initLabel cursorIndex baseIndex result copyTail outerTail :: state.frame.labels)) :=
  let lookup := Array.getElem?_setIfInBounds_self_of_lt (a := Value.i32 (24#32)) valid
  .next (get_local wasm guestHost limits state cursorIndex 24 lookup _ _ _)
    (.next rfl (.next rfl (.next rfl (.next rfl
      (.next (set_cursor wasm guestHost limits state cursorIndex 24 0 valid _ _) .refl)))))

private theorem scratch_byte_preserved (memory : MemoryState) (address i : Nat) (word : Word)
    (outside : i < address ∨ address + 8 ≤ i) :
    (putScratchWord memory address word).bytes[i]? = memory.bytes[i]? := by
  let bytes := Host.GuestValueMemory.encodeWords [word]
  have length : bytes.length = 8 := by simp [bytes]
  have preserved := Memory.writeBytes_outside memory.bytes bytes (start := address) (i := i)
  rw [length] at preserved
  simpa only [bytes, putScratchWord, Host.GuestValueMemory.writeWords] using preserved outside

set_option maxHeartbeats 1200000 in
/-- Execute the outer loop and reset the cursor to zero for the inner copy.
The destination contains three Void Vals, while the source words and all
bytes outside the 24-byte destination range are preserved. -/
theorem initializes_three_words (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (cursorIndex baseIndex : Nat) (result : Option ValType) (base : BitVec 32)
    (copyTail outerTail : List Instr) (memory : MemoryState) (first second third : Word)
    (code : state.frame.code = initLoopInstr cursorIndex baseIndex result copyTail :: outerTail)
    (emptyStack : state.frame.stack = [])
    (cursorLocal : state.frame.locals[cursorIndex]? = some (.i32 0))
    (baseLocal : state.frame.locals[baseIndex]? = some (.i32 base))
    (distinct : cursorIndex ≠ baseIndex) (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 48 ≤ memory.bytes.size) (range : base.toNat + 48 < 2^32)
    (words : Host.GuestValueMemory.readWords (some memory) base.toNat 3 = .ok [first, second, third]) :
    ∃ written,
      Host.GuestValueMemory.readWords (some written) (base + 24).toNat 3 = .ok [2, 2, 2] ∧
      Host.GuestValueMemory.readWords (some written) base.toNat 3 = .ok [first, second, third] ∧
      written.bytes.size = memory.bytes.size ∧ written.maxPages = memory.maxPages ∧
      (∀ i, i < base.toNat + 24 ∨ base.toNat + 48 ≤ i → written.bytes[i]? = memory.bytes[i]?) ∧
      VM.Advances (VM.step wasm guestHost limits) state
        (innerCopyEntry state cursorIndex baseIndex result copyTail outerTail written) := by
  obtain ⟨valid, unchanged⟩ := initial_cursor cursorLocal
  let to := base.toNat + 24
  let afterFirst := putScratchWord memory to 2
  let afterSecond := putScratchWord afterFirst (to + 8) 2
  let written := putScratchWord afterSecond (to + 16) 2
  have firstSize : afterFirst.bytes.size = memory.bytes.size := scratch_size ..
  have secondSize : afterSecond.bytes.size = memory.bytes.size := (scratch_size ..).trans firstSize
  have finalSize : written.bytes.size = memory.bytes.size := (scratch_size ..).trans secondSize
  have finalLimit : written.maxPages = memory.maxPages := by
    simp only [written, afterSecond, afterFirst, putScratchWord, Host.GuestValueMemory.writeWords]
  have sourceUnchanged (offset : Nat) (offsetBound : offset ≤ 16) :
      scratchWord written (base.toNat + offset) = scratchWord memory (base.toNat + offset) := by
    unfold written afterSecond afterFirst
    rw [scratch_word_preserved afterSecond _ (to + 16) 2 (by omega) (.inl (by omega)),
      scratch_word_preserved afterFirst _ (to + 8) 2 (by omega) (.inl (by omega)),
      scratch_word_preserved memory _ to 2 (by omega) (.inl (by omega))]
  have sourceWords : Host.GuestValueMemory.readWords (some written) base.toNat 3 = .ok [first, second, third] := by
    rw [scratch_words written _ (by omega) (by omega), ← Nat.add_zero base.toNat,
      sourceUnchanged 0 (by decide), Nat.add_zero, sourceUnchanged 8 (by decide), sourceUnchanged 16 (by decide),
      ← scratch_words memory _ (by omega) (by omega), words]
  have destFirst : scratchWord written to = 2 := by
    unfold written
    rw [scratch_word_preserved afterSecond to (to + 16) 2 (by omega) (.inl (by omega))]
    unfold afterSecond
    rw [scratch_word_preserved afterFirst to (to + 8) 2 (by omega) (.inl (by omega))]
    exact scratch_word_written memory to 2 (by omega)
  have destSecond : scratchWord written (to + 8) = 2 := by
    unfold written
    rw [scratch_word_preserved afterSecond (to + 8) (to + 16) 2 (by omega) (.inl (by omega))]
    exact scratch_word_written afterFirst (to + 8) 2 (by omega)
  have destThird : scratchWord written (to + 16) = 2 := scratch_word_written afterSecond (to + 16) 2 (by omega)
  have destAddress : (base + 24).toNat = to := (scratch_addresses base 0 (by decide) range).2.1
  have destWords : Host.GuestValueMemory.readWords (some written) (base + 24).toNat 3 = .ok [2, 2, 2] := by
    rw [destAddress, scratch_words written to (by omega) (by omega), destFirst, destSecond, destThird]
  have unchangedBytes (i : Nat) (outside : i < base.toNat + 24 ∨ base.toNat + 48 ≤ i) :
      written.bytes[i]? = memory.bytes[i]? :=
    (scratch_byte_preserved afterSecond (to + 16) i 2 (by omega)).trans
      ((scratch_byte_preserved afterFirst (to + 8) i 2 (by omega)).trans
        (scratch_byte_preserved memory to i 2 (by omega)))
  let after (memory : MemoryState) := { state with inst := { state.inst with memory := some memory } }
  have stepFirst := initialize_bounded_word wasm guestHost limits state cursorIndex baseIndex result
    base 0 (by decide) valid distinct baseLocal copyTail outerTail memory visible bounds range
  have stepSecond := initialize_bounded_word wasm guestHost limits (after afterFirst) cursorIndex baseIndex result
    base 8 (by decide) valid distinct baseLocal copyTail outerTail afterFirst rfl (by omega) range
  have stepThird := initialize_bounded_word wasm guestHost limits (after afterSecond) cursorIndex baseIndex result
    base 16 (by decide) valid distinct baseLocal copyTail outerTail afterSecond rfl (by omega) range
  have began : VM.step wasm guestHost limits
      (copyFrame state cursorIndex 0 (initLoopInstr cursorIndex baseIndex result copyTail :: outerTail) [] state.frame.labels) =
      .next (initFrame state cursorIndex baseIndex result 0 copyTail outerTail) := rfl
  have start : copyFrame state cursorIndex 0 (initLoopInstr cursorIndex baseIndex result copyTail :: outerTail) []
      state.frame.labels = state := by
    simp only [copyFrame, unchanged, ← code, ← emptyStack]
  have trace := VM.Advances.next began (stepFirst.trans (stepSecond.trans (stepThird.trans
    (finish_initialization wasm guestHost limits (after written) cursorIndex baseIndex result valid copyTail outerTail))))
  rw [start] at trace
  exact ⟨written, destWords, sourceWords, finalSize, finalLimit, unchangedBytes,
    by simpa only [after, copyFrame, unchanged, ← emptyStack, innerCopyEntry] using trace⟩

end LendingSupply.ThreeWordCopy

#audit_soroban_theorem LendingSupply.ThreeWordCopy.checked_loop
#audit_soroban_theorem LendingSupply.ThreeWordCopy.copies_three_words
#audit_soroban_theorem LendingSupply.ThreeWordCopy.checked_init_loop
#audit_soroban_theorem LendingSupply.ThreeWordCopy.initializes_three_words
