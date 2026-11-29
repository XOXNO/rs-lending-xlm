import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingConfig.SpokeInit

open SorobanLean.Wasm
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix frame)

def liquidationTarget : BitVec 128 := 1100000000000000000
def maxBonusThreshold : BitVec 128 := 800000000000000000
def liquidationBonusFactor : BitVec 32 := 10000
def deprecated : Bool := false

/-- These are the three inequalities in validate_liquidation_curve. -/
theorem default_curve_accepted :
    1000000000000000000 < liquidationTarget.toInt ∧
      liquidationTarget.toInt ≤ 10 * 1000000000000000000 ∧
      0 < maxBonusThreshold.toInt ∧ maxBonusThreshold.toInt < liquidationTarget.toInt ∧
      0 < liquidationBonusFactor.toNat ∧ liquidationBonusFactor.toNat ≤ 10000 := by decide

private structure Store where
  width : ValType
  offset : BitVec 32
  count : Nat
  align : Nat
  value : BitVec (Operands.bits width)

private def Store.code (write : Store) : List Instr :=
  [.localGet 0, .const (Operands.pack write.width write.value),
    .memory (.store write.width write.count write.align write.offset)]

private def Store.place (write : Store) (pointer : BitVec 32) (memory : Memory.LinearMemory) :
    Memory.LinearMemory :=
  Memory.writeBytes memory (Memory.effectiveAddress pointer write.offset)
    (Memory.disassembleLE write.value.toNat write.count)

private def defaultStores : List Store :=
  [⟨.i64, 24, 8, 3, maxBonusThreshold.extractLsb' 64 64⟩,
    ⟨.i64, 16, 8, 3, maxBonusThreshold.extractLsb' 0 64⟩,
    ⟨.i64, 8, 8, 3, liquidationTarget.extractLsb' 64 64⟩,
    ⟨.i64, 0, 8, 3, liquidationTarget.extractLsb' 0 64⟩,
    ⟨.i32, 32, 4, 2, liquidationBonusFactor⟩,
    ⟨.i32, 36, 1, 0, BitVec.ofBool deprecated |>.setWidth 32⟩]

/-- The record occupies 37 bytes in the frame, including the trailing Boolean byte. -/
def defaultScratch (pointer : BitVec 32) (memory : Memory.LinearMemory) : Memory.LinearMemory :=
  defaultStores.foldl (fun bytes write => write.place pointer bytes) memory

private def writeDefaults : List Instr := defaultStores.flatMap Store.code
private def callSetter : List Instr := [.localGet 1, .localGet 0, .call 250]

private def throughNextId : List Instr :=
  [.globalGet 0, .const (.i32 96), .numeric (.bin .i32 .sub), .localTee 0, .globalSet 0,
    .call 353, .call 142, .const (.i32 16912), .call 259, .localSet 1]

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none else wasm.functions[index - wasm.imports.size]?

private def setterType : FuncType := ⟨#[.i32, .i32], none⟩

