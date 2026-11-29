import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import SorobanLean.Wasm.Execution

namespace LendingWithdraw

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word

def withdrawSymbol : Word := 68379099092597774

private def vectorImport : Import := ⟨"v", "g", 1⟩

private def vectorType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def exportsMemory (wasm : Module) : Bool :=
  wasm.exports.any (fun entry =>
    entry.name == "memory" && entry.kind == .memory && entry.index == 0)

private def vectorImportChecked (wasm : Module) : Bool :=
  decide (39 < wasm.imports.size ∧ wasm.imports[39]? = some vectorImport ∧
    (VM.functionType wasm 39).toOption = some vectorType ∧ exportsMemory wasm = true)

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else (wasm.functions[index - wasm.imports.size]?).map (·.body)

private def normalBatchSite : List Instr → Bool
  | .localGet 4 :: .localGet 3 :: .const (.i32 mode) :: .const (.i32 _) ::
      .localGet 2 :: .localGet 4 :: .const (.i32 _) :: .numeric (.bin .i32 .add) ::
      .call 279 :: _ => mode == 0
  | _ :: rest => normalBatchSite rest
  | [] => false

private def exportBatchSite (body : List Instr) : Bool :=
  match body.drop 5 with
  | .block none (.block none inner :: _) :: _ => normalBatchSite inner
  | _ => false

private def batchForwardsMode (body : List Instr) : Bool :=
  match body.drop 7 with
  | .localGet 2 :: .localGet 3 :: .localGet 5 :: .call 262 :: _ => true
  | _ => false

def withdrawAfterCopy (wasm : Module) : Option (List Instr) := do
  let code ← bodyAt wasm 262
  let .loop (some .i64) outer :: _ := code.drop 17 | none
  let .ite (some .i64) copied _ :: _ := outer.drop 3 | none
  let .loop none _ :: rest := copied.drop 2 | none
  return rest

private def helperCallsVectorImport (body : List Instr) : Bool :=
  match body.drop 12 with
  | [.call 39] => true
  | _ => false

def withdrawVectorOperands : List Instr :=
  [.localGet 0, .const (.i64 withdrawSymbol), .localGet 4, .const (.i32 24),
    .numeric (.bin .i32 .add), .const (.i32 3)]

private def dispatchPrefix : List Instr → Bool
  | .localGet 0 :: .const (.i64 symbol) :: .localGet 4 :: .const (.i32 pointer) ::
      .numeric (.bin .i32 .add) :: .const (.i32 count) :: .call 95 :: .call 263 :: _ =>
    symbol == withdrawSymbol && pointer == 24 && count == 3
  | _ => false

private theorem checked_dispatch {body : List Instr} (checked : dispatchPrefix body = true) :
    ∃ rest, body = withdrawVectorOperands ++ .call 95 :: .call 263 :: rest := by
  unfold dispatchPrefix at checked
  split at checked
  · simp only [Bool.and_eq_true, beq_iff_eq] at checked
    rcases checked with ⟨⟨rfl, rfl⟩, rfl⟩
    exact ⟨_, rfl⟩
  · contradiction

/-- The released Controller export passes the normal-withdrawal flag to its
batch helper, which forwards that flag into the argument builder. -/
def controllerWithdrawCallChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "withdraw")).any (fun entry =>
    entry.kind == .func && entry.index == 436) &&
  (VM.functionType wasm 436).toOption == some ⟨#[.i64, .i64, .i64, .i64], some .i64⟩ &&
  (bodyAt wasm 436).any exportBatchSite &&
  (bodyAt wasm 279).any batchForwardsMode &&
  (bodyAt wasm 95).any helperCallsVectorImport &&
  vectorImportChecked wasm &&
  (withdrawAfterCopy wasm).any dispatchPrefix

def poolWithdrawExportChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "withdraw")).any (fun entry =>
    entry.kind == .func && entry.index == 168) &&
  (VM.functionType wasm 168).toOption == some ⟨#[.i64, .i64, .i64], some .i64⟩

private def frame (state : VM.State σ) (locals : Array SorobanLean.Wasm.Value)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State σ :=
  { state with frame := { state.frame with locals, code, stack } }

