import DeploymentCreation

open SorobanLean.Host SorobanLean.Wasm
open LendingPriceAggregator.DeploymentCreation

set_option maxRecDepth 12000
set_option maxHeartbeats 0

private def source : BitVec 256 := 0x4848484848484848484848484848484848484848484848484848484848484848
private def owner : BitVec 256 := 0x4949494949494949494949494949494949494949494949494949494949494949
private def salt : BitVec 256 := 0x3333333333333333333333333333333333333333333333333333333333333333
private def deployedId : Auth.ContractId :=
  0x8876201d575eae782bab68dd257c53080d1fbf5cec40bd3c591f7dbb356f7633
private def minimum : UInt32 := 109
private def maximum : UInt32 := 3_110_499

private def ctx (priceHash : ContractTtl.Hash) : GuestLedger.Context := {
  storage := ⟨deployedId, fun _ => none, minimum, minimum⟩
  time := ⟨100, maximum⟩
  source
  ttlContext := ⟨(), fun slot =>
    if slot = ContractTtl.slot (.instance deployedId) then some .readWrite
    else if slot = ContractTtl.slot (.code priceHash) then some .readOnly else none,
    minimum, minimum⟩
  ledgerInfo := some {
    protocolVersion := 28, sequence := 100, timestamp := 1000,
    networkId := Vector.replicate 32 0, maxEntryTtl := 3_110_400 }
}

private def predeployment (priceHash : ContractTtl.Hash) : GuestLedger.LedgerState := {
  store := fun _ => none
  contractTtl := Storage.updateSlot (fun _ => none) (ContractTtl.slot (.code priceHash))
    (some ⟨.wasmCode, some minimum⟩)
}

private def ownerSlot : Storage.Slot Auth.ContractId RuntimeVal :=
  ⟨deployedId, .instance, .vector [.symbol "Owner".toUTF8]⟩

private def verify (label : String) (condition : Prop) [Decidable condition] : IO Unit :=
  unless condition do throw (IO.userError label)

private def checkpoint (registry : LinkedLedger.Registry 28) (price : LinkedLedger.Artifact 28) :
    IO Unit := do
  let ledger := predeployment price.hash
  let invoke := LinkedLedger.runHostFunction registry (ctx price.hash) 400000 32
  let valid := request source salt price (.account owner)
  let malformed := { valid with constructorArgs := [.u32 7] }
  let withGrant := fun creation => LinkedLedger.HostFunction.createContractV2 creation
    [sourceGrant creation source]
  let (denied, afterDenial) := Transaction.step invoke ledger (.createContractV2 valid [])
  let .error trap := denied | throw (IO.userError "creation without a grant was admitted")
  verify "creation without grant must reject first" (trap = .hostError 9 6)
  let (failed, afterFailure) := Transaction.step invoke ledger (withGrant malformed)
  let .error trap := failed | throw (IO.userError "wrong owner wire was admitted")
  verify "wrong owner wire must reject" (trap = .hostError 2 6)
  for after in [afterDenial, afterFailure] do
    verify "failed deployment must leave instance absent"
      ((after.contractTtl (ContractTtl.slot (.instance deployedId))).isNone = true)
    verify "failed deployment must leave owner absent" ((after.store ownerSlot).isNone = true)
    verify "failed deployment must restore code TTL"
      (Storage.ttlAt after.contractTtl (ContractTtl.slot (.code price.hash)) = some minimum)
  match invoke afterFailure (withGrant valid) with
  | .error trap => throw (IO.userError s!"deployment rejected: {repr trap}")
  | .ok (invocation, after) =>
    verify "deployment returned the derived contract address" (invocation.value = .contractAddress deployedId)
    let ownership : GuestEvents.Buffer :=
      #[⟨deployedId, [.symbol "ownership_transfer_completed".toUTF8],
        .map [(.symbol "new_owner".toUTF8, .address owner)], false⟩]
    verify "expected one exact ownership event" (invocation.events = ownership)
    verify "expected the exact instance owner"
      (after.store ownerSlot = some ⟨.address owner, none⟩)
    verify "expected the released executable and renewed instance TTL"
      (after.contractTtl (ContractTtl.slot (.instance deployedId)) =
        some ⟨.instance (.wasm price.hash), some maximum⟩)
    verify "expected the uploaded code TTL to renew"
      (after.contractTtl (ContractTtl.slot (.code price.hash)) =
        some ⟨.wasmCode, some maximum⟩)
    IO.println "Linked deployment checked owner slot, ownership event, execution hash, and both TTLs."

def main (args : List String) : IO Unit := do
  let [_, _, _, _] := args | throw (IO.userError "expected the four release Wasm paths")
  let bytes ← args.mapM (IO.FS.readBinFile ∘ System.FilePath.mk)
  let .ok [controller, pool, nft, price] := LinkedArtifact.loadRegistry bytes 28
    | throw (IO.userError "could not load the linked release registry")
  checkpoint [controller, pool, nft, price] price
