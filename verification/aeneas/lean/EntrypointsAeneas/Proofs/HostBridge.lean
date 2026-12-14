/- Soroban host I256 correspondence, ResultLemmas re-exports, and stateful flash-guard reentrancy proofs. -/
import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.ResultLemmas
import SorobanLeanAeneas.Tactics
import EntrypointsAeneas.Funs

open Aeneas Aeneas.Std Result
open SorobanLean.Host SorobanLean.SDK SorobanLeanAeneas SorobanLeanAeneas.Tactics
open entrypoints_aeneas

/-- `token::Client::transfer` to a plain address is the host transfer to that address. -/
@[simp] theorem entrypoints_soroban_sdk_aeneas_shim.token.Client.transfer_address (tok : entrypoints_soroban_sdk_aeneas_shim.token.Client) (src dst : entrypoints_soroban_sdk_aeneas_shim.Address) (amount : Std.I128) :
    entrypoints_soroban_sdk_aeneas_shim.token.Client.transfer (core.convert.IntoFrom entrypoints_soroban_sdk_aeneas_shim.MuxedAddress.Insts.CoreConvertFromShared0Address) tok src dst amount =
      hostTokenTransfer tok src dst amount := by
  simp [entrypoints_soroban_sdk_aeneas_shim.token.Client.transfer, core.convert.IntoFrom, entrypoints_soroban_sdk_aeneas_shim.MuxedAddress.Insts.CoreConvertFromShared0Address,
    entrypoints_soroban_sdk_aeneas_shim.MuxedAddress.Insts.CoreConvertFromShared0Address.from]

namespace EntrypointsAeneas.Proofs.HostBridge

/-! ## 1. Bit-for-Bit Host I256 Correspondence -/

theorem i256_from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    entrypoints_soroban_sdk_aeneas_shim.I256.from_i128 env i =
      ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  SorobanLeanAeneas.HostBridge.I256.from_i128_eq_sdk i

theorem i256_to_i128_eq_bridge (v : Int) :
    entrypoints_soroban_sdk_aeneas_shim.I256.to_i128 v =
      SorobanLeanAeneas.HostBridge.I256.to_i128 v := rfl

theorem i256_add_eq_host (lhs rhs : Math.Word) :
    entrypoints_soroban_sdk_aeneas_shim.I256.add lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.add_eq_host lhs rhs

theorem i256_sub_eq_host (lhs rhs : Math.Word) :
    entrypoints_soroban_sdk_aeneas_shim.I256.sub lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.sub_eq_host lhs rhs

theorem i256_mul_eq_host (lhs rhs : Math.Word) :
    entrypoints_soroban_sdk_aeneas_shim.I256.mul lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.mul_eq_host lhs rhs

theorem i256_div_eq_host (lhs rhs : Math.Word) :
    entrypoints_soroban_sdk_aeneas_shim.I256.div lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_div lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.div_eq_host lhs rhs

theorem i256_rem_euclid_eq_host (lhs rhs : Math.Word) :
    entrypoints_soroban_sdk_aeneas_shim.I256.rem_euclid lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult
        ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.rem_eq_host lhs rhs

/-! ## 2. Re-exported Monadic & Scalar Helpers & Atomic Rollback -/

export SorobanLeanAeneas.ResultLemmas (
  bind_eq_ok spec_imp_eq_ok massert_eq_ok massert_eq_fail unwrap_or_else_eq_ok
  i128_bounds u32_bounds u32_mul_ok
  i128_add_eq_ok i128_sub_eq_ok i128_mul_eq_ok i128_div_eq_ok_of_nonneg_pos i128_max_val
  u32_hcast_i128_val i128_sub_ok i128_div_ok
  i128_checked_add_some i128_checked_sub_some i128_checked_mul_some
  unwrap_or_else_checked_add_eq_ok unwrap_or_else_checked_sub_eq_ok unwrap_or_else_checked_mul_eq_ok
  i128_from_u32_eq_ok i128_from_u32_ok i128_from_u32_spec
)

