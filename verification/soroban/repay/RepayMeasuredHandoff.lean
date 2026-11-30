import ReceiptEncoding
import SorobanLean.ProofAudit

namespace LendingRepay.MeasuredHandoff

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame
private abbrev value32 := SorobanLean.Wasm.Value.i32
private abbrev value64 := SorobanLean.Wasm.Value.i64

private def allocate (size : BitVec 32) (localIndex : Nat) : List Instr :=
  [.globalGet 0, .const (.i32 size), .numeric (.bin .i32 .sub), .localTee localIndex, .globalSet 0]

private def wrapperOperands : List Instr := [.localGet 1, .localGet 0]
private def wrapperAfterCall : List Instr :=
  [.localGet 1, .memory (.load .i64 8 false 3 0), .const (.i64 1), .numeric (.rel .i64 .eq),
   .ite none [.unreachable] [], .localGet 1, .memory (.load .i64 8 false 3 8),
   .localGet 1, .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0]
private def wrapperCode : List Instr :=
  allocate 16 1 ++ wrapperOperands ++ .call 277 :: wrapperAfterCall
private def wrapperType : FuncType := ⟨#[.i32], some .i64⟩
private def wrapperLocals : Array (Nat × ValType) := #[(1, .i32), (1, .i64)]
private def serializerType : FuncType := ⟨#[.i32, .i32], none⟩
private def serializerLocals : Array (Nat × ValType) := #[(2, .i32), (3, .i64)]

def serializeArguments : List Instr := [.localGet 1, .localGet 4, .call 214]
private def measurementCall : List Instr :=
  [.localGet 7, .localGet 2, .localGet 0, .localGet 9, .localGet 12, .localGet 10,
   .const (.i32 14), .call 213]
def storesAsset : List Instr :=
  [.localGet 3, .localGet 6, .memory (.store .i32 4 2 296),
   .localGet 3, .localGet 2, .memory (.store .i64 8 3 288)]

private def repayBlock (wasm : Module) : Option (List Instr) := do
  let entry ← wasm.exports.find? (·.name == "repay")
  guard (entry.kind == .func && entry.index == 409 && wasm.imports.size ≤ entry.index)
  let fn ← wasm.functions[entry.index - wasm.imports.size]?
  let [.block none body, .unreachable] := fn.body.drop 5 | none
  return body

private def repayLeg (wasm : Module) : Option (List Instr) := do
  let body ← repayBlock wasm
  body.findSome? fun
    | .loop none code => code.findSome? fun
        | .ite none positive [] => some positive
        | _ => none
    | _ => none

def repayAfterMeasurement (wasm : Module) : Option (List Instr) := do
  let code ← repayLeg wasm
  let offset ← (List.range code.length).find? fun offset =>
    ReceiptSubtraction.checksPrefix (measurementCall ++ storesAsset ++ serializeArguments ++ [.call 9, .localSet 1])
      (code.drop offset)
  return code.drop (offset + measurementCall.length)

private def functionChecked (wasm : Module) (index : Nat) (ty : FuncType)
    (locals : Array (Nat × ValType)) (bodyChecked : List Instr → Bool) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some ty) &&
    (wasm.functions[index - wasm.imports.size]?).any fun fn => decide (fn.locals = locals) && bodyChecked fn.body

