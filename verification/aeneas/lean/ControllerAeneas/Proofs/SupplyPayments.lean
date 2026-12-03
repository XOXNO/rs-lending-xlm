import ControllerAeneas.Proofs.Basic

namespace ControllerAeneas.Proofs.SupplyPayments

open Aeneas Aeneas.Std Result
open controller_aeneas

private abbrev Key := types.HubAssetKey
private abbrev Payment := Key × Std.I128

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

private theorem amount_model (env : Env) (previous : Option Std.I128) (amount : Std.I128) :
    payment_legs.aggregate_payment_amount env previous amount = addAmount previous amount := by
  have checked (value : Std.I128) :
      I128.checked_add value amount = IScalar.tryMkOpt .I128 (value.val + amount.val) := by
    change Option.ofResult (IScalar.tryMk .I128 (value.val + amount.val)) = _
    unfold IScalar.tryMk
    cases IScalar.tryMkOpt .I128 (value.val + amount.val) <;> rfl
  have unwrap (sum : Option Std.I128) :
      core.option.Option.unwrap_or_else
        payment_legs.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128
        sum env = Result.ofOption sum .panic := by
    cases sum <;> rfl
  unfold addAmount
  by_cases positive : 0 < amount.val <;> cases previous <;>
    simp [payment_legs.aggregate_payment_amount, validation.require_positive_amount,
      IScalar.lt_equiv, positive, massert, core.option.Option.unwrap_or, lift, checked, unwrap, -Result.ofOption]

