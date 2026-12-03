import ReceiptSubtraction
import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import SorobanLean.Wasm.Execution

namespace LendingVerification.AccountIdDecoder

open SorobanLean.Wasm

def accountDecoderIndex : Nat := 249

/-- Defined function body used by the released Controller account decoder. -/
def decoderBodyAt (wasm : Module) (decoder : Nat) : Option (List Instr) :=
  if wasm.imports.size ≤ decoder then
    wasm.functions[decoder - wasm.imports.size]?.map (·.body)
  else none

def accountDecoderBody (wasm : Module) : Option (List Instr) :=
  if wasm.imports.size ≤ accountDecoderIndex then
    wasm.functions[accountDecoderIndex - wasm.imports.size]?.map (·.body)
  else none

private def writeDecodedAccount : List Instr :=
  [.localSet 1, .localGet 0, .localGet 3, .memory (.store .i64 8 3 0),
    .localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]

private def accountObjectIndex : Nat := 59

private def readAccountObject (objectIndex : Nat) : List Instr := [.localGet 1, .call objectIndex]

private def inlineAccount : List Instr :=
  [.localGet 1, .const (.i64 8), .numeric (.bin .i64 .shrU), .br 1]

private def wrongAccountTag : List Instr :=
  [.const (.i64 1), .localSet 3, .const (.i64 34359740419), .br 2]

private def inlineAccountGuard : List Instr :=
  [.localGet 2, .const (.i32 6), .numeric (.rel .i32 .ne), .ite none wrongAccountTag []]

private def accountTagCode : List Instr :=
  [.localGet 1, .numeric .wrapI64, .const (.i32 255), .numeric (.bin .i32 .and),
    .localTee 2, .const (.i32 64), .numeric (.rel .i32 .ne)]

private def accountDecoderCode (objectIndex : Nat) : List Instr :=
  .block (some .i64) (accountTagCode ++ .ite none (inlineAccountGuard ++ inlineAccount) [] :: readAccountObject objectIndex)
    :: writeDecodedAccount

private def accountDecoderCodeChecked (objectIndex : Nat) : List Instr → Bool
  | [.block (some .i64) [
      .localGet 1, .numeric .wrapI64, .const (.i32 tagMask), .numeric (.bin .i32 .and),
      .localTee 2, .const (.i32 objectTag), .numeric (.rel .i32 .ne),
      .ite none [
        .localGet 2, .const (.i32 smallTag), .numeric (.rel .i32 .ne),
        .ite none [.const (.i64 flag), .localSet 3, .const (.i64 errorValue), .br 2] [],
        .localGet 1, .const (.i64 shift), .numeric (.bin .i64 .shrU), .br 1] [],
      .localGet 1, .call importedIndex],
    .localSet 1, .localGet 0, .localGet 3, .memory (.store .i64 8 3 flagOffset),
    .localGet 0, .localGet 1, .memory (.store .i64 8 3 valueOffset)] =>
      decide (importedIndex = objectIndex ∧ tagMask = 255 ∧ objectTag = 64 ∧ smallTag = 6 ∧ flag = 1 ∧
        errorValue = 34359740419 ∧ shift = 8 ∧ flagOffset = 0 ∧ valueOffset = 8)
  | _ => false

private theorem account_decoder_code_shape {objectIndex : Nat} {code : List Instr}
    (checked : accountDecoderCodeChecked objectIndex code = true) : code = accountDecoderCode objectIndex := by
  unfold accountDecoderCodeChecked at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

/-- Check the complete body of the released shared account decoder. -/
def inlineCheckedAt (wasm : Module) (decoder objectIndex : Nat) : Bool :=
  (decoderBodyAt wasm decoder).any (accountDecoderCodeChecked objectIndex)

def inlineChecked (wasm : Module) : Bool :=
  inlineCheckedAt wasm accountDecoderIndex accountObjectIndex

