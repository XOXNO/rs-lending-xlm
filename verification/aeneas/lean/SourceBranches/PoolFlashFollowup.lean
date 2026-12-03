import PoolAeneas.Proofs.FlashVertical
import PoolAeneas.Proofs.SupplyBatch

open Aeneas Aeneas.Std Result
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolFlashFollowup

/-- The typed market read and the domain preserved by accrual. Loading
errors have separate registered branches. -/
structure LoadedMarket (env : Env) (key : types.pool.HubAssetKey)
    (initial : market_cache.Cache) : Prop where
  read : market_cache.Cache.load env key = ok initial
  invariant : PoolInv initial
  model : PoolAeneas.RatesProofs.ValidRateModel initial.params
  params : ParamsOk initial

private theorem prepare_after_load {env key initial amount}
    (loaded : LoadedMarket env key initial) :
    ∃ market, PoolInv market ∧ ParamsOk market ∧
      ops.flash.prepare env key amount = (do
        massert (0 < amount.val)
        massert market.params.is_flashloanable
        massert (amount.val ≤ market.cash.val)
        ok market) := by
  obtain ⟨market, synced, invariant, _, params, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env key initial loaded.read loaded.invariant loaded.model)
  refine ⟨market, invariant, ?_, ?_⟩
  · unfold ParamsOk at *
    rw [params]
    exact loaded.params
  · simp [ops.flash.prepare, validation.require_positive_amount, ops.renewed_market,
      renew_instance_eq, synced, market_cache.Cache.impl.params,
      market_cache.cash.Cache.require_reserves, IScalar.lt_equiv, IScalar.le_equiv]

private theorem prepared_market {env key initial amount market}
    (loaded : LoadedMarket env key initial)
    (prepared : ops.flash.prepare env key amount = ok market) :
    PoolInv market ∧ ParamsOk market ∧ 0 < amount.val ∧ market.params.is_flashloanable = true ∧
      amount.val ≤ market.cash.val := by
  obtain ⟨actual, invariant, params, outcome⟩ := prepare_after_load (amount := amount) loaded
  rw [outcome] at prepared
  have positive : 0 < amount.val := by
    by_contra invalid
    simp [invalid, massert] at prepared
  have enabled : actual.params.is_flashloanable = true := by
    by_contra disabled
    simp [positive, disabled, massert] at prepared
  have reserves : amount.val ≤ actual.cash.val := by
    by_contra insufficient
    simp [positive, enabled, insufficient, massert] at prepared
  simp only [positive, enabled, reserves, massert, ↓reduceIte, bind_ok, ok.injEq] at prepared
  subst market
  exact ⟨invariant, params, positive, enabled, reserves⟩

/-- For an admitted market, returned terms and finalization preserve the
exact principal/fee equations and establish the updated market invariant.
The host transfer, callback, and repayment checks sit between these
generated arithmetic phases. -/
def loanAccounting : Prop :=
  ∀ env key initial market next amount pre terms,
    LoadedMarket env key initial →
    ops.flash.prepare env key amount = ok market →
    ops.flash.terms env amount market.params.flashloan_fee pre = ok terms →
    ops.flash.finalize env market terms.fee = ok next →
    0 < amount.val ∧ market.params.is_flashloanable = true ∧ amount.val ≤ market.cash.val ∧
    FlashVerticalSummary market next amount pre terms ∧
    ops.flash.book_fee market terms.fee = ok next ∧
    guards.require_within_entry_ceiling env next = ok () ∧
    ops.flash.finalize env market terms.fee = (do
      let snapshot ← market_cache.Cache.commit next
      events.emit_market_state env snapshot
      ok next)

theorem loan_accounting : loanAccounting := by
  intro env key initial market next amount pre terms loaded prepared computed finalized
  obtain ⟨invariant, params, positive, enabled, reserves⟩ := prepared_market loaded prepared
  refine ⟨positive, enabled, reserves,
    flash_terms_finalize_vertical_spec env market next amount pre terms invariant params
      positive computed finalized, ?_⟩
  have tail := finalized
  unfold ops.flash.finalize at tail
  obtain ⟨booked, booking, tail⟩ := bind_eq_ok tail
  obtain ⟨unit, ceiling, tail⟩ := bind_eq_ok tail
  cases unit
  simp only [commit_eq, events.emit_market_state, bind_ok, ok.injEq] at tail
  subst booked
  exact ⟨booking, ceiling, by simp only [ops.flash.finalize, booking, ceiling, bind_ok]⟩

/-- A reached terms overflow, in source order. The previous checked
operations must fit before a later case can be the first failure. -/
def TermsOverflow (amount pre : I128) (bps : U32) : Prop :=
  let fee := exactFlashFee amount.val bps.val
  ¬ FitsFlashI128 (amount.val + fee) ∨
    (FitsFlashI128 (amount.val + fee) ∧ ¬ FitsFlashI128 (pre.val - amount.val)) ∨
    (FitsFlashI128 (amount.val + fee) ∧ FitsFlashI128 (pre.val - amount.val) ∧
      ¬ FitsFlashI128 (pre.val + fee))

/-- At finalization the rescale precedes the cash credit. In-domain revenue
share booking is total, and the later market ceiling fails by assertion. -/
def BookingOverflow (market : market_cache.Cache) (fee : I128) : Prop :=
  let scaled := fee.val * 10^(27 - market.params.asset_decimals.val)
  2^127 ≤ scaled ∨ (scaled < 2^127 ∧ 2^127 ≤ market.cash.val + fee.val)

