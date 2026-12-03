import ReceiptSubtraction
import I128Order
import ContractError
import SorobanLean.ProofAudit

namespace LendingConfig.SpokeCap

open SorobanLean.Wasm
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix frame step_load_i32 step_load_i64)
open LendingSupply
open SorobanLean

private def afterAddition : List Instr → Option (List Instr)
  | [] => none
  | .call 191 :: tail => some tail
  | _ :: tail => afterAddition tail

private def capSite (wasm : Module) : Option (List Instr × List Instr) := do
  guard (wasm.imports.size ≤ 188)
  let fn ← wasm.functions[188 - wasm.imports.size]?
  let .block none (.block none inner :: _) :: outer := fn.body.drop 11 | none
  let tail ← afterAddition inner
  return (tail, outer)

private def guardTail (wasm : Module) : Option (List Instr) := (capSite wasm).map Prod.fst

private def loadWord (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)

private def compare : List Instr :=
  [.localGet 10, loadWord 112, .localTee 8, .localGet 10, loadWord 64,
    .numeric (.rel .i64 .leU), .localGet 10, loadWord 120, .localTee 7,
    .localGet 10, loadWord 72, .localTee 15, .numeric (.rel .i64 .leS),
    .localGet 7, .localGet 15, .numeric (.rel .i64 .eq), .select, .numeric (.eqz .i32)]

def checked (wasm : Module) : Bool :=
  (guardTail wasm).any (checksPrefix (compare ++ [.brIf 1]))

private def locals (pointer side : BitVec 32) (oldLo oldHi oldCapHi : BitVec 64)
    (others : Fin 19 → Value) : Array Value :=
  #[others 0, others 1, .i32 side, others 3, others 4, others 5, others 6,
    .i64 oldHi, .i64 oldLo, others 9, .i32 pointer, others 11, others 12, others 13,
    others 14, .i64 oldCapHi, others 16, others 17, others 18]

/-- The common spoke usage helper compares the post-addition usage with the
    computed scaled cap. With both signed i128 values in its scratch record,
    the actual Wasm branches on exactly the totals above the cap. -/
