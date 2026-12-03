import PoolAeneas.Funs

open Aeneas Aeneas.Std Result pool_aeneas

namespace SourceBranches.PoolFlashNativeGuards

/-- After an executable lookup succeeds, only its Wasm case permits the
continuation. The guard does not inspect the code hash. -/
def wasmReceiver : Prop :=
  ∀ env (executable : Option aeneas_pool_shim.Executable) (continueWith : Result Unit),
    (do
      validation.require_wasm_executable env executable
      continueWith) =
    match executable with
    | some (.Wasm _) => continueWith
    | none | some .StellarAsset | some .Account => fail .assertionFailure

theorem wasm_receiver : wasmReceiver := by
  intro env executable continueWith
  rcases executable with _ | executable
  · simp [validation.require_wasm_executable, massert]
  · cases executable <;> simp [validation.require_wasm_executable, massert]

/-- At each of the three balance checks, the reached assertion passes
exactly when the independently observed balance equals the expected one. -/
def checkedBalance : Prop :=
  ∀ env (observed expected : I128) (continueWith : Result Unit),
    (do
      ops.flash.require_flash_balance env observed expected
      continueWith) =
    if observed.val = expected.val then continueWith else fail .assertionFailure

theorem checked_balance : checkedBalance := by
  intro env observed expected continueWith
  by_cases equal : observed.val = expected.val <;>
    simp [ops.flash.require_flash_balance, IScalar.eq_equiv, massert, equal]

/-- Once an allowance read returns, only sufficient allowance continues to
the pull. Equality is sufficient and a short allowance blocks all later work. -/
def checkedAllowance : Prop :=
  ∀ env (observed required : I128) (continueWith : Result Unit),
    (do
      ops.flash.require_flash_allowance env observed required
      continueWith) =
    if required.val ≤ observed.val then continueWith else fail .assertionFailure

theorem checked_allowance : checkedAllowance := by
  intro env observed required continueWith
  by_cases sufficient : required.val ≤ observed.val <;>
    simp [ops.flash.require_flash_allowance, IScalar.le_equiv, massert, sufficient]

end SourceBranches.PoolFlashNativeGuards
