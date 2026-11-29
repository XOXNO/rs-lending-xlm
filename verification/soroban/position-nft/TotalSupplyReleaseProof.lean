import TotalSupplyReleaseSpec

namespace LendingPositionNft.TotalSupplyReleaseProof

open SorobanLean.Host
open TotalSupplyRelease

private theorem exact_checked_registry (registry : LinkedLedger.Registry 28)
    (exactBytes : registry.map LinkedLedger.Artifact.bytes =
      [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
        LendingRelease.priceAggregator])
    (checked : registryChecked registry = true) :
    ∃ nft : LinkedLedger.Artifact 28, nft.bytes = LendingRelease.positionNft ∧
      artifactChecked nft = true ∧ registry.find? (·.hash == releaseHash) = some nft := by
  match registry with
  | controller :: pool :: nft :: rest =>
    simp only [registryChecked, Bool.and_eq_true] at checked
    obtain ⟨⟨controllerHash, poolHash⟩, accepted⟩ := checked
    simp only [List.map_cons, List.cons.injEq] at exactBytes
    have first : (controller.hash == releaseHash) = false := by
      simpa only [bne, Bool.not_eq_true'] using controllerHash
    have second : (pool.hash == releaseHash) = false := by
      simpa only [bne, Bool.not_eq_true'] using poolHash
    refine ⟨nft, exactBytes.2.2.1, accepted, ?_⟩
    simp [List.find?, first, second, checked_release_hash nft accepted]
  | [] | [_] | [_, _] => simp [registryChecked] at checked

theorem absent_returns_zero : TotalSupplyReleaseSpec.absent_returns_zero := by
  intro registry exactBytes checked ctx fuel childDepth ledger grants admitted stored
  obtain ⟨artifact, _, accepted, hit⟩ := exact_checked_registry registry exactBytes checked
  obtain ⟨instanceAccess, codeAccess, instanceDeadline, codeDeadline, instanceStored, codeStored⟩ := admitted
  exact pinned_total_supply registry ctx fuel childDepth ledger grants artifact accepted hit
    instanceAccess codeAccess instanceDeadline codeDeadline instanceStored codeStored none stored

theorem present_returns_stored_supply : TotalSupplyReleaseSpec.present_returns_stored_supply := by
  intro registry exactBytes checked ctx fuel childDepth ledger grants supply deadline admitted stored
  obtain ⟨artifact, _, accepted, hit⟩ := exact_checked_registry registry exactBytes checked
  obtain ⟨instanceAccess, codeAccess, instanceDeadline, codeDeadline, instanceStored, codeStored⟩ := admitted
  exact pinned_total_supply registry ctx fuel childDepth ledger grants artifact accepted hit
    instanceAccess codeAccess instanceDeadline codeDeadline instanceStored codeStored (some (supply, deadline)) stored

end LendingPositionNft.TotalSupplyReleaseProof

#audit_soroban_theorem LendingPositionNft.TotalSupplyReleaseProof.absent_returns_zero
#audit_soroban_theorem LendingPositionNft.TotalSupplyReleaseProof.present_returns_stored_supply
