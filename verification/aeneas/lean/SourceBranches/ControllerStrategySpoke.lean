import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerStrategySpoke

#guard read_discriminant errors.SpokeError.SpokeMismatch = 310#u32

/-- On the existing-account branches used by migration and leverage, a
foreign spoke rejects after the required account load and entitlement and
before the Multiply branch can inspect its mode. -/
def existingAccountWrongSpoke : Prop :=
  ∀ env caller id spoke mode guard cache account,
    (guard = .Migrate ∨ guard = .Multiply) →
    id ≠ 0#u64 →
    storage.get_account env id = ok account →
    account_store.require_owner_or_delegate env id caller account.owner = ok () →
    account.spoke_id ≠ spoke →
    account_store.require_spoke_match env account spoke = fail .assertionFailure ∧
    account_store.load_or_create_account env caller id spoke mode guard cache = fail .assertionFailure

theorem existing_account_wrong_spoke : existingAccountWrongSpoke := by
  intro env caller id spoke mode guard cache account guarded existing loaded entitled mismatch
  have wrong : account_store.require_spoke_match env account spoke = fail .assertionFailure := by
    simp [account_store.require_spoke_match, Ne.symm mismatch, massert]
  refine ⟨wrong, ?_⟩
  rcases guarded with rfl | rfl <;>
    simp [account_store.load_or_create_account, existing, loaded, entitled, wrong]

end SourceBranches.ControllerStrategySpoke
