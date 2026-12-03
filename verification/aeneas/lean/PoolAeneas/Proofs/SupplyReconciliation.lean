import PoolAeneas.Proofs.Reconciliation
import PoolAeneas.Proofs.SupplyVertical

namespace PoolAeneas.Proofs

open pool_aeneas PoolAeneas.Reconciliation

/-- Posting the returned Supply mutation and its exact spoke increment
preserves the three share books after the market has accrued. The Controller
writeback must establish that these are the rows and usage it commits. -/
theorem supply_reconciles_one_position
    {env entry before after result minted}
    (accounting : SupplyAccountingSummary env entry before after result minted)
    (spoke : Nat) (debt : Int) (otherRows : List Position)
    (supplyUsage debtUsage : Nat → Int)
    (reconciled : Reconciles
      (otherRows ++ [⟨spoke, entry.action.position.scaled_amount.val, debt⟩])
      ⟨before.supplied.val, before.revenue.val, before.borrowed.val⟩ supplyUsage debtUsage) :
    Reconciles
      (otherRows ++ [⟨spoke, result.1.position.scaled_amount.val, debt⟩])
      ⟨after.supplied.val, after.revenue.val, after.borrowed.val⟩
      (fun key => if key = spoke then supplyUsage key + minted else supplyUsage key)
      debtUsage := by
  have revenue : after.revenue = before.revenue := by rw [accounting.frame]
  have borrowed : after.borrowed = before.borrowed := by rw [accounting.frame]
  apply replacement_preserves_reconciliation _ _ _ _ otherRows
    [⟨spoke, entry.action.position.scaled_amount.val, debt⟩]
    [⟨spoke, result.1.position.scaled_amount.val, debt⟩] supplyUsage debtUsage
  · exact List.Perm.refl _
  · exact List.Perm.refl _
  · exact reconciled
  · simpa [accountSupply, revenue] using accounting.positionPoolConservation.symm
  · simp [accountDebt, borrowed]
  · intro key
    by_cases selected : key = spoke
    · subst key
      simp [accountSupply, forSpoke, accounting.positionExact]
    · simp [accountSupply, forSpoke, selected, Ne.symm selected]
  · intro key
    by_cases selected : spoke = key <;> simp [accountDebt, forSpoke, selected]

end PoolAeneas.Proofs
