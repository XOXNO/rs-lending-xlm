import ControllerAeneas.Proofs.SupplyPayments

open Aeneas Aeneas.Std Result ControlFlow controller_aeneas

namespace ControllerAeneas.Proofs.SupplyEntry

local notation "supply" => positions.supply_entry.supply
local notation "persistPositions" => positions.finalize.persist_account_positions
local notation "topUp" => positions.supply_entry.require_third_party_existing_supply
local notation "verifyLegs" => positions.supply_entry.require_third_party_existing_supply_loop

/-- Supply writes only its position map, then renews account TTL. -/
theorem supply_persists_only_supply (env id account) :
    persistPositions env id account .Supply false = (do
      storage.set_supply_positions env id account.supply_positions
      storage.renew_user_account env id) := by
  have unit_result : (fun _ : Unit => ok ()) = (ok : Unit → Result Unit) := by
    funext value
    cases value
    rfl
  simp [positions.finalize.persist_account_positions, core.cmp.PartialEq.ne.trait_default,
    core.cmp.PartialEq.ne.default, positions.finalize.PositionSides.Insts.CoreCmpPartialEqPositionSides.eq,
    positions.finalize.PositionSides.read_discriminant, Std.bind_assoc, unit_result]

/-- Result of the actual typed entry after Soroban argument decoding. The
effect results are abstract here. Their evaluation order and data flow
come from the production body translated by Charon and Aeneas. -/
theorem supply_executes_in_order (env caller id spoke assets) :
    supply env caller id spoke assets = (do
      pausable.when_not_paused env
      aeneas_soroban_shim.Address.require_auth caller
      let flash ← storage.is_flash_loan_ongoing env
      massert (¬ flash)
      let payments ← payment_legs.aggregate_positive_payments env assets
      let cache ← context.Context.new env
      let ((resolvedId, before), cachedAccount) ←
        account_store.load_or_create_account env caller id spoke .Normal .Supply cache
      topUp env id resolvedId caller before payments
      let (after, deposited) ← positions.supply_deposit.process_deposit env caller before payments cachedAccount
      let withUsage ← context.Context.persist_spoke_usage deposited
      storage.set_supply_positions env resolvedId after.supply_positions
      storage.renew_user_account env resolvedId
      let _ ← context.Context.emit_position_batch withUsage resolvedId after
      ok resolvedId) := by
  simp only [positions.supply_entry.supply, positions.supply_entry.process_supply,
    risk.validation.entry_auth.require_authorized_caller,
    risk.validation.entry_auth.require_not_flash_loaning, positions.finalize.finalize_position_flow,
    supply_persists_only_supply, Std.bind_assoc]

/-- The modeled cache starts empty after successful Controller instance renewal. -/
theorem supply_context_renews_first (env) :
    context.Context.new env = (do
      storage.renew_controller_instance env
      ok ⟨env, [], []⟩) := by
  simp [context.Context.new, context.Context.new_view, aeneas_soroban_shim.Map.new,
    aeneas_soroban_shim.Env.Insts.CoreCloneClone.clone]

private theorem verify_legs_step (supplyMap) (payments) :
    verifyLegs payments supplyMap = (do
      let step ← positions.supply_entry.require_third_party_existing_supply_loop.body supplyMap payments
      match step with
      | .done result => ok result
      | .cont rest => verifyLegs rest supplyMap) := by
  conv => lhs; unfold positions.supply_entry.require_third_party_existing_supply_loop; rw [loop]
  congr 1
  funext result
  cases result <;> rfl

