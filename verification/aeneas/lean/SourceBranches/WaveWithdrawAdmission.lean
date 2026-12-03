import ControllerAeneas.Proofs.AccountLoad

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveWithdrawAdmission

/-- After caller authorization, a missing account or unresolved owner at
the mandatory load rejects Withdraw before entitlement or settlement. -/
def accountMissing : Prop :=
  ∀ env caller id (withdrawals : List (types.HubAssetKey × I128)) recipient,
    risk.validation.entry_auth.require_authorized_caller env caller = ok () →
    (storage.try_get_account_meta env id = ok none ∨
      ∃ metadata, storage.try_get_account_meta env id = ok (some metadata) ∧
        storage.try_account_owner env id = ok none) →
    storage.get_account env id = fail .panic ∧
      positions.withdraw_entry.process_withdraw env caller id withdrawals recipient = fail .panic

theorem account_missing : accountMissing := by
  intro env caller id withdrawals recipient authorized absent
  have missing := ControllerAeneas.Proofs.AccountLoad.mandatory_account_absent absent
  exact ⟨missing, by simp [positions.withdraw_entry.process_withdraw, authorized, missing]⟩

end SourceBranches.WaveWithdrawAdmission
