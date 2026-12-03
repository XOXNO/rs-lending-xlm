import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.SpokeFlags

/-- The generated flag check projects to a Boolean admission result. The
assertions in the generated body retain the source order. -/
theorem enforce_spoke_flags_exact (env cache spoke key policy) :
    positions.enforce_spoke_asset_flags env cache spoke key policy =
      if spokeFlagsAllow spoke key policy then ok cache else fail .assertionFailure := by
  cases listing : fullSpokeAssetConfig spoke key with
  | none =>
    simp [positions.enforce_spoke_asset_flags, context.Context.cached_spoke_asset,
      spokeFlagsAllow, listing]
  | some config =>
    cases policy with
    | BlockOnEntry =>
      cases paused : config.paused <;> cases frozen : config.frozen <;>
        simp [positions.enforce_spoke_asset_flags, context.Context.cached_spoke_asset,
          spokeFlagsAllow, listing, paused, frozen, massert]
    | AllowOnExit =>
      cases paused : config.paused <;>
        simp [positions.enforce_spoke_asset_flags, context.Context.cached_spoke_asset,
          spokeFlagsAllow, listing, paused, massert]
    | SeizureLeg =>
      cases halted : config.no_seize <;>
        simp [positions.enforce_spoke_asset_flags, context.Context.cached_spoke_asset,
          spokeFlagsAllow, listing, halted, massert]

/-- At a successfully read listing, entry asserts unpaused before unfrozen. -/
theorem entry_assertions (env cache spoke key config)
    (listing : fullSpokeAssetConfig spoke key = some config) :
    positions.enforce_spoke_asset_flags env cache spoke key .BlockOnEntry = (do
      massert (¬ config.paused)
      massert (¬ config.frozen)
      ok cache) := by
  simp [positions.enforce_spoke_asset_flags, context.Context.cached_spoke_asset, listing]

end ControllerAeneas.Proofs.SpokeFlags
