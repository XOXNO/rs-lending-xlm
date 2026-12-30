import SorobanLean.OpenZeppelin.FungibleVault

open SorobanLean.OpenZeppelin.FungibleVault

-- Reproducible cross-checks of the Rust arithmetic, including wide products.
def main : IO Unit := do
  IO.println "["
  for (a, s, offset, amount, shares) in ([
      (0, 0, 6, 1, 1000000),
      (1, 0, 6, 10000000, 5000000000000),
      (269999999, 270000027806891, 6, 1000000, 1000000000000),
      (260000000, 250481694605080, 6, 999999, 250000000000000),
      (123456789, 23456789100000, 10, 12345, 99887766),
      (2^95, 2^110, 10, 2^75, 2^91)
    ] : List (Int × Int × Nat × Int × Int)) do
    for fee in ([0, 1, 100] : List Int) do
      let gross := mulDivCeilNonneg amount 10000 (10000 - fee)
      let payout := previewRedeem a s offset shares
      let net := payout - mulDivCeilNonneg payout fee 10000
      let dep := previewDeposit a s offset amount
      let mint := previewMint a s offset shares
      let withdraw := previewWithdraw a s offset gross
      IO.println s!"({a}, {s}, {offset}, {amount}, {shares}, {fee}, {dep}, {mint}, {withdraw}, {net}),"
  IO.println "]"
