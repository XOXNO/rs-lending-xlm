/-
Soroban host arithmetic correspondence and stateful flash-guard reentrancy proofs
for `EntrypointsAeneas`:
- Connects `aeneas_entrypoints_shim.I256.*` bit-for-bit to
  `SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`.
- Re-exports shared Aeneas `Result` & scalar lemmas from `SorobanLeanAeneas.ResultLemmas`.
- Models `SessionKey::FlashLoanOngoing` in `.temporary` Soroban storage via
  `SorobanLeanAeneas.HostBridge` and proves cross-callback flag setting,
  reentrant rejection even for authenticated callers, atomic rollback under
  `HostBridge.runAtomic`, and flag clearing/preservation on exit.
-/
import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.ResultLemmas
import EntrypointsAeneas.Funs

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open SorobanLean.SDK
open SorobanLeanAeneas
open entrypoints_aeneas

namespace EntrypointsAeneas.Proofs.HostBridge

/-! ## 1. Bit-for-Bit Host I256 Correspondence -/

theorem i256_from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    aeneas_entrypoints_shim.I256.from_i128 env i =
      ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  SorobanLeanAeneas.HostBridge.I256.from_i128_eq_sdk i

theorem i256_to_i128_eq_bridge (v : Int) :
    aeneas_entrypoints_shim.I256.to_i128 v =
      SorobanLeanAeneas.HostBridge.I256.to_i128 v := rfl

theorem i256_add_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.add lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.add_eq_host lhs rhs

theorem i256_sub_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.sub lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.sub_eq_host lhs rhs

theorem i256_mul_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.mul lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.mul_eq_host lhs rhs

theorem i256_div_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.div lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_div lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.div_eq_host lhs rhs

theorem i256_rem_euclid_eq_host (lhs rhs : Math.Word) :
    aeneas_entrypoints_shim.I256.rem_euclid lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.rem_eq_host lhs rhs

/-! ## 2. Re-exported Monadic & Scalar Extraction Helpers (`SorobanLeanAeneas.ResultLemmas`) -/

export SorobanLeanAeneas.ResultLemmas (
  bind_eq_ok spec_imp_eq_ok massert_eq_ok massert_eq_fail unwrap_or_else_eq_ok
  i128_bounds u32_bounds u32_mul_ok
  i128_add_eq_ok i128_sub_eq_ok i128_mul_eq_ok i128_div_eq_ok_of_nonneg_pos i128_max_val
  u32_hcast_i128_val i128_sub_ok i128_div_ok
  i128_checked_add_some i128_checked_sub_some i128_checked_mul_some
  unwrap_or_else_checked_add_eq_ok unwrap_or_else_checked_sub_eq_ok unwrap_or_else_checked_mul_eq_ok
  i128_from_u32_eq_ok i128_from_u32_ok i128_from_u32_spec
)

theorem renew_instance_ok (env : aeneas_entrypoints_shim.Env) :
    common.ttl.renew_instance env = ok () := by
  unfold common.ttl.renew_instance
  simp only [aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.instance,
    aeneas_entrypoints_shim.Instance.extend_ttl, bind_ok]
  have h1 : common.constants.shared.TTL_THRESHOLD_INSTANCE = ok 518400#u32 := by
    unfold common.constants.shared.TTL_THRESHOLD_INSTANCE
      common.constants.shared.TTL_THRESHOLD_SAFETY_DAYS common.constants.shared.ONE_DAY_LEDGERS
    exact u32_mul_ok _ _ _ (by decide)
  have h2 : common.constants.shared.TTL_BUMP_INSTANCE = ok 3110400#u32 := by
    unfold common.constants.shared.TTL_BUMP_INSTANCE common.constants.shared.TTL_BUMP_INSTANCE_DAYS
      common.constants.shared.ONE_DAY_LEDGERS
    exact u32_mul_ok _ _ _ (by decide)
  rw [h1, bind_ok, h2, bind_ok]

/-! ## 3. Stateful Host Atomic Rollback Composition -/

