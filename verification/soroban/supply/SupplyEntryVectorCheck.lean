import SupplyActionAppend

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controllerPath] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile controllerPath
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingSupply.SupplyActionMap.controllerActionMapChecked controller.core &&
      LendingSupply.SupplyEntryVector.controllerSupplyEntryChecked controller.core &&
      LendingSupply.SupplyEntryVector.controllerSupplyEntryKeyChecked controller.core &&
      LendingSupply.SupplyActionAppend.controllerSupplyActionAppendChecked controller.core do
    throw (IO.userError "Controller supply entry wrapper, push_back import, or action descriptor differs")
  IO.println "Controller supply copy, entry wrapper, vector append, and action descriptor match."
