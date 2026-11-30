namespace LendingVerification.Refinement

/-- Exact transaction result, including the state selected by the outer
commit-or-rollback boundary. -/
abbrev EndpointExecution (Error Output State : Type _) := Except Error Output × State

structure EndpointSpec
    (Input State Error Output Branch Key Cell : Type _) where
  branches : List Branch
  branches_nodup : branches.Nodup
  branches_nonempty : branches ≠ []
  reachable : Input → State → Prop
  classify : Input → State → Branch
  branchDomain : Branch → Input → State → Prop
  expected : Input → State → EndpointExecution Error Output State
  readCell : State → Key → Cell
  writes : Input → State → List Key
  branch_listed : ∀ input state, reachable input state →
    classify input state ∈ branches
  domain_exact : ∀ branch input state, reachable input state →
    (branchDomain branch input state ↔ classify input state = branch)
  branch_witness : ∀ branch, branch ∈ branches →
    ∃ input state, reachable input state ∧ classify input state = branch
  frame : ∀ input state, reachable input state → ∀ key,
    key ∉ writes input state →
      readCell (expected input state).2 key = readCell state key
  rollback : ∀ input state error, reachable input state →
    (expected input state).1 = .error error → (expected input state).2 = state

namespace EndpointSpec

def Satisfies
    (actual : Input → State → EndpointExecution Error Output State)
    (spec : EndpointSpec Input State Error Output Branch Key Cell) : Prop :=
  ∀ input state, spec.reachable input state →
    actual input state = spec.expected input state

def SatisfiesBranch
    (actual : Input → State → EndpointExecution Error Output State)
    (spec : EndpointSpec Input State Error Output Branch Key Cell)
    (branch : Branch) : Prop :=
  ∀ input state, spec.reachable input state →
    spec.classify input state = branch →
      actual input state = spec.expected input state

theorem satisfies_iff_all_branches
    (actual : Input → State → EndpointExecution Error Output State)
    (spec : EndpointSpec Input State Error Output Branch Key Cell) :
    Satisfies actual spec ↔
      ∀ branch, branch ∈ spec.branches → SatisfiesBranch actual spec branch := by
  constructor
  · intro holds branch _ input state reachable _
    exact holds input state reachable
  · intro holds input state reachable
    let branch := spec.classify input state
    exact holds branch (spec.branch_listed input state reachable)
      input state reachable rfl

theorem exists_reachable
    (spec : EndpointSpec Input State Error Output Branch Key Cell) :
    ∃ input state, spec.reachable input state := by
  cases listed : spec.branches with
  | nil => exact False.elim (spec.branches_nonempty listed)
  | cons branch rest =>
      obtain ⟨input, state, reachable, _⟩ :=
        spec.branch_witness branch (by simp [listed])
      exact ⟨input, state, reachable⟩

theorem Satisfies.error_and_rollback
    {actual : Input → State → EndpointExecution Error Output State}
    {spec : EndpointSpec Input State Error Output Branch Key Cell}
    (holds : Satisfies actual spec)
    (reachable : spec.reachable input state)
    (expectedError : (spec.expected input state).1 = .error error) :
    actual input state = (.error error, state) := by
  rw [holds input state reachable]
  exact Prod.ext expectedError (spec.rollback input state error reachable expectedError)

theorem Satisfies.frame
    {actual : Input → State → EndpointExecution Error Output State}
    {spec : EndpointSpec Input State Error Output Branch Key Cell}
    (holds : Satisfies actual spec)
    (reachable : spec.reachable input state)
    (outside : key ∉ spec.writes input state) :
    spec.readCell (actual input state).2 key = spec.readCell state key := by
  rw [holds input state reachable]
  exact spec.frame input state reachable key outside

end EndpointSpec

end LendingVerification.Refinement
