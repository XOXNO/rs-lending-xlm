import NativeBudget.DispatchCharge
import SorobanLean.Host.ImportDispatch
import PoolSupplyHost

namespace LendingVerification.NativeSupplyBudget

open Aeneas.Std SorobanLean.Host
open NativeBudget.Bridge (costType meter schedule toWord ofMeterResult failedBorrow
  bulk_charge_meter_projection)
open NativeBudget.RefCellEffects (run run_matches_cell_transition contention_skips_charge_and_drop)
open NativeBudget.Code.budget (Budget BudgetImpl)
open NativeBudget.Code.stellar_xdr.generated.contract_cost_type (ContractCostType)
open PoolSupplyHost

open SorobanLean.Wasm (Trap)

def nativeErrorTrap (error : NativeBudget.Code.host.error.HostError) : Trap :=
  .hostError ⟨error.error.1.bv⟩ ⟨error.error.2.bv⟩

private abbrev EventCharge := SorobanLean.Host.Budget.CostType × Option UInt64

private def eventChargeOps (inputs : List EventCharge) : List SupplyHostOp :=
  inputs.map fun (kind, input) => .charge kind 1 input

/-- Protocol 28's `record_contract_event` after the SDK has constructed
topics and data, with a current contract ID and room for one Host object.
The first copy reads the 32-byte ID from the frame. The next four charges
copy its bytes into a vector and allocate its Host object.
The final three charge a one-entry event buffer using the declared pair
size 40 + 1 + 8. This excludes guest dispatch and event externalization. -/
private def contractEventAppendInputs : List EventCharge :=
  let eventEntryBytes : UInt64 := 40 + 1 + 8
  [(2, some 32), (2, some 24), (1, some 32), (2, some 32),
   (1, some 64), (2, some 24), (1, some eventEntryBytes), (2, some eventEntryBytes)]

def contractEventAppendCharges : List SupplyHostOp :=
  eventChargeOps contractEventAppendInputs

/-- Normal Host charges for publishing `market / value_ceiling` from the
Pool SDK. The typed payload is a `HubAssetKey` with an address and U32.
Guest instruction fuel and later event externalization are separate. -/
private def ceilingEventInputs : List EventCharge :=
  -- Long symbol `value_ceiling`, including conversion to a relative object.
  [(4, none), (1, some 13), (2, some 13), (1, some 64), (5, none), (1, some 8),
   -- Two topics: an inline symbol and the long symbol object.
   (4, none), (2, some 24), (1, some 16), (2, some 16), (2, some 32), (2, some 16),
   (5, none), (1, some 64), (5, none), (1, some 8),
   -- Payload map: two inline keys and the address and U32 values.
   (4, none), (2, some 24), (1, some 16), (2, some 16), (2, some 16),
   (2, some 24), (1, some 16), (2, some 16), (2, some 32), (2, some 16),
   (2, some 24), (1, some 48), (2, some 48), (5, none), (2, some 48), (1, some 64),
   (5, none), (1, some 8),
   -- Event dispatch and integrity checks for the two object arguments.
   (4, none), (5, none), (5, none)] ++ contractEventAppendInputs

def ceilingEventCharges : List SupplyHostOp := eventChargeOps ceilingEventInputs

private theorem charge_trace_preserves_effects {ctx address costs : _}
    {ops : List SupplyHostOp}
    (charges : ∀ op ∈ ops, ∃ kind iterations input, op = .charge kind iterations input)
    {before after : MeteredEffects} {meter reached : SorobanLean.Host.Budget.Meter}
    (ran : runSupplyHostTrace ctx address costs before meter ops = (.ok after, reached)) :
    after = before := by
  induction ops generalizing before meter with
  | nil =>
    cases ran
    rfl
  | cons op rest ih =>
    obtain ⟨kind, iterations, input, rfl⟩ := charges op (by simp)
    simp only [runSupplyHostTrace, supplyHostStep] at ran
    rcases charged : SorobanLean.Host.Budget.bulkCharge costs meter kind iterations input with ⟨result, next⟩
    cases result with
    | error err => simp [charged, Except.map, Except.mapError] at ran
    | ok accepted =>
      have tail : runSupplyHostTrace ctx address costs before next rest = (.ok after, reached) := by
        simpa [charged, Except.map, Except.mapError] using ran
      exact ih (fun op member => charges op (List.mem_cons_of_mem _ member)) tail

