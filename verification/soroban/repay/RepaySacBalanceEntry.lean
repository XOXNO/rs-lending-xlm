import RepaySacCalls
import PauseKeyBuilder

namespace LendingRepay.SacCalls

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open LendingController.PauseKeyBuilder (alloc16 release16 atGlobal functionChecked checked_function alloc_stack)

private abbrev frame := @ReceiptSubtraction.frame

private def balanceType : FuncType := ⟨#[.i32, .i64, .i64], none⟩
private def balanceLocals : Array (Nat × ValType) := #[(1, .i32)]
private def vectorType : FuncType := ⟨#[.i32, .i32], some .i64⟩
private def vectorCode : List Instr :=
  [.localGet 0, .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or),
    .localGet 1, .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or), .call 39]
def balanceResume : List Instr := .call 225 :: release16 3
private def balanceOperands : List Instr :=
  [.localGet 0, .localGet 1, .const (.i64 BalanceRequest.balanceSymbol),
    .localGet 3, .const (.i32 8), .numeric (.bin .i32 .add), .const (.i32 1)]
private def storeRecipient : List Instr :=
  [.localGet 3, .localGet 2, .memory (.store .i64 8 3 8)]
private def balanceBody : List Instr :=
  alloc16 3 ++ storeRecipient ++ balanceOperands ++ .call 95 :: balanceResume

def balanceEntryChecked (wasm : Module) : Bool :=
  functionChecked wasm 76 balanceType balanceLocals balanceBody &&
    functionChecked wasm 95 vectorType #[] vectorCode &&
    (wasm.globals[0]?).any (fun decl => decl.mutable && decide (decl.init.type = .i32))

