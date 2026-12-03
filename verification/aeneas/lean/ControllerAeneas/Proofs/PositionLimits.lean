import ControllerAeneas.Proofs.SupplyPayments

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.PositionLimits

abbrev Key := types.HubAssetKey

def heldKeys (account : types.Account) : types.AccountPositionType → List Key
  | .Deposit => account.supply_positions.map Prod.fst
  | .Borrow => account.borrow_positions.map Prod.fst

def limitFor (limits : types.PositionLimits) : types.AccountPositionType → U32
  | .Deposit => limits.max_supply_positions
  | .Borrow => limits.max_borrow_positions

open Classical in
/-- Count each requested market once and only if it is absent from the position map. -/
noncomputable def freshCount (held seen : List Key) : List Key → Nat
  | [] => 0
  | key :: rest =>
    if key ∈ seen then freshCount held seen rest
    else freshCount held (seen ++ [key]) rest + if key ∈ held then 0 else 1

open Classical in
private theorem keys_any {α : Type} (rows : List (Key × α)) (key : Key) :
    (rows.any fun row => decide (row.1 = key)) = decide (key ∈ rows.map Prod.fst) := by
  rw [Bool.eq_iff_iff, List.any_eq_true, decide_eq_true_eq]
  exact ⟨fun ⟨row, member, same⟩ => List.mem_map.mpr ⟨row, member, of_decide_eq_true same⟩,
    fun member => let ⟨row, inRows, same⟩ := List.mem_map.mp member
                  ⟨row, inRows, decide_eq_true same⟩⟩

open Classical in
private theorem contains_key {α : Type} (rows : List (Key × α)) (key : Key) :
    aeneas_soroban_shim.Map.contains_key rows key = ok (decide (key ∈ rows.map Prod.fst)) := by
  simp only [aeneas_soroban_shim.Map.contains_key, aeneas_soroban_shim.Map.get, bind_ok, Option.isSome_map,
    List.isSome_find?, keys_any]

private theorem count_step (account : types.Account) (side rows seen count) :
    risk.validation.validate_bulk_position_limits_loop rows account.supply_positions account.borrow_positions
      side seen count = (do
      let step ← risk.validation.validate_bulk_position_limits_loop.body account.supply_positions
        account.borrow_positions side rows seen count
      match step with
      | .done result => ok result
      | .cont (rest, nextSeen, nextCount) =>
        risk.validation.validate_bulk_position_limits_loop rest account.supply_positions account.borrow_positions
          side nextSeen nextCount) := by
  conv => lhs; unfold risk.validation.validate_bulk_position_limits_loop; rw [loop]
  congr 1
  funext step
  cases step with
  | done result => rfl
  | cont args => rcases args with ⟨_, _, _⟩; rfl

