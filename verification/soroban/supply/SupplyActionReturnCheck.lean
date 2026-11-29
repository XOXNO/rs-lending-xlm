import SupplyActionReturn

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controllerPath] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile controllerPath
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingSupply.SupplyActionReturn.controllerSupplyActionReturnChecked controller.core do
    throw (IO.userError "Controller supply action return or caller copy differs")
  IO.println "Controller supply action return, success guard, and caller copy match."
