import PoolAeneas.Proofs.ValueCeiling
import PoolAeneas.Proofs.Summaries

/-
The source-level Borrow vertical slice.

`borrow_accounting_spec` previously required the caller to assume that the
asset-to-Ray rescaling fits `i128`.  That is not an independent protocol
precondition: every successful execution has already completed the checked
rescaling.  The theorems below recover representability from the successful
return and restate the accounting, rounding, invariant, value-ceiling and
utilization conclusions without that assumption.

The final section records the exact first Aeneas error for the validation
branches that occur before storage synchronization or any financial effect.
Production Soroban error codes remain a Wasm/Host obligation: Aeneas models
the assertions as `assertionFailure`.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace PoolAeneas.Proofs

/-- A successful Borrow share calculation proves both checked asset
rescaling and the exact ceiling of minted debt shares. -/
theorem calculate_scaled_borrow_eq_ok (env : Env) (amount : Std.I128)
    (dec : Std.U32) (index minted : math.fp.Ray) (decimals : dec.val < 27)
    (positiveIndex : 0 < index.val)
    (calculated : rates.scaling.calculate_scaled_borrow env amount dec index = ok minted) :
    (-2^127 ≤ amount.val * 10^(27 - dec.val) ∧
      amount.val * 10^(27 - dec.val) < 2^127) ∧
    IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val minted.val := by
  unfold rates.scaling.calculate_scaled_borrow at calculated
  obtain ⟨scaled, scaledOk, divided⟩ := bind_eq_ok calculated
  have fits : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧
      amount.val * 10^(27 - dec.val) < 2^127 := by
    by_contra overflow
    have copy := scaledOk
    unfold math.fp.Ray.from_asset math.fp_core.rescale_half_up at copy
    obtain ⟨_, rescaled, _⟩ := bind_eq_ok copy
    have rayDecimals : constants.shared.RAY_DECIMALS.val = 27 := by
      simp [constants.shared.RAY_DECIMALS]
    have aborted := rescale_up_overflow
      math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128
      env amount dec constants.shared.RAY_DECIMALS
      env (by simpa only [rayDecimals] using decimals)
      (Or.inr (by simpa only [rayDecimals] using overflow))
    rw [aborted] at rescaled
    simp at rescaled
  have scaledVal := spec_ok_eq (from_asset_spec env amount dec decimals fits) scaledOk
  unfold math.fp.Ray.div_ceil at divided
  obtain ⟨quotient, quotientOk, result⟩ := bind_eq_ok divided
  simp only [ok.injEq] at result
  subst minted
  have ceiling := mul_div_ceil_eq_ok env scaled constants.shared.RAY index quotient
    (by omega) quotientOk
  exact ⟨fits, by rwa [scaledVal, ray_val] at ceiling⟩

