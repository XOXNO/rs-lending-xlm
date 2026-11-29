import BorrowPublicRecipient
import SorobanLean.ProofAudit

namespace LendingBorrow.PublicRecipientExecution

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word
private abbrev frame := @LendingSupply.ReceiptSubtraction.frame

private def decoderType : FuncType := ⟨#[.i32, .i64], none⟩
private def borrowType : FuncType := ⟨#[.i64, .i64, .i64, .i64], some .i64⟩
private def borrowLocals : Array (Nat × ValType) := #[(5, .i32), (5, .i64)]

private def store64 (offset : BitVec 32) : Instr :=
  .memory (.store .i64 8 3 offset)

private def load64 (offset : BitVec 32) : Instr :=
  .memory (.load .i64 8 false 3 offset)

/-- Exact f358 splice from the optional-recipient call through the status
readback. Status two exits the public action block; statuses zero and one
continue to the pause guard with the payload loaded into local nine. -/
def recipientCallAndReadback : List Instr :=
  [.localGet 5, .localGet 3, .call 359,
   .localGet 4, load64 32, .localTee 3,
   .const (.i64 2), .numeric (.rel .i64 .eq), .brIf 0,
   .localGet 4, load64 40, .localSet 9]

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) := do
  guard (wasm.imports.size ≤ index)
  return (← wasm.functions[index - wasm.imports.size]?).body

mutual
  private def containsCodeFuel : Nat → List Instr → List Instr → Bool
    | 0, _, _ => false
    | _ + 1, _, [] => false
    | fuel + 1, needle, code@(instruction :: rest) =>
        LendingSupply.ReceiptSubtraction.checksPrefix needle code ||
          containsInstructionFuel fuel needle instruction || containsCodeFuel fuel needle rest

  private def containsInstructionFuel : Nat → List Instr → Instr → Bool
    | 0, _, _ => false
    | fuel + 1, needle, .block _ code => containsCodeFuel fuel needle code
    | fuel + 1, needle, .loop _ code => containsCodeFuel fuel needle code
    | fuel + 1, needle, .ite _ yes no =>
        containsCodeFuel fuel needle yes || containsCodeFuel fuel needle no
    | _ + 1, _, _ => false
end

private def containsCode (needle body : List Instr) : Bool :=
  containsCodeFuel 4096 needle body

/-- Artifact-shape check binding the concrete f359 body and its exact f358
call/readback splice to the same released Controller module. -/
private def publicBorrowChecked (wasm : Module) : Bool :=
  (wasm.exports.find? fun item => item.name == "borrow" && item.kind == .func).any
      (fun item => item.index == 358) &&
    decide (wasm.imports.size ≤ 358 ∧
      (VM.functionType wasm 358).toOption = some borrowType) &&
    (wasm.functions[358 - wasm.imports.size]?).any (fun fn =>
      decide (fn.locals = borrowLocals) && containsCode recipientCallAndReadback fn.body)

def checked (wasm : Module) : Bool :=
  LendingBorrow.PublicRecipient.checked wasm && publicBorrowChecked wasm

