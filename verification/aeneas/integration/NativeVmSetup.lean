import SorobanLean.Host.BudgetDispatch
import SorobanLean.Host.ScValDecode

namespace LendingVerification.NativeVmSetup

open SorobanLean.Host

/-- Protocol 28's refined cost inputs from the selected contract-code row,
in XDR field order. The counts describe the code without inspecting bytes. -/
structure CodeCounts where
  instructions : UInt64
  functions : UInt64
  globals : UInt64
  tableEntries : UInt64
  types : UInt64
  dataSegments : UInt64
  elemSegments : UInt64
  imports : UInt64
  exports : UInt64
  dataSegmentBytes : UInt64
  deriving BEq

inductive CodeCosts where
  | v0 (bytes : UInt64)
  | v1 (counts : CodeCounts)
  deriving BEq

structure CodeRow where
  hash : ByteArray
  bytes : UInt64
  costs : CodeCosts

open ScValDecode (Reader readU32 takeBytes readToEnd) in
private def readCodeRow : Reader CodeRow := do
  let _ ← readU32
  unless (← readU32) = 7 do throw .unsupportedType
  let counts ← match ← readU32 with
    | 0 => pure none
    | 1 =>
      unless (← readU32) = 0 ∧ (← readU32) = 0 do throw .invalidInput
      let word := UInt64.ofNat <$> readU32
      pure (some ⟨← word, ← word, ← word, ← word, ← word, ← word, ← word, ← word, ← word, ← word⟩)
    | _ => throw .invalidInput
  let hash ← takeBytes 32
  let size ← readU32
  -- The payload is opaque to this proof. Consume only its extent and XDR padding.
  let _ ← takeBytes size
  let padding ← takeBytes ((4 - size % 4) % 4)
  unless padding.data.all (· == 0) do throw .invalidInput
  match ← readU32 with
  | 0 => pure ()
  | 1 =>
    match ← readU32 with
    | 0 => pure ()
    | 1 =>
      unless (← readU32) = 0 do throw .invalidInput
      let _ ← takeBytes 32
      pure ()
    | _ => throw .invalidInput
    unless (← readU32) = 0 do throw .invalidInput
  | _ => throw .invalidInput
  let bytes := UInt64.ofNat size
  return ⟨hash, bytes, counts.elim (.v0 bytes) CodeCosts.v1⟩

def decodeCodeRow (bytes : ByteArray) : Except ScValDecode.Error CodeRow :=
  ScValDecode.readToEnd readCodeRow bytes

abbrev Charge := Budget.CostType × Option UInt64

/-- Both instance and code keys clone a 32-byte identifier and allocate a ledger key. -/
def executableKeyCharges : List Charge := [(2, some 32), (1, some 152)]

/-- One typed owner_of argument in the native Vec<Val>. -/
def ownerVmArgsCharges : List Charge := [(2, some 24), (1, some 8), (2, some 8)]

/-- The native loader clones BytesM, followed by refined inputs for V1. -/
def codeCloneCharges (row : CodeRow) : List Charge :=
  ([(2, some 24), (1, some row.bytes), (2, some row.bytes)] : List Charge) ++
    match row.costs with
    | .v0 _ => []
    | .v1 _ => [(2, some 40)]

def parsingCharges : CodeCosts → List Charge
  | .v0 bytes => [(11, some bytes)]
  | .v1 c => [(23, some c.instructions), (24, some c.functions), (25, some c.globals),
      (26, some c.tableEntries), (27, some c.types), (28, some c.dataSegments),
      (29, some c.elemSegments), (30, some c.imports), (31, some c.exports),
      (32, some c.dataSegmentBytes)]

def instantiationCharges : CodeCosts → List Charge
  | .v0 bytes => [(12, some bytes)]
  | .v1 c => [(33, none), (34, some c.functions), (35, some c.globals),
      (36, some c.tableEntries), (37, none), (38, some c.dataSegments),
      (39, some c.elemSegments), (40, some c.imports), (41, some c.exports),
      (42, some c.dataSegmentBytes)]

