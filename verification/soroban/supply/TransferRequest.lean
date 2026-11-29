import BalanceRequest

namespace LendingSupply.TransferRequest

open SorobanLean.Host SorobanLean.Wasm

private abbrev Word := GuestObjects.Word

def transferSymbol : Word := 65154533130155790

def request (token : Auth.ContractId) (payer : SacClassic.AccountId)
    (pool : Auth.ContractId) (amount : BitVec 128) : GuestCall.Request :=
  ⟨token, "transfer", [.address payer, .contractAddress pool, .int128 .signed amount]⟩

def helperBody (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else (wasm.functions[index - wasm.imports.size]?).map (·.body)

private def afterCopy (wasm : Module) : Option (List Instr) := do
  let code ← helperBody wasm 187
  let .loop none outer :: _ := code.drop 16 | none
  let .ite none copied _ :: _ := outer.drop 3 | none
  let .loop none _ :: rest := copied.drop 2 | none
  return rest

private def vectorOperands : List Instr :=
  [.localGet 0, .const (.i64 transferSymbol), .localGet 6, .const (.i32 24),
    .numeric (.bin .i32 .add), .const (.i32 3)]

private def callOperands : List Instr := [.localGet 0, .localGet 1, .localGet 2]

private def voidGuard : List Instr :=
  [.const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 2),
    .numeric (.rel .i64 .ne)]

private def returnCheck : Instr := .ite none [.unreachable] []

def transferResultCheck : List Instr := voidGuard ++ [returnCheck]

def transferWrapperCode : List Instr :=
  callOperands ++ .call 10 :: transferResultCheck

private def isExactGuardTail : List Instr → Bool
  | [.ite none [.unreachable] []] => true
  | _ => false

private def exactGuard (code : List Instr) : Bool :=
  isExactGuardTail (code.drop 8)

def transferHelpersChecked (wasm : Module) : Bool :=
  (afterCopy wasm).any (ReceiptSubtraction.checksPrefix (vectorOperands ++ [.call 95, .call 177])) &&
    (helperBody wasm 177).any (fun body =>
      ReceiptSubtraction.checksPrefix (callOperands ++ .call 10 :: voidGuard) body &&
        exactGuard body)

private theorem checked_prefix {body : Option (List Instr)} {expected : List Instr}
    (checked : body.any (ReceiptSubtraction.checksPrefix expected) = true) :
    ∃ rest, body = some (expected ++ rest) := by
  cases body with
  | none => contradiction
  | some code =>
    obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix checked
    exact ⟨rest, rfl⟩

private def transferLocals (tokenWire payer pool low high : Word) (scratch : BitVec 32) :
    Array SorobanLean.Wasm.Value :=
  #[.i64 tokenWire, .i64 payer, .i64 pool, .i64 low, .i64 high, .i32 24, .i32 scratch]

/-- After the copy loop, function 187 supplies the three-element vector
pointer and retains the transfer symbol and token word for function 177. -/
theorem loaded_transfer_vector_operands
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : transferHelpersChecked artifact.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (tokenWire payer pool low high : Word) (scratch : BitVec 32) :
    let locals := transferLocals tokenWire payer pool low high scratch
    ∃ rest, afterCopy artifact.core = some (vectorOperands ++ .call 95 :: .call 177 :: rest) ∧
      VM.Advances (VM.step artifact.core dispatch limits)
        (ReceiptSubtraction.frame state locals
          (vectorOperands ++ .call 95 :: .call 177 :: rest))
        (ReceiptSubtraction.frame state locals (.call 95 :: .call 177 :: rest)
          [.i32 3, .i32 (scratch + 24), .i64 transferSymbol, .i64 tokenWire]) := by
  have prefixChecked := (Bool.and_eq_true_iff.mp checked).1
  obtain ⟨rest, code⟩ := checked_prefix prefixChecked
  exact ⟨rest, by simpa [List.append_assoc] using code,
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))⟩

private theorem transfer_wrapper_code {wasm : Module} (checked : transferHelpersChecked wasm = true) :
    helperBody wasm 177 = some transferWrapperCode := by
  have accepted := (Bool.and_eq_true_iff.mp checked).2
  cases found : helperBody wasm 177 with
  | none => simp [found] at accepted
  | some code =>
    obtain ⟨matched, tail⟩ := Bool.and_eq_true_iff.mp
      (by simpa only [found, Option.any_some] using accepted :
        (ReceiptSubtraction.checksPrefix (callOperands ++ .call 10 :: voidGuard) code &&
          exactGuard code) = true)
    obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix matched
    change isExactGuardTail rest = true at tail
    unfold isExactGuardTail at tail
    split at tail
    · rfl
    · contradiction

