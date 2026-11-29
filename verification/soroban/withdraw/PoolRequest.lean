import SorobanLean.Host.LinkedLedger
import ThreeWordCopy
import AccountIdDecoder
import SorobanLean.ProofAudit
import SorobanLean.Wasm.Execution

namespace LendingWithdraw

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingVerification.AccountIdDecoder (accountDecoderBody inlineChecked
  objectChecked inline_account_decoder_returns object_account_decoder_returns store_result)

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

private def definedFunctionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none
  else wasm.functions[index - wasm.imports.size]?

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) :=
  (definedFunctionAt wasm index).map (·.body)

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

private def copySegmentInInitializer (code : List Instr) : Option (List Instr) := do
  let .loop (some .i64) outer :: _ := code | none
  let .ite (some .i64) copied _ :: _ := outer.drop 3 | none
  let segment := copied.drop 2
  let .loop none _ :: _ := segment | none
  return segment

def withdrawCopySegment (wasm : Module) : Option (List Instr) :=
  (bodyAt wasm 262).bind fun code => copySegmentInInitializer (code.drop 17)

def withdrawAfterCopy (wasm : Module) : Option (List Instr) :=
  (withdrawCopySegment wasm).map (·.drop 1)

def controllerWithdrawScratchCopyChecked (wasm : Module) : Bool :=
  (withdrawCopySegment wasm).any (LendingSupply.ThreeWordCopy.loopChecked 2 4)

def controllerWithdrawScratchInitChecked (wasm : Module) : Bool :=
  (bodyAt wasm 262).any fun code =>
    LendingSupply.ThreeWordCopy.initLoopChecked 2 4 (some .i64) (code.drop 17)

private theorem checked_withdraw_initializer {wasm : Module} {body : List Instr}
    (found : bodyAt wasm 262 = some body)
    (checked : controllerWithdrawScratchInitChecked wasm = true) :
    ∃ copyTail outerTail,
      body.drop 17 = LendingSupply.ThreeWordCopy.initLoopInstr 2 4 (some .i64) copyTail :: outerTail ∧
      withdrawCopySegment wasm = some (LendingSupply.ThreeWordCopy.loopInstr 2 4 :: copyTail) := by
  have accepted : LendingSupply.ThreeWordCopy.initLoopChecked 2 4 (some .i64)
      (body.drop 17) = true := by
    simpa [controllerWithdrawScratchInitChecked, found] using checked
  obtain ⟨copyTail, outerTail, shape⟩ := LendingSupply.ThreeWordCopy.checked_init_loop accepted
  refine ⟨copyTail, outerTail, shape, ?_⟩
  unfold withdrawCopySegment
  rw [found]
  change copySegmentInInitializer (body.drop 17) = _
  rw [shape]
  rfl

/-- The released inner loop copies the three words into the exact argument
buffer used by the vector helper. It leaves the caller state in the checked
after-copy continuation with the cursor advanced to 24. -/
theorem loaded_withdraw_copies_scratch
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawScratchCopyChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (base : BitVec 32) (receiver entries : Word)
    (located : withdrawCopySegment controller.core = some state.frame.code)
    (emptyStack : state.frame.stack = [])
    (cursor : state.frame.locals[2]? = some (.i32 0))
    (scratch : state.frame.locals[4]? = some (.i32 base))
    (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 48 ≤ memory.bytes.size) (range : base.toNat + 48 < 2^32)
    (source : GuestValueMemory.readWords (some memory) base.toNat 3 =
      .ok [receiver, SorobanLean.Host.Value.fromBool false, entries]) :
    ∃ tail written,
      withdrawAfterCopy controller.core = some tail ∧
      GuestValueMemory.readWords (some written) (base + 24).toNat 3 =
        .ok [receiver, SorobanLean.Host.Value.fromBool false, entries] ∧
      VM.Advances (VM.step controller.core guestHost limits) state
        { state with
          inst := { state.inst with memory := some written }
          frame := { state.frame with
            code := tail
            locals := state.frame.locals.setIfInBounds 2 (.i32 24) } } := by
  have shapeChecked : LendingSupply.ThreeWordCopy.loopChecked 2 4 state.frame.code = true := by
    simpa [controllerWithdrawScratchCopyChecked, located] using checked
  obtain ⟨tail, shape⟩ := LendingSupply.ThreeWordCopy.checked_loop shapeChecked
  obtain ⟨written, target, copied⟩ := LendingSupply.ThreeWordCopy.copies_three_words
    controller.core guestHost limits state 2 4 base tail memory receiver
    (SorobanLean.Host.Value.fromBool false) entries shape emptyStack cursor scratch (by decide)
    visible bounds range source
  exact ⟨tail, written, by simp [withdrawAfterCopy, located, shape], target, copied⟩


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

private def storeWord (offset : BitVec 32) : Instr :=
  .memory (.store .i64 8 3 offset)

private def withdrawScratchSourceCode : List Instr :=
  [.localGet 4, .localGet 3, storeWord 16,
    .localGet 4, .localGet 1, storeWord 0,
    .localGet 4, .localGet 2, .numeric (.extendI32 false), storeWord 8,
    .const (.i32 0), .localSet 2]

private def startsCopySetup : List Instr → Bool
  | .loop (some .i64) _ :: _ => true
  | _ => false

def controllerWithdrawScratchSourceChecked (wasm : Module) : Bool :=
  (bodyAt wasm 262).any fun code =>
    LendingSupply.ReceiptSubtraction.checksPrefix withdrawScratchSourceCode (code.drop 5) &&
      startsCopySetup (code.drop 17)

private theorem copy_setup_shape {code : List Instr} (checked : startsCopySetup code = true) :
    ∃ loopBody following, code = .loop (some .i64) loopBody :: following := by
  unfold startsCopySetup at checked
  split at checked
  · exact ⟨_, _, rfl⟩
  · contradiction

private theorem checked_scratch_source {wasm : Module}
    (checked : controllerWithdrawScratchSourceChecked wasm = true) :
    ∃ body loopBody following, bodyAt wasm 262 = some body ∧
      body.drop 5 = withdrawScratchSourceCode ++ .loop (some .i64) loopBody :: following ∧
      body.drop 17 = .loop (some .i64) loopBody :: following := by
  cases found : bodyAt wasm 262 with
  | none => simp [controllerWithdrawScratchSourceChecked, found] at checked
  | some body =>
    have accepted : LendingSupply.ReceiptSubtraction.checksPrefix withdrawScratchSourceCode
        (body.drop 5) = true ∧ startsCopySetup (body.drop 17) = true := by
      simpa [controllerWithdrawScratchSourceChecked, found, Bool.and_eq_true] using checked
    obtain ⟨loopBody, following, loopShape⟩ := copy_setup_shape accepted.2
    obtain ⟨rest, storedShape⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix accepted.1
    have restShape : body.drop 17 = rest := by
      have dropped := congrArg (List.drop 12) storedShape
      rw [List.drop_drop] at dropped
      change body.drop 17 = (withdrawScratchSourceCode ++ rest).drop 12 at dropped
      exact dropped
    exact ⟨body, loopBody, following, rfl,
      by rw [storedShape, ← restShape, loopShape], loopShape⟩

def scratchSourceLocals (base : BitVec 32) (pool recipient entries : Word) :
    Array SorobanLean.Wasm.Value :=
  #[.i64 pool, .i64 recipient, .i32 0, .i64 entries, .i32 base]

def withdrawScratchSourceSegment (wasm : Module) : Option (List Instr) :=
  (bodyAt wasm 262).map (·.drop 5)

private theorem read_source_slot (memory : Memory.LinearMemory) (start : Nat) (word : Word)
    (readable : start + 8 ≤ memory.size)
    (written : ∀ i, i < 8 → memory[start + i]? = some (BitVec.ofNat 8 (word.toNat / 256^i))) :
    BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes memory start 8)) = word := by
  have bytes : Memory.readBytes memory start 8 = Memory.disassembleLE word.toNat 8 := by
    apply List.ext_getElem?
    intro i
    by_cases inside : i < 8
    · rw [Memory.readBytes_get readable inside, Memory.disassembleLE_get _ inside]
      exact written i inside
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length readable]; omega),
        List.getElem?_eq_none (by rw [Memory.disassembleLE_length]; omega)]
  rw [bytes, Memory.assemble_disassemble]
  exact BitVec.eq_of_toNat_eq (by simp [Nat.mod_eq_of_lt (show word.toNat < 256^8 from word.isLt)])

