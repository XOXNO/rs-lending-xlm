import PoolRepayRefund
import SorobanLean.ProofAudit

namespace LendingWithdraw

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word

private def poolWithdrawPayoutSites (wasm : Module) : Option (List Instr × List Instr) := do
  let exported ← wasm.exports.find? fun item => item.name = "withdraw" && item.kind = .func
  if exported.index != 168 || exported.index < wasm.imports.size then none else do
    let fn ← wasm.functions[168 - wasm.imports.size]?
    let .block _ main ← fn.body[5]? | none
    let .loop _ marketLoop ← main[66]? | none
    let .block none market :: continuation := marketLoop | none
    let .ite _ active _ ← market[3]? | none
    let .block _ prepare ← active[11]? | none
    let .ite _ requested _ ← prepare[126]? | none
    let .block _ resolve ← requested[26]? | none
    let .block _ settled ← resolve[0]? | none
    let .ite none pay [] ← settled[116]? | none
    return (pay, continuation)

/-- The nonzero payout arm within the released Pool.withdraw function. -/
def poolWithdrawPayoutArm (wasm : Module) : Option (List Instr) :=
  (poolWithdrawPayoutSites wasm).map Prod.fst

/-- The rest of the market loop after the block exited by the payout arm. -/
def poolWithdrawPayoutContinuation (wasm : Module) : Option (List Instr) :=
  (poolWithdrawPayoutSites wasm).map Prod.snd

private def payoutCode : List Instr :=
  [.localGet 3, .memory (.load .i64 8 false 3 544), .localGet 0,
    .localGet 13, .localGet 1, .call 57, .br 6]

private def payoutArmChecked : List Instr → Bool
  | [.localGet base, .memory (.load .i64 8 false 3 offset), .localGet receiver,
      .localGet low, .localGet high, .call helper, .br continuation] =>
    decide (base = 3 ∧ offset = 544 ∧ receiver = 0 ∧ low = 13 ∧ high = 1 ∧
      helper = 57 ∧ continuation = 6)
  | _ => false

def poolWithdrawPayoutChecked (wasm : Module) : Bool :=
  (poolWithdrawPayoutArm wasm).any payoutArmChecked

private def marketContinuationPrefix : List Instr :=
  [.localGet 3, .const (.i32 592), .numeric (.bin .i32 .add), .localTee 6,
    .localGet 10, .const (.i32 80), .call 192, .drop]

def poolWithdrawPayoutContinuationChecked (wasm : Module) : Bool :=
  (poolWithdrawPayoutContinuation wasm).any
    (LendingSupply.ReceiptSubtraction.checksPrefix marketContinuationPrefix)

private theorem checked_payout_arm {wasm : Module} (checked : poolWithdrawPayoutChecked wasm = true) :
    poolWithdrawPayoutArm wasm = some payoutCode := by
  cases found : poolWithdrawPayoutArm wasm with
  | none => simp [poolWithdrawPayoutChecked, found] at checked
  | some arm =>
    have accepted : payoutArmChecked arm = true := by
      simpa [poolWithdrawPayoutChecked, found] using checked
    unfold payoutArmChecked at accepted
    split at accepted
    · obtain ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ := of_decide_eq_true accepted
      rfl
    · contradiction

private def inArm (state : VM.State σ) (code : List Instr)
    (stack : List SorobanLean.Wasm.Value) : VM.State σ :=
  { state with frame := { state.frame with code, stack } }

private def atPayoutCall (state : VM.State σ) (asset recipient low high : Word) : VM.State σ :=
  inArm state [.call 57, .br 6] (.i64 high :: .i64 low :: .i64 recipient :: .i64 asset :: state.frame.stack)

private theorem payout_local_step (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : SorobanLean.Wasm.Value)
    (rest : List Instr) (stack : List SorobanLean.Wasm.Value)
    (stored : state.frame.locals[index]? = some value) :
    VM.step wasm guestHost limits (inArm state (.localGet index :: rest) stack) =
      .next (inArm state rest (value :: stack)) := by
  have step := VM.local_get_step wasm guestHost limits (inArm state [] stack) rest index
  simpa only [inArm, stored] using step

