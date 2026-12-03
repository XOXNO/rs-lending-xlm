import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import BalanceRequest
import SupplyLoopExit
import SupplyExport

namespace LendingSupply.PoolSupplyDispatch

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word

structure SupplyEntry where
  hubId : BitVec 32
  asset : StrKey.Address
  scaled : BitVec 128
  amount : BitVec 128

private def field (name : String) (value : RuntimeVal) : RuntimeVal × RuntimeVal :=
  (.symbol name.toUTF8, value)

private def addressValue : StrKey.Address → RuntimeVal
  | .account id => .address id
  | .contract id => .contractAddress id

/-- Soroban contract-type records encode as maps with lexicographically sorted symbol keys. -/
def SupplyEntry.encode (entry : SupplyEntry) : RuntimeVal :=
  .map [field "action" (.map [
    field "amount" (.int128 .signed entry.amount),
    field "hub_asset" (.map [field "asset" (addressValue entry.asset), field "hub_id" (.u32 entry.hubId)]),
    field "position" (.map [field "scaled_amount" (.int128 .signed entry.scaled)])])]

def poolSupplyRequest (pool : Auth.ContractId) (entries : List SupplyEntry) : GuestCall.Request :=
  ⟨pool, "supply", [.vector (entries.map SupplyEntry.encode)]⟩

def supplySymbol : Word := 15645884055054

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else wasm.functions[index - wasm.imports.size]?.map (·.body)

private def suffixes : List Instr → List (List Instr)
  | [] => []
  | op :: rest => (op :: rest) :: suffixes rest

private def nestedBodies : Nat → List Instr → List (List Instr)
  | 0, _ => []
  | depth + 1, body => body :: body.flatMap fun
    | .block _ code | .loop _ code => nestedBodies depth code
    | .ite _ yes no => nestedBodies depth yes ++ nestedBodies depth no
    | _ => []

private def nestedSite (expected : List Instr) (depth : Nat) (body : List Instr) : Bool :=
  (nestedBodies depth body).any fun code =>
    (suffixes code).any (ReceiptSubtraction.checksPrefix expected)

private def operands : List Instr :=
  [.localGet 14, .const (.i64 supplySymbol), .localGet 5,
    .const (.i32 160), .numeric (.bin .i32 .add), .const (.i32 1)]

private def storeEntries : List Instr :=
  [.localGet 5, .localGet 3, .memory (.store .i64 8 3 160)]

private def supplySite : List Instr := storeEntries ++ operands ++ [.call 95, .call 263]
private def forward : List Instr := [.localGet 0, .localGet 1, .localGet 2]
private def callImport : Import := ⟨"d", "_", 6⟩
private def callType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

def controllerSupplyDispatchChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "supply")).any (fun entry => entry.kind == .func && entry.index == 420) &&
    (bodyAt wasm 420).any (nestedSite [.call 275] 16) &&
    (bodyAt wasm 275).any (nestedSite supplySite 16) &&
    (bodyAt wasm 263).any (ReceiptSubtraction.checksPrefix (forward ++ [.call 10])) &&
    decide (10 < wasm.imports.size ∧ wasm.imports[10]? = some callImport ∧
      (VM.functionType wasm 10).toOption = some callType)

private def iteratorCall : List Instr :=
  [.localGet 5, .const (.i32 160), .numeric (.bin .i32 .add), .localTee 6, .localGet 5,
    .call 182, .localGet 5, .const (.i32 16), .numeric (.bin .i32 .add), .localGet 6, .call 66]

private def loopExitSiteChecked : List Instr → Bool
  | .loop none [.block none deposits] :: afterLoop =>
    let saved := SupplyLoopExit.saveAccumulator
    ReceiptSubtraction.checksPrefix (iteratorCall ++ SupplyLoopExit.exitGuard) deposits &&
      ReceiptSubtraction.checksPrefix saved (afterLoop.take saved.length) &&
      match afterLoop.drop saved.length with
      | .loop none selector :: dispatch =>
        (selector.length == SupplyLoopExit.selectAccumulator.length) &&
          ReceiptSubtraction.checksPrefix SupplyLoopExit.selectAccumulator selector &&
          ReceiptSubtraction.checksPrefix supplySite dispatch
      | _ => false
  | _ => false

/-- The iterator call, exhaustion test, saved accumulator, selector and Pool
    dispatch belong to one checked control-flow path in helper 275. -/
def controllerSupplyLoopExitChecked (wasm : Module) : Bool :=
  (bodyAt wasm 275).any fun code => (nestedBodies 16 code).any fun nested =>
    (suffixes nested).any loopExitSiteChecked

private theorem loop_exit_site_shape {candidate : List Instr} (checked : loopExitSiteChecked candidate = true) :
    ∃ deposits bodyTail rest,
      deposits = iteratorCall ++ SupplyLoopExit.exitGuard ++ bodyTail ∧
      candidate = .loop none [.block none deposits] :: SupplyLoopExit.saveAccumulator ++
        .loop none SupplyLoopExit.selectAccumulator :: supplySite ++ rest := by
  unfold loopExitSiteChecked at checked
  split at checked
  next deposits afterLoop =>
    let saved := SupplyLoopExit.saveAccumulator
    change (_ && _ && (match afterLoop.drop saved.length with
      | .loop none selector :: dispatch =>
        (selector.length == SupplyLoopExit.selectAccumulator.length) &&
          ReceiptSubtraction.checksPrefix SupplyLoopExit.selectAccumulator selector &&
          ReceiptSubtraction.checksPrefix supplySite dispatch
      | _ => false)) = true at checked
    obtain ⟨h, continuation⟩ := Bool.and_eq_true_iff.mp checked
    obtain ⟨iteratorMatches, saveMatches⟩ := Bool.and_eq_true_iff.mp h
    obtain ⟨bodyTail, bodyShape⟩ := ReceiptSubtraction.checked_has_prefix iteratorMatches
    obtain ⟨saveTail, savedShape⟩ := ReceiptSubtraction.checked_has_prefix saveMatches
    have savedTailEmpty : saveTail = [] := by
      have len := congrArg List.length savedShape
      rw [List.length_take, List.length_append] at len
      exact List.length_eq_zero_iff.mp (by omega)
    split at continuation
    next selector dispatch dropped =>
      obtain ⟨selectorMatches, dispatchMatches⟩ := Bool.and_eq_true_iff.mp continuation
      obtain ⟨selectorLen, selectorPrefix⟩ := Bool.and_eq_true_iff.mp selectorMatches
      obtain ⟨selectorTail, selectorShape⟩ := ReceiptSubtraction.checked_has_prefix selectorPrefix
      obtain ⟨rest, dispatchShape⟩ := ReceiptSubtraction.checked_has_prefix dispatchMatches
      have selectorExact : selector = SupplyLoopExit.selectAccumulator := by
        have len := congrArg List.length selectorShape
        have expectedLen := beq_iff_eq.mp selectorLen
        rw [List.length_append] at len
        have empty : selectorTail = [] := List.length_eq_zero_iff.mp (by omega)
        simpa [empty] using selectorShape
      refine ⟨deposits, bodyTail, rest, bodyShape, ?_⟩
      congr 1
      have join := List.take_append_drop saved.length afterLoop
      rw [savedShape, savedTailEmpty, dropped, List.append_nil, selectorExact, dispatchShape] at join
      exact join.symm
    next => contradiction
  next => contradiction

