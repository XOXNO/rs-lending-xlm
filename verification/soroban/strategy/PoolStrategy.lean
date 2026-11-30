import PoolPayout
import SorobanLean.ProofAudit

namespace LendingStrategy

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingVerification

private abbrev Word := GuestObjects.Word
private abbrev checksPrefix := LendingSupply.ReceiptSubtraction.checksPrefix
private abbrev load64 := @LendingSupply.ReceiptSubtraction.step_load_i64

private def strategyIndex : Nat := 131

private def strategyType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private def strategyBody (wasm : Module) : Option (List Instr) := do
  let entry ← wasm.exports.find? (·.name == "create_strategy")
  if entry.kind ≠ .func || entry.index ≠ strategyIndex || entry.index < wasm.imports.size ||
      (VM.functionType wasm entry.index).toOption ≠ some strategyType then none
  else
    let fn ← wasm.functions[entry.index - wasm.imports.size]?
    let .block none outer :: _ := fn.body.drop 5 | none
    let .block none middle :: _ := outer | none
    let .block none inner :: _ := middle | none
    let .block none action :: _ := inner | none
    return action

private def payoutOperands : List Instr :=
  [.localGet 3, .memory (.load .i64 8 false 3 256), .localGet 0, .localGet 8, .localGet 7]

private def feeGuard : List Instr :=
  [.localGet 6, .localGet 9, .numeric (.bin .i64 .or), .numeric (.eqz .i64), .numeric (.eqz .i32)]

private def payoutAnchor : List Instr := .localSet 26 :: (payoutOperands ++ .call 57 :: feeGuard)

private def payoutIndex (body : List Instr) : Option Nat :=
  (List.range body.length).find? fun atIndex => checksPrefix payoutAnchor (body.drop atIndex)

/-- The checked strategy action block loads the token at scratch offset 256
and sends its receiver and two net amount limbs to the shared payout helper.
The next instructions begin the fee-event condition. -/
def poolStrategyPayoutSite (wasm : Module) : Option (List Instr) := do
  let body ← strategyBody wasm
  let atIndex ← payoutIndex body
  return (body.drop atIndex).drop 1

private theorem payout_site_shape {wasm : Module} {site : List Instr}
    (located : poolStrategyPayoutSite wasm = some site) :
    ∃ rest, site = payoutOperands ++ .call 57 :: (feeGuard ++ rest) := by
  unfold poolStrategyPayoutSite at located
  cases foundBody : strategyBody wasm with
  | none => simp [foundBody] at located
  | some body =>
    cases foundIndex : payoutIndex body with
    | none => simp [foundBody, foundIndex] at located
    | some atIndex =>
      have chosen : (List.range body.length).find?
          (fun index => checksPrefix payoutAnchor (body.drop index)) = some atIndex := foundIndex
      have checked := List.find?_some
        (p := fun index : Nat => checksPrefix payoutAnchor (body.drop index)) chosen
      obtain ⟨rest, matched⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix checked
      have exactSite : (body.drop atIndex).drop 1 = site := by
        simpa [foundBody, foundIndex] using located
      refine ⟨rest, ?_⟩
      rw [← exactSite, matched]
      simp [payoutAnchor, payoutOperands]

private def setCode (state : VM.State σ) (code : List Instr) (stack : List SorobanLean.Wasm.Value) :
    VM.State σ :=
  {state with frame := {state.frame with code, stack} }

private def atPayout (state : VM.State σ) (rest : List Instr) (asset receiver low high : Word) : VM.State σ :=
  setCode state (.call 57 :: rest) (.i64 high :: .i64 low :: .i64 receiver :: .i64 asset :: state.frame.stack)

private theorem pushLocal (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : SorobanLean.Wasm.Value)
    (rest : List Instr) (stack : List SorobanLean.Wasm.Value) (localValue : state.frame.locals[index]? = some value) :
    VM.step wasm guestHost limits (setCode state (.localGet index :: rest) stack) =
      .next (setCode state rest (value :: stack)) := by
  have loaded := VM.local_get_step wasm guestHost limits (setCode state [] stack) rest index
  simpa only [setCode, localValue] using loaded

/-- Starting at the released f131 payout segment, the helper receives the
selected token, recipient, and the exact low and high amount limbs. -/
theorem poolStrategyPayoutOperands
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (base : BitVec 32) (asset receiver low high : Word)
    (located : poolStrategyPayoutSite pool.core = some state.frame.code)
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (receiverLocal : state.frame.locals[0]? = some (.i64 receiver))
    (lowLocal : state.frame.locals[8]? = some (.i64 low))
    (highLocal : state.frame.locals[7]? = some (.i64 high))
    (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 64 8 memory.bytes base 256 = .ok asset) :
    ∃ continuation,
      state.frame.code = payoutOperands ++ .call 57 :: (feeGuard ++ continuation) ∧
      VM.Advances (VM.step pool.core guestHost limits) state
        (atPayout state (feeGuard ++ continuation) asset receiver low high) := by
  obtain ⟨continuation, code⟩ := payout_site_shape located
  let tail := feeGuard ++ continuation
  let more : List Instr := [.localGet 0, .localGet 8, .localGet 7, .call 57] ++ tail
  let stack := state.frame.stack
  have start : setCode state (payoutOperands ++ .call 57 :: tail) stack = state := by
    simp only [setCode, stack, ← code, tail]
  have baseStep := pushLocal pool.core guestHost limits state 3 (.i32 base)
    (.memory (.load .i64 8 false 3 256) :: more) stack baseLocal
  have tokenStep := load64 pool.core guestHost limits state memory base 256 asset stack more visible loaded
  have receiverStep := pushLocal pool.core guestHost limits state 0 (.i64 receiver)
    ([.localGet 8, .localGet 7, .call 57] ++ tail) (.i64 asset :: stack) receiverLocal
  have lowStep := pushLocal pool.core guestHost limits state 8 (.i64 low)
    ([.localGet 7, .call 57] ++ tail) (.i64 receiver :: .i64 asset :: stack) lowLocal
  have highStep := pushLocal pool.core guestHost limits state 7 (.i64 high)
    (.call 57 :: tail) (.i64 low :: .i64 receiver :: .i64 asset :: stack) highLocal
  have trace : VM.Advances (VM.step pool.core guestHost limits)
      (setCode state (payoutOperands ++ .call 57 :: tail) stack)
      (atPayout state tail asset receiver low high) :=
    .next baseStep (.next tokenStep (.next receiverStep (.next lowStep (.next highStep .refl))))
  rw [start] at trace
  exact ⟨continuation, code, trace⟩

