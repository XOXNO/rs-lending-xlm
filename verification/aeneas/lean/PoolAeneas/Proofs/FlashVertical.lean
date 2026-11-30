import PoolAeneas.Proofs.FlashTermsOutcome

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

namespace PoolAeneas.Proofs

/-- Readable source-level summary of the extracted flash-loan arithmetic and
    final fee booking.  This deliberately starts after the unextracted token
    payout, callback, and repayment-balance checks. -/
structure FlashVerticalSummary (market next : market_cache.Cache)
    (amount pre : Std.I128) (terms : ops.flash.FlashTerms) : Prop where
  feeExact :
    terms.fee.val = exactFlashFee amount.val market.params.flashloan_fee.val
  totalRepaymentExact :
    terms.total_repayment.val =
      amount.val + exactFlashFee amount.val market.params.flashloan_fee.val
  balanceAfterPayoutExact :
    terms.balance_after_payout.val = pre.val - amount.val
  balanceAfterRepaymentExact :
    terms.balance_after_repayment.val =
      pre.val + exactFlashFee amount.val market.params.flashloan_fee.val
  balanceConservation :
    terms.balance_after_payout.val + terms.total_repayment.val =
      terms.balance_after_repayment.val
  bookedSharesNonnegative :
    0 ≤ flashShareFloor market
      (exactFlashFee amount.val market.params.flashloan_fee.val)
  cashExact :
    next.cash.val =
      market.cash.val + exactFlashFee amount.val market.params.flashloan_fee.val
  revenueExact :
    next.revenue.val = market.revenue.val +
      flashShareFloor market
        (exactFlashFee amount.val market.params.flashloan_fee.val)
  suppliedExact :
    next.supplied.val = market.supplied.val +
      flashShareFloor market
        (exactFlashFee amount.val market.params.flashloan_fee.val)
  borrowedUnchanged : next.borrowed = market.borrowed
  supplyIndexUnchanged : next.supply_index = market.supply_index
  borrowIndexUnchanged : next.borrow_index = market.borrow_index
  shareRemainderNonnegative :
    0 ≤ exactFlashFee amount.val market.params.flashloan_fee.val *
        10^(27 - market.params.asset_decimals.val) * 10^27 -
      flashShareFloor market
          (exactFlashFee amount.val market.params.flashloan_fee.val) *
        market.supply_index.val
  shareRemainderBelowIndex :
    exactFlashFee amount.val market.params.flashloan_fee.val *
        10^(27 - market.params.asset_decimals.val) * 10^27 -
      flashShareFloor market
          (exactFlashFee amount.val market.params.flashloan_fee.val) *
        market.supply_index.val < market.supply_index.val
  supplyEntryFits : EntryFits next.supplied.val next.supply_index.val
  borrowEntryFits : EntryFits next.borrowed.val next.borrow_index.val
  invariant : PoolInv next
  valueCeiling : ValueCeil next
  frame :
    next = { market with
      cash := next.cash, revenue := next.revenue, supplied := next.supplied }

/-- Complete source-level success summary for the extracted flash terms and
    finalization functions.  The theorem is generic over every valid market,
    positive principal, and successful extracted execution. -/
