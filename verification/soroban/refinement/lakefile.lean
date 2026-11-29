import Lake
open Lake DSL

package lending_refinement

require soroban_lean from git
  (get_config? sorobanLeanGit |>.getD "") @ "681b149eb63acc88f7688628dc5cf112d15c0900"

@[default_target]
lean_lib LendingVerificationRefinement where
  globs := #[.one `LendingVerificationRefinement,
    .submodules `LendingVerification.Refinement]