/-- Unauthorized invocation of any `EntrypointsAeneas` entrypoint composed with
`SorobanLeanAeneas.HostBridge.requireAuth` rolls back the ledger state cleanly. -/
theorem host_unauthorized_entrypoint_rolls_back {α β : Type _}
    (caller : SourceAccountAuth.Account) (env : EnvState) (arg : α)
    (body : α → EnvState → Result (β × EnvState))
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ [])
    (wrong : caller ≠ env.state.auth.source) :
    SorobanLeanAeneas.HostBridge.runAtomic
      (fun e a => do
        let e1 ← SorobanLeanAeneas.HostBridge.requireAuth e (.account caller)
        body a e1)
      env arg = (.fail .panic, env) :=
  SorobanLeanAeneas.HostBridge.runAtomic_unauthorized_rolls_back
    caller env arg body noSigned nonempty wrong

/-! ## 4. Stateful Soroban Host Flash-Guard Reentrancy Model & Proofs

Models `contracts/controller/src/storage/account.rs` (`SessionKey::FlashLoanOngoing`,
`is_flash_loan_ongoing`, `set_flash_loan_ongoing`, `with_flash_guard`) and
`contracts/controller/src/risk/validation.rs` (`require_not_flash_loaning`,
`require_authorized_caller`) over real Soroban `.temporary` storage via
`SorobanLeanAeneas.HostBridge`. -/

/-- Soroban `RuntimeVal` storage key matching `SessionKey::FlashLoanOngoing`
in `contracts/controller/src/storage/account.rs`. -/
def flashLoanOngoingKey : RuntimeVal :=
  .symbol "FlashLoanOngoing".toUTF8

/-- Typed Soroban storage codec for `SessionKey::FlashLoanOngoing : bool`
stored in `.temporary` contract storage. -/
def flashLoanOngoingCodec : Storage.Codec Unit RuntimeVal Bool RuntimeVal Unit where
  encodeKey _ := flashLoanOngoingKey
  encodeValue b := .bool b
  decodeValue
    | .bool b => .ok b
    | _ => .error ()

theorem flashLoanOngoingCodec_roundtrip (b : Bool) :
    flashLoanOngoingCodec.decodeValue (flashLoanOngoingCodec.encodeValue b) = .ok b := rfl

/-- The temporary ledger storage slot holding `SessionKey::FlashLoanOngoing`
for the current contract in `env`. -/
def flashLoanOngoingSlot (env : EnvState) :
    SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal :=
  env.ctx.storage.slot .temporary flashLoanOngoingKey

/-- `SessionKey::FlashLoanOngoing` (`.symbol _`) is disjoint from every Soroban
authorization nonce slot (`LedgerState.nonceSlot`, keyed by `.vector _`), so
`HostBridge.requireAuth` can never overwrite or clear the flash-loan flag. -/
theorem flashLoanOngoingSlot_ne_nonceSlot (env : EnvState) (key : AuthNonce.Key) :
    flashLoanOngoingSlot env ≠ LedgerState.nonceSlot key := by
  intro h
  have hk := congrArg SorobanLean.Host.Storage.Slot.key h
  simp [flashLoanOngoingSlot, SorobanLean.Host.Storage.Context.slot,
    flashLoanOngoingKey, LedgerState.nonceSlot, LedgerState.nonceKeyVal] at hk

/-- Stateful host model of `contracts/controller/src/storage/account.rs::is_flash_loan_ongoing`:
reads `.temporary` storage at `SessionKey::FlashLoanOngoing`, defaulting to `false`. -/
def isFlashLoanOngoingHost (env : EnvState) : Result Bool := do
  let v ← SorobanLeanAeneas.HostBridge.storageGet env .temporary flashLoanOngoingCodec ()
  ok (v.getD false)

/-- Stateful host model of `contracts/controller/src/storage/account.rs::set_flash_loan_ongoing`:
writes `true` to `.temporary` storage when `ongoing = true`, and removes the entry
when `ongoing = false`. -/
def setFlashLoanOngoingHost (env : EnvState) (ongoing : Bool) : Result EnvState :=
  if ongoing then
    SorobanLeanAeneas.HostBridge.storageSet env .temporary flashLoanOngoingCodec () true
  else
    SorobanLeanAeneas.HostBridge.storageRemove env .temporary flashLoanOngoingCodec ()

/-- Stateful host model of `contracts/controller/src/risk/validation.rs::require_not_flash_loaning`:
reads `isFlashLoanOngoingHost env` and fails with `.assertionFailure` if `true`. -/
def requireNotFlashLoaningHost (env : EnvState) : Result Unit := do
  let ongoing ← isFlashLoanOngoingHost env
  massert (¬ ongoing)