private theorem read_withdraw_source
    (memory : MemoryState) (base : BitVec 32) (receiver entries : Word)
    (entriesBytes receiverBytes sourceBytes : Memory.LinearMemory)
    (bounds : base.toNat + 24 ≤ memory.bytes.size) (range : base.toNat + 24 < 2^32)
    (putEntries : Memory.store memory.bytes base 16 8 entries = .ok entriesBytes)
    (putReceiver : Memory.store entriesBytes base 0 8 receiver = .ok receiverBytes)
    (putMode : Memory.store receiverBytes base 8 8 (SorobanLean.Host.Value.fromBool false) =
      .ok sourceBytes) :
    GuestValueMemory.readWords (some { memory with bytes := sourceBytes }) base.toNat 3 =
      .ok [receiver, SorobanLean.Host.Value.fromBool false, entries] := by
  have entriesSpec := Memory.store_spec putEntries
  have receiverSpec := Memory.store_spec putReceiver
  have modeSpec := Memory.store_spec putMode
  simp only [Memory.effectiveAddress, show (16 : BitVec 32).toNat = 16 from rfl,
    show (8 : BitVec 32).toNat = 8 from rfl, show (0 : BitVec 32).toNat = 0 from rfl,
    Nat.add_zero] at entriesSpec receiverSpec modeSpec
  have size : sourceBytes.size = memory.bytes.size :=
    modeSpec.1.trans (receiverSpec.1.trans entriesSpec.1)
  have available : GuestValueMemory.checkRange (some { memory with bytes := sourceBytes }) base.toNat 3 =
      .ok { memory with bytes := sourceBytes } := by
    simp [GuestValueMemory.checkRange, Nat.not_le_of_lt range, size, Nat.not_lt.mpr bounds]
  have receiverRead := read_source_slot sourceBytes base.toNat receiver (by omega) (by
    intro i small
    rw [modeSpec.2.2 (base.toNat + i) (by omega)]
    exact receiverSpec.2.1 i small)
  have modeRead := read_source_slot sourceBytes (base.toNat + 8) (SorobanLean.Host.Value.fromBool false)
    (by omega) modeSpec.2.1
  have entriesRead := read_source_slot sourceBytes (base.toNat + 16) entries (by omega) (by
    intro i small
    rw [modeSpec.2.2 (base.toNat + 16 + i) (by omega),
      receiverSpec.2.2 (base.toNat + 16 + i) (by omega)]
    exact entriesSpec.2.1 i small)
  simp only [GuestValueMemory.readWords, available, Bind.bind, Except.bind, Pure.pure, Except.pure]
  change Except.ok [BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes sourceBytes base.toNat 8)),
    BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes sourceBytes (base.toNat + 8) 8)),
    BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes sourceBytes (base.toNat + 16) 8))] =
    Except.ok [receiver, SorobanLean.Host.Value.fromBool false, entries]
  rw [receiverRead, modeRead, entriesRead]

private theorem scratch_word_store (memory : Memory.LinearMemory)
    (base offset : BitVec 32) (word : Word)
    (fits : Memory.effectiveAddress base offset + 8 ≤ memory.size) :
    ∃ bytes, Memory.store memory base offset 8 word = .ok bytes ∧ bytes.size = memory.size := by
  let bytes := Memory.writeBytes memory (Memory.effectiveAddress base offset)
    (Memory.disassembleLE word.toNat 8)
  have wrote : Memory.store memory base offset 8 word = .ok bytes := by
    unfold Memory.store
    rw [ite_eq_left fits]
  exact ⟨bytes, wrote, Memory.writeBytes_size _ _ _⟩

/-- At the actual helper 262 source-buffer stores, a normal withdrawal
writes the receiver, false flag, and encoded entries in input order.
The VM reaches the outer copy loop with those three words available and
with its original caller stack, labels, and host state. -/
theorem loaded_withdraw_writes_scratch_source
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawScratchSourceChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (base : BitVec 32) (pool receiver entries : Word)
    (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 24 ≤ memory.bytes.size) (range : base.toNat + 24 < 2^32) :
    ∃ body loopBody following written,
      bodyAt controller.core 262 = some body ∧
      body.drop 5 = withdrawScratchSourceCode ++ .loop (some .i64) loopBody :: following ∧
      body.drop 17 = .loop (some .i64) loopBody :: following ∧
      written.bytes.size = memory.bytes.size ∧
      GuestValueMemory.readWords (some written) base.toNat 3 =
        .ok [receiver, SorobanLean.Host.Value.fromBool false, entries] ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame state (scratchSourceLocals base pool receiver entries)
          (withdrawScratchSourceCode ++ .loop (some .i64) loopBody :: following))
        (frame {state with inst := {state.inst with memory := some written}}
          (scratchSourceLocals base pool receiver entries) (.loop (some .i64) loopBody :: following)) := by
  obtain ⟨body, loopBody, following, found, shape, outer⟩ := checked_scratch_source checked
  let mode := SorobanLean.Host.Value.fromBool false
  have entriesFit : Memory.effectiveAddress base 16 + 8 ≤ memory.bytes.size := by
    change base.toNat + 16 + 8 ≤ _
    omega
  obtain ⟨writtenEntries, putEntries, entriesSize⟩ :=
    scratch_word_store memory.bytes base 16 entries entriesFit
  have receiverFit : Memory.effectiveAddress base 0 + 8 ≤ writtenEntries.size := by
    rw [entriesSize]
    change base.toNat + 0 + 8 ≤ _
    omega
  obtain ⟨writtenReceiver, putReceiver, receiverSize⟩ :=
    scratch_word_store writtenEntries base 0 receiver receiverFit
  have modeFit : Memory.effectiveAddress base 8 + 8 ≤ writtenReceiver.size := by
    rw [receiverSize, entriesSize]
    change base.toNat + 8 + 8 ≤ _
    omega
  obtain ⟨writtenMode, putMode, modeSize⟩ := scratch_word_store writtenReceiver base 8 mode modeFit
  let rest := .loop (some .i64) loopBody :: following
  let locals := scratchSourceLocals base pool receiver entries
  let setMemory := fun contents => { state with inst := { state.inst with memory := some contents } }
  let before := frame state locals []
  let afterEntries : MemoryState := { memory with bytes := writtenEntries }
  let afterReceiver : MemoryState := { memory with bytes := writtenReceiver }
  let final : MemoryState := { memory with bytes := writtenMode }
  let finish := [.const (.i32 0), .localSet 2] ++ rest
  let atMode := [.localGet 4, .localGet 2, .numeric (.extendI32 false), storeWord 8] ++ finish
  let atReceiver := [.localGet 4, .localGet 1, storeWord 0] ++ atMode
  have entryStore := LendingSupply.ReceiptSubtraction.step_store_i64 controller.core guestHost limits
    before memory base 16 entries writtenEntries atReceiver visible putEntries
  have receiverStore := LendingSupply.ReceiptSubtraction.step_store_i64 controller.core guestHost limits
    (frame (setMemory afterEntries) locals []) afterEntries base 0 receiver writtenReceiver atMode rfl putReceiver
  have modeStore := LendingSupply.ReceiptSubtraction.step_store_i64 controller.core guestHost limits
    (frame (setMemory afterReceiver) locals []) afterReceiver base 8 mode writtenMode finish rfl putMode
  let step := VM.step controller.core guestHost limits
  have beforeFirstStore : VM.Advances step
      (frame state locals (withdrawScratchSourceCode ++ rest))
      (frame state locals (storeWord 16 :: atReceiver) [.i64 entries, .i32 base]) :=
    .next rfl (.next rfl .refl)
  have acrossFirstStore : step
      (frame state locals (storeWord 16 :: atReceiver) [.i64 entries, .i32 base]) =
      .next (frame (setMemory afterEntries) locals atReceiver) := entryStore
  have beforeSecondStore : VM.Advances step
      (frame (setMemory afterEntries) locals atReceiver)
      (frame (setMemory afterEntries) locals (storeWord 0 :: atMode) [.i64 receiver, .i32 base]) :=
    .next rfl (.next rfl .refl)
  have acrossSecondStore : step
      (frame (setMemory afterEntries) locals (storeWord 0 :: atMode) [.i64 receiver, .i32 base]) =
      .next (frame (setMemory afterReceiver) locals atMode) := receiverStore
  have beforeLastStore : VM.Advances step
      (frame (setMemory afterReceiver) locals atMode)
      (frame (setMemory afterReceiver) locals (storeWord 8 :: finish) [.i64 mode, .i32 base]) :=
    .next rfl (.next rfl (.next rfl .refl))
  have acrossLastStore : step
      (frame (setMemory afterReceiver) locals (storeWord 8 :: finish) [.i64 mode, .i32 base]) =
      .next (frame (setMemory final) locals finish) := modeStore
  have resetCursor : VM.Advances step (frame (setMemory final) locals finish)
      (frame (setMemory final) locals rest) := .next rfl (.next rfl .refl)
  exact ⟨body, loopBody, following, final, found, shape, outer,
    modeSize.trans (receiverSize.trans entriesSize),
    read_withdraw_source memory base receiver entries _ _ _ bounds range putEntries putReceiver putMode,
    beforeFirstStore.trans (.next acrossFirstStore (beforeSecondStore.trans
      (.next acrossSecondStore (beforeLastStore.trans (.next acrossLastStore resetCursor)))))⟩