/-- The extracted third-party loop rejects the first market absent from the
loaded supply map. It returns normally exactly when all requested keys exist. -/
theorem third_party_leg_results (supplyMap)
    (payments : List (types.HubAssetKey × I128)) :
    verifyLegs payments supplyMap = payments.foldr (fun payment next => do
      let present ← aeneas_soroban_shim.Map.contains_key supplyMap payment.1
      massert present
      next) (ok ()) := by
  induction payments with
  | nil =>
    rw [verify_legs_step]
    simp [positions.supply_entry.require_third_party_existing_supply_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  | cons payment rest ih =>
    rcases payment with ⟨key, amount⟩
    rw [verify_legs_step]
    simp only [positions.supply_entry.require_third_party_existing_supply_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      SupplyPayments.clone_key, bind_ok, List.foldr_cons]
    simp [aeneas_soroban_shim.Map.contains_key, aeneas_soroban_shim.Map.get, massert, ih]

/-- The modeled pause outcome precedes caller authorization and input checks. -/
theorem pause_error {env caller id spoke assets error}
    (paused : pausable.when_not_paused env = fail error) :
    supply env caller id spoke assets = fail error := by
  simp [supply_executes_in_order, paused]

/-- After pause admission the caller error precedes the flash read. -/
theorem auth_error {env caller id spoke assets error}
    (unpaused : pausable.when_not_paused env = ok ())
    (denied : aeneas_soroban_shim.Address.require_auth caller = fail error) :
    supply env caller id spoke assets = fail error := by
  simp [supply_executes_in_order, unpaused, denied]

def flashInProgress : Prop :=
  ∀ env caller id spoke assets, pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok true →
    supply env caller id spoke assets = fail .assertionFailure

theorem flash_in_progress : flashInProgress := by
  intro env caller id spoke assets unpaused authorized active
  simp [supply_executes_in_order, unpaused, authorized, active, massert]

/-- Payment errors propagate after the three entry guards and before any TTL
renewal or account resolution. -/
theorem payment_error {env caller id spoke assets error}
    (unpaused : pausable.when_not_paused env = ok ())
    (authorized : aeneas_soroban_shim.Address.require_auth caller = ok ())
    (inactive : storage.is_flash_loan_ongoing env = ok false)
    (rejected : payment_legs.aggregate_positive_payments env assets = fail error) :
    supply env caller id spoke assets = fail error := by
  simp [supply_executes_in_order, unpaused, authorized, inactive, massert, rejected]

def emptyPayments : Prop :=
  ∀ env caller id spoke, pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok false →
    supply env caller id spoke [] = fail .assertionFailure

theorem empty_payments : emptyPayments := by
  intro env caller id spoke unpaused authorized inactive
  exact payment_error unpaused authorized inactive (SupplyPayments.empty_batch_rejected env)

open SupplyPayments in
def nonpositivePayment : Prop :=
  ∀ env caller id spoke assets, pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok false →
    planSupplyPayments assets = .error .nonpositive →
    supply env caller id spoke assets = fail .assertionFailure

theorem nonpositive_payment : nonpositivePayment := by
  intro env caller id spoke assets unpaused authorized inactive nonpositive
  apply payment_error unpaused authorized inactive
  simpa only [nonpositive, SupplyPayments.PaymentRejection.extractedError] using
    SupplyPayments.aggregate_batch_matches_plan env assets

open SupplyPayments in
def duplicateSumOverflow : Prop :=
  ∀ env caller id spoke assets, pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok false →
    planSupplyPayments assets = .error .overflow →
    supply env caller id spoke assets = fail .panic

theorem duplicate_sum_overflow : duplicateSumOverflow := by
  intro env caller id spoke assets unpaused authorized inactive overflow
  apply payment_error unpaused authorized inactive
  simpa only [overflow, SupplyPayments.PaymentRejection.extractedError] using
    SupplyPayments.aggregate_batch_matches_plan env assets

private theorem missing_market_rejected (supplyMap)
    (payments : List (types.HubAssetKey × I128))
    (missing : ∃ payment ∈ payments,
      aeneas_soroban_shim.Map.contains_key supplyMap payment.1 = ok false) :
    verifyLegs payments supplyMap = fail .assertionFailure := by
  rw [third_party_leg_results]
  induction payments with
  | nil => simp at missing
  | cons first rest ih =>
    obtain ⟨present, read⟩ : ∃ present,
        aeneas_soroban_shim.Map.contains_key supplyMap first.1 = ok present := by
      unfold aeneas_soroban_shim.Map.contains_key aeneas_soroban_shim.Map.get
      simp only [bind_ok]
      exact ⟨_, rfl⟩
    cases present
    · simp [List.foldr_cons, read, massert]
    · have tailMissing : ∃ payment ∈ rest,
          aeneas_soroban_shim.Map.contains_key supplyMap payment.1 = ok false := by
        obtain ⟨payment, member, absent⟩ := missing
        rcases List.mem_cons.mp member with rfl | inRest
        · rw [read] at absent
          simp at absent
        · exact ⟨payment, inRest, absent⟩
      simpa [List.foldr_cons, read, massert] using ih tailMissing

def thirdPartyNewLeg : Prop :=
  ∀ env caller id spoke assets payments cache cachedAccount resolvedId account,
    pausable.when_not_paused env = ok () →
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok false →
    payment_legs.aggregate_positive_payments env assets = ok payments →
    context.Context.new env = ok cache →
    account_store.load_or_create_account env caller id spoke .Normal .Supply cache =
      ok ((resolvedId, account), cachedAccount) →
    id ≠ 0#u64 →
    account_store.is_owner_or_delegate env resolvedId caller account.owner = ok false →
    (∃ payment ∈ payments,
      aeneas_soroban_shim.Map.contains_key account.supply_positions payment.1 = ok false) →
    supply env caller id spoke assets = fail .assertionFailure

theorem third_party_new_leg : thirdPartyNewLeg := by
  intro env caller id spoke assets payments cache cachedAccount resolvedId account
    unpaused authorized flash aggregated opened loaded existing thirdParty missing
  have rejects : topUp env id resolvedId caller account payments = fail .assertionFailure := by
    simp [positions.supply_entry.require_third_party_existing_supply, existing, thirdParty,
      aeneas_soroban_shim.Vec.iter, missing_market_rejected _ _ missing]
  simp [supply_executes_in_order, unpaused, authorized, flash, aggregated, opened, loaded,
    massert, rejects]

/-- After the new-account split, Supply loads its actual stored account
once and admits precisely the same spoke. Here the Rust contract error is
represented by Aeneas as an assertion failure. -/
theorem existing_supply_load (env caller id spoke cache) (existing : id ≠ 0#u64) :
    account_store.load_or_create_account env caller id spoke .Normal .Supply cache =
      (do
        let account ← storage.get_account env id
        if account.spoke_id = spoke then ok ((id, account), cache)
        else fail .assertionFailure) := by
  simp only [account_store.load_or_create_account, existing, ↓reduceIte]
  congr 1
  funext account
  by_cases same : account.spoke_id = spoke
  · simp [account_store.require_spoke_match, same, massert]
  · have different : spoke ≠ account.spoke_id := Ne.symm same
    simp [account_store.require_spoke_match, same, different, massert]

end ControllerAeneas.Proofs.SupplyEntry