/-- After the copy loop, the released argument builder targets the supplied
Pool and the withdraw symbol. It passes the scratch pointer and count of
three to the vector helper. The prepared memory is a separate premise of
the vector interpretation theorem. -/
theorem loaded_withdraw_vector_operands
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawCallChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (locals : Array SorobanLean.Wasm.Value) (base : BitVec 32) (poolWire : Word)
    (target : locals[0]? = some (.i64 poolWire)) (scratch : locals[4]? = some (.i32 base)) :
    ∃ rest, withdrawAfterCopy controller.core = some (withdrawVectorOperands ++ .call 95 :: .call 263 :: rest) ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame state locals (withdrawVectorOperands ++ .call 95 :: .call 263 :: rest))
        (frame state locals (.call 95 :: .call 263 :: rest)
          [.i32 3, .i32 (base + 24), .i64 withdrawSymbol, .i64 poolWire]) := by
  have dispatch := (Bool.and_eq_true_iff.mp checked).2
  cases found : withdrawAfterCopy controller.core with
  | none => simp [found] at dispatch
  | some body =>
    have shape : dispatchPrefix body = true := by simpa [found] using dispatch
    obtain ⟨rest, rfl⟩ := checked_dispatch shape
    refine ⟨rest, rfl, ?_⟩
    let continuation := [.const (.i32 24), .numeric (.bin .i32 .add), .const (.i32 3),
      .call 95, .call 263] ++ rest
    let next := VM.step controller.core guestHost limits
    have getPool : next (frame state locals (withdrawVectorOperands ++ .call 95 :: .call 263 :: rest)) =
        .next (frame state locals (.const (.i64 withdrawSymbol) :: .localGet 4 :: continuation)
          [.i64 poolWire]) := by
      simpa [next, withdrawVectorOperands, frame, continuation, target] using
        VM.local_get_step controller.core guestHost limits (frame state locals [])
          (.const (.i64 withdrawSymbol) :: .localGet 4 :: continuation) 0
    have getScratch : next (frame state locals (.localGet 4 :: continuation)
          [.i64 withdrawSymbol, .i64 poolWire]) =
        .next (frame state locals continuation [.i32 base, .i64 withdrawSymbol, .i64 poolWire]) := by
      simpa [next, frame, scratch] using VM.local_get_step controller.core guestHost limits
        (frame state locals [] [.i64 withdrawSymbol, .i64 poolWire]) continuation 4
    exact .next getPool (.next rfl (.next getScratch (.next rfl (.next rfl (.next rfl .refl)))))

def recipientValue : StrKey.Address → RuntimeVal
  | .account id => .address id
  | .contract id => .contractAddress id

def poolWithdrawRequest (pool : Auth.ContractId) (recipient : StrKey.Address)
    (entries : List RuntimeVal) : GuestCall.Request :=
  ⟨pool, "withdraw", [recipientValue recipient, .bool false, .vector entries]⟩

private def withdrawArgumentEntries (recipient : StrKey.Address) (entries : List RuntimeVal)
    (recipientWire entriesWire : Word) : List GuestObjects.VectorEntry :=
  [⟨recipientValue recipient, some recipientWire⟩,
    ⟨.bool false, some (SorobanLean.Host.Value.fromBool false)⟩,
    ⟨.vector entries, some entriesWire⟩]

def withdrawArgumentObjects (objects : GuestObjects.Table) (recipient : StrKey.Address)
    (entries : List RuntimeVal) (recipientWire entriesWire : Word) : GuestObjects.Table :=
  objects.push (.vector (withdrawArgumentEntries recipient entries recipientWire entriesWire))

