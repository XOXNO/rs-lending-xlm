import SacSupply

namespace LendingRepay.SacCalls

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private def callImport : Import := ⟨"d", "_", 6⟩

private def callType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

/-- Execute the Controller's checked d/_ import with its actual linked frame host.
For the resolved native SAC, the successful native balance result is committed
and marshalled into the caller's invocation-local object table. -/
theorem loaded_repay_successful_balance_import
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerSacImportChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (token pool : Auth.ContractId) (tokenWire vectorWire wire : BitVec 64)
    (value : BitVec 128) (objects : GuestObjects.Table) (scratch : BitVec 32) (rest : List Instr)
    (operands : state.frame.stack =
      [.i64 vectorWire, .i64 BalanceRequest.balanceSymbol, .i64 tokenWire, .i32 scratch])
    (decoded : GuestCall.decodeRequest state.host.objects
      [.i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire] =
        .ok (BalanceRequest.balanceRequest token pool))
    (next : GuestLedger.State)
    (returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (sacBalanceRequest token pool) state.host = (.ok (.int128 .signed value), next))
    (encoded : GuestInt256.encode state.host.objects (.int128 .signed value) = .ok (wire, objects)) :
      VM.step controller.core
          (LinkedLedger.contractFrameHost 28 controller.core ctx
            (LinkedLedger.runChild registry ctx fuel (depth + 1))) limits
          {state with frame := {state.frame with code := .call 10 :: rest}} =
        .next {state with
          «host» := {next with objects}
          frame := {state.frame with code := rest, stack := [.i64 wire, .i32 scratch]}} := by
  obtain ⟨isImport, imported, accepted⟩ := of_decide_eq_true checked
  change (VM.functionType controller.core 10).toOption = some callType at accepted
  have sig : VM.functionType controller.core 10 = .ok callType := by
    cases h : VM.functionType controller.core 10 <;> simp_all [Except.toOption]
  let nested := LinkedLedger.runChild registry ctx fuel (depth + 1)
  let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
  have step := VM.call_import_step controller.core callback limits
    state rest 10 callType callImport isImport imported sig
  have routed := LinkedLedger.contractFrameHost_call 28 controller.core ctx nested callImport
    #[.i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire]
    state.inst.memory state.host memoryExported (by decide)
  have reply := linked_sac_balance_call_success registry ctx fuel depth 6 state.host
    next token pool
    tokenWire vectorWire wire value objects state.inst.memory decoded returned encoded
  have response : callback callImport
      #[.i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire]
      state.inst.memory state.host =
        ⟨.ok (some (.i64 wire)), state.inst.memory,
          {next with objects}⟩ :=
    routed.trans reply
  simpa [callType, operands, SorobanLean.Wasm.Value.type, response] using step

/-- Execute the Controller's checked d/_ import with its actual linked frame host.
For the resolved native SAC, the successful native balance result is committed
and marshalled into the caller's invocation-local object table. -/
theorem loaded_repay_linked_sac_balance_import
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerSacImportChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (token pool : Auth.ContractId) (tokenWire vectorWire wire : BitVec 64)
    (value : BitVec 128) (objects : GuestObjects.Table) (scratch : BitVec 32) (rest : List Instr)
    (operands : state.frame.stack =
      [.i64 vectorWire, .i64 BalanceRequest.balanceSymbol, .i64 tokenWire, .i32 scratch])
    (decoded : GuestCall.decodeRequest state.host.objects
      [.i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire] =
        .ok (BalanceRequest.balanceRequest token pool))
    (available : sacAlreadyOnStack state.host token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) state.host = .ok .stellarAsset)
    (encoded : GuestInt256.encode state.host.objects (.int128 .signed value) = .ok (wire, objects)) :
    ∃ childObjects, ∀ next,
      StellarAsset.invoke (sacContext ctx token)
          (LinkedLedger.enterChild state.host (sacBalanceRequest token pool) childObjects)
          "balance" [.contractAddress pool] = .ok (.int128 .signed value, next) →
      VM.step controller.core
          (LinkedLedger.contractFrameHost 28 controller.core ctx
            (LinkedLedger.runChild registry ctx fuel (depth + 1))) limits
          {state with frame := {state.frame with code := .call 10 :: rest}} =
        .next {state with
          «host» := {LinkedLedger.leaveChild state.host next token with objects}
          frame := {state.frame with code := rest, stack := [.i64 wire, .i32 scratch]}} := by
  obtain ⟨childObjects, dispatch⟩ :=
    linked_sac_balance_step registry ctx fuel depth state.host token pool available resolved
  refine ⟨childObjects, ?_⟩
  intro next outcome
  have returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (sacBalanceRequest token pool) state.host =
        (.ok (.int128 .signed value), LinkedLedger.leaveChild state.host next token) := by
    rw [dispatch, outcome]
  exact loaded_repay_successful_balance_import controller checked memoryExported registry ctx fuel
    depth limits state token pool tokenWire vectorWire wire value objects scratch rest
    operands decoded _ returned encoded

