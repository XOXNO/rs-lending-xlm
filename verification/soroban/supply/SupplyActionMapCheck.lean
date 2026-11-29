import SupplyActionMap

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controllerPath] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile controllerPath
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingSupply.SupplyActionMap.controllerActionMapChecked controller.core &&
      LendingSupply.SupplyActionMap.controllerActionMapSiteChecked controller.core &&
      LendingSupply.SupplyActionMap.controllerActionMapKeysChecked controller.core do
    throw (IO.userError "Controller supply action map helper, call site, or key descriptors differ")
  IO.println "Controller supply action-map constructor, call site, and key descriptors match."
