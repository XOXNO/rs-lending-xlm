import SourceBranches.WaveControllerAccountGuards

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerRoutedAccounts

#guard read_discriminant errors.GenericError.AccountNotFound = 24#u32

/-- After an endpoint reaches the mandatory account lookup, missing metadata
or missing current NFT ownership rejects before any portfolio reads. -/
def mandatoryAccountMissing : Prop :=
  ∀ env id,
    (storage.try_get_account_meta env id = ok none ∨
      ∃ metadata, storage.try_get_account_meta env id = ok (some metadata) ∧
        storage.try_account_owner env id = ok none) →
    storage.get_account env id = fail .panic

theorem mandatory_account_missing : mandatoryAccountMissing := by
  intro env id missing
  exact ControllerAeneas.Proofs.AccountLoad.mandatory_account_absent missing

/-- Migration and Multiply attempt to load an existing nonzero ID before
entitlement, spoke and mode checks. The account error propagates unchanged. -/
def applyExistingAccountMissing : Prop :=
  ∀ env caller id spoke mode guard cache,
    (guard = .Migrate ∨ guard = .Multiply) →
    id ≠ 0#u64 →
    (storage.try_get_account_meta env id = ok none ∨
      ∃ metadata, storage.try_get_account_meta env id = ok (some metadata) ∧
        storage.try_account_owner env id = ok none) →
    account_store.load_or_create_account env caller id spoke mode guard cache = fail .panic

theorem apply_existing_account_missing : applyExistingAccountMissing := by
  intro env caller id spoke mode guard cache _existingGuard nonzero missing
  simp [account_store.load_or_create_account, nonzero, mandatory_account_missing env id missing]

open SourceBranches.WaveControllerAccountGuards (denied reject_unentitled)

#guard read_discriminant errors.GenericError.NotAuthorized = 44#u32

/-- After an endpoint reaches the entitlement check using its loaded NFT
owner, a caller with neither ownership nor an active current-owner grant
fails before the subsequent strategy effects. -/
def accountEntitlement : Prop :=
  ∀ env caller id account,
    storage.get_account env id = ok account →
    denied env id caller account.owner →
    account_store.require_owner_or_delegate env id caller account.owner = fail .assertionFailure

theorem account_entitlement : accountEntitlement := by
  intro env caller id account _loaded rejected
  exact reject_unentitled rejected

/-- An existing nonzero Migrate or Multiply account must pass entitlement
before matching its spoke or mode. -/
def existingAccountEntitlement : Prop :=
  ∀ env caller id spoke mode guard cache account,
    (guard = .Migrate ∨ guard = .Multiply) →
    id ≠ 0#u64 →
    storage.get_account env id = ok account →
    denied env id caller account.owner →
    account_store.load_or_create_account env caller id spoke mode guard cache = fail .assertionFailure

theorem existing_account_entitlement : existingAccountEntitlement := by
  intro env caller id spoke mode guard cache account guarded existing loaded rejected
  rcases guarded with rfl | rfl <;>
    simp [account_store.load_or_create_account, existing, loaded, reject_unentitled rejected]

end SourceBranches.WaveControllerRoutedAccounts
