import ControllerAeneas.Proofs.AccountLoad
import ControllerAeneas.Proofs.Curve
import SourceBranches.ControllerMarketAdministration

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs ControllerAeneas.Proofs.AccountLoad
open controller_aeneas.positions.liquidation

namespace SourceBranches.WaveControllerBadDebtEntry

#guard read_discriminant errors.GenericError.AccountNotFound = 24#u32
#guard read_discriminant errors.CollateralError.DebtPositionNotFound = 120#u32

/-- Direct caller authorization is the first operation of permissionless
cleanup. The typed Host failure is forwarded by the source entry. -/
def cleanupCallerAuthorization : Prop :=
  ∀ env caller id error,
    aeneas_soroban_shim.Address.require_auth caller = fail error →
    process_clean_bad_debt env caller id = fail error

theorem cleanup_caller_authorization : cleanupCallerAuthorization := by
  intro env caller id error rejected
  simp [process_clean_bad_debt, rejected]

/-- Both typed cleanup paths dispatch to a shared account load. The prefix
is authorization and flash gating in the permissionless entry, and the
owner-only wrapper and flash gating in the administrative entry. -/
def cleanupAccountMissing : Prop :=
  ∀ env id gate cache,
    context.Context.new env = ok cache →
    (storage.try_get_account_meta env id = ok none ∨
      ∃ metadata, storage.try_get_account_meta env id = ok (some metadata) ∧
        storage.try_account_owner env id = ok none) →
    socialize_bad_debt env id gate = fail .panic

theorem cleanup_account_missing : cleanupAccountMissing := by
  intro env id gate cache ready missing
  simp [socialize_bad_debt, ready, mandatory_account_absent missing]

/-- Both modes reject a loaded account with no debt before reading risk
totals or calling cleanup. -/
def cleanupNoDebt : Prop :=
  ∀ env id gate cache account,
    context.Context.new env = ok cache →
    storage.get_account env id = ok account →
    aeneas_soroban_shim.Map.is_empty account.borrow_positions = ok true →
    socialize_bad_debt env id gate = fail .assertionFailure

theorem cleanup_no_debt : cleanupNoDebt := by
  intro env id gate cache account ready loaded empty
  simp [socialize_bad_debt, ready, loaded, empty, massert]

/-- The production owner macro rejects absent governance ownership or
forwards failed authorization before renewal and the cleanup body. -/
def forceOwnerGate : Prop :=
  ∀ env id,
    market_admin_entry.force_socialize_bad_debt env id = (do
      let owner ← ownable.get_owner env
      match owner with
      | none => fail .panic
      | some address =>
        aeneas_soroban_shim.Address.require_auth address
        storage.renew_controller_instance env
        process_force_socialize_bad_debt env id)

theorem force_owner_gate : forceOwnerGate := by
  intro env id
  simp [market_admin_entry.force_socialize_bad_debt, ControllerMarketAdministration.owner_prelude]
  congr 1
  funext owner
  cases owner <;> simp

/-- Once the two generated scans determine the exact supply and debt seize
entries, the cleanup calls the Pool, persists buffered usage, publishes
pre-cleanup USD totals, removes the Controller account and burns its NFT,
in that order. Each failure aborts the remaining typed effects. -/
theorem cleanup_effect_order (env : aeneas_soroban_shim.Env) (cache : context.Context)
    (id : U64) (account : types.Account) (totals : risk.totals.AccountRiskTotals) :
    bad_debt.execute_bad_debt_cleanup env cache id account totals = (do
      let supply ← storage.iter_typed_positions account.supply_positions
      let (afterSupply, supplyEntries) ←
        bad_debt.execute_bad_debt_cleanup_loop0 supply cache account.spoke_id []
      let debt ← storage.iter_debt_positions account.borrow_positions
      let (afterDebt, entries) ←
        bad_debt.execute_bad_debt_cleanup_loop1 debt afterSupply account.spoke_id supplyEntries
      let (pool, ready) ← context.Context.cached_pool_address afterDebt
      external.pool.pool_seize_positions_call env pool entries
      let written ← context.Context.persist_spoke_usage ready
      events.CleanBadDebtEvent.publish ⟨id, totals.total_debt, totals.total_collateral⟩ env
      storage.remove_account_entry env id
      let nft ← storage.protocol.get_position_nft env
      external.position_nft.nft_burn_call env nft id
      ok written) := by
  simp [bad_debt.execute_bad_debt_cleanup, aeneas_soroban_shim.Vec.new,
    math.fp.Wad.raw, account_store.remove_account_and_burn_nft, Std.bind_assoc]

open Classical in
/-- Both cleanup modes use current risk totals. Permissionless cleanup
requires strict insolvency and at most five USD collateral. The owner-only
mode requires strict insolvency. An admitted branch then executes the
generated cleanup with the accounts and totals that passed the gate. -/
noncomputable def admittedBadDebtOutcome : Prop :=
  ∀ env id gate cache account totals priced,
    context.Context.new env = ok cache →
    storage.get_account env id = ok account →
    aeneas_soroban_shim.Map.is_empty account.borrow_positions = ok false →
    risk.totals.calculate_account_risk_totals env cache account.supply_positions
      account.borrow_positions = ok (totals, priced) →
    socialize_bad_debt env id gate =
      if totals.total_collateral.val < totals.total_debt.val ∧
        (gate = .DustCapped → totals.total_collateral.val ≤ 5 * 10^18)
      then (do
        let _ ← bad_debt.execute_bad_debt_cleanup env priced id account totals
        ok ())
      else fail .assertionFailure

theorem admitted_bad_debt_outcome : admittedBadDebtOutcome := by
  intro env id gate cache account totals priced ready loaded debt pricedTotals
  cases gate with
  | DustCapped =>
    obtain ⟨decision, computed, meaning⟩ := spec_imp_eq_ok
      (ControllerAeneas.Proofs.is_socializable_bad_debt_spec totals.total_debt totals.total_collateral)
    cases decision <;>
      simp_all [socialize_bad_debt, massert]
  | InsolventOnly =>
    by_cases insolvent : totals.total_collateral.val < totals.total_debt.val <;>
      simp [socialize_bad_debt, ready, loaded, debt, pricedTotals,
        ControllerAeneas.Proofs.wad_gt, insolvent, massert]

end SourceBranches.WaveControllerBadDebtEntry