private theorem event_charge_ops_shape {op : SupplyHostOp} (member : op ∈ eventChargeOps inputs) :
    ∃ kind input, op = .charge kind 1 input := by
  obtain ⟨⟨kind, input⟩, _, rfl⟩ := List.mem_map.mp member
  exact ⟨kind, input, rfl⟩

private theorem event_charges_preserve_effects {ctx address costs before meter after reached}
    (ran : runSupplyHostTrace ctx address costs before meter (eventChargeOps inputs) = (.ok after, reached)) :
    after = before := by
  apply charge_trace_preserves_effects _ ran
  intro op member
  obtain ⟨kind, input, shape⟩ := event_charge_ops_shape member
  exact ⟨kind, 1, input, shape⟩

theorem ceiling_event_charges_preserve_effects {ctx address costs before meter after reached}
    (ran : runSupplyHostTrace ctx address costs before meter ceilingEventCharges = (.ok after, reached)) :
    after = before :=
  event_charges_preserve_effects ran

theorem contract_event_append_charges_preserve_effects {ctx address costs before meter after reached}
    (ran : runSupplyHostTrace ctx address costs before meter contractEventAppendCharges = (.ok after, reached)) :
    after = before :=
  event_charges_preserve_effects ran

private theorem trace_failure_has_first_checkpoint {ctx address costs before meter failed reached ops}
    (ran : runSupplyHostTrace ctx address costs before meter ops = (.error failed, reached)) :
    ∃ earlier op later middle metered,
      ops = earlier ++ op :: later ∧
      runSupplyHostTrace ctx address costs before meter earlier = (.ok middle, metered) ∧
      supplyHostStep ctx address costs middle metered op = (.error failed, reached) := by
  induction ops generalizing before meter with
  | nil => simp [runSupplyHostTrace] at ran
  | cons op rest ih =>
    cases step : supplyHostStep ctx address costs before meter op with
    | mk outcome charged =>
      cases outcome with
      | error error =>
        obtain ⟨rfl, rfl⟩ : error = failed ∧ charged = reached := by
          simpa [runSupplyHostTrace, step] using ran
        exact ⟨[], op, rest, before, meter, rfl, rfl, step⟩
      | ok next =>
        have tail : runSupplyHostTrace ctx address costs next charged rest = (.error failed, reached) := by
          simpa [runSupplyHostTrace, step] using ran
        obtain ⟨earlier, denied, later, middle, metered, rfl, accepted, stopped⟩ := ih tail
        exact ⟨op :: earlier, denied, later, middle, metered, rfl,
          by simpa [runSupplyHostTrace, step] using accepted, stopped⟩

/-- The first failed event charge supplies the error and meter after an
accepted prefix that leaves the ledger and event buffer intact. -/
def EventChargeFailure (charges : List SupplyHostOp) (ctx : GuestLedger.Context)
    (address : Nat → RuntimeVal) (costs : Budget.Schedule) (before : MeteredEffects) (start : Budget.Meter)
    (failure : Budget.MeterError) (reached : Budget.Meter) : Prop :=
  ∃ earlier kind input later metered,
    charges = earlier ++ .charge kind 1 input :: later ∧
    runSupplyHostTrace ctx address costs before start earlier = (.ok before, metered) ∧
    Budget.bulkCharge costs metered kind 1 input = (.error failure, reached)

abbrev CeilingEventChargeFailure := EventChargeFailure ceilingEventCharges
abbrev ContractEventAppendChargeFailure := EventChargeFailure contractEventAppendCharges

private theorem metered_supply_error_trace {ctx address costs before start ops trap reached}
    (restored : runMeteredSupply ctx address costs before start ops = (.error trap, before, reached)) :
    runSupplyHostTrace ctx address costs before start ops = (.error trap, reached) := by
  rcases ran : runSupplyHostTrace ctx address costs before start ops with ⟨result, charged⟩
  cases result with
  | ok _ => simp [runMeteredSupply, ran] at restored
  | error _ => simpa [runMeteredSupply, ran] using restored

