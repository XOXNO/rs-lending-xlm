import SorobanLean.ProofAudit

namespace LendingVerification.PoolReserveHost

open SorobanLean.Host SorobanLean.Wasm

-- The pinned foundation exposes validated puts and permissive extensions as
-- theorem interfaces. Unfold its private dispatcher only for this bridge.
open Lean Elab Tactic in
local macro "unfold_extend_dispatch" : tactic => do
  let moduleName := `SorobanLean.Host.GuestStorage
  let privateName := Name.num (`_private ++ moduleName) 0 ++ moduleName
  let id := fun name => mkIdent (Name.str privateName name)
  let op := id "operation"
  let invoke := id "invokeOperation"
  let exec := id "execute"
  let validate := id "validateLedgerKey"
  let update := id "update"
  `(tactic| unfold GuestStorage.invokeStorageValidated $op $invoke $exec $validate $update)

def ttlInput (keyWire : BitVec 64) (threshold target : UInt32) : Array Value :=
  #[.i64 keyWire, .i64 (GuestStorage.encodeDurability .persistent),
    .i64 (Value.fromU32 threshold.toBitVec), .i64 (Value.fromU32 target.toBitVec)]

section Wire

variable {Objects Stored Key Id : Type} [DecidableEq Key] [DecidableEq Id]

/-- With an admitted key, the validated l.7 wire dispatcher applies the exact
persistent lifetime operation. Its error branch retains the input storage
frame, and both branches retain memory and the object table. -/
theorem validated_typed_extend_wire
    (ctx : Storage.Context Id Key) (time : Storage.LedgerTime)
    (decodeKey : Objects → BitVec 64 → Except Trap Key)
    (decodeValue : Objects → BitVec 64 → Except Trap Stored)
    (encodeValue : Objects → Storage.Durability → Stored → Except Trap (BitVec 64 × Objects))
    (admissibleKey : Key → Bool) (validation : GuestStorage.Validation Key Stored)
    (frame : GuestStorage.WireState Objects Stored Key Id) (memory : Option MemoryState)
    (typeIndex : Nat) (threshold target : UInt32) (key : Key) (keyWire : BitVec 64)
    (decoded : decodeKey frame.objects keyWire = .ok key)
    (admitted : admissibleKey key = true) :
    GuestStorage.invokeStorageValidated ctx time decodeKey decodeValue encodeValue
      admissibleKey validation ⟨"l", "7", typeIndex⟩ (ttlInput keyWire threshold target) memory frame =
      match Storage.extendContractDataTtl ctx frame.store time .persistent key threshold target with
      | .error fault => ⟨.error (GuestStorage.errorTrap fault), memory, frame⟩
      | .ok store => ⟨.ok (some (.i64 Value.fromVoid)), memory, { frame with store }⟩ := by
  unfold ttlInput
  unfold_extend_dispatch
  simp [decoded, admitted, Bind.bind, Except.bind]
  cases Storage.extendContractDataTtl ctx frame.store time .persistent key threshold target <;> rfl

end Wire

def ttlImport : Import := ⟨"l", "7", 15⟩

def storageResult (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (key : RuntimeVal) (threshold target : UInt32) : Except Storage.Error GuestExecutableStorage.FrameStore :=
  Storage.extendContractDataTtl ctx.storage
    (GuestExecutableStorage.projectStorage state.contractTtl state.store) ctx.time
    .persistent key threshold target

def ttlHostReply (state : GuestLedger.State) (memory : Option MemoryState)
    (result : Except Storage.Error GuestExecutableStorage.FrameStore) : VM.HostReply GuestLedger.State :=
  match result with
  | .error fault => ⟨.error (GuestStorage.errorTrap fault), memory, state⟩
  | .ok store => ⟨.ok (some (.i64 Value.fromVoid)), memory, { state with
      store
      contractTtl := GuestExecutableStorage.projectReferences store state.contractTtl }⟩

/-- The persistent TTL wire call uses the same storage semantics for every frame host. -/
theorem guest_persistent_ttl_reply (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (key : RuntimeVal) (keyWire : BitVec 64) (threshold target : UInt32)
    (decoded : GuestInt256.decode state.objects keyWire = .ok key)
    (admitted : GuestLedger.admissibleStorageKey key = true) :
    GuestLedger.invoke ctx ttlImport (ttlInput keyWire threshold target) memory state =
      ttlHostReply state memory (storageResult ctx state key threshold target) := by
  have routed : GuestLedger.route ttlImport = some .storage := rfl
  rw [GuestLedger.invoke, routed]
  dsimp only [ttlImport, ttlHostReply, storageResult]
  rw [validated_typed_extend_wire _ _ _ _ _ _ _ _ _ _ _ _ _ _ decoded admitted]
  cases Storage.extendContractDataTtl ctx.storage
    (GuestExecutableStorage.projectStorage state.contractTtl state.store)
    ctx.time .persistent key threshold target <;> rfl

/-- The linked contract frame resolves the Pool's persistent TTL import to the
validated storage handler. Success preserves authorization and emits no
event. A rejected extension returns the mapped error and original frame. -/
theorem persistent_ttl_host_reply (pool : Module) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (state : GuestLedger.State)
    (memory : Option MemoryState) (key : RuntimeVal) (keyWire : BitVec 64) (threshold target : UInt32)
    (visible : pool.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (decoded : GuestInt256.decode state.objects keyWire = .ok key)
    (admitted : GuestLedger.admissibleStorageKey key = true) :
    LinkedLedger.contractFrameHost 28 pool ctx nested ttlImport (ttlInput keyWire threshold target) memory state =
      ttlHostReply state memory (storageResult ctx state key threshold target) := by
  have signedRequest : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects ttlImport (ttlInput keyWire threshold target)) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ visible rfl rfl
    (.inr (by decide)) rfl signedRequest]
  exact guest_persistent_ttl_reply ctx state memory key keyWire threshold target decoded admitted

def ttlImportType : FuncType := ⟨#[.i64, .i64, .i64, .i64], some .i64⟩

/-- Step the Pool TTL helper's imported call after the key and TTL operands
have been pushed. On success the VM replaces the four arguments with Void
and resumes. A storage error traps with the exact Host code. -/
theorem persistent_ttl_import_step_with_reply (pool : Module) (ctx : GuestLedger.Context)
    (callback : VM.Host GuestLedger.State) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (rest : List Instr) (tail : List Value) (key : RuntimeVal) (keyWire : BitVec 64)
    (threshold target : UInt32)
    (imported : 0 < pool.imports.size)
    (found : pool.imports[0]? = some ttlImport)
    (typed : VM.functionType pool 0 = .ok ttlImportType)
    (code : state.frame.code = .call 0 :: rest)
    (stack : state.frame.stack = (ttlInput keyWire threshold target).toList.reverse ++ tail)
    (reply : callback ttlImport (ttlInput keyWire threshold target) state.inst.memory state.host =
      ttlHostReply state.host state.inst.memory (storageResult ctx state.host key threshold target)) :
    VM.step pool callback limits state =
      match storageResult ctx state.host key threshold target with
      | .error fault =>
        .done (.error (GuestStorage.errorTrap fault))
          { state with frame := { state.frame with code := rest } }
      | .ok store =>
        .next { state with
          «host» := { state.host with
            store := store
            contractTtl := GuestExecutableStorage.projectReferences store state.host.contractTtl }
          frame := { state.frame with code := rest, stack := .i64 Value.fromVoid :: tail } } := by
  have before : { state with frame := { state.frame with code := .call 0 :: rest } } = state := by
    simp [← code]
  have call := VM.call_import_step pool callback limits state rest 0 ttlImportType ttlImport imported found typed
  rw [before, stack] at call
  let input := ttlInput keyWire threshold target
  have args : ((input.toList.reverse ++ tail).take ttlImportType.params.size).reverse.toArray = input := rfl
  have remaining : (input.toList.reverse ++ tail).drop ttlImportType.params.size = tail := rfl
  have size : input.size = ttlImportType.params.size := rfl
  have types : input.map Value.type = ttlImportType.params := by
    simp [input, ttlInput, ttlImportType, Value.type]
  rw [args, remaining] at call
  simp only [size, types, ne_eq, not_true_eq_false, ite_false] at call
  rw [call, reply]
  cases storageResult ctx state.host key threshold target <;> rfl

theorem persistent_ttl_import_step (pool : Module) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (rest : List Instr) (tail : List Value) (key : RuntimeVal) (keyWire : BitVec 64)
    (threshold target : UInt32)
    (visible : pool.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (imported : 0 < pool.imports.size)
    (found : pool.imports[0]? = some ttlImport)
    (typed : VM.functionType pool 0 = .ok ttlImportType)
    (code : state.frame.code = .call 0 :: rest)
    (stack : state.frame.stack = (ttlInput keyWire threshold target).toList.reverse ++ tail)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok key)
    (admitted : GuestLedger.admissibleStorageKey key = true) :
    VM.step pool (LinkedLedger.contractFrameHost 28 pool ctx nested) limits state =
      match storageResult ctx state.host key threshold target with
      | .error fault =>
        .done (.error (GuestStorage.errorTrap fault))
          { state with frame := { state.frame with code := rest } }
      | .ok store =>
        .next { state with
          «host» := { state.host with
            store := store
            contractTtl := GuestExecutableStorage.projectReferences store state.host.contractTtl }
          frame := { state.frame with code := rest, stack := .i64 Value.fromVoid :: tail } } :=
  persistent_ttl_import_step_with_reply pool ctx (LinkedLedger.contractFrameHost 28 pool ctx nested)
    limits state rest tail key keyWire threshold target imported found typed code stack
    (persistent_ttl_host_reply pool ctx nested state.host state.inst.memory
      key keyWire threshold target visible decoded admitted)

end LendingVerification.PoolReserveHost

#audit_soroban_theorem LendingVerification.PoolReserveHost.validated_typed_extend_wire
#audit_soroban_theorem LendingVerification.PoolReserveHost.persistent_ttl_host_reply

#audit_soroban_theorem LendingVerification.PoolReserveHost.persistent_ttl_import_step

#audit_soroban_theorem LendingVerification.PoolReserveHost.persistent_ttl_import_step_with_reply