def checked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "add_spoke")).any
      (fun entry => entry.kind == .func && entry.index == 356) &&
    (functionAt wasm 356).any
      (fun fn => checksPrefix (throughNextId ++ writeDefaults ++ callSetter) fn.body) &&
    decide (wasm.imports.size ≤ 250 ∧ (VM.functionType wasm 250).toOption = some setterType) &&
    (functionAt wasm 250).any (fun fn => fn.locals == #[(1, .i32)])

private theorem defaultStores_fit (write : Store) (member : write ∈ defaultStores) :
    Operands.validAccess write.width write.count write.align ∧ write.offset.toNat + write.count ≤ 37 := by
  simp only [defaultStores, List.mem_cons, List.not_mem_nil, or_false] at member
  rcases member with rfl | rfl | rfl | rfl | rfl | rfl <;> decide

private theorem constant_store_step (module : Module) (dispatch : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (locals : Array Value)
    (rest : List Instr) (memory : MemoryState) (pointer : BitVec 32) (write : Store)
    (localPointer : locals[0]? = some (.i32 pointer)) (visible : state.inst.memory = some memory)
    (valid : Operands.validAccess write.width write.count write.align)
    (fits : Memory.effectiveAddress pointer write.offset + write.count ≤ memory.bytes.size) :
    let next := {state with inst := {state.inst with memory := some {memory with
      bytes := write.place pointer memory.bytes}}}
    VM.Advances (VM.step module dispatch limits) (frame state locals (write.code ++ rest))
      (frame next locals rest) := by
  dsimp only
  let store := MemoryOp.store write.width write.count write.align write.offset
  let value := Operands.pack write.width write.value
  have wrote : Memory.store memory.bytes pointer write.offset write.count write.value =
      .ok (write.place pointer memory.bytes) := by
    simp only [Memory.store, Store.place, ite_eq_left fits]
  have evaluated : Operands.evalMemory store state.inst.memory [value, .i32 pointer] =
      .ok (some {memory with bytes := write.place pointer memory.bytes}, []) := by
    simp [store, value, Operands.evalMemory, visible, valid, wrote,
      Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have loadPointer : VM.step module dispatch limits (frame state locals (write.code ++ rest)) =
      .next (frame state locals (.const value :: .memory store :: rest) [.i32 pointer]) := by
    simpa [Store.code, store, value, frame, localPointer] using
      VM.local_get_step module dispatch limits (frame state locals [])
        (.const value :: .memory store :: rest) 0
  have storeMemory : VM.step module dispatch limits
      (frame state locals (.memory store :: rest) [value, .i32 pointer]) =
      .next (frame {state with inst := {state.inst with memory := some {memory with
        bytes := write.place pointer memory.bytes}}} locals rest) := by
    let before := frame state locals (.memory store :: rest) [value, .i32 pointer]
    let execute : Except Trap (VM.Step σ) := do
      let (memory, stack) ← Operands.evalMemory (.store write.width write.count write.align write.offset)
        state.inst.memory [value, .i32 pointer]
      return .next {state with
        inst := {state.inst with memory}
        frame := {state.frame with locals, code := rest, stack}}
    change (match execute with
      | .error trap => VM.Step.done (.error trap) before
      | .ok result => result) = _
    dsimp only [store] at evaluated
    dsimp only [execute]
    rw [evaluated]
    rfl
  exact .next loadPointer (.next rfl (.next storeMemory .refl))

private theorem writes_defaults (module : Module) (dispatch : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (locals : Array Value)
    (rest : List Instr) (memory : MemoryState) (pointer : BitVec 32) (writes : List Store)
    (localPointer : locals[0]? = some (.i32 pointer)) (visible : state.inst.memory = some memory)
    (fits : pointer.toNat + 37 ≤ memory.bytes.size)
    (valid : ∀ write, write ∈ writes →
      Operands.validAccess write.width write.count write.align ∧ write.offset.toNat + write.count ≤ 37) :
    let bytes := writes.foldl (fun bytes write => write.place pointer bytes) memory.bytes
    VM.Advances (VM.step module dispatch limits)
      (frame state locals (writes.flatMap Store.code ++ rest))
      (frame {state with inst := {state.inst with memory := some {memory with bytes}}} locals rest) := by
  induction writes generalizing state memory with
  | nil =>
    have same : {state.inst with memory := some memory} = state.inst := by
      cases equal : state.inst
      rw [equal] at visible
      simp_all
    simpa [same] using (VM.Advances.refl (step := VM.step module dispatch limits)
      (state := frame state locals rest))
  | cons write remaining ih =>
    obtain ⟨legal, bound⟩ := valid write (by simp)
    have available : Memory.effectiveAddress pointer write.offset + write.count ≤ memory.bytes.size := by
      unfold Memory.effectiveAddress
      omega
    let written : MemoryState := {memory with bytes := write.place pointer memory.bytes}
    let middle := {state with inst := {state.inst with memory := some written}}
    have unchanged : written.bytes.size = memory.bytes.size := Memory.writeBytes_size _ _ _
    have first := constant_store_step module dispatch limits state locals
      (remaining.flatMap Store.code ++ rest) memory pointer write localPointer visible legal available
    have next := ih middle written rfl (by omega) (fun w member => valid w (by simp [member]))
    simpa [List.flatMap_cons, List.append_assoc, middle, written] using first.trans next

/-- Starting once f259's next-id result is in local 1, the six released stores
    initialize the scratch record and f250 is entered with that id and record
    pointer. The caller frame retains the actual continuation after the call. -/
theorem loaded_add_spoke_enters_setter {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (base id : BitVec 32)
    (visible : state.inst.memory = some memory)
    (fits : base.toNat + 37 ≤ memory.bytes.size)
    (localsFit : 3 ≤ limits.locals) :
    let locals := #[.i32 base, .i32 id]
    let updated := {state with inst := {state.inst with memory := some {memory with
      bytes := defaultScratch base memory.bytes}}}
    ∃ entry setter rest,
      functionAt controller.core 356 = some entry ∧
      entry.body = throughNextId ++ writeDefaults ++ callSetter ++ rest ∧
      functionAt controller.core 250 = some setter ∧
      VM.Advances (VM.step controller.core dispatch limits)
        (frame state locals (writeDefaults ++ callSetter ++ rest))
        {updated with
          frame := {result := none, locals := #[.i32 id, .i32 base, .i32 0], code := setter.body}
          callers := (frame updated locals rest).frame :: state.callers} := by
  dsimp only
  obtain ⟨checks, setterChecked⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨entryChecks, typeChecked⟩ := Bool.and_eq_true_iff.mp checks
  obtain ⟨_, entryChecked⟩ := Bool.and_eq_true_iff.mp entryChecks
  obtain ⟨defined, foundTy⟩ := of_decide_eq_true typeChecked
  have signature : VM.functionType controller.core 250 = .ok setterType := by
    cases found : VM.functionType controller.core 250 <;> simp_all [Except.toOption]
  cases foundEntry : functionAt controller.core 356 with
  | none => simp [foundEntry] at entryChecked
  | some entry =>
    have accepted : checksPrefix (throughNextId ++ writeDefaults ++ callSetter) entry.body = true := by
      simpa [foundEntry] using entryChecked
    obtain ⟨rest, body⟩ := checked_has_prefix accepted
    cases foundSetter : functionAt controller.core 250 with
    | none => simp [foundSetter] at setterChecked
    | some setter =>
      have locals : setter.locals = #[(1, .i32)] := by simpa [foundSetter] using setterChecked
      have atIndex : controller.core.functions[250 - controller.core.imports.size]? = some setter := by
        simpa [functionAt, Nat.not_lt.mpr defined] using foundSetter
      let updated := {state with inst := {state.inst with memory := some {memory with
        bytes := defaultScratch base memory.bytes}}}
      let localWords : Array Value := #[.i32 base, .i32 id]
      have prepared := writes_defaults controller.core dispatch limits state localWords
        (callSetter ++ rest) memory base defaultStores rfl visible fits defaultStores_fit
      let before := frame updated localWords [] [.i32 base, .i32 id]
      have invoked := VM.call_defined_step controller.core dispatch limits before rest 250 setterType setter
        defined atIndex signature
      have dispatched : VM.step controller.core dispatch limits
          (frame updated localWords (.call 250 :: rest) [.i32 base, .i32 id]) =
        .next {updated with
          frame := {result := none, locals := #[.i32 id, .i32 base, .i32 0], code := setter.body}
          callers := (frame updated localWords rest).frame :: state.callers} := by
        simpa [frame, before, setterType, localWords, updated, locals, ValType.zero, Value.type,
          Nat.not_lt.mpr localsFit] using invoked
      exact ⟨entry, setter, rest, rfl, body, rfl,
        (by simpa [defaultScratch, writeDefaults, updated, List.append_assoc] using prepared :
          VM.Advances (VM.step controller.core dispatch limits)
            (frame state localWords (writeDefaults ++ callSetter ++ rest))
            (frame updated localWords (callSetter ++ rest))) |>.trans
          (.next rfl (.next rfl (.next dispatched .refl)))⟩

end LendingConfig.SpokeInit

#audit_soroban_theorem LendingConfig.SpokeInit.default_curve_accepted
#audit_soroban_theorem LendingConfig.SpokeInit.loaded_add_spoke_enters_setter

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingConfig.SpokeInit.checked artifact.core do
    throw (IO.userError "Controller add_spoke defaults or setter call differ from the checked release")
  IO.println "Controller add_spoke initializes defaults and enters f250."
