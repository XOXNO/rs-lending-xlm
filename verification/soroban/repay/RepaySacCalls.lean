import RepaySacCallsShape
import SacSupply

namespace LendingRepay.SacCalls

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame

def beforeFirstBalance (state : VM.State σ) (input : ReceiptSubtraction.Input) (rest : List Instr) :
    VM.State σ :=
  frame state input.locals (.call 76 :: (saveBalance ++ transfer ++ beforeBalance ++ rest))
    [.i64 input.pool, .i64 input.token, .i32 input.balancePtr]

def afterFirstBalance (state : VM.State σ) (input : ReceiptSubtraction.Input)
    (live : σ) (memory : MemoryState) (rest : List Instr) : VM.State σ :=
  frame {state with «host» := live, inst := {state.inst with memory := some memory}}
    input.locals (saveBalance ++ transfer ++ beforeBalance ++ rest)

def beforeTransfer (state : VM.State σ) (input : ReceiptSubtraction.Input)
    (live : σ) (memory : MemoryState) (rest : List Instr) : VM.State σ :=
  frame {state with «host» := live, inst := {state.inst with memory := some memory}}
    input.locals (.call 187 :: (beforeBalance ++ rest))
    [.i64 input.amountHigh, .i64 input.amountLow, .i64 input.pool, .i64 input.payer, .i64 input.token]

def afterTransfer (state : VM.State σ) (input : ReceiptSubtraction.Input)
    (live : σ) (memory : MemoryState) (rest : List Instr) : VM.State σ :=
  frame {state with «host» := live, inst := {state.inst with memory := some memory}}
    input.locals (beforeBalance ++ rest)

def beforeLastBalance (state : VM.State σ) (input : ReceiptSubtraction.Input)
    (live : σ) (memory : MemoryState) (rest : List Instr) : VM.State σ :=
  frame {state with «host» := live, inst := {state.inst with memory := some memory}}
    input.locals (.call 76 :: rest) [.i64 input.pool, .i64 input.token, .i32 input.balancePtr]

def afterLastBalance (state : VM.State σ) (input : ReceiptSubtraction.Input)
    (live : σ) (memory : MemoryState) (rest : List Instr) : VM.State σ :=
  frame {state with «host» := live, inst := {state.inst with memory := some memory}} input.locals rest

private theorem entersFirstBalance (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (input : ReceiptSubtraction.Input) (rest : List Instr) :
    VM.Advances (VM.step wasm callback limits)
      (frame state input.locals (measurementCalls ++ rest))
      (beforeFirstBalance state input rest) :=
  .next rfl (.next rfl (.next rfl .refl))

private theorem savesPreBalanceAndTakesTransfer (wasm : Module) (callback : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (input : ReceiptSubtraction.Input)
    (live : σ) (memory : MemoryState) (preLow preHigh : Word) (rest : List Instr)
    (low : Memory.loadU 64 8 memory.bytes input.balancePtr 0 = .ok preLow)
    (high : Memory.loadU 64 8 memory.bytes input.balancePtr 8 = .ok preHigh) :
    VM.Advances (VM.step wasm callback limits) (afterFirstBalance state input live memory rest)
      (beforeTransfer state {input with preLow, preHigh} live memory rest) := by
  let savedLow := {input with preLow := preLow}
  let savedBoth := {input with preLow := preLow, preHigh := preHigh}
  let measured := {state with «host» := live, inst := {state.inst with memory := some memory}}
  let step := VM.step wasm callback limits
  let tail := transfer ++ beforeBalance ++ rest
  let readHigh := [.localSet 9] ++ tail
  let readLow := [.localSet 8, .localGet 7, .memory (.load .i64 8 false 3 8)] ++ readHigh
  have fetchLow : step (frame measured input.locals (.memory (.load .i64 8 false 3 0) :: readLow)
        [.i32 input.balancePtr]) = .next (frame measured input.locals readLow [.i64 preLow]) :=
    ReceiptSubtraction.step_load_i64 wasm callback limits (frame measured input.locals [])
      memory input.balancePtr 0 preLow [] readLow rfl low
  have fetchHigh : step (frame measured savedLow.locals (.memory (.load .i64 8 false 3 8) :: readHigh)
        [.i32 input.balancePtr]) = .next (frame measured savedLow.locals readHigh [.i64 preHigh]) :=
    ReceiptSubtraction.step_load_i64 wasm callback limits (frame measured savedLow.locals [])
      memory input.balancePtr 8 preHigh [] readHigh rfl high
  have loads : VM.Advances step (afterFirstBalance state input live memory rest)
      (frame measured savedBoth.locals tail) :=
    .next rfl (.next fetchLow (.next rfl (.next rfl (.next fetchHigh (.next rfl .refl)))))
  have pushes : VM.Advances step (frame measured savedBoth.locals tail)
      (beforeTransfer state savedBoth live memory rest) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))
  exact loads.trans pushes

