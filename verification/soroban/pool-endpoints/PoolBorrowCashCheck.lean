import PoolBorrowCash
import PoolBorrowDebt

open SorobanLean.Host SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the pinned Pool Wasm path")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes =
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "Pool Borrow release artifact hash mismatch")
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless artifact.interfaceVersion.protocol == 28 &&
      LendingBorrow.PoolBorrowCash.checked artifact.core &&
      LendingWithdraw.PoolWithdrawDebit.helpersChecked artifact.core do
    throw (IO.userError "Pool Borrow f109/f53/f51 continuation differs from the checked release")
  unless LendingBorrow.PoolBorrowDebt.checked artifact.core &&
      LendingVerification.PoolSupplyShares.adderChecked artifact.core do
    throw (IO.userError "Pool Borrow f109 debt writes or entry-ceiling handoff differs from the checked release")
  IO.println "Pool Borrow debt writes, cash debit, and cache-commit handoffs match."