/-- Given readable persistent balance data and successful code/entry TTL
operations, linked SAC balance succeeds for the generated guest object table.
The explicit admission premises are independent of invocation-local handles. -/
theorem linked_repay_existing_balance_succeeds
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (parent : GuestLedger.State) (token pool : Auth.ContractId)
    (balance : SacContractBalance.BalanceValue)
    (available : sacAlreadyOnStack parent token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) parent = .ok .stellarAsset)
    (readable : SacContractBalance.read (sacContext ctx token).storage parent.store pool = .ok (some balance))
    (contractLive : ∃ ttl,
      ContractTtl.extendBoth (sacContext ctx token).ttlContext
        (GuestExecutableStorage.effectiveReferences parent.store parent.contractTtl)
        (sacContext ctx token).time token (6 * 17280) (7 * 17280) = .ok ttl)
    (entryLive : ∃ store,
      SacContractBalance.extend (sacContext ctx token).storage (sacContext ctx token).time parent.store pool =
        .ok store) :
    ∀ objects : GuestObjects.Table, ∃ next,
      LinkedLedger.runChild registry ctx fuel (depth + 1) (sacBalanceRequest token pool)
        {parent with objects} = (.ok (StellarAsset.intValue balance.amount), next) := by
  intro objects
  let request := sacBalanceRequest token pool
  let source := {parent with objects}
  let sac := sacContext ctx token
  obtain ⟨childObjects, dispatch⟩ :=
    linked_sac_balance_step registry ctx fuel depth source token pool available resolved
  let child := LinkedLedger.enterChild source request childObjects
  obtain ⟨lifecycle, admitted⟩ := contractLive
  obtain ⟨store, extended⟩ := entryLive
  let live := {child with contractTtl := lifecycle}
  let after := {live with store}
  have ttl : StellarAsset.extend sac child = .ok live := by
    change ContractTtl.extendBoth sac.ttlContext
      (GuestExecutableStorage.effectiveReferences child.store child.contractTtl) sac.time sac.contractId
      (6 * 17280) (7 * 17280) = .ok lifecycle at admitted
    unfold StellarAsset.extend
    dsimp only
    rw [admitted]
    rfl
  have existsRaw : ∃ raw, SacContractBalance.readRaw sac.storage parent.store pool = .ok (some raw) ∧
      SacContractBalance.decode raw = .ok balance := by
    change SacContractBalance.read sac.storage parent.store pool = _ at readable
    unfold SacContractBalance.read at readable
    cases result : SacContractBalance.readRaw sac.storage parent.store pool with
    | error trap => simp [result, Bind.bind, Except.bind] at readable
    | ok data =>
      cases data with
      | none => simp [result, Bind.bind, Except.bind, Option.mapM, Pure.pure, Except.pure] at readable
      | some raw =>
        refine ⟨raw, rfl, ?_⟩
        cases decoded : SacContractBalance.decode raw with
        | error trap =>
          simp [result, decoded, Bind.bind, Except.bind, Option.mapM, Functor.map, Except.map] at readable
        | ok value =>
          simp [result, decoded, Bind.bind, Except.bind, Option.mapM, Functor.map, Except.map] at readable
          rw [readable]
  obtain ⟨raw, exactRead, decoded⟩ := existsRaw
  have data := SacContractBalance.balance_present sac.storage sac.time parent.store store pool raw
    balance exactRead decoded extended
  have nativeRead : StellarAsset.balance sac live (.contract pool) = .ok (balance.amount, after) := by
    change (SacContractBalance.balance sac.storage sac.time parent.store pool).map _ = _
    rw [data]
    rfl
  have invokes := StellarAsset.invoke_balance sac child live after (.contract pool) balance.amount ttl nativeRead
  change StellarAsset.invoke sac child "balance" [.contractAddress pool] = _ at invokes
  refine ⟨LinkedLedger.leaveChild source after token, ?_⟩
  dsimp only at dispatch
  rw [dispatch]
  change (match StellarAsset.invoke sac child "balance" [.contractAddress pool] with
    | .ok (value, next) => (Except.ok value, LinkedLedger.leaveChild source next token)
    | .error trap => (Except.error trap, LinkedLedger.rollbackChild source child)) = _
  rw [invokes]

end LendingRepay.SacCalls

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_linked_sac_balance_import

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_successful_balance_import

#audit_soroban_theorem LendingRepay.SacCalls.linked_repay_existing_balance_succeeds
