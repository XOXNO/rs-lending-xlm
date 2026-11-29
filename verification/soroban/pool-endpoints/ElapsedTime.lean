import PoolU64Result
import PoolPayoutAmount
import SorobanLean.ProofAudit

namespace LendingVerification.PoolElapsedTime

open SorobanLean.Host
open SorobanLean.Wasm

private def arithmetic : List Instr :=
  [.numeric (.bin .i64 .sub), .localTee 3, .const (.i64 0), .localGet 0, .localGet 3,
    .numeric (.rel .i64 .geU), .select]

private def arithmeticTail (pool : Module) : Option (List Instr) := do
  let entry ← pool.exports.find? fun entry => entry.name == "get_delta_time" && entry.kind == .func
  guard (pool.imports.size ≤ entry.index)
  let function ← pool.functions[entry.index - pool.imports.size]?
  match ← function.body[16]? with
  | .block none block => some (block.drop 17)
  | _ => none

def checked (pool : Module) : Bool :=
  (arithmeticTail pool).any
    (LendingSupply.ReceiptSubtraction.checksPrefix (arithmetic ++ [.call 86]))

private theorem checked_tail {pool : Module} (shape : checked pool = true) :
    ∃ tail, arithmeticTail pool = some (arithmetic ++ .call 86 :: tail) := by
  cases result : arithmeticTail pool with
  | none => simp [checked, result] at shape
  | some code =>
    have matchesPrefix : LendingSupply.ReceiptSubtraction.checksPrefix
        (arithmetic ++ [.call 86]) code = true := by
      simpa [checked, result] using shape
    obtain ⟨tail, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix matchesPrefix
    exact ⟨tail, by simp⟩

private def chosen (current last : BitVec 64) : BitVec 64 :=
  if (current - last).toNat ≤ current.toNat then current - last else 0

/-- The unsigned comparison after the wrapping subtraction selects the
    exact truncated natural subtraction. -/
theorem chosen_is_saturating (current last : BitVec 64) :
    chosen current last = BitVec.ofNat 64 (current.toNat - last.toNat) := by
  apply BitVec.eq_of_toNat_eq
  by_cases enough : last ≤ current
  · have exactSub := BitVec.toNat_sub_of_le enough
    have staysBelow : (current - last).toNat ≤ current.toNat := by omega
    have fits := current.isLt
    rw [chosen, ite_eq_left staysBelow, exactSub, BitVec.toNat_ofNat,
      Nat.mod_eq_of_lt (by omega : current.toNat - last.toNat < 2^64)]
  · have lt : current < last := by
      rw [BitVec.le_def] at enough
      rw [BitVec.lt_def]
      omega
    have wrapped := BitVec.toNat_sub_of_lt lt
    have lastFits := last.isLt
    have tooHigh : ¬ (current - last).toNat ≤ current.toNat := by
      rw [BitVec.lt_def] at lt
      omega
    rw [chosen, ite_eq_right tooHigh, BitVec.toNat_ofNat, Nat.sub_eq_zero_of_le
      (by rw [BitVec.lt_def] at lt; omega : current.toNat ≤ last.toNat)]
    rfl

private def ready (state : VM.State σ) (current last : BitVec 64)
    (local1 local2 output : Value) (local3 : BitVec 64) (tail : List Instr) : VM.State σ :=
  { state with frame := { state.frame with
    code := arithmetic ++ .call 86 :: tail
    locals := #[.i64 current, local1, local2, .i64 local3]
    stack := [.i64 last, .i64 current, output] } }

private def encoderReady (state : VM.State σ) (current last amount : BitVec 64)
    (local1 local2 output : Value) (tail : List Instr) : VM.State σ :=
  { state with frame := { state.frame with
    code := .call 86 :: tail
    locals := #[.i64 current, local1, local2, .i64 (current - last)]
    stack := [.i64 amount, output] } }

private def selectionReady (state : VM.State σ) (current last : BitVec 64)
    (local1 local2 output : Value) (tail : List Instr) : VM.State σ :=
  let difference := current - last
  { state with frame := { state.frame with
    code := .select :: .call 86 :: tail
    locals := #[.i64 current, local1, local2, .i64 difference]
    stack := [.i32 (Integer.evalRel .geU current difference), .i64 0, .i64 difference, output] } }

