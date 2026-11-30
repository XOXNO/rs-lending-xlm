import SupplyAggregation

open SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingSupply.SupplyAggregation.controllerSupplyAggregationChecked controller.core do
    throw (IO.userError "Controller Supply authorization and nonempty batch path differ from release")
  unless LendingSupply.ContractError.failWrapperChecked LendingSupply.ContractError.controllerSite controller.core do
    throw (IO.userError "Controller failure wrapper differs from release")
  IO.println "Controller Supply aggregation handoff, nonempty batch guard and rejection wrapper match."