/-- Execute the source stores and Void initialization from the checked helper
262 frame. The inner copy starts with the same arguments and caller stack. -/
theorem loaded_withdraw_initializes_scratch
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (sourceChecked : controllerWithdrawScratchSourceChecked controller.core = true)
    (initChecked : controllerWithdrawScratchInitChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (base : BitVec 32) (pool receiver entries : Word)
    (located : withdrawScratchSourceSegment controller.core = some state.frame.code)
    (locals : state.frame.locals = scratchSourceLocals base pool receiver entries)
    (emptyStack : state.frame.stack = [])
    (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 48 ≤ memory.bytes.size) (range : base.toNat + 48 < 2^32) :
    ∃ copyTail outerTail written,
      let inner := LendingSupply.ThreeWordCopy.innerCopyEntry state 2 4 (some .i64)
        copyTail outerTail written
      withdrawCopySegment controller.core = some inner.frame.code ∧
      written.bytes.size = memory.bytes.size ∧
      GuestValueMemory.readWords inner.inst.memory base.toNat 3 =
        .ok [receiver, SorobanLean.Host.Value.fromBool false, entries] ∧
      VM.Advances (VM.step controller.core guestHost limits) state inner := by
  obtain ⟨body, loopBody, following, sourceMemory, bodyFound, sourceShape, outerShape,
    sourceSize, sourceWords, stores⟩ :=
    loaded_withdraw_writes_scratch_source controller sourceChecked guestHost limits state memory
      base pool receiver entries visible (by omega) (by omega)
  obtain ⟨copyTail, outerTail, initShape, copyLocated⟩ :=
    checked_withdraw_initializer bodyFound initChecked
  have startCode : state.frame.code = withdrawScratchSourceCode ++ .loop (some .i64) loopBody :: following :=
    Option.some.inj (located.symm.trans (by simp [withdrawScratchSourceSegment, bodyFound, sourceShape]))
  have start : frame state (scratchSourceLocals base pool receiver entries)
      (withdrawScratchSourceCode ++ .loop (some .i64) loopBody :: following) = state := by
    simp only [frame, ← locals, ← startCode, ← emptyStack]
  rw [start] at stores
  let outer := frame {state with inst := {state.inst with memory := some sourceMemory}}
    (scratchSourceLocals base pool receiver entries) (.loop (some .i64) loopBody :: following)
  have outerCode : outer.frame.code =
      LendingSupply.ThreeWordCopy.initLoopInstr 2 4 (some .i64) copyTail :: outerTail :=
    outerShape.symm.trans initShape
  obtain ⟨written, _, words, sameSize, _, _, initialized⟩ :=
    LendingSupply.ThreeWordCopy.initializes_three_words controller.core guestHost limits outer
      2 4 (some .i64) base copyTail outerTail sourceMemory
      receiver (SorobanLean.Host.Value.fromBool false) entries outerCode rfl rfl rfl
      (by decide) rfl (by omega) range sourceWords
  have sameInner : LendingSupply.ThreeWordCopy.innerCopyEntry outer 2 4 (some .i64)
      copyTail outerTail written =
      LendingSupply.ThreeWordCopy.innerCopyEntry state 2 4 (some .i64) copyTail outerTail written := by
    simp only [LendingSupply.ThreeWordCopy.innerCopyEntry, outer, frame, ← locals, ← emptyStack]
  exact ⟨copyTail, outerTail, written, copyLocated, sameSize.trans sourceSize, words,
    stores.trans (sameInner ▸ initialized)⟩

private def withdrawExportType : FuncType := ⟨#[.i64, .i64, .i64, .i64], some .i64⟩

private def accountDecoderType : FuncType := ⟨#[.i32, .i64], none⟩

private def withdrawExportLocalDecls : Array (Nat × ValType) := #[(4, .i32), (3, .i64)]

private def accountDecoderLocalDecls : Array (Nat × ValType) := #[(1, .i32), (1, .i64)]

private def checkedFunction (wasm : Module) (index : Nat) (signature : FuncType)
    (locals : Array (Nat × ValType)) (checkBody : List Instr → Bool := fun _ => true) : Bool :=
  (VM.functionType wasm index).toOption == some signature &&
    (definedFunctionAt wasm index).any (fun fn => decide (fn.locals = locals) && checkBody fn.body)

private theorem checked_function {wasm : Module} {index : Nat} {signature : FuncType}
    {locals : Array (Nat × ValType)} {checkBody : List Instr → Bool}
    (checked : checkedFunction wasm index signature locals checkBody = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ wasm.functions[index - wasm.imports.size]? = some fn ∧
      VM.functionType wasm index = .ok signature ∧ fn.locals = locals ∧ checkBody fn.body = true := by
  obtain ⟨signatureOk, accepted⟩ := Bool.and_eq_true_iff.mp checked
  have exactType : VM.functionType wasm index = .ok signature := by
    cases found : VM.functionType wasm index <;> simp_all [Except.toOption]
  by_cases imported : index < wasm.imports.size
  · simp [definedFunctionAt, imported] at accepted
  · cases found : wasm.functions[index - wasm.imports.size]? with
    | none => simp [definedFunctionAt, imported, found] at accepted
    | some fn =>
      have exactBody : fn.locals = locals ∧ checkBody fn.body = true := by
        simpa [definedFunctionAt, imported, found, Bool.and_eq_true] using accepted
      exact ⟨fn, Nat.le_of_not_gt imported, rfl, exactType, exactBody⟩

private def withdrawExportPrologue : List Instr :=
  [.globalGet 0, .const (.i32 480), .numeric (.bin .i32 .sub), .localTee 4, .globalSet 0]

private def withdrawCallerTagPrefix : List Instr :=
  [.localGet 0, .const (.i64 255), .numeric (.bin .i64 .and),
    .const (.i64 77), .numeric (.rel .i64 .ne), .brIf 0]

private def accountDecodeOperands : List Instr :=
  [.localGet 4, .const (.i32 304), .numeric (.bin .i32 .add), .localTee 5, .localGet 1]

private def accountDecodePrefix : List Instr :=
  withdrawCallerTagPrefix ++ accountDecodeOperands ++ [.call 249]

private def accountResultInBody (body : List Instr) : Option (List Instr) :=
  match body.drop withdrawExportPrologue.length with
  | .block none (.block none inner :: _) :: _ => some (inner.drop accountDecodePrefix.length)
  | _ => none

/-- The continuation immediately after f436 returns from the account-ID decoder. -/
def withdrawAccountResultContinuation (wasm : Module) : Option (List Instr) :=
  (bodyAt wasm 436).bind accountResultInBody

private def accountResultPrefix : List Instr :=
  [.localGet 4, .memory (.load .i64 8 false 3 304),
    .const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0,
    .localGet 4, .memory (.load .i64 8 false 3 312), .localSet 1]

def controllerWithdrawAccountResultChecked (wasm : Module) : Bool :=
  (withdrawAccountResultContinuation wasm).any
    (LendingSupply.ReceiptSubtraction.checksPrefix accountResultPrefix)

private def withdrawEntryBlocksChecked : List Instr → Bool
  | .block none (.block none inner :: _) :: _ =>
    LendingSupply.ReceiptSubtraction.checksPrefix accountDecodePrefix inner
  | _ => false

private def withdrawEntryCodeChecked (body : List Instr) : Bool :=
  LendingSupply.ReceiptSubtraction.checksPrefix withdrawExportPrologue body &&
    withdrawEntryBlocksChecked (body.drop withdrawExportPrologue.length)

private theorem checked_withdraw_entry_code {body : List Instr}
    (checked : withdrawEntryCodeChecked body = true) :
    ∃ resume middle outer, body = withdrawExportPrologue ++
      .block none (.block none (accountDecodePrefix ++ resume) :: middle) :: outer := by
  obtain ⟨prefixed, blocks⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨tail, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix prefixed
  rw [List.drop_left] at blocks
  unfold withdrawEntryBlocksChecked at blocks
  split at blocks
  · rename_i inner middle outer
    obtain ⟨resume, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix blocks
    exact ⟨resume, middle, outer, rfl⟩
  · contradiction

private def withdrawExportLookup (wasm : Module) : Option Export :=
  wasm.exports.find? fun item => item.name = "withdraw" && item.kind = .func

def controllerWithdrawEntryChecked (wasm : Module) : Bool :=
  (withdrawExportLookup wasm).any (·.index == 436) &&
    checkedFunction wasm 436 withdrawExportType withdrawExportLocalDecls withdrawEntryCodeChecked &&
    checkedFunction wasm 249 accountDecoderType accountDecoderLocalDecls &&
    (wasm.globals[0]?).any (fun decl => decl.mutable && decide (decl.init.type = .i32))

private def withdrawExportArgs (caller accountId withdrawals receiver : Word) :
    Array SorobanLean.Wasm.Value :=
  #[.i64 caller, .i64 accountId, .i64 withdrawals, .i64 receiver]

private def withdrawEntryState (inst : VM.Instance) (initial : σ)
    (locals : Array SorobanLean.Wasm.Value) (code : List Instr)
    (labels : List VM.Label := []) (stack : List SorobanLean.Wasm.Value := []) : VM.State σ :=
  { inst
    «host» := initial
    frame := { result := some .i64, locals, code, labels, stack }
    callers := [{ result := some .i64 }] }

private def withdrawEntryLocals (caller accountId withdrawals receiver : Word) :
    Array SorobanLean.Wasm.Value :=
  withdrawExportArgs caller accountId withdrawals receiver ++
    #[.i32 0, .i32 0, .i32 0, .i32 0, .i64 0, .i64 0, .i64 0]

private def accountDecodeFrame (ptr : BitVec 32) (accountId : Word) (body : List Instr) : VM.Frame :=
  { result := none, locals := #[.i32 ptr, .i64 accountId, .i32 0, .i64 0], code := body }

private def withdrawExportStart (inst : VM.Instance) (initial : σ)
    (caller accountId withdrawals receiver : Word) (body : List Instr) : VM.State σ :=
  withdrawEntryState inst initial (withdrawEntryLocals caller accountId withdrawals receiver) body

private def withdrawStackInstance (inst : VM.Instance) (base : BitVec 32) : VM.Instance :=
  { inst with globals := inst.globals.setIfInBounds 0 (.i32 base) }

private def withdrawDecoderCaller (caller accountId withdrawals receiver : Word) (base : BitVec 32)
    (resume middle outer : List Instr) : VM.Frame :=
  let locals := withdrawEntryLocals caller accountId withdrawals receiver
  { result := some .i64
    code := resume
    locals := (locals.setIfInBounds 4 (.i32 base)).setIfInBounds 5 (.i32 (base + 304))
    labels := [⟨.block, none, [], middle⟩, ⟨.block, none, [], outer⟩] }

private def withdrawDecodedState (start : VM.State σ) (saved : VM.Frame) (base : BitVec 32)
    (memory : MemoryState) : VM.State σ :=
  { start with
    frame := saved
    inst := { (withdrawStackInstance start.inst base) with memory := some memory } }

set_option maxHeartbeats 1200000 in
/-- Resolve the released public Withdraw export and follow its actual VM
prologue until it enters the account-id decoder. The caller word is assumed
to satisfy the compiled Address tag check. Object validity and authorizing
the caller have their own checks later in the path. -/
theorem loaded_withdraw_export_enters_account_decoder
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawEntryChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : σ) (top : BitVec 32)
    (caller accountId withdrawals receiver : Word)
    (stackTop : inst.globals[0]? = some (.i32 top))
    (callerTag : caller &&& 255 = 77) (localsRoom : 11 ≤ limits.locals) :
    ∃ exportBody decoderBody resume middle outer,
      controller.core.functions[436 - controller.core.imports.size]?.map (·.body) = some exportBody ∧
      accountDecoderBody controller.core = some decoderBody ∧
      withdrawAccountResultContinuation controller.core = some resume ∧
      let args := withdrawExportArgs caller accountId withdrawals receiver
      let start := withdrawExportStart inst initial caller accountId withdrawals receiver exportBody
      let base := top - 480
      let saved := withdrawDecoderCaller caller accountId withdrawals receiver base resume middle outer
      let entered := { start with
        inst := withdrawStackInstance inst base
        frame := accountDecodeFrame (base + 304) accountId decoderBody
        callers := saved :: start.callers }
      (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "withdraw" args fuel limits =
        let (result, updated) := VM.run controller.core guestHost limits fuel start
        (result, updated.host)) ∧
      VM.Advances (VM.step controller.core guestHost limits) start entered := by
  let wasm := controller.core
  obtain ⟨⟨⟨exportOk, codeOk⟩, decoderOk⟩, globalOk⟩ := by
    simpa [controllerWithdrawEntryChecked, Bool.and_eq_true] using checked
  obtain ⟨fn, defined, found, signature, declared, checkedCode⟩ := checked_function codeOk
  obtain ⟨decoder, decoderDefined, decoderFound, decoderSignature, decoderDeclared, _⟩ :=
    checked_function decoderOk
  obtain ⟨resume, middle, outer, codeShape⟩ := checked_withdraw_entry_code checkedCode
  obtain ⟨entry, foundExport, entryIndex⟩ : ∃ entry, withdrawExportLookup wasm = some entry ∧ entry.index = 436 := by
    change (withdrawExportLookup wasm).any (·.index == 436) = true at exportOk
    cases foundEntry : withdrawExportLookup wasm with
    | none => simp [foundEntry] at exportOk
    | some entry => exact ⟨entry, rfl, by simpa [foundEntry] using exportOk⟩
  obtain ⟨global, globalFound, mutable, globalType⟩ : ∃ global,
      wasm.globals[0]? = some global ∧ global.mutable = true ∧ global.init.type = .i32 := by
    change (wasm.globals[0]?).any (fun decl => decl.mutable && decide (decl.init.type = .i32)) = true at globalOk
    cases foundGlobal : wasm.globals[0]? with
    | none => simp [foundGlobal] at globalOk
    | some global =>
      have flags : global.mutable = true ∧ global.init.type = .i32 := by
        simpa [foundGlobal, Bool.and_eq_true] using globalOk
      exact ⟨global, rfl, flags⟩
  refine ⟨fn.body, decoder.body, resume, middle, outer, ?_, ?_, ?_, ?_, ?_⟩
  · change wasm.functions[436 - wasm.imports.size]?.map (·.body) = some fn.body
    rw [found]
    rfl
  · change (if wasm.imports.size ≤ 249 then wasm.functions[249 - wasm.imports.size]?.map (·.body)
      else none) = some decoder.body
    rw [ite_eq_left decoderDefined, decoderFound]
    rfl
  · have selected : bodyAt wasm 436 = some fn.body := by
      unfold bodyAt definedFunctionAt
      rw [ite_eq_right (Nat.not_lt.mpr defined), found]
      rfl
    change (bodyAt wasm 436).bind accountResultInBody = some resume
    rw [selected]
    change accountResultInBody fn.body = _
    unfold accountResultInBody
    rw [codeShape, List.drop_left]
    change some ((accountDecodePrefix ++ resume).drop accountDecodePrefix.length) = _
    rw [List.drop_left]
  · intro fuel
    have argTypes : (withdrawExportArgs caller accountId withdrawals receiver).map SorobanLean.Wasm.Value.type =
        withdrawExportType.params := by
      simp [withdrawExportArgs, withdrawExportType, SorobanLean.Wasm.Value.type]
    have exactRun := VM.runExportOnInstance_defined wasm guestHost initial "withdraw"
      (withdrawExportArgs caller accountId withdrawals receiver) fuel limits entry withdrawExportType fn inst
      foundExport (entryIndex.symm ▸ signature) argTypes (entryIndex.symm ▸ defined)
      (entryIndex.symm ▸ found) (by rw [declared]; exact localsRoom)
    dsimp only at exactRun
    rw [declared] at exactRun
    have zeroedLocals :
        Array.replicate 4 (SorobanLean.Wasm.Value.i32 0#32) ++
          Array.replicate 3 (SorobanLean.Wasm.Value.i64 0#64) =
          #[.i32 0, .i32 0, .i32 0, .i32 0, .i64 0, .i64 0, .i64 0] := by decide
    simp [withdrawExportLocalDecls, withdrawExportType, ValType.zero, Array.append_assoc] at exactRun
    rw [zeroedLocals] at exactRun
    exact exactRun
  · let step := VM.step wasm guestHost limits
    let locals := withdrawEntryLocals caller accountId withdrawals receiver
    let base := top - 480
    let pointer := base + 304
    let withBase := locals.setIfInBounds 4 (.i32 base)
    let withPointer := withBase.setIfInBounds 5 (.i32 pointer)
    let staged := { inst with globals := inst.globals.setIfInBounds 0 (.i32 base) }
    let labels : List VM.Label := [⟨.block, none, [], middle⟩, ⟨.block, none, [], outer⟩]
    let inner := accountDecodePrefix ++ resume
    let body := .block none (.block none inner :: middle) :: outer
    let afterGlobal := [.const (.i32 480), .numeric (.bin .i32 .sub), .localTee 4, .globalSet 0] ++ body
    let first := withdrawEntryState inst initial locals (withdrawExportPrologue ++ body)
    let allocated := withdrawEntryState staged initial withBase body
    let beforeCall := withdrawEntryState staged initial withPointer (.call 249 :: resume) labels
      [.i64 accountId, .i32 pointer]
    have begin : step first =
        .next (withdrawEntryState inst initial locals afterGlobal [] [.i32 top]) := by
      have transition := VM.global_get_step wasm guestHost limits
        (withdrawEntryState inst initial locals []) afterGlobal 0
      simpa only [step, first, afterGlobal, withdrawExportPrologue, withdrawEntryState, stackTop,
        List.cons_append, List.nil_append] using transition
    have setGlobal : step (withdrawEntryState inst initial withBase (.globalSet 0 :: body) [] [.i32 base]) =
        .next allocated := by
      have transition := VM.global_set_step wasm guestHost limits
        (withdrawEntryState inst initial withBase [] [] [.i32 base]) body 0
      have sameType : global.init.type = (SorobanLean.Wasm.Value.i32 base).type := globalType
      simpa only [step, allocated, staged, withdrawEntryState, globalFound, mutable, sameType,
        ite_true] using transition
    have prologueTrace : VM.Advances step first allocated :=
      .next begin (.next rfl (.next rfl (.next rfl (.next setGlobal .refl))))
    have tagCheck : step (withdrawEntryState staged initial withBase
        (.numeric (.rel .i64 .ne) :: .brIf 0 :: accountDecodeOperands ++ .call 249 :: resume)
        labels [.i64 77, .i64 (caller &&& 255)]) =
        .next (withdrawEntryState staged initial withBase
          (.brIf 0 :: accountDecodeOperands ++ .call 249 :: resume) labels [.i32 0]) := by
      rw [callerTag]
      rfl
    have argTrace : VM.Advances step allocated
        (withdrawEntryState staged initial withPointer (.call 249 :: resume) labels
          [.i64 accountId, .i32 pointer]) :=
      .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
        (.next tagCheck (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))))))))))
    have call : step (withdrawEntryState staged initial withPointer (.call 249 :: resume) labels
        [.i64 accountId, .i32 pointer]) =
        .next { beforeCall with
          frame := accountDecodeFrame pointer accountId decoder.body
          callers := (withdrawEntryState staged initial withPointer resume labels).frame :: beforeCall.callers } := by
      have enough : ¬ 4 > limits.locals := by omega
      have transition := VM.call_defined_step wasm guestHost limits
        (withdrawEntryState staged initial withPointer [] labels [.i64 accountId, .i32 pointer])
        resume 249 accountDecoderType decoder decoderDefined decoderFound decoderSignature
      dsimp only at transition
      rw [decoderDeclared] at transition
      simpa [step, beforeCall, accountDecodeFrame, withdrawEntryState, accountDecoderType,
        accountDecoderLocalDecls, SorobanLean.Wasm.Value.type, ValType.zero, enough] using transition
    have original : withdrawExportStart inst initial caller accountId withdrawals receiver fn.body = first := by
      rw [withdrawExportStart, codeShape]
    exact original ▸ prologueTrace.trans (argTrace.trans (.next call .refl))