private theorem loaded_loop_exit_site {wasm : Module} (checked : controllerSupplyLoopExitChecked wasm = true) :
    ∃ code nested candidate deposits bodyTail rest,
      bodyAt wasm 275 = some code ∧ nested ∈ nestedBodies 16 code ∧ candidate ∈ suffixes nested ∧
      deposits = iteratorCall ++ SupplyLoopExit.exitGuard ++ bodyTail ∧
      candidate = .loop none [.block none deposits] :: SupplyLoopExit.saveAccumulator ++
        .loop none SupplyLoopExit.selectAccumulator :: supplySite ++ rest := by
  unfold controllerSupplyLoopExitChecked at checked
  cases found : bodyAt wasm 275 with
  | none => simp [found] at checked
  | some code =>
    have accepted : (nestedBodies 16 code).any (fun nested => (suffixes nested).any loopExitSiteChecked) =
        true := by simpa [found] using checked
    obtain ⟨nested, member, someSuffix⟩ := List.any_eq_true.mp accepted
    obtain ⟨candidate, suffix, matched⟩ := List.any_eq_true.mp someSuffix
    obtain ⟨deposits, bodyTail, rest, bodyShape, shape⟩ := loop_exit_site_shape matched
    exact ⟨code, nested, candidate, deposits, bodyTail, rest, rfl, member, suffix, bodyShape, shape⟩

def poolSupplyExportChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "supply")).any (fun entry => entry.kind == .func && entry.index == 164) &&
    (VM.functionType wasm 164).toOption == some ⟨#[.i64], some .i64⟩ &&
    (LinkedLedger.link wasm).toOption.isSome && (VM.instantiate wasm).toOption.isSome

private def frame (state : VM.State σ) (locals : Array SorobanLean.Wasm.Value)
    (instructions : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State σ :=
  {state with frame := {state.frame with locals, code := instructions, stack}}

private theorem site_prefix {wasm : Module}
    (checked : controllerSupplyDispatchChecked wasm = true) :
    ∃ rest, bodyAt wasm 263 = some (forward ++ .call 10 :: rest) := by
  simp only [controllerSupplyDispatchChecked, Bool.and_eq_true] at checked
  cases found : bodyAt wasm 263 with
  | none => simp [found] at checked
  | some code =>
    have prefixChecked : ReceiptSubtraction.checksPrefix (forward ++ [.call 10]) code = true := by
      simpa [found] using checked.1.2
    obtain ⟨rest, eq⟩ := ReceiptSubtraction.checked_has_prefix prefixChecked
    exact ⟨rest, by simp [eq, List.append_assoc]⟩

private theorem supply_operand_prefix
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (locals : Array SorobanLean.Wasm.Value) (base : BitVec 32) (address : Word)
    (rest : List Instr)
    (baseLocal : locals[5]? = some (.i32 base))
    (addressLocal : locals[14]? = some (.i64 address)) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state locals (operands ++ .call 95 :: .call 263 :: rest))
      (frame state locals (.call 95 :: .call 263 :: rest)
        [.i32 1, .i32 (base + 160), .i64 supplySymbol, .i64 address]) := by
  let continuation := [.const (.i32 160), .numeric (.bin .i32 .add),
    .const (.i32 1), .call 95, .call 263] ++ rest
  let next := VM.step wasm guestHost limits
  have target : next (frame state locals (operands ++ .call 95 :: .call 263 :: rest)) =
      .next (frame state locals (.const (.i64 supplySymbol) :: .localGet 5 :: continuation)
        [.i64 address]) := by
    simpa [next, operands, frame, continuation, addressLocal] using
      VM.local_get_step wasm guestHost limits (frame state locals [] [])
        (.const (.i64 supplySymbol) :: .localGet 5 :: continuation) 14
  have scratch : next (frame state locals (.localGet 5 :: continuation)
        [.i64 supplySymbol, .i64 address]) =
      .next (frame state locals continuation [.i32 base, .i64 supplySymbol, .i64 address]) := by
    simpa [next, frame, baseLocal] using
      VM.local_get_step wasm guestHost limits
        (frame state locals [] [.i64 supplySymbol, .i64 address])
        continuation 5
  exact .next target (.next rfl (.next scratch (.next rfl (.next rfl (.next rfl .refl)))))

/-- At the checked Controller branch, the operand instructions present the
    Pool address, supply symbol and pointer/count pair for helper 95.
    This starts after the preceding store of the already serialized entries vector. -/
theorem loaded_supply_operand_prefix
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerSupplyDispatchChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (locals : Array SorobanLean.Wasm.Value) (base : BitVec 32) (address : Word)
    (baseLocal : locals[5]? = some (.i32 base))
    (addressLocal : locals[14]? = some (.i64 address)) :
    ∃ code nested tail rest, bodyAt controller.core 275 = some code ∧
      nested ∈ nestedBodies 16 code ∧ tail ∈ suffixes nested ∧ tail = supplySite ++ rest ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame state locals (operands ++ .call 95 :: .call 263 :: rest))
        (frame state locals (.call 95 :: .call 263 :: rest)
          [.i32 1, .i32 (base + 160), .i64 supplySymbol, .i64 address]) := by
  simp only [controllerSupplyDispatchChecked, Bool.and_eq_true] at checked
  cases found : bodyAt controller.core 275 with
  | none => simp [found] at checked
  | some code =>
    have siteChecked : nestedSite supplySite 16 code = true := by
      simpa [found] using checked.1.1.2
    obtain ⟨nested, member, suffixChecked⟩ := List.any_eq_true.mp siteChecked
    obtain ⟨tail, suffix, matched⟩ := List.any_eq_true.mp suffixChecked
    obtain ⟨rest, shape⟩ := ReceiptSubtraction.checked_has_prefix matched
    refine ⟨code, nested, tail, rest, rfl, member, suffix, shape, ?_⟩
    exact supply_operand_prefix controller.core guestHost limits state locals base address rest baseLocal addressLocal

/-- The wrapper adds the typed entries vector as the one Pool supply argument. -/
def supplyArguments (objects : GuestObjects.Table) (entries : List SupplyEntry)
    (entriesWire : Word) : GuestObjects.Table :=
  objects.push (.vector [⟨.vector (entries.map SupplyEntry.encode), some entriesWire⟩])

/-- The argument vector contains a single argument, itself the vector of entries.
    The inner vector has already been serialized by the Controller at the branch boundary. -/
