import PoolPayoutAmount

namespace LendingVerification.PoolReservesResult

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open LendingVerification.PoolPayout

private abbrev frame := @ReceiptSubtraction.frame

private def loadCashWord (offset : BitVec 32) : List Instr :=
  [.localGet 1, .memory (.load .i64 8 false 3 offset)]

private def release : List Instr := Amount.releaseScratch 128 1

private def resultCode : List Instr :=
  loadCashWord 96 ++ loadCashWord 104 ++ .call 133 :: release

private def exportTail (pool : Module) : Option (List Instr) := do
  let entry ← pool.exports.find? (fun entry => entry.name == "get_reserves" && entry.kind == .func)
  guard (pool.imports.size ≤ entry.index)
  let code := (← pool.functions[entry.index - pool.imports.size]?).body
  return code.drop (code.length - resultCode.length)

def checked (pool : Module) : Bool :=
  Amount.amountChecked pool &&
    (exportTail pool).any (fun tail => ReceiptSubtraction.checksPrefix resultCode tail &&
      tail.length == resultCode.length)

private theorem exact_tail {pool : Module} (shape : checked pool = true) :
    exportTail pool = some resultCode := by
  have tailShape := (Bool.and_eq_true_iff.mp shape).2
  cases tail : exportTail pool with
  | none => simp [tail] at tailShape
  | some code =>
    rw [tail] at tailShape
    obtain ⟨prefixMatches, size⟩ := Bool.and_eq_true_iff.mp tailShape
    obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix prefixMatches
    have length : rest.length = 0 := by
      have same := beq_iff_eq.mp size
      simp only [List.length_append] at same
      omega
    rcases List.length_eq_zero_iff.mp length with rfl
    simp

private theorem cash_word_steps (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (base offset : BitVec 32) (word : BitVec 64)
    (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (localBase : state.frame.locals[1]? = some (.i32 base))
    (visible : state.inst.memory = some memory)
    (read : Memory.loadU 64 8 memory.bytes base offset = .ok word) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state state.frame.locals (loadCashWord offset ++ rest) tail)
      (frame state state.frame.locals rest (.i64 word :: tail)) := by
  let load := Instr.memory (.load .i64 8 false 3 offset)
  have localStep := VM.local_get_step wasm guestHost limits (frame state state.frame.locals [] tail)
    (load :: rest) 1
  have start : VM.step wasm guestHost limits
      (frame state state.frame.locals (loadCashWord offset ++ rest) tail) =
      .next (frame state state.frame.locals (load :: rest) (.i32 base :: tail)) := by
    simpa [ReceiptSubtraction.frame, loadCashWord, load, localBase] using localStep
  have loadStep := ReceiptSubtraction.step_load_i64 wasm guestHost limits state memory
    base offset word tail rest visible read
  exact .next start (.next loadStep .refl)

/-- The loaded reserve export's final sequence loads both signed cash limbs,
returns the exact i128 Val, and releases its stack allocation. The ledger
effects of the prefix remain intact. The premises describe the frame after
the market read and TTL calls, before either limb is loaded. -/
theorem loaded_reserves_result {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (memory : MemoryState)
    (base : BitVec 32) (lo hi : BitVec 64)
    (code : state.frame.code = resultCode)
    (emptyStack : state.frame.stack = [])
    (localBase : state.frame.locals[1]? = some (.i32 base))
    (pointer : state.inst.globals[0]? = some (.i32 base))
    (visible : state.inst.memory = some memory)
    (lowWord : Memory.loadU 64 8 memory.bytes base 96 = .ok lo)
    (highWord : Memory.loadU 64 8 memory.bytes base 104 = .ok hi)
    (scratch : (base - 16).toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 3 ≤ limits.locals)
    (objectRoom : ReceiptEncoding.needsObject hi lo ≠ 0#32 → state.host.objects.size < 2^31)
    (resultType : state.frame.result = some .i64)
    (publicFrame : state.callers = []) (labels : state.frame.labels = []) :
    let step := VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits
    exportTail pool.core = some resultCode ∧
    ∃ wire objects written finished,
      GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) ∧
      VM.Advances step state finished ∧
      step finished = .done (.ok (some (.i64 wire))) finished ∧
      finished.host = { state.host with objects } ∧
      finished.inst.globals = state.inst.globals.setIfInBounds 0 (.i32 (base + 128)) ∧
      finished.inst.memory = some { memory with bytes := written } ∧
      ∃ header, Memory.store memory.bytes (base - 16) 0 8 (0#64) = .ok header ∧
        Memory.store header (base - 16) 8 8 wire = .ok written := by
  dsimp only
  refine ⟨exact_tail shape, ?_⟩
  let wasm := pool.core
  let guestHost := LinkedLedger.contractFrameHost 28 wasm ctx nested
  let step := VM.step wasm guestHost limits
  let afterLow := frame state state.frame.locals (loadCashWord 104 ++ .call 133 :: release) [.i64 lo]
  let afterHigh := frame state state.frame.locals (.call 133 :: release) [.i64 hi, .i64 lo]
  have first := cash_word_steps wasm guestHost limits state memory base 96 lo []
    (loadCashWord 104 ++ .call 133 :: release) localBase visible lowWord
  have actual : frame state state.frame.locals resultCode [] = state := by
    simp [ReceiptSubtraction.frame, ← code, ← emptyStack]
  have first : VM.Advances step state afterLow := actual ▸ first
  have second : VM.Advances step afterLow afterHigh :=
    cash_word_steps wasm guestHost limits state memory base 104 hi [.i64 lo] (.call 133 :: release)
      localBase visible highWord
  have amount := (Bool.and_eq_true_iff.mp shape).1
  obtain ⟨wire, objects, written, decoded, _, encodes, writes⟩ :=
    Amount.amountCall pool amount ctx nested limits afterHigh memory base lo hi [] release
      rfl rfl pointer visible scratch localsRoom objectRoom
  let encoded := frame { state with
    «host» := { state.host with objects }
    inst := { state.inst with memory := some { memory with bytes := written } } }
    state.frame.locals release [.i64 wire]
  have encodes : VM.Advances step afterHigh encoded := encodes
  let finished := frame (Amount.setStackPointer encoded (base + 128)) state.frame.locals [] [.i64 wire]
  have releases : VM.Advances step encoded finished :=
    Amount.releasesScratch wasm guestHost amount limits encoded base 128 1 [] [.i64 wire] localBase
  have exits : step finished = .done (.ok (some (.i64 wire))) finished := by
    have ended := VM.end_function_step wasm guestHost limits finished (by exact labels)
    simpa [step, finished, encoded, ReceiptSubtraction.frame, Amount.setStackPointer, labels, publicFrame,
      resultType, SorobanLean.Wasm.Value.type] using ended
  exact ⟨wire, objects, written, finished, decoded, first.trans (second.trans (encodes.trans releases)),
    exits, rfl, rfl, rfl, writes⟩

end LendingVerification.PoolReservesResult

#audit_soroban_theorem LendingVerification.PoolReservesResult.loaded_reserves_result

open SorobanLean.Wasm in
def main : List String → IO Unit
  | [path] => do
    let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
      | throw (IO.userError "invalid Pool Wasm")
    unless LendingVerification.PoolReservesResult.checked pool.core do
      throw (IO.userError "Pool reserve result tail or i128 encoder changed")
    IO.println "Pool reserve cash offsets, signed i128 encoder, and stack release match."
  | _ => throw (IO.userError "expected Pool Wasm path")
