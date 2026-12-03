import ControllerAeneas.Proofs.Basic

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs

namespace SourceBranches.WaveControllerLiquidation

/-- After the mandatory account load and open-debt guard, the owner-only
cleanup evaluates the generated risk totals on that account's two maps.
It passes those totals and that calculation's context to cleanup exactly
when debt strictly exceeds collateral. -/
def forceInsolvencyGate : Prop :=
  ∀ env cache (account : types.Account)
    (cleanup : risk.totals.AccountRiskTotals → context.Context → Result Unit),
    (do
      let (totals, ready) ← risk.totals.calculate_account_risk_totals env cache
        account.supply_positions account.borrow_positions
      let admits ← core.cmp.PartialOrd.gt.trait_default math.fp.Wad.Insts.CoreCmpPartialOrdWad
        totals.total_debt totals.total_collateral
      massert (admits = true)
      cleanup totals ready) =
    (do
      let (totals, ready) ← risk.totals.calculate_account_risk_totals env cache
        account.supply_positions account.borrow_positions
      if totals.total_collateral.val < totals.total_debt.val then cleanup totals ready
      else fail .assertionFailure)

theorem force_insolvency_gate : forceInsolvencyGate := by
  intro env cache account cleanup
  congr 1
  funext result
  obtain ⟨totals, ready⟩ := result
  by_cases insolvent : totals.total_collateral.val < totals.total_debt.val <;>
    simp [wad_gt, insolvent, massert]

end SourceBranches.WaveControllerLiquidation
