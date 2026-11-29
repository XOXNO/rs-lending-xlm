import PoolSupplyShares
import PoolSupplyCash
import SupplyRefinement

/-!
Typed adapters for partial linked-Wasm Pool Supply backend seams.

The raw VM witnesses remain inside the seam premises.  The share and cash
facts begin at different internal continuations and do not prove one common
function execution.  Every declaration in this module earns zero function-
refinement and zero endpoint credit.
-/

namespace LendingVerification.PoolSupplyPartialSeams

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open LendingVerification.SupplyRefinement

private abbrev Word := PoolSupplyShares.Word
/-- Premises for one exact released-Pool share seam, existentially hiding
layout details from the public seam theorem. -/
def ShareSeamPremises {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (delta : SupplyShareDelta) : Prop :=
  ∃ (_ctx : GuestLedger.Context) (_nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (base : BitVec 32)
    (positionHigh positionLow totalHigh totalLow mintedHigh mintedLow : Word)
    (memory : MemoryState) (_saved : List SorobanLean.Wasm.Value),
    PoolSupplyShares.adderChecked artifact.core = true ∧
    PoolSupplyShares.shareSitesChecked artifact.core = true ∧
    PoolSupplyShares.ShareOperands state.frame.locals base
      positionHigh positionLow mintedHigh mintedLow ∧
    state.inst.memory = some memory ∧
    base.toNat + 368 ≤ memory.bytes.size ∧
    base.toNat + 368 < 2^32 ∧
    Memory.loadU 64 8 memory.bytes base 352 = .ok totalLow ∧
    Memory.loadU 64 8 memory.bytes base 360 = .ok totalHigh ∧
    5 ≤ limits.locals ∧
    (positionHigh ++ positionLow).saddOverflow (mintedHigh ++ mintedLow) = false ∧
    (totalHigh ++ totalLow).saddOverflow (mintedHigh ++ mintedLow) = false ∧
    delta = {
      positionBefore := (positionHigh ++ positionLow).toInt
      minted := (mintedHigh ++ mintedLow).toInt
      positionAfter := ((positionHigh ++ positionLow) + (mintedHigh ++ mintedLow)).toInt
      suppliedBefore := (totalHigh ++ totalLow).toInt
      suppliedAfter := ((totalHigh ++ totalLow) + (mintedHigh ++ mintedLow)).toInt }

/-- An exact released-Pool cash execution, likewise hiding its VM layout. -/
def CashSeamPremises {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (delta : SupplyCashDelta) : Prop :=
  ∃ (_ctx : GuestLedger.Context) (_nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word)
    (memory : MemoryState) (_saved : List SorobanLean.Wasm.Value),
    PoolSupplyCash.helpersChecked artifact.core = true ∧
    PoolSupplyCash.cashSiteChecked artifact.core = true ∧
    state.frame.locals[3]? = some (.i32 ptr) ∧
    state.frame.locals[15]? = some (.i64 amountLow) ∧
    state.frame.locals[13]? = some (.i64 amountHigh) ∧
    5 ≤ limits.locals ∧
    state.inst.memory = some memory ∧
    ptr.toNat + 112 ≤ memory.bytes.size ∧
    Memory.loadU 64 8 memory.bytes ptr 96 = .ok cashLow ∧
    Memory.loadU 64 8 memory.bytes ptr 104 = .ok cashHigh ∧
    0 ≤ (amountHigh ++ amountLow).toInt ∧
    (cashHigh ++ cashLow).saddOverflow (amountHigh ++ amountLow) = false ∧
    delta = {
      cashBefore := (cashHigh ++ cashLow).toInt
      receipt := (amountHigh ++ amountLow).toInt
      cashAfter := ((cashHigh ++ cashLow) + (amountHigh ++ amountLow)).toInt }

/-- The hidden released-Pool share run implies the domain share equations. -/
theorem partial_share_seam_exact {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (delta : SupplyShareDelta)
    (run : ShareSeamPremises artifact delta) : PartialShareSeam delta := by
  obtain ⟨ctx, nested, limits, state, base, positionHigh, positionLow, totalHigh,
    totalLow, mintedHigh, mintedLow, memory, saved, adder, sites, inputs, visible,
    memoryBounds, pointerBounds, totalReadLow, totalReadHigh, capacity, positionFits,
    totalFits, rfl⟩ := run
  obtain ⟨_, _, _, _, _, _, _, _, positionExact, totalExact, _⟩ :=
    PoolSupplyShares.loaded_supply_writes_exact_share_deltas artifact adder sites ctx nested
      limits state base positionHigh positionLow totalHigh totalLow mintedHigh mintedLow
      inputs memory visible memoryBounds pointerBounds totalReadLow totalReadHigh capacity
      positionFits totalFits saved
  exact ⟨⟨positionExact, totalExact⟩⟩

/-- The hidden released-Pool cash run implies the domain cash equation. -/
theorem partial_cash_seam_exact {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (delta : SupplyCashDelta)
    (run : CashSeamPremises artifact delta) : PartialCashSeam delta := by
  obtain ⟨ctx, nested, limits, state, ptr, cashHigh, cashLow, amountHigh, amountLow,
    memory, saved, helpers, site, cashPointer, receiptLow, receiptHigh, capacity,
    visible, bounds, readLo, readHi, nonnegative, fits, rfl⟩ := run
  obtain ⟨_, _, _, _, _, _, _, _, deltaExact, _, _⟩ :=
    PoolSupplyCash.loaded_supply_loop_credits_exact_cash artifact helpers site ctx nested limits
      state ptr cashHigh cashLow amountHigh amountLow cashPointer receiptLow receiptHigh saved
      capacity memory visible bounds readLo readHi nonnegative fits
  exact ⟨deltaExact⟩

/-- Package the two independently witnessed equations without claiming a
common VM execution.  In particular this is not refinement evidence. -/
theorem independent_partial_accounting_seams {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (shares : SupplyShareDelta) (cash : SupplyCashDelta)
    (shareRun : ShareSeamPremises artifact shares)
    (cashRun : CashSeamPremises artifact cash) :
    PartialAccountingSeams shares cash :=
  ⟨partial_share_seam_exact artifact shares shareRun,
    partial_cash_seam_exact artifact cash cashRun⟩

theorem zero_refinement_and_endpoint_credit :
    refinementCredit = 0 ∧ endpointCredit = 0 :=
  partial_seams_have_zero_credit

end LendingVerification.PoolSupplyPartialSeams

#audit_soroban_theorem LendingVerification.PoolSupplyPartialSeams.partial_share_seam_exact
#audit_soroban_theorem LendingVerification.PoolSupplyPartialSeams.partial_cash_seam_exact
#audit_soroban_theorem LendingVerification.PoolSupplyPartialSeams.independent_partial_accounting_seams
#audit_soroban_theorem LendingVerification.PoolSupplyPartialSeams.zero_refinement_and_endpoint_credit