theorem loaded_spoke_cap_comparison
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (pointer side : BitVec 32) (amountHi amountLo capHi capLo oldLo oldHi oldCapHi : BitVec 64)
    (others : Fin 19 → Value) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (amountLowRead : Memory.loadU 64 8 memory.bytes pointer 112 = .ok amountLo)
    (amountHighRead : Memory.loadU 64 8 memory.bytes pointer 120 = .ok amountHi)
    (capLowRead : Memory.loadU 64 8 memory.bytes pointer 64 = .ok capLo)
    (capHighRead : Memory.loadU 64 8 memory.bytes pointer 72 = .ok capHi) :
    let start := locals pointer side oldLo oldHi oldCapHi others
    let withAmount := (start.setIfInBounds 8 (.i64 amountLo)).setIfInBounds 7 (.i64 amountHi)
    let written := withAmount.setIfInBounds 15 (.i64 capHi)
    ∃ rest, guardTail controller.core = some (compare ++ .brIf 1 :: rest) ∧
      VM.Advances (VM.step controller.core dispatch limits) (frame state start (compare ++ .brIf 1 :: rest))
        (frame state written (.brIf 1 :: rest)
          [.i32 (if (amountHi ++ amountLo).toInt ≤ (capHi ++ capLo).toInt then 0 else 1)]) := by
  dsimp only
  cases site : guardTail controller.core with
  | none => simp [checked, site] at shape
  | some body =>
    have prefixMatches : checksPrefix (compare ++ [.brIf 1]) body = true := by
      simpa only [checked, site, Option.any_some] using shape
    obtain ⟨rest, found⟩ := checked_has_prefix prefixMatches
    have bodyMatches : body = compare ++ .brIf 1 :: rest := by
      simpa [List.append_assoc] using found
    let tail := Instr.brIf 1 :: rest
    let start := locals pointer side oldLo oldHi oldCapHi others
    let afterLow := start.setIfInBounds 8 (.i64 amountLo)
    let afterHigh := afterLow.setIfInBounds 7 (.i64 amountHi)
    let written := afterHigh.setIfInBounds 15 (.i64 capHi)
    let low := Integer.evalRel .leU amountLo capLo
    let high := Integer.evalRel .leS amountHi capHi
    let same := Integer.evalRel .eq amountHi capHi
    let accepted := if (amountHi ++ amountLo).toInt ≤ (capHi ++ capLo).toInt then 1 else (0 : BitVec 32)
    let step := VM.step controller.core dispatch limits
    have readAmountLo := step_load_i64 controller.core dispatch limits (frame state start [])
      memory pointer 112 amountLo [] (compare.drop 2 ++ tail) visible amountLowRead
    have readCapLo := step_load_i64 controller.core dispatch limits (frame state afterLow [])
      memory pointer 64 capLo [.i64 amountLo] (compare.drop 5 ++ tail) visible capLowRead
    have readAmountHi := step_load_i64 controller.core dispatch limits (frame state afterLow [])
      memory pointer 120 amountHi [.i32 low] (compare.drop 8 ++ tail) visible amountHighRead
    have readCapHi := step_load_i64 controller.core dispatch limits (frame state afterHigh [])
      memory pointer 72 capHi [.i64 amountHi, .i32 low] (compare.drop 11 ++ tail) visible capHighRead
    have selected : step (frame state written (compare.drop 16 ++ tail)
        [.i32 same, .i32 high, .i32 low]) =
      .next (frame state written (compare.drop 17 ++ tail) [.i32 accepted]) := by
      have selectCode : compare.drop 16 ++ tail = .select :: (compare.drop 17 ++ tail) := rfl
      rw [selectCode]
      have select := VM.select_step controller.core dispatch limits (frame state written [])
        (compare.drop 17 ++ tail) same (.i32 low) (.i32 high) rfl
      have result := LendingVerification.I128Order.wasm_signed_le amountHi amountLo capHi capLo
      change (if same = 0 then high else low) = accepted at result
      have value : (if same = 0 then Value.i32 high else Value.i32 low) =
          Value.i32 (if same = 0 then high else low) := by
        split <;> rfl
      simpa only [step, frame, value, result] using select
    have rejected : Integer.evalEqz accepted =
        if (amountHi ++ amountLo).toInt ≤ (capHi ++ capLo).toInt then 0 else 1 := by
      unfold accepted
      split <;> rfl
    have flag : step (frame state written (compare.drop 17 ++ tail) [.i32 accepted]) =
      .next (frame state written tail
        [.i32 (if (amountHi ++ amountLo).toInt ≤ (capHi ++ capLo).toInt then 0 else 1)]) := by
      rw [← rejected]
      rfl
    refine ⟨rest, congrArg some bodyMatches, ?_⟩
    exact .next rfl (.next readAmountLo (.next rfl (.next rfl (.next readCapLo
      (.next rfl (.next rfl (.next readAmountHi (.next rfl (.next rfl (.next readCapHi
        (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next selected (.next flag .refl)))))))))))))))))

private def rejectReason (side : BitVec 32) : UInt32 := if side = 0 then 311 else 312

private def rejectionBody : List Instr :=
  [.const (.i32 18776), .memory (.load .i32 1 false 0 0), .drop,
    .const (.i64 (Host.GuestError.word ⟨0, 312⟩)), .const (.i64 (Host.GuestError.word ⟨0, 311⟩)),
    .localGet 2, .select, .call ContractError.controllerSite.wrapperIndex, .unreachable]

def rejectionChecked (wasm : Module) : Bool :=
  (capSite wasm).any (fun site =>
    site.2.length == rejectionBody.length && checksPrefix rejectionBody site.2) &&
    ContractError.failWrapperChecked ContractError.controllerSite wasm

private theorem checked_rejection {wasm : Module}
    (shape : rejectionChecked wasm = true) :
    ∃ guardCode, capSite wasm = some (guardCode, rejectionBody) := by
  have shape := (Bool.and_eq_true_iff.mp shape).1
  cases location : capSite wasm with
  | none => simp [location] at shape
  | some site =>
    obtain ⟨guardCode, body⟩ := site
    rw [location] at shape
    obtain ⟨count, matchesPrefix⟩ := Bool.and_eq_true_iff.mp shape
    obtain ⟨rest, code⟩ := checked_has_prefix matchesPrefix
    have empty : rest = [] := by
      have size := beq_iff_eq.mp count
      rw [code, List.length_append] at size
      exact List.length_eq_zero_iff.mp (by omega)
    subst rest
    refine ⟨guardCode, congrArg (fun tail => some (guardCode, tail)) ?_⟩
    simpa using code