private theorem event_charge_failure_iff {ctx address costs before start trap reached} :
    runSupplyHostTrace ctx address costs before start (eventChargeOps inputs) = (.error trap, reached) ↔
      ∃ failure, trap = budgetError failure ∧
        EventChargeFailure (eventChargeOps inputs) ctx address costs before start failure reached := by
  constructor
  · intro ran
    obtain ⟨earlier, op, later, middle, metered, splitTrace, accepted, stopped⟩ :=
      trace_failure_has_first_checkpoint ran
    have shape : ∀ step ∈ earlier, ∃ kind iterations input, step = .charge kind iterations input := by
      intro step member
      have included : step ∈ (eventChargeOps inputs) := by
        rw [splitTrace]
        exact List.mem_append_left _ member
      obtain ⟨kind, input, eq⟩ := event_charge_ops_shape included
      exact ⟨kind, 1, input, eq⟩
    have same := charge_trace_preserves_effects shape accepted
    subst middle
    have included : op ∈ (eventChargeOps inputs) := by rw [splitTrace]; simp
    obtain ⟨kind, input, rfl⟩ := event_charge_ops_shape included
    rcases charge : Budget.bulkCharge costs metered kind 1 input with ⟨result, charged⟩
    cases result with
    | ok success => simp [supplyHostStep, charge, Except.map, Except.mapError] at stopped
    | error failure =>
      obtain ⟨rfl, rfl⟩ : budgetError failure = trap ∧ charged = reached := by
        simpa [supplyHostStep, charge, Except.map, Except.mapError] using stopped
      exact ⟨failure, rfl, earlier, kind, input, later, metered, splitTrace, accepted, charge⟩
  · rintro ⟨failure, rfl, earlier, kind, input, later, metered, splitTrace, accepted, charge⟩
    have stopped : supplyHostStep ctx address costs before metered (.charge kind 1 input) =
        (.error (budgetError failure), reached) := by
      simp [supplyHostStep, charge, Except.map, Except.mapError]
    rw [splitTrace]
    exact metered_supply_error_trace
      (supply_checkpoint_failure_rolls_back earlier later _ accepted stopped)

theorem ceiling_event_charge_failure_iff {ctx address costs before start trap reached} :
    runSupplyHostTrace ctx address costs before start ceilingEventCharges = (.error trap, reached) ↔
      ∃ failure, trap = budgetError failure ∧
        CeilingEventChargeFailure ctx address costs before start failure reached :=
  event_charge_failure_iff

theorem contract_event_append_charge_failure_iff {ctx address costs before start trap reached} :
    runSupplyHostTrace ctx address costs before start contractEventAppendCharges = (.error trap, reached) ↔
      ∃ failure, trap = budgetError failure ∧
        ContractEventAppendChargeFailure ctx address costs before start failure reached :=
  event_charge_failure_iff