/-- Stateful host model of `contracts/controller/src/risk/validation.rs::require_authorized_caller`:
authenticates `caller` via `HostBridge.requireAuth` and then enforces
`requireNotFlashLoaningHost`. -/
def requireAuthorizedCallerHost (env : EnvState) (caller : StellarAsset.Address) :
    Result EnvState := do
  let e1 ← SorobanLeanAeneas.HostBridge.requireAuth env caller
  requireNotFlashLoaningHost e1
  ok e1

/-- Stateful host model of `contracts/controller/src/storage/account.rs::with_flash_guard`:
saves `prev ← isFlashLoanOngoingHost env`, sets `FlashLoanOngoing := true` in
`.temporary` storage, executes `body e1`, and clears `FlashLoanOngoing` on
normal exit iff `!prev` (preserving an already-active outer guard). On error
or panic, `SorobanLeanAeneas.HostBridge.runAtomic` rolls back the entire ledger
state. -/
def withFlashGuardHost {α : Type}
    (body : EnvState → Result (α × EnvState)) (env : EnvState) :
    Result (α × EnvState) := do
  let prev ← isFlashLoanOngoingHost env
  let e1 ← setFlashLoanOngoingHost env true
  let (out, e2) ← body e1
  if prev then
    ok (out, e2)
  else
    let e3 ← setFlashLoanOngoingHost e2 false
    ok (out, e3)

theorem setFlashLoanOngoingHost_preserves_ctx {env next : EnvState} {ongoing : Bool}
    (h : setFlashLoanOngoingHost env ongoing = ok next) :
    next.ctx = env.ctx := by
  cases ongoing with
  | true => exact SorobanLeanAeneas.HostBridge.storageSet_preserves_ctx h
  | false => exact SorobanLeanAeneas.HostBridge.storageRemove_preserves_ctx h

theorem setFlashLoanOngoingHost_preserves_other_slots {env next : EnvState} {ongoing : Bool}
    (h : setFlashLoanOngoingHost env ongoing = ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hne : slot ≠ flashLoanOngoingSlot env) :
    next.state.store slot = env.state.store slot := by
  cases ongoing with
  | true => exact SorobanLeanAeneas.HostBridge.storageSet_preserves_other_slots h slot hne
  | false => exact SorobanLeanAeneas.HostBridge.storageRemove_preserves_other_slots h slot hne

theorem isFlashLoanOngoingHost_after_set_true {env next : EnvState}
    (h : setFlashLoanOngoingHost env true = ok next) :
    isFlashLoanOngoingHost next = ok true := by
  have hGet := SorobanLeanAeneas.HostBridge.storageGet_after_set
    (by simpa [setFlashLoanOngoingHost] using h) (flashLoanOngoingCodec_roundtrip true)
  simp [isFlashLoanOngoingHost, hGet]

theorem isFlashLoanOngoingHost_after_set_false {env next : EnvState}
    (h : setFlashLoanOngoingHost env false = ok next) :
    isFlashLoanOngoingHost next = ok false := by
  have hGet := SorobanLeanAeneas.HostBridge.storageGet_after_remove
    (by simpa [setFlashLoanOngoingHost] using h)
  simp [isFlashLoanOngoingHost, hGet]

theorem isFlashLoanOngoingHost_eq_of_same_slot {e1 e2 : EnvState}
    (hCtx : e2.ctx.storage = e1.ctx.storage)
    (hSlot : e2.state.store (flashLoanOngoingSlot e1) = e1.state.store (flashLoanOngoingSlot e1)) :
    isFlashLoanOngoingHost e2 = isFlashLoanOngoingHost e1 := by
  simp [isFlashLoanOngoingHost,
    SorobanLeanAeneas.HostBridge.storageGet_congr_slot
      (durability := .temporary) (codec := flashLoanOngoingCodec) (key := ()) hCtx hSlot]

theorem requireAuth_preserves_isFlashLoanOngoingHost {env next : EnvState}
    {who : StellarAsset.Address}
    (h : SorobanLeanAeneas.HostBridge.requireAuth env who = ok next) :
    isFlashLoanOngoingHost next = isFlashLoanOngoingHost env :=
  isFlashLoanOngoingHost_eq_of_same_slot
    (congrArg LedgerState.Context.storage (SorobanLeanAeneas.HostBridge.requireAuth_preserves_ctx h))
    ((SorobanLeanAeneas.HostBridge.requireAuth_preserves_non_nonce_slots_and_events h).2
      (flashLoanOngoingSlot env) (flashLoanOngoingSlot_ne_nonceSlot env))

