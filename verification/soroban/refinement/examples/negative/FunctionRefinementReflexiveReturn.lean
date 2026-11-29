import LendingVerification.Refinement.FunctionRefinement

open SorobanLean.Wasm
open LendingVerification.Refinement.WasmFunction

def machine : VM.State Unit :=
  { frame := { result := none, code := [] }
    inst := {}
    host := () }

def transition : VM.State Unit → VM.Step Unit := fun state => .next state

/- Reflexive `Advances` is not a function return. -/
theorem reflexive_is_not_return :
    Execution transition machine (.returned machine) := by
  exact .returned .refl (by simp)
