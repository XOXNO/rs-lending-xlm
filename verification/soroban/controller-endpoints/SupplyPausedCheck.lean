import SupplyPaused

open SorobanLean.Wasm
open SorobanLean.Host
open LendingController

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes == SupplyPaused.releasedControllerHash do
    throw (IO.userError "Controller Wasm does not match the v2.1.0 release hash")
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless SupplyPaused.controllerSupplyPausedChecked controller.core &&
      LendingVerification.AccountIdDecoder.inlineChecked controller.core &&
      LendingVerification.AccountIdDecoder.objectChecked controller.core do
    throw (IO.userError "Controller Supply paused path differs from the checked model")
  IO.println "Pinned Controller Supply paused proof inputs match."
