import NativeEntryFuelTrace

namespace LendingVerification.ControllerCompiledEntry

open Aeneas.Std SorobanLean.Host
open SorobanLean.Wasm (Trap)
open NativeSupplyAuthFuel (Frame beforeImport finishCall)
open NativeEntryFuelTrace (nativePrefix native_prefix_projects)
open NativeWasmiFuel.Code.store (Fuel)
open NativeWasmiFuel.Bridge (budgetCounters)

-- The observer recognizes this mask and comparison in the typed code map.
def rejectCaller (caller : BitVec 64) (frame : Frame) : Except Trap Unit × Frame :=
  (if caller &&& 255#64 = 77#64 then .ok () else .error .unreachable, frame)

theorem caller_mask_matches_abi (caller : BitVec 64) :
    caller &&& 255#64 = 77#64 ↔ Value.rawTag caller = 77#8 := by
  simp only [← BitVec.toNat_inj, BitVec.toNat_and, Value.rawTag,
    BitVec.extractLsb'_toNat, Nat.shiftRight_zero]
  change (caller.toNat &&& (2 ^ 8 - 1) = 77) ↔ (caller.toNat % (2 ^ 8) = 77)
  rw [Nat.and_two_pow_sub_one_eq_mod]

/-- After native call admission, failure at the opening charge leaves fuel
and guest state untouched. The continuation cannot run. -/
theorem opening_fuel_rejection {α : Type} (charge : UInt64)
    (counter : Fuel) (frame : Frame) (continuation : Frame → Except Trap α × Frame)
    (short : (budgetCounters counter).total - (budgetCounters counter).consumed < charge) :
    nativePrefix continuation counter [⟨.consume, charge⟩] frame =
      .ok (.error .outOfFuel, { frame with fuel := budgetCounters counter }) := by
  rw [native_prefix_projects]
  simp [beforeImport, NativeSupplyFrameMemory.runFuelBlocks,
    NativeSupplyFrameMemory.stepFuelBlock, Budget.consumeWasmiFuel, UInt64.not_le.mpr short]

/-- The guarded prefix recognized in the compiled entry has a single fuel
operation and an empty import trace. The prologue and conditional branch
have no Host effects. A short counter wins over the caller tag trap. -/
theorem malformed_caller_prefix (charge : UInt64) (caller : BitVec 64)
    (counter : Fuel) (frame : Frame) (malformed : Value.rawTag caller ≠ 77#8) :
    let fuel := budgetCounters counter
    nativePrefix (rejectCaller caller) counter [⟨.consume, charge⟩] frame =
      if charge ≤ fuel.total - fuel.consumed then
        .ok (.error .unreachable, { frame with fuel := { fuel with consumed := fuel.consumed + charge } })
      else .ok (.error .outOfFuel, { frame with fuel }) := by
  rw [native_prefix_projects]
  have rejected : (caller &&& 255#64) ≠ 77#64 :=
    fun equal => malformed ((caller_mask_matches_abi caller).mp equal)
  have trap (next : Frame) : rejectCaller caller next = (.error .unreachable, next) := by
    unfold rejectCaller
    rw [ite_eq_right rejected]
  by_cases paid : charge ≤ (budgetCounters counter).total - (budgetCounters counter).consumed <;>
    simp [beforeImport, NativeSupplyFrameMemory.runFuelBlocks, NativeSupplyFrameMemory.stepFuelBlock,
      Budget.consumeWasmiFuel, paid, trap]

/-- Settle the reached counter and restore the entry state at every fuel
limit on the observed malformed-caller branch. Settlement can itself fail. -/
theorem malformed_caller_rollback (schedule : Budget.Schedule) (entry : GuestLedger.State)
    (memory charge : UInt64) (caller : BitVec 64) (counter : Fuel) (frame : Frame)
    (malformed : Value.rawTag caller ≠ 77#8) :
    let initial := budgetCounters counter
    let paid := charge ≤ initial.total - initial.consumed
    let fuel := if paid then { initial with consumed := initial.consumed + charge } else initial
    let (settlement, reached, _) := Budget.settleWasmiFuel schedule frame.meter fuel
    let error := match settlement with
      | .error failure => PoolSupplyHost.budgetError failure
      | .ok () => if paid then .hostError 1 6 else .hostError 7 5
    Aeneas.Std.bind (nativePrefix (rejectCaller caller) counter [⟨.consume, charge⟩] frame)
      (fun result => .ok (finishCall schedule entry memory result)) =
      .ok (.error error, entry, PoolSupplyHost.refundMeter reached memory) := by
  dsimp only
  rw [malformed_caller_prefix charge caller counter frame malformed]
  by_cases paid : charge ≤ (budgetCounters counter).total - (budgetCounters counter).consumed
  · simp only [ite_eq_left paid, bind_ok]
    rcases settled : Budget.settleWasmiFuel schedule frame.meter
      { budgetCounters counter with consumed := (budgetCounters counter).consumed + charge } with
      ⟨outcome, reached, remaining⟩
    cases outcome <;> simp [finishCall, settled]
  · simp only [ite_eq_right paid, bind_ok]
    rcases settled : Budget.settleWasmiFuel schedule frame.meter (budgetCounters counter) with
      ⟨outcome, reached, remaining⟩
    cases outcome <;> simp [finishCall, settled]


/-- The SDK decoder masks the low byte after Wasmi's i64-to-i32 operation. -/
theorem decoder_mask_matches_abi (word : BitVec 64) :
    (((word.setWidth 32) &&& 255#32).toNat) = (Value.rawTag word).toNat := by
  simp only [BitVec.toNat_and, Value.rawTag, BitVec.extractLsb'_toNat, Nat.shiftRight_zero]
  change ((word.toNat % (2 ^ 32)) &&& (2 ^ 8 - 1)) = word.toNat % (2 ^ 8)
  rw [Nat.and_two_pow_sub_one_eq_mod, Nat.mod_mod_of_dvd _ (Nat.pow_dvd_pow 2 (by decide))]

/-- The routes currently recognized in the native code-map prefix.
Returning none hands off to the first instruction outside the prefix. -/
inductive CheckedPrefix where
  | callerTag (opening : UInt64)
  | cleanBadDebt (opening decoder objectFallthrough smallFallthrough : UInt64)
  | forceSocializeBadDebt (opening decoder objectFallthrough smallFallthrough trapBlock : UInt64)

private def wrongU64Tag (word : BitVec 64) : Bool :=
  let tag := ((word.setWidth 32) &&& 255#32).toNat
  tag != 64 && tag != 6

def rejectionCharges (entry : CheckedPrefix) (caller account : BitVec 64) : Option (List UInt64) :=
  match entry with
  | .callerTag opening =>
    if Value.rawTag caller ≠ 77#8 then some [opening] else none
  | .cleanBadDebt opening decoder objectFallthrough smallFallthrough =>
    if Value.rawTag caller ≠ 77#8 then some [opening]
    else if wrongU64Tag account then some [opening, decoder, objectFallthrough, smallFallthrough]
    else none
  | .forceSocializeBadDebt opening decoder objectFallthrough smallFallthrough trapBlock =>
    if wrongU64Tag account then some [opening, decoder, objectFallthrough, smallFallthrough, trapBlock]
    else none

theorem clean_bad_debt_wrong_caller (opening decoder obj small : UInt64)
    (caller account : BitVec 64) (bad : Value.rawTag caller ≠ 77#8) :
    rejectionCharges (.cleanBadDebt opening decoder obj small) caller account = some [opening] := by
  simp [rejectionCharges, bad]

private theorem wrong_u64_tag {word : BitVec 64}
    (wrongSmall : Value.rawTag word ≠ 6#8) (wrongObject : Value.rawTag word ≠ 64#8) :
    wrongU64Tag word = true := by
  have wrongSmallNat : (Value.rawTag word).toNat ≠ 6 :=
    fun h => wrongSmall (BitVec.toNat_inj.mp h)
  have wrongObjectNat : (Value.rawTag word).toNat ≠ 64 :=
    fun h => wrongObject (BitVec.toNat_inj.mp h)
  unfold wrongU64Tag
  rw [decoder_mask_matches_abi]
  simp [wrongSmallNat, wrongObjectNat]

theorem clean_bad_debt_wrong_account (opening decoder obj small : UInt64)
    (caller account : BitVec 64) (address : Value.rawTag caller = 77#8)
    (wrongSmall : Value.rawTag account ≠ 6#8) (wrongObject : Value.rawTag account ≠ 64#8) :
    rejectionCharges (.cleanBadDebt opening decoder obj small) caller account =
      some [opening, decoder, obj, small] := by
  simp [rejectionCharges, address, wrong_u64_tag wrongSmall wrongObject]

theorem force_socialize_wrong_account (opening decoder obj small trap : UInt64)
    (caller account : BitVec 64)
    (wrongSmall : Value.rawTag account ≠ 6#8) (wrongObject : Value.rawTag account ≠ 64#8) :
    rejectionCharges (.forceSocializeBadDebt opening decoder obj small trap) caller account =
      some [opening, decoder, obj, small, trap] := by
  simp [rejectionCharges, wrong_u64_tag wrongSmall wrongObject]

def runRejected (entry : CheckedPrefix) (caller account : BitVec 64) (counter : Fuel)
    (frame : Frame) : Option (Result (Except Trap Unit × Frame)) :=
  (rejectionCharges entry caller account).map fun charges =>
    nativePrefix (fun next => (.error .unreachable, next)) counter
      (charges.map fun amount => ⟨.consume, amount⟩) frame

/-- Interpret the complete charge sequence for a rejected prefix through the
translated Wasmi counter. The Host sees no import before either terminal trap. -/
theorem rejected_prefix_rolls_back (route : CheckedPrefix) (caller account : BitVec 64)
    (charges : List UInt64) (selected : rejectionCharges route caller account = some charges)
    (counter : Fuel) (frame : Frame) (schedule : Budget.Schedule)
    (entry : GuestLedger.State) (memory : UInt64) :
    let (result, fuel) := NativeSupplyFrameMemory.runFuelBlocks (budgetCounters counter)
      (charges.map fun amount => ⟨.consume, amount⟩)
    let (settlement, reached, _) := Budget.settleWasmiFuel schedule frame.meter fuel
    let error := match settlement with
      | .error failure => PoolSupplyHost.budgetError failure
      | .ok () => match result with
        | .ok () => .hostError 1 6
        | .error () => .hostError 7 5
    (runRejected route caller account counter frame).map
      (fun call => Aeneas.Std.bind call (fun result => .ok (finishCall schedule entry memory result))) =
      some (.ok (.error error, entry, PoolSupplyHost.refundMeter reached memory)) := by
  simp only [runRejected, selected, Option.map_some, native_prefix_projects, bind_ok]
  unfold beforeImport
  rcases blocks : NativeSupplyFrameMemory.runFuelBlocks (budgetCounters counter)
    (charges.map fun amount => ⟨.consume, amount⟩) with ⟨status, fuel⟩
  rcases settled : Budget.settleWasmiFuel schedule frame.meter fuel with ⟨outcome, reached, remaining⟩
  cases status <;> cases outcome <;> simp [finishCall, settled]

end LendingVerification.ControllerCompiledEntry
