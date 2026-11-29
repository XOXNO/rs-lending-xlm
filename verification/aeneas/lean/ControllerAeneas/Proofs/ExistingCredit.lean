/-
The source-level arithmetic and ownership boundaries used by an existing-
account Credit liquidation.

This file deliberately does not model the public Soroban call, authorization,
the Pool fee-seizure child call, storage persistence, events, or transaction
rollback.  Those effects remain obligations of the linked Wasm/Host proof.
-/
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.Plan

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

namespace ControllerAeneas.Proofs

/-! ## Exact share split used by Credit -/

/-- The Credit allocation consumes every seized share exactly.  The protocol
fee is the ceiling of the bonus-share fee, never exceeds the bonus, and the
receiver therefore keeps at least the non-bonus part of the seizure. -/
theorem existing_credit_split_spec (env : Env) (seized bonus : math.fp.Ray)
    (feeRate : Std.U32) (bonusNonnegative : 0 ≤ bonus.val)
    (bonusBounded : bonus.val ≤ seized.val) (feeAdmitted : (feeRate.val : Int) < 10^4) :
    positions.liquidation.math.split_seized_shares env seized bonus feeRate ⦃ allocation =>
      IsCeil (bonus.val * feeRate.val) (10^4) allocation.1.val ∧
      allocation.1.val + allocation.2.val = seized.val ∧
      0 ≤ allocation.1.val ∧ allocation.1.val ≤ bonus.val ∧
      0 ≤ allocation.2.val ∧ allocation.2.val ≤ seized.val ∧
      seized.val - bonus.val ≤ allocation.2.val ⦄ := by
  apply WP.spec_mono
    (split_seized_shares_spec env seized bonus feeRate
      bonusNonnegative bonusBounded feeAdmitted)
  rintro allocation ⟨exactFee, conservation, feeNonnegative, feeWithinBonus,
    creditNonnegative, creditWithinSeizure⟩
  exact ⟨exactFee, conservation, feeNonnegative, feeWithinBonus,
    creditNonnegative, creditWithinSeizure, by omega⟩

