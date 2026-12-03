import ControllerAeneas.Proofs.PositionLimits

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs.PositionLimits

namespace SourceBranches.ControllerPositionLimits

/-- A request that adds at least one distinct new slot, with a
representable total above the configured limit, rejects in entry
validation before isolation or market permission checks. -/
def newSlotsExceedLimit : Prop :=
  ∀ env account side rows cache limits,
    let held := heldKeys account side
    let added := freshCount held [] (rows.map Prod.fst)
    storage.get_position_limits env = ok limits →
    held.length < 2 ^ 32 → rows.length < 2 ^ 32 →
    0 < added → held.length + added < 2 ^ 32 →
    (limitFor limits side).val < held.length + added →
    risk.validation.validate_bulk_position_limits env account side rows = fail .assertionFailure ∧
      positions.validate_position_entry_gates env account rows cache side = fail .assertionFailure

theorem new_slots_exceed_limit : newSlotsExceedLimit := by
  intro env account side rows cache limits
  dsimp only
  intro observed heldFits batchFits new totalFits above
  have rejects : risk.validation.validate_bulk_position_limits env account side rows = fail .assertionFailure := by
    rw [position_limits_exact observed heldFits batchFits, limitDecision, slotLimitOutcome,
      ite_eq_right (Nat.ne_of_gt new), ite_eq_right (Nat.not_le_of_lt totalFits), ite_eq_left above]
  exact ⟨rejects, by simp [positions.validate_position_entry_gates, rejects]⟩

end SourceBranches.ControllerPositionLimits
