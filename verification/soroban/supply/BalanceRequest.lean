import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import ReceiptSubtraction

namespace LendingSupply.BalanceRequest

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word

def balanceSymbol : Word := 696753673873934

def balanceRequest (token pool : Auth.ContractId) : GuestCall.Request :=
  ⟨token, "balance", [.contractAddress pool]⟩

private def argumentVector (pool : Auth.ContractId) (wire : Word) : GuestObjects.Object :=
  .vector [⟨.contractAddress pool, some wire⟩]

/-- Building the one-element argument vector in memory preserves the token
address and produces the exact request decoded by the call import. -/
theorem balance_vector_decodes_request (ctx : GuestLedger.Context)
    (state : GuestLedger.State) (memory : Option MemoryState) (typeIndex : Nat)
    (start : BitVec 32) (token pool : Auth.ContractId) (tokenIndex : Nat) (poolWire : Word)
    (tokenPresent : state.objects[tokenIndex]? = some (.contractAddress token))
    (decodedPool : GuestInt256.decode state.objects poolWire = .ok (.contractAddress pool))
    (room : state.objects.size < 2^31)
    (storedPool : GuestValueMemory.readWords memory start.toNat 1 = .ok [poolWire]) :
    ∃ vectorWire objects,
      GuestLedger.invoke ctx ⟨"v", "g", typeIndex⟩
        #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)] memory state =
          ⟨.ok (some (.i64 vectorWire)), memory, {state with objects}⟩ ∧
      GuestCall.decodeRequest objects
        [.i64 (GuestObjects.reference tokenIndex 77), .i64 balanceSymbol, .i64 vectorWire] =
          .ok (balanceRequest token pool) := by
  let vectorWire := GuestObjects.reference state.objects.size 75
  let objects := state.objects.push (argumentVector pool poolWire)
  have contents : GuestVector.readFromMemory state.objects memory start.toNat (1#32).toNat =
      .ok [⟨.contractAddress pool, some poolWire⟩] := by
    simp [GuestVector.readFromMemory, storedPool, GuestVector.readEntry, decodedPool,
      Bind.bind, Except.bind, Except.mapError, Pure.pure]
    rfl
  have argumentReply : GuestVector.invoke ⟨"v", "g", typeIndex⟩
      #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)] memory state.objects =
        ⟨.ok (some (.i64 vectorWire)), memory, objects⟩ :=
    GuestVector.new_from_memory_wire _ _ _ _ _ contents room
  have prior := Array.getElem?_eq_some_iff.mp tokenPresent
  have tokenRoom : tokenIndex < 2^31 := Nat.lt_trans prior.1 room
  have tokenStillPresent : objects[tokenIndex]? = some (.contractAddress token) := by
    exact (Array.getElem?_push_lt prior.1).trans (congrArg some prior.2)
  have findToken : GuestObjects.readAddress objects
      (GuestObjects.canonicalObjectWord (GuestObjects.reference tokenIndex 77)) =
        .ok (.contractAddress token) := by
    simp [GuestObjects.readAddress, GuestObjects.lookup_reference _ _ _ tokenRoom,
      tokenStillPresent, GuestObjects.Object.tag, Pure.pure, Except.pure]
  have findVector : GuestObjects.readVector objects (GuestObjects.canonicalObjectWord vectorWire) =
      .ok [.contractAddress pool] := by
    simp [vectorWire, GuestObjects.readVector, GuestObjects.vectorEntries, objects,
      GuestObjects.lookup_reference _ _ _ room, argumentVector, GuestObjects.Object.tag,
      Bind.bind, Except.bind, Except.map, Pure.pure, Except.pure]
  refine ⟨vectorWire, objects, ?_, ?_⟩
  · have route : GuestLedger.route ⟨"v", "g", typeIndex⟩ = some .vector := rfl
    simp only [GuestLedger.invoke, route, argumentReply]
  · exact GuestCall.decode_request _ _ _ _ _ _ "balance".toUTF8 _ findToken rfl (by decide) findVector


private def helperBody (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else (wasm.functions[index - wasm.imports.size]?).map (·.body)

private def vectorCode : List Instr :=
  [.localGet 0, .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or),
    .localGet 1, .numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or)]

