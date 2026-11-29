import PoolRepayRefund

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
  unless LendingRepay.poolRepayZeroRefundChecked pool.core do
    throw (IO.userError "Pool repay refund helpers differ from the checked release")
  unless LendingRepay.poolRepayTransferChecked pool.core do
    throw (IO.userError "Pool repay transfer wrapper differs from the checked release")
  unless LendingRepay.poolRepayVectorChecked pool.core do
    throw (IO.userError "Pool repay refund vector helper differs from the checked release")
  unless LendingRepay.poolRepayCopyChecked pool.core do
    throw (IO.userError "Pool repay refund copy loop differs from the checked release")
  unless LendingRepay.Amount.poolRepayAmountChecked pool.core do
    throw (IO.userError "Pool f133 amount wrapper or f87 encoder differs from the checked release")
  unless LendingRepay.Amount.poolRepaySourcesChecked pool.core do
    throw (IO.userError "Pool f58 refund argument sources differ from the checked release")
  unless pool.interfaceVersion.protocol == 28 && LendingRepay.poolRepayOuterCopyChecked pool.core do
    throw (IO.userError "Pool f58 scratch initializer or guest protocol differs from the checked release")
  unless LendingRepay.poolRepayReturnChecked pool.core do
    throw (IO.userError "Pool f58 scratch release differs from the checked release")
  unless LendingRepay.poolRepayPositiveRefundChecked pool.core do
    throw (IO.userError "Pool f57 refund guard or current-address import differs from the checked release")
  IO.println "Pool repay owner gate, refund call site, and token transfer helpers match."