structure FunctionAbi where
  arity : Nat
  i64Parameters : Bool
  singleI64Result : Bool
  deriving BEq

/-- Typed imports from the parser. Names are UTF-8 bytes so the filter
uses the same byte lengths as Rust's `str::len`. -/
structure ImportDecl where
  isFunction : Bool
  moduleName : ByteArray
  functionName : ByteArray
  abi : Option FunctionAbi := none
  deriving BEq

def importSymbolEligible (isFunction : Bool) (moduleBytes functionBytes : Nat) : Bool :=
  isFunction && moduleBytes < 10 && functionBytes < 10

def importSymbols (imports : List ImportDecl) : List (ByteArray × ByteArray) :=
  ((imports.filter fun entry =>
    importSymbolEligible entry.isFunction entry.moduleName.size entry.functionName.size).map
      fun entry => (entry.moduleName, entry.functionName)).eraseDups

def importSymbolChargesForCount (count : UInt64) : List Charge :=
  let bytes := UInt64.ofNat (min (count.toNat * 40) (2^64 - 1))
  [(2, some 24), (1, some bytes), (2, some bytes)]

def importSymbolCharges (imports : List ImportDecl) : List Charge :=
  importSymbolChargesForCount (UInt64.ofNat (importSymbols imports).length)

structure ProtocolBound where
  symbol : ByteArray × ByteArray
  minimum : Option UInt32
  maximum : Option UInt32
  deriving BEq

inductive ProtocolRejection where
  | tooEarly | tooLate
  deriving BEq, DecidableEq, Repr

def protocolRejection (contract ledger : UInt32) (minimum maximum : Option UInt32) :
    Option ProtocolRejection :=
  if minimum.any (fun bound => contract < bound || ledger < bound) then some .tooEarly
  else if maximum.any (fun bound => contract > bound || ledger > bound) then some .tooLate
  else none

