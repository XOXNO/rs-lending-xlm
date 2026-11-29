import Lake
open Lake DSL

package lending_supply

require soroban_lean from git
  (get_config? sorobanLeanGit |>.getD "") @ "278bb0702438c400408e475e6376660e25638867"

@[default_target]
lean_lib LendingSupply where
  roots := #[`ReceiptSubtraction, `BalanceRequest, `TransferRequest, `SacSupply,
    `ReceiptEncoding, `SupplyReceiptComposition, `SupplyActionMap, `SupplyActionReturn,
    `SupplyEntryVector, `SupplyActionAppend, `ThreeWordCopy, `PoolSupplyDispatch, `OwnerStorage,
    `OwnerOfEntry]

lean_lib LendingWithdraw where
  roots := #[`PoolRequest, `PoolDispatch, `ResultGuard]

lean_lib LendingRepay where
  roots := #[`PoolRepayAmount]
