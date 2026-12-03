import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import ReceiptSubtraction

namespace LendingBorrow.PoolOwner

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

abbrev Word := GuestObjects.Word

private def load64 (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)

private def authorization : Import := ⟨"a", "0", 0⟩

private def ownerReadImport : Import := ⟨"l", "1", 1⟩

private def ownerHasImport : Import := ⟨"l", "0", 1⟩

private def authorizationType : FuncType := ⟨#[.i64], some .i64⟩

private def afterAuthorization : List Instr :=
  [.drop, .localGet 0, .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0, .ret]

private def presentOwnerBranch : List Instr :=
  [.localGet 0, load64 8, .call 41] ++ afterAuthorization

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else (wasm.functions[index - wasm.imports.size]?).map (·.body)

private def ownerLookupContinuation : List Instr → Option (List Instr × List Instr)
  | .globalGet 0 :: .const (.i32 allocation) :: .numeric (.bin .i32 .sub) ::
    .localTee 0 :: .globalSet 0 :: .localGet 0 :: .call 128 :: .localGet 0 ::
    .memory (.load .i64 8 false 3 flagOffset) :: .const (.i64 present) ::
    .numeric (.rel .i64 .eq) :: .ite none branch [] :: rest =>
      if allocation = 16 ∧ flagOffset = 0 ∧ present = 1 then some (branch, rest) else none
  | _ => none

private def matchesPresentOwner : List Instr → Bool
  | [.localGet 0, .memory (.load .i64 8 false 3 ownerOffset), .call 41,
      .drop, .localGet 0, .const (.i32 release), .numeric (.bin .i32 .add), .globalSet 0, .ret] =>
      decide (ownerOffset = 8 ∧ release = 16)
  | _ => false

private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0

private def afterLookup (wasm : Module) : Option (List Instr × List Instr) :=
  (bodyAt wasm 125).bind ownerLookupContinuation

private def poolOwnerBranch (wasm : Module) : Option (List Instr) :=
  (afterLookup wasm).map Prod.fst

/-- The common Pool owner helper and authorization import used by the borrowing
export and other owner-restricted Pool exports. -/
def poolOwnerGateChecked (wasm : Module) : Bool :=
  (poolOwnerBranch wasm).any matchesPresentOwner &&
  memoryExported wasm &&
  decide (41 < wasm.imports.size ∧ wasm.imports[41]? = some authorization ∧
    (VM.functionType wasm 41).toOption = some authorizationType)

private def borrowResumeCode : List Instr → Option (List Instr)
  | .localGet 0 :: .const (.i64 receiverMask) :: .numeric (.bin .i64 .and) ::
    .const (.i64 receiverTag) :: .numeric (.rel .i64 .ne) :: .brIf 0 ::
    .localGet 3 :: .const (.i32 stamp) :: .memory (.store .i32 4 2 stampOffset) ::
    .localGet 3 :: .memory (.load .i32 4 false 2 storedOffset) :: .drop ::
    .localGet 1 :: .const (.i64 entryMask) :: .numeric (.bin .i64 .and) ::
    .const (.i64 entryTag) :: .numeric (.rel .i64 .ne) :: .brIf 0 ::
    .call 125 :: .call 68 :: rest =>
      if receiverMask = 255 ∧ receiverTag = 77 ∧ stamp = 3 ∧ stampOffset = 48 ∧
          storedOffset = 48 ∧ entryMask = 255 ∧ entryTag = 75
      then some (.call 68 :: rest)
      else none
  | _ => none

private def borrowResumeBody (body : List Instr) : Option (List Instr) :=
  match body.drop 5 with
  | .block none (.block none instructions :: _) :: _ => borrowResumeCode instructions
  | _ => none

private def borrowResumeAt (wasm : Module) : Option (List Instr) :=
  (bodyAt wasm 124).bind borrowResumeBody

def ownerStackPointerChecked (wasm : Module) : Bool :=
  wasm.globals[0]?.any (fun decl => decl.mutable && decl.init.type == .i32)

def poolBorrowOwnerChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "borrow")).any (fun entry =>
    entry.kind == .func && entry.index == 124) &&
  (VM.functionType wasm 124).toOption == some ⟨#[.i64, .i64], some .i64⟩ &&
  (borrowResumeAt wasm).isSome &&
  poolOwnerGateChecked wasm &&
  ownerStackPointerChecked wasm

private theorem branch_of_checked (wasm : Module)
    (checked : (poolOwnerBranch wasm).any matchesPresentOwner = true) :
    poolOwnerBranch wasm = some presentOwnerBranch := by
  cases found : poolOwnerBranch wasm with
  | none => simp [found] at checked
  | some code =>
    have matched : matchesPresentOwner code = true := by simpa [found] using checked
    unfold matchesPresentOwner at matched
    split at matched
    · obtain ⟨rfl, rfl⟩ := of_decide_eq_true matched
      rfl
    · contradiction

private def atCode (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) :
    VM.State GuestLedger.State :=
  { state with frame := { state.frame with locals := #[.i32 pointer], code, stack } }

private def stepAt (pool : Module) (protocol : UInt32) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig) :=
  VM.step pool (LinkedLedger.contractFrameHost protocol pool ctx nested) limits

private def ownerFlagBranch (rest : List Instr) : List Instr :=
  [.localGet 0, load64 0, .const (.i64 1), .numeric (.rel .i64 .eq), .ite none presentOwnerBranch []] ++ rest

private theorem owner_lookup_continuation (wasm : Module)
    (checked : poolOwnerGateChecked wasm = true) :
    ∃ rest, afterLookup wasm = some (presentOwnerBranch, rest) := by
  have checkedBranch := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  have branch := branch_of_checked wasm checkedBranch
  cases found : afterLookup wasm with
  | none => simp [poolOwnerBranch, found] at branch
  | some instructions =>
    obtain ⟨body, rest⟩ := instructions
    have shape : body = presentOwnerBranch := by simpa [poolOwnerBranch, found] using branch
    subst body
    exact ⟨rest, rfl⟩

/-- The linked Pool owner proof uses only the ordinary ledger routes for
instance presence, instance read, and unsigned owner authorization. -/
structure OwnerFrameHost (pool : Module) (ctx : GuestLedger.Context) where
  invoke : VM.Host GuestLedger.State
  ledger : ∀ (imported : Import) (args : Array SorobanLean.Wasm.Value)
    (memory : Option MemoryState) (state : GuestLedger.State),
    (imported = authorization ∨ imported = ownerHasImport ∨ imported = ownerReadImport) →
    memoryExported pool = true → state.signedAuthorization = none →
    invoke imported args memory state = GuestLedger.invoke ctx imported args memory state

private def ordinaryOwnerFrame (pool : Module) (protocol : UInt32) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) : OwnerFrameHost pool ctx where
  invoke := LinkedLedger.contractFrameHost protocol pool ctx nested
  ledger := by
    intro imported args memory state ownerImport exported unsigned
    rcases ownerImport with h | h | h <;> subst imported
    · exact LinkedLedger.contractFrameHost_ledger protocol pool ctx nested authorization
        args memory state exported rfl rfl (Or.inl (by decide)) rfl (by simp [unsigned])
    · exact LinkedLedger.contractFrameHost_ledger protocol pool ctx nested ownerHasImport
        args memory state exported rfl rfl (Or.inr (by decide)) rfl (by simp [unsigned])
    · exact LinkedLedger.contractFrameHost_ledger protocol pool ctx nested ownerReadImport
        args memory state exported rfl rfl (Or.inr (by decide)) rfl (by simp [unsigned])

private def ownerStep (pool : Module) (runner : OwnerFrameHost pool ctx) (limits : VM.LimitsConfig) :=
  VM.step pool runner.invoke limits