theorem supply_vector_decodes_request
    (ctx : GuestLedger.Context) (state : GuestLedger.State) (memory : Option MemoryState)
    (typeIndex : Nat) (start : BitVec 32) (pool : Auth.ContractId) (poolIndex : Nat)
    (entries : List SupplyEntry) (entriesWire : Word)
    (poolPresent : state.objects[poolIndex]? = some (.contractAddress pool))
    (decodedEntries : GuestInt256.decode state.objects entriesWire =
      .ok (.vector (entries.map SupplyEntry.encode)))
    (room : state.objects.size < 2^31)
    (storedEntries : GuestValueMemory.readWords memory start.toNat 1 = .ok [entriesWire]) :
    let vectorWire := GuestObjects.reference state.objects.size 75
    let objects := supplyArguments state.objects entries entriesWire
    GuestLedger.invoke ctx ⟨"v", "g", typeIndex⟩
        #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)] memory state =
          ⟨.ok (some (.i64 vectorWire)), memory, {state with objects}⟩ ∧
      GuestCall.decodeRequest objects
        [.i64 (GuestObjects.reference poolIndex 77), .i64 supplySymbol, .i64 vectorWire] =
          .ok (poolSupplyRequest pool entries) := by
  let item : GuestObjects.VectorEntry := ⟨.vector (entries.map SupplyEntry.encode), some entriesWire⟩
  let vectorWire := GuestObjects.reference state.objects.size 75
  let objects := supplyArguments state.objects entries entriesWire
  have contents : GuestVector.readFromMemory state.objects memory start.toNat (1#32).toNat =
      .ok [item] := by
    simp [GuestVector.readFromMemory, storedEntries, GuestVector.readEntry, decodedEntries,
      item, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  have argumentReply : GuestVector.invoke ⟨"v", "g", typeIndex⟩
      #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)] memory state.objects =
        ⟨.ok (some (.i64 vectorWire)), memory, objects⟩ :=
    GuestVector.new_from_memory_wire _ _ _ _ _ contents room
  have prior := Array.getElem?_eq_some_iff.mp poolPresent
  have poolRoom : poolIndex < 2^31 := Nat.lt_trans prior.1 room
  have poolStillPresent : objects[poolIndex]? = some (.contractAddress pool) :=
    (Array.getElem?_push_lt prior.1).trans (congrArg some prior.2)
  have findPool : GuestObjects.readAddress objects
      (GuestObjects.canonicalObjectWord (GuestObjects.reference poolIndex 77)) =
        .ok (.contractAddress pool) := by
    simp [GuestObjects.readAddress, GuestObjects.lookup_reference _ _ _ poolRoom,
      poolStillPresent, GuestObjects.Object.tag, Pure.pure, Except.pure]
  have findVector : GuestObjects.readVector objects (GuestObjects.canonicalObjectWord vectorWire) =
      .ok [.vector (entries.map SupplyEntry.encode)] := by
    simp [vectorWire, GuestObjects.readVector, GuestObjects.vectorEntries, objects,
      GuestObjects.lookup_reference _ _ _ room, GuestObjects.Object.tag, supplyArguments,
      Bind.bind, Except.bind, Except.map, Pure.pure, Except.pure]
  refine ⟨?_, ?_⟩
  · have route : GuestLedger.route ⟨"v", "g", typeIndex⟩ = some .vector := rfl
    simp only [GuestLedger.invoke, route, argumentReply]
    rfl
  · exact GuestCall.decode_request _ _ _ _ _ _ "supply".toUTF8 _ findPool rfl (by decide) findVector

def poolContext (ctx : GuestLedger.Context) (pool : Auth.ContractId) : GuestLedger.Context :=
  {ctx with storage := {ctx.storage with currentContract := pool}}

/-- Live instance and code entries select the checked Pool artifact through
    the shared registry used by the transaction and its child calls. -/
theorem resolve_pool_artifact {bytes : ByteArray} (poolCode : Contract.Loaded bytes protocol)
    (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (pool : Auth.ContractId) (state : GuestLedger.State)
    (instanceLive : ContractTtl.loadInstance (poolContext ctx pool).ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) pool =
        .ok (.wasm (LinkedLedger.codeHash bytes)))
    (codeLive : Storage.getContractData (poolContext ctx pool).ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) .persistent
      (.code (LinkedLedger.codeHash bytes)) = .ok .wasmCode)
    (registered : registry.find? (·.hash == LinkedLedger.codeHash bytes) =
      some (LinkedLedger.Artifact.ofLoaded poolCode)) :
    LinkedLedger.resolve registry (poolContext ctx pool) state =
      .ok (.wasm (LinkedLedger.Artifact.ofLoaded poolCode)) := by
  change ContractTtl.loadInstance ctx.ttlContext _ pool = _ at instanceLive
  change Storage.getContractData ctx.ttlContext _ .persistent _ = _ at codeLive
  simp [LinkedLedger.resolve, poolContext, GuestLedger.Context.contractId, LinkedLedger.Artifact.ofLoaded,
    instanceLive, codeLive, registered, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]

private def invokePool (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) : VM.Host GuestLedger.State :=
  GuestCall.invokeKeepingState (·.objects) (fun next objects => {next with objects})
    (LinkedLedger.runChild registry ctx fuel (depth + 1))

private def supplyPoolHost (wasm : Module) (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (fuel depth : Nat) : VM.Host GuestLedger.State :=
  LinkedLedger.contractFrameHost protocol wasm ctx (LinkedLedger.runChild registry ctx fuel (depth + 1))

private theorem call_reply (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (parent next : GuestLedger.State)
    (pool : Auth.ContractId) (entries : List SupplyEntry) (address vectorWire wire : Word)
    (memory : Option MemoryState) (mutations : List RuntimeVal) (objects : GuestObjects.Table)
    (decoded : GuestCall.decodeRequest parent.objects [.i64 address, .i64 supplySymbol, .i64 vectorWire] =
      .ok (poolSupplyRequest pool entries))
    (returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (poolSupplyRequest pool entries) parent = (.ok (.vector mutations), next))
    (encoded : GuestInt256.encode parent.objects (.vector mutations) = .ok (wire, objects)) :
    invokePool registry ctx fuel depth callImport #[.i64 address, .i64 supplySymbol, .i64 vectorWire]
      memory parent = ⟨.ok (some (.i64 wire)), memory, {next with objects}⟩ := by
  have publicName : (poolSupplyRequest pool entries).functionName.startsWith "__" = false := by
    change "supply".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  unfold invokePool callImport
  rw [GuestCall.call_public_request (index := 6) (·.objects) (fun child table => {child with objects := table})
    (LinkedLedger.runChild registry ctx fuel (depth + 1)) #[.i64 address, .i64 supplySymbol, .i64 vectorWire]
    memory parent (poolSupplyRequest pool entries) decoded publicName, returned]
  change (match GuestInt256.encode parent.objects (.vector mutations) with
    | .error trap => (⟨.error trap, memory, parent⟩ : VM.HostReply GuestLedger.State)
    | .ok (result, table) => ⟨.ok (some (.i64 result)), memory, {next with objects := table}⟩) = _
  rw [encoded]

/-- The checked Controller import advances to its saved continuation with the
    child's caller-side state and the freshly encoded return word on the stack. -/
def ControllerDispatchAdvances (wasm : Module) (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (next : GuestLedger.State)
    (address vectorWire wire : Word) (objects : GuestObjects.Table) : Prop :=
  let guestHost := supplyPoolHost wasm registry ctx fuel depth
  let locals := #[.i64 address, .i64 supplySymbol, .i64 vectorWire]
  ∃ rest, bodyAt wasm 263 = some (forward ++ .call 10 :: rest) ∧
    VM.Advances (VM.step wasm guestHost limits)
      (frame state locals (forward ++ .call 10 :: rest))
      (frame {state with «host» := {next with objects}} locals rest [.i64 wire])

/-- At helper 263 the actual Controller forwards target, symbol and argument
    vector to d/_. A successful linked Pool frame returns its mutation vector
    and the committed child state to the continuation. -/
theorem loaded_controller_pool_dispatch
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (registry : LinkedLedger.Registry protocol)
    (checked : controllerSupplyDispatchChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (next : GuestLedger.State) (pool : Auth.ContractId)
    (entries : List SupplyEntry) (address vectorWire wire : Word) (mutations : List RuntimeVal)
    (objects : GuestObjects.Table)
    (decoded : GuestCall.decodeRequest state.host.objects [.i64 address, .i64 supplySymbol, .i64 vectorWire] =
      .ok (poolSupplyRequest pool entries))
    (returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (poolSupplyRequest pool entries) state.host = (.ok (.vector mutations), next))
    (encoded : GuestInt256.encode state.host.objects (.vector mutations) = .ok (wire, objects)) :
    ControllerDispatchAdvances controller.core registry ctx fuel depth limits
      state next address vectorWire wire objects := by
  unfold ControllerDispatchAdvances
  obtain ⟨rest, body⟩ := site_prefix checked
  have importChecked : decide (10 < controller.core.imports.size ∧
      controller.core.imports[10]? = some callImport ∧
      (VM.functionType controller.core 10).toOption = some callType) = true :=
    (Bool.and_eq_true_iff.mp checked).2
  obtain ⟨isImport, imported, accepted⟩ := of_decide_eq_true importChecked
  have signature : VM.functionType controller.core 10 = .ok callType := by
    cases h : VM.functionType controller.core 10 <;> simp_all [Except.toOption]
  let guestHost := supplyPoolHost controller.core registry ctx fuel depth
  let locals : Array SorobanLean.Wasm.Value := #[.i64 address, .i64 supplySymbol, .i64 vectorWire]
  let atImport := frame state locals (.call 10 :: rest) [.i64 vectorWire, .i64 supplySymbol, .i64 address]
  have step := VM.call_import_step controller.core guestHost limits atImport rest 10 callType callImport
    isImport imported signature
  have reply := call_reply _ ctx fuel depth state.host next pool entries address vectorWire wire
    state.inst.memory mutations objects decoded returned encoded
  have adapted : guestHost callImport #[.i64 address, .i64 supplySymbol, .i64 vectorWire]
      state.inst.memory state.host = ⟨.ok (some (.i64 wire)), state.inst.memory, {next with objects}⟩ := by
    have routed := LinkedLedger.contractFrameHost_call protocol controller.core ctx
      (LinkedLedger.runChild registry ctx fuel (depth + 1))
      callImport #[.i64 address, .i64 supplySymbol, .i64 vectorWire] state.inst.memory state.host
      memoryExported (by decide)
    exact routed.trans reply
  refine ⟨rest, body, .next rfl (.next rfl (.next rfl (.next ?_ .refl)))⟩
  simpa [frame, atImport, locals, callType, SorobanLean.Wasm.Value.type, adapted] using step

private def vectorHelperType : FuncType := ⟨#[.i32, .i32], some .i64⟩

private def helperChecked (wasm : Module) (index : Nat) (ty : FuncType) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some ty) &&
    (wasm.functions[index - wasm.imports.size]?).any (·.locals.isEmpty)

private theorem checked_helper {wasm : Module} {index : Nat} {ty : FuncType}
    (checked : helperChecked wasm index ty = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ (VM.functionType wasm index) = .ok ty ∧
      wasm.functions[index - wasm.imports.size]? = some fn ∧ fn.locals = #[] := by
  obtain ⟨signature, locals⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typeChecked⟩ := of_decide_eq_true signature
  have foundType : VM.functionType wasm index = .ok ty := by
    cases h : VM.functionType wasm index <;> simp_all [Except.toOption]
  cases h : wasm.functions[index - wasm.imports.size]? with
  | none => simp [h] at locals
  | some fn =>
    exact ⟨fn, defined, foundType, rfl, by simpa [h, Array.isEmpty_iff] using locals⟩

private def resultTagCode : List Instr :=
  [.localTee 0, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 75), .numeric (.rel .i64 .ne)]

private def resultGuard : Instr := .ite none [.unreachable] []

private def resultCode : List Instr := resultTagCode ++ [resultGuard, .localGet 0]

private def resultTailChecked : List Instr → Bool
  | [.ite none [.unreachable] [], .localGet 0] => true
  | _ => false

private theorem checked_result_tail {code : List Instr} (checked : resultTailChecked code = true) :
    code = [resultGuard, .localGet 0] := by
  unfold resultTailChecked at checked
  split at checked
  · rfl
  · contradiction

private def checkedResultCode (body : List Instr) : Bool :=
  let rest := body.drop 4
  ReceiptSubtraction.checksPrefix resultTagCode rest && resultTailChecked (rest.drop 5)

private theorem result_code_eq {body rest : List Instr}
    (shape : body = forward ++ .call 10 :: rest)
    (checked : checkedResultCode body = true) :
    rest = resultCode := by
  have both : ReceiptSubtraction.checksPrefix resultTagCode rest = true ∧
      resultTailChecked (rest.drop 5) = true := by
    have afterImport : body.drop 4 = rest := by rw [shape]; rfl
    simpa only [checkedResultCode, afterImport, Bool.and_eq_true] using checked
  obtain ⟨tail, rfl⟩ := ReceiptSubtraction.checked_has_prefix both.1
  have afterTag : (resultTagCode ++ tail).drop 5 = tail := rfl
  have exactTail := checked_result_tail (by simpa only [afterTag] using both.2)
  rw [exactTail]
  rfl

def controllerSupplyFramesChecked (wasm : Module) : Bool :=
  helperChecked wasm 95 vectorHelperType &&
    helperChecked wasm 263 callType &&
    (bodyAt wasm 95).any (fun body => body.length == 13) &&
    (bodyAt wasm 263).any checkedResultCode

private theorem after_vector_helper {wasm : Module} {fn : Function}
    (checked : controllerSupplyFramesChecked wasm = true)
    (found : wasm.functions[95 - wasm.imports.size]? = some fn)
    (defined : wasm.imports.size ≤ 95) {setup rest : List Instr}
    (shape : fn.body = setup ++ .call 39 :: rest) (length : setup.length = 12) :
    rest = [] := by
  have noImport : ¬ 95 < wasm.imports.size := Nat.not_lt.mpr defined
  have count := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
  simp [bodyAt, noImport, found, shape, length] at count
  exact List.length_eq_zero_iff.mp (by omega)

private theorem store_supply_argument (memory : MemoryState) (base : BitVec 32) (entriesWire : Word)
    (bounds : base.toNat + 168 ≤ memory.bytes.size) (addressRange : base.toNat + 168 < 2^32) :
    ∃ written,
      Memory.store memory.bytes base 160 8 entriesWire = .ok written ∧
      GuestValueMemory.readWords (some { memory with bytes := written }) (base + 160).toNat 1 =
        .ok [entriesWire] := by
  let start := base.toNat + 160
  have inBounds : start + 8 ≤ memory.bytes.size := by omega
  have ptr : (base + 160).toNat = start := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change start < 2^32; omega)
  let written := Memory.writeBytes memory.bytes start (Memory.disassembleLE entriesWire.toNat 8)
  have stored : Memory.store memory.bytes base 160 8 entriesWire = .ok written := by
    unfold Memory.store
    change (if start + 8 ≤ memory.bytes.size then Except.ok written else Except.error Memory.Trap.outOfBounds) = _
    rw [ite_eq_left inBounds]
  have addr : start + 8 < 2^32 := by omega
  have range : GuestValueMemory.checkRange (some { memory with bytes := written }) start 1 =
      .ok { memory with bytes := written } := by
    simp [GuestValueMemory.checkRange, written, Nat.not_lt.mpr inBounds,
      Nat.not_le.mpr addr]
  have slice := Memory.readBytes_writeBytes memory.bytes (Memory.disassembleLE entriesWire.toNat 8)
    (start := start) (by simpa using inBounds)
  rw [Memory.disassembleLE_length] at slice
  refine ⟨written, stored, ?_⟩
  rw [ptr]
  simp [GuestValueMemory.readWords, range, Bind.bind, Except.bind, Pure.pure, Except.pure,
    written, slice, Memory.assemble_disassemble]
  rw [Nat.mod_eq_of_lt (by simpa using entriesWire.isLt)]
  simp

private theorem supplies_argument_store (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (locals : Array SorobanLean.Wasm.Value)
    (rest : List Instr) (memory : MemoryState) (written : Memory.LinearMemory)
    (base : BitVec 32) (wire : Word) (visible : state.inst.memory = some memory)
    (baseLocal : locals[5]? = some (.i32 base)) (entryLocal : locals[3]? = some (.i64 wire))
    (stored : Memory.store memory.bytes base 160 8 wire = .ok written) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state locals (storeEntries ++ rest))
      (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
        locals rest) := by
  let op := MemoryOp.store .i64 8 3 160
  let step := VM.step wasm guestHost limits
  have loadBase : step (frame state locals (storeEntries ++ rest)) =
      .next (frame state locals (.localGet 3 :: .memory op :: rest) [.i32 base]) := by
    simpa [frame, storeEntries, step, op, baseLocal] using
      VM.local_get_step wasm guestHost limits (frame state locals []) (.localGet 3 :: .memory op :: rest) 5
  have loadEntry : step (frame state locals (.localGet 3 :: .memory op :: rest) [.i32 base]) =
      .next (frame state locals (.memory op :: rest) [.i64 wire, .i32 base]) := by
    simpa [frame, step, entryLocal] using
      VM.local_get_step wasm guestHost limits (frame state locals [] [.i32 base]) (.memory op :: rest) 3
  have wrote : step (frame state locals (.memory op :: rest) [.i64 wire, .i32 base]) =
      .next (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
        locals rest) := by
    simpa only [step, frame, op] using ReceiptSubtraction.step_store_i64 wasm guestHost limits
      (frame state locals []) memory base 160 wire written rest visible stored
  exact .next loadBase (.next loadEntry (.next wrote .refl))

private theorem checks_returned_pool_vector (wasm : Module) (guestHost : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (address vectorWire wire : Word)
    (tag : wire &&& 255 = 75) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state #[.i64 address, .i64 supplySymbol, .i64 vectorWire] resultCode [.i64 wire])
      (frame state #[.i64 wire, .i64 supplySymbol, .i64 vectorWire] [] [.i64 wire]) := by
  let step := VM.step wasm guestHost limits
  let locals : Array SorobanLean.Wasm.Value := #[.i64 wire, .i64 supplySymbol, .i64 vectorWire]
  let finalRead : List Instr := [.localGet 0]
  let branch := frame state locals (resultGuard :: finalRead) [.i32 0]
  have cmp : step (frame state locals (.numeric (.rel .i64 .ne) :: resultGuard :: finalRead)
      [.i64 75, .i64 (wire &&& 255)]) = .next branch := by
    rw [tag]
    rfl
  let label : VM.Label := ⟨.block, none, [], finalRead⟩
  let checkedState := { (frame state locals []) with
    frame := { (frame state locals []).frame with labels := label :: state.frame.labels } }
  have ranIf : step branch = .next checkedState := rfl
  have exited : step checkedState = .next (frame state locals finalRead) := by
    have closed := VM.end_label_step wasm guestHost limits checkedState label state.frame.labels rfl
    simpa [step, checkedState, frame, label] using closed
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next cmp
    (.next ranIf (.next exited (.next rfl .refl)))))))

private theorem supply_calls_linked_pool_at
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (registry : LinkedLedger.Registry protocol)
    (checked : controllerSupplyDispatchChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (framesChecked : controllerSupplyFramesChecked controller.core = true)
    (vectorChecked : BalanceRequest.controllerBalanceRequestsChecked controller.core = true)
    (vectorImportChecked : BalanceRequest.controllerBalanceVectorImportChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (next : GuestLedger.State) (pool : Auth.ContractId) (poolIndex : Nat)
    (entries : List SupplyEntry) (base : BitVec 32) (entriesWire wire : Word)
    (mutations : List RuntimeVal) (objects : GuestObjects.Table) (rest : List Instr)
    (baseLocal : state.frame.locals[5]? = some (.i32 base))
    (targetLocal : state.frame.locals[14]? = some (.i64 (GuestObjects.reference poolIndex 77)))
    (entriesLocal : state.frame.locals[3]? = some (.i64 entriesWire))
    (poolPresent : state.host.objects[poolIndex]? = some (.contractAddress pool))
    (decodedEntries : GuestInt256.decode state.host.objects entriesWire =
      .ok (.vector (entries.map SupplyEntry.encode)))
    (objectRoom : state.host.objects.size < 2^31)
    (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 168 ≤ memory.bytes.size) (addressRange : base.toNat + 168 < 2^32)
    (localsRoom : 3 ≤ limits.locals)
    (returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (poolSupplyRequest pool entries) {state.host with objects := supplyArguments state.host.objects entries entriesWire} =
        (.ok (.vector mutations), next))
    (encoded : GuestInt256.encode (supplyArguments state.host.objects entries entriesWire)
      (.vector mutations) = .ok (wire, objects)) :
    let guestHost := supplyPoolHost controller.core registry ctx fuel depth
    ∃ written,
      Memory.store memory.bytes base 160 8 entriesWire = .ok written ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame state state.frame.locals (supplySite ++ rest))
        (frame { state with
          «host» := {next with objects}
          inst := {state.inst with memory := some {memory with bytes := written}} }
          state.frame.locals rest [.i64 wire]) := by
  dsimp only
  let wasm := controller.core
  let guestHost := supplyPoolHost wasm registry ctx fuel depth
  let step := VM.step wasm guestHost limits
  let address := GuestObjects.reference poolIndex 77
  let count : BitVec 32 := 1
  let start := base + 160
  let argWire := GuestObjects.reference state.host.objects.size 75
  let argObjects := supplyArguments state.host.objects entries entriesWire
  let argState : GuestLedger.State := {state.host with objects := argObjects}
  obtain ⟨written, stored, read⟩ := store_supply_argument memory base entriesWire bounds addressRange
  let newMemory : MemoryState := {memory with bytes := written}
  let storedState := {state with inst := {state.inst with memory := some newMemory}}
  have placed := supply_operand_prefix wasm guestHost limits storedState state.frame.locals base address rest
    baseLocal targetLocal
  let continuation := .call 95 :: .call 263 :: rest
  have storeTrace : VM.Advances step (frame state state.frame.locals (supplySite ++ rest))
      (frame storedState state.frame.locals (operands ++ continuation)) := by
    simpa [supplySite, continuation, List.append_assoc, storedState, newMemory] using
      supplies_argument_store wasm guestHost limits state state.frame.locals
        (operands ++ continuation) memory written base entriesWire visible baseLocal entriesLocal stored
  obtain ⟨vectorReply, decoded⟩ :=
    supply_vector_decodes_request ctx state.host (some newMemory) 1 start pool poolIndex entries entriesWire
      poolPresent decodedEntries objectRoom read
  have reply : guestHost BalanceRequest.vectorImport
      #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 count)] storedState.inst.memory storedState.host =
        ⟨.ok (some (.i64 argWire)), storedState.inst.memory, argState⟩ := by
    let argv : Array SorobanLean.Wasm.Value := #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 count)]
    have notSigned : storedState.host.signedAuthorization.bind (fun _ =>
        GuestAuth.decodeRequest storedState.host.objects BalanceRequest.vectorImport argv) = none := by
      cases storedState.host.signedAuthorization <;> rfl
    have routed := LinkedLedger.contractFrameHost_ledger protocol wasm ctx
      (LinkedLedger.runChild registry ctx fuel (depth + 1)) BalanceRequest.vectorImport argv
      storedState.inst.memory storedState.host memoryExported (by decide) (by decide)
      (.inl (by decide)) (by decide) notSigned
    exact routed.trans vectorReply
  obtain ⟨vectorFn, vectorDefined, vectorType, vectorFunction, vectorNoLocals⟩ :=
    checked_helper (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp
      (Bool.and_eq_true_iff.mp framesChecked).1).1).1
  let atVector := frame storedState state.frame.locals continuation [.i32 count, .i32 start, .i64 supplySymbol, .i64 address]
  let vectorCaller := { atVector.frame with code := .call 263 :: rest, stack := [.i64 supplySymbol, .i64 address] }
  let vectorState : VM.State GuestLedger.State := {
    atVector with
    frame := { result := some .i64, locals := #[.i32 start, .i32 count], code := vectorFn.body }
    callers := vectorCaller :: atVector.callers }
  have enterVector : step atVector = .next vectorState := by
    have trace := VM.call_defined_step wasm guestHost limits atVector (.call 263 :: rest) 95
      vectorHelperType vectorFn vectorDefined vectorFunction vectorType
    have enough : ¬ 2 > limits.locals := by omega
    simpa [step, atVector, frame, continuation, vectorState, vectorCaller, vectorNoLocals,
      vectorHelperType, SorobanLean.Wasm.Value.type, enough] using trace
  obtain ⟨vectorRest, vectorShape, built⟩ :=
    BalanceRequest.loaded_vector_reply controller vectorChecked vectorImportChecked guestHost limits
      vectorState argState start count argWire reply
  have vectorBody : bodyAt wasm 95 = some vectorFn.body := by
    simp [wasm, bodyAt, Nat.not_lt.mpr vectorDefined, vectorFunction]
  have exactBody := Option.some.inj (vectorBody.symm.trans vectorShape)
  have empty : vectorRest = [] :=
    after_vector_helper framesChecked vectorFunction vectorDefined exactBody rfl
  let vectorDone := frame {vectorState with «host» := argState} #[.i32 start, .i32 count] [] [.i64 argWire]
  have ranVector : VM.Advances step vectorState vectorDone := by
    rw [← exactBody, empty] at built
    exact built
  let atPool := frame {storedState with «host» := argState} state.frame.locals
    (.call 263 :: rest) [.i64 argWire, .i64 supplySymbol, .i64 address]
  have leaveVector : step vectorDone = .next atPool := by
    have finished := VM.end_function_step wasm guestHost limits vectorDone rfl
    simpa [step, atPool, vectorDone, vectorState, vectorCaller, atVector, frame,
      SorobanLean.Wasm.Value.type] using finished
  obtain ⟨poolFn, poolDefined, poolType, poolFunction, poolNoLocals⟩ :=
    checked_helper (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp
      (Bool.and_eq_true_iff.mp framesChecked).1).1).2
  let poolLocals : Array SorobanLean.Wasm.Value := #[.i64 address, .i64 supplySymbol, .i64 argWire]
  let poolCaller := { atPool.frame with code := rest, stack := [] }
  let poolState : VM.State GuestLedger.State := {
    atPool with
    frame := { result := some .i64, locals := poolLocals, code := poolFn.body }
    callers := poolCaller :: atPool.callers }
  have enterPool : step atPool = .next poolState := by
    have trace := VM.call_defined_step wasm guestHost limits atPool rest 263
      callType poolFn poolDefined poolFunction poolType
    have enough : ¬ 3 > limits.locals := by omega
    simpa [step, atPool, frame, poolState, poolCaller, poolLocals, poolNoLocals,
      callType, SorobanLean.Wasm.Value.type, enough] using trace
  obtain ⟨poolRest, poolShape, called⟩ :=
    loaded_controller_pool_dispatch controller registry checked memoryExported ctx fuel depth limits poolState
      next pool entries address argWire wire mutations objects decoded returned encoded
  have poolBody : bodyAt wasm 263 = some poolFn.body := by
    simp [wasm, bodyAt, Nat.not_lt.mpr poolDefined, poolFunction]
  have exactPoolBody := Option.some.inj (poolBody.symm.trans poolShape)
  let final := frame {poolState with «host» := {next with objects}} poolLocals poolRest [.i64 wire]
  have ranPool : VM.Advances step poolState final := by
    rw [← exactPoolBody] at called
    exact called
  have checkedResult : checkedResultCode poolFn.body = true := by
    have accepted := (Bool.and_eq_true_iff.mp framesChecked).2
    change (bodyAt wasm 263).any checkedResultCode = true at accepted
    simpa only [poolBody, Option.any_some] using accepted
  have poolRestEq := result_code_eq exactPoolBody checkedResult
  let resultState := {poolState with «host» := {next with objects}}
  let checkedPool := frame resultState #[.i64 wire, .i64 supplySymbol, .i64 argWire] [] [.i64 wire]
  have checkedWire :=
    checks_returned_pool_vector wasm guestHost limits resultState address argWire wire
      (GuestInt256.encoded_vector_tag _ _ _ _ encoded)
  have ranGuard : VM.Advances step final checkedPool := by
    simpa only [final, poolRestEq] using checkedWire
  let resumed := frame {storedState with «host» := {next with objects}} state.frame.locals rest [.i64 wire]
  have leavePool : step checkedPool = .next resumed := by
    have finished := VM.end_function_step wasm guestHost limits checkedPool rfl
    simpa [step, checkedPool, resumed, resultState, poolState, poolCaller, atPool, frame,
      SorobanLean.Wasm.Value.type] using finished
  refine ⟨written, stored, ?_⟩
  have poolTrace : VM.Advances step atPool resumed :=
    .next enterPool (ranPool.trans (ranGuard.trans (.next leavePool .refl)))
  have vectorTrace : VM.Advances step atVector resumed :=
    .next enterVector (ranVector.trans (.next leaveVector poolTrace))
  exact storeTrace.trans (placed.trans vectorTrace)

/-- The released Controller stores the already encoded entries vector, builds
the singleton invocation vector, then runs the linked Pool call. The trace
starts at the checked store in helper 275 and resumes in that same frame with
the returned mutation vector. The encoding of the entries and the child
Pool computation are the adjacent proof obligations. -/
theorem loaded_supply_calls_linked_pool
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (registry : LinkedLedger.Registry protocol)
    (checked : controllerSupplyDispatchChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (framesChecked : controllerSupplyFramesChecked controller.core = true)
    (vectorChecked : BalanceRequest.controllerBalanceRequestsChecked controller.core = true)
    (vectorImportChecked : BalanceRequest.controllerBalanceVectorImportChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (next : GuestLedger.State) (pool : Auth.ContractId) (poolIndex : Nat)
    (entries : List SupplyEntry) (base : BitVec 32) (entriesWire wire : Word)
    (mutations : List RuntimeVal) (objects : GuestObjects.Table)
    (baseLocal : state.frame.locals[5]? = some (.i32 base))
    (targetLocal : state.frame.locals[14]? = some (.i64 (GuestObjects.reference poolIndex 77)))
    (entriesLocal : state.frame.locals[3]? = some (.i64 entriesWire))
    (poolPresent : state.host.objects[poolIndex]? = some (.contractAddress pool))
    (decodedEntries : GuestInt256.decode state.host.objects entriesWire =
      .ok (.vector (entries.map SupplyEntry.encode)))
    (objectRoom : state.host.objects.size < 2^31)
    (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 168 ≤ memory.bytes.size) (addressRange : base.toNat + 168 < 2^32)
    (localsRoom : 3 ≤ limits.locals)
    (returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (poolSupplyRequest pool entries) {state.host with objects := supplyArguments state.host.objects entries entriesWire} =
        (.ok (.vector mutations), next))
    (encoded : GuestInt256.encode (supplyArguments state.host.objects entries entriesWire)
      (.vector mutations) = .ok (wire, objects)) :
    let guestHost := supplyPoolHost controller.core registry ctx fuel depth
    ∃ code nested tail rest written,
      bodyAt controller.core 275 = some code ∧ nested ∈ nestedBodies 16 code ∧
      tail ∈ suffixes nested ∧ tail = supplySite ++ rest ∧
      Memory.store memory.bytes base 160 8 entriesWire = .ok written ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame state state.frame.locals tail)
        (frame { state with
          «host» := {next with objects}
          inst := {state.inst with memory := some {memory with bytes := written}} }
          state.frame.locals rest [.i64 wire]) := by
  dsimp only
  obtain ⟨code, nested, tail, rest, found, nestedMember, tailMember, shape, _⟩ :=
    loaded_supply_operand_prefix controller checked
      (supplyPoolHost controller.core registry ctx fuel depth)
      limits state state.frame.locals base (GuestObjects.reference poolIndex 77) baseLocal targetLocal
  obtain ⟨written, stored, trace⟩ := supply_calls_linked_pool_at controller registry checked
    memoryExported framesChecked vectorChecked vectorImportChecked ctx fuel depth limits state memory
    next pool poolIndex entries base entriesWire wire mutations objects rest baseLocal targetLocal
    entriesLocal poolPresent decodedEntries objectRoom visible bounds addressRange localsRoom returned encoded
  exact ⟨code, nested, tail, rest, written, found, nestedMember, tailMember, shape, stored, shape ▸ trace⟩

/-- Immediately after the iterator writes an exhausted status, the checked
    Controller helper passes the exact accumulated SupplyEntry vector from
    local 12 to the linked Pool supply call, then receives the checked vector
    of Pool mutations. The exhausted status and Pool child result are premises. -/
theorem loaded_exhausted_supply_calls_linked_pool
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (registry : LinkedLedger.Registry protocol)
    (checked : controllerSupplyDispatchChecked controller.core = true)
    (exitChecked : controllerSupplyLoopExitChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (framesChecked : controllerSupplyFramesChecked controller.core = true)
    (vectorChecked : BalanceRequest.controllerBalanceRequestsChecked controller.core = true)
    (vectorImportChecked : BalanceRequest.controllerBalanceVectorImportChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (next : GuestLedger.State) (pool : Auth.ContractId) (poolIndex : Nat)
    (entries : List SupplyEntry) (base status old6 : BitVec 32) (entriesWire wire old1 old3 : Word)
    (mutations : List RuntimeVal) (objects : GuestObjects.Table)
    (baseLocal : state.frame.locals[5]? = some (.i32 base))
    (targetLocal : state.frame.locals[14]? = some (.i64 (GuestObjects.reference poolIndex 77)))
    (selectorSlot : state.frame.locals[1]? = some (.i64 old1))
    (selectorTarget : state.frame.locals[3]? = some (.i64 old3))
    (selectorControl : state.frame.locals[6]? = some (.i32 old6))
    (accumulated : state.frame.locals[12]? = some (.i64 entriesWire))
    (poolPresent : state.host.objects[poolIndex]? = some (.contractAddress pool))
    (decodedEntries : GuestInt256.decode state.host.objects entriesWire =
      .ok (.vector (entries.map SupplyEntry.encode)))
    (objectRoom : state.host.objects.size < 2^31)
    (visible : state.inst.memory = some memory)
    (statusWord : Memory.loadU 32 4 memory.bytes base 16 = .ok status)
    (exhausted : status &&& 1 = 0)
    (bounds : base.toNat + 168 ≤ memory.bytes.size) (addressRange : base.toNat + 168 < 2^32)
    (localsRoom : 3 ≤ limits.locals)
    (returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (poolSupplyRequest pool entries) {state.host with objects := supplyArguments state.host.objects entries entriesWire} =
        (.ok (.vector mutations), next))
    (encoded : GuestInt256.encode (supplyArguments state.host.objects entries entriesWire)
      (.vector mutations) = .ok (wire, objects)) :
    let guestHost := supplyPoolHost controller.core registry ctx fuel depth
    let locals := SupplyLoopExit.dispatchLocals state.frame.locals entriesWire
    ∃ code nested candidate deposits bodyTail rest saved written,
      bodyAt controller.core 275 = some code ∧ nested ∈ nestedBodies 16 code ∧ candidate ∈ suffixes nested ∧
      deposits = iteratorCall ++ SupplyLoopExit.exitGuard ++ bodyTail ∧
      candidate = .loop none [.block none deposits] :: SupplyLoopExit.saveAccumulator ++
        .loop none SupplyLoopExit.selectAccumulator :: supplySite ++ rest ∧
      Memory.store memory.bytes base 64 8 entriesWire = .ok saved ∧
      Memory.store saved base 160 8 entriesWire = .ok written ∧
      locals[12]? = some (.i64 entriesWire) ∧ locals[3]? = some (.i64 entriesWire) ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame {state with frame := {state.frame with labels :=
          ⟨.block, none, [], []⟩ :: ⟨.loop [.block none deposits], none, [],
            SupplyLoopExit.saveAccumulator ++ .loop none SupplyLoopExit.selectAccumulator ::
              supplySite ++ rest⟩ :: state.frame.labels}}
          state.frame.locals (SupplyLoopExit.exitGuard ++ bodyTail))
        (frame { state with
          «host» := {next with objects}
          inst := {state.inst with memory := some {memory with bytes := written}} }
          locals rest [.i64 wire]) := by
  dsimp only
  obtain ⟨code, nested, candidate, deposits, bodyTail, rest, found, member, suffix, bodyShape, shape⟩ :=
    loaded_loop_exit_site exitChecked
  have saveBounds : Memory.effectiveAddress base 64#32 + 8 ≤ memory.bytes.size := by
    change base.toNat + 64 + 8 ≤ memory.bytes.size
    omega
  obtain ⟨savedBytes, saved⟩ : ∃ written, Memory.store memory.bytes base 64#32 8 entriesWire = .ok written := by
    cases result : Memory.store memory.bytes base 64#32 8 entriesWire with
    | ok written => exact ⟨written, rfl⟩
    | error trap =>
      cases trap
      have outside := (Memory.store_trap_iff memory.bytes base 64#32 8 entriesWire).mp result
      exact False.elim (Nat.not_lt_of_ge saveBounds outside)
  let savedMemory := {memory with bytes := savedBytes}
  let locals := SupplyLoopExit.dispatchLocals state.frame.locals entriesWire
  let atDispatch : VM.State GuestLedger.State := {
    state with
    frame := {state.frame with locals}
    inst := {state.inst with memory := some savedMemory} }
  let guestHost := supplyPoolHost controller.core registry ctx fuel depth
  have traceExit := SupplyLoopExit.advances_to_dispatch controller.core guestHost limits state memory
    bodyTail [.block none deposits] (supplySite ++ rest) base status entriesWire old1 old3 old6
    savedBytes baseLocal selectorSlot selectorTarget selectorControl accumulated visible statusWord exhausted saved
  have stays := SupplyLoopExit.dispatch_preserves_local state.frame.locals entriesWire
  have dispatchBase : locals[5]? = some (.i32 base) :=
    (stays 5 (by decide) (by decide) (by decide)).trans baseLocal
  have dispatchTarget : locals[14]? = some (.i64 (GuestObjects.reference poolIndex 77)) :=
    (stays 14 (by decide) (by decide) (by decide)).trans targetLocal
  have originalEntry : locals[12]? = some (.i64 entriesWire) :=
    (stays 12 (by decide) (by decide) (by decide)).trans accumulated
  have dispatchedEntry : locals[3]? = some (.i64 entriesWire) :=
    SupplyLoopExit.dispatch_reads_accumulator _ _ (Array.getElem?_eq_some_iff.mp selectorTarget).1
  have dispatchBounds : base.toNat + 168 ≤ savedBytes.size := by
    have sizeEq : savedBytes.size = memory.bytes.size := (Memory.store_spec saved).1
    rwa [sizeEq]
  obtain ⟨written, stored, traceCall⟩ := supply_calls_linked_pool_at controller registry checked
    memoryExported framesChecked vectorChecked vectorImportChecked ctx fuel depth limits atDispatch savedMemory
    next pool poolIndex entries base entriesWire wire mutations objects rest dispatchBase dispatchTarget
    dispatchedEntry poolPresent decodedEntries objectRoom rfl dispatchBounds addressRange localsRoom returned encoded
  exact ⟨code, nested, candidate, deposits, bodyTail, rest, savedBytes, written, found, member, suffix,
    bodyShape, shape, saved, stored, originalEntry, dispatchedEntry, traceExit.trans traceCall⟩

end LendingSupply.PoolSupplyDispatch

#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.loaded_supply_operand_prefix
#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.supply_vector_decodes_request
#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.resolve_pool_artifact
#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.loaded_controller_pool_dispatch
#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.loaded_supply_calls_linked_pool
#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.loaded_exhausted_supply_calls_linked_pool

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controllerPath, poolPath] := args | throw (IO.userError "expected Controller and Pool Wasm paths")
  let controllerBytes ← IO.FS.readBinFile controllerPath
  let poolBytes ← IO.FS.readBinFile poolPath
  let .ok controller := Contract.load controllerBytes 28 | throw (IO.userError "invalid Controller Wasm")
  let .ok pool := Contract.load poolBytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless LendingSupply.SupplyExport.controllerSupplyEntryChecked controller.core do
    throw (IO.userError "Controller supply export and account decoder ABI differ from the checked release shape")
  unless LendingSupply.SupplyExport.controllerSupplyPauseEntryChecked controller.core do
    throw (IO.userError "Controller Supply admission or pause entry differs from the checked release shape")
  unless LendingSupply.SupplyExport.controllerSupplySpokeGuardChecked controller.core do
    throw (IO.userError "Controller post-decoder spoke tag guard differs from the checked release shape")
  unless LendingVerification.AccountIdDecoder.objectChecked controller.core do
    throw (IO.userError "Controller Account ID decoder or U64 object import differs from the checked release shape")
  unless LendingSupply.PoolSupplyDispatch.controllerSupplyDispatchChecked controller.core do
    throw (IO.userError "Controller supply call site differs from the checked release shape")
  unless LendingSupply.PoolSupplyDispatch.controllerSupplyFramesChecked controller.core &&
      LendingSupply.BalanceRequest.controllerBalanceRequestsChecked controller.core &&
      LendingSupply.BalanceRequest.controllerBalanceVectorImportChecked controller.core do
    throw (IO.userError "Controller supply helpers differ from the checked call and return frames")
  unless LendingSupply.PoolSupplyDispatch.controllerSupplyLoopExitChecked controller.core do
    throw (IO.userError "Controller iterator exit differs from the checked release shape")
  unless LendingSupply.PoolSupplyDispatch.poolSupplyExportChecked pool.core do
    throw (IO.userError "Pool supply export differs from the checked release shape")
  IO.println "Controller supply export, account ID decoder, iterator exit, call frames, and linked Pool export match."