theorem checked_call_and_readback_site {wasm : Module} (accepted : checked wasm = true) :
    LendingBorrow.PublicRecipient.checked wasm = true ∧
    ∃ fn, wasm.functions[358 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 358 = .ok borrowType ∧ fn.locals = borrowLocals ∧
      containsCode recipientCallAndReadback fn.body = true := by
  obtain ⟨decoder, publicOk⟩ := Bool.and_eq_true_iff.mp accepted
  unfold publicBorrowChecked at publicOk
  obtain ⟨front, function⟩ := Bool.and_eq_true_iff.mp publicOk
  obtain ⟨_, abi⟩ := Bool.and_eq_true_iff.mp front
  obtain ⟨_, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm 358 = .ok borrowType := by
    cases foundType : VM.functionType wasm 358 <;> simp_all [Except.toOption]
  cases found : wasm.functions[358 - wasm.imports.size]? with
  | none => simp [found] at function
  | some fn =>
      simp only [found, Option.any_some, Bool.and_eq_true] at function
      obtain ⟨locals, site⟩ := function
      exact ⟨decoder, fn, rfl, signature, of_decide_eq_true locals, site⟩

private def decoderCallFrame (ptr : BitVec 32) (wire : Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := [])
    (labels : List VM.Label := []) : VM.Frame :=
  {result := none, locals := #[.i32 ptr, .i64 wire], code := code,
    stack := stack, labels := labels}

private def decoderFrame (state : VM.State σ) (ptr : BitVec 32) (wire : Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := [])
    (labels : List VM.Label := []) : VM.State σ :=
  {state with frame := decoderCallFrame ptr wire code stack labels}

private def returnedState (state : VM.State σ) (saved : VM.Frame)
    (memory : MemoryState) (bytes : Memory.LinearMemory) : VM.State σ :=
  let resumed := {state with frame := saved}
  {resumed with inst := {resumed.inst with memory := some {memory with bytes := bytes}}}

private def trappedState (state : VM.State σ)
    (locals : Array SorobanLean.Wasm.Value) : VM.State σ :=
  frame {state with frame := {state.frame with labels := []}} locals [.unreachable]

private def outerLabel : VM.Label :=
  ⟨.block, none, [], LendingBorrow.PublicRecipient.voidTail⟩

private def innerLabel : VM.Label :=
  ⟨.block, none, [], LendingBorrow.PublicRecipient.presentAddressTail⟩

private def publicEntryLabel : VM.Label :=
  ⟨.block, none, [], [.unreachable]⟩

private theorem ne_word (left right : BitVec w) :
    Integer.evalRel .ne left right = if left = right then 0 else 1 := by
  by_cases same : left = right
  · subst right
    simp [Integer.evalRel]
  · have unequal : (left != right) = true := bne_iff_ne.mpr same
    rw [ite_eq_right same]
    change (BitVec.ofBool (left != right)).setWidth 32 = 1
    rw [unequal]
    rfl

private theorem checked_decoder
    {wasm : Module} (accepted : LendingBorrow.PublicRecipient.checked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 359 ∧
      wasm.functions[359 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 359 = .ok decoderType ∧
      fn.locals = #[] ∧ fn.body = LendingBorrow.PublicRecipient.decoderBody := by
  have raw := accepted
  unfold LendingBorrow.PublicRecipient.checked at raw
  obtain ⟨abi, _⟩ := Bool.and_eq_true_iff.mp raw
  obtain ⟨defined, _⟩ := of_decide_eq_true abi
  obtain ⟨fn, found, typed, locals, body, _, _, _⟩ :=
    LendingBorrow.PublicRecipient.checked_decoder_has_all_three_statuses accepted
  exact ⟨fn, defined, found, typed, locals, body⟩

/-- The released f358 call instruction enters the exact checked f359 body
with the output pointer and optional recipient as its only locals. -/
theorem f358_enters_f359
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (accepted : LendingBorrow.PublicRecipient.checked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (rest : List Instr) (ptr : BitVec 32) (wire : Word)
    (code : state.frame.code = .call 359 :: rest)
    (stack : state.frame.stack = [.i64 wire, .i32 ptr])
    (capacity : 2 ≤ limits.locals) :
    ∃ fn, controller.core.functions[359 - controller.core.imports.size]? = some fn ∧
      fn.body = LendingBorrow.PublicRecipient.decoderBody ∧
      let saved : VM.Frame := {state.frame with code := rest, stack := []}
      let entered := decoderFrame {state with callers := saved :: state.callers}
        ptr wire LendingBorrow.PublicRecipient.decoderBody
      VM.step controller.core guestHost limits state = .next entered := by
  obtain ⟨fn, defined, found, typed, locals, body⟩ := checked_decoder accepted
  refine ⟨fn, found, body, ?_⟩
  let saved : VM.Frame := {state.frame with code := rest, stack := []}
  let entered := decoderFrame {state with callers := saved :: state.callers}
    ptr wire LendingBorrow.PublicRecipient.decoderBody
  have call := VM.call_defined_step controller.core guestHost limits state rest 359
    decoderType fn defined found typed
  have room : ¬ 2 > limits.locals := by omega
  rw [locals, body, stack] at call
  have beforeEq :
      {state with frame := {state.frame with code := .call 359 :: rest}} = state := by
    rw [← code]
  simpa [decoderType, saved, entered, decoderFrame, decoderCallFrame,
    SorobanLean.Wasm.Value.type, room, beforeEq] using call

/-- The non-Void branch of f359 enters its exact Address-tag decision tree.
The outer label retains only the Void tail, which a later explicit return
must bypass. -/
theorem nonvoid_selects_address_arm
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (ptr : BitVec 32) (wire : Word)
    (notVoid : wire ≠ SorobanLean.Host.Value.fromVoid) :
    VM.Advances (VM.step wasm guestHost limits)
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.decoderBody)
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.addressArm [] [outerLabel]) := by
  let step := VM.step wasm guestHost limits
  let branch := [.ite none LendingBorrow.PublicRecipient.addressArm []] ++
    LendingBorrow.PublicRecipient.voidTail
  let comparison := decoderFrame state ptr wire
    (.numeric (.rel .i64 .ne) :: branch) [.i64 2, .i64 wire]
  let afterGet := decoderFrame state ptr wire
    (.const (.i64 2) :: .numeric (.rel .i64 .ne) :: branch) [.i64 wire]
  have gets : step
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.decoderBody) =
      .next afterGet := rfl
  have pushes : step afterGet = .next comparison := rfl
  have reaches : VM.Advances step
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.decoderBody) comparison :=
    .next gets (.next pushes .refl)
  have flag : Integer.evalRel .ne wire 2 = 1 := by
    change wire ≠ (2#64) at notVoid
    rw [ne_word, ite_eq_right]
    exact notVoid
  let decision := decoderFrame state ptr wire branch [.i32 1]
  have compares : step comparison = .next decision := by
    change VM.Step.next
      (decoderFrame state ptr wire branch [.i32 (Integer.evalRel .ne wire 2)]) = _
    rw [flag]
  have enters : step decision = .next
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.addressArm [] [outerLabel]) := by
    rfl
  exact reaches.trans (.next compares (.next enters .refl))

