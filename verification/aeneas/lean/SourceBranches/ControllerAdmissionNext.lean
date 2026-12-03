import ControllerAeneas.Proofs.EntryGates

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs.EntryGates

namespace SourceBranches.ControllerAdmissionNext

/-- Observation of an actual listing after the hub and current-spoke reads. -/
structure ListedMarket (spoke : U32) (key : types.HubAssetKey)
    (listing : types.SpokeAssetConfig) : Prop where
  active : activeHub key.hub_id = true
  currentSpoke : ∃ config, spokeConfigOf spoke = some config ∧ config.is_deprecated = false
  read : fullSpokeAssetConfig spoke key = some listing

private theorem market_rejects_flags {env cache spoke row listing}
    (market : ListedMarket spoke (row : Payment).1 listing)
    (denied : positions.enforce_spoke_asset_flags env cache spoke row.1 .BlockOnEntry =
      fail .assertionFailure) (side : types.AccountPositionType) :
    checkMarket env spoke side cache row = fail .assertionFailure := by
  obtain ⟨config, configRead, current⟩ := market.currentSpoke
  have active := market.active
  have read := market.read
  cases side <;>
    simp [checkMarket, positions.require_can_supply, positions.require_can_borrow,
      positions.require_listed_unhalted_config, context.Context.require_hub_active,
      context.Context.require_listed_active_config, context.Context.active_spoke,
      context.Context.spoke_config, context.Context.require_spoke_asset, spokeAssetConfig,
      active, configRead, current, read, massert, denied]

private theorem supply_rejects_flags {env caller account initial isolated reached
    earlier row suffix listing}
    (limits : risk.validation.validate_bulk_position_limits env account .Deposit
      (earlier ++ row :: suffix) = ok ())
    (isolation : risk.validation.require_whole_unit_isolation env initial account
      (earlier ++ row :: suffix) = ok isolated)
    (previous : earlier.foldlM (checkMarket env account.spoke_id .Deposit) isolated = ok reached)
    (market : ListedMarket account.spoke_id row.1 listing)
    (denied : positions.enforce_spoke_asset_flags env reached account.spoke_id row.1 .BlockOnEntry =
      fail .assertionFailure) :
    positions.supply_deposit.process_deposit env caller account (earlier ++ row :: suffix) initial =
      fail .assertionFailure :=
  deposit_rejects_reached_listing limits isolation previous (market_rejects_flags market denied .Deposit)

private theorem borrow_rejects_flags {env account initial reached earlier row suffix listing}
    (limits : risk.validation.validate_bulk_position_limits env account .Borrow
      (earlier ++ row :: suffix) = ok ())
    (previous : earlier.foldlM (checkMarket env account.spoke_id .Borrow) initial = ok reached)
    (market : ListedMarket account.spoke_id row.1 listing)
    (denied : positions.enforce_spoke_asset_flags env reached account.spoke_id row.1 .BlockOnEntry =
      fail .assertionFailure) :
    positions.validate_position_entry_gates env account (earlier ++ row :: suffix) initial .Borrow =
      fail .assertionFailure := by
  simp [positions.validate_position_entry_gates,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
    listing_loop_exact, List.foldlM_append, limits, previous, market_rejects_flags market denied .Borrow]

private theorem paused_is_first {env cache spoke key listing}
    (read : fullSpokeAssetConfig spoke key = some listing) (paused : listing.paused = true) :
    massert (¬ listing.paused) = fail .assertionFailure ∧
    positions.enforce_spoke_asset_flags env cache spoke key .BlockOnEntry = fail .assertionFailure := by
  rw [ControllerAeneas.Proofs.SpokeFlags.entry_assertions env cache spoke key listing read]
  simp [paused, massert]

private theorem frozen_is_second {env cache spoke key listing}
    (read : fullSpokeAssetConfig spoke key = some listing)
    (unpaused : listing.paused = false) (frozen : listing.frozen = true) :
    massert (¬ listing.paused) = ok () ∧ massert (¬ listing.frozen) = fail .assertionFailure ∧
    positions.enforce_spoke_asset_flags env cache spoke key .BlockOnEntry = fail .assertionFailure := by
  rw [ControllerAeneas.Proofs.SpokeFlags.entry_assertions env cache spoke key listing read]
  simp [unpaused, frozen, massert]

/-- Supply selects the pause assertion before testing freeze. -/
def supplyEntryAssetPaused : Prop :=
  ∀ env caller account initial isolated reached (earlier : List Payment) (row : Payment) suffix listing,
    risk.validation.validate_bulk_position_limits env account .Deposit (earlier ++ row :: suffix) = ok () →
    risk.validation.require_whole_unit_isolation env initial account (earlier ++ row :: suffix) = ok isolated →
    earlier.foldlM (checkMarket env account.spoke_id .Deposit) isolated = ok reached →
    ListedMarket account.spoke_id row.1 listing → listing.paused = true →
    massert (¬ listing.paused) = fail .assertionFailure ∧
    positions.supply_deposit.process_deposit env caller account (earlier ++ row :: suffix) initial =
      fail .assertionFailure

