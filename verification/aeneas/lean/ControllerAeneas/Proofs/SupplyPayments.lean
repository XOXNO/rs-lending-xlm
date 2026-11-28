import ControllerAeneas.Proofs.Basic

namespace ControllerAeneas.Proofs.SupplyPayments

open Aeneas Aeneas.Std Result
open controller_aeneas

private abbrev Key := types.HubAssetKey
private abbrev Payment := Key × Std.I128

/-- The extraction shim does not preserve numeric contract error codes.
This equation distinguishes the Aeneas assertion and overflow outcomes. -/
theorem aggregate_amount_matches (env : Env) (previous : Option Std.I128) (amount : Std.I128) :
    payment_legs.aggregate_payment_amount env previous amount =
      if 0 < amount.val then
        Result.ofOption (IScalar.tryMkOpt .I128 ((previous.getD 0#i128).val + amount.val)) .panic
      else fail .assertionFailure := by
  have checked (value : Std.I128) :
      I128.checked_add value amount = IScalar.tryMkOpt .I128 (value.val + amount.val) := by
    rw [show I128.checked_add value amount = core.num.checked_add_IScalar value amount from rfl]
    have spec := core.num.checked_add_IScalar_bv_spec value amount
    have opt := IScalar.tryMkOpt_eq .I128 (value.val + amount.val)
    cases hadd : core.num.checked_add_IScalar value amount <;>
      cases hopt : IScalar.tryMkOpt .I128 (value.val + amount.val) <;>
      simp only [hadd, hopt] at spec opt ⊢
    · exfalso
      apply spec
      have bounds := opt.2
      simp only [IScalar.inBounds, IScalar.min, IScalar.max, IScalarTy.numBits] at bounds ⊢
      omega
    · exfalso
      apply opt
      have bounds := And.intro spec.1 spec.2.1
      simp only [IScalar.inBounds, IScalar.min, IScalar.max, IScalarTy.numBits] at bounds ⊢
      omega
    · congr 1
      exact IScalar.eq_of_val_eq (spec.2.2.1.trans opt.1.symm)
  have unwrap (sum : Option Std.I128) :
      core.option.Option.unwrap_or_else
        payment_legs.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128
        sum env = Result.ofOption sum .panic := by
    cases sum <;> rfl
  by_cases positive : 0 < amount.val <;> cases previous <;>
    simp [payment_legs.aggregate_payment_amount, validation.require_positive_amount,
      IScalar.lt_equiv, positive, massert, core.option.Option.unwrap_or, lift, checked, unwrap, -Result.ofOption]

private noncomputable def lookup (totals : List Payment) (key : Key) : Option Std.I128 :=
  open Classical in
  (totals.find? fun entry => decide (entry.1 = key)).map Prod.snd

private noncomputable def store (totals : List Payment) (key : Key) (amount : Std.I128) :
    List Payment :=
  open Classical in
  if totals.any (fun entry => decide (entry.1 = key)) then
    totals.map fun entry => if entry.1 = key then (key, amount) else entry
  else totals ++ [(key, amount)]

private def addAmount (previous : Option Std.I128) (amount : Std.I128) : Result Std.I128 :=
  if 0 < amount.val then
    Result.ofOption (IScalar.tryMkOpt .I128 ((previous.getD 0#i128).val + amount.val)) .panic
  else fail .assertionFailure

private noncomputable def collect : List Payment → List Key → List Payment →
    Result (List Key × List Payment)
  | [], order, totals => ok (order, totals)
  | (key, amount) :: rest, order, totals => do
    let previous := lookup totals key
    let next ← addAmount previous amount
    let nextOrder := if previous.isNone then order ++ [key] else order
    collect rest nextOrder (store totals key next)

private noncomputable def render (totals : List Payment) : List Key → List Payment →
    Result (List Payment)
  | [], result => ok result
  | key :: rest, result => do
    let amount ← Result.ofOption (lookup totals key) .panic
    render totals rest (result ++ [(key, amount)])

private theorem clone_key (key : Key) :
    types.HubAssetKey.Insts.CoreCloneClone.clone key = ok key := by
  cases key
  simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
    aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone]

private theorem amount_model (env : Env) (previous : Option Std.I128) (amount : Std.I128) :
    payment_legs.aggregate_payment_amount env previous amount = addAmount previous amount := by
  simpa only [addAmount] using aggregate_amount_matches env previous amount

private theorem collect_unfold (env : Env) (remaining : List Payment) (order : List Key)
    (totals : List Payment) :
    payment_legs.aggregate_positive_payments_loop0 remaining env order totals = (do
      let step ← payment_legs.aggregate_positive_payments_loop0.body env remaining order totals
      match step with
      | .done result => ok result
      | .cont (remaining, order, totals) =>
        payment_legs.aggregate_positive_payments_loop0 remaining env order totals) := by
  conv => lhs; unfold payment_legs.aggregate_positive_payments_loop0; rw [loop]
  dsimp only
  congr 1
  funext result
  cases result with
  | done values => rfl
  | cont values => obtain ⟨_, _, _⟩ := values; rfl

private theorem bind_if_ok {α β : Type} (condition : Prop) [Decidable condition]
    (yes no : α) (cont : α → Result β) :
    Aeneas.Std.bind (if condition then ok yes else ok no) cont =
      cont (if condition then yes else no) := by
  by_cases holds : condition <;> simp only [holds, ↓reduceIte, bind_ok]

private theorem collect_matches (env : Env) (remaining : List Payment) (order : List Key)
    (totals : List Payment) :
    payment_legs.aggregate_positive_payments_loop0 remaining env order totals =
      collect remaining order totals := by
  induction remaining generalizing order totals with
  | nil => rw [collect_unfold]; simp [payment_legs.aggregate_positive_payments_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, collect]
  | cons head rest ih =>
    rcases head with ⟨key, amount⟩
    rw [collect_unfold]
    simp [payment_legs.aggregate_positive_payments_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, clone_key,
      aeneas_soroban_shim.Map.get, aeneas_soroban_shim.Map.set,
      aeneas_soroban_shim.Vec.push_back, core.option.Option.is_none,
      collect, lookup, store, amount_model, ih]
    change Aeneas.Std.bind (addAmount _ amount) _ = Aeneas.Std.bind (addAmount _ amount) _
    congr 1
    funext next
    rw [bind_if_ok]
    change Aeneas.Std.bind (if _ then ok _ else ok _) _ = _
    rw [bind_if_ok]
    simp only [Option.isNone_iff_eq_none]

private theorem render_unfold (env : Env) (totals : List Payment) (order : List Key)
    (result : List Payment) :
    payment_legs.aggregate_positive_payments_loop1 order env totals result = (do
      let step ← payment_legs.aggregate_positive_payments_loop1.body env totals order result
      match step with
      | .done output => ok output
      | .cont (remaining, output) =>
        payment_legs.aggregate_positive_payments_loop1 remaining env totals output) := by
  conv => lhs; unfold payment_legs.aggregate_positive_payments_loop1; rw [loop]
  dsimp only
  congr 1
  funext result
  cases result with
  | done values => rfl
  | cont values => obtain ⟨_, _⟩ := values; rfl

private theorem render_matches (env : Env) (totals : List Payment) (order : List Key)
    (result : List Payment) :
    payment_legs.aggregate_positive_payments_loop1 order env totals result =
      render totals order result := by
  induction order generalizing result with
  | nil => rw [render_unfold]; simp [payment_legs.aggregate_positive_payments_loop1.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, render]
  | cons key rest ih =>
    have found : validation.expect_invariant env (lookup totals key) =
        Result.ofOption (lookup totals key) .panic := by
      cases lookup totals key <;> rfl
    have stored := show aeneas_soroban_shim.Map.get totals key = ok (lookup totals key) from rfl
    rw [render_unfold]
    simp [payment_legs.aggregate_positive_payments_loop1.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, clone_key,
      stored, aeneas_soroban_shim.Vec.push_back, found, render, ih, -Result.ofOption]

/-- Structural model of the two passes on finite lists, with checked integer
sums and an explicit failure for an empty input. -/
noncomputable def aggregateSpecification : List Payment → Result (List Payment)
  | [] => fail .assertionFailure
  | first :: rest => do
    let (order, totals) ← collect (first :: rest) [] []
    render totals order []

theorem aggregate_batch_matches (env : Env) (payments : List Payment) :
    payment_legs.aggregate_positive_payments env payments =
      aggregateSpecification payments := by
  cases payments <;>
    simp [payment_legs.aggregate_positive_payments, validation.require_non_empty_payments,
      aeneas_soroban_shim.Vec.is_empty, massert, aeneas_soroban_shim.Vec.new,
      aeneas_soroban_shim.Map.new, Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
      aeneas_soroban_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
      collect_matches, render_matches, aggregateSpecification]

private theorem checked_own_value (amount : Std.I128) :
    IScalar.tryMkOpt .I128 amount.val = some amount := by
  have bounds := amount.hBounds
  have spec := IScalar.tryMkOpt_eq .I128 amount.val
  cases checked : IScalar.tryMkOpt .I128 amount.val with
  | none =>
    rw [checked] at spec
    exfalso
    apply spec
    simpa only [IScalar.inBounds] using bounds
  | some value =>
    rw [checked] at spec
    congr 1
    exact IScalar.eq_of_val_eq spec.1

/-- Two positive payments for the same market yield exactly one row. If their
mathematical total exceeds i128, the extracted function aborts. -/
theorem duplicate_pair_matches (env : Env) (key : Key) (a b : Std.I128)
    (positiveA : 0 < a.val) (positiveB : 0 < b.val) :
    payment_legs.aggregate_positive_payments env [(key, a), (key, b)] =
      Aeneas.Std.bind (Result.ofOption (IScalar.tryMkOpt .I128 (a.val + b.val)) .panic)
        (fun total => ok [(key, total)]) := by
  rw [aggregate_batch_matches]
  simp [aggregateSpecification, collect, addAmount, lookup, store, render,
    positiveA, positiveB, checked_own_value, -Result.ofOption]
  change Aeneas.Std.bind (ok a) _ = _
  rw [bind_ok]
  congr 1
  funext total
  change Aeneas.Std.bind (ok total) _ = _
  rw [bind_ok]

@[simp] theorem empty_batch_rejected (env : Env) :
    payment_legs.aggregate_positive_payments env [] = fail .assertionFailure := by
  rw [aggregate_batch_matches]
  rfl

theorem duplicate_pair_overflow (env : Env) (key : Key) (a b : Std.I128)
    (positiveA : 0 < a.val) (positiveB : 0 < b.val) (overflow : 2^127 ≤ a.val + b.val) :
    payment_legs.aggregate_positive_payments env [(key, a), (key, b)] = fail .panic := by
  rw [duplicate_pair_matches env key a b positiveA positiveB]
  have spec := IScalar.tryMkOpt_eq .I128 (a.val + b.val)
  cases h : IScalar.tryMkOpt .I128 (a.val + b.val) with
  | some amount =>
    rw [h] at spec
    have bounds := spec.2
    simp only [IScalar.inBounds, IScalarTy.numBits] at bounds
    omega
  | none =>
    change Aeneas.Std.bind (fail .panic) _ = _
    rw [bind_fail]

end ControllerAeneas.Proofs.SupplyPayments
