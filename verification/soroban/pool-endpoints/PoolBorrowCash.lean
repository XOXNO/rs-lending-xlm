import PoolWithdrawDebit
import SorobanLean.ProofAudit

namespace LendingBorrow.PoolBorrowCash

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame

private def mintOperands : List Instr :=
  [.localGet 4, .localGet 11, .localGet 2, .memory (.load .i64 8 false 3 16), .localTee 13,
    .localGet 2, .memory (.load .i64 8 false 3 24), .localTee 19, .call 109]

private def debitOperands : List Instr := [.localGet 4, .localGet 13, .localGet 19]

private def commitOperands : List Instr :=
  [.localGet 2, .const (.i32 48), .numeric (.bin .i32 .add), .localTee 12, .localGet 4]

private def debitAndCommit : List Instr :=
  debitOperands ++ [.call 53] ++ commitOperands ++ [.call 51]

/-- The first instruction after f109 returns in the released f124 borrow loop. -/
def borrowDebitSite (wasm : Module) : Option (List Instr) := do
  let exported ← wasm.exports.find? fun item => item.name = "borrow" && item.kind = .func
  guard (exported.index = 124 ∧ wasm.imports.size ≤ exported.index)
  let fn ← wasm.functions[exported.index - wasm.imports.size]?
  let .block none outer ← fn.body[5]? | none
  let .block none body ← outer[0]? | none
  let .block none loopBlock ← body[55]? | none
  let .loop none marketLoop ← loopBlock[0]? | none
  guard (ReceiptSubtraction.checksPrefix mintOperands (marketLoop.drop 55))
  return marketLoop.drop 64

def checked (wasm : Module) : Bool :=
  (borrowDebitSite wasm).any (ReceiptSubtraction.checksPrefix debitAndCommit)

private theorem checked_site {wasm : Module} {code : List Instr}
    (accepted : checked wasm = true) (located : borrowDebitSite wasm = some code) :
    ∃ rest, code = debitOperands ++ .call 53 :: commitOperands ++ .call 51 :: rest := by
  have matched : ReceiptSubtraction.checksPrefix debitAndCommit code = true := by
    simpa [checked, located] using accepted
  obtain ⟨rest, shape⟩ := ReceiptSubtraction.checked_has_prefix matched
  exact ⟨rest, by rw [shape]; rfl⟩

private theorem get_local (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : SorobanLean.Wasm.Value) (rest : List Instr)
    (stack : List SorobanLean.Wasm.Value) (found : state.frame.locals[index]? = some value) :
    VM.step wasm guestHost limits (frame state state.frame.locals (.localGet index :: rest) stack) =
      .next (frame state state.frame.locals rest (value :: stack)) := by
  have next := VM.local_get_step wasm guestHost limits (frame state state.frame.locals [] stack) rest index
  simpa only [ReceiptSubtraction.frame, found] using next

