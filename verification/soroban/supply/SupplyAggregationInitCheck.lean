import SupplyPaymentTuple

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Controller Wasm path")
  let .ok artifact := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "failed to load pinned Controller")
  unless LendingSupply.SupplyAggregationInit.checked artifact.core do
    throw (IO.userError "Controller supply aggregation initializers differ from the checked proof")
  unless LendingSupply.SupplyCursor.checked artifact.core do
    throw (IO.userError "Controller Supply payment cursor or first-payment call differs from the checked proof")
  unless LendingSupply.SupplyPaymentIterator.checked artifact.core do
    throw (IO.userError "Controller Supply payment iterator or vector read differs from the checked proof")
  unless LendingSupply.SupplyPaymentTuple.checked artifact.core do
    throw (IO.userError "Controller Supply payment tuple unpacker differs from the checked proof")
  IO.println "Controller Supply accumulator initializers, payment iterator, and tuple unpacker match."
