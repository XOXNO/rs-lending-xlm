import SourceBranches.WaveFlashReceipts
import SourceBranches.WaveFlashAdmissionMint

open Aeneas Aeneas.Std Result controller_aeneas

noncomputable section

namespace SourceBranches.WaveFlashPositionExecution

open aeneas_soroban_shim

abbrev Launch := flash_position.FlashPositionParams
abbrev Baselines := Map Address I128
abbrev Collaterals := List (types.HubAssetKey × I128)

private abbrev callbackClosure :=
  flash_position.process_flash_position.closure.Insts.CoreOpsFunctionFnOnceTupleTupleI128MapAddressI128MapAddressI128AccountContext

private abbrev collateralMapper :=
  flash_position.process_flash_position.closure.closure.Insts.CoreOpsFunctionFnMutTuplePairHubAssetKeyI128Address

private def snapshotCollateral (env : Env) (controller : Address) (rows : Collaterals) :
    Result Baselines :=
  payment_legs.snapshot_balances
    (core.iter.traits.collect.IntoIterator.Blanket
      (core.iter.adapters.map.Map.Insts.CoreIterTraitsIteratorIterator
        (VecIter.Insts.CoreIterTraitsIteratorIterator (types.HubAssetKey × I128))
        collateralMapper)) env controller ⟨rows, ()⟩

private def snapshotRefund (env : Env) (controller : Address) (rows : List Address) :
    Result Baselines :=
  payment_legs.snapshot_balances
    (core.iter.traits.collect.IntoIterator.Blanket
      (VecIter.Insts.CoreIterTraitsIteratorIterator Address)) env controller rows

