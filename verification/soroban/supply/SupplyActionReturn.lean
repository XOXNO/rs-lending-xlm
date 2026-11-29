import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import SupplyActionMap

namespace LendingSupply.SupplyActionReturn

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame

private def store64 (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)
private def load64 (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)

abbrev actionBlockEnd : List Instr := SupplyActionMap.actionResultWrites

def serializerEnd : List Instr :=
  [.localGet 0, .localGet 4, store64 0, .localGet 2, .const (.i32 32),
    .numeric (.bin .i32 .add), .globalSet 0]

def copyAction : List Instr :=
  [.localGet 5, load64 336, .const (.i64 1), .numeric (.rel .i64 .eq), .brIf 2,
    .localGet 5, .localGet 5, load64 344, store64 328]

private def exactOps (expected actual : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix expected actual && decide (expected.length = actual.length)

def serializerEnds : List Instr → Bool
  | .block none body :: tail =>
    ReceiptSubtraction.checksPrefix [.call 138, store64 8, .const (.i64 0), .localSet 4]
      (body.drop (body.length - 4)) && exactOps serializerEnd tail
  | _ => false

private def hasCallerSite (expected : List Instr) : Nat → List Instr → Bool
  | 0, _ => false
  | depth + 1, body =>
    (List.range body.length).any (fun offset => ReceiptSubtraction.checksPrefix expected (body.drop offset)) ||
    body.any (fun instr => match instr with
      | .block _ code | .loop _ code => hasCallerSite expected depth code
      | .ite _ first second => hasCallerSite expected depth first || hasCallerSite expected depth second
      | _ => false)

/-- Check the deposit helper's result copy and the specified continuation together. -/
def controllerSupplyCallerContinuationChecked (wasm : Module) (continuation : List Instr) : Bool :=
  (wasm.functions[275 - wasm.imports.size]?).any fun fn =>
    hasCallerSite (.call 277 :: copyAction ++ continuation) 12 fn.body

def controllerSupplyActionReturnChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 275 ∧ (VM.functionType wasm 277).toOption = some ⟨#[.i32, .i32], none⟩) &&
    (wasm.globals[0]?).any (fun decl => decl.mutable && decide (decl.init.type = .i32)) &&
    (wasm.functions[277 - wasm.imports.size]?).any (fun fn => serializerEnds (fn.body.drop 16)) &&
    controllerSupplyCallerContinuationChecked wasm [.localGet 12, .const (.i32 20228)]

private theorem checked_global {wasm : Module} (checked : controllerSupplyActionReturnChecked wasm = true) :
    ∃ global, wasm.globals[0]? = some global ∧ global.mutable = true ∧ global.init.type = .i32 := by
  have accepted := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp
    (Bool.and_eq_true_iff.mp checked).1).1).2
  cases found : wasm.globals[0]? with
  | none => simp [found] at accepted
  | some global =>
    have shape : global.mutable = true ∧ decide (global.init.type = .i32) = true := by
      simpa only [found, Option.any_some, Bool.and_eq_true] using accepted
    exact ⟨global, rfl, shape.1, of_decide_eq_true shape.2⟩

private theorem store_fits (memory : Memory.LinearMemory) (pointer offset : BitVec 32) (word : Word)
    (fits : Memory.effectiveAddress pointer offset + 8 ≤ memory.size) :
    ∃ written, Memory.store memory pointer offset 8 word = .ok written := by
  unfold Memory.store
  rw [ite_eq_left fits]
  exact ⟨_, rfl⟩

