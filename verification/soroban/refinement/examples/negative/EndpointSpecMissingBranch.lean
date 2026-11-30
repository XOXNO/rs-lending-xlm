import LendingVerification.Refinement.EndpointSpec

open LendingVerification.Refinement

inductive Branch where
  | success
  | rejected
  deriving DecidableEq

/- Reachable rejected executions cannot be omitted from the list. -/
def missingRejected : EndpointSpec Bool Unit Unit Unit Branch Unit Unit where
  branches := [.success]
  branches_nodup := by simp
  branches_nonempty := by simp
  reachable := fun _ _ => True
  classify := fun input _ => if input then .success else .rejected
  branchDomain := fun branch input _ =>
    match branch with
    | .success => input = true
    | .rejected => input = false
  expected := fun _ state => (.ok (), state)
  readCell := fun _ _ => ()
  writes := fun _ _ => []
  branch_listed := by
    intro input state _
    cases input <;> simp
  domain_exact := by
    intro branch input state _
    cases branch <;> cases input <;> simp
  branch_witness := by
    intro branch listed
    cases branch with
    | success => exact ⟨true, (), trivial, by simp⟩
    | rejected => simp at listed
  frame := by simp
  rollback := by simp