private def decoderFrame (ptr : BitVec 32) (account : BitVec 64) (tag : BitVec 32)
    (code : List Instr) (stack : List Value := []) (labels : List VM.Label := []) : VM.Frame :=
  { result := none, locals := #[.i32 ptr, .i64 account, .i32 tag, .i64 0], code, stack, labels }

private def decoderResultLabel : VM.Label := ⟨.block, some .i64, [], writeDecodedAccount⟩

private def accountTagResultFrame (objectIndex : Nat) (ptr : BitVec 32) (wire : BitVec 64) (tag : BitVec 32) : VM.Frame :=
  decoderFrame ptr wire tag (.ite none (inlineAccountGuard ++ inlineAccount) [] :: readAccountObject objectIndex)
    [.i32 (Integer.evalRel .ne tag 64)] [decoderResultLabel]

/-- Both encodings share the Wasm prefix that extracts the low-byte tag and
    tests whether the account uses an object handle. -/
private theorem reaches_account_tag_result (objectIndex : Nat)
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (ptr : BitVec 32) (wire : BitVec 64) (tag : BitVec 32)
    (tagged : Integer.wrapI64 wire &&& 255 = tag) :
    VM.Advances (VM.step wasm guestHost limits)
      {state with frame := decoderFrame ptr wire 0 (accountDecoderCode objectIndex)}
      {state with frame := accountTagResultFrame objectIndex ptr wire tag} := by
  let step := VM.step wasm guestHost limits
  let objectCheckRest := .localTee 2 :: .const (.i32 64) :: .numeric (.rel .i32 .ne) ::
    .ite none (inlineAccountGuard ++ inlineAccount) [] :: readAccountObject objectIndex
  let inResult := fun tag code stack =>
    {state with frame := decoderFrame ptr wire tag code stack [decoderResultLabel]}
  have masked : step (inResult 0 (.numeric (.bin .i32 .and) :: objectCheckRest)
      [.i32 255, .i32 (Integer.wrapI64 wire)]) =
      .next (inResult 0 objectCheckRest [.i32 tag]) := by
    change (.next (inResult 0 objectCheckRest [.i32 (Integer.wrapI64 wire &&& 255)]) : VM.Step σ) = _
    rw [tagged]
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next masked
    (.next rfl (.next rfl (.next rfl .refl)))))))

private theorem selects_inline_account (objectIndex : Nat)
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (ptr : BitVec 32) (wire : BitVec 64)
    (inlineTag : Integer.wrapI64 wire &&& 255 = 6) :
    VM.Advances (VM.step wasm guestHost limits)
      {state with frame := decoderFrame ptr wire 0 (accountDecoderCode objectIndex)}
      {state with frame := decoderFrame ptr wire 6 writeDecodedAccount [.i64 (wire >>> 8)]} := by
  let step := VM.step wasm guestHost limits
  let resultLabel := decoderResultLabel
  let nonObjectLabel : VM.Label := ⟨.block, none, [], readAccountObject objectIndex⟩
  let inSmallCheck := fun code stack =>
    {state with frame := decoderFrame ptr wire 6 code stack [nonObjectLabel, resultLabel]}
  let inner := .ite none wrongAccountTag [] :: inlineAccount
  let emptyLabels := (⟨.block, none, [], inlineAccount⟩ : VM.Label) :: nonObjectLabel :: [resultLabel]
  let afterEmptyBranch := {state with frame := decoderFrame ptr wire 6 [] [] emptyLabels}
  have smallTest : step (inSmallCheck (.numeric (.rel .i32 .ne) :: inner) [.i32 6, .i32 6]) =
      .next (inSmallCheck inner [.i32 0]) := rfl
  have takesSmall : step (inSmallCheck inner [.i32 0]) = .next afterEmptyBranch := rfl
  have doneCheck : step afterEmptyBranch = .next (inSmallCheck inlineAccount []) := rfl
  have decoded : step (inSmallCheck [.numeric (.bin .i64 .shrU), .br 1]
      [.i64 8, .i64 wire]) = .next (inSmallCheck [.br 1] [.i64 (wire >>> 8)]) := rfl
  have leavesBlock : step (inSmallCheck [.br 1] [.i64 (wire >>> 8)]) =
      .next {state with frame := decoderFrame ptr wire 6 writeDecodedAccount [.i64 (wire >>> 8)]} :=
    rfl
  have inlinePath : VM.Advances step (inSmallCheck (inlineAccountGuard ++ inlineAccount) [])
      {state with frame := decoderFrame ptr wire 6 writeDecodedAccount [.i64 (wire >>> 8)]} :=
    .next rfl (.next rfl (.next smallTest (.next takesSmall (.next doneCheck
      (.next rfl (.next rfl (.next decoded (.next leavesBlock .refl))))))))
  exact (reaches_account_tag_result objectIndex wasm guestHost limits state ptr wire 6 inlineTag).trans
    (.next rfl inlinePath)

