import Lake
open Lake DSL

/-
The Aeneas Lean library, at the commit of the pinned Aeneas release (see
../README.md). Lake resolves its Mathlib dependency; `lake exe cache get`
downloads prebuilt Mathlib files.
-/
require aeneas from git
  "https://github.com/AeneasVerif/aeneas.git" @ "0d21a9ec7bbbb110110cacc14464a47fd71c8705" / "backends" / "lean"

require soroban_lean_aeneas from git
  "https://github.com/mihaieremia/soroban-lean.git" @ "e3462ef98f201340d37387fa735f8feb04c49071" / "aeneas-bridge"

package «lending-aeneas» where
  leanOptions := #[⟨`weak.linter.dupNamespace, false⟩]

@[default_target] lean_lib «RatesAeneas» {}

-- One library per extraction crate (see ../WRITING-PROOFS.md). Each root file
-- (`PoolAeneas.lean`, ...) imports its generated code and proofs, and ends
-- with `#assert_standard_axioms`, so building a library fails on any `sorry`
-- or added axiom.
lean_lib «PoolAeneas» {}
lean_lib «ControllerAeneas» {}
lean_lib «OracleAeneas» {}
lean_lib «EntrypointsAeneas» {}

-- Rounding specifications (`IsFloor`, `IsCeil`, `IsHalfUp`) shared by the
-- rates, pool and controller libraries: they import only Mathlib.
lean_lib «FixedPoint» {}

-- The `#assert_standard_axioms` command (Audit.lean).
lean_lib «Audit» {}

-- Soroban host arithmetic & stateful ledger correspondence proofs bridging
-- the untouched production Aeneas extractions onto `SorobanLean` / `SorobanLeanAeneas`.
lean_lib «SorobanBridge» where
  globs := #[.submodules `SorobanBridge]
