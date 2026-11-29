import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import SorobanLean.Wasm.Execution

namespace LendingRepay

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none else wasm.functions[index - wasm.imports.size]?

private def scan (accept : List Instr → Bool) : List Instr → Bool
  | [] => false
  | head :: tail => accept (head :: tail) || scan accept tail

private def hasOwnerGate : List Instr → Bool
  | .localGet 1 :: .const (.i64 mask) :: .numeric (.bin .i64 .and) ::
      .const (.i64 vectorTag) :: .numeric (.rel .i64 .ne) :: .brIf 0 ::
      .call 125 :: .call 68 :: _ =>
    decide (mask = 255 ∧ vectorTag = 75)
  | _ => false

private def hasRefundCall : List Instr → Bool
  | .localGet 2 :: .memory (.load .i64 8 false 3 assetOffset) ::
      .localGet 0 :: .localGet 18 :: .localGet 19 :: .call 57 :: _ =>
    decide (assetOffset = 528)
  | _ => false

private def hasRepaySites (body : List Instr) : Bool :=
  match body.drop 5 with
  | .block none (.block none (.block none code :: _) :: _) :: _ =>
    scan hasOwnerGate code && code.any fun
      | .block none (.loop none leg :: _) => scan hasRefundCall leg
      | _ => false
  | _ => false

/-- The Pool repay export checks the action-vector tag and calls the shared
owner gate before entering its batch. In the loop it passes the payer
from parameter zero to the transfer helper, alongside the refund limbs. -/
def poolRepaySitesChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "repay")).any (fun entry =>
    entry.kind == .func && entry.index == 161) &&
  (VM.functionType wasm 161).toOption == some ⟨#[.i64, .i64], some .i64⟩ &&
  (functionAt wasm 161).any (hasRepaySites ∘ Function.body)

private def transferIfNonzero : List Instr :=
  [.localGet 0, .call 1, .localGet 1, .localGet 2, .localGet 3, .call 58]

private def zeroTest : List Instr :=
  [.localGet 2, .localGet 3, .numeric (.bin .i64 .or), .numeric (.eqz .i64),
    .numeric (.eqz .i32), .ite none transferIfNonzero []]

private def refundHelper : List Instr := [.localGet 2, .localGet 3, .call 54] ++ zeroTest

private def checkedRefundHelper : List Instr → Bool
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

/-- Check the two defined helpers used to skip the token call for zero refunds. -/
def poolRepayZeroRefundChecked (wasm : Module) : Bool :=
  (functionAt wasm 57).any (checkedRefundHelper ∘ Function.body) &&
  (functionAt wasm 54).any (fun fn => fn.locals.isEmpty && checkedNonnegative fn.body) &&
  (VM.functionType wasm 54).toOption == some nonnegativeType


private theorem refundBody_of_checked (wasm : Module)
    (checked : (functionAt wasm 57).any (checkedRefundHelper ∘ Function.body) = true) :
    (functionAt wasm 57).map Function.body = some refundHelper := by
  cases found : functionAt wasm 57 with
  | none => simp [found] at checked
  | some fn =>
    have body : checkedRefundHelper fn.body = true := by simpa [found] using checked
    simp only [Option.map_some]
    unfold checkedRefundHelper at body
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

