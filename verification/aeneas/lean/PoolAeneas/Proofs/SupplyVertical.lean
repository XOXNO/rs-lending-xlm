import PoolAeneas.Proofs.Summaries

/-!
The review-facing source theorem for the extracted Pool Supply leg.

This module deliberately stops at the Rust/Aeneas boundary.  Authorization,
measured token receipt, linked Controller-to-Pool execution, Host storage and
events, exact Soroban errors, and outer rollback remain obligations of the
exact pinned Wasm/Host refinement.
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
    entryCeiling⟩ :=
      supply_apply_spec env entry c hsync hinv hdec r returned
  have positiveIndex : 0 < c.supply_index.val := hinv.si_pos
  have floorBounds := shareFloor
  unfold IsFloor at floorBounds
  rw [ite_eq_left positiveIndex] at floorBounds
  refine ⟨minted, committed, {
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
  }⟩

/-- Negative amounts fail in `load_leg` before market synchronization,
scaling, share mutation, cash credit or commit. -/
theorem supply_rejects_negative_amount_first (env : Env)
    (entry : types.pool.PoolSupplyEntry)
    (negative : entry.action.amount.val < 0) :
    ops.supply.apply env entry = fail .assertionFailure := by
  unfold ops.supply.apply ops.load_leg validation.require_nonneg_amount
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
  unfold ops.supply.apply ops.load_leg validation.require_nonneg_amount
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
  unfold ops.supply.apply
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

/-- Negative control: the Supply specification distinguishes floor rounding
from ceiling rounding on a concrete non-divisible numerator. -/
theorem supply_rounding_direction_negative_control :
    IsFloor 5 2 2 ∧ ¬ IsCeil 5 2 2 := by
  norm_num [IsFloor, IsCeil]

end PoolAeneas.Proofs
