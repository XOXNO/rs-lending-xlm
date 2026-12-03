import SourceBranches.PoolOwnerAdmission

open Aeneas Aeneas.Std Result pool_aeneas

namespace SourceBranches.PoolOwnerDenial

/-- Once the instance owner is decoded, denial of that owner's SDK
authorization returns the same source error before the guarded operation.
The continuation is arbitrary, so the proof applies to every Pool
`only_owner` financial wrapper. -/
def deniedBeforeOperation : Prop :=
  ∀ (env : aeneas_pool_shim.Env) (owner : aeneas_pool_shim.Address)
    (error : Error) (α : Type) (operation : Result α),
    env.owner = ok (some owner) →
    aeneas_pool_shim.Address.require_auth owner = fail error →
    (do
      let _ ← ownable.enforce_owner_auth env
      operation) = fail error

theorem denied_before_operation : deniedBeforeOperation := by
  intro env owner error α operation stored denied
  simp [PoolOwnerAdmission.owner_denial_propagates env owner error stored denied]

end SourceBranches.PoolOwnerDenial
