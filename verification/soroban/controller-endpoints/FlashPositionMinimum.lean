import ContractError

namespace LendingStrategy.FlashPositionMinimum

open SorobanLean.Wasm
open SorobanLean LendingSupply

private abbrev Word := BitVec 64

private def flashPositionIndex : Nat := 373

private def flashPositionType : FuncType :=
  ⟨Array.replicate 10 .i64, some .i64⟩

private inductive Arm where
  | block
  | loop
  | yes

/-- One step of the f373 structured instruction path. Return the entered body
and its actual following instructions in the parent. -/
private def descend (code : List Instr) (hop : Nat × Arm) :
    Option (List Instr × List Instr) :=
  match code.drop hop.1, hop.2 with
  | .block none body :: rest, .block => some (body, rest)
  | .loop none body :: rest, .loop => some (body, rest)
  | .ite none yes _ :: rest, .yes => some (yes, rest)
  | _, _ => none

private def collateralPath : List (Nat × Arm) :=
  [(11, .block), (0, .block), (0, .block), (0, .block), (0, .block), (0, .block),
    (109, .yes), (6, .yes), (9, .yes), (7, .yes), (44, .yes), (21, .block),
    (25, .yes), (16, .block), (85, .yes), (9, .yes), (21, .yes),
    (82, .block), (0, .loop), (3, .yes), (0, .block), (30, .loop),
    (0, .block), (13, .block), (4, .yes)]

/-- The compiler's collateral loop and the continuations of its two branches. -/
structure Site where
  leg : List Instr
  accepted : List Instr
  rejected : List Instr

private def walk (code : List Instr) (path : List (Nat × Arm))
    (parents : List (Arm × List Instr)) : Option Site := do
  match path with
  | [] =>
    let some (.block, accepted) := parents[1]? | none
    let some (.block, rejected) := parents[21]? | none
    pure ⟨code, accepted, rejected⟩
  | hop :: tail =>
    let (body, rest) ← descend code hop
    walk body tail ((hop.2, rest) :: parents)

def collateralSite (wasm : Module) : Option Site := do
  guard (wasm.imports.size ≤ flashPositionIndex)
  let body ← wasm.functions[flashPositionIndex - wasm.imports.size]?
  walk body.body collateralPath []

private def minimumRead : List Instr :=
  [.localGet 10, .memory (.load .i64 8 false 3 552), .localSet 20,
    .localGet 10, .memory (.load .i64 8 false 3 544), .localSet 2]

private def measurementCall : List Instr :=
  [.localGet 11, .localGet 8, .localGet 5,
    .localGet 10, .memory (.load .i64 8 false 3 192),
    .localGet 10, .memory (.load .i64 8 false 3 200), .call 180]

private def compareLimbs : List Instr :=
  [.localGet 10, .memory (.load .i64 8 false 3 176), .localTee 21,
    .localGet 2, .numeric (.rel .i64 .ltU),
    .localGet 10, .memory (.load .i64 8 false 3 184), .localTee 2,
    .localGet 20, .numeric (.rel .i64 .ltS),
    .localGet 2, .localGet 20, .numeric (.rel .i64 .eq), .select, .numeric (.eqz .i32)]

def guardCode : List Instr := compareLimbs ++ [.brIf 1, .br 21]

def positiveReceiptPrefix : List Instr :=
  [.localGet 21, .const (.i64 0), .numeric (.rel .i64 .ne),
    .localGet 2, .const (.i64 0), .numeric (.rel .i64 .gtS),
    .localGet 2, .numeric (.eqz .i64), .select, .numeric (.eqz .i32), .brIf 1]

private def collateralError : List Instr :=
  ContractError.rejectCode ContractError.controllerSite 18832 504

private def legChecked (site : Site) : Bool :=
  ReceiptSubtraction.checksPrefix minimumRead site.leg &&
  let compared := measurementCall ++ compareLimbs ++ [.brIf 1]
  (ReceiptSubtraction.checksPrefix compared (site.leg.drop 27) &&
    match (site.leg.drop 27).drop compared.length with
    | [.br 21] => true
    | _ => false)

