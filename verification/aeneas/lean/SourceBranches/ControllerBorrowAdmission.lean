import ControllerAeneas.Proofs.SpokeFlags
import ControllerAeneas.Proofs.EntryGates
import ControllerAeneas.Proofs.SpokeUsage

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs.EntryGates

namespace SourceBranches.ControllerBorrowAdmission

/-- Every market before this row passed the generated Borrow entry loop
and produced the context in which this row is checked. -/
structure ReachedBorrowMarket (env : aeneas_soroban_shim.Env) (account : types.Account)
    (start reached : context.Context) (earlier : List Payment) (row : Payment)
    (rest : List Payment) : Prop where
  limits : risk.validation.validate_bulk_position_limits env account .Borrow
    (earlier ++ row :: rest) = ok ()
  previous : earlier.foldlM (checkMarket env account.spoke_id .Borrow) start = ok reached

private theorem reject_reached_market {env account start reached earlier row rest error}
    (reachedRow : ReachedBorrowMarket env account start reached earlier row rest)
    (rejected : positions.require_can_borrow env reached account.spoke_id row.1 = fail error) :
    positions.validate_position_entry_gates env account (earlier ++ row :: rest) start .Borrow =
      fail error := by
  simp [positions.validate_position_entry_gates,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
    listing_loop_exact, List.foldlM_append, reachedRow.limits, reachedRow.previous,
    checkMarket, rejected]

/-- A reached market with an inactive hub fails before the spoke or listing
read. -/
def inactiveEntryHub : Prop :=
  ∀ env account start reached earlier (row : Payment) rest,
    ReachedBorrowMarket env account start reached earlier row rest →
    activeHub row.1.hub_id = false →
    positions.validate_position_entry_gates env account (earlier ++ row :: rest) start .Borrow =
      fail .assertionFailure

theorem inactive_entry_hub : inactiveEntryHub := by
  intro env account start reached earlier row rest reachedRow inactive
  apply reject_reached_market reachedRow
  simp [positions.require_can_borrow, positions.require_listed_unhalted_config,
    context.Context.require_hub_active, inactive]

/-- A reached read of a deprecated spoke rejects before reading its
listing, once the hub check has passed. -/
def spokeDeprecated : Prop :=
  ∀ env account start reached earlier (row : Payment) rest config,
    ReachedBorrowMarket env account start reached earlier row rest →
    activeHub row.1.hub_id = true →
    spokeConfigOf account.spoke_id = some config → config.is_deprecated = true →
    positions.validate_position_entry_gates env account (earlier ++ row :: rest) start .Borrow =
      fail .assertionFailure

theorem spoke_deprecated : spokeDeprecated := by
  intro env account start reached earlier row rest config reachedRow hub spokeRead deprecated
  apply reject_reached_market reachedRow
  simp [positions.require_can_borrow, positions.require_listed_unhalted_config,
    context.Context.require_hub_active, context.Context.require_listed_active_config,
    context.Context.active_spoke, context.Context.spoke_config, hub, spokeRead, deprecated, massert]

/-- A reached missing listing rejects after active hub and spoke
checks, before testing entry flags or permission. -/
def spokeAssetMissing : Prop :=
  ∀ env account start reached earlier (row : Payment) rest config,
    ReachedBorrowMarket env account start reached earlier row rest →
    activeHub row.1.hub_id = true →
    spokeConfigOf account.spoke_id = some config → config.is_deprecated = false →
    spokeAssetConfig account.spoke_id row.1 = none →
    positions.validate_position_entry_gates env account (earlier ++ row :: rest) start .Borrow =
      fail .panic

theorem spoke_asset_missing : spokeAssetMissing := by
  intro env account start reached earlier row rest config reachedRow hub spokeRead current missing
  apply reject_reached_market reachedRow
  simp [positions.require_can_borrow, positions.require_listed_unhalted_config,
    context.Context.require_hub_active, context.Context.require_listed_active_config,
    context.Context.active_spoke, context.Context.spoke_config, hub, spokeRead, current,
    context.Context.require_spoke_asset, missing, massert]

/-- The extracted position entry loop reaches borrow permission only
after the active hub and spoke checks and an allowed entry halt status. -/
def assetCannotBorrow : Prop :=
  ∀ env account start reached earlier (row : Payment) rest config listing,
    ReachedBorrowMarket env account start reached earlier row rest →
    activeHub row.1.hub_id = true →
    spokeConfigOf account.spoke_id = some config → config.is_deprecated = false →
    spokeAssetConfig account.spoke_id row.1 = some listing →
    spokeFlagsAllow account.spoke_id row.1 .BlockOnEntry = true → listing.is_borrowable = false →
    positions.validate_position_entry_gates env account (earlier ++ row :: rest) start .Borrow =
      fail .assertionFailure

theorem asset_cannot_borrow : assetCannotBorrow := by
  intro env account start reached earlier row rest config listing reachedRow hub spokeRead current
    assetRead flags blocked
  apply reject_reached_market reachedRow
  simp [positions.require_can_borrow, positions.require_listed_unhalted_config,
    context.Context.require_hub_active, context.Context.require_listed_active_config,
    context.Context.active_spoke, context.Context.spoke_config, hub, spokeRead, current,
    context.Context.require_spoke_asset, assetRead, ControllerAeneas.Proofs.SpokeFlags.enforce_spoke_flags_exact,
    flags, blocked, massert]

/-- Once cap conversion and the borrowed-side usage addition fit, the
strict converted-cap excess is the reached source rejection. -/
def borrowCap : Prop :=
  ∀ env (usage : types.SpokeUsageRaw) delta cap index (decimals : U32),
    decimals.val < 27 → 0 < (index : math.fp.Ray).val → 0 ≤ (cap : I128).val →
    cap.val * 10^(27 - decimals.val) < 2^127 →
    0 ≤ usage.borrowed_scaled_ray.val → 0 ≤ (delta : math.fp.Ray).val →
    usage.borrowed_scaled_ray.val + delta.val < 2^127 →
    cap.val * 10^(27 - decimals.val) * 10^27 <
      (usage.borrowed_scaled_ray.val + delta.val) * index.val →
    spoke_usage.entry_usage_row env .Borrow usage delta cap index decimals = fail .panic

theorem borrow_cap : borrowCap := by
  intro env usage delta cap index decimals supported positive nonnegative scaledFits
    usageNonnegative deltaNonnegative fits exceeds
  have guard := ControllerAeneas.Proofs.SpokeUsage.enforce_spoke_cap_admitted
    env .Borrow usage delta cap index decimals supported positive nonnegative scaledFits
    usageNonnegative deltaNonnegative
  have rejected : spoke_usage.enforce_spoke_cap env .Borrow usage delta cap index decimals =
      fail .panic := guard.2.mpr (Or.inr ⟨fits, exceeds⟩)
  simp [spoke_usage.entry_usage_row, rejected]

end SourceBranches.ControllerBorrowAdmission
