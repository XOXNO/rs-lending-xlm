import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerSupplyCreateAccount

/-- After authentication, payment aggregation, and the active-spoke check, the
zero-ID Supply route mints to the caller, widens the minted ID, and writes
the exact Normal metadata at that ID before position settlement. -/
def createsAccount : Prop :=
  ∀ env caller spoke assets aggregated cache nft spokeConfig activeCache token,
    risk.validation.entry_auth.require_authorized_caller env caller = ok () →
    payment_legs.aggregate_positive_payments env assets = ok aggregated →
    context.Context.new env = ok cache →
    1 ≤ spoke.val →
    context.Context.active_spoke cache spoke = ok (spokeConfig, activeCache) →
    storage.protocol.try_get_position_nft env = ok (some nft) →
    external.position_nft.PositionNftClient.mint ⟨env, nft⟩ caller = ok token →
    let id := core.convert.num.FromU64U32.from token
    let account : types.Account := ⟨caller, spoke, [], []⟩
    id.val = token.val ∧
    account_store.create_account_with env caller spoke .Normal cache .ActiveOnly = (do
      storage.set_account_meta env id ⟨spoke, .Normal⟩
      ok ((id, account), activeCache)) ∧
    positions.supply_entry.process_supply env caller 0#u64 spoke assets = (do
      storage.set_account_meta env id ⟨spoke, .Normal⟩
      positions.supply_entry.require_third_party_existing_supply env 0#u64 id caller account aggregated
      let (updated, cacheAfter) ←
        positions.supply_deposit.process_deposit env caller account aggregated activeCache
      let _ ← positions.finalize.finalize_position_flow env id updated cacheAfter .Supply false
      ok id)

theorem creates_account : createsAccount := by
  intro env caller spoke assets aggregated cache nft spokeConfig activeCache token
    authorized payments initialized nonzero active configured minted
  let id := core.convert.num.FromU64U32.from token
  let account : types.Account := ⟨caller, spoke, [], []⟩
  have positive : spoke ≥ 1#u32 := by
    exact nonzero
  have creation : account_store.create_account_with env caller spoke .Normal cache .ActiveOnly = (do
      storage.set_account_meta env id ⟨spoke, .Normal⟩
      ok ((id, account), activeCache)) := by
    simp [account_store.create_account_with, positive, massert, active,
      storage.protocol.get_position_nft, configured, core.option.Option.unwrap_or_else,
      external.position_nft.nft_mint_call, external.position_nft.PositionNftClient.new, minted,
      aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Map.new, id, account]
  refine ⟨core.convert.num.FromU64U32.from_val_eq token, creation, ?_⟩
  simp [positions.supply_entry.process_supply, authorized, payments, initialized,
    account_store.load_or_create_account, account_store.create_account, creation, Std.bind_assoc]
  rfl

end SourceBranches.ControllerSupplyCreateAccount
