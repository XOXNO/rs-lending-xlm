import PoolAeneas.Proofs.SupplyVertical
import PoolAeneas.Proofs.WithdrawSourceSummary

/-!
Exact accumulation of minting remainders for consecutive Supply summaries.
The next synchronized snapshot is the preceding commit throughout the
sequence. This fixes the market, decimals, and live supply index.
-/

open Aeneas Aeneas.Std pool_aeneas
open FixedPoint.Spec
open FixedPoint.HalfUpSpec

namespace PoolAeneas.Proofs

/-- The numerator corresponding to one token base unit when a share is
valued by multiplying its raw amount by the raw supply index. -/
def tokenBaseUnitNumerator (decimals : Nat) : Int :=
  10^(27 - decimals) * 10^27

abbrev supplyBaseUnitNumerator (cache : market_cache.Cache) : Int :=
  tokenBaseUnitNumerator cache.params.asset_decimals.val

private theorem token_base_unit_numerator_eq {decimals : Nat} (supported : decimals ≤ 18) :
    tokenBaseUnitNumerator decimals = (10 : Int)^(18 - decimals) * 10^36 := by
  unfold tokenBaseUnitNumerator
  rw [show 27 - decimals = (18 - decimals) + 9 by omega, pow_add, mul_assoc]
  norm_num

private theorem supply_index_le_base_unit {cache : market_cache.Cache}
    (invariant : PoolInv cache) (supported : cache.params.asset_decimals.val ≤ 18) :
    cache.supply_index.val ≤ supplyBaseUnitNumerator cache := by
  have scale : supplyBaseUnitNumerator cache = _ := token_base_unit_numerator_eq supported
  rw [scale]
  exact invariant.si_hi.trans (by
    simpa only [one_mul] using mul_le_mul_of_nonneg_right
      (show (1 : Int) ≤ 10^(18 - cache.params.asset_decimals.val) from one_le_pow₀ (by norm_num))
      (by positivity))

/-- The receipt's exact value less the value represented by its minted shares.
The first component is in token base units and the second in raw shares. -/
def supplyMintRemainder (cache : market_cache.Cache) (deposit : Int × Int) : Int :=
  deposit.1 * supplyBaseUnitNumerator cache - deposit.2 * cache.supply_index.val

/-- Consecutive successful extracted Supply summaries for one market.
Each record contains the credited receipt and the minted shares. -/
inductive ConsecutiveSupply : market_cache.Cache → market_cache.Cache → List (Int × Int) → Prop
  | done (cache) : ConsecutiveSupply cache cache []
  | leg {env entry before posted final result minted deposits}
      (accounting : SupplyAccountingSummary env entry before posted result minted)
      (remaining : ConsecutiveSupply posted final deposits) :
      ConsecutiveSupply before final ((entry.action.amount.val, minted) :: deposits)

