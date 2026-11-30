import FlashPositionMinimum

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the pinned Controller Wasm path")
  LendingStrategy.FlashPositionMinimum.checkRelease path
