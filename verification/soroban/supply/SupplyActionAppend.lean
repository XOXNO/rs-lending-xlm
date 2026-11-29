import SupplyActionReturn
import SupplyEntryVector

namespace LendingSupply.SupplyActionAppend

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame

/-- The released descriptor points at six bytes below the descriptor itself. -/
def actionKeyLayout (memory : MemoryState) : Prop :=
  Memory.assembleLE (Memory.readBytes memory.bytes 20228 4) = 20220 ∧
  Memory.assembleLE (Memory.readBytes memory.bytes 20232 4) = 6 ∧
  BytesMemory.snapshot memory 20220 6 = "action".toUTF8

private theorem unchanged_slice
    (before after : Memory.LinearMemory) (limit pos count : Nat)
    (beforeSize : limit ≤ before.size) (afterSize : limit ≤ after.size)
    (within : pos + count ≤ limit) (stable : ∀ i, i < limit → after[i]? = before[i]?) :
    Memory.readBytes after pos count = Memory.readBytes before pos count := by
  have beforeFits : pos + count ≤ before.size := Nat.le_trans within beforeSize
  have afterFits : pos + count ≤ after.size := Nat.le_trans within afterSize
  apply List.ext_getElem?
  intro offset
  by_cases inside : offset < count
  · rw [Memory.readBytes_get afterFits inside, Memory.readBytes_get beforeFits inside]
    exact stable (pos + offset) (by omega)
  · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length afterFits]; omega),
      List.getElem?_eq_none (by rw [Memory.readBytes_length beforeFits]; omega)]

private theorem descriptor_survives
    (memory : MemoryState) (written : Memory.LinearMemory) (scratchStart : Nat)
    (layout : actionKeyLayout memory)
    (scratchAboveKey : 20236 ≤ scratchStart) (scratchInMemory : scratchStart ≤ memory.bytes.size)
    (unchangedSize : written.size = memory.bytes.size)
    (stable : ∀ i, i < scratchStart → written[i]? = memory.bytes[i]?) :
    SymbolCodec.readSliceDescriptor {memory with bytes := written} 20228 0 = .ok "action".toUTF8 := by
  let next : MemoryState := {memory with bytes := written}
  have nextFits : scratchStart ≤ written.size := by rwa [unchangedSize]
  have slice (start count : Nat) (fit : start + count ≤ scratchStart) :
      Memory.readBytes written start count = Memory.readBytes memory.bytes start count :=
    unchanged_slice memory.bytes written scratchStart start count scratchInMemory nextFits fit stable
  obtain ⟨pointer, length, payload⟩ := layout
  have samePayload : BytesMemory.snapshot next 20220 6 = "action".toUTF8 := by
    unfold BytesMemory.snapshot at payload ⊢
    change ByteArray.mk ((Memory.readBytes written 20220 6).map UInt8.ofBitVec).toArray = _
    rw [slice 20220 6 (by omega)]
    exact payload
  have descriptor := SymbolCodec.read_slice_descriptor_snapshot next 20228 0 20220 6
    (by decide) (by change 20236 ≤ written.size; omega)
    (by change Memory.assembleLE (Memory.readBytes written 20228 4) = _
        rw [slice 20228 4 (by omega)]; exact pointer)
    (by change Memory.assembleLE (Memory.readBytes written 20232 4) = _
        rw [slice 20232 4 (by omega)]; exact length)
    (by decide) (by change 20226 ≤ written.size; omega)
  simpa only [samePayload] using descriptor

def controllerSupplyActionAppendChecked (wasm : Module) : Bool :=
  SupplyActionReturn.controllerSupplyCallerContinuationChecked wasm SupplyEntryVector.entrySite

