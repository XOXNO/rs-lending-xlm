import PoolAeneas.Proofs.NoFit

/-!
The source-level, protocol-facing summary of the Pool repay accounting leg.

This file deliberately contains no Wasm function indices, VM stacks, Host
objects, storage keys, token calls, events or rollback rules.  Those belong to
the Soroban Lean refinement layer.  The theorem here packages everything the
Aeneas translation can establish about the token-free Rust accounting leg.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace PoolAeneas.Proofs

/-- Reviewed source-level contract for one successful Pool repay accounting
leg.  `exactBranches` fixes the two economically important rounding choices:
the full-close threshold is the ceiling debt value, while a partial repayment
burns the floor number of debt shares. -/
structure RepayAccountingSummary (action : types.pool.PoolAction)
    (c : market_cache.Cache) (r : ops.repay.RepayOutcome) : Prop where
  amountNonnegative : 0 ≤ action.amount.val
  positionNonnegative : 0 ≤ action.position.scaled_amount.val
  bookedNonnegative : 0 ≤ r.mutation.actual_amount.val
  bookedAtMostOffered : r.mutation.actual_amount.val ≤ action.amount.val
  overpaymentExact :
    r.overpayment.val = action.amount.val - r.mutation.actual_amount.val
  overpaymentNonnegative : 0 ≤ r.overpayment.val
  receiptConservation :
    r.mutation.actual_amount.val + r.overpayment.val = action.amount.val
  newPositionNonnegative : 0 ≤ r.mutation.position.scaled_amount.val
  newPositionAtMostOld :
    r.mutation.position.scaled_amount.val ≤ action.position.scaled_amount.val
  exactBranches :
    ∀ D : Int,
      IsCeil (action.position.scaled_amount.val * c.borrow_index.val)
          (10^27 * 10^(27 - c.params.asset_decimals.val)) D →
        (D ≤ action.amount.val →
          r.mutation.position.scaled_amount.val = 0 ∧
          r.mutation.actual_amount.val = D) ∧
        (action.amount.val < D →
          r.mutation.actual_amount = action.amount ∧
          IsFloor
            (action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
            c.borrow_index.val
            (action.position.scaled_amount.val -
              r.mutation.position.scaled_amount.val))
  positiveProgress :
    0 < action.amount.val → 0 < action.position.scaled_amount.val →
      r.mutation.position.scaled_amount.val < action.position.scaled_amount.val
  zeroNoop :
    ¬ (0 < action.amount.val ∧ 0 < action.position.scaled_amount.val) →
      r.mutation.position.scaled_amount = action.position.scaled_amount
  marketIndexExact : r.mutation.market_index = indexOf c
  assetDecimalsExact : r.mutation.asset_decimals = c.params.asset_decimals
  snapshotExact : r.snapshot = snapOf r.cache
  invariantPreserved : PoolInv r.cache
  debtConservation :
    c.borrowed.val - r.cache.borrowed.val =
      action.position.scaled_amount.val - r.mutation.position.scaled_amount.val
  cashConservation :
    r.cache.cash.val - c.cash.val = r.mutation.actual_amount.val
  frame : r.cache = { c with borrowed := r.cache.borrowed, cash := r.cache.cash }

/-- Every successful translated Rust repay accounting leg satisfies the full
reviewed summary using only the inductive Pool invariant and the production
decimal bound.  In particular, callers do not assume the intermediate debt
valuation fits `i128`: successful execution itself proves that fact through
`repay_fit_of_ok`.

This theorem is intentionally source-level.  A public endpoint proof must
separately establish that the exact pinned Wasm function refines this model and
compose the Controller/Pool call, measured token receipt, refund transfer,
authorization, storage, events, exact error and outer rollback in Soroban
Lean. -/
theorem repay_accounting_summary_nofit (env : Env) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.repay.RepayOutcome) (returned : ops.repay.accounting env action = ok r) :
    RepayAccountingSummary action c r := by
  have fit := repay_fit_of_ok env action c hsync r returned
  obtain ⟨amountNonnegative, positionNonnegative, bookedNonnegative,
    bookedAtMostOffered, overpaymentExact, newPositionNonnegative,
    newPositionAtMostOld, exactBranches, positiveProgress, zeroNoop,
    marketIndexExact, assetDecimalsExact, snapshotExact, invariantPreserved,
    borrowedExact, cashExact, frame⟩ :=
      repay_accounting_spec env action c hsync hinv hdec fit r returned
  refine {
    amountNonnegative
    positionNonnegative
    bookedNonnegative
    bookedAtMostOffered
    overpaymentExact
    overpaymentNonnegative := by omega
    receiptConservation := by omega
    newPositionNonnegative
    newPositionAtMostOld
    exactBranches
    positiveProgress
    zeroNoop
    marketIndexExact
    assetDecimalsExact
    snapshotExact
    invariantPreserved
    debtConservation := by omega
    cashConservation := by omega
    frame
  }

end PoolAeneas.Proofs
