import PoolSupplyTypedRefinement

open SorobanLean.Host SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected pinned Pool Wasm path")
  let bytes ← IO.FS.readBinFile poolPath
  unless LinkedLedger.codeHash bytes ==
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "Pool Supply accounting release artifact hash mismatch")
  let .ok pool := Contract.load bytes 28
    | throw (IO.userError "invalid Pool Wasm")
  unless pool.interfaceVersion.protocol == 28 &&
      LendingVerification.PoolSupplyShares.releaseChecked pool.core &&
      LendingVerification.PoolSupplyCash.helpersChecked pool.core &&
      LendingVerification.PoolSupplyCash.cashSiteChecked pool.core do
    throw (IO.userError "Pool Supply accounting instructions differ from checked release")
  IO.println "Checked both Pool Supply share writes, the receipt and cash call sites, and the cash helper."
