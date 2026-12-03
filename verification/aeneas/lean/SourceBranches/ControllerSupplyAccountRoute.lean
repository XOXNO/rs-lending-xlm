import ControllerAeneas.Proofs.SupplyEntry

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerSupplyAccountRoute

#guard read_discriminant errors.SpokeError.SpokeMismatch = 310#u32

/-- Supply propagates the mismatch before the third-party and deposit
operations, after its typed entry prelude and mandatory account read. -/
def existingAccountWrongSpoke : Prop :=
  ∀ env caller id spoke assets payments cache account,
    pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok false →
    payment_legs.aggregate_positive_payments env assets = ok payments →
    context.Context.new env = ok cache →
    id ≠ 0#u64 →
    storage.get_account env id = ok account →
    account.spoke_id ≠ spoke →
    positions.supply_entry.supply env caller id spoke assets = fail .assertionFailure

theorem existing_account_wrong_spoke : existingAccountWrongSpoke := by
  intro env caller id spoke assets payments cache account
    unpaused authorized noFlash aggregated ready existing loaded mismatch
  simp [ControllerAeneas.Proofs.SupplyEntry.supply_executes_in_order,
    unpaused, authorized, noFlash, aggregated, ready, ControllerAeneas.Proofs.SupplyEntry.existing_supply_load _ _ _ _ _ existing,
    loaded, mismatch, massert]

end SourceBranches.ControllerSupplyAccountRoute
