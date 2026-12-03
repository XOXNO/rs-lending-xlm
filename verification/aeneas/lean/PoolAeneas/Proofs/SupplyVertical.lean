import PoolAeneas.Proofs.Summaries

/-!
The review-facing source theorem for the extracted Pool Supply leg.

This module deliberately stops at the Rust/Aeneas boundary.  Authorization,
measured token receipt, linked Controller-to-Pool execution, Host storage and
events, exact Soroban errors, and outer rollback remain obligations of the
linked SDK and Host proof.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace PoolAeneas.Proofs

/-- Complete source-level accounting contract for a successful Supply leg.
`minted` is fixed by an exact floor, and `committed` names the cache whose
snapshot is returned.  The frame equality states that only `supplied` and
`cash` change. -/
structure SupplyAccountingSummary (env : Env) (entry : types.pool.PoolSupplyEntry)
    (c committed : market_cache.Cache)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (minted : Int) : Prop where
  synchronized : ops.synced_market env entry.action.hub_asset = ok c
  amountNonnegative : 0 ≤ entry.action.amount.val
  positionNonnegative : 0 ≤ entry.action.position.scaled_amount.val
  shareFloor :
    IsFloor
      (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
      c.supply_index.val minted
  mintedNonnegative : 0 ≤ minted
  positiveReceiptMintsPositive : 0 < entry.action.amount.val → 0 < minted
  zeroReceiptMintsZero : entry.action.amount.val = 0 → minted = 0
  positionExact :
    r.1.position.scaled_amount.val = entry.action.position.scaled_amount.val + minted
  actualAmountExact : r.1.actual_amount = entry.action.amount
  marketIndexExact : r.1.market_index = indexOf c
  assetDecimalsExact : r.1.asset_decimals = c.params.asset_decimals
  snapshotExact : r.2 = snapOf committed
  invariantPreserved : PoolInv committed
  suppliedExact : committed.supplied.val = c.supplied.val + minted
  cashExact : committed.cash.val = c.cash.val + entry.action.amount.val
  positionPoolConservation :
    r.1.position.scaled_amount.val - entry.action.position.scaled_amount.val =
      committed.supplied.val - c.supplied.val
  roundingRemainderNonnegative :
    0 ≤ entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27 -
      minted * c.supply_index.val
  roundingRemainderBelowIndex :
    entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27 -
      minted * c.supply_index.val < c.supply_index.val
  frame : committed = { c with supplied := committed.supplied, cash := committed.cash }
  entryCeiling : ∃ u, guards.require_within_entry_ceiling env committed = ok u
  prepared : ops.supply.prepare env entry = ok (committed, r.1.position.scaled_amount)

/-- Every successful extracted Supply execution satisfies the exact share,
position, Pool-total, cash, invariant, entry-ceiling and unchanged-field
contract.  No representability premise is exposed: successful checked scaling
has already discharged it. -/
theorem supply_accounting_vertical_spec (env : Env)
    (entry : types.pool.PoolSupplyEntry) (c : market_cache.Cache)
    (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (returned : ops.supply.apply env entry = ok r) :
    ∃ (minted : Int) (committed : market_cache.Cache),
      SupplyAccountingSummary env entry c committed r minted := by
  obtain ⟨amountNonnegative, positionNonnegative, minted, committed, shareFloor,
    mintedNonnegative, positiveReceiptMintsPositive, zeroReceiptMintsZero,
    positionExact, actualAmountExact, marketIndexExact, assetDecimalsExact,
    snapshotExact, invariantPreserved, suppliedExact, cashExact, frame,
    entryCeiling, prepared⟩ :=
      supply_apply_spec env entry c hsync hinv hdec r returned
  have positiveIndex : 0 < c.supply_index.val := hinv.si_pos
  have floorBounds := shareFloor
  unfold IsFloor at floorBounds
  rw [ite_eq_left positiveIndex] at floorBounds
  refine ⟨minted, committed, {
    synchronized := hsync
    amountNonnegative
    positionNonnegative
    shareFloor
    mintedNonnegative
    positiveReceiptMintsPositive
    zeroReceiptMintsZero
    positionExact
    actualAmountExact
    marketIndexExact
    assetDecimalsExact
    snapshotExact
    invariantPreserved
    suppliedExact
    cashExact
    positionPoolConservation := by omega
    roundingRemainderNonnegative := by nlinarith [floorBounds.1]
    roundingRemainderBelowIndex := by nlinarith [floorBounds.2]
    frame
    entryCeiling
    prepared
  }⟩

/-- A positive, representable receipt on a backed market with room under
the entry ceilings completes the extracted Pool leg. The host boundary is
the successful market sync; persistence is specified by the returned snapshot. -/
theorem supply_accounting_admitted (env : Env) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache)
    (synced : ops.synced_market env entry.action.hub_asset = ok c)
    (invariant : PoolInv c) (decimals : c.params.asset_decimals.val ≤ 18)
    (receiptPositive : 0 < entry.action.amount.val)
    (positionNonnegative : 0 ≤ entry.action.position.scaled_amount.val)
    (claim debt minted : Int)
    (claimFloor : IsFloor (c.supplied.val * c.supply_index.val) (10^27) claim)
    (debtCeil : IsCeil (c.borrowed.val * c.borrow_index.val) (10^27) debt)
    (claimFits : claim < 2^127) (debtFits : debt < 2^127)
    (backed : claim ≤ debt ∨
      claim - debt < (c.cash.val + 1) * 10^(27 - c.params.asset_decimals.val))
    (rescaledFits : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (shareFloor :
      IsFloor (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
        c.supply_index.val minted)
    (positionFits : entry.action.position.scaled_amount.val + minted < 2^127)
    (totalFits : c.supplied.val + minted < 2^127)
    (cashFits : c.cash.val + entry.action.amount.val < 2^127)
    (entryFits : EntryFits (c.supplied.val + minted) c.supply_index.val ∧
      EntryFits c.borrowed.val c.borrow_index.val) :
    ∃ result committed, ops.supply.apply env entry = ok result ∧
      SupplyAccountingSummary env entry c committed result minted := by
  have indexPositive := invariant.si_pos
  have borrowedNonnegative := invariant.shares.2.2
  have suppliedNonnegative : 0 ≤ c.supplied.val :=
    le_trans invariant.shares.1 invariant.shares.2.1
  have mintedPositive := SupplyAdmission.positive_receipt_has_positive_share_floor
    entry.action.amount c.params.asset_decimals c.supply_index minted
    receiptPositive decimals indexPositive invariant.si_hi shareFloor
  obtain ⟨_, amountOk⟩ := (require_nonneg_amount_iff env entry.action.amount).2
    receiptPositive.le
  obtain ⟨_, positionOk⟩ := (require_nonneg_amount_iff env entry.action.position.scaled_amount).2
    positionNonnegative
  obtain ⟨_, backedOk⟩ := (require_backed_market_spec env c claim debt
    borrowedNonnegative invariant.bi_pos.le suppliedNonnegative indexPositive.le invariant.cash
    (by omega) claimFloor claimFits debtCeil debtFits).2 backed
  have rescaledNonnegative :
      0 ≤ entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) := by positivity
  obtain ⟨shares, scalingOk, computedFloor⟩ := spec_imp_eq_ok
    (calculate_scaled_supply_spec c.env entry.action.amount c.params.asset_decimals
      c.supply_index (by omega) indexPositive ⟨by omega, rescaledFits⟩
      ⟨minted, shareFloor, by omega, by omega⟩)
  have sharesExact : shares.val = minted :=
    IsFloor.unique (by omega) computedFloor shareFloor
  have sharesPos : shares > 0#i128 := by
    simp [IScalar.lt_equiv, sharesExact, mintedPositive]
  have receiptNonzero : entry.action.amount ≠ 0#i128 := by
    intro zero
    simp [zero] at receiptPositive
  obtain ⟨position, addPosition, _⟩ := spec_imp_eq_ok
    (ray_checked_add_spec env entry.action.position.scaled_amount shares
      (by rw [sharesExact]; omega) (by rwa [sharesExact]))
  obtain ⟨total, addTotal, totalExact⟩ := spec_imp_eq_ok
    (ray_checked_add_spec c.env c.supplied shares (by rw [sharesExact]; omega)
      (by rwa [sharesExact]))
  let raised : market_cache.Cache := { c with supplied := total }
  have raisedTotal : raised.supplied.val = c.supplied.val + minted := by
    simpa only [raised, sharesExact] using totalExact
  obtain ⟨_, withinCeiling⟩ := (require_within_entry_ceiling_spec env raised
    (by rw [raisedTotal]; omega) indexPositive.le borrowedNonnegative invariant.bi_pos.le).2
    (by simpa only [raisedTotal] using entryFits)
  obtain ⟨committed, credit⟩ := (credit_cash_spec raised entry.action.amount).1.2
    ⟨receiptPositive.le, cashFits⟩
  have prepared : ops.supply.prepare env entry = ok (committed, position) := by
    unfold ops.supply.prepare ops.load_leg
    simp only [amountOk, positionOk, synced, ray_from_same, bind_ok]
    change Aeneas.Std.bind (guards.require_backed_market env c) _ = _
    simp only [bind_ok, backedOk,
      market_cache.scale.Cache.calculate_scaled_supply, scalingOk, ite_eq_right receiptNonzero,
      math.fp.Ray.raw, sharesPos, massert, ↓reduceIte, addPosition,
      market_cache.shares.Cache.mint_supply, addTotal]
    change Aeneas.Std.bind (guards.require_within_entry_ceiling env raised) _ = _
    rw [withinCeiling, bind_ok]
    change Aeneas.Std.bind (market_cache.cash.Cache.credit_cash raised entry.action.amount) _ = _
    simp only [credit, bind_ok]
  have run : ∃ result, ops.supply.apply env entry = ok result := by
    simp only [ops.supply.apply, prepared, bind_ok, commit_eq, position_mutation_eq]
    exact ⟨_, rfl⟩
  obtain ⟨result, returned⟩ := run
  obtain ⟨computed, final, summary⟩ :=
    supply_accounting_vertical_spec env entry c synced invariant decimals result returned
  have same : computed = minted :=
    IsFloor.unique (by omega) summary.shareFloor shareFloor
  exact ⟨result, final, returned, same ▸ summary⟩

/-- Negative amounts fail in `load_leg` before market synchronization,
scaling, share mutation, cash credit or commit. -/
theorem supply_rejects_negative_amount_first (env : Env)
    (entry : types.pool.PoolSupplyEntry)
    (negative : entry.action.amount.val < 0) :
    ops.supply.apply env entry = fail .assertionFailure := by
  unfold ops.supply.apply ops.supply.prepare ops.load_leg validation.require_nonneg_amount
  have rejected : ¬ (entry.action.amount >= 0#i128) := by
    simp [IScalar.le_equiv]
    omega
  simp [rejected, massert]

/-- With a nonnegative amount, a negative incoming position is the next first
failure and still precedes synchronization and every financial effect. -/
theorem supply_rejects_negative_position_first (env : Env)
    (entry : types.pool.PoolSupplyEntry)
    (amountNonnegative : 0 ≤ entry.action.amount.val)
    (positionNegative : entry.action.position.scaled_amount.val < 0) :
    ops.supply.apply env entry = fail .assertionFailure := by
  unfold ops.supply.apply ops.supply.prepare ops.load_leg validation.require_nonneg_amount
  have amountAccepted : entry.action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionRejected : ¬ (entry.action.position.scaled_amount >= 0#i128) := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, positionRejected, massert]

/-- Once loading succeeds, a backed-market rejection is propagated exactly
before scaling or any financial mutation. -/
theorem supply_propagates_backed_market_failure_after_load (env : Env)
    (entry : types.pool.PoolSupplyEntry) (cache : market_cache.Cache)
    (position : math.fp.Ray) (error : Error)
    (loaded : ops.load_leg env entry.action = ok (cache, position))
    (rejected : guards.require_backed_market env cache = fail error) :
    ops.supply.apply env entry = fail error := by
  unfold ops.supply.apply ops.supply.prepare
  simp [loaded, rejected]

/-- Under the production decimal and supply-index bounds, the mathematical
floor for a positive receipt cannot be zero.  This is the non-vacuity control
behind the extracted zero-share assertion. -/
theorem supply_positive_receipt_cannot_round_to_zero
    (entry : types.pool.PoolSupplyEntry) (c : market_cache.Cache)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (positive : 0 < entry.action.amount.val) :
    ¬ IsFloor
      (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
      c.supply_index.val 0 := by
  intro floorZero
  have positiveShares := SupplyAdmission.positive_receipt_has_positive_share_floor
    entry.action.amount c.params.asset_decimals c.supply_index 0 positive hdec
    hinv.si_pos hinv.si_hi floorZero
  omega

/-- Once backing and scaling have passed, the actual mint guard rejects a
nonpositive mint for a positive receipt. The scaling result cannot trigger
this guard on a cache satisfying the production index and decimal bounds. -/
def supplyMintGuard : Prop :=
  ∀ env (entry : types.pool.PoolSupplyEntry) cache position minted,
    ops.load_leg env entry.action = ok (cache, position) →
    guards.require_backed_market env cache = ok () →
    market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = ok minted →
    0 < entry.action.amount.val →
    (minted.val ≤ 0 → ops.supply.apply env entry = fail .assertionFailure) ∧
    (PoolInv cache → cache.params.asset_decimals.val ≤ 18 → 0 < minted.val)

theorem supply_mint_guard : supplyMintGuard := by
  intro env entry cache position minted loaded backed scaled positive
  constructor
  · intro nonpositive
    have nonzero : entry.action.amount ≠ 0#i128 := by
      intro zero
      simp [zero] at positive
    simp [ops.supply.apply, ops.supply.prepare, loaded, backed, scaled, nonzero,
      math.fp.Ray.raw, massert, not_lt_of_ge nonpositive]
  · intro invariant decimals
    unfold market_cache.scale.Cache.calculate_scaled_supply at scaled
    have floor := SupplyAdmission.calculate_scaled_supply_eq_ok cache.env entry.action.amount
      cache.params.asset_decimals cache.supply_index minted (by omega) invariant.si_pos scaled
    exact SupplyAdmission.positive_receipt_has_positive_share_floor entry.action.amount
      cache.params.asset_decimals cache.supply_index minted.val positive decimals
      invariant.si_pos invariant.si_hi floor

/-- The successful mint prefix leaves the ceiling check as the next
operation. The cash credit runs only if that check returns normally. -/
theorem supply_prepare_after_mint {env entry cache raised position minted updated}
    (loaded : ops.load_leg env entry.action = ok (cache, position))
    (backed : guards.require_backed_market env cache = ok ())
    (scaled : market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = ok minted)
    (mintAllowed : entry.action.amount = 0#i128 ∨ minted > 0#i128)
    (added : math.fp.Ray.checked_add position env minted = ok updated)
    (total : market_cache.shares.Cache.mint_supply cache minted = ok raised) :
    ops.supply.prepare env entry = (do
      guards.require_within_entry_ceiling env raised
      let credited ← market_cache.cash.Cache.credit_cash raised entry.action.amount
      ok (credited, updated)) := by
  by_cases zero : entry.action.amount = 0#i128
  · rw [zero] at scaled
    simp [ops.supply.prepare, loaded, backed, scaled, zero, added, total]
  · have positive : 0 < minted.val := by
      simpa [IScalar.lt_equiv] using mintAllowed.resolve_left zero
    simp [ops.supply.prepare, loaded, backed, scaled, zero, math.fp.Ray.raw, massert,
      positive, added, total]

/-- Exact range test after minting, including the half-up valued supply
and debt limits in `EntryFits`. -/
theorem supply_entry_ceiling_rejects {env : Env} {raised : market_cache.Cache}
    (invariant : PoolInv raised)
    (exceeds : ¬ (EntryFits raised.supplied.val raised.supply_index.val ∧
      EntryFits raised.borrowed.val raised.borrow_index.val)) :
    guards.require_within_entry_ceiling env raised = fail .assertionFailure := by
  rw [require_within_entry_ceiling_outcome env raised
    (le_trans invariant.shares.1 invariant.shares.2.1) invariant.si_pos.le
    invariant.shares.2.2 invariant.bi_pos.le]
  simp [massert, exceeds]

inductive SupplyScalingFailure where
  | rescaleOverflow
  | zeroIndex
  | quotientOverflow

def SupplyScalingFailure.sourceError : SupplyScalingFailure → Error
  | .rescaleOverflow => .panic
  | .zeroIndex => .assertionFailure
  | .quotientOverflow => .panic

/-- Identify an ordered rescale or division failure after market load and
the backing check. The zero-index case requires the earlier rescale to fit. -/
def ReachedSupplyScalingFailure (env : Env) (entry : types.pool.PoolSupplyEntry)
    (failure : SupplyScalingFailure) : Prop :=
  ∃ cache position,
    ops.load_leg env entry.action = ok (cache, position) ∧
    guards.require_backed_market env cache = ok () ∧
    cache.params.asset_decimals.val < 27 ∧
    let value := entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val)
    match failure with
    | .rescaleOverflow => ¬ (-2^127 ≤ value ∧ value < 2^127)
    | .zeroIndex => (-2^127 ≤ value ∧ value < 2^127) ∧ cache.supply_index = 0#i128
    | .quotientOverflow =>
      (-2^127 ≤ value ∧ value < 2^127) ∧ 0 < cache.supply_index.val ∧
      let quotient := value * 10^27 / cache.supply_index.val
      ¬ (-2^127 ≤ quotient ∧ quotient < 2^127)

theorem reached_supply_scaling_rejects {env entry failure}
    (reached : ReachedSupplyScalingFailure env entry failure) :
    ops.supply.prepare env entry = fail failure.sourceError := by
  obtain ⟨_, _, loaded, backed, decimals, reason⟩ := reached
  cases failure with
  | rescaleOverflow =>
    simp [ops.supply.prepare, loaded, backed, market_cache.scale.Cache.calculate_scaled_supply,
      SupplyAdmission.supply_rescale_overflows decimals reason, SupplyScalingFailure.sourceError]
  | zeroIndex =>
    obtain ⟨fits, zero⟩ := reason
    simp [ops.supply.prepare, loaded, backed, market_cache.scale.Cache.calculate_scaled_supply,
      SupplyAdmission.supply_zero_index_rejects decimals fits zero, SupplyScalingFailure.sourceError]
  | quotientOverflow =>
    obtain ⟨fits, positive, overflow⟩ := reason
    simp [ops.supply.prepare, loaded, backed, market_cache.scale.Cache.calculate_scaled_supply,
      SupplyAdmission.supply_scaled_quotient_overflows decimals fits positive overflow,
      SupplyScalingFailure.sourceError]

/-- The first failing check is the entry ceiling on the actual post-mint
cache. The preceding steps fix that cache and the updated position. -/
def SupplyCeilingRejection (env : Env) (entry : types.pool.PoolSupplyEntry) : Prop :=
  ∃ cache raised position minted updated,
    ops.load_leg env entry.action = ok (cache, position) ∧
    guards.require_backed_market env cache = ok () ∧
    market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = ok minted ∧
    (entry.action.amount = 0#i128 ∨ minted > 0#i128) ∧
    math.fp.Ray.checked_add position env minted = ok updated ∧
    market_cache.shares.Cache.mint_supply cache minted = ok raised ∧
    PoolInv raised ∧
    ¬ (EntryFits raised.supplied.val raised.supply_index.val ∧
      EntryFits raised.borrowed.val raised.borrow_index.val)

/-- Negative control: the Supply specification distinguishes floor rounding
from ceiling rounding on a concrete non-divisible numerator. -/
theorem supply_rounding_direction_negative_control :
    IsFloor 5 2 2 ∧ ¬ IsCeil 5 2 2 := by
  norm_num [IsFloor, IsCeil]

end PoolAeneas.Proofs
