import ControllerAeneas.Proofs.EntryGates
import ControllerAeneas.Proofs.SupplyIsolation

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs.SupplyIsolation

namespace SourceBranches.ControllerSupplyIsolation

/-- After slot-limit admission, the first reached market below the
minimum decimals rejects the generated deposit before funding. -/
def lowDecimalCollateral : Prop :=
  ∀ env caller account cache (rows : List Payment) earlier market later reached sync after,
    let held := ControllerAeneas.Proofs.PositionLimits.heldKeys account .Deposit
    let fresh := freshMarkets held rows
    risk.validation.validate_bulk_position_limits env account .Deposit rows = ok () →
    (rows.map Prod.fst).Nodup →
    (fresh ≠ [] → held.length + fresh.length < 2 ^ 32) →
    isolationPlan held fresh = earlier ++ market :: later →
    earlier.foldlM checkMarket cache = ok reached →
    context.Context.cached_pool_sync_data reached market = ok (sync, after) →
    sync.params.asset_decimals < constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS →
    risk.validation.require_whole_unit_isolation env cache account rows = fail .assertionFailure ∧
      positions.supply_deposit.process_deposit env caller account rows cache = fail .assertionFailure

theorem low_decimal_collateral : lowDecimalCollateral := by
  intro env caller account cache rows earlier market later reached sync after
  dsimp only
  intro limit unique fits plan passed read low
  have rejected := isolation_rejects_low_decimal (env := env) unique fits plan passed read low
  have gates : positions.validate_position_entry_gates env account rows cache .Deposit = fail .assertionFailure := by
    simp [ControllerAeneas.Proofs.EntryGates.supply_entry_gates_exact, limit, rejected]
  exact ⟨rejected, by simp [positions.supply_deposit.process_deposit, gates]⟩

end SourceBranches.ControllerSupplyIsolation
