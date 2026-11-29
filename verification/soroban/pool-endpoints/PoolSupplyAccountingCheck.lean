import PoolSupplyCash

open SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected pinned Pool Wasm path")
  let .ok pool := Contract.load (← IO.FS.readBinFile poolPath) 28
    | throw (IO.userError "invalid Pool Wasm")
  unless LendingVerification.PoolSupplyShares.releaseChecked pool.core &&
      LendingVerification.PoolSupplyCash.helpersChecked pool.core &&
      LendingVerification.PoolSupplyCash.cashSiteChecked pool.core do
    throw (IO.userError "Pool Supply accounting instructions differ from checked release")
  IO.println "Checked both Pool Supply share writes, the receipt and cash call sites, and the cash helper."