private theorem entersLastBalance (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (input : ReceiptSubtraction.Input) (live : σ) (memory : MemoryState)
    (rest : List Instr) :
    VM.Advances (VM.step wasm callback limits) (afterTransfer state input live memory rest)
      (beforeLastBalance state input live memory rest) :=
  .next rfl (.next rfl (.next rfl .refl))

/-- Execute the exact f213 local instructions around the three checked
    internal calls. The callee return premises remain concrete VM traces.
    They are tied to the same callback, stack, exact operands, and resumption
    frames, so later proofs can supply the bytecode execution of f76 and f187
    without changing this sequencing lemma. -/
theorem loaded_repay_measurement_orchestration {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (accepted : checked controller.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (input : ReceiptSubtraction.Input) (rest : List Instr)
    (hit : positiveArm controller.core = some state.frame.code)
    (code : state.frame.code = measurementCalls ++ rest)
    (locals : state.frame.locals = input.locals) (stack : state.frame.stack = [])
    (beforeTransferHost beforePostHost finalHost : σ)
    (preMemory transferMemory postMemory : MemoryState) (preLow preHigh : Word)
    (readLow : Memory.loadU 64 8 preMemory.bytes input.balancePtr 0 = .ok preLow)
    (readHigh : Memory.loadU 64 8 preMemory.bytes input.balancePtr 8 = .ok preHigh)
    (readPre : VM.Advances (VM.step controller.core callback limits)
      (beforeFirstBalance state input rest) (afterFirstBalance state input beforeTransferHost preMemory rest))
    (sent : VM.Advances (VM.step controller.core callback limits)
      (beforeTransfer state {input with preLow, preHigh} beforeTransferHost preMemory rest)
      (afterTransfer state {input with preLow, preHigh} beforePostHost transferMemory rest))
    (readPost : VM.Advances (VM.step controller.core callback limits)
      (beforeLastBalance state {input with preLow, preHigh} beforePostHost transferMemory rest)
      (afterLastBalance state {input with preLow, preHigh} finalHost postMemory rest)) :
    MeasuredHandoff.measurementFinish controller.core = some rest ∧
    VM.Advances (VM.step controller.core callback limits) state
      (afterLastBalance state {input with preLow, preHigh} finalHost postMemory rest) := by
  obtain ⟨tail, extracted, finish⟩ := calls_shape accepted
  rw [code, extracted] at hit
  have same : tail = rest := by
    have active := Option.some.inj hit
    exact List.append_cancel_left active
  subst tail
  refine ⟨finish, ?_⟩
  have raw : frame state input.locals (measurementCalls ++ rest) = state := by
    rw [← locals, ← code]
    cases state with
    | mk f stackFrames inst live => cases f; simp_all [ReceiptSubtraction.frame]
  have first := entersFirstBalance controller.core callback limits state input rest
  rw [raw] at first
  have saved := savesPreBalanceAndTakesTransfer controller.core callback limits state input
    beforeTransferHost preMemory preLow preHigh rest readLow readHigh
  have last := entersLastBalance controller.core callback limits state {input with preLow, preHigh}
    beforePostHost transferMemory rest
  exact first.trans (readPre.trans (saved.trans (sent.trans (last.trans readPost))))

/-- Compose the checked f213 call sequence with its measured receipt and the f409 serializer.
    The three helper traces remain explicit premises under the linked Host callback. -/
theorem loaded_repay_measurement_calls_and_serialization {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (checks : MeasuredHandoff.checked controller.core = true)
    (callChecks : checked controller.core = true)
    (encoder : ReceiptEncoding.controllerReceiptEncoderChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base hub : BitVec 32)
    (caller : VM.Frame) (ancestors : List VM.Frame)
    (input : ReceiptSubtraction.Input) (preMemory transferMemory memory : MemoryState)
    (preHi preLo postHi postLo token accumulator : Word)
    (beforeTransferHost beforePostHost finalHost : GuestLedger.State)
    (measurementRest rest : List Instr)
    (hit : positiveArm controller.core = some state.frame.code)
    (code : state.frame.code = measurementCalls ++ measurementRest)
    (locals : state.frame.locals = input.locals) (stack : state.frame.stack = [])
    (callerFrame : state.callers = caller :: ancestors)
    (callerSite : MeasuredHandoff.repayAfterMeasurement controller.core = some caller.code)
    (callerCode : caller.code = MeasuredHandoff.storesAsset ++ (MeasuredHandoff.serializeArguments ++ rest))
    (unit : state.frame.result = none)
    (out : input.resultPtr = base + 272)
    (restores : input.balancePtr + 16 = base)
    (stackPtr : state.inst.globals[0]? = some (.i32 input.balancePtr))
    (baseLocal : caller.locals[3]? = some (.i32 base))
    (hubLocal : caller.locals[6]? = some (.i32 hub))
    (tokenLocal : caller.locals[2]? = some (.i64 token))
    (action : caller.locals[4]? = some (.i32 (base + 256)))
    (vector : caller.locals[1]? = some (.i64 accumulator))
    (preLow : Memory.loadU 64 8 preMemory.bytes input.balancePtr 0 = .ok preLo)
    (preHigh : Memory.loadU 64 8 preMemory.bytes input.balancePtr 8 = .ok preHi)
    (readPre : VM.Advances
      (VM.step controller.core (LinkedLedger.contractFrameHost 28 controller.core ctx nested) limits)
      (beforeFirstBalance state input measurementRest)
      (afterFirstBalance state input beforeTransferHost preMemory measurementRest))
    (sent : VM.Advances
      (VM.step controller.core (LinkedLedger.contractFrameHost 28 controller.core ctx nested) limits)
      (beforeTransfer state {input with preLow := preLo, preHigh := preHi}
        beforeTransferHost preMemory measurementRest)
      (afterTransfer state {input with preLow := preLo, preHigh := preHi}
        beforePostHost transferMemory measurementRest))
    (readPost : VM.Advances
      (VM.step controller.core (LinkedLedger.contractFrameHost 28 controller.core ctx nested) limits)
      (beforeLastBalance state {input with preLow := preLo, preHigh := preHi}
        beforePostHost transferMemory measurementRest)
      (afterLastBalance state {input with preLow := preLo, preHigh := preHi}
        finalHost memory measurementRest))
    (loadedHigh : Memory.loadU 64 8 memory.bytes input.balancePtr 8 = .ok postHi)
    (loadedLow : Memory.loadU 64 8 memory.bytes input.balancePtr 0 = .ok postLo)
    (safe : (postHi ++ postLo).ssubOverflow (preHi ++ preLo) = false)
    (noWrap : base.toNat + 288 ≤ 2^32)
    (inputBounds : base.toNat + 300 ≤ memory.bytes.size)
    (outputBounds : (base - 16 - 32 + 8).toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 7 ≤ limits.locals) (objectsRoom : finalHost.objects.size < 2^31) :
    let receipt := (postHi ++ postLo) - (preHi ++ preLo)
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    ∃ middle measured hubWritten actionMemory wire objects intermediate written final,
      receipt.toInt = (postHi ++ postLo).toInt - (preHi ++ preLo).toInt ∧
      Memory.store memory.bytes (base + 272) 0 8 (receipt.extractLsb' 0 64) = .ok middle ∧
      Memory.store middle (base + 272) 8 8 (receipt.extractLsb' 64 64) = .ok measured ∧
      Memory.store measured base 296 4 hub = .ok hubWritten ∧
      Memory.store hubWritten base 288 8 token = .ok actionMemory ∧
      Memory.store actionMemory (base - 16 - 32 + 8) 0 8 (0#64) = .ok intermediate ∧
      Memory.store intermediate (base - 16 - 32 + 8) 8 8 wire = .ok written ∧
      VM.Advances (VM.step controller.core callback limits) state final ∧
      final.host = {finalHost with objects} ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed receipt) ∧
      (objects = if ReceiptEncoding.needsObject (receipt.extractLsb' 64 64) (receipt.extractLsb' 0 64) = 0#32
        then finalHost.objects else finalHost.objects.push (.int128 .signed receipt)) ∧
      Memory.loadU 64 8 written (base - 16 - 32 + 8) 0 = .ok 0 ∧
      Memory.loadU 64 8 written (base - 16 - 32 + 8) 8 = .ok wire := by
  intro receipt callback
  have returnCheck : MeasuredHandoff.measurementReturnChecked controller.core = true := by
    simp only [checked, Bool.and_eq_true] at callChecks
    exact callChecks.1.1.1.2
  obtain ⟨finish, measured⟩ := loaded_repay_measurement_orchestration controller callChecks callback limits
    state input measurementRest hit code locals stack beforeTransferHost beforePostHost finalHost
    preMemory transferMemory memory preLo preHi preLow preHigh readPre sent readPost
  let saved := {input with preLow := preLo, preHigh := preHi}
  let measuredState := afterLastBalance state saved finalHost memory measurementRest
  obtain ⟨middle, differenced, hubWritten, actionMemory, wire, objects, intermediate, written, final,
      arithmetic, low, high, hubStore, tokenStore, headerStore, valueStore, serialized, hostValue,
      decoded, allocation, header, value⟩ :=
    MeasuredHandoff.loaded_repay_serializes_exact_balance_difference controller checks returnCheck
      encoder ctx nested limits measuredState base hub caller ancestors saved memory postHi postLo
      token accumulator rest finish rfl rfl callerFrame callerSite callerCode unit out restores
      stackPtr baseLocal hubLocal tokenLocal action vector rfl loadedHigh loadedLow safe noWrap
      inputBounds outputBounds localsRoom objectsRoom
  exact ⟨middle, differenced, hubWritten, actionMemory, wire, objects, intermediate, written, final,
    arithmetic, low, high, hubStore, tokenStore, headerStore, valueStore, measured.trans serialized,
    hostValue, decoded, allocation, header, value⟩

end LendingRepay.SacCalls

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_measurement_orchestration

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_measurement_calls_and_serialization