def checked (wasm : Module) : Bool :=
  ContractError.failWrapperChecked ContractError.controllerSite wasm &&
  (decide ((VM.functionType wasm flashPositionIndex).toOption = some flashPositionType ∧
      wasm.exports.any (fun item => item.name == "flash_position" &&
        item.kind == .func && item.index == flashPositionIndex) = true) &&
    (collateralSite wasm).any fun site =>
      legChecked site &&
      (ReceiptSubtraction.checksPrefix positiveReceiptPrefix site.accepted &&
        ContractError.rejectCodeChecked ContractError.controllerSite 18832 504 site.rejected))

/-- Exposes the actual limb-comparison body and both checked continuations.
The path verifies the void block targets at branch depths one and twenty-one. -/
theorem checked_collateral_site {wasm : Module} {site : Site}
    (accepted : checked wasm = true) (found : collateralSite wasm = some site) :
    site.leg.drop 27 = measurementCall ++ guardCode ∧
      (∃ rest, site.accepted = positiveReceiptPrefix ++ rest) ∧
      site.rejected = collateralError := by
  obtain ⟨_, details⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨_, fromSite⟩ := Bool.and_eq_true_iff.mp details
  rw [found, Option.any_some] at fromSite
  obtain ⟨leg, tails⟩ := Bool.and_eq_true_iff.mp fromSite
  obtain ⟨next, failure⟩ := Bool.and_eq_true_iff.mp tails
  obtain ⟨_, legTail⟩ := Bool.and_eq_true_iff.mp leg
  obtain ⟨compares, branchCheck⟩ := Bool.and_eq_true_iff.mp legTail
  obtain ⟨rest, splitCode⟩ := ReceiptSubtraction.checked_has_prefix compares
  rw [splitCode, List.drop_left] at branchCheck
  have actualBranch : rest = [.br 21] := by
    split at branchCheck <;> first | rfl | contradiction
  exact ⟨by simpa [actualBranch, guardCode, List.append_assoc] using splitCode,
    ReceiptSubtraction.checked_has_prefix next, ContractError.checked_reject_code failure⟩

private def minFlag (deltaHi deltaLo minHi minLo : Word) : BitVec 32 :=
  Integer.evalEqz (if Integer.evalRel .eq deltaHi minHi = 0
    then Integer.evalRel .ltS deltaHi minHi else Integer.evalRel .ltU deltaLo minLo)

private theorem lex_strict (deltaHi deltaLo minHi minLo : Word) :
    (if deltaHi = minHi then deltaLo.ult minLo else deltaHi.slt minHi) = true ↔
      (deltaHi ++ deltaLo).toInt < (minHi ++ minLo).toInt := by
  simp only [BitVec.toInt_append,
    show ((64 : Nat) == 0) = false by decide, Bool.false_eq_true, ↓reduceIte]
  have leftBound := deltaLo.isLt
  have rightBound := minLo.isLt
  by_cases same : deltaHi = minHi
  · rw [ite_eq_left same, BitVec.ult_iff_toNat_lt, same]
    omega
  · rw [ite_eq_right same, BitVec.slt_iff_toInt_lt]
    have different : deltaHi.toInt ≠ minHi.toInt := fun equal =>
      same (BitVec.eq_of_toInt_eq equal)
    omega

/-- The decoded comparison tests the signed i128 minimum inclusively. -/
theorem min_flag_exact (deltaHi deltaLo minHi minLo : Word) :
    minFlag deltaHi deltaLo minHi minLo =
      if (minHi ++ minLo).toInt ≤ (deltaHi ++ deltaLo).toInt then 1 else 0 := by
  let below := if deltaHi = minHi then deltaLo.ult minLo else deltaHi.slt minHi
  have selected :
      (if Integer.evalRel .eq deltaHi minHi = 0
        then Integer.evalRel .ltS deltaHi minHi else Integer.evalRel .ltU deltaLo minLo) =
      (BitVec.ofBool below).setWidth 32 := by
    by_cases same : deltaHi = minHi
    · subst minHi
      simp [below, Integer.evalRel]
    · have unequal : (deltaHi == minHi) = false :=
        Bool.eq_false_iff.mpr fun equal => same (beq_iff_eq.mp equal)
      simp [below, Integer.evalRel, same, unequal]
  unfold minFlag
  rw [selected]
  by_cases enough : (minHi ++ minLo).toInt ≤ (deltaHi ++ deltaLo).toInt
  · have zero : below = false := Bool.eq_false_iff.mpr fun yes => by
      have shortfall := (lex_strict deltaHi deltaLo minHi minLo).mp yes
      omega
    rw [zero, ite_eq_left enough]
    rfl
  · have one : below = true := (lex_strict deltaHi deltaLo minHi minLo).mpr (by omega)
    rw [one, ite_eq_right enough]
    rfl

