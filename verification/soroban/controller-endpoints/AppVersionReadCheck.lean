import AppVersionEndpoint

open SorobanLean.Host SorobanLean.Wasm LendingController in
/-- Checks the actual artifact bytes and runs a bounded linked instance
    replay as an independent check of the complete key-builder path. -/
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let releaseHash : ContractTtl.Hash := 0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b
  unless LinkedLedger.codeHash bytes == releaseHash do
    throw (IO.userError "Controller Wasm does not match the v2.1.0 release hash")
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingController.AppVersionRead.controllerAppVersionReadChecked artifact.core do
    throw (IO.userError "Controller get_app_version instructions or ABI differ")
  unless LendingController.AppVersionKey.controllerAppVersionKeyChecked artifact.core &&
      PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.core &&
      SupplyFlashSymbol.controllerFlashSymbolChecked artifact.core &&
      SupplyFlashRecord.controllerFlashRecordChecked artifact.core &&
      LendingSupply.BalanceRequest.controllerBalanceRequestsChecked artifact.core &&
      LendingSupply.BalanceRequest.controllerBalanceVectorImportChecked artifact.core do
    throw (IO.userError "Controller AppVersion key or shared constructors differ")
  let .ok inst := VM.instantiate artifact.core | throw (IO.userError "Controller instantiation failed")
  let some memory := inst.memory | throw (IO.userError "Controller instance has no linear memory")
  unless (Memory.loadU 32 4 memory.bytes 16776 0).toOption == some 6 &&
      (SymbolCodec.newFromLinearMemory inst.memory 18029 10).toOption == some "AppVersion".toUTF8 do
    throw (IO.userError "AppVersion descriptor or literal differs")
  let contractId : Auth.ContractId :=
    0x2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a
  let ctx : GuestLedger.Context := {
    storage := ⟨contractId, fun _ => none, 0, 0⟩
    source := 0x4848484848484848484848484848484848484848484848484848484848484848
    ttlContext := ⟨(), fun _ => some .readOnly, 0, 0⟩ }
  let codeSlot := ContractTtl.slot (.code releaseHash)
  let instanceSlot := ContractTtl.slot (.instance contractId)
  let references : ContractTtl.State :=
    Storage.updateSlot
      (Storage.updateSlot (fun _ => none) codeSlot (some ⟨.wasmCode, some 100⟩))
      instanceSlot (some ⟨.instance (.wasm releaseHash), some 100⟩)
  let request : GuestLedger.Request := ⟨"get_app_version", [], []⟩
  let slot := ctx.storage.slot .instance LendingController.AppVersionRead.key
  let registry : LinkedLedger.Registry 28 := [LinkedLedger.Artifact.ofLoaded artifact]
  for version in [none, some (0#32), some (31#32), some (4294967295#32)] do
    let store : GuestLedger.Store := fun candidate =>
      if candidate = slot then version.map (fun num => ⟨.u32 num, none⟩) else none
    let initial : GuestLedger.LedgerState := { store, contractTtl := references }
    let .ok (receipt, final) := LinkedLedger.runExport registry ctx 5000 1 initial request
      | throw (IO.userError "AppVersion public replay trapped")
    unless receipt.value == .u32 (version.getD 1) && receipt.events.isEmpty &&
        final.store slot == store slot && final.contractTtl codeSlot == references codeSlot &&
        final.contractTtl instanceSlot == references instanceSlot do
      throw (IO.userError "AppVersion return, events, or ledger effects differ")
  IO.println "Pinned Controller AppVersion shape and linked absent and stored replays passed."
