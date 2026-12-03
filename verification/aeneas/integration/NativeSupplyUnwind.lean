import NativeControllerSupply
import NativeSupplyBudget
import NativeSupplyFrameMemory
import NativeFuelSettlement.Bridge
import NativeWasmiFuel.Bridge

namespace LendingVerification.NativeSupplyUnwind

open Aeneas.Std SorobanLean.Host
open NativeSupplyBudget
open NativeBudget.Bridge (costType meter)
open NativeBudget.Code.budget (BudgetImpl)
open NativeSupplyFrameMemory (VmAllocations reachedVmBalances)
open NativeFuelSettlement.Code.vm.fuel_refillable (FuelRefillable)
open PoolSupplyHost (refundMemory refundMeter SupplyError)

inductive BufferedEvent where
  | contract (payload : GuestEvents.ContractEvent) (failed : Bool)
  | diagnostic

/-- Rollback keeps native event payloads for finalization and marks the
rolled-back suffix as failed. Committed events are filtered separately. -/
def rolledBackEvents (prior reached : List GuestEvents.ContractEvent) : List BufferedEvent :=
  prior.map (fun event => .contract event false) ++
    (reached.drop prior.length).map (fun event => .contract event true)

def committedEvents (events : List BufferedEvent) : List GuestEvents.ContractEvent :=
  events.filterMap fun
    | .contract payload false => some payload
    | _ => none

/-- The normal lanes of Host event externalization after CPU exhaustion.
The first contract event visits its topics vector before reading any topic,
data, contract ID or failure status. Diagnostic work uses the shadow budget. -/
def externalizeAfterCpuExhaustion (cost : Budget.Schedule) (reached : Budget.Meter) :
    List BufferedEvent → Except Budget.MeterError Unit × Budget.State
  | [] => (.ok (), reached.normal)
  | .diagnostic :: rest => externalizeAfterCpuExhaustion cost reached rest
  | .contract _ _ :: _ =>
    let visit := Budget.bulkCharge cost reached (costType .VisitObject) 1 none
    (visit.1, visit.2.normal)

theorem externalize_reaches_topics
    (present : BufferedEvent.contract event failed ∈ events) :
    externalizeAfterCpuExhaustion cost reached events =
      let visit := Budget.bulkCharge cost reached (costType .VisitObject) 1 none
      (visit.1, visit.2.normal) := by
  induction events with
  | nil => simp at present
  | cons first later ih =>
    cases first with
    | contract _ _ => rfl
    | diagnostic => exact ih (by simpa using present)

theorem rolled_back_mint_is_finalized_but_uncommitted (prior : List GuestEvents.ContractEvent)
    (mint : GuestEvents.ContractEvent) :
    let buffered := rolledBackEvents prior (prior ++ [mint])
    committedEvents buffered = prior ∧ BufferedEvent.contract mint true ∈ buffered := by
  simp [rolledBackEvents, committedEvents, List.filterMap_map]

private abbrev SettlementHost := NativeFuelSettlement.Code.budget.Budget
private abbrev SettlementError := NativeFuelSettlement.Code.host.error.HostError

private def settlementError (error : NativeBudget.Code.host.error.HostError) : SettlementError :=
  ⟨error.error.1.val.toNat * 2^32 + error.error.2.val.toNat⟩

private def settlementResult (result : core.result.Result α NativeBudget.Code.host.error.HostError) :
    core.result.Result α SettlementError :=
  match result with
  | .Ok value => .Ok value
  | .Err error => .Err (settlementError error)

private def settlementHost (cell : core.cell.RefCell BudgetImpl) : SettlementHost := {
  charge := fun kind count input =>
    if kind = 0#i32 then
      Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell .WasmInsnExec count input)
        fun result => .ok (settlementResult result)
    else .fail .undef
  available := Aeneas.Std.bind (NativeBudget.Code.budget.Budget.get_wasmi_fuel_remaining cell)
    fun result => .ok (settlementResult result)
}

/-- Refill on return from a Host import can succeed without supplying fuel.
Once normal CPU is exhausted, a clean VM receives precisely zero. -/
theorem exhausted_import_refill_is_empty (cost : Budget.Schedule) (reached : Budget.Meter)
    (exhausted : reached.normal.cpu.limit < reached.normal.cpu.consumed) :
    Budget.refillWasmiFuel cost reached {} = .ok {} := by
  have remaining : Budget.availableWasmiFuel cost reached = 0 := by
    apply UInt64.toNat_inj.mp
    have overBudget := UInt64.lt_iff_toNat_lt.mp exhausted
    simp [Budget.availableWasmiFuel_spec, Nat.sub_eq_zero_of_le overBudget.le]
  simp [Budget.refillWasmiFuel, remaining]