private abbrev frame := @ReceiptSubtraction.frame

def savedDelta (locals : Array Value) (low high : Word) : Array Value :=
  (locals.setIfInBounds 21 (.i64 low)).setIfInBounds 2 (.i64 high)

private theorem getLocal (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (locals : Array Value) (index : Nat) (value : Value)
    (stack : List Value) (rest : List Instr) (lookup : locals[index]? = some value) :
    VM.step wasm guestHost limits (frame state locals (.localGet index :: rest) stack) =
      .next (frame state locals rest (value :: stack)) := by
  simpa [ReceiptSubtraction.frame, lookup] using
    VM.local_get_step wasm guestHost limits (frame state locals [] stack) rest index

private theorem teeWord (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (locals : Array Value) (index : Nat) (value old : Word)
    (stack : List Value) (rest : List Instr) (lookup : locals[index]? = some (.i64 old)) :
    VM.step wasm guestHost limits (frame state locals (.localTee index :: rest) (.i64 value :: stack)) =
      .next (frame state (locals.setIfInBounds index (.i64 value)) rest (.i64 value :: stack)) := by
  simpa [ReceiptSubtraction.frame, lookup, Value.type] using
    VM.local_write_step wasm guestHost limits (frame state locals [] (.i64 value :: stack)) rest index true

/-- The actual f373 post-measurement bytecode reads both receipt limbs and
compares them to the two saved minimum limbs. The receiver call and the
f180 measurement supply the reached state and must be proved independently. -/
theorem minimum_comparison_trace
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (base : BitVec 32) (deltaHi deltaLo minHi minLo oldLow : Word)
    (memory : MemoryState)
    (currentCode : state.frame.code = guardCode) (emptyStack : state.frame.stack = [])
    (baseLocal : state.frame.locals[10]? = some (.i32 base))
    (oldLowLocal : state.frame.locals[21]? = some (.i64 oldLow))
    (minimumLoLocal : state.frame.locals[2]? = some (.i64 minLo))
    (minimumHiLocal : state.frame.locals[20]? = some (.i64 minHi))
    (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes base 176 = .ok deltaLo)
    (high : Memory.loadU 64 8 memory.bytes base 184 = .ok deltaHi) :
    VM.Advances (VM.step wasm guestHost limits) state
      (frame state (savedDelta state.frame.locals deltaLo deltaHi) [.brIf 1, .br 21]
        [.i32 (if (minHi ++ minLo).toInt ≤ (deltaHi ++ deltaLo).toInt then 1 else 0)]) := by
  let step := VM.step wasm guestHost limits
  let original := state.frame.locals
  let afterLow := original.setIfInBounds 21 (.i64 deltaLo)
  let changed := savedDelta original deltaLo deltaHi
  let codeAt (position : Nat) := guardCode.drop position
  let lowFlag := Value.i32 (Integer.evalRel .ltU deltaLo minLo)
  let highFlag := Value.i32 (Integer.evalRel .ltS deltaHi minHi)
  let highEqual := Integer.evalRel .eq deltaHi minHi
  let selected := if highEqual = 0 then highFlag else lowFlag
  have baseAgain : afterLow[10]? = some (.i32 base) := by
    simpa only [afterLow, original, Array.getElem?_setIfInBounds_ne (by decide : 21 ≠ 10)] using baseLocal
  have loStill : afterLow[2]? = some (.i64 minLo) := by
    simpa only [afterLow, original, Array.getElem?_setIfInBounds_ne (by decide : 21 ≠ 2)] using minimumLoLocal
  have minHiStill : changed[20]? = some (.i64 minHi) := by
    simpa only [changed, savedDelta, original,
      Array.getElem?_setIfInBounds_ne (by decide : 2 ≠ 20),
      Array.getElem?_setIfInBounds_ne (by decide : 21 ≠ 20)] using minimumHiLocal
  have deltaHiSaved : changed[2]? = some (.i64 deltaHi) := by
    have inBounds := (Array.getElem?_eq_some_iff.mp loStill).1
    exact Array.getElem?_setIfInBounds_self_of_lt inBounds
  have initial : frame state original (codeAt 0) [] = state := by
    simp only [ReceiptSubtraction.frame, original, codeAt, List.drop_zero,
      ← currentCode, ← emptyStack]
  have firstBase := getLocal wasm guestHost limits state original 10 (.i32 base) [] (codeAt 1) baseLocal
  have readLo := ReceiptSubtraction.step_load_i64 wasm guestHost limits (frame state original [] [])
    memory base 176 deltaLo [] (codeAt 2) visible low
  have saveLo := teeWord wasm guestHost limits state original 21 deltaLo oldLow [] (codeAt 3) oldLowLocal
  have getMinLo := getLocal wasm guestHost limits state afterLow 2 (.i64 minLo)
    [.i64 deltaLo] (codeAt 4) loStill
  have secondBase := getLocal wasm guestHost limits state afterLow 10 (.i32 base) [lowFlag] (codeAt 6) baseAgain
  have readHi := ReceiptSubtraction.step_load_i64 wasm guestHost limits (frame state afterLow [] [])
    memory base 184 deltaHi [lowFlag] (codeAt 7) visible high
  have saveHi := teeWord wasm guestHost limits state afterLow 2 deltaHi minLo [lowFlag] (codeAt 8) loStill
  have getMinHi := getLocal wasm guestHost limits state changed 20 (.i64 minHi)
    [.i64 deltaHi, lowFlag] (codeAt 9) minHiStill
  have getSavedHi := getLocal wasm guestHost limits state changed 2 (.i64 deltaHi)
    [highFlag, lowFlag] (codeAt 11) deltaHiSaved
  have getAgainMinHi := getLocal wasm guestHost limits state changed 20 (.i64 minHi)
    [.i64 deltaHi, highFlag, lowFlag] (codeAt 12) minHiStill
  have choose : step (frame state changed (codeAt 13) [.i32 highEqual, highFlag, lowFlag]) =
      .next (frame state changed (codeAt 14) [selected]) := by
    simpa only [step, ReceiptSubtraction.frame, selected,
      show codeAt 13 = .select :: codeAt 14 from rfl] using
      VM.select_step wasm guestHost limits (frame state changed [] []) (codeAt 14)
        highEqual lowFlag highFlag rfl
  have negate : step (frame state changed (codeAt 14) [selected]) =
      .next (frame state changed (codeAt 15) [.i32 (minFlag deltaHi deltaLo minHi minLo)]) := by
    have word : selected = .i32 (if highEqual = 0
        then Integer.evalRel .ltS deltaHi minHi else Integer.evalRel .ltU deltaLo minLo) := by
      by_cases zero : highEqual = 0
      · simp only [selected, ite_eq_left zero, highFlag]
      · simp only [selected, ite_eq_right zero, lowFlag]
    rw [word]
    rfl
  have trace : VM.Advances step (frame state original (codeAt 0) [])
      (frame state changed [.brIf 1, .br 21] [.i32 (minFlag deltaHi deltaLo minHi minLo)]) :=
    .next firstBase (.next readLo (.next saveLo (.next getMinLo (.next rfl
      (.next secondBase (.next readHi (.next saveHi (.next getMinHi (.next rfl
        (.next getSavedHi (.next getAgainMinHi (.next rfl (.next choose (.next negate .refl))))))))))))))
  rw [initial, min_flag_exact] at trace
  exact trace

def branchTarget (state : VM.State σ) (locals : Array Value) (continuation : List Instr)
    (outer : List VM.Label) : VM.State σ :=
  { state with frame := { state.frame with
      code := continuation, labels := outer, locals := locals, stack := [] } }

/-- An accepted minimum reaches the actual positive-receipt code, with exact
receipt limbs saved for the decision to append a deposit. -/
theorem loaded_flash_position_accepts_collateral_minimum {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (pinnedShape : checked artifact.core = true)
    (site : Site) (found : collateralSite artifact.core = some site)
    (ctx : Host.GuestLedger.Context) (child : Host.LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State Host.GuestLedger.State) (base : BitVec 32)
    (deltaHi deltaLo minHi minLo oldLow : Word) (memory : MemoryState) (outer : List VM.Label)
    (currentCode : state.frame.code = guardCode) (emptyStack : state.frame.stack = [])
    (baseLocal : state.frame.locals[10]? = some (.i32 base))
    (oldLowLocal : state.frame.locals[21]? = some (.i64 oldLow))
    (minimumLoLocal : state.frame.locals[2]? = some (.i64 minLo))
    (minimumHiLocal : state.frame.locals[20]? = some (.i64 minHi))
    (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes base 176 = .ok deltaLo)
    (high : Memory.loadU 64 8 memory.bytes base 184 = .ok deltaHi)
    (selected : state.frame.labels.drop 1 = ⟨.block, none, [], site.accepted⟩ :: outer)
    (minimumMet : (minHi ++ minLo).toInt ≤ (deltaHi ++ deltaLo).toInt) :
    let dispatch := Host.LinkedLedger.contractFrameHost 28 artifact.core ctx child
    (∃ rest, site.accepted = positiveReceiptPrefix ++ rest) ∧
    VM.Advances (VM.step artifact.core dispatch limits) state
      (branchTarget state (savedDelta state.frame.locals deltaLo deltaHi) site.accepted outer) := by
  dsimp only
  have verified := checked_collateral_site pinnedShape found
  let dispatch := Host.LinkedLedger.contractFrameHost 28 artifact.core ctx child
  let step := VM.step artifact.core dispatch limits
  let locals := savedDelta state.frame.locals deltaLo deltaHi
  let target : VM.Label := ⟨.block, none, [], site.accepted⟩
  let takenState := branchTarget state locals site.accepted outer
  have compared := minimum_comparison_trace artifact.core dispatch limits state base deltaHi deltaLo
    minHi minLo oldLow memory currentCode emptyStack baseLocal oldLowLocal minimumLoLocal
    minimumHiLocal visible low high
  rw [ite_eq_left minimumMet] at compared
  have jump : step (frame state locals [.brIf 1, .br 21] [.i32 1]) = .next takenState := by
    have taken := VM.branch_to_block artifact.core dispatch limits (frame state locals [.br 21] [])
      1 [.br 21] target outer selected rfl
    have conditional := VM.branch_if_step artifact.core dispatch limits
      (frame state locals [.br 21] [.i32 1]) 1 [.br 21]
    have nonzero : (1 : BitVec 32) ≠ 0 := by decide
    simp only [target, ReceiptSubtraction.frame] at taken
    simp only [ReceiptSubtraction.frame, nonzero, ↓reduceIte] at conditional
    rw [taken] at conditional
    simpa [step, takenState, branchTarget, ReceiptSubtraction.frame] using conditional
  exact ⟨verified.2.1, compared.trans (.next jump .refl)⟩

/-- A signed collateral shortfall follows the actual enclosing rejection
branch and traps with contract error 504. It leaves the Host and guest
instance equal to the supplied post-measurement state up to that trap. -/
theorem loaded_flash_position_rejects_collateral_shortfall {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (pinnedShape : checked artifact.core = true)
    (site : Site) (found : collateralSite artifact.core = some site)
    (ctx : Host.GuestLedger.Context) (child : Host.LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State Host.GuestLedger.State) (base : BitVec 32)
    (deltaHi deltaLo minHi minLo oldLow : Word) (memory : MemoryState) (byte : BitVec 32)
    (outer : List VM.Label)
    (currentCode : state.frame.code = guardCode) (emptyStack : state.frame.stack = [])
    (baseLocal : state.frame.locals[10]? = some (.i32 base))
    (oldLowLocal : state.frame.locals[21]? = some (.i64 oldLow))
    (minimumLoLocal : state.frame.locals[2]? = some (.i64 minLo))
    (minimumHiLocal : state.frame.locals[20]? = some (.i64 minHi))
    (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes base 176 = .ok deltaLo)
    (high : Memory.loadU 64 8 memory.bytes base 184 = .ok deltaHi)
    (selected : state.frame.labels.drop 21 = ⟨.block, none, [], site.rejected⟩ :: outer)
    (shortfall : (deltaHi ++ deltaLo).toInt < (minHi ++ minLo).toInt)
    (diagnostic : Memory.loadU 32 1 memory.bytes 18832 0 = .ok byte)
    (capacity : 1 ≤ limits.locals) :
    let dispatch := Host.LinkedLedger.contractFrameHost 28 artifact.core ctx child
    ∃ steps final, VM.Terminates (VM.step artifact.core dispatch limits) state steps
      (.error (.hostError 0 504)) final ∧ final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  have verified := checked_collateral_site pinnedShape found
  let dispatch := Host.LinkedLedger.contractFrameHost 28 artifact.core ctx child
  let step := VM.step artifact.core dispatch limits
  let locals := savedDelta state.frame.locals deltaLo deltaHi
  let target : VM.Label := ⟨.block, none, [], site.rejected⟩
  let rejected := branchTarget state locals site.rejected outer
  have compared := minimum_comparison_trace artifact.core dispatch limits state base deltaHi deltaLo
    minHi minLo oldLow memory currentCode emptyStack baseLocal oldLowLocal minimumLoLocal
    minimumHiLocal visible low high
  have notMet : ¬ (minHi ++ minLo).toInt ≤ (deltaHi ++ deltaLo).toInt := by omega
  rw [ite_eq_right notMet] at compared
  have skip : step (frame state locals [.brIf 1, .br 21] [.i32 0]) =
      .next (frame state locals [.br 21] []) :=
    VM.branch_if_zero artifact.core dispatch limits (frame state locals [] []) 1 [.br 21]
  have jump : step (frame state locals [.br 21] []) = .next rejected := by
    have taken := VM.branch_to_block artifact.core dispatch limits (frame state locals [] [])
      21 [] target outer selected rfl
    simpa [step, rejected, target, branchTarget, ReceiptSubtraction.frame] using taken
  have failureCode : rejected.frame.code = ContractError.rejectCode ContractError.controllerSite 18832 504 :=
    verified.2.2
  obtain ⟨final, trapped, sameHost, sameInstance⟩ := ContractError.loaded_contract_error_traps artifact
    ContractError.controllerSite (Bool.and_eq_true_iff.mp pinnedShape).1 ctx child limits rejected
    18832 504 memory byte failureCode rfl visible diagnostic capacity
  obtain ⟨steps, result⟩ := compared.thenTerminates (.next skip (.next jump trapped))
  exact ⟨steps, final, result, sameHost, sameInstance⟩

def checkRelease (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  unless Host.LinkedLedger.codeHash bytes =
      0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b do
    throw (IO.userError "Controller flash-position release artifact hash mismatch")
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless artifact.interfaceVersion.protocol == 28 && checked artifact.core do
    throw (IO.userError "released Controller flash-position collateral minimum differs from the checked shape")
  IO.println "Controller flash-position measured collateral minimum and its branch targets match."

end LendingStrategy.FlashPositionMinimum

#audit_soroban_theorem LendingStrategy.FlashPositionMinimum.checked_collateral_site
#audit_soroban_theorem LendingStrategy.FlashPositionMinimum.min_flag_exact
#audit_soroban_theorem LendingStrategy.FlashPositionMinimum.loaded_flash_position_accepts_collateral_minimum
#audit_soroban_theorem LendingStrategy.FlashPositionMinimum.loaded_flash_position_rejects_collateral_shortfall