/-- A non-Void word with the Address tag skips the invalid arm and reaches
the exact payload/status write tail while retaining f359's outer label. -/
theorem address_tag_selects_present_tail
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (ptr : BitVec 32) (wire : Word)
    (tag : wire &&& 255 = 77) :
    VM.Advances (VM.step wasm guestHost limits)
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.addressArm [] [outerLabel])
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.presentAddressTail [] [outerLabel]) := by
  let step := VM.step wasm guestHost limits
  let branch := [.ite none LendingBorrow.PublicRecipient.invalidAddressArm []] ++
    LendingBorrow.PublicRecipient.presentAddressTail
  let comparison := decoderFrame state ptr wire
    (.numeric (.rel .i64 .ne) :: branch) [.i64 77, .i64 (wire &&& 255)] [outerLabel]
  let afterGet := decoderFrame state ptr wire
    ([.const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 77),
      .numeric (.rel .i64 .ne)] ++ branch) [.i64 wire] [outerLabel]
  let afterMask := decoderFrame state ptr wire
    ([.numeric (.bin .i64 .and), .const (.i64 77),
      .numeric (.rel .i64 .ne)] ++ branch) [.i64 255, .i64 wire] [outerLabel]
  let afterAnd := decoderFrame state ptr wire
    ([.const (.i64 77), .numeric (.rel .i64 .ne)] ++ branch)
    [.i64 (wire &&& 255)] [outerLabel]
  have gets : step
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.addressArm [] [outerLabel]) =
      .next afterGet := rfl
  have pushesMask : step afterGet = .next afterMask := rfl
  have masks : step afterMask = .next afterAnd := rfl
  have pushesTag : step afterAnd = .next comparison := rfl
  have reaches : VM.Advances step
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.addressArm [] [outerLabel]) comparison :=
    .next gets (.next pushesMask (.next masks (.next pushesTag .refl)))
  have flag : Integer.evalRel .ne (wire &&& 255) 77 = 0 := by rw [tag]; rfl
  let decision := decoderFrame state ptr wire branch [.i32 0] [outerLabel]
  have compares : step comparison = .next decision := by
    change VM.Step.next (decoderFrame state ptr wire branch
      [.i32 (Integer.evalRel .ne (wire &&& 255) 77)] [outerLabel]) = _
    rw [flag]
  let entered := decoderFrame state ptr wire [] [] [innerLabel, outerLabel]
  have choosesEmpty : step decision = .next entered := rfl
  have leaves : step entered = .next
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.presentAddressTail [] [outerLabel]) := by
    have ended := VM.end_label_step wasm guestHost limits entered innerLabel [outerLabel] rfl
    simpa [step, entered, decoderFrame, decoderCallFrame, innerLabel] using ended
  exact reaches.trans (.next compares (.next choosesEmpty (.next leaves .refl)))

