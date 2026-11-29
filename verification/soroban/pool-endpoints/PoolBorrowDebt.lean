import PoolSupplyShares
import SorobanLean.ProofAudit

namespace LendingBorrow.PoolBorrowDebt

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame
private abbrev Value := SorobanLean.Wasm.Value

private def loadWord (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)
private def storeWord (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)

private def addOperands (dst : Nat) (lo hi : BitVec 32) : List Instr :=
  [.localGet 4, .localGet dst, loadWord lo, .localGet dst, loadWord hi, .localGet 3, .localGet 2]

private def keepHigh (remember : Bool) : List Instr := if remember then [.localTee 3] else []

private def copyResult (dst tmp : Nat) (lo hi : BitVec 32) (remember : Bool) : List Instr :=
  [.localGet 4, loadWord 0, .localSet tmp, .localGet dst, .localGet 4, loadWord 8] ++ keepHigh remember ++
    [storeWord hi, .localGet dst, .localGet tmp, storeWord lo]

private def addAndCopy (dst tmp : Nat) (lo hi : BitVec 32) (remember : Bool) : List Instr :=
  addOperands dst lo hi ++ .call 66 :: copyResult dst tmp lo hi remember

private def positionCode := addAndCopy 1 7 0 8 false
private def marketCode := addAndCopy 0 2 32 40 true

/-- The released f109 arm enters the two additions only after computing a
positive minted share count. Its next branch checks the entry ceiling. -/
def mintArm (wasm : Module) : Option (List Instr) := do
  guard (wasm.imports.size ≤ 109)
  let fn ← wasm.functions[109 - wasm.imports.size]?
  let .block none buffer ← fn.body[42]? | none
  let .ite none positive [] ← buffer[44]? | none
  let .brIf 1 ← positive[33]? | none
  return positive

def checked (wasm : Module) : Bool :=
  (mintArm wasm).any fun arm =>
    ReceiptSubtraction.checksPrefix (positionCode ++ marketCode ++ [.localGet 0, .call 95]) (arm.drop 34)

theorem mint_sites_exact {wasm : Module} (accepted : checked wasm = true) :
    ∃ rest, (mintArm wasm).map (·.drop 34) = some
      (positionCode ++ marketCode ++ .localGet 0 :: .call 95 :: rest) := by
  cases found : mintArm wasm with
  | none => simp [checked, found] at accepted
  | some arm =>
    have matched : ReceiptSubtraction.checksPrefix
        (positionCode ++ marketCode ++ [.localGet 0, .call 95]) (arm.drop 34) = true := by
      simpa [checked, found] using accepted
    obtain ⟨rest, shape⟩ := ReceiptSubtraction.checked_has_prefix matched
    exact ⟨rest, (congrArg some shape).trans (by simp [List.append_assoc])⟩

private theorem getLocal (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : Value) (rest : List Instr) (stack : List Value)
    (found : state.frame.locals[index]? = some value) :
    VM.step wasm guestHost limits (frame state state.frame.locals (.localGet index :: rest) stack) =
      .next (frame state state.frame.locals rest (value :: stack)) := by
  have next := VM.local_get_step wasm guestHost limits (frame state state.frame.locals [] stack) rest index
  simpa only [ReceiptSubtraction.frame, found] using next

private theorem storeFits (memory : Memory.LinearMemory) (pointer offset : BitVec 32) (value : Word)
    (bounds : pointer.toNat + offset.toNat + 8 ≤ memory.size) :
    ∃ written, Memory.store memory pointer offset 8 value = .ok written := by
  have within : Memory.effectiveAddress pointer offset + 8 ≤ memory.size := by
    simpa [Memory.effectiveAddress] using bounds
  rw [Memory.store, ite_eq_left within]
  exact ⟨_, rfl⟩

private def memoryAt (state : VM.State σ) (memory : MemoryState) (bytes : Memory.LinearMemory) : VM.State σ :=
  {state with inst := {state.inst with memory := some {memory with bytes}}}

private def resultLocals (locals : Array Value) (tmp : Nat) (low high : Word) (remember : Bool) : Array Value :=
  let setLow := locals.setIfInBounds tmp (.i64 low)
  if remember then setLow.setIfInBounds 3 (.i64 high) else setLow

