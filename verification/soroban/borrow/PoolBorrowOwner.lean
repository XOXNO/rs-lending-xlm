import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit
import ReceiptSubtraction

namespace LendingBorrow.PoolOwner

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

abbrev Word := GuestObjects.Word

private def load64 (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)

private def authorization : Import := ⟨"a", "0", 0⟩

private def authorizationType : FuncType := ⟨#[.i64], some .i64⟩

private def afterAuthorization : List Instr :=
  [.drop, .localGet 0, .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0, .ret]

private def presentOwnerBranch : List Instr :=
  [.localGet 0, load64 8, .call 41] ++ afterAuthorization

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else (wasm.functions[index - wasm.imports.size]?).map (·.body)

private def ownerLookupContinuation : List Instr → Option (List Instr × List Instr)
  | .globalGet 0 :: .const (.i32 allocation) :: .numeric (.bin .i32 .sub) ::
    .localTee 0 :: .globalSet 0 :: .localGet 0 :: .call 128 :: .localGet 0 ::
    .memory (.load .i64 8 false 3 flagOffset) :: .const (.i64 present) ::
    .numeric (.rel .i64 .eq) :: .ite none branch [] :: rest =>
      if allocation = 16 ∧ flagOffset = 0 ∧ present = 1 then some (branch, rest) else none
  | _ => none

private def matchesPresentOwner : List Instr → Bool
  | [.localGet 0, .memory (.load .i64 8 false 3 ownerOffset), .call 41,
      .drop, .localGet 0, .const (.i32 release), .numeric (.bin .i32 .add), .globalSet 0, .ret] =>
      decide (ownerOffset = 8 ∧ release = 16)
  | _ => false

private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0

private def afterLookup (wasm : Module) : Option (List Instr × List Instr) :=
  (bodyAt wasm 125).bind ownerLookupContinuation

private def poolOwnerBranch (wasm : Module) : Option (List Instr) :=
  (afterLookup wasm).map Prod.fst

/-- The common Pool owner helper and authorization import used by the borrowing
export and other owner-restricted Pool exports. -/
def poolOwnerGateChecked (wasm : Module) : Bool :=
  (poolOwnerBranch wasm).any matchesPresentOwner &&
  memoryExported wasm &&
  decide (41 < wasm.imports.size ∧ wasm.imports[41]? = some authorization ∧
    (VM.functionType wasm 41).toOption = some authorizationType)

private def borrowUsesOwner : List Instr → Bool
  | [.localGet 0, .const (.i64 receiverMask), .numeric (.bin .i64 .and),
      .const (.i64 receiverTag), .numeric (.rel .i64 .ne), .brIf 0,
      .localGet 3, .const (.i32 stamp), .memory (.store .i32 4 2 stampOffset),
      .localGet 3, .memory (.load .i32 4 false 2 storedOffset), .drop,
      .localGet 1, .const (.i64 entryMask), .numeric (.bin .i64 .and),
      .const (.i64 entryTag), .numeric (.rel .i64 .ne), .brIf 0, .call 125, .call 68] =>
      decide (receiverMask = 255 ∧ receiverTag = 77 ∧ stamp = 3 ∧ stampOffset = 48 ∧
        storedOffset = 48 ∧ entryMask = 255 ∧ entryTag = 75)
  | _ => false

private def borrowEntryHasOwnerCheck (body : List Instr) : Bool :=
  match body.drop 5 with
  | .block none (.block none instructions :: _) :: _ => borrowUsesOwner (instructions.take 20)
  | _ => false

def poolBorrowOwnerChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "borrow")).any (fun entry =>
    entry.kind == .func && entry.index == 124) &&
  (VM.functionType wasm 124).toOption == some ⟨#[.i64, .i64], some .i64⟩ &&
  (bodyAt wasm 124).any borrowEntryHasOwnerCheck &&
  poolOwnerGateChecked wasm

private theorem branch_of_checked (wasm : Module)
    (checked : (poolOwnerBranch wasm).any matchesPresentOwner = true) :
    poolOwnerBranch wasm = some presentOwnerBranch := by
  cases found : poolOwnerBranch wasm with
  | none => simp [found] at checked
  | some code =>
    have matched : matchesPresentOwner code = true := by simpa [found] using checked
    unfold matchesPresentOwner at matched
    split at matched
    · obtain ⟨rfl, rfl⟩ := of_decide_eq_true matched
      rfl
    · contradiction