/-- A successful Borrow leg proves that its checked asset rescaling was
representable; callers do not need to assume this shadow condition. -/
theorem borrow_rescale_fits_of_ok (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127 := by
  unfold ops.borrow.accounting at h
  obtain ⟨⟨c0, p0⟩, loaded, h⟩ := bind_eq_ok h
  obtain ⟨_, _, synced, rfl⟩ := load_leg_ok env _ _ _ loaded
  rw [hsync] at synced
  simp only [ok.injEq] at synced
  subst synced
  obtain ⟨⟨c1, p1⟩, mintedDebt, _⟩ := bind_eq_ok h
  unfold ops.borrow.mint_debt at mintedDebt
  obtain ⟨_, _, mintedDebt⟩ := bind_eq_ok mintedDebt
  obtain ⟨_, _, mintedDebt⟩ := bind_eq_ok mintedDebt
  obtain ⟨_, _, mintedDebt⟩ := bind_eq_ok mintedDebt
  obtain ⟨minted, calculated, _⟩ := bind_eq_ok mintedDebt
  exact (calculate_scaled_borrow_eq_ok c.env entry.action.amount
    c.params.asset_decimals c.borrow_index minted (by omega) hinv.bi_pos calculated).1.2

/-- Complete successful Borrow accounting without a caller-supplied
representability hypothesis. -/
theorem borrow_accounting_spec_nofit (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    0 < entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val ∧
    entry.action.amount.val ≤ c.cash.val ∧
    (∃ u, guards.require_liquidation_buffer env c entry.action.amount = ok u) ∧
    ∃ minted : Int,
      IsCeil (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
        c.borrow_index.val minted ∧ 0 < minted ∧
      r.mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val + minted ∧
      r.mutation.actual_amount = entry.action.amount ∧
      r.mutation.market_index = indexOf c ∧
      r.mutation.asset_decimals = c.params.asset_decimals ∧
      r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
      r.cache.borrowed.val = c.borrowed.val + minted ∧
      r.cache.cash.val = c.cash.val - entry.action.amount.val ∧
      r.cache = { c with borrowed := r.cache.borrowed, cash := r.cache.cash } ∧
      (∃ u, guards.require_utilization_below_max env { c with borrowed := r.cache.borrowed }
        = ok u) ∧
      (∃ u, guards.require_within_entry_ceiling env r.cache = ok u) :=
  borrow_accounting_spec env entry c hsync hinv hdec
    (borrow_rescale_fits_of_ok env entry c hsync hinv hdec r h) r h

/-- The readable Borrow summary, now conditional only on reachable market
invariants and a successful extracted execution. -/
theorem borrow_summary_holds_nofit (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    0 < entry.action.amount.val ∧
    entry.action.position.scaled_amount.val < r.mutation.position.scaled_amount.val ∧
    r.mutation.actual_amount = entry.action.amount ∧
    IndexInRange r.mutation.market_index ∧ r.mutation.asset_decimals.val ≤ 18 :=
  borrow_summary_holds env entry c hsync hinv hdec
    (borrow_rescale_fits_of_ok env entry c hsync hinv hdec r h) r h

/-- INV-ACCT-11 for every successful Borrow execution, with no extra fit
hypothesis. -/
theorem borrow_keeps_ceiling_nofit (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    ValueCeil r.cache :=
  borrow_keeps_ceiling env entry c hsync hinv hdec
    (borrow_rescale_fits_of_ok env entry c hsync hinv hdec r h) r h

/-- Negative amounts fail at `load_leg` before synchronization or any market
mutation. -/
theorem borrow_rejects_negative_amount_first (env : Env) (entry : types.pool.PoolBorrowEntry)
    (negative : entry.action.amount.val < 0) :
    ops.borrow.accounting env entry = fail .assertionFailure := by
  unfold ops.borrow.accounting ops.load_leg validation.require_nonneg_amount
  have rejected : ¬ (entry.action.amount >= 0#i128) := by
    simp [IScalar.le_equiv]
    omega
  simp [rejected, massert]

/-- With a nonnegative amount, a negative incoming debt position is the next
first failure, still before synchronization or mutation. -/
theorem borrow_rejects_negative_position_first (env : Env) (entry : types.pool.PoolBorrowEntry)
    (amountNonnegative : 0 ≤ entry.action.amount.val)
    (positionNegative : entry.action.position.scaled_amount.val < 0) :
    ops.borrow.accounting env entry = fail .assertionFailure := by
  unfold ops.borrow.accounting ops.load_leg validation.require_nonneg_amount
  have amountAccepted : entry.action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionRejected : ¬ (entry.action.position.scaled_amount >= 0#i128) := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, positionRejected, massert]

/-- Once `load_leg` has succeeded, zero amount fails at Borrow's positive
amount guard before reserve, liquidation-buffer, scaling or share mutation. -/
theorem borrow_rejects_zero_amount_after_load (env : Env)
    (entry : types.pool.PoolBorrowEntry) (cache : market_cache.Cache)
    (position : math.fp.Ray)
    (zero : entry.action.amount.val = 0)
    (loaded : ops.load_leg env entry.action = ok (cache, position)) :
    ops.borrow.accounting env entry = fail .assertionFailure := by
  unfold ops.borrow.accounting
  simp only [loaded, bind_ok]
  unfold ops.borrow.mint_debt validation.require_positive_amount
  have rejected : ¬ (entry.action.amount > 0#i128) := by
    simp [IScalar.lt_equiv]
    omega
  simp [rejected, massert]

/-- With a positive amount but insufficient cash, reserve admission is the
first `mint_debt` failure.  No liquidation, scaling or share code runs. -/
theorem mint_debt_rejects_insufficient_reserves_first (env : Env)
    (cache : market_cache.Cache) (position : math.fp.Ray) (amount : Std.I128)
    (positive : 0 < amount.val) (insufficient : cache.cash.val < amount.val) :
    ops.borrow.mint_debt env cache position amount = fail .assertionFailure := by
  unfold ops.borrow.mint_debt validation.require_positive_amount
    market_cache.cash.Cache.require_reserves
  have amountAccepted : amount > 0#i128 := by
    simp [IScalar.lt_equiv]
    omega
  have reservesRejected : ¬ (cache.cash >= amount) := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, reservesRejected, massert]

/-- After positive-amount and reserve admission, `mint_debt` propagates the
liquidation-buffer failure unchanged.  Exact Soroban contract-error decoding
is deliberately left to the Wasm/Host refinement layer. -/
theorem mint_debt_propagates_liquidation_buffer_failure (env : Env)
    (cache : market_cache.Cache) (position : math.fp.Ray) (amount : Std.I128)
    (error : Error) (positive : 0 < amount.val) (reserved : amount.val ≤ cache.cash.val)
    (buffer : guards.require_liquidation_buffer env cache amount = fail error) :
    ops.borrow.mint_debt env cache position amount = fail error := by
  unfold ops.borrow.mint_debt validation.require_positive_amount
    market_cache.cash.Cache.require_reserves
  have amountAccepted : amount > 0#i128 := by
    simp [IScalar.lt_equiv]
    omega
  have reservesAccepted : cache.cash >= amount := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, reservesAccepted, massert, buffer]

/-- Negative control: the reviewed Borrow rounding predicate distinguishes
ceiling from floor on a concrete non-divisible numerator.  Replacing debt
mint ceiling rounding with floor invalidates this control. -/
theorem borrow_rounding_direction_negative_control :
    IsCeil 5 2 3 ∧ ¬ IsFloor 5 2 3 := by
  norm_num [IsCeil, IsFloor]

end PoolAeneas.Proofs