/-- The reached f168 arm loads the token from scratch memory and passes the
recipient and two amount words to f57 in the order required by its ABI. -/
theorem poolWithdrawPayoutOperands
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolWithdrawPayoutChecked pool.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (base : BitVec 32) (asset recipient low high : Word)
    (located : poolWithdrawPayoutArm pool.core = some state.frame.code)
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (recipientLocal : state.frame.locals[0]? = some (.i64 recipient))
    (lowLocal : state.frame.locals[13]? = some (.i64 low))
    (highLocal : state.frame.locals[1]? = some (.i64 high))
    (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 64 8 memory.bytes base 544 = .ok asset) :
    VM.Advances (VM.step pool.core guestHost limits) state (atPayoutCall state asset recipient low high) := by
  let stack := state.frame.stack
  let rest : List Instr := [.localGet 0, .localGet 13, .localGet 1, .call 57, .br 6]
  let load := .memory (.load .i64 8 false 3 544) :: rest
  have initial : inArm state payoutCode stack = state := by
    have shape := Option.some.inj ((checked_payout_arm checked).symm.trans located)
    simp only [inArm, stack, shape]
  have baseStep := payout_local_step pool.core guestHost limits state 3 (.i32 base) load stack baseLocal
  have readStep : VM.step pool.core guestHost limits (inArm state load (.i32 base :: stack)) =
      .next (inArm state rest (.i64 asset :: stack)) :=
    LendingSupply.ReceiptSubtraction.step_load_i64 pool.core guestHost limits state memory base 544 asset
      stack rest visible loaded
  have recipientStep := payout_local_step pool.core guestHost limits state 0 (.i64 recipient)
    [.localGet 13, .localGet 1, .call 57, .br 6] (.i64 asset :: stack) recipientLocal
  have lowStep := payout_local_step pool.core guestHost limits state 13 (.i64 low)
    [.localGet 1, .call 57, .br 6] (.i64 recipient :: .i64 asset :: stack) lowLocal
  have highStep := payout_local_step pool.core guestHost limits state 1 (.i64 high)
    [.call 57, .br 6] (.i64 low :: .i64 recipient :: .i64 asset :: stack) highLocal
  have trace : VM.Advances (VM.step pool.core guestHost limits) (inArm state payoutCode stack)
      (atPayoutCall state asset recipient low high) :=
    .next baseStep (.next readStep (.next recipientStep (.next lowStep (.next highStep .refl))))
  rwa [initial] at trace

open LendingVerification.SacPayout (tokenContext)

