import PoolFlashMinimum

open SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [path] := args
    | throw (IO.userError "expected the pinned Pool Wasm path")
  let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "unable to load the pinned Pool Wasm")
  unless LendingVerification.PoolFlashMinimum.checked pool.core do
    throw (IO.userError "Pool flash fee wrapper differs from the checked proof")
  unless LendingVerification.PoolFlashMinimum.roundingHandoffChecked pool.core do
    throw (IO.userError "Pool flash rounding handoff differs from the checked proof")
  IO.println "Pool flash fee wrapper matches the exact wide-division caller and minimum suffix."
