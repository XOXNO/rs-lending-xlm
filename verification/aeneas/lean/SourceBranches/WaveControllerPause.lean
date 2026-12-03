import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerPause

/- The generated public wrappers bind the same pause operation before dispatch.
   A rejected pause check is propagated for every typed argument. -/

def borrowPaused : Prop :=
  ∀ env caller id borrows recipient error,
    pausable.when_not_paused env = fail error →
    paused_entry.borrow env caller id borrows recipient = fail error

theorem borrow_paused : borrowPaused := by
  intro env caller id borrows recipient error paused
  simp [paused_entry.borrow, paused]

def flashLoanPaused : Prop :=
  ∀ env caller asset amount receiver data error,
    pausable.when_not_paused env = fail error →
    paused_entry.flash_loan env caller asset amount receiver data = fail error

theorem flash_loan_paused : flashLoanPaused := by
  intro env caller asset amount receiver data error paused
  simp [paused_entry.flash_loan, paused]

def flashPositionPaused : Prop :=
  ∀ env caller id spoke mode debt amount receiver data collateral refunds error,
    pausable.when_not_paused env = fail error →
    paused_entry.flash_position env caller id spoke mode debt amount receiver data collateral refunds = fail error

theorem flash_position_paused : flashPositionPaused := by
  intro env caller id spoke mode debt amount receiver data collateral refunds error paused
  simp [paused_entry.flash_position, paused]

def multiplyPaused : Prop :=
  ∀ env caller id spoke collateral amount debt mode swap payment convert error,
    pausable.when_not_paused env = fail error →
    paused_entry.multiply env caller id spoke collateral amount debt mode swap payment convert = fail error

theorem multiply_paused : multiplyPaused := by
  intro env caller id spoke collateral amount debt mode swap payment convert error paused
  simp [paused_entry.multiply, paused]

def swapDebtPaused : Prop :=
  ∀ env caller id existing amount newDebt swap error,
    pausable.when_not_paused env = fail error →
    paused_entry.swap_debt env caller id existing amount newDebt swap = fail error

theorem swap_debt_paused : swapDebtPaused := by
  intro env caller id existing amount newDebt swap error paused
  simp [paused_entry.swap_debt, paused]

def swapCollateralPaused : Prop :=
  ∀ env caller id current amount newCollateral swap error,
    pausable.when_not_paused env = fail error →
    paused_entry.swap_collateral env caller id current amount newCollateral swap = fail error

theorem swap_collateral_paused : swapCollateralPaused := by
  intro env caller id current amount newCollateral swap error paused
  simp [paused_entry.swap_collateral, paused]

def repayDebtWithCollateralPaused : Prop :=
  ∀ env caller id collateral collateralAmount debt swap close error,
    pausable.when_not_paused env = fail error →
    paused_entry.repay_debt_with_collateral env caller id collateral collateralAmount debt swap close = fail error

theorem repay_debt_with_collateral_paused : repayDebtWithCollateralPaused := by
  intro env caller id collateral collateralAmount debt swap close error paused
  simp [paused_entry.repay_debt_with_collateral, paused]

def migrateFromBlendPaused : Prop :=
  ∀ env caller id spoke hub blendPool collateral supply debt error,
    pausable.when_not_paused env = fail error →
    paused_entry.migrate_from_blend env caller id spoke hub blendPool collateral supply debt = fail error

theorem migrate_from_blend_paused : migrateFromBlendPaused := by
  intro env caller id spoke hub blendPool collateral supply debt error paused
  simp [paused_entry.migrate_from_blend, paused]

def updateAccountThresholdPaused : Prop :=
  ∀ env caller hasRisks accounts error,
    pausable.when_not_paused env = fail error →
    paused_entry.update_account_threshold env caller hasRisks accounts = fail error

theorem update_account_threshold_paused : updateAccountThresholdPaused := by
  intro env caller hasRisks accounts error paused
  simp [paused_entry.update_account_threshold, paused]

end SourceBranches.WaveControllerPause