theorem supply_entry_asset_paused : supplyEntryAssetPaused := by
  intro env caller account initial isolated reached earlier row suffix listing limits isolation
    previous market paused
  obtain ⟨first, denied⟩ := paused_is_first (env := env) (cache := reached) market.read paused
  exact ⟨first, supply_rejects_flags limits isolation previous market denied⟩

/-- An unpaused frozen listing reaches the second assertion before funding. -/
def supplyEntryAssetFrozen : Prop :=
  ∀ env caller account initial isolated reached (earlier : List Payment) (row : Payment) suffix listing,
    risk.validation.validate_bulk_position_limits env account .Deposit (earlier ++ row :: suffix) = ok () →
    risk.validation.require_whole_unit_isolation env initial account (earlier ++ row :: suffix) = ok isolated →
    earlier.foldlM (checkMarket env account.spoke_id .Deposit) isolated = ok reached →
    ListedMarket account.spoke_id row.1 listing → listing.paused = false → listing.frozen = true →
    massert (¬ listing.paused) = ok () ∧ massert (¬ listing.frozen) = fail .assertionFailure ∧
    positions.supply_deposit.process_deposit env caller account (earlier ++ row :: suffix) initial =
      fail .assertionFailure

theorem supply_entry_asset_frozen : supplyEntryAssetFrozen := by
  intro env caller account initial isolated reached earlier row suffix listing limits isolation
    previous market unpaused frozen
  obtain ⟨first, second, denied⟩ :=
    frozen_is_second (env := env) (cache := reached) market.read unpaused frozen
  exact ⟨first, second, supply_rejects_flags limits isolation previous market denied⟩

/-- Borrow selects the pause assertion before testing freeze. -/
def borrowEntryAssetPaused : Prop :=
  ∀ env account initial reached (earlier : List Payment) (row : Payment) suffix listing,
    risk.validation.validate_bulk_position_limits env account .Borrow (earlier ++ row :: suffix) = ok () →
    earlier.foldlM (checkMarket env account.spoke_id .Borrow) initial = ok reached →
    ListedMarket account.spoke_id row.1 listing → listing.paused = true →
    massert (¬ listing.paused) = fail .assertionFailure ∧
    positions.validate_position_entry_gates env account (earlier ++ row :: suffix) initial .Borrow =
      fail .assertionFailure

theorem borrow_entry_asset_paused : borrowEntryAssetPaused := by
  intro env account initial reached earlier row suffix listing limits previous market paused
  obtain ⟨first, denied⟩ := paused_is_first (env := env) (cache := reached) market.read paused
  exact ⟨first, borrow_rejects_flags limits previous market denied⟩

/-- An unpaused frozen listing reaches the second assertion before settlement. -/
def borrowEntryAssetFrozen : Prop :=
  ∀ env account initial reached (earlier : List Payment) (row : Payment) suffix listing,
    risk.validation.validate_bulk_position_limits env account .Borrow (earlier ++ row :: suffix) = ok () →
    earlier.foldlM (checkMarket env account.spoke_id .Borrow) initial = ok reached →
    ListedMarket account.spoke_id row.1 listing → listing.paused = false → listing.frozen = true →
    massert (¬ listing.paused) = ok () ∧ massert (¬ listing.frozen) = fail .assertionFailure ∧
    positions.validate_position_entry_gates env account (earlier ++ row :: suffix) initial .Borrow =
      fail .assertionFailure

theorem borrow_entry_asset_frozen : borrowEntryAssetFrozen := by
  intro env account initial reached earlier row suffix listing limits previous market unpaused frozen
  obtain ⟨first, second, denied⟩ :=
    frozen_is_second (env := env) (cache := reached) market.read unpaused frozen
  exact ⟨first, second, borrow_rejects_flags limits previous market denied⟩

/-- The exit guard stops a reached Repay or Withdraw leg before the
continuation can perform its position lookup or financial effects. -/
def exitAssetPaused : Prop :=
  ∀ env cache spoke key listing (continueWith : context.Context → Result Unit),
    fullSpokeAssetConfig spoke key = some listing → listing.paused = true →
    (do
      let afterFlags ← positions.enforce_spoke_asset_flags env cache spoke key .AllowOnExit
      continueWith afterFlags) = fail .assertionFailure

theorem exit_asset_paused : exitAssetPaused := by
  intro env cache spoke key listing continueWith read paused
  simp [positions.enforce_spoke_asset_flags, context.Context.cached_spoke_asset,
    read, paused, massert]

end SourceBranches.ControllerAdmissionNext
