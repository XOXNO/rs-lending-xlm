import ControllerAeneas.Proofs.SupplyEntry
import ControllerAeneas.Proofs.SupplyDeposit

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs

namespace SourceBranches.ControllerSupplyFollowup

local notation "supply" => positions.supply_entry.supply
local notation "topUp" => positions.supply_entry.require_third_party_existing_supply
local notation "prepareEntry" => positions.supply_deposit.prepare_supply_entry
local notation "prepareBatch" => positions.supply_deposit.prepare_supply_batch

private theorem top_up_admits_all_held_markets
    {env caller id resolvedId account payments} (existing : id ≠ 0#u64)
    (thirdParty : account_store.is_owner_or_delegate env resolvedId caller account.owner = ok false)
    (held : ∀ payment ∈ payments,
      aeneas_soroban_shim.Map.contains_key account.supply_positions payment.1 = ok true) :
    topUp env id resolvedId caller account payments = ok () := by
  have loop : positions.supply_entry.require_third_party_existing_supply_loop payments account.supply_positions =
      ok () := by
    rw [SupplyEntry.third_party_leg_results]
    induction payments with
    | nil => rfl
    | cons first rest ih =>
      have tail := ih (fun row member => held row (List.mem_cons_of_mem _ member))
      simpa [held first (List.mem_cons_self ..), massert] using tail
  simp [positions.supply_entry.require_third_party_existing_supply, existing, thirdParty,
    aeneas_soroban_shim.Vec.iter, loop]

/-- The non-owner/delegate route continues for an existing account when each
payment market is held. The original authority test stays false. The typed
entry proceeds to deposit and returns the resolved ID after finalization. -/
def permissionlessExistingTopUp : Prop :=
  ∀ env caller id spoke assets payments cache cachedAccount resolvedId account,
    pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok false →
    payment_legs.aggregate_positive_payments env assets = ok payments → context.Context.new env = ok cache →
    account_store.load_or_create_account env caller id spoke .Normal .Supply cache =
      ok ((resolvedId, account), cachedAccount) →
    id ≠ 0#u64 → account_store.is_owner_or_delegate env resolvedId caller account.owner = ok false →
    (∀ payment ∈ payments,
      aeneas_soroban_shim.Map.contains_key account.supply_positions payment.1 = ok true) →
    supply env caller id spoke assets = (do
      let (after, reached) ← positions.supply_deposit.process_deposit env caller account payments cachedAccount
      let _ ← positions.finalize.finalize_position_flow env resolvedId after reached .Supply false
      ok resolvedId)

theorem permissionless_existing_top_up : permissionlessExistingTopUp := by
  intro env caller id spoke assets payments cache cachedAccount resolvedId account
    unpaused authorized flash normalized opened loaded existing thirdParty held
  have advances := top_up_admits_all_held_markets existing thirdParty held
  rw [SupplyEntry.supply_executes_in_order]
  simp [unpaused, authorized, flash, normalized, opened, loaded, massert, advances,
    positions.finalize.finalize_position_flow, SupplyEntry.supply_persists_only_supply, Std.bind_assoc]

/-- The permissionless continuation returns the existing account ID once
the modeled deposit and finalization succeed. -/
theorem permissionless_return_of_successful_continuation {env caller id spoke assets account payments cache
    after deposited resolvedId finalCache}
    (continues : supply env caller id spoke assets = (do
      let (updated, reached) ← positions.supply_deposit.process_deposit env caller account payments cache
      let _ ← positions.finalize.finalize_position_flow env resolvedId updated reached .Supply false
      ok resolvedId))
    (depositedOk : positions.supply_deposit.process_deposit env caller account payments cache =
      ok (after, deposited))
    (finalized : positions.finalize.finalize_position_flow env resolvedId after deposited .Supply false =
      ok finalCache) :
    supply env caller id spoke assets = ok resolvedId := by
  simp [continues, depositedOk, finalized]

/-- The reached preparation prefix contains only successful real generated
entry calls, each passing its cache to the next entry. -/
inductive PreparedPrefix (env : aeneas_soroban_shim.Env)
    (caller : aeneas_soroban_shim.Address) (account : types.Account)
    (pool : aeneas_soroban_shim.Address) :
    context.Context → List (types.HubAssetKey × I128) → context.Context → Prop
  | nil (cache) : PreparedPrefix env caller account pool cache [] cache
  | cons {cache key amount rest entry next final}
      (ran : prepareEntry env caller account cache pool key amount = ok (entry, next))
      (later : PreparedPrefix env caller account pool next rest final) :
      PreparedPrefix env caller account pool cache ((key, amount) :: rest) final

/-- An absent listing stops the reached preparation step before its token
transfer and before constructing a Pool entry. -/
theorem prepare_entry_missing_listing {env caller account cache pool key amount}
    (missing : spokeAssetConfig account.spoke_id key = none) :
    prepareEntry env caller account cache pool key amount = fail .panic := by
  simp [positions.supply_deposit.prepare_supply_entry, context.Context.require_spoke_asset, missing]

/-- The actual ordered batch stops at the first missing listing after the
supplied successful prefix. Listing models and earlier gate admission are
external to the preparation proof. -/
def spokeAssetMissing : Prop :=
  ∀ env caller account pool cache prior reached key amount rest,
    PreparedPrefix env caller account pool cache prior reached →
    spokeAssetConfig account.spoke_id key = none →
    prepareBatch env caller account (prior ++ (key, amount) :: rest) cache pool = fail .panic

theorem spoke_asset_missing : spokeAssetMissing := by
  intro env caller account pool cache prior reached key amount rest prefixRan missing
  rw [SupplyDeposit.prepare_supply_batch_exact]
  generalize empty : ([] : List types.PoolSupplyEntry) = entries
  clear empty
  induction prefixRan generalizing entries with
  | nil =>
    simp [SupplyDeposit.prepareRows, prepare_entry_missing_listing missing]
  | cons ran _ ih =>
    simpa [SupplyDeposit.prepareRows, ran] using ih _

end SourceBranches.ControllerSupplyFollowup
