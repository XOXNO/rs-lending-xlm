import LossAllocationDispatch
import LossAllocationArithmetic

open SorobanLean.Host SorobanLean.Wasm
open LendingVerification

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the pinned Pool Wasm path")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes =
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "Pool loss-allocation release hash mismatch")
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless artifact.interfaceVersion.protocol == 28 do
    throw (IO.userError "Pool loss-allocation protocol mismatch")
  unless LossAllocationDispatch.poolLossAllocationDispatchChecked artifact.core do
    throw (IO.userError "Pool seize_positions loss dispatch differs")
  IO.println "PASS Pool seize_positions f162 dispatch for both loss-allocation modes"
  unless LossAllocationArithmetic.poolLossAllocationArithmeticChecked artifact.core do
    throw (IO.userError "Pool seize_positions guarded arithmetic differs")
  IO.println "PASS Pool guarded arithmetic bodies f63, f64, and f66"
