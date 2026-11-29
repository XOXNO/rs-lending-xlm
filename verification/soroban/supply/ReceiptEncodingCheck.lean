import ReceiptEncoding

open SorobanLean.Wasm LendingSupply.ReceiptEncoding

private def checkEncoder (path label : String) (checked : Module → Bool) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError s!"invalid {label} Wasm")
  unless checked artifact.core do
    throw (IO.userError s!"{label} encoder differs from the checked release shape")
  IO.println s!"{label} encoder and i128 object import match."

def main : List String → IO Unit
  | [controllerPath] => checkEncoder controllerPath "Controller receipt" controllerReceiptEncoderChecked
  | [controllerPath, poolPath] => do
    checkEncoder controllerPath "Controller receipt" controllerReceiptEncoderChecked
    checkEncoder poolPath "Pool signed i128" poolSignedI128EncoderChecked
  | _ => throw (IO.userError "expected Controller Wasm path and optional Pool Wasm path")
