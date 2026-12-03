import ControllerAeneas.Proofs.Model
import ControllerAeneas.Proofs.SupplyPayments

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs

namespace SourceBranches.ControllerPositionLookups

/-- Reading a collateral position either rejects an absent key at the
generated getter or recovers every field of the stored row. -/
def collateralLookup : Prop :=
  ∀ env account key,
    let read := positions.get_supply_position_or_panic env account key
    match mapLookup account.supply_positions key with
    | none => read = fail .panic
    | some raw => ∃ position, read = ok position ∧ TypedOf (key, raw) (key, position)

theorem collateral_lookup : collateralLookup := by
  intro env account key
  dsimp only
  cases found : mapLookup account.supply_positions key with
  | none =>
    simp [positions.get_supply_position_or_panic, SupplyPayments.clone_key, map_get_eq, found,
      core.option.Option.unwrap_or_else,
      positions.get_supply_position_or_panic.closure.Insts.CoreOpsFunctionFnOnceTupleAccountPositionRaw.call_once]
  | some raw =>
    obtain ⟨position, converted, fields⟩ := spec_imp_eq_ok (account_position_from_spec raw)
    refine ⟨position, ?_, rfl, fields⟩
    simp [positions.get_supply_position_or_panic, SupplyPayments.clone_key, map_get_eq, found,
      core.option.Option.unwrap_or_else, core.convert.IntoFrom.into, converted]

/-- Reading a debt position either rejects an absent key at the generated
getter or recovers the exact stored debt shares. -/
def debtLookup : Prop :=
  ∀ env account key,
    let read := positions.get_debt_position_or_panic env account key
    match mapLookup account.borrow_positions key with
    | none => read = fail .panic
    | some raw => read = ok ⟨raw.scaled_amount⟩

theorem debt_lookup : debtLookup := by
  intro env account key
  dsimp only
  cases found : mapLookup account.borrow_positions key with
  | none =>
    simp [positions.get_debt_position_or_panic, SupplyPayments.clone_key, map_get_eq, found,
      core.option.Option.unwrap_or_else,
      positions.get_debt_position_or_panic.closure.Insts.CoreOpsFunctionFnOnceTupleDebtPositionRaw.call_once]
  | some raw =>
    simp [positions.get_debt_position_or_panic, SupplyPayments.clone_key, map_get_eq, found,
      core.option.Option.unwrap_or_else, core.convert.IntoFrom.into,
      types.DebtPosition.Insts.CoreConvertFromShared0DebtPositionRaw.from, ray_from_same]

end SourceBranches.ControllerPositionLookups
