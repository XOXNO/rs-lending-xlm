import NativeFrameMemory.Code.Funs
import NativeSupplyUnwind
import NativeVmSetup
import ControllerAeneas.Proofs.AccountLoad

namespace LendingVerification.NativeSupplyFrameMemorySource

open Aeneas.Std SorobanLean.Host NativeSupplyFrameMemory
open NativeBudget.Bridge (meter schedule costType ofMeterResult bulk_charge_meter_projection)
open NativeBudget.Code.budget (Budget BudgetImpl)
open NativeBudget.Code.stellar_xdr.generated.contract_cost_type (ContractCostType)

private def scalar (x : UInt64) : U64 := ⟨x.toBitVec⟩
private def word (x : U64) : UInt64 := ⟨x.bv⟩

private theorem word_scalar (x : UInt64) : word (scalar x) = x := rfl

open NativeVmSetup in
private def encodeSetupCharge (charge : Charge) : U64 × Option U64 :=
  (scalar (UInt64.ofNat charge.1.val), charge.2.map scalar)

open NativeVmSetup in
private def encodeCounts (c : CodeCounts) : Aeneas.Std.Array U64 10#usize :=
  .from [scalar c.instructions, scalar c.functions, scalar c.globals, scalar c.tableEntries,
    scalar c.types, scalar c.dataSegments, scalar c.elemSegments, scalar c.imports, scalar c.exports,
    scalar c.dataSegmentBytes] (by rfl)

open NativeVmSetup in
theorem extracted_v0_setup_charges (bytes : UInt64) :
    (do let charges ← NativeFrameMemory.Code.parsing_v0 (scalar bytes); .ok charges.val) =
        .ok ((parsingCharges (.v0 bytes)).map encodeSetupCharge) ∧
      (do let charges ← NativeFrameMemory.Code.instantiation_v0 (scalar bytes); .ok charges.val) =
        .ok ((instantiationCharges (.v0 bytes)).map encodeSetupCharge) := by
  constructor <;> simp [NativeFrameMemory.Code.parsing_v0, NativeFrameMemory.Code.instantiation_v0,
    parsingCharges, instantiationCharges, encodeSetupCharge] <;> rfl

open NativeVmSetup in
theorem extracted_v1_setup_charges (counts : CodeCounts) :
    (do let charges ← NativeFrameMemory.Code.parsing_v1 (encodeCounts counts); .ok charges.val) =
        .ok ((parsingCharges (.v1 counts)).map encodeSetupCharge) ∧
      (do let charges ← NativeFrameMemory.Code.instantiation_v1 (encodeCounts counts); .ok charges.val) =
        .ok ((instantiationCharges (.v1 counts)).map encodeSetupCharge) := by
  constructor <;> simp [NativeFrameMemory.Code.parsing_v1, NativeFrameMemory.Code.instantiation_v1,
    encodeCounts, Array.index_usize, parsingCharges, instantiationCharges, encodeSetupCharge] <;>
    and_intros <;> rfl

open NativeVmSetup in
theorem extracted_import_filter (isFunction : Bool) (moduleBytes functionBytes : UInt64) :
    NativeFrameMemory.Code.import_symbol_eligible isFunction (scalar moduleBytes) (scalar functionBytes) =
      .ok (importSymbolEligible isFunction moduleBytes.toNat functionBytes.toNat) := by
  cases isFunction <;>
    simp only [NativeFrameMemory.Code.import_symbol_eligible,
      NativeFrameMemory.Code.import_symbol_eligible.SYM_LEN_LIMIT, importSymbolEligible,
      Bool.false_and, Bool.true_and, Bool.false_eq_true, ite_false, ite_true]
  change (if moduleBytes.toNat < 10 then Result.ok (decide (functionBytes.toNat < 10)) else Result.ok false) =
    .ok (decide (moduleBytes.toNat < 10) && decide (functionBytes.toNat < 10))
  split <;> simp_all

open NativeVmSetup in
theorem extracted_import_charges (count : UInt64) :
    (do let charges ← NativeFrameMemory.Code.import_symbol_charges (scalar count); .ok charges.val) =
      .ok ((importSymbolChargesForCount count).map encodeSetupCharge) := by
  have checked :
      U64.checked_mul (scalar count) 40#u64 =
        (if count.toNat * 40 < 2 ^ 64 then
          some (scalar (UInt64.ofNat (count.toNat * 40))) else none) := by
    unfold U64.checked_mul core.num.checked_mul_UScalar UScalar.mul UScalar.tryMk UScalar.tryMkOpt
    split <;> rename_i bound
    · have within : count.toNat * 40 < 2 ^ 64 := of_decide_eq_true bound
      rw [ite_eq_left within]
      change some _ = some (scalar (UInt64.ofNat (count.toNat * 40)))
      apply congrArg some
      apply UScalar.eq_of_val_eq
      change count.toNat * 40 = (count.toNat * 40) % 2 ^ 64
      exact (Nat.mod_eq_of_lt within).symm
    · have outside : ¬ count.toNat * 40 < 2 ^ 64 := fun h => bound (decide_eq_true h)
      rw [ite_eq_right outside]
      rfl
  unfold NativeFrameMemory.Code.import_symbol_charges
  simp only [lift, bind_ok, checked]
  by_cases bound : count.toNat * 40 < 2 ^ 64
  · rw [ite_eq_left bound]
    rw [importSymbolChargesForCount, Nat.min_eq_left (show count.toNat * 40 ≤ 2 ^ 64 - 1 by omega)]
    simp [encodeSetupCharge]
    and_intros <;> rfl
  · rw [ite_eq_right bound]
    rw [importSymbolChargesForCount, Nat.min_eq_right (show 2 ^ 64 - 1 ≤ count.toNat * 40 by omega)]
    simp [encodeSetupCharge, core.num.U64.MAX]
    and_intros <;> rfl

