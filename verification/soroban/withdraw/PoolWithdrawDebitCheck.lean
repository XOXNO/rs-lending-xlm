import PoolWithdrawDebit

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the pinned Pool Wasm path")
  LendingWithdraw.PoolWithdrawDebit.checkRelease path