private theorem finish_writes
    (memory : MemoryState) (base : BitVec 32) (wire : Word)
    (bounds : base.toNat + 352 ≤ memory.bytes.size) (noWrap : base.toNat + 352 < 2^32) :
    ∃ withMap withStatus, Memory.store memory.bytes (base + 336) 8 8 wire = .ok withMap ∧
      Memory.store withMap (base + 336) 0 8 (0#64) = .ok withStatus ∧
      Memory.loadU 64 8 withStatus base 336 = .ok 0 ∧ Memory.loadU 64 8 withStatus base 344 = .ok wire ∧
      withStatus.size = memory.bytes.size ∧
      (∀ i, i < base.toNat + 328 → withStatus[i]? = memory.bytes[i]?) := by
  let out := base + 336
  have pointer : out.toNat = base.toNat + 336 := by
    change (base + 336).toNat = _
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change base.toNat + 336 < 2^32; omega)
  have fit : Memory.effectiveAddress out 8 + 8 ≤ memory.bytes.size := by
    simp [Memory.effectiveAddress, pointer]
    omega
  obtain ⟨withMap, mapStore⟩ := store_fits memory.bytes out 8 wire fit
  obtain ⟨mapSize, _, mapOutside⟩ := Memory.store_spec mapStore
  have statusFits : Memory.effectiveAddress out 0 + 8 ≤ withMap.size := by
    simp [Memory.effectiveAddress, pointer, mapSize]
    omega
  obtain ⟨withStatus, statusStore⟩ := store_fits withMap out 0 0 statusFits
  obtain ⟨statusSize, _, untouched⟩ := Memory.store_spec statusStore
  have originalMap := ReceiptSubtraction.load_matches_store out 8 wire fit mapStore
  have writtenStatus := ReceiptSubtraction.load_matches_store out 0 0 statusFits statusStore
  have mapAfter : Memory.loadU 64 8 withStatus out 8 = .ok wire := by
    rw [ReceiptSubtraction.load_of_equal_bytes withMap withStatus out 8
      (by rw [mapSize]; exact fit) (by rw [statusSize, mapSize]; exact fit)]
    · exact originalMap
    · intro index inside
      apply untouched
      right
      simp [Memory.effectiveAddress]
  have statusAddress : Memory.effectiveAddress out 0 = Memory.effectiveAddress base 336 := by
    simp [Memory.effectiveAddress, pointer]
  have mapAddress : Memory.effectiveAddress out 8 = Memory.effectiveAddress base 344 := by
    simp [Memory.effectiveAddress, pointer, Nat.add_assoc]
  refine ⟨withMap, withStatus, mapStore, statusStore,
    by simpa only [Memory.loadU, Memory.load, statusAddress] using writtenStatus,
    by simpa only [Memory.loadU, Memory.load, mapAddress] using mapAfter,
    statusSize.trans mapSize, ?_⟩
  intro index below
  exact (untouched index (.inl (by simp [Memory.effectiveAddress, pointer]; omega))).trans
    (mapOutside index (.inl (by simp [Memory.effectiveAddress, pointer]; omega)))

private theorem copied_word_is_readable
    (memory : MemoryState) (base : BitVec 32) (wire : Word)
    (bounds : base.toNat + 352 ≤ memory.bytes.size) (noWrap : base.toNat + 352 < 2^32) :
    ∃ written, Memory.store memory.bytes base 328 8 wire = .ok written ∧
      GuestValueMemory.readWords (some {memory with bytes := written}) (base + 328).toNat 1 = .ok [wire] := by
  have fit : Memory.effectiveAddress base 328 + 8 ≤ memory.bytes.size := by
    change base.toNat + 328 + 8 ≤ memory.bytes.size
    omega
  obtain ⟨written, stored⟩ := store_fits memory.bytes base 328 wire fit
  have loaded := ReceiptSubtraction.load_matches_store base 328 wire fit stored
  let start := base.toNat + 328
  have pointer : (base + 328).toNat = start := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change start < 2^32; omega)
  have finalSize := (Memory.store_spec stored).1
  have inMemory : start + 8 ≤ written.size := by omega
  have addressRange : start + 8 < 2^32 := by omega
  have usable : GuestValueMemory.checkRange (some {memory with bytes := written}) start 1 =
      .ok {memory with bytes := written} := by
    simp [GuestValueMemory.checkRange, Nat.not_le.mpr addressRange, Nat.not_lt.mpr inMemory]
  refine ⟨written, stored, ?_⟩
  rw [pointer]
  simp only [GuestValueMemory.readWords, usable, Bind.bind, Except.bind, Pure.pure, Except.pure]
  change Except.ok [BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written start 8))] = _
  have read : Memory.loadU 64 8 written base 328 =
      .ok (BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written start 8))) := by
    unfold Memory.loadU Memory.load
    change ((if start + 8 ≤ written.size then
      Except.ok (BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written start 8)))
      else Except.error Memory.Trap.outOfBounds).map (BitVec.setWidth 64)) = _
    rw [ite_eq_left inMemory]
    simp [Except.map]
  rw [read] at loaded
  rw [Except.ok.inj loaded]

