import ControllerAeneas.Proofs.MulDiv

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs

namespace SourceBranches.ControllerRouterNext

private theorem subtraction_overflow (before after : I128)
    (outside : I128.max < before.val - after.val) :
    before - after = fail .integerOverflow := by
  change IScalar.tryMk .I128 (before.val - after.val) = fail .integerOverflow
  unfold IScalar.tryMk
  generalize deltaEq : before.val - after.val = delta at outside ⊢
  have represents := IScalar.tryMkOpt_eq .I128 delta
  cases narrowed : IScalar.tryMkOpt .I128 delta with
  | none => rfl
  | some value =>
    rw [narrowed] at represents
    have inRange : value.val ≤ I128.max := by
      have bounded := value.hBounds.2
      simp only [I128.max, I128.numBits, IScalarTy.numBits] at *
      omega
    rw [represents.1] at inRange
    omega

/-- After the router returns, the first balance assertion precedes signed
subtraction. The second assertion sees only a representable spend. Success
returns exactly the unused input, between zero and the authorized amount. -/
theorem remaining_router_input_exact (env : aeneas_soroban_shim.Env)
    (amount before after : I128) :
    let spent := before.val - after.val
    let result := router_input.remaining_router_input env amount before after
    if before.val < after.val then result = fail .assertionFailure
    else if I128.max < spent then result = fail .integerOverflow
    else if amount.val < spent then result = fail .assertionFailure
    else ∃ leftover, result = ok leftover ∧ leftover.val = amount.val - spent ∧
      0 ≤ leftover.val ∧ leftover.val ≤ amount.val := by
  dsimp only
  have zeroFits : I128.min ≤ (0 : Int) := by
    norm_num [I128.min, I128.numBits]
  by_cases increased : before.val < after.val
  · simp [router_input.remaining_router_input, IScalar.le_equiv, massert,
      increased, not_le.mpr increased]
  have decreased : after.val ≤ before.val := le_of_not_gt increased
  by_cases overflow : I128.max < before.val - after.val
  · simp [router_input.remaining_router_input, IScalar.le_equiv, massert,
      increased, decreased, overflow, subtraction_overflow before after overflow]
  have spendMin : I128.min ≤ before.val - after.val := by omega
  have spendMax : before.val - after.val ≤ I128.max := le_of_not_gt overflow
  obtain ⟨spent, spend, spentValue⟩ :=
    spec_imp_eq_ok (I128.sub_spec (x := before) (y := after) spendMin spendMax)
  by_cases overspent : amount.val < before.val - after.val
  · simp [router_input.remaining_router_input, IScalar.le_equiv, massert, increased,
      decreased, overflow, spend, spentValue, overspent, not_le.mpr overspent]
  have authorized : before.val - after.val ≤ amount.val := le_of_not_gt overspent
  have unusedMin : I128.min ≤ amount.val - spent.val := by omega
  have amountMax : amount.val ≤ I128.max := by
    have bounded := amount.hBounds.2
    simp only [I128.max, I128.numBits, IScalarTy.numBits] at *
    omega
  have unusedMax : amount.val - spent.val ≤ I128.max := by omega
  obtain ⟨leftover, refunded, leftoverValue⟩ :=
    spec_imp_eq_ok (I128.sub_spec (x := amount) (y := spent) unusedMin unusedMax)
  have low : 0 ≤ leftover.val := by omega
  have high : leftover.val ≤ amount.val := by omega
  simp only [ite_eq_right increased, ite_eq_right overflow, ite_eq_right overspent]
  refine ⟨leftover, ?_, by rw [leftoverValue, spentValue], low, high⟩
  simp [router_input.remaining_router_input, IScalar.le_equiv, massert,
    decreased, spend, spentValue, authorized, refunded]

/-- At the reached guard, any increase aborts before the subtraction. -/
def routerInputIncrease : Prop :=
  ∀ env (amount before after : I128), before.val < after.val →
    router_input.remaining_router_input env amount before after = fail .assertionFailure

theorem router_input_increase : routerInputIncrease := by
  intro env amount before after increased
  simpa [increased] using remaining_router_input_exact env amount before after

/-- With the balance increase excluded and the spend representable, spending
more than the authorized amount aborts before the unused-input subtraction. -/
def routerInputOverspend : Prop :=
  ∀ env (amount before after : I128), after.val ≤ before.val →
    before.val - after.val ≤ I128.max → amount.val < before.val - after.val →
    router_input.remaining_router_input env amount before after = fail .assertionFailure

theorem router_input_overspend : routerInputOverspend := by
  intro env amount before after decreased fits excessive
  simpa [not_lt.mpr decreased, not_lt.mpr fits, excessive] using
    remaining_router_input_exact env amount before after

end SourceBranches.ControllerRouterNext
