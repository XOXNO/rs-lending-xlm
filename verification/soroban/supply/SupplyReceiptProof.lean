import SacSupply
import SorobanLean.ProofAudit

namespace LendingSupply

open SorobanLean.Host SorobanLean.Wasm

/-- The linked SAC debit and credit determine the exact receipt that the
Controller writes to guest memory. The frame is at the checked arithmetic
following the two balance reads. The read results must match its saved words. -/
theorem supply_writes_linked_sac_receipt
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (callsChecked : controllerMeasurementChecked artifact.core = true)
    (arithmeticChecked : controllerReceiptArithmeticChecked artifact.core = true)
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (initial beforeTransfer beforePost final : GuestLedger.State)
    (token : Auth.ContractId) (payer issuer : SacClassic.AccountId) (pool : Auth.ContractId)
    (amount : BitVec 128) (asset : ContractId.Asset) (line : SacClassic.Trustline)
    (balance : SacContractBalance.BalanceValue)
    (readyBefore : sacChildReady registry ctx token initial)
    (readyTransfer : sacChildReady registry ctx token beforeTransfer)
    (readyAfter : sacChildReady registry ctx token beforePost)
    (sourceAuth : initial.signedAuthorization = none)
    (identified : SacMetadata.asset (sacContext ctx token).storage initial.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ payer)
    (trustline : initial.classic.trustlines asset payer = some line)
    (existing : SacContractBalance.read (sacContext ctx token).storage initial.store pool =
      .ok (some balance))
    (dispatch : VM.Host GuestLedger.State) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (input : ReceiptSubtraction.Input) (memory : MemoryState) (postHigh postLow : BitVec 64)
    (hostState : state.host = final) (visible : state.inst.memory = some memory)
    (loadedHigh : Memory.loadU 64 8 memory.bytes input.balancePtr 8 = .ok postHigh)
    (loadedLow : Memory.loadU 64 8 memory.bytes input.balancePtr 0 = .ok postLow)
    (bounds : input.resultPtr.toNat + 16 ≤ memory.bytes.size)
    (preRead : LinkedLedger.runChild registry ctx fuel (depth + 1) (sacBalanceRequest token pool) initial =
      (.ok (.int128 .signed (input.preHigh ++ input.preLow)), beforeTransfer))
    (transfer : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (sacSupplyRequest token payer pool amount) beforeTransfer = (.ok .void, beforePost))
    (postRead : LinkedLedger.runChild registry ctx fuel (depth + 1) (sacBalanceRequest token pool) beforePost =
      (.ok (.int128 .signed (postHigh ++ postLow)), final)) :
    let slot := (sacContext ctx token).storage.slot .persistent (SacContractBalance.key pool)
    let code := ReceiptSubtraction.calculation ++ .brIf 1 :: ReceiptSubtraction.writeback
    final.classic = initial.classic.putTrustline asset payer { line with balance := line.balance - amount.toInt } ∧
      (Storage.valueAt final.store slot).map (·.value) =
        some (SacContractBalance.encode { balance with amount := balance.amount + amount.toInt }) ∧
      ∃ rest middle written,
        Memory.store memory.bytes input.resultPtr 0 8 (amount.extractLsb' 0 64) = .ok middle ∧
        Memory.store middle input.resultPtr 8 8 (amount.extractLsb' 64 64) = .ok written ∧
        VM.Advances (VM.step artifact.core dispatch limits)
          (ReceiptSubtraction.frame state input.locals (code ++ rest))
          (ReceiptSubtraction.frame
            { state with «host» := final, inst := { state.inst with memory := some { memory with bytes := written } } }
            (input.afterCalculation postHigh postLow) rest) := by
  obtain ⟨receipt, debit, credit⟩ := linked_sac_measured_supply_receipt registry ctx fuel depth
    initial beforeTransfer beforePost final token payer issuer pool amount asset line balance _ _
    readyBefore readyTransfer readyAfter sourceAuth identified issued different trustline existing
    preRead transfer postRead
  obtain ⟨rest, middle, written, _, low, high, steps⟩ :=
    loaded_controller_writes_checked_receipt artifact callsChecked arithmeticChecked dispatch limits
      state input memory postHigh postLow amount visible loadedHigh loadedLow bounds receipt
  refine ⟨debit, credit, rest, middle, written, low, high, ?_⟩
  cases state
  subst final
  exact steps

#audit_soroban_theorem LendingSupply.supply_writes_linked_sac_receipt
#audit_soroban_theorem LendingSupply.loaded_controller_passes_receipt_to_pool_encoder

end LendingSupply
