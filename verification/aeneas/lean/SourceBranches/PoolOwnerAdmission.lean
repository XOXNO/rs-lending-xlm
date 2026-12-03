import PoolAeneas.Funs

open Aeneas Aeneas.Std Result pool_aeneas

namespace SourceBranches.PoolOwnerAdmission

/-- The generated owner prelude decodes the owner observation before testing
presence or requiring authorization. The extraction represents OwnerNotSet
by a panic. Any owner failure stops the caller before entering its body. -/
def ownerPrelude : Prop :=
  ∀ env,
    ownable.get_owner env = env.owner ∧
    ownable.enforce_owner_auth env = (do
      let stored ← env.owner
      match stored with
      | none => fail .panic
      | some owner =>
        aeneas_pool_shim.Address.require_auth owner
        ok owner)

theorem owner_prelude : ownerPrelude := by
  intro env
  have read : ownable.get_owner env = env.owner := by
    simp [ownable.get_owner, aeneas_pool_shim.Env.storage,
      aeneas_pool_shim.Storage.instance, aeneas_pool_shim.Instance.get]
  refine ⟨read, ?_⟩
  simp only [ownable.enforce_owner_auth, read]
  congr 1

/-- The owner gate rejects an absent decoded instance slot before the
operation continuation. -/
def ownerMissing : Prop :=
  ∀ env, env.owner = ok none → ownable.enforce_owner_auth env = fail .panic

theorem owner_missing : ownerMissing := by
  intro env missing
  simp [(owner_prelude env).2, missing]

/-- The generated gate propagates the failure of the actual returned
owner's authorization call, preserving the source order. -/
theorem owner_denial_propagates (env : aeneas_pool_shim.Env) (owner : aeneas_pool_shim.Address)
    (error : Error) (read : env.owner = ok (some owner))
    (denied : aeneas_pool_shim.Address.require_auth owner = fail error) :
    ownable.enforce_owner_auth env = fail error := by
  simp [(owner_prelude env).2, read, denied]

end SourceBranches.PoolOwnerAdmission
