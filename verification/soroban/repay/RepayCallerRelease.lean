import ControllerRepayEntry
import ResolvePinnedWasm

namespace LendingRepay.CallerRelease

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingRepay.ControllerEntry
open LendingVerification.AccountIdDecoder

abbrev Word := GuestObjects.Word

def releaseHash : ContractTtl.Hash :=
  0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b

def request (caller : GuestObjects.Account) (id : Word) (payments : List RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal)) : GuestLedger.Request :=
  ⟨"repay", [.address caller, .u64 id, .vector payments], grants⟩

def initializedChecked (wasm : Module) : Bool :=
  match VM.instantiate wasm with
  | .error _ => false
  | .ok inst =>
    decide (inst.globals[0]? = some (.i32 16384)) &&
      inst.memory.any (fun memory => decide (memory.bytes.size = 65536))

def checked (artifact : LinkedLedger.Artifact 28) : Bool :=
  (artifact.hash == releaseHash) && (artifact.loaded.interfaceVersion.protocol == 28) &&
  controllerRepayEntryChecked artifact.loaded.core && objectChecked artifact.loaded.core &&
  controllerRepayAuthorizationChecked artifact.loaded.core &&
  (LinkedLedger.link artifact.loaded.core).toOption.isSome &&
  (LinkedLedger.checkExport artifact.loaded.core "repay" 3).toOption.isSome &&
  initializedChecked artifact.loaded.core

private theorem okUnit {result : Except ε Unit} (ok : result.toOption.isSome = true) :
    result = .ok () := by
  cases result with
  | error error => simp [Except.toOption] at ok
  | ok value => cases value; rfl

private theorem initialized {wasm : Module} (check : initializedChecked wasm = true) :
    ∃ inst, VM.instantiate wasm = .ok inst ∧ inst.globals[0]? = some (.i32 16384) ∧
      ∃ memory, inst.memory = some memory ∧ memory.bytes.size = 65536 := by
  unfold initializedChecked at check
  cases init : VM.instantiate wasm with
  | error error => simp [init] at check
  | ok inst =>
    rw [init] at check
    obtain ⟨stack, bounded⟩ := Bool.and_eq_true_iff.mp check
    refine ⟨inst, rfl, of_decide_eq_true stack, ?_⟩
    cases visible : inst.memory with
    | none => simp [visible] at bounded
    | some memory =>
      exact ⟨memory, rfl, of_decide_eq_true (by simpa only [visible, Option.any_some] using bounded)⟩

private theorem inlineDecoder (id : Word) (small : id.toNat < GuestU64.smallMaxExclusive) :
    Integer.wrapI64 (GuestU64.encodeInline id) &&& 255 = 6 ∧
      id = GuestU64.encodeInline id >>> 8 := by
  have encoded : (GuestU64.encodeInline id).toNat = 256 * id.toNat + 6 := by
    rw [GuestU64.encodeInline, Value.pack_nat, BitVec.toNat_setWidth,
      Nat.mod_eq_of_lt (show id.toNat < 2^56 from small)]
    change id.toNat * 256 + 6 = _
    omega
  constructor
  · apply BitVec.eq_of_toNat_eq
    simp only [Integer.wrapI64, BitVec.toNat_and, BitVec.toNat_setWidth]
    change ((GuestU64.encodeInline id).toNat % 2^32) &&& (2^8 - 1) = 6
    rw [Nat.and_two_pow_sub_one_eq_mod, Nat.mod_mod_of_dvd _ (by decide : 2^8 ∣ 2^32), encoded]
    omega
  · apply BitVec.eq_of_toNat_eq
    rw [BitVec.toNat_ushiftRight, encoded, Nat.shiftRight_eq_div_pow]
    omega

