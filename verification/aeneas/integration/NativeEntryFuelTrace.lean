import NativeWasmiFuel.Bridge
import NativeSupplyAuthFuel

namespace LendingVerification.NativeEntryFuelTrace

open Aeneas.Std SorobanLean.Host NativeSupplyFrameMemory NativeSupplyAuthFuel
open NativeWasmiFuel.Code.store (Fuel)
open NativeWasmiFuel.Bridge (budgetCounters fromWord)
open SorobanLean.Wasm (Trap)

private def status {α ε : Type} : core.result.Result α ε → Except Unit Unit
  | .Ok _ => .ok ()
  | .Err _ => .error ()

def nativeStep (counter : Fuel) (block : FuelBlock) : Result (Except Unit Unit × Fuel) :=
  match block.kind with
  | .consume => do
    let (result, next) ← Fuel.consume_fuel counter (fromWord block.delta)
    .ok (status result, next)
  | .check => do
    let result ← Fuel.sufficient_fuel counter (fromWord block.delta)
    .ok (status result, counter)

def nativeSegment (counter : Fuel) : List FuelBlock → Result (Except Unit Unit × Fuel)
  | [] => .ok (.ok (), counter)
  | block :: later => do
    let (result, next) ← nativeStep counter block
    match result with
    | .ok () => nativeSegment next later
    | .error () => .ok (.error (), next)

def projectFuel (run : Result (Except Unit Unit × Fuel)) :
    Result (Except Unit Unit × Budget.VmFuel) :=
  Aeneas.Std.bind run fun (result, reached) => .ok (result, budgetCounters reached)

theorem native_step_projects (counter : Fuel) (block : FuelBlock) :
    projectFuel (nativeStep counter block) = .ok (stepFuelBlock (budgetCounters counter) block) := by
  obtain ⟨kind, delta⟩ := block
  cases kind with
  | consume =>
    have projected : NativeWasmiFuel.Bridge.observeFuelCharge counter (fromWord delta) =
        .ok (Budget.consumeWasmiFuel (budgetCounters counter) delta) :=
      NativeWasmiFuel.Bridge.consume_fuel_projects counter (fromWord delta)
    change _ = Result.ok (Budget.consumeWasmiFuel (budgetCounters counter) delta)
    rw [← projected]
    simp only [projectFuel, nativeStep, NativeWasmiFuel.Bridge.observeFuelCharge,
      Aeneas.Std.bind_assoc]
    congr 1
    funext reply
    obtain ⟨result, next⟩ := reply
    cases result <;> simp [status]
  | check =>
    simp only [nativeStep, stepFuelBlock, Budget.consumeWasmiFuel,
      NativeWasmiFuel.Bridge.sufficient_fuel_projects, bind_ok]
    split <;> simp [projectFuel, status, *]

/-- Every sequence of reached Wasmi preflights and deductions has the same
success or first rejection and the same reached fuel in the Host model. -/
theorem native_segment_projects (counter : Fuel) (blocks : List FuelBlock) :
    projectFuel (nativeSegment counter blocks) = .ok (runFuelBlocks (budgetCounters counter) blocks) := by
  induction blocks generalizing counter with
  | nil => simp [projectFuel, nativeSegment, runFuelBlocks]
  | cons block later ih =>
    have step := native_step_projects counter block
    cases actual : nativeStep counter block with
    | ret reached =>
      obtain ⟨result, next⟩ := reached
      have modeled : stepFuelBlock (budgetCounters counter) block = (result, budgetCounters next) := by
        simpa [actual, projectFuel] using step.symm
      cases result with
      | error error =>
        cases error
        simp [nativeSegment, actual, bind_ok, runFuelBlocks, modeled, projectFuel]
      | ok accepted =>
        cases accepted
        simpa [nativeSegment, actual, bind_ok, runFuelBlocks, modeled] using ih next
    | vis effect continuation => simp [actual, projectFuel] at step
    | div => simp [actual, projectFuel] at step