def vectorEntry (state : VM.State σ) (input : ReceiptSubtraction.Input)
    (pointer : BitVec 32) (memory : MemoryState) (rest : List Instr) : VM.State σ :=
  { atGlobal state (pointer - 16) with
    inst := {(atGlobal state (pointer - 16)).inst with memory := some memory}
    frame := {result := some .i64, locals := #[.i32 (pointer - 16 + 8), .i32 1], code := vectorCode}
    callers := {
      result := none
      locals := #[.i32 input.balancePtr, .i64 input.token, .i64 input.pool, .i32 (pointer - 16)]
      code := balanceResume
      stack := [.i64 BalanceRequest.balanceSymbol, .i64 input.token, .i32 input.balancePtr]
    } :: (frame state input.locals rest).frame :: state.callers }

set_option maxHeartbeats 400000 in
/-- Starting at either f213 balance call, execute f76's real call entry,
stack allocation and store, then enter f95 with the exact singleton input. -/
theorem loaded_repay_balance_enters_singleton_vector {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28) (check : balanceEntryChecked controller.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (input : ReceiptSubtraction.Input) (rest : List Instr) (pointer : BitVec 32) (memory : MemoryState)
    (pointerValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory)
    (bounds : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (noWrap : (pointer - 16).toNat + 16 < 2^32)
    (room : 4 ≤ limits.locals) :
    ∃ written,
      VM.Advances (VM.step controller.core callback limits)
        (frame state input.locals (.call 76 :: rest) [.i64 input.pool, .i64 input.token, .i32 input.balancePtr])
        (vectorEntry state input pointer written rest) ∧
      written.bytes.size = memory.bytes.size ∧
      GuestValueMemory.readWords (some written) (pointer - 16 + 8).toNat 1 = .ok [input.pool] := by
  obtain ⟨⟨balance, vector⟩, global⟩ := by
    simpa only [balanceEntryChecked, Bool.and_eq_true] using check
  obtain ⟨bf, bDefined, bTy, bFound, bLocals, bBody⟩ := checked_function balance
  obtain ⟨vf, vDefined, vTy, vFound, vLocals, vBody⟩ := checked_function vector
  obtain ⟨decl, gFound, mutable, typed⟩ :
      ∃ decl, controller.core.globals[0]? = some decl ∧ decl.mutable = true ∧ decl.init.type = .i32 := by
    cases found : controller.core.globals[0]? with
    | none => simp [found] at global
    | some decl =>
      have accepted : decl.mutable = true ∧ decl.init.type = .i32 := by
        simpa only [found, Option.any_some, Bool.and_eq_true, decide_eq_true_eq] using global
      exact ⟨decl, rfl, accepted⟩
  let step := VM.step controller.core callback limits
  let scratch := pointer - 16
  let suspended := (frame state input.locals rest).frame :: state.callers
  let locals := #[SorobanLean.Wasm.Value.i32 input.balancePtr, .i64 input.token, .i64 input.pool, .i32 scratch]
  let entry : VM.State σ := {state with
    frame := {
      result := none
      locals := #[.i32 input.balancePtr, .i64 input.token, .i64 input.pool, .i32 0], code := balanceBody}
    callers := suspended}
  let before := frame state input.locals [] [.i64 input.pool, .i64 input.token, .i32 input.balancePtr]
  have called : step (frame before input.locals (.call 76 :: rest) before.frame.stack) = .next entry := by
    have advanced := VM.call_defined_step controller.core callback limits before rest 76 balanceType bf
      bDefined bFound bTy
    rw [bLocals, bBody] at advanced
    have enough : ¬ limits.locals < 4 := by omega
    simpa [step, before, entry, suspended, ReceiptSubtraction.frame, balanceType, balanceLocals,
      SorobanLean.Wasm.Value.type, ValType.zero, enough] using advanced
  let storeTail := balanceOperands ++ .call 95 :: balanceResume
  let allocated := frame (atGlobal entry scratch) locals (storeRecipient ++ storeTail)
  have alloc : VM.Advances step entry allocated :=
    alloc_stack controller.core callback limits entry 3 pointer 0 (storeRecipient ++ storeTail)
      decl gFound mutable typed pointerValue rfl
  let address := scratch.toNat + 8
  let poolBytes := Memory.disassembleLE input.pool.toNat 8
  let written : MemoryState := {memory with bytes := Memory.writeBytes memory.bytes address poolBytes}
  have fits : address + 8 ≤ memory.bytes.size := by simpa only [address, scratch, Nat.add_assoc] using bounds
  have stored : Memory.store memory.bytes scratch 8 8 input.pool = .ok written.bytes := by
    simp [Memory.store, Memory.effectiveAddress, written, poolBytes, address, fits]
  let updated := {allocated with inst := {allocated.inst with memory := some written}}
  have storeStep : step (frame allocated locals (.memory (.store .i64 8 3 8) :: storeTail)
      [.i64 input.pool, .i32 scratch]) = .next (frame updated locals storeTail) := by
    have allocatedMemory : allocated.inst.memory = some memory := visible
    have exactStore := ReceiptSubtraction.step_store_i64 controller.core callback limits allocated
      memory scratch 8 input.pool written.bytes storeTail allocatedMemory stored
    simpa only [step, updated, allocated, ReceiptSubtraction.frame, written] using exactStore
  let args := [SorobanLean.Wasm.Value.i32 1, .i32 (scratch + 8), .i64 BalanceRequest.balanceSymbol,
    .i64 input.token, .i32 input.balancePtr]
  let vectorSite := frame updated locals (.call 95 :: balanceResume) args
  let atStore := frame allocated locals (.memory (.store .i64 8 3 8) :: storeTail)
    [.i64 input.pool, .i32 scratch]
  have pushes : VM.Advances step allocated atStore :=
    LendingController.PauseSymbol.steps_advance (count := 2) rfl
  have supplies : VM.Advances step (frame updated locals storeTail) vectorSite :=
    LendingController.PauseSymbol.steps_advance (count := 7) rfl
  have stores : VM.Advances step allocated vectorSite :=
    pushes.trans (.next storeStep supplies)
  have vectorCall : step vectorSite = .next (vectorEntry state input pointer written rest) := by
    have advanced := VM.call_defined_step controller.core callback limits vectorSite balanceResume 95
      vectorType vf vDefined vFound vTy
    rw [vLocals, vBody] at advanced
    have enough : ¬ limits.locals < 2 := by omega
    simpa [step, vectorSite, updated, allocated, locals, args, vectorEntry, entry, scratch, suspended, atGlobal,
      ReceiptSubtraction.frame, vectorType, SorobanLean.Wasm.Value.type, ValType.zero, enough] using advanced
  refine ⟨written, .next called (alloc.trans (stores.trans (.next vectorCall .refl))),
    (Memory.store_spec stored).1, ?_⟩
  have scratchNoWrap : scratch.toNat + 16 < 2^32 := noWrap
  have start : (scratch + 8).toNat = address := by
    rw [BitVec.toNat_add]
    change (scratch.toNat + 8) % 2^32 = scratch.toNat + 8
    exact Nat.mod_eq_of_lt (Nat.lt_trans (Nat.add_lt_add_left (by decide : 8 < 16) _) scratchNoWrap)
  change GuestValueMemory.readWords (some written) (scratch + 8).toNat 1 = .ok [input.pool]
  rw [start]
  have valid : address + 8 < 2^32 := by
    simpa only [address, Nat.add_assoc] using scratchNoWrap
  have within : address + 8 ≤ written.bytes.size := by
    simpa [written, Memory.writeBytes_size] using fits
  have range : GuestValueMemory.checkRange (some written) address 1 = .ok written := by
    simp [GuestValueMemory.checkRange, Nat.not_le_of_lt valid, Nat.not_lt_of_ge within]
  have readBack : Memory.readBytes written.bytes address 8 = poolBytes := by
    unfold written
    apply Memory.readBytes_writeBytes
    simpa [poolBytes] using fits
  unfold GuestValueMemory.readWords
  rw [range]
  change Except.ok [BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written.bytes address 8))] = _
  rw [readBack, Memory.assemble_disassemble]
  simp only [show (256 : Nat)^8 = 2^64 from rfl, Nat.mod_eq_of_lt input.pool.isLt,
    BitVec.ofNat_toNat, BitVec.setWidth_eq]

def vectorReturned (state : VM.State GuestLedger.State) (input : ReceiptSubtraction.Input)
    (pointer : BitVec 32) (memory : MemoryState) (rest : List Instr)
    (objects : GuestObjects.Table) (wire : Word) : VM.State GuestLedger.State :=
  let entered := vectorEntry state input pointer memory rest
  { entered with
    «host» := {state.host with objects}
    frame := {
      result := none
      locals := #[.i32 input.balancePtr, .i64 input.token, .i64 input.pool, .i32 (pointer - 16)]
      code := balanceResume
      stack := [.i64 wire, .i64 BalanceRequest.balanceSymbol, .i64 input.token, .i32 input.balancePtr]
    }
    callers := (frame state input.locals rest).frame :: state.callers }

/-- The first balance's actual f76 caller runs f95, allocates the vector in
the linked host, and suspends at f225 with a verified typed native request. -/
theorem loaded_repay_balance_returns_singleton_vector {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28) (check : balanceEntryChecked controller.core = true)
    (helperCheck : BalanceRequest.controllerBalanceRequestsChecked controller.core = true)
    (importCheck : BalanceRequest.controllerBalanceVectorImportChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (input : ReceiptSubtraction.Input) (rest : List Instr)
    (pointer : BitVec 32) (memory : MemoryState)
    (pointerValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory)
    (bounds : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (noWrap : (pointer - 16).toNat + 16 < 2^32)
    (room : 4 ≤ limits.locals) (token pool : Auth.ContractId) (tokenIndex : Nat)
    (tokenPresent : state.host.objects[tokenIndex]? = some (.contractAddress token))
    (tokenWord : input.token = GuestObjects.reference tokenIndex 77)
    (decodedPool : GuestInt256.decode state.host.objects input.pool = .ok (.contractAddress pool))
    (objectRoom : state.host.objects.size < 2^31) :
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    ∃ written vectorWire objects,
      VM.Advances (VM.step controller.core callback limits)
        (frame state input.locals (.call 76 :: rest) [.i64 input.pool, .i64 input.token, .i32 input.balancePtr])
        (vectorReturned state input pointer written rest objects vectorWire) ∧
      written.bytes.size = memory.bytes.size ∧
      objects.size = state.host.objects.size + 1 ∧
      GuestCall.decodeRequest objects
        [.i64 input.token, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire] =
          .ok (BalanceRequest.balanceRequest token pool) := by
  intro callback
  obtain ⟨written, entered, sameSize, readPool⟩ :=
    loaded_repay_balance_enters_singleton_vector controller check callback limits state input rest
      pointer memory pointerValue visible bounds noWrap room
  let vectorState := vectorEntry state input pointer written rest
  let start := pointer - 16 + 8
  obtain ⟨vectorWire, objects, baseReply, request⟩ := BalanceRequest.balance_vector_decodes_request
    ctx state.host (some written) 1 start token pool tokenIndex input.pool
    tokenPresent decodedPool objectRoom readPool
  let argv : Array SorobanLean.Wasm.Value := #[.i64 (SorobanLean.Host.Value.fromU32 start),
    .i64 (SorobanLean.Host.Value.fromU32 1)]
  have unsigned : state.host.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.host.objects BalanceRequest.vectorImport argv) = none := by
    cases state.host.signedAuthorization <;> rfl
  have reply := (LinkedLedger.contractFrameHost_ledger 28 controller.core ctx nested
    BalanceRequest.vectorImport argv (some written) state.host memoryExported
    (by decide) (by decide) (.inl (by decide)) (by decide) unsigned).trans baseReply
  obtain ⟨suffix, code, trace⟩ := BalanceRequest.loaded_vector_reply controller helperCheck importCheck
    callback limits vectorState {state.host with objects} start 1 vectorWire reply
  obtain ⟨_, definition, _, found, _, body⟩ :=
    checked_function (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp check).1).2
  change controller.core.functions[95 - controller.core.imports.size]? = some _ at found
  change (if 95 < controller.core.imports.size then none else
      controller.core.functions[95 - controller.core.imports.size]?.map (·.body)) = _ at code
  rw [ite_eq_right (Nat.not_lt.mpr definition), found] at code
  simp only [Option.map_some, body, Option.some.injEq] at code
  have empty : suffix = [] := by
    have len := congrArg List.length code
    simp only [List.length_append, List.length_cons] at len
    change 13 = 12 + (suffix.length + 1) at len
    exact List.length_eq_zero_iff.mp (by omega)
  subst suffix
  have built : VM.Advances (VM.step controller.core callback limits) vectorState
      (frame {vectorState with «host» := {state.host with objects}}
        #[.i32 start, .i32 1] [] [.i64 vectorWire]) := trace
  let vectorDone := frame {vectorState with «host» := {state.host with objects}}
    #[.i32 start, .i32 1] [] [.i64 vectorWire]
  have returned : VM.step controller.core callback limits vectorDone =
      .next (vectorReturned state input pointer written rest objects vectorWire) := by
    have finished := VM.end_function_step controller.core callback limits vectorDone rfl
    simpa [vectorDone, vectorState, vectorEntry, vectorReturned, ReceiptSubtraction.frame,
      SorobanLean.Wasm.Value.type] using finished
  change GuestValueMemory.readWords (some written) start.toNat 1 = .ok [input.pool] at readPool
  have contents : GuestVector.readFromMemory state.host.objects (some written) start.toNat (1#32).toNat =
      .ok [⟨.contractAddress pool, some input.pool⟩] := by
    simp [GuestVector.readFromMemory, readPool, GuestVector.readEntry, decodedPool, Bind.bind,
      Except.bind, Except.mapError, Pure.pure, Except.pure]
  have exactAlloc := GuestVector.new_from_memory_wire state.host.objects (some written) start 1 _ contents objectRoom
  change GuestVector.invoke BalanceRequest.vectorImport argv (some written) state.host.objects = _ at exactAlloc
  let expected := state.host.objects.push (.vector [⟨.contractAddress pool, some input.pool⟩])
  have allocated : GuestLedger.invoke ctx BalanceRequest.vectorImport argv (some written) state.host =
      ⟨.ok (some (.i64 (GuestObjects.reference state.host.objects.size 75))), some written,
        {state.host with objects := expected}⟩ := by
    simp only [GuestLedger.invoke, show GuestLedger.route BalanceRequest.vectorImport = some .vector from rfl,
      exactAlloc, expected]
  have actual := congrArg VM.HostReply.state (baseReply.symm.trans allocated)
  have size := congrArg (fun (live : GuestLedger.State) => live.objects.size) actual
  exact ⟨written, vectorWire, objects, entered.trans (built.trans (.next returned .refl)),
    sameSize, by simpa [expected] using size, by rw [tokenWord]; exact request⟩

end LendingRepay.SacCalls

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_balance_enters_singleton_vector

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_balance_returns_singleton_vector
