import ControllerAeneas.Proofs.AccountLoad

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveFlashAdmissionMint

open aeneas_soroban_shim

/-- After amount and hub validation, Normal is the only decoded position
mode that fails the extracted Flash Position mode guard. -/
def invalidPositionMode : Prop :=
  ∀ env mode,
    flash_admission.require_flash_position_mode env mode =
      match mode with
      | .Normal => fail .assertionFailure
      | .Multiply | .Long | .Short => ok ()

theorem invalid_position_mode : invalidPositionMode := by
  intro env mode
  cases mode <;> simp [flash_admission.require_flash_position_mode, massert]

/-- At the resolved Controller address, a matching receiver rejects before
Context construction or any Pool read. -/
def controllerReceiver : Prop :=
  ∀ env debt receiver,
    Env.current_contract_address env = ok receiver →
    flash_admission.require_flash_position_receiver env receiver debt = fail .assertionFailure

theorem controller_receiver : controllerReceiver := by
  intro env debt receiver controller
  simp [flash_admission.require_flash_position_receiver, controller,
    core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    Address.Insts.CoreCmpPartialEqAddress.eq, massert]

/-- A non-Controller receiver that equals the resolved Pool address fails
before reading the market flash-loan flag. -/
def poolReceiver : Prop :=
  ∀ env debt receiver controller cache resolved,
    Env.current_contract_address env = ok controller →
    receiver ≠ controller →
    context.Context.new env = ok cache →
    context.Context.cached_pool_address cache = ok (receiver, resolved) →
    flash_admission.require_flash_position_receiver env receiver debt = fail .assertionFailure

theorem pool_receiver : poolReceiver := by
  intro env debt receiver controller cache resolved current distinct fresh pool
  simp [flash_admission.require_flash_position_receiver, current, distinct, fresh, pool,
    core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    Address.Insts.CoreCmpPartialEqAddress.eq, massert]

/-- The debt market's flag selects the exact result after both address
guards and a successful Pool market observation. -/
theorem flash_loan_flag_exact (env : Env) (debt : types.HubAssetKey)
    (receiver controller pool : Address) (start resolved reached : context.Context)
    (market : types.PoolSyncData)
    (current : Env.current_contract_address env = ok controller)
    (differentController : receiver ≠ controller)
    (fresh : context.Context.new env = ok start)
    (poolAddress : context.Context.cached_pool_address start = ok (pool, resolved))
    (differentPool : receiver ≠ pool)
    (sync : context.Context.cached_pool_sync_data resolved debt = ok (market, reached)) :
    flash_admission.require_flash_position_receiver env receiver debt =
      (if market.params.is_flashloanable then ok (controller, reached) else fail .assertionFailure) := by
  cases flag : market.params.is_flashloanable <;>
    simp [flash_admission.require_flash_position_receiver, current, differentController, fresh,
      poolAddress, differentPool, sync, flag, core.cmp.PartialEq.ne.trait_default,
      core.cmp.PartialEq.ne.default, Address.Insts.CoreCmpPartialEqAddress.eq, massert]

/-- A successfully read disabled flag rejects the chosen debt market before
the account branch can be reached. -/
def flashloanDisabled : Prop :=
  ∀ env debt receiver controller pool start resolved reached market,
    Env.current_contract_address env = ok controller →
    receiver ≠ controller →
    context.Context.new env = ok start →
    context.Context.cached_pool_address start = ok (pool, resolved) →
    receiver ≠ pool →
    context.Context.cached_pool_sync_data resolved debt = ok (market, reached) →
    market.params.is_flashloanable = false →
    flash_admission.require_flash_position_receiver env receiver debt = fail .assertionFailure

theorem flashloan_disabled : flashloanDisabled := by
  intro env debt receiver controller pool start resolved reached market current distinctController
    fresh poolAddress distinctPool sync disabled
  rw [flash_loan_flag_exact env debt receiver controller pool start resolved reached market
    current distinctController fresh poolAddress distinctPool sync, disabled]
  rfl

/-- At the existing-account branch, missing metadata or owner fail the
mandatory read before entitlement, spoke or mode checks. -/
def accountMissing : Prop :=
  ∀ env caller id spoke mode cache,
    id ≠ 0#u64 →
    (storage.try_get_account_meta env id = ok none ∨
      ∃ metadata, storage.try_get_account_meta env id = ok (some metadata) ∧
        storage.try_account_owner env id = ok none) →
    account_store.load_or_create_account env caller id spoke mode .Multiply cache = fail .panic

theorem account_missing : accountMissing := by
  intro env caller id spoke mode cache existing absent
  have missing := ControllerAeneas.Proofs.AccountLoad.mandatory_account_absent absent
  simp [account_store.load_or_create_account, existing, missing]

/-- The outer receipt comparison precedes the positivity assertion.
A mismatching observation rejects independently of its sign. -/
def reportedDebtMismatch : Prop :=
  ∀ env reported measured,
    measured ≠ reported →
    flash_receipts.require_mint_receipt env reported measured = fail .assertionFailure

theorem reported_debt_mismatch : reportedDebtMismatch := by
  intro env reported measured mismatch
  simp [flash_receipts.require_mint_receipt, mismatch, massert]

/-- The mint positivity assertion applies after the two observations agree.
In particular, it cannot reject when the upstream borrow returns a positive
receipt and the subsequent measurement agrees. -/
def emptyMintReceipt : Prop :=
  ∀ env (reported measured : I128),
    measured = reported →
    flash_receipts.require_mint_receipt env reported measured =
      (if 0 < reported.val then ok () else fail .assertionFailure)

theorem empty_mint_receipt : emptyMintReceipt := by
  intro env reported measured same
  subst measured
  simp [flash_receipts.require_mint_receipt, massert]

/-- A successful forwarding measurement at or below zero fails the
extracted final forwarding assertion. -/
def emptyReceiverReceipt : Prop :=
  ∀ env (forwarded : I128),
    forwarded.val ≤ 0 →
    flash_receipts.require_forwarded_receipt env forwarded = fail .assertionFailure

theorem empty_receiver_receipt : emptyReceiverReceipt := by
  intro env forwarded nonpositive
  have rejects : ¬ 0 < forwarded.val := by omega
  simp [flash_receipts.require_forwarded_receipt, massert, rejects]

end SourceBranches.WaveFlashAdmissionMint
