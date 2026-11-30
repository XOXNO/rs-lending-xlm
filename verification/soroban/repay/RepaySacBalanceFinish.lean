import RepaySacBalanceDecoder
import RepaySacBalanceEntry
import RepaySacBalanceImport

namespace LendingRepay.SacCalls

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open LendingController.PauseKeyBuilder (atGlobal functionChecked checked_function release16 stackPointerWrite)

private abbrev frame := @ReceiptSubtraction.frame

private def load64 (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)
private def store64 (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)
private def release32 : List Instr :=
  [.localGet 4, .const (.i32 32), .numeric (.bin .i32 .add), .globalSet 0]

private def assertDecoder : List Instr :=
  [.localGet 4, load64 0, .const (.i64 1), .numeric (.rel .i64 .eq),
    .ite none [.unreachable] []]

private def copyDecoded : List Instr :=
  [.localGet 4, load64 16, .localSet 1,
    .localGet 0, .localGet 4, load64 24, store64 8,
    .localGet 0, .localGet 1, store64 0]

def readback : List Instr := assertDecoder ++ copyDecoded ++ release32

private def allocate (size : BitVec 32) (localIndex : Nat) : List Instr :=
  [.globalGet 0, .const (.i32 size), .numeric (.bin .i32 .sub), .localTee localIndex, .globalSet 0]

private theorem allocateSteps (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (old size : BitVec 32) (i : Nat) (rest : List Instr)
    (decl : Global) (found : wasm.globals[0]? = some decl) (mutable : decl.mutable = true)
    (isI32 : decl.init.type = .i32) (pointer : state.inst.globals[0]? = some (.i32 old))
    (localInit : state.frame.locals[i]? = some (.i32 0)) :
    VM.Advances (VM.step wasm callback limits)
      (frame state state.frame.locals (allocate size i ++ rest) state.frame.stack)
      (frame (atGlobal state (old - size))
        (state.frame.locals.setIfInBounds i (.i32 (old - size))) rest state.frame.stack) := by
  let step := VM.step wasm callback limits
  let stack := state.frame.stack
  let adjusted := state.frame.locals.setIfInBounds i (.i32 (old - size))
  let operations := [.const (.i32 size), .numeric (.bin .i32 .sub), .localTee i, .globalSet 0] ++ rest
  have get : step (frame state state.frame.locals (allocate size i ++ rest) stack) =
      .next (frame state state.frame.locals operations (.i32 old :: stack)) := by
    have advice := VM.global_get_step wasm callback limits state operations 0
    simpa only [step, operations, allocate, List.cons_append, pointer, ReceiptSubtraction.frame] using advice
  let atTee := frame state state.frame.locals [] (.i32 (old - size) :: stack)
  have localSet : step (frame state state.frame.locals (.localTee i :: .globalSet 0 :: rest)
      (.i32 (old - size) :: stack)) =
      .next (frame state adjusted (.globalSet 0 :: rest) (.i32 (old - size) :: stack)) := by
    have advice := VM.local_write_step wasm callback limits atTee (.globalSet 0 :: rest) i true
    simpa only [step, atTee, ReceiptSubtraction.frame, localInit, SorobanLean.Wasm.Value.type,
      adjusted, ite_true] using advice
  let readyGlobal := frame state adjusted [] (.i32 (old - size) :: stack)
  have globalSet : step (frame state adjusted (.globalSet 0 :: rest) (.i32 (old - size) :: stack)) =
      .next (frame (atGlobal state (old - size)) adjusted rest stack) := by
    have advice := VM.global_set_step wasm callback limits readyGlobal rest 0
    have addressType : (SorobanLean.Wasm.Value.i32 (old - size)).type = .i32 := rfl
    simpa only [step, readyGlobal, ReceiptSubtraction.frame, found, mutable, isI32,
      addressType, ite_true, atGlobal] using advice
  exact .next get (.next rfl (.next rfl (.next localSet (.next globalSet .refl))))

private def balanceBridgeType : FuncType := ⟨#[.i32, .i64, .i64, .i64], none⟩
private def bridgeOperands : List Instr := [.localGet 4, .localGet 1, .localGet 2, .localGet 3]
private def nativeRest : List Instr := .call 183 :: readback
private def bridgeBody : List Instr := allocate 32 4 ++ bridgeOperands ++ .call 10 :: nativeRest

def balanceBridgeChecked (wasm : Module) : Bool :=
  functionChecked wasm 225 balanceBridgeType #[(1, .i32)] bridgeBody &&
    (wasm.globals[0]?).any (fun decl => decl.mutable && decide (decl.init.type = .i32))

private theorem global_checked {wasm : Module} (checked : balanceBridgeChecked wasm = true) :
    ∃ decl, wasm.globals[0]? = some decl ∧ decl.mutable = true ∧ decl.init.type = .i32 := by
  have global := (Bool.and_eq_true_iff.mp checked).2
  cases known : wasm.globals[0]? with
  | none => simp [known] at global
  | some decl =>
    have accepted : decl.mutable = true ∧ decl.init.type = .i32 := by
      simpa only [known, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] using global
    exact ⟨decl, rfl, accepted⟩

private def nativeSite (state : VM.State σ) (output pointer : BitVec 32)
    (tokenWire vectorWire : Word) (resume : List Instr) : VM.State σ :=
  { atGlobal state (pointer - 32) with
    frame := {
      result := none
      locals := #[.i32 output, .i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire,
        .i32 (pointer - 32)]
      code := .call 10 :: nativeRest
      stack := [.i64 vectorWire, .i64 BalanceRequest.balanceSymbol, .i64 tokenWire, .i32 (pointer - 32)]
    }
    callers := (frame state state.frame.locals resume).frame :: state.callers }

