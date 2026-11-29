import PoolU64Result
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

end LendingVerification.PoolElapsedTime

#audit_soroban_theorem LendingVerification.PoolElapsedTime.loaded_delta_time_reaches_encoder
#audit_soroban_theorem LendingVerification.PoolElapsedTime.loaded_delta_time_encodes_elapsed

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Pool Wasm path")
  let bytes ← IO.FS.readBinFile (System.FilePath.mk path)
  let .ok artifact := Contract.load bytes 28
    | throw (IO.userError "Pool Wasm failed to load as Protocol 28")
  unless LendingVerification.PoolElapsedTime.checked artifact.core do
    throw (IO.userError "Pool get_delta_time arithmetic differs from the checked proof")
  IO.println "Pool get_delta_time unsigned subtraction and saturation match."
