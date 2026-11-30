import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingVerification.PublicExportArity

open SorobanLean.Host SorobanLean.Wasm

/-- Encoding preserves argument count whenever all values encode successfully. -/
theorem encoded_size (args : List RuntimeVal) (argv : Array Value) (objects : GuestObjects.Table)
    (encoded : GuestLedger.encodeArgs args = .ok (argv, objects)) : argv.size = args.length := by
  let step (arg : RuntimeVal) (state : Array Value × GuestObjects.Table) :
      Except Trap (ForInStep (Array Value × GuestObjects.Table)) := do
    let (word, objects) ← GuestInt256.encode state.2 arg
    return .yield (state.1.push (.i64 word), objects)
  have count (remaining : List RuntimeVal) (state : Array Value × GuestObjects.Table)
      (done : forIn remaining state step = .ok (argv, objects)) :
      argv.size = state.1.size + remaining.length := by
    induction remaining generalizing state with
    | nil =>
      simp only [List.forIn_nil, Pure.pure, Except.pure, Except.ok.injEq] at done
      rw [done]
      simp
    | cons arg rest ih =>
      rw [List.forIn_cons] at done
      cases outcome : GuestInt256.encode state.2 arg with
      | error err => simp [step, outcome, Bind.bind, Except.bind] at done
      | ok output =>
        obtain ⟨wire, next⟩ := output
        simp only [step, outcome, Bind.bind, Except.bind, Pure.pure, Except.pure] at done
        have size := ih (state.1.push (.i64 wire), next) done
        simp only [Array.size_push] at size
        simp only [List.length_cons]
        omega
  change (forIn args (#[], #[]) step >>= fun state => pure (state.1, state.2)) = .ok (argv, objects) at encoded
  cases result : forIn args (#[], #[]) step with
  | error err => simp [result, Bind.bind, Except.bind] at encoded
  | ok output =>
    obtain ⟨encodedArgv, encodedObjects⟩ := output
    simp only [result, Bind.bind, Except.bind, Pure.pure, Except.pure, Except.ok.injEq] at encoded
    cases encoded
    simpa using count args (#[], #[]) result

/-- The pinned Host checks the global argument limit before the function
    signature or any guest code. -/
theorem too_many_arguments (wasm : Module) (name : String) (arity : Nat) (entry : Export)
    (found : wasm.exports.find? (·.name == name) = some entry)
    (function : entry.kind = .func) (tooMany : 32 < arity) :
    LinkedLedger.checkExport wasm name arity = .error (.hostError 1 2) := by
  simp [LinkedLedger.checkExport, found, function, tooMany, Bind.bind, Except.bind] <;> rfl

/-- With the global limit satisfied, an arity mismatch returns the exact
    preflight trap before checking argument types or running the export. -/
theorem wrong_arity (wasm : Module) (name : String) (arity : Nat) (entry : Export)
    (signature : FuncType) (found : wasm.exports.find? (·.name == name) = some entry)
    (function : entry.kind = .func) (withinLimit : arity ≤ 32)
    (typed : VM.functionType wasm entry.index = .ok signature) (mismatch : arity ≠ signature.params.size) :
    LinkedLedger.checkExport wasm name arity = .error (.hostError 1 9) := by
  simp [LinkedLedger.checkExport, found, function, Nat.not_lt.mpr withinLimit, typed, mismatch,
    Bind.bind, Except.bind] <;> rfl

/-- Successful zero-arity admission fixes the signature used by both subsequent rejections. -/
theorem checked_zero_rejects_positive (wasm : Module) (name : String) (arity : Nat)
    (zero : LinkedLedger.checkExport wasm name 0 = .ok ()) (positive : 0 < arity) :
    LinkedLedger.checkExport wasm name arity = .error (.hostError 1 (if 32 < arity then 2 else 9)) := by
  cases found : wasm.exports.find? (·.name == name) with
  | none => simp [LinkedLedger.checkExport, found] at zero
  | some entry =>
    by_cases function : entry.kind = .func
    · by_cases tooMany : 32 < arity
      · simpa [tooMany] using too_many_arguments wasm name arity entry found function tooMany
      · cases typed : VM.functionType wasm entry.index with
        | error err => simp [LinkedLedger.checkExport, found, function, typed, Bind.bind, Except.bind] at zero
        | ok signature =>
          have noParams : signature.params.size = 0 := by
            by_cases zeroSize : signature.params.size = 0
            · exact zeroSize
            · simp [LinkedLedger.checkExport, found, function, typed, Ne.symm zeroSize, Bind.bind, Except.bind] at zero
          have mismatch : arity ≠ signature.params.size := by omega
          simpa [tooMany] using wrong_arity wasm name arity entry signature found function
            (Nat.le_of_not_gt tooMany) typed mismatch
    · simp [LinkedLedger.checkExport, found, function, Bind.bind, Except.bind, Pure.pure, Except.pure] at zero

/-- The public runner returns the exact preflight error after successful
    request preparation and executable resolution. -/
theorem public_preflight_error_result
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request)
    (artifact : LinkedLedger.Artifact protocol) (argv : Array Value) (initial : GuestLedger.State)
    (vm : VM.Instance) (symbol : ByteArray) (trap : Trap)
    (validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok symbol)
    (publicName : request.functionName.startsWith "__" = false)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (argv, initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok vm)
    (failed : LinkedLedger.checkExport artifact.loaded.core request.functionName argv.size = .error trap) :
    LinkedLedger.runExport registry ctx fuel depth ledger request = .error trap := by
  have ordinary : request.functionName ≠ "__constructor" := by
    intro name
    rw [name] at publicName
    rw [String.startsWith_string_eq_false_iff] at publicName
    exact publicName (by decide)
  simp only [LinkedLedger.runExport, validName, publicName, prepared, Bool.false_eq_true, ↓reduceIte, Bind.bind, Except.bind]
  let ready : Except Trap (LinkedLedger.Executable (Module × VM.Instance × UInt32)) := do
    match ← LinkedLedger.resolve registry ctx initial with
    | .stellarAsset => return .stellarAsset
    | .wasm artifact =>
      let wasm := artifact.loaded.core
      LinkedLedger.link wasm
      let inst ← (VM.instantiate wasm).mapError LinkedLedger.vmTrap
      return .wasm (wasm, inst, artifact.loaded.interfaceVersion.protocol)
  have artifactReady : ready = .ok (.wasm (artifact.loaded.core, vm, artifact.loaded.interfaceVersion.protocol)) := by
    simp [ready, resolved, linked, instantiated, Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure]
  split
  · rename_i err readyError
    change ready = .error err at readyError
    rw [artifactReady] at readyError
    contradiction
  · rename_i executable readyOk
    change ready = .ok executable at readyOk
    rw [artifactReady] at readyOk
    cases readyOk
    have frameError : ∀ success : Except Trap RuntimeVal × GuestLedger.State,
        (if request.functionName = "__constructor" && argv.isEmpty &&
            !(artifact.loaded.core.exports.any (·.name == request.functionName)) then
            (.ok RuntimeVal.void, initial)
          else match LinkedLedger.checkExport artifact.loaded.core request.functionName argv.size with
          | .error err => (.error err, initial)
          | .ok () => success).1 = .error trap := by
      intro success
      simp [ordinary, failed]
    split <;> rename_i _ observed
    all_goals
      change (if request.functionName = "__constructor" && argv.isEmpty &&
          !(artifact.loaded.core.exports.any (·.name == request.functionName)) then
          (.ok RuntimeVal.void, initial)
        else match LinkedLedger.checkExport artifact.loaded.core request.functionName argv.size with
        | .error err => (.error err, initial)
        | .ok () => _ : Except Trap RuntimeVal × GuestLedger.State).1 = _ at observed
      rw [frameError] at observed
      cases observed <;> rfl

/-- Failed public preflights commit no invocation or ledger effects. -/
theorem public_preflight_error_rolls_back
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request)
    (artifact : LinkedLedger.Artifact protocol) (argv : Array Value) (initial : GuestLedger.State)
    (vm : VM.Instance) (symbol : ByteArray) (trap : Trap)
    (validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok symbol)
    (publicName : request.functionName.startsWith "__" = false)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (argv, initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok vm)
    (failed : LinkedLedger.checkExport artifact.loaded.core request.functionName argv.size = .error trap) :
    Transaction.step (LinkedLedger.runExport registry ctx fuel depth) ledger request =
      (.error trap, ledger) :=
  Transaction.step_error _ _ _ _ (public_preflight_error_result registry ctx fuel depth ledger request
    artifact argv initial vm symbol trap validName publicName prepared resolved linked instantiated failed)

end LendingVerification.PublicExportArity

#audit_soroban_theorem LendingVerification.PublicExportArity.encoded_size
#audit_soroban_theorem LendingVerification.PublicExportArity.too_many_arguments
#audit_soroban_theorem LendingVerification.PublicExportArity.wrong_arity
#audit_soroban_theorem LendingVerification.PublicExportArity.checked_zero_rejects_positive
#audit_soroban_theorem LendingVerification.PublicExportArity.public_preflight_error_result
#audit_soroban_theorem LendingVerification.PublicExportArity.public_preflight_error_rolls_back
