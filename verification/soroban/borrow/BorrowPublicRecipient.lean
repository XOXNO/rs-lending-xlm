import BorrowAuthorization
import SorobanLean.ProofAudit

namespace LendingBorrow.PublicRecipient

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word

private def store64 (offset : BitVec 32) : Instr :=
  .memory (.store .i64 8 3 offset)

def invalidAddressArm : List Instr :=
  [.localGet 0, .const (.i64 2), store64 0, .ret]

def presentAddressTail : List Instr :=
  [.localGet 0, .localGet 1, store64 8,
   .localGet 0, .const (.i64 1), store64 0, .ret]

def addressArm : List Instr :=
  [.localGet 1, .const (.i64 255), .numeric (.bin .i64 .and),
   .const (.i64 77), .numeric (.rel .i64 .ne),
   .ite none invalidAddressArm []] ++ presentAddressTail

def voidTail : List Instr :=
  [.localGet 0, .const (.i64 0), store64 0]

/-- Exact f359 optional-address decoder used by Borrow. Status zero means
Void/default caller, one means an Address payload was stored at +8, and two
means a non-Address non-Void word. -/
def decoderBody : List Instr :=
  [.localGet 1, .const (.i64 2), .numeric (.rel .i64 .ne),
   .ite none addressArm []] ++ voidTail

private def decoderType : FuncType := ⟨#[.i32, .i64], none⟩

private def exactBody (actual : List Instr) : Bool :=
  LendingSupply.ReceiptSubtraction.checksPrefix decoderBody actual &&
    decide (actual.length = decoderBody.length)

def checked (wasm : Module) : Bool :=
  decide (wasm.imports.size <= 359 ∧
    (VM.functionType wasm 359).toOption = some decoderType) &&
  (wasm.functions[359 - wasm.imports.size]?).any fun fn =>
    fn.locals.isEmpty && exactBody fn.body

private theorem exact_body {actual : List Instr} (accepted : exactBody actual = true) :
    actual = decoderBody := by
  obtain ⟨prefixOk, lengthOk⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨rest, shape⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix prefixOk
  rw [shape] at lengthOk ⊢
  have empty : rest.length = 0 := by
    have same := of_decide_eq_true lengthOk
    simpa using same
  cases rest <;> simp_all