/-- Once the scaled values are ready, a total above the cap follows the
    released common helper into its exact side-specific contract error.
    The current Host state and VM instance are unchanged by the rejection tail. -/
theorem loaded_spoke_cap_rejects
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true)
    (failureShape : rejectionChecked controller.core = true)
    (ctx : Host.GuestLedger.Context) (child : Host.LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State Host.GuestLedger.State)
    (pointer side : BitVec 32) (amountHi amountLo capHi capLo oldLo oldHi oldCapHi : BitVec 64)
    (others : Fin 19 → Value) (memory : MemoryState) (inner : VM.Label)
    (byte : BitVec 32) (visible : state.inst.memory = some memory)
    (labels : state.frame.labels = [inner, ⟨.block, none, [], rejectionBody⟩])
    (diagnostic : Memory.loadU 32 1 memory.bytes 18776 0 = .ok byte)
    (amountLowRead : Memory.loadU 64 8 memory.bytes pointer 112 = .ok amountLo)
    (amountHighRead : Memory.loadU 64 8 memory.bytes pointer 120 = .ok amountHi)
    (capLowRead : Memory.loadU 64 8 memory.bytes pointer 64 = .ok capLo)
    (capHighRead : Memory.loadU 64 8 memory.bytes pointer 72 = .ok capHi)
    (exceeded : (capHi ++ capLo).toInt < (amountHi ++ amountLo).toInt)
    (capacity : 1 ≤ limits.locals) :
    let start := locals pointer side oldLo oldHi oldCapHi others
    let dispatch := Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
    ∃ code steps final, capSite controller.core = some (code, rejectionBody) ∧
      VM.Terminates (VM.step controller.core dispatch limits) (frame state start code)
        steps (.error (.hostError 0 (rejectReason side))) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  let dispatch := Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
  let step := VM.step controller.core dispatch limits
  obtain ⟨rest, guardCode, compared⟩ := loaded_spoke_cap_comparison controller shape dispatch limits
    state pointer side amountHi amountLo capHi capLo oldLo oldHi oldCapHi others memory
    visible amountLowRead amountHighRead capLowRead capHighRead
  obtain ⟨code, located⟩ := checked_rejection failureShape
  have codeChecked : code = compare ++ .brIf 1 :: rest := by
    rw [guardTail, located] at guardCode
    exact Option.some.inj guardCode
  rw [codeChecked] at located
  rw [ite_eq_right (Int.not_le.mpr exceeded)] at compared
  let start := locals pointer side oldLo oldHi oldCapHi others
  let withAmount := (start.setIfInBounds 8 (.i64 amountLo)).setIfInBounds 7 (.i64 amountHi)
  let written := withAmount.setIfInBounds 15 (.i64 capHi)
  let target : VM.Label := ⟨.block, none, [], rejectionBody⟩
  let atBranch := frame state written rest
  let atTail := { (frame state written rejectionBody) with
    frame := { (frame state written rejectionBody).frame with labels := [] } }
  have branched : step (frame state written (.brIf 1 :: rest) [.i32 1]) = .next atTail := by
    have targetLabel : atBranch.frame.labels.drop 1 = [target] := by
      simp [atBranch, frame, labels, target]
    have taken : step (frame state written (.br 1 :: rest)) = .next atTail :=
      VM.branch_to_block controller.core dispatch limits atBranch 1 rest target [] targetLabel rfl
    have condition := VM.branch_if_step controller.core dispatch limits
      (frame state written rest [.i32 1]) 1 rest
    have nonzero : (1 : BitVec 32) ≠ 0 := by decide
    simp only [step, frame] at taken
    simp only [frame, nonzero, ↓reduceIte] at condition
    rw [taken] at condition
    exact condition
  let borrowWire := Host.GuestError.word ⟨0, 312⟩
  let supplyWire := Host.GuestError.word ⟨0, 311⟩
  let callCode : List Instr := [.call ContractError.controllerSite.wrapperIndex, .unreachable]
  let callState := frame atTail written callCode [.i64 (Host.GuestError.word ⟨0, rejectReason side⟩)]
  have chosen : step (frame atTail written (.select :: callCode)
      [.i32 side, .i64 supplyWire, .i64 borrowWire]) = .next callState := by
    have select := VM.select_step controller.core dispatch limits (frame atTail written [])
      callCode side (.i64 borrowWire) (.i64 supplyWire) rfl
    have value : (if side = 0 then Value.i64 supplyWire else Value.i64 borrowWire) =
        Value.i64 (Host.GuestError.word ⟨0, rejectReason side⟩) := by
      unfold rejectReason
      split <;> rfl
    simpa only [step, callState, frame, value] using select
  have read := step_load_i32 controller.core dispatch limits atTail memory 18776 0 1 0 byte []
    (rejectionBody.drop 2) (by decide) visible diagnostic
  have prepared : VM.Advances step atTail callState :=
    .next rfl (.next read (.next rfl (.next rfl (.next rfl (.next rfl (.next chosen .refl))))))
  obtain ⟨final, stopped, sameHost, sameInstance⟩ := ContractError.loaded_error_call_traps controller
    ContractError.controllerSite (Bool.and_eq_true_iff.mp failureShape).2 ctx child limits callState
    (rejectReason side) [.unreachable] [] rfl rfl capacity
  obtain ⟨steps, execution⟩ := (compared.trans (.next branched prepared)).thenTerminates stopped
  exact ⟨_, steps, final, located, execution, sameHost, sameInstance⟩