private theorem loaded_enters_native_balance {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28) (check : balanceBridgeChecked controller.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (output pointer : BitVec 32) (tokenWire vectorWire : Word) (resume : List Instr)
    (pointerValue : state.inst.globals[0]? = some (.i32 pointer))
    (room : 5 ≤ limits.locals) :
    VM.Advances (VM.step controller.core callback limits)
      (frame state state.frame.locals (.call 225 :: resume)
        [.i64 vectorWire, .i64 BalanceRequest.balanceSymbol, .i64 tokenWire, .i32 output])
      (nativeSite state output pointer tokenWire vectorWire resume) := by
  obtain ⟨fn, defined, signature, present, declared, body⟩ :=
    checked_function (Bool.and_eq_true_iff.mp check).1
  obtain ⟨decl, found, mutable, typed⟩ := global_checked check
  let step := VM.step controller.core callback limits
  let caller := frame state state.frame.locals []
    [.i64 vectorWire, .i64 BalanceRequest.balanceSymbol, .i64 tokenWire, .i32 output]
  let entered : VM.State σ := {state with
    frame := {
      result := none
      locals := #[.i32 output, .i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire, .i32 0]
      code := bridgeBody
    }
    callers := (frame state state.frame.locals resume).frame :: state.callers}
  have enter : step (frame caller state.frame.locals (.call 225 :: resume) caller.frame.stack) = .next entered := by
    have move := VM.call_defined_step controller.core callback limits caller resume 225
      balanceBridgeType fn defined present signature
    rw [declared, body] at move
    have enough : ¬ 5 > limits.locals := Nat.not_lt.mpr room
    simpa [step, caller, entered, ReceiptSubtraction.frame, balanceBridgeType,
      ValType.zero, SorobanLean.Wasm.Value.type, enough] using move
  let afterAlloc := frame (atGlobal entered (pointer - 32))
    #[.i32 output, .i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire, .i32 (pointer - 32)]
    (bridgeOperands ++ .call 10 :: nativeRest)
  have allocated : VM.Advances step entered afterAlloc :=
    allocateSteps controller.core callback limits entered pointer 32 4 (bridgeOperands ++ .call 10 :: nativeRest)
      decl found mutable typed pointerValue rfl
  have pushed : VM.Advances step afterAlloc (nativeSite state output pointer tokenWire vectorWire resume) :=
    .next rfl (.next rfl (.next rfl (.next rfl .refl)))
  exact .next enter (allocated.trans pushed)

private def withBytes (state : VM.State σ) (memory : MemoryState)
    (bytes : Memory.LinearMemory) : VM.State σ :=
  {state with inst := {state.inst with memory := some {memory with bytes}}}

private theorem store_possible (memory : MemoryState) (output offset : BitVec 32) (value : Word)
    (range : output.toNat + offset.toNat + 8 ≤ memory.bytes.size) :
    ∃ updated, Memory.store memory.bytes output offset 8 value = .ok updated := by
  refine ⟨Memory.writeBytes memory.bytes (output.toNat + offset.toNat)
    (Memory.disassembleLE value.toNat 8), ?_⟩
  simp [Memory.store, Memory.effectiveAddress, range]

private theorem load_after_disjoint_write {before after : Memory.LinearMemory}
    (base loadOffset storeBase storeOffset : BitVec 32) (word : Word)
    (fits : Memory.effectiveAddress base loadOffset + 8 ≤ before.size)
    (disjoint : Memory.effectiveAddress base loadOffset + 8 ≤ Memory.effectiveAddress storeBase storeOffset ∨
      Memory.effectiveAddress storeBase storeOffset + 8 ≤ Memory.effectiveAddress base loadOffset)
    (stored : Memory.store before storeBase storeOffset 8 word = .ok after) :
    Memory.loadU 64 8 after base loadOffset = Memory.loadU 64 8 before base loadOffset := by
  obtain ⟨sameSize, _, unchanged⟩ := Memory.store_spec stored
  apply ReceiptSubtraction.load_of_equal_bytes before after base loadOffset fits (sameSize.symm ▸ fits)
  intro index inside
  apply unchanged
  rcases disjoint with below | above
  · left; omega
  · right; omega

private theorem output_limb_readback
    (memory : MemoryState) (output : BitVec 32) (hi lo : Word)
    (middle finished : Memory.LinearMemory)
    (bounds : output.toNat + 16 ≤ memory.bytes.size)
    (high : Memory.store memory.bytes output 8 8 hi = .ok middle)
    (low : Memory.store middle output 0 8 lo = .ok finished) :
    Memory.loadU 64 8 finished output 8 = .ok hi ∧ Memory.loadU 64 8 finished output 0 = .ok lo := by
  have firstFits : Memory.effectiveAddress output 8 + 8 ≤ memory.bytes.size := by
    simpa [Memory.effectiveAddress, Nat.add_assoc] using bounds
  have middleSize := (Memory.store_spec high).1
  have highFits : Memory.effectiveAddress output 8 + 8 ≤ middle.size := by rwa [middleSize]
  have lowFits : Memory.effectiveAddress output 0 + 8 ≤ middle.size := by
    simp [middleSize, Memory.effectiveAddress]
    omega
  have different : Memory.effectiveAddress output 0 + 8 ≤ Memory.effectiveAddress output 8 := by
    simp [Memory.effectiveAddress]
  rw [load_after_disjoint_write output 8 output 0 lo highFits (.inr different) low]
  exact ⟨ReceiptSubtraction.load_matches_store output 8 hi firstFits high,
    ReceiptSubtraction.load_matches_store output 0 lo lowFits low⟩

set_option maxHeartbeats 500000 in
/-- Execute f225's signed decoder and the successful assertion, then copy its
exact I128 limbs to the caller-requested balance output. -/
theorem loaded_repay_balance_copies_decoded_limbs {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (shape : SacBalanceDecoder.wholeChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (scratch output : BitVec 32)
    (tokenWire vectorWire wire : Word) (bits : BitVec 128)
    (code : state.frame.code = .call 183 :: readback)
    (operands : state.frame.stack = [.i64 wire, .i32 scratch])
    (locals : state.frame.locals = #[.i32 output, .i64 tokenWire, .i64 BalanceRequest.balanceSymbol,
      .i64 vectorWire, .i32 scratch])
    (localRoom : 4 ≤ limits.locals)
    (visible : state.inst.memory = some memory)
    (scratchFits : scratch.toNat + 32 ≤ memory.bytes.size)
    (outputFits : output.toNat + 16 ≤ memory.bytes.size)
    (typed : GuestInt256.decode state.host.objects wire = .ok (.int128 .signed bits)) :
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    ∃ (hi lo : Word) (finalMemory : MemoryState),
      (hi ++ lo) = bits ∧
      Memory.loadU 64 8 finalMemory.bytes output 8 = .ok hi ∧
      Memory.loadU 64 8 finalMemory.bytes output 0 = .ok lo ∧
      VM.Advances (VM.step controller.core callback limits) state
        (frame {state with inst := {state.inst with memory := some finalMemory}}
          #[.i32 output, .i64 lo, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire, .i32 scratch] release32) := by
  intro callback
  let step := VM.step controller.core callback limits
  obtain ⟨hi, lo, first, second, prepared, exactBits, highStore, lowStore, statusStore, decoded⟩ :=
    SacBalanceDecoder.loaded_signed_decoder_call controller shape ctx nested limits state memory
      scratch wire bits readback [] code operands localRoom visible scratchFits typed
  have firstSize := (Memory.store_spec highStore).1
  have secondSize := (Memory.store_spec lowStore).1
  have preparedSize := (Memory.store_spec statusStore).1
  have fits24 : Memory.effectiveAddress scratch 24 + 8 ≤ memory.bytes.size := by
    simpa [Memory.effectiveAddress, Nat.add_assoc] using scratchFits
  have first24 : Memory.effectiveAddress scratch 24 + 8 ≤ first.size := by rwa [firstSize]
  have second24 : Memory.effectiveAddress scratch 24 + 8 ≤ second.size := by rwa [secondSize]
  have first16 : Memory.effectiveAddress scratch 16 + 8 ≤ first.size := by
    simp [firstSize, Memory.effectiveAddress]
    omega
  have second16 : Memory.effectiveAddress scratch 16 + 8 ≤ second.size := by rwa [secondSize]
  have second0 : Memory.effectiveAddress scratch 0 + 8 ≤ second.size := by
    simp [secondSize, firstSize, Memory.effectiveAddress]
    omega
  have high : Memory.loadU 64 8 prepared scratch 24 = .ok hi := by
    rw [load_after_disjoint_write scratch 24 scratch 0 0 second24 (.inr (by simp [Memory.effectiveAddress])) statusStore,
      load_after_disjoint_write scratch 24 scratch 16 lo first24 (.inr (by simp [Memory.effectiveAddress])) lowStore]
    exact ReceiptSubtraction.load_matches_store scratch 24 hi fits24 highStore
  have low : Memory.loadU 64 8 prepared scratch 16 = .ok lo := by
    rw [load_after_disjoint_write scratch 16 scratch 0 0 second16 (.inr (by
      simp [Memory.effectiveAddress])) statusStore]
    exact ReceiptSubtraction.load_matches_store scratch 16 lo first16 lowStore
  have status := ReceiptSubtraction.load_matches_store scratch 0 0 second0 statusStore
  let copyTail := copyDecoded ++ release32
  let available := withBytes state memory prepared
  let readMemory := {memory with bytes := prepared}
  let initial := #[SorobanLean.Wasm.Value.i32 output, .i64 tokenWire, .i64 BalanceRequest.balanceSymbol,
    .i64 vectorWire, .i32 scratch]
  let withLow := #[SorobanLean.Wasm.Value.i32 output, .i64 lo, .i64 BalanceRequest.balanceSymbol,
    .i64 vectorWire, .i32 scratch]
  let pendingFlag := [.const (.i64 1), .numeric (.rel .i64 .eq), .ite none [.unreachable] []] ++ copyTail
  have loadStatus : step (frame available initial (load64 0 :: pendingFlag) [.i32 scratch]) =
      .next (frame available initial pendingFlag [.i64 0]) := by
    exact ReceiptSubtraction.step_load_i64 controller.core callback limits
      (frame available initial []) readMemory scratch 0 0 [] pendingFlag rfl status
  have assertion : VM.Advances step (frame available initial readback) (frame available initial copyTail) :=
    .next rfl (.next loadStatus (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))
  let lowTail := [.localSet 1, .localGet 0, .localGet 4, load64 24, store64 8,
    .localGet 0, .localGet 1, store64 0] ++ release32
  let highTail := [store64 8, .localGet 0, .localGet 1, store64 0] ++ release32
  have loadLow : step (frame available initial (load64 16 :: lowTail) [.i32 scratch]) =
      .next (frame available initial lowTail [.i64 lo]) :=
    ReceiptSubtraction.step_load_i64 controller.core callback limits
      (frame available initial []) readMemory scratch 16 lo [] lowTail rfl low
  have loadHigh : step (frame available withLow (load64 24 :: highTail) [.i32 scratch, .i32 output]) =
      .next (frame available withLow highTail [.i64 hi, .i32 output]) :=
    ReceiptSubtraction.step_load_i64 controller.core callback limits
      (frame available withLow []) readMemory scratch 24 hi [.i32 output] highTail rfl high
  let atOutput := frame available withLow highTail [.i64 hi, .i32 output]
  have operandsReady : VM.Advances step (frame available initial copyTail) atOutput :=
    .next rfl (.next loadLow (.next rfl (.next rfl (.next rfl (.next loadHigh .refl)))))
  have availableFits : output.toNat + 16 ≤ readMemory.bytes.size := by
    dsimp [readMemory]
    rwa [preparedSize, secondSize, firstSize]
  obtain ⟨middle, writeHigh⟩ := store_possible readMemory output 8 hi
    (by simpa [Nat.add_assoc] using availableFits)
  let afterHigh := {memory with bytes := middle}
  have lowestFits : output.toNat + (0#32).toNat + 8 ≤ afterHigh.bytes.size := by
    simp [afterHigh, (Memory.store_spec writeHigh).1]
    omega
  obtain ⟨final, writeLow⟩ := store_possible afterHigh output 0 lo lowestFits
  let writeRest := [.localGet 0, .localGet 1, store64 0] ++ release32
  have storeHighStep : step atOutput = .next (frame (withBytes state memory middle) withLow writeRest) := by
    have move := ReceiptSubtraction.step_store_i64 controller.core callback limits
      (frame available withLow []) readMemory output 8 hi middle writeRest rfl writeHigh
    simpa only [atOutput, step, ReceiptSubtraction.frame, withBytes, readMemory, available, highTail, writeRest, store64, List.cons_append] using move
  have storeLowStep :
      step (frame (withBytes state memory middle) withLow (store64 0 :: release32) [.i64 lo, .i32 output]) =
       .next (frame (withBytes state memory final) withLow release32) := by
    have move := ReceiptSubtraction.step_store_i64 controller.core callback limits
      (frame (withBytes state memory middle) withLow []) afterHigh output 0 lo final release32 rfl writeLow
    simpa only [step, ReceiptSubtraction.frame, withBytes, afterHigh, store64] using move
  have moved : VM.Advances step atOutput (frame (withBytes state memory final) withLow release32) :=
    .next storeHighStep (.next rfl (.next rfl (.next storeLowStep .refl)))
  have firstRead : frame (withBytes state memory prepared) state.frame.locals readback =
      frame available initial readback := by rw [locals]
  change VM.Advances step state (frame (withBytes state memory prepared) state.frame.locals readback) at decoded
  rw [firstRead] at decoded
  obtain ⟨readyHi, readyLo⟩ := output_limb_readback readMemory output hi lo middle final
    availableFits writeHigh writeLow
  exact ⟨hi, lo, {memory with bytes := final}, exactBits, readyHi, readyLo,
    decoded.trans (assertion.trans (operandsReady.trans moved))⟩

private theorem atGlobal_atGlobal (state : VM.State σ) (one two : BitVec 32) :
    atGlobal (atGlobal state one) two = atGlobal state two := by
  simp only [atGlobal, Array.setIfInBounds_setIfInBounds]

private theorem atGlobal_same (state : VM.State σ) (pointer : BitVec 32)
    (present : state.inst.globals[0]? = some (.i32 pointer)) : atGlobal state pointer = state := by
  have presentIndex :=  Array.getElem?_eq_some_iff.mp present
  have same : state.inst.globals.setIfInBounds 0 (.i32 pointer) = state.inst.globals := by
    change state.inst.globals.setIfInBounds 0 (.i32 pointer) = _
    rw [← presentIndex.2]
    simp [Array.setIfInBounds, presentIndex.1]
  cases state with
  | mk f callers inst liveHost =>
    cases inst
    simp only [atGlobal] at same ⊢
    rw [same]

private def measurementResume (state : VM.State GuestLedger.State) (input : ReceiptSubtraction.Input)
    (rest : List Instr) (liveHost : GuestLedger.State) (memory : MemoryState) : VM.State GuestLedger.State :=
  frame {state with «host» := liveHost, inst := {state.inst with memory := some memory}} input.locals rest

private theorem restore_balance_stack {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28) (check : balanceBridgeChecked controller.core = true)
    (callback : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (input : ReceiptSubtraction.Input) (rest : List Instr)
    (pointer : BitVec 32) (written final : MemoryState)
    (childHost : GuestLedger.State) (objects : GuestObjects.Table) (vectorWire lo : Word)
    (pointerValue : state.inst.globals[0]? = some (.i32 pointer)) :
    let source := vectorReturned state input pointer written rest objects vectorWire
    let live := {nativeSite source input.balancePtr (pointer - 16) input.token vectorWire
        (release16 3) with «host» := childHost}
    let returned := frame {live with inst := {live.inst with memory := some final}}
      #[.i32 input.balancePtr, .i64 lo, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire,
        .i32 (pointer - 16 - 32)] release32
    VM.Advances (VM.step controller.core callback limits) returned
      (measurementResume state input rest childHost final) := by
  dsimp only
  obtain ⟨decl, found, mutable, typed⟩ := global_checked check
  let step := VM.step controller.core callback limits
  let source := vectorReturned state input pointer written rest objects vectorWire
  let native := nativeSite source input.balancePtr (pointer - 16) input.token vectorWire (release16 3)
  let live := {native with «host» := childHost, inst := {native.inst with memory := some final}}
  let copied := #[SorobanLean.Wasm.Value.i32 input.balancePtr, .i64 lo, .i64 BalanceRequest.balanceSymbol,
    .i64 vectorWire, .i32 (pointer - 16 - 32)]
  let bridge := frame live copied release32
  let finish32 := frame (atGlobal live (pointer - 16)) copied []
  let f76 := frame (atGlobal {source with «host» := childHost, inst := {source.inst with memory := some final}}
      (pointer - 16)) source.frame.locals (release16 3)
  let finish16 := frame (atGlobal {source with «host» := childHost, inst := {source.inst with memory := some final}}
      pointer) source.frame.locals []
  have reset32 : pointer - 16 - 32 + 32 = pointer - 16 := BitVec.sub_add_cancel _ _
  have reset16 : pointer - 16 + 16 = pointer := BitVec.sub_add_cancel _ _
  have set32 := stackPointerWrite controller.core callback limits (frame live copied [])
    (pointer - 16) [] [] decl found mutable typed
  have pushes32 : VM.Advances step bridge
      (frame live copied [.globalSet 0] [.i32 (pointer - 16 - 32 + 32)]) :=
    .next rfl (.next rfl (.next rfl .refl))
  rw [reset32] at pushes32
  have restoring32 : VM.Advances step bridge finish32 :=
    pushes32.trans (.next set32 .refl)
  have resumed32 : step finish32 = .next f76 := by
    have resumes := VM.end_function_step controller.core callback limits finish32 rfl
    simpa [step, finish32, f76, live, native, nativeSite, source, vectorReturned, vectorEntry,
      ReceiptSubtraction.frame, atGlobal] using resumes
  have sets16 := stackPointerWrite controller.core callback limits (frame f76 f76.frame.locals [])
    pointer [] [] decl found mutable typed
  have pushes16 : VM.Advances step f76
      (frame f76 f76.frame.locals [.globalSet 0] [.i32 (pointer - 16 + 16)]) :=
    .next rfl (.next rfl (.next rfl .refl))
  rw [reset16] at pushes16
  have restoring16 : VM.Advances step f76 finish16 := by
    apply pushes16.trans
    refine .next sets16 ?_
    unfold finish16 f76
    simpa [ReceiptSubtraction.frame, atGlobal] using (VM.Advances.refl (step := step))
  have resumed16 : step finish16 = .next (measurementResume state input rest childHost final) := by
    have resumes := VM.end_function_step controller.core callback limits finish16 rfl
    have restored : state.inst.globals.setIfInBounds 0
        (SorobanLean.Wasm.Value.i32 pointer) = state.inst.globals :=
      congrArg (fun (s : VM.State GuestLedger.State) => s.inst.globals) (atGlobal_same state pointer pointerValue)
    simpa [step, finish16, source, vectorReturned, vectorEntry, measurementResume,
      ReceiptSubtraction.frame, atGlobal, restored] using resumes
  exact restoring32.trans (.next resumed32 (restoring16.trans (.next resumed16 .refl)))

private theorem encode_exact_signed (table : GuestObjects.Table) (bits : BitVec 128)
    (room : table.size < 2^31) :
    ∃ wire objects, GuestInt256.encode table (.int128 .signed bits) = .ok (wire, objects) ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed bits) := by
  change ∃ wire objects, GuestInt256.encodeInt128 table .signed bits = .ok (wire, objects) ∧ _
  rw [GuestInt256.encode_int128_spec]
  by_cases fits : -(2^55 : Int) ≤ bits.toInt ∧ bits.toInt < 2^55
  · refine ⟨SorobanLean.Host.Value.pack (bits.setWidth 56) 11, table, ite_eq_left fits, ?_⟩
    unfold GuestInt256.decode
    rw [SorobanLean.Host.Value.rawTag_pack]
    change Except.ok (RuntimeVal.int128 .signed
      (ScalarCodec.extendSmall .signed 128 (SorobanLean.Host.Value.body
        (SorobanLean.Host.Value.pack (bits.setWidth 56) 11)))) = _
    rw [SorobanLean.Host.Value.body_pack, (ScalarCodec.signed_fits_small bits (by decide)).2 fits]
  · let object : GuestObjects.Object := .int128 .signed bits
    let result := table.push object
    let wire := GuestObjects.reference table.size 69
    refine ⟨wire, result, ?_, ?_⟩
    · rw [ite_eq_right fits]
      simp [wire, result, object, GuestObjects.alloc, GuestObjects.Object.tag, room, ScalarCodec.int128ObjectTag]
    · have found : GuestObjects.lookup result wire = .ok object := by
        unfold wire result
        rw [GuestObjects.lookup_reference _ _ _ room]
        simp [object, GuestObjects.Object.tag, ScalarCodec.int128ObjectTag]
      have tag : SorobanLean.Host.Value.rawTag wire = 69 := GuestObjects.rawTag_reference _ _
      unfold GuestInt256.decode wire
      rw [GuestObjects.rawTag_reference]
      change (GuestInt256.readInt128Object result .signed wire).map (RuntimeVal.int128 .signed) = _
      simp [GuestInt256.readInt128Object, ScalarCodec.int128ObjectTag, found, object, tag,
        Bind.bind, Except.bind, Pure.pure, Except.pure, Except.map]

