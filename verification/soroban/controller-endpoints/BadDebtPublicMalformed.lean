import ReceiptSubtraction
import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit

namespace LendingVerification.BadDebtPublicMalformed

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word

private def load64 (offset : BitVec 32) : Instr :=
  .memory (.load .i64 8 false 3 offset)

private def cleanAfterDecoder : List Instr :=
  [.localGet 2, load64 8, .const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0,
   .localGet 2, load64 16, .localSet 1,
   .localGet 0, .call 18, .drop, .call 227,
   .localGet 2, .const (.i32 31), .numeric (.bin .i32 .add),
   .localGet 1, .const (.i32 0), .call 267,
   .localGet 2, .const (.i32 32), .numeric (.bin .i32 .add), .globalSet 0,
   .const (.i64 2), .ret]

private def forceAfterDecoder : List Instr :=
  [.localGet 1, load64 8, .const (.i64 1), .numeric (.rel .i64 .eq),
   .ite none [.unreachable] [],
   .localGet 1, load64 16, .localSet 0,
   .call 353, .call 142, .call 227,
   .localGet 1, .const (.i32 31), .numeric (.bin .i32 .add),
   .localGet 0, .const (.i32 1), .call 267,
   .localGet 1, .const (.i32 32), .numeric (.bin .i32 .add), .globalSet 0,
   .const (.i64 2)]

private def cleanInner : List Instr :=
  [.localGet 0, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 77),
   .numeric (.rel .i64 .ne), .brIf 0,
   .localGet 2, .const (.i32 8), .numeric (.bin .i32 .add), .localGet 1, .call 249] ++
  cleanAfterDecoder

private def cleanOuterFrame (state : VM.State GuestLedger.State)
    (caller account : Word) (scratch : BitVec 32) : VM.State GuestLedger.State :=
  { state with frame := {
      result := some .i64
      locals := #[.i64 caller, .i64 account, .i32 scratch]
      code := cleanInner
      stack := []
      labels := ⟨.block, none, [], [.unreachable]⟩ :: state.frame.labels} }

private def cleanDecodedFrame (state : VM.State GuestLedger.State)
    (caller account : Word) (scratch : BitVec 32) : VM.State GuestLedger.State :=
  { state with frame := {
      result := some .i64
      locals := #[.i64 caller, .i64 account, .i32 scratch]
      code := cleanAfterDecoder
      stack := []
      labels := ⟨.block, none, [], [.unreachable]⟩ :: state.frame.labels} }

private def forceDecodedFrame (state : VM.State GuestLedger.State)
    (account : Word) (scratch : BitVec 32) : VM.State GuestLedger.State :=
  { state with frame := {
      result := some .i64
      locals := #[.i64 account, .i32 scratch]
      code := forceAfterDecoder
      stack := []
      labels := state.frame.labels} }

private theorem ne_is_one {a b : Word} (different : a ≠ b) :
    Integer.evalRel .ne a b = 1 := by
  have unequal : (a != b) = true := bne_iff_ne.mpr different
  change (BitVec.ofBool (a != b)).setWidth 32 = 1
  rw [unequal]
  rfl

/-- clean_bad_debt rejects a non-Address caller tag through its actual outer
    block before f249, authorization, flash admission, or any state read. -/