/-- The pinned Host macro input in registration order. Each function
row contains its export name, arity, minimum and maximum protocol. -/
private def hostAbiModules : List (String × List (String × Nat × Option UInt32 × Option UInt32)) :=
  -- BEGIN PINNED HOST ABI
  [ ("x",
      [("_", 4, none, none), ("0", 2, none, none), ("1", 2, none, none), ("2", 0, none, none),
       ("3", 0, none, none), ("4", 0, none, none), ("5", 1, none, none), ("6", 0, none, none),
       ("7", 0, none, none), ("8", 0, none, none)]),
    ("i",
      [("_", 1, none, none), ("0", 1, none, none), ("1", 1, none, none), ("2", 1, none, none),
       ("3", 2, none, none), ("4", 1, none, none), ("5", 1, none, none), ("6", 2, none, none),
       ("7", 1, none, none), ("8", 1, none, none), ("9", 4, none, none), ("a", 1, none, none),
       ("b", 1, none, none), ("c", 1, none, none), ("d", 1, none, none), ("e", 1, none, none),
       ("f", 1, none, none), ("g", 4, none, none), ("h", 1, none, none), ("i", 1, none, none),
       ("j", 1, none, none), ("k", 1, none, none), ("l", 1, none, none), ("m", 1, none, none),
       ("n", 2, none, none), ("o", 2, none, none), ("p", 2, none, none), ("q", 2, none, none),
       ("r", 2, none, none), ("s", 2, none, none), ("t", 2, none, none), ("u", 2, none, none),
       ("v", 2, none, none), ("w", 2, none, none), ("x", 2, none, none), ("y", 2, none, none),
       ("z", 2, none, none), ("A", 2, none, none), ("B", 2, none, none), ("C", 2, none, none),
       ("D", 1, none, none), ("E", 1, none, none), ("F", 1, none, none), ("G", 1, none, none),
       ("H", 2, some 26, none), ("I", 2, some 26, none), ("J", 2, some 26, none), ("K", 2, some 26, none),
       ("L", 2, some 26, none), ("M", 2, some 26, none), ("N", 2, some 26, none), ("O", 2, some 26, none)]),
    ("m",
      [("_", 0, none, none), ("0", 3, none, none), ("1", 2, none, none), ("2", 2, none, none),
       ("3", 1, none, none), ("4", 2, none, none), ("5", 2, none, none), ("6", 2, none, none),
       ("7", 1, none, none), ("8", 1, none, none), ("9", 3, none, none), ("a", 4, none, none),
       ("b", 3, some 28, none), ("c", 4, some 28, none)]),
    ("v",
      [("_", 0, none, none), ("0", 3, none, none), ("1", 2, none, none), ("2", 2, none, none),
       ("3", 1, none, none), ("4", 2, none, none), ("5", 1, none, none), ("6", 2, none, none),
       ("7", 1, none, none), ("8", 1, none, none), ("9", 1, none, none), ("a", 3, none, none),
       ("b", 2, none, none), ("c", 3, none, none), ("d", 2, none, none), ("e", 2, none, none),
       ("f", 2, none, none), ("g", 2, none, none), ("h", 3, none, none)]),
    ("l",
      [("_", 3, none, none), ("0", 2, none, none), ("1", 2, none, none), ("2", 2, none, none),
       ("3", 3, none, none), ("4", 1, none, none), ("5", 1, none, none), ("6", 1, none, none),
       ("7", 4, none, none), ("8", 2, none, none), ("9", 3, none, none), ("a", 2, none, none),
       ("b", 1, none, none), ("c", 3, some 21, none), ("d", 3, some 21, none), ("e", 4, some 22, none),
       ("f", 5, some 26, none), ("g", 5, some 26, none), ("h", 1, some 28, none), ("i", 5, some 28, none),
       ("j", 2, some 28, none)]),
    ("d",
      [("_", 3, none, none), ("0", 3, none, none)]),
    ("b",
      [("_", 1, none, none), ("0", 1, none, none), ("1", 4, none, none), ("2", 4, none, none),
       ("3", 2, none, none), ("4", 0, none, none), ("5", 3, none, none), ("6", 2, none, none),
       ("7", 2, none, none), ("8", 1, none, none), ("9", 2, none, none), ("a", 1, none, none),
       ("b", 1, none, none), ("c", 1, none, none), ("d", 3, none, none), ("e", 2, none, none),
       ("f", 3, none, none), ("g", 4, none, none), ("h", 4, none, none), ("i", 2, none, none),
       ("j", 2, none, none), ("k", 1, none, none), ("l", 1, none, none), ("m", 3, none, none),
       ("n", 1, some 23, none), ("o", 1, some 23, none)]),
    ("c",
      [("_", 1, none, none), ("0", 3, none, none), ("1", 1, none, none), ("2", 3, none, none),
       ("3", 3, some 21, none), ("4", 1, some 22, none), ("5", 2, some 22, none), ("6", 2, some 22, none),
       ("7", 2, some 22, none), ("8", 1, some 22, none), ("9", 2, some 22, none), ("a", 1, some 22, none),
       ("b", 2, some 22, none), ("c", 2, some 22, none), ("d", 2, some 22, none), ("e", 1, some 22, none),
       ("f", 2, some 22, none), ("g", 2, some 22, none), ("h", 2, some 22, none), ("i", 2, some 22, none),
       ("j", 2, some 22, none), ("k", 2, some 22, none), ("l", 1, some 22, none), ("m", 2, some 25, none),
       ("n", 2, some 25, none), ("o", 2, some 25, none), ("p", 8, some 25, none), ("q", 8, some 25, none),
       ("r", 2, some 26, none), ("s", 2, some 26, none), ("t", 2, some 26, none), ("u", 2, some 26, none),
       ("v", 2, some 26, none), ("w", 1, some 26, none), ("x", 1, some 26, none), ("y", 1, some 26, none),
       ("z", 1, some 26, none)]),
    ("a",
      [("_", 2, none, none), ("0", 1, none, none), ("1", 1, none, none), ("2", 1, none, none),
       ("3", 1, none, none), ("4", 1, some 23, none), ("5", 1, some 23, none), ("6", 1, some 23, none),
       ("7", 1, some 26, none), ("8", 1, some 26, none), ("9", 0, some 27, none), ("a", 1, some 27, none)]),
    ("t",
      [("_", 0, none, none), ("0", 0, some 19, some 19)]),
    ("p",
      [("_", 1, none, none), ("0", 1, none, none), ("1", 2, none, none), ("2", 1, none, none)]) ]
  -- END PINNED HOST ABI

