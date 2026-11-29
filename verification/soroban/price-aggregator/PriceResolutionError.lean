import ContractError
import SorobanLean.Wasm.Contract

namespace LendingPriceAggregator.PriceResolutionError

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix frame step_load_i64)

def errorSite : LendingSupply.ContractError.Site := ⟨71, 63, 1⟩

private def function (wasm : Module) (index : Nat) : Option Function := do
  guard (wasm.imports.size ≤ index)
  wasm.functions[index - wasm.imports.size]?

private def exportFunction (wasm : Module) (name : String) : Option Function := do
  let exported ← wasm.exports.find? fun entry => entry.name == name && entry.kind == .func
  function wasm exported.index

private def containsCall (index : Nat) : Nat → List Instr → Bool
  | 0, _ => false
  | depth + 1, body =>
    body.any fun
      | .call found => found == index
      | .block _ inner | .loop _ inner => containsCall index depth inner
      | .ite _ yes no => containsCall index depth yes || containsCall index depth no
      | _ => false

private def encoderCode : List Instr :=
  [.localGet 0, .const (.i32 55), .numeric (.bin .i32 .add),
    .const (.i32 255), .numeric (.bin .i32 .and),
    .const (.i32 3), .numeric (.bin .i32 .shl),
    .memory (.load .i64 8 false 3 19384)]

private def errorCallCode : List Instr :=
  [.localGet 3, .call 147, .call errorSite.wrapperIndex, .unreachable]

private def hardErrorTail (wasm : Module) : Option (List Instr) := do
  let fn ← function wasm 144
  let .block none body :: _ := fn.body | none
  return body.drop 10

private def exactCode (expected actual : List Instr) : Bool :=
  checksPrefix expected actual && decide (expected.length = actual.length)

private theorem exact_code {expected actual : List Instr} (accepted : exactCode expected actual = true) :
    actual = expected := by
  obtain ⟨checkedPrefix, length⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨rest, rfl⟩ := checked_has_prefix checkedPrefix
  have : rest = [] := List.length_eq_zero_iff.mp (by simpa using of_decide_eq_true length)
  simp [this]

private def encodedType : FuncType := ⟨#[.i32], some .i64⟩

private def checkEncoder (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 147 ∧ (VM.functionType wasm 147).toOption = some encodedType) &&
  (wasm.functions[147 - wasm.imports.size]?).any fun fn => fn.locals.isEmpty && exactCode encoderCode fn.body