private def loadVecArgs : List Instr :=
  [.localGet 4, .localGet 1, .localGet 2, .localGet 3]

private def scratchSetup (bytes : BitVec 32) (localIndex : Nat) : List Instr :=
  [.globalGet 0, .const (.i32 bytes), .numeric (.bin .i32 .sub), .localTee localIndex, .globalSet 0]

private def singletonVectorOperands : List Instr :=
  [.localGet 0, .localGet 1, .const (.i64 balanceSymbol), .localGet 3, .const (.i32 8),
    .numeric (.bin .i32 .add), .const (.i32 1)]

private def storeAndCall : List Instr :=
  [.localGet 3, .localGet 2, .memory (.store .i64 8 3 8)] ++
    singletonVectorOperands ++ [.call 95, .call 225]

def controllerBalanceRequestsChecked (wasm : Module) : Bool :=
  (helperBody wasm 76).any (ReceiptSubtraction.checksPrefix (scratchSetup 16 3 ++ storeAndCall)) &&
  (helperBody wasm 95).any (ReceiptSubtraction.checksPrefix (vectorCode ++ [.call 39])) &&
  (helperBody wasm 225).any
    (ReceiptSubtraction.checksPrefix (scratchSetup 32 4 ++ loadVecArgs ++ [.call 10])) &&
  (wasm.imports[39]?).any (fun element => element.moduleName == "v" && element.fieldName == "g")

private theorem body_prefix {wasm : Module} {index : Nat} {expected : List Instr}
    (checked : (helperBody wasm index).any (ReceiptSubtraction.checksPrefix expected) = true) :
    ∃ rest, helperBody wasm index = some (expected ++ rest) := by
  cases found : helperBody wasm index with
  | none => simp [found] at checked
  | some code =>
    have good : ReceiptSubtraction.checksPrefix expected code = true := by simpa [found] using checked
    obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix good
    exact ⟨rest, rfl⟩

private def frame (state : VM.State σ) (locals : Array SorobanLean.Wasm.Value)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State σ :=
  {state with frame := {state.frame with locals, code, stack}}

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

/-- The release's vector helper packs the pointer and length for v/g. -/
theorem loaded_vector_helper_count
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerBalanceRequestsChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (pointer count : BitVec 32) :
    ∃ rest, helperBody artifact.core 95 = some (vectorCode ++ .call 39 :: rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state #[.i32 pointer, .i32 count] (vectorCode ++ .call 39 :: rest))
        (frame state #[.i32 pointer, .i32 count] (.call 39 :: rest)
          [.i64 (Value.fromU32 count), .i64 (Value.fromU32 pointer)]) := by
  simp only [controllerBalanceRequestsChecked, Bool.and_eq_true] at checked
  obtain ⟨rest, shape⟩ := body_prefix checked.1.1.2
  refine ⟨rest, shape, ?_⟩
  rw [← packed_u32 pointer, ← packed_u32 count]
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
    (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))))))))

