import ControllerAeneas.Proofs.Curve
import ControllerAeneas.Proofs.Model
import ControllerAeneas.Proofs.SupplyPayments

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs

namespace SourceBranches.ControllerLiquidationCredit

/-- The permissionless cleanup gate passes precisely for strict insolvency
with collateral at or below five USD. The inputs are the already-computed
WAD totals; the caller checks for open debt positions before this gate. -/
def dustCappedCleanupGate : Prop :=
  ∀ (debt collateral : math.fp.Wad) (cleanup : Result context.Context),
    (do
      let admits ← positions.liquidation.curve.is_socializable_bad_debt debt collateral
      massert (admits = true)
      cleanup) =
    if collateral.val < debt.val ∧ collateral.val ≤ 5 * 10^18
    then cleanup
    else fail .assertionFailure

theorem dust_capped_cleanup_gate : dustCappedCleanupGate := by
  intro debt collateral cleanup
  obtain ⟨admits, returned, condition⟩ :=
    spec_imp_eq_ok (is_socializable_bad_debt_spec debt collateral)
  rw [returned]
  cases admits <;> simp_all [massert]

/-- In the extracted Credit application, zero net shares do nothing. When
an existing receiver holds this market, positive net shares add exactly to
that market's balance and reuse its risk parameters. A new holding starts
at the credited shares and uses the reached listing's risk parameters. -/
def existingCredit : Prop :=
  ∀ env receiver key ctx (net : math.fp.Ray),
    (net = 0#i128 →
      positions.liquidation.apply.credit_supply_shares env receiver key net ctx =
        ok (receiver, ctx)) ∧
    (∀ raw : types.AccountPositionRaw,
      mapLookup receiver.supply_positions key = some raw →
      0 ≤ raw.scaled_amount.val → 0 < net.val →
      raw.scaled_amount.val + net.val < 2^127 →
      ∃ credited : math.fp.Ray,
        credited.val = raw.scaled_amount.val + net.val ∧
        positions.liquidation.apply.credit_supply_shares env receiver key net ctx = (do
          let rows ← aeneas_soroban_shim.Map.set receiver.supply_positions key
            { raw with scaled_amount := credited }
          ok ({ receiver with supply_positions := rows }, ctx))) ∧
    (∀ listing next,
      mapLookup receiver.supply_positions key = none → 0 < net.val →
      context.Context.require_spoke_asset ctx receiver.spoke_id key = ok (listing, next) →
      positions.liquidation.apply.credit_supply_shares env receiver key net ctx = (do
        let rows ← aeneas_soroban_shim.Map.set receiver.supply_positions key {
          scaled_amount := net
          liquidation_threshold := IScalar.hcast .U32 listing.liquidation_threshold
          liquidation_bonus := IScalar.hcast .U32 listing.liquidation_bonus
          loan_to_value := IScalar.hcast .U32 listing.loan_to_value
          liquidation_fees := IScalar.hcast .U32 listing.liquidation_fees }
        ok ({ receiver with supply_positions := rows }, next)))

theorem existing_credit : existingCredit := by
  intro env receiver key ctx net
  have nonzero {value : math.fp.Ray} (positive : 0 < value.val) : value ≠ 0#i128 :=
    fun zero => by simp [zero] at positive
  refine ⟨?_, ?_, ?_⟩
  · intro zero
    simp [positions.liquidation.apply.credit_supply_shares,
      math.fp.Ray.Insts.CoreCmpPartialEqRay.eq, math.fp.Ray.ZERO, zero]
  · intro raw found rawNonnegative netPositive fits
    obtain ⟨position, converted, fields⟩ := spec_imp_eq_ok (account_position_from_spec raw)
    obtain ⟨same, threshold, bonus, ltv, fees⟩ := fields
    obtain ⟨credited, added, sum⟩ := spec_imp_eq_ok (checked_add_raw_spec env
      position.scaled_amount net (by rw [same]; omega))
    have sameBalance : credited.val = raw.scaled_amount.val + net.val := by rw [sum, same]
    have creditedPositive : 0 < credited.val := by omega
    have castBack (x : Std.I128) (u : Std.U32) (equal : x.val = u.val) :
        IScalar.hcast .U32 x = u := by
      apply UScalar.eq_of_val_eq
      rw [IScalar.hcast_val_eq, equal]
      have bound := u.hBounds
      simp only [UScalarTy.numBits] at bound ⊢
      rw [Int.emod_eq_of_lt (by omega) (by omega)]
      simp
    refine ⟨credited, sameBalance, ?_⟩
    simp [positions.liquidation.apply.credit_supply_shares,
      math.fp.Ray.Insts.CoreCmpPartialEqRay.eq, math.fp.Ray.ZERO, nonzero netPositive,
      SupplyPayments.clone_key, map_get_eq, found, converted, math.fp.Ray.checked_add, added,
      update_or_remove_supply_position_exact, supply_position_row_exact, nonzero creditedPositive,
      castBack _ _ threshold, castBack _ _ bonus, castBack _ _ ltv, castBack _ _ fees]
  · intro listing next found netPositive loaded
    have bound := net.hBounds
    obtain ⟨credited, added, sum⟩ := spec_imp_eq_ok
      (checked_add_raw_spec env 0#i128 net (by
        simp only [IScalarTy.numBits] at bound
        simp
        omega))
    have same : credited = net := IScalar.eq_of_val_eq (by simpa using sum)
    rw [same] at added
    simp [positions.liquidation.apply.credit_supply_shares,
      math.fp.Ray.Insts.CoreCmpPartialEqRay.eq, math.fp.Ray.ZERO, nonzero netPositive,
      SupplyPayments.clone_key, map_get_eq, found, loaded, types.Account.get_or_create_supply_position,
      core.option.Option.map, core.option.Option.unwrap_or, math.fp.Ray.checked_add, added,
      update_or_remove_supply_position_exact, supply_position_row_exact]

end SourceBranches.ControllerLiquidationCredit
