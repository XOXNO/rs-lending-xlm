import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import SorobanLean.Wasm.Execution
import PoolPayoutAmount
import SacPayout
import ThreeWordCopy

namespace LendingVerification.PoolPayout

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none else wasm.functions[index - wasm.imports.size]?

private def transferIfNonzero : List Instr :=
  [.localGet 0, .call 1, .localGet 1, .localGet 2, .localGet 3, .call 58]

private def zeroTest : List Instr :=
  [.localGet 2, .localGet 3, .numeric (.bin .i64 .or), .numeric (.eqz .i64),
    .numeric (.eqz .i32), .ite none transferIfNonzero []]

private def payoutHelper : List Instr := [.localGet 2, .localGet 3, .call 54] ++ zeroTest

private def checkedPayoutHelper : List Instr → Bool
  | [.localGet 2, .localGet 3, .call 54, .localGet 2, .localGet 3, .numeric (.bin .i64 .or),
      .numeric (.eqz .i64), .numeric (.eqz .i32),
      .ite none [.localGet 0, .call 1, .localGet 1, .localGet 2, .localGet 3, .call 58] []] => true
  | _ => false

private def negativeAmount : List Instr :=
  [.const (.i32 16880), .memory (.load .i32 1 false 0 0), .drop,
    .const (.i64 60129542147), .call 45, .unreachable]

private def nonnegativeCheck : List Instr :=
  [.localGet 1, .const (.i64 0), .numeric (.rel .i64 .ltS), .ite none negativeAmount []]

private def checkedNonnegative : List Instr → Bool
  | [.localGet 1, .const (.i64 zero), .numeric (.rel .i64 .ltS),
      .ite none [.const (.i32 pc), .memory (.load .i32 1 false 0 offset), .drop,
        .const (.i64 error), .call 45, .unreachable] []] =>
    decide (zero = 0 ∧ pc = 16880 ∧ offset = 0 ∧ error = 60129542147)
  | _ => false

private def nonnegativeType : FuncType := ⟨#[.i64, .i64], none⟩

/-- Check the two defined helpers used to skip the token call for zero payouts. -/
def zeroPayoutChecked (wasm : Module) : Bool :=
  (functionAt wasm 57).any (checkedPayoutHelper ∘ Function.body) &&
  (functionAt wasm 54).any (fun fn => fn.locals.isEmpty && checkedNonnegative fn.body) &&
  (VM.functionType wasm 54).toOption == some nonnegativeType


private theorem payoutBody_of_checked (wasm : Module)
    (checked : (functionAt wasm 57).any (checkedPayoutHelper ∘ Function.body) = true) :
    (functionAt wasm 57).map Function.body = some payoutHelper := by
  cases found : functionAt wasm 57 with
  | none => simp [found] at checked
  | some fn =>
    have body : checkedPayoutHelper fn.body = true := by simpa [found] using checked
    simp only [Option.map_some]
    unfold checkedPayoutHelper at body
    split at body
    · rename_i _ shape
      rw [shape]
      rfl
    · contradiction

private theorem signBody_of_checked (code : List Instr) (checked : checkedNonnegative code = true) :
    code = nonnegativeCheck := by
  unfold checkedNonnegative at checked
  split at checked
  · rename_i zero pc offset error
    obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

