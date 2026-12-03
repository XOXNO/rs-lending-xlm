import PoolAeneas.Proofs.Legs

open Aeneas Aeneas.Std Result pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolBorrowPayout

private theorem positive_transfer_out (market : market_cache.Cache)
    (recipient : aeneas_pool_shim.Address) (amount : I128) (positive : 0 < amount.val) :
    market_cache.cash.Cache.transfer_out market recipient amount = (do
      let sender ← market.env.currentContract
      market.env.transferToken market.params.asset_id sender recipient amount) := by
  have nonzero : amount ≠ 0#i128 := by
    intro zero
    rw [zero] at positive
    norm_num at positive
  simp [market_cache.cash.Cache.transfer_out, validation.require_nonneg_amount,
    positive.le, nonzero, massert, aeneas_pool_shim.token.Client.new,
    aeneas_pool_shim.Env.current_contract_address, aeneas_pool_shim.token.Client.transfer]

private theorem accounted_amount {env entry outcome}
    (ran : ops.borrow.accounting env entry = ok outcome) :
    outcome.mutation.actual_amount = entry.action.amount ∧ 0 < entry.action.amount.val := by
  unfold ops.borrow.accounting at ran
  obtain ⟨⟨market, position⟩, _, ran⟩ := bind_eq_ok ran
  obtain ⟨⟨_, _⟩, minted, ran⟩ := bind_eq_ok ran
  obtain ⟨_, _, ran⟩ := bind_eq_ok ran
  unfold ops.borrow.mint_debt at minted
  obtain ⟨_, positive, _⟩ := bind_eq_ok minted
  simp only [commit_eq, position_mutation_eq, bind_ok, ok.injEq] at ran
  rw [← ran]
  exact ⟨rfl, positive_of_ok _ _ _ positive⟩

/-- A reached Borrow leg transfers the exact accounted principal using the
cached asset and current Pool address, and returns both accounting outputs
only after the typed token transfer returns. -/
theorem borrow_payout_order {env recipient entry outcome}
    (accounted : ops.borrow.accounting env entry = ok outcome) :
    ops.borrow.apply env recipient entry = (do
      let sender ← outcome.cache.env.currentContract
      outcome.cache.env.transferToken outcome.cache.params.asset_id sender recipient entry.action.amount
      ok (outcome.mutation, outcome.snapshot)) := by
  obtain ⟨amount, positive⟩ := accounted_amount accounted
  simp [ops.borrow.apply, accounted, amount, positive_transfer_out _ _ _ positive, Std.bind_assoc]

/-- Accounting rejection propagates directly, before reaching the token
operation. -/
theorem borrow_accounting_failure_precedes_token {env recipient entry error}
    (rejected : ops.borrow.accounting env entry = fail error) :
    ops.borrow.apply env recipient entry = fail error := by
  simp [ops.borrow.apply, rejected]

/-- A typed transfer failure at the reached token boundary aborts the same
source leg. The observation identifies its asset, sender, recipient and
principal individually. -/
def borrowTokenFailure : Prop :=
  ∀ env recipient entry outcome sender error,
    ops.borrow.accounting env entry = ok outcome →
    outcome.cache.env.currentContract = ok sender →
    outcome.cache.env.transferToken outcome.cache.params.asset_id sender recipient
      entry.action.amount = fail error →
    market_cache.cash.Cache.transfer_out outcome.cache recipient entry.action.amount = fail error ∧
    ops.borrow.apply env recipient entry = fail error

theorem borrow_token_failure : borrowTokenFailure := by
  intro env recipient entry outcome sender error accounted senderRead rejected
  have positive := (accounted_amount accounted).2
  exact ⟨by simp [positive_transfer_out _ _ _ positive, senderRead, rejected],
    by simp [borrow_payout_order accounted, senderRead, rejected]⟩

end SourceBranches.PoolBorrowPayout
