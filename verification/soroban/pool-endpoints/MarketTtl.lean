import SorobanLean.ProofAudit

namespace LendingVerification.PoolMarketTtl

open SorobanLean.Host SorobanLean.Wasm

abbrev Store := Storage.State Auth.ContractId RuntimeVal RuntimeVal
abbrev Context := Storage.Context Auth.ContractId RuntimeVal

def paramsKey (market : RuntimeVal) : RuntimeVal :=
  .vector [.symbol "Params".toUTF8, market]

def stateKey (market : RuntimeVal) : RuntimeVal :=
  .vector [.symbol "State".toUTF8, market]

def threshold : UInt32 := 518400

def bump : UInt32 := 3110400

def deadline (time : Storage.LedgerTime) : UInt32 :=
  UInt32.ofNat (min (time.sequence.toNat + bump.toNat) time.maxLiveUntil.toNat)

def renewedLifetime (time : Storage.LedgerTime) (prior : UInt32) : UInt32 :=
  if prior.toNat - time.sequence.toNat ≤ threshold.toNat ∧ prior.toNat < (deadline time).toNat then
    deadline time
  else prior

private def renewOne (ctx : Context) (store : Store) (time : Storage.LedgerTime)
    (key : RuntimeVal) : Except Storage.Error Store :=
  Storage.extendContractDataTtl ctx store time .persistent key threshold bump

/-- Storage projection of the two market lifetime operations, in call order. -/
def renew (ctx : Context) (store : Store) (time : Storage.LedgerTime)
    (market : RuntimeVal) : Except Storage.Error Store := do
  let withParams ← renewOne ctx store time (paramsKey market)
  renewOne ctx withParams time (stateKey market)

private theorem renew_one_exact (ctx : Context) (store : Store) (time : Storage.LedgerTime)
    (key value : RuntimeVal) (prior : UInt32)
    (access : Storage.enforce ctx (ctx.slot .persistent key) .readOnly = .ok ())
    (present : store (ctx.slot .persistent key) = some ⟨value, some prior⟩)
    (live : time.sequence.toNat ≤ prior.toNat) :
    renewOne ctx store time key =
      .ok (Storage.updateSlot store (ctx.slot .persistent key) (some ⟨value, some (renewedLifetime time prior)⟩)) := by
  have prepared : Storage.prepareTtl ctx store time (ctx.slot .persistent key) bump =
      .ok ⟨value, prior⟩ := by
    have durable : (ctx.slot .persistent key).durability ≠ .temporary := by
      change Storage.Durability.persistent ≠ .temporary
      decide
    simp [Storage.prepareTtl, access, present, Nat.not_lt.mpr live, durable]
  have unchanged :
      Storage.updateSlot store (ctx.slot .persistent key) (some ⟨value, some prior⟩) = store := by
    funext slot
    by_cases same : slot = ctx.slot .persistent key
    · simpa [same] using present.symm
    · exact Storage.update_slot_other _ _ _ _ same
  unfold renewOne
  rw [Storage.extend_contract_data_ttl_spec]
  simp only [reduceCtorEq, ite_false, show ¬ bump.toNat < threshold.toNat by decide,
    prepared, Except.map, Storage.TtlEntry.remaining, renewedLifetime]
  have deadlineShape :
      UInt32.ofNat (min (time.sequence.toNat + bump.toNat) time.maxLiveUntil.toNat) = deadline time := rfl
  rw [deadlineShape]
  by_cases eligible : prior.toNat - time.sequence.toNat ≤ threshold.toNat
  · by_cases increases : prior.toNat < (deadline time).toNat
    · simp [eligible, increases, Storage.applyTtl]
    · simp [eligible, increases, Storage.applyTtl, unchanged]
  · simp [eligible, unchanged]

