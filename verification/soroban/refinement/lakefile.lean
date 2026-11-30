import Lake
open Lake DSL

package lending_refinement

require soroban_lean from git
  (get_config? sorobanLeanGit |>.getD "") @ "681b149eb63acc88f7688628dc5cf112d15c0900"

/- The reviewed source semantics are the checked Aeneas extraction in this
repository.  Keeping it as a Lake dependency lets one theorem mention both the
generated Rust function and Soroban Lean's exact Wasm semantics. -/
require «lending-aeneas» from "../../aeneas/lean"

@[default_target]
lean_lib LendingVerificationRefinement where
  globs := #[.one `LendingVerificationRefinement,
    .submodules `LendingVerification.Refinement]