private theorem encoder_of_checked {wasm : Module} (found : checkEncoder wasm = true) :
    ∃ fn, wasm.imports.size ≤ 147 ∧
      wasm.functions[147 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 147 = .ok encodedType ∧ fn.locals = #[] ∧ fn.body = encoderCode := by
  obtain ⟨types, defined⟩ := Bool.and_eq_true_iff.mp found
  obtain ⟨bound, signature⟩ := of_decide_eq_true types
  have ty : VM.functionType wasm 147 = .ok encodedType := by
    cases vmType : VM.functionType wasm 147 <;> simp_all [Except.toOption]
  cases function : wasm.functions[147 - wasm.imports.size]? with
  | none => simp [function] at defined
  | some fn =>
    simp only [function, Option.any_some] at defined
    obtain ⟨empty, body⟩ := Bool.and_eq_true_iff.mp defined
    exact ⟨fn, bound, rfl, ty, Array.isEmpty_iff.mp empty, exact_code body⟩

def checked (wasm : Module) : Bool :=
  checkEncoder wasm &&
    (hardErrorTail wasm).any (exactCode errorCallCode) &&
    LendingSupply.ContractError.failWrapperChecked errorSite wasm &&
    (function wasm 142).any (containsCall 144 1 ∘ Function.body) &&
    (exportFunction wasm "prices").any (containsCall 142 8 ∘ Function.body) &&
    (exportFunction wasm "price_spread").any (containsCall 142 8 ∘ Function.body)

private def missingCode : UInt32 := 216

private def errorWire : BitVec 64 := GuestError.word ⟨0, missingCode⟩

/-- Once hard price resolution has selected 216 and reached its table-backed
    error tail, the exact Price Aggregator instructions trap in the linked
    Host with OracleNotConfigured. The earlier branch and memory provenance
    are separate obligations. -/
theorem loaded_oracle_not_configured_traps {bytes : ByteArray} (release : Contract.Loaded bytes 28)
    (verified : checked release.core = true) (ctx : GuestLedger.Context)
    (child : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (code : state.frame.code = errorCallCode)
    (discriminant : state.frame.locals[3]? = some (.i32 216))
    (visible : state.inst.memory = some memory)
    (entry : Memory.loadU 64 8 memory.bytes 120 19384 = .ok errorWire)
    (capacity : 1 ≤ limits.locals) :
    let dispatch := LinkedLedger.contractFrameHost 28 release.core ctx child
    hardErrorTail release.core = some errorCallCode ∧
      ∃ final, VM.Terminates (VM.step release.core dispatch limits) state
        14 (.error (.hostError 0 216)) final ∧ final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  simp only [checked, Bool.and_eq_true] at verified
  obtain ⟨⟨⟨⟨⟨encoder, tail⟩, wrapper⟩, _⟩, _⟩, _⟩ := verified
  have tailShape : hardErrorTail release.core = some errorCallCode := by
    cases located : hardErrorTail release.core with
    | none => simp [located] at tail
    | some instructions =>
      simp only [located, Option.any_some] at tail
      simp only [exact_code tail]
  refine ⟨tailShape, ?_⟩
  obtain ⟨fn, defined, found, signature, empty, body⟩ := encoder_of_checked encoder
  let dispatch := LinkedLedger.contractFrameHost 28 release.core ctx child
  let step := VM.step release.core dispatch limits
  let errorCall : List Instr := [.call errorSite.wrapperIndex, .unreachable]
  let atEncoder := frame state state.frame.locals (.call 147 :: errorCall)
    (.i32 216 :: state.frame.stack)
  let startEncoder : VM.State GuestLedger.State := { state with
    frame := { result := some .i64, locals := #[.i32 216], code := encoderCode }
    callers := { state.frame with code := errorCall } :: state.callers }
  let loadOp := Instr.memory (.load .i64 8 false 3 19384)
  let atTable := frame startEncoder startEncoder.frame.locals [loadOp] [.i32 120]
  let decoded := frame startEncoder startEncoder.frame.locals [] [.i64 errorWire]
  let atWrapper := frame state state.frame.locals errorCall (.i64 errorWire :: state.frame.stack)
  have localRead : step state = .next atEncoder := by
    have read := VM.local_get_step release.core dispatch limits state (.call 147 :: errorCall) 3
    change step (frame state state.frame.locals errorCallCode state.frame.stack) = _ at read
    have same : frame state state.frame.locals errorCallCode state.frame.stack = state := by
      rw [← code]
      rfl
    rw [same] at read
    simpa [step, errorCall, atEncoder, frame, discriminant] using read
  have entered : step atEncoder = .next startEncoder := by
    have call := VM.call_defined_step release.core dispatch limits atEncoder errorCall _
      encodedType fn defined found signature
    simpa [step, atEncoder, errorCall, startEncoder, frame, encodedType, empty, body,
      SorobanLean.Wasm.Value.type, Nat.not_lt.mpr capacity] using call
  have tableLoad : step atTable = .next decoded := by
    exact step_load_i64 release.core dispatch limits startEncoder memory 120 19384 errorWire
      [] [] visible entry
  have returned : step decoded = .next atWrapper := by
    exact VM.end_function_step release.core dispatch limits decoded rfl
  obtain ⟨final, trap, unchangedHost, unchangedInstance⟩ :=
    LendingSupply.ContractError.loaded_error_call_traps release errorSite wrapper
      ctx child limits atWrapper missingCode [.unreachable] state.frame.stack rfl rfl capacity
  refine ⟨final, ?_, unchangedHost, unchangedInstance⟩
  exact .next localRead (.next entered (.next rfl (.next rfl (.next rfl
    (.next rfl (.next rfl (.next rfl (.next rfl
      (.next tableLoad (.next returned trap))))))))))

private def lookupGuard : List Instr :=
  [.localGet 6, .memory (.load .i64 8 false 3 336), .const (.i64 2), .numeric (.rel .i64 .ne)]

private def missingWrites : List Instr :=
  [.localGet 1, .call 95, .localGet 0, .call 221, .localTee 0,
    .const (.i64 2), .memory (.store .i64 8 3 80),
    .localGet 0, .const (.i32 0), .memory (.store .i32 2 1 68),
    .localGet 0, .const (.i32 216), .memory (.store .i32 4 2 64)]

private def lookupTail (wasm : Module) : Option (List Instr) := do
  let fn ← function wasm 143
  let .block none (.block none (.block none body :: _) :: _) :: _ := fn.body.drop 5 | none
  let some (Instr.ite none depthOk []) := body[3]? | none
  let .call 106 :: rest := depthOk.drop 18 | none
  return rest

private def lookupTailChecked (code : List Instr) : Bool :=
  checksPrefix lookupGuard code &&
    match code.drop lookupGuard.length with
    | .ite none _ [] :: tail =>
      checksPrefix missingWrites tail &&
        match tail.drop missingWrites.length with
        | [.br 3] => true
        | _ => false
    | _ => false

def missingDispatchChecked (wasm : Module) : Bool :=
  (function wasm 142).any (containsCall 143 1 ∘ Function.body) &&
    (lookupTail wasm).any lookupTailChecked

private theorem found_lookup_branch {body : List Instr} (accepted : lookupTailChecked body = true) :
    ∃ registered, body = lookupGuard ++ (.ite none registered [] :: (missingWrites ++ [.br 3])) := by
  obtain ⟨verifiedGuard, verifiedTail⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨rest, rfl⟩ := checked_has_prefix verifiedGuard
  have dropGuard : (lookupGuard ++ rest).drop lookupGuard.length = rest := by simp
  rw [dropGuard] at verifiedTail
  split at verifiedTail
  · rename_i registered tail
    obtain ⟨verifiedWrites, verifiedBranch⟩ := Bool.and_eq_true_iff.mp verifiedTail
    obtain ⟨branch, withWrites⟩ := checked_has_prefix verifiedWrites
    rw [withWrites, List.drop_left] at verifiedBranch
    split at verifiedBranch
    · exact ⟨registered, by rw [withWrites]⟩
    · contradiction
  · contradiction

/-- After depth and cycle checks reach the selected lookup, a void first word
    in its oracle-result record skips the configured-oracle path and reaches
    the continuation that clears the flags and writes OracleNotConfigured. -/
theorem loaded_absent_oracle_selects_missing_path {bytes : ByteArray}
    (release : Contract.Loaded bytes 28) (verified : missingDispatchChecked release.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (scratch : BitVec 32) (memory : MemoryState) (stack : List SorobanLean.Wasm.Value)
    (pointer : state.frame.locals[6]? = some (.i32 scratch))
    (visible : state.inst.memory = some memory)
    (absent : Memory.loadU 64 8 memory.bytes scratch 336 = .ok 2) :
    ∃ code, lookupTail release.core = some code ∧
      VM.Advances (VM.step release.core dispatch limits)
        (frame state state.frame.locals code stack)
        (frame state state.frame.locals (missingWrites ++ [.br 3]) stack) := by
  obtain ⟨_, accepted⟩ := Bool.and_eq_true_iff.mp verified
  cases selected : lookupTail release.core with
  | none => simp [selected] at accepted
  | some code =>
    simp only [selected, Option.any_some] at accepted
    obtain ⟨registered, rfl⟩ := found_lookup_branch accepted
    refine ⟨_, rfl, ?_⟩
    let remainder := missingWrites ++ [.br 3]
    let guardTail : List Instr :=
      [.const (.i64 2), .numeric (.rel .i64 .ne), .ite none registered []] ++ remainder
    let loadOp := Instr.memory (.load .i64 8 false 3 336)
    let step := VM.step release.core dispatch limits
    have readPointer : step
        (frame state state.frame.locals (lookupGuard ++ .ite none registered [] :: remainder) stack) =
        .next (frame state state.frame.locals (loadOp :: guardTail) (.i32 scratch :: stack)) := by
      have read := VM.local_get_step release.core dispatch limits
        (frame state state.frame.locals [] stack) (loadOp :: guardTail) 6
      simpa [step, frame, pointer, lookupGuard, loadOp, guardTail] using read
    have readResult : step (frame state state.frame.locals (loadOp :: guardTail) (.i32 scratch :: stack)) =
        .next (frame state state.frame.locals guardTail (.i64 2 :: stack)) :=
      step_load_i64 release.core dispatch limits state memory scratch 336 2 stack guardTail visible absent
    let empty := frame state state.frame.locals [] stack
    let label : VM.Label := ⟨.block, none, stack, remainder⟩
    let skipped : VM.State σ := { empty with frame := { empty.frame with labels := label :: state.frame.labels } }
    have chooseMissing : step
        (frame state state.frame.locals (.ite none registered [] :: remainder) (.i32 0 :: stack)) =
        .next skipped :=
      VM.if_step release.core dispatch limits
        (frame state state.frame.locals [] (.i32 0 :: stack)) none registered [] remainder
    have continueMissing : step skipped =
        .next (frame state state.frame.locals remainder stack) := by
      have exit := VM.end_label_step release.core dispatch limits skipped label state.frame.labels rfl
      simpa [step, frame, skipped, empty, label] using exit
    exact .next readPointer (.next readResult (.next rfl (.next rfl
      (.next chooseMissing (.next continueMissing .refl)))))

def checkArtifact (bytes : ByteArray) : IO Unit := do
  let .ok release := Contract.load bytes 28 | throw (IO.userError "invalid Price Aggregator Wasm")
  unless checked release.core && missingDispatchChecked release.core do
    throw (IO.userError "Price Aggregator oracle miss branches differ from the proven instructions")
  let .ok instance_ := VM.instantiate release.core
    | throw (IO.userError "could not instantiate Price Aggregator Wasm")
  let some memory := instance_.memory | throw (IO.userError "Price Aggregator has no memory")
  let .ok tableWord := Memory.loadU 64 8 memory.bytes 120 19384
    | throw (IO.userError "Price Aggregator initial error table could not be read")
  unless tableWord = errorWire do
    throw (IO.userError "Price Aggregator initial error table does not encode OracleNotConfigured")
  IO.println "Price Aggregator missing-oracle branch, error-table word, and linked trap audited."

end LendingPriceAggregator.PriceResolutionError

#audit_soroban_theorem LendingPriceAggregator.PriceResolutionError.loaded_oracle_not_configured_traps

#audit_soroban_theorem LendingPriceAggregator.PriceResolutionError.loaded_absent_oracle_selects_missing_path

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Price Aggregator Wasm path")
  LendingPriceAggregator.PriceResolutionError.checkArtifact (← IO.FS.readBinFile path)
