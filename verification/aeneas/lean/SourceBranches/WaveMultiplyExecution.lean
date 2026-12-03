import SourceBranches.WaveControllerRouterValidation
import SourceBranches.ControllerStrategyMarketGuards

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveMultiplyExecution

open aeneas_soroban_shim
open SourceBranches.WaveControllerRouterValidation (passthrough_exact)
open SourceBranches.ControllerStrategyMarketGuards (market_eq)

abbrev Request := multiply.MultiplyParams

/-- Multiply permits the same token across hubs. Long and Short require
distinct tokens. Normal cannot reach account admission. -/
def ModeAdmits (p : Request) : Prop :=
  match p.mode with
  | .Normal => False
  | .Multiply => ¬ (p.collateral.hub_id = p.debt.hub_id ∧ p.collateral.asset = p.debt.asset)
  | .Long | .Short => p.collateral.asset ≠ p.debt.asset

private theorem mode_admits {env p} (mode : ModeAdmits p) (positive : 0 < p.debt_to_flash_loan.val) :
    multiply.validate_multiply_request env p.collateral p.debt p.mode p.debt_to_flash_loan =
      ok () := by
  cases selected : p.mode with
  | Normal => simp [ModeAdmits, selected] at mode
  | Multiply =>
    by_cases hub : p.collateral.hub_id = p.debt.hub_id <;>
      by_cases token : p.collateral.asset = p.debt.asset <;>
      simp_all [ModeAdmits, multiply.validate_multiply_request, market_eq,
        core.cmp.PartialEq.ne.default,
        validation.require_positive_amount, massert]
  | Long | Short =>
    simp_all [ModeAdmits, multiply.validate_multiply_request,
      core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
      Address.Insts.CoreCmpPartialEqAddress.eq, validation.require_positive_amount, massert]


/-- Initial contribution is derived from the exact measured token transfer.
Matching collateral takes precedence when token addresses coincide. A third
asset uses the separately provided conversion route. -/
def InitialFunds (env : Env) (caller controller : Address) (p : Request)
    (collateral debt : I128) : Prop :=
  match p.initial_payment with
  | none => collateral = 0#i128 ∧ debt = 0#i128
  | some (payment, amount) => ∃ measured,
    0 < amount.val ∧
    payment_legs.transfer_amount_measured env payment.asset caller controller amount
      .AmountMustBePositive = ok measured ∧
    if payment.asset = p.collateral.asset then collateral = measured ∧ debt = 0#i128
    else if payment.asset = p.debt.asset then collateral = 0#i128 ∧ debt = measured
    else ∃ route, p.convert_swap = some route ∧
      routed_strategy.swap_tokens env caller payment.asset measured p.collateral.asset route =
        ok collateral ∧ debt = 0#i128

theorem initial_payment_exact {env caller controller p collateral debt}
    (current : Env.current_contract_address env = ok controller)
    (funds : InitialFunds env caller controller p collateral debt) :
    multiply.collect_initial_multiply_payment env caller p.collateral p.debt
      p.initial_payment p.convert_swap = ok (collateral, debt) := by
  cases payment : p.initial_payment with
  | none =>
    obtain ⟨rfl, rfl⟩ : collateral = 0#i128 ∧ debt = 0#i128 := by
      simpa [InitialFunds, payment] using funds
    simp [multiply.collect_initial_multiply_payment, core.option.Option.as_ref]
  | some data =>
    rcases data with ⟨asset, offered⟩
    simp only [InitialFunds, payment] at funds
    obtain ⟨measured, positive, measuredRead, route⟩ := funds
    by_cases sameCollateral : asset.asset = p.collateral.asset
    · simp only [ite_eq_left sameCollateral] at route
      rw [sameCollateral] at measuredRead
      obtain ⟨rfl, rfl⟩ := route
      simp [multiply.collect_initial_multiply_payment, core.option.Option.as_ref,
        validation.require_positive_amount, positive, current, measuredRead,
        Address.Insts.CoreCmpPartialEqAddress.eq, sameCollateral, massert]
    · by_cases sameDebt : asset.asset = p.debt.asset
      · have cross : p.debt.asset ≠ p.collateral.asset := fun same =>
          sameCollateral (sameDebt.trans same)
        simp only [ite_eq_right sameCollateral, ite_eq_left sameDebt] at route
        rw [sameDebt] at measuredRead
        obtain ⟨rfl, rfl⟩ := route
        simp [multiply.collect_initial_multiply_payment, core.option.Option.as_ref,
          validation.require_positive_amount, positive, current, measuredRead,
          Address.Insts.CoreCmpPartialEqAddress.eq, cross, sameDebt, massert]
      · simp only [ite_eq_right sameCollateral, ite_eq_right sameDebt] at route
        obtain ⟨conversion, selected, executed, rfl⟩ := route
        simp [multiply.collect_initial_multiply_payment, core.option.Option.as_ref,
          validation.require_positive_amount, positive, current, measuredRead,
          Address.Insts.CoreCmpPartialEqAddress.eq, sameCollateral, sameDebt, selected, executed,
          massert]

