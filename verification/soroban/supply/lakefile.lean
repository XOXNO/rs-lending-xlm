import Lake
open Lake DSL

package lending_supply

require soroban_lean from git
  (get_config? sorobanLeanGit |>.getD "") @ "ea92e51df52c69f62843b8eb7db30478891b2ab5"

@[default_target]
lean_lib LendingSupply where
  roots := #[`ReceiptSubtraction, `BalanceRequest, `TransferRequest, `SacSupply,
    `PoolSupplyDispatch, `OwnerStorage, `OwnerOfEntry]
