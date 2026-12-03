namespace NativeWasmiFuel.Bridge

open Aeneas.Std
open Code.store (Fuel)
open SorobanLean.Host.Budget

theorem sufficient_fuel_matches (counter : Fuel) (delta : U64) :
    Fuel.sufficient_fuel counter delta =
      .ok (if delta.val ≤ counter.remaining.val then .Ok () else .Err .OutOfFuel) := by
  have checked := U64.checked_sub_bv_spec counter.remaining delta
  rw [Fuel.sufficient_fuel]
  cases sub : U64.checked_sub counter.remaining delta with
  | none =>
    rw [sub] at checked
    simp [lift, bind_ok, core.option.Option.map, core.option.Option.ok_or, Nat.not_le.mpr checked]
  | some remaining =>
    rw [sub] at checked
    obtain ⟨enough, _, _⟩ := checked
    simp [lift, bind_ok, core.option.Option.map, core.option.Option.ok_or, enough,
      Fuel.sufficient_fuel.closure.Insts.CoreOpsFunctionFnOnceTupleU64Tuple.call_once]

theorem sufficient_fuel_projects (counter : Fuel) (delta : UInt64) :
    Fuel.sufficient_fuel counter (fromWord delta) =
      .ok (if delta ≤ (budgetCounters counter).total - (budgetCounters counter).consumed
        then .Ok () else .Err .OutOfFuel) := by
  rw [sufficient_fuel_matches, remaining_matches]
  rfl

end NativeWasmiFuel.Bridge