/-- The one-element call leaves the pointer and length ready for v/g. -/
theorem loaded_vector_helper
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerBalanceRequestsChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (pointer : BitVec 32) :
    ∃ rest, helperBody artifact.core 95 = some (vectorCode ++ .call 39 :: rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state #[.i32 pointer, .i32 1] (vectorCode ++ .call 39 :: rest))
        (frame state #[.i32 pointer, .i32 1] (.call 39 :: rest)
          [.i64 (Value.fromU32 1), .i64 (Value.fromU32 pointer)]) :=
  loaded_vector_helper_count artifact checked guestHost limits state pointer 1

/-- In helper 225 the Controller forwards the same token word, symbol and
vector to d/_. The scratch pointer remains underneath the host operands. -/
theorem loaded_balance_call_operands
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerBalanceRequestsChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (out scratch : BitVec 32) (tokenWire vectorWire : Word) :
    ∃ rest, helperBody artifact.core 225 =
        some (scratchSetup 32 4 ++ loadVecArgs ++ .call 10 :: rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state #[.i32 out, .i64 tokenWire, .i64 balanceSymbol, .i64 vectorWire, .i32 scratch]
          (loadVecArgs ++ .call 10 :: rest))
        (frame state #[.i32 out, .i64 tokenWire, .i64 balanceSymbol, .i64 vectorWire, .i32 scratch]
          (.call 10 :: rest) [.i64 vectorWire, .i64 balanceSymbol, .i64 tokenWire, .i32 scratch]) := by
  simp only [controllerBalanceRequestsChecked, Bool.and_eq_true] at checked
  obtain ⟨rest, shape⟩ := body_prefix checked.1.2
  exact ⟨rest, shape, .next rfl (.next rfl (.next rfl (.next rfl .refl)))⟩


/-- After the recipient store, the Controller presents the singleton's
scratch pointer and count to helper 95 and retains the token and symbol for
the next call. -/
theorem loaded_balance_vector_operands
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerBalanceRequestsChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (out scratch : BitVec 32) (tokenWire poolWire : Word) :
    ∃ rest, helperBody artifact.core 76 = some (scratchSetup 16 3 ++ storeAndCall ++ rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state #[.i32 out, .i64 tokenWire, .i64 poolWire, .i32 scratch]
          (singletonVectorOperands ++ .call 95 :: .call 225 :: rest))
        (frame state #[.i32 out, .i64 tokenWire, .i64 poolWire, .i32 scratch]
          (.call 95 :: .call 225 :: rest)
          [.i32 1, .i32 (scratch + 8), .i64 balanceSymbol, .i64 tokenWire, .i32 out]) := by
  simp only [controllerBalanceRequestsChecked, Bool.and_eq_true] at checked
  obtain ⟨rest, shape⟩ := body_prefix checked.1.1.1
  exact ⟨rest, shape, .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))))⟩

private theorem advance_trans {step : VM.State σ → VM.Step σ} {before middle after : VM.State σ}
    (preceding : VM.Advances step before middle) (suffix : VM.Advances step middle after) :
    VM.Advances step before after := by
  induction preceding with
  | refl => exact suffix
  | next one _ ih => exact .next one (ih suffix)

def vectorImport : Import := ⟨"v", "g", 1⟩

def vectorType : FuncType := ⟨#[.i64, .i64], some .i64⟩

def controllerBalanceVectorImportChecked (wasm : Module) : Bool :=
  decide (39 < wasm.imports.size ∧ wasm.imports[39]? = some vectorImport ∧
    (VM.functionType wasm 39).toOption = some vectorType)

def vectorHelperType : FuncType := ⟨#[.i32, .i32], some .i64⟩

private def exactBody (expected actual : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix expected actual &&
    decide (actual.length = expected.length)

private theorem exact_body {expected actual : List Instr}
    (shape : exactBody expected actual = true) : actual = expected := by
  obtain ⟨prefixOk, length⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨rest, formed⟩ := ReceiptSubtraction.checked_has_prefix prefixOk
  rw [formed] at length ⊢
  have empty : rest.length = 0 := by
    have same := of_decide_eq_true length
    simp only [List.length_append] at same
    omega
  have restNil : rest = [] := List.length_eq_zero_iff.mp empty
  simp [restNil]

/-- Exact f95 definition, independent of any one vector arity. -/
def controllerVectorHelperChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 95 ∧
    (VM.functionType wasm 95).toOption = some vectorHelperType) &&
  (wasm.functions[95 - wasm.imports.size]?).any fun fn =>
    fn.locals.isEmpty && exactBody (vectorCode ++ [.call 39]) fn.body

