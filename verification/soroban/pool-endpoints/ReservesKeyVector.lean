import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingVerification.PoolReservesKeyVector

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev frame := @ReceiptSubtraction.frame

inductive KeyKind where
  | params
  | state

private def KeyKind.tag : KeyKind → ByteArray
  | .params => "Params".toUTF8
  | .state => "State".toUTF8

def KeyKind.symbolWire (kind : KeyKind) : BitVec 64 :=
  (SymbolCodec.encodeSmall kind.tag).toOption.getD 0

def KeyKind.key (kind : KeyKind) (market : RuntimeVal) : RuntimeVal :=
  .vector [.symbol kind.tag, market]

theorem key_admitted (kind : KeyKind) (market : RuntimeVal)
    (admissible : GuestLedger.admissibleStorageKey market = true) :
    GuestLedger.admissibleStorageKey (kind.key market) = true := by
  change (true && (GuestLedger.admissibleStorageKey market && true)) = true
  simp [admissible]

private def vectorImport : Import := ⟨"v", "g", 1⟩

private def vectorType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def vectorHelperType : FuncType := ⟨#[.i32, .i32], some .i64⟩

private def packLocal (index : Nat) : List Instr :=
  [.localGet index, .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or)]

private def vectorBody : List Instr := packLocal 0 ++ packLocal 1 ++ [.call 24]

private def defined (wasm : Module) (index : Nat) : Option Function :=
  if wasm.imports.size ≤ index then wasm.functions[index - wasm.imports.size]? else none

private def helperABI (wasm : Module) : Bool :=
  decide (24 < wasm.imports.size ∧ wasm.imports[24]? = some vectorImport ∧
    (VM.functionType wasm 24).toOption = some vectorType ∧
    (VM.functionType wasm 75).toOption = some vectorHelperType ∧
    wasm.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0) = true)

private def keyVectorLocated (wasm : Module) : Bool :=
  (defined wasm 44).any fun fn => fn.body.any fun
    | .block none code => code.any fun
      | .block none inner => inner.any fun
        | .call 75 => true
        | _ => false
      | _ => false
    | _ => false

def checked (wasm : Module) : Bool :=
  helperABI wasm && keyVectorLocated wasm &&
  (defined wasm 75).any (fun fn =>
    fn.locals.isEmpty && ReceiptSubtraction.checksPrefix vectorBody fn.body &&
      fn.body.length == vectorBody.length)

private theorem abi {wasm : Module} (shape : checked wasm = true) :
    24 < wasm.imports.size ∧ wasm.imports[24]? = some vectorImport ∧
    VM.functionType wasm 24 = .ok vectorType ∧
    VM.functionType wasm 75 = .ok vectorHelperType ∧
    (wasm.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0)) = true ∧
    wasm.imports.size ≤ 75 ∧
    ∃ fn, wasm.functions[75 - wasm.imports.size]? = some fn ∧ fn.locals = #[] ∧
      fn.body = vectorBody := by
  obtain ⟨guards, code⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨index, found, sig, helperSig, visible⟩ :=
    of_decide_eq_true (Bool.and_eq_true_iff.mp guards).1
  have importSig : VM.functionType wasm 24 = .ok vectorType := by
    cases actual : VM.functionType wasm 24 <;> simp_all [Except.toOption]
  have functionSig : VM.functionType wasm 75 = .ok vectorHelperType := by
    cases actual : VM.functionType wasm 75 <;> simp_all [Except.toOption]
  by_cases isDefined : wasm.imports.size ≤ 75
  · cases fn : wasm.functions[75 - wasm.imports.size]? with
    | none => simp [defined, isDefined, fn] at code
    | some f =>
      have shape : f.locals = #[] ∧ ReceiptSubtraction.checksPrefix vectorBody f.body = true ∧
          f.body.length = vectorBody.length := by
        simpa [defined, isDefined, fn, Bool.and_eq_true, and_assoc] using code
      obtain ⟨locals, bodyMatches, size⟩ := shape
      obtain ⟨rest, codeMatches⟩ := ReceiptSubtraction.checked_has_prefix bodyMatches
      have empty : rest.length = 0 := by
        rw [codeMatches, List.length_append] at size
        omega
      obtain rfl := List.length_eq_zero_iff.mp empty
      exact ⟨index, found, importSig, functionSig, visible, isDefined, f, rfl, locals,
        by simpa using codeMatches⟩
  · simp [defined, isDefined] at code