/-- Public Withdraw resumes with the decoder's success flag and exact ID in
    the two scratch words, preserving the caller frame and Host state. -/
def WithdrawAccountDecoded {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : σ)
    (top : BitVec 32) (caller accountId withdrawals receiver account : Word) (memory : MemoryState) : Prop :=
    ∃ exportBody resume middle outer flagBytes valueBytes,
      withdrawAccountResultContinuation controller.core = some resume ∧
      let args := withdrawExportArgs caller accountId withdrawals receiver
      let start := withdrawExportStart inst initial caller accountId withdrawals receiver exportBody
      let base := top - 480
      let ptr := base + 304
      let saved := withdrawDecoderCaller caller accountId withdrawals receiver base resume middle outer
      let resumed := withdrawDecodedState start saved base {memory with bytes := valueBytes}
      (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "withdraw" args fuel limits =
        let (result, updated) := VM.run controller.core guestHost limits fuel start
        (result, updated.host)) ∧
      Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes ptr 8 8 account = .ok valueBytes ∧
      VM.Advances (VM.step controller.core guestHost limits) start resumed

private theorem loaded_withdraw_export_decodes_account
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (entryChecked : controllerWithdrawEntryChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : σ) (top : BitVec 32)
    (caller accountId withdrawals receiver account : Word) (memory : MemoryState)
    (stackTop : inst.globals[0]? = some (.i32 top))
    (callerTag : caller &&& 255 = 77) (localsRoom : 11 ≤ limits.locals)
    (visible : inst.memory = some memory)
    (bounds : ((top - 480) + 304 : BitVec 32).toNat + 16 ≤ memory.bytes.size)
    (decode : ∀ (state : VM.State σ) (saved : VM.Frame) (outerFrames : List VM.Frame)
      (flagBytes valueBytes : Memory.LinearMemory),
      let ptr := (top - 480) + 304
      state.host = initial → state.inst.memory = some memory →
      Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes →
      Memory.store flagBytes ptr 8 8 account = .ok valueBytes →
      ∃ code, accountDecoderBody controller.core = some code ∧
        VM.Advances (VM.step controller.core guestHost limits)
          {state with frame := accountDecodeFrame ptr accountId code, callers := saved :: outerFrames}
          { state with
            frame := saved
            callers := outerFrames
            inst := {state.inst with memory := some {memory with bytes := valueBytes}} }) :
    WithdrawAccountDecoded controller guestHost limits inst initial top caller accountId withdrawals receiver
      account memory := by
  obtain ⟨exportBody, decoderBody, resume, middle, outer, _, bodyFound, resumeFound, fromExport, reachesDecoder⟩ :=
    loaded_withdraw_export_enters_account_decoder controller entryChecked guestHost limits inst initial top
      caller accountId withdrawals receiver stackTop callerTag localsRoom
  let base := top - 480
  let ptr := base + 304
  obtain ⟨flagBytes, valueBytes, flagStored, valueStored⟩ := store_result memory.bytes ptr account bounds
  let start := withdrawExportStart inst initial caller accountId withdrawals receiver exportBody
  let saved := withdrawDecoderCaller caller accountId withdrawals receiver base resume middle outer
  let staged := { start with inst := withdrawStackInstance inst base }
  obtain ⟨code, codeFound, decoded⟩ := decode staged saved start.callers flagBytes valueBytes
    rfl visible flagStored valueStored
  have sameCode := Option.some.inj (codeFound.symm.trans bodyFound)
  subst code
  exact ⟨exportBody, resume, middle, outer, flagBytes, valueBytes, resumeFound, fromExport, flagStored, valueStored,
    reachesDecoder.trans decoded⟩