def returnEvent (caller : Address) (params : Launch) (id : U64) (receipt : I128) :
    events.FlashPositionEvent :=
  { account_id := id, hub_id := params.debt.hub_id, asset := params.debt.asset
    receiver := params.receiver, caller, amount := params.amount
    amount_received := receipt, fee := 0#i128 }

private theorem add_collateral_assets (rows : Collaterals) (assets : List Address) :
    flash_position.process_flash_position_loop rows assets =
      ok (assets ++ rows.map fun row => row.1.asset) := by
  induction rows generalizing assets with
  | nil =>
    unfold flash_position.process_flash_position_loop
    rw [loop]
    simp [flash_position.process_flash_position_loop.body,
      VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  | cons row rest ih =>
    rcases row with ⟨key, minimum⟩
    unfold flash_position.process_flash_position_loop at ih ⊢
    rw [loop]
    simpa [flash_position.process_flash_position_loop.body,
      VecIter.Insts.CoreIterTraitsIteratorIterator.next, Address.Insts.CoreCloneClone.clone,
      Vec.push_back, List.append_assoc] using ih (assets ++ [key.asset])

/-- The expected local observations at each stage. The child mint is
requested with no fee, and the callback receives the measured forwarded amount.
The continuation still performs the extracted collection, deposit and closing
checks before constructing the final event. -/
structure Execution (env : Env) (caller : Address) (params : Launch) where
  controller : Address
  opened : context.Context
  id : U64
  account : types.Account
  loaded : context.Context
  collateralValidated : context.Context
  refundValidated : context.Context
  priced : context.Context
  debtBefore : I128
  mintReceipt : I128
  funded : types.Account
  fundedCache : context.Context
  forwarded : I128
  collateralBefore : Baselines
  refundBefore : Baselines
  deposits : Collaterals
  deposited : types.Account
  depositedCache : context.Context
  finalized : types.Account
  finalizedCache : context.Context
  authorized : Address.require_auth caller = ok ()
  flashClear : storage.is_flash_loan_ongoing env = ok false
  positive : 0 < params.amount.val
  activeHub : spoke_config.require_hub_active env params.debt.hub_id = ok ()
  leveraged : params.mode ≠ .Normal
  receiverWasm : validation.require_wasm_receiver env params.receiver = ok ()
  receiverAccepted :
    flash_admission.require_flash_position_receiver env params.receiver params.debt =
      ok (controller, opened)
  accountLoad : account_store.load_or_create_account env caller params.account_id params.spoke_id
    params.mode .Multiply opened = ok ((id, account), loaded)
  collateralInputs :
    flash_inputs.validate_collaterals env loaded account params.collaterals = ok collateralValidated
  refundInputs :
    flash_inputs.validate_refund_assets env collateralValidated account.spoke_id params.debt.hub_id
      params.collaterals params.refund_assets = ok refundValidated
  prices : strategies.prefetch_strategy_prices refundValidated account
    (params.debt.asset :: params.collaterals.map fun row => row.1.asset) = ok priced
  entered : storage.set_flash_loan_ongoing env true = ok ()
  current : Env.current_contract_address env = ok controller
  debtBaseline : token.Client.balance (env, params.debt.asset) controller = ok debtBefore
  mint : strategies.borrow_into_controller env account params.debt params.amount false .FlashPos
    priced = ok (mintReceipt, funded, fundedCache)
  debtMeasured : payment_legs.balance_delta_since env params.debt.asset controller debtBefore =
    ok mintReceipt
  mintPositive : 0 < mintReceipt.val
  forwardedMeasured : payment_legs.transfer_amount_measured env params.debt.asset controller
    params.receiver mintReceipt .AmountMustBePositive = ok forwarded
  forwardPositive : 0 < forwarded.val
  collateralSnapshot : snapshotCollateral env controller params.collaterals = ok collateralBefore
  refundSnapshot : snapshotRefund env controller params.refund_assets = ok refundBefore
  callback : flash_position.invoke_receiver env params.receiver caller id params.debt.asset
    params.amount forwarded controller params.data = ok ()
  exited : storage.set_flash_loan_ongoing env false = ok ()
  collection : flash_receipts.collect_collateral_deposits_loop params.collaterals env controller
    collateralBefore [] = ok deposits
  deposit : positions.supply_deposit.process_deposit env controller funded deposits fundedCache =
    ok (deposited, depositedCache)
  refund : flash_position.refund_listed_assets env caller params.refund_assets refundBefore = ok ()
  preOpen : flash_still_open.require_flash_position_still_open env deposited params.debt = ok ()
  finalize : strategies.strategy_finalize env id deposited depositedCache = ok (finalized, finalizedCache)
  postOpen : flash_still_open.require_flash_position_still_open env finalized params.debt = ok ()

private theorem guarded_callback {env caller params} (w : Execution env caller params) :
    storage.with_flash_guard callbackClosure env
      (w.account, w.priced, env, params.debt, params.amount, params.receiver, w.controller,
        params.collaterals, params.refund_assets, caller, w.id, params.data) =
      ok (w.forwarded, w.collateralBefore, w.refundBefore, w.funded, w.fundedCache) := by
  have funded : flash_position.mint_and_forward env w.account params.debt params.amount
      params.receiver w.priced = ok (w.forwarded, w.funded, w.fundedCache) := by
    simp [flash_position.mint_and_forward, w.current, token.Client.new, w.debtBaseline,
      w.mint, w.debtMeasured, flash_receipts.require_mint_receipt,
      w.mintPositive, w.forwardedMeasured, flash_receipts.require_forwarded_receipt,
      w.forwardPositive, massert]
  change ((do
    let previous ← storage.is_flash_loan_ongoing env
    storage.set_flash_loan_ongoing env true
    let out ← callbackClosure.call_once
      (w.account, w.priced, env, params.debt, params.amount, params.receiver, w.controller,
        params.collaterals, params.refund_assets, caller, w.id, params.data) ()
    if previous then ok out else
      storage.set_flash_loan_ongoing env false
      ok out) = _)
  have coll := w.collateralSnapshot
  have refunds := w.refundSnapshot
  unfold snapshotCollateral at coll
  unfold snapshotRefund at refunds
  simp [
    flash_position.process_flash_position.closure.Insts.CoreOpsFunctionFnOnceTupleTupleI128MapAddressI128MapAddressI128AccountContext.call_once,
    funded, Vec.iter,
    core.iter.traits.iterator.Iterator.map.default, w.flashClear, w.entered, coll,
    refunds, w.callback, w.exited]

/-- After successful typed operation stages, the extracted endpoint publishes
the exact event for its resolved account, debt market and measured receipt.
Any event failure propagates through the final result. -/
theorem flash_position_result_at_event {env caller params} (w : Execution env caller params) :
    flash_position.process_flash_position env caller params = (do
      events.FlashPositionEvent.publish (returnEvent caller params w.id w.forwarded) env
      ok w.id) := by
  have mode : flash_admission.require_flash_position_mode env params.mode = ok () := by
    have exactMode := WaveFlashAdmissionMint.invalid_position_mode env params.mode
    have allowed := w.leveraged
    cases h : params.mode <;> simp_all
  have collects := WaveFlashReceipts.no_callback_collateral env w.loaded w.account
    params.collaterals w.controller w.collateralBefore w.collateralValidated w.deposits
    w.collateralInputs w.collection
  simp [flash_position.process_flash_position, risk.validation.entry_auth.require_authorized_caller,
    risk.validation.entry_auth.require_not_flash_loaning, w.authorized, w.flashClear, massert,
    validation.require_positive_amount, w.positive, w.activeHub, mode, w.receiverWasm,
    w.receiverAccepted, w.accountLoad, w.collateralInputs, w.refundInputs, w.prices,
    Address.Insts.CoreCloneClone.clone, Vec.from_array, Vec.iter, add_collateral_assets,
    guarded_callback w, collects, w.deposit, w.refund, w.preOpen, w.finalize, w.postOpen,
    returnEvent]

/-- The public Flash Position wrapper returns the resolved account ID when
the typed execution takes each admitted stage and final event publication succeeds. -/
def admitted : Prop :=
  ∀ env caller params (w : Execution env caller params),
    pausable.when_not_paused env = ok () →
    events.FlashPositionEvent.publish (returnEvent caller params w.id w.forwarded) env = ok () →
    paused_entry.flash_position env caller params.account_id params.spoke_id params.mode
      params.debt params.amount params.receiver params.data params.collaterals params.refund_assets =
      ok w.id

theorem flash_position_admitted : admitted := by
  intro env caller params w unpaused published
  have wrapped : (⟨params.account_id, params.spoke_id, params.mode, params.debt, params.amount,
      params.receiver, params.data, params.collaterals, params.refund_assets⟩ : Launch) =
      params := by
    cases params
    rfl
  simp [paused_entry.flash_position, unpaused, wrapped,
    flash_position_result_at_event w, published]

end SourceBranches.WaveFlashPositionExecution
