import SupplyAggregationInit

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Controller Wasm path")
  let .ok artifact := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "failed to load pinned Controller")
  unless LendingSupply.SupplyAggregationInit.checked artifact.core do
    throw (IO.userError "Controller supply aggregation initializers differ from the checked proof")
  IO.println "Controller supply aggregation vector and map initializers match."
