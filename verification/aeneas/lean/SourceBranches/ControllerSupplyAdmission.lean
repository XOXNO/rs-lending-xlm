import ControllerAeneas.Proofs.SupplyEntry
import ControllerAeneas.Proofs.SupplyDeposit
import ControllerAeneas.Proofs.SupplyMerge

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs

namespace SourceBranches.ControllerSupplyAdmission

def controllerPaused : Prop :=
  ∀ env caller id spoke assets error,
    pausable.when_not_paused env = fail error →
    positions.supply_entry.supply env caller id spoke assets = fail error

theorem controller_paused : controllerPaused := by
  intro env caller id spoke assets error paused
  exact SupplyEntry.pause_error paused

def callerAuthorization : Prop :=
  ∀ env caller id spoke assets error,
    pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = fail error →
    positions.supply_entry.supply env caller id spoke assets = fail error

theorem caller_authorization : callerAuthorization := by
  intro env caller id spoke assets error unpaused denied
  exact SupplyEntry.auth_error unpaused denied

private theorem prepared_entry_market
    {env caller account cache pool market requested entry next}
    (ran : positions.supply_deposit.prepare_supply_entry env caller account cache pool market
      requested = ok (entry, next)) :
    entry.action.hub_asset = market := by
  have steps := ran
  unfold positions.supply_deposit.prepare_supply_entry at steps
  obtain ⟨⟨listing, listedCache⟩, listed, steps⟩ := SupplyRefresh.returned_from_bind steps
  obtain ⟨received, measured, _⟩ := SupplyRefresh.returned_from_bind steps
  have returned := SupplyDeposit.prepare_entry_uses_receipt env caller account cache pool market
    requested listing listedCache received listed measured
  have same := congrArg
    (fun (result : types.PoolSupplyEntry × context.Context) => result.1.action.hub_asset)
    (Result.ok_injective (ran.symm.trans returned))
  exact same

private theorem prepared_markets
    {env caller account pool cache before next entries}
    (rows : List (types.HubAssetKey × I128))
    (ran : SupplyDeposit.prepareRows env caller account pool rows cache before = ok (entries, next)) :
    entries.map (·.action.hub_asset) = before.map (·.action.hub_asset) ++ rows.map Prod.fst := by
  induction rows generalizing cache before with
  | nil =>
    simp only [SupplyDeposit.prepareRows, ok.injEq, Prod.mk.injEq] at ran
    simp [← ran.1]
  | cons row rest ih =>
    obtain ⟨market, requested⟩ := row
    rw [SupplyDeposit.prepareRows] at ran
    obtain ⟨⟨entry, after⟩, first, tail⟩ := SupplyRefresh.returned_from_bind ran
    have tailMarkets := ih tail
    simpa [prepared_entry_market first, List.append_assoc] using tailMarkets

private theorem returned_vec_length {α : Type} {rows : List α} {count : U32}
    (ran : aeneas_soroban_shim.Vec.len rows = ok count) :
    count.val = rows.length ∧ rows.length < 2 ^ 32 := by
  unfold aeneas_soroban_shim.Vec.len UScalar.tryMk at ran
  have bound := UScalar.tryMkOpt_eq .U32 rows.length
  cases decoded : UScalar.tryMkOpt .U32 rows.length with
  | none => simp [decoded, Result.ofOption] at ran
  | some value =>
    rw [decoded] at bound
    simp only [decoded, Result.ofOption, ok.injEq] at ran
    subst count
    exact ⟨bound.1, by simpa [← bound.1] using U32.lt_succ_max value⟩

private theorem returned_merge_is_paired {env account cache entries mutations after afterCache}
    (ran : positions.supply_deposit.merge_supply_batch env account entries mutations cache =
      ok (after, afterCache)) :
    entries.length < 2 ^ 32 ∧ mutations.length = entries.length := by
  rw [SupplyMergeBatch.merge_supply_batch_eq] at ran
  obtain ⟨resultCount, resultSize, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨entryCount, entrySize, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨_, accepted, _⟩ := SupplyRefresh.returned_from_bind ran
  have countsEqual : resultCount = entryCount := by
    by_contra different
    simp [massert, different] at accepted
  obtain ⟨entryLength, fits⟩ := returned_vec_length entrySize
  obtain ⟨resultLength, _⟩ := returned_vec_length resultSize
  exact ⟨fits, resultLength.symm.trans (countsEqual ▸ entryLength)⟩