set_option maxHeartbeats 1400000 in
/-- Starting from a reached return of Borrow's mint and risk helper, the exact
release debits the same underlying amount passed to that helper and places
the actual cache and snapshot pointers on the stack for f51. The trace
preserves the already-computed debt words and all other bytes outside cash.
The f109 return and the subsequent f51 execution are separate boundaries. -/
theorem loaded_borrow_debits_cash_before_cache_commit {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (site : checked artifact.core = true)
    (helpers : LendingWithdraw.PoolWithdrawDebit.helpersChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base cache oldSnapshot : BitVec 32)
    (cashHigh cashLow amountHigh amountLow : Word) (memory : MemoryState)
    (located : borrowDebitSite artifact.core = some state.frame.code)
    (baseLocal : state.frame.locals[2]? = some (.i32 base))
    (cacheLocal : state.frame.locals[4]? = some (.i32 cache))
    (snapshotLocal : state.frame.locals[12]? = some (.i32 oldSnapshot))
    (lowLocal : state.frame.locals[13]? = some (.i64 amountLow))
    (highLocal : state.frame.locals[19]? = some (.i64 amountHigh))
    (visible : state.inst.memory = some memory)
    (bounds : cache.toNat + 112 ≤ memory.bytes.size)
    (cashReadLo : Memory.loadU 64 8 memory.bytes cache 96 = .ok cashLow)
    (cashReadHi : Memory.loadU 64 8 memory.bytes cache 104 = .ok cashHigh)
    (capacity : 5 ≤ limits.locals)
    (nonnegative : 0 ≤ (amountHigh ++ amountLow).toInt)
    (sufficient : (amountHigh ++ amountLow).toInt ≤ (cashHigh ++ cashLow).toInt) :
    let snapshot := base + 48
    let updatedCash := (cashHigh ++ cashLow) - (amountHigh ++ amountLow)
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ rest written,
      borrowDebitSite artifact.core =
        some (debitOperands ++ .call 53 :: commitOperands ++ .call 51 :: rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits) state
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          (state.frame.locals.setIfInBounds 12 (.i32 snapshot)) (.call 51 :: rest)
          (.i32 cache :: .i32 snapshot :: state.frame.stack)) ∧
      Memory.loadU 64 8 written cache 96 = .ok (updatedCash.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written cache 104 = .ok (updatedCash.extractLsb' 64 64) ∧
      updatedCash.toInt = (cashHigh ++ cashLow).toInt - (amountHigh ++ amountLow).toInt ∧
      written.size = memory.bytes.size ∧
      ∀ index, index < cache.toNat + 96 ∨ cache.toNat + 112 ≤ index →
        written[index]? = memory.bytes[index]? := by
  intro snapshot updatedCash guestHost
  let step := VM.step artifact.core guestHost limits
  obtain ⟨rest, code⟩ := checked_site site located
  let commit := .call 51 :: rest
  let commitTail := commitOperands ++ commit
  let tail := .call 53 :: commitTail
  let stack := state.frame.stack
  have initialCode : debitOperands ++ tail = state.frame.code := by
    rw [code]
    rfl
  have initial : frame state state.frame.locals (debitOperands ++ tail) stack = state := by
    simp only [ReceiptSubtraction.frame, stack, initialCode]
  have first := get_local artifact.core guestHost limits state 4 (.i32 cache)
    (.localGet 13 :: .localGet 19 :: tail) stack cacheLocal
  have low := get_local artifact.core guestHost limits state 13 (.i64 amountLow)
    (.localGet 19 :: tail) (.i32 cache :: stack) lowLocal
  have high := get_local artifact.core guestHost limits state 19 (.i64 amountHigh)
    tail (.i64 amountLow :: .i32 cache :: stack) highLocal
  have reachesDebit : VM.Advances step (frame state state.frame.locals (debitOperands ++ tail) stack)
      (frame state state.frame.locals tail (.i64 amountHigh :: .i64 amountLow :: .i32 cache :: stack)) :=
    .next first (.next low (.next high .refl))
  obtain ⟨written, debit, cashLo, cashHi, exactCash, size, untouched⟩ :=
    LendingWithdraw.PoolWithdrawDebit.loaded_pool_debits_exact_cash artifact helpers guestHost limits
      state cache cashHigh cashLow amountHigh amountLow commitTail stack capacity memory visible bounds
      cashReadLo cashReadHi nonnegative sufficient
  let debited := {state with inst := {state.inst with memory := some {memory with bytes := written}}}
  let withSnapshot := frame debited (state.frame.locals.setIfInBounds 12 (.i32 snapshot)) [] stack
  have getBase := get_local artifact.core guestHost limits debited 2 (.i32 base)
    (.const (.i32 48) :: .numeric (.bin .i32 .add) :: .localTee 12 :: .localGet 4 :: commit) stack baseLocal
  have tee : step (frame debited debited.frame.locals (.localTee 12 :: .localGet 4 :: commit)
      (.i32 snapshot :: stack)) =
      .next (frame withSnapshot withSnapshot.frame.locals (.localGet 4 :: commit) (.i32 snapshot :: stack)) := by
    have next := VM.local_write_step artifact.core guestHost limits
      (frame debited debited.frame.locals [] (.i32 snapshot :: stack)) (.localGet 4 :: commit) 12 true
    simpa [step, withSnapshot, debited, ReceiptSubtraction.frame, snapshotLocal, SorobanLean.Wasm.Value.type] using next
  have retainedCache : withSnapshot.frame.locals[4]? = some (.i32 cache) := by
    simpa only [withSnapshot, ReceiptSubtraction.frame, Array.getElem?_setIfInBounds_ne (by decide : 12 ≠ 4)] using cacheLocal
  have getCache := get_local artifact.core guestHost limits withSnapshot 4 (.i32 cache)
    commit (.i32 snapshot :: stack) retainedCache
  have reachesCommit : VM.Advances step (frame debited debited.frame.locals commitTail stack)
      (frame debited withSnapshot.frame.locals commit (.i32 cache :: .i32 snapshot :: stack)) :=
    .next getBase (.next rfl (.next rfl (.next tee (.next getCache .refl))))
  rw [initial] at reachesDebit
  exact ⟨rest, written, located.trans (congrArg some code), reachesDebit.trans (debit.trans reachesCommit),
    cashLo, cashHi, exactCash, size, untouched⟩

end LendingBorrow.PoolBorrowCash

#audit_soroban_theorem LendingBorrow.PoolBorrowCash.loaded_borrow_debits_cash_before_cache_commit
