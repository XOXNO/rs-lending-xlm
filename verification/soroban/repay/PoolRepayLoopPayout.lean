import PoolRepayRefund
import PoolPayout
import SorobanLean.ProofAudit

namespace LendingRepay

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingVerification.PoolPayout

/-- Start in the reached `f161` repay loop before the refund operand loads.
The checked market record, payer parameter, and refund limbs are passed to
`f57`. Its linked SAC payout succeeds under the stated conditions and the
VM returns to the selected continuation of the same repay loop frame. -/
theorem poolRepayLoopPaysTrustline
    {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (protocol : pool.interfaceVersion.protocol = 28)
    (sitesChecked : poolRepaySitesChecked pool.core = true)
    (abi : PayoutCallChecked pool.core)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (localsRoom : 7 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (old record : BitVec 32)
    (asset payer low high : GuestObjects.Word) (rest : List Instr)
    (site : poolRepayRefundContinuation pool.core = some rest)
    (code : state.frame.code = poolRepayRefundCallCode ++ rest)
    (recordLocal : state.frame.locals[2]? = some (.i32 record))
    (payerLocal : state.frame.locals[0]? = some (.i64 payer))
    (lowLocal : state.frame.locals[18]? = some (.i64 low))
    (highLocal : state.frame.locals[19]? = some (.i64 high))
    (pointer : state.inst.globals[0]? = some (.i32 old)) (visible : state.inst.memory = some memory)
    (assetLoad : Memory.loadU 64 8 memory.bytes record 528 = .ok asset)
    (bounds : (old - 48).toNat + 48 ≤ memory.bytes.size)
    (range : (old - 48).toNat + 48 < 2^32)
    (amountBounds : (old - 48 - 16).toNat + 16 ≤ memory.bytes.size)
    (room : state.host.objects.size + 2 < 2^31)
    (assetIndex : Nat) (token : Auth.ContractId) (recipient : SacClassic.AccountId)
    (assetWire : asset = GuestObjects.reference assetIndex 77)
    (assetPresent : state.host.objects[assetIndex]? = some (.contractAddress token))
    (payerTag : Value.rawTag payer = 77)
    (decodedPayer : GuestInt256.decode state.host.objects payer = .ok (.address recipient))
    (payout : IssuedPayoutConditions registry ctx state.host token recipient (high ++ low)) :
    let amount := high ++ low
    let request := LendingVerification.SacPayout.request token ctx.contractId recipient amount
    let runChild := LinkedLedger.runChild registry ctx fuel (depth + 1)
    let step := VM.step pool.core (LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild) limits
    ∃ (childInput next : GuestLedger.State) (childMemory : Option MemoryState),
      runChild request childInput = (.ok .void, next) ∧
      VM.Advances step state {state with
        frame := {state.frame with code := rest}
        inst := {state.inst with memory := childMemory}
        «host» := next} ∧
      payout.effects childInput next := by
  dsimp only
  let runChild := LinkedLedger.runChild registry ctx fuel (depth + 1)
  let guestHost := LinkedLedger.contractFrameHost pool.interfaceVersion.protocol pool.core ctx runChild
  let atRefund := {state with frame := {state.frame with
    code := .call 57 :: rest
    stack := .i64 high :: .i64 low :: .i64 payer :: .i64 asset :: state.frame.stack}}
  obtain ⟨_, prepared⟩ := poolRepayRefundOperandsFromLoop pool sitesChecked guestHost limits state rest site code
    record asset payer low high memory recordLocal payerLocal lowLocal highLocal visible assetLoad
  obtain ⟨childInput, next, childMemory, executed, settled, effects⟩ :=
    positivePayoutPaysTrustline pool protocol abi registry ctx fuel depth limits localsRoom atRefund memory
      old asset payer low high state.frame.stack rest rfl rfl pointer visible bounds range amountBounds room
      assetIndex token recipient assetWire assetPresent payerTag decodedPayer payout
  exact ⟨childInput, next, childMemory, executed, prepared.trans settled, effects⟩

end LendingRepay

#audit_soroban_theorem LendingRepay.poolRepayLoopPaysTrustline