/-- A same-token route passes the checked input through. A distinct-token
route uses the typed output from the shared router. -/
def RoutedReceipt (env : Env) (caller : Address) (p : Request) (input output : I128) : Prop :=
  if p.debt.asset = p.collateral.asset then
    (p.swap : List UInt8).isEmpty = true ∧ output = input
  else routed_strategy.swap_tokens env caller p.debt.asset input p.collateral.asset p.swap =
    ok output

private theorem routed_receipt_exact {env caller p input output}
    (receipt : RoutedReceipt env caller p input output) :
    routed_strategy.swap_tokens_or_passthrough env caller p.debt.asset input p.collateral.asset p.swap =
      ok output := by
  by_cases same : p.debt.asset = p.collateral.asset
  · have ⟨empty, equal⟩ : (p.swap : List UInt8).isEmpty = true ∧ output = input := by
      simpa [RoutedReceipt, same] using receipt
    subst output
    simp [routed_strategy.swap_tokens_or_passthrough, passthrough_exact, same, empty]
  · have used := receipt
    simp only [RoutedReceipt, same, ↓reduceIte] at used
    simp [routed_strategy.swap_tokens_or_passthrough, passthrough_exact, same, used]

private def priceAssets (p : Request) : List Address :=
  [p.collateral.asset, p.debt.asset] ++
    match p.initial_payment with
    | none => []
    | some (payment, _) => [payment.asset]

/-- Typed successful lookup, mint/merge, swap, deposit and finalization
observations. The two checked additions keep the controller arithmetic
explicit. -/
structure Execution (env : Env) (caller : Address) (p : Request) where
  start : context.Context
  id : U64
  account : types.Account
  loaded : context.Context
  eligible : context.Context
  priced : context.Context
  controller : Address
  prepaidCollateral : I128
  prepaidDebt : I128
  mintReceipt : I128
  funded : types.Account
  fundedCache : context.Context
  swapInput : I128
  swapped : I128
  total : I128
  deposited : types.Account
  depositedCache : context.Context
  finalized : types.Account
  finalizedCache : context.Context
  authorized : Address.require_auth caller = ok ()
  flashClear : storage.is_flash_loan_ongoing env = ok false
  allowedMode : ModeAdmits p
  positive : 0 < p.debt_to_flash_loan.val
  contextNew : context.Context.new env = ok start
  load : account_store.load_or_create_account env caller p.account_id p.spoke_id p.mode .Multiply
    start = ok ((id, account), loaded)
  supplyEligible : positions.require_can_supply env loaded account.spoke_id p.collateral = ok eligible
  prices : strategies.prefetch_strategy_prices eligible account (priceAssets p) = ok priced
  address : Env.current_contract_address env = ok controller
  initial : InitialFunds env caller controller p prepaidCollateral prepaidDebt
  mint : strategies.borrow_into_controller env account p.debt p.debt_to_flash_loan true .Multiply
    priced = ok (mintReceipt, funded, fundedCache)
  swapSum : I128.checked_add mintReceipt prepaidDebt = some swapInput
  route : RoutedReceipt env caller p swapInput swapped
  depositSum : I128.checked_add prepaidCollateral swapped = some total
  deposit : positions.supply_deposit.process_deposit env controller funded [(p.collateral, total)]
    fundedCache = ok (deposited, depositedCache)
  finalizedEffect : strategies.strategy_finalize env id deposited depositedCache =
    ok (finalized, finalizedCache)

