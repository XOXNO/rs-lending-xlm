import ControllerAeneas.Proofs.SupplyPayments
import SourceBranches.ControllerPositionCoverage

open Aeneas Aeneas.Std Result ControlFlow controller_aeneas

noncomputable section

namespace SourceBranches.ControllerRepayEntry

#guard read_discriminant events.PositionAction.Repay = 3#u32

/-- An admitted repayment row first passes the market flags, then reads the
held debt and uses the amount observed at the Pool as its action principal. -/
def fundRepayAction (env : aeneas_soroban_shim.Env) (account : types.Account)
    (payer pool : aeneas_soroban_shim.Address) (cache : context.Context)
    (payment : types.HubAssetKey × I128) : Result (context.Context × types.PoolAction) := do
  let next ← positions.enforce_spoke_asset_flags env cache account.spoke_id payment.1 .AllowOnExit
  let position ← positions.get_debt_position_or_panic env account payment.1
  let received ← payment_legs.transfer_amount_measured env payment.1.asset payer pool
    payment.2 .AmountMustBePositive
  ok (next, ⟨⟨position.scaled_amount⟩, received, payment.1⟩)

/-- The ordered, fully funded prefix is kept separate from the subsequent
Pool repayment batch. Funding never edits the Controller account value. -/
def fundRepayActions (env : aeneas_soroban_shim.Env) (account : types.Account)
    (payer pool : aeneas_soroban_shim.Address) :
    List (types.HubAssetKey × I128) → context.Context → List types.PoolAction →
      Result (types.Account × context.Context × List types.PoolAction)
  | [], cache, actions => ok (account, cache, actions)
  | payment :: rest, cache, actions => do
    let (next, action) ← fundRepayAction env account payer pool cache payment
    fundRepayActions env account payer pool rest next (actions ++ [action])

private theorem funding_step
    (env : aeneas_soroban_shim.Env) (account : types.Account) (payer pool : aeneas_soroban_shim.Address)
    (market : types.HubAssetKey) (amount : I128) (rest : List (types.HubAssetKey × I128))
    (cache : context.Context) (actions : List types.PoolAction) :
    positions.repay_entry.settle_repay_loop.body env account payer pool
      ((market, amount) :: rest) cache actions = (do
      let (next, action) ← fundRepayAction env account payer pool cache (market, amount)
      ok (.cont (rest, next, actions ++ [action]))) := by
  simp [positions.repay_entry.settle_repay_loop.body, fundRepayAction,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    ControllerAeneas.Proofs.SupplyPayments.clone_key, positions.make_pool_action,
    core.convert.IntoFrom.into, types.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition.from,
    math.fp.Ray.raw, aeneas_soroban_shim.Vec.push_back, Std.bind_assoc]

private theorem funding_loop_step
    (env : aeneas_soroban_shim.Env) (account : types.Account) (payer pool : aeneas_soroban_shim.Address)
    (payments : List (types.HubAssetKey × I128)) (cache : context.Context)
    (actions : List types.PoolAction) :
    positions.repay_entry.settle_repay_loop payments env account payer cache pool actions = (do
      let step ← positions.repay_entry.settle_repay_loop.body env account payer pool payments cache actions
      match step with
      | .cont (tail, next, funded) => positions.repay_entry.settle_repay_loop tail env account payer next pool funded
      | .done result => ok result) := by
  conv => lhs; unfold positions.repay_entry.settle_repay_loop; rw [loop]
  congr 1
  funext step
  cases step <;> rfl

/-- Every generated funding step preserves the measured amount and uses the
exact original debt position. It calls nothing for later rows after failure. -/
theorem repay_funding_follows_input_order
    (env : aeneas_soroban_shim.Env) (account : types.Account) (payer pool : aeneas_soroban_shim.Address)
    (payments : List (types.HubAssetKey × I128)) (cache : context.Context)
    (actions : List types.PoolAction) :
    positions.repay_entry.settle_repay_loop payments env account payer cache pool actions =
      fundRepayActions env account payer pool payments cache actions := by
  induction payments generalizing cache actions with
  | nil =>
    unfold positions.repay_entry.settle_repay_loop
    rw [loop]
    simp [positions.repay_entry.settle_repay_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, fundRepayActions]
  | cons payment rest ih =>
    rcases payment with ⟨market, amount⟩
    rw [funding_loop_step, funding_step]
    simp only [fundRepayActions, Std.bind_assoc]
    congr 1
    funext result
    obtain ⟨next, action⟩ := result
    simp [ih]