private def initialState (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (call : GuestLedger.Request) (objects : GuestObjects.Table) : GuestLedger.State :=
  ⟨GuestLedger.startStorageFrame ledger.store,
    SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, call.functionName, call.args⟩ call.grants,
    objects, ledger.contractTtl, #[], ctx.initialPrng, none, [], ledger.classic, [], none⟩

private theorem prepared (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (caller : GuestObjects.Account) (id : Word) (payments : List RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal))
    (paymentsValid : GuestInt256.validateDecodedValue (.vector payments) = .ok ()) :
    ∃ callerWire idWire paymentsWire objects,
      let call := request caller id payments grants
      GuestLedger.prepare ctx ledger.store call ledger.contractTtl ledger.classic =
        .ok (#[.i64 callerWire, .i64 idWire, .i64 paymentsWire], initialState ctx ledger call objects) ∧
      callerWire &&& 255 = 77 ∧ paymentsWire &&& 255 = 75 ∧
      GuestObjects.readAccount objects callerWire = .ok caller ∧
      ((Integer.wrapI64 idWire &&& 255 = 6 ∧ id = idWire >>> 8) ∨
        (Value.rawTag idWire = 64 ∧ GuestObjects.readU64 objects idWire = .ok id)) := by
  let account : GuestObjects.Object := .scalar (.address caller)
  let idObject : GuestObjects.Object := .scalar (.u64 id)
  let paymentObject : GuestObjects.Object := .vector (payments.map fun value => ⟨value, none⟩)
  by_cases inline : id.toNat < GuestU64.smallMaxExclusive
  · let objects := #[account, paymentObject]
    refine ⟨GuestObjects.reference 0 77, GuestU64.encodeInline id, GuestObjects.reference 1 75, objects,
      ?_, rfl, rfl, rfl, Or.inl (inlineDecoder id inline)⟩
    simp [request, initialState, GuestLedger.prepare, GuestLedger.encodeArgs, GuestInt256.encode,
      GuestObjects.encode, GuestObjects.alloc, GuestObjects.Object.tag,
      inline, paymentsValid, account, paymentObject, objects, List.forIn_cons, List.forIn_nil,
      Bind.bind, Except.bind, Pure.pure, Except.pure]
  · let objects := #[account, idObject, paymentObject]
    refine ⟨GuestObjects.reference 0 77, GuestObjects.reference 1 64, GuestObjects.reference 2 75, objects,
      ?_, rfl, rfl, rfl, Or.inr ⟨rfl, rfl⟩⟩
    simp [request, initialState, GuestLedger.prepare, GuestLedger.encodeArgs, GuestInt256.encode,
      GuestObjects.encode, GuestObjects.alloc, GuestObjects.Object.tag,
      inline, paymentsValid, account, idObject, paymentObject, objects, List.forIn_cons, List.forIn_nil,
      Bind.bind, Except.bind, Pure.pure, Except.pure]

private theorem runBeforeTraceEnd {m : Module} {guestHost : VM.Host σ}
    {limits : VM.LimitsConfig} (execution : VM.Terminates (VM.step m guestHost limits) initial count result final)
    (short : fuel < count) : (VM.run m guestHost limits fuel initial).1 = .error .outOfFuel := by
  induction execution generalizing fuel with
  | done stopped =>
    have zero : fuel = 0 := by omega
    rw [zero, VM.run]
  | next advanced rest ih =>
    cases fuel with
    | zero => rfl
    | succ fuel =>
      rw [VM.run, advanced]
      exact ih (by omega)

/-- A rejected unsigned repay authorization reaches the Controller's linked
    `require_auth` and fails before the body resumes.
    The failure and proof-runner exhaustion both roll back the entire invocation. -/
theorem pinned_controller_repay_authorization_rejected (registry : LinkedLedger.Registry 28)
    (artifact : LinkedLedger.Artifact 28) (releaseChecked : checked artifact = true)
    (hit : registry.find? (·.hash == artifact.hash) = some artifact)
    (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (fuel maxChildDepth : Nat) (caller : GuestObjects.Account) (id : Word) (payments : List RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal))
    (admitted : LendingVerification.ResolvePinnedWasm.Admitted ctx ledger artifact.hash artifact.bytes)
    (paymentsValid : GuestInt256.validateDecodedValue (.vector payments) = .ok ())
    (rejected : SourceAccountAuth.authorize
      (SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, "repay", (request caller id payments grants).args⟩ grants)
      caller .current = .error .invalidAction) :
    let call := request caller id payments grants
    let run := LinkedLedger.runExport registry ctx fuel maxChildDepth
    ∃ count,
      (count ≤ fuel → run ledger call = .error (.hostError 9 6) ∧
        Transaction.step run ledger call = (.error (.hostError 9 6), ledger)) ∧
      (fuel < count → run ledger call = .error .outOfFuel ∧
        Transaction.step run ledger call = (.error .outOfFuel, ledger)) := by
  intro call run
  simp only [checked, Bool.and_eq_true, beq_iff_eq] at releaseChecked
  obtain ⟨⟨⟨⟨⟨⟨⟨_, protocol⟩, entry⟩, object⟩, auth⟩, link⟩, abi⟩, init⟩ := releaseChecked
  obtain ⟨inst, instantiated, stack, memory, visible, memorySize⟩ := initialized init
  obtain ⟨callerWire, idWire, paymentsWire, objects, prepared, callerTag, paymentsTag, callerRead, idRead⟩ :=
    prepared ctx ledger caller id payments grants paymentsValid
  let initial := initialState ctx ledger call objects
  have resolved := LendingVerification.ResolvePinnedWasm.resolves_admitted registry ctx ledger initial artifact
    rfl rfl admitted hit
  let argv : Array SorobanLean.Wasm.Value := #[.i64 callerWire, .i64 idWire, .i64 paymentsWire]
  have publicName : call.functionName.startsWith "__" = false := by
    change "repay".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  have runner := LinkedLedger.runExport_resolvedWasm registry ctx fuel maxChildDepth ledger call
    artifact argv initial inst "repay".toUTF8 rfl publicName prepared resolved (okUnit link) instantiated (okUnit abi)
  have rejection : SourceAccountAuth.authorize initial.auth caller .current = .error .invalidAction :=
    rejected
  have bounds : ((16384 - 304) + 48 : BitVec 32).toNat + 16 ≤ memory.bytes.size := by
    rw [memorySize]
    decide
  have symbolExecution := loaded_controller_repay_authorizes_caller artifact.loaded entry object auth ctx
    (LinkedLedger.runChild registry ctx fuel maxChildDepth) {} inst initial 16384
    callerWire idWire paymentsWire id memory caller stack callerTag paymentsTag (by decide)
    visible (by decide) bounds idRead callerRead rfl
  dsimp only at symbolExecution
  rw [protocol, rejection] at symbolExecution
  obtain ⟨start, fromExport, count, final, terminated, hostUnchanged⟩ := symbolExecution
  let callback := LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx
    (LinkedLedger.runChild registry ctx fuel maxChildDepth)
  have exportExecution : VM.runExportOnInstance artifact.loaded.core inst callback initial "repay" argv fuel =
      let (result, updated) := VM.run artifact.loaded.core callback {} fuel start
      (result, updated.host) := fromExport fuel
  change run ledger call =
    ((VM.runExportOnInstance artifact.loaded.core inst callback initial "repay" argv fuel).1.mapError
      LinkedLedger.vmTrap).bind (fun returned => GuestLedger.finishInvocation returned
        (VM.runExportOnInstance artifact.loaded.core inst callback initial "repay" argv fuel).2) at runner
  rw [exportExecution] at runner
  refine ⟨count, ?_, ?_⟩
  · intro enough
    rw [terminated.run_eq enough] at runner
    exact ⟨runner, Transaction.step_error _ _ _ _ runner⟩
  · intro short
    have exhausted := runBeforeTraceEnd terminated short
    dsimp only at runner
    rw [exhausted] at runner
    exact ⟨runner, Transaction.step_error _ _ _ _ runner⟩

end LendingRepay.CallerRelease

#audit_soroban_theorem LendingRepay.CallerRelease.pinned_controller_repay_authorization_rejected
