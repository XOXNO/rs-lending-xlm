import LendingVerification.Refinement.ProofAudit

namespace LendingVerification.Refinement.Examples.FnSpecContract

open LendingVerification.Refinement

inductive Error where
  | zero
  deriving DecidableEq

def model (input : Nat) (state : Nat) : EffectResult Nat Error Nat :=
  if input = 0 then .error .zero state else .ok (input + 1) state

def spec : FnSpec Nat Nat Error Nat where
  pre := fun _ _ => True
  success := fun input before output after =>
    input ≠ 0 ∧ output = input + 1 ∧ after = before
  failure := fun input before error after =>
    input = 0 ∧ error = .zero ∧ after = before
  pre_nonempty := ⟨0, 0, trivial⟩

theorem model_satisfies : FnSpec.Satisfies model spec := by
  intro input state _
  by_cases zero : input = 0
  · simp [model, spec, zero]
  · simp [model, spec, zero]

#audit_lending_effect_fn_theorem
  LendingVerification.Refinement.Examples.FnSpecContract.model_satisfies
  for LendingVerification.Refinement.Examples.FnSpecContract.model
  against LendingVerification.Refinement.Examples.FnSpecContract.spec

end LendingVerification.Refinement.Examples.FnSpecContract
