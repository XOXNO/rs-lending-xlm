import AppVersionRead

open SorobanLean.Host SorobanLean.Wasm in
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
  let .ok inst := VM.instantiate artifact.core | throw (IO.userError "Controller instantiation failed")
  let some memory := inst.memory | throw (IO.userError "Controller instance has no linear memory")
  unless (Memory.loadU 32 4 memory.bytes 16776 0).toOption == some 6 &&
      (SymbolCodec.newFromLinearMemory inst.memory 18029 10).toOption == some "AppVersion".toUTF8 do
    throw (IO.userError "AppVersion descriptor or literal differs")
  let ctx : GuestLedger.Context := {
    storage := ⟨0, fun _ => none, 0, 0⟩
    source := 0}
  let request : GuestLedger.Request := ⟨"get_app_version", [], []⟩
  let slot := ctx.storage.slot .instance LendingController.AppVersionRead.key
  let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx (LinkedLedger.runChild (protocol := 28) [] ctx 5000 1)
  for version in [none, some (0#32), some (31#32), some (4294967295#32)] do
    let store : GuestLedger.Store := fun candidate =>
      if candidate = slot then version.map (fun num => ⟨.u32 num, none⟩) else none
    let .ok (argv, initial) := GuestLedger.prepare ctx store request
      | throw (IO.userError "AppVersion invocation preparation failed")
    let (result, updated) := VM.runExportOnInstance artifact.core inst callback initial request.functionName argv 5000
    let .ok returned := result | throw (IO.userError s!"AppVersion replay trapped: {repr result}")
    let .ok (receipt, final) := GuestLedger.finishInvocation returned updated
      | throw (IO.userError "AppVersion return did not decode")
    unless receipt.value == .u32 (version.getD 1) &&
        receipt.events.isEmpty && final.store slot == store slot do
      throw (IO.userError "AppVersion return, events, or stored value differ")
  IO.println "Pinned Controller AppVersion shape and linked absent and stored replays passed."
