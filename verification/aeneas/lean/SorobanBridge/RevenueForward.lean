import SorobanBridge.PoolHost
import SorobanLeanAeneas.CrossContract
import Audit

open Aeneas Aeneas.Std Result
open SorobanLean.Host SorobanLean.SDK
open SorobanLeanAeneas SorobanLeanAeneas.CrossContract
open SorobanLeanAeneas.SacConservation
open pool_aeneas SorobanBridge.PoolHost

namespace SorobanBridge.RevenueForward

/-- The successful controller path for one asset: measure the controller's actual
receipt after the pool call, then forward that amount to the accumulator. -/
def claimRevenueForwardFlow (tokenId poolId controllerId accumulatorId : Auth.ContractId)
    (env : EnvState) (hubAsset : types.pool.HubAssetKey) :
    Result (ops.revenue.RevenueOutcome × Int × EnvState) := do
  let (out, afterPool) ←
    revenueFlow (.contract controllerId) (.contract poolId) env hubAsset
  let received := sacBalOf tokenId afterPool.state.store controllerId -
    sacBalOf tokenId env.state.store controllerId
  if received > 0 then
    let afterForward ← sacTransferOn afterPool tokenId
      (.contract controllerId) (.contract accumulatorId) received
    ok (out, received, afterForward)
  else
    ok (out, received, afterPool)

/-- The pool payout becomes exactly the controller's measured receipt for an
exact SAC asset. The pool and controller must be distinct contracts. -/
theorem revenue_measured_receipt_eq_actual
    {tokenId poolId controllerId : Auth.ContractId}
    {env afterPool : EnvState} {hubAsset : types.pool.HubAssetKey}
    {out : ops.revenue.RevenueOutcome}
    {poolOpt ctrlOpt : Option SacContractBalance.BalanceValue}
    (hToken : env.ctx.storage.currentContract = tokenId)
    (hDistinct : poolId ≠ controllerId)
    (hFlow : revenueFlow (.contract controllerId) (.contract poolId) env hubAsset =
      ok (out, afterPool))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hCtrl : SacContractBalance.read env.ctx.storage env.state.store controllerId = .ok ctrlOpt) :
    0 ≤ out.mutation.actual_amount.val ∧
    sacBalOf tokenId afterPool.state.store poolId =
      sacBalOf tokenId env.state.store poolId - out.mutation.actual_amount.val ∧
    sacBalOf tokenId afterPool.state.store controllerId -
      sacBalOf tokenId env.state.store controllerId = out.mutation.actual_amount.val := by
  have hCons := revenueFlow_conserves_sac_balances controllerId poolId env afterPool
    hubAsset out poolOpt ctrlOpt hFlow hPool hCtrl
  obtain ⟨hNonneg, poolAfter, ctrlAfter, hPoolAfter, hCtrlAfter, hDiff, _, _⟩ := hCons
  have hCtx : afterPool.ctx = env.ctx := revenueFlow_preserves_ctx hFlow
  have hPool0 := sacBalOf_eq_of_read hPool
  have hCtrl0 := sacBalOf_eq_of_read hCtrl
  have hPool1 := sacBalOf_eq_of_read hPoolAfter
  have hCtrl1 := sacBalOf_eq_of_read hCtrlAfter
  rw [hToken] at hPool0 hCtrl0
  rw [hCtx, hToken] at hPool1 hCtrl1
  obtain ⟨hP, hC⟩ := hDiff hDistinct
  constructor
  · exact hNonneg
  constructor
  · rw [hPool1, hPool0]
    exact hP
  · rw [hCtrl1, hCtrl0]
    have hC' : SacConservation.sacBalanceVal ctrlAfter =
        SacConservation.sacBalanceVal ctrlOpt + out.mutation.actual_amount.val := hC
    omega

