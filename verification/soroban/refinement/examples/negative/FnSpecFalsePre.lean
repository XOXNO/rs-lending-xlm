import LendingVerification.Refinement.FnSpec

open LendingVerification.Refinement

/- A reviewed function domain cannot be empty. -/
def falseSpec : FnSpec Unit Unit Unit Unit where
  pre := fun _ _ => False
  success := fun _ _ _ _ => True
  failure := fun _ _ _ _ => True
  pre_nonempty := by simp