/-- The released transfer wrapper takes the token, symbol and vector in
native call order. It leaves the same words at the checked d/_ call. -/
theorem loaded_transfer_call_operands
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : transferHelpersChecked artifact.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (tokenWire vectorWire : Word) :
    let locals : Array SorobanLean.Wasm.Value := #[.i64 tokenWire, .i64 transferSymbol, .i64 vectorWire]
    helperBody artifact.core 177 = some transferWrapperCode ∧
      VM.Advances (VM.step artifact.core dispatch limits)
        (ReceiptSubtraction.frame state locals transferWrapperCode)
        (ReceiptSubtraction.frame state locals (.call 10 :: transferResultCheck)
          [.i64 vectorWire, .i64 transferSymbol, .i64 tokenWire]) := by
  exact ⟨transfer_wrapper_code checked, .next rfl (.next rfl (.next rfl .refl))⟩

/-- The canonical SAC reply passes the wrapper's assertion. -/
theorem transfer_accepts_void
    (wasm : Module) (dispatch : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) :
    VM.Advances (VM.step wasm dispatch limits)
      (ReceiptSubtraction.frame state state.frame.locals transferResultCheck
        [.i64 SorobanLean.Host.Value.fromVoid])
      (ReceiptSubtraction.frame state state.frame.locals []) := by
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))

/-- A returned word with a non-Void tag reaches the checked assertion trap.
The assertion runs after the child reply and makes no further host call. -/
theorem loaded_transfer_rejects_nonvoid
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : transferHelpersChecked artifact.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (word : Word) (wrongTag : (word &&& 255) ≠ 2) :
    helperBody artifact.core 177 = some (callOperands ++ [.call 10] ++ voidGuard ++ [returnCheck]) ∧
      ∃ final, VM.Terminates (VM.step artifact.core dispatch limits)
        (ReceiptSubtraction.frame state state.frame.locals (voidGuard ++ [returnCheck]) [.i64 word])
        6 (.error .unreachable) final ∧ final.host = state.host := by
  have unequal : ((word &&& 255) != 2) = true := bne_iff_ne.mpr wrongTag
  have comparison : Integer.evalRel .ne (word &&& 255) 2 = 1 := by
    change (BitVec.ofBool ((word &&& 255) != 2)).setWidth 32 = 1
    rw [unequal]
    rfl
  have rel :
      VM.step artifact.core dispatch limits
        (ReceiptSubtraction.frame state state.frame.locals
          [.numeric (.rel .i64 .ne), returnCheck] [.i64 2, .i64 (word &&& 255)]) =
      .next (ReceiptSubtraction.frame state state.frame.locals [returnCheck] [.i32 1]) := by
    rw [← comparison]
    rfl
  exact ⟨transfer_wrapper_code checked, _, .next rfl (.next rfl (.next rfl
    (.next rel (.next rfl (.done rfl))))), rfl⟩

private def transferEntries (payer : SacClassic.AccountId) (pool : Auth.ContractId)
    (amount : BitVec 128) (payerWire poolWire amountWire : Word) :
    List GuestObjects.VectorEntry :=
  [⟨.address payer, some payerWire⟩, ⟨.contractAddress pool, some poolWire⟩,
    ⟨.int128 .signed amount, some amountWire⟩]