private theorem writes_decoded_account
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire decoded : BitVec 64) (tag : BitVec 32) (flagBytes valueBytes : Memory.LinearMemory)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 decoded = .ok valueBytes) :
    let active := {state with callers := caller :: outer}
    VM.Advances (VM.step wasm guestHost limits)
      {active with frame := decoderFrame ptr wire tag writeDecodedAccount [.i64 decoded]}
      { state with
        frame := caller
        callers := outer
        inst := {state.inst with memory := some {memory with bytes := valueBytes}} } := by
  intro active
  let step := VM.step wasm guestHost limits
  let flagMemory := {memory with bytes := flagBytes}
  let valueMemory := {memory with bytes := valueBytes}
  let afterFlag := {active with inst := {state.inst with memory := some flagMemory}}
  let afterValue := {active with inst := {state.inst with memory := some valueMemory}}
  let afterFlagCode : List Instr := [.localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]
  let beforeFlag := decoderFrame ptr decoded tag (.memory (.store .i64 8 3 0) :: afterFlagCode)
    [.i64 0, .i32 ptr]
  have wroteFlag : step {active with frame := beforeFlag} =
      .next {afterFlag with frame := decoderFrame ptr decoded tag afterFlagCode} :=
    LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
      {active with frame := decoderFrame ptr decoded tag []} memory ptr 0 0 flagBytes afterFlagCode visible flagStored
  let beforeValue := decoderFrame ptr decoded tag [.memory (.store .i64 8 3 8)] [.i64 decoded, .i32 ptr]
  have wroteValue : step {afterFlag with frame := beforeValue} =
      .next {afterValue with frame := decoderFrame ptr decoded tag []} :=
    LendingSupply.ReceiptSubtraction.step_store_i64 wasm guestHost limits
      {afterFlag with frame := decoderFrame ptr decoded tag []} flagMemory ptr 8 decoded valueBytes [] rfl valueStored
  have returns : step {afterValue with frame := decoderFrame ptr decoded tag []} =
      .next {afterValue with frame := caller, callers := outer} := rfl
  exact .next rfl (.next rfl (.next rfl (.next wroteFlag
    (.next rfl (.next rfl (.next wroteValue (.next returns .refl)))))))

/-- On an inline unsigned account ID, the shared decoder writes success and
    the exact decoded account ID into its two-word result and resumes its
    caller. The frame inputs and memory stores are the Wasm-level interface. -/