/-- Cash increases by the exact credited receipts and total supply increases
by the exact minted shares. The difference in value is the sum of the floor
remainders, using only integer numerators. Every other cache field is framed. -/
theorem consecutive_supply_accounting {before final : market_cache.Cache} {deposits : List (Int × Int)}
    (run : ConsecutiveSupply before final deposits) :
    let remainder := (deposits.map (supplyMintRemainder before)).sum
    final = { before with cash := final.cash, supplied := final.supplied } ∧
    final.cash.val - before.cash.val = (deposits.map Prod.fst).sum ∧
    final.supplied.val - before.supplied.val = (deposits.map Prod.snd).sum ∧
    (final.cash.val - before.cash.val) * supplyBaseUnitNumerator before -
      (final.supplied.val - before.supplied.val) * before.supply_index.val = remainder ∧
    0 ≤ remainder ∧ remainder ≤ (deposits.length : Int) * (before.supply_index.val - 1) := by
  induction run with
  | done cache =>
    simp
  | @leg env entry before posted final result minted deposits accounting remaining ih =>
    obtain ⟨tailFrame, tailCash, tailShares, tailRemainder, tailNonnegative, tailBound⟩ := ih
    have sameParams : posted.params = before.params := by rw [accounting.frame]
    have sameIndex : posted.supply_index = before.supply_index := by rw [accounting.frame]
    have sameScale : supplyBaseUnitNumerator posted = supplyBaseUnitNumerator before := by
      simp only [supplyBaseUnitNumerator, sameParams]
    have sameRemainder : supplyMintRemainder posted = supplyMintRemainder before := by
      funext deposit
      simp only [supplyMintRemainder, sameScale, sameIndex]
    simp only [sameScale, sameIndex, sameRemainder] at tailRemainder tailNonnegative tailBound
    have headNonnegative :
        0 ≤ supplyMintRemainder before (entry.action.amount.val, minted) := by
      simpa only [supplyMintRemainder, supplyBaseUnitNumerator, tokenBaseUnitNumerator, mul_assoc] using
        accounting.roundingRemainderNonnegative
    have headBound :
        supplyMintRemainder before (entry.action.amount.val, minted) ≤ before.supply_index.val - 1 := by
      have below : supplyMintRemainder before (entry.action.amount.val, minted) <
          before.supply_index.val := by
        simpa only [supplyMintRemainder, supplyBaseUnitNumerator, tokenBaseUnitNumerator, mul_assoc] using
          accounting.roundingRemainderBelowIndex
      omega
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
    · calc
        final = { posted with cash := final.cash, supplied := final.supplied } := tailFrame
        _ = _ := by rw [accounting.frame]
    · simp only [List.map_cons, List.sum_cons]
      have headCash := accounting.cashExact
      omega
    · simp only [List.map_cons, List.sum_cons]
      have headShares := accounting.suppliedExact
      omega
    · simp only [List.map_cons, List.sum_cons]
      rw [← tailRemainder]
      unfold supplyMintRemainder
      nlinarith only [congrArg (fun value : Int => value * supplyBaseUnitNumerator before)
        accounting.cashExact, congrArg (fun value : Int => value * before.supply_index.val)
        accounting.suppliedExact]
    · simp only [List.map_cons, List.sum_cons]
      exact add_nonneg headNonnegative tailNonnegative
    · simp only [List.map_cons, List.sum_cons, List.length_cons, Nat.cast_succ]
      calc
        _ ≤ (before.supply_index.val - 1) +
            (deposits.length : Int) * (before.supply_index.val - 1) :=
          add_le_add headBound tailBound
        _ = _ := by ring

/-- With the market's production parameter bounds, a nonempty sequence
accumulates strictly less than one token base unit per Supply leg. -/
theorem consecutive_supply_rounding_bound {before final : market_cache.Cache} {deposits : List (Int × Int)}
    (run : ConsecutiveSupply before final deposits)
    (invariant : PoolInv before) (decimals : before.params.asset_decimals.val ≤ 18)
    (nonempty : deposits ≠ []) :
    (deposits.map (supplyMintRemainder before)).sum <
      (deposits.length : Int) * supplyBaseUnitNumerator before := by
  have shareValue := supply_index_le_base_unit invariant decimals
  have countPositive : (0 : Int) < deposits.length := by
    cases deposits with
    | nil => exact (nonempty rfl).elim
    | cons => simp
  obtain ⟨_, _, _, _, _, bound⟩ := consecutive_supply_accounting run
  exact bound.trans_lt (mul_lt_mul_of_pos_left (by omega) countPositive)

/-- A bound for the whole sequence in token base units. With a fixed index,
at most `10^(18 - asset_decimals)` receipts lose less than one base unit
in total, even at the maximum production supply index. -/
theorem consecutive_supply_below_one_base_unit {before final : market_cache.Cache}
    {deposits : List (Int × Int)} (run : ConsecutiveSupply before final deposits)
    (invariant : PoolInv before) (decimals : before.params.asset_decimals.val ≤ 18)
    (count : (deposits.length : Int) ≤ 10^(18 - before.params.asset_decimals.val)) :
    (deposits.map (supplyMintRemainder before)).sum < supplyBaseUnitNumerator before := by
  have scale : supplyBaseUnitNumerator before = _ := token_base_unit_numerator_eq decimals
  by_cases empty : deposits = []
  · rw [empty, scale]
    simp only [List.map_nil, List.sum_nil]
    positivity
  · have countPositive : (0 : Int) < deposits.length := by
      cases deposits with
      | nil => exact (empty rfl).elim
      | cons => simp
    obtain ⟨_, _, _, _, _, bound⟩ := consecutive_supply_accounting run
    rw [scale]
    calc
      _ ≤ (deposits.length : Int) * (before.supply_index.val - 1) := bound
      _ < (deposits.length : Int) * 10^36 :=
        mul_lt_mul_of_pos_left (by have := invariant.si_hi; omega) countPositive
      _ ≤ _ := mul_le_mul_of_nonneg_right count (by positivity)

