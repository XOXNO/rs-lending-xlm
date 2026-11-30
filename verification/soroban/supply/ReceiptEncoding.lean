import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import ReceiptSubtraction

namespace LendingSupply.ReceiptEncoding

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev frame := @ReceiptSubtraction.frame

private abbrev Word := BitVec 64
private def loMinimum : Word := -36028797018963968
private def span : Word := 72057594037927935

/-- The encoder uses an object when the signed value does not fit the inline payload. -/
def needsObject (hi lo : Word) : BitVec 32 :=
  Integer.evalRel .ne (lo.sshiftRight 63 ^^^ hi) 0 |||
    Integer.evalRel .gtU (lo - loMinimum) span

private theorem guard_is_small (hi lo : Word) (small : needsObject hi lo = 0#32) :
    ScalarCodec.extendSmall .signed 128 (lo.setWidth 56) = hi ++ lo := by
  obtain ⟨sameSign, within⟩ := BitVec.or_eq_zero_iff.mp small
  have xorZero : lo.sshiftRight 63 ^^^ hi = 0 := by
    by_cases equal : lo.sshiftRight 63 ^^^ hi = 0
    · exact equal
    · have test : (lo.sshiftRight 63 ^^^ hi != 0#64) = true := bne_iff_ne.mpr equal
      simp [Integer.evalRel, test] at sameSign
  have sign := (BitVec.xor_eq_zero_iff.mp xorZero).symm
  have withinRange : ¬ span.toNat < (lo - loMinimum).toNat := by
    intro outside
    have cmp := BitVec.ult_iff_toNat_lt.mpr outside
    simp [Integer.evalRel, cmp] at within
  have lowLt : lo.toNat < 18446744073709551616 := lo.isLt
  have wrap : (lo.toNat + 36028797018963968) % 18446744073709551616 ≤
      72057594037927935 := by
    have limits := Nat.le_of_not_gt withinRange
    rw [BitVec.toNat_sub'] at limits
    exact limits
  have smallLo : -(2^55 : Int) ≤ lo.toInt ∧ lo.toInt < 2^55 := by
    rw [BitVec.toInt_eq_toNat_cond]
    split <;> omega
  have inSignedRange : (hi ++ lo).toInt = lo.toInt := by
    rw [BitVec.toInt_append, sign, BitVec.toInt_sshiftRight, Int.shiftRight_eq_div_pow,
      BitVec.toInt_eq_toNat_cond]
    split <;> omega
  have sameLow : (hi ++ lo).setWidth 56 = lo.setWidth 56 := by
    rw [BitVec.setWidth_append]
    rfl
  rw [← sameLow]
  exact (ScalarCodec.signed_fits_small _ (by decide)).mpr (by rwa [inSignedRange])

private theorem packed_small (lo : Word) :
    lo <<< 8 ||| 11 = SorobanLean.Host.Value.pack (lo.setWidth 56) 11 := by
  rw [SorobanLean.Host.Value.pack_shift_or]
  apply congrArg (fun x : BitVec 64 => x ||| 11)
  apply BitVec.eq_of_toNat_eq
  simp only [BitVec.toNat_shiftLeft, BitVec.toNat_setWidth, Nat.shiftLeft_eq]
  omega


private def conditionCode : List Instr :=
  [.localGet 1, .const (.i64 63), .numeric (.bin .i64 .shrS), .localGet 2,
    .numeric (.bin .i64 .xor), .const (.i64 0), .numeric (.rel .i64 .ne),
    .localGet 1, .const (.i64 loMinimum), .numeric (.bin .i64 .sub),
    .const (.i64 span), .numeric (.rel .i64 .gtU), .numeric (.bin .i32 .or)]

/-- The compiled helper and import indices in one resolved Wasm module. -/
structure EncoderSite where
  encoderIndex : Nat
  importIndex : Nat
  importTypeIndex : Nat

def controllerReceiptEncoderSite : EncoderSite := ⟨136, 53, 1⟩

def poolSignedI128EncoderSite : EncoderSite := ⟨87, 37, 1⟩

private def objectCode (site : EncoderSite) : List Instr :=
  [.localGet 2, .localGet 1, .call site.importIndex]

private def inlineCode : List Instr :=
  [.localGet 1, .const (.i64 8), .numeric (.bin .i64 .shl), .const (.i64 11), .numeric (.bin .i64 .or)]

private def writeCode : List Instr :=
  [.localSet 1, .localGet 0, .const (.i64 0), .memory (.store .i64 8 3 0),
    .localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]

private def encoderCode (site : EncoderSite) : List Instr :=
  conditionCode ++ .ite (some .i64) (objectCode site) inlineCode :: writeCode

private def objectImport (site : EncoderSite) : Import := ⟨"i", "6", site.importTypeIndex⟩
private def objectType : FuncType := ⟨#[.i64, .i64], some .i64⟩
private def encoderType : FuncType := ⟨#[.i32, .i64, .i64], none⟩

private def exactOps (expected actual : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix expected actual && decide (expected.length = actual.length)

private theorem exact_ops {expected actual : List Instr} (checked : exactOps expected actual = true) :
    actual = expected := by
  obtain ⟨matched, length⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix matched
  have size := of_decide_eq_true length
  simp only [List.length_append] at size
  have empty : rest = [] := List.length_eq_zero_iff.mp (by omega)
  simp [empty]

private def checkBranch (site : EncoderSite) : List Instr → Bool
  | .ite (some .i64) object inline :: tail =>
    exactOps (objectCode site) object && exactOps inlineCode inline && exactOps writeCode tail
  | _ => false

private theorem checked_branch {site : EncoderSite} {code : List Instr}
    (checked : checkBranch site code = true) :
    code = .ite (some .i64) (objectCode site) inlineCode :: writeCode := by
  unfold checkBranch at checked
  split at checked
  · have all := Bool.and_eq_true_iff.mp checked
    rw [exact_ops (Bool.and_eq_true_iff.mp all.1).1,
      exact_ops (Bool.and_eq_true_iff.mp all.1).2, exact_ops all.2]
  · contradiction

private def checkBody (site : EncoderSite) (body : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix conditionCode body && checkBranch site (body.drop conditionCode.length)

private theorem checked_body {site : EncoderSite} {body : List Instr}
    (checked : checkBody site body = true) : body = encoderCode site := by
  obtain ⟨start, branch⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨tail, rfl⟩ := ReceiptSubtraction.checked_has_prefix start
  have eq : (conditionCode ++ tail).drop conditionCode.length = tail := rfl
  rw [eq] at branch
  rw [checked_branch branch]
  rfl

def signedI128EncoderChecked (site : EncoderSite) (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ site.encoderIndex ∧
    (VM.functionType wasm site.encoderIndex).toOption = some encoderType ∧
    site.importIndex < wasm.imports.size ∧ wasm.imports[site.importIndex]? = some (objectImport site) ∧
    (VM.functionType wasm site.importIndex).toOption = some objectType) &&
    wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0) &&
    (wasm.functions[site.encoderIndex - wasm.imports.size]?).any
      (fun fn => fn.locals.isEmpty && checkBody site fn.body)

def controllerReceiptEncoderChecked := signedI128EncoderChecked controllerReceiptEncoderSite

def poolSignedI128EncoderChecked := signedI128EncoderChecked poolSignedI128EncoderSite

private theorem checked_encoder {site : EncoderSite} {wasm : Module}
    (checked : signedI128EncoderChecked site wasm = true) :
    ∃ fn, wasm.imports.size ≤ site.encoderIndex ∧
      (VM.functionType wasm site.encoderIndex) = .ok encoderType ∧
      wasm.functions[site.encoderIndex - wasm.imports.size]? = some fn ∧
      fn.locals = #[] ∧ fn.body = encoderCode site := by
  have tests := (Bool.and_eq_true_iff.mp checked).2
  have abi := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  obtain ⟨defined, signature, _⟩ := of_decide_eq_true abi
  have foundType : VM.functionType wasm site.encoderIndex = .ok encoderType := by
    cases h : VM.functionType wasm site.encoderIndex <;> simp_all [Except.toOption]
  cases h : wasm.functions[site.encoderIndex - wasm.imports.size]? with
  | none => simp [h] at tests
  | some fn =>
    have good : fn.locals.isEmpty = true ∧ checkBody site fn.body = true := by
      simpa [h, Bool.and_eq_true] using tests
    exact ⟨fn, defined, foundType, rfl, Array.isEmpty_iff.mp good.1, checked_body good.2⟩

private theorem object_reply (site : EncoderSite) (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context)
    (runChild : LinkedLedger.Nested) (state : GuestLedger.State) (memory : Option MemoryState)
    (hi lo : Word) (room : state.objects.size < 2^31)
    (visible : wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true) :
    LinkedLedger.contractFrameHost protocol wasm ctx runChild (objectImport site) #[.i64 hi, .i64 lo] memory state =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 69))), memory,
        {state with objects := state.objects.push (.int128 .signed (hi ++ lo))}⟩ := by
  have noAuth : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects (objectImport site) #[.i64 hi, .i64 lo]) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger protocol wasm ctx runChild (objectImport site)
    #[.i64 hi, .i64 lo] memory state visible rfl rfl (Or.inl (by change "i" ≠ "l"; decide)) rfl noAuth]
  have route : GuestLedger.route (objectImport site) = some .integer := rfl
  have allocation : GuestObjects.alloc state.objects (.int128 .signed (hi ++ lo)) =
      .ok (GuestObjects.reference state.objects.size 69, state.objects.push (.int128 .signed (hi ++ lo))) := by
    simp [GuestObjects.alloc, GuestObjects.Object.tag, room]
    rfl
  have actual : GuestInt256.invoke (objectImport site) #[.i64 hi, .i64 lo] memory state.objects =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 69))), memory,
        state.objects.push (.int128 .signed (hi ++ lo))⟩ := by
    rw [GuestInt256.int128_from_pieces_wire state.objects memory (objectImport site) .signed hi lo rfl]
    change (match GuestObjects.alloc state.objects (.int128 .signed (hi ++ lo)) with
      | .error trap => (⟨.error trap, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
      | .ok (wire, table) => ⟨.ok (some (.i64 wire)), memory, table⟩) = _
    rw [allocation]
  simp only [GuestLedger.invoke, route, actual]

private theorem guard_prefix (site : EncoderSite) (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (out : BitVec 32) (hi lo : Word) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state #[.i32 out, .i64 lo, .i64 hi] (encoderCode site))
      (frame state #[.i32 out, .i64 lo, .i64 hi]
        (.ite (some .i64) (objectCode site) inlineCode :: writeCode) [.i32 (needsObject hi lo)]) := by
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
    (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))))))))))

