import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingPositionNft

open SorobanLean.Wasm
abbrev Wire := SorobanLean.Host.Value.Word

private def totalSupplyReturn : List Instr :=
  [.numeric (.extendI32 false), .const (.i64 32), .numeric (.bin .i64 .shl),
    .const (.i64 4), .numeric (.bin .i64 .or)]

private def totalSupplyBody (wasm : Module) : Option (List Instr) := do
  let entry ← wasm.exports.find? (fun entry => entry.name == "total_supply" && entry.kind == .func)
  if entry.index < wasm.imports.size then none
  else wasm.functions[entry.index - wasm.imports.size]?.map (·.body)

def totalSupplyReturnChecked (wasm : Module) : Bool :=
  (totalSupplyBody wasm).any fun body => match body with
    | [.call 53, .numeric (.extendI32 false), .const (.i64 shift), .numeric (.bin .i64 .shl),
        .const (.i64 tag), .numeric (.bin .i64 .or)] => decide (shift = 32 ∧ tag = 4)
    | _ => false

private theorem loaded_body_is_expected {wasm : Module}
    (checked : totalSupplyReturnChecked wasm = true) :
    totalSupplyBody wasm = some (.call 53 :: totalSupplyReturn) := by
  unfold totalSupplyReturnChecked at checked
  cases found : totalSupplyBody wasm with
  | none => simp [found] at checked
  | some code =>
    simp only [found, Option.any_some] at checked
    split at checked
    · obtain ⟨rfl, rfl⟩ := of_decide_eq_true checked
      rfl
    · contradiction

private def atReturn (state : VM.State σ) (code : List Instr) (stack : List Value) : VM.State σ :=
  { state with frame := { state.frame with code, stack } }

private theorem u32_tagged_word (value : BitVec 32) :
    ((Integer.extendI32U value <<< 32) ||| 4) = SorobanLean.Host.Value.fromU32 value := by
  unfold Integer.extendI32U SorobanLean.Host.Value.fromU32 SorobanLean.Host.Value.packFields
    SorobanLean.Host.Value.pack
  rw [show SorobanLean.Host.Value.Tag.u32Val = 4 from rfl]
  rw [BitVec.eq_of_getLsbD_eq_iff]
  intro i inside
  simp only [BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft, BitVec.getLsbD_append,
    BitVec.getLsbD_setWidth]
  by_cases low : i < 8
  · simp [inside, low, show i < 32 by omega, BitVec.getElem_eq_testBit_toNat]
  · have tagClear : (4 : Nat).testBit i = false :=
      Nat.testBit_lt_two_pow
        (Nat.lt_of_lt_of_le (show 4 < 2^3 by decide)
          (Nat.pow_le_pow_right (by decide) (show 3 ≤ i by omega)))
    by_cases high : i < 32
    · simp [inside, low, high, tagClear, show i - 8 < 24 by omega, BitVec.getElem_eq_testBit_toNat]
    · simp [inside, low, high, tagClear, show ¬ i - 8 < 24 by omega,
        show i - 8 - 24 = i - 32 by omega, show i - 32 < 64 by omega,
        BitVec.getElem_eq_testBit_toNat]

private theorem totalSupply_return_steps (wasm : Module) (hostFn : VM.Host σ)
    (limits : VM.LimitsConfig) (state : VM.State σ) (value : BitVec 32) :
    VM.Advances (VM.step wasm hostFn limits) (atReturn state totalSupplyReturn [.i32 value])
      (atReturn state [] [.i64 (SorobanLean.Host.Value.fromU32 value)]) := by
  rw [← u32_tagged_word]
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))

/-- The checked export's continuation encodes any U32 helper result in the
    canonical Host wire format, keeping the Host, instance, and caller stack.
    This starts after the helper returns. -/
theorem loaded_total_supply_returns_u32 {bytes : ByteArray} {protocol : UInt32}
    (artifact : Contract.Loaded bytes protocol)
    (checked : totalSupplyReturnChecked artifact.core = true)
    (hostFn : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (value : BitVec 32) :
    ∃ tail, totalSupplyBody artifact.core = some (.call 53 :: tail) ∧
      VM.Advances (VM.step artifact.core hostFn limits) (atReturn state tail [.i32 value])
        (atReturn state [] [.i64 (SorobanLean.Host.Value.fromU32 value)]) := by
  exact ⟨totalSupplyReturn, loaded_body_is_expected checked,
    totalSupply_return_steps artifact.core hostFn limits state value⟩

end LendingPositionNft

#audit_soroban_theorem LendingPositionNft.loaded_total_supply_returns_u32

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Position NFT Wasm path")
  let bytes ← IO.FS.readBinFile (System.FilePath.mk path)
  let .ok artifact := Contract.load bytes 28
    | throw (IO.userError "Position NFT Wasm failed to load as Protocol 28")
  unless LendingPositionNft.totalSupplyReturnChecked artifact.core do
    throw (IO.userError "Position NFT total_supply return differs from the checked proof")
  IO.println "Position NFT total_supply result encoding matches the checked proof."
