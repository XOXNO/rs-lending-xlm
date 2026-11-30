import ControllerRepayEntry

open SorobanLean.Host SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes ==
      0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b do
    throw (IO.userError "Controller Wasm differs from the v2.1.0 SHA-256 pin")
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless controller.interfaceVersion.protocol == 28 &&
      LendingRepay.ControllerEntry.controllerRepayEntryChecked controller.core &&
      LendingVerification.AccountIdDecoder.objectChecked controller.core do
    throw (IO.userError "Controller repay entry or shared account decoder differs from the checked release")
  unless LendingRepay.ControllerEntry.controllerRepayAuthorizationChecked controller.core do
    throw (IO.userError "Controller repay authorization helper or import differs from the checked release")
  IO.println "Controller repay entry, account decoder, and linked authorization shapes match."
