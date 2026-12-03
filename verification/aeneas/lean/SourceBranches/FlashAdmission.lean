import SourceBranches.MarketLoad

open Aeneas Aeneas.Std Result
open pool_aeneas

namespace SourceBranches.FlashAdmission

def nonpositivePrincipal : Prop :=
  ∀ env market (amount : I128), amount.val ≤ 0 →
    ops.flash.prepare env market amount = fail .assertionFailure

theorem nonpositive_principal : nonpositivePrincipal := by
  intro env market amount denied
  simp [ops.flash.prepare, validation.require_positive_amount, massert, not_lt_of_ge denied]

def marketFlashDisabled : Prop :=
  ∀ env market (amount : I128) (cache : market_cache.Cache),
    0 < amount.val → ops.renewed_market env market = ok cache → cache.params.is_flashloanable = false →
    ops.flash.prepare env market amount = fail .assertionFailure

theorem market_flash_disabled : marketFlashDisabled := by
  intro env market amount cache positive loaded disabled
  simp [ops.flash.prepare, validation.require_positive_amount, massert, positive, loaded,
    market_cache.Cache.impl.params, disabled]

def insufficientReserves : Prop :=
  ∀ env market (amount : I128) (cache : market_cache.Cache),
    0 < amount.val → ops.renewed_market env market = ok cache → cache.params.is_flashloanable = true →
    cache.cash.val < amount.val → ops.flash.prepare env market amount = fail .assertionFailure

theorem insufficient_reserves : insufficientReserves := by
  intro env market amount cache positive loaded enabled short
  simp [ops.flash.prepare, validation.require_positive_amount, massert, positive, loaded,
    market_cache.Cache.impl.params, enabled, market_cache.cash.Cache.require_reserves, not_le_of_gt short]

private theorem prepare_propagates_market_load_failure
    {env market amount error} (positive : 0 < (amount : I128).val)
    (renewed : ttl.renew_instance env = ok ()) (failed : market_cache.Cache.load env market = fail error) :
    ops.flash.prepare env market amount = fail error := by
  simp [ops.flash.prepare, validation.require_positive_amount, massert, positive, ops.renewed_market,
    renewed, ops.synced_market, failed]

def paramsMissing : Prop :=
  ∀ env market (amount : I128) error, 0 < amount.val → ttl.renew_instance env = ok () →
    storage.read_params env market = fail error → ops.flash.prepare env market amount = fail error

theorem params_missing : paramsMissing := by
  intro env market amount error positive renewed failed
  exact prepare_propagates_market_load_failure positive renewed (MarketLoad.params_failure env market error failed)

def stateMissing : Prop :=
  ∀ env market (amount : I128) params error, 0 < amount.val → ttl.renew_instance env = ok () →
    storage.read_params env market = ok params → storage.read_state env market = fail error →
    ops.flash.prepare env market amount = fail error

theorem state_missing : stateMissing := by
  intro env market amount params error positive renewed loaded failed
  exact prepare_propagates_market_load_failure positive renewed
    (MarketLoad.state_failure env market params error loaded failed)

def ledgerTimeOverflow : Prop :=
  ∀ env market (amount : I128) rawParams rawState state params,
    0 < amount.val → ttl.renew_instance env = ok () →
    storage.read_params env market = ok rawParams → storage.read_state env market = ok rawState →
    types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from rawState = ok state →
    types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from rawParams = ok params →
    2^64 ≤ env.timestampSeconds.val * 1000 → ops.flash.prepare env market amount = fail .integerOverflow

theorem ledger_time_overflow : ledgerTimeOverflow := by
  intro env market amount rawParams rawState state params positive renewed paramsRead stateRead decodedState decodedParams overflow
  exact prepare_propagates_market_load_failure positive renewed
    (MarketLoad.timestamp_overflow env market rawParams rawState state params
      paramsRead stateRead decodedState decodedParams overflow)

end SourceBranches.FlashAdmission
