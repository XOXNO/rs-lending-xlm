import Lake
open Lake DSL

package lending_supply

require soroban_lean from git
  (get_config? sorobanLeanGit |>.getD "") @ "f62585d57df6cbf07199c68aa279d592192e7a92"

@[default_target]
lean_lib LendingSupply where
  roots := #[`ReceiptSubtraction, `BalanceRequest, `TransferRequest, `SacSupply,
    `ReceiptEncoding, `SupplyReceiptComposition, `PoolSupplyDispatch, `OwnerStorage, `OwnerOfEntry]

lean_lib LendingWithdraw where
  roots := #[`PoolRequest, `PoolDispatch]