set_option maxHeartbeats 1200000 in
/-- The f168 nonzero payout arm and the shared f57 transfer helper form one
trace. For a positive amount and a funded, authorized issued-asset payout,
the Pool is debited, the recipient trustline is credited, and the linked
SAC transfer event is recorded before the Pool reaches its next branch. -/
theorem poolWithdrawPositivePayoutPaysTrustline
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (protocol : pool.interfaceVersion.protocol = 28)
    (armChecked : poolWithdrawPayoutChecked pool.core = true)
    (entryChecked : LendingRepay.poolRepayPositiveRefundChecked pool.core = true)
    (amountChecked : LendingRepay.Amount.poolRepayAmountChecked pool.core = true)
    (sourceChecked : LendingRepay.Amount.poolRepaySourcesChecked pool.core = true)
    (outerChecked : LendingRepay.poolRepayOuterCopyChecked pool.core = true)
    (returnChecked : LendingRepay.poolRepayReturnChecked pool.core = true)
    (transferChecked : LendingRepay.poolRepayTransferChecked pool.core = true)
    (vectorChecked : LendingRepay.poolRepayVectorChecked pool.core = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (localsRoom : 7 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (base old : BitVec 32)
    (asset receiver low high : Word)
    (located : poolWithdrawPayoutArm pool.core = some state.frame.code)
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (receiverLocal : state.frame.locals[0]? = some (.i64 receiver))
    (lowLocal : state.frame.locals[13]? = some (.i64 low))
    (highLocal : state.frame.locals[1]? = some (.i64 high))
    (loaded : Memory.loadU 64 8 memory.bytes base 544 = .ok asset)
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
    (payout : LendingRepay.IssuedRefundConditions registry ctx state.host token recipient (high ++ low)) :
    let amount := high ++ low
    let request := LendingVerification.SacPayout.request token ctx.contractId recipient amount
    let runChild := LinkedLedger.runChild registry ctx fuel (depth + 1)
    let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
    let slot := (tokenContext ctx token).storage.slot .persistent (SacContractBalance.key ctx.contractId)
    let debit := {payout.balance with amount := payout.balance.amount - amount.toInt}
    let credit := {payout.trustline with balance := payout.trustline.balance + amount.toInt}
    ∃ (childInput next : GuestLedger.State) (childMemory : Option MemoryState),
      runChild request childInput = (.ok .void, next) ∧
      VM.Advances (VM.step pool.core guestHost limits) state
        { state with
          «host» := next
          inst := {state.inst with memory := childMemory}
          frame := {state.frame with code := [.br 6]} } ∧
      Storage.valueAt next.store slot = some ⟨SacContractBalance.encode debit, none⟩ ∧
      next.classic = state.host.classic.putTrustline payout.asset recipient credit ∧
      next.events = GuestEvents.record state.host.events token
        [SacMetadata.symbolValue "transfer", .contractAddress ctx.contractId, .address recipient,
          .string payout.metadata.name] (StellarAsset.intValue amount.toInt) := by
  dsimp only
  let runChild := LinkedLedger.runChild registry ctx fuel (depth + 1)
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  have operands := poolWithdrawPayoutOperands pool armChecked guestHost limits state memory base asset receiver low high
    located baseLocal receiverLocal lowLocal highLocal visible loaded
  obtain ⟨childInput, next, childMemory, _, child, returned, debited, credited, _, _, _, _, event, _, _⟩ :=
    LendingRepay.poolRepayPositiveRefundPaysTrustline pool protocol entryChecked amountChecked sourceChecked
      outerChecked returnChecked transferChecked vectorChecked registry ctx fuel depth limits localsRoom
      (atPayoutCall state asset receiver low high) memory old asset receiver low high state.frame.stack [.br 6]
      rfl rfl pointer visible bounds range amountBounds room assetIndex token recipient assetWire assetPresent
      receiverTag decodedReceiver payout
  exact ⟨childInput, next, childMemory, child, operands.trans returned, debited, credited, event⟩

/-- The branch after f57 exits the active market block and restores its saved
stack at the checked f168 continuation. The premise identifies that block
on the live label stack. No ledger or instance fields change in this step. -/
theorem poolWithdrawPayoutBranchResumesMarketLoop
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolWithdrawPayoutContinuationChecked pool.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (continuation : List Instr) (savedStack : List SorobanLean.Wasm.Value) (outerLabels : List VM.Label)
    (located : poolWithdrawPayoutContinuation pool.core = some continuation)
    (afterCall : state.frame.code = [.br 6])
    (selected : state.frame.labels.drop 6 = ⟨.block, none, savedStack, continuation⟩ :: outerLabels) :
    ∃ remaining,
      continuation = marketContinuationPrefix ++ remaining ∧
      VM.step pool.core guestHost limits state =
        .next { state with frame := {state.frame with
          code := continuation, stack := savedStack, labels := outerLabels} } := by
  have accepted : LendingSupply.ReceiptSubtraction.checksPrefix marketContinuationPrefix continuation = true := by
    simpa [poolWithdrawPayoutContinuationChecked, located] using checked
  obtain ⟨remaining, shape⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix accepted
  have branch := VM.branch_to_block pool.core guestHost limits state 6 []
    ⟨.block, none, savedStack, continuation⟩ outerLabels selected rfl
  exact ⟨remaining, shape, by simpa only [← afterCall, Option.toList, List.nil_append] using branch⟩

/-- Extend any proved trace through the successful f57 call by the released
f168 branch, without repeating the transfer proof. -/
theorem poolWithdrawPayoutContinuesAfterCall
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolWithdrawPayoutContinuationChecked pool.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (start state : VM.State σ)
    (continuation : List Instr) (savedStack : List SorobanLean.Wasm.Value) (outerLabels : List VM.Label)
    (located : poolWithdrawPayoutContinuation pool.core = some continuation)
    (afterCall : state.frame.code = [.br 6])
    (selected : state.frame.labels.drop 6 = ⟨.block, none, savedStack, continuation⟩ :: outerLabels)
    (paid : VM.Advances (VM.step pool.core guestHost limits) start state) :
    VM.Advances (VM.step pool.core guestHost limits) start
      { state with frame := {state.frame with
        code := continuation, stack := savedStack, labels := outerLabels} } := by
  obtain ⟨_, _, resumed⟩ := poolWithdrawPayoutBranchResumesMarketLoop pool checked
    guestHost limits state continuation savedStack outerLabels located afterCall selected
  exact paid.trans (.next resumed .refl)

def checkPoolWithdrawPayoutFile (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes =
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "withdraw payout release artifact hash mismatch")
  let .ok pool := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless poolWithdrawPayoutChecked pool.core && poolWithdrawPayoutContinuationChecked pool.core do
    throw (IO.userError "released Pool withdraw payout arm or continuation differs from the checked shape")
  IO.println "Pool withdraw positive payout arm and market continuation match."

end LendingWithdraw

#audit_soroban_theorem LendingWithdraw.poolWithdrawPayoutOperands
#audit_soroban_theorem LendingWithdraw.poolWithdrawPositivePayoutPaysTrustline
#audit_soroban_theorem LendingWithdraw.poolWithdrawPayoutBranchResumesMarketLoop
#audit_soroban_theorem LendingWithdraw.poolWithdrawPayoutContinuesAfterCall
