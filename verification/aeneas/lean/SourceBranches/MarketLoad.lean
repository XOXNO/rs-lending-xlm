import PoolAeneas.Proofs.Legs2

/-!
The common market loader stops at the first failing read or time
conversion. The storage adapter supplies the modeled read results.
-/

open Aeneas Aeneas.Std Result
open pool_aeneas

namespace SourceBranches.MarketLoad

def paramsFailure : Prop :=
  ∀ env key error, storage.read_params env key = fail error →
    market_cache.Cache.load env key = fail error

theorem params_failure : paramsFailure := by
  intro env key error missing
  simp [market_cache.Cache.load, missing]

def stateFailure : Prop :=
  ∀ env key params error, storage.read_params env key = ok params →
    storage.read_state env key = fail error → market_cache.Cache.load env key = fail error

theorem state_failure : stateFailure := by
  intro env key params error loaded missing
  simp [market_cache.Cache.load, loaded, missing]

theorem timestamp_conversion_overflow {env : aeneas_pool_shim.Env}
    (overflow : 2^64 ≤ env.timestampSeconds.val * 1000) :
    time.now_ms env = fail .integerOverflow := by
  change 18446744073709551616 ≤ env.timestampSeconds.val * 1000 at overflow
  change UScalar.mul env.timestampSeconds (1000#u64) = fail .integerOverflow
  simp [UScalar.mul, UScalar.tryMk, UScalar.tryMkOpt, not_lt_of_ge overflow, Result.ofOption]

def timestampOverflow : Prop :=
  ∀ env key rawParams rawState state params,
    storage.read_params env key = ok rawParams → storage.read_state env key = ok rawState →
    types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from rawState = ok state →
    types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from rawParams = ok params →
    2^64 ≤ env.timestampSeconds.val * 1000 →
    market_cache.Cache.load env key = fail .integerOverflow

theorem timestamp_overflow : timestampOverflow := by
  intro env key rawParams rawState state params loadedParams loadedState decodedState decodedParams overflow
  simp [market_cache.Cache.load, loadedParams, loadedState, storage.renew_market,
    decodedState, decodedParams, timestamp_conversion_overflow overflow]

end SourceBranches.MarketLoad