theorem inline_account_decoder_returns_at (decoder objectIndex : Nat)
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire : BitVec 64) (flagBytes valueBytes : Memory.LinearMemory)
    (checked : inlineCheckedAt wasm decoder objectIndex = true)
    (inlineTag : Integer.wrapI64 wire &&& 255 = 6)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 (wire >>> 8) = .ok valueBytes) :
    ∃ code, decoderBodyAt wasm decoder = some code ∧
      VM.Advances (VM.step wasm guestHost limits)
        {state with frame := decoderFrame ptr wire 0 code, callers := caller :: outer}
        { state with
          frame := caller
          callers := outer
          inst := {state.inst with memory := some {memory with bytes := valueBytes}} } := by
  cases found : decoderBodyAt wasm decoder with
  | none => simp [inlineCheckedAt, found] at checked
  | some code =>
    have accepted : accountDecoderCodeChecked objectIndex code = true := by
      simpa [inlineCheckedAt, found] using checked
    have exactCode := account_decoder_code_shape accepted
    refine ⟨code, rfl, ?_⟩
    rw [exactCode]
    have chosen := selects_inline_account objectIndex wasm guestHost limits
      {state with callers := caller :: outer} ptr wire inlineTag
    exact chosen.trans (writes_decoded_account wasm guestHost limits state caller outer memory
      ptr wire (wire >>> 8) 6 flagBytes valueBytes visible flagStored valueStored)

theorem inline_account_decoder_returns
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire : BitVec 64) (flagBytes valueBytes : Memory.LinearMemory)
    (checked : inlineChecked wasm = true)
    (inlineTag : Integer.wrapI64 wire &&& 255 = 6)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 (wire >>> 8) = .ok valueBytes) :
    ∃ code, accountDecoderBody wasm = some code ∧
      VM.Advances (VM.step wasm guestHost limits)
        {state with frame := decoderFrame ptr wire 0 code, callers := caller :: outer}
        { state with
          frame := caller
          callers := outer
          inst := {state.inst with memory := some {memory with bytes := valueBytes}} } :=
  inline_account_decoder_returns_at accountDecoderIndex accountObjectIndex
    wasm guestHost limits state caller outer memory ptr wire flagBytes valueBytes checked inlineTag visible flagStored valueStored

private def accountObjectImport : Import := ⟨"i", "0", 0⟩
private def accountObjectType : FuncType := ⟨#[.i64], some .i64⟩

private def decoderMemoryExported (wasm : Module) : Bool :=
  wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

/-- Check the shared decoder, its object-to-U64 import and the linked Host's
    memory visibility for this Controller artifact. -/
def objectCheckedAt (wasm : Module) (decoder objectIndex : Nat) : Bool :=
  inlineCheckedAt wasm decoder objectIndex &&
    decide (objectIndex < wasm.imports.size ∧
      wasm.imports[objectIndex]? = some accountObjectImport ∧
      (VM.functionType wasm objectIndex).toOption = some accountObjectType) &&
    decoderMemoryExported wasm

def objectChecked (wasm : Module) : Bool :=
  objectCheckedAt wasm accountDecoderIndex accountObjectIndex

open SorobanLean.Host in
theorem inline_u64_wire (id : BitVec 64) (small : id.toNat < GuestU64.smallMaxExclusive) :
    Integer.wrapI64 (GuestU64.encodeInline id) &&& 255 = 6 ∧
      id = GuestU64.encodeInline id >>> 8 := by
  have encoded : (GuestU64.encodeInline id).toNat = 256 * id.toNat + 6 := by
    rw [GuestU64.encodeInline, SorobanLean.Host.Value.pack_nat, BitVec.toNat_setWidth,
      Nat.mod_eq_of_lt (show id.toNat < 2^56 from small)]
    change id.toNat * 256 + 6 = _
    omega
  constructor
  · apply BitVec.eq_of_toNat_eq
    simp only [Integer.wrapI64, BitVec.toNat_and, BitVec.toNat_setWidth]
    change ((GuestU64.encodeInline id).toNat % 2^32) &&& (2^8 - 1) = 6
    rw [Nat.and_two_pow_sub_one_eq_mod, Nat.mod_mod_of_dvd _ (by decide : 2^8 ∣ 2^32), encoded]
    omega
  · apply BitVec.eq_of_toNat_eq
    rw [BitVec.toNat_ushiftRight, encoded, Nat.shiftRight_eq_div_pow]
    omega