/-- The released vector import turns the receiver, canonical false flag and
encoded entries in the scratch buffer into the exact Pool request. The
recipient is an account or contract address, and the entry codec and buffer
writes are separate obligations. -/
theorem withdraw_vector_decodes_request
    (ctx : GuestLedger.Context) (state : GuestLedger.State) (memory : Option MemoryState)
    (start : BitVec 32) (pool : Auth.ContractId) (poolIndex : Nat)
    (recipient : StrKey.Address) (entries : List RuntimeVal) (recipientWire entriesWire : Word)
    (poolPresent : state.objects[poolIndex]? = some (.contractAddress pool))
    (recipientDecoded : GuestInt256.decode state.objects recipientWire = .ok (recipientValue recipient))
    (entriesDecoded : GuestInt256.decode state.objects entriesWire = .ok (.vector entries))
    (room : state.objects.size < 2^31)
    (stored : GuestValueMemory.readWords memory start.toNat 3 =
      .ok [recipientWire, SorobanLean.Host.Value.fromBool false, entriesWire]) :
    let vectorWire := GuestObjects.reference state.objects.size 75
    let objects := withdrawArgumentObjects state.objects recipient entries recipientWire entriesWire
    GuestLedger.invoke ctx vectorImport
        #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 3)]
        memory state = ⟨.ok (some (.i64 vectorWire)), memory, {state with objects}⟩ ∧
      GuestCall.decodeRequest objects
        [.i64 (GuestObjects.reference poolIndex 77), .i64 withdrawSymbol, .i64 vectorWire] =
          .ok (poolWithdrawRequest pool recipient entries) := by
  let values := withdrawArgumentEntries recipient entries recipientWire entriesWire
  let vectorWire := GuestObjects.reference state.objects.size 75
  let objects := withdrawArgumentObjects state.objects recipient entries recipientWire entriesWire
  dsimp only
  have falseWord : GuestInt256.decode state.objects (SorobanLean.Host.Value.fromBool false) =
      .ok (.bool false) := rfl
  have contents : GuestVector.readFromMemory state.objects memory start.toNat (3#32).toNat =
      .ok values := by
    simp [GuestVector.readFromMemory, stored, GuestVector.readEntry, recipientDecoded, falseWord,
      entriesDecoded, values, withdrawArgumentEntries, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have reply : GuestVector.invoke vectorImport
      #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 3)]
      memory state.objects = ⟨.ok (some (.i64 vectorWire)), memory, objects⟩ :=
    GuestVector.new_from_memory_wire _ _ _ _ _ contents room
  have poolEntry := Array.getElem?_eq_some_iff.mp poolPresent
  have poolRoom : poolIndex < 2^31 := Nat.lt_trans poolEntry.1 room
  have poolPreserved : objects[poolIndex]? = some (.contractAddress pool) :=
    (Array.getElem?_push_lt poolEntry.1).trans (congrArg some poolEntry.2)
  have findPool : GuestObjects.readAddress objects
      (GuestObjects.canonicalObjectWord (GuestObjects.reference poolIndex 77)) =
        .ok (.contractAddress pool) := by
    simp [GuestObjects.readAddress, GuestObjects.lookup_reference _ _ _ poolRoom,
      poolPreserved, GuestObjects.Object.tag, Pure.pure, Except.pure]
  have findArguments : GuestObjects.readVector objects (GuestObjects.canonicalObjectWord vectorWire) =
      .ok [recipientValue recipient, .bool false, .vector entries] := by
    simp [vectorWire, GuestObjects.readVector, GuestObjects.vectorEntries, objects,
      GuestObjects.lookup_reference _ _ _ room, withdrawArgumentObjects, withdrawArgumentEntries, GuestObjects.Object.tag,
      Bind.bind, Except.bind, Except.map, Pure.pure, Except.pure]
  refine ⟨?_, ?_⟩
  · have route : GuestLedger.route vectorImport = some .vector := rfl
    simp only [GuestLedger.invoke, route, reply]
    rfl
  · exact GuestCall.decode_request _ _ _ _ _ _ "withdraw".toUTF8 _ findPool rfl (by decide) findArguments

/-- With the scratch pointer and count packed on the vector helper's stack,
the actual linked frame executes v/g and leaves a vector that decodes to
the normal Pool withdrawal request. -/
theorem loaded_withdraw_builds_pool_request
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawCallChecked controller.core = true)
    (ctx : GuestLedger.Context) (child : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (start : BitVec 32) (pool : Auth.ContractId)
    (poolIndex : Nat) (recipient : StrKey.Address) (entries : List RuntimeVal)
    (recipientWire entriesWire : Word)
    (poolPresent : state.host.objects[poolIndex]? = some (.contractAddress pool))
    (recipientDecoded : GuestInt256.decode state.host.objects recipientWire =
      .ok (recipientValue recipient))
    (entriesDecoded : GuestInt256.decode state.host.objects entriesWire = .ok (.vector entries))
    (room : state.host.objects.size < 2^31)
    (stored : GuestValueMemory.readWords state.inst.memory start.toNat 3 =
      .ok [recipientWire, SorobanLean.Host.Value.fromBool false, entriesWire]) :
    let vectorWire := GuestObjects.reference state.host.objects.size 75
    let objects := withdrawArgumentObjects state.host.objects recipient entries recipientWire entriesWire
    VM.step controller.core (LinkedLedger.contractFrameHost 28 controller.core ctx child) limits
        (frame state state.frame.locals [.call 39]
          [.i64 (SorobanLean.Host.Value.fromU32 3), .i64 (SorobanLean.Host.Value.fromU32 start)]) =
        .next (frame { state with «host» := { state.host with objects }}
          state.frame.locals [] [.i64 vectorWire]) ∧
      GuestCall.decodeRequest objects
        [.i64 (GuestObjects.reference poolIndex 77), .i64 withdrawSymbol, .i64 vectorWire] =
          .ok (poolWithdrawRequest pool recipient entries) := by
  have importChecked := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
  obtain ⟨isImport, imported, checkedType, memoryExported⟩ := of_decide_eq_true importChecked
  have signature : VM.functionType controller.core 39 = .ok vectorType := by
    cases found : VM.functionType controller.core 39 <;> simp_all [Except.toOption]
  let vectorWire := GuestObjects.reference state.host.objects.size 75
  let objects := withdrawArgumentObjects state.host.objects recipient entries recipientWire entriesWire
  obtain ⟨replied, decoded⟩ :=
    withdraw_vector_decodes_request ctx state.host state.inst.memory start pool poolIndex
      recipient entries recipientWire entriesWire poolPresent recipientDecoded entriesDecoded room stored
  refine ⟨?_, decoded⟩
  let guestHost := LinkedLedger.contractFrameHost 28 controller.core ctx child
  let arguments := #[SorobanLean.Wasm.Value.i64 (SorobanLean.Host.Value.fromU32 start),
    .i64 (SorobanLean.Host.Value.fromU32 3)]
  have legacyRequest : state.host.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.host.objects vectorImport arguments) = none := by
    cases state.host.signedAuthorization <;> rfl
  have adapted : guestHost vectorImport arguments state.inst.memory state.host =
      ⟨.ok (some (.i64 vectorWire)), state.inst.memory, { state.host with objects }⟩ :=
    (LinkedLedger.contractFrameHost_ledger 28 controller.core ctx child vectorImport arguments
      state.inst.memory state.host memoryExported rfl rfl (.inl (by decide)) rfl legacyRequest).trans replied
  let before := frame state state.frame.locals []
    [.i64 (SorobanLean.Host.Value.fromU32 3), .i64 (SorobanLean.Host.Value.fromU32 start)]
  have step := VM.call_import_step controller.core guestHost limits before [] 39 vectorType vectorImport
    isImport imported signature
  change VM.step controller.core guestHost limits
    (frame state state.frame.locals [.call 39]
      [.i64 (SorobanLean.Host.Value.fromU32 3), .i64 (SorobanLean.Host.Value.fromU32 start)]) = _
  dsimp [arguments] at adapted
  simpa [before, frame, vectorType, adapted, vectorWire, objects, SorobanLean.Wasm.Value.type] using step

end LendingWithdraw

#audit_soroban_theorem LendingWithdraw.loaded_withdraw_vector_operands
#audit_soroban_theorem LendingWithdraw.withdraw_vector_decodes_request
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_builds_pool_request

open SorobanLean.Wasm in
def LendingWithdraw.checkPoolRequestFiles (controllerPath poolPath : System.FilePath) : IO Unit := do
  let controllerBytes ← IO.FS.readBinFile controllerPath
  let poolBytes ← IO.FS.readBinFile poolPath
  unless SorobanLean.Host.LinkedLedger.codeHash controllerBytes =
      0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b &&
      SorobanLean.Host.LinkedLedger.codeHash poolBytes =
        0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "withdraw release artifact hash mismatch")
  let .ok controller := Contract.load controllerBytes 28 | throw (IO.userError "invalid Controller Wasm")
  let .ok pool := Contract.load poolBytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless LendingWithdraw.controllerWithdrawCallChecked controller.core &&
      LendingWithdraw.poolWithdrawExportChecked pool.core do
    throw (IO.userError "withdraw call path differs from the checked release shape")
  IO.println "Controller withdraw argument builder and Pool export match."
