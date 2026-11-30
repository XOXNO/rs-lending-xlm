import SpokeMap

def main (args : List String) : IO Unit := do
  let [controller] := args | throw (IO.userError "expected Controller Wasm path")
  LendingConfig.SpokeStorage.checkArtifact controller
  LendingConfig.SpokeMap.checkArtifact controller
