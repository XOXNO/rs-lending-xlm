import SorobanLean.Wasm.Execution

namespace LendingVerification.Refinement

/-! # Reviewed function specifications

This module separates readable contract behavior from the Wasm trace that
establishes it. A failed effect retains its state at the exact failure boundary.
The linked transaction layer separately proves outer rollback.
-/

inductive EffectResult (State Error Output : Type) where
  | ok (value : Output) (state : State)
  | error (cause : Error) (state : State)
  deriving Repr

namespace EffectResult

def bind (result : EffectResult State Error Output)
    (next : Output → State → EffectResult State Error Next) :
    EffectResult State Error Next :=
  match result with
  | .ok value state => next value state
  | .error cause state => .error cause state

def map (transform : Output → Next) :
    EffectResult State Error Output → EffectResult State Error Next
  | .ok value state => .ok (transform value) state
  | .error cause state => .error cause state

def mapError (transform : Error → NextError) :
    EffectResult State Error Output → EffectResult State NextError Output
  | .ok value state => .ok value state
  | .error cause state => .error (transform cause) state

end EffectResult

inductive PureResult (Error Output : Type) where
  | ok (value : Output)
  | error (cause : Error)
  deriving Repr

namespace PureResult

def lift (state : State) : PureResult Error Output → EffectResult State Error Output
  | .ok value => .ok value state
  | .error cause => .error cause state

end PureResult

/-- A reviewed total specification. The nonempty precondition witness prevents
`pre := False` from creating vacuous proof credit. -/
structure FnSpec (Input State Error Output : Type) where
  pre : Input → State → Prop
  success : Input → State → Output → State → Prop
  failure : Input → State → Error → State → Prop
  pre_nonempty : ∃ input state, pre input state

namespace FnSpec

def Satisfies (model : Input → State → EffectResult State Error Output)
    (spec : FnSpec Input State Error Output) : Prop :=
  ∀ input before, spec.pre input before →
    match model input before with
    | .ok value after => spec.success input before value after
    | .error cause after => spec.failure input before cause after

theorem success_of_satisfies
    (satisfies : Satisfies model spec) (allowed : spec.pre input before)
    (executed : model input before = .ok value after) :
    spec.success input before value after := by
  have covered := satisfies input before allowed
  simpa [executed] using covered

theorem failure_of_satisfies
    (satisfies : Satisfies model spec) (allowed : spec.pre input before)
    (executed : model input before = .error cause after) :
    spec.failure input before cause after := by
  have covered := satisfies input before allowed
  simpa [executed] using covered

end FnSpec

structure PureFnSpec (Input Error Output : Type) where
  pre : Input → Prop
  success : Input → Output → Prop
  failure : Input → Error → Prop
  pre_nonempty : ∃ input, pre input

namespace PureFnSpec

def Satisfies (model : Input → PureResult Error Output)
    (spec : PureFnSpec Input Error Output) : Prop :=
  ∀ input, spec.pre input →
    match model input with
    | .ok value => spec.success input value
    | .error cause => spec.failure input cause

def effectSpec [Nonempty State] (spec : PureFnSpec Input Error Output) :
    FnSpec Input State Error Output where
  pre := fun input _ => spec.pre input
  success := fun input before value after =>
    after = before ∧ spec.success input value
  failure := fun input before cause after =>
    after = before ∧ spec.failure input cause
  pre_nonempty := by
    obtain ⟨input, allowed⟩ := spec.pre_nonempty
    let ⟨state⟩ := ‹Nonempty State›
    exact ⟨input, state, allowed⟩

theorem lift_satisfies [Nonempty State]
    (satisfies : Satisfies model spec) :
    FnSpec.Satisfies (fun input state => (model input).lift state)
      (effectSpec (State := State) spec) := by
  intro input state allowed
  have covered := satisfies input allowed
  cases executed : model input <;>
    simp [PureResult.lift, effectSpec, executed] at covered ⊢ <;>
    exact covered

end PureFnSpec

end LendingVerification.Refinement
