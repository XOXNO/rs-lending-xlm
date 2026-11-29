import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingPriceAggregator.OwnerReturn

open SorobanLean.Host SorobanLean.Wasm

private def ownerTail : List Instr := [.const (.i64 2), .localGet 1, .select]

private def exportReturnTail (wasm : Module) : Option (List Instr) := do
  let entry ← wasm.exports.find? fun entry => entry.name == "get_owner" && entry.kind == .func
  guard (wasm.imports.size ≤ entry.index)
  let f ← wasm.functions[entry.index - wasm.imports.size]?
  return f.body.drop (f.body.length - ownerTail.length)

private def matchesTail : List Instr → Bool
  | [.const (.i64 val), .localGet 1, .select] => val == 2
  | _ => false

def checked (wasm : Module) : Bool :=
  (exportReturnTail wasm).any matchesTail

private theorem matches_exact (tail : List Instr) (h : matchesTail tail = true) :
    tail = ownerTail := by
  unfold matchesTail at h
  split at h
  · have literal := beq_iff_eq.mp h
    subst_vars
    rfl
  · contradiction

private def frame (state : VM.State σ) (code : List Instr) (stack : List Value) :
    VM.State σ :=
  { state with frame := { state.frame with code, stack } }

/-- Once the preceding code has loaded the owner word and the presence flag,
    the released return suffix selects the exact wire for the optional address. -/
theorem loaded_selects_owner_or_void {bytes : ByteArray} (release : Contract.Loaded bytes 28)
    (shape : checked release.core = true) (dispatch : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (occupied : BitVec 32) (ownerWord : BitVec 64) (stack : List Value)
    (flag : state.frame.locals[1]? = some (.i32 occupied)) :
    exportReturnTail release.core = some ownerTail ∧
    VM.Advances (VM.step release.core dispatch limits)
      (frame state ownerTail (.i64 ownerWord :: stack))
      (frame state [] ((if occupied = 0 then .i64 2 else .i64 ownerWord) :: stack)) := by
  constructor
  · unfold checked at shape
    cases tail : exportReturnTail release.core with
    | none => simp [tail] at shape
    | some code =>
      simp only [tail, Option.any_some] at shape
      simp only [matches_exact code shape]
  · have flagRead := VM.local_get_step release.core dispatch limits
      (frame state [] (.i64 2 :: .i64 ownerWord :: stack)) [.select] 1
    have loaded : VM.step release.core dispatch limits
        (frame state [.localGet 1, .select] (.i64 2 :: .i64 ownerWord :: stack)) =
        .next (frame state [.select] (.i32 occupied :: .i64 2 :: .i64 ownerWord :: stack)) := by
      simpa only [frame, flag] using flagRead
    have last : VM.step release.core dispatch limits
        (frame state [.select] (.i32 occupied :: .i64 2 :: .i64 ownerWord :: stack)) =
        .next (frame state [] ((if occupied = 0 then .i64 2 else .i64 ownerWord) :: stack)) :=
      VM.select_step release.core dispatch limits (frame state [] stack)
        [] occupied (.i64 ownerWord) (.i64 2) rfl
    exact .next rfl (.next loaded (.next last .refl))

end LendingPriceAggregator.OwnerReturn

#audit_soroban_theorem LendingPriceAggregator.OwnerReturn.loaded_selects_owner_or_void

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Price Aggregator Wasm path")
  let .ok loaded := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "invalid Price Aggregator Wasm")
  unless LendingPriceAggregator.OwnerReturn.checked loaded.core do
    throw (IO.userError "the Price Aggregator owner return suffix differs from the checked sequence")
  IO.println "Price Aggregator get_owner return suffix matches the audited selection proof."
