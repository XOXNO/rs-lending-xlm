import SourceBranches.WaveControllerAccountGuards

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.AccountLoad
open controller_aeneas.positions.liquidation

namespace SourceBranches.WaveControllerLiquidationEntry

/-- Liquidation forwards caller authorization failure before inspecting the
flash flag, target or requested receiver. -/
def liquidatorAuthorization : Prop :=
  ∀ env caller target payments mode error,
    aeneas_soroban_shim.Address.require_auth caller = fail error →
    admit_liquidation env caller target payments mode = fail error

theorem liquidator_authorization : liquidatorAuthorization := by
  intro env caller target payments mode error rejected
  simp [admit_liquidation, rejected]

/-- A missing target rejects after authorization and the flash guard, before
Context construction, payment validation, or any credit receiver work. -/
def liquidationAccountMissing : Prop :=
  ∀ env caller target payments mode,
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    risk.validation.entry_auth.require_not_flash_loaning env = ok () →
    (storage.try_get_account_meta env target = ok none ∨
      ∃ metadata, storage.try_get_account_meta env target = ok (some metadata) ∧
        storage.try_account_owner env target = ok none) →
    admit_liquidation env caller target payments mode = fail .panic

theorem liquidation_account_missing : liquidationAccountMissing := by
  intro env caller target payments mode authorized noFlash missing
  simp [admit_liquidation, authorized, noFlash, mandatory_account_absent missing]

/-- An existing Credit receiver must satisfy the distinct-ID, matching-spoke
and Normal-mode load; even then only its NFT owner or active delegate may
receive supply shares. -/
def creditReceiverEntitlement : Prop :=
  ∀ env caller target borrower cache id receiver,
    id ≠ 0#u64 →
    _root_.positions.liquidation.load_credit_receiver env target borrower id = ok receiver →
    WaveControllerAccountGuards.denied env id caller receiver.owner →
    resolve_seize_receiver env caller target borrower (.Credit id) cache = fail .assertionFailure

theorem credit_receiver_entitlement : creditReceiverEntitlement := by
  intro env caller target borrower cache id receiver existing loaded denied
  simp [resolve_seize_receiver, existing, loaded, WaveControllerAccountGuards.reject_unentitled denied]

/-- Credit(0) uses the borrower's spoke even when the spoke is deprecated.
It mints to the authorized liquidator and writes Normal metadata for the
same widened ID before returning an initially empty receiver. -/
def creditCreatesReceiver : Prop :=
  ∀ env caller target borrower cache spokeConfig ready nft token,
    1 ≤ borrower.spoke_id.val →
    context.Context.spoke_config cache borrower.spoke_id = ok (spokeConfig, ready) →
    storage.protocol.try_get_position_nft env = ok (some nft) →
    external.position_nft.PositionNftClient.mint ⟨env, nft⟩ caller = ok token →
    let id := core.convert.num.FromU64U32.from token
    let receiver : types.Account := ⟨caller, borrower.spoke_id, [], []⟩
    id.val = token.val ∧
    resolve_seize_receiver env caller target borrower (.Credit 0#u64) cache = (do
      storage.set_account_meta env id ⟨borrower.spoke_id, .Normal⟩
      ok (some (id, receiver), ready))

theorem credit_creates_receiver : creditCreatesReceiver := by
  intro env caller target borrower cache spokeConfig ready nft token valid configured nftRead minted
  refine ⟨core.convert.num.FromU64U32.from_val_eq token, ?_⟩
  have positive : borrower.spoke_id ≥ 1#u32 := valid
  simp [resolve_seize_receiver, account_store.create_account_with, positive, massert,
    configured, storage.protocol.get_position_nft, nftRead, core.option.Option.unwrap_or_else,
    external.position_nft.nft_mint_call, external.position_nft.PositionNftClient.new, minted,
    aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Map.new, Std.bind_assoc]

/-- The generated entry checks admission, plans and measures repayment,
then scales seized collateral against the measured USD receipt. Transfer
pays collateral, while Credit moves net shares and finalizes the receiving
account. Both publish measured repayment and finish the borrower's
cleanup before returning the resolved receiver ID, or zero for Transfer. -/
def admittedLiquidationOutcome : Prop :=
  ∀ env caller target payments mode,
    process_liquidation env caller target payments mode = (do
      let (borrower, initial, receiver) ← admit_liquidation env caller target payments mode
      let (plan, priced) ← plan.build_liquidation_plan env borrower payments initial
      let offered ← if plan.repayment.full_close then do
          let amounts ← payment_legs.aggregate_positive_payments env payments
          ok (some amounts)
        else ok none
      let result ← math.LiquidationPlan.into_result plan
      validation.require_non_empty_payments env result.repaid
      let (received, repaid, repayCache) ←
        apply.apply_liquidation_repayments env caller borrower result.repaid offered priced
      let planned ← math.sum_repaid_usd env result.repaid
      let allowed ← math.scale_seizures_to_received env result.seized received planned
      let (settled, settledCache, newReceiver) ← match receiver with
        | none => do
          let (after, next) ← apply.apply_liquidation_seizures env caller repaid allowed repayCache
          ok (after, next, none)
        | some pair =>
          let (id, recipient) := pair
          do
          let fresh ← types.SeizeMode.Insts.CoreCmpPartialEqSeizeMode.eq mode (.Credit 0#u64)
          let checked ← apply.require_credit_position_limit env recipient allowed fresh repayCache
          let (after, credited, next) ←
            apply.apply_liquidation_share_credit env repaid recipient allowed checked
          ok (after, next, some (id, credited))
      events.LiquidationEvent.publish ⟨caller, target, received, result.bonus_bps⟩ env
      let (totals, valued) ← risk.totals.calculate_account_risk_totals env settledCache
        settled.supply_positions settled.borrow_positions
      let written ← positions.finalize.finalize_position_flow env target settled valued .Both false
      let (finished, returnedReceiver) ← match newReceiver with
        | none => ok (written, none)
        | some pair =>
          let (id, recipient) := pair
          do
          let recorded ← apply.record_share_credit_updates env recipient allowed written
          let final ← positions.finalize.finalize_position_flow env id recipient recorded .Supply false
          ok (final, newReceiver)
      let _ ← apply.check_bad_debt_after_liquidation env finished target settled totals
      ok ((returnedReceiver.map Prod.fst).getD 0#u64))

theorem admitted_liquidation_outcome : admittedLiquidationOutcome := by
  intro env caller target payments mode
  have returned (receiver : Option (U64 × types.Account)) :
      core.option.Option.map_or
        process_liquidation.closure_1.Insts.CoreOpsFunctionFnOnceTuplePairU64AccountU64
        receiver 0#u64 () = ok ((receiver.map Prod.fst).getD 0#u64) := by
    cases receiver <;> rfl
  simp [process_liquidation, core.bool.Bool.then,
    process_liquidation.closure.Insts.CoreOpsFunctionFnOnceTupleVecPairHubAssetKeyI128.call_once,
    core.option.Option.as_ref, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
    math.fp.Wad.raw, returned]
  congr 1

end SourceBranches.WaveControllerLiquidationEntry