/-- A non-Void word without the Address tag selects the exact status-two
return arm. Both active labels remain visible until the explicit return. -/
theorem invalid_tag_selects_invalid_arm
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (ptr : BitVec 32) (wire : Word)
    (tag : wire &&& 255 ≠ 77) :
    VM.Advances (VM.step wasm guestHost limits)
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.addressArm [] [outerLabel])
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.invalidAddressArm
        [] [innerLabel, outerLabel]) := by
  let step := VM.step wasm guestHost limits
  let branch := [.ite none LendingBorrow.PublicRecipient.invalidAddressArm []] ++
    LendingBorrow.PublicRecipient.presentAddressTail
  let comparison := decoderFrame state ptr wire
    (.numeric (.rel .i64 .ne) :: branch) [.i64 77, .i64 (wire &&& 255)] [outerLabel]
  let afterGet := decoderFrame state ptr wire
    ([.const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 77),
      .numeric (.rel .i64 .ne)] ++ branch) [.i64 wire] [outerLabel]
  let afterMask := decoderFrame state ptr wire
    ([.numeric (.bin .i64 .and), .const (.i64 77),
      .numeric (.rel .i64 .ne)] ++ branch) [.i64 255, .i64 wire] [outerLabel]
  let afterAnd := decoderFrame state ptr wire
    ([.const (.i64 77), .numeric (.rel .i64 .ne)] ++ branch)
    [.i64 (wire &&& 255)] [outerLabel]
  have gets : step
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.addressArm [] [outerLabel]) =
      .next afterGet := rfl
  have pushesMask : step afterGet = .next afterMask := rfl
  have masks : step afterMask = .next afterAnd := rfl
  have pushesTag : step afterAnd = .next comparison := rfl
  have reaches : VM.Advances step
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.addressArm [] [outerLabel]) comparison :=
    .next gets (.next pushesMask (.next masks (.next pushesTag .refl)))
  have flag : Integer.evalRel .ne (wire &&& 255) 77 = 1 := by
    rw [ne_word, ite_eq_right tag]
  let decision := decoderFrame state ptr wire branch [.i32 1] [outerLabel]
  have compares : step comparison = .next decision := by
    change VM.Step.next (decoderFrame state ptr wire branch
      [.i32 (Integer.evalRel .ne (wire &&& 255) 77)] [outerLabel]) = _
    rw [flag]
  have enters : step decision = .next
      (decoderFrame state ptr wire LendingBorrow.PublicRecipient.invalidAddressArm
        [] [innerLabel, outerLabel]) := rfl
  exact reaches.trans (.next compares (.next enters .refl))

