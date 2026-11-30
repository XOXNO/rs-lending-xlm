import LendingVerification.Refinement.ProofAudit

open SorobanLean.Wasm
open LendingVerification.Refinement
open LendingVerification.Refinement.WasmFunction

def signature : FuncType := { params := #[], result := none }

def function : Function :=
  { typeIndex := 0, locals := #[], body := [.unreachable] }

def reference : Ref :=
  { index := 0, signature, function }

def machine : VM.State Unit :=
  { frame := { result := none, code := function.body }
    inst := {}
    host := () }

def source : Unit → Unit → EffectResult Unit Trap Unit :=
  fun _ _ => .error .unreachable ()

def spec : FnSpec Unit Unit Trap Unit where
  pre := fun _ _ => True
  success := fun _ _ _ _ => False
  failure := fun _ _ error _ => error = .unreachable
  pre_nonempty := ⟨(), (), trivial⟩

/- This binding ignores the Wasm result and manufactures the reviewed source
answer. It is well typed, but it must never pass the proof-credit audit. -/
def selfFulfilling : Binding reference Unit Unit Trap Unit Unit where
  host := fun _ _ _ _ memory state =>
    { result := .error .unsupportedImport, memory, state }
  limits := fun _ _ => {}
  entry := fun _ _ state => state = machine
  project := fun _ => some (source () ())
  entry_shape := by
    intro input state entered atEntry
    subst entered
    exact ⟨rfl, rfl⟩

#audit_lending_refinement_binding selfFulfilling independent_of source against spec