theorem clean_wrong_caller_tag_traps_before_account_decode
    (wasm : Module) (dispatch : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller account : Word)
    (scratch : BitVec 32) (wrongTag : caller &&& 255 ≠ 77) :
    ∃ count final,
      VM.Terminates (VM.step wasm dispatch limits)
        (cleanOuterFrame state caller account scratch) count (.error .unreachable) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  let step := VM.step wasm dispatch limits
  let atBranch := {cleanOuterFrame state caller account scratch with frame :=
    {(cleanOuterFrame state caller account scratch).frame with
      code := .brIf 0 :: cleanInner.drop 6, stack := [.i32 1]}}
  let trapped := { state with frame := {
    result := some .i64
    locals := #[.i64 caller, .i64 account, .i32 scratch]
    code := [.unreachable]
    stack := []
    labels := state.frame.labels} }
  have flag : Integer.evalRel .ne (caller &&& 255) 77 = 1 := ne_is_one wrongTag
  let start := cleanOuterFrame state caller account scratch
  let afterCaller := {start with frame := {start.frame with
    code := cleanInner.drop 1, stack := [.i64 caller]}}
  let afterMask := {start with frame := {start.frame with
    code := cleanInner.drop 2, stack := [.i64 255, .i64 caller]}}
  let afterAnd := {start with frame := {start.frame with
    code := cleanInner.drop 3, stack := [.i64 (caller &&& 255)]}}
  let afterTag := {start with frame := {start.frame with
    code := cleanInner.drop 4, stack := [.i64 77, .i64 (caller &&& 255)]}}
  have gets : step start = .next afterCaller := by
    have actual := VM.local_get_step wasm dispatch limits
      {start with frame := {start.frame with code := [], stack := []}}
      (cleanInner.drop 1) 0
    simpa [step, start, afterCaller, cleanOuterFrame, cleanInner] using actual
  have pushesMask : step afterCaller = .next afterMask := by
    simpa [step, afterCaller, afterMask, cleanInner] using
      VM.constant_step wasm dispatch limits
        {start with frame := {start.frame with code := [], stack := [.i64 caller]}}
        (.i64 255) (cleanInner.drop 2)
  have masks : step afterMask = .next afterAnd := by
    have evaluated : Operands.evalNumeric (.bin .i64 .and)
        [.i64 255, .i64 caller] = .ok [.i64 (caller &&& 255)] := by rfl
    simpa [step, afterMask, afterAnd, cleanInner] using
      VM.numeric_step wasm dispatch limits
        {start with frame := {start.frame with code := [], stack := []}}
        (.bin .i64 .and) [.i64 255, .i64 caller] [.i64 (caller &&& 255)]
        (cleanInner.drop 3) evaluated
  have pushesTag : step afterAnd = .next afterTag := by
    simpa [step, afterAnd, afterTag, cleanInner] using
      VM.constant_step wasm dispatch limits
        {start with frame := {start.frame with code := [], stack := [.i64 (caller &&& 255)]}}
        (.i64 77) (cleanInner.drop 4)
  have compares : step afterTag = .next atBranch := by
    have evaluated : Operands.evalNumeric (.rel .i64 .ne)
        [.i64 77, .i64 (caller &&& 255)] = .ok [.i32 1] := by
      change Except.ok [SorobanLean.Wasm.Value.i32
        (Integer.evalRel .ne (caller &&& 255) 77)] =
        Except.ok [SorobanLean.Wasm.Value.i32 1]
      rw [flag]
    simpa [step, afterTag, atBranch, start, cleanOuterFrame, cleanInner] using
      VM.numeric_step wasm dispatch limits
        {start with frame := {start.frame with code := [], stack := []}}
        (.rel .i64 .ne) [.i64 77, .i64 (caller &&& 255)] [.i32 1]
        (cleanInner.drop 5) evaluated
  have reaches : VM.Advances step start atBranch :=
    .next gets (.next pushesMask (.next masks (.next pushesTag (.next compares .refl))))
  have escapes : step atBranch = .next trapped := by
    let target : VM.Label := ⟨.block, none, [], [.unreachable]⟩
    let branchBase := {cleanOuterFrame state caller account scratch with frame :=
      {(cleanOuterFrame state caller account scratch).frame with
        code := cleanInner.drop 6, stack := []}}
    have selected : branchBase.frame.labels.drop 0 = target :: state.frame.labels := by
      simp [branchBase, target, cleanOuterFrame]
    have taken := VM.branch_to_block wasm dispatch limits branchBase 0
      (cleanInner.drop 6) target state.frame.labels selected rfl
    have conditional := VM.branch_if_step wasm dispatch limits
      {branchBase with frame := {branchBase.frame with stack := [.i32 1]}} 0
      (cleanInner.drop 6)
    have nonzero : (1 : BitVec 32) ≠ 0 := by decide
    simp only [target, branchBase, cleanOuterFrame] at taken
    simp only [branchBase, cleanOuterFrame, nonzero, ↓reduceIte] at conditional
    rw [taken] at conditional
    simpa [step, atBranch, trapped, branchBase, target, cleanOuterFrame] using conditional
  obtain ⟨count, trace⟩ := reaches.thenTerminates (.next escapes (.done rfl))
  exact ⟨count, trapped, trace, rfl, rfl⟩

/-- f249's error-result flag in the permissionless entry takes `br_if 0` to
    the public outer rejection block. The embedded error payload is never
    treated as an account ID and authorization is not attempted. -/
