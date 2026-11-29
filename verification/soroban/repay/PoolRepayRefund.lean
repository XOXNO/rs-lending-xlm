import ReceiptSubtraction
import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import SorobanLean.Wasm.Execution

namespace LendingRepay

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none else wasm.functions[index - wasm.imports.size]?

private def scan (accept : List Instr → Bool) : List Instr → Bool
  | [] => false
  | head :: tail => accept (head :: tail) || scan accept tail

private def hasOwnerGate : List Instr → Bool
  | .localGet 1 :: .const (.i64 mask) :: .numeric (.bin .i64 .and) ::
      .const (.i64 vectorTag) :: .numeric (.rel .i64 .ne) :: .brIf 0 ::
      .call 125 :: .call 68 :: _ =>
    decide (mask = 255 ∧ vectorTag = 75)
  | _ => false

private def refundCallOperands : List Instr :=
  [.localGet 2, .memory (.load .i64 8 false 3 528), .localGet 0, .localGet 18, .localGet 19]

/-- The f161 instructions from loading the asset word through the f57 call. -/
def poolRepayRefundCallCode : List Instr := refundCallOperands ++ [.call 57]

private def findRefundCall : List Instr → Option (List Instr)
  | [] => none
  | instruction :: body =>
    if LendingSupply.ReceiptSubtraction.checksPrefix poolRepayRefundCallCode (instruction :: body) then
      some ((instruction :: body).drop poolRepayRefundCallCode.length)
    else findRefundCall body

private def repayEntryCode (body : List Instr) : Option (List Instr) :=
  match body.drop 5 with
  | .block none (.block none (.block none code :: _) :: _) :: _ => some code
  | _ => none

private def repayLoops (code : List Instr) : List (List Instr) :=
  code.filterMap fun
    | .block none (.loop none leg :: _) => some leg
    | _ => none

/-- Instructions after the refund call in the decoded Pool repay loop. -/
def poolRepayRefundContinuation (wasm : Module) : Option (List Instr) := do
  let fn ← functionAt wasm 161
  let entry ← repayEntryCode fn.body
  (repayLoops entry).findSome? findRefundCall

/-- The Pool repay export checks the action-vector tag and calls the shared
owner gate before entering its batch. In the loop it passes the payer
from parameter zero to the transfer helper, alongside the refund limbs. -/
def poolRepaySitesChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "repay")).any (fun entry =>
    entry.kind == .func && entry.index == 161) &&
  (VM.functionType wasm 161).toOption == some ⟨#[.i64, .i64], some .i64⟩ &&
  (functionAt wasm 161).any (fun fn => (repayEntryCode fn.body).any (scan hasOwnerGate)) &&
  (poolRepayRefundContinuation wasm).isSome

private theorem foundRefundCall {body rest : List Instr} (found : findRefundCall body = some rest) :
    ∃ earlier, body = earlier ++ poolRepayRefundCallCode ++ rest := by
  induction body with
  | nil => contradiction
  | cons instruction body ih =>
    by_cases matched : LendingSupply.ReceiptSubtraction.checksPrefix poolRepayRefundCallCode (instruction :: body) = true
    · have drop : (instruction :: body).drop poolRepayRefundCallCode.length = rest := by
        simpa only [findRefundCall, matched, ↓reduceIte, Option.some.injEq] using found
      obtain ⟨remaining, code⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix matched
      rw [code, List.drop_left] at drop
      exact ⟨[], code.trans (congrArg (poolRepayRefundCallCode ++ ·) drop)⟩
    · have tailFound : findRefundCall body = some rest := by
        simpa only [findRefundCall, matched, Bool.false_eq_true, ↓reduceIte] using found
      obtain ⟨earlier, code⟩ := ih tailFound
      exact ⟨instruction :: earlier, congrArg (instruction :: ·) code⟩

/-- The checked continuation is attached to the outgoing refund call inside
the decoded batch loop of `repay`, after the three entry blocks of f161. -/
theorem poolRepayRefundSite (wasm : Module) (checked : poolRepaySitesChecked wasm = true) :
    ∃ fn entry leg earlier rest, functionAt wasm 161 = some fn ∧ repayEntryCode fn.body = some entry ∧
      leg ∈ repayLoops entry ∧ leg = earlier ++ poolRepayRefundCallCode ++ rest ∧
      poolRepayRefundContinuation wasm = some rest := by
  have accepted := (Bool.and_eq_true_iff.mp checked).2
  cases site : poolRepayRefundContinuation wasm with
  | none => simp [site] at accepted
  | some rest =>
    cases hasFunction : functionAt wasm 161 with
    | none => simp [poolRepayRefundContinuation, hasFunction, Bind.bind, Option.bind] at site
    | some fn =>
      cases hasEntry : repayEntryCode fn.body with
      | none => simp [poolRepayRefundContinuation, hasFunction, hasEntry, Bind.bind, Option.bind] at site
      | some entry =>
        have matchSite : (repayLoops entry).findSome? findRefundCall = some rest := by
          simpa [poolRepayRefundContinuation, hasFunction, hasEntry, Bind.bind, Option.bind] using site
        obtain ⟨leg, member, found⟩ := List.exists_of_findSome?_eq_some matchSite
        obtain ⟨earlier, code⟩ := foundRefundCall found
        exact ⟨fn, entry, leg, earlier, rest, rfl, hasEntry, member, code, rfl⟩