private theorem signCall_of_checked (wasm : Module)
    (checked : (functionAt wasm 54).any (fun fn => fn.locals.isEmpty && checkedNonnegative fn.body) = true)
    (typeChecked : (VM.functionType wasm 54).toOption = some nonnegativeType) :
    ∃ fn, wasm.imports.size ≤ 54 ∧ wasm.functions[54 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 54 = .ok nonnegativeType ∧ fn.locals = #[] ∧ fn.body = nonnegativeCheck := by
  have isDefined : wasm.imports.size ≤ 54 := by
    by_cases isImport : 54 < wasm.imports.size
    · simp [functionAt, isImport] at checked
    · exact Nat.le_of_not_gt isImport
  simp [functionAt, Nat.not_lt.mpr isDefined] at checked
  generalize found : wasm.functions[54 - wasm.imports.size]? = value at checked
  cases value with
  | none => simp at checked
  | some fn =>
    have validType : VM.functionType wasm 54 = .ok nonnegativeType := by
      cases signature : VM.functionType wasm 54 with
      | error _ => simp [signature, Except.toOption] at typeChecked
      | ok ty => simpa [signature, Except.toOption] using typeChecked
    simp only [Option.any_some, Bool.and_eq_true] at checked
    exact ⟨fn, isDefined, rfl, validType, Array.empty_of_isEmpty checked.1,
      signBody_of_checked fn.body checked.2⟩

private def emptyPayoutFrame (asset receiver : GuestObjects.Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.Frame :=
  { result := none, locals := #[.i64 asset, .i64 receiver, .i64 0, .i64 0], code, stack }

/-- The payout helper really executes the sign guard, tests both limbs, and
returns without changing the VM instance or calling the host when both limbs
are zero. This begins at the checked helper entry. Loading its arguments from
the Pool repay frame is separate. -/
theorem zeroPayoutSkipsToken
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : zeroPayoutChecked pool.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (localsAvailable : 2 ≤ limits.locals)
    (inst : VM.Instance) (state : σ) (asset receiver : GuestObjects.Word) :
    (functionAt pool.core 57).map Function.body = some payoutHelper ∧
      VM.run pool.core guestHost limits 17 ⟨emptyPayoutFrame asset receiver payoutHelper, [], inst, state⟩ =
        (.ok none, ⟨emptyPayoutFrame asset receiver [], [], inst, state⟩) := by
  simp only [zeroPayoutChecked, Bool.and_eq_true, beq_iff_eq] at checked
  obtain ⟨⟨payoutChecked, signChecked⟩, typeChecked⟩ := checked
  refine ⟨payoutBody_of_checked pool.core payoutChecked, ?_⟩
  obtain ⟨fn, defined, found, checkedType, noLocals, checkedBody⟩ :=
    signCall_of_checked pool.core signChecked typeChecked
  let atSign : VM.State σ :=
    ⟨emptyPayoutFrame asset receiver (.call 54 :: zeroTest) [.i64 0, .i64 0], [], inst, state⟩
  have bound : ¬ limits.locals < 2 := Nat.not_lt.mpr localsAvailable
  have signStep := VM.call_defined_step pool.core guestHost limits atSign zeroTest 54 nonnegativeType fn
    defined found checkedType
  have called : VM.step pool.core guestHost limits atSign = .next
      ⟨{ result := none, locals := #[.i64 0, .i64 0], code := nonnegativeCheck },
        [emptyPayoutFrame asset receiver zeroTest], inst, state⟩ := by
    simpa [atSign, emptyPayoutFrame, nonnegativeType, SorobanLean.Wasm.Value.type,
      noLocals, checkedBody, bound] using signStep
  have firstSteps :
      VM.run pool.core guestHost limits 17 ⟨emptyPayoutFrame asset receiver payoutHelper, [], inst, state⟩ =
        VM.run pool.core guestHost limits 15 atSign := rfl
  rw [firstSteps, VM.run, called]
  rfl


private def payoutCallImport : Import := ⟨"d", "_", 5⟩

private def payoutCallType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private def transferWrapperType : FuncType := ⟨payoutCallType.params, none⟩

private def transferSymbol : GuestObjects.Word := 65154533130155790

private def transferForward : List Instr := [.localGet 0, .localGet 1, .localGet 2]

private def voidBranch : Instr := .ite none [.unreachable] []

private def transferGuard : List Instr :=
  [.const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 2),
    .numeric (.rel .i64 .ne), voidBranch]

private def checkedTransferWrapper : List Instr → Bool
  | [.localGet 0, .localGet 1, .localGet 2, .call 27, .const (.i64 mask), .numeric (.bin .i64 .and),
      .const (.i64 voidTag), .numeric (.rel .i64 .ne), .ite none [.unreachable] []] =>
    decide (mask = 255 ∧ voidTag = 2)
  | _ => false

private def payoutVectorOperands : List Instr :=
  [.localGet 0, .const (.i64 transferSymbol), .localGet 6, .const (.i32 24),
    .numeric (.bin .i32 .add), .const (.i32 3)]

private def payoutCopySegment (body : List Instr) : Option (List Instr) :=
  match body.drop 16 with
  | .loop none [.localGet 5, .const (.i32 size), .numeric (.rel .i32 .eq),
      .ite none (.const (.i32 start) :: .localSet 5 :: .loop none copy :: tail) _] :: _ =>
    if size = 24 ∧ start = 0 then some (.loop none copy :: tail) else none
  | _ => none

private def payoutCopyTail (body : List Instr) : Option (List Instr) :=
  (payoutCopySegment body).map (·.drop 1)

private def checkedPayoutVectorOperands : List Instr → Bool
  | .localGet 0 :: .const (.i64 symbol) :: .localGet 6 :: .const (.i32 offset) ::
      .numeric (.bin .i32 .add) :: .const (.i32 len) :: .call 75 :: .call 138 :: _ =>
    decide (symbol = transferSymbol ∧ offset = 24 ∧ len = 3)
  | _ => false

private def hasTransferHelpers (body : List Instr) : Bool :=
  (payoutCopyTail body).any checkedPayoutVectorOperands

private theorem payout_copy_tail_of_checked (wasm : Module)
    (checked : (functionAt wasm 58).any (hasTransferHelpers ∘ Function.body) = true) :
    ∃ fn rest, functionAt wasm 58 = some fn ∧
      payoutCopyTail fn.body = some (payoutVectorOperands ++ .call 75 :: .call 138 :: rest) := by
  cases found : functionAt wasm 58 with
  | none => simp [found] at checked
  | some fn =>
    have accepted : (payoutCopyTail fn.body).any checkedPayoutVectorOperands = true := by
      simpa [found, hasTransferHelpers] using checked
    cases copy : payoutCopyTail fn.body with
    | none => simp [copy] at accepted
    | some code =>
      have shape : checkedPayoutVectorOperands code = true := by simpa [copy] using accepted
      unfold checkedPayoutVectorOperands at shape
      split at shape
      · rename_i _ symbol offset len rest
        obtain ⟨rfl, rfl, rfl⟩ := of_decide_eq_true shape
        exact ⟨fn, rest, rfl, copy⟩
      · contradiction

/-- Check the transfer selector, three-word vector-construction call,
forwarding wrapper, and linked import used for a nonzero Pool payout. -/
def transferChecked (wasm : Module) : Bool :=
  (functionAt wasm 58).any (hasTransferHelpers ∘ Function.body) &&
  (functionAt wasm 138).any (fun fn => fn.locals.isEmpty && checkedTransferWrapper fn.body) &&
  (VM.functionType wasm 138).toOption == some transferWrapperType &&
  decide (27 < wasm.imports.size ∧ wasm.imports[27]? = some payoutCallImport ∧
    (VM.functionType wasm 27).toOption = some payoutCallType) &&
  wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

private theorem transferBody_of_checked (wasm : Module)
    (checked : (functionAt wasm 138).any (checkedTransferWrapper ∘ Function.body) = true) :
    (functionAt wasm 138).map Function.body = some (transferForward ++ .call 27 :: transferGuard) := by
  cases found : functionAt wasm 138 with
  | none => simp [found] at checked
  | some fn =>
    have body : checkedTransferWrapper fn.body = true := by simpa [found] using checked
    simp only [Option.map_some]
    unfold checkedTransferWrapper at body
    split at body
    · rename_i _ mask voidTag shape
      obtain ⟨rfl, rfl⟩ := of_decide_eq_true body
      rw [shape]
      rfl
    · contradiction

private def payoutRequest (asset pool : Auth.ContractId) (receiver : StellarAsset.Address) (amount : BitVec 128) :
    GuestCall.Request :=
  ⟨asset, "transfer", [.contractAddress pool, receiver.value, .int128 .signed amount]⟩

private def transferFrame (state : VM.State σ) (asset vector : GuestObjects.Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State σ :=
  let locals := #[.i64 asset, .i64 transferSymbol, .i64 vector]
  { state with frame := { state.frame with locals, code, stack } }

private def dispatchReply (runChild : LinkedLedger.Nested) (request : GuestCall.Request)
    (state : GuestLedger.State) (memory : Option MemoryState) : VM.HostReply GuestLedger.State :=
  match runChild request state with
  | (.error trap, after) => ⟨.error trap, memory, after⟩
  | (.ok result, after) =>
    match (GuestError.checkReturn result).bind (GuestInt256.encode state.objects) with
    | .error trap => ⟨.error trap, memory, state⟩
    | .ok (wire, objects) => ⟨.ok (some (.i64 wire)), memory, { after with objects }⟩

private theorem payoutReply (runChild : LinkedLedger.Nested) (request : GuestCall.Request)
    (state : GuestLedger.State) (memory : Option MemoryState) (asset vector : GuestObjects.Word)
    (decoded : GuestCall.decodeRequest state.objects [.i64 asset, .i64 transferSymbol, .i64 vector] =
      .ok request)
    (external : request.functionName.startsWith "__" = false) :
    GuestCall.invokeKeepingState (·.objects) (fun after objects => { after with objects })
      runChild payoutCallImport #[.i64 asset, .i64 transferSymbol, .i64 vector] memory state =
        dispatchReply runChild request state memory := by
  have shared := GuestCall.call_public_request (index := 5) (·.objects)
    (fun after objects => { after with objects }) runChild #[.i64 asset, .i64 transferSymbol, .i64 vector]
    memory state request decoded external
  unfold payoutCallImport
  rw [shared]
  unfold dispatchReply
  cases runChild request state with
  | mk result next => cases result <;> rfl

/-- The checked Pool wrapper forwards the token, selector, and argument vector
to the actual linked child dispatcher. With the typed payout operands already
available, the target invocation is transfer(pool, receiver, amount). Its trap
or checked and encoded result determines the next VM state. -/
theorem payoutDispatch
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : transferChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (asset vector : GuestObjects.Word) (assetId : Auth.ContractId)
    (receiver : StellarAsset.Address) (amount : BitVec 128)
    (target : GuestObjects.readAddress state.host.objects (GuestObjects.canonicalObjectWord asset) =
      .ok (.contractAddress assetId))
    (arguments : GuestObjects.readVector state.host.objects (GuestObjects.canonicalObjectWord vector) =
      .ok [.contractAddress ctx.contractId, receiver.value, .int128 .signed amount]) :
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    let atImport := transferFrame state asset vector (.call 27 :: transferGuard)
      [.i64 vector, .i64 transferSymbol, .i64 asset]
    let reply := dispatchReply runChild (payoutRequest assetId ctx.contractId receiver amount)
      state.host state.inst.memory
    let updated := { state with
      «host» := reply.state
      inst := { state.inst with memory := reply.memory } }
    let continuation := fun stack => transferFrame updated asset vector transferGuard stack
    (functionAt pool.core 138).map Function.body = some (transferForward ++ .call 27 :: transferGuard) ∧
      VM.Advances (VM.step pool.core guestHost limits)
        (transferFrame state asset vector (transferForward ++ .call 27 :: transferGuard)) atImport ∧
      VM.step pool.core guestHost limits atImport =
        match reply.result with
        | .error trap => .done (.error trap) (continuation [.i64 vector, .i64 transferSymbol, .i64 asset])
        | .ok word => .next (continuation word.toList) := by
  dsimp only
  simp only [transferChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨⟨_, wrapper⟩, _⟩, importCheck⟩, memoryCheck⟩ := checked
  have wrapperBody : (functionAt pool.core 138).any (checkedTransferWrapper ∘ Function.body) = true := by
    cases shape : functionAt pool.core 138 <;> simp_all
  obtain ⟨inImports, foundImport, signature⟩ := of_decide_eq_true importCheck
  have foundType : VM.functionType pool.core 27 = .ok payoutCallType := by
    cases ty : VM.functionType pool.core 27 <;> simp_all [Except.toOption]
  let runChild := LinkedLedger.runChild registry ctx fuel depth
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  let atImport := transferFrame state asset vector (.call 27 :: transferGuard)
    [.i64 vector, .i64 transferSymbol, .i64 asset]
  let request := payoutRequest assetId ctx.contractId receiver amount
  have decoded : GuestCall.decodeRequest state.host.objects [.i64 asset, .i64 transferSymbol, .i64 vector] =
      .ok request :=
    GuestCall.decode_request _ _ _ _ _ _ "transfer".toUTF8 _ target rfl (by decide) arguments
  have external : request.functionName.startsWith "__" = false := by
    change "transfer".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  have routed := LinkedLedger.contractFrameHost_call pool.interfaceVersion.protocol pool.core ctx
    runChild payoutCallImport #[.i64 asset, .i64 transferSymbol, .i64 vector]
    state.inst.memory state.host memoryCheck (by decide)
  have replyEq := routed.trans (payoutReply runChild request state.host state.inst.memory
    asset vector decoded external)
  have step := VM.call_import_step pool.core guestHost limits atImport transferGuard 27 payoutCallType
    payoutCallImport inImports foundImport foundType
  refine ⟨transferBody_of_checked _ wrapperBody, .next rfl (.next rfl (.next rfl .refl)), ?_⟩
  dsimp [atImport, transferFrame, payoutCallType] at step
  have typedArgs : #[SorobanLean.Wasm.Value.i64 asset, .i64 transferSymbol, .i64 vector].map
      SorobanLean.Wasm.Value.type = #[ValType.i64, .i64, .i64] := by
    simp [SorobanLean.Wasm.Value.type]
  have args : (List.take #[ValType.i64, .i64, .i64].size
      [SorobanLean.Wasm.Value.i64 vector, .i64 transferSymbol, .i64 asset]).reverse.toArray =
      #[.i64 asset, .i64 transferSymbol, .i64 vector] := rfl
  change VM.step pool.core guestHost limits atImport = _
  dsimp [atImport, transferFrame]
  rw [step]
  simp only [args, typedArgs, not_true_eq_false, ite_false, guestHost, replyEq]
  dsimp only [runChild, request]
  unfold dispatchReply
  cases LinkedLedger.runChild registry ctx fuel depth
      (payoutRequest assetId ctx.contractId receiver amount) state.host with
  | mk result after =>
    cases result with
    | error trap => rfl
    | ok value =>
      dsimp only
      cases (GuestError.checkReturn value).bind (GuestInt256.encode state.host.objects) with
      | error trap => rfl
      | ok returned =>
        cases returned
        simp only [SorobanLean.Wasm.Value.type, Option.map_some]
        rfl


private def testPayoutWord (state : VM.State σ) (word : GuestObjects.Word) : VM.State σ :=
  { state with frame := { state.frame with code := transferGuard, stack := [.i64 word] } }

private def voidTestState (state : VM.State σ) (flag : BitVec 32) : VM.State σ :=
  { state with frame := { state.frame with code := [voidBranch], stack := [.i32 flag] } }

private theorem advancePayoutTagTest (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (word : GuestObjects.Word) :
    VM.Advances (VM.step wasm guestHost limits) (testPayoutWord state word)
      (voidTestState state (Integer.evalRel .ne (word &&& 255) 2)) :=
  .next rfl (.next rfl (.next rfl (.next rfl .refl)))

private def voidTailState (state : VM.State σ) : VM.State σ :=
  { state with frame := { state.frame with code := [], stack := [] } }

private def invalidReturnState (state : VM.State σ) : VM.State σ :=
  let label : VM.Label := ⟨.block, none, [], []⟩
  let labels := label :: state.frame.labels
  { state with frame := { state.frame with code := [.unreachable], stack := [], labels } }

private theorem accepts_payout_word (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (word : GuestObjects.Word)
    (accepted : word &&& 255 = 2) :
    VM.Advances (VM.step wasm guestHost limits) (testPayoutWord state word)
      (voidTailState state) := by
  have flag : Integer.evalRel .ne (word &&& 255) 2 = 0 := by
    rw [accepted]
    rfl
  have tagSteps := advancePayoutTagTest wasm guestHost limits state word
  rw [flag] at tagSteps
  exact tagSteps.trans (.next rfl (.next rfl .refl))

private theorem rejects_payout_word (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (word : GuestObjects.Word)
    (rejected : word &&& 255 ≠ 2) :
    ∃ count, VM.Terminates (VM.step wasm guestHost limits) (testPayoutWord state word)
      count (.error .unreachable) (invalidReturnState state) := by
  have flag : Integer.evalRel .ne (word &&& 255) 2 = 1 := by
    have neq : ((word &&& 255) != (2 : BitVec 64)) = true := bne_iff_ne.mpr rejected
    simp only [Integer.evalRel, neq]
    rfl
  have tagSteps := advancePayoutTagTest wasm guestHost limits state word
  rw [flag] at tagSteps
  exact tagSteps.thenTerminates (.next rfl (.done rfl))


private theorem wrapperEntry_of_checked (wasm : Module)
    (checked : transferChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 138 ∧ wasm.functions[138 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 138 = .ok transferWrapperType ∧ fn.locals = #[] ∧
      fn.body = transferForward ++ .call 27 :: transferGuard := by
  simp only [transferChecked, Bool.and_eq_true, beq_iff_eq] at checked
  obtain ⟨⟨⟨⟨_, wrapper⟩, checkedType⟩, _⟩, _⟩ := checked
  have isDefined : wasm.imports.size ≤ 138 := by
    by_cases isImport : 138 < wasm.imports.size
    · simp [functionAt, isImport] at wrapper
    · exact Nat.le_of_not_gt isImport
  have validType : VM.functionType wasm 138 = .ok transferWrapperType := by
    cases signature : VM.functionType wasm 138 <;> simp_all [Except.toOption]
  simp [functionAt, Nat.not_lt.mpr isDefined] at wrapper
  cases found : wasm.functions[138 - wasm.imports.size]? with
  | none => simp [found] at wrapper
  | some fn =>
    have ⟨noLocals, body⟩ : fn.locals.isEmpty = true ∧ checkedTransferWrapper fn.body = true := by
      simpa [found] using wrapper
    have projected : functionAt wasm 138 = some fn := by
      simpa [functionAt, Nat.not_lt.mpr isDefined] using found
    have exactBody := transferBody_of_checked wasm (by simpa [projected] using body)
    exact ⟨fn, isDefined, rfl, validType, Array.empty_of_isEmpty noLocals,
      Option.some.inj (by simpa [projected] using exactBody)⟩

private theorem dispatchReply_ok_word (runChild : LinkedLedger.Nested) (request : GuestCall.Request)
    (state : GuestLedger.State) (memory : Option MemoryState)
    (value : Option SorobanLean.Wasm.Value)
    (successful : (dispatchReply runChild request state memory).result = .ok value) :
    ∃ word, value = some (.i64 word) := by
  unfold dispatchReply at successful
  cases returned : runChild request state with
  | mk result next =>
    rw [returned] at successful
    cases result with
    | error trap => contradiction
    | ok result =>
      dsimp only at successful
      cases encoded : (GuestError.checkReturn result).bind (GuestInt256.encode state.objects) with
      | error trap =>
        rw [encoded] at successful
        contradiction
      | ok value =>
        rw [encoded] at successful
        rcases value with ⟨word, _⟩
        exact ⟨word, (Except.ok.inj successful).symm⟩

private def payoutCaller (state : VM.State σ) (rest : List Instr)
    (stack : List SorobanLean.Wasm.Value) : VM.Frame :=
  { state.frame with code := rest, stack }

private def payoutCallStack (asset vector : GuestObjects.Word)
    (stack : List SorobanLean.Wasm.Value) : List SorobanLean.Wasm.Value :=
  [.i64 vector, .i64 transferSymbol, .i64 asset] ++ stack

private def applyPayoutReply (state : VM.State GuestLedger.State)
    (reply : VM.HostReply GuestLedger.State) : VM.State GuestLedger.State :=
  { state with
    «host» := reply.state
    inst := { state.inst with memory := reply.memory } }

private theorem enter_payout_wrapper (pool : Module) (guestHost : VM.Host σ)
    (checked : transferChecked pool = true) (limits : VM.LimitsConfig)
    (localsAvailable : 3 ≤ limits.locals) (state : VM.State σ)
    (rest : List Instr) (stack : List SorobanLean.Wasm.Value)
    (asset vector : GuestObjects.Word) :
    let parent := payoutCaller state rest stack
    let before := { state with frame := { parent with
      code := .call 138 :: rest, stack := payoutCallStack asset vector stack } }
    let activated := { state with
      frame := { result := none }
      callers := parent :: state.callers }
    VM.step pool guestHost limits before =
      .next (transferFrame activated asset vector (transferForward ++ .call 27 :: transferGuard)) := by
  obtain ⟨fn, defined, found, typed, noLocals, body⟩ := wrapperEntry_of_checked pool checked
  let parent := payoutCaller state rest stack
  let caller := { state with frame := { parent with stack := payoutCallStack asset vector stack } }
  have step := VM.call_defined_step pool guestHost limits caller rest 138 transferWrapperType fn
    defined found typed
  have bound : ¬ limits.locals < 3 := Nat.not_lt.mpr localsAvailable
  have inputs : (List.take #[ValType.i64, .i64, .i64].size
      (payoutCallStack asset vector stack)).reverse.toArray =
      #[.i64 asset, .i64 transferSymbol, .i64 vector] := rfl
  have dropped : (payoutCallStack asset vector stack).drop 3 = stack := rfl
  dsimp [transferWrapperType, payoutCallType, caller, parent] at step
  rw [inputs] at step
  simpa [SorobanLean.Wasm.Value.type, noLocals, body, bound, dropped, payoutCaller, transferFrame]
    using step

private def payoutStops (step : VM.State GuestLedger.State → VM.Step GuestLedger.State)
    (before resumed : VM.State GuestLedger.State) (trap : Trap) : Prop :=
  ∃ count final, VM.Terminates step before count (.error trap) final ∧
    final.inst = resumed.inst ∧ final.host = resumed.host

private def payoutOutcome (step : VM.State GuestLedger.State → VM.Step GuestLedger.State)
    (before resumed : VM.State GuestLedger.State) (reply : VM.Result) : Prop :=
  match reply with
  | .error trap => payoutStops step before resumed trap
  | .ok (some (.i64 word)) =>
    if word &&& 255 = 2 then VM.Advances step before resumed
    else payoutStops step before resumed .unreachable
  | _ => False

private theorem acceptedPayout
    {step : VM.State GuestLedger.State → VM.Step GuestLedger.State}
    {before resumed : VM.State GuestLedger.State} {reply : VM.Result} {word : GuestObjects.Word}
    (outcome : payoutOutcome step before resumed reply)
    (response : reply = .ok (some (.i64 word))) (tag : word &&& 255 = 2) :
    VM.Advances step before resumed := by
  subst reply
  change (if word &&& 255 = 2 then VM.Advances step before resumed
    else payoutStops step before resumed .unreachable) at outcome
  rw [ite_eq_left tag] at outcome
  exact outcome

private theorem prependPayoutOutcome
    {step : VM.State GuestLedger.State → VM.Step GuestLedger.State}
    {before middle resumed : VM.State GuestLedger.State} {reply : VM.Result}
    (advanced : VM.Advances step before middle) (called : payoutOutcome step middle resumed reply) :
    payoutOutcome step before resumed reply := by
  have prependStop (trap : Trap) (stopped : payoutStops step middle resumed trap) :
      payoutStops step before resumed trap := by
    obtain ⟨_, final, tail, inst, state⟩ := stopped
    obtain ⟨count, whole⟩ := advanced.thenTerminates tail
    exact ⟨count, final, whole, inst, state⟩
  cases reply with
  | error trap => exact prependStop trap called
  | ok result =>
    cases result with
    | none => exact called
    | some value =>
      cases value with
      | i32 _ => exact called
      | i64 word =>
        by_cases valid : word &&& 255 = 2
        · simp only [payoutOutcome, ite_eq_left valid] at called ⊢
          exact advanced.trans called
        · simp only [payoutOutcome, ite_eq_right valid] at called ⊢
          exact prependStop .unreachable called

/-- From the checked call instruction, the linked payout wrapper passes the
child result through the real Void tag assertion. Void resumes the parent
with its previous stack, code, and locals. A non-Void word traps with
unreachable. A child trap leaves before the assertion. Both failure outcomes
give the exact VM memory and host state at this frame boundary.

The typed transfer arguments must be ready on the stack at the start. These
effects precede any rollback by an enclosing invocation. -/
theorem payoutReturnsToCaller
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : transferChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (localsAvailable : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (rest : List Instr)
    (stack : List SorobanLean.Wasm.Value)
    (asset vector : GuestObjects.Word) (assetId : Auth.ContractId)
    (receiver : StellarAsset.Address) (amount : BitVec 128)
    (target : GuestObjects.readAddress state.host.objects (GuestObjects.canonicalObjectWord asset) =
      .ok (.contractAddress assetId))
    (arguments : GuestObjects.readVector state.host.objects (GuestObjects.canonicalObjectWord vector) =
      .ok [.contractAddress ctx.contractId, receiver.value, .int128 .signed amount]) :
    let parent := payoutCaller state rest stack
    let before := { state with frame := { parent with
      code := .call 138 :: rest, stack := payoutCallStack asset vector stack } }
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    let step := VM.step pool.core guestHost limits
    let reply := dispatchReply runChild (payoutRequest assetId ctx.contractId receiver amount)
      state.host state.inst.memory
    let resumed := applyPayoutReply { state with frame := parent } reply
    payoutOutcome step before resumed reply.result := by
  let parent := payoutCaller state rest stack
  let activated := { state with
    frame := { result := none }
    callers := parent :: state.callers }
  let runChild := LinkedLedger.runChild registry ctx fuel depth
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  let reply := dispatchReply runChild (payoutRequest assetId ctx.contractId receiver amount)
    state.host state.inst.memory
  have entered := enter_payout_wrapper pool.core guestHost checked limits localsAvailable
    state rest stack asset vector
  have execution := payoutDispatch pool checked registry ctx fuel depth limits
    activated asset vector assetId receiver amount target arguments
  dsimp only [payoutOutcome] at entered execution ⊢
  obtain ⟨_, forwarded, invoked⟩ := execution
  have preCall := VM.Advances.next entered forwarded
  have replyResult : (dispatchReply runChild (payoutRequest assetId ctx.contractId receiver amount)
      activated.host activated.inst.memory).result = reply.result := rfl
  rw [replyResult] at invoked
  cases outcome : reply.result with
  | error trap =>
    rw [outcome] at invoked
    obtain ⟨count, run⟩ := preCall.thenTerminates (.done invoked)
    exact ⟨count, _, run, rfl, rfl⟩
  | ok added =>
    obtain ⟨word, rfl⟩ := dispatchReply_ok_word runChild
      (payoutRequest assetId ctx.contractId receiver amount) state.host state.inst.memory added outcome
    rw [outcome] at invoked
    let ready := transferFrame (applyPayoutReply activated reply) asset vector [] []
    have advanced : VM.Advances (VM.step pool.core guestHost limits) _ (testPayoutWord ready word) :=
      preCall.trans (.next invoked .refl)
    dsimp only
    split
    · rename_i accepted
      have guard := accepts_payout_word pool.core guestHost limits ready word accepted
      exact advanced.trans (guard.trans (.next rfl .refl))
    · rename_i rejected
      obtain ⟨_, guard⟩ := rejects_payout_word pool.core guestHost limits ready word rejected
      obtain ⟨count, run⟩ := advanced.thenTerminates guard
      exact ⟨count, _, run, rfl, rfl⟩


private abbrev Word := GuestObjects.Word

private def payoutVectorImport : Import := ⟨"v", "g", 1⟩

private def payoutVectorImportType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def payoutVectorHelperType : FuncType := ⟨#[.i32, .i32], some .i64⟩

private def packVectorU32 (localIndex : Nat) : List Instr :=
  [.localGet localIndex, .numeric (.extendI32 false), .const (.i64 32),
    .numeric (.bin .i64 .shl), .const (.i64 4), .numeric (.bin .i64 .or)]

private def payoutVectorHelper : List Instr :=
  packVectorU32 0 ++ packVectorU32 1 ++ [.call 24]

private def hasPayoutVectorHelper : List Instr → Bool
  | [.localGet 0, .numeric (.extendI32 false), .const (.i64 shiftA),
      .numeric (.bin .i64 .shl), .const (.i64 tagA), .numeric (.bin .i64 .or),
      .localGet 1, .numeric (.extendI32 false), .const (.i64 shiftB),
      .numeric (.bin .i64 .shl), .const (.i64 tagB), .numeric (.bin .i64 .or), .call 24] =>
    decide (shiftA = 32 ∧ tagA = 4 ∧ shiftB = 32 ∧ tagB = 4)
  | _ => false

/-- Check the payout's vector helper and its exact v/g import ABI. -/
def vectorChecked (wasm : Module) : Bool :=
  (functionAt wasm 75).any (fun fn => fn.locals.isEmpty && hasPayoutVectorHelper fn.body) &&
  (VM.functionType wasm 75).toOption == some payoutVectorHelperType &&
  decide (24 < wasm.imports.size ∧ wasm.imports[24]? = some payoutVectorImport ∧
    (VM.functionType wasm 24).toOption = some payoutVectorImportType)

private theorem vectorHelper_of_checked (wasm : Module)
    (checked : vectorChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 75 ∧ wasm.functions[75 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 75 = .ok payoutVectorHelperType ∧ fn.locals = #[] ∧
      fn.body = payoutVectorHelper := by
  simp only [vectorChecked, Bool.and_eq_true, beq_iff_eq] at checked
  obtain ⟨⟨helper, typeCheck⟩, _⟩ := checked
  have defined : wasm.imports.size ≤ 75 := by
    by_cases isImport : 75 < wasm.imports.size
    · simp [functionAt, isImport] at helper
    · exact Nat.le_of_not_gt isImport
  have signature : VM.functionType wasm 75 = .ok payoutVectorHelperType := by
    cases ty : VM.functionType wasm 75 <;> simp_all [Except.toOption]
  simp [functionAt, Nat.not_lt.mpr defined] at helper
  cases found : wasm.functions[75 - wasm.imports.size]? with
  | none => simp [found] at helper
  | some fn =>
    have ⟨empty, code⟩ : fn.locals.isEmpty = true ∧ hasPayoutVectorHelper fn.body = true := by
      simpa [found] using helper
    refine ⟨fn, defined, rfl, signature, Array.empty_of_isEmpty empty, ?_⟩
    unfold hasPayoutVectorHelper at code
    split at code
    · rename_i _ shiftA tagA shiftB tagB concrete
      obtain ⟨rfl, rfl, rfl, rfl⟩ := of_decide_eq_true code
      rw [concrete]
      rfl
    · contradiction

private theorem packedVectorU32 (bits : BitVec 32) :
    (bits.setWidth 64 <<< 32) ||| 4 = Value.fromU32 bits := by
  apply BitVec.eq_of_toNat_eq
  simp only [Value.fromU32_nat, BitVec.toNat_or, BitVec.toNat_shiftLeft, BitVec.toNat_setWidth]
  have input : bits.toNat < 2^32 := bits.isLt
  have shifted : (bits.toNat <<< 32) < 2^64 := by
    rw [Nat.shiftLeft_eq]
    omega
  rw [Nat.mod_eq_of_lt (by omega : bits.toNat < 2^64), Nat.mod_eq_of_lt shifted]
  simp only [show (4 : BitVec 64).toNat = 4 from rfl]
  rw [← Nat.shiftLeft_add_eq_or_of_lt (by decide : 4 < 2^32), Nat.shiftLeft_eq]

private def encodedPayoutArguments (pool : Auth.ContractId) (receiver : StellarAsset.Address)
    (amount : BitVec 128) (senderWire payerWire amountWire : Word) : List GuestObjects.VectorEntry :=
  [⟨.contractAddress pool, some senderWire⟩, ⟨receiver.value, some payerWire⟩,
    ⟨.int128 .signed amount, some amountWire⟩]

private def payoutVectorInput (state : GuestLedger.State) (objects : GuestObjects.Table) (pool : Auth.ContractId)
    (receiver : StellarAsset.Address) (amount : BitVec 128) (senderWire payerWire amountWire : Word) :
    GuestLedger.State :=
  {state with objects := objects.push (.vector (encodedPayoutArguments pool receiver amount senderWire payerWire amountWire))}

private def payoutAmountObjects (objects : GuestObjects.Table) (high low : Word) : GuestObjects.Table :=
  if LendingSupply.ReceiptEncoding.needsObject high low = 0#32 then objects
  else objects.push (.int128 .signed (high ++ low))

private theorem allocatePayoutVector (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (start : BitVec 32) (assetIndex : Nat) (assetId : Auth.ContractId)
    (receiver : StellarAsset.Address) (amount : BitVec 128) (senderWire payerWire amountWire : Word)
    (tokenPresent : state.objects[assetIndex]? = some (.contractAddress assetId))
    (decodedSender : GuestInt256.decode state.objects senderWire = .ok (.contractAddress ctx.contractId))
    (decodedReceiver : GuestInt256.decode state.objects payerWire = .ok receiver.value)
    (decodedAmount : GuestInt256.decode state.objects amountWire = .ok (.int128 .signed amount))
    (room : state.objects.size < 2^31)
    (stored : GuestValueMemory.readWords memory start.toNat 3 = .ok [senderWire, payerWire, amountWire]) :
    let entries := encodedPayoutArguments ctx.contractId receiver amount senderWire payerWire amountWire
    let objects := state.objects.push (.vector entries)
    let wire := GuestObjects.reference state.objects.size 75
    GuestLedger.invoke ctx payoutVectorImport #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 (3#32))]
        memory state = ⟨.ok (some (.i64 wire)), memory, { state with objects }⟩ ∧
      GuestObjects.readAddress objects (GuestObjects.canonicalObjectWord
        (GuestObjects.reference assetIndex 77)) = .ok (.contractAddress assetId) ∧
      GuestObjects.readVector objects (GuestObjects.canonicalObjectWord wire) =
        .ok [.contractAddress ctx.contractId, receiver.value, .int128 .signed amount] := by
  dsimp only
  have contents : GuestVector.readFromMemory state.objects memory start.toNat (3#32).toNat =
      .ok (encodedPayoutArguments ctx.contractId receiver amount senderWire payerWire amountWire) := by
    simp [GuestVector.readFromMemory, stored, GuestVector.readEntry, decodedSender,
      decodedReceiver, decodedAmount, encodedPayoutArguments, Bind.bind, Except.bind,
      Except.mapError, Pure.pure]
    rfl
  have reply := GuestVector.new_from_memory_wire state.objects memory start (3#32) _ contents room
  have routed : GuestLedger.route payoutVectorImport = some .vector := rfl
  have prior := Array.getElem?_eq_some_iff.mp tokenPresent
  have tokenRoom : assetIndex < 2^31 := Nat.lt_trans prior.1 room
  have tokenStillPresent :
      (state.objects.push (.vector
        (encodedPayoutArguments ctx.contractId receiver amount senderWire payerWire amountWire)))[assetIndex]? =
        some (.contractAddress assetId) :=
    (Array.getElem?_push_lt prior.1).trans (congrArg some prior.2)
  refine ⟨?_, ?_, ?_⟩
  · change GuestVector.invoke payoutVectorImport _ _ _ = _ at reply
    simp only [GuestLedger.invoke, routed, reply]
  · simp [GuestObjects.readAddress, GuestObjects.lookup_reference _ _ _ tokenRoom,
      tokenStillPresent, GuestObjects.Object.tag, Pure.pure, Except.pure]
  · simp [GuestObjects.readVector, GuestObjects.vectorEntries, GuestObjects.lookup_reference _ _ _ room,
      encodedPayoutArguments, GuestObjects.Object.tag, Bind.bind, Except.bind, Except.map,
      Pure.pure, Except.pure]


private def vectorOperandFrame (state : VM.State σ) (code : List Instr)
    (stack : List SorobanLean.Wasm.Value := []) : VM.State σ :=
  { state with frame := { state.frame with code, stack } }

private theorem placePayoutVectorOperands (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (rest : List Instr)
    (asset : Word) (base : BitVec 32)
    (assetLocal : state.frame.locals[0]? = some (.i64 asset))
    (baseLocal : state.frame.locals[6]? = some (.i32 base)) :
    VM.Advances (VM.step wasm guestHost limits)
      (vectorOperandFrame state (payoutVectorOperands ++ rest))
      (vectorOperandFrame state rest [.i32 3, .i32 (base + 24), .i64 transferSymbol, .i64 asset]) := by
  let following := [.const (SorobanLean.Wasm.Value.i32 24), .numeric (.bin .i32 .add),
    .const (.i32 3)] ++ rest
  let afterAsset := .const (.i64 transferSymbol) :: .localGet 6 :: following
  have loadAsset : VM.step wasm guestHost limits
      (vectorOperandFrame state (payoutVectorOperands ++ rest)) =
          .next (vectorOperandFrame state afterAsset [.i64 asset]) := by
    have loaded := VM.local_get_step wasm guestHost limits (vectorOperandFrame state []) afterAsset 0
    simpa [vectorOperandFrame, payoutVectorOperands, afterAsset, following, assetLocal] using loaded
  have loadBase : VM.step wasm guestHost limits
      (vectorOperandFrame state (.localGet 6 :: following) [.i64 transferSymbol, .i64 asset]) =
          .next (vectorOperandFrame state following [.i32 base, .i64 transferSymbol, .i64 asset]) := by
    have loaded := VM.local_get_step wasm guestHost limits
      (vectorOperandFrame state [] [.i64 transferSymbol, .i64 asset]) following 6
    simpa [vectorOperandFrame, baseLocal] using loaded
  exact .next loadAsset (.next rfl (.next loadBase (.next rfl (.next rfl (.next rfl .refl)))))

private theorem runPayoutVectorHelper (wasm : Module) (guestHost : VM.Host σ)
    (checked : vectorChecked wasm = true) (limits : VM.LimitsConfig)
    (enough : 2 ≤ limits.locals) (state : VM.State σ) (rest : List Instr)
    (start : BitVec 32) (asset vector : Word) (next : σ)
    (reply : guestHost payoutVectorImport #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 (3#32))]
      state.inst.memory state.host = ⟨.ok (some (.i64 vector)), state.inst.memory, next⟩) :
    VM.Advances (VM.step wasm guestHost limits)
      (vectorOperandFrame state (.call 75 :: rest)
        [.i32 3, .i32 start, .i64 transferSymbol, .i64 asset])
      (vectorOperandFrame { state with «host» := next } rest
        [.i64 vector, .i64 transferSymbol, .i64 asset]) := by
  let step := VM.step wasm guestHost limits
  obtain ⟨fn, defined, found, signature, noLocals, body⟩ := vectorHelper_of_checked wasm checked
  obtain ⟨isImport, imported, importChecked⟩ := of_decide_eq_true (Bool.and_eq_true_iff.mp checked).2
  have importType : VM.functionType wasm 24 = .ok payoutVectorImportType := by
    cases type : VM.functionType wasm 24 <;> simp_all [Except.toOption]
  let before := vectorOperandFrame state (.call 75 :: rest)
    [.i32 3, .i32 start, .i64 transferSymbol, .i64 asset]
  let parent := (vectorOperandFrame state rest [.i64 transferSymbol, .i64 asset]).frame
  let locals : Array SorobanLean.Wasm.Value := #[.i32 start, .i32 3]
  let activated : VM.State σ := { state with
    frame := { result := some .i64, locals, code := payoutVectorHelper }
    callers := parent :: state.callers }
  have entered : step before = .next activated := by
    have enter := VM.call_defined_step wasm guestHost limits before rest 75
      payoutVectorHelperType fn defined found signature
    have bound : ¬ 2 > limits.locals := Nat.not_lt.mpr enough
    simpa [step, before, activated, parent, locals, vectorOperandFrame, payoutVectorHelperType,
      SorobanLean.Wasm.Value.type, bound, noLocals, body] using enter
  let atImport := vectorOperandFrame activated [.call 24]
    [.i64 (Value.fromU32 (3#32)), .i64 (Value.fromU32 start)]
  have packed : VM.Advances step activated atImport := by
    change VM.Advances step activated
      (vectorOperandFrame activated [.call 24] [.i64 (Value.fromU32 (3#32)), .i64 (Value.fromU32 start)])
    rw [← packedVectorU32 start]
    exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
      (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))))))))
  let vectorDone := vectorOperandFrame { activated with «host» := next } [] [.i64 vector]
  have called : step atImport = .next vectorDone := by
    have call := VM.call_import_step wasm guestHost limits atImport [] 24
      payoutVectorImportType payoutVectorImport isImport imported importType
    have input : (List.take #[ValType.i64, .i64].size
        [SorobanLean.Wasm.Value.i64 (Value.fromU32 (3#32)), .i64 (Value.fromU32 start)]).reverse.toArray =
        #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 (3#32))] := rfl
    simpa [step, atImport, vectorDone, vectorOperandFrame, activated, payoutVectorImportType,
      input, reply, SorobanLean.Wasm.Value.type] using call
  have returned : step vectorDone =
      .next (vectorOperandFrame { state with «host» := next } rest
        [.i64 vector, .i64 transferSymbol, .i64 asset]) := by
    have ended := VM.end_function_step wasm guestHost limits vectorDone rfl
    simpa [step, vectorDone, activated, parent, vectorOperandFrame,
      SorobanLean.Wasm.Value.type] using ended
  exact .next entered (packed.trans (.next called (.next returned .refl)))

/-- Starting just after the checked payout copy loop, the Pool builds a fresh
argument vector at its actual v/g call. The three individual guest-memory words
decode as the Pool sender, receiver, and signed i128 amount. The helper returns to
the token-call instruction with the correct vector on the original stack. -/
theorem buildsPayoutVector
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : transferChecked pool.core = true)
    (vectorChecked : vectorChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (enough : 2 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (base : BitVec 32)
    (assetIndex : Nat) (assetId : Auth.ContractId) (receiver : StellarAsset.Address)
    (amount : BitVec 128) (senderWire payerWire amountWire : Word)
    (baseLocal : state.frame.locals[6]? = some (.i32 base))
    (assetLocal : state.frame.locals[0]? = some (.i64 (GuestObjects.reference assetIndex 77)))
    (tokenPresent : state.host.objects[assetIndex]? = some (.contractAddress assetId))
    (decodedSender : GuestInt256.decode state.host.objects senderWire = .ok (.contractAddress ctx.contractId))
    (decodedReceiver : GuestInt256.decode state.host.objects payerWire = .ok receiver.value)
    (decodedAmount : GuestInt256.decode state.host.objects amountWire = .ok (.int128 .signed amount))
    (room : state.host.objects.size < 2^31)
    (stored : GuestValueMemory.readWords state.inst.memory (base + 24).toNat 3 =
      .ok [senderWire, payerWire, amountWire]) :
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    let asset := GuestObjects.reference assetIndex 77
    ∃ fn rest vector next, functionAt pool.core 58 = some fn ∧
      payoutCopyTail fn.body = some (payoutVectorOperands ++ .call 75 :: .call 138 :: rest) ∧
      next = payoutVectorInput state.host state.host.objects ctx.contractId
        receiver amount senderWire payerWire amountWire ∧
      VM.Advances (VM.step pool.core guestHost limits)
        (vectorOperandFrame state (payoutVectorOperands ++ .call 75 :: .call 138 :: rest))
        (vectorOperandFrame { state with «host» := next } (.call 138 :: rest)
          [.i64 vector, .i64 transferSymbol, .i64 asset]) ∧
      GuestObjects.readAddress next.objects (GuestObjects.canonicalObjectWord asset) =
        .ok (.contractAddress assetId) ∧
      GuestObjects.readVector next.objects (GuestObjects.canonicalObjectWord vector) =
        .ok [.contractAddress ctx.contractId, receiver.value, .int128 .signed amount] := by
  have memoryExported := (Bool.and_eq_true_iff.mp checked).2
  have helpers := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp
    (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1).1).1
  obtain ⟨fn, rest, found, copyTail⟩ := payout_copy_tail_of_checked pool.core helpers
  let runChild := LinkedLedger.runChild registry ctx fuel depth
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  let start := base + 24
  let argv : Array SorobanLean.Wasm.Value := #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 (3#32))]
  let asset := GuestObjects.reference assetIndex 77
  let vector := GuestObjects.reference state.host.objects.size 75
  let next : GuestLedger.State := payoutVectorInput state.host state.host.objects ctx.contractId receiver amount senderWire payerWire amountWire
  obtain ⟨allocated, target, arguments⟩ := allocatePayoutVector ctx state.host state.inst.memory
    start assetIndex assetId receiver amount senderWire payerWire amountWire
    tokenPresent decodedSender decodedReceiver decodedAmount room stored
  have notSigned : state.host.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.host.objects payoutVectorImport argv) = none := by
    cases state.host.signedAuthorization <;> rfl
  have dispatched := LinkedLedger.contractFrameHost_ledger pool.interfaceVersion.protocol pool.core ctx
    runChild payoutVectorImport argv state.inst.memory state.host memoryExported (by decide)
    (by decide) (.inl (by decide)) (by decide) notSigned
  have reply : guestHost payoutVectorImport argv state.inst.memory state.host =
      ⟨.ok (some (.i64 vector)), state.inst.memory, next⟩ := dispatched.trans allocated
  have operands := placePayoutVectorOperands pool.core guestHost limits state
    (.call 75 :: .call 138 :: rest) asset base assetLocal baseLocal
  have built := runPayoutVectorHelper pool.core guestHost vectorChecked limits enough state
    (.call 138 :: rest) start asset vector next reply
  exact ⟨fn, rest, vector, next, found, copyTail, rfl, operands.trans built, target, arguments⟩


/-- The checked continuation just after the payout copy loop constructs the
argument vector, invokes the linked token transfer with the typed values,
and executes the wrapper's Void assertion and return. The theorem follows
the actual child result and also covers a trap after the vector allocation.

The three independent scratch words and the asset handle are the inputs.
The earlier copy and amount encoder are outside this trace. -/
theorem payoutFromMemory
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : transferChecked pool.core = true)
    (vectorChecked : vectorChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (enough : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (base : BitVec 32)
    (assetIndex : Nat) (assetId : Auth.ContractId) (receiver : StellarAsset.Address)
    (amount : BitVec 128) (senderWire payerWire amountWire : Word)
    (baseLocal : state.frame.locals[6]? = some (.i32 base))
    (assetLocal : state.frame.locals[0]? = some (.i64 (GuestObjects.reference assetIndex 77)))
    (tokenPresent : state.host.objects[assetIndex]? = some (.contractAddress assetId))
    (decodedSender : GuestInt256.decode state.host.objects senderWire = .ok (.contractAddress ctx.contractId))
    (decodedReceiver : GuestInt256.decode state.host.objects payerWire = .ok receiver.value)
    (decodedAmount : GuestInt256.decode state.host.objects amountWire = .ok (.int128 .signed amount))
    (room : state.host.objects.size < 2^31)
    (stored : GuestValueMemory.readWords state.inst.memory (base + 24).toNat 3 =
      .ok [senderWire, payerWire, amountWire]) :
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    ∃ fn rest next, functionAt pool.core 58 = some fn ∧
      payoutCopyTail fn.body = some (payoutVectorOperands ++ .call 75 :: .call 138 :: rest) ∧
      next = payoutVectorInput state.host state.host.objects ctx.contractId
        receiver amount senderWire payerWire amountWire ∧
      let reply := dispatchReply runChild (payoutRequest assetId ctx.contractId receiver amount)
        next state.inst.memory
      let resumed := applyPayoutReply { state with frame := payoutCaller state rest [] } reply
      payoutOutcome (VM.step pool.core guestHost limits)
        (vectorOperandFrame state (payoutVectorOperands ++ .call 75 :: .call 138 :: rest))
        resumed reply.result := by
  have vectorLocals : 2 ≤ limits.locals := by omega
  obtain ⟨fn, rest, vector, next, found, tail, vectorObjects, built, target, arguments⟩ :=
    buildsPayoutVector pool checked vectorChecked registry ctx fuel depth limits
      vectorLocals state base assetIndex assetId receiver amount senderWire payerWire amountWire
      baseLocal assetLocal tokenPresent decodedSender decodedReceiver decodedAmount room stored
  have called := payoutReturnsToCaller pool checked registry ctx fuel depth limits
    enough { state with «host» := next } rest []
    (GuestObjects.reference assetIndex 77) vector assetId receiver amount target arguments
  exact ⟨fn, rest, next, found, tail, vectorObjects, prependPayoutOutcome built called⟩


private abbrev payoutCopyLoop : Instr := LendingSupply.ThreeWordCopy.loopInstr 5 6

/-- Check the exact inner loop and its two eight-byte memory operations. -/
def copyChecked (wasm : Module) : Bool :=
  (functionAt wasm 58).any (fun fn =>
    (payoutCopySegment fn.body).any (LendingSupply.ThreeWordCopy.loopChecked 5 6))

private theorem copy_segment_of_checked (wasm : Module)
    (checked : copyChecked wasm = true) :
    ∃ fn tail, functionAt wasm 58 = some fn ∧
      payoutCopySegment fn.body = some (payoutCopyLoop :: tail) := by
  unfold copyChecked at checked
  cases helper : functionAt wasm 58 with
  | none => simp [helper] at checked
  | some fn =>
    have accepted : (payoutCopySegment fn.body).any
        (LendingSupply.ThreeWordCopy.loopChecked 5 6) = true := by
      simpa [helper] using checked
    cases found : payoutCopySegment fn.body with
    | none => simp [found] at accepted
    | some code =>
      have good : LendingSupply.ThreeWordCopy.loopChecked 5 6 code = true := by
        simpa [found] using accepted
      obtain ⟨tail, rfl⟩ := LendingSupply.ThreeWordCopy.checked_loop good
      exact ⟨fn, tail, rfl, found⟩

/-- Live local values of the released payout helper after scratch allocation. -/
structure PayoutCopyInputs where
  asset : Word
  sender : Word
  receiver : Word
  low : Word
  high : Word
  base : BitVec 32

private def PayoutCopyInputs.locals (inputs : PayoutCopyInputs) (cursor : BitVec 32) :
    Array SorobanLean.Wasm.Value :=
  #[.i64 inputs.asset, .i64 inputs.sender, .i64 inputs.receiver,
    .i64 inputs.low, .i64 inputs.high, .i32 cursor, .i32 inputs.base]

private def copyFrame (state : VM.State σ) (inputs : PayoutCopyInputs) (cursor : BitVec 32)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value) (labels : List VM.Label) : VM.State σ :=
  let locals := inputs.locals cursor
  { state with frame := { state.frame with code, stack, locals, labels } }

/-- The checked Pool inner copy loop moves the three individual payout Vals to
the exact argument-vector scratch range. It finishes at the checked helper
continuation, changes only memory and the loop cursor, and preserves the host
state and caller stack. The source words are already present at entry. -/
theorem copiesPayoutWords
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : copyChecked pool.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (inputs : PayoutCopyInputs) (memory : MemoryState) (amountWire : Word)
    (visible : state.inst.memory = some memory)
    (bounds : inputs.base.toNat + 48 ≤ memory.bytes.size)
    (range : inputs.base.toNat + 48 < 2^32)
    (words : GuestValueMemory.readWords (some memory) inputs.base.toNat 3 =
      .ok [inputs.sender, inputs.receiver, amountWire]) :
    ∃ fn tail written, functionAt pool.core 58 = some fn ∧
      payoutCopySegment fn.body = some (payoutCopyLoop :: tail) ∧
      GuestValueMemory.readWords (some written) (inputs.base + 24).toNat 3 =
        .ok [inputs.sender, inputs.receiver, amountWire] ∧
      VM.Advances (VM.step pool.core guestHost limits)
        (copyFrame state inputs 0 (payoutCopyLoop :: tail) [] state.frame.labels)
        (copyFrame { state with inst := { state.inst with memory := some written } }
          inputs 24 tail [] state.frame.labels) := by
  obtain ⟨fn, tail, found, segment⟩ := copy_segment_of_checked pool.core checked
  let initial := copyFrame state inputs 0 (payoutCopyLoop :: tail) [] state.frame.labels
  obtain ⟨written, destination, copied⟩ := LendingSupply.ThreeWordCopy.copies_three_words
    pool.core guestHost limits initial 5 6 inputs.base tail memory inputs.sender inputs.receiver amountWire
    rfl rfl rfl rfl (by decide) visible bounds range words
  exact ⟨fn, tail, written, found, segment, destination, copied⟩


/-- The released copy loop, vector helper, linked token transfer, and wrapper
return share a single interpreter trace. The three payout Vals are supplied
in the source scratch slots before the loop. The amount must decode to the
helper's two signed limbs. The trace preserves the child's actual result and
does not assume that the transfer succeeds. -/
theorem payoutFromScratch
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (copyChecked : copyChecked pool.core = true)
    (checked : transferChecked pool.core = true)
    (vectorChecked : vectorChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (enough : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (inputs : PayoutCopyInputs) (memory : MemoryState)
    (assetIndex : Nat) (assetId : Auth.ContractId) (receiver : StellarAsset.Address) (amountWire : Word)
    (assetWire : inputs.asset = GuestObjects.reference assetIndex 77)
    (tokenPresent : state.host.objects[assetIndex]? = some (.contractAddress assetId))
    (decodedSender : GuestInt256.decode state.host.objects inputs.sender = .ok (.contractAddress ctx.contractId))
    (decodedReceiver : GuestInt256.decode state.host.objects inputs.receiver = .ok receiver.value)
    (decodedAmount : GuestInt256.decode state.host.objects amountWire =
      .ok (.int128 .signed (inputs.high ++ inputs.low)))
    (room : state.host.objects.size < 2^31)
    (visible : state.inst.memory = some memory)
    (bounds : inputs.base.toNat + 48 ≤ memory.bytes.size)
    (range : inputs.base.toNat + 48 < 2^32)
    (words : GuestValueMemory.readWords (some memory) inputs.base.toNat 3 =
      .ok [inputs.sender, inputs.receiver, amountWire]) :
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    ∃ fn rest written next, functionAt pool.core 58 = some fn ∧
      let tail := payoutVectorOperands ++ .call 75 :: .call 138 :: rest
      payoutCopySegment fn.body = some (payoutCopyLoop :: tail) ∧
      next = payoutVectorInput state.host state.host.objects ctx.contractId
        receiver (inputs.high ++ inputs.low) inputs.sender inputs.receiver amountWire ∧
      let copied := copyFrame { state with inst := { state.inst with memory := some written } }
        inputs 24 [] [] state.frame.labels
      let reply := dispatchReply runChild
        (payoutRequest assetId ctx.contractId receiver (inputs.high ++ inputs.low)) next copied.inst.memory
      let resumed := applyPayoutReply { copied with frame := payoutCaller copied rest [] } reply
      payoutOutcome (VM.step pool.core guestHost limits)
        (copyFrame state inputs 0 (payoutCopyLoop :: tail) [] state.frame.labels)
        resumed reply.result := by
  let runChild := LinkedLedger.runChild registry ctx fuel depth
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  obtain ⟨fn, tail, written, found, loopBody, actualWords, copied⟩ :=
    copiesPayoutWords pool copyChecked guestHost limits state inputs memory amountWire
      visible bounds range words
  let after := copyFrame { state with inst := { state.inst with memory := some written } }
    inputs 24 [] [] state.frame.labels
  have baseLocal : after.frame.locals[6]? = some (.i32 inputs.base) := rfl
  have assetLocal : after.frame.locals[0]? = some (.i64 (GuestObjects.reference assetIndex 77)) := by
    change some (SorobanLean.Wasm.Value.i64 inputs.asset) = _
    rw [assetWire]
  obtain ⟨same, rest, next, function, suffix, vectorObjects, called⟩ :=
    payoutFromMemory pool checked vectorChecked registry ctx fuel depth limits enough after
      inputs.base assetIndex assetId receiver (inputs.high ++ inputs.low) inputs.sender inputs.receiver amountWire
      baseLocal assetLocal tokenPresent decodedSender decodedReceiver decodedAmount room actualWords
  have sameFunction : same = fn := Option.some.inj (function.symm.trans found)
  subst same
  unfold payoutCopyTail at suffix
  rw [loopBody] at suffix
  have sameTail : tail = payoutVectorOperands ++ .call 75 :: .call 138 :: rest := Option.some.inj suffix
  subst tail
  exact ⟨fn, rest, written, next, found, loopBody, vectorObjects, prependPayoutOutcome copied called⟩

private theorem storedScratchWord (memory : MemoryState) (base offset : BitVec 32) (wire : Word)
    (bytes : Memory.LinearMemory)
    (stored : Memory.store memory.bytes base offset 8 wire = .ok bytes) :
    ({memory with bytes} : MemoryState) =
      LendingSupply.ThreeWordCopy.putScratchWord memory (base.toNat + offset.toNat) wire := by
  by_cases bounds : base.toNat + offset.toNat + 8 ≤ memory.bytes.size
  · simp only [Memory.store, Memory.effectiveAddress, bounds, ↓reduceIte] at stored
    rw [← Except.ok.inj stored]
    rfl
  · simp [Memory.store, Memory.effectiveAddress, bounds] at stored

open LendingSupply.ThreeWordCopy in
private theorem readPayoutSources (memory : MemoryState) (base : BitVec 32)
    (sender receiver amount : Word) (amountBytes payerBytes finalBytes : Memory.LinearMemory)
    (storedAmount : Memory.store memory.bytes base 16 8 amount = .ok amountBytes)
    (storedPayer : Memory.store amountBytes base 8 8 receiver = .ok payerBytes)
    (storedSender : Memory.store payerBytes base 0 8 sender = .ok finalBytes)
    (bounds : base.toNat + 24 ≤ memory.bytes.size) (range : base.toNat + 24 < 2^32) :
    GuestValueMemory.readWords (some {memory with bytes := finalBytes}) base.toNat 3 =
      .ok [sender, receiver, amount] := by
  let start := base.toNat
  let amountMemory := {memory with bytes := amountBytes}
  let payerMemory := {memory with bytes := payerBytes}
  let result := {memory with bytes := finalBytes}
  have amountSize : amountMemory.bytes.size = memory.bytes.size := (Memory.store_spec storedAmount).1
  have payerSize : payerMemory.bytes.size = memory.bytes.size :=
    (Memory.store_spec storedPayer).1.trans amountSize
  have finalSize : result.bytes.size = memory.bytes.size :=
    (Memory.store_spec storedSender).1.trans payerSize
  have amountBounds : start + 24 ≤ amountMemory.bytes.size := by rwa [amountSize]
  have payerBounds : start + 24 ≤ payerMemory.bytes.size := by rwa [payerSize]
  have finalBounds : start + 24 ≤ result.bytes.size := by rwa [finalSize]
  have wroteAmount : amountMemory = putScratchWord memory (start + 16) amount :=
    storedScratchWord memory base 16 amount amountBytes storedAmount
  have wrotePayer : payerMemory = putScratchWord amountMemory (start + 8) receiver :=
    storedScratchWord amountMemory base 8 receiver payerBytes storedPayer
  have wroteSender : result = putScratchWord payerMemory start sender :=
    storedScratchWord payerMemory base 0 sender finalBytes storedSender
  have observesSender : scratchWord result start = sender := by
    rw [wroteSender]
    exact scratch_word_written payerMemory start sender (by omega)
  have observesPayer : scratchWord result (start + 8) = receiver := by
    rw [wroteSender, scratch_word_preserved payerMemory (start + 8) start sender (by omega) (.inr (by omega)),
      wrotePayer]
    exact scratch_word_written amountMemory (start + 8) receiver (by omega)
  have observesAmount : scratchWord result (start + 16) = amount := by
    rw [wroteSender,
      scratch_word_preserved payerMemory (start + 16) start sender (by omega) (.inr (by omega)),
      wrotePayer,
      scratch_word_preserved amountMemory (start + 16) (start + 8) receiver (by omega) (.inr (by omega)),
      wroteAmount]
    exact scratch_word_written memory (start + 16) amount bounds
  change GuestValueMemory.readWords (some result) start 3 = .ok [sender, receiver, amount]
  rw [scratch_words result start finalBounds range, observesSender, observesPayer, observesAmount]

private theorem lookupPreservesExisting (table : GuestObjects.Table) (object old : GuestObjects.Object)
    (wire : Word) (found : GuestObjects.lookup table wire = .ok old) :
    GuestObjects.lookup (table.push object) wire = .ok old := by
  by_cases rejected : (Value.minor wire != 0 || (Value.major wire).toNat % 2 != 0) = true
  · simp only [GuestObjects.lookup, rejected, ↓reduceIte, Bind.bind, Except.bind] at found
    contradiction
  · have allowed : (Value.minor wire != 0 || (Value.major wire).toNat % 2 != 0) = false :=
      by rw [Bool.not_eq_true] at rejected; exact rejected
    cases indexed : table[(Value.major wire).toNat / 2]? with
    | none =>
      simp only [GuestObjects.lookup, allowed, Bool.false_eq_true, ↓reduceIte, indexed] at found
      contradiction
    | some held =>
      obtain ⟨inBounds, value⟩ := Array.getElem?_eq_some_iff.mp indexed
      have retained : (table.push object)[(Value.major wire).toNat / 2]? = some held := by
        rw [Array.getElem?_push_lt inBounds, value]
      simpa only [GuestObjects.lookup, allowed, Bool.false_eq_true, ↓reduceIte, indexed, retained,
        Bind.bind, Except.bind] using found

private theorem preservesAddressDecode (table : GuestObjects.Table) (object : GuestObjects.Object)
    (wire : Word) (address : RuntimeVal) (tag : Value.rawTag wire = 77)
    (decoded : GuestInt256.decode table wire = .ok address) :
    GuestInt256.decode (table.push object) wire = .ok address := by
  have lookup (entries : GuestObjects.Table) :
      GuestInt256.decode entries wire = GuestObjects.readAddress entries wire := by
    simp [GuestInt256.decode, tag]
  rw [lookup] at decoded ⊢
  unfold GuestObjects.readAddress at decoded ⊢
  cases found : GuestObjects.lookup table wire with
  | error trap => simp [found, Bind.bind, Except.bind] at decoded
  | ok old =>
    rw [lookupPreservesExisting table object old wire found]
    simpa [found] using decoded

/-- Check the outer scratch initializer and the reset into the exact inner copy. -/
def outerCopyChecked (wasm : Module) : Bool :=
  (functionAt wasm 58).any (fun fn =>
    LendingSupply.ThreeWordCopy.initLoopChecked 5 6 none
      (fn.body.drop Amount.payoutSourceCode.length))

private abbrev payoutRelease : List Instr := Amount.releaseScratch 48 6

private def payoutReleaseChecked (tail : List Instr) : Bool :=
  let remaining := tail.drop (payoutVectorOperands.length + 2)
  LendingSupply.ReceiptSubtraction.checksPrefix payoutRelease remaining &&
    decide (remaining.length = payoutRelease.length)

/-- Check f58's final scratch release and the absence of additional instructions. -/
def returnChecked (wasm : Module) : Bool :=
  (functionAt wasm 58).any (fun fn =>
    decide (fn.body.length = Amount.payoutSourceCode.length + 1) &&
      (payoutCopyTail fn.body).any payoutReleaseChecked)

private theorem payoutReturnShape (wasm : Module) (fn : Function) (rest : List Instr)
    (checked : returnChecked wasm = true) (found : functionAt wasm 58 = some fn)
    (bodyTail : payoutCopyTail fn.body = some (payoutVectorOperands ++ .call 75 :: .call 138 :: rest)) :
    fn.body.length = Amount.payoutSourceCode.length + 1 ∧ rest = payoutRelease := by
  have accepts : decide (fn.body.length = Amount.payoutSourceCode.length + 1) &&
      payoutReleaseChecked (payoutVectorOperands ++ .call 75 :: .call 138 :: rest) = true := by
    simpa [returnChecked, found, bodyTail] using checked
  obtain ⟨bodySize, release⟩ := Bool.and_eq_true_iff.mp accepts
  have drops : (payoutVectorOperands ++ .call 75 :: .call 138 :: rest).drop
      (payoutVectorOperands.length + 2) = rest := rfl
  unfold payoutReleaseChecked at release
  rw [drops] at release
  obtain ⟨matched, length⟩ := Bool.and_eq_true_iff.mp release
  obtain ⟨extra, shape⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix matched
  have size := of_decide_eq_true length
  rw [shape, List.length_append] at size
  have empty : extra = [] := List.length_eq_zero_iff.mp (by omega)
  exact ⟨of_decide_eq_true bodySize, by simp [shape, empty]⟩

open LendingSupply.ThreeWordCopy in
set_option maxHeartbeats 1400000 in
/-- Follow the positive-payout f58 call from the input limbs through the
actual encoder, both copy loops, and the linked token call. On an accepted
Void return, f58 restores its stack global and resumes the original caller.
A rejected child result or an invalid returned tag takes the checked trap. -/
theorem payoutFromCall
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (protocol : pool.interfaceVersion.protocol = 28)
    (amountChecked : Amount.amountChecked pool.core = true)
    (sourceChecked : Amount.sourcesChecked pool.core = true)
    (outerChecked : outerCopyChecked pool.core = true)
    (returnChecked : returnChecked pool.core = true)
    (checked : transferChecked pool.core = true)
    (vectorChecked : vectorChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (localsRoom : 7 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (args : Amount.PayoutSourceArgs) (memory : MemoryState)
    (old : BitVec 32) (tail : List SorobanLean.Wasm.Value) (callRest : List Instr)
    (code : state.frame.code = .call 58 :: callRest) (stack : state.frame.stack = args.operands tail)
    (pointer : state.inst.globals[0]? = some (.i32 old)) (visible : state.inst.memory = some memory)
    (bounds : (old - 48).toNat + 48 ≤ memory.bytes.size)
    (range : (old - 48).toNat + 48 < 2^32)
    (amountBounds : (old - 48 - 16).toNat + 16 ≤ memory.bytes.size)
    (room : state.host.objects.size + 1 < 2^31)
    (assetIndex : Nat) (assetId : Auth.ContractId) (receiver : StellarAsset.Address)
    (assetWire : args.asset = GuestObjects.reference assetIndex 77)
    (assetPresent : state.host.objects[assetIndex]? = some (.contractAddress assetId))
    (senderTag : Value.rawTag args.sender = 77) (receiverTag : Value.rawTag args.receiver = 77)
    (decodedSender : GuestInt256.decode state.host.objects args.sender = .ok (.contractAddress ctx.contractId))
    (decodedReceiver : GuestInt256.decode state.host.objects args.receiver = .ok receiver.value) :
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    let base := old - 48
    ∃ (fn : Function) (outerTail rest : List Instr) (source initialized written : MemoryState)
      (objects : GuestObjects.Table) (amountWire : Word) (next : GuestLedger.State),
      functionAt pool.core 58 = some fn ∧
      let copyTail := payoutVectorOperands ++ .call 75 :: .call 138 :: rest
      let continuation := initLoopInstr 5 6 none copyTail :: outerTail
      fn.body = Amount.payoutSourceCode ++ continuation ∧
      next = payoutVectorInput state.host
        (payoutAmountObjects state.host.objects args.high args.low) ctx.contractId
        receiver (args.high ++ args.low) args.sender args.receiver amountWire ∧
      let start := args.afterStores state base callRest tail continuation objects source
      let inner := innerCopyEntry start 5 6 none copyTail outerTail initialized
      let inputs : PayoutCopyInputs := ⟨args.asset, args.sender, args.receiver, args.low, args.high, base⟩
      let copied := copyFrame {inner with inst := {inner.inst with memory := some written}}
        inputs 24 [] [] inner.frame.labels
      let reply := dispatchReply runChild
        (payoutRequest assetId ctx.contractId receiver (args.high ++ args.low)) next copied.inst.memory
      let resumed := applyPayoutReply {copied with frame := payoutCaller copied rest []} reply
      let returned := applyPayoutReply {state with frame := payoutCaller state callRest tail} reply
      payoutOutcome (VM.step pool.core guestHost limits) state resumed reply.result ∧
      (∀ word, reply.result = .ok (some (.i64 word)) → word &&& 255 = 2 →
        VM.Advances (VM.step pool.core guestHost limits) state returned) := by
  dsimp only
  let runChild := LinkedLedger.runChild registry ctx fuel depth
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  let base := old - 48
  change base.toNat + 48 ≤ memory.bytes.size at bounds
  change base.toNat + 48 < 2^32 at range
  obtain ⟨fn, continuation, wire, objects, header, encoded, amountBytes, payerBytes, finalBytes,
      defined, atIndex, body, amount, allocated, statusStore, wireStore, amountStore, payerStore, senderStore, sourceTrace⟩ :=
    Amount.writesPayoutSources pool amountChecked sourceChecked ctx runChild limits state args memory
      old tail callRest code stack pointer visible (by change base.toNat + 24 ≤ _; omega)
      amountBounds localsRoom (fun _ => by omega)
  have function : functionAt pool.core 58 = some fn := by
    simp [functionAt, Nat.not_lt.mpr defined, atIndex]
  have outerShape : initLoopChecked 5 6 none (fn.body.drop Amount.payoutSourceCode.length) = true := by
    simpa [outerCopyChecked, function] using outerChecked
  rw [body, List.drop_left] at outerShape
  obtain ⟨copyTail, outerTail, continuationShape⟩ := checked_init_loop outerShape
  let source := {memory with bytes := finalBytes}
  let start := args.afterStores state base callRest tail continuation objects source
  have encodedSize : encoded.size = memory.bytes.size :=
    (Memory.store_spec wireStore).1.trans (Memory.store_spec statusStore).1
  have amountSize : amountBytes.size = memory.bytes.size := (Memory.store_spec amountStore).1.trans encodedSize
  have payerSize : payerBytes.size = memory.bytes.size := (Memory.store_spec payerStore).1.trans amountSize
  have finalSize : finalBytes.size = memory.bytes.size := (Memory.store_spec senderStore).1.trans payerSize
  have wordReads : GuestValueMemory.readWords (some source) base.toNat 3 = .ok [args.sender, args.receiver, wire] :=
    readPayoutSources {memory with bytes := encoded} base args.sender args.receiver wire amountBytes payerBytes
      finalBytes amountStore payerStore senderStore (by change base.toNat + 24 ≤ encoded.size; omega) (by omega)
  have initialBounds : base.toNat + 48 ≤ source.bytes.size := by change _ ≤ finalBytes.size; exact finalSize ▸ bounds
  obtain ⟨initialized, _, persisted, sameSize, _, _, initializer⟩ :=
    initializes_three_words pool.core guestHost limits start 5 6 none base copyTail outerTail source
      args.sender args.receiver wire continuationShape rfl rfl rfl (by decide) rfl initialBounds range wordReads
  let inner := innerCopyEntry start 5 6 none copyTail outerTail initialized
  have copyBounds : base.toNat + 48 ≤ initialized.bytes.size := by rwa [sameSize]
  have copySegment : payoutCopySegment fn.body = some (payoutCopyLoop :: copyTail) := by
    rw [body, continuationShape]
    rfl
  have copyChecked : copyChecked pool.core = true := by
    simp [copyChecked, function, copySegment]
    rfl
  have stillAsset : objects[assetIndex]? = some (.contractAddress assetId) := by
    rw [allocated]
    split
    · exact assetPresent
    · obtain ⟨inside, asset⟩ := Array.getElem?_eq_some_iff.mp assetPresent
      rw [Array.getElem?_push_lt inside, asset]
  have stillAddress (addressWire : Word) (address : RuntimeVal) (tag : Value.rawTag addressWire = 77)
      (valid : GuestInt256.decode state.host.objects addressWire = .ok address) :
      GuestInt256.decode objects addressWire = .ok address := by
    rw [allocated]
    split
    · exact valid
    · exact preservesAddressDecode _ _ addressWire address tag valid
  have copyRoom : objects.size < 2^31 := by
    rw [allocated]
    split <;> simp <;> omega
  let inputs : PayoutCopyInputs := ⟨args.asset, args.sender, args.receiver, args.low, args.high, base⟩
  obtain ⟨same, rest, written, next, found, tailShape, vectorObjects, called⟩ :=
    payoutFromScratch pool copyChecked checked vectorChecked registry ctx fuel depth limits (by omega)
      inner inputs initialized assetIndex assetId receiver wire assetWire stillAsset
      (stillAddress _ _ senderTag decodedSender) (stillAddress _ _ receiverTag decodedReceiver)
      amount copyRoom rfl copyBounds range persisted
  have sameFn : same = fn := Option.some.inj (found.symm.trans function)
  subst same
  have sameTail : copyTail = payoutVectorOperands ++ .call 75 :: .call 138 :: rest := by
    rw [copySegment] at tailShape
    exact List.cons.inj (Option.some.inj tailShape) |>.2
  subst copyTail
  have payoutTail : payoutCopyTail fn.body = some (payoutVectorOperands ++ .call 75 :: .call 138 :: rest) := by
    simp [payoutCopyTail, copySegment]
  obtain ⟨exactBodyLength, restCode⟩ := payoutReturnShape pool.core fn rest returnChecked function payoutTail
  have noOuterTail : outerTail = [] := by
    rw [body, continuationShape, List.length_append, List.length_cons] at exactBodyLength
    exact List.length_eq_zero_iff.mp (by omega)
  subst rest
  subst outerTail
  have initializedTrace : VM.Advances (VM.step pool.core guestHost limits) state inner := by
    have startTrace : VM.Advances (VM.step pool.core guestHost limits) state start := by
      simpa only [guestHost, protocol] using sourceTrace
    exact startTrace.trans initializer
  let step := VM.step pool.core guestHost limits
  let copied := copyFrame {inner with inst := {inner.inst with memory := some written}}
    inputs 24 [] [] inner.frame.labels
  let reply := dispatchReply runChild (payoutRequest assetId ctx.contractId receiver (args.high ++ args.low))
    next copied.inst.memory
  let resumed := applyPayoutReply {copied with frame := payoutCaller copied payoutRelease []} reply
  let returned := applyPayoutReply {state with frame := payoutCaller state callRest tail} reply
  have wrapperTrace : payoutOutcome step state resumed reply.result := prependPayoutOutcome initializedTrace called
  have released := Amount.releasesScratch pool.core guestHost amountChecked limits resumed base 48 6 [] [] rfl
  have putBack : base + 48 = old := BitVec.sub_add_cancel _ _
  rw [putBack] at released
  let releaseDone := vectorOperandFrame (Amount.setStackPointer resumed old) []
  let afterIf := {releaseDone with frame := {releaseDone.frame with labels := releaseDone.frame.labels.drop 1}}
  let afterLoop := {afterIf with frame := {afterIf.frame with labels := []}}
  have endedIf : step releaseDone = .next afterIf := rfl
  have endedLoop : step afterIf = .next afterLoop := rfl
  let returnedWithGlobal := {afterLoop with frame := payoutCaller state callRest tail, callers := state.callers}
  have endedFunction : step afterLoop = .next returnedWithGlobal := rfl
  have restored := Amount.reestablishStackPointer state old base pointer
  have callerRestored : returnedWithGlobal = returned := by
    change {returned with inst := {returned.inst with globals :=
      (Amount.setStackPointer (Amount.setStackPointer state base) old).inst.globals} } = returned
    rw [restored]
    rfl
  have completed : VM.Advances step resumed returned := by
    rw [← callerRestored]
    exact released.trans (.next endedIf (.next endedLoop (.next endedFunction .refl)))
  have tokenObjects : next = payoutVectorInput state.host
      (payoutAmountObjects state.host.objects args.high args.low) ctx.contractId
      receiver (args.high ++ args.low) args.sender args.receiver wire := by
    change next = payoutVectorInput state.host objects ctx.contractId
      receiver (args.high ++ args.low) args.sender args.receiver wire at vectorObjects
    rw [allocated] at vectorObjects
    exact vectorObjects
  refine ⟨fn, [], payoutRelease, source, initialized, written, objects, wire, next, function,
    body.trans (congrArg (Amount.payoutSourceCode ++ ·) continuationShape), tokenObjects, wrapperTrace, ?_⟩
  intro word wordResult accepted
  have returnedFromWrapper := acceptedPayout wrapperTrace wordResult accepted
  exact returnedFromWrapper.trans completed

private def currentPoolImport : Import := ⟨"x", "7", 11⟩

private def currentPoolType : FuncType := ⟨#[], some .i64⟩

private def positivePayoutType : FuncType := ⟨#[.i64, .i64, .i64, .i64], none⟩

/-- Check the f57 branch and its current-contract-address import. -/
def positivePayoutChecked (wasm : Module) : Bool :=
  zeroPayoutChecked wasm && decide (1 < wasm.imports.size ∧
    wasm.imports[1]? = some currentPoolImport ∧ (VM.functionType wasm 1).toOption = some currentPoolType) &&
  (VM.functionType wasm 57).toOption == some positivePayoutType &&
  (functionAt wasm 57).any (·.locals.isEmpty)

private theorem checkedPositivePayoutEntry (wasm : Module)
    (checked : positivePayoutChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 57 ∧ wasm.functions[57 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 57 = .ok positivePayoutType ∧ fn.locals = #[] ∧ fn.body = payoutHelper := by
  simp only [positivePayoutChecked, Bool.and_eq_true, beq_iff_eq] at checked
  obtain ⟨⟨⟨zeroChecked, _⟩, typed⟩, locals⟩ := checked
  have body := payoutBody_of_checked wasm (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp zeroChecked).1).1
  have declared : VM.functionType wasm 57 = .ok positivePayoutType := by
    cases type : VM.functionType wasm 57 <;> simp_all [Except.toOption]
  by_cases imported : 57 < wasm.imports.size
  · simp [functionAt, imported] at body
  · cases found : wasm.functions[57 - wasm.imports.size]? with
    | none => simp [functionAt, imported, found] at body
    | some fn =>
      have empty : fn.locals.isEmpty = true := by simpa [functionAt, imported, found] using locals
      have instructions : fn.body = payoutHelper := by simpa [functionAt, imported, found] using body
      exact ⟨fn, Nat.le_of_not_gt imported, rfl, declared, Array.empty_of_isEmpty empty, instructions⟩

private def positivePayoutFrame (state : VM.State σ) (asset receiver low high : Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) (labels : List VM.Label := []) : VM.State σ :=
  {state with frame := {result := none, locals := #[.i64 asset, .i64 receiver, .i64 low, .i64 high], code, stack, labels}}

private def positivePayoutLabel : VM.Label := ⟨.block, none, [], []⟩

private theorem reachesPayoutBranch (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : zeroPayoutChecked wasm = true) (enough : 2 ≤ limits.locals)
    (state : VM.State σ) (asset receiver low high : Word)
    (nonnegative : 0 ≤ high.toInt) (nonzero : low ||| high ≠ 0) :
    VM.Advances (VM.step wasm guestHost limits)
      (positivePayoutFrame state asset receiver low high payoutHelper)
      (positivePayoutFrame state asset receiver low high transferIfNonzero [] [positivePayoutLabel]) := by
  have checkedParts := (Bool.and_eq_true_iff.mp checked)
  obtain ⟨fn, defined, found, signature, noLocals, body⟩ := signCall_of_checked wasm
    (Bool.and_eq_true_iff.mp checkedParts.1).2 (beq_iff_eq.mp checkedParts.2)
  let step := VM.step wasm guestHost limits
  let atSign := positivePayoutFrame state asset receiver low high (.call 54 :: zeroTest) [.i64 high, .i64 low]
  let afterSign := positivePayoutFrame state asset receiver low high zeroTest
  let checking : VM.State σ := {state with
    frame := {result := none, locals := #[.i64 low, .i64 high], code := nonnegativeCheck}
    callers := afterSign.frame :: state.callers }
  have entered : step atSign = .next checking := by
    have trace := VM.call_defined_step wasm guestHost limits atSign zeroTest 54 nonnegativeType fn defined found signature
    have room : ¬ 2 > limits.locals := Nat.not_lt.mpr enough
    simpa [step, atSign, checking, afterSign, positivePayoutFrame, nonnegativeType, noLocals, body,
      SorobanLean.Wasm.Value.type, room] using trace
  have highIsNonnegative : high.slt 0 = false := by
    have impossible : ¬ high.slt 0 := by
      intro lt
      have negative := BitVec.slt_iff_toInt_lt.mp lt
      simp at negative
      omega
    rwa [Bool.not_eq_true] at impossible
  have signIsZero : Integer.evalRel .ltS high 0 = 0 := by
    change (BitVec.ofBool (high.slt 0)).setWidth 32 = 0
    rw [highIsNonnegative]
    rfl
  let testSign := {checking with frame := {checking.frame with
    code := [.numeric (.rel .i64 .ltS), .ite none negativeAmount []], stack := [.i64 0, .i64 high]}}
  let checkedSign := {checking with frame := {checking.frame with
    code := [.ite none negativeAmount []], stack := [.i32 0]}}
  have readHigh : VM.Advances step checking testSign := .next rfl (.next rfl .refl)
  have testHigh : step testSign = .next checkedSign := by
    change VM.Step.next {checkedSign with frame := {checkedSign.frame with
      stack := [.i32 (Integer.evalRel .ltS high 0)]}} = .next checkedSign
    rw [signIsZero]
  have signAccepted : VM.Advances step checking afterSign :=
    readHigh.trans (.next testHigh (.next rfl (.next rfl (.next rfl .refl))))
  let atZero := positivePayoutFrame state asset receiver low high
    [.numeric (.eqz .i64), .numeric (.eqz .i32), .ite none transferIfNonzero []] [.i64 (low ||| high)]
  let nonzeroFlag := positivePayoutFrame state asset receiver low high
    [.numeric (.eqz .i32), .ite none transferIfNonzero []] [.i32 0]
  have tested : VM.Advances step afterSign atZero := .next rfl (.next rfl (.next rfl .refl))
  have nonzeroStep : step atZero = .next nonzeroFlag := by
    have unequal : ¬ ((low ||| high) == 0) = true := fun equal => nonzero (beq_iff_eq.mp equal)
    rw [Bool.not_eq_true] at unequal
    have evaluated : Integer.evalEqz (low ||| high) = 0 := by
      rw [Integer.evalEqz, unequal]
      rfl
    change VM.Step.next {nonzeroFlag with frame := {nonzeroFlag.frame with
      stack := [.i32 (Integer.evalEqz (low ||| high))]}} = .next nonzeroFlag
    rw [evaluated]
    rfl
  exact .next rfl (.next rfl (.next entered
    (signAccepted.trans (tested.trans (.next nonzeroStep (.next rfl (.next rfl .refl)))))))

set_option maxHeartbeats 1100000 in
/-- Starting at the checked f57 entry with nonzero nonnegative limbs, execute
its sign and amount guards and resolve the Pool address through the real host
import. The resulting stack contains f58's five arguments in order. -/
theorem positivePayoutPassesCurrentPool
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : positivePayoutChecked pool.core = true)
    (transferChecked : transferChecked pool.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (enough : 2 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (asset receiver low high : Word)
    (nonnegative : 0 ≤ high.toInt) (nonzero : low ||| high ≠ 0)
    (room : state.host.objects.size < 2^31) :
    let wasm := pool.core
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol wasm ctx runChild
    let sender := GuestObjects.reference state.host.objects.size 77
    let args : Amount.PayoutSourceArgs := ⟨asset, sender, receiver, low, high⟩
    let objects := state.host.objects.push (.contractAddress ctx.contractId)
    let next := { state with «host» := {state.host with objects} }
    (functionAt wasm 57).map Function.body = some payoutHelper ∧
    GuestInt256.decode objects sender = .ok (.contractAddress ctx.contractId) ∧
    VM.Advances (VM.step wasm guestHost limits)
      (positivePayoutFrame state asset receiver low high payoutHelper)
      (positivePayoutFrame next asset receiver low high [.call 58] (args.operands []) [positivePayoutLabel]) := by
  dsimp only
  let wasm := pool.core
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol wasm ctx runChild
  let step := VM.step wasm guestHost limits
  let sender := GuestObjects.reference state.host.objects.size 77
  let objects := state.host.objects.push (.contractAddress ctx.contractId)
  let next := {state with «host» := {state.host with objects}}
  let rest : List Instr := [.localGet 1, .localGet 2, .localGet 3, .call 58]
  let branch := positivePayoutFrame state asset receiver low high transferIfNonzero [] [positivePayoutLabel]
  let atAddress := positivePayoutFrame state asset receiver low high (.call 1 :: rest) [.i64 asset] [positivePayoutLabel]
  let afterAddress := positivePayoutFrame next asset receiver low high rest [.i64 sender, .i64 asset] [positivePayoutLabel]
  have assertions := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  obtain ⟨zeroChecked, importCheck⟩ := Bool.and_eq_true_iff.mp assertions
  obtain ⟨imported, found, typed⟩ := of_decide_eq_true importCheck
  have declaration : VM.functionType wasm 1 = .ok currentPoolType := by
    cases declared : VM.functionType wasm 1 <;> simp_all [Except.toOption, wasm]
  have encoded : GuestInt256.encode state.host.objects (.contractAddress ctx.contractId) = .ok (sender, objects) := by
    simp [GuestInt256.encode, GuestObjects.alloc, room, sender, objects, GuestObjects.Object.tag]
  have guest := GuestContext.invoke_success ctx.ledgerInfo (some ctx.contractId) currentPoolImport
    .currentContractAddress state.inst.memory state.host.objects objects (.contractAddress ctx.contractId)
    sender rfl rfl encoded
  have memoryExported := (Bool.and_eq_true_iff.mp transferChecked).2
  have addressHost : guestHost currentPoolImport #[] state.inst.memory state.host =
      ⟨.ok (some (.i64 sender)), state.inst.memory, next.host⟩ := by
    have unsigned : state.host.signedAuthorization.bind (fun _ =>
        GuestAuth.decodeRequest state.host.objects currentPoolImport #[]) = none := by
      cases state.host.signedAuthorization <;> rfl
    have route := LinkedLedger.contractFrameHost_ledger pool.interfaceVersion.protocol wasm ctx runChild
      currentPoolImport #[] state.inst.memory state.host memoryExported rfl rfl (.inl (by decide)) rfl unsigned
    have contextRoute : GuestLedger.route currentPoolImport = some .context := rfl
    refine route.trans ?_
    simp only [GuestLedger.invoke, contextRoute, guest]
    rfl
  have addressStep : step atAddress = .next afterAddress := by
    have executed := VM.call_import_step wasm guestHost limits atAddress rest 1 currentPoolType
      currentPoolImport imported found declaration
    simpa [step, atAddress, afterAddress, positivePayoutFrame, currentPoolType, addressHost, next,
      SorobanLean.Wasm.Value.type] using executed
  have loaded := reachesPayoutBranch wasm guestHost limits zeroChecked enough state asset receiver low high nonnegative nonzero
  have decoded : GuestInt256.decode objects sender = .ok (.contractAddress ctx.contractId) := by
    simp [GuestInt256.decode, GuestObjects.readAddress, sender, objects,
      GuestObjects.lookup_reference _ _ _ room, GuestObjects.Object.tag, Bind.bind, Except.bind, Pure.pure,
      Except.pure]
  refine ⟨payoutBody_of_checked wasm (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp zeroChecked).1).1,
    decoded, loaded.trans ?_⟩
  exact .next (show step branch = .next atAddress from rfl)
    (.next addressStep (.next rfl (.next rfl (.next rfl .refl))))

set_option maxHeartbeats 1300000 in
/-- Execute the checked f57 call for a positive payout, including the host
lookup of the Pool sender and the complete f58 token transfer. A Void result
returns to the original caller. A failed child call or wrong tag traps with
the child response effects at the f58 trap boundary. Entering the token
call changes only the object table in the caller's host state. -/
theorem positivePayoutFromCall
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (protocol : pool.interfaceVersion.protocol = 28)
    (entryChecked : positivePayoutChecked pool.core = true)
    (amountChecked : Amount.amountChecked pool.core = true)
    (sourceChecked : Amount.sourcesChecked pool.core = true)
    (outerChecked : outerCopyChecked pool.core = true)
    (returnChecked : returnChecked pool.core = true)
    (transferChecked : transferChecked pool.core = true)
    (vectorChecked : vectorChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (localsRoom : 7 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (old : BitVec 32)
    (asset receiver low high : Word) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (code : state.frame.code = .call 57 :: rest)
    (stack : state.frame.stack = .i64 high :: .i64 low :: .i64 receiver :: .i64 asset :: tail)
    (pointer : state.inst.globals[0]? = some (.i32 old)) (visible : state.inst.memory = some memory)
    (bounds : (old - 48).toNat + 48 ≤ memory.bytes.size)
    (range : (old - 48).toNat + 48 < 2^32)
    (amountBounds : (old - 48 - 16).toNat + 16 ≤ memory.bytes.size)
    (nonnegative : 0 ≤ high.toInt) (nonzero : low ||| high ≠ 0)
    (room : state.host.objects.size + 2 < 2^31)
    (assetIndex : Nat) (assetId : Auth.ContractId) (recipient : StellarAsset.Address)
    (assetWire : asset = GuestObjects.reference assetIndex 77)
    (assetPresent : state.host.objects[assetIndex]? = some (.contractAddress assetId))
    (receiverTag : Value.rawTag receiver = 77)
    (decodedReceiver : GuestInt256.decode state.host.objects receiver = .ok recipient.value) :
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let step := VM.step pool.core (LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild) limits
    ∃ (childInput : GuestLedger.State) (amountWire : Word) (childMemory : Option MemoryState)
      (resumed : VM.State GuestLedger.State),
      let sender := GuestObjects.reference state.host.objects.size 77
      let withSender := state.host.objects.push (.contractAddress ctx.contractId)
      childInput = payoutVectorInput state.host (payoutAmountObjects withSender high low)
        ctx.contractId recipient (high ++ low) sender receiver amountWire ∧
      let reply := dispatchReply runChild (payoutRequest assetId ctx.contractId recipient (high ++ low))
        childInput childMemory
      let returned := applyPayoutReply {state with frame := payoutCaller state rest tail} reply
      resumed.inst = { (Amount.setStackPointer state (old - 48)).inst with memory := reply.memory } ∧
      resumed.host = reply.state ∧ payoutOutcome step state resumed reply.result ∧
      (∀ word, reply.result = .ok (some (.i64 word)) → word &&& 255 = 2 →
        VM.Advances step state returned) := by
  dsimp only
  let runChild := LinkedLedger.runChild registry ctx fuel depth
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  let step := VM.step pool.core guestHost limits
  let caller := payoutCaller state rest tail
  let before := {state with frame := {caller with
    code := .call 57 :: rest, stack := .i64 high :: .i64 low :: .i64 receiver :: .i64 asset :: tail}}
  let entered := positivePayoutFrame {state with callers := caller :: state.callers}
    asset receiver low high payoutHelper
  obtain ⟨fn, defined, found, typed, locals, body⟩ := checkedPositivePayoutEntry pool.core entryChecked
  have begins : step before = .next entered := by
    have actualCall := VM.call_defined_step pool.core guestHost limits before rest 57 positivePayoutType fn
      defined found typed
    have capacity : ¬ 4 > limits.locals := by omega
    simpa [step, before, entered, caller, payoutCaller, positivePayoutFrame, positivePayoutType,
      locals, body, SorobanLean.Wasm.Value.type, capacity] using actualCall
  have original : before = state := by simp only [before, caller, payoutCaller, ← code, ← stack]
  let sender := GuestObjects.reference state.host.objects.size 77
  let args : Amount.PayoutSourceArgs := ⟨asset, sender, receiver, low, high⟩
  let withSender := state.host.objects.push (.contractAddress ctx.contractId)
  let atPayout := positivePayoutFrame {entered with «host» := {state.host with objects := withSender}}
    asset receiver low high [.call 58] (args.operands []) [positivePayoutLabel]
  obtain ⟨_, decodedSender, prefixToPayout⟩ := positivePayoutPassesCurrentPool pool entryChecked transferChecked
    ctx runChild limits (by omega) entered asset receiver low high nonnegative nonzero (by change state.host.objects.size < _; omega)
  have enteredPayout : VM.Advances step state atPayout := original ▸ .next begins prefixToPayout
  have assetRetained : withSender[assetIndex]? = some (.contractAddress assetId) := by
    obtain ⟨inside, current⟩ := Array.getElem?_eq_some_iff.mp assetPresent
    change (state.host.objects.push (.contractAddress ctx.contractId))[assetIndex]? = _
    rw [Array.getElem?_push_lt inside, current]
  have payerRetained := preservesAddressDecode state.host.objects (.contractAddress ctx.contractId)
    receiver recipient.value receiverTag decodedReceiver
  have remainingRoom : atPayout.host.objects.size + 1 < 2^31 := by
    change withSender.size + 1 < _
    simp [withSender]
    omega
  obtain ⟨_, outerTail, tokenRest, source, initialized, written, objects, amountWire, childInput, _, _,
      tokenObjects, outcome, completed⟩ :=
    payoutFromCall pool protocol amountChecked sourceChecked outerChecked returnChecked transferChecked vectorChecked
      registry ctx fuel depth limits localsRoom atPayout args memory old [] [] rfl rfl pointer visible bounds range
      amountBounds remainingRoom assetIndex assetId recipient assetWire assetRetained (by simp [args, sender])
      receiverTag decodedSender payerRetained
  let copyTail := payoutVectorOperands ++ .call 75 :: .call 138 :: tokenRest
  let continuation := LendingSupply.ThreeWordCopy.initLoopInstr 5 6 none copyTail :: outerTail
  let initializedFrame := LendingSupply.ThreeWordCopy.innerCopyEntry
    (args.afterStores atPayout (old - 48) [] [] continuation objects source) 5 6 none copyTail outerTail initialized
  let input : PayoutCopyInputs := ⟨asset, sender, receiver, low, high, old - 48⟩
  let copied := copyFrame {initializedFrame with inst := {initializedFrame.inst with memory := some written}}
    input 24 [] [] initializedFrame.frame.labels
  let reply := dispatchReply runChild (payoutRequest assetId ctx.contractId recipient (high ++ low)) childInput copied.inst.memory
  let resumed := applyPayoutReply {copied with frame := payoutCaller copied tokenRest []} reply
  let afterPayout := applyPayoutReply {atPayout with frame := payoutCaller atPayout [] []} reply
  let endBranch := {afterPayout with frame := {afterPayout.frame with labels := []}}
  let returned := applyPayoutReply {state with frame := caller} reply
  have returnedFromBranch : step afterPayout = .next endBranch := rfl
  have returnedFromHelper : step endBranch = .next returned := rfl
  refine ⟨childInput, amountWire, copied.inst.memory, resumed, tokenObjects, rfl, rfl,
    prependPayoutOutcome enteredPayout outcome, ?_⟩
  intro word response tag
  exact enteredPayout.trans ((completed word response tag).trans
    (.next returnedFromBranch (.next returnedFromHelper .refl)))

open LendingVerification.SacPayout (tokenContext)

/-- Ledger premises for an unsigned payout of an issued asset to an existing
nonissuer trustline. The Pool in the active authorization frame is the direct
invoker of the token. -/
structure IssuedPayoutConditions (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context)
    (state : GuestLedger.State) (token : Auth.ContractId) (recipient : SacClassic.AccountId)
    (amount : BitVec 128) where
  invoker : Auth.Invocation RuntimeVal
  ancestors : List (Auth.Invocation RuntimeVal)
  issuer : SacClassic.AccountId
  asset : ContractId.Asset
  balance : SacContractBalance.BalanceValue
  trustline : SacClassic.Trustline
  metadata : SacMetadata.Text
  bounds : Int × Int
  renewed : GuestLedger.State
  written : GuestLedger.FrameStore
  debited : GuestLedger.FrameStore
  available : state.auth.frames.any (fun frame => frame.isContractCall && frame.contract == token) = false
  resolved : LinkedLedger.resolve registry (tokenContext ctx token) state = .ok .stellarAsset
  unsigned : state.signedAuthorization = none
  frames : state.auth.frames = invoker :: ancestors
  contractCall : invoker.isContractCall = true
  poolInvokes : invoker.contract = ctx.contractId
  executableTtl : StellarAsset.extend (tokenContext ctx token) state = .ok renewed
  positive : 0 < amount.toInt
  amountFits : SacClassic.fitsI64 amount.toInt
  identified : SacMetadata.asset (tokenContext ctx token).storage state.store = .ok asset
  text : SacMetadata.metadata (tokenContext ctx token).storage state.store = .ok metadata
  issued : SacClassic.issuer asset = some issuer
  nonissuer : issuer ≠ recipient
  source : SacContractBalance.read (tokenContext ctx token).storage state.store ctx.contractId = .ok (some balance)
  sourceAuthorized : balance.authorized = true
  funded : amount.toInt ≤ balance.amount
  sourceFits : SacContractBalance.Fits (balance.amount - amount.toInt)
  sourceWrite : Storage.putContractData (tokenContext ctx token).storage state.store .persistent
    (SacContractBalance.key ctx.contractId)
    ⟨SacContractBalance.encode {balance with amount := balance.amount - amount.toInt}, none⟩ = .ok written
  balanceTtl : Storage.extendContractDataTtl (tokenContext ctx token).storage written ctx.time .persistent
    (SacContractBalance.key ctx.contractId) SacContractBalance.balanceThreshold SacContractBalance.balanceExtension =
      .ok debited
  destination : state.classic.trustlines asset recipient = some trustline
  destinationAuthorized : ((trustline.flags &&& 1) != 0) = true
  destinationWrite : (StellarAsset.classicContext (tokenContext ctx token)).footprint
    (.trustline asset recipient) = some .readWrite
  destinationCap : SacClassic.trustlineBounds trustline = .ok bounds
  destinationWithin : SacClassic.fitsI64 (trustline.balance + amount.toInt) ∧
    bounds.1 ≤ trustline.balance + amount.toInt ∧ trustline.balance + amount.toInt ≤ bounds.2

private theorem positivePayoutGuards (high low : Word) (positive : 0 < (high ++ low).toInt) :
    0 ≤ high.toInt ∧ low ||| high ≠ 0 := by
  constructor
  · cases sign : high.msb with
    | false => exact BitVec.toInt_nonneg_of_msb_false sign
    | true =>
      have negative := BitVec.toInt_neg_of_msb_true (x := high ++ low) (BitVec.msb_append.trans sign)
      omega
  · intro bothZero
    obtain ⟨rfl, rfl⟩ := BitVec.or_eq_zero_iff.mp bothZero
    simp at positive

private theorem executableRenewalKeepsObjects (ctx : GuestLedger.Context) (state renewed : GuestLedger.State)
    (objects : GuestObjects.Table) (renewal : StellarAsset.extend ctx state = .ok renewed) :
    StellarAsset.extend ctx {state with objects} = .ok {renewed with objects} := by
  let result := ContractTtl.extendBoth ctx.ttlContext
    (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) ctx.time ctx.contractId
    (6 * 17280) (7 * 17280)
  change (result.mapError GuestContractTtl.errorTrap).bind (fun updated =>
    .ok {state with contractTtl := updated}) = .ok renewed at renewal
  change (result.mapError GuestContractTtl.errorTrap).bind (fun updated =>
    .ok {state with contractTtl := updated, objects}) = .ok {renewed with objects}
  cases computed : result.mapError GuestContractTtl.errorTrap with
  | error trap => simp [computed, Except.bind] at renewal
  | ok updated =>
    have same : {state with contractTtl := updated} = renewed := by
      simpa [computed, Except.bind] using renewal
    simp only [Except.bind, ← same]

/-- The compiled helpers used by the positive Pool payout call. -/
structure PayoutCallChecked (wasm : Module) : Prop where
  positive : positivePayoutChecked wasm = true
  amount : Amount.amountChecked wasm = true
  sources : Amount.sourcesChecked wasm = true
  scratch : outerCopyChecked wasm = true
  release : returnChecked wasm = true
  transfer : transferChecked wasm = true
  vector : vectorChecked wasm = true

/-- The token and Host effects shared by Withdraw and Repay. -/
def IssuedPayoutConditions.effects
    {registry : LinkedLedger.Registry 28} {ctx : GuestLedger.Context}
    {state : GuestLedger.State} {token : Auth.ContractId} {recipient : SacClassic.AccountId}
    {amount : BitVec 128}
    (payout : IssuedPayoutConditions registry ctx state token recipient amount)
    (childInput next : GuestLedger.State) : Prop :=
    let request := LendingVerification.SacPayout.request token ctx.contractId recipient amount
    let slot := (tokenContext ctx token).storage.slot .persistent (SacContractBalance.key ctx.contractId)
    let debit := {payout.balance with amount := payout.balance.amount - amount.toInt}
    let credit := {payout.trustline with balance := payout.trustline.balance + amount.toInt}
    childInput = {state with objects := childInput.objects} ∧
    Storage.valueAt next.store slot = some ⟨SacContractBalance.encode debit, none⟩ ∧
    next.classic = state.classic.putTrustline payout.asset recipient credit ∧
    next.auth = (state.auth.pushFrame ⟨token, request.functionName, request.args⟩).popFrame ∧
    next.signedAuthorization = none ∧
    next.objects = childInput.objects ∧ next.contractTtl = payout.renewed.contractTtl ∧
    next.events = GuestEvents.record state.events token
      [SacMetadata.symbolValue "transfer", .contractAddress ctx.contractId, .address recipient, .string payout.metadata.name]
      (StellarAsset.intValue amount.toInt) ∧
    (∀ other, other ≠ slot →
      (Storage.valueAt next.store other).map (·.value) = (Storage.valueAt state.store other).map (·.value) ∧
      Storage.ttlAt next.store other = Storage.ttlAt state.store other) ∧
    ∃ oldTtl currentTtl, Storage.ttlAt state.store slot = some oldTtl ∧
      Storage.ttlAt next.store slot = some currentTtl ∧ oldTtl.toNat ≤ currentTtl.toNat

set_option maxHeartbeats 1450000 in
/-- In the ordinary unsigned issued-asset case, the payout proved at the
actual token input completes the released f57 payout and credits the
specified trustline. The endpoint proof observes the same child state that
is returned by the native SAC model. -/
theorem positivePayoutPaysTrustline
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (protocol : pool.interfaceVersion.protocol = 28)
    (abi : PayoutCallChecked pool.core)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (localsRoom : 7 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (old : BitVec 32)
    (asset receiver low high : Word) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (code : state.frame.code = .call 57 :: rest)
    (stack : state.frame.stack = .i64 high :: .i64 low :: .i64 receiver :: .i64 asset :: tail)
    (pointer : state.inst.globals[0]? = some (.i32 old)) (visible : state.inst.memory = some memory)
    (bounds : (old - 48).toNat + 48 ≤ memory.bytes.size)
    (range : (old - 48).toNat + 48 < 2^32)
    (amountBounds : (old - 48 - 16).toNat + 16 ≤ memory.bytes.size)
    (room : state.host.objects.size + 2 < 2^31)
    (assetIndex : Nat) (token : Auth.ContractId) (recipient : SacClassic.AccountId)
    (assetWire : asset = GuestObjects.reference assetIndex 77)
    (assetPresent : state.host.objects[assetIndex]? = some (.contractAddress token))
    (receiverTag : Value.rawTag receiver = 77)
    (decodedReceiver : GuestInt256.decode state.host.objects receiver = .ok (.address recipient))
    (payout : IssuedPayoutConditions registry ctx state.host token recipient (high ++ low)) :
    let amount := high ++ low
    let transferRequest := LendingVerification.SacPayout.request token ctx.contractId recipient amount
    let runChild := LinkedLedger.runChild registry ctx fuel (depth + 1)
    let step := VM.step pool.core (LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild) limits
    ∃ (childInput next : GuestLedger.State) (childMemory : Option MemoryState),
      runChild transferRequest childInput = (.ok .void, next) ∧
      VM.Advances step state (applyPayoutReply {state with frame := payoutCaller state rest tail}
        ⟨.ok (some (.i64 Value.fromVoid)), childMemory, next⟩) ∧
      payout.effects childInput next := by
  dsimp only
  let amount := high ++ low
  let runChild := LinkedLedger.runChild registry ctx fuel (depth + 1)
  let request := LendingVerification.SacPayout.request token ctx.contractId recipient amount
  obtain ⟨nonnegative, nonzero⟩ := positivePayoutGuards high low payout.positive
  obtain ⟨childInput, _, childMemory, _, onlyAllocated, _, _, _, completes⟩ :=
    positivePayoutFromCall pool protocol abi.positive abi.amount abi.sources abi.scratch
      abi.release abi.transfer abi.vector registry ctx fuel (depth + 1) limits localsRoom
      state memory old asset receiver low high tail rest code stack pointer visible bounds range amountBounds
      nonnegative nonzero room assetIndex token (.account recipient) assetWire assetPresent receiverTag decodedReceiver
  have onlyObjects : childInput = {state.host with objects := childInput.objects} := by
    rw [onlyAllocated]
    rfl
  have sameStore : childInput.store = state.host.store := by
    simpa only using congrArg GuestLedger.State.store onlyObjects
  have sameClassic : childInput.classic = state.host.classic := by
    simpa only using congrArg GuestLedger.State.classic onlyObjects
  have sameAuth : childInput.auth = state.host.auth := by
    simpa only using congrArg GuestLedger.State.auth onlyObjects
  have sameUnsigned : childInput.signedAuthorization = state.host.signedAuthorization :=
    by simpa only using congrArg GuestLedger.State.signedAuthorization onlyObjects
  have resolved : LinkedLedger.resolve registry (tokenContext ctx token) childInput = .ok .stellarAsset := by
    rw [onlyAllocated]
    exact payout.resolved
  let renewed := {payout.renewed with objects := childInput.objects}
  have executableTtl : StellarAsset.extend (tokenContext ctx token) childInput = .ok renewed := by
    have extended := executableRenewalKeepsObjects (tokenContext ctx token) state.host payout.renewed
      childInput.objects payout.executableTtl
    rwa [← onlyObjects] at extended
  obtain ⟨next, executed, stored, credited, renewedTtl, restoredObjects, popped, unsigned, event,
      unchanged, storageTtl⟩ :=
    LendingVerification.SacPayout.linked_issued_asset_payout registry ctx fuel depth childInput renewed token
      ctx.contractId recipient payout.issuer amount payout.invoker payout.ancestors payout.asset payout.balance
      payout.trustline payout.metadata payout.bounds payout.written payout.debited
      (by rw [sameAuth]; exact payout.available) resolved (sameUnsigned.trans payout.unsigned)
      (by rw [sameAuth]; exact payout.frames) payout.contractCall payout.poolInvokes executableTtl payout.positive
      payout.amountFits (by rw [sameStore]; exact payout.identified) (by rw [sameStore]; exact payout.text)
      payout.issued payout.nonissuer (by rw [sameStore]; exact payout.source) payout.sourceAuthorized payout.funded
      payout.sourceFits (by rw [sameStore]; exact payout.sourceWrite) payout.balanceTtl
      (by rw [sameClassic]; exact payout.destination) payout.destinationAuthorized payout.destinationWrite
      payout.destinationCap payout.destinationWithin
  have execution : runChild request childInput = (.ok .void, next) := executed
  have response : dispatchReply (LinkedLedger.runChild registry ctx fuel (depth + 1))
      (payoutRequest token ctx.contractId (.account recipient) (high ++ low)) childInput childMemory =
      ⟨.ok (some (.i64 Value.fromVoid)), childMemory, next⟩ := by
    change dispatchReply runChild request childInput childMemory = _
    unfold dispatchReply
    rw [execution]
    change (⟨.ok (some (.i64 Value.fromVoid)), childMemory, {next with objects := childInput.objects}⟩ :
      VM.HostReply GuestLedger.State) = _
    rw [← restoredObjects]
  have completed := completes Value.fromVoid (congrArg VM.HostReply.result response) rfl
  rw [response] at completed
  have sameEvents : childInput.events = state.host.events := by
    simpa only using congrArg GuestLedger.State.events onlyObjects
  exact ⟨childInput, next, childMemory, execution, completed, ⟨onlyObjects, stored,
    by simpa only [sameClassic] using credited, by simpa only [sameAuth] using popped,
    unsigned, restoredObjects, renewedTtl, by simpa only [sameEvents] using event,
    by simpa only [sameStore] using unchanged, by simpa only [sameStore] using storageTtl⟩⟩

def checkHelpers (wasm : Module) : IO Unit := do
  unless zeroPayoutChecked wasm do
    throw (IO.userError "Pool payout sign and zero guards differ from the checked release")
  unless transferChecked wasm do
    throw (IO.userError "Pool payout transfer wrapper differs from the checked release")
  unless vectorChecked wasm do
    throw (IO.userError "Pool payout vector helper differs from the checked release")
  unless copyChecked wasm do
    throw (IO.userError "Pool payout copy loop differs from the checked release")
  unless Amount.amountChecked wasm do
    throw (IO.userError "Pool f133 amount wrapper or f87 encoder differs from the checked release")
  unless Amount.sourcesChecked wasm do
    throw (IO.userError "Pool f58 payout argument sources differ from the checked release")
  unless outerCopyChecked wasm do
    throw (IO.userError "Pool f58 scratch initializer differs from the checked release")
  unless returnChecked wasm do
    throw (IO.userError "Pool f58 scratch release differs from the checked release")
  unless positivePayoutChecked wasm do
    throw (IO.userError "Pool f57 payout guard or current-address import differs from the checked release")

end LendingVerification.PoolPayout

#audit_soroban_theorem LendingVerification.PoolPayout.zeroPayoutSkipsToken
#audit_soroban_theorem LendingVerification.PoolPayout.payoutDispatch
#audit_soroban_theorem LendingVerification.PoolPayout.payoutReturnsToCaller
#audit_soroban_theorem LendingVerification.PoolPayout.buildsPayoutVector
#audit_soroban_theorem LendingVerification.PoolPayout.payoutFromMemory
#audit_soroban_theorem LendingVerification.PoolPayout.copiesPayoutWords
#audit_soroban_theorem LendingVerification.PoolPayout.payoutFromScratch
#audit_soroban_theorem LendingVerification.PoolPayout.payoutFromCall
#audit_soroban_theorem LendingVerification.PoolPayout.positivePayoutPassesCurrentPool
#audit_soroban_theorem LendingVerification.PoolPayout.positivePayoutFromCall
#audit_soroban_theorem LendingVerification.PoolPayout.positivePayoutPaysTrustline