structure HostImport where
  symbol : ByteArray × ByteArray
  arity : Nat
  minimum : Option UInt32
  maximum : Option UInt32

def hostImportAbi : List HostImport :=
  hostAbiModules.flatMap fun (mod, exports) =>
    exports.map fun (label, arity, minimum, maximum) => ⟨(mod.toUTF8, label.toUTF8), arity, minimum, maximum⟩

def hostProtocolBounds : List ProtocolBound :=
  (hostImportAbi.filter fun row => row.minimum.isSome || row.maximum.isSome).map
    fun row => ⟨row.symbol, row.minimum, row.maximum⟩

def checkImportProtocolAt (contract ledger : UInt32) (symbols : List (ByteArray × ByteArray))
    (row : ProtocolBound) : Option ProtocolRejection :=
  if symbols.contains row.symbol then protocolRejection contract ledger row.minimum row.maximum
  else none

theorem unbounded_imports_do_not_change_protocol_decision
    (contract ledger : UInt32) (symbols : List (ByteArray × ByteArray)) (host : List ProtocolBound) :
    (host.filter fun row => row.minimum.isSome || row.maximum.isSome).findSome?
        (checkImportProtocolAt contract ledger symbols) =
      host.findSome? (checkImportProtocolAt contract ledger symbols) := by
  induction host with
  | nil => rfl
  | cons row later ih =>
    rcases row with ⟨symbol, minimum, maximum⟩
    cases minimum <;> cases maximum <;>
      simp [List.findSome?, ih, checkImportProtocolAt, protocolRejection]

def checkHostImportProtocol (contract ledger : UInt32) (symbols : List (ByteArray × ByteArray)) :
    Option ProtocolRejection :=
  hostProtocolBounds.findSome? (checkImportProtocolAt contract ledger symbols)

inductive ImportLinkError where
  | missingDefinition | invalidType | signatureMismatch
  deriving BEq, Repr

def registeredImports (symbols : List (ByteArray × ByteArray)) : List HostImport :=
  hostImportAbi.filter fun row => symbols.contains row.symbol

set_option maxRecDepth 8192 in
set_option maxHeartbeats 3000000 in
theorem registered_import_symbols_unique (symbols : List (ByteArray × ByteArray)) :
    ((registeredImports symbols).map HostImport.symbol).Nodup := by
  have unique : (hostImportAbi.map HostImport.symbol).Nodup := by decide
  have selected : (registeredImports symbols).Sublist hostImportAbi := List.filter_sublist
  exact (selected.map HostImport.symbol).nodup unique

def importLinkErrorAt (isRegistered isFunction abiMatches : Bool) : Option ImportLinkError :=
  if !isRegistered then some .missingDefinition
  else if !isFunction then some .invalidType
  else if !abiMatches then some .signatureMismatch
  else none

def importLinkError (imports : List ImportDecl) : Option ImportLinkError :=
  let registered := registeredImports (importSymbols imports)
  imports.findSome? fun input =>
    let abi := registered.find? (fun row => row.symbol == (input.moduleName, input.functionName))
    importLinkErrorAt abi.isSome input.isFunction
      (abi.any fun row => input.abi == some ⟨row.arity, true, true⟩)

structure ExportArity where
  parameters : UInt64
  results : UInt64

inductive ExportLimitError where
  | results | parameters
  deriving BEq

def exportLimitError (signature : ExportArity) : Option ExportLimitError :=
  if signature.results > 32 then some .results
  else if signature.parameters > 32 then some .parameters
  else none

structure InterfaceVersion where
  protocol : UInt32
  preRelease : UInt32

inductive InterfaceMetadata where
  | missingSection | missingEntry | xdrLimit | invalidXdr
  | decoded (version : InterfaceVersion)