/-- The initial payment event records the original request after finalization. -/
def initialPaymentEvent (env : Env) (p : Request) (id : U64) : Result Unit :=
  match p.initial_payment with
  | none => ok ()
  | some (payment, amount) =>
    events.InitialMultiplyPaymentEvent.publish ⟨payment.asset, amount, id⟩ env

private theorem amount_from_checked_add {x y sum : I128}
    (added : I128.checked_add x y = some sum) : sum.val = x.val + y.val := by
  have spec := I128.checked_add_bv_spec x y
  change core.num.checked_add_IScalar x y = some sum at added
  rw [added] at spec
  exact spec.2.2.1

/-- On the extracted modeled path, both additions give the exact signed
amounts, and the final result comes from the requested payment event followed
by the resolved account ID. -/
theorem multiply_result_at_event {env caller p} (w : Execution env caller p) :
    w.swapInput.val = w.mintReceipt.val + w.prepaidDebt.val ∧
    w.total.val = w.prepaidCollateral.val + w.swapped.val ∧
    multiply.process_multiply env caller p = (do
      initialPaymentEvent env p w.id
      ok w.id) := by
  refine ⟨amount_from_checked_add w.swapSum, amount_from_checked_add w.depositSum, ?_⟩
  have cloned : types.HubAssetKey.Insts.CoreCloneClone.clone p.collateral =
      ok p.collateral := by
    cases p.collateral
    simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
      core.clone.impls.CloneU32.clone, Address.Insts.CoreCloneClone.clone]
  cases payment : p.initial_payment
  case' some data => rcases data with ⟨key, offered⟩
  all_goals
    have prices := w.prices
    have initial := initial_payment_exact w.address w.initial
    simp [priceAssets, payment] at prices
    rw [payment] at initial
    simp [multiply.process_multiply, risk.validation.entry_auth.require_authorized_caller,
      risk.validation.entry_auth.require_not_flash_loaning, w.authorized, w.flashClear, massert,
      mode_admits w.allowedMode w.positive, w.contextNew, w.load, w.supplyEligible,
      Address.Insts.CoreCloneClone.clone, Vec.from_array, Vec.push_back,
      payment, prices, initial,
      w.mint, w.swapSum, routed_receipt_exact w.route, w.depositSum,
      core.option.Option.unwrap_or_else, lift, cloned, w.address, w.deposit,
      w.finalizedEffect, initialPaymentEvent]

/-- The public wrapper returns the resolved ID after the admitted route and
any initial-payment event. -/
def admitted : Prop :=
  ∀ env caller p (w : Execution env caller p),
    pausable.when_not_paused env = ok () →
    initialPaymentEvent env p w.id = ok () →
    paused_entry.multiply env caller p.account_id p.spoke_id p.collateral p.debt_to_flash_loan
      p.debt p.mode p.swap p.initial_payment p.convert_swap = ok w.id

theorem multiply_admitted : admitted := by
  intro env caller p w unpaused event
  have wrapped : (⟨p.account_id, p.spoke_id, p.collateral, p.debt_to_flash_loan, p.debt, p.mode,
      p.swap, p.initial_payment, p.convert_swap⟩ : Request) = p := by
    cases p
    rfl
  simp [paused_entry.multiply, unpaused, wrapped, (multiply_result_at_event w).2.2, event]

end SourceBranches.WaveMultiplyExecution