set_option maxHeartbeats 900000 in
/-- Execute the full f76 guest call on a successful linked native SAC balance,
including both canonical signed word encodings, before restoring f213. -/
theorem loaded_repay_balance_returns_exact_limbs {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (entryCheck : balanceEntryChecked controller.core = true)
    (bridgeCheck : balanceBridgeChecked controller.core = true)
    (decoderCheck : SacBalanceDecoder.wholeChecked controller.core = true)
    (helperCheck : BalanceRequest.controllerBalanceRequestsChecked controller.core = true)
    (vectorCheck : BalanceRequest.controllerBalanceVectorImportChecked controller.core = true)
    (sacCheck : controllerSacImportChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun e =>
      e.name == "memory" && e.kind == .memory && e.index == 0) = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (input : ReceiptSubtraction.Input) (rest : List Instr) (pointer : BitVec 32) (memory : MemoryState)
    (pointerValue : state.inst.globals[0]? = some (.i32 pointer)) (visible : state.inst.memory = some memory)
    (vectorBounds : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (noWrap : (pointer - 16).toNat + 16 < 2^32)
    (scratchBounds : (pointer - 16 - 32).toNat + 32 ≤ memory.bytes.size)
    (outputBounds : input.balancePtr.toNat + 16 ≤ memory.bytes.size)
    (room : 5 ≤ limits.locals) (token pool : Auth.ContractId) (tokenIndex : Nat)
    (tokenPresent : state.host.objects[tokenIndex]? = some (.contractAddress token))
    (tokenWord : input.token = GuestObjects.reference tokenIndex 77)
    (poolWord : GuestInt256.decode state.host.objects input.pool = .ok (.contractAddress pool))
    (objectRoom : state.host.objects.size + 1 < 2^31)
    (available : sacAlreadyOnStack state.host token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) state.host = .ok .stellarAsset)
    (balance : SacContractBalance.BalanceValue)
    (existing : SacContractBalance.read (sacContext ctx token).storage state.host.store pool = .ok (some balance)) :
    let nested := LinkedLedger.runChild registry ctx fuel (depth + 1)
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    ∃ vectorObjects, (vectorObjects : GuestObjects.Table).size = state.host.objects.size + 1 ∧
      ∀ next bits, nested (sacBalanceRequest token pool) {state.host with objects := vectorObjects} =
          (.ok (.int128 .signed bits), next) →
        ∃ (hi lo : Word) (finalHost : GuestLedger.State) (finalMemory : MemoryState),
          hi ++ lo = bits ∧
          RuntimeVal.int128 .signed bits = StellarAsset.intValue balance.amount ∧
          Memory.loadU 64 8 finalMemory.bytes input.balancePtr 8 = .ok hi ∧
          Memory.loadU 64 8 finalMemory.bytes input.balancePtr 0 = .ok lo ∧
          VM.Advances (VM.step controller.core callback limits)
            (frame state input.locals (.call 76 :: rest) [.i64 input.pool, .i64 input.token, .i32 input.balancePtr])
            (measurementResume state input rest finalHost finalMemory) ∧
          finalHost.classic = state.host.classic ∧
          (state.host.signedAuthorization = none → finalHost.signedAuthorization = none) ∧
          ∀ slot, (Storage.valueAt finalHost.store slot).map (·.value) =
            (Storage.valueAt state.host.store slot).map (·.value) := by
  intro nested callback
  let step := VM.step controller.core callback limits
  obtain ⟨written, vectorWire, vectorObjects, entered, size, allocatedObjects, request⟩ :=
    loaded_repay_balance_returns_singleton_vector controller entryCheck helperCheck vectorCheck memoryExported
      ctx nested limits state input rest pointer memory pointerValue visible vectorBounds noWrap
      (by omega) token pool tokenIndex tokenPresent tokenWord poolWord (by omega)
  refine ⟨vectorObjects, allocatedObjects, ?_⟩
  intro next bits nativeReturned
  let vector := vectorReturned state input pointer written rest vectorObjects vectorWire
  have stackPointerValue : vector.inst.globals[0]? = some (.i32 (pointer - 16)) := by
    change (state.inst.globals.setIfInBounds 0 (.i32 (pointer - 16)))[0]? = _
    exact Array.getElem?_setIfInBounds_self_of_lt (Array.getElem?_eq_some_iff.mp pointerValue).1
  have setup := loaded_enters_native_balance controller bridgeCheck callback limits vector input.balancePtr
    (pointer - 16) input.token vectorWire (release16 3) stackPointerValue room
  have startNative : VM.Advances step vector
      (nativeSite vector input.balancePtr (pointer - 16) input.token vectorWire (release16 3)) := setup
  let site := nativeSite vector input.balancePtr (pointer - 16) input.token vectorWire (release16 3)
  let scratch := pointer - 16 - 32
  obtain ⟨wire, objects, encoded, typed⟩ := encode_exact_signed vectorObjects bits (by
    rw [allocatedObjects]
    exact objectRoom)
  let finalHost := {next with objects}
  let afterRead := {
    site with
    «host» := finalHost
    frame := {site.frame with code := nativeRest, stack := [.i64 wire, .i32 scratch]}}
  have imported : step site = .next afterRead :=
    loaded_repay_successful_balance_import controller sacCheck memoryExported registry ctx fuel depth limits
      site token pool input.token vectorWire wire bits objects scratch nativeRest rfl request next nativeReturned encoded
  obtain ⟨hi, lo, finalMemory, exactBits, loadHigh, loadLow, copied⟩ :=
    loaded_repay_balance_copies_decoded_limbs controller decoderCheck ctx nested limits afterRead written scratch
      input.balancePtr input.token vectorWire wire bits rfl rfl rfl (by omega) rfl
      (by rw [size]; exact scratchBounds) (by rwa [size]) typed
  have resumed := restore_balance_stack controller bridgeCheck callback limits state input rest pointer
    written finalMemory finalHost vectorObjects vectorWire lo pointerValue
  have effects := linked_sac_balance_effect registry ctx fuel depth {state.host with objects := vectorObjects}
    next token pool (.int128 .signed bits) balance available resolved existing nativeReturned
  exact ⟨hi, lo, finalHost, finalMemory, exactBits, effects.1, loadHigh, loadLow,
    entered.trans (startNative.trans (.next imported (copied.trans resumed))),
    effects.2.1, effects.2.2.1, effects.2.2.2⟩

/-- Execute f76 with readable admitted SAC balance and successful TTL operations. -/
theorem loaded_repay_balance_reads_existing_balance {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (entryCheck : balanceEntryChecked controller.core = true)
    (bridgeCheck : balanceBridgeChecked controller.core = true)
    (decoderCheck : SacBalanceDecoder.wholeChecked controller.core = true)
    (helperCheck : BalanceRequest.controllerBalanceRequestsChecked controller.core = true)
    (vectorCheck : BalanceRequest.controllerBalanceVectorImportChecked controller.core = true)
    (sacCheck : controllerSacImportChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun e =>
      e.name == "memory" && e.kind == .memory && e.index == 0) = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (input : ReceiptSubtraction.Input) (rest : List Instr) (pointer : BitVec 32) (memory : MemoryState)
    (pointerValue : state.inst.globals[0]? = some (.i32 pointer)) (visible : state.inst.memory = some memory)
    (vectorBounds : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (noWrap : (pointer - 16).toNat + 16 < 2^32)
    (scratchBounds : (pointer - 16 - 32).toNat + 32 ≤ memory.bytes.size)
    (outputBounds : input.balancePtr.toNat + 16 ≤ memory.bytes.size)
    (room : 5 ≤ limits.locals) (token pool : Auth.ContractId) (tokenIndex : Nat)
    (tokenPresent : state.host.objects[tokenIndex]? = some (.contractAddress token))
    (tokenWord : input.token = GuestObjects.reference tokenIndex 77)
    (poolWord : GuestInt256.decode state.host.objects input.pool = .ok (.contractAddress pool))
    (objectRoom : state.host.objects.size + 1 < 2^31)
    (available : sacAlreadyOnStack state.host token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) state.host = .ok .stellarAsset)
    (balance : SacContractBalance.BalanceValue)
    (existing : SacContractBalance.read (sacContext ctx token).storage state.host.store pool = .ok (some balance))
    (contractLive : ∃ ttl,
      ContractTtl.extendBoth (sacContext ctx token).ttlContext
        (GuestExecutableStorage.effectiveReferences state.host.store state.host.contractTtl)
        (sacContext ctx token).time token (6 * 17280) (7 * 17280) = .ok ttl)
    (entryLive : ∃ store,
      SacContractBalance.extend (sacContext ctx token).storage (sacContext ctx token).time state.host.store pool =
        .ok store) :
    let nested := LinkedLedger.runChild registry ctx fuel (depth + 1)
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    ∃ (hi lo : Word) (finalHost : GuestLedger.State) (finalMemory : MemoryState),
      hi ++ lo = BitVec.ofInt 128 balance.amount ∧
      Memory.loadU 64 8 finalMemory.bytes input.balancePtr 8 = .ok hi ∧
      Memory.loadU 64 8 finalMemory.bytes input.balancePtr 0 = .ok lo ∧
      VM.Advances (VM.step controller.core callback limits)
        (frame state input.locals (.call 76 :: rest) [.i64 input.pool, .i64 input.token, .i32 input.balancePtr])
        (measurementResume state input rest finalHost finalMemory) ∧
      finalHost.classic = state.host.classic ∧
      (state.host.signedAuthorization = none → finalHost.signedAuthorization = none) ∧
      ∀ slot, (Storage.valueAt finalHost.store slot).map (·.value) =
        (Storage.valueAt state.host.store slot).map (·.value) := by
  intro nested callback
  obtain ⟨vectorObjects, _, proof⟩ := loaded_repay_balance_returns_exact_limbs controller
    entryCheck bridgeCheck decoderCheck helperCheck vectorCheck sacCheck memoryExported registry
    ctx fuel depth limits state input rest pointer memory pointerValue visible vectorBounds noWrap
    scratchBounds outputBounds room token pool tokenIndex tokenPresent tokenWord poolWord objectRoom
    available resolved balance existing
  obtain ⟨readState, nativeReturned⟩ := linked_repay_existing_balance_succeeds registry ctx fuel
    depth state.host token pool balance available resolved existing contractLive entryLive vectorObjects
  obtain ⟨hi, lo, finalHost, finalMemory, bits, _, high, low, advances, stable, auth, store⟩ :=
    proof readState (BitVec.ofInt 128 balance.amount) nativeReturned
  exact ⟨hi, lo, finalHost, finalMemory, bits, high, low, advances, stable, auth, store⟩

end LendingRepay.SacCalls

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_balance_copies_decoded_limbs

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_balance_returns_exact_limbs

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_balance_reads_existing_balance