/-- Decode an inline U64 in the released public Withdraw export. -/
theorem loaded_withdraw_export_decodes_inline_account
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (entryChecked : controllerWithdrawEntryChecked controller.core = true)
    (decoderChecked : inlineChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : σ) (top : BitVec 32)
    (caller accountId withdrawals receiver : Word) (memory : MemoryState)
    (stackTop : inst.globals[0]? = some (.i32 top))
    (callerTag : caller &&& 255 = 77) (localsRoom : 11 ≤ limits.locals)
    (inlineTag : Integer.wrapI64 accountId &&& 255 = 6)
    (visible : inst.memory = some memory)
    (bounds : ((top - 480) + 304 : BitVec 32).toNat + 16 ≤ memory.bytes.size) :
    WithdrawAccountDecoded controller guestHost limits inst initial top caller accountId withdrawals receiver
      (accountId >>> 8) memory := by
  refine loaded_withdraw_export_decodes_account controller entryChecked guestHost limits inst initial top
    caller accountId withdrawals receiver (accountId >>> 8) memory stackTop callerTag localsRoom visible bounds ?_
  intro state saved outerFrames flagBytes valueBytes ptr _ memoryAvailable flagStored valueStored
  exact inline_account_decoder_returns controller.core guestHost limits state saved outerFrames memory ptr accountId
    flagBytes valueBytes decoderChecked inlineTag memoryAvailable flagStored valueStored

/-- Decode a valid object-backed U64 through the linked Host and resume the
    released Withdraw export with the exact value at scratch offset 312. -/
theorem loaded_withdraw_export_decodes_object_account
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (entryChecked : controllerWithdrawEntryChecked controller.core = true)
    (decoderChecked : objectChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State) (top : BitVec 32)
    (caller accountId withdrawals receiver account : Word) (memory : MemoryState)
    (stackTop : inst.globals[0]? = some (.i32 top))
    (callerTag : caller &&& 255 = 77) (localsRoom : 11 ≤ limits.locals)
    (objectTag : Value.rawTag accountId = 64)
    (readAccount : GuestObjects.readU64 initial.objects accountId = .ok account)
    (visible : inst.memory = some memory)
    (bounds : ((top - 480) + 304 : BitVec 32).toNat + 16 ≤ memory.bytes.size) :
    let guestHost := LinkedLedger.contractFrameHost controller.interfaceVersion.protocol controller.core ctx runChild
    WithdrawAccountDecoded controller guestHost limits inst initial top caller accountId withdrawals receiver
      account memory := by
  intro guestHost
  refine loaded_withdraw_export_decodes_account controller entryChecked guestHost limits inst initial top
    caller accountId withdrawals receiver account memory stackTop callerTag localsRoom visible bounds ?_
  intro state saved outerFrames flagBytes valueBytes ptr sameHost memoryAvailable flagStored valueStored
  have readAt : GuestObjects.readU64 state.host.objects accountId = .ok account := by
    rw [sameHost]
    exact readAccount
  exact object_account_decoder_returns controller.interfaceVersion.protocol controller.core ctx runChild limits
    state saved outerFrames memory ptr accountId account flagBytes valueBytes decoderChecked objectTag readAt
    memoryAvailable flagStored valueStored

private theorem load_i64_from_bytes (bytes : Memory.LinearMemory) (base offset : BitVec 32) (word : Word)
    (fits : Memory.effectiveAddress base offset + 8 ≤ bytes.size)
    (stored : ∀ i, i < 8 → bytes[Memory.effectiveAddress base offset + i]? =
      some (BitVec.ofNat 8 (word.toNat / 256^i))) :
    Memory.loadU 64 8 bytes base offset = .ok word := by
  rw [Memory.loadU, Memory.load, ite_eq_left fits]
  change Except.ok ((BitVec.ofNat 64 (Memory.assembleLE
    (Memory.readBytes bytes (Memory.effectiveAddress base offset) 8))).setWidth 64) = _
  rw [BitVec.setWidth_eq, read_source_slot bytes _ word fits stored]

private theorem load_decoded_account_words (memory : MemoryState) (base : BitVec 32)
    (account : Word) (flagBytes valueBytes : Memory.LinearMemory)
    (range : base.toNat + 320 < 2^32)
    (flagStored : Memory.store memory.bytes (base + 304) 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes (base + 304) 8 8 account = .ok valueBytes) :
    Memory.loadU 64 8 valueBytes base 304 = .ok 0 ∧
    Memory.loadU 64 8 valueBytes base 312 = .ok account := by
  have ptr : (base + 304).toNat = base.toNat + 304 := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change base.toNat + 304 < 2^32; omega)
  have flagAddress : Memory.effectiveAddress (base + 304) 0 = Memory.effectiveAddress base 304 := by
    unfold Memory.effectiveAddress
    rw [ptr]
    rfl
  have valueAddress : Memory.effectiveAddress (base + 304) 8 = Memory.effectiveAddress base 312 := by
    unfold Memory.effectiveAddress
    rw [ptr]
    rfl
  have valueFits : Memory.effectiveAddress (base + 304) 8 + 8 ≤ flagBytes.size := by
    simp only [Memory.store] at valueStored
    split at valueStored
    · assumption
    · contradiction
  have flagSpec := Memory.store_spec flagStored
  have valueSpec := Memory.store_spec valueStored
  dsimp only at flagSpec valueSpec
  rw [flagAddress] at flagSpec
  rw [valueAddress] at valueSpec valueFits
  have idFits : Memory.effectiveAddress base 312 + 8 ≤ valueBytes.size := by rwa [valueSpec.1]
  have flagFits : Memory.effectiveAddress base 304 + 8 ≤ valueBytes.size := by
    change base.toNat + 312 + 8 ≤ valueBytes.size at idFits
    change base.toNat + 304 + 8 ≤ valueBytes.size
    omega
  constructor
  · apply load_i64_from_bytes valueBytes base 304 0 flagFits
    intro i within
    rw [valueSpec.2.2 _ (.inl (by
      change base.toNat + 304 + i < base.toNat + 312
      omega))]
    exact flagSpec.2.1 i within
  · exact load_i64_from_bytes valueBytes base 312 account idFits valueSpec.2.1

