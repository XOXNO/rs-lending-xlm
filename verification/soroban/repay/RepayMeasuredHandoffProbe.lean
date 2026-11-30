import RepayMeasuredHandoff

open SorobanLean.Host SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controller] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile controller
  unless LinkedLedger.codeHash bytes ==
      0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b do
    throw (IO.userError "Controller Wasm differs from the v2.1.0 SHA-256 pin")
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless artifact.interfaceVersion.protocol == 28 do
    throw (IO.userError "Controller Wasm guest protocol differs")
  unless LendingRepay.MeasuredHandoff.checked artifact.core &&
      LendingRepay.MeasuredHandoff.measurementReturnChecked artifact.core do
    throw (IO.userError "Controller repay measurement/serialization call site differs")
  unless LendingSupply.ReceiptEncoding.controllerReceiptEncoderChecked artifact.core do
    throw (IO.userError "Controller signed receipt encoder differs")
  IO.println "Pinned Controller Repay measurement/serialization handoff matches."
