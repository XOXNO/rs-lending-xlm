import LendingVerification.Refinement.ProofAudit

open SorobanLean.Wasm
open LendingVerification.Refinement
open LendingVerification.Refinement.WasmFunction

def signature : FuncType := { params := #[], result := none }

def function : Function :=
  { typeIndex := 0, locals := #[], body := [.unreachable] }

def reference : Ref :=
  { index := 0, signature, function }

def source : Unit → Unit → EffectResult Unit Trap Unit :=
  fun _ _ => .error .unreachable ()

def spec : FnSpec Unit Unit Trap Unit where
  pre := fun _ _ => True
  success := fun _ _ _ _ => False
  failure := fun _ _ error _ => error = .unreachable
  pre_nonempty := ⟨(), (), trivial⟩

def machine : VM.State Unit :=
  { frame := { result := none, code := function.body }
    inst := {}
    host := () }

/- Even a representation predicate may not narrow or manufacture its domain
by consulting the reviewed specification. -/
def specDependent : Binding reference Unit Unit Trap Unit Unit where
  host := fun _ _ _ _ memory state =>
    { result := .error .unsupportedImport, memory, state }
  limits := fun _ _ => {}
  entry := fun input state entered => spec.pre input state ∧ entered = machine
  project := fun outcome =>
    match outcome with
    | .trapped wasmTrap final => some (.error wasmTrap final.host)
    | .returned _ => none
  entry_shape := by
    intro input state entered atEntry
    rcases atEntry with ⟨_, rfl⟩
    exact ⟨rfl, rfl⟩

#audit_lending_refinement_binding specDependent independent_of source against spec
