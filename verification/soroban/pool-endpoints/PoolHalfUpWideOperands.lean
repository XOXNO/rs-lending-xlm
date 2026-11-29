import PoolHalfUpWideSupport

namespace LendingVerification.PoolHalfUp

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open WideSupport

private abbrev Word := BitVec 64
private abbrev Value := SorobanLean.Wasm.Value
private abbrev frame := @ReceiptSubtraction.frame

private def wordStore (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)

private def operandsBody : List Instr :=
  [.localGet 1, .localGet 2, .call 170, .localSet 1, .localGet 3, .localGet 4, .call 170, .localSet 2,
   .localGet 0, .localGet 5, .localGet 6, .call 170, wordStore 16,
   .localGet 0, .localGet 2, wordStore 8, .localGet 0, .localGet 1, wordStore 0]

private def operandsSignature : FuncType := ⟨#[.i32, .i64, .i64, .i64, .i64, .i64, .i64], none⟩

private theorem operands_shape {wasm : Module} (checked : executionChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 169 ∧ wasm.functions[169 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 169 = .ok operandsSignature ∧ fn.locals = #[] ∧ fn.body = operandsBody := by
  simp only [executionChecked, Bool.and_eq_true] at checked
  have accepted := checked.1.1.1.1.1.2
  change (decide (wasm.imports.size ≤ 169 ∧
      (VM.functionType wasm 169).toOption = some operandsSignature) &&
    (wasm.functions[169 - wasm.imports.size]?).any (fun fn =>
      decide (fn.locals = #[]) && LendingController.PauseSymbol.codeMatches 256 operandsBody fn.body)) = true
      at accepted
  obtain ⟨abi, found⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm 169 = .ok operandsSignature := by
    cases result : VM.functionType wasm 169 <;> simp_all [Except.toOption]
  cases actual : wasm.functions[169 - wasm.imports.size]? with
  | none => simp [actual] at found
  | some fn =>
    rw [actual, Option.any_some, Bool.and_eq_true] at found
    exact ⟨fn, defined, rfl, signature, of_decide_eq_true found.1,
      LendingController.PauseSymbol.code_matches found.2⟩

def wideObject (value : BitVec 128) : GuestObjects.Object := .int256 .signed (widen value)

def wideWire (objects : GuestObjects.Table) (value : BitVec 128) : Word :=
  GuestObjects.reference objects.size (wideObject value).tag

def operandObjects (state : GuestLedger.State) (x y denominator : BitVec 128) : GuestObjects.Table :=
  ((state.objects.push (wideObject x)).push (wideObject y)).push (wideObject denominator)

def operandWires (state : GuestLedger.State) (x y denominator : BitVec 128) : Word × Word × Word :=
  let first := state.objects.push (wideObject x)
  let second := first.push (wideObject y)
  (wideWire state.objects x, wideWire first y, wideWire second denominator)

def withObjects (state : VM.State GuestLedger.State) (objects : GuestObjects.Table) :
    VM.State GuestLedger.State :=
  {state with «host» := {state.host with objects}}

def withBytes (state : VM.State σ) (mem : MemoryState) (bytes : Memory.LinearMemory) : VM.State σ :=
  {state with inst := {state.inst with memory := some {mem with bytes}}}

private theorem store_fits (bytes : Memory.LinearMemory) (ptr offset : BitVec 32) (word : Word)
    (bounds : Memory.effectiveAddress ptr offset + 8 ≤ bytes.size) :
    ∃ written, Memory.store bytes ptr offset 8 word = .ok written := by
  rw [Memory.store, ite_eq_left bounds]
  exact ⟨_, rfl⟩

private theorem store_preserves_disjoint_word {before after : Memory.LinearMemory}
    (ptr readAt writeAt : BitVec 32) (value : Word)
    (stored : Memory.store before ptr writeAt 8 value = .ok after)
    (bounds : Memory.effectiveAddress ptr readAt + 8 ≤ before.size)
    (separate : readAt.toNat + 8 ≤ writeAt.toNat ∨ writeAt.toNat + 8 ≤ readAt.toNat) :
    Memory.loadU 64 8 after ptr readAt = Memory.loadU 64 8 before ptr readAt := by
  obtain ⟨size, _, unchanged⟩ := Memory.store_spec stored
  apply ReceiptSubtraction.load_of_equal_bytes before after ptr readAt bounds (by omega)
  intro index inside
  apply unchanged
  simp only [Memory.effectiveAddress]
  omega

theorem read_wide_object (objects : GuestObjects.Table) (value : BitVec 128)
    (capacity : objects.size < 2^31) :
    GuestInt256.readInt256 (objects.push (wideObject value)) .signed (wideWire objects value) =
      .ok (widen value) := by
  have reads := GuestInt256.read_int256_allocated objects .signed (widen value) capacity
  have objectTag : SorobanLean.Host.Value.rawTag (wideWire objects value) = 71 := by
    simp [wideWire, wideObject, GuestObjects.Object.tag]
  have notSmall : SorobanLean.Host.Value.rawTag (wideWire objects value) ≠ 13 := by rw [objectTag]; decide
  unfold GuestInt256.readInt256
  exact (ite_eq_right notSmall) ▸ reads

/-- Execute the pinned f169 helper, including all three f170 signed widening
calls and all three writes of their actual object handles. The initialized
destination is read back at offsets 0, 8 and 16. The same handles decode to
the exact widened operands in the final object table. -/
theorem loaded_pool_boxes_rounding_operands {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : executionChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (dest : BitVec 32)
    (xHigh xLow yHigh yLow dHigh dLow : Word)
    (rest : List Instr) (saved : List Value) (capacity : 7 ≤ limits.locals)
    (objectRoom : state.host.objects.size + 2 < 2^31)
    (exported : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (bounds : dest.toNat + 24 ≤ memory.bytes.size) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let x := xHigh ++ xLow
    let y := yHigh ++ yLow
    let d := dHigh ++ dLow
    let (xWire, yWire, dWire) := operandWires state.host x y d
    let objects := operandObjects state.host x y d
    ∃ written,
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state state.frame.locals (.call 169 :: rest)
          (.i64 dHigh :: .i64 dLow :: .i64 yHigh :: .i64 yLow :: .i64 xHigh :: .i64 xLow :: .i32 dest :: saved))
        (frame (withObjects (withBytes state memory written) objects)
          state.frame.locals rest saved) ∧
      Memory.loadU 64 8 written dest 0 = .ok xWire ∧
      Memory.loadU 64 8 written dest 8 = .ok yWire ∧
      Memory.loadU 64 8 written dest 16 = .ok dWire ∧
      GuestInt256.readInt256 objects .signed xWire = .ok (widen x) ∧
      GuestInt256.readInt256 objects .signed yWire = .ok (widen y) ∧
      GuestInt256.readInt256 objects .signed dWire = .ok (widen d) ∧
      written.size = memory.bytes.size ∧
      ∀ index, index < dest.toNat ∨ dest.toNat + 24 ≤ index → written[index]? = memory.bytes[index]? := by
  dsimp only
  let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
  let step := VM.step artifact.core guestHost limits
  let x := xHigh ++ xLow
  let y := yHigh ++ yLow
  let d := dHigh ++ dLow
  let first := state.host.objects.push (wideObject x)
  let second := first.push (wideObject y)
  let third := second.push (wideObject d)
  let xWire := wideWire state.host.objects x
  let yWire := wideWire first y
  let dWire := wideWire second d
  let input : List Value := .i64 dHigh :: .i64 dLow :: .i64 yHigh :: .i64 yLow :: .i64 xHigh :: .i64 xLow :: .i32 dest :: saved
  let before := frame state state.frame.locals (.call 169 :: rest) input
  let locals : Array Value := #[.i32 dest, .i64 xLow, .i64 xHigh, .i64 yLow, .i64 yHigh, .i64 dLow, .i64 dHigh]
  let afterXLocals := locals.setIfInBounds 1 (.i64 xWire)
  let afterYLocals := afterXLocals.setIfInBounds 2 (.i64 yWire)
  let entered : VM.State GuestLedger.State := {state with
    frame := {result := none, locals, code := operandsBody}
    callers := {state.frame with code := rest, stack := saved} :: state.callers}
  obtain ⟨fn, defined, found, typed, noLocals, code⟩ := operands_shape checked
  have enters : step before = .next entered := by
    have enter := VM.call_defined_step artifact.core guestHost limits before rest 169 operandsSignature
      fn defined found typed
    simpa [step, before, input, entered, locals, ReceiptSubtraction.frame, operandsSignature, noLocals, code,
      Nat.not_lt.mpr capacity, SorobanLean.Wasm.Value.type] using enter
  let afterDCode := [wordStore 16, .localGet 0, .localGet 2, wordStore 8, .localGet 0, .localGet 1, wordStore 0]
  let afterYCode := .localSet 2 :: .localGet 0 :: .localGet 5 :: .localGet 6 :: .call 170 :: afterDCode
  let afterXCode := .localSet 1 :: .localGet 3 :: .localGet 4 :: .call 170 :: afterYCode
  let xCall := frame entered locals (.call 170 :: afterXCode) [.i64 xHigh, .i64 xLow]
  have preparesX : VM.Advances step entered xCall :=
    LendingController.PauseSymbol.steps_advance (count := 2) rfl
  have callerRoom : 3 ≤ limits.locals := by omega
  have xRoom : entered.host.objects.size < 2^31 := by change state.host.objects.size < 2^31; omega
  obtain ⟨xTrace, xDecoded⟩ := loaded_pool_widens_signed_i128 artifact checked ctx nested limits
    (frame entered locals [] []) xHigh xLow afterXCode [] callerRoom xRoom exported
  let xEnd := frame (withObjects entered first) locals afterXCode [.i64 xWire]
  let yCall := frame (withObjects entered first) afterXLocals (.call 170 :: afterYCode) [.i64 yHigh, .i64 yLow]
  have preparesY : VM.Advances step xEnd yCall :=
    LendingController.PauseSymbol.steps_advance (count := 3) rfl
  have yRoom : (withObjects entered first).host.objects.size < 2^31 := by
    change first.size < 2^31
    simp only [first, Array.size_push]
    omega
  obtain ⟨yTrace, yDecoded⟩ := loaded_pool_widens_signed_i128 artifact checked ctx nested limits
    (frame (withObjects entered first) afterXLocals [] []) yHigh yLow afterYCode [] callerRoom yRoom exported
  let yEnd := frame (withObjects entered second) afterXLocals afterYCode [.i64 yWire]
  let dCall := frame (withObjects entered second) afterYLocals (.call 170 :: afterDCode)
    [.i64 dHigh, .i64 dLow, .i32 dest]
  have preparesD : VM.Advances step yEnd dCall :=
    LendingController.PauseSymbol.steps_advance (count := 4) rfl
  have dRoom : (withObjects entered second).host.objects.size < 2^31 := by
    change second.size < 2^31
    simp only [second, first, Array.size_push]
    omega
  obtain ⟨dTrace, dDecoded⟩ := loaded_pool_widens_signed_i128 artifact checked ctx nested limits
    (frame (withObjects entered second) afterYLocals [] []) dHigh dLow afterDCode [.i32 dest]
      callerRoom dRoom exported
  let boxEnd := frame (withObjects entered third) afterYLocals afterDCode [.i64 dWire, .i32 dest]
  have addrFit (offset : BitVec 32) (le : offset.toNat ≤ 16) :
      Memory.effectiveAddress dest offset + 8 ≤ memory.bytes.size := by
    simp only [Memory.effectiveAddress]
    omega
  have fit16 := addrFit 16 (by decide)
  have fit8 := addrFit 8 (by decide)
  have fit0 := addrFit 0 (by decide)
  obtain ⟨after16, stored16⟩ := store_fits memory.bytes dest 16 dWire fit16
  have ⟨size16, _, untouched16⟩ := Memory.store_spec stored16
  obtain ⟨after8, stored8⟩ := store_fits after16 dest 8 yWire (by omega)
  have ⟨size8, _, untouched8⟩ := Memory.store_spec stored8
  obtain ⟨written, stored0⟩ := store_fits after8 dest 0 xWire (by omega)
  have ⟨size0, _, untouched0⟩ := Memory.store_spec stored0
  let tail16 := [.localGet 0, .localGet 2, wordStore 8, .localGet 0, .localGet 1, wordStore 0]
  let tail8 := [.localGet 0, .localGet 1, wordStore 0]
  let boxState := withObjects entered third
  let just16 := frame (withBytes boxState memory after16) afterYLocals tail16 []
  have writes16 : step boxEnd = .next just16 :=
    ReceiptSubtraction.step_store_i64 artifact.core guestHost limits
      (frame boxState afterYLocals [] []) memory dest 16 dWire after16 tail16 visible stored16
  let pre8 := frame (withBytes boxState memory after16) afterYLocals (wordStore 8 :: tail8) [.i64 yWire, .i32 dest]
  have gets8 : VM.Advances step just16 pre8 := LendingController.PauseSymbol.steps_advance (count := 2) rfl
  let just8 := frame (withBytes boxState memory after8) afterYLocals tail8 []
  have writes8 : step pre8 = .next just8 := by
    let contents := {memory with bytes := after16}
    have initialRead : (frame (withBytes boxState memory after16) afterYLocals [] []).inst.memory =
        some contents := rfl
    have writes : Memory.store contents.bytes dest 8 8 yWire = .ok after8 := stored8
    have next := ReceiptSubtraction.step_store_i64 artifact.core guestHost limits
      (frame (withBytes boxState memory after16) afterYLocals [] []) contents
      dest 8 yWire after8 tail8 initialRead writes
    simpa only [pre8, just8, withBytes, contents, wordStore, ReceiptSubtraction.frame] using next
  let pre0 := frame (withBytes boxState memory after8) afterYLocals [wordStore 0] [.i64 xWire, .i32 dest]
  have gets0 : VM.Advances step just8 pre0 := LendingController.PauseSymbol.steps_advance (count := 2) rfl
  let ended := frame (withBytes boxState memory written) afterYLocals [] []
  have writes0 : step pre0 = .next ended := by
    let contents := {memory with bytes := after8}
    have initialRead : (frame (withBytes boxState memory after8) afterYLocals [] []).inst.memory =
        some contents := rfl
    have writes : Memory.store contents.bytes dest 0 8 xWire = .ok written := stored0
    have next := ReceiptSubtraction.step_store_i64 artifact.core guestHost limits
      (frame (withBytes boxState memory after8) afterYLocals [] []) contents
      dest 0 xWire written [] initialRead writes
    simpa only [pre0, ended, withBytes, contents, wordStore, ReceiptSubtraction.frame] using next
  let resumed := frame (withObjects (withBytes state memory written) third) state.frame.locals rest saved
  have returns : step ended = .next resumed := by
    have endStep := VM.end_function_step artifact.core guestHost limits ended rfl
    simpa [step, ended, resumed, boxState, entered, withObjects, withBytes, ReceiptSubtraction.frame] using endStep
  have boxed : VM.Advances step before boxEnd := by
    exact .next enters (preparesX.trans (xTrace.trans (preparesY.trans
      (yTrace.trans (preparesD.trans dTrace)))))
  have writings : VM.Advances step boxEnd resumed :=
    .next writes16 (gets8.trans (.next writes8 (gets0.trans (.next writes0 (.next returns .refl)))))
  have load16 := ReceiptSubtraction.load_matches_store dest 16 dWire fit16 stored16
  have load8 := ReceiptSubtraction.load_matches_store dest 8 yWire (by omega : Memory.effectiveAddress dest 8 + 8 ≤ after16.size) stored8
  have load0 := ReceiptSubtraction.load_matches_store dest 0 xWire (by omega : Memory.effectiveAddress dest 0 + 8 ≤ after8.size) stored0
  have read16 : Memory.loadU 64 8 written dest 16 = .ok dWire := by
    rw [store_preserves_disjoint_word dest 16 0 xWire stored0 (by omega) (by decide),
      store_preserves_disjoint_word dest 16 8 yWire stored8 (by omega) (by decide)]
    exact load16
  have read8 : Memory.loadU 64 8 written dest 8 = .ok yWire := by
    rw [store_preserves_disjoint_word dest 8 0 xWire stored0 (by omega) (by decide)]
    exact load8
  have exactX := int256_survives_push second (wideObject d) xWire (int256_survives_push first (wideObject y) xWire xDecoded)
  have exactY := int256_survives_push second (wideObject d) yWire yDecoded
  refine ⟨written, boxed.trans writings, load0, read8, read16, exactX, exactY, dDecoded,
    size0.trans (size8.trans size16), ?_⟩
  intro index outside
  rw [untouched0 index (by simp [Memory.effectiveAddress]; omega),
    untouched8 index (by simp [Memory.effectiveAddress]; omega),
    untouched16 index (by simp [Memory.effectiveAddress]; omega)]

end LendingVerification.PoolHalfUp

#audit_soroban_theorem LendingVerification.PoolHalfUp.loaded_pool_boxes_rounding_operands
