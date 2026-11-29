import SupplyPause

open SorobanLean.Wasm
open LendingSupply

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless SupplyExport.controllerSupplyEntryChecked controller.core &&
      SupplyExport.controllerSupplyPauseEntryChecked controller.core &&
      SupplyPause.controllerSupplyPauseBranchChecked controller.core do
    throw (IO.userError "Controller Supply ABI, pause call, or rejection differs from release")
  IO.println "Controller Supply ABI, pause branch and rejection wrapper match."
