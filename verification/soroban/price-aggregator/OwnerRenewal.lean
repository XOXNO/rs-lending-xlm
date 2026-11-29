import SorobanLean.ProofAudit

namespace LendingPriceAggregator.OwnerRenewal

open SorobanLean.Host SorobanLean.Wasm

open Lean Elab Tactic in
local macro "unfold_ttl_import" : tactic => do
  let moduleName := `SorobanLean.Host.GuestContractTtl
  let privateName := Name.num (`_private ++ moduleName) 0 ++ moduleName
  let execute := mkIdent (Name.str privateName "execute")
  `(tactic| unfold $execute)

private def ttlImport : Import := ⟨"l", "8", 0⟩
private def ttlType : FuncType := ⟨#[.i64, .i64], some .i64⟩
private def threshold : UInt32 := 518400
private def target : UInt32 := 3110400

private def ttlArgs : Array Value :=
  #[.i64 (Value.fromU32 threshold.toBitVec), .i64 (Value.fromU32 target.toBitVec)]

private def extend (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    Except ContractTtl.Error ContractTtl.State :=
  ContractTtl.extendBoth ctx.ttlContext
    (GuestExecutableStorage.effectiveReferences state.store state.contractTtl)
    ctx.time ctx.contractId threshold target

private def refreshed (state : GuestLedger.State) (ttl : ContractTtl.State) : GuestLedger.State :=
  { state with
    store := GuestExecutableStorage.projectStorage ttl state.store
    contractTtl := ttl }

private def ttlReply (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) : VM.HostReply GuestLedger.State :=
  match extend ctx state with
  | .ok ttl => ⟨.ok (some (.i64 Value.fromVoid)), memory, refreshed state ttl⟩
  | .error cause => ⟨.error (GuestContractTtl.errorTrap cause), memory, state⟩

/-- Apply the current instance and executable lifetime operation at the linked
Host boundary. A failed extension preserves the entire frame. -/
theorem linked_owner_ttl_reply (wasm : Module) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (state : GuestLedger.State) (memory : Option MemoryState)
    (visible : wasm.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true) :
    LinkedLedger.contractFrameHost 28 wasm ctx nested ttlImport ttlArgs memory state =
      ttlReply ctx state memory := by
  have signedRequest : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects ttlImport ttlArgs) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ visible rfl rfl
    (.inr (by decide)) rfl signedRequest]
  have routed : GuestLedger.route ttlImport = some .contractTtl := rfl
  rw [GuestLedger.invoke, routed]
  dsimp only
  have reply :
      GuestContractTtl.invoke ctx.ttlContext ctx.time ctx.contractId state.objects ttlImport ttlArgs
        memory (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) =
      (show VM.HostReply ContractTtl.State from match extend ctx state with
      | .ok ttl => ⟨.ok (some (.i64 Value.fromVoid)), memory, ttl⟩
      | .error cause => ⟨.error (GuestContractTtl.errorTrap cause), memory,
          GuestExecutableStorage.effectiveReferences state.store state.contractTtl⟩) := by
    unfold GuestContractTtl.invoke
    rw [show GuestContractTtl.operation ttlImport = some .current from rfl]
    have args : ttlArgs.toList =
        [.i64 (Value.fromU32 threshold.toBitVec), .i64 (Value.fromU32 target.toBitVec)] := rfl
    rw [args]
    unfold_ttl_import
    simp only [GuestStorage.decode_u32, Bind.bind, Except.bind]
    have extended : ContractTtl.extendBoth ctx.ttlContext
        (GuestExecutableStorage.effectiveReferences state.store state.contractTtl)
        ctx.time ctx.contractId threshold target = extend ctx state := rfl
    rw [extended]
    cases extend ctx state <;> rfl
  rw [reply]
  unfold ttlReply
  cases extend ctx state <;> rfl

/-- In the deployed renewal helper, the actual Wasm import consumes both
pinned operands and returns Void or traps with the exact mapped Host error. -/
theorem owner_ttl_import_step (wasm : Module) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (rest : List Instr) (tail : List Value)
    (visible : wasm.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (inRange : 28 < wasm.imports.size) (found : wasm.imports[28]? = some ttlImport)
    (typed : VM.functionType wasm 28 = .ok ttlType)
    (code : state.frame.code = .call 28 :: rest)
    (stack : state.frame.stack = ttlArgs.toList.reverse ++ tail) :
    VM.step wasm (LinkedLedger.contractFrameHost 28 wasm ctx nested) limits state =
      match extend ctx state.host with
      | .error cause => .done (.error (GuestContractTtl.errorTrap cause))
          { state with frame := { state.frame with code := rest } }
      | .ok ttl => .next { state with
          «host» := refreshed state.host ttl
          frame := { state.frame with code := rest, stack := .i64 Value.fromVoid :: tail } } := by
  let frameHost := LinkedLedger.contractFrameHost 28 wasm ctx nested
  have before : { state with frame := { state.frame with code := .call 28 :: rest } } = state := by
    simp [← code]
  have step := VM.call_import_step wasm frameHost limits state rest 28 ttlType ttlImport inRange found typed
  rw [before, stack] at step
  have args : ((ttlArgs.toList.reverse ++ tail).take ttlType.params.size).reverse.toArray = ttlArgs := rfl
  have remaining : (ttlArgs.toList.reverse ++ tail).drop ttlType.params.size = tail := rfl
  have size : ttlArgs.size = ttlType.params.size := rfl
  have types : ttlArgs.map Value.type = ttlType.params := by
    simp [ttlArgs, ttlType, Value.type]
  rw [args, remaining] at step
  simp only [size, types, ne_eq, not_true_eq_false, ite_false, frameHost] at step
  rw [step, linked_owner_ttl_reply wasm ctx nested state.host state.inst.memory visible]
  unfold ttlReply
  cases extend ctx state.host <;> rfl

private def body (wasm : Module) (index : Nat) : Option (List Instr) := do
  guard (wasm.imports.size ≤ index)
  return (← wasm.functions[index - wasm.imports.size]?).body

private def checkCall (code : List Instr) : Bool :=
  code.any fun instruction => match instruction with
    | .call 73 => true
    | _ => false

private def callsRenewal (wasm : Module) : Bool :=
  let exported := wasm.exports.find? (fun entry => entry.name == "get_owner" && entry.kind == .func)
  (exported.bind (fun entry => body wasm entry.index)).any checkCall

private def renewalOperands (wasm : Module) : Option (BitVec 64 × BitVec 64) :=
  match body wasm 73 with
  | some [.const (.i64 first), .const (.i64 second), .call 28, .drop] => some (first, second)
  | _ => none

private def expectedOperands : BitVec 64 × BitVec 64 :=
  (Value.fromU32 threshold.toBitVec, Value.fromU32 target.toBitVec)

private def visibleMemory (wasm : Module) : Bool :=
  wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

def checked (wasm : Module) : Bool :=
  decide (callsRenewal wasm = true ∧ renewalOperands wasm = some expectedOperands ∧
    28 < wasm.imports.size ∧ wasm.imports[28]? = some ttlImport ∧
      (VM.functionType wasm 28).toOption = some ttlType ∧ visibleMemory wasm = true)

/-- A checked artifact ties the public getter to the exact lifetime helper and
supplies the import assumptions used by the symbolic step theorem. -/
theorem loaded_owner_renewal_shape {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (shape : checked artifact.core = true) :
    callsRenewal artifact.core = true ∧ renewalOperands artifact.core = some expectedOperands ∧
    28 < artifact.core.imports.size ∧ artifact.core.imports[28]? = some ttlImport ∧
      VM.functionType artifact.core 28 = .ok ttlType ∧ visibleMemory artifact.core = true := by
  obtain ⟨caller, operands, inRange, imported, typed, visible⟩ :=
    (of_decide_eq_true shape : callsRenewal artifact.core = true ∧
      renewalOperands artifact.core = some expectedOperands ∧ 28 < artifact.core.imports.size ∧
      artifact.core.imports[28]? = some ttlImport ∧
        (VM.functionType artifact.core 28).toOption = some ttlType ∧ visibleMemory artifact.core = true)
  refine ⟨caller, operands, inRange, imported, ?_, visible⟩
  cases found : VM.functionType artifact.core 28 <;> simp_all [Except.toOption]

end LendingPriceAggregator.OwnerRenewal

#audit_soroban_theorem LendingPriceAggregator.OwnerRenewal.linked_owner_ttl_reply
#audit_soroban_theorem LendingPriceAggregator.OwnerRenewal.owner_ttl_import_step
#audit_soroban_theorem LendingPriceAggregator.OwnerRenewal.loaded_owner_renewal_shape

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Price Aggregator Wasm path")
  let .ok loaded := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "invalid Price Aggregator Wasm")
  unless LendingPriceAggregator.OwnerRenewal.checked loaded.core do
    throw (IO.userError "Price Aggregator get_owner renewal instructions or import differ")
  IO.println "Price Aggregator get_owner renewal site and checked lifetime operands match."