private theorem pack_exact (value : BitVec 32) :
    (value.setWidth 64 <<< 32) ||| 4 = Value.fromU32 value := by
  apply BitVec.eq_of_toNat_eq
  simp only [Value.fromU32, Value.packFields, Value.pack, Value.Tag.u32Val,
    BitVec.toNat_or, BitVec.toNat_shiftLeft, BitVec.toNat_setWidth, BitVec.toNat_append_eq_mul_add]
  have fits : value.toNat < 2^32 := value.isLt
  have shifted : value.toNat <<< 32 < 2^64 := by
    rw [Nat.shiftLeft_eq]
    omega
  rw [Nat.mod_eq_of_lt (by omega : value.toNat < 2^64), Nat.mod_eq_of_lt shifted]
  simp only [show (4 : BitVec 64).toNat = 4 from rfl, show (4 : BitVec 8).toNat = 4 from rfl,
    show (0 : BitVec 24).toNat = 0 from rfl, Nat.add_zero]
  rw [← Nat.shiftLeft_add_eq_or_of_lt (by decide : 4 < 2^32), Nat.shiftLeft_eq]
  omega

private theorem vector_reply (wasm : Module) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (state : GuestLedger.State) (memory : Option MemoryState)
    (kind : KeyKind) (market : RuntimeVal) (pointer : BitVec 32) (marketWire : BitVec 64)
    (visible : (wasm.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0)) = true)
    (marketDecoded : GuestInt256.decode state.objects marketWire = .ok market)
    (words : GuestValueMemory.readWords memory pointer.toNat 2 = .ok [kind.symbolWire, marketWire])
    (room : state.objects.size < 2^31) :
    ∃ wire objects,
      LinkedLedger.contractFrameHost 28 wasm ctx nested vectorImport
        #[.i64 (Value.fromU32 pointer), .i64 (Value.fromU32 2#32)] memory state =
        ⟨.ok (some (.i64 wire)), memory, { state with objects }⟩ ∧
      GuestInt256.decode objects wire = .ok (kind.key market) := by
  let entries : List GuestObjects.VectorEntry :=
    [⟨.symbol kind.tag, some kind.symbolWire⟩, ⟨market, some marketWire⟩]
  let object : GuestObjects.Object := .vector entries
  let objects := state.objects.push object
  let wire := GuestObjects.reference state.objects.size 75
  have symbolDecoded : GuestInt256.decode state.objects kind.symbolWire = .ok (.symbol kind.tag) := by
    cases kind <;> rfl
  have input : GuestVector.readFromMemory state.objects memory pointer.toNat (2#32).toNat =
      .ok entries := by
    simp [GuestVector.readFromMemory, words, GuestVector.readEntry, entries, symbolDecoded, marketDecoded,
      Bind.bind, Except.bind, Except.mapError, Pure.pure]
    rfl
  let args : Array SorobanLean.Wasm.Value := #[.i64 (Value.fromU32 pointer), .i64 (Value.fromU32 2#32)]
  have result : GuestVector.invoke vectorImport args memory state.objects =
      ⟨.ok (some (.i64 wire)), memory, objects⟩ :=
    GuestVector.new_from_memory_wire _ _ _ _ _ input room
  have route : GuestLedger.route vectorImport = some .vector := rfl
  have signedRequest : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects vectorImport args) = none := by
    cases state.signedAuthorization <;> rfl
  refine ⟨wire, objects, ?_, ?_⟩
  · rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ visible rfl rfl
      (.inl (by decide)) rfl signedRequest]
    change GuestLedger.invoke ctx vectorImport args memory state = _
    simp only [GuestLedger.invoke, route, result]
  · have found : GuestObjects.lookup objects wire = .ok object := by
      unfold wire
      rw [GuestObjects.lookup_reference _ _ _ room]
      simp [objects, object, GuestObjects.Object.tag]
    have tag : Value.rawTag wire = 75 := GuestObjects.rawTag_reference _ _
    unfold GuestInt256.decode
    rw [tag]
    change (GuestObjects.readVector objects wire).map RuntimeVal.vector = .ok (kind.key market)
    unfold GuestObjects.readVector GuestObjects.vectorEntries
    rw [found]
    rfl