theorem clean_decoder_error_flag_traps_before_authorization
    (wasm : Module) (dispatch : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller account : Word)
    (scratch : BitVec 32) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (errorFlag : Memory.loadU 64 8 memory.bytes scratch 8 = .ok 1) :
    ∃ count final,
      VM.Terminates (VM.step wasm dispatch limits)
        (cleanDecodedFrame state caller account scratch) count (.error .unreachable) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  let step := VM.step wasm dispatch limits
  let start := cleanDecodedFrame state caller account scratch
  let atLoad := {start with frame := {start.frame with
    code := load64 8 :: cleanAfterDecoder.drop 2, stack := [.i32 scratch]}}
  let afterLoad := {start with frame := {start.frame with
    code := cleanAfterDecoder.drop 2, stack := [.i64 1]}}
  let atBranch := {start with frame := {start.frame with
    code := .brIf 0 :: cleanAfterDecoder.drop 5, stack := [.i32 1]}}
  let trapped := { state with frame := {
    result := some .i64
    locals := #[.i64 caller, .i64 account, .i32 scratch]
    code := [.unreachable]
    stack := []
    labels := state.frame.labels} }
  have loads : step atLoad = .next afterLoad :=
    LendingSupply.ReceiptSubtraction.step_load_i64 wasm dispatch limits
      {start with frame := {start.frame with code := [], stack := []}}
      memory scratch 8 1 [] (cleanAfterDecoder.drop 2) visible errorFlag
  have reaches : VM.Advances step start atBranch :=
    .next rfl (.next loads (.next rfl (.next rfl .refl)))
  have escapes : step atBranch = .next trapped := rfl
  obtain ⟨count, trace⟩ := reaches.thenTerminates (.next escapes (.done rfl))
  exact ⟨count, trapped, trace, rfl, rfl⟩

/-- The owner-only force entry checks the same decoder error flag with an
    inline `if unreachable`; a malformed account cannot reach f353. -/
theorem force_decoder_error_flag_traps_before_owner_gate
    (wasm : Module) (dispatch : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (account : Word)
    (scratch : BitVec 32) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (errorFlag : Memory.loadU 64 8 memory.bytes scratch 8 = .ok 1) :
    ∃ count final,
      VM.Terminates (VM.step wasm dispatch limits)
        (forceDecodedFrame state account scratch) count (.error .unreachable) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  let step := VM.step wasm dispatch limits
  let start := forceDecodedFrame state account scratch
  let atLoad := {start with frame := {start.frame with
    code := load64 8 :: forceAfterDecoder.drop 2, stack := [.i32 scratch]}}
  let afterLoad := {start with frame := {start.frame with
    code := forceAfterDecoder.drop 2, stack := [.i64 1]}}
  let atChoice := {start with frame := {start.frame with
    code := .ite none [.unreachable] [] :: forceAfterDecoder.drop 5,
    stack := [.i32 1]}}
  let trapped := {start with frame := {start.frame with
    code := [.unreachable], stack := [],
    labels := ⟨.block, none, [], forceAfterDecoder.drop 5⟩ :: start.frame.labels}}
  have loads : step atLoad = .next afterLoad :=
    LendingSupply.ReceiptSubtraction.step_load_i64 wasm dispatch limits
      {start with frame := {start.frame with code := [], stack := []}}
      memory scratch 8 1 [] (forceAfterDecoder.drop 2) visible errorFlag
  have entersLoad : step start = .next atLoad := by
    have gets := VM.local_get_step wasm dispatch limits
      {start with frame := {start.frame with code := [], stack := []}}
      (forceAfterDecoder.drop 1) 1
    simpa [step, start, atLoad, forceDecodedFrame, forceAfterDecoder] using gets
  have reaches : VM.Advances step start atChoice :=
    .next entersLoad (.next loads (.next rfl (.next rfl .refl)))
  have chooses : step atChoice = .next trapped := rfl
  obtain ⟨count, trace⟩ := reaches.thenTerminates (.next chooses (.done rfl))
  exact ⟨count, trapped, trace, rfl, rfl⟩

theorem malformed_public_bad_debt_rolls_back {α : Type}
    (run : GuestLedger.LedgerState → GuestLedger.Request →
      Except Trap (α × GuestLedger.LedgerState))
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request)
    (rejected : run ledger request = .error Trap.unreachable) :
    Transaction.step run ledger request = (.error Trap.unreachable, ledger) := by
  exact Transaction.step_error run ledger request _ rejected

end LendingVerification.BadDebtPublicMalformed

#audit_soroban_theorem LendingVerification.BadDebtPublicMalformed.clean_wrong_caller_tag_traps_before_account_decode
#audit_soroban_theorem LendingVerification.BadDebtPublicMalformed.clean_decoder_error_flag_traps_before_authorization
#audit_soroban_theorem LendingVerification.BadDebtPublicMalformed.force_decoder_error_flag_traps_before_owner_gate
#audit_soroban_theorem LendingVerification.BadDebtPublicMalformed.malformed_public_bad_debt_rolls_back
