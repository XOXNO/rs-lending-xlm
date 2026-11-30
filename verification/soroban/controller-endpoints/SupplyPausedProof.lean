import SupplyPausedSpec

namespace LendingController.SupplyPausedProof

open SorobanLean.Host
open LendingSupply

theorem controller_paused : SupplyPausedSpec.controller_paused := by
  intro registry _ artifact _ _ pin checked ctx fuel depth ledger request initial args inst name
    prepared resolved linked initialized abi room caller account spoke assets source deadline canonical stored
  have decodable : SupplyExport.DecodableAccountId artifact.loaded.core initial.objects args.account := by
    rcases account with ⟨inline, wire⟩ | ⟨value, objects, tag, read⟩
    · exact .inline inline wire
    · exact .object value objects tag read
  exact (SupplyPaused.linked_supply_paused registry ctx fuel depth ledger request artifact initial args inst
    name pin checked prepared resolved linked initialized abi room caller decodable spoke assets source deadline
    canonical stored).2

end LendingController.SupplyPausedProof