/-- At the checked refund site in a reached f161 loop frame, load the asset
from the market-record pointer at offset 528. Then push the payer parameter,
the low refund limb, and the high refund limb for f57. The remaining
operands, locals, labels, instance, and host state are preserved. -/
theorem poolRepayRefundOperandsFromLoop
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolRepaySitesChecked pool.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (rest : List Instr) (site : poolRepayRefundContinuation pool.core = some rest)
    (code : state.frame.code = poolRepayRefundCallCode ++ rest)
    (record : BitVec 32) (asset payer low high : GuestObjects.Word) (memory : MemoryState)
    (recordLocal : state.frame.locals[2]? = some (.i32 record))
    (payerLocal : state.frame.locals[0]? = some (.i64 payer))
    (lowLocal : state.frame.locals[18]? = some (.i64 low))
    (highLocal : state.frame.locals[19]? = some (.i64 high))
    (visible : state.inst.memory = some memory)
    (assetLoad : Memory.loadU 64 8 memory.bytes record 528 = .ok asset) :
    (∃ fn entry leg earlier, functionAt pool.core 161 = some fn ∧ repayEntryCode fn.body = some entry ∧
      leg ∈ repayLoops entry ∧ leg = earlier ++ poolRepayRefundCallCode ++ rest) ∧
    VM.Advances (VM.step pool.core guestHost limits) state
      {state with frame := {state.frame with
        code := .call 57 :: rest
        stack := .i64 high :: .i64 low :: .i64 payer :: .i64 asset :: state.frame.stack}} := by
  obtain ⟨fn, entry, leg, earlier, actualRest, found, inEntry, inLoop, shape, extracted⟩ :=
    poolRepayRefundSite pool.core checked
  have sameRest := Option.some.inj (extracted.symm.trans site)
  subst actualRest
  refine ⟨⟨fn, entry, leg, earlier, found, inEntry, inLoop, shape⟩, ?_⟩
  let step := VM.step pool.core guestHost limits
  let frame (code : List Instr) (stack : List SorobanLean.Wasm.Value) :=
    LendingSupply.ReceiptSubtraction.frame state state.frame.locals code stack
  let underlying := state.frame.stack
  have loadsLocal (index : Nat) (value : SorobanLean.Wasm.Value) (tail : List Instr)
      (stack : List SorobanLean.Wasm.Value) (localValue : state.frame.locals[index]? = some value) :
      step (frame (.localGet index :: tail) stack) = .next (frame tail (value :: stack)) := by
    have loaded := VM.local_get_step pool.core guestHost limits (frame [] stack) tail index
    simpa only [step, frame, LendingSupply.ReceiptSubtraction.frame, localValue] using loaded
  let beforeCall := .call 57 :: rest
  let beforeHigh := .localGet 19 :: beforeCall
  let beforeLow := .localGet 18 :: beforeHigh
  let beforePayer := .localGet 0 :: beforeLow
  let beforeAsset := .memory (.load .i64 8 false 3 528) :: beforePayer
  have address := loadsLocal 2 (.i32 record) beforeAsset underlying recordLocal
  have loaded : step (frame beforeAsset (.i32 record :: underlying)) =
      .next (frame beforePayer (.i64 asset :: underlying)) :=
    LendingSupply.ReceiptSubtraction.step_load_i64 pool.core guestHost limits (frame [] underlying)
      memory record 528 asset underlying beforePayer visible assetLoad
  have payerReady := loadsLocal 0 (.i64 payer) beforeLow (.i64 asset :: underlying) payerLocal
  have lowReady := loadsLocal 18 (.i64 low) beforeHigh (.i64 payer :: .i64 asset :: underlying) lowLocal
  have highReady := loadsLocal 19 (.i64 high) beforeCall
    (.i64 low :: .i64 payer :: .i64 asset :: underlying) highLocal
  have starts : frame (.localGet 2 :: beforeAsset) underlying = state := by
    have atSite : .localGet 2 :: beforeAsset = poolRepayRefundCallCode ++ rest := rfl
    simp only [atSite, ← code, frame, LendingSupply.ReceiptSubtraction.frame, underlying]
  exact starts ▸ .next address (.next loaded (.next payerReady (.next lowReady (.next highReady .refl))))

end LendingRepay

#audit_soroban_theorem LendingRepay.poolRepayRefundSite
#audit_soroban_theorem LendingRepay.poolRepayRefundOperandsFromLoop