inductive InterfaceVersionError where
  | ledgerAhead | oldPreRelease | currentPreRelease | contractAhead
  deriving BEq

/-- Production (non-`next`) Host interface policy. The ledger may be
older than the Host. An old contract must have a finalized interface. -/
def interfaceVersionError (host : InterfaceVersion) (ledger : UInt32) (contract : InterfaceVersion) :
    Option InterfaceVersionError :=
  if ledger ≤ host.protocol then
    if contract.protocol < ledger then
      if contract.preRelease ≠ 0 then some .oldPreRelease else none
    else if contract.protocol = ledger then
      if host.preRelease ≠ contract.preRelease then some .currentPreRelease else none
    else some .contractAhead
  else some .ledgerAhead

def productionInterface : InterfaceVersion := ⟨28, 0⟩

structure ParsedModule where
  functionExports : List ExportArity
  metadata : InterfaceMetadata
  imports : List ImportDecl

inductive ModuleAdmissionError where
  | exportLimit (reason : ExportLimitError)
  | missingSection | missingEntry | xdrLimit | invalidXdr
  | interfaceVersion (reason : InterfaceVersionError)
  deriving BEq

def admitParsedModule (ledger : UInt32) (parsed : ParsedModule) :
    Except ModuleAdmissionError UInt32 := do
  if let some error := parsed.functionExports.findSome? exportLimitError then
    throw (.exportLimit error)
  match parsed.metadata with
  | .missingSection => throw .missingSection
  | .missingEntry => throw .missingEntry
  | .xdrLimit => throw .xdrLimit
  | .invalidXdr => throw .invalidXdr
  | .decoded version =>
    match interfaceVersionError productionInterface ledger version with
    | none => pure version.protocol
    | some error => throw (.interfaceVersion error)

structure InitializationRange where
  offset : UInt64
  length : UInt64
  capacity : UInt64

def initializationEnd (bounds : InitializationRange) : Option UInt64 :=
  let endOffset := bounds.offset.toNat + bounds.length.toNat
  if endOffset < 2 ^ 64 then some (UInt64.ofNat endOffset) else none

def initializationFits (bounds : InitializationRange) : Bool :=
  (initializationEnd bounds).any (· ≤ bounds.capacity)

/-- Evaluated active segments and the optional start function from the
typed Wasmi instance. Passive segments do not write into the instance. -/
structure InstanceInitialization where
  elements : List InitializationRange
  dataSegments : List InitializationRange
  startFunction : Option UInt32

inductive InitializationError where
  | elementBounds | dataBounds | startFunction
  deriving BEq

def initializationError (initializers : InstanceInitialization) : Option InitializationError :=
  if initializers.elements.any (!initializationFits ·) then some .elementBounds
  else if initializers.dataSegments.any (!initializationFits ·) then some .dataBounds
  else if initializers.startFunction.isSome then some .startFunction
  else none

/-- Charge in method order and keep the reached meter at the first rejection. -/
def runCharges (cost : Budget.Schedule) :
    List Charge → Budget.Meter → Except Budget.MeterError Unit × Budget.Meter
  | [], meter => (.ok (), meter)
  | (kind, input) :: later, meter =>
    let charged := Budget.bulkCharge cost meter kind 1 input
    match charged.1 with
    | .error error => (.error error, charged.2)
    | .ok () => runCharges cost later charged.2

theorem runCharges_append (cost : Budget.Schedule) (first later : List Charge) (start : Budget.Meter) :
    runCharges cost (first ++ later) start =
      let reached := runCharges cost first start
      match reached.1 with
      | .error error => (.error error, reached.2)
      | .ok () => runCharges cost later reached.2 := by
  induction first generalizing start with
  | nil => rfl
  | cons charge first ih =>
    obtain ⟨kind, input⟩ := charge
    cases checked : (Budget.bulkCharge cost start kind 1 input).1 with
    | error err => simp [runCharges, checked]
    | ok done =>
      cases done
      simp only [List.cons_append, runCharges, checked]
      exact ih _

end LendingVerification.NativeVmSetup
