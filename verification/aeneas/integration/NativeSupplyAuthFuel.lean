import ControllerSupplySdk
import ControllerRepaySourceAccount
import NativeSupplyFrameMemory
import SorobanLean.Host.ImportDispatch

namespace LendingVerification.NativeSupplyAuthFuel

open SorobanLean.Host
open SorobanLean.Wasm (Trap)
open NativeSupplyFrameMemory (FuelBlock runFuelBlocks fuel_blocks_first_rejection)
open PoolSupplyHost (budgetError refundMeter)

abbrev Frame := ImportDispatch.MeteredState GuestLedger.State

/-- A guest segment reaches the next Host action only after every fuel
operation has succeeded. Wasmi retains the counter at the rejected block. -/
def beforeImport {α : Type} (blocks : List FuelBlock)
    (action : Frame → Except Trap α × Frame) (state : Frame) : Except Trap α × Frame :=
  let (result, fuel) := runFuelBlocks state.fuel blocks
  match result with
  | .error () => (.error .outOfFuel, { state with fuel })
  | .ok () => action { state with fuel }

/-- The Protocol 28 VM settles the reached counter before interpreting the
call result. Its native error mapping converts Wasmi OutOfFuel to Budget
ExceededLimit. A failed return then drops the frame and restores the ledger. -/
def finishCall {α : Type} (schedule : Budget.Schedule) (entry : GuestLedger.State)
    (memory : UInt64) (call : Except Trap α × Frame) :
    Except Trap α × GuestLedger.State × Budget.Meter :=
  let (settlement, reached, _) := Budget.settleWasmiFuel schedule call.2.meter call.2.fuel
  let result : Except Trap α := match settlement with
    | .error error => .error (budgetError error)
    | .ok () =>
      match call.1 with
      | .error .outOfFuel => .error (.hostError 7 5)
      | .error .unreachable => .error (.hostError 1 6)
      | other => other
  match result with
  | .error error => (.error error, entry, refundMeter reached memory)
  | .ok value => (.ok value, call.2.guest, refundMeter reached memory)

/-- The actual observed pause and authorization import boundaries. Each
successful import returns the current meter and its refilled VM fuel. -/
def pauseThenAuthorize (pauseBlocks authBlocks : List FuelBlock)
    (pause : Frame → Except Trap Bool × Frame)
    (authorize : Frame → Except Trap Unit × Frame)
    (initial : Frame) : Except Trap Unit × Frame :=
  match beforeImport pauseBlocks pause initial with
  | (.error failure, reached) => (.error failure, reached)
  | (.ok paused, reached) =>
    if paused then (.error (.hostError 0 1000), reached)
    else beforeImport authBlocks authorize reached

theorem rejected_block_skips_import {α : Type}
    {state : Frame} {reached : Budget.VmFuel}
    {prior later : List FuelBlock} {blocked : FuelBlock}
    (action : Frame → Except Trap α × Frame)
    (paid : runFuelBlocks state.fuel prior = (.ok (), reached))
    (short : reached.total - reached.consumed < blocked.delta) :
    beforeImport (prior ++ blocked :: later) action state =
      (.error .outOfFuel, { state with fuel := reached }) := by
  simp [beforeImport, fuel_blocks_first_rejection _ _ _ _ _ paid short]

theorem out_of_fuel_settlement_rolls_back {α : Type}
    (schedule : Budget.Schedule) (entry : GuestLedger.State) (memory : UInt64)
    (state : Frame)
    (settled : Budget.settleWasmiFuel schedule state.meter state.fuel = (.ok (), charged, {})) :
    finishCall (α := α) schedule entry memory (.error .outOfFuel, state) =
      (.error (.hostError 7 5), entry, refundMeter charged memory) := by
  simp [finishCall, settled]

/-- At every rejected block in the segment leading to authorization, the
authorization import is skipped and the reached counter alone is billed.
A settlement error takes precedence over the Wasmi trap. Both return the
entry ledger and retain the actual reached meter after refund. -/
theorem supply_authorization_fuel_cut
    (schedule : Budget.Schedule) (entry : GuestLedger.State) (memory : UInt64)
    (pauseBlocks prior later : List FuelBlock) (blocked : FuelBlock)
    (pause : Frame → Except Trap Bool × Frame) (authorize : Frame → Except Trap Unit × Frame)
    (initial ready : Frame) (fuel : Budget.VmFuel)
    (unpaused : beforeImport pauseBlocks pause initial = (.ok false, ready))
    (paid : runFuelBlocks ready.fuel prior = (.ok (), fuel))
    (short : fuel.total - fuel.consumed < blocked.delta) :
    let (settlement, meter, _) := Budget.settleWasmiFuel schedule ready.meter fuel
    let error := match settlement with
      | .error error => budgetError error
      | .ok () => .hostError 7 5
    finishCall schedule entry memory
      (pauseThenAuthorize pauseBlocks (prior ++ blocked :: later) pause authorize initial) =
      (.error error, entry, refundMeter meter memory) := by
  rw [pauseThenAuthorize, unpaused]
  simp only [Bool.false_eq_true, ite_false]
  rw [rejected_block_skips_import authorize paid short]
  cases h : Budget.settleWasmiFuel schedule ready.meter fuel with
  | mk result rest =>
    cases result <;> simp [finishCall, h]

