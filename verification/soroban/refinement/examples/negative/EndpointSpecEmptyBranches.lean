import LendingVerification.Refinement.EndpointSpec

open LendingVerification.Refinement

/- A reviewed endpoint cannot advertise an empty branch set. -/
def emptyBranches : EndpointSpec Unit Unit Unit Unit Unit Unit Unit where
  branches := []
  branches_nodup := by simp
  branches_nonempty := by simp
  reachable := fun _ _ => True
  classify := fun _ _ => ()
  branchDomain := fun _ _ _ => True
  expected := fun _ state => (.ok (), state)
  readCell := fun _ _ => ()
  writes := fun _ _ => []
  branch_listed := by simp
  domain_exact := by simp
  branch_witness := by simp
  frame := by simp
  rollback := by simp
