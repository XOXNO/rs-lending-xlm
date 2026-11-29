import RepaySacBalanceFinish

open SorobanLean.Host SorobanLean.Wasm
open LendingRepay.SacCalls

private def probe : IO Unit := do
  let some path ← IO.getEnv "LENDING_REPAY_CONTROLLER_WASM" |
    throw (IO.userError "LENDING_REPAY_CONTROLLER_WASM is required")
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes == 0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b do
    throw (IO.userError "Controller Wasm differs from v2.1.0 SHA-256 pin")
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  let core := artifact.core
  unless artifact.interfaceVersion.protocol == 28 && checked core && balanceEntryChecked core &&
      balanceBridgeChecked core && LendingRepay.SacBalanceDecoder.wholeChecked core &&
      LendingSupply.controllerSacImportChecked core &&
      core.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0) do
    throw (IO.userError "Repay native balance bytecode disagrees with the checked ABI and bodies")
  IO.println "Pinned Protocol 28 Controller f213/f76/f95/f225/f183 and SAC imports match."

#eval probe