theorem flash_terms_finalize_vertical_spec (env : Env)
    (market next : market_cache.Cache) (amount pre : Std.I128)
    (terms : ops.flash.FlashTerms) (marketValid : PoolInv market)
    (params : ParamsOk market) (positive : 0 < amount.val)
    (computed :
      ops.flash.terms env amount market.params.flashloan_fee pre = ok terms)
    (finalized : ops.flash.finalize env market terms.fee = ok next) :
    FlashVerticalSummary market next amount pre terms := by
  have termsOutcome := flash_terms_exact_or_overflow env amount
    market.params.flashloan_fee pre positive (by have := params.2; omega)
  dsimp only at termsOutcome
  rw [computed] at termsOutcome
  split at termsOutcome
  · exact (fail_not_ok termsOutcome.symm).elim
  split at termsOutcome
  · exact (fail_not_ok termsOutcome.symm).elim
  split at termsOutcome
  · exact (fail_not_ok termsOutcome.symm).elim
  obtain ⟨actual, found, feeExact, totalExact, payoutExact, repaymentExact,
    conservation⟩ := termsOutcome
  have actualEq : actual = terms := by
    exact (ok.injEq.mp found).symm
  subst actual
  have finalizedSummary := flash_finalize_from_terms_exact env market next
    amount pre terms marketValid params positive computed finalized
  dsimp only at finalizedSummary
  obtain ⟨finalFeeExact, sharesNonnegative, cashExact, revenueExact,
    suppliedExact, remainderNonnegative, remainderBelowIndex, supplyFits,
    borrowFits, invariant, frame⟩ := finalizedSummary
  have borrowedUnchanged : next.borrowed = market.borrowed := by
    have h := congrArg (fun c : market_cache.Cache => c.borrowed) frame
    simpa using h
  have supplyIndexUnchanged : next.supply_index = market.supply_index := by
    have h := congrArg (fun c : market_cache.Cache => c.supply_index) frame
    simpa using h
  have borrowIndexUnchanged : next.borrow_index = market.borrow_index := by
    have h := congrArg (fun c : market_cache.Cache => c.borrow_index) frame
    simpa using h
  have valueCeiling : ValueCeil next :=
    ⟨ValueWithin.of_entryFits supplyFits, ValueWithin.of_entryFits borrowFits⟩
  exact {
    feeExact := finalFeeExact
    totalRepaymentExact := by simpa only [finalFeeExact] using totalExact
    balanceAfterPayoutExact := payoutExact
    balanceAfterRepaymentExact := by
      simpa only [finalFeeExact] using repaymentExact
    balanceConservation := conservation
    bookedSharesNonnegative := sharesNonnegative
    cashExact := cashExact
    revenueExact := revenueExact
    suppliedExact := suppliedExact
    borrowedUnchanged := borrowedUnchanged
    supplyIndexUnchanged := supplyIndexUnchanged
    borrowIndexUnchanged := borrowIndexUnchanged
    shareRemainderNonnegative := remainderNonnegative
    shareRemainderBelowIndex := remainderBelowIndex
    supplyEntryFits := supplyFits
    borrowEntryFits := borrowFits
    invariant := invariant
    valueCeiling := valueCeiling
    frame := frame
  }

/-- A positive principal and positive admitted fee rate cannot silently become
    a zero-fee loan in the extracted terms calculation. -/
theorem flash_positive_rate_charges_positive_fee (env : Env)
    (amount : Std.I128) (bps : Std.U32) (pre : Std.I128)
    (terms : ops.flash.FlashTerms) (positiveAmount : 0 < amount.val)
    (positiveRate : 0 < bps.val) (admittedRate : bps.val ≤ 10000)
    (computed : ops.flash.terms env amount bps pre = ok terms) :
    0 < terms.fee.val := by
  have outcome := flash_terms_exact_or_overflow env amount bps pre
    positiveAmount admittedRate
  dsimp only at outcome
  rw [computed] at outcome
  split at outcome
  · exact (fail_not_ok outcome.symm).elim
  split at outcome
  · exact (fail_not_ok outcome.symm).elim
  split at outcome
  · exact (fail_not_ok outcome.symm).elim
  obtain ⟨actual, found, feeExact, _⟩ := outcome
  have actualEq : actual = terms := by exact (ok.injEq.mp found).symm
  subst actual
  rw [feeExact, exactFlashFee]
  simp only [positiveRate, ↓reduceIte]
  exact lt_of_lt_of_le (by norm_num) (le_max_left _ _)

/-- A zero fee rate remains exactly zero; the minimum-one rule applies only
    to a positive configured rate. -/
theorem flash_zero_rate_stays_zero (env : Env)
    (amount : Std.I128) (bps : Std.U32) (pre : Std.I128)
    (terms : ops.flash.FlashTerms) (positiveAmount : 0 < amount.val)
    (zeroRate : bps.val = 0)
    (computed : ops.flash.terms env amount bps pre = ok terms) :
    terms.fee.val = 0 ∧ terms.total_repayment.val = amount.val ∧
      terms.balance_after_repayment.val = pre.val := by
  have outcome := flash_terms_exact_or_overflow env amount bps pre
    positiveAmount (by omega)
  dsimp only at outcome
  rw [computed] at outcome
  split at outcome
  · exact (fail_not_ok outcome.symm).elim
  split at outcome
  · exact (fail_not_ok outcome.symm).elim
  split at outcome
  · exact (fail_not_ok outcome.symm).elim
  obtain ⟨actual, found, feeExact, totalExact, _, repaymentExact, _⟩ := outcome
  have actualEq : actual = terms := by exact (ok.injEq.mp found).symm
  subst actual
  have feeZero : exactFlashFee amount.val bps.val = 0 := by
    rw [exactFlashFee, zeroRate]
    norm_num
  exact ⟨by rw [feeExact, feeZero], by rw [totalExact, feeZero, add_zero],
    by rw [repaymentExact, feeZero, add_zero]⟩

end PoolAeneas.Proofs