theorem requireNotFlashLoaningHost_iff (env : EnvState) :
    requireNotFlashLoaningHost env = ok () ↔ isFlashLoanOngoingHost env = ok false := by
  unfold requireNotFlashLoaningHost
  constructor
  · intro h
    obtain ⟨b, hb, hm⟩ := bind_eq_ok h
    have hnb := massert_eq_ok hm
    cases b <;> simp_all
  · intro h
    simp [h, massert]

theorem requireNotFlashLoaningHost_fails_when_ongoing {env : EnvState}
    (h : isFlashLoanOngoingHost env = ok true) :
    requireNotFlashLoaningHost env = fail .assertionFailure := by
  simp [requireNotFlashLoaningHost, h, massert]

theorem requireAuthorizedCallerHost_fails_of_auth_ok_when_ongoing
    {env eAuth : EnvState} {caller : StellarAsset.Address}
    (hOngoing : isFlashLoanOngoingHost env = ok true)
    (hAuth : SorobanLeanAeneas.HostBridge.requireAuth env caller = ok eAuth) :
    requireAuthorizedCallerHost env caller = fail .assertionFailure := by
  have hStill : isFlashLoanOngoingHost eAuth = ok true := by
    rw [requireAuth_preserves_isFlashLoanOngoingHost hAuth, hOngoing]
  simp [requireAuthorizedCallerHost, hAuth,
    requireNotFlashLoaningHost_fails_when_ongoing hStill]

/-- **Theorem 1 (`withFlashGuardHost_sets_flag_during_body`)**:
Right before `body` executes inside `withFlashGuardHost`, the temporary
`SessionKey::FlashLoanOngoing` storage flag is `true`
(`isFlashLoanOngoingHost e1 = ok true`). -/
theorem withFlashGuardHost_sets_flag_during_body {α : Type}
    (env e1 : EnvState) (prev : Bool)
    (body : EnvState → Result (α × EnvState))
    (hPrev : isFlashLoanOngoingHost env = ok prev)
    (hSet : setFlashLoanOngoingHost env true = ok e1) :
    isFlashLoanOngoingHost e1 = ok true ∧
    withFlashGuardHost body env =
      (do
        let (out, e2) ← body e1
        if prev then ok (out, e2)
        else
          let e3 ← setFlashLoanOngoingHost e2 false
          ok (out, e3)) := by
  refine ⟨isFlashLoanOngoingHost_after_set_true hSet, ?_⟩
  simp [withFlashGuardHost, hPrev, hSet]

/-- **Theorem 2 (`withFlashGuardHost_blocks_nested_requireNotFlashLoaning`)**:
If `body` invokes `requireNotFlashLoaningHost` at entry — or after any prefix
sub-step `prefixStep` that preserves `ctx.storage` and the temporary
`FlashLoanOngoing` slot — it fails with `.assertionFailure`, and
`HostBridge.runAtomic` rolls back the entire `EnvState` to `env`. -/
theorem withFlashGuardHost_blocks_nested_requireNotFlashLoaning {α β : Type}
    (env e1 eMid : EnvState) (prev : Bool) (b : β)
    (prefixStep : EnvState → Result (β × EnvState))
    (cont : β → EnvState → Result (α × EnvState))
    (hPrev : isFlashLoanOngoingHost env = ok prev)
    (hSet : setFlashLoanOngoingHost env true = ok e1)
    (hStep : prefixStep e1 = ok (b, eMid))
    (hCtx : eMid.ctx.storage = e1.ctx.storage)
    (hSlot : eMid.state.store (flashLoanOngoingSlot e1) =
      e1.state.store (flashLoanOngoingSlot e1)) :
    SorobanLeanAeneas.HostBridge.runAtomic
      (fun e (_ : Unit) =>
        withFlashGuardHost (fun eGuard => do
          let (x, eAfter) ← prefixStep eGuard
          requireNotFlashLoaningHost eAfter
          cont x eAfter) e)
      env () = (.fail .assertionFailure, env) := by
  apply SorobanLeanAeneas.HostBridge.runAtomic_fail_rolls_back
  have hFlagMid : isFlashLoanOngoingHost eMid = ok true := by
    rw [isFlashLoanOngoingHost_eq_of_same_slot hCtx hSlot,
      isFlashLoanOngoingHost_after_set_true hSet]
  simp [withFlashGuardHost, hPrev, hSet, hStep,
    requireNotFlashLoaningHost_fails_when_ongoing hFlagMid]