private def emptyRefundFrame (asset payer : GuestObjects.Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.Frame :=
  { result := none, locals := #[.i64 asset, .i64 payer, .i64 0, .i64 0], code, stack }

/-- The refund helper really executes the sign guard, tests both limbs, and
returns without changing the VM instance or calling the host when both limbs
are zero. This begins at the checked helper entry. Loading its arguments from
the Pool repay frame is separate. -/
theorem poolRepayZeroRefundSkipsToken
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolRepayZeroRefundChecked pool.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (localsAvailable : 2 ≤ limits.locals)
    (inst : VM.Instance) (state : σ) (asset payer : GuestObjects.Word) :
    (functionAt pool.core 57).map Function.body = some refundHelper ∧
      VM.run pool.core guestHost limits 17 ⟨emptyRefundFrame asset payer refundHelper, [], inst, state⟩ =
        (.ok none, ⟨emptyRefundFrame asset payer [], [], inst, state⟩) := by
  simp only [poolRepayZeroRefundChecked, Bool.and_eq_true, beq_iff_eq] at checked
  obtain ⟨⟨refundChecked, signChecked⟩, typeChecked⟩ := checked
  refine ⟨refundBody_of_checked pool.core refundChecked, ?_⟩
  obtain ⟨fn, defined, found, checkedType, noLocals, checkedBody⟩ :=
    signCall_of_checked pool.core signChecked typeChecked
  let atSign : VM.State σ :=
    ⟨emptyRefundFrame asset payer (.call 54 :: zeroTest) [.i64 0, .i64 0], [], inst, state⟩
  have bound : ¬ limits.locals < 2 := Nat.not_lt.mpr localsAvailable
  have signStep := VM.call_defined_step pool.core guestHost limits atSign zeroTest 54 nonnegativeType fn
    defined found checkedType
  have called : VM.step pool.core guestHost limits atSign = .next
      ⟨{ result := none, locals := #[.i64 0, .i64 0], code := nonnegativeCheck },
        [emptyRefundFrame asset payer zeroTest], inst, state⟩ := by
    simpa [atSign, emptyRefundFrame, nonnegativeType, SorobanLean.Wasm.Value.type,
      noLocals, checkedBody, bound] using signStep
  have firstSteps :
      VM.run pool.core guestHost limits 17 ⟨emptyRefundFrame asset payer refundHelper, [], inst, state⟩ =
        VM.run pool.core guestHost limits 15 atSign := rfl
  rw [firstSteps, VM.run, called]
  rfl


private def refundCallImport : Import := ⟨"d", "_", 5⟩

private def refundCallType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private def transferWrapperType : FuncType := ⟨refundCallType.params, none⟩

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

private def hasTransferHelpers (body : List Instr) : Bool :=
  match body.drop 16 with
  | .loop none code :: _ => scan (fun
    | .ite none (.const (.i32 zero) :: .localSet 5 :: .loop none _ ::
        .localGet 0 :: .const (.i64 symbol) :: .localGet 6 :: .const (.i32 offset) ::
        .numeric (.bin .i32 .add) :: .const (.i32 len) :: .call 75 :: .call 138 :: _) _ :: _ =>
      decide (zero = 0 ∧ symbol = transferSymbol ∧ offset = 24 ∧ len = 3)
    | _ => false) code
  | _ => false

/-- Check the transfer selector, three-word vector-construction call,
forwarding wrapper, and linked import used for a nonzero Pool refund. -/
def poolRepayTransferChecked (wasm : Module) : Bool :=
  (functionAt wasm 58).any (hasTransferHelpers ∘ Function.body) &&
  (functionAt wasm 138).any (fun fn => fn.locals.isEmpty && checkedTransferWrapper fn.body) &&
  (VM.functionType wasm 138).toOption == some transferWrapperType &&
  decide (27 < wasm.imports.size ∧ wasm.imports[27]? = some refundCallImport ∧
    (VM.functionType wasm 27).toOption = some refundCallType) &&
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

private def refundRequest (asset pool : Auth.ContractId) (payer : StellarAsset.Address) (amount : BitVec 128) :
    GuestCall.Request :=
  ⟨asset, "transfer", [.contractAddress pool, payer.value, .int128 .signed amount]⟩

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

private theorem refundReply (runChild : LinkedLedger.Nested) (request : GuestCall.Request)
    (state : GuestLedger.State) (memory : Option MemoryState) (asset vector : GuestObjects.Word)
    (decoded : GuestCall.decodeRequest state.objects [.i64 asset, .i64 transferSymbol, .i64 vector] =
      .ok request)
    (external : request.functionName.startsWith "__" = false) :
    GuestCall.invokeKeepingState (·.objects) (fun after objects => { after with objects })
      runChild refundCallImport #[.i64 asset, .i64 transferSymbol, .i64 vector] memory state =
        dispatchReply runChild request state memory := by
  unfold GuestCall.invokeKeepingState
  change (match GuestCall.decodeRequest state.objects [.i64 asset, .i64 transferSymbol, .i64 vector] with
    | .error trap => (⟨.error trap, memory, state⟩ : VM.HostReply GuestLedger.State)
    | .ok _ => _) = _
  rw [decoded]
  dsimp only
  rw [external]
  cases outcome : runChild request state with
  | mk result after =>
    cases result with
    | error trap => simp [dispatchReply, outcome]; rfl
    | ok value =>
      cases accepted : GuestError.checkReturn value with
      | error _ => simp [dispatchReply, outcome, accepted, Except.bind]; rfl
      | ok value =>
        cases encoded : GuestInt256.encode state.objects value <;>
          simp [dispatchReply, outcome, accepted, encoded, Except.bind] <;> rfl

/-- The checked Pool wrapper forwards the token, selector, and argument vector
to the actual linked child dispatcher. With the typed refund operands already
available, the target invocation is transfer(pool, payer, amount). Its trap
or checked and encoded result determines the next VM state. -/
theorem poolRepayRefundDispatch
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolRepayTransferChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (asset vector : GuestObjects.Word) (assetId : Auth.ContractId)
    (payer : StellarAsset.Address) (amount : BitVec 128)
    (target : GuestObjects.readAddress state.host.objects (GuestObjects.canonicalObjectWord asset) =
      .ok (.contractAddress assetId))
    (arguments : GuestObjects.readVector state.host.objects (GuestObjects.canonicalObjectWord vector) =
      .ok [.contractAddress ctx.contractId, payer.value, .int128 .signed amount]) :
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    let atImport := transferFrame state asset vector (.call 27 :: transferGuard)
      [.i64 vector, .i64 transferSymbol, .i64 asset]
    let reply := dispatchReply runChild (refundRequest assetId ctx.contractId payer amount)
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
  simp only [poolRepayTransferChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨⟨_, wrapper⟩, _⟩, importCheck⟩, memoryCheck⟩ := checked
  have wrapperBody : (functionAt pool.core 138).any (checkedTransferWrapper ∘ Function.body) = true := by
    cases shape : functionAt pool.core 138 <;> simp_all
  obtain ⟨inImports, foundImport, signature⟩ := of_decide_eq_true importCheck
  have foundType : VM.functionType pool.core 27 = .ok refundCallType := by
    cases ty : VM.functionType pool.core 27 <;> simp_all [Except.toOption]
  let runChild := LinkedLedger.runChild registry ctx fuel depth
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  let atImport := transferFrame state asset vector (.call 27 :: transferGuard)
    [.i64 vector, .i64 transferSymbol, .i64 asset]
  let request := refundRequest assetId ctx.contractId payer amount
  have decoded : GuestCall.decodeRequest state.host.objects [.i64 asset, .i64 transferSymbol, .i64 vector] =
      .ok request :=
    GuestCall.decode_request _ _ _ _ _ _ "transfer".toUTF8 _ target rfl (by decide) arguments
  have external : request.functionName.startsWith "__" = false := by
    change "transfer".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  have routed := LinkedLedger.contractFrameHost_call pool.interfaceVersion.protocol pool.core ctx
    runChild refundCallImport #[.i64 asset, .i64 transferSymbol, .i64 vector]
    state.inst.memory state.host memoryCheck (by decide)
  have replyEq := routed.trans (refundReply runChild request state.host state.inst.memory
    asset vector decoded external)
  have step := VM.call_import_step pool.core guestHost limits atImport transferGuard 27 refundCallType
    refundCallImport inImports foundImport foundType
  refine ⟨transferBody_of_checked _ wrapperBody, .next rfl (.next rfl (.next rfl .refl)), ?_⟩
  dsimp [atImport, transferFrame, refundCallType] at step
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
      (refundRequest assetId ctx.contractId payer amount) state.host with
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


private def testRefundWord (state : VM.State σ) (word : GuestObjects.Word) : VM.State σ :=
  { state with frame := { state.frame with code := transferGuard, stack := [.i64 word] } }

private def voidTestState (state : VM.State σ) (flag : BitVec 32) : VM.State σ :=
  { state with frame := { state.frame with code := [voidBranch], stack := [.i32 flag] } }

private theorem advanceRefundTagTest (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (word : GuestObjects.Word) :
    VM.Advances (VM.step wasm guestHost limits) (testRefundWord state word)
      (voidTestState state (Integer.evalRel .ne (word &&& 255) 2)) :=
  .next rfl (.next rfl (.next rfl (.next rfl .refl)))

private def voidTailState (state : VM.State σ) : VM.State σ :=
  { state with frame := { state.frame with code := [], stack := [] } }

private def invalidReturnState (state : VM.State σ) : VM.State σ :=
  let label : VM.Label := ⟨.block, none, [], []⟩
  let labels := label :: state.frame.labels
  { state with frame := { state.frame with code := [.unreachable], stack := [], labels } }

private theorem accepts_refund_word (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (word : GuestObjects.Word)
    (accepted : word &&& 255 = 2) :
    VM.Advances (VM.step wasm guestHost limits) (testRefundWord state word)
      (voidTailState state) := by
  have flag : Integer.evalRel .ne (word &&& 255) 2 = 0 := by
    rw [accepted]
    rfl
  have tagSteps := advanceRefundTagTest wasm guestHost limits state word
  rw [flag] at tagSteps
  exact tagSteps.trans (.next rfl (.next rfl .refl))

private theorem rejects_refund_word (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (word : GuestObjects.Word)
    (rejected : word &&& 255 ≠ 2) :
    ∃ count, VM.Terminates (VM.step wasm guestHost limits) (testRefundWord state word)
      count (.error .unreachable) (invalidReturnState state) := by
  have flag : Integer.evalRel .ne (word &&& 255) 2 = 1 := by
    have neq : ((word &&& 255) != (2 : BitVec 64)) = true := bne_iff_ne.mpr rejected
    simp only [Integer.evalRel, neq]
    rfl
  have tagSteps := advanceRefundTagTest wasm guestHost limits state word
  rw [flag] at tagSteps
  exact tagSteps.thenTerminates (.next rfl (.done rfl))


private theorem wrapperEntry_of_checked (wasm : Module)
    (checked : poolRepayTransferChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 138 ∧ wasm.functions[138 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 138 = .ok transferWrapperType ∧ fn.locals = #[] ∧
      fn.body = transferForward ++ .call 27 :: transferGuard := by
  simp only [poolRepayTransferChecked, Bool.and_eq_true, beq_iff_eq] at checked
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

private def refundCaller (state : VM.State σ) (rest : List Instr)
    (stack : List SorobanLean.Wasm.Value) : VM.Frame :=
  { state.frame with code := rest, stack }

private def refundCallStack (asset vector : GuestObjects.Word)
    (stack : List SorobanLean.Wasm.Value) : List SorobanLean.Wasm.Value :=
  [.i64 vector, .i64 transferSymbol, .i64 asset] ++ stack

private def applyRefundReply (state : VM.State GuestLedger.State)
    (reply : VM.HostReply GuestLedger.State) : VM.State GuestLedger.State :=
  { state with
    «host» := reply.state
    inst := { state.inst with memory := reply.memory } }

private theorem enter_refund_wrapper (pool : Module) (guestHost : VM.Host σ)
    (checked : poolRepayTransferChecked pool = true) (limits : VM.LimitsConfig)
    (localsAvailable : 3 ≤ limits.locals) (state : VM.State σ)
    (rest : List Instr) (stack : List SorobanLean.Wasm.Value)
    (asset vector : GuestObjects.Word) :
    let parent := refundCaller state rest stack
    let before := { state with frame := { parent with
      code := .call 138 :: rest, stack := refundCallStack asset vector stack } }
    let activated := { state with
      frame := { result := none }
      callers := parent :: state.callers }
    VM.step pool guestHost limits before =
      .next (transferFrame activated asset vector (transferForward ++ .call 27 :: transferGuard)) := by
  obtain ⟨fn, defined, found, typed, noLocals, body⟩ := wrapperEntry_of_checked pool checked
  let parent := refundCaller state rest stack
  let caller := { state with frame := { parent with stack := refundCallStack asset vector stack } }
  have step := VM.call_defined_step pool guestHost limits caller rest 138 transferWrapperType fn
    defined found typed
  have bound : ¬ limits.locals < 3 := Nat.not_lt.mpr localsAvailable
  have inputs : (List.take #[ValType.i64, .i64, .i64].size
      (refundCallStack asset vector stack)).reverse.toArray =
      #[.i64 asset, .i64 transferSymbol, .i64 vector] := rfl
  have dropped : (refundCallStack asset vector stack).drop 3 = stack := rfl
  dsimp [transferWrapperType, refundCallType, caller, parent] at step
  rw [inputs] at step
  simpa [SorobanLean.Wasm.Value.type, noLocals, body, bound, dropped, refundCaller, transferFrame]
    using step

/-- From the checked call instruction, the linked refund wrapper passes the
child result through the real Void tag assertion. Void resumes the parent
with its previous stack, code, and locals. A non-Void word traps with
unreachable. A child trap leaves before the assertion. Both failure outcomes
give the exact VM memory and host state at this frame boundary.

The typed transfer arguments must be ready on the stack at the start. These
effects precede any rollback by an enclosing invocation. -/
theorem poolRepayRefundReturnsToCaller
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolRepayTransferChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (localsAvailable : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (rest : List Instr)
    (stack : List SorobanLean.Wasm.Value)
    (asset vector : GuestObjects.Word) (assetId : Auth.ContractId)
    (payer : StellarAsset.Address) (amount : BitVec 128)
    (target : GuestObjects.readAddress state.host.objects (GuestObjects.canonicalObjectWord asset) =
      .ok (.contractAddress assetId))
    (arguments : GuestObjects.readVector state.host.objects (GuestObjects.canonicalObjectWord vector) =
      .ok [.contractAddress ctx.contractId, payer.value, .int128 .signed amount]) :
    let parent := refundCaller state rest stack
    let before := { state with frame := { parent with
      code := .call 138 :: rest, stack := refundCallStack asset vector stack } }
    let runChild := LinkedLedger.runChild registry ctx fuel depth
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    let step := VM.step pool.core guestHost limits
    let reply := dispatchReply runChild (refundRequest assetId ctx.contractId payer amount)
      state.host state.inst.memory
    let resumed := applyRefundReply { state with frame := parent } reply
    let stops := fun trap => ∃ count final,
      VM.Terminates step before count (.error trap) final ∧
        final.inst = resumed.inst ∧ final.host = resumed.host
    match reply.result with
    | .error trap => stops trap
    | .ok (some (.i64 word)) =>
      if word &&& 255 = 2 then VM.Advances step before resumed else stops .unreachable
    | _ => False := by
  let parent := refundCaller state rest stack
  let activated := { state with
    frame := { result := none }
    callers := parent :: state.callers }
  let runChild := LinkedLedger.runChild registry ctx fuel depth
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  let reply := dispatchReply runChild (refundRequest assetId ctx.contractId payer amount)
    state.host state.inst.memory
  have entered := enter_refund_wrapper pool.core guestHost checked limits localsAvailable
    state rest stack asset vector
  have execution := poolRepayRefundDispatch pool checked registry ctx fuel depth limits
    activated asset vector assetId payer amount target arguments
  dsimp only at entered execution ⊢
  obtain ⟨_, forwarded, invoked⟩ := execution
  have preCall := VM.Advances.next entered forwarded
  have replyResult : (dispatchReply runChild (refundRequest assetId ctx.contractId payer amount)
      activated.host activated.inst.memory).result = reply.result := rfl
  rw [replyResult] at invoked
  cases outcome : reply.result with
  | error trap =>
    rw [outcome] at invoked
    obtain ⟨count, run⟩ := preCall.thenTerminates (.done invoked)
    exact ⟨count, _, run, rfl, rfl⟩
  | ok added =>
    obtain ⟨word, rfl⟩ := dispatchReply_ok_word runChild
      (refundRequest assetId ctx.contractId payer amount) state.host state.inst.memory added outcome
    rw [outcome] at invoked
    let ready := transferFrame (applyRefundReply activated reply) asset vector [] []
    have advanced : VM.Advances (VM.step pool.core guestHost limits) _ (testRefundWord ready word) :=
      preCall.trans (.next invoked .refl)
    dsimp only
    split
    · rename_i accepted
      have guard := accepts_refund_word pool.core guestHost limits ready word accepted
      exact advanced.trans (guard.trans (.next rfl .refl))
    · rename_i rejected
      obtain ⟨_, guard⟩ := rejects_refund_word pool.core guestHost limits ready word rejected
      obtain ⟨count, run⟩ := advanced.thenTerminates guard
      exact ⟨count, _, run, rfl, rfl⟩

end LendingRepay

#audit_soroban_theorem LendingRepay.poolRepayZeroRefundSkipsToken
#audit_soroban_theorem LendingRepay.poolRepayRefundDispatch
#audit_soroban_theorem LendingRepay.poolRepayRefundReturnsToCaller

open SorobanLean.Wasm SorobanLean.Host in
def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected Pool Wasm path")
  let bytes ← IO.FS.readBinFile poolPath
  unless LinkedLedger.codeHash bytes ==
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "Pool Wasm differs from the v2.1.0 SHA-256 pin")
  let .ok pool := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless LendingRepay.poolRepaySitesChecked pool.core do
    throw (IO.userError "Pool repay owner gate or refund call site differs from the checked release")
  unless LendingRepay.poolRepayZeroRefundChecked pool.core do
    throw (IO.userError "Pool repay refund helpers differ from the checked release")
  unless LendingRepay.poolRepayTransferChecked pool.core do
    throw (IO.userError "Pool repay transfer wrapper differs from the checked release")
  IO.println "Pool repay owner gate, refund call site, and token transfer helpers match."