/-- Ordinary repayment funds every reached row before the Pool batch. The
Controller merge is passed the production Repay tag and those exact actions. -/
theorem settle_repay_effect_order
    (env : aeneas_soroban_shim.Env) (account : types.Account)
    (payer : aeneas_soroban_shim.Address) (payments : List (types.HubAssetKey × I128))
    (cache : context.Context) :
    positions.repay_entry.settle_repay env account payer payments cache = (do
      let (pool, beforeFunding) ← context.Context.cached_pool_address cache
      let (unchanged, funded, actions) ← fundRepayActions env account payer pool payments beforeFunding []
      let (_, after, reached) ← positions.debt_settlement.apply_repay_batch env unchanged payer .Repay actions funded
      ok (after, reached)) := by
  simp [positions.repay_entry.settle_repay, aeneas_soroban_shim.Vec.new,
    aeneas_soroban_shim.Vec.iter, repay_funding_follows_input_order]

/-- The actual typed entry authorizes before aggregating, reads the debt-only
account after aggregation, settles its funded batch, and then finalizes debt. -/
theorem ordinary_repay_effect_order
    (env : aeneas_soroban_shim.Env) (caller : aeneas_soroban_shim.Address)
    (id : U64) (payments : List (types.HubAssetKey × I128)) :
    positions.repay_entry.process_repay env caller id payments = (do
      risk.validation.entry_auth.require_authorized_caller env caller
      let aggregated ← payment_legs.aggregate_positive_payments env payments
      let account ← storage.get_account_borrow_only env id
      let cache ← context.Context.new env
      let (after, reached) ← positions.repay_entry.settle_repay env account caller aggregated cache
      let _ ← positions.finalize.finalize_position_flow env id after reached .Debt false
      ok ()) := by
  unfold positions.repay_entry.process_repay
  congr

/-- From admitted typed observations, the extracted ordinary Repay entry
applies the ordered Pool repayments and persists the account's debt map.
Every measured receipt is the sum of its booked and refundable amounts. -/
theorem admitted_repay
    {env caller id payments aggregated account cache pool beforeFunding funded actions mutations
      beforeMerge settled afterMerge size usageWritten emitted}
    (authorized : risk.validation.entry_auth.require_authorized_caller env caller = ok ())
    (normalized : payment_legs.aggregate_positive_payments env payments = ok aggregated)
    (loaded : storage.get_account_borrow_only env id = ok account)
    (opened : context.Context.new env = ok cache)
    (poolRead : context.Context.cached_pool_address cache = ok (pool, beforeFunding))
    (measured : fundRepayActions env account caller pool aggregated beforeFunding [] =
      ok (account, funded, actions))
    (linked : List.Forall₂ ControllerPositionCoverage.PoolAccountedRepay actions mutations)
    (poolReused : context.Context.cached_pool_address funded = ok (pool, beforeMerge))
    (poolReturned : external.pool.pool_repay_call env pool caller actions = ok mutations)
    (typedLength : aeneas_soroban_shim.Vec.len actions = ok size)
    (merged : (actions.zip mutations).foldlM
      (ControllerAeneas.Proofs.mergeRepayMutation env .Repay) (account, beforeMerge) = ok (settled, afterMerge))
    (usage : context.Context.persist_spoke_usage afterMerge = ok usageWritten)
    (debt : storage.set_debt_positions env id settled.borrow_positions = ok ())
    (renewed : storage.renew_user_account env id = ok ())
    (published : context.Context.emit_position_batch usageWritten id settled = ok emitted) :
    positions.repay_entry.process_repay env caller id payments = ok () ∧
    settled = { account with borrow_positions := settled.borrow_positions } ∧
    (∃ debits, ControllerAeneas.Proofs.repaymentUsageDebits env account (actions.zip mutations) =
      ok (settled, debits) ∧ debits.map Prod.fst = actions.map (·.hub_asset)) ∧
    List.Forall₂ (fun action mutation => ∃ refund : I128,
      0 ≤ mutation.actual_amount.val ∧ 0 ≤ refund.val ∧
      mutation.actual_amount.val + refund.val = action.amount.val ∧
      0 ≤ mutation.position.scaled_amount.val ∧
      mutation.position.scaled_amount.val ≤ action.position.scaled_amount.val) actions mutations := by
  obtain ⟨applied, frame, ⟨debits, replayed, ordered⟩, receipts⟩ :=
    ControllerPositionCoverage.linked_repay_batch_accounting linked poolReused poolReturned typedLength merged
  have settlement : positions.repay_entry.settle_repay env account caller aggregated cache =
      ok (settled, afterMerge) := by
    simp [settle_repay_effect_order, poolRead, measured, applied]
  have finalized : positions.finalize.finalize_position_flow env id settled afterMerge .Debt false =
      ok emitted := by
    simp [ControllerPositionCoverage.finalize_repay_effect_order, usage, debt, renewed, published]
  refine ⟨by simp [ordinary_repay_effect_order, authorized, normalized, loaded, opened, settlement, finalized],
    frame, ⟨debits, replayed, ?_⟩, receipts⟩
  rw [ordered]
  simpa only [List.map_map, Function.comp_def] using
    congrArg (List.map types.PoolAction.hub_asset) (List.map_fst_zip linked.length_eq.le)

end SourceBranches.ControllerRepayEntry