/-- A successful exact SAC forwarding transfer leaves the controller's token
balance unchanged over the whole claim; pool loss equals accumulator gain. -/
theorem revenue_forward_zero_residue
    {tokenId poolId controllerId accumulatorId : Auth.ContractId}
    {env afterPool afterForward : EnvState}
    {hubAsset : types.pool.HubAssetKey} {out : ops.revenue.RevenueOutcome}
    {poolOpt ctrlOpt : Option SacContractBalance.BalanceValue}
    (hToken : env.ctx.storage.currentContract = tokenId)
    (hPC : poolId ≠ controllerId) (hCA : controllerId ≠ accumulatorId)
    (hPA : poolId ≠ accumulatorId)
    (hPoolFlow : revenueFlow (.contract controllerId) (.contract poolId) env hubAsset =
      ok (out, afterPool))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hCtrl : SacContractBalance.read env.ctx.storage env.state.store controllerId = .ok ctrlOpt)
    (hForward : sacTransferOn afterPool tokenId (.contract controllerId)
      (.contract accumulatorId) out.mutation.actual_amount.val = ok afterForward) :
    sacBalOf tokenId afterForward.state.store poolId =
      sacBalOf tokenId env.state.store poolId - out.mutation.actual_amount.val ∧
    sacBalOf tokenId afterForward.state.store controllerId =
      sacBalOf tokenId env.state.store controllerId ∧
    sacBalOf tokenId afterForward.state.store accumulatorId =
      sacBalOf tokenId env.state.store accumulatorId + out.mutation.actual_amount.val := by
  obtain ⟨_, hP1, hC1⟩ :=
    revenue_measured_receipt_eq_actual hToken hPC hPoolFlow hPool hCtrl
  obtain ⟨hC2, hA2, hP2⟩ :=
    (sacTransferOn_balance_effect hForward).2.2 hCA
  have hP2' := hP2 poolId hPC hPA
  have hA1 := revenueFlow_preserves_third_sac hToken hPC hPA.symm hCA.symm hPoolFlow
  constructor
  · rw [hP2', hP1]
  constructor
  · rw [hC2]; omega
  · rw [hA2, hA1]

/-- Positive revenue claims execute both production transfers in sequence.
The returned amount is the measured controller receipt, and the controller
holds no new tokens when the forwarding transfer succeeds. -/
theorem positive_claimRevenueForwardFlow_zero_residue
    {tokenId poolId controllerId accumulatorId : Auth.ContractId}
    {env afterPool afterForward : EnvState}
    {hubAsset : types.pool.HubAssetKey} {out : ops.revenue.RevenueOutcome}
    {poolOpt ctrlOpt : Option SacContractBalance.BalanceValue}
    (hToken : env.ctx.storage.currentContract = tokenId)
    (hPC : poolId ≠ controllerId) (hCA : controllerId ≠ accumulatorId)
    (hPA : poolId ≠ accumulatorId)
    (hPoolFlow : revenueFlow (.contract controllerId) (.contract poolId) env hubAsset =
      ok (out, afterPool))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hCtrl : SacContractBalance.read env.ctx.storage env.state.store controllerId = .ok ctrlOpt)
    (hPositive : 0 < out.mutation.actual_amount.val)
    (hForward : sacTransferOn afterPool tokenId (.contract controllerId)
      (.contract accumulatorId) out.mutation.actual_amount.val = ok afterForward) :
    claimRevenueForwardFlow tokenId poolId controllerId accumulatorId env hubAsset =
      ok (out, out.mutation.actual_amount.val, afterForward) ∧
    sacBalOf tokenId afterForward.state.store controllerId =
      sacBalOf tokenId env.state.store controllerId := by
  have hReceipt := (revenue_measured_receipt_eq_actual hToken hPC hPoolFlow hPool hCtrl).2.2
  have hMeasuredPositive : 0 < sacBalOf tokenId afterPool.state.store controllerId -
      sacBalOf tokenId env.state.store controllerId := by
    rw [hReceipt]
    exact hPositive
  have hRun : claimRevenueForwardFlow tokenId poolId controllerId accumulatorId env hubAsset =
      ok (out, out.mutation.actual_amount.val, afterForward) := by
    simp [claimRevenueForwardFlow, hPoolFlow, hReceipt, hForward]
    omega
  exact ⟨hRun, (revenue_forward_zero_residue hToken hPC hCA hPA
    hPoolFlow hPool hCtrl hForward).2.1⟩

/-- A zero revenue payout skips the forwarding transfer and leaves both SAC
balances unchanged. This covers the no-money-moved branch of the controller. -/
theorem zero_claimRevenueForwardFlow_no_transfer
    {tokenId poolId controllerId accumulatorId : Auth.ContractId}
    {env afterPool : EnvState} {hubAsset : types.pool.HubAssetKey}
    {out : ops.revenue.RevenueOutcome}
    {poolOpt ctrlOpt : Option SacContractBalance.BalanceValue}
    (hToken : env.ctx.storage.currentContract = tokenId)
    (hPC : poolId ≠ controllerId)
    (hPoolFlow : revenueFlow (.contract controllerId) (.contract poolId) env hubAsset =
      ok (out, afterPool))
    (hPool : SacContractBalance.read env.ctx.storage env.state.store poolId = .ok poolOpt)
    (hCtrl : SacContractBalance.read env.ctx.storage env.state.store controllerId = .ok ctrlOpt)
    (hZero : out.mutation.actual_amount.val = 0) :
    claimRevenueForwardFlow tokenId poolId controllerId accumulatorId env hubAsset =
      ok (out, 0, afterPool) ∧
    sacBalOf tokenId afterPool.state.store poolId = sacBalOf tokenId env.state.store poolId ∧
    sacBalOf tokenId afterPool.state.store controllerId =
      sacBalOf tokenId env.state.store controllerId := by
  obtain ⟨_, hP, hC⟩ :=
    revenue_measured_receipt_eq_actual hToken hPC hPoolFlow hPool hCtrl
  have hRun : claimRevenueForwardFlow tokenId poolId controllerId accumulatorId env hubAsset =
      ok (out, 0, afterPool) := by
    simp [claimRevenueForwardFlow, hPoolFlow, hC, hZero]
    omega
  constructor
  · exact hRun
  constructor
  · rw [hP, hZero]; omega
  · omega