/-- On admitted live market keys, both TTL calls preserve their exact values and
change only their own lifetimes, independently capped at the ledger maximum. -/
theorem market_renewal_exact (ctx : Context) (store : Store) (time : Storage.LedgerTime)
    (market params state : RuntimeVal) (priorParams priorState : UInt32)
    (paramsAccess : Storage.enforce ctx (ctx.slot .persistent (paramsKey market)) .readOnly = .ok ())
    (stateAccess : Storage.enforce ctx (ctx.slot .persistent (stateKey market)) .readOnly = .ok ())
    (paramsPresent : store (ctx.slot .persistent (paramsKey market)) = some ⟨params, some priorParams⟩)
    (statePresent : store (ctx.slot .persistent (stateKey market)) = some ⟨state, some priorState⟩)
    (paramsLive : time.sequence.toNat ≤ priorParams.toNat)
    (stateLive : time.sequence.toNat ≤ priorState.toNat) :
    renew ctx store time market = .ok
      (Storage.updateSlot
        (Storage.updateSlot store (ctx.slot .persistent (paramsKey market))
          (some ⟨params, some (renewedLifetime time priorParams)⟩))
        (ctx.slot .persistent (stateKey market))
        (some ⟨state, some (renewedLifetime time priorState)⟩)) := by
  have distinct : ctx.slot .persistent (stateKey market) ≠ ctx.slot .persistent (paramsKey market) := by
    intro same
    have keys := congrArg Storage.Slot.key same
    have different : "State".toUTF8 ≠ "Params".toUTF8 := by decide
    simp [Storage.Context.slot, stateKey, paramsKey] at keys
    exact different keys
  unfold renew
  rw [renew_one_exact _ _ _ _ _ _ paramsAccess paramsPresent paramsLive]
  change renewOne ctx _ time (stateKey market) = _
  apply renew_one_exact _ _ _ _ _ _ stateAccess _ stateLive
  rw [Storage.update_slot_other _ _ _ _ distinct]
  exact statePresent

private def definedBody (wasm : Module) (index : Nat) : Option (List Instr) := do
  guard (wasm.imports.size ≤ index)
  return (← wasm.functions[index - wasm.imports.size]?).body

private def calls (index : Nat) (instructions : List Instr) : Nat :=
  (instructions.filter fun
    | .call target => target == index
    | _ => false).length

private def renewalWires (wasm : Module) : Option (BitVec 64 × BitVec 64 × BitVec 64) := do
  let entry ← wasm.exports.find? (fun entry => entry.name == "get_reserves" && entry.kind == .func)
  let entryCode ← definedBody wasm entry.index
  let renewCode ← definedBody wasm 49
  guard (calls 49 entryCode = 1 ∧ calls 43 renewCode = 2)
  guard (wasm.imports[0]? = some ⟨"l", "7", 15⟩)
  let [.localGet 0, .call 44, .const (.i64 durability), .const (.i64 minimum),
    .const (.i64 target), .call 0, .drop] ← definedBody wasm 43 | none
  return (durability, minimum, target)

private def expectedWires : BitVec 64 × BitVec 64 × BitVec 64 :=
  (GuestStorage.encodeDurability .persistent,
    Value.fromU32 threshold.toBitVec, Value.fromU32 bump.toBitVec)

def checked (wasm : Module) : Bool :=
  decide (renewalWires wasm = some expectedWires)

/-- The checked reserve path invokes the helper twice and its import operands
are the persistent durability and the threshold and target used above. -/
theorem loaded_market_renewal_wires {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) :
    renewalWires pool.core = some
      (GuestStorage.encodeDurability .persistent,
        Value.fromU32 threshold.toBitVec, Value.fromU32 bump.toBitVec) :=
  of_decide_eq_true shape

end LendingVerification.PoolMarketTtl

#audit_soroban_theorem LendingVerification.PoolMarketTtl.market_renewal_exact
#audit_soroban_theorem LendingVerification.PoolMarketTtl.loaded_market_renewal_wires

open SorobanLean.Wasm in
def main : List String → IO Unit
  | [path] => do
    let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
      | throw (IO.userError "invalid Pool Wasm")
    unless LendingVerification.PoolMarketTtl.checked pool.core do
      throw (IO.userError "Pool reserve TTL helper or import operands changed")
    IO.println "Pool reserve TTL call sites and persistent TTL import operands match."
  | _ => throw (IO.userError "expected Pool Wasm path")
