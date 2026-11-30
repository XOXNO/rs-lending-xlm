import AppVersionRelease

open SorobanLean.Host SorobanLean.Wasm

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected pinned Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok loaded := Contract.load bytes 28 | throw (IO.userError "invalid artifact")
  unless LendingController.AppVersionRelease.controllerAppVersionReleaseChecked (LinkedLedger.Artifact.ofLoaded loaded) do
    throw (IO.userError "AppVersion release evidence premises differ")
  IO.println "Pinned Controller release AppVersion prerequisites passed."