/-- There is also a fuel cut before the pause import itself, with no Host
pause or authorization action. -/
theorem supply_pause_fuel_cut
    (schedule : Budget.Schedule) (entry : GuestLedger.State) (memory : UInt64)
    (prior later authBlocks : List FuelBlock) (blocked : FuelBlock)
    (pause : Frame → Except Trap Bool × Frame) (authorize : Frame → Except Trap Unit × Frame)
    (initial : Frame) (fuel : Budget.VmFuel)
    (paid : runFuelBlocks initial.fuel prior = (.ok (), fuel))
    (short : fuel.total - fuel.consumed < blocked.delta)
    (settled : Budget.settleWasmiFuel schedule initial.meter fuel = (.ok (), charged, {})) :
    finishCall schedule entry memory
      (pauseThenAuthorize (prior ++ blocked :: later) authBlocks pause authorize initial) =
      (.error (.hostError 7 5), entry, refundMeter charged memory) := by
  rw [pauseThenAuthorize, rejected_block_skips_import pause paid short]
  exact out_of_fuel_settlement_rolls_back schedule entry memory { initial with fuel } settled

/-- At the measured CPU boundary the native refill grants no fuel, even
if the memory lane still has capacity. -/
theorem exhausted_at_entry_grants_zero
    (schedule : Budget.Schedule) (meter : Budget.Meter)
    (cut : meter.normal.cpu.consumed = meter.normal.cpu.limit) :
    Budget.refillWasmiFuel schedule meter {} = .ok {} := by
  have zero : Budget.availableWasmiFuel schedule meter = 0 := by
    apply UInt64.toNat_inj.mp
    rw [Budget.availableWasmiFuel_spec, cut]
    simp
  simp [Budget.refillWasmiFuel, zero]

/-- A positive first guest charge cannot reach any subsequent import at the
measured zero-fuel cut. Zero-cost preceding operations are covered by
`rejected_block_skips_import`. -/
theorem zero_fuel_cannot_reach_import {α : Type} (state : Frame)
    (empty : state.fuel = {}) (blocked : FuelBlock) (later : List FuelBlock)
    (positive : 0 < blocked.delta) (action : Frame → Except Trap α × Frame) :
    beforeImport (blocked :: later) action state = (.error .outOfFuel, state) := by
  have short : state.fuel.total - state.fuel.consumed < blocked.delta := by
    simpa [empty] using positive
  have cut := rejected_block_skips_import (state := state) (prior := []) (later := later)
    (blocked := blocked) action rfl short
  exact cut

/-- If the authorization import reaches the unsigned Host decision, the
actual invocation and caller select Auth/InvalidAction. This lemma covers
the semantic import result. Native trace and error hooks can charge between
that decision and exit settlement. -/
theorem source_account_auth_trap
    {controller : GuestLedger.Context} {args : ControllerSupplySdk.SupplyArgs}
    {state : GuestLedger.State} {caller : GuestObjects.Account}
    (payer : args.caller = .account caller)
    (denied : SourceAccountAuth.authorize
      (state.auth.pushFrame (args.invocation controller)) caller .current = .error .invalidAction) :
    StellarAsset.authorize (PoolSupplyHost.pushAuthFrame state (args.invocation controller))
      args.caller = .error (.hostError 9 6) := by
  simp [payer, StellarAsset.authorize, PoolSupplyHost.pushAuthFrame, denied, GuestAuth.authTrap,
    Except.mapError, Bind.bind, Except.bind]

/-- A mismatched source payer or missing exact root grant entails
Auth/InvalidAction for a freshly admitted Supply. The original payment
vector is part of the authorization invocation. -/
theorem fresh_supply_source_account_denied
    {controller : GuestLedger.Context} {args : ControllerSupplySdk.SupplyArgs}
    {state : GuestLedger.State} {payer source : SourceAccountAuth.Account}
    {grants : List (Auth.Tree RuntimeVal)}
    (caller : args.caller = .account payer)
    (fresh : state.auth = SourceAccountAuth.State.ofGrants source grants)
    (denied : payer ≠ source ∨ ∀ grant ∈ grants, grant.invocation ≠ args.invocation controller) :
    StellarAsset.authorize (PoolSupplyHost.pushAuthFrame state (args.invocation controller))
      args.caller = .error (.hostError 9 6) := by
  apply source_account_auth_trap caller
  apply ControllerRepaySourceAccount.fresh_source_account_denial_projects fresh
  exact (ControllerRepaySourceAccount.native_root_invalid_action_iff source payer
    (args.invocation controller) grants).mpr denied

theorem authorization_error_after_fuel_settlement
    (schedule : Budget.Schedule) (entry : GuestLedger.State) (memory : UInt64)
    (state : Frame)
    (settled : Budget.settleWasmiFuel schedule state.meter state.fuel = (.ok (), charged, {})) :
    finishCall (α := Unit) schedule entry memory (.error (.hostError 9 6), state) =
      (.error (.hostError 9 6), entry, refundMeter charged memory) := by
  simp [finishCall, settled]

end LendingVerification.NativeSupplyAuthFuel
