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
     `controllerLiquidateFlow` (repayment + excess refund + collateral seizure
     with protocol fee + optional dust bad-debt socialization).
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
     `swapDebtFlow`, `flashPositionFlow`, and `defindexStrategyFlow`
     (`deposit`, `withdraw`, `harvest`) — each with authorization rollback,
     slippage / HF / repayment rollback, multi-party SAC balance conservation,
     zero-stranded-token invariant, persistent storage isolation, and event
     integrity (`inSuccessfulCall = true`).
4. **Concrete Non-Vacuity Witnesses**:
   - Executable witnesses on concrete `EnvState` values proving
     `controllerSupplyFlow`, `multiplyFlow` (with `MockSwapAggregator` over two
     distinct SAC tokens), and `defindexDepositFlow` / `defindexHarvestFlow`
     concretely succeed with conserved balances and valid events.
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

/-- Persistent storage codec for DeFindex `VaultAccount(vault) ↦ accountId` under `defindexId`. -/
def vaultAccountCodec : Storage.Codec Auth.ContractId RuntimeVal Nat RuntimeVal HostError where
  encodeKey vault := .vector [.symbol "VaultAccount".toUTF8, .contractAddress vault]
  encodeValue aid := .u64 (BitVec.ofNat 64 aid)
  decodeValue
    | .u64 v => .ok v.toNat
    | _ => .error HostError.unexpectedType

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

/-! ### 3.5 Controller Liquidation Flow (Repay + Excess Refund + Seizure + Bad-Debt Socialization) -/

structure LiquidateRequest where
  accountId : Nat
  hubId : Nat
  debtTokenId : Auth.ContractId
  colTokenId : Auth.ContractId
  repayOffered : Int
  seizedGross : Int
  protocolFee : Int
  dustCap : Int
  debtMarket : PoolMarketState
  colMarket : PoolMarketState
  account : AccountPositionState

def controllerLiquidateFlow (addrs : ProtocolAddrs) (liquidator : StellarAsset.Address)
    (env : EnvState) (req : LiquidateRequest) :
    Result ((AccountPositionState × Int × Int × Bool) × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  -- Must be unhealthy (`!isHealthyHf`), with valid positive repayment and bounded seizure/fee
  let () ← requireCond (!req.account.isHealthyHf)
  let () ← requireCond (decide (0 < req.repayOffered ∧ 0 < req.account.debt))
  let () ← requireCond (decide (0 < req.seizedGross ∧ req.seizedGross ≤ req.account.collateral))
  let () ← requireCond (decide (0 ≤ req.protocolFee ∧ req.protocolFee ≤ req.seizedGross))
  let seizedNet := req.seizedGross - req.protocolFee
  let () ← requireCond (decide (seizedNet ≤ req.colMarket.cash))
  -- 1. Debt repayment + excess refund
  let netRepay := min req.repayOffered req.account.debt
  let excessRefund := req.repayOffered - netRepay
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
      totalSupplied := req.colMarket.totalSupplied - req.seizedGross
      revenue := req.colMarket.revenue + req.protocolFee }
  let e4 ← invokeTransferWriteEmit e3 addrs.poolId "liq_seize"
    [StellarAsset.intValue req.seizedGross]
    req.colTokenId (.contract addrs.poolId) liquidator seizedNet
    poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMarket1
    "pool_liq_seize" (StellarAsset.intValue seizedNet)
  -- 3. Optional bad-debt socialization when insolvent dust remains (zero token movement)
  let remDebt := req.account.debt - netRepay
  let remCol := req.account.collateral - req.seizedGross
  let socialized := decide (remDebt > 0 ∧ remCol ≤ req.dustCap)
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

/-- A healthy account (`isHealthyHf = true`) cannot be liquidated; atomic rollback preserves `env`. -/
theorem controllerLiquidateFlow_healthy_rejected_rollback (addrs : ProtocolAddrs)
    (liquidator : StellarAsset.Address) (env : EnvState) (req : LiquidateRequest)
    (hHealthy : req.account.isHealthyHf = true) :
    HostBridge.runAtomic (controllerLiquidateFlow addrs liquidator) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold controllerLiquidateFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env liquidator); intro e1
  simp [hHealthy]