/-- At the same index, the difference between flooring the aggregate
receipt and summing the individual mints is exactly the number of whole
raw shares represented by the accumulated remainders. This compares
valuations and leaves admission of an aggregate transaction separate. -/
theorem consecutive_supply_aggregate_share_difference {before final : market_cache.Cache}
    {deposits : List (Int × Int)} (run : ConsecutiveSupply before final deposits)
    (indexPositive : 0 < before.supply_index.val) (nonempty : deposits ≠ []) :
    let remainder := (deposits.map (supplyMintRemainder before)).sum
    let difference :=
      ((deposits.map Prod.fst).sum * supplyBaseUnitNumerator before) / before.supply_index.val -
        (deposits.map Prod.snd).sum
    difference = remainder / before.supply_index.val ∧
      0 ≤ difference ∧ difference < (deposits.length : Int) := by
  obtain ⟨_, cash, shares, exactRemainder, nonnegative, bound⟩ :=
    consecutive_supply_accounting run
  dsimp only at exactRemainder nonnegative bound ⊢
  rw [cash, shares] at exactRemainder
  have divided :
      ((deposits.map Prod.fst).sum * supplyBaseUnitNumerator before) / before.supply_index.val -
        (deposits.map Prod.snd).sum =
        (deposits.map (supplyMintRemainder before)).sum / before.supply_index.val := by
    have total := congrArg (· / before.supply_index.val)
      (sub_eq_iff_eq_add.mp exactRemainder)
    rw [Int.add_mul_ediv_right _ _ (ne_of_gt indexPositive)] at total
    omega
  rw [divided]
  have countPositive : (0 : Int) < deposits.length := by
    cases deposits with
    | nil => exact (nonempty rfl).elim
    | cons => simp
  exact ⟨rfl, Int.ediv_nonneg nonnegative indexPositive.le, Int.ediv_lt_of_lt_mul indexPositive
    (bound.trans_lt (mul_lt_mul_of_pos_left (by omega) countPositive))⟩

/-- Value left unrepresented by a mint, computed from the credited receipt,
the net position increase, and the index used by this particular mint. -/
def supplyMutationRemainder (entry : types.pool.PoolSupplyEntry)
    (mutation : types.pool.PoolPositionMutation) : Int :=
  mutation.actual_amount.val * tokenBaseUnitNumerator mutation.asset_decimals.val -
    (mutation.position.scaled_amount.val - entry.action.position.scaled_amount.val) *
      mutation.market_index.supply_index.val