private theorem count_exact (account : types.Account) (side : types.AccountPositionType)
    (rows : List (Key × I128)) (seen : List (Key × Bool)) (count : U32)
    (fits : count.val + rows.length < 2 ^ 32) :
    ∃ result, risk.validation.validate_bulk_position_limits_loop rows account.supply_positions
      account.borrow_positions side seen count = ok result ∧
      result.val = count.val + freshCount (heldKeys account side) (seen.map Prod.fst) (rows.map Prod.fst) := by
  classical
  induction rows generalizing seen count with
  | nil =>
    refine ⟨count, ?_, by simp [freshCount]⟩
    rw [count_step]
    simp [risk.validation.validate_bulk_position_limits_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  | cons row rest ih =>
    rcases row with ⟨key, amount⟩
    have bound : count.val + rest.length < 2 ^ 32 := by simp at fits; omega
    rw [count_step]
    simp [risk.validation.validate_bulk_position_limits_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SupplyPayments.clone_key]
    simp only [bind_ok, contains_key seen key]
    by_cases prior : key ∈ seen.map Prod.fst
    · simpa only [prior, decide_true, ↓reduceIte, bind_ok, freshCount] using ih seen count bound
    · have inserted : aeneas_soroban_shim.Map.set seen key true = ok (seen ++ [(key, true)]) := by
        simp [aeneas_soroban_shim.Map.set, keys_any, prior]
      simp only [prior, decide_false, Bool.false_eq_true, ↓reduceIte, inserted, bind_ok]
      by_cases existsAlready : key ∈ heldKeys account side
      · have tail := ih (seen ++ [(key, true)]) count bound
        cases side <;> simp only [heldKeys] at existsAlready <;>
          simpa only [heldKeys, contains_key, freshCount, prior, existsAlready, decide_true,
            ↓reduceIte, bind_ok, List.map_append, List.map_cons, List.map_nil, Nat.add_zero] using tail
      · have addBound : count.val + (1#u32).val ≤ U32.max := by
          rw [U32.max_eq]
          change count.val + 1 ≤ 4294967295
          simp at fits
          omega
        obtain ⟨next, added, value⟩ := spec_imp_eq_ok (U32.add_spec addBound)
        have nextValue : next.val = count.val + 1 := value
        have nextFits : next.val + rest.length < 2 ^ 32 := by
          rw [nextValue]
          simp at fits
          omega
        obtain ⟨result, ran, resultValue⟩ := ih (seen ++ [(key, true)]) next nextFits
        refine ⟨result, ?_, ?_⟩
        · cases side <;> simp only [heldKeys] at existsAlready <;>
            simp only [contains_key, existsAlready, bind_ok, decide_false, Bool.false_eq_true, ↓reduceIte,
              added, ran]
        · simp only [freshCount, prior, existsAlready, ↓reduceIte, List.map_append,
            List.map_cons, List.map_nil, resultValue, nextValue]
          omega

theorem u32_length_exact (n : Nat) (fits : n < 2 ^ 32) :
    ∃ count, UScalar.tryMk .U32 n = ok count ∧ count.val = n := by
  have size := UScalar.tryMkOpt_eq .U32 n
  cases made : UScalar.tryMkOpt .U32 n with
  | none =>
    rw [made] at size
    exact (size (by simpa [UScalar.inBounds, UScalarTy.numBits] using fits)).elim
  | some value =>
    rw [made] at size
    exact ⟨value, by simp [UScalar.tryMk, made], size.1⟩

inductive SlotLimitOutcome where
  | admitted
  | overflow
  | exceedsLimit

/-- The slot arithmetic is shared by the extraction and the SDK model.
A top-up bypasses the limit comparison. -/
def slotLimitOutcome (limit : U32) (current added : Nat) : SlotLimitOutcome :=
  if added = 0 then .admitted
  else if 2 ^ 32 ≤ current + added then .overflow
  else if limit.val < current + added then .exceedsLimit
  else .admitted

def limitDecision (limit : U32) (current added : Nat) : Result Unit :=
  match slotLimitOutcome limit current added with
  | .admitted => ok ()
  | .overflow => fail .panic
  | .exceedsLimit => fail .assertionFailure

private theorem scalar_limit_exact (env : aeneas_soroban_shim.Env) (current added limit : U32) :
    (if added = 0#u32 then ok ()
      else do
        let total ← core.option.Option.unwrap_or_else
          risk.validation.validate_bulk_position_limits.closure.Insts.CoreOpsFunctionFnOnceTupleU32
          (U32.checked_add current added) env
        massert (total ≤ limit)) =
      limitDecision limit current.val added.val := by
  have zero : added = 0#u32 ↔ added.val = 0 :=
    ⟨fun h => by rw [h]; rfl, fun h => UScalar.eq_of_val_eq h⟩
  by_cases topUp : added.val = 0
  · simp [zero, topUp, limitDecision, slotLimitOutcome]
  · have checked := U32.checked_add_bv_spec current added
    cases total : U32.checked_add current added with
    | none =>
        rw [total] at checked
        have beyond : U32.max < current.val + added.val := checked
        rw [U32.max_eq] at beyond
        have overflow : 4294967296 ≤ current.val + added.val := by omega
        simp [zero, topUp, limitDecision, slotLimitOutcome, overflow, core.option.Option.unwrap_or_else,
          risk.validation.validate_bulk_position_limits.closure.Insts.CoreOpsFunctionFnOnceTupleU32.call_once]
    | some value =>
        rw [total] at checked
        have fits : ¬ 4294967296 ≤ current.val + added.val := by
          have h := checked.1
          rw [U32.max_eq] at h
          omega
        have valueEq : value.val = current.val + added.val := checked.2.1
        by_cases allowed : current.val + added.val ≤ limit.val
        · simp [zero, topUp, limitDecision, slotLimitOutcome, fits, core.option.Option.unwrap_or_else,
            UScalar.le_equiv, valueEq, allowed, Nat.not_lt_of_ge allowed, massert]
        · simp [zero, topUp, limitDecision, slotLimitOutcome, fits, core.option.Option.unwrap_or_else,
            UScalar.le_equiv, valueEq, allowed, Nat.lt_of_not_ge allowed, massert]

theorem position_limits_exact {env account side rows limits}
    (read : storage.get_position_limits env = ok limits)
    (heldFits : (heldKeys account side).length < 2 ^ 32)
    (batchFits : rows.length < 2 ^ 32) :
    risk.validation.validate_bulk_position_limits env account side rows =
      limitDecision (limitFor limits side) (heldKeys account side).length
        (freshCount (heldKeys account side) [] (rows.map Prod.fst)) := by
  obtain ⟨current, currentOk, currentValue⟩ := u32_length_exact _ heldFits
  obtain ⟨added, counted, addedValue⟩ := count_exact account side rows [] 0#u32 (by simpa using batchFits)
  have addedCount : added.val = freshCount (heldKeys account side) [] (rows.map Prod.fst) := by
    simpa using addedValue
  rw [← currentValue, ← addedCount, ← scalar_limit_exact env]
  cases side <;> simp only [heldKeys, List.length_map] at currentOk <;>
    simp [risk.validation.validate_bulk_position_limits, read, currentOk, limitFor,
      aeneas_soroban_shim.Map.len, aeneas_soroban_shim.Map.new, aeneas_soroban_shim.Vec.iter, counted, lift]

open Classical in
/-- On normalized payments, the source deduplication counts exactly the
filtered subsequence of markets absent from the position map. -/
theorem fresh_count_is_filtered_length (held seen : List Key) (rows : List (Key × I128))
    (unique : (rows.map Prod.fst).Nodup)
    (unseen : ∀ key ∈ rows.map Prod.fst, key ∉ seen) :
    freshCount held seen (rows.map Prod.fst) =
      (rows.filter fun row => decide (row.1 ∉ held)).length := by
  induction rows generalizing seen with
  | nil => rfl
  | cons row rest ih =>
    rcases row with ⟨key, amount⟩
    rw [List.map_cons, List.nodup_cons] at unique
    have keyUnseen := unseen key (by simp)
    have tailUnseen (target : Key) (member : target ∈ rest.map Prod.fst) : target ∉ seen ++ [key] := by
      have different : target ≠ key := fun equal => unique.1 (equal ▸ member)
      simp [different, unseen target (by simp [member])]
    have tail := ih (seen ++ [key]) unique.2 tailUnseen
    by_cases existing : key ∈ held <;> simp [freshCount, keyUnseen, existing, tail]

end ControllerAeneas.Proofs.PositionLimits
