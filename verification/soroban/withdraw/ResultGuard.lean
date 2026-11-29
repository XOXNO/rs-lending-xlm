import PoolRequest
import ContractError

namespace LendingWithdraw

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word

private def vectorLength : Import := ⟨"v", "3", 0⟩

private def vectorLengthType : FuncType := ⟨#[.i64], some .i64⟩

private def functionBody (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else (wasm.functions[index - wasm.imports.size]?).map (·.body)

private def resultGuardSuffix (wasm : Module) : Option (List Instr) := do
  let body ← functionBody wasm 279
  let .call 262 :: .localTee 2 :: guard := body.drop 10 | none
  return guard

private def lengthOperands : List Instr :=
  [.call 5, .localGet 5, .call 5, .numeric (.bin .i64 .xor),
    .const (.i64 4294967296), .numeric (.rel .i64 .ltU)]

private def errorWire : Word := GuestError.word ⟨0, 34⟩

private def rejectedLengths : List Instr :=
  LendingSupply.ContractError.rejectCode LendingSupply.ContractError.controllerSite 19000 34

private def branchChecked : List Instr → Bool
  | .ite none _ [] :: tail =>
    LendingSupply.ContractError.rejectCodeChecked LendingSupply.ContractError.controllerSite 19000 34 tail
  | _ => false

private def importsVectorLength (wasm : Module) : Bool :=
  decide (5 < wasm.imports.size ∧ wasm.imports[5]? = some vectorLength ∧
    (VM.functionType wasm 5).toOption = some vectorLengthType ∧
    wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)

def controllerWithdrawResultChecked (wasm : Module) : Bool :=
  controllerWithdrawCallChecked wasm && importsVectorLength wasm &&
    (resultGuardSuffix wasm).any (fun code =>
      LendingSupply.ReceiptSubtraction.checksPrefix lengthOperands code &&
        branchChecked (code.drop lengthOperands.length))

private theorem checked_branch {code : List Instr} (checked : branchChecked code = true) :
    ∃ accepted, code = .ite none accepted [] :: rejectedLengths := by
  unfold branchChecked at checked
  split at checked
  · exact ⟨_, by rw [LendingSupply.ContractError.checked_reject_code checked]; rfl⟩
  · contradiction

private theorem checked_length_guard {wasm : Module}
    (checked : controllerWithdrawResultChecked wasm = true) :
    ∃ accepted, resultGuardSuffix wasm = some
      (lengthOperands ++ .ite none accepted [] :: rejectedLengths) := by
  have guard := (Bool.and_eq_true_iff.mp checked).2
  cases found : resultGuardSuffix wasm with
  | none => simp [found] at guard
  | some code =>
    simp only [found, Option.any_some, Bool.and_eq_true] at guard
    obtain ⟨rest, shape⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix guard.1
    have afterPrefix : code.drop lengthOperands.length = rest := by
      rw [shape]
      rfl
    rw [afterPrefix] at guard
    obtain ⟨accepted, acceptedShape⟩ := checked_branch guard.2
    exact ⟨accepted, congrArg some (shape.trans (congrArg (lengthOperands ++ ·) acceptedShape))⟩

private def lengthWord (entries : List GuestObjects.VectorEntry) : Word :=
  Value.fromU32 (BitVec.ofNat 32 entries.length)

private theorem vector_length_reply
    (ctx : GuestLedger.Context) (state : GuestLedger.State) (memory : Option MemoryState)
    (wire : Word) (entries : List GuestObjects.VectorEntry)
    (decoded : GuestObjects.vectorEntries state.objects wire = .ok entries)
    (fits : entries.length < 2^32) :
    GuestLedger.invoke ctx vectorLength #[.i64 wire] memory state =
      ⟨.ok (some (.i64 (lengthWord entries))), memory, state⟩ := by
  have same : GuestVector.invoke vectorLength #[.i64 wire] memory state.objects =
      ⟨.ok (some (.i64 (lengthWord entries))), memory, state.objects⟩ := by
    unfold GuestVector.invoke
    change (match (do
        let values ← GuestObjects.vectorEntries state.objects wire
        let count ← (VectorModel.len values).mapError GuestVector.errorTrap
        pure (Value.fromU32 (BitVec.ofNat 32 count), state.objects, memory)) with
      | .error trap => (⟨.error trap, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
      | .ok (answer, next, memory) => ⟨.ok (some (.i64 answer)), memory, next⟩) = _
    rw [decoded]
    simp [VectorModel.len, lengthWord, fits, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have route : GuestLedger.route vectorLength = some .vector := rfl
  simp only [GuestLedger.invoke, route, same]

private def frame (state : VM.State GuestLedger.State) (code : List Instr)
    (stack : List SorobanLean.Wasm.Value) : VM.State GuestLedger.State :=
  { state with frame := { state.frame with code, stack } }

private theorem length_import_step (wasm : Module) (ctx : GuestLedger.Context)
    (child : LinkedLedger.Nested) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (rest : List Instr) (wire : Word) (tail : List SorobanLean.Wasm.Value)
    (entries : List GuestObjects.VectorEntry)
    (checked : importsVectorLength wasm = true)
    (decoded : GuestObjects.vectorEntries state.host.objects wire = .ok entries)
    (fits : entries.length < 2^32) :
    VM.step wasm (LinkedLedger.contractFrameHost 28 wasm ctx child) limits
      (frame state (.call 5 :: rest) (.i64 wire :: tail)) =
      .next (frame state rest (.i64 (lengthWord entries) :: tail)) := by
  obtain ⟨isImport, imported, checkedType, memoryExported⟩ := of_decide_eq_true checked
  have signature : VM.functionType wasm 5 = .ok vectorLengthType := by
    cases found : VM.functionType wasm 5 <;> simp_all [Except.toOption]
  let guestHost := LinkedLedger.contractFrameHost 28 wasm ctx child
  have request : state.host.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.host.objects vectorLength #[.i64 wire]) = none := by
    cases state.host.signedAuthorization <;> rfl
  have actual : guestHost vectorLength #[.i64 wire] state.inst.memory state.host =
      ⟨.ok (some (.i64 (lengthWord entries))), state.inst.memory, state.host⟩ :=
    (LinkedLedger.contractFrameHost_ledger 28 wasm ctx child vectorLength #[.i64 wire]
      state.inst.memory state.host memoryExported rfl rfl (.inl (by decide)) rfl request).trans
      (vector_length_reply ctx state.host state.inst.memory wire entries decoded fits)
  have step := VM.call_import_step wasm guestHost limits
    (frame state [] (.i64 wire :: tail)) rest 5 vectorLengthType vectorLength isImport imported signature
  simpa [frame, vectorLengthType, actual, SorobanLean.Wasm.Value.type] using step

private theorem xor_prefix_test (left right : BitVec n) (middle : BitVec m) (tag : BitVec k) :
    (((left ++ middle ++ tag) ^^^ (right ++ middle ++ tag)).toNat < 2^(m + k)) ↔ left = right := by
  rw [BitVec.xor_append, BitVec.xor_append, BitVec.xor_self, BitVec.xor_self]
  rw [BitVec.toNat_append_eq_mul_add, BitVec.toNat_append_eq_mul_add]
  simp only [BitVec.toNat_zero, Nat.add_zero]
  rw [Nat.mul_assoc, ← Nat.pow_add]
  have positive : 0 < 2^(m + k) := Nat.two_pow_pos _
  have leading : (left ^^^ right).toNat * 2^(m + k) < 2^(m + k) ↔
      (left ^^^ right).toNat < 1 := by
    simpa only [Nat.one_mul] using (Nat.mul_lt_mul_right
      (b := (left ^^^ right).toNat) (c := 1) positive)
  rw [leading, Nat.lt_one_iff]
  constructor
  · intro zero
    exact BitVec.xor_eq_zero_iff.mp (BitVec.eq_of_toNat_eq zero)
  · intro same
    rw [same, BitVec.xor_self]
    rfl

private theorem length_test_bits (left right : BitVec 32) :
    ((Value.fromU32 left ^^^ Value.fromU32 right).toNat < 4294967296) ↔ left = right :=
  xor_prefix_test left right (0#24) (4#8)

private theorem length_test (results entries : List GuestObjects.VectorEntry)
    (fitsResults : results.length < 2^32) (fitsEntries : entries.length < 2^32) :
    Integer.evalRel .ltU (lengthWord results ^^^ lengthWord entries) 4294967296 =
      if results.length = entries.length then 1 else 0 := by
  let left := BitVec.ofNat 32 results.length
  let right := BitVec.ofNat 32 entries.length
  have taken : (left.toNat = results.length) ∧ (right.toNat = entries.length) := by
    rw [BitVec.toNat_ofNat, BitVec.toNat_ofNat, Nat.mod_eq_of_lt fitsResults, Nat.mod_eq_of_lt fitsEntries]
    exact ⟨rfl, rfl⟩
  have same : left = right ↔ results.length = entries.length := by
    constructor
    · intro equal
      exact taken.1.symm.trans ((congrArg BitVec.toNat equal).trans taken.2)
    · intro equal
      exact congrArg (BitVec.ofNat 32) equal
  have lengthEq := (length_test_bits left right).trans same
  change (BitVec.ofBool (decide ((Value.fromU32 left ^^^ Value.fromU32 right).toNat <
      4294967296))).setWidth 32 = _
  by_cases sameLength : results.length = entries.length
  · have below := lengthEq.mpr sameLength
    rw [decide_eq_true below, ite_eq_left sameLength]
    rfl
  · have atLeast := fun below => sameLength (lengthEq.mp below)
    rw [decide_eq_false atLeast, ite_eq_right sameLength]
    rfl

/-- The real Controller batch helper reads both vector lengths and computes
the condition for zipping Pool mutations with their originating entries.
The success branch is reachable precisely when those lengths agree. -/
theorem loaded_withdraw_result_cardinality
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawResultChecked controller.core = true)
    (ctx : GuestLedger.Context) (child : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (resultWire entriesWire : Word)
    (entries results : List GuestObjects.VectorEntry)
    (entriesLocal : state.frame.locals[5]? = some (.i64 entriesWire))
    (decodedEntries : GuestObjects.vectorEntries state.host.objects entriesWire = .ok entries)
    (decodedResults : GuestObjects.vectorEntries state.host.objects resultWire = .ok results)
    (fitsEntries : entries.length < 2^32) (fitsResults : results.length < 2^32) :
    let step := VM.step controller.core
      (LinkedLedger.contractFrameHost 28 controller.core ctx child) limits
    ∃ accepted,
      resultGuardSuffix controller.core =
        some (lengthOperands ++ .ite none accepted [] :: rejectedLengths) ∧
      VM.Advances step
        (frame state (lengthOperands ++ .ite none accepted [] :: rejectedLengths) [.i64 resultWire])
        (frame state (.ite none accepted [] :: rejectedLengths)
          [.i32 (if results.length = entries.length then 1 else 0)]) := by
  dsimp only
  obtain ⟨accepted, found⟩ := checked_length_guard checked
  have imports := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
  let guestHost := LinkedLedger.contractFrameHost 28 controller.core ctx child
  let step := VM.step controller.core guestHost limits
  let branch := .ite none accepted [] :: rejectedLengths
  let test := [.numeric (.bin .i64 .xor), .const (.i64 4294967296), .numeric (.rel .i64 .ltU)] ++ branch
  have resultRead := length_import_step controller.core ctx child limits state
    (.localGet 5 :: .call 5 :: test) resultWire [] results imports decodedResults fitsResults
  have entriesGet : step (frame state (.localGet 5 :: .call 5 :: test) [.i64 (lengthWord results)]) =
      .next (frame state (.call 5 :: test) [.i64 entriesWire, .i64 (lengthWord results)]) := by
    have get := VM.local_get_step controller.core guestHost limits
      (frame state [] [.i64 (lengthWord results)]) (.call 5 :: test) 5
    simpa [step, frame, entriesLocal] using get
  have entriesRead := length_import_step controller.core ctx child limits state test entriesWire
    [.i64 (lengthWord results)] entries imports decodedEntries fitsEntries
  have compared : step
      (frame state (.numeric (.rel .i64 .ltU) :: branch)
        [.i64 4294967296, .i64 (lengthWord results ^^^ lengthWord entries)]) =
      .next (frame state branch [.i32 (if results.length = entries.length then 1 else 0)]) := by
    rw [← length_test results entries fitsResults fitsEntries]
    rfl
  exact ⟨accepted, found, .next resultRead (.next entriesGet (.next entriesRead
    (.next rfl (.next rfl (.next compared .refl)))))⟩

/-- A real mismatch skips the mutation-processing block and reaches its
checked InternalError continuation. Executing the subsequent failure wrapper
also requires a readable diagnostic byte and the wrapper's checked ABI. -/
theorem loaded_withdraw_mismatched_results_reaches_error
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawResultChecked controller.core = true)
    (ctx : GuestLedger.Context) (child : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (resultWire entriesWire : Word)
    (entries results : List GuestObjects.VectorEntry)
    (entriesLocal : state.frame.locals[5]? = some (.i64 entriesWire))
    (decodedEntries : GuestObjects.vectorEntries state.host.objects entriesWire = .ok entries)
    (decodedResults : GuestObjects.vectorEntries state.host.objects resultWire = .ok results)
    (fitsEntries : entries.length < 2^32) (fitsResults : results.length < 2^32)
    (mismatch : results.length ≠ entries.length) :
    let step := VM.step controller.core
      (LinkedLedger.contractFrameHost 28 controller.core ctx child) limits
    ∃ accepted,
      resultGuardSuffix controller.core =
        some (lengthOperands ++ .ite none accepted [] :: rejectedLengths) ∧
      VM.Advances step
        (frame state (lengthOperands ++ .ite none accepted [] :: rejectedLengths) [.i64 resultWire])
        (frame state rejectedLengths []) ∧
      GuestError.decode errorWire = .ok ⟨0, 34⟩ := by
  dsimp only
  obtain ⟨accepted, found, readLengths⟩ :=
    loaded_withdraw_result_cardinality controller checked ctx child limits state resultWire entriesWire
      entries results entriesLocal decodedEntries decodedResults fitsEntries fitsResults
  rw [ite_eq_right mismatch] at readLengths
  let guestHost := LinkedLedger.contractFrameHost 28 controller.core ctx child
  let step := VM.step controller.core guestHost limits
  let label : VM.Label := ⟨.block, none, [], rejectedLengths⟩
  let skipped := { state with frame := { state.frame with
    code := []
    stack := []
    labels := label :: state.frame.labels } }
  have skippedBlock : step (frame state (.ite none accepted [] :: rejectedLengths) [.i32 0]) =
      .next skipped := rfl
  have closed : step skipped = .next (frame state rejectedLengths []) := by
    have left := VM.end_label_step controller.core guestHost limits skipped label state.frame.labels rfl
    simpa [step, skipped, frame, label] using left
  exact ⟨accepted, found, readLengths.trans (.next skippedBlock (.next closed .refl)), rfl⟩

/-- The released mismatch path terminates in the exact contract error while
    preserving the Controller frame's host state and Wasm instance. -/
theorem loaded_withdraw_mismatched_results_traps
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerWithdrawResultChecked controller.core = true)
    (wrapper : LendingSupply.ContractError.failWrapperChecked
      LendingSupply.ContractError.controllerSite controller.core = true)
    (ctx : GuestLedger.Context) (child : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (resultWire entriesWire : Word)
    (entries results : List GuestObjects.VectorEntry)
    (entriesLocal : state.frame.locals[5]? = some (.i64 entriesWire))
    (decodedEntries : GuestObjects.vectorEntries state.host.objects entriesWire = .ok entries)
    (decodedResults : GuestObjects.vectorEntries state.host.objects resultWire = .ok results)
    (fitsEntries : entries.length < 2^32) (fitsResults : results.length < 2^32)
    (mismatch : results.length ≠ entries.length)
    (memory : MemoryState) (byte : BitVec 32) (visible : state.inst.memory = some memory)
    (diagnostic : Memory.loadU 32 1 memory.bytes 19000 0 = .ok byte) (capacity : 1 ≤ limits.locals) :
    let step := VM.step controller.core
      (LinkedLedger.contractFrameHost 28 controller.core ctx child) limits
    ∃ accepted steps final,
      resultGuardSuffix controller.core =
        some (lengthOperands ++ .ite none accepted [] :: rejectedLengths) ∧
      VM.Terminates step
        (frame state (lengthOperands ++ .ite none accepted [] :: rejectedLengths) [.i64 resultWire])
        steps (.error (.hostError 0 34)) final ∧ final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  obtain ⟨accepted, found, reached, _⟩ := loaded_withdraw_mismatched_results_reaches_error
    controller checked ctx child limits state resultWire entriesWire entries results entriesLocal
    decodedEntries decodedResults fitsEntries fitsResults mismatch
  obtain ⟨final, terminal, sameHost, sameInstance⟩ :=
    LendingSupply.ContractError.loaded_contract_error_traps controller
      LendingSupply.ContractError.controllerSite wrapper ctx child limits
      (frame state rejectedLengths []) 19000 34 memory byte rfl rfl visible diagnostic capacity
  obtain ⟨steps, execution⟩ := reached.thenTerminates terminal
  exact ⟨accepted, steps, final, found, execution, sameHost, sameInstance⟩

def checkResultGuardFile (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless controllerWithdrawResultChecked artifact.core do
    throw (IO.userError "withdraw result cardinality guard differs from the checked release shape")
  unless LendingSupply.ContractError.failWrapperChecked LendingSupply.ContractError.controllerSite artifact.core do
    throw (IO.userError "withdraw InternalError wrapper differs from the checked release shape")
  IO.println "Controller withdraw Pool result cardinality guard matches."

end LendingWithdraw

#audit_soroban_theorem LendingWithdraw.loaded_withdraw_result_cardinality
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_mismatched_results_reaches_error
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_mismatched_results_traps
