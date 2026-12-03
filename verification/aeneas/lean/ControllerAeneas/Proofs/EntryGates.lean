import ControllerAeneas.Proofs.SpokeFlags

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.EntryGates

abbrev Payment := types.HubAssetKey × I128

def checkMarket (env : aeneas_soroban_shim.Env) (spoke : U32)
    (side : types.AccountPositionType) (cache : context.Context) (row : Payment) :
    Result context.Context :=
  match side with
  | .Deposit => positions.require_can_supply env cache spoke row.1
  | .Borrow => positions.require_can_borrow env cache spoke row.1

private theorem listing_loop_step (env account cache rows side) :
    positions.validate_position_entry_gates_loop rows env account cache side = (do
      let step ← positions.validate_position_entry_gates_loop.body env account rows cache side
      match step with
      | .done result => ok result
      | .cont (rest, next, nextSide) =>
        positions.validate_position_entry_gates_loop rest env account next nextSide) := by
  conv => lhs; unfold positions.validate_position_entry_gates_loop; rw [loop]
  congr 1
  funext step
  cases step with
  | done result => rfl
  | cont args => rcases args with ⟨_, _, _⟩; rfl

/-- Market checks consume the normalized payment list in order and pass the
reached context to the next market. A rejected step stops the batch. -/
theorem listing_loop_exact (env account rows side cache) :
    positions.validate_position_entry_gates_loop rows env account cache side =
      rows.foldlM (checkMarket env account.spoke_id side) cache := by
  induction rows generalizing cache with
  | nil =>
    rw [listing_loop_step]
    simp [positions.validate_position_entry_gates_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
    rfl
  | cons row rest ih =>
    rcases row with ⟨key, amount⟩
    rw [listing_loop_step]
    cases side <;> simp [positions.validate_position_entry_gates_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      List.foldlM_cons, checkMarket, Std.bind_assoc, ih] <;> rfl

/-- Supply checks the slot limit, then whole-unit isolation, then each
market before the deposit routine reaches its funding logic. -/
theorem supply_entry_gates_exact (env account rows cache) :
    positions.validate_position_entry_gates env account rows cache .Deposit = (do
      risk.validation.validate_bulk_position_limits env account .Deposit rows
      let isolated ← risk.validation.require_whole_unit_isolation env cache account rows
      rows.foldlM (checkMarket env account.spoke_id .Deposit) isolated) := by
  simp [positions.validate_position_entry_gates,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
    listing_loop_exact]

/-- The extracted per-market Supply path, with the read and flag checks
preserved in source order. The listing permission is checked last. -/
theorem supply_listing_checks_exact (env cache spoke) (market : types.HubAssetKey) :
    positions.require_can_supply env cache spoke market = (do
      let withHub ← context.Context.require_hub_active cache market.hub_id
      let (config, withSpoke) ← context.Context.spoke_config withHub spoke
      massert (¬ config.is_deprecated)
      let (listing, withListing) ← context.Context.require_spoke_asset withSpoke spoke market
      let withFlags ← positions.enforce_spoke_asset_flags env withListing spoke market .BlockOnEntry
      massert listing.is_collateralizable
      ok withFlags) := by
  unfold positions.require_can_supply positions.require_listed_unhalted_config
    context.Context.require_listed_active_config context.Context.active_spoke
  simp only [Std.bind_assoc]
  congr 1
  funext withHub
  congr 1
  funext spokeRead
  rcases spokeRead with ⟨config, withSpoke⟩
  cases deprecated : config.is_deprecated <;> simp [deprecated, massert]
  congr 1
  funext assetRead
  rcases assetRead with ⟨listing, withListing⟩
  simp [Std.bind_assoc]

/-- Once the active hub and spoke and the listing have been read, the
source checks the entry halt status before collateral permission. -/
theorem supply_listing_from_observations
    {env cache spoke market config listing}
    (hub : activeHub market.hub_id = true)
    (spokeRead : spokeConfigOf spoke = some config)
    (current : config.is_deprecated = false)
    (assetRead : spokeAssetConfig spoke market = some listing) :
    positions.require_can_supply env cache spoke market =
      if spokeFlagsAllow spoke market .BlockOnEntry then
        if listing.is_collateralizable then ok cache else fail .assertionFailure
      else fail .assertionFailure := by
  rw [supply_listing_checks_exact]
  cases permitted : spokeFlagsAllow spoke market .BlockOnEntry <;>
    cases collateral : listing.is_collateralizable <;>
    simp [context.Context.require_hub_active, hub, context.Context.spoke_config, spokeRead, current,
      context.Context.require_spoke_asset, assetRead, ControllerAeneas.Proofs.SpokeFlags.enforce_spoke_flags_exact,
      permitted, collateral, massert]

/-- A deprecated spoke stops the generated market check before the listing
read. The hub check must have been passed to reach this decision. -/
theorem deprecated_spoke_rejects
    {env cache spoke market config}
    (hub : activeHub market.hub_id = true)
    (spokeRead : spokeConfigOf spoke = some config)
    (deprecated : config.is_deprecated = true) :
    positions.require_can_supply env cache spoke market = fail .assertionFailure := by
  rw [supply_listing_checks_exact]
  simp [context.Context.require_hub_active, hub, context.Context.spoke_config, spokeRead, deprecated, massert]

/-- The first failed listing rejects the extracted deposit before token
funding. The prefix contains exactly the preceding successful market checks. -/
theorem deposit_rejects_reached_listing
    {env caller account cache beforeRows row tail isolated reached error}
    (limits : risk.validation.validate_bulk_position_limits env account .Deposit (beforeRows ++ row :: tail) = ok ())
    (isolation : risk.validation.require_whole_unit_isolation env cache account (beforeRows ++ row :: tail) = ok isolated)
    (prefixPassed : beforeRows.foldlM (checkMarket env account.spoke_id .Deposit) isolated = ok reached)
    (rejected : positions.require_can_supply env reached account.spoke_id row.1 = fail error) :
    positions.supply_deposit.process_deposit env caller account (beforeRows ++ row :: tail) cache = fail error := by
  have gates : positions.validate_position_entry_gates env account (beforeRows ++ row :: tail) cache .Deposit =
      fail error := by
    rw [supply_entry_gates_exact]
    simp [limits, isolation, List.foldlM_append, prefixPassed, checkMarket, rejected]
  simp [positions.supply_deposit.process_deposit, gates]

end ControllerAeneas.Proofs.EntryGates