/-- **Theorem 3 (`withFlashGuardHost_blocks_nested_authorized_caller_rolls_back`)**:
Even for a **valid, authenticated caller** (`HostBridge.requireAuth eMid caller = ok eAuth`),
a nested `requireAuthorizedCallerHost` inside `withFlashGuardHost` fails with
`.assertionFailure` (because `requireAuth` preserves the temporary
`SessionKey::FlashLoanOngoing` slot) and rolls back the entire `EnvState` under
`HostBridge.runAtomic`. -/
theorem withFlashGuardHost_blocks_nested_authorized_caller_rolls_back {α β : Type}
    (env e1 eMid eAuth : EnvState) (prev : Bool) (b : β)
    (caller : StellarAsset.Address)
    (prefixStep : EnvState → Result (β × EnvState))
    (cont : β → EnvState → Result (α × EnvState))
    (hPrev : isFlashLoanOngoingHost env = ok prev)
    (hSet : setFlashLoanOngoingHost env true = ok e1)
    (hStep : prefixStep e1 = ok (b, eMid))
    (hCtx : eMid.ctx.storage = e1.ctx.storage)
    (hSlot : eMid.state.store (flashLoanOngoingSlot e1) =
      e1.state.store (flashLoanOngoingSlot e1))
    (hAuth : SorobanLeanAeneas.HostBridge.requireAuth eMid caller = ok eAuth) :
    SorobanLeanAeneas.HostBridge.runAtomic
      (fun e (_ : Unit) =>
        withFlashGuardHost (fun eGuard => do
          let (x, eAfter) ← prefixStep eGuard
          let eAuthed ← requireAuthorizedCallerHost eAfter caller
          cont x eAuthed) e)
      env () = (.fail .assertionFailure, env) := by
  apply SorobanLeanAeneas.HostBridge.runAtomic_fail_rolls_back
  have hFlagMid : isFlashLoanOngoingHost eMid = ok true := by
    rw [isFlashLoanOngoingHost_eq_of_same_slot hCtx hSlot,
      isFlashLoanOngoingHost_after_set_true hSet]
  simp [withFlashGuardHost, hPrev, hSet, hStep,
    requireAuthorizedCallerHost_fails_of_auth_ok_when_ongoing hFlagMid hAuth]

/-- **Theorem 4 (`withFlashGuardHost_clears_flag_on_success`)**:
On normal completion `withFlashGuardHost body env = ok (val, next)` of an outer
guard (`isFlashLoanOngoingHost env = ok false`), `isFlashLoanOngoingHost next = ok false`,
and every non-`FlashLoanOngoing` storage slot preserved by `body` is preserved
across the guard. -/
theorem withFlashGuardHost_clears_flag_on_success {α : Type}
    {env next : EnvState} {val : α}
    {body : EnvState → Result (α × EnvState)}
    (hInit : isFlashLoanOngoingHost env = ok false)
    (hOk : withFlashGuardHost body env = ok (val, next)) :
    isFlashLoanOngoingHost next = ok false ∧
    ∃ e1 e2,
      setFlashLoanOngoingHost env true = ok e1 ∧
      body e1 = ok (val, e2) ∧
      setFlashLoanOngoingHost e2 false = ok next ∧
      (∀ slot,
        slot ≠ flashLoanOngoingSlot env →
        slot ≠ flashLoanOngoingSlot e2 →
        e2.state.store slot = e1.state.store slot →
        next.state.store slot = env.state.store slot) := by
  unfold withFlashGuardHost at hOk
  simp only [hInit, bind_ok] at hOk
  obtain ⟨e1, hSet, hOk⟩ := bind_eq_ok hOk
  obtain ⟨⟨out, e2⟩, hBody, hOk⟩ := bind_eq_ok hOk
  simp only [Bool.false_eq_true, ↓reduceIte] at hOk
  obtain ⟨e3, hClear, hRet⟩ := bind_eq_ok hOk
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  refine ⟨isFlashLoanOngoingHost_after_set_false hClear, e1, e2, hSet, hBody, hClear, ?_⟩
  intro slot hneEnv hneE2 hBodyPres
  rw [setFlashLoanOngoingHost_preserves_other_slots hClear slot hneE2,
    hBodyPres,
    setFlashLoanOngoingHost_preserves_other_slots hSet slot hneEnv]

