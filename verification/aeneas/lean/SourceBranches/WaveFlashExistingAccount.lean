import SourceBranches.WaveControllerAccountGuards

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveFlashExistingAccount

open WaveControllerAccountGuards (denied reject_unentitled)

#guard read_discriminant errors.GenericError.AccountModeMismatch = 25#u32

/-- On Flash Position's existing-account route, a resolved account rejects
an unentitled caller before checking its spoke or mode. -/
def existingAccountEntitlement : Prop :=
  ∀ env caller id spoke mode cache account,
    id ≠ 0#u64 →
    storage.get_account env id = ok account →
    denied env id caller account.owner →
    account_store.load_or_create_account env caller id spoke mode .Multiply cache =
      fail .assertionFailure

theorem existing_account_entitlement : existingAccountEntitlement := by
  intro env caller id spoke mode cache account existing loaded rejected
  simp [account_store.load_or_create_account, existing, loaded, reject_unentitled rejected]

/-- With the two source mode values supplied, the generated comparator
rejects exactly a mismatch. The same guard is used by Flash Position and
Multiply when reusing an existing account. -/
def existingAccountWrongMode : Prop :=
  ∀ env stored requested,
    (stored = requested →
      account_mode_guard.require_matching_position_mode env stored requested = ok ()) ∧
    (stored ≠ requested →
      account_mode_guard.require_matching_position_mode env stored requested =
        fail .assertionFailure)

theorem existing_account_wrong_mode : existingAccountWrongMode := by
  intro env stored requested
  cases stored <;> cases requested <;>
    simp [account_mode_guard.require_matching_position_mode,
      types.PositionMode.Insts.CoreCmpPartialEqPositionMode.eq, massert,
      types.PositionMode.read_discriminant]

/-- The order through the generated account loader. It checks entitlement
and then the spoke before mode. The typed mode comparison attaches at the
opaque mode adapter because the shared account projection omits mode. -/
theorem wrong_mode_after_entitlement_and_spoke
    (env : aeneas_soroban_shim.Env) (caller : aeneas_soroban_shim.Address)
    (id : U64) (spoke : U32) (stored requested : types.PositionMode)
    (cache : context.Context) (account : types.Account)
    (existing : id ≠ 0#u64)
    (loaded : storage.get_account env id = ok account)
    (entitled : account_store.require_owner_or_delegate env id caller account.owner = ok ())
    (sameSpoke : account.spoke_id = spoke)
    (modeAdapter : account_store.require_mode_match env account requested =
      account_mode_guard.require_matching_position_mode env stored requested)
    (wrongMode : stored ≠ requested) :
    account_store.load_or_create_account env caller id spoke requested .Multiply cache =
      fail .assertionFailure := by
  have mismatch := (existing_account_wrong_mode env stored requested).2 wrongMode
  simp [account_store.load_or_create_account, account_store.require_spoke_match, existing,
    loaded, entitled, sameSpoke, modeAdapter, mismatch, massert]

end SourceBranches.WaveFlashExistingAccount
