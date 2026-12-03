import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result pool_aeneas PoolAeneas.Proofs
open FixedPoint.Spec

namespace SourceBranches.NetSettlement

def negativeAmount : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry), entry.amount.val < 0 →
    ops.net_settle.apply env entry = fail .assertionFailure

theorem negative_amount : negativeAmount := by
  intro env entry negative
  simp [ops.net_settle.apply, validation.require_nonneg_amount, IScalar.le_equiv, negative.not_ge, massert]

def negativeSupply : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry),
    0 ≤ entry.amount.val → entry.supply_position.scaled_amount.val < 0 →
    ops.net_settle.apply env entry = fail .assertionFailure

theorem negative_supply : negativeSupply := by
  intro env entry amount negative
  simp [ops.net_settle.apply, validation.require_nonneg_amount, IScalar.le_equiv,
    amount, negative.not_ge, massert]

def negativeDebt : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry),
    0 ≤ entry.amount.val → 0 ≤ entry.supply_position.scaled_amount.val →
    entry.debt_position.scaled_amount.val < 0 →
    ops.net_settle.apply env entry = fail .assertionFailure

theorem negative_debt : negativeDebt := by
  intro env entry amount supply negative
  simp [ops.net_settle.apply, validation.require_nonneg_amount, IScalar.le_equiv,
    amount, supply, negative.not_ge, massert]

def burnRoundsToZero : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry) cache burntSupply burntDebt (gross : I128),
    0 ≤ entry.amount.val → 0 ≤ entry.supply_position.scaled_amount.val →
    0 ≤ entry.debt_position.scaled_amount.val →
    ops.synced_market env entry.hub_asset = ok cache →
    market_cache.scale.Cache.resolve_net_settle cache entry.amount
      entry.supply_position.scaled_amount entry.debt_position.scaled_amount =
        ok (burntSupply, burntDebt, gross) →
    0 < gross.val → (burntSupply.val = 0 ∨ burntDebt.val = 0) →
    ops.net_settle.apply env entry = fail .assertionFailure

theorem burn_rounds_to_zero : burnRoundsToZero := by
  intro env entry cache burntSupply burntDebt gross amount supply debt synced resolved positive zeroBurn
  have nonzero : gross ≠ 0#i128 := fun same => by simp [same] at positive
  have failBurn : ¬ (0 < burntSupply.val ∧ 0 < burntDebt.val) := by
    rcases zeroBurn with zeroSupply | zeroDebt <;> simp [*]
  simp [ops.net_settle.apply, validation.require_nonneg_amount, IScalar.le_equiv,
    amount, supply, debt, synced, ray_from_same, resolved, nonzero,
    math.fp.Ray.raw, IScalar.lt_equiv, massert]
  split <;> rename_i sign
  · have notDebt : ¬ 0 < burntDebt.val := fun debtPos => failBurn ⟨sign, debtPos⟩
    simp [notDebt]
  · simp

def debtWithoutSupply : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry) cache burntSupply burntDebt (gross : I128)
    afterSupply afterDebt,
    0 ≤ entry.amount.val → 0 ≤ entry.supply_position.scaled_amount.val →
    0 ≤ entry.debt_position.scaled_amount.val →
    ops.synced_market env entry.hub_asset = ok cache →
    market_cache.scale.Cache.resolve_net_settle cache entry.amount
      entry.supply_position.scaled_amount entry.debt_position.scaled_amount =
        ok (burntSupply, burntDebt, gross) →
    (gross = 0#i128 ∨ (0 < burntSupply.val ∧ 0 < burntDebt.val)) →
    market_cache.shares.Cache.burn_supply cache burntSupply = ok afterSupply →
    market_cache.shares.Cache.burn_debt afterSupply burntDebt = ok afterDebt →
    afterDebt.supplied.val = 0 → afterDebt.borrowed.val ≠ 0 →
    ops.net_settle.apply env entry = fail .assertionFailure

theorem debt_without_supply : debtWithoutSupply := by
  intro env entry cache burntSupply burntDebt gross afterSupply afterDebt
    amount supply debt synced resolved enough supplyBurn debtBurn noSupply hasDebt
  have insolvent : guards.require_supply_for_debt env afterDebt = fail .assertionFailure := by
    simp [guards.require_supply_for_debt, market_cache.Cache.impl.supplied,
      market_cache.Cache.impl.borrowed, ray_eq_eq, ray_ne_eq, zero_val, noSupply, hasDebt, massert]
  rcases enough with zero | ⟨positiveSupply, positiveDebt⟩
  · simp [ops.net_settle.apply, validation.require_nonneg_amount, IScalar.le_equiv, amount,
      supply, debt, synced, ray_from_same, resolved, zero, supplyBurn, debtBurn, insolvent, massert]
  · simp [ops.net_settle.apply, validation.require_nonneg_amount, IScalar.le_equiv, amount,
      supply, debt, synced, ray_from_same, resolved, math.fp.Ray.raw, IScalar.lt_equiv,
      positiveSupply, positiveDebt, supplyBurn, debtBurn, insolvent, massert]

def noOverlap : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry) (cache : market_cache.Cache) result claim due,
    ops.synced_market env entry.hub_asset = ok cache → PoolInv cache →
    cache.params.asset_decimals.val ≤ 18 → ops.net_settle.apply env entry = ok result →
    IsFloor (entry.supply_position.scaled_amount.val * cache.supply_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) claim →
    IsCeil (entry.debt_position.scaled_amount.val * cache.borrow_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) due →
    min (min entry.amount.val claim) due ≤ 0 →
    result.1.settled_amount.val = 0 ∧
    result.1.supply_position.scaled_amount.val = entry.supply_position.scaled_amount.val ∧
    result.1.debt_position.scaled_amount.val = entry.debt_position.scaled_amount.val ∧
    result.2 = snapOf cache

theorem no_overlap : noOverlap := by
  intro env entry cache result claim due synced invariant decimals returned floor ceil overlap
  obtain ⟨_, _, _, _, _, _, _, _, _, _, unchanged, settled, _, next, snapshot, _, _, shares, debt, frame⟩ :=
    net_settle_apply_spec env entry cache synced invariant decimals result returned
  have zero := (settled claim due floor ceil).2.2.2.2.2
  rw [max_eq_left overlap] at zero
  obtain ⟨supplySame, debtSame⟩ := unchanged zero
  have supplyEq : next.supplied = cache.supplied := by
    apply ray_val_inj.mpr
    omega
  have debtEq : next.borrowed = cache.borrowed := by
    apply ray_val_inj.mpr
    omega
  exact ⟨zero, supplySame, debtSame, by rw [snapshot, frame, supplyEq, debtEq]⟩

end SourceBranches.NetSettlement
