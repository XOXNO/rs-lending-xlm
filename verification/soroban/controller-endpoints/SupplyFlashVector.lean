import SupplyFlashSymbol

namespace LendingController.SupplyFlashVector

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame

/-- The Wasm vector helper allocates the singleton temporary key from the
    decoded symbol handle in guest memory. The source handle is retained. -/
theorem singleton_symbol_vector_from_memory (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (start : BitVec 32) (word : Word) (symbolBytes : ByteArray)
    (room : state.objects.size < 2^31)
    (words : GuestValueMemory.readWords memory start.toNat 1 = .ok [word])
    (symbol : GuestInt256.decode state.objects word = .ok (.symbol symbolBytes)) :
    let args := #[SorobanLean.Wasm.Value.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)]
    let handle := GuestObjects.reference state.objects.size 75
    let entry : GuestObjects.VectorEntry := ⟨.symbol symbolBytes, some word⟩
    let objects := state.objects.push (.vector [entry])
    GuestLedger.invoke ctx (PauseKeyVector.vectorImport 1) args memory state =
      ⟨.ok (some (.i64 handle)), memory, {state with objects}⟩ ∧
    GuestInt256.decode objects handle = .ok (.vector [.symbol symbolBytes]) := by
  intro args handle entry objects
  have entries : GuestVector.readFromMemory state.objects memory start.toNat (1#32).toNat =
      .ok [entry] := by
    simp [GuestVector.readFromMemory, words, GuestVector.readEntry, entry, symbol,
      Bind.bind, Except.bind, Except.mapError, Pure.pure]
    rfl
  have reply : GuestVector.invoke (PauseKeyVector.vectorImport 1) args memory state.objects =
      ⟨.ok (some (.i64 handle)), memory, objects⟩ :=
    GuestVector.new_from_memory_wire _ _ _ _ _ entries room
  have routed : GuestLedger.route (PauseKeyVector.vectorImport 1) = some .vector := rfl
  constructor
  · simp only [GuestLedger.invoke, routed, reply]
  · have lookup := GuestObjects.alloc_lookup state.objects (.vector [entry]) room
    change GuestObjects.lookup objects handle = .ok (.vector [entry]) at lookup
    unfold GuestInt256.decode
    rw [show Value.rawTag handle = 75 from GuestObjects.rawTag_reference _ _]
    change (GuestObjects.readVector objects handle).map RuntimeVal.vector = .ok (.vector [.symbol symbolBytes])
    unfold GuestObjects.readVector GuestObjects.vectorEntries
    rw [lookup]
    rfl

theorem flash_key_vector_from_memory (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (start : BitVec 32) (word : Word)
    (room : state.objects.size < 2^31)
    (words : GuestValueMemory.readWords memory start.toNat 1 = .ok [word])
    (symbol : GuestInt256.decode state.objects word = .ok (.symbol SupplyFlashSymbol.label)) :
    let args := #[SorobanLean.Wasm.Value.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)]
    let handle := GuestObjects.reference state.objects.size 75
    let entry : GuestObjects.VectorEntry := ⟨.symbol SupplyFlashSymbol.label, some word⟩
    let objects := state.objects.push (.vector [entry])
    GuestLedger.invoke ctx (PauseKeyVector.vectorImport 1) args memory state =
      ⟨.ok (some (.i64 handle)), memory, {state with objects}⟩ ∧
    GuestInt256.decode objects handle = .ok SupplyFlashSymbol.key :=
  singleton_symbol_vector_from_memory ctx state memory start word SupplyFlashSymbol.label room words symbol

private def vectorWord (localIndex : Nat) : List Instr :=
  [.localGet localIndex, .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or)]

private def vectorBody : List Instr := vectorWord 0 ++ vectorWord 1 ++ [.call 39]

private def vectorType : FuncType := ⟨#[.i32, .i32], some .i64⟩

def controllerFlashVectorChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 95 ∧ (VM.functionType wasm 95).toOption = some vectorType) &&
  (wasm.functions[95 - wasm.imports.size]?).any fun fn =>
    fn.locals.isEmpty && PauseSymbol.codeMatches 64 vectorBody fn.body

theorem checked_vector_helper {wasm : Module} (checked : controllerFlashVectorChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 95 ∧ VM.functionType wasm 95 = .ok vectorType ∧
      wasm.functions[95 - wasm.imports.size]? = some fn ∧ fn.locals = #[] ∧ fn.body = vectorBody := by
  obtain ⟨abi, code⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have ty : VM.functionType wasm 95 = .ok vectorType := by
    cases actual : VM.functionType wasm 95 <;> simp_all [Except.toOption]
  cases found : wasm.functions[95 - wasm.imports.size]? with
  | none => simp [found] at code
  | some fn =>
    have accepted : (fn.locals.isEmpty && PauseSymbol.codeMatches 64 vectorBody fn.body) = true := by
      simpa [found] using code
    obtain ⟨loc, body⟩ := Bool.and_eq_true_iff.mp accepted
    exact ⟨fn, defined, ty, rfl, Array.isEmpty_iff.mp loc, PauseSymbol.code_matches body⟩

def vectorEntryState (state : VM.State σ) (start : BitVec 32) : VM.State σ :=
  {state with frame := {result := some .i64, locals := #[.i32 start, .i32 1], code := vectorBody}}

/-- The entire checked f95 frame passes the word through the linked v/g
    import and returns its exact fresh vector handle to the saved caller. -/
theorem loaded_singleton_symbol_vector_returns {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashVectorChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (start : BitVec 32) (word : Word) (symbolBytes : ByteArray)
    (room : state.host.objects.size < 2^31)
    (words : GuestValueMemory.readWords state.inst.memory start.toNat 1 = .ok [word])
    (symbol : GuestInt256.decode state.host.objects word = .ok (.symbol symbolBytes))
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let handle := GuestObjects.reference state.host.objects.size 75
    let objects := state.host.objects.push (.vector [⟨.symbol symbolBytes, some word⟩])
    GuestInt256.decode objects handle = .ok (.vector [.symbol symbolBytes]) ∧
    VM.Advances (VM.step artifact.core callback limits) (vectorEntryState state start)
      {state with
        «host» := {state.host with objects}
        frame := {caller with stack := .i64 handle :: caller.stack}
        callers} := by
  intro callback handle objects
  let args := #[SorobanLean.Wasm.Value.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)]
  let vectorImport := PauseKeyVector.vectorImport 1
  have routed : callback vectorImport args state.inst.memory state.host =
      GuestLedger.invoke ctx vectorImport args state.inst.memory state.host :=
    LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested vectorImport args
      state.inst.memory state.host memoryVisible rfl rfl (.inl (by decide)) rfl
      (by cases state.host.signedAuthorization <;> rfl)
  obtain ⟨reply, decoded⟩ := singleton_symbol_vector_from_memory ctx state.host state.inst.memory start word symbolBytes room words symbol
  let next := {state.host with objects}
  let before := vectorEntryState state start
  obtain ⟨rest, shape, advanced⟩ :=
    BalanceRequest.loaded_vector_reply artifact balance imported callback limits before next start 1 handle
      (routed.trans reply)
  obtain ⟨fn, defined, _, found, _, body⟩ := checked_vector_helper checked
  change (if 95 < artifact.core.imports.size then none else
      (artifact.core.functions[95 - artifact.core.imports.size]?).map (·.body)) =
      some (vectorBody ++ rest) at shape
  have actual : fn.body = vectorBody ++ rest := by
    rwa [ite_eq_right (Nat.not_lt.mpr defined), found, Option.map_some, Option.some.injEq] at shape
  rw [body] at actual
  have restEmpty : rest = [] := by
    have length := congrArg List.length actual
    simp only [List.length_append] at length
    exact List.length_eq_zero_iff.mp (by omega)
  subst rest
  let after := frame {before with «host» := next} #[.i32 start, .i32 1] [] [.i64 handle]
  have prepared : VM.Advances (VM.step artifact.core callback limits) before after := advanced
  have ended := VM.end_function_step artifact.core callback limits after rfl
  refine ⟨decoded, prepared.trans (.next ?_ .refl)⟩
  simpa [after, ReceiptSubtraction.frame, before, vectorEntryState, saved, SorobanLean.Wasm.Value.type] using ended

theorem loaded_flash_vector_returns {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashVectorChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (start : BitVec 32) (word : Word)
    (room : state.host.objects.size < 2^31)
    (words : GuestValueMemory.readWords state.inst.memory start.toNat 1 = .ok [word])
    (symbol : GuestInt256.decode state.host.objects word = .ok (.symbol SupplyFlashSymbol.label))
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let handle := GuestObjects.reference state.host.objects.size 75
    let objects := state.host.objects.push (.vector [⟨.symbol SupplyFlashSymbol.label, some word⟩])
    GuestInt256.decode objects handle = .ok SupplyFlashSymbol.key ∧
    VM.Advances (VM.step artifact.core callback limits) (vectorEntryState state start)
      {state with
        «host» := {state.host with objects}
        frame := {caller with stack := .i64 handle :: caller.stack}
        callers} :=
  loaded_singleton_symbol_vector_returns artifact checked balance imported memoryVisible ctx nested limits state start
    word SupplyFlashSymbol.label room words symbol caller callers saved

end LendingController.SupplyFlashVector

#audit_soroban_theorem LendingController.SupplyFlashVector.flash_key_vector_from_memory
#audit_soroban_theorem LendingController.SupplyFlashVector.loaded_flash_vector_returns

#audit_soroban_theorem LendingController.SupplyFlashVector.singleton_symbol_vector_from_memory
#audit_soroban_theorem LendingController.SupplyFlashVector.loaded_singleton_symbol_vector_returns
