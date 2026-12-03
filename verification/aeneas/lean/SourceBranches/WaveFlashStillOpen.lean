import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveFlashStillOpen

open aeneas_soroban_shim

/-- On the typed account at either call site, the open-position guard checks
for any borrowing, then for debt in its declared market, then for positive
scaled debt and a nonempty supply side. -/
theorem flash_still_open_exact (env : Env) (account : types.Account)
    (debt : types.HubAssetKey) :
    flash_still_open.require_flash_position_still_open env account debt =
      (if (account.borrow_positions : List _).isEmpty then fail .assertionFailure
      else do
        let position ← Map.get account.borrow_positions debt
        match position with
        | none => fail .panic
        | some position =>
          massert (0 < position.scaled_amount.val ∧
            (account.supply_positions : List _).isEmpty = false)) := by
  have cloned : types.HubAssetKey.Insts.CoreCloneClone.clone debt = ok debt := by
    cases debt
    simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
      core.clone.impls.CloneU32.clone, Address.Insts.CoreCloneClone.clone]
  cases supply : (account.supply_positions : List _).isEmpty <;>
    cases borrow : (account.borrow_positions : List _).isEmpty <;>
    simp [flash_still_open.require_flash_position_still_open, types.Account.is_empty,
      types.Account.debt_free, Map.is_empty, supply, borrow, cloned, massert]
  all_goals
    congr 1
    funext position
    cases position with
    | none => rfl
    | some position => by_cases positive : 0 < position.scaled_amount.val <;> simp [positive]

/-- The nonempty borrow map passes the initial guard, and a missing slot for
the declared market fails at the generated explicit panic. -/
def flashDebtMissing : Prop :=
  ∀ env account debt,
    (account.borrow_positions : List _).isEmpty = false →
    Map.get account.borrow_positions debt = ok none →
    flash_still_open.require_flash_position_still_open env account debt = fail .panic

theorem flash_debt_missing : flashDebtMissing := by
  intro env account debt hasBorrow missing
  simp [flash_still_open_exact, hasBorrow, missing]

/-- With borrowing and a decoded debt slot, the final assertion rejects
nonpositive scaled debt or an empty supply map. -/
def flashDebtOrCollateralEmpty : Prop :=
  ∀ env account debt position,
    (account.borrow_positions : List _).isEmpty = false →
    Map.get account.borrow_positions debt = ok (some position) →
    position.scaled_amount.val ≤ 0 ∨ (account.supply_positions : List _).isEmpty = true →
    flash_still_open.require_flash_position_still_open env account debt = fail .assertionFailure

theorem flash_debt_or_collateral_empty : flashDebtOrCollateralEmpty := by
  intro env account debt position hasBorrow found closed
  rcases closed with nonpositive | noSupply
  · have rejects : ¬ 0 < position.scaled_amount.val := by omega
    simp [flash_still_open_exact, hasBorrow, found, rejects, massert]
  · simp [flash_still_open_exact, hasBorrow, found, noSupply, massert]

/-- An empty borrow map reaches the initial assertion, before the market
lookup can run. This applies also to fully empty accounts. -/
def flashEmptyOrDebtFree : Prop :=
  ∀ env account debt,
    (account.borrow_positions : List _).isEmpty = true →
    flash_still_open.require_flash_position_still_open env account debt = fail .assertionFailure

theorem flash_empty_or_debt_free : flashEmptyOrDebtFree := by
  intro env account debt noBorrow
  simp [flash_still_open_exact, noBorrow]

end SourceBranches.WaveFlashStillOpen
