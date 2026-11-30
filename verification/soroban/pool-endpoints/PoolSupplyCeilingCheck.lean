import PoolSupplyCeiling

open SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected pinned Pool Wasm path")
  let .ok pool := Contract.load (← IO.FS.readBinFile poolPath) 28
    | throw (IO.userError "invalid Pool Wasm")
  unless LendingVerification.PoolSupplyCeiling.guardChecked pool.core &&
      LendingVerification.PoolSupplyCeiling.supplySiteChecked pool.core do
    throw (IO.userError "Pool market entry ceiling guard differs from checked release")
  IO.println "Checked the Pool market entry ceiling guard, its comparator, and its exact error wrapper."