theorem controllerLiquidateFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : LiquidateRequest)
    (aOut : AccountPositionState) (excess seizedNet : Int) (socialized : Bool)
    (hDist : addrs.Distinct)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hTokDiff : req.debtTokenId ≠ req.colTokenId)
    (hFlow : controllerLiquidateFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, excess, seizedNet, socialized), next)) :
    req.account.isHealthyHf = false ∧
    seizedNet + req.protocolFee = req.seizedGross ∧
    0 ≤ excess ∧ 0 ≤ aOut.collateral ∧ 0 ≤ aOut.debt ∧
    (socialized = true → aOut.debt = 0) ∧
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
        StellarAsset.intValue (min req.repayOffered req.account.debt), false, true⟩] := by
  unfold controllerLiquidateFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hUnh, hFlow⟩ := result_bind_ok hFlow
  have hHF : req.account.isHealthyHf = false := by
    have h := requireCond_eq_ok hUnh
    cases hh : req.account.isHealthyHf <;> simp_all
  obtain ⟨⟨⟩, hB1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPosOff, hPosDebt⟩ := of_decide_eq_true (requireCond_eq_ok hB1)
  obtain ⟨⟨⟩, hB2, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPosSz, hLeCol⟩ := of_decide_eq_true (requireCond_eq_ok hB2)
  obtain ⟨⟨⟩, hB3, hFlow⟩ := result_bind_ok hFlow
  have ⟨hNonnegFee, hLeGross⟩ := of_decide_eq_true (requireCond_eq_ok hB3)
  obtain ⟨⟨⟩, hB4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨e5, finalDebt⟩, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  obtain ⟨_, _, _, _, h3Sum, h3Other, h3Slot, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h3
  obtain ⟨_, _, _, _, h4Sum, h4Other, h4Slot, _⟩ := invokeTransferWriteEmit_spec hColTok.1 h4
  obtain ⟨e7', h7Eq, _, h7Store, h7Ev⟩ := emitEventOn_spec e6 addrs.controllerId
    [.symbol "ctrl_liquidate".toUTF8] (StellarAsset.intValue (min req.repayOffered req.account.debt))
  rw [h7Eq] at h7; simp only [ok.injEq] at h7; subst e7'
  have h5Spec :
      (∀ tok, tok ≠ addrs.poolId → ∀ p, sacBalOf tok e5.state.store p = sacBalOf tok e4.state.store p) ∧
      (∀ slot, slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
        e5.state.store slot = e4.state.store slot) ∧
      0 ≤ finalDebt ∧
      (decide (req.account.debt - min req.repayOffered req.account.debt > 0 ∧
        req.account.collateral - req.seizedGross ≤ req.dustCap) = true → finalDebt = 0) := by
    by_cases hSoc : decide (req.account.debt - min req.repayOffered req.account.debt > 0 ∧
        req.account.collateral - req.seizedGross ≤ req.dustCap) = true
    · simp only [hSoc, ↓reduceIte] at h5
      obtain ⟨e5', hW, hOk⟩ := result_bind_ok h5
      simp only [ok.injEq, Prod.mk.injEq] at hOk
      obtain ⟨rfl, rfl⟩ := hOk
      obtain ⟨_, hWSlot, hWTok, _⟩ := invokeWriteEmit_spec hW
      exact ⟨hWTok, hWSlot, by omega, fun _ => rfl⟩
    · simp only [ite_eq_right hSoc, ok.injEq, Prod.mk.injEq] at h5
      obtain ⟨rfl, rfl⟩ := h5
      exact ⟨fun _ _ _ => rfl, fun _ _ => rfl, by omega, fun hc => absurd hc hSoc⟩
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
  refine ⟨hHF, by omega, by omega, by dsimp only; omega, h5Spec.2.2.1, h5Spec.2.2.2,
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

/-! ### 4.6 Flash Loan / Flash Position Flow (`contracts/pool/src/ops/flash.rs` + `controller/src/strategies/flash_{loan,position}.rs`) -/

/-- Half-up flash loan fee matching `Bps::flash_loan_fee_on` in `contracts/pool/src/ops/flash.rs:108`. -/
def flashFeeHalfUp (amount : Int) (feeBps : Nat) : Int :=
  (amount * (feeBps : Int) + BPS / 2) / BPS

theorem flashFeeHalfUp_isHalfUp (amount : Int) (feeBps : Nat) :
    FixedPoint.HalfUpSpec.IsHalfUp (amount * (feeBps : Int)) BPS (flashFeeHalfUp amount feeBps) := by
  unfold FixedPoint.HalfUpSpec.IsHalfUp flashFeeHalfUp BPS
  omega

/-- Error code thrown on flash-loan repayment shortfall (`FlashLoanError::InvalidFlashloanRepay`). -/
def FLASH_REPAY_ERR : UInt32 := 2001

