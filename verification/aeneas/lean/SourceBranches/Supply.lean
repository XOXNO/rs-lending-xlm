import ControllerAeneas.Proofs.SpokeUsage

open Aeneas Aeneas.Std Result

namespace SourceBranches.Supply

open controller_aeneas in
/-- The buffered supply row rejects the cap after the arithmetic needed to
reach the comparison fits. The extraction encodes SpokeSupplyCapReached as
a panic and does not model an SDK return code or live transaction. -/
def controllerSupplyCap : Prop :=
  ∀ env (usage : types.SpokeUsageRaw) delta cap index (decimals : U32),
    decimals.val < 27 → 0 < (index : math.fp.Ray).val → 0 ≤ (cap : I128).val →
    cap.val * 10^(27 - decimals.val) < 2^127 →
    0 ≤ usage.supplied_scaled_ray.val → 0 ≤ (delta : math.fp.Ray).val →
    usage.supplied_scaled_ray.val + delta.val < 2^127 →
    cap.val * 10^(27 - decimals.val) * 10^27 <
      (usage.supplied_scaled_ray.val + delta.val) * index.val →
    spoke_usage.entry_usage_row env .Supply usage delta cap index decimals = fail .panic

theorem controller_supply_cap : controllerSupplyCap := by
  intro env usage delta cap index decimals supported positive nonnegative scaledFits
    usageNonnegative deltaNonnegative fits exceeds
  have guard := ControllerAeneas.Proofs.SpokeUsage.supply_entry_usage_row_admitted
    env usage delta cap index decimals supported positive nonnegative scaledFits
    usageNonnegative deltaNonnegative
  exact guard.2.mpr (Or.inr ⟨fits, exceeds⟩)

/-- One asset unit at 18 decimals fits the cap. A second unit reaches
the cap comparison after both the conversion and the sum fit. -/
theorem controller_supply_cap_has_arithmetic_witness (env : controller_aeneas.aeneas_soroban_shim.Env) :
    controller_aeneas.spoke_usage.entry_usage_row env .Supply
      ⟨1000000000#i128, 0#i128⟩ 1000000000#i128 1#i128
      1000000000000000000000000000#i128 18#u32 = fail .panic := by
  apply controller_supply_cap <;> decide

end SourceBranches.Supply