private theorem arithmetic_steps (pool : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (current last : BitVec 64) (local1 local2 output : Value) (local3 : BitVec 64)
    (tail : List Instr) :
    VM.Advances (VM.step pool guestHost limits) (ready state current last local1 local2 output local3 tail)
      (encoderReady state current last (chosen current last) local1 local2 output tail) := by
  let step := VM.step pool guestHost limits
  have prefixSteps : VM.Advances step (ready state current last local1 local2 output local3 tail)
      (selectionReady state current last local1 local2 output tail) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))
  have select : step (selectionReady state current last local1 local2 output tail) =
      .next (encoderReady state current last (chosen current last) local1 local2 output tail) := by
    by_cases fits : (current - last).toNat ≤ current.toNat
    · have flag : Integer.evalRel .geU current (current - last) = 1 := by
        change (BitVec.ofBool ((current - last).ule current)).setWidth 32 = _
        rw [BitVec.ule_eq_decide]
        simp only [fits]
        rfl
      simp only [selectionReady, chosen, flag, fits, ↓reduceIte]
      rfl
    · have flag : Integer.evalRel .geU current (current - last) = 0 := by
        change (BitVec.ofBool ((current - last).ule current)).setWidth 32 = _
        rw [BitVec.ule_eq_decide]
        simp only [fits]
        rfl
      simp only [selectionReady, chosen, flag, fits, ↓reduceIte]
      rfl
  exact prefixSteps.trans (.next select .refl)

/-- From the decoded two timestamp words, the loaded Pool arithmetic reaches
    its U64 encoder with the exact elapsed milliseconds. This segment has no
    Host call or memory change. Cache loading and the encoder remain separate. -/
