import SourceBranches.WaveControllerFlashInputs

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.SupplyRefresh (returned_from_bind)

namespace SourceBranches.WaveFlashReceipts

open aeneas_soroban_shim ControlFlow
open WaveControllerFlashInputs (collateral_loop_flag)

/-- A reached deposit row finds its saved baseline and successfully measures a
signed balance difference. The post-callback balance is read through the
extracted payment adapter. -/
def Observed (env : Env) (controller : Address) (before : Map Address I128)
    (key : types.HubAssetKey) (delta : I128) : Prop :=
  ∃ baseline, Map.get before key.asset = ok (some baseline) ∧
    payment_legs.balance_delta_since env key.asset controller baseline = ok delta

/-- Each measured row either rejects a shortfall or keeps the exact measured
delta when it is positive, in input order. -/
theorem collateral_receipt_step (env : Env) (controller : Address) (before : Map Address I128)
    (key : types.HubAssetKey) (minimum delta : I128)
    (rest deposits : List (types.HubAssetKey × I128))
    (measured : Observed env controller before key delta) :
    flash_receipts.collect_collateral_deposits_loop.body env controller before
      ((key, minimum) :: rest) deposits =
      if delta.val < minimum.val then fail .assertionFailure
      else ok (cont (rest, if 0 < delta.val then deposits ++ [(key, delta)] else deposits)) := by
  obtain ⟨baseline, saved, read⟩ := measured
  by_cases short : delta.val < minimum.val
  · have below : ¬ minimum.val ≤ delta.val := by omega
    simp [flash_receipts.collect_collateral_deposits_loop.body,
      VecIter.Insts.CoreIterTraitsIteratorIterator.next, Address.Insts.CoreCloneClone.clone,
      saved, core.option.Option.unwrap_or_else, read, short, below, massert]
  · have enough : minimum.val ≤ delta.val := by omega
    by_cases positive : 0 < delta.val <;>
      simp [flash_receipts.collect_collateral_deposits_loop.body,
        VecIter.Insts.CoreIterTraitsIteratorIterator.next, Address.Insts.CoreCloneClone.clone,
        saved, core.option.Option.unwrap_or_else, read, short, enough, positive, massert, Vec.push_back]

/-- At the reached collateral row, a successful balance measurement below
the declared minimum rejects before appending any deposit. -/
def callbackCollateralShortfall : Prop :=
  ∀ env controller before key minimum delta rest deposits,
    Observed env controller before key delta →
    delta.val < minimum.val →
    flash_receipts.collect_collateral_deposits_loop.body env controller before
      ((key, minimum) :: rest) deposits = fail .assertionFailure

theorem callback_collateral_shortfall : callbackCollateralShortfall := by
  intro env controller before key minimum delta rest deposits measured short
  simp [collateral_receipt_step env controller before key minimum delta rest deposits measured,
    short]

/-- A successful extracted admission proves that the original collateral
vector has a row with a positive minimum. -/
theorem exists_positive_collateral_minimum (env : Env) (cache : context.Context)
    (account : types.Account) (rows : List (types.HubAssetKey × I128))
    {admitted : context.Context}
    (ran : flash_inputs.validate_collaterals env cache account rows = ok admitted) :
    ∃ row ∈ rows, 0 < row.2.val := by
  unfold flash_inputs.validate_collaterals at ran
  obtain ⟨⟨⟩, _, ran⟩ := returned_from_bind ran
  obtain ⟨limits, _, ran⟩ := returned_from_bind ran
  obtain ⟨size, _, ran⟩ := returned_from_bind ran
  obtain ⟨⟨⟩, _, ran⟩ := returned_from_bind ran
  simp only [Map.new, Vec.iter, bind_ok] at ran
  obtain ⟨⟨loaded, checkedAccount, positive⟩, loopRan, ran⟩ := returned_from_bind ran
  obtain ⟨⟨⟩, guard, _⟩ := returned_from_bind ran
  have passed : positive = true := by
    cases positive <;> simp [massert] at guard ⊢
  have flag := collateral_loop_flag env account rows cache [] false loopRan
  have contains : (rows.any fun row => decide (0 < row.2.val)) = true := by
    simpa [passed] using flag.symm
  simpa only [List.any_eq_true, decide_eq_true_eq] using contains

/-- Admitted arguments cannot have an above-minimum, nonpositive
measurement for every collateral row. -/
theorem no_all_nonpositive_admitted_measurements (env : Env) (cache : context.Context)
    (account : types.Account) (rows : List (types.HubAssetKey × I128))
    (controller : Address) (before : Map Address I128) {admitted : context.Context}
    (ran : flash_inputs.validate_collaterals env cache account rows = ok admitted)
    (measured : ∀ row ∈ rows, ∃ delta, Observed env controller before row.1 delta ∧
      row.2.val ≤ delta.val ∧ delta.val ≤ 0) : False := by
  obtain ⟨row, member, positive⟩ := exists_positive_collateral_minimum env cache account rows ran
  obtain ⟨delta, _, minimum, noIncrease⟩ := measured row member
  omega