private theorem object_tag_matches_wasm (wire : BitVec 64)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64) :
    Integer.wrapI64 wire &&& 255 = 64 := by
  have lowByte := congrArg BitVec.toNat tagged
  change wire.toNat % 2^8 = 64 at lowByte
  apply BitVec.eq_of_toNat_eq
  simp only [Integer.wrapI64, BitVec.toNat_and, BitVec.toNat_setWidth]
  change (wire.toNat % 2^32) &&& (2^8 - 1) = 64
  rw [Nat.and_two_pow_sub_one_eq_mod, Nat.mod_mod_of_dvd _ (by decide : 2^8 ∣ 2^32)]
  exact lowByte

open SorobanLean.Host in
theorem guest_object_u64_reply (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (wire decoded : BitVec 64)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (readValue : GuestObjects.readU64 state.objects wire = .ok decoded) :
    GuestLedger.invoke ctx ⟨"i", "0", 0⟩ #[.i64 wire] memory state =
      ⟨.ok (some (.i64 decoded)), memory, state⟩ := by
  change GuestLedger.invoke ctx accountObjectImport #[.i64 wire] memory state = _
  have routed : GuestLedger.route accountObjectImport = some .integer := rfl
  have imported : GuestInt256.invoke accountObjectImport #[.i64 wire] memory state.objects =
      ⟨.ok (some (.i64 decoded)), memory, state.objects⟩ := by
    let read : Except Trap (BitVec 64) :=
      if SorobanLean.Host.Value.rawTag wire = 64 then GuestObjects.readU64 state.objects wire
      else .error GuestObjects.unexpectedType
    change (match read.map (fun result => (result, state.objects)) with
      | .error trap => (⟨.error trap, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
      | .ok (result, objects) => ⟨.ok (some (.i64 result)), memory, objects⟩) = _
    simp only [read, tagged, ite_true, readValue]
    rfl
  simp only [GuestLedger.invoke, routed, imported]

open SorobanLean.Host in
private theorem linked_object_account_reply
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (wire decoded : BitVec 64)
    (memoryExported : decoderMemoryExported wasm = true)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (readValue : GuestObjects.readU64 state.objects wire = .ok decoded) :
    LinkedLedger.contractFrameHost protocol wasm ctx runChild accountObjectImport #[.i64 wire] memory state =
      ⟨.ok (some (.i64 decoded)), memory, state⟩ := by
  have unsigned : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects accountObjectImport #[.i64 wire]) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger protocol wasm ctx runChild accountObjectImport #[.i64 wire]
    memory state memoryExported rfl rfl (Or.inl (by change "i" ≠ "l"; decide)) rfl unsigned]
  exact guest_object_u64_reply ctx state memory wire decoded tagged readValue

open SorobanLean.Host in
private theorem reads_object_account (decoder objectIndex : Nat)
    (wasm : Module) (callback : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (ptr : BitVec 32) (wire decoded : BitVec 64)
    (checked : objectCheckedAt wasm decoder objectIndex = true)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (reply : callback accountObjectImport #[.i64 wire] state.inst.memory state.host =
      ⟨.ok (some (.i64 decoded)), state.inst.memory, state.host⟩) :
    VM.Advances (VM.step wasm callback limits)
      {state with frame := decoderFrame ptr wire 0 (accountDecoderCode objectIndex)}
      {state with frame := decoderFrame ptr wire 64 writeDecodedAccount [.i64 decoded]} := by
  have tests := (Bool.and_eq_true_iff.mp checked)
  obtain ⟨imported, found, typed⟩ := of_decide_eq_true (Bool.and_eq_true_iff.mp tests.1).2
  have importType : VM.functionType wasm objectIndex = .ok accountObjectType := by
    cases signature : VM.functionType wasm objectIndex <;> simp_all [Except.toOption]
  let step := VM.step wasm callback limits
  let objectBlock : VM.Label := ⟨.block, none, [], readAccountObject objectIndex⟩
  let emptyElse := {state with frame := decoderFrame ptr wire 64 [] [] [objectBlock, decoderResultLabel]}
  let atObjectRead := {state with frame := decoderFrame ptr wire 64 (readAccountObject objectIndex) [] [decoderResultLabel]}
  let importFrame := decoderFrame ptr wire 64 [.call objectIndex] [.i64 wire] [decoderResultLabel]
  let atImport := {state with frame := importFrame}
  let afterImport := {state with frame := decoderFrame ptr wire 64 [] [.i64 decoded] [decoderResultLabel]}
  have selection := reaches_account_tag_result objectIndex wasm callback limits state ptr wire 64
    (object_tag_matches_wasm wire tagged)
  have skipInline : step {state with frame := accountTagResultFrame objectIndex ptr wire 64} = .next emptyElse := rfl
  have atRead : step emptyElse = .next atObjectRead := rfl
  have called : step atImport = .next afterImport := by
    have effect := VM.call_import_step wasm callback limits atImport [] objectIndex
      accountObjectType accountObjectImport imported found importType
    simpa [step, atImport, afterImport, importFrame, decoderFrame, accountObjectType, SorobanLean.Wasm.Value.type, reply]
      using effect
  have exits : step afterImport =
      .next {state with frame := decoderFrame ptr wire 64 writeDecodedAccount [.i64 decoded]} := by
    have ended := VM.end_label_step wasm callback limits afterImport decoderResultLabel [] rfl
    simpa [step, afterImport, decoderFrame, decoderResultLabel, SorobanLean.Wasm.Value.type] using ended
  exact selection.trans (.next skipInline (.next atRead (.next rfl (.next called (.next exits .refl)))))

open SorobanLean.Host in
/-- The checked object-backed account decoder calls the linked object-to-U64
    import and returns the exact bits of the validated invocation-local U64. -/
theorem object_u64_decoder_returns_at (decoder objectIndex : Nat)
    (wasm : Module) (callback : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire decoded : BitVec 64) (flagBytes valueBytes : Memory.LinearMemory)
    (checked : objectCheckedAt wasm decoder objectIndex = true)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (reply : callback ⟨"i", "0", 0⟩ #[.i64 wire] state.inst.memory state.host =
      ⟨.ok (some (.i64 decoded)), state.inst.memory, state.host⟩)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 decoded = .ok valueBytes) :
    ∃ code, decoderBodyAt wasm decoder = some code ∧
      VM.Advances (VM.step wasm callback limits)
        {state with frame := decoderFrame ptr wire 0 code, callers := caller :: outer}
        { state with
          frame := caller
          callers := outer
          inst := {state.inst with memory := some {memory with bytes := valueBytes}} } := by
  have bodyChecked := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  cases found : decoderBodyAt wasm decoder with
  | none => simp [inlineCheckedAt, found] at bodyChecked
  | some code =>
    have accepted : accountDecoderCodeChecked objectIndex code = true := by
      simpa [inlineCheckedAt, found] using bodyChecked
    have exactCode := account_decoder_code_shape accepted
    refine ⟨code, rfl, ?_⟩
    rw [exactCode]
    have readObject := reads_object_account decoder objectIndex wasm callback limits
      {state with callers := caller :: outer} ptr wire decoded checked tagged reply
    exact readObject.trans (writes_decoded_account wasm callback limits state caller outer memory
      ptr wire decoded 64 flagBytes valueBytes visible flagStored valueStored)

open SorobanLean.Host in
theorem object_account_decoder_returns_at (decoder objectIndex : Nat)
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire decoded : BitVec 64) (flagBytes valueBytes : Memory.LinearMemory)
    (checked : objectCheckedAt wasm decoder objectIndex = true)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (readValue : GuestObjects.readU64 state.host.objects wire = .ok decoded)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 decoded = .ok valueBytes) :
    let callback := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ code, decoderBodyAt wasm decoder = some code ∧
      VM.Advances (VM.step wasm callback limits)
        {state with frame := decoderFrame ptr wire 0 code, callers := caller :: outer}
        { state with
          frame := caller
          callers := outer
          inst := {state.inst with memory := some {memory with bytes := valueBytes}} } := by
  intro callback
  have reply := linked_object_account_reply protocol wasm ctx runChild state.host state.inst.memory
    wire decoded (Bool.and_eq_true_iff.mp checked).2 tagged readValue
  exact object_u64_decoder_returns_at decoder objectIndex wasm callback limits state caller outer
    memory ptr wire decoded flagBytes valueBytes checked tagged reply visible flagStored valueStored

