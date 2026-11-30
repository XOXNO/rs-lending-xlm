import PoolRepayRefund
import PoolPayout

open SorobanLean.Wasm SorobanLean.Host in
def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected Pool Wasm path")
  let bytes ← IO.FS.readBinFile poolPath
  unless LinkedLedger.codeHash bytes ==
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "Pool Wasm differs from the v2.1.0 SHA-256 pin")
  let .ok pool := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless LendingRepay.poolRepaySitesChecked pool.core do
    throw (IO.userError "Pool repay owner gate or refund call site differs from the checked release")
  unless pool.interfaceVersion.protocol == 28 do
    throw (IO.userError "unexpected guest protocol for Pool repay")
  LendingVerification.PoolPayout.checkHelpers pool.core
  IO.println "Pool repay owner gate, refund call site, and token transfer helpers match."
