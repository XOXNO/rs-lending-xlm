import ReceiptEncoding

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controllerPath] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile controllerPath
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingSupply.ReceiptEncoding.controllerReceiptEncoderChecked controller.core do
    throw (IO.userError "Controller receipt encoder differs from the checked release shape")
  IO.println "Controller receipt encoder and i128 object import match."