/-- The released Pool strategy payout credits an eligible issued-asset
trustline, debits the Pool's SAC balance, and resumes at its fee-event guard.
The proof starts at the checked payout site and takes the amount limbs and
ledger state at that site as inputs. -/
theorem poolStrategyPositivePayoutPaysTrustline
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (protocol : pool.interfaceVersion.protocol = 28)
    (abi : PoolPayout.PayoutCallChecked pool.core)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (localsRoom : 7 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (base old : BitVec 32)
    (asset receiver low high : Word)
    (located : poolStrategyPayoutSite pool.core = some state.frame.code)
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (receiverLocal : state.frame.locals[0]? = some (.i64 receiver))
    (lowLocal : state.frame.locals[8]? = some (.i64 low))
    (highLocal : state.frame.locals[7]? = some (.i64 high))
    (loaded : Memory.loadU 64 8 memory.bytes base 256 = .ok asset)
    (pointer : state.inst.globals[0]? = some (.i32 old)) (visible : state.inst.memory = some memory)
    (bounds : (old - 48).toNat + 48 ≤ memory.bytes.size)
    (range : (old - 48).toNat + 48 < 2^32)
    (amountBounds : (old - 48 - 16).toNat + 16 ≤ memory.bytes.size)
    (room : state.host.objects.size + 2 < 2^31)
    (assetIndex : Nat) (token : Auth.ContractId) (recipient : SacClassic.AccountId)
    (assetWire : asset = GuestObjects.reference assetIndex 77)
    (assetPresent : state.host.objects[assetIndex]? = some (.contractAddress token))
    (receiverTag : Value.rawTag receiver = 77)
    (decodedReceiver : GuestInt256.decode state.host.objects receiver = .ok (.address recipient))
    (payout : PoolPayout.IssuedPayoutConditions registry ctx state.host token recipient (high ++ low)) :
    let amount := high ++ low
    let request := SacPayout.request token ctx.contractId recipient amount
    let runChild := LinkedLedger.runChild registry ctx fuel (depth + 1)
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    ∃ (childInput next : GuestLedger.State) (childMemory : Option MemoryState) (continuation : List Instr),
      state.frame.code = payoutOperands ++ .call 57 :: (feeGuard ++ continuation) ∧
      runChild request childInput = (.ok .void, next) ∧
      VM.Advances (VM.step pool.core guestHost limits) state
        { state with
          «host» := next
          inst := {state.inst with memory := childMemory}
          frame := {state.frame with code := feeGuard ++ continuation} } ∧
      payout.effects childInput next := by
  dsimp only
  let runChild := LinkedLedger.runChild registry ctx fuel (depth + 1)
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  obtain ⟨continuation, code, operands⟩ := poolStrategyPayoutOperands pool guestHost limits state memory
    base asset receiver low high located baseLocal receiverLocal lowLocal highLocal visible loaded
  let rest := feeGuard ++ continuation
  obtain ⟨childInput, next, childMemory, child, returned, effects⟩ :=
    PoolPayout.positivePayoutPaysTrustline pool protocol abi registry ctx fuel depth limits localsRoom
      (atPayout state rest asset receiver low high) memory old asset receiver low high state.frame.stack rest
      rfl rfl pointer visible bounds range amountBounds room assetIndex token recipient assetWire assetPresent
      receiverTag decodedReceiver payout
  exact ⟨childInput, next, childMemory, continuation, code, child, operands.trans returned, effects⟩

def checkPoolStrategyFile (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes =
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "Pool strategy release artifact hash mismatch")
  let .ok pool := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless pool.interfaceVersion.protocol == 28 do
    throw (IO.userError "unexpected guest protocol for Pool create_strategy")
  PoolPayout.checkHelpers pool.core
  unless (poolStrategyPayoutSite pool.core).isSome do
    throw (IO.userError "released Pool create_strategy payout differs from the checked shape")
  IO.println "Pool create_strategy payout site and shared transfer helpers match."

end LendingStrategy

#audit_soroban_theorem LendingStrategy.poolStrategyPayoutOperands
#audit_soroban_theorem LendingStrategy.poolStrategyPositivePayoutPaysTrustline

def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected Pool Wasm path")
  LendingStrategy.checkPoolStrategyFile poolPath