private def atCode (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) :
    VM.State GuestLedger.State :=
  { state with frame := { state.frame with locals := #[.i32 pointer], code, stack } }

private def stepAt (pool : Module) (protocol : UInt32) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig) :=
  VM.step pool (LinkedLedger.contractFrameHost protocol pool ctx nested) limits

private def ownerFlagBranch (rest : List Instr) : List Instr :=
  [.localGet 0, load64 0, .const (.i64 1), .numeric (.rel .i64 .eq), .ite none presentOwnerBranch []] ++ rest

/-- Once the Pool owner getter stores a presence flag of 1, the checked owner
helper follows its exact Wasm branch to the owner authorization instructions. -/
theorem poolOwnerSelectsPresentBranch
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (present : Memory.loadU 64 8 mem.bytes pointer 0 = .ok 1) :
    ∃ rest, afterLookup pool.core = some (presentOwnerBranch, rest) ∧
      let entered := { state with frame := { state.frame with
        labels := ⟨.block, none, [], rest⟩ :: state.frame.labels } }
      VM.Advances (stepAt pool.core 28 ctx nested limits)
        (atCode state pointer (ownerFlagBranch rest)) (atCode entered pointer presentOwnerBranch) := by
  have checkedBranch := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  have branch := branch_of_checked pool.core checkedBranch
  cases found : afterLookup pool.core with
  | none => simp [poolOwnerBranch, found] at branch
  | some instructions =>
    obtain ⟨body, rest⟩ := instructions
    have shape : body = presentOwnerBranch := by simpa [poolOwnerBranch, found] using branch
    subst body
    let restCode := [.const (.i64 1), .numeric (.rel .i64 .eq), .ite none presentOwnerBranch []] ++ rest
    have loaded := LendingSupply.ReceiptSubtraction.step_load_i64 pool.core
      (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits
      (atCode state pointer []) mem pointer 0 1 [] restCode visible present
    refine ⟨rest, rfl, .next rfl (.next loaded (.next rfl (.next rfl (.next ?_ .refl))))⟩
    rfl

private theorem ledger_authorization_reply (ctx : GuestLedger.Context)
    (state : GuestLedger.State) (memory : Option MemoryState) (owner : Word)
    (reply : VM.Result)
    (auth : GuestAuth.invoke authorization #[.i64 owner] memory ⟨state.auth, state.objects⟩ =
      ⟨reply, memory, ⟨state.auth, state.objects⟩⟩) :
    GuestLedger.invoke ctx authorization #[.i64 owner] memory state = ⟨reply, memory, state⟩ := by
  have routed : GuestLedger.route authorization = some .authorization := rfl
  simp only [GuestLedger.invoke, routed, auth]

private def authorizationContinuation (state : VM.State GuestLedger.State)
    (pointer : BitVec 32) (owner : Word) : VM.Result → VM.Step GuestLedger.State
  | .error trap =>
    .done (.error trap) (atCode state pointer afterAuthorization [.i64 owner])
  | .ok result =>
    if result.map SorobanLean.Wasm.Value.type = authorizationType.result then
      .next (atCode state pointer afterAuthorization result.toList)
    else .done (.error .typeMismatch)
      (atCode state pointer (.call 41 :: afterAuthorization) [.i64 owner])

private theorem authorized_branch
    (pool : Module) (protocol : UInt32) (checked : poolOwnerGateChecked pool = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (owner : Word)
    (unsigned : state.host.signedAuthorization = none)
    (reply : VM.Result)
    (auth : GuestAuth.invoke authorization #[.i64 owner] state.inst.memory
      ⟨state.host.auth, state.host.objects⟩ =
      ⟨reply, state.inst.memory, ⟨state.host.auth, state.host.objects⟩⟩) :
    poolOwnerBranch pool = some presentOwnerBranch ∧
    stepAt pool protocol ctx nested limits
      (atCode state pointer (.call 41 :: afterAuthorization) [.i64 owner]) =
      authorizationContinuation state pointer owner reply := by
  simp only [poolOwnerGateChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨checkedBody, exported⟩, checkedImport⟩ := checked
  refine ⟨branch_of_checked pool checkedBody, ?_⟩
  obtain ⟨isImport, foundImport, checkedType⟩ := of_decide_eq_true checkedImport
  have foundType : VM.functionType pool 41 = .ok authorizationType := by
    cases found : VM.functionType pool 41 with
    | error _ => simp [found, Except.toOption] at checkedType
    | ok value => simpa [found, Except.toOption] using checkedType
  let atImport := atCode state pointer (.call 41 :: afterAuthorization) [.i64 owner]
  have imported := VM.call_import_step pool (LinkedLedger.contractFrameHost protocol pool ctx nested)
    limits atImport afterAuthorization 41 authorizationType authorization isImport foundImport foundType
  have base := LinkedLedger.contractFrameHost_ledger protocol pool ctx nested authorization
    #[.i64 owner] state.inst.memory state.host exported rfl rfl (Or.inl (by decide)) rfl
    (by simp [unsigned])
  have response := base.trans (ledger_authorization_reply ctx state.host state.inst.memory owner reply auth)
  dsimp [stepAt, atImport, atCode, authorizationType] at imported ⊢
  rw [imported]
  have args : (List.take #[ValType.i64].size [SorobanLean.Wasm.Value.i64 owner]).reverse.toArray =
      #[SorobanLean.Wasm.Value.i64 owner] := rfl
  have types : #[SorobanLean.Wasm.Value.i64 owner].map SorobanLean.Wasm.Value.type = #[ValType.i64] := by
    simp [SorobanLean.Wasm.Value.type]
  simp only [args, types, not_true_eq_false, ite_false]
  rw [response]
  have tail : List.drop #[ValType.i64].size [SorobanLean.Wasm.Value.i64 owner] = [] := rfl
  simp only [tail, List.append_nil]
  unfold authorizationContinuation
  cases state with
  | mk frame callers inst live =>
    cases inst
    cases reply <;> rfl

/-- The Pool owner helper reads the owner word and accepts its direct Controller
invoker. The trace stops after the authorization import returns Void.
The scratch record is the successful output of the preceding owner getter. -/
theorem poolOwnerAllowsDirectInvoker
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (owner : Word)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (read : Memory.loadU 64 8 mem.bytes pointer 8 = .ok owner)
    (unsigned : state.host.signedAuthorization = none)
    (current invoker : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (contractFrame : invoker.isContractCall = true)
    (decoded : GuestObjects.readAddress state.host.objects owner = .ok (.contractAddress invoker.contract)) :
    poolOwnerBranch pool.core = some presentOwnerBranch ∧
    VM.Advances (stepAt pool.core 28 ctx nested limits)
      (atCode state pointer presentOwnerBranch)
      (atCode state pointer afterAuthorization [.i64 SorobanLean.Host.Value.fromVoid]) := by
  have auth := GuestAuth.require_auth_direct_invoker_wire
    ⟨state.host.auth, state.host.objects⟩ state.inst.memory owner current invoker ancestors frames
    contractFrame decoded
  obtain ⟨branch, transition⟩ := authorized_branch pool.core 28 checked ctx nested limits
    state pointer owner unsigned _ auth
  exact ⟨branch, .next rfl (.next (LendingSupply.ReceiptSubtraction.step_load_i64 pool.core
    (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits
    (atCode state pointer []) mem pointer 8 owner [] (.call 41 :: afterAuthorization) visible read) (.next transition .refl))⟩

/-- A different invoker without an owner grant terminates at the authorization
import. The failed host authorization leaves its input host state intact. -/
theorem poolOwnerRejectsUngrantedInvoker
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolOwnerGateChecked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (owner : Word)
    (mem : MemoryState) (visible : state.inst.memory = some mem)
    (read : Memory.loadU 64 8 mem.bytes pointer 8 = .ok owner)
    (unsigned : state.host.signedAuthorization = none)
    (ownerId : Auth.ContractId) (current invoker : Auth.Invocation RuntimeVal)
    (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : state.host.auth.frames = current :: invoker :: ancestors)
    (decoded : GuestObjects.readAddress state.host.objects owner = .ok (.contractAddress ownerId))
    (different : invoker.contract ≠ ownerId)
    (ungranted : InvokerAuth.consumeFirst current.contract ownerId .current
      state.host.auth.invokerTrackers = none) :
    poolOwnerBranch pool.core = some presentOwnerBranch ∧
    VM.Terminates (stepAt pool.core 28 ctx nested limits)
      (atCode state pointer presentOwnerBranch) 3 (.error (GuestAuth.authTrap .invalidAction))
      (atCode state pointer afterAuthorization [.i64 owner]) := by
  have auth := GuestAuth.require_auth_contract_noninvoker_wire
    ⟨state.host.auth, state.host.objects⟩ state.inst.memory owner ownerId current invoker ancestors
    frames decoded different ungranted
  obtain ⟨branch, transition⟩ := authorized_branch pool.core 28 checked ctx nested limits
    state pointer owner unsigned _ auth
  exact ⟨branch, .next rfl (.next (LendingSupply.ReceiptSubtraction.step_load_i64 pool.core
    (LinkedLedger.contractFrameHost 28 pool.core ctx nested) limits
    (atCode state pointer []) mem pointer 8 owner [] (.call 41 :: afterAuthorization) visible read) (.done transition))⟩

end LendingBorrow.PoolOwner

#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerSelectsPresentBranch
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerAllowsDirectInvoker
#audit_soroban_theorem LendingBorrow.PoolOwner.poolOwnerRejectsUngrantedInvoker

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected Pool Wasm path")
  let bytes ← IO.FS.readBinFile poolPath
  let .ok pool := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless LendingBorrow.PoolOwner.poolBorrowOwnerChecked pool.core do
    throw (IO.userError "Pool borrow owner gate differs from the checked release shape")
  IO.println "Pool borrow uses the checked owner authorization gate."
