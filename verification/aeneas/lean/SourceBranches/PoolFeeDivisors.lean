import PoolAeneas.Proofs.StrategyOrigination
import SourceBranches.PoolFlashFollowup

open Aeneas Aeneas.Std Result
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolFeeDivisors

/-- Interest synchronization succeeds on a loaded market in the accrued
domain. A loan prepared from that market passes the BPS fee divisor and the
supply-index share divisor checks. The fee conversion scales up, and the
ceiling valuations use the positive RAY constant. -/
def loanDivisors : Prop :=
  ∀ env key initial amount,
    PoolFlashFollowup.LoadedMarket env key initial →
    (∃ synced, ops.synced_market env key = ok synced ∧ PoolInv synced) ∧
    ∀ market, ops.flash.prepare env key amount = ok market →
      math.fp_core.require_nonzero_divisor env constants.shared.BPS = ok () ∧
      math.fp_core.require_nonzero_divisor market.env market.supply_index = ok () ∧
      market.params.asset_decimals.val < constants.shared.RAY_DECIMALS.val ∧
      0 < constants.shared.RAY.val ∧
      ∀ fee : math.fp.Ray, 0 ≤ fee.val →
        ∃ booked, interest.add_protocol_revenue market fee = ok booked

private theorem nonzero_divisor_guard (env : Env) (denominator : I128)
    (positive : 0 < denominator.val) :
    math.fp_core.require_nonzero_divisor env denominator = ok () := by
  have nonzero : denominator ≠ 0#i128 := by
    intro zero
    rw [zero] at positive
    norm_num at positive
  simp [math.fp_core.require_nonzero_divisor, massert, nonzero]

theorem loan_divisors : loanDivisors := by
  intro env key initial amount loaded
  obtain ⟨synced, synchronization, invariant, _, params, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env key initial loaded.read loaded.invariant loaded.model)
  refine ⟨⟨synced, synchronization, invariant⟩, ?_⟩
  intro market prepared
  simp only [ops.flash.prepare, ops.renewed_market, renew_instance_eq, bind_ok,
    synchronization, market_cache.Cache.impl.params] at prepared
  obtain ⟨⟨⟩, _, prepared⟩ := bind_eq_ok prepared
  obtain ⟨⟨⟩, _, prepared⟩ := bind_eq_ok prepared
  obtain ⟨⟨⟩, _, prepared⟩ := bind_eq_ok prepared
  cases ok.injEq.mp prepared
  refine ⟨nonzero_divisor_guard env _ (by rw [bps_const_val]; decide),
    nonzero_divisor_guard synced.env _ invariant.si_pos, ?_,
    by rw [ray_val]; norm_num, ?_⟩
  · rw [params, ray_decimals_val]
    exact loaded.params.1.trans_lt (by decide)
  · intro fee nonnegative
    obtain ⟨booked, ran, _⟩ :=
      spec_imp_eq_ok (add_protocol_revenue_spec synced fee invariant.shares invariant.si_pos nonnegative)
    exact ⟨booked, ran⟩

/-- On the validated market domain, strategy renewal succeeds. The reached
debt mint divides by a positive borrow index. Fee computation and valuation
use positive fixed divisors, and the reserve's decimal floor is total. The
debt mint preserves the supply index used for subsequent fee-share booking. -/
def strategyDivisors : Prop :=
  ∀ env (action : types.pool.PoolAction) initial,
    market_cache.Cache.load env action.hub_asset = ok initial →
    PoolInv initial →
    PoolAeneas.RatesProofs.ValidRateModel initial.params →
    ParamsOk initial →
    ∃ market, ops.renewed_market env action.hub_asset = ok market ∧
      math.fp_core.require_nonzero_divisor env constants.shared.BPS = ok () ∧
      0 < constants.shared.RAY.val ∧
      math.fp_core.require_nonzero_divisor market.env market.borrow_index = ok () ∧
      market.params.asset_decimals.val < constants.shared.RAY_DECIMALS.val ∧
      (∀ value, ∃ inAsset,
        math.fp.Ray.to_asset_floor value market.env market.params.asset_decimals = ok inAsset) ∧
      ∀ debtMarket position,
        ops.borrow.mint_debt env market action.position.scaled_amount action.amount =
          ok (debtMarket, position) →
        debtMarket.params.asset_decimals = market.params.asset_decimals ∧
        math.fp_core.require_nonzero_divisor debtMarket.env debtMarket.supply_index = ok () ∧
        ∀ fee : math.fp.Ray, 0 ≤ fee.val →
          ∃ booked, interest.add_protocol_revenue debtMarket fee = ok booked

theorem strategy_divisors : strategyDivisors := by
  intro env action initial loaded invariant model params
  obtain ⟨market, synced, valid, _, sameParams, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env action.hub_asset initial loaded invariant model)
  have decimals : market.params.asset_decimals.val ≤ 18 := by rw [sameParams]; exact params.1
  refine ⟨market, by simp [ops.renewed_market, renew_instance_eq, synced],
    nonzero_divisor_guard env _ (by rw [bps_const_val]; decide),
    by rw [ray_val]; norm_num, nonzero_divisor_guard market.env _ valid.bi_pos,
    by rw [ray_decimals_val]; omega, ?_, ?_⟩
  · intro value
    obtain ⟨result, ran, _⟩ := spec_imp_eq_ok
      (ray_to_asset_floor_spec market.env value market.params.asset_decimals (by omega))
    exact ⟨result, ran⟩
  · intro debtMarket position minted
    have fits := mint_debt_success_amount_fits env market action.position.scaled_amount
      action.amount (by omega) debtMarket position minted
    obtain ⟨_, _, _, _, _, _, _, _, shares, _, frame, _⟩ :=
      mint_debt_ok env market action.position.scaled_amount action.amount
        valid decimals fits debtMarket position minted
    have index : 0 < debtMarket.supply_index.val := by rw [frame]; exact valid.si_pos
    refine ⟨by rw [frame], nonzero_divisor_guard debtMarket.env _ index, ?_⟩
    intro fee nonnegative
    obtain ⟨booked, ran, _⟩ :=
      spec_imp_eq_ok (add_protocol_revenue_spec debtMarket fee shares index nonnegative)
    exact ⟨booked, ran⟩

end SourceBranches.PoolFeeDivisors
