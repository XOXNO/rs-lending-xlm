import PoolBorrowOwner

def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected Pool Wasm path")
  LendingBorrow.PoolOwner.checkBorrowOwnerArtifact poolPath