private theorem terms_panic_iff (env : Env) (amount pre : I128) (bps : U32)
    (positive : 0 < amount.val) (rate : bps.val ≤ 10000) :
    ops.flash.terms env amount bps pre = fail .panic ↔ TermsOverflow amount pre bps := by
  have exactTerms := flash_terms_exact_or_overflow env amount bps pre positive rate
  unfold TermsOverflow
  dsimp only at exactTerms ⊢
  split at exactTerms
  · rename_i failed
    simp [exactTerms, failed]
  split at exactTerms
  · rename_i firstFit failed
    simp [exactTerms, not_not.mp firstFit, failed]
  split at exactTerms
  · rename_i firstFit secondFit failed
    simp [exactTerms, not_not.mp firstFit, not_not.mp secondFit, failed]
  · rename_i firstFit secondFit thirdFit
    obtain ⟨terms, returned, _⟩ := exactTerms
    simp [returned, firstFit, secondFit, thirdFit]

private theorem finalize_panic_iff (env : Env) (market : market_cache.Cache) (fee : I128)
    (valid : PoolInv market) (params : ParamsOk market) (feeNonnegative : 0 ≤ fee.val) :
    ops.flash.finalize env market fee = fail .panic ↔ BookingOverflow market fee := by
  have exactBooking := flash_book_fee_exact_or_overflow market fee valid.shares valid.si_pos
    feeNonnegative (by have := params.1; omega)
  unfold BookingOverflow
  dsimp only at exactBooking ⊢
  split at exactBooking
  · rename_i rescale
    simp [ops.flash.finalize, exactBooking]
    exact Or.inl (by omega)
  split at exactBooking
  · rename_i rescaleFits cash
    simp [ops.flash.finalize, exactBooking]
    exact Or.inr ⟨by omega, by omega⟩
  · rename_i rescaleFits cashFits
    obtain ⟨next, booked, shares, _, _, _, _, frame⟩ := exactBooking
    have supplyIndex : 0 ≤ next.supply_index.val := by rw [frame]; exact valid.si_pos.le
    have borrowIndex : 0 ≤ next.borrow_index.val := by rw [frame]; exact valid.bi_pos.le
    have ceiling := require_within_entry_ceiling_outcome env next (shares.1.trans shares.2.1)
      supplyIndex shares.2.2 borrowIndex
    by_cases fits : EntryFits next.supplied.val next.supply_index.val ∧
        EntryFits next.borrowed.val next.borrow_index.val
    · simp [ops.flash.finalize, booked, ceiling, fits, massert, commit_eq,
        events.emit_market_state]
      omega
    · simp [ops.flash.finalize, booked, ceiling, fits, massert]
      omega

/-- All generated flash-loan arithmetic after a successful typed market
load. Synchronization is total. Terms classify each checked pre-transfer
operation, and finalization classifies each checked fee operation once the
same terms have returned and the host proceeds to settlement. -/
def loanCheckedMath : Prop :=
  ∀ env key initial market amount pre,
    LoadedMarket env key initial →
    ops.flash.prepare env key amount ≠ fail .panic ∧
    (ops.flash.prepare env key amount = ok market →
      (ops.flash.terms env amount market.params.flashloan_fee pre = fail .panic ↔
        TermsOverflow amount pre market.params.flashloan_fee) ∧
      ∀ terms, ops.flash.terms env amount market.params.flashloan_fee pre = ok terms →
        (ops.flash.finalize env market terms.fee = fail .panic ↔
          BookingOverflow market terms.fee))

theorem loan_checked_math : loanCheckedMath := by
  intro env key initial market amount pre loaded
  constructor
  · obtain ⟨actual, _, _, outcome⟩ := prepare_after_load (amount := amount) loaded
    rw [outcome]
    by_cases positive : 0 < amount.val <;>
      by_cases enabled : actual.params.is_flashloanable = true <;>
      by_cases reserves : amount.val ≤ actual.cash.val <;>
      simp [positive, enabled, reserves, massert]
  · intro prepared
    obtain ⟨valid, params, positive, _, _⟩ := prepared_market loaded prepared
    have rate : market.params.flashloan_fee.val ≤ 10000 := by have := params.2; omega
    refine ⟨terms_panic_iff env amount pre market.params.flashloan_fee positive rate, ?_⟩
    intro terms returned
    have outcome := flash_terms_exact_or_overflow env amount market.params.flashloan_fee pre
      positive rate
    dsimp only at outcome
    rw [returned] at outcome
    split at outcome
    · exact (ok_not_fail outcome).elim
    split at outcome
    · exact (ok_not_fail outcome).elim
    split at outcome
    · exact (ok_not_fail outcome).elim
    obtain ⟨computed, exact, feeValue, _⟩ := outcome
    have computedEq : computed = terms := (ok.injEq.mp exact).symm
    subst computed
    obtain ⟨_, fee, _, _, exactFee, feeNonnegative, _⟩ :=
      flash_fee_returns_exact env amount market.params.flashloan_fee positive rate
    apply finalize_panic_iff env market terms.fee valid params
    rwa [feeValue, ← exactFee]

end SourceBranches.PoolFlashFollowup