/-- Companion preservation theorem for nested `with_flash_guard` calls:
if an outer guard is already active (`isFlashLoanOngoingHost env = ok true`),
a nested `withFlashGuardHost` does not clear the flag on normal exit (matching
`if !prev` in `contracts/controller/src/storage/account.rs:310`). -/
theorem withFlashGuardHost_nested_preserves_outer_flag {α : Type}
    {env next : EnvState} {val : α}
    {body : EnvState → Result (α × EnvState)}
    (hInit : isFlashLoanOngoingHost env = ok true)
    (hOk : withFlashGuardHost body env = ok (val, next)) :
    ∃ e1,
      setFlashLoanOngoingHost env true = ok e1 ∧
      body e1 = ok (val, next) ∧
      (next.ctx.storage = e1.ctx.storage →
       next.state.store (flashLoanOngoingSlot e1) = e1.state.store (flashLoanOngoingSlot e1) →
       isFlashLoanOngoingHost next = ok true) := by
  unfold withFlashGuardHost at hOk
  simp only [hInit, bind_ok] at hOk
  obtain ⟨e1, hSet, hOk⟩ := bind_eq_ok hOk
  obtain ⟨⟨out, e2⟩, hBody, hOk⟩ := bind_eq_ok hOk
  simp at hOk
  obtain ⟨rfl, rfl⟩ := hOk
  refine ⟨e1, hSet, hBody, ?_⟩
  intro hCtx hSlot
  rw [isFlashLoanOngoingHost_eq_of_same_slot hCtx hSlot,
    isFlashLoanOngoingHost_after_set_true hSet]

/-! ### Concrete Non-Vacuity Witness -/

/-- Concrete Soroban `EnvState` with a valid authorized source account (`2#256`),
matching invocation grant, and `.readWrite` temporary-storage footprint. -/
def sampleFlashGuardEnv : EnvState :=
  let contractId : Auth.ContractId := 1#256
  let sourceAcc : SourceAccountAuth.Account := 2#256
  let inv : Auth.Invocation RuntimeVal :=
    { contract := contractId, function := "flash_loan", args := [] }
  let grant : Auth.Tree RuntimeVal := .node inv []
  let storageCtx : LedgerState.StorageContext := {
    currentContract := contractId
    footprint := fun _ => some .readWrite
    temporaryMinLiveUntil := 1
    persistentMinLiveUntil := 1
  }
  { ctx := {
      storage := storageCtx
      source := sourceAcc
      signedAuthorization := none
    }
    state := {
      store := fun _ => none
      auth := SourceAccountAuth.State.start sourceAcc inv [grant]
      contractTtl := fun _ => none
      events := #[]
      signedAuthorization := none
    } }

/-- **Theorem 5 (`withFlashGuardHost_concrete_nonvacuous`)**:
Concrete `EnvState` witness demonstrating BOTH:
(a) a benign callback succeeds under `withFlashGuardHost`, leaving
    `isFlashLoanOngoingHost next = ok false`; AND
(b) a reentrant callback invoking `requireAuthorizedCallerHost` on the same
    concrete `EnvState` — even for the **valid, authenticated source account**
    (`2#256`, for which `HostBridge.requireAuth` succeeds!) — fails with
    `.assertionFailure` and rolls back completely under `HostBridge.runAtomic`. -/
