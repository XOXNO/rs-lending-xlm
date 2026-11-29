import SorobanLean.Host.LinkedArtifact

namespace LendingControllerArtifact

open SorobanLean.Host SorobanLean.Wasm

/-- Load only the exact v2.1.0 Controller artifact accepted by the proof draft. -/
def load (args : List String) : IO (LinkedLedger.Artifact 28) := do
  let [path] := args | throw (IO.userError "expected pinned v2.1.0 Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes ==
      0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b do
    throw (IO.userError "Controller Wasm differs from the v2.1.0 SHA-256 pin")
  let .ok loaded := Contract.load bytes 28
    | throw (IO.userError "invalid Protocol 28 Controller Wasm")
  unless loaded.interfaceVersion.protocol == 28 do
    throw (IO.userError "Controller Wasm guest protocol differs from Protocol 28")
  return LinkedLedger.Artifact.ofLoaded loaded

end LendingControllerArtifact