open SorobanLean.Host in
theorem object_account_decoder_returns
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire decoded : BitVec 64) (flagBytes valueBytes : Memory.LinearMemory)
    (checked : objectChecked wasm = true)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (readValue : GuestObjects.readU64 state.host.objects wire = .ok decoded)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 decoded = .ok valueBytes) :
    let callback := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ code, accountDecoderBody wasm = some code ∧
      VM.Advances (VM.step wasm callback limits)
        {state with frame := decoderFrame ptr wire 0 code, callers := caller :: outer}
        { state with
          frame := caller
          callers := outer
          inst := {state.inst with memory := some {memory with bytes := valueBytes}} } :=
  object_account_decoder_returns_at accountDecoderIndex accountObjectIndex
    protocol wasm ctx runChild limits state caller outer memory ptr wire decoded flagBytes valueBytes checked tagged readValue visible flagStored valueStored

private theorem store_account_word
    (bytes : Memory.LinearMemory) (ptr offset : BitVec 32) (word : BitVec 64)
    (withinMemory : Memory.effectiveAddress ptr offset + 8 ≤ bytes.size) :
    ∃ updated, Memory.store bytes ptr offset 8 word = .ok updated := by
  cases stored : Memory.store bytes ptr offset 8 word with
  | ok updated => exact ⟨updated, rfl⟩
  | error trap =>
    cases trap
    have outside := (Memory.store_trap_iff bytes ptr offset 8 word).mp stored
    exact False.elim (Nat.not_lt_of_ge withinMemory outside)