set_option maxHeartbeats 2000000 in
private theorem copies_result_words (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (dst tmp : Nat) (ptr scratch : BitVec 32) (lo hi : BitVec 32)
    (low high oldTmp oldHigh : Word) (remember : Bool) (rest : List Instr) (stack : List Value)
    (dest : state.frame.locals[dst]? = some (.i32 ptr))
    (scratchLocal : state.frame.locals[4]? = some (.i32 scratch))
    (tmpLocal : state.frame.locals[tmp]? = some (.i64 oldTmp))
    (highLocal : state.frame.locals[3]? = some (.i64 oldHigh))
    (destDiff : tmp ≠ dst) (scratchDiff : tmp ≠ 4) (tempDiff : tmp ≠ 3) (highDiff : 3 ≠ dst)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (loadedLo : Memory.loadU 64 8 memory.bytes scratch 0 = .ok low)
    (loadedHi : Memory.loadU 64 8 memory.bytes scratch 8 = .ok high)
    (lowBound : ptr.toNat + lo.toNat + 8 ≤ memory.bytes.size)
    (highBound : ptr.toNat + hi.toNat + 8 ≤ memory.bytes.size)
    (disjoint : lo.toNat + 8 ≤ hi.toNat) :
    ∃ written,
      VM.Advances (VM.step wasm guestHost limits) (frame state state.frame.locals (copyResult dst tmp lo hi remember ++ rest) stack)
        (frame (memoryAt state memory written) (resultLocals state.frame.locals tmp low high remember) rest stack) ∧
      Memory.loadU 64 8 written ptr lo = .ok low ∧
      Memory.loadU 64 8 written ptr hi = .ok high ∧ written.size = memory.bytes.size ∧
      (∀ index, index < ptr.toNat + lo.toNat ∨ ptr.toNat + hi.toNat + 8 ≤ index →
        written[index]? = memory.bytes[index]?) := by
  let step := VM.step wasm guestHost limits
  let highStore := storeWord hi :: .localGet dst :: .localGet tmp :: storeWord lo :: rest
  let afterLoadHigh := keepHigh remember ++ highStore
  let highIn := loadWord 8 :: afterLoadHigh
  let highPtr := .localGet 4 :: highIn
  let afterLow := .localGet dst :: highPtr
  let atSetLow := .localSet tmp :: afterLow
  let onLow := loadWord 0 :: atSetLow
  let setLow := state.frame.locals.setIfInBounds tmp (.i64 low)
  let afterHigh := resultLocals state.frame.locals tmp low high remember
  let lowState := frame state setLow [] stack
  let highState := frame state afterHigh [] stack
  obtain ⟨middle, wroteHi⟩ := storeFits memory.bytes ptr hi high highBound
  obtain ⟨middleSize, _, middleFrame⟩ := Memory.store_spec wroteHi
  obtain ⟨written, wroteLo⟩ := storeFits middle ptr lo low (by omega)
  obtain ⟨writtenSize, _, finalFrame⟩ := Memory.store_spec wroteLo
  let afterHighStore := memoryAt highState memory middle
  have start := getLocal wasm guestHost limits state 4 (.i32 scratch) onLow stack scratchLocal
  have readLo := ReceiptSubtraction.step_load_i64 wasm guestHost limits
    (frame state state.frame.locals [] stack) memory scratch 0 low stack atSetLow visible loadedLo
  have setStep : step (frame state state.frame.locals atSetLow (.i64 low :: stack)) =
      .next (frame state setLow afterLow stack) := by
    have wrote := VM.local_write_step wasm guestHost limits
      (frame state state.frame.locals [] (.i64 low :: stack)) afterLow tmp false
    simpa [step, atSetLow, setLow, ReceiptSubtraction.frame, tmpLocal, SorobanLean.Wasm.Value.type] using wrote
  have destAfterLow : lowState.frame.locals[dst]? = some (.i32 ptr) := by
    simpa only [lowState, ReceiptSubtraction.frame, setLow, Array.getElem?_setIfInBounds_ne destDiff] using dest
  have scratchAfterLow : lowState.frame.locals[4]? = some (.i32 scratch) := by
    simpa only [lowState, ReceiptSubtraction.frame, setLow, Array.getElem?_setIfInBounds_ne scratchDiff] using scratchLocal
  have oldHighAfterLow : lowState.frame.locals[3]? = some (.i64 oldHigh) := by
    simpa only [lowState, ReceiptSubtraction.frame, setLow, Array.getElem?_setIfInBounds_ne tempDiff] using highLocal
  have highSlot : setLow[3]? = some (.i64 oldHigh) := by
    simpa only [lowState, ReceiptSubtraction.frame] using oldHighAfterLow
  have destStep := getLocal wasm guestHost limits lowState dst (.i32 ptr) highPtr stack destAfterLow
  have scratchStep := getLocal wasm guestHost limits lowState 4 (.i32 scratch) highIn (.i32 ptr :: stack)
    scratchAfterLow
  have readHi := ReceiptSubtraction.step_load_i64 wasm guestHost limits lowState memory scratch 8 high
    (.i32 ptr :: stack) afterLoadHigh visible loadedHi
  have keep : VM.Advances step (frame lowState setLow afterLoadHigh (.i64 high :: .i32 ptr :: stack))
      (frame highState afterHigh highStore (.i64 high :: .i32 ptr :: stack)) := by
    cases remember
    · exact .refl
    · have wrote := VM.local_write_step wasm guestHost limits
        (frame lowState setLow [] (.i64 high :: .i32 ptr :: stack)) highStore 3 true
      apply VM.Advances.next _ .refl
      simpa [step, afterLoadHigh, keepHigh, highState, afterHigh, resultLocals, lowState,
        ReceiptSubtraction.frame, highSlot, setLow, SorobanLean.Wasm.Value.type] using wrote
  have writeHi := ReceiptSubtraction.step_store_i64_with_tail wasm guestHost limits highState
    memory ptr hi high middle stack (.localGet dst :: .localGet tmp :: storeWord lo :: rest) visible wroteHi
  have destAfterHigh : afterHighStore.frame.locals[dst]? = some (.i32 ptr) := by
    cases remember <;>
      simpa only [afterHighStore, memoryAt, highState, afterHigh, resultLocals, ReceiptSubtraction.frame,
        Bool.false_eq_true, ↓reduceIte, Array.getElem?_setIfInBounds_ne highDiff, lowState] using destAfterLow
  have tempIndex : tmp < state.frame.locals.size := (Array.getElem?_eq_some_iff.mp tmpLocal).1
  have loAfterHigh : afterHighStore.frame.locals[tmp]? = some (.i64 low) := by
    cases remember <;>
      simp only [afterHighStore, memoryAt, highState, afterHigh, resultLocals, ReceiptSubtraction.frame,
        Bool.false_eq_true, ↓reduceIte, Array.getElem?_setIfInBounds_ne tempDiff.symm,
        Array.getElem?_setIfInBounds_self_of_lt tempIndex]
  have destAgain := getLocal wasm guestHost limits afterHighStore dst (.i32 ptr) (.localGet tmp :: storeWord lo :: rest)
    stack destAfterHigh
  have lowAgain := getLocal wasm guestHost limits afterHighStore tmp (.i64 low) (storeWord lo :: rest)
    (.i32 ptr :: stack) loAfterHigh
  have writeLo := ReceiptSubtraction.step_store_i64_with_tail wasm guestHost limits afterHighStore
    {memory with bytes := middle} ptr lo low written stack rest rfl wroteLo
  have advance : VM.Advances step (frame state state.frame.locals (copyResult dst tmp lo hi remember ++ rest) stack)
      (frame (memoryAt state memory written) afterHigh rest stack) := by
    have firstSteps : VM.Advances step (frame state state.frame.locals (copyResult dst tmp lo hi remember ++ rest) stack)
        (frame lowState setLow afterLoadHigh (.i64 high :: .i32 ptr :: stack)) := by
      -- These definitions give the decoded linear sequence, including the optional tee.
      simpa only [copyResult, List.append_assoc, List.cons_append, List.nil_append, onLow,
        atSetLow, afterLow, highPtr, highIn, afterLoadHigh, highStore,
        lowState, ReceiptSubtraction.frame] using
        (VM.Advances.next start (.next readLo (.next setStep (.next destStep (.next scratchStep (.next readHi .refl))))))
    exact firstSteps.trans (keep.trans (.next writeHi (.next destAgain (.next lowAgain (.next writeLo .refl)))))
  have readbackLo := ReceiptSubtraction.load_matches_store ptr lo low (by simp [Memory.effectiveAddress]; omega) wroteLo
  have readbackHi := ReceiptSubtraction.load_matches_store ptr hi high (by simp [Memory.effectiveAddress]; omega) wroteHi
  have keptHi : Memory.loadU 64 8 written ptr hi = Memory.loadU 64 8 middle ptr hi := by
    apply ReceiptSubtraction.load_of_equal_bytes
    · simp [Memory.effectiveAddress]; omega
    · simp [Memory.effectiveAddress]; omega
    · intro index inside
      apply finalFrame
      right
      simp [Memory.effectiveAddress]
      omega
  exact ⟨written, advance, readbackLo, keptHi.trans readbackHi, writtenSize.trans middleSize,
    fun index outside => by
      rw [finalFrame index (by simp [Memory.effectiveAddress]; omega),
        middleFrame index (by simp [Memory.effectiveAddress]; omega)]⟩

set_option maxHeartbeats 2000000 in
private theorem add_and_copy_debt (artifact : Contract.Loaded bytes 28)
    (adder : LendingVerification.PoolSupplyShares.adderChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State)
    (dst tmp : Nat) (ptr scratch : BitVec 32) (lo hi : BitVec 32)
    (beforeHigh beforeLow mintHigh mintLow oldTmp : Word) (remember : Bool)
    (rest : List Instr) (stack : List Value)
    (dest : state.frame.locals[dst]? = some (.i32 ptr))
    (scratchLocal : state.frame.locals[4]? = some (.i32 scratch))
    (oldTemp : state.frame.locals[tmp]? = some (.i64 oldTmp))
    (mintLowLocal : state.frame.locals[3]? = some (.i64 mintLow))
    (mintHighLocal : state.frame.locals[2]? = some (.i64 mintHigh))
    (destDiff : tmp ≠ dst) (scratchDiff : tmp ≠ 4) (tempDiff : tmp ≠ 3) (highDiff : 3 ≠ dst)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (loadedLo : Memory.loadU 64 8 memory.bytes ptr lo = .ok beforeLow)
    (loadedHi : Memory.loadU 64 8 memory.bytes ptr hi = .ok beforeHigh)
    (scratchBound : scratch.toNat + 16 ≤ memory.bytes.size)
    (lowBound : ptr.toNat + lo.toNat + 8 ≤ memory.bytes.size)
    (highBound : ptr.toNat + hi.toNat + 8 ≤ memory.bytes.size)
    (disjoint : lo.toNat + 8 ≤ hi.toNat) (capacity : 5 ≤ limits.locals)
    (fits : (beforeHigh ++ beforeLow).saddOverflow (mintHigh ++ mintLow) = false) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let total := (beforeHigh ++ beforeLow) + (mintHigh ++ mintLow)
    ∃ written,
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state state.frame.locals (addAndCopy dst tmp lo hi remember ++ rest) stack)
        (frame (memoryAt state memory written)
          (resultLocals state.frame.locals tmp (total.extractLsb' 0 64) (total.extractLsb' 64 64) remember)
          rest stack) ∧
      Memory.loadU 64 8 written ptr lo = .ok (total.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written ptr hi = .ok (total.extractLsb' 64 64) ∧
      total.toInt = (beforeHigh ++ beforeLow).toInt + (mintHigh ++ mintLow).toInt ∧
      written.size = memory.bytes.size ∧
      (∀ index, (index < scratch.toNat ∨ scratch.toNat + 16 ≤ index) →
        (index < ptr.toNat + lo.toNat ∨ ptr.toNat + hi.toNat + 8 ≤ index) →
        written[index]? = memory.bytes[index]?) := by
  intro guestHost total
  let step := VM.step artifact.core guestHost limits
  let copy := copyResult dst tmp lo hi remember ++ rest
  let call := .call 66 :: copy
  let mintH := .localGet 2 :: call
  let mintL := .localGet 3 :: mintH
  let readH := loadWord hi :: mintL
  let ptrH := .localGet dst :: readH
  let readL := loadWord lo :: ptrH
  let ptrL := .localGet dst :: readL
  let pushed := frame state state.frame.locals [] []
  have scratchStep := getLocal artifact.core guestHost limits state 4 (.i32 scratch) ptrL stack scratchLocal
  have ptrStep := getLocal artifact.core guestHost limits state dst (.i32 ptr) readL (.i32 scratch :: stack) dest
  have lowStep := ReceiptSubtraction.step_load_i64 artifact.core guestHost limits pushed memory ptr lo beforeLow
    (.i32 scratch :: stack) ptrH visible loadedLo
  have ptrAgain := getLocal artifact.core guestHost limits state dst (.i32 ptr) readH
    (.i64 beforeLow :: .i32 scratch :: stack) dest
  have highStep := ReceiptSubtraction.step_load_i64 artifact.core guestHost limits pushed memory ptr hi beforeHigh
    (.i64 beforeLow :: .i32 scratch :: stack) mintL visible loadedHi
  have mintLowStep := getLocal artifact.core guestHost limits state 3 (.i64 mintLow) mintH
    (.i64 beforeHigh :: .i64 beforeLow :: .i32 scratch :: stack) mintLowLocal
  have mintHighStep := getLocal artifact.core guestHost limits state 2 (.i64 mintHigh) call
    (.i64 mintLow :: .i64 beforeHigh :: .i64 beforeLow :: .i32 scratch :: stack) mintHighLocal
  have advance : VM.Advances step (frame state state.frame.locals (addAndCopy dst tmp lo hi remember ++ rest) stack)
      (frame state state.frame.locals call
        (.i64 mintHigh :: .i64 mintLow :: .i64 beforeHigh :: .i64 beforeLow :: .i32 scratch :: stack)) := by
    simpa only [addAndCopy, addOperands, List.append_assoc, List.cons_append, List.nil_append,
      ptrL, readL, ptrH, readH, mintL, mintH, call] using
      (VM.Advances.next scratchStep (.next ptrStep (.next lowStep (.next ptrAgain
        (.next highStep (.next mintLowStep (.next mintHighStep .refl)))))))
  obtain ⟨middle, added, sumLo, sumHi, exactSum, middleSize, adderFrame⟩ :=
    LendingVerification.PoolSupplyShares.loaded_pool_checked_add_returns artifact adder ctx nested limits state scratch
      beforeHigh beforeLow mintHigh mintLow copy stack capacity memory visible scratchBound fits
  let afterAdd := memoryAt state memory middle
  obtain ⟨written, copied, resultLo, resultHi, size, copyFrame⟩ :=
    copies_result_words artifact.core guestHost limits afterAdd dst tmp ptr scratch lo hi
      (total.extractLsb' 0 64) (total.extractLsb' 64 64) oldTmp mintLow remember rest stack
      dest scratchLocal oldTemp mintLowLocal destDiff scratchDiff tempDiff highDiff
      {memory with bytes := middle} rfl sumLo sumHi
      (by change ptr.toNat + lo.toNat + 8 ≤ middle.size; rw [middleSize]; exact lowBound)
      (by change ptr.toNat + hi.toNat + 8 ≤ middle.size; rw [middleSize]; exact highBound)
      disjoint
  exact ⟨written, advance.trans (added.trans copied), resultLo, resultHi, exactSum,
    size.trans middleSize, fun index outsideScratch outsideTarget =>
      (copyFrame index outsideTarget).trans (adderFrame index outsideScratch)⟩

set_option maxHeartbeats 2400000 in
/-- After the positive-mint guard, the first f66 updates the position, and the
second updates the cached market debt. Both consume the same minted limbs.
The actual entry-ceiling call follows the writes. The arithmetic that produced
the admitted minted operands and the subsequent guard returns are separate. -/
theorem loaded_borrow_writes_exact_debt_before_entry_ceiling {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (site : checked artifact.core = true)
    (adder : LendingVerification.PoolSupplyShares.adderChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (cache position scratch : BitVec 32)
    (positionHigh positionLow marketHigh marketLow mintHigh mintLow oldLocal7 : Word)
    (marketLocal : state.frame.locals[0]? = some (.i32 cache))
    (positionLocal : state.frame.locals[1]? = some (.i32 position))
    (scratchLocal : state.frame.locals[4]? = some (.i32 scratch))
    (mintLowLocal : state.frame.locals[3]? = some (.i64 mintLow))
    (mintHighLocal : state.frame.locals[2]? = some (.i64 mintHigh))
    (tempLocal : state.frame.locals[7]? = some (.i64 oldLocal7))
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (positionLo : Memory.loadU 64 8 memory.bytes position 0 = .ok positionLow)
    (positionHi : Memory.loadU 64 8 memory.bytes position 8 = .ok positionHigh)
    (marketLo : Memory.loadU 64 8 memory.bytes cache 32 = .ok marketLow)
    (marketHi : Memory.loadU 64 8 memory.bytes cache 40 = .ok marketHigh)
    (scratchBefore : scratch.toNat + 16 ≤ cache.toNat)
    (cacheBefore : cache.toNat + 48 ≤ position.toNat)
    (bounds : position.toNat + 16 ≤ memory.bytes.size)
    (capacity : 5 ≤ limits.locals)
    (positionFits : (positionHigh ++ positionLow).saddOverflow (mintHigh ++ mintLow) = false)
    (marketFits : (marketHigh ++ marketLow).saddOverflow (mintHigh ++ mintLow) = false)
    (located : (mintArm artifact.core).map (·.drop 34) = some state.frame.code) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let newPosition := (positionHigh ++ positionLow) + (mintHigh ++ mintLow)
    let newMarket := (marketHigh ++ marketLow) + (mintHigh ++ mintLow)
    ∃ rest written,
      VM.Advances (VM.step artifact.core guestHost limits) state
        (frame (memoryAt state memory written)
          (resultLocals (resultLocals state.frame.locals 7 (newPosition.extractLsb' 0 64)
            (newPosition.extractLsb' 64 64) false) 2 (newMarket.extractLsb' 0 64) (newMarket.extractLsb' 64 64) true)
          (.call 95 :: rest) (.i32 cache :: state.frame.stack)) ∧
      Memory.loadU 64 8 written position 0 = .ok (newPosition.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written position 8 = .ok (newPosition.extractLsb' 64 64) ∧
      Memory.loadU 64 8 written cache 32 = .ok (newMarket.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written cache 40 = .ok (newMarket.extractLsb' 64 64) ∧
      newPosition.toInt = (positionHigh ++ positionLow).toInt + (mintHigh ++ mintLow).toInt ∧
      newMarket.toInt = (marketHigh ++ marketLow).toInt + (mintHigh ++ mintLow).toInt ∧
      written.size = memory.bytes.size ∧
      (∀ index, (index < scratch.toNat ∨ scratch.toNat + 16 ≤ index) →
        (index < position.toNat ∨ position.toNat + 16 ≤ index) →
        (index < cache.toNat + 32 ∨ cache.toNat + 48 ≤ index) →
        written[index]? = memory.bytes[index]?) := by
  intro guestHost newPosition newMarket
  obtain ⟨rest, sites⟩ := mint_sites_exact site
  let next := .localGet 0 :: .call 95 :: rest
  let posRest := marketCode ++ next
  let stack := state.frame.stack
  have code := Option.some.inj (located.symm.trans sites)
  have initialCode : positionCode ++ posRest = state.frame.code := by
    rw [code]
    rfl
  have origin : frame state state.frame.locals (positionCode ++ posRest) stack = state := by
    simp only [ReceiptSubtraction.frame, stack, initialCode]
  obtain ⟨middle, positionTrace, loPos, hiPos, posExact, middleSize, positionFrame⟩ :=
    add_and_copy_debt artifact adder ctx nested limits state 1 7 position scratch 0 8
      positionHigh positionLow mintHigh mintLow oldLocal7 false posRest stack
      positionLocal scratchLocal tempLocal mintLowLocal mintHighLocal
      (by decide) (by decide) (by decide) (by decide) memory visible positionLo positionHi
      (by omega) (by simp; omega) (by simpa using bounds) (by decide) capacity positionFits
  let midMemory := {memory with bytes := middle}
  let midState := frame (memoryAt state memory middle)
    (resultLocals state.frame.locals 7 (newPosition.extractLsb' 0 64) (newPosition.extractLsb' 64 64) false) posRest stack
  have keepLocal (i : Nat) (distinct : 7 ≠ i) : midState.frame.locals[i]? = state.frame.locals[i]? := by
    change (state.frame.locals.setIfInBounds 7 (.i64 (newPosition.extractLsb' 0 64)))[i]? = state.frame.locals[i]?
    exact Array.getElem?_setIfInBounds_ne distinct
  have keepMarket (offset : BitVec 32) (physical : offset = 32 ∨ offset = 40) :
      Memory.loadU 64 8 middle cache offset = Memory.loadU 64 8 memory.bytes cache offset := by
    apply ReceiptSubtraction.load_of_equal_bytes
    · rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
    · rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
    · intro index inside
      apply positionFrame
      · right
        rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
      · left
        rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
  obtain ⟨written, marketTrace, loMarket, hiMarket, marketExact, finalSize, marketFrame⟩ :=
    add_and_copy_debt artifact adder ctx nested limits midState 0 2 cache scratch 32 40
      marketHigh marketLow mintHigh mintLow mintHigh true next stack
      ((keepLocal 0 (by decide)).trans marketLocal)
      ((keepLocal 4 (by decide)).trans scratchLocal)
      ((keepLocal 2 (by decide)).trans mintHighLocal)
      ((keepLocal 3 (by decide)).trans mintLowLocal)
      ((keepLocal 2 (by decide)).trans mintHighLocal)
      (by decide) (by decide) (by decide) (by decide) midMemory rfl
      ((keepMarket 32 (.inl rfl)).trans marketLo) ((keepMarket 40 (.inr rfl)).trans marketHi)
      (by change scratch.toNat + 16 ≤ middle.size; omega)
      (by change cache.toNat + 32 + 8 ≤ middle.size; omega)
      (by change cache.toNat + 40 + 8 ≤ middle.size; omega) (by decide) capacity marketFits
  have keepPosition (offset : BitVec 32) (physical : offset = 0 ∨ offset = 8) :
      Memory.loadU 64 8 written position offset = Memory.loadU 64 8 middle position offset := by
    have finalSize : written.size = middle.size := finalSize
    apply ReceiptSubtraction.load_of_equal_bytes
    · rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
    · rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
    · intro index inside
      apply marketFrame
      · right
        rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
      · right
        rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
  let marketLocals := (resultLocals midState.frame.locals 2 (newMarket.extractLsb' 0 64)
    (newMarket.extractLsb' 64 64) true)
  let afterMarket := frame (memoryAt state memory written) marketLocals [] stack
  have stillMarket : afterMarket.frame.locals[0]? = some (.i32 cache) := by
    simpa only [afterMarket, marketLocals, resultLocals, ReceiptSubtraction.frame, ↓reduceIte,
      Array.getElem?_setIfInBounds_ne (by decide : 3 ≠ 0),
      Array.getElem?_setIfInBounds_ne (by decide : 2 ≠ 0)] using
      (keepLocal 0 (by decide)).trans marketLocal
  have getMarket := getLocal artifact.core guestHost limits afterMarket 0 (.i32 cache) (.call 95 :: rest)
    stack stillMarket
  have positionStart : frame state state.frame.locals
      (addAndCopy 1 7 0 8 false ++ posRest) stack = state := by
    simpa only [positionCode] using origin
  rw [positionStart] at positionTrace
  have advanced := positionTrace.trans (marketTrace.trans (.next getMarket .refl))
  exact ⟨rest, written, advanced, (keepPosition 0 (.inl rfl)).trans loPos,
    (keepPosition 8 (.inr rfl)).trans hiPos, loMarket, hiMarket, posExact, marketExact,
    finalSize.trans middleSize, fun index outsideScratch outsidePosition outsideMarket =>
      (marketFrame index outsideScratch outsideMarket).trans
        (positionFrame index outsideScratch outsidePosition)⟩

end LendingBorrow.PoolBorrowDebt

#audit_soroban_theorem LendingBorrow.PoolBorrowDebt.loaded_borrow_writes_exact_debt_before_entry_ceiling
