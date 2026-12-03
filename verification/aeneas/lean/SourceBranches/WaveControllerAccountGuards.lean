import ControllerAeneas.Proofs.AccountLoad

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.AccountLoad

namespace SourceBranches.WaveControllerAccountGuards

#guard read_discriminant errors.GenericError.AccountNotFound = 24#u32
#guard read_discriminant errors.GenericError.NotAuthorized = 44#u32

/-- Only a non-owner requires the manager read. Only an active manager
reaches the delegate list, which is keyed by the current owner. -/
theorem entitlement_lookup_order (env : aeneas_soroban_shim.Env) (id : U64)
    (caller owner : aeneas_soroban_shim.Address) :
    account_store.is_owner_or_delegate env id caller owner =
      if caller = owner then ok true else (do
        let config ← storage.get_position_manager env caller
        if config.any (·.is_active) then
          let delegates ← storage.get_delegates env id owner
          aeneas_soroban_shim.Vec.contains delegates caller
        else ok false) := by
  by_cases owns : caller = owner
  · simp [account_store.is_owner_or_delegate,
      aeneas_soroban_shim.Address.Insts.CoreCmpPartialEqAddress.eq, owns]
  · simp [account_store.is_owner_or_delegate,
      aeneas_soroban_shim.Address.Insts.CoreCmpPartialEqAddress.eq, owns]
    congr 1
    funext config
    cases config <;> simp [core.option.Option.is_some_and,
      account_store.is_owner_or_delegate.closure.Insts.CoreOpsFunctionFnOnceTuplePositionManagerConfigBool.call_once]

/-- Distinguishes a missing or inactive manager from an active manager
who is absent from the current owner's delegate list. -/
def denied (env : aeneas_soroban_shim.Env) (id : U64)
    (caller owner : aeneas_soroban_shim.Address) : Prop :=
  caller ≠ owner ∧
    ∃ config, storage.get_position_manager env caller = ok config ∧
      (config.any (·.is_active) = false ∨
        (config.any (·.is_active) = true ∧
          ∃ delegates : List aeneas_soroban_shim.Address,
            storage.get_delegates env id owner = ok delegates ∧ caller ∉ delegates))

theorem reject_unentitled {env id caller owner}
    (reject : denied env id caller owner) :
    account_store.require_owner_or_delegate env id caller owner = fail .assertionFailure := by
  obtain ⟨different, config, manager, inactive | ⟨_, delegates, loaded, missing⟩⟩ := reject
  · simp [account_store.require_owner_or_delegate, entitlement_lookup_order,
      different, manager, inactive, massert]
  · simp [account_store.require_owner_or_delegate, entitlement_lookup_order,
      different, manager, loaded, aeneas_soroban_shim.Vec.contains, missing, massert]

/-- The non-paused Borrow path stops at the account lookup after successful
caller authorization and before entitlement, recipient or payment checks. -/
def borrowAccountMissing : Prop :=
  ∀ env caller id borrows recipient,
    pausable.when_not_paused env = ok () →
    risk.validation.entry_auth.require_authorized_caller env caller = ok () →
    (storage.try_get_account_meta env id = ok none ∨
      ∃ metadata, storage.try_get_account_meta env id = ok (some metadata) ∧
        storage.try_account_owner env id = ok none) →
    paused_entry.borrow env caller id borrows recipient = fail .panic

theorem borrow_account_missing : borrowAccountMissing := by
  intro env caller id borrows recipient unpaused authorized missing
  simp [paused_entry.borrow, paused_entry.operations.positions.process_borrow, unpaused,
    authorized, mandatory_account_absent missing]

/-- A loaded Borrow account with an unentitled caller fails at its account
gate before any payment validation or Pool call. -/
def borrowAccountEntitlement : Prop :=
  ∀ env caller id borrows recipient account,
    pausable.when_not_paused env = ok () →
    risk.validation.entry_auth.require_authorized_caller env caller = ok () →
    storage.get_account env id = ok account →
    denied env id caller account.owner →
    paused_entry.borrow env caller id borrows recipient = fail .assertionFailure

theorem borrow_account_entitlement : borrowAccountEntitlement := by
  intro env caller id borrows recipient account unpaused authorized loaded rejected
  simp [paused_entry.borrow, paused_entry.operations.positions.process_borrow,
    unpaused, authorized, loaded, reject_unentitled rejected]

/-- Withdraw shares the same entitlement decision and stops prior to the
recipient and the settlement when that decision rejects. -/
def withdrawAccountEntitlement : Prop :=
  ∀ env caller id withdrawals recipient account,
    risk.validation.entry_auth.require_authorized_caller env caller = ok () →
    storage.get_account env id = ok account →
    denied env id caller account.owner →
    positions.withdraw_entry.process_withdraw env caller id withdrawals recipient =
      fail .assertionFailure

theorem withdraw_account_entitlement : withdrawAccountEntitlement := by
  intro env caller id withdrawals recipient account authorized loaded rejected
  simp [positions.withdraw_entry.process_withdraw, authorized, loaded, reject_unentitled rejected]

end SourceBranches.WaveControllerAccountGuards