/-- Executing v/g on the released helper's three transfer words produces
the request passed to the linked Stellar Asset Contract. -/
theorem transfer_vector_decodes_request (ctx : GuestLedger.Context)
    (state : GuestLedger.State) (memory : Option MemoryState) (start : BitVec 32)
    (token pool : Auth.ContractId) (payer : SacClassic.AccountId) (tokenIndex : Nat)
    (amount : BitVec 128) (payerWire poolWire amountWire : Word)
    (tokenPresent : state.objects[tokenIndex]? = some (.contractAddress token))
    (payerDecoded : GuestInt256.decode state.objects payerWire = .ok (.address payer))
    (poolDecoded : GuestInt256.decode state.objects poolWire = .ok (.contractAddress pool))
    (amountDecoded : GuestInt256.decode state.objects amountWire = .ok (.int128 .signed amount))
    (room : state.objects.size < 2^31)
    (stored : GuestValueMemory.readWords memory start.toNat 3 =
      .ok [payerWire, poolWire, amountWire]) :
    ∃ vectorWire objects,
      GuestLedger.invoke ctx BalanceRequest.vectorImport
        #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 3)]
        memory state = ⟨.ok (some (.i64 vectorWire)), memory, {state with objects}⟩ ∧
      GuestCall.decodeRequest objects
        [.i64 (GuestObjects.reference tokenIndex 77), .i64 transferSymbol, .i64 vectorWire] =
          .ok (request token payer pool amount) := by
  let entries := transferEntries payer pool amount payerWire poolWire amountWire
  let vectorWire := GuestObjects.reference state.objects.size 75
  let objects := state.objects.push (.vector entries)
  have contents : GuestVector.readFromMemory state.objects memory start.toNat (3#32).toNat =
      .ok entries := by
    simp [GuestVector.readFromMemory, stored, GuestVector.readEntry, payerDecoded, poolDecoded,
      amountDecoded, entries, transferEntries, Bind.bind, Except.bind, Except.mapError, Pure.pure]
    rfl
  have argumentReply : GuestVector.invoke BalanceRequest.vectorImport
      #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 3)]
      memory state.objects = ⟨.ok (some (.i64 vectorWire)), memory, objects⟩ :=
    GuestVector.new_from_memory_wire _ _ _ _ _ contents room
  have prior := Array.getElem?_eq_some_iff.mp tokenPresent
  have tokenRoom : tokenIndex < 2^31 := Nat.lt_trans prior.1 room
  have tokenStillPresent : objects[tokenIndex]? = some (.contractAddress token) :=
    (Array.getElem?_push_lt prior.1).trans (congrArg some prior.2)
  have findToken : GuestObjects.readAddress objects
      (GuestObjects.canonicalObjectWord (GuestObjects.reference tokenIndex 77)) =
        .ok (.contractAddress token) := by
    simp [GuestObjects.readAddress, GuestObjects.lookup_reference _ _ _ tokenRoom,
      tokenStillPresent, GuestObjects.Object.tag, Pure.pure, Except.pure]
  have findVector : GuestObjects.readVector objects (GuestObjects.canonicalObjectWord vectorWire) =
      .ok [.address payer, .contractAddress pool, .int128 .signed amount] := by
    simp [vectorWire, GuestObjects.readVector, GuestObjects.vectorEntries, objects,
      GuestObjects.lookup_reference _ _ _ room, entries, transferEntries, GuestObjects.Object.tag,
      Bind.bind, Except.bind, Except.map, Pure.pure, Except.pure]
  refine ⟨vectorWire, objects, ?_, ?_⟩
  · have route : GuestLedger.route BalanceRequest.vectorImport = some .vector := rfl
    simp only [GuestLedger.invoke, route, argumentReply]
  · exact GuestCall.decode_request _ _ _ _ _ _ "transfer".toUTF8 _ findToken rfl (by decide) findVector

/-- The actual vector helper executes v/g for the three transfer words.
The handle it returns decodes as the argument vector for the linked SAC call. -/
theorem loaded_transfer_vector_import
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (importChecked : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (ctx : GuestLedger.Context) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (start : BitVec 32) (token pool : Auth.ContractId) (payer : SacClassic.AccountId)
    (tokenIndex : Nat) (amount : BitVec 128) (payerWire poolWire amountWire : Word)
    (tokenPresent : state.host.objects[tokenIndex]? = some (.contractAddress token))
    (payerDecoded : GuestInt256.decode state.host.objects payerWire = .ok (.address payer))
    (poolDecoded : GuestInt256.decode state.host.objects poolWire = .ok (.contractAddress pool))
    (amountDecoded : GuestInt256.decode state.host.objects amountWire = .ok (.int128 .signed amount))
    (room : state.host.objects.size < 2^31)
    (stored : GuestValueMemory.readWords state.inst.memory start.toNat 3 =
      .ok [payerWire, poolWire, amountWire]) :
    ∃ code rest wire objects,
      helperBody artifact.core 95 = some code ∧
      VM.Advances (VM.step artifact.core (GuestLedger.invoke ctx) limits)
        (ReceiptSubtraction.frame state #[.i32 start, .i32 3] code)
        (ReceiptSubtraction.frame {state with «host» := {state.host with objects}}
          #[.i32 start, .i32 3] rest [.i64 wire]) ∧
      GuestCall.decodeRequest objects
        [.i64 (GuestObjects.reference tokenIndex 77), .i64 transferSymbol, .i64 wire] =
          .ok (request token payer pool amount) := by
  obtain ⟨wire, objects, reply, decoded⟩ := transfer_vector_decodes_request ctx state.host
    state.inst.memory start token pool payer tokenIndex amount payerWire poolWire amountWire
    tokenPresent payerDecoded poolDecoded amountDecoded room stored
  obtain ⟨rest, code, trace⟩ := BalanceRequest.loaded_vector_reply artifact checked importChecked
    (GuestLedger.invoke ctx) limits state {state.host with objects} start 3 wire reply
  exact ⟨_, rest, wire, objects, code, trace, decoded⟩

end LendingSupply.TransferRequest

#audit_soroban_theorem LendingSupply.TransferRequest.loaded_transfer_vector_operands
#audit_soroban_theorem LendingSupply.TransferRequest.loaded_transfer_call_operands
#audit_soroban_theorem LendingSupply.TransferRequest.transfer_accepts_void
#audit_soroban_theorem LendingSupply.TransferRequest.loaded_transfer_rejects_nonvoid
#audit_soroban_theorem LendingSupply.TransferRequest.transfer_vector_decodes_request
#audit_soroban_theorem LendingSupply.TransferRequest.loaded_transfer_vector_import
