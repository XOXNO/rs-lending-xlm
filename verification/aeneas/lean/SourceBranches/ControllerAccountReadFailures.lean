import ControllerAeneas.Proofs.AccountLoad
import ControllerAeneas.Proofs.SupplyEntry
import SourceBranches.ControllerRepayEntry

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.AccountLoad

namespace SourceBranches.ControllerAccountReadFailures

#guard read_discriminant errors.GenericError.AccountNotFound = 24#u32
#guard read_discriminant errors.GenericError.AccountNotInMarket = 13#u32

/-- An existing Supply reaches the same mandatory-load rejection on
absent metadata or unresolved ownership, before any portfolio reads. -/
def supplyAccountMissing : Prop :=
  ∀ env caller id spoke assets payments cache,
    pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok false →
    payment_legs.aggregate_positive_payments env assets = ok payments →
    context.Context.new env = ok cache →
    id ≠ 0#u64 →
    (storage.try_get_account_meta env id = ok none ∨
      ∃ metadata, storage.try_get_account_meta env id = ok (some metadata) ∧
        storage.try_account_owner env id = ok none) →
    positions.supply_entry.supply env caller id spoke assets = fail .panic

theorem supply_account_missing : supplyAccountMissing := by
  intro env caller id spoke assets payments cache
    unpaused authorized noFlash aggregated ready existing missing
  simp [ControllerAeneas.Proofs.SupplyEntry.supply_executes_in_order,
    unpaused, authorized, noFlash, aggregated, ready, massert,
    ControllerAeneas.Proofs.SupplyEntry.existing_supply_load _ _ _ _ _ existing,
    mandatory_account_absent missing]

/-- Ordinary Repay requires metadata before resolving the NFT owner. -/
def repayMetadataMissing : Prop :=
  ∀ env caller id assets payments,
    risk.validation.entry_auth.require_authorized_caller env caller = ok () →
    payment_legs.aggregate_positive_payments env assets = ok payments →
    storage.try_get_account_meta env id = ok none →
    positions.repay_entry.process_repay env caller id assets = fail .panic

theorem repay_metadata_missing : repayMetadataMissing := by
  intro env caller id assets payments auth aggregated missing
  simp [SourceBranches.ControllerRepayEntry.ordinary_repay_effect_order, auth, aggregated,
    borrow_only_metadata_absent missing]

/-- After valid metadata, an unresolved owner stops ordinary Repay
before any debt read. -/
def repayOwnerCannotResolve : Prop :=
  ∀ env caller id assets payments metadata,
    risk.validation.entry_auth.require_authorized_caller env caller = ok () →
    payment_legs.aggregate_positive_payments env assets = ok payments →
    storage.try_get_account_meta env id = ok (some metadata) →
    storage.try_account_owner env id = ok none →
    positions.repay_entry.process_repay env caller id assets = fail .panic

theorem repay_owner_cannot_resolve : repayOwnerCannotResolve := by
  intro env caller id assets payments metadata auth aggregated read missing
  simp [SourceBranches.ControllerRepayEntry.ordinary_repay_effect_order, auth, aggregated,
    borrow_only_owner_absent read missing]

end SourceBranches.ControllerAccountReadFailures
