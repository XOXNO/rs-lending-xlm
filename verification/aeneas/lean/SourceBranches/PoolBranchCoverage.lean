import PoolAeneas.Proofs.Cash
import SourceBranches.PoolOwnerAdmission

open Aeneas Aeneas.Std Result pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolBranchCoverage

/-- The shared payout or refund helper rejects a negative amount before
reading the sender, skips a zero transfer, and otherwise returns the exact
SEP-41 result for this market, sender, recipient and amount. -/
theorem transfer_outcome (cache : market_cache.Cache)
    (recipient : aeneas_pool_shim.Address) (amount : I128) :
    market_cache.cash.Cache.transfer_out cache recipient amount =
      if amount.val < 0 then fail .assertionFailure
      else if amount = 0#i128 then ok ()
      else (do
        let sender ← cache.env.currentContract
        cache.env.transferToken cache.params.asset_id sender recipient amount) := by
  by_cases negative : amount.val < 0
  · have rejected : ¬ (0#i128 ≤ amount) := by
      simp only [IScalar.le_equiv, IScalar.ofInt_val_eq]
      omega
    simp [market_cache.cash.Cache.transfer_out, validation.require_nonneg_amount,
      rejected, negative, massert]
  · obtain ⟨⟨⟩, validated⟩ :=
      (require_nonneg_amount_iff cache.env amount).mpr (le_of_not_gt negative)
    by_cases zero : amount = 0#i128
    · unfold market_cache.cash.Cache.transfer_out
      rw [validated]
      simp [zero]
    · simp [market_cache.cash.Cache.transfer_out, validated, negative, zero,
        aeneas_pool_shim.token.Client.new, aeneas_pool_shim.Env.current_contract_address,
        aeneas_pool_shim.token.Client.transfer]

/-- At the reached nonzero outbound leg, a failure returned by the typed
token adapter stops the continuation and propagates the same error. -/
def tokenFailure : Prop :=
  ∀ (cache : market_cache.Cache) recipient (amount : I128) sender error
    (continueWith : Result Unit),
    0 < amount.val → cache.env.currentContract = ok sender →
    cache.env.transferToken cache.params.asset_id sender recipient amount = fail error →
    (do
      market_cache.cash.Cache.transfer_out cache recipient amount
      continueWith) = fail error

theorem token_failure : tokenFailure := by
  intro cache recipient amount sender error continueWith positive readSender rejected
  have nonzero : amount ≠ 0#i128 := fun zero => by simp [zero] at positive
  simp [transfer_outcome, not_lt_of_ge positive.le, nonzero, readSender, rejected]

/-- At a nonzero revenue payout, the second decoded owner read comes before
the transfer. It rejects an absent owner. A successful entry authorization
and the same typed storage observation rule out that absent result. -/
def revenuePayoutOwner : Prop :=
  ∀ env (continueWith : aeneas_pool_shim.Address → Result Unit),
    (env.owner = ok none →
      (do
        let owner ← ownable.get_owner env
        match owner with
        | none => fail .panic
        | some recipient => continueWith recipient) = fail .panic) ∧
    ∀ owner, ownable.enforce_owner_auth env = ok owner →
      ownable.get_owner env = ok (some owner)

theorem revenue_payout_owner : revenuePayoutOwner := by
  intro env continueWith
  have read := (PoolOwnerAdmission.owner_prelude env).1
  constructor
  · intro missing
    simp [read, missing]
  · intro owner authorized
    unfold ownable.enforce_owner_auth at authorized
    obtain ⟨observed, found, allowed⟩ := bind_eq_ok authorized
    cases observed with
    | none => simp at allowed
    | some recipient =>
      obtain ⟨_, _, allowed⟩ := bind_eq_ok allowed
      rw [← Result.ok_injective allowed]
      exact found

end SourceBranches.PoolBranchCoverage
