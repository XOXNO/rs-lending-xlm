import PoolAeneas.Proofs.NoFit

/-!
Readable source-level summary for the token-free Pool withdrawal leg.

This module deliberately stops at `ops.withdraw.accounting`.  It packages
the Aeneas proof of the Rust accounting function without pretending to prove
the Controller authorization/risk checks, token transfer, emitted event,
persistent storage transaction, outer rollback, or exact released Wasm.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas
open PoolAeneas.RatesProofs

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace PoolAeneas.Proofs

/-- Complete readable specification of a successful, token-free Pool
withdrawal accounting leg.  In particular, the successful return itself
implies the only representability hypothesis used by
`withdraw_accounting_spec`; callers do not need to assume INV-ACCT-10.

The zero-request dust behavior is intentional here: when the double-half-up
position value is zero, it is classified by the full-close implication and
returns `new = 0`, not `new = position`.
-/
def WithdrawSourceSpec (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (r : ops.withdraw.WithdrawOutcome) : Prop :=
  let amt := entry.action.amount.val
  let pos := entry.action.position.scaled_amount.val
  let gross := r.mutation.actual_amount.val
  let remaining := r.mutation.position.scaled_amount.val
  0 ≤ amt ∧ 0 ≤ pos ∧ 0 ≤ entry.protocol_fee.val ∧
  0 ≤ gross ∧ gross ≤ amt ∧ 0 ≤ remaining ∧ remaining ≤ pos ∧
  (∀ rr halfUpValue floorValue : Int,
    IsHalfUp (pos * c.supply_index.val) (10^27) rr →
    IsHalfUp rr (10^(27 - c.params.asset_decimals.val)) halfUpValue →
    IsFloor (pos * c.supply_index.val)
      (10^27 * 10^(27 - c.params.asset_decimals.val)) floorValue →
    gross ≤ floorValue ∧
    (halfUpValue ≤ amt → remaining = 0 ∧ gross = floorValue) ∧
    (amt < halfUpValue → gross = amt ∧
      IsCeil (amt * 10^(27 - c.params.asset_decimals.val) * 10^27)
        c.supply_index.val (pos - remaining)) ∧
    (amt = 0 → 0 < halfUpValue → remaining = pos)) ∧
  (0 < gross → remaining < pos) ∧
  (0 < amt → 0 < pos → remaining < pos) ∧
  (pos = 0 → remaining = 0) ∧
  (¬ (isl = true ∧ entry.protocol_fee.val ≠ 0) → r.net_transfer.val = gross) ∧
  (isl = true ∧ entry.protocol_fee.val ≠ 0 →
    entry.protocol_fee.val ≤ gross ∧
    r.net_transfer.val = gross - entry.protocol_fee.val) ∧
  0 ≤ r.net_transfer.val ∧ r.net_transfer.val ≤ gross ∧
  r.mutation.market_index = indexOf c ∧
  r.mutation.asset_decimals = c.params.asset_decimals ∧
  r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
  ¬ (r.cache.supplied.val = 0 ∧ r.cache.borrowed.val ≠ 0) ∧
  (∃ feeShares : Int,
    0 ≤ feeShares ∧
    (¬ (isl = true ∧ entry.protocol_fee.val ≠ 0) → feeShares = 0) ∧
    feeShares ≤ pos - remaining ∧
    r.cache.supplied.val = c.supplied.val - (pos - remaining) + feeShares ∧
    r.cache.revenue.val = c.revenue.val + feeShares) ∧
  r.cache.cash.val = c.cash.val - r.net_transfer.val ∧
  r.cache = { c with supplied := r.cache.supplied,
                     revenue := r.cache.revenue,
                     cash := r.cache.cash }

/-- Every successful extracted withdrawal accounting leg satisfies the full
source specification.  No extra fit/representability premise is exposed: it
is recovered from the successful Aeneas result by `withdraw_fit_of_ok`. -/
theorem withdraw_source_spec (env : Env) (isl : Bool)
    (entry : types.pool.PoolWithdrawEntry) (c : market_cache.Cache)
    (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.withdraw.WithdrawOutcome)
    (returned : ops.withdraw.accounting env isl entry = ok r) :
    WithdrawSourceSpec isl entry c r := by
  unfold WithdrawSourceSpec
  exact withdraw_accounting_spec env isl entry c hsync hinv hdec
    (withdraw_fit_of_ok env isl entry c hsync r returned) r returned

/-- The two source-level accounting paths.  This is deliberately an
exhaustive witness rather than a Boolean label: each constructor carries the
rounding facts that select it and the exact returned position/amount.

The `full` constructor includes the zero-request dust case when
`halfUpValue = 0`; it therefore does not encode the false Certora clause
`amount = 0 → remaining = position`.
-/
inductive WithdrawSourcePath (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (r : ops.withdraw.WithdrawOutcome) : Prop where
  | full (rr halfUpValue floorValue : Int)
      (roundRay : IsHalfUp
        (entry.action.position.scaled_amount.val * c.supply_index.val) (10^27) rr)
      (roundAsset : IsHalfUp rr
        (10^(27 - c.params.asset_decimals.val)) halfUpValue)
      (floorClaim : IsFloor
        (entry.action.position.scaled_amount.val * c.supply_index.val)
        (10^27 * 10^(27 - c.params.asset_decimals.val)) floorValue)
      (selected : halfUpValue ≤ entry.action.amount.val)
      (closed : r.mutation.position.scaled_amount.val = 0)
      (paid : r.mutation.actual_amount.val = floorValue) :
      WithdrawSourcePath entry c r
  | requested (rr halfUpValue floorValue : Int)
      (roundRay : IsHalfUp
        (entry.action.position.scaled_amount.val * c.supply_index.val) (10^27) rr)
      (roundAsset : IsHalfUp rr
        (10^(27 - c.params.asset_decimals.val)) halfUpValue)
      (floorClaim : IsFloor
        (entry.action.position.scaled_amount.val * c.supply_index.val)
        (10^27 * 10^(27 - c.params.asset_decimals.val)) floorValue)
      (selected : entry.action.amount.val < halfUpValue)
      (paid : r.mutation.actual_amount = entry.action.amount)
      (ceilingBurn : IsCeil
        (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
        c.supply_index.val
        (entry.action.position.scaled_amount.val -
          r.mutation.position.scaled_amount.val)) :
      WithdrawSourcePath entry c r

/-- A successful extracted withdrawal has exactly one of the two accounting
path witnesses.  This prevents downstream refinement proofs from treating
the success theorem as an unclassified or potentially vacuous postcondition.
-/
theorem withdraw_source_path_complete (env : Env) (isl : Bool)
    (entry : types.pool.PoolWithdrawEntry) (c : market_cache.Cache)
    (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.withdraw.WithdrawOutcome)
    (returned : ops.withdraw.accounting env isl entry = ok r) :
    WithdrawSourcePath entry c r := by
  have spec := withdraw_source_spec env isl entry c hsync hinv hdec r returned
  unfold WithdrawSourceSpec at spec
  obtain ⟨_, _, _, _, _, _, _, branches, _⟩ := spec
  have rayDenom : (0 : Int) < 10^27 := by norm_num
  have assetDenom : (0 : Int) < 10^(27 - c.params.asset_decimals.val) := by positivity
  obtain ⟨rr, roundRay⟩ := isHalfUp_exists
    (entry.action.position.scaled_amount.val * c.supply_index.val) (10^27) rayDenom
  obtain ⟨halfUpValue, roundAsset⟩ := isHalfUp_exists rr
    (10^(27 - c.params.asset_decimals.val)) assetDenom
  obtain ⟨floorValue, floorClaim⟩ := exists_isFloor
    (entry.action.position.scaled_amount.val * c.supply_index.val)
    (10^27 * 10^(27 - c.params.asset_decimals.val)) (by positivity)
  have branch := branches rr halfUpValue floorValue roundRay roundAsset floorClaim
  by_cases selected : halfUpValue ≤ entry.action.amount.val
  · exact .full rr halfUpValue floorValue roundRay roundAsset floorClaim selected
      (branch.2.1 selected).1 (branch.2.1 selected).2
  · have selected' : entry.action.amount.val < halfUpValue := by omega
    have requested := branch.2.2.1 selected'
    exact .requested rr halfUpValue floorValue roundRay roundAsset floorClaim selected'
      (by apply IScalar.eq_of_val_eq; exact requested.1) requested.2

/-- A successful withdrawal pays no more than the value of the shares
removed from the position, including partial withdrawals and fee deductions. -/
theorem withdraw_payout_bounded_by_share_burn (env : Env) (isl : Bool)
    (entry : types.pool.PoolWithdrawEntry) (c : market_cache.Cache)
    (synced : ops.synced_market env entry.action.hub_asset = ok c)
    (healthy : PoolInv c) (supported : c.params.asset_decimals.val ≤ 18)
    (outcome : ops.withdraw.WithdrawOutcome)
    (ran : ops.withdraw.accounting env isl entry = ok outcome) :
    outcome.net_transfer.val * (10^(27 - c.params.asset_decimals.val) * 10^27) ≤
      (entry.action.position.scaled_amount.val - outcome.mutation.position.scaled_amount.val) *
        c.supply_index.val := by
  have spec := withdraw_source_spec env isl entry c synced healthy supported outcome ran
  unfold WithdrawSourceSpec at spec
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, netLe, _⟩ := spec
  let unit : Int := 10^(27 - c.params.asset_decimals.val) * 10^27
  have unitPositive : 0 < unit := by unfold unit; positivity
  change outcome.net_transfer.val * unit ≤ _
  apply (mul_le_mul_of_nonneg_right netLe unitPositive.le).trans
  cases withdraw_source_path_complete env isl entry c synced healthy supported outcome ran with
  | full _ _ _ _ _ floorClaim _ closed paid =>
    unfold IsFloor at floorClaim
    rw [ite_eq_left (by positivity)] at floorClaim
    rw [paid, closed, sub_zero]
    simpa only [unit, mul_comm (10^27 : Int)] using floorClaim.1
  | requested _ _ _ _ _ _ _ paid ceilingBurn =>
    unfold IsCeil at ceilingBurn
    rw [ite_eq_left healthy.si_pos] at ceilingBurn
    rw [paid]
    simpa only [unit, mul_assoc] using ceilingBurn.1

/-- The known zero-request dust behavior is retained by the readable source
specification: zero half-up value selects full close and returns zero gross.
This theorem is a negative control against accidentally restoring the false
Certora summary clause. -/
theorem withdraw_source_zero_dust_closes (env : Env) (isl : Bool)
    (entry : types.pool.PoolWithdrawEntry) (c : market_cache.Cache)
    (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.withdraw.WithdrawOutcome)
    (returned : ops.withdraw.accounting env isl entry = ok r)
    (zeroRequest : entry.action.amount.val = 0) (rr : Int)
    (roundRay : IsHalfUp
      (entry.action.position.scaled_amount.val * c.supply_index.val) (10^27) rr)
    (zeroValue : IsHalfUp rr (10^(27 - c.params.asset_decimals.val)) 0) :
    r.mutation.position.scaled_amount.val = 0 ∧
      r.mutation.actual_amount.val = 0 :=
  withdraw_zero_amount_closes_dust env isl entry c hsync hinv hdec
    (withdraw_fit_of_ok env isl entry c hsync r returned) r returned
    zeroRequest rr roundRay zeroValue

end PoolAeneas.Proofs