/-- Artifact-bound branch inventory for the optional recipient. This theorem
does not promote the decoder to endpoint evidence; the caller-side status
readback and rollback paths are proved separately. -/
theorem checked_decoder_has_all_three_statuses {wasm : Module}
    (accepted : checked wasm = true) :
    ∃ fn, wasm.functions[359 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 359 = .ok decoderType ∧
      fn.locals = #[] ∧ fn.body = decoderBody ∧
      invalidAddressArm = [.localGet 0, .const (.i64 2), store64 0, .ret] ∧
      presentAddressTail =
        [.localGet 0, .localGet 1, store64 8,
         .localGet 0, .const (.i64 1), store64 0, .ret] ∧
      voidTail = [.localGet 0, .const (.i64 0), store64 0] := by
  obtain ⟨abi, function⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm 359 = .ok decoderType := by
    cases found : VM.functionType wasm 359 <;> simp_all [Except.toOption]
  cases found : wasm.functions[359 - wasm.imports.size]? with
  | none => simp [found] at function
  | some fn =>
      simp only [found, Option.any_some, Bool.and_eq_true] at function
      obtain ⟨locals, body⟩ := function
      exact ⟨fn, rfl, signature, Array.isEmpty_iff.mp locals, exact_body body,
        rfl, rfl, rfl⟩

inductive DecodedRecipient where
  | useCaller
  | address (wire : Word)
  | invalid
  deriving DecidableEq

/-- Reference classification implemented by the exact f359 decision tree. -/
def classify (wire : Word) : DecodedRecipient :=
  if wire = SorobanLean.Host.Value.fromVoid then .useCaller
  else if wire &&& (255#64) = (77#64) then .address wire
  else .invalid

theorem classify_void :
    classify SorobanLean.Host.Value.fromVoid = .useCaller := by
  rfl

theorem classify_address {wire : Word} (tag : wire &&& (255#64) = (77#64))
    (notVoid : wire ≠ SorobanLean.Host.Value.fromVoid) :
    classify wire = .address wire := by
  simp [classify, notVoid, tag]

theorem classify_invalid {wire : Word}
    (notVoid : wire ≠ SorobanLean.Host.Value.fromVoid)
    (tag : wire &&& (255#64) ≠ (77#64)) :
    classify wire = .invalid := by
  simp [classify, notVoid, tag]

private def decoderFrame (ptr : BitVec 32) (wire : Word) (code : List Instr)
    (stack : List SorobanLean.Wasm.Value := []) : VM.Frame :=
  {result := none, locals := #[.i32 ptr, .i64 wire], code, stack}

private def withMemory (state : VM.State σ) (memory : MemoryState) : VM.State σ :=
  {state with inst := {state.inst with memory := some memory}}

/-- Execute f359's complete Void/default-recipient branch. The helper writes
status zero at the exact output pointer, changes no Host state, and returns to
the suspended f358 frame. This theorem starts at the checked helper body; the
public f358-to-f359 call splice remains a separate composition theorem. -/
theorem void_decoder_writes_zero_and_returns
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (saved : VM.Frame) (ptr : BitVec 32)
    (memory : MemoryState) (written : Memory.LinearMemory)
    (visible : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok written) :
    let active : VM.State σ := {state with callers := saved :: state.callers}
    VM.Advances (VM.step wasm guestHost limits)
      {active with frame := decoderFrame ptr SorobanLean.Host.Value.fromVoid decoderBody}
      (withMemory {state with frame := saved} {memory with bytes := written}) := by
  intro active
  let decoder := decoderFrame ptr SorobanLean.Host.Value.fromVoid
  let updated : MemoryState := {memory with bytes := written}
  let afterStore := withMemory {active with frame := decoder []} updated
  have wrote := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
    {active with frame := decoder []} memory ptr 0 0 written [] visible stored
  have finished : VM.step wasm guestHost limits afterStore =
      .next (withMemory {state with frame := saved} updated) := rfl
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl
    (.next rfl (.next rfl (.next wrote (.next finished .refl))))))))

/-- Execute the exact invalid-address arm selected by f359. It writes status
two and returns without storing an address payload. The enclosing branch
selection from `decoderBody` is kept separate so this segment cannot be cited
as a public rejection by itself. -/
theorem invalid_decoder_arm_writes_two_and_returns
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (saved : VM.Frame) (ptr : BitVec 32) (wire : Word)
    (memory : MemoryState) (written : Memory.LinearMemory)
    (visible : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes ptr 0 8 (2#64) = .ok written) :
    let active : VM.State σ := {state with callers := saved :: state.callers}
    VM.Advances (VM.step wasm guestHost limits)
      {active with frame := decoderFrame ptr wire invalidAddressArm}
      (withMemory {state with frame := saved} {memory with bytes := written}) := by
  intro active
  let decoder := decoderFrame ptr wire
  let updated : MemoryState := {memory with bytes := written}
  let afterStore := withMemory {active with frame := decoder [.ret]} updated
  have wrote := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
    {active with frame := decoder []} memory ptr 0 2 written [.ret] visible stored
  have returned : VM.step wasm guestHost limits afterStore =
      .next (withMemory {state with frame := saved} updated) := rfl
  exact .next rfl (.next rfl (.next wrote (.next returned .refl)))

/-- Execute f359's accepted-address write tail: preserve the exact address
wire at output+8, write status one at output+0, then return to f358. -/
theorem present_decoder_tail_writes_payload_and_one
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (saved : VM.Frame) (ptr : BitVec 32) (wire : Word)
    (memory : MemoryState) (payloadBytes statusBytes : Memory.LinearMemory)
    (visible : state.inst.memory = some memory)
    (payloadStore : Memory.store memory.bytes ptr 8 8 wire = .ok payloadBytes)
    (statusStore : Memory.store payloadBytes ptr 0 8 (1#64) = .ok statusBytes) :
    let active : VM.State σ := {state with callers := saved :: state.callers}
    VM.Advances (VM.step wasm guestHost limits)
      {active with frame := decoderFrame ptr wire presentAddressTail}
      (withMemory {state with frame := saved} {memory with bytes := statusBytes}) := by
  intro active
  let decoder := decoderFrame ptr wire
  let statusCode : List Instr :=
    [.localGet 0, .const (.i64 1), store64 0, .ret]
  let afterPayload : VM.State σ :=
    withMemory {active with frame := decoder statusCode} {memory with bytes := payloadBytes}
  have wrotePayload := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
    {active with frame := decoder []} memory ptr 8 wire payloadBytes statusCode visible payloadStore
  have payloadVisible : afterPayload.inst.memory = some {memory with bytes := payloadBytes} := rfl
  let final : VM.State σ :=
    withMemory {active with frame := decoder [.ret]} {memory with bytes := statusBytes}
  have wroteStatus := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
    {afterPayload with frame := decoder []} {memory with bytes := payloadBytes}
    ptr 0 1 statusBytes [.ret] payloadVisible statusStore
  have returned : VM.step wasm guestHost limits final =
      .next (withMemory {state with frame := saved} {memory with bytes := statusBytes}) := rfl
  exact .next rfl (.next rfl (.next wrotePayload
    (.next rfl (.next rfl (.next wroteStatus (.next returned .refl))))))

end LendingBorrow.PublicRecipient

#audit_soroban_theorem LendingBorrow.PublicRecipient.checked_decoder_has_all_three_statuses
#audit_soroban_theorem LendingBorrow.PublicRecipient.classify_void
#audit_soroban_theorem LendingBorrow.PublicRecipient.classify_address
#audit_soroban_theorem LendingBorrow.PublicRecipient.classify_invalid
#audit_soroban_theorem LendingBorrow.PublicRecipient.void_decoder_writes_zero_and_returns
#audit_soroban_theorem LendingBorrow.PublicRecipient.invalid_decoder_arm_writes_two_and_returns
#audit_soroban_theorem LendingBorrow.PublicRecipient.present_decoder_tail_writes_payload_and_one
