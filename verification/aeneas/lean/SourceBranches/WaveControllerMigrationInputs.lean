import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerMigrationInputs

open aeneas_soroban_shim

#guard read_discriminant errors.GenericError.InvalidPayments = 16#u32
#guard read_discriminant errors.GenericError.BlendPoolNotApproved = 42#u32
#guard read_discriminant errors.GenericError.AssetsAreTheSame = 7#u32

/-- All three empty input vectors fail before observing the Blend allowlist. -/
def emptyMigration : Prop :=
  ∀ env pool, migration_inputs.validate_migration_request env pool [] [] [] =
    fail .assertionFailure

theorem empty_migration : emptyMigration := by
  intro env pool
  simp [migration_inputs.validate_migration_request, Vec.is_empty, massert]

/-- A nonempty migration requires affirmative approval for the supplied pool. -/
def unapprovedPool : Prop :=
  ∀ env pool collateral supply debt,
    (collateral ≠ [] ∨ supply ≠ [] ∨ debt ≠ []) →
    migration_inputs.storage.is_blend_pool_approved env pool = ok false →
    migration_inputs.validate_migration_request env pool collateral supply debt =
      fail .assertionFailure

theorem unapproved_pool : unapprovedPool := by
  intro env pool collateral supply debt nonempty unapproved
  cases collateral <;> cases supply <;> cases debt <;>
    simp_all [migration_inputs.validate_migration_request, Vec.is_empty, massert]

/-- The first reached row whose token was already recorded rejects before
updating the seen-token map or attempting any account work. -/
def duplicateBlendDebt : Prop :=
  ∀ seen asset amount rest,
    Map.contains_key seen asset = ok true →
    migration_inputs.require_unique_debt_assets_loop.body ((asset, amount) :: rest) seen =
      fail .assertionFailure

theorem duplicate_blend_debt : duplicateBlendDebt := by
  intro seen asset amount rest duplicate
  simp [migration_inputs.require_unique_debt_assets_loop.body,
    VecIter.Insts.CoreIterTraitsIteratorIterator.next, Address.Insts.CoreCloneClone.clone,
    duplicate, massert]

end SourceBranches.WaveControllerMigrationInputs