private theorem withdraw_account_result_steps
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (base : BitVec 32) (wire account : Word) (rest : List Instr)
    (code : state.frame.code = accountResultPrefix ++ rest) (emptyStack : state.frame.stack = [])
    (baseLocal : state.frame.locals[4]? = some (.i32 base))
    (wireLocal : state.frame.locals[1]? = some (.i64 wire))
    (visible : state.inst.memory = some memory)
    (flagRead : Memory.loadU 64 8 memory.bytes base 304 = .ok 0)
    (idRead : Memory.loadU 64 8 memory.bytes base 312 = .ok account) :
    VM.Advances (VM.step wasm guestHost limits) state
      { state with frame := {state.frame with
        code := rest, locals := state.frame.locals.setIfInBounds 1 (.i64 account)} } := by
  let step := VM.step wasm guestHost limits
  let locals := state.frame.locals
  let loadId : List Instr := [.memory (.load .i64 8 false 3 312), .localSet 1] ++ rest
  let afterFlag : List Instr := [.const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0, .localGet 4] ++ loadId
  let loadFlag := .memory (.load .i64 8 false 3 304) :: afterFlag
  have first : step (frame state locals (.localGet 4 :: loadFlag)) =
      .next (frame state locals loadFlag [.i32 base]) := by
    have read := VM.local_get_step wasm guestHost limits (frame state locals []) loadFlag 4
    simpa only [step, frame, locals, baseLocal] using read
  have loadedFlag := LendingSupply.ReceiptSubtraction.step_load_i64 wasm guestHost limits
    (frame state locals []) memory base 304 0 [] afterFlag visible flagRead
  have pointer : step (frame state locals (.localGet 4 :: loadId)) =
      .next (frame state locals loadId [.i32 base]) := by
    have read := VM.local_get_step wasm guestHost limits (frame state locals []) loadId 4
    simpa only [step, frame, locals, baseLocal] using read
  have loadedId := LendingSupply.ReceiptSubtraction.step_load_i64 wasm guestHost limits
    (frame state locals []) memory base 312 account [] (.localSet 1 :: rest) visible idRead
  have finish : step (frame state locals (.localSet 1 :: rest) [.i64 account]) =
      .next (frame state (locals.setIfInBounds 1 (.i64 account)) rest) := by
    have write := VM.local_write_step wasm guestHost limits
      (frame state locals [] [.i64 account]) rest 1 false
    simpa [step, frame, locals, wireLocal, SorobanLean.Wasm.Value.type] using write
  have trace : VM.Advances step (frame state locals (accountResultPrefix ++ rest))
      (frame state (locals.setIfInBounds 1 (.i64 account)) rest) :=
    .next first (.next loadedFlag (.next rfl (.next rfl (.next rfl
      (.next pointer (.next loadedId (.next finish .refl)))))))
  have original : frame state locals (accountResultPrefix ++ rest) = state := by
    simp only [frame, locals, ← code, ← emptyStack]
  rw [original] at trace
  exact (by simpa only [frame, locals, ← emptyStack] using trace)

set_option maxHeartbeats 1200000 in
/-- Continue either successful f249 decoder proof through f436's actual
    status check and account load. The export puts the exact decoded ID in
    local 1 and reaches the next validation instructions. -/
theorem loaded_withdraw_export_accepts_decoded_account
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawAccountResultChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : σ) (top : BitVec 32)
    (caller accountId withdrawals receiver account : Word) (memory : MemoryState)
    (range : (top - 480).toNat + 320 < 2^32)
    (decoded : WithdrawAccountDecoded controller guestHost limits inst initial top
      caller accountId withdrawals receiver account memory) :
    ∃ exportBody resume middle outer rest flagBytes valueBytes,
      withdrawAccountResultContinuation controller.core = some resume ∧
      resume = accountResultPrefix ++ rest ∧
      let args := withdrawExportArgs caller accountId withdrawals receiver
      let start := withdrawExportStart inst initial caller accountId withdrawals receiver exportBody
      let base := top - 480
      let ptr := base + 304
      let saved := withdrawDecoderCaller caller accountId withdrawals receiver base resume middle outer
      let resumed := withdrawDecodedState start saved base {memory with bytes := valueBytes}
      (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "withdraw" args fuel limits =
        let (result, updated) := VM.run controller.core guestHost limits fuel start
        (result, updated.host)) ∧
      Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes ptr 8 8 account = .ok valueBytes ∧
      VM.Advances (VM.step controller.core guestHost limits) start
        { resumed with frame := {saved with code := rest, locals := saved.locals.setIfInBounds 1 (.i64 account)} } := by
  obtain ⟨exportBody, resume, middle, outer, flagBytes, valueBytes, located, fromExport, flagged, savedId, reaches⟩ :=
    decoded
  have accepted : LendingSupply.ReceiptSubtraction.checksPrefix accountResultPrefix resume = true := by
    simpa [controllerWithdrawAccountResultChecked, located] using checked
  obtain ⟨rest, shape⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix accepted
  let base := top - 480
  let start := withdrawExportStart inst initial caller accountId withdrawals receiver exportBody
  let saved := withdrawDecoderCaller caller accountId withdrawals receiver base resume middle outer
  let current : MemoryState := {memory with bytes := valueBytes}
  let resumed := withdrawDecodedState start saved base current
  obtain ⟨flagRead, idRead⟩ := load_decoded_account_words memory base account flagBytes valueBytes range flagged savedId
  have taken := withdraw_account_result_steps controller.core guestHost limits resumed current base accountId account
    rest shape rfl rfl rfl rfl flagRead idRead
  exact ⟨exportBody, resume, middle, outer, rest, flagBytes, valueBytes, located, shape, fromExport,
    flagged, savedId, reaches.trans taken⟩

private def recipientFenceStore : MemoryOp := .store .i32 4 2 304

private def recipientFenceLoad : MemoryOp := .load .i32 4 false 2 304

private def recipientFenceCode : List Instr :=
  [.localGet 4, .const (.i32 4), .memory recipientFenceStore,
    .localGet 4, .memory recipientFenceLoad, .drop]

private def withdrawalVectorTagCode : List Instr :=
  [.localGet 2, .const (.i64 255), .numeric (.bin .i64 .and),
    .const (.i64 75), .numeric (.rel .i64 .ne), .brIf 0]

private def recipientCallCode : List Instr := [.localGet 5, .localGet 3, .call 359]

private def recipientEntryPrefix : List Instr := recipientFenceCode ++ withdrawalVectorTagCode ++ recipientCallCode

def controllerWithdrawRecipientEntryChecked (wasm : Module) : Bool :=
  ((withdrawAccountResultContinuation wasm).any fun resume =>
    LendingSupply.ReceiptSubtraction.checksPrefix recipientEntryPrefix
      (resume.drop accountResultPrefix.length)) &&
    checkedFunction wasm 359 accountDecoderType #[]

