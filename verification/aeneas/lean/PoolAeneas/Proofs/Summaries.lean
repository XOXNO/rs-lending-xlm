import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

def IndexInRange (m : types.pool.MarketIndexRaw) : Prop :=
  10^24 ≤ m.supply_index.val ∧ m.supply_index.val ≤ 10^36 ∧
  10^27 ≤ m.borrow_index.val ∧ m.borrow_index.val ≤ 10^36

theorem indexOf_inRange {c : market_cache.Cache} (h : PoolInv c) : IndexInRange (indexOf c) :=
  ⟨h.si_lo, h.si_hi, h.bi_lo, h.bi_hi⟩

theorem supply_summary_holds (env : Env) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val)
      * 10^27) c.supply_index.val q ∧ q < 2^127)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (h : ops.supply.apply env entry = ok r) :
    (0 < entry.action.amount.val →
      entry.action.position.scaled_amount.val < r.1.position.scaled_amount.val) ∧
    (¬ 0 < entry.action.amount.val →
      r.1.position.scaled_amount.val = entry.action.position.scaled_amount.val) ∧
    r.1.actual_amount = entry.action.amount ∧
    IndexInRange r.1.market_index ∧ r.1.asset_decimals.val ≤ 18 := by
  obtain ⟨hamt, _, m, c', _, _, hmp, hmz, hp, ha, hi, hd, _⟩ :=
    supply_apply_spec env entry c hsync hinv hdec hA hfit r h
  exact ⟨fun h => by have := hmp h; omega, fun h => by have := hmz (by omega); omega, ha,
    by rw [hi]; exact indexOf_inRange hinv, by rw [hd]; exact hdec⟩