structure FlashPositionRequest where
  hubId : Nat
  tokenId : Auth.ContractId
  receiverId : Auth.ContractId
  amount : Int
  repaidAmount : Int
  market : PoolMarketState

/-- Inner Pool body of `flashPositionFlow`: pays out `amount` to `receiverId`, calls
`receiverId.execute_flash_loan` under `.prohibited` reentry mode (where `receiverId` transfers
`repaidAmount` back to `poolId`), enforces mandatory repayment `repaidAmount ≥ amount + fee`
(rolling back on shortfall), books fee into pool cash & revenue, and emits `"flash_position"`. -/
def flashPoolBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : FlashPositionRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal := do
  let fee := flashFeeHalfUp req.amount req.market.flashloanFeeBps
  -- 1. Payout principal from pool to receiver
  nestedSacTransfer baseCtx req.tokenId (.contract addrs.poolId) (.contract req.receiverId) req.amount
  -- 2. Invoke receiver callback under `.prohibited` reentry; receiver transfers `repaidAmount` back
  fun st =>
    let cbArgs := [StellarAsset.intValue req.amount, StellarAsset.intValue fee]
    let cbBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal := do
      nestedSacTransfer baseCtx req.tokenId (.contract req.receiverId) (.contract addrs.poolId) req.repaidAmount
      pure .void
    match LedgerState.call .prohibited req.receiverId "execute_flash_loan" cbArgs cbBody st with
    | (.error e, rolledBack) => (.error e, rolledBack)
    | (.ok _, stAfterCb) =>
      -- 3. Mandatory repayment + fee reconciliation check
      if req.repaidAmount < req.amount + fee then
        (.error (.contractError FLASH_REPAY_ERR), stAfterCb)
      else
        let netGain := req.repaidAmount - req.amount
        let nextMarket : PoolMarketState :=
          { req.market with
            cash := req.market.cash + netGain
            revenue := req.market.revenue + netGain }
        (do
          nestedStorageSet baseCtx addrs.poolId poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket
          nestedEmitEvent addrs.poolId [.symbol "flash_position".toUTF8] (StellarAsset.intValue fee)
          pure (StellarAsset.intValue fee)).run stAfterCb

def flashPositionFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : FlashPositionRequest) :
    Result ((PoolMarketState × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (req.market.isFlashloanable &&
    decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
      req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId))
  let fee := flashFeeHalfUp req.amount req.market.flashloanFeeBps
  let res ← HostBridge.invokeContract e1 addrs.poolId "flash_loan"
    [StellarAsset.intValue req.amount]
    (flashPoolBody addrs e1.ctx req)
  let netGain := req.repaidAmount - req.amount
  let nextMarket : PoolMarketState :=
    { req.market with
      cash := req.market.cash + netGain
      revenue := req.market.revenue + netGain }
  ok ((nextMarket, fee), res.2)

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
    (hDisabled : req.market.isFlashloanable = false) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold flashPositionFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  simp [hDisabled]

/-- If the receiver fails to repay `amount + fee`, `flashPositionFlow` traps and `runAtomic`
rolls back the principal payout, pool state, and all events atomically. -/
theorem flashPositionFlow_unrepaid_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionRequest)
    (hShort : req.repaidAmount < req.amount + flashFeeHalfUp req.amount req.market.flashloanFeeBps) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold flashPositionFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  have hInvFail : HostBridge.invokeContract e1 addrs.poolId "flash_loan"
      [StellarAsset.intValue req.amount] (flashPoolBody addrs e1.ctx req) = .fail .panic := by
    unfold HostBridge.invokeContract HostBridge.liftHost LedgerState.call
    dsimp only
    cases hRe : LedgerState.checkReentry .prohibited e1.state.activeFrames addrs.poolId with
    | error => simp [Except.map]
    | ok u =>
      cases u
      dsimp only
      cases hRun : (flashPoolBody addrs e1.ctx req).run
          (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan", [StellarAsset.intValue req.amount]⟩ e1.state) with
      | mk res childSt =>
        cases res with
        | error e => simp [Except.map]
        | ok val =>
          exfalso
          unfold flashPoolBody at hRun
          obtain ⟨⟨⟩, s1, _, hRun⟩ := exceptState_bind_ok hRun
          dsimp only [ExceptT.run] at hRun
          cases hCb : LedgerState.call .prohibited req.receiverId "execute_flash_loan" _ _ s1 with
          | mk rCb stCb =>
            rw [hCb] at hRun
            cases rCb with
            | error e => cases (Prod.mk.inj hRun).1
            | ok _ =>
              simp only [hShort, ↓reduceIte] at hRun
              cases (Prod.mk.inj hRun).1
  simp [hInvFail]

/-- Full reconciliation & conservation theorem for `flashPositionFlow`:
- Exact half-up fee (`FixedPoint.HalfUpSpec.IsHalfUp`),
- Mandatory repayment `amount + fee ≤ repaidAmount`,
- Exact pool balance gain `+(repaidAmount - amount) ≥ fee` and receiver balance delta `-(repaidAmount - amount)`,
- Multi-party SAC balance conservation across any `Nodup` party list containing `poolId` and `receiverId`,
- Persistent storage isolation & `"flash_position"` event (`inSuccessfulCall = true`). -/
theorem flashPositionFlow_reconciliation_and_conservation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : FlashPositionRequest)
    (mOut : PoolMarketState) (fee : Int) (parties : List Auth.ContractId)
    (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hNodup : parties.Nodup) (hPoolIn : addrs.poolId ∈ parties) (hRecvIn : req.receiverId ∈ parties)
    (hFlow : flashPositionFlow addrs caller env req = ok ((mOut, fee), next)) :
    req.market.isFlashloanable = true ∧
    0 < req.amount ∧ 0 ≤ fee ∧
    FixedPoint.HalfUpSpec.IsHalfUp (req.amount * (req.market.flashloanFeeBps : Int)) BPS fee ∧
    req.amount + fee ≤ req.repaidAmount ∧
    sacBalOf req.tokenId next.state.store addrs.poolId =
      sacBalOf req.tokenId env.state.store addrs.poolId + (req.repaidAmount - req.amount) ∧
    sacBalOf req.tokenId next.state.store req.receiverId =
      sacBalOf req.tokenId env.state.store req.receiverId - (req.repaidAmount - req.amount) ∧
    sumBalances req.tokenId next.state.store parties =
      sumBalances req.tokenId env.state.store parties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.poolId, [.symbol "flash_position".toUTF8], StellarAsset.intValue fee,
        false, true⟩] := by
  unfold flashPositionFlow at hFlow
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
  unfold flashPoolBody at hRun
  obtain ⟨⟨⟩, s1, hPayOut, hRun⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run] at hRun
  cases hCb : LedgerState.call .prohibited req.receiverId "execute_flash_loan" _ _ s1 with
  | mk rCb stCb =>
    rw [hCb] at hRun
    cases rCb with
    | error e => cases (Prod.mk.inj hRun).1
    | ok vCb =>
      by_cases hShort : req.repaidAmount < req.amount + flashFeeHalfUp req.amount req.market.flashloanFeeBps
      · simp only [hShort, ↓reduceIte] at hRun
        cases (Prod.mk.inj hRun).1
      · simp only [hShort, ↓reduceIte] at hRun
        obtain ⟨⟨⟩, s2, hSet, hRun⟩ := exceptState_bind_ok hRun
        obtain ⟨⟨⟩, s3, hEv, hPure⟩ := exceptState_bind_ok hRun
        dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
        have hS3 : { s2 with events := (Events.publish s2.events addrs.poolId
            [.symbol "flash_position".toUTF8]
            (StellarAsset.intValue (flashFeeHalfUp req.amount req.market.flashloanFeeBps))) } = s3 :=
          (Prod.mk.inj hEv).2
        have hCh : s3 = childSt := (Prod.mk.inj hPure).2
        subst hCh; subst hS3
        -- Unpack callback call `hCb` to get the nested repayment `nestedSacTransfer`
        unfold LedgerState.call at hCb
        cases hReCb : LedgerState.checkReentry .prohibited s1.activeFrames req.receiverId with
        | error => simp [hReCb] at hCb
        | ok u =>
          cases u
          simp only [hReCb] at hCb
          cases hCbRun : (do
              nestedSacTransfer e1.ctx req.tokenId (.contract req.receiverId) (.contract addrs.poolId) req.repaidAmount
              pure RuntimeVal.void).run
              (LedgerState.pushAuthFrame ⟨req.receiverId, "execute_flash_loan",
                [StellarAsset.intValue req.amount,
                 StellarAsset.intValue (flashFeeHalfUp req.amount req.market.flashloanFeeBps)]⟩ s1) with
          | mk resCb stInner =>
            rw [hCbRun] at hCb
            cases resCb with
            | error => simp at hCb
            | ok _ =>
              simp only [Prod.mk.injEq, Except.ok.injEq] at hCb
              have hCbSt : LedgerState.popAuthFrame stInner = stCb := hCb.2
              subst hCbSt
              obtain ⟨⟨⟩, stAfterRepay, hRepay, hCbPure⟩ := exceptState_bind_ok hCbRun
              dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
              have hStInner : stAfterRepay = stInner := (Prod.mk.inj hCbPure).2
              subst hStInner
              obtain ⟨_, hSetSlot⟩ := nestedStorageSet_elim hSet
              have hSetPres : ∀ p, sacBalOf req.tokenId s2.store p =
                  sacBalOf req.tokenId stAfterRepay.store p := by
                intro p; apply sacBalOf_eq_of_slot_eq; apply hSetSlot
                intro hEq; exact hTok.1 (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
              have hPayEff := (nestedSacTransfer_balance_effect hPayOut).2.2 (Ne.symm hRecvNePool)
              have hRepEff := (nestedSacTransfer_balance_effect hRepay).2.2 hRecvNePool
              have hFeeNonneg : 0 ≤ flashFeeHalfUp req.amount req.market.flashloanFeeBps := by
                unfold flashFeeHalfUp BPS
                have hProd : 0 ≤ req.amount * (req.market.flashloanFeeBps : Int) :=
                  Int.mul_nonneg (by omega) (by omega)
                exact Int.ediv_nonneg (by omega) (by decide)
              refine ⟨hEnabled, hPosAmt, hFeeNonneg,
                flashFeeHalfUp_isHalfUp req.amount req.market.flashloanFeeBps, by omega,
                ?_, ?_, ?_, fun slot hNT hNonSac hNonMkt => ?_,
                ⟨s2.events.toList, Events.publish_spec _ _ _ _⟩⟩
              · change sacBalOf req.tokenId s2.store addrs.poolId = _
                rw [hSetPres addrs.poolId, hRepEff.2.1]
                change sacBalOf req.tokenId s1.store addrs.poolId + req.repaidAmount = _
                rw [hPayEff.1]
                change sacBalOf req.tokenId e1.state.store addrs.poolId - req.amount + req.repaidAmount = _
                rw [requireAuth_preserves_sacBal h1]; omega
              · change sacBalOf req.tokenId s2.store req.receiverId = _
                rw [hSetPres req.receiverId, hRepEff.1]
                change sacBalOf req.tokenId s1.store req.receiverId - req.repaidAmount = _
                rw [hPayEff.2.1]
                change sacBalOf req.tokenId e1.state.store req.receiverId + req.amount - req.repaidAmount = _
                rw [requireAuth_preserves_sacBal h1]; omega
              · change sumBalances req.tokenId s2.store parties = _
                rw [sumBalances_congr fun p _ => hSetPres p,
                  nestedSacTransfer_conserves_sum hNodup hRecvIn hPoolIn hRepay]
                change sumBalances req.tokenId s1.store parties = _
                rw [nestedSacTransfer_conserves_sum hNodup hPoolIn hRecvIn hPayOut]
                exact sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p
              · change s2.store slot = env.state.store slot
                rw [hSetSlot slot hNonMkt]
                change stAfterRepay.store slot = env.state.store slot
                rw [nestedSacTransfer_preserves_non_sac_slots hRepay slot hNT hNonSac]
                change s1.store slot = env.state.store slot
                rw [nestedSacTransfer_preserves_non_sac_slots hPayOut slot hNT hNonSac]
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
  -- 2. DeFindex strategy forwards `amount` to Pool and records VaultAccount mapping
  let e3 ← invokeTransferWriteEmit e2 addrs.defindexId "forward_deposit"
    [StellarAsset.intValue req.amount]
    req.tokenId (.contract addrs.defindexId) (.contract addrs.poolId) req.amount
    vaultAccountCodec addrs.userId req.accountId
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
      slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey addrs.userId⟩ →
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
  let e4 ← if isFull then storageRemoveOn e3 addrs.defindexId vaultAccountCodec addrs.userId else ok e3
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
      slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey addrs.userId⟩ →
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
      (∀ slot, slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey addrs.userId⟩ →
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
        wPool 1000 vaultAccountCodec wUser 1 "defindex_deposit" (StellarAsset.intValue 1000)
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

end NonVacuity

end SorobanBridge.ProtocolFlows

#assert_module_standard_axioms