private def recipientDecoderFrame (ptr : BitVec 32) (receiver : Word) (body : List Instr) : VM.Frame :=
  { result := none, locals := #[.i32 ptr, .i64 receiver], code := body }

private def withMemory (state : VM.State σ) (memory : MemoryState) : VM.State σ :=
  {state with inst := {state.inst with memory := some memory}}

private theorem recipient_fence_steps
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (base : BitVec 32) (rest : List Instr)
    (localBase : state.frame.locals[4]? = some (.i32 base))
    (visible : state.inst.memory = some memory)
    (fits : Memory.effectiveAddress base 304 + 4 ≤ memory.bytes.size) :
    ∃ written, Memory.store memory.bytes base 304 4 (4#32) = .ok written ∧
      VM.Advances (VM.step wasm guestHost limits)
        (frame state state.frame.locals (recipientFenceCode ++ rest))
        (frame (withMemory state {memory with bytes := written}) state.frame.locals rest) := by
  let location := Memory.effectiveAddress base 304
  let bytes := Memory.disassembleLE 4 4
  let written := Memory.writeBytes memory.bytes location bytes
  let updated : MemoryState := { memory with bytes := written }
  let next := withMemory state updated
  let locals := state.frame.locals
  let step := VM.step wasm guestHost limits
  let afterStore := .localGet 4 :: .memory recipientFenceLoad :: .drop :: rest
  have stored : Memory.store memory.bytes base 304 4 (4#32) = .ok written := by
    simp only [Memory.store, ite_eq_left fits]
    rfl
  have writtenFits : Memory.effectiveAddress base 304 + 4 ≤ written.size := by
    simpa only [written, Memory.writeBytes_size] using fits
  have reads : Memory.readBytes written location 4 = bytes := by
    have within : location + bytes.length ≤ memory.bytes.size := by
      simpa [bytes, location] using fits
    simpa only [bytes, Memory.disassembleLE_length] using Memory.readBytes_writeBytes memory.bytes bytes within
  have loaded : Memory.loadU 32 4 written base 304 = .ok 4 := by
    unfold Memory.loadU Memory.load
    rw [ite_eq_left writtenFits, reads]
    rfl
  have first : step (frame state locals (recipientFenceCode ++ rest)) =
      .next (frame state locals (.const (.i32 4) :: .memory recipientFenceStore :: afterStore) [.i32 base]) := by
    have load := VM.local_get_step wasm guestHost limits (frame state locals [])
      (.const (.i32 4) :: .memory recipientFenceStore :: afterStore) 4
    simpa only [step, frame, locals, recipientFenceCode, afterStore, localBase,
      List.cons_append, List.nil_append] using load
  have wrote : step (frame state locals (.memory recipientFenceStore :: afterStore) [.i32 4, .i32 base]) =
      .next (frame next locals afterStore) := by
    have evaluated : Operands.evalMemory recipientFenceStore state.inst.memory [.i32 4, .i32 base] =
        .ok (some updated, []) := by
      rw [visible]
      have store := Operands.store_step memory base 304 .i32 4 2 (4#32) [] (by decide)
      change Operands.evalMemory recipientFenceStore (some memory) [.i32 4, .i32 base] = _ at store
      rw [stored] at store
      exact store
    let before := frame state locals (.memory recipientFenceStore :: afterStore) [.i32 4, .i32 base]
    let execute : Except Trap (VM.Step σ) := do
      let (updatedMemory, stack) ← Operands.evalMemory recipientFenceStore state.inst.memory [.i32 4, .i32 base]
      return .next { state with
        inst := {state.inst with memory := updatedMemory}
        frame := {state.frame with locals, code := afterStore, stack} }
    change (match execute with
      | .error trap => VM.Step.done (.error trap) before
      | .ok result => result) = _
    dsimp only [execute]
    rw [evaluated]
    rfl
  have reloadPointer : step (frame next locals afterStore) =
      .next (frame next locals (.memory recipientFenceLoad :: .drop :: rest) [.i32 base]) := by
    have load := VM.local_get_step wasm guestHost limits (frame next locals [])
      (.memory recipientFenceLoad :: .drop :: rest) 4
    simpa only [step, frame, locals, afterStore, next, withMemory, localBase] using load
  have readBack := LendingSupply.ReceiptSubtraction.step_load_i32 wasm guestHost limits
    (frame next locals []) updated base 304 4 2 4 [] (.drop :: rest) (by decide) rfl loaded
  exact ⟨written, stored, .next first (.next rfl (.next wrote (.next reloadPointer (.next readBack (.next rfl .refl)))))⟩

private theorem valid_vector_tag_reaches_recipient_call
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (ptr : BitVec 32) (withdrawals receiver : Word) (rest : List Instr)
    (vectorLocal : state.frame.locals[2]? = some (.i64 withdrawals))
    (pointerLocal : state.frame.locals[5]? = some (.i32 ptr))
    (receiverLocal : state.frame.locals[3]? = some (.i64 receiver))
    (tagged : withdrawals &&& 255 = 75) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state state.frame.locals ((withdrawalVectorTagCode ++ recipientCallCode) ++ rest))
      (frame state state.frame.locals (.call 359 :: rest) [.i64 receiver, .i32 ptr]) := by
  let locals := state.frame.locals
  let step := VM.step wasm guestHost limits
  let checked := .const (.i64 255) :: .numeric (.bin .i64 .and) :: .const (.i64 75) ::
    .numeric (.rel .i64 .ne) :: .brIf 0 :: recipientCallCode ++ rest
  have first : step (frame state locals ((withdrawalVectorTagCode ++ recipientCallCode) ++ rest)) =
      .next (frame state locals checked [.i64 withdrawals]) := by
    have read := VM.local_get_step wasm guestHost limits (frame state locals []) checked 2
    simpa only [step, frame, checked, locals, withdrawalVectorTagCode, vectorLocal,
      List.cons_append, List.nil_append] using read
  have tagStep : step (frame state locals
      (.numeric (.rel .i64 .ne) :: .brIf 0 :: recipientCallCode ++ rest)
      [.i64 75, .i64 (withdrawals &&& 255)]) =
      .next (frame state locals (.brIf 0 :: recipientCallCode ++ rest) [.i32 0]) := by
    rw [tagged]
    rfl
  have loadPointer : step (frame state locals (recipientCallCode ++ rest)) =
      .next (frame state locals (.localGet 3 :: .call 359 :: rest) [.i32 ptr]) := by
    have read := VM.local_get_step wasm guestHost limits (frame state locals []) (.localGet 3 :: .call 359 :: rest) 5
    simpa only [step, frame, recipientCallCode, locals, pointerLocal, List.cons_append, List.nil_append] using read
  have loadReceiver : step (frame state locals (.localGet 3 :: .call 359 :: rest) [.i32 ptr]) =
      .next (frame state locals (.call 359 :: rest) [.i64 receiver, .i32 ptr]) := by
    have read := VM.local_get_step wasm guestHost limits (frame state locals [] [.i32 ptr]) (.call 359 :: rest) 3
    simpa only [step, frame, locals, receiverLocal] using read
  exact .next first (.next rfl (.next rfl (.next rfl (.next tagStep
    (.next rfl (.next loadPointer (.next loadReceiver .refl)))))))

/-- The public Withdraw trace through f436's vector guard and entry into f359. -/
def WithdrawRecipientDecoderEntered {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : σ)
    (top : BitVec 32) (caller accountId withdrawals receiver account : Word) (memory : MemoryState) : Prop :=
    ∃ exportBody resume middle outer tail decoderBody valueBytes fenceBytes,
      withdrawAccountResultContinuation controller.core = some resume ∧
      resume = accountResultPrefix ++ recipientEntryPrefix ++ tail ∧
      controller.core.functions[359 - controller.core.imports.size]?.map (·.body) = some decoderBody ∧
      let args := withdrawExportArgs caller accountId withdrawals receiver
      let start := withdrawExportStart inst initial caller accountId withdrawals receiver exportBody
      let base := top - 480
      let ptr := base + 304
      let saved := withdrawDecoderCaller caller accountId withdrawals receiver base tail middle outer
      let saved := {saved with locals := saved.locals.setIfInBounds 1 (.i64 account)}
      let entered := { (withdrawDecodedState start saved base {memory with bytes := fenceBytes}) with
        frame := recipientDecoderFrame ptr receiver decoderBody
        callers := saved :: start.callers }
      (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "withdraw" args fuel limits =
        let (result, updated) := VM.run controller.core guestHost limits fuel start
        (result, updated.host)) ∧
      Memory.store valueBytes base 304 4 (4#32) = .ok fenceBytes ∧
      fenceBytes.size = memory.bytes.size ∧
      VM.Advances (VM.step controller.core guestHost limits) start entered

set_option maxHeartbeats 4000000 in
/-- A successful account decode feeds the actual f436 vector tag check.
    A vector-tagged request reaches f359 with the receiver word and exact
    scratch pointer, retaining the accepted account ID in the caller frame. -/
theorem loaded_withdraw_export_enters_recipient_decoder
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (accountChecked : controllerWithdrawAccountResultChecked controller.core = true)
    (recipientChecked : controllerWithdrawRecipientEntryChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : σ) (top : BitVec 32)
    (caller accountId withdrawals receiver account : Word) (memory : MemoryState)
    (range : (top - 480).toNat + 320 < 2^32)
    (fenceFits : (top - 480).toNat + 308 ≤ memory.bytes.size)
    (localsRoom : 2 ≤ limits.locals)
    (vectorTagged : withdrawals &&& 255 = 75)
    (decoded : WithdrawAccountDecoded controller guestHost limits inst initial top
      caller accountId withdrawals receiver account memory) :
    WithdrawRecipientDecoderEntered controller guestHost limits inst initial top
      caller accountId withdrawals receiver account memory := by
  obtain ⟨exportBody, resume, middle, outer, rest, flagBytes, valueBytes, located, afterDecode,
    fromExport, flagged, savedId, accepted⟩ :=
    loaded_withdraw_export_accepts_decoded_account controller accountChecked guestHost limits inst initial top
      caller accountId withdrawals receiver account memory range decoded
  obtain ⟨prefixChecked, helperChecked⟩ := Bool.and_eq_true_iff.mp recipientChecked
  have suffixChecked : LendingSupply.ReceiptSubtraction.checksPrefix recipientEntryPrefix rest = true := by
    simpa [located, afterDecode, List.drop_left] using prefixChecked
  obtain ⟨tail, nextCode⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix suffixChecked
  obtain ⟨fn, defined, found, signature, noLocals, _⟩ := checked_function helperChecked
  have helperBody : controller.core.functions[359 - controller.core.imports.size]?.map (·.body) = some fn.body := by
    rw [found]
    rfl
  let base := top - 480
  let ptr := base + 304
  let start := withdrawExportStart inst initial caller accountId withdrawals receiver exportBody
  let saved := withdrawDecoderCaller caller accountId withdrawals receiver base resume middle outer
  let locals := saved.locals.setIfInBounds 1 (.i64 account)
  let current : MemoryState := {memory with bytes := valueBytes}
  let state := withdrawDecodedState start saved base current
  let before := frame state locals rest
  have sameSize : valueBytes.size = memory.bytes.size :=
    (Memory.store_spec savedId).1.trans (Memory.store_spec flagged).1
  have writable : Memory.effectiveAddress base 304 + 4 ≤ current.bytes.size := by
    change base.toNat + 304 + 4 ≤ valueBytes.size
    rwa [sameSize]
  have localBase : before.frame.locals[4]? = some (.i32 base) := rfl
  obtain ⟨fenceBytes, wrote, fence⟩ := recipient_fence_steps controller.core guestHost limits before
    current base ((withdrawalVectorTagCode ++ recipientCallCode) ++ tail) localBase rfl writable
  have atFence : frame before before.frame.locals
      (recipientFenceCode ++ ((withdrawalVectorTagCode ++ recipientCallCode) ++ tail)) = before := by
    have code : recipientFenceCode ++ ((withdrawalVectorTagCode ++ recipientCallCode) ++ tail) = rest := by
      rw [nextCode]
      simp [recipientEntryPrefix, List.append_assoc]
    simp only [frame, before, code]
  rw [atFence] at fence
  let afterFence := withMemory before {current with bytes := fenceBytes}
  let beforeCall := frame afterFence locals (.call 359 :: tail) [.i64 receiver, .i32 ptr]
  have vector := valid_vector_tag_reaches_recipient_call controller.core guestHost limits afterFence
    ptr withdrawals receiver tail rfl rfl rfl vectorTagged
  let callerFrame := { beforeCall.frame with code := tail, stack := [] }
  let entered := { beforeCall with
    frame := recipientDecoderFrame ptr receiver fn.body
    callers := callerFrame :: beforeCall.callers }
  have call : VM.step controller.core guestHost limits beforeCall = .next entered := by
    have room : ¬ 2 > limits.locals := by omega
    have step := VM.call_defined_step controller.core guestHost limits
      (frame afterFence locals [] [.i64 receiver, .i32 ptr]) tail 359 accountDecoderType fn defined found signature
    dsimp only at step
    rw [noLocals] at step
    simpa [beforeCall, entered, callerFrame, frame, recipientDecoderFrame, accountDecoderType,
      SorobanLean.Wasm.Value.type, room] using step
  exact ⟨exportBody, resume, middle, outer, tail, fn.body, valueBytes, fenceBytes, located,
    by rw [afterDecode, nextCode, List.append_assoc], helperBody, fromExport, wrote,
    (Memory.store_spec wrote).1.trans sameSize,
    accepted.trans (fence.trans (vector.trans (.next call .refl)))⟩

private def recipientVoidTest : List Instr :=
  [.localGet 1, .const (.i64 Value.fromVoid), .numeric (.rel .i64 .ne)]

private def recipientVoidWrites : List Instr :=
  [.localGet 0, .const (.i64 0), .memory (.store .i64 8 3 0)]

private def recipientVoidCode (present : List Instr) : List Instr :=
  recipientVoidTest ++ .ite none present [] :: recipientVoidWrites

private def recipientVoidBodyChecked (body : List Instr) : Bool :=
  LendingSupply.ReceiptSubtraction.checksPrefix recipientVoidTest body &&
    match body.drop recipientVoidTest.length with
    | .ite none _ [] :: writes =>
      (writes.length == recipientVoidWrites.length) &&
        LendingSupply.ReceiptSubtraction.checksPrefix recipientVoidWrites writes
    | _ => false

def controllerWithdrawVoidRecipientChecked (wasm : Module) : Bool :=
  (bodyAt wasm 359).any recipientVoidBodyChecked

private theorem checked_recipient_void_code {body : List Instr} (checked : recipientVoidBodyChecked body = true) :
    ∃ present, body = recipientVoidCode present := by
  obtain ⟨test, arm⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨tail, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix test
  rw [List.drop_left] at arm
  split at arm
  · rename_i present writes
    obtain ⟨size, stored⟩ := Bool.and_eq_true_iff.mp arm
    obtain ⟨rest, shape⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix stored
    have length : rest.length = 0 := by
      have size := beq_iff_eq.mp size
      rw [shape, List.length_append] at size
      omega
    have empty := List.eq_nil_of_length_eq_zero length
    exact ⟨present, by simp [shape, empty, recipientVoidCode]⟩
  · contradiction

private theorem withdraw_void_recipient_steps
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (saved : VM.Frame) (ptr : BitVec 32) (memory : MemoryState) (bytes : Memory.LinearMemory)
    (present : List Instr)
    (visible : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok bytes) :
    VM.Advances (VM.step wasm guestHost limits)
      { state with
        frame := recipientDecoderFrame ptr Value.fromVoid (recipientVoidCode present)
        callers := saved :: state.callers }
      (withMemory {state with frame := saved} {memory with bytes}) := by
  let active := {state with callers := saved :: state.callers}
  let decoder := recipientDecoderFrame ptr Value.fromVoid
  let updated := {memory with bytes}
  let afterStore := withMemory {active with frame := decoder []} updated
  have wrote := LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
    {active with frame := decoder []} memory ptr 0 0 bytes [] visible stored
  have finished : VM.step wasm guestHost limits afterStore =
      .next (withMemory {state with frame := saved} updated) := rfl
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl
    (.next rfl (.next rfl (.next wrote (.next finished .refl))))))))