/-- From the typed action fields in helper 277, build the map, return it,
copy its handle and append the wrapped SupplyEntry in helper 275. The exact
old accumulator is preserved by the intermediate map allocation. -/
theorem loaded_supply_action_to_appended_entry {bytes : ByteArray}
    (controller : Contract.Loaded bytes protocol)
    (mapChecked : SupplyActionMap.controllerActionMapChecked controller.core = true)
    (siteChecked : SupplyActionMap.controllerActionMapSiteChecked controller.core = true)
    (returnChecked : SupplyActionReturn.controllerSupplyActionReturnChecked controller.core = true)
    (entryChecked : SupplyEntryVector.controllerSupplyEntryChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : VM.Frame) (ancestors : List VM.Frame)
    (memory : MemoryState) (base scratch valuesAt : BitVec 32)
    (receipt : BitVec 128) (asset position : RuntimeVal) (amountWire assetWire positionWire : Word)
    (vectorIndex : Nat) (previous : List GuestObjects.VectorEntry) (rest : List Instr)
    (visible : state.inst.memory = some memory)
    (labels : state.frame.labels = [⟨.block, none, [], SupplyActionReturn.serializerEnd⟩])
    (result : state.frame.result = none) (callers : state.callers = caller :: ancestors)
    (parentCode : caller.code = SupplyActionReturn.copyAction ++ SupplyEntryVector.entrySite ++ rest)
    (parentBase : caller.locals[5]? = some (.i32 base))
    (parentVector : caller.locals[12]? = some (.i64 (GuestObjects.reference vectorIndex 75)))
    (outputLocal : state.frame.locals[0]? = some (.i32 (base + 336)))
    (scratchLocal : state.frame.locals[2]? = some (.i32 scratch))
    (valuesLocal : state.frame.locals[3]? = some (.i32 valuesAt))
    (statusLocal : state.frame.locals[4]? = some (.i64 1))
    (keys : SupplyActionMap.actionKeys memory) (entryKey : actionKeyLayout memory)
    (separate : 20236 ≤ base.toNat + 328)
    (loaded : GuestValueMemory.readWords (some memory) valuesAt.toNat 3 = .ok [amountWire, assetWire, positionWire])
    (amount : GuestInt256.decode state.host.objects amountWire = .ok (.int128 .signed receipt))
    (hub : GuestInt256.decode state.host.objects assetWire = .ok asset)
    (pos : GuestInt256.decode state.host.objects positionWire = .ok position)
    (amountRef : SupplyActionMap.validReference state.host.objects amountWire)
    (assetRef : SupplyActionMap.validReference state.host.objects assetWire)
    (positionRef : SupplyActionMap.validReference state.host.objects positionWire)
    (oldVector : state.host.objects[vectorIndex]? = some (.vector previous))
    (localRoom : 4 ≤ limits.locals) (objectRoom : state.host.objects.size + 2 < 2^31)
    (lengthRoom : previous.length + 1 < 2^32)
    (bounds : base.toNat + 352 ≤ memory.bytes.size) (noWrap : base.toNat + 352 < 2^32) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    ∃ fn code index wire final,
      controller.core.functions[277 - controller.core.imports.size]? = some fn ∧
      .block none code ∈ fn.body ∧
      VM.Advances (VM.step controller.core frameHost limits)
        (frame state state.frame.locals (code.drop index)) final ∧
      final.frame = {caller with code := rest, locals := caller.locals.setIfInBounds 12 (.i64 wire)} ∧
      final.callers = ancestors ∧
      GuestInt256.decode final.host.objects wire =
        .ok (.vector (previous.map (·.value) ++
          [SupplyEntryVector.supplyEntryValue (SupplyActionMap.poolActionValue receipt asset position)])) := by
  dsimp only
  have room : state.host.objects.size < 2^31 := by omega
  obtain ⟨fn, code, index, actionWire, actionObjects, written, atEntry, found, within, prepared,
      returnedFrame, returnedCallers, returnedHost, allocated, returnedMemory, stored, sameSize,
      stable, actionDecoded⟩ :=
    SupplyActionReturn.loaded_serialize_and_copy_supply_action controller mapChecked siteChecked
      returnChecked ctx runChild limits state caller ancestors memory base scratch valuesAt receipt asset
      position amountWire assetWire positionWire (SupplyEntryVector.entrySite ++ rest) visible labels result
      callers parentCode parentBase outputLocal scratchLocal valuesLocal statusLocal keys loaded amount hub pos
      amountRef assetRef positionRef localRoom room bounds noWrap
  obtain ⟨wireExact, entries, tableExact⟩ := allocated
  have entryCode : atEntry.frame.code = SupplyEntryVector.entrySite ++ rest := by rw [returnedFrame]
  have entryStack : atEntry.frame.stack = caller.stack := by rw [returnedFrame]
  have entryVector : atEntry.frame.locals[12]? = some (.i64 (GuestObjects.reference vectorIndex 75)) := by
    rw [returnedFrame]
    exact parentVector
  have entryBase : atEntry.frame.locals[5]? = some (.i32 base) := by
    rw [returnedFrame]
    exact parentBase
  have preservesVector : atEntry.host.objects[vectorIndex]? = some (.vector previous) := by
    rw [returnedHost]
    change actionObjects[vectorIndex]? = _
    rw [tableExact]
    have old := Array.getElem?_eq_some_iff.mp oldVector
    exact (Array.getElem?_push_lt old.1).trans (congrArg some old.2)
  have valid : SupplyActionMap.validReference atEntry.host.objects actionWire := by
    intro _
    rw [returnedHost, wireExact]
    change ∃ object, GuestObjects.lookup actionObjects (GuestObjects.reference state.host.objects.size 76) = .ok object
    rw [tableExact]
    exact ⟨.map entries, GuestObjects.alloc_lookup state.host.objects (.map entries) room⟩
  have appendRoom : atEntry.host.objects.size + 1 < 2^31 := by
    rw [returnedHost]
    change actionObjects.size + 1 < 2^31
    simpa [tableExact, Nat.add_assoc] using objectRoom
  let appendMemory : MemoryState := {memory with bytes := written}
  have actionKey := descriptor_survives memory written (base.toNat + 328) entryKey separate
    (by omega) sameSize stable
  have copied : GuestValueMemory.readWords (some appendMemory) (base + 328).toNat 1 = .ok [actionWire] := by
    rw [returnedMemory] at stored
    exact stored
  obtain ⟨wire, objects, decoded, appended⟩ :=
    SupplyEntryVector.loaded_wrap_and_append_supply_entry_in_frame controller entryChecked mapChecked
      ctx runChild limits atEntry appendMemory base (SupplyActionMap.poolActionValue receipt asset position)
      actionWire vectorIndex previous rest caller.stack entryCode entryStack entryVector entryBase
      returnedMemory actionKey copied actionDecoded valid preservesVector localRoom appendRoom lengthRoom
  let final := frame {atEntry with «host» := {atEntry.host with objects}}
    (atEntry.frame.locals.setIfInBounds 12 (.i64 wire)) rest caller.stack
  refine ⟨fn, code, index, wire, final, found, within, prepared.trans appended, ?_, returnedCallers, decoded⟩
  simp only [final, ReceiptSubtraction.frame, returnedFrame]

end LendingSupply.SupplyActionAppend

#audit_soroban_theorem LendingSupply.SupplyActionAppend.loaded_supply_action_to_appended_entry
