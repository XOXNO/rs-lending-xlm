import FlashOngoingReject

open SorobanLean.Host SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected pinned v2.1.0 Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes ==
      0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b do
    throw (IO.userError "Controller Wasm differs from the v2.1.0 SHA-256 pin")
  let .ok loaded := Contract.load bytes 28
    | throw (IO.userError "invalid Protocol 28 Controller Wasm")
  unless LendingController.FlashOngoingReject.controllerFlashOngoingRejectChecked
      loaded.core do
    throw (IO.userError
      "Controller FlashLoanOngoing reader, true branch, or error wrapper differs from v2.1.0")
  IO.println "Pinned Controller FlashLoanOngoing rejection instructions match."