/-- One same-market revenue claim, with the successful host calls and SAC
reads exposed as constructors. Repeated claims use the prior committed state. -/
inductive RevenueClaimStep (tokenId poolId controllerId accumulatorId : Auth.ContractId)
    (hubAsset : types.pool.HubAssetKey) : EnvState → Int → EnvState → Prop where
  | positive {before afterPool afterForward : EnvState}
      {out : ops.revenue.RevenueOutcome}
      {poolOpt ctrlOpt : Option SacContractBalance.BalanceValue}
      (hToken : before.ctx.storage.currentContract = tokenId)
      (hPoolFlow : revenueFlow (.contract controllerId) (.contract poolId) before hubAsset =
        ok (out, afterPool))
      (hPool : SacContractBalance.read before.ctx.storage before.state.store poolId = .ok poolOpt)
      (hCtrl : SacContractBalance.read before.ctx.storage before.state.store controllerId = .ok ctrlOpt)
      (hPositive : 0 < out.mutation.actual_amount.val)
      (hForward : sacTransferOn afterPool tokenId (.contract controllerId)
        (.contract accumulatorId) out.mutation.actual_amount.val = ok afterForward) :
      RevenueClaimStep tokenId poolId controllerId accumulatorId hubAsset before
        out.mutation.actual_amount.val afterForward
  | zero {before afterPool : EnvState}
      {out : ops.revenue.RevenueOutcome}
      {poolOpt ctrlOpt : Option SacContractBalance.BalanceValue}
      (hToken : before.ctx.storage.currentContract = tokenId)
      (hPoolFlow : revenueFlow (.contract controllerId) (.contract poolId) before hubAsset =
        ok (out, afterPool))
      (hPool : SacContractBalance.read before.ctx.storage before.state.store poolId = .ok poolOpt)
      (hCtrl : SacContractBalance.read before.ctx.storage before.state.store controllerId = .ok ctrlOpt)
      (hZero : out.mutation.actual_amount.val = 0) :
      RevenueClaimStep tokenId poolId controllerId accumulatorId hubAsset before 0 afterPool

/-- Every successful exact-SAC revenue step accounts for the complete
pool/controller/accumulator balance change. -/
theorem revenueClaimStep_balances
    {tokenId poolId controllerId accumulatorId : Auth.ContractId}
    {hubAsset : types.pool.HubAssetKey}
    {before after : EnvState} {paid : Int}
    (hPC : poolId ≠ controllerId) (hCA : controllerId ≠ accumulatorId)
    (hPA : poolId ≠ accumulatorId)
    (hStep : RevenueClaimStep tokenId poolId controllerId accumulatorId hubAsset
      before paid after) :
    0 ≤ paid ∧
    sacBalOf tokenId after.state.store poolId =
      sacBalOf tokenId before.state.store poolId - paid ∧
    sacBalOf tokenId after.state.store controllerId =
      sacBalOf tokenId before.state.store controllerId ∧
    sacBalOf tokenId after.state.store accumulatorId =
      sacBalOf tokenId before.state.store accumulatorId + paid := by
  cases hStep with
  | positive hToken hFlow hPool hCtrl hPositive hForward =>
      exact ⟨le_of_lt hPositive,
        revenue_forward_zero_residue hToken hPC hCA hPA hFlow hPool hCtrl hForward⟩
  | zero hToken hFlow hPool hCtrl hZero =>
      have hZeroBalances := zero_claimRevenueForwardFlow_no_transfer
        (accumulatorId := accumulatorId)
        hToken hPC hFlow hPool hCtrl hZero
      have hAcc := revenueFlow_preserves_third_sac
        hToken hPC hPA.symm hCA.symm hFlow
      exact ⟨le_refl 0, by simpa using hZeroBalances.2.1,
        hZeroBalances.2.2, by simpa using hAcc⟩

