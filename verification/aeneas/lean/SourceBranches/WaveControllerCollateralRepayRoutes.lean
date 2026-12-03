import SourceBranches.ControllerStrategyMarketGuards

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerCollateralRepayRoutes

open aeneas_soroban_shim
open SourceBranches.ControllerStrategyMarketGuards (market_eq)

#guard read_discriminant errors.CollateralError.CannotCloseWithRemainingDebt = 122#u32

/-- An empty same-market route dispatches directly to Pool net settlement
with the same key and amount and returns that settlement's account and cache. -/
def sameMarketNet : Prop :=
  ∀ env caller account cache (collateral debt : types.HubAssetKey) amount swap,
    collateral.hub_id = debt.hub_id → collateral.asset = debt.asset →
    (swap : List UInt8).isEmpty = true →
    repay_collateral_routes.settle_collateral_debt env caller account cache collateral amount debt swap =
      (do
        let (_, updated, nextCache) ←
          repay_collateral_routes.net_settle_collateral_against_debt env account cache collateral amount .RpColNet
        ok (updated, nextCache))

theorem same_market_net : sameMarketNet := by
  intro env caller account cache collateral debt amount swap sameHub sameAsset empty
  simp [repay_collateral_routes.settle_collateral_debt, market_eq, sameHub, sameAsset,
    Bytes.is_empty, empty, massert]

/-- At the close check after settlement, remaining debt aborts before any
attempt to release collateral. -/
def remainingDebtAtClose : Prop :=
  ∀ env caller (account : types.Account) cache collateral,
    account.borrow_positions ≠ [] →
    repay_collateral_routes.close_repaid_position env caller account cache collateral =
      fail .assertionFailure

theorem remaining_debt_at_close : remainingDebtAtClose := by
  intro env caller account cache collateral hasDebt
  simp [repay_collateral_routes.close_repaid_position, Map.is_empty, hasDebt, massert]

/-- In a selected close with no debt rows, the Controller invokes its
remaining-collateral withdrawal with the exact caller and repaid market. -/
def closeDebtFree : Prop :=
  ∀ env caller (account : types.Account) cache collateral,
    account.borrow_positions = [] →
    repay_collateral_routes.close_repaid_position env caller account cache collateral =
      repay_collateral_routes.execute_withdraw_all env account caller cache collateral

theorem close_debt_free : closeDebtFree := by
  intro env caller account cache collateral debtFree
  simp [repay_collateral_routes.close_repaid_position, Map.is_empty, debtFree, massert]

/-- The different-market leg validates the debt position and repays it with
exactly the amount returned by withdrawing and converting the collateral. -/
theorem converted_collateral_funds_repayment env caller account cache collateral amount debt swap :
    repay_collateral_routes.repay_via_collateral_swap env caller account cache collateral amount debt swap =
      (do
        let debtPosition ← positions.get_debt_position_or_panic env account debt
        let (available, swapped, swappedCache) ←
          routed_swap_effects.withdraw_and_swap_from_supply env account cache caller collateral
            amount debt.asset swap .RpColWd
        strategies.repay_debt_from_controller env swapped swappedCache caller
          ⟨debt, available, debtPosition, .RpColR⟩) := rfl

/-- After pause and authorization checks, Collateral Repay settles the chosen
route, applies a requested close to that updated account, and then finalizes
both portfolio sides. The earlier helper theorems characterize each route. -/
def admittedCollateralRepay : Prop :=
  ∀ env caller id collateral amount debt swap closePosition,
    paused_entry.repay_debt_with_collateral env caller id collateral amount debt swap closePosition = (do
      pausable.when_not_paused env
      risk.validation.entry_auth.require_authorized_caller env caller
      validation.require_positive_amount env amount
      spoke_config.require_hub_active env collateral.hub_id
      spoke_config.require_hub_active env debt.hub_id
      let account ← storage.get_account env id
      account_store.require_owner_or_delegate env id caller account.owner
      let cache ← context.Context.new env
      let prefetched ← strategies.prefetch_strategy_prices cache account [collateral.asset, debt.asset]
      let (settledAccount, settledCache) ←
        repay_collateral_routes.settle_collateral_debt env caller account prefetched collateral amount debt swap
      let (closingAccount, closingCache) ←
        if closePosition then
          repay_collateral_routes.close_repaid_position env caller settledAccount settledCache collateral
        else ok (settledAccount, settledCache)
      let _ ← strategies.strategy_finalize env id closingAccount closingCache
      ok ())

theorem admitted : admittedCollateralRepay := by
  intro env caller id collateral amount debt swap closePosition
  simp [paused_entry.repay_debt_with_collateral,
    paused_entry.operations.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral,
    Address.Insts.CoreCloneClone.clone, Vec.from_array]

end SourceBranches.WaveControllerCollateralRepayRoutes