/-- Sum realized remainders for one market, valuing each mint at its own
index. The sum is bounded by the indices actually used, and remains below
one token base unit within the receipt count allowed by the index ceiling. -/
theorem supply_rounding_across_indices (market : types.pool.HubAssetKey) (decimals : Nat)
    (supported : decimals ≤ 18)
    (legs : List (types.pool.PoolSupplyEntry ×
      (types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)))
    (accounted : ∀ leg ∈ legs,
      leg.1.action.hub_asset = market ∧ leg.2.1.asset_decimals.val = decimals ∧
      ∃ env before after minted, SupplyAccountingSummary env leg.1 before after leg.2 minted) :
    let remainder := (legs.map fun leg => supplyMutationRemainder leg.1 leg.2.1).sum
    let indexBound := (legs.map fun leg => leg.2.1.market_index.supply_index.val - 1).sum
    0 ≤ remainder ∧ remainder ≤ indexBound ∧
      ((legs.length : Int) ≤ 10^(18 - decimals) → remainder < tokenBaseUnitNumerator decimals) := by
  have bounds : 0 ≤ (legs.map fun leg => supplyMutationRemainder leg.1 leg.2.1).sum ∧
      (legs.map fun leg => supplyMutationRemainder leg.1 leg.2.1).sum ≤
        (legs.map fun leg => leg.2.1.market_index.supply_index.val - 1).sum ∧
      (legs.map fun leg => leg.2.1.market_index.supply_index.val - 1).sum ≤
        (legs.length : Int) * (10^36 - 1) := by
    induction legs with
    | nil => simp
    | cons leg tail ih =>
      obtain ⟨_, _, env, before, after, minted, summary⟩ := accounted leg (by simp)
      obtain ⟨tailNonnegative, tailBound, tailMaximum⟩ :=
        ih fun other member => accounted other (List.mem_cons_of_mem _ member)
      have mintExact : leg.2.1.position.scaled_amount.val - leg.1.action.position.scaled_amount.val =
          minted := by have := summary.positionExact; omega
      have remainderExact : supplyMutationRemainder leg.1 leg.2.1 =
          supplyMintRemainder before (leg.1.action.amount.val, minted) := by
        simp [supplyMutationRemainder, supplyMintRemainder, supplyBaseUnitNumerator,
          summary.actualAmountExact, summary.assetDecimalsExact, mintExact, summary.marketIndexExact, indexOf]
      have indexExact : leg.2.1.market_index.supply_index = before.supply_index := by
        rw [summary.marketIndexExact, indexOf]
      have headNonnegative : 0 ≤ supplyMutationRemainder leg.1 leg.2.1 := by
        simpa [remainderExact, supplyMintRemainder, supplyBaseUnitNumerator,
          tokenBaseUnitNumerator, mul_assoc] using summary.roundingRemainderNonnegative
      have headBound : supplyMutationRemainder leg.1 leg.2.1 ≤
          leg.2.1.market_index.supply_index.val - 1 := by
        have below : supplyMutationRemainder leg.1 leg.2.1 < before.supply_index.val := by
          simpa [remainderExact, supplyMintRemainder, supplyBaseUnitNumerator,
            tokenBaseUnitNumerator, mul_assoc] using summary.roundingRemainderBelowIndex
        rw [indexExact]
        omega
      have headMaximum : leg.2.1.market_index.supply_index.val - 1 ≤ 10^36 - 1 := by
        rw [indexExact, ← show after.supply_index = before.supply_index by rw [summary.frame]]
        exact sub_le_sub_right summary.invariantPreserved.si_hi 1
      simp only [List.map_cons, List.sum_cons, List.length_cons, Nat.cast_succ]
      refine ⟨add_nonneg headNonnegative tailNonnegative, add_le_add headBound tailBound, ?_⟩
      rw [add_mul, one_mul, add_comm ((tail.length : Int) * _) _]
      exact add_le_add headMaximum tailMaximum
  refine ⟨bounds.1, bounds.2.1, fun count => ?_⟩
  rw [token_base_unit_numerator_eq supported]
  cases legs with
  | nil => simp
  | cons leg tail =>
    have positive : (0 : Int) < (leg :: tail).length := by simp
    exact (bounds.2.1.trans bounds.2.2).trans_lt
      ((mul_lt_mul_of_pos_left (by norm_num) positive).trans_le
        (mul_le_mul_of_nonneg_right count (by positivity)))

/-- Market creation sets the supply index to RAY. At that index the token
conversion is exact for every Supply leg, and so is the sum of the legs. -/
theorem consecutive_supply_at_initial_index {before final : market_cache.Cache}
    {deposits : List (Int × Int)} (run : ConsecutiveSupply before final deposits)
    (initialIndex : before.supply_index.val = 10^27) :
    (deposits.map (supplyMintRemainder before)).sum = 0 := by
  induction run with
  | done cache => simp
  | @leg env entry before posted final result minted deposits accounting remaining ih =>
    have sameIndex : posted.supply_index = before.supply_index := by rw [accounting.frame]
    have sameParams : posted.params = before.params := by rw [accounting.frame]
    have sameRemainder : supplyMintRemainder posted = supplyMintRemainder before := by
      funext deposit
      simp only [supplyMintRemainder, supplyBaseUnitNumerator, sameIndex, sameParams]
    have tail := ih (by rwa [sameIndex])
    rw [sameRemainder] at tail
    have floorAtInitial := accounting.shareFloor
    rw [initialIndex] at floorAtInitial
    have exactMint := IsFloor.unique (by norm_num) floorAtInitial
      (show IsFloor
          (entry.action.amount.val * 10^(27 - before.params.asset_decimals.val) * 10^27)
          (10^27) (entry.action.amount.val * 10^(27 - before.params.asset_decimals.val)) by
        unfold IsFloor
        rw [ite_eq_left (by norm_num)]
        exact ⟨le_rfl, by linarith⟩)
    simp only [List.map_cons, List.sum_cons, tail, add_zero]
    simp only [supplyMintRemainder, supplyBaseUnitNumerator, tokenBaseUnitNumerator, initialIndex, exactMint]
    ring

