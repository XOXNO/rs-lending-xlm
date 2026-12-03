import SourceBranches.ControllerRevenue
import ControllerAeneas.Proofs.SupplyRefresh

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.SupplyRefresh (returned_from_bind)
open SourceBranches.ControllerRevenue (claimEvent)

namespace SourceBranches.ControllerRevenueOrder

/-- The returned amount is the exact difference between the two
observations used by the generated market handler. -/
def ReceiptObservations (env : aeneas_soroban_shim.Env) (caller : aeneas_soroban_shim.Address)
    (market : types.HubAssetKey)
    (receipt : I128) : Prop :=
  ∃ accumulator controller before after,
    storage.try_get_accumulator env = ok (some accumulator) ∧
    aeneas_soroban_shim.Env.current_contract_address env = ok controller ∧
    aeneas_soroban_shim.token.Client.balance (env, market.asset) controller = ok before ∧
    revenue_balance_after_claim env market.asset controller = ok after ∧
    receipt.val = after.val - before.val ∧
    (0 < receipt.val → ∃ forwarded,
      payment_legs.transfer_amount_measured env market.asset controller accumulator receipt
        .AmountMustBePositive = ok forwarded ∧
      events.ClaimRevenueEvent.publish (claimEvent caller accumulator market receipt) env = ok ())