set_option maxHeartbeats 2500000 in
/-- The full-close fixture omits an explicit recipient. From the pinned
    public Withdraw call, f359 accepts the Void word, stores status zero
    and resumes the original f436 frame without changing the account ID
    or any scratch bytes outside the recipient status word. -/
theorem loaded_withdraw_export_decodes_void_recipient
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawVoidRecipientChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : σ) (top : BitVec 32)
    (caller accountId withdrawals account : Word) (memory : MemoryState)
    (bounds : ((top - 480) + 304 : BitVec 32).toNat + 8 ≤ memory.bytes.size)
    (reached : WithdrawRecipientDecoderEntered controller guestHost limits inst initial top
      caller accountId withdrawals Value.fromVoid account memory) :
    ∃ exportBody resume middle outer tail valueBytes fenceBytes recipientBytes,
      withdrawAccountResultContinuation controller.core = some resume ∧
      resume = accountResultPrefix ++ recipientEntryPrefix ++ tail ∧
      let args := withdrawExportArgs caller accountId withdrawals Value.fromVoid
      let start := withdrawExportStart inst initial caller accountId withdrawals Value.fromVoid exportBody
      let base := top - 480
      let ptr := base + 304
      let saved := withdrawDecoderCaller caller accountId withdrawals Value.fromVoid base tail middle outer
      let saved := {saved with locals := saved.locals.setIfInBounds 1 (.i64 account)}
      (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "withdraw" args fuel limits =
        let (result, updated) := VM.run controller.core guestHost limits fuel start
        (result, updated.host)) ∧
      Memory.store valueBytes base 304 4 (4#32) = .ok fenceBytes ∧
      Memory.store fenceBytes ptr 0 8 (0#64) = .ok recipientBytes ∧
      (∀ i, i < ptr.toNat ∨ ptr.toNat + 8 ≤ i → recipientBytes[i]? = fenceBytes[i]?) ∧
      VM.Advances (VM.step controller.core guestHost limits) start
        (withdrawDecodedState start saved base {memory with bytes := recipientBytes}) := by
  obtain ⟨exportBody, resume, middle, outer, tail, decoderBody, valueBytes, fenceBytes, located, shape,
    decoderFound, fromExport, fenceStored, fenceSize, entered⟩ := reached
  have decoderChecked : recipientVoidBodyChecked decoderBody = true := by
    unfold controllerWithdrawVoidRecipientChecked bodyAt definedFunctionAt at checked
    by_cases imported : 359 < controller.core.imports.size
    · simp [imported] at checked
    · rw [ite_eq_right imported, decoderFound] at checked
      exact checked
  obtain ⟨present, decoderShape⟩ := checked_recipient_void_code decoderChecked
  let base := top - 480
  let ptr := base + 304
  let start := withdrawExportStart inst initial caller accountId withdrawals Value.fromVoid exportBody
  let saved := withdrawDecoderCaller caller accountId withdrawals Value.fromVoid base tail middle outer
  let saved := {saved with locals := saved.locals.setIfInBounds 1 (.i64 account)}
  let current : MemoryState := {memory with bytes := fenceBytes}
  let resumed := withdrawDecodedState start saved base current
  have fits : Memory.effectiveAddress ptr 0 + 8 ≤ fenceBytes.size := by
    rw [fenceSize]
    exact bounds
  obtain ⟨recipientBytes, stored, _⟩ := scratch_word_store fenceBytes ptr 0 0 fits
  have returned := withdraw_void_recipient_steps controller.core guestHost limits resumed saved
    ptr current recipientBytes present rfl stored
  rw [decoderShape] at entered
  have untouched : ∀ i, i < ptr.toNat ∨ ptr.toNat + 8 ≤ i → recipientBytes[i]? = fenceBytes[i]? := by
    intro i outside
    exact (Memory.store_spec stored).2.2 i (by simpa [Memory.effectiveAddress] using outside)
  exact ⟨exportBody, resume, middle, outer, tail, valueBytes, fenceBytes, recipientBytes, located,
    shape, fromExport, fenceStored, stored, untouched, entered.trans returned⟩

end LendingWithdraw

#audit_soroban_theorem LendingWithdraw.loaded_withdraw_copies_scratch
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_vector_operands
#audit_soroban_theorem LendingWithdraw.withdraw_vector_decodes_request
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_builds_pool_request
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_writes_scratch_source
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_initializes_scratch
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_export_enters_account_decoder
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_export_decodes_inline_account
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_export_decodes_object_account
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_export_accepts_decoded_account
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_export_enters_recipient_decoder
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_export_decodes_void_recipient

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
  unless LendingWithdraw.controllerWithdrawEntryChecked controller.core &&
      LendingWithdraw.controllerWithdrawAccountResultChecked controller.core &&
      LendingWithdraw.controllerWithdrawRecipientEntryChecked controller.core &&
      LendingWithdraw.controllerWithdrawVoidRecipientChecked controller.core &&
      LendingVerification.AccountIdDecoder.objectChecked controller.core &&
      LendingWithdraw.controllerWithdrawCallChecked controller.core &&
      LendingWithdraw.controllerWithdrawScratchCopyChecked controller.core &&
      LendingWithdraw.controllerWithdrawScratchSourceChecked controller.core &&
      LendingWithdraw.controllerWithdrawScratchInitChecked controller.core &&
      LendingWithdraw.poolWithdrawExportChecked pool.core do
    throw (IO.userError "withdraw call path differs from the checked release shape")
  IO.println "Controller withdraw entry, account decoder, scratch preparation, argument builder and Pool export match."
