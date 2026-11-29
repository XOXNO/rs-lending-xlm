import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import ReceiptSubtraction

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

private def supplySymbol : Word := 15645884055054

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
    let continuation := [.const (.i32 160), .numeric (.bin .i32 .add),
      .const (.i32 1), .call 95, .call 263] ++ rest
    let next := VM.step controller.core guestHost limits
    have target : next (frame state locals (operands ++ .call 95 :: .call 263 :: rest)) =
        .next (frame state locals (.const (.i64 supplySymbol) :: .localGet 5 :: continuation)
          [.i64 address]) := by
      simpa [next, operands, frame, continuation, addressLocal] using
        VM.local_get_step controller.core guestHost limits (frame state locals [] [])
          (.const (.i64 supplySymbol) :: .localGet 5 :: continuation) 14
    have scratch : next (frame state locals (.localGet 5 :: continuation)
          [.i64 supplySymbol, .i64 address]) =
        .next (frame state locals continuation [.i32 base, .i64 supplySymbol, .i64 address]) := by
      simpa [next, frame, baseLocal] using
        VM.local_get_step controller.core guestHost limits
          (frame state locals [] [.i64 supplySymbol, .i64 address])
          continuation 5
    exact .next target (.next rfl (.next scratch (.next rfl (.next rfl (.next rfl .refl)))))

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
    ∃ vectorWire objects,
      GuestLedger.invoke ctx ⟨"v", "g", typeIndex⟩
        #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)] memory state =
          ⟨.ok (some (.i64 vectorWire)), memory, {state with objects}⟩ ∧
      GuestCall.decodeRequest objects
        [.i64 (GuestObjects.reference poolIndex 77), .i64 supplySymbol, .i64 vectorWire] =
          .ok (poolSupplyRequest pool entries) := by
  let item : GuestObjects.VectorEntry := ⟨.vector (entries.map SupplyEntry.encode), some entriesWire⟩
  let vectorWire := GuestObjects.reference state.objects.size 75
  let objects := state.objects.push (.vector [item])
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
    simp [vectorWire, GuestObjects.readVector, GuestObjects.vectorEntries, objects, item,
      GuestObjects.lookup_reference _ _ _ room, GuestObjects.Object.tag,
      Bind.bind, Except.bind, Except.map, Pure.pure, Except.pure]
  refine ⟨vectorWire, objects, ?_, ?_⟩
  · have route : GuestLedger.route ⟨"v", "g", typeIndex⟩ = some .vector := rfl
    simp only [GuestLedger.invoke, route, argumentReply]
  · exact GuestCall.decode_request _ _ _ _ _ _ "supply".toUTF8 _ findPool rfl (by decide) findVector

def poolContext (ctx : GuestLedger.Context) (pool : Auth.ContractId) : GuestLedger.Context :=
  {ctx with storage := {ctx.storage with currentContract := pool}}

/-- Live instance and code entries select the checked Pool artifact through
    the registry path in LinkedLedger. The registry contains only this artifact. -/
theorem resolve_pool_artifact {bytes : ByteArray} (poolCode : Contract.Loaded bytes protocol)
    (ctx : GuestLedger.Context) (pool : Auth.ContractId) (state : GuestLedger.State)
    (instanceLive : ContractTtl.loadInstance (poolContext ctx pool).ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) pool =
        .ok (.wasm (LinkedLedger.codeHash bytes)))
    (codeLive : Storage.getContractData (poolContext ctx pool).ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) .persistent
      (.code (LinkedLedger.codeHash bytes)) = .ok .wasmCode) :
    LinkedLedger.resolve [LinkedLedger.Artifact.ofLoaded poolCode] (poolContext ctx pool) state =
      .ok (.wasm (LinkedLedger.Artifact.ofLoaded poolCode)) := by
  change ContractTtl.loadInstance ctx.ttlContext _ pool = _ at instanceLive
  change Storage.getContractData ctx.ttlContext _ .persistent _ = _ at codeLive
  simp [LinkedLedger.resolve, poolContext, GuestLedger.Context.contractId, LinkedLedger.Artifact.ofLoaded,
    instanceLive, codeLive, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]