/-- Once the Pool owner getter stores a presence flag of 1, the checked owner
helper follows its exact Wasm branch to the owner authorization instructions. -/
private theorem poolOwnerSelectsPresentBranchWithHost
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (runner : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (present : Memory.loadU 64 8 mem.bytes pointer 0 = .ok 1) :
    ∃ rest, afterLookup pool.core = some (presentOwnerBranch, rest) ∧
      let entered := { state with frame := { state.frame with
        labels := ⟨.block, none, [], rest⟩ :: state.frame.labels } }
      VM.Advances (VM.step pool.core runner limits)
        (atCode state pointer (ownerFlagBranch rest)) (atCode entered pointer presentOwnerBranch) := by
  obtain ⟨rest, continuation⟩ := owner_lookup_continuation pool.core checked
  let restCode := [.const (.i64 1), .numeric (.rel .i64 .eq), .ite none presentOwnerBranch []] ++ rest
  have loaded := LendingSupply.ReceiptSubtraction.step_load_i64 pool.core
    runner limits
    (atCode state pointer []) mem pointer 0 1 [] restCode visible present
  refine ⟨rest, continuation, .next rfl (.next loaded (.next rfl (.next rfl (.next ?_ .refl))))⟩
  rfl

private theorem ledger_authorization_reply (ctx : GuestLedger.Context)
    (state : GuestLedger.State) (memory : Option MemoryState) (owner : Word)
    (reply : VM.Result)
    (auth : GuestAuth.invoke authorization #[.i64 owner] memory ⟨state.auth, state.objects⟩ =
      ⟨reply, memory, ⟨state.auth, state.objects⟩⟩) :
    GuestLedger.invoke ctx authorization #[.i64 owner] memory state = ⟨reply, memory, state⟩ := by
  have routed : GuestLedger.route authorization = some .authorization := rfl
  simp only [GuestLedger.invoke, routed, auth]

private def authorizationContinuation (state : VM.State GuestLedger.State)
    (pointer : BitVec 32) (owner : Word) : VM.Result → VM.Step GuestLedger.State
  | .error trap =>
    .done (.error trap) (atCode state pointer afterAuthorization [.i64 owner])
  | .ok result =>
    if result.map SorobanLean.Wasm.Value.type = authorizationType.result then
      .next (atCode state pointer afterAuthorization result.toList)
    else .done (.error .typeMismatch)
      (atCode state pointer (.call 41 :: afterAuthorization) [.i64 owner])

private theorem authorized_branch
    (pool : Module) (checked : poolOwnerGateChecked pool = true)
    (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool ctx) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (owner : Word)
    (unsigned : state.host.signedAuthorization = none)
    (reply : VM.Result)
    (auth : GuestAuth.invoke authorization #[.i64 owner] state.inst.memory
      ⟨state.host.auth, state.host.objects⟩ =
      ⟨reply, state.inst.memory, ⟨state.host.auth, state.host.objects⟩⟩) :
    poolOwnerBranch pool = some presentOwnerBranch ∧
    ownerStep pool runner limits
      (atCode state pointer (.call 41 :: afterAuthorization) [.i64 owner]) =
      authorizationContinuation state pointer owner reply := by
  simp only [poolOwnerGateChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨checkedBody, exported⟩, checkedImport⟩ := checked
  refine ⟨branch_of_checked pool checkedBody, ?_⟩
  obtain ⟨isImport, foundImport, checkedType⟩ := of_decide_eq_true checkedImport
  have foundType : VM.functionType pool 41 = .ok authorizationType := by
    cases found : VM.functionType pool 41 with
    | error _ => simp [found, Except.toOption] at checkedType
    | ok value => simpa [found, Except.toOption] using checkedType
  let atImport := atCode state pointer (.call 41 :: afterAuthorization) [.i64 owner]
  have imported := VM.call_import_step pool runner.invoke
    limits atImport afterAuthorization 41 authorizationType authorization isImport foundImport foundType
  have base := runner.ledger authorization #[.i64 owner] state.inst.memory state.host
    (Or.inl rfl) exported unsigned
  have response := base.trans (ledger_authorization_reply ctx state.host state.inst.memory owner reply auth)
  dsimp [ownerStep, atImport, atCode, authorizationType] at imported ⊢
  rw [imported]
  have args : (List.take #[ValType.i64].size [SorobanLean.Wasm.Value.i64 owner]).reverse.toArray =
      #[SorobanLean.Wasm.Value.i64 owner] := rfl
  have types : #[SorobanLean.Wasm.Value.i64 owner].map SorobanLean.Wasm.Value.type = #[ValType.i64] := by
    simp [SorobanLean.Wasm.Value.type]
  simp only [args, types, not_true_eq_false, ite_false]
  rw [response]
  have tail : List.drop #[ValType.i64].size [SorobanLean.Wasm.Value.i64 owner] = [] := rfl
  simp only [tail, List.append_nil]
  unfold authorizationContinuation
  cases state with
  | mk frame callers inst live =>
    cases inst
    cases reply <;> rfl

/-- The Pool owner helper reads the owner word and accepts its direct Controller
invoker. The trace stops after the authorization import returns Void.
The scratch record is the successful output of the preceding owner getter. -/
private theorem poolOwnerAllowsDirectInvokerWithHost
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool.core ctx) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (owner : Word)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (read : Memory.loadU 64 8 mem.bytes pointer 8 = .ok owner)
    (unsigned : state.host.signedAuthorization = none)
    (current invoker : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (contractFrame : invoker.isContractCall = true)
    (decoded : GuestObjects.readAddress state.host.objects owner = .ok (.contractAddress invoker.contract)) :
    poolOwnerBranch pool.core = some presentOwnerBranch ∧
    VM.Advances (ownerStep pool.core runner limits)
      (atCode state pointer presentOwnerBranch)
      (atCode state pointer afterAuthorization [.i64 SorobanLean.Host.Value.fromVoid]) := by
  have auth := GuestAuth.require_auth_direct_invoker_wire
    ⟨state.host.auth, state.host.objects⟩ state.inst.memory owner current invoker ancestors frames
    contractFrame decoded
  obtain ⟨branch, transition⟩ := authorized_branch pool.core checked ctx runner limits
    state pointer owner unsigned _ auth
  exact ⟨branch, .next rfl (.next (LendingSupply.ReceiptSubtraction.step_load_i64 pool.core
    runner.invoke limits
    (atCode state pointer []) mem pointer 8 owner [] (.call 41 :: afterAuthorization) visible read) (.next transition .refl))⟩

/-- A different invoker without an owner grant terminates at the authorization
import. The failed host authorization leaves its input host state intact. -/
private theorem poolOwnerRejectsUngrantedInvokerWithHost
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool.core ctx) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (owner : Word)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (read : Memory.loadU 64 8 mem.bytes pointer 8 = .ok owner)
    (unsigned : state.host.signedAuthorization = none)
    (ownerId : Auth.ContractId) (current invoker : Auth.Invocation RuntimeVal)
    (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (decoded : GuestObjects.readAddress state.host.objects owner = .ok (.contractAddress ownerId))
    (different : invoker.contract ≠ ownerId)
    (ungranted : InvokerAuth.consumeFirst current.contract ownerId .current
      state.host.auth.invokerTrackers = none) :
    poolOwnerBranch pool.core = some presentOwnerBranch ∧
    VM.Terminates (ownerStep pool.core runner limits)
      (atCode state pointer presentOwnerBranch) 3 (.error (GuestAuth.authTrap .invalidAction))
      (atCode state pointer afterAuthorization [.i64 owner]) := by
  have auth := GuestAuth.require_auth_contract_noninvoker_wire
    ⟨state.host.auth, state.host.objects⟩ state.inst.memory owner ownerId current invoker ancestors
    frames decoded different ungranted
  obtain ⟨branch, transition⟩ := authorized_branch pool.core checked ctx runner limits
    state pointer owner unsigned _ auth
  exact ⟨branch, .next rfl (.next (LendingSupply.ReceiptSubtraction.step_load_i64 pool.core
    runner.invoke limits
    (atCode state pointer []) mem pointer 8 owner [] (.call 41 :: afterAuthorization) visible read) (.done transition))⟩

def ownerKey : RuntimeVal := .vector [.symbol "Owner".toUTF8]

private def ownerReadType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def getterReadPrefix : List Instr := [.localGet 1, .const (.i64 2), .call 10]

private def getterAddressCheck : List Instr :=
  [.localTee 1, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 77),
    .numeric (.rel .i64 .ne), .brIf 1]

private def getterStoreOwner : List Instr :=
  [.localGet 0, .localGet 1, .memory (.store .i64 8 3 8), .const (.i64 1)]

private def getterSuccessBranch : List Instr :=
  getterReadPrefix ++ getterAddressCheck ++ getterStoreOwner

private def getterStoreFlag : List Instr := [.memory (.store .i64 8 3 0), .ret]

private def ownerGetterBranch : List Instr → Option (List Instr)
  | [.block none [
      .localGet 0, .call 123, .localTee 1, .const (.i64 durability), .call 98,
      .ite (some .i64) yes [.const (.i64 absent)], .memory (.store .i64 8 3 flagOffset), .ret],
      .unreachable] =>
      if durability = 2 ∧ absent = 0 ∧ flagOffset = 0 then some yes else none
  | _ => none

private def getterBranchAt (wasm : Module) : Option (List Instr) :=
  (bodyAt wasm 128).bind ownerGetterBranch

/-- Check the Pool getter's instance durability word, owner read, address tag,
and the stores at the owner and flag offsets in the scratch record. -/
def poolOwnerGetterChecked (wasm : Module) : Bool :=
  (getterBranchAt wasm).any (fun code =>
    LendingSupply.ReceiptSubtraction.checksPrefix getterSuccessBranch code &&
      decide (code.length = getterSuccessBranch.length)) &&
  memoryExported wasm &&
  decide (10 < wasm.imports.size ∧ wasm.imports[10]? = some ownerReadImport ∧
    (VM.functionType wasm 10).toOption = some ownerReadType)

private theorem getter_of_checked (wasm : Module) (checked : poolOwnerGetterChecked wasm = true) :
    getterBranchAt wasm = some getterSuccessBranch := by
  have foundChecked := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  cases found : getterBranchAt wasm with
  | none => simp [found] at foundChecked
  | some code =>
    obtain ⟨matchedPrefix, length⟩ := Bool.and_eq_true_iff.mp (by simpa [found] using foundChecked :
      (LendingSupply.ReceiptSubtraction.checksPrefix getterSuccessBranch code &&
        decide (code.length = getterSuccessBranch.length)) = true)
    obtain ⟨rest, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix matchedPrefix
    have empty : rest.length = 0 := by
      have equal := of_decide_eq_true length
      simp only [List.length_append] at equal
      omega
    simp [List.length_eq_zero_iff.mp empty]

def ownerReadState (state : GuestLedger.State) (objects : GuestObjects.Table) :
    GuestLedger.State :=
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  { state with
    store := store
    contractTtl := GuestExecutableStorage.projectReferences store state.contractTtl
    objects := objects }

private theorem read_instance_owner
    (ctx : GuestLedger.Context) (state : GuestLedger.State) (memory : Option MemoryState)
    (keyWire : Word) (ownerId : Auth.ContractId) (deadline : Option UInt32)
    (key : GuestInt256.decode state.objects keyWire = .ok ownerKey)
    (room : state.objects.size < 2^31)
    (existsOwner : state.store (ctx.storage.slot .instance ownerKey) =
      some ⟨⟨.contractAddress ownerId, none⟩, deadline⟩) :
    ∃ wire objects,
      GuestLedger.invoke ctx ownerReadImport #[.i64 keyWire, .i64 2] memory state =
        ⟨.ok (some (.i64 wire)), memory, ownerReadState state objects⟩ ∧
      GuestObjects.readAddress objects wire = .ok (.contractAddress ownerId) ∧ wire &&& 255 = 77 ∧
      objects = state.objects.push (.contractAddress ownerId) := by
  let wire := GuestObjects.reference state.objects.size 77
  let objects := state.objects.push (.contractAddress ownerId)
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  let slot := ctx.storage.slot .instance ownerKey
  have projected : store slot = state.store slot :=
    GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl
  have found : store slot = some ⟨⟨.contractAddress ownerId, none⟩, deadline⟩ :=
    projected.trans existsOwner
  have readable : Storage.enforce ctx.storage slot .readOnly = .ok () := rfl
  have read : Storage.getContractData ctx.storage store .instance ownerKey =
      .ok ⟨.contractAddress ownerId, none⟩ := by
    dsimp only [slot] at readable found
    rw [Storage.get_contract_data_spec, readable, Storage.valueAt, found]
    rfl
  have encoded : GuestLedger.returnStoredValue state.objects .instance ⟨.contractAddress ownerId, none⟩ =
      .ok (wire, objects) := by
    simp [GuestLedger.returnStoredValue, GuestVector.returnEntry, GuestInt256.encode,
      GuestObjects.alloc, GuestObjects.Object.tag, room, wire, objects]
  have decoded : GuestObjects.readAddress objects wire = .ok (.contractAddress ownerId) := by
    unfold GuestObjects.readAddress
    have lookup := GuestObjects.alloc_lookup state.objects (.contractAddress ownerId) room
    change GuestObjects.lookup objects wire = .ok (.contractAddress ownerId) at lookup
    rw [lookup]
    rfl
  have mask : wire &&& 255 = 77 := by
    apply BitVec.eq_of_toNat_eq
    change (wire &&& 255).toNat = 77
    have tag := congrArg BitVec.toNat (GuestObjects.rawTag_reference state.objects.size 77)
    change (SorobanLean.Host.Value.rawTag wire).toNat = 77 at tag
    simp only [SorobanLean.Host.Value.rawTag, BitVec.extractLsb'_toNat, Nat.shiftRight_zero] at tag
    rw [BitVec.toNat_and]
    change wire.toNat &&& (2^8 - 1) = 77
    rw [Nat.and_two_pow_sub_one_eq_mod]
    exact tag
  refine ⟨wire, objects, ?_, decoded, mask, rfl⟩
  let frame : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨store, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl
    GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation ownerReadImport
      #[.i64 keyWire, .i64 2] memory frame =
      ⟨.ok (some (.i64 wire)), memory, { frame with objects }⟩ := by
    have basic := GuestStorage.typed_get_wire_ok ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      (fun table entry => GuestLedger.returnStoredValue table .instance entry)
      frame memory .instance key read encoded
    exact basic
  have routed : GuestLedger.route ownerReadImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  simp only [validation, frame, store, reply, ownerReadState]

private def presenceType : FuncType := ⟨#[.i64, .i64], some .i32⟩

private def presenceBody : List Instr :=
  [.localGet 0, .localGet 1, .call 25, .const (.i64 1), .numeric (.rel .i64 .eq)]

private def presenceFunction : Function := ⟨13, #[], presenceBody⟩

/-- Check the internal function that converts the instance storage presence
import's Soroban Boolean into the branch condition consumed by the owner getter. -/
def poolOwnerPresenceChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 98 ∧ (VM.functionType wasm 98).toOption = some presenceType) &&
  (wasm.functions[98 - wasm.imports.size]?).any (fun fn =>
    decide (fn.typeIndex = presenceFunction.typeIndex ∧ fn.locals = presenceFunction.locals) &&
      LendingSupply.ReceiptSubtraction.checksPrefix presenceBody fn.body &&
      decide (fn.body.length = presenceBody.length)) &&
  decide (25 < wasm.imports.size ∧ wasm.imports[25]? = some ownerHasImport ∧
    (VM.functionType wasm 25).toOption = some ownerReadType)

private theorem presence_body_checked (wasm : Module)
    (checked : (wasm.functions[98 - wasm.imports.size]?).any (fun fn =>
      decide (fn.typeIndex = presenceFunction.typeIndex ∧ fn.locals = presenceFunction.locals) &&
        LendingSupply.ReceiptSubtraction.checksPrefix presenceBody fn.body &&
        decide (fn.body.length = presenceBody.length)) = true) :
    wasm.functions[98 - wasm.imports.size]? = some presenceFunction := by
  cases found : wasm.functions[98 - wasm.imports.size]? with
  | none => simp [found] at checked
  | some fn =>
    rcases fn with ⟨typeIndex, locals, body⟩
    simp only [found, Option.any_some, Bool.and_eq_true] at checked
    obtain ⟨⟨same, matched⟩, length⟩ := checked
    obtain ⟨rfl, rfl⟩ := of_decide_eq_true same
    obtain ⟨rest, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix matched
    have empty : rest.length = 0 := by
      have eq := of_decide_eq_true length
      simp only [List.length_append] at eq
      omega
    simp [List.length_eq_zero_iff.mp empty, presenceFunction]

private theorem instance_owner_is_present
    (ctx : GuestLedger.Context) (state : GuestLedger.State) (memory : Option MemoryState)
    (keyWire : Word) (row : Storage.Entry GuestObjects.VectorEntry)
    (key : GuestInt256.decode state.objects keyWire = .ok ownerKey)
    (existsOwner : state.store (ctx.storage.slot .instance ownerKey) = some row) :
    GuestLedger.invoke ctx ownerHasImport #[.i64 keyWire, .i64 2] memory state =
      ⟨.ok (some (.i64 1)), memory, ownerReadState state state.objects⟩ := by
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  have projected : store (ctx.storage.slot .instance ownerKey) =
      state.store (ctx.storage.slot .instance ownerKey) :=
    GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl
  have found := projected.trans existsOwner
  have readable : Storage.enforce ctx.storage (ctx.storage.slot .instance ownerKey)
      .readOnly = .ok () := rfl
  have present : Storage.hasContractData ctx.storage store .instance ownerKey = .ok true := by
    rw [Storage.has_contract_data_spec, readable, Storage.valueAt, found]
    rfl
  let frame : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨store, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl
    GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation ownerHasImport
      #[.i64 keyWire, .i64 2] memory frame = ⟨.ok (some (.i64 1)), memory, frame⟩ := by
    exact GuestStorage.typed_has_wire_ok ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      (fun table entry => GuestLedger.returnStoredValue table .instance entry) frame memory .instance key present
  have routed : GuestLedger.route ownerHasImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  simp only [validation, frame, store, reply, ownerReadState]

private def getterFrame (state : VM.State GuestLedger.State) (pointer : BitVec 32) (word : Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value) : VM.State GuestLedger.State :=
  { state with frame := { state.frame with locals := #[.i32 pointer, .i64 word], code, stack } }

private theorem linked_owner_storage_word_step
    (pool : Module) (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool ctx)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (rest : List Instr) (index : Nat) (imported : Import) (keyWire wire : Word)
    (tail : List SorobanLean.Wasm.Value) (objects : GuestObjects.Table)
    (exported : memoryExported pool = true)
    (isImport : index < pool.imports.size) (foundImport : pool.imports[index]? = some imported)
    (foundType : VM.functionType pool index = .ok ownerReadType)
    (ownerImport : imported = ownerHasImport ∨ imported = ownerReadImport)
    (unsigned : state.host.signedAuthorization = none)
    (stack : state.frame.stack = [.i64 2, .i64 keyWire] ++ tail)
    (read : GuestLedger.invoke ctx imported #[.i64 keyWire, .i64 2]
      state.inst.memory state.host =
      ⟨.ok (some (.i64 wire)), state.inst.memory, ownerReadState state.host objects⟩) :
    ownerStep pool runner limits
      { state with frame := { state.frame with code := .call index :: rest } } =
      .next { state with
        «host» := ownerReadState state.host objects
        frame := { state.frame with code := rest, stack := .i64 wire :: tail } } := by
  let guestHost := runner.invoke
  have called := VM.call_import_step pool guestHost limits state rest index ownerReadType imported
    isImport foundImport foundType
  have base := runner.ledger imported #[.i64 keyWire, .i64 2]
    state.inst.memory state.host (Or.inr ownerImport) exported unsigned
  have reply := base.trans read
  dsimp only [ownerStep, guestHost] at called ⊢
  rw [called, stack]
  have args : (List.take ownerReadType.params.size
      ([SorobanLean.Wasm.Value.i64 2, .i64 keyWire] ++ tail)).reverse.toArray =
        #[SorobanLean.Wasm.Value.i64 keyWire, .i64 2] := rfl
  have size : #[SorobanLean.Wasm.Value.i64 keyWire, .i64 2].size = ownerReadType.params.size := rfl
  have types : #[SorobanLean.Wasm.Value.i64 keyWire, .i64 2].map SorobanLean.Wasm.Value.type =
      ownerReadType.params := by simp [ownerReadType, SorobanLean.Wasm.Value.type]
  rw [args, ite_eq_right (fun mismatch => mismatch size),
    ite_eq_right (fun mismatch => mismatch types), reply]
  cases state with
  | mk frame callers inst live => cases inst; rfl

private theorem linked_owner_storage_step
    (pool : Module) (checked : poolOwnerGetterChecked pool = true)
    (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool ctx) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire wire : Word)
    (objects : GuestObjects.Table)
    (unsigned : state.host.signedAuthorization = none)
    (read : GuestLedger.invoke ctx ownerReadImport #[.i64 keyWire, .i64 2]
      state.inst.memory state.host =
      ⟨.ok (some (.i64 wire)), state.inst.memory, ownerReadState state.host objects⟩) :
    ownerStep pool runner limits
      (getterFrame state pointer keyWire (.call 10 :: (getterAddressCheck ++ getterStoreOwner))
        [.i64 2, .i64 keyWire, .i32 pointer]) =
      .next (getterFrame { state with «host» := ownerReadState state.host objects }
        pointer keyWire (getterAddressCheck ++ getterStoreOwner) [.i64 wire, .i32 pointer]) := by
  simp only [poolOwnerGetterChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨_, exported⟩, importChecked⟩ := checked
  obtain ⟨isImport, foundImport, checkedType⟩ := of_decide_eq_true importChecked
  have foundType : VM.functionType pool 10 = .ok ownerReadType := by
    cases found : VM.functionType pool 10 with
    | error _ => simp [found, Except.toOption] at checkedType
    | ok value => simpa [found, Except.toOption] using checkedType
  exact linked_owner_storage_word_step pool ctx runner limits
    (getterFrame state pointer keyWire [] [.i64 2, .i64 keyWire, .i32 pointer])
    (getterAddressCheck ++ getterStoreOwner) 10 ownerReadImport keyWire wire [.i32 pointer] objects
    exported isImport foundImport foundType (Or.inr rfl) unsigned rfl read

private def afterPresenceCall : List Instr :=
  .ite (some .i64) getterSuccessBranch [.const (.i64 0)] :: getterStoreFlag

private def beforePresenceCall : List Instr :=
  [.localTee 1, .const (.i64 2), .call 98] ++ afterPresenceCall

private def presenceFrame (state : VM.State GuestLedger.State) (keyWire : Word)
    (caller : VM.Frame) (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) :
    VM.State GuestLedger.State :=
  { state with
    frame := { result := some .i32, locals := #[.i64 keyWire, .i64 2], code, stack }
    callers := caller :: state.callers }

/-- Once the released getter's key helper has returned the Owner key, the
actual internal presence function enters the true branch for an existing
instance slot. The linked l/0 step leaves the guest memory and key table
intact. -/
private theorem poolOwnerPresenceSelectsGetterWithHost
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (getter : poolOwnerGetterChecked pool.core = true)
    (checked : poolOwnerPresenceChecked pool.core = true)
    (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool.core ctx) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire : Word)
    (row : Storage.Entry GuestObjects.VectorEntry)
    (key : GuestInt256.decode state.host.objects keyWire = .ok ownerKey)
    (existsOwner : state.host.store (ctx.storage.slot .instance ownerKey) = some row)
    (unsigned : state.host.signedAuthorization = none)
    (localRoom : 2 ≤ limits.locals) :
    let projected := { state with «host» := ownerReadState state.host state.host.objects }
    let selected := { projected with frame := { projected.frame with
      labels := ⟨.block, some .i64, [.i32 pointer], getterStoreFlag⟩ :: state.frame.labels } }
    getterBranchAt pool.core = some getterSuccessBranch ∧
    VM.Advances (ownerStep pool.core runner limits)
      (getterFrame state pointer 0 beforePresenceCall [.i64 keyWire, .i32 pointer])
      (getterFrame selected pointer keyWire getterSuccessBranch [.i32 pointer]) := by
  intro projected selected
  have foundBranch := getter_of_checked pool.core getter
  have exported : memoryExported pool.core = true :=
    (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp getter).1).2
  simp only [poolOwnerPresenceChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨definedType, checkedBody⟩, checkedImport⟩ := checked
  obtain ⟨defIndex, defType⟩ := of_decide_eq_true definedType
  obtain ⟨isImport, foundImport, impType⟩ := of_decide_eq_true checkedImport
  have definedSig : VM.functionType pool.core 98 = .ok presenceType := by
    cases found : VM.functionType pool.core 98 <;> simp_all [Except.toOption]
  have importedSig : VM.functionType pool.core 25 = .ok ownerReadType := by
    cases found : VM.functionType pool.core 25 <;> simp_all [Except.toOption]
  have ownerPresent := instance_owner_is_present ctx state.host state.inst.memory keyWire row key existsOwner
  let guestHost := runner.invoke
  let step := VM.step pool.core guestHost limits
  let caller := (getterFrame state pointer keyWire afterPresenceCall [.i32 pointer]).frame
  let pending := getterFrame state pointer keyWire [] [.i64 2, .i64 keyWire, .i32 pointer]
  have movesToHelper : step (getterFrame state pointer keyWire (.call 98 :: afterPresenceCall)
      [.i64 2, .i64 keyWire, .i32 pointer]) =
      .next (presenceFrame state keyWire caller presenceBody) := by
    have called := VM.call_defined_step pool.core guestHost limits pending afterPresenceCall
      98 presenceType presenceFunction defIndex (presence_body_checked _ checkedBody) definedSig
    dsimp only [pending, getterFrame] at called
    have args : (List.take presenceType.params.size
        [SorobanLean.Wasm.Value.i64 2, .i64 keyWire, .i32 pointer]).reverse.toArray =
          #[SorobanLean.Wasm.Value.i64 keyWire, .i64 2] := rfl
    have size : #[SorobanLean.Wasm.Value.i64 keyWire, .i64 2].size = presenceType.params.size := rfl
    have types : #[SorobanLean.Wasm.Value.i64 keyWire, .i64 2].map SorobanLean.Wasm.Value.type =
        presenceType.params := by simp [presenceType, SorobanLean.Wasm.Value.type]
    rw [args, ite_eq_right (fun mismatch => mismatch size), ite_eq_right (fun mismatch => mismatch types)] at called
    have localFit : ¬ limits.locals <
        presenceFunction.locals.foldl (fun n (count, _) => n + count)
          #[SorobanLean.Wasm.Value.i64 keyWire, .i64 2].size :=
      Nat.not_lt.mpr localRoom
    rw [ite_eq_right localFit] at called
    exact called
  let convertBool : List Instr := [.const (.i64 1), .numeric (.rel .i64 .eq)]
  have testsInstanceSlot : step (presenceFrame state keyWire caller (.call 25 :: convertBool)
      [.i64 2, .i64 keyWire]) = .next (presenceFrame projected keyWire caller convertBool [.i64 1]) := by
    exact linked_owner_storage_word_step pool.core ctx runner limits
      (presenceFrame state keyWire caller [] [.i64 2, .i64 keyWire]) convertBool 25
      ownerHasImport keyWire 1 [] state.host.objects exported isImport foundImport importedSig
      (Or.inl rfl) unsigned rfl ownerPresent
  have returnsTrue : step (presenceFrame projected keyWire caller [] [.i32 1]) =
      .next (getterFrame projected pointer keyWire afterPresenceCall [.i32 1, .i32 pointer]) := rfl
  exact ⟨foundBranch,
    .next rfl (.next rfl (.next movesToHelper (.next rfl (.next rfl (.next testsInstanceSlot
      (.next rfl (.next rfl (.next returnsTrue (.next rfl .refl)))))))))⟩

private theorem getterChecksOwnerTag
    (pool : Module) (runner : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (pointer : BitVec 32) (keyWire ownerWire : Word) (tag : ownerWire &&& 255 = 77) :
    VM.Advances (VM.step pool runner limits)
      (getterFrame state pointer keyWire (getterAddressCheck ++ getterStoreOwner)
        [.i64 ownerWire, .i32 pointer])
      (getterFrame state pointer ownerWire getterStoreOwner [.i32 pointer]) := by
  let checkCode := Instr.brIf 1 :: getterStoreOwner
  have evaluated : VM.Advances (VM.step pool runner limits)
      (getterFrame state pointer keyWire (getterAddressCheck ++ getterStoreOwner)
        [.i64 ownerWire, .i32 pointer])
      (getterFrame state pointer ownerWire checkCode
        [.i32 (Integer.evalRel .ne (ownerWire &&& 255) 77), .i32 pointer]) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))
  rw [tag] at evaluated
  exact evaluated.trans (.next rfl .refl)

/-- The two owner-record stores preserve the rest of the caller's memory. -/
def OwnerRecordMemory (before after : MemoryState) (pointer : BitVec 32) : Prop :=
  after.bytes.size = before.bytes.size ∧
    ∀ index, pointer.toNat + 16 ≤ index → after.bytes[index]? = before.bytes[index]?

private theorem getterWritesOwnerRecord
    (pool : Module) (runner : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (pointer : BitVec 32) (ownerWire : Word) (mem : MemoryState)
    (visible : state.inst.memory = some mem)
    (bounds : pointer.toNat + 16 ≤ mem.bytes.size)
    (outerLabels : List VM.Label)
    (labeled : state.frame.labels = ⟨.block, some .i64, [.i32 pointer], getterStoreFlag⟩ :: outerLabels) :
    ∃ written final,
      VM.Advances (VM.step pool runner limits)
        (getterFrame state pointer ownerWire getterStoreOwner [.i32 pointer]) final ∧
      final = getterFrame { state with
        inst := { state.inst with memory := some written }
        frame := { state.frame with labels := outerLabels } } pointer ownerWire [.ret] [] ∧
      Memory.loadU 64 8 written.bytes pointer 0 = .ok 1 ∧
      Memory.loadU 64 8 written.bytes pointer 8 = .ok ownerWire ∧
      OwnerRecordMemory mem written pointer := by
  let guestHost := runner
  let step := VM.step pool guestHost limits
  have upperFits : Memory.effectiveAddress pointer 8 + 8 ≤ mem.bytes.size := by
    simp [Memory.effectiveAddress] <;> omega
  obtain ⟨upper, upperStore⟩ : ∃ upper, Memory.store mem.bytes pointer 8 8 ownerWire = .ok upper := by
    unfold Memory.store
    rw [ite_eq_left upperFits]
    exact ⟨_, rfl⟩
  have upperSize := (Memory.store_spec upperStore).1
  have lowerFits : Memory.effectiveAddress pointer 0 + 8 ≤ upper.size := by
    simp [Memory.effectiveAddress]
    omega
  obtain ⟨written, lowerStore⟩ : ∃ written, Memory.store upper pointer 0 8 (1 : Word) = .ok written := by
    unfold Memory.store
    rw [ite_eq_left lowerFits]
    exact ⟨_, rfl⟩
  let upperState := { state with inst := { state.inst with memory := some { mem with bytes := upper } } }
  let stored := { state with
    inst := { state.inst with memory := some { mem with bytes := written } }
    frame := { state.frame with labels := outerLabels } }
  let final := getterFrame stored pointer ownerWire [.ret] []
  have upperStep : step (getterFrame state pointer ownerWire
      [.memory (.store .i64 8 3 8), .const (.i64 1)] [.i64 ownerWire, .i32 pointer, .i32 pointer]) =
      .next (getterFrame upperState pointer ownerWire [.const (.i64 1)] [.i32 pointer]) := by
    exact LendingSupply.ReceiptSubtraction.step_store_i64_with_tail pool guestHost limits
      (getterFrame state pointer ownerWire [] []) mem pointer 8 ownerWire upper
      [.i32 pointer] [.const (.i64 1)] visible upperStore
  let afterLabel := { upperState with frame := { upperState.frame with labels := outerLabels } }
  have leaveLabel : step (getterFrame upperState pointer ownerWire [] [.i64 1, .i32 pointer]) =
      .next (getterFrame afterLabel pointer ownerWire getterStoreFlag [.i64 1, .i32 pointer]) := by
    have ran := VM.end_label_step pool guestHost limits
      (getterFrame upperState pointer ownerWire [] [.i64 1, .i32 pointer])
      ⟨.block, some .i64, [.i32 pointer], getterStoreFlag⟩ outerLabels labeled
    simpa [step, getterFrame, afterLabel, SorobanLean.Wasm.Value.type] using ran
  have lowerStep : step (getterFrame afterLabel pointer ownerWire getterStoreFlag [.i64 1, .i32 pointer]) =
      .next final := by
    have lowerVisible : (getterFrame afterLabel pointer ownerWire [] []).inst.memory =
        some { mem with bytes := upper } := rfl
    have ran := LendingSupply.ReceiptSubtraction.step_store_i64_with_tail pool guestHost limits
      (getterFrame afterLabel pointer ownerWire [] []) { mem with bytes := upper } pointer 0
      1 written [] [.ret] lowerVisible lowerStore
    simpa only [step, getterFrame, getterStoreFlag, final, stored, afterLabel, upperState] using ran
  have flag : Memory.loadU 64 8 written pointer 0 = .ok 1 :=
    LendingSupply.ReceiptSubtraction.load_matches_store pointer 0 1 lowerFits lowerStore
  have addressWord : Memory.loadU 64 8 written pointer 8 = .ok ownerWire := by
    obtain ⟨newSize, _, untouched⟩ := Memory.store_spec lowerStore
    have beforeFits : Memory.effectiveAddress pointer 8 + 8 ≤ upper.size := by omega
    have afterFits : Memory.effectiveAddress pointer 8 + 8 ≤ written.size := by omega
    rw [LendingSupply.ReceiptSubtraction.load_of_equal_bytes upper written pointer 8 beforeFits afterFits]
    · exact LendingSupply.ReceiptSubtraction.load_matches_store pointer 8 ownerWire upperFits upperStore
    · intro index _
      apply untouched
      right
      simp [Memory.effectiveAddress]
  exact ⟨{ mem with bytes := written }, final,
    .next rfl (.next rfl (.next upperStep (.next rfl (.next leaveLabel (.next lowerStep .refl))))),
    rfl, flag, addressWord, (Memory.store_spec lowerStore).1.trans upperSize, by
      intro index beyond
      exact ((Memory.store_spec lowerStore).2.2 index (.inr (by
        simp [Memory.effectiveAddress]; omega))).trans
        ((Memory.store_spec upperStore).2.2 index (.inr (by
          simp [Memory.effectiveAddress]; omega)))⟩

private theorem getterReturns
    (pool : Module) (runner : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (caller : VM.Frame) (callers : List VM.Frame)
    (code : state.frame.code = [.ret]) (noResult : state.frame.result = none)
    (hasCaller : state.callers = caller :: callers) :
    VM.step pool runner limits state = .next { state with frame := caller, callers } := by
  let guestHost := runner
  have returned := VM.return_step pool guestHost limits state []
  have branched := VM.branch_to_function pool guestHost limits state []
  have sameCode : { state with frame := { state.frame with code := [.ret] } } = state := by
    rw [← code]
  dsimp only at returned branched
  rw [sameCode, branched, noResult, hasCaller] at returned
  exact returned

/-- The Pool's checked Wasm getter reads the Owner instance slot and stores
the presence flag and exact address word consumed by the authorization helper.
It then resumes its caller without a stack result. The trace starts in the
getter's existing-owner branch after key construction. -/
private theorem poolOwnerReadWritesRecordWithHost
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGetterChecked pool.core = true)
    (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool.core ctx) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire : Word)
    (ownerId : Auth.ContractId) (deadline : Option UInt32)
    (key : GuestInt256.decode state.host.objects keyWire = .ok ownerKey)
    (room : state.host.objects.size < 2^31)
    (existsOwner : state.host.store (ctx.storage.slot .instance ownerKey) =
      some ⟨⟨.contractAddress ownerId, none⟩, deadline⟩)
    (unsigned : state.host.signedAuthorization = none)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (bounds : pointer.toNat + 16 ≤ mem.bytes.size)
    (outerLabels : List VM.Label)
    (labeled : state.frame.labels = ⟨.block, some .i64, [.i32 pointer], getterStoreFlag⟩ :: outerLabels)
    (caller : VM.Frame) (callers : List VM.Frame)
    (noResult : state.frame.result = none) (hasCaller : state.callers = caller :: callers) :
    ∃ wire objects written final,
      getterBranchAt pool.core = some getterSuccessBranch ∧
      VM.Advances (ownerStep pool.core runner limits)
        (getterFrame state pointer keyWire getterSuccessBranch [.i32 pointer]) final ∧
      final.frame = caller ∧ final.callers = callers ∧
      final.host = ownerReadState state.host objects ∧ final.inst.memory = some written ∧
      final.inst.globals = state.inst.globals ∧
      GuestObjects.readAddress final.host.objects wire = .ok (.contractAddress ownerId) ∧
      Memory.loadU 64 8 written.bytes pointer 0 = .ok 1 ∧
      Memory.loadU 64 8 written.bytes pointer 8 = .ok wire ∧
      objects = state.host.objects.push (.contractAddress ownerId) ∧
      OwnerRecordMemory mem written pointer := by
  obtain ⟨wire, objects, read, decoded, tag, appended⟩ :=
    read_instance_owner ctx state.host state.inst.memory keyWire ownerId deadline key room existsOwner
  let readState := { state with «host» := ownerReadState state.host objects }
  have imported := linked_owner_storage_step pool.core checked ctx runner limits
    state pointer keyWire wire objects unsigned read
  let afterRead := getterFrame readState pointer keyWire (getterAddressCheck ++ getterStoreOwner)
    [.i64 wire, .i32 pointer]
  have readRun : VM.Advances (ownerStep pool.core runner limits)
      (getterFrame state pointer keyWire getterSuccessBranch [.i32 pointer]) afterRead :=
    .next rfl (.next rfl (.next imported .refl))
  have checkedTag := getterChecksOwnerTag pool.core runner.invoke limits readState pointer keyWire wire tag
  obtain ⟨written, ending, stores, rfl, flag, addressWord, memoryFrame⟩ := getterWritesOwnerRecord
    pool.core runner.invoke limits readState pointer wire mem visible bounds outerLabels labeled
  have returned := getterReturns pool.core runner.invoke limits
    (getterFrame { readState with
      inst := { readState.inst with memory := some written }
      frame := { readState.frame with labels := outerLabels } } pointer wire [.ret] [])
    caller callers rfl noResult hasCaller
  exact ⟨wire, objects, written, _, getter_of_checked pool.core checked,
    readRun.trans (checkedTag.trans (stores.trans (.next returned .refl))),
    rfl, rfl, rfl, rfl, rfl, decoded, flag, addressWord, appended, memoryFrame⟩

private theorem borrow_resume_checked {wasm : Module} (checked : poolBorrowOwnerChecked wasm = true) :
    (∃ resume, borrowResumeAt wasm = some resume) ∧
      poolOwnerGateChecked wasm = true ∧ ownerStackPointerChecked wasm = true := by
  simp only [poolBorrowOwnerChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨_, hasResume⟩, gate⟩, stack⟩ := checked
  cases choice : borrowResumeAt wasm with
  | none => simp [choice] at hasResume
  | some resume => exact ⟨⟨resume, rfl⟩, gate, stack⟩

private theorem returns_after_owner_auth
    (wasm : Module) (checked : ownerStackPointerChecked wasm = true)
    (runner : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (caller : VM.Frame) (callers : List VM.Frame)
    (noResult : state.frame.result = none) (hasCaller : state.callers = caller :: callers) :
    let nextGlobals := state.inst.globals.setIfInBounds 0 (.i32 (pointer + 16))
    VM.Advances (VM.step wasm runner limits)
      (atCode state pointer afterAuthorization [.i64 SorobanLean.Host.Value.fromVoid])
      { state with frame := caller, callers, inst := { state.inst with globals := nextGlobals } } := by
  intro nextGlobals
  obtain ⟨decl, found, mutable, type⟩ : ∃ decl, wasm.globals[0]? = some decl ∧
      decl.mutable = true ∧ decl.init.type = .i32 := by
    cases result : wasm.globals[0]? with
    | none => simp [ownerStackPointerChecked, result] at checked
    | some decl =>
      refine ⟨decl, rfl, ?_⟩
      simpa [ownerStackPointerChecked, result, Bool.and_eq_true, beq_iff_eq] using checked
  let restored := { state with inst := { state.inst with globals := nextGlobals } }
  let guestHost := runner
  have writesGlobal :
      VM.step wasm runner limits (atCode state pointer [.globalSet 0, .ret] [.i32 (pointer + 16)]) =
        .next (atCode restored pointer [.ret]) := by
    have effect := VM.global_set_step wasm guestHost limits
      (atCode state pointer [] [.i32 (pointer + 16)]) [.ret] 0
    have sameType : decl.init.type = (SorobanLean.Wasm.Value.i32 (pointer + 16)).type := type
    simpa [guestHost, atCode, restored, nextGlobals, found, mutable, sameType] using effect
  have resumed := getterReturns wasm runner limits (atCode restored pointer [.ret])
    caller callers rfl noResult hasCaller
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next writesGlobal (.next resumed .refl)))))

private def ownerLookupFrame (pointer : BitVec 32) (rest : List Instr) : VM.Frame :=
  { result := none, locals := #[.i32 pointer], code := ownerFlagBranch rest }

private def getterOuterLabel : VM.Label := ⟨.block, none, [], [.unreachable]⟩

def ownerPresenceState (state : GuestLedger.State) : GuestLedger.State :=
  ownerReadState state state.objects

private def ownerGetterStart (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (keyWire : Word) (rest : List Instr) (caller : VM.Frame) (callers : List VM.Frame) :
    VM.State GuestLedger.State :=
  { state with
    frame := {
      result := none
      stack := [.i32 pointer]
      locals := #[.i32 pointer, .i64 keyWire]
      code := getterSuccessBranch
      labels := [
        ⟨.block, some .i64, [.i32 pointer], getterStoreFlag⟩,
        getterOuterLabel] }
    callers := ownerLookupFrame pointer rest :: caller :: callers }

private def beforeOwnerPresence (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (rest : List Instr) (caller : VM.Frame) (callers : List VM.Frame) : VM.State GuestLedger.State :=
  let entry := ownerGetterStart state pointer 0 rest caller callers
  { entry with frame := { entry.frame with labels := [getterOuterLabel] } }

/-- The checked owner getter continuation immediately after Owner key construction.
The outer caller is the instruction following the common authorization helper. -/
def ownerPresenceStart (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (keyWire : Word) (rest : List Instr) (caller : VM.Frame) (callers : List VM.Frame) :
    VM.State GuestLedger.State :=
  getterFrame (beforeOwnerPresence state pointer rest caller callers)
    pointer 0 beforePresenceCall [.i64 keyWire, .i32 pointer]

private theorem ownerReachesAuth
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (getter : poolOwnerGetterChecked pool.core = true)
    (presence : poolOwnerPresenceChecked pool.core = true)
    (gate : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool.core ctx) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire : Word)
    (ownerId : Auth.ContractId) (deadline : Option UInt32)
    (key : GuestInt256.decode state.host.objects keyWire = .ok ownerKey)
    (room : state.host.objects.size < 2^31)
    (existsOwner : state.host.store (ctx.storage.slot .instance ownerKey) =
      some ⟨⟨.contractAddress ownerId, none⟩, deadline⟩)
    (unsigned : state.host.signedAuthorization = none)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (bounds : pointer.toNat + 16 ≤ mem.bytes.size)
    (localRoom : 2 ≤ limits.locals)
    (caller : VM.Frame) (callers : List VM.Frame) :
    ∃ rest ready wire objects written,
      afterLookup pool.core = some (presentOwnerBranch, rest) ∧
      VM.Advances (ownerStep pool.core runner limits)
        (getterFrame (beforeOwnerPresence state pointer rest caller callers)
          pointer 0 beforePresenceCall [.i64 keyWire, .i32 pointer])
        (atCode ready pointer presentOwnerBranch) ∧
      ready.frame.result = none ∧ ready.callers = caller :: callers ∧
      ready.host = ownerReadState (ownerPresenceState state.host) objects ∧ ready.inst.memory = some written ∧
      ready.inst.globals = state.inst.globals ∧
      GuestObjects.readAddress ready.host.objects wire = .ok (.contractAddress ownerId) ∧
      Memory.loadU 64 8 written.bytes pointer 8 = .ok wire ∧
      objects = state.host.objects.push (.contractAddress ownerId) ∧
      OwnerRecordMemory mem written pointer := by
  obtain ⟨rest, lookup⟩ := owner_lookup_continuation pool.core gate
  let before := beforeOwnerPresence state pointer rest caller callers
  let projected := { state with «host» := ownerPresenceState state.host }
  let beginGetter := ownerGetterStart projected pointer keyWire rest caller callers
  have present := (poolOwnerPresenceSelectsGetterWithHost pool getter presence ctx runner limits before
    pointer keyWire ⟨⟨.contractAddress ownerId, none⟩, deadline⟩ key existsOwner unsigned localRoom).2
  have projectedOwner : projected.host.store (ctx.storage.slot .instance ownerKey) =
      some ⟨⟨.contractAddress ownerId, none⟩, deadline⟩ := by
    change GuestExecutableStorage.projectStorage state.host.contractTtl state.host.store
      (ctx.storage.slot .instance ownerKey) = _
    exact (GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl).trans existsOwner
  obtain ⟨wire, objects, written, returned, _, getRun, returnFrame, returnCallers, returnHost,
      returnMemory, returnGlobals, decoded, flag, ownerWord, appended, memoryFrame⟩ :=
    poolOwnerReadWritesRecordWithHost pool getter ctx runner limits beginGetter pointer keyWire ownerId
      deadline key room projectedOwner unsigned mem visible bounds [getterOuterLabel]
      rfl (ownerLookupFrame pointer rest) (caller :: callers) rfl rfl
  obtain ⟨other, found, chose⟩ :=
    poolOwnerSelectsPresentBranchWithHost pool gate runner.invoke limits returned pointer written returnMemory flag
  have actual : (presentOwnerBranch, rest) = (presentOwnerBranch, other) :=
    Option.some.inj (lookup.symm.trans found)
  have same : rest = other := congrArg Prod.snd actual
  subst other
  have beginsContinuation : atCode returned pointer (ownerFlagBranch rest) = returned := by
    cases returned with
    | mk frame scopes inst effects =>
      have sameFrame : frame = ownerLookupFrame pointer rest := returnFrame
      subst frame
      rfl
  rw [beginsContinuation] at chose
  let ready := { returned with frame := { returned.frame with
    labels := ⟨.block, none, [], rest⟩ :: returned.frame.labels } }
  have voidHelper : ready.frame.result = none := by
    change returned.frame.result = none
    rw [returnFrame]
    rfl
  exact ⟨rest, ready, wire, objects, written, lookup, present.trans (getRun.trans chose), voidHelper,
    returnCallers, returnHost, returnMemory, returnGlobals, decoded, ownerWord, appended, memoryFrame⟩

/-- On the ordinary linked Pool frame, a stored presence flag selects the owner authorization branch. -/
theorem poolOwnerSelectsPresentBranch
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (present : Memory.loadU 64 8 mem.bytes pointer 0 = .ok 1) :
    ∃ rest, afterLookup pool.core = some (presentOwnerBranch, rest) ∧
      let entered := { state with frame := { state.frame with
        labels := ⟨.block, none, [], rest⟩ :: state.frame.labels } }
      VM.Advances (stepAt pool.core 28 ctx nested limits)
        (atCode state pointer (ownerFlagBranch rest)) (atCode entered pointer presentOwnerBranch) := by
  exact poolOwnerSelectsPresentBranchWithHost pool checked (ordinaryOwnerFrame pool.core 28 ctx
    nested).invoke limits state pointer mem visible present

/-- The ordinary linked Pool frame accepts the authenticated direct Controller invoker. -/
theorem poolOwnerAllowsDirectInvoker
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (owner : Word)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (read : Memory.loadU 64 8 mem.bytes pointer 8 = .ok owner)
    (unsigned : state.host.signedAuthorization = none)
    (current invoker : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (contractFrame : invoker.isContractCall = true)
    (decoded : GuestObjects.readAddress state.host.objects owner = .ok (.contractAddress invoker.contract)) :
    poolOwnerBranch pool.core = some presentOwnerBranch ∧
    VM.Advances (stepAt pool.core 28 ctx nested limits)
      (atCode state pointer presentOwnerBranch)
      (atCode state pointer afterAuthorization [.i64 SorobanLean.Host.Value.fromVoid]) := by
  exact poolOwnerAllowsDirectInvokerWithHost pool checked ctx (ordinaryOwnerFrame pool.core 28 ctx
    nested) limits state pointer owner mem visible read unsigned current invoker ancestors frames
    contractFrame decoded

/-- The ordinary linked Pool frame traps on a non-invoker without a grant. -/
theorem poolOwnerRejectsUngrantedInvoker
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (owner : Word)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (read : Memory.loadU 64 8 mem.bytes pointer 8 = .ok owner)
    (unsigned : state.host.signedAuthorization = none)
    (ownerId : Auth.ContractId) (current invoker : Auth.Invocation RuntimeVal)
    (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (decoded : GuestObjects.readAddress state.host.objects owner = .ok (.contractAddress ownerId))
    (different : invoker.contract ≠ ownerId)
    (ungranted : InvokerAuth.consumeFirst current.contract ownerId .current
      state.host.auth.invokerTrackers = none) :
    poolOwnerBranch pool.core = some presentOwnerBranch ∧
    VM.Terminates (stepAt pool.core 28 ctx nested limits)
      (atCode state pointer presentOwnerBranch) 3 (.error (GuestAuth.authTrap .invalidAction))
      (atCode state pointer afterAuthorization [.i64 owner]) := by
  exact poolOwnerRejectsUngrantedInvokerWithHost pool checked ctx (ordinaryOwnerFrame pool.core 28 ctx
    nested) limits state pointer owner mem visible read unsigned ownerId current invoker ancestors frames
    decoded different ungranted

/-- The ordinary linked Pool frame selects the existing-owner getter branch. -/
theorem poolOwnerPresenceSelectsGetter
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (getter : poolOwnerGetterChecked pool.core = true)
    (checked : poolOwnerPresenceChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire : Word)
    (row : Storage.Entry GuestObjects.VectorEntry)
    (key : GuestInt256.decode state.host.objects keyWire = .ok ownerKey)
    (existsOwner : state.host.store (ctx.storage.slot .instance ownerKey) = some row)
    (unsigned : state.host.signedAuthorization = none)
    (localRoom : 2 ≤ limits.locals) :
    let projected := { state with «host» := ownerReadState state.host state.host.objects }
    let selected := { projected with frame := { projected.frame with
      labels := ⟨.block, some .i64, [.i32 pointer], getterStoreFlag⟩ :: state.frame.labels } }
    getterBranchAt pool.core = some getterSuccessBranch ∧
    VM.Advances (stepAt pool.core 28 ctx nested limits)
      (getterFrame state pointer 0 beforePresenceCall [.i64 keyWire, .i32 pointer])
      (getterFrame selected pointer keyWire getterSuccessBranch [.i32 pointer]) := by
  exact poolOwnerPresenceSelectsGetterWithHost pool getter checked ctx (ordinaryOwnerFrame pool.core 28
    ctx nested) limits state pointer keyWire row key existsOwner unsigned localRoom

/-- The ordinary linked Pool frame reads the Owner slot and writes the scratch record consumed by the caller. -/
theorem poolOwnerReadWritesRecord
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGetterChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire : Word)
    (ownerId : Auth.ContractId) (deadline : Option UInt32)
    (key : GuestInt256.decode state.host.objects keyWire = .ok ownerKey)
    (room : state.host.objects.size < 2^31)
    (existsOwner : state.host.store (ctx.storage.slot .instance ownerKey) =
      some ⟨⟨.contractAddress ownerId, none⟩, deadline⟩)
    (unsigned : state.host.signedAuthorization = none)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (bounds : pointer.toNat + 16 ≤ mem.bytes.size)
    (outerLabels : List VM.Label)
    (labeled : state.frame.labels = ⟨.block, some .i64, [.i32 pointer], getterStoreFlag⟩ :: outerLabels)
    (caller : VM.Frame) (callers : List VM.Frame)
    (noResult : state.frame.result = none) (hasCaller : state.callers = caller :: callers) :
    ∃ wire objects written final,
      getterBranchAt pool.core = some getterSuccessBranch ∧
      VM.Advances (stepAt pool.core 28 ctx nested limits)
        (getterFrame state pointer keyWire getterSuccessBranch [.i32 pointer]) final ∧
      final.frame = caller ∧ final.callers = callers ∧
      final.host = ownerReadState state.host objects ∧ final.inst.memory = some written ∧
      final.inst.globals = state.inst.globals ∧
      GuestObjects.readAddress final.host.objects wire = .ok (.contractAddress ownerId) ∧
      Memory.loadU 64 8 written.bytes pointer 0 = .ok 1 ∧
      Memory.loadU 64 8 written.bytes pointer 8 = .ok wire := by
  obtain ⟨wire, objects, written, final, branch, trace, frame, callersEq, hostEq, memEq, globals,
      decoded, flag, value, _, _⟩ := poolOwnerReadWritesRecordWithHost pool checked ctx
    (ordinaryOwnerFrame pool.core 28 ctx nested) limits state pointer keyWire ownerId deadline key
    room existsOwner unsigned mem visible bounds outerLabels labeled caller callers noResult hasCaller
  exact ⟨wire, objects, written, final, branch, trace, frame, callersEq, hostEq, memEq, globals, decoded, flag, value⟩

/-- After building the Owner key, the checked Pool helper reads the instance
owner, authorizes its direct invoker and resumes the exact saved caller.
The same proof applies to the outer contract frame and to a linked child
frame whose three owner imports route to the ordinary ledger handler. -/
theorem poolOwnerResumesCaller
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (gate : poolOwnerGateChecked pool.core = true)
    (stack : ownerStackPointerChecked pool.core = true)
    (getter : poolOwnerGetterChecked pool.core = true)
    (presence : poolOwnerPresenceChecked pool.core = true)
    (ctx : GuestLedger.Context) (runner : OwnerFrameHost pool.core ctx) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire : Word)
    (deadline : Option UInt32)
    (current invoker : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (contractFrame : invoker.isContractCall = true)
    (key : GuestInt256.decode state.host.objects keyWire = .ok ownerKey)
    (room : state.host.objects.size < 2^31)
    (existsOwner : state.host.store (ctx.storage.slot .instance ownerKey) =
      some ⟨⟨.contractAddress invoker.contract, none⟩, deadline⟩)
    (unsigned : state.host.signedAuthorization = none)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (bounds : pointer.toNat + 16 ≤ mem.bytes.size)
    (localRoom : 2 ≤ limits.locals)
    (caller : VM.Frame) (callers : List VM.Frame) :
    ∃ rest objects written final,
      afterLookup pool.core = some (presentOwnerBranch, rest) ∧
      VM.Advances (VM.step pool.core runner.invoke limits)
        (ownerPresenceStart state pointer keyWire rest caller callers) final ∧
      final.frame = caller ∧ final.callers = callers ∧
      final.host = ownerReadState (ownerPresenceState state.host) objects ∧
      final.inst.memory = some written ∧
      final.inst.globals = state.inst.globals.setIfInBounds 0 (.i32 (pointer + 16)) ∧
      objects = state.host.objects.push (.contractAddress invoker.contract) ∧
      OwnerRecordMemory mem written pointer := by
  obtain ⟨rest, ready, wire, objects, written, lookup, dispatch, noResult, hasCaller,
      authHost, newMem, newGlobals, decoded, ownerWord, appended, memoryFrame⟩ :=
    ownerReachesAuth pool getter presence gate ctx runner limits state pointer keyWire invoker.contract
      deadline key room existsOwner unsigned mem visible bounds localRoom caller callers
  have readyUnsigned : ready.host.signedAuthorization = none := by rw [authHost]; exact unsigned
  have readyFrames : ready.host.auth.frames = current :: invoker :: ancestors := by
    rw [authHost]
    exact frames
  have authorized := (poolOwnerAllowsDirectInvokerWithHost pool gate ctx runner limits ready pointer
    wire written newMem ownerWord readyUnsigned current invoker ancestors readyFrames contractFrame decoded).2
  have resumed := returns_after_owner_auth pool.core stack runner.invoke limits ready pointer
    caller callers noResult hasCaller
  refine ⟨rest, objects, written, _, lookup, dispatch.trans (authorized.trans resumed),
    rfl, rfl, authHost, newMem, ?_, appended, memoryFrame⟩
  change ready.inst.globals.setIfInBounds 0 (.i32 (pointer + 16)) = _
  rw [newGlobals]

/-- From the computed Owner key, the released getter checks the instance slot,
reads the owner and reaches linked authorization. A matching direct invoker
resumes the released borrow continuation. -/
theorem poolBorrowOwnerResumesAuthorized
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (borrow : poolBorrowOwnerChecked pool.core = true)
    (getter : poolOwnerGetterChecked pool.core = true)
    (presence : poolOwnerPresenceChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire : Word)
    (deadline : Option UInt32)
    (current invoker : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (contractFrame : invoker.isContractCall = true)
    (key : GuestInt256.decode state.host.objects keyWire = .ok ownerKey)
    (room : state.host.objects.size < 2^31)
    (existsOwner : state.host.store (ctx.storage.slot .instance ownerKey) =
      some ⟨⟨.contractAddress invoker.contract, none⟩, deadline⟩)
    (unsigned : state.host.signedAuthorization = none)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (bounds : pointer.toNat + 16 ≤ mem.bytes.size)
    (localRoom : 2 ≤ limits.locals)
    (borrowFrame : VM.Frame) (callers : List VM.Frame) :
    ∃ resume rest objects written final,
      borrowResumeAt pool.core = some resume ∧
      afterLookup pool.core = some (presentOwnerBranch, rest) ∧
      VM.Advances (stepAt pool.core 28 ctx nested limits)
        (getterFrame (beforeOwnerPresence state pointer rest { borrowFrame with code := resume } callers)
          pointer 0 beforePresenceCall [.i64 keyWire, .i32 pointer]) final ∧
      final.frame = { borrowFrame with code := resume } ∧ final.callers = callers ∧
      final.host = ownerReadState (ownerPresenceState state.host) objects ∧ final.inst.memory = some written ∧
      final.inst.globals = state.inst.globals.setIfInBounds 0 (.i32 (pointer + 16)) := by
  obtain ⟨⟨resume, actualResume⟩, gate, stack⟩ := borrow_resume_checked borrow
  obtain ⟨rest, objects, written, final, lookup, trace, frameEq, callersEq, hostEq, memEq, globals, _, _⟩ :=
    poolOwnerResumesCaller pool gate stack getter presence
    ctx (ordinaryOwnerFrame pool.core 28 ctx nested) limits state pointer keyWire deadline current
    invoker ancestors frames contractFrame key room existsOwner unsigned mem visible bounds localRoom
    { borrowFrame with code := resume } callers
  exact ⟨resume, rest, objects, written, final, actualResume, lookup, trace, frameEq, callersEq, hostEq, memEq, globals⟩

/-- On the same checked lookup path, a different invoker without an owner
grant traps at require_auth before the borrow continuation can run. -/
theorem poolBorrowOwnerTrapsBeforeResume
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (borrow : poolBorrowOwnerChecked pool.core = true)
    (getter : poolOwnerGetterChecked pool.core = true)
    (presence : poolOwnerPresenceChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (keyWire : Word)
    (deadline : Option UInt32) (ownerId : Auth.ContractId)
    (current invoker : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (different : invoker.contract ≠ ownerId)
    (ungranted : InvokerAuth.consumeFirst current.contract ownerId .current
      state.host.auth.invokerTrackers = none)
    (key : GuestInt256.decode state.host.objects keyWire = .ok ownerKey)
    (room : state.host.objects.size < 2^31)
    (existsOwner : state.host.store (ctx.storage.slot .instance ownerKey) =
      some ⟨⟨.contractAddress ownerId, none⟩, deadline⟩)
    (unsigned : state.host.signedAuthorization = none)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (bounds : pointer.toNat + 16 ≤ mem.bytes.size)
    (localRoom : 2 ≤ limits.locals)
    (borrowFrame : VM.Frame) (callers : List VM.Frame) :
    ∃ resume rest steps objects written final,
      borrowResumeAt pool.core = some resume ∧
      afterLookup pool.core = some (presentOwnerBranch, rest) ∧
      VM.Terminates (stepAt pool.core 28 ctx nested limits)
        (getterFrame (beforeOwnerPresence state pointer rest { borrowFrame with code := resume } callers)
          pointer 0 beforePresenceCall [.i64 keyWire, .i32 pointer])
        steps (.error (GuestAuth.authTrap .invalidAction)) final ∧
      final.callers = { borrowFrame with code := resume } :: callers ∧
      final.host = ownerReadState (ownerPresenceState state.host) objects ∧ final.inst.memory = some written ∧
      final.inst.globals = state.inst.globals := by
  obtain ⟨⟨resume, actualResume⟩, gate, _⟩ := borrow_resume_checked borrow
  let caller := { borrowFrame with code := resume }
  obtain ⟨rest, ready, wire, objects, written, lookup, dispatch, _, hasCaller,
      authHost, newMem, newGlobals, decoded, ownerWord, _, _⟩ :=
    ownerReachesAuth pool getter presence gate ctx (ordinaryOwnerFrame pool.core 28 ctx nested) limits state pointer keyWire ownerId
      deadline key room existsOwner unsigned mem visible bounds localRoom caller callers
  have readyUnsigned : ready.host.signedAuthorization = none := by rw [authHost]; exact unsigned
  have readyFrames : ready.host.auth.frames = current :: invoker :: ancestors := by
    rw [authHost]
    exact frames
  have readyUngranted : InvokerAuth.consumeFirst current.contract ownerId .current
      ready.host.auth.invokerTrackers = none := by rw [authHost]; exact ungranted
  have denied := (poolOwnerRejectsUngrantedInvoker pool gate ctx nested limits ready pointer wire written
    newMem ownerWord readyUnsigned ownerId current invoker ancestors readyFrames decoded different readyUngranted).2
  obtain ⟨count, terminated⟩ := dispatch.thenTerminates denied
  exact ⟨resume, rest, count, objects, written, _, actualResume, lookup, terminated,
    hasCaller, authHost, newMem, newGlobals⟩

/-- The frame in f128 where the compiled key constructor returns. -/
def ownerKeyBuilderCaller (pointer : BitVec 32) : VM.Frame :=
  { result := none, locals := #[.i32 pointer, .i64 0], stack := [.i32 pointer],
    code := beforePresenceCall, labels := [getterOuterLabel] }

/-- The saved frames beneath the compiled Owner key constructor. -/
def ownerKeyBuilderCallers (pointer : BitVec 32) (rest : List Instr)
    (caller : VM.Frame) (callers : List VM.Frame) : List VM.Frame :=
  ownerKeyBuilderCaller pointer :: ownerLookupFrame pointer rest :: caller :: callers

def ownerContinuationRest (wasm : Module) : Option (List Instr) :=
  (afterLookup wasm).map Prod.snd

theorem owner_key_return_is_presence (base : VM.State GuestLedger.State)
    (pointer : BitVec 32) (wire : Word) (rest : List Instr) (caller : VM.Frame) (callers : List VM.Frame) :
    {base with
      frame := {ownerKeyBuilderCaller pointer with stack := [.i64 wire, .i32 pointer]}
      callers := (ownerKeyBuilderCallers pointer rest caller callers).tail} =
    ownerPresenceStart base pointer wire rest caller callers := rfl

private def ownerAlloc : List Instr :=
  [.globalGet 0, .const (.i32 16), .numeric (.bin .i32 .sub), .localTee 0, .globalSet 0]

private def ownerEnterGetter : List Instr := [.localGet 0, .call 128]

private theorem ownerEntryBody (fn : Function) (rest : List Instr)
    (decoded : ownerLookupContinuation fn.body = some (presentOwnerBranch, rest)) :
    fn.body = ownerAlloc ++ ownerEnterGetter ++ ownerFlagBranch rest := by
  unfold ownerLookupContinuation at decoded
  split at decoded
  next allocation offset flag branch tail =>
    split at decoded
    · rename_i shape
      obtain ⟨rfl, rfl, rfl⟩ := shape
      simp only [Option.some.injEq, Prod.mk.injEq] at decoded
      obtain ⟨rfl, rfl⟩ := decoded
      exact tail
    · contradiction
  next => contradiction

private theorem ownerAllocatesScratch (wasm : Module) (runner : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : GuestLedger.State)
    (caller : VM.Frame) (callers : List VM.Frame) (next : List Instr) (base : BitVec 32)
    (stack : inst.globals[0]? = some (.i32 base))
    (global : Global) (found : wasm.globals[0]? = some global)
    (mutable : global.mutable = true) (typed : global.init.type = .i32) :
    let ptr := base - 16
    let entered : VM.State GuestLedger.State := {
      frame := { result := none, locals := #[.i32 0], code := ownerAlloc ++ next }
      callers := caller :: callers, inst, «host» := initial }
    let allocated : VM.State GuestLedger.State := {
      frame := { result := none, locals := #[.i32 ptr], code := next }
      callers := caller :: callers
      inst := { inst with globals := inst.globals.setIfInBounds 0 (.i32 ptr) }
      «host» := initial }
    VM.Advances (VM.step wasm runner limits) entered allocated := by
  intro ptr entered allocated
  let step := VM.step wasm runner limits
  let store := Instr.globalSet 0 :: next
  let tee := Instr.localTee 0 :: store
  let sub := Instr.numeric (.bin .i32 .sub) :: tee
  let load := Instr.const (.i32 16) :: sub
  let after (code : List Instr) (values : List SorobanLean.Wasm.Value) (localValue : BitVec 32) :=
    { entered with frame := { entered.frame with code, stack := values, locals := #[.i32 localValue] } }
  have readSP : step entered = .next (after load [.i32 base] 0) := by
    have read := VM.global_get_step wasm runner limits entered load 0
    simpa [step, entered, ownerAlloc, load, sub, tee, store, stack, after] using read
  have pushSize : step (after load [.i32 base] 0) = .next (after sub [.i32 16, .i32 base] 0) :=
    VM.constant_step wasm runner limits (after [] [.i32 base] 0) (.i32 16) sub
  have subtract : step (after sub [.i32 16, .i32 base] 0) = .next (after tee [.i32 ptr] 0) := by
    exact VM.numeric_step wasm runner limits (after [] [] 0) (.bin .i32 .sub)
      [.i32 16, .i32 base] [.i32 ptr] tee rfl
  have save : step (after tee [.i32 ptr] 0) = .next (after store [.i32 ptr] ptr) := by
    have moved := VM.local_write_step wasm runner limits (after [] [.i32 ptr] 0) store 0 true
    simpa [step, after, tee, SorobanLean.Wasm.Value.type] using moved
  have updateSP : step (after store [.i32 ptr] ptr) = .next allocated := by
    have moved := VM.global_set_step wasm runner limits (after [] [.i32 ptr] ptr) next 0
    have matching : global.init.type = (SorobanLean.Wasm.Value.i32 ptr).type := typed
    simpa [step, after, store, entered, allocated, found, mutable, matching] using moved
  exact .next readSP (.next pushSize (.next subtract (.next save (.next updateSP .refl))))

private def getterEntryCode : List Instr :=
  [.block none (.localGet 0 :: .call 123 :: beforePresenceCall), .unreachable]

private def getterEntryType : FuncType := ⟨#[.i32], none⟩
private def ownerKeyBuilderType : FuncType := ⟨#[], some .i64⟩

/-- Check the defined f128 getter and f123 key-builder signatures and locals. -/
def poolOwnerOpeningChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 123 ∧ (VM.functionType wasm 128).toOption = some getterEntryType ∧
    (VM.functionType wasm 123).toOption = some ownerKeyBuilderType) &&
  (wasm.functions[128 - wasm.imports.size]?).any (fun getter => getter.locals == #[(1, .i64)]) &&
  (wasm.functions[123 - wasm.imports.size]?).any (fun builder => builder.locals == #[(1, .i32), (1, .i64)])

theorem poolOwnerOpeningShape_of_check {wasm : Module} (checked : poolOwnerOpeningChecked wasm = true) :
    ∃ getter builder, wasm.imports.size ≤ 123 ∧
      wasm.functions[128 - wasm.imports.size]? = some getter ∧
      VM.functionType wasm 128 = .ok ⟨#[.i32], none⟩ ∧ getter.locals = #[(1, .i64)] ∧
      wasm.functions[123 - wasm.imports.size]? = some builder ∧
      VM.functionType wasm 123 = .ok ⟨#[], some .i64⟩ ∧ builder.locals = #[(1, .i32), (1, .i64)] := by
  simp only [poolOwnerOpeningChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨abi, getterCheck⟩, builderCheck⟩ := checked
  obtain ⟨defined, getterABI, builderABI⟩ := of_decide_eq_true abi
  obtain ⟨getter, getterFound, getterLocals⟩ := (Option.any_eq_true _ _).mp getterCheck
  obtain ⟨builder, builderFound, builderLocals⟩ := (Option.any_eq_true _ _).mp builderCheck
  have getterType : VM.functionType wasm 128 = .ok getterEntryType := by
    cases found : VM.functionType wasm 128 <;> simp_all [Except.toOption]
  have builderType : VM.functionType wasm 123 = .ok ownerKeyBuilderType := by
    cases found : VM.functionType wasm 123 <;> simp_all [Except.toOption]
  exact ⟨getter, builder, defined, getterFound, getterType, (beq_iff_eq.mp getterLocals),
    builderFound, builderType, (beq_iff_eq.mp builderLocals)⟩

private theorem getterEntryBody (getter : Function)
    (decoded : ownerGetterBranch getter.body = some getterSuccessBranch) :
    getter.body = getterEntryCode := by
  unfold ownerGetterBranch at decoded
  split at decoded
  next a b c d tail =>
    split at decoded
    · rename_i shape
      obtain ⟨rfl, rfl, rfl⟩ := shape
      cases decoded
      exact tail
    · contradiction
  next => contradiction

private theorem ownerCallsKeyBuilder (wasm : Module) (runner : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : GuestLedger.State)
    (caller : VM.Frame) (callers : List VM.Frame) (rest : List Instr) (ptr : BitVec 32)
    (getter builder : Function) (definedBuilder : wasm.imports.size ≤ 123)
    (getterFound : wasm.functions[128 - wasm.imports.size]? = some getter)
    (getterType : VM.functionType wasm 128 = .ok getterEntryType)
    (getterLocals : getter.locals = #[(1, .i64)])
    (getterBody : getter.body = getterEntryCode)
    (builderFound : wasm.functions[123 - wasm.imports.size]? = some builder)
    (builderType : VM.functionType wasm 123 = .ok ownerKeyBuilderType)
    (builderLocals : builder.locals = #[(1, .i32), (1, .i64)])
    (localRoom : 2 ≤ limits.locals) :
    let started : VM.State GuestLedger.State :=
      { frame := { result := none, locals := #[.i32 ptr], code := ownerEnterGetter ++ ownerFlagBranch rest }
        callers := caller :: callers, inst, «host» := initial }
    let paused : VM.Frame :=
      { result := none, locals := #[.i32 ptr, .i64 0], stack := [.i32 ptr],
        code := beforePresenceCall, labels := [getterOuterLabel] }
    let final : VM.State GuestLedger.State :=
      { frame := { result := some .i64, locals := #[.i32 0, .i64 0], code := builder.body }
        callers := paused :: ownerLookupFrame ptr rest :: caller :: callers, inst, «host» := initial }
    VM.Advances (VM.step wasm runner limits) started final := by
  intro started paused final
  let step := VM.step wasm runner limits
  let pushed := { started with frame := { started.frame with
    stack := [.i32 ptr], code := .call 128 :: ownerFlagBranch rest } }
  let entered := { started with
    frame := { result := none, locals := #[.i32 ptr, .i64 0], code := getter.body }
    callers := ownerLookupFrame ptr rest :: started.callers }
  let beforeKey := { entered with frame := { entered.frame with
    labels := [getterOuterLabel], code := .call 123 :: beforePresenceCall
    stack := [.i32 ptr] } }
  have push : step started = .next pushed := by
    have moved := VM.local_get_step wasm runner limits started (.call 128 :: ownerFlagBranch rest) 0
    simpa [step, started, pushed, ownerEnterGetter] using moved
  have getter : step pushed = .next entered := by
    have defined : wasm.imports.size ≤ 128 := by omega
    have moved := VM.call_defined_step wasm runner limits pushed (ownerFlagBranch rest)
      128 getterEntryType getter defined getterFound getterType
    have capacity : ¬ limits.locals < 2 := Nat.not_lt.mpr localRoom
    simpa [step, started, pushed, entered, ownerLookupFrame, getterEntryType, getterLocals,
      SorobanLean.Wasm.Value.type, ValType.zero, capacity] using moved
  have inside : step entered = .next { beforeKey with frame := { beforeKey.frame with
      code := .localGet 0 :: .call 123 :: beforePresenceCall, stack := [] } } := by
    have moved := VM.block_step wasm runner limits entered none
      (.localGet 0 :: .call 123 :: beforePresenceCall) [.unreachable]
    simpa [step, entered, beforeKey, getterBody, getterEntryCode, getterOuterLabel] using moved
  have pushAgain : step { beforeKey with frame := { beforeKey.frame with
      code := .localGet 0 :: .call 123 :: beforePresenceCall, stack := [] } } = .next beforeKey := by
    have moved := VM.local_get_step wasm runner limits { beforeKey with
      frame := { beforeKey.frame with stack := [] } } (.call 123 :: beforePresenceCall) 0
    simpa [step, beforeKey, entered] using moved
  have callKey : step beforeKey = .next final := by
    have moved := VM.call_defined_step wasm runner limits beforeKey beforePresenceCall
      123 ownerKeyBuilderType builder definedBuilder builderFound builderType
    have capacity : ¬ limits.locals < 2 := Nat.not_lt.mpr localRoom
    simpa [step, beforeKey, entered, started, final, paused, ownerKeyBuilderType, builderLocals,
      ValType.zero, capacity] using moved
  exact .next push (.next getter (.next inside (.next pushAgain (.next callKey .refl))))

/-- The common Pool helper allocates its owner record and enters the actual
Owner key builder, saving the exact getter and owner continuations. -/
theorem poolOwnerEntersKeyBuilder {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (gate : poolOwnerGateChecked pool.core = true)
    (stackCheck : ownerStackPointerChecked pool.core = true)
    (runner : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State)
    (caller : VM.Frame) (callers : List VM.Frame) (base : BitVec 32)
    (stack : inst.globals[0]? = some (.i32 base)) (localRoom : 2 ≤ limits.locals)
    (owner getter builder : Function) (defined : pool.core.imports.size ≤ 123)
    (ownerFound : pool.core.functions[125 - pool.core.imports.size]? = some owner)
    (getterFound : pool.core.functions[128 - pool.core.imports.size]? = some getter)
    (getterType : VM.functionType pool.core 128 = .ok getterEntryType)
    (getterLocals : getter.locals = #[(1, .i64)])
    (getterCheck : poolOwnerGetterChecked pool.core = true)
    (builderFound : pool.core.functions[123 - pool.core.imports.size]? = some builder)
    (builderType : VM.functionType pool.core 123 = .ok ownerKeyBuilderType)
    (builderLocals : builder.locals = #[(1, .i32), (1, .i64)]) :
    ∃ rest, afterLookup pool.core = some (presentOwnerBranch, rest) ∧
      let ptr := base - 16
      let started : VM.State GuestLedger.State :=
        { frame := { result := none, locals := #[.i32 0], code := owner.body }
          callers := caller :: callers, inst, «host» := initial }
      let paused : VM.Frame :=
        { result := none, locals := #[.i32 ptr, .i64 0], stack := [.i32 ptr],
          code := beforePresenceCall, labels := [getterOuterLabel] }
      let final : VM.State GuestLedger.State :=
        { frame := { result := some .i64, locals := #[.i32 0, .i64 0], code := builder.body }
          callers := paused :: ownerLookupFrame ptr rest :: caller :: callers
          inst := { inst with globals := inst.globals.setIfInBounds 0 (.i32 ptr) }
          «host» := initial }
      VM.Advances (VM.step pool.core runner limits) started final := by
  obtain ⟨rest, lookup⟩ := owner_lookup_continuation pool.core gate
  refine ⟨rest, lookup, ?_⟩
  obtain ⟨decl, globalFound, mutable, typed⟩ : ∃ decl, pool.core.globals[0]? = some decl ∧
      decl.mutable = true ∧ decl.init.type = .i32 := by
    cases found : pool.core.globals[0]? with
    | none => simp [ownerStackPointerChecked, found] at stackCheck
    | some decl =>
      exact ⟨decl, rfl, by
        simpa [ownerStackPointerChecked, found, Bool.and_eq_true, beq_iff_eq] using stackCheck⟩
  have notImported : ¬ 125 < pool.core.imports.size := by omega
  have ownerDecoded : ownerLookupContinuation owner.body = some (presentOwnerBranch, rest) := by
    simpa [afterLookup, bodyAt, notImported, ownerFound] using lookup
  have getterNotImported : ¬ 128 < pool.core.imports.size := by omega
  have getterDecoded : ownerGetterBranch getter.body = some getterSuccessBranch := by
    simpa [getterBranchAt, bodyAt, getterNotImported, getterFound] using getter_of_checked pool.core getterCheck
  have reserved := ownerAllocatesScratch pool.core runner limits inst initial caller callers
    (ownerEnterGetter ++ ownerFlagBranch rest) base stack decl globalFound mutable typed
  have entered := ownerCallsKeyBuilder pool.core runner limits
    { inst with globals := inst.globals.setIfInBounds 0 (.i32 (base - 16)) }
    initial caller callers rest (base - 16) getter builder defined getterFound getterType getterLocals
    (getterEntryBody getter getterDecoded) builderFound builderType builderLocals localRoom
  rw [ownerEntryBody owner rest ownerDecoded, List.append_assoc]
  exact reserved.trans entered

end LendingBorrow.PoolOwner

#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerPresenceSelectsGetter
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerReadWritesRecord
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerResumesCaller
#audit_soroban_theorem LendingBorrow.PoolOwner.owner_key_return_is_presence
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerEntersKeyBuilder
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerOpeningShape_of_check
#audit_soroban_theorem LendingBorrow.PoolOwner.poolBorrowOwnerResumesAuthorized
#audit_soroban_theorem LendingBorrow.PoolOwner.poolBorrowOwnerTrapsBeforeResume
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerSelectsPresentBranch
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerAllowsDirectInvoker
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerRejectsUngrantedInvoker

open SorobanLean.Wasm in
def LendingBorrow.PoolOwner.checkBorrowOwnerArtifact (poolPath : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile poolPath
  let .ok pool := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless LendingBorrow.PoolOwner.poolBorrowOwnerChecked pool.core do
    throw (IO.userError "Pool borrow owner gate differs from the checked release shape")
  unless LendingBorrow.PoolOwner.poolOwnerGetterChecked pool.core do
    throw (IO.userError "Pool owner getter differs from the checked release shape")
  unless LendingBorrow.PoolOwner.poolOwnerPresenceChecked pool.core do
    throw (IO.userError "Pool owner existence check differs from the checked release shape")
  IO.println "Pool borrow uses the checked owner lookup and authorization gate."
