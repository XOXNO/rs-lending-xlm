import LendingVerification.Refinement.EndpointSpec

namespace LendingVerification.Refinement.Examples.EndpointSpecContract

open LendingVerification.Refinement

inductive Branch where
  | success
  | rejected
  deriving DecidableEq

inductive Error where
  | denied
  deriving DecidableEq

def expected (input : Bool) (state : Nat) : EndpointExecution Error Nat Nat :=
  if input then (.ok (state + 1), state + 1)
  else (.error .denied, state)

def readCell (state key : Nat) : Nat :=
  if key = 0 then state else 0

def spec : EndpointSpec Bool Nat Error Nat Branch Nat Nat where
  branches := [.success, .rejected]
  branches_nodup := by decide
  branches_nonempty := by decide
  reachable := fun _ _ => True
  classify := fun input _ => if input then .success else .rejected
  branchDomain := fun branch input _ =>
    match branch with
    | .success => input = true
    | .rejected => input = false
  expected := expected
  readCell := readCell
  writes := fun input _ => if input then [0] else []
  branch_listed := by
    intro input state _
    cases input <;> simp
  domain_exact := by
    intro branch input state _
    cases branch <;> cases input <;> simp
  branch_witness := by
    intro branch listed
    cases branch with
    | success => exact ⟨true, 0, trivial, by simp⟩
    | rejected => exact ⟨false, 0, trivial, by simp⟩
  frame := by
    intro input state _ key outside
    cases input with
    | false => simp [expected, readCell]
    | true =>
        simp only [↓reduceIte, List.mem_cons, List.not_mem_nil, or_false] at outside
        simp [readCell, outside]
  rollback := by
    intro input state error _ failed
    cases input <;> simp [expected] at failed ⊢

def actual := expected

theorem actual_satisfies : EndpointSpec.Satisfies actual spec := by
  intro input state _
  rfl

theorem both_branches_are_registered :
    ∀ branch, branch ∈ spec.branches →
      EndpointSpec.SatisfiesBranch actual spec branch :=
  (EndpointSpec.satisfies_iff_all_branches actual spec).mp actual_satisfies

theorem rejected_rolls_back (state : Nat) :
    actual false state = (.error .denied, state) := by
  exact actual_satisfies.error_and_rollback trivial (by rfl)

end LendingVerification.Refinement.Examples.EndpointSpecContract