theorem store_result
    (bytes : Memory.LinearMemory) (ptr : BitVec 32) (account : BitVec 64)
    (bounds : ptr.toNat + 16 ≤ bytes.size) :
    ∃ flagBytes valueBytes,
      Memory.store bytes ptr 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes ptr 8 8 account = .ok valueBytes := by
  have flagFits : Memory.effectiveAddress ptr 0 + 8 ≤ bytes.size := by
    change ptr.toNat + 0 + 8 ≤ bytes.size
    omega
  obtain ⟨flagBytes, flagged⟩ := store_account_word bytes ptr 0 0 flagFits
  have valueFits : Memory.effectiveAddress ptr 8 + 8 ≤ flagBytes.size := by
    have sameSize : flagBytes.size = bytes.size := (Memory.store_spec flagged).1
    rw [sameSize]
    change ptr.toNat + 8 + 8 ≤ bytes.size
    omega
  obtain ⟨valueBytes, saved⟩ := store_account_word flagBytes ptr 8 account valueFits
  exact ⟨flagBytes, valueBytes, flagged, saved⟩

end LendingVerification.AccountIdDecoder

#audit_soroban_theorem LendingVerification.AccountIdDecoder.inline_account_decoder_returns
#audit_soroban_theorem LendingVerification.AccountIdDecoder.object_account_decoder_returns

#audit_soroban_theorem LendingVerification.AccountIdDecoder.inline_account_decoder_returns_at
#audit_soroban_theorem LendingVerification.AccountIdDecoder.object_account_decoder_returns_at