private theorem checkedFunction {wasm : Module} {index : Nat} {ty : FuncType}
    {locals : Array (Nat × ValType)} {bodyChecked : List Instr → Bool}
    (checked : functionChecked wasm index ty locals bodyChecked = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ wasm.functions[index - wasm.imports.size]? = some fn ∧
      VM.functionType wasm index = .ok ty ∧ fn.locals = locals ∧ bodyChecked fn.body = true := by
  obtain ⟨abi, function⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have declaration : VM.functionType wasm index = .ok ty := by
    cases type : VM.functionType wasm index <;> simp_all [Except.toOption]
  cases found : wasm.functions[index - wasm.imports.size]? with
  | none => simp [found] at function
  | some fn =>
    obtain ⟨declares, body⟩ : fn.locals = locals ∧ bodyChecked fn.body = true := by
      simpa only [found, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] using function
    exact ⟨fn, defined, rfl, declaration, declares, body⟩

private def wrapperFlat : List Instr := allocate 16 1 ++ wrapperOperands ++ [.call 277] ++ wrapperAfterCall.take 4

private def wrapperChecked (body : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix wrapperFlat body &&
    match body.drop wrapperFlat.length with
    | .ite none [.unreachable] [] :: rest =>
      ReceiptSubtraction.checksPrefix (wrapperAfterCall.drop 5) rest &&
        decide (rest.length = (wrapperAfterCall.drop 5).length)
    | _ => false

private theorem wrapperShape {body : List Instr} (checked : wrapperChecked body = true) :
    body = wrapperCode := by
  obtain ⟨flat, tail⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨remaining, rfl⟩ := ReceiptSubtraction.checked_has_prefix flat
  change (match (wrapperFlat ++ remaining).drop wrapperFlat.length with
    | .ite none [.unreachable] [] :: rest =>
      ReceiptSubtraction.checksPrefix (wrapperAfterCall.drop 5) rest &&
        decide (rest.length = (wrapperAfterCall.drop 5).length)
    | _ => false) = true at tail
  rw [List.drop_left] at tail
  split at tail
  · obtain ⟨found, length⟩ := Bool.and_eq_true_iff.mp tail
    obtain ⟨suffix, rfl⟩ := ReceiptSubtraction.checked_has_prefix found
    have count := of_decide_eq_true length
    simp only [List.length_append] at count
    obtain rfl := List.length_eq_zero_iff.mp (show suffix.length = 0 by omega)
    rfl
  · contradiction

def checked (wasm : Module) : Bool :=
  (repayAfterMeasurement wasm).isSome &&
  functionChecked wasm 214 wrapperType wrapperLocals wrapperChecked &&
  functionChecked wasm 277 serializerType serializerLocals
    (ReceiptSubtraction.checksPrefix (allocate 32 2 ++ ReceiptSubtraction.poolReadAmount ++ [.call 136])) &&
  (wasm.globals[0]?).any (fun decl => decl.mutable && decide (decl.init.type = .i32))

private def stackPointer (state : VM.State σ) (address : BitVec 32) : VM.State σ :=
  {state with inst := {state.inst with globals := state.inst.globals.setIfInBounds 0 (.i32 address)}}

private theorem getLocal (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : SorobanLean.Wasm.Value) (rest : List Instr)
    (stored : state.frame.locals[index]? = some value) :
    VM.step wasm callback limits (frame state state.frame.locals (.localGet index :: rest) state.frame.stack) =
      .next (frame state state.frame.locals rest (value :: state.frame.stack)) := by
  have advance := VM.local_get_step wasm callback limits state rest index
  simpa only [ReceiptSubtraction.frame, stored] using advance

private theorem allocateSteps (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (old size : BitVec 32) (i : Nat) (rest : List Instr)
    (decl : Global) (found : wasm.globals[0]? = some decl) (mutable : decl.mutable = true)
    (isI32 : decl.init.type = .i32) (pointer : state.inst.globals[0]? = some (.i32 old))
    (localInit : state.frame.locals[i]? = some (.i32 0)) :
    VM.Advances (VM.step wasm callback limits)
      (frame state state.frame.locals (allocate size i ++ rest) state.frame.stack)
      (frame (stackPointer state (old - size))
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
  let atGlobal := frame state adjusted [] (.i32 (old - size) :: stack)
  have globalSet : step (frame state adjusted (.globalSet 0 :: rest) (.i32 (old - size) :: stack)) =
      .next (frame (stackPointer state (old - size)) adjusted rest stack) := by
    have advice := VM.global_set_step wasm callback limits atGlobal rest 0
    have addressType : (value32 (old - size)).type = .i32 := rfl
    simpa only [step, atGlobal, ReceiptSubtraction.frame, found, mutable, isI32,
      addressType, ite_true, stackPointer] using advice
  exact .next get (.next rfl (.next rfl (.next localSet (.next globalSet .refl))))

private theorem pointerAtZero (state : VM.State σ) (current next : BitVec 32)
    (found : state.inst.globals[0]? = some (.i32 current)) :
    (stackPointer state next).inst.globals[0]? = some (.i32 next) := by
  unfold stackPointer
  exact Array.getElem?_setIfInBounds_self_of_lt (Array.getElem?_eq_some_iff.mp found).1

def serializerCallers (state : VM.State σ) (base : BitVec 32) (accumulator : Word)
    (rest : List Instr) : List VM.Frame :=
  {result := some .i64, locals := #[.i32 (base + 256), .i32 (base - 16), .i64 0], code := wrapperAfterCall} ::
  {state.frame with code := rest, stack := .i64 accumulator :: state.frame.stack} :: state.callers

private def serializerReady (state : VM.State σ) (base : BitVec 32) (accumulator : Word)
    (repayRest serializerRest : List Instr) : VM.State σ :=
  { stackPointer state (base - 16 - 32) with
    frame := {
      result := none
      locals := ReceiptSubtraction.poolEncoderLocals (base - 16) (base + 256) (base - 16 - 32)
      code := ReceiptSubtraction.poolReadAmount ++ Instr.call 136 :: serializerRest }
    callers := serializerCallers state base accumulator repayRest }

set_option maxHeartbeats 1500000 in
/-- Follow the actual Repay loop into f214 and f277 before their first receipt read. -/
theorem loaded_repay_reaches_serializer {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checks : checked controller.core = true) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (base : BitVec 32) (accumulator : Word) (rest : List Instr)
    (site : repayAfterMeasurement controller.core = some (storesAsset ++ serializeArguments ++ rest))
    (code : state.frame.code = serializeArguments ++ rest)
    (pointer : state.inst.globals[0]? = some (.i32 base))
    (action : state.frame.locals[4]? = some (.i32 (base + 256)))
    (vector : state.frame.locals[1]? = some (.i64 accumulator))
    (room : 7 ≤ limits.locals) :
    ∃ fn restAtEncoder,
      controller.core.functions[277 - controller.core.imports.size]? = some fn ∧
      fn.body = allocate 32 2 ++ (ReceiptSubtraction.poolReadAmount ++ Instr.call 136 :: restAtEncoder) ∧
      (repayAfterMeasurement controller.core).isSome = true ∧
      VM.Advances (VM.step controller.core callback limits) state
        (serializerReady state base accumulator rest restAtEncoder) := by
  simp only [checked, Bool.and_eq_true] at checks
  obtain ⟨⟨⟨_, wrapper⟩, serializer⟩, global⟩ := checks
  obtain ⟨wrap, wrapEntry, wrapFound, wrapSig, wrapLocals, wrapCode⟩ := checkedFunction wrapper
  obtain ⟨serial, serialEntry, serialFound, serialSig, serialLocals, serialPrefix⟩ := checkedFunction serializer
  have wrapperBody := wrapperShape wrapCode
  obtain ⟨restAtEncoder, serialBody⟩ := ReceiptSubtraction.checked_has_prefix serialPrefix
  have serialBody : serial.body = allocate 32 2 ++ (ReceiptSubtraction.poolReadAmount ++ Instr.call 136 :: restAtEncoder) := by
    simpa only [List.append_assoc, List.singleton_append] using serialBody
  obtain ⟨globalDecl, globalFound, globalMutable, globalType⟩ :
      ∃ decl, controller.core.globals[0]? = some decl ∧ decl.mutable = true ∧ decl.init.type = .i32 := by
    cases found : controller.core.globals[0]? with
    | none => simp [found] at global
    | some decl =>
      obtain ⟨writable, ty⟩ : decl.mutable = true ∧ decl.init.type = .i32 := by
        simpa only [found, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] using global
      exact ⟨decl, rfl, writable, ty⟩
  let step := VM.step controller.core callback limits
  let wrapFrame : VM.Frame := {result := some .i64, locals := #[.i32 (base + 256), .i32 0, .i64 0], code := wrapperCode}
  let suspended := {state.frame with code := rest, stack := .i64 accumulator :: state.frame.stack}
  let wrapStart := {state with frame := wrapFrame, callers := suspended :: state.callers}
  let parentAtAction := frame state state.frame.locals (.localGet 4 :: .call 214 :: rest)
    (.i64 accumulator :: state.frame.stack)
  let parentAtWrap := frame state state.frame.locals (.call 214 :: rest)
    (.i32 (base + 256) :: .i64 accumulator :: state.frame.stack)
  have getAccumulator : step state = .next parentAtAction := by
    have get := getLocal controller.core callback limits state 1 (.i64 accumulator) (.localGet 4 :: .call 214 :: rest) vector
    have normal : frame state state.frame.locals (.localGet 1 :: .localGet 4 :: .call 214 :: rest)
        state.frame.stack = state := by
      change frame state state.frame.locals (serializeArguments ++ rest) state.frame.stack = state
      rw [← code]
      cases state with
      | mk callFrame callers inst live => cases callFrame; rfl
    rw [normal] at get
    exact get
  have getAction : step parentAtAction = .next parentAtWrap := by
    have get := getLocal controller.core callback limits parentAtAction 4 (.i32 (base + 256)) (.call 214 :: rest) action
    exact get
  have enterWrap : step parentAtWrap = .next wrapStart := by
    have raw := VM.call_defined_step controller.core callback limits parentAtWrap rest 214 wrapperType wrap
      wrapEntry wrapFound wrapSig
    rw [wrapLocals] at raw
    have enough : ¬ (limits.locals < 3) := by omega
    simpa [step, parentAtWrap, wrapStart, wrapFrame, suspended, ReceiptSubtraction.frame, wrapperType,
      wrapperLocals, wrapperBody, enough, SorobanLean.Wasm.Value.type, ValType.zero] using raw
  let afterWrapAlloc := frame (stackPointer wrapStart (base - 16))
    #[.i32 (base + 256), .i32 (base - 16), .i64 0] (wrapperOperands ++ .call 277 :: wrapperAfterCall)
  have allocWrap : VM.Advances step wrapStart afterWrapAlloc := by
    have raw := allocateSteps controller.core callback limits wrapStart base 16 1
      (wrapperOperands ++ .call 277 :: wrapperAfterCall) globalDecl globalFound globalMutable globalType pointer rfl
    exact raw
  let afterWrapGet := frame afterWrapAlloc afterWrapAlloc.frame.locals
    (.localGet 0 :: .call 277 :: wrapperAfterCall) [.i32 (base - 16)]
  let atSerialCall := frame afterWrapAlloc afterWrapAlloc.frame.locals
    (.call 277 :: wrapperAfterCall) [.i32 (base + 256), .i32 (base - 16)]
  have getOutput : step afterWrapAlloc = .next afterWrapGet := rfl
  have getInput : step afterWrapGet = .next atSerialCall := rfl
  let serialStart := {atSerialCall with
    frame := {
      result := none
      locals := #[.i32 (base - 16), .i32 (base + 256), .i32 0, .i32 0, .i64 0, .i64 0, .i64 0]
      code := allocate 32 2 ++ (ReceiptSubtraction.poolReadAmount ++ Instr.call 136 :: restAtEncoder)}
    callers := serializerCallers state base accumulator rest }
  have enterSerial : step atSerialCall = .next serialStart := by
    have raw := VM.call_defined_step controller.core callback limits atSerialCall wrapperAfterCall 277
      serializerType serial serialEntry serialFound serialSig
    rw [serialLocals] at raw
    have enough : ¬ limits.locals < 7 := Nat.not_lt.mpr room
    have formed : (#[.i32 (base - 16), .i32 (base + 256)] : Array SorobanLean.Wasm.Value) ++
        (Array.replicate 2 (.i32 0) ++ Array.replicate 3 (.i64 0)) =
          #[.i32 (base - 16), .i32 (base + 256), .i32 0, .i32 0, .i64 0, .i64 0, .i64 0] := rfl
    simp [atSerialCall, afterWrapAlloc, wrapStart, ReceiptSubtraction.frame, serializerType,
      serializerLocals, serialBody, stackPointer, wrapFrame, suspended,
      enough, SorobanLean.Wasm.Value.type, ValType.zero] at raw
    simp only [BitVec.ofNat_eq_ofNat] at formed
    rw [formed] at raw
    exact raw
  have serialPointer : serialStart.inst.globals[0]? = some (.i32 (base - 16)) :=
    pointerAtZero state base (base - 16) pointer
  have allocSerial : VM.Advances step serialStart (serializerReady state base accumulator rest restAtEncoder) := by
    have raw := allocateSteps controller.core callback limits serialStart (base - 16) 32 2
      (ReceiptSubtraction.poolReadAmount ++ Instr.call 136 :: restAtEncoder) globalDecl globalFound globalMutable globalType
      serialPointer rfl
    have sameGlobals : (state.inst.globals.setIfInBounds 0 (.i32 (base - 16))).setIfInBounds 0
          (.i32 (base - 16 - 32)) = state.inst.globals.setIfInBounds 0 (.i32 (base - 16 - 32)) := by
      simp only [Array.setIfInBounds_setIfInBounds]
    have sameLocals :
        (#[.i32 (base - 16), .i32 (base + 256), .i32 0, .i32 0, .i64 0, .i64 0, .i64 0] :
          Array SorobanLean.Wasm.Value).setIfInBounds 2 (.i32 (base - 16 - 32)) =
            ReceiptSubtraction.poolEncoderLocals (base - 16) (base + 256) (base - 16 - 32) := rfl
    simpa only [step, serializerReady, serializerCallers, serialStart, atSerialCall, afterWrapAlloc,
      wrapStart, ReceiptSubtraction.frame, stackPointer, sameGlobals, sameLocals] using raw
  refine ⟨serial, restAtEncoder, serialFound, serialBody, by simp [site], ?_⟩
  exact .next getAccumulator (.next getAction (.next enterWrap
    (allocWrap.trans (.next getOutput (.next getInput (.next enterSerial allocSerial))))))

private def receiptEncoderReady (state : VM.State σ) (out input scratch : BitVec 32)
    (receipt : BitVec 128) (rest : List Instr) : VM.State σ :=
  let locals := ReceiptSubtraction.poolEncoderLocals out input scratch
  frame state (locals.setIfInBounds 3 (.i32 (scratch + 8))) (.call 136 :: rest)
    [.i64 (receipt.extractLsb' 64 64), .i64 (receipt.extractLsb' 0 64), .i32 (scratch + 8)]

private theorem readsReceipt (module : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (out input scratch : BitVec 32) (memory : MemoryState) (receipt : BitVec 128)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes input 16 = .ok (receipt.extractLsb' 0 64))
    (high : Memory.loadU 64 8 memory.bytes input 24 = .ok (receipt.extractLsb' 64 64)) :
    VM.Advances (VM.step module callback limits)
      (frame state (ReceiptSubtraction.poolEncoderLocals out input scratch)
        (ReceiptSubtraction.poolReadAmount ++ Instr.call 136 :: rest))
      (receiptEncoderReady state out input scratch receipt rest) := by
  let step := VM.step module callback limits
  let locals := ReceiptSubtraction.poolEncoderLocals out input scratch
  let adjusted := locals.setIfInBounds 3 (.i32 (scratch + 8))
  let parent := frame state adjusted [] []
  let lowRead := Instr.memory (.load .i64 8 false 3 16)
  let highRead := Instr.memory (.load .i64 8 false 3 24)
  let lo := receipt.extractLsb' 0 64
  let hi := receipt.extractLsb' 64 64
  let afterLow := [.localGet 1, highRead, .call 136] ++ rest
  have readLo : step (frame state adjusted (lowRead :: afterLow)
       [.i32 input, .i32 (scratch + 8)]) =
      .next (frame state adjusted afterLow [.i64 lo, .i32 (scratch + 8)]) :=
    ReceiptSubtraction.step_load_i64 module callback limits parent memory input 16 lo
      [.i32 (scratch + 8)] afterLow visible low
  have readHi : step (frame state adjusted (highRead :: .call 136 :: rest)
       [.i32 input, .i64 lo, .i32 (scratch + 8)]) =
      .next (receiptEncoderReady state out input scratch receipt rest) :=
    ReceiptSubtraction.step_load_i64 module callback limits parent memory input 24 hi
      [.i64 lo, .i32 (scratch + 8)] (.call 136 :: rest) visible high
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next readLo (.next rfl (.next readHi .refl)))))))

/-- From the real Repay continuation after preparing the asset fields, follow
    f214, f277, and the checked f136 signed i128 encoder. Both limbs read by
    f277 are the words already present in the measured-receipt slot. -/
theorem loaded_repay_encodes_measured_receipt {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (checks : checked controller.core = true)
    (encoder : ReceiptEncoding.controllerReceiptEncoderChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base : BitVec 32) (accumulator : Word) (rest : List Instr)
    (memory : MemoryState) (receipt : BitVec 128)
    (site : repayAfterMeasurement controller.core = some (storesAsset ++ serializeArguments ++ rest))
    (code : state.frame.code = serializeArguments ++ rest)
    (pointer : state.inst.globals[0]? = some (.i32 base))
    (action : state.frame.locals[4]? = some (.i32 (base + 256)))
    (vector : state.frame.locals[1]? = some (.i64 accumulator))
    (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes (base + 272) 0 = .ok (receipt.extractLsb' 0 64))
    (high : Memory.loadU 64 8 memory.bytes (base + 272) 8 = .ok (receipt.extractLsb' 64 64))
    (noWrap : base.toNat + 288 ≤ 2^32)
    (inputBounds : base.toNat + 288 ≤ memory.bytes.size)
    (outputBounds : (base - 16 - 32 + 8).toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 7 ≤ limits.locals) (objectsRoom : state.host.objects.size < 2^31) :
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    ∃ wire objects written final,
      VM.Advances (VM.step controller.core callback limits) state final ∧
      final.callers = serializerCallers state base accumulator rest ∧
      final.host = {state.host with objects} ∧
      final.inst = {(stackPointer state (base - 16 - 32)).inst with
        memory := some {memory with bytes := written}} ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed receipt) ∧
      (objects = if ReceiptEncoding.needsObject (receipt.extractLsb' 64 64) (receipt.extractLsb' 0 64) = 0#32
        then state.host.objects else state.host.objects.push (.int128 .signed receipt)) ∧
      Memory.loadU 64 8 written (base - 16 - 32 + 8) 0 = .ok 0 ∧
      Memory.loadU 64 8 written (base - 16 - 32 + 8) 8 = .ok wire ∧
      ∃ intermediate,
        Memory.store memory.bytes (base - 16 - 32 + 8) 0 8 (0#64) = .ok intermediate ∧
        Memory.store intermediate (base - 16 - 32 + 8) 8 8 wire = .ok written := by
  intro callback
  let scratch := base - 16 - 32
  let step := VM.step controller.core callback limits
  obtain ⟨_, encoderRest, _, _, _, reached⟩ :=
    loaded_repay_reaches_serializer controller checks callback limits state base accumulator rest
      site code pointer action vector localsRoom
  let entered := serializerReady state base accumulator rest encoderRest
  have reached : VM.Advances step state entered := reached
  have enteredMemory : entered.inst.memory = some memory := visible
  obtain ⟨readLow, readHigh⟩ :=
    ReceiptSubtraction.pool_amount_loads_after_receipt base memory.bytes memory.bytes receipt
      noWrap inputBounds inputBounds (fun _ _ _ => rfl) low high
  let ready := receiptEncoderReady entered (base - 16) (base + 256) scratch receipt encoderRest
  have read : VM.Advances step entered ready := by
    have pref := readsReceipt controller.core callback limits entered (base - 16) (base + 256) scratch
      memory receipt encoderRest enteredMemory readLow readHigh
    exact pref
  have readyInst : ready.inst = entered.inst := rfl
  have readyHost : ready.host = entered.host := rfl
  have readyCode : ready.frame.code = .call 136 :: encoderRest := rfl
  have readyStack : ready.frame.stack = [.i64 (receipt.extractLsb' 64 64),
      .i64 (receipt.extractLsb' 0 64), .i32 (scratch + 8)] := rfl
  have readyVisible : ready.inst.memory = some memory := by rw [readyInst]; exact enteredMemory
  have localCapacity : 3 ≤ limits.locals := by omega
  have objectCapacity : ready.host.objects.size < 2^31 := by rw [readyHost]; exact objectsRoom
  obtain ⟨wire, objects, written, decoded, status, value, encoded, allocation, stores⟩ :=
    ReceiptEncoding.loaded_signed_i128_call ReceiptEncoding.controllerReceiptEncoderSite controller
      encoder ctx nested limits ready memory (scratch + 8)
      (receipt.extractLsb' 64 64) (receipt.extractLsb' 0 64) [] encoderRest readyCode readyStack
      readyVisible outputBounds localCapacity (fun _ => objectCapacity)
  let final := frame {ready with
    «host» := {ready.host with objects}
    inst := {ready.inst with memory := some {memory with bytes := written}}}
    ready.frame.locals encoderRest []
  have encoded : VM.Advances step ready final := encoded
  have resumed : ready.callers = entered.callers := rfl
  refine ⟨wire, objects, written, final, reached.trans (read.trans encoded), resumed, ?_, ?_, ?_, ?_,
    status, value, stores⟩
  · change {ready.host with objects} = {state.host with objects}
    rw [readyHost]
    rfl
  · change {ready.inst with memory := some {memory with bytes := written}} =
      {(stackPointer state scratch).inst with memory := some {memory with bytes := written}}
    rw [readyInst]
    rfl
  · rw [BitVec.extractLsb'_append_extractLsb'] at decoded
    exact decoded
  · rw [readyHost, BitVec.extractLsb'_append_extractLsb'] at allocation
    exact allocation

private theorem storeI32 (module : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (address offset word : BitVec 32)
    (bytes : Memory.LinearMemory) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (visible : state.inst.memory = some memory)
    (written : Memory.store memory.bytes address offset 4 word = .ok bytes) :
    VM.step module callback limits
      (frame state state.frame.locals (.memory (.store .i32 4 2 offset) :: rest)
        (.i32 word :: .i32 address :: tail)) =
      .next (frame {state with inst := {state.inst with memory := some {memory with bytes}}}
        state.frame.locals rest tail) := by
  let op := MemoryOp.store .i32 4 2 offset
  have response : Operands.evalMemory op state.inst.memory (.i32 word :: .i32 address :: tail) =
      .ok (some {memory with bytes}, tail) := by
    rw [visible]
    change (do
      let contents ← (Memory.store memory.bytes address offset 4 word).mapError Trap.memory
      pure (some {memory with bytes := contents}, tail)) = _
    rw [written]
    rfl
  let before := frame state state.frame.locals (.memory op :: rest) (.i32 word :: .i32 address :: tail)
  let execution : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory op state.inst.memory (.i32 word :: .i32 address :: tail)
    return .next (frame {state with inst := {state.inst with memory}} state.frame.locals rest stack)
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [response]
  rfl

private theorem storesAfterMeasurement (module : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (base hub : BitVec 32) (token : Word)
    (afterHub actionMemory : Memory.LinearMemory) (rest : List Instr)
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (hubLocal : state.frame.locals[6]? = some (.i32 hub))
    (tokenLocal : state.frame.locals[2]? = some (.i64 token))
    (visible : state.inst.memory = some memory)
    (hubStore : Memory.store memory.bytes base 296 4 hub = .ok afterHub)
    (tokenStore : Memory.store afterHub base 288 8 token = .ok actionMemory) :
    VM.Advances (VM.step module callback limits)
      (frame state state.frame.locals (storesAsset ++ rest) state.frame.stack)
      (frame {state with inst := {state.inst with memory := some {memory with bytes := actionMemory}}}
        state.frame.locals rest state.frame.stack) := by
  let step := VM.step module callback limits
  let stack := state.frame.stack
  let remaining := [.localGet 3, .localGet 2, .memory (.store .i64 8 3 288)] ++ rest
  let atHub := frame state state.frame.locals
    (.localGet 6 :: .memory (.store .i32 4 2 296) :: remaining) (.i32 base :: stack)
  have getBase : step (frame state state.frame.locals (storesAsset ++ rest) stack) = .next atHub :=
    getLocal module callback limits state 3 (.i32 base) _ baseLocal
  have getHub : step atHub =
      .next (frame state state.frame.locals (.memory (.store .i32 4 2 296) :: remaining)
        (.i32 hub :: .i32 base :: stack)) :=
    getLocal module callback limits atHub 6 (.i32 hub) _ hubLocal
  let hubWritten := frame {state with inst := {state.inst with memory := some {memory with bytes := afterHub}}}
    state.frame.locals remaining stack
  have writeHub : step
      (frame state state.frame.locals (.memory (.store .i32 4 2 296) :: remaining)
        (.i32 hub :: .i32 base :: stack)) = .next hubWritten :=
    storeI32 module callback limits state memory base 296 hub afterHub stack remaining visible hubStore
  let atToken := frame hubWritten state.frame.locals
    (.localGet 2 :: .memory (.store .i64 8 3 288) :: rest) (.i32 base :: stack)
  have baseAgain : step hubWritten = .next atToken := by
    exact getLocal module callback limits hubWritten 3 (.i32 base) _ baseLocal
  have getToken : step atToken = .next (frame hubWritten state.frame.locals
      (.memory (.store .i64 8 3 288) :: rest) (.i64 token :: .i32 base :: stack)) :=
    getLocal module callback limits atToken 2 (.i64 token) _ tokenLocal
  have writeToken : step (frame hubWritten state.frame.locals
      (.memory (.store .i64 8 3 288) :: rest) (.i64 token :: .i32 base :: stack)) =
      .next (frame {state with inst := {state.inst with memory := some {memory with bytes := actionMemory}}}
        state.frame.locals rest stack) :=
    ReceiptSubtraction.step_store_i64_with_tail module callback limits hubWritten {memory with bytes := afterHub}
      base 288 token actionMemory stack rest rfl tokenStore
  exact .next getBase (.next getHub (.next writeHub (.next baseAgain (.next getToken (.next writeToken .refl)))))

private theorem receiptSurvives (memory beforeToken afterToken : Memory.LinearMemory)
    (base hub : BitVec 32) (token : Word) (receipt : BitVec 128)
    (hubStore : Memory.store memory base 296 4 hub = .ok beforeToken)
    (tokenStore : Memory.store beforeToken base 288 8 token = .ok afterToken)
    (low : Memory.loadU 64 8 memory (base + 272) 0 = .ok (receipt.extractLsb' 0 64))
    (high : Memory.loadU 64 8 memory (base + 272) 8 = .ok (receipt.extractLsb' 64 64))
    (noWrap : base.toNat + 288 ≤ 2^32) (bounds : base.toNat + 288 ≤ memory.size) :
    Memory.loadU 64 8 afterToken (base + 272) 0 = .ok (receipt.extractLsb' 0 64) ∧
    Memory.loadU 64 8 afterToken (base + 272) 8 = .ok (receipt.extractLsb' 64 64) := by
  obtain ⟨sizeHub, _, untouchedHub⟩ := Memory.store_spec hubStore
  obtain ⟨sizeToken, _, untouchedToken⟩ := Memory.store_spec tokenStore
  have receiptBase : (base + 272).toNat = base.toNat + 272 := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change base.toNat + 272 < 2^32; omega)
  have unchanged : ∀ i, i < base.toNat + 288 → afterToken[i]? = memory[i]? := by
    intro i fit
    rw [untouchedToken _ (Or.inl (by
      change i < base.toNat + 288
      exact fit))]
    apply untouchedHub
    left
    change i < base.toNat + 296
    omega
  have atZero : Memory.effectiveAddress (base + 272) 0 = base.toNat + 272 := by
    rw [Memory.effectiveAddress, receiptBase]
    rfl
  have atEight : Memory.effectiveAddress (base + 272) 8 = base.toNat + 280 := by
    rw [Memory.effectiveAddress, receiptBase]
    change base.toNat + 272 + 8 = base.toNat + 280
    omega
  constructor
  · rw [ReceiptSubtraction.load_of_equal_bytes memory afterToken (base + 272) 0
        (by rw [atZero]; omega) (by rw [atZero, sizeToken, sizeHub]; omega)]
    · exact low
    · intro index fit
      rw [atZero]
      exact unchanged _ (by omega)
  · rw [ReceiptSubtraction.load_of_equal_bytes memory afterToken (base + 272) 8
        (by rw [atEight]; omega) (by rw [atEight, sizeToken, sizeHub]; omega)]
    · exact high
    · intro index fit
      rw [atEight]
      exact unchanged _ (by omega)

private theorem storeExists (memory : Memory.LinearMemory) (base offset : BitVec 32)
    (count : Nat) (word : BitVec width) (inBounds : Memory.effectiveAddress base offset + count ≤ memory.size) :
    ∃ written, Memory.store memory base offset count word = .ok written := by
  cases result : Memory.store memory base offset count word with
  | ok written => exact ⟨written, rfl⟩
  | error trap =>
    have failure := (Memory.store_trap_iff memory base offset count word).mp result
    omega

/-- From the actual f409 continuation just after f213 has written the two
    measured limbs, save the hub ID and token address, then run through
    f214 and f277 to the exact signed value written by f136. The returned
    state has no ledger, event, authorization, or classic-state change
    beyond the input continuation's state. -/
theorem loaded_repay_serializes_after_measurement {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (checks : checked controller.core = true)
    (encoder : ReceiptEncoding.controllerReceiptEncoderChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base hub : BitVec 32) (token accumulator : Word) (rest : List Instr)
    (memory : MemoryState) (receipt : BitVec 128)
    (site : repayAfterMeasurement controller.core = some state.frame.code)
    (code : state.frame.code = storesAsset ++ (serializeArguments ++ rest))
    (pointer : state.inst.globals[0]? = some (.i32 base))
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (hubLocal : state.frame.locals[6]? = some (.i32 hub))
    (tokenLocal : state.frame.locals[2]? = some (.i64 token))
    (action : state.frame.locals[4]? = some (.i32 (base + 256)))
    (vector : state.frame.locals[1]? = some (.i64 accumulator))
    (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes (base + 272) 0 = .ok (receipt.extractLsb' 0 64))
    (high : Memory.loadU 64 8 memory.bytes (base + 272) 8 = .ok (receipt.extractLsb' 64 64))
    (noWrap : base.toNat + 288 ≤ 2^32)
    (inputBounds : base.toNat + 300 ≤ memory.bytes.size)
    (outputBounds : (base - 16 - 32 + 8).toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 7 ≤ limits.locals) (objectsRoom : state.host.objects.size < 2^31) :
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    ∃ hubWritten actionMemory wire objects intermediate written final,
      Memory.store memory.bytes base 296 4 hub = .ok hubWritten ∧
      Memory.store hubWritten base 288 8 token = .ok actionMemory ∧
      Memory.store actionMemory (base - 16 - 32 + 8) 0 8 (0#64) = .ok intermediate ∧
      Memory.store intermediate (base - 16 - 32 + 8) 8 8 wire = .ok written ∧
      VM.Advances (VM.step controller.core callback limits) state final ∧
      final.callers = serializerCallers state base accumulator rest ∧
      final.host = {state.host with objects} ∧
      final.inst = {(stackPointer state (base - 16 - 32)).inst with
        memory := some {memory with bytes := written}} ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed receipt) ∧
      (objects = if ReceiptEncoding.needsObject (receipt.extractLsb' 64 64) (receipt.extractLsb' 0 64) = 0#32
        then state.host.objects else state.host.objects.push (.int128 .signed receipt)) ∧
      Memory.loadU 64 8 written (base - 16 - 32 + 8) 0 = .ok 0 ∧
      Memory.loadU 64 8 written (base - 16 - 32 + 8) 8 = .ok wire := by
  intro callback
  let step := VM.step controller.core callback limits
  have originalBounds : base.toNat + 288 ≤ memory.bytes.size := by omega
  obtain ⟨hubWritten, hubStore⟩ := storeExists memory.bytes base 296 4 hub (by
    change base.toNat + 296 + 4 ≤ memory.bytes.size
    omega)
  have sameHubSize := (Memory.store_spec hubStore).1
  obtain ⟨actionMemory, tokenStore⟩ := storeExists hubWritten base 288 8 token (by
    change base.toNat + 288 + 8 ≤ hubWritten.size
    rw [sameHubSize]
    omega)
  have actionBounds : base.toNat + 288 ≤ actionMemory.size := by
    rw [(Memory.store_spec tokenStore).1, sameHubSize]
    omega
  have actionOutputBounds : (base - 16 - 32 + 8).toNat + 16 ≤ actionMemory.size := by
    rw [(Memory.store_spec tokenStore).1, sameHubSize]
    exact outputBounds
  obtain ⟨stillLow, stillHigh⟩ :=
    receiptSurvives memory.bytes hubWritten actionMemory base hub token receipt
      hubStore tokenStore low high noWrap originalBounds
  let actionMem := {memory with bytes := actionMemory}
  let next := frame {state with inst := {state.inst with memory := some actionMem}}
    state.frame.locals (serializeArguments ++ rest) state.frame.stack
  have writes : VM.Advances step state next := by
    have prepared := storesAfterMeasurement controller.core callback limits state memory base hub token
      hubWritten actionMemory (serializeArguments ++ rest) baseLocal hubLocal tokenLocal visible hubStore tokenStore
    have initial : frame state state.frame.locals (storesAsset ++ (serializeArguments ++ rest)) state.frame.stack = state := by
      rw [← code]
      cases state with
      | mk callFrame callers inst live => cases callFrame; rfl
    rw [initial] at prepared
    exact prepared
  have atSite : repayAfterMeasurement controller.core = some (storesAsset ++ serializeArguments ++ rest) := by
    rw [site, code, List.append_assoc]
  obtain ⟨wire, objects, written, final, encoding, callers, hostState, instanceState, decoded, allocation,
      header, value, intermediate, storeHeader, storeValue⟩ :=
    loaded_repay_encodes_measured_receipt controller checks encoder ctx nested limits next base accumulator rest
      actionMem receipt atSite rfl pointer action vector rfl stillLow stillHigh noWrap actionBounds
      actionOutputBounds localsRoom objectsRoom
  refine ⟨hubWritten, actionMemory, wire, objects, intermediate, written, final, hubStore, tokenStore,
    storeHeader, storeValue, writes.trans encoding, ?_, hostState, instanceState, decoded, allocation,
    header, value⟩
  exact callers

private def restoreMeasurement : List Instr :=
  [.localGet 7, .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0]

private def measurementBalanceCalls : List Instr :=
  [.localGet 7, .localGet 1, .localGet 3, .call 76,
   .localGet 7, .memory (.load .i64 8 false 3 0), .localSet 8,
   .localGet 7, .memory (.load .i64 8 false 3 8), .localSet 9,
   .localGet 1, .localGet 2, .localGet 3, .localGet 4, .localGet 5, .call 187,
   .localGet 7, .localGet 1, .localGet 3, .call 76]

private def measurementArithmetic : List Instr :=
  ReceiptSubtraction.calculation ++ .brIf 1 :: ReceiptSubtraction.writeback

def measurementFinish (wasm : Module) : Option (List Instr) := do
  guard (wasm.imports.size ≤ 213)
  let entry ← wasm.functions[213 - wasm.imports.size]?
  let .block none block :: _ := entry.body.drop 5 | none
  let .ite none positive [] :: _ := block.drop 9 | none
  guard (ReceiptSubtraction.checksPrefix measurementBalanceCalls positive)
  return positive.drop measurementBalanceCalls.length

private def isReturn : Instr → Bool
  | .ret => true
  | _ => false

private def beforeMeasurementReturn : List Instr := measurementArithmetic ++ restoreMeasurement

def measurementReturnChecked (wasm : Module) : Bool :=
  (measurementFinish wasm).any fun code =>
    ReceiptSubtraction.checksPrefix beforeMeasurementReturn code.dropLast &&
      decide (code.dropLast.length = beforeMeasurementReturn.length) && code.getLast?.any isReturn

private theorem checkedMeasurementReturn {wasm : Module} (accepted : measurementReturnChecked wasm = true) :
    measurementFinish wasm = some (measurementArithmetic ++ restoreMeasurement ++ [.ret]) := by
  cases found : measurementFinish wasm with
  | none => simp [measurementReturnChecked, found] at accepted
  | some code =>
    simp only [measurementReturnChecked, found, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] at accepted
    obtain ⟨⟨flat, size⟩, returns⟩ := accepted
    have last : code.getLast? = some .ret := by
      cases present : code.getLast? with
      | none => simp [present] at returns
      | some instruction =>
        rw [present, Option.any_some] at returns
        cases instruction <;> simp_all [isReturn]
    obtain ⟨instructions, rfl⟩ := List.getLast?_eq_some_iff.mp last
    have removeReturn : (instructions ++ [Instr.ret]).dropLast = instructions := by
      rw [List.dropLast_append_cons]
      change instructions ++ [] = instructions
      exact List.append_nil instructions
    rw [removeReturn] at flat size
    obtain ⟨later, rfl⟩ := ReceiptSubtraction.checked_has_prefix flat
    simp only [List.length_append] at size
    obtain rfl := List.length_eq_zero_iff.mp (show later.length = 0 by omega)
    rfl

private theorem restoresAndReturns (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (scratch base : BitVec 32) (caller : VM.Frame) (ancestors : List VM.Frame)
    (atLocal : state.frame.locals[7]? = some (.i32 scratch))
    (fits : scratch + 16 = base) (unit : state.frame.result = none)
    (callers : state.callers = caller :: ancestors)
    (decl : Global) (found : wasm.globals[0]? = some decl) (writable : decl.mutable = true)
    (typed : decl.init.type = .i32) :
    VM.Advances (VM.step wasm callback limits)
      (frame state state.frame.locals (restoreMeasurement ++ [.ret]))
      {stackPointer state base with frame := caller, callers := ancestors} := by
  let step := VM.step wasm callback limits
  let remaining : List Instr := [.const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0, .ret]
  let clean := frame state state.frame.locals []
  have load : step (frame state state.frame.locals (restoreMeasurement ++ [.ret])) =
      .next (frame state state.frame.locals remaining [.i32 scratch]) :=
    getLocal wasm callback limits clean 7 (.i32 scratch) remaining atLocal
  let beforeSet := frame state state.frame.locals [] [.i32 (scratch + 16)]
  let written := stackPointer state base
  have set : step (frame state state.frame.locals [.globalSet 0, .ret] [.i32 (scratch + 16)]) =
      .next (frame written state.frame.locals [.ret]) := by
    have advanced := VM.global_set_step wasm callback limits beforeSet [.ret] 0
    have ty : (value32 base).type = .i32 := rfl
    simpa only [step, beforeSet, ReceiptSubtraction.frame, found, writable, typed, ty,
      ite_true, stackPointer, written, fits] using advanced
  have resume : step (frame written state.frame.locals [.ret]) =
      .next {written with frame := caller, callers := ancestors} := by
    let afterSet := frame written state.frame.locals []
    have returned := VM.return_step wasm callback limits afterSet []
    have reached := VM.branch_to_function wasm callback limits afterSet []
    simp only [afterSet, written, stackPointer, ReceiptSubtraction.frame, unit, callers] at returned reached
    rw [reached] at returned
    change VM.step wasm callback limits (frame written state.frame.locals [.ret]) =
      .next {written with frame := caller, callers := ancestors}
    simpa only [written, stackPointer, ReceiptSubtraction.frame, unit, callers, Option.toList,
      List.nil_append] using returned
  exact .next load (.next rfl (.next rfl (.next set (.next resume .refl))))

/-- Compute the exact representable post-minus-pre signed i128 from an
    already reached f213 post-balance frame and resume its exact Repay caller. -/
theorem loaded_repay_returns_measured_difference {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (checks : checked controller.core = true)
    (returnCheck : measurementReturnChecked controller.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (base : BitVec 32) (caller : VM.Frame) (ancestors : List VM.Frame)
    (input : ReceiptSubtraction.Input) (memory : MemoryState) (postHi postLo : Word)
    (code : measurementFinish controller.core = some state.frame.code)
    (frameLocals : state.frame.locals = input.locals)
    (frameStack : state.frame.stack = [])
    (callerFrame : state.callers = caller :: ancestors)
    (callerSite : repayAfterMeasurement controller.core = some caller.code)
    (unit : state.frame.result = none)
    (out : input.resultPtr = base + 272)
    (restores : input.balancePtr + 16 = base)
    (visible : state.inst.memory = some memory)
    (loadedHigh : Memory.loadU 64 8 memory.bytes input.balancePtr 8 = .ok postHi)
    (loadedLow : Memory.loadU 64 8 memory.bytes input.balancePtr 0 = .ok postLo)
    (bounds : (base + 272).toNat + 16 ≤ memory.bytes.size)
    (safe : (postHi ++ postLo).ssubOverflow (input.preHigh ++ input.preLow) = false) :
    let receipt := (postHi ++ postLo) - (input.preHigh ++ input.preLow)
    ∃ middle written final,
      receipt.toInt = (postHi ++ postLo).toInt - (input.preHigh ++ input.preLow).toInt ∧
      Memory.store memory.bytes (base + 272) 0 8 (receipt.extractLsb' 0 64) = .ok middle ∧
      Memory.store middle (base + 272) 8 8 (receipt.extractLsb' 64 64) = .ok written ∧
      VM.Advances (VM.step controller.core callback limits) state final ∧
      repayAfterMeasurement controller.core = some final.frame.code ∧
      final = {stackPointer state base with
        frame := caller
        callers := ancestors
        inst := {(stackPointer state base).inst with memory := some {memory with bytes := written}}} := by
  intro receipt
  have global := (Bool.and_eq_true_iff.mp checks).2
  obtain ⟨decl, found, writable, typed⟩ :
      ∃ decl, controller.core.globals[0]? = some decl ∧ decl.mutable = true ∧ decl.init.type = .i32 := by
    cases present : controller.core.globals[0]? with
    | none => simp [present] at global
    | some decl =>
      obtain ⟨writable, typed⟩ : decl.mutable = true ∧ decl.init.type = .i32 := by
        simpa only [present, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] using global
      exact ⟨decl, rfl, writable, typed⟩
  have frameCode : state.frame.code = measurementArithmetic ++ restoreMeasurement ++ [.ret] :=
    Option.some.inj (code.symm.trans (checkedMeasurementReturn returnCheck))
  have fits : input.resultPtr.toNat + 16 ≤ memory.bytes.size := by rw [out]; exact bounds
  obtain ⟨middle, written, allLow, allHigh, measured⟩ :=
    ReceiptSubtraction.writes_checked_receipt controller.core callback limits state input memory postHi postLo
      (restoreMeasurement ++ [.ret]) visible loadedHigh loadedLow fits safe
  let resultState := frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
    (input.afterCalculation postHi postLo) (restoreMeasurement ++ [.ret])
  have fromState : frame state input.locals
      (ReceiptSubtraction.calculation ++ .brIf 1 :: ReceiptSubtraction.writeback ++ (restoreMeasurement ++ [.ret])) =
        state := by
    rw [← frameLocals, ← frameStack]
    have hs : ReceiptSubtraction.calculation ++ .brIf 1 :: ReceiptSubtraction.writeback ++ (restoreMeasurement ++ [.ret]) =
        state.frame.code := by rw [frameCode, measurementArithmetic]; rfl
    rw [hs]
    cases state with
    | mk callFrame callers inst live => cases callFrame; rfl
  have measured : VM.Advances (VM.step controller.core callback limits) state resultState :=
    fromState ▸ measured
  have retainsLocal : resultState.frame.locals[7]? = some (.i32 input.balancePtr) := by
    change (((input.locals.setIfInBounds 1 (.i64 postHi)).setIfInBounds 2 (.i64 postLo)).setIfInBounds 3 _)[7]? = _
    rw [Array.getElem?_setIfInBounds_ne (by decide : 3 ≠ 7),
      Array.getElem?_setIfInBounds_ne (by decide : 2 ≠ 7),
      Array.getElem?_setIfInBounds_ne (by decide : 1 ≠ 7)]
    rfl
  have resumed := restoresAndReturns controller.core callback limits resultState input.balancePtr base caller ancestors
    retainsLocal restores unit callerFrame decl found writable typed
  rw [out] at allLow allHigh
  exact ⟨middle, written, _, BitVec.toInt_sub_of_not_ssubOverflow (by simp [safe]),
    allLow, allHigh, measured.trans resumed, callerSite, rfl⟩

/-- The checked f213 post-balance frame computes the exact measured signed
    difference and returns to its suspended f409 frame. The same receipt is
    then serialized through the actual f214, f277, and f136 calls. -/
theorem loaded_repay_serializes_exact_balance_difference {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (checks : checked controller.core = true)
    (returnCheck : measurementReturnChecked controller.core = true)
    (encoder : ReceiptEncoding.controllerReceiptEncoderChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base hub : BitVec 32)
    (caller : VM.Frame) (ancestors : List VM.Frame)
    (input : ReceiptSubtraction.Input) (memory : MemoryState) (postHi postLo token accumulator : Word)
    (rest : List Instr)
    (code : measurementFinish controller.core = some state.frame.code)
    (locals : state.frame.locals = input.locals) (stack : state.frame.stack = [])
    (callerFrame : state.callers = caller :: ancestors)
    (callerSite : repayAfterMeasurement controller.core = some caller.code)
    (callerCode : caller.code = storesAsset ++ (serializeArguments ++ rest))
    (unit : state.frame.result = none)
    (out : input.resultPtr = base + 272)
    (restores : input.balancePtr + 16 = base)
    (stackPtr : state.inst.globals[0]? = some (.i32 input.balancePtr))
    (baseLocal : caller.locals[3]? = some (.i32 base))
    (hubLocal : caller.locals[6]? = some (.i32 hub))
    (tokenLocal : caller.locals[2]? = some (.i64 token))
    (action : caller.locals[4]? = some (.i32 (base + 256)))
    (vector : caller.locals[1]? = some (.i64 accumulator))
    (visible : state.inst.memory = some memory)
    (loadedHigh : Memory.loadU 64 8 memory.bytes input.balancePtr 8 = .ok postHi)
    (loadedLow : Memory.loadU 64 8 memory.bytes input.balancePtr 0 = .ok postLo)
    (safe : (postHi ++ postLo).ssubOverflow (input.preHigh ++ input.preLow) = false)
    (noWrap : base.toNat + 288 ≤ 2^32)
    (inputBounds : base.toNat + 300 ≤ memory.bytes.size)
    (outputBounds : (base - 16 - 32 + 8).toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 7 ≤ limits.locals) (objectsRoom : state.host.objects.size < 2^31) :
    let receipt := (postHi ++ postLo) - (input.preHigh ++ input.preLow)
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    ∃ middle measured hubWritten actionMemory wire objects intermediate written final,
      receipt.toInt = (postHi ++ postLo).toInt - (input.preHigh ++ input.preLow).toInt ∧
      Memory.store memory.bytes (base + 272) 0 8 (receipt.extractLsb' 0 64) = .ok middle ∧
      Memory.store middle (base + 272) 8 8 (receipt.extractLsb' 64 64) = .ok measured ∧
      Memory.store measured base 296 4 hub = .ok hubWritten ∧
      Memory.store hubWritten base 288 8 token = .ok actionMemory ∧
      Memory.store actionMemory (base - 16 - 32 + 8) 0 8 (0#64) = .ok intermediate ∧
      Memory.store intermediate (base - 16 - 32 + 8) 8 8 wire = .ok written ∧
      VM.Advances (VM.step controller.core callback limits) state final ∧
      final.host = {state.host with objects} ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed receipt) ∧
      (objects = if ReceiptEncoding.needsObject (receipt.extractLsb' 64 64) (receipt.extractLsb' 0 64) = 0#32
        then state.host.objects else state.host.objects.push (.int128 .signed receipt)) ∧
      Memory.loadU 64 8 written (base - 16 - 32 + 8) 0 = .ok 0 ∧
      Memory.loadU 64 8 written (base - 16 - 32 + 8) 8 = .ok wire := by
  intro receipt callback
  have address : (base + 272).toNat = base.toNat + 272 := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change base.toNat + 272 < 2^32; omega)
  have receiptFits : (base + 272).toNat + 16 ≤ memory.bytes.size := by rw [address]; omega
  obtain ⟨middle, measured, afterMeasure, difference, low, high, first, site, resumed⟩ :=
    loaded_repay_returns_measured_difference controller checks returnCheck callback limits state
      base caller ancestors input memory postHi postLo code locals stack callerFrame callerSite unit
      out restores visible loadedHigh loadedLow receiptFits safe
  have sameSize : measured.size = memory.bytes.size :=
    (Memory.store_spec high).1.trans (Memory.store_spec low).1
  let measuredMemory := {memory with bytes := measured}
  obtain ⟨readsLow, readsHigh⟩ :=
    ReceiptSubtraction.reads_written_receipt memory.bytes middle measured (base + 272) receipt
      receiptFits low high
  have pointer : afterMeasure.inst.globals[0]? = some (.i32 base) := by
    rw [resumed]
    exact pointerAtZero state input.balancePtr base stackPtr
  have visibleAfter : afterMeasure.inst.memory = some measuredMemory := by rw [resumed]
  have codeAfter : afterMeasure.frame.code = storesAsset ++ (serializeArguments ++ rest) := by rw [resumed]; exact callerCode
  have baseAfter : afterMeasure.frame.locals[3]? = some (.i32 base) := by rw [resumed]; exact baseLocal
  have hubAfter : afterMeasure.frame.locals[6]? = some (.i32 hub) := by rw [resumed]; exact hubLocal
  have tokenAfter : afterMeasure.frame.locals[2]? = some (.i64 token) := by rw [resumed]; exact tokenLocal
  have actionAfter : afterMeasure.frame.locals[4]? = some (.i32 (base + 256)) := by rw [resumed]; exact action
  have vectorAfter : afterMeasure.frame.locals[1]? = some (.i64 accumulator) := by rw [resumed]; exact vector
  have hostAfter : afterMeasure.host = state.host := by rw [resumed]; rfl
  obtain ⟨hubWritten, actionMemory, wire, objects, intermediate, written, final, hubStore, tokenStore,
      headerStore, valueStore, second, _, hostValue, _, decoded, allocation, header, value⟩ :=
    loaded_repay_serializes_after_measurement controller checks encoder ctx nested limits afterMeasure
      base hub token accumulator rest measuredMemory receipt site codeAfter pointer baseAfter hubAfter tokenAfter
      actionAfter vectorAfter visibleAfter readsLow readsHigh noWrap
      (by change _ ≤ measured.size; rwa [sameSize])
      (by change _ ≤ measured.size; rwa [sameSize])
      localsRoom (by rwa [hostAfter])
  rw [hostAfter] at hostValue allocation
  exact ⟨middle, measured, hubWritten, actionMemory, wire, objects, intermediate, written, final, difference,
    low, high, hubStore, tokenStore, headerStore, valueStore, first.trans second, hostValue, decoded,
    allocation, header, value⟩

end LendingRepay.MeasuredHandoff

#audit_soroban_theorem LendingRepay.MeasuredHandoff.loaded_repay_reaches_serializer
#audit_soroban_theorem LendingRepay.MeasuredHandoff.loaded_repay_encodes_measured_receipt

#audit_soroban_theorem LendingRepay.MeasuredHandoff.loaded_repay_serializes_after_measurement

#audit_soroban_theorem LendingRepay.MeasuredHandoff.loaded_repay_returns_measured_difference

#audit_soroban_theorem LendingRepay.MeasuredHandoff.loaded_repay_serializes_exact_balance_difference
