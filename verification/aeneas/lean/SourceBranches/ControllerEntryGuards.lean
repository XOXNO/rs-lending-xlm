import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerEntryGuards

/-- The extracted common guard rejects the empty vector and accepts every
nonempty vector without inspecting its entries. -/
theorem require_non_empty_payments_exact {α : Type} (env : aeneas_soroban_shim.Env)
    (payments : List α) :
    validation.require_non_empty_payments env payments =
      match payments with
      | [] => fail .assertionFailure
      | _ :: _ => ok () := by
  cases payments <;>
    simp [validation.require_non_empty_payments, aeneas_soroban_shim.Vec.is_empty, massert]

/-- At the first payment guard in liquidation, the raw debt-payment
vector is checked before any continuation from that guard can run. -/
def emptyPayments : Prop :=
  ∀ env (payments : List (types.HubAssetKey × I128)) (continueWith : Result U64),
    payments = [] →
    (do
      validation.require_non_empty_payments env payments
      continueWith) = fail .assertionFailure

theorem empty_payments : emptyPayments := by
  intro env payments continueWith empty
  subst payments
  simp [require_non_empty_payments_exact]

/-- The generated flash-session guard tests the returned flag without any
further effects. A storage failure propagates from the first bind. -/
theorem flash_guard_exact (env : aeneas_soroban_shim.Env) :
    risk.validation.entry_auth.require_not_flash_loaning env = (do
      let active ← storage.is_flash_loan_ongoing env
      if active then fail .assertionFailure else ok ()) := by
  unfold risk.validation.entry_auth.require_not_flash_loaning
  congr 1
  funext active
  cases active <;> simp [massert]

/-- Reached guard shared by liquidation, permissionless bad-debt cleanup,
and owner-authorized forced socialization. -/
def flashInProgress : Prop :=
  ∀ env, storage.is_flash_loan_ongoing env = ok true →
    risk.validation.entry_auth.require_not_flash_loaning env = fail .assertionFailure

theorem flash_in_progress : flashInProgress := by
  intro env active
  simp [flash_guard_exact, active]

/-- If the SDK authorization call fails, the extracted admission guard
returns that same error before reading the flash-session flag. -/
def callerAuthorization : Prop :=
  ∀ env caller error,
    aeneas_soroban_shim.Address.require_auth caller = fail error →
    risk.validation.entry_auth.require_authorized_caller env caller = fail error

theorem caller_authorization : callerAuthorization := by
  intro env caller error denied
  simp [risk.validation.entry_auth.require_authorized_caller, denied]

/-- When authorization succeeds, an active flash session rejects at the
shared generated guard. -/
def authorizedFlashInProgress : Prop :=
  ∀ env caller,
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok true →
    risk.validation.entry_auth.require_authorized_caller env caller = fail .assertionFailure

theorem authorized_flash_in_progress : authorizedFlashInProgress := by
  intro env caller authorized active
  simp [risk.validation.entry_auth.require_authorized_caller,
    authorized, flash_in_progress env active]

/-- The extracted common amount guard rejects zero and negative i128
values once the route reaches principal validation. -/
def nonpositiveAmount : Prop :=
  ∀ env (amount : I128), amount.val ≤ 0 →
    validation.require_positive_amount env amount = fail .assertionFailure

theorem nonpositive_amount : nonpositiveAmount := by
  intro env amount nonpositive
  simp [validation.require_positive_amount, IScalar.lt_equiv, not_lt_of_ge nonpositive, massert]

end SourceBranches.ControllerEntryGuards