private theorem collector_step_measured (env : Env) (controller : Address)
    (before : Map Address I128) (key : types.HubAssetKey) (minimum : I128)
    (rest deposits : List (types.HubAssetKey × I128)) {step}
    (ran : flash_receipts.collect_collateral_deposits_loop.body env controller before
      ((key, minimum) :: rest) deposits = ok step) :
    ∃ delta, Observed env controller before key delta := by
  simp only [flash_receipts.collect_collateral_deposits_loop.body,
    VecIter.Insts.CoreIterTraitsIteratorIterator.next, Address.Insts.CoreCloneClone.clone,
    bind_ok] at ran
  obtain ⟨prior, saved, ran⟩ := returned_from_bind ran
  cases prior with
  | none =>
    simp [core.option.Option.unwrap_or_else,
      flash_receipts.collect_collateral_deposits.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at ran
  | some baseline =>
    simp only [core.option.Option.unwrap_or_else, bind_ok] at ran
    obtain ⟨delta, measured, _⟩ := returned_from_bind ran
    exact ⟨delta, baseline, saved, measured⟩

private theorem empty_collector_loop_observations (env : Env) (controller : Address)
    (before : Map Address I128) (rows deposits : List (types.HubAssetKey × I128))
    (ran : flash_receipts.collect_collateral_deposits_loop rows env controller before deposits =
      ok ([] : List (types.HubAssetKey × I128))) :
    deposits = [] ∧ ∀ row ∈ rows, ∃ delta, Observed env controller before row.1 delta ∧
      row.2.val ≤ delta.val ∧ delta.val ≤ 0 := by
  induction rows generalizing deposits with
  | nil =>
    unfold flash_receipts.collect_collateral_deposits_loop at ran
    rw [loop] at ran
    simp [flash_receipts.collect_collateral_deposits_loop.body,
      VecIter.Insts.CoreIterTraitsIteratorIterator.next] at ran
    simp [ran]
  | cons row rest ih =>
    rcases row with ⟨key, minimum⟩
    unfold flash_receipts.collect_collateral_deposits_loop at ran
    rw [loop] at ran
    obtain ⟨step, body, ran⟩ := returned_from_bind ran
    obtain ⟨delta, measured⟩ := collector_step_measured env controller before key minimum rest deposits body
    have exactStep := collateral_receipt_step env controller before key minimum delta rest deposits measured
    by_cases short : delta.val < minimum.val
    · simp [short, body] at exactStep
    have enough : minimum.val ≤ delta.val := by omega
    by_cases positive : 0 < delta.val
    · have continued : step = cont (rest, deposits ++ [(key, delta)]) := by
        simpa [short, positive, body] using exactStep
      rw [continued] at ran
      have empty := (ih _ ran).1
      simp at empty
    · have continued : step = cont (rest, deposits) := by
        simpa [short, positive, body] using exactStep
      rw [continued] at ran
      obtain ⟨empty, otherRows⟩ := ih _ ran
      refine ⟨empty, ?_⟩
      intro entry member
      rcases List.mem_cons.mp member with rfl | earlier
      · exact ⟨delta, measured, enough, by omega⟩
      · exact otherRows entry earlier

/-- With the same typed vector at admission and after the callback, a
successfully traversed collection loop must have a deposit. The final
empty-deposits assertion has no rejecting path after that traversal. -/
theorem admitted_collector_cannot_reach_empty (env : Env) (cache : context.Context)
    (account : types.Account) (rows : List (types.HubAssetKey × I128))
    (controller : Address) (before : Map Address I128) {admitted : context.Context}
    {deposits : List (types.HubAssetKey × I128)}
    (validated : flash_inputs.validate_collaterals env cache account rows = ok admitted)
    (collected : flash_receipts.collect_collateral_deposits_loop rows env controller before [] =
      ok deposits) : deposits ≠ [] := by
  intro empty
  subst deposits
  have measured := (empty_collector_loop_observations env controller before rows [] collected).2
  exact no_all_nonpositive_admitted_measurements env cache account rows controller before validated measured

/-- The caller invariant discharges the collector's final nonempty check
whenever the typed callback collection loop succeeds. -/
def noCallbackCollateral : Prop :=
  ∀ env cache account (rows : List (types.HubAssetKey × I128)) controller before admitted
    (deposits : List (types.HubAssetKey × I128)),
    flash_inputs.validate_collaterals env cache account rows = ok admitted →
    flash_receipts.collect_collateral_deposits_loop rows env controller before [] = ok deposits →
    flash_receipts.collect_collateral_deposits env controller rows before = ok deposits

theorem no_callback_collateral : noCallbackCollateral := by
  intro env cache account rows controller before admitted deposits validated collected
  have nonempty :=
    admitted_collector_cannot_reach_empty env cache account rows controller before validated collected
  simp [flash_receipts.collect_collateral_deposits, Vec.new, Vec.iter, collected,
    Vec.is_empty, massert, nonempty]

end SourceBranches.WaveFlashReceipts
