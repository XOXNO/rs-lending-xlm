import SwapGuard

open SorobanLean.Host in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes ==
      0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b do
    throw (IO.userError "Controller Wasm differs from the v2.1.0 SHA-256 pin")
  LendingStrategy.SwapGuard.checkSwapGuardFile path
