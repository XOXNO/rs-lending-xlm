import Lake
open Lake DSL

package lending_supply

require soroban_lean from git
  (get_config? sorobanLeanGit |>.getD "") @ "42216e6299e73025fd02d7e89123e7f4e747f3d9"

@[default_target]
lean_lib LendingSupply where
  roots := #[`ReceiptSubtraction, `BalanceRequest, `TransferRequest, `SacSupply,
    `ReceiptEncoding, `SupplyReceiptComposition, `SupplyActionMap, `SupplyActionReturn,
    `SupplyEntryVector, `SupplyActionAppend, `ThreeWordCopy, `PoolSupplyDispatch, `OwnerStorage,
    `OwnerOfEntry]

lean_lib LendingWithdraw where
  roots := #[`PoolRequest, `PoolDispatch]