/-- Every successful typed Supply entry determines the aggregation, account
resolution, ordered Pool requests and returned mutations. It credits each
funded market with the paired Pool shares and persists the resulting map
under the resolved ID. The typed theorem starts after SDK decoding. -/
def admitted : Prop :=
  ∀ env caller id spoke (assets : List (types.HubAssetKey × I128)) returnedId,
    positions.supply_entry.supply env caller id spoke assets = ok returnedId →
    ∃ (payments : List (types.HubAssetKey × I128)) (initialCache loadedCache : context.Context)
      (original funded final : types.Account) (pool : aeneas_soroban_shim.Address)
      (resolved prepared merged : context.Context)
      (entries : List types.PoolSupplyEntry) (mutations : List types.PoolPositionMutation),
      payment_legs.aggregate_positive_payments env assets = ok payments ∧
      account_store.load_or_create_account env caller id spoke .Normal .Supply initialCache =
        ok ((returnedId, original), loadedCache) ∧
      positions.supply_entry.require_third_party_existing_supply env id returnedId caller original
        payments = ok () ∧
      SupplyDeposit.prepareRows env caller funded pool payments resolved [] = ok (entries, prepared) ∧
      entries.map (·.action.hub_asset) = payments.map Prod.fst ∧
      external.pool.pool_supply_call env pool entries = ok mutations ∧
      mutations.length = entries.length ∧
      positions.supply_deposit.merge_supply_batch env funded entries mutations prepared =
        ok (final, merged) ∧
      (∀ row ∈ entries.zip mutations,
        heldSupplyShares final row.1.action.hub_asset = row.2.position.scaled_amount) ∧
      storage.set_supply_positions env returnedId final.supply_positions = ok ()

theorem admitted_from_typed_success : admitted := by
  intro env caller id spoke assets returnedId ran
  rw [SupplyEntry.supply_executes_in_order] at ran
  obtain ⟨_, _, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨_, _, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨_, _, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨_, _, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨payments, aggregated, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨initial, _, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨⟨⟨accountId, original⟩, loadedCache⟩, loaded, ran⟩ :=
    SupplyRefresh.returned_from_bind ran
  obtain ⟨_, topUp, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨⟨final, merged⟩, deposited, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨_, _, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨written, stored, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨_, _, ran⟩ := SupplyRefresh.returned_from_bind ran
  obtain ⟨_, _, ran⟩ := SupplyRefresh.returned_from_bind ran
  have exactId : accountId = returnedId := Result.ok_injective ran
  subst accountId
  cases written
  rw [SupplyDeposit.deposit_orders_effects] at deposited
  obtain ⟨_, _, deposited⟩ := SupplyRefresh.returned_from_bind deposited
  obtain ⟨⟨funded, _⟩, _, deposited⟩ := SupplyRefresh.returned_from_bind deposited
  obtain ⟨⟨pool, resolved⟩, _, deposited⟩ := SupplyRefresh.returned_from_bind deposited
  obtain ⟨⟨entries, prepared⟩, batch, deposited⟩ := SupplyRefresh.returned_from_bind deposited
  obtain ⟨mutations, returned, folded⟩ := SupplyRefresh.returned_from_bind deposited
  obtain ⟨fits, paired⟩ := returned_merge_is_paired folded
  have markets : entries.map (·.action.hub_asset) = payments.map Prod.fst := by
    simpa only [List.map_nil, List.nil_append] using prepared_markets payments batch
  have distinct := (SupplyPayments.successful_batch_exact env assets payments aggregated).2.2.1
  have distinctPairs : ((entries.zip mutations).map (·.1.action.hub_asset)).Nodup := by
    have projected : (entries.zip mutations).map Prod.fst = entries :=
      List.map_fst_zip (by omega)
    have pairMarkets : ((entries.zip mutations).map (·.1.action.hub_asset)) = payments.map Prod.fst := by
      calc
        _ = ((entries.zip mutations).map Prod.fst).map (·.action.hub_asset) := by
          simp [List.map_map, Function.comp_def]
        _ = _ := by rw [projected, markets]
    exact pairMarkets ▸ distinct
  exact ⟨payments, initial, loadedCache, original, funded, final, pool, resolved, prepared,
    merged, entries, mutations, aggregated, loaded, topUp, batch, markets, returned, paired,
    folded, SupplyMerge.merge_supply_batch_credits_pool fits paired distinctPairs folded, stored⟩

end SourceBranches.ControllerSupplyAdmission