/-- Execute the valid-Address write tail with the real nested labels, then
return to the suspended f358 frame. -/
theorem present_tail_returns_to_f358
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (saved : VM.Frame) (ptr : BitVec 32) (wire : Word)
    (memory : MemoryState) (payloadBytes statusBytes : Memory.LinearMemory)
    (visible : state.inst.memory = some memory)
    (payloadStore : Memory.store memory.bytes ptr 8 8 wire = .ok payloadBytes)
    (statusStore : Memory.store payloadBytes ptr 0 8 (1#64) = .ok statusBytes) :
    let active := {state with callers := saved :: state.callers}
    VM.Advances (VM.step wasm guestHost limits)
      (decoderFrame active ptr wire LendingBorrow.PublicRecipient.presentAddressTail
        [] [outerLabel])
      (returnedState state saved memory statusBytes) := by
  intro active
  let step := VM.step wasm guestHost limits
  let statusCode : List Instr :=
    [.localGet 0, .const (.i64 1), store64 0, .ret]
  let afterPayload := decoderFrame
    {active with inst := {active.inst with memory := some {memory with bytes := payloadBytes}}}
    ptr wire statusCode [] [outerLabel]
  have wrotePayload := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
    (decoderFrame active ptr wire [] [] [outerLabel]) memory ptr 8 wire payloadBytes
    statusCode visible payloadStore
  have payloadVisible : afterPayload.inst.memory = some {memory with bytes := payloadBytes} := rfl
  let beforeReturn := decoderFrame
    {active with inst := {active.inst with memory := some {memory with bytes := statusBytes}}}
    ptr wire [.ret] [] [outerLabel]
  have wroteStatus := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
    (decoderFrame afterPayload ptr wire [] [] [outerLabel]) {memory with bytes := payloadBytes}
    ptr 0 1 statusBytes [.ret] payloadVisible statusStore
  have returns : step beforeReturn = .next
      (returnedState state saved memory statusBytes) := rfl
  exact .next rfl (.next rfl (.next wrotePayload
    (.next rfl (.next rfl (.next wroteStatus (.next returns .refl))))))

/-- Execute the invalid-Address status-two arm with both real labels, then
return to f358. No payload word is written. -/
theorem invalid_arm_returns_to_f358
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (saved : VM.Frame) (ptr : BitVec 32) (wire : Word)
    (memory : MemoryState) (statusBytes : Memory.LinearMemory)
    (visible : state.inst.memory = some memory)
    (statusStore : Memory.store memory.bytes ptr 0 8 (2#64) = .ok statusBytes) :
    let active := {state with callers := saved :: state.callers}
    VM.Advances (VM.step wasm guestHost limits)
      (decoderFrame active ptr wire LendingBorrow.PublicRecipient.invalidAddressArm
        [] [innerLabel, outerLabel])
      (returnedState state saved memory statusBytes) := by
  intro active
  let step := VM.step wasm guestHost limits
  let beforeReturn := decoderFrame
    {active with inst := {active.inst with memory := some {memory with bytes := statusBytes}}}
    ptr wire [.ret] [] [innerLabel, outerLabel]
  have wrote := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
    (decoderFrame active ptr wire [] [] [innerLabel, outerLabel]) memory ptr 0 2
    statusBytes [.ret] visible statusStore
  have returns : step beforeReturn = .next
      (returnedState state saved memory statusBytes) := rfl
  exact .next rfl (.next rfl (.next wrote (.next returns .refl)))

/-- Complete the released f359 valid-Address execution from the defined call
through payload/status writes and return to the exact f358 readback frame. -/
theorem address_call_returns_record
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (accepted : LendingBorrow.PublicRecipient.checked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (rest : List Instr) (ptr : BitVec 32) (wire : Word)
    (memory : MemoryState) (payloadBytes statusBytes : Memory.LinearMemory)
    (code : state.frame.code = .call 359 :: rest)
    (stack : state.frame.stack = [.i64 wire, .i32 ptr])
    (visible : state.inst.memory = some memory)
    (notVoid : wire ≠ SorobanLean.Host.Value.fromVoid)
    (tag : wire &&& 255 = 77)
    (payloadStore : Memory.store memory.bytes ptr 8 8 wire = .ok payloadBytes)
    (statusStore : Memory.store payloadBytes ptr 0 8 (1#64) = .ok statusBytes)
    (capacity : 2 ≤ limits.locals) :
    let saved : VM.Frame := {state.frame with code := rest, stack := []}
    VM.Advances (VM.step controller.core guestHost limits) state
      (returnedState state saved memory statusBytes) := by
  intro saved
  obtain ⟨_, _, _, enters⟩ := f358_enters_f359 controller accepted guestHost limits state rest ptr wire
    code stack capacity
  let active := {state with callers := saved :: state.callers}
  have outer := nonvoid_selects_address_arm controller.core guestHost limits active ptr wire notVoid
  have inner := address_tag_selects_present_tail controller.core guestHost limits active ptr wire tag
  have tail := present_tail_returns_to_f358 controller.core guestHost limits state saved ptr wire memory
    payloadBytes statusBytes visible payloadStore statusStore
  exact (VM.Advances.next enters VM.Advances.refl).trans
    (outer.trans (inner.trans tail))

/-- Complete the released f359 invalid-Address execution from the defined
call through the status-two record and return to f358. -/
theorem invalid_call_returns_record
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (accepted : LendingBorrow.PublicRecipient.checked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (rest : List Instr) (ptr : BitVec 32) (wire : Word)
    (memory : MemoryState) (statusBytes : Memory.LinearMemory)
    (code : state.frame.code = .call 359 :: rest)
    (stack : state.frame.stack = [.i64 wire, .i32 ptr])
    (visible : state.inst.memory = some memory)
    (notVoid : wire ≠ SorobanLean.Host.Value.fromVoid)
    (tag : wire &&& 255 ≠ 77)
    (statusStore : Memory.store memory.bytes ptr 0 8 (2#64) = .ok statusBytes)
    (capacity : 2 ≤ limits.locals) :
    let saved : VM.Frame := {state.frame with code := rest, stack := []}
    VM.Advances (VM.step controller.core guestHost limits) state
      (returnedState state saved memory statusBytes) := by
  intro saved
  obtain ⟨_, _, _, enters⟩ := f358_enters_f359 controller accepted guestHost limits state rest ptr wire
    code stack capacity
  let active := {state with callers := saved :: state.callers}
  have outer := nonvoid_selects_address_arm controller.core guestHost limits active ptr wire notVoid
  have inner := invalid_tag_selects_invalid_arm controller.core guestHost limits active ptr wire tag
  have tail := invalid_arm_returns_to_f358 controller.core guestHost limits state saved ptr wire memory
    statusBytes visible statusStore
  exact (VM.Advances.next enters VM.Advances.refl).trans
    (outer.trans (inner.trans tail))

/-- Complete the released f359 Void/default-recipient execution from the
defined call through status-zero write and return to f358. -/
theorem void_call_returns_record
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (accepted : LendingBorrow.PublicRecipient.checked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (rest : List Instr) (ptr : BitVec 32)
    (memory : MemoryState) (statusBytes : Memory.LinearMemory)
    (code : state.frame.code = .call 359 :: rest)
    (stack : state.frame.stack = [.i64 SorobanLean.Host.Value.fromVoid, .i32 ptr])
    (visible : state.inst.memory = some memory)
    (statusStore : Memory.store memory.bytes ptr 0 8 (0#64) = .ok statusBytes)
    (capacity : 2 ≤ limits.locals) :
    let saved : VM.Frame := {state.frame with code := rest, stack := []}
    VM.Advances (VM.step controller.core guestHost limits) state
      (returnedState state saved memory statusBytes) := by
  intro saved
  obtain ⟨_, _, _, enters⟩ := f358_enters_f359 controller accepted guestHost limits state rest ptr
    SorobanLean.Host.Value.fromVoid code stack capacity
  have decoder := LendingBorrow.PublicRecipient.void_decoder_writes_zero_and_returns
    controller.core guestHost limits state saved ptr memory statusBytes visible statusStore
  exact VM.Advances.next enters decoder

/-- Once f359 has returned status two, f358 reads that exact word, stores it
in local three, takes `br_if 0`, and traps at the public block's unreachable
continuation before pause, authorization, Pool calls, or any ledger effect. -/
theorem status_two_rejects_before_admission
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (base : BitVec 32)
    (oldStatus : Word) (rest : List Instr)
    (code : state.frame.code =
      [.localGet 4, load64 32, .localTee 3, .const (.i64 2),
       .numeric (.rel .i64 .eq), .brIf 0] ++ rest)
    (stack : state.frame.stack = [])
    (labels : state.frame.labels = [publicEntryLabel])
    (baseLocal : state.frame.locals[4]? = some (.i32 base))
    (statusLocal : state.frame.locals[3]? = some (.i64 oldStatus))
    (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 64 8 memory.bytes base 32 = .ok 2) :
    let trapped := trappedState state (state.frame.locals.setIfInBounds 3 (.i64 2))
    ∃ count, VM.Terminates (VM.step wasm guestHost limits) state count
      (.error .unreachable) trapped := by
  intro trapped
  let step := VM.step wasm guestHost limits
  let live := state.frame.locals
  let updated := live.setIfInBounds 3 (.i64 2)
  let afterGet := [load64 32, .localTee 3, .const (.i64 2),
    .numeric (.rel .i64 .eq), .brIf 0] ++ rest
  let afterLoad := [.localTee 3, .const (.i64 2),
    .numeric (.rel .i64 .eq), .brIf 0] ++ rest
  let afterTee := [.const (.i64 2), .numeric (.rel .i64 .eq), .brIf 0] ++ rest
  have gets : step (frame state live (.localGet 4 :: afterGet)) =
      .next (frame state live afterGet [.i32 base]) := by
    have read := VM.local_get_step wasm guestHost limits (frame state live []) afterGet 4
    simpa only [frame, LendingSupply.ReceiptSubtraction.frame, live, baseLocal] using read
  have reads := LendingSupply.ReceiptSubtraction.step_load_i64 wasm guestHost limits
    (frame state live []) memory base 32 2 [] afterLoad visible loaded
  have tees : step (frame state live afterLoad [.i64 2]) =
      .next (frame state updated afterTee [.i64 2]) := by
    have write := VM.local_write_step wasm guestHost limits
      (frame state live [] [.i64 2]) afterTee 3 true
    simpa [step, frame, LendingSupply.ReceiptSubtraction.frame, live, afterLoad,
      afterTee, updated, statusLocal, SorobanLean.Wasm.Value.type] using write
  let atBranch := frame state updated (.brIf 0 :: rest) [.i32 1]
  have compares : VM.Advances step (frame state updated afterTee [.i64 2]) atBranch :=
    .next rfl (.next rfl .refl)
  have jumps : step atBranch = .next trapped := by
    change step (frame state updated (.brIf 0 :: rest) [.i32 1]) =
      .next (trappedState state updated)
    dsimp [atBranch, trapped, trappedState, frame,
      LendingSupply.ReceiptSubtraction.frame]
    rw [labels]
    rfl
  have stops : step trapped = .done (.error .unreachable) trapped := rfl
  have original : frame state live (.localGet 4 :: afterGet) = state := by
    have sameCode : .localGet 4 :: afterGet = state.frame.code := code.symm
    simp only [sameCode, live, frame, LendingSupply.ReceiptSubtraction.frame, ← stack]
  rw [← original]
  exact (VM.Advances.next gets
    (VM.Advances.next reads (VM.Advances.next tees compares))).thenTerminates
    (VM.Terminates.next jumps (VM.Terminates.done stops))

end LendingBorrow.PublicRecipientExecution

#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.checked_call_and_readback_site
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.f358_enters_f359
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.nonvoid_selects_address_arm
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.address_tag_selects_present_tail
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.invalid_tag_selects_invalid_arm
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.present_tail_returns_to_f358
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.invalid_arm_returns_to_f358
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.address_call_returns_record
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.invalid_call_returns_record
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.void_call_returns_record
#audit_soroban_theorem LendingBorrow.PublicRecipientExecution.status_two_rejects_before_admission
