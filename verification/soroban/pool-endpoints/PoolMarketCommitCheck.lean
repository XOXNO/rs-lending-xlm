import PoolMarketCommit
open SorobanLean.Host SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the pinned Pool Wasm path")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes =
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "market commit release artifact hash mismatch")
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless artifact.interfaceVersion.protocol == 28 &&
      LendingVerification.PoolMarketCommit.putSiteChecked artifact.core do
    throw (IO.userError "Pool f52 persistent market-state write differs")
  IO.println "Pool f52 persistent market-state write matches."
