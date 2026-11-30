import TotalSupplyReturn

open SorobanLean.Host SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Position NFT Wasm path")
  let path := System.FilePath.mk path
  let directory := path.parent.getD "."
  let inputs := [directory / "controller.wasm", directory / "pool.wasm", path,
    directory / "price_aggregator.wasm"]
  let bytes ← inputs.mapM IO.FS.readBinFile
  let .ok registry := LinkedArtifact.loadRegistry bytes 28
    | throw (IO.userError "invalid Protocol 28 lending release registry")
  unless LendingPositionNft.TotalSupplyRelease.registryChecked registry do
    throw (IO.userError "Position NFT total_supply release evidence premises differ")
  IO.println "Pinned Position NFT total_supply prerequisites passed."
