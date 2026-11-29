import LendingVerification.Refinement.FunctionRefinement

open SorobanLean.Wasm
open LendingVerification.Refinement
open LendingVerification.Refinement.WasmFunction

def reference : Ref :=
  { index := 0
    signature := { params := #[], result := none }
    function := { typeIndex := 0, locals := #[], body := [] } }

def source : Unit → Unit → EffectResult Unit Unit Unit :=
  fun _ state => .ok () state

def spec : FnSpec Unit Unit Unit Unit where
  pre := fun _ _ => True
  success := fun _ _ _ _ => True
  failure := fun _ _ _ _ => True
  pre_nonempty := ⟨(), (), trivial⟩

/- The binding cannot replace `spec.pre` with a narrower private domain. -/
def narrowed : Binding reference Unit Unit Unit Unit Unit source spec where
  domain := fun _ _ => False
  host := fun _ _ _ _ memory state =>
    { result := .error .unsupportedImport, memory, state }
  limits := fun _ _ => {}
  entry := fun _ _ _ => False
  project := fun _ _ _ => none
  entry_total := by simp [spec]
  entry_shape := by simp
