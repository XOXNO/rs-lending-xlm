import MarketTtl
import ReservesHost

namespace LendingVerification.PoolMarketTtlLinked

open SorobanLean.Host SorobanLean.Wasm
open LendingVerification.PoolMarketTtl
open LendingVerification.PoolReserveHost

private def projected (state : GuestLedger.State) : GuestExecutableStorage.FrameStore :=
  GuestExecutableStorage.projectStorage state.contractTtl state.store

private theorem projected_ordinary (frame : GuestLedger.State)
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (ordinary : GuestExecutableStorage.refOfSlot slot = none) :
    projected frame slot = frame.store slot :=
  GuestExecutableStorage.storage_projection_ordinary _ _ _ ordinary

/-- Two ordered Host renewals of an admitted live Pool market change only the
two selected ordinary lifetimes. Objects, auth, classic state, and events
are unchanged, so neither call makes a new grant or emits an event. -/
theorem linked_market_renewal_exact {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (frame : GuestLedger.State) (memory : Option MemoryState)
    (market : RuntimeVal) (params state : GuestObjects.VectorEntry)
    (paramsWire stateWire : BitVec 64) (paramsPrior statePrior : UInt32)
    (paramsDecoded : GuestInt256.decode frame.objects paramsWire = .ok (paramsKey market))
    (stateDecoded : GuestInt256.decode frame.objects stateWire = .ok (stateKey market))
    (paramsAdmitted : GuestLedger.admissibleStorageKey (paramsKey market) = true)
    (stateAdmitted : GuestLedger.admissibleStorageKey (stateKey market) = true)
    (paramsAccess : Storage.enforce ctx.storage (ctx.storage.slot .persistent (paramsKey market)) .readOnly = .ok ())
    (stateAccess : Storage.enforce ctx.storage (ctx.storage.slot .persistent (stateKey market)) .readOnly = .ok ())
    (paramsPresent : frame.store (ctx.storage.slot .persistent (paramsKey market)) =
      some ⟨params, some paramsPrior⟩)
    (statePresent : frame.store (ctx.storage.slot .persistent (stateKey market)) =
      some ⟨state, some statePrior⟩)
    (paramsLive : ctx.time.sequence.toNat ≤ paramsPrior.toNat)
    (stateLive : ctx.time.sequence.toNat ≤ statePrior.toNat) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    let paramsSlot := ctx.storage.slot .persistent (paramsKey market)
    let stateSlot := ctx.storage.slot .persistent (stateKey market)
    ∃ intermediate final,
      linkedHost ttlImport (ttlInput paramsWire threshold bump) memory frame =
        ⟨.ok (some (.i64 Value.fromVoid)), memory, intermediate⟩ ∧
      linkedHost ttlImport (ttlInput stateWire threshold bump) memory intermediate =
        ⟨.ok (some (.i64 Value.fromVoid)), memory, final⟩ ∧
      final.store paramsSlot = some ⟨params, some (renewedLifetime ctx.time paramsPrior)⟩ ∧
      final.store stateSlot = some ⟨state, some (renewedLifetime ctx.time statePrior)⟩ ∧
      (∀ slot, slot ≠ paramsSlot → slot ≠ stateSlot → GuestExecutableStorage.refOfSlot slot = none →
        final.store slot = frame.store slot) ∧
      final.objects = frame.objects ∧ final.auth = frame.auth ∧ final.classic = frame.classic ∧
      final.events = frame.events := by
  dsimp only
  have visible := (loaded_market_renewal_import pool shape).2.2.2
  let paramsSlot := ctx.storage.slot .persistent (paramsKey market)
  let stateSlot := ctx.storage.slot .persistent (stateKey market)
  let afterParams := Storage.updateSlot (projected frame) paramsSlot
    (some ⟨params, some (renewedLifetime ctx.time paramsPrior)⟩)
  let mid := { frame with
    store := afterParams
    contractTtl := GuestExecutableStorage.projectReferences afterParams frame.contractTtl }
  let afterState := Storage.updateSlot (projected mid) stateSlot
    (some ⟨state, some (renewedLifetime ctx.time statePrior)⟩)
  let final := { mid with
    store := afterState
    contractTtl := GuestExecutableStorage.projectReferences afterState mid.contractTtl }
  have distinct : stateSlot ≠ paramsSlot := state_params_distinct ctx.storage market
  have atParams : projected frame paramsSlot = some ⟨params, some paramsPrior⟩ :=
    (projected_ordinary frame paramsSlot rfl).trans paramsPresent
  have atState : projected mid stateSlot = some ⟨state, some statePrior⟩ := by
    rw [projected_ordinary mid stateSlot rfl]
    change Storage.updateSlot (projected frame) paramsSlot _ stateSlot = _
    rw [Storage.update_slot_other _ _ _ _ distinct]
    exact (projected_ordinary frame stateSlot rfl).trans statePresent
  have paramsRenewed : storageResult ctx frame (paramsKey market) threshold bump = .ok afterParams :=
    renew_one_exact _ _ _ _ _ _ paramsAccess atParams paramsLive
  have stateRenewed : storageResult ctx mid (stateKey market) threshold bump = .ok afterState :=
    renew_one_exact _ _ _ _ _ _ stateAccess atState stateLive
  refine ⟨mid, final, ?_, ?_, ?_, ?_, ?_, rfl, rfl, rfl, rfl⟩
  · rw [persistent_ttl_host_reply _ _ _ _ _ _ _ _ _ visible paramsDecoded paramsAdmitted, paramsRenewed]
    rfl
  · rw [persistent_ttl_host_reply pool.core ctx nested mid memory (stateKey market) stateWire threshold bump visible stateDecoded stateAdmitted, stateRenewed]
    rfl
  · change Storage.updateSlot (projected mid) stateSlot _ paramsSlot = _
    rw [Storage.update_slot_other _ _ _ _ distinct.symm, projected_ordinary mid paramsSlot rfl]
    exact Storage.update_slot_same _ _ _
  · exact Storage.update_slot_same _ _ _
  · intro slot notParams notState ordinary
    change Storage.updateSlot (projected mid) stateSlot _ slot = _
    rw [Storage.update_slot_other _ _ _ _ notState, projected_ordinary mid slot ordinary]
    change Storage.updateSlot (projected frame) paramsSlot _ slot = _
    rw [Storage.update_slot_other _ _ _ _ notParams]
    exact projected_ordinary frame slot ordinary

end LendingVerification.PoolMarketTtlLinked

#audit_soroban_theorem LendingVerification.PoolMarketTtlLinked.linked_market_renewal_exact