/-- At every stage of the witness, the synchronized, borrowed market admits
another one-unit receipt. The source guard accepts the actual floor backing,
and both entry ceilings hold. Cash and shares advance by one for the next
stage, with a mint remainder strictly between one third and one half unit. -/
theorem supply_rounding_witness_stage_admitted (env : Env)
    (entry : types.pool.PoolSupplyEntry) (cache : market_cache.Cache)
    (synced : ops.synced_market env entry.action.hub_asset = Result.ok cache)
    (invariant : PoolInv cache) (stage : Int) (stageBounds : 0 ≤ stage ∧ stage ≤ 2)
    (decimals : cache.params.asset_decimals.val = 18)
    (supplyIndex : cache.supply_index.val = 500000000500000000000000000000000000)
    (borrowIndex : cache.borrow_index.val = 10^36)
    (cash : cache.cash.val = 1 + stage)
    (shares : cache.supplied.val = 2000000000 + stage)
    (borrowed : cache.borrowed.val = 1000000000)
    (receipt : entry.action.amount.val = 1)
    (position : 0 ≤ entry.action.position.scaled_amount.val ∧
      entry.action.position.scaled_amount.val ≤ 2) :
    ∃ result committed, ops.supply.apply env entry = Result.ok result ∧
      SupplyAccountingSummary env entry cache committed result 1 ∧
      committed.cash.val = 1 + (stage + 1) ∧
      committed.supplied.val = 2000000000 + (stage + 1) ∧
      supplyBaseUnitNumerator cache <
        3 * supplyMintRemainder cache (entry.action.amount.val, 1) ∧
      2 * supplyMintRemainder cache (entry.action.amount.val, 1) <
        supplyBaseUnitNumerator cache := by
  obtain ⟨stageNonnegative, stageLimit⟩ := stageBounds
  let debt : Int := 1000000000000000000
  let claim := 1000000001000000000 + stage * 500000000 + stage / 2
  have claimFloor : IsFloor (cache.supplied.val * cache.supply_index.val) (10^27) claim := by
    rw [shares, supplyIndex]
    dsimp only [claim]
    interval_cases stage <;> norm_num [IsFloor]
  have entryFits : EntryFits (cache.supplied.val + 1) cache.supply_index.val ∧
      EntryFits cache.borrowed.val cache.borrow_index.val := by
    rw [shares, supplyIndex, borrowed, borrowIndex]
    refine ⟨⟨?_, ?_⟩, ⟨by norm_num [MaxMarketEntry], debt, ?_, by norm_num [debt, MaxMarketEntry]⟩⟩
    · norm_num [MaxMarketEntry]
      omega
    · refine ⟨1000000001000000000 + (stage + 1) * 500000000 + (stage + 2) / 2, ?_, ?_⟩
      · interval_cases stage <;> norm_num [IsHalfUp]
      · interval_cases stage <;> norm_num [MaxMarketEntry]
    · norm_num [debt, IsHalfUp]
  obtain ⟨result, committed, returned, summary⟩ := supply_accounting_admitted env entry cache
    synced invariant (by omega) (by omega) position.1 claim debt 1
    claimFloor (by norm_num [debt, borrowed, borrowIndex, IsCeil])
    (by dsimp only [claim]; interval_cases stage <;> norm_num) (by norm_num [debt])
    (Or.inr (by rw [decimals, cash]; dsimp only [claim]; interval_cases stage <;> norm_num [debt]))
    (by norm_num [receipt, decimals]) (by norm_num [receipt, decimals, supplyIndex, IsFloor])
    (by norm_num; omega) (by rw [shares]; norm_num; omega) (by rw [cash, receipt]; norm_num; omega)
    entryFits
  refine ⟨result, committed, returned, summary, ?_, ?_, ?_, ?_⟩
  · rw [summary.cashExact, cash, receipt]; omega
  · rw [summary.suppliedExact, shares]; omega
  all_goals norm_num [supplyMintRemainder, supplyBaseUnitNumerator, tokenBaseUnitNumerator,
    decimals, supplyIndex, receipt]

