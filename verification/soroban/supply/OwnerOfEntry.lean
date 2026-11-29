import Lean.Elab.Tactic
import SorobanLean.Wasm.Contract
import SorobanLean.Wasm.Execution
import SorobanLean.Host.GuestValueMemory
import SorobanLean.Host.Value
import OwnerStorage

namespace LendingSupply.OwnerOfEntry
open SorobanLean.Wasm
set_option maxHeartbeats 2000000

private def ownerTail : List Instr :=
  [.localGet 0, .const (.i64 32), .numeric (.bin .i64 .shrU), .numeric .wrapI64, .call 36]

private def ownerCheck : List Instr :=
  [.localGet 0, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 4),
    .numeric (.rel .i64 .ne)]

def ownerOfWrapper : List Instr :=
  ownerCheck ++ [.ite none [.unreachable] []] ++ ownerTail

private def ownerFrame (state : VM.State σ) (word : BitVec 64) (code : List Instr)
    (stack : List Value := []) : VM.State σ :=
  { state with frame := { state.frame with locals := #[.i64 word], code, stack } }

private def takeSteps (step : VM.State σ → VM.Step σ) : Nat → VM.State σ → Option (VM.State σ)
  | 0, state => some state
  | count + 1, state =>
    match step state with
    | .next next => takeSteps step count next
    | .done .. => none

private theorem takeSteps_advances {step : VM.State σ → VM.Step σ} {count : Nat}
    {before after : VM.State σ} (ran : takeSteps step count before = some after) :
    VM.Advances step before after := by
  induction count generalizing before with
  | zero =>
    have same := Option.some.inj ran
    cases same
    exact .refl
  | succ count ih =>
    cases transition : step before with
    | next intermediate =>
      exact .next transition (ih (by simpa [takeSteps, transition] using ran))
    | done outcome final => simp [takeSteps, transition] at ran

private theorem takeSteps_append {step : VM.State σ → VM.Step σ}
    {before intermediate after : VM.State σ} {left right : Nat}
    (first : takeSteps step left before = some intermediate)
    (second : takeSteps step right intermediate = some after) :
    takeSteps step (left + right) before = some after := by
  induction left generalizing before with
  | zero =>
    cases Option.some.inj first
    simpa using second
  | succ count ih =>
    rw [Nat.succ_add, takeSteps]
    cases transition : step before with
    | next next => exact ih (by simpa [takeSteps, transition] using first)
    | done outcome final => simp [takeSteps, transition] at first

private theorem takeSteps_then_terminates {step : VM.State σ → VM.Step σ}
    {before middle final : VM.State σ} {prefixCount suffixCount : Nat} {result : VM.Result}
    (ran : takeSteps step prefixCount before = some middle)
    (ended : VM.Terminates step middle suffixCount result final) :
    VM.Terminates step before (prefixCount + suffixCount) result final := by
  induction prefixCount generalizing before with
  | zero =>
    cases Option.some.inj ran
    simpa using ended
  | succ count ih =>
    cases transition : step before with
    | next next =>
      rw [Nat.succ_add]
      exact .next transition (ih (by simpa [takeSteps, transition] using ran))
    | done outcome final => simp [takeSteps, transition] at ran

private theorem take_tag_check (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (word : BitVec 64) :
    takeSteps (VM.step module host limits) 5 (ownerFrame state word ownerOfWrapper) =
      some (ownerFrame state word (.ite none [.unreachable] [] :: ownerTail)
        [.i32 (Integer.evalRel .ne (word &&& 255) 4)]) := by
  rfl

private theorem tag_mask (wire : BitVec 64) :
    wire &&& 255 = (SorobanLean.Host.Value.rawTag wire).setWidth 64 := by
  change wire &&& (BitVec.allOnes 8).setWidth 64 = (wire.extractLsb' 0 8).setWidth 64
  rw [BitVec.and_setWidth_allOnes 56 8]
  rw [← BitVec.setWidth_ushiftRight_eq_extractLsb, BitVec.ushiftRight_zero]
  ext i hi
  rw [BitVec.getElem_append]
  by_cases low : i < 8
  · simp [BitVec.getElem_setWidth, low]
  · simp [BitVec.getElem_setWidth, low]

private theorem shift_is_major (wire : BitVec 64) :
    Integer.wrapI64 (wire >>> 32) = SorobanLean.Host.Value.major wire := by
  unfold Integer.wrapI64 SorobanLean.Host.Value.major SorobanLean.Host.Value.body
  rw [BitVec.setWidth_ushiftRight_eq_extractLsb]
  ext i hi
  have inBody : 24 + i < 56 := by omega
  simp [BitVec.getElem_extractLsb', inBody, ← Nat.add_assoc]

private theorem u32_tag_word (tokenId : BitVec 32) :
    (SorobanLean.Host.Value.fromU32 tokenId &&& 255) = 4 := by
  rw [tag_mask, SorobanLean.Host.Value.fromU32, SorobanLean.Host.Value.rawTag_packFields]
  rfl

private theorem u32_unwrap_word (tokenId : BitVec 32) :
    Integer.wrapI64 (SorobanLean.Host.Value.fromU32 tokenId >>> 32) = tokenId := by
  rw [shift_is_major, SorobanLean.Host.Value.fromU32, SorobanLean.Host.Value.major_packFields]

/-- The wrapper accepts every canonical U32 argument and calls the ownership
    helper with the fully decoded token ID. This prefix has no host calls. -/
theorem owner_of_wrapper_accepts_u32 (module : Module) (host : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (tokenId : BitVec 32) :
    VM.Advances (VM.step module host limits)
      (ownerFrame state (SorobanLean.Host.Value.fromU32 tokenId) ownerOfWrapper)
      (ownerFrame state (SorobanLean.Host.Value.fromU32 tokenId) [.call 36] [.i32 tokenId]) := by
  let word := SorobanLean.Host.Value.fromU32 tokenId
  have first := take_tag_check module host limits state word
  rw [u32_tag_word] at first
  have branch :
      takeSteps (VM.step module host limits) 2
        (ownerFrame state word (.ite none [.unreachable] [] :: ownerTail) [.i32 0]) =
        some (ownerFrame state word ownerTail) := rfl
  have shifted :
      takeSteps (VM.step module host limits) 4 (ownerFrame state word ownerTail) =
        some (ownerFrame state word [.call 36] [.i32 (Integer.wrapI64 (word >>> 32))]) := rfl
  rw [u32_unwrap_word] at shifted
  exact takeSteps_advances (takeSteps_append first (takeSteps_append branch shifted))

/-- The wrapper traps on all invalid wire tags before the ownership helper or
    any host call. In particular the host state is preserved. -/
theorem owner_of_wrapper_rejects_wrong_tag (module : Module) (host : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (word : BitVec 64)
    (wrong : (word &&& 255) ≠ 4) :
    ∃ final, VM.Terminates (VM.step module host limits)
      (ownerFrame state word ownerOfWrapper) 7 (.error .unreachable) final ∧
        final.host = state.host := by
  have first := take_tag_check module host limits state word
  have comparison : Integer.evalRel .ne (word &&& 255) 4 = 1 := by
    have unequal : ((word &&& 255) != 4) = true := bne_iff_ne.mpr wrong
    change (BitVec.ofBool ((word &&& 255) != 4)).setWidth 32 = 1
    rw [unequal]
    rfl
  rw [comparison] at first
  let beforeBranch := ownerFrame state word (.ite none [.unreachable] [] :: ownerTail) [.i32 1]
  have branch : takeSteps (VM.step module host limits) 1 beforeBranch =
      some { (ownerFrame state word [.unreachable]) with frame := {
        (ownerFrame state word [.unreachable]).frame with
          labels := ⟨.block, none, [], ownerTail⟩ :: state.frame.labels } } := rfl
  let final := { (ownerFrame state word [.unreachable]) with frame := {
      (ownerFrame state word [.unreachable]).frame with
        labels := ⟨.block, none, [], ownerTail⟩ :: state.frame.labels } }
  have terminal : VM.step module host limits final = .done (.error .unreachable) final := rfl
  exact ⟨final, takeSteps_then_terminates (takeSteps_append first branch) (.done terminal), rfl⟩

private def checkOwnerWrapper : List Instr → Bool
  | [.localGet 0, .const (.i64 mask), .numeric (.bin .i64 .and), .const (.i64 tag),
       .numeric (.rel .i64 .ne), .ite none [.unreachable] [], .localGet 0,
       .const (.i64 shift), .numeric (.bin .i64 .shrU), .numeric .wrapI64, .call helper] =>
    decide (mask = 255 ∧ tag = 4 ∧ shift = 32 ∧ helper = 36)
  | _ => false

private theorem checkedOwnerWrapper {code : List Instr}
    (checked : checkOwnerWrapper code = true) : code = ownerOfWrapper := by
  unfold checkOwnerWrapper at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

private def ownerExport (wasm : Module) : Option Export :=
  wasm.exports.find? fun entry => entry.name == "owner_of" && entry.kind == .func

private def ownerCode (wasm : Module) : Option (List Instr) := do
  let entry ← ownerExport wasm
  if entry.index < wasm.imports.size then none
  else wasm.functions[entry.index - wasm.imports.size]?.map (·.body)

def ownerOfEntryChecked (wasm : Module) : Bool :=
  (ownerCode wasm).any checkOwnerWrapper

/-- For every artifact accepted by the binary loader and wrapper checker, the
    decoded ownership wrapper reaches the lookup body with the original
    token ID, preserving the host state. -/
theorem loaded_owner_of_entry_accepts_u32 {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol) (checked : ownerOfEntryChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (tokenId : BitVec 32) :
    ∃ code, ownerCode artifact.core = some code ∧
      VM.Advances (VM.step artifact.core host limits)
        (ownerFrame state (SorobanLean.Host.Value.fromU32 tokenId) code)
        (ownerFrame state (SorobanLean.Host.Value.fromU32 tokenId) [.call 36] [.i32 tokenId]) := by
  unfold ownerOfEntryChecked at checked
  cases found : ownerCode artifact.core with
  | none => simp [found] at checked
  | some code =>
    have body : code = ownerOfWrapper := checkedOwnerWrapper (by simpa [found] using checked)
    subst code
    exact ⟨ownerOfWrapper, rfl, owner_of_wrapper_accepts_u32 _ host limits state tokenId⟩

/-- For every artifact accepted by the loader and wrapper checker, a wrong
    wire tag traps in the decoded wrapper before making any host call. -/
theorem loaded_owner_of_entry_rejects_wrong_tag {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol) (checked : ownerOfEntryChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (word : BitVec 64)
    (wrong : (word &&& 255) ≠ 4) :
    ∃ code final, ownerCode artifact.core = some code ∧
      VM.Terminates (VM.step artifact.core host limits)
        (ownerFrame state word code) 7 (.error .unreachable) final ∧
      final.host = state.host := by
  unfold ownerOfEntryChecked at checked
  cases found : ownerCode artifact.core with
  | none => simp [found] at checked
  | some code =>
    have body : code = ownerOfWrapper := checkedOwnerWrapper (by simpa [found] using checked)
    subst code
    obtain ⟨final, trapped, untouched⟩ :=
      owner_of_wrapper_rejects_wrong_tag artifact.core host limits state word wrong
    exact ⟨ownerOfWrapper, final, rfl, trapped, untouched⟩

private def ownerResultCheck : List Instr :=
  [.localTee 2, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 77),
    .numeric (.rel .i64 .ne)]

private def ownerTtlArguments : List Instr :=
  [.localGet 0, .const (.i32 501120), .const (.i32 518400)]

private def ownerResultPrefix : List Instr :=
  ownerResultCheck ++ [.brIf 1] ++ ownerTtlArguments

private def ownerResultFrame (state : VM.State σ) (keyPtr stackPtr : BitVec 32)
    (saved : BitVec 64) (code : List Instr) (stack : List Value) : VM.State σ :=
  { state with frame := { state.frame with
    locals := #[.i32 keyPtr, .i32 stackPtr, .i64 saved], code, stack } }

private theorem owner_result_supplies_ttl_parameters (wasm : Module) (host : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ)
    (keyPtr stackPtr : BitVec 32) (saved word : BitVec 64) (continuation : List Instr)
    (addressTag : word &&& 255 = 77) :
    VM.Advances (VM.step wasm host limits)
      (ownerResultFrame state keyPtr stackPtr saved
        (ownerResultPrefix ++ .call 26 :: continuation) [.i64 word])
      (ownerResultFrame state keyPtr stackPtr word (.call 26 :: continuation)
        [.i32 518400, .i32 501120, .i32 keyPtr]) := by
  have checked :
      takeSteps (VM.step wasm host limits) 5
        (ownerResultFrame state keyPtr stackPtr saved
          (ownerResultPrefix ++ .call 26 :: continuation) [.i64 word]) =
        some (ownerResultFrame state keyPtr stackPtr word
          (.brIf 1 :: ownerTtlArguments ++ .call 26 :: continuation)
          [.i32 (Integer.evalRel .ne (word &&& 255) 77)]) := rfl
  rw [addressTag] at checked
  have arguments :
      takeSteps (VM.step wasm host limits) 4
        (ownerResultFrame state keyPtr stackPtr word
          (.brIf 1 :: ownerTtlArguments ++ .call 26 :: continuation) [.i32 0]) =
        some (ownerResultFrame state keyPtr stackPtr word (.call 26 :: continuation)
          [.i32 518400, .i32 501120, .i32 keyPtr]) := rfl
  exact takeSteps_advances (takeSteps_append checked arguments)

private def ownerAfterStorageGet (wasm : Module) : Option (List Instr) := do
  if 36 < wasm.imports.size then none
  else
    let fn ← wasm.functions[36 - wasm.imports.size]?
    let .block none lookupBody :: _ := fn.body.drop 11 | none
    let .ite none (.localGet 2 :: .const (.i64 durability) :: .call 0 :: rest) [] :: _ :=
      lookupBody.drop 8 | none
    let imported ← wasm.imports[0]?
    if durability = 1 ∧ imported.moduleName = "l" ∧ imported.fieldName = "1" then some rest
    else none

private def checkOwnerTtlCode : List Instr → Bool
  | .localTee 2 :: .const (.i64 mask) :: .numeric (.bin .i64 .and) ::
      .const (.i64 tag) :: .numeric (.rel .i64 .ne) :: .brIf 1 :: .localGet 0 ::
      .const (.i32 threshold) :: .const (.i32 bump) :: .call 26 :: _ =>
    decide (mask = 255 ∧ tag = 77 ∧ threshold = 501120 ∧ bump = 518400)
  | _ => false

private theorem checkedOwnerTtlPrefix {code : List Instr}
    (checked : checkOwnerTtlCode code = true) :
    ∃ rest, code = ownerResultPrefix ++ .call 26 :: rest := by
  unfold checkOwnerTtlCode at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    exact ⟨_, rfl⟩
  · contradiction

def ownerOfTtlChecked (wasm : Module) : Bool :=
  (ownerAfterStorageGet wasm).any checkOwnerTtlCode

/-- Starting after the helper's persistent storage read, an address-tagged
    result is saved unchanged. The decoded sequence then calls the TTL helper
    with the owner-key pointer and the 29-day threshold and 30-day extension. -/
theorem loaded_owner_of_supplies_ttl_parameters {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol) (checked : ownerOfTtlChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (keyPtr stackPtr : BitVec 32) (saved word : BitVec 64) (addressTag : word &&& 255 = 77) :
    ∃ code rest, ownerAfterStorageGet artifact.core = some code ∧
      VM.Advances (VM.step artifact.core host limits)
        (ownerResultFrame state keyPtr stackPtr saved code [.i64 word])
        (ownerResultFrame state keyPtr stackPtr word (.call 26 :: rest)
          [.i32 518400, .i32 501120, .i32 keyPtr]) := by
  unfold ownerOfTtlChecked at checked
  cases found : ownerAfterStorageGet artifact.core with
  | none => simp [found] at checked
  | some code =>
    obtain ⟨rest, rfl⟩ := checkedOwnerTtlPrefix (by simpa [found] using checked)
    exact ⟨_, rest, rfl, owner_result_supplies_ttl_parameters _ host limits state keyPtr stackPtr
      saved word rest addressTag⟩

private def helperCode (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else wasm.functions[index - wasm.imports.size]?.map (·.body)

private def ttlForwardCode : List Instr :=
  [.localGet 0, .const (.i64 1), .localGet 1, .localGet 2, .call 84]

private def checkTtlForward : List Instr → Bool
  | [.localGet 0, .const (.i64 durability), .localGet 1, .localGet 2, .call 84] =>
    durability == 1
  | _ => false

private theorem checkedTtlForward {code : List Instr} (checked : checkTtlForward code = true) :
    code = ttlForwardCode := by
  unfold checkTtlForward at checked
  split at checked
  · have same := beq_iff_eq.mp checked
    subst_vars
    rfl
  · contradiction

def ownerTtlForwardChecked (wasm : Module) : Bool :=
  (helperCode wasm 26).any checkTtlForward

private def ttlForwardFrame (state : VM.State σ) (keyPtr threshold extension : BitVec 32)
    (code : List Instr) (stack : List Value := []) : VM.State σ :=
  { state with frame := { state.frame with
    locals := #[.i32 keyPtr, .i32 threshold, .i32 extension], code, stack } }

/-- The first TTL helper passes the same key pointer and limits to the
    storage helper, adding the persistent durability word. -/
theorem loaded_owner_ttl_forwards_persistent
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (checked : ownerTtlForwardChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (keyPtr threshold extension : BitVec 32) :
    ∃ code, helperCode artifact.core 26 = some code ∧
      VM.Advances (VM.step artifact.core host limits)
        (ttlForwardFrame state keyPtr threshold extension code)
        (ttlForwardFrame state keyPtr threshold extension [.call 84]
          [.i32 extension, .i32 threshold, .i64 1, .i32 keyPtr]) := by
  unfold ownerTtlForwardChecked at checked
  cases found : helperCode artifact.core 26 with
  | none => simp [found] at checked
  | some code =>
    have shape : code = ttlForwardCode := checkedTtlForward (by simpa [found] using checked)
    subst code
    refine ⟨ttlForwardCode, rfl, ?_⟩
    have steps :
        takeSteps (VM.step artifact.core host limits) 4
          (ttlForwardFrame state keyPtr threshold extension ttlForwardCode) =
        some (ttlForwardFrame state keyPtr threshold extension [.call 84]
          [.i32 extension, .i32 threshold, .i64 1, .i32 keyPtr]) := rfl
    exact takeSteps_advances steps

private def encodeU32Local (localIndex : Nat) : List Instr :=
  [.localGet localIndex, .numeric (.extendI32 false),
    .const (.i64 32), .numeric (.bin .i64 .shl), .const (.i64 4), .numeric (.bin .i64 .or)]

private def ttlImportCode : List Instr :=
  [.localGet 1] ++ encodeU32Local 2 ++ encodeU32Local 3 ++ [.call 21, .drop]

private def codeAfterTtlKey (wasm : Module) : Option (List Instr) := do
  let .localGet 0 :: .call 31 :: rest ← helperCode wasm 84 | none
  let imported ← wasm.imports[21]?
  if imported.moduleName = "l" ∧ imported.fieldName = "7" then some rest else none

private def checkTtlImport : List Instr → Bool
  | [.localGet 1,
      .localGet 2, .numeric (.extendI32 false), .const (.i64 thresholdShift),
      .numeric (.bin .i64 .shl), .const (.i64 thresholdTag), .numeric (.bin .i64 .or),
      .localGet 3, .numeric (.extendI32 false), .const (.i64 extensionShift),
      .numeric (.bin .i64 .shl), .const (.i64 extensionTag), .numeric (.bin .i64 .or),
      .call 21, .drop] =>
    decide (thresholdShift = 32 ∧ thresholdTag = 4 ∧ extensionShift = 32 ∧ extensionTag = 4)
  | _ => false

private theorem checkedTtlImport {code : List Instr} (checked : checkTtlImport code = true) :
    code = ttlImportCode := by
  unfold checkTtlImport at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

def ownerTtlImportChecked (wasm : Module) : Bool :=
  (codeAfterTtlKey wasm).any checkTtlImport

private def ttlImportFrame (state : VM.State σ) (keyPtr : BitVec 32)
    (code : List Instr) (stack : List Value) : VM.State σ :=
  { state with frame := { state.frame with
    locals := #[.i32 keyPtr, .i64 1, .i32 501120, .i32 518400], code, stack } }

/-- After the key encoder returns, the checked WASM puts the key,
    Persistent tag, and two encoded limits on the stack for import l/7. -/
theorem loaded_owner_ttl_reaches_storage_import
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (checked : ownerTtlImportChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (keyPtr : BitVec 32) (keyWord : BitVec 64) :
    ∃ code, codeAfterTtlKey artifact.core = some code ∧
      VM.Advances (VM.step artifact.core host limits)
        (ttlImportFrame state keyPtr code [.i64 keyWord])
        (ttlImportFrame state keyPtr [.call 21, .drop]
          [.i64 (SorobanLean.Host.Value.fromU32 518400), .i64 (SorobanLean.Host.Value.fromU32 501120),
            .i64 1, .i64 keyWord]) := by
  unfold ownerTtlImportChecked at checked
  cases found : codeAfterTtlKey artifact.core with
  | none => simp [found] at checked
  | some code =>
    have shape : code = ttlImportCode := checkedTtlImport (by simpa [found] using checked)
    subst code
    refine ⟨ttlImportCode, rfl, ?_⟩
    have steps :
        takeSteps (VM.step artifact.core host limits) 13
          (ttlImportFrame state keyPtr ttlImportCode [.i64 keyWord]) =
        some (ttlImportFrame state keyPtr [.call 21, .drop]
          [.i64 (SorobanLean.Host.Value.fromU32 518400), .i64 (SorobanLean.Host.Value.fromU32 501120),
            .i64 1, .i64 keyWord]) := rfl
    exact takeSteps_advances steps

private theorem packed_u32 (bits : BitVec 32) :
    (bits.setWidth 64 <<< 32) ||| 4 = SorobanLean.Host.Value.fromU32 bits := by
  apply BitVec.eq_of_toNat_eq
  simp only [SorobanLean.Host.Value.fromU32, SorobanLean.Host.Value.packFields,
    SorobanLean.Host.Value.pack, SorobanLean.Host.Value.Tag.u32Val, BitVec.toNat_or,
    BitVec.toNat_shiftLeft, BitVec.toNat_setWidth, BitVec.toNat_append_eq_mul_add]
  have input : bits.toNat < 2^32 := bits.isLt
  have shifted : (bits.toNat <<< 32) < 2^64 := by
    rw [Nat.shiftLeft_eq]
    omega
  rw [Nat.mod_eq_of_lt (by omega : bits.toNat < 2^64), Nat.mod_eq_of_lt shifted]
  simp only [show (4 : BitVec 64).toNat = 4 from rfl, show (4 : BitVec 8).toNat = 4 from rfl,
    show (0 : BitVec 24).toNat = 0 from rfl, Nat.add_zero]
  rw [← Nat.shiftLeft_add_eq_or_of_lt (by decide : 4 < 2^32), Nat.shiftLeft_eq]
  omega

private def vectorImportCode : List Instr :=
  encodeU32Local 0 ++ encodeU32Local 1 ++ [.call 11]

private def checkVectorImport : List Instr → Bool
  | [.localGet 0, .numeric (.extendI32 false), .const (.i64 pointerShift),
      .numeric (.bin .i64 .shl), .const (.i64 pointerTag), .numeric (.bin .i64 .or),
      .localGet 1, .numeric (.extendI32 false), .const (.i64 countShift),
      .numeric (.bin .i64 .shl), .const (.i64 countTag), .numeric (.bin .i64 .or), .call 11] =>
    decide (pointerShift = 32 ∧ pointerTag = 4 ∧ countShift = 32 ∧ countTag = 4)
  | _ => false

private theorem checkedVectorImport {code : List Instr} (checked : checkVectorImport code = true) :
    code = vectorImportCode := by
  unfold checkVectorImport at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

def ownerVectorImportChecked (wasm : Module) : Bool :=
  (helperCode wasm 80).any checkVectorImport &&
    (wasm.imports[11]?).any (fun imported => imported.moduleName == "v" && imported.fieldName == "g")

private def vectorImportFrame (state : VM.State σ) (pointer count : BitVec 32)
    (code : List Instr) (stack : List Value := []) : VM.State σ :=
  { state with frame := { state.frame with locals := #[.i32 pointer, .i32 count], code, stack } }

/-- The vector helper encodes the guest memory pointer and length as U32 Vals
    for import v/g. Both arguments are symbolic Wasm32 values. -/
theorem loaded_owner_vector_reaches_memory_import
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (checked : ownerVectorImportChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (pointer count : BitVec 32) :
    helperCode artifact.core 80 = some vectorImportCode ∧
    VM.Advances (VM.step artifact.core host limits)
      (vectorImportFrame state pointer count vectorImportCode)
      (vectorImportFrame state pointer count [.call 11]
        [.i64 (SorobanLean.Host.Value.fromU32 count), .i64 (SorobanLean.Host.Value.fromU32 pointer)]) := by
  have code : (helperCode artifact.core 80).any checkVectorImport = true := by
    simpa only [ownerVectorImportChecked, Bool.and_eq_true_iff] using And.left
      (Bool.and_eq_true_iff.mp checked)
  have found : helperCode artifact.core 80 = some vectorImportCode := by
    cases h : helperCode artifact.core 80 with
    | none => simp [h] at code
    | some code' => exact congrArg some (checkedVectorImport (by simpa [h] using code))
  refine ⟨found, takeSteps_advances (count := 12) ?_⟩
  rw [← packed_u32 count, ← packed_u32 pointer]
  rfl

private def storePairCode : List Instr :=
  [.localGet 3, .localGet 2, .memory (.store .i64 8 3 8),
    .localGet 3, .localGet 1, .memory (.store .i64 8 3 0),
    .localGet 3, .const (.i32 2), .call 80]

private def afterPairAllocation (wasm : Module) : Option (List Instr) := do
  let .globalGet 0 :: .const (.i32 bytes) :: .numeric (.bin .i32 .sub) ::
      .localTee 3 :: .globalSet 0 :: rest ← helperCode wasm 81 | none
  if bytes = 16 then some rest else none

private def checkStorePair : List Instr → Bool
  | .localGet 3 :: .localGet 2 :: .memory (.store .i64 8 3 second) ::
    .localGet 3 :: .localGet 1 :: .memory (.store .i64 8 3 first) ::
    .localGet 3 :: .const (.i32 count) :: .call 80 :: _ =>
      decide (second = 8 ∧ first = 0 ∧ count = 2)
  | _ => false

private theorem checkedStorePair {code : List Instr} (checked : checkStorePair code = true) :
    ∃ rest, code = storePairCode ++ rest := by
  unfold checkStorePair at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl⟩ := of_decide_eq_true checked
    exact ⟨_, rfl⟩
  · contradiction

def ownerStorePairChecked (wasm : Module) : Bool :=
  (afterPairAllocation wasm).any checkStorePair

private def writerReturnCode : List Instr :=
  [.localSet 1, .localGet 0, .const (.i64 0), .memory (.store .i64 8 3 0),
    .localGet 0, .localGet 1, .memory (.store .i64 8 3 8), .localGet 3,
    .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0]

private def checkWriterReturn : List Instr → Bool
  | [.localSet 1, .localGet 0, .const (.i64 zero), .memory (.store .i64 8 3 low),
      .localGet 0, .localGet 1, .memory (.store .i64 8 3 high), .localGet 3,
      .const (.i32 pop), .numeric (.bin .i32 .add), .globalSet 0] =>
    decide (zero = 0 ∧ low = 0 ∧ high = 8 ∧ pop = 16)
  | _ => false

private theorem checkedWriterReturn {code : List Instr} (checked : checkWriterReturn code = true) :
    code = writerReturnCode := by
  unfold checkWriterReturn at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

def ownerWriterReturnChecked (wasm : Module) : Bool :=
  ((afterPairAllocation wasm).map (·.drop storePairCode.length)).any checkWriterReturn &&
    wasm.globals[0]?.any (fun decl => decl.mutable && decide (decl.init.type = .i32))

private theorem checked_owner_writer_return {wasm : Module} {rest : List Instr}
    (found : afterPairAllocation wasm = some (storePairCode ++ rest))
    (checked : ownerWriterReturnChecked wasm = true) :
    rest = writerReturnCode ∧ ∃ decl, wasm.globals[0]? = some decl ∧
      decl.mutable = true ∧ decl.init.type = .i32 := by
  obtain ⟨body, global⟩ := Bool.and_eq_true_iff.mp checked
  have tail : checkWriterReturn rest = true := by
    simpa [found] using body
  refine ⟨checkedWriterReturn tail, ?_⟩
  cases foundGlobal : wasm.globals[0]? with
  | none => simp [foundGlobal] at global
  | some decl =>
    have properties : decl.mutable = true ∧ decl.init.type = .i32 := by
      simpa [foundGlobal] using global
    exact ⟨decl, rfl, properties⟩

private def pairFrame (state : VM.State σ) (memory : MemoryState) (resultPtr pointer : BitVec 32)
    (first second : BitVec 64) (code : List Instr) (stack : List Value := []) : VM.State σ :=
  { state with inst := { state.inst with memory := some memory }, frame := { state.frame with
    locals := #[.i32 resultPtr, .i64 first, .i64 second, .i32 pointer], code, stack } }

private theorem step_store_i64 (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32) (word : BitVec 64)
    (code : List Instr) (next : Memory.LinearMemory)
    (stored : Memory.store memory.bytes pointer offset 8 word = .ok next) :
    let before := { state with
      inst := { state.inst with memory := some memory }
      frame := { state.frame with
        code := .memory (.store .i64 8 3 offset) :: code, stack := [.i64 word, .i32 pointer] } }
    let after := fun bytes => { state with
      inst := { state.inst with memory := some { memory with bytes } }
      frame := { state.frame with code, stack := [] } }
    VM.step module host limits before = .next (after next) := by
  intro before after
  let op := MemoryOp.store .i64 8 3 offset
  have evaluated : Operands.evalMemory op (some memory) [.i64 word, .i32 pointer] =
      .ok (some { memory with bytes := next }, []) := by
    change (do
      let bytes ← (Memory.store memory.bytes pointer offset 8 word).mapError Trap.memory
      pure (some { memory with bytes }, [])) = _
    rw [stored]
    rfl
  let instruction : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory op (some memory) [.i64 word, .i32 pointer]
    return .next { state with
      inst := { state.inst with memory }
      frame := { state.frame with code, stack } }
  change (match instruction with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold instruction
  rw [evaluated]
  rfl

private theorem read_words_of_written_bytes (memory : MemoryState) (pointer : BitVec 32)
    (first second : BitVec 64)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size)
    (lowerWritten : ∀ i, i < 8 →
      memory.bytes[pointer.toNat + i]? = some (BitVec.ofNat 8 (first.toNat / 256^i)))
    (upperWritten : ∀ i, i < 8 →
      memory.bytes[pointer.toNat + 8 + i]? = some (BitVec.ofNat 8 (second.toNat / 256^i))) :
    SorobanLean.Host.GuestValueMemory.readWords (some memory) pointer.toNat 2 =
      .ok [first, second] := by
  have read (start : Nat) (word : BitVec 64) (fits : start + 8 ≤ memory.bytes.size)
      (written : ∀ i, i < 8 →
        memory.bytes[start + i]? = some (BitVec.ofNat 8 (word.toNat / 256^i))) :
      Memory.readBytes memory.bytes start 8 = Memory.disassembleLE word.toNat 8 := by
    apply List.ext_getElem?
    intro i
    by_cases inside : i < 8
    · rw [Memory.readBytes_get fits inside, written i inside, Memory.disassembleLE_get _ inside]
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length fits]; omega),
        List.getElem?_eq_none (by rw [Memory.disassembleLE_length]; omega)]
  have range : SorobanLean.Host.GuestValueMemory.checkRange (some memory)
      pointer.toNat 2 = .ok memory := by
    simp [SorobanLean.Host.GuestValueMemory.checkRange, Nat.not_le_of_lt guestBounds,
      Nat.not_lt_of_ge bounds]
  unfold SorobanLean.Host.GuestValueMemory.readWords
  rw [range]
  change Except.ok [BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes memory.bytes pointer.toNat 8)),
    BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes memory.bytes (pointer.toNat + 8) 8))] = _
  rw [read pointer.toNat first (by omega) lowerWritten,
    read (pointer.toNat + 8) second (by omega) upperWritten,
    Memory.assemble_disassemble, Memory.assemble_disassemble]
  simp only [show (256 : Nat)^8 = 2^64 from rfl, Nat.mod_eq_of_lt first.isLt,
    Nat.mod_eq_of_lt second.isLt, BitVec.ofNat_toNat, BitVec.setWidth_eq]

private theorem read_stored_pair (memory : MemoryState) (pointer : BitVec 32)
    (first second : BitVec 64) (upper both : Memory.LinearMemory)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size)
    (storedSecond : Memory.store memory.bytes pointer 8 8 second = .ok upper)
    (storedFirst : Memory.store upper pointer 0 8 first = .ok both) :
    SorobanLean.Host.GuestValueMemory.readWords (some { memory with bytes := both }) pointer.toNat 2 =
      .ok [first, second] := by
  have ⟨upperSize, upperWritten, _⟩ := Memory.store_spec storedSecond
  have ⟨bothSize, lowerWritten, lowerFrame⟩ := Memory.store_spec storedFirst
  simp only [Memory.effectiveAddress, show (8 : BitVec 32).toNat = 8 from rfl,
    show (0 : BitVec 32).toNat = 0 from rfl, Nat.add_zero] at upperWritten lowerWritten lowerFrame
  have bothBounds : pointer.toNat + 16 ≤ both.size := by omega
  apply read_words_of_written_bytes _ pointer first second guestBounds bothBounds lowerWritten
  intro i inside
  rw [lowerFrame _ (Or.inr (by omega)), upperWritten i inside]

private theorem read_stored_pair_lower_first (memory : MemoryState) (pointer : BitVec 32)
    (first second : BitVec 64) (lower both : Memory.LinearMemory)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size)
    (storedFirst : Memory.store memory.bytes pointer 0 8 first = .ok lower)
    (storedSecond : Memory.store lower pointer 8 8 second = .ok both) :
    SorobanLean.Host.GuestValueMemory.readWords (some { memory with bytes := both }) pointer.toNat 2 =
      .ok [first, second] := by
  have ⟨lowerSize, lowerWritten, _⟩ := Memory.store_spec storedFirst
  have ⟨bothSize, upperWritten, upperFrame⟩ := Memory.store_spec storedSecond
  simp only [Memory.effectiveAddress, show (8 : BitVec 32).toNat = 8 from rfl,
    show (0 : BitVec 32).toNat = 0 from rfl, Nat.add_zero] at lowerWritten upperWritten upperFrame
  have bothBounds : pointer.toNat + 16 ≤ both.size := by omega
  refine read_words_of_written_bytes _ pointer first second guestBounds bothBounds ?_ upperWritten
  intro i inside
  rw [upperFrame _ (Or.inl (by omega)), lowerWritten i inside]

/-- After allocating its scratch space, the release vector writer stores the
    two arguments in host-readable order, then reaches the vector helper with
    the start pointer and count two. The range is valid for both Wasm and v/g. -/
private theorem loaded_owner_vector_writes_pair_exact
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (checked : ownerStorePairChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (resultPtr pointer : BitVec 32) (first second : BitVec 64)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size) :
    ∃ code rest written, afterPairAllocation artifact.core = some code ∧
      code = storePairCode ++ rest ∧
      written.bytes.size = memory.bytes.size ∧
      VM.Advances (VM.step artifact.core host limits)
        (pairFrame state memory resultPtr pointer first second code)
        (pairFrame state written resultPtr pointer first second (.call 80 :: rest)
          [.i32 2, .i32 pointer]) ∧
      SorobanLean.Host.GuestValueMemory.readWords (some written) pointer.toNat 2 = .ok [first, second] := by
  have codeShape : ∃ rest, afterPairAllocation artifact.core = some (storePairCode ++ rest) := by
    unfold ownerStorePairChecked at checked
    cases found : afterPairAllocation artifact.core with
    | none => simp [found] at checked
    | some code =>
      obtain ⟨rest, rfl⟩ := checkedStorePair (by simpa [found] using checked)
      exact ⟨rest, rfl⟩
  obtain ⟨rest, found⟩ := codeShape
  obtain ⟨upper, storedSecond⟩ : ∃ upper, Memory.store memory.bytes pointer 8 8 second = .ok upper := by
    have fits : pointer.toNat + 8 + 8 ≤ memory.bytes.size := by omega
    exact ⟨Memory.writeBytes memory.bytes (pointer.toNat + 8) (Memory.disassembleLE second.toNat 8),
      by simp [Memory.store, Memory.effectiveAddress, fits]⟩
  obtain ⟨both, storedFirst⟩ : ∃ both, Memory.store upper pointer 0 8 first = .ok both := by
    have sameSize := (Memory.store_spec storedSecond).1
    have fits : pointer.toNat + 8 ≤ upper.size := by omega
    exact ⟨Memory.writeBytes upper pointer.toNat (Memory.disassembleLE first.toNat 8),
      by simp [Memory.store, Memory.effectiveAddress, fits]⟩
  let step := VM.step artifact.core host limits
  let current := fun code stack => pairFrame state memory resultPtr pointer first second code stack
  let afterUpper := fun code stack =>
    pairFrame state { memory with bytes := upper } resultPtr pointer first second code stack
  let afterBoth := fun code stack =>
    pairFrame state { memory with bytes := both } resultPtr pointer first second code stack
  let tail := [.localGet 3, .const (.i32 2), .call 80] ++ rest
  let finishLower := .memory (.store .i64 8 3 0) :: tail
  let lower := .localGet 3 :: .localGet 1 :: finishLower
  have upperStep : step (current (.memory (.store .i64 8 3 8) :: lower) [.i64 second, .i32 pointer]) =
      .next (afterUpper lower []) :=
    step_store_i64 _ _ _ (current [] []) memory pointer 8 second lower upper storedSecond
  have lowerStep : step (afterUpper finishLower [.i64 first, .i32 pointer]) =
      .next (afterBoth tail []) :=
    step_store_i64 _ _ _ (current [] []) { memory with bytes := upper }
      pointer 0 first tail both storedFirst
  have writeUpper : takeSteps step 3 (current (storePairCode ++ rest) []) =
      some (afterUpper lower []) := by
    change (match step (current (.memory (.store .i64 8 3 8) :: lower) [.i64 second, .i32 pointer]) with
      | .next next => some next
      | .done .. => none) = _
    rw [upperStep]
  have writeLower : takeSteps step 3 (afterUpper lower []) = some (afterBoth tail []) := by
    change (match step (afterUpper finishLower [.i64 first, .i32 pointer]) with
      | .next next => some next
      | .done .. => none) = _
    rw [lowerStep]
  have passArgs : takeSteps step 2 (afterBoth tail []) =
      some (afterBoth (.call 80 :: rest) [.i32 2, .i32 pointer]) := rfl
  have sameSize := (Memory.store_spec storedFirst).1.trans (Memory.store_spec storedSecond).1
  exact ⟨_, rest, _, found, rfl, sameSize, takeSteps_advances (takeSteps_append (takeSteps_append writeUpper writeLower)
    passArgs), read_stored_pair memory pointer first second upper both guestBounds bounds storedSecond storedFirst⟩

theorem loaded_owner_vector_writes_pair
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (checked : ownerStorePairChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (resultPtr pointer : BitVec 32) (first second : BitVec 64)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size) :
    ∃ code rest written, afterPairAllocation artifact.core = some code ∧
      VM.Advances (VM.step artifact.core host limits)
        (pairFrame state memory resultPtr pointer first second code)
        (pairFrame state written resultPtr pointer first second (.call 80 :: rest)
          [.i32 2, .i32 pointer]) ∧
      SorobanLean.Host.GuestValueMemory.readWords (some written) pointer.toNat 2 = .ok [first, second] := by
  obtain ⟨code, rest, written, found, _, _, advance, words⟩ :=
    loaded_owner_vector_writes_pair_exact artifact checked host limits state memory
      resultPtr pointer first second guestBounds bounds
  exact ⟨code, rest, written, found, advance, words⟩

private def vectorHelperType : FuncType := ⟨#[.i32, .i32], some .i64⟩

def ownerVectorCallChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 80 ∧ (VM.functionType wasm 80).toOption = some vectorHelperType) &&
    (wasm.functions[80 - wasm.imports.size]?).any (fun fn => decide (fn.locals = #[]))

private theorem owner_vector_call_abi {wasm : Module} (checked : ownerVectorCallChecked wasm = true) :
    wasm.imports.size ≤ 80 ∧ VM.functionType wasm 80 = .ok vectorHelperType ∧
      ∃ fn, wasm.functions[80 - wasm.imports.size]? = some fn ∧ fn.locals = #[] := by
  rcases Bool.and_eq_true_iff.mp checked with ⟨ty, locals⟩
  obtain ⟨defined, signatureOption⟩ := of_decide_eq_true ty
  have signature : VM.functionType wasm 80 = .ok vectorHelperType := by
    cases found : VM.functionType wasm 80 with
    | error trap => simp [found, Except.toOption] at signatureOption
    | ok ty => simpa [found, Except.toOption] using signatureOption
  refine ⟨defined, signature, ?_⟩
  cases found : wasm.functions[80 - wasm.imports.size]? with
  | none => simp [found] at locals
  | some fn => exact ⟨fn, rfl, by simpa [found] using locals⟩

private theorem advances_trans {step : VM.State σ → VM.Step σ} {first middle last : VM.State σ}
    (advanced : VM.Advances step first middle) (suffix : VM.Advances step middle last) :
    VM.Advances step first last := by
  induction advanced with
  | refl => exact suffix
  | next one _ ih => exact .next one (ih suffix)

/-- A single VM trace connects the guest writes to the vector import boundary.
    The helper call and its argument types are checked on the decoded module. -/
private theorem loaded_owner_vector_passes_pair_exact
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (writerChecked : ownerStorePairChecked artifact.core = true)
    (callChecked : ownerVectorCallChecked artifact.core = true)
    (importChecked : ownerVectorImportChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (resultPtr pointer : BitVec 32) (first second : BitVec 64)
    (room : 2 ≤ limits.locals)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size) :
    ∃ code rest written atImport, afterPairAllocation artifact.core = some code ∧
      code = storePairCode ++ rest ∧
      written.bytes.size = memory.bytes.size ∧
      VM.Advances (VM.step artifact.core host limits)
        (pairFrame state memory resultPtr pointer first second code) atImport ∧
      atImport.frame.code = [.call 11] ∧
      atImport.frame.stack = [.i64 (SorobanLean.Host.Value.fromU32 2),
        .i64 (SorobanLean.Host.Value.fromU32 pointer)] ∧
      atImport.host = state.host ∧ atImport.inst.memory = some written ∧
      atImport.callers =
        (pairFrame state written resultPtr pointer first second rest).frame :: state.callers ∧
      atImport.frame.result = some .i64 ∧ atImport.frame.labels = [] ∧
      atImport.inst.globals = state.inst.globals ∧
      SorobanLean.Host.GuestValueMemory.readWords (some written) pointer.toNat 2 = .ok [first, second] := by
  obtain ⟨code, rest, written, found, bodyShape, size, writes, readWords⟩ :=
    loaded_owner_vector_writes_pair_exact artifact writerChecked host limits state memory resultPtr pointer
      first second guestBounds bounds
  obtain ⟨defined, signature, fn, foundFn, noLocals⟩ := owner_vector_call_abi callChecked
  let writer := pairFrame state written resultPtr pointer first second [] [.i32 2, .i32 pointer]
  let callee : VM.State σ := { writer with
    frame := { result := some .i64, locals := #[.i32 pointer, .i32 2], code := fn.body }
    callers := { writer.frame with code := rest, stack := [] } :: writer.callers }
  have calls : VM.step artifact.core host limits
      (pairFrame state written resultPtr pointer first second (.call 80 :: rest) [.i32 2, .i32 pointer]) =
      .next callee := by
    have step := VM.call_defined_step artifact.core host limits writer rest 80 vectorHelperType fn
      defined foundFn signature
    simpa [writer, pairFrame, callee, vectorHelperType, noLocals, Value.type, Nat.not_lt.mpr room] using step
  obtain ⟨helper, encoded⟩ := loaded_owner_vector_reaches_memory_import artifact importChecked host limits
    callee pointer 2
  have body : fn.body = vectorImportCode := by
    unfold helperCode at helper
    simpa [Nat.not_lt.mpr defined, foundFn] using helper
  have encodedStart : vectorImportFrame callee pointer 2 vectorImportCode = callee := by
    simp [vectorImportFrame, callee, ← body]
  rw [encodedStart] at encoded
  let atImport := vectorImportFrame callee pointer 2 [.call 11]
    [.i64 (SorobanLean.Host.Value.fromU32 2), .i64 (SorobanLean.Host.Value.fromU32 pointer)]
  exact ⟨code, rest, written, atImport, found, bodyShape, size,
    advances_trans writes (.next calls encoded), rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, readWords⟩

theorem loaded_owner_vector_passes_pair_to_import
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (writerChecked : ownerStorePairChecked artifact.core = true)
    (callChecked : ownerVectorCallChecked artifact.core = true)
    (importChecked : ownerVectorImportChecked artifact.core = true)
    (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (resultPtr pointer : BitVec 32) (first second : BitVec 64)
    (room : 2 ≤ limits.locals)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size) :
    ∃ code written atImport, afterPairAllocation artifact.core = some code ∧
      VM.Advances (VM.step artifact.core host limits)
        (pairFrame state memory resultPtr pointer first second code) atImport ∧
      atImport.frame.code = [.call 11] ∧
      atImport.frame.stack = [.i64 (SorobanLean.Host.Value.fromU32 2),
        .i64 (SorobanLean.Host.Value.fromU32 pointer)] ∧
      atImport.host = state.host ∧ atImport.inst.memory = some written ∧
      SorobanLean.Host.GuestValueMemory.readWords (some written) pointer.toNat 2 = .ok [first, second] := by
  obtain ⟨code, _, written, atImport, found, _, _, advance, importCode, stack, sameHost, sameMemory,
    _, _, _, _, words⟩ :=
    loaded_owner_vector_passes_pair_exact artifact writerChecked callChecked importChecked host
      limits state memory resultPtr pointer first second room guestBounds bounds
  exact ⟨code, written, atImport, found, advance, importCode, stack, sameHost, sameMemory, words⟩

private def vectorImportType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def exportsGuestMemory (wasm : Module) : Bool :=
  wasm.exports.any fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0

def ownerVectorHostChecked (wasm : Module) : Bool :=
  decide ((VM.functionType wasm 11).toOption = some vectorImportType) && exportsGuestMemory wasm

private theorem owner_vector_import_found {wasm : Module}
    (checked : ownerVectorImportChecked wasm = true) :
    ∃ typeIndex, wasm.imports[11]? = some ⟨"v", "g", typeIndex⟩ := by
  have imported := (Bool.and_eq_true_iff.mp checked).2
  cases found : wasm.imports[11]? with
  | none => simp [found] at imported
  | some item =>
    cases item with
    | mk moduleName fieldName typeIndex =>
      have names : moduleName = "v" ∧ fieldName = "g" := by simpa [found] using imported
      obtain ⟨rfl, rfl⟩ := names
      exact ⟨typeIndex, rfl⟩

/-- From the start of the checked writer, the release VM stores the owner key
    words, calls the vector helper and v/g, and receives a handle that decodes
    to `[Owner, tokenId]`. Only the host object table changes. -/
private theorem loaded_owner_vector_allocates_key_exact
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (writerChecked : ownerStorePairChecked artifact.core = true)
    (callChecked : ownerVectorCallChecked artifact.core = true)
    (importChecked : ownerVectorImportChecked artifact.core = true)
    (hostChecked : ownerVectorHostChecked artifact.core = true)
    (ctx : SorobanLean.Host.GuestLedger.Context) (limits : VM.LimitsConfig)
    (state : VM.State SorobanLean.Host.GuestLedger.State)
    (memory : MemoryState) (resultPtr pointer tokenId : BitVec 32)
    (localRoom : 2 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size) :
    let host := SorobanLean.Host.GuestBytes.withVisibleMemory artifact.core (SorobanLean.Host.GuestLedger.invoke ctx)
    ∃ code rest final wire objects written, afterPairAllocation artifact.core = some code ∧
      code = storePairCode ++ rest ∧ written.bytes.size = memory.bytes.size ∧
      VM.Advances (VM.step artifact.core host limits)
        (pairFrame state memory resultPtr pointer OwnerStorage.ownerSymbolWire
          (SorobanLean.Host.Value.fromU32 tokenId) code) final ∧
      final.frame.code = [] ∧ final.frame.stack = [.i64 wire] ∧
      final.host = { state.host with objects } ∧ final.inst.memory = some written ∧
      final.callers = (pairFrame state written resultPtr pointer OwnerStorage.ownerSymbolWire
        (SorobanLean.Host.Value.fromU32 tokenId) rest).frame :: state.callers ∧
      final.frame.result = some .i64 ∧ final.frame.labels = [] ∧
      final.inst.globals = state.inst.globals ∧
      SorobanLean.Host.GuestInt256.decode objects wire = .ok (OwnerStorage.ownerKey tokenId) := by
  intro host
  obtain ⟨code, rest, written, atImport, found, bodyShape, size, advance, importCode, stack,
    sameHost, sameMemory, saved, calleeType, calleeLabels, globals, words⟩ :=
    loaded_owner_vector_passes_pair_exact artifact writerChecked callChecked importChecked
      host limits state memory resultPtr pointer OwnerStorage.ownerSymbolWire
      (SorobanLean.Host.Value.fromU32 tokenId) localRoom guestBounds bounds
  obtain ⟨typeIndex, foundImport⟩ := owner_vector_import_found importChecked
  obtain ⟨signatureOption, exported⟩ := Bool.and_eq_true_iff.mp hostChecked
  have signature : VM.functionType artifact.core 11 = .ok vectorImportType := by
    have accepted := of_decide_eq_true signatureOption
    cases h : VM.functionType artifact.core 11 <;> simp_all [Except.toOption]
  have isImport : 11 < artifact.core.imports.size := by
    by_cases inside : 11 < artifact.core.imports.size
    · exact inside
    · rw [Array.getElem?_eq_none (Nat.le_of_not_gt inside)] at foundImport
      contradiction
  have visible : host = SorobanLean.Host.GuestLedger.invoke ctx := by
    change (if exportsGuestMemory artifact.core then _ else _) = _
    rw [exported]
    rfl
  obtain ⟨wire, objects, routed, decoded⟩ := OwnerStorage.owner_key_vector_in_ledger ctx state.host
    (some written) typeIndex pointer tokenId objectRoom words
  change SorobanLean.Host.GuestLedger.invoke ctx ⟨"v", "g", typeIndex⟩
    #[.i64 (SorobanLean.Host.Value.fromU32 pointer), .i64 (SorobanLean.Host.Value.fromU32 2#32)]
    (some written) state.host = _ at routed
  let final := { atImport with
    host := { state.host with objects }
    inst := { atImport.inst with memory := some written }
    frame := { atImport.frame with code := [], stack := [.i64 wire] } }
  have setsCode : { atImport with frame := { atImport.frame with code := [.call 11] } } = atImport := by
    rw [← importCode]
  have ran : VM.step artifact.core host limits atImport = .next final := by
    have step := VM.call_import_step artifact.core host limits atImport [] 11 vectorImportType
      ⟨"v", "g", typeIndex⟩ isImport foundImport signature
    dsimp only at step
    rw [setsCode] at step
    simpa [final, vectorImportType, stack, sameHost, sameMemory, visible, routed, Value.type] using step
  exact ⟨code, rest, final, wire, objects, written, found, bodyShape, size,
    advances_trans advance (.next ran .refl), rfl, rfl, rfl, rfl, saved, calleeType, calleeLabels, globals, decoded⟩

theorem loaded_owner_vector_allocates_key
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (writerChecked : ownerStorePairChecked artifact.core = true)
    (callChecked : ownerVectorCallChecked artifact.core = true)
    (importChecked : ownerVectorImportChecked artifact.core = true)
    (hostChecked : ownerVectorHostChecked artifact.core = true)
    (ctx : SorobanLean.Host.GuestLedger.Context) (limits : VM.LimitsConfig)
    (state : VM.State SorobanLean.Host.GuestLedger.State)
    (memory : MemoryState) (resultPtr pointer tokenId : BitVec 32)
    (localRoom : 2 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31)
    (guestBounds : pointer.toNat + 16 < 2^32) (bounds : pointer.toNat + 16 ≤ memory.bytes.size) :
    let host := SorobanLean.Host.GuestBytes.withVisibleMemory artifact.core (SorobanLean.Host.GuestLedger.invoke ctx)
    ∃ code final wire objects, afterPairAllocation artifact.core = some code ∧
      VM.Advances (VM.step artifact.core host limits)
        (pairFrame state memory resultPtr pointer OwnerStorage.ownerSymbolWire
          (SorobanLean.Host.Value.fromU32 tokenId) code) final ∧
      final.frame.code = [] ∧ final.frame.stack = [.i64 wire] ∧
      final.host = { state.host with objects } ∧
      SorobanLean.Host.GuestInt256.decode objects wire = .ok (OwnerStorage.ownerKey tokenId) := by
  intro host
  obtain ⟨code, _, final, wire, objects, _, found, _, _, advance, done, stack, hostState,
    _, _, _, _, _, key⟩ :=
    loaded_owner_vector_allocates_key_exact artifact writerChecked callChecked importChecked
      hostChecked ctx limits state memory resultPtr pointer tokenId localRoom objectRoom guestBounds bounds
  exact ⟨code, final, wire, objects, found, advance, done, stack, hostState, key⟩


private theorem owner_writer_return
    (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (resultPtr scratch : BitVec 32) (first second wire : BitVec 64)
    (caller : VM.Frame) (callers : List VM.Frame) (decl : Global)
    (foundGlobal : module.globals[0]? = some decl)
    (globalMutable : decl.mutable = true) (globalType : decl.init.type = .i32)
    (writerVoid : state.frame.result = none) (writerLabels : state.frame.labels = [])
    (hasCaller : state.callers = caller :: callers)
    (guestBounds : resultPtr.toNat + 16 < 2^32)
    (bounds : resultPtr.toNat + 16 ≤ memory.bytes.size) :
    ∃ final written,
      VM.Advances (VM.step module host limits)
        (pairFrame state memory resultPtr scratch first second writerReturnCode [.i64 wire]) final ∧
      final.frame = caller ∧ final.callers = callers ∧ final.host = state.host ∧
      final.inst.memory = some written ∧
      final.inst.globals = state.inst.globals.setIfInBounds 0 (.i32 (scratch + 16)) ∧
      SorobanLean.Host.GuestValueMemory.readWords (some written) resultPtr.toNat 2 = .ok [0, wire] := by
  obtain ⟨lower, storedLower⟩ : ∃ lower, Memory.store memory.bytes resultPtr 0 8 (0 : BitVec 64) = .ok lower := by
    have fits : resultPtr.toNat + 8 ≤ memory.bytes.size := by omega
    exact ⟨Memory.writeBytes memory.bytes resultPtr.toNat (Memory.disassembleLE 0 8),
      by simp [Memory.store, Memory.effectiveAddress, fits]⟩
  obtain ⟨both, storedUpper⟩ : ∃ both, Memory.store lower resultPtr 8 8 wire = .ok both := by
    have sameSize := (Memory.store_spec storedLower).1
    have fits : resultPtr.toNat + 8 + 8 ≤ lower.size := by omega
    exact ⟨Memory.writeBytes lower (resultPtr.toNat + 8) (Memory.disassembleLE wire.toNat 8),
      by simp [Memory.store, Memory.effectiveAddress, fits]⟩
  let step := VM.step module host limits
  let current := fun mem code stack => pairFrame state mem resultPtr scratch wire second code stack
  let afterLower := fun code stack => current { memory with bytes := lower } code stack
  let afterBoth := fun code stack => current { memory with bytes := both } code stack
  let restore : List Instr := [.localGet 3, .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0]
  let writeUpper := [.localGet 0, .localGet 1, .memory (.store .i64 8 3 8)] ++ restore
  have lowerStep : step (current memory (.memory (.store .i64 8 3 0) :: writeUpper) [.i64 0, .i32 resultPtr]) =
      .next (afterLower writeUpper []) :=
    step_store_i64 _ _ _ (current memory [] []) memory resultPtr 0 0 writeUpper lower storedLower
  have upperStep : step (afterLower (.memory (.store .i64 8 3 8) :: restore) [.i64 wire, .i32 resultPtr]) =
      .next (afterBoth restore []) := by
    have stored := step_store_i64 module host limits (afterLower [] []) { memory with bytes := lower }
      resultPtr 8 wire restore both storedUpper
    exact stored
  have ranLower : takeSteps step 4
      (pairFrame state memory resultPtr scratch first second writerReturnCode [.i64 wire]) =
        some (afterLower writeUpper []) := by
    change (match step (current memory (.memory (.store .i64 8 3 0) :: writeUpper) [.i64 0, .i32 resultPtr]) with
      | .next next => some next
      | .done .. => none) = _
    rw [lowerStep]
  have ranUpper : takeSteps step 3 (afterLower writeUpper []) = some (afterBoth restore []) := by
    change (match step (afterLower (.memory (.store .i64 8 3 8) :: restore) [.i64 wire, .i32 resultPtr]) with
      | .next next => some next
      | .done .. => none) = _
    rw [upperStep]
  let done : VM.State σ := { afterBoth [] [] with
    inst := { (afterBoth [] []).inst with globals := state.inst.globals.setIfInBounds 0 (.i32 (scratch + 16)) } }
  have updateGlobal :
      step (afterBoth [.globalSet 0] [.i32 (scratch + 16)]) = .next done := by
    have update := VM.global_set_step module host limits
      (afterBoth [] [.i32 (scratch + 16)]) [] 0
    have types : decl.init.type = (Value.i32 (scratch + 16)).type := globalType
    simpa [step, done, afterBoth, current, pairFrame, foundGlobal, globalMutable, types] using update
  have ranRestore : takeSteps step 4 (afterBoth restore []) = some done := by
    change (match step (afterBoth [.globalSet 0] [.i32 (scratch + 16)]) with
      | .next next => some next
      | .done .. => none) = _
    rw [updateGlobal]
  let final := { done with frame := caller, callers }
  have returned : step done = .next final := by
    have ended := VM.end_function_step module host limits done (by exact writerLabels)
    simpa [step, final, done, afterBoth, current, pairFrame, writerVoid, hasCaller] using ended
  exact ⟨final, { memory with bytes := both },
    advances_trans (takeSteps_advances (takeSteps_append ranLower (takeSteps_append ranUpper ranRestore)))
      (.next returned .refl),
    rfl, rfl, rfl, rfl, rfl,
    read_stored_pair_lower_first memory resultPtr 0 wire lower both guestBounds bounds storedLower storedUpper⟩


/-- From the instruction following scratch allocation, the checked vector writer
    builds and returns the owner key in its two-word output slot. The writer
    restores its scratch stack pointer, resumes the caller without a stack
    result, and changes only the host object table. -/
theorem loaded_owner_vector_returns_key
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (writerChecked : ownerStorePairChecked artifact.core = true)
    (callChecked : ownerVectorCallChecked artifact.core = true)
    (importChecked : ownerVectorImportChecked artifact.core = true)
    (hostChecked : ownerVectorHostChecked artifact.core = true)
    (returnChecked : ownerWriterReturnChecked artifact.core = true)
    (ctx : SorobanLean.Host.GuestLedger.Context) (limits : VM.LimitsConfig)
    (state : VM.State SorobanLean.Host.GuestLedger.State)
    (memory : MemoryState) (resultPtr scratch tokenId : BitVec 32)
    (caller : VM.Frame) (callers : List VM.Frame)
    (writerVoid : state.frame.result = none) (writerLabels : state.frame.labels = [])
    (hasCaller : state.callers = caller :: callers)
    (scratchGlobal : state.inst.globals[0]? = some (.i32 scratch))
    (localRoom : 2 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31)
    (guestScratch : scratch.toNat + 16 < 2^32) (scratchBounds : scratch.toNat + 16 ≤ memory.bytes.size)
    (guestResult : resultPtr.toNat + 16 < 2^32) (resultBounds : resultPtr.toNat + 16 ≤ memory.bytes.size) :
    let host := SorobanLean.Host.GuestBytes.withVisibleMemory artifact.core (SorobanLean.Host.GuestLedger.invoke ctx)
    ∃ code final wire objects written, afterPairAllocation artifact.core = some code ∧
      VM.Advances (VM.step artifact.core host limits)
        (pairFrame state memory resultPtr scratch OwnerStorage.ownerSymbolWire
          (SorobanLean.Host.Value.fromU32 tokenId) code) final ∧
      final.frame = caller ∧ final.callers = callers ∧ final.host = { state.host with objects } ∧
      final.inst.memory = some written ∧ final.inst.globals[0]? = some (.i32 (scratch + 16)) ∧
      SorobanLean.Host.GuestValueMemory.readWords (some written) resultPtr.toNat 2 = .ok [0, wire] ∧
      SorobanLean.Host.GuestInt256.decode objects wire = .ok (OwnerStorage.ownerKey tokenId) := by
  intro host
  let step := VM.step artifact.core host limits
  let second := SorobanLean.Host.Value.fromU32 tokenId
  obtain ⟨code, rest, helperEnd, wire, objects, written, found, bodyShape, sameSize, advance,
    helperCode, helperStack, helperHost, helperMemory, helperCallers, helperType, helperLabels,
    helperGlobals, key⟩ :=
    loaded_owner_vector_allocates_key_exact artifact writerChecked callChecked importChecked
      hostChecked ctx limits state memory resultPtr scratch tokenId localRoom objectRoom guestScratch scratchBounds
  obtain ⟨tail, decl, foundGlobal, globalMutable, globalType⟩ :=
    checked_owner_writer_return (bodyShape ▸ found) returnChecked
  subst rest
  let writerState := { helperEnd with frame := state.frame, callers := state.callers }
  let writerStart := pairFrame writerState written resultPtr scratch OwnerStorage.ownerSymbolWire
    second writerReturnCode [.i64 wire]
  have returned : step helperEnd = .next writerStart := by
    have ended := VM.end_function_step artifact.core host limits helperEnd helperLabels
    have emptyCode : { helperEnd with frame := { helperEnd.frame with code := [] } } = helperEnd := by
      rw [← helperCode]
    have savedMemory : { helperEnd.inst with memory := some written } = helperEnd.inst := by
      rw [← helperMemory]
    rw [emptyCode] at ended
    simpa [step, writerStart, writerState, pairFrame, helperType, helperStack, helperCallers,
      second, Value.type, savedMemory] using ended
  have writtenBounds : resultPtr.toNat + 16 ≤ written.bytes.size := by simpa [sameSize] using resultBounds
  obtain ⟨final, output, returnRun, finalFrame, finalCallers, finalHost, finalMemory, finalGlobals, words⟩ :=
    owner_writer_return artifact.core host limits writerState written resultPtr scratch
      OwnerStorage.ownerSymbolWire second wire caller callers decl foundGlobal globalMutable
      globalType writerVoid writerLabels hasCaller guestResult writtenBounds
  have globalExists : 0 < state.inst.globals.size := by
    by_cases valid : 0 < state.inst.globals.size
    · exact valid
    · rw [Array.getElem?_eq_none (Nat.le_of_not_gt valid)] at scratchGlobal
      contradiction
  have restored : final.inst.globals[0]? = some (.i32 (scratch + 16)) := by
    rw [finalGlobals]
    change (helperEnd.inst.globals.setIfInBounds 0 (.i32 (scratch + 16)))[0]? = _
    rw [helperGlobals, Array.getElem?_setIfInBounds_self_of_lt globalExists]
  exact ⟨code, final, wire, objects, output, found, advances_trans advance (.next returned returnRun),
    finalFrame, finalCallers, finalHost.trans helperHost, finalMemory, restored, words, key⟩

private def ownerStorageGetType : FuncType := ⟨#[.i64, .i64], some .i64⟩

/-- Import 0 must be the persistent get import used in the checked branch. -/
def ownerStorageGetChecked (wasm : Module) : Bool :=
  (wasm.imports[0]?).any (fun decl => decide (decl.moduleName = "l" ∧ decl.fieldName = "1")) &&
    decide ((VM.functionType wasm 0).toOption = some ownerStorageGetType)

private theorem owner_storage_get_abi {wasm : Module}
    (checked : ownerStorageGetChecked wasm = true) :
    VM.functionType wasm 0 = .ok ownerStorageGetType ∧
      ∃ ix, wasm.imports[0]? = some ⟨"l", "1", ix⟩ := by
  obtain ⟨names, typeChecked⟩ := Bool.and_eq_true_iff.mp checked
  have agrees := of_decide_eq_true typeChecked
  have signature : VM.functionType wasm 0 = .ok ownerStorageGetType := by
    cases result : VM.functionType wasm 0 <;> simp_all [Except.toOption]
  refine ⟨signature, ?_⟩
  cases found : wasm.imports[0]? with
  | none => simp [found] at names
  | some entry =>
    cases entry with
    | mk moduleName fieldName ix =>
      have named : moduleName = "l" ∧ fieldName = "1" := by simpa [found] using names
      obtain ⟨rfl, rfl⟩ := named
      exact ⟨ix, rfl⟩

private def ownerReadHostState (state : SorobanLean.Host.GuestLedger.State)
    (objects : SorobanLean.Host.GuestObjects.Table) : SorobanLean.Host.GuestLedger.State :=
  let store := SorobanLean.Host.GuestExecutableStorage.projectStorage state.contractTtl state.store
  { state with
    store := store
    contractTtl := SorobanLean.Host.GuestExecutableStorage.projectReferences store state.contractTtl
    objects := objects }

open SorobanLean.Host in
private theorem storage_owner_address_wire (table : GuestObjects.Table) (owner : RuntimeVal)
    (room : table.size < 2^31)
    (address : ∃ id, owner = .address id ∨ owner = .contractAddress id) :
    ∃ wire objects, GuestInt256.encode table owner = .ok (wire, objects) ∧
      GuestInt256.decode objects wire = .ok owner ∧
      (wire &&& 255) = 77 := by
  have decoded (object : GuestObjects.Object) (tag : object.tag = 77)
      (accepts : (match (generalizing := false) object with
        | .scalar (.address id) => Except.ok (.address id)
        | .contractAddress id => Except.ok (.contractAddress id)
        | _ => throw GuestObjects.invalidValue) = (Except.ok owner : Except Trap RuntimeVal)) :
      GuestInt256.decode (table.push object) (GuestObjects.reference table.size 77) = .ok owner := by
    have found := GuestObjects.alloc_lookup table object room
    rw [tag] at found
    unfold GuestInt256.decode
    rw [GuestObjects.rawTag_reference]
    change GuestObjects.readAddress (table.push object) (GuestObjects.reference table.size 77) = _
    unfold GuestObjects.readAddress
    rw [found]
    cases object <;> simp_all [Bind.bind, Except.bind, Pure.pure, Except.pure]
    rename_i scalar
    cases scalar <;> simp_all
  have mask : (GuestObjects.reference table.size 77 &&& 255) = 77 := by
    rw [tag_mask, GuestObjects.rawTag_reference]
    rfl
  rcases address with ⟨id, rfl | rfl⟩
  · exact ⟨_, _, by simp [GuestInt256.encode, GuestObjects.encode, GuestObjects.alloc, room,
        GuestObjects.Object.tag],
      decoded (.scalar (.address id)) rfl rfl, mask⟩
  · exact ⟨_, _, by simp [GuestInt256.encode, GuestObjects.alloc, room, GuestObjects.Object.tag],
      decoded (.contractAddress id) rfl rfl, mask⟩

open SorobanLean.Host in
private theorem read_owner_in_ledger
    (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (typeIndex : Nat) (keyWire : BitVec 64) (tokenId : BitVec 32) (owner : RuntimeVal)
    (source : Option GuestObjects.Word) (deadline : Option UInt32)
    (key : GuestInt256.decode state.objects keyWire = .ok (OwnerStorage.ownerKey tokenId))
    (room : state.objects.size < 2^31)
    (address : ∃ id, owner = .address id ∨ owner = .contractAddress id)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent (OwnerStorage.ownerKey tokenId))
      .readOnly = .ok ())
    (existsOwner : state.store (ctx.storage.slot .persistent (OwnerStorage.ownerKey tokenId)) =
      some ⟨⟨owner, source⟩, deadline⟩) :
    ∃ wire objects, (∀ memory, GuestLedger.invoke ctx ⟨"l", "1", typeIndex⟩ #[.i64 keyWire, .i64 1#64]
        memory state = ⟨.ok (some (.i64 wire)), memory, ownerReadHostState state objects⟩) ∧
      GuestInt256.decode objects wire = .ok owner ∧ (wire &&& 255) = 77 := by
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  let slot := ctx.storage.slot .persistent (OwnerStorage.ownerKey tokenId)
  have projected : store slot = state.store slot :=
    GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl
  have found : store (ctx.storage.slot .persistent (OwnerStorage.ownerKey tokenId)) =
      some ⟨⟨owner, source⟩, deadline⟩ := projected.trans existsOwner
  have read : Storage.getContractData ctx.storage store .persistent (OwnerStorage.ownerKey tokenId) =
      .ok ⟨owner, source⟩ := by
    simp [Storage.get_contract_data_spec, readable, Storage.valueAt, found]
  obtain ⟨wire, objects, encoded, decoded, tag⟩ := storage_owner_address_wire state.objects owner room address
  refine ⟨wire, objects, ?_, decoded, tag⟩
  intro memory
  let frame : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨store, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl
    GuestObjects.VectorEntry.value
  have reply :
      GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
        GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation ⟨"l", "1", typeIndex⟩
        #[.i64 keyWire, .i64 1#64] memory frame =
        ⟨.ok (some (.i64 wire)), memory, { frame with objects }⟩ := by
    have persistent : GuestStorage.decodeDurability 1#64 = .ok .persistent := rfl
    -- Reduce the storage dispatch to its read while keeping the symbolic key and value.
    run_tac
      let goal ← Lean.Elab.Tactic.getMainGoal
      goal.withContext do
        let target ← Lean.Meta.whnf (← goal.getType)
        let some (_, lhs, rhs) := target.eq? | throwError "Expected an equation"
        let outer ← Lean.Meta.withTransparency .all (Lean.Meta.whnf lhs)
        let some call := outer.getAppArgs.find? (fun arg =>
          arg.getAppFn.constName?.any (fun n => n.toString.endsWith ".GuestStorage.execute"))
          | throwError "Expected a storage operation"
        let reduced ← Lean.Meta.withTransparency .all (Lean.Meta.whnf call)
        let normalized := outer.replace fun e => if e == call then some reduced else none
        let equation ← Lean.Meta.mkEq normalized rhs
        let next ← goal.change equation
        Lean.Elab.Tactic.replaceMainGoal [next]
    simp [frame, key, persistent, read, GuestLedger.returnStoredValue, encoded, Bind.bind, Except.bind,
      Except.mapError, Pure.pure, Except.pure] <;> rfl
  have routed : GuestLedger.route ⟨"l", "1", typeIndex⟩ = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  simp only [validation, frame, store, reply, ownerReadHostState]

private def ownerStorageGetPrefix : List Instr :=
  [.localGet 2, .const (.i64 1#64), .call 0]

open SorobanLean.Host in
/-- On the checked existing-owner branch, the guest calls persistent storage
    with a key that decodes to `[Owner, tokenId]`. The address from that slot is
    saved for the return and the guest reaches the TTL helper with the original
    key pointer and the fixed threshold and extension. The after-read host
    state includes the ledger's normal reference-store projection. -/
theorem loaded_owner_read_reaches_ttl
    {bytes : ByteArray} {protocol : UInt32} (artifact : Contract.Loaded bytes protocol)
    (getChecked : ownerStorageGetChecked artifact.core = true)
    (ttlChecked : ownerOfTtlChecked artifact.core = true)
    (ctx : GuestLedger.Context) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (keyPtr stackPtr tokenId : BitVec 32) (keyWire : BitVec 64) (owner : RuntimeVal)
    (source : Option GuestObjects.Word) (deadline : Option UInt32)
    (key : GuestInt256.decode state.host.objects keyWire = .ok (OwnerStorage.ownerKey tokenId))
    (room : state.host.objects.size < 2^31)
    (address : ∃ id, owner = .address id ∨ owner = .contractAddress id)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent (OwnerStorage.ownerKey tokenId))
      .readOnly = .ok ())
    (existsOwner : state.host.store (ctx.storage.slot .persistent (OwnerStorage.ownerKey tokenId)) =
      some ⟨⟨owner, source⟩, deadline⟩) :
    let host := GuestBytes.withVisibleMemory artifact.core (GuestLedger.invoke ctx)
    ∃ code rest wire objects, ownerAfterStorageGet artifact.core = some code ∧
      GuestInt256.decode objects wire = .ok owner ∧
      VM.Advances (VM.step artifact.core host limits)
        (ownerResultFrame state keyPtr stackPtr keyWire (ownerStorageGetPrefix ++ code) [])
        (ownerResultFrame { state with host := ownerReadHostState state.host objects } keyPtr stackPtr wire
          (.call 26 :: rest) [.i32 518400, .i32 501120, .i32 keyPtr]) := by
  intro host
  let step := VM.step artifact.core host limits
  obtain ⟨code, found, shape⟩ : ∃ code, ownerAfterStorageGet artifact.core = some code ∧
      checkOwnerTtlCode code = true := by
    unfold ownerOfTtlChecked at ttlChecked
    cases result : ownerAfterStorageGet artifact.core with
    | none => simp [result] at ttlChecked
    | some code => exact ⟨code, rfl, by simpa [result] using ttlChecked⟩
  obtain ⟨signature, typeIndex, importFound⟩ := owner_storage_get_abi getChecked
  obtain ⟨rest, rfl⟩ := checkedOwnerTtlPrefix shape
  let code := ownerResultPrefix ++ .call 26 :: rest
  let importDecl : Import := ⟨"l", "1", typeIndex⟩
  obtain ⟨wire, objects, invoke, decoded, tag⟩ := read_owner_in_ledger ctx state.host
    typeIndex keyWire tokenId owner source deadline key room address readable existsOwner
  have visible : host importDecl #[.i64 keyWire, .i64 1#64] state.inst.memory state.host =
      ⟨.ok (some (.i64 wire)), state.inst.memory, ownerReadHostState state.host objects⟩ := by
    dsimp only [host, importDecl, GuestBytes.withVisibleMemory]
    split <;> (try dsimp only []) <;> rw [invoke]
  let readState := { state with host := ownerReadHostState state.host objects }
  let before := ownerResultFrame state keyPtr stackPtr keyWire [] [.i64 1#64, .i64 keyWire]
  have isImport : 0 < artifact.core.imports.size := by
    by_cases inside : 0 < artifact.core.imports.size
    · exact inside
    · rw [Array.getElem?_eq_none (Nat.le_of_not_gt inside)] at importFound
      contradiction
  have prepared :
      takeSteps step 2 (ownerResultFrame state keyPtr stackPtr keyWire (ownerStorageGetPrefix ++ code) []) =
        some (ownerResultFrame state keyPtr stackPtr keyWire (.call 0 :: code) [.i64 1#64, .i64 keyWire]) := rfl
  have called : step (ownerResultFrame state keyPtr stackPtr keyWire (.call 0 :: code)
      [.i64 1#64, .i64 keyWire]) =
        .next (ownerResultFrame readState keyPtr stackPtr keyWire code [.i64 wire]) := by
    have ran := VM.call_import_step artifact.core host limits before code 0 ownerStorageGetType
      importDecl isImport importFound signature
    simp [before, ownerResultFrame, ownerStorageGetType, Value.type] at ran
    rw [visible] at ran
    simpa [step, ownerResultFrame, readState, Value.type] using ran
  exact ⟨code, rest, wire, objects, found, decoded,
    advances_trans (takeSteps_advances prepared)
      (.next called (owner_result_supplies_ttl_parameters _ host limits readState keyPtr stackPtr keyWire wire rest tag))⟩

end LendingSupply.OwnerOfEntry

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Position NFT Wasm file")
  let bytes ← IO.FS.readBinFile (System.FilePath.mk path)
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "Position NFT Wasm failed to load")
  unless LendingSupply.OwnerOfEntry.ownerOfEntryChecked artifact.core do
    throw (IO.userError "Position NFT owner_of wrapper differs from the checked instruction sequence")
  unless LendingSupply.OwnerOfEntry.ownerOfTtlChecked artifact.core do
    throw (IO.userError "Position NFT owner_of TTL arguments differ from the checked sequence")
  unless LendingSupply.OwnerOfEntry.ownerTtlForwardChecked artifact.core &&
      LendingSupply.OwnerOfEntry.ownerTtlImportChecked artifact.core do
    throw (IO.userError "Position NFT owner_of TTL helper differs from the checked storage import")
  unless LendingSupply.OwnerOfEntry.ownerVectorImportChecked artifact.core do
    throw (IO.userError "Position NFT vector helper differs from the checked memory import")
  unless LendingSupply.OwnerOfEntry.ownerStorePairChecked artifact.core do
    throw (IO.userError "Position NFT vector writer differs from the checked memory layout")
  unless LendingSupply.OwnerOfEntry.ownerVectorCallChecked artifact.core do
    throw (IO.userError "Position NFT vector helper differs from the checked call signature")
  unless LendingSupply.OwnerOfEntry.ownerVectorHostChecked artifact.core do
    throw (IO.userError "Position NFT vector import requires the checked signature and memory export")
  unless LendingSupply.OwnerOfEntry.ownerWriterReturnChecked artifact.core do
    throw (IO.userError "Position NFT vector writer differs from the checked return sequence")
  unless LendingSupply.OwnerOfEntry.ownerStorageGetChecked artifact.core do
    throw (IO.userError "Position NFT owner storage get differs from the checked l/1 call")
  IO.println "Position NFT owner_of wrapper, owner storage read, persistent TTL import, and vector writer match the symbolic proofs."
