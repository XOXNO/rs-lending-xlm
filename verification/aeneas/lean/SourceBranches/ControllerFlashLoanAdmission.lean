import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerFlashLoanAdmission

abbrev Env := controller_aeneas.aeneas_soroban_shim.Env
abbrev Address := _root_.aeneas_soroban_shim.Address

theorem wasm_receiver_exact (env : Env) (receiver : Address) :
    validation.require_wasm_receiver env receiver = (do
      let executable ← aeneas_soroban_shim.Address.executable receiver
      match executable with
      | some (.Wasm _) => ok ()
      | _ => fail .assertionFailure) := by
  unfold validation.require_wasm_receiver
  congr 1
  funext executable
  cases executable with
  | none => simp [validation.require_wasm_executable]
  | some kind => cases kind <;> simp [validation.require_wasm_executable]

/-- On the typed source boundary, admission starts with caller authorization
and checks the requested asset, amount and receiver before dispatch. The
Controller sets the temporary flash flag around the exact Pool invocation
and publishes the returned fee only after the guard completes. -/
def flashAdmission : Prop :=
  ∀ (env : Env) (caller : Address) (key : types.HubAssetKey) (amount : I128)
    (receiver : Address) (data : aeneas_soroban_shim.Bytes),
    paused_entry.flash_loan env caller key amount receiver data = (do
      pausable.when_not_paused env
      aeneas_soroban_shim.Address.require_auth caller
      risk.validation.entry_auth.require_not_flash_loaning env
      validation.require_positive_amount env amount
      spoke_config.require_hub_active env key.hub_id
      validation.require_wasm_receiver env receiver
      let cache ← context.Context.new env
      let (pool, _) ← context.Context.cached_pool_address cache
      let previous ← storage.is_flash_loan_ongoing env
      storage.set_flash_loan_ongoing env true
      let fee ← external.pool.pool_flash_loan_call env pool key caller receiver amount data
      let _ ← if previous then ok () else storage.set_flash_loan_ongoing env false
      events.FlashLoanEvent.publish {
        hub_id := key.hub_id, asset := key.asset, receiver, caller, amount, fee } env)

theorem flash_admission : flashAdmission := by
  intro env caller key amount receiver data
  simp [paused_entry.flash_loan, paused_entry.operations.strategies.flash_loan.process_flash_loan,
    risk.validation.entry_auth.require_authorized_caller, storage.with_flash_guard,
    paused_entry.operations.strategies.flash_loan.process_flash_loan.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once,
    aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone]
  repeat (first | congr 1; funext _)
  split <;> simp_all

end SourceBranches.ControllerFlashLoanAdmission