/-- The extraction shim does not preserve numeric contract error codes.
This equation distinguishes the Aeneas assertion and overflow outcomes. -/
theorem aggregate_amount_matches (env : Env) (previous : Option Std.I128) (amount : Std.I128) :
    payment_legs.aggregate_payment_amount env previous amount =
      if 0 < amount.val then
        Result.ofOption (IScalar.tryMkOpt .I128 ((previous.getD 0#i128).val + amount.val)) .panic
      else fail .assertionFailure :=
  amount_model env previous amount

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

theorem clone_key (key : Key) :
    types.HubAssetKey.Insts.CoreCloneClone.clone key = ok key := by
  cases key
  simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
    aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone]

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
  cases result <;> rfl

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
  cases result <;> rfl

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
  have spec := IScalar.tryMkOpt_eq .I128 amount.val
  cases checked : IScalar.tryMkOpt .I128 amount.val <;> rw [checked] at spec
  · exact (spec amount.hBounds).elim
  · exact congrArg some (IScalar.eq_of_val_eq spec.1)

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
  have outside : ¬ IScalar.check_bounds .I128 (a.val + b.val) := by
    simp only [IScalar.check_bounds_eq_inBounds, IScalar.inBounds, IScalarTy.numBits]
    omega
  change Aeneas.Std.bind (Result.ofOption _ .panic) _ = _
  simp only [IScalar.tryMkOpt, dite_eq_right outside, Result.ofOption, bind_fail]

/-- The first payment admission failure in the mathematical batch specification. -/
inductive PaymentRejection where
  | empty
  | nonpositive
  | overflow
  deriving DecidableEq

def PaymentRejection.extractedError : PaymentRejection → Error
  | .empty | .nonpositive => .assertionFailure
  | .overflow => .panic

private structure PaymentPlan where
  markets : List Key
  total : Key → Int

private noncomputable def rememberMarket (markets : List Key) (key : Key) : List Key :=
  open Classical in
  if key ∈ markets then markets else markets ++ [key]

private noncomputable def PaymentPlan.record (plan : PaymentPlan) (key : Key)
    (newTotal : Int) : PaymentPlan :=
  open Classical in
  { markets := rememberMarket plan.markets key
    total := fun other => if other = key then newTotal else plan.total other }

private noncomputable def tallyPayments : List Payment → PaymentPlan →
    Except PaymentRejection PaymentPlan
  | [], plan => .ok plan
  | (key, amount) :: rest, plan =>
    let total := plan.total key + amount.val
    if amount.val ≤ 0 then .error .nonpositive
    else if 2 ^ 127 ≤ total then .error .overflow
    else tallyPayments rest (plan.record key total)

/-- Accumulate unbounded integer totals in first-appearance order. Reject an
    empty batch and stop at the first nonpositive payment or i128 overflow. -/
noncomputable def planSupplyPayments : List Payment → Except PaymentRejection (List (Key × Int))
  | [] => .error .empty
  | payment :: rest =>
    (tallyPayments (payment :: rest) ⟨[], fun _ => 0⟩).map fun plan =>
      plan.markets.map fun key => (key, plan.total key)

open Classical in
private theorem lookup_cons (head : Payment) (rest : List Payment) (key : Key) :
    lookup (head :: rest) key = if head.1 = key then some head.2 else lookup rest key := by
  classical
  by_cases found : head.1 = key <;> simp [lookup, found]

open Classical in
private theorem lookup_map_update (rows : List Payment) (key target : Key) (value : Std.I128) :
    lookup (rows.map fun row => if row.1 = key then (key, value) else row) target =
      if target = key then (lookup rows target).map (fun _ => value) else lookup rows target := by
  classical
  induction rows with
  | nil => simp [lookup]
  | cons row rest ih =>
    by_cases update : row.1 = key
    · by_cases found : key = target
      · subst target
        simp [lookup_cons, update]
      · simp [lookup_cons, update, found, Ne.symm found, ih]
    · by_cases found : row.1 = target
      · subst target
        simp [lookup_cons, update]
      · simp [lookup_cons, update, found, ih]

open Classical in
private theorem lookup_store (rows : List Payment) (key target : Key) (value : Std.I128) :
    lookup (store rows key value) target =
      if target = key then some value else lookup rows target := by
  classical
  unfold store
  split
  · rename_i present
    rw [lookup_map_update]
    by_cases same : target = key
    · subst target
      have existsPrevious : (lookup rows key).isSome = true := by
        simpa [lookup, List.find?_isSome] using present
      cases previous : lookup rows key <;> simp_all
    · simp [same]
  · rename_i absent
    have noPrevious : (rows.find? fun row => decide (row.1 = key)) = none :=
      List.find?_eq_none.mpr (List.any_eq_false.mp (Bool.eq_false_of_not_eq_true absent))
    by_cases same : target = key
    · subst target
      simp [lookup, List.find?_append, noPrevious]
    · have different : key ≠ target := Ne.symm same
      simp [lookup, List.find?_append, same, different]

private structure RepresentsPlan (rows : List Payment) (plan : PaymentPlan) : Prop where
  lookup_value (key : Key) : (lookup rows key).map IScalar.val =
    open Classical in
    if key ∈ plan.markets then some (plan.total key) else none
  absent_total (key : Key) : key ∉ plan.markets → plan.total key = 0

private theorem RepresentsPlan.previous {rows : List Payment} {plan : PaymentPlan}
    (representation : RepresentsPlan rows plan) (key : Key) :
    ((lookup rows key).getD 0#i128).val = plan.total key := by
  classical
  have value := representation.lookup_value key
  by_cases seen : key ∈ plan.markets <;> cases found : lookup rows key <;>
    simp_all [representation.absent_total]

private theorem RepresentsPlan.missing {rows : List Payment} {plan : PaymentPlan}
    (representation : RepresentsPlan rows plan) (key : Key) :
    (lookup rows key).isNone = true ↔ key ∉ plan.markets := by
  classical
  have value := representation.lookup_value key
  by_cases seen : key ∈ plan.markets <;> cases found : lookup rows key <;>
    simp_all

private theorem RepresentsPlan.record {rows : List Payment} {plan : PaymentPlan}
    (representation : RepresentsPlan rows plan) (key : Key) (next : Std.I128) (total : Int)
    (value : next.val = total) :
    RepresentsPlan (store rows key next) (plan.record key total) := by
  classical
  constructor
  · intro other
    have previous := representation.lookup_value other
    rw [lookup_store]
    by_cases same : other = key
    · subst other
      by_cases seen : key ∈ plan.markets <;> simp [PaymentPlan.record, rememberMarket, seen, value]
    · by_cases seen : key ∈ plan.markets <;>
        simp [PaymentPlan.record, rememberMarket, seen, same, previous]
  · intro other absent
    by_cases same : other = key
    · subst other
      by_cases seen : key ∈ plan.markets <;> simp [PaymentPlan.record, rememberMarket, seen] at absent
    · have notSeen : other ∉ plan.markets := by
        intro seen
        apply absent
        by_cases keySeen : key ∈ plan.markets <;> simp [PaymentPlan.record, rememberMarket, keySeen, seen]
      simp [PaymentPlan.record, rememberMarket, same, representation.absent_total other notSeen]

private theorem addAmount_overflows (previous : Option Std.I128) (amount : Std.I128)
    (positive : 0 < amount.val)
    (overflow : 2 ^ 127 ≤ (previous.getD 0#i128).val + amount.val) :
    addAmount previous amount = fail .panic := by
  have outside : ¬ IScalar.check_bounds .I128 ((previous.getD 0#i128).val + amount.val) := by
    simp only [IScalar.check_bounds_eq_inBounds, IScalar.inBounds, IScalarTy.numBits]
    omega
  simp only [addAmount, ite_eq_left positive, IScalar.tryMkOpt, dite_eq_right outside,
    Result.ofOption]

private theorem addAmount_fits (previous : Option Std.I128) (amount : Std.I128)
    (positive : 0 < amount.val)
    (fits : (previous.getD 0#i128).val + amount.val < 2 ^ 127) :
    ∃ next, addAmount previous amount = ok next ∧
      next.val = (previous.getD 0#i128).val + amount.val := by
  let total := (previous.getD 0#i128).val + amount.val
  have previousBounds := (previous.getD 0#i128).hBounds
  have bounds : IScalar.inBounds .I128 total := by
    simp only [IScalar.inBounds, IScalarTy.numBits] at previousBounds ⊢
    dsimp [total]
    omega
  have spec := IScalar.tryMkOpt_eq .I128 total
  cases checked : IScalar.tryMkOpt .I128 total with
  | none =>
    rw [checked] at spec
    exact (spec bounds).elim
  | some next =>
    rw [checked] at spec
    refine ⟨next, ?_, spec.1⟩
    unfold addAmount
    rw [ite_eq_left positive]
    change Result.ofOption (IScalar.tryMkOpt .I128 total) .panic = _
    rw [checked]
    rfl

private theorem collect_agrees_with_plan (payments : List Payment) (plan : PaymentPlan)
    (rows : List Payment) (representation : RepresentsPlan rows plan) :
    match tallyPayments payments plan with
    | .error reason => collect payments plan.markets rows = fail reason.extractedError
    | .ok final => ∃ collected, collect payments plan.markets rows = ok (final.markets, collected) ∧
        RepresentsPlan collected final := by
  classical
  induction payments generalizing plan rows with
  | nil => exact ⟨rows, rfl, representation⟩
  | cons payment rest ih =>
    rcases payment with ⟨key, amount⟩
    simp only [tallyPayments]
    by_cases nonpositive : amount.val ≤ 0
    · rw [ite_eq_left nonpositive]
      have rejected : addAmount (lookup rows key) amount = fail .assertionFailure := by
        simp only [addAmount, ite_eq_right (not_lt.mpr nonpositive)]
      rw [collect]
      change Aeneas.Std.bind (addAmount (lookup rows key) amount) _ = fail .assertionFailure
      rw [rejected, bind_fail]
    · rw [ite_eq_right nonpositive]
      have positive : 0 < amount.val := lt_of_not_ge nonpositive
      have previous := representation.previous key
      by_cases overflows : 2 ^ 127 ≤ plan.total key + amount.val
      · rw [ite_eq_left overflows]
        have rejected := addAmount_overflows (lookup rows key) amount positive
          (by simpa only [previous] using overflows)
        rw [collect]
        change Aeneas.Std.bind (addAmount (lookup rows key) amount) _ = fail .panic
        rw [rejected, bind_fail]
      · rw [ite_eq_right overflows]
        have fits : (lookup rows key |>.getD 0#i128).val + amount.val < 2 ^ 127 := by
          rw [previous]
          exact lt_of_not_ge overflows
        obtain ⟨next, added, value⟩ := addAmount_fits (lookup rows key) amount positive fits
        rw [previous] at value
        let updated := plan.record key (plan.total key + amount.val)
        have order :
            (if (lookup rows key).isNone then plan.markets ++ [key] else plan.markets) =
              updated.markets := by
          by_cases seen : key ∈ plan.markets
          · have found : (lookup rows key).isNone = false :=
              Bool.eq_false_of_not_eq_true fun missing => (representation.missing key).mp missing seen
            simp [updated, PaymentPlan.record, rememberMarket, seen, found]
          · simp [updated, PaymentPlan.record, rememberMarket, seen, (representation.missing key).mpr seen]
        have progressed :
            collect ((key, amount) :: rest) plan.markets rows =
              collect rest updated.markets (store rows key next) := by
          rw [collect]
          rw [added, bind_ok, order]
        have tailAgrees := ih updated (store rows key next)
          (representation.record key next _ value)
        cases result : tallyPayments rest updated <;>
          simpa only [updated, result, progressed] using tailAgrees

private def decodePayment (payment : Payment) : Key × Int :=
  (payment.1, payment.2.val)

private theorem render_from_plan (plan : PaymentPlan) (rows : List Payment)
    (representation : RepresentsPlan rows plan) (markets : List Key)
    (present : ∀ key ∈ markets, key ∈ plan.markets) (acc : List Payment) :
    ∃ output, render rows markets acc = ok output ∧
      output.map decodePayment = acc.map decodePayment ++ markets.map (fun k => (k, plan.total k)) := by
  classical
  induction markets generalizing acc with
  | nil => exact ⟨acc, rfl, by simp⟩
  | cons key rest ih =>
    have known := representation.lookup_value key
    rw [ite_eq_left (present key (List.mem_cons_self ..))] at known
    cases found : lookup rows key with
    | none => simp [found] at known
    | some value =>
      simp only [found, Option.map_some, Option.some.injEq] at known
      obtain ⟨output, rendered, decoded⟩ := ih (fun other member => present other
        (List.mem_cons_of_mem _ member)) (acc ++ [(key, value)])
      refine ⟨output, ?_, ?_⟩
      · rw [render, found]
        change Aeneas.Std.bind (ok value) _ = _
        rw [bind_ok, rendered]
      · simpa [decodePayment, known] using decoded

/-- The extracted Controller helper agrees with the integer payment plan for
    every batch, including the first rejection if several inputs are invalid. -/
theorem aggregate_batch_matches_plan (env : Env) (payments : List Payment) :
    match planSupplyPayments payments with
    | .error reason =>
        payment_legs.aggregate_positive_payments env payments = fail reason.extractedError
    | .ok planned =>
        ∃ actual, payment_legs.aggregate_positive_payments env payments = ok actual ∧
          actual.map (fun row => (row.1, row.2.val)) = planned := by
  rw [aggregate_batch_matches]
  cases payments with
  | nil => rfl
  | cons first rest =>
    let initial : PaymentPlan := ⟨[], fun _ => 0⟩
    have initialRep : RepresentsPlan [] initial := by
      constructor <;> simp [initial, lookup]
    have agrees := collect_agrees_with_plan (first :: rest) initial [] initialRep
    rw [planSupplyPayments]
    cases counted : tallyPayments (first :: rest) initial with
    | error reason =>
      simp only [Except.map]
      rw [counted] at agrees
      change aggregateSpecification (first :: rest) = fail reason.extractedError
      rw [aggregateSpecification]
      change Aeneas.Std.bind (collect (first :: rest) initial.markets []) _ = _
      rw [agrees, bind_fail]
    | ok plan =>
      simp only [Except.map]
      rw [counted] at agrees
      obtain ⟨collected, ran, representation⟩ := agrees
      obtain ⟨output, rendered, decoded⟩ :=
        render_from_plan plan collected representation plan.markets (fun _ member => member) []
      change ∃ actual, aggregateSpecification (first :: rest) = ok actual ∧
        actual.map decodePayment = plan.markets.map (fun key => (key, plan.total key))
      refine ⟨output, ?_, by simpa using decoded⟩
      rw [aggregateSpecification]
      change Aeneas.Std.bind (collect (first :: rest) initial.markets []) _ = _
      rw [ran, bind_ok]
      exact rendered

/-- Mathematical sum of all submitted payments for one hub and asset. -/
noncomputable def totalPaidFor (payments : List Payment) (key : Key) : Int := by
  classical
  exact (payments.map fun row => if key = row.1 then row.2.val else 0).sum

/-- Distinct hub and asset keys ordered by their first occurrence in the batch. -/
noncomputable def firstSeenMarkets (payments : List Payment) : List Key :=
  (payments.map Prod.fst).foldl rememberMarket []

theorem first_seen_markets_subset (payments : List Payment) :
    firstSeenMarkets payments ⊆ payments.map Prod.fst := by
  have folded (keys seen : List Key) :
      keys.foldl rememberMarket seen ⊆ seen ++ keys := by
    classical
    induction keys generalizing seen with
    | nil => simp
    | cons key rest ih =>
      intro market member
      have step := ih (rememberMarket seen key) member
      unfold rememberMarket at step
      split at step <;>
        simp only [List.mem_append, List.mem_cons, List.mem_nil_iff, or_false] at step ⊢ <;> tauto
  simpa only [firstSeenMarkets, List.nil_append] using folded (payments.map Prod.fst) []

private theorem recall_markets_unique (keys seen : List Key) (unique : seen.Nodup) :
    (keys.foldl rememberMarket seen).Nodup := by
  classical
  induction keys generalizing seen with
  | nil => exact unique
  | cons key rest ih =>
    apply ih
    unfold rememberMarket
    split
    · exact unique
    · rename_i unseen
      apply unique.append (by simp)
      intro other member singleton
      have same : other = key := by simpa using singleton
      exact unseen (same ▸ member)

private theorem tally_success_summary (payments : List Payment) (plan final : PaymentPlan)
    (finished : tallyPayments payments plan = .ok final) :
    (∀ payment ∈ payments, 0 < payment.2.val) ∧
      final.markets = (payments.map Prod.fst).foldl rememberMarket plan.markets ∧
      ∀ key, final.total key = plan.total key + totalPaidFor payments key := by
  classical
  induction payments generalizing plan with
  | nil =>
    have same : plan = final := Except.ok.inj finished
    subst final
    simp [totalPaidFor]
  | cons payment rest ih =>
    rcases payment with ⟨market, amount⟩
    simp only [tallyPayments] at finished
    split at finished
    · contradiction
    · rename_i nonpositive
      split at finished
      · contradiction
      · obtain ⟨positive, ordered, totals⟩ := ih _ finished
        refine ⟨?_, ordered, ?_⟩
        · intro row member
          rcases List.mem_cons.mp member with same | inRest
          · subst row
            exact lt_of_not_ge nonpositive
          · exact positive row inRest
        · intro key
          rw [totals key]
          by_cases same : key = market
          · simp [PaymentPlan.record, totalPaidFor, same]
            omega
          · simp [PaymentPlan.record, totalPaidFor, same]

/-- A successful extracted batch has one output per submitted market, in input
    first-appearance order. Every submitted amount was positive and each output
    amount is the exact integer sum for its market. -/
theorem successful_batch_exact (env : Env) (payments actual : List Payment)
    (success : payment_legs.aggregate_positive_payments env payments = ok actual) :
    payments ≠ [] ∧
      (∀ payment ∈ payments, 0 < payment.2.val) ∧
      (actual.map Prod.fst).Nodup ∧
      actual.map (fun row => (row.1, row.2.val)) =
        (firstSeenMarkets payments).map fun key => (key, totalPaidFor payments key) := by
  cases payments with
  | nil => simp at success
  | cons first rest =>
    let initial : PaymentPlan := ⟨[], fun _ => 0⟩
    have agrees := aggregate_batch_matches_plan env (first :: rest)
    rw [planSupplyPayments] at agrees
    change (match (tallyPayments (first :: rest) initial).map _ with
      | .error reason => payment_legs.aggregate_positive_payments env (first :: rest) =
          fail reason.extractedError
      | .ok planned => ∃ result, payment_legs.aggregate_positive_payments env (first :: rest) =
          ok result ∧ result.map (fun row => (row.1, row.2.val)) = planned) at agrees
    cases counted : tallyPayments (first :: rest) initial with
    | error reason =>
      rw [counted] at agrees
      rw [success] at agrees
      cases reason <;> simp [Except.map, PaymentRejection.extractedError] at agrees
    | ok plan =>
      rw [counted] at agrees
      obtain ⟨result, ran, decoded⟩ := agrees
      have same : actual = result := by simpa only [ok.injEq] using success.symm.trans ran
      subst result
      change actual.map (fun row => (row.1, row.2.val)) =
        plan.markets.map (fun key => (key, plan.total key)) at decoded
      obtain ⟨positive, order, totals⟩ := tally_success_summary _ initial plan counted
      have sameMarkets : actual.map Prod.fst = plan.markets := by
        have projected := congrArg (List.map (Prod.fst : Key × Int → Key)) decoded
        simpa [List.map_map, Function.comp_def] using projected
      have unique : (actual.map Prod.fst).Nodup := by
        rw [sameMarkets, order]
        apply recall_markets_unique
        exact List.nodup_nil
      refine ⟨List.cons_ne_nil _ _, positive, unique, ?_⟩
      rw [decoded, order]
      apply List.map_congr_left
      intro key _
      simp [totals, initial]

private theorem totalPaidFor_nonnegative (payments : List Payment) (key : Key)
    (positive : ∀ payment ∈ payments, 0 < payment.2.val) :
    0 ≤ totalPaidFor payments key := by
  classical
  induction payments with
  | nil => simp [totalPaidFor]
  | cons payment rest ih =>
    have tail : 0 ≤ totalPaidFor rest key :=
      ih (fun row present => positive row (List.mem_cons_of_mem _ present))
    have head := positive payment (List.mem_cons_self ..)
    by_cases same : key = payment.1
    · change 0 ≤ (if key = payment.1 then payment.2.val else 0) + totalPaidFor rest key
      rw [ite_eq_left same]
      omega
    · change 0 ≤ (if key = payment.1 then payment.2.val else 0) + totalPaidFor rest key
      simpa [same] using tail

private theorem tally_accepts_valid (payments : List Payment) (plan : PaymentPlan)
    (positive : ∀ payment ∈ payments, 0 < payment.2.val)
    (fits : ∀ key, plan.total key + totalPaidFor payments key < 2 ^ 127) :
    ∃ final, tallyPayments payments plan = .ok final := by
  classical
  induction payments generalizing plan with
  | nil => exact ⟨plan, rfl⟩
  | cons payment rest ih =>
    rcases payment with ⟨market, amount⟩
    have amountPositive := positive (market, amount) (List.mem_cons_self ..)
    have tailPositive : ∀ row ∈ rest, 0 < row.2.val :=
      fun row member => positive row (List.mem_cons_of_mem _ member)
    have tailTotal := totalPaidFor_nonnegative rest market tailPositive
    have marketFits := fits market
    simp [totalPaidFor] at marketFits
    have sumFits : plan.total market + amount.val < 2 ^ 127 := by
      change 0 ≤ (List.map _ rest).sum at tailTotal
      omega
    simp only [tallyPayments, ite_eq_right (not_le.mpr amountPositive),
      ite_eq_right (not_le.mpr sumFits)]
    apply ih _ tailPositive
    intro key
    have bound := fits key
    by_cases same : key = market
    · subst key
      simp [PaymentPlan.record, totalPaidFor] at bound ⊢
      omega
    · simpa [PaymentPlan.record, totalPaidFor, same] using bound

/-- Every nonempty batch with positive payments and representable per-market
    totals succeeds in the extracted aggregation, for every input ordering. -/
theorem valid_batch_succeeds (env : Env) (payments : List Payment)
    (nonempty : payments ≠ []) (positive : ∀ payment ∈ payments, 0 < payment.2.val)
    (fits : ∀ key, totalPaidFor payments key < 2 ^ 127) :
    ∃ actual, payment_legs.aggregate_positive_payments env payments = ok actual := by
  cases payments with
  | nil => exact (nonempty rfl).elim
  | cons first rest =>
    let initial : PaymentPlan := ⟨[], fun _ => 0⟩
    obtain ⟨final, counted⟩ := tally_accepts_valid (first :: rest) initial positive
      (by simpa [initial] using fits)
    have agrees := aggregate_batch_matches_plan env (first :: rest)
    rw [planSupplyPayments] at agrees
    change (match (tallyPayments (first :: rest) initial).map _ with
      | .error reason => payment_legs.aggregate_positive_payments env (first :: rest) =
          fail reason.extractedError
      | .ok planned => ∃ result, payment_legs.aggregate_positive_payments env (first :: rest) =
          ok result ∧ result.map (fun row => (row.1, row.2.val)) = planned) at agrees
    rw [counted] at agrees
    obtain ⟨actual, success, _⟩ := agrees
    exact ⟨actual, success⟩

end ControllerAeneas.Proofs.SupplyPayments
