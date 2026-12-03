import ControllerAeneas.Proofs.SupplyRefresh

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.SupplyRefresh

namespace SourceBranches.ControllerThresholdRefresh

abbrev Env := controller_aeneas.aeneas_soroban_shim.Env
abbrev Address := _root_.aeneas_soroban_shim.Address
abbrev Scope := risk.supply_refresh.RiskRefreshScope
abbrev Supply := aeneas_soroban_shim.Map types.HubAssetKey types.AccountPositionRaw

local notation "sync" => paused_entry.operations.risk.params.sync_account_thresholds
local notation "syncLoop" => paused_entry.operations.risk.params.sync_account_thresholds_loop
local notation "batchLoop" => paused_entry.operations.risk.params.update_account_threshold_loop

/-- After mutation decisions, the full-tuple refresh first values the final
portfolio. A final health below 1.05 requires valuing the prior supply
against the same debt and rejecting precisely a decrease. -/
noncomputable def finalHealth (env : Env) (cache : context.Context) (account : types.Account)
    (priorSupply : Supply) : Result context.Context := do
  let (after, next) ← risk.health_factor env cache account.supply_positions account.borrow_positions
  if 1050000000000000000 ≤ after.val then ok next
  else
    let (before, replay) ← risk.health_factor env next priorSupply account.borrow_positions
    massert (before.val ≤ after.val)
    ok replay

/-- One complete typed source step. Missing metadata, no supply, and an
unresolved NFT owner are skips. Only FullTuple reads debt and checks health.
The supply write precedes the final health gate, and events require the gate
to pass. The generated leg loop performs the listed-position refreshes. -/
noncomputable def accountRefresh (env : Env) (id : U64) (scope : Scope) (cache : context.Context) :
    Result context.Context := do
  let metadata ← storage.try_get_account_meta env id
  match metadata with
  | none => ok cache
  | some metadata =>
    let supply ← storage.get_supply_positions env id
    if supply.isEmpty then ok cache
    else
      let owner ← storage.try_account_owner env id
      match owner with
      | none => ok cache
      | some owner =>
        let debt ← match scope with
          | .LtvOnly => ok []
          | .FullTuple => storage.get_debt_positions env id
        storage.renew_user_account env id
        let account ← storage.account_from_parts owner metadata supply debt
        let (next, refreshed, changed) ← syncLoop (supply.map Prod.fst) env scope cache account false
        let _ ← if changed then storage.set_supply_positions env id refreshed.supply_positions else ok ()
        let after ← match scope with
          | .LtvOnly => ok next
          | .FullTuple => finalHealth env next refreshed supply
        context.Context.emit_position_batch after id refreshed

theorem account_refresh_exact (env : Env) (id : U64) (scope : Scope) (cache : context.Context) :
    sync env id scope cache = accountRefresh env id scope cache := by
  cases scope <;>
    simp [paused_entry.operations.risk.params.sync_account_thresholds, accountRefresh,
      risk.supply_refresh.RiskRefreshScope.Insts.CoreCmpPartialEqRiskRefreshScope.eq,
      risk.supply_refresh.RiskRefreshScope.read_discriminant,
      aeneas_soroban_shim.Map.new, aeneas_soroban_shim.Map.is_empty,
      aeneas_soroban_shim.Map.keys, aeneas_soroban_shim.Map.Insts.CoreCloneClone.clone,
      aeneas_soroban_shim.Vec.iter, storage.account_from_parts]
  all_goals
    congr 1
    funext found
    cases found with
    | none => rfl
    | some metadata =>
      simp
      congr 1
      funext supply
      by_cases empty : supply = []
      · simp [empty]
      · simp [empty]
        congr 1
        funext owner
        cases owner <;> simp
        repeat (first | congr 1; funext _)
        rename_i changed
        cases changed <;> simp [finalHealth, hypothetical_health_gate]
        all_goals
          repeat (first | congr 1; funext _)
          rename_i valuation
          rcases valuation with ⟨after, next⟩
          simp


private theorem batch_step env scope ids cache :
    batchLoop ids env scope cache = (do
      let step ← paused_entry.operations.risk.params.update_account_threshold_loop.body env
        scope ids cache
      match step with
      | .done result => ok result
      | .cont (rest, next) => batchLoop rest env scope next) := by
  conv =>
    lhs
    unfold paused_entry.operations.risk.params.update_account_threshold_loop
    rw [loop]
  congr 1
  funext step
  cases step with
  | done result => rfl
  | cont args => rcases args with ⟨_, _⟩; rfl

private theorem batch_order (env : Env) (scope : Scope) (ids : List U64)
    (initial : context.Context) :
    batchLoop ids env scope initial = (do
      let _ ← ids.foldlM (fun cache id => do
        let reset ← context.Context.reset_spoke_context cache
        accountRefresh env id scope reset) initial
      ok ()) := by
  induction ids generalizing initial with
  | nil =>
    rw [batch_step]
    simp [paused_entry.operations.risk.params.update_account_threshold_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, pure_tc_eq]
  | cons id ids ih =>
    rw [batch_step]
    simp [paused_entry.operations.risk.params.update_account_threshold_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      account_refresh_exact, ih, List.foldlM, bind_tc_eq]

/-- After pause and authorization checks, the endpoint processes accounts
in input order using the selected refresh scope. The full-risk health gate
accepts final health at or above 1.05 WAD without valuing prior supply.
Below that level the gate accepts precisely when health has not decreased,
using the same debt positions for both valuations. -/
def thresholdOutcome : Prop :=
  (∀ (env : Env) (caller : Address) (hasRisks : Bool) (ids : List U64),
    paused_entry.update_account_threshold env caller hasRisks ids = (do
      pausable.when_not_paused env
      aeneas_soroban_shim.Address.require_auth caller
      risk.validation.entry_auth.require_not_flash_loaning env
      let initial ← context.Context.new env
      let scope : Scope := if hasRisks then .FullTuple else .LtvOnly
      let _ ← ids.foldlM (fun cache id => do
        let reset ← context.Context.reset_spoke_context cache
        accountRefresh env id scope reset) initial
      ok ())) ∧
  (∀ (env : Env) (cache : context.Context) (account : types.Account) (prior : Supply) after next,
    risk.health_factor env cache account.supply_positions account.borrow_positions =
      ok (after, next) →
    finalHealth env cache account prior =
      if 1050000000000000000 ≤ after.val then ok next
      else do
        let (before, replay) ← risk.health_factor env next prior account.borrow_positions
        if before.val ≤ after.val then ok replay else fail .assertionFailure)

theorem threshold_outcome : thresholdOutcome := by
  constructor
  · intro env caller hasRisks ids
    cases hasRisks <;>
      simp [paused_entry.update_account_threshold,
        paused_entry.operations.risk.params.update_account_threshold,
        risk.validation.entry_auth.require_authorized_caller,
        aeneas_soroban_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
        batch_order]
  · intro env cache account prior after next valued
    by_cases above : 1050000000000000000 ≤ after.val
    · simp [finalHealth, valued, above]
    · simp [finalHealth, valued, above]
      congr 1
      funext value
      obtain ⟨before, replay⟩ := value
      by_cases good : before.val ≤ after.val <;> simp [good]

end SourceBranches.ControllerThresholdRefresh