theorem borrow_summary_holds (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    0 < entry.action.amount.val ∧
    entry.action.position.scaled_amount.val < r.mutation.position.scaled_amount.val ∧
    r.mutation.actual_amount = entry.action.amount ∧
    IndexInRange r.mutation.market_index ∧ r.mutation.asset_decimals.val ≤ 18 := by
  obtain ⟨hamt, _, _, _, m, _, hm0, hp, ha, hi, hd, _⟩ :=
    borrow_accounting_spec env entry c hsync hinv hdec hA r h
  exact ⟨hamt, by omega, ha, by rw [hi]; exact indexOf_inRange hinv, by rw [hd]; exact hdec⟩

theorem withdraw_summary_partial (env : Env) (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsHalfUp (entry.action.position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127)
    (r : ops.withdraw.WithdrawOutcome) (h : ops.withdraw.accounting env isl entry = ok r) :
    0 ≤ r.mutation.position.scaled_amount.val ∧
    (0 < entry.action.amount.val → 0 < entry.action.position.scaled_amount.val →
      r.mutation.position.scaled_amount.val < entry.action.position.scaled_amount.val) ∧
    (entry.action.position.scaled_amount.val ≤ 0 →
      r.mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val) ∧
    0 ≤ r.mutation.actual_amount.val ∧ r.mutation.actual_amount.val ≤ entry.action.amount.val ∧
    IndexInRange r.mutation.market_index ∧ r.mutation.asset_decimals.val ≤ 18 := by
  obtain ⟨_, hpos, _, hg0, hga, hn0, _, _, _, hlt, hp0, _, _, _, _, hi, hd, _⟩ :=
    withdraw_accounting_spec env isl entry c hsync hinv hdec hfit r h
  exact ⟨hn0, hlt, fun hp => by have := hp0 (by omega); omega, hg0, hga,
    by rw [hi]; exact indexOf_inRange hinv, by rw [hd]; exact hdec⟩

theorem withdraw_zero_amount_closes_dust (env : Env) (isl : Bool)
    (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsHalfUp (entry.action.position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127)
    (r : ops.withdraw.WithdrawOutcome) (h : ops.withdraw.accounting env isl entry = ok r)
    (h0 : entry.action.amount.val = 0) (rr : Int)
    (hrr : IsHalfUp (entry.action.position.scaled_amount.val * c.supply_index.val) (10^27) rr)
    (hH : IsHalfUp rr (10^(27 - c.params.asset_decimals.val)) 0) :
    r.mutation.position.scaled_amount.val = 0 ∧ r.mutation.actual_amount.val = 0 := by
  obtain ⟨_, _, _, hg0, hga, _, _, hall, _⟩ :=
    withdraw_accounting_spec env isl entry c hsync hinv hdec hfit r h
  obtain ⟨F, hF⟩ := exists_isFloor (entry.action.position.scaled_amount.val * c.supply_index.val)
    (10^27 * 10^(27 - c.params.asset_decimals.val)) (by positivity)
  obtain ⟨_, hfull, _, _⟩ := hall rr 0 F hrr hH hF
  exact ⟨(hfull (by omega)).1, by omega⟩

theorem withdraw_dust_instance :
    IsHalfUp (1 * 10^27) (10^27) 1 ∧ IsHalfUp 1 (10^(27 - 0)) 0 := by
  unfold IsHalfUp; norm_num

theorem repay_summary_holds (env : Env) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsCeil (action.position.scaled_amount.val * c.borrow_index.val) (10^27) q ∧
      q < 2^127)
    (r : ops.repay.RepayOutcome) (h : ops.repay.accounting env action = ok r) :
    (0 < action.amount.val ∧ 0 < action.position.scaled_amount.val →
      0 ≤ r.mutation.position.scaled_amount.val ∧
      r.mutation.position.scaled_amount.val < action.position.scaled_amount.val) ∧
    (¬ (0 < action.amount.val ∧ 0 < action.position.scaled_amount.val) →
      r.mutation.position.scaled_amount = action.position.scaled_amount) ∧
    0 ≤ r.mutation.actual_amount.val ∧ r.mutation.actual_amount.val ≤ action.amount.val ∧
    IndexInRange r.mutation.market_index ∧ r.mutation.asset_decimals.val ≤ 18 := by
  obtain ⟨_, _, hn0, hnle, _, hp0, _, _, hlt, hnop, hi, hd, _⟩ :=
    repay_accounting_spec env action c hsync hinv hdec hfit r h
  exact ⟨fun ⟨ha, hp⟩ => ⟨hp0, hlt ha hp⟩, hnop, hn0, hnle,
    by rw [hi]; exact indexOf_inRange hinv, by rw [hd]; exact hdec⟩

theorem net_settle_summary_holds (env : Env) (entry : types.pool.PoolNetSettleEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfitS : ∃ q : Int, IsFloor (entry.supply_position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127)
    (hfitD : ∃ q : Int, IsCeil (entry.debt_position.scaled_amount.val * c.borrow_index.val)
      (10^27) q ∧ q < 2^127)
    (r : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot)
    (h : ops.net_settle.apply env entry = ok r) :
    0 ≤ r.1.settled_amount.val ∧ r.1.settled_amount.val ≤ entry.amount.val ∧
    0 ≤ r.1.supply_position.scaled_amount.val ∧
    r.1.supply_position.scaled_amount.val ≤ entry.supply_position.scaled_amount.val ∧
    0 ≤ r.1.debt_position.scaled_amount.val ∧
    r.1.debt_position.scaled_amount.val ≤ entry.debt_position.scaled_amount.val ∧
    (0 < r.1.settled_amount.val →
      r.1.supply_position.scaled_amount.val < entry.supply_position.scaled_amount.val ∧
      r.1.debt_position.scaled_amount.val < entry.debt_position.scaled_amount.val) ∧
    (¬ 0 < r.1.settled_amount.val →
      r.1.supply_position.scaled_amount.val = entry.supply_position.scaled_amount.val ∧
      r.1.debt_position.scaled_amount.val = entry.debt_position.scaled_amount.val) ∧
    IndexInRange r.1.market_index := by
  obtain ⟨_, _, _, hg0, hgle, hs0, hsle, hd0, hdle, hpos, hzero, _, hi, _⟩ :=
    net_settle_apply_spec env entry c hsync hinv hdec hfitS hfitD r h
  exact ⟨hg0, hgle, hs0, hsle, hd0, hdle, hpos, fun hn => hzero (by omega),
    by rw [hi]; exact indexOf_inRange hinv⟩

theorem recapitalize_summary_holds (env : Env) (k : types.pool.HubAssetKey) (amount : Std.I128)
    (c : market_cache.Cache) (hsync : ops.synced_market env k = ok c) (hinv : PoolInv c)
    (r : ops.recapitalize.RecapitalizationOutcome)
    (h : ops.recapitalize.accounting env k amount = ok r) :
    0 ≤ r.mutation.actual_amount.val ∧ r.mutation.actual_amount.val ≤ amount.val := by
  obtain ⟨_, _, h0, hle, _⟩ := recapitalize_accounting_spec env k amount c hsync hinv r h
  exact ⟨h0, hle⟩

theorem create_strategy_summary_holds (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hinv : PoolInv c) (hpar : ParamsOk c)
    (hA : action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (r : ops.strategy.StrategyOutcome) (h : ops.strategy.accounting env action charge = ok r) :
    action.position.scaled_amount.val ≤ r.mutation.position.scaled_amount.val ∧
    0 ≤ action.amount.val ∧
    ∃ f : Int, 0 ≤ f ∧ f ≤ action.amount.val ∧ (charge = false → f = 0) ∧
      r.mutation.actual_amount = action.amount ∧
      r.mutation.amount_received.val = action.amount.val - f ∧
      IndexInRange r.mutation.market_index ∧ r.mutation.asset_decimals.val ≤ 18 := by
  obtain ⟨hamt, _, _, hf0, hfle, hfz, m, _, hm0, hp, ha, hrec, hi, hd, _⟩ :=
    strategy_accounting_spec env action charge c hsync hinv hpar hA r h
  exact ⟨by omega, by omega, r.fee.val, hf0, hfle, hfz, ha, hrec,
    by rw [hi]; exact indexOf_inRange hinv, by rw [hd]; exact hpar.1⟩

theorem claim_revenue_summary_holds (env : Env) (k : types.pool.HubAssetKey)
    (c : market_cache.Cache) (hsync : ops.synced_market env k = ok c) (hinv : PoolInv c)
    (hdec : c.params.asset_decimals.val ≤ 27)
    (hfit : c.revenue.val * c.supply_index.val < 2^127 * 10^27)
    (r : ops.revenue.RevenueOutcome) (h : ops.revenue.accounting env k = ok r) :
    0 ≤ r.mutation.actual_amount.val ∧ r.mutation.actual_amount.val ≤ c.cash.val := by
  obtain ⟨_, _, _, _, h0, hle, _⟩ := revenue_accounting_spec env k c hsync hinv hdec hfit r h
  exact ⟨h0, hle⟩

end PoolAeneas.Proofs
