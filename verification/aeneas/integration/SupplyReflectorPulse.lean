import SupplyPriceAggregator

namespace LendingVerification.SupplyReflectorPulse

open Aeneas.Std SorobanLean.Host
open SupplyPriceAggregator (LinkedCall PriceRoutePreserves)

/-- The registry identifies deployments of Reflector Pulse revision
b006d297ac1a11dbf97de5f74b9e45dac1acb14a. Resolving a deployment to this
source revision is a premise of this storage projection. -/
abbrev PulseRegistry := BitVec 256 → Option GuestLedger.Context

private def setting
    (ctx : GuestLedger.Context) (state : GuestLedger.State) (key : String) : Option RuntimeVal :=
  Storage.valueAt (GuestLedger.commitStorageFrame state.store)
    (ctx.storage.slot .instance (.string key.toUTF8))

/-- The arithmetic body from Aeneas's translation of
`PriceOracleContractBase::resolution`, parameterized over its getter. -/
def resolutionSeconds (milliseconds : U32) : Result U32 := milliseconds / 1000#u32

theorem resolution_seconds_value (milliseconds : U32) :
    ∃ seconds, resolutionSeconds milliseconds = .ok seconds ∧
      seconds.val = milliseconds.val / 1000 := by
  exact UScalar.div_spec milliseconds (y := 1000#u32) (by decide)

private def readResolution (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    Option RuntimeVal := do
  let some (.u32 milliseconds) := setting ctx state "resolution" | none
  let .ok seconds := (resolutionSeconds ⟨milliseconds⟩).match | none
  return .u32 seconds.bv

private def readLastTimestamp (ctx : GuestLedger.Context) (state : GuestLedger.State) : Option (BitVec 64) :=
  match setting ctx state "last_timestamp" with
  | none => some 0
  | some (.u64 milliseconds) => some milliseconds
  | _ => none

def isPulseAsset : RuntimeVal → Bool
  | .vector [.symbol kind, .address _] | .vector [.symbol kind, .contractAddress _] =>
    kind == "Stellar".toUTF8
  | .vector [.symbol kind, .symbol bytes] =>
    kind == "Other".toUTF8 && (SymbolCodec.validateObject bytes).isOk
  | _ => false

/-- Pulse quotes its base in itself when the configured power fits i128. -/
private def readBaseSpot (ctx : GuestLedger.Context) (state : GuestLedger.State) (asset : RuntimeVal) :
    Option RuntimeVal := do
  if !isPulseAsset asset then none else
    let base ← setting ctx state "base_asset"
    if base ≠ asset then none else
      let some (.u32 decimals) := setting ctx state "decimals" | none
      if 38 < decimals.toNat then none else
        let timestamp ← readLastTimestamp ctx state
        return .map [(.symbol "price".toUTF8, .int128 .signed (BitVec.ofNat 128 (10 ^ decimals.toNat))),
          (.symbol "timestamp".toUTF8, .u64 (BitVec.ofNat 64 (timestamp.toNat / 1000)))]

private def readOnlyReply (pulseAt : PulseRegistry) (request : GuestCall.Request) (state : GuestLedger.State) :
    Option RuntimeVal := do
  let ctx ← pulseAt request.contractId
  if ctx.contractId ≠ request.contractId then none else
    match request.functionName, request.args with
    | "resolution", [] => readResolution ctx state
    | "lastprice", [asset] => readBaseSpot ctx state asset
    | _, _ => none

/-- Project the source-backed resolution and base spot branches when their
typed settings are available. Other invocations use the linked provider. -/
def linkPulseReads (pulseAt : PulseRegistry) (fallback : LinkedCall) : LinkedCall :=
  fun request before =>
    match readOnlyReply pulseAt request before with
    | some value => .ok (value, before)
    | none => fallback request before

theorem pulse_resolution_uses_ledger {pulseAt fallback request before ctx milliseconds}
    (registered : pulseAt request.contractId = some ctx)
    (sameContract : ctx.contractId = request.contractId)
    (selected : request.functionName = "resolution") (noArgs : request.args = [])
    (stored : Storage.valueAt (GuestLedger.commitStorageFrame before.store)
      (ctx.storage.slot .instance (.string "resolution".toUTF8)) = some (.u32 milliseconds)) :
    ∃ seconds, seconds.toNat = milliseconds.toNat / 1000 ∧
      linkPulseReads pulseAt fallback request before = .ok (.u32 seconds, before) := by
  obtain ⟨seconds, divided, value⟩ := resolution_seconds_value ⟨milliseconds⟩
  refine ⟨seconds.bv, value, ?_⟩
  simp at stored
  simp [linkPulseReads, readOnlyReply, readResolution, setting, registered, sameContract, selected, noArgs,
    stored, divided, Bind.bind, Option.bind, Pure.pure]

theorem pulse_base_spot_uses_ledger {pulseAt fallback request before ctx asset decimals milliseconds}
    (registered : pulseAt request.contractId = some ctx)
    (sameContract : ctx.contractId = request.contractId)
    (selected : request.functionName = "lastprice") (arguments : request.args = [asset])
    (validAsset : isPulseAsset asset = true)
    (base : Storage.valueAt (GuestLedger.commitStorageFrame before.store)
      (ctx.storage.slot .instance (.string "base_asset".toUTF8)) = some asset)
    (scale : Storage.valueAt (GuestLedger.commitStorageFrame before.store)
      (ctx.storage.slot .instance (.string "decimals".toUTF8)) = some (.u32 decimals))
    (fits : decimals.toNat ≤ 38)
    (latest : Storage.valueAt (GuestLedger.commitStorageFrame before.store)
      (ctx.storage.slot .instance (.string "last_timestamp".toUTF8)) = some (.u64 milliseconds)) :
    linkPulseReads pulseAt fallback request before =
      .ok (.map [(.symbol "price".toUTF8, .int128 .signed (BitVec.ofNat 128 (10 ^ decimals.toNat))),
        (.symbol "timestamp".toUTF8, .u64 (BitVec.ofNat 64 (milliseconds.toNat / 1000)))], before) := by
  simp at base scale latest
  simp [linkPulseReads, readOnlyReply, readBaseSpot, readLastTimestamp, setting, registered, sameContract, selected,
    arguments, validAsset, base, scale, Nat.not_lt_of_ge fits, latest, Bind.bind, Option.bind, Pure.pure]

/-- Configured Pulse reads preserve any reflexive ledger relation.
Fallback invocations remain governed by their own frame theorem. -/
theorem linked_pulse_reads_preserve {pulseAt fallback relation}
    (refl : ∀ state, relation state state)
    (fallbackFrame : PriceRoutePreserves fallback relation) :
    PriceRoutePreserves (linkPulseReads pulseAt fallback) relation := by
  intro request before value after method ran
  unfold linkPulseReads at ran
  split at ran
  · cases ran
    exact refl _
  · exact fallbackFrame _ _ _ _ method ran

end LendingVerification.SupplyReflectorPulse