private def invokePool (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) : VM.Host GuestLedger.State :=
  GuestCall.invokeKeepingState (·.objects) (fun next objects => {next with objects})
    (LinkedLedger.runChild registry ctx fuel (depth + 1))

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
  unfold invokePool GuestCall.invokeKeepingState
  change (match GuestCall.decodeRequest parent.objects [.i64 address, .i64 supplySymbol, .i64 vectorWire] with
    | .error trap => (⟨.error trap, memory, parent⟩ : VM.HostReply GuestLedger.State)
    | .ok _ => _) = _
  rw [decoded]
  dsimp only
  have publicName : (poolSupplyRequest pool entries).functionName.startsWith "__" = false := by
    change "supply".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  rw [publicName, returned]
  change (match GuestInt256.encode parent.objects (.vector mutations) with
    | .error trap => (⟨.error trap, memory, parent⟩ : VM.HostReply GuestLedger.State)
    | .ok (result, table) => ⟨.ok (some (.i64 result)), memory, {next with objects := table}⟩) = _
  rw [encoded]

/-- At helper 263 the actual Controller forwards target, symbol and argument
    vector to d/_. A successful linked Pool frame returns its mutation vector
    and the committed child state to the continuation. -/
theorem loaded_controller_pool_dispatch
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (poolCode : Contract.Loaded poolBytes protocol)
    (checked : controllerSupplyDispatchChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (next : GuestLedger.State) (pool : Auth.ContractId)
    (entries : List SupplyEntry) (address vectorWire wire : Word) (mutations : List RuntimeVal)
    (objects : GuestObjects.Table)
    (decoded : GuestCall.decodeRequest state.host.objects [.i64 address, .i64 supplySymbol, .i64 vectorWire] =
      .ok (poolSupplyRequest pool entries))
    (returned : LinkedLedger.runChild [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel (depth + 1)
      (poolSupplyRequest pool entries) state.host = (.ok (.vector mutations), next))
    (encoded : GuestInt256.encode state.host.objects (.vector mutations) = .ok (wire, objects)) :
    let guestHost := invokePool [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel depth
    let locals := #[.i64 address, .i64 supplySymbol, .i64 vectorWire]
    ∃ rest, bodyAt controller.core 263 = some (forward ++ .call 10 :: rest) ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame state locals (forward ++ .call 10 :: rest))
        (frame {state with «host» := {next with objects}} locals rest [.i64 wire]) := by
  dsimp only
  obtain ⟨rest, body⟩ := site_prefix checked
  have importChecked : decide (10 < controller.core.imports.size ∧
      controller.core.imports[10]? = some callImport ∧
      (VM.functionType controller.core 10).toOption = some callType) = true :=
    (Bool.and_eq_true_iff.mp checked).2
  obtain ⟨isImport, imported, accepted⟩ := of_decide_eq_true importChecked
  have signature : VM.functionType controller.core 10 = .ok callType := by
    cases h : VM.functionType controller.core 10 <;> simp_all [Except.toOption]
  let guestHost := invokePool [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel depth
  let locals : Array SorobanLean.Wasm.Value := #[.i64 address, .i64 supplySymbol, .i64 vectorWire]
  let atImport := frame state locals (.call 10 :: rest) [.i64 vectorWire, .i64 supplySymbol, .i64 address]
  have step := VM.call_import_step controller.core guestHost limits atImport rest 10 callType callImport
    isImport imported signature
  have reply := call_reply _ ctx fuel depth state.host next pool entries address vectorWire wire
    state.inst.memory mutations objects decoded returned encoded
  refine ⟨rest, body, .next rfl (.next rfl (.next rfl (.next ?_ .refl)))⟩
  simpa [frame, atImport, locals, callType, SorobanLean.Wasm.Value.type, guestHost, reply] using step

end LendingSupply.PoolSupplyDispatch

#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.loaded_supply_operand_prefix
#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.supply_vector_decodes_request
#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.resolve_pool_artifact
#audit_soroban_theorem LendingSupply.PoolSupplyDispatch.loaded_controller_pool_dispatch

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controllerPath, poolPath] := args | throw (IO.userError "expected Controller and Pool Wasm paths")
  let controllerBytes ← IO.FS.readBinFile controllerPath
  let poolBytes ← IO.FS.readBinFile poolPath
  let .ok controller := Contract.load controllerBytes 28 | throw (IO.userError "invalid Controller Wasm")
  let .ok pool := Contract.load poolBytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless LendingSupply.PoolSupplyDispatch.controllerSupplyDispatchChecked controller.core do
    throw (IO.userError "Controller supply call site differs from the checked release shape")
  unless LendingSupply.PoolSupplyDispatch.poolSupplyExportChecked pool.core do
    throw (IO.userError "Pool supply export differs from the checked release shape")
  IO.println "Controller supply import operands and linked Pool supply export match."