private theorem returns_written_action
    (wasm : Module) (frameHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : controllerSupplyActionReturnChecked wasm = true)
    (state : VM.State σ) (caller : VM.Frame) (ancestors : List VM.Frame)
    (memory : MemoryState) (base scratch : BitVec 32) (wire : Word)
    (code : state.frame.code = actionBlockEnd)
    (stack : state.frame.stack = [.i64 wire, .i32 (base + 336)])
    (labels : state.frame.labels = [⟨.block, none, [], serializerEnd⟩])
    (result : state.frame.result = none)
    (callers : state.callers = caller :: ancestors)
    (outputLocal : state.frame.locals[0]? = some (.i32 (base + 336)))
    (scratchLocal : state.frame.locals[2]? = some (.i32 scratch))
    (statusLocal : state.frame.locals[4]? = some (.i64 1))
    (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 352 ≤ memory.bytes.size) (noWrap : base.toNat + 352 < 2^32) :
    ∃ written,
      Memory.loadU 64 8 written base 336 = .ok 0 ∧ Memory.loadU 64 8 written base 344 = .ok wire ∧
      written.size = memory.bytes.size ∧
      (∀ i, i < base.toNat + 328 → written[i]? = memory.bytes[i]?) ∧
      VM.Advances (VM.step wasm frameHost limits) state
        { state with
          frame := caller
          callers := ancestors
          inst := { state.inst with
            memory := some {memory with bytes := written}
            globals := state.inst.globals.setIfInBounds 0 (.i32 (scratch + 32)) } } := by
  let step := VM.step wasm frameHost limits
  let out := base + 336
  obtain ⟨withMap, written, mapStore, statusStore, statusRead, mapRead, writtenSize, below⟩ :=
    finish_writes memory base wire bounds noWrap
  let mapMemory : MemoryState := {memory with bytes := withMap}
  let outputMemory : MemoryState := {memory with bytes := written}
  let stateWithMap := {state with inst := {state.inst with memory := some mapMemory}}
  let locals := state.frame.locals
  let adjusted := locals.setIfInBounds 4 (.i64 0)
  let setStatus : List Instr := [.const (.i64 0), .localSet 4]
  have writesMap : step state = .next (frame stateWithMap locals setStatus) := by
    have write := ReceiptSubtraction.step_store_i64 wasm frameHost limits state
      memory out 8 wire withMap setStatus visible mapStore
    have shaped : frame state locals actionBlockEnd [.i64 wire, .i32 out] = state := by
      simp only [ReceiptSubtraction.frame, locals, out, ← code, ← stack]
    change step (frame state locals actionBlockEnd [.i64 wire, .i32 out]) =
      .next (frame stateWithMap locals setStatus) at write
    exact shaped ▸ write
  let statusReady := frame stateWithMap locals [.localSet 4] [.i64 0]
  let blockDone := frame stateWithMap adjusted []
  have setsSuccess : step statusReady = .next blockDone := by
    have assignment := VM.local_write_step wasm frameHost limits statusReady [] 4 false
    simpa [step, statusReady, blockDone, locals, adjusted, ReceiptSubtraction.frame,
      SorobanLean.Wasm.Value.type, statusLocal] using assignment
  let afterBlock := {stateWithMap with frame := {stateWithMap.frame with labels := []}}
  let resumed := frame afterBlock adjusted serializerEnd
  have closesBlock : step blockDone = .next resumed := by
    let block : VM.Label := ⟨.block, none, [], serializerEnd⟩
    have closed := VM.end_label_step wasm frameHost limits blockDone block [] (by
      simpa [blockDone, stateWithMap, ReceiptSubtraction.frame, block] using labels)
    simpa [step, blockDone, resumed, afterBlock, ReceiptSubtraction.frame, block] using closed
  let restoreStack : List Instr := [.localGet 2, .const (.i32 32), .numeric (.bin .i32 .add), .globalSet 0]
  let afterAddress : List Instr := .localGet 4 :: store64 0 :: restoreStack
  have outputStill : adjusted[0]? = some (.i32 out) := by
    dsimp only [adjusted]
    rw [Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 0)]
    exact outputLocal
  have scratchStill : adjusted[2]? = some (.i32 scratch) := by
    dsimp only [adjusted]
    rw [Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 2)]
    exact scratchLocal
  have foundStatus := Array.getElem?_eq_some_iff.mp statusLocal
  have success : adjusted[4]? = some (.i64 0) :=
    Array.getElem?_setIfInBounds_self_of_lt foundStatus.1
  have loadsOutput : step resumed = .next (frame afterBlock adjusted afterAddress [.i32 out]) := by
    have load := VM.local_get_step wasm frameHost limits (frame afterBlock adjusted []) afterAddress 0
    simpa [step, resumed, afterAddress, restoreStack, ReceiptSubtraction.frame, serializerEnd, outputStill] using load
  have loadsStatus : step (frame afterBlock adjusted afterAddress [.i32 out]) =
      .next (frame afterBlock adjusted (store64 0 :: restoreStack) [.i64 0, .i32 out]) := by
    have load := VM.local_get_step wasm frameHost limits
      (frame afterBlock adjusted [] [.i32 out]) (store64 0 :: restoreStack) 4
    simpa [step, afterAddress, ReceiptSubtraction.frame, success] using load
  let withOutput := {afterBlock with inst := {afterBlock.inst with memory := some outputMemory}}
  have writesStatus : step (frame afterBlock adjusted (store64 0 :: restoreStack) [.i64 0, .i32 out]) =
      .next (frame withOutput adjusted restoreStack) := by
    have stored := ReceiptSubtraction.step_store_i64 wasm frameHost limits
      (frame afterBlock adjusted []) mapMemory out 0 0 written restoreStack rfl statusStore
    exact stored
  let afterScratch : List Instr := [.const (.i32 32), .numeric (.bin .i32 .add), .globalSet 0]
  have loadsScratch : step (frame withOutput adjusted restoreStack) =
      .next (frame withOutput adjusted afterScratch [.i32 scratch]) := by
    have load := VM.local_get_step wasm frameHost limits (frame withOutput adjusted []) afterScratch 2
    simpa [step, ReceiptSubtraction.frame, restoreStack, afterScratch, scratchStill] using load
  let setGlobal := frame withOutput adjusted [.globalSet 0] [.i32 (scratch + 32)]
  let finalGlobals := state.inst.globals.setIfInBounds 0 (.i32 (scratch + 32))
  let afterRestore := {withOutput with inst := {withOutput.inst with globals := finalGlobals}}
  let childDone := frame afterRestore adjusted []
  have restoresGlobal : step setGlobal = .next childDone := by
    obtain ⟨global, declaration, mutable, type⟩ := checked_global checked
    have updated := VM.global_set_step wasm frameHost limits setGlobal [] 0
    have restoredType : (SorobanLean.Wasm.Value.i32 (scratch + 32#32)).type = .i32 := rfl
    simpa [step, setGlobal, childDone, afterRestore, finalGlobals, withOutput, afterBlock, stateWithMap,
      ReceiptSubtraction.frame, declaration, mutable, type, restoredType] using updated
  let returned := {state with
    frame := caller
    callers := ancestors
    inst := {state.inst with memory := some outputMemory, globals := finalGlobals}}
  have returns : step childDone = .next returned := by
    have ended := VM.end_function_step wasm frameHost limits childDone rfl
    simpa [step, childDone, afterRestore, withOutput, afterBlock, stateWithMap, returned,
      ReceiptSubtraction.frame, result, callers] using ended
  have finishes : VM.Advances step (frame withOutput adjusted restoreStack) returned :=
    .next loadsScratch (.next rfl (.next rfl (.next restoresGlobal (.next returns .refl))))
  exact ⟨written, statusRead, mapRead, writtenSize, below,
    .next writesMap (.next rfl (.next setsSuccess (.next closesBlock
      (.next loadsOutput (.next loadsStatus (.next writesStatus finishes))))))⟩

private theorem copies_action_after_return
    (wasm : Module) (frameHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (base : BitVec 32) (wire : Word)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (code : state.frame.code = copyAction ++ rest)
    (baseLocal : state.frame.locals[5]? = some (.i32 base))
    (status : Memory.loadU 64 8 memory.bytes base 336 = .ok 0)
    (action : Memory.loadU 64 8 memory.bytes base 344 = .ok wire)
    (bounds : base.toNat + 352 ≤ memory.bytes.size) (noWrap : base.toNat + 352 < 2^32) :
    ∃ written,
      GuestValueMemory.readWords (some {memory with bytes := written}) (base + 328).toNat 1 = .ok [wire] ∧
      written.size = memory.bytes.size ∧
      (∀ i, i < base.toNat + 328 → written[i]? = memory.bytes[i]?) ∧
      VM.Advances (VM.step wasm frameHost limits) state
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          state.frame.locals rest state.frame.stack) := by
  let step := VM.step wasm frameHost limits
  let locals := state.frame.locals
  let stack := state.frame.stack
  let copy :=
    [.localGet 5, .localGet 5, load64 344, store64 328] ++ rest
  let guard := [.const (.i64 1), .numeric (.rel .i64 .eq), .brIf 2] ++ copy
  let statusLoad := load64 336 :: guard
  have atStatus : step state = .next (frame state locals statusLoad (.i32 base :: stack)) := by
    have addr := VM.local_get_step wasm frameHost limits state statusLoad 5
    have shaped : .localGet 5 :: statusLoad = state.frame.code := code.symm
    have before : {state with frame := {state.frame with code := .localGet 5 :: statusLoad}} = state := by
      rw [shaped]
    simpa [step, ReceiptSubtraction.frame, locals, stack, baseLocal, before] using addr
  have checksStatus : step (frame state locals statusLoad (.i32 base :: stack)) =
      .next (frame state locals guard (.i64 0 :: stack)) :=
    ReceiptSubtraction.step_load_i64 wasm frameHost limits (frame state locals [] stack)
      memory base 336 0 stack guard visible status
  let readAction := load64 344 :: store64 328 :: rest
  have copyDestination : step (frame state locals copy stack) =
      .next (frame state locals (.localGet 5 :: readAction) (.i32 base :: stack)) := by
    have addr := VM.local_get_step wasm frameHost limits (frame state locals [] stack)
      (.localGet 5 :: readAction) 5
    simpa [step, ReceiptSubtraction.frame, copy, readAction, baseLocal, locals] using addr
  have copySource : step (frame state locals (.localGet 5 :: readAction) (.i32 base :: stack)) =
      .next (frame state locals readAction (.i32 base :: .i32 base :: stack)) := by
    have addr := VM.local_get_step wasm frameHost limits
      (frame state locals [] (.i32 base :: stack)) readAction 5
    simpa [step, ReceiptSubtraction.frame, baseLocal, locals] using addr
  have readsAction : step (frame state locals readAction (.i32 base :: .i32 base :: stack)) =
      .next (frame state locals (store64 328 :: rest) (.i64 wire :: .i32 base :: stack)) :=
    ReceiptSubtraction.step_load_i64 wasm frameHost limits (frame state locals [] stack)
      memory base 344 wire (.i32 base :: stack) (store64 328 :: rest) visible action
  obtain ⟨written, stored, read⟩ := copied_word_is_readable memory base wire bounds noWrap
  let copied := frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
    locals rest stack
  have storesCopy : step (frame state locals (store64 328 :: rest) (.i64 wire :: .i32 base :: stack)) =
      .next copied :=
    ReceiptSubtraction.step_store_i64_with_tail wasm frameHost limits (frame state locals [])
      memory base 328 wire written stack rest visible stored
  have copyRun : VM.Advances step (frame state locals copy stack) copied :=
    .next copyDestination (.next copySource (.next readsAction (.next storesCopy .refl)))
  obtain ⟨writtenSize, _, outside⟩ := Memory.store_spec stored
  have below (i : Nat) (before : i < base.toNat + 328) : written[i]? = memory.bytes[i]? :=
    outside i (.inl before)
  exact ⟨written, read, writtenSize, below,
    .next atStatus (.next checksStatus (.next rfl (.next rfl (.next rfl copyRun))))⟩

/-- Starting immediately after the checked action-map call, helper 277 writes
its success result and restores its stack pointer. The suspended helper 275
observes the zero status, takes the success continuation, and copies the
returned action handle to the singleton SupplyEntry input slot. -/
theorem loaded_action_return_and_copy {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerSupplyActionReturnChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : VM.Frame) (ancestors : List VM.Frame)
    (memory : MemoryState) (base scratch : BitVec 32) (wire : Word) (action : RuntimeVal)
    (rest : List Instr)
    (code : state.frame.code = actionBlockEnd)
    (stack : state.frame.stack = [.i64 wire, .i32 (base + 336)])
    (labels : state.frame.labels = [⟨.block, none, [], serializerEnd⟩])
    (result : state.frame.result = none)
    (callers : state.callers = caller :: ancestors)
    (parentCode : caller.code = copyAction ++ rest)
    (parentBase : caller.locals[5]? = some (.i32 base))
    (outputLocal : state.frame.locals[0]? = some (.i32 (base + 336)))
    (scratchLocal : state.frame.locals[2]? = some (.i32 scratch))
    (statusLocal : state.frame.locals[4]? = some (.i64 1))
    (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 352 ≤ memory.bytes.size) (noWrap : base.toNat + 352 < 2^32)
    (decoded : GuestInt256.decode state.host.objects wire = .ok action) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    ∃ written final,
      VM.Advances (VM.step controller.core frameHost limits) state final ∧
      final.frame = {caller with code := rest} ∧ final.callers = ancestors ∧ final.host = state.host ∧
      final.inst = {state.inst with
        memory := some {memory with bytes := written}
        globals := state.inst.globals.setIfInBounds 0 (.i32 (scratch + 32))} ∧
      GuestValueMemory.readWords final.inst.memory (base + 328).toNat 1 = .ok [wire] ∧
      written.size = memory.bytes.size ∧
      (∀ i, i < base.toNat + 328 → written[i]? = memory.bytes[i]?) ∧
      GuestInt256.decode final.host.objects wire = .ok action := by
  dsimp only
  let wasm := controller.core
  let frameHost := LinkedLedger.contractFrameHost protocol wasm ctx runChild
  obtain ⟨written, status, actionRead, writtenSize, returnBelow, returns⟩ :=
    returns_written_action wasm frameHost limits checked state caller ancestors memory base scratch wire code stack
      labels result callers outputLocal scratchLocal statusLocal visible bounds noWrap
  let replyMemory : MemoryState := {memory with bytes := written}
  let parent := {state with
    frame := caller
    callers := ancestors
    inst := {state.inst with
      memory := some replyMemory
      globals := state.inst.globals.setIfInBounds 0 (.i32 (scratch + 32))}}
  have writtenFits : base.toNat + 352 ≤ replyMemory.bytes.size := by simpa [replyMemory, writtenSize] using bounds
  obtain ⟨copied, readable, copiedSize, copyBelow, copy⟩ := copies_action_after_return wasm frameHost limits
    parent replyMemory base wire rest rfl parentCode parentBase status actionRead writtenFits noWrap
  let final := frame {parent with inst := {parent.inst with memory := some {replyMemory with bytes := copied}}}
    caller.locals rest caller.stack
  exact ⟨copied, final, returns.trans copy, rfl, rfl, rfl, rfl, readable, copiedSize.trans writtenSize,
    fun i below => (copyBelow i below).trans (returnBelow i below), decoded⟩

/-- Build the action map in the Controller serializer, return to the deposit
loop and leave that exact map at base + 328 for the SupplyEntry wrapper. The
serializer's ready frame and already assembled three field words are inputs. -/
theorem loaded_serialize_and_copy_supply_action {bytes : ByteArray}
    (controller : Contract.Loaded bytes protocol)
    (mapChecked : SupplyActionMap.controllerActionMapChecked controller.core = true)
    (siteChecked : SupplyActionMap.controllerActionMapSiteChecked controller.core = true)
    (returnChecked : controllerSupplyActionReturnChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : VM.Frame) (ancestors : List VM.Frame)
    (memory : MemoryState) (base scratch valuesAt : BitVec 32)
    (receipt : BitVec 128) (asset position : RuntimeVal) (amountWire assetWire positionWire : Word)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (labels : state.frame.labels = [⟨.block, none, [], serializerEnd⟩])
    (result : state.frame.result = none) (callers : state.callers = caller :: ancestors)
    (parentCode : caller.code = copyAction ++ rest) (parentBase : caller.locals[5]? = some (.i32 base))
    (outputLocal : state.frame.locals[0]? = some (.i32 (base + 336)))
    (scratchLocal : state.frame.locals[2]? = some (.i32 scratch))
    (valuesLocal : state.frame.locals[3]? = some (.i32 valuesAt))
    (statusLocal : state.frame.locals[4]? = some (.i64 1))
    (keys : SupplyActionMap.actionKeys memory)
    (loaded : GuestValueMemory.readWords (some memory) valuesAt.toNat 3 = .ok [amountWire, assetWire, positionWire])
    (amount : GuestInt256.decode state.host.objects amountWire = .ok (.int128 .signed receipt))
    (hub : GuestInt256.decode state.host.objects assetWire = .ok asset)
    (pos : GuestInt256.decode state.host.objects positionWire = .ok position)
    (amountRef : SupplyActionMap.validReference state.host.objects amountWire)
    (assetRef : SupplyActionMap.validReference state.host.objects assetWire)
    (positionRef : SupplyActionMap.validReference state.host.objects positionWire)
    (localRoom : 4 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31)
    (bounds : base.toNat + 352 ≤ memory.bytes.size) (noWrap : base.toNat + 352 < 2^32) :
    let frameHost := LinkedLedger.contractFrameHost protocol controller.core ctx runChild
    ∃ fn code index wire objects written final,
      controller.core.functions[277 - controller.core.imports.size]? = some fn ∧
      .block none code ∈ fn.body ∧
      VM.Advances (VM.step controller.core frameHost limits)
        (frame state state.frame.locals (code.drop index)) final ∧
      final.frame = {caller with code := rest} ∧ final.callers = ancestors ∧
      final.host = {state.host with objects} ∧
      SupplyActionMap.actionMapAllocation state.host.objects objects wire ∧
      final.inst.memory = some {memory with bytes := written} ∧
      GuestValueMemory.readWords final.inst.memory (base + 328).toNat 1 = .ok [wire] ∧
      written.size = memory.bytes.size ∧
      (∀ i, i < base.toNat + 328 → written[i]? = memory.bytes[i]?) ∧
      GuestInt256.decode final.host.objects wire = .ok (SupplyActionMap.poolActionValue receipt asset position) := by
  dsimp only
  obtain ⟨fn, code, index, wire, objects, found, contains, _, allocated, mapDecoded, serialized⟩ :=
    SupplyActionMap.loaded_action_map_at_serializer controller mapChecked siteChecked ctx runChild limits
      state memory (base + 336) valuesAt receipt asset position amountWire assetWire positionWire
      [] outputLocal valuesLocal visible keys loaded amount hub pos amountRef assetRef positionRef
      localRoom objectRoom
  let mapDone := frame {state with «host» := {state.host with objects}} state.frame.locals actionBlockEnd
    [.i64 wire, .i32 (base + 336)]
  obtain ⟨written, final, copied, callerFrame, remainingCallers, finalHost, finalInst, readable,
      writtenSize, below, decoded⟩ :=
    loaded_action_return_and_copy controller returnChecked ctx runChild limits mapDone caller ancestors memory
      base scratch wire (SupplyActionMap.poolActionValue receipt asset position) rest rfl rfl labels result
      callers parentCode parentBase outputLocal scratchLocal statusLocal visible bounds noWrap mapDecoded
  have finalMemory : final.inst.memory = some {memory with bytes := written} :=
    congrArg VM.Instance.memory finalInst
  exact ⟨fn, code, index, wire, objects, written, final, found, contains, serialized.trans copied,
    callerFrame, remainingCallers, finalHost, allocated, finalMemory, readable, writtenSize, below, decoded⟩

end LendingSupply.SupplyActionReturn

#audit_soroban_theorem LendingSupply.SupplyActionReturn.loaded_action_return_and_copy
#audit_soroban_theorem LendingSupply.SupplyActionReturn.loaded_serialize_and_copy_supply_action
