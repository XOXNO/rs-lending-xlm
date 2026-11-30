import LendingVerification.Refinement.FnSpec

namespace LendingVerification.Refinement.WasmFunction

open SorobanLean.Wasm

/-- One exact defined function in a decoded Wasm module. -/
structure Ref where
  index : Nat
  signature : FuncType
  function : Function

def Ref.Resolves (reference : Ref) (wasm : Module) : Prop :=
  wasm.imports.size ≤ reference.index ∧
  wasm.functions[reference.index - wasm.imports.size]? = some reference.function ∧
  VM.functionType wasm reference.index = .ok reference.signature

inductive Outcome (HostState : Type) where
  | returned (final : VM.State HostState)
  | trapped (trap : Trap) (final : VM.State HostState)

/-- A normal return must reach a saved caller. `VM.Advances.refl` alone cannot
count as a completed function. Traps must be genuine terminal VM results. -/
inductive Execution (transition : VM.State HostState → VM.Step HostState)
    (initial : VM.State HostState) : Outcome HostState → Prop where
  | returned (execution : VM.Advances transition initial final)
      (returnedToCaller : final.callers.length < initial.callers.length) :
      Execution transition initial (.returned final)
  | trapped (execution : VM.Terminates transition initial count (.error trap) final) :
      Execution transition initial (.trapped trap final)

def ResourceFailure : Trap → Prop
  | .outOfFuel | .resourceLimit => True
  | _ => False

/-- Representation boundary for one exact Wasm function. The binding is
independent of the source model and specification. The representation may
encode source input and state into the initial machine, but `project` can
inspect only the concrete Wasm outcome. The proof audit separately rejects
bindings whose definitions depend on the reviewed source model or spec. -/
structure Binding
    (reference : Ref) (Input SourceState Error Output HostState : Type _) where
  host : Input → SourceState → VM.Host HostState
  limits : Input → SourceState → VM.LimitsConfig
  entry : Input → SourceState → VM.State HostState → Prop
  project : Outcome HostState →
    Option (EffectResult SourceState Error Output)
  entry_shape : ∀ input state machine, entry input state machine →
    machine.frame.result = reference.signature.result ∧
    machine.frame.code = reference.function.body

/-- Diagnostic evidence only. A genuine resource trap is allowed, so this
relation never earns source-refinement or endpoint credit. -/
def RefinesOrResourceFailure
    (wasm : Module) (reference : Ref)
    (source : Input → SourceState → EffectResult SourceState Error Output)
    (spec : FnSpec Input SourceState Error Output)
    (binding : Binding reference Input SourceState Error Output HostState) : Prop :=
  reference.Resolves wasm ∧
  (∀ input sourceState, spec.pre input sourceState →
    ∃ machine, binding.entry input sourceState machine) ∧
  ∀ input sourceState machine,
      spec.pre input sourceState →
      binding.entry input sourceState machine →
        ∃ outcome,
          Execution
            (VM.step wasm (binding.host input sourceState)
              (binding.limits input sourceState))
            machine outcome ∧
          (binding.project outcome = some (source input sourceState) ∨
            match outcome with
            | .trapped trap _ => ResourceFailure trap
            | .returned _ => False)

/-- Credit-bearing refinement. Every admitted source state has a genuine Wasm
completion whose deterministic projection is exactly the named source result. -/
def RefinesWithoutResource
    (wasm : Module) (reference : Ref)
    (source : Input → SourceState → EffectResult SourceState Error Output)
    (spec : FnSpec Input SourceState Error Output)
    (binding : Binding reference Input SourceState Error Output HostState) : Prop :=
  reference.Resolves wasm ∧
  (∀ input sourceState, spec.pre input sourceState →
    ∃ machine, binding.entry input sourceState machine) ∧
  ∀ input sourceState machine,
      spec.pre input sourceState →
      binding.entry input sourceState machine →
        ∃ outcome,
          Execution
            (VM.step wasm (binding.host input sourceState)
              (binding.limits input sourceState))
            machine outcome ∧
          binding.project outcome = some (source input sourceState)

abbrev Refines := @RefinesWithoutResource

namespace RefinesWithoutResource

theorem resolves
    {binding : Binding reference Input SourceState Error Output HostState}
    (proof : RefinesWithoutResource wasm reference source spec binding) :
    reference.Resolves wasm :=
  proof.1

theorem execution
    {binding : Binding reference Input SourceState Error Output HostState}
    (proof : RefinesWithoutResource wasm reference source spec binding)
    (allowed : spec.pre input sourceState)
    (atEntry : binding.entry input sourceState machine) :
    ∃ outcome,
      Execution
        (VM.step wasm (binding.host input sourceState)
          (binding.limits input sourceState))
        machine outcome ∧
      binding.project outcome =
        some (source input sourceState) :=
  proof.2.2 input sourceState machine allowed atEntry

theorem exists_execution
    {binding : Binding reference Input SourceState Error Output HostState}
    (proof : RefinesWithoutResource wasm reference source spec binding) :
    ∃ input sourceState machine outcome,
      spec.pre input sourceState ∧
      binding.entry input sourceState machine ∧
      Execution
        (VM.step wasm (binding.host input sourceState)
          (binding.limits input sourceState))
        machine outcome ∧
      binding.project outcome =
        some (source input sourceState) := by
  obtain ⟨input, sourceState, allowed⟩ := spec.pre_nonempty
  obtain ⟨machine, atEntry⟩ := proof.2.1 input sourceState allowed
  obtain ⟨outcome, execution, projected⟩ :=
    proof.2.2 input sourceState machine allowed atEntry
  exact ⟨input, sourceState, machine, outcome, allowed, atEntry, execution, projected⟩

theorem withResourceFailure
    {binding : Binding reference Input SourceState Error Output HostState}
    (proof : RefinesWithoutResource wasm reference source spec binding) :
    RefinesOrResourceFailure wasm reference source spec binding := by
  refine ⟨proof.1, proof.2.1, ?_⟩
  intro input sourceState machine allowed atEntry
  obtain ⟨outcome, execution, projected⟩ :=
    proof.2.2 input sourceState machine allowed atEntry
  exact ⟨outcome, execution, .inl projected⟩

end RefinesWithoutResource

end LendingVerification.Refinement.WasmFunction