/-- On the reached import-error return, a clean store stays clean while
the Host error becomes a VM trap. The host trace and error hooks have
already run, so the refill uses their reached meter. -/
theorem import_error_refills_zero (cost : Budget.Schedule)
    (hooks : ImportDispatch.Hooks (ImportDispatch.MeteredState σ) Args Return E)
    (args : Array (BitVec 64)) (initial entered serviced traced augmented ready : ImportDispatch.MeteredState σ)
    (decoded : Args) (error original : E) (trap : SorobanLean.Wasm.Trap)
    (opened : (ImportDispatch.enter (ImportDispatch.withBudget cost hooks) args).run initial =
      (.ok decoded, entered))
    (invoked : hooks.invoke decoded entered = (.error original, serviced))
    (trace : (hooks.traceReturn (.error original)).run serviced = (.ok (), traced))
    (augment : hooks.augment (.error original) traced = (.error error, augmented))
    (escalated : hooks.escalate error augmented = (trap, ready))
    (clean : ready.fuel = {})
    (exhausted : ready.meter.normal.cpu.limit < ready.meter.normal.cpu.consumed) :
    (ImportDispatch.run (ImportDispatch.withBudget cost hooks) args).run initial =
      (.error trap, ready) := by
  have refill : ((ImportDispatch.withBudget cost hooks).refillFuel.run ready) = (.ok (), ready) := by
    change (match Budget.refillWasmiFuel cost ready.meter ready.fuel with
      | .error () => ((Except.error (.hostError 1 7) : Except SorobanLean.Wasm.Trap Unit), ready)
      | .ok fuel => (Except.ok (), {ready with fuel})) = _
    rw [clean, exhausted_import_refill_is_empty cost ready.meter exhausted, ← clean]
  have finished := ImportDispatch.finish_host_error (ImportDispatch.withBudget cost hooks)
    error augmented ready ready trap (.ok ()) escalated refill
  have runBind {α β} (action : ImportDispatch.Action (ImportDispatch.MeteredState σ) α)
      (next : α → ImportDispatch.Action (ImportDispatch.MeteredState σ) β)
      (state : ImportDispatch.MeteredState σ) :
      (action >>= next).run state =
        match action.run state with
        | (.ok value, updated) => (next value).run updated
        | (.error error, updated) => (.error error, updated) := by
    rcases eq : action.run state with ⟨result, reached⟩
    change action state = (result, reached) at eq
    change (match action state with | (result, updated) => ExceptT.bindCont next result updated) = _
    rw [eq]
    cases result <;> rfl
  have runLift {α} (action : StateM (ImportDispatch.MeteredState σ) α)
      (state : ImportDispatch.MeteredState σ) :
      (ExceptT.lift action : ImportDispatch.Action (ImportDispatch.MeteredState σ) α).run state =
        let (value, updated) := action state
        (.ok value, updated) := rfl
  have invoked' : (ImportDispatch.withBudget cost hooks).invoke decoded entered =
      (.error original, serviced) := invoked
  have trace' : ((ImportDispatch.withBudget cost hooks).traceReturn (.error original)).run serviced =
      (.ok (), traced) := trace
  have augment' : (ImportDispatch.withBudget cost hooks).augment (.error original) traced =
      (.error error, augmented) := augment
  simpa only [ImportDispatch.run, runBind, opened, runLift, invoked', trace', augment', Except.bind]
    using finished

private theorem native_available_fuel_zero
    (cell : core.cell.RefCell BudgetImpl) (free : cell.borrowCount = 0)
    (exhausted : (meter cell.contents).normal.cpu.limit < (meter cell.contents).normal.cpu.consumed) :
    NativeBudget.Code.budget.Budget.get_wasmi_fuel_remaining cell = .ok (.Ok 0#u64) := by
  have overBudget := UInt64.lt_iff_toNat_lt.mp exhausted
  change cell.contents.cpu_insns.limit.val < cell.contents.cpu_insns.net_count.val at overBudget
  rw [NativeBudget.Bridge.outer_fuel_result_projection, ite_eq_left free,
    NativeBudget.Bridge.get_wasmi_fuel_remaining_spec, Nat.sub_eq_zero_of_le overBudget.le]
  have zero : (0 : UInt64) / max
      (NativeBudget.Bridge.toWord (NativeBudget.Bridge.wasmInsnCost cell.contents.cpu_insns).const_term) 1 = 0 :=
    UInt64.zero_div
  exact congrArg (fun (word : UInt64) =>
    Result.ok (core.result.Result.Ok (E := NativeBudget.Code.host.error.HostError)
      (⟨word.toBitVec⟩ : U64))) zero

/-- The extracted Host refill passes zero to the clean caller's native
fuel addition. The setter result is carried through directly. -/
theorem native_refill_after_cpu_exhaustion
    (ops : FuelRefillable σ) (store : σ) (cell : core.cell.RefCell BudgetImpl)
    (clean : ops.is_clean store = .ok (.Ok true)) (free : cell.borrowCount = 0)
    (exhausted : (meter cell.contents).normal.cpu.limit < (meter cell.contents).normal.cpu.consumed) :
    FuelRefillable.add_fuel_to_vm.default ops store (settlementHost cell) =
      ops.add_fuel store 0#u64 := by
  simp [FuelRefillable.add_fuel_to_vm.default, clean, bind_ok,
    core.result.Result.Insts.CoreOpsTry.branch,
    NativeFuelSettlement.Code.host.Host.Insts.Soroban_env_hostBudgetAsBudget.as_budget,
    NativeFuelSettlement.Code.budget.Budget.get_wasmi_fuel_remaining, settlementHost,
    native_available_fuel_zero cell free exhausted, settlementResult]

open NativeWasmiFuel.Code.func.caller (Caller)
open NativeWasmiFuel.Bridge (budgetCounters meteringEnabled withFuel withCallerStore)

private def emptyCallerFuel {T : Type} (caller : Caller T) : Caller T :=
  withCallerStore caller (withFuel caller.ctx.store { remaining := 0#u64, total := 0#u64 })

/-- In the pinned Wasmi caller, adding zero to a clean counter produces
another clean counter. Both native getters then return zero. -/
theorem native_wasmi_add_zero_keeps_clean {T : Type} (caller : Caller T)
    (enabled : meteringEnabled caller.ctx.store)
    (clean : budgetCounters caller.ctx.store.inner.fuel = {}) :
    ∃ updated restore, Caller.add_fuel caller 0#u64 = .ok (.Ok (), updated, restore) ∧
      Caller.fuel_consumed updated = .ok (some 0#u64) ∧
      Caller.fuel_total updated = .ok (some 0#u64) := by
  let updated := emptyCallerFuel caller
  refine ⟨updated, fun next => withCallerStore caller next.ctx.store, ?_, ?_, ?_⟩
  · rw [NativeWasmiFuel.Bridge.caller_add_fuel_matches, NativeWasmiFuel.Bridge.store_add_fuel_matches,
      ite_eq_left enabled, NativeWasmiFuel.Bridge.add_fuel_clean_counter _ _ clean, bind_ok, bind_ok]
    rfl
  · rw [NativeWasmiFuel.Bridge.caller_fuel_consumed_matches,
      NativeWasmiFuel.Bridge.store_fuel_consumed_matches]
    have active : meteringEnabled updated.ctx.store = true := enabled
    rw [ite_eq_left active]
    change Result.ok (some (NativeWasmiFuel.Bridge.fromWord (0 - 0))) = _
    rw [UInt64.sub_self]
    rfl
  · rw [NativeWasmiFuel.Bridge.caller_fuel_total_matches, NativeWasmiFuel.Bridge.store_fuel_total_matches]
    have active : meteringEnabled updated.ctx.store = true := enabled
    rw [ite_eq_left active]
    rfl

/-- A successful import-entry reset prepares exactly the same Wasmi caller
state as adding no fuel to a clean caller on error return. -/
theorem native_wasmi_reset_then_zero_refill {T : Type} (caller : Caller T)
    (enabled : meteringEnabled caller.ctx.store) :
    ∃ reset refillRestore addRestore,
      Caller.reset_fuel caller = .ok (.Ok (), reset, refillRestore) ∧
      Caller.add_fuel reset 0#u64 = .ok (.Ok (), reset, addRestore) ∧
      Caller.fuel_consumed reset = .ok (some 0#u64) ∧
      Caller.fuel_total reset = .ok (some 0#u64) := by
  let reset := emptyCallerFuel caller
  have resetEnabled : meteringEnabled reset.ctx.store := enabled
  have resetClean : budgetCounters reset.ctx.store.inner.fuel = {} := by
    change ({ consumed := 0 - 0, total := 0 } : Budget.VmFuel) = {}
    rw [UInt64.sub_self]
  obtain ⟨after, addRestore, added, used, total⟩ :=
    native_wasmi_add_zero_keeps_clean reset resetEnabled resetClean
  have computed := NativeWasmiFuel.Bridge.caller_add_fuel_matches reset 0#u64
  rw [NativeWasmiFuel.Bridge.store_add_fuel_matches, ite_eq_left resetEnabled,
    NativeWasmiFuel.Bridge.add_fuel_clean_counter _ _ resetClean, bind_ok, bind_ok] at computed
  have same := congrArg (fun receipt => receipt.2.1) (Result.ok_injective (added.symm.trans computed))
  change after = reset at same
  subst after
  refine ⟨reset, fun next => withCallerStore caller next.ctx.store, addRestore, ?_, added, used, total⟩
  rw [NativeWasmiFuel.Bridge.caller_reset_fuel_matches,
    NativeWasmiFuel.Bridge.store_reset_fuel_matches, ite_eq_left enabled, bind_ok]
  rfl

/-- In the translated Protocol 28 fuel settlement, an exhausted normal CPU
meter produces Budget/ExceededLimit and skips the VM fuel reset. The read
premise supplies the reached store's consumed fuel. -/
theorem native_settlement_after_cpu_exhaustion
    (ops : FuelRefillable σ) (store : σ) (cell : core.cell.RefCell BudgetImpl)
    (count : U64) (read : ops.fuel_consumed store = .ok (.Ok count))
    (free : cell.borrowCount = 0)
    (normal : (meter cell.contents).inShadowMode = false)
    (shape : ((meter cell.contents).tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (exhausted : (meter cell.contents).normal.cpu.limit < (meter cell.contents).normal.cpu.consumed) :
    FuelRefillable.return_fuel_to_host.default ops store (settlementHost cell) =
      .ok (.Err ⟨7 * 2^32 + 5⟩, store) := by
  have charge := (native_charge_after_cpu_exhaustion cell .WasmInsnExec count none free normal
    (by simpa using shape) exhausted).1
  apply NativeFuelSettlement.Bridge.charge_error_keeps_store ops store _ count _ read
  simp [settlementHost, settlementResult, charge, bind_ok]
  rfl

/-- Each reached frame settles its consumed fuel before releasing its
transient linear memory. Frames are ordered from innermost to outermost. -/
def unwindFrame (cost : Budget.Schedule) (reached : Budget.Meter)
    (frame : Budget.VmFuel × UInt64) : Budget.Meter :=
  let (_, charged, _) := Budget.settleWasmiFuel cost reached frame.1
  refundMeter charged frame.2

theorem exhausted_frame_unwind (cost : Budget.Schedule) (reached : Budget.Meter)
    (fuel : Budget.VmFuel) (memory : UInt64)
    (normal : reached.inShadowMode = false)
    (shape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (exhausted : reached.normal.cpu.limit < reached.normal.cpu.consumed) :
    let next := unwindFrame cost reached (fuel, memory)
    let cpuCost := Budget.evaluate (cost.cpu Budget.CostType.wasmInsnExec) fuel.consumed none
    Budget.settleWasmiFuel cost reached fuel = (.error .exceededLimit,
      (Budget.bulkCharge cost reached Budget.CostType.wasmInsnExec fuel.consumed none).2, fuel) ∧
    next.normal.cpu = reached.normal.cpu.charge cpuCost ∧
    next.normal.memory = refundMemory reached.normal.memory memory ∧
    next.inShadowMode = false ∧
    (∀ kind, (next.tracker kind).inputs.isSome = (reached.tracker kind).inputs.isSome) ∧
    next.normal.cpu.limit < next.normal.cpu.consumed := by
  dsimp only
  let charge := Budget.bulkCharge cost reached Budget.CostType.wasmInsnExec fuel.consumed none
  obtain ⟨failed, dimensions, stillNormal, stillExhausted⟩ :=
    modeled_charge_after_cpu_exhaustion cost reached Budget.CostType.wasmInsnExec
      fuel.consumed none normal shape exhausted
  change charge.1 = .error .exceededLimit at failed
  have settled := Budget.settleWasmiFuel_failure cost reached fuel .exceededLimit charge.2
    ((Prod.mk.eta (p := charge)).symm.trans (congrArg (fun result => (result, charge.2)) failed))
  refine ⟨settled, ?_⟩
  simp only [unwindFrame, settled, refundMeter]
  have mem := congrArg Budget.State.memory dimensions
  refine ⟨congrArg Budget.State.cpu dimensions,
    congrArg (fun value => refundMemory value memory) mem,
    stillNormal, ?_, stillExhausted⟩
  intro kind
  exact Budget.bulkCharge_preserves_input_kind cost reached Budget.CostType.wasmInsnExec
    fuel.consumed none kind

/-- No frame refund restores CPU capacity. All reached frames bill their
actual consumed fuel and their refunds affect net memory in pop order. -/
theorem exhausted_unwind_dimensions (cost : Budget.Schedule) (reached : Budget.Meter)
    (frames : List (Budget.VmFuel × UInt64))
    (normal : reached.inShadowMode = false)
    (shape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (exhausted : reached.normal.cpu.limit < reached.normal.cpu.consumed) :
    let next := frames.foldl (unwindFrame cost) reached
    next.normal.cpu = frames.foldl (fun cpu frame =>
      cpu.charge (Budget.evaluate (cost.cpu Budget.CostType.wasmInsnExec) frame.1.consumed none))
      reached.normal.cpu ∧
    next.normal.memory = frames.foldl (fun memory frame => refundMemory memory frame.2)
      reached.normal.memory ∧
    next.inShadowMode = false ∧
    (∀ kind, (next.tracker kind).inputs.isSome = (reached.tracker kind).inputs.isSome) ∧
    next.normal.cpu.limit < next.normal.cpu.consumed := by
  induction frames generalizing reached with
  | nil => exact ⟨rfl, rfl, normal, fun _ => rfl, exhausted⟩
  | cons frame frames ih =>
    obtain ⟨fuel, memory⟩ := frame
    obtain ⟨_, cpu, mem, stillNormal, inputKinds, stillExhausted⟩ :=
      exhausted_frame_unwind cost reached fuel memory normal shape exhausted
    obtain ⟨nextCpu, nextMem, nextNormal, nextKinds, nextExhausted⟩ :=
      ih (unwindFrame cost reached (fuel, memory)) stillNormal
        ((inputKinds _).trans shape) stillExhausted
    simp only [List.foldl_cons]
    exact ⟨by simpa only [cpu] using nextCpu, by simpa only [mem] using nextMem,
      nextNormal, fun kind => (nextKinds kind).trans (inputKinds kind), nextExhausted⟩

/-- A suspended VM has a clean store after import-entry settlement. The
return refill uses the current budget. The import then traps before
executing any further VM instructions, so its exit sees that same fuel. -/
def suspendedImportFuel (cost : Budget.Schedule) (reached : Budget.Meter) : Budget.VmFuel :=
  ⟨0, Budget.availableWasmiFuel cost reached⟩

def unwindSuspendedImport (cost : Budget.Schedule) (reached : Budget.Meter)
    (memory : UInt64) : Budget.Meter :=
  unwindFrame cost reached (suspendedImportFuel cost reached, memory)

theorem exhausted_import_unwind_uses_zero_fuel (cost : Budget.Schedule) (reached : Budget.Meter)
    (balances : List UInt64) (normal : reached.inShadowMode = false)
    (shape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (exhausted : reached.normal.cpu.limit < reached.normal.cpu.consumed) :
    balances.foldl (unwindSuspendedImport cost) reached =
      (balances.map fun memory => (({} : Budget.VmFuel), memory)).foldl (unwindFrame cost) reached := by
  induction balances generalizing reached with
  | nil => rfl
  | cons memory rest ih =>
    have refill := exhausted_import_refill_is_empty cost reached exhausted
    change Except.ok (⟨0, Budget.availableWasmiFuel cost reached⟩ : Budget.VmFuel) = .ok {} at refill
    have empty := Except.ok.inj refill
    have same : unwindSuspendedImport cost reached memory = unwindFrame cost reached ({}, memory) := by
      rw [unwindSuspendedImport, suspendedImportFuel, empty]
    obtain ⟨_, _, _, stillNormal, kinds, stillExhausted⟩ :=
      exhausted_frame_unwind cost reached {} memory normal shape exhausted
    simp only [List.map_cons, List.foldl_cons, same]
    exact ih _ stillNormal ((kinds _).trans shape) stillExhausted

private theorem zero_charge_consumed (dim : Budget.Dimension) :
    (dim.charge 0).consumed = dim.consumed := by
  apply UInt64.toNat_inj.mp
  have bound := dim.consumed.toNat_lt
  change (Budget.satAdd dim.consumed 0).toNat = _
  rw [Budget.satAdd_spec, UInt64.toNat_zero, Nat.add_zero]
  exact Nat.min_eq_left (by unfold Budget.maxU64; omega)

private theorem zero_fuel_cost (cost : Budget.CostModel) : Budget.evaluate cost 0 none = 0 := by
  apply UInt64.toNat_inj.mp
  simp [Budget.evaluate_constant]

/-- When CPU fits, even a zero-iteration exit charge checks the current
memory limit. Freeing the frame happens after that check. -/
theorem suspended_import_settlement_checks_memory (cost : Budget.Schedule) (reached : Budget.Meter)
    (refund : UInt64) (normal : reached.inShadowMode = false)
    (shape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (cpuFits : reached.normal.cpu.consumed ≤ reached.normal.cpu.limit) :
    let settled := Budget.settleWasmiFuel cost reached (suspendedImportFuel cost reached)
    let next := unwindSuspendedImport cost reached refund
    settled.1 = (if reached.normal.memory.limit < reached.normal.memory.consumed
      then .error .exceededLimit else .ok ()) ∧
    next.normal = ⟨reached.normal.cpu.charge 0, refundMemory (reached.normal.memory.charge 0) refund⟩ ∧
    next.inShadowMode = false ∧
    (next.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false := by
  let charged := Budget.bulkCharge cost reached Budget.CostType.wasmInsnExec 0 none
  let settled := Budget.settleWasmiFuel cost reached (suspendedImportFuel cost reached)
  let outcome : Except Budget.MeterError Unit × Budget.Meter × Budget.VmFuel :=
    match charged.1 with
    | .error error => (.error error, charged.2, suspendedImportFuel cost reached)
    | .ok () => (.ok (), charged.2, {})
  have projected : settled.1 = charged.1 ∧ settled.2.1 = charged.2 := by
    change outcome.1 = charged.1 ∧ outcome.2.1 = charged.2
    unfold outcome
    cases charged.1 with
    | error err => exact ⟨rfl, rfl⟩
    | ok value => cases value; exact ⟨rfl, rfl⟩
  obtain ⟨verdict, dimensions⟩ := Budget.bulkCharge_normal_projection
    cost reached Budget.CostType.wasmInsnExec 0 none normal shape
  have withinCpu : ¬ reached.normal.cpu.limit < (reached.normal.cpu.charge 0).consumed := by
    rw [zero_charge_consumed]
    exact UInt64.not_lt.mpr cpuFits
  rw [zero_fuel_cost, zero_fuel_cost, Budget.charge_cpu_within_limit _ _ _ withinCpu] at verdict dimensions
  change settled.1 = _ ∧ (refundMeter settled.2.1 refund).normal = _ ∧
    (refundMeter settled.2.1 refund).inShadowMode = false ∧
    ((refundMeter settled.2.1 refund).tracker Budget.CostType.wasmInsnExec).inputs.isSome = false
  rw [projected.1, projected.2]
  refine ⟨?_, ?_, normal_charge_stays_normal cost reached _ 0 none normal, ?_⟩
  · rw [verdict, zero_charge_consumed]
    split <;> rfl
  · change charged.2.normal = _ at dimensions
    simp only [refundMeter, dimensions]
  · exact (Budget.bulkCharge_preserves_input_kind cost reached _ 0 none _).trans shape

theorem frame_refund_restores_memory_for_caller_settlement (cost : Budget.Schedule)
    (reached : Budget.Meter) (childRefund : UInt64)
    (normal : reached.inShadowMode = false)
    (shape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (cpuFits : reached.normal.cpu.consumed ≤ reached.normal.cpu.limit)
    (memoryExhausted : reached.normal.memory.limit < reached.normal.memory.consumed)
    (refundFits : (refundMemory reached.normal.memory childRefund).consumed ≤ reached.normal.memory.limit) :
    let caller := unwindSuspendedImport cost reached childRefund
    (Budget.settleWasmiFuel cost reached (suspendedImportFuel cost reached)).1 = .error .exceededLimit ∧
    (Budget.settleWasmiFuel cost caller (suspendedImportFuel cost caller)).1 = .ok () := by
  dsimp only
  obtain ⟨childResult, dimensions, callerNormal, callerShape⟩ :=
    suspended_import_settlement_checks_memory cost reached childRefund normal shape cpuFits
  have callerCpu : (unwindSuspendedImport cost reached childRefund).normal.cpu.consumed ≤
      (unwindSuspendedImport cost reached childRefund).normal.cpu.limit := by
    rw [dimensions, zero_charge_consumed]
    exact cpuFits
  have callerMemory : (unwindSuspendedImport cost reached childRefund).normal.memory.consumed ≤
      (unwindSuspendedImport cost reached childRefund).normal.memory.limit := by
    rw [dimensions]
    change (refundMemory (reached.normal.memory.charge 0) childRefund).consumed ≤ reached.normal.memory.limit
    simpa only [refundMemory, zero_charge_consumed] using refundFits
  have callerResult := (suspended_import_settlement_checks_memory cost
    (unwindSuspendedImport cost reached childRefund) 0 callerNormal callerShape callerCpu).1
  refine ⟨?_, ?_⟩
  · rw [childResult, ite_eq_left memoryExhausted]
  · rw [callerResult, ite_eq_right (UInt64.not_lt.mpr callerMemory)]

private theorem zero_charge_before_charge (cpu : Budget.Dimension) (amount : UInt64) :
    (cpu.charge 0).charge amount = cpu.charge amount := by
  have consumedZero : Budget.satAdd cpu.consumed 0 = cpu.consumed :=
    zero_charge_consumed cpu
  have monotone : cpu.consumed ≤ Budget.satAdd cpu.consumed amount := by
    rw [UInt64.le_iff_toNat_le, Budget.satAdd_spec]
    exact Nat.le_min.mpr ⟨by omega, by unfold Budget.maxU64; have := cpu.consumed.toNat_lt; omega⟩
  have peak : max (max cpu.peak cpu.consumed) (Budget.satAdd cpu.consumed amount) =
      max cpu.peak (Budget.satAdd cpu.consumed amount) := by
    by_cases prior : cpu.peak ≤ cpu.consumed
    · have later := UInt64.le_trans prior monotone
      simp [UInt64.max_def, prior, monotone, later]
    · simp [UInt64.max_def, prior]
  simp only [Budget.Dimension.charge, consumedZero, peak]

/-- A suspended import on an exhausted normal CPU budget refills zero
fuel and fails the exit settlement before releasing the frame memory. -/
theorem exhausted_suspended_import_settles_before_refund
    (cost : Budget.Schedule) (reached : Budget.Meter) (memory : UInt64)
    (normal : reached.inShadowMode = false)
    (shape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (exhausted : reached.normal.cpu.limit < reached.normal.cpu.consumed) :
    let next := unwindSuspendedImport cost reached memory
    Budget.refillWasmiFuel cost reached {} = .ok {} ∧
    (Budget.settleWasmiFuel cost reached (suspendedImportFuel cost reached)).1 = .error .exceededLimit ∧
    next.normal.cpu = reached.normal.cpu.charge 0 ∧
    next.normal.memory = refundMemory reached.normal.memory memory ∧
    next.inShadowMode = false ∧
    (next.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false ∧
    next.normal.cpu.limit < next.normal.cpu.consumed := by
  dsimp only
  have filled := exhausted_import_refill_is_empty cost reached exhausted
  have refill : Except.ok (suspendedImportFuel cost reached) = .ok {} := filled
  have empty := Except.ok.inj refill
  rw [unwindSuspendedImport, empty]
  obtain ⟨settled, cpu, memory, normal, kind, exhausted⟩ :=
    exhausted_frame_unwind cost reached {} memory normal shape exhausted
  rw [zero_fuel_cost] at cpu
  exact ⟨filled, congrArg Prod.fst settled, cpu, memory, normal, (kind _).trans shape, exhausted⟩

open NativeControllerSupply NativeStorageProtocol28.NativeStorageHas in
/-- After an NFT owner TTL CPU cut the child is suspended in the TTL
import and the Controller is suspended in its try-call import. Derive
both refund amounts from their successful linear-memory allocations. -/
theorem sdk_supply_nft_cpu_cut_unwinds_child_then_caller
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    (rootMemory : UInt64) (controllerVm nftVm : VmAllocations)
    (rolledBack : transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true) =
        (.error (.boundary (.hostError 7 5)), before, reached))
    (normal : reached.inShadowMode = false)
    (shape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (exhausted : reached.normal.cpu.limit < reached.normal.cpu.consumed) :
    let cost := pool.costs
    let balances := reachedVmBalances cost rootMemory [controllerVm, nftVm]
    let nftRefund := balances.headD 0
    let controllerRefund := (balances.drop 1).headD 0
    let afterNft := unwindSuspendedImport cost reached nftRefund
    let finished := unwindSuspendedImport cost afterNft controllerRefund
    let invocation := transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true)
    (invocation.1, invocation.2.1, finished) = (.error (.boundary (.hostError 7 5)), before, finished) ∧
    balances = [nftRefund, controllerRefund] ∧
    Budget.refillWasmiFuel cost reached {} = .ok {} ∧
    Budget.refillWasmiFuel cost afterNft {} = .ok {} ∧
    (Budget.settleWasmiFuel cost reached (suspendedImportFuel cost reached)).1 = .error .exceededLimit ∧
    (Budget.settleWasmiFuel cost afterNft (suspendedImportFuel cost afterNft)).1 = .error .exceededLimit ∧
    finished.normal.memory = refundMemory (refundMemory reached.normal.memory nftRefund) controllerRefund ∧
    finished.normal.cpu = reached.normal.cpu.charge 0 ∧
    finished.normal.cpu.limit < finished.normal.cpu.consumed := by
  dsimp only
  let cost := pool.costs
  let balances := reachedVmBalances cost rootMemory [controllerVm, nftVm]
  let nftRefund := balances.headD 0
  let controllerRefund := (balances.drop 1).headD 0
  let afterNft := unwindSuspendedImport cost reached nftRefund
  have listed : balances = [nftRefund, controllerRefund] := by
    have length : balances.length = 2 := NativeSupplyFrameMemory.reached_vm_balances_length cost rootMemory [controllerVm, nftVm]
    unfold nftRefund controllerRefund
    match balances with
    | [child, caller] => rfl
    | [] | [_] | _ :: _ :: _ :: _ => simp at length
  obtain ⟨nftRefill, nftSettle, nftCpu, nftMemory, nftNormal, nftShape, nftExhausted⟩ :=
    exhausted_suspended_import_settles_before_refund cost reached nftRefund normal shape exhausted
  obtain ⟨controllerRefill, controllerSettle, controllerCpu, controllerMemory, _, _, stillExhausted⟩ :=
    exhausted_suspended_import_settles_before_refund cost afterNft controllerRefund
      nftNormal nftShape nftExhausted
  refine ⟨by rw [rolledBack], listed, nftRefill, controllerRefill, nftSettle, controllerSettle, ?_, ?_,
    stillExhausted⟩
  · rw [controllerMemory, nftMemory]
  · rw [controllerCpu, nftCpu, zero_charge_before_charge]

private theorem zero_fuel_unwind_cpu (cost : Budget.Schedule) (cpu : Budget.Dimension)
    (balances : List UInt64) (finish : UInt64) :
    ((balances.map fun memory => (({} : Budget.VmFuel), memory)).foldl
      (fun cpu frame =>
        cpu.charge (Budget.evaluate (cost.cpu Budget.CostType.wasmInsnExec) frame.1.consumed none))
      cpu).charge finish = cpu.charge finish := by
  have zeroCost : Budget.evaluate (cost.cpu Budget.CostType.wasmInsnExec) 0 none = 0 := by
    exact zero_fuel_cost _
  induction balances generalizing cpu with
  | nil => rfl
  | cons memory rest ih =>
    simp only [List.map_cons, List.foldl_cons, zeroCost]
    rw [ih, zero_charge_before_charge]

/-- On the reached public error path, the ledger has already rolled back
when the embedder reaches event externalization. If its next charge is
VisitObject, the CPU failure is returned after charging that operation. -/
theorem public_supply_cpu_unwind_then_visit
    (cost : Budget.Schedule) (frames : List (Budget.VmFuel × UInt64))
    (failed : (NativeControllerSupply.runPublicWithIsolation controller pool env tokenAt check
      nftAt call before request).run initial =
        (.error (.boundary (PoolSupplyHost.budgetError .exceededLimit)), reached))
    (normal : reached.inShadowMode = false)
    (fuelShape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (visitShape : (reached.tracker (costType .VisitObject)).inputs.isSome = false)
    (exhausted : reached.normal.cpu.limit < reached.normal.cpu.consumed) :
    let unwound := frames.foldl (unwindFrame cost) reached
    let visit := Budget.bulkCharge cost unwound (costType .VisitObject) 1 none
    NativeControllerSupply.transactPublicWithIsolation controller pool env tokenAt check
        nftAt call before request initial =
      (.error (.boundary (PoolSupplyHost.budgetError .exceededLimit)), before, reached) ∧
    visit.1 = .error .exceededLimit ∧
    visit.2.normal.memory = frames.foldl (fun memory frame => refundMemory memory frame.2)
      reached.normal.memory ∧
    visit.2.normal.cpu =
      (frames.foldl (fun cpu frame =>
        cpu.charge (Budget.evaluate (cost.cpu Budget.CostType.wasmInsnExec) frame.1.consumed none))
        reached.normal.cpu).charge (Budget.evaluate (cost.cpu (costType .VisitObject)) 1 none) := by
  dsimp only
  obtain ⟨cpu, memory, stillNormal, kinds, stillExhausted⟩ :=
    exhausted_unwind_dimensions cost reached frames normal fuelShape exhausted
  obtain ⟨result, dimensions, _, _⟩ := modeled_charge_after_cpu_exhaustion cost
    (frames.foldl (unwindFrame cost) reached) (costType .VisitObject) 1 none stillNormal
    ((kinds _).trans visitShape) stillExhausted
  refine ⟨NativeControllerSupply.public_with_isolation_failure_rolls_back failed, result, ?_, ?_⟩
  · rw [dimensions]
    exact memory
  · rw [dimensions]
    exact congrArg (·.charge (Budget.evaluate (cost.cpu (costType .VisitObject)) 1 none)) cpu

open NativeStorageProtocol28.NativeStorageHas

/-- Identify the failing lane using the reached lookup meter and actual
XDR length. If the CPU charge fits, an exceeded-limit decode error is
from memory. -/
def DeserLimitCut (cost : Budget.Schedule) (cpuCut : Bool)
    (bytes : ByteArray) (start : Budget.Meter) : Prop :=
  let input := some (UInt64.ofNat bytes.size)
  let cpu := Budget.evaluate (cost.cpu LazyEntryMir.deserKind) KeyAllocationMir.iterations input
  start.inShadowMode = false ∧ (start.tracker LazyEntryMir.deserKind).inputs.isSome = input.isSome ∧
    (if cpuCut then start.normal.cpu.limit < (start.normal.cpu.charge cpu).consumed
     else (start.normal.cpu.charge cpu).consumed ≤ start.normal.cpu.limit)

theorem isolation_deser_cpu_cut_exhausts_meter
    (failed : NativePoolSupplyAccounting.MarketDeserFailureAt pool key
      (DeserLimitCut pool.costs true) before .exceededLimit after) :
    after.2.inShadowMode = false ∧ after.2.normal.cpu.limit < after.2.normal.cpu.consumed := by
  obtain ⟨bytes, start, rejected, normal, shape, cut⟩ :=
    NativePoolSupplyAccounting.market_deser_rejection_at failed
  rw [LazyEntry.decodeCharge] at rejected
  obtain ⟨stillNormal, cpu, lanes⟩ := normal_charge_exceeded_lanes
    pool.costs start LazyEntryMir.deserKind KeyAllocationMir.iterations
    (some (UInt64.ofNat bytes.size)) after.2 normal shape rejected
  refine ⟨stillNormal, ?_⟩
  rw [cpu]
  exact cut

/-- The memory-limited cold read gives the first exit its exact failed
meter. If the child refund covers the overage, the caller settles normally. -/
theorem isolation_deser_memory_cut_recovers_caller
    (failed : NativePoolSupplyAccounting.MarketDeserFailureAt pool key
      (DeserLimitCut pool.costs false) before .exceededLimit after)
    (childRefund : UInt64)
    (shape : (after.2.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (refundFits : (refundMemory after.2.normal.memory childRefund).consumed ≤ after.2.normal.memory.limit) :
    let caller := unwindSuspendedImport pool.costs after.2 childRefund
    (Budget.settleWasmiFuel pool.costs after.2 (suspendedImportFuel pool.costs after.2)).1 =
      .error .exceededLimit ∧
    (Budget.settleWasmiFuel pool.costs caller (suspendedImportFuel pool.costs caller)).1 = .ok () := by
  obtain ⟨bytes, start, rejected, normal, input, cut⟩ :=
    NativePoolSupplyAccounting.market_deser_rejection_at failed
  rw [LazyEntry.decodeCharge] at rejected
  obtain ⟨stillNormal, cpu, lanes⟩ := normal_charge_exceeded_lanes
    pool.costs start LazyEntryMir.deserKind KeyAllocationMir.iterations
    (some (UInt64.ofNat bytes.size)) after.2 normal input rejected
  have fits : after.2.normal.cpu.consumed ≤ after.2.normal.cpu.limit := by
    rw [cpu]
    exact cut
  rcases lanes with ⟨overCpu, _⟩ | ⟨_, _, overMemory⟩
  · have impossible : after.2.normal.cpu.limit < after.2.normal.cpu.consumed := by
      rw [cpu]
      exact overCpu
    exact False.elim ((UInt64.not_lt.mpr fits) impossible)
  · exact frame_refund_restores_memory_for_caller_settlement pool.costs after.2 childRefund
      stillNormal shape fits overMemory refundFits

/-- A new-account Supply which exhausts CPU at an isolation decode still
has the failed NFT mint in the internal event buffer. Finalization derives
its topics charge from that event, even though rollback commits no mint. -/
theorem new_account_isolation_cpu_failure_finalizes_failed_mint
    {earlier : List RuntimeVal}
    (vms : List VmAllocations)
    (new : request.accountId = 0#u64)
    (openedOk : NativeControllerSupply.startPublicAccount controller pool env nftAt before request =
      .ok (rows, accountId, account, opened))
    (selected : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, earlier ++ market :: later))
    (earlierRan : (earlier.foldlM (NativeControllerSupply.checkIsolationMarket controller pool)
      (opened, fun _ => none)).run initial = (.ok middle, reached))
    (decoded : NativeControllerSupply.isolationMarket controller pool market middle.1 = .ok key)
    (failed : NativePoolSupplyAccounting.MarketDeserFailureAt pool key (DeserLimitCut pool.costs true)
      (NativeControllerSupply.isolationEffects middle, reached) .exceededLimit after)
    (fuelShape : (after.2.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (visitShape : (after.2.tracker (costType .VisitObject)).inputs.isSome = false) :
    let cost := pool.costs
    let buffered := rolledBackEvents before.events.toList middle.1.events.toList
    let balances := reachedVmBalances cost 0 vms
    let unwound := balances.foldl (unwindSuspendedImport cost) after.2
    let finalized := externalizeAfterCpuExhaustion cost unwound buffered
    NativeControllerSupply.transactPublicWithIsolation controller pool env tokenAt check
        nftAt call before request initial =
      (.error (.boundary (PoolSupplyHost.budgetError .exceededLimit)), before, after.2) ∧
    committedEvents buffered = before.events.toList ∧
    finalized.1 = .error .exceededLimit ∧
    finalized.2.memory = balances.foldl refundMemory after.2.normal.memory ∧
    finalized.2.cpu = after.2.normal.cpu.charge (Budget.evaluate (cost.cpu (costType .VisitObject)) 1 none) := by
  dsimp only
  obtain ⟨normal, exhausted⟩ := isolation_deser_cpu_cut_exhausts_meter failed
  let cost := pool.costs
  obtain ⟨nft, token, appended⟩ := NativeControllerSupply.new_account_isolation_prefix_has_mint
    new openedOk earlierRan
  let mint := ControllerSupplyCreation.positionNftMintEvent nft request.caller token
  have ran := NativeControllerSupply.isolation_deser_failure_stops_execution
    (call := call) (tokenAt := tokenAt) (check := check) openedOk selected earlierRan decoded failed
  let balances := reachedVmBalances cost 0 vms
  obtain ⟨rollback, err, memory, cpu⟩ := public_supply_cpu_unwind_then_visit
    cost (balances.map fun memory => (({} : Budget.VmFuel), memory))
    ran normal fuelShape visitShape exhausted
  rw [appended]
  obtain ⟨committed, retained⟩ := rolled_back_mint_is_finalized_but_uncommitted before.events.toList mint
  rw [externalize_reaches_topics retained]
  rw [exhausted_import_unwind_uses_zero_fuel cost after.2 balances normal fuelShape exhausted]
  exact ⟨rollback, committed, err, by simpa only [List.foldl_map] using memory,
    cpu.trans (zero_fuel_unwind_cpu cost after.2.normal.cpu balances _)⟩

end LendingVerification.NativeSupplyUnwind
