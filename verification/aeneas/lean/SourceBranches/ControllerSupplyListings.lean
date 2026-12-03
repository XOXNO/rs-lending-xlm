import ControllerAeneas.Proofs.EntryGates

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs.EntryGates

namespace SourceBranches.ControllerSupplyListings

/-- A reached market in an inactive hub stops deposit before the
spoke reads and before any market is funded. -/
def inactiveEntryHub : Prop :=
  ∀ env caller account cache (earlier : List Payment) (row : Payment) rest isolated reached,
    risk.validation.validate_bulk_position_limits env account .Deposit (earlier ++ row :: rest) = ok () →
    risk.validation.require_whole_unit_isolation env cache account (earlier ++ row :: rest) = ok isolated →
    earlier.foldlM (checkMarket env account.spoke_id .Deposit) isolated = ok reached →
    activeHub row.1.hub_id = false →
    positions.supply_deposit.process_deposit env caller account (earlier ++ row :: rest) cache =
      fail .assertionFailure

theorem inactive_entry_hub : inactiveEntryHub := by
  intro env caller account cache earlier row rest isolated reached limits isolation preceding inactive
  apply deposit_rejects_reached_listing limits isolation preceding
  simp [supply_listing_checks_exact, context.Context.require_hub_active, inactive]

/-- On the first market of a nonempty batch, a read of a deprecated
spoke halts deposit before either the listing read or funding. -/
def deprecatedSpoke : Prop :=
  ∀ env caller account cache (row : Payment) rest isolated config,
    risk.validation.validate_bulk_position_limits env account .Deposit (row :: rest) = ok () →
    risk.validation.require_whole_unit_isolation env cache account (row :: rest) = ok isolated →
    activeHub row.1.hub_id = true →
    spokeConfigOf account.spoke_id = some config →
    config.is_deprecated = true →
    positions.supply_deposit.process_deposit env caller account (row :: rest) cache = fail .assertionFailure

theorem deprecated_spoke : deprecatedSpoke := by
  intro env caller account cache row rest isolated config limits isolation hub read deprecated
  exact deposit_rejects_reached_listing (beforeRows := []) limits isolation rfl
    (deprecated_spoke_rejects hub read deprecated)

/-- A reached listing that passes the entry halt checks but disables
collateral is rejected before the next market or token funding. -/
def assetCannotCollateralize : Prop :=
  ∀ env caller account cache (earlier : List Payment) (row : Payment) rest isolated reached config listing,
    risk.validation.validate_bulk_position_limits env account .Deposit (earlier ++ row :: rest) = ok () →
    risk.validation.require_whole_unit_isolation env cache account (earlier ++ row :: rest) = ok isolated →
    earlier.foldlM (checkMarket env account.spoke_id .Deposit) isolated = ok reached →
    activeHub row.1.hub_id = true →
    spokeConfigOf account.spoke_id = some config →
    config.is_deprecated = false →
    spokeAssetConfig account.spoke_id row.1 = some listing →
    spokeFlagsAllow account.spoke_id row.1 .BlockOnEntry = true →
    listing.is_collateralizable = false →
    positions.supply_deposit.process_deposit env caller account (earlier ++ row :: rest) cache =
      fail .assertionFailure

theorem asset_cannot_collateralize : assetCannotCollateralize := by
  intro env caller account cache earlier row rest isolated reached config listing
    limits isolation preceding hub spokeRead current assetRead flags collateral
  apply deposit_rejects_reached_listing limits isolation preceding
  simp [supply_listing_from_observations hub spokeRead current assetRead, flags, collateral]

end SourceBranches.ControllerSupplyListings
