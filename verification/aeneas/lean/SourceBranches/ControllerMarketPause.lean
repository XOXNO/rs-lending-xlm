import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerMarketPause

/-- The actual Stellar-expanded update entry propagates a pause rejection
before authorization, context creation or the Pool call. -/
def updateIndexesPaused : Prop :=
  ∀ env caller (assets : List types.HubAssetKey) error,
    pausable.when_not_paused env = fail error →
    market_entry.update_indexes env caller assets = fail error

theorem update_indexes_paused : updateIndexesPaused := by
  intro env caller assets error paused
  simp [market_entry.update_indexes, paused]

/-- The actual Stellar-expanded claim entry propagates a pause rejection
before authorization or processing any revenue market. -/
def claimRevenuePaused : Prop :=
  ∀ env caller (assets : List types.HubAssetKey) error,
    pausable.when_not_paused env = fail error →
    market_entry.claim_revenue env caller assets = fail error

theorem claim_revenue_paused : claimRevenuePaused := by
  intro env caller assets error paused
  simp [market_entry.claim_revenue, paused]

end SourceBranches.ControllerMarketPause