/-- The loaded Pool key helper consumes the two typed words in Wasm memory.
Its return decodes to the Params or State vector and adds only the new
vector object. The enclosing frame constructs the symbol and market words. -/
theorem loaded_market_key_vector {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (kind : KeyKind)
    (market : RuntimeVal) (marketWire : BitVec 64) (tail : List SorobanLean.Wasm.Value)
    (rest : List Instr)
    (code : state.frame.code = .call 75 :: rest)
    (stack : state.frame.stack = .i32 2 :: .i32 pointer :: tail)
    (localRoom : 2 ≤ limits.locals)
    (marketDecoded : GuestInt256.decode state.host.objects marketWire = .ok market)
    (words : GuestValueMemory.readWords state.inst.memory pointer.toNat 2 = .ok [kind.symbolWire, marketWire])
    (objectRoom : state.host.objects.size < 2^31) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    ∃ wire objects,
      GuestInt256.decode objects wire = .ok (kind.key market) ∧
      VM.Advances (VM.step pool.core linkedHost limits) state
        (frame { state with «host» := { state.host with objects } }
          state.frame.locals rest (.i64 wire :: tail)) := by
  dsimp only
  let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
  let step := VM.step pool.core linkedHost limits
  let caller := (frame state state.frame.locals rest tail).frame
  let locals := #[SorobanLean.Wasm.Value.i32 pointer, .i32 2]
  let start : VM.State GuestLedger.State := { state with
    frame := { result := some .i64, locals, code := vectorBody }
    callers := caller :: state.callers }
  let before := frame state state.frame.locals (.call 75 :: rest) (.i32 2 :: .i32 pointer :: tail)
  obtain ⟨isImport, imported, importSig, helperSig, visible, isDefined, fn, found, fnLocals, fnBody⟩ := abi shape
  have enter : step before = .next start := by
    have h := VM.call_defined_step pool.core linkedHost limits before rest 75 vectorHelperType fn
      isDefined found helperSig
    have enough : ¬ 2 > limits.locals := Nat.not_lt.mpr localRoom
    simpa [step, before, start, caller, locals, ReceiptSubtraction.frame, vectorHelperType,
      fnLocals, fnBody, SorobanLean.Wasm.Value.type, enough] using h
  let atImport := frame start locals [.call 24] [.i64 (Value.fromU32 2#32), .i64 (Value.fromU32 pointer)]
  have pack : VM.Advances step start atImport := by
    unfold atImport
    rw [← pack_exact pointer, ← pack_exact (2#32)]
    exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
      (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))))))))
  obtain ⟨wire, objects, reply, decoded⟩ := vector_reply pool.core ctx nested state.host state.inst.memory
    kind market pointer marketWire visible marketDecoded words objectRoom
  let finished := frame { start with «host» := { state.host with objects } } locals [] [.i64 wire]
  have allocate : step atImport = .next finished := by
    have h := VM.call_import_step pool.core linkedHost limits atImport [] 24 vectorType vectorImport
      isImport imported importSig
    simpa [step, atImport, finished, start, locals, ReceiptSubtraction.frame, linkedHost,
      vectorType, SorobanLean.Wasm.Value.type, reply] using h
  have resume := VM.end_function_step pool.core linkedHost limits finished rfl
  have actual : before = state := by simp only [before, ReceiptSubtraction.frame, ← code, ← stack]
  refine ⟨wire, objects, decoded, ?_⟩
  apply actual ▸ VM.Advances.next enter (pack.trans (.next allocate (.next ?_ .refl)))
  simpa [step, finished, start, caller, ReceiptSubtraction.frame, SorobanLean.Wasm.Value.type] using resume

end LendingVerification.PoolReservesKeyVector

#audit_soroban_theorem LendingVerification.PoolReservesKeyVector.key_admitted
#audit_soroban_theorem LendingVerification.PoolReservesKeyVector.loaded_market_key_vector

open SorobanLean.Wasm in
def main : List String → IO Unit
  | [path] => do
    let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
      | throw (IO.userError "invalid Pool Wasm")
    unless LendingVerification.PoolReservesKeyVector.checked pool.core do
      throw (IO.userError "Pool reserve key-vector helper changed")
    IO.println "Pool reserve key vector helper, v.g import, and loaded call site match."
  | _ => throw (IO.userError "expected Pool Wasm path")