/-- The native fuel counter gates the next guest or Host operation. -/
def nativePrefix {α : Type} (action : Frame → Except Trap α × Frame)
    (counter : Fuel) (blocks : List FuelBlock) (frame : Frame) :
    Result (Except Trap α × Frame) := do
  let (result, reached) ← nativeSegment counter blocks
  let next := { frame with fuel := budgetCounters reached }
  match result with
  | .ok () => .ok (action next)
  | .error () => .ok (.error .outOfFuel, next)

theorem native_prefix_projects {α : Type} (action : Frame → Except Trap α × Frame)
    (counter : Fuel) (blocks : List FuelBlock) (frame : Frame) :
    nativePrefix action counter blocks frame =
      .ok (beforeImport blocks action { frame with fuel := budgetCounters counter }) := by
  have segment := native_segment_projects counter blocks
  cases actual : nativeSegment counter blocks with
  | ret reached =>
    obtain ⟨result, next⟩ := reached
    have modeled : runFuelBlocks (budgetCounters counter) blocks = (result, budgetCounters next) := by
      simpa [actual, projectFuel] using segment.symm
    cases result with
    | ok accepted => cases accepted; simp [nativePrefix, actual, bind_ok, beforeImport, modeled]
    | error error => cases error; simp [nativePrefix, actual, bind_ok, beforeImport, modeled]
  | vis effect continuation => simp [actual, projectFuel] at segment
  | div => simp [actual, projectFuel] at segment

/-- Connect translated fuel operations to the existing Soroban import
dispatcher, which settles the frame's meter and refills its fuel. -/
def nativeImport {Args Return Error : Type}
    (schedule : Budget.Schedule) (hooks : ImportDispatch.Hooks Frame Args Return Error)
    (args : Array (BitVec 64)) (counter : Fuel) (blocks : List FuelBlock) (frame : Frame) :
    Result (Except Trap (BitVec 64) × Frame) :=
  nativePrefix (fun next =>
    (ImportDispatch.run (ImportDispatch.withBudget schedule hooks) args).run next) counter blocks frame

theorem native_import_projects {Args Return Error : Type}
    (schedule : Budget.Schedule) (hooks : ImportDispatch.Hooks Frame Args Return Error)
    (args : Array (BitVec 64)) (counter : Fuel) (blocks : List FuelBlock) (frame : Frame) :
    nativeImport schedule hooks args counter blocks frame =
      .ok (beforeImport blocks (fun next =>
        (ImportDispatch.run (ImportDispatch.withBudget schedule hooks) args).run next)
        { frame with fuel := budgetCounters counter }) :=
  native_prefix_projects _ counter blocks frame

/-- Every failed fuel operation in a reached segment skips the next import.
The outer call settles the accepted prefix and restores the entry state.
If settlement itself fails, its error takes precedence over OutOfFuel. -/
theorem native_import_fuel_cut {Args Return Error : Type}
    (schedule : Budget.Schedule) (hooks : ImportDispatch.Hooks Frame Args Return Error)
    (args : Array (BitVec 64)) (counter : Fuel) (before after : List FuelBlock)
    (denied : FuelBlock) (frame : Frame) (reached : Budget.VmFuel)
    (entry : GuestLedger.State) (memory : UInt64)
    (paid : runFuelBlocks (budgetCounters counter) before = (.ok (), reached))
    (short : reached.total - reached.consumed < denied.delta) :
    let (settlement, charged, _) := Budget.settleWasmiFuel schedule frame.meter reached
    let trap := match settlement with
      | .error error => PoolSupplyHost.budgetError error
      | .ok () => .hostError 7 5
    Aeneas.Std.bind (nativeImport schedule hooks args counter (before ++ denied :: after) frame)
        (fun call => .ok (finishCall schedule entry memory call)) =
      .ok (.error trap, entry, PoolSupplyHost.refundMeter charged memory) := by
  rw [native_import_projects, rejected_block_skips_import _ paid short]
  rcases settled : Budget.settleWasmiFuel schedule frame.meter reached with ⟨result, charged, fuel⟩
  cases result <;> simp [finishCall, settled]

end LendingVerification.NativeEntryFuelTrace
