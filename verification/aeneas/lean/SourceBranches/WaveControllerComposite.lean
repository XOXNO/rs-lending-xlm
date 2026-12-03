import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerComposite

/-- The direct generated registry gate propagates a read error. A successful
read admits exactly a present active hub. -/
theorem direct_hub_check (env : aeneas_soroban_shim.Env) (hub : U32) :
    spoke_config.require_hub_active env hub = (do
      let record ← storage.get_hub env hub
      massert (record.any (fun config => config.is_active))) := by
  unfold spoke_config.require_hub_active
  congr 1
  funext record
  cases record <;>
    simp [core.option.Option.is_some_and,
      spoke_config.require_hub_active.closure.Insts.CoreOpsFunctionFnOnceTupleHubConfigBool.call_once]

/-- At the reached direct hub check, a missing or inactive configuration
rejects with the generated assertion. -/
def inactiveHub : Prop :=
  ∀ env hub record, storage.get_hub env hub = ok record →
    record.any (fun config => config.is_active) = false →
    spoke_config.require_hub_active env hub = fail .assertionFailure

theorem inactive_hub : inactiveHub := by
  intro env hub record read inactive
  simp [direct_hub_check, read, inactive, massert]

end SourceBranches.WaveControllerComposite