private theorem returned_measurement {env caller market cache receipt next}
    (ran : markets.claim_revenue_for_asset env caller market cache = ok (receipt, next)) :
    ReceiptObservations env caller market receipt := by
  unfold markets.claim_revenue_for_asset at ran
  obtain ⟨lookup, configured, ran⟩ := returned_from_bind ran
  obtain ⟨accumulator, chosen, ran⟩ := returned_from_bind ran
  have found : lookup = some accumulator := by
    cases lookup with
    | none =>
      simp [core.option.Option.unwrap_or_else,
        markets.claim_revenue_for_asset.closure.Insts.CoreOpsFunctionFnOnceTupleAddress.call_once] at chosen
    | some value => simp_all [core.option.Option.unwrap_or_else]
  obtain ⟨⟨_, _⟩, _, ran⟩ := returned_from_bind ran
  obtain ⟨controller, address, ran⟩ := returned_from_bind ran
  simp only [aeneas_soroban_shim.token.Client.new, bind_ok] at ran
  obtain ⟨before, firstRead, ran⟩ := returned_from_bind ran
  obtain ⟨_, _, ran⟩ := returned_from_bind ran
  obtain ⟨amount, measured, ran⟩ := returned_from_bind ran
  have returned : amount = receipt ∧ (0 < amount.val → ∃ forwarded,
      payment_legs.transfer_amount_measured env market.asset controller accumulator amount
        .AmountMustBePositive = ok forwarded ∧
      events.ClaimRevenueEvent.publish (claimEvent caller accumulator market amount) env = ok ()) := by
    split at ran
    · obtain ⟨forwarded, transferred, ran⟩ := returned_from_bind ran
      simp only [aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at ran
      obtain ⟨⟨⟩, published, ran⟩ := returned_from_bind ran
      exact ⟨congrArg Prod.fst (Result.ok_injective ran), fun _ =>
        ⟨forwarded, transferred, by simpa [claimEvent] using published⟩⟩
    · rename_i nonpositive
      refine ⟨congrArg Prod.fst (Result.ok_injective ran), ?_⟩
      intro positive
      exact (nonpositive (by simpa [IScalar.lt_equiv] using positive)).elim
  obtain ⟨rfl, forwarded⟩ := returned
  unfold payment_legs.balance_delta_since at measured
  obtain ⟨after, lastRead, measured⟩ := returned_from_bind measured
  have checked : I128.checked_sub after before = some amount := by
    cases delta : I128.checked_sub after before with
    | none => simp [delta] at measured
    | some value => simp_all
  have numeric := core.num.checked_sub_IScalar_bv_spec after before
  have delta : core.num.checked_sub_IScalar after before = some amount := checked
  rw [delta] at numeric
  exact ⟨accumulator, controller, before, after, found ▸ configured, address, firstRead,
    lastRead, numeric.2.2.1, forwarded⟩

/-- Each output is the per-market result of the corresponding input, with
the actual source context threaded to the next market. -/
inductive ReceiptsInOrder (env : aeneas_soroban_shim.Env)
    (caller : aeneas_soroban_shim.Address) :
    context.Context → List types.HubAssetKey → List I128 → Prop
  | nil (cache) : ReceiptsInOrder env caller cache [] []
  | cons {cache next market rest receipt tail}
      (returned : markets.claim_revenue_for_asset env caller market cache = ok (receipt, next))
      (measurement : ReceiptObservations env caller market receipt)
      (following : ReceiptsInOrder env caller next rest tail) :
      ReceiptsInOrder env caller cache (market :: rest) (receipt :: tail)

private theorem loop_step env caller assets initial cache :
    markets.claim_revenue_loop assets env caller initial cache = (do
      let step ← markets.claim_revenue_loop.body env caller assets initial cache
      match step with
      | .done paid => ok paid
      | .cont (rest, receipts, next) => markets.claim_revenue_loop rest env caller receipts next) := by
  conv => lhs; unfold markets.claim_revenue_loop; rw [loop]
  congr 1
  funext step
  cases step with
  | done paid => rfl
  | cont args => rcases args with ⟨_, _, _⟩; rfl

private theorem loop_returned {env caller paid} (assets : List types.HubAssetKey)
    (initial : List I128) (cache : context.Context)
    (ran : markets.claim_revenue_loop assets env caller initial cache = ok paid) :
    ∃ receipts, paid = initial ++ receipts ∧ ReceiptsInOrder env caller cache assets receipts := by
  induction assets generalizing initial cache with
  | nil =>
    rw [loop_step] at ran
    simp [markets.claim_revenue_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next] at ran
    exact ⟨[], by simpa using ran.symm, .nil cache⟩
  | cons market rest ih =>
    rw [loop_step] at ran
    simp only [markets.claim_revenue_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      aeneas_soroban_shim.Vec.push_back, bind_ok] at ran
    obtain ⟨step, yielded, remaining⟩ := returned_from_bind ran
    obtain ⟨⟨receipt, next⟩, first, continued⟩ := returned_from_bind yielded
    have stepEq := Result.ok_injective continued
    subst step
    change markets.claim_revenue_loop rest env caller (initial ++ [receipt]) next = ok paid at remaining
    obtain ⟨tail, ordered, restRan⟩ := ih (initial ++ [receipt]) next remaining
    exact ⟨receipt :: tail, by simpa [List.append_assoc] using ordered, .cons first (returned_measurement first) restRan⟩

/-- If the generated typed batch succeeds, the authorization guard passed
and it returned one per-market receipt per input in that input's order. -/
def admitted : Prop :=
  ∀ env caller (assets : List types.HubAssetKey) (paid : List I128),
    markets.claim_revenue env caller assets = ok paid →
    risk.validation.entry_auth.require_authorized_caller env caller = ok () ∧
    ∃ initial, context.Context.new env = ok initial ∧ ReceiptsInOrder env caller initial assets paid

theorem returns_receipts_in_order : admitted := by
  intro env caller assets paid ran
  simp only [markets.claim_revenue, aeneas_soroban_shim.Vec.new,
    aeneas_soroban_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, bind_ok] at ran
  obtain ⟨⟨⟩, authorized, ran⟩ := returned_from_bind ran
  obtain ⟨initial, initialized, ran⟩ := returned_from_bind ran
  obtain ⟨receipts, ordered, traced⟩ := loop_returned assets [] initial ran
  exact ⟨authorized, initial, initialized, by simpa [ordered] using traced⟩

end SourceBranches.ControllerRevenueOrder