/-- The signed values read by the cap comparison on Supply's side of the
    common usage helper. The frame witness describes the reached VM state. -/
structure SupplyCapFrame (state : VM.State Host.GuestLedger.State) where
  pointer : BitVec 32
  amountHi : BitVec 64
  amountLo : BitVec 64
  capHi : BitVec 64
  capLo : BitVec 64
  oldLo : BitVec 64
  oldHi : BitVec 64
  oldCapHi : BitVec 64
  others : Fin 19 → Value
  memory : MemoryState
  inner : VM.Label
  byte : BitVec 32
  visible : state.inst.memory = some memory
  labels : state.frame.labels = [inner, ⟨.block, none, [], rejectionBody⟩]
  diagnostic : Memory.loadU 32 1 memory.bytes 18776 0 = .ok byte
  amountLowRead : Memory.loadU 64 8 memory.bytes pointer 112 = .ok amountLo
  amountHighRead : Memory.loadU 64 8 memory.bytes pointer 120 = .ok amountHi
  capLowRead : Memory.loadU 64 8 memory.bytes pointer 64 = .ok capLo
  capHighRead : Memory.loadU 64 8 memory.bytes pointer 72 = .ok capHi
  exceeded : (capHi ++ capLo).toInt < (amountHi ++ amountLo).toInt

/-- The initial VM state of an admitted, defined Supply export. -/
def supplyEntryState (fn : Function) (signature : FuncType) (argv : Array Value)
    (inst : VM.Instance) (initial : Host.GuestLedger.State) :
    VM.State Host.GuestLedger.State :=
  { frame := { result := signature.result
               locals := fn.locals.foldl (fun acc (length, kind) =>
                 acc ++ Array.replicate length kind.zero) argv
               code := fn.body }
    callers := [{ result := signature.result }]
    inst
    «host» := initial }

/-- An actual prefix from the public export to the over-cap comparison,
    followed by the checked rejection tail, rolls back the whole invocation.
    The terminal VM still contains the cap frame's tentative Host state. -/