open NativeVmSetup in
theorem extracted_import_protocol (contract ledger : UInt32) (minimum maximum : Option UInt32) :
    NativeFrameMemory.Code.import_protocol_rejection
      ⟨contract.toBitVec⟩ ⟨ledger.toBitVec⟩ (minimum.map (fun p => ⟨p.toBitVec⟩))
      (maximum.map (fun p => ⟨p.toBitVec⟩)) =
      .ok (match protocolRejection contract ledger minimum maximum with
        | none => 0#u64
        | some .tooEarly => 1#u64
        | some .tooLate => 2#u64) := by
  have compare (left right : UInt32) :
      (⟨left.toBitVec⟩ : U32) < (⟨right.toBitVec⟩ : U32) ↔ left < right := by
    change left.toNat < right.toNat ↔ left < right
    exact UInt32.lt_iff_toNat_lt.symm
  cases minimum <;> cases maximum <;>
    simp [NativeFrameMemory.Code.import_protocol_rejection, protocolRejection, compare, gt_iff_lt] <;>
    split_ifs <;> simp_all [UInt32.lt_iff_toNat_lt] <;> omega

open NativeVmSetup in
theorem extracted_import_link_decision (registered isFunction abiMatches : Bool) :
    NativeFrameMemory.Code.import_link_error registered isFunction abiMatches =
      .ok (match importLinkErrorAt registered isFunction abiMatches with
        | none => 0#u64
        | some .missingDefinition => 1#u64
        | some .invalidType => 2#u64
        | some .signatureMismatch => 3#u64) := by
  cases registered <;> cases isFunction <;> cases abiMatches <;> rfl

open NativeVmSetup in
theorem extracted_export_limit (signature : ExportArity) :
    NativeFrameMemory.Code.export_limit (scalar signature.parameters) (scalar signature.results) =
      .ok (match exportLimitError signature with
        | none => 0#u64
        | some .results => 1#u64
        | some .parameters => 2#u64) := by
  have ltWord (a b : UInt64) : scalar a < scalar b ↔ a < b := by
    change a.toNat < b.toNat ↔ a < b
    exact UInt64.lt_iff_toNat_lt.symm
  simp [NativeFrameMemory.Code.export_limit, exportLimitError, gt_iff_lt,
    show (32#u64 : U64) = scalar 32 from rfl, ltWord]
  split_ifs <;> rfl

private def word32 (n : UInt32) : U32 := ⟨n.toBitVec⟩

open ControllerSupplyHost (nftOwnerKey nftOwnerTtlThreshold nftOwnerTtlWindow)

private def nftOwnerPlan (decoded : Option α) : Except UInt32 (α × UInt32 × UInt32) :=
  match decoded with
  | none => .error 200
  | some owner => .ok (owner, nftOwnerTtlThreshold, nftOwnerTtlWindow)

/-- The pinned Position NFT's Enumerable implementation delegates to
OZ Base. After the SDK get, the extracted code either renews the
decoded owner row or selects the contract's missing-token error. -/
theorem extracted_position_nft_owner_plan (decoded : Option α) :
    NativeFrameMemory.Code.position_nft_owner_plan decoded =
      .ok (match nftOwnerPlan decoded with
        | .error error => .Err (word32 error)
        | .ok (owner, threshold, window) => .Ok (owner, word32 threshold, word32 window)) := by
  cases decoded
  · rfl
  · rfl

/-- Resolve the owner and renewed ledger using the native SDK storage
operations. The caller supplies the meter at the storage boundary. -/
def runNftOwnerFromLedger (ctx : NativeControllerStorage.Context) (store : GuestLedger.Store)
    (id : U32) (start : Budget.Meter) :
    Except SorobanLean.Wasm.Trap (StellarAsset.Address × GuestLedger.Store) × Budget.Meter :=
  let key := nftOwnerKey id
  match NativeControllerStorage.runStorageRead ctx store key (fun _ => none) start with
  | (.error failure, reached) => (.error failure, reached)
  | (.ok (raw, cache), reached) =>
    match raw.mapM StellarAsset.address with
    | .error _ => (.error (.hostError 1 6), reached)
    | .ok decoded =>
      match nftOwnerPlan decoded with
      | .error code => (.error (.hostError 0 code), reached)
      | .ok (owner, threshold, window) =>
        let (renewed, charged) := NativeControllerStorage.runStorageRenewalAt
          ctx store key threshold window cache reached
        (renewed.map fun (after, _) => (owner, after), charged)

theorem nft_owner_returns_decoded_ledger_address
    (ctx : NativeControllerStorage.Context) (store after : GuestLedger.Store) (id : U32)
    (start reached charged : Budget.Meter) (raw : RuntimeVal) (owner : StellarAsset.Address)
    (cache renewedCache : NativeSupplyStorage.PoolDecodedCache)
    (read : NativeControllerStorage.runStorageRead ctx store (nftOwnerKey id) (fun _ => none) start =
      (.ok (some raw, cache), reached))
    (decoded : StellarAsset.address raw = .ok owner)
    (renewed : NativeControllerStorage.runStorageRenewalAt ctx store (nftOwnerKey id)
      nftOwnerTtlThreshold nftOwnerTtlWindow cache reached = (.ok (after, renewedCache), charged)) :
    runNftOwnerFromLedger ctx store id start = (.ok (owner, after), charged) := by
  simp [runNftOwnerFromLedger, read, Option.mapM, decoded, nftOwnerPlan, renewed, Except.map]

theorem nft_owner_lookup_errors_precede_renewal
    (ctx : NativeControllerStorage.Context) (store : GuestLedger.Store) (id : U32)
    (start reached : Budget.Meter) (cache : NativeSupplyStorage.PoolDecodedCache)
    (raw : Option RuntimeVal) (error : SorobanLean.Wasm.Trap)
    (read : NativeControllerStorage.runStorageRead ctx store (nftOwnerKey id) (fun _ => none) start =
      (.ok (raw, cache), reached))
    (failure : raw = none ∧ error = .hostError 0 200 ∨
      ∃ value cause, raw = some value ∧ StellarAsset.address value = .error cause ∧ error = .hostError 1 6) :
    runNftOwnerFromLedger ctx store id start = (.error error, reached) := by
  rcases failure with ⟨rfl, rfl⟩ | ⟨value, cause, rfl, invalid, rfl⟩
  · simp [runNftOwnerFromLedger, read, Option.mapM, nftOwnerPlan, Pure.pure, Except.pure]
  · simp [runNftOwnerFromLedger, read, Option.mapM, invalid]

open NativeVmSetup in
theorem extracted_interface_version (host contract : InterfaceVersion) (ledger : UInt32) :
    NativeFrameMemory.Code.interface_version_error (word32 host.protocol) (word32 host.preRelease)
      (word32 ledger) (word32 contract.protocol) (word32 contract.preRelease) =
      .ok (match interfaceVersionError host ledger contract with
        | none => 0#u64
        | some .ledgerAhead => 1#u64
        | some .oldPreRelease => 2#u64
        | some .currentPreRelease => 3#u64
        | some .contractAhead => 4#u64) := by
  have wordLt (a b : UInt32) : word32 a < word32 b ↔ a < b := by
    change a.toNat < b.toNat ↔ a < b
    exact UInt32.lt_iff_toNat_lt.symm
  have wordLe (a b : UInt32) : word32 a ≤ word32 b ↔ a ≤ b := by
    change a.toNat ≤ b.toNat ↔ a ≤ b
    exact UInt32.le_iff_toNat_le.symm
  have wordEq (a b : UInt32) : word32 a = word32 b ↔ a = b := by
    constructor
    · intro same
      exact UInt32.toBitVec_inj.mp (congrArg (fun x : U32 => x.bv) same)
    · exact congrArg word32
  simp [NativeFrameMemory.Code.interface_version_error, interfaceVersionError,
    show (0#u32 : U32) = word32 0 from rfl, wordLt, wordLe, wordEq]
  split_ifs <;> simp_all

open NativeVmSetup in
theorem extracted_initialization_range (bounds : InitializationRange) :
    NativeFrameMemory.Code.initialization_range_fits ((initializationEnd bounds).map scalar)
      (scalar bounds.capacity) = .ok (initializationFits bounds) := by
  cases shape : initializationEnd bounds with
  | none => simp [NativeFrameMemory.Code.initialization_range_fits, initializationFits, shape]
  | some ending =>
    simp [NativeFrameMemory.Code.initialization_range_fits, initializationFits, shape]
    exact UInt64.le_iff_toNat_le.symm

open NativeVmSetup in
theorem extracted_initialization_order (initializers : InstanceInitialization) :
    NativeFrameMemory.Code.initialization_error
      (!(initializers.elements.any (!initializationFits ·)))
      (!(initializers.dataSegments.any (!initializationFits ·)))
      initializers.startFunction.isSome =
      .ok (match initializationError initializers with
        | none => 0#u64
        | some .elementBounds => 1#u64
        | some .dataBounds => 2#u64
        | some .startFunction => 3#u64) := by
  unfold initializationError
  generalize initializers.elements.any (!initializationFits ·) = elementFailure
  generalize initializers.dataSegments.any (!initializationFits ·) = dataFailure
  generalize initializers.startFunction.isSome = hasStart
  cases elementFailure <;> cases dataFailure <;> cases hasStart <;> rfl

open NativeVmSetup in
private def meterVmCharges (cost : Budget.Schedule) (charges : List Charge) : NativeControllerSupply.Metered Unit :=
  ExceptT.mk fun start =>
    let out := runCharges cost charges start
    (out.1.mapError (fun error => .boundary (match error with
      | .exceededLimit => .hostError 7 5
      | .internalError => .hostError 7 7)), out.2)

open NativeVmSetup in
private theorem meter_vm_charges_run (cost : Budget.Schedule) (charges : List Charge) (start : Budget.Meter) :
    (meterVmCharges cost charges).run start =
      let out := runCharges cost charges start
      (out.1.mapError (fun error => .boundary (match error with
        | .exceededLimit => .hostError 7 5
        | .internalError => .hostError 7 7)), out.2) := rfl

open NativeVmSetup in
/-- The parser supplies typed exports, metadata, and imports.
The pinned table resolves import registration and Wasmi type checks. -/
structure ColdVmImports where
  parse : GuestLedger.Context → NativeControllerSupply.Metered ParsedModule
  ledgerProtocol : Except PoolSupplyHost.SupplyError UInt32

private def checkImports {α : Type} (result : Except PoolSupplyHost.SupplyError α) :
    NativeControllerSupply.Metered α :=
  ExceptT.mk fun meter => (result, meter)

open NativeVmSetup in
def enforceImportProtocol (contract ledger : UInt32) (imports : List ImportDecl) :
    Except PoolSupplyHost.SupplyError Unit :=
  match checkHostImportProtocol contract ledger (importSymbols imports) with
  | none => .ok ()
  | some _ => .error (.boundary (.hostError 1 6))

open NativeVmSetup in
/-- The native child fails with WasmVm/InvalidAction before entering its
frame. Host try-call returns the recoverable Context/InvalidAction code. -/
theorem nft_import_protocol_rejection (contract ledger : UInt32) (imports : List ImportDecl)
    (reason : ProtocolRejection)
    (denied : checkHostImportProtocol contract ledger (importSymbols imports) = some reason) :
    enforceImportProtocol contract ledger imports = .error (.boundary (.hostError 1 6)) ∧
      GuestCall.recoveryCode (.hostError 1 6) = some ⟨2, 6⟩ := by
  simp [enforceImportProtocol, denied]
  rfl

open NativeVmSetup in
def resolveColdImports (contract ledger : UInt32) (imports : List ImportDecl) :
    Except PoolSupplyHost.SupplyError Unit := do
  enforceImportProtocol contract ledger imports
  match importLinkError imports with
  | none => .ok ()
  | some _ => .error (.boundary (.hostError 1 6))

open NativeVmSetup in
/-- Typed link rejection shares the same recoverable error as the
preceding protocol gate. Instantiation has not entered the NFT frame. -/
theorem nft_import_link_rejection (contract ledger : UInt32) (imports : List ImportDecl)
    (admitted : enforceImportProtocol contract ledger imports = .ok ())
    (reason : ImportLinkError) (denied : importLinkError imports = some reason) :
    resolveColdImports contract ledger imports = .error (.boundary (.hostError 1 6)) ∧
      GuestCall.recoveryCode (.hostError 1 6) = some ⟨2, 6⟩ := by
  simp [resolveColdImports, admitted, denied, Bind.bind, Except.bind]
  rfl

open NativeVmSetup in
def moduleAdmissionFailure : ModuleAdmissionError → PoolSupplyHost.SupplyError
  | .interfaceVersion .ledgerAhead => .boundary (.hostError 2 7)
  | .xdrLimit => .boundary (.hostError 2 5)
  | .invalidXdr => .boundary (.hostError 8 2)
  | _ => .boundary (.hostError 1 2)

open NativeVmSetup in
def admitColdModule (ledger : UInt32) (parsed : ParsedModule) :
    Except PoolSupplyHost.SupplyError UInt32 :=
  (admitParsedModule ledger parsed).mapError moduleAdmissionFailure

open NativeVmSetup in
def coldVmSetup (cost : Budget.Schedule)
    (loader : GuestLedger.Context → NativeControllerSupply.Metered CodeCosts)
    (parser : ColdVmImports) : NativeControllerSupply.NftEntry := fun nft => do
  let metadata ← loader nft
  let ledgerProtocol ← checkImports parser.ledgerProtocol
  meterVmCharges cost (parsingCharges metadata)
  let parsed ← parser.parse nft
  let contractProtocol ← checkImports (admitColdModule ledgerProtocol parsed)
  let imports := parsed.imports
  meterVmCharges cost (importSymbolCharges imports)
  meterVmCharges cost (instantiationCharges metadata)
  meterVmCharges cost (importSymbolCharges imports)
  checkImports (resolveColdImports contractProtocol ledgerProtocol imports)

open NativeVmSetup in
theorem cold_vm_setup_import_budget_failure (cost : Budget.Schedule) (metadata : CodeCosts)
    (loader : GuestLedger.Context → NativeControllerSupply.Metered CodeCosts)
    (parser : ColdVmImports) (nft : GuestLedger.Context) (description : ParsedModule)
    (contractProtocol ledgerProtocol : UInt32)
    (start loaded parsed collected reached : Budget.Meter)
    (read : (loader nft).run start = (.ok metadata, loaded))
    (ledgerRead : parser.ledgerProtocol = .ok ledgerProtocol)
    (parseCost : runCharges cost (parsingCharges metadata) loaded = (.ok (), parsed))
    (parsedModule : (parser.parse nft).run parsed = (.ok description, collected))
    (admission : admitColdModule ledgerProtocol description = .ok contractProtocol)
    (failed : runCharges cost (importSymbolCharges description.imports) collected = (.error .exceededLimit, reached) ∨
      ∃ registered instantiated,
        runCharges cost (importSymbolCharges description.imports) collected = (.ok (), registered) ∧
        runCharges cost (instantiationCharges metadata) registered = (.ok (), instantiated) ∧
        runCharges cost (importSymbolCharges description.imports) instantiated = (.error .exceededLimit, reached)) :
    (coldVmSetup cost loader parser nft).run start = (.error (.boundary (.hostError 7 5)), reached) := by
  rcases failed with registration | ⟨registered, instantiated, registration, instantiates, protocol⟩
  · simp [coldVmSetup, NativeControllerSupply.run_bind, meter_vm_charges_run,
      read, ledgerRead, parseCost, parsedModule, admission, checkImports, registration, Except.mapError]
  · simp [coldVmSetup, NativeControllerSupply.run_bind, meter_vm_charges_run,
      read, ledgerRead, parseCost, parsedModule, admission, checkImports, registration, instantiates, protocol, Except.mapError]

open NativeVmSetup in
theorem cold_vm_setup_returns_import_decision (cost : Budget.Schedule) (metadata : CodeCosts)
    (loader : GuestLedger.Context → NativeControllerSupply.Metered CodeCosts)
    (parser : ColdVmImports) (nft : GuestLedger.Context) (description : ParsedModule)
    (contractProtocol ledgerProtocol : UInt32)
    (start loaded parsed collected registered instantiated reached : Budget.Meter)
    (read : (loader nft).run start = (.ok metadata, loaded))
    (ledgerRead : parser.ledgerProtocol = .ok ledgerProtocol)
    (parseCost : runCharges cost (parsingCharges metadata) loaded = (.ok (), parsed))
    (parsedModule : (parser.parse nft).run parsed = (.ok description, collected))
    (admission : admitColdModule ledgerProtocol description = .ok contractProtocol)
    (registrationCost : runCharges cost (importSymbolCharges description.imports) collected = (.ok (), registered))
    (instantiate : runCharges cost (instantiationCharges metadata) registered = (.ok (), instantiated))
    (protocolCost : runCharges cost (importSymbolCharges description.imports) instantiated = (.ok (), reached)) :
    (coldVmSetup cost loader parser nft).run start =
      (resolveColdImports contractProtocol ledgerProtocol description.imports, reached) := by
  simp [coldVmSetup, NativeControllerSupply.run_bind, meter_vm_charges_run, checkImports, read,
    ledgerRead, parseCost, parsedModule, admission, registrationCost, instantiate, protocolCost, Except.mapError]

open NativeVmSetup in
theorem cold_vm_setup_budget_failure (cost : Budget.Schedule) (metadata : CodeCosts)
    (loader : GuestLedger.Context → NativeControllerSupply.Metered CodeCosts)
    (parser : ColdVmImports) (nft : GuestLedger.Context)
    (start loaded reached : Budget.Meter) (ledgerProtocol : UInt32)
    (read : (loader nft).run start = (.ok metadata, loaded))
    (ledgerRead : parser.ledgerProtocol = .ok ledgerProtocol)
    (failed : runCharges cost (parsingCharges metadata) loaded = (.error .exceededLimit, reached) ∨
      ∃ (description : ParsedModule) (contractProtocol : UInt32) (parsed collected registered : Budget.Meter),
        runCharges cost (parsingCharges metadata) loaded = (.ok (), parsed) ∧
        (parser.parse nft).run parsed = (.ok description, collected) ∧
        admitColdModule ledgerProtocol description = .ok contractProtocol ∧
        runCharges cost (importSymbolCharges description.imports) collected = (.ok (), registered) ∧
        runCharges cost (instantiationCharges metadata) registered = (.error .exceededLimit, reached)) :
    (coldVmSetup cost loader parser nft).run start = (.error (.boundary (.hostError 7 5)), reached) := by
  rcases failed with parse | ⟨description, contractProtocol, parsed, collected, registered, parse, actual, admission, paid,
    instantiate⟩
  · simp [coldVmSetup, NativeControllerSupply.run_bind, meter_vm_charges_run, checkImports, read, ledgerRead, parse, Except.mapError]
  · simp [coldVmSetup, NativeControllerSupply.run_bind, meter_vm_charges_run, checkImports,
      read, ledgerRead, parse, actual, admission, paid, instantiate, Except.mapError]

open NativeVmSetup in
theorem cold_module_rejection_precedes_imports (cost : Budget.Schedule) (metadata : CodeCosts)
    (loader : GuestLedger.Context → NativeControllerSupply.Metered CodeCosts)
    (parser : ColdVmImports) (nft : GuestLedger.Context) (description : ParsedModule)
    (start loaded parsed reached : Budget.Meter) (ledgerProtocol : UInt32) (reason : ModuleAdmissionError)
    (read : (loader nft).run start = (.ok metadata, loaded))
    (ledgerRead : parser.ledgerProtocol = .ok ledgerProtocol)
    (parseCost : runCharges cost (parsingCharges metadata) loaded = (.ok (), parsed))
    (typed : (parser.parse nft).run parsed = (.ok description, reached))
    (denied : admitParsedModule ledgerProtocol description = .error reason) :
    (coldVmSetup cost loader parser nft).run start =
      (.error (moduleAdmissionFailure reason), reached) := by
  simp [coldVmSetup, NativeControllerSupply.run_bind, meter_vm_charges_run, checkImports,
    admitColdModule, read, ledgerRead, parseCost, typed, denied, Except.mapError]

theorem native_setup_kind_discriminants :
    ([.VmInstantiation, .VmCachedInstantiation,
      .ParseWasmInstructions, .ParseWasmFunctions, .ParseWasmGlobals, .ParseWasmTableEntries,
      .ParseWasmTypes, .ParseWasmDataSegments, .ParseWasmElemSegments, .ParseWasmImports,
      .ParseWasmExports, .ParseWasmDataSegmentBytes,
      .InstantiateWasmInstructions, .InstantiateWasmFunctions, .InstantiateWasmGlobals,
      .InstantiateWasmTableEntries, .InstantiateWasmTypes, .InstantiateWasmDataSegments,
      .InstantiateWasmElemSegments, .InstantiateWasmImports, .InstantiateWasmExports,
      .InstantiateWasmDataSegmentBytes] : List ContractCostType).map
        (fun kind => (read_discriminant kind : I32).val) =
      [11, 12, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42] := by
  decide

section ColdCodeLoad

open NativeStorageProtocol28.NativeStorageHas
open NativeStorageProtocol28.NativeStorageHas.Code.host.error (HostError)
open NativeStorageProtocol28.NativeStorageHas.Code.stellar_xdr.generated.ledger_key (LedgerKey)
open NativeStorageProtocol28.NativeStorageHas.Bridge (internalError Entry)
open NativeVmSetup

private def asCodeHash (bytes : ByteArray) : Option MapLookup.ContractId :=
  if length : bytes.size = 32 then
    some (Aeneas.Std.Array.from (bytes.data.toList.map fun byte => ⟨byte.toBitVec⟩) (by
      change (bytes.data.toList.map fun byte => (⟨byte.toBitVec⟩ : U8)).length = 32
      rw [List.length_map, Array.length_toList]
      exact length))
  else none

def codeLedgerKey (hash : MapLookup.ContractId) : LedgerKey :=
  .ContractCode ⟨hash⟩

private def decodeCodeXdr (bytes : ByteArray) : Except HostError CodeRow :=
  (decodeCodeRow bytes).mapError fun
    | .exceededLimit => ⟨2, 5⟩
    | .invalidInput => ⟨8, 2⟩
    | _ => internalError

private def verifyCodeKey (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (key : LedgerKey) (row : CodeRow) (start : Budget.Meter) :
    Except HostError Bool × Budget.Meter :=
  match runCharges cost [(2, some 32)] start with
  | (.error failure, reached) => (.error (MapLookup.meterError failure), reached)
  | (.ok (), reached) =>
    match asCodeHash row.hash with
    | none => (.error internalError, reached)
    | some decoded =>
      let out := order key (codeLedgerKey decoded) reached
      (out.1.map (· == .eq), out.2)

private def readColdSlot (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (key : LedgerKey)
    (decode : ByteArray → Except HostError α)
    (verify : α → Budget.Meter → Except HostError Bool × Budget.Meter) :
    NativeControllerSupply.Metered α := ExceptT.mk fun start =>
  match StorageMutation.readTtlSlot cost order rows.footprint rows.ledger key start with
  | (.error error, reached) => (.error (.boundary (NativeSupplyStorage.nativePresenceTrap error)), reached)
  | (.ok entry, reached) =>
    let read := LazyEntry.read cost decode verify ⟨some entry.1, none⟩ reached
    (read.result.mapError (fun error => .boundary (NativeSupplyStorage.nativePresenceTrap error)), read.meter)

private def readColdCode (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (hash : MapLookup.ContractId) :
    NativeControllerSupply.Metered CodeRow :=
  let key := codeLedgerKey hash
  readColdSlot cost order rows key decodeCodeXdr (verifyCodeKey cost order key)

def instanceLedgerKey (contract : MapLookup.ContractId) : LedgerKey :=
  NativeStorageProtocol28.NativeStorageHas.Bridge.contractDataKey
    (.Contract contract) (ScValCompare.encodeKeyScVal .instanceMarker) .Persistent

private def decodeInstanceXdr (bytes : ByteArray) : Except HostError ContractDataXdr.InstanceStorage :=
  (ContractDataXdr.decodeContractInstance bytes).mapError fun
    | .exceededLimit => ⟨2, 5⟩
    | .invalidInput => ⟨8, 2⟩
    | _ => internalError

private def verifyInstanceKey (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (target : LedgerKey) (row : ContractDataXdr.InstanceStorage) (start : Budget.Meter) :
    Except HostError Bool × Budget.Meter :=
  match runCharges cost [(2, some 48), (2, some 96)] start with
  | (.error failure, reached) => (.error (MapLookup.meterError failure), reached)
  | (.ok (), reached) =>
    match asCodeHash row.contractId with
    | none => (.error internalError, reached)
    | some subject =>
      let out := order target (instanceLedgerKey subject) reached
      (out.1.map (· == .eq), out.2)

/-- Cold instance access for a directly deployed NFT. Resolve its
ledger key from the call target and clone the selected Wasm instance. -/
def loadColdNftInstance (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (depth : Nat)
    (nft : GuestLedger.Context) : NativeControllerSupply.Metered ContractDataXdr.InstanceStorage := do
  let target := ScValEncode.writeBE 32 nft.contractId.toNat
  let some account := asCodeHash target | throw (.boundary (.hostError 3 7))
  let key := instanceLedgerKey account
  meterVmCharges cost executableKeyCharges
  let instanceRow ← readColdSlot cost order rows key decodeInstanceXdr (verifyInstanceKey cost order key)
  let some _ := instanceRow.wasmHash | throw (.boundary (.hostError 3 7))
  let clone : NativeControllerSupply.Metered Unit := ExceptT.mk fun start =>
    let (answer, reached) := (NativeSupplyStorage.chargeWasmInstanceClone cost depth instanceRow.rows).run start
    (answer.mapError .boundary, reached)
  clone >>= fun _ => pure instanceRow

private theorem read_cold_slot_deser_failure
    (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (key : LedgerKey)
    (decode : ByteArray → Except HostError α)
    (verify : α → Budget.Meter → Except HostError Bool × Budget.Meter)
    (allocated readMeter charged : Budget.Meter) (entry : Entry)
    (read : StorageMutation.readTtlSlot cost order rows.footprint rows.ledger key allocated =
      (.ok entry, readMeter))
    (failed : LazyEntry.decodeCharge cost entry.1 readMeter = (.error .exceededLimit, charged)) :
    (readColdSlot cost order rows key decode verify).run allocated =
      (.error (.boundary (.hostError 7 5)), charged) := by
  have denied := LazyEntry.deser_failure_precedes_decode_allocation_and_key_check
    (entry := ⟨some entry.1, none⟩) (decodeXdr := decode) (verifyKey := verify) rfl rfl failed
  simp only [readColdSlot, ExceptT.run, ExceptT.mk, read, denied, Except.mapError]
  rfl

theorem cold_nft_instance_deser_failure_keeps_meter
    (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (depth : Nat) (nft : GuestLedger.Context)
    (contract : MapLookup.ContractId) (start allocated readMeter charged : Budget.Meter) (entry : Entry)
    (target : asCodeHash (ScValEncode.writeBE 32 nft.contractId.toNat) = some contract)
    (keyPaid : runCharges cost executableKeyCharges start = (.ok (), allocated))
    (read : StorageMutation.readTtlSlot cost order rows.footprint rows.ledger
      (instanceLedgerKey contract) allocated = (.ok entry, readMeter))
    (failed : LazyEntry.decodeCharge cost entry.1 readMeter = (.error .exceededLimit, charged)) :
    (loadColdNftInstance cost order rows depth nft).run start =
      (.error (.boundary (.hostError 7 5)), charged) := by
  have stopped := read_cold_slot_deser_failure cost order rows (instanceLedgerKey contract)
    decodeInstanceXdr (verifyInstanceKey cost order (instanceLedgerKey contract))
    allocated readMeter charged entry read failed
  simp [loadColdNftInstance, NativeControllerSupply.run_bind, meter_vm_charges_run,
    target, keyPaid, Except.mapError, stopped]

/-- The native cold code load constructs the executable hash key, reads its
declared slot, decodes and verifies the row, then charges code and metadata
clones before exposing the metadata to the setup charge methods. -/
def loadColdCodeCosts (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (hash : MapLookup.ContractId) :
    NativeControllerSupply.Metered CodeCosts := do
  meterVmCharges cost executableKeyCharges
  let row ← readColdCode cost order rows hash
  meterVmCharges cost (codeCloneCharges row) >>= fun _ => pure row.costs

/-- Adapt the reached NFT instance read to the code loader used by
`coldVmSetup`. This is the cold Wasm-executable route. -/
def coldNftCodeLoader (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView)
    (readInstance : GuestLedger.Context → NativeControllerSupply.Metered ContractDataXdr.InstanceStorage)
    (nft : GuestLedger.Context) : NativeControllerSupply.Metered CodeCosts := do
  let instanceRow ← readInstance nft
  let hash := if instanceRow.contractId = ScValEncode.writeBE 32 nft.contractId.toNat
    then instanceRow.wasmHash.bind asCodeHash else none
  match hash with
  | some hash => loadColdCodeCosts cost order rows hash
  | none => throw (.boundary (.hostError 3 7))

theorem cold_nft_loader_uses_executable
    (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView)
    (readInstance : GuestLedger.Context → NativeControllerSupply.Metered ContractDataXdr.InstanceStorage)
    (nft : GuestLedger.Context) (start reached : Budget.Meter)
    (instanceRow : ContractDataXdr.InstanceStorage) (encodedHash : ByteArray) (hash : MapLookup.ContractId)
    (read : (readInstance nft).run start = (.ok instanceRow, reached))
    (instanceId : instanceRow.contractId = ScValEncode.writeBE 32 nft.contractId.toNat)
    (executable : instanceRow.wasmHash = some encodedHash)
    (decoded : asCodeHash encodedHash = some hash) :
    (coldNftCodeLoader cost order rows readInstance nft).run start =
      (loadColdCodeCosts cost order rows hash).run reached := by
  simp [coldNftCodeLoader, NativeControllerSupply.run_bind, read, instanceId, executable, decoded]

/-- A failing code-row deserialization charge never reaches key
verification or the code and metadata clones. -/
theorem cold_code_deser_failure_keeps_meter
    (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (hash : MapLookup.ContractId)
    (start allocated readMeter charged : Budget.Meter) (entry : Entry)
    (keyPaid : runCharges cost executableKeyCharges start = (.ok (), allocated))
    (read : StorageMutation.readTtlSlot cost order rows.footprint rows.ledger
      (codeLedgerKey hash) allocated = (.ok entry, readMeter))
    (failed : LazyEntry.decodeCharge cost entry.1 readMeter = (.error .exceededLimit, charged)) :
    (loadColdCodeCosts cost order rows hash).run start = (.error (.boundary (.hostError 7 5)), charged) := by
  have stopped := read_cold_slot_deser_failure cost order rows (codeLedgerKey hash)
    decodeCodeXdr (verifyCodeKey cost order (codeLedgerKey hash))
    allocated readMeter charged entry read failed
  simp [loadColdCodeCosts, readColdCode, NativeControllerSupply.run_bind,
    meter_vm_charges_run, keyPaid, Except.mapError, stopped]

/-- In the cold enforcing route there is one owner_of argument. After
reading the instance, native copies the argument vector and clones the
contract ID upon entry to instantiate_vm. -/
def setupColdNftOwnerVm (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (depth : Nat)
    (parser : ColdVmImports) : NativeControllerSupply.NftEntry :=
  coldVmSetup cost (coldNftCodeLoader cost order rows fun nft => do
    let instanceRow ← loadColdNftInstance cost order rows depth nft
    meterVmCharges cost (ownerVmArgsCharges ++ [(2, some 32)]) >>= fun _ =>
      pure instanceRow) parser

theorem cold_nft_setup_preserves_instance_error
    (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (depth : Nat) (parser : ColdVmImports)
    (nft : GuestLedger.Context) (start reached : Budget.Meter) (error : PoolSupplyHost.SupplyError)
    (failed : (loadColdNftInstance cost order rows depth nft).run start = (.error error, reached)) :
    (setupColdNftOwnerVm cost order rows depth parser nft).run start = (.error error, reached) := by
  simp only [setupColdNftOwnerVm, coldVmSetup, coldNftCodeLoader,
    NativeControllerSupply.run_bind, failed]

theorem cold_code_load_passes_costs
    (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (hash : MapLookup.ContractId)
    (start allocated readMeter decoded allocatedRow verified reached : Budget.Meter)
    (entry : Entry) (row : CodeRow)
    (keyPaid : runCharges cost executableKeyCharges start = (.ok (), allocated))
    (read : StorageMutation.readTtlSlot cost order rows.footprint rows.ledger
      (codeLedgerKey hash) allocated = (.ok entry, readMeter))
    (deserPaid : LazyEntry.decodeCharge cost entry.1 readMeter = (.ok (), decoded))
    (code : decodeCodeXdr entry.1 = .ok row)
    (entryPaid : LazyEntry.entryAllocation cost decoded = (.ok (), allocatedRow))
    (keyVerified : verifyCodeKey cost order (codeLedgerKey hash) row allocatedRow = (.ok true, verified))
    (cloned : runCharges cost (codeCloneCharges row) verified = (.ok (), reached)) :
    (loadColdCodeCosts cost order rows hash).run start = (.ok row.costs, reached) := by
  have memo := LazyEntry.fresh_key_success_memoizes
    (entry := ⟨some entry.1, none⟩) rfl rfl deserPaid code entryPaid keyVerified
  have loaded : (readColdCode cost order rows hash).run allocated = (.ok row, verified) := by
    simp only [readColdCode, readColdSlot, ExceptT.run, ExceptT.mk, read, memo, Except.mapError]
  simp only [loadColdCodeCosts, NativeControllerSupply.run_bind, meter_vm_charges_run,
    keyPaid, loaded, cloned, Except.mapError]
  rfl

/-- On the reached code-row lookup, the ordered footprint and ledger hits
use the selected executable's hash. -/
theorem cold_code_lookup_selects_executable
    (cost : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (rows : NativeSupplyStorage.PersistentTtlView) (hash : MapLookup.ContractId)
    (start : Budget.Meter) (entry : Entry)
    (equality : ∀ candidate, (candidate ∈ rows.footprint.map Prod.fst ∨ candidate ∈ rows.ledger.map Prod.fst) →
      ∀ meter, (order (codeLedgerKey hash) candidate meter).1 = .ok .eq → candidate = codeLedgerKey hash)
    (read : (StorageMutation.readTtlSlot cost order rows.footprint rows.ledger (codeLedgerKey hash) start).1 = .ok entry) :
    (∃ (index : Nat) (fits : index < rows.footprint.size) (writable : Bool),
      rows.footprint[index] = (codeLedgerKey hash, writable)) ∧
      (∃ (index : Nat) (fits : index < rows.ledger.size), rows.ledger[index] = (codeLedgerKey hash, some entry)) :=
  NativeSupplyStorage.native_ttl_read_hit_returns_declared_row equality read

end ColdCodeLoad

private theorem scalar_saturating_add (x y : UInt64) :
    core.num.U64.saturating_add (scalar x) (scalar y) = scalar (Budget.satAdd x y) := by
  apply UScalar.eq_of_val_eq
  change (BitVec.ofNat 64 (min (UScalar.max .U64) (x.toNat + y.toNat))).toNat =
    (Budget.satAdd x y).toNat
  rw [UScalar.max_UScalarTy_U64_eq, U64.max_eq, Budget.satAdd_spec, BitVec.toNat_ofNat]
  change min 18446744073709551615 (x.toNat + y.toNat) % 2^64 =
    min (x.toNat + y.toNat) (2^64 - 1)
  have bounded := Nat.min_le_left 18446744073709551615 (x.toNat + y.toNat)
  rw [Nat.mod_eq_of_lt (by omega)]
  exact Nat.min_comm _ _

private theorem scalar_saturating_sub (x y : UInt64) :
    core.num.U64.saturating_sub (scalar x) (scalar y) = scalar (x - min x y) := by
  apply UScalar.eq_of_val_eq
  change (BitVec.ofNat 64 (max 0 (x.toNat - y.toNat))).toNat = (x - min x y).toNat
  have within : min x y ≤ x := by
    rw [UInt64.min_def]
    split
    · exact UInt64.le_refl _
    · exact UInt64.le_of_lt (UInt64.not_le.mp (by assumption))
  rw [UInt64.toNat_sub_of_le _ _ within, zero_max, BitVec.toNat_ofNat]
  rw [Nat.mod_eq_of_lt (Nat.lt_of_le_of_lt (Nat.sub_le ..) x.toNat_lt)]
  rw [UInt64.min_def]
  split
  · have ordered := UInt64.le_iff_toNat_le.mp (by assumption : x ≤ y)
    omega
  · rfl

/-- The reviewed Host borrows the active stack top. The extracted update
changes that balance and the projection preserves the tail. -/
def attributeFromNative (stack : List UInt64) (amount : UInt64) : Result (List UInt64) := do
  let top ← NativeFrameMemory.Code.«attribute» (stack.head?.map scalar) (scalar amount)
  .ok (top.toList.map word ++ stack.drop 1)

theorem extracted_attribute_matches (stack : List UInt64) (amount : UInt64) :
    attributeFromNative stack amount = .ok (attributeMemory stack amount) := by
  cases stack <;> simp [attributeFromNative, NativeFrameMemory.Code.«attribute»,
    attributeMemory, scalar_saturating_add, word_scalar, lift]

theorem extracted_remaining_matches (memory : Budget.Dimension) :
    NativeFrameMemory.Code.remaining (scalar memory.limit) (scalar memory.consumed) =
      .ok (scalar (remainingMemory memory)) := by
  simp [NativeFrameMemory.Code.remaining, remainingMemory, scalar_saturating_sub]

private theorem scalar_le (a b : UInt64) : scalar a ≤ scalar b ↔ a ≤ b := by
  change a.toNat ≤ b.toNat ↔ a ≤ b
  exact UInt64.le_iff_toNat_le.symm

private theorem scalar_lt (a b : UInt64) : scalar a < scalar b ↔ a < b := by
  change a.toNat < b.toNat ↔ a < b
  exact UInt64.lt_iff_toNat_lt.symm

theorem extracted_growth_matches (current desired : UInt64) (maximum : Option UInt64)
    (limit : UInt64) :
    NativeFrameMemory.Code.growth (scalar current) (scalar desired) (maximum.map scalar)
        (scalar limit) =
      .ok (scalar (growthBytes current desired),
        growthAllowed (growthBytes current desired) desired limit maximum) := by
  rw [NativeFrameMemory.Code.growth, scalar_saturating_sub]
  rw [show desired - min desired current = growthBytes current desired from rfl]
  simp only [lift, bind_ok]
  by_cases overLimit : limit < growthBytes current desired
  · rw [ite_eq_left ((scalar_lt _ _).2 overLimit)]
    simp [growthAllowed,
      show ¬ growthBytes current desired ≤ limit from UInt64.not_le.mpr overLimit]
  · rw [ite_eq_right (fun exceeds => overLimit ((scalar_lt _ _).1 exceeds))]
    cases maximum with
    | none => simp [growthAllowed, UInt64.not_lt.mp overLimit]
    | some cap =>
      change Result.ok (scalar (growthBytes current desired), decide (scalar desired ≤ scalar cap)) = _
      simpa only [growthAllowed, UInt64.not_lt.mp overLimit, decide_true, Option.map_some,
        Option.getD_some, Bool.true_and, Result.ok.injEq, Prod.mk.injEq, true_and,
        decide_eq_decide] using scalar_le desired cap

/-- Limiter-local failures all return the same Wasmi memory error. The
returned meter is the state reached at the failure, before outer rollback. -/
inductive GrowthError where
  | outOfBoundsGrowth
  deriving DecidableEq, Repr

/-- One reached Protocol 28 growth request, after obtaining the budget
borrow. The memory-cost and frame accesses are modeled on their reached
successful paths. A charge error keeps the mutated meter and skips attribution. -/
def growFromNative (cost : Budget.Schedule) (before : Budget.Meter) (stack : List UInt64)
    (current desired : UInt64) (maximum : Option UInt64) :
    Result (Except GrowthError Bool × Budget.Meter × List UInt64) := do
  let limit ← NativeFrameMemory.Code.remaining
    (scalar before.normal.memory.limit) (scalar before.normal.memory.consumed)
  let request ← NativeFrameMemory.Code.growth
    (scalar current) (scalar desired) (maximum.map scalar) limit
  let bytes := request.1
  if request.2 then
    let (answer, charged) := Budget.bulkCharge cost before (1 : Budget.CostType) 1 (some (word bytes))
    match answer with
    | .error _ => .ok (.error .outOfBoundsGrowth, charged, stack)
    | .ok () =>
      if before.inShadowMode then .ok (.ok true, charged, stack)
      else
        let updated ← attributeFromNative stack (linearMemoryCost cost (word bytes))
        .ok (.ok true, charged, updated)
  else .ok (.error .outOfBoundsGrowth, before, stack)

def growthOutcome (cost : Budget.Schedule) (before : Budget.Meter) (stack : List UInt64)
    (current desired : UInt64) (maximum : Option UInt64) :
    Except GrowthError Bool × Budget.Meter × List UInt64 :=
  let bytes := growthBytes current desired
  if growthAllowed bytes desired (remainingMemory before.normal.memory) maximum then
    let (answer, charged) := Budget.bulkCharge cost before (1 : Budget.CostType) 1 (some bytes)
    match answer with
    | .error _ => (.error .outOfBoundsGrowth, charged, stack)
    | .ok () => (.ok true, charged, if before.inShadowMode then stack
        else billAllocations cost stack [bytes])
  else (.error .outOfBoundsGrowth, before, stack)

theorem extracted_growth_and_charge (cost : Budget.Schedule) (before : Budget.Meter)
    (stack : List UInt64) (current desired : UInt64) (maximum : Option UInt64) :
    growFromNative cost before stack current desired maximum =
      .ok (growthOutcome cost before stack current desired maximum) := by
  unfold growthOutcome
  simp only [growFromNative, extracted_remaining_matches, bind_ok, extracted_growth_matches]
  by_cases admitted :
      growthAllowed (growthBytes current desired) desired (remainingMemory before.normal.memory) maximum = true
  · simp only [admitted, ↓reduceIte, word_scalar]
    rcases charge : Budget.bulkCharge cost before (1 : Budget.CostType) 1
      (some (growthBytes current desired)) with ⟨result, charged⟩
    cases result with
    | error err => rfl
    | ok success =>
      cases success
      cases before.inShadowMode <;> simp [billAllocations, extracted_attribute_matches]
  · simp [admitted]

/-- On admission and an available budget cell, the reached MemAlloc uses
the native charge with one iteration and the derived byte count. Both the
limiter's result and surviving meter are tied to the generated charge. -/
theorem native_memalloc_at_admitted_growth
    (cell : core.cell.RefCell BudgetImpl) (stack : List UInt64)
    (current desired : UInt64) (maximum : Option UInt64)
    (free : cell.borrowCount = 0)
    (admitted : growthAllowed (growthBytes current desired) desired
      (remainingMemory (meter cell.contents).normal.memory) maximum = true) :
    let bytes := growthBytes current desired
    let cost := schedule cell.contents
    let answer := (Budget.bulkCharge cost (meter cell.contents) (1 : Budget.CostType) 1 (some bytes)).1
    ∃ next, Budget.bulk_charge cell .MemAlloc 1#u64 (some (scalar bytes)) =
        .ok (ofMeterResult answer) ∧
      schedule next = cost ∧
      growFromNative cost (meter cell.contents) stack current desired maximum =
        .ok (match answer with
          | .error _ => (.error .outOfBoundsGrowth, meter next, stack)
          | .ok () => (.ok true, meter next, if (meter cell.contents).inShadowMode then stack
              else billAllocations cost stack [bytes])) := by
  dsimp only
  obtain ⟨next, returned, _, projected, stable⟩ :=
    bulk_charge_meter_projection cell .MemAlloc 1#u64
      (some (scalar (growthBytes current desired))) free
  have memAlloc : costType .MemAlloc = (1 : Budget.CostType) := by
    apply Fin.ext
    change (IScalar.hcast .Usize (read_discriminant ContractCostType.MemAlloc : I32)).val = 1
    rw [IScalar.hcast_val_eq]
    change ((1 : Int) % (2 ^ System.Platform.numBits)).toNat = 1
    rcases System.Platform.numBits_eq with bits | bits <;> rw [bits] <;> decide
  rw [memAlloc] at returned projected
  exact ⟨next, returned, stable, by
    rw [extracted_growth_and_charge, growthOutcome, ite_eq_left admitted, projected]
    rfl⟩

structure GrowthRequest where
  current : UInt64
  desired : UInt64
  maximum : Option UInt64

/-- Model the reached NFT growth while the Controller VM is suspended.
The pinned Host maps an instantiation memory failure to Budget/ExceededLimit. -/
def nftGrowthEntry (cost : Budget.Schedule) (parent : UInt64) (rest : List UInt64)
    (request : GrowthRequest) (setup : NativeControllerSupply.NftEntry)
    (afterGrowth : Budget.Meter → List UInt64 → Except PoolSupplyHost.SupplyError Unit × Budget.Meter) :
    NativeControllerSupply.NftEntry :=
  fun nft => ExceptT.mk fun before =>
    match (setup nft).run before with
    | (.error (.boundary trap), reached) =>
      let next := if (GuestCall.recoveryCode trap).isNone then
        NativeSupplyUnwind.unwindSuspendedImport cost reached parent else reached
      (.error (.boundary trap), next)
    | (.error failure, reached) => (.error failure, reached)
    | (.ok (), start) =>
      match growthOutcome cost start (parent :: rest) request.current request.desired request.maximum with
      | (.error .outOfBoundsGrowth, reached, _) =>
        (.error (.boundary (.hostError 7 5)), NativeSupplyUnwind.unwindSuspendedImport cost reached parent)
      | (.ok _, reached, updated) => afterGrowth reached updated

/-- A recoverable setup rejection returns to the try-call boundary with
the reached meter, before growth or frame push. -/
theorem nft_setup_recoverable_failure_stops_before_growth (cost : Budget.Schedule)
    (parent : UInt64) (rest : List UInt64) (request : GrowthRequest)
    (before reached : Budget.Meter) (nft : GuestLedger.Context) (setup : NativeControllerSupply.NftEntry)
    (afterGrowth : Budget.Meter → List UInt64 → Except PoolSupplyHost.SupplyError Unit × Budget.Meter)
    (trap : SorobanLean.Wasm.Trap) (reply : SorobanLean.Host.ScError)
    (failed : (setup nft).run before = (.error (.boundary trap), reached))
    (recoverable : GuestCall.recoveryCode trap = some reply) :
    (nftGrowthEntry cost parent rest request setup afterGrowth nft).run before =
      (.error (.boundary trap), reached) := by
  simp only [ExceptT.run] at failed
  simp [nftGrowthEntry, ExceptT.run, ExceptT.mk, failed, recoverable]

open controller_aeneas ControllerAeneas.Proofs.AccountLoad in
/-- The extracted Controller reaches its AccountNotFound panic before
either position-map read when the SDK returns the outer recoverable error. -/
theorem extracted_recovered_owner_reply_aborts
    (env : aeneas_soroban_shim.Env) (nft : aeneas_soroban_shim.Address) (id : U64)
    (row : types.AccountMeta)
    (metadata : storage.try_get_account_meta env id = .ok (some row))
    (configured : storage.protocol.try_get_position_nft env = .ok (some nft))
    (error : core.result.Result aeneas_soroban_shim.Error external.position_nft.InvokeError)
    (reply : external.position_nft.PositionNftClient.try_owner_of ⟨env, nft⟩ (UScalar.cast .U32 id) =
      .ok (.Err error)) :
    storage.get_account env id = .fail .panic := by
  apply mandatory_account_absent
  refine Or.inr ⟨row, metadata, ?_⟩
  simp [configured_owner_lookup_in_order, configured, nft_owner_query_in_order, reply]

private def settlementError : Budget.MeterError → PoolSupplyHost.SupplyError
  | .internalError => .boundary (.hostError 7 7)
  | .exceededLimit => .boundary (.hostError 7 5)

/-- Resume through the reached AccountNotFound panic import. The Wasmi
fuel counter at that import is observed at the typed VM boundary. -/
def finishResumedOwnerFailure (cost : Budget.Schedule) (reached : Budget.Meter)
    (fuel : Budget.VmFuel) (parent : UInt64) : PoolSupplyHost.SupplyError × Budget.Meter :=
  let (settlement, settled, afterFuel) := Budget.settleWasmiFuel cost reached fuel
  let (pending, charged, atExit) := match settlement with
    | .error error => (settlementError error, settled, afterFuel)
    | .ok () =>
      let (dispatch, meter) := Budget.bulkCharge cost settled Budget.CostType.dispatchHostFunction 1 none
      match dispatch with
      | .error error => (settlementError error, meter, afterFuel)
      | .ok () =>
        (.boundary (.hostError 0 24), meter, NativeSupplyUnwind.suspendedImportFuel cost meter)
  let (exit, final, _) := Budget.settleWasmiFuel cost charged atExit
  let error := match exit with
    | .error error => settlementError error
    | .ok () => pending
  (error, PoolSupplyHost.refundMeter final parent)

theorem resumed_owner_failure_settles_dispatches_and_refunds (cost : Budget.Schedule)
    (reached settled charged final : Budget.Meter) (parent : UInt64) (fuel : Budget.VmFuel)
    (settlement : Budget.settleWasmiFuel cost reached fuel = (.ok (), settled, {}))
    (dispatch : Budget.bulkCharge cost settled Budget.CostType.dispatchHostFunction 1 none = (.ok (), charged))
    (exit : Budget.settleWasmiFuel cost charged (NativeSupplyUnwind.suspendedImportFuel cost charged) =
      (.ok (), final, {})) :
    finishResumedOwnerFailure cost reached fuel parent =
      (.boundary (.hostError 0 24), PoolSupplyHost.refundMeter final parent) := by
  simp [finishResumedOwnerFailure, settlement, dispatch, exit]

theorem resumed_owner_dispatch_budget_failure_refunds (cost : Budget.Schedule)
    (reached settled charged final : Budget.Meter) (parent : UInt64) (fuel : Budget.VmFuel)
    (settlement : Budget.settleWasmiFuel cost reached fuel = (.ok (), settled, {}))
    (dispatch : Budget.bulkCharge cost settled Budget.CostType.dispatchHostFunction 1 none =
      (.error .exceededLimit, charged))
    (exit : Budget.settleWasmiFuel cost charged {} = (.error .exceededLimit, final, {})) :
    finishResumedOwnerFailure cost reached fuel parent =
      (.boundary (.hostError 7 5), PoolSupplyHost.refundMeter final parent) := by
  simp [finishResumedOwnerFailure, settlementError, settlement, dispatch, exit]

def finishResumedOwnerBlocks (cost : Budget.Schedule) (reached : Budget.Meter)
    (blocks : List FuelBlock) (parent : UInt64) : PoolSupplyHost.SupplyError × Budget.Meter :=
  match runFuelBlocks (NativeSupplyUnwind.suspendedImportFuel cost reached) blocks with
  | (.ok (), fuel) => finishResumedOwnerFailure cost reached fuel parent
  | (.error (), fuel) =>
    let (exit, final, _) := Budget.settleWasmiFuel cost reached fuel
    let error := match exit with
      | .error error => settlementError error
      | .ok () => .boundary (.hostError 7 5)
    (error, PoolSupplyHost.refundMeter final parent)

theorem extracted_resumed_consume_block
    (counter : NativeWasmiFuel.Code.store.Fuel) (delta : UInt64) :
    NativeWasmiFuel.Bridge.observeFuelCharge counter (scalar delta) =
      .ok (stepFuelBlock (NativeWasmiFuel.Bridge.budgetCounters counter) ⟨.consume, delta⟩) := by
  rw [NativeWasmiFuel.Bridge.consume_fuel_projects]
  rfl

/-- The first rejected Wasmi block traps before panic dispatch. The
final settlement bills only the consumed prefix, then refunds the Controller. -/
theorem resumed_owner_out_of_fuel_refunds (cost : Budget.Schedule) (reached final : Budget.Meter)
    (fuel : Budget.VmFuel) (parent : UInt64) (before later : List FuelBlock) (denied : FuelBlock)
    (paid : runFuelBlocks (NativeSupplyUnwind.suspendedImportFuel cost reached) before = (.ok (), fuel))
    (insufficient : fuel.total - fuel.consumed < denied.delta)
    (settlement : Budget.settleWasmiFuel cost reached fuel = (.ok (), final, {})) :
    finishResumedOwnerBlocks cost reached (before ++ denied :: later) parent =
      (.boundary (.hostError 7 5), PoolSupplyHost.refundMeter final parent) := by
  rw [finishResumedOwnerBlocks, fuel_blocks_first_rejection _ fuel before later denied paid insufficient]
  simp [settlement]

open NativeVmSetup in
def initializationTrap : InitializationError → SorobanLean.Wasm.Trap
  | .dataBounds => .hostError 1 1
  | .elementBounds | .startFunction => .hostError 1 6

private def recoverNftSetupFailure (cost : Budget.Schedule) (reached : Budget.Meter)
    (parent : UInt64) (blocks : List FuelBlock) (trap : SorobanLean.Wasm.Trap) :
    Except PoolSupplyHost.SupplyError Unit × Budget.Meter :=
  match GuestCall.recoveryCode trap with
  | some ⟨2, 6⟩ =>
    let (error, final) := finishResumedOwnerBlocks cost reached blocks parent
    (.error error, final)
  | _ => (.error (.boundary trap), reached)

open NativeVmSetup in
/-- Initial allocations stay with the suspended Controller until the
child can open. A failed initializer resumes the existing recovery
path with that full refundable balance. -/
def nftPostLinkEntry (cost : Budget.Schedule) (parent : UInt64) (rest : List UInt64)
    (request : GrowthRequest) (setup : NativeControllerSupply.NftEntry)
    (initializers : InstanceInitialization) (blocks : List FuelBlock) : NativeControllerSupply.NftEntry :=
  nftGrowthEntry cost parent rest request setup fun reached owners =>
    match initializationError initializers with
    | none => (.ok (), reached)
    | some reason => recoverNftSetupFailure cost reached (frameBalance owners) blocks (initializationTrap reason)

open NativeVmSetup in
theorem nft_post_link_failure_refunds_parent_allocation (cost : Budget.Schedule)
    (parent allocated : UInt64) (rest : List UInt64)
    (request : GrowthRequest) (setup : NativeControllerSupply.NftEntry) (nft : GuestLedger.Context)
    (initializers : InstanceInitialization) (blocks : List FuelBlock) (reason : InitializationError)
    (before start reached : Budget.Meter)
    (loaded : (setup nft).run before = (.ok (), start))
    (grew : growFromNative cost start (parent :: rest) request.current request.desired request.maximum =
      .ok (.ok true, reached, allocated :: rest))
    (failed : initializationError initializers = some reason) :
    GuestCall.recoveryCode (initializationTrap reason) = some ⟨2, 6⟩ ∧
      (nftPostLinkEntry cost parent rest request setup initializers blocks nft).run before =
        let (error, final) := finishResumedOwnerBlocks cost reached blocks allocated
        (.error error, final) := by
  rw [extracted_growth_and_charge] at grew
  have billed := Result.ok_injective grew
  have recoverable : GuestCall.recoveryCode (initializationTrap reason) = some ⟨2, 6⟩ := by cases reason <;> rfl
  refine ⟨recoverable, ?_⟩
  simp only [ExceptT.run] at loaded
  simp [nftPostLinkEntry, nftGrowthEntry, ExceptT.run, ExceptT.mk, loaded, billed, failed,
    frameBalance, recoverNftSetupFailure, recoverable]

/-- Use the recoverable reply's resumed settlement as the owner
observation in the existing public Supply rollback theorem. -/
def resumeNftOwnerEntry (cost : Budget.Schedule) (parent : UInt64) (blocks : List FuelBlock)
    (enter : NativeControllerSupply.NftEntry) : NativeControllerSupply.NftEntry := fun nft =>
  ExceptT.mk fun start =>
    match (enter nft).run start with
    | (.error (.boundary trap), reached) => recoverNftSetupFailure cost reached parent blocks trap
    | outcome => outcome

theorem resumed_recoverable_owner_entry_error (cost : Budget.Schedule) (parent : UInt64) (blocks : List FuelBlock)
    (enter : NativeControllerSupply.NftEntry) (nft : GuestLedger.Context)
    (start reached : Budget.Meter) (trap : SorobanLean.Wasm.Trap)
    (denied : (enter nft).run start = (.error (.boundary trap), reached))
    (recoverable : GuestCall.recoveryCode trap = some ⟨2, 6⟩) :
    (resumeNftOwnerEntry cost parent blocks enter nft).run start =
      let (error, final) := finishResumedOwnerBlocks cost reached blocks parent
      (.error error, final) := by
  simp only [ExceptT.run] at denied
  simp only [resumeNftOwnerEntry, ExceptT.run, ExceptT.mk, denied, recoverNftSetupFailure, recoverable]

theorem nft_setup_fatal_failure_settles_parent (cost : Budget.Schedule)
    (parent : UInt64) (rest : List UInt64) (request : GrowthRequest)
    (before reached : Budget.Meter) (nft : GuestLedger.Context) (setup : NativeControllerSupply.NftEntry)
    (afterGrowth : Budget.Meter → List UInt64 → Except PoolSupplyHost.SupplyError Unit × Budget.Meter)
    (trap : SorobanLean.Wasm.Trap)
    (failed : (setup nft).run before = (.error (.boundary trap), reached))
    (fatal : GuestCall.recoveryCode trap = none) :
    (nftGrowthEntry cost parent rest request setup afterGrowth nft).run before =
      (.error (.boundary trap), NativeSupplyUnwind.unwindSuspendedImport cost reached parent) := by
  simp only [ExceptT.run] at failed
  simp [nftGrowthEntry, ExceptT.run, ExceptT.mk, failed, fatal]

/-- A setup budget failure reaches the same suspended Controller
settlement and refund as a limiter budget failure, before NFT frame push. -/
theorem nft_setup_budget_failure_settles_parent (cost : Budget.Schedule)
    (parent : UInt64) (rest : List UInt64) (request : GrowthRequest)
    (before reached : Budget.Meter) (nft : GuestLedger.Context) (setup : NativeControllerSupply.NftEntry)
    (afterGrowth : Budget.Meter → List UInt64 → Except PoolSupplyHost.SupplyError Unit × Budget.Meter)
    (failed : (setup nft).run before = (.error (.boundary (.hostError 7 5)), reached)) :
    GuestCall.recoveryCode (.hostError 7 5) = none ∧
      (nftGrowthEntry cost parent rest request setup afterGrowth nft).run before =
        (.error (.boundary (.hostError 7 5)), NativeSupplyUnwind.unwindSuspendedImport cost reached parent) := by
  exact ⟨rfl, nft_setup_fatal_failure_settles_parent cost parent rest request before reached nft setup afterGrowth _ failed rfl⟩

/-- On denial or a failed MemAlloc, the child never owns a refund. The
SDK entry observation propagates the native error with the reached
Controller's settlement and refund, ready for invocation rollback. -/
theorem nft_growth_failure_settles_parent (cost : Budget.Schedule)
    (parent : UInt64) (rest updated : List UInt64) (request : GrowthRequest)
    (before start reached : Budget.Meter) (nft : GuestLedger.Context) (setup : NativeControllerSupply.NftEntry)
    (afterGrowth : Budget.Meter → List UInt64 → Except PoolSupplyHost.SupplyError Unit × Budget.Meter)
    (loaded : (setup nft).run before = (.ok (), start))
    (failed : growFromNative cost start (parent :: rest) request.current request.desired request.maximum =
      .ok (.error .outOfBoundsGrowth, reached, updated)) :
    updated = parent :: rest ∧ GuestCall.recoveryCode (.hostError 7 5) = none ∧
      (nftGrowthEntry cost parent rest request setup afterGrowth nft).run before =
        (.error (.boundary (.hostError 7 5)), NativeSupplyUnwind.unwindSuspendedImport cost reached parent) := by
  rw [extracted_growth_and_charge] at failed
  have outcome := Result.ok_injective failed
  refine ⟨?_, rfl, ?_⟩
  · by_cases admitted :
        growthAllowed (growthBytes request.current request.desired) request.desired
          (remainingMemory start.normal.memory) request.maximum = true
    · rcases charged : Budget.bulkCharge cost start (1 : Budget.CostType) 1
        (some (growthBytes request.current request.desired)) with ⟨answer, next⟩
      cases answer with
      | error _ =>
        simpa [growthOutcome, admitted, charged] using (congrArg (fun result => result.2.2) outcome).symm
      | ok success =>
        cases success
        simp [growthOutcome, admitted, charged] at outcome
    · simpa [growthOutcome, admitted] using (congrArg (fun result => result.2.2) outcome).symm
  · simp only [ExceptT.run] at loaded
    simp only [nftGrowthEntry, ExceptT.run, ExceptT.mk, loaded]
    change (match growthOutcome cost start (parent :: rest)
        request.current request.desired request.maximum with
      | (.error .outOfBoundsGrowth, reached, _) =>
        (Except.error (PoolSupplyHost.SupplyError.boundary (.hostError 7 5)),
          NativeSupplyUnwind.unwindSuspendedImport cost reached parent)
      | (.ok _, reached, updated) => afterGrowth reached updated) = _
    rw [outcome]

/-- Continue a history only while the limiter succeeds. Use the reached
meter and stack as the next request's inputs. -/
def growAllFromNative (cost : Budget.Schedule) :
    List GrowthRequest → Budget.Meter → List UInt64 → Result (Option (Budget.Meter × List UInt64))
  | [], before, stack => .ok (some (before, stack))
  | request :: later, before, stack => do
    let result ← growFromNative cost before stack request.current request.desired request.maximum
    match result.1 with
    | .ok true => growAllFromNative cost later result.2.1 result.2.2
    | _ => .ok none

/-- A successful normal growth history supplies exactly the inputs to
the refundable frame-balance fold. The meter stays in normal mode. -/
theorem normal_growth_history_derives_allocations (cost : Budget.Schedule) (requests : List GrowthRequest)
    (before after : Budget.Meter) (stack updated : List UInt64)
    (normal : before.inShadowMode = false)
    (reached : growAllFromNative cost requests before stack = .ok (some (after, updated))) :
    updated = billAllocations cost stack (requests.map fun req => growthBytes req.current req.desired) ∧
      after.inShadowMode = false := by
  induction requests generalizing before stack with
  | nil =>
    simp [growAllFromNative] at reached
    obtain ⟨rfl, rfl⟩ := reached
    exact ⟨rfl, normal⟩
  | cons request later ih =>
    rw [growAllFromNative, extracted_growth_and_charge, growthOutcome] at reached
    by_cases admitted :
        growthAllowed (growthBytes request.current request.desired) request.desired
          (remainingMemory before.normal.memory) request.maximum = true
    · have stay := NativeSupplyBudget.normal_charge_stays_normal cost before (1 : Budget.CostType) 1
        (some (growthBytes request.current request.desired)) normal
      rcases charged : Budget.bulkCharge cost before (1 : Budget.CostType) 1
        (some (growthBytes request.current request.desired)) with ⟨answer, next⟩
      rw [charged] at stay
      cases answer with
      | error _ => simp [admitted, charged] at reached
      | ok success =>
        cases success
        simp [admitted, charged, normal] at reached
        obtain ⟨billed, mode⟩ := ih next
          (billAllocations cost stack [growthBytes request.current request.desired]) stay reached
        exact ⟨by simpa [billAllocations] using billed, mode⟩
    · simp [admitted] at reached

/-- On the reached borrow, reclaim hands off the saturated delta and
restores the parent balance from its pre-instantiation mark. -/
def reclaimFromNative (stack : List UInt64) (mark : UInt64) : Result (UInt64 × List UInt64) := do
  let (delta, top) ← NativeFrameMemory.Code.reclaim (stack.head?.map scalar) (scalar mark)
  .ok (word delta, top.toList.map word ++ stack.drop 1)

theorem extracted_reclaim_matches (stack : List UInt64) (mark : UInt64) :
    reclaimFromNative stack mark = .ok (reclaimMemory stack mark) := by
  cases stack with
  | nil => simp [reclaimFromNative, NativeFrameMemory.Code.reclaim, reclaimMemory, word]
  | cons balance rest =>
    simp [reclaimFromNative, NativeFrameMemory.Code.reclaim, reclaimMemory,
      scalar_saturating_sub, word_scalar, lift]

def billFromNative (cost : Budget.Schedule) (stack : List UInt64) (allocations : List UInt64) :
    Result (List UInt64) :=
  allocations.foldlM (fun frames bytes => attributeFromNative frames (linearMemoryCost cost bytes)) stack

theorem extracted_bill_matches (cost : Budget.Schedule) (stack : List UInt64) (allocations : List UInt64) :
    billFromNative cost stack allocations = .ok (billAllocations cost stack allocations) := by
  induction allocations generalizing stack with
  | nil => rfl
  | cons bytes later ih =>
    simp [billFromNative, billAllocations, List.foldlM_cons, extracted_attribute_matches]
    simpa [billFromNative, billAllocations, extracted_attribute_matches] using
      ih (attributeMemory stack (linearMemoryCost cost bytes))

def openFromNative (cost : Budget.Schedule) (stack : List UInt64) (opening : List UInt64) :
    Result (List UInt64) := do
  let billed ← billFromNative cost stack opening
  let (delta, caller) ← reclaimFromNative billed (frameBalance stack)
  .ok (delta :: caller)

theorem extracted_open_matches (cost : Budget.Schedule) (stack : List UInt64) (opening : List UInt64) :
    openFromNative cost stack opening = .ok (enterVm cost stack opening) := by
  simp only [openFromNative, extracted_bill_matches, bind_ok, extracted_reclaim_matches, enterVm]
  cases reclaimMemory (billAllocations cost stack opening) (frameBalance stack)
  rfl

/-- At a reached frame pop, compute the refund from the original growth
requests before and after the frame push and restore the caller stack. -/
theorem growth_requests_determine_pop
    (cost : Budget.Schedule) (caller : UInt64) (rest : List UInt64)
    (opening growth : List GrowthRequest) (before opened after : Budget.Meter)
    (billed parent updated : List UInt64) (initial : UInt64)
    (normal : before.inShadowMode = false)
    (instantiated : growAllFromNative cost opening before (caller :: rest) =
      .ok (some (opened, billed)))
    (pushed : reclaimFromNative billed caller = .ok (initial, parent))
    (executed : growAllFromNative cost growth opened (initial :: parent) =
      .ok (some (after, updated))) :
    let openingBytes := opening.map fun req => growthBytes req.current req.desired
    let growths := growth.map fun req => growthBytes req.current req.desired
    let booked := openingBytes.foldl (fun balance bytes =>
      Budget.satAdd balance (linearMemoryCost cost bytes)) caller
    let owned := growths.foldl (fun balance bytes =>
      Budget.satAdd balance (linearMemoryCost cost bytes)) (booked - min booked caller)
    popMemory updated = some (owned, caller :: rest) := by
  have ⟨openingBilled, normalOpened⟩ :=
    normal_growth_history_derives_allocations cost opening before opened (caller :: rest) billed
      normal instantiated
  have ⟨growthBilled, _⟩ :=
    normal_growth_history_derives_allocations cost growth opened after (initial :: parent) updated
      normalOpened executed
  rw [openingBilled, extracted_reclaim_matches] at pushed
  have entry := Result.ok_injective pushed
  have entered : enterVm cost (caller :: rest) (opening.map fun req =>
      growthBytes req.current req.desired) = initial :: parent := by
    simp only [enterVm, frameBalance, List.headD_cons, entry]
  rw [growthBilled, ← entered]
  exact pop_vm_refunds_opening_and_growth cost caller rest _ _

open NativeVmSetup in
def openInitializedNftFrame (mark : UInt64) (billed : List UInt64)
    (initializers : InstanceInitialization) :
    Result (Except InitializationError (List UInt64)) :=
  match initializationError initializers with
  | some error => .ok (.error error)
  | none => do
    let (opening, parent) ← reclaimFromNative billed mark
    .ok (.ok (opening :: parent))

open NativeVmSetup in
/-- Once initialization succeeds, reclaim the initial allocation and
leave the parent at its original mark before the first NFT instruction. -/
theorem initialized_nft_frame_owns_initial_growth (cost : Budget.Schedule)
    (caller : UInt64) (rest billed : List UInt64) (growth : List GrowthRequest)
    (before reached : Budget.Meter) (initializers : InstanceInitialization)
    (normal : before.inShadowMode = false)
    (grew : growAllFromNative cost growth before (caller :: rest) = .ok (some (reached, billed)))
    (initialized : initializationError initializers = none) :
    let bytes := growth.map fun req => growthBytes req.current req.desired
    openInitializedNftFrame caller billed initializers = .ok (.ok (enterVm cost (caller :: rest) bytes)) := by
  obtain ⟨attributed, _⟩ :=
    normal_growth_history_derives_allocations cost growth before reached (caller :: rest) billed normal grew
  simp only [openInitializedNftFrame, initialized, attributed, extracted_reclaim_matches, bind_ok,
    enterVm, frameBalance, List.headD_cons]
  cases reclaimMemory (billAllocations cost (caller :: rest)
    (growth.map fun req => growthBytes req.current req.desired)) caller
  rfl

/-- Settle the successful return before popping and refunding the actual
NFT frame. A settlement failure overrides the owner's returned value. -/
def returnInitializedNftOwner (cost : Budget.Schedule) (owner : α) (fuel : Budget.VmFuel)
    (reached : Budget.Meter) (frames : List UInt64) :
    Option (Except Budget.MeterError α × Budget.Meter × List UInt64) := do
  let (balance, parent) ← popMemory frames
  let (settled, charged, _) := Budget.settleWasmiFuel cost reached fuel
  return (settled.map fun _ => owner, PoolSupplyHost.refundMeter charged balance, parent)

/-- Successful storage operations supply the payload and renewed ledger
to the child exit settlement. Read failures keep their own error path. -/
def settleNftOwnerFromLedger (ctx : NativeControllerStorage.Context) (store : GuestLedger.Store)
    (id : U32) (start : Budget.Meter) (exitFuel : Budget.VmFuel) (frames : List UInt64) :
    Option (Except Budget.MeterError (StellarAsset.Address × GuestLedger.Store) × Budget.Meter × List UInt64) :=
  match runNftOwnerFromLedger ctx store id start with
  | (.error _, _) => none
  | (.ok observed, reached) => returnInitializedNftOwner ctx.costs observed exitFuel reached frames

theorem settled_nft_owner_refunds_after_ledger_renewal
    (ctx : NativeControllerStorage.Context) (store after : GuestLedger.Store) (id : U32)
    (start reached charged final : Budget.Meter) (raw : RuntimeVal) (owner : StellarAsset.Address)
    (cache renewedCache : NativeSupplyStorage.PoolDecodedCache)
    (exitFuel : Budget.VmFuel) (balance : UInt64) (parent : List UInt64)
    (read : NativeControllerStorage.runStorageRead ctx store (nftOwnerKey id) (fun _ => none) start =
      (.ok (some raw, cache), reached))
    (decoded : StellarAsset.address raw = .ok owner)
    (renewed : NativeControllerStorage.runStorageRenewalAt ctx store (nftOwnerKey id)
      nftOwnerTtlThreshold nftOwnerTtlWindow cache reached = (.ok (after, renewedCache), charged))
    (settled : Budget.settleWasmiFuel ctx.costs charged exitFuel = (.ok (), final, {})) :
    settleNftOwnerFromLedger ctx store id start exitFuel (balance :: parent) =
      some (.ok (owner, after), PoolSupplyHost.refundMeter final balance, parent) := by
  rw [settleNftOwnerFromLedger, nft_owner_returns_decoded_ledger_address ctx store after id
    start reached charged raw owner cache renewedCache read decoded renewed]
  simp [returnInitializedNftOwner, popMemory, settled, Except.map]

open NativeVmSetup in
theorem initialized_nft_returns_owner_and_refunds_its_growth (cost : Budget.Schedule)
    (caller : UInt64) (rest billed : List UInt64) (opening growth : List GrowthRequest)
    (before opened reached charged : Budget.Meter) (initializers : InstanceInitialization)
    (owner : RuntimeVal) (fuel : Budget.VmFuel)
    (normal : before.inShadowMode = false)
    (instantiated : growAllFromNative cost opening before (caller :: rest) = .ok (some (opened, billed)))
    (initialized : initializationError initializers = none)
    (settled : Budget.settleWasmiFuel cost reached fuel = (.ok (), charged, {})) :
    let bytes := fun requests : List GrowthRequest => requests.map fun req => growthBytes req.current req.desired
    let openingBilled := (bytes opening).foldl (fun balance bytes =>
      Budget.satAdd balance (linearMemoryCost cost bytes)) caller
    let refund := (bytes growth).foldl (fun balance bytes =>
      Budget.satAdd balance (linearMemoryCost cost bytes)) (openingBilled - min openingBilled caller)
    (do
      let openedFrame ← openInitializedNftFrame caller billed initializers
      .ok (openedFrame.map fun frames =>
        returnInitializedNftOwner cost owner fuel reached (billAllocations cost frames (bytes growth)))) =
      .ok (.ok (some (.ok owner, PoolSupplyHost.refundMeter charged refund, caller :: rest))) := by
  dsimp only
  rw [initialized_nft_frame_owns_initial_growth cost caller rest billed opening before opened initializers
    normal instantiated initialized]
  simp [Except.map, returnInitializedNftOwner, pop_vm_refunds_opening_and_growth, settled]

/-- On either reached pop path, native suppresses the call into Budget at
zero and otherwise passes the balance of the popped frame verbatim. -/
theorem extracted_pop_refund_matches (balance : UInt64) :
    NativeFrameMemory.Code.pop_refund (scalar balance) =
      .ok (if balance = 0 then none else some (scalar balance)) := by
  by_cases zero : balance = 0
  · subst balance
    rfl
  · have nonzero : scalar balance ≠ 0#u64 := by
      intro equality
      exact zero (congrArg word equality)
    simp [NativeFrameMemory.Code.pop_refund, zero, nonzero]

/-- Link the derived balance at a reached pop to the extracted Budget
refund. The unchanged value at zero is the projection of skipping it. -/
theorem extracted_frame_refund_updates_meter (before : BudgetImpl) (balance : UInt64) :
    ∃ updated,
      (do
        let amount ← NativeFrameMemory.Code.pop_refund (scalar balance)
        match amount with
        | none => .ok before.mem_bytes
        | some value => NativeBudget.Code.budget.native_budget_refund before.mem_bytes value) = .ok updated ∧
      meter { before with mem_bytes := updated } = PoolSupplyHost.refundMeter (meter before) balance := by
  rw [extracted_pop_refund_matches]
  by_cases zero : balance = 0
  · subst balance
    refine ⟨before.mem_bytes, by simp, ?_⟩
    have minimum (x : UInt64) : min x 0 = 0 := by
      rw [UInt64.min_def]
      split
      · apply UInt64.toNat_inj.mp
        have h := UInt64.le_iff_toNat_le.mp (by assumption : x ≤ 0)
        rw [UInt64.toNat_zero] at h ⊢
        omega
      · rfl
    simp only [PoolSupplyHost.refundMeter, PoolSupplyHost.refundMemory, minimum, UInt64.sub_zero]
  · obtain ⟨memory, refunded, projected⟩ :=
      NativeSupplyBudget.native_refund_matches_supply_meter before (scalar balance)
    change meter { before with mem_bytes := memory } =
      PoolSupplyHost.refundMeter (meter before) (word (scalar balance)) at projected
    exact ⟨memory, by simp [zero, refunded], by simpa only [word_scalar] using projected⟩

def reachedBalancesFromNative (cost : Budget.Schedule) (rootMemory : UInt64)
    (frames : List VmAllocations) : Result (List UInt64) :=
  Aeneas.Std.bind (frames.foldlM (fun stack (vm : VmAllocations) => do
    let opened ← openFromNative cost stack vm.openingAllocations
    billFromNative cost opened vm.laterAllocations) [rootMemory]) fun stack =>
      .ok (stack.take frames.length)

/-- Derive the frame balances in pop order from the reached allocation
history using the generated Protocol 28 balance updates. -/
theorem extracted_vm_histories_match (cost : Budget.Schedule) (rootMemory : UInt64)
    (frames : List VmAllocations) :
    reachedBalancesFromNative cost rootMemory frames = .ok (reachedVmBalances cost rootMemory frames) := by
  have step (stack : List UInt64) (frames : List VmAllocations) :
      frames.foldlM (fun stack (vm : VmAllocations) => do
        let opened ← openFromNative cost stack vm.openingAllocations
        billFromNative cost opened vm.laterAllocations) stack =
      .ok (frames.foldl (fun stack vm =>
        billAllocations cost (enterVm cost stack vm.openingAllocations) vm.laterAllocations) stack) := by
    induction frames generalizing stack with
    | nil => rfl
    | cons vm later ih =>
      simp [List.foldlM_cons, extracted_open_matches, extracted_bill_matches]
      simpa [extracted_open_matches, extracted_bill_matches] using
        ih (billAllocations cost (enterVm cost stack vm.openingAllocations) vm.laterAllocations)
  have projected := congrArg (fun result : Result (List UInt64) =>
    Aeneas.Std.bind result (fun stack => .ok (stack.take frames.length))) (step [rootMemory] frames)
  rw [bind_ok] at projected
  exact projected

open NativeControllerSupply NativeStorageProtocol28.NativeStorageHas NativeSupplyUnwind in
/-- Use the extracted frame updates to supply both refund amounts of
the existing-account NFT CPU cut, preserving its rollback and error. -/
theorem sdk_nft_cpu_cut_uses_extracted_frame_balances
    {prepare : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry)}
    (rootMemory : UInt64) (controllerVm nftVm : VmAllocations)
    (rolledBack : transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
      readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true) =
        (.error (.boundary (.hostError 7 5)), before, reached))
    (normal : reached.inShadowMode = false)
    (shape : (reached.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (exhausted : reached.normal.cpu.limit < reached.normal.cpu.consumed) :
    ∃ nftRefund controllerRefund,
      reachedBalancesFromNative pool.costs rootMemory [controllerVm, nftVm] = .ok [nftRefund, controllerRefund] ∧
      let afterNft := unwindSuspendedImport pool.costs reached nftRefund
      let finished := unwindSuspendedImport pool.costs afterNft controllerRefund
      let invocation := transactSdkPublicAfterStorageAdmission controller pool env tokenAt nftAt call minimumTemporaryTtl
        readPause readFlash before prepare start (ownerGate := ownerGate) (deriveControllerCache := true)
      (invocation.1, invocation.2.1, finished) = (.error (.boundary (.hostError 7 5)), before, finished) ∧
      finished.normal.memory = PoolSupplyHost.refundMemory
        (PoolSupplyHost.refundMemory reached.normal.memory nftRefund) controllerRefund ∧
      finished.normal.cpu = reached.normal.cpu.charge 0 := by
  obtain ⟨error, refunds, _, _, _, _, memory, cpu, _⟩ :=
    sdk_supply_nft_cpu_cut_unwinds_child_then_caller rootMemory controllerVm nftVm rolledBack normal shape exhausted
  refine ⟨_, _, ?_, error, memory, cpu⟩
  rw [extracted_vm_histories_match]
  exact congrArg Result.ok refunds

end LendingVerification.NativeSupplyFrameMemorySource