theorem renew_instance_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env) :
    common.ttl.renew_instance env = ok () := by
  unfold common.ttl.renew_instance common.constants.shared.TTL_THRESHOLD_INSTANCE
    common.constants.shared.TTL_BUMP_INSTANCE common.constants.shared.TTL_THRESHOLD_SAFETY_DAYS
    common.constants.shared.TTL_BUMP_INSTANCE_DAYS common.constants.shared.ONE_DAY_LEDGERS
  simp [entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.instance,
    entrypoints_soroban_sdk_aeneas_shim.storage.Instance.extend_ttl,
    u32_mul_ok 17280#u32 30#u32 518400#u32 (by decide),
    u32_mul_ok 17280#u32 180#u32 3110400#u32 (by decide)]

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
  SorobanLeanAeneas.HostBridge.runAtomic_unauthorized_rolls_back caller env arg body noSigned nonempty wrong

/-! ## 3. Stateful Soroban Host Flash-Guard Reentrancy Model & Proofs -/

def flashLoanOngoingKey : RuntimeVal := .symbol "FlashLoanOngoing".toUTF8

def flashLoanOngoingCodec : Storage.Codec Unit RuntimeVal Bool RuntimeVal Unit where
  encodeKey _ := flashLoanOngoingKey
  encodeValue b := .bool b
  decodeValue | .bool b => .ok b | _ => .error ()

theorem flashLoanOngoingCodec_roundtrip (b : Bool) :
    flashLoanOngoingCodec.decodeValue (flashLoanOngoingCodec.encodeValue b) = .ok b := rfl

def flashLoanOngoingSlot (env : EnvState) : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal :=
  env.ctx.storage.slot .temporary flashLoanOngoingKey

theorem flashLoanOngoingSlot_ne_nonceSlot (env : EnvState) (key : AuthNonce.Key) :
    flashLoanOngoingSlot env ≠ LedgerState.nonceSlot key := by
  soroban_frame [flashLoanOngoingSlot, flashLoanOngoingKey]

def isFlashLoanOngoingHost (env : EnvState) : Result Bool := do
  let v ← SorobanLeanAeneas.HostBridge.storageGet env .temporary flashLoanOngoingCodec ()
  ok (v.getD false)

def setFlashLoanOngoingHost (env : EnvState) (ongoing : Bool) : Result EnvState :=
  if ongoing then SorobanLeanAeneas.HostBridge.storageSet env .temporary flashLoanOngoingCodec () true
  else SorobanLeanAeneas.HostBridge.storageRemove env .temporary flashLoanOngoingCodec ()

def requireNotFlashLoaningHost (env : EnvState) : Result Unit := do
  let ongoing ← isFlashLoanOngoingHost env
  massert (¬ ongoing)

def requireAuthorizedCallerHost (env : EnvState) (caller : StellarAsset.Address) : Result EnvState := do
  let e1 ← SorobanLeanAeneas.HostBridge.requireAuth env caller
  requireNotFlashLoaningHost e1
  ok e1

def withFlashGuardHost {α : Type} (body : EnvState → Result (α × EnvState)) (env : EnvState) :
    Result (α × EnvState) := do
  let prev ← isFlashLoanOngoingHost env
  let e1 ← setFlashLoanOngoingHost env true
  let (out, e2) ← body e1
  if prev then ok (out, e2)
  else let e3 ← setFlashLoanOngoingHost e2 false; ok (out, e3)

theorem setFlashLoanOngoingHost_preserves_ctx {env next : EnvState} {ongoing : Bool}
    (h : setFlashLoanOngoingHost env ongoing = ok next) : next.ctx = env.ctx := by
  cases ongoing
  exacts [SorobanLeanAeneas.HostBridge.storageRemove_preserves_ctx h,
    SorobanLeanAeneas.HostBridge.storageSet_preserves_ctx h]

theorem setFlashLoanOngoingHost_preserves_other_slots {env next : EnvState} {ongoing : Bool}
    (h : setFlashLoanOngoingHost env ongoing = ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hne : slot ≠ flashLoanOngoingSlot env) : next.state.store slot = env.state.store slot := by
  cases ongoing
  exacts [SorobanLeanAeneas.HostBridge.storageRemove_preserves_other_slots h slot hne,
    SorobanLeanAeneas.HostBridge.storageSet_preserves_other_slots h slot hne]

theorem isFlashLoanOngoingHost_after_set_true {env next : EnvState}
    (h : setFlashLoanOngoingHost env true = ok next) : isFlashLoanOngoingHost next = ok true := by
  have hGet := SorobanLeanAeneas.HostBridge.storageGet_after_set
    (by simpa [setFlashLoanOngoingHost] using h) (flashLoanOngoingCodec_roundtrip true)
  simp [isFlashLoanOngoingHost, hGet]

theorem isFlashLoanOngoingHost_after_set_false {env next : EnvState}
    (h : setFlashLoanOngoingHost env false = ok next) : isFlashLoanOngoingHost next = ok false := by
  have hGet := SorobanLeanAeneas.HostBridge.storageGet_after_remove (by simpa [setFlashLoanOngoingHost] using h)
  simp [isFlashLoanOngoingHost, hGet]

theorem isFlashLoanOngoingHost_eq_of_same_slot {e1 e2 : EnvState}
    (hCtx : e2.ctx.storage = e1.ctx.storage)
    (hSlot : e2.state.store (flashLoanOngoingSlot e1) = e1.state.store (flashLoanOngoingSlot e1)) :
    isFlashLoanOngoingHost e2 = isFlashLoanOngoingHost e1 := by
  simp [isFlashLoanOngoingHost,
    SorobanLeanAeneas.HostBridge.storageGet_congr_slot (durability := .temporary)
      (codec := flashLoanOngoingCodec) (key := ()) hCtx hSlot]

theorem requireAuth_preserves_isFlashLoanOngoingHost {env next : EnvState} {who : StellarAsset.Address}
    (h : SorobanLeanAeneas.HostBridge.requireAuth env who = ok next) :
    isFlashLoanOngoingHost next = isFlashLoanOngoingHost env :=
  isFlashLoanOngoingHost_eq_of_same_slot
    (congrArg LedgerState.Context.storage (SorobanLeanAeneas.HostBridge.requireAuth_preserves_ctx h))
    ((SorobanLeanAeneas.HostBridge.requireAuth_preserves_non_nonce_slots_and_events h).2
      (flashLoanOngoingSlot env) (flashLoanOngoingSlot_ne_nonceSlot env))

theorem requireNotFlashLoaningHost_iff (env : EnvState) :
    requireNotFlashLoaningHost env = ok () ↔ isFlashLoanOngoingHost env = ok false := by
  unfold requireNotFlashLoaningHost
  refine ⟨fun h => ?_, fun h => by simp [h, massert]⟩
  aeneas_unwrap at h; simp_all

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
  simp [requireAuthorizedCallerHost, hAuth, requireNotFlashLoaningHost_fails_when_ongoing hStill]

theorem withFlashGuardHost_sets_flag_during_body {α : Type}
    (env e1 : EnvState) (prev : Bool) (body : EnvState → Result (α × EnvState))
    (hPrev : isFlashLoanOngoingHost env = ok prev)
    (hSet : setFlashLoanOngoingHost env true = ok e1) :
    isFlashLoanOngoingHost e1 = ok true ∧
    withFlashGuardHost body env =
      (do let (out, e2) ← body e1
          if prev then ok (out, e2)
          else
            let e3 ← setFlashLoanOngoingHost e2 false
            ok (out, e3)) :=
  ⟨isFlashLoanOngoingHost_after_set_true hSet, by simp [withFlashGuardHost, hPrev, hSet]⟩

theorem withFlashGuardHost_blocks_nested_requireNotFlashLoaning {α β : Type}
    (env e1 eMid : EnvState) (prev : Bool) (b : β)
    (prefixStep : EnvState → Result (β × EnvState))
    (cont : β → EnvState → Result (α × EnvState))
    (hPrev : isFlashLoanOngoingHost env = ok prev)
    (hSet : setFlashLoanOngoingHost env true = ok e1)
    (hStep : prefixStep e1 = ok (b, eMid))
    (hCtx : eMid.ctx.storage = e1.ctx.storage)
    (hSlot : eMid.state.store (flashLoanOngoingSlot e1) = e1.state.store (flashLoanOngoingSlot e1)) :
    SorobanLeanAeneas.HostBridge.runAtomic
      (fun e (_ : Unit) => withFlashGuardHost (fun eGuard => do
        let (x, eAfter) ← prefixStep eGuard
        requireNotFlashLoaningHost eAfter
        cont x eAfter) e)
      env () = (.fail .assertionFailure, env) := by
  have hFlagMid : isFlashLoanOngoingHost eMid = ok true := by
    rw [isFlashLoanOngoingHost_eq_of_same_slot hCtx hSlot, isFlashLoanOngoingHost_after_set_true hSet]
  soroban_rollback [withFlashGuardHost, hPrev, hSet, hStep,
    requireNotFlashLoaningHost_fails_when_ongoing hFlagMid]

theorem withFlashGuardHost_blocks_nested_authorized_caller_rolls_back {α β : Type}
    (env e1 eMid eAuth : EnvState) (prev : Bool) (b : β) (caller : StellarAsset.Address)
    (prefixStep : EnvState → Result (β × EnvState))
    (cont : β → EnvState → Result (α × EnvState))
    (hPrev : isFlashLoanOngoingHost env = ok prev)
    (hSet : setFlashLoanOngoingHost env true = ok e1)
    (hStep : prefixStep e1 = ok (b, eMid))
    (hCtx : eMid.ctx.storage = e1.ctx.storage)
    (hSlot : eMid.state.store (flashLoanOngoingSlot e1) = e1.state.store (flashLoanOngoingSlot e1))
    (hAuth : SorobanLeanAeneas.HostBridge.requireAuth eMid caller = ok eAuth) :
    SorobanLeanAeneas.HostBridge.runAtomic
      (fun e (_ : Unit) => withFlashGuardHost (fun eGuard => do
        let (x, eAfter) ← prefixStep eGuard
        let eAuthed ← requireAuthorizedCallerHost eAfter caller
        cont x eAuthed) e)
      env () = (.fail .assertionFailure, env) := by
  have hFlagMid : isFlashLoanOngoingHost eMid = ok true := by
    rw [isFlashLoanOngoingHost_eq_of_same_slot hCtx hSlot, isFlashLoanOngoingHost_after_set_true hSet]
  soroban_rollback [withFlashGuardHost, hPrev, hSet, hStep,
    requireAuthorizedCallerHost_fails_of_auth_ok_when_ongoing hFlagMid hAuth]

theorem withFlashGuardHost_clears_flag_on_success {α : Type}
    {env next : EnvState} {val : α} {body : EnvState → Result (α × EnvState)}
    (hInit : isFlashLoanOngoingHost env = ok false)
    (hOk : withFlashGuardHost body env = ok (val, next)) :
    isFlashLoanOngoingHost next = ok false ∧
    ∃ e1 e2,
      setFlashLoanOngoingHost env true = ok e1 ∧
      body e1 = ok (val, e2) ∧
      setFlashLoanOngoingHost e2 false = ok next ∧
      (∀ slot, slot ≠ flashLoanOngoingSlot env → slot ≠ flashLoanOngoingSlot e2 →
        e2.state.store slot = e1.state.store slot → next.state.store slot = env.state.store slot) := by
  unfold withFlashGuardHost at hOk
  simp only [hInit, bind_ok, Bool.false_eq_true, ↓reduceIte] at hOk
  obtain ⟨e1, hSet, hOk⟩ := bind_eq_ok hOk
  obtain ⟨⟨out, e2⟩, hBody, hOk⟩ := bind_eq_ok hOk
  obtain ⟨e3, hClear, hRet⟩ := bind_eq_ok hOk
  obtain ⟨rfl, rfl⟩ := Prod.mk.inj (unwrap_ok_inj hRet)
  refine ⟨isFlashLoanOngoingHost_after_set_false hClear, e1, e2, hSet, hBody, hClear, fun slot h1 h2 hb => ?_⟩
  rw [setFlashLoanOngoingHost_preserves_other_slots hClear slot h2, hb,
    setFlashLoanOngoingHost_preserves_other_slots hSet slot h1]

theorem withFlashGuardHost_nested_preserves_outer_flag {α : Type}
    {env next : EnvState} {val : α} {body : EnvState → Result (α × EnvState)}
    (hInit : isFlashLoanOngoingHost env = ok true)
    (hOk : withFlashGuardHost body env = ok (val, next)) :
    ∃ e1,
      setFlashLoanOngoingHost env true = ok e1 ∧
      body e1 = ok (val, next) ∧
      (next.ctx.storage = e1.ctx.storage →
       next.state.store (flashLoanOngoingSlot e1) = e1.state.store (flashLoanOngoingSlot e1) →
       isFlashLoanOngoingHost next = ok true) := by
  unfold withFlashGuardHost at hOk
  simp only [hInit, bind_ok, ↓reduceIte] at hOk
  obtain ⟨e1, hSet, hOk⟩ := bind_eq_ok hOk
  obtain ⟨⟨out, e2⟩, hBody, hRet⟩ := bind_eq_ok hOk
  obtain ⟨rfl, rfl⟩ := Prod.mk.inj (unwrap_ok_inj hRet)
  exact ⟨e1, hSet, hBody, fun hCtx hSlot => by
    rw [isFlashLoanOngoingHost_eq_of_same_slot hCtx hSlot, isFlashLoanOngoingHost_after_set_true hSet]⟩

/-! ### Concrete Non-Vacuity Witness -/

def sampleFlashGuardEnv : EnvState :=
  let inv : Auth.Invocation RuntimeVal := { contract := 1#256, function := "flash_loan", args := [] }
  { ctx := {
      storage := { currentContract := 1#256, footprint := fun _ => some .readWrite,
                   temporaryMinLiveUntil := 1, persistentMinLiveUntil := 1 }
      source := 2#256, signedAuthorization := none }
    state := {
      store := fun _ => none
      auth := SourceAccountAuth.State.start 2#256 inv [.node inv []]
      contractTtl := fun _ => none, events := #[], signedAuthorization := none } }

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
        (fun e (_ : Unit) => withFlashGuardHost (fun eGuard => do
          let eAuthed ← requireAuthorizedCallerHost eGuard (.account 2#256)
          ok (99#i128, eAuthed)) e)
        sampleFlashGuardEnv () = (.fail .assertionFailure, sampleFlashGuardEnv)) := by
  have hInit : isFlashLoanOngoingHost sampleFlashGuardEnv = ok false := by
    simp [isFlashLoanOngoingHost, SorobanLeanAeneas.HostBridge.storageGet, Storage.get, Storage.has,
      SorobanLean.Host.Storage.has_contract_data_spec, SorobanLean.Host.Storage.enforce,
      SorobanLean.Host.Storage.Access.permits, SorobanLean.Host.Storage.valueAt, sampleFlashGuardEnv, Except.map]
  let e1 : EnvState := { sampleFlashGuardEnv with state := { sampleFlashGuardEnv.state with
    store := SorobanLean.Host.Storage.updateSlot sampleFlashGuardEnv.state.store
      (sampleFlashGuardEnv.ctx.storage.slot .temporary flashLoanOngoingKey)
      (some ⟨.bool true, sampleFlashGuardEnv.ctx.storage.ttlForNewEntry .temporary⟩) } }
  have hSet : setFlashLoanOngoingHost sampleFlashGuardEnv true = ok e1 := by
    simp [setFlashLoanOngoingHost, SorobanLeanAeneas.HostBridge.storageSet,
      SorobanLeanAeneas.HostBridge.liftStorageError_ok_iff, e1, Storage.set,
      SorobanLean.Host.Storage.put_contract_data_spec, SorobanLean.Host.Storage.enforce,
      SorobanLean.Host.Storage.Access.permits, flashLoanOngoingCodec, sampleFlashGuardEnv, Except.map]
  let eClear : EnvState := { e1 with state := { e1.state with
    store := SorobanLean.Host.Storage.updateSlot e1.state.store
      (e1.ctx.storage.slot .temporary flashLoanOngoingKey) none } }
  have hClear : setFlashLoanOngoingHost e1 false = ok eClear := by
    simp [setFlashLoanOngoingHost, SorobanLeanAeneas.HostBridge.storageRemove,
      SorobanLeanAeneas.HostBridge.liftStorageError_ok_iff, eClear, e1, Storage.remove,
      SorobanLean.Host.Storage.del_contract_data_spec, SorobanLean.Host.Storage.enforce,
      SorobanLean.Host.Storage.Access.permits, flashLoanOngoingCodec, sampleFlashGuardEnv, Except.map]
  refine ⟨⟨eClear, SorobanLeanAeneas.HostBridge.runAtomic_ok (by simp [withFlashGuardHost, hInit, hSet, hClear]),
    isFlashLoanOngoingHost_after_set_false hClear⟩, ?_⟩
  obtain ⟨eAuth, hAuthEq⟩ : ∃ eAuth, SorobanLeanAeneas.HostBridge.requireAuth e1 (.account 2#256) = ok eAuth := by
    simp [e1, SorobanLeanAeneas.HostBridge.requireAuth, StellarAsset.Address.toStrKey,
      LedgerState.authorizeAddress, SorobanLeanAeneas.HostBridge.liftHost, Except.map, Except.mapError,
      sampleFlashGuardEnv, SourceAccountAuth.State.start, SourceAccountAuth.State.ofGrants,
      SourceAccountAuth.State.pushFrame, SourceAccountAuth.authorize, SourceAccountAuth.allowNewRoot,
      SourceAccountAuth.blocksNewRoot, SourceAccountAuth.consumeFirst, Auth.consumeFirst,
      Auth.Tracker.push, Auth.Tracker.extendMatch, Auth.nearestMatched, Auth.select,
      Auth.Invocation.withArgs, Auth.Tree.invocation]
  exact ⟨e1, eAuth, hSet, hAuthEq, by
    simpa [bind_ok] using withFlashGuardHost_blocks_nested_authorized_caller_rolls_back
      sampleFlashGuardEnv e1 e1 eAuth false () (.account 2#256)
      (fun e => ok ((), e)) (fun _ e => ok (99#i128, e)) hInit hSet rfl rfl rfl hAuthEq⟩

end EntrypointsAeneas.Proofs.HostBridge
