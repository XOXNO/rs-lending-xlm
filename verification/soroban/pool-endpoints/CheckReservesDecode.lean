import ReservesTypedUnpack

open SorobanLean.Wasm

def main : List String → IO Unit
  | [path] => do
    let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
      | throw (IO.userError "invalid Pool Wasm")
    unless LendingVerification.PoolReservesRead.checked pool.core do
      throw (IO.userError "Pool reserve live-state read changed")
    unless LendingVerification.PoolReservesUnpack.checked pool.core do
      throw (IO.userError "Pool reserve state fields or unpack call changed")
    IO.println "Pool reserve persistent read, state descriptors, and sparse unpack call match."
  | _ => throw (IO.userError "expected Pool Wasm path")
