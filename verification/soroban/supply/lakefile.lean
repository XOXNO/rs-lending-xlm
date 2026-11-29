import Lake
open Lake DSL

package lending_supply

require soroban_lean from git
  (get_config? sorobanLeanGit |>.getD "") @ "e175fb5cf107e7dfa28f5fe075185f35955ec12e"

@[default_target]
lean_lib LendingSupply where
  roots := #[`ReceiptSubtraction, `SacSupply, `OwnerStorage]
