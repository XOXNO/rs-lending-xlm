import PoolAeneas.Proofs.Guards

open Aeneas Aeneas.Std Result
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.FlashLoan

/-- Once fee booking returns, the entry ceiling is checked on that actual
booked market before committing or emitting the updated market state. -/
def loanMarketCeiling : Prop :=
  ∀ env (before booked : market_cache.Cache) fee,
    ops.flash.book_fee before fee = ok booked →
    0 ≤ booked.supplied.val → 0 ≤ booked.supply_index.val →
    0 ≤ booked.borrowed.val → 0 ≤ booked.borrow_index.val →
    ¬ (EntryFits booked.supplied.val booked.supply_index.val ∧
      EntryFits booked.borrowed.val booked.borrow_index.val) →
    ops.flash.finalize env before fee = fail .assertionFailure

theorem loan_market_ceiling : loanMarketCeiling := by
  intro env before booked fee bookedOk supply supplyIndex debt debtIndex tooHigh
  simp [ops.flash.finalize, bookedOk, massert, tooHigh,
    require_within_entry_ceiling_outcome env booked supply supplyIndex debt debtIndex]

end SourceBranches.FlashLoan
