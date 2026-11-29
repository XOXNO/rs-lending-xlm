import PauseReader
import PauseKeyVector

open SorobanLean.Wasm
open LendingController

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless PauseReader.controllerPauseReaderChecked controller.core do
    throw (IO.userError "Controller pause reader differs from release")
  unless PauseKeyVector.pauseLiteralChecked controller.core &&
      LendingSupply.BalanceRequest.controllerBalanceRequestsChecked controller.core &&
      LendingSupply.BalanceRequest.controllerBalanceVectorImportChecked controller.core do
    throw (IO.userError "Controller pause key literal or vector helper differs from release")
  IO.println "Controller pause reader, storage imports, key literal, and vector helper match."