theorem loaded_delta_time_reaches_encoder {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (current last : BitVec 64) (local1 local2 output : Value) (local3 : BitVec 64) :
    ∃ tail, arithmeticTail pool.core = some (arithmetic ++ .call 86 :: tail) ∧
      VM.Advances (VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits)
        (ready state current last local1 local2 output local3 tail)
        (encoderReady state current last (BitVec.ofNat 64 (current.toNat - last.toNat))
          local1 local2 output tail) := by
  obtain ⟨tail, body⟩ := checked_tail shape
  exact ⟨tail, body, chosen_is_saturating current last ▸
    arithmetic_steps _ _ _ state current last local1 local2 output local3 tail⟩

/-- From the already loaded cache timestamps through the actual encoder
    call, the loaded export resumes with a zero status word and the canonical
    U64 value of the saturated elapsed time in the guest result buffer. -/
theorem loaded_delta_time_encodes_elapsed {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true)
    (encoderShape : PoolU64Result.checked pool.core = true)
    (encoderImport : PoolU64Result.objectChecked pool.core = true)
    (encoderCaller : PoolU64Result.callerChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (current last : BitVec 64) (local1 local2 : Value) (output : BitVec 32) (local3 : BitVec 64)
    (visible : state.inst.memory = some memory) (bounds : output.toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 2 ≤ limits.locals)
    (room : 2^56 ≤ current.toNat - last.toNat → state.host.objects.size < 2^31) :
    let elapsed := BitVec.ofNat 64 (current.toNat - last.toNat)
    let step := VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits
    ∃ tail word written objects,
      arithmeticTail pool.core = some (arithmetic ++ .call 86 :: tail) ∧
      GuestInt256.decode objects word = .ok (.u64 elapsed) ∧
      Memory.loadU 64 8 written output 0 = .ok 0 ∧
      Memory.loadU 64 8 written output 8 = .ok word ∧
      objects = (if elapsed.toNat < 2^56 then state.host.objects
        else state.host.objects.push (.scalar (.u64 elapsed))) ∧
      VM.Advances step (ready state current last local1 local2 (.i32 output) local3 tail)
        (LendingSupply.ReceiptSubtraction.frame
          { state with
            «host» := { state.host with objects }
            inst := { state.inst with memory := some {memory with bytes := written} } }
          #[.i64 current, local1, local2, .i64 (current - last)] tail []) := by
  dsimp only
  let elapsed := BitVec.ofNat 64 (current.toNat - last.toNat)
  have exactNat : elapsed.toNat = current.toNat - last.toNat := by
    have currentFits := current.isLt
    simp [elapsed, Nat.mod_eq_of_lt (by omega : current.toNat - last.toNat < 2^64)]
  obtain ⟨tail, pinned, subtraction⟩ := loaded_delta_time_reaches_encoder pool shape ctx nested limits
    state current last local1 local2 (.i32 output) local3
  let afterSubtraction := encoderReady state current last elapsed local1 local2 (.i32 output) tail
  have capacity : 2^56 ≤ elapsed.toNat → afterSubtraction.host.objects.size < 2^31 := by
    rw [exactNat]
    exact room
  obtain ⟨word, written, objects, decoded, status, value, structureCheck, encoded⟩ :=
    PoolU64Result.loaded_u64_encoder_call pool encoderShape encoderImport encoderCaller
      ctx nested limits afterSubtraction memory output elapsed [] tail rfl rfl visible bounds
      localsRoom capacity
  exact ⟨tail, word, written, objects, pinned, decoded, status, value, structureCheck,
    subtraction.trans encoded⟩

private abbrev frame := @LendingSupply.ReceiptSubtraction.frame
open LendingVerification.PoolPayout

private def loadFromBase (offset : BitVec 32) : List Instr :=
  [.localGet 1, .memory (.load .i64 8 false 3 offset)]

private def successTail : List Instr :=
  loadFromBase 16 ++ [.const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0] ++
    loadFromBase 24 ++ Amount.releaseScratch 320 1 ++ [.ret]

private def resultPrefix : List Instr := arithmetic ++ .call 86 :: successTail.dropLast

private def isReturn : Instr → Bool
  | .ret => true
  | _ => false

/-- Check the complete arithmetic and return suffix of the loaded export. -/
def resultChecked (pool : Module) : Bool :=
  (arithmeticTail pool).any (fun body =>
    LendingSupply.ReceiptSubtraction.checksPrefix resultPrefix body.dropLast &&
      body.dropLast.length == resultPrefix.length && body.getLast?.any isReturn)

private theorem checked_result_tail {pool : Module} (shape : resultChecked pool = true) :
    arithmeticTail pool = some (arithmetic ++ .call 86 :: successTail) := by
  cases h : arithmeticTail pool with
  | none => simp [resultChecked, h] at shape
  | some body =>
    simp only [resultChecked, h, Option.any_some, Bool.and_eq_true] at shape
    obtain ⟨⟨prefixShape, size⟩, ends⟩ := shape
    have last : body.getLast? = some .ret := by
      cases found : body.getLast? with
      | none => simp [found] at ends
      | some instruction =>
        rw [found, Option.any_some] at ends
        cases instruction <;> simp_all [isReturn]
    obtain ⟨instructions, rfl⟩ := List.getLast?_eq_some_iff.mp last
    have dropReturn : (instructions ++ [Instr.ret]).dropLast = instructions := by
      rw [List.dropLast_append_cons]
      change instructions ++ [] = instructions
      exact List.append_nil instructions
    rw [dropReturn] at prefixShape size
    obtain ⟨rest, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix prefixShape
    have length : rest.length = 0 := by
      have equal := beq_iff_eq.mp size
      simp only [List.length_append] at equal
      omega
    obtain rfl := List.length_eq_zero_iff.mp length
    rfl

private theorem load_from_base (pool : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (base offset : BitVec 32) (word : BitVec 64)
    (rest : List Instr) (localBase : state.frame.locals[1]? = some (.i32 base))
    (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 64 8 memory.bytes base offset = .ok word) :
    VM.Advances (VM.step pool guestHost limits)
      (frame state state.frame.locals (loadFromBase offset ++ rest) [])
      (frame state state.frame.locals rest [.i64 word]) := by
  let operation := Instr.memory (.load .i64 8 false 3 offset)
  have localStep := VM.local_get_step pool guestHost limits (frame state state.frame.locals [] [])
    (operation :: rest) 1
  have read : VM.step pool guestHost limits (frame state state.frame.locals (loadFromBase offset ++ rest) []) =
      .next (frame state state.frame.locals (operation :: rest) [.i32 base]) := by
    simpa [LendingSupply.ReceiptSubtraction.frame, loadFromBase, operation, localBase] using localStep
  exact .next read (.next (LendingSupply.ReceiptSubtraction.step_load_i64 pool guestHost limits
    state memory base offset word [] rest visible loaded) .refl)

/-- Successful elapsed-time readback skips the failure branch, restores the
    Wasm stack pointer and returns the exact wire to the public frame. -/
private theorem returns_written_elapsed (pool : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (encoder : Amount.amountChecked pool = true) (state : VM.State σ) (memory : MemoryState)
    (base : BitVec 32) (wire : BitVec 64) (localBase : state.frame.locals[1]? = some (.i32 base))
    (visible : state.inst.memory = some memory)
    (status : Memory.loadU 64 8 memory.bytes base 16 = .ok 0)
    (value : Memory.loadU 64 8 memory.bytes base 24 = .ok wire)
    (result : state.frame.result = some .i64) (publicFrame : state.callers = []) :
    let step := VM.step pool guestHost limits
    let next := frame (Amount.setStackPointer state (base + 320)) state.frame.locals [] [.i64 wire]
    ∃ count, VM.Terminates step (frame state state.frame.locals successTail []) count
      (.ok (some (.i64 wire))) next := by
  intro step next
  let materialize := loadFromBase 24 ++ Amount.releaseScratch 320 1 ++ [.ret]
  let compare := [.const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0] ++ materialize
  let statusRead := frame state state.frame.locals compare [.i64 0]
  have readStatus : VM.Advances step (frame state state.frame.locals successTail []) statusRead :=
    load_from_base pool guestHost limits state memory base 16 0 compare localBase visible status
  let check := frame state state.frame.locals (.brIf 0 :: materialize) [.i32 0]
  have compared : VM.Advances step statusRead check := .next rfl (.next rfl .refl)
  have pass : step check = .next (frame state state.frame.locals materialize []) :=
    VM.branch_if_zero pool guestHost limits (frame state state.frame.locals [] []) 0 materialize
  let afterLoad := frame state state.frame.locals (Amount.releaseScratch 320 1 ++ [.ret]) [.i64 wire]
  have readWire : VM.Advances step (frame state state.frame.locals materialize []) afterLoad :=
    load_from_base pool guestHost limits state memory base 24 wire _ localBase visible value
  let atReturn := frame (Amount.setStackPointer state (base + 320)) state.frame.locals [.ret] [.i64 wire]
  have restored : VM.Advances step afterLoad atReturn :=
    Amount.releasesScratch pool guestHost encoder limits state base 320 1 [.ret] [.i64 wire] localBase
  have exits : step atReturn = .done (.ok (some (.i64 wire))) next := by
    let ready := frame (Amount.setStackPointer state (base + 320)) state.frame.locals [] [.i64 wire]
    have ret := VM.return_step pool guestHost limits ready []
    have br := VM.branch_to_function pool guestHost limits ready []
    simp only [ready, LendingSupply.ReceiptSubtraction.frame, Amount.setStackPointer,
      publicFrame, result, SorobanLean.Wasm.Value.type, ↓reduceIte] at ret br
    rw [br] at ret
    simpa only [step, atReturn, next, LendingSupply.ReceiptSubtraction.frame, Amount.setStackPointer,
      publicFrame, result] using ret
  exact (readStatus.trans (compared.trans (.next pass (readWire.trans restored)))).thenTerminates (.done exits)

private theorem result_word_address (memory : Memory.LinearMemory) (base : BitVec 32)
    (fits : base.toNat + 16 < 2^32) (offset : BitVec 32)
    (same : 16 + offset.toNat = (16 + offset).toNat) :
    Memory.loadU 64 8 memory (base + 16) offset = Memory.loadU 64 8 memory base (16 + offset) := by
  have address : Memory.effectiveAddress (base + 16) offset = Memory.effectiveAddress base (16 + offset) := by
    simp only [Memory.effectiveAddress, BitVec.toNat_add]
    change (base.toNat + 16) % 2^32 + offset.toNat = base.toNat + (16 + offset.toNat) % 2^32
    rw [Nat.mod_eq_of_lt fits]
    omega
  simp only [Memory.loadU, Memory.load, address]

/-- Starting with the checked cached timestamps, the release suffix returns the
    exact saturated elapsed time and restores its scratch stack pointer. -/
theorem loaded_delta_time_returns_elapsed {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (returnShape : resultChecked pool.core = true)
    (encoderShape : PoolU64Result.checked pool.core = true)
    (encoderImport : PoolU64Result.objectChecked pool.core = true)
    (encoderCaller : PoolU64Result.callerChecked pool.core = true)
    (release : Amount.amountChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (current last : BitVec 64) (base : BitVec 32) (local3 : BitVec 64)
    (visible : state.inst.memory = some memory) (bounds : (base + 16).toNat + 16 ≤ memory.bytes.size)
    (addressFits : base.toNat + 16 < 2^32) (localsRoom : 2 ≤ limits.locals)
    (room : 2^56 ≤ current.toNat - last.toNat → state.host.objects.size < 2^31)
    (result : state.frame.result = some .i64) (publicFrame : state.callers = []) :
    let elapsed := BitVec.ofNat 64 (current.toNat - last.toNat)
    let step := VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits
    ∃ word written objects count final,
      GuestInt256.decode objects word = .ok (.u64 elapsed) ∧
      VM.Terminates step (ready state current last (.i32 base) (.i32 (base + 16))
        (.i32 (base + 16)) local3 successTail) count (.ok (some (.i64 word))) final ∧
      final.host = {state.host with objects} ∧
      final.inst.globals = state.inst.globals.setIfInBounds 0 (.i32 (base + 320)) ∧
      final.inst.memory = some {memory with bytes := written} := by
  intro elapsed step
  obtain ⟨tail, word, written, objects, pinned, decoded, status, value, _, encoded⟩ :=
    loaded_delta_time_encodes_elapsed pool shape encoderShape encoderImport encoderCaller ctx nested limits
      state memory current last (.i32 base) (.i32 (base + 16)) (base + 16) local3 visible bounds localsRoom room
  have exactTail : tail = successTail := by
    rw [checked_result_tail returnShape] at pinned
    simpa using pinned.symm
  subst tail
  let writtenMemory := {memory with bytes := written}
  let returned := frame { state with
      «host» := {state.host with objects}
      inst := {state.inst with memory := some writtenMemory} }
    #[.i64 current, .i32 base, .i32 (base + 16), .i64 (current - last)] successTail []
  have statusRead : Memory.loadU 64 8 written base 16 = .ok 0 := by
    rw [result_word_address written base addressFits 0 (by decide)] at status
    exact status
  have valueRead : Memory.loadU 64 8 written base 24 = .ok word := by
    rw [result_word_address written base addressFits 8 (by decide)] at value
    exact value
  obtain ⟨_, exit⟩ := returns_written_elapsed pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested)
    limits release returned writtenMemory base word rfl rfl statusRead valueRead result publicFrame
  obtain ⟨count, whole⟩ := encoded.thenTerminates exit
  exact ⟨word, written, objects, count, _, decoded, whole, rfl, rfl, rfl⟩

end LendingVerification.PoolElapsedTime

#audit_soroban_theorem LendingVerification.PoolElapsedTime.loaded_delta_time_reaches_encoder
#audit_soroban_theorem LendingVerification.PoolElapsedTime.loaded_delta_time_encodes_elapsed
#audit_soroban_theorem LendingVerification.PoolElapsedTime.loaded_delta_time_returns_elapsed

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Pool Wasm path")
  let bytes ← IO.FS.readBinFile (System.FilePath.mk path)
  let .ok artifact := Contract.load bytes 28
    | throw (IO.userError "Pool Wasm failed to load as Protocol 28")
  unless LendingVerification.PoolElapsedTime.checked artifact.core do
    throw (IO.userError "Pool get_delta_time arithmetic differs from the checked proof")
  unless LendingVerification.PoolElapsedTime.resultChecked artifact.core do
    throw (IO.userError "Pool get_delta_time return differs from the checked proof")
  unless LendingVerification.PoolU64Result.checked artifact.core &&
      LendingVerification.PoolU64Result.objectChecked artifact.core &&
      LendingVerification.PoolU64Result.callerChecked artifact.core &&
      LendingVerification.PoolPayout.Amount.amountChecked artifact.core do
    throw (IO.userError "Pool get_delta_time result encoder differs from the checked proof")
  IO.println "Pool get_delta_time saturating subtraction and result return match."
