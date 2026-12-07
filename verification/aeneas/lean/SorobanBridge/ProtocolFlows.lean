import SorobanLeanAeneas.HostBridge
import FixedPoint
import Audit

/-! # Cross-Contract Protocol Flows, Mock Swap-Aggregator & Strategy Soundness

Formalizes and verifies the full financial call graph of the lending protocol
directly over `SorobanLeanAeneas.HostBridge` and `SorobanLean.Host.{LedgerState,
StellarAsset, SacContractBalance, Storage, Events}`, without importing the
colliding `PoolAeneas` and `ControllerAeneas` extractions together.

## Coverage
1. **Multi-Party SAC Token Balance Conservation & Host Isolation**:
   - Proves exact per-account balance deltas and N-party balance sum conservation
     for `HostBridge.sacTransfer` and cross-contract `sacTransferOn`
     (`HostBridge.invokeContract` + `StellarAsset.transfer`), plus cross-token
     and cross-contract persistent storage isolation.
2. **Controller ↔ Pool Multi-Contract Flows**:
   - `controllerSupplyFlow`, `controllerWithdrawFlow` (with HF/LTV post-check
     atomic rollback), `controllerBorrowFlow` (with HF/LTV post-check atomic
     rollback), `controllerRepayFlow` (with overpayment refund), and
     `controllerLiquidateFlow` (WAD USD health check, repayment + excess refund,
     constructively derived collateral seizure & bonus-based protocol fee from
     oracle prices / bounded `bonusBps` & `liqFeeBps` matching
     `contracts/controller/src/positions/liquidation/{math,curve}.rs`, plus
     optional bad-debt socialization gated on BOTH post-liquidation insolvency
     `remDebtUsdWad > remColUsdWad` AND WAD USD collateral ceiling
     `remColUsdWad ≤ BAD_DEBT_USD_THRESHOLD = 5 * 10^18`).
   - Cross-contract reentrancy (`Controller → Pool → Controller` and
     `Pool → Receiver → Pool`) blocked under `.prohibited` with complete child
     storage/TTL/classic rollback and `inSuccessfulCall = false` on failed-child
     events, plus `tryInvokeContract` contract-error recovery.
3. **Mock Swap-Aggregator & All Protocol Strategies**:
   - `MockSwapAggregator` matching `contracts/swap-aggregator/src/{lib,fees,math}.rs`:
     bounded fee `0 ≤ fee ≤ amount_in` (capped at `FEE_CAP = 1000` bps),
     slippage enforcement `amount_out ≥ min_out` with atomic rollback, and
     exact multi-party token balance conservation.
   - `multiplyFlow`, `repayWithCollateralFlow`, `swapCollateralFlow`,
     `swapDebtFlow`, pull-based `poolFlashLoanFlow` (with 1-stroop fee floor
     matching `Bps::flash_loan_fee_on`, post-callback `afterPayout` balance check
     rejecting direct pushes, `StellarAsset.allowance` check, and
     `StellarAsset.transferFrom` repayment pull matching
     `contracts/controller/src/strategies/flash_loan.rs` +
     `contracts/pool/src/ops/flash.rs`), fee-free leveraged `flashPositionFlow`
     (matching `contracts/controller/src/strategies/flash_position.rs`: fee-free
     debt mint & forward, collateral baseline snapshot, `execute_flash_position`
     callback, measured collateral deposit `≥ minCollateral`,
     `require_flash_position_still_open`, and `strategy_finalize` post-position
     WAD USD solvency check), and `defindexStrategyFlow` (`deposit`, `withdraw`,
     `harvest`, with `VaultAccount(vault)` keyed by the authenticated
     `StellarAsset.Address` and multi-vault isolation) — each with authorization
     rollback, slippage / HF / direct-push / low-allowance / insufficient-collateral
     rollback, multi-party SAC balance conservation, zero-stranded-token invariant,
     persistent storage isolation, and event integrity (`inSuccessfulCall = true`).
4. **Concrete Non-Vacuity Witnesses**:
   - Executable witnesses on concrete `EnvState` values proving
     `controllerSupplyFlow`, `multiplyFlow` (with `MockSwapAggregator` over two
     distinct SAC tokens), `defindexDepositFlow` / `defindexHarvestFlow`,
     pull-based `poolFlashLoanFlow` (exercising the 1-stroop fee floor and
     `approve → allowance → transferFrom`), and leveraged `flashPositionFlow`
     (fee-free debt mint + callback collateral delivery + post-position WAD USD
     health check) concretely succeed with conserved balances and valid events.
-/

namespace SorobanBridge.ProtocolFlows

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open SorobanLean.SDK
open SorobanLeanAeneas

/-! ## 1. Core Host Helpers & Multi-Party SAC Balance Conservation -/

section HostHelpers

/-- Extract both halves of a successful Aeneas `Result` monadic bind. -/
theorem result_bind_ok {α β : Type} {x : Result α} {f : α → Result β} {b : β}
    (h : (do let a ← x; f a) = ok b) : ∃ a, x = ok a ∧ f a = ok b := by
  cases x <;> simp_all

/-- Switch the active `currentContract` in a `LedgerState.Context`. -/
def withContractCtx (ctx : LedgerState.Context) (cid : Auth.ContractId) : LedgerState.Context :=
  { ctx with storage := { ctx.storage with currentContract := cid } }

/-- Switch the active `currentContract` in an `EnvState`. -/
def withContractEnv (env : EnvState) (cid : Auth.ContractId) : EnvState :=
  { env with ctx := withContractCtx env.ctx cid }

/-- Add a single-invocation contract auth grant (`authorize_transfer_as_current` in Rust). -/
def addInvokerTransferGrant (env : EnvState) (tokenId : Auth.ContractId)
    (sender dest : StellarAsset.Address) (amt : Int) : Result EnvState :=
  let tree : Auth.Tree RuntimeVal :=
    .node ⟨tokenId, "transfer", [sender.value, dest.value, StellarAsset.intValue amt]⟩ []
  match env.state.auth.addInvokerGrants [tree] with
  | .ok auth => ok { env with state := { env.state with auth } }
  | .error _ => fail .panic

/-- Explicit public decomposition of `StellarAsset.transfer` into its exact sequence of
public host steps (`authorize`, `extend`, `spend`, `receive`, `transferEvent`).
Proven equivalent to `StellarAsset.transfer` below via `StellarAsset.transfer_effect`. -/
def sacTransferStep (ctx : LedgerState.Context) (state : LedgerState.State)
    (sender dest : StellarAsset.Address) (amt : Int) : Except HostError LedgerState.State := do
  if amt < 0 then throw (.hostError 0 8)
  let checked ← StellarAsset.authorize state sender (some ctx)
  let live ← StellarAsset.extend ctx checked
  let spent ← StellarAsset.spend ctx live sender amt
  let received ← StellarAsset.receive ctx spent dest amt
  let events ← StellarAsset.transferEvent ctx received sender dest none amt
  return { received with events }

/-- `sacTransferStep` agrees exactly with `StellarAsset.transfer` on every successful call. -/
theorem sacTransferStep_eq_stellarAsset_transfer {ctx : LedgerState.Context}
    {st next : LedgerState.State} {sender dest : StellarAsset.Address} {amt : Int}
    (h : sacTransferStep ctx st sender dest amt = .ok next) :
    StellarAsset.transfer ctx st sender dest none amt = .ok next := by
  unfold sacTransferStep at h
  by_cases hNeg : amt < 0
  · simp [hNeg, throw, throwThe, MonadExceptOf.throw, Bind.bind, Except.bind] at h
  · simp only [hNeg, ↓reduceIte, Bind.bind, Except.bind] at h
    obtain ⟨checked, hAuth, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨live, hExt, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨spent, hSpend, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨received, hRec, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨events, hEv, hPure⟩ := SacContractBalance.successfulBind h
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
    subst next
    exact StellarAsset.transfer_effect ctx st checked live spent received sender dest none amt
      events (Int.not_lt.mp hNeg) hAuth hExt hSpend hRec hEv

/-- Explicit public decomposition of `StellarAsset.transferFrom` into its exact sequence of
public host steps (`authorize`, `extend`, `SacAllowance.spend`, `spend`, `receive`, `transferEvent`).
Proven equivalent to `StellarAsset.transferFrom` below via `StellarAsset.transfer_from_effect`. -/
def sacTransferFromStep (ctx : LedgerState.Context) (state : LedgerState.State)
    (spender owner dest : StellarAsset.Address) (amt : Int) : Except HostError LedgerState.State := do
  if amt < 0 then throw (.hostError 0 8)
  let checked ← StellarAsset.authorize state spender (some ctx)
  let live ← StellarAsset.extend ctx checked
  let allowStore ← SacAllowance.spend ctx.storage ctx.time live.store owner.value spender.value amt
  let delegated := { live with store := allowStore }
  let spent ← StellarAsset.spend ctx delegated owner amt
  let received ← StellarAsset.receive ctx spent dest amt
  let events ← StellarAsset.transferEvent ctx received owner dest none amt
  return { received with events }

/-- `sacTransferFromStep` agrees exactly with `StellarAsset.transferFrom` on every successful call. -/
theorem sacTransferFromStep_eq_stellarAsset_transferFrom {ctx : LedgerState.Context}
    {st next : LedgerState.State} {spender owner dest : StellarAsset.Address} {amt : Int}
    (h : sacTransferFromStep ctx st spender owner dest amt = .ok next) :
    StellarAsset.transferFrom ctx st spender owner dest amt = .ok next := by
  unfold sacTransferFromStep at h
  by_cases hNeg : amt < 0
  · simp [hNeg, throw, throwThe, MonadExceptOf.throw, Bind.bind, Except.bind] at h
  · simp only [hNeg, ↓reduceIte, Bind.bind, Except.bind] at h
    obtain ⟨checked, hAuth, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨live, hExt, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨allowStore, hAllow, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨spent, hSpend, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨received, hRec, h⟩ := SacContractBalance.successfulBind h
    obtain ⟨events, hEv, hPure⟩ := SacContractBalance.successfulBind h
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
    subst next
    exact StellarAsset.transfer_from_effect ctx st checked live spent received spender owner dest
      amt allowStore events (Int.not_lt.mp hNeg) hAuth hExt hAllow hSpend hRec hEv

/-- Cross-contract SAC transfer invoking `tokenId.transfer(sender, dest, amt)` through
`HostBridge.invokeContract` (`LedgerState.call .prohibited`) and `sacTransferStep`
(proven equal to `StellarAsset.transfer`). -/
def sacTransferOn (env : EnvState) (tokenId : Auth.ContractId)
    (sender dest : StellarAsset.Address) (amt : Int) : Result EnvState := do
  let tokenCtx := withContractCtx env.ctx tokenId
  let res ← HostBridge.invokeContract env tokenId "transfer"
    [sender.value, dest.value, StellarAsset.intValue amt]
    (LedgerState.liftExcept fun st =>
      (sacTransferStep tokenCtx st sender dest amt).map (.void, ·))
  ok res.2

/-- Run a typed persistent storage write on a specific contract ID, keeping `env.ctx`. -/
def storageSetOn {Key Value DecodeError : Type} (env : EnvState) (cid : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value) : Result EnvState := do
  let next ← HostBridge.storageSet (withContractEnv env cid) .persistent codec key value
  ok { env with state := next.state }

/-- Run a typed persistent storage removal on a specific contract ID, keeping `env.ctx`. -/
def storageRemoveOn {Key Value DecodeError : Type} (env : EnvState) (cid : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) : Result EnvState := do
  let next ← HostBridge.storageRemove (withContractEnv env cid) .persistent codec key
  ok { env with state := next.state }

/-- Emit a contract event attributed to `cid`, keeping `env.ctx`. -/
def emitEventOn (env : EnvState) (cid : Auth.ContractId)
    (topics : List RuntimeVal) (data : RuntimeVal) : Result EnvState := do
  let next ← HostBridge.emitEvent (withContractEnv env cid) topics data
  ok { env with state := next.state }

theorem requireAuth_source_wrong_account {env : EnvState} {who : SourceAccountAuth.Account}
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : who ≠ env.state.auth.source) :
    HostBridge.requireAuth env (.account who) = .fail .panic := by
  simp [HostBridge.requireAuth, StellarAsset.Address.toStrKey,
    LedgerState.authorizeAddress_source_wrong_account env.ctx env.state who .current
      noSigned nonempty wrong,
    HostBridge.liftHost, Except.map]

theorem requireAuth_preserves_ctx {env next : EnvState} {who : StellarAsset.Address}
    (h : HostBridge.requireAuth env who = ok next) : next.ctx = env.ctx := by
  unfold HostBridge.requireAuth HostBridge.liftHost at h
  cases hA : LedgerState.authorizeAddress env.ctx env.state who.toStrKey .current with
  | error => simp [hA, Except.map, Result.fail_eq_vis] at h
  | ok st => simp [hA, Except.map] at h; subst next; rfl

theorem storageSet_preserves_ctx {Key Value DecodeError : Type} {env next : EnvState}
    {d : SorobanLean.Host.Storage.Durability}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} {v : Value} (h : HostBridge.storageSet env d codec k v = ok next) :
    next.ctx = env.ctx := by
  unfold HostBridge.storageSet at h
  cases hs : Storage.set env.ctx.storage env.state.store d codec k v with
  | error => simp [hs, Result.fail_eq_vis] at h
  | ok st => simp [hs] at h; subst next; rfl

theorem storageSet_preserves_other_slots {Key Value DecodeError : Type}
    {env next : EnvState} {durability : SorobanLean.Host.Storage.Durability}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value}
    (hSet : HostBridge.storageSet env durability codec key value = ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNe : slot ≠ env.ctx.storage.slot durability (codec.encodeKey key)) :
    next.state.store slot = env.state.store slot := by
  unfold HostBridge.storageSet at hSet
  cases hs : Storage.set env.ctx.storage env.state.store durability codec key value with
  | error => simp [hs, Result.fail_eq_vis] at hSet
  | ok store =>
    simp [hs] at hSet
    subst next
    exact (SorobanLean.Host.Storage.put_contract_data_effect _ _ _ _ _ _ hs).2.2 slot hNe

theorem storageSetOn_preserves_ctx {Key Value DecodeError : Type} {env next : EnvState}
    {cid : Auth.ContractId} {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} {v : Value} (h : storageSetOn env cid codec k v = ok next) :
    next.ctx = env.ctx := by
  unfold storageSetOn at h
  obtain ⟨e1, _, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet
  subst next; rfl

theorem storageSetOn_preserves_other_slots {Key Value DecodeError : Type} {env next : EnvState}
    {cid : Auth.ContractId} {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} {v : Value} (h : storageSetOn env cid codec k v = ok next)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (hNe : slot ≠ ⟨cid, .persistent, codec.encodeKey k⟩) :
    next.state.store slot = env.state.store slot := by
  unfold storageSetOn at h
  obtain ⟨e1, hSet, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet
  subst next
  exact storageSet_preserves_other_slots hSet slot (by simpa [withContractEnv, withContractCtx, Storage.Context.slot] using hNe)

theorem storageRemoveOn_preserves_ctx {Key Value DecodeError : Type} {env next : EnvState}
    {cid : Auth.ContractId} {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} (h : storageRemoveOn env cid codec k = ok next) :
    next.ctx = env.ctx := by
  unfold storageRemoveOn at h
  obtain ⟨e1, _, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet
  subst next; rfl

/-- Boolean guard returning `ok ()` when `c = true` and `fail .panic` when `c = false`. -/
def requireCond (c : Bool) : Result Unit :=
  if c then ok () else fail .panic

theorem requireCond_eq_ok {c : Bool} (h : requireCond c = ok ()) : c = true := by
  cases c <;> simp [requireCond, Result.fail_eq_vis] at h ⊢

@[simp] theorem requireCond_true : requireCond true = ok () := rfl
@[simp] theorem requireCond_false : requireCond false = fail .panic := rfl

/-- Predicate stating a `Result` computation either succeeds (`ok a`) or traps (`fail .panic`),
never diverging or failing with another error. -/
def OkOrPanic {α : Type} (m : Result α) : Prop :=
  (∃ a, m = ok a) ∨ m = fail .panic

theorem okOrPanic_bind_fail_panic {α β : Type} {m : Result α} {f : α → Result β}
    (hm : OkOrPanic m) (hf : ∀ a, f a = fail .panic) :
    (do let a ← m; f a) = fail .panic := by
  rcases hm with ⟨a, rfl⟩ | rfl
  · simpa using hf a
  · simp

theorem okOrPanic_bind {α β : Type} {m : Result α} {f : α → Result β}
    (hm : OkOrPanic m) (hf : ∀ a, OkOrPanic (f a)) :
    OkOrPanic (do let a ← m; f a) := by
  rcases hm with ⟨a, rfl⟩ | rfl
  · simpa using hf a
  · right; simp

theorem okOrPanic_requireCond (c : Bool) : OkOrPanic (requireCond c) := by
  cases c
  · right; rfl
  · left; exact ⟨(), rfl⟩

theorem okOrPanic_liftHost {α : Type} (res : Except HostError α) :
    OkOrPanic (HostBridge.liftHost res) := by
  cases res with
  | ok a => left; exact ⟨a, rfl⟩
  | error _ => right; rfl

theorem okOrPanic_requireAuth (env : EnvState) (who : StellarAsset.Address) :
    OkOrPanic (HostBridge.requireAuth env who) :=
  okOrPanic_liftHost _

theorem okOrPanic_invokeContract (env : EnvState) (calleeId : Auth.ContractId)
    (func : String) (args : List RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal) :
    OkOrPanic (HostBridge.invokeContract env calleeId func args body) :=
  okOrPanic_liftHost _

theorem okOrPanic_sacTransferOn (env : EnvState) (tokenId : Auth.ContractId)
    (sender dest : StellarAsset.Address) (amt : Int) :
    OkOrPanic (sacTransferOn env tokenId sender dest amt) :=
  okOrPanic_bind (okOrPanic_invokeContract _ _ _ _ _) (fun _ => Or.inl ⟨_, rfl⟩)

theorem okOrPanic_addInvokerTransferGrant (env : EnvState) (tokenId : Auth.ContractId)
    (sender dest : StellarAsset.Address) (amt : Int) :
    OkOrPanic (addInvokerTransferGrant env tokenId sender dest amt) := by
  dsimp only [addInvokerTransferGrant]
  split
  · left; exact ⟨_, rfl⟩
  · right; rfl

theorem okOrPanic_storageSet {Key Value DecodeError : Type} (env : EnvState)
    (d : SorobanLean.Host.Storage.Durability)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (k : Key) (v : Value) : OkOrPanic (HostBridge.storageSet env d codec k v) := by
  unfold HostBridge.storageSet
  split
  · left; exact ⟨_, rfl⟩
  · right; rfl

theorem okOrPanic_storageSetOn {Key Value DecodeError : Type} (env : EnvState)
    (cid : Auth.ContractId) (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (k : Key) (v : Value) : OkOrPanic (storageSetOn env cid codec k v) :=
  okOrPanic_bind (okOrPanic_storageSet _ _ _ _ _) (fun _ => Or.inl ⟨_, rfl⟩)

theorem okOrPanic_storageRemove {Key Value DecodeError : Type} (env : EnvState)
    (d : SorobanLean.Host.Storage.Durability)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (k : Key) : OkOrPanic (HostBridge.storageRemove env d codec k) := by
  unfold HostBridge.storageRemove
  split
  · left; exact ⟨_, rfl⟩
  · right; rfl

theorem okOrPanic_storageRemoveOn {Key Value DecodeError : Type} (env : EnvState)
    (cid : Auth.ContractId) (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (k : Key) : OkOrPanic (storageRemoveOn env cid codec k) :=
  okOrPanic_bind (okOrPanic_storageRemove _ _ _ _) (fun _ => Or.inl ⟨_, rfl⟩)

theorem storageRemoveOn_preserves_other_slots {Key Value DecodeError : Type} {env next : EnvState}
    {cid : Auth.ContractId} {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} (h : storageRemoveOn env cid codec k = ok next)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (hNe : slot ≠ ⟨cid, .persistent, codec.encodeKey k⟩) :
    next.state.store slot = env.state.store slot := by
  unfold storageRemoveOn at h
  obtain ⟨e1, hRem, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet
  subst next
  unfold HostBridge.storageRemove at hRem
  split at hRem
  · rename_i store hr
    simp only [ok.injEq] at hRem
    subst e1
    exact (SorobanLean.Host.Storage.del_contract_data_effect _ _ _ _ _ hr).2 slot
      (by simpa [withContractEnv, withContractCtx, Storage.Context.slot] using hNe)
  · simp [Result.fail_eq_vis] at hRem

theorem storageRemoveOn_clears_slot {Key Value DecodeError : Type} {env next : EnvState}
    {cid : Auth.ContractId} {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} (h : storageRemoveOn env cid codec k = ok next) :
    next.state.store ⟨cid, .persistent, codec.encodeKey k⟩ = none := by
  unfold storageRemoveOn at h
  obtain ⟨e1, hRem, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet
  subst next
  unfold HostBridge.storageRemove at hRem
  split at hRem
  · rename_i store hr
    simp only [ok.injEq] at hRem
    subst e1
    exact (SorobanLean.Host.Storage.del_contract_data_effect _ _ _ _ _ hr).1
  · simp [Result.fail_eq_vis] at hRem

theorem emitEventOn_spec (env : EnvState) (cid : Auth.ContractId)
    (topics : List RuntimeVal) (data : RuntimeVal) :
    ∃ next, emitEventOn env cid topics data = ok next ∧
      next.ctx = env.ctx ∧
      next.state.store = env.state.store ∧
      next.state.events.toList = env.state.events.toList ++
        [⟨cid, topics, data, false, true⟩] := by
  refine ⟨{ env with state := { env.state with events := Events.publish env.state.events cid topics data } },
    ?_, rfl, rfl, Events.publish_spec _ _ _ _⟩
  simp [emitEventOn, HostBridge.emitEvent, withContractEnv, withContractCtx, LedgerState.Context.contractId]

theorem okOrPanic_emitEventOn (env : EnvState) (cid : Auth.ContractId)
    (topics : List RuntimeVal) (data : RuntimeVal) :
    OkOrPanic (emitEventOn env cid topics data) :=
  let ⟨next, hEq, _, _, _⟩ := emitEventOn_spec env cid topics data
  Or.inl ⟨next, hEq⟩

theorem addInvokerTransferGrant_ok {env next : EnvState} {tokenId : Auth.ContractId}
    {sender dest : StellarAsset.Address} {amt : Int}
    (h : addInvokerTransferGrant env tokenId sender dest amt = ok next) :
    next.ctx = env.ctx ∧ next.state.store = env.state.store ∧ next.state.events = env.state.events := by
  dsimp only [addInvokerTransferGrant] at h
  split at h
  · simp only [ok.injEq] at h; subst next; exact ⟨rfl, rfl, rfl⟩
  · simp [Result.fail_eq_vis] at h

theorem invokeContract_preserves_ctx {env next : EnvState} {calleeId : Auth.ContractId}
    {func : String} {args : List RuntimeVal}
    {body : ExceptT HostError (StateM LedgerState.State) RuntimeVal} {ret : RuntimeVal}
    (h : HostBridge.invokeContract env calleeId func args body = ok (ret, next)) :
    next.ctx = env.ctx := by
  unfold HostBridge.invokeContract HostBridge.liftHost at h
  dsimp only at h
  cases hc : LedgerState.call .prohibited calleeId func args body env.state with
  | mk res st =>
    rw [hc] at h
    cases res with
    | error => simp [Except.map, Result.fail_eq_vis] at h
    | ok v => simp [Except.map] at h; obtain ⟨_, rfl⟩ := h; rfl

theorem invokeContract_elim {env next : EnvState} {calleeId : Auth.ContractId}
    {func : String} {args : List RuntimeVal}
    {body : ExceptT HostError (StateM LedgerState.State) RuntimeVal} {ret : RuntimeVal}
    (h : HostBridge.invokeContract env calleeId func args body = ok (ret, next)) :
    ∃ childState,
      LedgerState.checkReentry .prohibited env.state.activeFrames calleeId = .ok () ∧
      body.run (LedgerState.pushAuthFrame ⟨calleeId, func, args⟩ env.state) = (.ok ret, childState) ∧
      next = { env with state := LedgerState.popAuthFrame childState } := by
  unfold HostBridge.invokeContract HostBridge.liftHost at h
  dsimp only at h
  unfold LedgerState.call at h
  cases hRe : LedgerState.checkReentry .prohibited env.state.activeFrames calleeId with
  | error => simp [hRe, Except.map, Result.fail_eq_vis] at h
  | ok u =>
    cases u
    simp only [hRe] at h
    cases hRun : body.run (LedgerState.pushAuthFrame ⟨calleeId, func, args⟩ env.state) with
    | mk res childState =>
      rw [hRun] at h
      cases res with
      | error => simp [Except.map, Result.fail_eq_vis] at h
      | ok v =>
        simp [Except.map] at h
        obtain ⟨rfl, rfl⟩ := h
        exact ⟨childState, rfl, rfl, rfl⟩

/-! ### Exact SAC Contract-Balance Accounting & Multi-Party Conservation -/

/-- Decoded SAC contract balance for `owner` on token `tokenId` directly from `LedgerState.Store`
(returns `0` when the persistent balance slot is absent). -/
def sacBalOf (tokenId : Auth.ContractId) (store : LedgerState.Store) (owner : Auth.ContractId) : Int :=
  match SorobanLean.Host.Storage.valueAt store ⟨tokenId, .persistent, SacContractBalance.key owner⟩ with
  | some raw =>
    match SacContractBalance.decode raw with
    | .ok v => v.amount
    | .error _ => 0
  | none => 0

/-- Total SAC token balance held across a list of contract parties on `tokenId`. -/
def sumBalances (tokenId : Auth.ContractId) (store : LedgerState.Store)
    (parties : List Auth.ContractId) : Int :=
  match parties with
  | [] => 0
  | p :: ps => sacBalOf tokenId store p + sumBalances tokenId store ps

private theorem sumBalances_congr {tokenId : Auth.ContractId} {s₁ s₂ : LedgerState.Store}
    {parties : List Auth.ContractId}
    (h : ∀ p ∈ parties, sacBalOf tokenId s₁ p = sacBalOf tokenId s₂ p) :
    sumBalances tokenId s₁ parties = sumBalances tokenId s₂ parties := by
  induction parties with
  | nil => rfl
  | cons p ps ih =>
    simp only [sumBalances]
    rw [h p (List.mem_cons_self), ih (fun q hq => h q (List.mem_cons_of_mem p hq))]

private theorem sumBalances_update_single {tokenId : Auth.ContractId} {s₁ s₂ : LedgerState.Store}
    {parties : List Auth.ContractId} {target : Auth.ContractId} {delta : Int}
    (hNodup : parties.Nodup) (hIn : target ∈ parties)
    (hAt : sacBalOf tokenId s₂ target = sacBalOf tokenId s₁ target + delta)
    (hOther : ∀ p ∈ parties, p ≠ target → sacBalOf tokenId s₂ p = sacBalOf tokenId s₁ p) :
    sumBalances tokenId s₂ parties = sumBalances tokenId s₁ parties + delta := by
  induction parties with
  | nil => cases hIn
  | cons p ps ih =>
    rw [List.nodup_cons] at hNodup
    simp only [sumBalances]
    by_cases hp : p = target
    · subst hp
      have hTail : sumBalances tokenId s₂ ps = sumBalances tokenId s₁ ps :=
        sumBalances_congr fun q hq =>
          hOther q (List.mem_cons_of_mem _ hq) (fun heq => hNodup.1 (heq ▸ hq))
      rw [hAt, hTail]; omega
    · have hInTail : target ∈ ps := by
        rcases List.mem_cons.mp hIn with rfl | ht
        · exact absurd rfl hp
        · exact ht
      have hHead : sacBalOf tokenId s₂ p = sacBalOf tokenId s₁ p :=
        hOther p List.mem_cons_self hp
      have hTail := ih hNodup.2 hInTail (fun q hq hne => hOther q (List.mem_cons_of_mem _ hq) hne)
      rw [hHead, hTail]; omega

private theorem sacBalOf_eq_of_slot_eq {tokenId : Auth.ContractId} {s₁ s₂ : LedgerState.Store}
    {owner : Auth.ContractId}
    (h : s₁ ⟨tokenId, .persistent, SacContractBalance.key owner⟩ =
         s₂ ⟨tokenId, .persistent, SacContractBalance.key owner⟩) :
    sacBalOf tokenId s₁ owner = sacBalOf tokenId s₂ owner := by
  simp [sacBalOf, SorobanLean.Host.Storage.valueAt, h]

private theorem sacContract_spend_bal_effect {ctx : LedgerState.StorageContext}
    {time : SorobanLean.Host.Storage.LedgerTime} {store next : LedgerState.Store}
    {owner : Auth.ContractId} {amt : Int} {authReq : SacContractBalance.IssuerFlag}
    (hNonneg : 0 ≤ amt)
    (hSpend : SacContractBalance.spend ctx time store owner amt authReq = .ok next) :
    sacBalOf ctx.currentContract next owner = sacBalOf ctx.currentContract store owner - amt ∧
    ∀ other, other ≠ owner →
      sacBalOf ctx.currentContract next other = sacBalOf ctx.currentContract store other := by
  refine ⟨?_, fun other hNe => sacBalOf_eq_of_slot_eq ?_⟩
  · unfold SacContractBalance.spend SacContractBalance.spendWithoutAuthorization at hSpend
    obtain ⟨_, _, hSpend⟩ := SacContractBalance.successfulBind hSpend
    obtain ⟨optVal, hRead, hSpend⟩ := SacContractBalance.successfulBind hSpend
    unfold SacContractBalance.read SacContractBalance.readRaw SacContractBalance.readLedgerSlot at hRead
    obtain ⟨rawOpt, hRaw, hDec⟩ := SacContractBalance.successfulBind hRead
    obtain ⟨_, _, hPure⟩ := SacContractBalance.successfulBind hRaw
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
    have hSlotEq : ctx.slot .persistent (SacContractBalance.key owner) =
        ⟨ctx.currentContract, .persistent, SacContractBalance.key owner⟩ := rfl
    cases rawOpt with
    | none =>
      simp [Option.mapM, Pure.pure, Except.pure] at hDec
      subst optVal
      by_cases hPos : amt > 0
      · simp [hPos, throw, throwThe, MonadExceptOf.throw] at hSpend
      · simp only [hPos, ↓reduceIte, Pure.pure, Except.pure, Except.ok.injEq] at hSpend
        subst next
        have hZero : amt = 0 := by omega
        rw [hZero]; omega
    | some raw =>
      simp only [Option.mapM, Functor.map, Except.map] at hDec
      cases hD : SacContractBalance.decode raw with
      | error => simp [hD] at hDec
      | ok val =>
        simp [hD] at hDec
        subst optVal
        have hBefore : sacBalOf ctx.currentContract store owner = val.amount := by
          simp [sacBalOf, ← hSlotEq, hPure, hD]
        by_cases hLt : val.amount < amt
        · simp [hLt, Bind.bind, Except.bind, throw, throwThe, MonadExceptOf.throw] at hSpend
        · by_cases hFits : SacContractBalance.Fits (val.amount - amt)
          · simp only [hLt, hFits, ↓reduceIte] at hSpend
            have hWR := (SacContractBalance.write_read_and_balance ctx time store next owner
              { val with amount := val.amount - amt } hFits hSpend).1
            unfold SacContractBalance.read SacContractBalance.readRaw SacContractBalance.readLedgerSlot at hWR
            obtain ⟨r2, hR2, hD2⟩ := SacContractBalance.successfulBind hWR
            obtain ⟨_, _, hP2⟩ := SacContractBalance.successfulBind hR2
            simp only [Pure.pure, Except.pure, Except.ok.injEq] at hP2
            cases r2 with
            | none => simp [Option.mapM, Pure.pure, Except.pure] at hD2
            | some raw2 =>
              simp only [Option.mapM, Functor.map, Except.map] at hD2
              cases hDec2 : SacContractBalance.decode raw2 with
              | error => simp [hDec2] at hD2
              | ok val2 =>
                simp [hDec2] at hD2
                subst val2
                rw [hBefore]
                simp [sacBalOf, ← hSlotEq, hP2, hDec2]
          · simp [hLt, hFits, throw, throwThe, MonadExceptOf.throw] at hSpend
  · apply SacContractBalance.spend_preserves_other_slot ctx time store next owner amt authReq hSpend
    intro hEq
    have hK : SacContractBalance.key other = SacContractBalance.key owner := by
      simpa [SorobanLean.Host.Storage.Context.slot] using hEq
    exact hNe (SacContractBalance.key_injective hK)

private theorem sacContract_receive_bal_effect {ctx : LedgerState.StorageContext}
    {time : SorobanLean.Host.Storage.LedgerTime} {store next : LedgerState.Store}
    {owner : Auth.ContractId} {amt : Int} {authReq clawReq : SacContractBalance.IssuerFlag}
    (hRec : SacContractBalance.receive ctx time store owner amt authReq clawReq = .ok next) :
    sacBalOf ctx.currentContract next owner = sacBalOf ctx.currentContract store owner + amt ∧
    ∀ other, other ≠ owner →
      sacBalOf ctx.currentContract next other = sacBalOf ctx.currentContract store other := by
  refine ⟨?_, fun other hNe => sacBalOf_eq_of_slot_eq ?_⟩
  · unfold SacContractBalance.receive at hRec
    obtain ⟨_, _, hRec⟩ := SacContractBalance.successfulBind hRec
    obtain ⟨optVal, hRead, hRec⟩ := SacContractBalance.successfulBind hRec
    unfold SacContractBalance.read SacContractBalance.readRaw SacContractBalance.readLedgerSlot at hRead
    obtain ⟨rawOpt, hRaw, hDec⟩ := SacContractBalance.successfulBind hRead
    obtain ⟨_, _, hPure⟩ := SacContractBalance.successfulBind hRaw
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
    have hSlotEq : ctx.slot .persistent (SacContractBalance.key owner) =
        ⟨ctx.currentContract, .persistent, SacContractBalance.key owner⟩ := rfl
    cases rawOpt with
    | none =>
      simp [Option.mapM, Pure.pure, Except.pure] at hDec
      subst optVal
      have hBefore : sacBalOf ctx.currentContract store owner = 0 := by
        simp [sacBalOf, ← hSlotEq, hPure]
      obtain ⟨val0, hFlag, hRec⟩ := SacContractBalance.successfulBind hRec
      obtain ⟨flag, _, rfl⟩ := SacContractBalance.map_eq_ok hFlag
      have hZeroAdd : (0 : Int) + amt = amt := Int.zero_add amt
      simp only [hZeroAdd] at hRec
      by_cases hFits : SacContractBalance.Fits amt
      · simp only [hFits, ↓reduceIte] at hRec
        have hWR := (SacContractBalance.write_read_and_balance ctx time store next owner
          { amount := amt, authorized := true, clawback := flag } hFits hRec).1
        unfold SacContractBalance.read SacContractBalance.readRaw SacContractBalance.readLedgerSlot at hWR
        obtain ⟨r2, hR2, hD2⟩ := SacContractBalance.successfulBind hWR
        obtain ⟨_, _, hP2⟩ := SacContractBalance.successfulBind hR2
        simp only [Pure.pure, Except.pure, Except.ok.injEq] at hP2
        cases r2 with
        | none => simp [Option.mapM, Pure.pure, Except.pure] at hD2
        | some raw2 =>
          simp only [Option.mapM, Functor.map, Except.map] at hD2
          cases hDec2 : SacContractBalance.decode raw2 with
          | error => simp [hDec2] at hD2
          | ok val2 =>
            simp [hDec2] at hD2
            subst val2
            rw [hBefore]
            simp [sacBalOf, ← hSlotEq, hP2, hDec2]
      · simp [hFits, throw, throwThe, MonadExceptOf.throw] at hRec
    | some raw =>
      simp only [Option.mapM, Functor.map, Except.map] at hDec
      cases hD : SacContractBalance.decode raw with
      | error => simp [hD] at hDec
      | ok val =>
        simp [hD] at hDec
        subst optVal
        have hBefore : sacBalOf ctx.currentContract store owner = val.amount := by
          simp [sacBalOf, ← hSlotEq, hPure, hD]
        simp only [Pure.pure, Except.pure, Bind.bind, Except.bind] at hRec
        by_cases hFits : SacContractBalance.Fits (val.amount + amt)
        · simp only [hFits, ↓reduceIte] at hRec
          have hWR := (SacContractBalance.write_read_and_balance ctx time store next owner
            { val with amount := val.amount + amt } hFits hRec).1
          unfold SacContractBalance.read SacContractBalance.readRaw SacContractBalance.readLedgerSlot at hWR
          obtain ⟨r2, hR2, hD2⟩ := SacContractBalance.successfulBind hWR
          obtain ⟨_, _, hP2⟩ := SacContractBalance.successfulBind hR2
          simp only [Pure.pure, Except.pure, Except.ok.injEq] at hP2
          cases r2 with
          | none => simp [Option.mapM, Pure.pure, Except.pure] at hD2
          | some raw2 =>
            simp only [Option.mapM, Functor.map, Except.map] at hD2
            cases hDec2 : SacContractBalance.decode raw2 with
            | error => simp [hDec2] at hD2
            | ok val2 =>
              simp [hDec2] at hD2
              subst val2
              rw [hBefore]
              simp [sacBalOf, ← hSlotEq, hP2, hDec2]
        · simp [hFits, throw, throwThe, MonadExceptOf.throw] at hRec
  · apply SacContractBalance.receive_preserves_other_slot ctx time store next owner amt authReq clawReq hRec
    intro hEq
    have hK : SacContractBalance.key other = SacContractBalance.key owner := by
      simpa [SorobanLean.Host.Storage.Context.slot] using hEq
    exact hNe (SacContractBalance.key_injective hK)

/-- Exact per-party balance effect of `sacTransferStep` between two contract addresses. -/
theorem sacTransferStep_contract_balance_effect
    {ctx : LedgerState.Context} {st next : LedgerState.State}
    {src dst : Auth.ContractId} {amt : Int}
    (hT : sacTransferStep ctx st (.contract src) (.contract dst) amt = .ok next) :
    0 ≤ amt ∧
    (src = dst → ∀ p, sacBalOf ctx.contractId next.store p = sacBalOf ctx.contractId st.store p) ∧
    (src ≠ dst →
      sacBalOf ctx.contractId next.store src = sacBalOf ctx.contractId st.store src - amt ∧
      sacBalOf ctx.contractId next.store dst = sacBalOf ctx.contractId st.store dst + amt ∧
      ∀ p, p ≠ src → p ≠ dst →
        sacBalOf ctx.contractId next.store p = sacBalOf ctx.contractId st.store p) := by
  unfold sacTransferStep at hT
  by_cases hNeg : amt < 0
  · simp [hNeg, throw, throwThe, MonadExceptOf.throw, Bind.bind, Except.bind] at hT
  · simp only [hNeg, ↓reduceIte, Bind.bind, Except.bind] at hT
    have hNonneg : 0 ≤ amt := Int.not_lt.mp hNeg
    obtain ⟨checked, hAuth, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨live, hExt, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨spent, hSpend, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨received, hRec, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨evs, _, hPure⟩ := SacContractBalance.successfulBind hT
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
    subst next
    have hAuthStore : ∀ p, sacBalOf ctx.contractId checked.store p = sacBalOf ctx.contractId st.store p := by
      intro p
      apply sacBalOf_eq_of_slot_eq
      apply StellarAsset.authorize_preserves_non_nonce_slots hAuth
      intro key hEq
      have hDur := congrArg SorobanLean.Host.Storage.Slot.durability hEq
      simp [LedgerState.nonceSlot_durability] at hDur
    have hExtStore : live.store = checked.store := by
      unfold StellarAsset.extend at hExt
      obtain ⟨_, _, hP⟩ := SacContractBalance.successfulBind hExt
      simp only [Pure.pure, Except.pure, Except.ok.injEq] at hP
      subst live; rfl
    obtain ⟨spentStore, hSpSt, hSpEq⟩ := SacContractBalance.map_eq_ok hSpend
    obtain ⟨recStore, hRcSt, hRcEq⟩ := SacContractBalance.map_eq_ok hRec
    have hSpStore : spent.store = spentStore := by rw [← hSpEq]
    have hRcStore : received.store = recStore := by rw [← hRcEq]
    rw [hSpStore] at hRcSt
    have hSpEff := sacContract_spend_bal_effect hNonneg hSpSt
    have hRcEff := sacContract_receive_bal_effect hRcSt
    dsimp only [LedgerState.Context.contractId] at hAuthStore ⊢
    refine ⟨hNonneg, fun hEq => ?_, fun hNe => ?_⟩
    · subst hEq
      intro p
      by_cases hp : p = src
      · subst p
        rw [hRcStore, hRcEff.1, hSpEff.1, hExtStore, hAuthStore src]; omega
      · rw [hRcStore, hRcEff.2 p hp, hSpEff.2 p hp, hExtStore, hAuthStore p]
    · refine ⟨?_, ?_, fun p hp1 hp2 => ?_⟩
      · rw [hRcStore, hRcEff.2 src hNe, hSpEff.1, hExtStore, hAuthStore src]
      · rw [hRcStore, hRcEff.1, hSpEff.2 dst (Ne.symm hNe), hExtStore, hAuthStore dst]
      · rw [hRcStore, hRcEff.2 p hp2, hSpEff.2 p hp1, hExtStore, hAuthStore p]

/-- Exact multi-party balance sum conservation for `sacTransferStep` over any
duplicate-free party list containing both `src` and `dst`. -/
theorem sacTransferStep_conserves_sum
    {ctx : LedgerState.Context} {st next : LedgerState.State}
    {src dst : Auth.ContractId} {amt : Int} {parties : List Auth.ContractId}
    (hNodup : parties.Nodup) (hSrc : src ∈ parties) (hDst : dst ∈ parties)
    (hT : sacTransferStep ctx st (.contract src) (.contract dst) amt = .ok next) :
    sumBalances ctx.contractId next.store parties = sumBalances ctx.contractId st.store parties := by
  obtain ⟨hNonneg, hSame, hDiff⟩ := sacTransferStep_contract_balance_effect hT
  by_cases hEq : src = dst
  · exact sumBalances_congr fun p _ => hSame hEq p
  · obtain ⟨hSrcBal, hDstBal, hOther⟩ := hDiff hEq
    let mid : LedgerState.Store := fun slot =>
      if slot = ⟨ctx.contractId, .persistent, SacContractBalance.key src⟩ then next.store slot
      else st.store slot
    have hMidSrc : sacBalOf ctx.contractId mid src = sacBalOf ctx.contractId st.store src + (-amt) := by
      have h1 : sacBalOf ctx.contractId mid src = sacBalOf ctx.contractId next.store src :=
        sacBalOf_eq_of_slot_eq (by simp [mid])
      rw [h1, hSrcBal]; omega
    have hMidOther : ∀ p ∈ parties, p ≠ src → sacBalOf ctx.contractId mid p = sacBalOf ctx.contractId st.store p := by
      intro p _ hne
      apply sacBalOf_eq_of_slot_eq
      have hSlotNe : (⟨ctx.contractId, .persistent, SacContractBalance.key p⟩ :
          SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨ctx.contractId, .persistent, SacContractBalance.key src⟩ := by
        intro heq; apply hne
        exact SacContractBalance.key_injective (by simpa using heq)
      simp [mid, hSlotNe]
    have hStep1 : sumBalances ctx.contractId mid parties = sumBalances ctx.contractId st.store parties + (-amt) :=
      sumBalances_update_single hNodup hSrc hMidSrc hMidOther
    have hNextDst : sacBalOf ctx.contractId next.store dst = sacBalOf ctx.contractId mid dst + amt := by
      rw [hMidOther dst hDst (Ne.symm hEq), hDstBal]
    have hNextOther : ∀ p ∈ parties, p ≠ dst → sacBalOf ctx.contractId next.store p = sacBalOf ctx.contractId mid p := by
      intro p hp hne
      by_cases hps : p = src
      · subst hps; exact (sacBalOf_eq_of_slot_eq (by simp [mid])).symm
      · rw [hMidOther p hp hps, hOther p hps hne]
    have hStep2 : sumBalances ctx.contractId next.store parties = sumBalances ctx.contractId mid parties + amt :=
      sumBalances_update_single hNodup hDst hNextDst hNextOther
    rw [hStep2, hStep1]; omega

private theorem sacAllowance_write_preserves_non_temp {ctx : LedgerState.StorageContext}
    {time : SorobanLean.Host.Storage.LedgerTime} {store next : LedgerState.Store}
    {owner spender : RuntimeVal} {amt : Int} {liveUntil : UInt32}
    (h : SacAllowance.write ctx time store owner spender amt liveUntil = .ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNT : slot.durability ≠ .temporary) :
    next slot = store slot := by
  have hValid : ¬(time.maxLiveUntil < liveUntil ∨ (0 < amt ∧ liveUntil < time.sequence)) := by
    intro hInv; rw [SacAllowance.write_bad_deadline _ _ _ _ _ _ _ hInv] at h; contradiction
  have hRead : ∃ existing, SacAllowance.readEntry ctx store owner spender = .ok existing := by
    unfold SacAllowance.write at h
    simp only [hValid, ↓reduceIte, Bind.bind, Except.bind] at h
    obtain ⟨existing, hR, _⟩ := SacContractBalance.successfulBind h
    exact ⟨existing, hR⟩
  obtain ⟨existing, hR⟩ := hRead
  by_cases hSkip : existing = none ∧ amt ≤ 0
  · unfold SacAllowance.write at h
    simp only [hValid, hR, hSkip.1, hSkip.2, and_self, ↓reduceIte, Bind.bind, Except.bind,
      Pure.pure, Except.pure, Except.ok.injEq] at h
    subst next; rfl
  · have hEff := SacAllowance.write_effect ctx time store next owner spender amt liveUntil existing hR hSkip h
    exact hEff.2.2.2 slot (fun hEq => hNT (hEq ▸ rfl))

private theorem sacAllowance_spend_preserves_non_temp {ctx : LedgerState.StorageContext}
    {time : SorobanLean.Host.Storage.LedgerTime} {store next : LedgerState.Store}
    {owner spender : RuntimeVal} {amt : Int}
    (h : SacAllowance.spend ctx time store owner spender amt = .ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNT : slot.durability ≠ .temporary) :
    next slot = store slot := by
  unfold SacAllowance.spend at h
  obtain ⟨existing, hR, h⟩ := SacContractBalance.successfulBind h
  by_cases hLt : SacAllowance.available time existing < amt
  · simp [hLt, Bind.bind, Except.bind, throw, throwThe, MonadExceptOf.throw] at h
  · by_cases hPos : 0 < amt
    · cases existing with
      | none => simp [hLt, hPos, throw, throwThe, MonadExceptOf.throw] at h
      | some v =>
        simp only [hLt, hPos, ↓reduceIte] at h
        by_cases hFits : SacContractBalance.Fits (SacAllowance.available time (some v) - amt)
        · simp only [hFits, ↓reduceIte] at h
          exact sacAllowance_write_preserves_non_temp h slot hNT
        · simp [hFits, throw, throwThe, MonadExceptOf.throw] at h
    · simp only [hLt, hPos, ↓reduceIte, Pure.pure, Except.pure,
        Except.ok.injEq] at h
      subst next; rfl

private theorem sacAllowance_read_after_write {ctx : LedgerState.StorageContext}
    {time : SorobanLean.Host.Storage.LedgerTime} {store written : LedgerState.Store}
    {owner spender : RuntimeVal} {amt allowed : Int} {liveUntil : UInt32}
    (hW : SacAllowance.write ctx time store owner spender amt liveUntil = .ok written)
    (hR : SacAllowance.read ctx time written owner spender = .ok allowed) :
    (allowed = 0 ∨ allowed = amt) ∧ SacContractBalance.Fits allowed := by
  have hValid : ¬(time.maxLiveUntil < liveUntil ∨ (0 < amt ∧ liveUntil < time.sequence)) := by
    intro hInv; rw [SacAllowance.write_bad_deadline _ _ _ _ _ _ _ hInv] at hW; contradiction
  have hRead0 : ∃ existing, SacAllowance.readEntry ctx store owner spender = .ok existing := by
    unfold SacAllowance.write at hW
    simp only [hValid, ↓reduceIte, Bind.bind, Except.bind] at hW
    obtain ⟨existing, hR0, _⟩ := SacContractBalance.successfulBind hW
    exact ⟨existing, hR0⟩
  obtain ⟨existing, hR0⟩ := hRead0
  by_cases hSkip : existing = none ∧ amt ≤ 0
  · have hEqStore : written = store := by
      unfold SacAllowance.write at hW
      simp only [hValid, hR0, hSkip.1, hSkip.2, and_self, ↓reduceIte, Bind.bind, Except.bind,
        Pure.pure, Except.pure, Except.ok.injEq] at hW
      exact hW.symm
    subst hEqStore
    have hReadNone : SacAllowance.readEntry ctx written owner spender = .ok none := hSkip.1 ▸ hR0
    have hZero := SacAllowance.read_missing ctx time written owner spender hReadNone
    rw [hZero] at hR; simp only [Except.ok.injEq] at hR; subst allowed
    exact ⟨Or.inl rfl, by decide⟩
  · have hEff := SacAllowance.write_effect ctx time store written owner spender amt liveUntil existing hR0 hSkip hW
    obtain ⟨hFits, hVal, _, _⟩ := hEff
    obtain ⟨opt, hEntry, hAvail⟩ := SacContractBalance.map_eq_ok hR
    have hOpt : opt = some ⟨amt, liveUntil⟩ := by
      unfold SacAllowance.readEntry SacContractBalance.readLedgerSlot at hEntry
      obtain ⟨rawOpt, hRaw, hDec⟩ := SacContractBalance.successfulBind hEntry
      obtain ⟨_, _, hPure⟩ := SacContractBalance.successfulBind hRaw
      simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
      rw [hVal] at hPure; cases hPure
      simp only [Option.mapM, Functor.map, Except.map, SacAllowance.decode_encode ⟨amt, liveUntil⟩ hFits,
        Except.ok.injEq] at hDec
      exact hDec.symm
    subst hOpt
    unfold SacAllowance.available at hAvail
    by_cases hExp : liveUntil < time.sequence
    · simp only [hExp, ↓reduceIte] at hAvail; subst allowed
      exact ⟨Or.inl rfl, by decide⟩
    · simp only [hExp, ↓reduceIte] at hAvail; subst allowed
      exact ⟨Or.inr rfl, hFits⟩

theorem sacTransferFromStep_contract_balance_effect
    {ctx : LedgerState.Context} {st next : LedgerState.State}
    {spender : StellarAsset.Address} {owner dst : Auth.ContractId} {amt : Int}
    (hT : sacTransferFromStep ctx st spender (.contract owner) (.contract dst) amt = .ok next) :
    0 ≤ amt ∧
    (owner = dst → ∀ p, sacBalOf ctx.contractId next.store p = sacBalOf ctx.contractId st.store p) ∧
    (owner ≠ dst →
      sacBalOf ctx.contractId next.store owner = sacBalOf ctx.contractId st.store owner - amt ∧
      sacBalOf ctx.contractId next.store dst = sacBalOf ctx.contractId st.store dst + amt ∧
      ∀ p, p ≠ owner → p ≠ dst →
        sacBalOf ctx.contractId next.store p = sacBalOf ctx.contractId st.store p) := by
  unfold sacTransferFromStep at hT
  by_cases hNeg : amt < 0
  · simp [hNeg, throw, throwThe, MonadExceptOf.throw, Bind.bind, Except.bind] at hT
  · simp only [hNeg, ↓reduceIte, Bind.bind, Except.bind] at hT
    have hNonneg : 0 ≤ amt := Int.not_lt.mp hNeg
    obtain ⟨checked, hAuth, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨live, hExt, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨allowStore, hAllow, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨spent, hSpend, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨received, hRec, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨_, _, hPure⟩ := SacContractBalance.successfulBind hT
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
    subst next
    have hAuthStore : ∀ p, sacBalOf ctx.contractId checked.store p = sacBalOf ctx.contractId st.store p := by
      intro p
      apply sacBalOf_eq_of_slot_eq
      apply StellarAsset.authorize_preserves_non_nonce_slots hAuth
      intro key hEq
      have hDur := congrArg SorobanLean.Host.Storage.Slot.durability hEq
      simp [LedgerState.nonceSlot_durability] at hDur
    have hExtStore : live.store = checked.store := by
      unfold StellarAsset.extend at hExt
      obtain ⟨_, _, hP⟩ := SacContractBalance.successfulBind hExt
      simp only [Pure.pure, Except.pure, Except.ok.injEq] at hP
      subst live; rfl
    have hAllowBal : ∀ p, sacBalOf ctx.contractId allowStore p = sacBalOf ctx.contractId live.store p := by
      intro p
      apply sacBalOf_eq_of_slot_eq
      exact sacAllowance_spend_preserves_non_temp hAllow _ (by simp)
    obtain ⟨spentStore, hSpSt, hSpEq⟩ := SacContractBalance.map_eq_ok hSpend
    obtain ⟨recStore, hRcSt, hRcEq⟩ := SacContractBalance.map_eq_ok hRec
    have hSpStore : spent.store = spentStore := by rw [← hSpEq]
    have hRcStore : received.store = recStore := by rw [← hRcEq]
    rw [hSpStore] at hRcSt
    have hSpEff := sacContract_spend_bal_effect hNonneg hSpSt
    have hRcEff := sacContract_receive_bal_effect hRcSt
    dsimp only [LedgerState.Context.contractId] at hAuthStore hAllowBal ⊢
    refine ⟨hNonneg, fun hEq => ?_, fun hNe => ?_⟩
    · subst hEq
      intro p
      by_cases hp : p = owner
      · subst p
        rw [hRcStore, hRcEff.1, hSpEff.1, hAllowBal owner, hExtStore, hAuthStore owner]; omega
      · rw [hRcStore, hRcEff.2 p hp, hSpEff.2 p hp, hAllowBal p, hExtStore, hAuthStore p]
    · refine ⟨?_, ?_, fun p hp1 hp2 => ?_⟩
      · rw [hRcStore, hRcEff.2 owner hNe, hSpEff.1, hAllowBal owner, hExtStore, hAuthStore owner]
      · rw [hRcStore, hRcEff.1, hSpEff.2 dst (Ne.symm hNe), hAllowBal dst, hExtStore, hAuthStore dst]
      · rw [hRcStore, hRcEff.2 p hp2, hSpEff.2 p hp1, hAllowBal p, hExtStore, hAuthStore p]

theorem sacTransferFromStep_conserves_sum
    {ctx : LedgerState.Context} {st next : LedgerState.State}
    {spender : StellarAsset.Address} {owner dst : Auth.ContractId} {amt : Int}
    {parties : List Auth.ContractId}
    (hNodup : parties.Nodup) (hOwner : owner ∈ parties) (hDst : dst ∈ parties)
    (hT : sacTransferFromStep ctx st spender (.contract owner) (.contract dst) amt = .ok next) :
    sumBalances ctx.contractId next.store parties = sumBalances ctx.contractId st.store parties := by
  obtain ⟨hNonneg, hSame, hDiff⟩ := sacTransferFromStep_contract_balance_effect hT
  by_cases hEq : owner = dst
  · exact sumBalances_congr fun p _ => hSame hEq p
  · obtain ⟨hOwnBal, hDstBal, hOther⟩ := hDiff hEq
    let mid : LedgerState.Store := fun slot =>
      if slot = ⟨ctx.contractId, .persistent, SacContractBalance.key owner⟩ then next.store slot
      else st.store slot
    have hMidOwn : sacBalOf ctx.contractId mid owner = sacBalOf ctx.contractId st.store owner + (-amt) := by
      have h1 : sacBalOf ctx.contractId mid owner = sacBalOf ctx.contractId next.store owner :=
        sacBalOf_eq_of_slot_eq (by simp [mid])
      rw [h1, hOwnBal]; omega
    have hMidOther : ∀ p ∈ parties, p ≠ owner → sacBalOf ctx.contractId mid p = sacBalOf ctx.contractId st.store p := by
      intro p _ hne
      apply sacBalOf_eq_of_slot_eq
      have hSlotNe : (⟨ctx.contractId, .persistent, SacContractBalance.key p⟩ :
          SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨ctx.contractId, .persistent, SacContractBalance.key owner⟩ := by
        intro heq; apply hne
        exact SacContractBalance.key_injective (by simpa using heq)
      simp [mid, hSlotNe]
    have hStep1 : sumBalances ctx.contractId mid parties = sumBalances ctx.contractId st.store parties + (-amt) :=
      sumBalances_update_single hNodup hOwner hMidOwn hMidOther
    have hNextDst : sacBalOf ctx.contractId next.store dst = sacBalOf ctx.contractId mid dst + amt := by
      rw [hMidOther dst hDst (Ne.symm hEq), hDstBal]
    have hNextOther : ∀ p ∈ parties, p ≠ dst → sacBalOf ctx.contractId next.store p = sacBalOf ctx.contractId mid p := by
      intro p hp hne
      by_cases hpo : p = owner
      · subst hpo; exact (sacBalOf_eq_of_slot_eq (by simp [mid])).symm
      · rw [hMidOther p hp hpo, hOther p hpo hne]
    have hStep2 : sumBalances ctx.contractId next.store parties = sumBalances ctx.contractId mid parties + amt :=
      sumBalances_update_single hNodup hDst hNextDst hNextOther
    rw [hStep2, hStep1]; omega

theorem sacTransferFromStep_preserves_non_sac_slots
    {ctx : LedgerState.Context} {st next : LedgerState.State}
    {spender : StellarAsset.Address} {owner dst : Auth.ContractId} {amt : Int}
    (hT : sacTransferFromStep ctx st spender (.contract owner) (.contract dst) amt = .ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNonTemp : slot.durability ≠ .temporary)
    (hOutside : ∀ o, slot ≠ ⟨ctx.contractId, .persistent, SacContractBalance.key o⟩) :
    next.store slot = st.store slot := by
  unfold sacTransferFromStep at hT
  by_cases hNeg : amt < 0
  · simp [hNeg, throw, throwThe, MonadExceptOf.throw, Bind.bind, Except.bind] at hT
  · simp only [hNeg, ↓reduceIte, Bind.bind, Except.bind] at hT
    obtain ⟨checked, hAuth, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨live, hExt, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨allowStore, hAllow, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨spent, hSpend, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨received, hRec, hT⟩ := SacContractBalance.successfulBind hT
    obtain ⟨_, _, hPure⟩ := SacContractBalance.successfulBind hT
    simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
    subst next
    have hRecSlot : received.store slot = spent.store slot := by
      obtain ⟨s, hs, hEq⟩ := SacContractBalance.map_eq_ok hRec; cases hEq
      exact SacContractBalance.receive_preserves_other_slot _ _ _ _ _ _ _ _ hs slot (hOutside dst)
    have hSpSlot : spent.store slot = allowStore slot := by
      obtain ⟨s, hs, hEq⟩ := SacContractBalance.map_eq_ok hSpend; cases hEq
      exact SacContractBalance.spend_preserves_other_slot _ _ _ _ _ _ _ hs slot (hOutside owner)
    have hAllowSlot : allowStore slot = live.store slot :=
      sacAllowance_spend_preserves_non_temp hAllow slot hNonTemp
    have hExtSlot : live.store = checked.store := by
      unfold StellarAsset.extend at hExt
      obtain ⟨_, _, hP⟩ := SacContractBalance.successfulBind hExt
      simp only [Pure.pure, Except.pure, Except.ok.injEq] at hP
      subst live; rfl
    have hAuthSlot : checked.store slot = st.store slot :=
      StellarAsset.authorize_preserves_non_nonce_slots hAuth slot fun key hEq =>
        hNonTemp (hEq ▸ LedgerState.nonceSlot_durability key)
    exact hRecSlot.trans (hSpSlot.trans (hAllowSlot.trans (by rw [hExtSlot, hAuthSlot])))

/-- Direct `HostBridge.sacTransfer` agreement & multi-party balance conservation whenever
`sacTransferStep` succeeds. -/
theorem sacTransfer_of_step_conserves_sum
    {env : EnvState} {nextSt : LedgerState.State} {src dst : Auth.ContractId} {amt : Int}
    {parties : List Auth.ContractId}
    (hNodup : parties.Nodup) (hSrc : src ∈ parties) (hDst : dst ∈ parties)
    (hStep : sacTransferStep env.ctx env.state (.contract src) (.contract dst) amt = .ok nextSt) :
    HostBridge.sacTransfer env (.contract src) (.contract dst) amt = ok { env with state := nextSt } ∧
    sumBalances env.ctx.contractId nextSt.store parties =
      sumBalances env.ctx.contractId env.state.store parties := by
  refine ⟨?_, sacTransferStep_conserves_sum hNodup hSrc hDst hStep⟩
  simp [HostBridge.sacTransfer, HostBridge.liftHost,
    sacTransferStep_eq_stellarAsset_transfer hStep, Except.map]

/-- Unpack a successful `sacTransferOn` call into its underlying `sacTransferStep` AND
its proven-equivalent `StellarAsset.transfer` on `withContractCtx env.ctx tokenId`. -/
theorem sacTransferOn_elim {env next : EnvState} {tokenId : Auth.ContractId}
    {sender dest : StellarAsset.Address} {amt : Int}
    (h : sacTransferOn env tokenId sender dest amt = ok next) :
    next.ctx = env.ctx ∧
    ∃ childSt,
      sacTransferStep (withContractCtx env.ctx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "transfer", [sender.value, dest.value, StellarAsset.intValue amt]⟩ env.state)
        sender dest amt = .ok childSt ∧
      StellarAsset.transfer (withContractCtx env.ctx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "transfer", [sender.value, dest.value, StellarAsset.intValue amt]⟩ env.state)
        sender dest none amt = .ok childSt ∧
      next.state = LedgerState.popAuthFrame childSt ∧
      next.state.store = childSt.store ∧
      next.state.events = childSt.events := by
  unfold sacTransferOn at h
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet
  subst next
  obtain ⟨childSt, _, hRun, rfl⟩ := invokeContract_elim hInv
  dsimp only [ExceptT.run, LedgerState.liftExcept] at hRun
  cases hT : sacTransferStep (withContractCtx env.ctx tokenId)
      (LedgerState.pushAuthFrame ⟨tokenId, "transfer", [sender.value, dest.value, StellarAsset.intValue amt]⟩ env.state)
      sender dest amt with
  | error err =>
    simp only [hT, Except.map] at hRun
    cases (Prod.mk.inj hRun).1
  | ok st =>
    simp only [hT, Except.map] at hRun
    have hEq : st = childSt := (Prod.mk.inj hRun).2
    subst hEq
    exact ⟨rfl, st, rfl, sacTransferStep_eq_stellarAsset_transfer hT, rfl, rfl, rfl⟩

/-- Exact balance effect of `sacTransferOn` on `tokenId`. -/
theorem sacTransferOn_balance_effect {env next : EnvState} {tokenId src dst : Auth.ContractId}
    {amt : Int} (h : sacTransferOn env tokenId (.contract src) (.contract dst) amt = ok next) :
    0 ≤ amt ∧
    (src = dst → ∀ p, sacBalOf tokenId next.state.store p = sacBalOf tokenId env.state.store p) ∧
    (src ≠ dst →
      sacBalOf tokenId next.state.store src = sacBalOf tokenId env.state.store src - amt ∧
      sacBalOf tokenId next.state.store dst = sacBalOf tokenId env.state.store dst + amt ∧
      ∀ p, p ≠ src → p ≠ dst →
        sacBalOf tokenId next.state.store p = sacBalOf tokenId env.state.store p) := by
  obtain ⟨_, childSt, hStep, _, _, hSt, _⟩ := sacTransferOn_elim h
  have hEff := sacTransferStep_contract_balance_effect hStep
  simpa [withContractCtx, LedgerState.Context.contractId, LedgerState.pushAuthFrame, hSt] using hEff

/-- Multi-party balance conservation for `sacTransferOn` on `tokenId`. -/
theorem sacTransferOn_conserves_sum {env next : EnvState} {tokenId src dst : Auth.ContractId}
    {amt : Int} {parties : List Auth.ContractId}
    (hNodup : parties.Nodup) (hSrc : src ∈ parties) (hDst : dst ∈ parties)
    (h : sacTransferOn env tokenId (.contract src) (.contract dst) amt = ok next) :
    sumBalances tokenId next.state.store parties = sumBalances tokenId env.state.store parties := by
  obtain ⟨_, childSt, hStep, _, _, hSt, _⟩ := sacTransferOn_elim h
  have hSum := sacTransferStep_conserves_sum hNodup hSrc hDst hStep
  simpa [withContractCtx, LedgerState.Context.contractId, LedgerState.pushAuthFrame, hSt] using hSum

/-- `sacTransferOn` preserves every non-temporary storage slot belonging to any other contract
(`slot.contract ≠ tokenId`) or any non-SAC-balance key. -/
theorem sacTransferOn_preserves_non_sac_slots {env next : EnvState} {tokenId : Auth.ContractId}
    {sender dest : StellarAsset.Address} {amt : Int}
    (h : sacTransferOn env tokenId sender dest amt = ok next)
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNonTemp : slot.durability ≠ .temporary)
    (hOutside : ∀ owner, slot ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩) :
    next.state.store slot = env.state.store slot := by
  obtain ⟨_, childSt, _, hT, _, hSt, _⟩ := sacTransferOn_elim h
  rw [hSt]
  exact StellarAsset.transfer_preserves_persistent_other_slots hT slot hNonTemp
    (fun owner => by simpa [withContractCtx, SorobanLean.Host.Storage.Context.slot] using hOutside owner)

/-- `sacTransferOn` on `tokenId` leaves every balance on every distinct `otherToken ≠ tokenId`
completely unchanged. -/
theorem sacTransferOn_preserves_other_token {env next : EnvState}
    {tokenId otherToken : Auth.ContractId} {sender dest : StellarAsset.Address} {amt : Int}
    (hNe : otherToken ≠ tokenId)
    (h : sacTransferOn env tokenId sender dest amt = ok next) :
    ∀ owner, sacBalOf otherToken next.state.store owner = sacBalOf otherToken env.state.store owner := by
  intro owner
  apply sacBalOf_eq_of_slot_eq
  apply sacTransferOn_preserves_non_sac_slots h _ (by simp)
  intro o hEq
  exact hNe (congrArg SorobanLean.Host.Storage.Slot.contract hEq)

/-- `sacTransferOn` on `tokenId` leaves the multi-party balance sum on any `otherToken ≠ tokenId`
completely unchanged. -/
theorem sacTransferOn_preserves_other_token_sum {env next : EnvState}
    {tokenId otherToken : Auth.ContractId} {sender dest : StellarAsset.Address} {amt : Int}
    {parties : List Auth.ContractId}
    (hNe : otherToken ≠ tokenId)
    (h : sacTransferOn env tokenId sender dest amt = ok next) :
    sumBalances otherToken next.state.store parties = sumBalances otherToken env.state.store parties :=
  sumBalances_congr fun p _ => sacTransferOn_preserves_other_token hNe h p

/-- `requireAuth` preserves all SAC contract balances (nonces are `.temporary`, balances `.persistent`). -/
theorem requireAuth_preserves_sacBal {env next : EnvState} {who : StellarAsset.Address}
    (h : HostBridge.requireAuth env who = ok next) (tokenId owner : Auth.ContractId) :
    sacBalOf tokenId next.state.store owner = sacBalOf tokenId env.state.store owner := by
  apply sacBalOf_eq_of_slot_eq
  apply (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h).2
  intro key hEq
  have hDur := congrArg SorobanLean.Host.Storage.Slot.durability hEq
  simp [LedgerState.nonceSlot_durability] at hDur

/-- `storageSetOn` on contract `cid ≠ tokenId` preserves all SAC balances on `tokenId`. -/
theorem storageSetOn_preserves_sacBal {Key Value DecodeError : Type}
    {env next : EnvState} {cid tokenId : Auth.ContractId}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} {v : Value} (hNe : cid ≠ tokenId)
    (h : storageSetOn env cid codec k v = ok next) (owner : Auth.ContractId) :
    sacBalOf tokenId next.state.store owner = sacBalOf tokenId env.state.store owner := by
  apply sacBalOf_eq_of_slot_eq
  apply storageSetOn_preserves_other_slots h
  intro hEq
  exact hNe (congrArg SorobanLean.Host.Storage.Slot.contract hEq).symm

/-- `storageRemoveOn` on contract `cid ≠ tokenId` preserves all SAC balances on `tokenId`. -/
theorem storageRemoveOn_preserves_sacBal {Key Value DecodeError : Type}
    {env next : EnvState} {cid tokenId : Auth.ContractId}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {k : Key} (hNe : cid ≠ tokenId)
    (h : storageRemoveOn env cid codec k = ok next) (owner : Auth.ContractId) :
    sacBalOf tokenId next.state.store owner = sacBalOf tokenId env.state.store owner := by
  apply sacBalOf_eq_of_slot_eq
  apply storageRemoveOn_preserves_other_slots h
  intro hEq
  exact hNe (congrArg SorobanLean.Host.Storage.Slot.contract hEq).symm

end HostHelpers

/-! ## 2. Protocol Contracts, Storage Codecs & Reusable Cross-Contract Combinators -/

section ProtocolModel

/-- Basis-point denominator (`10_000`) matching `common::constants::BPS`. -/
def BPS : Int := 10000

/-- WAD fixed-point scale (`10^18`) matching `common::constants::WAD`. -/
def WAD : Int := 10^18

/-- Bad-debt socialization USD ceiling (`5 * 10^18` WAD USD = `5 WAD`) matching
`contracts/controller/src/constants.rs:BAD_DEBT_USD_THRESHOLD`. -/
def BAD_DEBT_USD_THRESHOLD : Int := 5 * WAD

/-- Convert a raw token amount (with `decimals` fractional digits) and WAD USD oracle price
`priceWad` into WAD USD valuation (`(amount * priceWad) / 10^decimals`). -/
def assetUsdWad (amount priceWad : Int) (decimals : Nat) : Int :=
  (amount * priceWad) / ((10 : Int) ^ decimals)

/-- Convert a WAD USD valuation back into raw token units (flooring toward zero for non-negative
inputs) given oracle price `priceWad > 0` and token decimals `decimals`:
`(usdWad * 10^decimals) / priceWad`. -/
def usdWadToAsset (usdWad priceWad : Int) (decimals : Nat) : Int :=
  (usdWad * ((10 : Int) ^ decimals)) / priceWad

/-- Ceiling integer division `(num + den - 1) / den` (for `num ≥ 0`, `den > 0`), matching
`Bps::apply_to_ray_ceil` in `contracts/controller/src/positions/liquidation/math.rs:552`. -/
def ceilDiv (num den : Int) : Int :=
  (num + den - 1) / den

/-- WAD USD health check: `assetUsdWad col colPriceWad colDec * thresholdBps ≥
assetUsdWad debt debtPriceWad debtDec * BPS`.
Used with `ltBps` for liquidation eligibility (`!isHealthyUsdWad`) and with `ltvBps` for
post-finalization solvency (`isHealthyUsdWad = true`). -/
def isHealthyUsdWad (col debt : Int) (thresholdBps : Nat)
    (colPriceWad debtPriceWad : Int) (colDec debtDec : Nat) : Bool :=
  decide (assetUsdWad debt debtPriceWad debtDec * BPS ≤
    assetUsdWad col colPriceWad colDec * (thresholdBps : Int))

/-- Bad-debt socialization predicate matching `is_socializable_bad_debt` in
`contracts/controller/src/positions/liquidation/curve.rs:42-44`:
admits socialization iff `totalDebtUsdWad > totalColUsdWad` (strict insolvency) AND
`totalColUsdWad ≤ BAD_DEBT_USD_THRESHOLD` (`5 WAD` USD). -/
def isSocializableBadDebt (totalDebtUsdWad totalColUsdWad : Int) : Bool :=
  decide (totalDebtUsdWad > totalColUsdWad ∧ totalColUsdWad ≤ BAD_DEBT_USD_THRESHOLD)

/-- Maximum combined static + referral fee in basis points (`10%`) matching
`contracts/swap-aggregator/src/constants.rs:FEE_CAP`. -/
def SWAP_FEE_CAP : Nat := 1000

/-- Rescaling factor from 27-decimal RAY supply index to 12-decimal DeFindex PPS
(`PPS_DECIMALS = 12` in `contracts/defindex-strategy/src/lib.rs`). -/
def PPS_SCALE : Int := 10^15

/-- Distinct contract identities participating in the protocol's financial flows. -/
structure ProtocolAddrs where
  userId : Auth.ContractId
  poolId : Auth.ContractId
  controllerId : Auth.ContractId
  swapAggregatorId : Auth.ContractId
  feeRecipientId : Auth.ContractId
  defindexId : Auth.ContractId
  deriving DecidableEq, Repr

/-- Core 5-party conservation set `{user, pool, controller, swap_aggregator, fee_recipient}`. -/
def ProtocolAddrs.fiveParties (a : ProtocolAddrs) : List Auth.ContractId :=
  [a.userId, a.poolId, a.controllerId, a.swapAggregatorId, a.feeRecipientId]

/-- Extended 6-party conservation set including the DeFindex strategy vault adapter. -/
def ProtocolAddrs.allParties (a : ProtocolAddrs) : List Auth.ContractId :=
  [a.userId, a.poolId, a.controllerId, a.swapAggregatorId, a.feeRecipientId, a.defindexId]

/-- Pairwise distinctness of all protocol participants. -/
def ProtocolAddrs.Distinct (a : ProtocolAddrs) : Prop :=
  a.allParties.Nodup

theorem ProtocolAddrs.fiveParties_nodup {a : ProtocolAddrs} (h : a.Distinct) :
    a.fiveParties.Nodup := by
  simp only [ProtocolAddrs.Distinct, ProtocolAddrs.allParties, ProtocolAddrs.fiveParties,
    List.nodup_cons, List.mem_cons, List.not_mem_nil, or_false, not_or] at h ⊢
  tauto

/-- Predicate stating a token SAC contract is distinct from all protocol logic contracts
(`poolId`, `controllerId`, `swapAggregatorId`, `defindexId`). -/
def TokenDisjointFromContracts (a : ProtocolAddrs) (tokenId : Auth.ContractId) : Prop :=
  tokenId ≠ a.poolId ∧ tokenId ≠ a.controllerId ∧
  tokenId ≠ a.swapAggregatorId ∧ tokenId ≠ a.defindexId

/-- Hub-asset market key `(hub_id, asset)`. -/
structure MarketKey where
  hubId : Nat
  assetId : Auth.ContractId
  deriving DecidableEq, Repr

/-- Pool market accounting state persisted under `poolId`. -/
structure PoolMarketState where
  cash : Int
  totalSupplied : Int
  totalBorrowed : Int
  revenue : Int
  supplyIndex : Int
  borrowIndex : Int
  flashloanFeeBps : Nat
  isFlashloanable : Bool
  deriving DecidableEq, Repr

/-- Controller account state persisted under `controllerId`, supporting both single-market
and dual-collateral / dual-debt strategy flows (`swapCollateral`, `swapDebt`, `multiply`). -/
structure AccountPositionState where
  owner : Auth.ContractId
  collateral : Int
  debt : Int
  collateralAlt : Int
  debtAlt : Int
  ltvBps : Nat
  ltBps : Nat
  colPrice : Int
  debtPrice : Int
  colAltPrice : Int
  debtAltPrice : Int
  deriving DecidableEq, Repr

/-- Total WAD collateral value across primary and secondary collateral legs. -/
def AccountPositionState.totalCollateralVal (a : AccountPositionState) : Int :=
  a.collateral * a.colPrice + a.collateralAlt * a.colAltPrice

/-- Total WAD debt value across primary and secondary debt legs. -/
def AccountPositionState.totalDebtVal (a : AccountPositionState) : Int :=
  a.debt * a.debtPrice + a.debtAlt * a.debtAltPrice

/-- Borrowing / withdrawal solvency check (`LTV` gate, matching `enforce_post_pool_solvency`). -/
def AccountPositionState.isHealthyLtv (a : AccountPositionState) : Bool :=
  decide (a.totalDebtVal * BPS ≤ a.totalCollateralVal * (a.ltvBps : Int))

/-- Liquidation eligibility check (`HF` / `LT` gate: unhealthy iff `!isHealthyHf`). -/
def AccountPositionState.isHealthyHf (a : AccountPositionState) : Bool :=
  decide (a.totalDebtVal * BPS ≤ a.totalCollateralVal * (a.ltBps : Int))

/-- Persistent storage codec for Pool market state under `poolId`. -/
def poolMarketCodec :
    Storage.Codec MarketKey RuntimeVal PoolMarketState RuntimeVal HostError where
  encodeKey k := .vector [.symbol "Market".toUTF8, .u32 (BitVec.ofNat 32 k.hubId), .contractAddress k.assetId]
  encodeValue m := .vector
    [ .int128 .signed (BitVec.ofInt 128 m.cash),
      .int128 .signed (BitVec.ofInt 128 m.totalSupplied),
      .int128 .signed (BitVec.ofInt 128 m.totalBorrowed),
      .int128 .signed (BitVec.ofInt 128 m.revenue),
      .int128 .signed (BitVec.ofInt 128 m.supplyIndex),
      .int128 .signed (BitVec.ofInt 128 m.borrowIndex),
      .u32 (BitVec.ofNat 32 m.flashloanFeeBps),
      .bool m.isFlashloanable ]
  decodeValue
    | .vector
        [ .int128 .signed c, .int128 .signed s, .int128 .signed b, .int128 .signed r,
          .int128 .signed si, .int128 .signed bi, .u32 fl, .bool en ] =>
      .ok ⟨c.toInt, s.toInt, b.toInt, r.toInt, si.toInt, bi.toInt, fl.toNat, en⟩
    | _ => .error HostError.unexpectedType

/-- Persistent storage codec for Controller account state under `controllerId`. -/
def controllerAccountCodec :
    Storage.Codec Nat RuntimeVal AccountPositionState RuntimeVal HostError where
  encodeKey aid := .vector [.symbol "CtrlAccount".toUTF8, .u64 (BitVec.ofNat 64 aid)]
  encodeValue a := .vector
    [ .contractAddress a.owner,
      .int128 .signed (BitVec.ofInt 128 a.collateral),
      .int128 .signed (BitVec.ofInt 128 a.debt),
      .int128 .signed (BitVec.ofInt 128 a.collateralAlt),
      .int128 .signed (BitVec.ofInt 128 a.debtAlt),
      .u32 (BitVec.ofNat 32 a.ltvBps),
      .u32 (BitVec.ofNat 32 a.ltBps),
      .int128 .signed (BitVec.ofInt 128 a.colPrice),
      .int128 .signed (BitVec.ofInt 128 a.debtPrice),
      .int128 .signed (BitVec.ofInt 128 a.colAltPrice),
      .int128 .signed (BitVec.ofInt 128 a.debtAltPrice) ]
  decodeValue
    | .vector
        [ .contractAddress ow, .int128 .signed col, .int128 .signed dbt,
          .int128 .signed col2, .int128 .signed dbt2, .u32 ltv, .u32 lt,
          .int128 .signed cp, .int128 .signed dp, .int128 .signed cp2, .int128 .signed dp2 ] =>
      .ok ⟨ow, col.toInt, dbt.toInt, col2.toInt, dbt2.toInt,
        ltv.toNat, lt.toNat, cp.toInt, dp.toInt, cp2.toInt, dp2.toInt⟩
    | _ => .error HostError.unexpectedType

/-- Persistent storage codec for SwapAggregator accrued fee bucket per token under `swapAggregatorId`. -/
def swapFeeCodec : Storage.Codec Auth.ContractId RuntimeVal Int RuntimeVal HostError where
  encodeKey tok := .vector [.symbol "AdminFee".toUTF8, .contractAddress tok]
  encodeValue amt := .int128 .signed (BitVec.ofInt 128 amt)
  decodeValue
    | .int128 .signed v => .ok v.toInt
    | _ => .error HostError.unexpectedType

/-- Persistent storage codec for DeFindex `VaultAccount(vault) ↦ accountId` under `defindexId`,
keyed by the authenticated `StellarAsset.Address` (`DataKey::VaultAccount(from)` in
`contracts/defindex-strategy/src/lib.rs:366`). -/
def vaultAccountCodec : Storage.Codec StellarAsset.Address RuntimeVal Nat RuntimeVal HostError where
  encodeKey vault := .vector [.symbol "VaultAccount".toUTF8, vault.value]
  encodeValue aid := .u64 (BitVec.ofNat 64 aid)
  decodeValue
    | .u64 v => .ok v.toNat
    | _ => .error HostError.unexpectedType

theorem vaultAccountCodec_encodeKey_injective {v₁ v₂ : StellarAsset.Address}
    (h : vaultAccountCodec.encodeKey v₁ = vaultAccountCodec.encodeKey v₂) : v₁ = v₂ := by
  cases v₁ <;> cases v₂ <;> simp [vaultAccountCodec, StellarAsset.Address.value] at h ⊢
  all_goals exact h

/-! ### Reusable Cross-Contract Call Combinators over `HostBridge.invokeContract` -/

/-- Execute a nested `sacTransferStep` inside a `LedgerState.State` monad (within an active
callee contract frame so the callee directly authorizes its own outgoing transfers). -/
def nestedSacTransfer (baseCtx : LedgerState.Context) (tokenId : Auth.ContractId)
    (sender dest : StellarAsset.Address) (amt : Int) :
    ExceptT HostError (StateM LedgerState.State) Unit := fun st =>
  let tokenCtx := withContractCtx baseCtx tokenId
  let args := [sender.value, dest.value, StellarAsset.intValue amt]
  let (res, nextSt) := LedgerState.call .prohibited tokenId "transfer" args
    (LedgerState.liftExcept fun s => (sacTransferStep tokenCtx s sender dest amt).map (.void, ·)) st
  match res with
  | .ok _ => (.ok (), nextSt)
  | .error e => (.error e, nextSt)

/-- Execute a persistent storage write inside a `LedgerState.State` monad under `calleeId`. -/
def nestedStorageSet {Key Value DecodeError : Type} (baseCtx : LedgerState.Context)
    (calleeId : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value) : ExceptT HostError (StateM LedgerState.State) Unit := fun st =>
  let calleeCtx := withContractCtx baseCtx calleeId
  match Storage.set calleeCtx.storage st.store .persistent codec key value with
  | .ok store => (.ok (), { st with store })
  | .error err => (.error (HostError.ofStorageError err), st)

/-- Emit an event inside a `LedgerState.State` monad attributed to `calleeId`. -/
def nestedEmitEvent (calleeId : Auth.ContractId) (topics : List RuntimeVal) (data : RuntimeVal) :
    ExceptT HostError (StateM LedgerState.State) Unit := fun st =>
  (.ok (), { st with events := Events.publish st.events calleeId topics data })

theorem nestedSacTransfer_elim {baseCtx : LedgerState.Context} {tokenId : Auth.ContractId}
    {sender dest : StellarAsset.Address} {amt : Int} {st nextSt : LedgerState.State}
    (h : (nestedSacTransfer baseCtx tokenId sender dest amt).run st = (.ok (), nextSt)) :
    ∃ childSt,
      sacTransferStep (withContractCtx baseCtx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "transfer", [sender.value, dest.value, StellarAsset.intValue amt]⟩ st)
        sender dest amt = .ok childSt ∧
      StellarAsset.transfer (withContractCtx baseCtx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "transfer", [sender.value, dest.value, StellarAsset.intValue amt]⟩ st)
        sender dest none amt = .ok childSt ∧
      nextSt = LedgerState.popAuthFrame childSt ∧
      nextSt.store = childSt.store ∧
      nextSt.events = childSt.events := by
  dsimp only [ExceptT.run, nestedSacTransfer, LedgerState.call] at h
  cases hRe : LedgerState.checkReentry .prohibited st.activeFrames tokenId with
  | error err =>
    simp only [hRe] at h
    cases (Prod.mk.inj h).1
  | ok u =>
    cases u
    simp only [hRe] at h
    dsimp only [ExceptT.run, LedgerState.liftExcept] at h
    cases hT : sacTransferStep (withContractCtx baseCtx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "transfer", [sender.value, dest.value, StellarAsset.intValue amt]⟩ st)
        sender dest amt with
    | error err =>
      simp only [hT, Except.map] at h
      cases (Prod.mk.inj h).1
    | ok childSt =>
      simp only [hT, Except.map] at h
      have hEq : LedgerState.popAuthFrame childSt = nextSt := (Prod.mk.inj h).2
      subst hEq
      exact ⟨childSt, rfl, sacTransferStep_eq_stellarAsset_transfer hT, rfl, rfl, rfl⟩

theorem nestedSacTransfer_balance_effect {baseCtx : LedgerState.Context}
    {tokenId src dst : Auth.ContractId} {amt : Int} {st nextSt : LedgerState.State}
    (h : (nestedSacTransfer baseCtx tokenId (.contract src) (.contract dst) amt).run st = (.ok (), nextSt)) :
    0 ≤ amt ∧
    (src = dst → ∀ p, sacBalOf tokenId nextSt.store p = sacBalOf tokenId st.store p) ∧
    (src ≠ dst →
      sacBalOf tokenId nextSt.store src = sacBalOf tokenId st.store src - amt ∧
      sacBalOf tokenId nextSt.store dst = sacBalOf tokenId st.store dst + amt ∧
      ∀ p, p ≠ src → p ≠ dst →
        sacBalOf tokenId nextSt.store p = sacBalOf tokenId st.store p) := by
  obtain ⟨childSt, hStep, _, _, hSt, _⟩ := nestedSacTransfer_elim h
  have hEff := sacTransferStep_contract_balance_effect hStep
  simpa [withContractCtx, LedgerState.Context.contractId, LedgerState.pushAuthFrame, hSt] using hEff

theorem nestedSacTransfer_conserves_sum {baseCtx : LedgerState.Context}
    {tokenId src dst : Auth.ContractId} {amt : Int} {st nextSt : LedgerState.State}
    {parties : List Auth.ContractId}
    (hNodup : parties.Nodup) (hSrc : src ∈ parties) (hDst : dst ∈ parties)
    (h : (nestedSacTransfer baseCtx tokenId (.contract src) (.contract dst) amt).run st = (.ok (), nextSt)) :
    sumBalances tokenId nextSt.store parties = sumBalances tokenId st.store parties := by
  obtain ⟨childSt, hStep, _, _, hSt, _⟩ := nestedSacTransfer_elim h
  have hSum := sacTransferStep_conserves_sum hNodup hSrc hDst hStep
  simpa [withContractCtx, LedgerState.Context.contractId, LedgerState.pushAuthFrame, hSt] using hSum

theorem nestedSacTransfer_preserves_non_sac_slots {baseCtx : LedgerState.Context}
    {tokenId : Auth.ContractId} {sender dest : StellarAsset.Address} {amt : Int}
    {st nextSt : LedgerState.State}
    (h : (nestedSacTransfer baseCtx tokenId sender dest amt).run st = (.ok (), nextSt))
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNonTemp : slot.durability ≠ .temporary)
    (hOutside : ∀ owner, slot ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩) :
    nextSt.store slot = st.store slot := by
  obtain ⟨childSt, _, hT, _, hSt, _⟩ := nestedSacTransfer_elim h
  rw [hSt]
  exact StellarAsset.transfer_preserves_persistent_other_slots hT slot hNonTemp
    (fun owner => by simpa [withContractCtx, SorobanLean.Host.Storage.Context.slot] using hOutside owner)

theorem nestedSacTransfer_preserves_other_token {baseCtx : LedgerState.Context}
    {tokenId otherToken : Auth.ContractId} {sender dest : StellarAsset.Address} {amt : Int}
    {st nextSt : LedgerState.State} (hNe : otherToken ≠ tokenId)
    (h : (nestedSacTransfer baseCtx tokenId sender dest amt).run st = (.ok (), nextSt)) :
    ∀ owner, sacBalOf otherToken nextSt.store owner = sacBalOf otherToken st.store owner := by
  intro owner
  apply sacBalOf_eq_of_slot_eq
  apply nestedSacTransfer_preserves_non_sac_slots h _ (by simp)
  intro o hEq
  exact hNe (congrArg SorobanLean.Host.Storage.Slot.contract hEq)

/-- Execute a nested `StellarAsset.approve` inside a `LedgerState.State` monad. -/
def nestedSacApprove (baseCtx : LedgerState.Context) (tokenId : Auth.ContractId)
    (owner spender : StellarAsset.Address) (amt : Int) (liveUntil : UInt32) :
    ExceptT HostError (StateM LedgerState.State) Unit := fun st =>
  let tokenCtx := withContractCtx baseCtx tokenId
  let args := [owner.value, spender.value, StellarAsset.intValue amt, .u32 liveUntil.toBitVec]
  let (res, nextSt) := LedgerState.call .prohibited tokenId "approve" args
    (LedgerState.liftExcept fun s =>
      (StellarAsset.approve tokenCtx s owner spender amt liveUntil).map (.void, ·)) st
  match res with
  | .ok _ => (.ok (), nextSt)
  | .error e => (.error e, nextSt)

/-- Execute a nested `StellarAsset.allowance` query inside a `LedgerState.State` monad. -/
def nestedSacAllowance (baseCtx : LedgerState.Context) (tokenId : Auth.ContractId)
    (owner spender : StellarAsset.Address) :
    ExceptT HostError (StateM LedgerState.State) Int := fun st =>
  let tokenCtx := withContractCtx baseCtx tokenId
  let args := [owner.value, spender.value]
  let (res, nextSt) := LedgerState.call .prohibited tokenId "allowance" args
    (LedgerState.liftExcept fun s =>
      (StellarAsset.allowance tokenCtx s owner spender).map fun (q, s') =>
        (StellarAsset.intValue q, s')) st
  match res with
  | .ok val =>
    match StellarAsset.amount val with
    | .ok q => (.ok q, nextSt)
    | .error e => (.error e, nextSt)
  | .error e => (.error e, nextSt)

/-- Execute a nested `StellarAsset.transferFrom` inside a `LedgerState.State` monad using
`sacTransferFromStep` (proven equal to `StellarAsset.transferFrom`). -/
def nestedSacTransferFrom (baseCtx : LedgerState.Context) (tokenId : Auth.ContractId)
    (spender owner dest : StellarAsset.Address) (amt : Int) :
    ExceptT HostError (StateM LedgerState.State) Unit := fun st =>
  let tokenCtx := withContractCtx baseCtx tokenId
  let args := [spender.value, owner.value, dest.value, StellarAsset.intValue amt]
  let (res, nextSt) := LedgerState.call .prohibited tokenId "transfer_from" args
    (LedgerState.liftExcept fun s =>
      (sacTransferFromStep tokenCtx s spender owner dest amt).map (.void, ·)) st
  match res with
  | .ok _ => (.ok (), nextSt)
  | .error e => (.error e, nextSt)

theorem nestedSacApprove_elim {baseCtx : LedgerState.Context} {tokenId : Auth.ContractId}
    {owner spender : StellarAsset.Address} {amt : Int} {liveUntil : UInt32}
    {st nextSt : LedgerState.State}
    (h : (nestedSacApprove baseCtx tokenId owner spender amt liveUntil).run st = (.ok (), nextSt)) :
    0 ≤ amt ∧
    (∃ store0, SacAllowance.write (withContractCtx baseCtx tokenId).storage
      (withContractCtx baseCtx tokenId).time store0 owner.value spender.value amt liveUntil =
        .ok nextSt.store) ∧
    ∀ slot, slot.durability ≠ .temporary → nextSt.store slot = st.store slot := by
  dsimp only [ExceptT.run, nestedSacApprove, LedgerState.call] at h
  cases hRe : LedgerState.checkReentry .prohibited st.activeFrames tokenId with
  | error => simp only [hRe] at h; cases (Prod.mk.inj h).1
  | ok u =>
    cases u
    simp only [hRe] at h
    dsimp only [ExceptT.run, LedgerState.liftExcept] at h
    cases hApp : StellarAsset.approve (withContractCtx baseCtx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "approve",
          [owner.value, spender.value, StellarAsset.intValue amt, .u32 liveUntil.toBitVec]⟩ st)
        owner spender amt liveUntil with
    | error => simp only [hApp, Except.map] at h; cases (Prod.mk.inj h).1
    | ok childSt =>
      simp only [hApp, Except.map] at h
      have hEq : LedgerState.popAuthFrame childSt = nextSt := (Prod.mk.inj h).2
      subst hEq
      unfold StellarAsset.approve at hApp
      by_cases hNeg : amt < 0
      · simp [hNeg, throw, throwThe, MonadExceptOf.throw, Bind.bind, Except.bind] at hApp
      · simp only [hNeg, ↓reduceIte, Bind.bind, Except.bind] at hApp
        obtain ⟨checked, hAuth, hApp⟩ := SacContractBalance.successfulBind hApp
        obtain ⟨live, hExt, hApp⟩ := SacContractBalance.successfulBind hApp
        obtain ⟨store, hW, hEmit⟩ := SacContractBalance.successfulBind hApp
        have hChildStore : childSt.store = store := by
          obtain ⟨evs, _, hPure⟩ := SacContractBalance.successfulBind hEmit
          simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
          subst childSt; rfl
        have hPopStore : (LedgerState.popAuthFrame childSt).store = store := hChildStore
        have hExtStore : live.store = checked.store := by
          unfold StellarAsset.extend at hExt
          obtain ⟨_, _, hP⟩ := SacContractBalance.successfulBind hExt
          simp only [Pure.pure, Except.pure, Except.ok.injEq] at hP
          subst live; rfl
        refine ⟨Int.not_lt.mp hNeg, ⟨live.store, hPopStore ▸ hW⟩, fun slot hNT => ?_⟩
        rw [hPopStore, sacAllowance_write_preserves_non_temp hW slot hNT, hExtStore]
        exact StellarAsset.authorize_preserves_non_nonce_slots hAuth slot fun key hK =>
          hNT (hK ▸ LedgerState.nonceSlot_durability key)

theorem nestedSacAllowance_elim {baseCtx : LedgerState.Context} {tokenId : Auth.ContractId}
    {owner spender : StellarAsset.Address} {q : Int} {st nextSt : LedgerState.State}
    (h : (nestedSacAllowance baseCtx tokenId owner spender).run st = (.ok q, nextSt)) :
    (∃ rawQ,
      SacAllowance.read (withContractCtx baseCtx tokenId).storage
        (withContractCtx baseCtx tokenId).time st.store owner.value spender.value = .ok rawQ ∧
      StellarAsset.amount (StellarAsset.intValue rawQ) = .ok q) ∧
    nextSt.store = st.store := by
  dsimp only [ExceptT.run, nestedSacAllowance, LedgerState.call] at h
  cases hRe : LedgerState.checkReentry .prohibited st.activeFrames tokenId with
  | error => simp only [hRe] at h; cases (Prod.mk.inj h).1
  | ok u =>
    cases u
    simp only [hRe] at h
    dsimp only [ExceptT.run, LedgerState.liftExcept] at h
    cases hAll : StellarAsset.allowance (withContractCtx baseCtx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "allowance", [owner.value, spender.value]⟩ st)
        owner spender with
    | error => simp only [hAll, Except.map] at h; cases (Prod.mk.inj h).1
    | ok pair =>
      rcases pair with ⟨rawQ, childSt⟩
      simp only [hAll, Except.map] at h
      cases hAmt : StellarAsset.amount (StellarAsset.intValue rawQ) with
      | error => simp only [hAmt] at h; cases (Prod.mk.inj h).1
      | ok q' =>
        simp only [hAmt] at h
        have hQ : q' = q := Except.ok.inj (Prod.mk.inj h).1
        have hSt : LedgerState.popAuthFrame childSt = nextSt := (Prod.mk.inj h).2
        subst hQ; subst hSt
        unfold StellarAsset.allowance at hAll
        obtain ⟨live, hExt, hAll⟩ := SacContractBalance.successfulBind hAll
        obtain ⟨rawQ', hRead, hPure⟩ := SacContractBalance.successfulBind hAll
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at hPure
        obtain ⟨rfl, rfl⟩ := hPure
        have hExtStore : live.store = st.store := by
          unfold StellarAsset.extend at hExt
          obtain ⟨_, _, hP⟩ := SacContractBalance.successfulBind hExt
          simp only [Pure.pure, Except.pure, Except.ok.injEq] at hP
          subst live; rfl
        rw [hExtStore] at hRead
        exact ⟨⟨rawQ', hRead, hAmt⟩, hExtStore⟩

theorem nestedSacTransferFrom_elim {baseCtx : LedgerState.Context} {tokenId : Auth.ContractId}
    {spender owner dest : StellarAsset.Address} {amt : Int} {st nextSt : LedgerState.State}
    (h : (nestedSacTransferFrom baseCtx tokenId spender owner dest amt).run st = (.ok (), nextSt)) :
    ∃ childSt,
      sacTransferFromStep (withContractCtx baseCtx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "transfer_from",
          [spender.value, owner.value, dest.value, StellarAsset.intValue amt]⟩ st)
        spender owner dest amt = .ok childSt ∧
      StellarAsset.transferFrom (withContractCtx baseCtx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "transfer_from",
          [spender.value, owner.value, dest.value, StellarAsset.intValue amt]⟩ st)
        spender owner dest amt = .ok childSt ∧
      nextSt = LedgerState.popAuthFrame childSt ∧
      nextSt.store = childSt.store ∧
      nextSt.events = childSt.events := by
  dsimp only [ExceptT.run, nestedSacTransferFrom, LedgerState.call] at h
  cases hRe : LedgerState.checkReentry .prohibited st.activeFrames tokenId with
  | error => simp only [hRe] at h; cases (Prod.mk.inj h).1
  | ok u =>
    cases u
    simp only [hRe] at h
    dsimp only [ExceptT.run, LedgerState.liftExcept] at h
    cases hT : sacTransferFromStep (withContractCtx baseCtx tokenId)
        (LedgerState.pushAuthFrame ⟨tokenId, "transfer_from",
          [spender.value, owner.value, dest.value, StellarAsset.intValue amt]⟩ st)
        spender owner dest amt with
    | error => simp only [hT, Except.map] at h; cases (Prod.mk.inj h).1
    | ok childSt =>
      simp only [hT, Except.map] at h
      have hEq : LedgerState.popAuthFrame childSt = nextSt := (Prod.mk.inj h).2
      subst hEq
      exact ⟨childSt, rfl, sacTransferFromStep_eq_stellarAsset_transferFrom hT, rfl, rfl, rfl⟩

theorem nestedSacTransferFrom_balance_effect {baseCtx : LedgerState.Context}
    {tokenId : Auth.ContractId} {spender : StellarAsset.Address} {owner dst : Auth.ContractId}
    {amt : Int} {st nextSt : LedgerState.State}
    (h : (nestedSacTransferFrom baseCtx tokenId spender (.contract owner) (.contract dst) amt).run st =
      (.ok (), nextSt)) :
    0 ≤ amt ∧
    (owner = dst → ∀ p, sacBalOf tokenId nextSt.store p = sacBalOf tokenId st.store p) ∧
    (owner ≠ dst →
      sacBalOf tokenId nextSt.store owner = sacBalOf tokenId st.store owner - amt ∧
      sacBalOf tokenId nextSt.store dst = sacBalOf tokenId st.store dst + amt ∧
      ∀ p, p ≠ owner → p ≠ dst →
        sacBalOf tokenId nextSt.store p = sacBalOf tokenId st.store p) := by
  obtain ⟨childSt, hStep, _, _, hSt, _⟩ := nestedSacTransferFrom_elim h
  have hEff := sacTransferFromStep_contract_balance_effect hStep
  simpa [withContractCtx, LedgerState.Context.contractId, LedgerState.pushAuthFrame, hSt] using hEff

theorem nestedSacTransferFrom_conserves_sum {baseCtx : LedgerState.Context}
    {tokenId : Auth.ContractId} {spender : StellarAsset.Address} {owner dst : Auth.ContractId}
    {amt : Int} {st nextSt : LedgerState.State} {parties : List Auth.ContractId}
    (hNodup : parties.Nodup) (hOwner : owner ∈ parties) (hDst : dst ∈ parties)
    (h : (nestedSacTransferFrom baseCtx tokenId spender (.contract owner) (.contract dst) amt).run st =
      (.ok (), nextSt)) :
    sumBalances tokenId nextSt.store parties = sumBalances tokenId st.store parties := by
  obtain ⟨childSt, hStep, _, _, hSt, _⟩ := nestedSacTransferFrom_elim h
  have hSum := sacTransferFromStep_conserves_sum hNodup hOwner hDst hStep
  simpa [withContractCtx, LedgerState.Context.contractId, LedgerState.pushAuthFrame, hSt] using hSum

theorem nestedSacTransferFrom_preserves_non_sac_slots {baseCtx : LedgerState.Context}
    {tokenId : Auth.ContractId} {spender : StellarAsset.Address} {owner dest : Auth.ContractId}
    {amt : Int} {st nextSt : LedgerState.State}
    (h : (nestedSacTransferFrom baseCtx tokenId spender (.contract owner) (.contract dest) amt).run st =
      (.ok (), nextSt))
    (slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal)
    (hNonTemp : slot.durability ≠ .temporary)
    (hOutside : ∀ o, slot ≠ ⟨tokenId, .persistent, SacContractBalance.key o⟩) :
    nextSt.store slot = st.store slot := by
  obtain ⟨childSt, hStep, _, _, hSt, _⟩ := nestedSacTransferFrom_elim h
  rw [hSt]
  exact sacTransferFromStep_preserves_non_sac_slots hStep slot hNonTemp
    (fun o => by simpa [withContractCtx, LedgerState.Context.contractId] using hOutside o)

theorem nestedStorageSet_elim {Key Value DecodeError : Type} {baseCtx : LedgerState.Context}
    {calleeId : Auth.ContractId}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value} {st nextSt : LedgerState.State}
    (h : (nestedStorageSet baseCtx calleeId codec key value).run st = (.ok (), nextSt)) :
    nextSt.events = st.events ∧
    ∀ slot, slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ →
      nextSt.store slot = st.store slot := by
  dsimp only [ExceptT.run, nestedStorageSet] at h
  cases hs : Storage.set (withContractCtx baseCtx calleeId).storage st.store .persistent codec key value with
  | error err =>
    rw [hs] at h
    cases (Prod.mk.inj h).1
  | ok store =>
    rw [hs] at h
    have hEq : { st with store := store } = nextSt := (Prod.mk.inj h).2
    subst hEq
    refine ⟨rfl, fun slot hNe => ?_⟩
    exact (SorobanLean.Host.Storage.put_contract_data_effect _ _ _ _ _ _ hs).2.2 slot
      (by simpa [withContractCtx, SorobanLean.Host.Storage.Context.slot] using hNe)

theorem nestedStorageSet_writes_value {Key Value DecodeError : Type} {baseCtx : LedgerState.Context}
    {calleeId : Auth.ContractId}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value} {st nextSt : LedgerState.State}
    (h : (nestedStorageSet baseCtx calleeId codec key value).run st = (.ok (), nextSt)) :
    SorobanLean.Host.Storage.valueAt nextSt.store ⟨calleeId, .persistent, codec.encodeKey key⟩ =
      some (codec.encodeValue value) := by
  dsimp only [ExceptT.run, nestedStorageSet] at h
  cases hs : Storage.set (withContractCtx baseCtx calleeId).storage st.store .persistent codec key value with
  | error err =>
    rw [hs] at h
    cases (Prod.mk.inj h).1
  | ok store =>
    rw [hs] at h
    have hEq : { st with store := store } = nextSt := (Prod.mk.inj h).2
    subst hEq
    exact (SorobanLean.Host.Storage.put_contract_data_effect _ _ _ _ _ _ hs).1

/-- Unpack a sequential bind inside `ExceptT HostError (StateM LedgerState.State)`. -/
theorem exceptState_bind_ok {α β : Type}
    {m : ExceptT HostError (StateM LedgerState.State) α}
    {k : α → ExceptT HostError (StateM LedgerState.State) β}
    {st finalSt : LedgerState.State} {res : β}
    (h : (do let a ← m; k a).run st = (.ok res, finalSt)) :
    ∃ a midSt, m.run st = (.ok a, midSt) ∧ (k a).run midSt = (.ok res, finalSt) := by
  dsimp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind] at h
  cases hm : m st with
  | mk r midSt =>
    rw [hm] at h
    cases r with
    | error e => cases (Prod.mk.inj h).1
    | ok a => exact ⟨a, midSt, hm, h⟩

/-- Cross-contract call to `calleeId` that writes a persistent storage key and emits an event
(no token transfer — e.g. Pool `supply` after receipt, Pool `seize` bad-debt socialization). -/
def invokeWriteEmit {Key Value DecodeError : Type} (env : EnvState)
    (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value) (topic : String) (evData : RuntimeVal) : Result EnvState := do
  let res ← HostBridge.invokeContract env calleeId func args do
    nestedStorageSet env.ctx calleeId codec key value
    nestedEmitEvent calleeId [.symbol topic.toUTF8] evData
    pure .void
  ok res.2

theorem invokeWriteEmit_spec {Key Value DecodeError : Type} {env next : EnvState}
    {calleeId : Auth.ContractId} {func : String} {args : List RuntimeVal}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value} {topic : String} {evData : RuntimeVal}
    (h : invokeWriteEmit env calleeId func args codec key value topic evData = ok next) :
    next.ctx = env.ctx ∧
    (∀ slot, slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ →
      next.state.store slot = env.state.store slot) ∧
    (∀ tok, tok ≠ calleeId → ∀ p, sacBalOf tok next.state.store p = sacBalOf tok env.state.store p) ∧
    next.state.events.toList = env.state.events.toList ++
      [⟨calleeId, [.symbol topic.toUTF8], evData, false, true⟩] := by
  unfold invokeWriteEmit at h
  obtain ⟨⟨_, mid⟩, hInv, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet; subst next
  obtain ⟨childSt, _, hRun, rfl⟩ := invokeContract_elim hInv
  obtain ⟨⟨⟩, s1, hSet, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s2, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hS2 : { s1 with events := Events.publish s1.events calleeId [.symbol topic.toUTF8] evData } = s2 :=
    (Prod.mk.inj hEv).2
  have hCh : s2 = childSt := (Prod.mk.inj hPure).2
  subst hCh; subst hS2
  obtain ⟨hEv1, hSlot1⟩ := nestedStorageSet_elim hSet
  refine ⟨rfl, fun slot hNe => hSlot1 slot hNe, fun tok hNe p => ?_, ?_⟩
  · apply sacBalOf_eq_of_slot_eq
    apply hSlot1
    intro hEq
    exact hNe (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
  · change (Events.publish s1.events calleeId [.symbol topic.toUTF8] evData).toList = _
    rw [Events.publish_spec, hEv1]
    rfl

/-- Cross-contract call to `calleeId` that executes an outgoing SAC transfer (`src → dst`),
writes persistent storage, and emits an event (e.g. Pool `withdraw`, `borrow`, `repay` refund,
`withdraw_seize`, `create_strategy`). -/
def invokeTransferWriteEmit {Key Value DecodeError : Type} (env : EnvState)
    (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (tokenId : Auth.ContractId) (sender dest : StellarAsset.Address) (amt : Int)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value) (topic : String) (evData : RuntimeVal) : Result EnvState := do
  let res ← HostBridge.invokeContract env calleeId func args do
    nestedSacTransfer env.ctx tokenId sender dest amt
    nestedStorageSet env.ctx calleeId codec key value
    nestedEmitEvent calleeId [.symbol topic.toUTF8] evData
    pure .void
  ok res.2

theorem invokeTransferWriteEmit_spec {Key Value DecodeError : Type} {env next : EnvState}
    {calleeId : Auth.ContractId} {func : String} {args : List RuntimeVal}
    {tokenId src dst : Auth.ContractId} {amt : Int}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value} {topic : String} {evData : RuntimeVal}
    (hTokDisj : tokenId ≠ calleeId)
    (h : invokeTransferWriteEmit env calleeId func args tokenId (.contract src) (.contract dst) amt
      codec key value topic evData = ok next) :
    next.ctx = env.ctx ∧
    0 ≤ amt ∧
    (src = dst → ∀ p, sacBalOf tokenId next.state.store p = sacBalOf tokenId env.state.store p) ∧
    (src ≠ dst →
      sacBalOf tokenId next.state.store src = sacBalOf tokenId env.state.store src - amt ∧
      sacBalOf tokenId next.state.store dst = sacBalOf tokenId env.state.store dst + amt ∧
      ∀ p, p ≠ src → p ≠ dst →
        sacBalOf tokenId next.state.store p = sacBalOf tokenId env.state.store p) ∧
    (∀ parties, parties.Nodup → src ∈ parties → dst ∈ parties →
      sumBalances tokenId next.state.store parties = sumBalances tokenId env.state.store parties) ∧
    (∀ otherTok, otherTok ≠ tokenId → otherTok ≠ calleeId → ∀ p,
      sacBalOf otherTok next.state.store p = sacBalOf otherTok env.state.store p) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨calleeId, [.symbol topic.toUTF8], evData, false, true⟩] := by
  unfold invokeTransferWriteEmit at h
  obtain ⟨⟨_, mid⟩, hInv, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet; subst next
  obtain ⟨childSt, _, hRun, rfl⟩ := invokeContract_elim hInv
  obtain ⟨⟨⟩, s1, hTr, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s2, hSet, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s3, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hS3 : { s2 with events := Events.publish s2.events calleeId [.symbol topic.toUTF8] evData } = s3 :=
    (Prod.mk.inj hEv).2
  have hCh : s3 = childSt := (Prod.mk.inj hPure).2
  subst hCh; subst hS3
  obtain ⟨hEv2, hSlot2⟩ := nestedStorageSet_elim hSet
  have hBalEff := nestedSacTransfer_balance_effect hTr
  have hSetPresTok : ∀ tok, tok ≠ calleeId → ∀ p, sacBalOf tok s2.store p = sacBalOf tok s1.store p := by
    intro tok hNe p
    apply sacBalOf_eq_of_slot_eq
    apply hSlot2
    intro hEq
    exact hNe (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
  have hS2Tok := hSetPresTok tokenId hTokDisj
  refine ⟨rfl, hBalEff.1, fun hEq p => ?_, fun hNe => ?_, fun parties hNodup hS hD => ?_,
    fun otherTok hNe1 hNe2 p => ?_, fun slot hNT hNonSac hNonKey => ?_,
    ⟨s2.events.toList, ?_⟩⟩
  · change sacBalOf tokenId s2.store p = _
    rw [hS2Tok p]; exact hBalEff.2.1 hEq p
  · obtain ⟨h1, h2, h3⟩ := hBalEff.2.2 hNe
    exact ⟨by change sacBalOf tokenId s2.store src = _; rw [hS2Tok src]; exact h1,
           by change sacBalOf tokenId s2.store dst = _; rw [hS2Tok dst]; exact h2,
           fun p hp1 hp2 => by change sacBalOf tokenId s2.store p = _; rw [hS2Tok p]; exact h3 p hp1 hp2⟩
  · change sumBalances tokenId s2.store parties = _
    rw [sumBalances_congr fun p _ => hS2Tok p]
    simpa [LedgerState.pushAuthFrame] using nestedSacTransfer_conserves_sum hNodup hS hD hTr
  · change sacBalOf otherTok s2.store p = _
    rw [hSetPresTok otherTok hNe2 p]
    exact nestedSacTransfer_preserves_other_token hNe1 hTr p
  · change s2.store slot = _
    rw [hSlot2 slot hNonKey]
    exact nestedSacTransfer_preserves_non_sac_slots hTr slot hNT hNonSac
  · change (Events.publish s2.events calleeId [.symbol topic.toUTF8] evData).toList = _
    exact Events.publish_spec _ _ _ _

theorem okOrPanic_invokeWriteEmit {Key Value DecodeError : Type} (env : EnvState)
    (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value) (topic : String) (evData : RuntimeVal) :
    OkOrPanic (invokeWriteEmit env calleeId func args codec key value topic evData) :=
  okOrPanic_bind (okOrPanic_invokeContract _ _ _ _ _) (fun _ => Or.inl ⟨_, rfl⟩)

theorem okOrPanic_invokeTransferWriteEmit {Key Value DecodeError : Type} (env : EnvState)
    (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (tokenId : Auth.ContractId) (sender dest : StellarAsset.Address) (amt : Int)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value) (topic : String) (evData : RuntimeVal) :
    OkOrPanic (invokeTransferWriteEmit env calleeId func args tokenId sender dest amt
      codec key value topic evData) :=
  okOrPanic_bind (okOrPanic_invokeContract _ _ _ _ _) (fun _ => Or.inl ⟨_, rfl⟩)

end ProtocolModel

/-! ## 3. Controller ↔ Pool Multi-Contract Flows & Reentrancy Soundness -/

section ControllerPoolFlows

/-! ### 3.1 Controller Supply Flow (`contracts/controller/src/positions/supply.rs` + `pool/src/ops/supply.rs`) -/

structure SupplyRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  market : PoolMarketState
  account : AccountPositionState

def controllerSupplyFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SupplyRequest) :
    Result ((PoolMarketState × AccountPositionState) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 < req.amount))
  let e2 ← sacTransferOn e1 req.tokenId caller (.contract addrs.poolId) req.amount
  let nextMarket : PoolMarketState :=
    { req.market with
      cash := req.market.cash + req.amount
      totalSupplied := req.market.totalSupplied + req.amount }
  let e3 ← invokeWriteEmit e2 addrs.poolId "supply"
    [StellarAsset.intValue req.amount]
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket
    "pool_supply" (StellarAsset.intValue req.amount)
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral + req.amount }
  let e4 ← storageSetOn e3 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e5 ← emitEventOn e4 addrs.controllerId [.symbol "ctrl_supply".toUTF8]
    (StellarAsset.intValue req.amount)
  ok ((nextMarket, nextAccount), e5)

theorem controllerSupplyFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : SupplyRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerSupplyFlow addrs (.account caller)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [controllerSupplyFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem controllerSupplyFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : SupplyRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : controllerSupplyFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut), next)) :
    0 < req.amount ∧
    mOut.cash = req.market.cash + req.amount ∧
    aOut.collateral = req.account.collateral + req.amount ∧
    sumBalances req.tokenId next.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.tokenId next.state.store addrs.poolId =
      sacBalOf req.tokenId env.state.store addrs.poolId + req.amount ∧
    sacBalOf req.tokenId next.state.store addrs.controllerId =
      sacBalOf req.tokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_supply".toUTF8], StellarAsset.intValue req.amount,
        false, true⟩] := by
  unfold controllerSupplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hPos, hFlow⟩ := result_bind_ok hFlow
  have hAmtPos : 0 < req.amount := of_decide_eq_true (requireCond_eq_ok hPos)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hDiffUP : addrs.userId ≠ addrs.poolId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.1.1
  have hDiffUC : addrs.userId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.1.2.1
  have hDiffPC : addrs.poolId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.1.1
  obtain ⟨_, h3Slot, h3Tok, _⟩ := invokeWriteEmit_spec h3
  obtain ⟨e5', h5Eq, _, h5Store, h5Ev⟩ := emitEventOn_spec e4 addrs.controllerId
    [.symbol "ctrl_supply".toUTF8] (StellarAsset.intValue req.amount)
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have hSum2 := sacTransferOn_conserves_sum hNodup5 (by simp [ProtocolAddrs.fiveParties])
    (by simp [ProtocolAddrs.fiveParties]) h2
  have hEff2 := (sacTransferOn_balance_effect h2).2.2 hDiffUP
  have hSum1 : sumBalances req.tokenId e1.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p
  have hSum3 : sumBalances req.tokenId e3.state.store addrs.fiveParties =
      sumBalances req.tokenId e2.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => h3Tok req.tokenId hTok.1 p
  have hSum4 : sumBalances req.tokenId e4.state.store addrs.fiveParties =
      sumBalances req.tokenId e3.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h4 p
  refine ⟨hAmtPos, rfl, rfl, ?_, ?_, ?_, fun slot hNT hNonSac hNonPool hNonCtrl => ?_,
    ⟨e4.state.events.toList, h5Ev⟩⟩
  · rw [h5Store, hSum4, hSum3, hSum2, hSum1]
  · rw [h5Store, storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h4 addrs.poolId,
      h3Tok req.tokenId hTok.1 addrs.poolId, hEff2.2.1, requireAuth_preserves_sacBal h1]
  · rw [h5Store, storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h4 addrs.controllerId,
      h3Tok req.tokenId hTok.1 addrs.controllerId, hEff2.2.2 addrs.controllerId (Ne.symm hDiffUC) (Ne.symm hDiffPC),
      requireAuth_preserves_sacBal h1]
  · rw [h5Store, storageSetOn_preserves_other_slots h4 slot hNonCtrl,
      h3Slot slot hNonPool, sacTransferOn_preserves_non_sac_slots h2 slot hNT hNonSac]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 3.2 Controller Withdraw Flow (with HF/LTV Post-Check Rollback) -/

structure WithdrawRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  recipient : Auth.ContractId
  market : PoolMarketState
  account : AccountPositionState

def controllerWithdrawFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : WithdrawRequest) :
    Result ((PoolMarketState × AccountPositionState) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ req.amount ≤ req.market.cash))
  let nextMarket : PoolMarketState :=
    { req.market with
      cash := req.market.cash - req.amount
      totalSupplied := req.market.totalSupplied - req.amount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw"
    [StellarAsset.intValue req.amount]
    req.tokenId (.contract addrs.poolId) (.contract req.recipient) req.amount
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket
    "pool_withdraw" (StellarAsset.intValue req.amount)
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral - req.amount }
  -- Post-pool solvency check (`enforce_post_pool_solvency`): panics and rolls back if unhealthy
  let () ← requireCond nextAccount.isHealthyLtv
  let e3 ← storageSetOn e2 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e4 ← emitEventOn e3 addrs.controllerId [.symbol "ctrl_withdraw".toUTF8]
    (StellarAsset.intValue req.amount)
  ok ((nextMarket, nextAccount), e4)

theorem controllerWithdrawFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : WithdrawRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerWithdrawFlow addrs (.account caller)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [controllerWithdrawFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

/-- A post-withdrawal HF/LTV solvency violation panics and atomically rolls back the Pool
transfer, Pool market mutation, Controller account state, and events via `runAtomic`. -/
theorem controllerWithdrawFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : WithdrawRequest)
    (hUnhealthy : ({ req.account with collateral := req.account.collateral - req.amount } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (controllerWithdrawFlow addrs caller) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold controllerWithdrawFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
  simp [hUnhealthy]

theorem controllerWithdrawFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : WithdrawRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hRecIn : req.recipient ∈ addrs.fiveParties)
    (hFlow : controllerWithdrawFlow addrs caller env req = ok ((mOut, aOut), next)) :
    0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ req.amount ≤ req.market.cash ∧
    aOut.isHealthyLtv = true ∧
    sumBalances req.tokenId next.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_withdraw".toUTF8], StellarAsset.intValue req.amount,
        false, true⟩] := by
  unfold controllerWithdrawFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hBounds, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPos, hLeCol, hLeCash⟩ := of_decide_eq_true (requireCond_eq_ok hBounds)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hHealthy, hFlow⟩ := result_bind_ok hFlow
  have hH := requireCond_eq_ok hHealthy
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  obtain ⟨_, _, _, _, h2Sum, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨e4', h4Eq, _, h4Store, h4Ev⟩ := emitEventOn_spec e3 addrs.controllerId
    [.symbol "ctrl_withdraw".toUTF8] (StellarAsset.intValue req.amount)
  rw [h4Eq] at h4; simp only [ok.injEq] at h4; subst e4'
  have hSum1 : sumBalances req.tokenId e1.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p
  have hSum3 : sumBalances req.tokenId e3.state.store addrs.fiveParties =
      sumBalances req.tokenId e2.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h3 p
  refine ⟨hPos, hLeCol, hLeCash, hH, ?_, fun slot hNT hNonSac hNonPool hNonCtrl => ?_,
    ⟨e3.state.events.toList, h4Ev⟩⟩
  · rw [h4Store, hSum3, h2Sum addrs.fiveParties hNodup5 (by simp [ProtocolAddrs.fiveParties]) hRecIn, hSum1]
  · rw [h4Store, storageSetOn_preserves_other_slots h3 slot hNonCtrl,
      h2Slot slot hNT hNonSac hNonPool]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 3.3 Controller Borrow Flow (with HF/LTV Post-Check Rollback) -/

structure BorrowRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  recipient : Auth.ContractId
  market : PoolMarketState
  account : AccountPositionState

def controllerBorrowFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : BorrowRequest) :
    Result ((PoolMarketState × AccountPositionState) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 < req.amount ∧ req.amount ≤ req.market.cash))
  let nextMarket : PoolMarketState :=
    { req.market with
      cash := req.market.cash - req.amount
      totalBorrowed := req.market.totalBorrowed + req.amount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "borrow"
    [StellarAsset.intValue req.amount]
    req.tokenId (.contract addrs.poolId) (.contract req.recipient) req.amount
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket
    "pool_borrow" (StellarAsset.intValue req.amount)
  let nextAccount : AccountPositionState :=
    { req.account with debt := req.account.debt + req.amount }
  -- Post-pool solvency check (`enforce_post_pool_solvency`): panics and rolls back if unhealthy
  let () ← requireCond nextAccount.isHealthyLtv
  let e3 ← storageSetOn e2 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e4 ← emitEventOn e3 addrs.controllerId [.symbol "ctrl_borrow".toUTF8]
    (StellarAsset.intValue req.amount)
  ok ((nextMarket, nextAccount), e4)

theorem controllerBorrowFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : BorrowRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerBorrowFlow addrs (.account caller)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [controllerBorrowFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem controllerBorrowFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : BorrowRequest)
    (hUnhealthy : ({ req.account with debt := req.account.debt + req.amount } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (controllerBorrowFlow addrs caller) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold controllerBorrowFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
  simp [hUnhealthy]

theorem controllerBorrowFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : BorrowRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hRecIn : req.recipient ∈ addrs.fiveParties)
    (hFlow : controllerBorrowFlow addrs caller env req = ok ((mOut, aOut), next)) :
    0 < req.amount ∧ req.amount ≤ req.market.cash ∧
    aOut.isHealthyLtv = true ∧
    sumBalances req.tokenId next.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_borrow".toUTF8], StellarAsset.intValue req.amount,
        false, true⟩] := by
  unfold controllerBorrowFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hBounds, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPos, hLeCash⟩ := of_decide_eq_true (requireCond_eq_ok hBounds)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hHealthy, hFlow⟩ := result_bind_ok hFlow
  have hH := requireCond_eq_ok hHealthy
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  obtain ⟨_, _, _, _, h2Sum, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨e4', h4Eq, _, h4Store, h4Ev⟩ := emitEventOn_spec e3 addrs.controllerId
    [.symbol "ctrl_borrow".toUTF8] (StellarAsset.intValue req.amount)
  rw [h4Eq] at h4; simp only [ok.injEq] at h4; subst e4'
  have hSum1 : sumBalances req.tokenId e1.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p
  have hSum3 : sumBalances req.tokenId e3.state.store addrs.fiveParties =
      sumBalances req.tokenId e2.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h3 p
  refine ⟨hPos, hLeCash, hH, ?_, fun slot hNT hNonSac hNonPool hNonCtrl => ?_,
    ⟨e3.state.events.toList, h4Ev⟩⟩
  · rw [h4Store, hSum3, h2Sum addrs.fiveParties hNodup5 (by simp [ProtocolAddrs.fiveParties]) hRecIn, hSum1]
  · rw [h4Store, storageSetOn_preserves_other_slots h3 slot hNonCtrl,
      h2Slot slot hNT hNonSac hNonPool]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 3.4 Controller Repay Flow (with Exact Overpayment Refund) -/

structure RepayRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amountOffered : Int
  market : PoolMarketState
  account : AccountPositionState

def controllerRepayFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : RepayRequest) :
    Result ((PoolMarketState × AccountPositionState × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 < req.amountOffered ∧ 0 < req.account.debt))
  let netRepay := min req.amountOffered req.account.debt
  let overpayment := req.amountOffered - netRepay
  let e2 ← sacTransferOn e1 req.tokenId caller (.contract addrs.poolId) req.amountOffered
  let nextMarket : PoolMarketState :=
    { req.market with
      cash := req.market.cash + netRepay
      totalBorrowed := req.market.totalBorrowed - netRepay }
  let e3 ← invokeTransferWriteEmit e2 addrs.poolId "repay"
    [StellarAsset.intValue req.amountOffered]
    req.tokenId (.contract addrs.poolId) caller overpayment
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket
    "pool_repay" (StellarAsset.intValue netRepay)
  let nextAccount : AccountPositionState :=
    { req.account with debt := req.account.debt - netRepay }
  let e4 ← storageSetOn e3 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e5 ← emitEventOn e4 addrs.controllerId [.symbol "ctrl_repay".toUTF8]
    (StellarAsset.intValue netRepay)
  ok ((nextMarket, nextAccount, overpayment), e5)

theorem controllerRepayFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : RepayRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerRepayFlow addrs (.account caller)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [controllerRepayFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem controllerRepayFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : RepayRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState) (refund : Int)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : controllerRepayFlow addrs (.contract addrs.userId) env req =
      ok ((mOut, aOut, refund), next)) :
    0 < req.amountOffered ∧ 0 ≤ refund ∧
    (min req.amountOffered req.account.debt) + refund = req.amountOffered ∧
    0 ≤ aOut.debt ∧
    sumBalances req.tokenId next.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.tokenId next.state.store addrs.poolId =
      sacBalOf req.tokenId env.state.store addrs.poolId + min req.amountOffered req.account.debt ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_repay".toUTF8],
        StellarAsset.intValue (min req.amountOffered req.account.debt), false, true⟩] := by
  unfold controllerRepayFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hBounds, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPosOff, hPosDebt⟩ := of_decide_eq_true (requireCond_eq_ok hBounds)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hDiffUP : addrs.userId ≠ addrs.poolId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.1.1
  obtain ⟨_, _, _, h3Diff, h3Sum, _, h3Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h3
  obtain ⟨e5', h5Eq, _, h5Store, h5Ev⟩ := emitEventOn_spec e4 addrs.controllerId
    [.symbol "ctrl_repay".toUTF8] (StellarAsset.intValue (min req.amountOffered req.account.debt))
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have hSum1 : sumBalances req.tokenId e1.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p
  have hSum2 := sacTransferOn_conserves_sum hNodup5 (by simp [ProtocolAddrs.fiveParties])
    (by simp [ProtocolAddrs.fiveParties]) h2
  have hSum4 : sumBalances req.tokenId e4.state.store addrs.fiveParties =
      sumBalances req.tokenId e3.state.store addrs.fiveParties :=
    sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h4 p
  have hPool2 := (sacTransferOn_balance_effect h2).2.2 hDiffUP
  have hPool3 := (h3Diff (Ne.symm hDiffUP)).1
  refine ⟨hPosOff, by omega, by omega, by dsimp only; omega, ?_, ?_,
    fun slot hNT hNonSac hNonPool hNonCtrl => ?_, ⟨e4.state.events.toList, h5Ev⟩⟩
  · rw [h5Store, hSum4, h3Sum addrs.fiveParties hNodup5 (by simp [ProtocolAddrs.fiveParties])
      (by simp [ProtocolAddrs.fiveParties]), hSum2, hSum1]
  · rw [h5Store, storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h4 addrs.poolId,
      hPool3, hPool2.2.1, requireAuth_preserves_sacBal h1]
    omega
  · rw [h5Store, storageSetOn_preserves_other_slots h4 slot hNonCtrl,
      h3Slot slot hNT hNonSac hNonPool, sacTransferOn_preserves_non_sac_slots h2 slot hNT hNonSac]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

theorem invokeTransferWriteEmit_writes_value {Key Value DecodeError : Type} {env next : EnvState}
    {calleeId : Auth.ContractId} {func : String} {args : List RuntimeVal}
    {tokenId : Auth.ContractId} {sender dest : StellarAsset.Address} {amt : Int}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value} {topic : String} {evData : RuntimeVal}
    (h : invokeTransferWriteEmit env calleeId func args tokenId sender dest amt
      codec key value topic evData = ok next) :
    SorobanLean.Host.Storage.valueAt next.state.store ⟨calleeId, .persistent, codec.encodeKey key⟩ =
      some (codec.encodeValue value) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ →
      next.state.store slot = env.state.store slot) := by
  unfold invokeTransferWriteEmit at h
  obtain ⟨⟨_, mid⟩, hInv, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet; subst next
  obtain ⟨childSt, _, hRun, rfl⟩ := invokeContract_elim hInv
  obtain ⟨⟨⟩, s1, hTr, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s2, hSet, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s3, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hS3 : { s2 with events := Events.publish s2.events calleeId [.symbol topic.toUTF8] evData } = s3 :=
    (Prod.mk.inj hEv).2
  have hCh : s3 = childSt := (Prod.mk.inj hPure).2
  subst hCh; subst hS3
  obtain ⟨_, hSlot2⟩ := nestedStorageSet_elim hSet
  refine ⟨by change SorobanLean.Host.Storage.valueAt s2.store _ = _; exact nestedStorageSet_writes_value hSet,
    fun slot hNT hNonSac hNonKey => ?_⟩
  change s2.store slot = _
  rw [hSlot2 slot hNonKey]
  exact nestedSacTransfer_preserves_non_sac_slots hTr slot hNT hNonSac

/-! ### 3.5 Controller Liquidation Flow (WAD USD Health + Derived Seizure/Fee + Bad-Debt Socialization) -/

structure LiquidateRequest where
  accountId : Nat
  hubId : Nat
  debtTokenId : Auth.ContractId
  colTokenId : Auth.ContractId
  repayOffered : Int
  bonusBps : Int
  liqFeeBps : Int
  colPriceWad : Int
  debtPriceWad : Int
  colDecimals : Nat
  debtDecimals : Nat
  debtMarket : PoolMarketState
  colMarket : PoolMarketState
  account : AccountPositionState

/-- Net debt repaid in `controllerLiquidateFlow`, capped at the account's existing debt. -/
def LiquidateRequest.netRepay (req : LiquidateRequest) : Int :=
  min req.repayOffered req.account.debt

/-- WAD USD valuation of `netRepay`. -/
def LiquidateRequest.netRepayUsdWad (req : LiquidateRequest) : Int :=
  assetUsdWad req.netRepay req.debtPriceWad req.debtDecimals

/-- WAD USD seizure budget `roundHalfUp(netRepayUsdWad * (BPS + bonusBps) / BPS)` matching
`calculate_seized_collateral` (`contracts/controller/src/positions/liquidation/math.rs:374-376`). -/
def LiquidateRequest.seizureBudgetUsdWad (req : LiquidateRequest) : Int :=
  (req.netRepayUsdWad * (BPS + req.bonusBps) + BPS / 2) / BPS

/-- Uncapped base collateral equivalent to `netRepayUsdWad` (zero bonus), matching `base_ray`
in `contracts/controller/src/positions/liquidation/math.rs:439-441`. -/
def LiquidateRequest.baseSeized (req : LiquidateRequest) : Int :=
  usdWadToAsset req.netRepayUsdWad req.colPriceWad req.colDecimals

/-- Gross collateral seized, constructively derived from oracle prices & `bonusBps` and capped at
`req.account.collateral` (`contracts/controller/src/positions/liquidation/math.rs:426-430`). -/
def LiquidateRequest.seizedGross (req : LiquidateRequest) : Int :=
  min req.account.collateral (usdWadToAsset req.seizureBudgetUsdWad req.colPriceWad req.colDecimals)

/-- Bonus portion of `seizedGross` strictly above `baseSeized`, floored at `0` so a collateral cap
cutting below principal never fabricates a fee-bearing bonus (`math.rs:442-447`). -/
def LiquidateRequest.bonusSeized (req : LiquidateRequest) : Int :=
  max 0 (req.seizedGross - req.baseSeized)

/-- Protocol liquidation fee derived from the bonus portion via `ceilDiv (bonusSeized * liqFeeBps) BPS`,
capped by `seizedGross` (`split_seized_shares` in `math.rs:537-563`). -/
def LiquidateRequest.protocolFee (req : LiquidateRequest) : Int :=
  min req.seizedGross (ceilDiv (req.bonusSeized * req.liqFeeBps) BPS)

/-- Net collateral transferred to the liquidator (`seizedGross - protocolFee`). -/
def LiquidateRequest.seizedNet (req : LiquidateRequest) : Int :=
  req.seizedGross - req.protocolFee

theorem LiquidateRequest.seizedGross_le_collateral (req : LiquidateRequest) :
    req.seizedGross ≤ req.account.collateral :=
  Int.min_le_left _ _

theorem LiquidateRequest.bonusSeized_nonneg (req : LiquidateRequest) :
    0 ≤ req.bonusSeized :=
  Int.le_max_left _ _

theorem LiquidateRequest.protocolFee_bounds (req : LiquidateRequest)
    (hGross : 0 ≤ req.seizedGross) (hFee : 0 ≤ req.liqFeeBps) :
    0 ≤ req.protocolFee ∧ req.protocolFee ≤ req.seizedGross := by
  unfold LiquidateRequest.protocolFee ceilDiv BPS
  have hProd : 0 ≤ req.bonusSeized * req.liqFeeBps :=
    Int.mul_nonneg req.bonusSeized_nonneg hFee
  have hCeil : 0 ≤ (req.bonusSeized * req.liqFeeBps + 10000 - 1) / 10000 :=
    Int.ediv_nonneg (by omega) (by decide)
  exact ⟨Int.le_min.mpr ⟨hGross, hCeil⟩, Int.min_le_left _ _⟩

theorem LiquidateRequest.seizedNet_add_protocolFee (req : LiquidateRequest) :
    req.seizedNet + req.protocolFee = req.seizedGross := by
  unfold LiquidateRequest.seizedNet; omega

theorem LiquidateRequest.protocolFee_zero_of_zero_bonus (req : LiquidateRequest)
    (hZero : req.bonusBps = 0) (hGross : 0 ≤ req.seizedGross) :
    req.bonusSeized = 0 ∧ req.protocolFee = 0 := by
  have hBudget : req.seizureBudgetUsdWad = req.netRepayUsdWad := by
    unfold LiquidateRequest.seizureBudgetUsdWad BPS
    rw [hZero]
    omega
  have hLeBase : req.seizedGross ≤ req.baseSeized := by
    unfold LiquidateRequest.seizedGross LiquidateRequest.baseSeized
    rw [hBudget]
    exact Int.min_le_right _ _
  have hBonus0 : req.bonusSeized = 0 := by
    unfold LiquidateRequest.bonusSeized
    omega
  have hFee0 : req.protocolFee = 0 := by
    unfold LiquidateRequest.protocolFee ceilDiv BPS
    rw [hBonus0]
    simp only [Int.zero_mul, Int.zero_add]
    have hDiv : ((10000 : Int) - 1) / 10000 = 0 := by decide
    rw [hDiv]
    omega
  exact ⟨hBonus0, hFee0⟩

theorem LiquidateRequest.protocolFee_zero_of_zero_feeBps (req : LiquidateRequest)
    (hZero : req.liqFeeBps = 0) (hGross : 0 ≤ req.seizedGross) :
    req.protocolFee = 0 := by
  unfold LiquidateRequest.protocolFee ceilDiv BPS
  rw [hZero]
  simp only [Int.mul_zero, Int.zero_add]
  have hDiv : ((10000 : Int) - 1) / 10000 = 0 := by decide
  rw [hDiv]
  omega

/-- Seizure and protocol fee are constructively determined by prices, decimals, repayment offer,
account balances, `bonusBps`, and `liqFeeBps` (no attacker-chosen seizure or fee inputs exist). -/
theorem LiquidateRequest.seizure_and_fee_determined_by_params (r1 r2 : LiquidateRequest)
    (hRepay : r1.repayOffered = r2.repayOffered)
    (hBonus : r1.bonusBps = r2.bonusBps)
    (hFeeBps : r1.liqFeeBps = r2.liqFeeBps)
    (hColP : r1.colPriceWad = r2.colPriceWad)
    (hDebtP : r1.debtPriceWad = r2.debtPriceWad)
    (hColD : r1.colDecimals = r2.colDecimals)
    (hDebtD : r1.debtDecimals = r2.debtDecimals)
    (hCol : r1.account.collateral = r2.account.collateral)
    (hDebt : r1.account.debt = r2.account.debt) :
    r1.netRepay = r2.netRepay ∧
    r1.seizedGross = r2.seizedGross ∧
    r1.bonusSeized = r2.bonusSeized ∧
    r1.protocolFee = r2.protocolFee ∧
    r1.seizedNet = r2.seizedNet := by
  have hNR : r1.netRepay = r2.netRepay := by
    unfold LiquidateRequest.netRepay; rw [hRepay, hDebt]
  have hNRU : r1.netRepayUsdWad = r2.netRepayUsdWad := by
    unfold LiquidateRequest.netRepayUsdWad; rw [hNR, hDebtP, hDebtD]
  have hBud : r1.seizureBudgetUsdWad = r2.seizureBudgetUsdWad := by
    unfold LiquidateRequest.seizureBudgetUsdWad; rw [hNRU, hBonus]
  have hBase : r1.baseSeized = r2.baseSeized := by
    unfold LiquidateRequest.baseSeized; rw [hNRU, hColP, hColD]
  have hGross : r1.seizedGross = r2.seizedGross := by
    unfold LiquidateRequest.seizedGross; rw [hCol, hBud, hColP, hColD]
  have hBon : r1.bonusSeized = r2.bonusSeized := by
    unfold LiquidateRequest.bonusSeized; rw [hGross, hBase]
  have hFee : r1.protocolFee = r2.protocolFee := by
    unfold LiquidateRequest.protocolFee; rw [hGross, hBon, hFeeBps]
  have hNet : r1.seizedNet = r2.seizedNet := by
    unfold LiquidateRequest.seizedNet; rw [hGross, hFee]
  exact ⟨hNR, hGross, hBon, hFee, hNet⟩

def controllerLiquidateFlow (addrs : ProtocolAddrs) (liquidator : StellarAsset.Address)
    (env : EnvState) (req : LiquidateRequest) :
    Result ((AccountPositionState × Int × Int × Bool) × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  -- Must be unhealthy under WAD USD valuation (`!isHealthyUsdWad`), with positive oracle prices
  let () ← requireCond (!isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
    req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals)
  let () ← requireCond (decide (0 < req.colPriceWad ∧ 0 < req.debtPriceWad))
  let () ← requireCond (decide (0 < req.repayOffered ∧ 0 < req.account.debt ∧ 0 ≤ req.account.collateral))
  -- Bounded bonus (`ltBps * (BPS + bonusBps) ≤ BPS * BPS`, matching `max_bonus_for_threshold`)
  -- and bounded liquidation fee (`0 ≤ liqFeeBps ≤ BPS`)
  let () ← requireCond (decide (0 ≤ req.bonusBps ∧
    (req.account.ltBps : Int) * (BPS + req.bonusBps) ≤ BPS * BPS ∧
    0 ≤ req.liqFeeBps ∧ req.liqFeeBps ≤ BPS))
  -- Constructively derive seizure and protocol fee from prices, bonusBps, and liqFeeBps
  let netRepay := req.netRepay
  let excessRefund := req.repayOffered - netRepay
  let seizedGross := req.seizedGross
  let () ← requireCond (decide (0 < seizedGross))
  let protocolFee := req.protocolFee
  let seizedNet := req.seizedNet
  let () ← requireCond (decide (seizedNet ≤ req.colMarket.cash))
  -- 1. Debt repayment + excess refund
  let e2 ← sacTransferOn e1 req.debtTokenId liquidator (.contract addrs.poolId) req.repayOffered
  let debtMarket1 : PoolMarketState :=
    { req.debtMarket with
      cash := req.debtMarket.cash + netRepay
      totalBorrowed := req.debtMarket.totalBorrowed - netRepay }
  let e3 ← invokeTransferWriteEmit e2 addrs.poolId "liq_repay"
    [StellarAsset.intValue req.repayOffered]
    req.debtTokenId (.contract addrs.poolId) liquidator excessRefund
    poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ debtMarket1
    "pool_liq_repay" (StellarAsset.intValue netRepay)
  -- 2. Collateral seizure (net transfer to liquidator; protocol fee stays in pool revenue)
  let colMarket1 : PoolMarketState :=
    { req.colMarket with
      cash := req.colMarket.cash - seizedNet
      totalSupplied := req.colMarket.totalSupplied - seizedGross
      revenue := req.colMarket.revenue + protocolFee }
  let e4 ← invokeTransferWriteEmit e3 addrs.poolId "liq_seize"
    [StellarAsset.intValue seizedGross]
    req.colTokenId (.contract addrs.poolId) liquidator seizedNet
    poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMarket1
    "pool_liq_seize" (StellarAsset.intValue seizedNet)
  -- 3. Optional bad-debt socialization (`curve.rs:42-44`): requires BOTH strict insolvency
  -- (`remDebtUsdWad > remColUsdWad`) AND `remColUsdWad ≤ BAD_DEBT_USD_THRESHOLD` (`5 WAD` USD).
  let remDebt := req.account.debt - netRepay
  let remCol := req.account.collateral - seizedGross
  let remColUsdWad := assetUsdWad remCol req.colPriceWad req.colDecimals
  let remDebtUsdWad := assetUsdWad remDebt req.debtPriceWad req.debtDecimals
  let socialized :=
    decide (remDebt > 0 ∧ remDebtUsdWad > remColUsdWad ∧ remColUsdWad ≤ BAD_DEBT_USD_THRESHOLD)
  let (e5, finalDebt) ←
    if socialized then
      let debtMarket2 : PoolMarketState :=
        { debtMarket1 with totalBorrowed := debtMarket1.totalBorrowed - remDebt }
      let e5' ← invokeWriteEmit e4 addrs.poolId "seize_bad_debt"
        [StellarAsset.intValue remDebt]
        poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ debtMarket2
        "pool_bad_debt" (StellarAsset.intValue remDebt)
      ok (e5', (0 : Int))
    else
      ok (e4, remDebt)
  let nextAccount : AccountPositionState :=
    { req.account with collateral := remCol, debt := finalDebt }
  let e6 ← storageSetOn e5 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e7 ← emitEventOn e6 addrs.controllerId [.symbol "ctrl_liquidate".toUTF8]
    (StellarAsset.intValue netRepay)
  ok ((nextAccount, excessRefund, seizedNet, socialized), e7)

theorem controllerLiquidateFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (liquidator : SourceAccountAuth.Account) (env : EnvState) (req : LiquidateRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : liquidator ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerLiquidateFlow addrs (.account liquidator)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [controllerLiquidateFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

/-- A WAD USD healthy account (`isHealthyUsdWad = true`) cannot be liquidated; atomic rollback
preserves `env`. -/
theorem controllerLiquidateFlow_healthy_rejected_rollback (addrs : ProtocolAddrs)
    (liquidator : StellarAsset.Address) (env : EnvState) (req : LiquidateRequest)
    (hHealthy : isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true) :
    HostBridge.runAtomic (controllerLiquidateFlow addrs liquidator) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold controllerLiquidateFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env liquidator); intro e1
  simp [hHealthy]

/-- A liquidation bonus exceeding the `max_bonus_for_threshold` ceiling
(`ltBps * (BPS + bonusBps) > BPS * BPS`) is rejected and rolls back atomically. -/
theorem controllerLiquidateFlow_excess_bonus_rejected_rollback (addrs : ProtocolAddrs)
    (liquidator : StellarAsset.Address) (env : EnvState) (req : LiquidateRequest)
    (hExcess : BPS * BPS < (req.account.ltBps : Int) * (BPS + req.bonusBps)) :
    HostBridge.runAtomic (controllerLiquidateFlow addrs liquidator) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold controllerLiquidateFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env liquidator); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  have hFalse : decide (0 ≤ req.bonusBps ∧
      (req.account.ltBps : Int) * (BPS + req.bonusBps) ≤ BPS * BPS ∧
      0 ≤ req.liqFeeBps ∧ req.liqFeeBps ≤ BPS) = false := by
    simp only [decide_eq_false_iff_not]
    omega
  simp [hFalse]

/-- `controllerLiquidateFlow` NEVER socializes debt when the post-liquidation position is
solvent (`remDebtUsdWad ≤ remColUsdWad`), even if remaining collateral USD value is at or below
`BAD_DEBT_USD_THRESHOLD` (`5 WAD`). Matches `is_socializable_bad_debt` in
`contracts/controller/src/positions/liquidation/curve.rs:42-44`. -/
theorem controllerLiquidateFlow_solvent_never_socializes (addrs : ProtocolAddrs)
    (liquidator : StellarAsset.Address) (env next : EnvState) (req : LiquidateRequest)
    (aOut : AccountPositionState) (excess seizedNet : Int) (socialized : Bool)
    (hFlow : controllerLiquidateFlow addrs liquidator env req =
      ok ((aOut, excess, seizedNet, socialized), next))
    (hSolvent :
      assetUsdWad (req.account.debt - req.netRepay)
        req.debtPriceWad req.debtDecimals ≤
      assetUsdWad (req.account.collateral - req.seizedGross)
        req.colPriceWad req.colDecimals) :
    socialized = false ∧
      aOut.debt = req.account.debt - req.netRepay := by
  unfold controllerLiquidateFlow at hFlow
  obtain ⟨e1, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨e5, finalDebt⟩, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, _, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNotSoc :
      decide (req.account.debt - req.netRepay > 0 ∧
        assetUsdWad (req.account.debt - req.netRepay)
          req.debtPriceWad req.debtDecimals >
        assetUsdWad (req.account.collateral - req.seizedGross)
          req.colPriceWad req.colDecimals ∧
        assetUsdWad (req.account.collateral - req.seizedGross)
          req.colPriceWad req.colDecimals ≤ BAD_DEBT_USD_THRESHOLD) = false := by
    simp only [decide_eq_false_iff_not, not_and]
    intro _ hGt
    omega
  simp only [hNotSoc, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h5
  obtain ⟨_, rfl⟩ := h5
  exact ⟨hNotSoc, rfl⟩

theorem controllerLiquidateFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : LiquidateRequest)
    (aOut : AccountPositionState) (excess seizedNet : Int) (socialized : Bool)
    (hDist : addrs.Distinct)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hTokDiff : req.debtTokenId ≠ req.colTokenId)
    (hFlow : controllerLiquidateFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, excess, seizedNet, socialized), next)) :
    isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = false ∧
    0 < req.colPriceWad ∧ 0 < req.debtPriceWad ∧
    0 ≤ req.bonusBps ∧
    (req.account.ltBps : Int) * (BPS + req.bonusBps) ≤ BPS * BPS ∧
    0 ≤ req.liqFeeBps ∧ req.liqFeeBps ≤ BPS ∧
    0 < req.seizedGross ∧ req.seizedGross ≤ req.account.collateral ∧
    0 ≤ req.protocolFee ∧ req.protocolFee ≤ req.seizedGross ∧
    (req.bonusBps = 0 → req.protocolFee = 0) ∧
    (req.liqFeeBps = 0 → req.protocolFee = 0) ∧
    seizedNet = req.seizedGross - req.protocolFee ∧
    seizedNet + req.protocolFee = req.seizedGross ∧
    0 ≤ excess ∧ 0 ≤ aOut.collateral ∧ 0 ≤ aOut.debt ∧
    (socialized = true →
      aOut.debt = 0 ∧
      isSocializableBadDebt
        (assetUsdWad (req.account.debt - req.netRepay)
          req.debtPriceWad req.debtDecimals)
        (assetUsdWad (req.account.collateral - req.seizedGross)
          req.colPriceWad req.colDecimals) = true) ∧
    (socialized = false →
      aOut.debt = req.account.debt - req.netRepay) ∧
    sumBalances req.debtTokenId next.state.store addrs.fiveParties =
      sumBalances req.debtTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.colTokenId next.state.store addrs.fiveParties =
      sumBalances req.colTokenId env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.debtTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.colTokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_liquidate".toUTF8],
        StellarAsset.intValue req.netRepay, false, true⟩] := by
  unfold controllerLiquidateFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hUnh, hFlow⟩ := result_bind_ok hFlow
  have hHF : isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = false := by
    have h := requireCond_eq_ok hUnh
    cases hh : isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals <;> simp_all
  obtain ⟨⟨⟩, hPrc, hFlow⟩ := result_bind_ok hFlow
  have ⟨hColPrcPos, hDebtPrcPos⟩ := of_decide_eq_true (requireCond_eq_ok hPrc)
  obtain ⟨⟨⟩, hB1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPosOff, hPosDebt, hNonnegCol⟩ := of_decide_eq_true (requireCond_eq_ok hB1)
  obtain ⟨⟨⟩, hB2, hFlow⟩ := result_bind_ok hFlow
  have ⟨hBonusNonneg, hBonusMax, hFeeNonneg, hFeeLeBps⟩ := of_decide_eq_true (requireCond_eq_ok hB2)
  obtain ⟨⟨⟩, hB3, hFlow⟩ := result_bind_ok hFlow
  have hPosSz : 0 < req.seizedGross := of_decide_eq_true (requireCond_eq_ok hB3)
  obtain ⟨⟨⟩, hB4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨e5, finalDebt⟩, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hLeCol : req.seizedGross ≤ req.account.collateral := req.seizedGross_le_collateral
  have ⟨hProtNonneg, hProtLeGross⟩ := req.protocolFee_bounds (by omega) hFeeNonneg
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  obtain ⟨_, _, _, _, h3Sum, h3Other, h3Slot, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h3
  obtain ⟨_, _, _, _, h4Sum, h4Other, h4Slot, _⟩ := invokeTransferWriteEmit_spec hColTok.1 h4
  obtain ⟨e7', h7Eq, _, h7Store, h7Ev⟩ := emitEventOn_spec e6 addrs.controllerId
    [.symbol "ctrl_liquidate".toUTF8] (StellarAsset.intValue req.netRepay)
  rw [h7Eq] at h7; simp only [ok.injEq] at h7; subst e7'
  set socCond := decide (req.account.debt - req.netRepay > 0 ∧
    assetUsdWad (req.account.debt - req.netRepay)
      req.debtPriceWad req.debtDecimals >
    assetUsdWad (req.account.collateral - req.seizedGross)
      req.colPriceWad req.colDecimals ∧
    assetUsdWad (req.account.collateral - req.seizedGross)
      req.colPriceWad req.colDecimals ≤ BAD_DEBT_USD_THRESHOLD)
  have h5Spec :
      (∀ tok, tok ≠ addrs.poolId → ∀ p, sacBalOf tok e5.state.store p = sacBalOf tok e4.state.store p) ∧
      (∀ slot, slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
        e5.state.store slot = e4.state.store slot) ∧
      0 ≤ finalDebt ∧
      (socCond = true →
        finalDebt = 0 ∧
        isSocializableBadDebt
          (assetUsdWad (req.account.debt - req.netRepay)
            req.debtPriceWad req.debtDecimals)
          (assetUsdWad (req.account.collateral - req.seizedGross)
            req.colPriceWad req.colDecimals) = true) ∧
      (socCond = false →
        finalDebt = req.account.debt - req.netRepay) := by
    by_cases hSoc : socCond = true
    · simp only [hSoc, ↓reduceIte] at h5
      obtain ⟨e5', hW, hOk⟩ := result_bind_ok h5
      simp only [ok.injEq, Prod.mk.injEq] at hOk
      obtain ⟨rfl, rfl⟩ := hOk
      obtain ⟨_, hWSlot, hWTok, _⟩ := invokeWriteEmit_spec hW
      have hSocParts := of_decide_eq_true hSoc
      exact ⟨hWTok, hWSlot, by omega,
        fun _ => ⟨rfl, by unfold isSocializableBadDebt; exact decide_eq_true ⟨hSocParts.2.1, hSocParts.2.2⟩⟩,
        fun hF => by rw [hSoc] at hF; cases hF⟩
    · have hSocFalse : socCond = false := Bool.eq_false_iff.mpr hSoc
      simp only [hSocFalse, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h5
      obtain ⟨rfl, rfl⟩ := h5
      have hRemNonneg : 0 ≤ req.account.debt - req.netRepay := by
        unfold LiquidateRequest.netRepay; omega
      exact ⟨fun _ _ _ => rfl, fun _ _ => rfl, hRemNonneg,
        fun hc => absurd hc hSoc, fun _ => rfl⟩
  have hDebtSum :
      sumBalances req.debtTokenId e7.state.store addrs.fiveParties =
        sumBalances req.debtTokenId env.state.store addrs.fiveParties := by
    rw [h7Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hDebtTok.2.1) h6 p,
      sumBalances_congr fun p _ => h5Spec.1 req.debtTokenId hDebtTok.1 p,
      sumBalances_congr fun p _ => h4Other req.debtTokenId hTokDiff hDebtTok.1 p,
      h3Sum addrs.fiveParties hNodup5 hP5 hU5,
      sacTransferOn_conserves_sum hNodup5 hU5 hP5 h2,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
  have hColSum :
      sumBalances req.colTokenId e7.state.store addrs.fiveParties =
        sumBalances req.colTokenId env.state.store addrs.fiveParties := by
    rw [h7Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hColTok.2.1) h6 p,
      sumBalances_congr fun p _ => h5Spec.1 req.colTokenId hColTok.1 p,
      h4Sum addrs.fiveParties hNodup5 hP5 hU5,
      sumBalances_congr fun p _ => h3Other req.colTokenId (Ne.symm hTokDiff) hColTok.1 p,
      sacTransferOn_preserves_other_token_sum (Ne.symm hTokDiff) h2,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]
  have hExcessNonneg : 0 ≤ req.repayOffered - req.netRepay := by
    unfold LiquidateRequest.netRepay; omega
  refine ⟨hHF, hColPrcPos, hDebtPrcPos, hBonusNonneg, hBonusMax, hFeeNonneg, hFeeLeBps,
    hPosSz, hLeCol, hProtNonneg, hProtLeGross,
    fun hZ => (req.protocolFee_zero_of_zero_bonus hZ (by omega)).2,
    fun hZ => req.protocolFee_zero_of_zero_feeBps hZ (by omega),
    rfl, req.seizedNet_add_protocolFee,
    hExcessNonneg, by dsimp only; omega, h5Spec.2.2.1,
    h5Spec.2.2.2.1, h5Spec.2.2.2.2,
    hDebtSum, hColSum, fun slot hNT hND hNC hNP1 hNP2 hNCtrl => ?_,
    ⟨e6.state.events.toList, h7Ev⟩⟩
  rw [h7Store, storageSetOn_preserves_other_slots h6 slot hNCtrl,
    h5Spec.2.1 slot hNP1, h4Slot slot hNT hNC hNP2, h3Slot slot hNT hND hNP1,
    sacTransferOn_preserves_non_sac_slots h2 slot hNT hND]
  exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
    hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 3.6 Cross-Contract Reentrancy Blocking & Child Rollback (`inSuccessfulCall = false`) -/

/-- `Controller → Pool → Controller` reentrancy is blocked under `.prohibited` reentry mode:
returns `.error (.hostError 2 6)`, completely rolls back Pool's child storage/TTL/classic
mutations, and marks all Pool child events `inSuccessfulCall = false` (`contractEvents` unchanged). -/
theorem controller_pool_controller_reentry_blocked
    (addrs : ProtocolAddrs) (state : LedgerState.State)
    (ctrlFrame : Auth.Invocation RuntimeVal) (rest : List (Auth.Invocation RuntimeVal))
    (ctrlFunc poolFunc : String) (ctrlArgs poolArgs : List RuntimeVal)
    (mutatePool : LedgerState.State → LedgerState.State)
    (hDist : addrs.Distinct)
    (activeCtrl : state.activeFrames = ctrlFrame :: rest)
    (isCallCtrl : ctrlFrame.isContractCall = true)
    (isCallPool : poolFunc ≠ Auth.creationFrameMarker)
    (idCtrl : ctrlFrame.contract = addrs.controllerId)
    (noPool : LedgerState.reentryDistance (ctrlFrame :: rest) addrs.poolId = none)
    (preservesFrames : ∀ s, (mutatePool s).activeFrames = s.activeFrames)
    (eventsPool : ∀ s, ∃ childEvs, (mutatePool s).events = ⟨s.events.toList ++ childEvs⟩) :
    let poolBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal := fun s =>
      LedgerState.call .prohibited addrs.controllerId ctrlFunc ctrlArgs (pure .void) (mutatePool s)
    let (res, rolledBack) := LedgerState.call .prohibited addrs.poolId poolFunc poolArgs poolBody state
    res = .error (.hostError 2 6) ∧
      rolledBack.store = state.store ∧
      rolledBack.contractTtl = state.contractTtl ∧
      rolledBack.classic = state.classic ∧
      Events.Buffer.contractEvents rolledBack.events = Events.Buffer.contractEvents state.events := by
  have hDiffPC : addrs.poolId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.1.1
  have h := LedgerState.reentry_A_B_A_prohibited_rollback state addrs.controllerId addrs.poolId
    ctrlFrame rest ctrlFunc poolFunc ctrlArgs poolArgs mutatePool activeCtrl isCallCtrl isCallPool
    idCtrl hDiffPC noPool preservesFrames eventsPool
  exact ⟨h.1, h.2.1, h.2.2.1, h.2.2.2.1, h.2.2.2.2.2.2⟩

/-- `Pool → Receiver → Pool` flash-loan callback reentrancy is blocked under `.prohibited` reentry
mode with complete child rollback and `inSuccessfulCall = false` on failed-child events. -/
theorem pool_receiver_pool_reentry_blocked
    (poolId receiverId : Auth.ContractId) (state : LedgerState.State)
    (poolFrame : Auth.Invocation RuntimeVal) (rest : List (Auth.Invocation RuntimeVal))
    (poolFunc recvFunc : String) (poolArgs recvArgs : List RuntimeVal)
    (mutateRecv : LedgerState.State → LedgerState.State)
    (hDistinct : receiverId ≠ poolId)
    (activePool : state.activeFrames = poolFrame :: rest)
    (isCallPool : poolFrame.isContractCall = true)
    (isCallRecv : recvFunc ≠ Auth.creationFrameMarker)
    (idPool : poolFrame.contract = poolId)
    (noRecv : LedgerState.reentryDistance (poolFrame :: rest) receiverId = none)
    (preservesFrames : ∀ s, (mutateRecv s).activeFrames = s.activeFrames)
    (eventsRecv : ∀ s, ∃ childEvs, (mutateRecv s).events = ⟨s.events.toList ++ childEvs⟩) :
    let recvBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal := fun s =>
      LedgerState.call .prohibited poolId poolFunc poolArgs (pure .void) (mutateRecv s)
    let (res, rolledBack) := LedgerState.call .prohibited receiverId recvFunc recvArgs recvBody state
    res = .error (.hostError 2 6) ∧
      rolledBack.store = state.store ∧
      rolledBack.contractTtl = state.contractTtl ∧
      rolledBack.classic = state.classic ∧
      Events.Buffer.contractEvents rolledBack.events = Events.Buffer.contractEvents state.events := by
  have h := LedgerState.reentry_A_B_A_prohibited_rollback state poolId receiverId
    poolFrame rest poolFunc recvFunc poolArgs recvArgs mutateRecv activePool isCallPool isCallRecv
    idPool hDistinct noRecv preservesFrames eventsRecv
  exact ⟨h.1, h.2.1, h.2.2.1, h.2.2.2.1, h.2.2.2.2.2.2⟩

/-- `HostBridge.tryInvokeContract` recovers a child `contractError` while rolling back child
storage/TTL/classic state and marking every child event `inSuccessfulCall = false`. -/
theorem tryInvoke_child_error_recovers_and_marks_events_failed
    (env : EnvState) (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (code : UInt32) (failedState : LedgerState.State) (childEvs : List Events.ContractEvent)
    (allowed : LedgerState.checkReentry .prohibited env.state.activeFrames calleeId = .ok ())
    (bodyFails : body.run (LedgerState.pushAuthFrame ⟨calleeId, func, args⟩ env.state) =
      (.error (.contractError code), failedState))
    (failedEvents : failedState.events = ⟨env.state.events.toList ++ childEvs⟩) :
    let rolledBack := LedgerState.rollbackChild env.state failedState
    HostBridge.tryInvokeContract env calleeId func args body =
      ok (.error (.contract code), { env with state := rolledBack }) ∧
    rolledBack.store = env.state.store ∧
    rolledBack.events.toList = env.state.events.toList ++
      childEvs.map (fun ev => { ev with inSuccessfulCall := false }) ∧
    Events.Buffer.contractEvents rolledBack.events = Events.Buffer.contractEvents env.state.events := by
  have hCall : LedgerState.call .prohibited calleeId func args body env.state =
      (.error (.contractError code), LedgerState.rollbackChild env.state failedState) := by
    simp [LedgerState.call, allowed, bodyFails]
  have hTry := HostBridge.tryInvokeContract_recovers_contractError env calleeId func args body
    code (LedgerState.rollbackChild env.state failedState) hCall
  have hEvRoll : (LedgerState.rollbackChild env.state failedState).events.toList =
      env.state.events.toList ++ childEvs.map (fun ev => { ev with inSuccessfulCall := false }) := by
    simp only [LedgerState.rollbackChild, failedEvents]
    rw [← show env.state.events.toList.length = env.state.events.size by simp]
    exact Events.Buffer.rollback_append env.state.events.toList childEvs
  have hContractEvs : Events.Buffer.contractEvents (LedgerState.rollbackChild env.state failedState).events =
      Events.Buffer.contractEvents env.state.events := by
    simp only [LedgerState.rollbackChild, failedEvents]
    rw [← show env.state.events.toList.length = env.state.events.size by simp]
    exact (Events.Buffer.contractEvents_rollback_append env.state.events.toList childEvs).trans
      (by cases env.state.events; rfl)
  exact ⟨hTry, rfl, hEvRoll, hContractEvs⟩

end ControllerPoolFlows

/-! ## 4. Mock Swap-Aggregator & All Protocol Strategies -/

section Strategies

/-! ### 4.1 Mock Swap-Aggregator (`contracts/swap-aggregator/src/{lib,fees,math}.rs` + `execute/mod.rs`) -/

/-- Exact floor-rounded swap protocol fee matching `contracts/swap-aggregator/src/fees.rs:150`:
`amount_in * fee_bps / BPS`. -/
def swapFeeAmount (amountIn : Int) (feeBps : Nat) : Int :=
  (amountIn * (feeBps : Int)) / BPS

theorem swapFeeAmount_bounds {amountIn : Int} {feeBps : Nat}
    (hNonneg : 0 ≤ amountIn) (hCap : feeBps ≤ SWAP_FEE_CAP) :
    0 ≤ swapFeeAmount amountIn feeBps ∧ swapFeeAmount amountIn feeBps ≤ amountIn := by
  unfold swapFeeAmount BPS SWAP_FEE_CAP at *
  have hBps : (0 : Int) ≤ (feeBps : Int) ∧ (feeBps : Int) ≤ 1000 := by omega
  have hProdNonneg : 0 ≤ amountIn * (feeBps : Int) := Int.mul_nonneg hNonneg hBps.1
  have hProdLe : amountIn * (feeBps : Int) ≤ amountIn * 10000 :=
    Int.mul_le_mul_of_nonneg_left (by omega) hNonneg
  refine ⟨Int.ediv_nonneg hProdNonneg (by decide), ?_⟩
  have hDiv := Int.ediv_le_ediv (by decide : (0 : Int) < 10000) hProdLe
  have hSimp : amountIn * 10000 / 10000 = amountIn := Int.mul_ediv_cancel amountIn (by decide)
  omega

theorem swapFeeAmount_isFloor {amountIn : Int} {feeBps : Nat} :
    FixedPoint.Spec.IsFloor (amountIn * (feeBps : Int)) BPS (swapFeeAmount amountIn feeBps) := by
  unfold FixedPoint.Spec.IsFloor swapFeeAmount BPS
  rw [ite_eq_left (by decide)]
  omega

structure SwapRequest where
  trader : Auth.ContractId
  recipient : Auth.ContractId
  tokenIn : Auth.ContractId
  tokenOut : Auth.ContractId
  amountIn : Int
  minOut : Int
  amountOut : Int
  feeBps : Nat
  prevFeeAccrued : Int

/-- Slippage error code emitted by `MockSwapAggregator` (`Error::SlippageExceeded`). -/
def SWAP_SLIPPAGE_ERR : UInt32 := 1001

/-- Inner Soroban contract body of `MockSwapAggregator.execute_strategy` running under
`addrs.swapAggregatorId`: pulls `amountIn` of `tokenIn` from `trader`, deducts bounded fee
`0 ≤ fee ≤ amountIn` to `feeRecipientId` & persists accrued fees, checks slippage
`amountOut ≥ minOut` (throwing `.contractError 1001` & rolling back if violated), transfers
`amountOut` of `tokenOut` to `recipient`, and emits `"swap"`. -/
def mockSwapAggregatorBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : SwapRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal := do
  let fee := swapFeeAmount req.amountIn req.feeBps
  -- 1. Pull `amountIn` of `tokenIn` from `trader` into `swapAggregatorId`
  nestedSacTransfer baseCtx req.tokenIn (.contract req.trader) (.contract addrs.swapAggregatorId) req.amountIn
  -- 2. Transfer protocol fee `fee` of `tokenIn` to `feeRecipientId` and persist fee ledger
  nestedSacTransfer baseCtx req.tokenIn (.contract addrs.swapAggregatorId) (.contract addrs.feeRecipientId) fee
  nestedStorageSet baseCtx addrs.swapAggregatorId swapFeeCodec req.tokenIn (req.prevFeeAccrued + fee)
  -- 3. Enforce slippage floor (`amountOut ≥ minOut`), rolling back all prior transfers on failure
  let () ← (if req.amountOut < req.minOut then throw (.contractError SWAP_SLIPPAGE_ERR) else pure ())
  -- 4. Transfer `amountOut` of `tokenOut` from `swapAggregatorId` to `recipient`
  nestedSacTransfer baseCtx req.tokenOut (.contract addrs.swapAggregatorId) (.contract req.recipient) req.amountOut
  -- 5. Publish swap event
  nestedEmitEvent addrs.swapAggregatorId [.symbol "swap".toUTF8] (StellarAsset.intValue req.amountOut)
  pure (StellarAsset.intValue req.amountOut)

/-- Invoke `MockSwapAggregator` via `HostBridge.invokeContract` (`.prohibited` reentry). -/
def mockSwapAggregatorExecute (addrs : ProtocolAddrs) (env : EnvState) (req : SwapRequest) :
    Result ((Int × Int) × EnvState) := do
  let () ← requireCond (decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut))
  let res ← HostBridge.invokeContract env addrs.swapAggregatorId "execute_strategy"
    [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut]
    (mockSwapAggregatorBody addrs env.ctx req)
  ok ((swapFeeAmount req.amountIn req.feeBps, req.amountOut), res.2)

theorem okOrPanic_mockSwapAggregatorExecute (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) : OkOrPanic (mockSwapAggregatorExecute addrs env req) :=
  okOrPanic_bind (okOrPanic_requireCond _) fun _ =>
    okOrPanic_bind (okOrPanic_invokeContract _ _ _ _ _) fun _ => Or.inl ⟨_, rfl⟩

/-- When `amountOut < minOut`, `mockSwapAggregatorBody` throws `.contractError 1001` (or an
earlier host error), so `mockSwapAggregatorExecute` fails with `.fail .panic` and `runAtomic`
rolls back completely (zero stranded tokens, zero fee accrual). -/
theorem mockSwapAggregatorExecute_slippage_fails (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hSlip : req.amountOut < req.minOut) :
    mockSwapAggregatorExecute addrs env req = .fail .panic := by
  unfold mockSwapAggregatorExecute
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  -- Show `invokeContract` returns `.fail .panic` whenever `req.amountOut < req.minOut`
  have hInvFail : HostBridge.invokeContract env addrs.swapAggregatorId "execute_strategy"
      [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut]
      (mockSwapAggregatorBody addrs env.ctx req) = .fail .panic := by
    unfold HostBridge.invokeContract HostBridge.liftHost LedgerState.call
    dsimp only
    cases hRe : LedgerState.checkReentry .prohibited env.state.activeFrames addrs.swapAggregatorId with
    | error => simp [Except.map]
    | ok u =>
      cases u
      dsimp only
      cases hRun : (mockSwapAggregatorBody addrs env.ctx req).run
          (LedgerState.pushAuthFrame ⟨addrs.swapAggregatorId, "execute_strategy",
            [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut]⟩ env.state) with
      | mk res childSt =>
        cases res with
        | error e => simp [Except.map]
        | ok val =>
          exfalso
          unfold mockSwapAggregatorBody at hRun
          obtain ⟨⟨⟩, s1, _, hRun⟩ := exceptState_bind_ok hRun
          obtain ⟨⟨⟩, s2, _, hRun⟩ := exceptState_bind_ok hRun
          obtain ⟨⟨⟩, s3, _, hRun⟩ := exceptState_bind_ok hRun
          obtain ⟨⟨⟩, s4, hThrow, _⟩ := exceptState_bind_ok hRun
          rw [ite_eq_left hSlip] at hThrow
          dsimp only [throw, throwThe, MonadExceptOf.throw, ExceptT.run, ExceptT.mk,
            Pure.pure, StateT.pure] at hThrow
          cases (Prod.mk.inj hThrow).1
  simp [hInvFail]

theorem mockSwapAggregator_slippage_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hSlip : req.amountOut < req.minOut) :
    HostBridge.runAtomic (mockSwapAggregatorExecute addrs) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (mockSwapAggregatorExecute_slippage_fails addrs env req hSlip)

theorem mockSwapAggregator_fee_cap_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hOver : req.feeBps > SWAP_FEE_CAP) :
    HostBridge.runAtomic (mockSwapAggregatorExecute addrs) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  have hFalse : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut) = false := by
    simp; omega
  simp [mockSwapAggregatorExecute, hFalse]

/-- Full security specification of `MockSwapAggregator`:
bounded fee `0 ≤ fee ≤ amountIn`, slippage `minOut ≤ amountOut`, exact per-party deltas on
`tokenIn` and `tokenOut`, exact 5-party SAC balance sum conservation on BOTH tokens, persistent
storage isolation, and `"swap"` event (`inSuccessfulCall = true`). -/
theorem mockSwapAggregator_conservation_and_bounds (addrs : ProtocolAddrs)
    (env next : EnvState) (req : SwapRequest) (fee outAmt : Int)
    (hDist : addrs.Distinct)
    (hTokIn : TokenDisjointFromContracts addrs req.tokenIn)
    (hTokOut : TokenDisjointFromContracts addrs req.tokenOut)
    (hTrIn : req.trader ∈ addrs.fiveParties)
    (hRecIn : req.recipient ∈ addrs.fiveParties)
    (hExec : mockSwapAggregatorExecute addrs env req = ok ((fee, outAmt), next)) :
    0 < req.amountIn ∧ 0 < req.minOut ∧ req.minOut ≤ outAmt ∧ outAmt = req.amountOut ∧
    fee = swapFeeAmount req.amountIn req.feeBps ∧
    0 ≤ fee ∧ fee ≤ req.amountIn ∧
    next.ctx = env.ctx ∧
    sumBalances req.tokenIn next.state.store addrs.fiveParties =
      sumBalances req.tokenIn env.state.store addrs.fiveParties ∧
    sumBalances req.tokenOut next.state.store addrs.fiveParties =
      sumBalances req.tokenOut env.state.store addrs.fiveParties ∧
    (req.tokenIn ≠ req.tokenOut → req.trader ≠ addrs.swapAggregatorId →
      req.trader ≠ addrs.feeRecipientId → req.recipient ≠ addrs.swapAggregatorId →
      sacBalOf req.tokenIn next.state.store req.trader =
        sacBalOf req.tokenIn env.state.store req.trader - req.amountIn ∧
      sacBalOf req.tokenIn next.state.store addrs.feeRecipientId =
        sacBalOf req.tokenIn env.state.store addrs.feeRecipientId + fee ∧
      sacBalOf req.tokenOut next.state.store req.recipient =
        sacBalOf req.tokenOut env.state.store req.recipient + req.amountOut) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenIn, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.tokenOut, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.tokenIn⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.swapAggregatorId, [.symbol "swap".toUTF8], StellarAsset.intValue req.amountOut,
        false, true⟩] := by
  unfold mockSwapAggregatorExecute at hExec
  obtain ⟨⟨⟩, hCond, hExec⟩ := result_bind_ok hExec
  have ⟨hPosIn, hPosMin, hCap, hNonnegOut⟩ := of_decide_eq_true (requireCond_eq_ok hCond)
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hExec
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := invokeContract_elim hInv
  unfold mockSwapAggregatorBody at hRun
  obtain ⟨⟨⟩, s1, hT1, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s2, hT2, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s3, hSet, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s4, hSlipCheck, hRun⟩ := exceptState_bind_ok hRun
  have hSlipOk : ¬ req.amountOut < req.minOut := by
    intro hLt
    simp only [hLt, ↓reduceIte, throw, throwThe, MonadExceptOf.throw, ExceptT.run, ExceptT.mk] at hSlipCheck
    cases (Prod.mk.inj hSlipCheck).1
  have hS4Eq : s3 = s4 := by
    simp only [hSlipOk, ↓reduceIte, Pure.pure, ExceptT.pure, ExceptT.run] at hSlipCheck
    exact (Prod.mk.inj hSlipCheck).2
  subst hS4Eq
  obtain ⟨⟨⟩, s5, hT3, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s6, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hS6 : { s5 with events := (Events.publish s5.events addrs.swapAggregatorId [.symbol "swap".toUTF8]
      (StellarAsset.intValue req.amountOut)) } = s6 := (Prod.mk.inj hEv).2
  have hCh : s6 = childSt := (Prod.mk.inj hPure).2
  subst hCh; subst hS6
  obtain ⟨_, hSetSlot⟩ := nestedStorageSet_elim hSet
  have hFeeBnd := swapFeeAmount_bounds (amountIn := req.amountIn) (by omega) hCap
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hSw5 : addrs.swapAggregatorId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hFr5 : addrs.feeRecipientId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hSwNeFr : addrs.swapAggregatorId ≠ addrs.feeRecipientId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.2.1.1
  have hSetPres : ∀ tok, tok ≠ addrs.swapAggregatorId → ∀ p,
      sacBalOf tok s3.store p = sacBalOf tok s2.store p := by
    intro tok hNe p
    apply sacBalOf_eq_of_slot_eq
    apply hSetSlot
    intro hEq; exact hNe (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
  have hSumTokIn : sumBalances req.tokenIn s5.store addrs.fiveParties =
      sumBalances req.tokenIn env.state.store addrs.fiveParties := by
    have hStep3 : sumBalances req.tokenIn s5.store addrs.fiveParties =
        sumBalances req.tokenIn s3.store addrs.fiveParties := by
      by_cases hSameTok : req.tokenIn = req.tokenOut
      · rw [hSameTok]
        exact nestedSacTransfer_conserves_sum hNodup5 hSw5 hRecIn hT3
      · exact sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token hSameTok hT3 p
    rw [hStep3, sumBalances_congr fun p _ => hSetPres req.tokenIn hTokIn.2.2.1 p,
      nestedSacTransfer_conserves_sum hNodup5 hSw5 hFr5 hT2]
    simpa [LedgerState.pushAuthFrame] using nestedSacTransfer_conserves_sum hNodup5 hTrIn hSw5 hT1
  have hSumTokOut : sumBalances req.tokenOut s5.store addrs.fiveParties =
      sumBalances req.tokenOut env.state.store addrs.fiveParties := by
    by_cases hSameTok : req.tokenIn = req.tokenOut
    · rw [← hSameTok]; exact hSumTokIn
    · rw [nestedSacTransfer_conserves_sum hNodup5 hSw5 hRecIn hT3,
        sumBalances_congr fun p _ => hSetPres req.tokenOut hTokOut.2.2.1 p,
        sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token (Ne.symm hSameTok) hT2 p]
      simpa [LedgerState.pushAuthFrame] using
        sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token (Ne.symm hSameTok) hT1 p
  refine ⟨hPosIn, hPosMin, by omega, rfl, rfl, hFeeBnd.1, hFeeBnd.2, rfl,
    hSumTokIn, hSumTokOut, fun hTokNe hTrNeSw hTrNeFr hRecNeSw => ?_,
    fun slot hNT hNIn hNOut hNFee => ?_,
    ⟨s5.events.toList, Events.publish_spec _ _ _ _⟩⟩
  · have hE1 := (nestedSacTransfer_balance_effect hT1).2.2 hTrNeSw
    have hE2 := (nestedSacTransfer_balance_effect hT2).2.2 hSwNeFr
    have hE3 := (nestedSacTransfer_balance_effect hT3).2.2 (Ne.symm hRecNeSw)
    refine ⟨?_, ?_, ?_⟩
    · change sacBalOf req.tokenIn s5.store req.trader = _
      rw [nestedSacTransfer_preserves_other_token hTokNe hT3 req.trader,
        hSetPres req.tokenIn hTokIn.2.2.1 req.trader,
        hE2.2.2 req.trader hTrNeSw hTrNeFr, hE1.1]
      rfl
    · change sacBalOf req.tokenIn s5.store addrs.feeRecipientId = _
      rw [nestedSacTransfer_preserves_other_token hTokNe hT3 addrs.feeRecipientId,
        hSetPres req.tokenIn hTokIn.2.2.1 addrs.feeRecipientId,
        hE2.2.1, hE1.2.2 addrs.feeRecipientId (Ne.symm hTrNeFr) (Ne.symm hSwNeFr)]
      rfl
    · change sacBalOf req.tokenOut s5.store req.recipient = _
      rw [hE3.2.1, hSetPres req.tokenOut hTokOut.2.2.1 req.recipient,
        nestedSacTransfer_preserves_other_token (Ne.symm hTokNe) hT2 req.recipient,
        nestedSacTransfer_preserves_other_token (Ne.symm hTokNe) hT1 req.recipient]
      rfl
  · change s5.store slot = env.state.store slot
    rw [nestedSacTransfer_preserves_non_sac_slots hT3 slot hNT hNOut,
      hSetSlot slot hNFee,
      nestedSacTransfer_preserves_non_sac_slots hT2 slot hNT hNIn,
      nestedSacTransfer_preserves_non_sac_slots hT1 slot hNT hNIn]
    rfl

/-! ### 4.2 Multiply Strategy (`contracts/controller/src/strategies/multiply.rs`) -/

structure MultiplyRequest where
  accountId : Nat
  hubId : Nat
  debtTokenId : Auth.ContractId
  colTokenId : Auth.ContractId
  initialCol : Int
  debtAmount : Int
  strategyFee : Int
  minColOut : Int
  swappedColOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  debtMarket : PoolMarketState
  colMarket : PoolMarketState
  account : AccountPositionState

def multiplyFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : MultiplyRequest) :
    Result ((AccountPositionState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (req.debtTokenId ≠ req.colTokenId ∧ 0 ≤ req.initialCol ∧
    0 < req.debtAmount ∧ 0 ≤ req.strategyFee ∧ req.strategyFee < req.debtAmount))
  let borrowedNet := req.debtAmount - req.strategyFee
  let () ← requireCond (decide (borrowedNet ≤ req.debtMarket.cash))
  -- 1. Optional initial collateral payment from caller into controller
  let e2 ← sacTransferOn e1 req.colTokenId caller (.contract addrs.controllerId) req.initialCol
  -- 2. Borrow debt into controller via Pool `create_strategy` (strategy fee kept as pool revenue)
  let nextDebtMarket : PoolMarketState :=
    { req.debtMarket with
      cash := req.debtMarket.cash - borrowedNet
      totalBorrowed := req.debtMarket.totalBorrowed + req.debtAmount
      revenue := req.debtMarket.revenue + req.strategyFee }
  let e3 ← invokeTransferWriteEmit e2 addrs.poolId "create_strategy"
    [StellarAsset.intValue req.debtAmount]
    req.debtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) borrowedNet
    poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ nextDebtMarket
    "pool_strategy_borrow" (StellarAsset.intValue borrowedNet)
  -- 3. Authorize SwapAggregator to pull `borrowedNet` of `debtTokenId` from controller & swap
  let e4 ← addInvokerTransferGrant e3 req.debtTokenId (.contract addrs.controllerId)
    (.contract addrs.swapAggregatorId) borrowedNet
  let swapReq : SwapRequest :=
    { trader := addrs.controllerId
      recipient := addrs.controllerId
      tokenIn := req.debtTokenId
      tokenOut := req.colTokenId
      amountIn := borrowedNet
      minOut := req.minColOut
      amountOut := req.swappedColOut
      feeBps := req.swapFeeBps
      prevFeeAccrued := req.prevSwapFeeAccrued }
  let ((swapFee, colOut), e5) ← mockSwapAggregatorExecute addrs e4 swapReq
  -- 4. Deposit `initialCol + colOut` of `colTokenId` from controller into pool
  let totalCol := req.initialCol + colOut
  let e6 ← sacTransferOn e5 req.colTokenId (.contract addrs.controllerId) (.contract addrs.poolId) totalCol
  let nextColMarket : PoolMarketState :=
    { req.colMarket with
      cash := req.colMarket.cash + totalCol
      totalSupplied := req.colMarket.totalSupplied + totalCol }
  let e7 ← invokeWriteEmit e6 addrs.poolId "supply"
    [StellarAsset.intValue totalCol]
    poolMarketCodec ⟨req.hubId, req.colTokenId⟩ nextColMarket
    "pool_supply" (StellarAsset.intValue totalCol)
  -- 5. Update account & enforce post-operation HF/LTV solvency
  let nextAccount : AccountPositionState :=
    { req.account with
      collateral := req.account.collateral + totalCol
      debt := req.account.debt + req.debtAmount }
  let () ← requireCond nextAccount.isHealthyLtv
  let e8 ← storageSetOn e7 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e9 ← emitEventOn e8 addrs.controllerId [.symbol "multiply".toUTF8]
    (StellarAsset.intValue totalCol)
  ok ((nextAccount, swapFee, totalCol), e9)

theorem multiplyFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : MultiplyRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (multiplyFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [multiplyFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem multiplyFlow_slippage_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : MultiplyRequest)
    (hSlip : req.swappedColOut < req.minColOut) :
    HostBridge.runAtomic (multiplyFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold multiplyFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e2
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e3
  apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _); intro e4
  dsimp only
  rw [mockSwapAggregatorExecute_slippage_fails addrs e4 _ hSlip]
  simp

-- Helper: `mockSwapAggregatorExecute` either returns `(swapFeeAmount ..., req.amountOut, e)` or traps.
theorem okOrPanic_mockSwapAggregator_exact (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) :
    (∃ e, mockSwapAggregatorExecute addrs env req =
      ok ((swapFeeAmount req.amountIn req.feeBps, req.amountOut), e)) ∨
    mockSwapAggregatorExecute addrs env req = fail .panic := by
  unfold mockSwapAggregatorExecute
  by_cases hB : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut) = true
  · simp only [hB, requireCond_true, bind_ok]
    rcases okOrPanic_invokeContract env addrs.swapAggregatorId "execute_strategy"
      [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut]
      (mockSwapAggregatorBody addrs env.ctx req) with ⟨r, hInv⟩ | hInv
    · left; exact ⟨r.2, by simp [hInv]⟩
    · right; simp [hInv]
  · have hF : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut) = false := by
      cases h : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut) <;> simp_all
    right; simp [hF]

theorem multiplyFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : MultiplyRequest)
    (hUnhealthy : ({ req.account with
        collateral := req.account.collateral + (req.initialCol + req.swappedColOut),
        debt := req.account.debt + req.debtAmount } : AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (multiplyFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold multiplyFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e2
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e3
  apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _); intro e4
  dsimp only
  rcases okOrPanic_mockSwapAggregator_exact addrs e4 _ with ⟨e5, hSwap⟩ | hSwap
  · rw [hSwap]; simp only [bind_ok]
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e6
    apply okOrPanic_bind_fail_panic (okOrPanic_invokeWriteEmit _ _ _ _ _ _ _ _ _); intro e7
    simp [hUnhealthy]
  · rw [hSwap]; simp

/-- Multiply strategy security theorem:
- 5-party SAC conservation on BOTH `debtTokenId` and `colTokenId`,
- **Zero stranded tokens** left in `controllerId` on BOTH `debtTokenId` and `colTokenId`,
- Bounded swap fee `0 ≤ swapFee ≤ borrowedNet` and slippage `minColOut ≤ swappedColOut`,
- Post-operation health (`aOut.isHealthyLtv = true`),
- Cross-contract persistent storage isolation and `"multiply"` event (`inSuccessfulCall = true`). -/
theorem multiplyFlow_conservation_no_stranded_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : MultiplyRequest)
    (aOut : AccountPositionState) (swapFee totalCol : Int)
    (hDist : addrs.Distinct)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hFlow : multiplyFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, swapFee, totalCol), next)) :
    aOut.isHealthyLtv = true ∧
    0 ≤ swapFee ∧ swapFee ≤ req.debtAmount - req.strategyFee ∧
    req.minColOut ≤ req.swappedColOut ∧
    totalCol = req.initialCol + req.swappedColOut ∧
    sumBalances req.debtTokenId next.state.store addrs.fiveParties =
      sumBalances req.debtTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.colTokenId next.state.store addrs.fiveParties =
      sumBalances req.colTokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId =
      sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.colTokenId next.state.store addrs.controllerId =
      sacBalOf req.colTokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.debtTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.colTokenId⟩⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.debtTokenId⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "multiply".toUTF8], StellarAsset.intValue totalCol,
        false, true⟩] := by
  unfold multiplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, hNonnegInit, hPosDebt, hNonnegFee, hFeeLt⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, hC2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, co⟩, e5⟩, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hH, hFlow⟩ := result_bind_ok hFlow
  have hHealthy := requireCond_eq_ok hH
  obtain ⟨e8, h8, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, h9, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hDiffUC : addrs.userId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.1.2.1
  have hDiffPC : addrs.poolId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.1.1
  have hDiffCSw : addrs.controllerId ≠ addrs.swapAggregatorId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.1.1
  have hDiffCFr : addrs.controllerId ≠ addrs.feeRecipientId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.1.2.1
  obtain ⟨_, _, _, h3Diff, h3Sum, h3Other, h3Slot, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h3
  obtain ⟨_, h4Store, _⟩ := addInvokerTransferGrant_ok h4
  obtain ⟨_, _, hSlip, rfl, _, hSfGe, hSfLe, _, h5SumIn, h5SumOut, h5Deltas, h5Slot, _⟩ :=
    mockSwapAggregator_conservation_and_bounds addrs e4 e5 _ sf co hDist hDebtTok hColTok hC5 hC5 h5
  obtain ⟨_, h7Slot, h7Tok, _⟩ := invokeWriteEmit_spec h7
  obtain ⟨e9', h9Eq, _, h9Store, h9Ev⟩ := emitEventOn_spec e8 addrs.controllerId
    [.symbol "multiply".toUTF8] (StellarAsset.intValue (req.initialCol + req.swappedColOut))
  rw [h9Eq] at h9; simp only [ok.injEq] at h9; subst e9'
  have h5D := h5Deltas hTokNe hDiffCSw hDiffCFr hDiffCSw
  dsimp only at h5D
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 hDiffUC
  have h6Eff := (sacTransferOn_balance_effect h6).2.2 (Ne.symm hDiffPC)
  refine ⟨hHealthy, hSfGe, hSfLe, hSlip, rfl, ?_, ?_, ?_, ?_,
    fun slot hNT hND hNC hNP1 hNP2 hNSw hNCtrl => ?_,
    ⟨e8.state.events.toList, h9Ev⟩⟩
  · -- Debt token 5-party conservation
    rw [h9Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hDebtTok.2.1) h8 p,
      sumBalances_congr fun p _ => h7Tok req.debtTokenId hDebtTok.1 p,
      sacTransferOn_preserves_other_token_sum hTokNe h6,
      h5SumIn, h4Store,
      h3Sum addrs.fiveParties hNodup5 hP5 hC5,
      sacTransferOn_preserves_other_token_sum hTokNe h2,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
  · -- Collateral token 5-party conservation
    rw [h9Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hColTok.2.1) h8 p,
      sumBalances_congr fun p _ => h7Tok req.colTokenId hColTok.1 p,
      sacTransferOn_conserves_sum hNodup5 hC5 hP5 h6,
      h5SumOut, h4Store,
      sumBalances_congr fun p _ => h3Other req.colTokenId (Ne.symm hTokNe) hColTok.1 p,
      sacTransferOn_conserves_sum hNodup5 hU5 hC5 h2,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]
  · -- Zero stranded debtToken in controllerId
    rw [h9Store,
      storageSetOn_preserves_sacBal (Ne.symm hDebtTok.2.1) h8 addrs.controllerId,
      h7Tok req.debtTokenId hDebtTok.1 addrs.controllerId,
      sacTransferOn_preserves_other_token hTokNe h6 addrs.controllerId,
      h5D.1, h4Store, (h3Diff hDiffPC).2.1,
      sacTransferOn_preserves_other_token hTokNe h2 addrs.controllerId,
      requireAuth_preserves_sacBal h1]
    omega
  · -- Zero stranded colToken in controllerId
    rw [h9Store,
      storageSetOn_preserves_sacBal (Ne.symm hColTok.2.1) h8 addrs.controllerId,
      h7Tok req.colTokenId hColTok.1 addrs.controllerId,
      h6Eff.1, h5D.2.2, h4Store,
      h3Other req.colTokenId (Ne.symm hTokNe) hColTok.1 addrs.controllerId,
      h2Eff.2.1, requireAuth_preserves_sacBal h1]
    dsimp only; omega
  · -- Persistent storage isolation
    rw [h9Store, storageSetOn_preserves_other_slots h8 slot hNCtrl,
      h7Slot slot hNP2, sacTransferOn_preserves_non_sac_slots h6 slot hNT hNC,
      h5Slot slot hNT hND hNC hNSw, h4Store,
      h3Slot slot hNT hND hNP1, sacTransferOn_preserves_non_sac_slots h2 slot hNT hNC]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 4.3 Repay Debt with Collateral Strategy (`contracts/controller/src/strategies/repay_debt_with_collateral.rs`) -/

structure RepayWithCollateralRequest where
  accountId : Nat
  hubId : Nat
  colTokenId : Auth.ContractId
  debtTokenId : Auth.ContractId
  colAmount : Int
  minDebtOut : Int
  swappedDebtOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  colMarket : PoolMarketState
  debtMarket : PoolMarketState
  account : AccountPositionState

def repayWithCollateralFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : RepayWithCollateralRequest) :
    Result ((AccountPositionState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (req.colTokenId ≠ req.debtTokenId ∧ 0 < req.colAmount ∧
    req.colAmount ≤ req.account.collateral ∧ req.colAmount ≤ req.colMarket.cash ∧ 0 < req.account.debt))
  -- 1. Withdraw collateral from pool into controller custody
  let nextColMarket : PoolMarketState :=
    { req.colMarket with
      cash := req.colMarket.cash - req.colAmount
      totalSupplied := req.colMarket.totalSupplied - req.colAmount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw"
    [StellarAsset.intValue req.colAmount]
    req.colTokenId (.contract addrs.poolId) (.contract addrs.controllerId) req.colAmount
    poolMarketCodec ⟨req.hubId, req.colTokenId⟩ nextColMarket
    "pool_withdraw" (StellarAsset.intValue req.colAmount)
  -- 2. Authorize & invoke MockSwapAggregator (`colTokenId → debtTokenId`)
  let e3 ← addInvokerTransferGrant e2 req.colTokenId (.contract addrs.controllerId)
    (.contract addrs.swapAggregatorId) req.colAmount
  let swapReq : SwapRequest :=
    { trader := addrs.controllerId
      recipient := addrs.controllerId
      tokenIn := req.colTokenId
      tokenOut := req.debtTokenId
      amountIn := req.colAmount
      minOut := req.minDebtOut
      amountOut := req.swappedDebtOut
      feeBps := req.swapFeeBps
      prevFeeAccrued := req.prevSwapFeeAccrued }
  let ((swapFee, debtOut), e4) ← mockSwapAggregatorExecute addrs e3 swapReq
  -- 3. Transfer `debtOut` from controller to pool, repay debt & refund excess back to caller
  let netRepay := min debtOut req.account.debt
  let excess := debtOut - netRepay
  let e5 ← sacTransferOn e4 req.debtTokenId (.contract addrs.controllerId) (.contract addrs.poolId) debtOut
  let nextDebtMarket : PoolMarketState :=
    { req.debtMarket with
      cash := req.debtMarket.cash + netRepay
      totalBorrowed := req.debtMarket.totalBorrowed - netRepay }
  let e6 ← invokeTransferWriteEmit e5 addrs.poolId "repay"
    [StellarAsset.intValue debtOut]
    req.debtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) excess
    poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ nextDebtMarket
    "pool_repay" (StellarAsset.intValue netRepay)
  let e7 ← sacTransferOn e6 req.debtTokenId (.contract addrs.controllerId) caller excess
  -- 4. Update account & enforce post-operation HF/LTV solvency
  let nextAccount : AccountPositionState :=
    { req.account with
      collateral := req.account.collateral - req.colAmount
      debt := req.account.debt - netRepay }
  let () ← requireCond nextAccount.isHealthyLtv
  let e8 ← storageSetOn e7 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e9 ← emitEventOn e8 addrs.controllerId [.symbol "repay_with_collateral".toUTF8]
    (StellarAsset.intValue netRepay)
  ok ((nextAccount, swapFee, excess), e9)

theorem repayWithCollateralFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : RepayWithCollateralRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (repayWithCollateralFlow addrs (.account caller)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [repayWithCollateralFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem repayWithCollateralFlow_slippage_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralRequest)
    (hSlip : req.swappedDebtOut < req.minDebtOut) :
    HostBridge.runAtomic (repayWithCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold repayWithCollateralFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
  apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _); intro e3
  dsimp only
  rw [mockSwapAggregatorExecute_slippage_fails addrs e3 _ hSlip]
  simp

theorem repayWithCollateralFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralRequest)
    (hUnhealthy : ({ req.account with
        collateral := req.account.collateral - req.colAmount,
        debt := req.account.debt - min req.swappedDebtOut req.account.debt } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (repayWithCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold repayWithCollateralFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
  apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _); intro e3
  dsimp only
  rcases okOrPanic_mockSwapAggregator_exact addrs e3 _ with ⟨e4, hSwap⟩ | hSwap
  · rw [hSwap]; simp only [bind_ok]
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e5
    apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e6
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e7
    simp [hUnhealthy]
  · rw [hSwap]; simp

theorem repayWithCollateralFlow_conservation_no_stranded_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : RepayWithCollateralRequest)
    (aOut : AccountPositionState) (swapFee excess : Int)
    (hDist : addrs.Distinct)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hFlow : repayWithCollateralFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, swapFee, excess), next)) :
    aOut.isHealthyLtv = true ∧
    0 ≤ swapFee ∧ swapFee ≤ req.colAmount ∧
    req.minDebtOut ≤ req.swappedDebtOut ∧
    0 ≤ excess ∧ min req.swappedDebtOut req.account.debt + excess = req.swappedDebtOut ∧
    sumBalances req.colTokenId next.state.store addrs.fiveParties =
      sumBalances req.colTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.debtTokenId next.state.store addrs.fiveParties =
      sumBalances req.debtTokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.colTokenId next.state.store addrs.controllerId =
      sacBalOf req.colTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId =
      sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.debtTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.colTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.colTokenId⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "repay_with_collateral".toUTF8],
        StellarAsset.intValue (min req.swappedDebtOut req.account.debt), false, true⟩] := by
  unfold repayWithCollateralFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, hPosCol, hLeCol, hLeCash, hPosDebt⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, dOut⟩, e4⟩, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hH, hFlow⟩ := result_bind_ok hFlow
  have hHealthy := requireCond_eq_ok hH
  obtain ⟨e8, h8, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, h9, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hDiffUC : addrs.userId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.1.2.1
  have hDiffPC : addrs.poolId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.1.1
  have hDiffCSw : addrs.controllerId ≠ addrs.swapAggregatorId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.1.1
  have hDiffCFr : addrs.controllerId ≠ addrs.feeRecipientId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.1.2.1
  obtain ⟨_, _, _, h2Diff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hColTok.1 h2
  obtain ⟨_, h3Store, _⟩ := addInvokerTransferGrant_ok h3
  obtain ⟨_, _, hSlip, rfl, _, hSfGe, hSfLe, _, h4SumIn, h4SumOut, h4Deltas, h4Slot, _⟩ :=
    mockSwapAggregator_conservation_and_bounds addrs e3 e4 _ sf dOut hDist hColTok hDebtTok hC5 hC5 h4
  obtain ⟨_, _, _, h6Diff, h6Sum, h6Other, h6Slot, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h6
  obtain ⟨e9', h9Eq, _, h9Store, h9Ev⟩ := emitEventOn_spec e8 addrs.controllerId
    [.symbol "repay_with_collateral".toUTF8] (StellarAsset.intValue (min req.swappedDebtOut req.account.debt))
  rw [h9Eq] at h9; simp only [ok.injEq] at h9; subst e9'
  have h4D := h4Deltas hTokNe hDiffCSw hDiffCFr hDiffCSw
  dsimp only at h4D
  have h5Eff := (sacTransferOn_balance_effect h5).2.2 (Ne.symm hDiffPC)
  have h7Eff := (sacTransferOn_balance_effect h7).2.2 (Ne.symm hDiffUC)
  refine ⟨hHealthy, hSfGe, hSfLe, hSlip, by dsimp only; omega, by dsimp only; omega, ?_, ?_, ?_, ?_,
    fun slot hNT hNC hND hNP1 hNP2 hNSw hNCtrl => ?_,
    ⟨e8.state.events.toList, h9Ev⟩⟩
  · -- Collateral token 5-party conservation
    rw [h9Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hColTok.2.1) h8 p,
      sacTransferOn_preserves_other_token_sum hTokNe h7,
      sumBalances_congr fun p _ => h6Other req.colTokenId hTokNe hColTok.1 p,
      sacTransferOn_preserves_other_token_sum hTokNe h5,
      h4SumIn, h3Store,
      h2Sum addrs.fiveParties hNodup5 hP5 hC5,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]
  · -- Debt token 5-party conservation
    rw [h9Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hDebtTok.2.1) h8 p,
      sacTransferOn_conserves_sum hNodup5 hC5 hU5 h7,
      h6Sum addrs.fiveParties hNodup5 hP5 hC5,
      sacTransferOn_conserves_sum hNodup5 hC5 hP5 h5,
      h4SumOut, h3Store,
      sumBalances_congr fun p _ => h2Other req.debtTokenId (Ne.symm hTokNe) hDebtTok.1 p,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
  · -- Zero stranded colToken in controllerId
    rw [h9Store,
      storageSetOn_preserves_sacBal (Ne.symm hColTok.2.1) h8 addrs.controllerId,
      sacTransferOn_preserves_other_token hTokNe h7 addrs.controllerId,
      h6Other req.colTokenId hTokNe hColTok.1 addrs.controllerId,
      sacTransferOn_preserves_other_token hTokNe h5 addrs.controllerId,
      h4D.1, h3Store, (h2Diff hDiffPC).2.1, requireAuth_preserves_sacBal h1]
    omega
  · -- Zero stranded debtToken in controllerId
    rw [h9Store,
      storageSetOn_preserves_sacBal (Ne.symm hDebtTok.2.1) h8 addrs.controllerId,
      h7Eff.1, (h6Diff hDiffPC).2.1, h5Eff.1, h4D.2.2, h3Store,
      h2Other req.debtTokenId (Ne.symm hTokNe) hDebtTok.1 addrs.controllerId,
      requireAuth_preserves_sacBal h1]
    dsimp only; omega
  · -- Persistent storage isolation
    rw [h9Store, storageSetOn_preserves_other_slots h8 slot hNCtrl,
      sacTransferOn_preserves_non_sac_slots h7 slot hNT hND,
      h6Slot slot hNT hND hNP2, sacTransferOn_preserves_non_sac_slots h5 slot hNT hND,
      h4Slot slot hNT hNC hND hNSw, h3Store, h2Slot slot hNT hNC hNP1]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 4.4 Swap Collateral Strategy (`contracts/controller/src/strategies/swap_collateral.rs`) -/

structure SwapCollateralRequest where
  accountId : Nat
  hubId : Nat
  oldColTokenId : Auth.ContractId
  newColTokenId : Auth.ContractId
  fromAmount : Int
  minNewColOut : Int
  swappedNewColOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  oldColMarket : PoolMarketState
  newColMarket : PoolMarketState
  account : AccountPositionState

def swapCollateralFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapCollateralRequest) :
    Result ((AccountPositionState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (req.oldColTokenId ≠ req.newColTokenId ∧ 0 < req.fromAmount ∧
    req.fromAmount ≤ req.account.collateral ∧ req.fromAmount ≤ req.oldColMarket.cash))
  -- 1. Withdraw old collateral from pool into controller custody
  let nextOldMarket : PoolMarketState :=
    { req.oldColMarket with
      cash := req.oldColMarket.cash - req.fromAmount
      totalSupplied := req.oldColMarket.totalSupplied - req.fromAmount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw"
    [StellarAsset.intValue req.fromAmount]
    req.oldColTokenId (.contract addrs.poolId) (.contract addrs.controllerId) req.fromAmount
    poolMarketCodec ⟨req.hubId, req.oldColTokenId⟩ nextOldMarket
    "pool_withdraw" (StellarAsset.intValue req.fromAmount)
  -- 2. Authorize & invoke MockSwapAggregator (`oldColTokenId → newColTokenId`)
  let e3 ← addInvokerTransferGrant e2 req.oldColTokenId (.contract addrs.controllerId)
    (.contract addrs.swapAggregatorId) req.fromAmount
  let swapReq : SwapRequest :=
    { trader := addrs.controllerId
      recipient := addrs.controllerId
      tokenIn := req.oldColTokenId
      tokenOut := req.newColTokenId
      amountIn := req.fromAmount
      minOut := req.minNewColOut
      amountOut := req.swappedNewColOut
      feeBps := req.swapFeeBps
      prevFeeAccrued := req.prevSwapFeeAccrued }
  let ((swapFee, newColOut), e4) ← mockSwapAggregatorExecute addrs e3 swapReq
  -- 3. Supply `newColOut` of `newColTokenId` from controller into pool
  let e5 ← sacTransferOn e4 req.newColTokenId (.contract addrs.controllerId) (.contract addrs.poolId) newColOut
  let nextNewMarket : PoolMarketState :=
    { req.newColMarket with
      cash := req.newColMarket.cash + newColOut
      totalSupplied := req.newColMarket.totalSupplied + newColOut }
  let e6 ← invokeWriteEmit e5 addrs.poolId "supply"
    [StellarAsset.intValue newColOut]
    poolMarketCodec ⟨req.hubId, req.newColTokenId⟩ nextNewMarket
    "pool_supply" (StellarAsset.intValue newColOut)
  -- 4. Update account & enforce post-operation HF/LTV solvency
  let nextAccount : AccountPositionState :=
    { req.account with
      collateral := req.account.collateral - req.fromAmount
      collateralAlt := req.account.collateralAlt + newColOut }
  let () ← requireCond nextAccount.isHealthyLtv
  let e7 ← storageSetOn e6 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e8 ← emitEventOn e7 addrs.controllerId [.symbol "swap_collateral".toUTF8]
    (StellarAsset.intValue newColOut)
  ok ((nextAccount, swapFee, newColOut), e8)

theorem swapCollateralFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : SwapCollateralRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (swapCollateralFlow addrs (.account caller)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [swapCollateralFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem swapCollateralFlow_slippage_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : SwapCollateralRequest)
    (hSlip : req.swappedNewColOut < req.minNewColOut) :
    HostBridge.runAtomic (swapCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold swapCollateralFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
  apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _); intro e3
  dsimp only
  rw [mockSwapAggregatorExecute_slippage_fails addrs e3 _ hSlip]
  simp

theorem swapCollateralFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : SwapCollateralRequest)
    (hUnhealthy : ({ req.account with
        collateral := req.account.collateral - req.fromAmount,
        collateralAlt := req.account.collateralAlt + req.swappedNewColOut } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (swapCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold swapCollateralFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
  apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _); intro e3
  dsimp only
  rcases okOrPanic_mockSwapAggregator_exact addrs e3 _ with ⟨e4, hSwap⟩ | hSwap
  · rw [hSwap]; simp only [bind_ok]
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e5
    apply okOrPanic_bind_fail_panic (okOrPanic_invokeWriteEmit _ _ _ _ _ _ _ _ _); intro e6
    simp [hUnhealthy]
  · rw [hSwap]; simp

theorem swapCollateralFlow_conservation_no_stranded_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : SwapCollateralRequest)
    (aOut : AccountPositionState) (swapFee newColOut : Int)
    (hDist : addrs.Distinct)
    (hOldTok : TokenDisjointFromContracts addrs req.oldColTokenId)
    (hNewTok : TokenDisjointFromContracts addrs req.newColTokenId)
    (hFlow : swapCollateralFlow addrs caller env req = ok ((aOut, swapFee, newColOut), next)) :
    aOut.isHealthyLtv = true ∧
    0 ≤ swapFee ∧ swapFee ≤ req.fromAmount ∧
    req.minNewColOut ≤ newColOut ∧ newColOut = req.swappedNewColOut ∧
    sumBalances req.oldColTokenId next.state.store addrs.fiveParties =
      sumBalances req.oldColTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.newColTokenId next.state.store addrs.fiveParties =
      sumBalances req.newColTokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.oldColTokenId next.state.store addrs.controllerId =
      sacBalOf req.oldColTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.newColTokenId next.state.store addrs.controllerId =
      sacBalOf req.newColTokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.oldColTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.newColTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.oldColTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.newColTokenId⟩⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.oldColTokenId⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "swap_collateral".toUTF8],
        StellarAsset.intValue newColOut, false, true⟩] := by
  unfold swapCollateralFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, hPosFrom, hLeCol, hLeCash⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, nOut⟩, e4⟩, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hH, hFlow⟩ := result_bind_ok hFlow
  have hHealthy := requireCond_eq_ok hH
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, h8, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hDiffPC : addrs.poolId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.1.1
  have hDiffCSw : addrs.controllerId ≠ addrs.swapAggregatorId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.1.1
  have hDiffCFr : addrs.controllerId ≠ addrs.feeRecipientId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.1.2.1
  obtain ⟨_, _, _, h2Diff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hOldTok.1 h2
  obtain ⟨_, h3Store, _⟩ := addInvokerTransferGrant_ok h3
  obtain ⟨_, _, hSlip, rfl, _, hSfGe, hSfLe, _, h4SumIn, h4SumOut, h4Deltas, h4Slot, _⟩ :=
    mockSwapAggregator_conservation_and_bounds addrs e3 e4 _ sf nOut hDist hOldTok hNewTok hC5 hC5 h4
  obtain ⟨_, h6Slot, h6Tok, _⟩ := invokeWriteEmit_spec h6
  obtain ⟨e8', h8Eq, _, h8Store, h8Ev⟩ := emitEventOn_spec e7 addrs.controllerId
    [.symbol "swap_collateral".toUTF8] (StellarAsset.intValue req.swappedNewColOut)
  rw [h8Eq] at h8; simp only [ok.injEq] at h8; subst e8'
  have h4D := h4Deltas hTokNe hDiffCSw hDiffCFr hDiffCSw
  dsimp only at h4D
  have h5Eff := (sacTransferOn_balance_effect h5).2.2 (Ne.symm hDiffPC)
  refine ⟨hHealthy, hSfGe, hSfLe, hSlip, rfl, ?_, ?_, ?_, ?_,
    fun slot hNT hNOld hNNew hNP1 hNP2 hNSw hNCtrl => ?_,
    ⟨e7.state.events.toList, h8Ev⟩⟩
  · rw [h8Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hOldTok.2.1) h7 p,
      sumBalances_congr fun p _ => h6Tok req.oldColTokenId hOldTok.1 p,
      sacTransferOn_preserves_other_token_sum hTokNe h5,
      h4SumIn, h3Store,
      h2Sum addrs.fiveParties hNodup5 hP5 hC5,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.oldColTokenId p]
  · rw [h8Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hNewTok.2.1) h7 p,
      sumBalances_congr fun p _ => h6Tok req.newColTokenId hNewTok.1 p,
      sacTransferOn_conserves_sum hNodup5 hC5 hP5 h5,
      h4SumOut, h3Store,
      sumBalances_congr fun p _ => h2Other req.newColTokenId (Ne.symm hTokNe) hNewTok.1 p,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.newColTokenId p]
  · rw [h8Store,
      storageSetOn_preserves_sacBal (Ne.symm hOldTok.2.1) h7 addrs.controllerId,
      h6Tok req.oldColTokenId hOldTok.1 addrs.controllerId,
      sacTransferOn_preserves_other_token hTokNe h5 addrs.controllerId,
      h4D.1, h3Store, (h2Diff hDiffPC).2.1, requireAuth_preserves_sacBal h1]
    omega
  · rw [h8Store,
      storageSetOn_preserves_sacBal (Ne.symm hNewTok.2.1) h7 addrs.controllerId,
      h6Tok req.newColTokenId hNewTok.1 addrs.controllerId,
      h5Eff.1, h4D.2.2, h3Store,
      h2Other req.newColTokenId (Ne.symm hTokNe) hNewTok.1 addrs.controllerId,
      requireAuth_preserves_sacBal h1]
    dsimp only; omega
  · rw [h8Store, storageSetOn_preserves_other_slots h7 slot hNCtrl,
      h6Slot slot hNP2, sacTransferOn_preserves_non_sac_slots h5 slot hNT hNNew,
      h4Slot slot hNT hNOld hNNew hNSw, h3Store, h2Slot slot hNT hNOld hNP1]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 4.5 Swap Debt Strategy (`contracts/controller/src/strategies/swap_debt.rs`) -/

structure SwapDebtRequest where
  accountId : Nat
  hubId : Nat
  oldDebtTokenId : Auth.ContractId
  newDebtTokenId : Auth.ContractId
  newDebtAmount : Int
  strategyFee : Int
  minOldDebtOut : Int
  swappedOldDebtOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  oldDebtMarket : PoolMarketState
  newDebtMarket : PoolMarketState
  account : AccountPositionState

def swapDebtFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapDebtRequest) :
    Result ((AccountPositionState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (req.oldDebtTokenId ≠ req.newDebtTokenId ∧ 0 < req.newDebtAmount ∧
    0 ≤ req.strategyFee ∧ req.strategyFee < req.newDebtAmount ∧ 0 < req.account.debt))
  let borrowedNet := req.newDebtAmount - req.strategyFee
  let () ← requireCond (decide (borrowedNet ≤ req.newDebtMarket.cash))
  -- 1. Borrow new debt into controller via Pool `create_strategy`
  let nextNewDebtMarket : PoolMarketState :=
    { req.newDebtMarket with
      cash := req.newDebtMarket.cash - borrowedNet
      totalBorrowed := req.newDebtMarket.totalBorrowed + req.newDebtAmount
      revenue := req.newDebtMarket.revenue + req.strategyFee }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "create_strategy"
    [StellarAsset.intValue req.newDebtAmount]
    req.newDebtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) borrowedNet
    poolMarketCodec ⟨req.hubId, req.newDebtTokenId⟩ nextNewDebtMarket
    "pool_strategy_borrow" (StellarAsset.intValue borrowedNet)
  -- 2. Authorize & invoke MockSwapAggregator (`newDebtTokenId → oldDebtTokenId`)
  let e3 ← addInvokerTransferGrant e2 req.newDebtTokenId (.contract addrs.controllerId)
    (.contract addrs.swapAggregatorId) borrowedNet
  let swapReq : SwapRequest :=
    { trader := addrs.controllerId
      recipient := addrs.controllerId
      tokenIn := req.newDebtTokenId
      tokenOut := req.oldDebtTokenId
      amountIn := borrowedNet
      minOut := req.minOldDebtOut
      amountOut := req.swappedOldDebtOut
      feeBps := req.swapFeeBps
      prevFeeAccrued := req.prevSwapFeeAccrued }
  let ((swapFee, repayOut), e4) ← mockSwapAggregatorExecute addrs e3 swapReq
  -- 3. Repay old debt from controller & forward overpayment excess to caller
  let netRepay := min repayOut req.account.debt
  let excess := repayOut - netRepay
  let e5 ← sacTransferOn e4 req.oldDebtTokenId (.contract addrs.controllerId) (.contract addrs.poolId) repayOut
  let nextOldDebtMarket : PoolMarketState :=
    { req.oldDebtMarket with
      cash := req.oldDebtMarket.cash + netRepay
      totalBorrowed := req.oldDebtMarket.totalBorrowed - netRepay }
  let e6 ← invokeTransferWriteEmit e5 addrs.poolId "repay"
    [StellarAsset.intValue repayOut]
    req.oldDebtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) excess
    poolMarketCodec ⟨req.hubId, req.oldDebtTokenId⟩ nextOldDebtMarket
    "pool_repay" (StellarAsset.intValue netRepay)
  let e7 ← sacTransferOn e6 req.oldDebtTokenId (.contract addrs.controllerId) caller excess
  -- 4. Update account & enforce post-operation HF/LTV solvency
  let nextAccount : AccountPositionState :=
    { req.account with
      debt := req.account.debt - netRepay
      debtAlt := req.account.debtAlt + req.newDebtAmount }
  let () ← requireCond nextAccount.isHealthyLtv
  let e8 ← storageSetOn e7 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e9 ← emitEventOn e8 addrs.controllerId [.symbol "swap_debt".toUTF8]
    (StellarAsset.intValue netRepay)
  ok ((nextAccount, swapFee, excess), e9)

theorem swapDebtFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : SwapDebtRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (swapDebtFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [swapDebtFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem swapDebtFlow_slippage_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : SwapDebtRequest)
    (hSlip : req.swappedOldDebtOut < req.minOldDebtOut) :
    HostBridge.runAtomic (swapDebtFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold swapDebtFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
  apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _); intro e3
  dsimp only
  rw [mockSwapAggregatorExecute_slippage_fails addrs e3 _ hSlip]
  simp

theorem swapDebtFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : SwapDebtRequest)
    (hUnhealthy : ({ req.account with
        debt := req.account.debt - min req.swappedOldDebtOut req.account.debt,
        debtAlt := req.account.debtAlt + req.newDebtAmount } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (swapDebtFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold swapDebtFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
  apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _); intro e3
  dsimp only
  rcases okOrPanic_mockSwapAggregator_exact addrs e3 _ with ⟨e4, hSwap⟩ | hSwap
  · rw [hSwap]; simp only [bind_ok]
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e5
    apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e6
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e7
    simp [hUnhealthy]
  · rw [hSwap]; simp

theorem swapDebtFlow_conservation_no_stranded_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : SwapDebtRequest)
    (aOut : AccountPositionState) (swapFee excess : Int)
    (hDist : addrs.Distinct)
    (hOldTok : TokenDisjointFromContracts addrs req.oldDebtTokenId)
    (hNewTok : TokenDisjointFromContracts addrs req.newDebtTokenId)
    (hFlow : swapDebtFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, swapFee, excess), next)) :
    aOut.isHealthyLtv = true ∧
    0 ≤ swapFee ∧ swapFee ≤ req.newDebtAmount - req.strategyFee ∧
    req.minOldDebtOut ≤ req.swappedOldDebtOut ∧
    0 ≤ excess ∧ min req.swappedOldDebtOut req.account.debt + excess = req.swappedOldDebtOut ∧
    sumBalances req.newDebtTokenId next.state.store addrs.fiveParties =
      sumBalances req.newDebtTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.oldDebtTokenId next.state.store addrs.fiveParties =
      sumBalances req.oldDebtTokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.newDebtTokenId next.state.store addrs.controllerId =
      sacBalOf req.newDebtTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.oldDebtTokenId next.state.store addrs.controllerId =
      sacBalOf req.oldDebtTokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.newDebtTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.oldDebtTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.newDebtTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.oldDebtTokenId⟩⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.newDebtTokenId⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "swap_debt".toUTF8],
        StellarAsset.intValue (min req.swappedOldDebtOut req.account.debt), false, true⟩] := by
  unfold swapDebtFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, hPosNew, hNonnegFee, hFeeLt, hPosOldDebt⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, hC2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, rOut⟩, e4⟩, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hH, hFlow⟩ := result_bind_ok hFlow
  have hHealthy := requireCond_eq_ok hH
  obtain ⟨e8, h8, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, h9, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hDiffUC : addrs.userId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.1.2.1
  have hDiffPC : addrs.poolId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.1.1
  have hDiffCSw : addrs.controllerId ≠ addrs.swapAggregatorId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.1.1
  have hDiffCFr : addrs.controllerId ≠ addrs.feeRecipientId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.2.2.1.2.1
  obtain ⟨_, _, _, h2Diff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hNewTok.1 h2
  obtain ⟨_, h3Store, _⟩ := addInvokerTransferGrant_ok h3
  obtain ⟨_, _, hSlip, rfl, _, hSfGe, hSfLe, _, h4SumIn, h4SumOut, h4Deltas, h4Slot, _⟩ :=
    mockSwapAggregator_conservation_and_bounds addrs e3 e4 _ sf rOut hDist hNewTok hOldTok hC5 hC5 h4
  obtain ⟨_, _, _, h6Diff, h6Sum, h6Other, h6Slot, _⟩ := invokeTransferWriteEmit_spec hOldTok.1 h6
  obtain ⟨e9', h9Eq, _, h9Store, h9Ev⟩ := emitEventOn_spec e8 addrs.controllerId
    [.symbol "swap_debt".toUTF8] (StellarAsset.intValue (min req.swappedOldDebtOut req.account.debt))
  rw [h9Eq] at h9; simp only [ok.injEq] at h9; subst e9'
  have h4D := h4Deltas (Ne.symm hTokNe) hDiffCSw hDiffCFr hDiffCSw
  dsimp only at h4D
  have h5Eff := (sacTransferOn_balance_effect h5).2.2 (Ne.symm hDiffPC)
  have h7Eff := (sacTransferOn_balance_effect h7).2.2 (Ne.symm hDiffUC)
  refine ⟨hHealthy, hSfGe, hSfLe, hSlip, by dsimp only; omega, by dsimp only; omega, ?_, ?_, ?_, ?_,
    fun slot hNT hNNew hNOld hNP1 hNP2 hNSw hNCtrl => ?_,
    ⟨e8.state.events.toList, h9Ev⟩⟩
  · rw [h9Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hNewTok.2.1) h8 p,
      sacTransferOn_preserves_other_token_sum (Ne.symm hTokNe) h7,
      sumBalances_congr fun p _ => h6Other req.newDebtTokenId (Ne.symm hTokNe) hNewTok.1 p,
      sacTransferOn_preserves_other_token_sum (Ne.symm hTokNe) h5,
      h4SumIn, h3Store,
      h2Sum addrs.fiveParties hNodup5 hP5 hC5,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.newDebtTokenId p]
  · rw [h9Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hOldTok.2.1) h8 p,
      sacTransferOn_conserves_sum hNodup5 hC5 hU5 h7,
      h6Sum addrs.fiveParties hNodup5 hP5 hC5,
      sacTransferOn_conserves_sum hNodup5 hC5 hP5 h5,
      h4SumOut, h3Store,
      sumBalances_congr fun p _ => h2Other req.oldDebtTokenId hTokNe hOldTok.1 p,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.oldDebtTokenId p]
  · rw [h9Store,
      storageSetOn_preserves_sacBal (Ne.symm hNewTok.2.1) h8 addrs.controllerId,
      sacTransferOn_preserves_other_token (Ne.symm hTokNe) h7 addrs.controllerId,
      h6Other req.newDebtTokenId (Ne.symm hTokNe) hNewTok.1 addrs.controllerId,
      sacTransferOn_preserves_other_token (Ne.symm hTokNe) h5 addrs.controllerId,
      h4D.1, h3Store, (h2Diff hDiffPC).2.1, requireAuth_preserves_sacBal h1]
    omega
  · rw [h9Store,
      storageSetOn_preserves_sacBal (Ne.symm hOldTok.2.1) h8 addrs.controllerId,
      h7Eff.1, (h6Diff hDiffPC).2.1, h5Eff.1, h4D.2.2, h3Store,
      h2Other req.oldDebtTokenId hTokNe hOldTok.1 addrs.controllerId,
      requireAuth_preserves_sacBal h1]
    dsimp only; omega
  · rw [h9Store, storageSetOn_preserves_other_slots h8 slot hNCtrl,
      sacTransferOn_preserves_non_sac_slots h7 slot hNT hNOld,
      h6Slot slot hNT hNOld hNP2, sacTransferOn_preserves_non_sac_slots h5 slot hNT hNOld,
      h4Slot slot hNT hNNew hNOld hNSw, h3Store, h2Slot slot hNT hNNew hNP1]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 4.6a Pull-Based Pool Flash Loan Flow (`contracts/pool/src/ops/flash.rs` + `controller/src/strategies/flash_loan.rs`) -/

/-- Half-up flash loan fee before the 1-stroop minimum floor. -/
def flashFeeHalfUp (amount : Int) (feeBps : Nat) : Int :=
  (amount * (feeBps : Int) + BPS / 2) / BPS

theorem flashFeeHalfUp_isHalfUp (amount : Int) (feeBps : Nat) :
    FixedPoint.HalfUpSpec.IsHalfUp (amount * (feeBps : Int)) BPS (flashFeeHalfUp amount feeBps) := by
  unfold FixedPoint.HalfUpSpec.IsHalfUp flashFeeHalfUp BPS
  omega

/-- Flash loan fee matching `Bps::flash_loan_fee_on` (`common/src/math/fp.rs:492-499`,
`contracts/pool/src/ops/flash.rs:108`): rounds half up, with a 1-stroop minimum floor
whenever `feeBps > 0` and half-up rounding produces `0`. -/
def flashFee (amount : Int) (feeBps : Nat) : Int :=
  let h := flashFeeHalfUp amount feeBps
  if 0 < feeBps ∧ h = 0 then 1 else h

theorem flashFee_nonneg {amount : Int} (hAmt : 0 ≤ amount) (feeBps : Nat) :
    0 ≤ flashFee amount feeBps := by
  unfold flashFee flashFeeHalfUp BPS
  dsimp only
  have hProd : 0 ≤ amount * (feeBps : Int) := Int.mul_nonneg hAmt (by omega)
  have hDiv : 0 ≤ (amount * (feeBps : Int) + 10000 / 2) / 10000 :=
    Int.ediv_nonneg (by omega) (by decide)
  split <;> omega

theorem flashFee_pos_of_pos_bps {amount : Int} (hAmt : 0 ≤ amount) {feeBps : Nat}
    (hBps : 0 < feeBps) :
    1 ≤ flashFee amount feeBps := by
  unfold flashFee flashFeeHalfUp BPS
  dsimp only
  have hProd : 0 ≤ amount * (feeBps : Int) := Int.mul_nonneg hAmt (by omega)
  have hDiv : 0 ≤ (amount * (feeBps : Int) + 10000 / 2) / 10000 :=
    Int.ediv_nonneg (by omega) (by decide)
  split <;> omega

theorem flashFee_zero_of_zero_bps (amount : Int) : flashFee amount 0 = 0 := by
  unfold flashFee flashFeeHalfUp BPS; simp

theorem flashFee_eq_halfUp_or_floor (amount : Int) (feeBps : Nat) :
    (flashFee amount feeBps = flashFeeHalfUp amount feeBps ∧
      FixedPoint.HalfUpSpec.IsHalfUp (amount * (feeBps : Int)) BPS (flashFee amount feeBps)) ∨
    (0 < feeBps ∧ flashFeeHalfUp amount feeBps = 0 ∧ flashFee amount feeBps = 1) := by
  unfold flashFee
  dsimp only
  split
  · rename_i h; right; exact ⟨h.1, h.2, rfl⟩
  · left; exact ⟨rfl, flashFeeHalfUp_isHalfUp amount feeBps⟩

/-- Error code thrown on flash-loan repayment / balance reconciliation failure
(`FlashLoanError::InvalidFlashloanRepay`). -/
def FLASH_REPAY_ERR : UInt32 := 2001

/-- Receiver behavior inside `execute_flash_loan` (`contracts/pool/src/ops/flash.rs:62-67`):
- `approveRepayment approvedAmt liveUntil`: legitimate pull-based receiver approves `poolId`
  for `approvedAmt` via `StellarAsset.approve`.
- `directPush pushedAmt`: receiver pushes `pushedAmt` directly to `poolId` via
  `StellarAsset.transfer` inside the callback — rejected by `flash.rs:66` because the pool's
  post-callback balance must still equal `balance_after_payout`. -/
inductive FlashCallbackAction where
  | approveRepayment (approvedAmount : Int) (liveUntil : UInt32)
  | directPush (pushedAmount : Int)
  deriving DecidableEq, Repr

structure PoolFlashLoanRequest where
  hubId : Nat
  tokenId : Auth.ContractId
  receiverId : Auth.ContractId
  amount : Int
  callback : FlashCallbackAction
  market : PoolMarketState

/-- Inner Pool body of `poolFlashLoanFlow` matching `contracts/pool/src/ops/flash.rs:53-70, 169-192`:
1. Snapshot `preBal := sacBalOf req.tokenId st.store addrs.poolId`, compute `fee`,
   `totalRepayment := req.amount + fee`, `afterPayout := preBal - req.amount`,
   `afterRepayment := preBal + fee`.
2. Payout `req.amount` from `poolId` to `receiverId`; require `poolBal == afterPayout`.
3. Invoke `receiverId.execute_flash_loan` under `.prohibited` reentry mode.
4. Post-callback balance check (`flash.rs:66`): require `poolBal == afterPayout` (rejects direct
   token pushes into `poolId` during callback!).
5. `collect_repayment` (`flash.rs:175-182`): check `StellarAsset.allowance(receiverId, poolId) ≥ totalRepayment`,
   pull `totalRepayment` via `StellarAsset.transferFrom(poolId, receiverId, poolId, totalRepayment)`,
   and require `poolBal == afterRepayment`.
6. `finalize` (`flash.rs:69, 135-139`): book `fee` into `cash` & `revenue`, write `poolMarketCodec`,
   and emit `"flash_loan"`. -/
def poolFlashLoanBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : PoolFlashLoanRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal := fun st =>
  let preBal := sacBalOf req.tokenId st.store addrs.poolId
  let fee := flashFee req.amount req.market.flashloanFeeBps
  let totalRepayment := req.amount + fee
  let afterPayout := preBal - req.amount
  let afterRepayment := preBal + fee
  -- 2. Payout principal from pool to receiver and assert `balance_after_payout`
  match (nestedSacTransfer baseCtx req.tokenId (.contract addrs.poolId) (.contract req.receiverId) req.amount).run st with
  | (.error e, stErr) => (.error e, stErr)
  | (.ok (), stAfterPayout) =>
    if sacBalOf req.tokenId stAfterPayout.store addrs.poolId ≠ afterPayout then
      (.error (.contractError FLASH_REPAY_ERR), stAfterPayout)
    else
      -- 3. Invoke receiver callback under `.prohibited` reentry
      let cbArgs := [StellarAsset.intValue req.amount, StellarAsset.intValue fee]
      let cbBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
        match req.callback with
        | .approveRepayment approvedAmt liveUntil => do
          nestedSacApprove baseCtx req.tokenId (.contract req.receiverId) (.contract addrs.poolId)
            approvedAmt liveUntil
          pure .void
        | .directPush pushedAmt => do
          nestedSacTransfer baseCtx req.tokenId (.contract req.receiverId) (.contract addrs.poolId)
            pushedAmt
          pure .void
      match LedgerState.call .prohibited req.receiverId "execute_flash_loan" cbArgs cbBody stAfterPayout with
      | (.error e, rolledBack) => (.error e, rolledBack)
      | (.ok _, stAfterCb) =>
        -- 4. Post-callback balance check (`flash.rs:66`): MUST still equal `afterPayout`
        if sacBalOf req.tokenId stAfterCb.store addrs.poolId ≠ afterPayout then
          (.error (.contractError FLASH_REPAY_ERR), stAfterCb)
        else
          -- 5. `collect_repayment` (`flash.rs:175-182`): allowance check + pull via `transferFrom`
          match (nestedSacAllowance baseCtx req.tokenId (.contract req.receiverId) (.contract addrs.poolId)).run stAfterCb with
          | (.error e, stErr) => (.error e, stErr)
          | (.ok allowed, stAfterAllow) =>
            if allowed < totalRepayment then
              (.error (.contractError FLASH_REPAY_ERR), stAfterAllow)
            else
              match (nestedSacTransferFrom baseCtx req.tokenId (.contract addrs.poolId)
                  (.contract req.receiverId) (.contract addrs.poolId) totalRepayment).run stAfterAllow with
              | (.error e, stErr) => (.error e, stErr)
              | (.ok (), stAfterPull) =>
                if sacBalOf req.tokenId stAfterPull.store addrs.poolId ≠ afterRepayment then
                  (.error (.contractError FLASH_REPAY_ERR), stAfterPull)
                else
                  -- 6. `finalize`: book `fee` into cash & revenue, persist market, emit event
                  let nextMarket : PoolMarketState :=
                    { req.market with
                      cash := req.market.cash + fee
                      revenue := req.market.revenue + fee }
                  (do
                    nestedStorageSet baseCtx addrs.poolId poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket
                    nestedEmitEvent addrs.poolId [.symbol "flash_loan".toUTF8] (StellarAsset.intValue fee)
                    pure (StellarAsset.intValue fee)).run stAfterPull

def poolFlashLoanFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : PoolFlashLoanRequest) :
    Result ((PoolMarketState × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (req.market.isFlashloanable &&
    decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
      req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId))
  let fee := flashFee req.amount req.market.flashloanFeeBps
  let res ← HostBridge.invokeContract e1 addrs.poolId "flash_loan"
    [StellarAsset.intValue req.amount]
    (poolFlashLoanBody addrs e1.ctx req)
  let nextMarket : PoolMarketState :=
    { req.market with
      cash := req.market.cash + fee
      revenue := req.market.revenue + fee }
  ok ((nextMarket, fee), res.2)

theorem poolFlashLoanFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : PoolFlashLoanRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs (.account caller)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [poolFlashLoanFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem poolFlashLoanFlow_not_flashloanable_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : PoolFlashLoanRequest)
    (hDisabled : req.market.isFlashloanable = false) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold poolFlashLoanFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  simp [hDisabled]

/-- Direct-push rejection (`contracts/pool/src/ops/flash.rs:66`): if the receiver callback
directly pushes positive tokens (`pushedAmt > 0`) to `poolId` instead of using the allowance +
`transfer_from` pull flow, the post-callback `require_balance(afterPayout)` check fails with
`FLASH_REPAY_ERR` and `HostBridge.runAtomic` rolls back completely. -/
theorem poolFlashLoanFlow_direct_push_rejected_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : PoolFlashLoanRequest)
    (pushedAmt : Int)
    (hCb : req.callback = .directPush pushedAmt)
    (hPosPush : 0 < pushedAmt) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold poolFlashLoanFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  by_cases hCond : (req.market.isFlashloanable &&
      decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
        req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId)) = true
  · rw [hCond, requireCond_true]; simp only [bind_ok]
    have hRecvNePool : req.receiverId ≠ addrs.poolId := by
      rw [Bool.and_eq_true] at hCond
      exact (of_decide_eq_true hCond.2).2.2.1
    have hInvFail : HostBridge.invokeContract e1 addrs.poolId "flash_loan"
        [StellarAsset.intValue req.amount] (poolFlashLoanBody addrs e1.ctx req) = .fail .panic := by
      unfold HostBridge.invokeContract HostBridge.liftHost LedgerState.call
      dsimp only
      cases hRe : LedgerState.checkReentry .prohibited e1.state.activeFrames addrs.poolId with
      | error => simp [Except.map]
      | ok u =>
        cases u; dsimp only
        cases hRun : (poolFlashLoanBody addrs e1.ctx req).run
            (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan", [StellarAsset.intValue req.amount]⟩ e1.state) with
        | mk res childSt =>
          cases res with
          | error e => simp [Except.map]
          | ok val =>
            exfalso
            unfold poolFlashLoanBody at hRun
            dsimp only [ExceptT.run] at hRun
            cases hPay : nestedSacTransfer e1.ctx req.tokenId (.contract addrs.poolId)
                (.contract req.receiverId) req.amount
                (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan", [StellarAsset.intValue req.amount]⟩ e1.state) with
            | mk rPay stPay =>
              rw [hPay] at hRun
              cases rPay with
              | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
              | ok uPay =>
                cases uPay
                dsimp only at hRun
                split at hRun
                · cases (Prod.mk.inj hRun).1
                · rename_i hPayBalEq
                  have hPayBal : sacBalOf req.tokenId stPay.store addrs.poolId =
                      sacBalOf req.tokenId (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan",
                        [StellarAsset.intValue req.amount]⟩ e1.state).store addrs.poolId - req.amount :=
                    Classical.not_not.mp hPayBalEq
                  rw [hCb] at hRun; dsimp only at hRun
                  cases hCall : LedgerState.call .prohibited req.receiverId "execute_flash_loan"
                      [StellarAsset.intValue req.amount,
                        StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps)]
                      (do
                        nestedSacTransfer e1.ctx req.tokenId (.contract req.receiverId)
                          (.contract addrs.poolId) pushedAmt
                        pure RuntimeVal.void) stPay with
                  | mk rCb stCb =>
                    rw [hCall] at hRun
                    cases rCb with
                    | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
                    | ok _ =>
                      dsimp only at hRun
                      -- Unpack callback `directPush pushedAmt`
                      unfold LedgerState.call at hCall
                      cases hReCb : LedgerState.checkReentry .prohibited stPay.activeFrames req.receiverId with
                      | error => simp [hReCb] at hCall
                      | ok uCb =>
                        cases uCb; simp only [hReCb] at hCall
                        cases hCbRun : (do
                            nestedSacTransfer e1.ctx req.tokenId (.contract req.receiverId) (.contract addrs.poolId) pushedAmt
                            pure RuntimeVal.void).run
                            (LedgerState.pushAuthFrame ⟨req.receiverId, "execute_flash_loan", _⟩ stPay) with
                        | mk resCb stInner =>
                          rw [hCbRun] at hCall
                          cases resCb with
                          | error => simp at hCall
                          | ok _ =>
                            simp only [Prod.mk.injEq, Except.ok.injEq] at hCall
                            have hStCb : LedgerState.popAuthFrame stInner = stCb := hCall.2
                            subst hStCb
                            obtain ⟨⟨⟩, stAfterPush, hPush, hCbPure⟩ := exceptState_bind_ok hCbRun
                            dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
                            have hIn : stAfterPush = stInner := (Prod.mk.inj hCbPure).2
                            subst hIn
                            have hPushEff := (nestedSacTransfer_balance_effect hPush).2.2 hRecvNePool
                            have hBalChanged :
                                sacBalOf req.tokenId (LedgerState.popAuthFrame stAfterPush).store addrs.poolId ≠
                                  sacBalOf req.tokenId (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan",
                                    [StellarAsset.intValue req.amount]⟩ e1.state).store addrs.poolId - req.amount := by
                              change sacBalOf req.tokenId stAfterPush.store addrs.poolId ≠ _
                              rw [hPushEff.2.1]
                              change sacBalOf req.tokenId stPay.store addrs.poolId + pushedAmt ≠ _
                              rw [hPayBal]; omega
                            split at hRun
                            · cases (Prod.mk.inj hRun).1
                            · rename_i hEq
                              exact absurd (Classical.not_not.mp hEq) hBalChanged
    simp [hInvFail]
  · have hCondF : (req.market.isFlashloanable &&
        decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
          req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId)) = false :=
      Bool.eq_false_iff.mpr hCond
    rw [hCondF, requireCond_false]; simp

/-- Insufficient-allowance rejection (`contracts/pool/src/ops/flash.rs:176-180`): if the receiver
callback approves an allowance strictly less than `amount + flashFee`, `collect_repayment`
rejects with `FLASH_REPAY_ERR` and `HostBridge.runAtomic` rolls back completely. -/
theorem poolFlashLoanFlow_insufficient_allowance_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : PoolFlashLoanRequest)
    (approvedAmt : Int) (liveUntil : UInt32)
    (hCb : req.callback = .approveRepayment approvedAmt liveUntil)
    (hShort : approvedAmt < req.amount + flashFee req.amount req.market.flashloanFeeBps) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold poolFlashLoanFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  by_cases hCond : (req.market.isFlashloanable &&
      decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
        req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId)) = true
  · rw [hCond, requireCond_true]; simp only [bind_ok]
    have hPosAmt : 0 < req.amount := by
      rw [Bool.and_eq_true] at hCond; exact (of_decide_eq_true hCond.2).1
    have hFeeNonneg : 0 ≤ flashFee req.amount req.market.flashloanFeeBps :=
      flashFee_nonneg (by omega) req.market.flashloanFeeBps
    have hInvFail : HostBridge.invokeContract e1 addrs.poolId "flash_loan"
        [StellarAsset.intValue req.amount] (poolFlashLoanBody addrs e1.ctx req) = .fail .panic := by
      unfold HostBridge.invokeContract HostBridge.liftHost LedgerState.call
      dsimp only
      cases hRe : LedgerState.checkReentry .prohibited e1.state.activeFrames addrs.poolId with
      | error => simp [Except.map]
      | ok u =>
        cases u; dsimp only
        cases hRun : (poolFlashLoanBody addrs e1.ctx req).run
            (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan", [StellarAsset.intValue req.amount]⟩ e1.state) with
        | mk res childSt =>
          cases res with
          | error => simp [Except.map]
          | ok val =>
            exfalso
            unfold poolFlashLoanBody at hRun
            dsimp only [ExceptT.run] at hRun
            cases hPay : nestedSacTransfer e1.ctx req.tokenId (.contract addrs.poolId)
                (.contract req.receiverId) req.amount
                (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan", [StellarAsset.intValue req.amount]⟩ e1.state) with
            | mk rPay stPay =>
              rw [hPay] at hRun
              cases rPay with
              | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
              | ok uPay =>
                cases uPay
                dsimp only at hRun
                split at hRun
                · cases (Prod.mk.inj hRun).1
                · rw [hCb] at hRun; dsimp only at hRun
                  cases hCall : LedgerState.call .prohibited req.receiverId "execute_flash_loan"
                      [StellarAsset.intValue req.amount,
                        StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps)]
                      (do
                        nestedSacApprove e1.ctx req.tokenId (.contract req.receiverId)
                          (.contract addrs.poolId) approvedAmt liveUntil
                        pure RuntimeVal.void) stPay with
                  | mk rCb stCb =>
                    rw [hCall] at hRun
                    cases rCb with
                    | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
                    | ok _ =>
                      dsimp only at hRun
                      split at hRun
                      · cases (Prod.mk.inj hRun).1
                      · cases hAllow : nestedSacAllowance e1.ctx req.tokenId
                            (.contract req.receiverId) (.contract addrs.poolId) stCb with
                        | mk rAllow stAfterAllow =>
                          rw [hAllow] at hRun
                          cases rAllow with
                          | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
                          | ok allowed =>
                            dsimp only at hRun
                            -- Unpack `nestedSacApprove` inside callback `hCall`
                            unfold LedgerState.call at hCall
                            cases hReCb : LedgerState.checkReentry .prohibited stPay.activeFrames req.receiverId with
                            | error => simp [hReCb] at hCall
                            | ok uCb =>
                              cases uCb; simp only [hReCb] at hCall
                              cases hCbRun : (do
                                  nestedSacApprove e1.ctx req.tokenId (.contract req.receiverId)
                                    (.contract addrs.poolId) approvedAmt liveUntil
                                  pure RuntimeVal.void).run
                                  (LedgerState.pushAuthFrame ⟨req.receiverId, "execute_flash_loan", _⟩ stPay) with
                              | mk resCb stInner =>
                                rw [hCbRun] at hCall
                                cases resCb with
                                | error => simp at hCall
                                | ok _ =>
                                  simp only [Prod.mk.injEq, Except.ok.injEq] at hCall
                                  have hStCb : LedgerState.popAuthFrame stInner = stCb := hCall.2
                                  subst hStCb
                                  obtain ⟨⟨⟩, stAfterApp, hApp, hCbPure⟩ := exceptState_bind_ok hCbRun
                                  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
                                  have hIn : stAfterApp = stInner := (Prod.mk.inj hCbPure).2
                                  subst hIn
                                  obtain ⟨_, ⟨store0, hWrite⟩, _⟩ := nestedSacApprove_elim hApp
                                  obtain ⟨⟨rawQ, hRead, hAmtDec⟩, _⟩ := nestedSacAllowance_elim hAllow
                                  have hRead' : SacAllowance.read (withContractCtx e1.ctx req.tokenId).storage
                                      (withContractCtx e1.ctx req.tokenId).time stAfterApp.store
                                      (StellarAsset.Address.contract req.receiverId).value
                                      (StellarAsset.Address.contract addrs.poolId).value = .ok rawQ := hRead
                                  obtain ⟨hRawOr, hFitsRaw⟩ := sacAllowance_read_after_write hWrite hRead'
                                  have hAllowedEq : allowed = rawQ := by
                                    unfold StellarAsset.amount StellarAsset.intValue SacContractBalance.decodeSigned128 at hAmtDec
                                    simp only [Except.ok.injEq] at hAmtDec
                                    rw [← hAmtDec]
                                    exact BitVec.toInt_ofInt_eq_self (by decide) hFitsRaw.1 hFitsRaw.2
                                  have hLt : allowed < req.amount + flashFee req.amount req.market.flashloanFeeBps := by
                                    rcases hRawOr with rfl | rfl <;> omega
                                  simp only [hLt, ↓reduceIte] at hRun
                                  cases (Prod.mk.inj hRun).1
    simp [hInvFail]
  · have hCondF : (req.market.isFlashloanable &&
        decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
          req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId)) = false :=
      Bool.eq_false_iff.mpr hCond
    rw [hCondF, requireCond_false]; simp

/-- Full reconciliation & conservation theorem for pull-based `poolFlashLoanFlow`:
- Exact fee matching `Bps::flash_loan_fee_on` (half-up with 1-stroop floor when `feeBps > 0`),
- Exact `afterPayout = preBal - amount` and `afterRepayment = preBal + fee` pool reconciliation,
- Exact pool balance gain `+fee`, market `cash`/`revenue` gain `+fee`, and receiver delta `-fee`,
- Multi-party SAC balance conservation across any `Nodup` party list containing `poolId` and `receiverId`,
- Persistent storage isolation (temporary allowance mutations do not affect persistent slots) &
  `"flash_loan"` event (`inSuccessfulCall = true`). -/
theorem poolFlashLoanFlow_reconciliation_and_conservation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : PoolFlashLoanRequest)
    (mOut : PoolMarketState) (fee : Int) (parties : List Auth.ContractId)
    (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hNodup : parties.Nodup) (hPoolIn : addrs.poolId ∈ parties) (hRecvIn : req.receiverId ∈ parties)
    (hFlow : poolFlashLoanFlow addrs caller env req = ok ((mOut, fee), next)) :
    req.market.isFlashloanable = true ∧
    0 < req.amount ∧
    fee = flashFee req.amount req.market.flashloanFeeBps ∧
    0 ≤ fee ∧
    (0 < req.market.flashloanFeeBps → 1 ≤ fee) ∧
    mOut.cash = req.market.cash + fee ∧
    mOut.revenue = req.market.revenue + fee ∧
    (let preBal := sacBalOf req.tokenId env.state.store addrs.poolId
     let afterPayout := preBal - req.amount
     let afterRepayment := preBal + fee
     afterPayout + (req.amount + fee) = afterRepayment ∧
     sacBalOf req.tokenId next.state.store addrs.poolId = afterRepayment) ∧
    sacBalOf req.tokenId next.state.store req.receiverId =
      sacBalOf req.tokenId env.state.store req.receiverId - fee ∧
    sumBalances req.tokenId next.state.store parties =
      sumBalances req.tokenId env.state.store parties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.poolId, [.symbol "flash_loan".toUTF8], StellarAsset.intValue fee,
        false, true⟩] := by
  unfold poolFlashLoanFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hCond := requireCond_eq_ok hC
  rw [Bool.and_eq_true] at hCond
  have hEnabled : req.market.isFlashloanable = true := hCond.1
  have ⟨hPosAmt, hLeCash, hRecvNePool, _⟩ := of_decide_eq_true hCond.2
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := invokeContract_elim hInv
  unfold poolFlashLoanBody at hRun
  dsimp only [ExceptT.run] at hRun
  set st0 := LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan", [StellarAsset.intValue req.amount]⟩ e1.state
  set fFee := flashFee req.amount req.market.flashloanFeeBps
  cases hPay : nestedSacTransfer e1.ctx req.tokenId (.contract addrs.poolId)
      (.contract req.receiverId) req.amount st0 with
  | mk rPay stPay =>
    rw [hPay] at hRun
    cases rPay with
    | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
    | ok uPay =>
      cases uPay
      dsimp only at hRun
      split at hRun
      · cases (Prod.mk.inj hRun).1
      · rename_i hPayBalEq
        have hPayBal : sacBalOf req.tokenId stPay.store addrs.poolId =
            sacBalOf req.tokenId st0.store addrs.poolId - req.amount :=
          Classical.not_not.mp hPayBalEq
        cases hCall : LedgerState.call .prohibited req.receiverId "execute_flash_loan"
            [StellarAsset.intValue req.amount, StellarAsset.intValue fFee]
            (match req.callback with
            | .approveRepayment approvedAmt liveUntil => do
              nestedSacApprove e1.ctx req.tokenId (.contract req.receiverId) (.contract addrs.poolId)
                approvedAmt liveUntil
              pure .void
            | .directPush pushedAmt => do
              nestedSacTransfer e1.ctx req.tokenId (.contract req.receiverId) (.contract addrs.poolId)
                pushedAmt
              pure .void) stPay with
        | mk rCb stCb =>
          rw [hCall] at hRun
          cases rCb with
          | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
          | ok _ =>
            dsimp only at hRun
            split at hRun
            · cases (Prod.mk.inj hRun).1
            · rename_i hCbBalEq
              have hCbBal : sacBalOf req.tokenId stCb.store addrs.poolId =
                  sacBalOf req.tokenId st0.store addrs.poolId - req.amount :=
                Classical.not_not.mp hCbBalEq
              cases hAllow : nestedSacAllowance e1.ctx req.tokenId
                  (.contract req.receiverId) (.contract addrs.poolId) stCb with
              | mk rAllow stAfterAllow =>
                rw [hAllow] at hRun
                cases rAllow with
                | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
                | ok allowed =>
                  dsimp only at hRun
                  split at hRun
                  · cases (Prod.mk.inj hRun).1
                  · cases hPull : nestedSacTransferFrom e1.ctx req.tokenId (.contract addrs.poolId)
                        (.contract req.receiverId) (.contract addrs.poolId) (req.amount + fFee) stAfterAllow with
                    | mk rPull stAfterPull =>
                      rw [hPull] at hRun
                      cases rPull with
                      | error => dsimp only at hRun; cases (Prod.mk.inj hRun).1
                      | ok uPull =>
                        cases uPull
                        dsimp only at hRun
                        split at hRun
                        · cases (Prod.mk.inj hRun).1
                        · rename_i hAfterRepayEq
                          have hAfterRepay : sacBalOf req.tokenId stAfterPull.store addrs.poolId =
                              sacBalOf req.tokenId st0.store addrs.poolId + fFee :=
                            Classical.not_not.mp hAfterRepayEq
                          obtain ⟨⟨⟩, s2, hSet, hRun⟩ := exceptState_bind_ok hRun
                          obtain ⟨⟨⟩, s3, hEv, hPure⟩ := exceptState_bind_ok hRun
                          dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
                          have hS3 : { s2 with events := (Events.publish s2.events addrs.poolId
                              [.symbol "flash_loan".toUTF8] (StellarAsset.intValue fFee)) } = s3 :=
                            (Prod.mk.inj hEv).2
                          have hCh : s3 = childSt := (Prod.mk.inj hPure).2
                          subst hCh; subst hS3
                          obtain ⟨_, hSetSlot⟩ := nestedStorageSet_elim hSet
                          have hSetPres : ∀ p, sacBalOf req.tokenId s2.store p =
                              sacBalOf req.tokenId stAfterPull.store p := by
                            intro p; apply sacBalOf_eq_of_slot_eq; apply hSetSlot
                            intro hEq; exact hTok.1 (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
                          obtain ⟨_, hAllowStore⟩ := nestedSacAllowance_elim hAllow
                          have hPayEff := (nestedSacTransfer_balance_effect hPay).2.2 (Ne.symm hRecvNePool)
                          have hPullEff := (nestedSacTransferFrom_balance_effect hPull).2.2 hRecvNePool
                          -- Extract callback balance & slot preservation for both `approveRepayment` and `directPush`
                          have hCbSpec :
                              sacBalOf req.tokenId stCb.store req.receiverId =
                                sacBalOf req.tokenId stPay.store req.receiverId ∧
                              sumBalances req.tokenId stCb.store parties =
                                sumBalances req.tokenId stPay.store parties ∧
                              (∀ slot, slot.durability ≠ .temporary →
                                (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
                                stCb.store slot = stPay.store slot) := by
                            unfold LedgerState.call at hCall
                            cases hReCb : LedgerState.checkReentry .prohibited stPay.activeFrames req.receiverId with
                            | error => simp [hReCb] at hCall
                            | ok uCb =>
                              cases uCb; simp only [hReCb] at hCall
                              cases hCbKind : req.callback with
                              | approveRepayment approvedAmt liveUntil =>
                                rw [hCbKind] at hCall
                                cases hCbRun : (do
                                    nestedSacApprove e1.ctx req.tokenId (.contract req.receiverId)
                                      (.contract addrs.poolId) approvedAmt liveUntil
                                    pure RuntimeVal.void).run
                                    (LedgerState.pushAuthFrame ⟨req.receiverId, "execute_flash_loan", _⟩ stPay) with
                                | mk resCb stInner =>
                                  rw [hCbRun] at hCall
                                  cases resCb with
                                  | error => simp at hCall
                                  | ok _ =>
                                    simp only [Prod.mk.injEq, Except.ok.injEq] at hCall
                                    have hStCb : LedgerState.popAuthFrame stInner = stCb := hCall.2
                                    subst hStCb
                                    obtain ⟨⟨⟩, stApp, hApp, hCbPure⟩ := exceptState_bind_ok hCbRun
                                    dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
                                    have hIn : stApp = stInner := (Prod.mk.inj hCbPure).2
                                    subst hIn
                                    obtain ⟨_, _, hAppSlot⟩ := nestedSacApprove_elim hApp
                                    refine ⟨?_, ?_, fun slot hNT _ => hAppSlot slot hNT⟩
                                    · exact sacBalOf_eq_of_slot_eq (hAppSlot _ (by simp))
                                    · exact sumBalances_congr fun p _ => sacBalOf_eq_of_slot_eq (hAppSlot _ (by simp))
                              | directPush pushedAmt =>
                                rw [hCbKind] at hCall
                                cases hCbRun : (do
                                    nestedSacTransfer e1.ctx req.tokenId (.contract req.receiverId)
                                      (.contract addrs.poolId) pushedAmt
                                    pure RuntimeVal.void).run
                                    (LedgerState.pushAuthFrame ⟨req.receiverId, "execute_flash_loan", _⟩ stPay) with
                                | mk resCb stInner =>
                                  rw [hCbRun] at hCall
                                  cases resCb with
                                  | error => simp at hCall
                                  | ok _ =>
                                    simp only [Prod.mk.injEq, Except.ok.injEq] at hCall
                                    have hStCb : LedgerState.popAuthFrame stInner = stCb := hCall.2
                                    subst hStCb
                                    obtain ⟨⟨⟩, stPush, hPush, hCbPure⟩ := exceptState_bind_ok hCbRun
                                    dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
                                    have hIn : stPush = stInner := (Prod.mk.inj hCbPure).2
                                    subst hIn
                                    have hPushEff := (nestedSacTransfer_balance_effect hPush).2.2 hRecvNePool
                                    have hPushZero : pushedAmt = 0 := by
                                      have h1' : sacBalOf req.tokenId stPush.store addrs.poolId =
                                          sacBalOf req.tokenId stPay.store addrs.poolId + pushedAmt := hPushEff.2.1
                                      change sacBalOf req.tokenId stPush.store addrs.poolId = _ at hCbBal
                                      omega
                                    refine ⟨?_, ?_, fun slot hNT hNonSac =>
                                      nestedSacTransfer_preserves_non_sac_slots hPush slot hNT hNonSac⟩
                                    · change sacBalOf req.tokenId stPush.store req.receiverId = _
                                      rw [hPushEff.1, hPushZero]; change sacBalOf req.tokenId stPay.store req.receiverId - 0 = _; omega
                                    · change sumBalances req.tokenId stPush.store parties = _
                                      simpa [LedgerState.pushAuthFrame] using
                                        nestedSacTransfer_conserves_sum hNodup hRecvIn hPoolIn hPush
                          have hFeeNonneg : 0 ≤ fFee := flashFee_nonneg (by omega) req.market.flashloanFeeBps
                          refine ⟨hEnabled, hPosAmt, rfl, hFeeNonneg,
                            fun hBps => flashFee_pos_of_pos_bps (by omega) hBps,
                            rfl, rfl, ⟨by omega, ?_⟩, ?_, ?_,
                            fun slot hNT hNonSac hNonMkt => ?_,
                            ⟨s2.events.toList, Events.publish_spec _ _ _ _⟩⟩
                          · change sacBalOf req.tokenId s2.store addrs.poolId = _
                            rw [hSetPres addrs.poolId, hAfterRepay]
                            change sacBalOf req.tokenId e1.state.store addrs.poolId + fFee = _
                            rw [requireAuth_preserves_sacBal h1]
                          · change sacBalOf req.tokenId s2.store req.receiverId = _
                            rw [hSetPres req.receiverId, hPullEff.1, hAllowStore, hCbSpec.1, hPayEff.2.1]
                            change sacBalOf req.tokenId e1.state.store req.receiverId + req.amount - (req.amount + fFee) = _
                            rw [requireAuth_preserves_sacBal h1]; omega
                          · change sumBalances req.tokenId s2.store parties = _
                            rw [sumBalances_congr fun p _ => hSetPres p,
                              nestedSacTransferFrom_conserves_sum hNodup hRecvIn hPoolIn hPull,
                              hAllowStore, hCbSpec.2.1,
                              nestedSacTransfer_conserves_sum hNodup hPoolIn hRecvIn hPay]
                            exact sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p
                          · change s2.store slot = env.state.store slot
                            rw [hSetSlot slot hNonMkt,
                              nestedSacTransferFrom_preserves_non_sac_slots hPull slot hNT hNonSac,
                              hAllowStore, hCbSpec.2.2 slot hNT hNonSac,
                              nestedSacTransfer_preserves_non_sac_slots hPay slot hNT hNonSac]
                            exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
                              hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 4.6b Leveraged Flash Position Flow (`contracts/controller/src/strategies/flash_position.rs`) -/

/-- Request parameters for `flashPositionFlow` matching `FlashPositionParams` in
`contracts/controller/src/strategies/flash_position.rs:25-35`: opens or extends a leveraged
position by minting fee-free debt into `controller`, forwarding to `receiverId`, snapshotting
the collateral baseline, invoking `receiverId.execute_flash_position` (which transfers
`colDelivered` of `colTokenId` to `controller`), collecting and depositing the measured
collateral delta (`≥ minCollateral`), and enforcing `require_flash_position_still_open` +
`strategy_finalize` WAD USD solvency. -/
structure FlashPositionRequest where
  accountId : Nat
  hubId : Nat
  debtTokenId : Auth.ContractId
  colTokenId : Auth.ContractId
  receiverId : Auth.ContractId
  amount : Int
  minCollateral : Int
  colDelivered : Int
  colPriceWad : Int
  debtPriceWad : Int
  colDecimals : Nat
  debtDecimals : Nat
  debtMarket : PoolMarketState
  colMarket : PoolMarketState
  account : AccountPositionState

/-- Leveraged `flashPositionFlow` faithfully modeling `process_flash_position` in
`contracts/controller/src/strategies/flash_position.rs`:
1. Caller auth (`HostBridge.requireAuth env caller`) + `0 < req.amount`,
   `req.debtMarket.isFlashloanable = true`, `req.amount ≤ req.debtMarket.cash`,
   `req.receiverId ≠ addrs.poolId`, `req.receiverId ≠ addrs.controllerId`,
   `0 < req.minCollateral`, `0 < req.colPriceWad`, `0 < req.debtPriceWad`.
2. Fee-free debt mint & forward (`mint_and_forward` / `borrow_into_controller(..., charge_fee: false)`):
   pool transfers `req.amount` of `debtTokenId` to `controller` (updating `debtMarket.cash -= amount`,
   `debtMarket.totalBorrowed += amount`, `fee = 0`), then `controller` forwards `req.amount` to `receiverId`.
3. Snapshot collateral baseline on `controller` for `colTokenId`, then invoke
   `receiverId.execute_flash_position` under `.prohibited` reentry with `fee = 0`
   (callback transfers `req.colDelivered` of `colTokenId` to `controller`).
4. Collect collateral deposit (`collect_collateral_deposits` + `process_deposit`): compute
   `colDeposit = colBalAfter - colBalBefore`, require `colDeposit ≥ req.minCollateral`,
   transfer `colDeposit` from `controller` to `pool`, update `colMarket.cash += colDeposit`,
   `colMarket.totalSupplied += colDeposit`, and credit `account.collateral += colDeposit`.
5. `require_flash_position_still_open` + `strategy_finalize`: enforce BOTH
   `0 < nextAccount.collateral ∧ 0 < nextAccount.debt` AND post-finalization WAD USD health check
   `isHealthyUsdWad nextAccount.collateral nextAccount.debt nextAccount.ltvBps ... = true`.
6. Persist updated `AccountPositionState` on `controller` and emit `"flash_position"` with `fee = 0`. -/
def flashPositionFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : FlashPositionRequest) :
    Result ((AccountPositionState × PoolMarketState × PoolMarketState × Int × Int) × EnvState) := do
  -- 1. Caller auth & input/market gates
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (req.debtMarket.isFlashloanable &&
    decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
      req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
      0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad))
  -- 2. Fee-free debt mint (`borrow_into_controller(..., charge_fee: false)`) & forward (`mint_and_forward`)
  let debtMarket1 : PoolMarketState :=
    { req.debtMarket with
      cash := req.debtMarket.cash - req.amount
      totalBorrowed := req.debtMarket.totalBorrowed + req.amount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "pool_borrow"
    [StellarAsset.intValue req.amount]
    req.debtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) req.amount
    poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ debtMarket1
    "pool_flash_borrow" (StellarAsset.intValue req.amount)
  let e3 ← sacTransferOn e2 req.debtTokenId (.contract addrs.controllerId)
    (.contract req.receiverId) req.amount
  -- 3. Snapshot collateral baseline on `controller`, then invoke `receiverId.execute_flash_position` (`fee = 0`)
  let colBalBefore := sacBalOf req.colTokenId e3.state.store addrs.controllerId
  let cbArgs : List RuntimeVal :=
    [caller.value, .u64 (BitVec.ofNat 64 req.accountId), .contractAddress req.debtTokenId,
     StellarAsset.intValue req.amount, StellarAsset.intValue 0,
     StellarAsset.intValue req.amount, .contractAddress addrs.controllerId]
  let cbBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal := do
    nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId)
      (.contract addrs.controllerId) req.colDelivered
    pure .void
  let resCb ← HostBridge.invokeContract e3 req.receiverId "execute_flash_position" cbArgs cbBody
  let e4 := resCb.2
  -- 4. Collect collateral deposit (`collect_collateral_deposits` + `process_deposit`)
  let colBalAfter := sacBalOf req.colTokenId e4.state.store addrs.controllerId
  let colDeposit := colBalAfter - colBalBefore
  let () ← requireCond (decide (req.minCollateral ≤ colDeposit))
  let e5 ← sacTransferOn e4 req.colTokenId (.contract addrs.controllerId)
    (.contract addrs.poolId) colDeposit
  let colMarket1 : PoolMarketState :=
    { req.colMarket with
      cash := req.colMarket.cash + colDeposit
      totalSupplied := req.colMarket.totalSupplied + colDeposit }
  let e6 ← invokeWriteEmit e5 addrs.poolId "pool_supply"
    [StellarAsset.intValue colDeposit]
    poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMarket1
    "pool_flash_supply" (StellarAsset.intValue colDeposit)
  -- 5. `require_flash_position_still_open` + `strategy_finalize` post-position WAD USD health check
  let nextAccount : AccountPositionState :=
    { req.account with
      collateral := req.account.collateral + colDeposit
      debt := req.account.debt + req.amount }
  let () ← requireCond (decide (0 < nextAccount.collateral ∧ 0 < nextAccount.debt))
  let () ← requireCond (isHealthyUsdWad nextAccount.collateral nextAccount.debt nextAccount.ltvBps
    req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals)
  -- 6. Persist updated account on `controller` and emit `"flash_position"` with `fee = 0`
  let e7 ← storageSetOn e6 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e8 ← emitEventOn e7 addrs.controllerId [.symbol "flash_position".toUTF8]
    (StellarAsset.intValue 0)
  ok ((nextAccount, debtMarket1, colMarket1, colDeposit, (0 : Int)), e8)

theorem flashPositionFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : FlashPositionRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (flashPositionFlow addrs (.account caller)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [flashPositionFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem flashPositionFlow_not_flashloanable_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionRequest)
    (hDisabled : req.debtMarket.isFlashloanable = false) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold flashPositionFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  simp [hDisabled]

/-- Insufficient collateral delivery rejection (`collect_collateral_deposits` in
`flash_position.rs:337-341`): if the receiver callback delivers strictly less than
`req.minCollateral`, `flashPositionFlow` fails and `HostBridge.runAtomic` rolls back completely. -/
theorem flashPositionFlow_insufficient_collateral_rolls_back (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionRequest)
    (hShort : req.colDelivered < req.minCollateral) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold flashPositionFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  by_cases hCond : (req.debtMarket.isFlashloanable &&
      decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
        req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
        0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = true
  · rw [hCond, requireCond_true]; simp only [bind_ok]
    have hRecvNeCtrl : req.receiverId ≠ addrs.controllerId := by
      rw [Bool.and_eq_true] at hCond
      exact (of_decide_eq_true hCond.2).2.2.2.1
    apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e3
    rcases okOrPanic_invokeContract e3 req.receiverId "execute_flash_position"
        [caller.value, .u64 (BitVec.ofNat 64 req.accountId), .contractAddress req.debtTokenId,
         StellarAsset.intValue req.amount, StellarAsset.intValue 0,
         StellarAsset.intValue req.amount, .contractAddress addrs.controllerId]
        (do
          nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId)
            (.contract addrs.controllerId) req.colDelivered
          pure RuntimeVal.void) with ⟨resCb, hCb⟩ | hCbFail
    · rw [hCb]; simp only [bind_ok]
      obtain ⟨childSt, _, hRun, hStEq⟩ := invokeContract_elim hCb
      obtain ⟨⟨⟩, stTr, hTr, hPure⟩ := exceptState_bind_ok hRun
      dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hPure
      have hChEq : stTr = childSt := (Prod.mk.inj hPure).2
      subst hChEq
      have hEff := (nestedSacTransfer_balance_effect hTr).2.2 hRecvNeCtrl
      have hBalAfter : sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId =
          sacBalOf req.colTokenId e3.state.store addrs.controllerId + req.colDelivered := by
        rw [hStEq]
        change sacBalOf req.colTokenId stTr.store addrs.controllerId = _
        exact hEff.2.1
      have hFalse : decide (req.minCollateral ≤
          sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId -
            sacBalOf req.colTokenId e3.state.store addrs.controllerId) = false := by
        rw [hBalAfter]
        simp only [decide_eq_false_iff_not]
        omega
      simp [hFalse]
    · rw [hCbFail]; simp
  · have hCondF : (req.debtMarket.isFlashloanable &&
        decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
          req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
          0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = false :=
      Bool.eq_false_iff.mpr hCond
    rw [hCondF, requireCond_false]; simp

/-- Post-finalization WAD USD health enforcement (`strategy_finalize` in `flash_position.rs:153`):
if opening/extending the flash position leaves an unhealthy WAD USD LTV position,
`flashPositionFlow` rejects and `HostBridge.runAtomic` rolls back completely. -/
theorem flashPositionFlow_unhealthy_post_position_rolls_back (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionRequest)
    (hUnhealthy : isHealthyUsdWad
      (req.account.collateral + req.colDelivered) (req.account.debt + req.amount)
      req.account.ltvBps req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = false) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold flashPositionFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  by_cases hCond : (req.debtMarket.isFlashloanable &&
      decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
        req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
        0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = true
  · rw [hCond, requireCond_true]; simp only [bind_ok]
    have hRecvNeCtrl : req.receiverId ≠ addrs.controllerId := by
      rw [Bool.and_eq_true] at hCond
      exact (of_decide_eq_true hCond.2).2.2.2.1
    apply okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _); intro e2
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e3
    rcases okOrPanic_invokeContract e3 req.receiverId "execute_flash_position"
        [caller.value, .u64 (BitVec.ofNat 64 req.accountId), .contractAddress req.debtTokenId,
         StellarAsset.intValue req.amount, StellarAsset.intValue 0,
         StellarAsset.intValue req.amount, .contractAddress addrs.controllerId]
        (do
          nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId)
            (.contract addrs.controllerId) req.colDelivered
          pure RuntimeVal.void) with ⟨resCb, hCb⟩ | hCbFail
    · rw [hCb]; simp only [bind_ok]
      obtain ⟨childSt, _, hRun, hStEq⟩ := invokeContract_elim hCb
      obtain ⟨⟨⟩, stTr, hTr, hPure⟩ := exceptState_bind_ok hRun
      dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hPure
      have hChEq : stTr = childSt := (Prod.mk.inj hPure).2
      subst hChEq
      have hEff := (nestedSacTransfer_balance_effect hTr).2.2 hRecvNeCtrl
      have hDepositEq : sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId -
          sacBalOf req.colTokenId e3.state.store addrs.controllerId = req.colDelivered := by
        rw [hStEq]
        change sacBalOf req.colTokenId stTr.store addrs.controllerId - _ = _
        rw [hEff.2.1]
        change sacBalOf req.colTokenId e3.state.store addrs.controllerId + req.colDelivered -
          sacBalOf req.colTokenId e3.state.store addrs.controllerId = req.colDelivered
        omega
      rw [hDepositEq]
      apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
      apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e5
      apply okOrPanic_bind_fail_panic (okOrPanic_invokeWriteEmit _ _ _ _ _ _ _ _ _); intro e6
      apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
      simp [hUnhealthy]
    · rw [hCbFail]; simp
  · have hCondF : (req.debtMarket.isFlashloanable &&
        decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
          req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
          0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = false :=
      Bool.eq_false_iff.mpr hCond
    rw [hCondF, requireCond_false]; simp

/-- Full accounting, conservation, and storage isolation theorem for leveraged `flashPositionFlow`:
- Exact fee-free debt mint (`fee = 0`, `debtMktOut.cash = cash - amount`,
  `debtMktOut.totalBorrowed = totalBorrowed + amount`, `debtMktOut.revenue` unchanged),
- Exact measured collateral deposit (`colDeposit = req.colDelivered ≥ req.minCollateral > 0`,
  `colMktOut.cash = cash + colDeposit`, `colMktOut.totalSupplied = totalSupplied + colDeposit`),
- Position remains open (`0 < aOut.debt ∧ 0 < aOut.collateral`) and WAD USD healthy
  (`isHealthyUsdWad ... = true`),
- Zero stranded debt or collateral tokens left on `controllerId`,
- Multi-party SAC balance conservation across any `Nodup` party list containing `poolId`,
  `controllerId`, and `receiverId` for BOTH `debtTokenId` and `colTokenId`,
- Persistent storage isolation and `"flash_position"` event emission with `fee = 0`. -/
theorem flashPositionFlow_accounting_conservation_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : FlashPositionRequest)
    (aOut : AccountPositionState) (debtMktOut colMktOut : PoolMarketState)
    (colDeposit fee : Int) (parties : List Auth.ContractId)
    (hDist : addrs.Distinct)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hTokDiff : req.debtTokenId ≠ req.colTokenId)
    (hNodup : parties.Nodup)
    (hPoolIn : addrs.poolId ∈ parties) (hCtrlIn : addrs.controllerId ∈ parties)
    (hRecvIn : req.receiverId ∈ parties)
    (hFlow : flashPositionFlow addrs caller env req =
      ok ((aOut, debtMktOut, colMktOut, colDeposit, fee), next)) :
    req.debtMarket.isFlashloanable = true ∧
    0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
    fee = 0 ∧
    debtMktOut.cash = req.debtMarket.cash - req.amount ∧
    debtMktOut.totalBorrowed = req.debtMarket.totalBorrowed + req.amount ∧
    debtMktOut.revenue = req.debtMarket.revenue ∧
    colDeposit = req.colDelivered ∧
    req.minCollateral ≤ colDeposit ∧ 0 < colDeposit ∧
    colMktOut.cash = req.colMarket.cash + colDeposit ∧
    colMktOut.totalSupplied = req.colMarket.totalSupplied + colDeposit ∧
    colMktOut.revenue = req.colMarket.revenue ∧
    aOut.debt = req.account.debt + req.amount ∧
    aOut.collateral = req.account.collateral + colDeposit ∧
    0 < aOut.debt ∧ 0 < aOut.collateral ∧
    isHealthyUsdWad aOut.collateral aOut.debt aOut.ltvBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId =
      sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.colTokenId next.state.store addrs.controllerId =
      sacBalOf req.colTokenId env.state.store addrs.controllerId ∧
    sumBalances req.debtTokenId next.state.store parties =
      sumBalances req.debtTokenId env.state.store parties ∧
    sumBalances req.colTokenId next.state.store parties =
      sumBalances req.colTokenId env.state.store parties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.debtTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.colTokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "flash_position".toUTF8],
        StellarAsset.intValue 0, false, true⟩] := by
  unfold flashPositionFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hCond := requireCond_eq_ok hC
  rw [Bool.and_eq_true] at hCond
  have hEnabled : req.debtMarket.isFlashloanable = true := hCond.1
  have ⟨hPosAmt, hLeCash, hRecvNePool, hRecvNeCtrl, hPosMinCol, _, _⟩ :=
    of_decide_eq_true hCond.2
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨resCb, hCb, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hMinOk, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hOpenOk, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hHfOk, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, h8, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  -- Distinctness of poolId and controllerId
  have hPoolNeCtrl : addrs.poolId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist
    exact hDist.2.1.1
  -- Step 2 (`pool_borrow`) and Step 2b (`forward`) effects
  obtain ⟨_, _, _, h2Eff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h2
  have h2Ctrl := (h2Eff hPoolNeCtrl).2.1
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 (Ne.symm hRecvNeCtrl)
  -- Step 3 (callback `execute_flash_position`) effects
  obtain ⟨childSt, _, hCbRun, hCbSt⟩ := invokeContract_elim hCb
  obtain ⟨⟨⟩, stTr, hCbTr, hCbPure⟩ := exceptState_bind_ok hCbRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
  have hChEq : stTr = childSt := (Prod.mk.inj hCbPure).2
  subst hChEq
  have hCbColEff := (nestedSacTransfer_balance_effect hCbTr).2.2 hRecvNeCtrl
  have hCbBalCtrl : sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId =
      sacBalOf req.colTokenId e3.state.store addrs.controllerId + req.colDelivered := by
    rw [hCbSt]
    change sacBalOf req.colTokenId stTr.store addrs.controllerId = _
    exact hCbColEff.2.1
  have hDepositEq : sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId -
      sacBalOf req.colTokenId e3.state.store addrs.controllerId = req.colDelivered := by
    omega
  have hMinMet : req.minCollateral ≤
      sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId -
        sacBalOf req.colTokenId e3.state.store addrs.controllerId :=
    of_decide_eq_true (requireCond_eq_ok hMinOk)
  have hCbDebtPres : ∀ p, sacBalOf req.debtTokenId resCb.2.state.store p =
      sacBalOf req.debtTokenId e3.state.store p := by
    intro p; rw [hCbSt]
    exact nestedSacTransfer_preserves_other_token hTokDiff hCbTr p
  have hCbColSum : sumBalances req.colTokenId resCb.2.state.store parties =
      sumBalances req.colTokenId e3.state.store parties := by
    rw [hCbSt]
    simpa [LedgerState.pushAuthFrame, LedgerState.popAuthFrame] using
      nestedSacTransfer_conserves_sum hNodup hRecvIn hCtrlIn hCbTr
  have hCbSlot : ∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      resCb.2.state.store slot = e3.state.store slot := by
    intro slot hNT hNonCol; rw [hCbSt]
    exact nestedSacTransfer_preserves_non_sac_slots hCbTr slot hNT hNonCol
  -- Step 4 (`deposit` to pool + `pool_supply`) effects
  have h5Eff := (sacTransferOn_balance_effect h5).2.2 (Ne.symm hPoolNeCtrl)
  obtain ⟨_, h6Slot, h6Tok, _⟩ := invokeWriteEmit_spec h6
  -- Step 5 (`require_flash_position_still_open` + `strategy_finalize`)
  have ⟨hColPos, hDebtPos⟩ := of_decide_eq_true (requireCond_eq_ok hOpenOk)
  have hHealthy := requireCond_eq_ok hHfOk
  -- Step 6 (`emitEventOn`)
  obtain ⟨e8', h8Eq, _, h8Store, h8Ev⟩ := emitEventOn_spec e7 addrs.controllerId
    [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
  rw [h8Eq] at h8; simp only [ok.injEq] at h8; subst e8'
  -- Zero stranded tokens on `controllerId`
  have hCtrlDebt : sacBalOf req.debtTokenId e8.state.store addrs.controllerId =
      sacBalOf req.debtTokenId env.state.store addrs.controllerId := by
    rw [h8Store,
      storageSetOn_preserves_sacBal (Ne.symm hDebtTok.2.1) h7 addrs.controllerId,
      h6Tok req.debtTokenId hDebtTok.1 addrs.controllerId,
      sacTransferOn_preserves_other_token hTokDiff h5 addrs.controllerId,
      hCbDebtPres addrs.controllerId,
      h3Eff.1, h2Ctrl, requireAuth_preserves_sacBal h1 req.debtTokenId addrs.controllerId]
    omega
  have hCtrlCol : sacBalOf req.colTokenId e8.state.store addrs.controllerId =
      sacBalOf req.colTokenId env.state.store addrs.controllerId := by
    rw [h8Store,
      storageSetOn_preserves_sacBal (Ne.symm hColTok.2.1) h7 addrs.controllerId,
      h6Tok req.colTokenId hColTok.1 addrs.controllerId,
      h5Eff.1, hCbBalCtrl,
      sacTransferOn_preserves_other_token (Ne.symm hTokDiff) h3 addrs.controllerId,
      h2Other req.colTokenId (Ne.symm hTokDiff) hColTok.1 addrs.controllerId,
      requireAuth_preserves_sacBal h1 req.colTokenId addrs.controllerId]
    have hE3Col : sacBalOf req.colTokenId e3.state.store addrs.controllerId =
        sacBalOf req.colTokenId env.state.store addrs.controllerId := by
      rw [sacTransferOn_preserves_other_token (Ne.symm hTokDiff) h3 addrs.controllerId,
        h2Other req.colTokenId (Ne.symm hTokDiff) hColTok.1 addrs.controllerId,
        requireAuth_preserves_sacBal h1 req.colTokenId addrs.controllerId]
    omega
  -- Multi-party SAC balance conservation for BOTH `debtTokenId` and `colTokenId`
  have hDebtSum : sumBalances req.debtTokenId e8.state.store parties =
      sumBalances req.debtTokenId env.state.store parties := by
    rw [h8Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hDebtTok.2.1) h7 p,
      sumBalances_congr fun p _ => h6Tok req.debtTokenId hDebtTok.1 p,
      sacTransferOn_preserves_other_token_sum hTokDiff h5,
      sumBalances_congr fun p _ => hCbDebtPres p,
      sacTransferOn_conserves_sum hNodup hCtrlIn hRecvIn h3,
      h2Sum parties hNodup hPoolIn hCtrlIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
  have hColSum : sumBalances req.colTokenId e8.state.store parties =
      sumBalances req.colTokenId env.state.store parties := by
    rw [h8Store,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hColTok.2.1) h7 p,
      sumBalances_congr fun p _ => h6Tok req.colTokenId hColTok.1 p,
      sacTransferOn_conserves_sum hNodup hCtrlIn hPoolIn h5,
      hCbColSum,
      sacTransferOn_preserves_other_token_sum (Ne.symm hTokDiff) h3,
      sumBalances_congr fun p _ => h2Other req.colTokenId (Ne.symm hTokDiff) hColTok.1 p,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]
  refine ⟨hEnabled, hPosAmt, hLeCash, rfl, rfl, rfl, rfl,
    hDepositEq, hMinMet, by omega, rfl, rfl, rfl, rfl, rfl,
    hDebtPos, hColPos, hHealthy, hCtrlDebt, hCtrlCol, hDebtSum, hColSum,
    fun slot hNT hND hNC hNP1 hNP2 hNCtrl => ?_,
    ⟨e7.state.events.toList, h8Ev⟩⟩
  rw [h8Store, storageSetOn_preserves_other_slots h7 slot hNCtrl,
    h6Slot slot hNP2,
    sacTransferOn_preserves_non_sac_slots h5 slot hNT hNC,
    hCbSlot slot hNT hNC,
    sacTransferOn_preserves_non_sac_slots h3 slot hNT hND,
    h2Slot slot hNT hND hNP1]
  exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
    hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-! ### 4.7 DeFindex Strategy Adapter (`contracts/defindex-strategy/src/lib.rs`) -/

structure DeFindexDepositRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  market : PoolMarketState
  account : AccountPositionState

/-- DeFindex `deposit`: pulls `amount` from vault into `defindexId`, forwards `amount` to `poolId`
(updating Pool market & Controller account), maps `VaultAccount(vault) ↦ accountId` in
`defindexId` persistent storage, and emits `"defindex_deposit"`. -/
def defindexDepositFlow (addrs : ProtocolAddrs) (vault : StellarAsset.Address)
    (env : EnvState) (req : DeFindexDepositRequest) :
    Result ((PoolMarketState × AccountPositionState) × EnvState) := do
  let e1 ← HostBridge.requireAuth env vault
  let () ← requireCond (decide (0 < req.amount))
  -- 1. Pull `amount` from vault into DeFindex strategy contract
  let e2 ← sacTransferOn e1 req.tokenId vault (.contract addrs.defindexId) req.amount
  -- 2. DeFindex strategy forwards `amount` to Pool and records VaultAccount(vault) mapping
  let e3 ← invokeTransferWriteEmit e2 addrs.defindexId "forward_deposit"
    [StellarAsset.intValue req.amount]
    req.tokenId (.contract addrs.defindexId) (.contract addrs.poolId) req.amount
    vaultAccountCodec vault req.accountId
    "defindex_deposit" (StellarAsset.intValue req.amount)
  -- 3. Pool supplies and Controller credits collateral
  let nextMarket : PoolMarketState :=
    { req.market with
      cash := req.market.cash + req.amount
      totalSupplied := req.market.totalSupplied + req.amount }
  let e4 ← invokeWriteEmit e3 addrs.poolId "supply"
    [StellarAsset.intValue req.amount]
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket
    "pool_supply" (StellarAsset.intValue req.amount)
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral + req.amount }
  let e5 ← storageSetOn e4 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  ok ((nextMarket, nextAccount), e5)

theorem defindexDepositFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (vault : SourceAccountAuth.Account) (env : EnvState) (req : DeFindexDepositRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : vault ≠ env.state.auth.source) :
    HostBridge.runAtomic (defindexDepositFlow addrs (.account vault)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [defindexDepositFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem defindexDepositFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : DeFindexDepositRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : defindexDepositFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut), next)) :
    0 < req.amount ∧
    mOut.cash = req.market.cash + req.amount ∧
    aOut.collateral = req.account.collateral + req.amount ∧
    sumBalances req.tokenId next.state.store addrs.allParties =
      sumBalances req.tokenId env.state.store addrs.allParties ∧
    sacBalOf req.tokenId next.state.store addrs.defindexId =
      sacBalOf req.tokenId env.state.store addrs.defindexId ∧
    sacBalOf req.tokenId next.state.store addrs.poolId =
      sacBalOf req.tokenId env.state.store addrs.poolId + req.amount ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey (.contract addrs.userId)⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) := by
  unfold defindexDepositFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hPos, hFlow⟩ := result_bind_ok hFlow
  have hAmtPos : 0 < req.amount := of_decide_eq_true (requireCond_eq_ok hPos)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have hU6 : addrs.userId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  have hP6 : addrs.poolId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  have hD6 : addrs.defindexId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  have hDiffUD : addrs.userId ≠ addrs.defindexId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.1.2.2.2.2.1
  have hDiffDP : addrs.defindexId ≠ addrs.poolId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact Ne.symm hDist.2.1.2.2.2.1
  have hDiffUP : addrs.userId ≠ addrs.poolId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact hDist.1.1
  obtain ⟨_, _, _, h3Diff, h3Sum, _, h3Slot, _⟩ := invokeTransferWriteEmit_spec hTok.2.2.2 h3
  obtain ⟨_, h4Slot, h4Tok, _⟩ := invokeWriteEmit_spec h4
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 hDiffUD
  refine ⟨hAmtPos, rfl, rfl, ?_, ?_, ?_, fun slot hNT hNonSac hNonDef hNonPool hNonCtrl => ?_⟩
  · rw [sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h5 p,
      sumBalances_congr fun p _ => h4Tok req.tokenId hTok.1 p,
      h3Sum addrs.allParties hDist hD6 hP6,
      sacTransferOn_conserves_sum hDist hU6 hD6 h2,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p]
  · rw [storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h5 addrs.defindexId,
      h4Tok req.tokenId hTok.1 addrs.defindexId, (h3Diff hDiffDP).1, h2Eff.2.1,
      requireAuth_preserves_sacBal h1]
    omega
  · rw [storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h5 addrs.poolId,
      h4Tok req.tokenId hTok.1 addrs.poolId, (h3Diff hDiffDP).2.1,
      h2Eff.2.2 addrs.poolId (Ne.symm hDiffUP) (Ne.symm hDiffDP),
      requireAuth_preserves_sacBal h1]
  · rw [storageSetOn_preserves_other_slots h5 slot hNonCtrl,
      h4Slot slot hNonPool, h3Slot slot hNT hNonSac hNonDef,
      sacTransferOn_preserves_non_sac_slots h2 slot hNT hNonSac]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-- Multi-vault isolation for `defindexDepositFlow`: a deposit by `vault₁` writes
`VaultAccount(vault₁) ↦ req.accountId` while leaving `VaultAccount(vault₂)` untouched for every
other vault `vault₂ ≠ vault₁`. -/
theorem defindexDepositFlow_multi_vault_isolation (addrs : ProtocolAddrs)
    (vault₁ vault₂ : StellarAsset.Address) (env next : EnvState) (req : DeFindexDepositRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hVaultNe : vault₂ ≠ vault₁)
    (hFlow : defindexDepositFlow addrs vault₁ env req = ok ((mOut, aOut), next)) :
    SorobanLean.Host.Storage.valueAt next.state.store
      ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩ =
        some (vaultAccountCodec.encodeValue req.accountId) ∧
    next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ =
      env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ := by
  unfold defindexDepositFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have hDefNePool : addrs.defindexId ≠ addrs.poolId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact Ne.symm hDist.2.1.2.2.2.1
  have hDefNeCtrl : addrs.defindexId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact Ne.symm hDist.2.2.1.2.2.1
  obtain ⟨h3Val, h3Slot⟩ := invokeTransferWriteEmit_writes_value h3
  obtain ⟨_, h4Slot, _, _⟩ := invokeWriteEmit_spec h4
  have hKeyNe : vaultAccountCodec.encodeKey vault₂ ≠ vaultAccountCodec.encodeKey vault₁ :=
    fun hEq => hVaultNe (vaultAccountCodec_encodeKey_injective hEq)
  have hSlotNeCtrl : ∀ v : StellarAsset.Address,
      (⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ :=
    fun v hEq => hDefNeCtrl (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
  have hSlotNePool : ∀ v : StellarAsset.Address,
      (⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ :=
    fun v hEq => hDefNePool (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
  have hSlotNeSac : ∀ (v : StellarAsset.Address) (owner : Auth.ContractId),
      (⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩ :=
    fun v owner hEq => hTok.2.2.2 (congrArg SorobanLean.Host.Storage.Slot.contract hEq).symm
  constructor
  · unfold SorobanLean.Host.Storage.valueAt
    rw [storageSetOn_preserves_other_slots h5 _ (hSlotNeCtrl vault₁),
      h4Slot _ (hSlotNePool vault₁)]
    exact h3Val
  · rw [storageSetOn_preserves_other_slots h5 _ (hSlotNeCtrl vault₂),
      h4Slot _ (hSlotNePool vault₂),
      h3Slot _ (by simp) (hSlotNeSac vault₂) (fun hEq => hKeyNe (congrArg SorobanLean.Host.Storage.Slot.key hEq)),
      sacTransferOn_preserves_non_sac_slots h2 _ (by simp) (hSlotNeSac vault₂)]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 _ fun key hEq => by
      have hDur := congrArg SorobanLean.Host.Storage.Slot.durability hEq
      simp [LedgerState.nonceSlot_durability] at hDur

structure DeFindexWithdrawRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  recipient : Auth.ContractId
  market : PoolMarketState
  account : AccountPositionState

/-- DeFindex `withdraw`: verifies `0 < amount ≤ account.collateral`, withdraws from Pool to
`recipient`, enforces HF/LTV solvency, clears `VaultAccount(vault)` on full withdrawal, and
emits `"defindex_withdraw"`. -/
def defindexWithdrawFlow (addrs : ProtocolAddrs) (vault : StellarAsset.Address)
    (env : EnvState) (req : DeFindexWithdrawRequest) :
    Result ((PoolMarketState × AccountPositionState × Bool) × EnvState) := do
  let e1 ← HostBridge.requireAuth env vault
  let () ← requireCond (decide (0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ req.amount ≤ req.market.cash))
  let nextMarket : PoolMarketState :=
    { req.market with
      cash := req.market.cash - req.amount
      totalSupplied := req.market.totalSupplied - req.amount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw"
    [StellarAsset.intValue req.amount]
    req.tokenId (.contract addrs.poolId) (.contract req.recipient) req.amount
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket
    "pool_withdraw" (StellarAsset.intValue req.amount)
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral - req.amount }
  let () ← requireCond nextAccount.isHealthyLtv
  let e3 ← storageSetOn e2 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let isFull := decide (req.amount = req.account.collateral)
  let e4 ← if isFull then storageRemoveOn e3 addrs.defindexId vaultAccountCodec vault else ok e3
  let e5 ← emitEventOn e4 addrs.defindexId [.symbol "defindex_withdraw".toUTF8]
    (StellarAsset.intValue req.amount)
  ok ((nextMarket, nextAccount, isFull), e5)

theorem defindexWithdrawFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (vault : SourceAccountAuth.Account) (env : EnvState) (req : DeFindexWithdrawRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : vault ≠ env.state.auth.source) :
    HostBridge.runAtomic (defindexWithdrawFlow addrs (.account vault)) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [defindexWithdrawFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem defindexWithdrawFlow_insufficient_balance_rollback (addrs : ProtocolAddrs)
    (vault : StellarAsset.Address) (env : EnvState) (req : DeFindexWithdrawRequest)
    (hOver : req.amount > req.account.collateral) :
    HostBridge.runAtomic (defindexWithdrawFlow addrs vault) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold defindexWithdrawFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env vault); intro e1
  have hF : decide (0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ req.amount ≤ req.market.cash) = false := by
    simp; omega
  simp [hF]

theorem defindexWithdrawFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (vault : StellarAsset.Address) (env next : EnvState) (req : DeFindexWithdrawRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState) (isFull : Bool)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hRecIn : req.recipient ∈ addrs.allParties)
    (hFlow : defindexWithdrawFlow addrs vault env req = ok ((mOut, aOut, isFull), next)) :
    0 < req.amount ∧ req.amount ≤ req.account.collateral ∧
    aOut.isHealthyLtv = true ∧
    (isFull = true → aOut.collateral = 0) ∧
    sumBalances req.tokenId next.state.store addrs.allParties =
      sumBalances req.tokenId env.state.store addrs.allParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.defindexId, [.symbol "defindex_withdraw".toUTF8], StellarAsset.intValue req.amount,
        false, true⟩] := by
  unfold defindexWithdrawFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPos, hLeCol, hLeCash⟩ := of_decide_eq_true (requireCond_eq_ok hC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hH, hFlow⟩ := result_bind_ok hFlow
  have hHealthy := requireCond_eq_ok hH
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hP6 : addrs.poolId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  obtain ⟨_, _, _, _, h2Sum, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨e5', h5Eq, _, h5Store, h5Ev⟩ := emitEventOn_spec e4 addrs.defindexId
    [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue req.amount)
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have h4Pres : (∀ p, sacBalOf req.tokenId e4.state.store p = sacBalOf req.tokenId e3.state.store p) ∧
      (∀ slot, slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault⟩ →
        e4.state.store slot = e3.state.store slot) := by
    by_cases hFull : decide (req.amount = req.account.collateral) = true
    · simp only [hFull, ↓reduceIte] at h4
      exact ⟨fun p => storageRemoveOn_preserves_sacBal (Ne.symm hTok.2.2.2) h4 p,
        fun slot hNe => storageRemoveOn_preserves_other_slots h4 slot hNe⟩
    · simp only [ite_eq_right hFull, ok.injEq] at h4
      subst h4; exact ⟨fun _ => rfl, fun _ _ => rfl⟩
  refine ⟨hPos, hLeCol, hHealthy, fun hFull => ?_, ?_,
    fun slot hNT hNonSac hNonPool hNonCtrl hNonDef => ?_,
    ⟨e4.state.events.toList, h5Ev⟩⟩
  · have hEq : req.amount = req.account.collateral := of_decide_eq_true hFull
    dsimp only; omega
  · rw [h5Store, sumBalances_congr fun p _ => h4Pres.1 p,
      sumBalances_congr fun p _ => storageSetOn_preserves_sacBal (Ne.symm hTok.2.1) h3 p,
      h2Sum addrs.allParties hDist hP6 hRecIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p]
  · rw [h5Store, h4Pres.2 slot hNonDef,
      storageSetOn_preserves_other_slots h3 slot hNonCtrl,
      h2Slot slot hNT hNonSac hNonPool]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 slot fun key hEq =>
      hNT (hEq ▸ LedgerState.nonceSlot_durability key)

/-- Multi-vault isolation for `defindexWithdrawFlow`: a full withdrawal by `vault₁` clears
`VaultAccount(vault₁)` (partial withdrawal preserves it), while leaving `VaultAccount(vault₂)`
untouched for every other vault `vault₂ ≠ vault₁`. -/
theorem defindexWithdrawFlow_multi_vault_isolation (addrs : ProtocolAddrs)
    (vault₁ vault₂ : StellarAsset.Address) (env next : EnvState) (req : DeFindexWithdrawRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState) (isFull : Bool)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hVaultNe : vault₂ ≠ vault₁)
    (hFlow : defindexWithdrawFlow addrs vault₁ env req = ok ((mOut, aOut, isFull), next)) :
    (isFull = true →
      next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩ = none) ∧
    (isFull = false →
      next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩ =
        env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩) ∧
    next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ =
      env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ := by
  unfold defindexWithdrawFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hDefNePool : addrs.defindexId ≠ addrs.poolId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact Ne.symm hDist.2.1.2.2.2.1
  have hDefNeCtrl : addrs.defindexId ≠ addrs.controllerId := by
    unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties at hDist
    simp only [List.nodup_cons, List.mem_cons, not_or] at hDist; exact Ne.symm hDist.2.2.1.2.2.1
  obtain ⟨_, _, _, _, _, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨e5', h5Eq, _, h5Store, _⟩ := emitEventOn_spec e4 addrs.defindexId
    [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue req.amount)
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have hKeyNe : vaultAccountCodec.encodeKey vault₂ ≠ vaultAccountCodec.encodeKey vault₁ :=
    fun hEq => hVaultNe (vaultAccountCodec_encodeKey_injective hEq)
  have hSlotPresE3 : ∀ v : StellarAsset.Address,
      e3.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ =
        env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ := by
    intro v
    rw [storageSetOn_preserves_other_slots h3 _
        (fun hEq => hDefNeCtrl (congrArg SorobanLean.Host.Storage.Slot.contract hEq)),
      h2Slot _ (by simp)
        (fun owner hEq => hTok.2.2.2 (congrArg SorobanLean.Host.Storage.Slot.contract hEq).symm)
        (fun hEq => hDefNePool (congrArg SorobanLean.Host.Storage.Slot.contract hEq))]
    exact (HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1).2 _ fun key hEq => by
      have hDur := congrArg SorobanLean.Host.Storage.Slot.durability hEq
      simp [LedgerState.nonceSlot_durability] at hDur
  by_cases hFull : decide (req.amount = req.account.collateral) = true
  · simp only [hFull, ↓reduceIte] at h4
    refine ⟨fun _ => ?_, fun hF => (by rw [hFull] at hF; cases hF), ?_⟩
    · rw [h5Store]; exact storageRemoveOn_clears_slot h4
    · rw [h5Store, storageRemoveOn_preserves_other_slots h4 _
        (fun hEq => hKeyNe (congrArg SorobanLean.Host.Storage.Slot.key hEq))]
      exact hSlotPresE3 vault₂
  · have hFullFalse : decide (req.amount = req.account.collateral) = false :=
      Bool.eq_false_iff.mpr hFull
    simp only [hFullFalse, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h4
    subst h4
    refine ⟨fun hT => (by rw [hFullFalse] at hT; cases hT), fun _ => ?_, ?_⟩
    · rw [h5Store]; exact hSlotPresE3 vault₁
    · rw [h5Store]; exact hSlotPresE3 vault₂

/-- DeFindex `harvest`: requires authorization, rescales RAY `supplyIndex` to 12-decimal PPS
via floor division (`supplyIndex / PPS_SCALE`), moves ZERO tokens, mutates ZERO storage slots,
and emits `"harvest"` (`inSuccessfulCall = true`). -/
def defindexHarvestFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (supplyIndex : Int) : Result (Int × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 ≤ supplyIndex))
  let pps := supplyIndex / PPS_SCALE
  let e2 ← emitEventOn e1 addrs.defindexId [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8]
    (.vector [caller.value, StellarAsset.intValue 0, StellarAsset.intValue pps])
  ok (pps, e2)

theorem defindexHarvestFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (supplyIndex : Int)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (defindexHarvestFlow addrs (.account caller)) env supplyIndex =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [defindexHarvestFlow, requireAuth_source_wrong_account noSigned nonempty wrong]

theorem defindexHarvestFlow_zero_transfer_and_pps_floor (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (supplyIndex pps : Int)
    (hFlow : defindexHarvestFlow addrs caller env supplyIndex = ok (pps, next)) :
    0 ≤ supplyIndex ∧ 0 ≤ pps ∧
    FixedPoint.Spec.IsFloor supplyIndex PPS_SCALE pps ∧
    (∀ tok p, sacBalOf tok next.state.store p = sacBalOf tok env.state.store p) ∧
    (∀ slot, slot.durability ≠ .temporary → next.state.store slot = env.state.store slot) ∧
    next.state.events.toList = env.state.events.toList ++
      [⟨addrs.defindexId, [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8],
        .vector [caller.value, StellarAsset.intValue 0, StellarAsset.intValue pps],
        false, true⟩] := by
  unfold defindexHarvestFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hNonneg : 0 ≤ supplyIndex := of_decide_eq_true (requireCond_eq_ok hC)
  obtain ⟨e2, h2, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨e2', h2Eq, _, h2Store, h2Ev⟩ := emitEventOn_spec e1 addrs.defindexId
    [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8]
    (.vector [caller.value, StellarAsset.intValue 0, StellarAsset.intValue (supplyIndex / PPS_SCALE)])
  rw [h2Eq] at h2; simp only [ok.injEq] at h2; subst e2'
  obtain ⟨hEv1, hSlot1⟩ := HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1
  have hFloor : FixedPoint.Spec.IsFloor supplyIndex PPS_SCALE (supplyIndex / PPS_SCALE) := by
    unfold FixedPoint.Spec.IsFloor PPS_SCALE
    rw [ite_eq_left (by decide)]
    omega
  refine ⟨hNonneg, Int.ediv_nonneg hNonneg (by decide), hFloor,
    fun tok p => by rw [h2Store, requireAuth_preserves_sacBal h1],
    fun slot hNT => by
      rw [h2Store]
      exact hSlot1 slot fun key hEq => hNT (hEq ▸ LedgerState.nonceSlot_durability key),
    by rw [h2Ev, hEv1]⟩

end Strategies

/-! ## 5. Concrete Non-Vacuity Witnesses -/

section NonVacuity

private def wUser : Auth.ContractId := 1#256
private def wPool : Auth.ContractId := 2#256
private def wCtrl : Auth.ContractId := 3#256
private def wSwap : Auth.ContractId := 4#256
private def wFeeR : Auth.ContractId := 5#256
private def wDefx : Auth.ContractId := 6#256
private def wTokA : Auth.ContractId := 10#256
private def wTokB : Auth.ContractId := 11#256

private def wAddrs : ProtocolAddrs := ⟨wUser, wPool, wCtrl, wSwap, wFeeR, wDefx⟩

private def wTime : SorobanLean.Host.Storage.LedgerTime :=
  { sequence := 100, maxLiveUntil := 6311999 }

private def wCtx (cid : Auth.ContractId) : LedgerState.Context :=
  { storage := ⟨cid, fun _ => some .readWrite, 100, 100⟩
    time := wTime
    source := wUser
    ttlContext := ⟨(), fun _ => some .readWrite, 100, 100⟩
    signedAuthorization := none }

private def wContractTtl : ContractTtl.State := fun slot =>
  if slot = ContractTtl.slot (.instance wTokA) ∨ slot = ContractTtl.slot (.instance wTokB) then
    some ⟨.instance .stellarAsset, some 600000⟩
  else none

private def wInitBal (owner : Auth.ContractId) : Int :=
  if owner = wUser then 10000
  else if owner = wPool then 50000
  else if owner = wSwap then 50000
  else 0

private def wStore : LedgerState.Store := fun slot =>
  if slot.contract = wTokA ∨ slot.contract = wTokB then
    if slot.durability = .instance ∧ slot.key = SacMetadata.assetKey then
      some ⟨SacMetadata.encodeAsset .native, none⟩
    else if slot.durability = .instance ∧ slot.key = SacMetadata.metadataKey then
      some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wUser then
      some ⟨SacContractBalance.encode ⟨wInitBal wUser, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wPool then
      some ⟨SacContractBalance.encode ⟨wInitBal wPool, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wCtrl then
      some ⟨SacContractBalance.encode ⟨wInitBal wCtrl, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wSwap then
      some ⟨SacContractBalance.encode ⟨wInitBal wSwap, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wFeeR then
      some ⟨SacContractBalance.encode ⟨wInitBal wFeeR, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wDefx then
      some ⟨SacContractBalance.encode ⟨wInitBal wDefx, true, false⟩, some 600000⟩
    else none
  else none

private def wAuthWithGrants (currentCid invokerCid : Auth.ContractId) (func : String)
    (grants : List (Auth.Tree RuntimeVal)) : SourceAccountAuth.State :=
  let base : SourceAccountAuth.State :=
    { source := wUser
      frames := [⟨invokerCid, "caller", []⟩]
      trackers := []
      invokerTrackers := grants.map (InvokerAuth.Tracker.start invokerCid) }
  base.pushFrame ⟨currentCid, func, []⟩

private def wEnv (currentCid invokerCid : Auth.ContractId) (func : String)
    (grants : List (Auth.Tree RuntimeVal)) : EnvState :=
  { ctx := wCtx currentCid
    state :=
      { store := wStore
        auth := wAuthWithGrants currentCid invokerCid func grants
        contractTtl := wContractTtl
        events := #[]
        signedAuthorization := none } }

private def wTransferGrant (tok src dst : Auth.ContractId) (amt : Int) : Auth.Tree RuntimeVal :=
  .node ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩ []

private def wMarket : PoolMarketState :=
  { cash := 50000, totalSupplied := 50000, totalBorrowed := 0, revenue := 0,
    supplyIndex := 105 * 10^25, borrowIndex := 10^27, flashloanFeeBps := 50,
    isFlashloanable := true }

private def wAccount : AccountPositionState :=
  { owner := wUser, collateral := 0, debt := 0, collateralAlt := 0, debtAlt := 0,
    ltvBps := 7500, ltBps := 8000, colPrice := 1, debtPrice := 1, colAltPrice := 1, debtAltPrice := 1 }

private theorem wAddrs_distinct : wAddrs.Distinct := by
  unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties wAddrs wUser wPool wCtrl wSwap wFeeR wDefx
  decide

private theorem wTokA_disjoint : TokenDisjointFromContracts wAddrs wTokA := by
  unfold TokenDisjointFromContracts wAddrs wTokA wPool wCtrl wSwap wDefx
  decide

private theorem wTokB_disjoint : TokenDisjointFromContracts wAddrs wTokB := by
  unfold TokenDisjointFromContracts wAddrs wTokB wPool wCtrl wSwap wDefx
  decide

private theorem decodeAsset_native :
    SacMetadata.decodeAsset (SacMetadata.encodeAsset .native) = .ok .native := by
  simp [SacMetadata.encodeAsset, SacMetadata.decodeAsset, SacMetadata.symbolValue,
    Pure.pure, Except.pure]

private theorem decodeText_native :
    SacMetadata.decodeText (SacMetadata.encodeText (SacMetadata.text .native)) =
      .ok (SacMetadata.text .native) := by
  simp [SacMetadata.encodeText, SacMetadata.decodeText, SacContractBalance.checkField,
    SacMetadata.symbolValue, Bind.bind, Except.bind, Pure.pure, Except.pure]

private theorem assetKey_ne_metadataKey : SacMetadata.assetKey ≠ SacMetadata.metadataKey := by
  simp [SacMetadata.assetKey, SacMetadata.metadataKey, SacMetadata.symbolValue]

private theorem wStore_sacBal_tok (tok : Auth.ContractId) (hTok : tok = wTokA ∨ tok = wTokB)
    (owner : Auth.ContractId)
    (hOwn : owner = wUser ∨ owner = wPool ∨ owner = wCtrl ∨
            owner = wSwap ∨ owner = wFeeR ∨ owner = wDefx) :
    sacBalOf tok wStore owner = wInitBal owner := by
  have hKeyNe : ∀ a b : Auth.ContractId, a ≠ b → SacContractBalance.key a ≠ SacContractBalance.key b :=
    fun a b hNe hEq => hNe (SacContractBalance.key_injective hEq)
  rcases hOwn with rfl | rfl | rfl | rfl | rfl | rfl
  · have hVal : SorobanLean.Host.Storage.valueAt wStore ⟨tok, .persistent, SacContractBalance.key wUser⟩ =
        some (SacContractBalance.encode ⟨wInitBal wUser, true, false⟩) := by
      simp [SorobanLean.Host.Storage.valueAt, wStore, hTok]
    have hDec := SacContractBalance.decode_encode ⟨wInitBal wUser, true, false⟩
      (by unfold wInitBal SacContractBalance.Fits; decide)
    simp [sacBalOf, hVal, hDec]
  · have hVal : SorobanLean.Host.Storage.valueAt wStore ⟨tok, .persistent, SacContractBalance.key wPool⟩ =
        some (SacContractBalance.encode ⟨wInitBal wPool, true, false⟩) := by
      simp [SorobanLean.Host.Storage.valueAt, wStore, hTok, hKeyNe wPool wUser (by decide)]
    have hDec := SacContractBalance.decode_encode ⟨wInitBal wPool, true, false⟩
      (by unfold wInitBal SacContractBalance.Fits wUser wPool; decide)
    simp [sacBalOf, hVal, hDec]
  · have hVal : SorobanLean.Host.Storage.valueAt wStore ⟨tok, .persistent, SacContractBalance.key wCtrl⟩ =
        some (SacContractBalance.encode ⟨wInitBal wCtrl, true, false⟩) := by
      simp [SorobanLean.Host.Storage.valueAt, wStore, hTok,
        hKeyNe wCtrl wUser (by decide), hKeyNe wCtrl wPool (by decide)]
    have hDec := SacContractBalance.decode_encode ⟨wInitBal wCtrl, true, false⟩
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
    simp [sacBalOf, hVal, hDec]
  · have hVal : SorobanLean.Host.Storage.valueAt wStore ⟨tok, .persistent, SacContractBalance.key wSwap⟩ =
        some (SacContractBalance.encode ⟨wInitBal wSwap, true, false⟩) := by
      simp [SorobanLean.Host.Storage.valueAt, wStore, hTok,
        hKeyNe wSwap wUser (by decide), hKeyNe wSwap wPool (by decide), hKeyNe wSwap wCtrl (by decide)]
    have hDec := SacContractBalance.decode_encode ⟨wInitBal wSwap, true, false⟩
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap; decide)
    simp [sacBalOf, hVal, hDec]
  · have hVal : SorobanLean.Host.Storage.valueAt wStore ⟨tok, .persistent, SacContractBalance.key wFeeR⟩ =
        some (SacContractBalance.encode ⟨wInitBal wFeeR, true, false⟩) := by
      simp [SorobanLean.Host.Storage.valueAt, wStore, hTok,
        hKeyNe wFeeR wUser (by decide), hKeyNe wFeeR wPool (by decide),
        hKeyNe wFeeR wCtrl (by decide), hKeyNe wFeeR wSwap (by decide)]
    have hDec := SacContractBalance.decode_encode ⟨wInitBal wFeeR, true, false⟩
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap wFeeR; decide)
    simp [sacBalOf, hVal, hDec]
  · have hVal : SorobanLean.Host.Storage.valueAt wStore ⟨tok, .persistent, SacContractBalance.key wDefx⟩ =
        some (SacContractBalance.encode ⟨wInitBal wDefx, true, false⟩) := by
      simp [SorobanLean.Host.Storage.valueAt, wStore, hTok,
        hKeyNe wDefx wUser (by decide), hKeyNe wDefx wPool (by decide),
        hKeyNe wDefx wCtrl (by decide), hKeyNe wDefx wSwap (by decide), hKeyNe wDefx wFeeR (by decide)]
    have hDec := SacContractBalance.decode_encode ⟨wInitBal wDefx, true, false⟩
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap wDefx; decide)
    simp [sacBalOf, hVal, hDec]

/-- Invariant certifying that a SAC token `tok` has live `.stellarAsset` TTL, `.native` metadata,
no executable references in storage/TTL, and valid authorized `SacContractBalance` entries
matching `bals` for every protocol party. -/
private structure WellFormedToken (tok : Auth.ContractId) (st : LedgerState.State)
    (bals : Auth.ContractId → Int) : Prop where
  noSigned : st.signedAuthorization = none
  ttlLive : st.contractTtl (ContractTtl.slot (.instance tok)) = some ⟨.instance .stellarAsset, some 600000⟩
  noRef : ∀ cid ref, st.store ⟨cid, .persistent, .executableTag ref⟩ = none
  noRefTtl : ∀ ref, st.contractTtl (ContractTtl.slot (.reference ref)) = none
  hasAsset : st.store ⟨tok, .instance, SacMetadata.assetKey⟩ = some ⟨SacMetadata.encodeAsset .native, none⟩
  hasMeta : st.store ⟨tok, .instance, SacMetadata.metadataKey⟩ = some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
  hasBal : ∀ owner, owner ∈ wAddrs.allParties →
    st.store ⟨tok, .persistent, SacContractBalance.key owner⟩ =
      some ⟨SacContractBalance.encode ⟨bals owner, true, false⟩, some 600000⟩ ∧
    SacContractBalance.Fits (bals owner)

private def updateBal (bals : Auth.ContractId → Int) (src dst : Auth.ContractId) (amt : Int) :
    Auth.ContractId → Int :=
  fun p => if p = src then (if p = dst then bals p else bals p - amt)
           else if p = dst then bals p + amt else bals p

private theorem wStore_wellFormed (tok : Auth.ContractId) (hTok : tok = wTokA ∨ tok = wTokB)
    (auth : SourceAccountAuth.State) :
    WellFormedToken tok
      { store := wStore, auth := auth, contractTtl := wContractTtl, events := #[], signedAuthorization := none }
      wInitBal := by
  have hKeyNe : ∀ a b : Auth.ContractId, a ≠ b → SacContractBalance.key a ≠ SacContractBalance.key b :=
    fun a b hNe hEq => hNe (SacContractBalance.key_injective hEq)
  refine ⟨rfl, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rcases hTok with rfl | rfl <;> simp [wContractTtl]
  · intro cid ref
    simp [wStore, SacContractBalance.key]
  · intro ref
    simp [wContractTtl, ContractTtl.slot]
  · simp [wStore, hTok]
  · simp [wStore, hTok, assetKey_ne_metadataKey.symm]
  · intro owner hIn
    simp only [ProtocolAddrs.allParties, wAddrs, List.mem_cons, List.not_mem_nil, or_false] at hIn
    rcases hIn with rfl | rfl | rfl | rfl | rfl | rfl
    · exact ⟨by simp [wStore, hTok], by unfold wInitBal SacContractBalance.Fits; decide⟩
    · exact ⟨by simp [wStore, hTok, hKeyNe wPool wUser (by decide)],
        by unfold wInitBal SacContractBalance.Fits wUser wPool; decide⟩
    · exact ⟨by simp [wStore, hTok, hKeyNe wCtrl wUser (by decide), hKeyNe wCtrl wPool (by decide)],
        by unfold wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide⟩
    · exact ⟨by simp [wStore, hTok, hKeyNe wSwap wUser (by decide), hKeyNe wSwap wPool (by decide),
          hKeyNe wSwap wCtrl (by decide)],
        by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap; decide⟩
    · exact ⟨by simp [wStore, hTok, hKeyNe wFeeR wUser (by decide), hKeyNe wFeeR wPool (by decide),
          hKeyNe wFeeR wCtrl (by decide), hKeyNe wFeeR wSwap (by decide)],
        by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap wFeeR; decide⟩
    · exact ⟨by simp [wStore, hTok, hKeyNe wDefx wUser (by decide), hKeyNe wDefx wPool (by decide),
          hKeyNe wDefx wCtrl (by decide), hKeyNe wDefx wSwap (by decide), hKeyNe wDefx wFeeR (by decide)],
        by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap wDefx; decide⟩

private theorem wellFormed_of_other_contract_store {tok : Auth.ContractId} {st st' : LedgerState.State}
    {bals : Auth.ContractId → Int} (hWf : WellFormedToken tok st bals)
    (hNoSigned : st'.signedAuthorization = none)
    (hTtl : st'.contractTtl = st.contractTtl)
    (hNoRef : ∀ cid ref, st'.store ⟨cid, .persistent, .executableTag ref⟩ = none)
    (hStore : ∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
      slot.contract = tok → st'.store slot = st.store slot) :
    WellFormedToken tok st' bals :=
  ⟨hNoSigned, by rw [hTtl]; exact hWf.ttlLive, hNoRef,
    fun ref => by rw [hTtl]; exact hWf.noRefTtl ref,
    by rw [hStore _ rfl]; exact hWf.hasAsset,
    by rw [hStore _ rfl]; exact hWf.hasMeta,
    fun owner hIn => by rw [hStore _ rfl]; exact hWf.hasBal owner hIn⟩

private theorem sacExtend_wellFormed {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (hWf : WellFormedToken tok st bals) :
    StellarAsset.extend (wCtx tok) st = .ok st := by
  have hEff : LedgerState.effectiveReferences st.store st.contractTtl (ContractTtl.slot (.instance tok)) =
      some ⟨.instance .stellarAsset, some 600000⟩ := by
    rw [LedgerState.effectiveReferences, LedgerState.projectReferences]
    exact hWf.ttlLive
  have hEffRaw : LedgerState.effectiveReferences st.store st.contractTtl
      ⟨(), .persistent, .instance tok⟩ = some ⟨.instance .stellarAsset, some 600000⟩ := hEff
  have hInst : ContractTtl.extendInstance (wCtx tok).ttlContext
      (LedgerState.effectiveReferences st.store st.contractTtl) wTime tok 103680 120960 =
      .ok (LedgerState.effectiveReferences st.store st.contractTtl) := by
    unfold ContractTtl.extendInstance ContractTtl.extendEntry
    dsimp only
    rw [SorobanLean.Host.Storage.extend_contract_data_ttl_spec]
    have hOrd : ¬ ((120960 : UInt32).toNat < (103680 : UInt32).toNat) := by decide
    have hPrep : SorobanLean.Host.Storage.prepareTtl (wCtx tok).ttlContext
        (LedgerState.effectiveReferences st.store st.contractTtl) wTime
        ((wCtx tok).ttlContext.slot .persistent (.instance tok)) 120960 =
        .ok ⟨.instance .stellarAsset, 600000⟩ := by
      unfold SorobanLean.Host.Storage.prepareTtl
      have hEnf : SorobanLean.Host.Storage.enforce (wCtx tok).ttlContext
          ((wCtx tok).ttlContext.slot .persistent (.instance tok)) .readOnly = .ok () := by
        simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, wCtx]
      have hSlotEq : (wCtx tok).ttlContext.slot .persistent (.instance tok) =
          ⟨(), .persistent, .instance tok⟩ := rfl
      rw [hEnf, hSlotEq, hEffRaw]
      simp [wTime]
    have hGe : ¬ (({ value := ContractTtl.Payload.instance .stellarAsset, liveUntil := 600000 } :
        SorobanLean.Host.Storage.TtlEntry ContractTtl.Payload).remaining wTime ≤ (103680 : UInt32).toNat) := by
      dsimp only [SorobanLean.Host.Storage.TtlEntry.remaining, wTime]; decide
    simp only [hOrd, ↓reduceIte]
    rw [hPrep]
    dsimp only [Except.map, Except.mapError]
    rw [ite_eq_right (fun h => absurd h hGe)]
    simp
  have hLoad : ContractTtl.loadInstance (wCtx tok).ttlContext
      (LedgerState.effectiveReferences st.store st.contractTtl) tok = .ok .stellarAsset := by
    apply ContractTtl.load_instance_present _ _ _ _ (some 600000)
    · simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, wCtx, ContractTtl.slot]
    · exact hEff
  have hBoth : ContractTtl.extendBoth (wCtx tok).ttlContext
      (LedgerState.effectiveReferences st.store st.contractTtl) wTime tok 103680 120960 =
      .ok (LedgerState.effectiveReferences st.store st.contractTtl) := by
    unfold ContractTtl.extendBoth ContractTtl.extendCode ContractTtl.extendExecutable
    simp only [hInst, hLoad, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have hEffEq : LedgerState.effectiveReferences st.store st.contractTtl = st.contractTtl := by
    funext slot
    rcases slot with ⟨c, dur, key⟩
    cases dur <;> cases key <;> try rfl
    rename_i ref
    rcases ref with ⟨ow, tag⟩
    cases ow with
    | contractAddress cid =>
      simp only [LedgerState.effectiveReferences, LedgerState.projectReferences,
        LedgerState.slotOfRef, LedgerState.projectStorage, LedgerState.refOfSlot]
      have hTtlNone := hWf.noRefTtl ⟨.contractAddress cid, tag⟩
      rw [hTtlNone]
      simp [hWf.noRef cid tag]
    | _ => rfl
  unfold StellarAsset.extend
  dsimp only
  have hBoth' : ContractTtl.extendBoth (wCtx tok).ttlContext
      (LedgerState.effectiveReferences st.store st.contractTtl) (wCtx tok).time (wCtx tok).contractId
      (6 * 17280) (7 * 17280) =
      .ok (LedgerState.effectiveReferences st.store st.contractTtl) := hBoth
  rw [hBoth', hEffEq]
  simp [Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure]

private theorem sacSpend_unfold (ctx : LedgerState.StorageContext) (time : SorobanLean.Host.Storage.LedgerTime)
    (store : LedgerState.Store) (owner : Auth.ContractId) (amount : Int)
    (authRequired : SacContractBalance.IssuerFlag) :
    SacContractBalance.spend ctx time store owner amount authRequired =
      ((do unless ← SacContractBalance.authorized ctx store owner authRequired do throw (.hostError 0 11)) >>=
       fun _ =>
         do
           match ← SacContractBalance.read ctx store owner with
           | none =>
             if amount > 0 then throw (.hostError 0 10)
             else return store
           | some value =>
             if value.amount < amount then throw (.hostError 0 10)
             let updated := value.amount - amount
             if SacContractBalance.Fits updated then
               (do
                 let updatedStore ← (SorobanLean.Host.Storage.putContractData ctx store .persistent
                   (SacContractBalance.key owner)
                   (SacContractBalance.encode { value with amount := updated })).mapError HostError.ofStorageError
                 SacContractBalance.extend ctx time updatedStore owner)
             else throw (.hostError 0 12)) := rfl

private theorem sacReceive_unfold (ctx : LedgerState.StorageContext) (time : SorobanLean.Host.Storage.LedgerTime)
    (store : LedgerState.Store) (owner : Auth.ContractId) (amount : Int)
    (authRequired clawbackEnabled : SacContractBalance.IssuerFlag) :
    SacContractBalance.receive ctx time store owner amount authRequired clawbackEnabled =
      ((do unless ← SacContractBalance.authorized ctx store owner authRequired do throw (.hostError 0 11)) >>=
       fun _ =>
         do
           let value ← match ← SacContractBalance.read ctx store owner with
             | none => (clawbackEnabled ()).map fun flag => (⟨0, true, flag⟩ : SacContractBalance.BalanceValue)
             | some value => pure value
           let updated := value.amount + amount
           if SacContractBalance.Fits updated then
             (do
               let updatedStore ← (SorobanLean.Host.Storage.putContractData ctx store .persistent
                 (SacContractBalance.key owner)
                 (SacContractBalance.encode { value with amount := updated })).mapError HostError.ofStorageError
               SacContractBalance.extend ctx time updatedStore owner)
           else throw (.hostError 0 12)) := rfl

private theorem transferEvent_unfold (ctx : LedgerState.Context) (state : LedgerState.State)
    (sender destination : StellarAsset.Address) (mux : Option (BitVec 64)) (quantity : Int) :
    StellarAsset.transferEvent ctx state sender destination mux quantity = (do
      let data := StellarAsset.amountData quantity mux
      let transfer := ([SacMetadata.symbolValue "transfer", sender.value, destination.value], data)
      let (topics, payload) ←
        if sender = destination then pure transfer
        else if ← ((SacMetadata.asset ctx.storage state.store).bind fun asset =>
            pure (match sender with | .account id => SacClassic.isIssuer asset id | .contract _ => false)) then
          pure ([SacMetadata.symbolValue "mint", destination.value], data)
        else if ← ((SacMetadata.asset ctx.storage state.store).bind fun asset =>
            pure (match destination with | .account id => SacClassic.isIssuer asset id | .contract _ => false)) then
          pure ([SacMetadata.symbolValue "burn", sender.value], StellarAsset.intValue quantity)
        else pure transfer
      let metadata ← SacMetadata.metadata ctx.storage state.store
      return Events.record state.events ctx.contractId (topics ++ [.string metadata.name]) payload) := rfl

private theorem sacBalanceRead_wellFormed {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (hWf : WellFormedToken tok st bals)
    {owner : Auth.ContractId} (hOwn : owner ∈ wAddrs.allParties) :
    SacContractBalance.read (wCtx tok).storage st.store owner =
      .ok (some ⟨bals owner, true, false⟩) := by
  obtain ⟨hSlot, hFits⟩ := hWf.hasBal owner hOwn
  have hRaw : SacContractBalance.readRaw (wCtx tok).storage st.store owner =
      .ok (some (SacContractBalance.encode ⟨bals owner, true, false⟩)) := by
    simp [SacContractBalance.readRaw, SacContractBalance.readLedgerSlot,
      SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
      SorobanLean.Host.Storage.Context.slot, SorobanLean.Host.Storage.valueAt,
      wCtx, hSlot, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have hDec : SacContractBalance.decode (SacContractBalance.encode ⟨bals owner, true, false⟩) =
      .ok ⟨bals owner, true, false⟩ := SacContractBalance.decode_encode ⟨bals owner, true, false⟩ hFits
  simp [SacContractBalance.read, hRaw, hDec, Bind.bind, Except.bind, Option.mapM, Functor.map, Except.map]

private theorem sacBalanceExtend_noop (tok owner : Auth.ContractId) (store : LedgerState.Store)
    (v : RuntimeVal) (hSlot : store ⟨tok, .persistent, SacContractBalance.key owner⟩ = some ⟨v, some 600000⟩) :
    SacContractBalance.extend (wCtx tok).storage wTime store owner = .ok store := by
  unfold SacContractBalance.extend
  rw [SorobanLean.Host.Storage.extend_contract_data_ttl_spec]
  have hOrd : ¬ (SacContractBalance.balanceExtension.toNat < SacContractBalance.balanceThreshold.toNat) := by
    unfold SacContractBalance.balanceExtension SacContractBalance.balanceThreshold; decide
  have hPrep : SorobanLean.Host.Storage.prepareTtl (wCtx tok).storage store wTime
      ((wCtx tok).storage.slot .persistent (SacContractBalance.key owner)) SacContractBalance.balanceExtension =
      .ok ⟨v, 600000⟩ := by
    unfold SorobanLean.Host.Storage.prepareTtl
    have hEnf : SorobanLean.Host.Storage.enforce (wCtx tok).storage
        ((wCtx tok).storage.slot .persistent (SacContractBalance.key owner)) .readOnly = .ok () := by
      simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, wCtx]
    have hSlotEq : (wCtx tok).storage.slot .persistent (SacContractBalance.key owner) =
        ⟨tok, .persistent, SacContractBalance.key owner⟩ := rfl
    rw [hEnf, hSlotEq, hSlot]
    simp [wTime]
  have hGe : ¬ (({ value := v, liveUntil := 600000 } :
      SorobanLean.Host.Storage.TtlEntry RuntimeVal).remaining wTime ≤ SacContractBalance.balanceThreshold.toNat) := by
    dsimp only [SorobanLean.Host.Storage.TtlEntry.remaining, wTime, SacContractBalance.balanceThreshold]; decide
  simp only [hOrd, ↓reduceIte]
  rw [hPrep]
  dsimp only [Except.map, Except.mapError]
  rw [ite_eq_right (fun h => absurd h hGe)]
  simp

private theorem sacPutAndExtend_wellFormed (tok owner : Auth.ContractId) (store : LedgerState.Store)
    (vOld vNew : RuntimeVal)
    (hSlot : store ⟨tok, .persistent, SacContractBalance.key owner⟩ = some ⟨vOld, some 600000⟩) :
    let store' := SorobanLean.Host.Storage.updateSlot store
      ⟨tok, .persistent, SacContractBalance.key owner⟩ (some ⟨vNew, some 600000⟩)
    ((SorobanLean.Host.Storage.putContractData (wCtx tok).storage store .persistent
        (SacContractBalance.key owner) vNew).mapError HostError.ofStorageError >>=
      fun updatedStore => SacContractBalance.extend (wCtx tok).storage wTime updatedStore owner) =
      .ok store' := by
  intro store'
  have hPut : SorobanLean.Host.Storage.putContractData (wCtx tok).storage store .persistent
      (SacContractBalance.key owner) vNew = .ok store' := by
    simp [store', SorobanLean.Host.Storage.putContractData, SorobanLean.Host.Storage.enforce,
      SorobanLean.Host.Storage.Access.permits, SorobanLean.Host.Storage.Context.slot,
      wCtx, hSlot, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have hSlot' : store' ⟨tok, .persistent, SacContractBalance.key owner⟩ = some ⟨vNew, some 600000⟩ := by
    simp [store']
  rw [hPut]
  simp only [Except.mapError]
  exact sacBalanceExtend_noop tok owner store' vNew hSlot'

private theorem sacSpend_wellFormed {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (hWf : WellFormedToken tok st bals)
    {src : Auth.ContractId} (hSrc : src ∈ wAddrs.allParties) {amt : Int}
    (hLe : amt ≤ bals src) (hFits : SacContractBalance.Fits (bals src - amt)) :
    let store' := SorobanLean.Host.Storage.updateSlot st.store
      ⟨tok, .persistent, SacContractBalance.key src⟩
      (some ⟨SacContractBalance.encode ⟨bals src - amt, true, false⟩, some 600000⟩)
    StellarAsset.spend (wCtx tok) st (.contract src) amt = .ok { st with store := store' } := by
  intro store'
  have hRead := sacBalanceRead_wellFormed hWf hSrc
  have hAuth : ∀ f, SacContractBalance.authorized (wCtx tok).storage st.store src f = .ok true :=
    fun f => SacContractBalance.authorized_present _ _ _ f _ hRead
  have hNotLt : ¬ (bals src < amt) := Int.not_lt.mpr hLe
  have hPutExt := sacPutAndExtend_wellFormed tok src st.store
    (SacContractBalance.encode ⟨bals src, true, false⟩)
    (SacContractBalance.encode ⟨bals src - amt, true, false⟩)
    (hWf.hasBal src hSrc).1
  unfold StellarAsset.spend
  dsimp only
  rw [sacSpend_unfold]
  simp only [hAuth, hRead, hNotLt, hFits, ↓reduceIte, Bind.bind, Except.bind, Pure.pure, Except.pure]
  change (Except.map (fun store => { st with store })
    ((SorobanLean.Host.Storage.putContractData (wCtx tok).storage st.store .persistent
        (SacContractBalance.key src)
        (SacContractBalance.encode ⟨bals src - amt, true, false⟩)).mapError HostError.ofStorageError >>=
      fun updatedStore => SacContractBalance.extend (wCtx tok).storage wTime updatedStore src)) =
    .ok { st with store := store' }
  rw [hPutExt]; rfl

private theorem sacReceive_wellFormed {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (hWf : WellFormedToken tok st bals)
    {dst : Auth.ContractId} (hDst : dst ∈ wAddrs.allParties) {amt : Int}
    (hFits : SacContractBalance.Fits (bals dst + amt)) :
    let store' := SorobanLean.Host.Storage.updateSlot st.store
      ⟨tok, .persistent, SacContractBalance.key dst⟩
      (some ⟨SacContractBalance.encode ⟨bals dst + amt, true, false⟩, some 600000⟩)
    StellarAsset.receive (wCtx tok) st (.contract dst) amt = .ok { st with store := store' } := by
  intro store'
  have hRead := sacBalanceRead_wellFormed hWf hDst
  have hAuth : ∀ f, SacContractBalance.authorized (wCtx tok).storage st.store dst f = .ok true :=
    fun f => SacContractBalance.authorized_present _ _ _ f _ hRead
  have hPutExt := sacPutAndExtend_wellFormed tok dst st.store
    (SacContractBalance.encode ⟨bals dst, true, false⟩)
    (SacContractBalance.encode ⟨bals dst + amt, true, false⟩)
    (hWf.hasBal dst hDst).1
  unfold StellarAsset.receive
  dsimp only
  rw [sacReceive_unfold]
  simp only [hAuth, hRead, hFits, ↓reduceIte, Bind.bind, Except.bind, Pure.pure, Except.pure]
  change (Except.map (fun store => { st with store })
    ((SorobanLean.Host.Storage.putContractData (wCtx tok).storage st.store .persistent
        (SacContractBalance.key dst)
        (SacContractBalance.encode ⟨bals dst + amt, true, false⟩)).mapError HostError.ofStorageError >>=
      fun updatedStore => SacContractBalance.extend (wCtx tok).storage wTime updatedStore dst)) =
    .ok { st with store := store' }
  rw [hPutExt]; rfl

private theorem wellFormed_updateSlot_bal {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (hWf : WellFormedToken tok st bals)
    (who : Auth.ContractId) {newBal : Int} (hFits : SacContractBalance.Fits newBal) :
    let store' := SorobanLean.Host.Storage.updateSlot st.store
      ⟨tok, .persistent, SacContractBalance.key who⟩
      (some ⟨SacContractBalance.encode ⟨newBal, true, false⟩, some 600000⟩)
    WellFormedToken tok { st with store := store' }
      (fun p => if p = who then newBal else bals p) := by
  intro store'
  refine ⟨hWf.noSigned, hWf.ttlLive, ?_, hWf.noRefTtl, ?_, ?_, ?_⟩
  · intro cid ref
    have hNe : (⟨cid, .persistent, .executableTag ref⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨tok, .persistent, SacContractBalance.key who⟩ := by
      intro h; cases h
    simp [store', SorobanLean.Host.Storage.updateSlot, hNe, hWf.noRef cid ref]
  · have hNe : (⟨tok, .instance, SacMetadata.assetKey⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨tok, .persistent, SacContractBalance.key who⟩ := by
      intro h; cases h
    simp [store', SorobanLean.Host.Storage.updateSlot, hNe, hWf.hasAsset]
  · have hNe : (⟨tok, .instance, SacMetadata.metadataKey⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨tok, .persistent, SacContractBalance.key who⟩ := by
      intro h; cases h
    simp [store', SorobanLean.Host.Storage.updateSlot, hNe, hWf.hasMeta]
  · intro owner hIn
    by_cases hEq : owner = who
    · subst hEq
      exact ⟨by simp [store'], by simpa using hFits⟩
    · have hSlotNe : (⟨tok, .persistent, SacContractBalance.key owner⟩ :
          SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨tok, .persistent, SacContractBalance.key who⟩ := by
        intro h; injection h with _ _ hK; exact hEq (SacContractBalance.key_injective hK)
      simp [store', SorobanLean.Host.Storage.updateSlot, hSlotNe, hEq]
      exact hWf.hasBal owner hIn

private theorem transferEvent_wellFormed {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (hWf : WellFormedToken tok st bals)
    (src dst : Auth.ContractId) (amt : Int) :
    ∃ evs, StellarAsset.transferEvent (wCtx tok) st (.contract src) (.contract dst) none amt = .ok evs := by
  have hAsset : SacMetadata.asset (wCtx tok).storage st.store = .ok .native := by
    have hRaw : SacMetadata.read (wCtx tok).storage st.store SacMetadata.assetKey =
        .ok (SacMetadata.encodeAsset .native) := by
      simp [SacMetadata.read, SorobanLean.Host.Storage.getContractData,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.Context.slot, SorobanLean.Host.Storage.valueAt, wCtx,
        hWf.hasAsset, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
    simp [SacMetadata.asset, hRaw, decodeAsset_native, Except.bind]
  have hMeta : SacMetadata.metadata (wCtx tok).storage st.store = .ok (SacMetadata.text .native) := by
    have hRaw : SacMetadata.read (wCtx tok).storage st.store SacMetadata.metadataKey =
        .ok (SacMetadata.encodeText (SacMetadata.text .native)) := by
      simp [SacMetadata.read, SorobanLean.Host.Storage.getContractData,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.Context.slot, SorobanLean.Host.Storage.valueAt, wCtx,
        hWf.hasMeta, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
    simp [SacMetadata.metadata, hRaw, decodeText_native, Except.bind]
  rw [transferEvent_unfold]
  refine ⟨Events.record st.events (wCtx tok).contractId
    ([SacMetadata.symbolValue "transfer", (StellarAsset.Address.contract src).value,
      (StellarAsset.Address.contract dst).value] ++ [.string (SacMetadata.text .native).name])
    (StellarAsset.amountData amt none), ?_⟩
  by_cases hEq : (StellarAsset.Address.contract src = .contract dst)
  · simp [hEq, hAsset, hMeta, Bind.bind, Except.bind, Pure.pure, Except.pure]
  · simp [hEq, hAsset, hMeta, Bind.bind, Except.bind, Pure.pure, Except.pure]

private theorem sacTransferStep_wellFormed_ok {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} {src dst : Auth.ContractId} {amt : Int}
    {auth' : SourceAccountAuth.State}
    (hWf : WellFormedToken tok st bals)
    (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ bals src)
    (hFitsSrc : SacContractBalance.Fits (bals src - amt))
    (hFitsDst : SacContractBalance.Fits (bals dst + amt))
    (hAuth : StellarAsset.authorize st (.contract src) (some (wCtx tok)) = .ok { st with auth := auth' }) :
    ∃ st',
      sacTransferStep (wCtx tok) st (.contract src) (.contract dst) amt = .ok st' ∧
      WellFormedToken tok st' (updateBal bals src dst amt) ∧
      st'.auth = auth' ∧
      st'.contractTtl = st.contractTtl ∧
      st'.signedAuthorization = none ∧
      (∀ slot, slot.contract ≠ tok → st'.store slot = st.store slot) := by
  let stAuth : LedgerState.State := { st with auth := auth' }
  have hWfAuth : WellFormedToken tok stAuth bals :=
    ⟨hWf.noSigned, hWf.ttlLive, hWf.noRef, hWf.noRefTtl, hWf.hasAsset, hWf.hasMeta, hWf.hasBal⟩
  have hExt : StellarAsset.extend (wCtx tok) stAuth = .ok stAuth := sacExtend_wellFormed hWfAuth
  have hSpend := sacSpend_wellFormed hWfAuth hSrc hLe hFitsSrc
  let stSpent : LedgerState.State := { stAuth with
    store := SorobanLean.Host.Storage.updateSlot st.store
      ⟨tok, .persistent, SacContractBalance.key src⟩
      (some ⟨SacContractBalance.encode ⟨bals src - amt, true, false⟩, some 600000⟩) }
  have hWfSpent : WellFormedToken tok stSpent (fun p => if p = src then bals src - amt else bals p) :=
    wellFormed_updateSlot_bal hWfAuth src hFitsSrc
  have hDstBalEq : (fun p => if p = src then bals src - amt else bals p) dst = bals dst := by
    simp [Ne.symm hNe]
  have hFitsDst' : SacContractBalance.Fits ((fun p => if p = src then bals src - amt else bals p) dst + amt) := by
    rwa [hDstBalEq]
  have hRecv := sacReceive_wellFormed hWfSpent hDst hFitsDst'
  let stRecv : LedgerState.State := { stSpent with
    store := SorobanLean.Host.Storage.updateSlot stSpent.store
      ⟨tok, .persistent, SacContractBalance.key dst⟩
      (some ⟨SacContractBalance.encode ⟨(if dst = src then bals src - amt else bals dst) + amt, true, false⟩,
        some 600000⟩) }
  have hWfRecv0 := wellFormed_updateSlot_bal hWfSpent dst hFitsDst'
  have hBalFunEq : (fun p => if p = dst then (if dst = src then bals src - amt else bals dst) + amt
      else if p = src then bals src - amt else bals p) = updateBal bals src dst amt := by
    funext p
    unfold updateBal
    by_cases hPs : p = src
    · subst hPs; simp [hNe]
    · by_cases hPd : p = dst
      · subst hPd; simp [Ne.symm hNe]
      · simp [hPs, hPd]
  have hWfRecv : WellFormedToken tok stRecv (updateBal bals src dst amt) := by
    simpa [hBalFunEq] using hWfRecv0
  obtain ⟨evs, hEv⟩ := transferEvent_wellFormed hWfRecv src dst amt
  have hNotLt : ¬ (amt < 0) := Int.not_lt.mpr hNonneg
  refine ⟨{ stRecv with events := evs }, ?_, ?_, rfl, rfl, hWf.noSigned, ?_⟩
  · unfold sacTransferStep
    simp only [hNotLt, ↓reduceIte, Bind.bind, Except.bind, Pure.pure, Except.pure]
    rw [hAuth]; dsimp only
    rw [show StellarAsset.extend (wCtx tok) { st with auth := auth' } = .ok stAuth from hExt]; dsimp only
    rw [show StellarAsset.spend (wCtx tok) stAuth (.contract src) amt = .ok stSpent from hSpend]; dsimp only
    rw [show StellarAsset.receive (wCtx tok) stSpent (.contract dst) amt = .ok stRecv from hRecv]; dsimp only
    rw [hEv]
  · exact ⟨hWfRecv.noSigned, hWfRecv.ttlLive, hWfRecv.noRef, hWfRecv.noRefTtl,
      hWfRecv.hasAsset, hWfRecv.hasMeta, hWfRecv.hasBal⟩
  · intro slot hSlotNe
    have hNe1 : slot ≠ ⟨tok, .persistent, SacContractBalance.key dst⟩ := fun h => hSlotNe (by rw [h])
    have hNe2 : slot ≠ ⟨tok, .persistent, SacContractBalance.key src⟩ := fun h => hSlotNe (by rw [h])
    simp [stRecv, stSpent, SorobanLean.Host.Storage.updateSlot, hNe1, hNe2]

private theorem authorizeContract_direct_invoker (auth : SourceAccountAuth.State) (caller : Auth.ContractId)
    {cur inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hFrames : auth.frames = cur :: inv :: rest)
    (hCall : inv.isContractCall = true) (hWho : inv.contract = caller) :
    SourceAccountAuth.authorizeContract auth caller .current = .ok auth := by
  cases auth with
  | mk src fr tr itr =>
    simp only at hFrames
    subst hFrames
    simp [SourceAccountAuth.authorizeContract, InvokerAuth.tryAuthorize, hCall, hWho]

private theorem requireAuth_direct_invoker (env : EnvState) (caller : Auth.ContractId)
    {cur inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hNoSigned : env.state.signedAuthorization = none)
    (hFrames : env.state.auth.frames = cur :: inv :: rest)
    (hCall : inv.isContractCall = true) (hWho : inv.contract = caller) :
    HostBridge.requireAuth env (.contract caller) = ok env := by
  have hAC := authorizeContract_direct_invoker env.state.auth caller hFrames hCall hWho
  have hStep : LedgerState.authorizeAddress env.ctx env.state (.contract caller) .current = .ok env.state := by
    unfold LedgerState.authorizeAddress
    rw [hNoSigned]; dsimp only
    rw [hAC]; simp [Except.mapError, Except.map]
    cases hS : env.state; simp only [hS] at hNoSigned; simp [hNoSigned]
  unfold HostBridge.requireAuth HostBridge.liftHost
  simp only [StellarAsset.Address.toStrKey, hStep, Except.map]

private theorem authorize_direct_invoker (st : LedgerState.State) (caller : Auth.ContractId)
    (ctx : LedgerState.Context)
    {cur inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hNoSigned : st.signedAuthorization = none)
    (hFrames : st.auth.frames = cur :: inv :: rest)
    (hCall : inv.isContractCall = true) (hWho : inv.contract = caller) :
    StellarAsset.authorize st (.contract caller) (some ctx) = .ok st := by
  have hAC := authorizeContract_direct_invoker st.auth caller hFrames hCall hWho
  unfold StellarAsset.authorize LedgerState.authorizeAddressOpt
  simp only [StellarAsset.Address.toStrKey, hNoSigned]
  rw [hAC]; simp [Except.mapError, Except.map]
  cases hS : st; simp only [hS] at hNoSigned; simp [hNoSigned]

private theorem consumeFirst_append_of_skip {pre : InvokerAuth.TrackerSet}
    {cur : Option Auth.ContractId} {who : Auth.ContractId} {args : Auth.Args RuntimeVal}
    {tail nextTail : InvokerAuth.TrackerSet}
    (hSkip : ∀ t ∈ pre, t.grantor ≠ who)
    (hTail : InvokerAuth.consumeFirst cur who args tail = some nextTail) :
    InvokerAuth.consumeFirst cur who args (pre ++ tail) = some (pre ++ nextTail) := by
  induction pre with
  | nil => exact hTail
  | cons hd tl ih =>
    have hHd : hd.tryMatch cur who args = none := by
      simp [InvokerAuth.Tracker.tryMatch, hSkip hd List.mem_cons_self]
    have hTl : InvokerAuth.consumeFirst cur who args (tl ++ tail) = some (tl ++ nextTail) :=
      ih (fun t ht => hSkip t (List.mem_cons_of_mem hd ht))
    show Auth.consumeFirst (·.tryMatch cur who args) (hd :: (tl ++ tail)) = some (hd :: (tl ++ nextTail))
    unfold Auth.consumeFirst
    rw [hHd]; dsimp only
    change Option.map (List.cons hd) (InvokerAuth.consumeFirst cur who args (tl ++ tail)) = some (hd :: (tl ++ nextTail))
    rw [hTl]; rfl

private theorem authorize_grant_suffix (st : LedgerState.State) (grantor : Auth.ContractId)
    (ctx : LedgerState.Context)
    {cur inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    {pre : InvokerAuth.TrackerSet} {tracker : InvokerAuth.Tracker} {parents : List (Auth.Frame RuntimeVal)}
    (hNoSigned : st.signedAuthorization = none)
    (hFrames : st.auth.frames = cur :: inv :: rest)
    (hIndirect : inv.contract ≠ grantor)
    (hCurCall : cur.isContractCall = true) (hCurNe : cur.contract ≠ grantor)
    (hList : st.auth.invokerTrackers = pre ++ [tracker])
    (hSkip : ∀ t ∈ pre, t.grantor ≠ grantor)
    (hGrantor : tracker.grantor = grantor)
    (hConsumed : tracker.invocation.consumed = [])
    (hRoot : tracker.invocation.root.invocation = cur)
    (hTFrames : tracker.invocation.frames = ⟨cur, none⟩ :: parents)
    (hParents : Auth.nearestMatched parents = none) :
    let nextInv : Auth.Tracker RuntimeVal :=
      { tracker.invocation with
        consumed := [[]]
        frames := ⟨cur, some []⟩ :: parents }
    StellarAsset.authorize st (.contract grantor) (some ctx) =
      .ok { st with auth := { st.auth with invokerTrackers := pre ++ [{ tracker with invocation := nextInv }] } } := by
  intro nextInv
  have hNotDirect : (inv.isContractCall && inv.contract == grantor) = false := by simp [hIndirect]
  have hCurFrame : cur.contractFrame? = some cur.contract := by
    simp [Auth.Invocation.contractFrame?, hCurCall]
  have hExt : tracker.invocation.extendMatch true .current = some ([], nextInv) := by
    simp [Auth.Tracker.extendMatch, hTFrames, hParents, hConsumed, Auth.select,
      Auth.Invocation.withArgs, hRoot, nextInv]
  have hMatch : tracker.tryMatch cur.contractFrame? grantor .current =
      some ([], { tracker with invocation := nextInv }) := by
    simp [InvokerAuth.Tracker.tryMatch, hCurFrame, hGrantor, hCurNe, hExt]
  have hSingle : InvokerAuth.consumeFirst cur.contractFrame? grantor .current [tracker] =
      some [{ tracker with invocation := nextInv }] := by
    simp [InvokerAuth.consumeFirst, Auth.consumeFirst, hMatch]
  have hConsume := consumeFirst_append_of_skip hSkip hSingle
  simp [StellarAsset.authorize, LedgerState.authorizeAddressOpt, hNoSigned,
    SourceAccountAuth.authorizeContract, InvokerAuth.tryAuthorize,
    hFrames, hNotDirect, hList, hConsume,
    Except.mapError, Except.map, StellarAsset.Address.toStrKey]

private theorem ledgerCall_ok {st childSt : LedgerState.State} {callee : Auth.ContractId}
    {func : String} {args : List RuntimeVal} {res : RuntimeVal}
    {body : ExceptT HostError (StateM LedgerState.State) RuntimeVal}
    (hReentry : LedgerState.reentryDistance st.activeFrames callee = none)
    (hRun : body.run (LedgerState.pushAuthFrame ⟨callee, func, args⟩ st) = (.ok res, childSt)) :
    LedgerState.call .prohibited callee func args body st =
      (.ok res, LedgerState.popAuthFrame childSt) := by
  have hCheck : LedgerState.checkReentry .prohibited st.activeFrames callee = .ok () := by
    simp [LedgerState.checkReentry, hReentry]
  unfold LedgerState.call
  rw [hCheck]
  simp only [ExceptT.run] at hRun
  simp [ExceptT.run, hRun]

private theorem afterFailedChild_eq_self (auth : SourceAccountAuth.State)
    (hExp : InvokerAuth.expire auth.invokerTrackers = auth.invokerTrackers) :
    auth.afterFailedChild = auth := by
  cases auth; simp [SourceAccountAuth.State.afterFailedChild] at hExp ⊢; exact hExp

private theorem nestedSacTransfer_direct_ok {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (src dst : Auth.ContractId) (amt : Int)
    {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hWf : WellFormedToken tok st bals)
    (hReentry : LedgerState.reentryDistance st.auth.frames tok = none)
    (hFrames : st.auth.frames = inv :: rest)
    (hInvCall : inv.isContractCall = true) (hInvSrc : inv.contract = src)
    (hTrackers : InvokerAuth.expire st.auth.invokerTrackers = st.auth.invokerTrackers)
    (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ bals src)
    (hFitsSrc : SacContractBalance.Fits (bals src - amt))
    (hFitsDst : SacContractBalance.Fits (bals dst + amt)) :
    ∃ st',
      (nestedSacTransfer (wCtx tok) tok (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WellFormedToken tok st' (updateBal bals src dst amt) ∧
      st'.auth = st.auth ∧
      st'.contractTtl = st.contractTtl ∧
      st'.signedAuthorization = none ∧
      (∀ slot, slot.contract ≠ tok → st'.store slot = st.store slot) := by
  let curInv : Auth.Invocation RuntimeVal :=
    ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩
  let entered := LedgerState.pushAuthFrame curInv st
  have hNoSignedE : entered.signedAuthorization = none := by
    simp [entered, LedgerState.pushAuthFrame, hWf.noSigned]
  have hWfE : WellFormedToken tok entered bals :=
    ⟨hNoSignedE, hWf.ttlLive, hWf.noRef, hWf.noRefTtl, hWf.hasAsset, hWf.hasMeta, hWf.hasBal⟩
  have hEnteredFrames : entered.auth.frames = curInv :: inv :: rest := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hFrames]
  have hAuthE : StellarAsset.authorize entered (.contract src) (some (wCtx tok)) = .ok entered :=
    authorize_direct_invoker entered src (wCtx tok) hNoSignedE hEnteredFrames hInvCall hInvSrc
  obtain ⟨st1, hStep, hWf1, hAuth1, hTtl1, hNoS1, hOther1⟩ :=
    sacTransferStep_wellFormed_ok hWfE hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst hAuthE
  have hCtxEq : withContractCtx (wCtx tok) tok = wCtx tok := by
    unfold withContractCtx wCtx; rfl
  let stepBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
    LedgerState.liftExcept fun s =>
      (sacTransferStep (withContractCtx (wCtx tok) tok) s (.contract src) (.contract dst) amt).map (RuntimeVal.void, ·)
  have hBody : stepBody.run entered = (.ok .void, st1) := by
    simp [stepBody, LedgerState.liftExcept, ExceptT.run, hCtxEq, hStep, Except.map]
  have hActiveReentry : LedgerState.reentryDistance st.activeFrames tok = none := by
    simpa [LedgerState.State.activeFrames, hWf.noSigned] using hReentry
  have hCall := ledgerCall_ok hActiveReentry hBody
  have hPopAuth : (LedgerState.popAuthFrame st1).auth = st.auth := by
    change st1.auth.popFrame = st.auth
    rw [hAuth1]
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants]
    exact afterFailedChild_eq_self st.auth hTrackers
  have hPopNoS : (LedgerState.popAuthFrame st1).signedAuthorization = none := by
    simp [LedgerState.popAuthFrame, hNoS1]
  refine ⟨LedgerState.popAuthFrame st1, ?_, ?_, hPopAuth, hTtl1, hPopNoS, hOther1⟩
  · unfold nestedSacTransfer
    simp only [ExceptT.run, StellarAsset.Address.value]
    dsimp only [stepBody] at hCall
    rw [hCall]
  · exact ⟨hPopNoS, hWf1.ttlLive, hWf1.noRef, hWf1.noRefTtl,
      hWf1.hasAsset, hWf1.hasMeta, hWf1.hasBal⟩

private theorem nestedSacTransfer_grant_ok {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (src dst : Auth.ContractId) (amt : Int)
    {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    {pre : InvokerAuth.TrackerSet} {parents : List (Auth.Frame RuntimeVal)}
    (hWf : WellFormedToken tok st bals)
    (hReentry : LedgerState.reentryDistance st.auth.frames tok = none)
    (hFrames : st.auth.frames = inv :: rest)
    (hIndirect : inv.contract ≠ src) (hTokNeSrc : tok ≠ src)
    (hTrackers : st.auth.invokerTrackers =
      pre ++ [⟨src, { root := wTransferGrant tok src dst amt, consumed := [], frames := parents }⟩])
    (hSkip : ∀ t ∈ pre, t.grantor ≠ src)
    (hParents : Auth.nearestMatched parents = none)
    (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ bals src)
    (hFitsSrc : SacContractBalance.Fits (bals src - amt))
    (hFitsDst : SacContractBalance.Fits (bals dst + amt)) :
    let finalTrackers :=
      InvokerAuth.expire (pre ++ [⟨src, { root := wTransferGrant tok src dst amt, consumed := [[]], frames := parents }⟩])
    ∃ st',
      (nestedSacTransfer (wCtx tok) tok (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WellFormedToken tok st' (updateBal bals src dst amt) ∧
      st'.auth = { st.auth with invokerTrackers := finalTrackers } ∧
      st'.contractTtl = st.contractTtl ∧
      st'.signedAuthorization = none ∧
      (∀ slot, slot.contract ≠ tok → st'.store slot = st.store slot) := by
  intro finalTrackers
  let curInv : Auth.Invocation RuntimeVal :=
    ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩
  let entered := LedgerState.pushAuthFrame curInv st
  have hNoSignedE : entered.signedAuthorization = none := by
    simp [entered, LedgerState.pushAuthFrame, hWf.noSigned]
  have hWfE : WellFormedToken tok entered bals :=
    ⟨hNoSignedE, hWf.ttlLive, hWf.noRef, hWf.noRefTtl, hWf.hasAsset, hWf.hasMeta, hWf.hasBal⟩
  have hCurCall : curInv.isContractCall = true := by
    simp [curInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]
  have hEnteredFrames : entered.auth.frames = curInv :: inv :: rest := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hFrames]
  have hEnteredTrackers : entered.auth.invokerTrackers =
      (pre.map (·.push curInv)) ++
      [⟨src, { root := wTransferGrant tok src dst amt, consumed := [], frames := ⟨curInv, none⟩ :: parents }⟩] := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
      InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push, hTrackers, curInv]
  have hSkipE : ∀ t ∈ pre.map (·.push curInv), t.grantor ≠ src := by
    intro t ht
    obtain ⟨t0, ht0, rfl⟩ := List.mem_map.mp ht
    exact hSkip t0 ht0
  have hAuthE := authorize_grant_suffix entered src (wCtx tok) hNoSignedE
    hEnteredFrames hIndirect hCurCall hTokNeSrc hEnteredTrackers hSkipE rfl rfl rfl rfl hParents
  obtain ⟨st1, hStep, hWf1, hAuth1, hTtl1, hNoS1, hOther1⟩ :=
    sacTransferStep_wellFormed_ok hWfE hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst hAuthE
  have hCtxEq : withContractCtx (wCtx tok) tok = wCtx tok := by
    unfold withContractCtx wCtx; rfl
  let stepBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
    LedgerState.liftExcept fun s =>
      (sacTransferStep (withContractCtx (wCtx tok) tok) s (.contract src) (.contract dst) amt).map (RuntimeVal.void, ·)
  have hBody : stepBody.run entered = (.ok .void, st1) := by
    simp [stepBody, LedgerState.liftExcept, ExceptT.run, hCtxEq, hStep, Except.map]
  have hActiveReentry : LedgerState.reentryDistance st.activeFrames tok = none := by
    simpa [LedgerState.State.activeFrames, hWf.noSigned] using hReentry
  have hCall := ledgerCall_ok hActiveReentry hBody
  have hPopAuth : (LedgerState.popAuthFrame st1).auth = { st.auth with invokerTrackers := finalTrackers } := by
    change st1.auth.popFrame = { st.auth with invokerTrackers := finalTrackers }
    rw [hAuth1]
    cases hA : st.auth with
    | mk s fr tr itr =>
      simp only [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
        SourceAccountAuth.State.popFrame, List.map_map, Function.comp_def, List.drop_succ_cons, List.drop_zero,
        Auth.Tracker.pop_push, List.map_id', InvokerAuth.popTrackers, List.map_append,
        List.map_cons, List.map_nil, InvokerAuth.Tracker.pop_push, finalTrackers, hA]
      simp [InvokerAuth.Tracker.pop, Auth.Tracker.pop]
  have hPopNoS : (LedgerState.popAuthFrame st1).signedAuthorization = none := by
    simp [LedgerState.popAuthFrame, hNoS1]
  refine ⟨LedgerState.popAuthFrame st1, ?_, ?_, hPopAuth, hTtl1, hPopNoS, hOther1⟩
  · unfold nestedSacTransfer
    simp only [ExceptT.run, StellarAsset.Address.value]
    dsimp only [stepBody] at hCall
    rw [hCall]
  · exact ⟨hPopNoS, hWf1.ttlLive, hWf1.noRef, hWf1.noRefTtl,
      hWf1.hasAsset, hWf1.hasMeta, hWf1.hasBal⟩

private theorem sacTransferOn_direct_ok {tok : Auth.ContractId} {env : EnvState}
    {bals : Auth.ContractId → Int} (src dst : Auth.ContractId) (amt : Int)
    {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hCtx : env.ctx = wCtx env.ctx.contractId)
    (hWf : WellFormedToken tok env.state bals)
    (hReentry : LedgerState.reentryDistance env.state.auth.frames tok = none)
    (hFrames : env.state.auth.frames = inv :: rest)
    (hInvCall : inv.isContractCall = true) (hInvSrc : inv.contract = src)
    (hTrackers : InvokerAuth.expire env.state.auth.invokerTrackers = env.state.auth.invokerTrackers)
    (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ bals src)
    (hFitsSrc : SacContractBalance.Fits (bals src - amt))
    (hFitsDst : SacContractBalance.Fits (bals dst + amt)) :
    ∃ next,
      sacTransferOn env tok (.contract src) (.contract dst) amt = ok next ∧
      next.ctx = env.ctx ∧
      WellFormedToken tok next.state (updateBal bals src dst amt) ∧
      next.state.auth = env.state.auth ∧
      next.state.contractTtl = env.state.contractTtl ∧
      next.state.signedAuthorization = none ∧
      (∀ slot, slot.contract ≠ tok → next.state.store slot = env.state.store slot) := by
  let curInv : Auth.Invocation RuntimeVal :=
    ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩
  let entered := LedgerState.pushAuthFrame curInv env.state
  have hNoSignedE : entered.signedAuthorization = none := by
    simp [entered, LedgerState.pushAuthFrame, hWf.noSigned]
  have hWfE : WellFormedToken tok entered bals :=
    ⟨hNoSignedE, hWf.ttlLive, hWf.noRef, hWf.noRefTtl, hWf.hasAsset, hWf.hasMeta, hWf.hasBal⟩
  have hEnteredFrames : entered.auth.frames = curInv :: inv :: rest := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hFrames]
  have hAuthE : StellarAsset.authorize entered (.contract src) (some (wCtx tok)) = .ok entered :=
    authorize_direct_invoker entered src (wCtx tok) hNoSignedE hEnteredFrames hInvCall hInvSrc
  obtain ⟨st1, hStep, hWf1, hAuth1, hTtl1, hNoS1, hOther1⟩ :=
    sacTransferStep_wellFormed_ok hWfE hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst hAuthE
  have hCtxEq : withContractCtx env.ctx tok = wCtx tok := by
    rw [hCtx]; unfold withContractCtx wCtx; rfl
  let stepBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
    LedgerState.liftExcept fun s =>
      (sacTransferStep (withContractCtx env.ctx tok) s (.contract src) (.contract dst) amt).map (RuntimeVal.void, ·)
  have hBody : stepBody.run entered = (.ok .void, st1) := by
    simp [stepBody, LedgerState.liftExcept, ExceptT.run, hCtxEq, hStep, Except.map]
  have hActiveReentry : LedgerState.reentryDistance env.state.activeFrames tok = none := by
    simpa [LedgerState.State.activeFrames, hWf.noSigned] using hReentry
  have hCall := ledgerCall_ok hActiveReentry hBody
  have hPopAuth : (LedgerState.popAuthFrame st1).auth = env.state.auth := by
    change st1.auth.popFrame = env.state.auth
    rw [hAuth1]
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants]
    exact afterFailedChild_eq_self env.state.auth hTrackers
  have hPopNoS : (LedgerState.popAuthFrame st1).signedAuthorization = none := by
    simp [LedgerState.popAuthFrame, hNoS1]
  refine ⟨{ env with state := LedgerState.popAuthFrame st1 }, ?_, rfl,
    ⟨hPopNoS, hWf1.ttlLive, hWf1.noRef, hWf1.noRefTtl, hWf1.hasAsset, hWf1.hasMeta, hWf1.hasBal⟩,
    hPopAuth, hTtl1, hPopNoS, hOther1⟩
  unfold sacTransferOn HostBridge.invokeContract HostBridge.liftHost
  simp only [StellarAsset.Address.value]
  dsimp only [stepBody] at hCall
  rw [hCall]; simp only [Except.map, bind_ok]

private theorem sacTransferOn_grant_ok {tok : Auth.ContractId} {env : EnvState}
    {bals : Auth.ContractId → Int} (src dst : Auth.ContractId) (amt : Int)
    {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    {parents : List (Auth.Frame RuntimeVal)}
    (hCtx : env.ctx = wCtx env.ctx.contractId)
    (hWf : WellFormedToken tok env.state bals)
    (hReentry : LedgerState.reentryDistance env.state.auth.frames tok = none)
    (hFrames : env.state.auth.frames = inv :: rest)
    (hIndirect : inv.contract ≠ src) (hTokNeSrc : tok ≠ src)
    (hTrackers : env.state.auth.invokerTrackers =
      [⟨src, { root := wTransferGrant tok src dst amt, consumed := [], frames := parents }⟩])
    (hParents : Auth.nearestMatched parents = none)
    (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ bals src)
    (hFitsSrc : SacContractBalance.Fits (bals src - amt))
    (hFitsDst : SacContractBalance.Fits (bals dst + amt)) :
    let finalTrackers :=
      InvokerAuth.expire [⟨src, { root := wTransferGrant tok src dst amt, consumed := [[]], frames := parents }⟩]
    ∃ next,
      sacTransferOn env tok (.contract src) (.contract dst) amt = ok next ∧
      next.ctx = env.ctx ∧
      WellFormedToken tok next.state (updateBal bals src dst amt) ∧
      next.state.auth = { env.state.auth with invokerTrackers := finalTrackers } ∧
      next.state.contractTtl = env.state.contractTtl ∧
      next.state.signedAuthorization = none ∧
      (∀ slot, slot.contract ≠ tok → next.state.store slot = env.state.store slot) := by
  intro finalTrackers
  let curInv : Auth.Invocation RuntimeVal :=
    ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩
  let entered := LedgerState.pushAuthFrame curInv env.state
  have hNoSignedE : entered.signedAuthorization = none := by
    simp [entered, LedgerState.pushAuthFrame, hWf.noSigned]
  have hWfE : WellFormedToken tok entered bals :=
    ⟨hNoSignedE, hWf.ttlLive, hWf.noRef, hWf.noRefTtl, hWf.hasAsset, hWf.hasMeta, hWf.hasBal⟩
  have hCurCall : curInv.isContractCall = true := by
    simp [curInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]
  have hEnteredFrames : entered.auth.frames = curInv :: inv :: rest := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hFrames]
  have hEnteredTrackers : entered.auth.invokerTrackers =
      [] ++ [⟨src, { root := wTransferGrant tok src dst amt, consumed := [], frames := ⟨curInv, none⟩ :: parents }⟩] := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
      InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push, hTrackers, curInv]
  have hAuthE := authorize_grant_suffix entered src (wCtx tok) hNoSignedE
    hEnteredFrames hIndirect hCurCall hTokNeSrc hEnteredTrackers (by simp) rfl rfl rfl rfl hParents
  obtain ⟨st1, hStep, hWf1, hAuth1, hTtl1, hNoS1, hOther1⟩ :=
    sacTransferStep_wellFormed_ok hWfE hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst hAuthE
  have hCtxEq : withContractCtx env.ctx tok = wCtx tok := by
    rw [hCtx]; unfold withContractCtx wCtx; rfl
  let stepBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
    LedgerState.liftExcept fun s =>
      (sacTransferStep (withContractCtx env.ctx tok) s (.contract src) (.contract dst) amt).map (RuntimeVal.void, ·)
  have hBody : stepBody.run entered = (.ok .void, st1) := by
    simp [stepBody, LedgerState.liftExcept, ExceptT.run, hCtxEq, hStep, Except.map]
  have hActiveReentry : LedgerState.reentryDistance env.state.activeFrames tok = none := by
    simpa [LedgerState.State.activeFrames, hWf.noSigned] using hReentry
  have hCall := ledgerCall_ok hActiveReentry hBody
  have hPopAuth : (LedgerState.popAuthFrame st1).auth = { env.state.auth with invokerTrackers := finalTrackers } := by
    change st1.auth.popFrame = { env.state.auth with invokerTrackers := finalTrackers }
    rw [hAuth1]
    cases hA : env.state.auth with
    | mk s fr tr itr =>
      simp only [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
        SourceAccountAuth.State.popFrame, List.map_map, Function.comp_def, List.drop_succ_cons, List.drop_zero,
        Auth.Tracker.pop_push, List.map_id', InvokerAuth.popTrackers, List.nil_append,
        List.map_cons, List.map_nil, finalTrackers, hA]
      simp [InvokerAuth.Tracker.pop, Auth.Tracker.pop]
  have hPopNoS : (LedgerState.popAuthFrame st1).signedAuthorization = none := by
    simp [LedgerState.popAuthFrame, hNoS1]
  refine ⟨{ env with state := LedgerState.popAuthFrame st1 }, ?_, rfl,
    ⟨hPopNoS, hWf1.ttlLive, hWf1.noRef, hWf1.noRefTtl, hWf1.hasAsset, hWf1.hasMeta, hWf1.hasBal⟩,
    hPopAuth, hTtl1, hPopNoS, hOther1⟩
  unfold sacTransferOn HostBridge.invokeContract HostBridge.liftHost
  simp only [StellarAsset.Address.value]
  dsimp only [stepBody] at hCall
  rw [hCall]; simp only [Except.map, bind_ok]

private theorem nestedStorageSet_ok {Key Value DecodeError : Type}
    (ctx : LedgerState.Context) (st : LedgerState.State) (contractId : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value)
    (hCtx : ctx = wCtx ctx.contractId) :
    let slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal :=
      ⟨contractId, .persistent, codec.encodeKey key⟩
    let liveUntil := match st.store slot with
      | some previous => previous.liveUntilLedger
      | none => (wCtx contractId).storage.ttlForNewEntry .persistent
    let store' := SorobanLean.Host.Storage.updateSlot st.store slot (some ⟨codec.encodeValue value, liveUntil⟩)
    (nestedStorageSet ctx contractId codec key value).run st = (.ok (), { st with store := store' }) := by
  intro slot liveUntil store'
  have hCtxEq : withContractCtx ctx contractId = wCtx contractId := by
    rw [hCtx]; unfold withContractCtx wCtx; rfl
  have hEnf : SorobanLean.Host.Storage.enforce (wCtx contractId).storage slot .readWrite = .ok () := by
    simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, wCtx]
  have hSlotEq : (wCtx contractId).storage.slot .persistent (codec.encodeKey key) = slot := rfl
  have hPut : SorobanLean.Host.Storage.putContractData (wCtx contractId).storage st.store .persistent
      (codec.encodeKey key) (codec.encodeValue value) = .ok store' := by
    unfold SorobanLean.Host.Storage.putContractData
    simp only [hSlotEq, hEnf, Bind.bind, Except.bind, Pure.pure, Except.pure]
    dsimp only [store', liveUntil]
    cases st.store slot <;> rfl
  unfold nestedStorageSet
  simp only [ExceptT.run, hCtxEq, Storage.set, hPut]

private theorem storageSetOn_ok {Key Value DecodeError : Type}
    (env : EnvState) (contractId : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value)
    (hCtx : env.ctx = wCtx env.ctx.contractId) :
    ∃ next,
      storageSetOn env contractId codec key value = ok next ∧
      next.ctx = env.ctx ∧
      next.state.auth = env.state.auth ∧
      next.state.contractTtl = env.state.contractTtl ∧
      next.state.signedAuthorization = env.state.signedAuthorization ∧
      (∀ slot, slot ≠ ⟨contractId, .persistent, codec.encodeKey key⟩ → next.state.store slot = env.state.store slot) := by
  have hCtxEq : withContractCtx env.ctx contractId = wCtx contractId := by
    rw [hCtx]; unfold withContractCtx wCtx; rfl
  let slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal :=
    ⟨contractId, .persistent, codec.encodeKey key⟩
  let liveUntil := match env.state.store slot with
    | some previous => previous.liveUntilLedger
    | none => (wCtx contractId).storage.ttlForNewEntry .persistent
  let store' := SorobanLean.Host.Storage.updateSlot env.state.store slot (some ⟨codec.encodeValue value, liveUntil⟩)
  have hEnf : SorobanLean.Host.Storage.enforce (wCtx contractId).storage slot .readWrite = .ok () := by
    simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, wCtx]
  have hSlotEq : (wCtx contractId).storage.slot .persistent (codec.encodeKey key) = slot := rfl
  have hPut : SorobanLean.Host.Storage.putContractData (wCtx contractId).storage env.state.store
      .persistent (codec.encodeKey key) (codec.encodeValue value) = .ok store' := by
    unfold SorobanLean.Host.Storage.putContractData
    simp only [hSlotEq, hEnf, Bind.bind, Except.bind, Pure.pure, Except.pure]
    dsimp only [store', liveUntil]
    cases env.state.store slot <;> rfl
  refine ⟨{ env with state := { env.state with store := store' } }, ?_, rfl, rfl, rfl, rfl, ?_⟩
  · unfold storageSetOn HostBridge.storageSet withContractEnv
    simp only [hCtxEq, Storage.set, hPut, bind_ok]
  · intro other hNe
    exact (SorobanLean.Host.Storage.put_contract_data_effect _ _ _ _ _ _ hPut).2.2 other
      (by simpa [SorobanLean.Host.Storage.Context.slot, wCtx] using hNe)

private theorem invokeWriteEmit_ok {Key Value DecodeError : Type}
    (env : EnvState) (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value) (topic : String) (evData : RuntimeVal)
    (hCtx : env.ctx = wCtx env.ctx.contractId)
    (hNoSigned : env.state.signedAuthorization = none)
    (hReentry : LedgerState.reentryDistance env.state.auth.frames calleeId = none)
    (hTrackers : InvokerAuth.expire env.state.auth.invokerTrackers = env.state.auth.invokerTrackers)
    (hNotExec : ∀ ref, codec.encodeKey key ≠ RuntimeVal.executableTag ref) :
    ∃ next,
      invokeWriteEmit env calleeId func args codec key value topic evData = ok next ∧
      next.ctx = env.ctx ∧
      next.state.auth = env.state.auth ∧
      next.state.contractTtl = env.state.contractTtl ∧
      next.state.signedAuthorization = none ∧
      (∀ cid ref, env.state.store ⟨cid, .persistent, .executableTag ref⟩ = none →
        next.state.store ⟨cid, .persistent, .executableTag ref⟩ = none) ∧
      (∀ slot, slot.contract ≠ calleeId → next.state.store slot = env.state.store slot) := by
  let entered := LedgerState.pushAuthFrame ⟨calleeId, func, args⟩ env.state
  have hSet := nestedStorageSet_ok env.ctx entered calleeId codec key value hCtx
  set store1 := SorobanLean.Host.Storage.updateSlot entered.store
    ⟨calleeId, .persistent, codec.encodeKey key⟩
    (some ⟨codec.encodeValue value, match entered.store ⟨calleeId, .persistent, codec.encodeKey key⟩ with
      | some previous => previous.liveUntilLedger
      | none => (wCtx calleeId).storage.ttlForNewEntry .persistent⟩)
  let s1 : LedgerState.State := { entered with store := store1 }
  let s2 : LedgerState.State := { s1 with
    events := Events.record s1.events calleeId [.symbol topic.toUTF8] evData }
  have hBody : (do
      nestedStorageSet env.ctx calleeId codec key value
      nestedEmitEvent calleeId [.symbol topic.toUTF8] evData
      pure RuntimeVal.void).run entered = (.ok .void, s2) := by
    simp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind,
      Pure.pure, ExceptT.pure]
    have hSet' : nestedStorageSet env.ctx calleeId codec key value entered = (.ok (), s1) := hSet
    rw [hSet']
    rfl
  have hActiveReentry : LedgerState.reentryDistance env.state.activeFrames calleeId = none := by
    simpa [LedgerState.State.activeFrames, hNoSigned] using hReentry
  have hCall := ledgerCall_ok hActiveReentry hBody
  have hPopAuth : (LedgerState.popAuthFrame s2).auth = env.state.auth := by
    change (env.state.auth.pushFrame _).popFrame = env.state.auth
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants]
    exact afterFailedChild_eq_self env.state.auth hTrackers
  have hPopNoS : (LedgerState.popAuthFrame s2).signedAuthorization = none := by
    simp [LedgerState.popAuthFrame, s2, s1, entered, LedgerState.pushAuthFrame, hNoSigned]
  refine ⟨{ env with state := LedgerState.popAuthFrame s2 }, ?_, rfl, hPopAuth, rfl, hPopNoS, ?_, ?_⟩
  · unfold invokeWriteEmit HostBridge.invokeContract HostBridge.liftHost
    simp only [hCall, Except.map, bind_ok]
  · intro cid ref hNone
    have hNe : (⟨cid, .persistent, .executableTag ref⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨calleeId, .persistent, codec.encodeKey key⟩ := by
      intro h; injection h with _ _ hK; exact hNotExec ref hK.symm
    simp [LedgerState.popAuthFrame, s2, s1, store1, entered, LedgerState.pushAuthFrame,
      SorobanLean.Host.Storage.updateSlot, hNe, hNone]
  · intro slot hSlotNe
    have hNe : slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ := fun h => hSlotNe (by rw [h])
    simp [LedgerState.popAuthFrame, s2, s1, store1, entered, LedgerState.pushAuthFrame,
      SorobanLean.Host.Storage.updateSlot, hNe]

private theorem invokeTransferWriteEmit_direct_ok {Key Value DecodeError : Type}
    {tok : Auth.ContractId} {bals : Auth.ContractId → Int}
    (env : EnvState) (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (dst : Auth.ContractId) (amt : Int)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value) (topic : String) (evData : RuntimeVal)
    (hCtx : env.ctx = wCtx env.ctx.contractId)
    (hWf : WellFormedToken tok env.state bals)
    (hReentryCallee : LedgerState.reentryDistance env.state.auth.frames calleeId = none)
    (hReentryTok : LedgerState.reentryDistance (⟨calleeId, func, args⟩ :: env.state.auth.frames) tok = none)
    (hTokNeCallee : tok ≠ calleeId)
    (hFuncCall : (Auth.Invocation.mk calleeId func args).isContractCall = true)
    (hTrackers : InvokerAuth.expire env.state.auth.invokerTrackers = env.state.auth.invokerTrackers)
    (hTrackersPush : InvokerAuth.expire (InvokerAuth.pushTrackers env.state.auth.invokerTrackers ⟨calleeId, func, args⟩) =
      InvokerAuth.pushTrackers env.state.auth.invokerTrackers ⟨calleeId, func, args⟩)
    (hCalleeIn : calleeId ∈ wAddrs.allParties) (hDstIn : dst ∈ wAddrs.allParties) (hNe : calleeId ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ bals calleeId)
    (hFitsSrc : SacContractBalance.Fits (bals calleeId - amt))
    (hFitsDst : SacContractBalance.Fits (bals dst + amt))
    (hNotExec : ∀ ref, codec.encodeKey key ≠ RuntimeVal.executableTag ref) :
    ∃ next,
      invokeTransferWriteEmit env calleeId func args tok (.contract calleeId) (.contract dst) amt
        codec key value topic evData = ok next ∧
      next.ctx = env.ctx ∧
      WellFormedToken tok next.state (updateBal bals calleeId dst amt) ∧
      next.state.auth = env.state.auth ∧
      next.state.contractTtl = env.state.contractTtl ∧
      next.state.signedAuthorization = none ∧
      (∀ slot, slot.contract ≠ tok → slot.contract ≠ calleeId → next.state.store slot = env.state.store slot) := by
  let entered := LedgerState.pushAuthFrame ⟨calleeId, func, args⟩ env.state
  have hNoSignedE : entered.signedAuthorization = none := by
    simp [entered, LedgerState.pushAuthFrame, hWf.noSigned]
  have hWfE : WellFormedToken tok entered bals :=
    ⟨hNoSignedE, hWf.ttlLive, hWf.noRef, hWf.noRefTtl, hWf.hasAsset, hWf.hasMeta, hWf.hasBal⟩
  obtain ⟨s1, hTr, hWf1, hAuth1, hTtl1, hNoS1, hOther1⟩ :=
    nestedSacTransfer_direct_ok calleeId dst amt hWfE hReentryTok rfl hFuncCall rfl hTrackersPush
      hCalleeIn hDstIn hNe hNonneg hLe hFitsSrc hFitsDst
  have hCtxTokEq : withContractCtx env.ctx tok = wCtx tok := by
    rw [hCtx]; unfold withContractCtx wCtx; rfl
  have hCtxTok0 : withContractCtx (wCtx tok) tok = wCtx tok := by
    unfold withContractCtx wCtx; rfl
  have hTr' : (nestedSacTransfer env.ctx tok (.contract calleeId) (.contract dst) amt).run entered =
      (.ok (), s1) := by
    unfold nestedSacTransfer at hTr ⊢
    simpa [hCtxTokEq, hCtxTok0] using hTr
  have hSet := nestedStorageSet_ok env.ctx s1 calleeId codec key value hCtx
  set store2 := SorobanLean.Host.Storage.updateSlot s1.store
    ⟨calleeId, .persistent, codec.encodeKey key⟩
    (some ⟨codec.encodeValue value, match s1.store ⟨calleeId, .persistent, codec.encodeKey key⟩ with
      | some previous => previous.liveUntilLedger
      | none => (wCtx calleeId).storage.ttlForNewEntry .persistent⟩)
  let s2 : LedgerState.State := { s1 with store := store2 }
  let s3 : LedgerState.State := { s2 with
    events := Events.record s2.events calleeId [.symbol topic.toUTF8] evData }
  have hBody : (do
      nestedSacTransfer env.ctx tok (.contract calleeId) (.contract dst) amt
      nestedStorageSet env.ctx calleeId codec key value
      nestedEmitEvent calleeId [.symbol topic.toUTF8] evData
      pure RuntimeVal.void).run entered = (.ok .void, s3) := by
    simp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind,
      Pure.pure, ExceptT.pure]
    have hTr'' : nestedSacTransfer env.ctx tok (.contract calleeId) (.contract dst) amt entered = (.ok (), s1) := hTr'
    have hSet'' : nestedStorageSet env.ctx calleeId codec key value s1 = (.ok (), s2) := hSet
    rw [hTr'']; dsimp only [StateT.bind, ExceptT.bindCont]; rw [hSet'']; rfl
  have hActiveReentry : LedgerState.reentryDistance env.state.activeFrames calleeId = none := by
    simpa [LedgerState.State.activeFrames, hWf.noSigned] using hReentryCallee
  have hCall := ledgerCall_ok hActiveReentry hBody
  have hPopAuth : (LedgerState.popAuthFrame s3).auth = env.state.auth := by
    change s3.auth.popFrame = env.state.auth
    have hS3A : s3.auth = entered.auth := hAuth1
    rw [hS3A]
    change (env.state.auth.pushFrame _).popFrame = env.state.auth
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants]
    exact afterFailedChild_eq_self env.state.auth hTrackers
  have hPopNoS : (LedgerState.popAuthFrame s3).signedAuthorization = none := by
    simp [LedgerState.popAuthFrame, s3, s2, hNoS1]
  have hNoRef2 : ∀ cid ref, (LedgerState.popAuthFrame s3).store ⟨cid, .persistent, .executableTag ref⟩ = none := by
    intro cid ref
    have hNe : (⟨cid, .persistent, .executableTag ref⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨calleeId, .persistent, codec.encodeKey key⟩ := by
      intro h; injection h with _ _ hK; exact hNotExec ref hK.symm
    simp [LedgerState.popAuthFrame, s3, s2, store2, SorobanLean.Host.Storage.updateSlot, hNe, hWf1.noRef cid ref]
  have hWf' : WellFormedToken tok (LedgerState.popAuthFrame s3) (updateBal bals calleeId dst amt) :=
    wellFormed_of_other_contract_store hWf1 hPopNoS rfl hNoRef2 fun slot hSlotTok => by
      have hNe : slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ :=
        fun h => hTokNeCallee (by rw [← hSlotTok, h])
      simp [LedgerState.popAuthFrame, s3, s2, store2, SorobanLean.Host.Storage.updateSlot, hNe]
  refine ⟨{ env with state := LedgerState.popAuthFrame s3 }, ?_, rfl, hWf', hPopAuth, hTtl1, hPopNoS, ?_⟩
  · unfold invokeTransferWriteEmit HostBridge.invokeContract HostBridge.liftHost
    simp only [hCall, Except.map, bind_ok]
  · intro slot hNotTok hNotCallee
    have hNe2 : slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ := fun h => hNotCallee (by rw [h])
    simp only [LedgerState.popAuthFrame, s3, s2, store2, SorobanLean.Host.Storage.updateSlot, hNe2, ↓reduceIte]
    exact hOther1 slot hNotTok

/-- Concrete non-vacuity witness 1: `controllerSupplyFlow` concretely succeeds on `EnvState`,
moving `1000` units of `wTokB` from `wUser` to `wPool`, conserving the 5-party SAC sum (`110000`),
leaving `0` stranded tokens in `wCtrl`, and emitting `"ctrl_supply"` (`inSuccessfulCall = true`). -/
theorem controller_pool_supply_nonvacuous :
    let env := wEnv wCtrl wUser "supply" [wTransferGrant wTokB wUser wPool 1000]
    let req : SupplyRequest :=
      { accountId := 1, hubId := 1, tokenId := wTokB, amount := 1000,
        market := wMarket, account := wAccount }
    ∃ mOut aOut next,
      controllerSupplyFlow wAddrs (.contract wUser) env req = ok ((mOut, aOut), next) ∧
      mOut.cash = 51000 ∧ aOut.collateral = 1000 ∧
      sumBalances wTokB next.state.store wAddrs.fiveParties =
        sumBalances wTokB env.state.store wAddrs.fiveParties ∧
      sacBalOf wTokB next.state.store wPool = 51000 ∧
      sacBalOf wTokB next.state.store wCtrl = 0 := by
  intro env req
  have hWf0 : WellFormedToken wTokB env.state wInitBal :=
    wStore_wellFormed wTokB (Or.inr rfl) _
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  obtain ⟨e2, h2, h2Ctx, _, h2Auth, _, h2NoS, _⟩ :=
    sacTransferOn_grant_ok wUser wPool 1000 rfl hWf0
      (by rfl)
      rfl (by decide) (by decide)
      (by rfl) (by rfl)
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold wInitBal; decide)
      (by unfold wInitBal SacContractBalance.Fits; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool; decide)
  obtain ⟨e3, h3, h3Ctx, _, _, _, _, _⟩ :=
    invokeWriteEmit_ok e2 wPool "supply" [StellarAsset.intValue 1000]
      poolMarketCodec ⟨1, wTokB⟩ { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
      "pool_supply" (StellarAsset.intValue 1000)
      (by rw [h2Ctx]; rfl) h2NoS
      (by rw [h2Auth]; rfl)
      (by rw [h2Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending])
      (fun ref => by simp [poolMarketCodec])
  obtain ⟨e4, h4, _, _, _, _, _⟩ :=
    storageSetOn_ok e3 wCtrl controllerAccountCodec 1 { wAccount with collateral := wAccount.collateral + 1000 }
      (by rw [h3Ctx, h2Ctx]; rfl)
  obtain ⟨e5, h5, _, _, _⟩ :=
    emitEventOn_spec e4 wCtrl [.symbol "ctrl_supply".toUTF8] (StellarAsset.intValue 1000)
  have hFlow : controllerSupplyFlow wAddrs (.contract wUser) env req =
      ok (({ wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 },
           { wAccount with collateral := wAccount.collateral + 1000 }), e5) := by
    unfold controllerSupplyFlow
    have hPos : decide ((0 : Int) < 1000) = true := by decide
    simp only [req, wAddrs, hAuth, hPos, requireCond_true, h2, h3, h4, h5, bind_ok]
  have hSpec := controllerSupplyFlow_conservation_and_isolation wAddrs env e5 req _ _
    wAddrs_distinct wTokB_disjoint hFlow
  have hBalPool0 : sacBalOf wTokB env.state.store wPool = 50000 := by
    simpa [env, wEnv, wInitBal, wUser, wPool] using wStore_sacBal_tok wTokB (Or.inr rfl) wPool (Or.inr (Or.inl rfl))
  have hBalCtrl0 : sacBalOf wTokB env.state.store wCtrl = 0 := by
    simpa [env, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using
      wStore_sacBal_tok wTokB (Or.inr rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  refine ⟨_, _, e5, hFlow, by unfold wMarket; rfl, by unfold wAccount; rfl, hSpec.2.2.2.1, ?_, ?_⟩
  · have hP := hSpec.2.2.2.2.1; simp only [wAddrs, req] at hP; omega
  · have hC := hSpec.2.2.2.2.2.1; simp only [wAddrs, req] at hC; omega

/-- Concrete non-vacuity witness 2: full `multiplyFlow` strategy with `MockSwapAggregator`
over TWO distinct SAC tokens (`wTokA` debt, `wTokB` collateral) concretely succeeds. -/
theorem strategy_multiply_with_swap_nonvacuous :
    let env := wEnv wCtrl wUser "multiply" [wTransferGrant wTokB wUser wCtrl 1000]
    let req : MultiplyRequest :=
      { accountId := 1, hubId := 1, debtTokenId := wTokA, colTokenId := wTokB,
        initialCol := 1000, debtAmount := 2000, strategyFee := 0,
        minColOut := 1900, swappedColOut := 2000, swapFeeBps := 50,
        prevSwapFeeAccrued := 0, debtMarket := wMarket, colMarket := wMarket,
        account := wAccount }
    ∃ aOut swapFee totalCol next,
      multiplyFlow wAddrs (.contract wUser) env req = ok ((aOut, swapFee, totalCol), next) ∧
      aOut.isHealthyLtv = true ∧
      swapFee = 10 ∧ totalCol = 3000 ∧
      sumBalances wTokA next.state.store wAddrs.fiveParties =
        sumBalances wTokA env.state.store wAddrs.fiveParties ∧
      sumBalances wTokB next.state.store wAddrs.fiveParties =
        sumBalances wTokB env.state.store wAddrs.fiveParties ∧
      sacBalOf wTokA next.state.store wCtrl = 0 ∧
      sacBalOf wTokB next.state.store wCtrl = 0 := by
  intro env req
  have hWfA0 : WellFormedToken wTokA env.state wInitBal := wStore_wellFormed wTokA (Or.inl rfl) _
  have hWfB0 : WellFormedToken wTokB env.state wInitBal := wStore_wellFormed wTokB (Or.inr rfl) _
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  -- Step 1: pull initialCol (1000 wTokB) from wUser to wCtrl
  let usedUser : InvokerAuth.Tracker :=
    ⟨wUser, { root := wTransferGrant wTokB wUser wCtrl 1000, consumed := [[]],
              frames := [⟨⟨wCtrl, "multiply", []⟩, none⟩] }⟩
  obtain ⟨e2, h2, h2Ctx, h2WfB, h2Auth0, h2Ttl, h2NoS, h2Other⟩ :=
    sacTransferOn_grant_ok wUser wCtrl 1000 rfl hWfB0
      (by rfl)
      rfl (by decide) (by decide)
      (by rfl) (by rfl)
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold wInitBal; decide)
      (by unfold wInitBal SacContractBalance.Fits; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
  have h2Auth : e2.state.auth = { env.state.auth with invokerTrackers := [usedUser] } := by
    simpa [InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.start, usedUser] using h2Auth0
  have h2WfA : WellFormedToken wTokA e2.state wInitBal :=
    wellFormed_of_other_contract_store hWfA0 h2NoS h2Ttl h2WfB.noRef fun slot hS =>
      h2Other slot (by rw [hS]; decide)
  -- Step 2: Pool borrows 2000 wTokA to wCtrl via `create_strategy`
  let nextDebtMarket : PoolMarketState :=
    { wMarket with
      cash := wMarket.cash - 2000
      totalBorrowed := wMarket.totalBorrowed + 2000
      revenue := wMarket.revenue + 0 }
  obtain ⟨e3, h3, h3Ctx, h3WfA, h3Auth, h3Ttl, h3NoS, h3Other⟩ :=
    invokeTransferWriteEmit_direct_ok e2 wPool "create_strategy" [StellarAsset.intValue 2000]
      wCtrl 2000 poolMarketCodec ⟨1, wTokA⟩ nextDebtMarket "pool_strategy_borrow" (StellarAsset.intValue 2000)
      (by rw [h2Ctx]; rfl) h2WfA
      (by rw [h2Auth]; rfl)
      (by rw [h2Auth]; rfl)
      (by decide)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker])
      (by rw [h2Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
      (by rw [h2Auth]; simp [InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push,
            InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold wInitBal wUser wPool; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
      (fun ref => by simp [poolMarketCodec])
  have h3WfB : WellFormedToken wTokB e3.state (updateBal wInitBal wUser wCtrl 1000) :=
    wellFormed_of_other_contract_store h2WfB h3NoS (by rw [h3Ttl]) h3WfA.noRef fun slot hS =>
      h3Other slot (by rw [hS]; decide) (by rw [hS]; decide)
  -- Step 3: add invoker transfer grant (wCtrl -> wSwap, 2000 wTokA)
  let e4 : EnvState := { e3 with
    state := { e3.state with
      auth := { e3.state.auth with
        invokerTrackers := [usedUser, InvokerAuth.Tracker.start wCtrl (wTransferGrant wTokA wCtrl wSwap 2000)] } } }
  have h4 : addInvokerTransferGrant e3 wTokA (.contract wCtrl) (.contract wSwap) 2000 = ok e4 := by
    unfold addInvokerTransferGrant
    have hFr : e3.state.auth.frames = ⟨wCtrl, "multiply", []⟩ :: [⟨wUser, "caller", []⟩] := by
      rw [h3Auth, h2Auth]; rfl
    have hTr : e3.state.auth.invokerTrackers = [usedUser] := by rw [h3Auth, h2Auth]
    simp [SourceAccountAuth.addInvokerGrants_appends _ _ _ _ hFr, hTr, e4,
      wTransferGrant, StellarAsset.Address.value]
  -- Step 4: execute MockSwapAggregator (pull 2000 wTokA, fee 10 wTokA -> wFeeR, pay 2000 wTokB -> wCtrl)
  let swapReq : SwapRequest :=
    { trader := wCtrl, recipient := wCtrl, tokenIn := wTokA, tokenOut := wTokB,
      amountIn := 2000, minOut := 1900, amountOut := 2000, feeBps := 50, prevFeeAccrued := 0 }
  let swapInv : Auth.Invocation RuntimeVal :=
    ⟨wSwap, "execute_strategy", [StellarAsset.intValue 2000, StellarAsset.intValue 1900]⟩
  let swapEntered := LedgerState.pushAuthFrame swapInv e4.state
  have hSwapNoS : swapEntered.signedAuthorization = none := by
    simp [swapEntered, LedgerState.pushAuthFrame, e4, h3NoS]
  have hWfAE4 : WellFormedToken wTokA swapEntered (updateBal wInitBal wPool wCtrl 2000) :=
    ⟨hSwapNoS, h3WfA.ttlLive, h3WfA.noRef, h3WfA.noRefTtl, h3WfA.hasAsset, h3WfA.hasMeta, h3WfA.hasBal⟩
  have hWfBE4 : WellFormedToken wTokB swapEntered (updateBal wInitBal wUser wCtrl 1000) :=
    ⟨hSwapNoS, h3WfB.ttlLive, h3WfB.noRef, h3WfB.noRefTtl, h3WfB.hasAsset, h3WfB.hasMeta, h3WfB.hasBal⟩
  have hSwapFrames : swapEntered.auth.frames =
      swapInv :: ⟨wCtrl, "multiply", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [swapEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
      e4, h3Auth, h2Auth, env, wEnv, wAuthWithGrants]
  have hSwapTrackers : swapEntered.auth.invokerTrackers =
      [usedUser.push swapInv] ++
      [⟨wCtrl, { root := wTransferGrant wTokA wCtrl wSwap 2000, consumed := [],
                 frames := [⟨swapInv, none⟩] }⟩] := by
    simp [swapEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
      InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push,
      InvokerAuth.Tracker.start, e4]
  -- 4a: pull 2000 wTokA from wCtrl to wSwap using wCtrl's invoker grant (skipping usedUser)
  obtain ⟨sw1, hSw1, hSw1WfA, hSw1Auth, hSw1Ttl, hSw1NoS, hSw1Other⟩ :=
    nestedSacTransfer_grant_ok wCtrl wSwap 2000 hWfAE4
      (by rw [hSwapFrames]; rfl)
      hSwapFrames (by decide) (by decide) hSwapTrackers
      (by intro t ht; simp only [List.mem_singleton] at ht; subst ht; simp [InvokerAuth.Tracker.push, usedUser]; decide)
      rfl
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold updateBal wInitBal wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
  -- 4b: fee 10 wTokA from wSwap to wFeeR (direct invoker wSwap)
  have hSw1Exp : InvokerAuth.expire sw1.auth.invokerTrackers = sw1.auth.invokerTrackers := by
    rw [hSw1Auth]
    simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.push, Auth.Tracker.push, usedUser]
  obtain ⟨sw2, hSw2, hSw2WfA, hSw2Auth, hSw2Ttl, hSw2NoS, hSw2Other⟩ :=
    nestedSacTransfer_direct_ok wSwap wFeeR 10 hSw1WfA
      (by rw [hSw1Auth, hSwapFrames]; rfl)
      (by rw [hSw1Auth, hSwapFrames])
      (by simp [swapInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      hSw1Exp
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold updateBal wInitBal wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap wFeeR; decide)
  -- 4c: persist swap fee ledger (`wSwap`, `swapFeeCodec`, `wTokA`, `0 + 10`)
  have hE4Ctx : e4.ctx = wCtx e4.ctx.contractId := by
    change e3.ctx = wCtx e3.ctx.contractId; rw [h3Ctx, h2Ctx]; rfl
  have hSwSet := nestedStorageSet_ok e4.ctx sw2 wSwap swapFeeCodec wTokA (0 + 10) hE4Ctx
  set sw3Store := SorobanLean.Host.Storage.updateSlot sw2.store
    ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokA⟩
    (some ⟨swapFeeCodec.encodeValue (0 + 10), match sw2.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokA⟩ with
      | some previous => previous.liveUntilLedger
      | none => (wCtx wSwap).storage.ttlForNewEntry .persistent⟩)
  let sw3 : LedgerState.State := { sw2 with store := sw3Store }
  have hSw3NoRef : ∀ cid ref, sw3.store ⟨cid, .persistent, .executableTag ref⟩ = none := by
    intro cid ref
    have hNe : (⟨cid, .persistent, .executableTag ref⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokA⟩ := by
      intro h; injection h with _ _ hK; simp [swapFeeCodec] at hK
    simp [sw3, sw3Store, SorobanLean.Host.Storage.updateSlot, hNe, hSw2WfA.noRef cid ref]
  have hSw3WfB : WellFormedToken wTokB sw3 (updateBal wInitBal wUser wCtrl 1000) :=
    wellFormed_of_other_contract_store hWfBE4 hSw2NoS (by rw [hSw2Ttl, hSw1Ttl]) hSw3NoRef fun slot hS => by
      have hNe : slot ≠ ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokA⟩ :=
        fun h => (by decide : wTokB ≠ wSwap) (by rw [← hS, h])
      simp only [sw3, sw3Store, SorobanLean.Host.Storage.updateSlot, hNe, ↓reduceIte]
      rw [hSw2Other slot (by rw [hS]; decide), hSw1Other slot (by rw [hS]; decide)]
  -- 4d: pay 2000 wTokB from wSwap to wCtrl (direct invoker wSwap)
  obtain ⟨sw4, hSw4, hSw4WfB, hSw4Auth, _, hSw4NoS, _⟩ :=
    nestedSacTransfer_direct_ok wSwap wCtrl 2000 hSw3WfB
      (by change LedgerState.reentryDistance sw2.auth.frames wTokB = none; rw [hSw2Auth, hSw1Auth, hSwapFrames]; rfl)
      (by change sw2.auth.frames = _; rw [hSw2Auth, hSw1Auth, hSwapFrames])
      (by simp [swapInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      (by change InvokerAuth.expire sw2.auth.invokerTrackers = sw2.auth.invokerTrackers; rw [hSw2Auth]; exact hSw1Exp)
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold updateBal wInitBal wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
  -- 4e: publish `"swap"` event + pop wSwap frame
  let sw5 : LedgerState.State := { sw4 with
    events := Events.record sw4.events wSwap [.symbol "swap".toUTF8] (StellarAsset.intValue 2000) }
  have hCtxA : withContractCtx e4.ctx wTokA = wCtx wTokA := by
    rw [hE4Ctx]; unfold withContractCtx wCtx; rfl
  have hCtxA0 : withContractCtx (wCtx wTokA) wTokA = wCtx wTokA := by unfold withContractCtx wCtx; rfl
  have hCtxB : withContractCtx e4.ctx wTokB = wCtx wTokB := by
    rw [hE4Ctx]; unfold withContractCtx wCtx; rfl
  have hCtxB0 : withContractCtx (wCtx wTokB) wTokB = wCtx wTokB := by unfold withContractCtx wCtx; rfl
  have hSw1' : (nestedSacTransfer e4.ctx wTokA (.contract wCtrl) (.contract wSwap) 2000).run swapEntered = (.ok (), sw1) := by
    unfold nestedSacTransfer at hSw1 ⊢; simpa [hCtxA, hCtxA0] using hSw1
  have hSw2' : (nestedSacTransfer e4.ctx wTokA (.contract wSwap) (.contract wFeeR) 10).run sw1 = (.ok (), sw2) := by
    unfold nestedSacTransfer at hSw2 ⊢; simpa [hCtxA, hCtxA0] using hSw2
  have hSw4' : (nestedSacTransfer e4.ctx wTokB (.contract wSwap) (.contract wCtrl) 2000).run sw3 = (.ok (), sw4) := by
    unfold nestedSacTransfer at hSw4 ⊢; simpa [hCtxB, hCtxB0] using hSw4
  have hSwapBody : (mockSwapAggregatorBody wAddrs e4.ctx swapReq).run swapEntered =
      (.ok (StellarAsset.intValue 2000), sw5) := by
    unfold mockSwapAggregatorBody
    have hFeeVal : swapFeeAmount 2000 50 = 10 := by unfold swapFeeAmount BPS; decide
    have hNotSlip : ¬ ((2000 : Int) < 1900) := by decide
    simp only [swapReq, wAddrs, hFeeVal, hNotSlip, ↓reduceIte,
      Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind,
      Pure.pure, ExceptT.pure]
    have h1' : nestedSacTransfer e4.ctx wTokA (.contract wCtrl) (.contract wSwap) 2000 swapEntered = (.ok (), sw1) := hSw1'
    have h2' : nestedSacTransfer e4.ctx wTokA (.contract wSwap) (.contract wFeeR) 10 sw1 = (.ok (), sw2) := hSw2'
    have h3' : nestedStorageSet e4.ctx wSwap swapFeeCodec wTokA (0 + 10) sw2 = (.ok (), sw3) := hSwSet
    have h4' : nestedSacTransfer e4.ctx wTokB (.contract wSwap) (.contract wCtrl) 2000 sw3 = (.ok (), sw4) := hSw4'
    rw [h1']; dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [h2']; dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [h3']; dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure]
    rw [h4']; dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont, nestedEmitEvent, StateT.pure, Pure.pure]
  have hSwapActiveReentry : LedgerState.reentryDistance e4.state.activeFrames wSwap = none := by
    simp only [LedgerState.State.activeFrames, e4, h3NoS, h3Auth, h2Auth]; rfl
  have hSwapCall := ledgerCall_ok hSwapActiveReentry hSwapBody
  let usedCtrlSwap : InvokerAuth.Tracker :=
    ⟨wCtrl, { root := wTransferGrant wTokA wCtrl wSwap 2000, consumed := [[]], frames := [⟨swapInv, none⟩] }⟩
  have hSwapPopAuth : (LedgerState.popAuthFrame sw5).auth = e3.state.auth := by
    change sw5.auth.popFrame = e3.state.auth
    have hSw5A : sw5.auth = { swapEntered.auth with
        invokerTrackers := InvokerAuth.expire ([usedUser.push swapInv] ++ [usedCtrlSwap]) } := by
      change sw4.auth = _; rw [hSw4Auth]; change sw2.auth = _; rw [hSw2Auth, hSw1Auth]
    rw [hSw5A]
    have hItrE3 : e3.state.auth.invokerTrackers = [usedUser] := by rw [h3Auth, h2Auth]
    cases hA : e3.state.auth with
    | mk s fr tr itr =>
      rw [hA] at hItrE3; dsimp only at hItrE3; subst hItrE3
      simp only [swapEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
        SourceAccountAuth.State.popFrame, List.map_map, Function.comp_def, List.drop_succ_cons, List.drop_zero,
        List.map_id', InvokerAuth.popTrackers, InvokerAuth.expire,
        InvokerAuth.Tracker.pending, InvokerAuth.Tracker.pop, InvokerAuth.Tracker.push,
        Auth.Tracker.pop, Auth.Tracker.push, e4, hA, usedUser, usedCtrlSwap,
        List.cons_append, List.nil_append, List.reverse_cons, List.reverse_nil,
        List.dropWhile, List.map_cons, List.map_nil, List.isEmpty_cons]
      rfl
  have hSwapPopNoS : (LedgerState.popAuthFrame sw5).signedAuthorization = none := by
    simp [LedgerState.popAuthFrame, sw5, hSw4NoS]
  let e5 : EnvState := { e4 with state := LedgerState.popAuthFrame sw5 }
  have h5 : mockSwapAggregatorExecute wAddrs e4 swapReq = ok ((10, 2000), e5) := by
    unfold mockSwapAggregatorExecute HostBridge.invokeContract HostBridge.liftHost
    have hFeeVal : swapFeeAmount 2000 50 = 10 := by unfold swapFeeAmount BPS; decide
    have hCond : decide (0 < swapReq.amountIn ∧ 0 < swapReq.minOut ∧ swapReq.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ swapReq.amountOut) = true := by
      unfold swapReq SWAP_FEE_CAP; decide
    have hSwapCall' : LedgerState.call .prohibited wAddrs.swapAggregatorId "execute_strategy"
        [StellarAsset.intValue swapReq.amountIn, StellarAsset.intValue swapReq.minOut]
        (mockSwapAggregatorBody wAddrs e4.ctx swapReq) e4.state =
        (.ok (StellarAsset.intValue 2000), LedgerState.popAuthFrame sw5) := hSwapCall
    rw [hCond, requireCond_true]; simp only [bind_ok]
    rw [hSwapCall']; simp only [Except.map, bind_ok]
    dsimp only [swapReq, e5]; rw [hFeeVal]
  have h5WfB : WellFormedToken wTokB e5.state (updateBal (updateBal wInitBal wUser wCtrl 1000) wSwap wCtrl 2000) :=
    ⟨hSwapPopNoS, hSw4WfB.ttlLive, hSw4WfB.noRef, hSw4WfB.noRefTtl,
      hSw4WfB.hasAsset, hSw4WfB.hasMeta, hSw4WfB.hasBal⟩
  -- Step 5: controller transfers totalCol (3000 wTokB) to Pool (direct invoker wCtrl)
  obtain ⟨e6, h6, h6Ctx, _, h6Auth, _, h6NoS, _⟩ :=
    sacTransferOn_direct_ok wCtrl wPool 3000 (show e5.ctx = wCtx e5.ctx.contractId from hE4Ctx) h5WfB
      (by simp only [e5, hSwapPopAuth, h3Auth, h2Auth]; rfl)
      (by simp only [e5, hSwapPopAuth, h3Auth, h2Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      (by simp [e5, hSwapPopAuth, h3Auth, h2Auth, InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold updateBal wInitBal wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
  -- Step 6: Pool supply write + emit
  let nextColMarket : PoolMarketState :=
    { wMarket with cash := wMarket.cash + 3000, totalSupplied := wMarket.totalSupplied + 3000 }
  obtain ⟨e7, h7, h7Ctx, _, _, _, _, _⟩ :=
    invokeWriteEmit_ok e6 wPool "supply" [StellarAsset.intValue 3000]
      poolMarketCodec ⟨1, wTokB⟩ nextColMarket "pool_supply" (StellarAsset.intValue 3000)
      (by rw [h6Ctx]; exact hE4Ctx) h6NoS
      (by rw [h6Auth]; simp only [e5, hSwapPopAuth, h3Auth, h2Auth]; rfl)
      (by rw [h6Auth]; simp [e5, hSwapPopAuth, h3Auth, h2Auth, InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
      (fun ref => by simp [poolMarketCodec])
  -- Step 7: Controller account update + event
  let nextAccount : AccountPositionState :=
    { wAccount with collateral := wAccount.collateral + 3000, debt := wAccount.debt + 2000 }
  have hHealthy : nextAccount.isHealthyLtv = true := by
    unfold AccountPositionState.isHealthyLtv AccountPositionState.totalCollateralVal
      AccountPositionState.totalDebtVal BPS nextAccount wAccount
    decide
  obtain ⟨e8, h8, _, _, _, _, _⟩ :=
    storageSetOn_ok e7 wCtrl controllerAccountCodec 1 nextAccount (by rw [h7Ctx, h6Ctx]; exact hE4Ctx)
  obtain ⟨e9, h9, _, _, _⟩ :=
    emitEventOn_spec e8 wCtrl [.symbol "multiply".toUTF8] (StellarAsset.intValue 3000)
  have hFlow : multiplyFlow wAddrs (.contract wUser) env req = ok ((nextAccount, 10, 3000), e9) := by
    unfold multiplyFlow
    have hC1 : decide (wTokA ≠ wTokB ∧ (0 : Int) ≤ 1000 ∧ (0 : Int) < 2000 ∧ (0 : Int) ≤ 0 ∧ (0 : Int) < 2000) = true := by
      unfold wTokA wTokB; decide
    have hC2 : decide ((2000 : Int) - 0 ≤ wMarket.cash) = true := by
      unfold wMarket; decide
    simp only [wAddrs, hAuth, bind_ok]
    dsimp only [req]
    rw [hC1, requireCond_true]; simp only [bind_ok]
    rw [hC2, requireCond_true]; simp only [bind_ok]
    rw [h2]; simp only [bind_ok]
    rw [show invokeTransferWriteEmit e2 wPool "create_strategy" [StellarAsset.intValue 2000]
        wTokA (.contract wPool) (.contract wCtrl) (2000 - 0)
        poolMarketCodec ⟨1, wTokA⟩ { wMarket with cash := wMarket.cash - (2000 - 0), totalBorrowed := wMarket.totalBorrowed + 2000, revenue := wMarket.revenue + 0 }
        "pool_strategy_borrow" (StellarAsset.intValue (2000 - 0)) = ok e3 from h3]
    simp only [bind_ok]
    rw [show addInvokerTransferGrant e3 wTokA (.contract wCtrl) (.contract wSwap) (2000 - 0) = ok e4 from h4]
    simp only [bind_ok]
    rw [show mockSwapAggregatorExecute
        { userId := wUser, poolId := wPool, controllerId := wCtrl, swapAggregatorId := wSwap,
          feeRecipientId := wFeeR, defindexId := wDefx } e4
        { trader := wCtrl, recipient := wCtrl, tokenIn := wTokA, tokenOut := wTokB,
          amountIn := 2000 - 0, minOut := 1900, amountOut := 2000, feeBps := 50, prevFeeAccrued := 0 } =
        ok ((10, 2000), e5) from h5]
    simp only [bind_ok]
    exact (show (do
        let e6 ← sacTransferOn e5 wTokB (.contract wCtrl) (.contract wPool) (1000 + 2000)
        let e7 ← invokeWriteEmit e6 wPool "supply" [StellarAsset.intValue (1000 + 2000)]
          poolMarketCodec ⟨1, wTokB⟩
          { wMarket with cash := wMarket.cash + (1000 + 2000), totalSupplied := wMarket.totalSupplied + (1000 + 2000) }
          "pool_supply" (StellarAsset.intValue (1000 + 2000))
        requireCond ({ wAccount with collateral := wAccount.collateral + (1000 + 2000), debt := wAccount.debt + 2000 } :
          AccountPositionState).isHealthyLtv
        let e8 ← storageSetOn e7 wCtrl controllerAccountCodec 1
          { wAccount with collateral := wAccount.collateral + (1000 + 2000), debt := wAccount.debt + 2000 }
        let e9 ← emitEventOn e8 wCtrl [.symbol "multiply".toUTF8] (StellarAsset.intValue (1000 + 2000))
        ok (({ wAccount with collateral := wAccount.collateral + (1000 + 2000), debt := wAccount.debt + 2000 },
          (10 : Int), (1000 + 2000 : Int)), e9)) = ok ((nextAccount, 10, 3000), e9) by
      rw [show sacTransferOn e5 wTokB (.contract wCtrl) (.contract wPool) (1000 + 2000) = ok e6 from h6]
      simp only [bind_ok]
      rw [show invokeWriteEmit e6 wPool "supply" [StellarAsset.intValue (1000 + 2000)]
          poolMarketCodec ⟨1, wTokB⟩ { wMarket with cash := wMarket.cash + (1000 + 2000), totalSupplied := wMarket.totalSupplied + (1000 + 2000) }
          "pool_supply" (StellarAsset.intValue (1000 + 2000)) = ok e7 from h7]
      simp only [bind_ok]
      rw [show ({ wAccount with collateral := wAccount.collateral + (1000 + 2000), debt := wAccount.debt + 2000 } :
          AccountPositionState).isHealthyLtv = true from hHealthy]
      simp only [requireCond_true, bind_ok]
      rw [show storageSetOn e7 wCtrl controllerAccountCodec 1
          { wAccount with collateral := wAccount.collateral + (1000 + 2000), debt := wAccount.debt + 2000 } = ok e8 from h8]
      simp only [bind_ok]
      rw [show emitEventOn e8 wCtrl [.symbol "multiply".toUTF8] (StellarAsset.intValue (1000 + 2000)) = ok e9 from h9]
      simp only [bind_ok]; rfl)
  have hSpec := multiplyFlow_conservation_no_stranded_and_isolation wAddrs env e9 req nextAccount 10 3000
    wAddrs_distinct wTokA_disjoint wTokB_disjoint hFlow
  have hCtrlA0 : sacBalOf wTokA env.state.store wCtrl = 0 := by
    simpa [env, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using
      wStore_sacBal_tok wTokA (Or.inl rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  have hCtrlB0 : sacBalOf wTokB env.state.store wCtrl = 0 := by
    simpa [env, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using
      wStore_sacBal_tok wTokB (Or.inr rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  refine ⟨nextAccount, 10, 3000, e9, hFlow, hHealthy, rfl, rfl,
    hSpec.2.2.2.2.2.1, hSpec.2.2.2.2.2.2.1, ?_, ?_⟩
  · rw [show wCtrl = wAddrs.controllerId from rfl, hSpec.2.2.2.2.2.2.2.1]; exact hCtrlA0
  · rw [show wCtrl = wAddrs.controllerId from rfl, hSpec.2.2.2.2.2.2.2.2.1]; exact hCtrlB0

/-- Concrete non-vacuity witness 3: `defindexDepositFlow` and `defindexHarvestFlow` both
concretely succeed on `EnvState`, with 6-party SAC balance conservation, zero stranded tokens
in `defindexId`, and exact 12-decimal floor PPS (`1.05 * 10^12`). -/
theorem defindex_deposit_and_harvest_nonvacuous :
    let env := wEnv wCtrl wUser "deposit" [wTransferGrant wTokB wUser wDefx 1000]
    let req : DeFindexDepositRequest :=
      { accountId := 1, hubId := 1, tokenId := wTokB, amount := 1000,
        market := wMarket, account := wAccount }
    (∃ mOut aOut next,
      defindexDepositFlow wAddrs (.contract wUser) env req = ok ((mOut, aOut), next) ∧
      sumBalances wTokB next.state.store wAddrs.allParties =
        sumBalances wTokB env.state.store wAddrs.allParties ∧
      sacBalOf wTokB next.state.store wDefx = 0 ∧
      sacBalOf wTokB next.state.store wPool = 51000) ∧
    (∃ pps nextH,
      defindexHarvestFlow wAddrs (.contract wUser) env (105 * 10^25) = ok (pps, nextH) ∧
      pps = 105 * 10^10) := by
  intro env req
  have hWf0 : WellFormedToken wTokB env.state wInitBal := wStore_wellFormed wTokB (Or.inr rfl) _
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  constructor
  · -- Part 1: defindexDepositFlow
    let usedUser : InvokerAuth.Tracker :=
      ⟨wUser, { root := wTransferGrant wTokB wUser wDefx 1000, consumed := [[]],
                frames := [⟨⟨wCtrl, "deposit", []⟩, none⟩] }⟩
    obtain ⟨e2, h2, h2Ctx, h2Wf, h2Auth0, _, _, _⟩ :=
      sacTransferOn_grant_ok wUser wDefx 1000 rfl hWf0
        (by rfl)
        rfl (by decide) (by decide)
        (by rfl) (by rfl)
        (by simp [ProtocolAddrs.allParties, wAddrs])
        (by simp [ProtocolAddrs.allParties, wAddrs])
        (by decide) (by decide)
        (by unfold wInitBal; decide)
        (by unfold wInitBal SacContractBalance.Fits; decide)
        (by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap wDefx; decide)
    have h2Auth : e2.state.auth = { env.state.auth with invokerTrackers := [usedUser] } := by
      simpa [InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.start, usedUser] using h2Auth0
    obtain ⟨e3, h3, h3Ctx, _, h3Auth, _, h3NoS, _⟩ :=
      invokeTransferWriteEmit_direct_ok e2 wDefx "forward_deposit" [StellarAsset.intValue 1000]
        wPool 1000 vaultAccountCodec (.contract wUser) 1 "defindex_deposit" (StellarAsset.intValue 1000)
        (by rw [h2Ctx]; rfl) h2Wf
        (by rw [h2Auth]; rfl)
        (by rw [h2Auth]; rfl)
        (by decide)
        (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker])
        (by rw [h2Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
        (by rw [h2Auth]; simp [InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push,
              InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
        (by simp [ProtocolAddrs.allParties, wAddrs])
        (by simp [ProtocolAddrs.allParties, wAddrs])
        (by decide) (by decide)
        (by unfold updateBal wInitBal wUser wPool wSwap wDefx; decide)
        (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wSwap wDefx; decide)
        (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wSwap wDefx; decide)
        (fun ref => by simp [vaultAccountCodec])
    let nextMarket : PoolMarketState :=
      { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
    obtain ⟨e4, h4, h4Ctx, _, _, _, _, _⟩ :=
      invokeWriteEmit_ok e3 wPool "supply" [StellarAsset.intValue 1000]
        poolMarketCodec ⟨1, wTokB⟩ nextMarket "pool_supply" (StellarAsset.intValue 1000)
        (by rw [h3Ctx, h2Ctx]; rfl) h3NoS
        (by rw [h3Auth, h2Auth]; rfl)
        (by rw [h3Auth, h2Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
        (fun ref => by simp [poolMarketCodec])
    let nextAccount : AccountPositionState := { wAccount with collateral := wAccount.collateral + 1000 }
    obtain ⟨e5, h5, _, _, _, _, _⟩ :=
      storageSetOn_ok e4 wCtrl controllerAccountCodec 1 nextAccount (by rw [h4Ctx, h3Ctx, h2Ctx]; rfl)
    have hFlow : defindexDepositFlow wAddrs (.contract wUser) env req = ok ((nextMarket, nextAccount), e5) := by
      unfold defindexDepositFlow
      have hPos : decide ((0 : Int) < 1000) = true := by decide
      simp only [req, wAddrs, hAuth, hPos, requireCond_true, h2, h3, bind_ok]
      rw [show invokeWriteEmit e3 wPool "supply" [StellarAsset.intValue 1000]
          poolMarketCodec ⟨1, wTokB⟩ { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
          "pool_supply" (StellarAsset.intValue 1000) = ok e4 from h4]
      simp only [bind_ok]
      rw [show storageSetOn e4 wCtrl controllerAccountCodec 1
          { wAccount with collateral := wAccount.collateral + 1000 } = ok e5 from h5]
      simp only [bind_ok]; rfl
    have hSpec := defindexDepositFlow_conservation_and_isolation wAddrs env e5 req nextMarket nextAccount
      wAddrs_distinct wTokB_disjoint hFlow
    have hDefx0 : sacBalOf wTokB env.state.store wDefx = 0 := by
      simpa [env, wEnv, wInitBal, wUser, wPool, wSwap, wDefx] using
        wStore_sacBal_tok wTokB (Or.inr rfl) wDefx (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr rfl)))))
    have hPool0 : sacBalOf wTokB env.state.store wPool = 50000 := by
      simpa [env, wEnv, wInitBal, wUser, wPool] using
        wStore_sacBal_tok wTokB (Or.inr rfl) wPool (Or.inr (Or.inl rfl))
    refine ⟨nextMarket, nextAccount, e5, hFlow, hSpec.2.2.2.1, ?_, ?_⟩
    · rw [show wDefx = wAddrs.defindexId from rfl, hSpec.2.2.2.2.1]; exact hDefx0
    · have hP := hSpec.2.2.2.2.2.1; simp only [wAddrs, req] at hP; omega
  · -- Part 2: defindexHarvestFlow
    obtain ⟨eH, hH, _, _, _⟩ := emitEventOn_spec env wDefx
      [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8]
      (.vector [(StellarAsset.Address.contract wUser).value, StellarAsset.intValue 0,
        StellarAsset.intValue ((105 * 10^25 : Int) / PPS_SCALE)])
    refine ⟨(105 * 10^25 : Int) / PPS_SCALE, eH, ?_, by unfold PPS_SCALE; decide⟩
    unfold defindexHarvestFlow
    have hNonneg : decide ((0 : Int) ≤ 105 * 10^25) = true := by decide
    simp only [wAddrs, hAuth, hNonneg, requireCond_true, hH, bind_ok]

/-- Store matching `wStore` on all persistent/instance slots with an explicit zero-allowance
temporary slot `(wSwap, wPool)` on `wTokB` (`allowance = 0` before the callback). -/
private def wFlashStore : LedgerState.Store :=
  SorobanLean.Host.Storage.updateSlot wStore
    ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩
    (some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩)

private theorem sacAllowance_readEntry_at {tok owner spender : Auth.ContractId}
    {store : LedgerState.Store} {v : SacAllowance.AllowanceValue} {ttl : Option UInt32}
    (hFits : SacContractBalance.Fits v.amount)
    (hSlot : store ⟨tok, .temporary, SacAllowance.key (.contractAddress owner) (.contractAddress spender)⟩ =
      some ⟨SacAllowance.encode v, ttl⟩) :
    SacAllowance.readEntry (wCtx tok).storage store (.contractAddress owner) (.contractAddress spender) =
      .ok (some v) := by
  have hEnf : SorobanLean.Host.Storage.enforce (wCtx tok).storage
      ⟨tok, .temporary, SacAllowance.key (.contractAddress owner) (.contractAddress spender)⟩ .readOnly = .ok () := by
    simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, wCtx]
  unfold SacAllowance.readEntry SacContractBalance.readLedgerSlot
  have hSlotEq : (wCtx tok).storage.slot .temporary
      (SacAllowance.key (.contractAddress owner) (.contractAddress spender)) =
      ⟨tok, .temporary, SacAllowance.key (.contractAddress owner) (.contractAddress spender)⟩ := rfl
  simp only [hSlotEq, hEnf, SorobanLean.Host.Storage.valueAt, hSlot, Option.map_some, Except.mapError,
    Bind.bind, Except.bind, Pure.pure, Except.pure, Option.mapM, Functor.map, Except.map,
    SacAllowance.decode_encode v hFits]

private theorem sacAllowance_write_same_deadline_ok {tok owner spender : Auth.ContractId}
    {store : LedgerState.Store} {oldAmt newAmt : Int} {liveUntil : UInt32}
    (hOldFits : SacContractBalance.Fits oldAmt) (hNewFits : SacContractBalance.Fits newAmt)
    (hLive : wTime.sequence ≤ liveUntil) (hMax : liveUntil ≤ wTime.maxLiveUntil)
    (hSlot : store ⟨tok, .temporary, SacAllowance.key (.contractAddress owner) (.contractAddress spender)⟩ =
      some ⟨SacAllowance.encode ⟨oldAmt, liveUntil⟩, some liveUntil⟩) :
    SacAllowance.write (wCtx tok).storage wTime store (.contractAddress owner) (.contractAddress spender)
        newAmt liveUntil =
      .ok (SorobanLean.Host.Storage.updateSlot store
        ⟨tok, .temporary, SacAllowance.key (.contractAddress owner) (.contractAddress spender)⟩
        (some ⟨SacAllowance.encode ⟨newAmt, liveUntil⟩, some liveUntil⟩)) := by
  have hNotBad : ¬(wTime.maxLiveUntil < liveUntil ∨ (0 < newAmt ∧ liveUntil < wTime.sequence)) := by
    intro hBad
    rcases hBad with hGt | ⟨_, hLt⟩
    · exact absurd hGt (UInt32.not_lt.mpr hMax)
    · exact absurd hLt (UInt32.not_lt.mpr hLive)
  have hRead := sacAllowance_readEntry_at hOldFits hSlot
  have hNotSkip : ¬((some ⟨oldAmt, liveUntil⟩ : Option SacAllowance.AllowanceValue) = none ∧ newAmt ≤ 0) := by
    simp
  have hNoExt : ¬(0 < newAmt ∧ ((some ⟨oldAmt, liveUntil⟩ : Option SacAllowance.AllowanceValue).map (·.liveUntil)).getD 0 < liveUntil) := by
    simp [UInt32.lt_irrefl]
  have hPut : SorobanLean.Host.Storage.putContractData (wCtx tok).storage store .temporary
      (SacAllowance.key (.contractAddress owner) (.contractAddress spender))
      (SacAllowance.encode ⟨newAmt, liveUntil⟩) =
      .ok (SorobanLean.Host.Storage.updateSlot store
        ⟨tok, .temporary, SacAllowance.key (.contractAddress owner) (.contractAddress spender)⟩
        (some ⟨SacAllowance.encode ⟨newAmt, liveUntil⟩, some liveUntil⟩)) := by
    unfold SorobanLean.Host.Storage.putContractData
    have hSlotEq : (wCtx tok).storage.slot .temporary
        (SacAllowance.key (.contractAddress owner) (.contractAddress spender)) =
        ⟨tok, .temporary, SacAllowance.key (.contractAddress owner) (.contractAddress spender)⟩ := rfl
    have hEnf : SorobanLean.Host.Storage.enforce (wCtx tok).storage
        ⟨tok, .temporary, SacAllowance.key (.contractAddress owner) (.contractAddress spender)⟩ .readWrite = .ok () := by
      simp [SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits, wCtx]
    simp only [hSlotEq, hEnf, hSlot, Bind.bind, Except.bind, Pure.pure, Except.pure]
  unfold SacAllowance.write
  simp only [hNotBad, hRead, hNotSkip, hNewFits, hPut, hNoExt, ↓reduceIte,
    Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- Concrete non-vacuity witness 4: full pull-based `poolFlashLoanFlow` concretely succeeds on
`EnvState` starting from zero pre-loan allowance (`SacAllowance.read = .ok 0`), exercising:
- The 1-stroop fee floor (`amount = 100`, `flashloanFeeBps = 9`, `flashFeeHalfUp 100 9 = 0`,
  `flashFee 100 9 = 1`, `totalRepayment = 101`),
- Payout `50000 → 49900` (`afterPayout`),
- Receiver callback `wSwap.execute_flash_loan` calling `StellarAsset.approve(wSwap, wPool, 101, 1000)`,
- Post-callback `afterPayout = 49900` check,
- `collect_repayment` calling `StellarAsset.allowance` (`101 ≥ 101`) and
  `StellarAsset.transferFrom(wPool, wSwap, wPool, 101)` (`49900 → 50001 = afterRepayment`),
- Exact 6-party SAC conservation, pool balance `50001`, receiver balance `49999`, and
  `"flash_loan"` event emission. -/
theorem pool_flash_loan_pull_nonvacuous :
    let baseEnv := wEnv wCtrl wUser "flash_loan" []
    let env : EnvState := { baseEnv with state := { baseEnv.state with store := wFlashStore } }
    let req : PoolFlashLoanRequest :=
      { hubId := 1, tokenId := wTokB, receiverId := wSwap, amount := 100,
        callback := .approveRepayment 101 1000,
        market := { wMarket with flashloanFeeBps := 9 } }
    SacAllowance.read (wCtx wTokB).storage wTime env.state.store
      (.contractAddress wSwap) (.contractAddress wPool) = .ok 0 ∧
    flashFeeHalfUp 100 9 = 0 ∧
    flashFee 100 9 = 1 ∧
    ∃ mOut next,
      poolFlashLoanFlow wAddrs (.contract wUser) env req = ok ((mOut, 1), next) ∧
      mOut.cash = 50001 ∧ mOut.revenue = 1 ∧
      sumBalances wTokB next.state.store wAddrs.allParties =
        sumBalances wTokB env.state.store wAddrs.allParties ∧
      sacBalOf wTokB next.state.store wPool = 50001 ∧
      sacBalOf wTokB next.state.store wSwap = 49999 := by
  intro baseEnv env req
  have hFeeHalf : flashFeeHalfUp 100 9 = 0 := by unfold flashFeeHalfUp BPS; decide
  have hFeeOne : flashFee 100 9 = 1 := by unfold flashFee; rw [hFeeHalf]; decide
  have hInitSlot : wFlashStore ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
    simp [wFlashStore]
  have hInitReadEntry : SacAllowance.readEntry (wCtx wTokB).storage wFlashStore
      (.contractAddress wSwap) (.contractAddress wPool) = .ok (some ⟨0, 1000⟩) :=
    sacAllowance_readEntry_at (by unfold SacContractBalance.Fits; decide) hInitSlot
  have hInitAllowZero : SacAllowance.read (wCtx wTokB).storage wTime env.state.store
      (.contractAddress wSwap) (.contractAddress wPool) = .ok 0 :=
    SacAllowance.read_live (wCtx wTokB).storage wTime wFlashStore
      (.contractAddress wSwap) (.contractAddress wPool) ⟨0, 1000⟩ hInitReadEntry (by unfold wTime; decide)
  refine ⟨hInitAllowZero, hFeeHalf, hFeeOne, ?_⟩
  -- WellFormedToken on `env.state` (every non-temporary slot of `wFlashStore` equals `wStore`)
  have hWfBase : WellFormedToken wTokB baseEnv.state wInitBal := wStore_wellFormed wTokB (Or.inr rfl) _
  have hFlashNonTemp : ∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → wFlashStore slot = wStore slot := by
    intro slot hNT
    have hNe : slot ≠ ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ :=
      fun hEq => hNT (hEq ▸ rfl)
    simp [wFlashStore, SorobanLean.Host.Storage.updateSlot, hNe]
  have hWfEnv : WellFormedToken wTokB env.state wInitBal :=
    ⟨rfl, hWfBase.ttlLive,
      fun cid ref => by rw [show env.state.store = wFlashStore from rfl, hFlashNonTemp _ (by simp)]; exact hWfBase.noRef cid ref,
      hWfBase.noRefTtl,
      by rw [show env.state.store = wFlashStore from rfl, hFlashNonTemp _ (by simp)]; exact hWfBase.hasAsset,
      by rw [show env.state.store = wFlashStore from rfl, hFlashNonTemp _ (by simp)]; exact hWfBase.hasMeta,
      fun owner hIn => by rw [show env.state.store = wFlashStore from rfl, hFlashNonTemp _ (by simp)]; exact hWfBase.hasBal owner hIn⟩
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  -- Push Pool frame for `flash_loan`
  let poolInv : Auth.Invocation RuntimeVal := ⟨wPool, "flash_loan", [StellarAsset.intValue 100]⟩
  let st0 := LedgerState.pushAuthFrame poolInv env.state
  have hSt0NoS : st0.signedAuthorization = none := rfl
  have hWf0 : WellFormedToken wTokB st0 wInitBal :=
    ⟨hSt0NoS, hWfEnv.ttlLive, hWfEnv.noRef, hWfEnv.noRefTtl, hWfEnv.hasAsset, hWfEnv.hasMeta, hWfEnv.hasBal⟩
  have hSt0Frames : st0.auth.frames = poolInv :: ⟨wCtrl, "flash_loan", []⟩ :: [⟨wUser, "caller", []⟩] := rfl
  have hSt0Trackers : InvokerAuth.expire st0.auth.invokerTrackers = st0.auth.invokerTrackers := rfl
  -- Step 1: Payout 100 wTokB from wPool to wSwap (direct invoker wPool)
  obtain ⟨st1, hPay, hWf1, hSt1Auth, hSt1Ttl, hSt1NoS, _⟩ :=
    nestedSacTransfer_direct_ok wPool wSwap 100 hWf0
      (by rw [hSt0Frames]; rfl) hSt0Frames
      (by simp [poolInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      hSt0Trackers
      (by simp [ProtocolAddrs.allParties, wAddrs]) (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold wInitBal wUser wPool; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap; decide)
  have hCtxTokB : withContractCtx env.ctx wTokB = wCtx wTokB := by unfold withContractCtx wCtx; rfl
  have hCtxTokB0 : withContractCtx (wCtx wTokB) wTokB = wCtx wTokB := by unfold withContractCtx wCtx; rfl
  have hPay' : (nestedSacTransfer env.ctx wTokB (.contract wPool) (.contract wSwap) 100).run st0 = (.ok (), st1) := by
    unfold nestedSacTransfer at hPay ⊢; simpa [hCtxTokB, hCtxTokB0] using hPay
  have hPreBal : sacBalOf wTokB st0.store wPool = 50000 := by
    have hEq := sacBalOf_eq_of_slot_eq (hFlashNonTemp ⟨wTokB, .persistent, SacContractBalance.key wPool⟩ (by simp))
    change sacBalOf wTokB wFlashStore wPool = 50000
    rw [hEq, wStore_sacBal_tok wTokB (Or.inr rfl) wPool (Or.inr (Or.inl rfl))]
    unfold wInitBal wUser wPool; decide
  have hPayBal : sacBalOf wTokB st1.store wPool = 49900 := by
    have hEff := (nestedSacTransfer_balance_effect hPay').2.2 (by decide)
    rw [hEff.1, hPreBal]; decide
  have hSt1AllowSlot : st1.store ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
    obtain ⟨childSt, _, hTr, _, hPopSt, _⟩ := nestedSacTransfer_elim hPay'
    rw [hPopSt]
    have hNoS : (LedgerState.pushAuthFrame ⟨wTokB, "transfer",
        [(StellarAsset.Address.contract wPool).value, (StellarAsset.Address.contract wSwap).value,
         StellarAsset.intValue 100]⟩ st0).signedAuthorization = none := rfl
    have hPres := StellarAsset.transfer_preserves_other_slots hNoS hTr
      ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩
      (fun owner hEq => by cases hEq)
    exact hPres.trans hInitSlot
  -- Step 2: Callback `wSwap.execute_flash_loan` calls `nestedSacApprove` (101, liveUntil = 1000)
  let cbInv : Auth.Invocation RuntimeVal :=
    ⟨wSwap, "execute_flash_loan", [StellarAsset.intValue 100, StellarAsset.intValue 1]⟩
  let cbEntered := LedgerState.pushAuthFrame cbInv st1
  let appInv : Auth.Invocation RuntimeVal :=
    ⟨wTokB, "approve", [.contractAddress wSwap, .contractAddress wPool,
      StellarAsset.intValue 101, .u32 (1000 : UInt32).toBitVec]⟩
  let appEntered := LedgerState.pushAuthFrame appInv cbEntered
  have hAppNoS : appEntered.signedAuthorization = none := by
    simp [appEntered, cbEntered, LedgerState.pushAuthFrame, hSt1NoS]
  have hAppFrames : appEntered.auth.frames =
      appInv :: cbInv :: poolInv :: ⟨wCtrl, "flash_loan", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [appEntered, cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hSt1Auth, hSt0Frames]
  have hAppAuth : StellarAsset.authorize appEntered (.contract wSwap) (some (wCtx wTokB)) = .ok appEntered :=
    authorize_direct_invoker appEntered wSwap (wCtx wTokB) hAppNoS hAppFrames
      (by simp [cbInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hWfAppIn : WellFormedToken wTokB appEntered (updateBal wInitBal wPool wSwap 100) :=
    ⟨hAppNoS, hWf1.ttlLive, hWf1.noRef, hWf1.noRefTtl, hWf1.hasAsset, hWf1.hasMeta, hWf1.hasBal⟩
  have hAppExt : StellarAsset.extend (wCtx wTokB) appEntered = .ok appEntered :=
    sacExtend_wellFormed hWfAppIn
  have hAppWrite := sacAllowance_write_same_deadline_ok
    (tok := wTokB) (owner := wSwap) (spender := wPool) (store := st1.store)
    (oldAmt := 0) (newAmt := 101) (liveUntil := 1000)
    (by unfold SacContractBalance.Fits; decide) (by unfold SacContractBalance.Fits; decide)
    (by unfold wTime; decide) (by unfold wTime; decide) hSt1AllowSlot
  set stAppStore := SorobanLean.Host.Storage.updateSlot st1.store
    ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩
    (some ⟨SacAllowance.encode ⟨101, 1000⟩, some 1000⟩)
  have hAppMeta : SacMetadata.metadata (wCtx wTokB).storage stAppStore = .ok (SacMetadata.text .native) := by
    have hSlotNe : (⟨wTokB, .instance, SacMetadata.metadataKey⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ := by
      intro h; cases h
    have hHasMeta : stAppStore ⟨wTokB, .instance, SacMetadata.metadataKey⟩ =
        some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩ := by
      simp [stAppStore, SorobanLean.Host.Storage.updateSlot, hSlotNe, hWf1.hasMeta]
    have hRaw : SacMetadata.read (wCtx wTokB).storage stAppStore SacMetadata.metadataKey =
        .ok (SacMetadata.encodeText (SacMetadata.text .native)) := by
      simp [SacMetadata.read, SorobanLean.Host.Storage.getContractData,
        SorobanLean.Host.Storage.enforce, SorobanLean.Host.Storage.Access.permits,
        SorobanLean.Host.Storage.Context.slot, SorobanLean.Host.Storage.valueAt, wCtx,
        hHasMeta, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
    simp [SacMetadata.metadata, hRaw, decodeText_native, Except.bind]
  have hAppOk := StellarAsset.approve_effect (wCtx wTokB) appEntered appEntered appEntered
    (.contract wSwap) (.contract wPool) 101 1000 stAppStore (SacMetadata.text .native)
    (by decide) hAppAuth hAppExt hAppWrite hAppMeta
  set stAppChild : LedgerState.State :=
    { appEntered with
      store := stAppStore
      events := Events.record appEntered.events (wCtx wTokB).contractId
        [SacMetadata.symbolValue "approve", .contractAddress wSwap, .contractAddress wPool,
         .string (SacMetadata.text .native).name]
        (.vector [StellarAsset.intValue 101, .u32 (1000 : UInt32).toBitVec]) }
  have hAppReentry : LedgerState.reentryDistance cbEntered.activeFrames wTokB = none := by
    simp [LedgerState.State.activeFrames, cbEntered, LedgerState.pushAuthFrame,
      SourceAccountAuth.State.pushFrame, hSt1NoS, hSt1Auth, hSt0Frames]; rfl
  have hAppCall := ledgerCall_ok (callee := wTokB) (func := "approve")
    (args := [.contractAddress wSwap, .contractAddress wPool,
      StellarAsset.intValue 101, .u32 (1000 : UInt32).toBitVec])
    hAppReentry (by
      show (LedgerState.liftExcept fun s =>
          (StellarAsset.approve (withContractCtx env.ctx wTokB) s (.contract wSwap) (.contract wPool) 101 1000).map
            (RuntimeVal.void, ·)).run appEntered = (.ok .void, stAppChild)
      simp only [LedgerState.liftExcept, ExceptT.run]
      rw [hCtxTokB, hAppOk]
      rfl)
  set stAfterApp := LedgerState.popAuthFrame stAppChild
  have hNestedApp : (nestedSacApprove env.ctx wTokB (.contract wSwap) (.contract wPool) 101 1000).run cbEntered =
      (.ok (), stAfterApp) := by
    unfold nestedSacApprove
    simp only [ExceptT.run, StellarAsset.Address.value]
    rw [hAppCall]
  have hCbReentry : LedgerState.reentryDistance st1.activeFrames wSwap = none := by
    simp [LedgerState.State.activeFrames, hSt1NoS, hSt1Auth, hSt0Frames]; rfl
  have hCbCall := ledgerCall_ok (callee := wSwap) (func := "execute_flash_loan")
    (args := [StellarAsset.intValue 100, StellarAsset.intValue 1])
    hCbReentry (by
      show (do
        nestedSacApprove env.ctx wTokB (.contract wSwap) (.contract wPool) 101 1000
        pure RuntimeVal.void).run cbEntered = (.ok .void, stAfterApp)
      simp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind,
        Pure.pure, ExceptT.pure]
      have h' : nestedSacApprove env.ctx wTokB (.contract wSwap) (.contract wPool) 101 1000 cbEntered =
          (.ok (), stAfterApp) := hNestedApp
      rw [h']; rfl)
  set stAfterCb := LedgerState.popAuthFrame stAfterApp
  have hStAfterCbStore : stAfterCb.store = stAppStore := rfl
  have hStAfterCbAuth : stAfterCb.auth = st0.auth := by
    have hPop1 : stAfterApp.auth = cbEntered.auth := by
      change (cbEntered.auth.pushFrame appInv).popFrame = cbEntered.auth
      rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants]
      exact afterFailedChild_eq_self cbEntered.auth (by
        simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hSt1Auth,
          st0, env, baseEnv, wEnv, wAuthWithGrants, InvokerAuth.pushTrackers, InvokerAuth.expire])
    change stAfterApp.auth.popFrame = st0.auth
    rw [hPop1]
    change (st1.auth.pushFrame cbInv).popFrame = st0.auth
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants]
    rw [afterFailedChild_eq_self st1.auth (by rw [hSt1Auth]; exact hSt0Trackers), hSt1Auth]
  have hStAfterCbNoS : stAfterCb.signedAuthorization = none := by
    simp [stAfterCb, stAfterApp, stAppChild, LedgerState.popAuthFrame, hAppNoS]
  have hAppNonTemp : ∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → stAppStore slot = st1.store slot := by
    intro slot hNT
    have hNe : slot ≠ ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ :=
      fun hEq => hNT (hEq ▸ rfl)
    simp [stAppStore, SorobanLean.Host.Storage.updateSlot, hNe]
  have hWfAfterCb : WellFormedToken wTokB stAfterCb (updateBal wInitBal wPool wSwap 100) :=
    ⟨hStAfterCbNoS, hWf1.ttlLive,
      fun cid ref => by rw [hStAfterCbStore, hAppNonTemp _ (by simp)]; exact hWf1.noRef cid ref,
      hWf1.noRefTtl,
      by rw [hStAfterCbStore, hAppNonTemp _ (by simp)]; exact hWf1.hasAsset,
      by rw [hStAfterCbStore, hAppNonTemp _ (by simp)]; exact hWf1.hasMeta,
      fun owner hIn => by rw [hStAfterCbStore, hAppNonTemp _ (by simp)]; exact hWf1.hasBal owner hIn⟩
  have hCbBal : sacBalOf wTokB stAfterCb.store wPool = 49900 := by
    rw [hStAfterCbStore, sacBalOf_eq_of_slot_eq (hAppNonTemp _ (by simp)), hPayBal]
  -- Step 3: `nestedSacAllowance` returns `101`
  let allowInv : Auth.Invocation RuntimeVal :=
    ⟨wTokB, "allowance", [.contractAddress wSwap, .contractAddress wPool]⟩
  let allowEntered := LedgerState.pushAuthFrame allowInv stAfterCb
  have hWfAllowIn : WellFormedToken wTokB allowEntered (updateBal wInitBal wPool wSwap 100) :=
    ⟨by simp [allowEntered, LedgerState.pushAuthFrame, hStAfterCbNoS],
      hWfAfterCb.ttlLive, hWfAfterCb.noRef, hWfAfterCb.noRefTtl,
      hWfAfterCb.hasAsset, hWfAfterCb.hasMeta, hWfAfterCb.hasBal⟩
  have hAllowExt : StellarAsset.extend (wCtx wTokB) allowEntered = .ok allowEntered :=
    sacExtend_wellFormed hWfAllowIn
  have hAllowSlot101 : stAppStore ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨101, 1000⟩, some 1000⟩ := by
    simp [stAppStore]
  have hAllowReadEntry101 : SacAllowance.readEntry (wCtx wTokB).storage stAppStore
      (.contractAddress wSwap) (.contractAddress wPool) = .ok (some ⟨101, 1000⟩) :=
    sacAllowance_readEntry_at (by unfold SacContractBalance.Fits; decide) hAllowSlot101
  have hAllowRead101 : SacAllowance.read (wCtx wTokB).storage wTime stAppStore
      (.contractAddress wSwap) (.contractAddress wPool) = .ok 101 :=
    SacAllowance.read_live (wCtx wTokB).storage wTime stAppStore
      (.contractAddress wSwap) (.contractAddress wPool) ⟨101, 1000⟩ hAllowReadEntry101
      (by unfold wTime; decide)
  have hAllowEff := StellarAsset.allowance_effect (wCtx wTokB) allowEntered allowEntered
    (.contract wSwap) (.contract wPool) 101 hAllowExt hAllowRead101
  have hAllowReentry : LedgerState.reentryDistance stAfterCb.activeFrames wTokB = none := by
    simp [LedgerState.State.activeFrames, hStAfterCbNoS, hStAfterCbAuth, hSt0Frames]; rfl
  have hAllowCall := ledgerCall_ok (callee := wTokB) (func := "allowance")
    (args := [.contractAddress wSwap, .contractAddress wPool]) hAllowReentry (by
      show (LedgerState.liftExcept fun s =>
          (StellarAsset.allowance (withContractCtx env.ctx wTokB) s (.contract wSwap) (.contract wPool)).map
            fun (q, s') => (StellarAsset.intValue q, s')).run allowEntered =
        (.ok (StellarAsset.intValue 101), allowEntered)
      simp [LedgerState.liftExcept, ExceptT.run, hCtxTokB, hAllowEff, Except.map])
  set stAfterAllow := LedgerState.popAuthFrame allowEntered
  have hAllowAmt101 : StellarAsset.amount (StellarAsset.intValue 101) = .ok 101 := by
    unfold StellarAsset.amount StellarAsset.intValue SacContractBalance.decodeSigned128
    simp only [Except.ok.injEq]
    exact BitVec.toInt_ofInt_eq_self (by decide) (by decide) (by decide)
  have hNestedAllow : (nestedSacAllowance env.ctx wTokB (.contract wSwap) (.contract wPool)).run stAfterCb =
      (.ok 101, stAfterAllow) := by
    unfold nestedSacAllowance
    simp only [ExceptT.run, StellarAsset.Address.value]
    rw [hAllowCall]; dsimp only; rw [hAllowAmt101]
  have hStAfterAllowAuth : stAfterAllow.auth = st0.auth := by
    change (stAfterCb.auth.pushFrame allowInv).popFrame = st0.auth
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants,
      afterFailedChild_eq_self stAfterCb.auth (by rw [hStAfterCbAuth]; exact hSt0Trackers),
      hStAfterCbAuth]
  have hStAfterAllowNoS : stAfterAllow.signedAuthorization = none := by
    simp [stAfterAllow, allowEntered, LedgerState.popAuthFrame, LedgerState.pushAuthFrame, hStAfterCbNoS]
  have hStAfterAllowStore : stAfterAllow.store = stAppStore := rfl
  -- Step 4: `nestedSacTransferFrom` pulls `101` from `wSwap` to `wPool` (direct invoker `wPool`)
  let pullInv : Auth.Invocation RuntimeVal :=
    ⟨wTokB, "transfer_from", [.contractAddress wPool, .contractAddress wSwap, .contractAddress wPool,
      StellarAsset.intValue 101]⟩
  let pullEntered := LedgerState.pushAuthFrame pullInv stAfterAllow
  have hPullNoS : pullEntered.signedAuthorization = none := by
    simp [pullEntered, LedgerState.pushAuthFrame, hStAfterAllowNoS]
  have hPullFrames : pullEntered.auth.frames =
      pullInv :: poolInv :: ⟨wCtrl, "flash_loan", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [pullEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hStAfterAllowAuth, hSt0Frames]
  have hPullAuth : StellarAsset.authorize pullEntered (.contract wPool) (some (wCtx wTokB)) = .ok pullEntered :=
    authorize_direct_invoker pullEntered wPool (wCtx wTokB) hPullNoS hPullFrames
      (by simp [poolInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hWfPullIn : WellFormedToken wTokB pullEntered (updateBal wInitBal wPool wSwap 100) :=
    ⟨hPullNoS, hWfAfterCb.ttlLive, hWfAfterCb.noRef, hWfAfterCb.noRefTtl,
      hWfAfterCb.hasAsset, hWfAfterCb.hasMeta, hWfAfterCb.hasBal⟩
  have hPullExt : StellarAsset.extend (wCtx wTokB) pullEntered = .ok pullEntered :=
    sacExtend_wellFormed hWfPullIn
  have hPullAllowSpend : SacAllowance.spend (wCtx wTokB).storage wTime stAppStore
      (.contractAddress wSwap) (.contractAddress wPool) 101 =
      .ok (SorobanLean.Host.Storage.updateSlot stAppStore
        ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩
        (some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩)) := by
    have hW0 := sacAllowance_write_same_deadline_ok
      (tok := wTokB) (owner := wSwap) (spender := wPool) (store := stAppStore)
      (oldAmt := 101) (newAmt := 0) (liveUntil := 1000)
      (by unfold SacContractBalance.Fits; decide) (by unfold SacContractBalance.Fits; decide)
      (by unfold wTime; decide) (by unfold wTime; decide) hAllowSlot101
    unfold SacAllowance.spend
    have hAvail : SacAllowance.available wTime (some ⟨101, 1000⟩) = 101 := by
      unfold SacAllowance.available wTime; decide
    have hNotLt : ¬((101 : Int) < 101) := by decide
    have hPos : (0 : Int) < 101 := by decide
    have hFits0 : SacContractBalance.Fits ((101 : Int) - 101) := by
      unfold SacContractBalance.Fits; decide
    simp only [hAllowReadEntry101, hAvail, hNotLt, hPos, hFits0, ↓reduceIte,
      Bind.bind, Except.bind]
    simpa using hW0
  set stAfterAllowSpendStore := SorobanLean.Host.Storage.updateSlot stAppStore
    ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩
    (some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩)
  let stDelegated : LedgerState.State := { pullEntered with store := stAfterAllowSpendStore }
  have hDelNonTemp : ∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → stAfterAllowSpendStore slot = stAppStore slot := by
    intro slot hNT
    have hNe : slot ≠ ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ :=
      fun hEq => hNT (hEq ▸ rfl)
    simp [stAfterAllowSpendStore, SorobanLean.Host.Storage.updateSlot, hNe]
  have hWfDelegated : WellFormedToken wTokB stDelegated (updateBal wInitBal wPool wSwap 100) :=
    ⟨hPullNoS, hWfPullIn.ttlLive,
      fun cid ref => by rw [show stDelegated.store = stAfterAllowSpendStore from rfl, hDelNonTemp _ (by simp)]; exact hWfPullIn.noRef cid ref,
      hWfPullIn.noRefTtl,
      by rw [show stDelegated.store = stAfterAllowSpendStore from rfl, hDelNonTemp _ (by simp)]; exact hWfPullIn.hasAsset,
      by rw [show stDelegated.store = stAfterAllowSpendStore from rfl, hDelNonTemp _ (by simp)]; exact hWfPullIn.hasMeta,
      fun owner hIn => by rw [show stDelegated.store = stAfterAllowSpendStore from rfl, hDelNonTemp _ (by simp)]; exact hWfPullIn.hasBal owner hIn⟩
  have hPullSpend := sacSpend_wellFormed (src := wSwap) (amt := 101) hWfDelegated
    (by simp [ProtocolAddrs.allParties, wAddrs])
    (by unfold updateBal wInitBal wUser wPool wSwap; decide)
    (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wSwap; decide)
  let stPullSpent : LedgerState.State := { stDelegated with
    store := SorobanLean.Host.Storage.updateSlot stAfterAllowSpendStore
      ⟨wTokB, .persistent, SacContractBalance.key wSwap⟩
      (some ⟨SacContractBalance.encode ⟨updateBal wInitBal wPool wSwap 100 wSwap - 101, true, false⟩, some 600000⟩) }
  have hWfPullSpent : WellFormedToken wTokB stPullSpent
      (fun p => if p = wSwap then updateBal wInitBal wPool wSwap 100 wSwap - 101 else updateBal wInitBal wPool wSwap 100 p) :=
    wellFormed_updateSlot_bal hWfDelegated wSwap
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wSwap; decide)
  have hPullRecv := sacReceive_wellFormed (dst := wPool) (amt := 101) hWfPullSpent
    (by simp [ProtocolAddrs.allParties, wAddrs])
    (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wSwap; decide)
  let stPullRec : LedgerState.State := { stPullSpent with
    store := SorobanLean.Host.Storage.updateSlot stPullSpent.store
      ⟨wTokB, .persistent, SacContractBalance.key wPool⟩
      (some ⟨SacContractBalance.encode ⟨(if wPool = wSwap then updateBal wInitBal wPool wSwap 100 wSwap - 101
          else updateBal wInitBal wPool wSwap 100 wPool) + 101, true, false⟩, some 600000⟩) }
  have hWfPullRec : WellFormedToken wTokB stPullRec
      (fun p => if p = wPool then
          (if wPool = wSwap then updateBal wInitBal wPool wSwap 100 wSwap - 101
           else updateBal wInitBal wPool wSwap 100 wPool) + 101
        else if p = wSwap then updateBal wInitBal wPool wSwap 100 wSwap - 101
        else updateBal wInitBal wPool wSwap 100 p) :=
    wellFormed_updateSlot_bal hWfPullSpent wPool
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wSwap; decide)
  obtain ⟨pullEvs, hPullEv⟩ := transferEvent_wellFormed hWfPullRec wSwap wPool 101
  set stPullChild : LedgerState.State := { stPullRec with events := pullEvs }
  have hPullAllowSpend' : SacAllowance.spend (wCtx wTokB).storage (wCtx wTokB).time pullEntered.store
      (StellarAsset.Address.contract wSwap).value (StellarAsset.Address.contract wPool).value 101 =
      .ok stAfterAllowSpendStore := hPullAllowSpend
  have hPullStep : sacTransferFromStep (wCtx wTokB) pullEntered (.contract wPool) (.contract wSwap) (.contract wPool) 101 =
      .ok stPullChild := by
    unfold sacTransferFromStep
    have hNotNeg : ¬((101 : Int) < 0) := by decide
    have hSp' : StellarAsset.spend (wCtx wTokB) { pullEntered with store := stAfterAllowSpendStore }
        (.contract wSwap) 101 = .ok stPullSpent := hPullSpend
    have hRc' : StellarAsset.receive (wCtx wTokB) stPullSpent (.contract wPool) 101 =
        .ok stPullRec := hPullRecv
    simp only [hNotNeg, ↓reduceIte, hPullAuth, hPullExt, hPullAllowSpend', hSp', hRc', hPullEv,
      Bind.bind, Except.bind, Pure.pure, Except.pure]
    rfl
  have hPullReentry : LedgerState.reentryDistance stAfterAllow.activeFrames wTokB = none := by
    simp [LedgerState.State.activeFrames, hStAfterAllowNoS, hStAfterAllowAuth, hSt0Frames]; rfl
  have hPullCall := ledgerCall_ok (callee := wTokB) (func := "transfer_from")
    (args := [.contractAddress wPool, .contractAddress wSwap, .contractAddress wPool, StellarAsset.intValue 101])
    hPullReentry (by
      show (LedgerState.liftExcept fun s =>
          (sacTransferFromStep (withContractCtx env.ctx wTokB) s (.contract wPool) (.contract wSwap) (.contract wPool) 101).map
            (RuntimeVal.void, ·)).run pullEntered = (.ok .void, stPullChild)
      simp [LedgerState.liftExcept, ExceptT.run, hCtxTokB, hPullStep, Except.map])
  set stAfterPull := LedgerState.popAuthFrame stPullChild
  have hNestedPull : (nestedSacTransferFrom env.ctx wTokB (.contract wPool) (.contract wSwap) (.contract wPool) 101).run stAfterAllow =
      (.ok (), stAfterPull) := by
    unfold nestedSacTransferFrom
    simp only [ExceptT.run, StellarAsset.Address.value]
    rw [hPullCall]
  have hPullBal : sacBalOf wTokB stAfterPull.store wPool = 50001 := by
    have hEff := (nestedSacTransferFrom_balance_effect hNestedPull).2.2 (by decide)
    rw [hEff.2.1]
    change sacBalOf wTokB stAfterCb.store wPool + 101 = 50001
    rw [hCbBal]; decide
  -- Step 5: `finalize` writes updated market (`cash := 50001`, `revenue := 1`) and emits `"flash_loan"`
  let nextMkt : PoolMarketState :=
    { { wMarket with flashloanFeeBps := 9 } with
      cash := ({ wMarket with flashloanFeeBps := 9 } : PoolMarketState).cash + 1
      revenue := ({ wMarket with flashloanFeeBps := 9 } : PoolMarketState).revenue + 1 }
  have hSet := nestedStorageSet_ok env.ctx stAfterPull wPool poolMarketCodec ⟨1, wTokB⟩ nextMkt rfl
  set stSetStore := SorobanLean.Host.Storage.updateSlot stAfterPull.store
    ⟨wPool, .persistent, poolMarketCodec.encodeKey ⟨1, wTokB⟩⟩
    (some ⟨poolMarketCodec.encodeValue nextMkt, match stAfterPull.store ⟨wPool, .persistent, poolMarketCodec.encodeKey ⟨1, wTokB⟩⟩ with
      | some previous => previous.liveUntilLedger
      | none => (wCtx wPool).storage.ttlForNewEntry .persistent⟩)
  let stSet : LedgerState.State := { stAfterPull with store := stSetStore }
  let stFin : LedgerState.State :=
    { stSet with events := Events.publish stSet.events wPool [.symbol "flash_loan".toUTF8] (StellarAsset.intValue 1) }
  have hBody : (poolFlashLoanBody wAddrs env.ctx req).run st0 = (.ok (StellarAsset.intValue 1), stFin) := by
    unfold poolFlashLoanBody
    dsimp only [ExceptT.run, wAddrs, req]
    rw [hFeeOne]
    have hP1 : nestedSacTransfer env.ctx wTokB (.contract wPool) (.contract wSwap) 100 st0 = (.ok (), st1) := hPay'
    rw [hP1]; dsimp only
    have hCheck1 : ¬(sacBalOf wTokB st1.store wPool ≠ sacBalOf wTokB st0.store wPool - 100) := by
      rw [hPayBal, hPreBal]; decide
    simp only [hCheck1, ↓reduceIte]
    rw [hCbCall]; dsimp only
    have hCheck2 : ¬(sacBalOf wTokB stAfterCb.store wPool ≠ sacBalOf wTokB st0.store wPool - 100) := by
      rw [hCbBal, hPreBal]; decide
    simp only [hCheck2, ↓reduceIte]
    have hA1 : nestedSacAllowance env.ctx wTokB (.contract wSwap) (.contract wPool) stAfterCb =
        (.ok 101, stAfterAllow) := hNestedAllow
    rw [hA1]; dsimp only
    have hNotShort : ¬((101 : Int) < 100 + 1) := by decide
    simp only [hNotShort, ↓reduceIte]
    have hPull1 : nestedSacTransferFrom env.ctx wTokB (.contract wPool) (.contract wSwap) (.contract wPool) (100 + 1) stAfterAllow =
        (.ok (), stAfterPull) := hNestedPull
    rw [hPull1]; dsimp only
    have hCheck3 : ¬(sacBalOf wTokB stAfterPull.store wPool ≠ sacBalOf wTokB st0.store wPool + 1) := by
      rw [hPullBal, hPreBal]; decide
    simp only [hCheck3, ↓reduceIte]
    simp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.mk, StateT.bind,
      Pure.pure, ExceptT.pure]
    have hSet1 : nestedStorageSet env.ctx wPool poolMarketCodec ⟨1, wTokB⟩ nextMkt stAfterPull =
        (.ok (), stSet) := hSet
    rw [hSet1]; rfl
  have hPoolReentry : LedgerState.reentryDistance env.state.activeFrames wPool = none := by
    simp [LedgerState.State.activeFrames, env, baseEnv, wEnv, wAuthWithGrants]; rfl
  have hPoolCall := ledgerCall_ok hPoolReentry hBody
  let nextEnv : EnvState := { env with state := LedgerState.popAuthFrame stFin }
  have hFlow : poolFlashLoanFlow wAddrs (.contract wUser) env req = ok ((nextMkt, 1), nextEnv) := by
    unfold poolFlashLoanFlow HostBridge.invokeContract HostBridge.liftHost
    have hCond : (req.market.isFlashloanable &&
        decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
          req.receiverId ≠ wAddrs.poolId ∧ req.receiverId ≠ wAddrs.controllerId)) = true := by
      unfold req wAddrs wMarket wSwap wPool wCtrl; decide
    simp only [hAuth, hCond, requireCond_true, bind_ok]
    have hPoolCall' : LedgerState.call .prohibited wAddrs.poolId "flash_loan"
        [StellarAsset.intValue req.amount] (poolFlashLoanBody wAddrs env.ctx req) env.state =
        (.ok (StellarAsset.intValue 1), LedgerState.popAuthFrame stFin) := hPoolCall
    rw [hPoolCall']
    simp only [Except.map, bind_ok]
    have hF : flashFee req.amount req.market.flashloanFeeBps = 1 := hFeeOne
    rw [hF]
  have hSpec := poolFlashLoanFlow_reconciliation_and_conservation wAddrs (.contract wUser) env nextEnv req
    nextMkt 1 wAddrs.allParties wTokB_disjoint wAddrs_distinct
    (by simp [ProtocolAddrs.allParties, wAddrs]) (by simp [ProtocolAddrs.allParties, wAddrs, req]) hFlow
  have hEnvPool : sacBalOf wTokB env.state.store wPool = 50000 := hPreBal
  have hEnvSwap : sacBalOf wTokB env.state.store wSwap = 50000 := by
    have hEq := sacBalOf_eq_of_slot_eq (hFlashNonTemp ⟨wTokB, .persistent, SacContractBalance.key wSwap⟩ (by simp))
    change sacBalOf wTokB wFlashStore wSwap = 50000
    rw [hEq, wStore_sacBal_tok wTokB (Or.inr rfl) wSwap (Or.inr (Or.inr (Or.inr (Or.inl rfl))))]
    unfold wInitBal wUser wPool wSwap; decide
  refine ⟨nextMkt, nextEnv, hFlow, by unfold nextMkt wMarket; decide, by unfold nextMkt wMarket; decide,
    hSpec.2.2.2.2.2.2.2.2.2.1, ?_, ?_⟩
  · have hP := hSpec.2.2.2.2.2.2.2.1.2
    simp only [wAddrs, req] at hP; rw [hP, hEnvPool]; decide
  · have hS := hSpec.2.2.2.2.2.2.2.2.1
    simp only [req] at hS; rw [hS, hEnvSwap]; decide

/-- Concrete non-vacuity witness 5: full leveraged `flashPositionFlow` concretely executes to `ok`
on `EnvState`, opening a new leveraged position from an empty account (`collateral = 0, debt = 0`):
- Fee-free debt mint (`amount = 1000` `wTokB`, `fee = 0`) from `wPool → wCtrl → wSwap`,
- Receiver callback `wSwap.execute_flash_position` delivers `2000` `wTokA` to `wCtrl`,
- Measured collateral delta `2000 ≥ minCollateral (2000)` deposited `wCtrl → wPool`,
- Post-position open check (`collateral = 2000 > 0 ∧ debt = 1000 > 0`) and WAD USD solvency check
  (`1000 * 10000 ≤ 2000 * 7500`) pass,
- Zero stranded `wTokA`/`wTokB` on `wCtrl` and exact 6-party SAC conservation for BOTH tokens. -/
theorem flashPositionFlow_concrete_nonvacuous :
    let env := wEnv wCtrl wUser "flash_position" []
    let req : FlashPositionRequest :=
      { accountId := 7, hubId := 1, debtTokenId := wTokB, colTokenId := wTokA,
        receiverId := wSwap, amount := 1000, minCollateral := 2000, colDelivered := 2000,
        colPriceWad := WAD, debtPriceWad := WAD, colDecimals := 7, debtDecimals := 7,
        debtMarket := wMarket, colMarket := wMarket, account := wAccount }
    ∃ aOut debtMktOut colMktOut next,
      flashPositionFlow wAddrs (.contract wUser) env req =
        ok ((aOut, debtMktOut, colMktOut, 2000, 0), next) ∧
      aOut.collateral = 2000 ∧ aOut.debt = 1000 ∧
      debtMktOut.cash = 49000 ∧ debtMktOut.totalBorrowed = 1000 ∧ debtMktOut.revenue = 0 ∧
      colMktOut.cash = 52000 ∧ colMktOut.totalSupplied = 52000 ∧
      sacBalOf wTokB next.state.store wCtrl = sacBalOf wTokB env.state.store wCtrl ∧
      sacBalOf wTokA next.state.store wCtrl = sacBalOf wTokA env.state.store wCtrl ∧
      sumBalances wTokB next.state.store wAddrs.allParties =
        sumBalances wTokB env.state.store wAddrs.allParties ∧
      sumBalances wTokA next.state.store wAddrs.allParties =
        sumBalances wTokA env.state.store wAddrs.allParties := by
  intro env req
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hCond : (req.debtMarket.isFlashloanable &&
      decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
        req.receiverId ≠ wAddrs.poolId ∧ req.receiverId ≠ wAddrs.controllerId ∧
        0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = true := by
    unfold req wAddrs wMarket wSwap wPool wCtrl WAD; decide
  have hWfA0 : WellFormedToken wTokA env.state wInitBal := wStore_wellFormed wTokA (Or.inl rfl) _
  have hWfB0 : WellFormedToken wTokB env.state wInitBal := wStore_wellFormed wTokB (Or.inr rfl) _
  have hEnvFrames : env.state.auth.frames = ⟨wCtrl, "flash_position", []⟩ :: [⟨wUser, "caller", []⟩] := rfl
  have hEnvTrackers : InvokerAuth.expire env.state.auth.invokerTrackers = env.state.auth.invokerTrackers := rfl
  -- Step 1: Pool mints fee-free debt (`1000` `wTokB` from `wPool` to `wCtrl`) and writes `debtMarket1`
  let debtMkt1 : PoolMarketState :=
    { req.debtMarket with
      cash := req.debtMarket.cash - req.amount
      totalBorrowed := req.debtMarket.totalBorrowed + req.amount }
  obtain ⟨e2, h2, h2Ctx, hWfB2, h2Auth, h2Ttl, h2NoS, h2Other⟩ :=
    invokeTransferWriteEmit_direct_ok env wPool "pool_borrow" [StellarAsset.intValue 1000]
      wCtrl 1000 poolMarketCodec ⟨1, wTokB⟩ debtMkt1 "pool_flash_borrow" (StellarAsset.intValue 1000)
      rfl hWfB0
      (by rw [hEnvFrames]; rfl) (by rw [hEnvFrames]; rfl) (by decide)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker])
      hEnvTrackers rfl
      (by simp [ProtocolAddrs.allParties, wAddrs]) (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold wInitBal wUser wPool; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
      (fun ref => by simp [poolMarketCodec])
  have hWfA2 : WellFormedToken wTokA e2.state wInitBal :=
    wellFormed_of_other_contract_store hWfA0 h2NoS h2Ttl hWfB2.noRef
      (fun slot hSlot => h2Other slot (by rw [hSlot]; decide) (by rw [hSlot]; decide))
  -- Step 2: Controller forwards `1000` `wTokB` from `wCtrl` to `wSwap` (direct invoker `wCtrl`)
  obtain ⟨e3, h3, h3Ctx, hWfB3, h3Auth, h3Ttl, h3NoS, h3Other⟩ :=
    sacTransferOn_direct_ok wCtrl wSwap 1000
      (by rw [h2Ctx]; rfl) hWfB2
      (by rw [h2Auth, hEnvFrames]; rfl) (by rw [h2Auth, hEnvFrames])
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      (by rw [h2Auth]; exact hEnvTrackers)
      (by simp [ProtocolAddrs.allParties, wAddrs]) (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold updateBal wInitBal wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
  have hWfA3 : WellFormedToken wTokA e3.state wInitBal :=
    wellFormed_of_other_contract_store hWfA2 h3NoS h3Ttl hWfB3.noRef
      (fun slot hSlot => h3Other slot (by rw [hSlot]; decide))
  -- Step 3: Receiver callback `wSwap.execute_flash_position` delivers `2000` `wTokA` to `wCtrl`
  let cbArgs : List RuntimeVal :=
    [(StellarAsset.Address.contract wUser).value, .u64 (BitVec.ofNat 64 7),
     .contractAddress wTokB, StellarAsset.intValue 1000, StellarAsset.intValue 0,
     StellarAsset.intValue 1000, .contractAddress wCtrl]
  let cbInv : Auth.Invocation RuntimeVal := ⟨wSwap, "execute_flash_position", cbArgs⟩
  let cbEntered := LedgerState.pushAuthFrame cbInv e3.state
  have hCbNoS : cbEntered.signedAuthorization = none := by
    simp [cbEntered, LedgerState.pushAuthFrame, h3NoS]
  have hWfACbIn : WellFormedToken wTokA cbEntered wInitBal :=
    ⟨hCbNoS, hWfA3.ttlLive, hWfA3.noRef, hWfA3.noRefTtl, hWfA3.hasAsset, hWfA3.hasMeta, hWfA3.hasBal⟩
  have hCbFrames : cbEntered.auth.frames =
      cbInv :: ⟨wCtrl, "flash_position", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, h3Auth, h2Auth, hEnvFrames]
  have hCbTrackers : InvokerAuth.expire cbEntered.auth.invokerTrackers = cbEntered.auth.invokerTrackers := by
    simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, h3Auth, h2Auth,
      env, wEnv, wAuthWithGrants, InvokerAuth.pushTrackers, InvokerAuth.expire]
  obtain ⟨stCb1, hCbTr, hWfACb1, hCb1Auth, hCb1Ttl, hCb1NoS, hCb1Other⟩ :=
    nestedSacTransfer_direct_ok wSwap wCtrl 2000 hWfACbIn
      (by rw [hCbFrames]; rfl) hCbFrames
      (by simp [cbInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      hCbTrackers
      (by simp [ProtocolAddrs.allParties, wAddrs]) (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold wInitBal wUser wPool wSwap; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wSwap; decide)
      (by unfold wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
  have hCtxTokA : withContractCtx e3.ctx wTokA = wCtx wTokA := by
    rw [h3Ctx, h2Ctx]; unfold withContractCtx wCtx; rfl
  have hCtxTokA0 : withContractCtx (wCtx wTokA) wTokA = wCtx wTokA := by
    unfold withContractCtx wCtx; rfl
  have hCbTr' : (nestedSacTransfer e3.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000).run cbEntered =
      (.ok (), stCb1) := by
    unfold nestedSacTransfer at hCbTr ⊢; simpa [hCtxTokA, hCtxTokA0] using hCbTr
  have hCbReentry : LedgerState.reentryDistance e3.state.activeFrames wSwap = none := by
    simp [LedgerState.State.activeFrames, h3NoS, h3Auth, h2Auth, hEnvFrames]; rfl
  have hCbCall := ledgerCall_ok (callee := wSwap) (func := "execute_flash_position") (args := cbArgs)
    hCbReentry (by
      show (do
        nestedSacTransfer e3.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000
        pure RuntimeVal.void).run cbEntered = (.ok .void, stCb1)
      simp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind,
        Pure.pure, ExceptT.pure]
      have h' : nestedSacTransfer e3.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000 cbEntered =
          (.ok (), stCb1) := hCbTr'
      rw [h']; rfl)
  let e4 : EnvState := { e3 with state := LedgerState.popAuthFrame stCb1 }
  have hCbInv : HostBridge.invokeContract e3 wSwap "execute_flash_position" cbArgs
      (do
        nestedSacTransfer e3.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000
        pure RuntimeVal.void) = ok (.void, e4) := by
    unfold HostBridge.invokeContract HostBridge.liftHost
    rw [hCbCall]; rfl
  have h4Auth : e4.state.auth = env.state.auth := by
    change stCb1.auth.popFrame = env.state.auth
    rw [hCb1Auth]
    change (e3.state.auth.pushFrame cbInv).popFrame = env.state.auth
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants,
      afterFailedChild_eq_self e3.state.auth (by rw [h3Auth, h2Auth]; exact hEnvTrackers),
      h3Auth, h2Auth]
  have h4NoS : e4.state.signedAuthorization = none := by
    simp [e4, LedgerState.popAuthFrame, hCb1NoS]
  have hWfA4 : WellFormedToken wTokA e4.state (updateBal wInitBal wSwap wCtrl 2000) :=
    ⟨h4NoS, hWfACb1.ttlLive, hWfACb1.noRef, hWfACb1.noRefTtl,
      hWfACb1.hasAsset, hWfACb1.hasMeta, hWfACb1.hasBal⟩
  have hDepositEq : sacBalOf wTokA e4.state.store wCtrl - sacBalOf wTokA e3.state.store wCtrl = 2000 := by
    have hEff := (nestedSacTransfer_balance_effect hCbTr').2.2 (by decide)
    change sacBalOf wTokA stCb1.store wCtrl - sacBalOf wTokA e3.state.store wCtrl = 2000
    rw [hEff.2.1]
    change sacBalOf wTokA e3.state.store wCtrl + 2000 - sacBalOf wTokA e3.state.store wCtrl = 2000
    omega
  -- Step 4: Controller deposits `2000` `wTokA` to `wPool` (direct invoker `wCtrl`) and writes `colMarket1`
  obtain ⟨e5, h5, h5Ctx, hWfA5, h5Auth, h5Ttl, h5NoS, _⟩ :=
    sacTransferOn_direct_ok wCtrl wPool 2000
      (by change e3.ctx = wCtx e3.ctx.contractId; rw [h3Ctx, h2Ctx]; rfl) hWfA4
      (by rw [h4Auth, hEnvFrames]; rfl) (by rw [h4Auth, hEnvFrames])
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      (by rw [h4Auth]; exact hEnvTrackers)
      (by simp [ProtocolAddrs.allParties, wAddrs]) (by simp [ProtocolAddrs.allParties, wAddrs])
      (by decide) (by decide)
      (by unfold updateBal wInitBal wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
      (by unfold updateBal wInitBal SacContractBalance.Fits wUser wPool wCtrl wSwap; decide)
  let colMkt1 : PoolMarketState :=
    { req.colMarket with
      cash := req.colMarket.cash + 2000
      totalSupplied := req.colMarket.totalSupplied + 2000 }
  obtain ⟨e6, h6, h6Ctx, h6Auth, _, _, _, _⟩ :=
    invokeWriteEmit_ok e5 wPool "pool_supply" [StellarAsset.intValue 2000]
      poolMarketCodec ⟨1, wTokA⟩ colMkt1 "pool_flash_supply" (StellarAsset.intValue 2000)
      (by rw [h5Ctx]; change e3.ctx = wCtx e3.ctx.contractId; rw [h3Ctx, h2Ctx]; rfl) h5NoS
      (by rw [h5Auth, h4Auth, hEnvFrames]; rfl)
      (by rw [h5Auth, h4Auth]; exact hEnvTrackers)
      (fun ref => by simp [poolMarketCodec])
  -- Step 5-6: Persist `nextAccount` on `wCtrl` and emit `"flash_position"` with `fee = 0`
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + 1000 }
  obtain ⟨e7, h7, _, _, _, _, _⟩ :=
    storageSetOn_ok e6 wCtrl controllerAccountCodec 7 nextAccount
      (by rw [h6Ctx, h5Ctx]; change e3.ctx = wCtx e3.ctx.contractId; rw [h3Ctx, h2Ctx]; rfl)
  obtain ⟨e8, h8, _, _, _⟩ := emitEventOn_spec e7 wCtrl [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
  have hOpenOk : decide (0 < nextAccount.collateral ∧ 0 < nextAccount.debt) = true := by
    unfold nextAccount req wAccount; decide
  have hHealthyOk : isHealthyUsdWad nextAccount.collateral nextAccount.debt nextAccount.ltvBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true := by
    unfold isHealthyUsdWad assetUsdWad nextAccount req wAccount WAD BPS; decide
  have hFlow : flashPositionFlow wAddrs (.contract wUser) env req =
      ok ((nextAccount, debtMkt1, colMkt1, 2000, 0), e8) := by
    unfold flashPositionFlow
    simp only [hAuth, hCond, requireCond_true, bind_ok]
    change (do
      let e2' ← invokeTransferWriteEmit env wPool "pool_borrow" [StellarAsset.intValue 1000]
        wTokB (.contract wPool) (.contract wCtrl) 1000 poolMarketCodec ⟨1, wTokB⟩ debtMkt1
        "pool_flash_borrow" (StellarAsset.intValue 1000)
      let e3' ← sacTransferOn e2' wTokB (.contract wCtrl) (.contract wSwap) 1000
      let colBalBefore := sacBalOf wTokA e3'.state.store wCtrl
      let resCb ← HostBridge.invokeContract e3' wSwap "execute_flash_position" cbArgs
        (do
          nestedSacTransfer e3'.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000
          pure RuntimeVal.void)
      let e4' := resCb.2
      let colDeposit := sacBalOf wTokA e4'.state.store wCtrl - colBalBefore
      let () ← requireCond (decide (2000 ≤ colDeposit))
      let e5' ← sacTransferOn e4' wTokA (.contract wCtrl) (.contract wPool) colDeposit
      let colMarket1' : PoolMarketState :=
        { req.colMarket with
          cash := req.colMarket.cash + colDeposit
          totalSupplied := req.colMarket.totalSupplied + colDeposit }
      let e6' ← invokeWriteEmit e5' wPool "pool_supply" [StellarAsset.intValue colDeposit]
        poolMarketCodec ⟨1, wTokA⟩ colMarket1' "pool_flash_supply" (StellarAsset.intValue colDeposit)
      let nextAcc' : AccountPositionState :=
        { req.account with collateral := req.account.collateral + colDeposit, debt := req.account.debt + 1000 }
      let () ← requireCond (decide (0 < nextAcc'.collateral ∧ 0 < nextAcc'.debt))
      let () ← requireCond (isHealthyUsdWad nextAcc'.collateral nextAcc'.debt nextAcc'.ltvBps
        req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals)
      let e7' ← storageSetOn e6' wCtrl controllerAccountCodec 7 nextAcc'
      let e8' ← emitEventOn e7' wCtrl [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
      ok ((nextAcc', debtMkt1, colMarket1', colDeposit, (0 : Int)), e8')) =
        ok ((nextAccount, debtMkt1, colMkt1, 2000, 0), e8)
    rw [h2]; simp only [bind_ok]
    rw [h3]; simp only [bind_ok]
    rw [hCbInv]; simp only [bind_ok]
    rw [hDepositEq]
    have hMinOk : decide ((2000 : Int) ≤ 2000) = true := by decide
    rw [hMinOk, requireCond_true]; simp only [bind_ok]
    rw [h5]; simp only [bind_ok]
    rw [h6]; simp only [bind_ok]
    rw [hOpenOk, requireCond_true]; simp only [bind_ok]
    rw [hHealthyOk, requireCond_true]; simp only [bind_ok]
    rw [h7]; simp only [bind_ok]
    rw [h8]; simp only [bind_ok]
    rfl
  have hSpec := flashPositionFlow_accounting_conservation_and_isolation wAddrs (.contract wUser) env e8 req
    nextAccount debtMkt1 colMkt1 2000 0 wAddrs.allParties
    wAddrs_distinct wTokB_disjoint wTokA_disjoint (by decide) wAddrs_distinct
    (by simp [ProtocolAddrs.allParties, wAddrs]) (by simp [ProtocolAddrs.allParties, wAddrs])
    (by simp [ProtocolAddrs.allParties, wAddrs, req]) hFlow
  exact ⟨nextAccount, debtMkt1, colMkt1, e8, hFlow,
    by unfold nextAccount req wAccount; decide,
    by unfold nextAccount req wAccount; decide,
    by unfold debtMkt1 req wMarket; decide,
    by unfold debtMkt1 req wMarket; decide,
    by unfold debtMkt1 req wMarket; decide,
    by unfold colMkt1 req wMarket; decide,
    by unfold colMkt1 req wMarket; decide,
    hSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1,
    hSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1,
    hSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1,
    hSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1⟩

end NonVacuity

end SorobanBridge.ProtocolFlows

#assert_module_standard_axioms