/-- Append a typed contract event only after the Host charges succeed.
Failures keep the original savepoint and the meter through the first
failed charge. The event inputs are already decoded SDK values. -/
def runContractEventAppend (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (costs : SorobanLean.Host.Budget.Schedule) (before : MeteredEffects)
    (meter : SorobanLean.Host.Budget.Meter) (topics : List RuntimeVal) (payload : RuntimeVal)
    (charges : List SupplyHostOp := contractEventAppendCharges) :
    Except Trap Unit × MeteredEffects × SorobanLean.Host.Budget.Meter :=
  match runSupplyHostTrace ctx address costs before meter charges with
  | (.error failure, reached) => (.error failure, before, reached)
  | (.ok staged, reached) =>
    let events := GuestEvents.record staged.accounting.events ctx.contractId topics payload
    (.ok (), { staged with accounting := {staged.accounting with events}}, reached)

theorem contract_event_append_matches {ctx address costs before meter topics payload charges reached}
    (charged : runSupplyHostTrace ctx address costs before meter charges = (.ok before, reached)) :
    runContractEventAppend ctx address costs before meter topics payload charges =
      (.ok (), { before with accounting := {before.accounting with
        events := GuestEvents.record before.accounting.events ctx.contractId topics payload}}, reached) := by
  simp [runContractEventAppend, charged]

theorem contract_event_append_failure_rolls_back {ctx address costs before meter topics payload charges failure reached}
    (denied : runSupplyHostTrace ctx address costs before meter charges = (.error failure, reached)) :
    runContractEventAppend ctx address costs before meter topics payload charges = (.error failure, before, reached) := by
  simp [runContractEventAppend, denied]

private theorem native_meter_error_exact (failure : SorobanLean.Host.Budget.MeterError) :
    ∃ error, ofMeterResult (.error failure) = .Err error ∧
      nativeErrorTrap error = budgetError failure := by
  cases failure <;> exact ⟨_, rfl, rfl⟩

/-- At any reached charge, the pinned Rust budget returns the modeled
result. Its reviewed LLBC guard transition publishes the charged meter.
A rejected charge restores the original Supply savepoint and skips the
rest of the trace. -/
theorem native_charge_at_supply_checkpoint
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (before middle : MeteredEffects) (start : Budget.Meter)
    (earlier later : List SupplyHostOp)
    (cell : core.cell.RefCell BudgetImpl) (kind : ContractCostType)
    (iterations : U64) (input : Option U64)
    (free : cell.borrowCount = 0)
    (reached : runSupplyHostTrace ctx address (schedule cell.contents) before start earlier =
      (.ok middle, meter cell.contents)) :
    let schedule := schedule cell.contents
    let charged := SorobanLean.Host.Budget.bulkCharge schedule (meter cell.contents)
      (costType kind) (toWord iterations) (input.map toWord)
    let checkpoint := SupplyHostOp.charge (costType kind) (toWord iterations) (input.map toWord)
    ∃ next, Budget.bulk_charge cell kind iterations input = .ok (ofMeterResult charged.1) ∧
      (run cell kind iterations input).cell = ⟨0, next⟩ ∧
      meter next = charged.2 ∧ NativeBudget.Bridge.schedule next = schedule ∧
      ∀ error, Budget.bulk_charge cell kind iterations input = .ok (.Err error) →
        runMeteredSupply ctx address schedule before start (earlier ++ checkpoint :: later) =
          (.error (nativeErrorTrap error), before, meter next) := by
  dsimp only
  obtain ⟨next, returned, released, metered, stable⟩ :=
    bulk_charge_meter_projection cell kind iterations input free
  have cellAfter := congrArg Prod.snd
    ((run_matches_cell_transition cell kind iterations input).trans released)
  refine ⟨next, returned, cellAfter, metered, stable, ?_⟩
  intro error rejected
  have observed := Result.ok_injective (returned.symm.trans rejected)
  rw [metered]
  cases chargeResult : (SorobanLean.Host.Budget.bulkCharge (schedule cell.contents) (meter cell.contents)
      (costType kind) (toWord iterations) (input.map toWord)).1 with
  | ok success =>
    cases success
    rw [chargeResult] at observed
    contradiction
  | error failure =>
    rw [chargeResult] at observed
    obtain ⟨decoded, encoding, exactTrap⟩ := native_meter_error_exact failure
    rw [encoding] at observed
    cases observed
    rw [exactTrap]
    apply supply_checkpoint_failure_rolls_back earlier later _ reached
    simp [supplyHostStep, chargeResult, Except.map, Except.mapError]

/-- The extracted Host budget rejection at a reached ceiling-event charge
provides the exact error and released meter required by the Supply proof. -/
theorem native_ceiling_event_charge_rejection
    {ctx address before start earlier later}
    (cell : core.cell.RefCell BudgetImpl) (kind : ContractCostType) (input : Option U64)
    (free : cell.borrowCount = 0)
    (checkpoint : ceilingEventCharges = earlier ++ .charge (costType kind) 1 (input.map toWord) :: later)
    (reached : runSupplyHostTrace ctx address (schedule cell.contents) before start earlier =
      (.ok before, meter cell.contents))
    {error : NativeBudget.Code.host.error.HostError}
    (rejected : Budget.bulk_charge cell kind 1#u64 input = .ok (.Err error)) :
    ∃ next failure,
      (run cell kind 1#u64 input).cell = ⟨0, next⟩ ∧
      schedule next = schedule cell.contents ∧ nativeErrorTrap error = budgetError failure ∧
      CeilingEventChargeFailure ctx address (schedule cell.contents) before start failure (meter next) := by
  obtain ⟨next, _, released, _, stable, stops⟩ :=
    native_charge_at_supply_checkpoint ctx address before before start earlier later cell kind 1#u64 input
      free reached
  have ran := metered_supply_error_trace (stops error rejected)
  change runSupplyHostTrace ctx address (schedule cell.contents) before start
    (earlier ++ .charge (costType kind) 1 (input.map toWord) :: later) = _ at ran
  rw [← checkpoint] at ran
  obtain ⟨failure, exactTrap, failed⟩ := ceiling_event_charge_failure_iff.mp ran
  exact ⟨next, failure, released, stable, exactTrap, failed⟩

/-- If the budget cell is already borrowed, Rust rejects before charging and
before releasing any guard. Supply restores the ledger with the meter intact. -/
theorem native_contended_charge_at_supply_checkpoint
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (before middle : MeteredEffects) (start : Budget.Meter)
    (earlier later : List SupplyHostOp)
    (cell : core.cell.RefCell BudgetImpl) (kind : ContractCostType)
    (iterations : U64) (input : Option U64)
    (busy : cell.borrowCount ≠ 0)
    (reached : runSupplyHostTrace ctx address (schedule cell.contents) before start earlier =
      (.ok middle, meter cell.contents)) :
    Budget.bulk_charge cell kind iterations input = .ok (.Err failedBorrow) ∧
      (run cell kind iterations input).cell = cell ∧
      runMeteredSupply ctx address (schedule cell.contents) before start
        (earlier ++ .reject (.hostError 2 7) :: later) =
        (.error (nativeErrorTrap failedBorrow), before, meter cell.contents) := by
  have blocked := contention_skips_charge_and_drop cell kind iterations input busy
  refine ⟨?_, congrArg NativeBudget.RefCellEffects.Receipt.cell blocked, ?_⟩
  · rw [NativeBudget.RefCellEffects.run_matches_native_result, blocked]
  · have code : nativeErrorTrap failedBorrow = .hostError 2 7 := rfl
    rw [code]
    exact supply_checkpoint_failure_rolls_back earlier later _ reached rfl

/-- The charge kind and count come from the extracted dispatcher forwarding
body. Contention bypasses the charge and returns the Host context trap. -/
def nativeDispatchCheckpoint (cell : core.cell.RefCell BudgetImpl) : SupplyHostOp :=
  if cell.borrowCount = 0 then
    .charge (costType NativeBudget.DispatchChargeMir.kind)
      (toWord NativeBudget.DispatchChargeMir.iterations) none
  else .reject (.hostError 2 7)

private theorem dispatch_trap_map :
    NativeBudget.DispatchCharge.trapOfMeterError = budgetError := by
  funext error
  cases error <;> rfl

theorem dispatch_checkpoint_matches_native
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (state : MeteredEffects)
    (cell : core.cell.RefCell BudgetImpl) :
    let receipt := NativeBudget.DispatchCharge.run cell
    supplyHostStep ctx address (schedule cell.contents) state (meter cell.contents)
      (nativeDispatchCheckpoint cell) =
      (receipt.1.map (fun _ => state), meter receipt.2.cell.contents) := by
  dsimp only
  by_cases free : cell.borrowCount = 0
  · obtain ⟨result, charged, _⟩ := NativeBudget.DispatchCharge.matches_modeled_charge cell free
    have kind : costType NativeBudget.DispatchChargeMir.kind = Budget.CostType.dispatchHostFunction :=
      NativeBudget.Bridge.costType_dispatchHostFunction
    have count : toWord NativeBudget.DispatchChargeMir.iterations = 1 := rfl
    simp only [nativeDispatchCheckpoint, ite_eq_left free, supplyHostStep, kind, count,
      result, charged, dispatch_trap_map]
    cases (Budget.bulkCharge (schedule cell.contents) (meter cell.contents)
      Budget.CostType.dispatchHostFunction 1 none).1 <;> rfl
  · obtain ⟨rejected, _, sameCell⟩ := NativeBudget.DispatchCharge.contention_skips_charge cell free
    simp [nativeDispatchCheckpoint, free, supplyHostStep, rejected, sameCell, Except.map]

/-- At the native dispatch checkpoint a rejected charge aborts before the
remaining Supply effects and rolls the ledger back with the native meter. -/
theorem native_dispatch_failure_rolls_back_supply
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (before middle : MeteredEffects) (start : Budget.Meter)
    (earlier later : List SupplyHostOp) (cell : core.cell.RefCell BudgetImpl) (error : Trap)
    (reached : runSupplyHostTrace ctx address (schedule cell.contents) before start earlier =
      (.ok middle, meter cell.contents))
    (rejected : (NativeBudget.DispatchCharge.run cell).1 = .error error) :
    runMeteredSupply ctx address (schedule cell.contents) before start
      (earlier ++ nativeDispatchCheckpoint cell :: later) =
      (.error error, before, meter (NativeBudget.DispatchCharge.run cell).2.cell.contents) := by
  apply supply_checkpoint_failure_rolls_back earlier later _ reached
  rw [dispatch_checkpoint_matches_native, rejected]
  rfl

/-- After fuel settlement, rejection of the native dispatch charge prevents
argument decoding, invocation, and fuel refill in the host import model. -/
theorem native_dispatch_rejection_stops_import
    (hooks : ImportDispatch.Hooks (ImportDispatch.MeteredState σ) Args Return HostError)
    (args : Array (BitVec 64)) (state checked traced : ImportDispatch.MeteredState σ)
    (cell : core.cell.RefCell BudgetImpl) (error : Trap) (free : cell.borrowCount = 0)
    (protocol : hooks.checkProtocol.run state = (.ok (), checked))
    (tracing : (hooks.traceCall args).run checked = (.ok (), traced))
    (settlement : Budget.settleWasmiFuel (schedule cell.contents) traced.meter traced.fuel =
      (.ok (), meter cell.contents, {}))
    (rejected : (NativeBudget.DispatchCharge.run cell).1 = .error error) :
    let charged := meter (NativeBudget.DispatchCharge.run cell).2.cell.contents
    (ImportDispatch.run (ImportDispatch.withBudget (schedule cell.contents) hooks) args).run state =
      (.error error, { traced with meter := charged, fuel := {} }) := by
  dsimp only
  obtain ⟨result, charged, _⟩ := NativeBudget.DispatchCharge.matches_modeled_charge cell free
  cases resultEq : Budget.bulkCharge (schedule cell.contents) (meter cell.contents)
    Budget.CostType.dispatchHostFunction 1 none with
  | mk outcome next =>
    cases outcome with
    | ok success =>
      cases success
      simp [resultEq, rejected, Except.mapError] at result
    | error failure =>
      simp only [resultEq, Except.mapError] at result charged
      have sameError : error = budgetError failure := by
        simpa [result, dispatch_trap_map] using rejected.symm
      change meter (NativeBudget.DispatchCharge.run cell).2.cell.contents = next at charged
      rw [sameError, charged]
      exact ImportDispatch.run_dispatch_charge_trap (schedule cell.contents) hooks args state checked traced
        failure (meter cell.contents) next protocol tracing settlement resultEq

theorem normal_charge_stays_normal (cost : Budget.Schedule) (before : Budget.Meter)
    (kind : Budget.CostType) (units : UInt64) (bytes : Option UInt64)
    (normal : before.inShadowMode = false) :
    (Budget.bulkCharge cost before kind units bytes).2.inShadowMode = false := by
  simp only [Budget.bulkCharge, normal, Bool.false_eq_true, ite_false, Budget.chargeNormal]
  split
  · simp [Budget.record]
  · split <;> simp [Budget.record, Budget.finish]

/-- In normal mode, a well-shaped charge that exceeds CPU never touches
normal memory. When CPU fits, memory is charged even if it then rejects. -/
theorem normal_charge_exceeded_lanes
    (cost : Budget.Schedule) (before : Budget.Meter) (kind : Budget.CostType)
    (units : UInt64) (bytes : Option UInt64) (after : Budget.Meter)
    (normal : before.inShadowMode = false)
    (shape : (before.tracker kind).inputs.isSome = bytes.isSome)
    (failed : Budget.bulkCharge cost before kind units bytes = (.error .exceededLimit, after)) :
    let cpu := before.normal.cpu.charge (Budget.evaluate (cost.cpu kind) units bytes)
    let memory := before.normal.memory.charge (Budget.evaluate (cost.memory kind) units bytes)
    after.inShadowMode = false ∧ after.normal.cpu = cpu ∧
      ((before.normal.cpu.limit < cpu.consumed ∧ after.normal.memory = before.normal.memory) ∨
       (cpu.consumed ≤ before.normal.cpu.limit ∧ after.normal.memory = memory ∧
        after.normal.memory.limit < after.normal.memory.consumed)) := by
  let cpuCost := Budget.evaluate (cost.cpu kind) units bytes
  let memCost := Budget.evaluate (cost.memory kind) units bytes
  have stillNormal := normal_charge_stays_normal cost before kind units bytes normal
  obtain ⟨error, state⟩ := Budget.bulkCharge_normal_projection cost before kind units bytes normal shape
  rw [failed] at error state stillNormal
  dsimp only at error state stillNormal ⊢
  change _ = (Budget.charge before.normal cpuCost memCost).1.mapError _ at error
  change after.normal = (Budget.charge before.normal cpuCost memCost).2 at state
  by_cases overCpu : before.normal.cpu.limit < (before.normal.cpu.charge cpuCost).consumed
  · rw [Budget.charge_cpu_exceeded _ _ _ overCpu] at state
    have unchanged := congrArg Budget.State.memory state
    exact ⟨stillNormal, congrArg Budget.State.cpu state, .inl ⟨overCpu, unchanged⟩⟩
  · rw [Budget.charge_cpu_within_limit _ _ _ overCpu] at error state
    have memOver : (before.normal.memory.charge memCost).limit <
        (before.normal.memory.charge memCost).consumed := by
      by_cases overMemory : (before.normal.memory.charge memCost).limit <
          (before.normal.memory.charge memCost).consumed
      · exact overMemory
      · change ¬ before.normal.memory.limit < (before.normal.memory.charge memCost).consumed at overMemory
        simp [overMemory, Except.mapError] at error
    refine ⟨stillNormal, congrArg Budget.State.cpu state, .inr ⟨UInt64.not_lt.mp overCpu, ?_, ?_⟩⟩
    · exact congrArg Budget.State.memory state
    · rw [state]
      exact memOver

theorem modeled_charge_after_cpu_exhaustion
    (cost : Budget.Schedule) (before : Budget.Meter) (kind : Budget.CostType)
    (units : UInt64) (bytes : Option UInt64)
    (normal : before.inShadowMode = false)
    (shape : (before.tracker kind).inputs.isSome = bytes.isSome)
    (exhausted : before.normal.cpu.limit < before.normal.cpu.consumed) :
    let cpuAmount := Budget.evaluate (cost.cpu kind) units bytes
    let charged := Budget.bulkCharge cost before kind units bytes
    charged.1 = .error .exceededLimit ∧
      charged.2.normal = { before.normal with cpu := before.normal.cpu.charge cpuAmount } ∧
      charged.2.inShadowMode = false ∧
      charged.2.normal.cpu.limit < charged.2.normal.cpu.consumed := by
  let cpuAmount := Budget.evaluate (cost.cpu kind) units bytes
  let memAmount := Budget.evaluate (cost.memory kind) units bytes
  have overLimit : before.normal.cpu.limit < (before.normal.cpu.charge cpuAmount).consumed := by
    rw [UInt64.lt_iff_toNat_lt] at exhausted ⊢
    have amount := (Budget.dimension_charge_spec before.normal.cpu cpuAmount).2.1
    rw [amount]
    apply (Nat.lt_min).2
    refine ⟨by omega, ?_⟩
    have bound := before.normal.cpu.consumed.toBitVec.isLt
    change before.normal.cpu.consumed.toNat < 2 ^ 64 at bound
    unfold Budget.maxU64
    omega
  have rejected := Budget.charge_cpu_exceeded before.normal cpuAmount memAmount overLimit
  obtain ⟨answer, charged⟩ := Budget.bulkCharge_normal_projection
    cost before kind units bytes normal shape
  rw [show Budget.charge before.normal (Budget.evaluate (cost.cpu kind) units bytes)
    (Budget.evaluate (cost.memory kind) units bytes) = _ from rejected] at answer charged
  have stillNormal := normal_charge_stays_normal cost before kind units bytes normal
  refine ⟨answer, charged, stillNormal, ?_⟩
  rw [charged]
  exact overLimit

/-- Once normal CPU is exhausted, a subsequent correctly shaped native
charge still records its CPU cost and fails before charging memory. This
also covers zero-iteration fuel settlement during unwind and VisitObject
during event externalization. -/
theorem native_charge_after_cpu_exhaustion
    (cell : core.cell.RefCell BudgetImpl) (kind : ContractCostType)
    (iterations : U64) (input : Option U64) (free : cell.borrowCount = 0)
    (normal : (meter cell.contents).inShadowMode = false)
    (shape : (((meter cell.contents).tracker (costType kind)).inputs.isSome) = (input.map toWord).isSome)
    (exhausted : (meter cell.contents).normal.cpu.limit < (meter cell.contents).normal.cpu.consumed) :
    let before := meter cell.contents
    let charged := meter (run cell kind iterations input).cell.contents
    let cpuAmount := Budget.evaluate ((schedule cell.contents).cpu (costType kind)) (toWord iterations)
      (input.map toWord)
    Budget.bulk_charge cell kind iterations input = .ok (ofMeterResult (.error .exceededLimit)) ∧
      charged.normal.cpu = before.normal.cpu.charge cpuAmount ∧
      charged.normal.memory = before.normal.memory := by
  dsimp only
  obtain ⟨answer, charged, _, _⟩ := modeled_charge_after_cpu_exhaustion
    (schedule cell.contents) (meter cell.contents) (costType kind)
    (toWord iterations) (input.map toWord) normal shape exhausted
  obtain ⟨next, returned, released, metered, _⟩ :=
    bulk_charge_meter_projection cell kind iterations input free
  have writeback := congrArg Prod.snd ((run_matches_cell_transition cell kind iterations input).trans released)
  change (run cell kind iterations input).cell = ⟨0, next⟩ at writeback
  rw [writeback]
  change _ ∧ (meter next).normal.cpu = _ ∧ (meter next).normal.memory = _
  rw [returned, metered, charged]
  exact ⟨by simpa only [Except.mapError] using congrArg (fun result => Result.ok (ofMeterResult result)) answer,
    rfl, rfl⟩

/-- The extracted Host memory refund projects to the Supply meter's refund
once the frame amount is known. Every meter field outside normal net memory
is preserved, including CPU, both shadow lanes, and the memory peak. -/
theorem native_refund_matches_supply_meter (before : BudgetImpl) (amount : U64) :
    ∃ memory, NativeBudget.Code.budget.native_budget_refund before.mem_bytes amount = .ok memory ∧
      meter { before with mem_bytes := memory } = refundMeter (meter before) (toWord amount) := by
  let net := before.mem_bytes.net_count
  let remaining : U64 := ⟨(UInt64.ofNat (net.val - amount.val)).toBitVec⟩
  refine ⟨{ before.mem_bytes with net_count := remaining }, ?_, ?_⟩
  · rw [NativeBudget.Code.budget.native_budget_refund]
    exact NativeBudget.Bridge.refund_spec before.mem_bytes amount
  have subtractionFits : min (toWord net) (toWord amount) ≤ toWord net := by
    rw [UInt64.min_def]
    split
    · exact UInt64.le_refl _
    · exact UInt64.le_of_lt (UInt64.not_le.mp (by assumption))
  have netMatches : toWord remaining = toWord net - min (toWord net) (toWord amount) := by
    apply UInt64.toNat_inj.mp
    rw [UInt64.toNat_sub_of_le _ _ subtractionFits]
    change (UInt64.ofNat (net.val - amount.val)).toNat =
      net.val - (min (toWord net) (toWord amount)).toNat
    have bounded : net.val < 2 ^ 64 := net.bv.isLt
    rw [UInt64.toNat_ofNat', Nat.mod_eq_of_lt (Nat.lt_of_le_of_lt (Nat.sub_le ..) bounded)]
    rw [UInt64.min_def]
    split
    · rename_i bounded
      have h := UInt64.le_iff_toNat_le.mp bounded
      change net.val ≤ amount.val at h
      change net.val - amount.val = net.val - net.val
      omega
    · rfl
  simp only [meter, NativeBudget.Bridge.normalBudget, NativeBudget.Bridge.normalDimension,
    refundMeter, refundMemory, netMatches]
  rfl

end LendingVerification.NativeSupplyBudget
