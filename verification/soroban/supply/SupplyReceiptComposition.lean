import SacSupply
import ReceiptEncoding

namespace LendingSupply

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

/-- The checked Controller serializer reads both saved receipt limbs, calls the
signed i128 encoder, and resumes with the exact receipt Val in its result slot.
The caller supplies the serializer frame after scratch allocation and proves
that the saved receipt bytes survived the intervening Controller execution. -/
theorem loaded_controller_encodes_saved_pool_receipt
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (readChecked : controllerPoolAmountChecked controller.core = true)
    (encoderChecked : ReceiptEncoding.controllerReceiptEncoderChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (encoderMemory : MemoryState)
    (base scratch result : BitVec 32) (receipt : BitVec 128)
    (original middle saved : Memory.LinearMemory)
    (visible : state.inst.memory = some encoderMemory)
    (noWrap : base.toNat + 288 ≤ 2^32)
    (bounds : base.toNat + 288 ≤ original.size)
    (encoderBounds : base.toNat + 288 ≤ encoderMemory.bytes.size)
    (resultBounds : (scratch + 8).toNat + 16 ≤ encoderMemory.bytes.size)
    (localRoom : 3 ≤ limits.locals)
    (objectRoom : state.host.objects.size < 2^31)
    (low : Memory.store original (base + 272) 0 8 (receipt.extractLsb' 0 64) = .ok middle)
    (high : Memory.store middle (base + 272) 8 8 (receipt.extractLsb' 64 64) = .ok saved)
    (preserved : ∀ index, base.toNat + 272 ≤ index → index < base.toNat + 288 →
      encoderMemory.bytes[index]? = saved[index]?) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    ∃ rest wire objects written final,
      VM.Advances (VM.step controller.core frameHost limits)
        (ReceiptSubtraction.frame state (ReceiptSubtraction.poolEncoderLocals result (base + 256) scratch)
          (ReceiptSubtraction.poolReadAmount ++ .call 136 :: rest)) final ∧
      final.frame.code = rest ∧ final.frame.stack = [] ∧
      final.host = {state.host with objects} ∧
      final.inst = {state.inst with memory := some {encoderMemory with bytes := written}} ∧
      Memory.loadU 64 8 written (scratch + 8) 0 = .ok 0 ∧
      Memory.loadU 64 8 written (scratch + 8) 8 = .ok wire ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed receipt) := by
  dsimp only
  let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
  obtain ⟨rest, atEncoder, _, read, code, stack, encoderInst, encoderHost⟩ :=
    loaded_controller_passes_receipt_to_pool_encoder controller readChecked frameHost limits state
      base scratch result receipt original middle saved encoderMemory visible noWrap bounds encoderBounds
      low high preserved
  have memoryVisible : atEncoder.inst.memory = some encoderMemory := by rw [encoderInst, visible]
  have encoderRoom : atEncoder.host.objects.size < 2^31 := by rwa [encoderHost]
  obtain ⟨wire, objects, written, decoded, status, amount, encoded⟩ :=
    ReceiptEncoding.loaded_receipt_call controller encoderChecked ctx runChild limits atEncoder
      encoderMemory (scratch + 8) (receipt.extractLsb' 64 64) (receipt.extractLsb' 0 64) []
      rest code stack memoryVisible resultBounds localRoom (fun _ => encoderRoom)
  let final := ReceiptSubtraction.frame
    { atEncoder with
      «host» := {atEncoder.host with objects}
      inst := {atEncoder.inst with memory := some {encoderMemory with bytes := written}} }
    atEncoder.frame.locals rest []
  refine ⟨rest, wire, objects, written, final, read.trans encoded, rfl, rfl, ?_, ?_, status, amount, ?_⟩
  · change { atEncoder.host with objects } = { state.host with objects }
    rw [encoderHost]
  · simp only [final, ReceiptSubtraction.frame, encoderInst]
  · rw [BitVec.extractLsb'_append_extractLsb'] at decoded
    exact decoded

end LendingSupply

#audit_soroban_theorem LendingSupply.loaded_controller_encodes_saved_pool_receipt