/-- The split theorem constrains a concrete returning execution: splitting a
100-share seizure with 20 bonus shares and a 50% fee on the bonus returns an
allocation whose two components still sum to all 100 seized shares. -/
theorem existing_credit_split_nonvacuous :
    ∃ allocation,
      positions.liquidation.math.split_seized_shares ()
        (100#i128 : math.fp.Ray) (20#i128 : math.fp.Ray) 5000#u32 = ok allocation ∧
      allocation.1.val + allocation.2.val = 100 := by
  obtain ⟨allocation, returns, -, conservation, -, -, -, -, -⟩ := spec_imp_eq_ok
    (existing_credit_split_spec () (100#i128 : math.fp.Ray) (20#i128 : math.fp.Ray)
      5000#u32 (by norm_num) (by norm_num) (by norm_num))
  exact ⟨allocation, returns, conservation⟩

/-! ## Returned plan to exact Credit allocation -/

/-- Every Credit split selected from a returned liquidation plan is backed by
one held supply position.  The plan entry is positive and no larger than that
position; its fee and receiver allocation then conserve the entry exactly.

The `Nodup` premise is the list-model form of the Soroban `Map` key
uniqueness enforced by the host. -/
theorem existing_credit_plan_entry_spec (env : Env) (account : types.Account)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (cache cache' : context.Context) (plan : positions.liquidation.math.LiquidationPlan)
    (keysUnique : ((account.supply_positions :
      List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup)
    (planReturns : positions.liquidation.plan.build_liquidation_plan
      env account payments cache = ok (plan, cache'))
    (entry : types.SeizeEntry) (entryInPlan : entry ∈ (plan.seized : List types.SeizeEntry))
    (bonusNonnegative : 0 ≤ entry.bonus_scaled.val)
    (bonusBounded : entry.bonus_scaled.val ≤ entry.scaled_amount.val)
    (feeAdmitted : (entry.liquidation_fees.val : Int) < 10^4) :
    ∃ position : types.AccountPositionRaw,
      mapLookup account.supply_positions entry.hub_asset = some position ∧
      0 < entry.scaled_amount.val ∧
      entry.scaled_amount.val ≤ position.scaled_amount.val ∧
      positions.liquidation.math.split_seized_shares env entry.scaled_amount
        entry.bonus_scaled entry.liquidation_fees ⦃ allocation =>
          IsCeil (entry.bonus_scaled.val * entry.liquidation_fees.val) (10^4)
            allocation.1.val ∧
          allocation.1.val + allocation.2.val = entry.scaled_amount.val ∧
          0 ≤ allocation.1.val ∧ allocation.1.val ≤ entry.bonus_scaled.val ∧
          0 ≤ allocation.2.val ∧ allocation.2.val ≤ entry.scaled_amount.val ∧
          entry.scaled_amount.val - entry.bonus_scaled.val ≤ allocation.2.val ⦄ := by
  obtain ⟨entriesWithinHoldings, -⟩ :=
    build_liquidation_plan_seized_le_held env account payments cache cache' plan
      keysUnique planReturns
  obtain ⟨position, lookupPosition, entryPositive, entryWithinPosition⟩ :=
    entriesWithinHoldings entry entryInPlan
  exact ⟨position, lookupPosition, entryPositive, entryWithinPosition,
    existing_credit_split_spec env entry.scaled_amount entry.bonus_scaled
      entry.liquidation_fees bonusNonnegative bonusBounded feeAdmitted⟩

/-! ## Short-receipt scaling preserves the holding bound -/

/-- A short receipt cannot turn a plan-valid Credit seizure into an
over-seizure.  The scaled entry stays below the original entry and therefore
below the held position.  Its exact fee-plus-receiver conservation is over
the scaled seizure, not the pre-scaling plan value. -/
theorem existing_credit_scaled_plan_entry_spec (env : Env) (account : types.Account)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (cache cache' : context.Context) (plan : positions.liquidation.math.LiquidationPlan)
    (keysUnique : ((account.supply_positions :
      List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup)
    (planReturns : positions.liquidation.plan.build_liquidation_plan
      env account payments cache = ok (plan, cache'))
    {received planned : Int} {entry permitted : types.SeizeEntry}
    (entryInPlan : entry ∈ (plan.seized : List types.SeizeEntry))
    (scaled : ScaledEntry received planned entry permitted)
    (receivedNonnegative : 0 ≤ received) (shortReceipt : received < planned)
    (amountNonnegative : 0 ≤ entry.amount.val)
    (bonusNonnegative : 0 ≤ entry.bonus_scaled.val)
    (bonusBounded : entry.bonus_scaled.val ≤ entry.scaled_amount.val)
    (feeAdmitted : (entry.liquidation_fees.val : Int) < 10^4) :
    ∃ position : types.AccountPositionRaw, ∃ fee credit : math.fp.Ray,
      mapLookup account.supply_positions entry.hub_asset = some position ∧
      0 ≤ permitted.scaled_amount.val ∧
      permitted.scaled_amount.val ≤ entry.scaled_amount.val ∧
      permitted.scaled_amount.val ≤ position.scaled_amount.val ∧
      positions.liquidation.math.split_seized_shares env permitted.scaled_amount
        permitted.bonus_scaled permitted.liquidation_fees = ok (fee, credit) ∧
      IsCeil (permitted.bonus_scaled.val * entry.liquidation_fees.val) (10^4) fee.val ∧
      fee.val + credit.val = permitted.scaled_amount.val ∧
      0 ≤ fee.val ∧ fee.val ≤ permitted.bonus_scaled.val ∧
      0 ≤ credit.val ∧ credit.val ≤ permitted.scaled_amount.val := by
  obtain ⟨entriesWithinHoldings, -⟩ :=
    build_liquidation_plan_seized_le_held env account payments cache cache' plan
      keysUnique planReturns
  obtain ⟨position, lookupPosition, entryPositive, entryWithinPosition⟩ :=
    entriesWithinHoldings entry entryInPlan
  obtain ⟨-, -, -, scaledWithinEntry, -, -⟩ :=
    scaled.proportional receivedNonnegative shortReceipt entryPositive.le amountNonnegative
  have scaledWithinPosition : permitted.scaled_amount.val ≤ position.scaled_amount.val :=
    le_trans scaledWithinEntry entryWithinPosition
  obtain ⟨fee, credit, splitReturns, exactFee, conservation, feeNonnegative,
    feeWithinBonus, creditNonnegative, creditWithinSeizure⟩ :=
    scaled_entry_credit_fee_exact env scaled receivedNonnegative shortReceipt
      amountNonnegative bonusNonnegative bonusBounded feeAdmitted
  have scaledNonnegative : 0 ≤ permitted.scaled_amount.val := by omega
  exact ⟨position, fee, credit, lookupPosition, scaledNonnegative, scaledWithinEntry,
    scaledWithinPosition, splitReturns, exactFee, conservation, feeNonnegative,
    feeWithinBonus, creditNonnegative, creditWithinSeizure⟩

/-! ## Receiver ownership boundary -/

/-- A non-empty existing-account Credit application cannot return successfully
unless the receiver and liquidated account belong to the same spoke. -/
theorem existing_credit_nonempty_requires_same_spoke (env : Env)
    (account receiver : types.Account) (seized : List types.SeizeEntry)
    (cache : context.Context) (result : types.Account × types.Account × context.Context)
    (nonempty : seized ≠ [])
    (completed : positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver seized cache = ok result) :
    receiver.spoke_id = account.spoke_id := by
  cases seized with
  | nil => exact (nonempty rfl).elim
  | cons entry remaining =>
    exact applied_share_credit_requires_same_spoke
      env account receiver entry remaining cache result completed

/-- Consequently a wrong-spoke existing Credit is a rejection: it cannot
return an updated account pair.  The extraction reports an assertion failure;
the public contract error code is proved only by the linked Wasm theorem. -/
theorem existing_credit_wrong_spoke_cannot_return (env : Env)
    (account receiver : types.Account) (entry : types.SeizeEntry)
    (remaining : List types.SeizeEntry) (cache : context.Context)
    (result : types.Account × types.Account × context.Context)
    (wrongSpoke : receiver.spoke_id ≠ account.spoke_id) :
    positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver (entry :: remaining) cache ≠ ok result := by
  intro completed
  exact wrongSpoke (applied_share_credit_requires_same_spoke
    env account receiver entry remaining cache result completed)

end ControllerAeneas.Proofs
