import ControllerAeneas.Proofs.SupplyRefresh
import ControllerAeneas.Proofs.Model

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.SupplyRefresh (returned_from_bind)
open ControllerAeneas.Proofs (mapLookup map_get_eq mapLookup_some_any)

namespace SourceBranches.ControllerMigrateBlend

abbrev Env := controller_aeneas.aeneas_soroban_shim.Env
abbrev Address := _root_.aeneas_soroban_shim.Address
abbrev Caps := List (Address × I128)
abbrev Snapshot := List (Address × I128)
abbrev Deposits := List (types.HubAssetKey × I128)

local notation "iterInst" => aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator

/-- The measured increase is the checked signed difference from the actual
observation for this phase. A subtraction outside i128 aborts. -/
theorem measured_delta_exact {env asset holder stage before after amount}
    (read : migration_observations.observe_balance env asset holder stage = ok after)
    (returned : migration_observations.balance_delta_since env asset holder before stage = ok amount) :
    amount.val = after.val - before.val := by
  simp only [migration_observations.balance_delta_since, read, bind_ok] at returned
  cases difference : core.num.checked_sub_IScalar after before with
  | none =>
    simp [I128.checked_sub, difference, lift, core.option.Option.unwrap_or_else,
      migration_observations.balance_delta_since.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
      at returned
  | some delta =>
    simp [I128.checked_sub, difference, lift, core.option.Option.unwrap_or_else] at returned
    subst amount
    have arithmetic := core.num.checked_sub_IScalar_bv_spec after before
    rw [difference] at arithmetic
    exact arithmetic.2.2.1

/-- A positive receipt is deposited once with the relevant hub/asset key.
Nonpositive receipts leave the pending deposits unchanged. -/
theorem withdraw_receipt_step (env : Env) (hub : U32) (controller asset : Address)
    (before : Snapshot) (tail : List Address) (deposits : Deposits) (old amount : I128)
    (oldRead : aeneas_soroban_shim.Map.get before asset = ok (some old))
    (measured : migration_observations.balance_delta_since env asset controller old
      .AfterWithdraw = ok amount) :
    migrate_blend.deposit_withdrawn_loop.body env hub before controller (asset :: tail) deposits =
      ok (.cont (tail, if 0 < amount.val then deposits ++ [({hub_id := hub, asset}, amount)] else deposits)) := by
  simp [migrate_blend.deposit_withdrawn_loop.body, aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, oldRead, measured,
    core.option.Option.unwrap_or, lift, aeneas_soroban_shim.Vec.push_back, IScalar.lt_equiv]
  split <;> simp_all

/-- Debt reconciliation uses the current debt row and sends only the positive
increase since the pre-borrow snapshot to measured controller repayment. -/
theorem reconcile_receipt_step (env : Env) (caller controller asset : Address)
    (hub : U32) (before : Snapshot) (cap old amount : I128) (tail : Caps)
    (account : types.Account) (cache : context.Context)
    (oldRead : aeneas_soroban_shim.Map.get before asset = ok (some old))
    (measured : migration_observations.balance_delta_since env asset controller old
      .AfterDebt = ok amount) :
    migrate_blend.reconcile_debt_refunds_loop.body env caller hub before controller
      ((asset, cap) :: tail) account cache =
    if 0 < amount.val then do
      let key : types.HubAssetKey := {hub_id := hub, asset}
      let stored ← aeneas_soroban_shim.Map.get account.borrow_positions key
      let raw ← validation.expect_invariant env stored
      let debtPosition ← types.DebtPosition.Insts.CoreConvertFromShared0DebtPositionRaw.from raw
      let (updated, next) ← strategies.repay_debt_from_controller env account cache caller
        {debt := key, debt_available := amount, debt_pos := debtPosition, action := .Migrate}
      ok (ControlFlow.cont (tail, updated, next))
    else ok (.cont (tail, account, cache)) := by
  simp [migrate_blend.reconcile_debt_refunds_loop.body, aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
    types.HubAssetKey.Insts.CoreCloneClone.clone, oldRead, measured,
    core.option.Option.unwrap_or, lift, IScalar.lt_equiv]

/-- Source ordering of the shared repayment helper. The Pool receives only
the measured funding amount, and the caller refund uses the controller
balance observed after funding. -/
theorem repay_measured_receipt (env : Env) (account : types.Account) (cache : context.Context)
    (caller : Address) (request : strategies.StrategyRepay) :
    strategies.repay_debt_from_controller env account cache caller request = (do
      let (pool, next) ← context.Context.cached_pool_address cache
      let controller ← aeneas_soroban_shim.Env.current_contract_address env
      let received ← payment_legs.transfer_amount_measured env request.debt.asset controller pool
        request.debt_available .InternalError
      let baseline ← aeneas_soroban_shim.token.Client.balance (env, request.debt.asset) controller
      let (_, updated, finalCache) ← positions.repay_prefunded.repay_prefunded_position
        env account controller request.action
        {hub_asset := request.debt, position := request.debt_pos, amount := received} next
      payment_legs.refund_controller_balance_delta env request.debt.asset baseline caller
      ok (updated, finalCache)) := by
  simp [strategies.repay_debt_from_controller, aeneas_soroban_shim.token.Client.new]

/-- Complete source endpoint sequence, including the account selected by the
Migrate owner-or-delegate gate, debt before withdrawal, risk finalization,
event publication, and return of the selected account ID. -/
def migrationOutcome : Prop :=
  ∀ (env : Env) (caller : Address) (params : migrate_blend.MigrateBlendParams),
    paused_entry.migrate_from_blend env caller params.account_id params.spoke_id params.hub_id
      params.blend_pool params.collateral_assets params.supply_assets params.debt_caps = (do
      pausable.when_not_paused env
      risk.validation.entry_auth.require_authorized_caller env caller
      spoke_config.require_hub_active env params.hub_id
      migrate_blend.validate_migration_request env params.blend_pool
        params.collateral_assets params.supply_assets params.debt_caps
      migrate_blend.require_unique_debt_assets env params.debt_caps
      let cache ← context.Context.new env
      let ((id, account), loaded) ← account_store.load_or_create_account env caller
        params.account_id params.spoke_id .Normal .Migrate cache
      let withdraw ← migrate_blend.process_migrate_blend_loop0
        (some params.collateral_assets, params.supply_assets) []
      let extra ← migrate_blend.process_migrate_blend_loop1 params.debt_caps withdraw
      let priced ← strategies.prefetch_strategy_prices loaded account extra
      let admitted ← migrate_blend.process_migrate_blend_loop2 withdraw env params.spoke_id
        params.hub_id priced
      let (settled, debtCache) ← migrate_blend.execute_migration_debt_leg env caller params.blend_pool
        params.hub_id params.debt_caps account admitted
      let (swept, withdrawCache) ← if withdraw.isEmpty then ok (settled, debtCache) else do
        let controller ← aeneas_soroban_shim.Env.current_contract_address env
        let before ← migration_observations.snapshot_balances
          (core.iter.traits.collect.IntoIterator.Blanket (iterInst Address)) env controller withdraw
          .BeforeWithdraw
        external.blend.blend_sweep_all env params.blend_pool caller params.collateral_assets params.supply_assets
        migrate_blend.deposit_withdrawn env settled debtCache params.hub_id withdraw before
      let _ ← strategies.strategy_finalize env id swept withdrawCache
      let collateralCount ← aeneas_soroban_shim.Vec.len params.collateral_assets
      let supplyCount ← aeneas_soroban_shim.Vec.len params.supply_assets
      let debtCount ← aeneas_soroban_shim.Vec.len params.debt_caps
      events.BlendMigrationEvent.publish {
        account_id := id, blend_pool := params.blend_pool, collateral_count := collateralCount,
        supply_count := supplyCount, debt_count := debtCount } env
      ok id)

theorem migration_outcome : migrationOutcome := by
  intro env caller params
  simp [paused_entry.migrate_from_blend, migrate_blend.process_migrate_blend,
    aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Vec.iter, aeneas_soroban_shim.Vec.is_empty,
    aeneas_soroban_shim.Vec.Insts.CoreCloneClone.clone,
    core.iter.traits.iterator.Iterator.chain.default, core.iter.traits.collect.IntoIterator.Blanket]
  repeat (first | congr 1; funext _)
  split <;> simp_all
  repeat (first | congr 1; funext _)
  rename_i deps
  rcases deps with ⟨_, _⟩
  simp


private abbrev debtMapper :=
  migrate_blend.execute_migration_debt_leg.closure.Insts.CoreOpsFunctionFnMutTuplePairAddressI128Address

private abbrev debtIterator :=
  core.iter.adapters.map.Map.Insts.CoreIterTraitsIteratorIterator (iterInst (Address × I128)) debtMapper

/-- Debt migration snapshots controller balances before funding, borrows
each cap, repays Blend exactly once, then reconciles the remaining funds. -/
theorem debt_leg_order (env : Env) (caller blendPool : Address) (hub : U32)
    (caps : Caps) (account : types.Account) (cache : context.Context) :
    migrate_blend.execute_migration_debt_leg env caller blendPool hub caps account cache =
    (if caps.isEmpty then ok (account, cache) else do
      let controller ← aeneas_soroban_shim.Env.current_contract_address env
      let snapshot ← migration_observations.snapshot_balances
        (core.iter.traits.collect.IntoIterator.Blanket debtIterator) env controller ⟨caps, ()⟩ .BeforeDebt
      let (funded, next) ← migrate_blend.execute_migration_debt_leg_loop caps env hub account cache
      external.blend.blend_repay_all env blendPool caller caps
      migrate_blend.reconcile_debt_refunds env funded next caller hub caps snapshot) := by
  simp [migrate_blend.execute_migration_debt_leg,
    aeneas_soroban_shim.Vec.is_empty, aeneas_soroban_shim.Vec.iter,
    core.iter.traits.iterator.Iterator.map.default]

/-- Every cap passed to the strategy borrow is strictly positive and uses
the requested hub and debt asset. Migration disables the strategy fee. -/
theorem borrow_cap_step (env : Env) (hub : U32) (asset : Address) (cap : I128)
    (rest : Caps) (account : types.Account) (cache : context.Context) :
    migrate_blend.execute_migration_debt_leg_loop.body env hub ((asset, cap) :: rest) account cache =
      (do
        massert (0 < cap.val)
        let (_, updated, next) ← strategies.borrow_into_controller env account
          {hub_id := hub, asset} cap false .Migrate cache
        ok (.cont (rest, updated, next))) := by
  simp [migrate_blend.execute_migration_debt_leg_loop.body, validation.require_positive_amount,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, IScalar.lt_equiv]


private abbrev addressIterator :=
  core.iter.traits.collect.IntoIterator.Blanket (iterInst Address)

private theorem snapshot_loop_step {S I : Type}
    (iterator : core.iter.traits.collect.IntoIterator S Address I)
    (env holder stage state initial) :
    migration_observations.snapshot_balances_loop iterator state env holder stage initial = (do
      let action ← migration_observations.snapshot_balances_loop.body iterator
        env holder stage state initial
      match action with
      | .done snapshot => ok snapshot
      | .cont (rest, updated) =>
        migration_observations.snapshot_balances_loop iterator rest env holder stage updated) := by
  conv =>
    lhs
    unfold migration_observations.snapshot_balances_loop
    rw [loop]
  congr 1
  funext action
  cases action with
  | done snapshot => rfl
  | cont args => rcases args with ⟨_, _⟩; rfl

open Classical in
private theorem append_fresh_lookup (initial : Snapshot) (asset target : Address) (balance : I128)
    (fresh : mapLookup initial asset = none) :
    mapLookup (initial ++ [(asset, balance)]) target =
      if target = asset then some balance else mapLookup initial target := by
  unfold mapLookup at *
  rw [List.find?_append]
  by_cases same : target = asset
  · subst target
    cases found : initial.find? (fun row => @decide (row.1 = asset) (Classical.propDecidable _)) with
    | none => simp
    | some row => rw [found] at fresh; simp at fresh
  · simp [Ne.symm same]
    cases initial.find? (fun row => @decide (row.1 = target) (Classical.propDecidable _)) <;> simp [same]

open Classical in
private theorem snapshot_reads_keys {S I Item : Type}
    (iterator : core.iter.traits.collect.IntoIterator S Address I)
    (encode : List Item → I) (project : Item → Address)
    (nextNil : iterator.iteratorInst.next (encode []) = ok (none, encode []))
    (nextCons : ∀ row rest, iterator.iteratorInst.next (encode (row :: rest)) =
      ok (some (project row), encode rest))
    (env : Env) (holder : Address) (stage : migration_observations.BalanceStage)
    (rows : List Item) (initial final : Snapshot)
    (recorded : ∀ asset value, mapLookup initial asset = some value →
      migration_observations.observe_balance env asset holder stage = ok value)
    (ran : migration_observations.snapshot_balances_loop iterator (encode rows)
      env holder stage initial = ok final) :
    ∀ asset, asset ∈ rows.map project ∨ (mapLookup initial asset).isSome →
      ∃ value, mapLookup final asset = some value ∧
        migration_observations.observe_balance env asset holder stage = ok value := by
  induction rows generalizing initial with
  | nil =>
    rw [snapshot_loop_step] at ran
    simp [migration_observations.snapshot_balances_loop.body, nextNil] at ran
    subst final
    intro asset present
    cases atKey : mapLookup initial asset with
    | none => simp [atKey] at present
    | some value => exact ⟨value, rfl, recorded asset value atKey⟩
  | cons row rest ih =>
    rw [snapshot_loop_step] at ran
    simp [migration_observations.snapshot_balances_loop.body, nextCons,
      aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
      aeneas_soroban_shim.Map.contains_key, map_get_eq] at ran
    cases seen : mapLookup initial (project row) with
    | some value =>
      simp [seen] at ran
      intro asset present
      apply ih initial recorded ran asset
      rcases present with current | retained
      · simp only [List.map_cons, List.mem_cons] at current
        rcases current with rfl | restMem
        · exact Or.inr (by simp [seen])
        · exact Or.inl restMem
      · exact Or.inr retained
    | none =>
      simp [seen] at ran
      obtain ⟨value, observed, ran⟩ := returned_from_bind ran
      rw [aeneas_soroban_shim.Map.set] at ran
      have fresh : initial.any (fun entry => @decide (entry.1 = project row) (Classical.propDecidable _)) = false := by
        cases found : initial.find? (fun entry => @decide (entry.1 = project row) (Classical.propDecidable _)) with
        | none =>
          exact List.any_eq_false.mpr (List.find?_eq_none.mp found)
        | some entry =>
          unfold mapLookup at seen
          rw [found] at seen
          simp at seen
      simp only [fresh, Bool.false_eq_true, ↓reduceIte, bind_ok] at ran
      have kept : ∀ asset value', mapLookup (initial ++ [(project row, value)]) asset = some value' →
          migration_observations.observe_balance env asset holder stage = ok value' := by
        intro asset value' stored
        rw [append_fresh_lookup initial (project row) asset value seen] at stored
        by_cases hit : asset = project row
        · simp [hit] at stored
          simpa [hit, ← stored] using observed
        · exact recorded asset value' (by simpa [hit] using stored)
      intro asset present
      apply ih (initial ++ [(project row, value)]) kept ran asset
      rw [append_fresh_lookup initial (project row) asset value seen]
      by_cases hit : asset = project row
      · simp [hit]
      · simp only [hit, ↓reduceIte]
        simpa [hit] using present

/-- On a successful pre-withdraw snapshot, each asset has the value returned
by its own token observation. The zero fallback cannot replace that value. -/
theorem withdrawal_snapshot_lookup (env : Env) (holder : Address) (assets : List Address)
    (snapshot : Snapshot)
    (ran : migration_observations.snapshot_balances addressIterator
      env holder assets .BeforeWithdraw = ok snapshot) :
    ∀ asset ∈ assets, ∃ value, aeneas_soroban_shim.Map.get snapshot asset = ok (some value) ∧
      migration_observations.observe_balance env asset holder .BeforeWithdraw = ok value := by
  intro asset member
  simp [migration_observations.snapshot_balances, aeneas_soroban_shim.Map.new,
    core.iter.traits.collect.IntoIterator.Blanket.into_iter] at ran
  obtain ⟨value, stored, observed⟩ := snapshot_reads_keys addressIterator id id
    (by rfl) (by intro row rest; rfl)
    env holder .BeforeWithdraw assets [] snapshot
    (by intro key amount found; simp [mapLookup] at found) ran asset
    (Or.inl (by simpa using member))
  exact ⟨value, by simp [map_get_eq, stored], observed⟩

/-- Debt caps carry the same asset addresses into the pre-borrow snapshot.
The amount field does not affect the balance read. -/
theorem debt_snapshot_lookup (env : Env) (holder : Address) (caps : Caps)
    (snapshot : Snapshot)
    (ran : migration_observations.snapshot_balances
      (core.iter.traits.collect.IntoIterator.Blanket debtIterator)
      env holder ⟨caps, ()⟩ .BeforeDebt = ok snapshot) :
    ∀ asset ∈ caps.map Prod.fst, ∃ value, aeneas_soroban_shim.Map.get snapshot asset = ok (some value) ∧
      migration_observations.observe_balance env asset holder .BeforeDebt = ok value := by
  intro asset member
  simp [migration_observations.snapshot_balances, aeneas_soroban_shim.Map.new,
    core.iter.traits.collect.IntoIterator.Blanket.into_iter] at ran
  obtain ⟨value, stored, observed⟩ := snapshot_reads_keys
    (core.iter.traits.collect.IntoIterator.Blanket debtIterator) (fun rows => ⟨rows, ()⟩) Prod.fst
    (by simp [
      core.iter.adapters.map.Map.Insts.CoreIterTraitsIteratorIterator.next,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next])
    (by
      intro row rest
      rcases row with ⟨asset, cap⟩
      simp [
        core.iter.adapters.map.Map.Insts.CoreIterTraitsIteratorIterator.next,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        migrate_blend.execute_migration_debt_leg.closure.Insts.CoreOpsFunctionFnMutTuplePairAddressI128Address.call_mut])
    env holder .BeforeDebt caps [] snapshot
    (by intro key amount found; simp [mapLookup] at found) ran asset (Or.inl member)
  exact ⟨value, by simp [map_get_eq, stored], observed⟩

end SourceBranches.ControllerMigrateBlend
