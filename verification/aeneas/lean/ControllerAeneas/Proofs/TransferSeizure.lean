import ControllerAeneas.Proofs.SpokeFlags
/-
Source-level action construction for Transfer liquidation.

The extracted function builds one Pool withdraw entry per seizure and then
hands the batch to opaque `positions.apply_withdraw_batch`.  This file proves
the exact ordered batch passed across that boundary.  It does not assign any
meaning to the Pool call or claim public endpoint effects.
-/
import ControllerAeneas.Proofs.ExistingCredit

open Aeneas Aeneas.Std Result
open controller_aeneas

namespace ControllerAeneas.Proofs

/-- A Transfer-mode Pool entry carries the plan leg's exact market, requested
token amount and protocol fee, together with the account's complete prior
supply-share position for that market. -/
def TransferActionOf (account : types.Account) (entry : types.SeizeEntry)
    (output : types.PoolWithdrawEntry) : Prop :=
  ∃ position : types.AccountPositionRaw,
    mapLookup account.supply_positions entry.hub_asset = some position ∧
    output.action.position.scaled_amount = position.scaled_amount ∧
    output.action.amount = entry.amount ∧
    output.action.hub_asset = entry.hub_asset ∧
    output.protocol_fee = entry.protocol_fee

private theorem apply_transfer_loop_nil (env : Env) (account : types.Account)
    (cache : context.Context) (entries : List types.PoolWithdrawEntry) :
    positions.liquidation.apply.apply_liquidation_seizures_loop
      [] env account cache entries = ok (account, cache, entries) := by
  unfold positions.liquidation.apply.apply_liquidation_seizures_loop
  rw [loop]
  simp [positions.liquidation.apply.apply_liquidation_seizures_loop.body,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

/-- The Transfer seizure loop preserves the account and modelled context and
appends exactly one ordered Pool withdraw entry per input seizure.  Eligibility
and position existence are the two checks performed before an entry is built. -/
theorem apply_transfer_loop_spec (env : Env) (account : types.Account)
    (cache : context.Context) :
    ∀ (seized : List types.SeizeEntry) (entries : List types.PoolWithdrawEntry),
      (∀ entry ∈ seized,
        spokeFlagsAllow account.spoke_id entry.hub_asset
          positions.FreezePolicy.SeizureLeg = true) →
      (∀ entry ∈ seized, ∃ position : types.AccountPositionRaw,
        mapLookup account.supply_positions entry.hub_asset = some position) →
      positions.liquidation.apply.apply_liquidation_seizures_loop
        seized env account cache entries ⦃ result =>
          result.1 = account ∧ result.2.1 = cache ∧
          ∃ appended,
            result.2.2 = entries ++ appended ∧
            List.Forall₂ (TransferActionOf account) seized appended ⦄ := by
  intro seized
  induction seized with
  | nil =>
      intro entries _ _
      rw [apply_transfer_loop_nil]
      simp
  | cons entry remaining ih =>
      intro entries flags positionLookups
      have flag := flags entry (by simp)
      obtain ⟨position, positionLookup⟩ := positionLookups entry (by simp)
      have remainingFlags : ∀ item ∈ remaining,
          spokeFlagsAllow account.spoke_id item.hub_asset
            positions.FreezePolicy.SeizureLeg = true :=
        fun item member => flags item (by simp [member])
      have remainingPositions : ∀ item ∈ remaining, ∃ raw : types.AccountPositionRaw,
          mapLookup account.supply_positions item.hub_asset = some raw :=
        fun item member => positionLookups item (by simp [member])
      unfold positions.liquidation.apply.apply_liquidation_seizures_loop
      rw [loop]
      dsimp only
      rw [positions.liquidation.apply.apply_liquidation_seizures_loop.body]
      simp only [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        bind_ok]
      simp [ControllerAeneas.Proofs.SpokeFlags.enforce_spoke_flags_exact, flag,
        types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
        core.clone.impls.CloneU32.clone,
        aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
        map_get_eq, positionLookup, validation.expect_invariant,
        core.option.Option.unwrap_or_else]
      step with account_position_from_spec position
        as ⟨typed, typedScaled, typedThreshold, typedBonus, typedLtv, typedFees⟩
      simp only [positions.make_pool_action, core.convert.IntoFrom.into,
        types.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from,
        math.fp.Ray.raw, bind_ok, aeneas_soroban_shim.Vec.push_back]
      let action : types.PoolAction :=
        { position := { scaled_amount := typed.scaled_amount },
          amount := entry.amount, hub_asset := entry.hub_asset }
      let output : types.PoolWithdrawEntry :=
        { action := action, protocol_fee := entry.protocol_fee }
      have tail := ih (entries ++ [output]) remainingFlags remainingPositions
      unfold positions.liquidation.apply.apply_liquidation_seizures_loop at tail
      dsimp only at tail
      apply WP.spec_mono tail
      rintro ⟨account', cache', outputs⟩
        ⟨accountUnchanged, cacheUnchanged, appended, outputShape, outputRelation⟩
      refine ⟨accountUnchanged, cacheUnchanged, output :: appended, ?_, ?_⟩
      · rw [outputShape]
        simp [output]
      · exact List.Forall₂.cons
          ⟨position, positionLookup, typedScaled, rfl, rfl, rfl⟩ outputRelation

/-- Before the external Pool batch, `apply_liquidation_seizures` is exactly:
build the ordered Transfer entries described by `TransferActionOf`, then call
`apply_withdraw_batch` with liquidation kind and `LiqSeize` action. -/
theorem apply_liquidation_seizures_eq (env : Env)
    (liquidator : aeneas_soroban_shim.Address) (account : types.Account)
    (seized : List types.SeizeEntry) (cache : context.Context)
    (flags : ∀ entry ∈ seized,
      spokeFlagsAllow account.spoke_id entry.hub_asset
        positions.FreezePolicy.SeizureLeg = true)
    (positionLookups : ∀ entry ∈ seized, ∃ position : types.AccountPositionRaw,
      mapLookup account.supply_positions entry.hub_asset = some position) :
    ∃ entries : List types.PoolWithdrawEntry,
      List.Forall₂ (TransferActionOf account) seized entries ∧
      positions.liquidation.apply.apply_liquidation_seizures
        env liquidator account seized cache =
        (do
          let (_, account', cache') ← positions.apply_withdraw_batch env account liquidator
            positions.WithdrawKind.Liquidation events.PositionAction.LiqSeize entries cache
          ok (account', cache')) := by
  have loopSpec := apply_transfer_loop_spec env account cache seized [] flags positionLookups
  obtain ⟨result, loopReturns, accountUnchanged, cacheUnchanged,
      entries, entriesShape, entriesRelation⟩ := spec_imp_eq_ok loopSpec
  obtain ⟨loopAccount, loopCache, loopEntries⟩ := result
  simp only at accountUnchanged cacheUnchanged entriesShape
  refine ⟨entries, entriesRelation, ?_⟩
  unfold positions.liquidation.apply.apply_liquidation_seizures
  simp [aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Vec.iter,
    loopReturns, accountUnchanged, cacheUnchanged, entriesShape]

/-- A returned liquidation plan supplies the position-existence premise for
the Transfer action builder.  Thus the only remaining source-level admission
premise is the plan's seizure-flag check; Pool execution stays opaque. -/
theorem apply_returned_plan_transfer_eq (env : Env)
    (liquidator : aeneas_soroban_shim.Address) (account : types.Account)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (planCache planCache' applyCache : context.Context)
    (plan : positions.liquidation.math.LiquidationPlan)
    (keysUnique : ((account.supply_positions :
      List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup)
    (planReturns : positions.liquidation.plan.build_liquidation_plan
      env account payments planCache = ok (plan, planCache'))
    (flags : ∀ entry ∈ (plan.seized : List types.SeizeEntry),
      spokeFlagsAllow account.spoke_id entry.hub_asset
        positions.FreezePolicy.SeizureLeg = true) :
    ∃ entries : List types.PoolWithdrawEntry,
      List.Forall₂ (TransferActionOf account) plan.seized entries ∧
      positions.liquidation.apply.apply_liquidation_seizures
        env liquidator account plan.seized applyCache =
        (do
          let (_, account', cache') ← positions.apply_withdraw_batch env account liquidator
            positions.WithdrawKind.Liquidation events.PositionAction.LiqSeize entries applyCache
          ok (account', cache')) := by
  obtain ⟨entriesWithinHoldings, -⟩ :=
    build_liquidation_plan_seized_le_held env account payments planCache planCache' plan
      keysUnique planReturns
  apply apply_liquidation_seizures_eq env liquidator account plan.seized applyCache flags
  intro entry member
  obtain ⟨position, lookup, -, -⟩ := entriesWithinHoldings entry member
  exact ⟨position, lookup⟩

end ControllerAeneas.Proofs
