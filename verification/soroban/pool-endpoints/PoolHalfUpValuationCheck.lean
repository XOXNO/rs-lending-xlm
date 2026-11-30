import PoolHalfUpExecution

open SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected pinned Pool Wasm path")
  let .ok pool := Contract.load (← IO.FS.readBinFile poolPath) 28
    | throw (IO.userError "invalid Pool Wasm")
  unless LendingVerification.PoolHalfUp.valuationChecked pool.core &&
      LendingVerification.PoolHalfUp.executionChecked pool.core do
    throw (IO.userError "Pool valuation adapter differs from checked release")
  IO.println "Checked the Pool valuation adapter, its input limbs, RAY denominator, option-return instructions, and wide arithmetic import bindings."