theorem withFlashGuardHost_concrete_nonvacuous :
    (∃ next,
      SorobanLeanAeneas.HostBridge.runAtomic
        (fun e (_ : Unit) => withFlashGuardHost (fun e1 => ok (42#i128, e1)) e)
        sampleFlashGuardEnv () = (.ok 42#i128, next) ∧
      isFlashLoanOngoingHost next = ok false) ∧
    (∃ e1 eAuth,
      setFlashLoanOngoingHost sampleFlashGuardEnv true = ok e1 ∧
      SorobanLeanAeneas.HostBridge.requireAuth e1 (.account 2#256) = ok eAuth ∧
      SorobanLeanAeneas.HostBridge.runAtomic
        (fun e (_ : Unit) =>
          withFlashGuardHost (fun eGuard => do
            let eAuthed ← requireAuthorizedCallerHost eGuard (.account 2#256)
            ok (99#i128, eAuthed)) e)
        sampleFlashGuardEnv () = (.fail .assertionFailure, sampleFlashGuardEnv)) := by
  have hInit : isFlashLoanOngoingHost sampleFlashGuardEnv = ok false := by
    simp [isFlashLoanOngoingHost, SorobanLeanAeneas.HostBridge.storageGet, Storage.get,
      Storage.has, SorobanLean.Host.Storage.has_contract_data_spec,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.valueAt, sampleFlashGuardEnv, Except.map]
  let e1 : EnvState := { sampleFlashGuardEnv with
    state := { sampleFlashGuardEnv.state with
      store := SorobanLean.Host.Storage.updateSlot sampleFlashGuardEnv.state.store
        (sampleFlashGuardEnv.ctx.storage.slot .temporary flashLoanOngoingKey)
        (some ⟨.bool true, sampleFlashGuardEnv.ctx.storage.ttlForNewEntry .temporary⟩) } }
  have hSet : setFlashLoanOngoingHost sampleFlashGuardEnv true = ok e1 := by
    simp only [setFlashLoanOngoingHost, ↓reduceIte, SorobanLeanAeneas.HostBridge.storageSet,
      SorobanLeanAeneas.HostBridge.liftStorageError_ok_iff]
    simp [e1, Storage.set, SorobanLean.Host.Storage.put_contract_data_spec,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      flashLoanOngoingCodec, sampleFlashGuardEnv, Except.map]
  let eClear : EnvState := { e1 with
    state := { e1.state with
      store := SorobanLean.Host.Storage.updateSlot e1.state.store
        (e1.ctx.storage.slot .temporary flashLoanOngoingKey) none } }
  have hClear : setFlashLoanOngoingHost e1 false = ok eClear := by
    simp only [setFlashLoanOngoingHost, Bool.false_eq_true, ↓reduceIte,
      SorobanLeanAeneas.HostBridge.storageRemove,
      SorobanLeanAeneas.HostBridge.liftStorageError_ok_iff]
    simp [eClear, e1, Storage.remove, SorobanLean.Host.Storage.del_contract_data_spec,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      flashLoanOngoingCodec, sampleFlashGuardEnv, Except.map]
  constructor
  · refine ⟨eClear, ?_, isFlashLoanOngoingHost_after_set_false hClear⟩
    apply SorobanLeanAeneas.HostBridge.runAtomic_ok
    simp [withFlashGuardHost, hInit, hSet, hClear]
  · have hAuth : ∃ eAuth, SorobanLeanAeneas.HostBridge.requireAuth e1 (.account 2#256) = ok eAuth := by
      simp [e1, SorobanLeanAeneas.HostBridge.requireAuth, StellarAsset.Address.toStrKey,
        LedgerState.authorizeAddress, SorobanLeanAeneas.HostBridge.liftHost, Except.map,
        Except.mapError, sampleFlashGuardEnv, SourceAccountAuth.State.start,
        SourceAccountAuth.State.ofGrants, SourceAccountAuth.State.pushFrame,
        SourceAccountAuth.authorize, SourceAccountAuth.allowNewRoot,
        SourceAccountAuth.blocksNewRoot, SourceAccountAuth.consumeFirst, Auth.consumeFirst,
        Auth.Tracker.push, Auth.Tracker.extendMatch, Auth.nearestMatched, Auth.select,
        Auth.Invocation.withArgs, Auth.Tree.invocation]
    obtain ⟨eAuth, hAuthEq⟩ := hAuth
    refine ⟨e1, eAuth, hSet, hAuthEq, ?_⟩
    simpa [bind_ok] using withFlashGuardHost_blocks_nested_authorized_caller_rolls_back
      sampleFlashGuardEnv e1 e1 eAuth false () (.account 2#256)
      (fun e => ok ((), e)) (fun _ e => ok (99#i128, e))
      hInit hSet rfl rfl rfl hAuthEq

end EntrypointsAeneas.Proofs.HostBridge