/-- Three one-unit receipts at the witness index mint one share apiece and
accumulate more than one token base unit and less than two. -/
theorem supply_floor_remainders_can_exceed_one_base_unit :
    let unitNumerator := (10 : Int)^(27 - (18 : Nat)) * 10^27
    let index : Int := 500000000500000000000000000000000000
    10^24 ≤ index ∧ index ≤ 10^36 ∧
    IsFloor unitNumerator index 1 ∧
    unitNumerator < 3 * (unitNumerator - index) ∧
    3 * (unitNumerator - index) < 2 * unitNumerator := by
  norm_num [IsFloor]

/-- A successful normal Withdrawal of a fresh Supply position at the same
index pays at most the credited deposit. Requesting at least the deposit
closes the position and burns precisely the shares minted. It returns the
deposit when the mint was exact and one token base unit less otherwise. -/
theorem supply_then_withdraw_fresh_position
    {supplyEnv withdrawEnv : Env} {deposit : types.pool.PoolSupplyEntry}
    {withdrawal : types.pool.PoolWithdrawEntry} {before posted : market_cache.Cache}
    {receipt : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot}
    {minted : Int} {outcome : ops.withdraw.WithdrawOutcome}
    (supplied : SupplyAccountingSummary supplyEnv deposit before posted receipt minted)
    (fresh : deposit.action.position.scaled_amount.val = 0)
    (sameMarket : withdrawal.action.hub_asset = deposit.action.hub_asset)
    (pullBack : withdrawal.action.position = receipt.1.position)
    (decimals : posted.params.asset_decimals.val ≤ 18)
    (synced : ops.synced_market withdrawEnv deposit.action.hub_asset = .ok posted)
    (withdrawn : ops.withdraw.accounting withdrawEnv false withdrawal = .ok outcome) :
    let remainder := supplyMintRemainder before (deposit.action.amount.val, minted)
    outcome.net_transfer.val ≤ deposit.action.amount.val ∧
    (deposit.action.amount.val ≤ withdrawal.action.amount.val →
      outcome.mutation.position.scaled_amount.val = 0 ∧
      outcome.cache.supplied = before.supplied ∧ outcome.cache.revenue = before.revenue ∧
      outcome.net_transfer.val = deposit.action.amount.val - (if remainder = 0 then 0 else 1) ∧
      outcome.cache.cash.val = before.cash.val + (if remainder = 0 then 0 else 1)) := by
  have position : withdrawal.action.position.scaled_amount.val = minted := by
    rw [pullBack, supplied.positionExact, fresh, zero_add]
  have sameIndex : posted.supply_index = before.supply_index := by rw [supplied.frame]
  have sameParams : posted.params = before.params := by rw [supplied.frame]
  have oneBaseUnit := supply_index_le_base_unit supplied.invariantPreserved decimals
  let scale : Int := 10^(27 - posted.params.asset_decimals.val)
  let unit : Int := scale * 10^27
  have scalePositive : 0 < scale := by dsimp [scale]; positivity
  have unitPositive : 0 < unit := by dsimp [unit]; positivity
  have remainderNonneg : 0 ≤ supplyMintRemainder before (deposit.action.amount.val, minted) := by
    simpa only [supplyMintRemainder, supplyBaseUnitNumerator, tokenBaseUnitNumerator, mul_assoc]
      using supplied.roundingRemainderNonnegative
  have remainderBelow : supplyMintRemainder before (deposit.action.amount.val, minted) < unit := by
    calc
      _ < before.supply_index.val := by
        simpa only [supplyMintRemainder, supplyBaseUnitNumerator, tokenBaseUnitNumerator, mul_assoc]
          using supplied.roundingRemainderBelowIndex
      _ ≤ unit := by rw [← sameIndex]; exact oneBaseUnit
  have remainderExact : supplyMintRemainder before (deposit.action.amount.val, minted) =
      deposit.action.amount.val * unit - minted * posted.supply_index.val := by
    rw [sameIndex]
    simp [unit, scale, supplyMintRemainder, supplyBaseUnitNumerator, tokenBaseUnitNumerator, sameParams]
  let amount := deposit.action.amount.val
  let payout := amount - (if supplyMintRemainder before (amount, minted) = 0 then 0 else 1)
  have claim : IsFloor (minted * posted.supply_index.val) unit payout := by
    unfold IsFloor
    rw [ite_eq_left unitPositive]
    by_cases exactMint : supplyMintRemainder before (amount, minted) = 0
    · dsimp [payout]
      rw [ite_eq_left exactMint, sub_zero]
      change supplyMintRemainder before (deposit.action.amount.val, minted) = 0 at exactMint
      rw [remainderExact] at exactMint
      constructor <;> nlinarith
    · dsimp [payout]
      rw [ite_eq_right exactMint]
      change supplyMintRemainder before (deposit.action.amount.val, minted) ≠ 0 at exactMint
      rw [remainderExact] at exactMint remainderNonneg remainderBelow
      have positive := lt_of_le_of_ne remainderNonneg (Ne.symm exactMint)
      constructor <;> nlinarith
  obtain ⟨ray, rayRound⟩ := IsHalfUp.exists (minted * posted.supply_index.val) (10^27) (by norm_num)
  obtain ⟨asset, assetRound⟩ := IsHalfUp.exists ray scale scalePositive
  have rayUpper : ray ≤ amount * scale := IsHalfUp.mono (by norm_num)
    (by rw [remainderExact] at remainderNonneg; dsimp [amount, unit]; nlinarith)
    rayRound (IsHalfUp.mul_self _ _ (by norm_num))
  have assetUpper : asset ≤ amount :=
    IsHalfUp.mono scalePositive rayUpper assetRound (IsHalfUp.mul_self amount scale scalePositive)
  have spec := withdraw_source_spec withdrawEnv false withdrawal posted (sameMarket.symm ▸ synced)
    supplied.invariantPreserved decimals outcome withdrawn
  unfold WithdrawSourceSpec at spec
  obtain ⟨_, _, _, _, _, _, _, branch, _, _, _, paid, _, _, netLe, _, _, _, _, _, fees, cash, _⟩ := spec
  rw [position] at branch
  have floorClaim : IsFloor (minted * posted.supply_index.val)
      (10^27 * 10^(27 - posted.params.asset_decimals.val)) payout := by
    simpa only [unit, scale, mul_comm (10^27 : Int)] using claim
  have payoutCases := branch ray asset payout rayRound assetRound floorClaim
  have payoutLe : payout ≤ deposit.action.amount.val := by
    dsimp [payout, amount]
    split <;> omega
  refine ⟨netLe.trans (payoutCases.1.trans payoutLe), fun requested => ?_⟩
  obtain ⟨closed, gross⟩ := payoutCases.2.1 (assetUpper.trans requested)
  have normal : ¬ (false = true ∧ withdrawal.protocol_fee.val ≠ 0) := by simp
  obtain ⟨feeShares, _, noFee, _, shares, revenue⟩ := fees
  rw [noFee normal, position, closed] at shares
  rw [noFee normal] at revenue
  have net := (paid normal).trans gross
  refine ⟨closed, IScalar.eq_of_val_eq ?_, IScalar.eq_of_val_eq ?_, net, ?_⟩
  · rw [supplied.suppliedExact] at shares
    omega
  · have framedRevenue := congrArg market_cache.Cache.revenue supplied.frame
    have sameRevenue : posted.revenue = before.revenue := framedRevenue
    rw [sameRevenue, add_zero] at revenue
    exact revenue
  · rw [net, supplied.cashExact] at cash
    dsimp [payout, amount] at cash
    omega

end PoolAeneas.Proofs