theorem checked_vector_helper_exact {wasm : Module}
    (checked : controllerVectorHelperChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 95 ∧
      VM.functionType wasm 95 = .ok vectorHelperType ∧
      wasm.functions[95 - wasm.imports.size]? = some fn ∧
      fn.locals = #[] ∧ fn.body = vectorCode ++ [.call 39] := by
  obtain ⟨abi, implementation⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm 95 = .ok vectorHelperType := by
    cases actual : VM.functionType wasm 95 <;> simp_all [Except.toOption]
  cases found : wasm.functions[95 - wasm.imports.size]? with
  | none => simp [found] at implementation
  | some fn =>
    obtain ⟨locals, body⟩ : fn.locals.isEmpty = true ∧
        exactBody (vectorCode ++ [.call 39]) fn.body = true := by
      simpa [found] using implementation
    exact ⟨fn, defined, signature, rfl, Array.isEmpty_iff.mp locals,
      exact_body body⟩

/-- Execute the checked vector helper with an arbitrary length and a host
reply that preserves guest memory. -/
theorem loaded_vector_reply
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerBalanceRequestsChecked artifact.core = true)
    (importChecked : controllerBalanceVectorImportChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (next : σ)
    (pointer count : BitVec 32) (wire : Word)
    (reply : guestHost vectorImport
      #[.i64 (Value.fromU32 pointer), .i64 (Value.fromU32 count)] state.inst.memory state.host =
        ⟨.ok (some (.i64 wire)), state.inst.memory, next⟩) :
    ∃ rest,
      helperBody artifact.core 95 = some (vectorCode ++ .call 39 :: rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state #[.i32 pointer, .i32 count] (vectorCode ++ .call 39 :: rest))
        (frame {state with «host» := next} #[.i32 pointer, .i32 count] rest [.i64 wire]) := by
  obtain ⟨isImport, found, ty⟩ := of_decide_eq_true importChecked
  have sig : VM.functionType artifact.core 39 = .ok vectorType := by
    cases h : VM.functionType artifact.core 39 <;> simp_all [Except.toOption]
  obtain ⟨rest, code, advanced⟩ :=
    loaded_vector_helper_count artifact checked guestHost limits state pointer count
  let atImport := frame state #[.i32 pointer, .i32 count] (.call 39 :: rest)
    [.i64 (Value.fromU32 count), .i64 (Value.fromU32 pointer)]
  have imported : VM.step artifact.core guestHost limits atImport =
      .next (frame {state with «host» := next} #[.i32 pointer, .i32 count] rest [.i64 wire]) := by
    have trace := VM.call_import_step artifact.core guestHost limits
      atImport rest 39 vectorType vectorImport isImport found sig
    simpa [atImport, frame, vectorType, SorobanLean.Wasm.Value.type, reply] using trace
  exact ⟨rest, code, advance_trans advanced (.next imported .refl)⟩

/-- Execute f95 from the actual call instruction for an arbitrary vector
    length, route the exact linked v/g reply, and return the produced handle to
    the suspended caller frame. -/
theorem loaded_vector_from_call_exact
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (helperChecked : controllerVectorHelperChecked artifact.core = true)
    (balanceChecked : controllerBalanceRequestsChecked artifact.core = true)
    (importChecked : controllerBalanceVectorImportChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (next : σ) (pointer count : BitVec 32)
    (wire : Word) (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call 95 :: rest)
    (stack : state.frame.stack = .i32 count :: .i32 pointer :: tail)
    (room : 2 ≤ limits.locals)
    (reply : guestHost vectorImport
      #[.i64 (Value.fromU32 pointer), .i64 (Value.fromU32 count)]
      state.inst.memory state.host =
      ⟨.ok (some (.i64 wire)), state.inst.memory, next⟩) :
    VM.Advances (VM.step artifact.core guestHost limits) state
      (frame {state with «host» := next} state.frame.locals rest (.i64 wire :: tail)) := by
  obtain ⟨fn, defined, signature, found, locals, body⟩ :=
    checked_vector_helper_exact helperChecked
  let saved : VM.Frame := {state.frame with code := rest, stack := tail}
  let active : VM.Frame := {result := some .i64, locals := #[.i32 pointer, .i32 count], code := vectorCode ++ [.call 39]}
  let entered : VM.State σ := {state with frame := active, callers := saved :: state.callers}
  let atCall := frame state state.frame.locals (.call 95 :: rest)
    (.i32 count :: .i32 pointer :: tail)
  have exactState : atCall = state := by
    dsimp only [atCall, frame]
    rw [← code, ← stack]
  have enters : VM.step artifact.core guestHost limits state = .next entered := by
    have call := VM.call_defined_step artifact.core guestHost limits atCall rest 95
      vectorHelperType fn defined found signature
    have enough : ¬ limits.locals < 2 := Nat.not_lt.mpr room
    have normalized : VM.step artifact.core guestHost limits atCall =
        .next entered := by
      simpa [atCall, entered, active, saved, vectorHelperType, locals, body,
        frame, SorobanLean.Wasm.Value.type, ValType.zero, enough] using call
    rw [exactState] at normalized
    exact normalized
  obtain ⟨suffix, exactBody, bodyRun⟩ := loaded_vector_reply artifact balanceChecked
    importChecked guestHost limits entered next pointer count wire reply
  have suffixEmpty : suffix = [] := by
    unfold helperBody at exactBody
    rw [ite_eq_right (Nat.not_lt.mpr defined), found, Option.map_some, body,
      Option.some.injEq] at exactBody
    have lengths := congrArg List.length exactBody
    simp only [List.length_append, List.length_cons, List.length_nil] at lengths
    have empty : suffix.length = 0 := by omega
    exact List.length_eq_zero_iff.mp empty
  subst suffix
  let returned := frame {state with «host» := next} state.frame.locals rest
    (.i64 wire :: tail)
  have leaves : VM.step artifact.core guestHost limits
      (frame {entered with «host» := next} #[.i32 pointer, .i32 count] [] [.i64 wire]) =
      .next returned := by
    have finish := VM.end_function_step artifact.core guestHost limits
      (frame {entered with «host» := next} #[.i32 pointer, .i32 count] [] [.i64 wire]) rfl
    simpa [returned, entered, active, saved, frame,
      SorobanLean.Wasm.Value.type] using finish
  exact .next enters (bodyRun.trans (.next leaves .refl))

/-- Starting at the release vector helper, the actual Wasm instructions pack
the ABI words and execute v/g in the linked ledger model. The resulting
operand bundle decodes to the typed SAC balance request. -/
theorem loaded_balance_vector_import
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerBalanceRequestsChecked artifact.core = true)
    (importChecked : controllerBalanceVectorImportChecked artifact.core = true)
    (ctx : GuestLedger.Context) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (start : BitVec 32) (token pool : Auth.ContractId) (tokenIndex : Nat) (poolWire : Word)
    (tokenPresent : state.host.objects[tokenIndex]? = some (.contractAddress token))
    (decodedPool : GuestInt256.decode state.host.objects poolWire = .ok (.contractAddress pool))
    (room : state.host.objects.size < 2^31)
    (storedPool : GuestValueMemory.readWords state.inst.memory start.toNat 1 = .ok [poolWire]) :
    ∃ rest vectorWire objects,
      helperBody artifact.core 95 = some (vectorCode ++ .call 39 :: rest) ∧
      VM.Advances (VM.step artifact.core (GuestLedger.invoke ctx) limits)
        (frame state #[.i32 start, .i32 1] (vectorCode ++ .call 39 :: rest))
        (frame {state with «host» := {state.host with objects}} #[.i32 start, .i32 1] rest
          [.i64 vectorWire]) ∧
      GuestCall.decodeRequest objects
        [.i64 (GuestObjects.reference tokenIndex 77), .i64 balanceSymbol, .i64 vectorWire] =
          .ok (balanceRequest token pool) := by
  obtain ⟨wire, objects, reply, decoded⟩ := balance_vector_decodes_request ctx state.host
    state.inst.memory 1 start token pool tokenIndex poolWire tokenPresent decodedPool room storedPool
  obtain ⟨rest, code, advanced⟩ := loaded_vector_reply artifact checked importChecked
    (GuestLedger.invoke ctx) limits state {state.host with objects} start 1 wire reply
  exact ⟨rest, wire, objects, code, advanced, decoded⟩

end LendingSupply.BalanceRequest

#audit_soroban_theorem LendingSupply.BalanceRequest.balance_vector_decodes_request

#audit_soroban_theorem LendingSupply.BalanceRequest.loaded_vector_helper
#audit_soroban_theorem LendingSupply.BalanceRequest.loaded_vector_reply
#audit_soroban_theorem LendingSupply.BalanceRequest.checked_vector_helper_exact
#audit_soroban_theorem LendingSupply.BalanceRequest.loaded_vector_from_call_exact
#audit_soroban_theorem LendingSupply.BalanceRequest.loaded_balance_call_operands


#audit_soroban_theorem LendingSupply.BalanceRequest.loaded_balance_vector_import

#audit_soroban_theorem LendingSupply.BalanceRequest.loaded_balance_vector_operands
