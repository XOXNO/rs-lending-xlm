import PoolDispatch

def main (args : List String) : IO Unit := do
  let [controller, pool] := args | throw (IO.userError "expected Controller and Pool Wasm paths")
  LendingWithdraw.checkPoolRequestFiles controller pool
  LendingWithdraw.checkPoolDispatchFiles controller pool
