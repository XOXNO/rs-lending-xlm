import PoolU64Result

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Pool Wasm path")
  let bytes ← IO.FS.readBinFile (System.FilePath.mk path)
  let .ok artifact := Contract.load bytes 28
    | throw (IO.userError "Pool Wasm failed to load as Protocol 28")
  unless LendingVerification.PoolU64Result.checked artifact.core do
    throw (IO.userError "Pool U64 encoder differs from the checked proof")
  unless LendingVerification.PoolU64Result.objectChecked artifact.core do
    throw (IO.userError "Pool U64 object import differs from the checked proof")
  unless LendingVerification.PoolU64Result.callerChecked artifact.core do
    throw (IO.userError "Pool U64 encoder caller signature differs from the checked proof")
  IO.println "Pool U64 encoder call matches the audited inline and object proofs."
