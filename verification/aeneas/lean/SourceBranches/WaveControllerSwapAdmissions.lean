import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerSwapAdmissions

open aeneas_soroban_shim

private noncomputable def swapAdmission
    (env : Env) (caller : Address) (id : U64)
    (source destination : types.HubAssetKey) (amount : I128) :
    Result (types.Account × context.Context) := do
  pausable.when_not_paused env
  risk.validation.entry_auth.require_authorized_caller env caller
  let distinct ← core.cmp.impls.PartialEqShared.ne
    types.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey source destination
  massert distinct
  spoke_config.require_hub_active env source.hub_id
  validation.require_positive_amount env amount
  let account ← storage.get_account env id
  account_store.require_owner_or_delegate env id caller account.owner
  let cache ← context.Context.new env
  ok (account, cache)

/-- The extracted common strategy finish checks post-Pool solvency, then
passes the resulting account, cache and both portfolio sides to persistence. -/
theorem strategy_finalizes_both_sides env id account cache :
    strategies.strategy_finalize env id account cache = (do
      let (_, checkedCache, checkedAccount) ← positions.enforce_post_pool_solvency env cache account
      let finalCache ← positions.finalize.finalize_position_flow env id checkedAccount checkedCache .Both true
      ok (checkedAccount, finalCache)) := rfl

/-- Swap Debt requires the current owner's entitlement. It converts the
measured proceeds of the requested destination borrowing and repays the
existing position using the converter's exact return before finalization. -/
def admittedSwapDebt : Prop :=
  ∀ env caller id existing amount newDebt swap,
    paused_entry.swap_debt env caller id existing amount newDebt swap = (do
      let (account, cache) ← swapAdmission env caller id existing newDebt amount
      let position ← positions.get_debt_position_or_panic env account existing
      let prefetched ← strategies.prefetch_strategy_prices cache account
        [existing.asset, newDebt.asset]
      let (receipt, borrowedAccount, borrowedCache) ←
        strategies.borrow_into_controller env account newDebt amount true .SwDebtR prefetched
      let available ←
        routed_strategy.swap_tokens_or_passthrough env caller newDebt.asset receipt existing.asset swap
      let (repaidAccount, repaidCache) ←
        strategies.repay_debt_from_controller env borrowedAccount borrowedCache caller
          ⟨existing, available, position, .SwDebtR⟩
      let _ ← strategies.strategy_finalize env id repaidAccount repaidCache
      ok ())

theorem admitted_swap_debt : admittedSwapDebt := by
  intro env caller id existing amount newDebt swap
  simp [paused_entry.swap_debt, paused_entry.operations.strategies.swap_debt.process_swap_debt,
    swapAdmission, Address.Insts.CoreCloneClone.clone, Vec.from_array, Std.bind_assoc]

/-- The actual withdrawal receipt becomes the swap input. The account and
cache carried onward are the withdrawal outputs. -/
theorem withdrawal_swaps_measured env account cache caller current amount tokenOut swap action :
    routed_swap_effects.withdraw_and_swap_from_supply env account cache caller current
      amount tokenOut swap action = (do
      let position ← positions.get_supply_position_or_panic env account current
      let (receipt, withdrawnAccount, withdrawnCache) ←
        routed_swap_effects.withdraw_collateral_to_controller env account cache
          ⟨current, amount, position, action⟩
      let proceeds ←
        routed_strategy.swap_tokens_or_passthrough env caller current.asset receipt tokenOut swap
      ok (proceeds, withdrawnAccount, withdrawnCache)) := rfl

/-- Swap Collateral requires entitlement and destination supply eligibility
before withdrawing. It redeposits the exact conversion result from
Controller custody through the existing extracted supply settlement. -/
def admittedSwapCollateral : Prop :=
  ∀ env caller id current amount destination swap,
    paused_entry.swap_collateral env caller id current amount destination swap = (do
      let (account, cache) ← swapAdmission env caller id current destination amount
      let listed ← positions.require_can_supply env cache account.spoke_id destination
      let prefetched ← strategies.prefetch_strategy_prices listed account
        [current.asset, destination.asset]
      let (proceeds, withdrawnAccount, withdrawnCache) ←
        routed_swap_effects.withdraw_and_swap_from_supply env account prefetched caller current
          amount destination.asset swap .SwColWd
      let controller ← Env.current_contract_address env
      let (depositedAccount, depositedCache) ←
        positions.supply_deposit.process_deposit env controller withdrawnAccount
          [(destination, proceeds)] withdrawnCache
      let _ ← strategies.strategy_finalize env id depositedAccount depositedCache
      ok ())

theorem admitted_swap_collateral : admittedSwapCollateral := by
  intro env caller id current amount destination swap
  simp [paused_entry.swap_collateral, paused_entry.operations.strategies.swap_collateral.process_swap_collateral,
    swapAdmission,
    Address.Insts.CoreCloneClone.clone, types.HubAssetKey.Insts.CoreCloneClone.clone,
    Vec.from_array, lift, core.clone.impls.CloneU32.clone, Std.bind_assoc]

end SourceBranches.WaveControllerSwapAdmissions