private theorem join_result (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (locals : Array SorobanLean.Wasm.Value) (wire : Word) :
    let label : VM.Label := ⟨.block, some .i64, [], writeCode⟩
    let branchDone := frame { state with frame := {state.frame with labels := label :: state.frame.labels} }
      locals [] [.i64 wire]
    VM.step wasm guestHost limits branchDone = .next (frame state locals writeCode [.i64 wire]) := by
  dsimp only
  let label : VM.Label := ⟨.block, some .i64, [], writeCode⟩
  let branchDone := frame { state with frame := {state.frame with labels := label :: state.frame.labels} }
    locals [] [.i64 wire]
  simpa [branchDone, label, ReceiptSubtraction.frame, SorobanLean.Wasm.Value.type] using
    VM.end_label_step wasm guestHost limits branchDone label state.frame.labels rfl

def signedWire (table : GuestObjects.Table) (hi lo : Word) : Word :=
  if needsObject hi lo = 0#32 then (lo <<< 8) ||| 11
  else GuestObjects.reference table.size 69

/-- The checked Wasm encoder computes an exact signed i128 Val. Only
the object case adds to the object table. Neither branch changes memory or
committed ledger state. This trace ends just before the ABI result stores. -/
theorem loaded_signed_i128_value_shape {bytes : ByteArray} (site : EncoderSite)
    (artifact : Contract.Loaded bytes protocol) (checked : signedI128EncoderChecked site artifact.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (out : BitVec 32) (hi lo : Word)
    (room : needsObject hi lo ≠ 0#32 → state.host.objects.size < 2^31) :
    let wasm := artifact.core
    let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ fn wire objects, wasm.functions[site.encoderIndex - wasm.imports.size]? = some fn ∧ fn.body = encoderCode site ∧
      (objects = if needsObject hi lo = 0#32 then state.host.objects
        else state.host.objects.push (.int128 .signed (hi ++ lo))) ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) ∧
      VM.Advances (VM.step wasm guestHost limits)
        (frame state #[.i32 out, .i64 lo, .i64 hi] (encoderCode site))
        (frame {state with «host» := {state.host with objects}}
          #[.i32 out, .i64 lo, .i64 hi] writeCode [.i64 wire]) ∧
      wire = signedWire state.host.objects hi lo := by
  dsimp only
  let wasm := artifact.core
  let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
  let step := VM.step wasm guestHost limits
  let locals : Array SorobanLean.Wasm.Value := #[.i32 out, .i64 lo, .i64 hi]
  let label : VM.Label := ⟨.block, some .i64, [], writeCode⟩
  let branchState := {state with frame := {state.frame with labels := label :: state.frame.labels}}
  let preBranch := frame state locals (.ite (some .i64) (objectCode site) inlineCode :: writeCode)
    [.i32 (needsObject hi lo)]
  have prefixTrace := guard_prefix site wasm guestHost limits state out hi lo
  have takesBranch := VM.if_step wasm guestHost limits preBranch (some .i64) (objectCode site) inlineCode writeCode
  obtain ⟨fn, _, _, found, _, shape⟩ := checked_encoder checked
  by_cases small : needsObject hi lo = 0#32
  · let wire := lo <<< 8 ||| 11
    have decoded : GuestInt256.decode state.host.objects wire = .ok (.int128 .signed (hi ++ lo)) := by
      rw [show wire = Value.pack (lo.setWidth 56) 11 from packed_small lo]
      unfold GuestInt256.decode
      simp only [Value.rawTag_pack, Value.body_pack]
      change Except.ok (RuntimeVal.int128 .signed (ScalarCodec.extendSmall .signed 128 (lo.setWidth 56))) = _
      rw [guard_is_small hi lo small]
    have enters : step preBranch = .next (frame branchState locals inlineCode) := by
      simpa [step, preBranch, ReceiptSubtraction.frame, small, branchState, label] using takesBranch
    have computed : VM.Advances step (frame branchState locals inlineCode)
        (frame branchState locals [] [.i64 wire]) :=
      .next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))
    have unchanged : ({state.host with objects := state.host.objects} : GuestLedger.State) = state.host := by
      cases state.host <;> rfl
    refine ⟨fn, wire, state.host.objects, found, shape, by simp [small], decoded, ?_,
      by simp [wire, signedWire, small]⟩
    rw [unchanged]
    exact prefixTrace.trans (.next enters (computed.trans (.next (join_result wasm guestHost limits state locals wire) .refl)))
  · let wire := GuestObjects.reference state.host.objects.size 69
    let objects := state.host.objects.push (.int128 .signed (hi ++ lo))
    have read := GuestInt256.read_int128_object_allocated state.host.objects .signed (hi ++ lo) (room small)
    have decoded : GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) := by
      unfold GuestInt256.decode
      simp only [wire, GuestObjects.rawTag_reference]
      change (GuestInt256.readInt128Object objects .signed wire).map (RuntimeVal.int128 .signed) = _
      have exactRead : GuestInt256.readInt128Object objects .signed wire = .ok (hi ++ lo) := read
      rw [exactRead]
      rfl
    have abi := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
    obtain ⟨_, _, imported, importAt, signature⟩ := of_decide_eq_true abi
    have importType : VM.functionType wasm site.importIndex = .ok objectType := by
      change VM.functionType artifact.core site.importIndex = .ok objectType
      cases h : VM.functionType artifact.core site.importIndex <;> simp_all [Except.toOption]
    have visible := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
    have enters : step preBranch = .next (frame branchState locals (objectCode site)) := by
      simpa [step, preBranch, ReceiptSubtraction.frame, small, branchState, label] using takesBranch
    let atImport := frame branchState locals [.call site.importIndex] [.i64 lo, .i64 hi]
    let next := {state with «host» := {state.host with objects}}
    let done := frame {next with frame := branchState.frame} locals [] [.i64 wire]
    have called : step atImport = .next done := by
      have trace := VM.call_import_step wasm guestHost limits atImport [] site.importIndex objectType (objectImport site)
        imported importAt importType
      have reply := object_reply site protocol wasm ctx runChild state.host state.inst.memory hi lo (room small) visible
      simpa [step, atImport, guestHost, ReceiptSubtraction.frame, branchState, objectType, SorobanLean.Wasm.Value.type,
        reply, wire, objects, next, done] using trace
    refine ⟨fn, wire, objects, found, shape, by simp [small, objects], decoded, ?_,
      by simp [wire, signedWire, small]⟩
    exact prefixTrace.trans (.next enters (.next rfl (.next rfl (.next called
      (.next (join_result wasm guestHost limits next locals wire) .refl)))))

theorem loaded_signed_i128_value {bytes : ByteArray} (site : EncoderSite)
    (artifact : Contract.Loaded bytes protocol) (checked : signedI128EncoderChecked site artifact.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (out : BitVec 32) (hi lo : Word)
    (room : needsObject hi lo ≠ 0#32 → state.host.objects.size < 2^31) :
    let wasm := artifact.core
    let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ fn wire objects, wasm.functions[site.encoderIndex - wasm.imports.size]? = some fn ∧ fn.body = encoderCode site ∧
      (objects = if needsObject hi lo = 0#32 then state.host.objects
        else state.host.objects.push (.int128 .signed (hi ++ lo))) ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) ∧
      VM.Advances (VM.step wasm guestHost limits)
        (frame state #[.i32 out, .i64 lo, .i64 hi] (encoderCode site))
        (frame {state with «host» := {state.host with objects}}
          #[.i32 out, .i64 lo, .i64 hi] writeCode [.i64 wire]) := by
  obtain ⟨fn, wire, objects, found, shape, allocated, decoded, executes, _⟩ :=
    loaded_signed_i128_value_shape site artifact checked ctx runChild limits state out hi lo room
  exact ⟨fn, wire, objects, found, shape, allocated, decoded, executes⟩

private theorem receipt_store_step (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ)
    (locals : Array SorobanLean.Wasm.Value) (rest : List Instr)
    (memory : MemoryState) (written : Memory.LinearMemory) (out offset : BitVec 32)
    (value : Word) (visible : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes out offset 8 value = .ok written) :
    VM.step wasm guestHost limits
      (frame state locals (.memory (.store .i64 8 3 offset) :: rest) [.i64 value, .i32 out]) =
      .next (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
        locals rest) := by
  let op := MemoryOp.store .i64 8 3 offset
  have evaluated : Operands.evalMemory op state.inst.memory [.i64 value, .i32 out] =
      .ok (some {memory with bytes := written}, []) := by
    rw [visible]
    change (do
      let contents ← (Memory.store memory.bytes out offset 8 value).mapError Trap.memory
      pure (some {memory with bytes := contents}, [])) = _
    rw [stored]
    rfl
  let before := frame state locals (.memory op :: rest) [.i64 value, .i32 out]
  let execution : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory op state.inst.memory [.i64 value, .i32 out]
    return .next (frame {state with inst := {state.inst with memory}} locals rest stack)
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [evaluated]
  rfl

private theorem receipt_store_in_bounds (memory : Memory.LinearMemory) (out offset : BitVec 32)
    (word : Word) (bounds : Memory.effectiveAddress out offset + 8 ≤ memory.size) :
    ∃ written, Memory.store memory out offset 8 word = .ok written := by
  unfold Memory.store
  rw [ite_eq_left bounds]
  exact ⟨_, rfl⟩

private theorem writes_result (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (out : BitVec 32) (hi lo wire : Word)
    (visible : state.inst.memory = some memory) (bounds : out.toNat + 16 ≤ memory.bytes.size) :
    ∃ written,
      Memory.loadU 64 8 written out 0 = .ok 0 ∧
      Memory.loadU 64 8 written out 8 = .ok wire ∧
      VM.Advances (VM.step wasm guestHost limits)
        (frame state #[.i32 out, .i64 lo, .i64 hi] writeCode [.i64 wire])
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          #[.i32 out, .i64 wire, .i64 hi] []) ∧
      ∃ middle, Memory.store memory.bytes out 0 8 (0#64) = .ok middle ∧
        Memory.store middle out 8 8 wire = .ok written := by
  let step := VM.step wasm guestHost limits
  let locals : Array SorobanLean.Wasm.Value := #[.i32 out, .i64 wire, .i64 hi]
  obtain ⟨middle, header⟩ := receipt_store_in_bounds memory.bytes out 0 0 (by
    change out.toNat + 8 ≤ memory.bytes.size
    omega)
  have sameSize := (Memory.store_spec header).1
  obtain ⟨written, result⟩ := receipt_store_in_bounds middle out 8 wire (by
    change out.toNat + 8 + 8 ≤ middle.size
    rw [sameSize]
    omega)
  have loads := ReceiptSubtraction.reads_written_receipt memory.bytes middle
    written out (wire ++ (0#64)) bounds
  simp only [BitVec.extractLsb'_append_eq_right, BitVec.extractLsb'_append_eq_left] at loads
  obtain ⟨headerRead, resultRead⟩ := loads header result
  let afterHeader : MemoryState := {memory with bytes := middle}
  let mid := {state with inst := {state.inst with memory := some afterHeader}}
  let writeResult : List Instr := [.localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]
  have headerStep := receipt_store_step wasm guestHost limits state locals writeResult
    memory middle out 0 0 visible header
  have resultStep := receipt_store_step wasm guestHost limits mid locals []
    afterHeader written out 8 wire rfl result
  refine ⟨written, headerRead, resultRead, ?_, middle, header, result⟩
  exact .next rfl (.next rfl (.next rfl (.next headerStep
    (.next rfl (.next rfl (.next resultStep .refl))))))

/-- Execute the checked helper call for two signed i128 limbs, write the zero
discriminator and the exact Val to the output slot, then resume the caller.
The result records the object table update and both eight-byte stores. -/
theorem loaded_signed_i128_call_shape {bytes : ByteArray} (site : EncoderSite)
    (artifact : Contract.Loaded bytes protocol) (checked : signedI128EncoderChecked site artifact.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (out : BitVec 32) (hi lo : Word) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (code : state.frame.code = .call site.encoderIndex :: rest)
    (stack : state.frame.stack = .i64 hi :: .i64 lo :: .i32 out :: tail)
    (visible : state.inst.memory = some memory) (bounds : out.toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 3 ≤ limits.locals)
    (room : needsObject hi lo ≠ 0#32 → state.host.objects.size < 2^31) :
    let wasm := artifact.core
    let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ wire objects written,
      GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) ∧
      Memory.loadU 64 8 written out 0 = .ok 0 ∧
      Memory.loadU 64 8 written out 8 = .ok wire ∧
      VM.Advances (VM.step wasm guestHost limits) state
        (frame { state with
          «host» := {state.host with objects}
          inst := {state.inst with memory := some {memory with bytes := written}} }
          state.frame.locals rest tail) ∧
      (objects = if needsObject hi lo = 0#32 then state.host.objects
        else state.host.objects.push (.int128 .signed (hi ++ lo))) ∧
      wire = signedWire state.host.objects hi lo ∧
      ∃ middle, Memory.store memory.bytes out 0 8 (0#64) = .ok middle ∧
        Memory.store middle out 8 8 wire = .ok written := by
  dsimp only
  let wasm := artifact.core
  let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
  let step := VM.step wasm guestHost limits
  let before := frame state state.frame.locals (.call site.encoderIndex :: rest) (.i64 hi :: .i64 lo :: .i32 out :: tail)
  let caller := {before.frame with code := rest, stack := tail}
  let entered : VM.State GuestLedger.State := { before with
    frame := { result := none, locals := #[.i32 out, .i64 lo, .i64 hi], code := encoderCode site }
    callers := caller :: before.callers }
  obtain ⟨fn, defined, type, atIndex, noLocals, shape⟩ := checked_encoder checked
  have enter : step before = .next entered := by
    have call := VM.call_defined_step wasm guestHost limits before rest site.encoderIndex encoderType fn defined atIndex type
    have room : ¬ 3 > limits.locals := Nat.not_lt.mpr localsRoom
    simpa [step, before, entered, caller, encoderType, ReceiptSubtraction.frame, noLocals, shape,
      SorobanLean.Wasm.Value.type, room] using call
  obtain ⟨_, wire, objects, _, _, allocated, decoded, encoded, wireExact⟩ :=
    loaded_signed_i128_value_shape site artifact checked ctx runChild limits entered out hi lo room
  let encodedState := { entered with «host» := {state.host with objects} }
  obtain ⟨written, header, result, wrote, stores⟩ :=
    writes_result wasm guestHost limits encodedState memory out hi lo wire visible bounds
  let done := frame
    {encodedState with inst := {encodedState.inst with memory := some {memory with bytes := written}}}
    #[.i32 out, .i64 wire, .i64 hi] []
  let resumed :=
    frame { state with
      «host» := {state.host with objects}
      inst := {state.inst with memory := some {memory with bytes := written}} }
      state.frame.locals rest tail
  have leave : step done = .next resumed := by
    have finished := VM.end_function_step wasm guestHost limits done rfl
    simpa [step, done, resumed, encodedState, entered, caller, before, ReceiptSubtraction.frame] using finished
  have actual : before = state := by
    simp only [before, ReceiptSubtraction.frame, ← code, ← stack]
  exact ⟨wire, objects, written, decoded, header, result,
    actual ▸ .next enter (encoded.trans (wrote.trans (.next leave .refl))), allocated, wireExact, stores⟩

theorem loaded_signed_i128_call {bytes : ByteArray} (site : EncoderSite)
    (artifact : Contract.Loaded bytes protocol) (checked : signedI128EncoderChecked site artifact.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (out : BitVec 32) (hi lo : Word) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (code : state.frame.code = .call site.encoderIndex :: rest)
    (stack : state.frame.stack = .i64 hi :: .i64 lo :: .i32 out :: tail)
    (visible : state.inst.memory = some memory) (bounds : out.toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 3 ≤ limits.locals)
    (room : needsObject hi lo ≠ 0#32 → state.host.objects.size < 2^31) :
    let wasm := artifact.core
    let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ wire objects written,
      GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) ∧
      Memory.loadU 64 8 written out 0 = .ok 0 ∧
      Memory.loadU 64 8 written out 8 = .ok wire ∧
      VM.Advances (VM.step wasm guestHost limits) state
        (frame { state with
          «host» := {state.host with objects}
          inst := {state.inst with memory := some {memory with bytes := written}} }
          state.frame.locals rest tail) ∧
      (objects = if needsObject hi lo = 0#32 then state.host.objects
        else state.host.objects.push (.int128 .signed (hi ++ lo))) ∧
      ∃ middle, Memory.store memory.bytes out 0 8 (0#64) = .ok middle ∧
        Memory.store middle out 8 8 wire = .ok written := by
  obtain ⟨wire, objects, written, decoded, header, result, trace, allocated, _, stores⟩ :=
    loaded_signed_i128_call_shape site artifact checked ctx runChild limits state memory out hi lo tail rest
      code stack visible bounds localsRoom room
  exact ⟨wire, objects, written, decoded, header, result, trace, allocated, stores⟩

theorem loaded_receipt_value {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerReceiptEncoderChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (out : BitVec 32) (hi lo : Word)
    (room : needsObject hi lo ≠ 0#32 → state.host.objects.size < 2^31) :
    let wasm := controller.core
    let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ fn wire objects, wasm.functions[136 - wasm.imports.size]? = some fn ∧ fn.body = encoderCode controllerReceiptEncoderSite ∧
      (objects = if needsObject hi lo = 0#32 then state.host.objects
        else state.host.objects.push (.int128 .signed (hi ++ lo))) ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) ∧
      VM.Advances (VM.step wasm guestHost limits)
        (frame state #[.i32 out, .i64 lo, .i64 hi] (encoderCode controllerReceiptEncoderSite))
        (frame {state with «host» := {state.host with objects}}
          #[.i32 out, .i64 lo, .i64 hi] writeCode [.i64 wire]) :=
  loaded_signed_i128_value controllerReceiptEncoderSite controller checked ctx runChild limits
    state out hi lo room

theorem loaded_receipt_call {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerReceiptEncoderChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (out : BitVec 32) (hi lo : Word) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (code : state.frame.code = .call 136 :: rest)
    (stack : state.frame.stack = .i64 hi :: .i64 lo :: .i32 out :: tail)
    (visible : state.inst.memory = some memory) (bounds : out.toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 3 ≤ limits.locals)
    (room : needsObject hi lo ≠ 0#32 → state.host.objects.size < 2^31) :
    let wasm := controller.core
    let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ wire objects written,
      GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) ∧
      Memory.loadU 64 8 written out 0 = .ok 0 ∧
      Memory.loadU 64 8 written out 8 = .ok wire ∧
      VM.Advances (VM.step wasm guestHost limits) state
        (frame { state with
          «host» := {state.host with objects}
          inst := {state.inst with memory := some {memory with bytes := written}} }
          state.frame.locals rest tail) := by
  obtain ⟨wire, objects, written, decoded, header, result, trace, _, _⟩ :=
    loaded_signed_i128_call controllerReceiptEncoderSite controller checked ctx runChild limits
      state memory out hi lo tail rest code stack visible bounds localsRoom room
  exact ⟨wire, objects, written, decoded, header, result, trace⟩

end LendingSupply.ReceiptEncoding

#audit_soroban_theorem LendingSupply.ReceiptEncoding.loaded_signed_i128_value
#audit_soroban_theorem LendingSupply.ReceiptEncoding.loaded_signed_i128_call
#audit_soroban_theorem LendingSupply.ReceiptEncoding.loaded_signed_i128_value_shape
#audit_soroban_theorem LendingSupply.ReceiptEncoding.loaded_signed_i128_call_shape
#audit_soroban_theorem LendingSupply.ReceiptEncoding.loaded_receipt_value
#audit_soroban_theorem LendingSupply.ReceiptEncoding.loaded_receipt_call