/-- Each trace constructor is a successful execution of the modeled
controller claim and returns the amount used in the balance equations. -/
theorem revenueClaimStep_runs
    {tokenId poolId controllerId accumulatorId : Auth.ContractId}
    {hubAsset : types.pool.HubAssetKey}
    {before after : EnvState} {paid : Int}
    (hPC : poolId ≠ controllerId) (hCA : controllerId ≠ accumulatorId)
    (hPA : poolId ≠ accumulatorId)
    (hStep : RevenueClaimStep tokenId poolId controllerId accumulatorId hubAsset
      before paid after) :
    ∃ out, claimRevenueForwardFlow tokenId poolId controllerId accumulatorId
      before hubAsset = ok (out, paid, after) := by
  cases hStep with
  | positive hToken hFlow hPool hCtrl hPositive hForward =>
      exact ⟨_, (positive_claimRevenueForwardFlow_zero_residue hToken hPC hCA hPA
        hFlow hPool hCtrl hPositive hForward).1⟩
  | zero hToken hFlow hPool hCtrl hZero =>
      exact ⟨_, (zero_claimRevenueForwardFlow_no_transfer
        (accumulatorId := accumulatorId) hToken hPC hFlow hPool hCtrl hZero).1⟩

/-- A chain threads each claim through the committed state left by the
previous claim. -/
inductive RevenueClaimTrace (tokenId poolId controllerId accumulatorId : Auth.ContractId)
    (hubAsset : types.pool.HubAssetKey) : EnvState → List Int → EnvState → Prop where
  | nil (s : EnvState) :
      RevenueClaimTrace tokenId poolId controllerId accumulatorId hubAsset s [] s
  | cons {s mid fin : EnvState} {paid : Int} {rest : List Int}
      (head : RevenueClaimStep tokenId poolId controllerId accumulatorId hubAsset s paid mid)
      (tail : RevenueClaimTrace tokenId poolId controllerId accumulatorId hubAsset mid rest fin) :
      RevenueClaimTrace tokenId poolId controllerId accumulatorId hubAsset s (paid :: rest) fin

/-- Arbitrarily many successful same-market claims conserve the three-party
SAC balance sum and leave no incremental balance in the controller. -/
theorem revenueClaimTrace_balances
    {tokenId poolId controllerId accumulatorId : Auth.ContractId}
    {hubAsset : types.pool.HubAssetKey}
    {before after : EnvState} {paid : List Int}
    (hPC : poolId ≠ controllerId) (hCA : controllerId ≠ accumulatorId)
    (hPA : poolId ≠ accumulatorId)
    (hTrace : RevenueClaimTrace tokenId poolId controllerId accumulatorId hubAsset
      before paid after) :
    (∀ x ∈ paid, 0 ≤ x) ∧
    sacBalOf tokenId after.state.store poolId =
      sacBalOf tokenId before.state.store poolId - paid.sum ∧
    sacBalOf tokenId after.state.store controllerId =
      sacBalOf tokenId before.state.store controllerId ∧
    sacBalOf tokenId after.state.store accumulatorId =
      sacBalOf tokenId before.state.store accumulatorId + paid.sum ∧
    sacBalOf tokenId after.state.store poolId +
      sacBalOf tokenId after.state.store controllerId +
      sacBalOf tokenId after.state.store accumulatorId =
      sacBalOf tokenId before.state.store poolId +
      sacBalOf tokenId before.state.store controllerId +
      sacBalOf tokenId before.state.store accumulatorId := by
  induction hTrace with
  | nil s => simp
  | cons hStep hTail ih =>
      obtain ⟨hNonneg, hPool1, hCtrl1, hAcc1⟩ :=
        revenueClaimStep_balances hPC hCA hPA hStep
      obtain ⟨hRest, hPool2, hCtrl2, hAcc2, _⟩ := ih
      simp only [List.sum_cons]
      refine ⟨?_, ?_, ?_, ?_, ?_⟩
      · intro x hx
        rcases List.mem_cons.mp hx with rfl | hIn
        · exact hNonneg
        · exact hRest x hIn
      · rw [hPool2, hPool1]; omega
      · rw [hCtrl2, hCtrl1]
      · rw [hAcc2, hAcc1]; omega
      · rw [hPool2, hCtrl2, hAcc2, hPool1, hCtrl1, hAcc1]; omega

end SorobanBridge.RevenueForward

#assert_module_standard_axioms
