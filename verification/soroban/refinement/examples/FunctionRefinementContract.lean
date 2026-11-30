import LendingVerification.Refinement.ProofAudit

namespace LendingVerification.Refinement.Examples.FunctionRefinementContract

open SorobanLean.Wasm
open LendingVerification.Refinement
open LendingVerification.Refinement.WasmFunction

def signature : FuncType := { params := #[], result := none }

def function : Function :=
  { typeIndex := 0, locals := #[], body := [.unreachable] }

def wasm : Module :=
  { types := #[signature], functions := #[function] }

def reference : Ref :=
  { index := 0, signature, function }

def host : VM.Host Unit := fun _ _ memory state =>
  { result := .error .unsupportedImport, memory, state }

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

def binding : Binding reference Unit Unit Trap Unit Unit where
  host := fun _ _ => host
  limits := fun _ _ => {}
  entry := fun _ _ state => state = machine
  project := fun outcome =>
    match outcome with
    | .trapped wasmTrap final => some (.error wasmTrap final.host)
    | .returned _ => none
  entry_shape := by
    intro input state entered atEntry
    subst entered
    exact ⟨rfl, rfl⟩

theorem wasm_refines_source : Refines wasm reference source spec binding := by
  refine ⟨⟨by decide, rfl, rfl⟩, ?_, ?_⟩
  · intro input state _
    exact ⟨machine, rfl⟩
  · intro input sourceState entered _ atEntry
    subst entered
    exact ⟨.trapped .unreachable machine, .trapped (.done rfl), rfl⟩

theorem refinement_has_real_execution :
    ∃ input sourceState entered outcome,
      spec.pre input sourceState ∧
      binding.entry input sourceState entered ∧
      Execution
        (VM.step wasm (binding.host input sourceState)
          (binding.limits input sourceState))
        entered outcome ∧
      binding.project outcome =
        some (source input sourceState) :=
  wasm_refines_source.exists_execution

#audit_lending_refinement_binding
  LendingVerification.Refinement.Examples.FunctionRefinementContract.binding
  independent_of
  LendingVerification.Refinement.Examples.FunctionRefinementContract.source
  against LendingVerification.Refinement.Examples.FunctionRefinementContract.spec

end LendingVerification.Refinement.Examples.FunctionRefinementContract
