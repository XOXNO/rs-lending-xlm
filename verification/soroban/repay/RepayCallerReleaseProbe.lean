import RepayCallerRelease

open SorobanLean.Host SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok loaded := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingRepay.CallerRelease.checked (LinkedLedger.Artifact.ofLoaded loaded) do
    throw (IO.userError "Controller repay entry, authorization, or public Wasm admission differs from the pinned release")
  IO.println "Pinned Controller repay public caller authorization prerequisites passed."