theorem linked_supply_spoke_cap_rolls_back
    (registry : Host.LinkedLedger.Registry protocol) (ctx : Host.GuestLedger.Context)
    (fuel depth : Nat) (ledger : Host.GuestLedger.LedgerState)
    (request : Host.GuestLedger.Request) (artifact : Host.LinkedLedger.Artifact protocol)
    (argv : Array Value) (initial : Host.GuestLedger.State) (inst : VM.Instance)
    (entry : Export) (signature : FuncType) (fn : Function)
    (state : VM.State Host.GuestLedger.State) (cap : SupplyCapFrame state)
    (namedSupply : request.functionName = "supply")
    (prepared : Host.GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic =
      .ok (argv, initial))
    (resolved : Host.LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : Host.LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok inst)
    (checkedExport : Host.LinkedLedger.checkExport artifact.loaded.core request.functionName argv.size = .ok ())
    (foundExport : (artifact.loaded.core.exports.find? fun item =>
      item.name = request.functionName && item.kind = .func) = some entry)
    (foundType : VM.functionType artifact.loaded.core entry.index = .ok signature)
    (argumentTypes : argv.map Value.type = signature.params)
    (defined : artifact.loaded.core.imports.size ≤ entry.index)
    (foundFunction : artifact.loaded.core.functions[entry.index - artifact.loaded.core.imports.size]? =
      some fn)
    (capacity : fn.locals.foldl (fun n (length, _) => n + length) argv.size ≤
      ({} : VM.LimitsConfig).locals)
    (shape : checked artifact.loaded.core = true)
    (failureShape : rejectionChecked artifact.loaded.core = true) :
    let dispatch := Host.LinkedLedger.contractFrameHost protocol artifact.loaded.core ctx
      (Host.LinkedLedger.runChild registry ctx fuel depth)
    let step := VM.step artifact.loaded.core dispatch {}
    (∀ code, capSite artifact.loaded.core = some (code, rejectionBody) →
      VM.Advances step (supplyEntryState fn signature argv inst initial)
        (frame state (locals cap.pointer 0 cap.oldLo cap.oldHi cap.oldCapHi cap.others) code)) →
    ∃ steps final,
      VM.Terminates step (supplyEntryState fn signature argv inst initial)
        steps (.error (.hostError 0 311)) final ∧ final.host = state.host ∧
      (steps ≤ fuel →
        Host.Transaction.step (Host.LinkedLedger.runExport registry ctx fuel depth)
          ledger request = (.error (.hostError 0 311), ledger)) := by
  intro dispatch step reached
  let child := Host.LinkedLedger.runChild registry ctx fuel depth
  obtain ⟨code, _, final, location, rejected, sameHost, _⟩ :=
    loaded_spoke_cap_rejects artifact.loaded shape failureShape ctx child {} state
      cap.pointer 0 cap.amountHi cap.amountLo cap.capHi cap.capLo
      cap.oldLo cap.oldHi cap.oldCapHi cap.others cap.memory cap.inner cap.byte
      cap.visible cap.labels cap.diagnostic cap.amountLowRead cap.amountHighRead
      cap.capLowRead cap.capHighRead cap.exceeded (by decide)
  have reaches := reached code location
  have stops : VM.Terminates step
      (frame state (locals cap.pointer 0 cap.oldLo cap.oldHi cap.oldCapHi cap.others) code)
      _ (.error (.hostError 0 311)) final := rejected
  obtain ⟨steps, execution⟩ := reaches.thenTerminates stops
  refine ⟨steps, final, execution, sameHost, ?_⟩
  intro enough
  have validName : Host.SymbolCodec.validateObject request.functionName.toUTF8 =
      .ok "supply".toUTF8 := by rw [namedSupply]; rfl
  have publicName : request.functionName.startsWith "__" = false := by
    rw [namedSupply, String.startsWith_string_eq_false_iff]
    decide
  have committed := Host.LinkedLedger.runExport_terminates registry ctx fuel depth ledger request
    artifact argv initial inst "supply".toUTF8 entry signature fn steps (.error (.hostError 0 311))
    final validName publicName prepared resolved linked instantiated checkedExport foundExport
    foundType argumentTypes defined foundFunction capacity execution enough
  exact committed.2

end LendingConfig.SpokeCap

#audit_soroban_theorem LendingConfig.SpokeCap.loaded_spoke_cap_comparison
#audit_soroban_theorem LendingConfig.SpokeCap.loaded_spoke_cap_rejects
#audit_soroban_theorem LendingConfig.SpokeCap.linked_supply_spoke_cap_rolls_back

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let .ok controller := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "invalid Controller Wasm")
  unless LendingConfig.SpokeCap.checked controller.core do
    throw (IO.userError "Controller spoke cap comparator differs from the checked release")
  unless LendingConfig.SpokeCap.rejectionChecked controller.core do
    throw (IO.userError "Controller spoke cap rejection differs from the checked release")
  IO.println "Controller shared spoke usage cap comparator and side-specific rejection match."
